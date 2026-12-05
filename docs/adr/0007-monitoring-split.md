# ADR-0007: CloudWatch for infrastructure alarms, Prometheus/Grafana in-cluster for app metrics

- Status: accepted
- Variant fields: `alert_cpu_pct = 80`, `alert_5xx_per_min = 5`

## Context
We need LB, app RED, node, pod/HPA and DB dashboards, ≥ 4 alerts with notifications, and
central logs, inside the CloudWatch free tier (10 alarms, 3 dashboards, 5 GB logs).

## Decision
- **CloudWatch** (Terraform, `modules/monitoring`): 7 alarms -> SNS `ci-dias-abris-5261-alerts`
  (e-mail): agent CPU > 80 %, ALB+target 5xx > 5/min, unhealthy targets, p95 > 1 s, replica lag > 300 s,
  data disk > 80 % (primary, replica). Dashboard `ci-dias-abris-5261-platform`. Budget alert at $25.
- **kube-prometheus-stack** (k3s HelmChart): scrapes app `/metrics`, kube-state-metrics,
  node-exporter (nodes + DB VMs), mysqld-exporter; Grafana dashboard as code; Alertmanager
  -> the same SNS topic (sigv4 with the node role).
- **Logs**: Fluent Bit DaemonSet -> `/ci-dias-abris-5261/k8s/app`; CloudWatch agent on DB VMs ->
  `/ci-dias-abris-5261/db/mysql`; retention 7 days; ALB access logs -> S3. The app uses the ALB's
  `X-Amzn-Trace-Id` as `request_id`, so one id joins the LB log and the pod logs.

## Alternatives considered
- Everything in CloudWatch (Container Insights + Prometheus scraping): per-metric cost, more agent config.
- Everything in Prometheus: alarms die with the cluster; no LB metrics without an exporter.

## Consequences
- Two places to look; mitigated by both alerting to one SNS topic.
- Prometheus has 2 days of retention on the server node only (cost); CloudWatch keeps 15 months of metrics.
