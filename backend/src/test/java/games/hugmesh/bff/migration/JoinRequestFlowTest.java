package games.hugmesh.bff.migration;

import games.hugmesh.bff.model.JoinRequest;
import games.hugmesh.bff.repository.JoinRequestRepository;
import games.hugmesh.bff.service.JoinRequestService;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.ExtendWith;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.context.ApplicationContext;
import org.springframework.test.context.DynamicPropertyRegistry;
import org.springframework.test.context.DynamicPropertySource;
import org.springframework.test.web.reactive.server.WebTestClient;
import org.springframework.web.server.ResponseStatusException;
import org.testcontainers.containers.GenericContainer;
import org.testcontainers.containers.PostgreSQLContainer;
import org.testcontainers.containers.wait.strategy.Wait;
import reactor.core.publisher.Mono;

import java.util.List;
import java.util.Map;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.catchThrowableOfType;

/**
 * Asking for a games account, letting somebody in and refusing them (decision 030), against a real Postgres
 * and a real Casdoor of the version the games realm runs. What a blocked account can do is Casdoor's own
 * behaviour, so a stub would only repeat our guess about it.
 */
@SpringBootTest(properties = {
    // No pre-allocated R2DBC connections so the pool starts empty; every
    // connection is opened AFTER Liquibase commits.
    "spring.r2dbc.pool.initial-size=0",
    "app.sessions.reap-enabled=false",
    "app.join-requests.enabled=true",
    "app.join-requests.max-pending=3",
    "spring.cassandra.contact-points=",
    "spring.autoconfigure.exclude="
            + "org.springframework.boot.cassandra.autoconfigure.CassandraAutoConfiguration,"
            + "org.springframework.boot.data.cassandra.autoconfigure.DataCassandraAutoConfiguration,"
            + "org.springframework.boot.data.cassandra.autoconfigure.DataCassandraReactiveAutoConfiguration,"
            + "org.springframework.boot.data.cassandra.autoconfigure.DataCassandraReactiveRepositoriesAutoConfiguration,"
            + "org.springframework.boot.data.cassandra.autoconfigure.DataCassandraRepositoriesAutoConfiguration",
})
@ExtendWith(JoinRequestFlowTest.PostgresLifecycle.class)
class JoinRequestFlowTest {

    private static final PostgreSQLContainer<?> postgres = new PostgreSQLContainer<>("postgres:16");

    private static final GenericContainer<?> casdoor = new GenericContainer<>("casbin/casdoor:3.80.0")
            .withExposedPorts(8000)
            .withEnv(Map.of("driverName", "sqlite", "dataSourceName", "file:/tmp/casdoor.db?cache=shared",
                    "dbName", "casdoor", "RUNNING_IN_DOCKER", "true"))
            .waitingFor(Wait.forHttp("/api/health"));

    private static String casdoorUrl() {
        return "http://" + casdoor.getHost() + ":" + casdoor.getMappedPort(8000);
    }

    /** Same external-DB escape hatch as the other migration tests. */
    private static boolean usingExternalDb() {
        return System.getenv("SG_TEST_PG_R2DBC_URL") != null;
    }

    static class PostgresLifecycle implements
            org.junit.jupiter.api.extension.BeforeAllCallback,
            org.junit.jupiter.api.extension.AfterAllCallback {
        @Override public void beforeAll(org.junit.jupiter.api.extension.ExtensionContext ctx) {
            if (!usingExternalDb()) postgres.start();
            casdoor.start();
            CasdoorFixture.seed(casdoorUrl());
        }
        @Override public void afterAll(org.junit.jupiter.api.extension.ExtensionContext ctx) {
            if (!usingExternalDb()) postgres.stop();
            casdoor.stop();
        }
    }

    @DynamicPropertySource
    static void registerProps(DynamicPropertyRegistry reg) {
        if (usingExternalDb()) {
            reg.add("spring.r2dbc.url",           () -> System.getenv("SG_TEST_PG_R2DBC_URL"));
            reg.add("spring.r2dbc.username",      () -> System.getenv("SG_TEST_PG_USER"));
            reg.add("spring.r2dbc.password",      () -> System.getenv("SG_TEST_PG_PASS"));
            reg.add("spring.datasource.url",      () -> System.getenv("SG_TEST_PG_JDBC_URL"));
            reg.add("spring.datasource.username", () -> System.getenv("SG_TEST_PG_USER"));
            reg.add("spring.datasource.password", () -> System.getenv("SG_TEST_PG_PASS"));
        } else {
            reg.add("spring.r2dbc.url", () -> String.format(
                    "r2dbc:postgresql://%s:%d/%s",
                    postgres.getHost(), postgres.getFirstMappedPort(), postgres.getDatabaseName()));
            reg.add("spring.r2dbc.username", postgres::getUsername);
            reg.add("spring.r2dbc.password", postgres::getPassword);
            reg.add("spring.datasource.url", postgres::getJdbcUrl);
            reg.add("spring.datasource.username", postgres::getUsername);
            reg.add("spring.datasource.password", postgres::getPassword);
        }
        reg.add("casdoor.endpoint", JoinRequestFlowTest::casdoorUrl);
        reg.add("casdoor.client-id", () -> CasdoorFixture.CLIENT);
        reg.add("casdoor.client-secret", () -> CasdoorFixture.SECRET);
        reg.add("casdoor.organization", () -> "threewizards");
        reg.add("spring.liquibase.enabled", () -> "true");
    }

