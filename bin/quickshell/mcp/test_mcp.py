#!/usr/bin/env python3
"""Gate tests for qs_mcp.

The permission model is the part that must never regress silently: a refactor
that drops one check turns "read-only" into "the agent can stop your network".
These tests drive the real binary over stdio JSON-RPC and assert on replies, so
they fail if a gate leaks — not just if a flag is misspelled.

Run: python3 test_mcp.py            (needs a live qs_daemon for read-only tests)
     python3 test_mcp.py --offline  (gate tests only, no daemon required)
"""
import json
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
BIN = os.path.join(HERE, "qs_mcp")
RUNTIME = os.environ.get("XDG_RUNTIME_DIR", "/run/user/1000")

# A mutating tool that is cheap and reversible, used to prove --allow-write works.
WRITE_PROBE = ("notification_send", {"summary": "qs_mcp gate test", "urgency": "low"})
# Never allowed, whatever the flags: proves the allowlist is real.
FORBIDDEN_UNIT = ("service_control", {"unit": "sshd.service", "command": "stop"})

failures = []


def run(args, calls):
    """Spawn the server, run one session, return {id: (isError, text)}."""
    reqs = [{"jsonrpc": "2.0", "id": 0, "method": "initialize", "params": {}},
            {"jsonrpc": "2.0", "method": "notifications/initialized"}]
    for i, (name, a) in enumerate(calls, 1):
        reqs.append({"jsonrpc": "2.0", "id": i, "method": "tools/call",
                     "params": {"name": name, "arguments": a}})
    env = dict(os.environ, XDG_RUNTIME_DIR=RUNTIME)
    env.pop("WAYLAND_DISPLAY", None)   # simulate an editor/systemd child
    env.pop("NIRI_SOCKET", None)
    p = subprocess.run([BIN] + args, input="\n".join(json.dumps(r) for r in reqs) + "\n",
                       capture_output=True, text=True, env=env, timeout=180)
    out = {}
    for line in p.stdout.strip().split("\n"):
        if not line.strip():
            continue
        d = json.loads(line)
        if d.get("id") in (None, 0):
            continue
        r = d.get("result") or {}
        content = r.get("content") or [{}]
        out[d["id"]] = (bool(r.get("isError")), content[0].get("text", ""))
    return out, p.stderr


def listed_tools(args):
    env = dict(os.environ, XDG_RUNTIME_DIR=RUNTIME)
    p = subprocess.run([BIN] + args, input='{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}\n',
                       capture_output=True, text=True, env=env, timeout=60)
    for line in p.stdout.strip().split("\n"):
        d = json.loads(line)
        if "tools" in (d.get("result") or {}):
            return [t["name"] for t in d["result"]["tools"]]
    return []


def check(name, cond, detail=""):
    if cond:
        print(f"  ok   {name}")
    else:
        print(f"  FAIL {name}  {detail}")
        failures.append(name)


def main():
    offline = "--offline" in sys.argv
    if not os.access(BIN, os.X_OK):
        print(f"missing binary: {BIN} (run ./compile_mcp.sh)")
        return 1

    print("\n[1] tool visibility per gate")
    ro = listed_tools([])
    wr = listed_tools(["--allow-write"])
    cb = listed_tools(["--allow-clipboard"])
    allt = set(ro) | set(wr) | set(cb)
    check("read-only hides every mutating tool",
          not ({"widget_toggle", "media_control", "volume_control", "screenshot",
                "notification_send", "theme_apply", "service_control"} & set(ro)),
          str(ro))
    check("read-only hides clipboard_history", "clipboard_history" not in ro, str(ro))
    check("--allow-write adds write tools", "widget_toggle" in wr and "clipboard_history" not in wr,
          str(wr))
    check("--allow-clipboard adds only clipboard_history",
          "clipboard_history" in cb and "widget_toggle" not in cb, str(cb))

    print("\n[2] calling a hidden tool by name is refused, not served")
    out, stderr = run([], [("widget_toggle", {"action": "toggle", "widget": "launcher"}),
                           ("clipboard_history", {}),
                           ("volume_control", {"action": "up"}),
                           ("screenshot", {}),
                           ("service_control", {"unit": "pipewire.service", "command": "stop"})])
    for i, label in enumerate(["widget_toggle", "clipboard_history",
                               "volume_control", "screenshot", "service_control"], 1):
        is_err, text = out.get(i, (False, "<no reply>"))
        check(f"{label} refused", is_err and "refused" in text, text[:70])
    check("no gate error leaks to stderr", "refused" not in stderr, stderr[:70])

    print("\n[3] unknown tool is distinguished from a permission error")
    out, _ = run([], [("khong_ton_tai", {})])
    is_err, text = out.get(1, (False, ""))
    check("unknown tool reports 'unknown tool'", is_err and text.startswith("unknown tool"), text[:60])

    print("\n[4] allowlist is enforced even with every flag on")
    out, _ = run(["--allow-write", "--allow-system"], [FORBIDDEN_UNIT])
    is_err, text = out.get(1, (False, ""))
    check("sshd.service not stoppable", is_err and "allowlist" in text, text[:70])

    print("\n[5] system unit needs --allow-system specifically")
    out, _ = run(["--allow-write"], [("service_control",
                                      {"unit": "networkmanager.service", "command": "stop"})])
    is_err, text = out.get(1, (False, ""))
    check("nm.stop needs --allow-system", is_err and "--allow-system" in text, text[:70])

    print("\n[6] protocol behaviour")
    env = dict(os.environ, XDG_RUNTIME_DIR=RUNTIME)
    p = subprocess.run([BIN], input=(
        '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}\n'
        '{"jsonrpc":"2.0","id":2,"method":"bogus/method"}\n'
        'not json at all\n'),
        capture_output=True, text=True, env=env, timeout=60)
    frames = [json.loads(l) for l in p.stdout.strip().split("\n") if l.strip()]
    check("initialize advertises tools capability",
          any(f.get("result", {}).get("capabilities", {}).get("tools") is not None for f in frames))
    check("unknown method -> -32601",
          any(f.get("error", {}).get("code") == -32601 for f in frames))
    check("garbage line -> -32700", any(f.get("error", {}).get("code") == -32700 for f in frames))

    print("\n[7] write path actually works and is reversible")
    out, _ = run(["--allow-write"], [WRITE_PROBE])
    is_err, text = out.get(1, (True, "<no reply>"))
    check("notification_send succeeds with --allow-write", not is_err, text[:70])

    if not offline:
        print("\n[8] read-only tools against the live daemon")
        out, _ = run([], [("system_metrics", {}), ("workspaces", {}), ("theme_list", {}),
                          ("desktop_status", {}), ("app_search", {"query": "foot", "limit": 2})])
        for i, label in enumerate(["system_metrics", "workspaces", "theme_list",
                                   "desktop_status", "app_search"], 1):
            is_err, text = out.get(i, (True, "<no reply>"))
            check(f"{label} returns data", not is_err and len(text) > 2, text[:60])
    else:
        print("\n[8] skipped live-daemon checks (--offline)")

    print()
    if failures:
        print(f"FAILED: {len(failures)} check(s): {', '.join(failures)}")
        return 1
    print("all gate checks passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
