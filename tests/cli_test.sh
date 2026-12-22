#!/usr/bin/env bash
# Regression tests for the go-with-me CLI. No network, no SSH and no real config:
# every test runs against a throwaway GWM_CONFIG and HOME where "me" is this machine.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="${GWM_TEST_BIN:-$ROOT/go-with-me}"   # override to run the suite against another build, e.g. a main checkout
REAL_HOME="$HOME"; REAL_TMPDIR="${TMPDIR:-/tmp}"
PASS=0
FAIL=0

pass() { echo "ok - $1"; PASS=$((PASS + 1)); }
fail() { echo "not ok - $1"; FAIL=$((FAIL + 1)); }

# Stubs so a test (or the unpatched CLI when running the suite against main) can never drive the
# real hub, Claude login, Ollama, or the network. Exported bash functions win over Homebrew binaries.
zellij() { return 0; }
claude() { return 0; }
ollama() { return 0; }
nc()     { return 1; }
dns-sd() { return 0; }
export -f zellij claude ollama nc dns-sd

setup() {
  TD="$(mktemp -d)"
  mkdir -p "$TD/home" "$TD/tmp"
  printf 'me   | me@127.0.0.1 | this machine\n' > "$TD/hosts.conf"
  printf 'site | me | claude | default | ~\n'   > "$TD/sessions.conf"
  echo me > "$TD/self"
  export HOME="$TD/home" TMPDIR="$TD/tmp"
}

teardown() { rm -rf "$TD"; export HOME="$REAL_HOME" TMPDIR="$REAL_TMPDIR"; }

gwm() { GWM_CONFIG="$TD" GWM_QUIET=1 SHELL=/bin/bash "$BIN" "$@" </dev/null; }

# Run a command that must be refused before anything reaches the shell.
# The marker is removed first so a marker left by an earlier assertion can't hide a failure.
expect_refused() {  # expect_refused <label> <marker> <expected error substring ("" = any)> <gwm args...>
  local label="$1" marker="$2" want="$3" out rc
  shift 3
  rm -f "$marker"
  out="$(gwm "$@" 2>&1)"
  rc=$?
  if [ "$rc" -eq 0 ] || [ -e "$marker" ]; then fail "$label (rc=$rc, marker=$([ -e "$marker" ] && echo present || echo absent), out=$out)"; return; fi
  if [ -n "$want" ] && [[ "$out" != *"$want"* ]]; then fail "$label (expected '$want' in error, got: $out)"; return; fi
  pass "$label"
}

test_peek_rejects_injected_line_count() {
  setup
  local marker="$TD/PWNED_PEEK"
  expect_refused "peek rejects an injected line count" "$marker" "lines must be a non-negative number" peek site "1; touch '$marker'; echo 2"
  teardown
}

test_history_rejects_injected_arguments() {
  setup
  local marker="$TD/PWNED_HISTORY" home="$TD/home"
  expect_refused "history rejects an injected line count" "$marker" "lines must be a non-negative number" history site "1'; touch '$marker'; echo '"
  expect_refused "history --all rejects an injected line count" "$marker" "lines must be a non-negative number" history --all "1'; touch '$marker'; echo '"

  # A hostile session name: give it an archive record so the old code would reach history_run,
  # and assert the name is refused before anything runs (the marker must stay absent).
  mkdir -p "$home/.config/go-with-me/archive"
  cat > "$home/.config/go-with-me/archive/x-20260101-000000.json" <<EOF
{"name":"x'; touch '$marker'; echo '","host":"me","engine":"claude","account":"default","folder":"~","title":"t","closed":"2026-01-01 00:00","session_id":"abc","transcript":"/tmp/none.jsonl"}
EOF
  local out rc; rm -f "$marker"
  out="$(cd "$TD" && HOME="$home" GWM_CONFIG="$TD" GWM_QUIET=1 SHELL=/bin/bash "$BIN" history "x'; touch '$marker'; echo '" 5 2>&1)"; rc=$?
  if [ "$rc" -ne 0 ] && [ ! -e "$marker" ] && [[ "$out" == *"unknown session"* ]]; then pass "history rejects an unsafe session name"
  else fail "history unsafe session name (rc=$rc, marker=$([ -e "$marker" ] && echo present || echo absent), out=$out)"; fi
  teardown
}

test_login_rejects_injected_account() {
  setup
  local marker="$TD/PWNED_LOGIN"
  expect_refused "login rejects an injected account name" "$marker" "account:" login "work; touch '$marker'"
  teardown
}

test_account_names_must_be_a_safe_directory() {
  setup
  local a out rc
  for a in . .. -; do
    out="$(gwm login "$a" 2>&1)"; rc=$?
    case "$rc:$out" in 0:*) fail "login accepted account '$a'" ;; *"account:"*) pass "login rejects account '$a'" ;; *) fail "login '$a' (rc=$rc, out=$out)" ;; esac
  done
  expect_refused "new rejects account '..'" "$TD/PWNED_ACCT" "account:" new extra --on me --engine claude --account .. --folder "~"
  # sessions.conf rows with "." or ".." accounts are skipped like any other invalid row.
  printf 'site | me | claude | .. | ~\nokay | me | claude | work.dev | ~\n' > "$TD/sessions.conf"
  out="$(GWM_CONFIG="$TD" SHELL=/bin/bash "$BIN" sessions 2>&1)"
  # The warning mentions "site" too, so look for a rendered table row, not just the word.
  if ! grep -q '^site ' <<<"$out" && grep -q '^okay ' <<<"$out" && [[ "$out" == *"skipping session 'site'"* ]]; then pass "sessions skips a '..' account and keeps normal dotted accounts"
  else fail "sessions account filtering: $out"; fi
  teardown
}