    @Autowired private JoinRequestService service;
    @Autowired private JoinRequestRepository requests;
    @Autowired private ApplicationContext context;

    private String name;

    @BeforeEach
    void freshName() {
        requests.deleteAll().block();
        name = "ada" + Long.toHexString(System.nanoTime());
    }

    private JoinRequest ask() {
        return service.ask(name, "Ada", "hello", CasdoorFixture.PASSWORD).block();
    }

    /** What the sign-in page gets from this BFF. */
    private int signInThroughBff(String password) {
        return WebTestClient.bindToApplicationContext(context).build()
                .post().uri("/api/auth/token").bodyValue(Map.of("username", name, "password", password))
                .exchange().returnResult(String.class).getStatus().value();
    }

    private static int statusOf(Mono<?> call) {
        return catchThrowableOfType(ResponseStatusException.class, call::block).getStatusCode().value();
    }

    @Test
    void aNewAccountCannotSignInUntilItIsLetIn() {
        JoinRequest asked = ask();
        assertThat(asked.status()).isEqualTo(JoinRequest.PENDING);
        assertThat(service.waiting().map(JoinRequest::username).collectList().block()).containsExactly(name);
        assertThat(CasdoorFixture.signIn(name)).isEqualTo(400);
        assertThat(signInThroughBff(CasdoorFixture.PASSWORD)).isEqualTo(403);

        JoinRequest done = service.letIn(asked.id(), "mod-id", "mo").block();

        assertThat(done.status()).isEqualTo(JoinRequest.APPROVED);
        assertThat(done.decidedByName()).isEqualTo("mo");
        assertThat(CasdoorFixture.signIn(name)).isEqualTo(200);
        assertThat(signInThroughBff(CasdoorFixture.PASSWORD)).isEqualTo(200);
        assertThat(signInThroughBff("wrong-password")).as("a wrong password is refused, not a server error").isEqualTo(401);
        assertThat(CasdoorFixture.user(name)).containsEntry("displayName", "Ada").containsEntry("isAdmin", false);
        assertThat(service.waiting().collectList().block()).isEmpty();
        assertThat(service.decided().map(JoinRequest::username).collectList().block()).containsExactly(name);
    }

    @Test
    void anUnknownNameLooksLikeAWrongPassword() {
        assertThat(signInThroughBff(CasdoorFixture.PASSWORD)).isEqualTo(401);
    }

    @Test
    void refusingDeletesTheAccountAndFreesTheName() {
        service.refuse(ask().id(), "mod-id", "mo").block();
        assertThat(CasdoorFixture.user(name)).isNull();
        assertThat(ask().status()).isEqualTo(JoinRequest.PENDING);
    }

    @Test
    void onlyOneOfTwoSimultaneousDecisionsCounts() {
        long id = ask().id();
        List<String> results = Mono.zip(
                service.letIn(id, "a", "a").map(r -> "ok").onErrorReturn("refused"),
                service.refuse(id, "b", "b").map(r -> "ok").onErrorReturn("refused"),
                List::of).block();
        assertThat(results).containsExactlyInAnyOrder("ok", "refused");
        JoinRequest row = requests.findById(id).block();
        assertThat(CasdoorFixture.signIn(name)).isEqualTo(JoinRequest.APPROVED.equals(row.status()) ? 200 : 400);
        assertThat(statusOf(service.letIn(id, "c", "c"))).isEqualTo(409);
    }

    @Test
    void theQueueCannotUnblockAnAccountItDidNotCreate() {
        CasdoorFixture.addBlocked(name);
        String id = (String) CasdoorFixture.user(name).get("id");
        long row = requests.save(JoinRequest.pending(name, "Ada", null, id)).block().id();
        assertThat(statusOf(service.letIn(row, "m", "m"))).isEqualTo(409);
        assertThat(CasdoorFixture.signIn(name)).isEqualTo(400);
        assertThat(requests.findById(row).block().status()).as("back in the queue").isEqualTo(JoinRequest.PENDING);
        service.refuse(row, "m", "m").block();
        assertThat(CasdoorFixture.user(name)).as("not ours to delete").isNotNull();
    }

    @Test
    void takenAndRightCarryingNamesAreRefused() {
        CasdoorFixture.addBlocked(name);
        assertThat(statusOf(service.ask(name, "x", null, CasdoorFixture.PASSWORD))).isEqualTo(409);
        for (String bad : List.of("publisher-three-wizards", "Mod-Dodecahedron", "admin", "hugmesh_support",
                "21c51347-c1c7-421b-a104-25a52c06b4d0")) {
            assertThat(statusOf(service.ask(bad, "x", null, CasdoorFixture.PASSWORD))).as(bad).isEqualTo(409);
            assertThat(CasdoorFixture.user(bad)).as(bad).isNull();
        }
        assertThat(requests.nameCarriesRights("Publisher-Three-Wizards").block()).isTrue();
        assertThat(requests.nameCarriesRights("modesty").block()).isFalse();
    }

    @Test
    void theQueueIsCapped() {
        for (int i = 0; i < 3; i++) service.ask(name + i, "x", null, CasdoorFixture.PASSWORD).block();
        assertThat(statusOf(service.ask(name + "x", "x", null, CasdoorFixture.PASSWORD))).isEqualTo(503);
        assertThat(CasdoorFixture.user(name + "x")).isNull();
    }
}
