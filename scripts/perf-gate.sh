#!/usr/bin/env bash
# Pax Connect 2.0 M0 performance gate:
# Captures live per-process phys_footprint (or RSS fallback), multi-sample idle CPU%,
# and optional .app bundle size, then verifies them against configurable budgets.
#
# Usage:
#   ./scripts/perf-gate.sh [--mode demo|release|all] [--preset v1|v2|v3]
#                          [--idle-seconds 5] [--max-total-mb N] [--max-cpu F]
#                          [--app-bundle PATH] [--max-app-mb N] [--json PATH]
#                          [--allow-missing]
set -euo pipefail

MODE="all"
PRESET="v1"
IDLE_SECONDS=5
MAX_TOTAL_MB=""
MAX_CPU=""
APP_BUNDLE=""
MAX_APP_MB=""
JSON_OUT=""
ALLOW_MISSING=0

usage() {
  sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'
  exit 2
}

while [ $# -gt 0 ]; do
  case "$1" in
    --mode)         MODE="${2:-}"; shift 2 ;;
    --preset)       PRESET="${2:-}"; shift 2 ;;
    --idle-seconds) IDLE_SECONDS="${2:-}"; shift 2 ;;
    --max-total-mb) MAX_TOTAL_MB="${2:-}"; shift 2 ;;
    --max-cpu)      MAX_CPU="${2:-}"; shift 2 ;;
    --app-bundle)   APP_BUNDLE="${2:-}"; shift 2 ;;
    --max-app-mb)   MAX_APP_MB="${2:-}"; shift 2 ;;
    --json)         JSON_OUT="${2:-}"; shift 2 ;;
    --allow-missing) ALLOW_MISSING=1; shift ;;
    -h|--help)      usage ;;
    *) echo "error: unknown option: $1" >&2; usage ;;
  esac
done

case "$PRESET" in
  v1)
    : "${MAX_TOTAL_MB:=360}"
    : "${MAX_CPU:=1.0}"
    : "${MAX_APP_MB:=85}"
    ;;
  v2)
    : "${MAX_TOTAL_MB:=60}"
    : "${MAX_CPU:=0.2}"
    : "${MAX_APP_MB:=45}"
    ;;
  v3)
    : "${MAX_TOTAL_MB:=40}"
    : "${MAX_CPU:=0.1}"
    : "${MAX_APP_MB:=42}"
    ;;
  *)
    echo "error: --preset must be v1, v2, or v3 (got $PRESET)" >&2
    exit 2
    ;;
esac

case "$MODE" in
  demo)    PATTERN="build/DerivedData/Build/Products/Debug/PaxConnect.app" ;;
  release) PATTERN="/Applications/PaxConnect.app" ;;
  all)     PATTERN="(PaxConnect\.app/Contents/MacOS/(PaxConnect|pax-engine)|/Library/PrivilegedHelperTools/dev\.moore\.pax-engine)" ;;
  *)       echo "error: --mode must be demo, release, or all (got $MODE)" >&2; exit 2 ;;
esac

parse_footprint_mb() {
  local pid="$1"
  local raw
  raw=$(footprint "$pid" 2>/dev/null | awk '/phys_footprint:/ {print $2, $3; exit}') || true
  if [ -z "$raw" ]; then
    raw=$(footprint "$pid" 2>/dev/null | awk '/Footprint:/ {print $2, $3; exit}') || true
  fi
  if [ -n "$raw" ]; then
    awk -v val="$(echo "$raw" | awk '{print $1}')" -v unit="$(echo "$raw" | awk '{print $2}')" '
      BEGIN {
        u = toupper(unit);
        if (u ~ /^G/) printf "%.2f\n", val * 1024.0;
        else if (u ~ /^M/) printf "%.2f\n", val;
        else if (u ~ /^K/) printf "%.2f\n", val / 1024.0;
        else printf "%.2f\n", val / (1024.0 * 1024.0);
      }'
    return 0
  fi
  return 1
}

PIDS=$(pgrep -f "$PATTERN" || true)
FAIL=0
APP_MB=""

if [ -n "$APP_BUNDLE" ]; then
  if [ ! -d "$APP_BUNDLE" ]; then
    echo "error: --app-bundle not found: $APP_BUNDLE" >&2
    exit 2
  fi
  APP_MB=$(du -sk "$APP_BUNDLE" | awk '{printf "%.2f", $1/1024.0}')
  echo "=== Bundle Size ==="
  echo "bundle=$APP_BUNDLE size=${APP_MB}MB budget=${MAX_APP_MB}MB"
  if awk -v a="$APP_MB" -v b="$MAX_APP_MB" 'BEGIN {exit !(a > b)}'; then
    echo "FAIL: bundle size ${APP_MB}MB exceeds budget ${MAX_APP_MB}MB" >&2
    FAIL=1
  fi
fi

if [ -z "$PIDS" ]; then
  echo "No running Pax Connect processes matched (mode=$MODE, preset=$PRESET)."
  if [ "$ALLOW_MISSING" -eq 1 ]; then
    exit "$FAIL"
  fi
  exit 1
fi

PID_LIST=()
while IFS= read -r p; do
  [ -n "$p" ] || continue
  comm=$(ps -o comm= -p "$p" 2>/dev/null | xargs basename 2>/dev/null || true)
  case "$comm" in
    PaxConnect|pax-engine|dev.moore.pax-engine) PID_LIST+=("$p") ;;
  esac
done <<< "$PIDS"