test_model_commands_reject_injected_names() {
  setup
  local marker="$TD/PWNED_MODEL"
  expect_refused "pull rejects an injected Hugging Face model" "$marker" "model name:" pull "org/model'; touch '$marker'; echo '"
  expect_refused "opencode-setup rejects an injected model" "$marker" "model name:" opencode-setup --model "x'; touch '$marker'; echo '"

  # The Ollama branch is only taken for names without "/", so keep the payload and marker
  # relative to the throwaway config dir — that way the old code really runs the payload there.
  local out rc; rm -f "$TD/PWNED_OLLAMA"
  out="$(cd "$TD" && GWM_CONFIG="$TD" GWM_QUIET=1 SHELL=/bin/bash "$BIN" pull "qwen; touch PWNED_OLLAMA" 2>&1)"; rc=$?
  if [ "$rc" -ne 0 ] && [ ! -e "$TD/PWNED_OLLAMA" ] && [[ "$out" == *"model name:"* ]]; then pass "pull rejects an injected Ollama model"
  else fail "pull rejects an injected Ollama model (rc=$rc, marker=$([ -e "$TD/PWNED_OLLAMA" ] && echo present || echo absent), out=$out)"; fi
  teardown
}

test_vm_create_rejects_bad_numeric_flags() {
  setup
  local marker="$TD/PWNED_VM"
  # Older code checks `has_cmd limactl` before parsing the flags; a fake limactl (exported bash
  # function, so it also wins over a real Homebrew limactl) makes sure the assertions exercise
  # the argument handling instead of passing because lima is not installed.
  limactl() { echo "fake limactl $*"; }
  export -f limactl
  expect_refused "vm create rejects an injected --cpus" "$marker" "vm create: --cpus must be a positive whole number" vm create box --cpus "4; touch '$marker'"
  expect_refused "vm create rejects an injected --memory" "$marker" "vm create: --memory must be a positive whole number" vm create box --memory "8; touch '$marker'"
  expect_refused "vm create rejects a zero --disk" "$marker" "vm create: --disk must be a positive whole number" vm create box --disk 0
  expect_refused "vm create reports a missing flag value" "$marker" "vm create: --cpus needs a number" vm create box --cpus
  unset -f limactl
  teardown
}

test_spawn_rejects_bad_engine_for_existing_session() {
  setup
  local marker="$TD/PWNED_SPAWN"
  expect_refused "spawn rejects an injected engine on an existing session" "$marker" "engine must be a program name" spawn site --on me --engine "x'; touch '$marker'; echo '"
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
  if [ "$rc" -eq 0 ] && [ ! -e "$marker" ] && [[ "$out" == *"[old] no Claude conversation found"* ]]; then
    pass "closed-session transcript path is not expanded by the remote shell (history.py ran)"
  else
    fail "archive transcript path test (rc=$rc, marker=$([ -e "$marker" ] && echo present || echo absent), out=$out)"
  fi
  teardown
}

test_resume_rejects_flag_like_conversation_id() {
  setup
  local home="$TD/home" out rc
  mkdir -p "$home/.config/go-with-me/archive"
  cat > "$home/.config/go-with-me/archive/old-20260101-000000.json" <<'EOF'
{"name":"old","host":"me","engine":"claude","account":"default","folder":"~","title":"t","closed":"2026-01-01 00:00","session_id":"--dangerously-skip-permissions","transcript":"/tmp/none.jsonl"}
EOF
  out="$(HOME="$home" GWM_CONFIG="$TD" GWM_QUIET=1 SHELL=/bin/bash "$BIN" resume old 2>&1)"; rc=$?
  if [ "$rc" -ne 0 ] && [[ "$out" == *"bad conversation id"* ]]; then pass "resume rejects a conversation id that looks like a flag"; else fail "resume sid validation (rc=$rc, out=$out)"; fi
  if ! grep -q '^old ' "$TD/sessions.conf"; then pass "resume with a bad conversation id does not create the session"; else fail "resume created the session despite a bad conversation id"; fi
  teardown
}

test_sync_push_matches_session_name_exactly() {
  local td home; td="$(mktemp -d)"; home="$td/home"
  mkdir -p "$home/.config/go-with-me" "$td/cfg"
  printf 'me   | me@127.0.0.1 | this machine\nbox  | me@box | test remote\n' > "$td/cfg/hosts.conf"
  # "api.v2" contains a regex dot; an earlier "apiXv2" row must not be picked up in its place.
  printf 'apiXv2 | other | claude | default | ~\napi.v2 | me | claude | default | ~\n' > "$td/cfg/sessions.conf"
  echo me > "$td/cfg/self"
  printf 'site | me | claude | default | ~\n' > "$home/.config/go-with-me/sessions.conf"
  # Fake ssh as an exported bash function: gwm prepends Homebrew to PATH, so a fake script in a
  # temp bin dir would be shadowed by a real /opt/homebrew/bin/ssh. It runs the piped remote
  # script in a login shell against the temp HOME.
  ssh() { exec "$SHELL" -l -s; }
  export -f ssh
  local out rc remote="$home/.config/go-with-me/sessions.conf"
  out="$(HOME="$home" GWM_CONFIG="$td/cfg" GWM_QUIET=1 SHELL=/bin/bash "$BIN" sync --push 2>&1)"; rc=$?
  unset -f ssh
  if [ "$rc" -eq 0 ] && grep -qxF 'api.v2 | me | claude | default | ~' "$remote" && [ "$(grep -c '^apiXv2' "$remote")" -eq 1 ]; then
    pass "sync --push pushes the line whose session name matches exactly"
  else
    fail "sync --push sent the wrong line (rc=$rc) remote=[$(tr '\n' ';' < "$remote" 2>/dev/null)] out=$out"
  fi
  rm -rf "$td"
}

