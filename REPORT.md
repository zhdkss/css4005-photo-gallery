# CSS4005 Final Project Report — Photo gallery (`ci-dias-abris-5261`)

> **How to read the evidence.** Every claim links to the file that implements it.
> Blocks marked **`EVIDENCE TODO`** must be replaced with the real screenshot / command output
> after `terraform apply` (the exact command is given next to each one, and all of them are
> collected in [docs/RUNBOOK.md](docs/RUNBOOK.md) §3). Every screenshot must show the prefix
> `ci-dias-abris-5261`. Delete this note before exporting to PDF.

## 0. Cover

| | |
|---|---|
| Student | **TODO: Full name, student ID** |
| Course / stream | CSS4005-ENG-**TODO (1 / 2)** |
| Track | AWS Academy **Learner Lab** (`use_lab_role = true`: VMs use `LabInstanceProfile`; the least-privilege policies I would attach instead are in §8) |
| Region / zones | `us-east-1`, zones `us-east-1a`, `us-east-1b` |
| Repository | https://github.com/zhdkss/css4005-photo-gallery (public) |
| Demo video (if torn down) | **TODO: link** |
| Submission date | **TODO** |

## 1. Variant applied

All variant values live in one file, [terraform/envs/prod/terraform.tfvars](terraform/envs/prod/terraform.tfvars),
and CI checks that the copies outside Terraform agree with it ([tests/test_variant.py](tests/test_variant.py)).
`terraform output variant` prints the values as applied.

| Field | My value | Where it is applied (file / screenshot) |
|---|---|---|
| theme | Photo gallery | `APP_NAME=photo-gallery` in [k8s/app/configmap.yaml](k8s/app/configmap.yaml); items are photos: image-only uploads (415 otherwise), gallery home page, presigned download — [app/main.py](app/main.py) |
| resource_prefix | `ci-dias-abris-5261` | `prefix` in tfvars → every name + `default_tags { Project = ci-dias-abris-5261 }` in [versions.tf](terraform/envs/prod/versions.tf); SSM path `/ci-dias-abris-5261/...` |
| vpc_cidr | `10.80.0.0/16` | [modules/network/main.tf](terraform/modules/network/main.tf), subnets carved with `cidrsubnet(…, 8, n)` — table in §3 |
| traffic_pattern | spiky | HPA scale-up with 0 s stabilization, +100 %/15 s ([k8s/app/hpa.yaml](k8s/app/hpa.yaml)); ASG target tracking 70 % CPU, min 2 / max 4 ([modules/cluster/main.tf](terraform/modules/cluster/main.tf)); spike scenario [loadtest/spiky.js](loadtest/spiky.js) |
| rpo | 1 h | hourly DLM EBS snapshots + hourly `mysqldump` to S3 + async replica ([modules/database/main.tf](terraform/modules/database/main.tf), [scripts/userdata/mysql.sh.tftpl](scripts/userdata/mysql.sh.tftpl)); replica-lag alarm 300 s |
| rto | 4 h | timed drills [restore-test.sh](scripts/drills/restore-test.sh) and [db-failover.sh](scripts/drills/db-failover.sh) (§7) |
| monthly_budget_usd | 25 | own account: `aws_budgets_budget` 50/80/100 % actual + 100 % forecast ([modules/monitoring/main.tf](terraform/modules/monitoring/main.tf)); **Learner Lab** (Budgets API blocked, `enable_budget = !use_lab_role`): lab spend panel checked each session, platform destroyed after every session; k3s instead of EKS (ADR-0001), NAT instance (ADR-0002) |
| db_engine | mysql | MySQL 8.0 primary `10.80.20.10` (AZ a) + replica `10.80.21.10` (AZ b) on Ubuntu 24.04 VMs |
| clickhouse_required | yes | ClickHouse VM `10.80.20.20`, app writes every change as an event ([app/analytics.py](app/analytics.py), [clickhouse.sh.tftpl](scripts/userdata/clickhouse.sh.tftpl)) |
| cluster | managed-k8s-if-credits | built as **k3s-on-autoscaled-vms** (`cluster_build`), justified in [ADR-0001](docs/adr/0001-k3s-instead-of-eks.md) |
| hpa_cpu_target | 60 | `averageUtilization: 60` in [k8s/app/hpa.yaml](k8s/app/hpa.yaml) |
| password_min_length | 15 | MySQL `validate_password.length=15` ([mysql.sh.tftpl](scripts/userdata/mysql.sh.tftpl)); app `PASSWORD_MIN_LENGTH=15` ([configmap](k8s/app/configmap.yaml), [app/security.py](app/security.py)); generator [modules/passwords](terraform/modules/passwords/main.tf) + `terraform test`; CI `pytest` |
| password_require_symbol | yes | `validate_password.special_char_count=1`; app `PASSWORD_REQUIRE_SYMBOL=true`; generator `min_special = 2` |
| alert_cpu_pct | 80 | alarm `ci-dias-abris-5261-k8s-nodes-cpu-above-80`; dashboard annotation |
| alert_5xx_per_min | 5 | alarm `ci-dias-abris-5261-5xx-above-5-per-min` (ELB + target 5xx, 60 s sum) |
| backup_retention_days | 7 | DLM `retain_rule { interval = 7, DAYS }`; S3 lifecycle `backups/` expiration 7 days ([modules/storage/main.tf](terraform/modules/storage/main.tf)) |

## 2. Architecture

### 2.1 Diagram

![Architecture](docs/architecture.svg)

