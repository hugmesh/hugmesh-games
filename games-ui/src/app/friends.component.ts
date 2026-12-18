import { CommonModule } from '@angular/common';
import { Component, OnInit, computed, inject, signal } from '@angular/core';
import { FormsModule } from '@angular/forms';
import { HttpErrorResponse } from '@angular/common/http';
import { forkJoin, of } from 'rxjs';
import { catchError } from 'rxjs/operators';
import { FriendsApiService } from './friends-api.service';
import { ApiFailure, classifyFailure } from './games-api.service';
import { GamesForbiddenComponent, GamesUnreachableComponent } from './status-panels.component';
import { UserPickerComponent } from './user-picker.component';
import { MeshUser, PeopleGroup, Person, Relationship, bareName, groupPeople, toPerson } from './friends.model';

export type FriendsState = 'loading' | 'loaded' | 'error' | 'forbidden';

/** What to tell the member about a failed write, in their words. */
export function writeFailureMessage(err: unknown, who: string): string {
  if (err instanceof HttpErrorResponse) {
    if (err.status === 404) return `No one named "${who}" was found.`;
    if (err.status === 400) return 'Type the name of the person first.';
    if (err.status === 409 || err.status === 422) return `That is not possible with "${who}" right now.`;
    if (err.status === 429) return 'Slow down a little and try again.';
    if (err.status === 401 || err.status === 403) return 'You are not allowed to do that.';
  }
  return 'Could not reach the games service. Try again in a moment.';
}

/**
 * The Friends panel: find people by name (own domain; every domain for a superadmin), send and answer friend
 * requests, and see who you have, DIVIDED UNDER THEIR ROLE (superadmins, admins, moderators, members). Roles come
 * from the member directory's public tier, never a raw role list; anyone the directory does not know is shown
 * as a member.
 */
@Component({
  selector: 'hug-games-friends',
  standalone: true,
  imports: [CommonModule, FormsModule, UserPickerComponent, GamesForbiddenComponent, GamesUnreachableComponent],
  templateUrl: './friends.component.html',
  styleUrl: './friends.component.scss',
})
export class FriendsComponent implements OnInit {
  private readonly api = inject(FriendsApiService);

  readonly state = signal<FriendsState>('loading');
  readonly failure = signal<ApiFailure | null>(null);
  readonly friends = signal<Person[]>([]);
  readonly incoming = signal<Person[]>([]);
  readonly outgoing = signal<Person[]>([]);
  readonly notice = signal('');
  readonly noticeIsError = signal(false);
  readonly busy = signal(false);

  newFriend = '';

  readonly friendGroups = computed<PeopleGroup[]>(() => groupPeople(this.friends()));
  readonly incomingGroups = computed<PeopleGroup[]>(() => groupPeople(this.incoming()));
  readonly outgoingGroups = computed<PeopleGroup[]>(() => groupPeople(this.outgoing()));

  ngOnInit(): void {
    this.load();
  }

  load(): void {
    this.state.set('loading');
    forkJoin({
      friends: this.api.friends(),
      incoming: this.api.incoming(),
      outgoing: this.api.outgoing(),
    }).subscribe({
      next: ({ friends, incoming, outgoing }) => this.label(friends, incoming, outgoing),
      error: (err) => {
        const f = classifyFailure(err);
        this.failure.set(f);
        this.state.set(f.kind === 'forbidden' ? 'forbidden' : 'error');
      },
    });
  }

  /** Label everyone with their role group in ONE directory lookup; if that fails they are all plain members. */
  private label(friends: Relationship[], incoming: Relationship[], outgoing: Relationship[]): void {
    const friendNames = friends.map((r) => r.otherName);
    const inNames = incoming.map((r) => r.userName);    // the requester is the row's user side
    const outNames = outgoing.map((r) => r.otherName);
    const names = [...new Set([...friendNames, ...inNames, ...outNames].map(bareName))].filter(Boolean);
    const lookup$ = names.length ? this.api.lookup(names).pipe(catchError(() => of([] as MeshUser[]))) : of([] as MeshUser[]);
    lookup$.subscribe((rows) => {
      const directory = new Map(rows.map((u) => [u.username, u] as const));
      this.friends.set(friendNames.map((n) => toPerson(n, directory)));
      this.incoming.set(inNames.map((n) => toPerson(n, directory)));
      this.outgoing.set(outNames.map((n) => toPerson(n, directory)));
      this.state.set('loaded');
    });
  }

  add(): void {
    const who = this.newFriend.trim();
    if (!who) {
      this.say('Type the name of the person first.', true);
      return;
    }
    this.write(this.api.request(who), who, (r) =>
      r?.relationship === 'friend' ? `You and ${who} are now friends.` : `Friend request sent to ${who}.`,
      () => { this.newFriend = ''; });
  }

  accept(p: Person): void {
    this.write(this.api.accept(p.name), p.name, () => `You and ${p.name} are now friends.`);
  }

  /** Decline a request, withdraw one you sent, or remove a friend: the same call. */
  remove(p: Person, what: 'decline' | 'withdraw' | 'remove'): void {
    const text = { decline: `Declined ${p.name}.`, withdraw: `Withdrew your request to ${p.name}.`, remove: `Removed ${p.name} from your friends.` }[what];
    this.write(this.api.remove(p.name), p.name, () => text);
  }

  private write<T>(call: import('rxjs').Observable<T>, who: string, ok: (r: T) => string, after?: () => void): void {
    this.busy.set(true);
    call.subscribe({
      next: (r) => {
        this.busy.set(false);
        after?.();
        this.say(ok(r), false);
        this.load();
      },
      error: (err) => {
        this.busy.set(false);
        this.say(writeFailureMessage(err, who), true);
      },
    });
  }

  private say(text: string, isError: boolean): void {
    this.notice.set(text);
    this.noticeIsError.set(isError);
  }
}
