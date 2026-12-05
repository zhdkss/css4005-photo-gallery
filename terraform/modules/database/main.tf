# Self-hosted MySQL 8.0 (primary in AZ a, async GTID replica in AZ b) and a
# ClickHouse node, all in the db subnets. Data lives on separate encrypted EBS
# volumes that survive instance replacement; DLM snapshots them every hour
# (RPO 1 h) and keeps them for backup_retention_days.

data "aws_ssm_parameter" "ubuntu" {
  name = "/aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id"
}

locals {
  mysql = {
    primary = { az = 0, ip = var.primary_ip, server_id = 1 }
    replica = { az = 1, ip = var.replica_ip, server_id = 2 }
  }
}

resource "aws_ebs_volume" "mysql_data" {
  for_each          = local.mysql
  availability_zone = var.azs[each.value.az]
  size              = var.data_volume_gb
  type              = "gp3"
  encrypted         = true
  tags = {
    Name     = "${var.prefix}-mysql-${each.key}-data"
    Snapshot = "${var.prefix}-mysql-data" # DLM target tag
  }
}

resource "aws_launch_template" "mysql" {
  for_each      = local.mysql
  name          = "${var.prefix}-lt-mysql-${each.key}"
  image_id      = data.aws_ssm_parameter.ubuntu.value
  instance_type = var.mysql_instance_type
  user_data = base64encode(templatefile("${path.module}/../../../scripts/userdata/mysql.sh.tftpl", {
    prefix                = var.prefix
    region                = var.region
    role                  = each.key
    server_id             = each.value.server_id
    primary_ip            = var.primary_ip
    volume_id             = aws_ebs_volume.mysql_data[each.key].id
    bucket                = var.bucket
    app_cidr              = var.app_cidr_netmask
    db_cidr               = var.db_cidr_netmask
    password_min_length   = var.password_min_length
    require_symbol        = var.password_require_symbol
    backup_retention_days = var.backup_retention_days
    log_group             = var.db_log_group
    vm_snapshots          = !var.dlm_enabled
  }))

  iam_instance_profile { name = var.instance_profile }

  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  block_device_mappings {
    device_name = "/dev/sda1"
    ebs {
      volume_size = 10
      volume_type = "gp3"
      encrypted   = true
    }
  }

  tag_specifications {
    resource_type = "instance"
    tags          = { Name = "${var.prefix}-mysql-${each.key}", Role = "mysql-${each.key}", Project = var.prefix }
  }
  tag_specifications {
    resource_type = "volume"
    tags          = { Name = "${var.prefix}-mysql-${each.key}-root", Project = var.prefix }
  }
}

resource "aws_instance" "mysql" {
  for_each               = local.mysql
  subnet_id              = var.db_subnet_ids[each.value.az]
  private_ip             = each.value.ip
  vpc_security_group_ids = [var.sg_db] # on the instance: RunInstances rejects LT SGs + a fixed private IP
  launch_template {
    id      = aws_launch_template.mysql[each.key].id
    version = aws_launch_template.mysql[each.key].latest_version
  }
  # same tags as the launch template sets: scripts find VMs by Role
  tags = { Name = "${var.prefix}-mysql-${each.key}", Role = "mysql-${each.key}" }
  lifecycle { ignore_changes = [launch_template, user_data] } # user data comes from the launch template
}

resource "aws_volume_attachment" "mysql_data" {
  for_each    = local.mysql
  device_name = "/dev/sdf"
  volume_id   = aws_ebs_volume.mysql_data[each.key].id
  instance_id = aws_instance.mysql[each.key].id
}

# ---------- ClickHouse (variant: clickhouse_required = yes) ----------
resource "aws_launch_template" "clickhouse" {
  count         = var.clickhouse_enabled ? 1 : 0
  name          = "${var.prefix}-lt-clickhouse"
  image_id      = data.aws_ssm_parameter.ubuntu.value
  instance_type = var.clickhouse_instance_type
  user_data = base64encode(templatefile("${path.module}/../../../scripts/userdata/clickhouse.sh.tftpl", {
    prefix    = var.prefix
    region    = var.region
    app_cidr  = var.app_cidr_prefix
    log_group = var.db_log_group
  }))

  iam_instance_profile { name = var.instance_profile }

  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  block_device_mappings {
    device_name = "/dev/sda1"
    ebs {
      volume_size = 16
      volume_type = "gp3"
      encrypted   = true
    }
  }

  tag_specifications {
    resource_type = "instance"
    tags          = { Name = "${var.prefix}-clickhouse", Role = "clickhouse", Project = var.prefix }
  }
  tag_specifications {
    resource_type = "volume"
    tags          = { Name = "${var.prefix}-clickhouse-root", Project = var.prefix }
  }
}

resource "aws_instance" "clickhouse" {
  count                  = var.clickhouse_enabled ? 1 : 0
  subnet_id              = var.db_subnet_ids[0]
  private_ip             = var.clickhouse_ip
  vpc_security_group_ids = [var.sg_clickhouse]
  launch_template {
    id      = aws_launch_template.clickhouse[0].id
    version = aws_launch_template.clickhouse[0].latest_version
  }
  # same tags as the launch template sets: scripts find VMs by Role
  tags = { Name = "${var.prefix}-clickhouse", Role = "clickhouse" }
  lifecycle { ignore_changes = [launch_template, user_data] } # user data comes from the launch template
}

# ---------- hourly snapshots, kept backup_retention_days ----------
# DLM when available; otherwise an hourly timer on each MySQL VM (mysql.sh.tftpl).
resource "aws_dlm_lifecycle_policy" "mysql" {
  # Untagged provider: the policy object itself carries no tags. Snapshots are
  # still tagged below.
  count              = var.dlm_enabled ? 1 : 0
  provider           = aws.untagged
  description        = "${var.prefix} MySQL data hourly keep ${var.backup_retention_days} days"
  execution_role_arn = var.dlm_role_arn
  state              = "ENABLED"

  policy_details {
    resource_types = ["VOLUME"]
    target_tags    = { Snapshot = "${var.prefix}-mysql-data" }

    schedule {
      name      = "hourly-rpo-1h"
      copy_tags = true
      create_rule {
        interval      = 1
        interval_unit = "HOURS"
      }
      retain_rule {
        interval      = var.backup_retention_days
        interval_unit = "DAYS"
      }
      tags_to_add = { SnapshotCreator = "dlm", Project = var.prefix }
    }
  }
}
