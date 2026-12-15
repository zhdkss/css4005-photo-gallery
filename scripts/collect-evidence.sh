#!/usr/bin/env bash
# Re-collects the read-only evidence files in evidence/ from the running platform
# (report sections 3, 4, 6, 7, 8, 9, 11, 12). Drills, the load test and the
# rotation have their own scripts. Never prints a secret value.
#   scripts/collect-evidence.sh            # all
#   scripts/collect-evidence.sh net iam    # some groups
set -uo pipefail
cd "$(dirname "$0")/.."
PREFIX="${PREFIX:-ci-dias-abris-5261}"
E=evidence
TF="terraform -chdir=terraform/envs/prod"
tfo() { MSYS_NO_PATHCONV= $TF output "$@" 2>/dev/null | tr -d '\r'; }
ssm() { scripts/ssm-run.sh "$@" 2>&1 | tr -d '\r'; }
k() { scripts/kctl.sh "$@" 2>&1 | tr -d '\r'; }
want() { [ -z "${GROUPS_:-}" ] || [[ " $GROUPS_ " == *" $1 "* ]]; }
GROUPS_="$*"

if want net; then
  echo "== net"
  tfo subnet_plan > $E/net-subnet-plan.txt
  tfo security_rule_table > $E/net-security-rules.txt
  aws ec2 describe-route-tables --filters Name=tag:Project,Values=$PREFIX \
    --query 'RouteTables[].{Name:Tags[?Key==`Name`]|[0].Value,Routes:Routes[].[DestinationCidrBlock||DestinationPrefixListId,GatewayId||NetworkInterfaceId||InstanceId]}' \
    --output yaml | tr -d '\r' > $E/net-route-tables.txt
  aws ec2 describe-network-acls --filters Name=tag:Name,Values=$PREFIX-nacl-db \
    --query 'NetworkAcls[].Entries[].[Egress,RuleNumber,Protocol,PortRange.From,PortRange.To,CidrBlock,RuleAction]' \
    --output table | tr -d '\r' > $E/net-nacl-db.txt
  ALB=$(tfo -raw alb_dns_name); NAT=$(tfo -raw nat_instance_id)
  NATIP=$(aws ec2 describe-instances --instance-ids "$NAT" --query 'Reservations[0].Instances[0].PrivateIpAddress' --output text | tr -d '\r')
  {
    echo "### from the internet: TCP 3306 to the ALB DNS name (the DB has no public IP at all)"
    timeout 6 bash -c "</dev/tcp/$ALB/3306" 2>/dev/null && echo OPEN || echo "BLOCKED (timeout)"
    echo "### from the public tier (NAT instance $NAT, $NATIP) to mysql-primary 10.80.20.10:3306"
    ssm nat "timeout 5 bash -c '</dev/tcp/10.80.20.10/3306' 2>/dev/null && echo OPEN || echo BLOCKED" | grep -E "OPEN|BLOCKED" | head -1
    echo "### from the app tier (k3s server 10.80.10.10) to 10.80.20.10:3306 (allowed by sg-db + NACL)"
    ssm k3s-server "timeout 5 bash -c '</dev/tcp/10.80.20.10/3306' 2>/dev/null && echo OPEN || echo BLOCKED" | grep -E "OPEN|BLOCKED" | head -1
  } > $E/net-db-reachability.txt
fi

