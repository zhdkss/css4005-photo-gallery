# CloudWatch side of monitoring: SNS alerts, log groups, alarms with the variant
# thresholds, a dashboard, a saved Logs Insights query and the budget alert.
# The in-cluster side (Prometheus/Grafana/Alertmanager, Fluent Bit) is in
# k8s/platform/ and is installed by the k3s server at boot.

# The topic is encrypted with a customer-managed key. It used to be the AWS-managed
# alias/aws/sns key, but that key's policy cannot be changed and does not let the
# CloudWatch and Budgets service principals use it: every alarm action was
# "Failed to execute action" and no notification was ever delivered (found
# 2026-12-17 in the alarm action history, REPORT section 10). A CMK costs $1/month.
data "aws_caller_identity" "this" {}

data "aws_iam_policy_document" "sns_key" {
  statement {
    sid       = "AccountAdmin"
    actions   = ["kms:*"]
    resources = ["*"]
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.this.account_id}:root"]
    }
  }
  statement {
    sid       = "AlarmAndBudgetPublishers"
    actions   = ["kms:Decrypt", "kms:GenerateDataKey*"]
    resources = ["*"]
    principals {
      type        = "Service"
      identifiers = ["cloudwatch.amazonaws.com", "budgets.amazonaws.com"]
    }
  }
}

resource "aws_kms_key" "sns" {
  description             = "${var.prefix} SNS alerts topic"
  enable_key_rotation     = true
  deletion_window_in_days = 7
  policy                  = data.aws_iam_policy_document.sns_key.json
}

resource "aws_kms_alias" "sns" {
  name          = "alias/${var.prefix}-sns"
  target_key_id = aws_kms_key.sns.key_id
}

resource "aws_sns_topic" "alerts" {
  name              = "${var.prefix}-alerts"
  kms_master_key_id = aws_kms_key.sns.arn
}

resource "aws_sns_topic_subscription" "email" {
  count     = var.alert_email == "" ? 0 : 1
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

# ---------- centralized logs ----------
resource "aws_cloudwatch_log_group" "this" {
  for_each          = toset(["k8s/app", "db/mysql", "db/clickhouse"])
  name              = "/${var.prefix}/${each.key}"
  retention_in_days = var.log_retention_days
}

resource "aws_cloudwatch_query_definition" "follow_request" {
  name            = "${var.prefix}/follow-one-request_id"
  log_group_names = [aws_cloudwatch_log_group.this["k8s/app"].name]
  # Replace REQUEST_ID with the ALB trace id (X-Amzn-Trace-Id "Root=1-...") or an x-request-id.
  query_string = <<-EOT
    fields @timestamp, request_id, method, path, status, duration_ms, kubernetes.pod_name, kubernetes.host
    | filter request_id like /REQUEST_ID/
    | sort @timestamp asc
  EOT
}

resource "aws_cloudwatch_query_definition" "errors" {
  name            = "${var.prefix}/5xx-by-route"
  log_group_names = [aws_cloudwatch_log_group.this["k8s/app"].name]
  query_string    = <<-EOT
    fields @timestamp, request_id, path, status
    | filter status >= 500
    | stats count() as errors by path, bin(1m)
  EOT
}

# ---------- alarms (>= 4; variant thresholds: CPU > 80 %, 5xx > 5/min) ----------
locals {
  alb     = { LoadBalancer = var.alb_arn_suffix }
  alb_tg  = { LoadBalancer = var.alb_arn_suffix, TargetGroup = var.tg_arn_suffix }
  actions = [aws_sns_topic.alerts.arn]
}

resource "aws_cloudwatch_metric_alarm" "cpu" {
  alarm_name          = "${var.prefix}-k8s-nodes-cpu-above-${var.alert_cpu_pct}"
  alarm_description   = "Agent ASG average CPU > ${var.alert_cpu_pct}% for 3 min (variant alert_cpu_pct)"
  namespace           = "AWS/EC2"
  metric_name         = "CPUUtilization"
  dimensions          = { AutoScalingGroupName = var.asg_name }
  statistic           = "Average"
  period              = 60
  evaluation_periods  = 3
  threshold           = var.alert_cpu_pct
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

resource "aws_cloudwatch_metric_alarm" "http_5xx" {
  alarm_name          = "${var.prefix}-5xx-above-${var.alert_5xx_per_min}-per-min"
  alarm_description   = "ALB + target 5xx > ${var.alert_5xx_per_min} in one minute (variant alert_5xx_per_min)"
  evaluation_periods  = 1
  threshold           = var.alert_5xx_per_min
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions

  metric_query {
    id          = "total"
    expression  = "FILL(elb, 0) + FILL(target, 0)"
    label       = "5xx per minute"
    return_data = true
  }
  metric_query {
    id = "elb"
    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "HTTPCode_ELB_5XX_Count"
      dimensions  = local.alb
      period      = 60
      stat        = "Sum"
    }
  }
  metric_query {
    id = "target"
    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "HTTPCode_Target_5XX_Count"
      dimensions  = local.alb
      period      = 60
      stat        = "Sum"
    }
  }
}

