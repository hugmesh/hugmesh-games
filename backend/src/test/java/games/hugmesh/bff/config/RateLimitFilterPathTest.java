package games.hugmesh.bff.config;

import org.junit.jupiter.api.Test;

import static org.assertj.core.api.Assertions.assertThat;

/** Which paths the per-address limit covers. */
class RateLimitFilterPathTest {

    @Test
    void askingToJoinIsLimited_butReadingWhetherItIsOpenIsNot() {
        assertThat(RateLimitFilter.matchedPrefix("/api/join-requests")).isNotNull();
        assertThat(RateLimitFilter.matchedPrefix("/api/join-requests/")).isNotNull();
        assertThat(RateLimitFilter.matchedPrefix("/api/join-requests/status")).isNull();
        assertThat(RateLimitFilter.matchedPrefix("/api/mod/join-requests/7/let-in")).isNull();
        assertThat(RateLimitFilter.matchedPrefix("/api/auth/token")).isNotNull();
    }
}
