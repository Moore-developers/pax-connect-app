#!/usr/bin/env bash
# Capture live phys_footprint, CPU%, and RSS for running Pax Connect processes.
# Usage: ./scripts/perf-budget.sh [demo|release|all]
set -euo pipefail

MODE="${1:-all}"
case "$MODE" in
  demo)    PATTERN="build/DerivedData/Build/Products/Debug/PaxConnect.app" ;;
  release) PATTERN="/Applications/PaxConnect.app" ;;
  all)     PATTERN="PaxConnect.app/Contents/MacOS/(PaxConnect|pax-connectd|pax-core)" ;;
  *)       echo "Usage: $0 [demo|release|all]" >&2; exit 2 ;;
esac

PIDS=$(pgrep -f "$PATTERN" || true)
if [ -z "$PIDS" ]; then
  echo "No matching Pax Connect processes found (mode=$MODE)."
  exit 0
fi

echo "=== Process Summary (mode=$MODE) ==="
printf "%-7s %-6s %-10s %s\n" "PID" "%CPU" "RSS(MB)" "COMMAND"
for pid in $PIDS; do
  ps -o pid=,%cpu=,rss=,command= -p "$pid" 2>/dev/null | awk '{printf "%-7s %-6s %-10.1f ", $1, $2, $3/1024; for(i=4;i<=NF;i++) printf "%s ", $i; print ""}'
done

echo ""
echo "=== Physical Footprint (footprint) ==="
for pid in $PIDS; do
  name=$(ps -o comm= -p "$pid" 2>/dev/null | xargs basename 2>/dev/null || echo "pid-$pid")
  summary=$(footprint "$pid" 2>/dev/null | awk '/Footprint:|phys_footprint:/ {print}' | tr '\n' ' ')
  echo "[$pid] $name: $summary"
done
