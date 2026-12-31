package games.hugmesh.bff.migration;

import org.junit.jupiter.api.Test;

import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

import static org.assertj.core.api.Assertions.assertThat;

/**
 * A seed that inserts a games row with an explicit id does not move games_id_seq, so
 * the next upload draws an id that is taken. The last such seed must be followed by a
 * changelog that sets the sequence.
 */
class GamesIdSequenceChangesetXmlTest {

    private static final Pattern INCLUDE = Pattern.compile("<include file=\"([^\"]+)\"");
    private static final Pattern EXPLICIT_ID =
            Pattern.compile("INSERT\\s+INTO\\s+games\\s*\\(\\s*id\\b", Pattern.CASE_INSENSITIVE);
    private static final Pattern SETVAL =
            Pattern.compile("setval\\(\\s*(?:pg_get_serial_sequence\\('games'|'games_id_seq')", Pattern.CASE_INSENSITIVE);

    @Test
    void theSequenceIsSetAfterTheLastSeedWithAnExplicitGameId() throws IOException {
        List<String> files = new ArrayList<>();
        Matcher m = INCLUDE.matcher(read("db/changelog/db.changelog-master.xml"));
        while (m.find()) files.add(m.group(1));

        int lastSeed = -1;
        int lastSetval = -1;
        for (int i = 0; i < files.size(); i++) {
            String sql = read(files.get(i)).replaceAll("(?s)<!--.*?-->", "");
            if (EXPLICIT_ID.matcher(sql).find()) lastSeed = i;
            if (SETVAL.matcher(sql).find()) lastSetval = i;
        }

        assertThat(lastSeed).as("the scan finds the known seeds").isPositive();
        assertThat(lastSetval)
                .as("%s inserts a games row with an explicit id; add a setval changelog after it",
                        files.get(lastSeed))
                .isGreaterThan(lastSeed);
    }

    private static String read(String path) throws IOException {
        try (InputStream in = GamesIdSequenceChangesetXmlTest.class.getClassLoader().getResourceAsStream(path)) {
            assertThat(in).as(path).isNotNull();
            return new String(in.readAllBytes(), StandardCharsets.UTF_8);
        }
    }
}
