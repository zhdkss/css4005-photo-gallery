# Security-group chaining (by SG reference, never by "whole VPC" CIDR):
#   internet --80/443--> ALB --30080--> k8s nodes --3306/8123--> DB tier
# No SG anywhere allows 22, and only the ALB accepts 0.0.0.0/0.

resource "aws_security_group" "alb" {
  name        = "${var.prefix}-sg-alb"
  description = "Public ALB: HTTP/HTTPS from the internet only"
  vpc_id      = var.vpc_id
  tags        = { Name = "${var.prefix}-sg-alb" }
}

resource "aws_security_group" "node" {
  name        = "${var.prefix}-sg-k8s-node"
  description = "k3s server + agents"
  vpc_id      = var.vpc_id
  tags        = { Name = "${var.prefix}-sg-k8s-node" }
}

resource "aws_security_group" "db" {
  name        = "${var.prefix}-sg-mysql"
  description = "MySQL primary/replica"
  vpc_id      = var.vpc_id
  tags        = { Name = "${var.prefix}-sg-mysql" }
}

resource "aws_security_group" "clickhouse" {
  name        = "${var.prefix}-sg-clickhouse"
  description = "ClickHouse analytics node"
  vpc_id      = var.vpc_id
  tags        = { Name = "${var.prefix}-sg-clickhouse" }
}

locals {
  # id => rule. Every rule has a description that the report's rule table reuses.
  ingress = {
    alb_https = { sg = aws_security_group.alb.id, port = 443, proto = "tcp", cidr = "0.0.0.0/0", desc = "HTTPS from the internet" }
    alb_http  = { sg = aws_security_group.alb.id, port = 80, proto = "tcp", cidr = "0.0.0.0/0", desc = "HTTP from the internet (redirected to 443)" }

    node_from_alb   = { sg = aws_security_group.node.id, port = 30080, proto = "tcp", src = aws_security_group.alb.id, desc = "ALB -> Traefik NodePort" }
    node_api        = { sg = aws_security_group.node.id, port = 6443, proto = "tcp", src = aws_security_group.node.id, desc = "k3s API (agents -> server)" }
    node_kubelet    = { sg = aws_security_group.node.id, port = 10250, proto = "tcp", src = aws_security_group.node.id, desc = "kubelet / metrics-server" }
    node_flannel    = { sg = aws_security_group.node.id, port = 8472, proto = "udp", src = aws_security_group.node.id, desc = "flannel VXLAN pod network" }
    node_nodeexp    = { sg = aws_security_group.node.id, port = 9100, proto = "tcp", src = aws_security_group.node.id, desc = "node-exporter scraped by Prometheus" }
    node_nodeport_i = { sg = aws_security_group.node.id, port = 30080, proto = "tcp", src = aws_security_group.node.id, desc = "NodePort between nodes (kube-proxy)" }

    db_from_app  = { sg = aws_security_group.db.id, port = 3306, proto = "tcp", src = aws_security_group.node.id, desc = "MySQL from app pods (SNAT to node IP)" }
    db_repl      = { sg = aws_security_group.db.id, port = 3306, proto = "tcp", src = aws_security_group.db.id, desc = "replication replica -> primary" }
    db_nodeexp   = { sg = aws_security_group.db.id, port = 9100, proto = "tcp", src = aws_security_group.node.id, desc = "node-exporter for Prometheus" }
    db_mysqldexp = { sg = aws_security_group.db.id, port = 9104, proto = "tcp", src = aws_security_group.node.id, desc = "mysqld-exporter for Prometheus" }

    ch_from_app = { sg = aws_security_group.clickhouse.id, port = 8123, proto = "tcp", src = aws_security_group.node.id, desc = "ClickHouse HTTP from app pods" }
    ch_nodeexp  = { sg = aws_security_group.clickhouse.id, port = 9100, proto = "tcp", src = aws_security_group.node.id, desc = "node-exporter for Prometheus" }
  }
}

resource "aws_vpc_security_group_ingress_rule" "this" {
  for_each                     = local.ingress
  security_group_id            = each.value.sg
  description                  = each.value.desc
  ip_protocol                  = each.value.proto
  from_port                    = each.value.port
  to_port                      = each.value.port
  cidr_ipv4                    = try(each.value.cidr, null)
  referenced_security_group_id = try(each.value.src, null)
  tags                         = { Name = "${var.prefix}-${replace(each.key, "_", "-")}" }
}

# Egress: the ALB may only talk to the nodes; VMs go out (through the NAT
# instance / S3 endpoint) for packages, SSM, ECR, CloudWatch.
resource "aws_vpc_security_group_egress_rule" "alb_to_nodes" {
  security_group_id            = aws_security_group.alb.id
  description                  = "ALB -> Traefik NodePort"
  ip_protocol                  = "tcp"
  from_port                    = 30080
  to_port                      = 30080
  referenced_security_group_id = aws_security_group.node.id
}

resource "aws_vpc_security_group_egress_rule" "vm_out" {
  for_each = {
    node       = aws_security_group.node.id
    db         = aws_security_group.db.id
    clickhouse = aws_security_group.clickhouse.id
  }
  security_group_id = each.value
  description       = "outbound via NAT instance / VPC endpoints"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}
