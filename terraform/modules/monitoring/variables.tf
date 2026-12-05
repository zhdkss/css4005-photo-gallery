variable "prefix" { type = string }
variable "region" { type = string }
variable "alb_arn_suffix" { type = string }
variable "tg_arn_suffix" { type = string }
variable "asg_name" { type = string }
variable "alert_cpu_pct" { type = number }
variable "alert_5xx_per_min" { type = number }
variable "monthly_budget_usd" { type = number }
variable "log_retention_days" { type = number }

variable "alert_email" {
  description = "Where alarms and budget notifications go (confirm the SNS e-mail once)"
  type        = string
  default     = ""
}

variable "enable_budget" {
  description = "false on Learner Lab (Budgets not available there)"
  type        = bool
  default     = true
}
