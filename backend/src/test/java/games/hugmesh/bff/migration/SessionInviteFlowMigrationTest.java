package games.hugmesh.bff.migration;

import games.hugmesh.bff.model.GameSession;
import games.hugmesh.bff.model.SessionInvite;
import games.hugmesh.bff.model.SessionMember;
import games.hugmesh.bff.model.SessionWatcher;
import games.hugmesh.bff.repository.GameSessionRepository;
import games.hugmesh.bff.repository.SessionMemberRepository;
import games.hugmesh.bff.repository.SessionWatcherRepository;
import games.hugmesh.bff.service.SessionInviteService;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.ExtendWith;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.dao.DuplicateKeyException;
import org.springframework.test.context.DynamicPropertyRegistry;
import org.springframework.test.context.DynamicPropertySource;
import org.testcontainers.containers.PostgreSQLContainer;

import java.time.Instant;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

/**
 * Migration {@code 064-session-invites-and-watchers.xml} and {@link SessionInviteService} against a
 * real Postgres migrated by the full Liquibase changelog: the SQL, the partial unique indexes and
 * the R2DBC mapping that the mocked service test cannot see.
 */
@SpringBootTest(properties = {
    // No pre-allocated R2DBC connections so the pool starts empty; every
    // connection is opened AFTER Liquibase commits.
    "spring.r2dbc.pool.initial-size=0",
    // The sweep is @Scheduled and this test writes deliberately-stale rows.
    // Leaving it armed would let a background tick reap the fixtures out from
    // under an assertion. (It also exercises the kill-switch by using it.)
    "app.sessions.reap-enabled=false",
    "spring.cassandra.contact-points=",
    "spring.autoconfigure.exclude="
            + "org.springframework.boot.cassandra.autoconfigure.CassandraAutoConfiguration,"
            + "org.springframework.boot.data.cassandra.autoconfigure.DataCassandraAutoConfiguration,"
            + "org.springframework.boot.data.cassandra.autoconfigure.DataCassandraReactiveAutoConfiguration,"
            + "org.springframework.boot.data.cassandra.autoconfigure.DataCassandraReactiveRepositoriesAutoConfiguration,"
            + "org.springframework.boot.data.cassandra.autoconfigure.DataCassandraRepositoriesAutoConfiguration",
})
@ExtendWith(SessionInviteFlowMigrationTest.PostgresLifecycle.class)
class SessionInviteFlowMigrationTest {

    private static final PostgreSQLContainer<?> postgres = new PostgreSQLContainer<>("postgres:16");

    /** Same external-DB escape hatch as the other migration tests. */
    private static boolean usingExternalDb() {
        return System.getenv("SG_TEST_PG_R2DBC_URL") != null;
    }

    static class PostgresLifecycle implements
            org.junit.jupiter.api.extension.BeforeAllCallback,
            org.junit.jupiter.api.extension.AfterAllCallback {
        @Override public void beforeAll(org.junit.jupiter.api.extension.ExtensionContext ctx) {
            if (!usingExternalDb()) postgres.start();
        }
        @Override public void afterAll(org.junit.jupiter.api.extension.ExtensionContext ctx) {
            if (!usingExternalDb()) postgres.stop();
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
        reg.add("spring.liquibase.enabled", () -> "true");
    }

    @Autowired private GameSessionRepository sessions;
    @Autowired private SessionMemberRepository members;
    @Autowired private SessionWatcherRepository watchers;
    @Autowired private SessionInviteService invites;

    private String sid;
    private String host;
    private String guest;

    @BeforeEach
    void fixture() {
        String n = Long.toHexString(System.nanoTime());
        sid = "s-" + n;
        host = "host-" + n;
        guest = "guest-" + n;
        GameSession s = new GameSession();
        s.setId(sid);
        s.setName("test " + n);
        s.setGameSlug("chess");
        s.setCreatorCasdoorId(host);
        s.setMaxPlayers(2);
        s.setVisibility("private");
        s.setCreatedAt(Instant.now());
        sessions.save(s.markNew()).block();
        SessionMember m = new SessionMember();
        m.setSessionId(sid);
        m.setCasdoorId(host);
        m.setSlotIndex(0);
        m.setCreator(true);
        m.setJoinedAt(Instant.now());
        m.setLastSeenAt(Instant.now());
        members.save(m).block();
    }

    @Test
    void an_invite_is_stored_and_a_repeat_returns_the_same_row() {
        SessionInvite a = invites.invite(sid, host, guest, "watcher").block();
        SessionInvite b = invites.invite(sid, host, guest, "watcher").block();
        assertThat(a).isNotNull();
        assertThat(a.getId()).isNotNull();
        assertThat(b.getId()).as("the partial unique index keeps one pending invite").isEqualTo(a.getId());
        assertThat(invites.pendingFor(guest).collectList().block()).hasSize(1);
    }

    @Test
    void accepting_a_watcher_invite_watches_without_taking_a_seat() {
        SessionInvite i = invites.invite(sid, host, guest, "watcher").block();
        assertThat(invites.respond(i.getId(), guest, true).block().getStatus()).isEqualTo("accepted");

        assertThat(invites.isWatching(sid, guest).block()).isTrue();
        assertThat(members.countBySessionIdAndLeftAtIsNull(sid).block())
                .as("a watcher holds no seat and does not count against maxPlayers").isEqualTo(1);
        assertThat(members.findActive(sid, guest).blockOptional()).isEmpty();
        assertThat(invites.watchersOf(sid, host).collectList().block()).hasSize(1);
        assertThat(invites.pendingFor(guest).collectList().block()).isEmpty();
    }

    @Test
    void a_watcher_can_stop_and_watch_again() {
        SessionInvite i = invites.invite(sid, host, guest, "watcher").block();
        invites.respond(i.getId(), guest, true).block();
        invites.stopWatching(sid, guest).block();
        assertThat(invites.isWatching(sid, guest).block()).isFalse();

        SessionInvite again = invites.invite(sid, host, guest, "watcher").block();
        invites.respond(again.getId(), guest, true).block();
        assertThat(invites.isWatching(sid, guest).block()).isTrue();
    }

    @Test
    void the_database_allows_one_active_watch_per_person_per_session() {
        SessionWatcher w = new SessionWatcher();
        w.setSessionId(sid);
        w.setCasdoorId(guest);
        w.setJoinedAt(Instant.now());
        watchers.save(w).block();
        SessionWatcher dup = new SessionWatcher();
        dup.setSessionId(sid);
        dup.setCasdoorId(guest);
        dup.setJoinedAt(Instant.now());
        assertThatThrownBy(() -> watchers.save(dup).block()).isInstanceOf(DuplicateKeyException.class);
    }

    @Test
    void an_invite_to_a_session_that_has_closed_is_not_offered() {
        invites.invite(sid, host, guest, "player").block();
        GameSession s = sessions.findById(sid).block();
        s.setClosedAt(Instant.now());
        sessions.save(s).block();
        assertThat(invites.pendingFor(guest).collectList().block()).isEmpty();
    }

    @Test
    void the_database_refuses_an_unknown_role_or_status() {
        SessionInvite bad = new SessionInvite();
        bad.setSessionId(sid);
        bad.setInviteeCasdoorId(guest);
        bad.setInviterCasdoorId(host);
        bad.setRole("owner");
        bad.setStatus("pending");
        bad.setCreatedAt(Instant.now());
        assertThatThrownBy(() -> inviteRepo.save(bad).block()).isInstanceOf(Exception.class);
    }

    @Autowired private games.hugmesh.bff.repository.SessionInviteRepository inviteRepo;
}
