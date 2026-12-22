#!/usr/bin/env python3
"""Consistency checks for the coordinator's permission ask-list. Run: python3 tests/coordinator_test.py"""
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SETTINGS = os.path.join(ROOT, "coordinator", ".claude", "settings.json")
CLI = os.path.join(ROOT, "go-with-me")

# Commands the coordinator must ask about before running (mutating, or documented as "ask first").
GUARDED = {
    "run", "send", "close", "stop", "restart", "new", "open", "attach", "vm", "add", "remove",
    "sync", "web", "spawn", "resume", "login", "pull", "opencode-setup", "share", "paste",
    "chrome", "_chrome-tunnel", "coordinator", "kill", "init", "tailscale", "keys", "edit",
}

# Read-only commands the coordinator is told it can run freely (CLAUDE.md), plus plain listings.
FREE = {
    "status", "history", "peek", "models", "accounts", "who", "archive", "sessions", "hosts",
    "doctor", "tailnet", "discover", "help",
}

# Entry points for the hub UI, the key bindings and internal helpers — not meant to be run by the
# coordinator at all (several block on a terminal or stdin).
INTERNAL = {"board", "attach-coordinator", "pick", "sidebar", "_tailnet", "_data", "_startcmd", "_shell"}


def ask_list():
    with open(SETTINGS, encoding="utf-8") as f:
        return set(json.load(f)["permissions"]["ask"])


def dispatched_commands():
    """Subcommands listed in the CLI's top-level dispatch `case "${1:-open}" in ... esac`."""
    with open(CLI, encoding="utf-8") as f:
        text = f.read()
    start = text.index('case "${1:-open}" in')
    block = text[start:].split("\n", 1)[1]
    end = re.search(r"^esac\b", block, re.M)
    block = block[: end.start()] if end else block
    names = set()
    # Entries look like `name)` or `stop|restart)` at the start of a line or after `;;`.
    for m in re.finditer(r"(?:^|;;)\s*([A-Za-z_][A-Za-z0-9_|.-]*)\)", block):
        for name in m.group(1).split("|"):
            names.add("help" if name in ("-h", "--help") else name)
    # A second case arm can share a line after another arm's terminator; also catch `;;  name)`.
    for m in re.finditer(r";;\s+([A-Za-z_][A-Za-z0-9_-]*|stop\|restart)\)", block):
        for name in m.group(1).split("|"):
            names.add(name)
    return names


def main():
    asks = ask_list()
    failed = 0

    def check(cond, msg):
        nonlocal failed
        if cond:
            print(f"ok - {msg}")
        else:
            failed += 1
            print(f"not ok - {msg}")

    # install.sh links the CLI under both names; a rule for one spelling does not cover the other.
    gwm_only = sorted(a for a in asks if a.startswith("Bash(gwm "))
    missing_alias = [a for a in gwm_only if a.replace("Bash(gwm ", "Bash(go-with-me ", 1) not in asks]
    check(not missing_alias, f"every guarded gwm command has a go-with-me alias: missing {missing_alias}")

    go_only = sorted(a for a in asks if a.startswith("Bash(go-with-me "))
    missing_gwm = [a for a in go_only if a.replace("Bash(go-with-me ", "Bash(gwm ", 1) not in asks]
    check(not missing_gwm, f"every guarded go-with-me command has a gwm alias: missing {missing_gwm}")

    for cmd in sorted(GUARDED):
        check(f"Bash(gwm {cmd}:*)" in asks and f"Bash(go-with-me {cmd}:*)" in asks,
              f"'{cmd}' is in the ask list under both names")

    check("Bash(ssh:*)" in asks, "ssh stays in the ask list")

    leaked = sorted(c for c in FREE if f"Bash(gwm {c}:*)" in asks or f"Bash(go-with-me {c}:*)" in asks)
    check(not leaked, f"read-only commands stay free (unexpectedly asked: {leaked})")

    # Every subcommand the CLI dispatches must be a deliberate decision: guarded, free, or internal.
    # This catches new subcommands (like stop|restart or _chrome-tunnel) added without a rule.
    dispatched = dispatched_commands()
    unknown = sorted(dispatched - GUARDED - FREE - INTERNAL)
    check("run" in dispatched and "status" in dispatched, f"parsed the CLI dispatch table (found {len(dispatched)} commands)")
    check(not unknown, f"every dispatched subcommand is classified (unclassified: {unknown})")
    overlap = sorted((GUARDED & FREE) | (GUARDED & INTERNAL) | (FREE & INTERNAL))
    check(not overlap, f"GUARDED/FREE/INTERNAL are disjoint (overlap: {overlap})")
    missing_guard = sorted(dispatched & GUARDED)
    check(set(missing_guard) == set(GUARDED), f"GUARDED has no stale entries (stale: {sorted(GUARDED - dispatched)})")

    print(f"{'failed' if failed else 'all checks passed'}" + (f": {failed} failed" if failed else ""))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
