#!/usr/bin/env bash
# Re-run the tail of a MySQL VM's own user-data (exporters, backup/metrics/
# snapshot timers, CloudWatch agent) after a first boot that stopped on apt
# because the NAT instance was not forwarding yet. Every step in that tail is
# idempotent. Runs the rendered user-data cloud-init stored on the VM.
#   scripts/resume-mysql-bootstrap.sh mysql-primary|mysql-replica
set -euo pipefail
exec "$(dirname "$0")/ssm-run.sh" "$1" '
set -euo pipefail
UD=$(ls /var/lib/cloud/instance/scripts/part-* /var/lib/cloud/instance/user-data.txt 2>/dev/null | head -1)
S=$(mktemp)
sed -n "1,/^param()/p" "$UD" > "$S"
echo "until curl -s -m 5 -o /dev/null http://ap-southeast-2.ec2.archive.ubuntu.com/ubuntu/dists/noble/InRelease; do sleep 5; done; apt-get update -y" >> "$S"
sed -n "/^# ---------- exporters/,\$p" "$UD" >> "$S"
bash "$S"; rc=$?; rm -f "$S"
systemctl list-timers --no-pager | grep -E "mysql|ebs"
exit $rc'
