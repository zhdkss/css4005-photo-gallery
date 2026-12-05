# App tier: k3s server (1 VM from a launch template) + k3s agents (ASG from a
# launch template, min 2 across 2 AZs) behind an internet-facing ALB.
# ADR-0001: variant "managed-k8s-if-credits" -> k3s-on-autoscaled-vms (EKS alone
# would cost ~$73/month, over the $25 budget cap).

data "aws_ssm_parameter" "ubuntu" {
  name = "/aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id"
}

locals {
  common_tpl = {
    prefix    = var.prefix
    region    = var.region
    server_ip = var.server_ip
    channel   = var.k3s_channel
    bucket    = var.bucket
  }

  platform_vars = {
    prefix         = var.prefix
    region         = var.region
    sns_topic_arn  = var.sns_topic_arn
    app_log_group  = var.app_log_group
    mysql_primary  = var.mysql_primary_ip
    mysql_replica  = var.mysql_replica_ip
    clickhouse_ip  = var.clickhouse_ip
    vpc_cidr       = var.vpc_cidr
    hpa_cpu_target = var.hpa_cpu_target
    alert_cpu_pct  = var.alert_cpu_pct
  }
  platform_dir   = "${path.module}/../../../k8s/platform"
  platform_files = fileset(local.platform_dir, "*.yaml.tftpl")
}

# ---------- bootstrap files the server pulls at boot (auto-deployed by k3s) ----------
resource "aws_s3_object" "platform" {
  for_each     = local.platform_files
  bucket       = var.bucket
  key          = "bootstrap/platform/${trimsuffix(each.value, ".tftpl")}"
  content      = templatefile("${local.platform_dir}/${each.value}", local.platform_vars)
  content_type = "application/yaml"
}

resource "aws_s3_object" "db_endpoints" {
  bucket       = var.bucket
  key          = "bootstrap/db-endpoints.yaml"
  content      = templatefile("${path.module}/../../../k8s/db-endpoints/endpoints.yaml.tftpl", local.platform_vars)
  content_type = "application/yaml"
}

# ---------- launch templates ----------
resource "aws_launch_template" "server" {
  name          = "${var.prefix}-lt-k3s-server"
  image_id      = data.aws_ssm_parameter.ubuntu.value
  instance_type = var.server_instance_type
  user_data     = base64encode(templatefile("${path.module}/../../../scripts/userdata/k3s-server.sh.tftpl", local.common_tpl))

  iam_instance_profile { name = var.instance_profile }

  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 2 # pods (Fluent Bit, app) reach IMDS through one extra hop
  }
  monitoring { enabled = true }

  block_device_mappings {
    device_name = "/dev/sda1"
    ebs {
      volume_size           = 20
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }

  tag_specifications {
    resource_type = "instance"
    tags          = { Name = "${var.prefix}-k3s-server", Role = "k3s-server", Project = var.prefix }
  }
  tag_specifications {
    resource_type = "volume"
    tags          = { Name = "${var.prefix}-k3s-server-root", Project = var.prefix }
  }
}

resource "aws_launch_template" "agent" {
  name          = "${var.prefix}-lt-k3s-agent"
  image_id      = data.aws_ssm_parameter.ubuntu.value
  instance_type = var.agent_instance_type
  user_data     = base64encode(templatefile("${path.module}/../../../scripts/userdata/k3s-agent.sh.tftpl", local.common_tpl))

  iam_instance_profile { name = var.instance_profile }
  vpc_security_group_ids = [var.sg_node]

  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }
  monitoring { enabled = true } # 1-minute CPU for the scaling policy and the 80% alarm

  block_device_mappings {
    device_name = "/dev/sda1"
    ebs {
      volume_size           = 20
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }

  tag_specifications {
    resource_type = "instance"
    tags          = { Name = "${var.prefix}-k3s-agent", Role = "k3s-agent", Project = var.prefix }
  }
  tag_specifications {
    resource_type = "volume"
    tags          = { Name = "${var.prefix}-k3s-agent-root", Project = var.prefix }
  }
}

