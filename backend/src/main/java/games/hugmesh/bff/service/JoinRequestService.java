package games.hugmesh.bff.service;

import games.hugmesh.bff.model.JoinRequest;
import games.hugmesh.bff.repository.JoinRequestRepository;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.http.HttpStatus;
import org.springframework.stereotype.Service;
import org.springframework.web.server.ResponseStatusException;
import reactor.core.publisher.Flux;
import reactor.core.publisher.Mono;

import java.util.Locale;
import java.util.regex.Pattern;

/** The queue of people asking for a games account: ask, let in, refuse (decision 030). */
@Service
public class JoinRequestService {

    private static final Logger log = LoggerFactory.getLogger(JoinRequestService.class);

    private static final Pattern STAFF_NAMES = Pattern.compile(
            "^(admin|administrator|superadmin|root|system|support|staff|official|hugmesh|mod|moderator|publisher)([-_0-9].*)?$");

    private final JoinRequestRepository requests;
    private final GamesAccounts accounts;
    private final boolean enabled;
    private final long maxPending;

    public JoinRequestService(JoinRequestRepository requests, GamesAccounts accounts,
                              @Value("${app.join-requests.enabled:false}") boolean enabled,
                              @Value("${app.join-requests.max-pending:200}") long maxPending) {
        this.requests = requests;
        this.accounts = accounts;
        this.enabled = enabled;
        this.maxPending = maxPending;
    }

    public boolean isEnabled() {
        return enabled;
    }

    public Mono<JoinRequest> ask(String username, String displayName, String message, String password) {
        if (!enabled) return closed();
        if (isReserved(username)) return taken();
        return requests.nameCarriesRights(username)
                .flatMap(carries -> carries ? JoinRequestService.<Long>taken()
                        : requests.countByStatus(JoinRequest.PENDING))
                .filter(waiting -> waiting < maxPending)
                .switchIfEmpty(Mono.error(new ResponseStatusException(HttpStatus.SERVICE_UNAVAILABLE,
                        "Too many people are waiting already. Please try again later.")))
                .flatMap(waiting -> accounts.createWaiting(username, displayName, password))
                .flatMap(id -> requests.save(JoinRequest.pending(username, displayName, message, id))
                        // Without its row nobody could ever let the account in, so take it back.
                        .onErrorResume(e -> accounts.delete(username, id).onErrorComplete().then(Mono.error(e))))
                .onErrorResume(GamesAccounts.NameTakenException.class, e -> taken())
                .onErrorMap(GamesAccounts.AccountsUnavailableException.class, JoinRequestService::unavailable);
    }

    public Flux<JoinRequest> waiting() {
        return enabled ? requests.pending() : Flux.from(closed());
    }

    public Flux<JoinRequest> decided() {
        return enabled ? requests.recentlyDecided() : Flux.from(closed());
    }

    public Mono<JoinRequest> letIn(long id, String byId, String byName) {
        return decide(id, JoinRequest.APPROVED, byId, byName);
    }

    public Mono<JoinRequest> refuse(long id, String byId, String byName) {
        return decide(id, JoinRequest.REFUSED, byId, byName);
    }

    /** Claims the request first, so two people deciding at once cannot both act on the account. */
    private Mono<JoinRequest> decide(long id, String status, String byId, String byName) {
        if (!enabled) return closed();
        return requests.findById(id)
                .switchIfEmpty(Mono.error(new ResponseStatusException(HttpStatus.NOT_FOUND, "No such request.")))
                .flatMap(row -> requests.decide(id, status, byId, byName)
                        .filter(changed -> changed == 1)
                        .switchIfEmpty(Mono.error(new ResponseStatusException(HttpStatus.CONFLICT,
                                "Somebody has already decided this request.")))
                        .flatMap(changed -> carryOut(row, status)
                                .onErrorResume(e -> requests.reopen(id, status).then(Mono.<Void>error(e))))
                        .then(Mono.defer(() -> requests.findById(id))))
                .doOnNext(row -> log.info("[join-requests] request {} {} by {}", id, status, byId))
                .onErrorMap(GamesAccounts.NotWaitingException.class, e -> new ResponseStatusException(
                        HttpStatus.CONFLICT, "That account was changed or removed in Casdoor. An admin has to look at it."))
                .onErrorMap(GamesAccounts.AccountsUnavailableException.class, JoinRequestService::unavailable);
    }

    private Mono<Void> carryOut(JoinRequest row, String status) {
        if (JoinRequest.APPROVED.equals(status)) return accounts.letIn(row.username(), row.casdoorId());
        // Refusing somebody whose account is already gone is done, not an error.
        return accounts.delete(row.username(), row.casdoorId())
                .onErrorResume(GamesAccounts.NotWaitingException.class, e -> Mono.empty());
    }

    private static ResponseStatusException unavailable(Throwable e) {
        log.warn("[join-requests] {}", e.getMessage());
        return new ResponseStatusException(HttpStatus.BAD_GATEWAY, "The sign-in service did not answer. Please try again.");
    }

    /** Names that would pass for staff, for one of the seeded accounts, or for a Casdoor id. */
    static boolean isReserved(String username) {
        String name = username.toLowerCase(Locale.ROOT);
        return STAFF_NAMES.matcher(name).find() || UserDirectoryService.looksLikeUuid(name);
    }

    private static <T> Mono<T> taken() {
        return Mono.error(new ResponseStatusException(HttpStatus.CONFLICT,
                "That username is taken. Please choose another."));
    }

    private static <T> Mono<T> closed() {
        return Mono.error(new ResponseStatusException(HttpStatus.NOT_FOUND, "This portal does not take requests to join."));
    }
}
