package games.hugmesh.bff.controller;

import games.hugmesh.bff.config.BanGateFilter;
import games.hugmesh.bff.config.DomainGuardFilter;
import games.hugmesh.bff.config.RateLimitFilter;
import games.hugmesh.bff.config.SecurityConfig;
import games.hugmesh.bff.config.SecurityHeadersFilter;
import games.hugmesh.bff.controller.support.SecuritySliceSupport;
import games.hugmesh.bff.model.JoinRequest;
import games.hugmesh.bff.service.JoinRequestService;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.webflux.test.autoconfigure.WebFluxTest;
import org.springframework.context.annotation.ComponentScan.Filter;
import org.springframework.context.annotation.FilterType;
import org.springframework.context.annotation.Import;
import org.springframework.test.context.bean.override.mockito.MockitoBean;
import org.springframework.test.web.reactive.server.WebTestClient;
import reactor.core.publisher.Flux;
import reactor.core.publisher.Mono;

import java.util.Map;

import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyLong;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.verifyNoInteractions;
import static org.mockito.Mockito.when;
import static org.springframework.security.test.web.reactive.server.SecurityMockServerConfigurers.csrf;

/** Who may ask, and who may decide: anyone, and games mods and games admins only. */
@WebFluxTest(controllers = JoinRequestController.class,
        excludeFilters = @Filter(type = FilterType.ASSIGNABLE_TYPE, classes = {
                BanGateFilter.class, DomainGuardFilter.class,
                RateLimitFilter.class, SecurityHeadersFilter.class}))
@Import({SecurityConfig.class, SecuritySliceSupport.TenantBeans.class})
class JoinRequestControllerHttpAuthzTest {

    private static final String[] QUEUE = {"/api/mod/join-requests", "/api/mod/join-requests/decided"};
    private static final String[] DECIDE = {"/api/mod/join-requests/7/let-in", "/api/mod/join-requests/7/refuse"};

    @Autowired WebTestClient web;
    @MockitoBean JoinRequestService service;

    private static Map<String, String> body(String username, String password) {
        return Map.of("username", username, "displayName", " Ada ", "password", password);
    }

    @Test
    void anyoneMayAsk_andThePasswordIsNotEchoed() {
        when(service.ask(any(), any(), any(), any()))
                .thenReturn(Mono.just(JoinRequest.pending("ada", "Ada", null, "id-1")));
        web.mutateWith(csrf()).post().uri("/api/join-requests").bodyValue(body("ada", "long-enough-pw"))
                .exchange().expectStatus().isAccepted().expectBody().json("{\"status\":\"PENDING\"}",
                        org.springframework.test.json.JsonCompareMode.STRICT);
        verify(service).ask("ada", "Ada", null, "long-enough-pw");
    }

    @ParameterizedTest
    @ValueSource(strings = {"ab", "-ada", "a/da", "a da", "ada?x=1", "ada@x", "ada.lovelace"})
    void aBadUsernameIsRefused(String username) {
        web.mutateWith(csrf()).post().uri("/api/join-requests").bodyValue(body(username, "long-enough-pw"))
                .exchange().expectStatus().isBadRequest();
        verifyNoInteractions(service);
    }

    @Test
    void aShortPasswordIsRefused() {
        web.mutateWith(csrf()).post().uri("/api/join-requests").bodyValue(body("ada", "short"))
                .exchange().expectStatus().isBadRequest();
        verifyNoInteractions(service);
    }

    @Test
    void strangersAndPlayersSeeAndDecideNothing() {
        WebTestClient player = web.mutateWith(SecuritySliceSupport.user("p")).mutateWith(csrf());
        WebTestClient publisher = web.mutateWith(SecuritySliceSupport.publisher("p")).mutateWith(csrf());
        WebTestClient stranger = web.mutateWith(csrf());
        for (String path : QUEUE) {
            stranger.get().uri(path).exchange().expectStatus().isUnauthorized();
            player.get().uri(path).exchange().expectStatus().isForbidden();
            publisher.get().uri(path).exchange().expectStatus().isForbidden();
        }
        for (String path : DECIDE) {
            stranger.post().uri(path).exchange().expectStatus().isUnauthorized();
            player.post().uri(path).exchange().expectStatus().isForbidden();
            publisher.post().uri(path).exchange().expectStatus().isForbidden();
        }
        verifyNoInteractions(service);
    }

    @Test
    void modsAndAdminsSeeTheQueueAndDecide_underTheirOwnId() {
        JoinRequest row = JoinRequest.pending("ada", "Ada", null, "id-1");
        when(service.waiting()).thenReturn(Flux.just(row));
        when(service.decided()).thenReturn(Flux.empty());
        when(service.letIn(anyLong(), any(), any())).thenReturn(Mono.just(row));
        when(service.refuse(anyLong(), any(), any())).thenReturn(Mono.just(row));
        for (var who : Map.of("mo", SecuritySliceSupport.mod("mo"), "al", SecuritySliceSupport.admin("al")).entrySet()) {
            WebTestClient client = web.mutateWith(who.getValue()).mutateWith(csrf());
            for (String path : QUEUE) client.get().uri(path).exchange().expectStatus().isOk();
            for (String path : DECIDE) client.post().uri(path).exchange().expectStatus().isOk();
            verify(service).letIn(eq(7L), eq(who.getKey()), any());
            verify(service).refuse(eq(7L), eq(who.getKey()), any());
        }
    }
}
