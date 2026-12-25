# Writing a card game (Lua mod)

**New here? Start with `GETTING_STARTED.md`** (a 15-minute walk through a complete tiny game). This file is the reference.

A game is a folder `games/<id>/` (or `user://mods/<id>/`) with `mod.json` and Lua files:

```json
{ "id": "hearts", "name": "Hearts", "players": [3, 4, 5],
  "entry": "game.lua", "files": ["game.lua"] }
```

Test without Godot: `lua tools/sim.lua games/<id> 5` (bots only) or `... 5 1` (seat 1 acts like a
hostile client). It checks that clients stay in sync and that no seat learns hidden cards.
The full test suites (and how to write tests for your game) are described in `tests/README.md`;
`./run_tests.sh` runs everything.

## Shape of a game

```lua
local game = cg.game{ id="x", name="X", min_players=3, max_players=5, start="deal" }

function game.setup(g)            -- once: declare zones
  g:zone("hand",  { per_seat=true, layout="fan", visible="owner", click="select",
                    sort=cg.sort.by_suit_rank() })
  g:zone("trick", { layout="around", visible="all", anchor="center", drop="select" })
end

game.states.deal = { enter = function(g) ... g:go("play") end }
game.states.play = {
  enter   = function(g) g:expect(1) end,                         -- whose input is awaited
  actions = { select = function(g, p, a) ... end },              -- a.card is a card object
}
function game.bot(g, seat) return "select", { card = ... } end   -- optional: bots / leavers
```

## States and concurrency

| call | meaning |
|---|---|
| `g:go("name")` | switch state after the current handler returns (chains run in one go) |
| `g:expect(seat \| {seats} \| "all", {label=, buttons={"ready"}, timeout=s})` | who may act now; buttons appear in the HUD and arrive as actions |
| `g:done(seat)` | this seat is finished; when the last one is, `state.on_done(g)` runs |
| `state.on_timeout(g, seats)` | `timeout` elapsed |
| `g:end_game{winners=, lowest=true, text=}` | finish |

Handlers return `false, "reason"` to reject. Only expected seats can act. **Always verify
ownership** (`g:owns(p.seat, card)`): clients can send any card uid.

## Zones, cards, visibility

- `g:zone(name, opts)`; per-seat zones are `g:z("hand", seat)`, global ones `g:z("trick")`.
- `visible`: `"all"`, `"owner"`, `"none"`, `"top"`, or `function(card, seat)`. Hidden identities are
  never sent to clients that may not see them. `g:reveal(card, seats)` / `g:conceal(card)` override.
- `layout`: `stack`, `fan`, `row`, `around`. `click` / `drop` name the action a click / drop sends.
- `g:create(zone, cg.deck.standard{})`, `g:shuffle(z)`, `g:deal(from, "hand", n, {delay=0.05})`,
  `g:move(card, zone, {by=seat, delay=s})`, `g:destroy(card|zone)`, `g:destroy_all()`, `g:sort(z)`.
- zone: `:count() :top() :list() :find(fn)`; card: `.suit .rank .uid :name() :owner()`; ranks 11-14 = J Q K A.

## Highlighting playable cards

Tell each player which cards they may play; the client glows those and dims the rest of that zone.

```lua
g:zone("hand", { per_seat = true, layout = "fan", visible = "owner", click = "select",
  playable = function(g, card, seat)       -- evaluated for every seat the game is waiting for
    return my_rules_allow(g, seat, card)
  end })
```

- Automatic: after every state change the engine asks `playable` about the cards of each *expected* seat
  (its own per-seat zones and global zones). Seats that are not expected get no hint; it is re-sent only when it
  changes, privately to that seat, and a returning player's snapshot includes it. An error in `playable` is
  logged and counts as "not playable".
- Use the same function for validation, so the hint can never disagree with the rules (Hearts does:
  `legal()` backs both the hint and the action handler). The hint is advisory: the host still checks every action.
