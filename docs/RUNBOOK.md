# Runbook — build, prove, tear down

Everything below runs from your laptop (Git Bash / WSL / Linux / macOS) with the
AWS CLI v2, Terraform ≥ 1.10, `jq`, `curl`, `python3`, optionally `k6`.
All commands are run from the repository root. Prefix: `ci-dias-abris-5261`.

> **Cost discipline (variant cap $25/month).** The full platform costs about
> **~$0.21/hour** in ap-southeast-2 while it runs (see REPORT §13). Build → collect evidence → `terraform destroy`
> on the same day. Never leave it running overnight.

## 0. One-time account setup (day 1, before any resource)

1. Root MFA on, an IAM admin user/role with MFA for daily work.
2. Billing → Budgets: a zero-spend budget (the $25 budget is created by Terraform).
3. `aws login --profile final` (or `aws configure`), region `ap-southeast-2`, and check: `aws sts get-caller-identity`.
4. State bucket:
   ```bash
   terraform -chdir=terraform/bootstrap init
   terraform -chdir=terraform/bootstrap apply          # creates ci-dias-abris-5261-state
   ```
5. In `terraform/envs/prod/terraform.tfvars` set `github_repo = "<you>/<repo>"`.
   Since 2025 GitHub may put immutable owner/repo IDs in the OIDC `sub`; set `github_repo_ids` too
   (`<owner>@<owner_id>/<repo>@<repo_id>`, see CloudTrail `AssumeRoleWithWebIdentity` if the first deploy is denied).
   Learner Lab (development only): `use_lab_role = true`, `github_repo = ""`.
6. In `k8s/app/configmap.yaml` set `APP_OWNER` to your full name and student ID.

## 1. Build the platform (timed — R11 reproducibility)

```bash
mkdir -p evidence
export TF_VAR_alert_email="you@example.com"     # alarms + budget; confirm the SNS e-mail
terraform -chdir=terraform/envs/prod init
time terraform -chdir=terraform/envs/prod apply -auto-approve | tee evidence/apply-1.txt
terraform -chdir=terraform/envs/prod output                      # app_url, ids, subnet plan, rule table
```
VMs need ~5–8 min after `apply` to finish their startup scripts (k3s, MySQL, Helm charts).
Watch: `scripts/kctl.sh get nodes -L topology.kubernetes.io/zone` and
`scripts/ssm-run.sh mysql-replica "tail -5 /var/log/bootstrap.log"`.

## 2. First deploy

GitHub repo → Settings → Variables: `DEPLOY_ENABLED=true`, `AWS_ROLE_ARN=<terraform output -raw ci_role_arn>`.
(Learner Lab: Secrets `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_SESSION_TOKEN` from *AWS Details*, refreshed each session, and leave `AWS_ROLE_ARN` empty.)
Create the environment `production`. Push to `main` → the `ci` workflow builds, scans, pushes and deploys.

Smoke test:
```bash
URL=$(scripts/alb-url.sh)
curl -sk $URL/readyz ; curl -sk $URL/info
curl -sk -X POST $URL/api/items -H 'content-type: application/json' -d '{"title":"Sunset","description":"first photo"}'
curl -sk -F "file=@docs/sample.png;type=image/png" $URL/api/items/1/attachment
curl -skI $URL/api/items/1/attachment          # 307 -> presigned S3 URL (X-Amz-Expires=300)
```

## 3. Evidence checklist (one section of REPORT.md each)

