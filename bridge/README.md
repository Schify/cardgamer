# Signaling bridge

A small relay that lets a host and its players find each other. It forwards the WebRTC handshake (offer, answer, ICE candidates) and nothing else:
**no game data passes through it** (players talk to the host directly), it stores nothing on disk and it executes nothing it receives.

## Run it

```
cd bridge
npm ci                       # installs the one dependency, ws 8.18.0 (pinned by package-lock.json)
node bridge.js               # listens on 127.0.0.1:8080
node test.js                 # 13 tests against a real server
```

Environment: `PORT` (8080), `HOST` (127.0.0.1), `ALLOWED_ORIGINS` (comma separated, e.g. `https://game.example`; empty = any),
`TRUST_PROXY=1` (take the client address from the last `X-Forwarded-For` entry; only when your own reverse proxy sets it).

For play on your own network: `HOST=0.0.0.0 node bridge.js` and type `ws://<this machine>:8080` under *Play online > Server address…*.

## Put it on the internet (the web build needs `wss://`)

Keep the bridge on localhost and let a reverse proxy do TLS. With Caddy (automatic certificates) the whole config is:

```
signal.example.com {
	reverse_proxy 127.0.0.1:8080
}
```

Run the bridge with `TRUST_PROXY=1 ALLOWED_ORIGINS=https://your-game-site`, then enter `wss://signal.example.com` as the server address
(or change `SIGNAL_URL` in `scenes/menu.gd` for the default). Run it as a service (systemd, a container) so it restarts.

## What it protects against

| Limit | Default |
|---|---|
| frame size | 32 KB |
| SDP / candidates per message | 20000 chars / 40 |
| messages per connection | burst 40, 10 per second, then disconnected |
| connections per address | 10 |
| rooms created per address | 6 per minute |
| join attempts per address (wrong codes count) | 30 per minute |
| rooms in total / players per room | 500 / 8 |
| room lifetime | 12 h; closes when the host leaves |
| silent connection (no create/join) | dropped after 10 s |
| dead connections | ping every 20 s, dropped when unanswered |

Room codes are 6 random characters (no 0/O/1/I), about 10^9 possibilities, and guessing is rate-limited.
Every message is parsed strictly and rebuilt before it is forwarded; who sent it is decided by the server (a client cannot forge `from`),
and players can only message the host, never each other. Text frames only.

What it cannot protect: anybody who knows a room code can join that room (they will appear in the host's lobby; the host can remove them),
and the handshake contains the players' network addresses, as with any WebRTC connection.

## Protocol

JSON text frames, as used by `autoload/RTCManager.gd`:

```
host   -> {type:"create_room"}                       <- {type:"room_created", room}
player -> {type:"join_room", room}                   <- {type:"room_joined", client_id}     host gets {type:"peer_join", client_id}
host   -> {type:"signal", target:<id>, payload}      player gets {type:"signal", from:"host", payload}
player -> {type:"signal", target:1, payload}         host gets   {type:"signal", from:<id>, payload}
payload = {type:"offer"|"answer", sdp, candidates:[{media,index,name}]}
host gets {type:"peer_left", client_id};   anybody may get {type:"error", message}
```

## Without any server: copy/paste codes

*Play online > No server: connect with copy/paste codes*. The joining player presses *Make my code* and sends the text to the host (chat, mail, anything);
the host pastes it into the lobby's *Add a player* box, presses *Make reply* and sends the reply back; the player pastes it and presses *Connect*. Repeat per player.
Codes start with `CG1` and use only letters and digits (compressed, typically a few hundred to ~1500 characters), so chat apps cannot rewrite them; spaces, line breaks and dashes are ignored and a check value tells a cut-off or altered code from a wrong one (the message says how many characters were read). Older plain-base64 codes are still accepted. Pasted text is size-limited and checked before use. A lost connection is not retried automatically in this mode: exchange new codes
(the player gets their seat back, as the game recognises their secret token). Direct connections need at least one side to be reachable (STUN is used;
strict networks may need a TURN relay, see `RTCManager.configure_turn`).

## When a connection does not come up

The status line at the top of the menu now shows the progress of a link (`Link: connecting, candidates complete`, `connected`) and fails with a message after
25 seconds. The same lines are printed to the console as `[rtc] ...` (visible in remote debugging).

* **"WebRTC is not available in this build"**: desktop and Android exports need the `godot-webrtc-native` extension in the project (and enabled in the export);
  the web export has WebRTC built in. Godot's own message for this is `No default WebRTC extension configured`.
* **"The code is incomplete or was changed while copying (N characters read)"**: copy the whole text again (use *Copy my code* / *Copy reply*). Compare N with the length on the other device; a long-press selection on a phone sometimes stops early.
  A reply only fits the code it answers: if the player made a new code, the host needs to make a new reply.
* **Codes exchanged, no link**: the two devices cannot reach each other with STUN alone. Typical cases: a phone on mobile data and a PC at home (carrier NAT),
  two devices behind the same router that does not allow connecting back to its own public address, or a web build that only offers hidden `.local` addresses.
  Fix: a relay. Enter a TURN server under *Play online > Server address…* (`turn:example.com:3478`, user, password); both sides need it.
  Running your own (coturn) is a few lines of configuration.
* The connection setup of one player takes two codes and about 5-10 seconds of gathering on the first step; wait until each code appears before copying it.

## Android

* `display/window/handheld/orientation` is set to *Sensor* in `project.godot`, so the game follows the phone's rotation (the default is landscape only).
  If your export preset overrides it, check *Screen > Orientation* there.
* The UI re-lays itself out on every rotation (`UI` autoload + table view); notches and rounded corners are kept clear (`UI.safe_margins`).

## Rust version
`../bridge-rs` is the same bridge as a single small binary, with optional TURN credential hand-out and an audit guide (`AUDIT.md`). Prefer it on a Raspberry Pi.
