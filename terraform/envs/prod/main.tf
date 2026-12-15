# Root module: wires the modules together from the variant values in
# terraform.tfvars. One `terraform apply` builds the whole platform; one
# `terraform destroy` removes it (buckets/registry use force_destroy).

locals {
  vpc_cidr = var.vpc_cidr
  # fixed private IPs inside the variant CIDR (documented in the subnet plan)
  server_ip     = cidrhost(cidrsubnet(local.vpc_cidr, 8, 10), 10) # 10.80.10.10
  primary_ip    = cidrhost(cidrsubnet(local.vpc_cidr, 8, 20), 10) # 10.80.20.10
  replica_ip    = cidrhost(cidrsubnet(local.vpc_cidr, 8, 21), 10) # 10.80.21.10
  clickhouse_ip = cidrhost(cidrsubnet(local.vpc_cidr, 8, 20), 20) # 10.80.20.20

  app_supernet = cidrsubnet(local.vpc_cidr, 7, 5)  # 10.80.10.0/23 = both app subnets
  db_supernet  = cidrsubnet(local.vpc_cidr, 7, 10) # 10.80.20.0/23 = both db subnets

  sns_topic_arn = "arn:aws:sns:${var.region}:${data.aws_caller_identity.this.account_id}:${var.prefix}-alerts"
}

data "aws_caller_identity" "this" {}

module "storage" {
  source                = "../../modules/storage"
  prefix                = var.prefix
  backup_retention_days = var.backup_retention_days
  bucket_suffix         = var.bucket_suffix
  create_buckets        = !var.use_lab_role # Learner Lab: buckets come from scripts/lab-buckets.sh
}

module "registry" {
  source   = "../../modules/registry"
  prefix   = var.prefix
  app_name = var.app_name
}

module "secrets" {
  source                  = "../../modules/secrets"
  prefix                  = var.prefix
  password_min_length     = var.password_min_length
  password_require_symbol = var.password_require_symbol
}

module "network" {
  source               = "../../modules/network"
  prefix               = var.prefix
  region               = var.region
  vpc_cidr             = var.vpc_cidr
  azs                  = var.azs
  nat_instance_type    = var.nat_instance_type
  nat_instance_profile = module.security.nat_instance_profile
}

# network <-> security reference each other (NAT needs an instance profile,
# SGs need the VPC). Terraform resolves this per resource, so there is no cycle.
module "security" {
  source                      = "../../modules/security"
  prefix                      = var.prefix
  region                      = var.region
  vpc_id                      = module.network.vpc_id
  bucket_arn                  = module.storage.bucket_arn
  ecr_repo_arn                = module.registry.repository_arn
  sns_topic_arn               = local.sns_topic_arn
  use_lab_role                = var.use_lab_role
  github_repo                 = var.github_repo
  github_repo_ids             = var.github_repo_ids
  create_github_oidc_provider = var.create_github_oidc_provider
}

module "database" {
  source     = "../../modules/database"
  depends_on = [module.network, module.secrets]
  providers  = { aws = aws, aws.untagged = aws.untagged }

  prefix           = var.prefix
  region           = var.region
  azs              = var.azs
  db_subnet_ids    = module.network.db_subnet_ids
  sg_db            = module.security.sg_db
  sg_clickhouse    = module.security.sg_clickhouse
  instance_profile = module.security.db_instance_profile
  dlm_role_arn     = module.security.dlm_role_arn
  dlm_enabled      = !var.use_lab_role # Learner Lab: hourly snapshot timer on the VMs instead
  bucket           = module.storage.bucket
  db_log_group     = "/${var.prefix}/db/mysql"

  primary_ip       = local.primary_ip
  replica_ip       = local.replica_ip
  clickhouse_ip    = local.clickhouse_ip
  app_cidr_netmask = "${cidrhost(local.app_supernet, 0)}/255.255.254.0"
  db_cidr_netmask  = "${cidrhost(local.db_supernet, 0)}/255.255.254.0"
  app_cidr_prefix  = local.app_supernet

  mysql_instance_type      = var.mysql_instance_type
  clickhouse_instance_type = var.clickhouse_instance_type
  clickhouse_enabled       = var.clickhouse_required

  password_min_length     = var.password_min_length
  password_require_symbol = var.password_require_symbol
  backup_retention_days   = var.backup_retention_days
}

module "cluster" {
  source     = "../../modules/cluster"
  depends_on = [module.network, module.secrets]

  prefix            = var.prefix
  region            = var.region
  vpc_id            = module.network.vpc_id
  vpc_cidr          = var.vpc_cidr
  app_subnet_ids    = module.network.app_subnet_ids
  public_subnet_ids = module.network.public_subnet_ids
  sg_alb            = module.security.sg_alb
  sg_node           = module.security.sg_node
  instance_profile  = module.security.node_instance_profile
  bucket            = module.storage.bucket
  logs_bucket       = module.storage.logs_bucket
  sns_topic_arn     = local.sns_topic_arn
  app_log_group     = "/${var.prefix}/k8s/app"

  server_ip        = local.server_ip
  mysql_primary_ip = local.primary_ip
  mysql_replica_ip = local.replica_ip
  clickhouse_ip    = local.clickhouse_ip

  server_instance_type = var.server_instance_type
  agent_instance_type  = var.agent_instance_type
  agent_min            = var.agent_min
  agent_max            = var.agent_max
  node_cpu_target      = var.node_cpu_target
  hpa_cpu_target       = var.hpa_cpu_target
  alert_cpu_pct        = var.alert_cpu_pct
}

module "monitoring" {
  source = "../../modules/monitoring"

  prefix             = var.prefix
  region             = var.region
  alb_arn_suffix     = module.cluster.alb_arn_suffix
  tg_arn_suffix      = module.cluster.target_group_arn_suffix
  asg_name           = module.cluster.asg_name
  alert_cpu_pct      = var.alert_cpu_pct
  alert_5xx_per_min  = var.alert_5xx_per_min
  monthly_budget_usd = var.monthly_budget_usd
  log_retention_days = var.backup_retention_days
  alert_email        = var.alert_email
  enable_budget      = !var.use_lab_role
}
