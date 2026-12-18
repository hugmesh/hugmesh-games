package games.hugmesh.bff.repository;

import games.hugmesh.bff.model.SessionWatcher;
import org.springframework.data.r2dbc.repository.Query;
import org.springframework.data.repository.reactive.ReactiveCrudRepository;
import reactor.core.publisher.Flux;
import reactor.core.publisher.Mono;

public interface SessionWatcherRepository extends ReactiveCrudRepository<SessionWatcher, Long> {

    /** The active watch row for a (session, user) pair, if any. */
    @Query("SELECT * FROM session_watchers WHERE session_id = :sessionId AND casdoor_id = :casdoorId AND left_at IS NULL LIMIT 1")
    Mono<SessionWatcher> findActive(String sessionId, String casdoorId);

    /** Everyone currently watching a session. */
    @Query("SELECT * FROM session_watchers WHERE session_id = :sessionId AND left_at IS NULL ORDER BY joined_at")
    Flux<SessionWatcher> findActiveBySession(String sessionId);
}
