import { provideHttpClient } from '@angular/common/http';
import { HttpTestingController, provideHttpClientTesting } from '@angular/common/http/testing';
import { ComponentFixture, TestBed } from '@angular/core/testing';
import { JoinRequestsComponent } from './join-requests.component';
import { canLetPlayersIn } from './session-roles';

const ADA = {
  id: 7, username: 'ada', displayName: 'Ada', message: '<b>hi</b>', status: 'PENDING',
  requestedAt: '2026-12-31T10:00:00Z', decidedByName: null, decidedAt: null,
};
const QUEUE = '/games/api/mod/join-requests';

describe('JoinRequestsComponent', () => {
  let http: HttpTestingController;
  let fixture: ComponentFixture<JoinRequestsComponent>;
  const el = (): HTMLElement => fixture.nativeElement;
  const button = (label: string) =>
    Array.from(el().querySelectorAll('button')).find((b) => (b.getAttribute('aria-label') ?? b.textContent!.trim()) === label)!;

  beforeEach(() => {
    TestBed.configureTestingModule({
      imports: [JoinRequestsComponent],
      providers: [provideHttpClient(), provideHttpClientTesting()],
    });
    http = TestBed.inject(HttpTestingController);
    fixture = TestBed.createComponent(JoinRequestsComponent);
    fixture.detectChanges();
  });

  afterEach(() => http.verify());

  function load(rows: object[], done: object[] = []): void {
    http.expectOne(QUEUE).flush(rows);
    http.expectOne(QUEUE + '/decided').flush(done);
    fixture.detectChanges();
  }

  function refuseQueue(status: number): void {
    http.expectOne(QUEUE).flush('', { status, statusText: 'x' });
    fixture.detectChanges();
  }

  it('shows who is waiting, with their message as plain text', () => {
    load([ADA]);
    expect(el().querySelector('[data-testid="games-join-ada"] .message')!.textContent).toBe('<b>hi</b>');
  });

  it('lets somebody in, says so, and lists the decision', () => {
    load([ADA]);
    button('Let ada in').click();
    http.expectOne({ method: 'POST', url: QUEUE + '/7/let-in' }).flush({});
    load([], [{ ...ADA, status: 'APPROVED', decidedByName: 'mo', decidedAt: '2026-12-31T11:00:00Z' }]);
    expect(el().querySelector('[data-testid="games-join-note"]')!.textContent).toContain('ada can sign in now.');
    expect(el().querySelector('[data-testid="games-join-empty"]')).not.toBeNull();
    expect(el().textContent).toContain('by mo');
  });

  it('refuses only after a yes', () => {
    load([ADA]);
    button('Refuse ada').click();
    fixture.detectChanges();
    http.expectNone(QUEUE + '/7/refuse');
    button('Yes, refuse').click();
    http.expectOne({ method: 'POST', url: QUEUE + '/7/refuse' }).flush({});
    load([]);
    expect(el().textContent).toContain('ada was refused.');
  });

  it('says when somebody else decided first', () => {
    load([ADA]);
    button('Let ada in').click();
    http.expectOne(QUEUE + '/7/let-in').flush('', { status: 409, statusText: 'Conflict' });
    load([]);
    expect(el().querySelector('[role="alert"]')!.textContent).toContain('already decided');
  });

  it('says when the portal takes no requests', () => {
    refuseQueue(404);
    expect(el().querySelector('[data-testid="games-join-closed"]')).not.toBeNull();
  });

  it('shows a refusal and an outage as such', () => {
    refuseQueue(403);
    expect(el().querySelector('[data-testid="games-forbidden"]')).not.toBeNull();
    fixture.componentInstance.load();
    refuseQueue(503);
    expect(el().querySelector('[data-testid="games-unreachable"]')).not.toBeNull();
  });

  it('is offered to games mods and games admins only', () => {
    load([]);
    expect(canLetPlayersIn(['games', 'games_mod'])).toBeTrue();
    expect(canLetPlayersIn(['games_admin'])).toBeTrue();
    expect(canLetPlayersIn(['games', 'mod', 'admin', 'games_publisher'])).toBeFalse();
  });
});
