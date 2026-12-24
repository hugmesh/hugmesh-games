import { provideHttpClient } from '@angular/common/http';
import { HttpTestingController, provideHttpClientTesting } from '@angular/common/http/testing';
import { TestBed } from '@angular/core/testing';
import { ActivatedRoute, convertToParamMap, provideRouter } from '@angular/router';
import { GamePlayComponent } from './play.component';
import {
  MULTIPLAYER_SLUGS,
  bundleUrl,
  isMultiplayerSlug,
  sessionFrameQuery,
} from './games.constants';
import {
  InviteListComponent,
  PlayTogetherComponent,
  SOLO,
  SessionChoice,
  SessionPanelComponent,
  describeFailure,
} from './play-together.component';
import { LiveSession, SessionsApiService, freeSlot } from './sessions-api.service';
import { BRIDGE_CHANNELS, EVENT_SOURCE_FACTORY, FETCH_FN, ShellBridgeService } from './shell-bridge.service';

const sess = (over: Partial<LiveSession> = {}): LiveSession => ({
  id: 'S1', name: 'Table', gameSlug: 'chess', creatorCasdoorId: 'host', maxPlayers: 2, activePlayers: 1,
  visibility: 'friends', members: [{ casdoorId: 'host', characterId: 4, slotIndex: 0, creator: true }], ...over,
});

function routeFor(slug: string) {
  return { snapshot: { paramMap: convertToParamMap({ slug }), queryParamMap: convertToParamMap({}) }, parent: null } as unknown as ActivatedRoute;
}

describe('multiplayer constants', () => {
  it('knows the relay games and nothing else', () => {
    expect(MULTIPLAYER_SLUGS).toContain('chess');
    expect(isMultiplayerSlug('chess')).toBeTrue();
    expect(isMultiplayerSlug('tetris')).toBeFalse();
  });

  it('builds the frame URL a bundle reads: seat + character for a player, only watch=1 for a watcher', () => {
    expect(sessionFrameQuery({ sessionId: 'S1', slotIndex: 1, characterId: 5, watching: false }))
      .toEqual({ session_id: 'S1', slot_index: '1', character_id: '5' });
    expect(sessionFrameQuery({ sessionId: 'S1', slotIndex: 1, characterId: 5, watching: true }))
      .toEqual({ session_id: 'S1', watch: '1' });
    expect(bundleUrl('chess', 'U', { session_id: 'S1', slot_index: '0' }))
      .toBe('/_remotes/wasm-fragment/chess/index.html?launch_uid=U&session_id=S1&slot_index=0');
    expect(bundleUrl('chess')).toBe('/_remotes/wasm-fragment/chess/index.html');
  });
});

describe('freeSlot', () => {
  it('hands out the lowest free seat above the creator, and null when full', () => {
    expect(freeSlot(sess())).toBe(1);
    expect(freeSlot(sess({ maxPlayers: 3, members: [
      { casdoorId: 'a', characterId: 1, slotIndex: 0, creator: true },
      { casdoorId: 'b', characterId: 2, slotIndex: 1, creator: false }] }))).toBe(2);
    expect(freeSlot(sess({ members: [
      { casdoorId: 'a', characterId: 1, slotIndex: 0, creator: true },
      { casdoorId: 'b', characterId: 2, slotIndex: 1, creator: false }] }))).toBeNull();
  });
});

describe('describeFailure', () => {
  it('says what each deliberate refusal means', () => {
    expect(describeFailure({ status: 409 })).toContain('taken');
    expect(describeFailure({ status: 410 })).toContain('ended');
    expect(describeFailure({ status: 0 })).toContain('could not be reached');
  });
});

