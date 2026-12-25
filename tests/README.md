# Tests

Two layers, matching the two halves of the project:

| Suite | Needs | What it checks |
|---|---|---|
| `tests/lua/` | any Lua 5.1–5.5 or LuaJIT (no Godot) | the engine core, the JSON codec, the sandbox, the Hearts rules, reconnection logic |
| `tests/godot/` | Godot 4.4+ (headless) | scripts/scenes/mod manifests load, `Session` (identity, rejoin codes, retry), the renderer against recorded host traffic |

## Quick start

```bash
./run_tests.sh            # everything it can run
./run_tests.sh lua        # only the Lua suites (+ the simulator when a real `lua` exists)
./run_tests.sh godot      # only the Godot suites
```

`run_tests.sh` picks `lua`, `lua5.4`, `lua5.3` or `luajit` from your PATH (override with `LUA=...`) and
`godot`/`godot4` (override with `GODOT=/path/to/Godot_v4.4.1...`). It exits non-zero on any failure.

### Without a `lua` binary

```bash
pip install lupa
python3 tests/lupa_run.py tests/lua/run.lua                        # Lua 5.5
python3 tests/lupa_run.py --backend=lua51 tests/lua/run.lua        # also lua52 lua53 lua54 luajit21
```

(`run_tests.sh` does this automatically. `tools/sim.lua` needs a real `lua` binary because it reads files.)

### Lua suites by hand

```bash
lua tests/lua/run.lua              # all, from the project root
lua tests/lua/run.lua visib        # only tests whose name contains "visib" (case-insensitive)
lua tools/sim.lua games/hearts 5   # 5 whole games with bots, digests + leak checks
lua tools/sim.lua games/hearts 5 1 # same, seat 1 additionally sends hostile actions
```

### Godot suites by hand

```bash
godot --headless --path . --import                              # once, to import resources
godot --headless --path . res://tests/godot/run_all.tscn        # all suites, one process each
godot --headless --path . res://tests/godot/t_session.tscn      # a single suite
```

Each suite prints `PASS`/`FAIL` lines and a `RESULT:` line, and sets the exit code to the number of
failures. Godot's `--script` mode does not register autoloads, which is why suites are scenes.
Expect a harmless "Highligh offset" debug line per card from `card.gd`.

`t_session` writes `user://session.cfg` (your real identity file) but restores the token at the end. Run it
twice and the printed `TOKEN` must be identical: that is the persistence check.

## What is covered

**`tests/lua/test_json.lua`** – round trips, escapes, unicode/surrogates, malformed input errors, no hangs.

**`tests/lua/test_core.lua`** – the engine through its single entry point `cg_rpc`, driven like `GameEngine.gd`
does. After *every* batch the harness (`lib.lua`) checks that each seat's mirror digest equals the host's
and that no seat knows a card identity its zone hides.
- visibility (`all/owner/none/top/function`, `reveal`/`conceal`, per-seat snapshots)
- cards and zones (create, deal, move, shuffle, sort, destroy, ordering and indexes)
- state machine (`go`, chains, `expect`, `done`/`on_done`, timeouts, unknown states)
- input and concurrency (only expected seats act, hostile card ids/tables, unknown seats)
- timers, bots, `away`/`disconnect`/`reconnect` events
- players, points, variables, helpers (`trick.legal`, `trick.winner` incl. negative ranks)
- sandbox (no `os/io/load/debug`, `require` limited to the manifest, no string metatable/dump) and loading errors
- playable-card hints (`playable` zone option, `g:mark`/`g:unmark`, change-only sending, snapshots, errors)
- screen layout (`game.layout`, `g:set_layout`, sanitising, snapshots)
- rpc robustness (bad JSON, unknown calls, calls before load/start, player-count limits)

**`tests/lua/test_hearts.lua`** – passing phase, follow-suit, hearts-broken, 2♣ lead, trick winner, scoring
(hearts/Q♠/shoot the moon/100-point end/ties, using rigged states of the real mod), whole bot games on several
seeds, a dropped human's turn waiting and resuming, bot takeover and stepping down.

**`tests/godot/t_parse`** – all scripts and both scenes load; every `games/*/mod.json` is valid, its entry and
files exist, ids match folder names.

**`tests/godot/t_layout`** – the pure layout logic: mobile/desktop and portrait/landscape classification, profile merging
(built-in < all < class < orientation), reference-size units, seat frames for `ellipse` and `row` (all seats on screen for 2–6
players), per-zone option resolution (`mine`/`other`, `as`).

