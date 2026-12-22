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

Commits 20–29 are the reading guide plus follow-up fixes from the review rounds on this stack
itself (two passes by Gemini, then Claude). Each body starts with `From the <first|second> Gemini
review round (finding N): …`, names the concrete exploit or failure, and says how it was verified.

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
| 1 | High | `d21d5fa` | CLI · `peek` | `gwm peek <session> [lines]` pasted the line count into the remote shell (`-S -$k`). Validate as `^[0-9]+$`. Adds `tests/cli_test.sh`, the throwaway-config regression harness. |
| 2 | High | `0cff7e9` | CLI · `history` | Line count was single-quoted into the remote script and the session name was used unchecked for archived sessions. Validate both (`^[0-9]+$`, `NAME_RE`). |
| 3 | High | `6a13f9f` | CLI · `login` | Account label was unquoted in the remote `mkdir`/`CLAUDE_CONFIG_DIR` command. Require `NAME_RE`. |
| 4 | High | `cce74f9` | CLI · `pull`, `opencode-setup` | Model names were interpolated into single-quoted remote args. Add `MODEL_RE` and validate before any remote call. |
| 5 | High | `cc9bd0a` | CLI · `vm create` | `--cpus/--memory/--disk` were pasted unvalidated into the remote `limactl create` line; unknown flags were skipped and missing values crashed. Parse strictly; positive whole numbers only. |
| 6 | High | `3e3121d` | CLI · `spawn` | `--engine` was only validated inside `cmd_new`, which is skipped for an existing session, so a quote escaped the tmux command. Validate right after parsing. |
| 7 | High | `ac4368b` | Coordinator | Ask-list gap: add `gwm login`, `gwm pull`, `gwm opencode-setup` to the coordinator's `ask` list (defence in depth; `history`/`peek` stay free and are now strictly validated). |
| 8 | Medium | `20c71c9` | CLI · `discover` | Python f-string contained backslash-escaped quotes inside `{...}` — a `SyntaxError` on Python 3.9 and 3.15, hidden by `2>/dev/null`, so `gwm add` never listed Tailscale peers. Bind locals first. |
| 9 | Medium | `639cb40` | CLI · `history_run` | Archived transcript path from the archive JSON was double-quoted on the remote shell, so `$(...)` in a tampered record would run. Pass it base64-encoded, like `cmd_send`. |
| 10 | Medium | `56d371e` | Desktop · terminal | `TermEvent::ClipboardLoad` answered OSC 52 reads with the local Mac clipboard, letting any program in a tab (including a remote agent) pull it. Ignore reads; clipboard writes stay. |
| 11 | Medium | `58c1a1f` | Desktop · terminal | `paste()` only stripped ESC in the bracketed branch; ESC sequences, Ctrl-C/Ctrl-D and other control bytes reached the PTY in plain mode. Add `clean_paste()` for both modes. |
| 12 | Low | `ee47c4c` | Sidebar | Leader election read-then-wrote a PID file (TOCTOU race; recycled PID could block the hub). Use an `flock` held for process lifetime. Adds `tests/sidebar_test.py`. |
| 13 | Low | `654093b` | Sidebar | Malformed probe values (`int(p[3])`, `float(m[1])`) raised in the poller thread or `build()`, freezing/crashing the sidebar. Add `to_int()`/`to_float()`, wrap the poll iteration. |
| 14 | Low | `c00fe8d` | CLI · `sync --push` | `grep -E "^[[:space:]]*$n…"` treated `.` in a session name as a regex wildcard, pushing the wrong row. Add `cmd_sync_line()` with exact `awk` comparison. |
| 15 | Low | `ef9a15e` | CLI · `vm create` | New VM session was written only locally; `gwm new`/`gwm close` call `sync_session`. Push the row to the other machines. |
| 16 | Low | `93ce8d2` | Desktop · sidebar | `Vec::dedup()` only removes adjacent duplicates, so pending sessions for one unsaved machine could render as two groups. Dedupe with a seen-set, keeping order. |
| 17 | Low | `390aeae` | Desktop · jobs | Closing a pending session's tab left its `gwm new` job running and its optimistic row behind. `run_job` now returns a `JobHandle`; closing cancels the child and forgets the job/row. |
| 18 | Low | `462d0a7` | CLI · `demo` | `gwm demo` ran `mktemp -d` on every invocation and never removed it. Use one per-user dir under `$TMPDIR` (0700, owner-checked) and delete it in `gwm demo kill`. |
| 19 | Nit | `d5e7f56` | CLI · `parse_on` | A trailing `--on` with no value hit `$2: unbound variable` under `set -u`. Check the argument and say what is missing. |
| 20 | Docs | `5bc12d2` | Docs | Adds this reading guide. |
| 21 | Review 1 | `884a808` | Tests · CLI | Six security regression tests passed on unpatched `main` (shared marker, missing validation-message assertion, Ollama payload taking the oMLX branch, no fake `limactl`, unsafe history name without an archive record, fake PATH `ssh` shadowed by Homebrew). Strengthen `tests/cli_test.sh`; `GWM_TEST_BIN` can point it at another build. |
| 22 | Review 1 | `33db7fa` | Coordinator | Ask list had `gwm` rules without `go-with-me` aliases (so `go-with-me pull …` slipped past) and missed mutating commands `open`, `share`, `paste`, `chrome`, `coordinator`, `kill`, `init`, `tailscale`. Add both names for every guarded command; adds `tests/coordinator_test.py`. |
| 23 | Review 1 | `6133cfa` | Desktop · jobs | Pre-store cancellation test re-implemented `run_job`'s logic instead of exercising it. Add `JobHandle::attach()` used by both `run_job` and the test; add a test that `attach` leaves an uncancelled child alone. |
| 24 | Review 1 | `541fc43` | Desktop · jobs | Cancelling a pending job killed only its `bash` process; `ssh`/`rsync` grandchildren kept running and held the pipes open. Spawn jobs in their own process group and `SIGKILL` the group (`libc` direct dependency); test asserts a grandchild dies. |
| 25 | Review 1 | `bc9f231` | CLI · accounts | `gwm login ..` passed `NAME_RE` and wrote Claude auth into `~/.config/go-with-me/` itself; `-` created an `accounts/-` dir. Add `ACCOUNT_RE` for `login`, `new --account`, and `sessions.conf` row validation. |
| 26 | Review 1 | `0400948` | CLI · flags | `gwm opencode-setup --model` and `gwm spawn … --engine` with no value crashed with unbound-variable errors under `set -u`. Check the following argument and die clearly; tests for every flag. |
| 27 | Review 2 | `ef7cdc2` | Coordinator | Ask list still missed `restart` (kills a session), `attach`, `keys` (edits Terminal plist), `edit`, `_chrome-tunnel` (opens an SSH tunnel) and their `go-with-me` aliases. Add them; `coordinator_test.py` now parses the CLI dispatch table and fails on any unclassified subcommand. |
| 28 | Review 2 | `8d63969` | CLI · ssh | `gwm add --user '-oProxyCommand=…'` or `--address '-F…'` (also via `gwm new --user`) made ssh parse the value as an option; `TARGET_RE` allowed a leading `-` and ssh calls lacked `--`. Validate user/address, tighten `TARGET_RE`, pass `--` before every destination; tests fail on the previous commit. |
| 29 | Review 2 | `9650c31` | CLI · flags | `new`, `add`, `_chrome-tunnel` and `_startcmd` still crashed on missing values/arguments under `set -u`. Add the checks and tests. |