test_vm_create_pushes_new_session_to_other_machines() {
  local td home; td="$(mktemp -d)"; home="$td/home"
  mkdir -p "$home/.config/go-with-me" "$td/cfg"
  printf 'me   | me@127.0.0.1 | this machine\nbox  | me@box | test remote\n' > "$td/cfg/hosts.conf"
  printf 'site | me | claude | default | ~\n' > "$td/cfg/sessions.conf"
  echo me > "$td/cfg/self"
  printf 'site | me | claude | default | ~\n' > "$home/.config/go-with-me/sessions.conf"
  cp "$td/cfg/hosts.conf" "$home/.config/go-with-me/hosts.conf"
  # Exported bash functions (not PATH scripts) so they win over Homebrew's bin dir: fake ssh
  # runs the remote script locally against the temp HOME, fake limactl accepts every subcommand.
  ssh() { exec "$SHELL" -l -s; }
  limactl() { :; }
  export -f ssh limactl
  local out rc remote="$home/.config/go-with-me/sessions.conf"
  out="$(HOME="$home" GWM_CONFIG="$td/cfg" GWM_QUIET=1 SHELL=/bin/bash "$BIN" vm create devbox --on box --cpus 2 --memory 4 --disk 20 2>&1)"; rc=$?
  unset -f ssh limactl
  local rhosts="$home/.config/go-with-me/hosts.conf"
  if [ "$rc" -eq 0 ] && grep -qxF 'site | me | claude | default | ~' "$remote" && grep -q '^devbox[[:space:]]*|[[:space:]]*devbox[[:space:]]*|[[:space:]]*claude' "$remote" \
     && grep -q '^devbox[[:space:]]*|[[:space:]]*vm:box/devbox[[:space:]]*|' "$rhosts"; then
    pass "vm create pushes the new host and session rows to the other machines"
  else
    fail "vm create did not push the new rows (rc=$rc) remote_sessions=[$(tr '\n' ';' < "$remote" 2>/dev/null)] remote_hosts=[$(tr '\n' ';' < "$rhosts" 2>/dev/null)] out=$out"
  fi
  rm -rf "$td"
}

test_vm_delete_removes_vm_rows_from_other_machines() {
  local td home; td="$(mktemp -d)"; home="$td/home"
  mkdir -p "$home/.config/go-with-me" "$td/cfg"
  printf 'me     | me@127.0.0.1 | this machine\nbox    | me@box | test remote\ndevbox | vm:box/devbox | Linux VM on box (2 CPU, 4GB)\n' > "$td/cfg/hosts.conf"
  printf 'site   | me | claude | default | ~\ndevbox | devbox | claude | default | ~\nkeep   | me | claude | default | ~\n' > "$td/cfg/sessions.conf"
  echo me > "$td/cfg/self"
  cp "$td/cfg/hosts.conf" "$home/.config/go-with-me/hosts.conf"
  cp "$td/cfg/sessions.conf" "$home/.config/go-with-me/sessions.conf"
  ssh() { exec "$SHELL" -l -s; }
  limactl() { :; }
  export -f ssh limactl
  local out rc remote_s="$home/.config/go-with-me/sessions.conf" remote_h="$home/.config/go-with-me/hosts.conf"
  out="$(HOME="$home" GWM_CONFIG="$td/cfg" GWM_QUIET=1 SHELL=/bin/bash "$BIN" vm delete devbox --yes 2>&1)"; rc=$?
  unset -f ssh limactl
  if [ "$rc" -eq 0 ] && ! grep -q '^devbox[[:space:]]*|' "$remote_s" && ! grep -q '^devbox[[:space:]]*|' "$remote_h" \
     && grep -q '^site[[:space:]]*|' "$remote_s" && grep -q '^keep[[:space:]]*|' "$remote_s" \
     && ! grep -q '^devbox[[:space:]]*|' "$td/cfg/sessions.conf" && ! grep -q '^devbox[[:space:]]*|' "$td/cfg/hosts.conf"; then
    pass "vm delete removes the VM's host and session rows from other machines too"
  else
    fail "vm delete left rows behind (rc=$rc) remote_sessions=[$(tr '\n' ';' < "$remote_s" 2>/dev/null)] remote_hosts=[$(tr '\n' ';' < "$remote_h" 2>/dev/null)] out=$out"
  fi
  rm -rf "$td"
}

