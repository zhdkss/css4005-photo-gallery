#!/usr/bin/env bash
# Print the public HTTPS URL of the platform.
set -euo pipefail
PREFIX="${PREFIX:-ci-dias-abris-5261}"
echo "https://$(aws elbv2 describe-load-balancers --names "$PREFIX-alb" --query 'LoadBalancers[0].DNSName' --output text)"
