output "alb_sg_id" { value = aws_security_group.alb.id }
output "node_sg_id" { value = aws_security_group.node.id }
output "mysql_sg_id" { value = aws_security_group.mysql.id }
output "clickhouse_sg_id" { value = aws_security_group.clickhouse.id }
