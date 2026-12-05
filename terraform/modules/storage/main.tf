# Photos bucket (attachments, logical DB backups, deploy/bootstrap files) and a
# separate logs bucket for ALB access logs. Both: Block Public Access, SSE,
# TLS-only, versioning, lifecycle.

variable "prefix" { type = string }
variable "backup_retention_days" { type = number }

data "aws_elb_service_account" "this" {}

resource "aws_s3_bucket" "photos" {
  bucket        = "${var.prefix}-photos"
  force_destroy = true # lab project: `terraform destroy` must leave nothing behind
}

resource "aws_s3_bucket" "logs" {
  bucket        = "${var.prefix}-logs"
  force_destroy = true
}

locals {
  buckets = { photos = aws_s3_bucket.photos, logs = aws_s3_bucket.logs }
}

resource "aws_s3_bucket_public_access_block" "this" {
  for_each                = local.buckets
  bucket                  = each.value.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "this" {
  for_each = local.buckets
  bucket   = each.value.id
  rule { object_ownership = "BucketOwnerEnforced" }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "this" {
  for_each = local.buckets
  bucket   = each.value.id
  rule {
    # SSE-S3: ALB access logs only support SSE-S3; same key type for both buckets.
    apply_server_side_encryption_by_default { sse_algorithm = "AES256" }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_versioning" "this" {
  for_each = local.buckets
  bucket   = each.value.id
  versioning_configuration { status = "Enabled" }
}

resource "aws_s3_bucket_lifecycle_configuration" "photos" {
  bucket     = aws_s3_bucket.photos.id
  depends_on = [aws_s3_bucket_versioning.this]

  rule {
    id     = "photos-to-infrequent-access"
    status = "Enabled"
    filter { prefix = "items/" }
    transition {
      days          = 30
      storage_class = "STANDARD_IA"
    }
    transition {
      days          = 180
      storage_class = "GLACIER_IR"
    }
    noncurrent_version_expiration { noncurrent_days = 30 }
  }

  rule {
    id     = "logical-backups-retention"
    status = "Enabled"
    filter { prefix = "backups/" }
    expiration { days = var.backup_retention_days } # variant: 7 days
    noncurrent_version_expiration { noncurrent_days = 1 }
  }

  rule {
    id     = "deploy-artifacts"
    status = "Enabled"
    filter { prefix = "deploy/" }
    expiration { days = 30 }
    noncurrent_version_expiration { noncurrent_days = 1 }
  }

  rule {
    id     = "abort-multipart"
    status = "Enabled"
    filter {}
    abort_incomplete_multipart_upload { days_after_initiation = 1 }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "logs" {
  bucket     = aws_s3_bucket.logs.id
  depends_on = [aws_s3_bucket_versioning.this]
  rule {
    id     = "expire-access-logs"
    status = "Enabled"
    filter {}
    expiration { days = var.backup_retention_days }
    noncurrent_version_expiration { noncurrent_days = 1 }
  }
}

data "aws_iam_policy_document" "photos" {
  statement {
    sid     = "DenyInsecureTransport"
    effect  = "Deny"
    actions = ["s3:*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    resources = [aws_s3_bucket.photos.arn, "${aws_s3_bucket.photos.arn}/*"]
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

data "aws_iam_policy_document" "logs" {
  source_policy_documents = [replace(data.aws_iam_policy_document.photos.json, aws_s3_bucket.photos.arn, aws_s3_bucket.logs.arn)]
  statement {
    sid       = "AlbAccessLogs"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.logs.arn}/alb/*"]
    principals {
      type        = "AWS"
      identifiers = [data.aws_elb_service_account.this.arn]
    }
  }
}

resource "aws_s3_bucket_policy" "photos" {
  bucket     = aws_s3_bucket.photos.id
  policy     = data.aws_iam_policy_document.photos.json
  depends_on = [aws_s3_bucket_public_access_block.this]
}

resource "aws_s3_bucket_policy" "logs" {
  bucket     = aws_s3_bucket.logs.id
  policy     = data.aws_iam_policy_document.logs.json
  depends_on = [aws_s3_bucket_public_access_block.this]
}

output "bucket" { value = aws_s3_bucket.photos.id }
output "bucket_arn" { value = aws_s3_bucket.photos.arn }
output "logs_bucket" { value = aws_s3_bucket.logs.id }
