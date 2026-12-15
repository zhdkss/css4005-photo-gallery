#!/usr/bin/env bash
# Hit the platform through the ALB every 0.5 s and log every response.
#   scripts/drills/probe.sh <seconds> [path] > evidence/probe-<drill>.csv
# Summary (total / failed / longest outage) is printed to stderr at the end.
set -uo pipefail
DUR="${1:-120}"; PATH_="${2:-/api/items?limit=1}"
URL="${URL:-$("$(dirname "$0")/../alb-url.sh")}"
end=$(( $(date +%s) + DUR )); total=0; fail=0; out_start=""; longest=0
echo "ts,http_code,seconds"
while [ "$(date +%s)" -lt "$end" ]; do
  r=$(curl -sk -o /dev/null -m 3 -w '%{http_code},%{time_total}' "$URL$PATH_" || echo "000,3")
  ts=$(date +%H:%M:%S.%N | cut -c1-12); echo "$ts,$r"
  total=$((total+1)); code=${r%%,*}
  if [[ "$code" != 2* ]]; then
    fail=$((fail+1)); [ -z "$out_start" ] && out_start=$(date +%s.%N)
  elif [ -n "$out_start" ]; then
    d=$(awk -v a="$(date +%s.%N)" -v b="$out_start" 'BEGIN{printf "%.1f", a-b}'); out_start=""
    longest=$(awk -v d="$d" -v l="$longest" 'BEGIN{print (d>l)?d:l}')
  fi
  sleep 0.5
done
echo "probe: $total requests, $fail failed, longest outage ${longest}s" >&2