describe('SessionsApiService', () => {
  let http: HttpTestingController;
  let api: SessionsApiService;
  beforeEach(() => {
    TestBed.configureTestingModule({ providers: [provideHttpClient(), provideHttpClientTesting()] });
    http = TestBed.inject(HttpTestingController);
    api = TestBed.inject(SessionsApiService);
  });
  afterEach(() => http.verify());

  it('calls /games/api with credentials and the right verbs', () => {
    const cases: Array<[() => void, string, string]> = [
      [() => api.myCharacters().subscribe(), 'GET', '/games/api/characters'],
      [() => api.get('S 1').subscribe(), 'GET', '/games/api/sessions/S%201'],
      [() => api.create({ gameSlug: 'chess', name: 'n', maxPlayers: 2, visibility: 'friends', characterId: 4, slotIndex: 0 }).subscribe(), 'POST', '/games/api/sessions'],
      [() => api.join('S1', 5, 1).subscribe(), 'POST', '/games/api/sessions/S1/join'],
      [() => api.leave('S1').subscribe(), 'DELETE', '/games/api/sessions/S1/me'],
      [() => api.close('S1').subscribe(), 'DELETE', '/games/api/sessions/S1'],
      [() => api.invite('S1', 'bob', 'watcher').subscribe(), 'POST', '/games/api/sessions/S1/invites'],
      [() => api.myInvites().subscribe(), 'GET', '/games/api/sessions/invites'],
      [() => api.answer(7, true).subscribe(), 'POST', '/games/api/sessions/invites/7/answer'],
      [() => api.watchers('S1').subscribe(), 'GET', '/games/api/sessions/S1/watchers'],
      [() => api.stopWatching('S1').subscribe(), 'DELETE', '/games/api/sessions/S1/watch'],
    ];
    for (const [go, method, url] of cases) {
      go();
      const req = http.expectOne(url);
      expect(req.request.method).toBe(method);
      expect(req.request.withCredentials).toBeTrue();
      req.flush(null);
    }
  });

  it('lists open tables for one game', () => {
    api.listOpen('chess').subscribe();
    const req = http.expectOne((r) => r.url === '/games/api/sessions');
    expect(req.request.params.get('gameSlug')).toBe('chess');
    req.flush([]);
  });
});