- Manual: `g:mark(seat, card, card, ...)` or `g:mark(seat, {cards})` highlights exactly those cards
  (`g:mark(seat, zone)` only sets the scope: nothing glows, the zone's cards are all dimmed) and overrides the
  automatic hint for that seat until `g:unmark(seat)`.

## Screen layout: desktop, mobile, opponents

Everything about how the table is drawn lives in the same Lua file, as plain data (no functions): set
`game.layout` once (or call `g:set_layout{...}` at any time). Each client picks what fits *its own* screen,
so a phone and a desktop playing the same match see different layouts of the same state.

```lua
game.layout = {
  all     = { },                          -- applies everywhere (optional)
  desktop = { ... },                      -- big screens
  mobile  = { ... },                      -- phones and narrow/short windows
  portrait = { ... }, landscape = { ... } -- refine by orientation, applied last (optional)
}
-- a flat table (seats=..., zones=...) is shorthand for { all = ... }
```

**Which profile?** A screen is *mobile* when its short side is under 600 px or it is narrower than 720 px, otherwise
*desktop*. It is *portrait* when taller than wide. The effective profile is merged in this order, later wins, and
only what you write changes:

`built-in default for desktop/mobile` < `all` < `desktop` or `mobile` < `portrait` or `landscape`

The built-in defaults already make every game usable on a phone (opponents as a chip bar along the top, their
hidden hands as counts), so a mod with no layout at all works everywhere.

### Screen sizes and scaling

- All sizes in layouts are in *logical pixels*: the `UI` autoload scales the window by the OS / browser display scale
  (a 1080x2340 phone with scale 3 is a 360x780 screen; a 4K monitor at 200 % is 1920x1080), so phones, retina and
  4K screens get the same layout decisions. Players can zoom the whole interface with Ctrl +, Ctrl - and Ctrl 0
  (saved between runs).
- Everything re-lays-out live when the window is resized or a phone is rotated; the profile (desktop/mobile,
  portrait/landscape) is re-chosen each time.
- Text size grows with the screen (16 px up to a 600 px short side, up to 26 px on big screens); buttons keep a
  touch-friendly minimum height. Long texts wrap instead of running off the screen, and the menu scrolls on small
  windows. The smallest window is 320x320; below about 360x540 the status text, opponent chips and action
  buttons may crowd each other (everything stays on screen).

### Profile fields

```lua
mobile = {
  seats = { shape = "row", top = 0.12 },            -- where seats sit (below)
  zones = {                                         -- per zone *base name* (the name you gave g:zone)
    hand  = { mine = { scale = 0.2, layout = "fan", spread = 260 },
              other = { as = "count" } },
    trick = { anchor = { x = 0.5, y = 0.42 }, scale = 0.14 },
    taken = { as = "hidden" },
  },
  opponents = { style = "bar", show = { "name", "points", "count", "pvar:tricks" } },
  scores = "compact",                               -- "full" | "compact" | "hidden"
  ref = { w = 480, h = 854 },                       -- optional reference screen size, see scale
}
```

**`seats.shape`**
- `"ellipse"` (desktop default): seats are spread round the table, rotated towards their player; I am at the bottom.
- `"row"` (mobile default): I am at the bottom, every opponent sits upright in a row along the top, left to right
  in turn order. `seats.top` is how far down that row is, as a fraction of the screen height (default 0.12).

**`zones.<name>`** options (same names as in `g:zone`, here per screen): `anchor`, `scale`, `layout`
(`stack|fan|row|around`), `spread` (card spacing of rows and fans; smaller packs the cards tighter),
`rotate = false` (do not turn a seat's zone towards its player), and
- `as = "cards"` (default) draws the cards; `as = "count"` draws nothing and shows the number of cards in the
  opponent's panel instead; `as = "hidden"` draws nothing at all.
- For per-seat zones, `mine = {...}` / `other = {...}` override the general options for the local player's zone or
  for the opponents' zones.
- Seat anchors are `"hand"` (default), `"inner"`, `"side"` or `{ r = , lat = }`: `r` is the distance from the table
  centre (1 = the seat's edge, 0.55 = inner) and `lat` a sideways step, both in the seat's own frame, so they work
  for every `shape`. Global anchors are `"center"`, `"left"`, `"right"`, `"top"`, `"bottom"` or `{ x = , y = }` as
  fractions of the screen.
- `scale` is the card scale on the *reference* screen; it is multiplied by how much bigger or smaller the real screen
  is. The reference is 1152x648 on desktop, 480x854 on a phone held upright and 854x400 on its side; override
  it with `ref = { w=, h= }`. (This also applies to the `scale` option of `g:zone`.)
- On the default mobile profile, an opponent's zone that is not visible to everybody automatically becomes
  `as = "count"`; write `as = "cards"` to keep it drawn.

**`opponents`** controls how the other players are portrayed:
- `style = "panel"`: a small panel for each opponent next to their seat (`r`, `lat` move it; default `r = 0.78`).
- `style = "bar"`: chips along the top of the screen (the phone default).
- `style = "none"`: no panels (draw everything yourself with zones).
- `show` lists what a panel contains, in order: `"name"` (with *(bot)* / *(away)*), `"points"`, `"count"` (the card counts of
  every zone drawn `as = "count"`), `"count:<zone>"` (one zone's count, whatever its `as`), `"pvar:<key>"` (a value you
  set with `g:pset`). The seat whose input is awaited gets a highlighted border.

**`scores`**: the score list. `"full"` shows everybody plus game variables; `"compact"` only me plus game variables
(the opponents are in their panels); `"hidden"` removes it.

### Example (from Hearts)

```lua
game.layout = {
  desktop = { opponents = { show = { "name", "points", "count" } } },
  mobile = {
    zones = {
      hand  = { mine = { scale = 0.2 } },
      pass  = { mine = { anchor = { r = 0.72 } } },
      trick = { anchor = { x = 0.5, y = 0.42 }, scale = 0.14 },
    },
  },
}
```

A mod can be a single file: put `cg.game{...}`, the layout and all rules in `game.lua` and list only that file in `mod.json`
(`"files": ["game.lua"]`). Layout data is sanitised by the host (functions and non-finite numbers are dropped,
nesting is limited) and never affects the game state.

## Players, points, state

`g.players[seat]` (`.name .points .bot`), `g.n`, `g:next_seat(seat, step)`, `g:add_points(seat, n)`,
`g:winners(lowest)`, `g:set(key, v)` / `g:pset(seat, key, v)` (synced, shown in the HUD),
`g:announce(text)`, `g:pause(s)` (animation pacing), `g:rand(n)`.
`g.s` is private scratch space that is never sent to clients: keep game state there.

## Trick-taking helpers

`cg.trick.legal(hand, lead_suit)` follow-suit filter; `cg.trick.winner(plays, {trump=, rank=fn})`
with `plays = {{seat=, card=}, ...}` returns `seat, card`. See `games/hearts/game.lua` for a full game.

## Sandbox

Mods run in a whitelisted environment: no `os`, `io`, `load`, `dofile`, `debug`; `require("file")`
only loads files listed in `mod.json`. An infinite loop in a mod will still hang the host.

## Reconnection (nothing to do in your mod, but good to know)

Players are identified by a secret token (`Session.gd`), not by their network id. When a link drops,
the host fires `away` (seat held for 20 s, `p.away = true`), then `disconnect` (a bot takes over if
your game defines `game.bot`, otherwise only an announcement), and when the player returns,
`reconnect` (the bot steps down). Optional hooks: `game.on_disconnect(g, p)`, `game.on_reconnect(g, p)`.
A returning player always receives a full snapshot of their own, correctly hidden view.


## Custom cards, tokens and boards

Standard cards are `{suit=, rank=}` as before. Anything else is a card of a *set* with an id:

```lua
local deck = cg.deck.set("creatures", {
    { id = "fire_3", pub = { title = "Ember 3", power = 3 } },   -- pub: visible to everyone who may see the card
    { id = "water_1", pub = { power = 1 }, data = { secret = 1 } },  -- data: host only, never sent
}, { copies = 1, back = "creatures:main" })
g:create("deck", deck)
g:create(g:z("score", seat), { { set = "tokens", id = "gem" } })      -- a token = a one-sided card of its own set
```

* `set` / `id` pick the picture from the pack (`sets.<set>.faces[id]`). `pub` is revealed together with the identity
  (hidden cards leak nothing); it is meant for rules text and the placeholder label (`pub.title`).
* `back = "set:name"` on a card, or `back = ...` in a zone's options, chooses the back; the card's own back wins.
* `mod.json`: `"packs": ["pack-id"]` lists the packs the game needs (default `["std"]`). A `pack.json` in the mod
  folder is found automatically.
* **Boards** are layout data: `board = { image = "arena", fit = "contain"|"cover"|"stretch", opacity = 1 }` inside
  any layout profile. The portrait image (`mobile`) is used when the window is taller than wide. A zone can be placed on
  a spot of the board: `anchor = "board:deck"` (spots are `[x, y]` of the image; with `cover` they are clamped on screen).
* Art that is missing shows a placeholder, so games are playable before their art exists.

See `games/demo_custom` and `packs/README.md` (formats, skins, sharing, limits).

## Sounds

```lua
g:sound("notify")                              -- everybody
g:sound("win", { seat = winner })              -- one seat   (or seats = {1, 3})
g:sound("gem", { volume = 0.5 })               -- 0..1, scaled by the player's own volume setting
```

Names come from the game's asset packs, then the built-in set (`notify`, `your_turn`, `card`, `deal`, `tick`, `error`,
`win`, `lose`); see *Sounds* in `packs/README.md` to bring your own. A sound is a one-off event: it is not game state,
is never replayed when a player reconnects, and an unknown name is just silent. The client plays `your_turn` itself.
Bad arguments (not a short string, volume not a number) are script errors. Players can mute in *Settings*.

## Parallel phases (several players act at once)

`g:expect` opens a phase for any set of seats. Everybody listed may act at the same time and in any order; the rest wait.

```lua
g:expect("all", { label = "Pick 3 cards to pass", wait_label = "Everyone is choosing" })   -- all seats
g:expect({ 1, 3 }, { label = "Discard one" })                                              -- a subset
g:expect("all", { label = "Pick a card", labels = { [2] = "You are the dealer: pick two" } })  -- own text per seat
```

* `g:done(seat)` ticks a seat off. `on_done` of the state fires once, after the last seat. `timeout` and `on_timeout(g, seats)`
  work as before (`seats` = those still pending).
* The HUD shows each player their own label (`labels[seat]`, else `label`); players who are not expected (or already done) see
  `wait_label` and who is still pending, and the opponent panels mark finished seats with `ok`.
* **Changing your mind:** a finished seat may take its answer back while somebody else is still pending. Declare the action
  `{ after_done = true, run = fn }` (finished seats may call it) and call `g:reopen(seat)` inside it. After the last seat is done the
  phase is over and nothing can be reopened. `g:is_done(seat)` tells where a seat stands.
* `g:expect_more(seats, label)` pulls extra seats into a running phase (not those already done).
* Without `after_done`, a seat that is done (or never listed) is rejected with "not your turn"; the engine enforces it,
  scripts do not have to check.

Hearts uses this for passing: pick three cards in any order, and take one back even after the third pick until the last player is done.

## Buttons defined by the script

Buttons are drawn by the client next to the status line, **per seat**, and are re-evaluated whenever the game moves on.

```lua
g:button("all", "pass", {                         -- seats: "all" | seat | {seats}; then a short id
    label   = function(g, seat) return ("Pass %d/3"):format(g:z("pass", seat):count()) end,   -- text or function
    enabled = function(g, seat) return g:z("pass", seat):count() == 3 end,                    -- bool or function
    action  = "confirm",                          -- the state action it triggers (default: the id)
    args    = { suit = "hearts" },                -- optional flat table (strings, numbers, booleans)
    style   = "primary",                          -- or "danger"
    confirm = "Really pass these?",               -- optional "are you sure" dialog
    when    = "expected",                         -- "expected" (default) | "done" | "always" | function(g, seat) -> bool
})
g:button("all", "undo", { action = "undo", when = "done", label = "Change my cards" })
g:remove_button("pass");  g:clear_buttons()
```

* A press is sent as the action you named, with your `args`, **as that seat**, and goes through the normal rules (`expected`,
  `after_done`, your own validation). The host looks the button up for the pressing seat and refuses anything that is not
  currently shown and enabled, so a hacked client cannot press hidden buttons or invent arguments.
* Buttons disappear when the state changes (declare them in `enter`). Registering the same id again replaces it. Max 12.
* Several choices are just several buttons with different `args` (e.g. four suit buttons calling `choose_suit`).
* The older `g:expect(seat, { buttons = {"pass", "draw"} })` list still works: one enabled button per name, calling that action.
* Bots never press buttons: they call the actions directly from `game.bot`.

## Game log (optional)

Switch it on in `cg.game` and players can read what happened: *Game menu > Game log* (or the `L` key), oldest first, with a filter by kind.
The host keeps the last 400 entries (`log = { keep = 1000 }` for more, at most 2000), sends entries as they happen and gives a reconnecting player everything they may see.

```lua
local game = cg.game{ id = "hearts", ..., log = true }          -- or log = { keep = 800, announce = false }

g:log("Ann played " .. cg.card_name(card), { kind = "play", by = seat })     -- everybody
g:log("You passed " .. names, { kind = "pass", seats = seat })              -- only that seat (a number or a list of seats)
g:log("Round 2: pass right", { kind = "round" })                           -- kind "round" is drawn as a heading
```

* Without `log` in `cg.game` all of this does nothing, so a script can call `g:log` freely.
* `g:announce(text)` is logged too (as kind `msg`) unless `announce = false`.
* An entry is plain text (cut at 200 characters, control characters replaced). `kind` is a short label (16 characters) shown next to it and in the filter; `by` is the acting seat.
* Private entries (`seats`) are sent to those seats only: never put a secret in a public entry.
* `cg.card_name(card)` gives "the 7 of clubs" / "the ace of spades" for standard cards and the card's `id` for custom ones.
* The log is not part of the game state: it is not replayed in tests' digests and survives only as long as the match.

## In-game menu (players and host)

The **Menu** button (top right) or Esc opens it over the table; the game keeps running behind it.

* Everybody: *Resume*, the player list (bots and players who lost connection are marked), *Copy rejoin code*, *Settings*
  (sound, volume, card artwork, interface size, same as the main menu) and *Leave game*.
* The host additionally: **Remove** a player (they are told, a bot takes the seat at once, and their rejoin code stops working for this
  match), **Bot speed** (slow / normal / fast / instant, applied immediately), **Restart game** (same game, same people) and
  **End match for everyone** (everybody returns to the lobby, the room stays open for another game).
* Leaving as a client closes your connection (the seat is held for a short while, then a bot plays on). The host leaving closes the room.
* When a game is over the button in the middle takes the host back to the lobby and everybody else to the main menu.
* Hiding a button is not security: the host re-checks every request, and clients cannot call host controls.

## Player counts, options and seating

The number of players and the lobby options are **metadata in `mod.json`**, so the menu (before any Lua runs) and the script read the same facts.

```json
{ "players": [3, 4, 5],              // a list, or {"min": 2, "max": 6}; "min_players"/"max_players" still work
  "default_players": 4,
  "player_notes": { "3": "2 of diamonds removed", "5": "2 of diamonds and clubs removed" },
  "options": [ { "id": "target", "label": "Play to", "values": [50, 100], "default": 100 } ] }
```

* The host picks the count (humans always get a seat first, bots fill up to the chosen count; a count below the number of humans is not offered).
  `player_notes[count]` is shown under the picker. Each option becomes a drop-down in the menu and lobby.
* In Lua declare the same things so the script stands on its own: `cg.game{ players = {3,4,5}, options = { {id="target", values={50,100}, default=100} } }`.
  The engine refuses a count the game does not list and replaces an option value the game does not offer with its default.
* **`g.n`** is the number of seats in this match, **`g.options.<id>`** the chosen value (always one of the declared values; a flat table of strings, numbers, booleans).
  Write the rules against `g.n`; do not hard-code 4. Hearts is the worked example: 3 players drop the 2 of diamonds (17 cards each), 5 players drop two 2s (10 each), and the player holding the lowest club leads.
* **Seating** belongs to the script. Define `function game.seating(players, n, options)` returning a permutation of `1..#players` (`players` is the list of candidates, humans first, then bots).
  Return nothing to keep the given order. The result is validated; an invalid permutation is ignored. Use it for fixed teams (partners sit across: seats 1/3 vs 2/4), for putting a human opposite a bot, and so on.
* **Layouts** may differ per count: a layout profile key `players_5` is resolved after `all` and before the device class and orientation (so a 5-player table can place opponents differently from a 3-player one).
* The simulator and recorder take the count as their last argument: `lua tools/sim.lua games/hearts 5 0 1 "" 5`.

## The room (lobby and in-game player list)

Nothing to do in a mod. The host measures the round-trip time to every player (RTCManager pings each peer every 2 s) and sends the room about once a second:
name, ready flag, ping (green < 60 ms, yellow < 120 ms, red above; "relay" when the link probably goes through a TURN server), and "away" for a dropped player whose seat is held.
The lobby shows it to everybody, together with the host's current game, player count and options; joined players have an "I am ready" toggle (informational, the host decides when to start).
The in-game menu shows the same ping next to each player. Clients sanitise what they receive; they can only toggle their own ready flag.

## mod.json

`id`, `name`, `players` (see above), `entry`/`files`; **`description`** (one or two sentences) is shown under the game picker in the menu and lobby,
`packs` lists the asset packs (see `packs/README.md`). Player counts, `default_players`, `player_notes` and `options` are described under *Player counts, options and seating*.

## Arranging the hand
Players may rearrange a hand they own (a per-seat zone with `visible = "owner"`): drag a card within the hand, or open
**Game menu > Arrange my hand…** to drag suit chips into their preferred order and sort by rank. The host stores the order
in the zone, so scripts see it (`zone:at(i)`, `zone:list()`), and it survives reconnects.

* `reorder = false` in `g:zone(...)` forbids it for that zone.
* The small ⇅ button at the right end of the hand (and Game menu > Arrange my hand…) opens the panel. A game decides what it offers with the zone option `arrange`:

  ```lua
  g:zone("hand", { per_seat = true, visible = "owner", layout = "fan",
    arrange = {
      suits   = { "stars", "moons", "suns" },        -- suit chips, in the default order
      symbols = { stars = "★", moons = "☾" },        -- chip labels (up to 8 characters)
      fields  = { "cost" },                          -- card.data fields players may sort by (numbers or strings)
      sorts   = { value = function(a, b) return a.data.power > b.data.power end },   -- named sorts; a before b?
      labels  = { cost = "Mana cost", value = "Power" },
      keys    = { "suit", "cost", "value" },         -- what the panel lists, in default priority (default: suit, rank, fields, sorts)
      presets = { { label = "Cheap first", rule = { { key = "field", field = "cost" } } } },
    } })
  ```
  Built-in keys are `suit`, `rank`, `color` and `id`. Only listed fields and named sorts can be used, so a player cannot sort by
  data you did not offer. A named sort that errors is ignored. Players can switch each key on or off, reverse it and reorder
  the keys; the choice is remembered per game on their device.
* `g:hand_rule(seat)` returns the seat's sort rule (a list such as `{ {key="suit", order={"spades","hearts"}}, {key="rank", dir="desc"} }`) or nil. Keys: `suit`, `rank`, `color`, `id`.
* While a player has a rule, cards that arrive in their hand are placed by it; it replaces the zone's own `sort` for that player's hand only.
* Privacy: only the owner is told the order. Other players get cards of that hand without index and in uid order, the
  table checksum counts only who is in somebody else's hand. Card movement is still shown live to everybody, like watching someone's hands across a table: another player's cards are interchangeable backs on your screen, so it says nothing about faces or order.

## Save games

The host can save from the game menu ("Save game", or "Copy save to clipboard"; on the web it also downloads the file) and
continue later from "Load saved game…" (vs bots page, or the lobby for a host). Saves live in `user://saves/`.

A save is a record of every call the host made to your Lua game: the seed and start options, then each action, connection
event and timer step. Loading starts a fresh game and plays the record back, then checks a per-seat digest. So:

- Nothing to implement in a mod, but the game must be **deterministic**: use `g:rand`, never `os.time`/`os.clock`; the sandbox
  already blocks those and the seeded random generator. Changing a mod or the engine after saving can make old saves refuse to load
  ("no longer plays back the same").
- The file contains the seed, therefore every hidden card. Treat it like the deck.
- People who are in the room when loading take the saved human seats in join order; seats left empty are treated as players who
  did not return (a bot takes over if the game has `bot`).
