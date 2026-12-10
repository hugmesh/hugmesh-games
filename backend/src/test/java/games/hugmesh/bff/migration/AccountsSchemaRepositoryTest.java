package games.hugmesh.bff.migration;

import games.hugmesh.bff.model.accounts.ModProfile;
import games.hugmesh.bff.model.accounts.PlayerProfile;
import games.hugmesh.bff.model.accounts.ProducerProfile;
import games.hugmesh.bff.repository.accounts.ModProfileRepository;
import games.hugmesh.bff.repository.accounts.PlayerProfileRepository;
import games.hugmesh.bff.repository.accounts.ProducerProfileRepository;
import io.r2dbc.spi.ConnectionFactory;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.ExtendWith;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.r2dbc.core.DatabaseClient;
import org.springframework.test.context.DynamicPropertyRegistry;
import org.springframework.test.context.DynamicPropertySource;
import org.testcontainers.containers.PostgreSQLContainer;

import java.time.Instant;
import java.time.temporal.ChronoUnit;

import static org.assertj.core.api.Assertions.assertThat;

/**
 * hugmesh-games#55: the three per-role profile repositories reach their tables in the
 * {@code accounts} schema on a real Postgres migrated by the full Liquibase changelog
 * (Testcontainers, same lifecycle as {@link SessionMemberLivenessMigrationTest}).
 *
 * <p>The entities were mapped with {@code @Table("accounts.players")}, which Spring Data
 * quotes as ONE identifier, so every profile read and write failed with
 * {@code relation "accounts.players" does not exist} (500 on {@code GET /api/profile/me/player}
 * for every user). {@code ProfileControllerHttpAuthzTest} mocks the repositories, so nothing
 * reached this SQL before.
 */
@SpringBootTest(properties = {
    // No pre-allocated R2DBC connections so the pool starts empty; every
    // connection is opened AFTER Liquibase commits.
    "spring.r2dbc.pool.initial-size=0",
    // The session sweep is @Scheduled; nothing here needs it running.
    "app.sessions.reap-enabled=false",
    "spring.cassandra.contact-points=",
    "spring.autoconfigure.exclude="
            + "org.springframework.boot.cassandra.autoconfigure.CassandraAutoConfiguration,"
            + "org.springframework.boot.data.cassandra.autoconfigure.DataCassandraAutoConfiguration,"
            + "org.springframework.boot.data.cassandra.autoconfigure.DataCassandraReactiveAutoConfiguration,"
            + "org.springframework.boot.data.cassandra.autoconfigure.DataCassandraReactiveRepositoriesAutoConfiguration,"
            + "org.springframework.boot.data.cassandra.autoconfigure.DataCassandraRepositoriesAutoConfiguration",
})
@ExtendWith(AccountsSchemaRepositoryTest.PostgresLifecycle.class)
class AccountsSchemaRepositoryTest {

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

    @Autowired private PlayerProfileRepository players;
    @Autowired private ProducerProfileRepository producers;
    @Autowired private ModProfileRepository mods;
    @Autowired private ConnectionFactory connectionFactory;

    private static final Instant NOW = Instant.parse("2026-12-10T12:00:00Z");

    /** Unique per test method so the fixtures of one cannot leak into another. */
    private String userId;

    @BeforeEach
    void freshUser() {
        userId = "user-" + Long.toHexString(System.nanoTime());
    }

    private DatabaseClient db() {
        return DatabaseClient.create(connectionFactory);
    }

    @Test
    void playerProfile_insertsAndReadsBackThroughTheAccountsSchema() {
        PlayerProfile p = new PlayerProfile();
        p.setCasdoorUserId(userId);
        p.setDisplayName("Ada");
        p.setXpLevel(3);
        p.setCreatedAt(NOW);
        p.setUpdatedAt(NOW);
        players.save(p.markNew()).block();

        // Written where Liquibase put the table, not to some other relation.
        Long inSchema = db().sql("SELECT count(*) AS n FROM accounts.players WHERE casdoor_user_id = :id")
                .bind("id", userId).map(r -> r.get("n", Long.class)).one().block();
        assertThat(inSchema).isEqualTo(1L);

        PlayerProfile back = players.findById(userId).block();
        assertThat(back).isNotNull();
        assertThat(back.getDisplayName()).isEqualTo("Ada");
        assertThat(back.getXpLevel()).isEqualTo(3);
    }

    @Test
    void producerProfile_readsARowFromTheAccountsSchema() {
        db().sql("""
                INSERT INTO accounts.producers
                    (casdoor_user_id, display_name, contact_email, jurisdiction, approved_at, updated_at)
                VALUES (:id, 'Bea', 'bea@example.test', 'XX', :t, :t)
                """).bind("id", userId).bind("t", NOW).fetch().rowsUpdated().block();

        ProducerProfile back = producers.findById(userId).block();
        assertThat(back).isNotNull();
        assertThat(back.getContactEmail()).isEqualTo("bea@example.test");
    }

    @Test
    void modProfile_readsByIdAndBySlotFromTheAccountsSchema() {
        db().sql("""
                INSERT INTO accounts.mods
                    (casdoor_user_id, display_name, contact_email, oncall_slot, approved_at, updated_at)
                VALUES (:id, 'Cy', 'cy@example.test', :slot, :t, :t)
                """).bind("id", userId).bind("slot", ModProfile.SLOT_PRIMARY)
                .bind("t", NOW.minus(1, ChronoUnit.DAYS)).fetch().rowsUpdated().block();

        assertThat(mods.findById(userId).block()).isNotNull();
        assertThat(mods.findByOncallSlot(ModProfile.SLOT_PRIMARY)
                .map(ModProfile::getCasdoorUserId).collectList().block())
                .contains(userId);
    }
}
