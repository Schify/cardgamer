# CardGamer bridge (Rust)

Same job and protocol as `../bridge` (Node), as one ~800 KB static-friendly binary with no runtime, plus optional
**short-lived TURN credentials** for a coturn server. Use one bridge or the other, not both.

It only forwards the WebRTC handshake (offer/answer/ICE candidates). No game data passes through it, nothing it
receives is executed, rooms live in memory only. Every message is parsed strictly and rebuilt before forwarding;
the sender id is assigned by the bridge, never taken from the message.

## Run

    cargo build --release          # target/release/cardgamer-bridge
    PORT=8080 ./target/release/cardgamer-bridge

| variable | default | meaning |
|---|---|---|
| `HOST`, `PORT` | `127.0.0.1`, `8080` | listen address (keep it on localhost behind Caddy for TLS) |
| `TRUST_PROXY` | off | `1` when behind Caddy: the *last* `X-Forwarded-For` entry is the client address |
| `ALLOWED_ORIGINS` | any | comma list; connections without a matching `Origin` are refused (affects web exports; native apps send none, so leave it unset unless you only serve the web build) |
| `MAX_ROOMS`, `MAX_CONNS_PER_IP`, `ROOM_MAX_AGE_HOURS` | 500, 10, 12 | |
| `LOG` | off | `1` logs one line per connection, room, join and relayed handshake message (no contents) |
| `TURN_URLS` | off | e.g. `stun:turn.example.com:3478,turn:turn.example.com:3478?transport=udp` |
| `TURN_SECRET` | | same value as coturn's `static-auth-secret` (min 16 chars) |
| `TURN_TTL_SECONDS` | 21600 | credential lifetime |

Fixed limits (same as the Node bridge): 32 KB per frame, SDP 20000 chars, 40 candidates, 40-message burst then
10/s, 6 room creations and 30 join attempts per minute per address (wrong codes count), 8 players per room,
10 s to say hello, 20 s heartbeat, text frames only. `GET /health` returns `ok`.

## TURN hand-out

With `TURN_URLS` set, `room_created`, `room_joined` and `peer_join` carry
`ice_servers: [{urls:[stun...]}, {urls:[turn...], username:"<expiry>:<random>", credential:base64(HMAC-SHA1(secret, username))}]`.
This is coturn's `use-auth-secret` scheme: coturn needs no user database and rejects expired credentials. The game
client (`RTCManager`) accepts the list, keeps only `stun:/stuns:/turn:/turns:` URLs and bounded sizes, and adds it
after its default STUN and any relay the player typed in the menu. Direct connections are still preferred; the relay
is only used when no direct path works.

coturn runs as its own service (`deploy/turnserver.conf`). It is C, it is not linkable, and rewriting a TURN server is
the wrong place to save effort.

## Deploy on a Raspberry Pi

1. Build for the Pi (on any machine with Rust):

       rustup target add aarch64-unknown-linux-musl          # Pi 3/4/5 on 64-bit OS
       rustup target add armv7-unknown-linux-musleabihf      # Pi 2/3/4 on 32-bit OS
       rustup target add arm-unknown-linux-musleabihf        # Pi 1 / Zero (ARMv6)
       cargo build --release --locked --target aarch64-unknown-linux-musl

   The musl targets need a linker for the target (`cargo install cross` + Docker is the easy way:
   `cross build --release --locked --target arm-unknown-linux-musleabihf`). Or just build on the Pi
   (`cargo build --release --locked`; slow on old models, minutes to an hour, but works).
2. Copy the binary to `/usr/local/bin/cardgamer-bridge`, `deploy/cardgamer-bridge.service` to `/etc/systemd/system/`,
   and `deploy/cardgamer-bridge.env` to `/etc/cardgamer-bridge.env` (`chmod 600`).
3. `sudo systemctl enable --now cardgamer-bridge`
4. TLS: install Caddy with `deploy/Caddyfile` (TCP 80/443 open). Game menu server address: `wss://bridge.example.com`.
5. Optional TURN: `apt install coturn`, use `deploy/turnserver.conf`, put the same secret in both files, open
   UDP+TCP 3478 and UDP 49160-49200 on the router, enable `TURN_URLS`.

## Tests

    cargo test            # 16 integration tests: relay, forged sender, payload rebuilding, limits, origin, proxy, TURN format
    cargo clippy --all-targets -- -D warnings

Audit steps are in `AUDIT.md`.

## Running the fuzzer
Needs a nightly Rust and a PC (x86_64 or aarch64 Linux or macOS); it does not run on a 32-bit Pi.

    rustup toolchain install nightly
    cargo install cargo-fuzz
    cd bridge-rs
    mkdir -p fuzz/corpus/parse && cp fuzz/seeds/* fuzz/corpus/parse/
    cargo +nightly fuzz run parse -- -max_total_time=600      # ten minutes; Ctrl+C stops it
    cargo +nightly fuzz cmin parse                            # (optional) shrink the corpus

A crash is saved under `fuzz/artifacts/parse/`; replay it with `cargo +nightly fuzz run parse fuzz/artifacts/parse/<file>`.
The seeds are valid messages: the fuzzer mutates them, which finds far more than random bytes would.
