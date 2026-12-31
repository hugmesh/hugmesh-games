import { ComponentFixture, TestBed } from '@angular/core/testing';
import { provideHttpClient } from '@angular/common/http';
import { HttpTestingController, provideHttpClientTesting } from '@angular/common/http/testing';

import { ModRemoteComponent } from './mod-remote.component';

/**
 * Wire-format coverage for the federated moderator remote.
 * On init it fans out two requests: /api/mod/scopes and /api/sessions.
 * Stop + kick map to /api/mod/sessions/{id}/{stop|kick} with a body
 * carrying the reason / target.
 */
describe('ModRemoteComponent', () => {
  let comp: ModRemoteComponent;
  let httpMock: HttpTestingController;
  let fixture: ComponentFixture<ModRemoteComponent>;

  beforeEach(() => {
    TestBed.configureTestingModule({
      providers: [provideHttpClient(), provideHttpClientTesting()],
      imports: [ModRemoteComponent],
    });
    fixture = TestBed.createComponent(ModRemoteComponent);
    comp = fixture.componentInstance;
    httpMock = TestBed.inject(HttpTestingController);
    fixture.detectChanges();
    joinStatus(false);
  });

  /** Every load first asks whether this portal takes requests to join. */
  function joinStatus(open: boolean): void {
    httpMock.expectOne('/api/join-requests/status').flush({ open });
  }

  function queue(waiting: object[], decided: object[] = []): void {
    joinStatus(true);
    httpMock.expectOne('/api/mod/join-requests').flush(waiting);
    httpMock.expectOne('/api/mod/join-requests/decided').flush(decided);
  }

  const ada = { id: 7, username: 'ada', displayName: 'Ada', message: '<b>hi</b>', status: 'PENDING',
                requestedAt: '2026-12-31T10:00:00Z', decidedByName: null, decidedAt: null };

  function openQueue(): HTMLElement {
    comp.refresh();
    queue([ada]);
    fixture.detectChanges();
    httpMock.match('/api/mod/scopes'); httpMock.match('/api/sessions');
    return fixture.nativeElement;
  }

  const button = (el: HTMLElement, label: string) =>
    el.querySelector<HTMLButtonElement>(`button[aria-label="${label}"]`)!;

  it('shows who is waiting, with their message as plain text', () => {
    const el = openQueue();
    expect(el.textContent).toContain('People waiting to be let in (1)');
    expect(el.querySelector('.join-message')!.textContent).toBe('<b>hi</b>');
  });

  it('hides the queue on a portal that takes no requests', () => {
    expect(fixture.nativeElement.textContent).not.toContain('waiting to be let in');
    httpMock.expectNone('/api/mod/join-requests');
    httpMock.match('/api/mod/scopes'); httpMock.match('/api/sessions');
  });

  it('lets somebody in, says so and reloads the list', () => {
    const el = openQueue();
    button(el, 'Let ada in').click();
    const req = httpMock.expectOne({ method: 'POST', url: '/api/mod/join-requests/7/let-in' });
    expect(req.request.headers.get('X-Notify')).toBe('silent');
    req.flush({});
    queue([], [{ ...ada, status: 'APPROVED', decidedByName: 'mo', decidedAt: '2026-12-31T11:00:00Z' }]);
    fixture.detectChanges();
    expect(el.textContent).toContain('ada can sign in now.');
    expect(el.textContent).toContain('Nobody is waiting.');
    expect(el.textContent).toContain('let in by mo');
  });

  it('refuses only after a yes', () => {
    const el = openQueue();
    const ask = spyOn(window, 'confirm').and.returnValue(false);
    button(el, 'Refuse ada').click();
    httpMock.expectNone('/api/mod/join-requests/7/refuse');
    ask.and.returnValue(true);
    button(el, 'Refuse ada').click();
    httpMock.expectOne('/api/mod/join-requests/7/refuse').flush({});
    queue([]);
  });

  it('says when somebody else decided first, and when the list cannot be loaded', () => {
    const el = openQueue();
    button(el, 'Let ada in').click();
    httpMock.expectOne('/api/mod/join-requests/7/let-in').flush('', { status: 409, statusText: 'Conflict' });
    joinStatus(true);
    httpMock.expectOne('/api/mod/join-requests').flush('', { status: 500, statusText: 'x' });
    httpMock.expectOne('/api/mod/join-requests/decided').flush([]);
    fixture.detectChanges();
    expect(el.textContent).toContain('already decided');
    expect(el.textContent).toContain('could not be loaded');
  });

  afterEach(() => httpMock.verify());

  it('fetches scopes + sessions on init', () => {
    const scopes = httpMock.expectOne('/api/mod/scopes');
    expect(scopes.request.method).toBe('GET');
    scopes.flush([]);
    const sessions = httpMock.expectOne('/api/sessions');
    expect(sessions.request.method).toBe('GET');
    sessions.flush([]);
  });

  it('stop() POSTs to /api/mod/sessions/{id}/stop with reason', () => {
    spyOn(window, 'confirm').and.returnValue(true);
    comp.stop('s-1');
    const req = httpMock.expectOne('/api/mod/sessions/s-1/stop');
    expect(req.request.method).toBe('POST');
    expect(req.request.body.reason).toBe('mod-stop');
    req.flush(null);
    // refresh fires after success
    joinStatus(false);
    httpMock.expectOne('/api/mod/scopes').flush([]);
    httpMock.expectOne('/api/sessions').flush([]);
  });

  it('kick() POSTs targetCasdoorId + reason to /api/mod/sessions/{id}/kick', () => {
    spyOn(window, 'confirm').and.returnValue(true);
    comp.kick('s-1', 'noisy');
    const req = httpMock.expectOne('/api/mod/sessions/s-1/kick');
    expect(req.request.method).toBe('POST');
    expect(req.request.body.targetCasdoorId).toBe('noisy');
    expect(req.request.body.reason).toBe('mod-kick');
    req.flush(null);
    joinStatus(false);
    httpMock.expectOne('/api/mod/scopes').flush([]);
    httpMock.expectOne('/api/sessions').flush([]);
  });

  it('shows a 403 hint when scopes endpoint forbids', () => {
    httpMock.expectOne('/api/sessions').flush([]);
    const scopes = httpMock.expectOne('/api/mod/scopes');
    scopes.flush('forbidden', { status: 403, statusText: 'Forbidden' });
    expect(comp.errorMessage).toContain('mod or admin');
  });
});
