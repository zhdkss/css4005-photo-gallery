output "sns_topic_arn" { value = aws_sns_topic.alerts.arn }
output "app_log_group" { value = aws_cloudwatch_log_group.this["k8s/app"].name }
output "db_log_group" { value = aws_cloudwatch_log_group.this["db/mysql"].name }
output "dashboard_name" { value = aws_cloudwatch_dashboard.main.dashboard_name }
output "alarm_names" {
  value = concat(
    [for a in [aws_cloudwatch_metric_alarm.cpu, aws_cloudwatch_metric_alarm.http_5xx, aws_cloudwatch_metric_alarm.unhealthy, aws_cloudwatch_metric_alarm.p95, aws_cloudwatch_metric_alarm.replica_lag] : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.disk : a.alarm_name],
  )
}