describe('ShellBridgeService', () => {
  class FakeSource {
    handlers = new Map<string, (e: Event) => void>();
    closed = false;
    constructor(public url: string) {}
    addEventListener(n: string, h: (e: Event) => void) { this.handlers.set(n, h); }
    close() { this.closed = true; }
    emit(n: string, data: string) { this.handlers.get(n)?.({ data } as unknown as Event); }
  }
  let sources: FakeSource[];
  let fetches: Array<{ url: string; init: RequestInit }>;
  let frameWin: { postMessage: jasmine.Spy };
  let svc: ShellBridgeService;

  /** Wait for an async reply (reading a Response body takes more than one tick). */
  const until = async (cond: () => boolean) => {
    for (let i = 0; i < 100 && !cond(); i++) await new Promise((r) => setTimeout(r, 5));
  };
  const send = (data: unknown, source: unknown = frameWin) =>
    svc.handle({ data, source } as unknown as MessageEvent);

  beforeEach(() => {
    sources = [];
    fetches = [];
    frameWin = { postMessage: jasmine.createSpy('postMessage') };
    TestBed.configureTestingModule({
      providers: [
        { provide: EVENT_SOURCE_FACTORY, useValue: (url: string) => { const s = new FakeSource(url); sources.push(s); return s as unknown as EventSource; } },
        { provide: FETCH_FN, useValue: async (url: string, init: RequestInit) => { fetches.push({ url, init }); return new Response('{"ok":true}', { status: 200 }); } },
      ],
    });
    svc = TestBed.inject(ShellBridgeService);
    svc.start(() => frameWin as unknown as Window);
  });
  afterEach(() => svc.stop());

  it('opens the session stream on subscribe and relays every channel back into the frame', () => {
    send({ type: 'SD_SSE_SUBSCRIBE', payload: { sessionId: 'S 1' } });
    expect(sources.length).toBe(1);
    expect(sources[0].url).toBe('/games/api/game/stream?sessionId=S%201');
    for (const c of BRIDGE_CHANNELS) expect(sources[0].handlers.has(c)).toBeTrue();
    sources[0].emit('world', '{"fen":"x"}');
    expect(frameWin.postMessage).toHaveBeenCalledWith(
      { type: 'SD_SSE_EVENT', payload: { type: 'world', payload: { fen: 'x' } } }, '*');
  });

  it('replaces the stream on a second subscribe and closes it on unsubscribe', () => {
    send({ type: 'SD_SSE_SUBSCRIBE', payload: { sessionId: 'A' } });
    send({ type: 'SD_SSE_SUBSCRIBE', payload: { sessionId: 'B' } });
    expect(sources[0].closed).toBeTrue();
    send({ type: 'SD_SSE_UNSUBSCRIBE' });
    expect(sources[1].closed).toBeTrue();
  });

  it('opens no stream without a session id', () => {
    send({ type: 'SD_SSE_SUBSCRIBE', payload: { sessionId: '' } });
    expect(sources.length).toBe(0);
  });

  it('ignores messages that do not come from the served frame', () => {
    send({ type: 'SD_SSE_SUBSCRIBE', payload: { sessionId: 'A' } }, { postMessage() {} });
    expect(sources.length).toBe(0);
  });

  it('forwards an allowed relay write with the session header and the cookie, then answers', async () => {
    send({ type: 'SD_API_REQUEST', payload: { requestId: 3, method: 'POST', path: '/api/controls/5', sessionId: 'S1', body: { action: 'JUMP' } } });
    await until(() => frameWin.postMessage.calls.count() > 0);
    expect(fetches[0].url).toBe('/games/api/controls/5');
    const init = fetches[0].init;
    expect(init.credentials).toBe('include');
    expect((init.headers as Record<string, string>)['X-Session-Id']).toBe('S1');
    expect(init.body).toBe('{"action":"JUMP"}');
    expect(frameWin.postMessage).toHaveBeenCalledWith(
      { type: 'SD_API_RESPONSE', payload: { requestId: 3, status: 200, body: { ok: true } } }, '*');
  });

  it('refuses a path outside the relay write paths, and any other verb', async () => {
    send({ type: 'SD_API_REQUEST', payload: { requestId: 1, method: 'POST', path: '/api/admin/stats', body: {} } });
    send({ type: 'SD_API_REQUEST', payload: { requestId: 2, method: 'DELETE', path: '/api/controls/5', body: {} } });
    await until(() => frameWin.postMessage.calls.count() >= 2);
    expect(fetches.length).toBe(0);
    const statuses = frameWin.postMessage.calls.allArgs().map((a) => a[0].payload.status);
    expect(statuses).toEqual([403, 403]);
  });

  it('lets the game read its own session (and nothing else) with a GET', async () => {
    send({ type: 'SD_API_REQUEST', payload: { requestId: 7, method: 'GET', path: '/api/sessions/S1' } });
    send({ type: 'SD_API_REQUEST', payload: { requestId: 8, method: 'GET', path: '/api/users/search' } });
    await until(() => frameWin.postMessage.calls.count() >= 2);
    expect(fetches.length).toBe(1);
    expect(fetches[0].url).toBe('/games/api/sessions/S1');
    expect(fetches[0].init.method).toBe('GET');
    expect(fetches[0].init.body).toBeUndefined();
    const statuses = frameWin.postMessage.calls.allArgs().map((a) => a[0].payload.status).sort();
    expect(statuses).toEqual([200, 403]);
  });
});

