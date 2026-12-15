#!/usr/bin/env bash
# kubectl on the k3s server through SSM:   scripts/kctl.sh get pods -n photo-gallery -o wide
# (For an interactive session: aws ssm start-session --target <server-id>, then sudo kubectl ...)
set -euo pipefail
# printf %q keeps each argument intact on the remote shell (JSON patches, spaces, braces)
exec "$(dirname "$0")/ssm-run.sh" k3s-server "KUBECONFIG=/etc/rancher/k3s/k3s.yaml kubectl $(printf "%q " "$@")"
