import { HttpClient } from '@angular/common/http';
import { Injectable, inject } from '@angular/core';
import { Observable } from 'rxjs';
import { MeshUser, Relationship } from './friends.model';

/**
 * The Friends panel's calls: the games BFF's friend graph (/games/api/relationships/**) and the member
 * directory (/bff/user/directory/**, served by user-bff through the same gateway door). Credentials ride on
 * every call; the directory scopes itself to the caller's domain (every domain for a superadmin) and never
 * takes a domain from here.
 */
@Injectable({ providedIn: 'root' })
export class FriendsApiService {
  static readonly RELATIONSHIPS = '/games/api/relationships';
  static readonly DIRECTORY = '/bff/user/directory';

  private readonly http = inject(HttpClient);

  friends(): Observable<Relationship[]> {
    return this.http.get<Relationship[]>(`${FriendsApiService.RELATIONSHIPS}/friends`, { withCredentials: true });
  }

  incoming(): Observable<Relationship[]> {
    return this.http.get<Relationship[]>(`${FriendsApiService.RELATIONSHIPS}/friends/incoming`, { withCredentials: true });
  }

  outgoing(): Observable<Relationship[]> {
    return this.http.get<Relationship[]>(`${FriendsApiService.RELATIONSHIPS}/friends/outgoing`, { withCredentials: true });
  }

  /** Send a request; the BFF accepts at once when the other person already asked you. */
  request(other: string): Observable<Relationship> {
    return this.http.post<Relationship>(`${FriendsApiService.RELATIONSHIPS}/friends/request`, { other }, { withCredentials: true });
  }

  accept(other: string): Observable<Relationship> {
    return this.http.post<Relationship>(`${FriendsApiService.RELATIONSHIPS}/friends/accept`, { other }, { withCredentials: true });
  }

  /** Decline a request, withdraw one you sent, or remove a friend. */
  remove(other: string): Observable<unknown> {
    return this.http.post<unknown>(`${FriendsApiService.RELATIONSHIPS}/friends/remove`, { other }, { withCredentials: true });
  }

  /** Find people by name as someone types (two characters or more; the server enforces that and the cap). */
  search(q: string, limit = 8): Observable<MeshUser[]> {
    return this.http.get<MeshUser[]>(`${FriendsApiService.DIRECTORY}/search`, {
      params: { q, limit: String(limit) },
      withCredentials: true,
    });
  }

  /** Label people you already have by exact name (at most 50 distinct names). */
  lookup(names: readonly string[]): Observable<MeshUser[]> {
    return this.http.get<MeshUser[]>(`${FriendsApiService.DIRECTORY}/lookup`, {
      params: { names: [...names] },
      withCredentials: true,
    });
  }
}
