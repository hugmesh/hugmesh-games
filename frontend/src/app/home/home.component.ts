import {
  Component, CUSTOM_ELEMENTS_SCHEMA, ElementRef, HostListener, OnInit, ViewChild, effect, inject,
  ChangeDetectionStrategy
} from '@angular/core';
import { CommonModule } from '@angular/common';
import { FormsModule } from '@angular/forms';
import { HttpClient } from '@angular/common/http';
import { GameLibraryService } from '../services/game-library.service';
import { CharacterService } from '../services/character.service';
import { CharacterState } from '../models/character.model';
import { RemoteLoaderService } from '../services/remote-loader.service';
import { FederationService, FederationRemote } from '../services/federation.service';
import {
  isWebNativeChapter, webNativeSlug as resolveWebNativeSlug, webNativeBaseUrl as resolveWebNativeBaseUrl,
} from './web-native-launch';
import { SessionService } from '../services/session.service';
import {
  MultiplayerSessionService, GameSession, SessionVisibility,
} from '../services/multiplayer-session.service';
import { NotificationService } from '../services/notification.service';
import { SessionControlService } from '../services/session-control.service';
import { SessionLeaveOnUnloadService } from '../services/session-leave-on-unload.service';
import { SessionHeartbeatService } from '../services/session-heartbeat.service';
import { AvailableGame, GameWithChapters } from '../models/available-game.model';
import { GameCanvasComponent } from '../game-canvas/game-canvas.component';
import { GameHudComponent } from '../game-hud/game-hud.component';
import { GameControlsComponent } from '../game-controls/game-controls.component';
import { FocusTrapDirective } from '../directives/focus-trap.directive';
import { SessionInvitesComponent, PendingInvitesComponent } from '../session-invites/session-invites.component';
import { Observable, of } from 'rxjs';
import { catchError, map, switchMap } from 'rxjs/operators';

/** Minted by `POST /api/games/{slug}/launch` — see GameLaunchController. */
interface LaunchResponse {
  uid: string;
  expiresAt: string;
  gameSlug: string;
}

const SCENE_ICONS: Record<string, string> = {
  cave:         '🏔',
  field:        '🌿',
  dodecahedron: '⬡',
};

const GAME_ICONS: Record<string, string> = {
  'three-wizards': '🧙',
  'dodecahedron':  '⬡',
};

// Scene types that are pure visual demos — no character, no HUD, no
// movement controls overlay. Add new chrome-less games here.
const CHROMELESS_SCENE_TYPES = new Set(['dodecahedron']);

// Maps chapter.sceneType → federation_modules.gameSlug. Cave + field
// both belong to the Three Wizards umbrella game, so they share the
// 'three-wizards' remote bundle. Chapters whose sceneType isn't a key
// here stay on the legacy <app-game-canvas> iframe path.
const SCENE_TYPE_TO_GAME_SLUG: Record<string, string> = {
  cave:         'three-wizards',
  field:        'three-wizards',
  dodecahedron: 'dodecahedron',
};

// Game slugs whose chapter rendering is delegated to a federated remote
// module instead of the legacy iframe. The host loads the remote's
// bundle via RemoteLoaderService when the player picks the chapter.
const FEDERATED_GAME_SLUGS = new Set(['dodecahedron', 'three-wizards']);

@Component({
  selector: 'app-home',
  standalone: true,
  imports: [CommonModule, FormsModule, GameCanvasComponent, GameHudComponent, GameControlsComponent, FocusTrapDirective, SessionInvitesComponent, PendingInvitesComponent],
  // Federated remote elements (e.g. <app-dodecahedron-remote>) are
  // bootstrapped by their own bundle, not Angular's host compiler.
  schemas: [CUSTOM_ELEMENTS_SCHEMA],
  templateUrl: './home.component.html',
  changeDetection: ChangeDetectionStrategy.Eager,
  styleUrl: './home.component.scss',
})
export class HomeComponent implements OnInit {
  @ViewChild('canvasContainer') canvasContainer!: ElementRef<HTMLDivElement>;
  @ViewChild('canvasSection') canvasSection!: ElementRef<HTMLElement>;

