package games.hugmesh.bff.controller;

import games.hugmesh.bff.security.GamesAdminPolicy;

import games.hugmesh.bff.repository.SessionMemberRepository;
import games.hugmesh.bff.security.Roles;
import games.hugmesh.bff.service.GameStateService;
import games.hugmesh.bff.service.GameTimeService;
import io.swagger.v3.oas.annotations.Operation;
import io.swagger.v3.oas.annotations.Parameter;
import io.swagger.v3.oas.annotations.tags.Tag;
import org.springframework.http.HttpStatus;
import org.springframework.http.MediaType;
import org.springframework.http.codec.ServerSentEvent;
import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.security.oauth2.jwt.Jwt;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;
import org.springframework.web.server.ResponseStatusException;
import reactor.core.publisher.Flux;
import reactor.core.publisher.Mono;

import java.time.Duration;
import java.util.concurrent.atomic.AtomicLong;

@Tag(name = "Game Stream", description = "Multiplexed SSE stream delivering all real-time game events on a single connection.")
@RestController
@RequestMapping("/api/game")
public class GameStreamController {

    private final GameStateService gameStateService;
    private final GameTimeService gameTimeService;
    private final SessionMemberRepository sessionMemberRepo;
    /** Who is a games admin (realm-aware; see GamesAdminPolicy). */
    private final GamesAdminPolicy gamesAdmin;

    /** Read-only watchers of a session; may be {@code null} (nobody watches). */
    private final games.hugmesh.bff.repository.SessionWatcherRepository watcherRepo;

    public GameStreamController(GameStateService gameStateService,
                                GameTimeService gameTimeService,
                                SessionMemberRepository sessionMemberRepo,
                                GamesAdminPolicy gamesAdmin) {
        this(gameStateService, gameTimeService, sessionMemberRepo, gamesAdmin, null);
    }

    @org.springframework.beans.factory.annotation.Autowired
    public GameStreamController(GameStateService gameStateService,
                                GameTimeService gameTimeService,
                                SessionMemberRepository sessionMemberRepo,
                                GamesAdminPolicy gamesAdmin,
                                games.hugmesh.bff.repository.SessionWatcherRepository watcherRepo) {
        this.watcherRepo = watcherRepo;
        this.gamesAdmin = gamesAdmin;
        this.gameStateService  = gameStateService;
        this.gameTimeService   = gameTimeService;
        this.sessionMemberRepo = sessionMemberRepo;
    }