# ---------- k3s server ----------
resource "aws_instance" "server" {
  subnet_id              = var.app_subnet_ids[0]
  private_ip             = var.server_ip
  vpc_security_group_ids = [var.sg_node] # on the instance, not the launch template: RunInstances rejects LT SGs + a fixed private IP
  launch_template {
    id      = aws_launch_template.server.id
    version = aws_launch_template.server.latest_version
  }
  # same tags as the launch template sets: scripts find VMs by Role
  tags = { Name = "${var.prefix}-k3s-server", Role = "k3s-server" }
  lifecycle { ignore_changes = [launch_template, user_data] } # user data comes from the launch template
  depends_on = [aws_s3_object.platform, aws_s3_object.db_endpoints]
}

# ---------- k3s agents: ASG over both AZs ----------
resource "aws_autoscaling_group" "agents" {
  name                      = "${var.prefix}-asg-k3s-agents"
  vpc_zone_identifier       = var.app_subnet_ids
  min_size                  = var.agent_min
  max_size                  = var.agent_max
  desired_capacity          = var.agent_min
  health_check_type         = "EC2" # not ELB: a DB outage (readyz=503) must not make the ASG kill every node
  health_check_grace_period = 300
  default_instance_warmup   = 180
  target_group_arns         = [aws_lb_target_group.traefik.arn]
  enabled_metrics           = ["GroupInServiceInstances", "GroupDesiredCapacity", "GroupTotalInstances"]
  # Zone drill finding: when a zone came back, AZRebalance terminated the healthy
  # node in the other zone (it held the last ready pod) -> ~15 min outage.
  # Kubernetes spreads pods itself; the ASG only has to keep the node count.
  suspended_processes = ["AZRebalance"]

  launch_template {
    id      = aws_launch_template.agent.id
    version = aws_launch_template.agent.latest_version
  }

  instance_refresh {
    strategy = "Rolling"
    preferences { min_healthy_percentage = 50 }
  }

  tag {
    key                 = "Project"
    value               = var.prefix
    propagate_at_launch = true
  }

  depends_on = [aws_instance.server]
  lifecycle { ignore_changes = [desired_capacity] }
}

# traffic_pattern = spiky -> target tracking (reacts to bursts in both directions)
resource "aws_autoscaling_policy" "agents_cpu" {
  name                   = "${var.prefix}-tt-cpu-${var.node_cpu_target}"
  autoscaling_group_name = aws_autoscaling_group.agents.name
  policy_type            = "TargetTrackingScaling"
  target_tracking_configuration {
    predefined_metric_specification { predefined_metric_type = "ASGAverageCPUUtilization" }
    target_value = var.node_cpu_target
  }
}

# ---------- ALB in both public subnets ----------
resource "aws_lb" "this" {
  name                       = "${var.prefix}-alb"
  load_balancer_type         = "application"
  internal                   = false
  security_groups            = [var.sg_alb]
  subnets                    = var.public_subnet_ids
  drop_invalid_header_fields = true
  idle_timeout               = 60

  access_logs {
    bucket  = var.logs_bucket
    prefix  = "alb"
    enabled = true
  }
}

resource "aws_lb_target_group" "traefik" {
  name                 = "${var.prefix}-tg-traefik"
  port                 = 30080
  protocol             = "HTTP"
  vpc_id               = var.vpc_id
  deregistration_delay = 30

  health_check {
    path                = "/readyz" # through Traefik ingress -> app readiness (DB + S3)
    port                = "traffic-port"
    matcher             = "200"
    interval            = 10
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }
}

# Self-signed certificate (ADR-0004): no domain in this project.
resource "tls_private_key" "alb" {
  algorithm = "RSA"
  rsa_bits  = 2048
}

resource "tls_self_signed_cert" "alb" {
  private_key_pem       = tls_private_key.alb.private_key_pem
  validity_period_hours = 24 * 90
  allowed_uses          = ["key_encipherment", "digital_signature", "server_auth"]
  dns_names             = [aws_lb.this.dns_name]
  subject {
    common_name  = aws_lb.this.dns_name
    organization = var.prefix
  }
}

resource "aws_acm_certificate" "alb" {
  private_key      = tls_private_key.alb.private_key_pem
  certificate_body = tls_self_signed_cert.alb.cert_pem
  lifecycle { create_before_destroy = true }
}

resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.this.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = aws_acm_certificate.alb.arn
  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.traefik.arn
  }
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.this.arn
  port              = 80
  protocol          = "HTTP"
  default_action {
    type = "redirect"
    redirect {
      port        = "443"
      protocol    = "HTTPS"
      status_code = "HTTP_301"
    }
  }
}