test_add_rejects_ssh_option_injection() {
  setup
  local out rc
  out="$(gwm add box --via ssh --address 127.0.0.1 --user '-oProxyCommand=echo pwned' 2>&1)"; rc=$?
  if [ "$rc" -ne 0 ] && [[ "$out" == *"user:"* ]]; then pass "add rejects a username that looks like an ssh option"; else fail "add hostile --user (rc=$rc, out=$out)"; fi
  out="$(gwm add box --via ssh --address '-F/tmp/sshcfg' 2>&1)"; rc=$?
  if [ "$rc" -ne 0 ] && [[ "$out" == *"address:"* ]]; then pass "add rejects an address that looks like an ssh option"; else fail "add hostile --address (rc=$rc, out=$out)"; fi
  # hosts.conf rows whose target could be parsed by ssh as an option are skipped.
  printf 'me   | me@127.0.0.1 | this machine\nbad1 | -F.sshcfg | x\nbad2 | -oProxyCommand=x@host | x\nbad3 | user@-host | x\nok2  | alice@box.local | x\n' > "$TD/hosts.conf"
  out="$(GWM_CONFIG="$TD" GWM_QUIET=1 SHELL=/bin/bash "$BIN" hosts 2>&1)"
  if ! grep -q '^bad' <<<"$out" && grep -q '^ok2 ' <<<"$out" && grep -q '^me ' <<<"$out"; then pass "hosts skips targets that start with '-'"; else fail "hosts target filtering: $out"; fi
  teardown
}

test_ssh_calls_pass_end_of_options() {
  setup
  export TD
  printf 'me   | me@127.0.0.1 | this machine\nbox  | alice@box.local | test remote\n' > "$TD/hosts.conf"
  printf 'site | me | claude | default | ~\nrsite | box | claude | default | ~\n' > "$TD/sessions.conf"
  local after_dash
  after_dash() { [ -f "$1" ] && [ "$(grep -A1 -x -- '--' "$1" | tail -1)" = "alice@box.local" ]; }

  # run_script (models)
  ssh() { printf '%s\n' "$@" > "$TD/ssh_args"; }
  export -f ssh
  gwm models --on box >/dev/null 2>&1
  if after_dash "$TD/ssh_args"; then pass "remote run_script ssh calls pass -- before the saved target"
  else fail "run_script ssh args were: [$(tr '\n' ' ' < "$TD/ssh_args" 2>/dev/null)]"; fi

  # run_tty (login)
  ssh() { printf '%s\n' "$@" > "$TD/ssh_args_tty"; }
  export -f ssh
  gwm login default --on box >/dev/null 2>&1
  if after_dash "$TD/ssh_args_tty"; then pass "run_tty ssh calls pass -- before the saved target"
  else fail "run_tty ssh args were: [$(tr '\n' ' ' < "$TD/ssh_args_tty" 2>/dev/null)]"; fi

  # pipe_host (share local file)
  printf 'hello\n' > "$TD/file.txt"
  ssh() { printf '%s\n' "$@" > "$TD/ssh_args_pipe"; cat >/dev/null; }
  export -f ssh
  gwm share "$TD/file.txt" rsite --no-type >/dev/null 2>&1
  if after_dash "$TD/ssh_args_pipe"; then pass "pipe_host ssh calls pass -- before the saved target"
  else fail "pipe_host ssh args were: [$(tr '\n' ' ' < "$TD/ssh_args_pipe" 2>/dev/null)]"; fi
  unset -f ssh
  teardown
}

test_chrome_tunnel_ssh_passes_end_of_options() {
  setup
  export TD
  printf 'me   | me@127.0.0.1 | this machine\nbox  | alice@box.local | test remote\n' > "$TD/hosts.conf"
  ssh() { printf '%s\n' "$@" > "$TD/ssh_args_tunnel"; }
  # Report the browser up only once, so _chrome-tunnel runs one ssh attempt and exits.
  curl() {
    if [ ! -e "$TD/curl_once" ]; then : > "$TD/curl_once"; printf '"Browser"\n'; return 0; fi
    return 1
  }
  export -f ssh curl
  gwm _chrome-tunnel box >/dev/null 2>&1
  unset -f ssh curl
  local f="$TD/ssh_args_tunnel"
  if [ -f "$f" ] && [ "$(grep -A1 -x -- '--' "$f" | tail -1)" = "alice@box.local" ]; then
    pass "chrome tunnel ssh calls pass -- before the saved target"
  else
    fail "tunnel ssh args were: [$(tr '\n' ' ' < "$f" 2>/dev/null)]"
  fi
  teardown
}

test_spawn_prompt_is_passed_after_end_of_options() {
  setup
  export TD
  tmux() { printf '%s\n' "$*" >> "$TD/tmux_calls"; [ "$1" = has-session ] && echo GWM_UP; return 0; }
  export -f tmux
  local out rc
  out="$(gwm spawn x --on me --prompt '--dangerously-skip-permissions' 2>&1)"; rc=$?
  unset -f tmux
  if [ "$rc" -eq 0 ] && grep -qF 'claude -- ' "$TD/tmux_calls"; then
    pass "spawn passes the claude prompt after --"
  else
    fail "spawn claude prompt (rc=$rc, calls=[$(tr '\n' ';' < "$TD/tmux_calls" 2>/dev/null)] out=$out)"
  fi
  teardown
}