    @Operation(
        summary = "Subscribe to the multiplexed SSE game stream",
        description = """
            Returns a never-ending `text/event-stream`. Five reactive sources are merged
            into one connection; distinguish them with the SSE `event:` field.

            ```
            movement$  ──●──────────────────●────────●──⋯  position / action changed
            world$     ──●──●──●──●──●──●──●──●──●──●──⋯  heartbeat  (1 s)
            character$ ────────────●────────────────────⋯  HP/MP/XP/level changed
            time$      ─────────────────────●────────────⋯  game clock (every ~10 s real)
            scene$     ──●──────────────────────────────⋯  scene transition
            keepalive  ─────────────────────────────────⋯  comment    (30 s)

            merged:    ──●──●──●──●──●──●──●──●──●──●──⋯
                          ServerSentEvent<Object>
            ```

            **Event payloads**

            | event | key fields |
            |---|---|
            | `movement` | `x`, `y`, `z`, `rotationY`, `action`, `pressed` |
            | `world` | `sessionId`, `tick`, `timestamp` |
            | `character` | `health`, `mana`, `level`, `xp`, `xpToNext` |
            | `time` | `dayNumber`, `hour`, `minute` |
            | `scene` | `sceneId`, `sceneName`, `sceneType` |

            Connect with `EventSource` and register a listener per event type:
            ```js
            const es = new EventSource('/api/game/stream');
            es.addEventListener('movement', e => { /* ... */ });
            es.addEventListener('time',     e => { /* ... */ });
            ```
            """)
    @GetMapping(value = "/stream", produces = MediaType.TEXT_EVENT_STREAM_VALUE)
    public Flux<ServerSentEvent<Object>> stream(
            @Parameter(description = "Optional multiplayer session id. When supplied, movement / world / character / input events are filtered to this session only — subscribers of session A never see session B's emissions. Time / scene / audio / wasm-console channels remain global because they're not session-scoped.")
            @RequestParam(value = "sessionId", required = false) String sessionId,
            @AuthenticationPrincipal Jwt jwt) {
        AtomicLong sseId = new AtomicLong(0);

        // Per-session sinks isolate sessions from one another. Time, scene,
        // input, audio, and WASM-console channels stay global — they're
        // shared infrastructure (game clock, scene transitions, dev-tools)
        // not session state.
        // A session-scoped movement event also names the sender's seat (`slot`): the Godot
        // lobby places each remote avatar by slot, and PlayerMovement itself only knows the
        // character. Global (unscoped) streams keep the plain shape.
        Flux<ServerSentEvent<Object>> movement = (sessionId != null && !sessionId.isBlank()
                        ? withSeat(sessionId, gameStateService.movementStream(sessionId))
                        : gameStateService.movementStream().map(m -> (Object) m))
                .map(m -> sse(sseId, "movement", m));

        // The `world` SSE event carries BOTH the typed Godot roster WorldState
        // (movement path) AND — for a session-scoped subscriber — the web-native
        // host-authoritative sendWorld() passthrough (worldNativeStream). A
        // session is either a Godot game or a web-native game, never both, so the
        // two shapes never collide on one stream in practice; merging them under
        // one event name means the guest bridge (which listens only to `world`)
        // needs no change. Without the worldNative leg, a web-native game's
        // sendWorld() reaches only the `input` sink and never the guest.
        Flux<ServerSentEvent<Object>> world = (sessionId != null && !sessionId.isBlank()
                        ? Flux.merge(gameStateService.worldStream(sessionId),
                                     gameStateService.worldNativeStream(sessionId))
                        : gameStateService.worldStream())
                .map(w -> sse(sseId, "world", w));

        Flux<ServerSentEvent<Object>> stats = (sessionId != null && !sessionId.isBlank()
                        ? gameStateService.charStatStream(sessionId)
                        : gameStateService.charStatStream())
                .map(c -> sse(sseId, "character", c));

        Flux<ServerSentEvent<Object>> time = gameTimeService.timeStream()
                .map(t -> sse(sseId, "time", t));

        Flux<ServerSentEvent<Object>> scene = gameStateService.sceneStream()
                .map(e -> sse(sseId, "scene", e));

        // Generalised input + audio + WASM-console channels.
        // Subscribers can opt into just one via the EventSource
        // event-listener model (`source.addEventListener('input', cb)`).
        // Merging onto a single connection keeps the host page from
        // needing N EventSources to see everything.
        //
        // The `input` channel is session-scoped when sessionId is set: the
        // host-authoritative relay (chess control/move + world/state board
        // echo) rides this channel, and a move in session A must NOT reach
        // session B's subscribers. Audio + WASM-console stay global (shared
        // dev/infra surfaces, not session state).
        Flux<ServerSentEvent<Object>> input = (sessionId != null && !sessionId.isBlank()
                        ? gameStateService.inputStream(sessionId)
                        : gameStateService.inputStream())
                .map(i -> sse(sseId, "input", i));
        Flux<ServerSentEvent<Object>> audio = gameStateService.audioStream()
                .map(a -> sse(sseId, "audio", a));
        Flux<ServerSentEvent<Object>> wasmConsole = gameStateService.wasmConsoleStream()
                .map(c -> sse(sseId, "wasm-console", c));

        // Session lifecycle (pause / resume / close) — per-session when
        // X-Session-Id is set so a player only sees their own session's
        // lifecycle events; global otherwise so the host shell can react
        // to a SESSION_CLOSED that targets a session this tab knows
        // about even when no session header is present.
        Flux<ServerSentEvent<Object>> sessionControl = (sessionId != null && !sessionId.isBlank()
                        ? gameStateService.sessionControlStream(sessionId)
                        : gameStateService.sessionControlStream())
                .map(ev -> sse(sseId, "session-control", ev));

        // First keepalive at t=0 so response headers flush immediately —
        // browser EventSource only fires onopen once headers arrive, and the
        // Angular HUD's connected$ stays false until then ("API offline").
        // Subsequent keepalives every 15s.
        Flux<ServerSentEvent<Object>> keepalive = Flux.interval(Duration.ZERO, Duration.ofSeconds(15))
                .map(i -> ServerSentEvent.<Object>builder().comment("keepalive").build());

        Flux<ServerSentEvent<Object>> merged = Flux.merge(movement, world, stats, time, scene,
                          input, audio, wasmConsole, sessionControl, keepalive);

        // BOLA fix: session-scoped streams require the caller to be an active
        // member of the session (or admin/superadmin who may observe any session).
        // The unscoped global stream remains open for unauthenticated spectators.
        if (sessionId == null || sessionId.isBlank()) {
            return merged;
        }
        if (jwt == null) {
            return Flux.error(new ResponseStatusException(HttpStatus.UNAUTHORIZED));
        }
        if (gamesAdmin.isGamesAdmin(jwt) || Roles.isSuperadmin(jwt)) {
            return merged;
        }
        // A member may subscribe; so may an invited WATCHER, who gets the same read-only
        // stream and holds no seat (no controls are authorised for a watcher).
        Mono<Boolean> allowed = sessionMemberRepo.findActive(sessionId, jwt.getSubject()).hasElement()
                .flatMap(member -> member || watcherRepo == null
                        ? Mono.just(member)
                        : watcherRepo.findActive(sessionId, jwt.getSubject()).hasElement());
        return allowed
                .flatMapMany(ok -> ok
                        ? merged
                        : Flux.<ServerSentEvent<Object>>error(new ResponseStatusException(HttpStatus.FORBIDDEN,
                                "not a member of session " + sessionId)));
    }

