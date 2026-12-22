# Review hardening — reading guide for agents

This PR is a **collection of commits**, not one change. Each commit fixes one finding from the
code review of `go-with-me`, carries its own regression tests, and explains itself in its commit
message. **Do not squash it.** Review, revert, or cherry-pick it one commit at a time.

Commits 1–19 are the original review findings, ordered by severity — **High** (security) →
**Medium** (bugs / desktop safety) → **Low** → **Nit** — and within a phase by file so a reader can
follow one subsystem at a time. Their messages start with:

```
Review finding (<High|Medium|Low|Nit>): <what was wrong>
```

followed by why it matters and what changed. When a commit fixes a security issue, the first
paragraph names the command and the argument that could escape into a remote shell.

Commits 20 and 30 are reading-guide updates. Commits 21–29 are follow-up fixes from two Gemini
review rounds on this stack itself (`From the first|second Gemini review round (finding N): …`).
Commits 31–39 are follow-up fixes from a Claude review of the stack (`From the Claude review
(finding H1|M1|M2|M3|L1…L5): …`). Commit 40 corrects this guide and records the four earlier
commit messages that were reworded to remove literal `\n\n` text and an inaccurate alias claim.
Each body names the concrete exploit or failure and says how it was verified.

## How to read a commit

```bash
git log --reverse --oneline main..fix/review-hardening    # the stack, oldest first
git show <sha>                                            # message + full diff for one finding
git show <sha> --stat                                     # files touched
```

