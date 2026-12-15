#!/usr/bin/env bash
# Follow one request from the ALB access log (S3) into the app pod logs (CloudWatch).
#   scripts/trace-request.sh "Root=1-6751...-..."      (value of X-Amzn-Trace-Id / x-request-id)
# Tip: curl -skI https://<alb>/api/items | grep -i x-request-id  gives you one.
set -euo pipefail
PREFIX="${PREFIX:-ci-dias-abris-5261}"
RID="$1"
echo "== ALB access log (s3://${LOGS_BUCKET:-$PREFIX-logs-syd}/alb/, last 2 h) =="
TODAY=$(date -u +%Y/%m/%d)
for key in $(aws s3api list-objects-v2 --bucket "${LOGS_BUCKET:-$PREFIX-logs-syd}" --prefix "alb/AWSLogs/" \
      --query "Contents[?contains(Key, '$TODAY')]|sort_by(@,&LastModified)[-24:].Key" --output text); do
  aws s3 cp "s3://${LOGS_BUCKET:-$PREFIX-logs-syd}/$key" - | gunzip | grep -F "$RID" || true
done
echo "== app logs (/$PREFIX/k8s/app, Logs Insights) =="
QID=$(aws logs start-query --log-group-name "/$PREFIX/k8s/app" \
  --start-time $(( $(date +%s) - 7200 )) --end-time "$(date +%s)" \
  --query-string "fields @timestamp, request_id, method, path, status, duration_ms, kubernetes.pod_name, kubernetes.host | filter request_id = '$RID' | sort @timestamp asc" \
  --query queryId --output text)
until [ "$(aws logs get-query-results --query-id "$QID" --query status --output text)" = "Complete" ]; do sleep 2; done
aws logs get-query-results --query-id "$QID" --output table --query 'results[*][*].[field,value]'
