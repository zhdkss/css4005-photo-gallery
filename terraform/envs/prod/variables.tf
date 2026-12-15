# ---------------- personal variant (values in terraform.tfvars) ----------------
variable "prefix" {
  description = "variant resource_prefix: every resource name + Project tag"
  type        = string
}
variable "app_name" {
  description = "variant theme -> APP_NAME"
  type        = string
}
variable "vpc_cidr" { type = string }
variable "traffic_pattern" {
  type = string
  validation {
    condition     = contains(["steady", "spiky", "scheduled-peaks"], var.traffic_pattern)
    error_message = "traffic_pattern must be steady, spiky or scheduled-peaks"
  }
}
variable "rpo_minutes" { type = number }
variable "rto_minutes" { type = number }
variable "monthly_budget_usd" { type = number }
variable "db_engine" {
  type = string
  validation {
    condition     = var.db_engine == "mysql"
    error_message = "this platform implements the variant engine: mysql"
  }
}
variable "clickhouse_required" { type = bool }
variable "cluster" {
  description = "variant cluster value (as given)"
  type        = string
}
variable "cluster_build" {
  description = "what is actually built (ADR-0001)"
  type        = string
}
variable "hpa_cpu_target" { type = number }
variable "password_min_length" {
  type = number
  validation {
    condition     = var.password_min_length >= 12 && var.password_min_length <= 16
    error_message = "variant range is 12-16"
  }
}
variable "password_require_symbol" { type = bool }
variable "alert_cpu_pct" { type = number }
variable "alert_5xx_per_min" { type = number }
variable "backup_retention_days" { type = number }

# ---------------- platform settings ----------------
variable "region" { type = string }
variable "azs" { type = list(string) }

variable "node_cpu_target" {
  description = "ASG target tracking for k3s agents (sensible value below alert_cpu_pct)"
  type        = number
}

variable "server_instance_type" { type = string }
variable "agent_instance_type" { type = string }
variable "agent_min" { type = number }
variable "agent_max" { type = number }
variable "mysql_instance_type" { type = string }
variable "clickhouse_instance_type" { type = string }
variable "nat_instance_type" { type = string }

variable "bucket_suffix" {
  type    = string
  default = ""
}

variable "use_lab_role" {
  type    = bool
  default = false
}
variable "github_repo" {
  type    = string
  default = ""
}
variable "github_repo_ids" {
  type    = string
  default = ""
}
variable "create_github_oidc_provider" {
  type    = bool
  default = true
}
variable "alert_email" {
  description = "Set with TF_VAR_alert_email or -var; not a secret but kept out of git"
  type        = string
  default     = ""
}
