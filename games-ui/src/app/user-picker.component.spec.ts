import { Component } from '@angular/core';
import { ComponentFixture, TestBed, fakeAsync, flush, tick } from '@angular/core/testing';
import { FormsModule } from '@angular/forms';
import { provideHttpClient } from '@angular/common/http';
import { HttpTestingController, provideHttpClientTesting } from '@angular/common/http/testing';
import { DEBOUNCE_MS, UserPickerComponent } from './user-picker.component';
import { MeshUser } from './friends.model';

@Component({
  standalone: true,
  imports: [FormsModule, UserPickerComponent],
  template: `<hug-games-user-picker inputId="who" testId="input-who" [(ngModel)]="who" (enterKey)="enters = enters + 1" (picked)="last = $event" />`,
})
class HostComponent {
  who = '';
  enters = 0;
  last: MeshUser | null = null;
}

const row = (username: string, roleGroup: MeshUser['roleGroup'], domain: string | null = 'brandx'): MeshUser => ({ username, matrixLocalpart: username, domain, roleGroup });

@Component({
  standalone: true,
  imports: [FormsModule, UserPickerComponent],
  template: `<hug-games-user-picker inputId="grant" valueField="subject" [(ngModel)]="who" />`,
})
class SubjectHostComponent {
  who = '';
}

