package games.hugmesh.bff.service;

import games.hugmesh.bff.model.GameSession;
import games.hugmesh.bff.model.SessionInvite;
import games.hugmesh.bff.model.SessionMember;
import games.hugmesh.bff.model.SessionWatcher;
import games.hugmesh.bff.repository.GameSessionRepository;
import games.hugmesh.bff.repository.SessionInviteRepository;
import games.hugmesh.bff.repository.SessionMemberRepository;
import games.hugmesh.bff.repository.SessionWatcherRepository;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.http.HttpStatus;
import org.springframework.web.server.ResponseStatusException;
import reactor.core.publisher.Flux;
import reactor.core.publisher.Mono;
import reactor.test.StepVerifier;

import java.time.Instant;
import java.util.Set;

import static org.assertj.core.api.Assertions.assertThat;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

/** The rules for inviting people to a session, as a player or a read-only watcher. */
class SessionInviteServiceTest {

    private static final String SID = "s1";
    private static final String HOST = "host-id";
    private static final String GUEST = "guest-id";

    private GameSessionRepository sessions;
    private SessionMemberRepository members;
    private SessionInviteRepository invites;
    private SessionWatcherRepository watchers;
    private RelationshipQuery relationships;
    private SessionInviteService svc;

    @BeforeEach
    void setUp() {
        sessions = mock(GameSessionRepository.class);
        members = mock(SessionMemberRepository.class);
        invites = mock(SessionInviteRepository.class);
        watchers = mock(SessionWatcherRepository.class);
        relationships = mock(RelationshipQuery.class);
        svc = new SessionInviteService(sessions, members, invites, watchers, relationships);

        GameSession open = new GameSession();
        open.setId(SID);
        when(sessions.findById(SID)).thenReturn(Mono.just(open));
        when(members.findActive(SID, HOST)).thenReturn(Mono.just(new SessionMember()));
        when(members.findActive(SID, GUEST)).thenReturn(Mono.empty());
        when(watchers.findActive(anyString(), anyString())).thenReturn(Mono.empty());
        when(relationships.blocklistFor(anyString())).thenReturn(Mono.just(Set.of()));
        when(invites.findPending(anyString(), anyString(), anyString())).thenReturn(Mono.empty());
        when(invites.save(any(SessionInvite.class))).thenAnswer(a -> Mono.just(a.getArgument(0)));
        when(watchers.save(any(SessionWatcher.class))).thenAnswer(a -> Mono.just(a.getArgument(0)));
    }

    private static void refused(Mono<?> m, HttpStatus status) {
        StepVerifier.create(m)
                .expectErrorSatisfies(e -> assertThat(((ResponseStatusException) e).getStatusCode().value())
                        .isEqualTo(status.value()))
                .verify();
    }

    @Test
    void a_member_can_invite_a_player_and_a_watcher() {
        StepVerifier.create(svc.invite(SID, HOST, GUEST, "watcher"))
                .assertNext(i -> {
                    assertThat(i.getRole()).isEqualTo("watcher");
                    assertThat(i.getStatus()).isEqualTo("pending");
                    assertThat(i.getInviteeCasdoorId()).isEqualTo(GUEST);
                }).verifyComplete();
        StepVerifier.create(svc.invite(SID, HOST, GUEST, "player"))
                .assertNext(i -> assertThat(i.getRole()).isEqualTo("player")).verifyComplete();
    }

    @Test
    void a_stranger_cannot_invite() {
        when(members.findActive(SID, "stranger")).thenReturn(Mono.empty());
        refused(svc.invite(SID, "stranger", GUEST, "watcher"), HttpStatus.FORBIDDEN);
        verify(invites, never()).save(any());
    }

    @Test
    void a_blocked_person_cannot_be_invited_and_the_refusal_is_vague() {
        when(relationships.blocklistFor(HOST)).thenReturn(Mono.just(Set.of(GUEST)));
        StepVerifier.create(svc.invite(SID, HOST, GUEST, "watcher"))
                .expectErrorSatisfies(e -> {
                    assertThat(((ResponseStatusException) e).getStatusCode().value()).isEqualTo(403);
                    assertThat(e.getMessage()).doesNotContain("block");
                }).verify();
        verify(invites, never()).save(any());
    }

