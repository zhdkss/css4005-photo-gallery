#!/usr/bin/env bash
# MySQL failback after scripts/drills/db-failover.sh (old primary stopped, replica promoted):
#  1. start the old primary, make it a read-only GTID replica of the promoted node, wait until caught up
#  2. short write freeze: promoted node read-only, wait for 0 lag, promote the old primary again
#  3. re-point the k8s "mysql" EndpointSlice back, turn the other node into the replica again
# Measures the write freeze; /readyz is probed the whole time.
# Found on the first run (2026-12-15): writes failed with HTTP 500 after the switch until the
# app_rw connections on the demoted node were killed — now step 2 does that.
set -euo pipefail
cd "$(dirname "$0")/.."
PREFIX="${PREFIX:-ci-dias-abris-5261}"; PRIMARY_IP="${PRIMARY_IP:-10.80.20.10}"; REPLICA_IP="${REPLICA_IP:-10.80.21.10}"
URL=$(./alb-url.sh | tr -d '\r'); K=./kctl.sh
REGION="${AWS_DEFAULT_REGION:-ap-southeast-2}"
PW="PW=\$(aws ssm get-parameter --with-decryption --name /$PREFIX/db/repl --query Parameter.Value --output text --region $REGION)"
follow() { # $1 = source IP; run on the node that becomes the replica
  echo "$PW; mysql -e \"STOP REPLICA; RESET REPLICA ALL; SET PERSIST read_only=ON; SET PERSIST super_read_only=ON;
    CHANGE REPLICATION SOURCE TO SOURCE_HOST='$1', SOURCE_PORT=3306, SOURCE_USER='repl', SOURCE_PASSWORD='\$PW',
    SOURCE_AUTO_POSITION=1, SOURCE_SSL=1, GET_SOURCE_PUBLIC_KEY=1, SOURCE_CONNECT_RETRY=10; START REPLICA;\""
}
lag() { ./ssm-run.sh "$1" "mysql -e 'SHOW REPLICA STATUS\G' | grep -E 'Replica_IO_Running:|Replica_SQL_Running:|Seconds_Behind_Source'" | tr -d '\r' | grep -v '^SSM\|^$'; }

drills/probe.sh 900 /readyz > ../evidence/probe-db-failback.csv & PROBE=$!; sleep 5
OLD=$(aws ec2 describe-instances --filters "Name=tag:Role,Values=mysql-primary" "Name=tag:Project,Values=$PREFIX" \
  "Name=instance-state-name,Values=stopped" --query 'Reservations[].Instances[].InstanceId' --output text | tr -d '\r')
echo "== $(date -Is) starting the old primary $OLD"
aws ec2 start-instances --instance-ids "$OLD" >/dev/null; aws ec2 wait instance-status-ok --instance-ids "$OLD"
until ./ssm-run.sh mysql-primary "mysqladmin ping" 2>/dev/null | grep -q alive; do sleep 10; done

echo "== $(date -Is) old primary follows $REPLICA_IP (read-only)"
./ssm-run.sh mysql-primary "$(follow "$REPLICA_IP")" | grep -v '^SSM' || true
until lag mysql-primary | grep -q 'Seconds_Behind_Source: 0'; do sleep 5; done; lag mysql-primary

echo "== $(date -Is) write freeze: $REPLICA_IP read-only, promote $PRIMARY_IP"
T0=$(date +%s)
./ssm-run.sh mysql-replica "mysql -e 'SET PERSIST super_read_only=ON'" >/dev/null
sleep 3; lag mysql-primary
./ssm-run.sh mysql-primary "mysql -e \"STOP REPLICA; RESET REPLICA ALL; SET PERSIST super_read_only=OFF; SET PERSIST read_only=OFF; SELECT @@hostname, @@read_only\"" | grep -v '^SSM'
$K -n photo-gallery patch endpointslice mysql-vm --type=json \
  -p "[{\"op\":\"replace\",\"path\":\"/endpoints/0/addresses/0\",\"value\":\"$PRIMARY_IP\"}]"
# Pooled app connections still point at the demoted node through kube-proxy conntrack and
# get ERROR 1290 (read-only) on writes: drop them so the pool reconnects through the Service.
./ssm-run.sh mysql-replica "for id in \$(mysql -NBe \"SELECT id FROM information_schema.processlist WHERE user='app_rw'\"); do mysql -e \"KILL \$id\"; done" || true
until curl -skf -o /dev/null "$URL/readyz"; do sleep 1; done
T1=$(date +%s)

echo "== $(date -Is) $REPLICA_IP follows $PRIMARY_IP again"
./ssm-run.sh mysql-replica "$(follow "$PRIMARY_IP")" | grep -v '^SSM' || true
sleep 10; lag mysql-replica
kill $PROBE 2>/dev/null || true
echo "write freeze (failback): $((T1-T0)) s"