if want compute; then
  echo "== compute"
  aws ec2 describe-instances --filters Name=tag:Project,Values=$PREFIX Name=instance-state-name,Values=running \
    --query 'Reservations[].Instances[].[Tags[?Key==`Name`]|[0].Value,InstanceType,Placement.AvailabilityZone,PrivateIpAddress,IamInstanceProfile.Arn]' \
    --output table | tr -d '\r' | sed -E 's#arn:aws:iam::[0-9]+:instance-profile/##' > $E/instances.txt
  k get nodes -o wide -L topology.kubernetes.io/zone > $E/k8s-nodes.txt
  {
    k -n photo-gallery get deploy,rs,pods,svc,ingress,hpa,pdb -o wide
    echo "### secrets mounted as files (no values)"
    k -n photo-gallery exec deploy/photo-gallery -- ls -ln /run/secrets/app/
    echo "### pod security context"
    k -n photo-gallery get deploy photo-gallery -o jsonpath='{.spec.template.spec.securityContext}{"\n"}{.spec.template.spec.containers[0].securityContext}{"\n"}'
  } > $E/k8s-workload.txt
  {
    echo "### k3s server: listening sockets (no sshd)"
    ssm k3s-server "ss -Htlnp | awk '{split(\$NF,a,\"\\\"\"); print \$4, a[2]}' | sort -u"
    echo "### sshd"
    ssm k3s-server "systemctl is-active ssh sshd 2>/dev/null; true"
    echo "### IMDSv2 required"
    ssm k3s-server 'echo "IMDSv1 GET -> HTTP $(curl -s -o /dev/null -w %{http_code} http://169.254.169.254/latest/meta-data/)"'
    echo "### unattended-upgrades"
    ssm k3s-server "systemctl is-enabled unattended-upgrades"
  } | grep -v "^SSM command\|^$" > $E/hardening-k3s-server.txt
  {
    echo "### mysql-primary: listening sockets"
    ssm mysql-primary "ss -Htlnp | awk '{split(\$NF,a,\"\\\"\"); print \$4, a[2]}' | sort -u"
    echo "### mysqld runs as"
    ssm mysql-primary "ps -o user=,comm= -C mysqld"
    echo "### data volume"
    ssm mysql-primary "df -h /var/lib/mysql | tail -1; lsblk -no NAME,SIZE,MOUNTPOINT | grep mysql"
    echo "### password policy: weak password rejected"
    ssm mysql-primary "mysql -e \"CREATE USER weak@localhost IDENTIFIED BY 'Password1'\" 2>&1; mysql -e \"SHOW VARIABLES LIKE 'validate_password%'\""
    echo "### require SSL for repl"
    ssm mysql-primary "mysql -N -e \"SELECT user,host,ssl_type FROM mysql.user WHERE user='repl'\""
    echo "### grants"
    ssm mysql-primary "for u in \"'app_rw'@'10.80.10.0/255.255.254.0'\" \"'app_ro'@'10.80.10.0/255.255.254.0'\" \"'admin'@'localhost'\"; do mysql -N -e \"SHOW GRANTS FOR \$u\"; done"
  } | grep -v "^SSM command\|^$" > $E/hardening-mysql.txt
fi

if want storage; then
  echo "== storage"
  B=$(tfo -raw bucket)
  {
    for c in get-bucket-versioning get-bucket-lifecycle-configuration get-public-access-block get-bucket-encryption get-bucket-policy; do
      echo "### aws s3api $c --bucket $B"; aws s3api $c --bucket "$B" --output json | tr -d '\r'
    done
  } > $E/storage-s3.txt
  { aws dlm get-lifecycle-policies --query 'Policies[].[PolicyId,Description,State]' --output text
    aws ec2 describe-snapshots --owner-ids self --filters Name=tag:Project,Values=$PREFIX \
      --query 'sort_by(Snapshots,&StartTime)[].[StartTime,SnapshotId,VolumeId,State,Tags[?Key==`Name`]|[0].Value,Tags[?Key==`SnapshotCreator`]|[0].Value,Tags[?Key==`aws:dlm:expirationTime`]|[0].Value]' --output table
  } | tr -d '\r' > $E/snapshots.txt
  aws s3 ls "s3://$B/backups/mysql/" --recursive | tr -d '\r' > $E/backups-s3.txt
fi

if want db; then
  echo "== db"
  ssm mysql-replica "mysql -e 'SHOW REPLICA STATUS\G'" | grep -E "Source_Host|Replica_IO_Running:|Replica_SQL_Running:|Source_SSL_Allowed|Seconds_Behind_Source|Retrieved_Gtid_Set|Executed_Gtid_Set|Auto_Position" > $E/db-replication.txt
fi

if want iam; then
  echo "== iam / secrets / registry"
  tfo least_privilege_policies > $E/iam-least-privilege.txt
  aws ssm describe-parameters --parameter-filters Key=Name,Option=BeginsWith,Values=/$PREFIX/ \
    --query 'Parameters[].[Name,Type,KeyId]' --output table | tr -d '\r' > $E/secrets-ssm.txt
  { aws ecr describe-images --repository-name "$PREFIX/photo-gallery" --query 'imageDetails[].[imageTags[0],imagePushedAt,imageSizeInBytes]' --output table
    aws ecr describe-repositories --repository-names "$PREFIX/photo-gallery" --query 'repositories[0].[imageTagMutability,imageScanningConfiguration.scanOnPush,encryptionConfiguration.encryptionType]' --output text
  } | tr -d '\r' > $E/ecr-images.txt
  (MSYS_NO_PATHCONV= $TF state list 2>/dev/null | wc -l) > $E/terraform-state-count.txt
fi

if want monitoring; then
  echo "== monitoring"
  aws cloudwatch describe-alarms --alarm-name-prefix "$PREFIX-" \
    --query 'MetricAlarms[].[AlarmName,StateValue,Threshold,ComparisonOperator,EvaluationPeriods,Period]' --output table | tr -d '\r' > $E/alarms.txt
fi
echo "done: $(date -u +%FT%TZ)"
