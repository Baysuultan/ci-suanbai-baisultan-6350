output "log_group_arns" { value = { for k, g in aws_cloudwatch_log_group.this : k => g.arn } }
output "dashboard_name" { value = aws_cloudwatch_dashboard.main.dashboard_name }