**`tests/godot/t_ui`** – the `UI` autoload (display scale x zoom -> content scale, clamping, `changed` signal, theme), and the HUD
at 13 window sizes from 320x480 to 3840x2160 (phones both ways, ultrawide, 4K) with worst-case texts: every HUD element lies on the
screen and, from 360x540 up, the top texts, toast and buttons do not overlap each other; the same for the end screen. The menu: column
width follows the window, 44 px touch targets, no sideways scrolling, live resize.

**`tests/godot/t_session`** – token creation/persistence/uniqueness, rejoin-code and URL-fragment parsing,
bad codes rejected, first-join failure without retries, backoff and giving up after `MAX_TRIES`, room expiry,
`forget()` stopping a retry loop, name trimming, `RTCManager.reset()` leaving no dangling signals.

**`tests/godot/t_replay`** – feeds recorded host traffic (`tests/fixtures/*_replay.json`) through the real
`TableView` and checks after each batch: digest equals the host's, every card node is in the right group and
face-up exactly when its identity is known, no hidden identity is known, the end of the game is shown. Each fixture is replayed on a desktop (1152x648), a phone upright (390x844) and on its side (844x390): every visible zone and opponent panel must lie on the screen. One fixture
includes a mid-game reconnect (snapshot with `reset`). It also checks the glow/dim state of every card against the host's `playable` hints.

## Recording fixtures

Fixtures are plain JSON made by the Lua suite's own harness, so they always reflect the current engine:

```bash
lua tests/lua/record_replay.lua tests/fixtures/hearts_replay.json 7 0            # seed 7, no reconnect
lua tests/lua/record_replay.lua tests/fixtures/hearts_reconnect_replay.json 7 40 # reconnect at step 40
```

Re-record after changing the op format, the Hearts rules or the renderer's expectations. Any file named
`*_replay.json` in `tests/fixtures/` is picked up automatically (the game must be a 4-player game with
seat 1 human; adapt `t_replay.gd` for other shapes).

## Adding tests

Lua: open the relevant `test_*.lua` and add

```lua
T.test("a clear sentence about the behaviour", function()
	local gm = T.start(MOD_SOURCE, 2)           -- or T.start_files(...) / T.read_mod("games/x")
	gm:act(1, "play", { card = 5 })
	T.eq(gm:zone(1, "table"), { 5 })
	T.contains(gm:last_error(2), "not your turn")
end)
```

`T.HOOK_MOD` + `gm:run(function(g, p, a) ... end)` lets a test poke at the engine's `g` object directly.
Set `gm.no_audit = true` only when a test deliberately breaks a visibility rule. For a new game, copy the
Hearts structure: a `rigged()` start for scoring and a bot game for the whole flow. Register a new test file in
`tests/lua/run.lua`. Godot: copy a `t_*.gd` + `.tscn` and add the name to `SUITES` in `run_all.gd`.

## Not covered (be aware)

- The real Lua binding. `autoload/LuaVM.gd` talks to the Lua GDExtension; the suites run the same Lua code on stock
  Lua/lupa, but `LuaVM` itself and the extension's API were never run here.
- Real WebRTC and the signaling bridge: host/client RPC routing in `GameEngine.gd` (`hello`, rebind, grace
  period, rejection) and a real rejoin over the network. Test these by hand with two browser tabs / two
  Godot instances; kill one tab's network and check the seat is held, then taken back.
- The browser-only code in `Session.gd` (`JavaScriptBridge`, `history.replaceState`); only its pure parsing is tested.
- How the layouts actually *look*. Positions are checked numerically (on screen, right profile, right panels) but nobody has
  looked at a rendered frame: check each profile by eye on a real device or by resizing the window.
- A mod with an infinite loop still hangs the host (no instruction limit), and the host refreshing or crashing
  loses the match.


## Asset packs and UI suites

* `t_assets` – manifest validation, built-in deck unchanged, custom packs from zip/folder (png, svg, jpg, webp),
  normalisation, limits and zip bombs, skins, boards, the demo pack, content hash (cross-checked against a hash
  computed by `tools/pack.py`).
* `t_transfer` – chunking and the receiver's rules for host → client pack transfer.
* `t_ui` – window-size adaptation. `t_replay` replays `hearts_*` and `demo_custom_replay.json` at three screen sizes
  (re-record: `lua tests/lua/record_replay.lua out.json seed 0 games/demo_custom 4`).

Not covered: the RPC glue in `GameEngine` that moves packs between peers (`_req_pack`/`_pack_chunk`) has never run over a
real connection; the browser file picker in `menu.gd` has never run in a browser; rendered pixels were never looked at.

