#!/usr/bin/env bash
# Alarm drill: scale the app to 0 and send traffic -> the 5xx and unhealthy-target alarms go to ALARM;
# scale back to 2 -> both return to OK. Alarm states are polled every 30 s.
#   scripts/drills/alarm-drill.sh > evidence/alarm-drill.txt
set -euo pipefail
cd "$(dirname "$0")/.."
PREFIX="${PREFIX:-ci-dias-abris-5261}"; K=./kctl.sh
URL=$(./alb-url.sh | tr -d '\r')
A1="$PREFIX-5xx-above-5-per-min"; A2="$PREFIX-unhealthy-targets"
state() { echo "$(date -u +%T) $(aws cloudwatch describe-alarms --alarm-names "$A1" "$A2" \
  --query 'MetricAlarms[].[AlarmName,StateValue]' --output text | tr -d '\r' | tr '\n' ' ')"; }
traffic() { for _ in $(seq 1 20); do curl -sk -o /dev/null "$URL/api/items?limit=1"; done; }

echo "== $(date -u +%T) before"; state
$K -n photo-gallery scale deploy/photo-gallery --replicas=0
until state | grep -q "$A1	ALARM" && state | grep -q "$A2	ALARM"; do traffic; state; sleep 30; done
echo "== $(date -u +%T) both alarms in ALARM -> scale back to 2"
$K -n photo-gallery scale deploy/photo-gallery --replicas=2
$K -n photo-gallery rollout status deploy/photo-gallery --timeout=300s
until state | grep -q "$A1	OK" && state | grep -q "$A2	OK"; do state; sleep 30; done
echo "== $(date -u +%T) both alarms back to OK"; state
echo "== alarm history (state changes)"
for a in "$A1" "$A2"; do
  aws cloudwatch describe-alarm-history --alarm-name "$a" --history-item-type StateUpdate --max-records 4 \
    --query 'AlarmHistoryItems[].[Timestamp,AlarmName,HistorySummary]' --output text | tr -d '\r'
done
