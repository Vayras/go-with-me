#!/usr/bin/env python3
"""Regression tests for sidebar.py logic (no curses UI). Run: python3 tests/sidebar_test.py"""
import os
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, ROOT)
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


@test
def malformed_probe_values_do_not_crash_data_loading_or_building():
    import sidebar
    fake = "\n".join([
        "#SELF\tme",
        "#COORD\tme",
        "#HOST\tme\tme@127.0.0.1\tthis machine",
        "#SESS\tsite\tme\tclaude\tdefault\t~",
        "me|H|10%|1/2G|m1 (1.0 GB)|-|50%",
        "me|M|model|huge|gguf",
        "me|S|site|not-a-number|| working",
    ])
    old_run = sidebar.run
    sidebar.run = lambda *a, **k: fake
    try:
        sidebar.load_data()
        info = sidebar.state["probe"]["me"]["sessions"]["site"]
        assert info["idle"] == 0 and info["att"] == 0, f"bad numbers should default to 0, got {info}"
        rows = sidebar.model_rows(sidebar.state["probe"]["me"]["mlist"])
        assert rows == [("model", 0.0)], f"unparseable model size should be 0.0, got {rows}"
        sidebar.build()                      # must not raise on the malformed values
        for bad in ("nan/64G", "1e400/64G", "inf/64G"):
            assert sidebar.ram_pct(bad) is None, f"ram_pct({bad!r}) should be None, got {sidebar.ram_pct(bad)!r}"
            sidebar.state["probe"]["me"]["ram"] = bad
            sidebar.build()                  # non-finite RAM must not raise ValueError/OverflowError
    finally:
        sidebar.run = old_run


@test
def poller_survives_an_exception_and_keeps_polling():
    import sidebar
    import time as _time
    calls = {"tabs": 0, "data": 0, "sync": 0}

    def fake_tabs():
        calls["tabs"] += 1
        if calls["tabs"] == 1:
            raise ValueError("malformed list-tabs json")

    def fake_data():
        calls["data"] += 1
        if calls["data"] == 1:
            raise ValueError("malformed _data line")

    def fake_sync():
        calls["sync"] += 1

    def fake_sleep(_):
        if calls["data"] >= 2:
            raise KeyboardInterrupt

    saved = (sidebar.load_tabs, sidebar.load_data, sidebar.sync_tabs, sidebar.is_leader, sidebar.time.sleep)
    sidebar.load_tabs, sidebar.load_data, sidebar.sync_tabs = fake_tabs, fake_data, fake_sync
    sidebar.is_leader, sidebar.time.sleep = (lambda: True), fake_sleep
    try:
        sidebar.poller()
    except KeyboardInterrupt:
        pass
    finally:
        sidebar.load_tabs, sidebar.load_data, sidebar.sync_tabs, sidebar.is_leader, sidebar.time.sleep = saved
        assert _time.sleep is saved[-1]
    assert calls["tabs"] >= 5, f"poller stopped after the first exception: {calls}"
    assert calls["data"] >= 2 and calls["sync"] >= 1, f"poller never reached data/sync again: {calls}"


@test
def persistent_tab_parse_error_does_not_block_data_loading():
    import sidebar
    calls = {"tabs": 0, "data": 0}

    def bad_tabs():
        calls["tabs"] += 1
        raise ValueError("position is null")

    def fake_data():
        calls["data"] += 1

    def fake_sleep(_):
        if calls["data"] >= 2:
            raise KeyboardInterrupt

    saved = (sidebar.load_tabs, sidebar.load_data, sidebar.sync_tabs, sidebar.is_leader, sidebar.time.sleep)
    sidebar.load_tabs, sidebar.load_data = bad_tabs, fake_data
    sidebar.sync_tabs, sidebar.is_leader, sidebar.time.sleep = (lambda: None), (lambda: True), fake_sleep
    try:
        sidebar.poller()
    except KeyboardInterrupt:
        pass
    finally:
        sidebar.load_tabs, sidebar.load_data, sidebar.sync_tabs, sidebar.is_leader, sidebar.time.sleep = saved
    assert calls["data"] >= 2, f"a persistent load_tabs error blocked load_data: {calls}"
    assert calls["tabs"] >= 5, f"poller stopped after repeated tab errors: {calls}"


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
