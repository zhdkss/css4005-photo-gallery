# One-time: the remote-state bucket for terraform/envs/prod.
#   terraform -chdir=terraform/bootstrap init && terraform -chdir=terraform/bootstrap apply
# This tiny state stays local (it holds no secrets) and is gitignored.

terraform {
  required_version = ">= 1.10.0"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.0" }
  }
}

variable "prefix" {
  type    = string
  default = "ci-dias-abris-5261"
}

variable "region" {
  type    = string
  default = "ap-southeast-2"
}

provider "aws" {
  region = var.region
  default_tags { tags = { Project = var.prefix, ManagedBy = "terraform-bootstrap" } }
}

variable "create_bucket" {
  description = "false = bucket already exists (AWS Academy Learner Lab: an SCP blocks the reads of the aws_s3_bucket resource; create it with scripts/lab-buckets.sh)."
  type        = bool
  default     = true
}

resource "aws_s3_bucket" "state" {
  count         = var.create_bucket ? 1 : 0
  bucket        = "${var.prefix}-state"
  force_destroy = false
}

data "aws_s3_bucket" "state" {
  count  = var.create_bucket ? 0 : 1
  bucket = "${var.prefix}-state"
}

locals {
  state = var.create_bucket ? { id = aws_s3_bucket.state[0].id, arn = aws_s3_bucket.state[0].arn } : { id = data.aws_s3_bucket.state[0].id, arn = data.aws_s3_bucket.state[0].arn }
}

resource "aws_s3_bucket_versioning" "state" {
  bucket = local.state.id
  versioning_configuration { status = "Enabled" }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "state" {
  bucket = local.state.id
  rule {
    apply_server_side_encryption_by_default { sse_algorithm = "aws:kms" }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_public_access_block" "state" {
  bucket                  = local.state.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_policy" "state" {
  bucket     = local.state.id
  depends_on = [aws_s3_bucket_public_access_block.state]
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "DenyInsecureTransport"
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource  = [local.state.arn, "${local.state.arn}/*"]
      Condition = { Bool = { "aws:SecureTransport" = "false" } }
    }]
  })
}

output "state_bucket" { value = local.state.id }