  private readonly library = inject(GameLibraryService);
  private readonly characterSvc = inject(CharacterService);
  private readonly remoteLoader = inject(RemoteLoaderService);
  private readonly federation = inject(FederationService);
  private readonly session = inject(SessionService);
  private readonly multiplayer = inject(MultiplayerSessionService);
  private readonly http = inject(HttpClient);
  private readonly notify = inject(NotificationService);
  private readonly sessionControl = inject(SessionControlService);
  private readonly leaveOnUnload = inject(SessionLeaveOnUnloadService);
  private readonly heartbeat = inject(SessionHeartbeatService);

  characterId = 1;
  /** True when characterId was pinned by the `?characterId=` URL override
   *  (the e2e multi-user helpers use it). When set, the owned-character
   *  default below must NOT clobber the caller's explicit choice. */
  private characterIdFromUrl = false;
  /** The caller's own characters (GET /api/characters). Backs the picker
   *  in the session modal so two real players in one session choose
   *  distinct character_ids instead of both defaulting to the seeded
   *  Hero (id 1) and colliding on the per-character control authorization
   *  (the loser's POST /api/controls 403s). Empty until the list resolves. */
  myCharacters: CharacterState[] = [];
  /** Game-level cards on the home page. Each carries its embedded
   *  chapters; click → modal shows the chapter list for that game. */
  games$: Observable<GameWithChapters[]> = of([]);
  activeLevel: AvailableGame | null = null;
  /** Game whose chapter modal is open. Null when no modal is shown. */
  modalGame: GameWithChapters | null = null;
  isFullscreen = false;
  activeRemoteSlug: string | null = null;
  activeLaunchUid: string | null = null;

  /** Umbrella GAME slug for the legacy/maker canvas path — captured from
   *  the open modal before `selectChapter` tears it down, then threaded
   *  into `<app-game-canvas [gameSlug]>` so the canvas can build the
   *  uid-gated `/api/assets/levels/<gameSlug>/<uid>/<assetUrl>` URL for
   *  the RELATIVE asset_urls maker-built bundles register (chapter rows
   *  like `desert/index.html`). Null for federated / web-native launches
   *  (those paths derive their URLs elsewhere). */
  activeGameSlug: string | null = null;

  /** Web-native games (kind='wasm-game'), keyed by their game slug, read
   *  from the federation manifest at init. Empty until the manifest
   *  resolves; the launch decision (`isWebNative`) is driven entirely off
   *  this map so a new web-native game needs only its `wasm-game` row. */
  private webNativeByGameSlug = new Map<string, FederationRemote>();

  /** Set when a web-native chapter is launched — the wasm-fragment base
   *  URL the host's <app-game-canvas> mounts as a parametrised iframe.
   *  Null for legacy / federated launches. */
  activeWebNativeBaseUrl: string | null = null;

  // Multiplayer session picker state, populated when the chapter modal
  // opens. The picker offers two paths: pick an existing open session
  // (joinSession) or create a new named one (createSession). Either
  // path threads sessionId + slotIndex through to launchChapter so the
  // BFF's per-session sinks scope the gameplay.
  modalSessions: GameSession[] = [];
  modalSessionsLoading = false;
  modalSessionsError: string | null = null;
  newSessionName = '';
  newSessionMaxPlayers = 3;
  newSessionVisibility: SessionVisibility = 'public';
  /** Set when the player has joined / created a session for the open
   *  modal-game. Null = solo / legacy launch. */
  activeSessionId: string | null = null;
  activeSlotIndex: number | null = null;

  sceneIcon(chapter: AvailableGame): string {
    return SCENE_ICONS[chapter.sceneType] ?? '⚔';
  }

  gameIcon(game: GameWithChapters): string {
    return GAME_ICONS[game.slug] ?? '🎮';
  }

