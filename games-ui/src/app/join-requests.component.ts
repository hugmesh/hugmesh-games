import { DatePipe } from '@angular/common';
import { Component, OnInit, inject, signal } from '@angular/core';
import { ApiFailure, GamesApiService, JoinRequest, classifyFailure, refusedBy } from './games-api.service';
import { GamesForbiddenComponent, GamesUnreachableComponent } from './status-panels.component';

/**
 * People asking for an account in the games' own sign-in, for games mods and games admins:
 * let them in, or refuse them. Mounted twice, as the member page 'join-requests' (a games mod
 * cannot open the admin area) and as a tab of the admin area. The games BFF is the authority.
 */
@Component({
  selector: 'hug-games-join-requests',
  standalone: true,
  imports: [DatePipe, GamesForbiddenComponent, GamesUnreachableComponent],
  styleUrl: './hg-primitives.scss',
  styles: [
    `
      .people { list-style: none; margin: 0; padding: 0; display: grid; gap: 0.5rem; }
      .person { display: flex; flex-wrap: wrap; align-items: center; gap: 0.75rem; }
      .who { flex: 1 1 16rem; min-width: 0; overflow-wrap: anywhere; }
      .who p { margin: 0.25rem 0 0; }
      .name { display: flex; flex-wrap: wrap; align-items: baseline; gap: 0.1rem 0.6rem; }
      .message { white-space: pre-line; }
      details { margin-top: 1rem; }
      details li { padding: 0.25rem 0; }
    `,
  ],
  template: `
    <section class="hg-page" data-testid="games-join-requests" aria-labelledby="games-join-title">
      <h2 id="games-join-title">People waiting to be let in</h2>
      <p class="hg-muted">
        They asked for an account on the games portal. Until you let them in, they cannot sign in there.
      </p>
      @if (note(); as n) {
        <p class="hg-notice" [class.hg-notice--error]="n.failed" [attr.role]="n.failed ? 'alert' : 'status'"
           data-testid="games-join-note">{{ n.text }}</p>
      }
      @switch (state()) {
        @case ('loading') {
          <p class="hg-panel" role="status" aria-busy="true"><span class="hg-spinner" aria-hidden="true"></span>Loading…</p>
        }
        @case ('forbidden') { <hug-games-forbidden [failure]="failure()"></hug-games-forbidden> }
        @case ('unreachable') { <hug-games-unreachable (retry)="load()"></hug-games-unreachable> }
        @case ('closed') {
          <p class="hg-panel hg-muted" data-testid="games-join-closed">This games portal does not take requests to join.</p>
        }
        @case ('loaded') {
          <ul class="people">
            @for (r of waiting(); track r.id) {
              <li class="hg-panel person" [attr.data-testid]="'games-join-' + r.username">
                <div class="who">
                  <div class="name">
                    <strong>{{ r.displayName }}</strong> <code>{{ r.username }}</code>
                    <span class="hg-muted">asked {{ r.requestedAt | date: 'medium' }}</span>
                  </div>
                  @if (r.message) { <p class="message">{{ r.message }}</p> }
                </div>
                @if (confirming() === r.id) {
                  <span class="hg-inline-confirm" role="group" [attr.aria-label]="'Confirm refusing ' + r.username">
                    <span>Refuse and delete the waiting account?</span>
                    <button type="button" class="hg-btn hg-btn--danger" [disabled]="busy()" (click)="decide(r, 'refuse')">Yes, refuse</button>
                    <button type="button" class="hg-btn" (click)="confirming.set(null)">Cancel</button>
                  </span>
                } @else {
                  <button type="button" class="hg-btn hg-btn--primary" [disabled]="busy()" (click)="decide(r, 'let-in')"
                          [attr.aria-label]="'Let ' + r.username + ' in'">Let in</button>
                  <button type="button" class="hg-btn" [disabled]="busy()" (click)="confirming.set(r.id)"
                          [attr.aria-label]="'Refuse ' + r.username">Refuse</button>
                }
              </li>
            } @empty {
              <li class="hg-panel hg-muted" data-testid="games-join-empty">Nobody is waiting.</li>
            }
          </ul>
          @if (decided().length) {
            <details>
              <summary>Latest decisions</summary>
              <ul class="people">
                @for (r of decided(); track r.id) {
                  <li><code>{{ r.username }}</code> {{ r.status === 'APPROVED' ? 'let in' : 'refused' }}
                    by {{ r.decidedByName || 'unknown' }}, {{ r.decidedAt | date: 'medium' }}</li>
                }
              </ul>
            </details>
          }
        }
      }
    </section>
  `,
})
export class JoinRequestsComponent implements OnInit {
  private readonly api = inject(GamesApiService);

  readonly state = signal<'loading' | 'loaded' | 'closed' | 'forbidden' | 'unreachable'>('loading');
  readonly failure = signal<ApiFailure | null>(null);
  readonly waiting = signal<JoinRequest[]>([]);
  readonly decided = signal<JoinRequest[]>([]);
  readonly note = signal<{ text: string; failed: boolean } | null>(null);
  readonly busy = signal(false);
  /** The request whose Refuse waits for a yes. */
  readonly confirming = signal<number | null>(null);

  ngOnInit(): void {
    this.load();
  }

  load(): void {
    this.api.joinRequests().subscribe({
      next: (rows) => {
        this.waiting.set(rows ?? []);
        this.state.set('loaded');
        this.api.decidedJoinRequests().subscribe({
          next: (done) => this.decided.set(done ?? []),
          error: () => this.decided.set([]),
        });
      },
      error: (err) => {
        const f = classifyFailure(err);
        this.failure.set(f);
        this.state.set(f.kind === 'forbidden' ? 'forbidden' : f.kind === 'notFound' ? 'closed' : 'unreachable');
      },
    });
  }

  decide(r: JoinRequest, decision: 'let-in' | 'refuse'): void {
    if (this.busy()) return;
    this.busy.set(true);
    this.note.set(null);
    this.api.decideJoinRequest(r.id, decision).subscribe({
      next: () => this.finish(decision === 'let-in' ? `${r.username} can sign in now.` : `${r.username} was refused.`, false),
      error: (err) => {
        const f = classifyFailure(err);
        this.finish(
          f.status === 409
            ? `${r.username}: somebody has already decided this, or the account was changed in Casdoor.`
            : f.kind === 'forbidden'
              ? `${refusedBy(f)} the decision on ${r.username} (${f.status}).`
              : `${r.username}: that did not work. Please try again.`,
          true,
        );
      },
    });
  }

  private finish(text: string, failed: boolean): void {
    this.note.set({ text, failed });
    this.busy.set(false);
    this.confirming.set(null);
    this.load();
  }
}
