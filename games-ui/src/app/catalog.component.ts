import { Component, OnInit, inject, signal } from '@angular/core';
import { ActivatedRoute, RouterLink } from '@angular/router';
import { forkJoin } from 'rxjs';
import {
  ApiFailure,
  FederationRemote,
  Game,
  GameLaunch,
  GamesApiService,
  classifyFailure,
} from './games-api.service';
import {
  NEW_TAB_REASON,
  BUNDLE_DIR,
  NEW_TAB_SLUGS,
  WEB_NATIVE_SLUGS,
  bundleIconUrls,
  mountRoute,
} from './games.constants';
import { GamesForbiddenComponent, GamesUnreachableComponent } from './status-panels.component';
import { canLetPlayersIn, canPublishGames, isGamesAdminSession, sessionRoles } from './session-roles';
import { InviteListComponent } from './play-together.component';

/** How a catalog row can be played on THIS deployment. */
export type Availability = 'here' | 'new-tab' | 'unavailable';

export interface CatalogCard {
  game: Game;
  availability: Availability;
  badge: string;
  /** First thumbnail to try: catalog thumbnailUrl, else the bundle icon. */
  thumbnail: string | null;
  /** What to try next, in order, when an image fails; then the letter tile. */
  fallbacks: string[];
  letter: string;
}

export const BADGE_HERE = 'Plays here';
export const BADGE_NEW_TAB = 'Opens in a new tab';
export const BADGE_UNAVAILABLE = 'Not available on this deployment';

/**
 * Decide the card's badge from the catalog row + the federation manifest. A
 * game is playable only when a `wasm-game` manifest row exists for its slug
 * (that is what the wasm-fragment tier actually serves) or when someone uploaded
 * it (the games BFF serves those files itself); the Godot federated
 * remotes (rpg-maker / vn-maker) have no such row on the mesh (Three Wizards is the exception: BUNDLE_DIR names its bundle)
 * and are shown disabled rather than hidden, so a member is told, not left
 * guessing.
 */
export function availabilityOf(game: Game, wasmGames: ReadonlySet<string>): Availability {
  if (!wasmGames.has(game.slug) && !(game.slug in BUNDLE_DIR)) {
    return game.currentVersionDir ? 'here' : 'unavailable';
  }
  if (NEW_TAB_SLUGS.includes(game.slug)) return 'new-tab';
  if (WEB_NATIVE_SLUGS.includes(game.slug)) return 'here';
  // A bundle the manifest lists but neither constant names: play it in-shell
  // (the conservative assumption is "web-native"; a SAB bundle would show the
  // isolation failure in its own frame, not a blank page).
  return 'here';
}

export function toCard(
  game: Game,
  wasmGames: ReadonlySet<string>,
  remote: FederationRemote | null = null,
): CatalogCard {
  const availability = availabilityOf(game, wasmGames);
  const badge =
    availability === 'here' ? BADGE_HERE : availability === 'new-tab' ? BADGE_NEW_TAB : BADGE_UNAVAILABLE;
  // An uploaded game ships no icon at a known address: letter tile.
  const served = wasmGames.has(game.slug) || game.slug in BUNDLE_DIR;
  const icons = !served ? [] : bundleIconUrls(game.slug, remote);
  const candidates = [...(game.thumbnailUrl ? [game.thumbnailUrl] : []), ...icons];
  return {
    game,
    availability,
    badge,
    thumbnail: candidates[0] ?? null,
    fallbacks: candidates.slice(1),
    letter: (game.name || game.slug || '?').trim().charAt(0).toUpperCase(),
  };
}

export type CatalogState = 'loading' | 'loaded' | 'empty' | 'error' | 'forbidden';

/**
 * M1 Catalog — path '' (host mount /games). Shows a games member every game
 * they can play and lets them launch it. All view state is signals: the host
 * shell (and this remote's own bootstrap) run zoneless, so a plain field set
 * inside an HttpClient callback would never repaint.
 */