  /** Game-level summary: how many of the embedded chapters are unlocked. */
  unlockedChapterCount(game: GameWithChapters): number {
    return game.chapters.filter(c => c.unlocked).length;
  }

  /** Pure visual demos suppress the HUD + control overlays. */
  isChromeless(chapter: AvailableGame | null): boolean {
    return !!chapter && CHROMELESS_SCENE_TYPES.has(chapter.sceneType);
  }

  isFederated(chapter: AvailableGame | null): boolean {
    if (!chapter) return false;
    const gameSlug = SCENE_TYPE_TO_GAME_SLUG[chapter.sceneType];
    return !!gameSlug && FEDERATED_GAME_SLUGS.has(gameSlug);
  }

  /**
   * True when the chapter launches as a web-native iframe bundle, i.e.
   * its game has an enabled `wasm-game` federation row. Mirrors
   * `isFederated` but is fully DATA-DRIVEN off the manifest map — no
   * frontend list to maintain. Federated (three-wizards/dodecahedron)
   * games take priority: those rows are `remote-game`, not `wasm-game`,
   * so they never match here, leaving the federated path untouched.
   */
  isWebNative(chapter: AvailableGame | null): boolean {
    return isWebNativeChapter(chapter, this.webNativeByGameSlug);
  }

  /** The games.slug a web-native chapter belongs to (for `/launch`). */
  webNativeSlug(chapter: AvailableGame | null): string | null {
    return resolveWebNativeSlug(chapter, this.webNativeByGameSlug);
  }

  ngOnInit(): void {
    // ?characterId= URL override — lets multi-user tests put each
    // player on a different character without UI plumbing for a
    // character picker. Defaults to 1 (the seeded Hero) when the
    // query param is absent or unparsable.
    if (typeof window !== 'undefined') {
      const params = new URLSearchParams(window.location.search);
      const fromUrl = parseInt(params.get('characterId') ?? '', 10);
      if (Number.isFinite(fromUrl) && fromUrl > 0) {
        this.characterId = fromUrl;
        this.characterIdFromUrl = true;
      }
    }

    // Load the caller's own characters for the picker. When the URL
    // didn't pin a character, default to the caller's FIRST owned
    // character (lowest id) instead of the hardcoded id 1 — so a real
    // player joins a session as a character they actually own, which is
    // what keeps two players in one session on distinct character_ids.
    this.characterSvc.listMine().pipe(
      catchError(() => of([] as CharacterState[])),
    ).subscribe(chars => {
      this.myCharacters = [...chars].sort((a, b) => a.id - b.id);
      if (!this.characterIdFromUrl && this.myCharacters.length > 0
          && !this.myCharacters.some(c => c.id === this.characterId)) {
        this.selectCharacter(this.myCharacters[0].id);
      }
    });

    // Resolve the web-native launch table from the DB-backed federation
    // manifest. The launch decision below is data-driven off this map —
    // no hardcoded slug list, so future web-native games launch with only
    // a `wasm-game` federation row (migration 051 pattern), no code change.
    this.federation.webNativeByGameSlug().pipe(
      catchError(() => of(new Map<string, FederationRemote>())),
    ).subscribe(map => { this.webNativeByGameSlug = map; });

    this.games$ = this.library.listAvailable(this.characterId).pipe(
      map(games => [...games].sort((a, b) => a.sortOrder - b.sortOrder)),
      catchError(() => of([]))
    );
    this.characterSvc.load(this.characterId).pipe(catchError(() => of(null))).subscribe();

    this.session.connect(this.characterId).pipe(
      switchMap(r => r?.isController ? of(r) : this.session.claimControl()),
      catchError(() => of(null)),
    ).subscribe();
  }

