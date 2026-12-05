# Personal variant for CSS4005 final project. NO SECRETS IN THIS FILE.
# Every value below is applied somewhere; see REPORT.md section 1.

# ---- variant ----
prefix                  = "ci-dias-abris-5261" # resource_prefix
app_name                = "photo-gallery"      # theme: Photo gallery (items = photos)
vpc_cidr                = "10.80.0.0/16"
traffic_pattern         = "spiky"                  # -> target tracking (ASG + HPA)
rpo_minutes             = 60                       # 1 h  -> hourly snapshots + hourly dumps + async replica
rto_minutes             = 240                      # 4 h  -> restore + failover drills must finish within it
monthly_budget_usd      = 25                       # -> AWS Budget + small instance sizes + NAT instance
db_engine               = "mysql"                  # self-hosted primary + replica
clickhouse_required     = true                     # self-hosted ClickHouse node
cluster                 = "managed-k8s-if-credits" # variant value
cluster_build           = "k3s-on-autoscaled-vms"  # ADR-0001: EKS does not fit a $25 cap
hpa_cpu_target          = 60
password_min_length     = 15
password_require_symbol = true
alert_cpu_pct           = 80
alert_5xx_per_min       = 5
backup_retention_days   = 7

# ---- platform ----
region          = "us-east-1"
azs             = ["us-east-1a", "us-east-1b"]
node_cpu_target = 70 # ASG target, below the 80 % alarm

server_instance_type     = "t3.small"
agent_instance_type      = "t3.small"
agent_min                = 2
agent_max                = 4
mysql_instance_type      = "t3.micro"
clickhouse_instance_type = "t3.small"
nat_instance_type        = "t4g.nano"

use_lab_role                = true # AWS Academy Learner Lab: VMs use LabInstanceProfile, DLM uses LabRole, no IAM roles created
github_repo                 = ""   # Learner Lab cannot create the OIDC role; CI uses lab session keys (own account: "zhdkss/css4005-photo-gallery")
create_github_oidc_provider = false
