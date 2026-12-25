#!/usr/bin/env bash
# Copy the web export to the Raspberry Pi, and build + install the Rust bridge there.
#   tools/deploy.sh web <export folder>     copy a web export (the folder that holds index.html)
#   tools/deploy.sh bridge                  cross-compile bridge-rs, copy it, restart the service (skipped when its sources did not change; FORCE=1 overrides)
#   tools/deploy.sh all <export folder>     both
#   tools/deploy.sh app <android|linux|windows> <file>   copy a native build to <web dir>/downloads for people to install
# Settings come from deploy.env next to project.godot (see deploy.env.example); environment variables win.
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck disable=SC1091
[ -f deploy.env ] && . ./deploy.env

: "${DEPLOY_HOST:?set DEPLOY_HOST in deploy.env (the Pi name or address)}"
DEPLOY_USER="${DEPLOY_USER-pi}"
DEPLOY_WEB_DIR="${DEPLOY_WEB_DIR:-/var/www/cardgamer}"
DEPLOY_RUST_TARGET="${DEPLOY_RUST_TARGET:-armv7-unknown-linux-musleabihf}"   # Pi 2/3/4 with a 32-bit OS
DEPLOY_BUILD_WITH="${DEPLOY_BUILD_WITH:-cross}"                              # cross (needs Docker) or cargo (needs a linker for the target)
DEPLOY_SERVICE="${DEPLOY_SERVICE:-cardgamer-bridge}"
SSH_OPTS=( -o ConnectTimeout=10 ${DEPLOY_SSH_OPTS:-}) #-o BatchMode=yes
REMOTE="$DEPLOY_USER@$DEPLOY_HOST"
[ -n "${DEPLOY_USER:-}" ] || REMOTE="$DEPLOY_HOST"   # DEPLOY_USER= (empty): let ~/.ssh/config choose the user

# Godot started from a launcher or menu does not inherit the shell's ssh agent, and BatchMode cannot ask for a
# passphrase. So: use the agent we were given, else look for the usual keyring sockets.
if [ -z "${SSH_AUTH_SOCK:-}" ] || [ ! -S "${SSH_AUTH_SOCK:-}" ]; then
	for sock in "${DEPLOY_SSH_AUTH_SOCK:-}" "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/keyring/ssh" "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/gcr/ssh" \
			"${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/ssh-agent.socket" "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/openssh_agent"; do
		if [ -n "$sock" ] && [ -S "$sock" ]; then export SSH_AUTH_SOCK="$sock"; break; fi
	done
fi
if ! ssh "${SSH_OPTS[@]}" "$REMOTE" true 2>/tmp/deploy_ssh_err.$$; then
	grep -v "post-quantum\|store now\|openssh.com/pq\|server may need" /tmp/deploy_ssh_err.$$ >&2 || true
	rm -f /tmp/deploy_ssh_err.$$
	echo "deploy: cannot log in to $REMOTE without a prompt (BatchMode). Usually Godot has no ssh agent: SSH_AUTH_SOCK='${SSH_AUTH_SOCK:-}'." >&2
	echo "  fix: start Godot from a terminal where 'ssh-add -l' lists your key, or set DEPLOY_SSH_AUTH_SOCK=/path/to/agent.sock," >&2
	echo "       or DEPLOY_SSH_OPTS='-o IdentityFile=~/.ssh/id_ed25519' for a key without a passphrase (see deploy.env.example)." >&2
	exit 1
fi
rm -f /tmp/deploy_ssh_err.$$

web() {
	local dir="${1:?folder with the web export}"
	[ -f "$dir/index.html" ] || { echo "no index.html in $dir" >&2; exit 1; }
	echo "== web export -> $REMOTE:$DEPLOY_WEB_DIR"
	if command -v rsync >/dev/null && [ "${DEPLOY_WEB_CLEAN:-0}" = 1 ]; then
		rsync -az --delete --exclude /downloads/ -e "ssh ${SSH_OPTS[*]}" "$dir"/ "$REMOTE:$DEPLOY_WEB_DIR"/
	else
		# scp -r copies the contents; files that were removed from the export stay (set DEPLOY_WEB_CLEAN=1 with rsync to remove them)
		scp "${SSH_OPTS[@]}" -r "$dir"/. "$REMOTE:$DEPLOY_WEB_DIR"/
	fi
}