  /**
   * Field-initialised effect (must run in injection context) — when the
   * BFF emits SESSION_CLOSED for the session we're in (host dropped,
   * force-closed by moderator, last member left) the open chapter
   * tears down so the iframe + WASM bundle stop immediately. The toast
   * itself is pushed by SessionControlService; this handler closes the
   * UI surface.
   */
  private readonly _sessionClosedEffect = effect(() => {
    const closed = this.sessionControl.sessionClosed();
    if (!closed) return;
    if (this.activeSessionId && closed.sessionId === this.activeSessionId && this.activeLevel) {
      // Drop the seat locally FIRST. The room is already gone server-side, so
      // closeLevel()'s leave() would be a DELETE against a closed session —
      // harmless but pointless, and it would race the close it is reacting to.
      this.forgetSeat();
      this.closeLevel();
    }
  });

  /**
   * Pick which of the caller's characters this player controls. Called
   * from the modal's character picker and from the owned-character
   * default in ngOnInit. Refreshes the character stats (HUD/dashboard)
   * and the available-games list, since per-character unlock state and
   * control authorization both key on character_id. No-op while a
   * session is already active — the picker is hidden in that state so a
   * player can't swap character mid-session under a claimed slot.
   */
  selectCharacter(id: number): void {
    if (id === this.characterId || this.activeSessionId) return;
    this.characterId = id;
    this.characterSvc.load(id).pipe(catchError(() => of(null))).subscribe();
    this.games$ = this.library.listAvailable(id).pipe(
      map(games => [...games].sort((a, b) => a.sortOrder - b.sortOrder)),
      catchError(() => of([])),
    );
  }

  /** The caller's currently-selected character (for the picker label). */
  get selectedCharacter(): CharacterState | null {
    return this.myCharacters.find(c => c.id === this.characterId) ?? null;
  }

  /** Open the chapter modal for the clicked game. Disabled for
   *  games with zero unlocked chapters. */
  openGame(game: GameWithChapters): void {
    if (this.unlockedChapterCount(game) === 0) return;
    this.modalGame = game;
    this.activeSessionId = null;
    this.activeSlotIndex = null;
    this.newSessionName = '';
    this.newSessionMaxPlayers = 3;
    this.refreshModalSessions(game.slug);
  }

  closeModal(): void {
    this.modalGame = null;
    this.modalSessions = [];
    this.modalSessionsError = null;
  }

  /** Re-fetch open sessions for the picker. Called on modal open and
   *  after every join / create so the list reflects the live state. */
  refreshModalSessions(gameSlug: string): void {
    this.modalSessionsLoading = true;
    this.modalSessionsError = null;
    // The error interceptor surfaces a friendly toast on failure; the
    // catchError below just hides the resolved value so the picker
    // shows "no open sessions" rather than a stale list.
    this.multiplayer.listOpen(gameSlug).pipe(
      catchError(() => of([] as GameSession[])),
    ).subscribe(list => {
      this.modalSessions = list;
      this.modalSessionsLoading = false;
    });
  }

  /** Slot indexes 1..(maxPlayers-1) that aren't already claimed by an
   *  active member. Used by the picker to suggest the lowest free slot.
   *
   *  Slot 0 is deliberately skipped: it is the CREATOR's slot (the BFF pins
   *  it on create and 409s any other member that asks for it), and it is what
   *  host-authoritative Godot titles use to elect their in-game host. A guest
   *  handed slot 0 would believe itself host and have every authoritative
   *  broadcast rejected by the BFF. Legacy sessions whose creator row predates
   *  the pin may leave 0 unclaimed — we still never hand it out. */
  private firstFreeSlot(s: GameSession): number {
    const claimed = new Set(
      s.members.filter(m => m.slotIndex !== null).map(m => m.slotIndex as number),
    );
    for (let i = 1; i < s.maxPlayers; i++) {
      if (!claimed.has(i)) return i;
    }
    return -1;
  }

