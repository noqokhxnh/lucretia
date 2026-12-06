#!/usr/bin/env bash
# Measure CPU cost of one launcher open, verified against real surface state.
#
# Two traps this avoids:
#
# 1. `toggle` inverts. If a previous close has not landed, the "open" sample is
#    really a close, and the cost reads several times too low. Every round
#    asserts the surface actually appeared, and that it went away again.
# 2. The launcher opens asynchronously: the IPC call returns long before the
#    GUI thread has finished building the scene, so wall time of the IPC call
#    measures nothing. CPU seconds consumed by the shell is the honest cost.
#
# Cold (first open after a reload) is reported separately and never folded into
# the warm median: the first open re-instantiates the component.
#
# Usage: bash scripts/measure_launcher_cpu.sh [reps]
set -u
REPS=${1:-6}
QS=${HOME}/.config/niri/bin/quickshell
SHELL_QML="$QS/Shell.qml"

Q=$(pgrep -x quickshell | head -1)
if [ -z "$Q" ]; then echo "quickshell is not running"; exit 1; fi

HZ=$(getconf CLK_TCK)
cpu()     { awk '{print $14+$15}' "/proc/$Q/stat"; }
call()    { quickshell -p "$SHELL_QML" ipc call main handleCommand "$@" >/dev/null 2>&1; }
present() { niri msg --json layers 2>/dev/null | grep -q qs-applauncher && echo 1 || echo 0; }

wait_for() {
    local want=$1
    for _ in $(seq 40); do
        [ "$(present)" = "$want" ] && return 0
        sleep 0.075
    done
    return 1
}

close_launcher() {
    if [ "$(present)" = "1" ]; then call toggle launcher ""; fi
    wait_for 0
}

# Prints "<cpu_ms> <verified>". cpu_ms is 0 when the round was botched.
one_open() {
    local a b
    if ! close_launcher; then echo "0 0"; return; fi
    a=$(cpu)
    call toggle launcher ""
    if wait_for 1; then
        sleep 0.35            # let the 360 ms open animation finish costing CPU
        b=$(cpu)
        echo $(( (b-a)*1000/HZ )) 1
    else
        echo "0 0"
    fi
}

close_launcher; sleep 0.4

read -r cold _ < <(one_open); close_launcher; sleep 0.3

warm=(); bad=0
for _ in $(seq "$REPS"); do
    read -r v ok < <(one_open)
    if [ "$ok" = "1" ]; then warm+=("$v"); else bad=$((bad+1)); fi
    close_launcher; sleep 0.3
done

if [ ${#warm[@]} -eq 0 ]; then
    echo "no verified samples (bad=$bad)"; exit 1
fi

median=$(printf '%s\n' "${warm[@]}" | sort -n | awk '{a[NR]=$1} END{print a[int((NR+1)/2)]}')
min=$(printf '%s\n' "${warm[@]}" | sort -n | head -1)
max=$(printf '%s\n' "${warm[@]}" | sort -n | tail -1)
echo "cold_open=${cold}ms  warm_open_median=${median}ms min=${min} max=${max} n=${#warm[@]} bad=$bad"
echo "  samples: ${warm[*]}"