@Component({
  selector: 'hug-games-catalog',
  standalone: true,
  imports: [RouterLink, GamesForbiddenComponent, GamesUnreachableComponent, InviteListComponent],
  templateUrl: './catalog.component.html',
  styleUrl: './catalog.component.scss',
})
export class GamesCatalogComponent implements OnInit {
  private readonly api = inject(GamesApiService);
  private readonly route = inject(ActivatedRoute);

  /** Relative-link anchor: the mount route (parent of this '' route). */
  readonly mount = mountRoute(this.route);
  readonly newTabReason = NEW_TAB_REASON;
  readonly canPublish = canPublishGames(sessionRoles());
  readonly canLetIn = canLetPlayersIn(sessionRoles());
  readonly skeleton = [0, 1, 2, 3, 4, 5];

  readonly state = signal<CatalogState>('loading');
  readonly failure = signal<ApiFailure | null>(null);
  readonly cards = signal<CatalogCard[]>([]);
  /** Recent launches — only rendered when the BFF lets this caller list them. */
  readonly launches = signal<GameLaunch[]>([]);
  /** Thumbnails that failed to load (by slug) — the letter tile takes over. */
  readonly brokenThumbs = signal<ReadonlySet<string>>(new Set());

  ngOnInit(): void {
    this.load();
  }

  load(): void {
    this.state.set('loading');
    this.failure.set(null);
    forkJoin({ games: this.api.listGames(), manifest: this.api.federationManifest() }).subscribe({
      next: ({ games, manifest }) => {
        const wasmRows = (manifest?.remotes ?? []).filter(
          (r: FederationRemote) => r.kind === 'wasm-game' && !!r.gameSlug,
        );
        const wasmGames = new Set(wasmRows.map((r) => r.gameSlug as string));
        const rowFor = new Map(wasmRows.map((r) => [r.gameSlug as string, r]));
        const sorted = [...(games ?? [])].sort(
          (a, b) => (a.sortOrder ?? 0) - (b.sortOrder ?? 0) || a.name.localeCompare(b.name),
        );
        const cards = sorted.map((g) => toCard(g, wasmGames, rowFor.get(g.slug) ?? null));
        this.cards.set(cards);
        this.state.set(cards.length ? 'loaded' : 'empty');
        if (isGamesAdminSession(sessionRoles())) this.loadLaunches();
      },
      error: (err) => {
        const f = classifyFailure(err);
        this.failure.set(f);
        this.state.set(f.kind === 'forbidden' ? 'forbidden' : 'error');
      },
    });
  }

  /** `GET /api/games/launches` is games-admin only on the BFF
   *  (ROLE_GAMES_ADMIN), so it is only called when `hug.session` carries the
   *  derived `games_admin` role: a member's catalog makes no doomed request
   *  (the live proof saw a 403 on every member render). Still best-effort: a
   *  refusal leaves the strip hidden and never flips the catalog into the
   *  forbidden state. It lists EVERY player's active launches, not the
   *  caller's, and the strip says so. */
  private loadLaunches(): void {
    this.api.listLaunches().subscribe({
      next: (rows) => {
        const now = Date.now();
        this.launches.set(
          (rows ?? []).filter((l) => !l.terminatedAt && new Date(l.expiresAt).getTime() > now),
        );
      },
      error: () => this.launches.set([]),
    });
  }

  thumbFor(card: CatalogCard): string | null {
    if (this.brokenThumbs().has(card.game.slug)) return null;
    return card.thumbnail;
  }

  onThumbError(card: CatalogCard): void {
    const [nextSrc, ...rest] = card.fallbacks;
    if (nextSrc) {
      const next = { ...card, thumbnail: nextSrc, fallbacks: rest };
      this.cards.update((cards) => cards.map((c) => (c.game.slug === card.game.slug ? next : c)));
      return;
    }
    this.brokenThumbs.update((s) => new Set([...s, card.game.slug]));
  }

  nameFor(slug: string): string {
    return this.cards().find((c) => c.game.slug === slug)?.game.name ?? slug;
  }

  badgeClass(card: CatalogCard): string {
    return card.availability === 'here'
      ? 'hg-badge--ok'
      : card.availability === 'new-tab'
        ? 'hg-badge--tab'
        : 'hg-badge--off';
  }
}
