import { HttpClient, HttpParams } from '@angular/common/http';
import { Injectable, inject } from '@angular/core';
import { Observable } from 'rxjs';

/** One seat of a live session (GameSessionDto.MemberDto). */
export interface LiveMember {
  casdoorId: string;
  characterId: number | null;
  slotIndex: number | null;
  creator: boolean;
  joinedAt?: string | null;
}

/** A multiplayer session (GameSessionDto). Named LiveSession: `GameSession` is the admin oversight row. */
export interface LiveSession {
  id: string;
  name: string;
  gameSlug: string;
  creatorCasdoorId: string;
  maxPlayers: number;
  activePlayers: number;
  visibility: 'public' | 'friends' | 'private' | string;
  closedAt?: string | null;
  pausedAt?: string | null;
  members: LiveMember[];
}

/** The caller's own character (GET /api/characters, created on first call). */
export interface MyCharacter {
  id: number;
  name: string;
}

export type InviteRole = 'player' | 'watcher';

/** A session invite (SessionInviteController.InviteDto). */
export interface SessionInvite {
  id: number;
  sessionId: string;
  gameSlug: string | null;
  role: InviteRole;
  status: string;
  inviter: string;
  invitee: string;
}

/** A person who is watching a session (no seat). */
export interface SessionWatcher {
  id: string;
  name: string;
}

export interface CreateSessionBody {
  gameSlug: string;
  name: string;
  maxPlayers: number;
  visibility: string;
  characterId: number | null;
  slotIndex: number;
}

/**
 * The multiplayer-session calls of this remote. Same base as GamesApiService: every path is
 * `/games/api/...` (the fe-gateway turns the bff_session cookie into the bearer and strips `/games`).
 * Seats are chosen here, not by the server: a bundle with no `slot_index` believes it is the host.
 */
@Injectable({ providedIn: 'root' })
export class SessionsApiService {
  static readonly BASE = '/games/api';
  private readonly http = inject(HttpClient);

  private url(path: string): string {
    return `${SessionsApiService.BASE}${path}`;
  }

  myCharacters(): Observable<MyCharacter[]> {
    return this.http.get<MyCharacter[]>(this.url('/characters'), { withCredentials: true });
  }

  listOpen(gameSlug: string): Observable<LiveSession[]> {
    const params = new HttpParams().set('gameSlug', gameSlug);
    return this.http.get<LiveSession[]>(this.url('/sessions'), { params, withCredentials: true });
  }

  get(id: string): Observable<LiveSession> {
    return this.http.get<LiveSession>(this.url(`/sessions/${encodeURIComponent(id)}`), { withCredentials: true });
  }

  create(body: CreateSessionBody): Observable<LiveSession> {
    return this.http.post<LiveSession>(this.url('/sessions'), body, { withCredentials: true });
  }

  join(id: string, characterId: number | null, slotIndex: number): Observable<LiveSession> {
    return this.http.post<LiveSession>(
      this.url(`/sessions/${encodeURIComponent(id)}/join`),
      { characterId, slotIndex },
      { withCredentials: true },
    );
  }

  /** Leave a session you hold a seat in. */
  leave(id: string): Observable<void> {
    return this.http.delete<void>(this.url(`/sessions/${encodeURIComponent(id)}/me`), { withCredentials: true });
  }

  /** Close a session you created. */
  close(id: string): Observable<void> {
    return this.http.delete<void>(this.url(`/sessions/${encodeURIComponent(id)}`), { withCredentials: true });
  }

  invite(id: string, user: string, role: InviteRole): Observable<SessionInvite> {
    return this.http.post<SessionInvite>(
      this.url(`/sessions/${encodeURIComponent(id)}/invites`),
      { user, role },
      { withCredentials: true },
    );
  }

  myInvites(): Observable<SessionInvite[]> {
    return this.http.get<SessionInvite[]>(this.url('/sessions/invites'), { withCredentials: true });
  }

  answer(inviteId: number, accept: boolean): Observable<SessionInvite> {
    return this.http.post<SessionInvite>(
      this.url(`/sessions/invites/${inviteId}/answer`),
      { accept },
      { withCredentials: true },
    );
  }

  watchers(id: string): Observable<SessionWatcher[]> {
    return this.http.get<SessionWatcher[]>(this.url(`/sessions/${encodeURIComponent(id)}/watchers`), {
      withCredentials: true,
    });
  }

  stopWatching(id: string): Observable<void> {
    return this.http.delete<void>(this.url(`/sessions/${encodeURIComponent(id)}/watch`), { withCredentials: true });
  }
}

/** The lowest seat number (1..max-1; 0 is the creator's) nobody holds, or null when the table is full. */
export function freeSlot(session: Pick<LiveSession, 'maxPlayers' | 'members'>): number | null {
  const taken = new Set(session.members.map((m) => m.slotIndex).filter((n): n is number => n !== null));
  for (let i = 1; i < session.maxPlayers; i++) {
    if (!taken.has(i)) return i;
  }
  return null;
}
