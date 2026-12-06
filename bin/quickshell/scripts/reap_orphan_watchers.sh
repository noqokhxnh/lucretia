#!/usr/bin/env bash
# Kill watcher processes this shell spawned in a previous life.
#
# Every `Process {}` in the QML tree becomes a child of quickshell. `reload.sh`
# SIGKILLs quickshell, so Qt gets no chance to destroy those children: they
# reparent to systemd --user and run forever. Measured on a shell that idles at
# 0.85% CPU with 43 leaked copies of the kb_locks reader alive: the leak burns
# 0.93-1.13% CPU -- more than the shell itself -- plus 261 MB Pss.
#
# Safety, and why each line looks the way it does:
#   * `pgrep -fc --` runs before any kill because `pkill -f` will happily match
#     the wrapper shell running THIS script if the pattern appears in its
#     command line. Never call `pkill -f` from an inline `bash -c '...'` -- that
#     wrapper contains the pattern and gets killed (it happened: exit -9).
#   * Each pattern is anchored on text only the QML tree emits, so it cannot
#     match `quickshell`, `qs_daemon`, `pgrep`, or this script.
#   * SIGTERM first (inotifywait and the python reader both handle it), SIGKILL
#     as a backstop after a short grace period.
set -u

PATTERNS=(
    "inotifywait -m -e modify /sys/class/backlight/.*/brightness"
    "inotifywait -m -e create,delete,modify,moved_to,moved_from .*/lucretia/recording"
    "^python3 -u -c .*capslock"
    "wl-paste --watch echo 1"
)

reaped=0
for pattern in "${PATTERNS[@]}"; do
    count=$(pgrep -fc -- "$pattern" 2>/dev/null || true)
    if [ -n "${count:-}" ] && [ "$count" -gt 0 ]; then
        pkill -TERM -f -- "$pattern" 2>/dev/null || true
        reaped=$((reaped + count))
    fi
done

sleep 0.3

for pattern in "${PATTERNS[@]}"; do
    pkill -KILL -f -- "$pattern" 2>/dev/null || true
done

echo "reaped=$reaped"
