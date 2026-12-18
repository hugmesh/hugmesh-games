/**
 * The Friends panel's data shapes and the two pure helpers that divide people by role.
 *
 * A person's ROLE GROUP is the coarse public tier the member directory returns (superadmin, admin, moderator
 * or member), never their raw role list. The panel shows people under those headings in that order.
 */

export type RoleGroup = 'superadmin' | 'admin' | 'moderator' | 'member';

export interface RoleGroupInfo {
  key: RoleGroup;
  label: string;
}

/** Display order, most senior first. */
export const ROLE_GROUPS: readonly RoleGroupInfo[] = [
  { key: 'superadmin', label: 'Superadmins' },
  { key: 'admin', label: 'Admins' },
  { key: 'moderator', label: 'Moderators' },
  { key: 'member', label: 'Members' },
];

/** games BFF UserRelationshipDto (GET /games/api/relationships/friends, /incoming, /outgoing). */
export interface Relationship {
  id: number;
  userCasdoorId: string;
  userName: string;
  otherCasdoorId: string;
  otherName: string;
  relationship: string;
}

/** One row of the member directory (GET /bff/user/directory/search and /lookup). */
export interface MeshUser {
  username: string;
  matrixLocalpart: string | null;
  domain: string | null;
  roleGroup: RoleGroup;
  /** The Casdoor subject id access rules key on; present ONLY when the caller manages grants. */
  subject?: string | null;
  /** provider:handle (wiki, tube, owncast grants); present ONLY when the caller manages grants. */
  identity?: string | null;
}

export interface Person {
  /** The bare username every write call takes. */
  name: string;
  /** What to show (the name, plus the realm label for someone from another realm). */
  display: string;
  group: RoleGroup;
}

export interface PeopleGroup {
  key: RoleGroup;
  label: string;
  people: Person[];
}

/** The games BFF labels a person from another realm as "name (realm)"; every write call wants the bare name. */
export function bareName(display: string): string {
  return display.replace(/\s+\([^)]*\)\s*$/, '').trim();
}

export function asRoleGroup(value: unknown): RoleGroup {
  return value === 'superadmin' || value === 'admin' || value === 'moderator' ? value : 'member';
}

/** Build a Person from a display name and what the directory knows (unknown people are plain members). */
export function toPerson(display: string, directory: ReadonlyMap<string, MeshUser>): Person {
  const name = bareName(display);
  return { name, display, group: asRoleGroup(directory.get(name)?.roleGroup) };
}

/** Divide people under role headings, most senior first, A to Z inside a heading; empty headings are left out. */
export function groupPeople(people: readonly Person[]): PeopleGroup[] {
  return ROLE_GROUPS.map((g) => ({
    key: g.key,
    label: g.label,
    people: people
      .filter((p) => p.group === g.key)
      .sort((a, b) => a.display.localeCompare(b.display, undefined, { sensitivity: 'base' })),
  })).filter((g) => g.people.length > 0);
}

/** Order for a result list: senior roles first, then A to Z. */
export function byRoleThenName(a: MeshUser, b: MeshUser): number {
  const rank = (u: MeshUser) => ROLE_GROUPS.findIndex((g) => g.key === asRoleGroup(u.roleGroup));
  return rank(a) - rank(b) || a.username.localeCompare(b.username, undefined, { sensitivity: 'base' });
}
