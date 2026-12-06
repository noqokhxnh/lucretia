#!/usr/bin/env bash
# Open and close the same popups twice and report memory retained.
#
# The bug: evictWidget() destroys instances but leaves the compiled
# QQmlComponent in componentCache for the life of the process, so RSS only
# climbs. Opening each popup once hides it; opening the same one twice is the
# only test that shows it.
set -u
RSS() { awk '/^Rss:/{print int($2/1024)}' /proc/"$(pgrep -x quickshell | head -1)"/smaps_rollup; }
PSS() { awk '/^Pss:/{print int($2/1024)}' /proc/"$(pgrep -x quickshell | head -1)"/smaps_rollup; }

start_rss=$(RSS); start_pss=$(PSS)
echo "start_rss_mb=$start_rss start_pss_mb=$start_pss"

# Force the eviction instead of waiting for the 180s idle timer. Without this
# the test measures the absence of eviction, not the cost of it.
evict() {
    quickshell -p "$HOME/.config/niri/bin/quickshell/Shell.qml" ipc call main evictAllWidgets >/dev/null 2>&1 || true
    sleep 1.5
}
cached() {
    quickshell -p "$HOME/.config/niri/bin/quickshell/Shell.qml" ipc call main cachedComponentNames 2>/dev/null | tr -d '\r\n' || true
}

echo "cached_before=[$(cached)]"

for round in 1 2; do
    for widget in guide network clipboard notes calendar; do
        bash bin/qs_manager.sh toggle "$widget" >/dev/null 2>&1
        sleep 1.5
        bash bin/qs_manager.sh close >/dev/null 2>&1
        sleep 1.2
    done
    bash bin/qs_manager.sh close >/dev/null 2>&1
    evict
    echo "after_round_${round}_rss_mb=$(RSS) after_round_${round}_pss_mb=$(PSS) cached=[$(cached)]"
done

echo "final_rss_mb=$(RSS) final_pss_mb=$(PSS)"
echo "retained_pss_mb=$(( $(PSS) - start_pss ))"
