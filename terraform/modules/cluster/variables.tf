variable "prefix" { type = string }
variable "region" { type = string }
variable "vpc_id" { type = string }
variable "vpc_cidr" { type = string }
variable "app_subnet_ids" { type = list(string) }
variable "public_subnet_ids" { type = list(string) }
variable "sg_alb" { type = string }
variable "sg_node" { type = string }
variable "instance_profile" { type = string }
variable "bucket" { type = string }
variable "logs_bucket" { type = string }
variable "sns_topic_arn" { type = string }
variable "app_log_group" { type = string }

variable "server_ip" { type = string }
variable "mysql_primary_ip" { type = string }
variable "mysql_replica_ip" { type = string }
variable "clickhouse_ip" { type = string }

variable "server_instance_type" { type = string }
variable "agent_instance_type" { type = string }
variable "agent_min" { type = number }
variable "agent_max" { type = number }

variable "node_cpu_target" {
  description = "ASG target-tracking CPU % (kept below the alert_cpu_pct alarm)"
  type        = number
}
variable "hpa_cpu_target" { type = number }
variable "alert_cpu_pct" { type = number }

variable "k3s_channel" {
  type    = string
  default = "v1.33"
}

