# CSS4005 Final Project Report — Photo gallery (`ci-dias-abris-5261`)

> **How to read the evidence.** Every claim links to the file that implements it and to the raw command
> output in [evidence/](evidence). The platform runs in my own AWS account, region `ap-southeast-2` (Sydney); the
> evidence run is 2026-12-15 (times in UTC unless marked otherwise; screenshots show the browser's UTC+5).
> Earlier development runs in an AWS Academy Learner Lab account (us-east-1, 2026-12-05 and 12-10) found most of the
> bugs in the findings table (§10); they are listed there with what was fixed, but the numbers quoted in the sections
> below are from the own-account run unless stated.

## 0. Cover

| | |
|---|---|
| Student | Dias Abris, S23067703 |
| Course / stream | CSS4005-ENG-2 |
| Track | own AWS account (Free plan with credits, `use_lab_role = false`: every VM uses its own least-privilege role, §8; CI deploys through GitHub OIDC) |
| Region / zones | `ap-southeast-2` (Sydney), zones `ap-southeast-2a`, `ap-southeast-2b` — the account is region-scoped (an SCP allows only this region) |
| Repository | https://github.com/zhdkss/css4005-photo-gallery (public) |
| Live site | https://ci-dias-abris-5261-alb-885351228.ap-southeast-2.elb.amazonaws.com (self-signed certificate, ADR-0004) — kept running through the defense (2026-12-18), destroyed after 2026-12-19 |
| Demo video (if torn down) | not needed: the platform is live during the defense (row above); live demo instead |
| Submission date | 2026-12-18 (exam, 12:00–15:00) |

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
| monthly_budget_usd | 25 | AWS Budget `ci-dias-abris-5261-monthly-25usd`: 50/80/100 % actual + 100 % forecast ([modules/monitoring/main.tf](terraform/modules/monitoring/main.tf)); k3s instead of EKS (ADR-0001), NAT instance (ADR-0002); the platform runs only for the evaluation window (§13) |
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

Two AZs (`ap-southeast-2a/b`), three tiers each. Internet → **ALB** (public subnets, HTTPS) → Traefik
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
| [0002](docs/adr/0002-single-nat-instance.md) NAT instance | NAT GW $43/mo each (Sydney) | one t4g NAT instance + S3 endpoint | NAT GW per AZ, no egress | ~$11/mo with its IPv4; egress is single-AZ (zone drill must account for it) |
| [0003](docs/adr/0003-mysql-async-gtid-replication.md) MySQL replication | RPO 1 h / RTO 4 h | async GTID replica in AZ b, scripted failover, hourly snapshots + dumps | semi-sync, Group Replication, RDS | Possible seconds of loss on failover (≪ RPO), manual promotion |
| [0004](docs/adr/0004-ingress-path-and-tls.md) Ingress + TLS | no domain → no public ACM cert | ALB → Traefik NodePort, self-signed cert imported to ACM | NLB, cert-manager + Let's Encrypt | Browser warning; with a domain, swap in an ACM DNS-validated cert |
| [0005](docs/adr/0005-secrets-in-ssm-parameter-store.md) Secrets | ~10 secrets, $25 budget | SSM SecureString, generated by Terraform | Secrets Manager, Vault, sealed-secrets | Free; values are in Terraform state (state bucket is encrypted + private) |
| [0006](docs/adr/0006-ci-deploys-through-ssm.md) CI deploy | k3s API is private | OIDC → push to ECR → `ssm:SendCommand` to the server only | public API + kubeconfig secret, self-hosted runner | No inbound port for CI; deploy fails if rollout not Ready |
| [0007](docs/adr/0007-monitoring-split.md) Monitoring | dashboards + ≥4 alerts, free tier | CloudWatch alarms/logs + kube-prometheus-stack | Managed Prometheus/Grafana | Two places to look; both notify the same SNS topic |

## 3. Networking

**Subnet plan** (`terraform output subnet_plan` → [net-subnet-plan.txt](evidence/net-subnet-plan.txt), [modules/network/main.tf](terraform/modules/network/main.tf)):

| Tier | Zone | CIDR | Route table / default route |
|---|---|---|---|
| public | ap-southeast-2a | 10.80.0.0/24 | `rt-public`: 0.0.0.0/0 → IGW |
| public | ap-southeast-2b | 10.80.1.0/24 | `rt-public`: 0.0.0.0/0 → IGW |
| app | ap-southeast-2a | 10.80.10.0/24 | `rt-private`: 0.0.0.0/0 → NAT instance ENI; S3 → gateway endpoint |
| app | ap-southeast-2b | 10.80.11.0/24 | `rt-private` (same) |
| db | ap-southeast-2a | 10.80.20.0/24 | `rt-private` (same) |
| db | ap-southeast-2b | 10.80.21.0/24 | `rt-private` (same) |

Only the ALB and the NAT instance have public IPs. No subnet outside the public tier maps public IPs.

**Security groups** ([security_groups.tf](terraform/modules/security/security_groups.tf), `terraform output security_rule_table` → [net-security-rules.txt](evidence/net-security-rules.txt)). Sources are security-group references, not CIDRs:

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

**Evidence** ([net-db-reachability.txt](evidence/net-db-reachability.txt), [net-nacl-db.txt](evidence/net-nacl-db.txt)):

```
### from the internet: TCP 3306 to the ALB DNS name (the DB has no public IP at all)
BLOCKED (timeout)
### from the public tier (NAT instance, 10.80.0.26) to mysql-primary 10.80.20.10:3306
BLOCKED
### from the app tier (k3s server 10.80.10.10) to 10.80.20.10:3306 (allowed by sg-db + NACL)
OPEN
```
The DB NACL as deployed (inbound 3306 only from 10.80.10.0/24, 10.80.11.0/24 and the other DB subnet,
8123 and 9100-9104 only from the app subnets, everything else rule 32767 deny) is in `net-nacl-db.txt`;
route tables (public → IGW, private → NAT instance ENI, S3 prefix list → gateway endpoint) in
[net-route-tables.txt](evidence/net-route-tables.txt).

## 4. Compute, Linux and the Kubernetes cluster

**Launch templates and startup scripts** (IMDSv2 required, encrypted gp3 root, no key pair):

| Role | Template / instance | Startup script |
|---|---|---|
| k3s server | `ci-dias-abris-5261-lt-k3s-server`, t3.small, 10.80.10.10 | [k3s-server.sh.tftpl](scripts/userdata/k3s-server.sh.tftpl): k3s server, token from SSM, platform manifests from S3, `sync-secrets`, `ecr-pull-secret`, `prune-nodes` timers, `deploy-app.sh` |
| k3s agent | `ci-dias-abris-5261-lt-k3s-agent` in ASG | [k3s-agent.sh.tftpl](scripts/userdata/k3s-agent.sh.tftpl): joins the server with the SSM token, labels its zone |
| MySQL | primary / replica, t3.micro + 10 GB data EBS | [mysql.sh.tftpl](scripts/userdata/mysql.sh.tftpl): 1 GiB swap, mounts data volume, MySQL 8.0, password policy, users, GTID replication, backup timer, CloudWatch agent |
| ClickHouse | t3.small | [clickhouse.sh.tftpl](scripts/userdata/clickhouse.sh.tftpl) |
| NAT | t4g.micro (Graviton; the smallest Free-plan-eligible type — t4g.nano is refused by the Free plan) | [nat.sh](scripts/userdata/nat.sh): 1 GiB swap (dnf was OOM-killed on a 512 MiB t4g.nano in a development run), ip_forward + iptables MASQUERADE |

**Hardening.** Services run as dedicated users (`mysql`, `clickhouse`; the app container as uid 10001,
`runAsNonRoot`, read-only root FS, all capabilities dropped); `unattended-upgrades` on Ubuntu,
`dnf-automatic` on AL2023; no SSH daemon exposure (no port 22 rule, no key pair) — access via SSM;
IMDSv2 only (hop limit 2 on nodes so pods can reach it for the node role).

**Evidence** ([hardening-k3s-server.txt](evidence/hardening-k3s-server.txt), [hardening-mysql.txt](evidence/hardening-mysql.txt)):

```
k3s server listening: *:6443 k3s, *:10250 kubelet, *:9100 node_exporter, the rest on 127.0.0.1 — no :22
sshd: ssh.service inactive, ssh.socket inactive
IMDSv1 GET -> HTTP 401   (IMDSv2 token required; HttpTokens=required on all 7 VMs)
unattended-upgrades: enabled
mysql-primary listening: 0.0.0.0:3306 mysqld, 127.0.0.1:33060, :9100 node-exporter, :9104 mysqld-exporter
mysqld runs as: mysql
/dev/nvme1n1  10G  421M used  /var/lib/mysql   (separate data volume)
```
mysqld binds 0.0.0.0, but the VM only has a private IP and sg-db + the NACL allow 3306 only from the app and DB subnets.

**Cluster.** Variant `managed-k8s-if-credits` → the EKS control plane alone ($73/month) is three times the $25 budget cap, even
with the account's $100 credits → **k3s-on-autoscaled-vms** (ADR-0001).
One server (AZ a) + agent ASG spread across both app subnets.

**Evidence** ([k8s-nodes.txt](evidence/k8s-nodes.txt), [instances.txt](evidence/instances.txt)): `ip-10-80-10-10` control-plane
(ap-southeast-2a), agents `ip-10-80-10-13` (ap-southeast-2a) and `ip-10-80-11-24` (ap-southeast-2b), all `Ready`, k3s v1.33.13,
Ubuntu 24.04.5, kernel 7.0 (aws). The 7 VMs run with their own instance profiles (`profile-node`, `profile-db`, `profile-nat`).

The server is tainted `NoSchedule` (only Prometheus tolerates it) and Traefik has a required anti-affinity to it, so ingress
runs on the agents in both AZs — the 2 GiB server hung twice in a development run when it also carried ingress (commits `7e29a49`, `1ce6f7a`).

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

**Evidence** ([k8s-workload.txt](evidence/k8s-workload.txt)): Deployment 2/2 with the image
`813049909530.dkr.ecr.ap-southeast-2.amazonaws.com/ci-dias-abris-5261/photo-gallery:<sha>`, one pod per zone, Services `photo-gallery`,
`mysql`, `mysql-ro`, `clickhouse` (selector-less), Ingress (class `traefik`), HPA `cpu: 4%/60%, min 2, max 8`, PDB `minAvailable 1`,
secret files under `/run/secrets/app/` listed with `ls -ln` (names only), pod security context (uid 10001, non-root,
read-only root FS, `drop: ALL`, seccomp `RuntimeDefault`).

**Rolling update + rollback.**

**Evidence** ([deploy-rollout.txt](evidence/deploy-rollout.txt), [probe-rollout.csv](evidence/probe-rollout.csv),
[rollback.txt](evidence/rollback.txt), [probe-rollback.csv](evidence/probe-rollback.csv)):

| Step | What | Probe through the ALB (`/api/items`) |
|---|---|---|
| rolling update `a01548b` → `893b930` | push to `main` → GitHub Actions [run 49573547296](https://github.com/zhdkss/css4005-photo-gallery/actions/runs/49573547296): OIDC role → ECR push → manifests to S3 → `deploy-app.sh` via SSM → `rollout status` → smoke test `/info` shows the new SHA | **150 requests, 0 failed, longest outage 0 s** |
| rollback `893b930` → `a01548b` | `rollback` workflow, manual `workflow_dispatch` with `git_sha` ([run 49586258749](https://github.com/zhdkss/css4005-photo-gallery/actions/runs/49586258749)): OIDC → `deploy-app.sh a01548b…` via SSM → rollout OK → `/info` serves `a01548b` | **86 requests, 7 failed** — all 7 are client-side timeouts ~90 s *after* the rollout; none reached the ALB (its access log for that window has only `200`s served in ≤ 12 ms): packet loss on the path from my machine to Sydney, not the deploy |

The next push (`c23fff1`) rolled forward through the same pipeline. Deploys use `maxUnavailable: 0, maxSurge: 1`, so a new pod
must be Ready before an old one stops; if the new pods never pass readiness, `rollout status` fails the job (the old pods keep
serving) and the `rollback` workflow is one click.

**Node failure drill** ([node-drain.sh](scripts/drills/node-drain.sh)): cordon + drain one agent, pods
reschedule onto the other zone, PDB keeps ≥1 ready, probe counts failures.

**Evidence** ([drill-node-drain.txt](evidence/drill-node-drain.txt)): `ip-10-80-10-13` (ap-southeast-2a) cordoned and drained;
its app pods, Traefik and the monitoring pods were evicted and rescheduled on `ip-10-80-11-230` (b);
**probe: 69 requests, 0 failed, longest outage 0 s** ([probe-node-drain.csv](evidence/probe-node-drain.csv)); node uncordoned afterwards.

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

**Evidence** ([loadtest-k6.txt](evidence/loadtest-k6.txt), [loadtest-hpa-watch.txt](evidence/loadtest-hpa-watch.txt), [asg-activities.txt](evidence/asg-activities.txt)), 2026-12-15 14:24–14:38 UTC:

```
k6 spiky.js (k6 in Docker, from my machine in Kazakhstan to Sydney):  119 039 requests, 146.9 req/s
http_req_failed 0.00 %  (threshold rate<0.01 ✓)     checks 100 % (status < 500)
http_req_duration avg 404 ms, med 390 ms, p90 423 ms, p95 467 ms (threshold p95<1500 ms ✓), max 6.69 s
vus_max 150
```

The ~330 ms floor of every request is the network round trip to Sydney (TLS from Central Asia); the time spent in
the platform is the ALB `TargetResponseTime` — p95 ≈ 80 ms in the Grafana latency panel (§12).

| time (UTC) | HPA CPU / target | replicas |
|---|---|---|
| 14:24:36 baseline | 4 % / 60 % | 2 |
| 14:26:11 spike 1 (120 VU) | 171 % | 2 → 8 within the next 30 s (Grafana HPA panel) |
| 14:27:49 – 14:29:28 | 84–89 % | 8 (max) |
| 14:31:03 – 14:32:36 between spikes | 6–8 % | 8 (scale-down window), dip to 4 at ~14:33:40 |
| 14:34:10 spike 2 (150 VU) | 186 % | 4 → 8 |
| 14:35:46 – 14:37:24 | 103–116 % | 8 |
| 14:38:59 after the test | 3 % | 8 → 2 after the 180 s window |

HPA reacted within one sample to both spikes. **The ASG did not add nodes**: 8 pods (100m CPU requests each) fit
on the 2 agents and the average agent CPU stayed below the 70 % target (peak ≈ 44 % in the Grafana node-CPU panel), so
node scaling was not exercised by the load. The CPU > 80 % alarm stayed `OK`. **Account limit found while testing:**
this account's quota *Running On-Demand Standard instances* is **16 vCPU**. The platform uses 14 (4 × t3.small, 2 × t3.micro,
1 × t4g.micro) and the same account also hosts my DevOps-course project (`dv-dias-abris-7316-*`, one m7i-flex.large = 2 vCPU),
so the quota is full: the agent ASG **cannot add a node until a quota increase is approved** (Service Quotas `L-1216C47A`;
alone in the account it could reach 3 agents, still not the configured max of 4). The self-healing drill hit it: the first
replacement launch failed with `VcpuLimitExceeded` while the terminated agent was still counted; the ASG's retry one minute later succeeded.

**Self-healing** ([self-heal.sh](scripts/drills/self-heal.sh)): (1) delete a pod → ReplicaSet recreates it;
(2) terminate an agent VM → ASG launches a replacement, k3s joins it, `prune-nodes` removes the dead node.

**Evidence** ([drill-self-heal.txt](evidence/drill-self-heal.txt), [probe-self-heal.csv](evidence/probe-self-heal.csv)):
(1) pod `…-6f4r4` deleted → replacement Running within seconds; (2) agent `i-0160e9067f0734e8e` (ap-southeast-2b)
terminated at 14:41:46 UTC → first launch refused by the vCPU quota (above), `i-0fcac26ecb69d50ac` launched at 14:42:57,
joined as `ip-10-80-11-230` and was `Ready` ~4 min later; the dead node stayed `NotReady` until `prune-nodes` deleted it
(14:56, its 10-minute grace). **Probe: 187 requests, 12 failed, longest outage 16.7 s** — 502/timeouts while the ALB and
the Service still sent traffic to the Traefik pod and app pods of the killed VM (ALB unhealthy threshold 3 × 10 s).

**HTTPS:** self-signed certificate (no domain → ACM cannot issue a public cert), imported into ACM,
HTTP → HTTPS redirect; see ADR-0004. `curl -k` is required; with a real domain, replace it with an
ACM DNS-validated certificate (one Terraform change).

## 6. Storage

Bucket `ci-dias-abris-5261-photos-syd` ([modules/storage/main.tf](terraform/modules/storage/main.tf); S3 names are global and
the names without suffix are still held by the development account, hence `bucket_suffix = "-syd"`):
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

**Evidence** ([storage-s3.txt](evidence/storage-s3.txt)): versioning `Enabled`; the four lifecycle rules above;
public access block all four `true`; default encryption `AES256` with bucket key; bucket policy
`DenyInsecureTransport`.

**Presigned URL.** `GET /api/items/{id}/attachment` returns `307` to a SigV4 presigned URL valid 300 s
([app/storage.py](app/storage.py)); the bucket itself is private.

**Evidence** ([presigned-expiry.txt](evidence/presigned-expiry.txt), [presigned-expiry.sh](scripts/drills/presigned-expiry.sh),
credential and signature redacted), 2026-12-15 14:36 UTC:

```
upload: HTTP 200          (POST /api/items/9923/attachment, image/png)
GET /api/items/9923/attachment -> 307 to
  https://ci-dias-abris-5261-photos-syd.s3.ap-southeast-2.amazonaws.com/items/9923/f7a7…?response-content-disposition=inline…
  &X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential=…&X-Amz-Signature=…
t=0s   GET presigned URL: HTTP 200
t=310s GET same URL   : HTTP 403   <Code>AccessDenied</Code><Message>Request has expired</Message>
bucket object without signature: HTTP 403
```

**DB data disk.** Separate encrypted gp3 EBS volume (10 GB, xfs) mounted at `/var/lib/mysql`, OS on its own
root volume. Tagged `Snapshot=ci-dias-abris-5261-mysql-data` → DLM policy `ci-dias-abris-5261 MySQL data hourly keep 7 days`:
**every 1 h, keep 7 days** ([modules/database/main.tf](terraform/modules/database/main.tf)).

**Evidence** ([snapshots.txt](evidence/snapshots.txt)):

```
policy-0f32e172f5fd889bf  ci-dias-abris-5261 MySQL data hourly keep 7 days  ENABLED
2026-12-15T14:39:37Z  snap-09a4b7ce3b3cb8d44  vol-0bafc7e7c40441e02  completed  ci-dias-abris-5261-mysql-replica-data  dlm  expires 2026-12-22
2026-12-15T14:39:38Z  snap-067f6173647b10217  vol-0697048e112c19d59  completed  ci-dias-abris-5261-mysql-primary-data  dlm  expires 2026-12-22
```
(In the development account DLM is denied; there `use_lab_role = true` replaces the policy with an hourly
`ebs-snapshot.timer` on each MySQL VM — same schedule and retention.)

## 7. Self-hosted database

**Engine and placement.** MySQL 8.0 (Ubuntu 24.04 package) — primary `10.80.20.10` in ap-southeast-2a,
replica `10.80.21.10` in ap-southeast-2b. GTID auto-positioning, `repl` user `REQUIRE SSL`, replica
`super_read_only=ON`, row-based binlog, `log_replica_updates=ON` (so the replica can become primary), binlogs kept 7 days, durable MySQL 8 defaults (`sync_binlog=1`, `innodb_flush_log_at_trx_commit=1`).

**Evidence** ([db-replication.txt](evidence/db-replication.txt), after the failover/failback drills below):

```
Source_Host: 10.80.20.10   Replica_IO_Running: Yes   Replica_SQL_Running: Yes
Source_SSL_Allowed: Yes    Seconds_Behind_Source: 0  Auto_Position: 1
Executed_Gtid_Set: 1db130ff-…:1-11854, <replica's own UUID>:…   (the writes taken while the replica was primary)
```
Replica lag is graphed in CloudWatch ([cw-mysql-replica-lag-s.png](evidence/screenshots/cw-mysql-replica-lag-s.png), custom metric
`ReplicaLagSeconds`) and Grafana ([grafana-3-mysql.jpg](evidence/screenshots/grafana-3-mysql.jpg), mysqld-exporter): 0 s through the
load test; MySQL connections on the primary rose from 5 to 37 during the spikes.

![Replica lag, CloudWatch](evidence/screenshots/cw-mysql-replica-lag-s.png)

**ClickHouse.** Single node `10.80.20.20` (HTTP 8123). The app records every create/update/delete/upload as a
row in `events` ([app/analytics.py](app/analytics.py)); failures there never break the main request.

**Evidence** ([clickhouse-events.txt](evidence/clickhouse-events.txt)), after the k6 test, the drills and a few PUT/DELETE calls:

```
SELECT action, count() AS n FROM gallery.events GROUP BY action ORDER BY n DESC
   ┌─action─┬────n─┐
1. │ create │ 9993 │
2. │ attach │    3 │
3. │ update │    2 │
4. │ delete │    1 │
   └────────┴──────┘
```
Events per minute follow the two k6 spikes (≈1 000–1 250/min at the peaks, 48–60/min between them).
**Bug found by comparing the two stores:** MySQL has 11 820 rows created in the k6 window but ClickHouse only 9 993 `create`
events. The app logs (Logs Insights) show **1 830 × `failed to record event: ProgrammingError`** in the same window: the one
`clickhouse_connect` client is shared by all request threads and by default opens a ClickHouse *session*, which refuses
concurrent queries. Fixed with `autogenerate_session_id=False` in [app/analytics.py](app/analytics.py) + unit test;
re-check on the live platform after the deploy: **300 concurrent POSTs (30 parallel) → 300 `create` events, 0 insert errors**. Analytics is
best-effort by design (an insert failure never fails the request), which is exactly why the loss was silent; an earlier
development run had found the URL-decoding bug in the same client (`AUTHENTICATION_FAILED`, commit `fa08e67`).

**Roles** (created in [mysql.sh.tftpl](scripts/userdata/mysql.sh.tftpl)):

| User | Host | Grants | Denied action shown |
|---|---|---|---|
| `admin` | `localhost` only | ALL on `gallery.*` WITH GRANT OPTION | connecting from a pod → ERROR 1045 |
| `app_rw` | `10.80.10.0/255.255.254.0` (app subnets) | SELECT, INSERT, UPDATE, DELETE, CREATE, ALTER, INDEX, REFERENCES on `gallery.*` (no DROP, no GRANT) | `DROP TABLE items` → ERROR 1142; `CREATE USER` → ERROR 1227 |
| `app_ro` | app subnets | SELECT on `gallery.*` | `DELETE FROM items` → ERROR 1142 |
| `repl` | DB subnets `10.80.20.0/255.255.254.0` | REPLICATION SLAVE, REQUIRE SSL | — |
| `backup`, `exporter` | `localhost` | dump privileges / PROCESS, REPLICATION CLIENT, SELECT | — |

**Evidence** ([db-roles-denied.txt](evidence/db-roles-denied.txt), from a throw-away `mysql:8.0` pod; the app namespace enforces
Pod Security `restricted`, which rejected the root test pod, so it ran in `default` — its traffic leaves through node IP 10.80.10.13):

```
$ app_ro: DELETE FROM items (on the replica)
ERROR 1290 (HY000): The MySQL server is running with the --read-only option …
$ app_ro: DELETE FROM items (on the primary)
ERROR 1142 (42000): DELETE command denied to user 'app_ro'@'10.80.10.13' for table 'items'
$ app_rw: DROP TABLE items
ERROR 1142 (42000): DROP command denied to user 'app_rw'@'10.80.10.13' for table 'items'
$ app_rw: CREATE USER
ERROR 1227 (42000): Access denied; you need (at least one of) the CREATE USER privilege(s)
$ app_ro: SELECT COUNT(*) FROM items      -> 3201   (allowed)
$ admin from a pod
ERROR 1045 (28000): Access denied for user 'admin'@'10.80.10.13'
```
`SHOW GRANTS` for the three roles is in [hardening-mysql.txt](evidence/hardening-mysql.txt); `repl` has `ssl_type = ANY` (REQUIRE SSL).

**Password policy** — DB: `validate_password.policy=MEDIUM`, `length=15`, `special_char_count=1` (SET PERSIST);
app: `/api/admin/check-password` uses `PASSWORD_MIN_LENGTH=15`, `PASSWORD_REQUIRE_SYMBOL=true`;
generator: every Terraform-generated password satisfies it, proven by `terraform test`
([policy.tftest.hcl](terraform/modules/passwords/tests/policy.tftest.hcl)); CI: [tests/test_variant.py](tests/test_variant.py).

**Evidence:**

```
mysql> CREATE USER weak@localhost IDENTIFIED BY 'Password1'
ERROR 1819 (HY000): Your password does not satisfy the current policy requirements
validate_password.length 15, special_char_count 1, mixed_case_count 1, number_count 1, policy MEDIUM

$ curl -sk -X POST $URL/api/admin/check-password -d '{"password":"short"}'
{"ok":false,"min_length":15,"require_symbol":true,"rules":{"min_length":false,"has_upper":false,
 "has_lower":true,"has_digit":false,"has_symbol":false,"not_common":true}}
```

**Backups vs RPO 1 h.** (1) Async replica — seconds behind; (2) hourly DLM snapshot of the data volume;
(3) hourly `mysqldump --single-transaction --routines --events --triggers` on both VMs (the object key says
`primary` or `replica`), gzip → `s3://ci-dias-abris-5261-photos-syd/backups/mysql/`, kept 7 days ([backups-s3.txt](evidence/backups-s3.txt)). Worst case (both VMs and the AZ lost)
loses < 1 h of writes.

**Restore test** ([restore-test.sh](scripts/drills/restore-test.sh)): newest dump from S3 → restore into a
scratch database on the replica host → compare row counts with the primary → print elapsed time.

**Evidence** ([drill-restore.txt](evidence/drill-restore.txt)), 2026-12-15 15:17 UTC:

```
backup: s3://ci-dias-abris-5261-photos-syd/backups/mysql/2026/12/15/1500-replica-ip-10-80-21-10.sql.gz   (81 523 bytes)
restored rows : 11821      live rows : 11821
latest restored photo: 11821  load 4-1279  2026-12-15 14:38:06
restore took  : 7.3 s  (RTO 4 h = 14400 s)
```
The 15:00 dump already contains every k6 row, so the restored copy equals the live table. In a development run the same drill
found that the first dumps were 20-byte empty files: `#` is an allowed password symbol and an unquoted `#` starts a comment in a
MySQL option file, so `mysqldump` got a truncated password; option-file passwords are quoted since commit `9f64682`.

**Failover drill** ([db-failover.sh](scripts/drills/db-failover.sh)): probe running → stop MySQL on the primary →
promote replica (`STOP REPLICA; RESET REPLICA ALL; SET PERSIST super_read_only=OFF, read_only=OFF`) →
patch EndpointSlice `mysql-vm` to `10.80.21.10` → app `/readyz` green.

**Evidence** ([db-failover-summary.txt](evidence/db-failover-summary.txt), [drill-db-failover.txt](evidence/drill-db-failover.txt),
[probe-db-failover.csv](evidence/probe-db-failover.csv)), 2026-12-15 (times UTC):

| Time | Step | Duration |
|---|---|---|
| 15:46:22 | marker row `failover-marker-…` (id 11822) written; replica `Seconds_Behind_Source: 0` | |
| 15:46:54 | stop primary `i-05fb9d1e833eb1a8a` (wait until stopped) | 27 s |
| 15:47:17 | promote replica (`STOP REPLICA; RESET REPLICA ALL`, `read_only`/`super_read_only` OFF, persisted) | 21 s |
| 15:47:38 | patch EndpointSlice `mysql-vm` → 10.80.21.10, wait for `/readyz` 200 through the ALB | 24 s |
| **total** | stop → app ready | **72 s** (RTO 4 h = 14 400 s) |

Data loss: the marker row was present after failover and a new write (id 11823) was accepted by the promoted replica →
**0 lost writes** (RPO 1 h). User-visible: `/readyz` returned 503 (`db: false`) from 15:46:59 to 15:47:51 — **24 of 35 probes, ≈ 52 s**.

**Failback** ([db-failback.sh](scripts/drills/db-failback.sh), [drill-db-failback.txt](evidence/drill-db-failback.txt)), so the
platform ends in its designed state: start the old primary → make it a read-only GTID replica of 10.80.21.10 → wait for lag 0 →
short write freeze (10.80.21.10 read-only) → promote 10.80.20.10 → re-point the EndpointSlice → make 10.80.21.10 a replica again.
**Write freeze 110 s** (mostly SSM round trips), **`/readyz` 191 probes, 0 failed**; afterwards `Source_Host 10.80.20.10`, IO/SQL `Yes`,
lag 0, 11 822 rows on both. **Found during failback:** writes returned HTTP 500 after the switch — the app's pooled `app_rw`
connections were still open to 10.80.21.10 (now read-only, ERROR 1290) because kube-proxy keeps established connections on the
old endpoint. Killing them made the pool reconnect through the Service (4 × POST → 201); the script now does that step itself.

**Self-hosted vs managed (RDS)**

| | Self-hosted MySQL on EC2 (this project) | Amazon RDS for MySQL |
|---|---|---|
| Backups | I wrote DLM + dump timer + lifecycle; I must test restores | automated snapshots + PITR to the second, one setting |
| Patching | `unattended-upgrades` for the OS; MySQL minor upgrades by me | maintenance window, automatic minor versions |
| Failover | scripted, manual trigger, minutes | Multi-AZ automatic, ~60–120 s |
| Monitoring | CloudWatch agent + mysqld-exporter + custom lag metric (built by me) | Enhanced Monitoring, Performance Insights built in |
| Cost (24/7, ap-southeast-2, AWS Price List API) | 2× t3.micro ($0.0132/h) + 40 GB gp3 ≈ **$23/mo** | db.t3.micro Multi-AZ ($0.052/h) + 20 GB gp2 Multi-AZ ≈ **$43/mo** |
| Effort | high: ~400 lines of bootstrap + drills | low |

**Conclusion:** for a real product I would choose RDS — the price difference (~$20/mo) is far below the
cost of one engineer-hour spent on failover or a broken restore. Self-hosting is justified here
because the course requires it and because it taught exactly what RDS hides.

## 8. Identity and secrets

**Least-privilege roles** ([iam.tf](terraform/modules/security/iam.tf); full JSON: `terraform output least_privilege_policies` → [iam-least-privilege.txt](evidence/iam-least-privilege.txt)):

| Identity | Can access | Cannot |
|---|---|---|
| `ci-dias-abris-5261-role-node` (k3s server + agents) | SSM params `app/*`, `k3s/*`, `db/app_rw`, `clickhouse/analytics`; KMS decrypt **via SSM only**; pull **this** ECR repo; S3 `items/*` RW, `deploy/*`, `bootstrap/*` read; logs to `/ci-dias-abris-5261/*`; publish to the alerts topic | read `db/admin` or other DB passwords, touch `backups/`, any other bucket/repo |
| `ci-dias-abris-5261-role-db` | SSM `db/*`, `clickhouse/*`; S3 `backups/*` only; `cloudwatch:PutMetricData` only in namespace `ci-dias-abris-5261/MySQL` | photos, ECR, other metric namespaces |
| `ci-dias-abris-5261-role-nat` | SSM agent only | everything else |
| `ci-dias-abris-5261-role-github-ci` (OIDC) | push to this ECR repo, `s3:PutObject` on `deploy/*`, `ssm:SendCommand` **only on instances tagged `Role=k3s-server`** with `AWS-RunShellScript` | read any secret, change infrastructure |
| `ci-dias-abris-5261-role-dlm` | AWS managed DLM service role (hourly snapshots) | — |
| all three VM roles | `…-policy-ssm-agent`: Session Manager / Run Command channels (`ssm:UpdateInstanceInformation`, `ssmmessages:*Channel`, `ec2messages:*`) | `ssm:GetParameter` — deliberately **not** the managed `AmazonSSMManagedInstanceCore` (below) |

All of these are attached in this account (`use_lab_role = false`); the Learner Lab development runs used the lab's
`LabInstanceProfile` instead, which is why the next check could only be done here.

**Evidence — live deny tests** ([iam-denied.txt](evidence/iam-denied.txt), [iam-denied-before-fix.txt](evidence/iam-denied-before-fix.txt)):
the AWS CLI run **on each VM with its own instance role** (SSM Run Command), 2026-12-15:

| Role | Allowed (as designed) | Denied (`no identity-based policy allows …`) |
|---|---|---|
| node (k3s server) | `db/app_rw`, `app/secret_key`, list `items/` | `db/admin`, `db/repl`, list `backups/`, ALB log bucket (403), `ec2:DescribeInstances`, `iam:ListUsers` |
| db (mysql-replica) | `db/backup`, list `backups/`, `PutMetricData` in `ci-dias-abris-5261/MySQL` | `app/secret_key`, `k3s/token`, list `items/`, `ecr:DescribeRepositories`, `PutMetricData` in another namespace |
| nat | — | `k3s/token`, any S3 listing |

**Finding:** the first run of this test (16:05 UTC) showed `db/admin` and `db/repl` **readable from the node role** and
`app/secret_key` from the db role. Cause: the AWS-managed `AmazonSSMManagedInstanceCore` (attached for Session Manager)
contains `ssm:GetParameter`/`GetParameters` on `"*"`, and the `aws/ssm` key decrypts for any principal of the account through
SSM — so the path-scoped statements above were meaningless. Fixed in [iam.tf](terraform/modules/security/iam.tf): the managed policy
is replaced by `…-policy-ssm-agent` with the same agent actions minus `GetParameter`; Session Manager and Run Command keep working
(every check above went through them), and the re-run at 16:09 UTC shows the denials in the table.

**Secrets** (SSM SecureString, `aws/ssm` KMS key, ADR-0005): `/ci-dias-abris-5261/db/{admin,app_rw,app_ro,repl,backup,exporter}`,
`/clickhouse/analytics`, `/app/secret_key`, `/app/grafana_admin`, `/k3s/token`.
Nodes/VMs read them with their instance role at boot; the server writes the Kubernetes Secret;
pods read files under `/run/secrets/app/` (mode 0440, group = app uid).

**Evidence** ([secrets-ssm.txt](evidence/secrets-ssm.txt)): 10 parameters under `/ci-dias-abris-5261/`, all `SecureString`
with `alias/aws/ssm`; in the pod `/run/secrets/app/` holds `SECRET_KEY`, `DB_PASSWORD`, `CLICKHOUSE_URL`
as files ([k8s-workload.txt](evidence/k8s-workload.txt)).

**No secret in git, images, user data or outputs.** gitleaks runs on every push (full history);
user data templates only contain SSM *paths*; outputs only list parameter *names*
(`secret_parameter_names`); the image has no `.env` (`.dockerignore`). Honest caveat: generated values
**are in Terraform state** — the state bucket is private, versioned, SSE-encrypted and only my admin identity can read it.

**Evidence:** gitleaks runs in every CI run (green in [run 49573547296](https://github.com/zhdkss/css4005-photo-gallery/actions/runs/49573547296);
a blocked run is in §9/§10). Launch-template user data ([launch-template-userdata-check.txt](evidence/launch-template-userdata-check.txt),
[check-userdata.py](scripts/check-userdata.py)): the latest version of all 6 templates decoded and compared with all 10 SSM
SecureString values — **0 secret values in any template**; they only contain SSM paths and `aws ssm get-parameter` calls.

**Rotation plan.** [scripts/rotate-app-rw.sh](scripts/rotate-app-rw.sh): generate a policy-compliant password →
`ALTER USER app_rw` on the primary → `aws ssm put-parameter --overwrite` → `sync-secrets` → rolling restart;
Terraform ignores value changes so it does not revert the rotation. Other secrets: same pattern, every 90 days.

**Evidence — one live rotation** (2026-12-15 15:40–15:42 UTC, [rotation-app-rw.txt](evidence/rotation-app-rw.txt),
probe [probe-rotation.csv](evidence/probe-rotation.csv)): `/ci-dias-abris-5261/db/app_rw` went from version 1 to 2; the primary
held old + new password while the pods rolled (`maxUnavailable: 0`), then `DISCARD OLD PASSWORD` left `app_rw` with one password
and the pending parameter was deleted (`ParameterNotFound`); `/readyz` stayed `{"ready":true,"checks":{"db":true,"storage":true}}` —
**137 probes of `/readyz`, 0 failed**.

The first attempt (15:29 UTC, [rotation-app-rw-attempt1.txt](evidence/rotation-app-rw-attempt1.txt)) stopped at step 2 with
`ERROR 2002 Can't connect to local MySQL server`: **mysqld on the primary had just been OOM-killed** (`journalctl`: "A process of
this unit has been killed by the OOM killer"; t3.micro = 909 MiB, no swap, mysqld at 500 MiB after the load test). systemd restarted
it in 3 s, but `/readyz` failed for 30 s (14/108 probes). Fixed by 1 GiB swap with `vm.swappiness=10` in
[mysql.sh.tftpl](scripts/userdata/mysql.sh.tftpl), installed live on both MySQL VMs, then the rotation above ran cleanly.
A development run had also found that `sync-secrets.sh` started through SSM wrote 0-byte files (snap `aws` CLI under the snap SSM
agent); the script now reads each value into a variable and aborts on an empty one.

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

**Evidence:** green run with OIDC deploy [49573547296](https://github.com/zhdkss/css4005-photo-gallery/actions/runs/49573547296)
(push `893b930`: lint-test, secret-scan, iac → build-scan-push → deploy, 4 min); blocked run (gitleaks)
[47489136213](https://github.com/zhdkss/css4005-photo-gallery/actions/runs/47489136213): secret-scan failed, build and deploy never ran;
manual rollback [49586258749](https://github.com/zhdkss/css4005-photo-gallery/actions/runs/49586258749) (§4).
Screenshots: [ci-green-run.jpg](evidence/screenshots/ci-green-run.jpg) (run 49559803506 on this account: all five jobs green including
`deploy`) and [ci-blocked-secret-scan.jpg](evidence/screenshots/ci-blocked-secret-scan.jpg).

![CI green run with deploy](evidence/screenshots/ci-green-run.jpg)
![CI blocked by secret-scan](evidence/screenshots/ci-blocked-secret-scan.jpg)

**How CI authenticates:** GitHub OIDC → `sts:AssumeRoleWithWebIdentity` on `ci-dias-abris-5261-role-github-ci`
(`Assuming role with OIDC … Authenticated as assumedRoleId …:GitHubActions` in [deploy-rollout.txt](evidence/deploy-rollout.txt)),
trust restricted to this repo's `main` branch / `production` environment, 1 h sessions. No AWS keys are stored in GitHub —
the repository only has the variables `AWS_ROLE_ARN` and `DEPLOY_ENABLED`. **Found on the first OIDC deploy:** AssumeRoleWithWebIdentity
was denied; CloudTrail showed that GitHub now sends the `sub` with immutable IDs
(`repo:zhdkss@148850279/css4005-photo-gallery@1484376600:ref:refs/heads/main`), so the trust policy accepts both forms
(`github_repo_ids` in tfvars).

## 10. Security checks — findings table

| Check | Tool | Finding | Severity | Status (fixed / accepted + why) |
|---|---|---|---|---|
| Secret scan | gitleaks v8.28.0 (CI, full history) | first push: 1 finding `generic-api-key` in `tests/test_app.py:84` — a test password literal for the policy checker ([run 47489136213](https://github.com/zhdkss/css4005-photo-gallery/actions/runs/47489136213)) | Low | **false positive, fixed**: test refactored so no literal sits next to a `password` key; the historical commit's fingerprint is listed in [.gitleaksignore](.gitleaksignore) with the reason. next run green: [47489548412](https://github.com/zhdkss/css4005-photo-gallery/actions/runs/47489548412) |
| Image scan | Trivy 0.76.1 (CI) + ECR scan-on-push | image `photo-gallery:96056c8` (Debian 13.8 + Python deps): **0 HIGH, 0 CRITICAL** fixable vulnerabilities ([run 47489548412](https://github.com/zhdkss/css4005-photo-gallery/actions/runs/47489548412), artifact `trivy-image-report`) | — | pass; `apt-get upgrade` in the Dockerfile keeps the base current; CRITICAL blocks the build. Local Trivy on `photo-gallery:fa08e67` before pushing to ECR (2026-12-05): 0 HIGH / 0 CRITICAL. ECR: `IMMUTABLE`, scan on push ([ecr-images.txt](evidence/ecr-images.txt)) |
| IaC scan | Trivy config (local run) | 0 CRITICAL. AWS-0131 "instance root volume not encrypted" | HIGH | **false positive** — encryption is set in the launch template `block_device_mappings` |
| IaC scan | Trivy config | AWS-0132 "S3 bucket not encrypted with a customer-managed key" | HIGH | **accepted** — SSE-S3 is on; ALB access logs only support SSE-S3; a CMK costs $1/mo + requests |
| IaC scan | Trivy config | AWS-0136 "SNS topic not encrypted with a CMK" | HIGH | **accepted** — encrypted with the AWS-managed `alias/aws/sns`; topic only carries alarm text |
| IaC scan | Trivy config | KSV-0109 "ConfigMap stores secrets" | HIGH | **false positive** — keys are `PASSWORD_MIN_LENGTH` / `PASSWORD_REQUIRE_SYMBOL`, policy values not secrets |
| IaC scan | Trivy config | AWS-0107 / 0053 / 0104 (ALB public, 0.0.0.0/0 ingress, egress to internet) | HIGH/CRITICAL | **accepted, in `.trivyignore`** — a public web app needs a public ALB on 80/443; VM egress goes through NAT for updates |
| Password policy | MySQL validate_password + app + `terraform test` + pytest | weak password rejected at all layers | — | pass (`pytest`: 20 passed; `terraform test`: pass) |
| Network review | manual | DB has no public IP, SG source = node SG, NACL second layer, no port 22 | — | pass (§3) |
| Storage review | manual | BPA on, versioning, TLS-only policy, presigned 300 s | — | pass (§6) |
| IAM review | manual + live deny tests (§8) | per-role scoped ARNs; `*` only where the API has no resource-level permission (ECR auth, `GetCommandInvocation`, `PutMetricData` with namespace condition, SSM agent channels) | Low | accepted, documented in-line |
| TLS | manual | self-signed cert → browser warning; TLS 1.2+ policy, 80 → 443 | Medium | accepted (no domain, ADR-0004) |
| Dev run 1 (Learner Lab) | restore drill | hourly dumps empty: unquoted `#` in option-file password | High | **fixed** `9f64682` |
| Dev run 1 | deploy check | ClickHouse auth failed: URL-encoded password not decoded | Medium | **fixed** `fa08e67` + unit test |
| Dev run 1 | SSM check | NAT bootstrap OOM-killed on t4g.nano → no egress for private VMs | High | **fixed** (swap before dnf) |
| Dev run 1 | rollout | k3s server hung (2 GiB, no swap, ingress only there) → all targets unhealthy | High | **fixed** `7e29a49`, `1ce6f7a` (swap, taint, Traefik anti-affinity) |
| Dev run 1 | zone drill | ASG AZRebalance killed the healthy node on zone restore → ~15 min outage | High | **fixed** `1ce6f7a` (AZRebalance suspended) |
| Dev run 1 | failover drill | `kctl.sh` lost argument quoting → EndpointSlice patch failed | Medium | **fixed** `5048932` |
| Dev run 1 | metrics | mysqld-exporter `host=127.0.0.1` rejected with `skip_name_resolve` | Low | **fixed** (unix socket) |
| Dev run 2 | bootstrap | MySQL VMs booted before the NAT forwarded traffic: `apt-get update` only warned, the exporter install failed, `set -e` stopped user data → **no hourly backup / snapshot timers, no lag metric** (site still green) | High | **fixed** `ab8bfc9`: wait for the mirror through the NAT before apt; running VMs repaired with [resume-mysql-bootstrap.sh](scripts/resume-mysql-bootstrap.sh); 19:00 backups + snapshots then ran ([bootstrap-nat-race.txt](evidence/bootstrap-nat-race.txt)) |
| Dev run 2 | metrics | mysqld-exporter `1045 Access denied`: go-ini cuts `#` as a comment before removing double quotes | Medium | **fixed** `ab8bfc9` (backtick-quoted value) |
| Dev run 2 | monitoring | Grafana 13 killed by its liveness probe in a loop (256 Mi limit, slow first start on t3.small) | Medium | **fixed** `ab8bfc9` (512 Mi, liveness delay 300 s) |
| Dev run 3 | rotation | `sync-secrets.sh` run through SSM wrote empty `SECRET_KEY`/`DB_PASSWORD` (snap `aws` → redirected file = 0 bytes, exit 0) → new pods crash-looped; dual password kept the old pods serving, 0 failed probes | High | **fixed** (values via a variable, empty value aborts) — §8 |
| Dev run 3 | image scan | local deploy blocked by Trivy: new glibc HIGH (CVE-2026-136270) in a cached `apt-get upgrade` layer | High | **fixed** — `deploy-local.sh` builds with `--pull`, `NO_CACHE=1` rebuilds the layer; rescan 0 HIGH/CRITICAL |
| Own account | IAM live test | `AmazonSSMManagedInstanceCore` allows `ssm:GetParameter` on `*` → node role could read `db/admin`, db role `app/secret_key` | **High** | **fixed** `c23fff1`: agent-only policy, re-test denies (§8) |
| Own account | load test vs ClickHouse | shared `clickhouse_connect` client used a ClickHouse session → concurrent inserts `ProgrammingError`, 1 830 of ~11 800 events silently lost | Medium | **fixed** `c23fff1` (`autogenerate_session_id=False`) + unit test (§7) |
| Own account | rotation | mysqld OOM-killed on t3.micro (909 MiB, no swap) → 30 s of failed `/readyz` | High | **fixed** `c23fff1` (1 GiB swap, `swappiness 10`) (§8) |
| Own account | failback drill | after switching the primary back, pooled `app_rw` connections stayed on the now read-only node → writes HTTP 500 | Medium | **fixed** in [db-failback.sh](scripts/drills/db-failback.sh) (kill the stale connections) (§7) |
| Own account | zone drill | both Traefik replicas on one node, no PDB → drain evicted both: 15 s of 502 | High | **fixed** `893b930`: Traefik PDB `minAvailable 1`; re-run 137 probes, 0 failed (§13) |
| Own account | rollout | `topologySpreadConstraints` counted old pods during a rollout → every new pod landed in the other zone | Medium | **fixed** `893b930`: `matchLabelKeys: [pod-template-hash]` (app + Traefik) |
| Own account | self-heal drill | account quota 16 On-Demand vCPU is full (14 platform + 2 DevOps project) → first ASG replacement `VcpuLimitExceeded`; ASG cannot scale out | Medium | **open / accepted**: retry succeeded; needs a Service Quotas increase before relying on node scale-out (§5) |
| Own account | first apply | Free plan refuses `t4g.nano` (not Free-Tier eligible); S3 names taken by the dev account; `count` on an unknown ARN; ASG service-linked role not yet propagated | Low | **fixed**: `t4g.micro`, `bucket_suffix`, `local.ci_enabled`, re-apply |
| Own account | alarm e-mail | SNS topic encrypted with `alias/aws/sns` → CloudWatch/Budgets cannot publish: every alarm action `Failed to execute action`, no notification ever delivered | **High** | **fixed**: customer-managed KMS key with a policy for both services; delivery verified (§12) |
| Own account | alarm drill | ALB fails open when all targets are unhealthy → a broken health check does not produce 5xx (and the unhealthy alarm is the only signal) | Low | accepted (AWS behaviour), noted for alert design |
| Own account | operations (2026-12-17) | SSM **Run Command** from my console session ends with `StatusDetails: AccessDenied` on every instance, while Session Manager to the same instances works and the same calls succeeded on 2026-12-15; not an instance-role problem (the agent never receives the command) | Medium | **open**: account/organization side; demo uses Session Manager (`aws ssm start-session`), drills on 12-15 are unaffected |
| Own account | first deploy | readiness `HeadBucket` has no `s3:prefix` → denied by the prefix-conditioned `ListBucket` → all pods unready (503) | High | **fixed** `e95942c`: readiness uses `ListObjectsV2 items/` |
| Own account | CI | OIDC `sub` now carries immutable repo/owner IDs → AssumeRoleWithWebIdentity denied | High | **fixed**: trust accepts both forms (`github_repo_ids`) (§9) |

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
    ├── database/         # MySQL primary/replica, data volumes, DLM (or VM snapshot timer), ClickHouse
    └── monitoring/       # SNS, log groups, alarms, dashboard, saved queries, budget
```

State: S3 backend `ci-dias-abris-5261-state` in ap-southeast-2 (versioning, SSE, Block Public Access, TLS-only policy;
created by `terraform/bootstrap`), native S3 lock file (`use_lockfile = true`) — no DynamoDB table needed. CI runs `fmt -check`,
`validate` and `terraform test` on every push.

**Reproducibility in this account.** The account was empty; `bootstrap` + `envs/prod` built the whole platform from code
(**158 resources** in state at first, 163 after the SNS KMS fix (§12), [terraform-state-count.txt](evidence/terraform-state-count.txt)). The first apply stopped on
account-specific issues that were all fixed in code, not by clicking in the console: the Free plan refusing `t4g.nano`, S3 bucket
names still owned by the development account (`bucket_suffix = "-syd"`), an `Invalid count argument` on the OIDC trust (count
depended on an ARN unknown at plan time → `local.ci_enabled`), and the ASG's service-linked role not yet propagated on a fresh
account (a re-run of `apply` succeeded: 4 added). Every later change in this report (Traefik PDB, IAM agent policy, MySQL swap, SNS KMS key)
was applied with `terraform apply` as well, and a final `terraform plan` (2026-12-17) reports **"found no differences, so no
changes are needed"** ([terraform-plan-no-drift.txt](evidence/terraform-plan-no-drift.txt)).

**Timed cycle** (development run, Learner Lab, [timed-apply-readyz.txt](evidence/timed-apply-readyz.txt)): `terraform apply` from an
empty state **3 min 16 s (122 resources)**, 3/3 k3s nodes Ready after 4 min 52 s, **`/readyz` 200 6 min 10 s after the apply started**;
`terraform destroy` **122 destroyed in 4 min 49 s, one pass** ([teardown-run2.txt](evidence/teardown-run2.txt)). The own-account
platform is not torn down before the defense (§13), so this cycle was not repeated here.

## 12. Monitoring and logging

**Dashboards.** CloudWatch `ci-dias-abris-5261-platform`: ALB requests/5xx, p50/p95 latency, agent CPU vs the
80 % line + node count, healthy/unhealthy targets, MySQL replica lag, data disk %, app status codes from
logs. Grafana (kube-prometheus-stack, dashboard as code
[40-grafana-dashboard.yaml.tftpl](k8s/platform/40-grafana-dashboard.yaml.tftpl)): app RED (rate, errors,
duration), pods + HPA replicas, node CPU/memory, MySQL (mysqld-exporter).

**Screenshots, 2026-12-15 14:00–16:12 UTC** (k6 test 14:24–14:38, self-heal 14:41, DB failover 15:46, failback 15:49–15:55,
alarm drill 16:00–16:09). The CloudWatch graphs are rendered by CloudWatch itself through the API
([scripts/cw-snapshot.py](scripts/cw-snapshot.py), `GetMetricWidgetImage` with each widget's own definition from
the dashboard), so they can be regenerated from the command line; Grafana is reached through an SSM port-forward
([scripts/grafana-tunnel.sh](scripts/grafana-tunnel.sh) — it stays a ClusterIP service with a read-only anonymous view).

| CloudWatch dashboard `ci-dias-abris-5261-platform` | |
|---|---|
| ![ALB requests / 5xx](evidence/screenshots/cw-alb-requests-5xx.png) | ![ALB latency](evidence/screenshots/cw-alb-latency-p50-p95.png) |
| ![Agent CPU and nodes](evidence/screenshots/cw-k3s-agents-cpu-alarm-80-and-node-count.png) | ![Targets](evidence/screenshots/cw-healthy-unhealthy-targets.png) |
| ![Replica lag](evidence/screenshots/cw-mysql-replica-lag-s.png) | ![Data disk](evidence/screenshots/cw-mysql-data-disk-used.png) |

Each alarm drawn with its threshold: [5xx > 5/min](evidence/screenshots/cw-alarm-5xx-above-5-per-min.png),
[CPU > 80 %](evidence/screenshots/cw-alarm-k8s-nodes-cpu-above-80.png),
[unhealthy targets](evidence/screenshots/cw-alarm-unhealthy-targets.png), [p95 > 1 s](evidence/screenshots/cw-alarm-p95-latency-above-1s.png),
[replica lag](evidence/screenshots/cw-alarm-mysql-replica-lag.png), data disk [primary](evidence/screenshots/cw-alarm-mysql-primary-data-disk-above-80.png) /
[replica](evidence/screenshots/cw-alarm-mysql-replica-data-disk-above-80.png). Reading them: the request graph shows the two k6 spikes
(≈12 000 and ≈15 000 requests/min); unhealthy targets rise at 14:42 (killed agent), 15:47 (DB failover: readiness fails) and
16:01–16:05 (alarm drill); the replica-lag graph jumps to the 99 999 "replication stopped" sentinel for ~2 min while the failback
rebuilt replication (15:53–15:55) — shorter than the lag alarm's evaluation window, so that alarm stayed `OK`.

Grafana dashboard `ci-dias-abris-5261 photo-gallery platform`, captured during the second spike (browser time UTC+5):

![Grafana: rate, errors, latency, HPA](evidence/screenshots/grafana-1-rate-latency-hpa.jpg)
![Grafana: pods, nodes](evidence/screenshots/grafana-2-pods-nodes.jpg)
![Grafana: MySQL](evidence/screenshots/grafana-3-mysql.jpg)

The "5xx error ratio" panel shows *No data* because there were no 5xx series in the window; p95 inside the platform stays below
100 ms during both spikes; HPA 2 → 8 within a minute of each spike (the dip to 4 is the scale-down window between spikes); node
CPU peaks at ≈ 44 %; MySQL connections on the primary 5 → 37, replica lag 0.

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

**Evidence** ([alarm-drill.txt](evidence/alarm-drill.txt), [alarm-drill.sh](scripts/drills/alarm-drill.sh), [alarms.txt](evidence/alarms.txt)):
app scaled to 0 at 16:00 UTC, traffic sent:

```
16:04:23  ci-dias-abris-5261-5xx-above-5-per-min   OK -> ALARM    (18 target 5xx in one minute)
16:05:22  ci-dias-abris-5261-unhealthy-targets     OK -> ALARM    (2 unhealthy targets, 2 periods)
          (scaled back to 2 replicas, rollout OK)
16:08:23  ci-dias-abris-5261-5xx-above-5-per-min   ALARM -> OK
16:09:22  ci-dias-abris-5261-unhealthy-targets     ALARM -> OK
```
The 5xx alarm had already fired for real during the DB failover (15:50 → OK 15:51).

**Finding — the notifications were never delivered** ([alarm-drill-email.txt](evidence/alarm-drill-email.txt),
[alarm-actions-before-kms-fix.txt](evidence/alarm-actions-before-kms-fix.txt)). When I subscribed my e-mail on 2026-12-17
(`TF_VAR_alert_email`, set from the environment so the address is not in this public repository), the alarm *action* history
showed `Failed to execute action arn:aws:sns:…:ci-dias-abris-5261-alerts` for every state change of the drills above. The topic
was encrypted with the AWS-managed key `alias/aws/sns`, whose key policy cannot be changed and does not let the CloudWatch and
Budgets service principals use it. The alarms changed state correctly, but no message would ever have reached anyone — a
monitoring system that looks fine until the day it is needed. Fix in [monitoring/main.tf](terraform/modules/monitoring/main.tf):
a customer-managed KMS key (`alias/ci-dias-abris-5261-sns`, rotation on, $1/month) whose policy allows `kms:Decrypt` and
`kms:GenerateDataKey*` for `cloudwatch.amazonaws.com` and `budgets.amazonaws.com`.

Delivery test after the fix (13:58 UTC), with CloudWatch's documented method `aws cloudwatch set-alarm-state`:

```
18:58:10 (UTC+5)  StateUpdate  Alarm updated from OK to ALARM
18:58:11          Action       Successfully executed action arn:aws:sns:ap-southeast-2:…:ci-dias-abris-5261-alerts
18:59:10          StateUpdate  Alarm updated from ALARM to OK        (re-evaluated from the real metric)
18:59:10          Action       Successfully executed action arn:aws:sns:ap-southeast-2:…:ci-dias-abris-5261-alerts
```
Both e-mails (ALARM and OK) arrived. I first tried to repeat the real-traffic drill without the cluster by pointing the ALB health
check at a missing path: the ALB **fails open** when every target is unhealthy and kept serving 200, so that produces no 5xx — the
health check was restored to `/readyz` within 4 minutes. The scale-to-0 drill could not be repeated on 2026-12-17 because SSM Run
Command is denied (§10).

**Centralized logs.** Fluent Bit DaemonSet → `/ci-dias-abris-5261/k8s/app` (JSON, enriched with pod/node);
CloudWatch agent on the MySQL VMs → `/ci-dias-abris-5261/db/mysql` (error + slow log); ALB access logs → bucket `ci-dias-abris-5261-logs`.
The app uses the ALB's `X-Amzn-Trace-Id` as `request_id` and returns it in `x-request-id`, so one request can
be followed from the ALB log to the pod log. Saved query `ci-dias-abris-5261/follow-one-request_id`.

**Evidence** ([trace-request.txt](evidence/trace-request.txt), client IP redacted): `x-request-id: Root=1-6b2154a3-2a969cd2168eecf42b22e057`
(GET `/api/items?limit=1`, 14:54:27 UTC) appears in the ALB access log line (target `10.80.11.230:30080`, `200`, target processing
8 ms) and in the app log in CloudWatch Logs Insights (`request_id`, `status 200`, `duration_ms 5.4`, pod `photo-gallery-c6bc5c59f-zzls8`
on `ip-10-80-11-230`).

## 13. High availability, Well-Architected and cost

**Zone-failure drill** ([zone-failure.sh](scripts/drills/zone-failure.sh) `ap-southeast-2b`): cordon + drain every agent in
the zone, remove the zone's subnet from the agent ASG (no new node lands there), probe the site the
whole time, then restore. Traffic continues from AZ a.

**First run** ([drill-zone-failure-run1.txt](evidence/drill-zone-failure-run1.txt), [probe-zone-ap-southeast-2b-run1.csv](evidence/probe-zone-ap-southeast-2b-run1.csv)), 15:00 UTC:
**138 probes, 7 failed, longest outage 15.3 s** (HTTP 502). After the earlier drills both app pods *and both Traefik pods* were on the
single 2b agent; Traefik had no PodDisruptionBudget, so the drain evicted both Traefik replicas at once and the ALB had nowhere to
send requests until the new ones were ready. Re-balancing with a rollout then showed the second problem: every new pod landed in
the *other* zone again, because `topologySpreadConstraints` counted the old pods of the same Deployment. Fixes (`893b930`):
Traefik `podDisruptionBudget: minAvailable 1`, and `matchLabelKeys: [pod-template-hash]` on the spread constraints of the app and
Traefik — the next CI rollout put one app pod in each zone and Traefik is now spread 1 + 1.

**Re-run with the fixes** ([drill-zone-failure.txt](evidence/drill-zone-failure.txt), [probe-zone-ap-southeast-2b.csv](evidence/probe-zone-ap-southeast-2b.csv)), 15:25 UTC:

```
before: app pods on ip-10-80-11-230 (2b) and ip-10-80-10-13 (2a); Traefik 1 + 1
== zone ap-southeast-2b drained in 75 s   (app pod, Traefik and monitoring pods evicted to 2a, one at a time)
== during: ip-10-80-11-230 Ready,SchedulingDisabled; 2/2 app pods Running on ip-10-80-10-13; HPA 2/2
probe: 137 requests, 0 failed, longest outage 0s
== restore: subnet re-added to the ASG, node uncordoned — no instance terminated (AZRebalance suspended)
```

A development run had found the opposite failure on restore: re-adding the zone triggered ASG **AZRebalance**, which terminated
the healthy node in the other zone (~15 min outage); `suspended_processes = ["AZRebalance"]` has been on the agent ASG since then.

Known limit (stated honestly): losing **ap-southeast-2a** would also take the k3s server, the NAT instance and
the MySQL primary — the running pods keep serving from AZ b, but the DB needs the failover drill
(72 s measured, within RTO) and private egress stops until the NAT is recreated by `terraform apply`.

**Well-Architected review**

- **Operational excellence.** Everything is code (Terraform, manifests, user data, dashboards); deploys
  are pipeline-only, a deploy that never gets Ready fails the pipeline while the old pods keep serving, rollback is one workflow; runbook + drill scripts make operations
  repeatable. Gap: no automated DB failover.
- **Security.** Private subnets for nodes and DB, SG-to-SG references + DB NACL, no SSH, IMDSv2, SSM secrets
  with per-role paths, OIDC CI without stored keys, encrypted EBS/S3/SNS, non-root read-only containers,
  three scanners in CI (§10).
- **Reliability.** Two AZs for nodes and DB, HPA + ASG, PDB, zone spreading, health checks at ALB and kubelet,
  replica + hourly backups meeting RPO 1 h, timed restore/failover drills against RTO 4 h. Single points:
  k3s server, NAT instance (budget trade-offs, ADR-0001/0002).
- **Performance efficiency.** Burstable t3 instances suit spiky load; fast HPA scale-up, slower scale-down;
  S3 gateway endpoint for large objects; presigned URLs so photo bytes bypass the pods.
- **Cost optimization.** k3s instead of EKS (−$73/mo), NAT instance instead of NAT GW (−$75/mo vs one per AZ),
  SSM instead of Secrets Manager, lifecycle tiering, 7-day retention, AWS Budget with alerts, the platform runs only for the
  evaluation window.
- **Sustainability.** Small right-sized instances, Graviton NAT, scale-in to minimum after spikes, data expired by
  lifecycle; the platform runs only while it is being evaluated.

**Cost estimate** (ap-southeast-2 On-Demand, 730 h; $/h is per row, i.e. quantity × unit price; unit prices from the AWS Price
List API, [pricing-ap-southeast-2.txt](evidence/pricing-ap-southeast-2.txt)):

| Item | Qty | $/h | $/month |
|---|---|---|---|
| t3.small (k3s server, 2 agents, ClickHouse) — $0.0264 | 4 | 0.1056 | 77.09 |
| t3.micro (MySQL primary + replica) — $0.0132 | 2 | 0.0264 | 19.27 |
| t4g.micro (NAT) — $0.0106 | 1 | 0.0106 | 7.74 |
| ALB ($0.0252/h + ~1 LCU × $0.008) | 1 | 0.0332 | 24.24 |
| Public IPv4 (ALB ×2, NAT ×1) — $0.005 | 3 | 0.0150 | 10.95 |
| EBS gp3 124 GB (roots + data, `describe-volumes`) — $0.096/GB-mo | — | 0.0163 | 11.90 |
| Snapshots, CloudWatch logs/metrics, ECR, S3, KMS key ($1), SNS | — | ~0.008 | ~6 |
| **Total** | | **≈ 0.214** | **≈ 156** |

24/7 the platform would cost **≈ $156/month — six times the $25 cap** (Sydney is ~25 % dearer than us-east-1, where the
same table gives ≈ $127). The operating model is therefore "run only while it is evaluated": deployed 2026-12-15 13:38 UTC, kept
up for the defense and destroyed after 2026-12-19 — ≈ 106 h × $0.214 ≈ **$23**, still inside the $25 budget; the account's
promotional credits pay for it. The `ci-dias-abris-5261-monthly-25usd` budget (50/80/100 % actual, 100 % forecast → SNS) watches
the real figure.

**Actual spend** ([cost-explorer.txt](evidence/cost-explorer.txt)): AWS Budget `ci-dias-abris-5261-monthly-25usd`, limit 25 USD,
4 notifications to SNS; Cost Explorer showed **$0.00** for December on 2026-12-15 16:19 UTC and could not forecast yet
(`DataUnavailableException: Insufficient amount of historical data` — a new account; Cost Explorer lags up to 24 h).
Re-checked on 2026-12-16 08:01 UTC, 18 h after the apply: Cost Explorer still has **no usage records at all** (usage quantity 0),
so the expected figure is the price table: 18.4 h × $0.214 ≈ **$3.9**, paid from the promotional credits.

Re-checked on **2026-12-17 15:30 UTC**, when Cost Explorer had caught up (`RECORD_TYPE` and `USAGE_TYPE` breakdowns in
[cost-explorer.txt](evidence/cost-explorer.txt)). The account is shared with my DevOps course project (`dv-dias-abris-7316-*`,
its own VPC), and the `Project` cost-allocation tag was never activated, so the project's share is attributed by usage type:

| 2026-12-01 … 12-17 (Cost Explorer, Usage records) | Account | ci-dias-abris-5261 |
|---|---|---|
| 12-15 (from 13:38 UTC) | $4.81 | ≈ $2.34 |
| 12-16 (full day) | $10.74 | ≈ $5.23 |
| 12-17 (partial, Cost Explorer lags) | $1.87 | ≈ $0.87 |
| **Gross usage** | **$17.43** | **≈ $8.44** |
| Promotional credits | −$17.43 | |
| **Billed** | **$0.00** | |

Attribution: t3/t4g instance hours are this project's only; the m7i-flex instance, the NAT Gateway and Secrets Manager are the
DevOps project's; the two ALBs and the six public IPv4 addresses (3 + 3) are split in half; EBS by volume size (124 of 164 GB);
the rest (S3 requests, snapshots, CloudWatch, ECR) is counted as this project's, so the share is an upper bound. A full day is
**≈ $5.23 ≈ $0.218/h**, within 2 % of the $0.214/h price table, so the window to 2026-12-19 stays at **≈ $23 < $25**.

**AWS Pricing Calculator** ([pricing-calculator.jpg](evidence/screenshots/pricing-calculator.jpg), done on 2026-12-09 for the
development region **us-east-1**): the six priced rows of the us-east-1 version of this table were entered one by one and the
calculator returned exactly the same figures (t3.small ×4 60.74, t3.micro ×2 15.18, t4g.nano 3.07, ALB 22.27, EBS 124 GB 9.92,
IPv4 ×3 10.95 — **$122.13/month**), which validates the method used for the Sydney table above.

![AWS Pricing Calculator estimate (us-east-1)](evidence/screenshots/pricing-calculator.jpg)

**Optimizations** (≥ 3):
1. **Run only while evaluated / teardown between sessions** (the operating model) — 24/7 ≈ $156 → ≈ $23 for this project.
2. **Merge ClickHouse onto the replica VM** (or run it as a pod with a PVC): −$19/mo.
3. **Compute Savings Plan / Spot for agents** (agents are stateless, ASG replaces them): Spot ≈ −60 % on agents, −$23/mo.
4. **Drop the second ALB-AZ public IPv4 / use IPv6-only egress where possible** and shut down the NAT outside sessions.
5. **Graviton (t4g) for all nodes** — ~20 % cheaper per vCPU (needs an arm64 image build in CI).

**Teardown**

This account's platform stays up through the defense (2026-12-18) and is destroyed after 2026-12-19:
`terraform -chdir=terraform/envs/prod destroy`, then the state bucket (`terraform/bootstrap`). That the code tears everything down
cleanly was proven in the development account ([teardown-run2.txt](evidence/teardown-run2.txt)): **122 resources destroyed in one
pass (4 min 49 s)**, afterwards 0 instances, volumes, snapshots, VPCs, load balancers, SSM parameters and ECR repositories; the
direct `describe-*` calls are the proof, because the tagging API lists deleted resources for a while.

## 14. Reflection

**Hardest problem.** The hardest part was not building the platform but making the self-hosted database behave like a
managed one. RDS would have given me failover, backups and a stable endpoint for free; with two MySQL VMs I had to build
each of those myself. The app must reach "the primary" without knowing which VM that is, so the cluster has a selector-less
Service whose EndpointSlice the failover script rewrites; the `app_rw` user is restricted by host, and because pod traffic
is SNATed to the node IP, the host masks had to match the node subnets, not the pod network. The failover itself worked on
the first own-account run (72 s, no lost writes), but switching *back* failed in a way I did not expect: the app's
connection pool kept talking to the old primary, which was now read-only, so writes returned HTTP 500. A failover is only
finished when the clients have moved too — that is now a step in the script.

**What broke, and what it taught me.** Most of what I learned came from things that looked fine until a drill or a live test
proved otherwise:
- *A green dashboard is not proof.* Under the load test every request succeeded, yet 1 830 analytics events were silently
  dropped because the shared ClickHouse client used one session for concurrent inserts. In a development run the backup
  timers on the MySQL VMs never started because the VMs booted before the NAT instance — the site was green, only an empty
  graph showed it. And every alarm changed state correctly while not a single e-mail could be sent, because the SNS topic's
  AWS-managed key did not allow CloudWatch to use it. I now count what was *written* and *delivered*, not only what was *answered*.
- *Least privilege has to be tested, not read.* My IAM policies were scoped per path and looked correct, but a live deny test
  showed every VM could read every secret: the AWS-managed `AmazonSSMManagedInstanceCore` policy, which I attached only for
  Session Manager, allows `ssm:GetParameter` on `*`. Replacing it with an agent-only policy was a small change; finding it
  needed the test.
- *Small instances fail in surprising places.* MySQL was OOM-killed on a t3.micro in the middle of a password rotation, the NAT
  instance ran out of memory while installing packages, and the 2 GiB k3s server hung. Swap and right-sizing fixed them,
  but only because the drills made the failures visible before an exam did.
- *High availability is in the details.* The first zone-failure drill caused 15 s of 502s although everything was
  "replicated": both Traefik pods sat on one node and had no PodDisruptionBudget, and the topology spread counted old pods
  during rollouts. Two short config changes fixed it, and the re-run had 0 failed requests. In the Learner Lab the same
  drill once caused a 15-minute outage because the ASG's AZRebalance terminated the healthy node.
- *The account is part of the system.* The Free plan refused my NAT instance type, bucket names were still taken by the old
  account, GitHub's OIDC token now carries immutable repository IDs, and the account's vCPU quota is smaller than my ASG's
  maximum — so the cluster cannot actually scale out until the quota is raised. None of this shows up in the Terraform code.

**Moving from the Learner Lab to my own account** turned out to be useful rather than just extra work: the lab's
`LabInstanceProfile` had hidden the IAM problem, and the lab blocked DLM and the S3 bucket resource, so several parts of
the design were only really tested here.

**What I would do differently next time.** Run the drills from day one instead of at the end; automate DB failover
(Orchestrator or a small controller with a health check) instead of a script; use a real domain with an ACM certificate;
run a highly available k3s control plane (three servers with embedded etcd); use Spot instances for the stateless agents
and arm64 images; and check account quotas before choosing ASG limits.

**Sources and tools.** Course materials and the template repository; AWS, Terraform, k3s, kube-prometheus-stack,
Fluent Bit, MySQL and ClickHouse documentation; Trivy, gitleaks and k6.
**Use of AI.** I used Claude Code (Anthropic) throughout the project: to scaffold the Terraform modules, Kubernetes
manifests and scripts, to run commands in my terminal (apply, deploys, drills, evidence collection) and to draft parts of
this report, including a first draft of this reflection, based on the findings above. I directed the work,
reviewed the changes and the evidence, and I am responsible for the result.
