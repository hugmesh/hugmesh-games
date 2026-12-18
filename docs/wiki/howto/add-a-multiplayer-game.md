# How to add a multiplayer game

Multiplayer is a property of the **session**, not of a title. The BFF knows sessions, members, slots and a per-session event stream; a game only has to read its slot out of the URL and speak the relay. So the same lobby, invites and watchers work for every game.

There are two families. Pick by what your game is made of:

| | Web-native (wasm engine in a static frame) | Godot (WASM export + Rust bridge) |
|---|---|---|
| Reference | **Chess** (`games/chess/`, federation kind `wasm-game`) | **Three Wizards In A Trenchcoat** (`games/three-wizards-in-a-trenchcoat/`, kind `remote-game`) |
| Authority | Host browser (slot 0) runs the engine; the BFF only relays | Per-session SSE sinks; Rust `HostBridge` per slot |
| Frame glue | `games/_shared/{wasm-host,sse-host-client,game-frame}.js` | `scripts/game_bridge.gd` + the `hugmesh_bridge` extension |
| You write | one `GAME` object and four files | scenes, `game_bridge.gd`, a lobby that spawns one avatar per slot |

## What every multiplayer game receives

The host shell launches the game's frame with these query parameters (all optional; absent means single-player):

| Param | Meaning |
|---|---|
| `session_id` | the session. Its presence flips the BFF to per-session routing |
| `slot_index` | `0..maxPlayers-1`. **Slot 0 is the creator and the host** (`GameSessionService.CREATOR_SLOT`); a guest asking for slot 0 gets a 409 |
| `character_id` | the character this slot drives |
| `chapter_id`, `launch_uid` | the chapter and the launch |
| `watch=1` | an invited **watcher**: read-only, see below |

Every control or input the game sends carries `X-Session-Id`; the host shell attaches the JWT. The BFF refuses a control from anyone who is not an active member of the session (`authorizeControl`), so a spectator can never move a piece.

## Web-native: the chess recipe

1. Build the engine as a freestanding `wasm32` module against the Rust shim (`extensions/hugmesh-fps-core-wasm`). `games/_shared/README.md` has the marshalling contract.
2. Write `games/<slug>/<slug>.js` exporting a `GAME` with `init`, `render`, `onLocalInput` and `onRemoteEvent`. `onLocalInput` applies the move to the local engine and returns `{ state, input|control|world }`: the frame renders it, then relays it. `onRemoteEvent` re-applies a relayed event.
3. Serve it as `/_remotes/wasm-fragment/<slug>/index.html` with a `federation_modules` row of `kind='wasm-game'` (see migration 051/053). The host then launches it with no frontend change.
4. Copy `games/_shared/*.js` into the bundle's `_shared/` (`games/_shared/test/bundle-sync.test.mjs` fails if a copy drifts).

The frame handles everything else: session client, host/guest roles, pause and close from `session-control`, teardown on unload.

## Godot: the Three Wizards recipe

1. `scripts/game_bridge.gd` reads `?session_id`, `?slot_index`, `?character_id` from the iframe URL and calls `HostBridge.set_session_id(...)` and `register_player_slot(slot, characterId, true)`.
2. A lobby script spawns one avatar (`CharacterBody3D`) per registered slot, so two real players in one session each drive their own wizard.
3. `HostBridge` fans typed events (`movement`, `world`, `stats`, `scene`, `session-control`) into the scene's signals; the Angular wrapper opens the SSE stream and relays it into the iframe with `postMessage`.
4. Handle `SESSION_PAUSED`, `SESSION_RESUMED` and `SESSION_CLOSED` from `session_control_received`. A closed session must tear the scene down.
5. Register the game with a `remote-game` row pointing at its federated wrapper (`frontend/projects/games-<slug>/`).

## Make it a real multiplayer title