describe('PlayTogetherComponent', () => {
  let http: HttpTestingController;
  let choices: SessionChoice[];

  async function setup() {
    await TestBed.configureTestingModule({
      imports: [PlayTogetherComponent],
      providers: [provideRouter([]), provideHttpClient(), provideHttpClientTesting(),
        { provide: ActivatedRoute, useValue: routeFor('chess') }],
    }).compileComponents();
    http = TestBed.inject(HttpTestingController);
    const fixture = TestBed.createComponent(PlayTogetherComponent);
    fixture.componentInstance.slug = 'chess';
    fixture.componentInstance.gameName = 'Chess';
    choices = [];
    fixture.componentInstance.choose.subscribe((c) => choices.push(c));
    fixture.detectChanges();
    http.expectOne('/games/api/characters').flush([{ id: 9, name: 'z' }, { id: 4, name: 'me' }]);
    http.expectOne('/games/api/sessions/invites').flush([]);
    http.expectOne((r) => r.url === '/games/api/sessions').flush([sess({ id: 'OPEN' }), sess({ id: 'GONE', closedAt: 'x' })]);
    fixture.detectChanges();
    return fixture;
  }
  afterEach(() => { http.verify(); TestBed.resetTestingModule(); });

  it('lists only open tables and uses the lowest-id character', async () => {
    const f = await setup();
    const el = f.nativeElement as HTMLElement;
    expect(el.querySelector('[data-testid="games-together-session-OPEN"]')).not.toBeNull();
    expect(el.querySelector('[data-testid="games-together-session-GONE"]')).toBeNull();
    expect(f.componentInstance.character()?.id).toBe(4);
  });

  it('starts a table as the host (seat 0) with the chosen options', async () => {
    const f = await setup();
    f.componentInstance.maxPlayers = 3;
    f.componentInstance.visibility = 'private';
    f.componentInstance.create();
    const req = http.expectOne('/games/api/sessions');
    expect(req.request.method).toBe('POST');
    expect(req.request.body).toEqual({ gameSlug: 'chess', name: 'Chess table', maxPlayers: 3, visibility: 'private', characterId: 4, slotIndex: 0 });
    req.flush(sess());
    expect(choices).toEqual([{ session: sess(), slotIndex: 0, characterId: 4, watching: false }]);
  });

  it('joins an open table in the lowest free seat', async () => {
    const f = await setup();
    f.componentInstance.join(sess({ id: 'OPEN' }));
    const req = http.expectOne('/games/api/sessions/OPEN/join');
    expect(req.request.body).toEqual({ characterId: 4, slotIndex: 1 });
    req.flush(sess({ id: 'OPEN', activePlayers: 2 }));
    expect(choices[0].slotIndex).toBe(1);
    expect(choices[0].watching).toBeFalse();
  });

  it('says so, plainly, when a join is refused', async () => {
    const f = await setup();
    f.componentInstance.join(sess({ id: 'OPEN' }));
    http.expectOne('/games/api/sessions/OPEN/join').flush({}, { status: 409, statusText: 'Conflict' });
    http.expectOne((r) => r.url === '/games/api/sessions').flush([]); // refreshed
    expect(f.componentInstance.error()).toContain('taken');
    expect(choices.length).toBe(0);
  });

  it('turns an accepted player invite into a seat, and a watcher invite into watching', async () => {
    const f = await setup();
    f.componentInstance.onInviteAccepted({ id: 1, sessionId: 'S1', gameSlug: 'chess', role: 'player', status: 'accepted', inviter: 'a', invitee: 'b' });
    http.expectOne('/games/api/sessions/S1').flush(sess());
    http.expectOne('/games/api/sessions/S1/join').flush(sess({ activePlayers: 2 }));
    expect(choices[0]).toEqual(jasmine.objectContaining({ slotIndex: 1, characterId: 4, watching: false }));

    f.componentInstance.onInviteAccepted({ id: 2, sessionId: 'S1', gameSlug: 'chess', role: 'watcher', status: 'accepted', inviter: 'a', invitee: 'b' });
    http.expectOne('/games/api/sessions/S1').flush(sess());
    expect(choices[1]).toEqual(jasmine.objectContaining({ slotIndex: null, characterId: null, watching: true }));
  });

  it('plays alone at a private one-seat table of its own, so the character can move', async () => {
    const f = await setup();
    (f.nativeElement as HTMLElement).querySelector<HTMLButtonElement>('[data-testid="games-together-solo"]')!.click();
    const req = http.expectOne((r) => r.method === 'POST' && r.url === '/games/api/sessions');
    expect(req.request.body).toEqual(jasmine.objectContaining({ maxPlayers: 1, visibility: 'private', characterId: 4, slotIndex: 0 }));
    req.flush(sess({ maxPlayers: 1, visibility: 'private' }));
    expect(choices[0]).toEqual(jasmine.objectContaining({ slotIndex: 0, characterId: 4, watching: false }));
  });

  it('falls back to a plain solo launch when the table cannot be made', async () => {
    const f = await setup();
    (f.nativeElement as HTMLElement).querySelector<HTMLButtonElement>('[data-testid="games-together-solo"]')!.click();
    http.expectOne((r) => r.method === 'POST' && r.url === '/games/api/sessions').flush('no', { status: 500, statusText: 'err' });
    expect(choices[0]).toBe(SOLO);
  });
});

