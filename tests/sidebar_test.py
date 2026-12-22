#!/usr/bin/env python3
"""Regression tests for sidebar.py logic (no curses UI). Run: python3 tests/sidebar_test.py"""
import os
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TESTS = []


def test(fn):
    TESTS.append(fn)
    return fn


def env_for(cfg):
    env = dict(os.environ, GWM_CONFIG=cfg, ZELLIJ_SESSION_NAME="testhub", PYTHONPATH=ROOT)
    return env


def ask_leader(cfg):
    code = "import sidebar; print(sidebar.is_leader())"
    out = subprocess.run([sys.executable, "-c", code], env=env_for(cfg), capture_output=True, text=True)
    return out.stdout.strip(), out.stderr


@test
def leader_lock_is_exclusive_and_released_when_holder_dies():
    with tempfile.TemporaryDirectory() as cfg:
        hold = "import sidebar, time\nprint(sidebar.is_leader(), flush=True)\ntime.sleep(30)\n"
        first = subprocess.Popen([sys.executable, "-c", hold], env=env_for(cfg),
                                 stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        try:
            assert first.stdout.readline().strip() == "True", "first sidebar should become leader"
            second, err = ask_leader(cfg)
            assert second == "False", f"second sidebar must lose while the first holds the lock (got {second!r}, {err})"
        finally:
            first.kill()
            first.wait()
        after, err = ask_leader(cfg)
        assert after == "True", f"lock should be released once the leader exits (got {after!r}, {err})"


@test
def stale_pid_in_lock_file_does_not_block_new_leader():
    with tempfile.TemporaryDirectory() as cfg:
        # A lock file left behind by a dead sidebar (or one whose PID got recycled by an
        # unrelated live process, simulated with our own PID) must not stop a new leader.
        with open(os.path.join(cfg, ".sidebar-leader-testhub"), "w") as f:
            f.write(str(os.getpid()))
        got, err = ask_leader(cfg)
        assert got == "True", f"stale lock file blocked leadership (got {got!r}, {err})"


if __name__ == "__main__":
    failed = 0
    for fn in TESTS:
        try:
            fn()
            print(f"ok - {fn.__name__}")
        except AssertionError as e:
            failed += 1
            print(f"not ok - {fn.__name__}: {e}")
        except Exception as e:  # noqa: BLE001
            failed += 1
            print(f"not ok - {fn.__name__}: {type(e).__name__}: {e}")
    print(f"{len(TESTS) - failed} passed, {failed} failed")
    sys.exit(1 if failed else 0)