test_vm_names_and_yes_flag_are_parsed_safely() {
  setup
  export TD
  limactl() { printf '%s\n' "$*" >> "$TD/limactl_calls"; return 0; }
  export -f limactl
  local out rc
  out="$(gwm vm delete --yes box 2>&1)"; rc=$?
  if [ "$rc" -eq 0 ] && grep -qxF 'delete --force box' "$TD/limactl_calls"; then
    pass "vm delete --yes targets the named VM, not --yes"
  else
    fail "vm delete parsing (rc=$rc, calls=[$(tr '\n' ';' < "$TD/limactl_calls" 2>/dev/null)] out=$out)"
  fi
  out="$(gwm vm delete --yes -bad 2>&1)"; rc=$?
  if [ "$rc" -ne 0 ] && [[ "$out" == *"VM name:"* ]]; then pass "vm delete rejects a name that starts with '-'"; else fail "vm delete -bad (rc=$rc, out=$out)"; fi
  out="$(gwm vm create -bad --on me 2>&1)"; rc=$?
  if [ "$rc" -ne 0 ] && [[ "$out" == *"VM name:"* ]]; then pass "vm create rejects a name that starts with '-'"; else fail "vm create -bad (rc=$rc, out=$out)"; fi
  unset -f limactl
  teardown
}

test_send_uses_a_unique_tmux_buffer_per_call() {
  setup
  export TD
  tmux() { printf '%s\n' "$*" >> "$TD/tmux_calls"; return 0; }
  export -f tmux
  gwm send site "one" >/dev/null 2>&1
  gwm send site "two" >/dev/null 2>&1
  printf 'x\n' > "$TD/f.txt"
  gwm share "$TD/f.txt" site >/dev/null 2>&1 || true   # deliver → type_into
  unset -f tmux
  local buffers; buffers="$(awk '{for(i=1;i<=NF;i++) if($i=="-b") print $(i+1)}' "$TD/tmux_calls" | sort -u)"
  if [ "$(awk '{for(i=1;i<=NF;i++) if($i=="-b") c++} END{print c+0}' "$TD/tmux_calls")" -ge 3 ] && [ "$(wc -l <<<"$buffers" | tr -d ' ')" -ge 3 ] \
     && ! grep -qxE 'gwm|gwmfile' <<<"$buffers"; then
    pass "send and type-into use a unique tmux buffer each time"
  else
    fail "tmux buffer names were not unique: [$(tr '\n' ' ' <<<"$buffers")] calls=[$(tr '\n' ';' < "$TD/tmux_calls" 2>/dev/null)]"
  fi
  teardown
}

test_config_writes_wait_for_the_lock() {
  setup
  local run=("env" "GWM_CONFIG=$TD" "GWM_QUIET=1" "GWM_NO_TAB=1" "SHELL=/bin/bash" "$BIN")
  # Hold the same flock a writer takes, from a separate process.
  ( exec 9>"$TD/sessions.conf.lock"; python3 -c 'import fcntl; fcntl.flock(9, fcntl.LOCK_EX)'; : > "$TD/lock-held"; sleep 2 ) &
  local holder=$! i=0
  while [ ! -e "$TD/lock-held" ] && [ "$i" -lt 100 ]; do sleep 0.05; i=$((i+1)); done
  "${run[@]}" new locked --on me --engine shell --account - --folder "~" >/dev/null 2>&1 &
  local pid=$! blocked=0
  sleep 0.6
  grep -q '^locked[[:space:]]*|' "$TD/sessions.conf" || blocked=1
  wait "$holder"; wait "$pid"
  if [ "$blocked" = 1 ] && grep -q '^locked[[:space:]]*|' "$TD/sessions.conf"; then pass "a config write waits for the lock, then completes"
  else fail "config write did not respect the lock (blocked=$blocked, sessions=[$(tr '\n' ';' < "$TD/sessions.conf")])"; fi
  # A lock file left behind by a dead writer must not block: flock is released when the process exits.
  : > "$TD/sessions.conf.lock"
  "${run[@]}" new left-over --on me --engine shell --account - --folder "~" >/dev/null 2>&1
  if grep -q '^left-over[[:space:]]*|' "$TD/sessions.conf"; then pass "a leftover lock file doesn't block the next writer"; else fail "leftover lock blocked the write"; fi
  teardown
}

test_session_metadata_sidecar() {
  setup
  gwm new meta-sess --on me --engine claude --account default --folder "~" --context proj >/dev/null 2>&1
  if [ -f "$TD/sessions.meta" ] && grep -q '^meta-sess[[:space:]]*|[[:space:]]*proj[[:space:]]*|' "$TD/sessions.meta"; then
    pass "new --context writes the sidecar metadata"
  else
    fail "no context row in sessions.meta: [$(tr '\n' ';' < "$TD/sessions.meta" 2>/dev/null)]"
  fi
  if [ "$(awk -F'|' '/^meta-sess/{print NF}' "$TD/sessions.conf")" = 5 ]; then pass "sessions.conf stays at five columns"; else fail "sessions.conf gained columns"; fi
  tmux() { return 0; }   # never touch the real tmux server
  export -f tmux
  gwm close meta-sess --yes >/dev/null 2>&1
  unset -f tmux
  if ! grep -q '^meta-sess' "$TD/sessions.meta" 2>/dev/null; then pass "close removes the session's metadata"; else fail "metadata survived close"; fi
  teardown
}

