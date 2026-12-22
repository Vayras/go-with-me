#!/usr/bin/env python3
"""Consistency checks for the coordinator's permission ask-list. Run: python3 tests/coordinator_test.py"""
import json
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SETTINGS = os.path.join(ROOT, "coordinator", ".claude", "settings.json")

# Commands the coordinator must ask about before running (mutating, or documented as "ask first").
GUARDED = {
    "run", "send", "close", "stop", "new", "open", "vm", "add", "remove", "sync", "web",
    "spawn", "resume", "login", "pull", "opencode-setup", "share", "paste", "chrome",
    "coordinator", "kill", "init", "tailscale",
}

# Read-only commands the coordinator is told it can run freely (CLAUDE.md).
FREE = {"status", "history", "peek", "models", "accounts", "who", "archive", "sessions", "hosts", "doctor"}


def ask_list():
    with open(SETTINGS, encoding="utf-8") as f:
        return set(json.load(f)["permissions"]["ask"])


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
        check(f"Bash(gwm {cmd}:*)" in asks and f"Bash(go-with-me {cmd}:*)" in asks, f"'{cmd}' is in the ask list under both names")

    check("Bash(ssh:*)" in asks, "ssh stays in the ask list")

    leaked = sorted(c for c in FREE if f"Bash(gwm {c}:*)" in asks or f"Bash(go-with-me {c}:*)" in asks)
    check(not leaked, f"read-only commands stay free (unexpectedly asked: {leaked})")

    print(f"{'failed' if failed else 'all checks passed'}" + (f": {failed} failed" if failed else ""))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