Sound: `t_assets` also covers decoding (wav/ogg/mp3 fixtures in `tests/fixtures`, garbage and size/length limits),
sound manifests, pack lookup order and the `Sfx` rules; `t_ui` drives the settings screen; `t_replay` checks that the
demo's `sound` ops reach playback; `test_core.lua` covers `g:sound`. Nothing checks that sound is *audible*
(headless runs use the dummy audio driver) or that the web build unlocks audio after the first tap.

In-game menu: `t_ui` opens it on a running match at four window sizes and checks the host controls; `t_replay` checks the
Menu button stays on screen and clear of the opponent panels. The network side (`end_match`, `kick`, `leave`, `restart` and their RPCs)
is **not** covered: it needs the Lua addon and real peers.

Main menu: `t_ui` drives the pages (home, bots, online, connecting, lobby): only the relevant controls are visible, the connection state overrides
navigation (hosting or being joined always shows the lobby), and every page fits four window sizes. The actual connecting, hosting and joining is not tested here.


## Player counts and options (added with the 3/5-player Hearts)

* `tests/godot/t_meta.tscn`: parsing of `players`/`options`/`default_players`/`player_notes` and the count picker (`mod_meta.gd`).
* Fixtures `hearts_3p_replay.json` and `hearts_5p_replay.json` replay whole 3- and 5-player games through the real table view; the player count is read from the recording.
* Simulator: `lua tools/sim.lua games/hearts 5 0 1 "" 5` (games, humans, seed, mode, player count); recorder: `... record_replay.lua out.json seed reconnect_at moddir players`.
* Every mod's `mod.json` is validated by `t_parse`, including `games/tutorial`.

## Lobby roster, pings (added with the room state)

* `tests/godot/t_room.tscn`: ping classes/text, sanitising of the room state a client receives (types, lengths, row count), engine roster with ping/state.
* `t_ui` also builds the lobby as host and as a joined client (fed a simulated host message) and checks rows, ping text, relay marker and the host's game choice.
* Not covered: the actual broadcast over WebRTC (`GameEngine._room_state`, `_set_ready`).

## Bridge and manual connecting

* `cd bridge && node test.js` (or `./run_tests.sh bridge`): relay in both directions, forged senders, payload validation, garbage and oversized frames, rate and size limits, origin allow-list, host/player leaving.
* `t_room` also checks the pasted connection codes (size cap, junk refused, candidates capped); `t_ui` builds the manual pages and the lobby for a manual host and a joined player.
* Not covered anywhere: a real WebRTC handshake (needs the webrtc-native extension on desktop, or a browser), through the bridge or by codes.

## Game log and seat handling (added with the log)

* Lua: `test_core` group "game log" (off by default, private entries, reconnect snapshot, cap, sanitising, `cg.card_name`); `test_hearts` checks the real Hearts log.
* `t_ui` (`_game_log`): the panel, live entries, filter, size cap, small screens. `t_replay` checks the log fills during a replay.
* Fixtures `hearts_seat2_replay.json`, `hearts_seat3_replay.json`, `hearts_seat3_reconnect_replay.json` are the view of seats 2 and 3 (recorder: `... record_replay.lua out.json seed reconnect_at moddir players my_seat`).
  `t_replay` reads the seat from the file name (`_seatN_`) and checks that wherever you sit your own hand is at the bottom, upright, playable, and that other seats' hands are not.
* `t_room` checks that every player is told their own seat (`GameEngine._info_for`) and the connection ids in manual codes.

## Connection diagnostics (added with the Android/manual fixes)

* `t_room`: pasted codes with line breaks inside, explained errors for wrong/missing codes, relay (TURN) address checks, `webrtc_available()`.
* In a build without the WebRTC extension (like the headless test binary) Godot prints `No default WebRTC extension configured`; that output is expected there.
* Not covered: a real WebRTC link (link-state reporting, the 25 s timeout) and Android rotation: both need a device.

## Drag sync

* `t_room` ("drag:" checks): a dragged card's position travels relative to the dragger's seat and is turned for each receiver (`Net.drag_to_wire` / `drag_from_wire`), sizes of screens may differ, malformed messages are ignored. The cosmetic motion over the network itself is not covered.

Hand arrangement: `tests/lua/test_hand.lua` (reorder validation, per-seat privacy of order/index/snapshot, sort rules),
`t_room` (rule builder `scenes/hand_rule.gd`), `t_replay` (drag privacy, arrangeable-hand checks). The table checksum is per seat
(`Game:_digest(seat)`): re-record fixtures after changing it.

`tests/lua/test_save.lua` checks that the recorded calls of a bot game replay to identical per-seat digests (the basis of save games);
`t_room` covers the save file format and its validation.