- **Slots and size.** The session is created with `maxPlayers`; the creator holds slot 0. Slot-based games set it to the slot count (Three Wizards: 3).
- **Visibility.** `public`, `friends` or `private` (see [create or join a session](create-or-join-session.md)).
- **Invites.** Nothing to do: the lobby's *Invite people* panel works for every game.
- **Watchers.** A watcher opens your frame with `watch=1` and no slot. In a web-native game the shared frame already honours it (`params.watching`: it renders the host's relayed events, and `handleLocalInput` is a no-op). A Godot game has no read-only frame yet; until it does, a watcher of that game is told a live view is not available.

## On the mesh: the shell plays it for you

Members on a mesh reach games through the games shell (`games-ui`), not the standalone app. The shell does the lobby for a web-native game, so a new game needs no UI work of its own:

- Add the game's slug to `MULTIPLAYER_SLUGS` in `games-ui/src/app/games.constants.ts`. That is the only switch: the play page then offers **Play with other members** (start a table, join an open one, answer an invitation, or play alone), and shows the invite and watcher panel while a table is running. A slug that is not listed plays alone.
- The shell starts your frame with `?session_id=`, `slot_index=` and `character_id=` (a watcher gets `session_id=` and `watch=1` only). `games/_shared/game-frame.js` reads them; a game built on it needs nothing more.
- The frame never opens the network itself when embedded. `games-ui/src/app/shell-bridge.service.ts` answers its `SD_SSE_SUBSCRIBE` (event stream) and `SD_API_REQUEST` (relay writes, only `POST /api/controls/{id}`, `/api/input/{id}` and `/api/view`), and only for the frame on the page.
- Every member gets a character on first sign-in to games (`GET /api/characters` creates it from the starter template). Two players cannot hold the same character in one session; a join that tries is refused with 409.

## Test it

- Unit: `games/_shared/test/<slug>-wasm.test.mjs` for the engine, `game-frame-watch.test.mjs` for the watcher mode.
- Two real accounts in one session: `e2e/tests/multiplayer-same-session.spec.ts` (`make e2e`). It is the acceptance test for the relay: player 2's iframe must receive player 1's movement over the per-session stream.

## Godot games (Three Wizards is the working example)

A Godot export opens as a **top-level page** under `/_remotes/wasm-fragment/<dir>/index.html` (cross-origin isolation), not in the games-ui iframe, so:

- **Catalogue and bundle.** List the slug in `NEW_TAB_SLUGS` and `MULTIPLAYER_SLUGS` (`games-ui/src/app/games.constants.ts`). If the bundle directory differs from the slug, map it in `BUNDLE_DIR` (`three-wizards` is served from `cave/`). games-ui opens the tab with `launch_uid`, `session_id`, `slot_index`, `character_id`, or `watch=1` for a watcher.
- **Host protocol.** The page has no parent to answer `SD_SSE_SUBSCRIBE` / `SD_API_REQUEST`, so `scripts/godot-top-level-host.js` (inlined by `scripts/patch-godot-html.py`) answers them itself: it relays `/games/api/game/stream?sessionId=` as `SD_SSE_EVENT` and serves an allow-list of API calls (control/input/view writes, `GET /api/sessions/<id>`).
- **Writes.** `game_bridge.gd` `send_control` posts to `/games/api/controls/<character_id>` with `X-Session-Id`; the BFF fans the movement out to the table. A watcher (`watch=1`) sends nothing and its own Player is hidden.
- **Seats.** Session movement events carry the sender's `slot`, so each client draws remote members from it; a client ignores events for its own `characterId`.
- **Bridge extension.** Connect the Rust signals with `ConnectFlags::DEFERRED`: `HostBridge` emits them from inside its own `&mut self` methods, and a synchronous delivery re-enters a bound node (`bind_mut() failed, already bound`) and aborts the whole game.
- **Toolchain.** Godot 4.7.x; see [Building the bridge against Godot 4.7](../guides/godot-developer.md#building-the-bridge-against-godot-47).