if [ "${#PID_LIST[@]}" -eq 0 ]; then
  echo "No running Pax Connect processes matched (mode=$MODE, preset=$PRESET)."
  if [ "$ALLOW_MISSING" -eq 1 ]; then
    exit "$FAIL"
  fi
  exit 1
fi

# Sample CPU over IDLE_SECONDS (1 sample/sec, minimum 1 sample).
SAMPLES="$IDLE_SECONDS"
[ "$SAMPLES" -lt 1 ] && SAMPLES=1
declare -a CPU_SUM
declare -a CPU_MAX
for i in "${!PID_LIST[@]}"; do
  CPU_SUM[$i]=0
  CPU_MAX[$i]=0
done

for ((s=1; s<=SAMPLES; s++)); do
  for i in "${!PID_LIST[@]}"; do
    pid="${PID_LIST[$i]}"
    c=$(ps -o %cpu= -p "$pid" 2>/dev/null | awk '{print $1+0}') || c=0
    CPU_SUM[$i]=$(awk -v a="${CPU_SUM[$i]}" -v b="$c" 'BEGIN {printf "%.4f", a+b}')
    CPU_MAX[$i]=$(awk -v a="${CPU_MAX[$i]}" -v b="$c" 'BEGIN {printf "%.4f", (b>a)?b:a}')
  done
  [ "$s" -lt "$SAMPLES" ] && sleep 1
done

echo ""
echo "=== Perf Gate Summary (mode=$MODE preset=$PRESET samples=${SAMPLES}s) ==="
printf "%-7s %-16s %-11s %-8s %-9s %-9s\n" "PID" "PROCESS" "MEM(MB)" "SOURCE" "AVG_CPU%" "MAX_CPU%"

TOTAL_MB="0.00"
TOTAL_AVG_CPU="0.00"
JSON_ROWS=""

for i in "${!PID_LIST[@]}"; do
  pid="${PID_LIST[$i]}"
  name=$(ps -o comm= -p "$pid" 2>/dev/null | xargs basename 2>/dev/null || echo "pid-$pid")
  rss_mb=$(ps -o rss= -p "$pid" 2>/dev/null | awk '{printf "%.2f", ($1+0)/1024.0}') || rss_mb="0.00"
  if fp_mb=$(parse_footprint_mb "$pid"); then
    mem_mb="$fp_mb"
    src="footprint"
  else
    mem_mb="$rss_mb"
    src="rss"
  fi
  avg_cpu=$(awk -v s="${CPU_SUM[$i]}" -v n="$SAMPLES" 'BEGIN {printf "%.2f", s/n}')
  max_cpu=$(awk -v m="${CPU_MAX[$i]}" 'BEGIN {printf "%.2f", m}')

  TOTAL_MB=$(awk -v a="$TOTAL_MB" -v b="$mem_mb" 'BEGIN {printf "%.2f", a+b}')
  TOTAL_AVG_CPU=$(awk -v a="$TOTAL_AVG_CPU" -v b="$avg_cpu" 'BEGIN {printf "%.2f", a+b}')

  printf "%-7s %-16s %-11s %-8s %-9s %-9s\n" "$pid" "$name" "$mem_mb" "$src" "$avg_cpu" "$max_cpu"
  row="{\"pid\":$pid,\"name\":\"$name\",\"mem_mb\":$mem_mb,\"source\":\"$src\",\"avg_cpu\":$avg_cpu,\"max_cpu\":$max_cpu}"
  if [ -z "$JSON_ROWS" ]; then JSON_ROWS="$row"; else JSON_ROWS="$JSON_ROWS,$row"; fi
done

echo "--------------------------------------------------------------------"
printf "%-24s %-11s %-8s %-9s\n" "TOTAL" "$TOTAL_MB" "mixed" "$TOTAL_AVG_CPU"
echo "Budgets: max_total_mb=${MAX_TOTAL_MB} max_avg_cpu=${MAX_CPU}%"

if awk -v a="$TOTAL_MB" -v b="$MAX_TOTAL_MB" 'BEGIN {exit !(a > b)}'; then
  echo "FAIL: total memory ${TOTAL_MB}MB exceeds budget ${MAX_TOTAL_MB}MB" >&2
  FAIL=1
fi
if awk -v a="$TOTAL_AVG_CPU" -v b="$MAX_CPU" 'BEGIN {exit !(a > b)}'; then
  echo "FAIL: total idle CPU ${TOTAL_AVG_CPU}% exceeds budget ${MAX_CPU}%" >&2
  FAIL=1
fi

if [ -n "$JSON_OUT" ]; then
  mkdir -p "$(dirname "$JSON_OUT")"
  cat > "$JSON_OUT" <<EOF
{"timestamp":"$(date -u '+%Y-%m-%dT%H:%M:%SZ')","mode":"$MODE","preset":"$PRESET","samples":$SAMPLES,"total_mem_mb":$TOTAL_MB,"total_avg_cpu":$TOTAL_AVG_CPU,"max_total_mb":$MAX_TOTAL_MB,"max_cpu":$MAX_CPU,"app_mb":${APP_MB:-null},"passed":$([ "$FAIL" -eq 0 ] && echo true || echo false),"processes":[$JSON_ROWS]}
EOF
  echo "Wrote JSON baseline: $JSON_OUT"
fi

if [ "$FAIL" -eq 0 ]; then
  echo "PASS: perf-gate ($PRESET)"
fi
exit "$FAIL"
