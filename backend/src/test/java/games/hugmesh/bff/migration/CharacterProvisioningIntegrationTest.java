package games.hugmesh.bff.migration;

import games.hugmesh.bff.model.PlayerCharacter;
import games.hugmesh.bff.repository.PlayerCharacterRepository;
import games.hugmesh.bff.service.CharacterProvisioner;
import games.hugmesh.bff.service.GameSessionService;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.ExtendWith;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.r2dbc.core.DatabaseClient;
import org.springframework.test.context.DynamicPropertyRegistry;
import org.springframework.test.context.DynamicPropertySource;
import org.springframework.web.server.ResponseStatusException;
import org.testcontainers.containers.PostgreSQLContainer;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

/**
 * A signed-in player with no character gets their own (cloned from the seeded starter), and two
 * players cannot take the same character in one session. Real Postgres, full Liquibase changelog.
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
@ExtendWith(CharacterProvisioningIntegrationTest.PostgresLifecycle.class)
class CharacterProvisioningIntegrationTest {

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

    @Autowired private CharacterProvisioner provisioner;
    @Autowired private PlayerCharacterRepository characters;
    @Autowired private GameSessionService sessionService;
    @Autowired private DatabaseClient db;

    private static String uid() { return "u-" + Long.toHexString(System.nanoTime()); }

    private long count(String table, long characterId) {
        return db.sql("SELECT count(*) AS n FROM " + table + " WHERE character_id = :c")
                .bind("c", characterId).map(r -> r.get("n", Long.class)).one().block();
    }

    @Test
    void a_new_player_gets_a_character_of_their_own_with_the_starter_kit() {
        String me = uid();
        PlayerCharacter c = provisioner.ensureFor(me, "Ada").block();

        assertThat(c).isNotNull();
        assertThat(c.getCasdoorId()).isEqualTo(me);
        assertThat(c.getName()).isEqualTo("Ada");
        assertThat(c.getId()).as("not one of the shared seed characters").isGreaterThan(3L);
        assertThat(c.getCurrentHp()).isEqualTo(c.getMaxHp());
        long hero = characters.findAll().filter(x -> x.getId() == 1L).blockFirst().getId();
        assertThat(count("character_skills", c.getId())).isEqualTo(count("character_skills", hero)).isPositive();
        assertThat(count("character_skill_slots", c.getId())).isEqualTo(count("character_skill_slots", hero));
        assertThat(count("character_items", c.getId())).isEqualTo(count("character_items", hero));
        assertThat(count("character_equipment", c.getId())).isEqualTo(count("character_equipment", hero));
        assertThat(count("character_quests", c.getId())).isEqualTo(count("character_quests", hero));
    }

    @Test
    void asking_again_returns_the_same_character_and_two_players_get_different_ones() {
        String a = uid(), b = uid();
        PlayerCharacter a1 = provisioner.ensureFor(a, "A").block();
        PlayerCharacter a2 = provisioner.ensureFor(a, "A renamed").block();
        PlayerCharacter b1 = provisioner.ensureFor(b, "B").block();
        assertThat(a2.getId()).isEqualTo(a1.getId());
        assertThat(b1.getId()).isNotEqualTo(a1.getId());
    }

    @Test
    void a_blank_name_falls_back_and_a_long_name_is_cut() {
        assertThat(provisioner.ensureFor(uid(), "  ").block().getName()).isEqualTo("Wizard");
        assertThat(provisioner.ensureFor(uid(), "x".repeat(300)).block().getName()).hasSize(60);
    }

    @Test
    void two_players_cannot_take_the_same_character_in_one_session() {
        String host = uid(), guest = uid();
        PlayerCharacter hc = provisioner.ensureFor(host, "Host").block();
        PlayerCharacter gc = provisioner.ensureFor(guest, "Guest").block();
        var s = sessionService.create(host, "chess", "t-" + host, 3, "public", hc.getId(), 0).block();

        assertThatThrownBy(() -> sessionService.join(s.id(), guest, hc.getId(), 1).block())
                .isInstanceOfSatisfying(ResponseStatusException.class,
                        e -> assertThat(e.getStatusCode().value()).isEqualTo(409));
        assertThat(sessionService.join(s.id(), guest, gc.getId(), 1).block()).isNotNull();
        // the same player re-joining with their own character is still fine (idempotent)
        assertThat(sessionService.join(s.id(), guest, gc.getId(), 1).block()).isNotNull();
    }
}
