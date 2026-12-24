import { CommonModule } from '@angular/common';
import { Component, EventEmitter, Input, OnDestroy, OnInit, Output, inject, signal } from '@angular/core';
import { FormsModule } from '@angular/forms';
import { ActivatedRoute, RouterLink } from '@angular/router';
import { mountRoute } from './games.constants';
import {
  InviteRole,
  LiveSession,
  MyCharacter,
  SessionInvite,
  SessionsApiService,
  freeSlot,
} from './sessions-api.service';
import { UserPickerComponent } from './user-picker.component';

/** What the player chose on the play page: alone, or a seat (or a watching place) in a session. */
export interface SessionChoice {
  session: LiveSession | null;
  slotIndex: number | null;
  characterId: number | null;
  watching: boolean;
}

export const SOLO: SessionChoice = { session: null, slotIndex: null, characterId: null, watching: false };

/** Plain words for a failed call: the BFF's 4xx are deliberate, so say what they mean. */
export function describeFailure(err: unknown): string {
  const status = (err as { status?: number })?.status ?? 0;
  switch (status) {
    case 400:
      return 'That request was not valid.';
    case 403:
      return 'That is not allowed for you.';
    case 404:
      return 'That person or session was not found.';
    case 409:
      return 'That seat or character is already taken, or they are already in the game.';
    case 410:
      return 'That game has already ended.';
    default:
      return 'The games service could not be reached. Try again.';
  }
}

/**
 * Invites addressed to the signed-in member. On the catalog it is a list of links to the game; on a game's own
 * page ({@code mode='accept'}) each one can be accepted or declined in place.
 */
@Component({
  selector: 'hug-games-invite-list',
  standalone: true,
  imports: [CommonModule, RouterLink],
  template: `
    @if (invites().length) {
      <section class="hg-panel invites" data-testid="games-invites" aria-label="Game invitations">
        <h2>You have been invited</h2>
        <ul>
          @for (i of invites(); track i.id) {
            <li [attr.data-testid]="'games-invite-' + i.id">
              <span><strong>{{ i.inviter }}</strong> invited you to
                {{ i.role === 'watcher' ? 'watch' : 'play' }} {{ i.gameSlug || 'a game' }}</span>
              @if (mode === 'accept') {
                <button type="button" class="hg-btn hg-btn--primary" (click)="respond(i, true)"
                        [attr.data-testid]="'games-invite-accept-' + i.id" [disabled]="busy()">Accept</button>
                <button type="button" class="hg-btn" (click)="respond(i, false)"
                        [attr.data-testid]="'games-invite-decline-' + i.id" [disabled]="busy()">Decline</button>
              } @else if (i.gameSlug) {
                <a class="hg-btn hg-btn--primary" [routerLink]="['play', i.gameSlug]" [relativeTo]="mount"
                   [attr.data-testid]="'games-invite-open-' + i.id">Open</a>
              }
            </li>
          }
        </ul>
        @if (error()) {
          <p class="hg-notice hg-notice--error" role="alert" data-testid="games-invites-error">{{ error() }}</p>
        }
      </section>
    }
  `,
  styles: [`
    .invites ul { list-style: none; margin: 0; padding: 0; display: grid; gap: .5rem; }
    .invites li { display: flex; gap: .6rem; align-items: center; flex-wrap: wrap; }
    .invites li span { flex: 1 1 14rem; }
  `],
})
export class InviteListComponent implements OnInit {
  private readonly api = inject(SessionsApiService);
  private readonly route = inject(ActivatedRoute);
  readonly mount = mountRoute(this.route);

  /** Only invites to this game (the game's own page); all of them when unset (the catalog). */
  @Input() slug: string | null = null;
  @Input() mode: 'link' | 'accept' = 'link';
  @Output() accepted = new EventEmitter<SessionInvite>();

  readonly invites = signal<SessionInvite[]>([]);
  readonly busy = signal(false);
  readonly error = signal('');

  ngOnInit(): void {
    this.api.myInvites().subscribe({
      next: (list) => this.invites.set((list ?? []).filter((i) => !this.slug || i.gameSlug === this.slug)),
      error: () => this.invites.set([]), // invitations are optional furniture: never block the page on them
    });
  }