  /** Join an existing open session for the modal-game's slug. Persists
   *  the assignment locally so the chapter launch carries it through to
   *  the iframe URL. */
  joinSession(s: GameSession): void {
    const slot = this.firstFreeSlot(s);
    if (slot < 0) {
      this.notify.warn('That session is full.');
      return;
    }
    // The error interceptor handles the toast on failure; we only need
    // success-side state updates here.
    this.multiplayer.join(s.id, { characterId: this.characterId, slotIndex: slot }).subscribe({
      next: updated => {
        // From here on a closed tab releases the seat instead of ghosting it,
        // and a quiet one keeps it instead of being reaped.
        this.holdSeat(updated.id);
        this.activeSlotIndex = slot;
        this.notify.success(`Joined "${updated.name}"`);
        this.refreshModalSessions(s.gameSlug);
      },
      error: () => { /* friendly toast already shown by interceptor */ },
    });
  }

  /** Create a new named session for the modal-game and auto-join it
   *  as creator + slot 0. Visibility defaults to public; the form
   *  exposes friends + private. */
  createSession(): void {
    if (!this.modalGame) return;
    const name = this.newSessionName.trim();
    if (!name) {
      this.notify.warn('Session name required.', 'Pick something so other players know what they\'re joining.');
      return;
    }
    this.multiplayer.create({
      gameSlug: this.modalGame.slug,
      name,
      maxPlayers: this.newSessionMaxPlayers,
      visibility: this.newSessionVisibility,
      characterId: this.characterId,
      slotIndex: 0,
    }).subscribe({
      next: created => {
        this.holdSeat(created.id);
        this.activeSlotIndex = 0;
        this.newSessionName = '';
        this.notify.success(`Session "${created.name}" created`);
        this.refreshModalSessions(created.gameSlug);
      },
      error: () => { /* friendly toast already shown by interceptor */ },
    });
  }

  /** Modal click outside the inner card closes the modal. */
  onModalBackdrop(ev: MouseEvent): void {
    if (ev.target === ev.currentTarget) this.closeModal();
  }

  @HostListener('document:keydown.escape')
  onEscape(): void {
    if (this.modalGame) this.closeModal();
  }

  @HostListener('window:message', ['$event'])
  onWindowMessage(ev: MessageEvent): void {
    const data = ev.data as { type?: string; slug?: string; chapterId?: number } | null;
    if (!data || data.type !== 'TW_CHAPTER_TRANSITION') return;
    if (typeof data.slug !== 'string' || typeof data.chapterId !== 'number') return;
    this.onChapterTransition({ slug: data.slug, chapterId: data.chapterId });
  }

  onChapterTransition(e: { slug: string; chapterId: number }): void {
    this.games$ = this.library.listAvailable(this.characterId).pipe(
      map(games => [...games].sort((a, b) => a.sortOrder - b.sortOrder)),
      catchError(() => of([]))
    );
    this.library.getChapter(e.chapterId).subscribe(chapter => {
      this.activeLevel = {
        id: chapter.id,
        gameId: chapter.gameId,
        name: chapter.name,
        description: chapter.description,
        slug: chapter.slug,
        sceneType: chapter.sceneType,
        assetUrl: chapter.assetUrl,
        thumbnailUrl: chapter.thumbnailUrl,
        sortOrder: chapter.sortOrder,
        unlocked: true,
        requiredQuestIds: [],
        completedQuestIds: [],
        totalQuests: 0,
        completedQuests: 0,
      };
    });
  }

  /** Launch the chosen chapter. Closes the modal in the process.
   *  When activeSessionId is set (the player joined or created a
   *  session via the picker), it threads through to the iframe URL
   *  alongside slotIndex + characterId so HostBridge can flip into
   *  multiplayer mode. */
  selectChapter(chapter: AvailableGame): void {
    if (!chapter.unlocked) return;
    // A Three Wizards launch with no table session falls back to the BFF's legacy single-
    // session path, which posts every move as character 1 and needs the global controller
    // role, so on a mesh the character appears and never moves (every control answers 403).
    // Give a solo launch its own private one-seat session for the chosen character first.
    if (!this.activeSessionId && this.modalGame && this.isFederated(chapter)) {
      this.startSoloSession(this.modalGame.slug, () => this.launchChapter(chapter));
      return;
    }
    this.launchChapter(chapter);
  }

