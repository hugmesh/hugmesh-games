package games.hugmesh.bff.config;

import org.junit.jupiter.api.Test;
import org.springframework.mock.http.server.reactive.MockServerHttpRequest;
import org.springframework.mock.web.server.MockServerWebExchange;

import java.net.InetSocketAddress;

import static org.assertj.core.api.Assertions.assertThat;

/** Which paths the per-address limit covers, and whose address it counts. */
class RateLimitFilterPathTest {

    @Test
    void askingToJoinIsLimited_butReadingWhetherItIsOpenIsNot() {
        assertThat(RateLimitFilter.matchedPrefix("/api/join-requests")).isNotNull();
        assertThat(RateLimitFilter.matchedPrefix("/api/join-requests/")).isNotNull();
        assertThat(RateLimitFilter.matchedPrefix("/api/join-requests/status")).isNull();
        assertThat(RateLimitFilter.matchedPrefix("/api/mod/join-requests/7/let-in")).isNull();
        assertThat(RateLimitFilter.matchedPrefix("/api/auth/token")).isNotNull();
    }

    private static String clientIp(int proxies, String... forwardedFor) {
        return RateLimitFilter.clientIp(MockServerWebExchange.from(MockServerHttpRequest.get("/api/auth/token")
                .remoteAddress(new InetSocketAddress("10.0.0.9", 1234))
                .header("X-Forwarded-For", forwardedFor)), proxies);
    }

    @Test
    void anAddressTheCallerSentIsNotCounted() {
        assertThat(clientIp(1, "1.1.1.1, 203.0.113.7")).isEqualTo("203.0.113.7");
        assertThat(clientIp(1, "1.1.1.1", "203.0.113.7")).as("sent as two header lines").isEqualTo("203.0.113.7");
        assertThat(clientIp(2, "1.1.1.1, 203.0.113.7, 10.0.0.2")).isEqualTo("203.0.113.7");
    }

    @Test
    void withoutProxiesOrHeaderTheConnectionCounts() {
        assertThat(clientIp(0, "1.1.1.1")).isEqualTo("10.0.0.9");
        assertThat(clientIp(1)).isEqualTo("10.0.0.9");
        assertThat(clientIp(2, "203.0.113.7")).isEqualTo("203.0.113.7");
    }
}
