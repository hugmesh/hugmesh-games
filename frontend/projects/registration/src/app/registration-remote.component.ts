import { Component, inject, signal, ChangeDetectionStrategy } from '@angular/core';
import { HttpClient } from '@angular/common/http';
import { FormControl, FormGroup, ReactiveFormsModule, Validators } from '@angular/forms';
import { RouterLink } from '@angular/router';

/** This page shows its own message, so the host's general error pop-up stays away. */
const SILENT = { headers: { 'X-Notify': 'silent' } };

/**
 * Ask for a games account (decision 030). The BFF creates the account blocked; a games mod
 * or admin lets it in from the moderator console, and only then does signing in work.
 */
@Component({
  selector: 'app-registration-remote',
  standalone: true,
  imports: [ReactiveFormsModule, RouterLink],
  template: `
    <div class="reg-page">
      <div class="reg-card">
        <h1>HugMesh <span>Games</span></h1>
        @switch (status()) {
          @case ('loading') { <p class="info">Loading…</p> }
          @case ('closed') {
            <p class="subtitle" role="status">This portal does not take requests to join. Ask its admin for an account.</p>
          }
          @case ('sent') {
            <p class="success" role="status">Your request is in. A moderator will look at it.</p>
            <p class="subtitle">Once you are let in, sign in with the username and password you just chose.</p>
          }
          @default {
            <p class="subtitle">Ask to join. A moderator lets you in before you can sign in.</p>
            <form [formGroup]="form" (ngSubmit)="submit()">
              <label>Username
                <input formControlName="username" autocomplete="username" maxlength="39"
                       aria-describedby="username-help">
              </label>
              <small id="username-help" class="hint">3 to 39 letters, digits, - or _</small>
              <label>Name others see
                <input formControlName="displayName" autocomplete="nickname" maxlength="60">
              </label>
              <label>Password
                <input formControlName="password" type="password" autocomplete="new-password" maxlength="128"
                       aria-describedby="password-help">
              </label>
              <small id="password-help" class="hint">At least 10 characters</small>
              <label>Message to the moderators (optional)
                <textarea formControlName="message" rows="3" maxlength="500"></textarea>
              </label>
              <p class="error" role="alert">{{ errorMessage() }}</p>
              <button class="provider-btn" type="submit" [disabled]="form.invalid || status() === 'sending'">
                {{ status() === 'sending' ? 'Sending…' : 'Ask to join' }}
              </button>
            </form>
          }
        }
        <p class="hint"><a routerLink="/login">Back to sign in</a></p>
      </div>
    </div>
  `,
  changeDetection: ChangeDetectionStrategy.OnPush,
  styles: [`
    :host { display: block; min-height: 100vh; background: #0a0a12; }
    .reg-page {
      min-height: 100vh; display: flex; align-items: center;
      justify-content: center; padding: 24px;
      background-image: radial-gradient(
        ellipse at 50% 30%,
        rgba(124, 77, 255, 0.15) 0%,
        transparent 65%);
    }
    .reg-card {
      background: #12121e; border: 1px solid #1e1e32;
      border-radius: 16px; padding: 48px 40px; width: 100%;
      max-width: 440px; text-align: center; color: #e8e8f0;
      box-shadow: 0 24px 64px #0009, 0 0 0 1px #7c4dff1a;
    }
    h1 { font-size: 1.8rem; font-weight: 800; margin: 0 0 12px; }
    h1 span { background: linear-gradient(135deg,#7c4dff,#b388ff);
              -webkit-background-clip: text;
              -webkit-text-fill-color: transparent; }
    .subtitle, .hint { color: #a8acc4; font-size: 0.95rem;
                       line-height: 1.5; margin: 0 0 24px; }
    .hint { font-size: 0.85rem; margin-top: 20px; }
    .provider-btn {
      display: inline-flex; align-items: center; justify-content: center;
      gap: 10px; background: #7c4dff; color: #fff; border: none;
      border-radius: 8px; padding: 14px 32px; font-size: 1rem;
      font-weight: 600; cursor: pointer; width: 100%;
      transition: background .2s, transform .1s;
    }
    .provider-btn:hover { background: #8b5cff; }
    form { display: flex; flex-direction: column; gap: 14px; text-align: left; }
    label { color: #a8acc4; font-size: 0.85rem; }
    input, textarea { display: block; width: 100%; box-sizing: border-box; margin-top: 4px;
                      background: rgba(255,255,255,0.04); border: 1px solid #3a3a5a; border-radius: 8px;
                      padding: 12px 14px; color: #e8e8f0; font: inherit; }
    input:focus-visible, textarea:focus-visible, a:focus-visible { outline: 2px solid #b388ff; outline-offset: 2px; }
    form small.hint { margin: -10px 0 0; }
    .provider-btn:disabled { opacity: 0.6; cursor: not-allowed; }
    a { color: #b388ff; }
    .info    { color: #b388ff; }
    .success { color: #4caf50; font-weight: 600; }
    .error   { color: #ff6b6b; }
  `],
})
export class RegistrationRemoteComponent {
  private readonly http = inject(HttpClient);

  readonly status = signal<'loading' | 'closed' | 'open' | 'sending' | 'sent'>('loading');
  readonly errorMessage = signal('');

  readonly form = new FormGroup({
    username: new FormControl('', { nonNullable: true, validators: [
      Validators.required, Validators.pattern(/^[A-Za-z0-9][A-Za-z0-9_-]{2,38}$/)] }),
    displayName: new FormControl('', { nonNullable: true, validators: [
      Validators.required, Validators.pattern(/\S/), Validators.maxLength(60)] }),
    password: new FormControl('', { nonNullable: true, validators: [
      Validators.required, Validators.minLength(10), Validators.maxLength(128)] }),
    message: new FormControl('', { nonNullable: true, validators: [Validators.maxLength(500)] }),
  });

  constructor() {
    this.http.get<{ open: boolean }>('/api/join-requests/status', SILENT).subscribe({
      next: r => this.status.set(r.open ? 'open' : 'closed'),
      error: () => this.status.set('closed'),
    });
  }

  submit(): void {
    if (this.form.invalid || this.status() !== 'open') return;
    this.status.set('sending');
    this.errorMessage.set('');
    this.http.post('/api/join-requests', this.form.getRawValue(), SILENT).subscribe({
      next: () => { this.form.reset(); this.status.set('sent'); },
      error: err => {
        this.status.set('open');
        this.errorMessage.set(
          err?.status === 409 ? 'That username is taken. Please choose another.'
          : err?.status === 429 ? 'Too many tries. Please wait a minute.'
          : err?.status === 503 ? 'Too many people are waiting already. Please try again later.'
          : 'Your request could not be sent. Please try again.');
      },
    });
  }
}
