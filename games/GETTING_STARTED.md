# Making your first mod

You will read, run and change a complete game in about 15 minutes. The game is **High Card** (`games/tutorial/`):
everybody draws one card at the same time, the highest card scores, first to 3 points wins. It is 50 lines of Lua and uses the main ideas you need for real games.
The reference for everything is `games/README.md`.

## 1. What a mod is

A folder with two kinds of files:

```
games/tutorial/
  mod.json     facts the menu needs BEFORE the game loads: name, player counts, options, description
  game.lua     the rules
```

Mods live in `games/` (shipped with the game) or `user://mods/` (installed by players). You never write networking code, UI code or save/reconnect code.
Your Lua runs **only on the host**; clients just see the zones, cards and buttons you create. That is why a client cannot cheat and why hidden cards stay hidden.

## 2. mod.json

```json
{ "id": "tutorial", "name": "High Card (tutorial)",
  "players": [2, 3, 4, 5, 6], "default_players": 3,
  "options": [ { "id": "target", "label": "First to", "values": [3, 5], "default": 3 } ],
  "entry": "game.lua", "files": ["game.lua"],
  "description": "The smallest complete game ..." }
```

`players` can also be `{"min": 2, "max": 6}`. The host picks a count in the menu and bots fill free seats. Each entry in `options` becomes a drop-down; the chosen value arrives in Lua as `g.options.target`.

## 3. game.lua, part by part

**Declare the game**
```lua
local game = cg.game{ id = "tutorial", name = "High Card", players = {2,3,4,5,6}, start = "deal" }
```
`start` names the first state. The same player counts/options are repeated here so the script is self-contained; mod.json is what the menu shows.

**Zones are the places cards can be**
```lua
function game.setup(g)
  g:zone("deck",  { layout = "stack", visible = "none" })
  g:zone("table", { per_seat = true, layout = "row", visible = "all" })
end
```
`visible` decides who sees card faces (`"all"`, `"none"`, `"owner"`...). `per_seat = true` makes one zone per player; get it with `g:z("table", seat)`.

**States and actions.** A state has `enter` (runs when you `g:go("name")` into it) and `actions`, the things players may do there. Only actions listed in the *current* state are accepted, nobody else's seat, nothing at the wrong time; that check is done by the engine.

**Parallel phases and buttons.** `g:expect("all", {...})` says "everybody must act now" (or a list of seats, e.g. `{1,3}`). `g:button("all", "draw", {...})` shows a button whose id is the action name. When a player's action calls `g:done(seat)` they are finished, and once the last one is done `on_done` runs. This is how Hearts' card passing works, too.

**Moving cards** is always `g:move(card, zone, { by = seat })`. The engine animates it, hides it from those who may not see it, and replays it for a reconnecting player.

**Scoring and ending:** `g:add_points`, `g:announce(text)`, `g:sound("win", {seat=...})`, `g:end_game{ winners = g:winners(), text = ... }`.

**Bots** are one function: `function game.bot(g, seat) return "draw", {} end`: an action name and its arguments. A bot may only do what a human could; it goes through the same checks.

**A log of what happened** is one line in `cg.game` (`log = true`) plus `g:log("...")` calls where something notable happens; players read it from the game menu. See *Game log* in the README.

## 4. Run it

```
lua tools/sim.lua games/tutorial 5            # 5 complete games with bots, checks sync and hidden-card leaks
lua tools/sim.lua games/tutorial 5 1 1 "" 4   # seat 1 also sends hostile actions; 4 players
```
`lua` is any 5.1 - 5.5 binary. In Godot, start the game, choose *High Card (tutorial)* in the menu (bots are enough; add friends via a room code later).
Mods in `games/` are picked up automatically.

## 5. Change it (the best way to learn)

1. **A new option:** add `{ "id": "ties", "label": "Ties", "values": ["nobody", "all"], "default": "nobody" }` to mod.json *and* the `options` list in `cg.game`, read `g.options.ties` in `round_result`, and let tied players all score.
2. **Hold a hand:** zone `hand` with `visible = "owner"`, deal 3 cards, let players choose which one to play (an action with `args.card`). Give the zone a `playable = function(g, card, seat)` to highlight the legal ones (see *Highlighting playable cards* in the README).
3. **Teams:** add `function game.seating(players, n, options)` returning an order so partners sit across.
4. **Your own artwork and sounds:** put them in a pack (`packs/README.md`) and reference them from the zone/card definitions.
5. **Read a real game:** `games/hearts/game.lua` uses all of the above (passing phase, tricks, 3/4/5 players, options).

## 6. Test it

Add a test in `tests/lua/` using `T.start_files` (see `tests/README.md`): start a game, press buttons with `gm:press(seat, "draw")`, assert on the op log. Run `./run_tests.sh`.

## Common mistakes

* Changing state from a client-side idea: all rules live in Lua on the host; the UI only shows what you declare.
* Hard-coding 4 players. Use `g.n`.
* Forgetting that an action not listed in the current state is rejected: that is intended.
* Putting secrets in zone names or announcements; everyone sees those. Use `visible` on zones instead.

## License line
Add `"license": "…"` to your `mod.json` (and `pack.json`). The game's "About and licenses" page lists it next to the pack or mod name; entries without one show "no license stated".
