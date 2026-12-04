package games.hugmesh.bff.model;

import org.springframework.data.annotation.Id;
import org.springframework.data.relational.core.mapping.Column;
import org.springframework.data.relational.core.mapping.Table;

import java.time.Instant;

/**
 * A user watching a session. Not a {@link SessionMember}: it holds no slot, does not
 * count against {@code maxPlayers}, and {@code GameSessionService.authorizeControl}
 * (which reads session_members) refuses it, so a watcher can read but never act.
 */
@Table("session_watchers")
public class SessionWatcher {

    @Id
    private Long id;
    @Column("session_id")
    private String sessionId;
    @Column("casdoor_id")
    private String casdoorId;
    @Column("invited_by_casdoor_id")
    private String invitedByCasdoorId;
    @Column("joined_at")
    private Instant joinedAt;
    @Column("left_at")
    private Instant leftAt;

    public Long    getId() { return id; }
    public String  getSessionId() { return sessionId; }
    public String  getCasdoorId() { return casdoorId; }
    public String  getInvitedByCasdoorId() { return invitedByCasdoorId; }
    public Instant getJoinedAt() { return joinedAt; }
    public Instant getLeftAt() { return leftAt; }

    public void setId(Long id) { this.id = id; }
    public void setSessionId(String s) { this.sessionId = s; }
    public void setCasdoorId(String s) { this.casdoorId = s; }
    public void setInvitedByCasdoorId(String s) { this.invitedByCasdoorId = s; }
    public void setJoinedAt(Instant t) { this.joinedAt = t; }
    public void setLeftAt(Instant t) { this.leftAt = t; }
}