describe('UserPickerComponent (games)', () => {
  let fixture: ComponentFixture<HostComponent>;
  let http: HttpTestingController;
  let host: HostComponent;

  const input = (): HTMLInputElement => fixture.nativeElement.querySelector('input');
  const type = (text: string) => { input().value = text; input().dispatchEvent(new Event('input')); fixture.detectChanges(); };
  const key = (k: string) => { input().dispatchEvent(new KeyboardEvent('keydown', { key: k, cancelable: true })); fixture.detectChanges(); };
  const search = () => http.expectOne((r) => r.url === '/bff/user/directory/search');

  beforeEach(async () => {
    await TestBed.configureTestingModule({ imports: [HostComponent, SubjectHostComponent], providers: [provideHttpClient(), provideHttpClientTesting()] }).compileComponents();
    http = TestBed.inject(HttpTestingController);
    fixture = TestBed.createComponent(HostComponent);
    host = fixture.componentInstance;
    fixture.detectChanges();
  });
  afterEach(() => http.verify());

  describe("valueField 'subject' (the access-grant box)", () => {
    let sfix: ComponentFixture<SubjectHostComponent>;
    const sinput = (): HTMLInputElement => sfix.nativeElement.querySelector('input');
    const stype = (text: string) => { sinput().value = text; sinput().dispatchEvent(new Event('input')); sfix.detectChanges(); };
    const withSubject = (username: string, subject: string | null): MeshUser => ({ ...row(username, 'member'), subject });

    beforeEach(() => { sfix = TestBed.createComponent(SubjectHostComponent); sfix.detectChanges(); });

    it('lists only people it has a subject for and fills the box with the subject, not the name', fakeAsync(() => {
      stype('al'); tick(DEBOUNCE_MS + 1);
      search().flush([withSubject('alice', '8257e529-0000'), withSubject('alina', null)]);
      sfix.detectChanges();
      const options: HTMLElement[] = Array.from(sfix.nativeElement.querySelectorAll('[role=option]'));
      expect(options.map((o) => o.querySelector('.name')!.textContent)).toEqual(['alice']);
      options[0].dispatchEvent(new MouseEvent('mousedown', { cancelable: true }));
      sfix.detectChanges();
      expect(sfix.componentInstance.who).toBe('8257e529-0000');
      flush();
    }));

    it('offers nothing to a caller the directory returned no subjects to, and a pasted id still works', fakeAsync(() => {
      stype('al'); tick(DEBOUNCE_MS + 1);
      search().flush([withSubject('alice', null)]);
      sfix.detectChanges();
      expect(sfix.nativeElement.querySelector('[role=listbox]')).toBeNull();
      stype('8257e529-aaaa');
      expect(sfix.componentInstance.who).toBe('8257e529-aaaa');
      tick(DEBOUNCE_MS + 1);
      search().flush([]);
      flush();
    }));
  });

  it('keeps the id and test id on the inner combobox input', () => {
    expect(input().id).toBe('who');
    expect(input().getAttribute('data-testid')).toBe('input-who');
    expect(input().getAttribute('role')).toBe('combobox');
  });

  it('sends no lookup under two characters, and debounces to the last fragment', fakeAsync(() => {
    type('a'); tick(DEBOUNCE_MS + 50);
    http.expectNone((r) => r.url === '/bff/user/directory/search');
    type('al'); tick(50); type('ali'); tick(DEBOUNCE_MS + 1);
    const req = search();
    expect(req.request.params.get('q')).toBe('ali');
    req.flush([]);
    flush();
  }));

  it('lists senior roles first with a role badge, and choosing one fills the username', fakeAsync(() => {
    type('al'); tick(DEBOUNCE_MS + 1);
    search().flush([row('zoe', 'member'), row('ann', 'admin'), row('root', 'superadmin'), row('max', 'moderator')]);
    fixture.detectChanges();
    const options: HTMLElement[] = Array.from(fixture.nativeElement.querySelectorAll('[role=option]'));
    expect(options.map((o) => o.querySelector('.name')!.textContent)).toEqual(['root', 'ann', 'max', 'zoe']);
    expect(fixture.nativeElement.querySelector('[data-testid=picker-role-root]').textContent).toContain('Superadmin');
    expect(fixture.nativeElement.querySelector('[data-testid=picker-role-zoe]')).toBeNull();   // a plain member has no badge
    options[1].dispatchEvent(new MouseEvent('mousedown', { cancelable: true }));
    fixture.detectChanges();
    expect(host.who).toBe('ann');
    expect(host.last!.roleGroup).toBe('admin');
    expect(fixture.nativeElement.querySelector('[role=listbox]')).toBeNull();
    flush();
  }));

  it('arrow keys move, Enter picks the highlighted one (not the parent submit), Escape closes', fakeAsync(() => {
    type('al'); tick(DEBOUNCE_MS + 1);
    search().flush([row('ann', 'member'), row('bea', 'member')]);
    key('ArrowDown'); key('ArrowDown');
    expect(input().getAttribute('aria-activedescendant')).toContain('-opt-1');
    key('Enter');
    expect(host.who).toBe('bea');
    expect(host.enters).toBe(0);
    type('al'); tick(DEBOUNCE_MS + 1);
    search().flush([row('ann', 'member')]);
    key('Escape');
    expect(fixture.nativeElement.querySelector('[role=listbox]')).toBeNull();
    key('Enter');
    expect(host.enters).toBe(1);
    flush();
  }));

  it('ignores a slow answer for an older fragment', fakeAsync(() => {
    type('ali'); tick(DEBOUNCE_MS + 1);
    const first = search();
    type('alic'); tick(DEBOUNCE_MS + 1);
    const second = search();
    second.flush([row('alice', 'member')]);
    first.flush([row('ali', 'member'), row('alina', 'member')]);
    fixture.detectChanges();
    expect(fixture.nativeElement.querySelectorAll('[role=option]').length).toBe(1);
    flush();
  }));

  it('a failed lookup leaves typing a full username working and says so', fakeAsync(() => {
    type('ali'); tick(DEBOUNCE_MS + 1);
    search().flush('nope', { status: 429, statusText: 'Too Many Requests' });
    fixture.detectChanges();
    expect(fixture.nativeElement.querySelector('[role=listbox]')).toBeNull();
    expect(fixture.nativeElement.querySelector('[data-testid=picker-status]').textContent).toContain('full username');
    type('carol');
    expect(host.who).toBe('carol');
    tick(DEBOUNCE_MS + 1);
    search().flush([]);
    flush();
  }));
});
