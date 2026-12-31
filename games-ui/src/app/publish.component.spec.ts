import { provideHttpClient } from '@angular/common/http';
import { HttpTestingController, provideHttpClientTesting } from '@angular/common/http/testing';
import { ComponentFixture, TestBed } from '@angular/core/testing';
import { provideRouter } from '@angular/router';
import { availabilityOf } from './catalog.component';
import { Game } from './games-api.service';
import { PublishComponent } from './publish.component';
import { SESSION_KEY } from './session-roles';

const game = (slug: string, uploaded: boolean): Game => ({
  id: 1, name: slug.toUpperCase(), slug, description: null, thumbnailUrl: null, sortOrder: 0, currentVersionDir: uploaded ? '/v/1' : null,
});

describe('PublishComponent (publishing studio)', () => {
  let http: HttpTestingController;
  let fixture: ComponentFixture<PublishComponent>;
  let vnEntry: string | object;
  beforeEach(() => (vnEntry = { name: 'games-vn-maker' }));
  const el = (): HTMLElement => fixture.nativeElement;
  const q = <T extends HTMLElement>(id: string) => el().querySelector<T>(`[data-testid="${id}"]`);

  function open(roles: string[]) {
    localStorage.setItem(SESSION_KEY, JSON.stringify({ roles }));
    TestBed.configureTestingModule({
      imports: [PublishComponent],
      providers: [provideRouter([]), provideHttpClient(), provideHttpClientTesting()],
    });
    http = TestBed.inject(HttpTestingController);
    fixture = TestBed.createComponent(PublishComponent);
    fixture.detectChanges();
  }
  function loaded(scopes: string[], games: Game[]) {
    http.expectOne('/games-rpg-maker/remoteEntry.json').flush({ name: 'games-rpg-maker' });
    http.expectOne('/games-vn-maker/remoteEntry.json').flush(vnEntry);
    http.expectOne('/games/api/publisher/scopes').flush(scopes.map((gameSlug) => ({ gameSlug, grantedAt: null })));
    http.expectOne('/games/api/games').flush(games);
    fixture.detectChanges();
  }

  afterEach(() => {
    http.verify();
    localStorage.removeItem(SESSION_KEY);
    TestBed.resetTestingModule();
  });

  it('tells a plain member which role is missing, and asks the service nothing', () => {
    open(['user', 'games']);
    expect(q('games-publish-denied')).not.toBeNull();
    expect(q('games-maker-rpg')).toBeNull();
  });

  it('opens both makers at their gateway addresses', () => {
    open(['games', 'games_publisher']);
    loaded([], []);
    expect(q('games-maker-rpg')!.getAttribute('href')).toBe('/games-rpg-maker/');
    expect(q('games-maker-vn')!.getAttribute('href')).toBe('/games-vn-maker/');
  });

  it('says so, instead of linking, where a maker is not served', () => {
    open(['games_admin']);
    vnEntry = '<!doctype html>';
    loaded([], []);
    expect(q('games-maker-rpg')).not.toBeNull();
    expect(q('games-maker-vn')).toBeNull();
    expect(q('games-maker-off-vn')).not.toBeNull();
  });

  it('lists a publisher their own games, published or not; a games admin sees every uploaded one', () => {
    open(['games_publisher']);
    loaded(['mine', 'planned'], [game('mine', true), game('other', true)]);
    expect(q('games-published-mine')!.textContent).toContain('Play');
    expect(q('games-published-planned')!.textContent).toContain('Not published yet');
    expect(q('games-published-other')).toBeNull();
    TestBed.resetTestingModule();

    open(['games_admin']);
    loaded([], [game('other', true), game('built-in', false)]);
    expect(q('games-published-other')).not.toBeNull();
    expect(q('games-published-built-in')).toBeNull();
  });

  it('uploads the chosen zip and shows the reason when it is refused', () => {
    open(['games_publisher']);
    loaded([], []);
    const zip = new File(['x'], 'my-game.zip');
    fixture.componentInstance.file.set(zip);
    fixture.detectChanges();
    q<HTMLButtonElement>('games-upload')!.click();
    const req = http.expectOne('/games/api/admin/games/upload');
    expect((req.request.body as FormData).get('bundle')).toEqual(zip);
    req.flush({ message: 'manifest.json is missing' }, { status: 400, statusText: 'Bad Request' });
    fixture.detectChanges();
    expect(q('games-publish-notice')!.textContent).toContain('manifest.json is missing');
    expect(q('games-publish-notice')!.getAttribute('role')).toBe('alert');
  });

  it('adds a moderator once even when Enter reaches both the picker and the form', () => {
    open(['games_publisher']);
    loaded(['mine'], [game('mine', true)]);
    const c = fixture.componentInstance;
    c.choose(c.games()[0]);
    http.expectOne('/games/api/publisher/games/mine/mods').flush([]);
    c.newModerator = 'user-1';
    c.addModerator(c.games()[0]);
    c.addModerator(c.games()[0]);
    const req = http.expectOne('/games/api/publisher/grant-mod');
    expect(req.request.body).toEqual({ targetCasdoorId: 'user-1', gameSlug: 'mine' });
    req.flush({});
    http.expectOne('/games/api/publisher/games/mine/mods').flush([{ casdoorId: 'user-1', grantedByCasdoorId: null }]);
    fixture.detectChanges();
    expect(q('games-moderators')!.textContent).toContain('user-1');
  });

  it('lets a games admin assign a game, and offers moderators only for games they own', () => {
    open(['games_admin']);
    loaded(['mine'], [game('mine', true), game('other', true)]);
    expect(q('games-published-mine')!.textContent).toContain('Moderators');
    expect(q('games-published-other')!.textContent).not.toContain('Moderators');
    fixture.componentInstance.newPublisher = 'user-2';
    fixture.componentInstance.newPublisherGame = 'new-game';
    q<HTMLButtonElement>('games-allow')!.click();
    const req = http.expectOne('/games/api/admin/role-grants/grant-publisher');
    expect(req.request.body).toEqual({ targetCasdoorId: 'user-2', gameSlug: 'new-game' });
    req.flush({});
    fixture.detectChanges();
    expect(q('games-publish-notice')!.textContent).toContain('new-game');
  });
});

describe('availabilityOf (uploaded games)', () => {
  it('the catalog plays an uploaded game here, and still refuses one nobody serves', () => {
    expect(availabilityOf(game('flatland-vn', true), new Set())).toBe('here');
    expect(availabilityOf(game('rpg-maker', false), new Set())).toBe('unavailable');
  });
});