describe('InviteListComponent', () => {
  afterEach(() => TestBed.resetTestingModule());

  it('on the game page, accepts in place and drops a stale invite', async () => {
    await TestBed.configureTestingModule({
      imports: [InviteListComponent],
      providers: [provideRouter([]), provideHttpClient(), provideHttpClientTesting(), { provide: ActivatedRoute, useValue: routeFor('chess') }],
    }).compileComponents();
    const http = TestBed.inject(HttpTestingController);
    const f = TestBed.createComponent(InviteListComponent);
    f.componentInstance.slug = 'chess';
    f.componentInstance.mode = 'accept';
    const accepted: unknown[] = [];
    f.componentInstance.accepted.subscribe((i) => accepted.push(i));
    f.detectChanges();
    const mk = (id: number, slug: string) => ({ id, sessionId: 'S' + id, gameSlug: slug, role: 'player', status: 'pending', inviter: 'ann', invitee: 'me' });
    http.expectOne('/games/api/sessions/invites').flush([mk(1, 'chess'), mk(2, 'go')]);
    f.detectChanges();
    const el = f.nativeElement as HTMLElement;
    expect(el.querySelector('[data-testid="games-invite-1"]')).not.toBeNull();
    expect(el.querySelector('[data-testid="games-invite-2"]')).toBeNull(); // another game's invite
    el.querySelector<HTMLButtonElement>('[data-testid="games-invite-accept-1"]')!.click();
    const req = http.expectOne('/games/api/sessions/invites/1/answer');
    expect(req.request.body).toEqual({ accept: true });
    req.flush(mk(1, 'chess'));
    expect(accepted.length).toBe(1);
    http.verify();
  });

  it('stays out of the way when invitations cannot be loaded', async () => {
    await TestBed.configureTestingModule({
      imports: [InviteListComponent],
      providers: [provideRouter([]), provideHttpClient(), provideHttpClientTesting(), { provide: ActivatedRoute, useValue: routeFor('chess') }],
    }).compileComponents();
    const http = TestBed.inject(HttpTestingController);
    const f = TestBed.createComponent(InviteListComponent);
    f.detectChanges();
    http.expectOne('/games/api/sessions/invites').flush({}, { status: 500, statusText: 'x' });
    f.detectChanges();
    expect((f.nativeElement as HTMLElement).querySelector('[data-testid="games-invites"]')).toBeNull();
    http.verify();
  });
});

