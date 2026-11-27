#!/usr/bin/env bash
# End-to-end test of remote mode with the real Swift shell and protocol code:
#   local relay (Node)  <->  tremux-headless (TremuxCore + URLSessionWebSocketTask)  <->  controller CLI
# Runs on macOS (CI) where URLSession's WebSocket stack matches iOS.
set -euo pipefail
cd "$(dirname "$0")/.."

PORT=${PORT:-8787}
RELAY="ws://127.0.0.1:$PORT"
CODE=E2E7-TEST
export RELAY_TOKEN="e2e-$(openssl rand -hex 24)"
HOME_DIR=$(mktemp -d)
pids=()
cleanup() { for p in "${pids[@]}"; do kill "$p" 2>/dev/null || true; done; rm -rf "$HOME_DIR"; }
trap cleanup EXIT

(cd relay && npm ci --silent)
PORT=$PORT node relay/server.js > relay.log 2>&1 & pids+=($!)
for i in $(seq 1 50); do curl -fsS "http://127.0.0.1:$PORT/healthz" >/dev/null 2>&1 && break; sleep 0.2; done
curl -fsS "http://127.0.0.1:$PORT/healthz"; echo

swift build --product tremux-headless
BIN="$(swift build --product tremux-headless --show-bin-path)/tremux-headless"
"$BIN" "$CODE" --relay "$RELAY" --home "$HOME_DIR" > headless.log 2>&1 & pids+=($!)

ctl() { node relay/tremux-remote.js --relay "$RELAY" --plain "$CODE" "$@"; }

fail() { echo "E2E FAIL: $*"; echo "--- headless.log"; cat headless.log; echo "--- relay.log"; cat relay.log; exit 1; }

out=$(ctl "mkdir demo && cd demo && echo hi from e2e > a.txt && cat a.txt") || fail "first command exited $?"
[ "$out" = "hi from e2e" ] || fail "unexpected output: $out"
[ -f "$HOME_DIR/demo/a.txt" ] || fail "file was not created in the shell's home"

out=$(ctl "pwd") || fail "pwd exited $?"
case "$out" in */demo) ;; *) fail "cwd did not persist across controller sessions: $out" ;; esac

set +e
out=$(ctl "cat missing.txt" 2>/dev/null); status=$?
set -e
[ "$status" = "1" ] || fail "expected exit 1 from cat missing.txt, got $status"
[[ "$out" == *"No such file or directory"* ]] || fail "missing error text: $out"

out=$(printf 'ls\necho two\n' | ctl) || fail "interactive mode exited $?"
[[ "$out" == *"a.txt"* && "$out" == *"two"* ]] || fail "interactive output: $out"

set +e
RELAY_TOKEN=wrong-token-0000000000 ctl "echo nope" >/dev/null 2>&1; status=$?
set -e
[ "$status" = "3" ] || fail "bad token should be rejected (exit 3), got $status"

grep -q "\[remote\] ~/demo \$ pwd" headless.log || fail "remote commands were not echoed by the phone side"
echo "--- headless.log"; cat headless.log
echo "E2E OK"
