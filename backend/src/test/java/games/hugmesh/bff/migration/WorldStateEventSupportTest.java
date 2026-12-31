package games.hugmesh.bff.migration;

import org.junit.jupiter.api.Test;

import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.Set;
import java.util.TreeSet;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import java.util.stream.Stream;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.fail;

/**
 * Every web-native game that relays a host-authoritative {@code world} payload
 * must have a {@code (slug, 'world', 'state')} row in {@code game_event_support}
 * (hugmesh-games#15, step 1). games/_shared/game-frame.js sends that payload as
 * kind {@code world}, type {@code state}; without the row, gate 3 in
 * InputEventController refuses the broadcast once {@code app.input.gate3-enabled}
 * is turned on.
 *
 * <p>Offline: reads the game sources and the changelog files, no database.
 * The game list is derived from {@code games/<slug>/<slug>.js}, so a new
 * relaying game without a row fails here instead of on a live mesh.
 */
class WorldStateEventSupportTest {

    static final String CHANGESET = "db/changelog/065-world-state-event-support.xml";
    static final String MASTER = "db/changelog/db.changelog-master.xml";

    /**
     * A {@code world} broadcast in code, not prose: either a relay result key
     * ({@code world,} / {@code world: ...}, sent by game-frame.js) or a direct
     * {@code sendWorld(} call from a tick loop (bomberman, tron, asteroids-duel,
     * battleship).
     */
    private static final Pattern RELAYS_WORLD = Pattern.compile("^\\s*world\\s*[,:]|\\bsendWorld\\(");

    /** One VALUES tuple of a game_event_support insert. */
    private static final Pattern ROW = Pattern.compile(
            "\\(\\s*'([a-z0-9-]+)'\\s*,\\s*'world'\\s*,\\s*'state'\\s*,\\s*'(?:both|in|out)'\\s*\\)");

    static Path repoRoot() {
        Path start = Path.of(System.getProperty("user.dir")).toAbsolutePath().normalize();
        for (Path dir = start; dir != null; dir = dir.getParent()) {
            if (Files.isDirectory(dir.resolve("games").resolve("_shared"))) {
                return dir;
            }
            if (Files.exists(dir.resolve(".git"))) {
                break; // the repository root: never pick up another checkout's copy
            }
        }
        return fail("games/_shared not found from %s up to the repository root", start);
    }

    /** Slugs whose games/<slug>/<slug>.js returns a {@code world} relay payload. */
    static Set<String> gamesThatRelayWorld() throws IOException {
        Set<String> out = new TreeSet<>();
        try (Stream<Path> dirs = Files.list(repoRoot().resolve("games"))) {
            for (Path dir : dirs.toList()) {
                String slug = dir.getFileName().toString();
                Path js = dir.resolve(slug + ".js");
                if (!Files.isRegularFile(js)) continue;
                for (String line : Files.readAllLines(js, StandardCharsets.UTF_8)) {
                    String code = line.replaceFirst("//.*$", "");
                    if (RELAYS_WORLD.matcher(code).find()) {
                        out.add(slug);
                        break;
                    }
                }
            }
        }
        return out;
    }

    /** Slugs with a world/state row in any changelog file on the classpath. */
    static Set<String> slugsWithWorldStateRow() throws Exception {
        Set<String> out = new TreeSet<>();
        for (String file : masterIncludes()) {
            String xml = resource(file);
            if (!xml.contains("game_event_support")) continue;
            Matcher m = ROW.matcher(xml);
            while (m.find()) out.add(m.group(1));
        }
        return out;
    }

    static List<String> masterIncludes() throws IOException {
        List<String> files = new ArrayList<>();
        Matcher m = Pattern.compile("<include\\s+file=\"([^\"]+)\"").matcher(resource(MASTER));
        while (m.find()) files.add(m.group(1));
        return files;
    }

    static String resource(String name) throws IOException {
        try (InputStream in = WorldStateEventSupportTest.class.getClassLoader().getResourceAsStream(name)) {
            assertThat(in).as(name + " on the classpath").isNotNull();
            return new String(in.readAllBytes(), StandardCharsets.UTF_8);
        }
    }

    @Test
    void theScanFindsTheKnownRelayGames() throws IOException {
        // A scan that matches nothing would pass the coverage test below on zero games.
        assertThat(gamesThatRelayWorld()).contains(
                "chess", "connect-four", "dots-and-boxes", "go", "gomoku", "reversi",
                "bomberman", "battleship", "tron", "asteroids-duel");
        // Single-player puzzles relay nothing and need no row.
        assertThat(gamesThatRelayWorld()).doesNotContain("sudoku", "tetris", "minesweeper", "match-three");
    }

    @Test
    void everyGameThatRelaysWorldHasAWorldStateRow() throws Exception {
        Set<String> missing = new TreeSet<>(gamesThatRelayWorld());
        missing.removeAll(slugsWithWorldStateRow());
        assertThat(missing)
                .as("games that broadcast world/state with no game_event_support row; "
                        + "gate 3 would refuse their board broadcast")
                .isEmpty();
    }

    @Test
    void the065ChangesetSeedsTheFiveBoardGames() throws Exception {
        String xml = resource(CHANGESET);
        Set<String> seeded = new TreeSet<>();
        Matcher m = ROW.matcher(xml);
        while (m.find()) seeded.add(m.group(1));
        assertThat(seeded).containsExactlyInAnyOrder(
                "connect-four", "dots-and-boxes", "go", "gomoku", "reversi");
        assertThat(xml).contains("ON CONFLICT (game_slug, event_kind, event_type) DO NOTHING");
        assertThat(xml).contains("<tableExists tableName=\"game_event_support\"/>");
    }

    @Test
    void theMasterChangelogIncludes065OnceAfter064() throws Exception {
        List<String> files = masterIncludes();
        assertThat(files).containsOnlyOnce(CHANGESET);
        assertThat(files.indexOf(CHANGESET))
                .isGreaterThan(files.indexOf("db/changelog/064-session-invites-and-watchers.xml"));
    }

    @Test
    void the067ChangesetCoversTheFourDeviceKindsForEveryGame() throws Exception {
        String changeset = "db/changelog/067-input-device-event-support.xml";
        assertThat(masterIncludes()).containsOnlyOnce(changeset);
        assertThat(masterIncludes().indexOf(changeset)).isGreaterThan(masterIncludes().indexOf(CHANGESET));
        String sql = resource(changeset).replaceAll("(?s)<!--.*?-->", "").replaceAll("\\s+", " ");
        assertThat(sql)
                .contains("FROM games g CROSS JOIN input_event_types t")
                .contains("t.kind IN ('gamepad', 'keyboard', 'mouse', 'touch')")
                .contains("ON CONFLICT (game_slug, event_kind, event_type) DO NOTHING");
    }
}