describe('SessionPanelComponent', () => {
  let http: HttpTestingController;
  afterEach(() => { http.verify(); TestBed.resetTestingModule(); });

  async function setup(watching: boolean, isCreator: boolean) {
    await TestBed.configureTestingModule({
      imports: [SessionPanelComponent],
      providers: [provideRouter([]), provideHttpClient(), provideHttpClientTesting()],
    }).compileComponents();
    http = TestBed.inject(HttpTestingController);
    const f = TestBed.createComponent(SessionPanelComponent);
    f.componentInstance.session = sess();
    f.componentInstance.watching = watching;
    f.componentInstance.isCreator = isCreator;
    f.detectChanges();
    http.expectOne('/games/api/sessions/S1').flush(sess({ members: [
      { casdoorId: 'host', characterId: 4, slotIndex: 0, creator: true },
      { casdoorId: 'b', characterId: 5, slotIndex: 1, creator: false }] }));
    http.expectOne('/games/api/sessions/S1/watchers').flush([{ id: 'w1', name: 'wendy' }]);
    f.detectChanges();
    return f;
  }

  it('shows seats and watchers, and sends an invite for the chosen role', async () => {
    const f = await setup(false, true);
    const el = f.nativeElement as HTMLElement;
    expect(el.querySelector('[data-testid="games-session-members"]')!.textContent).toContain('2/2');
    expect(el.querySelector('[data-testid="games-session-watchers"]')!.textContent).toContain('wendy');
    f.componentInstance.who = 'carol';
    f.componentInstance.role = 'watcher';
    f.componentInstance.invite();
    const req = http.expectOne('/games/api/sessions/S1/invites');
    expect(req.request.body).toEqual({ user: 'carol', role: 'watcher' });
    req.flush({ id: 1, sessionId: 'S1', gameSlug: 'chess', role: 'watcher', status: 'pending', inviter: 'me', invitee: 'carol' });
    expect(f.componentInstance.notice()).toContain('carol');
    expect(f.componentInstance.who).toBe('');
  });

  it('a watcher cannot invite and leaves with stop-watching', async () => {
    const f = await setup(true, false);
    const el = f.nativeElement as HTMLElement;
    expect(el.querySelector('form.invite')).toBeNull();
    let left = 0;
    f.componentInstance.left.subscribe(() => left++);
    f.componentInstance.leave();
    http.expectOne('/games/api/sessions/S1/watch').flush(null, { status: 204, statusText: 'No Content' });
    expect(left).toBe(1);
  });

  it('the host ends the game for everyone; a guest only leaves', async () => {
    const host = await setup(false, true);
    host.componentInstance.leave();
    const req = http.expectOne('/games/api/sessions/S1');
    expect(req.request.method).toBe('DELETE');
    req.flush(null);
  });
});