  respond(invite: SessionInvite, accept: boolean): void {
    this.busy.set(true);
    this.error.set('');
    this.api.answer(invite.id, accept).subscribe({
      next: () => {
        this.busy.set(false);
        this.invites.update((l) => l.filter((x) => x.id !== invite.id));
        if (accept) this.accepted.emit(invite);
      },
      error: (err) => {
        this.busy.set(false);
        this.error.set(describeFailure(err));
        // A 404/410 means the invite is no longer valid: drop it so it is not offered again.
        const s = (err as { status?: number })?.status;
        if (s === 404 || s === 410) this.invites.update((l) => l.filter((x) => x.id !== invite.id));
      },
    });
  }
}

/** Before the game starts: play alone, start a table, join an open one, or answer an invitation. */
@Component({
  selector: 'hug-games-play-together',
  standalone: true,
  imports: [CommonModule, FormsModule, InviteListComponent],
  template: `
    <section class="hg-panel together" data-testid="games-together" aria-labelledby="games-together-title">
      <h2 id="games-together-title">Play with other members</h2>

      <hug-games-invite-list [slug]="slug" mode="accept" (accepted)="onInviteAccepted($event)"></hug-games-invite-list>

      @if (!character()) {
        <p class="hg-notice hg-notice--warning" role="status" data-testid="games-together-no-character">
          {{ characterError() || 'Setting up your player…' }}
        </p>
      }

      <form class="create" (ngSubmit)="create()" aria-label="Start a table">
        <label for="together-name">Table name</label>
        <input id="together-name" name="tname" [(ngModel)]="tableName" maxlength="120" data-testid="games-together-name" />
        <label for="together-max">Seats</label>
        <select id="together-max" name="tmax" [(ngModel)]="maxPlayers" data-testid="games-together-max">
          @for (n of seatOptions; track n) { <option [ngValue]="n">{{ n }}</option> }
        </select>
        <label for="together-vis">Who can see it</label>
        <select id="together-vis" name="tvis" [(ngModel)]="visibility" data-testid="games-together-visibility">
          <option value="friends">Friends</option>
          <option value="private">Only people I invite</option>
          <option value="public">Everyone</option>
        </select>
        <button type="submit" class="hg-btn hg-btn--primary" data-testid="games-together-create"
                [disabled]="busy() || !character() || !tableName.trim()">Start a table</button>
      </form>

      <h3>Open tables</h3>
      @if (open().length === 0) {
        <p class="hg-muted" data-testid="games-together-none">No open tables right now.</p>
      }
      <ul class="open">
        @for (s of open(); track s.id) {
          <li [attr.data-testid]="'games-together-session-' + s.id">
            <span>{{ s.name }} <span class="hg-muted">({{ s.activePlayers }}/{{ s.maxPlayers }})</span></span>
            <button type="button" class="hg-btn" (click)="join(s)" [disabled]="busy() || !character() || slotFor(s) === null"
                    [attr.data-testid]="'games-together-join-' + s.id">{{ slotFor(s) === null ? 'Full' : 'Join' }}</button>
          </li>
        }
      </ul>

      <p><button type="button" class="hg-btn" (click)="playSolo()" [disabled]="busy()" data-testid="games-together-solo">Play on my own</button></p>

      @if (error()) {
        <p class="hg-notice hg-notice--error" role="alert" data-testid="games-together-error">{{ error() }}</p>
      }
    </section>
  `,
  styles: [`
    .together { display: grid; gap: .8rem; }
    .create { display: grid; grid-template-columns: auto 1fr; gap: .4rem .8rem; align-items: center; max-width: 36rem; }
    .create button { grid-column: 1 / -1; justify-self: start; }
    .open { list-style: none; margin: 0; padding: 0; display: grid; gap: .4rem; }
    .open li { display: flex; gap: .8rem; align-items: center; }
    .open li span { flex: 1; }
  `],
})
export class PlayTogetherComponent implements OnInit {
  private readonly api = inject(SessionsApiService);

  @Input({ required: true }) slug!: string;
  @Input() gameName = '';
  @Output() choose = new EventEmitter<SessionChoice>();

  readonly solo = SOLO;
  readonly seatOptions = [2, 3, 4, 5, 6, 7, 8];
  tableName = '';
  maxPlayers = 2;
  visibility = 'friends';

  readonly character = signal<MyCharacter | null>(null);
  readonly characterError = signal('');
  readonly open = signal<LiveSession[]>([]);
  readonly busy = signal(false);
  readonly error = signal('');

