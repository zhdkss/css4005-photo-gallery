output "app_url" { value = "https://${module.cluster.alb_dns_name}" }
output "alb_dns_name" { value = module.cluster.alb_dns_name }
output "ecr_repository_url" { value = module.registry.repository_url }
output "bucket" { value = module.storage.bucket }
output "logs_bucket" { value = module.storage.logs_bucket }
output "k3s_server_instance_id" { value = module.cluster.server_instance_id }
output "agent_asg_name" { value = module.cluster.asg_name }
output "mysql_primary_instance_id" { value = module.database.primary_instance_id }
output "mysql_replica_instance_id" { value = module.database.replica_instance_id }
output "clickhouse_instance_id" { value = module.database.clickhouse_instance_id }
output "nat_instance_id" { value = module.network.nat_instance_id }
output "subnet_plan" { value = module.network.subnet_plan }
output "security_rule_table" { value = module.security.rule_table }
output "secret_parameter_names" { value = module.secrets.parameter_names }
output "ci_role_arn" { value = module.security.ci_role_arn }
output "alarm_names" { value = module.monitoring.alarm_names }
output "dashboard" { value = module.monitoring.dashboard_name }
output "least_privilege_policies" { value = module.security.policy_json }

output "variant" {
  description = "Variant values as applied (report section 1)"
  value = {
    prefix                  = var.prefix, theme = var.app_name, vpc_cidr = var.vpc_cidr, traffic_pattern = var.traffic_pattern
    rpo_minutes             = var.rpo_minutes, rto_minutes = var.rto_minutes, budget_usd = var.monthly_budget_usd
    db_engine               = var.db_engine, clickhouse = var.clickhouse_required, cluster = var.cluster, built = var.cluster_build
    hpa_cpu_target          = var.hpa_cpu_target, password_min_length = var.password_min_length
    password_require_symbol = var.password_require_symbol, alert_cpu_pct = var.alert_cpu_pct
    alert_5xx_per_min       = var.alert_5xx_per_min, backup_retention_days = var.backup_retention_days
  }
}