Two AZs (`us-east-1a/b`), three tiers each. Internet → **ALB** (public subnets, HTTPS) → Traefik
NodePort 30080 on the **k3s agents** (ASG, app subnets) → `photo-gallery` pods → **MySQL primary**
(db subnet a) / **replica** (db subnet b) and **ClickHouse** (db subnet a). Private egress
through one **NAT instance**, S3 traffic through the free **S3 gateway endpoint**. Images in
**ECR**, photos/backups in **S3**, secrets in **SSM Parameter Store**, metrics/logs to
**Prometheus/Grafana** in-cluster and **CloudWatch**, CI/CD in **GitHub Actions** (OIDC → SSM Run Command).

### 2.2 Shared responsibility

| AWS (provider) | Me (customer) |
|---|---|
| Physical data centres, hypervisor, the network between AZs | VPC design, subnets, routes, security groups, NACLs |
| EC2 hardware, EBS durability, S3 durability (11 9s) | OS of every VM: patching (`unattended-upgrades`), hardening, open ports |
| ALB, ACM, ECR, SSM, KMS, CloudWatch, IAM as services | Their configuration: listeners/TLS policy, IAM policies, bucket policy, encryption choices |
| Managed control plane — **only if EKS were used** | The whole k3s control plane: install, upgrades, etcd/sqlite backup, node join token |
| Managed database (RDS) — **not used** | **Because MySQL is self-hosted** I own: install, version upgrades, replication, failover, backups and restore tests, monitoring, users and the password policy, disk sizing and encryption |
| | Application code, image, secrets, CI/CD, cost control |

Self-hosting the DB moves the whole "database operations" row to me: in RDS, backups, PITR,
Multi-AZ failover and patching are one checkbox each; here each one is a script I wrote and a drill I must run.

### 2.3 Architecture Decision Records

Seven ADRs in [docs/adr](docs/adr). Summary:

| ADR | Context | Decision | Alternatives | Consequences |
|---|---|---|---|---|
| [0001](docs/adr/0001-k3s-instead-of-eks.md) k3s instead of EKS | EKS control plane $73/mo ≫ $25 cap | k3s server VM + agent ASG (2–4) | EKS, kubeadm, single-node k3s | Fits budget; I operate the control plane; server is a single point (pods keep serving if it dies, but no scheduling) |
| [0002](docs/adr/0002-single-nat-instance.md) NAT instance | NAT GW $33/mo each | one t4g.nano NAT + S3 endpoint | NAT GW per AZ, no egress | ~$3/mo; egress is single-AZ (zone drill must account for it) |
| [0003](docs/adr/0003-mysql-async-gtid-replication.md) MySQL replication | RPO 1 h / RTO 4 h | async GTID replica in AZ b, scripted failover, hourly snapshots + dumps | semi-sync, Group Replication, RDS | Possible seconds of loss on failover (≪ RPO), manual promotion |
| [0004](docs/adr/0004-ingress-path-and-tls.md) Ingress + TLS | no domain → no public ACM cert | ALB → Traefik NodePort, self-signed cert imported to ACM | NLB, cert-manager + Let's Encrypt | Browser warning; with a domain, swap in an ACM DNS-validated cert |
| [0005](docs/adr/0005-secrets-in-ssm-parameter-store.md) Secrets | ~10 secrets, Learner Lab limits | SSM SecureString, generated by Terraform | Secrets Manager, Vault, sealed-secrets | Free; values are in Terraform state (state bucket is encrypted + private) |
| [0006](docs/adr/0006-ci-deploys-through-ssm.md) CI deploy | k3s API is private | OIDC → push to ECR → `ssm:SendCommand` to the server only | public API + kubeconfig secret, self-hosted runner | No inbound port for CI; deploy fails if rollout not Ready |
| [0007](docs/adr/0007-monitoring-split.md) Monitoring | dashboards + ≥4 alerts, free tier | CloudWatch alarms/logs + kube-prometheus-stack | Managed Prometheus/Grafana | Two places to look; both notify the same SNS topic |

## 3. Networking

**Subnet plan** (`terraform output subnet_plan`, [modules/network/main.tf](terraform/modules/network/main.tf)):

| Tier | Zone | CIDR | Route table / default route |
|---|---|---|---|
| public | us-east-1a | 10.80.0.0/24 | `rt-public`: 0.0.0.0/0 → IGW |
| public | us-east-1b | 10.80.1.0/24 | `rt-public`: 0.0.0.0/0 → IGW |
| app | us-east-1a | 10.80.10.0/24 | `rt-private`: 0.0.0.0/0 → NAT instance ENI; S3 → gateway endpoint |
| app | us-east-1b | 10.80.11.0/24 | `rt-private` (same) |
| db | us-east-1a | 10.80.20.0/24 | `rt-private` (same) |
| db | us-east-1b | 10.80.21.0/24 | `rt-private` (same) |

Only the ALB and the NAT instance have public IPs. No subnet outside the public tier maps public IPs.

**Security groups** ([security_groups.tf](terraform/modules/security/security_groups.tf), `terraform output security_rule_table`). Sources are security-group references, not CIDRs:

| SG | Rule | Source | Port | Why |
|---|---|---|---|---|
| alb | in | 0.0.0.0/0 | 443/tcp | HTTPS from the internet |
| alb | in | 0.0.0.0/0 | 80/tcp | redirected to 443 |
| alb | out | sg-node | 30080/tcp | only to Traefik NodePort |
| node | in | sg-alb | 30080/tcp | ALB → Traefik |
| node | in | sg-node | 6443, 10250, 9100, 30080/tcp; 8472/udp | k3s API, kubelet, node-exporter, kube-proxy, flannel VXLAN |
| db | in | sg-node | 3306/tcp | app pods (SNAT to node IP) |
| db | in | sg-db | 3306/tcp | replica → primary |
| db | in | sg-node | 9100, 9104/tcp | node-exporter, mysqld-exporter |
| clickhouse | in | sg-node | 8123, 9100/tcp | app analytics writes, node-exporter |
| node/db/ch | out | 0.0.0.0/0 | all | packages, SSM, ECR, CloudWatch via NAT / endpoint |

