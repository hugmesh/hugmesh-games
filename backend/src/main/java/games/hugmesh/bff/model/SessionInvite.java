package games.hugmesh.bff.model;

import org.springframework.data.annotation.Id;
import org.springframework.data.relational.core.mapping.Column;
import org.springframework.data.relational.core.mapping.Table;

import java.time.Instant;

/**
 * An invitation to a multiplayer session, made by a member to another user.
 * {@code role} is {@code player} or {@code watcher}; {@code status} moves
 * {@code pending} to {@code accepted}, {@code declined} or {@code revoked}.
 */
@Table("session_invites")
public class SessionInvite {

    public static final String ROLE_PLAYER  = "player";
    public static final String ROLE_WATCHER = "watcher";
    public static final String PENDING  = "pending";
    public static final String ACCEPTED = "accepted";
    public static final String DECLINED = "declined";
    public static final String REVOKED  = "revoked";

    @Id
    private Long id;
    @Column("session_id")
    private String sessionId;
    @Column("invitee_casdoor_id")
    private String inviteeCasdoorId;
    @Column("inviter_casdoor_id")
    private String inviterCasdoorId;
    private String role;
    private String status;
    @Column("created_at")
    private Instant createdAt;
    @Column("responded_at")
    private Instant respondedAt;

    public Long    getId() { return id; }
    public String  getSessionId() { return sessionId; }
    public String  getInviteeCasdoorId() { return inviteeCasdoorId; }
    public String  getInviterCasdoorId() { return inviterCasdoorId; }
    public String  getRole() { return role; }
    public String  getStatus() { return status; }
    public Instant getCreatedAt() { return createdAt; }
    public Instant getRespondedAt() { return respondedAt; }

    public void setId(Long id) { this.id = id; }
    public void setSessionId(String s) { this.sessionId = s; }
    public void setInviteeCasdoorId(String s) { this.inviteeCasdoorId = s; }
    public void setInviterCasdoorId(String s) { this.inviterCasdoorId = s; }
    public void setRole(String role) { this.role = role; }
    public void setStatus(String status) { this.status = status; }
    public void setCreatedAt(Instant t) { this.createdAt = t; }
    public void setRespondedAt(Instant t) { this.respondedAt = t; }
}