    @Operation(
        summary = "Current game state snapshot",
        description = """
            Returns the most recently emitted game state without subscribing to the stream.

            ```
            ──request──► Mono.just(currentState())
             ──────────────────────────●─|
                                        {snapshot}
            ```
            """)
    @GetMapping("/state")
    public Object currentState() {
        return gameStateService.currentState();
    }

    /**
     * Adds {@code slot} (the sender's seat in this session) to each movement event.
     * The character-to-seat map is read on first need and again whenever an event names a
     * character it does not know (someone joined). An event from a character with no active
     * seat goes out unchanged rather than being dropped.
     */
    private Flux<Object> withSeat(String sessionId, Flux<games.hugmesh.bff.model.PlayerMovement> source) {
        java.util.Map<Long, Integer> seats = new java.util.concurrent.ConcurrentHashMap<>();
        return source.concatMap(m -> {
            Integer known = seats.get(m.characterId());
            if (known != null) return Mono.just(movementWithSlot(m, known));
            Flux<games.hugmesh.bff.model.SessionMember> members = sessionMemberRepo.findActiveBySession(sessionId);
            if (members == null) return Mono.just((Object) m);
            return members
                    .doOnNext(sm -> {
                        if (sm.getCharacterId() != null && sm.getSlotIndex() != null) {
                            seats.put(sm.getCharacterId(), sm.getSlotIndex());
                        }
                    })
                    .then(Mono.fromSupplier(() -> {
                        Integer slot = seats.get(m.characterId());
                        return slot == null ? (Object) m : movementWithSlot(m, slot);
                    }))
                    .onErrorReturn((Object) m);
        });
    }

    private static Object movementWithSlot(games.hugmesh.bff.model.PlayerMovement m, int slot) {
        java.util.Map<String, Object> out = new java.util.LinkedHashMap<>();
        out.put("characterId", m.characterId());
        out.put("chapterId", m.chapterId());
        out.put("x", m.x());
        out.put("y", m.y());
        out.put("z", m.z());
        out.put("rotationY", m.rotationY());
        out.put("action", m.action());
        out.put("pressed", m.pressed());
        out.put("tick", m.tick());
        out.put("slot", slot);
        return out;
    }

    private ServerSentEvent<Object> sse(AtomicLong id, String event, Object data) {
        return ServerSentEvent.<Object>builder()
                .id(String.valueOf(id.incrementAndGet()))
                .event(event)
                .data(data)
                .build();
    }
}
