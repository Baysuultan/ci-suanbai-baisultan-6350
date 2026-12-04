output "app_url" {
  description = "Public HTTPS endpoint (self-signed certificate: the browser warns, see ADR 0004)."
  value       = "https://${module.cluster.alb_dns_name}"
}

output "alb_dns_name" {
  value = module.cluster.alb_dns_name
}

output "k3s_server_instance_id" {
  description = "Use with scripts/kube-tunnel.sh (SSM port forwarding to the k3s API)."
  value       = module.cluster.server_instance_id
}

output "agent_asg_name" {
  value = module.cluster.agent_asg_name
}

output "bucket_name" {
  value = module.storage.bucket_name
}

output "ecr_repository_url" {
  value = data.aws_ecr_repository.app.repository_url
}

output "mysql_primary" {
  value = { instance_id = module.database.mysql_instance_ids[0], ip = local.mysql_primary_ip }
}

output "mysql_replica" {
  value = { instance_id = module.database.mysql_instance_ids[1], ip = local.mysql_replica_ip }
}

output "clickhouse" {
  value = var.clickhouse_required ? { instance_id = module.database.clickhouse_instance_id, ip = local.clickhouse_ip } : null
}

output "dashboard_url" {
  value = "https://${var.region}.console.aws.amazon.com/cloudwatch/home?region=${var.region}#dashboards/dashboard/${module.monitoring.dashboard_name}"
}

output "ssm_parameter_path" {
  description = "Where every secret lives (SSM Parameter Store SecureString). Values are never output."
  value       = "/${var.name_prefix}/"
}
