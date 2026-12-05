# Every credential is generated here and stored ONLY in SSM Parameter Store
# as SecureString (encrypted with the AWS-managed aws/ssm KMS key). VMs and
# CI read them at boot/deploy with their IAM role. Nothing is output.
#
# Variant password policy: min length 14, symbol NOT required. Generated
# passwords: 24 chars, letters + digits, at least one upper/lower/digit, so
# they satisfy MySQL validate_password (length=14, special_char_count=0) and
# app/security.py. tests/test_variant.py checks this recipe in CI.
#
# Note: Terraform state still contains these values. The state bucket is
# private, encrypted and versioned (terraform/bootstrap, ADR 0007).

locals {
  p        = var.name_prefix
  db_users = toset(["admin", "app_rw", "app_ro", "repl"])
}

resource "random_password" "mysql" {
  for_each    = local.db_users
  length      = var.password_length
  special     = false
  min_upper   = 1
  min_lower   = 1
  min_numeric = 1
}

resource "random_password" "clickhouse" {
  length      = var.password_length
  special     = false
  min_upper   = 1
  min_lower   = 1
  min_numeric = 1
}

resource "random_password" "secret_key" {
  length      = 48
  special     = false
  min_upper   = 1
  min_lower   = 1
  min_numeric = 1
}

resource "random_password" "k3s_token" {
  length  = 48
  special = false
}

resource "random_password" "grafana_admin" {
  length      = var.password_length
  special     = false
  min_upper   = 1
  min_lower   = 1
  min_numeric = 1
}

# --- DB tier: read by the MySQL VMs ------------------------------------------
resource "aws_ssm_parameter" "mysql" {
  for_each    = local.db_users
  name        = "/${local.p}/db/${each.key}_password"
  description = "MySQL ${each.key} password"
  type        = "SecureString"
  value       = random_password.mysql[each.key].result
}

resource "aws_ssm_parameter" "clickhouse_db" {
  count       = var.clickhouse_required ? 1 : 0
  name        = "/${local.p}/clickhouse/analytics_password"
  description = "ClickHouse analytics user password"
  type        = "SecureString"
  value       = random_password.clickhouse.result
}

# --- App: read by the k3s server at boot and by CI at deploy ------------------
resource "aws_ssm_parameter" "app_db_password" {
  name        = "/${local.p}/app/db_password"
  description = "app_rw password as seen by the app (DB_PASSWORD_FILE)"
  type        = "SecureString"
  value       = random_password.mysql["app_rw"].result
}

resource "aws_ssm_parameter" "app_secret_key" {
  name        = "/${local.p}/app/secret_key"
  description = "App SECRET_KEY (>= 32 chars)"
  type        = "SecureString"
  value       = random_password.secret_key.result
}

resource "aws_ssm_parameter" "app_clickhouse_url" {
  name        = "/${local.p}/app/clickhouse_url"
  description = "CLICKHOUSE_URL with the analytics password"
  type        = "SecureString"
  value       = var.clickhouse_required ? "clickhouse://analytics:${random_password.clickhouse.result}@${var.clickhouse_ip}:8123/campus" : "none"
}

resource "aws_ssm_parameter" "grafana_admin" {
  name        = "/${local.p}/app/grafana_admin_password"
  description = "Grafana admin password (in-cluster monitoring)"
  type        = "SecureString"
  value       = random_password.grafana_admin.result
}

# --- k3s join token -----------------------------------------------------------
resource "aws_ssm_parameter" "k3s_token" {
  name        = "/${local.p}/k3s/token"
  description = "k3s cluster join token"
  type        = "SecureString"
  value       = random_password.k3s_token.result
}