  /** Create a private one-seat session for the selected character, hold the seat, then run `next`.
   *  When the session cannot be created the launch still proceeds, as it did before. */
  private startSoloSession(gameSlug: string, next: () => void): void {
    const name = `Solo ${this.selectedCharacter?.name ?? 'play'}`.slice(0, 60);
    this.multiplayer.create({
      gameSlug,
      name,
      maxPlayers: 1,
      visibility: 'private',
      characterId: this.characterId,
      slotIndex: 0,
    }).subscribe({
      next: created => {
        this.holdSeat(created.id);
        this.activeSlotIndex = 0;
        next();
      },
      error: () => next(),
    });
  }

  private launchChapter(chapter: AvailableGame): void {
    // Capture the umbrella game's slug BEFORE tearing the modal down —
    // the legacy/maker branch below needs it for POST /api/games/{slug}/launch
    // and the uid-gated asset URL, and `modalGame` is nulled right here.
    const gameSlug = this.modalGame?.slug ?? null;
    this.modalGame = null;
    this.activeLevel = chapter;
    this.activeLaunchUid = null;
    this.activeWebNativeBaseUrl = null;
    this.activeGameSlug = null;
    if (this.isFederated(chapter)) {
      const federatedSlug = SCENE_TYPE_TO_GAME_SLUG[chapter.sceneType];
      this.activeRemoteSlug = federatedSlug;
      this.remoteLoader.loadGameRemote(federatedSlug).subscribe({
        next: r => console.log(`[home] federated remote loaded: ${r.slug}`),
        error: e => console.warn('[home] federated remote load failed; falling back to iframe', e),
      });
      this.mintLaunch(federatedSlug);
    } else if (this.isWebNative(chapter)) {
      // Web-native games are plain iframe bundles (no remoteEntry.json) —
      // mount the wasm-fragment URL via <app-game-canvas>, threading the
      // session params, instead of native-federation's loadGameRemote OR
      // the legacy assetUrl path. The /launch POST still fires first as a
      // defence-in-depth gate (mints + audits the launch_uid).
      const nativeSlug = this.webNativeSlug(chapter)!;
      this.activeRemoteSlug = null;
      this.activeWebNativeBaseUrl = resolveWebNativeBaseUrl(chapter, this.webNativeByGameSlug);
      this.mintLaunch(nativeSlug);
    } else {
      // Legacy / maker-built ('rpg') chapters render through
      // <app-game-canvas>. Mint the launch uid like the other branches —
      // maker bundles register RELATIVE asset_urls that the canvas can
      // only resolve as /api/assets/levels/<gameSlug>/<uid>/<assetUrl>,
      // so without a mint the iframe would load a nested copy of the SPA.
      this.activeRemoteSlug = null;
      this.activeGameSlug = gameSlug;
      if (gameSlug) this.mintLaunch(gameSlug);
    }
    setTimeout(() => {
      this.canvasSection?.nativeElement.scrollIntoView({ behavior: 'smooth', block: 'start' });
    }, 50);
  }

  /**
   * Mint the launch_uid for `gameSlug` (defence-in-depth gate, shared by
   * the federated and web-native launch paths) and broadcast a
   * takeover-claim to sibling tabs of the same player so only one tab
   * holds the game at a time.
   */
  private mintLaunch(gameSlug: string): void {
    this.http.post<LaunchResponse>(`/api/games/${gameSlug}/launch`, {})
      .subscribe({
        next: r => {
          this.activeLaunchUid = r.uid;
          console.log(`[home] launch minted uid=${r.uid.substring(0, 8)}… expires=${r.expiresAt}`);
          // Broadcast a takeover-claim to sibling tabs of the same
          // player. If another tab is already running this game, it
          // pauses its iframe + POSTs /players/me/pause so the BFF
          // fires PLAYER_PAUSED for all subscribers. The current tab
          // is the new "active" one for this player.
          this.sessionControl.claimTakeover({
            gameSlug,
            launchUid: r.uid,
            sessionId: this.activeSessionId,
          });
        },
        error: e => console.warn('[home] /launch failed; continuing without uid', e),
      });
  }