No rule opens 22 anywhere — remote access is SSM Session Manager.

**Second layer: NACL on the DB subnets** (`ci-dias-abris-5261-nacl-db`). Stateless, so it is written
in both directions: inbound 3306/8123/9100 only from the two app CIDRs, 3306 between the two DB
CIDRs, ephemeral replies; outbound ephemeral to the app tier, 3306 for replication and 443 for
updates/SSM/S3. Why: even if a security group is misedited (e.g. 3306 from 0.0.0.0/0), the DB
subnets still refuse anything not from the app tier — defence in depth at the subnet level.

**Evidence — DB port unreachable**

> **EVIDENCE TODO** — commands in RUNBOOK §3 row "3 DB unreachable":
> 1. Internet: `nc -vz -w 5 <ALB-DNS> 3306` → timeout (the DB VMs have no public IP at all).
> 2. Public tier: `scripts/ssm-run.sh nat "timeout 5 bash -c '</dev/tcp/10.80.20.10/3306' && echo OPEN || echo BLOCKED"` → `BLOCKED`.
> 3. App tier (allowed, for contrast): same from `k3s-server` → `OPEN`.
> Paste the three outputs + `aws ec2 describe-network-acls` table.

## 4. Compute, Linux and the Kubernetes cluster

**Launch templates and startup scripts** (IMDSv2 required, encrypted gp3 root, no key pair):

| Role | Template / instance | Startup script |
|---|---|---|
| k3s server | `ci-dias-abris-5261-lt-k3s-server`, t3.small, 10.80.10.10 | [k3s-server.sh.tftpl](scripts/userdata/k3s-server.sh.tftpl): k3s server, token from SSM, platform manifests from S3, `sync-secrets`, `ecr-pull-secret`, `prune-nodes` timers, `deploy-app.sh` |
| k3s agent | `ci-dias-abris-5261-lt-k3s-agent` in ASG | [k3s-agent.sh.tftpl](scripts/userdata/k3s-agent.sh.tftpl): joins the server with the SSM token, labels its zone |
| MySQL | primary / replica, t3.micro + 10 GB data EBS | [mysql.sh.tftpl](scripts/userdata/mysql.sh.tftpl): mounts data volume, MySQL 8.0, password policy, users, GTID replication, backup timer, CloudWatch agent |
| ClickHouse | t3.small | [clickhouse.sh.tftpl](scripts/userdata/clickhouse.sh.tftpl) |
| NAT | t4g.nano | [nat.sh](scripts/userdata/nat.sh): ip_forward + iptables MASQUERADE |

**Hardening.** Services run as dedicated users (`mysql`, `clickhouse`; the app container as uid 10001,
`runAsNonRoot`, read-only root FS, all capabilities dropped); `unattended-upgrades` on Ubuntu,
`dnf-automatic` on AL2023; no SSH daemon exposure (no port 22 rule, no key pair) — access via SSM;
IMDSv2 only (hop limit 2 on nodes so pods can reach it for the node role).

> **EVIDENCE TODO** — `scripts/ssm-run.sh k3s-server "systemctl status k3s --no-pager; ss -tulpn"` and
> `scripts/ssm-run.sh mysql-primary "systemctl status mysql --no-pager; ss -tulpn; ps -o user,comm -C mysqld"`.
> Expect: mysqld as `mysql`, listening 3306 on the private IP only.

**Cluster.** Variant `managed-k8s-if-credits` → no credits for EKS → **k3s-on-autoscaled-vms** (ADR-0001).
One server (AZ a) + agent ASG spread across both app subnets.

> **EVIDENCE TODO** — `scripts/kctl.sh get nodes -o wide -L topology.kubernetes.io/zone` (≥1 agent per zone).

**Workload** ([k8s/app](k8s/app)):
- Deployment `photo-gallery`: 2 replicas, requests 100m/160Mi, limits 500m/384Mi, liveness `/healthz`,
  readiness `/readyz`, non-root, read-only root FS; `topologySpreadConstraints` on zone and hostname (maxSkew 1);
  rolling update `maxUnavailable: 0, maxSurge: 1`; PDB `minAvailable: 1`.
- Service `photo-gallery` (ClusterIP) ← Ingress (Traefik) ← ALB.
- ConfigMap: non-secret settings (`APP_NAME`, password policy, bucket, `DB_HOST=mysql`).
- Secret `photo-gallery-secrets` is **not in git**: the server's `sync-secrets.sh` reads
  `/ci-dias-abris-5261/db/app_rw`, `/app/secret_key`, `/clickhouse/analytics` from SSM hourly and
  `kubectl apply`s it; pods mount it as files (`*_FILE` variables).
- DB reached through selector-less Services `mysql` / `mysql-ro` with an EndpointSlice → VM IPs
  ([endpoints.yaml.tftpl](k8s/db-endpoints/endpoints.yaml.tftpl)).
- HPA: CPU `averageUtilization: 60` (variant), min 2 / max 8.

> **EVIDENCE TODO** — `scripts/kctl.sh -n photo-gallery get deploy,rs,pods,svc,ingress,hpa,pdb -o wide`.

**Rolling update + rollback.**

> **EVIDENCE TODO** — run `scripts/drills/probe.sh 300 > evidence/probe-rollout.csv` while pushing a commit;
> show `kubectl rollout history deploy/photo-gallery` (two revisions with SHAs), the probe result (0 failed
> requests expected because `maxUnavailable: 0`), then the `rollback` workflow run and history again.

