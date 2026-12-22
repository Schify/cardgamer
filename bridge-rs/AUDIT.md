# Auditing the bridge

The code to read is small: `src/lib.rs` (~550 lines) and `src/main.rs` (~80). The crate has
`#![forbid(unsafe_code)]`. Run these in order; each takes minutes. Commands assume `cd bridge-rs`.

## 1. Build exactly what is locked
    cargo build --release --locked
`--locked` fails if `Cargo.lock` would change, so you build the audited dependency versions.

## 2. Tests, lints, formatting
    cargo test --locked
    cargo clippy --all-targets --locked -- -D warnings
    cargo fmt --check        # optional; the code is not rustfmt-formatted by default

## 3. Dependencies (this is where most of the risk is)
    cargo tree --depth 1                 # direct dependencies: tokio, tokio-tungstenite, futures-util, serde, serde_json, getrandom, hmac, sha1, base64
    cargo tree -d                        # duplicated versions
    cargo install cargo-audit cargo-deny cargo-geiger cargo-vet
    cargo audit                          # known RustSec advisories against Cargo.lock
    cargo deny check                     # advisories, licences, banned/unknown sources (deny.toml is included)
    cargo geiger                         # unsafe usage per crate; our crate must report 0 and the totals should be recognisable (tokio, libc, ...)
Look for: any crate you do not recognise, git or path dependencies (there should be none), build scripts
(`cargo tree -e build`), and `cargo audit` hits in tokio-tungstenite, tungstenite or tokio.
Optionally `cargo vet` (or read the diff of `cargo vendor` output) for the crates you trust least.

## 4. Read the security-relevant parts of `src/lib.rs`
- `parse_client_message` / `clean_payload`: only `create_room`, `join_room`, `signal` are accepted; payload fields are
  copied one by one, so unknown fields cannot be forwarded; limits are checked before copying.
- `handle`: the `from` field is built from the connection's role, never from the message; players can only target the host.
- `new_code`: `getrandom` (OS randomness), 6 symbols of 32, so 30 bits; guessing is limited by `joins_per_minute_per_ip`
  and `max_rooms` and rooms die when the host leaves. Codes are an invitation, not a secret that protects data (no game data is here).
- `ice_servers`: HMAC-SHA1 credential, username holds the expiry; the secret never leaves the process.
- `serve_connection`: `GET /health` is answered before WebSocket, origin check and per-address counters happen in the
  handshake callback, frame and message size are capped in `WebSocketConfig`.
- Locks: one `Mutex` guarding all state, never held across an `.await`. Check with
  `grep -n "await" src/lib.rs` that no `lock()` guard lives across one (guards are dropped at the end of `handle`/`leave`).
- `Cargo.toml`: release profile uses `panic` default (unwind); a panic in one connection task only kills that task and
  the mutex poisoning is tolerated (`lock()` uses `into_inner`).

## 5. Fuzz the parser
    cargo install cargo-fuzz
    rustup toolchain install nightly
    cargo +nightly fuzz run parse -- -max_total_time=600
The target asserts the parser never panics and never accepts a payload over the limits. Let it run longer if you like;
keep any crash files under `fuzz/artifacts/` and send them to me.

## 6. Abuse checks against the running binary
Run it (`PORT=8080 ./target/release/cardgamer-bridge`) and try, from another terminal:

    # oversize frame -> connection closed
    python3 - <<'PY'
    import asyncio, websockets
    async def go():
        async with websockets.connect("ws://127.0.0.1:8080") as w:
            await w.send("x"*40000)
            try: print(await w.recv())
            except Exception as e: print("closed:", e)
    asyncio.run(go())
    PY
    # many connections from one address -> 429 after 10
    for i in $(seq 1 15); do (websocat -n1 ws://127.0.0.1:8080 &) ; done
    # slow-loris: connect and send nothing -> closed after 10 s
    # plain HTTP: curl -i http://127.0.0.1:8080/   (no upgrade, no data)
    # watch memory while doing the above: ps -o rss -p $(pgrep cardgamer-bridge)  (expect a few MB)

## 7. Run it confined
Use `deploy/cardgamer-bridge.service`, then `systemd-analyze security cardgamer-bridge` (aim for a score under 2.5 "OK").
It runs as a throw-away user with no capabilities, a read-only file system, a 64 MB memory cap, and only IP sockets.
Check `journalctl -u cardgamer-bridge` shows only the start line.

## 8. Reproducibility
    sha256sum target/release/cardgamer-bridge
Build twice (`cargo clean` between) on the same machine and compare; build with `--locked` in a container to compare
across machines. Only run binaries you built yourself or whose hash you have compared.

## 9. coturn (if you enable TURN)
Review `deploy/turnserver.conf` first: `denied-peer-ip` ranges stop the relay being used to reach your LAN (the most
common TURN abuse), `no-cli` closes the admin interface, quotas bound abuse. Then, from outside your network, check
`turnutils_uclient` (package `coturn`) works with a credential produced by the bridge, and that an expired one
(`TURN_TTL_SECONDS=5`, wait) is refused. Keep coturn updated: it is the part of this setup that parses hostile UDP.
