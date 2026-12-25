# coturn on the Raspberry Pi

coturn relays WebRTC traffic when two players cannot reach each other directly. The bridge hands out short-lived
passwords (`TURN_SECRET`), so there are no accounts to manage.

1. **Name.** Add a DNS name for the relay, for example `turn.yourname.duckdns.org` (DuckDNS also resolves sub-names of your name).
   It must point at your home's public address; keep the DuckDNS updater running if your address changes.
2. **Install:** `sudo apt install coturn`. If `/etc/default/coturn` has a `TURNSERVER_ENABLED` line, set it to `1`.
3. **Configure:** copy `deploy/turnserver.conf` to `/etc/turnserver.conf` and edit
   `static-auth-secret` (`openssl rand -hex 32`), `realm` (your relay name) and `external-ip` (`PUBLIC_IP/PI_LAN_IP`,
   for example `92.52.238.181/192.168.1.20`; if your public address changes, update it and restart coturn).
4. **Router:** forward to the Pi: UDP and TCP 3478, UDP 49160-49200. (Caddy's 80/443 stay as they are.)
5. **Start:** `sudo systemctl enable --now coturn` then `sudo systemctl status coturn`.
6. **Bridge:** in `/etc/cardgamer-bridge.env` set (same secret as in step 3)

       TURN_URLS=stun:turn.yourname.duckdns.org:3478,turn:turn.yourname.duckdns.org:3478?transport=udp,turn:turn.yourname.duckdns.org:3478?transport=tcp
       TURN_SECRET=<the same secret>

   then `sudo systemctl restart cardgamer-bridge`.
7. **Test the relay** (from a machine outside your network). Make a credential:

       SECRET=<the secret>; U="$(( $(date +%s) + 3600 )):test"
       P=$(printf %s "$U" | openssl dgst -sha1 -hmac "$SECRET" -binary | base64); echo "$U"; echo "$P"

   Open https://webrtc.github.io/samples/src/content/peerconnection/trickle-ice/, add
   `turn:turn.yourname.duckdns.org:3478` with that user name and password, press "Gather candidates":
   a line with type `relay` means it works. A command-line alternative: `turnutils_uclient -u "$U" -w "$P" turn.yourname.duckdns.org`.
8. In the game nothing changes: the bridge sends the servers to both players when they connect, and the relay is only
   used when no direct path works. The console shows `[rtc]` lines for the link state.

If nothing relays: check the router forwards, that `external-ip` is right, and `journalctl -u coturn -f` while a
player connects. Port 3478 is blocked on some networks (company or school Wi-Fi); a relay on 443 needs TLS and is not set up here.

## Keeping the relay from being abused

A TURN server is an open traffic forwarder if you let it be. What stops that here:

- **No credential, no relay.** `lt-cred-mech` + `use-auth-secret`: every request must carry a user name `expiry:random` and a
  password that is an HMAC of it under `static-auth-secret`. Without the secret nobody can make one. Keep the secret private
  (`openssl rand -hex 32`, only in `/etc/turnserver.conf` and `/etc/cardgamer-bridge.env`, both mode 600/root), and change it
  on both sides if it ever leaks (restart coturn and the bridge; existing credentials die with it).
- **Short lifetime.** The bridge issues credentials valid for `TURN_TTL_SECONDS` (default 1 h; 600-1800 is plenty for a game,
  clients refresh through a reconnect). A credential found in a browser's network log is useless soon after.
- **Credentials only come from the bridge**, which rate-limits connections per IP and caps rooms, so minting them in bulk is slow.
- **No pivot into your network.** `denied-peer-ip` for all private ranges, `no-loopback-peers`, `no-multicast-peers`: even a valid
  user cannot make the relay talk to the Pi, your router or other LAN devices.
- **UDP relays only.** `no-tcp-relay` removes the "connect to any TCP host" use. `no-cli` closes the admin interface.
- **Ceilings.** `user-quota` / `total-quota` (allocations), `max-bps` per allocation, `bps-capacity` for the whole server.
  Worst case for an abuser holding a valid credential: a few small UDP allocations for the credential's lifetime.
- **Firewall.** Only 3478 (UDP, and TCP if you want TURN-over-TCP) and UDP 49160-49200 should be forwarded. Do not expose the
  coturn CLI port (5766) or the web admin; the config disables them.
- **Watch it.** `journalctl -u coturn --since today | grep -ci "allocate"`; unexpected volume, or `ss -u` / `nethogs` showing
  sustained traffic when nobody is playing, means rotate the secret. Add `fail2ban` for 401 floods if you like.
- Optional: `denied-peer-ip` is checked against the peer address, so the Pi's own public address is covered by `no-loopback-peers`
  only for 127.x; add `denied-peer-ip=<your public IP>` if you want to stop hairpinning through yourself.

Why the game can't ship a fixed default password: anything embedded in a web build is public. The bridge hands out
per-session credentials instead, so the only "default" the clients need is the bridge address. Set `TURN_URLS` on the bridge
to `turn.<your domain>` and every player who uses that bridge gets the relay automatically.

## Is a player really using the relay?
WebRTC in Godot does not report which path won, so the player list guesses from the ping ("probably relay"). To be certain, use
Settings → Connection → "Always through the relay" on a device: it then only offers and accepts TURN candidates, so its link is
relayed or fails (which means TURN is not working). The host sees "relay" without "probably" for such a player, and also when a
player offered only relay candidates. "Direct only" does the opposite. Live card dragging over relay links can be switched off in the
same place; the host then also stops forwarding drags to relayed players.
