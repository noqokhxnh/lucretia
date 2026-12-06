#!/usr/bin/env bash
# Measure the CPU cost of typing into the launcher.
#
# This is the metric `reuseItems` actually moves. Opening the launcher costs a
# fixed ~130 ms that no list setting touches; typing is different, because the
# launcher model is a plain JS array, so each reassignment tears down and
# rebuilds every delegate unless the list recycles them.
#
# Keys are injected with wtype, so this needs a live Wayland session and the
# launcher must be able to take keyboard focus.
#
# Usage: bash scripts/measure_launcher_typing.sh [label] [chars]
set -u
LABEL=${1:-run}
CHARS=${2:-10}
QS=${HOME}/.config/niri/bin/quickshell
SHELL_QML="$QS/Shell.qml"

Q=$(pgrep -x quickshell | head -1)
[ -z "$Q" ] && { echo "quickshell is not running"; exit 1; }

HZ=$(getconf CLK_TCK)
cpu()     { awk '{print $14+$15}' "/proc/$Q/stat"; }
call()    { quickshell -p "$SHELL_QML" ipc call main handleCommand "$@" >/dev/null 2>&1; }
present() { niri msg --json layers 2>/dev/null | grep -q qs-applauncher && echo 1 || echo 0; }

for _ in $(seq 40); do [ "$(present)" = "0" ] && break; call toggle launcher ""; sleep 0.075; done

call toggle launcher ""
for _ in $(seq 40); do [ "$(present)" = "1" ] && break; sleep 0.075; done
sleep 1.2   # let the open animation finish before timing

samples=()
for round in 1 2 3; do
    # Clear the field, then type a burst, measuring only the typing.
    wtype -M ctrl -k a -m ctrl 2>/dev/null
    wtype -k BackSpace 2>/dev/null
    sleep 0.5
    a=$(cpu)
    wtype "$(printf 'a%.0s' $(seq "$CHARS"))" 2>/dev/null
    sleep 0.6
    b=$(cpu)
    samples+=($(( (b-a)*1000/HZ )))
done

call toggle launcher ""

median=$(printf '%s\n' "${samples[@]}" | sort -n | awk '{a[NR]=$1} END{print a[int((NR+1)/2)]}')
echo "$LABEL: typing_median=${median}ms for ${CHARS} chars  samples=${samples[*]}"
