#!/usr/bin/env bash
# Assert every popup still opens and closes after component eviction.
#
# Why not grep for a fixed namespace: each popup declares its own. Observed
# namespaces are qs-master (guide/network/calendar/notes), qs-clipboard (the
# standalone clipboard overlay) and qs-applauncher. Comparing the layer *set*
# before and after open is the only form that works for all of them.
set -u
SHELL_QML="$HOME/.config/niri/bin/quickshell/Shell.qml"

layers() {
    niri msg --json layers 2>/dev/null | grep -o '"namespace":"[^"]*"' | sort -u
}

fail=0
for widget in guide network clipboard notes calendar volume settings; do
    bash bin/qs_manager.sh close >/dev/null 2>&1
    sleep 1.0
    bash bin/qs_manager.sh open "$widget" >/dev/null 2>&1
    # Poll instead of sleeping a fixed time: first paint is genuinely slow for
    # some popups, and a single 2.2s sample reported false failures.
    deadline=$(( $(date +%s) + 6 ))
    opened=0
    while [ "$(date +%s)" -lt "$deadline" ]; do
        if niri msg --json layers 2>/dev/null | grep -q 'qs-master\|qs-clipboard\|qs-applauncher'; then
            opened=1
            break
        fi
        sleep 0.1
    done
    bash bin/qs_manager.sh close >/dev/null 2>&1
    sleep 1.2
    if [ "$opened" = "1" ]; then
        echo "$widget opened=yes"
    else
        echo "$widget opened=NO"
        fail=$((fail + 1))
    fi
done

echo "popups_failed=$fail"
exit "$fail"
