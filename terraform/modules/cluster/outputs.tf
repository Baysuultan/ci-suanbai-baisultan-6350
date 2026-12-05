output "alb_dns_name" { value = aws_lb.this.dns_name }
output "alb_arn_suffix" { value = aws_lb.this.arn_suffix }
output "target_group_arn_suffix" { value = aws_lb_target_group.traefik.arn_suffix }
output "server_instance_id" { value = aws_instance.server.id }
output "agent_asg_name" { value = aws_autoscaling_group.agents.name }
