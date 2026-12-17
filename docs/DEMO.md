# Demo video script (≤ 10 min) — `ci-dias-abris-5261`

The assignment (§7) asks for a demo video of the **live** platform through the load balancer, including the
cluster (`kubectl`), when the resources are torn down by the defense. This is the shot list. Times are the
target length of each part in the final video; long waits (apply, destroy) happen **before** recording or are cut.

## Before recording (≈ 25 min, not filmed)

Git Bash in the repository root, Docker Desktop running, AWS Session Manager plugin installed.

1. Sign in: `aws login --profile final` (approve in the browser), then:
   ```bash
   export AWS_PROFILE=final AWS_DEFAULT_REGION=ap-southeast-2 PYTHONUTF8=1 MSYS_NO_PATHCONV=1
   aws sts get-caller-identity --query Account --output text
   ```
2. The platform is already running until the defense. Check it (skip step 3 if all is green):
   ```bash
   scripts/kctl.sh get nodes; curl -sk "$(scripts/alb-url.sh)/readyz"
   ```
   If `kctl.sh` / `ssm-run.sh` stop with `AccessDenied` (Run Command refused for the console session since
   2026-12-17, open finding in REPORT §10), use Session Manager instead, which still works:
   `aws ssm start-session --target <k3s-server instance id>`, then `sudo -i` and plain `kubectl …`.
3. Only if it was destroyed — platform and app (apply ≈ 4 min, nodes ≈ 2 min, deploy ≈ 3 min):
   ```bash
   terraform -chdir=terraform/envs/prod apply -auto-approve
   scripts/kctl.sh get nodes                       # repeat until 3 x Ready
   scripts/deploy-local.sh                         # ends with /info showing your name
   ```
4. Check the MySQL VMs finished their bootstrap (both lines must say `ready`):
   ```bash
   for r in mysql-primary mysql-replica clickhouse; do scripts/ssm-run.sh $r "tail -1 /var/log/bootstrap.log"; done
   ```