| Report § | Command(s) |
|---|---|
| 3 Networking | `terraform output subnet_plan security_rule_table`; `aws ec2 describe-route-tables --filters Name=tag:Project,Values=ci-dias-abris-5261 --output table`; `aws ec2 describe-network-acls --filters Name=tag:Name,Values=ci-dias-abris-5261-nacl-db --output table` |
| 3 DB unreachable | from the internet: `nc -vz -w 5 <ALB-DNS> 3306` (timeout) — the DB has no public IP at all; from the public tier: `scripts/ssm-run.sh nat "timeout 5 bash -c '</dev/tcp/10.80.20.10/3306' && echo OPEN \|\| echo BLOCKED"`; from the app tier (allowed): `scripts/ssm-run.sh k3s-server "timeout 5 bash -c '</dev/tcp/10.80.20.10/3306' && echo OPEN"` |
| 4 Hardening | `scripts/ssm-run.sh k3s-server "systemctl status k3s --no-pager; ss -tulpn"`; `scripts/ssm-run.sh mysql-primary "systemctl status mysql --no-pager; ss -tulpn; ps -o user,comm -C mysqld"` |
| 4 Cluster | `scripts/kctl.sh get nodes -o wide -L topology.kubernetes.io/zone` |
| 4 Workload | `scripts/kctl.sh -n photo-gallery get deploy,rs,pods,svc,ingress,hpa,pdb -o wide`; `scripts/kctl.sh -n photo-gallery describe deploy photo-gallery` |
| 4 Rolling + rollback | push a commit (new SHA) while `scripts/drills/probe.sh 300 > evidence/probe-rollout.csv` runs; `scripts/kctl.sh -n photo-gallery rollout history deploy/photo-gallery`; run workflow **rollback** |
| 4 Node drill | `scripts/drills/node-drain.sh` |
| 5 Load test | `k6 run -e URL=$(scripts/alb-url.sh) loadtest/spiky.js` + `scripts/kctl.sh -n photo-gallery get hpa` every 30 s + Grafana/CloudWatch screenshots |
| 5 Self-healing | `scripts/drills/self-heal.sh` |
| 6 Storage | `aws s3api get-bucket-versioning / get-bucket-lifecycle-configuration / get-public-access-block / get-bucket-encryption --bucket ci-dias-abris-5261-photos-syd`; presigned URL works, after 300 s returns `AccessDenied: Request has expired`; `aws ec2 describe-snapshots --owner-ids self --filters Name=tag:Project,Values=ci-dias-abris-5261 --query 'Snapshots[].[StartTime,VolumeId,State]' --output table` |
| 7 Replication | `scripts/ssm-run.sh mysql-replica "mysql -e 'SHOW REPLICA STATUS\G'"` |
| 7 Roles | see "Denied actions" below |
| 7 Password policy | `scripts/ssm-run.sh mysql-primary "mysql -e \"CREATE USER weak@localhost IDENTIFIED BY 'Password1'\""` → ERROR 1819; `curl -sk -X POST $URL/api/admin/check-password -H 'content-type: application/json' -d '{"password":"Password1"}'` |
| 7 Backups / restore / failover | `aws s3 ls s3://ci-dias-abris-5261-photos-syd/backups/mysql/ --recursive`; `scripts/drills/restore-test.sh`; `scripts/drills/db-failover.sh` |
| 8 Secrets | `terraform output secret_parameter_names`; `aws ssm describe-parameters --parameter-filters Key=Name,Option=BeginsWith,Values=/ci-dias-abris-5261/ --output table`; on the server: `kubectl -n photo-gallery exec deploy/photo-gallery -- ls -ln /run/secrets/app/`; `scripts/rotate-app-rw.sh` |
| 9 CI/CD | screenshots: a green run; a run blocked by a check (push a fake `AKIA…` key on a branch → gitleaks fails); the deploy job log |
| 11 Reproducibility | `time terraform destroy -auto-approve`, then `time terraform apply -auto-approve` |
| 12 Monitoring | Grafana via SSM port forwarding to the server + `kubectl -n monitoring port-forward svc/monitoring-grafana 3000:80`; CloudWatch dashboard `ci-dias-abris-5261-platform`; alarm firing → resolving: `kubectl -n photo-gallery scale deploy/photo-gallery --replicas=0` (unhealthy-targets + 5xx alarms fire), then `--replicas=2` (OK) |
| 12 request_id | `curl -skI $URL/api/items \| grep -i x-request-id` → `scripts/trace-request.sh "<id>"` (ALB logs arrive within ~5 min); saved query `ci-dias-abris-5261/follow-one-request_id` |
| 13 Zone drill | `scripts/drills/zone-failure.sh ap-southeast-2b` |
| 13 Cost | Billing → Cost Explorer filtered by tag `Project=ci-dias-abris-5261`; Budgets screenshot |

### Denied actions per role (R7)
`app_rw` / `app_ro` exist only for the app subnets (`'app_ro'@'10.80.10.0/255.255.254.0'`), so test them
from a throw-away pod (its traffic leaves through a node IP). On the server (`aws ssm start-session --target <server-id>`, then `sudo -i`):
```bash
RO=$(aws ssm get-parameter --with-decryption --name /ci-dias-abris-5261/db/app_ro --query Parameter.Value --output text)
RW=$(aws ssm get-parameter --with-decryption --name /ci-dias-abris-5261/db/app_rw --query Parameter.Value --output text)
kubectl run dbtest --rm -i --restart=Never --image=mysql:8.0 --env=RO="$RO" --env=RW="$RW" -- bash -c '
  mysql -h mysql-ro.photo-gallery.svc -u app_ro -p"$RO" gallery -e "DELETE FROM items"           # ERROR 1142 DELETE command denied
  mysql -h mysql.photo-gallery.svc    -u app_rw -p"$RW" gallery -e "DROP TABLE items"            # ERROR 1142 DROP command denied
  mysql -h mysql.photo-gallery.svc    -u app_rw -p"$RW" -e "CREATE USER x IDENTIFIED BY \"Xx1!xxxxxxxxxxxx\""  # ERROR 1227
  mysql -h mysql-ro.photo-gallery.svc -u app_ro -p"$RO" gallery -e "SELECT COUNT(*) FROM items"  # allowed'
```
`admin` is `'admin'@'localhost'` only: `mysql -h 10.80.20.10 -u admin` from a pod → ERROR 1045 (the app cannot use it).
Paste the error lines in the report (never the password).

## 4. Tear down (R12 teardown proof)

```bash
time terraform -chdir=terraform/envs/prod destroy -auto-approve | tee evidence/destroy.txt
aws resourcegroupstaggingapi get-resources --tag-filters Key=Project,Values=ci-dias-abris-5261 --output table
aws ec2 describe-snapshots --owner-ids self --filters Name=tag:Project,Values=ci-dias-abris-5261 --query 'length(Snapshots)'
```
DLM snapshots are not Terraform-managed; delete leftovers with
`aws ec2 describe-snapshots --owner-ids self --filters Name=tag:Project,Values=ci-dias-abris-5261 --query 'Snapshots[].SnapshotId' --output text | xargs -n1 aws ec2 delete-snapshot --snapshot-id`.
Keep only the state bucket (destroy `terraform/bootstrap` after grading).
