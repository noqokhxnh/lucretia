#!/usr/bin/env bash
# Builds qs_mcp, the optional stdio MCP server that exposes qs_daemon state to
# AI agents (Claude Code, Cursor, Antigravity).
#
# Not wired into rebuild_all.sh on purpose: nothing in the shell starts this
# binary. It is spawned by the MCP client, which passes qs_daemon.sock through
# $XDG_RUNTIME_DIR. Re-run this script by hand after changing qs_mcp.cpp.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

g++ -O2 -std=c++20 qs_mcp.cpp -o qs_mcp \
    $(pkg-config --cflags --libs Qt6Core Qt6Network) -fPIC

echo "Compilation successful: qs_mcp"
echo "  selftest: ./qs_mcp --selftest            (needs a live qs_daemon)"
echo "  read-only MCP: ./qs_mcp"
echo "  with writes:   ./qs_mcp --allow-write"
