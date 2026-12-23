#!/usr/bin/env bash
# Runs every test.   ./run_tests.sh            all suites
#                    ./run_tests.sh lua        only the Lua suites
#                    ./run_tests.sh godot      only the Godot suites
#                    ./run_tests.sh bridge     only the signaling bridges (node + npm, and cargo for bridge-rs)
# Environment: LUA=<lua binary>   GODOT=<godot 4.4+ binary>
# Without a `lua` binary the Lua suites fall back to python + lupa (pip install lupa).
set -u
cd "$(dirname "$0")"
what="${1:-all}"
fail=0

run_lua() {
	local lua="${LUA:-}"
	[ -z "$lua" ] && for c in lua lua5.4 lua5.3 luajit; do command -v "$c" >/dev/null && lua="$c" && break; done
	local runner=("$lua")
	[ -z "$lua" ] && runner=(python3 tests/lupa_run.py)
	echo "== Lua tests (${runner[*]}) =="
	"${runner[@]}" tests/lua/run.lua || fail=1
	echo "== Hearts simulator, bots only and hostile seat =="
	if [ -n "$lua" ]; then
		"$lua" tools/sim.lua games/hearts 3 || fail=1
		"$lua" tools/sim.lua games/hearts 3 1 || fail=1
	else
		echo "(skipped: tools/sim.lua needs a real lua binary)"
	fi
}

run_godot() {
	local godot="${GODOT:-}"
	[ -z "$godot" ] && for c in godot godot4 Godot; do command -v "$c" >/dev/null && godot="$c" && break; done
	if [ -z "$godot" ]; then echo "== Godot tests skipped: set GODOT=/path/to/godot =="; return; fi
	echo "== Godot tests ($godot) =="
	"$godot" --headless --path . --import >/dev/null 2>&1   # first run: import resources
	local out
	out="$("$godot" --headless --path . res://tests/godot/run_all.tscn 2>&1)"
	echo "$out" | grep -v "Highligh"
	echo "$out" | grep -q "ALL SUITES: PASS" || fail=1
}

run_bridge() {
	if ! command -v node >/dev/null; then echo "== Bridge tests skipped: node not found =="; return; fi
	echo "== Bridge tests (node) =="
	(cd bridge && { [ -d node_modules ] || npm ci --no-audit --no-fund >/dev/null; } && node test.js) || fail=1
}

run_bridge_rs() {
	if ! command -v cargo >/dev/null; then echo "== Rust bridge tests skipped: cargo not found =="; return; fi
	echo "== Bridge tests (rust) =="
	(cd bridge-rs && cargo test --locked 2>&1 | grep -E "^test |test result|error" ) || fail=1
	(cd bridge-rs && cargo test --locked >/dev/null 2>&1) || fail=1
}

case "$what" in
	lua) run_lua ;;
	godot) run_godot ;;
	bridge) run_bridge; run_bridge_rs ;;
	*) run_lua; run_godot; run_bridge; run_bridge_rs ;;
esac
[ $fail -eq 0 ] && echo "ALL TESTS PASSED" || echo "SOME TESTS FAILED"
exit $fail