5. Second terminal: `scripts/grafana-tunnel.sh` (keep it open). Wait until `curl -s localhost:3000/api/health`
   returns `ok` (Grafana's first start takes 3–5 min).
6. Open in the browser (tabs in this order):
   - `https://<app_url>` (accept the self-signed certificate warning once)
   - `http://localhost:3000/d/ci-dias-abris-5261?orgId=1&from=now-15m&to=now&timezone=utc`
   - GitHub → Actions → the green run and the run blocked by secret-scan
   - [docs/architecture.svg](architecture.svg)
7. Set `URL=$(scripts/alb-url.sh)` in the recording terminal; make the terminal font large.

## Recording

### 1. Intro — 0:00–0:40
Show `docs/architecture.svg`, then `terraform/envs/prod/terraform.tfvars` (variant block).
> "Dias Abris, S23067703, CSS4005-ENG-2. Variant ci-dias-abris-5261: photo gallery, VPC 10.80.0.0/16, spiky
> traffic, RPO 1 h, RTO 4 h, $25 budget, self-hosted MySQL and ClickHouse, k3s on VMs, HPA at 60 %."

### 2. Infrastructure as code — 0:40–1:30
```bash
terraform -chdir=terraform/envs/prod output app_url
terraform -chdir=terraform/envs/prod state list | wc -l          # 122
cat evidence/timed-apply-readyz.txt
```
> "Everything is Terraform, 122 resources; from an empty account to a serving site takes about 6 minutes."

### 3. The app through the load balancer — 1:30–2:40
Browser tab 1: the page with your name and the pod that served it; refresh twice (the pod name changes).
```bash
curl -sk $URL/info; echo
curl -sk -X POST $URL/api/items -H 'content-type: application/json' -d '{"title":"Sunset","description":"demo"}'; echo
curl -sk -F "file=@docs/sample.png;type=image/png" $URL/api/items/1/attachment; echo
curl -skI $URL/api/items/1/attachment | grep -iE "^HTTP|^location"   # 307, X-Amz-Expires=300
```
> "Photos go to a private S3 bucket; the app only hands out presigned links valid for 300 seconds."

### 4. The cluster — 2:40–3:40
```bash
scripts/kctl.sh get nodes -L topology.kubernetes.io/zone
scripts/kctl.sh -n photo-gallery get deploy,pods,hpa,pdb -o wide
```
> "k3s: one tainted control-plane node and two agents in two zones from an auto scaling group;
> two replicas spread over the zones, HPA at 60 % CPU, a PodDisruptionBudget."

### 5. Self-healing — 3:40–5:00
Second shell (or `&`): probe the site every 0.5 s for 60 s; the summary prints at the end.
```bash
scripts/drills/probe.sh 60 > /dev/null &
sleep 5
scripts/kctl.sh -n photo-gallery delete pod $(scripts/kctl.sh -n photo-gallery get pods -l app=photo-gallery -o jsonpath='{.items[0].metadata.name}')
scripts/kctl.sh -n photo-gallery get pods -o wide
wait                                                              # "probe: N requests, 0 failed"
```
> "I kill a pod: the Deployment replaces it and the load balancer keeps serving — zero failed requests.
> Terminating a whole VM works the same way through the ASG; that drill is in the report."

### 6. Spiky load, HPA and Grafana — 5:00–6:40
Start the short load (one 4-minute spike):
```bash
docker run --rm -i -e URL=$URL -e SHORT=1 -v "$(pwd -W)/loadtest:/scripts" grafana/k6:latest run --quiet /scripts/spiky.js &
```
After ~60 s: `scripts/kctl.sh -n photo-gallery get hpa,pods -o wide` (replicas 2 → up to 8), then the Grafana tab:
request rate, p95 latency, HPA replicas, pod CPU. Leave k6 running.
> "Traffic is spiky, so scaling is target tracking: the HPA adds pods within a minute, the ASG adds nodes if
> the agents stay above 70 % CPU."

### 7. Self-hosted databases — 6:40–8:00
```bash
scripts/ssm-run.sh mysql-replica "mysql -e 'SHOW REPLICA STATUS\G' | grep -E 'Source_Host|Running:|Seconds_Behind'"
scripts/ssm-run.sh mysql-primary "mysql -e \"CREATE USER weak@localhost IDENTIFIED BY 'Password1'\"" # ERROR 1819
scripts/ssm-run.sh mysql-primary "systemctl list-timers --no-pager | grep -E 'mysql|ebs'"
scripts/ssm-run.sh clickhouse "clickhouse-client -q 'SELECT action, count() FROM gallery.events GROUP BY action'"
```
> "MySQL primary and replica on their own VMs with GTID replication over TLS; the password policy (15 chars +
> symbol) is enforced in MySQL; hourly dumps to S3 and hourly EBS snapshots meet the 1-hour RPO; failover
> and restore drills are in the report. ClickHouse records every change."

### 8. Monitoring, CI/CD — 8:00–9:15
```bash
aws cloudwatch describe-alarms --alarm-name-prefix ci-dias-abris-5261 \
  --query 'MetricAlarms[].[AlarmName,StateValue]' --output table
```
Then the GitHub Actions tabs: the green pipeline (lint/test → secret scan → IaC scan → build, Trivy, push), and the
run that secret-scan blocked.
> "Alarms on CPU above 80 % and more than 5 errors per minute go to SNS; every push is linted, tested, scanned
> and pushed with an immutable SHA tag; a leaked key stops the pipeline."

### 9. Teardown — 9:15–10:00
```bash
terraform -chdir=terraform/envs/prod destroy -auto-approve      # cut the wait (~5 min) — only after the defense
aws ec2 describe-instances --filters Name=tag:Project,Values=ci-dias-abris-5261 \
  Name=instance-state-name,Values=pending,running --query 'length(Reservations)'   # 0
```
> "Destroy removes everything in about 5 minutes; only the state bucket stays. That is how the platform
> stays under the $25 budget."

## After recording
- Upload the video (unlisted YouTube / Google Drive with link access) and put the link on the report cover.
- After the defense: `terraform destroy` (DLM snapshots are removed with their policy's retention; delete leftovers with
  `aws ec2 describe-snapshots --owner-ids self --filters Name=tag:Project,Values=ci-dias-abris-5261`), then the state bucket.
