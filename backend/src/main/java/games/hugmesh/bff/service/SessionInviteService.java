package games.hugmesh.bff.service;

import games.hugmesh.bff.model.SessionInvite;
import games.hugmesh.bff.model.SessionWatcher;
import games.hugmesh.bff.repository.GameSessionRepository;
import games.hugmesh.bff.repository.SessionInviteRepository;
import games.hugmesh.bff.repository.SessionMemberRepository;
import games.hugmesh.bff.repository.SessionWatcherRepository;
import org.springframework.dao.DuplicateKeyException;
import org.springframework.http.HttpStatus;
import org.springframework.stereotype.Service;
import org.springframework.web.server.ResponseStatusException;
import reactor.core.publisher.Flux;
import reactor.core.publisher.Mono;

import java.time.Instant;
import java.util.Set;

/**
 * Invitations to a multiplayer session, and the people watching it.
 *
 * <p>Any active member may invite another user, as a {@code player} or a {@code watcher}. A
 * watcher holds no seat and can only read: it is not a {@code session_members} row, so
 * {@code GameSessionService.authorizeControl} refuses it. People in either direction of a block
 * can neither invite nor be invited, and the refusal does not say which.
 */
@Service
public class SessionInviteService {

    private final GameSessionRepository sessions;
    private final SessionMemberRepository members;
    private final SessionInviteRepository invites;
    private final SessionWatcherRepository watchers;
    private final RelationshipQuery relationships;

    public SessionInviteService(GameSessionRepository sessions,
                                SessionMemberRepository members,
                                SessionInviteRepository invites,
                                SessionWatcherRepository watchers,
                                RelationshipQuery relationships) {
        this.sessions = sessions;
        this.members = members;
        this.invites = invites;
        this.watchers = watchers;
        this.relationships = relationships;
    }

    private static ResponseStatusException err(HttpStatus s, String m) { return new ResponseStatusException(s, m); }

    /**
     * Invite {@code inviteeId} to a session. Idempotent: a second pending invite of the same role to
     * the same person returns the first.
     */
    public Mono<SessionInvite> invite(String sessionId, String inviterId, String inviteeId, String role) {
        if (!SessionInvite.ROLE_PLAYER.equals(role) && !SessionInvite.ROLE_WATCHER.equals(role)) {
            return Mono.error(err(HttpStatus.BAD_REQUEST, "role must be 'player' or 'watcher'"));
        }
        if (inviteeId == null || inviteeId.isBlank() || inviteeId.equals(inviterId)) {
            return Mono.error(err(HttpStatus.BAD_REQUEST, "pick someone other than yourself"));
        }
        return sessions.findById(sessionId)
                .switchIfEmpty(Mono.error(err(HttpStatus.NOT_FOUND, "session not found")))
                .flatMap(s -> {
                    if (s.getClosedAt() != null) {
                        return Mono.error(err(HttpStatus.GONE, "session closed"));
                    }
                    return members.findActive(sessionId, inviterId)
                            .switchIfEmpty(Mono.error(err(HttpStatus.FORBIDDEN, "only a member of the session can invite")))
                            .then(relationships.blocklistFor(inviterId));
                })
                .flatMap((Set<String> blocked) -> blocked.contains(inviteeId)
                        ? Mono.<Boolean>error(err(HttpStatus.FORBIDDEN, "that person cannot be invited"))
                        : Mono.just(true))
                .then(members.findActive(sessionId, inviteeId).hasElement())
                .zipWith(watchers.findActive(sessionId, inviteeId).hasElement())
                .flatMap(already -> {
                    if (already.getT1() || already.getT2()) {
                        return Mono.error(err(HttpStatus.CONFLICT, "already in this session"));
                    }
                    return invites.findPending(sessionId, inviteeId, role)
                            .switchIfEmpty(Mono.defer(() -> {
                                SessionInvite i = new SessionInvite();
                                i.setSessionId(sessionId);
                                i.setInviteeCasdoorId(inviteeId);
                                i.setInviterCasdoorId(inviterId);
                                i.setRole(role);
                                i.setStatus(SessionInvite.PENDING);
                                i.setCreatedAt(Instant.now());
                                return invites.save(i)
                                        .onErrorResume(DuplicateKeyException.class,
                                                e -> invites.findPending(sessionId, inviteeId, role));
                            }));
                });
    }

