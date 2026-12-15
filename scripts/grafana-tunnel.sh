#!/usr/bin/env bash
# Open Grafana (or Prometheus) on localhost through an SSM port-forwarding
# session to the k3s server: no SSH, no open ports, no public endpoint.
# The server reaches the Service ClusterIP through kube-proxy rules.
#
#   scripts/grafana-tunnel.sh                    # Grafana    -> http://localhost:3000
#   scripts/grafana-tunnel.sh prometheus 9090    # Prometheus -> http://localhost:9090
#
# Needs the AWS Session Manager plugin on the workstation.
set -euo pipefail
PREFIX="${PREFIX:-ci-dias-abris-5261}"
WHAT="${1:-grafana}"
LOCAL_PORT="${2:-3000}"

case "$WHAT" in
  grafana)    SVC=monitoring-grafana ;;
  prometheus) SVC=monitoring-kube-prometheus-prometheus ;;
  *) echo "usage: $0 [grafana|prometheus] [local-port]" >&2; exit 2 ;;
esac

IID=$(aws ec2 describe-instances \
  --filters "Name=tag:Role,Values=k3s-server" "Name=tag:Project,Values=$PREFIX" "Name=instance-state-name,Values=running" \
  --query 'Reservations[].Instances[].InstanceId' --output text | awk '{print $1}')
[ -n "$IID" ] || { echo "k3s server not running" >&2; exit 2; }

read -r IP PORT < <("$(dirname "$0")/ssm-run.sh" k3s-server \
  "KUBECONFIG=/etc/rancher/k3s/k3s.yaml kubectl -n monitoring get svc $SVC -o jsonpath='{.spec.clusterIP} {.spec.ports[0].port}'")
IP=${IP//[^0-9.]/}; PORT=${PORT//[^0-9]/}   # aws.exe text output ends in CRLF
echo "$SVC = $IP:$PORT -> http://localhost:$LOCAL_PORT"

exec aws ssm start-session --target "$IID" \
  --document-name AWS-StartPortForwardingSessionToRemoteHost \
  --parameters "{\"host\":[\"$IP\"],\"portNumber\":[\"$PORT\"],\"localPortNumber\":[\"$LOCAL_PORT\"]}"
