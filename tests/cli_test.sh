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

test_sync_push_matches_session_name_exactly() {
  local td home; td="$(mktemp -d)"; home="$td/home"
  mkdir -p "$home/.local/bin" "$home/.config/go-with-me" "$td/cfg"
  printf 'me   | me@127.0.0.1 | this machine\nbox  | me@box | test remote\n' > "$td/cfg/hosts.conf"
  # "api.v2" contains a regex dot; an earlier "apiXv2" row must not be picked up in its place.
  printf 'apiXv2 | other | claude | default | ~\napi.v2 | me | claude | default | ~\n' > "$td/cfg/sessions.conf"
  echo me > "$td/cfg/self"
  printf 'site | me | claude | default | ~\n' > "$home/.config/go-with-me/sessions.conf"
  # Fake ssh: run the piped remote script in a login shell against the temp HOME.
  printf '#!/bin/sh\nexec "$SHELL" -l -s\n' > "$home/.local/bin/ssh"; chmod +x "$home/.local/bin/ssh"
  local out rc remote="$home/.config/go-with-me/sessions.conf"
  out="$(HOME="$home" GWM_CONFIG="$td/cfg" GWM_QUIET=1 SHELL=/bin/bash PATH="$home/.local/bin:$PATH" "$BIN" sync --push 2>&1)"; rc=$?
  if [ "$rc" -eq 0 ] && grep -qxF 'api.v2 | me | claude | default | ~' "$remote" && [ "$(grep -c '^apiXv2' "$remote")" -eq 1 ]; then
    pass "sync --push pushes the line whose session name matches exactly"
  else
    fail "sync --push sent the wrong line (rc=$rc) remote=[$(tr '\n' ';' < "$remote" 2>/dev/null)] out=$out"
  fi
  rm -rf "$td"
}

test_vm_create_pushes_new_session_to_other_machines() {
  local td home; td="$(mktemp -d)"; home="$td/home"
  mkdir -p "$home/.local/bin" "$home/.config/go-with-me" "$td/cfg"
  printf 'me   | me@127.0.0.1 | this machine\nbox  | me@box | test remote\n' > "$td/cfg/hosts.conf"
  printf 'site | me | claude | default | ~\n' > "$td/cfg/sessions.conf"
  echo me > "$td/cfg/self"
  printf 'site | me | claude | default | ~\n' > "$home/.config/go-with-me/sessions.conf"
  # Fake ssh runs the remote script locally; fake limactl accepts every subcommand.
  printf '#!/bin/sh\nexec "$SHELL" -l -s\n' > "$home/.local/bin/ssh"
  printf '#!/bin/sh\nexit 0\n' > "$home/.local/bin/limactl"
  chmod +x "$home/.local/bin/ssh" "$home/.local/bin/limactl"
  local out rc remote="$home/.config/go-with-me/sessions.conf"
  out="$(HOME="$home" GWM_CONFIG="$td/cfg" GWM_QUIET=1 SHELL=/bin/bash PATH="$home/.local/bin:$PATH" "$BIN" vm create devbox --on box --cpus 2 --memory 4 --disk 20 2>&1)"; rc=$?
  if [ "$rc" -eq 0 ] && grep -qxF 'site | me | claude | default | ~' "$remote" && grep -q '^devbox[[:space:]]*|[[:space:]]*devbox[[:space:]]*|[[:space:]]*claude' "$remote"; then
    pass "vm create pushes the new session to the other machines"
  else
    fail "vm create did not push the new session (rc=$rc) remote=[$(tr '\n' ';' < "$remote" 2>/dev/null)] out=$out"
  fi
  rm -rf "$td"
}

test_demo_reuses_and_cleans_its_config_directory() {
  local td; td="$(mktemp -d)"; mkdir -p "$td/tmp"
  local before after_second after_kill
  TMPDIR="$td/tmp" GWM_QUIET=1 SHELL=/bin/bash "$BIN" demo status >/dev/null 2>&1
  before="$(find "$td/tmp" -maxdepth 1 -name 'go-with-me-demo.*' | wc -l | tr -d ' ')"
  TMPDIR="$td/tmp" GWM_QUIET=1 SHELL=/bin/bash "$BIN" demo status >/dev/null 2>&1
  after_second="$(find "$td/tmp" -maxdepth 1 -name 'go-with-me-demo.*' | wc -l | tr -d ' ')"
  TMPDIR="$td/tmp" GWM_QUIET=1 SHELL=/bin/bash "$BIN" demo kill >/dev/null 2>&1
  after_kill="$(find "$td/tmp" -maxdepth 1 -name 'go-with-me-demo.*' | wc -l | tr -d ' ')"
  if [ "$before" -eq 1 ] && [ "$after_second" -eq 1 ] && [ "$after_kill" -eq 0 ]; then
    pass "demo reuses one temp config directory and removes it on demo kill"
  else
    fail "demo temp dirs leaked (after first=$before, after second=$after_second, after kill=$after_kill)"
  fi
  rm -rf "$td"
}

test_on_flag_without_value_reports_a_clear_error() {
  setup
  local out rc
  out="$(gwm login default --on 2>&1)"; rc=$?
  case "$rc:$out" in *"--on needs a host name"*) pass "--on without a value gives a clear error" ;; *) fail "--on without a value (rc=$rc, out=$out)" ;; esac
  teardown
}

for t in $(declare -F | awk '{print $3}' | grep '^test_'); do "$t"; done
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
