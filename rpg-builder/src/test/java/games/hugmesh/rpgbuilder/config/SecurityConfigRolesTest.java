package games.hugmesh.rpgbuilder.config;

import static org.junit.jupiter.api.Assertions.assertEquals;

import java.util.List;
import org.junit.jupiter.api.Test;

class SecurityConfigRolesTest {

    @Test
    void platformPrefixedRolesBecomeTheBareNamesTheControllersCheck() {
        assertEquals(List.of("ROLE_ADMIN"), SecurityConfig.authoritiesFor("ROLE_ADMIN"));
        assertEquals(List.of("ROLE_PUBLISHER"), SecurityConfig.authoritiesFor("publisher"));
    }

    @Test
    void gamesNamespacedRolesAlsoGrantTheBareCapability() {
        assertEquals(List.of("ROLE_GAMES_PUBLISHER", "ROLE_PUBLISHER"), SecurityConfig.authoritiesFor("ROLE_GAMES_PUBLISHER"));
        assertEquals(List.of("ROLE_GAMES_ADMIN", "ROLE_ADMIN"), SecurityConfig.authoritiesFor("GAMES_ADMIN"));
    }

    @Test
    void anEmptyNameGrantsNothing() {
        assertEquals(List.of(), SecurityConfig.authoritiesFor(" "));
        assertEquals(List.of(), SecurityConfig.authoritiesFor(null));
    }
}