test_meta_syncs_with_update_to_other_machines() {
  local td home; td="$(mktemp -d)"; home="$td/home"
  mkdir -p "$home/.config/go-with-me" "$td/cfg"
  printf 'me   | me@127.0.0.1 | this machine\nbox  | me@box | test remote\n' > "$td/cfg/hosts.conf"
  printf 's1 | me | claude | default | ~\n' > "$td/cfg/sessions.conf"
  printf 's1 | proj | - | -\ns2 | | studio | ~/work\n' > "$td/cfg/sessions.meta"   # s2: empty context column
  echo me > "$td/cfg/self"
  printf 's1 | me | claude | default | ~\n' > "$home/.config/go-with-me/sessions.conf"
  ssh() { exec "$SHELL" -l -s; }
  export -f ssh
  local remote="$home/.config/go-with-me/sessions.meta"
  # A machine set up before this feature has no sessions.meta: the push must create it.
  HOME="$home" GWM_CONFIG="$td/cfg" GWM_QUIET=1 SHELL=/bin/bash "$BIN" sync --push >/dev/null 2>&1
  if grep -q '^s1[[:space:]]*|[[:space:]]*proj' "$remote" 2>/dev/null; then pass "sync --push creates sessions.meta on a machine that lacks it"
  else fail "sessions.meta not created: [$(tr '\n' ';' < "$remote" 2>/dev/null)]"; fi
  if grep -q '^s2[[:space:]]*|[[:space:]]*main[[:space:]]*|[[:space:]]*studio[[:space:]]*|[[:space:]]*~/work' "$remote"; then pass "an empty metadata column keeps the later columns in place"
  else fail "metadata columns shifted: [$(grep '^s2' "$remote")]"; fi
  # A later change updates the row in place and keeps unrelated rows.
  printf 's1 | proj2 | - | -\n' > "$td/cfg/sessions.meta"
  printf 'keep | main | - | -\n' >> "$remote"
  HOME="$home" GWM_CONFIG="$td/cfg" GWM_QUIET=1 SHELL=/bin/bash "$BIN" sync --push >/dev/null 2>&1
  unset -f ssh
  if grep -q '^s1[[:space:]]*|[[:space:]]*proj2' "$remote" && [ "$(grep -c '^s1' "$remote")" = 1 ] && grep -q '^keep' "$remote"; then
    pass "sync --push updates a machine's metadata row without duplicating it"
  else
    fail "metadata sync: [$(tr '\n' ';' < "$remote" 2>/dev/null)]"
  fi
  rm -rf "$td"
}

test_archive_keeps_context_metadata() {
  setup
  gwm new arch-sess --on me --engine claude --account default --folder "~" --context proj >/dev/null 2>&1
  printf 'arch-sess | proj | studio | ~/work\n' > "$TD/sessions.meta"   # machine and extra folders too
  tmux() { [ "$1" = has-session ] && echo GWM_UP; return 0; }
  export -f tmux
  gwm close arch-sess --yes >/dev/null 2>&1
  unset -f tmux
  local rec; rec="$(cat "$TD/home/.config/go-with-me/archive"/arch-sess-*.json 2>/dev/null)"
  if grep -q '"context": "proj"' <<<"$rec" && grep -q '"default_machine": "studio"' <<<"$rec" && grep -q '"extra_dirs": "~/work"' <<<"$rec"; then
    pass "archive records keep context, machine and extra folders"
  else fail "archive record: $rec"; fi
  tmux() { [ "$1" = has-session ] && echo GWM_UP; return 0; }
  export -f tmux
  gwm resume arch-sess >/dev/null 2>&1
  unset -f tmux
  if grep -q '^arch-sess[[:space:]]*|[[:space:]]*proj[[:space:]]*|[[:space:]]*studio[[:space:]]*|[[:space:]]*~/work' "$TD/sessions.meta"; then
    pass "resume restores context, machine and extra folders"
  else fail "resume metadata: [$(tr '\n' ';' < "$TD/sessions.meta")]"; fi
  # A tampered record must be refused before it creates a session anywhere.
  printf '%s\n' '{"name":"evil","host":"me","engine":"claude","account":"default","folder":"~","title":"t","closed":"2026-01-01 00:00","session_id":"","transcript":"","context":"bad ctx","default_machine":"-","extra_dirs":"-"}' \
    > "$TD/home/.config/go-with-me/archive/evil-20260101-000000.json"
  gwm resume evil >/dev/null 2>&1
  if ! grep -q '^evil[[:space:]]*|' "$TD/sessions.conf"; then pass "resume refuses invalid metadata before creating the session"; else fail "resume created a session from an invalid record"; fi
  # Null metadata from an old/hand-edited record must not become the literal string "None".
  printf '%s\n' '{"name":"nullrec","host":"me","engine":"claude","account":"default","folder":"~","title":"t","closed":"2026-01-01 00:00","session_id":"","transcript":"","context":null,"default_machine":null,"extra_dirs":null}' \
    > "$TD/home/.config/go-with-me/archive/nullrec-20260101-000000.json"
  tmux() { [ "$1" = has-session ] && echo GWM_UP; return 0; }
  export -f tmux
  gwm resume nullrec >/dev/null 2>&1
  unset -f tmux
  if grep -q '^nullrec[[:space:]]*|' "$TD/sessions.conf" && ! grep -q 'None' "$TD/sessions.meta"; then
    pass "null archived metadata is treated as unset"
  else fail "null metadata: sessions=[$(grep '^nullrec' "$TD/sessions.conf")] meta=[$(tr '\n' ';' < "$TD/sessions.meta")]"; fi
  teardown
}

