package games.hugmesh.bff.service;

import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.http.MediaType;
import org.springframework.stereotype.Component;
import org.springframework.web.reactive.function.client.WebClient;
import reactor.core.publisher.Mono;

import java.time.Duration;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * Creates, lets in and deletes accounts in the games' own Casdoor for {@link JoinRequestService}.
 *
 * <p>It only ever touches an account it created itself and nobody has let in yet: tagged {@link #WAITING},
 * still blocked, with the same Casdoor id, an ordinary user. Everyone else's account is out of reach, so the
 * queue cannot unblock somebody an admin blocked.
 *
 * <p>Measured on Casdoor 3.80.0: the app's client-credentials token may call add-, update- and delete-user;
 * a password sign-in to a blocked account is refused; {@code columns=} limits what update-user writes.
 */
@Component
public class GamesAccounts {

    /** Casdoor {@code tag} of an account that waits for a decision. */
    static final String WAITING = "games-join-waiting";
    private static final String LET_IN = "games-join-let-in";
    private static final Duration TIMEOUT = Duration.ofSeconds(10);

    /** The username is already in use in the games' Casdoor. */
    public static class NameTakenException extends RuntimeException {}

    /** The account is not one this queue may change, or it no longer exists. */
    public static class NotWaitingException extends RuntimeException {}

    /** Casdoor refused or did not answer. */
    public static class AccountsUnavailableException extends RuntimeException {
        AccountsUnavailableException(String message) { super(message); }
    }

    private final WebClient casdoor;
    private final String clientId;
    private final String clientSecret;
    private final String organization;

    @Autowired
    public GamesAccounts(@Value("${casdoor.endpoint}") String endpoint,
                         @Value("${casdoor.client-id}") String clientId,
                         @Value("${casdoor.client-secret}") String clientSecret,
                         @Value("${casdoor.organization}") String organization) {
        this.casdoor = WebClient.create(endpoint);
        this.clientId = clientId;
        this.clientSecret = clientSecret;
        this.organization = organization;
    }

    /** Creates a blocked account and returns its Casdoor id. */
    public Mono<String> createWaiting(String username, String displayName, String password) {
        Map<String, Object> user = new LinkedHashMap<>();
        user.put("owner", organization);
        user.put("name", username);
        user.put("displayName", displayName);
        user.put("password", password);
        user.put("type", "normal-user");
        user.put("tag", WAITING);
        user.put("isForbidden", true);
        return token().flatMap(token -> post(token, "/api/add-user", null, user)
                .flatMap(answer -> {
                    if (ok(answer)) return read(token, username);
                    String msg = String.valueOf(answer.get("msg"));
                    return msg.toLowerCase(java.util.Locale.ROOT).contains("already exists")
                            ? Mono.<Map<String, Object>>error(new NameTakenException())
                            : Mono.<Map<String, Object>>error(new AccountsUnavailableException("add-user refused"));
                })
                .flatMap(created -> isWaiting(created, null)
                        ? Mono.just((String) created.get("id"))
                        : Mono.error(new AccountsUnavailableException("the new account is not blocked"))));
    }

    /** Unblocks an account this queue created. */
    public Mono<Void> letIn(String username, String casdoorId) {
        return token().flatMap(token -> waiting(token, username, casdoorId).flatMap(user -> {
            Map<String, Object> changed = new LinkedHashMap<>(user);
            changed.put("isForbidden", false);
            changed.put("tag", LET_IN);
            return post(token, "/api/update-user", "is_forbidden,tag", changed);
        })).flatMap(answer -> done(answer, "update-user refused"));
    }

    /** Deletes an account this queue created and nobody let in. The username is free again. */
    public Mono<Void> delete(String username, String casdoorId) {
        return token().flatMap(token -> waiting(token, username, casdoorId)
                .flatMap(user -> post(token, "/api/delete-user", null,
                        Map.of("owner", organization, "name", username))))
                .flatMap(answer -> done(answer, "delete-user refused"));
    }

    private Mono<Map<String, Object>> waiting(String token, String username, String casdoorId) {
        return read(token, username)
                .filter(user -> isWaiting(user, casdoorId))
                .switchIfEmpty(Mono.error(new NotWaitingException()));
    }

    private boolean isWaiting(Map<String, Object> user, String casdoorId) {
        return user.get("id") instanceof String id && !id.isBlank()
                && (casdoorId == null || id.equals(casdoorId))
                && organization.equals(user.get("owner"))
                && WAITING.equals(user.get("tag"))
                && Boolean.TRUE.equals(user.get("isForbidden"))
                && !Boolean.TRUE.equals(user.get("isAdmin"));
    }

    private Mono<Void> done(Map<String, Object> answer, String problem) {
        return ok(answer) ? Mono.empty() : Mono.error(new AccountsUnavailableException(problem));
    }

    private static boolean ok(Map<String, Object> answer) {
        return "ok".equals(answer.get("status")) && "Affected".equals(answer.get("data"));
    }

    @SuppressWarnings("unchecked")
    private Mono<Map<String, Object>> read(String token, String username) {
        return casdoor.get()
                .uri(u -> u.path("/api/get-user").queryParam("id", "{id}").build(organization + "/" + username))
                .headers(h -> h.setBearerAuth(token))
                .retrieve().bodyToMono(Map.class).timeout(TIMEOUT)
                .onErrorMap(e -> new AccountsUnavailableException("get-user failed"))
                .flatMap(body -> body.get("data") instanceof Map<?, ?> user
                        ? Mono.just((Map<String, Object>) user) : Mono.empty());
    }

    @SuppressWarnings("unchecked")
    private Mono<Map<String, Object>> post(String token, String path, String columns, Map<String, Object> body) {
        return casdoor.post()
                .uri(u -> {
                    u.path(path);
                    if (columns == null) return u.build();
                    return u.queryParam("id", "{id}").queryParam("columns", "{columns}")
                            .build(organization + "/" + body.get("name"), columns);
                })
                .headers(h -> h.setBearerAuth(token))
                .contentType(MediaType.APPLICATION_JSON)
                .bodyValue(body)
                .retrieve().bodyToMono(Map.class).timeout(TIMEOUT)
                // The cause is dropped on purpose: a request error can quote what was sent.
                .onErrorMap(e -> new AccountsUnavailableException(path + " failed"))
                .map(m -> (Map<String, Object>) m);
    }

    private Mono<String> token() {
        var form = new org.springframework.util.LinkedMultiValueMap<String, String>();
        form.add("grant_type", "client_credentials");
        form.add("client_id", clientId);
        form.add("client_secret", clientSecret);
        return casdoor.post().uri("/api/login/oauth/access_token")
                .contentType(MediaType.APPLICATION_FORM_URLENCODED).bodyValue(form)
                .retrieve().bodyToMono(Map.class).timeout(TIMEOUT)
                .onErrorMap(e -> new AccountsUnavailableException("no app token"))
                .flatMap(m -> m.get("access_token") instanceof String t && !t.isBlank()
                        ? Mono.just(t) : Mono.error(new AccountsUnavailableException("no app token")));
    }
}