**Node failure drill** ([node-drain.sh](scripts/drills/node-drain.sh)): cordon + drain one agent, pods
reschedule onto the other zone, PDB keeps ≥1 ready, probe counts failures.

> **EVIDENCE TODO** — script output: pods before/after (NODE column), probe failure count, timing.

## 5. Load balancing and auto scaling

- **ALB** `ci-dias-abris-5261-alb`: listener 443 (TLS policy `ELBSecurityPolicy-TLS13-1-2-2021-06`,
  self-signed cert in ACM) → target group `ci-dias-abris-5261-tg-traefik` (agent ASG, port 30080);
  listener 80 → 301 to 443. Health check `GET /readyz`, healthy 2 / unhealthy 3, interval 10 s.
  Access logs to `ci-dias-abris-5261-logs`.
- **Pod level (HPA)** — target 60 % CPU, scale-up window 0 s, up to +100 % or +4 pods per 15 s;
  scale-down window 180 s, −50 %/min. **Why for `spiky`:** spikes need fast reaction up and a
  slow way down so a second spike does not hit a shrunken deployment.
- **Node level (ASG)** — target tracking on average CPU 70 % (below the 80 % alarm), min 2 (one per AZ),
  max 4, default instance warm-up 180 s. New pods that do not fit stay Pending only until a new agent joins.
- **Load test** — k6 [loadtest/spiky.js](loadtest/spiky.js): baseline 5 VU (1 min) → spike to 120 VU in 20 s, hold 4 min → back to 5 VU for 3 min → second spike to 150 VU, hold 4 min; threshold p95 < 1.5 s.

> **EVIDENCE TODO** — `k6 run -e URL=$(scripts/alb-url.sh) loadtest/spiky.js` summary (requests, p95, error rate);
> `kubectl get hpa -w` excerpt; Grafana "photo-gallery" dashboard + CloudWatch dashboard screenshots
> showing requests, latency, pod count and `GroupInServiceInstances` rising and falling.

**Self-healing** ([self-heal.sh](scripts/drills/self-heal.sh)): (1) delete a pod → ReplicaSet recreates it;
(2) terminate an agent VM → ASG launches a replacement, k3s joins it, `prune-nodes` removes the dead node.

> **EVIDENCE TODO** — script output with timings.

**HTTPS:** self-signed certificate (no domain → ACM cannot issue a public cert), imported into ACM,
HTTP → HTTPS redirect; see ADR-0004. `curl -k` is required; with a real domain, replace it with an
ACM DNS-validated certificate (one Terraform change).

## 6. Storage

Bucket `ci-dias-abris-5261-photos` ([modules/storage/main.tf](terraform/modules/storage/main.tf)):
versioning **on**, Block Public Access all four **on**, SSE-S3 default encryption, bucket policy
denies non-TLS requests. Lifecycle:

```json
[
  {"id": "photos-to-infrequent-access", "prefix": "items/",           "transitions": [{"days": 30, "class": "STANDARD_IA"}, {"days": 180, "class": "GLACIER_IR"}], "noncurrent_expiration_days": 30},
  {"id": "logical-backups-retention", "prefix": "backups/",         "expiration_days": 7, "noncurrent_expiration_days": 1},
  {"id": "deploy-artifacts", "prefix": "deploy/",          "expiration_days": 30},
  {"id": "abort-multipart", "abort_incomplete_multipart_upload_days": 1}
]
```

> **EVIDENCE TODO** — `aws s3api get-bucket-versioning|get-bucket-lifecycle-configuration|get-public-access-block|get-bucket-encryption --bucket ci-dias-abris-5261-photos`.

**Presigned URL.** `GET /api/items/{id}/attachment` returns `307` to a SigV4 presigned URL valid 300 s
([app/storage.py](app/storage.py)); the bucket itself is private.

> **EVIDENCE TODO** — `curl -skI $URL/api/items/1/attachment` (Location with `X-Amz-Expires=300`), the URL working,
> and the same URL after 300 s → `AccessDenied … Request has expired`.

**DB data disk.** Separate encrypted gp3 EBS volume (10 GB, xfs) mounted at `/var/lib/mysql`, OS on its own
root volume. Tagged `Snapshot=ci-dias-abris-5261-mysql-data` → DLM policy: **every 1 h, keep 7 days**.

> **EVIDENCE TODO** — `aws ec2 describe-snapshots --owner-ids self --filters Name=tag:Project,Values=ci-dias-abris-5261 --output table`.

## 7. Self-hosted database

**Engine and placement.** MySQL 8.0 (Ubuntu 24.04 package) — primary `10.80.20.10` in us-east-1a,
replica `10.80.21.10` in us-east-1b. GTID auto-positioning, `repl` user `REQUIRE SSL`, replica
`super_read_only=ON`, row-based binlog, `log_replica_updates=ON` (so the replica can become primary), binlogs kept 7 days, durable MySQL 8 defaults (`sync_binlog=1`, `innodb_flush_log_at_trx_commit=1`).

> **EVIDENCE TODO** — `scripts/ssm-run.sh mysql-replica "mysql -e 'SHOW REPLICA STATUS\G'"` →
> `Replica_IO_Running: Yes`, `Replica_SQL_Running: Yes`, `Seconds_Behind_Source: 0`; plus the replica-lag graph.

**ClickHouse.** Single node `10.80.20.20` (HTTP 8123). The app records every create/update/delete/upload as a
row in `events` ([app/analytics.py](app/analytics.py)); failures there never break the main request.

> **EVIDENCE TODO** — `scripts/ssm-run.sh clickhouse "clickhouse-client -q 'SELECT action, count() FROM events GROUP BY action'"`.

