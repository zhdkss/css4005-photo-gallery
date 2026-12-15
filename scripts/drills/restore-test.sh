#!/usr/bin/env bash
# Restore test: newest logical backup from S3 -> fresh database on the writable node,
# verify row counts, time it against RTO 4 h. sql_log_bin=0 so nothing replicates.
set -euo pipefail
cd "$(dirname "$0")/.."
PREFIX="${PREFIX:-ci-dias-abris-5261}"; ROLE="${ROLE:-mysql-primary}"
mkdir -p ../evidence
./ssm-run.sh "$ROLE" "set -euo pipefail; export AWS_DEFAULT_REGION=ap-southeast-2
B=${PHOTOS_BUCKET:-$PREFIX-photos-syd}
KEY=\$(aws s3api list-objects-v2 --bucket \$B --prefix backups/mysql/ --query 'sort_by(Contents,&LastModified)[-1].Key' --output text)
echo \"backup: s3://\$B/\$KEY\"
T0=\$(date +%s.%N)
mysql -e 'SET sql_log_bin=0; DROP DATABASE IF EXISTS gallery_restore_test; CREATE DATABASE gallery_restore_test'
aws s3 cp s3://\$B/\$KEY - | gunzip | mysql --init-command='SET sql_log_bin=0' gallery_restore_test
T1=\$(date +%s.%N)
echo \"restored rows : \$(mysql -NBe 'SELECT COUNT(*) FROM gallery_restore_test.items')\"
echo \"live rows     : \$(mysql -NBe 'SELECT COUNT(*) FROM gallery.items')\"
echo \"latest restored photo: \$(mysql -NBe 'SELECT id, title, created_at FROM gallery_restore_test.items ORDER BY id DESC LIMIT 1')\"
echo \"restore took  : \$(awk -v a=\$T1 -v b=\$T0 'BEGIN{printf \"%.1f\", a-b}') s  (RTO 4 h = 14400 s)\"
mysql -e 'SET sql_log_bin=0; DROP DATABASE gallery_restore_test'" | tee ../evidence/restore-test.txt
