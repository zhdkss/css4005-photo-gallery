#!/usr/bin/env bash
# Node failure drill: cordon + drain one agent node while probing the site.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p ../evidence
K=./kctl.sh
echo "== before"; $K get nodes -L topology.kubernetes.io/zone; $K -n photo-gallery get pods -o wide
NODE=$($K get pods -n photo-gallery -l app=photo-gallery -o jsonpath='{.items[0].spec.nodeName}')
echo "== draining $NODE (probe running)"
drills/probe.sh 150 > ../evidence/probe-node-drain.csv &
PROBE=$!
sleep 10
$K cordon "$NODE"
$K drain "$NODE" --ignore-daemonsets --delete-emptydir-data --timeout=180s
sleep 30
echo "== after"; $K -n photo-gallery get pods -o wide
wait $PROBE
$K uncordon "$NODE"