  ngOnInit(): void {
    this.tableName = `${this.gameName || this.slug} table`;
    this.api.myCharacters().subscribe({
      next: (list) => {
        const first = [...(list ?? [])].sort((a, b) => a.id - b.id)[0] ?? null;
        this.character.set(first);
        if (!first) this.characterError.set('You have no player yet. Reload the page to set one up.');
      },
      error: () => this.characterError.set('Your player could not be set up. Reload the page to try again.'),
    });
    this.refreshOpen();
  }

  refreshOpen(): void {
    this.api.listOpen(this.slug).subscribe({
      next: (list) => this.open.set((list ?? []).filter((s) => !s.closedAt)),
      error: () => this.open.set([]),
    });
  }

  slotFor(s: LiveSession): number | null {
    return freeSlot(s);
  }

  create(): void {
    const c = this.character();
    if (!c || this.busy()) return;
    this.busy.set(true);
    this.error.set('');
    this.api
      .create({
        gameSlug: this.slug,
        name: this.tableName.trim(),
        maxPlayers: this.maxPlayers,
        visibility: this.visibility,
        characterId: c.id,
        slotIndex: 0,
      })
      .subscribe({
        next: (session) => {
          this.busy.set(false);
          this.choose.emit({ session, slotIndex: 0, characterId: c.id, watching: false });
        },
        error: (err) => {
          this.busy.set(false);
          this.error.set(describeFailure(err));
        },
      });
  }

  /**
   * Play alone. A launch with no session makes the game post every move as character 1 through the
   * BFF's legacy single-controller path, which a member does not hold (every move answers 403 and the
   * character never moves), so a solo player gets a private one-seat table for their own character.
   * Without a character, or when the table cannot be made, fall back to the plain solo launch.
   */
  playSolo(): void {
    const c = this.character();
    if (!c || this.busy()) {
      this.choose.emit(SOLO);
      return;
    }
    this.busy.set(true);
    this.error.set('');
    this.api
      .create({
        gameSlug: this.slug,
        name: `Solo ${c.name ?? 'play'}`.slice(0, 60),
        maxPlayers: 1,
        visibility: 'private',
        characterId: c.id,
        slotIndex: 0,
      })
      .subscribe({
        next: (session) => {
          this.busy.set(false);
          this.choose.emit({ session, slotIndex: 0, characterId: c.id, watching: false });
        },
        error: () => {
          this.busy.set(false);
          this.choose.emit(SOLO);
        },
      });
  }

  join(s: LiveSession): void {
    const c = this.character();
    const slot = freeSlot(s);
    if (!c || slot === null || this.busy()) return;
    this.busy.set(true);
    this.error.set('');
    this.api.join(s.id, c.id, slot).subscribe({
      next: (session) => {
        this.busy.set(false);
        this.choose.emit({ session, slotIndex: slot, characterId: c.id, watching: false });
      },
      error: (err) => {
        this.busy.set(false);
        this.error.set(describeFailure(err));
        this.refreshOpen();
      },
    });
  }

  /** An accepted invitation: a player invite takes the next seat; a watcher invite just watches. */
  onInviteAccepted(invite: SessionInvite): void {
    this.api.get(invite.sessionId).subscribe({
      next: (session) => {
        if (invite.role === 'watcher') {
          this.choose.emit({ session, slotIndex: null, characterId: null, watching: true });
          return;
        }
        const c = this.character();
        const slot = freeSlot(session);
        if (!c || slot === null) {
          this.error.set(slot === null ? 'That table is full.' : 'Your player is not ready yet.');
          return;
        }
        this.api.join(session.id, c.id, slot).subscribe({
          next: (joined) => this.choose.emit({ session: joined, slotIndex: slot, characterId: c.id, watching: false }),
          error: (err) => this.error.set(describeFailure(err)),
        });
      },
      error: (err) => this.error.set(describeFailure(err)),
    });
  }
}

