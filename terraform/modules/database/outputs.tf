output "mysql_instance_ids" { value = [aws_instance.mysql["primary"].id, aws_instance.mysql["replica"].id] }
output "clickhouse_instance_id" { value = var.clickhouse_required ? aws_instance.clickhouse[0].id : "" }
output "mysql_data_volume_ids" { value = { for k, v in aws_ebs_volume.mysql_data : k => v.id } }
