# =============================================================================
# Bootstrap: the persistent, (almost) free part of the platform. Applied once
# and kept while the main platform (terraform/) is created and destroyed per
# work session (ADR 0007):
#   - S3 bucket for Terraform state (private, encrypted, versioned, TLS-only)
#   - ECR repository for the app image (scan on push, immutable tags)
#   - GitHub Actions OIDC provider + least-privilege deploy role (no keys)
#   - SNS topic for alarms + email subscription
#   - AWS Budget at the variant cap ($40/month)
# State of this stack is local (terraform/bootstrap/terraform.tfstate, git-ignored).
# =============================================================================

terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  region = var.region
  default_tags {
    tags = { Project = var.name_prefix, ManagedBy = "terraform", Stack = "bootstrap" }
  }
}

variable "name_prefix" { type = string }
variable "region" { type = string }
variable "monthly_budget_usd" { type = number }
variable "github_repo" {
  description = "owner/name of the GitHub repository allowed to assume the deploy role."
  type        = string
}
variable "github_owner_id" {
  description = "Numeric GitHub id of the repository owner. This account issues OIDC subjects in the immutable form repo:OWNER@OWNER_ID/NAME@REPO_ID:..."
  type        = string
}
variable "github_repo_id" {
  description = "Numeric GitHub id of the repository (see github_owner_id)."
  type        = string
}
variable "alert_email" {
  description = "Email for budget and alarm notifications. Personal data: pass it with TF_VAR_alert_email or a git-ignored *.auto.tfvars, never commit it."
  type        = string
}

data "aws_caller_identity" "current" {}

locals {
  p         = var.name_prefix
  account   = data.aws_caller_identity.current.account_id
  param_arn = "arn:aws:ssm:${var.region}:${local.account}:parameter/${local.p}"

  github_owner = split("/", var.github_repo)[0]
  github_name  = split("/", var.github_repo)[1]
}

# --- Terraform state bucket ---------------------------------------------------
resource "aws_s3_bucket" "tfstate" {
  bucket = "${local.p}-tfstate"
  lifecycle { prevent_destroy = true }
}

resource "aws_s3_bucket_public_access_block" "tfstate" {
  bucket                  = aws_s3_bucket.tfstate.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id
  rule { object_ownership = "BucketOwnerEnforced" }
}

resource "aws_s3_bucket_versioning" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id
  versioning_configuration { status = "Enabled" }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id
  rule {
    apply_server_side_encryption_by_default { sse_algorithm = "AES256" }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id
  rule {
    id     = "expire-old-state-versions"
    status = "Enabled"
    filter {}
    noncurrent_version_expiration { noncurrent_days = 30 }
  }
}

data "aws_iam_policy_document" "tfstate" {
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.tfstate.arn, "${aws_s3_bucket.tfstate.arn}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "tfstate" {
  bucket     = aws_s3_bucket.tfstate.id
  policy     = data.aws_iam_policy_document.tfstate.json
  depends_on = [aws_s3_bucket_public_access_block.tfstate]
}

# --- ECR ------------------------------------------------------------------------
resource "aws_ecr_repository" "app" {
  name                 = "${local.p}/campus-app"
  image_tag_mutability = "IMMUTABLE" # tags = git SHA, never overwritten
  force_delete         = true
  image_scanning_configuration { scan_on_push = true }
  encryption_configuration { encryption_type = "AES256" }
}

resource "aws_ecr_lifecycle_policy" "app" {
  repository = aws_ecr_repository.app.name
  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Keep the last 15 images (rollback window), stay inside the 500 MB free tier"
      selection    = { tagStatus = "any", countType = "imageCountMoreThan", countNumber = 15 }
      action       = { type = "expire" }
    }]
  })
}

# --- GitHub Actions OIDC -> deploy role --------------------------------------------
resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

data "aws_iam_policy_document" "github_assume" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    # Only the main branch of this repository (push builds, deploys, rollbacks).
    # GitHub may issue the subject with names only or with immutable numeric ids,
    # so both spellings of the same main branch are allowed.
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values = [
        "repo:${var.github_repo}:ref:refs/heads/main",
        "repo:${local.github_owner}@${var.github_owner_id}/${local.github_name}@${var.github_repo_id}:ref:refs/heads/main",
      ]
    }
  }
}

resource "aws_iam_role" "github_deploy" {
  name                 = "${local.p}-github-deploy"
  assume_role_policy   = data.aws_iam_policy_document.github_assume.json
  max_session_duration = 3600
}

data "aws_iam_policy_document" "github_deploy" {
  statement {
    sid       = "EcrAuth"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"] # no resource-level permissions for this action
  }
  statement {
    sid = "EcrPushPullOwnRepo"
    actions = [
      "ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:CompleteLayerUpload",
      "ecr:DescribeImages", "ecr:DescribeImageScanFindings", "ecr:GetDownloadUrlForLayer",
      "ecr:InitiateLayerUpload", "ecr:PutImage", "ecr:UploadLayerPart",
    ]
    resources = [aws_ecr_repository.app.arn]
  }
  statement {
    sid       = "FindK3sServer"
    actions   = ["ec2:DescribeInstances"]
    resources = ["*"] # Describe* has no resource-level permissions
  }
  statement {
    sid       = "PortForwardToK3sServerOnly"
    actions   = ["ssm:StartSession"]
    resources = ["arn:aws:ec2:${var.region}:${local.account}:instance/*"]
    condition {
      test     = "StringEquals"
      variable = "ssm:resourceTag/Role"
      values   = ["k3s-server"]
    }
    condition {
      test     = "StringEquals"
      variable = "ssm:resourceTag/Project"
      values   = [local.p]
    }
  }
  statement {
    sid       = "PortForwardDocumentOnly"
    actions   = ["ssm:StartSession"]
    resources = ["arn:aws:ssm:${var.region}::document/AWS-StartPortForwardingSession"]
  }
  statement {
    sid       = "OwnSessions"
    actions   = ["ssm:TerminateSession", "ssm:ResumeSession"]
    resources = ["arn:aws:ssm:*:${local.account}:session/$${aws:userid}-*"]
  }
  statement {
    sid       = "ReadKubeconfigAndAppSecrets"
    actions   = ["ssm:GetParameter"]
    resources = ["${local.param_arn}/k3s/kubeconfig", "${local.param_arn}/app/*"]
  }
}

resource "aws_iam_role_policy" "github_deploy" {
  name   = "${local.p}-github-deploy"
  role   = aws_iam_role.github_deploy.id
  policy = data.aws_iam_policy_document.github_deploy.json
}

# --- Notifications -----------------------------------------------------------------
resource "aws_sns_topic" "alerts" {
  name = "${local.p}-alerts"
}

resource "aws_sns_topic_subscription" "email" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

# --- Budget at the variant cap ------------------------------------------------------
resource "aws_budgets_budget" "monthly" {
  name         = "${local.p}-monthly-${var.monthly_budget_usd}usd"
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
      subscriber_email_addresses = [var.alert_email]
    }
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "FORECASTED"
    subscriber_email_addresses = [var.alert_email]
  }
}

output "state_bucket" { value = aws_s3_bucket.tfstate.bucket }
output "ecr_repository_url" { value = aws_ecr_repository.app.repository_url }
output "github_deploy_role_arn" {
  description = "Put this in the GitHub repository variable AWS_ROLE_ARN."
  value       = aws_iam_role.github_deploy.arn
}
output "alerts_topic_arn" { value = aws_sns_topic.alerts.arn }