**Roles** (created in [mysql.sh.tftpl](scripts/userdata/mysql.sh.tftpl)):

| User | Host | Grants | Denied action shown |
|---|---|---|---|
| `admin` | `localhost` only | ALL on `gallery.*` WITH GRANT OPTION | connecting from a pod → ERROR 1045 |
| `app_rw` | `10.80.10.0/255.255.254.0` (app subnets) | SELECT, INSERT, UPDATE, DELETE, CREATE, ALTER, INDEX, REFERENCES on `gallery.*` (no DROP, no GRANT) | `DROP TABLE items` → ERROR 1142; `CREATE USER` → ERROR 1227 |
| `app_ro` | app subnets | SELECT on `gallery.*` | `DELETE FROM items` → ERROR 1142 |
| `repl` | DB subnets `10.80.20.0/255.255.254.0` | REPLICATION SLAVE, REQUIRE SSL | — |
| `backup`, `exporter` | `localhost` | dump privileges / PROCESS, REPLICATION CLIENT, SELECT | — |

> **EVIDENCE TODO** — run the `kubectl run dbtest …` block from RUNBOOK §3 "Denied actions per role" and paste the error lines (never the password).

**Password policy** — DB: `validate_password.policy=MEDIUM`, `length=15`, `special_char_count=1` (SET PERSIST);
app: `/api/admin/check-password` uses `PASSWORD_MIN_LENGTH=15`, `PASSWORD_REQUIRE_SYMBOL=true`;
generator: every Terraform-generated password satisfies it, proven by `terraform test`
([policy.tftest.hcl](terraform/modules/passwords/tests/policy.tftest.hcl)); CI: [tests/test_variant.py](tests/test_variant.py).

> **EVIDENCE TODO** — `CREATE USER weak@localhost IDENTIFIED BY 'Password1'` → `ERROR 1819 … does not satisfy the current policy requirements`;
> `curl … /api/admin/check-password -d '{"password":"Password1"}'` → `"ok": false` with reasons.

**Backups vs RPO 1 h.** (1) Async replica — seconds behind; (2) hourly DLM snapshot of the data volume;
(3) hourly `mysqldump --single-transaction --routines --events --triggers` on both VMs (the object key says
`primary` or `replica`), gzip → `s3://ci-dias-abris-5261-photos/backups/mysql/`, kept 7 days. Worst case (both VMs and the AZ lost)
loses < 1 h of writes.

**Restore test** ([restore-test.sh](scripts/drills/restore-test.sh)): newest dump from S3 → restore into a
scratch database on the replica host → compare row counts with the primary → print elapsed time.

> **EVIDENCE TODO** — script output: dump name, row counts equal, duration (target ≪ RTO 4 h).

**Failover drill** ([db-failover.sh](scripts/drills/db-failover.sh)): probe running → stop MySQL on the primary →
promote replica (`STOP REPLICA; RESET REPLICA ALL; SET GLOBAL super_read_only=OFF, read_only=OFF`) →
patch EndpointSlice `mysql-vm` to `10.80.21.10` → app `/readyz` green.

> **EVIDENCE TODO** — output with timestamps: downtime (failed probe window), last GTID before/after (data loss), compared with RPO 1 h / RTO 4 h.

**Self-hosted vs managed (RDS)**

| | Self-hosted MySQL on EC2 (this project) | Amazon RDS for MySQL |
|---|---|---|
| Backups | I wrote DLM + dump timer + lifecycle; I must test restores | automated snapshots + PITR to the second, one setting |
| Patching | `unattended-upgrades` for the OS; MySQL minor upgrades by me | maintenance window, automatic minor versions |
| Failover | scripted, manual trigger, minutes | Multi-AZ automatic, ~60–120 s |
| Monitoring | CloudWatch agent + mysqld-exporter + custom lag metric (built by me) | Enhanced Monitoring, Performance Insights built in |
| Cost (24/7, us-east-1) | 2× t3.micro + 2×10 GB data + 2×10 GB root ≈ **$18/mo** | db.t3.micro Multi-AZ + 20 GB ≈ **$29/mo** |
| Effort | high: ~400 lines of bootstrap + drills | low |

**Conclusion:** for a real product I would choose RDS — the price difference (~$11/mo) is far below the
cost of one engineer-hour spent on failover or a broken restore. Self-hosting is justified here
because the course requires it and because it taught exactly what RDS hides.

## 8. Identity and secrets

**Least-privilege roles** ([iam.tf](terraform/modules/security/iam.tf); full JSON: `terraform output least_privilege_policies`):

| Identity | Can access | Cannot |
|---|---|---|
| `ci-dias-abris-5261-role-node` (k3s server + agents) | SSM params `app/*`, `k3s/*`, `db/app_rw`, `clickhouse/analytics`; KMS decrypt **via SSM only**; pull **this** ECR repo; S3 `items/*` RW, `deploy/*`, `bootstrap/*` read; logs to `/ci-dias-abris-5261/*`; publish to the alerts topic | read `db/admin` or other DB passwords, touch `backups/`, any other bucket/repo |
| `ci-dias-abris-5261-role-db` | SSM `db/*`, `clickhouse/*`; S3 `backups/*` only; `cloudwatch:PutMetricData` only in namespace `ci-dias-abris-5261/MySQL` | photos, ECR, other metric namespaces |
| `ci-dias-abris-5261-role-nat` | SSM core only | everything else |
| `ci-dias-abris-5261-role-github-ci` (OIDC) | push to this ECR repo, `s3:PutObject` on `deploy/*`, `ssm:SendCommand` **only on instances tagged `Role=k3s-server`** with `AWS-RunShellScript` | read any secret, change infrastructure |
| `ci-dias-abris-5261-role-dlm` | AWS managed DLM service role | — |