test_history_uses_the_live_process_transcript() {
  setup
  local proj="$TD/proj" cfg="$TD/home/.claude" bin="$TD/home/.local/bin"
  mkdir -p "$proj" "$cfg" "$bin"
  local slug rproj rcfg; slug="$(python3 -c 'import os,re,sys; print(re.sub(r"[^A-Za-z0-9]","-",os.path.realpath(sys.argv[1])))' "$proj")"
  rproj="$(cd "$proj" && pwd -P)"; rcfg="$(cd "$cfg" && pwd -P)"
  mkdir -p "$cfg/projects/$slug/subagents"
  printf '{"type":"user","message":{"content":"WANTED MESSAGE"}}\n' > "$cfg/projects/$slug/wanted.jsonl"
  printf '{"type":"user","message":{"content":"OTHER MESSAGE"}}\n' > "$cfg/projects/$slug/other.jsonl"
  printf '{"type":"user","message":{"content":"HISTORY DECOY"}}\n' > "$cfg/history.jsonl"
  printf '{"type":"user","message":{"content":"SUBAGENT DECOY"}}\n' > "$cfg/projects/$slug/subagents/agent-1.jsonl"
  touch -t 202001010000 "$cfg/projects/$slug/wanted.jsonl"   # the newest-file fallback would pick other.jsonl
  cat > "$bin/tmux" <<EOF
#!/bin/bash
case "\$1" in
  display) case "\$*" in *pane_current_path*) echo "$rproj" ;; *session_created*) echo 1 ;; *) echo 100 ;; esac ;;
  show-environment) echo "CLAUDE_CONFIG_DIR=$cfg" ;;
esac
EOF
  # PID 999999 is not this test's process, so Linux's /proc fallback stays out of the way.
  printf '#!/bin/bash\necho "999999 100 claude"\n' > "$bin/ps"
  # Realistic lsof -Ffn output: field type f, then name n. txt comes first, and only cwd and the
  # project's wanted.jsonl are real targets (history.jsonl and the subagent file must be ignored).
  cat > "$bin/lsof" <<EOF
#!/bin/bash
printf 'p999999\nftxt\nn/usr/local/bin/claude\nfcwd\nn%s\nf6\nn%s/history.jsonl\nf7\nn%s/projects/%s/subagents/agent-1.jsonl\nf8\nn%s/projects/%s/wanted.jsonl\n' "$rproj" "$rcfg" "$rcfg" "$slug" "$rcfg" "$slug"
EOF
  chmod +x "$bin/tmux" "$bin/ps" "$bin/lsof"
  printf 'site | me | claude | default | %s\n' "$proj" > "$TD/sessions.conf"
  local out; out="$(gwm history site 5 2>&1)"
  if [[ "$out" == *"WANTED MESSAGE"* ]] && [[ "$out" != *"OTHER MESSAGE"* ]] && [[ "$out" != *"DECOY"* ]] && [[ "$out" == *"$rproj"* ]]; then
    pass "history follows the transcript the live claude process has open"
  else
    fail "history picked the wrong transcript or folder: $out"
  fi
  teardown
}

test_paste_failure_deletes_the_tmux_buffer() {
  setup
  export TD
  tmux() { printf '%s\n' "$*" >> "$TD/tmux_calls"; case "$*" in *paste-buffer*) return 1 ;; esac; return 0; }
  export -f tmux
  gwm send site "x" >/dev/null 2>&1
  printf 'x\n' > "$TD/f.txt"
  gwm share "$TD/f.txt" site >/dev/null 2>&1 || true
  unset -f tmux
  local loaded deleted
  loaded="$(awk '/load-buffer/{for(i=1;i<=NF;i++) if($i=="-b") print $(i+1)}' "$TD/tmux_calls" | sort)"
  deleted="$(awk '/delete-buffer/{for(i=1;i<=NF;i++) if($i=="-b") print $(i+1)}' "$TD/tmux_calls" | sort)"
  if [ -n "$loaded" ] && [ "$loaded" = "$deleted" ] && [ "$(wc -l <<<"$loaded" | tr -d ' ')" -ge 2 ]; then
    pass "a failed paste deletes the buffer it loaded"
  else
    fail "buffers leaked (loaded=[$(tr '\n' ' ' <<<"$loaded")] deleted=[$(tr '\n' ' ' <<<"$deleted")])"
  fi
  teardown
}

test_append_keeps_a_last_row_without_newline() {
  setup
  printf 'site | me | claude | default | ~' > "$TD/sessions.conf"   # no trailing newline
  gwm new extra --on me --engine shell --account - --folder "~" >/dev/null 2>&1
  if [ "$(awk -F'|' '/^site/{print NF}' "$TD/sessions.conf")" = 5 ] && grep -q '^extra[[:space:]]*|' "$TD/sessions.conf" \
     && [ "$(grep -c '|' "$TD/sessions.conf")" = 2 ]; then
    pass "appending keeps a last row that had no trailing newline"
  else
    fail "last row corrupted: [$(tr '\n' ';' < "$TD/sessions.conf")]"
  fi
  teardown
}