Do not try to review the branch as a single `git diff main...HEAD`; the table below is the map.
For any commit you can run its tests at that commit (see [Verifying a commit](#verifying-a-commit)).

## The commits

Short SHAs are from the branch as pushed; if the branch was rebased, match on the subject.

| # | Phase | Commit | Area | Finding fixed |
|---|-------|--------|------|---------------|
| 1 | High | `ed919fc` | CLI · `peek` | `gwm peek <session> [lines]` pasted the line count into the remote shell (`-S -$k`). Validate as `^[0-9]+$`. Adds `tests/cli_test.sh`, the throwaway-config regression harness. |
| 2 | High | `35c67b0` | CLI · `history` | Line count was single-quoted into the remote script and the session name was used unchecked for archived sessions. Validate both (`^[0-9]+$`, `NAME_RE`). |
| 3 | High | `c730c2b` | CLI · `login` | Account label was unquoted in the remote `mkdir`/`CLAUDE_CONFIG_DIR` command. Require `NAME_RE`. |
| 4 | High | `7b1aae1` | CLI · `pull`, `opencode-setup` | Model names were interpolated into single-quoted remote args. Add `MODEL_RE` and validate before any remote call. |
| 5 | High | `a5717ab` | CLI · `vm create` | `--cpus/--memory/--disk` were pasted unvalidated into the remote `limactl create` line; unknown flags were skipped and missing values crashed. Parse strictly; positive whole numbers only. |
| 6 | High | `24f3238` | CLI · `spawn` | `--engine` was only validated inside `cmd_new`, which is skipped for an existing session, so a quote escaped the tmux command. Validate right after parsing. |
| 7 | High | `dab180a` | Coordinator | Ask-list gap: add `gwm login`, `gwm pull`, `gwm opencode-setup` to the coordinator's `ask` list (defence in depth; `history`/`peek` stay free and are now strictly validated). |
| 8 | Medium | `5bf7000` | CLI · `discover` | Python f-string contained backslash-escaped quotes inside `{...}` — a `SyntaxError` on Python 3.9 and 3.15, hidden by `2>/dev/null`, so `gwm add` never listed Tailscale peers. Bind locals first. |
| 9 | Medium | `9829206` | CLI · `history_run` | Archived transcript path from the archive JSON was double-quoted on the remote shell, so `$(...)` in a tampered record would run. Pass it base64-encoded, like `cmd_send`. |
| 10 | Medium | `1ac8214` | Desktop · terminal | `TermEvent::ClipboardLoad` answered OSC 52 reads with the local Mac clipboard, letting any program in a tab (including a remote agent) pull it. Ignore reads; clipboard writes stay. |
| 11 | Medium | `7c241fe` | Desktop · terminal | `paste()` only stripped ESC in the bracketed branch; ESC sequences, Ctrl-C/Ctrl-D and other control bytes reached the PTY in plain mode. Add `clean_paste()` for both modes. |
| 12 | Low | `2121ba4` | Sidebar | Leader election read-then-wrote a PID file (TOCTOU race; recycled PID could block the hub). Use an `flock` held for process lifetime. Adds `tests/sidebar_test.py`. |
| 13 | Low | `3f3d822` | Sidebar | Malformed probe values (`int(p[3])`, `float(m[1])`) raised in the poller thread or `build()`, freezing/crashing the sidebar. Add `to_int()`/`to_float()`, wrap the poll iteration. |
| 14 | Low | `3a4bfcb` | CLI · `sync --push` | `grep -E "^[[:space:]]*$n…"` treated `.` in a session name as a regex wildcard, pushing the wrong row. Add `cmd_sync_line()` with exact `awk` comparison. |
| 15 | Low | `cc2694c` | CLI · `vm create` | New VM session was written only locally; `gwm new`/`gwm close` call `sync_session`. Push the row to the other machines. |
| 16 | Low | `618f009` | Desktop · sidebar | `Vec::dedup()` only removes adjacent duplicates, so pending sessions for one unsaved machine could render as two groups. Dedupe with a seen-set, keeping order. |
| 17 | Low | `a5df5a5` | Desktop · jobs | Closing a pending session's tab left its `gwm new` job running and its optimistic row behind. `run_job` now returns a `JobHandle`; closing cancels the child and forgets the job/row. |
| 18 | Low | `676f807` | CLI · `demo` | `gwm demo` ran `mktemp -d` on every invocation and never removed it. Use one per-user dir under `$TMPDIR` (0700, owner-checked) and delete it in `gwm demo kill`. |
| 19 | Nit | `db0c283` | CLI · `parse_on` | A trailing `--on` with no value hit `$2: unbound variable` under `set -u`. Check the argument and say what is missing. |
| 20 | Docs | `e3b8b70` | Docs | Adds this reading guide. |
| 21 | Review 1 | `65b9712` | Tests · CLI | Six security regression tests passed on unpatched `main` (shared marker, missing validation-message assertion, Ollama payload taking the oMLX branch, no fake `limactl`, unsafe history name without an archive record, fake PATH `ssh` shadowed by Homebrew). Strengthen `tests/cli_test.sh`; `GWM_TEST_BIN` can point it at another build. |
| 22 | Review 1 | `964f018` | Coordinator | Ask list had `gwm` rules without `go-with-me` aliases (so `go-with-me pull …` slipped past) and missed mutating commands `open`, `share`, `paste`, `chrome`, `coordinator`, `kill`, `init`, `tailscale`. Add both names for every guarded command; adds `tests/coordinator_test.py`. |
| 23 | Review 1 | `d718cbb` | Desktop · jobs | Pre-store cancellation test re-implemented `run_job`'s logic instead of exercising it. Add `JobHandle::attach()` used by both `run_job` and the test; add a test that `attach` leaves an uncancelled child alone. |
| 24 | Review 1 | `96e75f7` | Desktop · jobs | Cancelling a pending job killed only its `bash` process; `ssh`/`rsync` grandchildren kept running and held the pipes open. Spawn jobs in their own process group and `SIGKILL` the group (`libc` direct dependency); test asserts a grandchild dies. |
| 25 | Review 1 | `6763aa9` | CLI · accounts | `gwm login ..` passed `NAME_RE` and wrote Claude auth into `~/.config/go-with-me/` itself; `-` created an `accounts/-` dir. Add `ACCOUNT_RE` for `login`, `new --account`, and `sessions.conf` row validation. |
| 26 | Review 1 | `21b08d4` | CLI · flags | `gwm opencode-setup --model` and `gwm spawn … --engine` with no value crashed with unbound-variable errors under `set -u`. Check the following argument and die clearly; tests for every flag. |
| 27 | Review 2 | `c467f91` | Coordinator | Ask list still missed `restart` (kills a session), `attach`, `keys` (edits Terminal plist), `edit`, `_chrome-tunnel` (opens an SSH tunnel). Add all five under both `gwm` and `go-with-me` names; `coordinator_test.py` now parses the CLI dispatch table and fails on any unclassified subcommand. |
| 28 | Review 2 | `9d04db3` | CLI · ssh | `gwm add --user '-oProxyCommand=…'` or `--address '-F…'` (also via `gwm new --user`) made ssh parse the value as an option; `TARGET_RE` allowed a leading `-` and ssh calls lacked `--`. Validate user/address, tighten `TARGET_RE`, pass `--` before every destination; tests fail on the previous commit. |
| 29 | Review 2 | `89a881a` | CLI · flags | `new`, `add`, `_chrome-tunnel` and `_startcmd` still crashed on missing values/arguments under `set -u`. Add the checks and tests. |
| 30 | Docs | `fbbc2f6` | Docs | Extends the reading guide to the review-round commits. |
| 31 | Claude High | `c6141ac` | Coordinator · `demo` | `gwm demo <cmd>` shifted `demo` off and dispatched normally while `GWM_DEMO` only stubbed reads/probes, so `demo web token`, `demo pull X`, `demo login work` and `demo add …` could touch real machines/tokens/accounts; `_shell`, `board`, `pick`, `sidebar`, `attach-coordinator` and machine-readable internals were unasked too. Restrict `demo` to safe subcommands, add ask rules under both names for every dispatched non-free command, make `coordinator_test.py` derive the guarded set from the dispatch table, and document that the ask list is a prefix guard rail, not a sandbox. |
| 32 | Claude Medium | `6648421` | CLI · `resume` | A tampered archive record with `session_id` `--dangerously-skip-permissions` was accepted by `^[A-Za-z0-9-]*$` and ran `claude --resume --dangerously-skip-permissions`. Require a non-empty conversation id to start with a letter or digit; test refuses it before creating the session. |
| 33 | Claude Medium | `2080446` | Desktop · jobs | Closing a pending tab killed `gwm new` after it had written the session row locally (and possibly on some machines), leaving a half-created session with no rollback. Add `JobHandle::wait_finished()` and run `gwm close <name> --yes` once the cancelled job is reaped; Rust tests cover wait and rollback against a fake `gwm`. |
| 34 | Claude Medium | `7acbc27` | CLI · vm | `vm create` pushed the session row to every machine but not the host row, and `vm delete` removed only local rows, so a later `sync --push` restored deleted sessions. Factor row syncing into `sync_file_row`, add `sync_host`, propagate host/session additions and deletions; tests cover both. |
| 35 | Claude Low | `2c91e25` | Tests · CLI | The helper inherited the real HOME; `demo kill` drove real Zellij; `discover` ran real `dns-sd`; the suite against `main` could run real `ollama pull`, `claude auth login` or create real account folders. Export a throwaway HOME/TMPDIR per test and export stubs for `zellij`, `claude`, `ollama`, `nc`, `dns-sd`. |
| 36 | Claude Low | `850c2f8` | Tests | Transcript test passed even if `history.py` failed; missing-value/add tests ignored exit codes; pending-tab close in `App`, `demo` passthrough and `--` on `run_tty`/`pipe_host`/`_chrome-tunnel` were untested. Assert history output and non-zero exits, add an `App` rollback test, demo status check and fake-ssh `--` tests. |
| 37 | Claude Low | `d9a793c` | Sidebar | Probe RAM `nan/64G` raised `ValueError` and `1e400/64G` raised `OverflowError` in `build()` on the UI thread. Return `None` from `ram_pct` unless `math.isfinite`; test both cases through `ram_pct` and `build()`. |
| 38 | Claude Low | `eeda8df` | Sidebar | `poller()` wrapped `load_tabs()` and `load_data()` in one `try`, so a persistent tab-parsing error (e.g. null position) blocked all data loading forever. Catch each step independently and test a permanently failing `load_tabs()`. |
| 39 | Claude Low | `698e7b8` | CLI · spawn/vm | `spawn --prompt "--dangerously-skip-permissions"` passed the prompt as a `claude` flag; `vm delete --yes box` parsed `--yes` as the VM name and ran `limactl delete --force --yes`, with names allowed to start with `-`. Pass `claude -- <prompt>`, filter `--yes` before selecting the VM name, require names to start with a letter/digit; tests use fake tmux/limactl. |
| 40 | Claude Low | this commit | Docs · commits | Corrects this guide (dependencies, stack description, row 30, test counts, isolated-suite stubs, stale follow-ups) and records the reworded messages of commits 25, 27, 28 and 29 that had literal `\n\n` text and an inaccurate alias claim. |

## Dependencies and ordering

The commits are stacked so each passes its own tests on top of the previous one. The non-obvious
cross-commit code dependencies are:

- **#15 (`cc2694c`) calls `cmd_sync_line()`, which is added in #14 (`3a4bfcb`).** Pick #14 before
  #15, or carry `cmd_sync_line()` along.
- **#23 (`d718cbb`) modifies `JobHandle::attach()`/formatting introduced in #17 (`a5df5a5`)**,
  and #24 (`96e75f7`) builds on both #17 and #23 for process-group cancellation and `JobHandle`.
- **#33 (`2080446`) extends `JobHandle` from #17/#23/#24** with `wait_finished()` and uses the
  cancelled-job rollback path.
- **#34 (`7acbc27`) extends the VM row propagation from #15** (`vm create` calls `sync_host` in
  addition to `sync_session`) and the `sync_session` helper.

Test-harness dependencies:

- `tests/cli_test.sh` is created in #1; later CLI commits append cases to it, and #21 strengthens
  its harness (unique marker clearing, expected-message checks, exported bash functions for
  `ssh`/`limactl`/`tailscale`); #35 adds the throwaway HOME/TMPDIR and global stubs; #36 adds the
  remaining assertions and CLI coverage.
- `tests/sidebar_test.py` is created in #12; #13, #37 and #38 append cases to it.
- `tests/coordinator_test.py` is created in #22; #27 extends it to parse the CLI dispatch table and
  #31 derives the guarded set from every dispatched non-free command.
- Desktop tests are `#[cfg(test)]` modules inside `gwm-desktop/src/gwm.rs`, `src/app.rs` and
  `src/term.rs`.

## Verifying a commit

From a checkout of any commit in the stack:

```bash
bash -n go-with-me
./tests/cli_test.sh                    # CLI regression tests; fake HOME/TMPDIR, stubs for ssh/limactl/tailscale/zellij/claude/ollama/nc/dns-sd, throwaway GWM_CONFIG
python3 tests/sidebar_test.py          # from #12 onward
python3 tests/coordinator_test.py      # from #22 onward
(cd gwm-desktop && cargo test --offline)
```

At the tip of the branch: `tests/cli_test.sh` has 61 passing cases, `tests/sidebar_test.py` 5,
`tests/coordinator_test.py` checks all guarded commands and the dispatch table, and
`cargo test --offline` has 13 passing tests.

`tests/cli_test.sh` prints `ok - …` per case and exits non-zero if any fail. It shadows external
tools with exported bash functions (`ssh`, `limactl`, `tailscale`, plus global no-op stubs for
`zellij`, `claude`, `ollama`, `nc`, `dns-sd`) because the CLI prepends Homebrew's bin dir to
`PATH`; each test gets a throwaway HOME and TMPDIR, so running the suite against an older build
(`GWM_TEST_BIN=/path/to/go-with-me`, for example `main` to confirm security tests fail there) is
also isolated from the real hub, logins, models and network. `expect_refused` clears the marker,
requires a non-zero exit and asserts the expected validation message.

## Conventions for follow-up commits

- Fix one finding per commit; put the `Review finding (…)` or `From the … review (finding …)`
  paragraph and the rationale in the commit body, and add the regression test in the same commit
  as the fix.
- Keep CLI argument validation in the existing regex constants near `NAME_RE`
  (`ACCOUNT_RE`, `ADDR_RE`, `MODEL_RE`, `TARGET_RE`) and validate on the client before building
  any remote command or calling `ssh`/`scp`/`nc`; pass `--` before ssh destinations and option-like
  values to `claude`, and prefer base64 or positional arguments over interpolation when a value
  must reach a remote script.
- When adding a subcommand, update `coordinator/.claude/settings.json` (both `gwm` and
  `go-with-me` names) and classify it in `tests/coordinator_test.py`; the test fails on
  unclassified dispatch entries.
- Keep the PR a commit collection: new work is appended as new commits, not folded into the
  existing ones.

## Deliberately not changed (follow-ups)

- OSC 52 clipboard **writes** (`ClipboardStore`) remain supported; only reads are ignored.
- The coordinator ask rules match the literal `gwm …` / `go-with-me …` prefix. Path-qualified
  calls (`../go-with-me run …`, `/opt/homebrew/bin/gwm …`) do not match, and Claude Code's
  permission rules cannot contain the coordinator's shell; the ask list is a guard rail, not a
  sandbox.
