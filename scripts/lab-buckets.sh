#!/usr/bin/env bash
# AWS Academy Learner Lab only. The lab's service control policy denies
# s3:GetBucketObjectLockConfiguration, and the Terraform aws_s3_bucket resource
# reads it on every refresh, so the three buckets are created/removed here with
# the AWS CLI. Terraform still manages everything on them (versioning,
# encryption, public-access block, lifecycle, TLS-only policy) via data sources.
#
#   scripts/lab-buckets.sh create          # before terraform apply
#   scripts/lab-buckets.sh delete          # after terraform destroy (photos + logs)
#   scripts/lab-buckets.sh delete-state    # last step: the remote-state bucket
set -euo pipefail
PREFIX="${PREFIX:-ci-dias-abris-5261}"
REGION="${AWS_REGION:-ap-southeast-2}"

create() {
  for b in "$PREFIX-tfstate" "$PREFIX-photos" "$PREFIX-logs"; do
    if aws s3api head-bucket --bucket "$b" >/dev/null 2>&1; then
      echo "exists:  s3://$b"
    else
      aws s3api create-bucket --bucket "$b" --region "$REGION" >/dev/null
      echo "created: s3://$b"
    fi
  done
}

empty_and_delete() {
  local b="$1" batch
  aws s3api head-bucket --bucket "$b" >/dev/null 2>&1 || { echo "absent:  s3://$b"; return; }
  while :; do
    # JSON passed inline: a mktemp path is not readable by a Windows aws.exe
    batch=$(aws s3api list-object-versions --bucket "$b" --max-items 500 --output json \
      --query '{Objects: [Versions[].{Key:Key,VersionId:VersionId}, DeleteMarkers[].{Key:Key,VersionId:VersionId}][]}')
    grep -q '"Key"' <<<"$batch" || break
    aws s3api delete-objects --bucket "$b" --delete "$batch" >/dev/null
  done
  aws s3api delete-bucket --bucket "$b"
  echo "deleted: s3://$b"
}

case "${1:-}" in
  create) create ;;
  delete) empty_and_delete "$PREFIX-photos"; empty_and_delete "$PREFIX-logs" ;;
  delete-state) empty_and_delete "$PREFIX-tfstate" ;;
  *) echo "usage: $0 create|delete|delete-state" >&2; exit 2 ;;
esac
