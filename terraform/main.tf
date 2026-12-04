# Root module: wires the platform together. Persistent, near-free pieces
# (state bucket, ECR, GitHub OIDC role, SNS topic, budget) live in
# terraform/bootstrap and are looked up here by name.

locals {
  p = var.name_prefix

  # Fixed private IPs keep the k3s join URL, DB_URL and the failover script simple.
  k3s_server_ip    = cidrhost(module.network.app_subnet_cidrs[0], 10) # 10.93.10.10
  mysql_primary_ip = cidrhost(module.network.db_subnet_cidrs[0], 10)  # 10.93.20.10
  mysql_replica_ip = cidrhost(module.network.db_subnet_cidrs[1], 10)  # 10.93.21.10
  clickhouse_ip    = cidrhost(module.network.db_subnet_cidrs[0], 20)  # 10.93.20.20
}

data "aws_caller_identity" "current" {}

data "aws_ecr_repository" "app" {
  name = "${local.p}/campus-app"
}

data "aws_sns_topic" "alerts" {
  name = "${local.p}-alerts"
}

# Latest Ubuntu 24.04 LTS (x86_64, gp3) from Canonical's public SSM parameter.
data "aws_ssm_parameter" "ubuntu_ami" {
  name = "/aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id"
}

module "network" {
  source      = "./modules/network"
  name_prefix = local.p
  vpc_cidr    = var.vpc_cidr
  azs         = var.azs
  region      = var.region
}

module "security" {
  source      = "./modules/security"
  name_prefix = local.p
  vpc_id      = module.network.vpc_id
}

module "storage" {
  source                = "./modules/storage"
  name_prefix           = local.p
  backup_retention_days = var.backup_retention_days
}

module "secrets" {
  source              = "./modules/secrets"
  name_prefix         = local.p
  password_length     = 24
  clickhouse_ip       = local.clickhouse_ip
  clickhouse_required = var.clickhouse_required
}

module "iam" {
  source         = "./modules/iam"
  name_prefix    = local.p
  region         = var.region
  account_id     = data.aws_caller_identity.current.account_id
  bucket_arn     = module.storage.bucket_arn
  ecr_repo_arn   = data.aws_ecr_repository.app.arn
  log_group_arns = module.monitoring.log_group_arns
}

module "database" {
  source = "./modules/database"

  name_prefix           = local.p
  region                = var.region
  ami_id                = data.aws_ssm_parameter.ubuntu_ami.value
  db_subnet_ids         = module.network.db_subnet_ids
  db_subnet_azs         = var.azs
  app_supernet          = module.network.app_supernet
  db_supernet           = module.network.db_supernet
  mysql_sg_id           = module.security.mysql_sg_id
  clickhouse_sg_id      = module.security.clickhouse_sg_id
  mysql_profile         = module.iam.mysql_instance_profile
  clickhouse_profile    = module.iam.clickhouse_instance_profile
  mysql_instance_type   = var.mysql_instance_type
  mysql_primary_ip      = local.mysql_primary_ip
  mysql_replica_ip      = local.mysql_replica_ip
  mysql_data_volume_gb  = var.mysql_data_volume_gb
  clickhouse_required   = var.clickhouse_required
  clickhouse_ip         = local.clickhouse_ip
  clickhouse_type       = var.clickhouse_instance_type
  bucket_name           = module.storage.bucket_name
  password_min_length   = var.password_min_length
  rpo_minutes           = var.rpo_minutes
  backup_retention_days = var.backup_retention_days

  # Passwords must exist in SSM before the VMs boot and read them.
  depends_on = [module.secrets, module.network]
}

module "cluster" {
  source = "./modules/cluster"

  name_prefix                     = local.p
  region                          = var.region
  ami_id                          = data.aws_ssm_parameter.ubuntu_ami.value
  vpc_id                          = module.network.vpc_id
  public_subnet_ids               = module.network.public_subnet_ids
  app_subnet_ids                  = module.network.app_subnet_ids
  alb_sg_id                       = module.security.alb_sg_id
  node_sg_id                      = module.security.node_sg_id
  server_instance_profile         = module.iam.k3s_server_instance_profile
  agent_instance_profile          = module.iam.k3s_agent_instance_profile
  server_instance_type            = var.k3s_server_instance_type
  agent_instance_type             = var.k3s_agent_instance_type
  server_private_ip               = local.k3s_server_ip
  agent_min_size                  = var.agent_min_size
  agent_max_size                  = var.agent_max_size
  agent_cpu_target                = var.agent_cpu_target
  traffic_pattern                 = var.traffic_pattern
  k3s_channel                     = var.k3s_channel
  k3s_version                     = var.k3s_version
  ecr_credential_provider_version = var.ecr_credential_provider_version
  public_supernet                 = module.network.public_supernet

  depends_on = [module.secrets, module.network]
}

module "monitoring" {
  source = "./modules/monitoring"

  name_prefix         = local.p
  region              = var.region
  sns_topic_arn       = data.aws_sns_topic.alerts.arn
  alert_cpu_pct       = var.alert_cpu_pct
  alert_5xx_per_min   = var.alert_5xx_per_min
  asg_name            = module.cluster.agent_asg_name
  alb_arn_suffix      = module.cluster.alb_arn_suffix
  tg_arn_suffix       = module.cluster.target_group_arn_suffix
  mysql_instance_ids  = module.database.mysql_instance_ids
  clickhouse_id       = module.database.clickhouse_instance_id
  k3s_server_id       = module.cluster.server_instance_id
  log_retention_days  = 7
  replica_lag_seconds = 300
}
