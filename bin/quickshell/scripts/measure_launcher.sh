#!/usr/bin/env bash
# Measure launcher open latency, polling for real state changes.
#
# Why the polling matters: `toggle` inverts. If a preceding `close` has not landed
# yet, `toggle` closes an already-closed launcher and the sample is meaningless.
# This waits until the surface is actually gone, then times a toggle that actually
# opens it, and asserts the surface appeared.
#
#   bash scripts/measure_launcher.sh [label] [reps]
set -u
LABEL=${1:-run}
REPS=${2:-7}
QS=${HOME}/.config/niri/bin/quickshell
MGR="$HOME/.config/niri/bin/qs_manager.sh"
SHELL_QML="$QS/Shell.qml"

launcher_present() {
    niri msg --json layers 2>/dev/null | grep -q qs-applauncher && echo 1 || echo 0
}

wait_for() {
    local want=$1
    for _ in $(seq 40); do
        [ "$(launcher_present)" = "$want" ] && return 0
        sleep 0.075
    done
    return 1
}

# `handleCommand close` does NOT hide the launcher: Main.qml routes close to
# switchWidget(), while the launcher is driven by LauncherController (a separate
# surface). So closing is done by toggling only when it is actually present.
close_launcher() {
    if [ "$(launcher_present)" = "1" ]; then
        quickshell -p "$SHELL_QML" ipc call main handleCommand toggle launcher "" >/dev/null 2>&1
    fi
    wait_for 0
}

samples=()
skipped=0

# Warm-up (discarded): the first open compiles components.
close_launcher
quickshell -p "$SHELL_QML" ipc call main handleCommand toggle launcher "" >/dev/null 2>&1
wait_for 1 >/dev/null
sleep 0.5
close_launcher

for _ in $(seq "$REPS"); do
    if ! close_launcher; then
        skipped=$((skipped+1)); continue
    fi
    s=$(date +%s%N)
    quickshell -p "$SHELL_QML" ipc call main handleCommand toggle launcher "" >/dev/null 2>&1
    if wait_for 1; then
        e=$(date +%s%N)
        samples+=($(( (e-s)/1000000 )))
    else
        skipped=$((skipped+1))
    fi
    close_launcher
    sleep 0.2
done

if [ ${#samples[@]} -eq 0 ]; then
    echo "$LABEL: no valid samples (skipped=$skipped)"
    exit 1
fi

median=$(printf '%s\n' "${samples[@]}" | sort -n | awk '{a[NR]=$1} END{print a[int((NR+1)/2)]}')
min=$(printf '%s\n' "${samples[@]}" | sort -n | head -1)
max=$(printf '%s\n' "${samples[@]}" | sort -n | tail -1)
echo "$LABEL: median=${median}ms min=${min}ms max=${max}ms n=${#samples[@]} skipped=$skipped"
echo "  samples: ${samples[*]}"

# Which backend will the launcher pick? Same test the QML probe runs.
if [ -x "$QS/launcher/rank_cli" ]; then
    echo "  backend: rank_cli (compiled)"
else
    echo "  backend: python3 app_rank.py (fallback)"
fi
