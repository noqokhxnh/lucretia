# qs_mcp — MCP server for Lucretia

Exposes `qs_daemon` and a few desktop tools to AI agents (Claude Code, Cursor,
Antigravity) over the [Model Context Protocol](https://modelcontextprotocol.io):
JSON-RPC 2.0 on stdin/stdout.

It is **not** started by the shell. The MCP client spawns it per session, the way
it spawns any other stdio server.

## Why it exists

`qs_daemon` already holds live desktop state in RAM — system metrics, media,
weather, window focus history, the app index, themes. Without MCP an agent has to
shell out and parse `/proc/stat`, guess what `playerctl`'s exit code means, and
discover on its own that `niri msg` needs `NIRI_SOCKET`.

With MCP, one call returns a consistent snapshot. It is not faster in wall-clock
terms (41 ms of shell calls vs 29 ms for one `desktop_status`); what it removes is
the number of round trips and the guessing.

## Usage

```bash
./compile_mcp.sh                 # build
./qs_mcp --selftest              # regression check (needs a live qs_daemon)
./qs_mcp --list-tools            # catalog for the current gate set
python3 test_mcp.py              # gate tests, 21 checks
./qs_mcp                         # read-only, MCP over stdio
./qs_mcp --allow-write           # + tools that mutate the desktop
```

Register with a client, e.g. Claude Code:

```json
{
  "mcpServers": {
    "lucretia": {
      "command": "/home/USER/.config/niri/bin/quickshell/mcp/qs_mcp",
      "args": ["--allow-write"]
    }
  }
}
```

## Tools

Read-only (always available):

| tool | what it returns |
|---|---|
| `desktop_status` | system + media + weather + workspaces + focused window, one call |
| `system_metrics` | CPU, RAM, disk, network rates, temperature |
| `app_search` | installed apps, with the window id if already open |
| `services_list` | systemd units with active/sub state |
| `focus_stats` | per-app focus time from the SQLite tracker |
| `theme_list` | available theme names |
| `workspaces` | niri workspaces with flags |

Gated behind `--allow-write`: `widget_toggle`, `media_control`, `theme_apply`,
`volume_control`, `notification_send`, `screenshot`, `service_control`.

Gated behind `--allow-clipboard`: `clipboard_history` (sensitive content).

## Permission model

Flags only. **Never a config file**, because an agent that can write files could
otherwise grant itself write access by editing one — which defeats the gate
entirely.

Three properties are enforced and covered by `test_mcp.py`:

1. **Hidden is not the same as refused.** A tool missing from `tools/list` can
   still be called by name, so the permission check lives in the execution path,
   not only in the catalog filter.
2. **`service_control` takes a fixed allowlist.** An arbitrary unit name passed to
   `systemctl` is a root-equivalent primitive under prompt injection.
   `networkmanager.service` additionally requires `--allow-system`.
3. **Unknown tools report "unknown tool"**, not a permission error, so a typo does
   not send the caller chasing the wrong fix.

`--allow-system` implies `--allow-write`: a system unit change is strictly more
dangerous than a desktop change.

## Environment it repairs

An MCP client is usually spawned by an editor or a systemd unit, which inherits
neither the compositor's nor niri's environment. The server derives both instead
of trusting them:

- `NIRI_SOCKET` — from `$XDG_RUNTIME_DIR/niri.*.sock`
- `WAYLAND_DISPLAY` — from the bare `wayland-N` socket in `$XDG_RUNTIME_DIR`

Without the second, `grim`, `wl-copy` and `quickshell` all fail with *"failed to
create display"* while looking perfectly healthy. That is a real failure that
only shows up in the sandboxed case, so `test_mcp.py` clears both variables
before every run.

## qs_daemon dependency

Requires the `fetch` action on the `sys` target, added in `src/core/ipc_server.cpp`.
Without it every snapshot tool times out — which is exactly how the gap was found.
`--selftest` catches a regression here.

## Limits

Single-threaded and blocking. A stdio MCP client issues one call at a time, so
that is correct today; a client that pipelines `tools/call` requests would
serialize them. Measured 10 sequential calls in 40 ms.

`widget_toggle` costs ~43 ms because `quickshell ipc call` boots a CLI frontend to
talk to the running shell. There is no lighter public path; the daemon does not
own the popup state.
