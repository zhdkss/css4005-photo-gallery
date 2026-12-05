#!/usr/bin/env bash
# MySQL failover drill (RTO 4 h, RPO 1 h):
#  stop primary VM -> promote replica -> re-point the k8s "mysql" EndpointSlice -> app ready again.
# Prints measured downtime (first failed /readyz to first good one) and data loss.
set -euo pipefail
cd "$(dirname "$0")/.."
PREFIX="${PREFIX:-ci-dias-abris-5261}"; REPLICA_IP="${REPLICA_IP:-10.80.21.10}"
URL=$(./alb-url.sh); mkdir -p ../evidence; K=./kctl.sh

echo "== write a marker photo just before the failure"
MARK="failover-marker-$(date +%s)"
curl -skf -X POST "$URL/api/items" -H 'content-type: application/json' -d "{\"title\":\"$MARK\"}"; echo
BEFORE=$(curl -sk "$URL/metrics" | awk '/^items_total /{print int($2)}')
./ssm-run.sh mysql-replica "mysql -e 'SHOW REPLICA STATUS\G' | grep -E 'Running:|Seconds_Behind|Executed_Gtid'"

drills/probe.sh 900 /readyz > ../evidence/probe-db-failover.csv &
PROBE=$!; sleep 5
T0=$(date +%s)
PRIMARY=$(aws ec2 describe-instances --filters "Name=tag:Role,Values=mysql-primary" "Name=tag:Project,Values=$PREFIX" \
  "Name=instance-state-name,Values=running" --query 'Reservations[].Instances[].InstanceId' --output text)
echo "== $(date -Is) stopping primary $PRIMARY"
aws ec2 stop-instances --instance-ids "$PRIMARY" >/dev/null
aws ec2 wait instance-stopped --instance-ids "$PRIMARY"
T1=$(date +%s)

echo "== $(date -Is) promoting replica"
./ssm-run.sh mysql-replica "mysql -e \"STOP REPLICA; RESET REPLICA ALL; SET PERSIST super_read_only=OFF; SET PERSIST read_only=OFF; SELECT @@hostname, @@read_only\""
T2=$(date +%s)

echo "== $(date -Is) re-pointing mysql Service -> $REPLICA_IP"
$K -n photo-gallery patch endpointslice mysql-vm --type=json \
  -p "[{\"op\":\"replace\",\"path\":\"/endpoints/0/addresses/0\",\"value\":\"$REPLICA_IP\"}]"
until curl -skf -o /dev/null "$URL/readyz"; do sleep 1; done
T3=$(date +%s)
AFTER=$(curl -sk "$URL/metrics" | awk '/^items_total /{print int($2)}')
curl -sk "$URL/api/items?limit=100&offset=$((BEFORE>100 ? BEFORE-100 : 0))" | grep -q "$MARK" && LOST=no || LOST=yes
kill $PROBE 2>/dev/null || true

cat <<SUM | tee ../evidence/db-failover-summary.txt
DB failover drill $(date -Is)
  stop primary:            $((T1-T0)) s
  promote replica:         $((T2-T1)) s
  re-point + app ready:    $((T3-T2)) s
  TOTAL (RTO measured):    $((T3-T0)) s   (target RTO 4 h = 14400 s)
  items before/after:      $BEFORE / $AFTER
  marker row lost:         $LOST          (RPO 1 h; async replica)
Old primary stays STOPPED: rebuild it as the new replica (terraform taint/replace) before failing back.
SUM
