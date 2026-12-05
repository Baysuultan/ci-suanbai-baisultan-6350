# Self-hosted MySQL primary (zone a) + replica (zone b) and a ClickHouse node,
# all in the private db subnets, no public IPs, reachable only from k3s nodes.
# MySQL data sits on a separate encrypted EBS volume, snapshotted by DLM on
# the RPO schedule and kept backup_retention_days.

locals {
  p      = var.name_prefix
  common = "${path.module}/../../templates/common.sh.tftpl"
  mysql = {
    primary = { idx = 0, ip = var.mysql_primary_ip, server_id = 1 }
    replica = { idx = 1, ip = var.mysql_replica_ip, server_id = 2 }
  }
  # MySQL host patterns use address/netmask: 10.93.10.0/255.255.254.0
  app_supernet_host = "${cidrhost(var.app_supernet, 0)}/${cidrnetmask(var.app_supernet)}"
  db_supernet_host  = "${cidrhost(var.db_supernet, 0)}/${cidrnetmask(var.db_supernet)}"
  # DLM supports 1,2,3,4,6,8,12,24 h intervals: pick the largest one <= RPO.
  snapshot_interval_hours = max([for h in [1, 2, 3, 4, 6, 8, 12, 24] : h if h * 60 <= var.rpo_minutes]...)
}

resource "aws_ebs_volume" "mysql_data" {
  for_each          = local.mysql
  availability_zone = var.db_subnet_azs[each.value.idx]
  size              = var.mysql_data_volume_gb
  type              = "gp3"
  encrypted         = true
  tags = {
    Name     = "${local.p}-mysql-${each.key}-data"
    Snapshot = "${local.p}-mysql-data"
  }
}

resource "aws_instance" "mysql" {
  for_each = local.mysql

  ami                    = var.ami_id
  instance_type          = var.mysql_instance_type
  subnet_id              = var.db_subnet_ids[each.value.idx]
  private_ip             = each.value.ip
  vpc_security_group_ids = [var.mysql_sg_id]
  iam_instance_profile   = var.mysql_profile
  monitoring             = false

  user_data_replace_on_change = true
  user_data = join("\n", [
    templatefile(local.common, { prefix = local.p, region = var.region, role = "mysql-${each.key}" }),
    templatefile("${path.module}/templates/mysql.sh.tftpl", {
      prefix              = local.p
      mysql_role          = each.key
      server_id           = each.value.server_id
      primary_ip          = var.mysql_primary_ip
      volume_id           = aws_ebs_volume.mysql_data[each.key].id
      bucket              = var.bucket_name
      app_supernet_host   = local.app_supernet_host
      db_supernet_host    = local.db_supernet_host
      password_min_length = var.password_min_length
      rpo_minutes         = var.rpo_minutes
      log_group           = "/${local.p}/mysql"
    }),
  ])

  metadata_options {
    http_tokens                 = "required" # IMDSv2 only
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type = "gp3"
    volume_size = 10
    encrypted   = true
  }

  tags = {
    Name      = "${local.p}-mysql-${each.key}"
    Role      = "mysql"
    MysqlRole = each.key
  }
}

resource "aws_volume_attachment" "mysql_data" {
  for_each    = local.mysql
  device_name = "/dev/sdf"
  volume_id   = aws_ebs_volume.mysql_data[each.key].id
  instance_id = aws_instance.mysql[each.key].id
}

resource "aws_instance" "clickhouse" {
  count = var.clickhouse_required ? 1 : 0

  ami                    = var.ami_id
  instance_type          = var.clickhouse_type
  subnet_id              = var.db_subnet_ids[0]
  private_ip             = var.clickhouse_ip
  vpc_security_group_ids = [var.clickhouse_sg_id]
  iam_instance_profile   = var.clickhouse_profile

  user_data_replace_on_change = true
  user_data = join("\n", [
    templatefile(local.common, { prefix = local.p, region = var.region, role = "clickhouse" }),
    templatefile("${path.module}/templates/clickhouse.sh.tftpl", {
      prefix       = local.p
      app_supernet = var.app_supernet
      log_group    = "/${local.p}/clickhouse"
    }),
  ])

  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type = "gp3"
    volume_size = 15
    encrypted   = true
  }

  tags = {
    Name = "${local.p}-clickhouse"
    Role = "clickhouse"
  }
}

# --- Scheduled EBS snapshots (Data Lifecycle Manager) ---------------------------
data "aws_iam_policy_document" "dlm_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["dlm.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "dlm" {
  name               = "${local.p}-dlm-role"
  assume_role_policy = data.aws_iam_policy_document.dlm_assume.json
}

resource "aws_iam_role_policy_attachment" "dlm" {
  role       = aws_iam_role.dlm.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSDataLifecycleManagerServiceRole"
}

resource "aws_dlm_lifecycle_policy" "mysql_data" {
  description        = "${local.p} MySQL data snapshots every ${local.snapshot_interval_hours}h keep ${var.backup_retention_days}d" # DLM allows only [0-9A-Za-z _-]
  execution_role_arn = aws_iam_role.dlm.arn
  state              = "ENABLED"

  policy_details {
    resource_types = ["VOLUME"]
    target_tags    = { Snapshot = "${local.p}-mysql-data" }

    schedule {
      name      = "every-${local.snapshot_interval_hours}h-keep-${var.backup_retention_days}d"
      copy_tags = true

      create_rule {
        interval      = local.snapshot_interval_hours
        interval_unit = "HOURS"
        times         = ["00:00"]
      }

      retain_rule {
        interval      = var.backup_retention_days
        interval_unit = "DAYS"
      }

      tags_to_add = { SnapshotCreator = "dlm", Project = local.p }
    }
  }

  tags = { Name = "${local.p}-dlm-mysql" }
}
