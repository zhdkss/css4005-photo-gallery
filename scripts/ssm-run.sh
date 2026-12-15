#!/usr/bin/env bash
# Run a shell command on a platform VM through SSM Run Command (no SSH, no open ports).
#   scripts/ssm-run.sh <role-tag> "<command>"
#   roles: k3s-server | mysql-primary | mysql-replica | clickhouse | nat
set -euo pipefail
PREFIX="${PREFIX:-ci-dias-abris-5261}"
ROLE="$1"; shift
CMD="$*"

IID=$(aws ec2 describe-instances \
  --filters "Name=tag:Role,Values=$ROLE" "Name=tag:Project,Values=$PREFIX" "Name=instance-state-name,Values=running" \
  --query 'Reservations[].Instances[].InstanceId' --output text | awk '{print $1}')
[ -n "$IID" ] || { echo "no running instance with Role=$ROLE" >&2; exit 2; }

# AWS-RunShellScript runs under /bin/sh (dash: no pipefail, no [[ ]]), so ship the
# command base64-encoded and run it with bash; this also avoids any quoting issues.
PARAMS=$(python3 -c 'import base64,json,sys; c=base64.b64encode(sys.argv[1].encode()).decode(); print(json.dumps({"commands": ["echo " + c + " | base64 -d | bash"], "executionTimeout": ["900"]}))' "$CMD")
CID=$(aws ssm send-command --instance-ids "$IID" --document-name AWS-RunShellScript \
  --comment "$PREFIX $ROLE" --parameters "$PARAMS" --query Command.CommandId --output text)

STATUS=Pending
while [[ "$STATUS" =~ ^(Pending|InProgress|Delayed)$ ]]; do
  sleep 3
  STATUS=$(aws ssm get-command-invocation --command-id "$CID" --instance-id "$IID" --query Status --output text 2>/dev/null || echo Pending)
done
aws ssm get-command-invocation --command-id "$CID" --instance-id "$IID" --query StandardOutputContent --output text
ERR=$(aws ssm get-command-invocation --command-id "$CID" --instance-id "$IID" --query StandardErrorContent --output text)
[ -n "$ERR" ] && [ "$ERR" != "None" ] && echo "$ERR" >&2
[ "$STATUS" = "Success" ] || { echo "SSM command $CID on $ROLE ($IID) finished: $STATUS" >&2; exit 1; }
