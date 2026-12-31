package games.hugmesh.bff.migration;

import com.fasterxml.jackson.databind.ObjectMapper;

import java.net.CookieManager;
import java.net.URI;
import java.net.URLEncoder;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.util.List;
import java.util.Map;
import java.util.UUID;

/** A throwaway Casdoor with the games org and app, driven by its own built-in admin. */
final class CasdoorFixture {

    static final String CLIENT = "twclient001";
    static final String SECRET = UUID.randomUUID().toString();
    static final String PASSWORD = UUID.randomUUID().toString();

    private static final ObjectMapper JSON = new ObjectMapper();
    private static final HttpClient ADMIN = HttpClient.newBuilder().cookieHandler(new CookieManager()).build();
    private static String base;

    private CasdoorFixture() {}

    static void seed(String url) {
        base = url;
        // The fresh image's own default password.
        ok(post("/api/login", Map.of("application", "app-built-in", "organization", "built-in",
                "username", "admin", "password", "123", "type", "login")));
        ok(post("/api/add-organization", Map.of("owner", "admin", "name", "threewizards", "displayName", "Games",
                "passwordType", "pbkdf2-salt")));
        ok(post("/api/add-application", Map.of("owner", "admin", "name", "threewizards-app",
                "organization", "threewizards", "clientId", CLIENT, "clientSecret", SECRET, "cert", "cert-built-in",
                "enablePassword", true, "tokenFormat", "JWT", "expireInHours", 1,
                "grantTypes", List.of("password", "client_credentials"))));
    }

    /** An account somebody else blocked: not one the queue made. */
    static void addBlocked(String name) {
        ok(post("/api/add-user", Map.of("owner", "threewizards", "name", name, "displayName", name,
                "password", PASSWORD, "type", "normal-user", "isForbidden", true)));
    }

    @SuppressWarnings("unchecked")
    static Map<String, Object> user(String name) {
        return (Map<String, Object>) read(send(HttpRequest.newBuilder(
                URI.create(base + "/api/get-user?id=threewizards/" + name)).GET())).get("data");
    }

    /** The HTTP status of a password sign-in: 200 with a token, 400 when refused. */
    static int signIn(String name) {
        String form = "grant_type=password&client_id=" + CLIENT + "&client_secret=" + SECRET + "&username="
                + URLEncoder.encode(name, StandardCharsets.UTF_8) + "&password=" + PASSWORD;
        return send(HttpRequest.newBuilder(URI.create(base + "/api/login/oauth/access_token"))
                .header("Content-Type", "application/x-www-form-urlencoded")
                .POST(HttpRequest.BodyPublishers.ofString(form))).statusCode();
    }

    private static Map<String, Object> post(String path, Map<String, Object> body) {
        try {
            return read(send(HttpRequest.newBuilder(URI.create(base + path)).header("Content-Type", "application/json")
                    .POST(HttpRequest.BodyPublishers.ofString(JSON.writeValueAsString(body)))));
        } catch (java.io.IOException e) {
            throw new IllegalStateException(e);
        }
    }

    private static HttpResponse<String> send(HttpRequest.Builder request) {
        try {
            return ADMIN.send(request.build(), HttpResponse.BodyHandlers.ofString());
        } catch (java.io.IOException e) {
            throw new IllegalStateException(e);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            throw new IllegalStateException(e);
        }
    }

    @SuppressWarnings("unchecked")
    private static Map<String, Object> read(HttpResponse<String> response) {
        try {
            return JSON.readValue(response.body(), Map.class);
        } catch (java.io.IOException e) {
            throw new IllegalStateException(e);
        }
    }

    private static void ok(Map<String, Object> answer) {
        if (!"ok".equals(answer.get("status"))) throw new IllegalStateException("Casdoor: " + answer.get("msg"));
    }
}
