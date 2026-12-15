#!/usr/bin/env bash
# Zero-downtime rotation of the app_rw MySQL password (MySQL 8 dual passwords):
#  1. new password -> SSM /PREFIX/db/app_rw_pending
#  2. primary: ALTER USER ... IDENTIFIED BY new RETAIN CURRENT PASSWORD  (old + new both work)
#  3. SSM /PREFIX/db/app_rw = new; server rebuilds the k8s Secret; rolling restart of the pods
#  4. primary: ALTER USER ... DISCARD OLD PASSWORD; delete the pending parameter
set -euo pipefail
cd "$(dirname "$0")"
PREFIX="${PREFIX:-ci-dias-abris-5261}"
HOSTPAT="${HOSTPAT:-10.80.10.0/255.255.254.0}"

NEW=$(python3 - <<'PY'
import secrets, string
sym = "!#%*+-=?^_~"
alphabet = string.ascii_letters + string.digits + sym
while True:
    p = "".join(secrets.choice(alphabet) for _ in range(24))
    if (sum(c in sym for c in p) >= 2 and any(c.isupper() for c in p)
            and any(c.islower() for c in p) and sum(c.isdigit() for c in p) >= 2):
        print(p); break
PY
)
aws ssm put-parameter --name "/$PREFIX/db/app_rw_pending" --type SecureString --value "$NEW" --overwrite >/dev/null
echo "[1/4] pending password stored in SSM"

./ssm-run.sh mysql-primary "PW=\$(aws ssm get-parameter --with-decryption --name /$PREFIX/db/app_rw_pending --query Parameter.Value --output text --region ap-southeast-2); \
  mysql -e \"ALTER USER 'app_rw'@'$HOSTPAT' IDENTIFIED BY '\$PW' RETAIN CURRENT PASSWORD\" && echo dual-password active"
echo "[2/4] primary accepts old and new password"

aws ssm put-parameter --name "/$PREFIX/db/app_rw" --type SecureString --value "$NEW" --overwrite >/dev/null
unset NEW
./ssm-run.sh k3s-server "/usr/local/sbin/sync-secrets.sh && KUBECONFIG=/etc/rancher/k3s/k3s.yaml kubectl -n photo-gallery rollout restart deploy/photo-gallery && KUBECONFIG=/etc/rancher/k3s/k3s.yaml kubectl -n photo-gallery rollout status deploy/photo-gallery --timeout=240s"
echo "[3/4] pods restarted with the new password (rolling, maxUnavailable=0)"

./ssm-run.sh mysql-primary "mysql -e \"ALTER USER 'app_rw'@'$HOSTPAT' DISCARD OLD PASSWORD\" && echo old password discarded"
aws ssm delete-parameter --name "/$PREFIX/db/app_rw_pending"
echo "[4/4] rotation complete $(date -Is)"
