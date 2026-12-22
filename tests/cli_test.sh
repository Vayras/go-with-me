#!/usr/bin/env bash
# Regression tests for the go-with-me CLI. No network, no SSH and no real config:
# every test runs against a throwaway GWM_CONFIG where "me" is this machine.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="$ROOT/go-with-me"
PASS=0
FAIL=0

pass() { echo "ok - $1"; PASS=$((PASS + 1)); }
fail() { echo "not ok - $1"; FAIL=$((FAIL + 1)); }

setup() {
  TD="$(mktemp -d)"
  printf 'me   | me@127.0.0.1 | this machine\n' > "$TD/hosts.conf"
  printf 'site | me | claude | default | ~\n'   > "$TD/sessions.conf"
  echo me > "$TD/self"
}

teardown() { rm -rf "$TD"; }

gwm() { GWM_CONFIG="$TD" GWM_QUIET=1 SHELL=/bin/bash "$BIN" "$@" </dev/null; }

# Run a command that must be refused before anything reaches the shell.
expect_refused() {  # expect_refused <label> <marker> <gwm args...>
  local label="$1" marker="$2" out rc
  shift 2
  out="$(gwm "$@" 2>&1)"
  rc=$?
  if [ "$rc" -ne 0 ] && [ ! -e "$marker" ]; then pass "$label"; else fail "$label (rc=$rc, out=$out)"; fi
}

test_peek_rejects_injected_line_count() {
  setup
  local marker="$TD/PWNED_PEEK"
  expect_refused "peek rejects an injected line count" "$marker" peek site "1; touch '$marker'; echo 2"
  teardown
}

test_history_rejects_injected_arguments() {
  setup
  local marker="$TD/PWNED_HISTORY"
  expect_refused "history rejects an injected line count" "$marker" history site "1'; touch '$marker'; echo '"
  expect_refused "history --all rejects an injected line count" "$marker" history --all "1'; touch '$marker'; echo '"
  expect_refused "history rejects an unsafe session name" "$marker" history "x'; touch '$marker'; echo '"
  teardown
}

test_login_rejects_injected_account() {
  setup
  local marker="$TD/PWNED_LOGIN"
  expect_refused "login rejects an injected account name" "$marker" login "work; touch '$marker'"
  teardown
}

test_model_commands_reject_injected_names() {
  setup
  local marker="$TD/PWNED_MODEL"
  expect_refused "pull rejects an injected Hugging Face model" "$marker" pull "org/model'; touch '$marker'; echo '"
  expect_refused "pull rejects an injected Ollama model" "$marker" pull "qwen; touch '$marker'"
  expect_refused "opencode-setup rejects an injected model" "$marker" opencode-setup --model "x'; touch '$marker'; echo '"
  teardown
}

test_vm_create_rejects_bad_numeric_flags() {
  setup
  local marker="$TD/PWNED_VM" out rc
  expect_refused "vm create rejects an injected --cpus" "$marker" vm create box --cpus "4; touch '$marker'"
  expect_refused "vm create rejects an injected --memory" "$marker" vm create box --memory "8; touch '$marker'"
  expect_refused "vm create rejects a zero --disk" "$marker" vm create box --disk 0
  out="$(gwm vm create box --cpus 2>&1)"; rc=$?
  case "$rc:$out" in *"vm create: --cpus needs a number"*) pass "vm create reports a missing flag value" ;; *) fail "vm create missing value (rc=$rc, out=$out)" ;; esac
  teardown
}

test_spawn_rejects_bad_engine_for_existing_session() {
  setup
  local marker="$TD/PWNED_SPAWN"
  expect_refused "spawn rejects an injected engine on an existing session" "$marker" spawn site --on me --engine "x'; touch '$marker'; echo '"
  teardown
}

test_discover_lists_tailscale_peers() {
  setup
  # discover prepends Homebrew to PATH, so shadow tailscale with an exported bash function.
  tailscale() { printf '%s\n' '{"Peer":{"a":{"DNSName":"x.ts.net.","OS":"macOS","Online":true},"b":{"DNSName":"y.ts.net.","OS":"linux","Online":false}}}'; }
  export -f tailscale
  local out; out="$(GWM_CONFIG="$TD" "$BIN" discover 2>/dev/null)"
  unset -f tailscale
  local ok=1
  grep -q 'x\.ts\.net.*Tailscale · macOS · online' <<<"$out" || ok=0
  grep -q 'y\.ts\.net.*Tailscale · linux · offline' <<<"$out" || ok=0
  if [ "$ok" = 1 ]; then pass "discover lists Tailscale peers (online and offline)"; else fail "discover output: $out"; fi
  teardown
}

test_history_archive_transcript_is_not_shell_expanded() {
  setup
  local marker="$TD/PWNED_ARCHIVE" home="$TD/home"
  mkdir -p "$home/.config/go-with-me/archive"
  cat > "$home/.config/go-with-me/archive/old-20260101-000000.json" <<EOF
{"name":"old","host":"me","engine":"claude","account":"default","folder":"~","title":"t","closed":"2026-01-01 00:00","session_id":"abc","transcript":"\$HOME/\$(touch '$marker')/x"}
EOF
  local out rc
  out="$(HOME="$home" GWM_CONFIG="$TD" GWM_QUIET=1 SHELL=/bin/bash "$BIN" history old 5 2>&1)"
  rc=$?
  if [ ! -e "$marker" ]; then pass "closed-session transcript path is not expanded by the remote shell"; else fail "archive transcript path executed a command (rc=$rc)"; fi
  teardown
}

for t in $(declare -F | awk '{print $3}' | grep '^test_'); do "$t"; done
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
