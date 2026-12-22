#!/usr/bin/env python3
"""Consistency checks for the coordinator's permission ask-list. Run: python3 tests/coordinator_test.py"""
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SETTINGS = os.path.join(ROOT, "coordinator", ".claude", "settings.json")
CLI = os.path.join(ROOT, "go-with-me")

# Read-only commands the coordinator is told it can run freely (CLAUDE.md), plus plain listings.
# Every other command the CLI dispatches must be in the ask list.
FREE = {
    "status", "history", "peek", "models", "accounts", "who", "archive", "sessions", "hosts",
    "doctor", "tailnet", "discover", "help",
}


def ask_list():
    with open(SETTINGS, encoding="utf-8") as f:
        return set(json.load(f)["permissions"]["ask"])


def dispatched_commands():
    """Subcommands the CLI can run: the `gwm demo` branch, plus the top-level dispatch case."""
    with open(CLI, encoding="utf-8") as f:
        text = f.read()
    start = text.index('case "${1:-open}" in')
    block = text[start:].split("\n", 1)[1]
    end = re.search(r"^esac\b", block, re.M)
    block = block[: end.start()] if end else block
    names = {"demo"}  # handled before the case block, then dispatches normally
    # Entries look like `name)` or `stop|restart)` at the start of a line or after `;;`.
    for m in re.finditer(r"(?:^|;;)\s*([A-Za-z_][A-Za-z0-9_|.-]*)\)", block):
        for name in m.group(1).split("|"):
            names.add("help" if name in ("-h", "--help") else name)
    # A second case arm can share a line after another arm's terminator; also catch `;;  name)`.
    for m in re.finditer(r";;\s+([A-Za-z_][A-Za-z0-9_-]*|stop\|restart)\)", block):
        for name in m.group(1).split("|"):
            names.add(name)
    return names


def asked_commands(asks):
    """Command names covered by `Bash(gwm <cmd>:*)` / `Bash(go-with-me <cmd>:*)` rules."""
    out = set()
    for rule in asks:
        m = re.match(r"^Bash\((?:gwm|go-with-me) ([^:)]+):\*\)$", rule)
        if m:
            out.add(m.group(1))
    return out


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

    check("Bash(ssh:*)" in asks, "ssh stays in the ask list")

    # Every subcommand the CLI can run must be a deliberate decision: either read-only and free,
    # or guarded (asked) under both names. This catches new subcommands added without a rule.
    dispatched = dispatched_commands()
    guarded = dispatched - FREE
    check("run" in dispatched and "status" in dispatched and "demo" in dispatched,
          f"parsed the CLI dispatch table (found {len(dispatched)} commands)")

    for cmd in sorted(guarded):
        check(f"Bash(gwm {cmd}:*)" in asks and f"Bash(go-with-me {cmd}:*)" in asks,
              f"'{cmd}' is in the ask list under both names")

    leaked = sorted(c for c in FREE if f"Bash(gwm {c}:*)" in asks or f"Bash(go-with-me {c}:*)" in asks)
    check(not leaked, f"read-only commands stay free (unexpectedly asked: {leaked})")

    asked = asked_commands(asks)
    extras = sorted(asked - guarded)
    check(not extras, f"no ask rule for a command that isn't guarded (unexpected: {extras})")
    unparsed = sorted(r for r in asks if r != "Bash(ssh:*)" and r not in {
        f"Bash({n} {c}:*)" for n in ("gwm", "go-with-me") for c in asked
    })
    check(not unparsed, f"every ask rule has the expected shape (unparsed: {unparsed})")

    print(f"{'failed' if failed else 'all checks passed'}" + (f": {failed} failed" if failed else ""))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