# Native builds for people to download from the web page: tools/deploy.sh app <android|linux|windows> <exported file>
# The files go to $DEPLOY_WEB_DIR/downloads/ and downloads.json lists them (the web menu shows a "Get the app" page from it).
app() {
	local platform="${1:?platform: android, linux or windows}" file="${2:?exported file}"
	[ -f "$file" ] || { echo "no such export: $file" >&2; exit 1; }
	local dl="${DEPLOY_DOWNLOADS_DIR:-$DEPLOY_WEB_DIR/downloads}" state=".deploy_downloads" name label tmp
	mkdir -p "$state"
	case "$platform" in
		android) name="cardgamer.apk"; cp "$file" "$state/$name"; label="Android" ;;
		linux|windows)
			# the executable plus whatever else the export wrote next to it (.pck, libraries)
			name="cardgamer-$platform.tar.gz"; label="${platform^}"
			tar -czf "$state/$name" -C "$(dirname "$file")" . ;;
		*) echo "unknown platform $platform" >&2; exit 2 ;;
	esac
	local size build commit
	size=$(stat -c %s "$state/$name" 2>/dev/null || stat -f %z "$state/$name")
	build=$(date -u +%y%m%d.%H%M)
	printf '"%s":{"file":"%s","label":"%s","size":%s,"build":"%s"}' "$platform" "$name" "$label" "$size" "$build" > "$state/$platform.entry"
	local sep="" json="{"
	for e in "$state"/*.entry; do json+="$sep$(cat "$e")"; sep=","; done
	json+="}"
	printf '%s\n' "$json" > "$state/downloads.json"
	echo "== $platform -> $REMOTE:$dl/$name ($size bytes)"
	ssh "${SSH_OPTS[@]}" "$REMOTE" "mkdir -p '$dl'"
	scp "${SSH_OPTS[@]}" "$state/$name" "$state/downloads.json" "$REMOTE:$dl/"
}

bridge() {
	local sum_file=".deploy_bridge_hash" sum
	sum=$(cat bridge-rs/Cargo.toml bridge-rs/Cargo.lock $(find bridge-rs/src -type f | sort) | sha256sum | cut -d' ' -f1)
	if [ "${FORCE:-0}" != 1 ] && [ -f "$sum_file" ] && [ "$(cat "$sum_file")" = "$sum" ]; then
		echo "== bridge unchanged, skipping (FORCE=1 to deploy anyway)"
		return
	fi
	if [ -n "${DEPLOY_BRIDGE_CMD:-}" ]; then
		# your own build+install script (e.g. bridge-rs/build_and_deploy.sh with the zigbuild/qemu checks)
		echo "== running DEPLOY_BRIDGE_CMD"
		(cd bridge-rs && bash -c "$DEPLOY_BRIDGE_CMD")
		echo "$sum" > "$sum_file"
		return
	fi
	echo "== building the bridge for $DEPLOY_RUST_TARGET with $DEPLOY_BUILD_WITH"
	(cd bridge-rs && "$DEPLOY_BUILD_WITH" build --release --locked --target "$DEPLOY_RUST_TARGET")
	local bin="bridge-rs/target/$DEPLOY_RUST_TARGET/release/cardgamer-bridge"
	[ -f "$bin" ] || { echo "build produced no $bin" >&2; exit 1; }
	echo "== copying and restarting"
	scp "${SSH_OPTS[@]}" "$bin" "$REMOTE:/tmp/cardgamer-bridge"
	# needs the two sudo rules in tools/deploy-sudoers.example, or an interactive terminal
	ssh "${SSH_OPTS[@]}" "$REMOTE" "sudo install -m 755 /tmp/cardgamer-bridge /usr/local/bin/cardgamer-bridge && sudo systemctl restart $DEPLOY_SERVICE && sleep 1 && systemctl is-active $DEPLOY_SERVICE"
	echo "$sum" > "$sum_file"
}

case "${1:-}" in
	web) web "${2:-}" ;;
	app) app "${2:-}" "${3:-}" ;;
	bridge) bridge ;;
	all) web "${2:-}"; bridge ;;
	*) sed -n '2,7p' "$0"; exit 2 ;;
esac
echo "== done"