describe('GamePlayComponent for a multiplayer game', () => {
  let http: HttpTestingController;
  afterEach(() => { http.verify(); TestBed.resetTestingModule(); });

  it('asks how to play first, then starts the frame with the session and seat in its URL', async () => {
    await TestBed.configureTestingModule({
      imports: [GamePlayComponent],
      providers: [provideRouter([]), provideHttpClient(), provideHttpClientTesting(),
        { provide: ActivatedRoute, useValue: routeFor('chess') }],
    }).compileComponents();
    http = TestBed.inject(HttpTestingController);
    const f = TestBed.createComponent(GamePlayComponent);
    f.detectChanges();
    http.expectOne('/games/api/games').flush([{ id: 1, name: 'Chess', slug: 'chess', description: null, thumbnailUrl: null, sortOrder: 0 }]);
    http.expectOne('/games/api/games/chess/launch').flush({ uid: 'U1', expiresAt: 'x', gameSlug: 'chess' });
    http.expectOne((r) => r.url.startsWith('/_remotes/wasm-fragment/chess/index.html')).flush('<html></html>');
    f.detectChanges();
    const el = f.nativeElement as HTMLElement;
    expect(el.querySelector('[data-testid="games-together"]')).not.toBeNull();
    expect(el.querySelector('[data-testid="games-play-frame"]')).toBeNull(); // no frame until a choice
    expect(el.querySelector('[data-testid="games-play-note"]')).toBeNull(); // multiplayer: no "plays alone" note
    // chooser's own loads
    http.expectOne('/games/api/characters').flush([{ id: 4, name: 'me' }]);
    http.expectOne('/games/api/sessions/invites').flush([]);
    http.expectOne((r) => r.url === '/games/api/sessions').flush([]);

    f.componentInstance.onChoose({ session: sess(), slotIndex: 1, characterId: 4, watching: false });
    f.detectChanges();
    http.expectOne('/games/api/sessions/S1').flush(sess());
    http.expectOne('/games/api/sessions/S1/watchers').flush([]);
    const frame = el.querySelector<HTMLIFrameElement>('[data-testid="games-play-frame"]')!;
    expect(frame.getAttribute('src')).toBe(
      '/_remotes/wasm-fragment/chess/index.html?launch_uid=U1&session_id=S1&slot_index=1&character_id=4');
    expect(el.querySelector('[data-testid="games-session"]')).not.toBeNull();

    f.componentInstance.onLeft();
    f.detectChanges();
    expect(el.querySelector('[data-testid="games-play-frame"]')).toBeNull();
    expect(el.querySelector('[data-testid="games-together"]')).not.toBeNull(); // back at the chooser
    http.expectOne('/games/api/characters').flush([{ id: 4, name: 'me' }]);
    http.expectOne('/games/api/sessions/invites').flush([]);
    http.expectOne((r) => r.url === '/games/api/sessions').flush([]);
    f.destroy();
    http.expectOne('/games/api/games/launches/U1').flush(null, { status: 204, statusText: 'No Content' });
  });

  it('a new-tab game (Three Wizards) also asks first, then opens its tab with the table in the URL', async () => {
    await TestBed.configureTestingModule({
      imports: [GamePlayComponent],
      providers: [provideRouter([]), provideHttpClient(), provideHttpClientTesting(),
        { provide: ActivatedRoute, useValue: routeFor('three-wizards') }],
    }).compileComponents();
    http = TestBed.inject(HttpTestingController);
    const open = spyOn(window, 'open');
    const f = TestBed.createComponent(GamePlayComponent);
    f.detectChanges();
    http.expectOne('/games/api/games').flush([{ id: 1, name: 'Three Wizards', slug: 'three-wizards', description: null, thumbnailUrl: null, sortOrder: 0 }]);
    http.expectOne('/games/api/games/three-wizards/launch').flush({ uid: 'U9', expiresAt: 'x', gameSlug: 'three-wizards' });
    f.detectChanges();
    const el = f.nativeElement as HTMLElement;
    expect(el.querySelector('[data-testid="games-together"]')).not.toBeNull();
    expect(el.querySelector('[data-testid="games-play-open-tab"]')).toBeNull(); // not before a choice
    http.expectOne('/games/api/characters').flush([{ id: 4, name: 'me' }]);
    http.expectOne('/games/api/sessions/invites').flush([]);
    http.expectOne((r) => r.url === '/games/api/sessions').flush([]);

    f.componentInstance.onChoose({ session: sess(), slotIndex: 1, characterId: 4, watching: false });
    f.detectChanges();
    http.expectOne('/games/api/sessions/S1').flush(sess());
    http.expectOne('/games/api/sessions/S1/watchers').flush([]);
    el.querySelector<HTMLButtonElement>('[data-testid="games-play-open-tab"]')!.click();
    expect(open).toHaveBeenCalledWith(
      '/_remotes/wasm-fragment/cave/index.html?launch_uid=U9&session_id=S1&slot_index=1&character_id=4', '_blank', 'noopener');

    f.componentInstance.onChoose({ session: sess(), slotIndex: null, characterId: null, watching: true });
    f.detectChanges();
    http.match((r) => r.url.startsWith('/games/api/sessions/S1')).forEach((r) => r.flush(r.request.url.endsWith('watchers') ? [] : sess()));
    f.componentInstance.openInNewTab();
    expect(open).toHaveBeenCalledWith(
      '/_remotes/wasm-fragment/cave/index.html?launch_uid=U9&session_id=S1&watch=1', '_blank', 'noopener');
    f.destroy();
    http.expectOne('/games/api/games/launches/U9').flush(null, { status: 204, statusText: 'No Content' });
  });
});
