#!/usr/bin/env bash
# Zone failure drill: take one AZ out of the cluster.
#   scripts/drills/zone-failure.sh ap-southeast-2a
# 1) cordon + drain every node in the zone, 2) remove the zone's app subnet from
# the agent ASG so no new node lands there, 3) probe the site the whole time,
# 4) restore. User-visible impact = failed probes in evidence/probe-zone-*.csv.
set -euo pipefail
cd "$(dirname "$0")/.."
ZONE="$1"; PREFIX="${PREFIX:-ci-dias-abris-5261}"; ASG="$PREFIX-asg-k3s-agents"
mkdir -p ../evidence; K=./kctl.sh
ALL_SUBNETS=$(aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG" --query 'AutoScalingGroups[0].VPCZoneIdentifier' --output text)
KEEP=$(aws ec2 describe-subnets --subnet-ids ${ALL_SUBNETS//,/ } --query "Subnets[?AvailabilityZone!='$ZONE'].SubnetId" --output text | tr '\t' ',')

echo "== before"; $K get nodes -L topology.kubernetes.io/zone; $K -n photo-gallery get pods -o wide
drills/probe.sh 300 > "../evidence/probe-zone-$ZONE.csv" &
PROBE=$!; sleep 10
T0=$(date +%s)
aws autoscaling update-auto-scaling-group --auto-scaling-group-name "$ASG" --vpc-zone-identifier "$KEEP"
for n in $($K get nodes -l "topology.kubernetes.io/zone=$ZONE" -o name); do
  $K cordon "$n"
  $K drain "$n" --ignore-daemonsets --delete-emptydir-data --timeout=180s || true
done
echo "== zone $ZONE drained in $(( $(date +%s) - T0 )) s"
sleep 60
echo "== during"; $K get nodes -L topology.kubernetes.io/zone; $K -n photo-gallery get pods -o wide; $K -n photo-gallery get hpa
wait $PROBE
echo "== restore"
aws autoscaling update-auto-scaling-group --auto-scaling-group-name "$ASG" --vpc-zone-identifier "$ALL_SUBNETS"
for n in $($K get nodes -l "topology.kubernetes.io/zone=$ZONE" -o name); do $K uncordon "$n"; done
