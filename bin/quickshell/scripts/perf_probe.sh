#!/usr/bin/env bash
# Đo chi phí idle của shell. Không dùng strace/perf (bị chặn trên máy này).
# Dùng: bash bin/quickshell/scripts/perf_probe.sh [giây]   -> in ra các dòng key=value
set -u
SPAN=${1:-20}
Q=$(pgrep -x quickshell | head -1)
D=$(pgrep -x qs_daemon | head -1)
HZ=$(getconf CLK_TCK)
UID_=${UID:-$(id -u)}
RT=${XDG_RUNTIME_DIR:-/run/user/$UID_}

cpu()  { awk '{print $14+$15}' /proc/$1/stat 2>/dev/null || echo 0; }
wake() { awk '/^(voluntary|nonvoluntary)_ctxt_switches/{s+=$2} END{print s+0}' /proc/$1/status 2>/dev/null || echo 0; }
rss()  { awk '/^Rss:/{print $2}' /proc/$1/smaps_rollup 2>/dev/null || echo 0; }

q0=$(cpu "$Q"); d0=$(cpu "$D"); qw0=$(wake "$Q"); dw0=$(wake "$D")
f0=$(awk '/^processes/{print $2}' /proc/stat)
LOG=$(ls -t "$RT"/quickshell/by-id/*/log.qslog 2>/dev/null | head -1)
L0=0; [ -n "${LOG:-}" ] && L0=$(stat -c %s "$LOG")

# đếm event music trong SPAN giây. Mặc định TẮT (PROBE_MUSIC=0) vì việc subscribe
# chính nó làm daemon chạy fetchState, tức là phép đo tự bóp méo kết quả.
MUSIC="skipped"
if [ "${PROBE_MUSIC:-0}" = "1" ]; then
MUSIC=$(python3 - "$SPAN" <<'PY'
import os,socket,sys,time
span=int(sys.argv[1])
p=os.path.join(os.environ.get('XDG_RUNTIME_DIR','/tmp'),'quickshell','qs_daemon.sock')
n=0
try:
    s=socket.socket(socket.AF_UNIX,socket.SOCK_STREAM); s.settimeout(1.0); s.connect(p)
    s.sendall(b'{"id":"probe","target":"music","action":"subscribe"}\n')
    t0=time.time()
    while time.time()-t0 < span and n < 20:
        try: n += s.recv(65536).count(b'\n')
        except socket.timeout: continue
    s.close()
except Exception: pass
print(n)
PY
)
fi

sleep "$SPAN"

q1=$(cpu "$Q"); d1=$(cpu "$D"); qw1=$(wake "$Q"); dw1=$(wake "$D")
f1=$(awk '/^processes/{print $2}' /proc/stat)
L1=0; [ -n "${LOG:-}" ] && L1=$(stat -c %s "$LOG")
LAYERS=$(niri msg --json layers 2>/dev/null | grep -o '"namespace"' | wc -l)
SHOT=$(niri msg --json layers 2>/dev/null | grep -c 'qs-screenshot-overlay')

echo "span_s=$SPAN"
echo "quickshell_cpu_pct=$(awk "BEGIN{printf \"%.2f\",($q1-$q0)*100/$HZ/$SPAN}")"
echo "quickshell_rss_mb=$(awk "BEGIN{printf \"%.0f\",$(rss "$Q")/1024}")"
echo "quickshell_threads=$(awk '/^Threads:/{print $2}' /proc/"$Q"/status)"
echo "quickshell_wakeups_per_s=$(( (qw1-qw0)/SPAN ))"
echo "qs_daemon_cpu_pct=$(awk "BEGIN{printf \"%.2f\",($d1-$d0)*100/$HZ/$SPAN}")"
echo "qs_daemon_wakeups_per_s=$(( (dw1-dw0)/SPAN ))"
echo "forks_per_s=$(( (f1-f0)/SPAN ))"
echo "log_bytes_per_s=$(( (L1-L0)/SPAN ))"
echo "layers=$LAYERS"
echo "screenshot_layers=$SHOT"
echo "music_events_during_span=$MUSIC"
