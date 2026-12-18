import { Injectable, inject } from '@angular/core';
import { HttpClient } from '@angular/common/http';
import { Observable } from 'rxjs';

/** DTO mirror of GameSessionDto.MemberDto on the BFF. */
export interface SessionMember {
  casdoorId: string;
  characterId: number | null;
  slotIndex: number | null;
  creator: boolean;
  joinedAt: string;
}

/** Session visibility tier. {@code public} sessions are listed for any
 *  player; {@code friends} are listed only for the creator's friends;
 *  {@code private} are invite-only (the creator shares the id manually). */
export type SessionVisibility = 'public' | 'friends' | 'private';

/** DTO mirror of GameSessionDto on the BFF. */
export interface GameSession {
  id: string;
  name: string;
  gameSlug: string;
  creatorCasdoorId: string;
  maxPlayers: number;
  activePlayers: number;
  visibility: SessionVisibility;
  createdAt: string;
  closedAt: string | null;
  members: SessionMember[];
}

export interface CreateSessionRequest {
  gameSlug: string;
  name: string;
  maxPlayers?: number;
  visibility?: SessionVisibility;
  characterId?: number;
  slotIndex?: number;
}

/** A person a user search found. */
export interface UserHit { name: string; id: string; }

export type InviteRole = 'player' | 'watcher';

/** DTO mirror of SessionInviteController.InviteDto. */
export interface SessionInvite {
  id: number;
  sessionId: string;
  /** The game the session is for; empty if it cannot be resolved. */
  gameSlug: string;
  role: InviteRole;
  status: 'pending' | 'accepted' | 'declined' | 'revoked';
  inviter: string;
  invitee: string;
}

/** DTO mirror of SessionInviteController.WatcherDto. */
export interface SessionWatcher { id: string; name: string; }

export interface JoinSessionRequest {
  characterId?: number;
  slotIndex?: number;
}

/**
 * Wraps `/api/sessions/*` (the multiplayer surface added by the
 * MultiplayerSessionController). Distinct from the legacy
 * `SessionService` which still owns `/api/sessions/connect` for the
 * single-player path.
 *
 * The home-page session picker uses {@link listOpen} + {@link create} +
 * {@link join} to let players pick a session before launching the
 * game; the resulting session id threads through the launch + iframe
 * URL so the BFF's per-session SSE sinks scope the gameplay correctly.
 */
@Injectable({ providedIn: 'root' })
export class MultiplayerSessionService {
  private http = inject(HttpClient);

  listOpen(gameSlug?: string): Observable<GameSession[]> {
    const q = gameSlug ? `?gameSlug=${encodeURIComponent(gameSlug)}` : '';
    return this.http.get<GameSession[]>(`/api/sessions${q}`);
  }

  get(sessionId: string): Observable<GameSession> {
    return this.http.get<GameSession>(`/api/sessions/${sessionId}`);
  }

  create(req: CreateSessionRequest): Observable<GameSession> {
    return this.http.post<GameSession>('/api/sessions', req);
  }

  join(sessionId: string, req: JoinSessionRequest = {}): Observable<GameSession> {
    return this.http.post<GameSession>(`/api/sessions/${sessionId}/join`, req);
  }

  leave(sessionId: string): Observable<void> {
    return this.http.delete<void>(`/api/sessions/${sessionId}/me`);
  }

  close(sessionId: string): Observable<void> {
    return this.http.delete<void>(`/api/sessions/${sessionId}`);
  }

  /** People whose username starts with {@code q} (two letters or more); the caller and anyone blocked are left out. */
  searchUsers(q: string): Observable<UserHit[]> {
    return this.http.get<UserHit[]>(`/api/users/search?q=${encodeURIComponent(q)}`);
  }

  /** Invite someone to a session as a player or a read-only watcher. */
  invite(sessionId: string, user: string, role: InviteRole): Observable<SessionInvite> {
    return this.http.post<SessionInvite>(`/api/sessions/${sessionId}/invites`, { user, role });
  }

  /** Invitations waiting for the caller. */
  myInvites(): Observable<SessionInvite[]> {
    return this.http.get<SessionInvite[]>('/api/sessions/invites');
  }

  /** Accept or decline an invitation. Accepting a watcher invitation starts the watch. */
  answerInvite(inviteId: number, accept: boolean): Observable<SessionInvite> {
    return this.http.post<SessionInvite>(`/api/sessions/invites/${inviteId}/answer`, { accept });
  }

  /** Who is watching a session. */
  watchers(sessionId: string): Observable<SessionWatcher[]> {
    return this.http.get<SessionWatcher[]>(`/api/sessions/${sessionId}/watchers`);
  }

  stopWatching(sessionId: string): Observable<unknown> {
    return this.http.delete(`/api/sessions/${sessionId}/watch`);
  }
}
