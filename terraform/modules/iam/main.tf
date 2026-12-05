# One instance role per VM role, each with only what that role needs.
# No access keys anywhere: VMs (and pods, via IMDSv2 with hop limit 2) use the
# instance profile. Common to all: SSM Session Manager (no SSH) and the
# CloudWatch agent.
#
# Known gap (documented in the report): pods on a k3s node share the node role,
# because k3s has no IRSA/Pod Identity out of the box.

locals {
  p          = var.name_prefix
  param_arn  = "arn:aws:ssm:${var.region}:${var.account_id}:parameter/${var.name_prefix}"
  managed    = ["arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore", "arn:aws:iam::aws:policy/CloudWatchAgentServerPolicy"]
  roles      = toset(["k3s-server", "k3s-agent", "mysql", "clickhouse"])
  role_names = { for r in local.roles : r => "${local.p}-${r}-role" }
}

data "aws_iam_policy_document" "ec2_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "this" {
  for_each           = local.roles
  name               = local.role_names[each.key]
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
}

resource "aws_iam_role_policy_attachment" "managed" {
  for_each   = { for pair in setproduct(local.roles, local.managed) : "${pair[0]}|${basename(pair[1])}" => pair }
  role       = aws_iam_role.this[each.value[0]].name
  policy_arn = each.value[1]
}

resource "aws_iam_instance_profile" "this" {
  for_each = local.roles
  name     = "${local.p}-${each.key}-profile"
  role     = aws_iam_role.this[each.key].name
}

# --- k3s nodes (server + agents): pull the app image, app's bucket prefix, logs
data "aws_iam_policy_document" "k3s_node" {
  statement {
    sid       = "EcrAuth"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"] # this action does not support resource-level permissions
  }
  statement {
    sid       = "EcrPullOwnRepo"
    actions   = ["ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer", "ecr:BatchCheckLayerAvailability"]
    resources = [var.ecr_repo_arn]
  }
  statement {
    sid       = "AttachmentsReadWrite"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${var.bucket_arn}/items/*"]
  }
  statement {
    sid       = "BucketHeadAndListItemsOnly"
    actions   = ["s3:ListBucket"]
    resources = [var.bucket_arn]
    # IfExists: HeadBucket (readiness probe) carries no prefix; any listing
    # with a prefix must stay under items/.
    condition {
      test     = "StringLikeIfExists"
      variable = "s3:prefix"
      values   = ["items/*"]
    }
  }
  statement {
    sid       = "ShipPodLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents", "logs:DescribeLogStreams"]
    resources = [var.log_group_arns["app"], "${var.log_group_arns["app"]}:*", var.log_group_arns["k3s"], "${var.log_group_arns["k3s"]}:*"]
  }
  statement {
    sid       = "ReadJoinToken"
    actions   = ["ssm:GetParameter"]
    resources = ["${local.param_arn}/k3s/token"]
  }
}

resource "aws_iam_role_policy" "k3s_agent" {
  name   = "${local.p}-k3s-agent"
  role   = aws_iam_role.this["k3s-agent"].id
  policy = data.aws_iam_policy_document.k3s_node.json
}

resource "aws_iam_role_policy" "k3s_server" {
  name   = "${local.p}-k3s-server"
  role   = aws_iam_role.this["k3s-server"].id
  policy = data.aws_iam_policy_document.k3s_node.json
}

# The server additionally creates the app Secret from SSM at boot and
# publishes its kubeconfig (SecureString) for CI and operators.
data "aws_iam_policy_document" "k3s_server_extra" {
  statement {
    sid       = "ReadAppSecrets"
    actions   = ["ssm:GetParameter", "ssm:GetParametersByPath"]
    resources = ["${local.param_arn}/app", "${local.param_arn}/app/*"]
  }
  statement {
    sid       = "PublishKubeconfig"
    actions   = ["ssm:PutParameter", "ssm:GetParameter"]
    resources = ["${local.param_arn}/k3s/kubeconfig"]
  }
}

resource "aws_iam_role_policy" "k3s_server_extra" {
  name   = "${local.p}-k3s-server-extra"
  role   = aws_iam_role.this["k3s-server"].id
  policy = data.aws_iam_policy_document.k3s_server_extra.json
}

# --- MySQL VMs: own passwords, backups/ prefix, replication-lag metric, logs
data "aws_iam_policy_document" "mysql" {
  statement {
    sid       = "ReadDbSecrets"
    actions   = ["ssm:GetParameter"]
    resources = ["${local.param_arn}/db/*"]
  }
  statement {
    sid       = "WriteReadBackups"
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
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents", "logs:DescribeLogStreams"]
    resources = [var.log_group_arns["mysql"], "${var.log_group_arns["mysql"]}:*"]
  }
}

resource "aws_iam_role_policy" "mysql" {
  name   = "${local.p}-mysql"
  role   = aws_iam_role.this["mysql"].id
  policy = data.aws_iam_policy_document.mysql.json
}

# --- ClickHouse VM: its own password and logs only
data "aws_iam_policy_document" "clickhouse" {
  statement {
    sid       = "ReadClickhouseSecret"
    actions   = ["ssm:GetParameter"]
    resources = ["${local.param_arn}/clickhouse/*"]
  }
  statement {
    sid       = "ShipLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents", "logs:DescribeLogStreams"]
    resources = [var.log_group_arns["clickhouse"], "${var.log_group_arns["clickhouse"]}:*"]
  }
}

resource "aws_iam_role_policy" "clickhouse" {
  name   = "${local.p}-clickhouse"
  role   = aws_iam_role.this["clickhouse"].id
  policy = data.aws_iam_policy_document.clickhouse.json
}
