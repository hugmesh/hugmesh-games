import { ComponentFixture, TestBed, fakeAsync, flush, tick } from '@angular/core/testing';
import { provideHttpClient } from '@angular/common/http';
import { HttpTestingController, TestRequest, provideHttpClientTesting } from '@angular/common/http/testing';
import { HttpErrorResponse } from '@angular/common/http';
import { FriendsComponent, writeFailureMessage } from './friends.component';
import { MeshUser, Relationship, bareName } from './friends.model';

const rel = (userName: string, otherName: string, relationship = 'friend'): Relationship =>
  ({ id: 1, userCasdoorId: 'u-' + userName, userName, otherCasdoorId: 'o-' + otherName, otherName, relationship });
const person = (username: string, roleGroup: MeshUser['roleGroup']): MeshUser => ({ username, matrixLocalpart: username, domain: 'brandx', roleGroup });

describe('FriendsComponent', () => {
  let fixture: ComponentFixture<FriendsComponent>;
  let component: FriendsComponent;
  let http: HttpTestingController;
  const el = (): HTMLElement => fixture.nativeElement;
  const q = (id: string) => el().querySelector(`[data-testid="${id}"]`) as HTMLElement | null;
  const R = '/games/api/relationships';

  /** Answer the initial three lists and the one directory lookup. */
  function loadWith(friends: Relationship[], incoming: Relationship[], outgoing: Relationship[], directory: MeshUser[] | 'fail') {
    http.expectOne(`${R}/friends`).flush(friends);
    http.expectOne(`${R}/friends/incoming`).flush(incoming);
    http.expectOne(`${R}/friends/outgoing`).flush(outgoing);
    const names = friends.map((r) => r.otherName).concat(incoming.map((r) => r.userName), outgoing.map((r) => r.otherName));
    if (names.length) {
      const req: TestRequest = http.expectOne((r) => r.url === '/bff/user/directory/lookup');
      expect(req.request.params.getAll('names')!.sort()).toEqual([...new Set(names.map(bareName))].sort());
      if (directory === 'fail') req.flush('x', { status: 500, statusText: 'err' }); else req.flush(directory);
    }
    fixture.detectChanges();
  }

  beforeEach(async () => {
    await TestBed.configureTestingModule({ imports: [FriendsComponent], providers: [provideHttpClient(), provideHttpClientTesting()] }).compileComponents();
    http = TestBed.inject(HttpTestingController);
    fixture = TestBed.createComponent(FriendsComponent);
    component = fixture.componentInstance;
    fixture.detectChanges();
  });
  afterEach(() => http.verify());

  it('divides friends under role headings, most senior first, and shows the requester of an incoming request', () => {
    loadWith(
      [rel('me', 'zoe'), rel('me', 'ann'), rel('me', 'root'), rel('me', 'max')],
      [rel('dina', 'me', 'friend_request')],
      [rel('me', 'ola', 'friend_request')],
      [person('root', 'superadmin'), person('ann', 'admin'), person('max', 'moderator'), person('zoe', 'member'), person('dina', 'member'), person('ola', 'moderator')],
    );
    const headings = Array.from(el().querySelectorAll('[data-testid=friends-list] h3.role')).map((h) => h.textContent!.trim().replace(/\s+/g, ' '));
    expect(headings).toEqual(['Superadmins 1', 'Admins 1', 'Moderators 1', 'Members 1']);
    expect(q('incoming-dina')).not.toBeNull();         // the requester is the row's user side
    expect(q('outgoing-ola')).not.toBeNull();          // the target is the row's other side
    expect(q('outgoing-group-moderator')).not.toBeNull();
    expect(q('friends-empty')).toBeNull();
  });

  it('shows people the directory does not know as plain members, and still loads when the lookup fails', () => {
    loadWith([rel('me', 'stranger (brand-y)')], [], [], 'fail');
    expect(q('friends-group-member')).not.toBeNull();
    expect(q('friend-stranger')).not.toBeNull();
    expect(q('friend-stranger')!.textContent).toContain('stranger (brand-y)');
    expect(component.state()).toBe('loaded');
  });

  it('says so when there are no friends and skips the directory call entirely', () => {
    loadWith([], [], [], []);
    expect(q('friends-empty')).not.toBeNull();
    http.expectNone((r) => r.url === '/bff/user/directory/lookup');
  });

  it('sends a request with the typed bare name, reports it, clears the box and reloads', fakeAsync(() => {
    loadWith([], [], [], []);
    component.newFriend = ' alice ';
    component.add();
    const req = http.expectOne(`${R}/friends/request`);
    expect(req.request.body).toEqual({ other: 'alice' });
    req.flush(rel('me', 'alice', 'friend_request'));
    expect(component.notice()).toBe('Friend request sent to alice.');
    expect(component.noticeIsError()).toBeFalse();
    expect(component.newFriend).toBe('');
    http.expectOne(`${R}/friends`).flush([]);
    http.expectOne(`${R}/friends/incoming`).flush([]);
    http.expectOne(`${R}/friends/outgoing`).flush([]);
    flush(); tick();
  }));

  it('tells the member when a request turned into a friendship (the other side had asked first)', () => {
    loadWith([], [], [], []);
    component.newFriend = 'bob';
    component.add();
    http.expectOne(`${R}/friends/request`).flush(rel('me', 'bob', 'friend'));
    expect(component.notice()).toBe('You and bob are now friends.');
    http.expectOne(`${R}/friends`).flush([]); http.expectOne(`${R}/friends/incoming`).flush([]); http.expectOne(`${R}/friends/outgoing`).flush([]);
  });

  it('asks for a name when the box is empty and sends nothing', () => {
    loadWith([], [], [], []);
    component.newFriend = '   ';
    component.add();
    http.expectNone(`${R}/friends/request`);
    expect(component.notice()).toBe('Type the name of the person first.');
    expect(component.noticeIsError()).toBeTrue();
  });

  it('accepts and declines by bare name, and names the person in the outcome', () => {
    loadWith([], [rel('dina', 'me', 'friend_request')], [], [person('dina', 'member')]);
    component.accept(component.incoming()[0]);
    const acc = http.expectOne(`${R}/friends/accept`);
    expect(acc.request.body).toEqual({ other: 'dina' });
    acc.flush(rel('me', 'dina'));
    expect(component.notice()).toBe('You and dina are now friends.');
    http.expectOne(`${R}/friends`).flush([]); http.expectOne(`${R}/friends/incoming`).flush([]); http.expectOne(`${R}/friends/outgoing`).flush([]);

    component.remove({ name: 'dina', display: 'dina', group: 'member' }, 'decline');
    http.expectOne(`${R}/friends/remove`).flush({});
    expect(component.notice()).toBe('Declined dina.');
    http.expectOne(`${R}/friends`).flush([]); http.expectOne(`${R}/friends/incoming`).flush([]); http.expectOne(`${R}/friends/outgoing`).flush([]);
  });

  it('turns a write failure into a plain sentence and keeps the box as typed', () => {
    loadWith([], [], [], []);
    component.newFriend = 'ghost';
    component.add();
    http.expectOne(`${R}/friends/request`).flush('nope', { status: 404, statusText: 'Not Found' });
    expect(component.notice()).toBe('No one named "ghost" was found.');
    expect(component.noticeIsError()).toBeTrue();
    expect(component.newFriend).toBe('ghost');
  });

  it('shows the forbidden panel when the games service refuses the member', () => {
    http.expectOne(`${R}/friends`).flush('no', { status: 403, statusText: 'Forbidden' });
    http.match(`${R}/friends/incoming`); http.match(`${R}/friends/outgoing`);
    fixture.detectChanges();
    expect(component.state()).toBe('forbidden');
  });

});

describe('writeFailureMessage', () => {
  const e = (status: number) => new HttpErrorResponse({ status, url: '/x' });

  it('maps write failures to member-friendly sentences', () => {
    expect(writeFailureMessage(e(404), 'x')).toContain('No one named');
    expect(writeFailureMessage(e(400), 'x')).toContain('Type the name');
    expect(writeFailureMessage(e(429), 'x')).toContain('Slow down');
    expect(writeFailureMessage(e(403), 'x')).toContain('not allowed');
    expect(writeFailureMessage(e(0), 'x')).toContain('Could not reach');
    expect(writeFailureMessage(new Error('boom'), 'x')).toContain('Could not reach');
  });
});