test_demo_refuses_commands_that_touch_real_machines() {
  local td; td="$(mktemp -d)"; mkdir -p "$td/tmp" "$td/home"
  local out rc cmd
  for cmd in "pull qwen" "login work" "web token" "add box --via ssh --address 127.0.0.1 --user me --yes"; do
    out="$(HOME="$td/home" TMPDIR="$td/tmp" GWM_QUIET=1 SHELL=/bin/bash "$BIN" demo $cmd 2>&1)"; rc=$?
    if [ "$rc" -ne 0 ] && [[ "$out" == *"demo only supports"* ]]; then pass "demo refuses: $cmd"; else fail "demo allowed: $cmd (rc=$rc, out=$out)"; fi
  done
  out="$(HOME="$td/home" TMPDIR="$td/tmp" GWM_QUIET=1 SHELL=/bin/bash "$BIN" demo sessions 2>&1)"; rc=$?
  if [ "$rc" -eq 0 ] && [[ "$out" == *"landing-page"* ]]; then pass "demo sessions still works on the demo data"; else fail "demo sessions (rc=$rc, out=$out)"; fi
  out="$(HOME="$td/home" TMPDIR="$td/tmp" GWM_QUIET=1 SHELL=/bin/bash "$BIN" demo status 2>&1)"; rc=$?
  if [ "$rc" -eq 0 ] && [[ "$out" == *"studio"* ]]; then pass "demo status still passes through to the pretend machines"; else fail "demo status (rc=$rc, out=$out)"; fi
  rm -rf "$td"
}

test_demo_reuses_and_cleans_its_config_directory() {
  local td; td="$(mktemp -d)"; mkdir -p "$td/tmp" "$td/home"
  local before after_second after_kill
  HOME="$td/home" TMPDIR="$td/tmp" GWM_QUIET=1 SHELL=/bin/bash "$BIN" demo status >/dev/null 2>&1
  before="$(find "$td/tmp" -maxdepth 1 -name 'go-with-me-demo.*' | wc -l | tr -d ' ')"
  HOME="$td/home" TMPDIR="$td/tmp" GWM_QUIET=1 SHELL=/bin/bash "$BIN" demo status >/dev/null 2>&1
  after_second="$(find "$td/tmp" -maxdepth 1 -name 'go-with-me-demo.*' | wc -l | tr -d ' ')"
  HOME="$td/home" TMPDIR="$td/tmp" GWM_QUIET=1 SHELL=/bin/bash "$BIN" demo kill >/dev/null 2>&1
  after_kill="$(find "$td/tmp" -maxdepth 1 -name 'go-with-me-demo.*' | wc -l | tr -d ' ')"
  if [ "$before" -eq 1 ] && [ "$after_second" -eq 1 ] && [ "$after_kill" -eq 0 ]; then
    pass "demo reuses one temp config directory and removes it on demo kill"
  else
    fail "demo temp dirs leaked (after first=$before, after second=$after_second, after kill=$after_kill)"
  fi
  rm -rf "$td"
}

test_missing_flag_values_report_clear_errors() {
  setup
  local out rc
  out="$(gwm opencode-setup --model 2>&1)"; rc=$?
  if [ "$rc" -ne 0 ] && [[ "$out" == *"opencode-setup: --model needs a model name"* ]]; then pass "opencode-setup --model without a value gives a clear error"; else fail "opencode-setup --model missing value (rc=$rc, out=$out)"; fi
  for flag in --on --engine --account --folder --prompt; do
    out="$(gwm spawn site --on me "$flag" 2>&1)"; rc=$?
    if [ "$rc" -ne 0 ] && [[ "$out" == *"spawn: $flag needs a value"* ]]; then pass "spawn $flag without a value gives a clear error"; else fail "spawn $flag missing value (rc=$rc, out=$out)"; fi
  done
  for flag in --on --engine --account --folder --user --context; do
    out="$(gwm new site "$flag" 2>&1)"; rc=$?
    if [ "$rc" -ne 0 ] && [[ "$out" == *"new: $flag needs a value"* ]]; then pass "new $flag without a value gives a clear error"; else fail "new $flag missing value (rc=$rc, out=$out)"; fi
  done
  for flag in --address --user --role --via; do
    out="$(gwm add box "$flag" 2>&1)"; rc=$?
    if [ "$rc" -ne 0 ] && [[ "$out" == *"add: $flag needs a value"* ]]; then pass "add $flag without a value gives a clear error"; else fail "add $flag missing value (rc=$rc, out=$out)"; fi
  done
  for cmd in _chrome-tunnel _startcmd; do
    out="$(gwm "$cmd" 2>&1)"; rc=$?
    if [ "$rc" -ne 0 ] && [[ "$out" == *"usage: gwm $cmd"* ]]; then pass "$cmd without an argument gives a usage error"; else fail "$cmd missing argument (rc=$rc, out=$out)"; fi
  done
  teardown
}

test_on_flag_without_value_reports_a_clear_error() {
  setup
  local out rc
  out="$(gwm login default --on 2>&1)"; rc=$?
  if [ "$rc" -ne 0 ] && [[ "$out" == *"--on needs a host name"* ]]; then pass "--on without a value gives a clear error"; else fail "--on without a value (rc=$rc, out=$out)"; fi
  teardown
}

for t in $(declare -F | awk '{print $3}' | grep '^test_'); do "$t"; done
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
