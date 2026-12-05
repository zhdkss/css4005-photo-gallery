# Network: one VPC from the variant CIDR, 3 tiers x 2 AZs, a single NAT
# instance for private egress (ADR-0002) and a stateless NACL on the DB tier.
#
#   tier    | AZ a            | AZ b
#   public  | 10.80.0.0/24    | 10.80.1.0/24     ALB, NAT instance
#   app     | 10.80.10.0/24   | 10.80.11.0/24    k3s server + agent ASG
#   db      | 10.80.20.0/24   | 10.80.21.0/24    MySQL primary/replica, ClickHouse

locals {
  tiers = {
    public = { offset = 0, public = true }
    app    = { offset = 10, public = false }
    db     = { offset = 20, public = false }
  }
  subnets = merge([
    for tier, t in local.tiers : {
      for i, az in var.azs : "${tier}-${i}" => {
        tier   = tier
        az     = az
        index  = i
        cidr   = cidrsubnet(var.vpc_cidr, 8, t.offset + i)
        public = t.public
      }
    }
  ]...)
}

resource "aws_vpc" "this" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = { Name = "${var.prefix}-vpc" }
}

# Lock down the default SG: nothing in, nothing out (CIS 5.4).
resource "aws_default_security_group" "default" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${var.prefix}-default-locked" }
}

resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${var.prefix}-igw" }
}

resource "aws_subnet" "this" {
  for_each                = local.subnets
  vpc_id                  = aws_vpc.this.id
  cidr_block              = each.value.cidr
  availability_zone       = each.value.az
  map_public_ip_on_launch = false # nothing gets a public IP by accident; the NAT asks explicitly
  tags = {
    Name = "${var.prefix}-${each.value.tier}-${substr(each.value.az, -1, 1)}"
    Tier = each.value.tier
  }
}

# ---------- routing ----------
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.this.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.this.id
  }
  tags = { Name = "${var.prefix}-rt-public" }
}

resource "aws_route_table" "private" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${var.prefix}-rt-private" }
}

resource "aws_route" "private_default" {
  route_table_id         = aws_route_table.private.id
  destination_cidr_block = "0.0.0.0/0"
  network_interface_id   = aws_instance.nat.primary_network_interface_id
}

resource "aws_route_table_association" "this" {
  for_each       = local.subnets
  subnet_id      = aws_subnet.this[each.key].id
  route_table_id = each.value.public ? aws_route_table.public.id : aws_route_table.private.id
}

# Free gateway endpoint: S3 traffic (backups, attachments, bootstrap files)
# never goes through the NAT instance.
resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.this.id
  service_name      = "com.amazonaws.${var.region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = [aws_route_table.private.id, aws_route_table.public.id]
  tags              = { Name = "${var.prefix}-vpce-s3" }
}

# ---------- NAT instance (ADR-0002: one NAT instance instead of NAT Gateways) ----------
data "aws_ssm_parameter" "al2023_arm" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-arm64"
}

