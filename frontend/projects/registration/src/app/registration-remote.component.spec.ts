import { ComponentFixture, TestBed } from '@angular/core/testing';
import { provideHttpClient } from '@angular/common/http';
import { HttpTestingController, provideHttpClientTesting } from '@angular/common/http/testing';
import { provideRouter } from '@angular/router';

import { RegistrationRemoteComponent } from './registration-remote.component';

describe('RegistrationRemoteComponent', () => {
  let fixture: ComponentFixture<RegistrationRemoteComponent>;
  let http: HttpTestingController;
  let el: HTMLElement;

  beforeEach(() => {
    TestBed.configureTestingModule({
      providers: [provideHttpClient(), provideHttpClientTesting(), provideRouter([])],
      imports: [RegistrationRemoteComponent],
    });
    fixture = TestBed.createComponent(RegistrationRemoteComponent);
    http = TestBed.inject(HttpTestingController);
    el = fixture.nativeElement;
  });

  afterEach(() => http.verify());

  function start(open: boolean): void {
    http.expectOne('/api/join-requests/status').flush({ open });
    fixture.detectChanges();
  }

  function fill(username = 'ada', password = 'long-enough-pw'): void {
    fixture.componentInstance.form.setValue({ username, displayName: 'Ada', password, message: '' });
    fixture.detectChanges();
  }

  const button = () => el.querySelector<HTMLButtonElement>('button')!;

  it('sends the request, then says a moderator will look and forgets the password', () => {
    start(true);
    fill();
    button().click();
    const req = http.expectOne({ method: 'POST', url: '/api/join-requests' });
    expect(req.request.body.username).toBe('ada');
    req.flush({ status: 'PENDING' });
    fixture.detectChanges();
    expect(el.textContent).toContain('A moderator will look at it');
    expect(fixture.componentInstance.form.value.password).toBe('');
  });

  it('cannot send a bad username or a short password', () => {
    start(true);
    for (const [name, pw] of [['a b', 'long-enough-pw'], ['ab', 'long-enough-pw'], ['ada', 'short']]) {
      fill(name, pw);
      expect(button().disabled).withContext(`${name} ${pw}`).toBeTrue();
    }
  });

  it('keeps the form when the username is taken', () => {
    start(true);
    fill();
    button().click();
    http.expectOne('/api/join-requests').flush('', { status: 409, statusText: 'Conflict' });
    fixture.detectChanges();
    expect(el.textContent).toContain('That username is taken');
    expect(button().disabled).toBeFalse();
  });

  it('shows no form on a portal that takes no requests', () => {
    start(false);
    expect(el.querySelector('form')).toBeNull();
    expect(el.textContent).toContain('does not take requests to join');
  });
});