    @Test
    void you_cannot_invite_yourself_and_the_role_must_be_known() {
        refused(svc.invite(SID, HOST, HOST, "watcher"), HttpStatus.BAD_REQUEST);
        refused(svc.invite(SID, HOST, GUEST, "admin"), HttpStatus.BAD_REQUEST);
    }

    @Test
    void a_closed_session_takes_no_invites() {
        GameSession closed = new GameSession();
        closed.setId(SID);
        closed.setClosedAt(Instant.now());
        when(sessions.findById(SID)).thenReturn(Mono.just(closed));
        refused(svc.invite(SID, HOST, GUEST, "watcher"), HttpStatus.GONE);
    }

    @Test
    void someone_already_in_the_session_is_a_conflict() {
        when(members.findActive(SID, GUEST)).thenReturn(Mono.just(new SessionMember()));
        refused(svc.invite(SID, HOST, GUEST, "watcher"), HttpStatus.CONFLICT);
    }

    @Test
    void inviting_twice_returns_the_first_invitation() {
        SessionInvite first = new SessionInvite();
        first.setId(7L);
        when(invites.findPending(SID, GUEST, "watcher")).thenReturn(Mono.just(first));
        StepVerifier.create(svc.invite(SID, HOST, GUEST, "watcher"))
                .assertNext(i -> assertThat(i.getId()).isEqualTo(7L)).verifyComplete();
        verify(invites, never()).save(any());
    }

    private SessionInvite pending(String role) {
        SessionInvite i = new SessionInvite();
        i.setId(5L);
        i.setSessionId(SID);
        i.setInviteeCasdoorId(GUEST);
        i.setInviterCasdoorId(HOST);
        i.setRole(role);
        i.setStatus("pending");
        return i;
    }

    @Test
    void accepting_a_watcher_invite_starts_a_watch_without_a_seat() {
        when(invites.findById(5L)).thenReturn(Mono.just(pending("watcher")));
        StepVerifier.create(svc.respond(5L, GUEST, true))
                .assertNext(i -> assertThat(i.getStatus()).isEqualTo("accepted")).verifyComplete();
        verify(watchers).save(any(SessionWatcher.class));
        verify(members, never()).save(any());
    }

    @Test
    void accepting_a_player_invite_does_not_start_a_watch() {
        when(invites.findById(5L)).thenReturn(Mono.just(pending("player")));
        StepVerifier.create(svc.respond(5L, GUEST, true))
                .assertNext(i -> assertThat(i.getStatus()).isEqualTo("accepted")).verifyComplete();
        verify(watchers, never()).save(any());
    }

    @Test
    void declining_starts_nothing() {
        when(invites.findById(5L)).thenReturn(Mono.just(pending("watcher")));
        StepVerifier.create(svc.respond(5L, GUEST, false))
                .assertNext(i -> assertThat(i.getStatus()).isEqualTo("declined")).verifyComplete();
        verify(watchers, never()).save(any());
    }

    @Test
    void only_the_invitee_can_answer_and_only_once() {
        when(invites.findById(5L)).thenReturn(Mono.just(pending("watcher")));
        refused(svc.respond(5L, "someone-else", true), HttpStatus.NOT_FOUND);
        SessionInvite answered = pending("watcher");
        answered.setStatus("accepted");
        when(invites.findById(5L)).thenReturn(Mono.just(answered));
        refused(svc.respond(5L, GUEST, true), HttpStatus.NOT_FOUND);
    }

    @Test
    void an_invite_to_a_session_that_closed_is_revoked_not_accepted() {
        when(invites.findById(5L)).thenReturn(Mono.just(pending("watcher")));
        GameSession closed = new GameSession();
        closed.setId(SID);
        closed.setClosedAt(Instant.now());
        when(sessions.findById(SID)).thenReturn(Mono.just(closed));
        refused(svc.respond(5L, GUEST, true), HttpStatus.GONE);
        verify(watchers, never()).save(any());
    }

    @Test
    void only_people_in_the_session_can_see_who_is_watching() {
        when(members.findActive(SID, "stranger")).thenReturn(Mono.empty());
        when(watchers.findActiveBySession(SID)).thenReturn(Flux.just(new SessionWatcher()));
        StepVerifier.create(svc.watchersOf(SID, "stranger")).expectError(ResponseStatusException.class).verify();
        StepVerifier.create(svc.watchersOf(SID, HOST)).expectNextCount(1).verifyComplete();
    }
}