    /** Pending invitations addressed to the caller, for sessions that are still open. */
    public Flux<SessionInvite> pendingFor(String casdoorId) {
        return invites.findPendingFor(casdoorId)
                .filterWhen(i -> sessions.findById(i.getSessionId())
                        .map(s -> s.getClosedAt() == null)
                        .defaultIfEmpty(false));
    }

    /**
     * Accept or decline an invitation addressed to the caller. Accepting a {@code watcher} invite
     * starts the watch; accepting a {@code player} invite marks it accepted and the caller then joins
     * a seat through the ordinary join. Anyone else's invite, or one already answered, is a 404.
     */
    public Mono<SessionInvite> respond(long inviteId, String callerId, boolean accept) {
        return invites.findById(inviteId)
                .filter(i -> callerId != null && callerId.equals(i.getInviteeCasdoorId())
                        && SessionInvite.PENDING.equals(i.getStatus()))
                .switchIfEmpty(Mono.error(err(HttpStatus.NOT_FOUND, "invitation not found")))
                .flatMap(i -> sessions.findById(i.getSessionId())
                        .filter(s -> s.getClosedAt() == null)
                        .switchIfEmpty(Mono.defer(() -> {
                            i.setStatus(SessionInvite.REVOKED);
                            i.setRespondedAt(Instant.now());
                            return invites.save(i).then(Mono.error(err(HttpStatus.GONE, "session closed")));
                        }))
                        .flatMap(s -> {
                            i.setStatus(accept ? SessionInvite.ACCEPTED : SessionInvite.DECLINED);
                            i.setRespondedAt(Instant.now());
                            Mono<Void> start = accept && SessionInvite.ROLE_WATCHER.equals(i.getRole())
                                    ? startWatching(i.getSessionId(), callerId, i.getInviterCasdoorId()).then()
                                    : Mono.empty();
                            return start.then(invites.save(i));
                        }));
    }

    private Mono<SessionWatcher> startWatching(String sessionId, String casdoorId, String invitedBy) {
        return watchers.findActive(sessionId, casdoorId)
                .switchIfEmpty(Mono.defer(() -> {
                    SessionWatcher w = new SessionWatcher();
                    w.setSessionId(sessionId);
                    w.setCasdoorId(casdoorId);
                    w.setInvitedByCasdoorId(invitedBy);
                    w.setJoinedAt(Instant.now());
                    return watchers.save(w)
                            .onErrorResume(DuplicateKeyException.class, e -> watchers.findActive(sessionId, casdoorId));
                }));
    }

    /** Stop watching. Idempotent. */
    public Mono<Void> stopWatching(String sessionId, String casdoorId) {
        return watchers.findActive(sessionId, casdoorId)
                .flatMap(w -> { w.setLeftAt(Instant.now()); return watchers.save(w); })
                .then();
    }

    /** Current watchers; only a member or a watcher of the session may ask. */
    public Flux<SessionWatcher> watchersOf(String sessionId, String callerId) {
        return members.findActive(sessionId, callerId).hasElement()
                .zipWith(watchers.findActive(sessionId, callerId).hasElement())
                .flatMapMany(in -> in.getT1() || in.getT2()
                        ? watchers.findActiveBySession(sessionId)
                        : Flux.error(err(HttpStatus.FORBIDDEN, "not in this session")));
    }

    /** Whether the user is watching the session right now (the event stream asks this). */
    public Mono<Boolean> isWatching(String sessionId, String casdoorId) {
        return watchers.findActive(sessionId, casdoorId).hasElement();
    }
}