## Dependencies and ordering

The commits are stacked so each passes its own tests on top of the previous one. Only one
cross-commit code dependency exists:

- **#15 (`ef9a15e`) calls `cmd_sync_line()`, which is added in #14 (`c00fe8d`).** Pick #14 before
  #15, or carry `cmd_sync_line()` along.

Test-harness dependencies:

- `tests/cli_test.sh` is created in #1; later CLI commits append cases to it, and #21 strengthens
  its harness (unique marker clearing, expected-message checks, exported bash functions for
  `ssh`/`limactl`/`tailscale`).
- `tests/sidebar_test.py` is created in #12; #13 appends cases to it.
- `tests/coordinator_test.py` is created in #22; #27 extends it to parse the CLI dispatch table.
- Desktop tests are `#[cfg(test)]` modules inside `gwm-desktop/src/gwm.rs` and `src/term.rs`.

## Verifying a commit

From a checkout of any commit in the stack:

```bash
bash -n go-with-me
./tests/cli_test.sh                    # CLI regression tests; no network, fake HOME/ssh/limactl, throwaway GWM_CONFIG
python3 tests/sidebar_test.py          # from #12 onward
python3 tests/coordinator_test.py      # from #22 onward
(cd gwm-desktop && cargo test --offline)
```

At the tip of the branch: `tests/cli_test.sh` has 45 passing cases, `tests/sidebar_test.py` 4,
`tests/coordinator_test.py` checks all guarded commands and the dispatch table, and
`cargo test --offline` has 10 passing tests.

`tests/cli_test.sh` prints `ok - …` per case and exits non-zero if any fail. It shadows external
tools with exported bash functions (`ssh`, `limactl`, `tailscale`) because the CLI prepends
Homebrew's bin dir to `PATH`; `expect_refused` clears the marker, requires a non-zero exit and
asserts the expected validation message. `GWM_TEST_BIN=/path/to/go-with-me` runs the suite
against another build (for example `main` to confirm the security tests fail there).

## Conventions for follow-up commits

- Fix one finding per commit; put the `Review finding (…)` paragraph and the rationale in the
  commit body, and add the regression test in the same commit as the fix.
- Keep CLI argument validation in the existing regex constants near `NAME_RE`
  (`ACCOUNT_RE`, `ADDR_RE`, `MODEL_RE`, `TARGET_RE`) and validate on the client before building
  any remote command or calling `ssh`/`scp`/`nc`; pass `--` before ssh destinations, and prefer
  base64 or positional arguments over interpolation when a value must reach a remote script.
- When adding a subcommand, update `coordinator/.claude/settings.json` (both `gwm` and
  `go-with-me` names) and classify it in `tests/coordinator_test.py`; the test fails on
  unclassified dispatch entries.
- Keep the PR a commit collection: new work is appended as new commits, not folded into the
  existing ones.

## Deliberately not changed (follow-ups)

- `gwm vm delete` removes the VM's host/session rows only on this machine; it does not tell other
  machines to drop the session row.
- `sync_session` only propagates `sessions.conf`; the `hosts.conf` row for a new VM stays local
  (other machines need that host entry to reach the VM).
- OSC 52 clipboard **writes** (`ClipboardStore`) remain supported; only reads are ignored.
- The coordinator ask rules match the literal `gwm …` / `go-with-me …` prefix. Path-qualified
  calls (`../go-with-me run …`, `/opt/homebrew/bin/gwm …`) do not match, and Claude Code's
  permission rules cannot contain the coordinator's shell; the ask list is a guard rail, not a
  sandbox.
- `gwm vm create` still expects a fresh `hosts.conf` row check by `grep`, which treats the
  validated VM name (letters, digits, `-`, `_`) literally enough; no regex metacharacters are
  allowed in VM names.