resource "aws_security_group" "nat" {
  name        = "${var.prefix}-sg-nat"
  description = "NAT instance: accepts traffic only from the private tiers"
  vpc_id      = aws_vpc.this.id

  ingress {
    description = "egress traffic from app + db subnets to be masqueraded"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = [for k, s in local.subnets : s.cidr if !s.public]
  }
  egress {
    description = "NAT forwards to the internet (package mirrors, SSM, ECR, get.k3s.io)"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
  tags = { Name = "${var.prefix}-sg-nat" }
}

resource "aws_launch_template" "nat" {
  name          = "${var.prefix}-lt-nat"
  image_id      = data.aws_ssm_parameter.al2023_arm.value
  instance_type = var.nat_instance_type
  user_data     = base64encode(file("${path.module}/../../../scripts/userdata/nat.sh"))

  iam_instance_profile { name = var.nat_instance_profile }

  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  block_device_mappings {
    device_name = "/dev/xvda"
    ebs {
      volume_size = 8
      volume_type = "gp3"
      encrypted   = true
    }
  }

  tag_specifications {
    resource_type = "instance"
    tags          = { Name = "${var.prefix}-nat", Role = "nat", Project = var.prefix }
  }
  tag_specifications {
    resource_type = "volume"
    tags          = { Name = "${var.prefix}-nat-root", Project = var.prefix }
  }
}

resource "aws_instance" "nat" {
  subnet_id                   = aws_subnet.this["public-0"].id
  vpc_security_group_ids      = [aws_security_group.nat.id]
  associate_public_ip_address = true
  source_dest_check           = false # required to forward packets for other hosts
  # same tags as the launch template sets: scripts find VMs by Role
  tags = { Name = "${var.prefix}-nat", Role = "nat" }
  launch_template {
    id      = aws_launch_template.nat.id
    version = aws_launch_template.nat.latest_version
  }
  lifecycle { ignore_changes = [launch_template, user_data] } # user data comes from the launch template
}

# ---------- second layer: stateless NACL on the DB subnets ----------
resource "aws_network_acl" "db" {
  vpc_id     = aws_vpc.this.id
  subnet_ids = [for k, s in local.subnets : aws_subnet.this[k].id if s.tier == "db"]
  tags       = { Name = "${var.prefix}-nacl-db" }

  # --- inbound ---
  dynamic "ingress" {
    for_each = { for i, c in local.app_cidrs : i => c }
    content {
      rule_no    = 100 + ingress.key
      action     = "allow"
      protocol   = "tcp"
      cidr_block = ingress.value
      from_port  = 3306
      to_port    = 3306
    }
  }
  dynamic "ingress" { # ClickHouse HTTP from the app tier
    for_each = { for i, c in local.app_cidrs : i => c }
    content {
      rule_no    = 110 + ingress.key
      action     = "allow"
      protocol   = "tcp"
      cidr_block = ingress.value
      from_port  = 8123
      to_port    = 8123
    }
  }
  dynamic "ingress" { # Prometheus scraping node/mysqld exporters
    for_each = { for i, c in local.app_cidrs : i => c }
    content {
      rule_no    = 120 + ingress.key
      action     = "allow"
      protocol   = "tcp"
      cidr_block = ingress.value
      from_port  = 9100
      to_port    = 9104
    }
  }
  dynamic "ingress" { # replication between the two DB subnets
    for_each = { for i, c in local.db_cidrs : i => c }
    content {
      rule_no    = 130 + ingress.key
      action     = "allow"
      protocol   = "tcp"
      cidr_block = ingress.value
      from_port  = 3306
      to_port    = 3306
    }
  }
  ingress { # return traffic for connections the DB hosts opened (apt, SSM, S3, CloudWatch)
    rule_no    = 200
    action     = "allow"
    protocol   = "tcp"
    cidr_block = "0.0.0.0/0"
    from_port  = 32768
    to_port    = 65535
  }
  ingress { # DNS replies from the VPC resolver
    rule_no    = 210
    action     = "allow"
    protocol   = "udp"
    cidr_block = var.vpc_cidr
    from_port  = 32768
    to_port    = 65535
  }
  # everything else inbound hits the implicit DENY (rule *)

  # --- outbound ---
  dynamic "egress" { # replies to the app tier + replication
    for_each = { for i, c in concat(local.app_cidrs, local.db_cidrs) : i => c }
    content {
      rule_no    = 100 + egress.key
      action     = "allow"
      protocol   = "tcp"
      cidr_block = egress.value
      from_port  = 1024
      to_port    = 65535
    }
  }
  dynamic "egress" { # replica -> primary 3306
    for_each = { for i, c in local.db_cidrs : i => c }
    content {
      rule_no    = 120 + egress.key
      action     = "allow"
      protocol   = "tcp"
      cidr_block = egress.value
      from_port  = 3306
      to_port    = 3306
    }
  }
  egress { # HTTPS out via NAT / S3 endpoint
    rule_no    = 200
    action     = "allow"
    protocol   = "tcp"
    cidr_block = "0.0.0.0/0"
    from_port  = 443
    to_port    = 443
  }
  egress { # apt mirrors over HTTP
    rule_no    = 210
    action     = "allow"
    protocol   = "tcp"
    cidr_block = "0.0.0.0/0"
    from_port  = 80
    to_port    = 80
  }
  egress { # DNS to the VPC resolver
    rule_no    = 220
    action     = "allow"
    protocol   = "udp"
    cidr_block = var.vpc_cidr
    from_port  = 53
    to_port    = 53
  }
}

locals {
  app_cidrs = [for k, s in local.subnets : s.cidr if s.tier == "app"]
  db_cidrs  = [for k, s in local.subnets : s.cidr if s.tier == "db"]
}