  /**
   * Close the open chapter and release the seat that went with it.
   *
   * <p>The leave used to be missing entirely:
   * `MultiplayerSessionService.leave()` had no caller anywhere in the
   * frontend, so even this — a clean, deliberate, in-app exit — left the
   * membership row `left_at IS NULL` forever and ghosted the player against
   * the room's 16-avatar cap. Closing the tab was only the loudest symptom of
   * a seat nothing ever released.
   *
   * <p><b>The superseded check is not optional.</b> A tab-takeover freezes the
   * OLD tab's iframe but leaves the tab — and this toolbar — fully interactive:
   * `paused` gates the game, not the Close button, and the frozen tab still
   * holds `activeSessionId`. `left_at` is per MEMBER, not per tab, so a leave
   * fired from here would stamp the row the NEW tab is actively playing under
   * and evict a player sitting in front of a running game. The BFF cannot
   * catch it either: `GameSessionService.leave` deliberately never drops an
   * EXPLICIT leave (only `unload=true` ones, and only while a takeover is
   * still pending), and if the superseded member is the creator the resulting
   * `closeOnHostDrop` destroys the room for everybody. So the frozen tab tears
   * itself down locally and says nothing to the server — the seat stays with
   * the tab that is really playing, which is the whole point of the latch.
   */
  closeLevel(): void {
    if (this.isFullscreen) document.exitFullscreen();
    if (this.activeLaunchUid) {
      const uid = this.activeLaunchUid;
      this.http.delete<void>(`/api/games/launches/${uid}`).pipe(
        catchError(() => of(null)),
      ).subscribe();
    }
    const sessionId = this.activeSessionId;
    if (sessionId) {
      const superseded = this.sessionControl.superseded();
      // Forget the seat before the request goes out so a tab closed while the
      // DELETE is still in flight doesn't fire a second one from pagehide.
      this.forgetSeat();
      if (!superseded) {
        // Errors are swallowed rather than toasted: the player asked to close
        // the chapter and the UI has already done so. A leave that didn't land
        // is collected by the BFF's SessionMemberReaper.
        this.multiplayer.leave(sessionId).pipe(catchError(() => of(null))).subscribe();
      }
    }
    this.activeLevel = null;
    this.activeRemoteSlug = null;
    this.activeLaunchUid = null;
    this.activeGameSlug = null;
    this.activeWebNativeBaseUrl = null;
    this.isFullscreen = false;
  }

  /**
   * Record that this tab now holds `sessionId`, and start both legs that keep
   * the seat honest: the liveness heartbeat that stops the BFF's reaper
   * collecting a quiet-but-live player, and the unload watcher that releases
   * the seat when the tab goes away.
   *
   * <p>Single entry point on purpose — the two legs read the same id and a
   * call site that updated one and forgot the other would either ghost a seat
   * or reap a live one, silently.
   */
  private holdSeat(sessionId: string): void {
    this.activeSessionId = sessionId;
    this.leaveOnUnload.track(sessionId);
    this.heartbeat.track(sessionId);
  }

  /**
   * Drop the local record of the seat this tab holds — the heartbeat that
   * keeps it alive and the one {@link SessionLeaveOnUnloadService} would
   * release on `pagehide`. Purely local — the caller decides whether the
   * server also needs telling. Exact inverse of {@link holdSeat}.
   */
  private forgetSeat(): void {
    this.activeSessionId = null;
    this.activeSlotIndex = null;
    this.leaveOnUnload.track(null);
    this.heartbeat.track(null);
  }

  toggleFullscreen(): void {
    if (!this.isFullscreen) {
      this.canvasContainer.nativeElement.requestFullscreen();
    } else {
      document.exitFullscreen();
    }
  }

  @HostListener('document:fullscreenchange')
  onFullscreenChange(): void {
    this.isFullscreen = !!document.fullscreenElement;
  }
}