Learner Lab: `use_lab_role = true` attaches `LabInstanceProfile`; the policies above are still rendered
by Terraform and are the ones I **would** attach instead of LabRole.

**Secrets** (SSM SecureString, `aws/ssm` KMS key, ADR-0005): `/ci-dias-abris-5261/db/{admin,app_rw,app_ro,repl,backup,exporter}`,
`/clickhouse/analytics`, `/app/secret_key`, `/app/grafana_admin`, `/k3s/token`.
Nodes/VMs read them with their instance role at boot; the server writes the Kubernetes Secret;
pods read files under `/run/secrets/app/` (mode 0440, group = app uid).

> **EVIDENCE TODO** — `aws ssm describe-parameters … --output table`;
> `kubectl -n photo-gallery exec deploy/photo-gallery -- ls -ln /run/secrets/app/`.

**No secret in git, images, user data or outputs.** gitleaks runs on every push (full history);
user data templates only contain SSM *paths*; outputs only list parameter *names*
(`secret_parameter_names`); the image has no `.env` (`.dockerignore`). Honest caveat: generated values
**are in Terraform state** — the state bucket is private, versioned, SSE-encrypted and only my admin identity can read it.

> **EVIDENCE TODO** — gitleaks job log "no leaks found"; `aws ec2 describe-launch-template-versions … --query '…UserData' | base64 -d | grep -i password` → only SSM paths.

**Rotation plan.** [scripts/rotate-app-rw.sh](scripts/rotate-app-rw.sh): generate a policy-compliant password →
`ALTER USER app_rw` on the primary → `aws ssm put-parameter --overwrite` → `sync-secrets` → rolling restart;
Terraform ignores value changes so it does not revert the rotation. Other secrets: same pattern, every 90 days.

> **EVIDENCE TODO (stretch)** — output of one rotation + app still ready.

## 9. Containers and CI/CD

**Image** ([Dockerfile](Dockerfile)): multi-stage (venv built in stage 1, only venv + app copied), `python:3.12-slim`
with `apt-get upgrade` for current security fixes, non-root uid 10001, `HEALTHCHECK`. Registry: ECR
`ci-dias-abris-5261-app`, **tag immutability on**, scan on push, lifecycle keeps the last 15 images. Tag = git SHA.

**Pipeline** ([.github/workflows/ci.yml](.github/workflows/ci.yml)):

1. `lint-test` — ruff lint + format check, pytest (app + variant checks).
2. `secret-scan` — gitleaks over the full history; fails on any finding.
3. `iac` — `terraform fmt -check`, `terraform validate`, `terraform test` (password generator), Trivy config (fail on CRITICAL).
4. `build-scan-push` — docker build, Trivy image scan (fail on CRITICAL), push `:<sha>` to ECR.
5. `deploy` (only `main`, environment `production`, `vars.DEPLOY_ENABLED`) — render manifests, upload to S3,
   `deploy-app.sh <sha>` on the server via SSM, `rollout status`, smoke test through the ALB.

[rollback.yml](.github/workflows/rollback.yml): manual workflow — previous revision or a given SHA.

> **EVIDENCE TODO** — screenshots: one fully green run; one run blocked by a check (push a fake `AKIA…`
> key on a branch → gitleaks red, later stages skipped); the deploy job log with `successfully rolled out`;
> the rollback run.

