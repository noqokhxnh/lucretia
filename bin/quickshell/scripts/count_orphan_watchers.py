#!/usr/bin/env python3
"""Count shell-spawned watcher processes that outlived their parent.

`reload.sh` SIGKILLs quickshell, which reparents every QML `Process {}` child
to systemd --user (pid 2056). This counts those survivors by family and sums
their Pss, so the same number can be compared across reloads.

Prints `key=value` lines only, so the output can be diffed or grepped.
"""
import os
import re

# A leaked watcher is matched on the full command line, so the families
# cannot overlap with each other or with anything a user runs.
FAMILIES = {
    "backlight": lambda c: "inotifywait" in c and "backlight" in c,
    "recording": lambda c: "inotifywait" in c and "/lucretia/recording" in c,
    "kb_locks": lambda c: c.startswith("python3 -u -c") and "capslock" in c,
    "wlpaste": lambda c: "wl-paste --watch echo" in c,
}


def pss_kb(pid):
    try:
        with open(f"/proc/{pid}/smaps_rollup") as fh:
            match = re.search(r"^Pss:\s+(\d+)", fh.read(), re.M)
        return int(match.group(1)) if match else 0
    except OSError:
        return 0


def main():
    totals = {name: [0, 0] for name in FAMILIES}
    for pid in os.listdir("/proc"):
        if not pid.isdigit():
            continue
        try:
            with open(f"/proc/{pid}/cmdline") as fh:
                cmd = fh.read().replace("\0", " ")
            with open(f"/proc/{pid}/stat") as fh:
                ppid = int(fh.read().rsplit(")", 1)[1].split()[1])
        except (OSError, IndexError, ValueError):
            continue
        if ppid not in (1, 2056):
            continue
        for name, matches in FAMILIES.items():
            if matches(cmd):
                totals[name][0] += 1
                totals[name][1] += pss_kb(pid)
                break

    grand_n = grand_kb = 0
    for name, (count, kb) in totals.items():
        print(f"orphan_{name}_count={count}")
        print(f"orphan_{name}_pss_mb={kb / 1024:.0f}")
        grand_n += count
        grand_kb += kb
    print(f"orphan_total_count={grand_n}")
    print(f"orphan_total_pss_mb={grand_kb / 1024:.0f}")


if __name__ == "__main__":
    main()
