output "k3s_server_instance_profile" { value = aws_iam_instance_profile.this["k3s-server"].name }
output "k3s_agent_instance_profile" { value = aws_iam_instance_profile.this["k3s-agent"].name }
output "mysql_instance_profile" { value = aws_iam_instance_profile.this["mysql"].name }
output "clickhouse_instance_profile" { value = aws_iam_instance_profile.this["clickhouse"].name }
output "role_arns" { value = { for k, r in aws_iam_role.this : k => r.arn } }
