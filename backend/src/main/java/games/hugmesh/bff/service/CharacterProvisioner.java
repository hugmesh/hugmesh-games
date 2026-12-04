package games.hugmesh.bff.service;

import games.hugmesh.bff.model.PlayerCharacter;
import games.hugmesh.bff.repository.PlayerCharacterRepository;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.r2dbc.core.DatabaseClient;
import org.springframework.stereotype.Service;
import reactor.core.publisher.Mono;

/**
 * Gives every signed-in player a character of their own.
 *
 * <p>Nothing else in the BFF ever creates a {@code player_characters} row for a user: the
 * three rows the migrations seed (Hero, Wizard Two, Wizard Three) belong to nobody. A player
 * who signs in through the mesh (or any realm) therefore owns no character, and the home page
 * fell back to character 1. Every such player then joined a session as the same character,
 * and the control gate (one owner per character per session) accepted only one of them.
 *
 * <p>The first {@code GET /api/characters} of a caller with no character calls
 * {@link #ensureFor}, which clones the starter template (the seeded Hero: stats, learned
 * skills and their slots, items, equipment, the opening quest) into a new row owned by the
 * caller. It is one SQL statement, so a crash cannot leave half a kit, and it is idempotent:
 * {@code uq_player_casdoor_id} makes a racing second call insert nothing and read the winner.
 */
@Service
public class CharacterProvisioner {

    static final String CLONE_SQL = """
            WITH c AS (
              INSERT INTO player_characters
                     (name, level, xp, xp_to_next, max_hp, current_hp, max_mp, current_mp,
                      attack, defense, speed, magic_power, current_chapter_id, created_at, casdoor_id)
              SELECT :name, level, xp, xp_to_next, max_hp, max_hp, max_mp, max_mp,
                     attack, defense, speed, magic_power, current_chapter_id, now(), :owner
                FROM player_characters WHERE id = :tpl
              ON CONFLICT DO NOTHING
              RETURNING id),
            sk AS (INSERT INTO character_skills (character_id, skill_id)
                   SELECT c.id, t.skill_id FROM c, character_skills t WHERE t.character_id = :tpl RETURNING 1),
            sl AS (INSERT INTO character_skill_slots (character_id, slot_number, skill_id)
                   SELECT c.id, t.slot_number, t.skill_id FROM c, character_skill_slots t WHERE t.character_id = :tpl RETURNING 1),
            it AS (INSERT INTO character_items (character_id, item_id, quantity)
                   SELECT c.id, t.item_id, t.quantity FROM c, character_items t WHERE t.character_id = :tpl RETURNING 1),
            eq AS (INSERT INTO character_equipment (character_id, slot, item_id)
                   SELECT c.id, t.slot, t.item_id FROM c, character_equipment t WHERE t.character_id = :tpl RETURNING 1),
            qu AS (INSERT INTO character_quests (character_id, quest_id, status, started_at)
                   SELECT c.id, t.quest_id, 'active', now() FROM c, character_quests t WHERE t.character_id = :tpl RETURNING 1)
            SELECT id FROM c
            """;

    private static final int MAX_NAME = 60;

    private final PlayerCharacterRepository characters;
    private final DatabaseClient db;
    private final long templateId;

    public CharacterProvisioner(PlayerCharacterRepository characters,
                                DatabaseClient db,
                                @Value("${app.characters.starter-template-id:1}") long templateId) {
        this.characters = characters;
        this.db = db;
        this.templateId = templateId;
    }

    /** The caller's character, created from the starter template when they have none. */
    public Mono<PlayerCharacter> ensureFor(String casdoorId, String displayName) {
        if (casdoorId == null || casdoorId.isBlank()) return Mono.empty();
        return characters.findByCasdoorId(casdoorId)
                .switchIfEmpty(Mono.defer(() -> create(casdoorId, safeName(displayName))));
    }

    private Mono<PlayerCharacter> create(String casdoorId, String name) {
        return db.sql(CLONE_SQL)
                .bind("name", name).bind("owner", casdoorId).bind("tpl", templateId)
                .map(r -> r.get("id", Long.class))
                .one()
                .flatMap(characters::findById)
                // Template missing (an operator deleted the seed) or a racing call won the insert.
                .switchIfEmpty(Mono.defer(() -> characters.findByCasdoorId(casdoorId)))
                .switchIfEmpty(Mono.defer(() -> bare(casdoorId, name)));
    }

    /** No template to clone: a level-1 character on the column defaults, so the player can still play. */
    private Mono<PlayerCharacter> bare(String casdoorId, String name) {
        return db.sql("INSERT INTO player_characters (name, created_at, casdoor_id) VALUES (:n, now(), :o) ON CONFLICT DO NOTHING")
                .bind("n", name).bind("o", casdoorId).fetch().rowsUpdated()
                .then(Mono.defer(() -> characters.findByCasdoorId(casdoorId)));
    }

    static String safeName(String raw) {
        String n = raw == null ? "" : raw.trim();
        if (n.isEmpty()) return "Wizard";
        return n.length() > MAX_NAME ? n.substring(0, MAX_NAME) : n;
    }
}