/** While a session is running: who is seated, who is watching, and inviting more people. */
@Component({
  selector: 'hug-games-session-panel',
  standalone: true,
  imports: [CommonModule, FormsModule, UserPickerComponent],
  template: `
    <section class="hg-panel session" data-testid="games-session" aria-labelledby="games-session-title">
      <h2 id="games-session-title">{{ session.name }}
        @if (watching) { <span class="hg-badge" data-testid="games-session-watching">Watching</span> }
      </h2>
      <p class="hg-muted" data-testid="games-session-members">
        Seats filled: {{ members().length }}/{{ session.maxPlayers }}
      </p>

      @if (!watching) {
        <form class="invite" (ngSubmit)="invite()" aria-label="Invite someone">
          <label for="session-invite-user">Invite a member</label>
          <hug-games-user-picker inputId="session-invite-user" testId="games-session-invite-user"
                                 [(ngModel)]="who" name="who" placeholder="username"
                                 (enterKey)="invite()"></hug-games-user-picker>
          <select name="role" [(ngModel)]="role" aria-label="Invite as" data-testid="games-session-invite-role">
            <option value="player">to play</option>
            <option value="watcher">to watch</option>
          </select>
          <button type="submit" class="hg-btn hg-btn--primary" data-testid="games-session-invite-send"
                  [disabled]="busy() || !who.trim()">Invite</button>
        </form>
        @if (notice()) {
          <p class="hg-notice" role="status" data-testid="games-session-notice">{{ notice() }}</p>
        }
      }

      <h3>Watching now</h3>
      @if (watchers().length === 0) {
        <p class="hg-muted" data-testid="games-session-no-watchers">Nobody is watching.</p>
      }
      <ul data-testid="games-session-watchers">
        @for (w of watchers(); track w.id) { <li>{{ w.name }}</li> }
      </ul>

      <p>
        <button type="button" class="hg-btn" (click)="leave()" data-testid="games-session-leave" [disabled]="busy()">
          {{ watching ? 'Stop watching' : (isCreator ? 'End the game' : 'Leave the game') }}
        </button>
      </p>
      @if (error()) {
        <p class="hg-notice hg-notice--error" role="alert" data-testid="games-session-error">{{ error() }}</p>
      }
    </section>
  `,
  styles: [`
    .session { display: grid; gap: .6rem; }
    .invite { display: flex; gap: .5rem; align-items: center; flex-wrap: wrap; }
    ul { margin: 0; padding-left: 1.2rem; }
  `],
})
export class SessionPanelComponent implements OnInit, OnDestroy {
  private readonly api = inject(SessionsApiService);

  @Input({ required: true }) session!: LiveSession;
  @Input() watching = false;
  /** True when the signed-in member created the session (leaving then ends it for everyone). */
  @Input() isCreator = false;
  @Output() left = new EventEmitter<void>();

  who = '';
  role: InviteRole = 'player';
  readonly members = signal<LiveSession['members']>([]);
  readonly watchers = signal<{ id: string; name: string }[]>([]);
  readonly busy = signal(false);
  readonly notice = signal('');
  readonly error = signal('');
  private timer: ReturnType<typeof setInterval> | null = null;

  ngOnInit(): void {
    this.members.set(this.session.members ?? []);
    this.refresh();
    this.timer = setInterval(() => this.refresh(), 5000);
  }

  ngOnDestroy(): void {
    if (this.timer) clearInterval(this.timer);
  }

  refresh(): void {
    this.api.get(this.session.id).subscribe({ next: (s) => this.members.set(s.members ?? []), error: () => {} });
    this.api.watchers(this.session.id).subscribe({ next: (w) => this.watchers.set(w ?? []), error: () => {} });
  }

  invite(): void {
    const user = this.who.trim();
    if (!user || this.busy()) return;
    this.busy.set(true);
    this.notice.set('');
    this.error.set('');
    this.api.invite(this.session.id, user, this.role).subscribe({
      next: () => {
        this.busy.set(false);
        this.notice.set(`Invited ${user} ${this.role === 'watcher' ? 'to watch' : 'to play'}.`);
        this.who = '';
      },
      error: (err) => {
        this.busy.set(false);
        this.error.set(describeFailure(err));
      },
    });
  }

  leave(): void {
    this.busy.set(true);
    const done = () => {
      this.busy.set(false);
      this.left.emit();
    };
    const call = this.watching
      ? this.api.stopWatching(this.session.id)
      : this.isCreator
        ? this.api.close(this.session.id)
        : this.api.leave(this.session.id);
    // Whatever the server says, the player has chosen to go: leave the page's session view.
    call.subscribe({ next: done, error: done });
  }
}
