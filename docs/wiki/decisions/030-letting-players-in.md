# 030. Letting players in to the games realm

**Status:** Accepted, 2026-12-31. Builds on [029](029-two-realm-games-bff.md).

## Problem

The games realm has its own Casdoor with sign-up switched off. The only way to get an
account was for somebody to make one in Casdoor's own admin pages, which a games mod or
games admin does not have.

## Decision

1. Anyone can **ask to join** at `/registration`: username, name, password, and a message
   for the moderators.
2. The BFF creates the account in the games Casdoor at once, **blocked**. Casdoor holds the
   password; the BFF stores none.
3. Games mods and games admins see the queue on `/mod` and **let in** (unblock) or
   **refuse** (delete the waiting account, which frees the username).

| Who | Ask | See the queue and decide | Ban somebody later |
|---|---|---|---|
| Anyone | yes | no | no |
| Player, publisher | – | no | no |
| Mod: `mod` in the games realm, `games_mod` on the mesh | – | yes | no |
| Games admin | – | yes | yes, as before |

A mod does not need a per-game scope to decide. Joining is about the portal, not one game.

## Rules

- **Off by default.** `APP_JOIN_REQUESTS_ENABLED=true` turns it on. Set it only where
  `casdoor.*` is the games realm. On a BFF that points at the mesh's Casdoor it would
  create mesh accounts.
- **The queue touches only its own accounts:** same Casdoor id, still blocked, tagged
  `games-join-waiting`, no admin. It cannot unblock somebody an admin blocked.
- **One decision per request.** The row is claimed in the database before Casdoor is
  called, and goes back in the queue if Casdoor does not carry it out.
- **Some names are refused** as taken: staff names (`admin`, `mod-…`, `publisher-…`),
  names in the form of a Casdoor id, and any username that already has a publisher or mod
  scope. Liquibase seeds those scopes by name, so the name alone would carry the right.
- **Limits:** the per-address limit of `/api/auth/` also covers asking, and at most 200
  requests wait at once (`APP_JOIN_REQUESTS_MAX_PENDING`).

## What Casdoor 3.80.0 does

`JoinRequestFlowTest` runs these against the real image: a password sign-in to a blocked
account is refused; the app's own credentials may add, change and delete users; and
`update-user?columns=` changes only the named columns. Casdoor did not enforce a password
length for `add-user`, so the BFF does (10 characters).

The mesh shell's games pages (`games-ui`) show the same queue under *People waiting*.

## Not covered

- Signing up with GitHub or another provider. The old button on `/registration` called an
  endpoint that never existed and is gone.
- Telling the person by e-mail that they were let in. No address is asked for.
