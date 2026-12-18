package games.hugmesh.bff.controller;

import games.hugmesh.bff.model.SessionInvite;
import games.hugmesh.bff.service.SessionInviteService;
import games.hugmesh.bff.service.UserDirectoryService;
import games.hugmesh.bff.service.RelationshipQuery;
import io.swagger.v3.oas.annotations.Operation;
import io.swagger.v3.oas.annotations.tags.Tag;
import org.springframework.http.HttpStatus;
import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.security.oauth2.jwt.Jwt;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.server.ResponseStatusException;
import reactor.core.publisher.Flux;
import reactor.core.publisher.Mono;

import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * Invite people to a session, as players or watchers, and search for them by name. Works for every
 * multiplayer game: it speaks only of sessions, never of a title.
 */
@Tag(name = "Session invites",
     description = "Search for people, invite them to a session as a player or a read-only watcher, and answer invitations.")
@RestController
@RequestMapping("/api")
public class SessionInviteController {

    private final SessionInviteService service;
    private final UserDirectoryService directory;
    private final RelationshipQuery relationships;
    private final games.hugmesh.bff.repository.GameSessionRepository sessions;

    public SessionInviteController(SessionInviteService service,
                                   UserDirectoryService directory,
                                   RelationshipQuery relationships,
                                   games.hugmesh.bff.repository.GameSessionRepository sessions) {
        this.sessions = sessions;
        this.service = service;
        this.directory = directory;
        this.relationships = relationships;
    }

    public record InviteRequest(String user, String role) {}
    public record Answer(Boolean accept) {}
    public record UserHitDto(String name, String id) {}

    public record InviteDto(Long id, String sessionId, String gameSlug, String role, String status,
                            String inviter, String invitee) {}
    public record WatcherDto(String id, String name) {}

    private static String me(Jwt jwt) {
        if (jwt == null || jwt.getSubject() == null) {
            throw new ResponseStatusException(HttpStatus.UNAUTHORIZED);
        }
        return jwt.getSubject();
    }

    private static String issuerOf(Jwt jwt) {
        return jwt != null ? jwt.getClaimAsString("iss") : null;
    }

    /** The invitation with the session's game slug, so the invitee's UI can open the right game. */
    private Mono<InviteDto> dto(SessionInvite i, Jwt jwt) {
        String iss = issuerOf(jwt);
        return sessions.findById(i.getSessionId())
                .map(s -> s.getGameSlug() == null ? "" : s.getGameSlug())
                .defaultIfEmpty("")
                .map(slug -> new InviteDto(i.getId(), i.getSessionId(), slug, i.getRole(), i.getStatus(),
                        directory.displayNameFor(i.getInviterCasdoorId(), iss),
                        directory.displayNameFor(i.getInviteeCasdoorId(), iss)));
    }

    @Operation(summary = "Search for people by the start of their username (two letters or more)")
    @GetMapping("/users/search")
    public Mono<List<UserHitDto>> search(@AuthenticationPrincipal Jwt jwt, @RequestParam("q") String q) {
        String self = me(jwt);
        directory.cacheLogin(issuerOf(jwt), jwt.getClaimAsString("name"), self);
        return directory.search(q, issuerOf(jwt))
                .zipWith(relationships.blocklistFor(self))
                .map(t -> {
                    Set<String> blocked = t.getT2();
                    return t.getT1().stream()
                            .filter(h -> !h.id().equals(self) && !blocked.contains(h.id()))
                            .map(h -> new UserHitDto(h.name(), h.id()))
                            .toList();
                });
    }

    @Operation(summary = "Invite someone to a session as a player or a watcher")
    @PostMapping("/sessions/{sessionId}/invites")
    @ResponseStatus(HttpStatus.CREATED)
    public Mono<InviteDto> invite(@AuthenticationPrincipal Jwt jwt, @PathVariable String sessionId,
                                  @RequestBody InviteRequest body) {
        String self = me(jwt);
        if (body == null || body.user() == null || body.user().isBlank()) {
            return Mono.error(new ResponseStatusException(HttpStatus.BAD_REQUEST, "user required"));
        }
        directory.cacheLogin(issuerOf(jwt), jwt.getClaimAsString("name"), self);
        String role = body.role() == null || body.role().isBlank() ? SessionInvite.ROLE_PLAYER : body.role();
        return directory.resolveOrPassthrough(body.user(), issuerOf(jwt))
                .switchIfEmpty(Mono.error(new ResponseStatusException(HttpStatus.NOT_FOUND, "user not found: " + body.user())))
                .flatMap(id -> service.invite(sessionId, self, id, role))
                .flatMap(i -> dto(i, jwt));
    }

    @Operation(summary = "Invitations waiting for the caller")
    @GetMapping("/sessions/invites")
    public Flux<InviteDto> mine(@AuthenticationPrincipal Jwt jwt) {
        String self = me(jwt);
        return service.pendingFor(self)
                .collectList()
                .flatMapMany(list -> directory.warmNames(
                                list.stream().map(SessionInvite::getInviterCasdoorId).toList(), issuerOf(jwt))
                        .thenMany(Flux.fromIterable(list)))
                .concatMap(i -> dto(i, jwt));
    }

    @Operation(summary = "Accept or decline an invitation; accepting a watcher invitation starts the watch")
    @PostMapping("/sessions/invites/{inviteId}/answer")
    public Mono<InviteDto> answer(@AuthenticationPrincipal Jwt jwt, @PathVariable long inviteId,
                                  @RequestBody Answer body) {
        boolean accept = body != null && Boolean.TRUE.equals(body.accept());
        return service.respond(inviteId, me(jwt), accept).flatMap(i -> dto(i, jwt));
    }

    @Operation(summary = "Who is watching a session (members and watchers only)")
    @GetMapping("/sessions/{sessionId}/watchers")
    public Mono<List<WatcherDto>> watchers(@AuthenticationPrincipal Jwt jwt, @PathVariable String sessionId) {
        return service.watchersOf(sessionId, me(jwt)).collectList()
                .flatMap(list -> directory.warmNames(
                                list.stream().map(w -> w.getCasdoorId()).toList(), issuerOf(jwt))
                        .thenReturn(list))
                .map(list -> list.stream()
                        .map(w -> new WatcherDto(w.getCasdoorId(),
                                directory.displayNameFor(w.getCasdoorId(), issuerOf(jwt))))
                        .toList());
    }

    @Operation(summary = "Stop watching a session")
    @DeleteMapping("/sessions/{sessionId}/watch")
    public Mono<Map<String, Object>> stopWatching(@AuthenticationPrincipal Jwt jwt, @PathVariable String sessionId) {
        return service.stopWatching(sessionId, me(jwt)).thenReturn(Map.of("ok", true));
    }
}
