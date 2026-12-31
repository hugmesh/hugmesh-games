package games.hugmesh.bff.repository;

import games.hugmesh.bff.model.JoinRequest;
import org.springframework.data.r2dbc.repository.Modifying;
import org.springframework.data.r2dbc.repository.Query;
import org.springframework.data.repository.reactive.ReactiveCrudRepository;
import reactor.core.publisher.Flux;
import reactor.core.publisher.Mono;

public interface JoinRequestRepository extends ReactiveCrudRepository<JoinRequest, Long> {

    @Query("SELECT * FROM join_requests WHERE status = 'PENDING' ORDER BY requested_at, id LIMIT 200")
    Flux<JoinRequest> pending();

    @Query("SELECT * FROM join_requests WHERE status <> 'PENDING' ORDER BY decided_at DESC, id DESC LIMIT 50")
    Flux<JoinRequest> recentlyDecided();

    Mono<Long> countByStatus(String status);

    /**
     * Whether a game right is recorded under this username. Liquibase seeds publisher and mod scopes by name
     * ({@code GamesAdminPolicy.seededUsernameOf}), so a stranger taking such a name would inherit the right.
     */
    @Query("SELECT EXISTS (SELECT 1 FROM publisher_game_scopes WHERE lower(casdoor_id) = lower(:username)) "
            + "OR EXISTS (SELECT 1 FROM mod_game_scopes WHERE lower(casdoor_id) = lower(:username))")
    Mono<Boolean> nameCarriesRights(String username);

    /** Takes the decision only if nobody has: 1 when this caller decided it, 0 when it was no longer pending. */
    @Modifying
    @Query("UPDATE join_requests SET status = :status, decided_by_casdoor_id = :byId, decided_by_name = :byName, "
            + "decided_at = now() WHERE id = :id AND status = 'PENDING'")
    Mono<Integer> decide(Long id, String status, String byId, String byName);

    /** Puts a request back in the queue when Casdoor did not carry the decision out. */
    @Modifying
    @Query("UPDATE join_requests SET status = 'PENDING', decided_by_casdoor_id = NULL, decided_by_name = NULL, "
            + "decided_at = NULL WHERE id = :id AND status = :status")
    Mono<Integer> reopen(Long id, String status);
}
