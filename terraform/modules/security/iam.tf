# Least-privilege identities. With use_lab_role = true (AWS Academy Learner Lab)
# no role is created and every VM gets LabInstanceProfile; the policy documents
# below are still rendered (output "policy_json") so the report can show the
# policy we WOULD attach in a real account.

data "aws_caller_identity" "this" {}

locals {
  account   = data.aws_caller_identity.this.account_id
  param_arn = "arn:aws:ssm:${var.region}:${local.account}:parameter/${var.prefix}"
  create    = !var.use_lab_role
}

# ---------------- k8s nodes (server + agents; pods use the node role) ----------------
data "aws_iam_policy_document" "node" {
  statement {
    sid       = "ReadOwnAppSecrets"
    actions   = ["ssm:GetParameter", "ssm:GetParameters"]
    resources = ["${local.param_arn}/app/*", "${local.param_arn}/k3s/*", "${local.param_arn}/db/app_rw", "${local.param_arn}/clickhouse/analytics"]
  }
  statement {
    sid       = "DecryptSecureStringsViaSsmOnly"
    actions   = ["kms:Decrypt"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["ssm.${var.region}.amazonaws.com"]
    }
  }
  statement {
    sid       = "PullOwnImage"
    actions   = ["ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer", "ecr:BatchCheckLayerAvailability"]
    resources = [var.ecr_repo_arn]
  }
  statement {
    sid       = "EcrLogin"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"] # this action has no resource-level permissions
  }
  statement {
    sid       = "PhotosPrefixReadWrite"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${var.bucket_arn}/items/*"]
  }
  statement {
    sid       = "DeployAndBootstrapFilesRead"
    actions   = ["s3:GetObject"]
    resources = ["${var.bucket_arn}/deploy/*", "${var.bucket_arn}/bootstrap/*"]
  }
  statement {
    sid       = "ListOwnPrefixes" # readiness (ListObjectsV2 items/) + aws s3 sync need ListBucket
    actions   = ["s3:ListBucket"]
    resources = [var.bucket_arn]
    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["", "items/*", "deploy/*", "bootstrap/*"]
    }
  }
  statement {
    sid       = "ShipPodLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents", "logs:DescribeLogStreams"]
    resources = ["arn:aws:logs:${var.region}:${local.account}:log-group:/${var.prefix}/*"]
  }
  statement {
    sid       = "AlertmanagerToSns"
    actions   = ["sns:Publish"]
    resources = [var.sns_topic_arn]
  }
}

# ---------------- DB tier (MySQL + ClickHouse VMs) ----------------
data "aws_iam_policy_document" "db" {
  statement {
    sid       = "ReadDbSecrets"
    actions   = ["ssm:GetParameter", "ssm:GetParameters"]
    resources = ["${local.param_arn}/db/*", "${local.param_arn}/clickhouse/*"]
  }
  statement {
    sid       = "DecryptSecureStringsViaSsmOnly"
    actions   = ["kms:Decrypt"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["ssm.${var.region}.amazonaws.com"]
    }
  }
  statement {
    sid       = "LogicalBackups"
    actions   = ["s3:PutObject", "s3:GetObject"]
    resources = ["${var.bucket_arn}/backups/*"]
  }
  statement {
    sid       = "ListBackups"
    actions   = ["s3:ListBucket"]
    resources = [var.bucket_arn]
    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["backups/*"]
    }
  }
  statement {
    sid       = "ShipDbLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents", "logs:DescribeLogStreams", "logs:DescribeLogGroups"]
    resources = ["arn:aws:logs:${var.region}:${local.account}:log-group:/${var.prefix}/*"]
  }
  statement {
    sid       = "PublishDbMetrics"
    actions   = ["cloudwatch:PutMetricData"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "cloudwatch:namespace"
      values   = ["${var.prefix}/MySQL"]
    }
  }
}

# ---------------- GitHub Actions (OIDC, no long-lived keys) ----------------
data "aws_iam_policy_document" "ci" {
  statement {
    sid       = "EcrLogin"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }
  statement {
    sid = "PushOwnImage"
    actions = [
      "ecr:BatchCheckLayerAvailability", "ecr:InitiateLayerUpload", "ecr:UploadLayerPart",
      "ecr:CompleteLayerUpload", "ecr:PutImage", "ecr:BatchGetImage", "ecr:DescribeImages",
      "ecr:DescribeImageScanFindings",
    ]
    resources = [var.ecr_repo_arn]
  }
  statement {
    sid       = "UploadRenderedManifests"
    actions   = ["s3:PutObject"]
    resources = ["${var.bucket_arn}/deploy/*"]
  }
  statement {
    sid       = "RunDeployOnK3sServerOnly"
    actions   = ["ssm:SendCommand"]
    resources = ["arn:aws:ec2:${var.region}:${local.account}:instance/*"]
    condition {
      test     = "StringEquals"
      variable = "ssm:resourceTag/Role"
      values   = ["k3s-server"]
    }
  }
  statement {
    sid       = "RunShellDocument"
    actions   = ["ssm:SendCommand"]
    resources = ["arn:aws:ssm:${var.region}::document/AWS-RunShellScript"]
  }
  statement {
    sid       = "ReadCommandResult"
    actions   = ["ssm:GetCommandInvocation", "ec2:DescribeInstances", "elasticloadbalancing:DescribeLoadBalancers"]
    resources = ["*"]
  }
}

data "aws_iam_policy_document" "ec2_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "vm" {
  for_each           = local.create ? toset(["node", "db", "nat"]) : toset([])
  name               = "${var.prefix}-role-${each.key}"
  assume_role_policy = data.aws_iam_policy_document.ec2_trust.json
}

resource "aws_iam_role_policy" "vm" {
  for_each = local.create ? {
    node = data.aws_iam_policy_document.node.json
    db   = data.aws_iam_policy_document.db.json
  } : {}
  name   = "${var.prefix}-policy-${each.key}"
  role   = aws_iam_role.vm[each.key].id
  policy = each.value
}

# Session Manager / Run Command instead of SSH (no port 22 anywhere).
# Not the managed AmazonSSMManagedInstanceCore: it also allows ssm:GetParameter(s) on "*", and the
# aws/ssm key decrypts for any principal of the account through SSM — with it every VM could read
# every secret, whatever the path-scoped statements above say (found by a live deny test, 2026-12-15).
# Below: the same agent actions minus GetParameter(s).
data "aws_iam_policy_document" "ssm_agent" {
  statement {
    sid = "SsmAgentCore"
    actions = [
      "ssm:DescribeAssociation", "ssm:GetDeployablePatchSnapshotForInstance", "ssm:GetDocument",
      "ssm:DescribeDocument", "ssm:GetManifest", "ssm:ListAssociations", "ssm:ListInstanceAssociations",
      "ssm:PutInventory", "ssm:PutComplianceItems", "ssm:PutConfigurePackageResult",
      "ssm:UpdateAssociationStatus", "ssm:UpdateInstanceAssociationStatus", "ssm:UpdateInstanceInformation",
    ]
    resources = ["*"]
  }
  statement {
    sid       = "SessionAndRunCommandChannels"
    actions   = ["ssmmessages:CreateControlChannel", "ssmmessages:CreateDataChannel", "ssmmessages:OpenControlChannel", "ssmmessages:OpenDataChannel"]
    resources = ["*"]
  }
  statement {
    sid       = "RunCommandMessages"
    actions   = ["ec2messages:AcknowledgeMessage", "ec2messages:DeleteMessage", "ec2messages:FailMessage", "ec2messages:GetEndpoint", "ec2messages:GetMessages", "ec2messages:SendReply"]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "ssm_agent" {
  for_each = aws_iam_role.vm
  name     = "${var.prefix}-policy-ssm-agent"
  role     = each.value.name
  policy   = data.aws_iam_policy_document.ssm_agent.json
}

resource "aws_iam_instance_profile" "vm" {
  for_each = aws_iam_role.vm
  name     = "${var.prefix}-profile-${each.key}"
  role     = each.value.name
}

# Data Lifecycle Manager needs a role to snapshot the DB data volumes.
data "aws_iam_policy_document" "dlm_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["dlm.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "dlm" {
  count              = local.create ? 1 : 0
  name               = "${var.prefix}-role-dlm"
  assume_role_policy = data.aws_iam_policy_document.dlm_trust.json
}

resource "aws_iam_role_policy_attachment" "dlm" {
  count      = local.create ? 1 : 0
  role       = aws_iam_role.dlm[0].name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSDataLifecycleManagerServiceRole"
}

# GitHub OIDC -> role limited to this repo's main branch.
resource "aws_iam_openid_connect_provider" "github" {
  count          = local.create && var.create_github_oidc_provider ? 1 : 0
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

data "aws_iam_openid_connect_provider" "github" {
  count = local.create && !var.create_github_oidc_provider && var.github_repo != "" ? 1 : 0
  url   = "https://token.actions.githubusercontent.com"
}

locals {
  # ci_enabled is known at plan time; the provider ARN is not (count must not depend on it)
  ci_enabled = local.create && var.github_repo != ""
  oidc_arn = local.ci_enabled ? (
    var.create_github_oidc_provider ? aws_iam_openid_connect_provider.github[0].arn : data.aws_iam_openid_connect_provider.github[0].arn
  ) : ""
}

data "aws_iam_policy_document" "ci_trust" {
  count = local.ci_enabled ? 1 : 0
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [local.oidc_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringLike"
      variable = "token.actions.githubusercontent.com:sub"
      values = concat(
        ["repo:${var.github_repo}:ref:refs/heads/main", "repo:${var.github_repo}:environment:production"],
        var.github_repo_ids == "" ? [] : ["repo:${var.github_repo_ids}:ref:refs/heads/main", "repo:${var.github_repo_ids}:environment:production"]
      )
    }
  }
}

resource "aws_iam_role" "ci" {
  count                = local.ci_enabled ? 1 : 0
  name                 = "${var.prefix}-role-github-ci"
  assume_role_policy   = data.aws_iam_policy_document.ci_trust[0].json
  max_session_duration = 3600
}

resource "aws_iam_role_policy" "ci" {
  count  = local.ci_enabled ? 1 : 0
  name   = "${var.prefix}-policy-ci"
  role   = aws_iam_role.ci[0].id
  policy = data.aws_iam_policy_document.ci.json
}
