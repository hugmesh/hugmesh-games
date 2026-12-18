package games.hugmesh.bff.repository;

import games.hugmesh.bff.model.SessionInvite;
import org.springframework.data.r2dbc.repository.Query;
import org.springframework.data.repository.reactive.ReactiveCrudRepository;
import reactor.core.publisher.Flux;
import reactor.core.publisher.Mono;

public interface SessionInviteRepository extends ReactiveCrudRepository<SessionInvite, Long> {

    /** Pending invitations addressed to a user, newest first. */
    @Query("SELECT * FROM session_invites WHERE invitee_casdoor_id = :casdoorId AND status = 'pending' ORDER BY created_at DESC")
    Flux<SessionInvite> findPendingFor(String casdoorId);

    /** Every invitation made for a session, newest first. */
    @Query("SELECT * FROM session_invites WHERE session_id = :sessionId ORDER BY created_at DESC")
    Flux<SessionInvite> findBySession(String sessionId);

    /** The pending invite of this role for this person to this session, if any. */
    @Query("SELECT * FROM session_invites WHERE session_id = :sessionId AND invitee_casdoor_id = :casdoorId AND role = :role AND status = 'pending' LIMIT 1")
    Mono<SessionInvite> findPending(String sessionId, String casdoorId, String role);
}