resource "aws_cloudwatch_metric_alarm" "unhealthy" {
  alarm_name          = "${var.prefix}-unhealthy-targets"
  alarm_description   = "At least one k3s agent fails the /readyz health check for 2 min"
  namespace           = "AWS/ApplicationELB"
  metric_name         = "UnHealthyHostCount"
  dimensions          = local.alb_tg
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 2
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

resource "aws_cloudwatch_metric_alarm" "p95" {
  alarm_name          = "${var.prefix}-p95-latency-above-1s"
  alarm_description   = "Target p95 response time > 1 s for 3 min"
  namespace           = "AWS/ApplicationELB"
  metric_name         = "TargetResponseTime"
  dimensions          = local.alb
  extended_statistic  = "p95"
  period              = 60
  evaluation_periods  = 3
  threshold           = 1
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

resource "aws_cloudwatch_metric_alarm" "replica_lag" {
  alarm_name          = "${var.prefix}-mysql-replica-lag"
  alarm_description   = "Replica > 300 s behind (or replication stopped = 99999). RPO is 1 h."
  namespace           = "${var.prefix}/MySQL"
  metric_name         = "ReplicaLagSeconds"
  dimensions          = { Host = "replica" }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 3
  threshold           = 300
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

resource "aws_cloudwatch_metric_alarm" "disk" {
  for_each            = toset(["primary", "replica"])
  alarm_name          = "${var.prefix}-mysql-${each.key}-data-disk-above-80"
  alarm_description   = "MySQL data volume on ${each.key} > 80 % used"
  namespace           = "${var.prefix}/MySQL"
  metric_name         = "DataDiskUsedPercent"
  dimensions          = { Host = each.key }
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 80
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

# ---------- dashboard ----------
resource "aws_cloudwatch_dashboard" "main" {
  dashboard_name = "${var.prefix}-platform"
  dashboard_body = jsonencode({
    widgets = [
      {
        type = "metric", x = 0, y = 0, width = 12, height = 6
        properties = {
          title = "ALB requests / 5xx", region = var.region, stat = "Sum", period = 60
          metrics = [
            ["AWS/ApplicationELB", "RequestCount", "LoadBalancer", var.alb_arn_suffix],
            [".", "HTTPCode_Target_5XX_Count", ".", "."],
            [".", "HTTPCode_ELB_5XX_Count", ".", "."],
          ]
        }
      },
      {
        type = "metric", x = 12, y = 0, width = 12, height = 6
        properties = {
          title = "ALB latency p50 / p95", region = var.region, period = 60
          metrics = [
            ["AWS/ApplicationELB", "TargetResponseTime", "LoadBalancer", var.alb_arn_suffix, { stat = "p50" }],
            ["...", { stat = "p95" }],
          ]
        }
      },
      {
        type = "metric", x = 0, y = 6, width = 12, height = 6
        properties = {
          title = "k3s agents: CPU % (alarm ${var.alert_cpu_pct}) and node count", region = var.region, period = 60
          metrics = [
            ["AWS/EC2", "CPUUtilization", "AutoScalingGroupName", var.asg_name, { stat = "Average" }],
            ["AWS/AutoScaling", "GroupInServiceInstances", "AutoScalingGroupName", var.asg_name, { stat = "Average", yAxis = "right" }],
          ]
          annotations = { horizontal = [{ value = var.alert_cpu_pct, label = "alarm" }] }
        }
      },
      {
        type = "metric", x = 12, y = 6, width = 12, height = 6
        properties = {
          title = "Healthy / unhealthy targets", region = var.region, stat = "Maximum", period = 60
          metrics = [
            ["AWS/ApplicationELB", "HealthyHostCount", "TargetGroup", var.tg_arn_suffix, "LoadBalancer", var.alb_arn_suffix],
            [".", "UnHealthyHostCount", ".", ".", ".", "."],
          ]
        }
      },
      {
        type = "metric", x = 0, y = 12, width = 12, height = 6
        properties = {
          title   = "MySQL replica lag (s)", region = var.region, stat = "Maximum", period = 60
          metrics = [["${var.prefix}/MySQL", "ReplicaLagSeconds", "Host", "replica"]]
        }
      },
      {
        type = "metric", x = 12, y = 12, width = 12, height = 6
        properties = {
          title = "MySQL data disk used %", region = var.region, stat = "Maximum", period = 300
          metrics = [
            ["${var.prefix}/MySQL", "DataDiskUsedPercent", "Host", "primary"],
            ["...", "replica"],
          ]
        }
      },
      {
        type = "log", x = 0, y = 18, width = 24, height = 6
        properties = {
          title   = "App requests per status (pod JSON logs)", region = var.region
          query   = "SOURCE '/${var.prefix}/k8s/app' | filter ispresent(status) | stats count() by status, bin(1m)"
          view    = "timeSeries"
          stacked = false
        }
      },
    ]
  })
}

# ---------- budget alert at the variant cap ----------
resource "aws_budgets_budget" "monthly" {
  count        = var.enable_budget ? 1 : 0
  name         = "${var.prefix}-monthly-${var.monthly_budget_usd}usd"
  budget_type  = "COST"
  limit_amount = tostring(var.monthly_budget_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  dynamic "notification" {
    for_each = [50, 80, 100]
    content {
      comparison_operator        = "GREATER_THAN"
      threshold                  = notification.value
      threshold_type             = "PERCENTAGE"
      notification_type          = "ACTUAL"
      subscriber_email_addresses = var.alert_email == "" ? [] : [var.alert_email]
      subscriber_sns_topic_arns  = [aws_sns_topic.alerts.arn]
    }
  }
  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "FORECASTED"
    subscriber_email_addresses = var.alert_email == "" ? [] : [var.alert_email]
    subscriber_sns_topic_arns  = [aws_sns_topic.alerts.arn]
  }
}

# AWS Budgets and CloudWatch must be allowed to publish to the (KMS-encrypted) topic;
# they also need the key policy above.
data "aws_iam_policy_document" "sns" {
  statement {
    sid       = "AllowBudgetsAndCloudWatch"
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.alerts.arn]
    principals {
      type        = "Service"
      identifiers = ["budgets.amazonaws.com", "cloudwatch.amazonaws.com"]
    }
  }
}

resource "aws_sns_topic_policy" "alerts" {
  arn    = aws_sns_topic.alerts.arn
  policy = data.aws_iam_policy_document.sns.json
}