**How CI authenticates:** GitHub OIDC → `sts:AssumeRoleWithWebIdentity` on `ci-dias-abris-5261-role-github-ci`,
trust restricted to this repo's `main` branch / `production` environment, 1 h sessions. No long-lived
AWS keys in GitHub. (Learner Lab fallback: the lab's short-lived session keys as GitHub Secrets.)

## 10. Security checks — findings table

| Check | Tool | Finding | Severity | Status (fixed / accepted + why) |
|---|---|---|---|---|
| Secret scan | gitleaks v8.28.0 (CI, full history) | first push: 1 finding `generic-api-key` in `tests/test_app.py:84` — a test password literal for the policy checker ([run 47489136213](https://github.com/zhdkss/css4005-photo-gallery/actions/runs/47489136213)) | Low | **false positive, fixed**: test refactored so no literal sits next to a `password` key; the historical commit's fingerprint is listed in [.gitleaksignore](.gitleaksignore) with the reason. next run green: [47489548412](https://github.com/zhdkss/css4005-photo-gallery/actions/runs/47489548412) |
| Image scan | Trivy 0.76.1 (CI) + ECR scan-on-push | image `photo-gallery:96056c8` (Debian 13.8 + Python deps): **0 HIGH, 0 CRITICAL** fixable vulnerabilities ([run 47489548412](https://github.com/zhdkss/css4005-photo-gallery/actions/runs/47489548412), artifact `trivy-image-report`) | — | pass; `apt-get upgrade` in the Dockerfile keeps the base current; CRITICAL blocks the build. **TODO: ECR scan screenshot after first push** |
| IaC scan | Trivy config (local run) | 0 CRITICAL. AWS-0131 "instance root volume not encrypted" | HIGH | **false positive** — encryption is set in the launch template `block_device_mappings` |
| IaC scan | Trivy config | AWS-0132 "S3 bucket not encrypted with a customer-managed key" | HIGH | **accepted** — SSE-S3 is on; ALB access logs only support SSE-S3; a CMK costs $1/mo + requests |
| IaC scan | Trivy config | AWS-0136 "SNS topic not encrypted with a CMK" | HIGH | **accepted** — encrypted with the AWS-managed `alias/aws/sns`; topic only carries alarm text |
| IaC scan | Trivy config | KSV-0109 "ConfigMap stores secrets" | HIGH | **false positive** — keys are `PASSWORD_MIN_LENGTH` / `PASSWORD_REQUIRE_SYMBOL`, policy values not secrets |
| IaC scan | Trivy config | AWS-0107 / 0053 / 0104 (ALB public, 0.0.0.0/0 ingress, egress to internet) | HIGH/CRITICAL | **accepted, in `.trivyignore`** — a public web app needs a public ALB on 80/443; VM egress goes through NAT for updates |
| Password policy | MySQL validate_password + app + `terraform test` + pytest | weak password rejected at all layers | — | pass (local `pytest`: 18 passed; `terraform test`: pass) |
| Network review | manual | DB has no public IP, SG source = node SG, NACL second layer, no port 22 | — | pass (§3) |
| Storage review | manual | BPA on, versioning, TLS-only policy, presigned 300 s | — | pass (§6) |
| IAM review | manual | per-role scoped ARNs; `*` only where the API has no resource-level permission (ECR auth, `GetCommandInvocation`, `PutMetricData` with namespace condition) | Low | accepted, documented in-line |
| TLS | manual | self-signed cert → browser warning; TLS 1.2+ policy, 80 → 443 | Medium | accepted (no domain, ADR-0004) |

## 11. Infrastructure as Code

```
terraform/
├── bootstrap/            # S3 state bucket (versioned, encrypted, BPA) — applied once
├── envs/prod/            # root module: versions.tf (backend s3, use_lockfile), main.tf, tfvars (variant)
└── modules/
    ├── network/          # VPC, 6 subnets, IGW, NAT instance, routes, S3 endpoint, DB NACL
    ├── security/         # security groups + IAM roles/policies (least privilege)
    ├── passwords/        # policy-compliant random_password (+ tests/policy.tftest.hcl)
    ├── secrets/          # SSM SecureString parameters
    ├── storage/          # photos + logs buckets, lifecycle, policies
    ├── registry/         # ECR (immutable tags, scan on push)
    ├── cluster/          # ALB, TLS cert, k3s server, agent LT + ASG + scaling policy
    ├── database/         # MySQL primary/replica, data volumes, DLM, ClickHouse
    └── monitoring/       # SNS, log groups, alarms, dashboard, saved queries, budget
```

State: S3 backend `ci-dias-abris-5261-tfstate` (versioning, SSE, Block Public Access, TLS-only policy),
native S3 lock file (`use_lockfile = true`) — no DynamoDB table needed. CI runs `fmt -check`, `validate`
and `terraform test` on every push.

Local validation at writing time: `terraform fmt -check -recursive` ✓, `terraform validate` ✓,
`terraform test` ✓, Trivy config 0 CRITICAL.

> **EVIDENCE TODO — reproducibility:** `time terraform destroy -auto-approve` then `time terraform apply -auto-approve`;
> paste the `real` times and the final `Apply complete! Resources: N added` line, then show the app answering
> `/readyz` again without manual steps.

## 12. Monitoring and logging

**Dashboards.** CloudWatch `ci-dias-abris-5261-platform`: ALB requests/5xx, p50/p95 latency, agent CPU vs the
80 % line + node count, healthy/unhealthy targets, MySQL replica lag, data disk %, app status codes from
logs. Grafana (kube-prometheus-stack, dashboard as code
[40-grafana-dashboard.yaml.tftpl](k8s/platform/40-grafana-dashboard.yaml.tftpl)): app RED (rate, errors,
duration), pods + HPA replicas, node CPU/memory, MySQL (mysqld-exporter).

> **EVIDENCE TODO** — screenshots of both dashboards during the load test.

**Alerts** (all → SNS `ci-dias-abris-5261-alerts` → e-mail):

| Alarm | Threshold |
|---|---|
| `…-k8s-nodes-cpu-above-80` | agent ASG avg CPU > **80 %** for 3 min (variant) |
| `…-5xx-above-5-per-min` | ELB + target 5xx > **5** in 1 min (variant) |
| `…-unhealthy-targets` | UnHealthyHostCount > 0 for 2 min |
| `…-p95-latency-above-1s` | p95 TargetResponseTime > 1 s for 3 min |
| `…-mysql-replica-lag` | lag > 300 s (stopped replication = 99999) |
| `…-mysql-{primary,replica}-data-disk-above-80` | data volume > 80 % |
| Budget `…-monthly-25usd` | 50 / 80 / 100 % actual, 100 % forecast |

> **EVIDENCE TODO** — firing → resolving: `kubectl -n photo-gallery scale deploy/photo-gallery --replicas=0`
> (503s → 5xx + unhealthy alarms ALARM, e-mail received), then `--replicas=2` (OK e-mail). Screenshot the alarm history.

**Centralized logs.** Fluent Bit DaemonSet → `/ci-dias-abris-5261/k8s/app` (JSON, enriched with pod/node);
CloudWatch agent on the MySQL VMs → `/ci-dias-abris-5261/db/mysql` (error + slow log); ALB access logs → bucket `ci-dias-abris-5261-logs`.
The app uses the ALB's `X-Amzn-Trace-Id` as `request_id` and returns it in `x-request-id`, so one request can
be followed from the ALB log to the pod log. Saved query `ci-dias-abris-5261/follow-one-request_id`.

> **EVIDENCE TODO** — `curl -skI $URL/api/items | grep -i x-request-id` → `scripts/trace-request.sh "<id>"`; screenshot the
> Logs Insights result (same id in ALB log line and pod log line).

## 13. High availability, Well-Architected and cost

**Zone-failure drill** ([zone-failure.sh](scripts/drills/zone-failure.sh) `us-east-1b`): cordon + drain every agent in
the zone, remove the zone's subnet from the agent ASG (no new node lands there), probe the site the
whole time, then restore. Traffic continues from AZ a.

> **EVIDENCE TODO** — script output + `evidence/probe-zone-*.csv`: pods all in us-east-1a, failed probes, drain time, recovery after restore.
> Known limit (stated honestly): losing **us-east-1a** would also take the k3s server, the NAT instance and
> the MySQL primary — the running pods keep serving from AZ b, but the DB needs the failover drill
> (minutes, within RTO) and private egress stops until the NAT is recreated by `terraform apply`.

**Well-Architected review**

- **Operational excellence.** Everything is code (Terraform, manifests, user data, dashboards); deploys
  are pipeline-only with automatic rollback on failed readiness; runbook + drill scripts make operations
  repeatable. Gap: no automated DB failover.
- **Security.** Private subnets for nodes and DB, SG-to-SG references + DB NACL, no SSH, IMDSv2, SSM secrets
  with per-role paths, OIDC CI without stored keys, encrypted EBS/S3/SNS, non-root read-only containers,
  three scanners in CI (§10).
- **Reliability.** Two AZs for nodes and DB, HPA + ASG, PDB, zone spreading, health checks at ALB and kubelet,
  replica + hourly backups meeting RPO 1 h, timed restore/failover drills against RTO 4 h. Single points:
  k3s server, NAT instance (budget trade-offs, ADR-0001/0002).
- **Performance efficiency.** Burstable t3 instances suit spiky load; fast HPA scale-up, slower scale-down;
  S3 gateway endpoint for large objects; presigned URLs so photo bytes bypass the pods.
- **Cost optimization.** k3s instead of EKS (−$73/mo), NAT instance instead of NAT GW (−$63/mo for two),
  SSM instead of Secrets Manager, lifecycle tiering, 7-day retention, budget alerts, build-test-destroy routine.
- **Sustainability.** Small right-sized instances, Graviton NAT, scale-in to minimum after spikes, data expired by
  lifecycle; the platform runs only while it is being evaluated.

**Cost estimate** (us-east-1 on-demand, 730 h; verify with the AWS Pricing Calculator and paste its link):

| Item | Qty | $/h | $/month |
|---|---|---|---|
| t3.small (k3s server, 2 agents, ClickHouse) | 4 | 0.0832 | 60.74 |
| t3.micro (MySQL primary + replica) | 2 | 0.0208 | 15.18 |
| t4g.nano (NAT) | 1 | 0.0042 | 3.07 |
| ALB (hours + ~1 LCU) | 1 | 0.0305 | 22.27 |
| Public IPv4 (ALB ×2, NAT ×1) | 3 | 0.0150 | 10.95 |
| EBS gp3 ≈ 124 GB (roots + data) | — | 0.0136 | 9.92 |
| Snapshots, CloudWatch logs, ECR, S3, KMS, SNS | — | ~0.007 | ~5 |
| **Total** | | **≈ 0.18** | **≈ 127** |

24/7 the platform costs **≈ $127/month — five times the $25 cap**. The design therefore follows
"build → collect evidence → destroy": ≈ $0.18/h means a 6-hour evidence session ≈ $1.10, and the
whole project (≈ 4 sessions) stays far below $25.

> **EVIDENCE TODO** — Pricing Calculator link/screenshot; Cost Explorer filtered by tag `Project=ci-dias-abris-5261`
> (actual spend); Budgets screenshot showing `ci-dias-abris-5261-monthly-25usd`.

**Optimizations** (≥ 3):
1. **Teardown between sessions** (already the operating model) — 24/7 → ~$5/month actual.
2. **Merge ClickHouse onto the replica VM** (or run it as a pod with a PVC): −$15/mo.
3. **Compute Savings Plan / Spot for agents** (agents are stateless, ASG replaces them): Spot ≈ −60 % on agents, −$18/mo.
4. **Drop the second ALB-AZ public IPv4 / use IPv6-only egress where possible** and shut down the NAT outside sessions.
5. **Graviton (t4g) for all nodes** — ~20 % cheaper per vCPU (needs an arm64 image build in CI).

**Teardown proof**

> **EVIDENCE TODO** — `terraform destroy` output (`Destroy complete! Resources: N destroyed`),
> `aws resourcegroupstaggingapi get-resources --tag-filters Key=Project,Values=ci-dias-abris-5261` → empty
> (except the state bucket), snapshot count 0 after cleaning DLM leftovers (RUNBOOK §4).

## 14. Reflection

> **TODO — write this section in your own words.** The points below are prompts drawn from the
> design; replace them with what actually happened when you built and ran it.

- **Hardest problem (candidate):** making the self-hosted MySQL reachable from pods with an IP-restricted
  `app_rw` user and switching it on failover without editing the app — solved with a selector-less Service +
  EndpointSlice patched by the drill script, and host masks matching the app subnets (pod traffic is SNATed to the node IP).
- **Other candidates:** keeping the platform under the $25 cap (k3s + NAT instance + teardown), deploying from
  GitHub to a private cluster without opening the API (SSM Run Command).
- **Next time:** automate DB failover (Orchestrator or a small controller), a real domain + ACM cert,
  HA k3s control plane (3 servers with embedded etcd), Spot agents, arm64 images.
- **Sources and tools:** course materials and the template repo; AWS, Terraform, k3s, kube-prometheus-stack,
  Fluent Bit and MySQL documentation; Trivy, gitleaks, k6. **AI assistant:** Claude Code (Anthropic) was used
  to scaffold Terraform modules, manifests, scripts and this report's structure; **TODO: describe what you
  reviewed, changed and verified yourself, and what you deployed and measured.**
