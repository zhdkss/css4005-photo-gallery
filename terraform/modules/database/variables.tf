variable "prefix" { type = string }
variable "region" { type = string }
variable "azs" { type = list(string) }
variable "db_subnet_ids" { type = list(string) }
variable "sg_db" { type = string }
variable "sg_clickhouse" { type = string }
variable "instance_profile" { type = string }
variable "dlm_role_arn" { type = string }

variable "dlm_enabled" {
  description = "false = no DLM policy (AWS Academy Learner Lab denies dlm:*); each MySQL VM snapshots its data volume hourly instead."
  type        = bool
  default     = true
}
variable "bucket" { type = string }
variable "db_log_group" { type = string }

variable "primary_ip" { type = string }
variable "replica_ip" { type = string }
variable "clickhouse_ip" { type = string }

variable "app_cidr_netmask" {
  description = "App tier as MySQL host pattern, e.g. 10.80.10.0/255.255.254.0"
  type        = string
}
variable "db_cidr_netmask" {
  description = "DB tier as MySQL host pattern (replication user)"
  type        = string
}
variable "app_cidr_prefix" {
  description = "App tier in CIDR notation for ClickHouse HOST IP"
  type        = string
}

variable "mysql_instance_type" { type = string }
variable "clickhouse_instance_type" { type = string }
variable "clickhouse_enabled" { type = bool }

variable "data_volume_gb" {
  type    = number
  default = 10
}

variable "password_min_length" { type = number }
variable "password_require_symbol" { type = bool }
variable "backup_retention_days" { type = number }
