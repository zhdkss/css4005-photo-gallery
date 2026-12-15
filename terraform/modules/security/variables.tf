variable "prefix" { type = string }
variable "region" { type = string }
variable "vpc_id" { type = string }
variable "bucket_arn" { type = string }
variable "ecr_repo_arn" { type = string }
variable "sns_topic_arn" { type = string }

variable "use_lab_role" {
  description = "AWS Academy Learner Lab: use LabRole / LabInstanceProfile instead of creating roles"
  type        = bool
  default     = false
}

variable "github_repo" {
  description = "owner/repo allowed to assume the CI role through GitHub OIDC (empty = no CI role)"
  type        = string
  default     = ""
}
variable "github_repo_ids" {
  description = "owner@id/repo@id as GitHub now writes it into the OIDC sub claim (immutable IDs; empty = name form only)"
  type        = string
  default     = ""
}

variable "create_github_oidc_provider" {
  description = "false if the account already has the token.actions.githubusercontent.com provider"
  type        = bool
  default     = true
}
