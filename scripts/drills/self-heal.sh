#!/usr/bin/env bash
# Self-healing demo: kill a pod, then terminate an agent VM; the ALB keeps serving,
# the Deployment replaces the pod and the ASG replaces the VM.
set -euo pipefail
cd "$(dirname "$0")/.."
PREFIX="${PREFIX:-ci-dias-abris-5261}"; ASG="$PREFIX-asg-k3s-agents"; K=./kctl.sh
mkdir -p ../evidence
drills/probe.sh 420 > ../evidence/probe-self-heal.csv &
PROBE=$!; sleep 10
POD=$($K -n photo-gallery get pods -l app=photo-gallery -o jsonpath='{.items[0].metadata.name}')
echo "== deleting pod $POD"; $K -n photo-gallery delete pod "$POD" --wait=false
sleep 20; $K -n photo-gallery get pods -o wide
IID=$(aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG" --query 'AutoScalingGroups[0].Instances[0].InstanceId' --output text)
echo "== terminating agent $IID (desired capacity unchanged)"
aws autoscaling terminate-instance-in-auto-scaling-group --instance-id "$IID" --no-should-decrement-desired-capacity
for i in $(seq 1 30); do
  aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG" \
    --query 'AutoScalingGroups[0].Instances[].[InstanceId,AvailabilityZone,LifecycleState,HealthStatus]' --output text
  echo ---; sleep 10
done
$K get nodes -L topology.kubernetes.io/zone; $K -n photo-gallery get pods -o wide
wait $PROBE
