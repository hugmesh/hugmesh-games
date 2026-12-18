import { ChangeDetectionStrategy, Component, DestroyRef, OnInit, inject, input, output, signal } from '@angular/core';
import { FormsModule } from '@angular/forms';
import { takeUntilDestroyed } from '@angular/core/rxjs-interop';
import { Subject, of } from 'rxjs';
import { catchError, debounceTime, distinctUntilChanged, switchMap } from 'rxjs/operators';
import {
  InviteRole, MultiplayerSessionService, SessionInvite, SessionWatcher, UserHit,
} from '../services/multiplayer-session.service';
import { NotificationService } from '../services/notification.service';
import { FederationService, FederationRemote } from '../services/federation.service';

/**
 * Invite people to the session the player is in, and see who is watching.
 *
 * <p>Works for every multiplayer game: it only knows the session id. A name typed here is searched
 * (two letters or more) and the person picked is invited as a player (they may take a seat) or as a
 * watcher (read-only: they get the live view but no seat and no controls). The BFF leaves out
 * yourself and anyone either side has blocked.
 */
@Component({
  selector: 'app-session-invites',
  standalone: true,
  imports: [FormsModule],
  changeDetection: ChangeDetectionStrategy.Eager,
  templateUrl: './session-invites.component.html',
})
export class SessionInvitesComponent implements OnInit {
  private readonly svc = inject(MultiplayerSessionService);
  private readonly notify = inject(NotificationService);
  private readonly destroyRef = inject(DestroyRef);

  /** The session to invite people to. */
  readonly sessionId = input.required<string>();

  query = '';
  role: InviteRole = 'watcher';
  readonly hits = signal<UserHit[]>([]);
  readonly watchers = signal<SessionWatcher[]>([]);
  readonly busy = signal(false);

  private readonly typed = new Subject<string>();

  ngOnInit(): void {
    this.typed.pipe(
      debounceTime(250),
      distinctUntilChanged(),
      switchMap(q => q.trim().length < 2
        ? of<UserHit[]>([])
        : this.svc.searchUsers(q.trim()).pipe(catchError(() => of<UserHit[]>([])))),
      takeUntilDestroyed(this.destroyRef),
    ).subscribe(h => this.hits.set(h));
    this.refreshWatchers();
  }

  onType(): void { this.typed.next(this.query); }

  refreshWatchers(): void {
    this.svc.watchers(this.sessionId()).pipe(catchError(() => of<SessionWatcher[]>([])))
      .subscribe(w => this.watchers.set(w));
  }

  invite(hit: UserHit): void {
    this.busy.set(true);
    this.svc.invite(this.sessionId(), hit.name, this.role).subscribe({
      next: () => {
        this.busy.set(false);
        this.notify.success(`Invited ${hit.name} as a ${this.role}.`);
        this.query = '';
        this.hits.set([]);
      },
      error: e => {
        this.busy.set(false);
        const msg = e?.error?.message ?? e?.error?.error ?? 'could not invite that person';
        this.notify.warn(`${hit.name}: ${msg}`);
      },
    });
  }
}

/** Banner of invitations waiting for the signed-in player, with accept / decline. */
@Component({
  selector: 'app-pending-invites',
  standalone: true,
  changeDetection: ChangeDetectionStrategy.Eager,
  template: `
    @if (invites().length) {
      <section class="pending-invites" aria-label="Session invitations">
        <h4>You have been invited</h4>
        <ul role="list">
          @for (i of invites(); track i.id) {
            <li>
              <span><strong>{{ i.inviter }}</strong> invited you to
                {{ i.role === 'watcher' ? 'watch' : 'play in' }} a session.</span>
              <button type="button" (click)="answer(i, true)">{{ i.role === 'watcher' ? 'Watch' : 'Accept' }}</button>
              <button type="button" (click)="answer(i, false)">Decline</button>
            </li>
          }
        </ul>
      </section>
    }
  `,
})
export class PendingInvitesComponent implements OnInit {
  private readonly svc = inject(MultiplayerSessionService);
  private readonly notify = inject(NotificationService);
  private readonly federation = inject(FederationService);

  readonly invites = signal<SessionInvite[]>([]);

  /** Emitted with the accepted invitation so the host can open the session. */
  readonly accepted = output<SessionInvite>();

  ngOnInit(): void { this.refresh(); }

  refresh(): void {
    this.svc.myInvites().pipe(catchError(() => of<SessionInvite[]>([])))
      .subscribe(l => this.invites.set(l));
  }

  answer(i: SessionInvite, accept: boolean): void {
    this.svc.answerInvite(i.id, accept).subscribe({
      next: r => {
        this.invites.update(l => l.filter(x => x.id !== i.id));
        if (accept) {
          this.accepted.emit(r);
          if (i.role === 'watcher') {
            this.openViewer(r);
          } else {
            this.notify.success('Invitation accepted: join the session.');
          }
        }
      },
      error: () => {
        this.invites.update(l => l.filter(x => x.id !== i.id));
        this.notify.warn('That invitation is no longer open.');
      },
    });
  }

  /**
   * Open a read-only view of the session. Web-native games (a `wasm-game` federation row: chess and
   * the other board games) are a static frame, so a watcher opens it with {@code watch=1} in a new
   * tab: it renders the host's relayed events and sends nothing. A Godot title has no read-only
   * frame yet, so the watcher is told so instead of being dropped into a seat it was not given.
   */
  private openViewer(inv: SessionInvite): void {
    this.federation.webNativeByGameSlug().subscribe({
      next: (map: Map<string, FederationRemote>) => {
        const remote = map.get(inv.gameSlug);
        if (!remote) {
          this.notify.info('You are on the watch list for this session.',
            'A live view for this game is not available yet.');
          return;
        }
        const sep = remote.remoteEntryUrl.includes('?') ? '&' : '?';
        const url = `${remote.remoteEntryUrl}${sep}session_id=${encodeURIComponent(inv.sessionId)}&watch=1`;
        window.open(url, '_blank', 'noopener');
        this.notify.success('You are watching.');
      },
      error: () => this.notify.warn('Could not open the live view.'),
    });
  }
}
