package games.hugmesh.bff.model;

import org.springframework.data.annotation.Id;
import org.springframework.data.relational.core.mapping.Column;
import org.springframework.data.relational.core.mapping.Table;

import java.time.Instant;

/** One person asking for an account in the games' own Casdoor (table {@code join_requests}, decision 030). */
@Table("join_requests")
public record JoinRequest(
        @Id Long id,
        String username,
        @Column("display_name") String displayName,
        String message,
        @Column("casdoor_id") String casdoorId,
        String status,
        @Column("requested_at") Instant requestedAt,
        @Column("decided_by_casdoor_id") String decidedByCasdoorId,
        @Column("decided_by_name") String decidedByName,
        @Column("decided_at") Instant decidedAt) {

    public static final String PENDING = "PENDING";
    public static final String APPROVED = "APPROVED";
    public static final String REFUSED = "REFUSED";

    public static JoinRequest pending(String username, String displayName, String message, String casdoorId) {
        return new JoinRequest(null, username, displayName, message, casdoorId, PENDING, Instant.now(),
                null, null, null);
    }
}
