import { HttpErrorResponse } from '@angular/common/http';
import { Component, OnInit, inject, signal } from '@angular/core';
import { FormsModule } from '@angular/forms';
import { ActivatedRoute, RouterLink } from '@angular/router';
import { forkJoin } from 'rxjs';
import { Game, GameModerator, GamesApiService } from './games-api.service';
import { mountRoute } from './games.constants';
import { canPublishGames, isGamesAdminSession, sessionRoles } from './session-roles';
import { GamesUnreachableComponent } from './status-panels.component';
import { UserPickerComponent } from './user-picker.component';

/** The makers are apps of their own behind the gateway, so these are full page loads. */
export const MAKERS = [
  {
    id: 'rpg',
    remote: 'games-rpg-maker',
    name: 'RPG Maker',
    text: 'Areas, rooms, buildings, shops, items and characters. Players walk around it in 3D.',
  },
  {
    id: 'vn',
    remote: 'games-vn-maker',
    name: 'Visual Novel Maker',
    text: 'Acts, scenes, a cast with portraits, dialogue and choices. Includes a preview.',
  },
] as const;

/** A game this person can manage here. `game` is null until its first version is published. */
export interface PublishedGame {
  slug: string;
  name: string;
  game: Game | null;
  /** The caller owns it; the service lets only the owner manage its moderators. */
  owned: boolean;
}

/**
 * The publishing studio, path 'publish' (host mount /games/publish): open a maker, see the
 * games you publish, upload a finished game, choose a game's moderators. The page is offered to
 * publishers and games admins; the games BFF makes the real decision on every call.
 */
@Component({
  selector: 'hug-games-publish',
  standalone: true,
  imports: [FormsModule, RouterLink, GamesUnreachableComponent, UserPickerComponent],
  templateUrl: './publish.component.html',
  styleUrl: './publish.component.scss',
})
export class PublishComponent implements OnInit {
  private readonly api = inject(GamesApiService);

  readonly mount = mountRoute(inject(ActivatedRoute));
  readonly makers = MAKERS;
  readonly allowed = canPublishGames(sessionRoles());
  readonly isAdmin = isGamesAdminSession(sessionRoles());

  /** Which makers this site serves; undefined while the check runs. */
  readonly served = signal<Readonly<Record<string, boolean>>>({});

  readonly state = signal<'loading' | 'loaded' | 'error'>('loading');
  readonly games = signal<PublishedGame[]>([]);
  readonly notice = signal<{ text: string; error: boolean } | null>(null);
  readonly busy = signal(false);
  readonly file = signal<File | null>(null);

  readonly selected = signal<PublishedGame | null>(null);
  readonly moderators = signal<GameModerator[]>([]);
  newModerator = '';
  newPublisher = '';
  newPublisherGame = '';

  ngOnInit(): void {
    if (!this.allowed) return;
    for (const m of MAKERS) {
      this.api.makerServed(m.remote).subscribe((ok) => this.served.update((s) => ({ ...s, [m.id]: ok })));
    }
    this.load();
  }

  load(): void {
    forkJoin({ scopes: this.api.publisherScopes(), games: this.api.listGames() }).subscribe({
      next: ({ scopes, games }) => {
        const owned = new Set(scopes.map((s) => s.gameSlug));
        const mine = new Set(owned);
        // A games admin may publish any game, so they see every uploaded one.
        if (this.isAdmin) games.filter((g) => g.currentVersionDir).forEach((g) => mine.add(g.slug));
        this.games.set(
          [...mine]
            .map((slug) => {
              const game = games.find((g) => g.slug === slug) ?? null;
              return { slug, name: game?.name ?? slug, game, owned: owned.has(slug) };
            })
            .sort((a, b) => a.name.localeCompare(b.name)),
        );
        this.state.set('loaded');
      },
      error: () => this.state.set('error'),
    });
  }

  pick(event: Event): void {
    this.file.set((event.target as HTMLInputElement).files?.[0] ?? null);
  }

  upload(input: HTMLInputElement): void {
    const file = this.file();
    if (!file) return;
    this.run(this.api.uploadGame(file), `${file.name} is published.`, () => {
      input.value = '';
      this.file.set(null);
      this.load();
    });
  }

  choose(game: PublishedGame): void {
    this.selected.set(game);
    this.notice.set(null);
    this.newModerator = '';
    this.loadModerators(game);
  }

  allowPublisher(): void {
    const who = this.newPublisher.trim();
    const slug = this.newPublisherGame.trim();
    if (!who || !slug) return;
    this.run(this.api.allowPublisher(slug, who), `They may now publish ${slug}.`, () => {
      this.newPublisher = '';
      this.newPublisherGame = '';
    });
  }

  addModerator(game: PublishedGame): void {
    const who = this.newModerator.trim();
    if (!who) return;
    this.run(this.api.addModerator(game.slug, who), `Moderator added to ${game.name}.`, () => {
      this.newModerator = '';
      this.loadModerators(game);
    });
  }

  removeModerator(game: PublishedGame, who: string): void {
    this.run(this.api.removeModerator(game.slug, who), `Moderator removed from ${game.name}.`, () =>
      this.loadModerators(game),
    );
  }

  private loadModerators(game: PublishedGame): void {
    this.moderators.set([]);
    this.api.moderators(game.slug).subscribe({
      next: (rows) => {
        if (this.selected()?.slug === game.slug) this.moderators.set(rows ?? []);
      },
      error: (err) => this.fail(err),
    });
  }

  private run(call: ReturnType<GamesApiService['uploadGame']>, done: string, after: () => void): void {
    if (this.busy()) return; // Enter reaches both the picker and the form
    this.busy.set(true);
    this.notice.set(null);
    call.subscribe({
      next: () => {
        this.busy.set(false);
        this.notice.set({ text: done, error: false });
        after();
      },
      error: (err) => {
        this.busy.set(false);
        this.fail(err);
      },
    });
  }

  private fail(err: unknown): void {
    this.notice.set({ text: explain(err), error: true });
  }
}

/** The service's own reason when it gives one, else what the status means. */
export function explain(err: unknown): string {
  if (!(err instanceof HttpErrorResponse)) return 'Something went wrong. Try again.';
  const reason = err.error?.message ?? err.error?.detail;
  if (typeof reason === 'string' && reason.trim()) return reason;
  if (err.status === 401 || err.status === 403) return 'Your account may not publish this game. Ask a games admin.';
  if (err.status === 413) return 'The file is too large.';
  if (err.status === 0 || err.status >= 500) return 'The games service did not answer. Try again in a moment.';
  return `The games service refused this (${err.status}).`;
}
