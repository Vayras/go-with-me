# Review hardening — reading guide for agents

This PR is a **collection of commits**, not one change. Each commit fixes one finding from the
code review of `go-with-me`, carries its own regression tests, and explains itself in its commit
message. **Do not squash it.** Review, revert, or cherry-pick it one commit at a time.

The commits are ordered by severity — **High** (security) → **Medium** (bugs / desktop safety) →
**Low** → **Nit** — and within a phase by file so a reader can follow one subsystem at a time.
Each commit message starts with:

```
Review finding (<High|Medium|Low|Nit>): <what was wrong>
```

followed by why it matters and what changed. When a commit fixes a security issue, the first
paragraph names the command and the argument that could escape into a remote shell.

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

## Dependencies and ordering

The commits are stacked so each passes its own tests on top of the previous one. Only one
cross-commit code dependency exists:

- **#15 (`ef9a15e`) calls `cmd_sync_line()`, which is added in #14 (`c00fe8d`).** Pick #14 before
  #15, or carry `cmd_sync_line()` along.

Test-harness dependencies:

- `tests/cli_test.sh` is created in #1; later CLI commits append cases to it.
- `tests/sidebar_test.py` is created in #12; #13 appends cases to it.
- Desktop tests are `#[cfg(test)]` modules inside `gwm-desktop/src/gwm.rs` and `src/term.rs`.

## Verifying a commit

From a checkout of any commit in the stack:

```bash
bash -n go-with-me
./tests/cli_test.sh                    # CLI regression tests; no network, fake HOME/ssh/limactl, throwaway GWM_CONFIG
python3 tests/sidebar_test.py          # from #12 onward
(cd gwm-desktop && cargo test --offline)
```

`tests/cli_test.sh` prints `ok - …` per case and exits non-zero if any fail. The `discover` test
exports a `tailscale` bash function to shadow the real binary; the `sync`/`vm` tests use a fake
`ssh` in the temp HOME and run the would-be remote script locally.

## Conventions for follow-up commits

- Fix one finding per commit; put the `Review finding (…)` paragraph and the rationale in the
  commit body, and add the regression test in the same commit as the fix.
- Keep CLI argument validation in the existing regex constants near `NAME_RE` (`go-with-me:88`)
  and validate on the client before building any remote command; prefer base64 or positional
  arguments over interpolation when a value must reach a remote script.
- Keep the PR a commit collection: new work is appended as new commits, not folded into the
  existing ones.

## Deliberately not changed (follow-ups)

- `gwm vm delete` removes the VM's host/session rows only on this machine; it does not tell other
  machines to drop the session row.
- `sync_session` only propagates `sessions.conf`; the `hosts.conf` row for a new VM stays local
  (other machines need that host entry to reach the VM).
- OSC 52 clipboard **writes** (`ClipboardStore`) remain supported; only reads are ignored.
- `gwm vm create` still expects a fresh `hosts.conf` row check by `grep`, which treats the
  validated VM name (letters, digits, `-`, `_`) literally enough; no regex metacharacters are
  allowed in VM names.
