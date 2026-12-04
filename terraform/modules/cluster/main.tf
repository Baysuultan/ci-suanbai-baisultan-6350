# k3s-on-autoscaled-vms:
#   - 1 k3s server (control plane) at a fixed IP in app subnet a
#   - k3s agents in an Auto Scaling Group over both app subnets (min 2),
#     built from a launch template that joins the cluster at boot
#   - ALB (both public subnets) -> Traefik NodePort 30080 on the agents,
#     health check /readyz through the ingress, HTTPS with a self-signed cert

locals {
  p      = var.name_prefix
  common = "${path.module}/../../templates/common.sh.tftpl"
  k3s_vars = {
    server_ip            = var.server_private_ip
    ecr_provider_version = var.ecr_credential_provider_version
    k3s_channel          = var.k3s_channel
    k3s_version          = var.k3s_version
  }
  log_group = "/${local.p}/k3s"
}

# --- k3s server -------------------------------------------------------------------
resource "aws_instance" "server" {
  ami                    = var.ami_id
  instance_type          = var.server_instance_type
  subnet_id              = var.app_subnet_ids[0]
  private_ip             = var.server_private_ip
  vpc_security_group_ids = [var.node_sg_id]
  iam_instance_profile   = var.server_instance_profile

  user_data_replace_on_change = true
  user_data = join("\n", [
    templatefile(local.common, { prefix = local.p, region = var.region, role = "k3s-server" }),
    templatefile("${path.module}/templates/k3s-common.sh.tftpl", local.k3s_vars),
    templatefile("${path.module}/templates/k3s-server.sh.tftpl", {
      prefix          = local.p
      server_ip       = var.server_private_ip
      public_supernet = var.public_supernet
      log_group       = local.log_group
    }),
  ])

  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 2 # pods (Fluent Bit, the app's boto3) reach IMDSv2 through the node
  }

  root_block_device {
    volume_type = "gp3"
    volume_size = 20
    encrypted   = true
  }

  tags = {
    Name = "${local.p}-k3s-server"
    Role = "k3s-server"
  }
}

# --- k3s agents: launch template + ASG -------------------------------------------
resource "aws_launch_template" "agent" {
  name                   = "${local.p}-k3s-agent-lt"
  image_id               = var.ami_id
  instance_type          = var.agent_instance_type
  vpc_security_group_ids = [var.node_sg_id]
  update_default_version = true

  iam_instance_profile { name = var.agent_instance_profile }

  user_data = base64encode(join("\n", [
    templatefile(local.common, { prefix = local.p, region = var.region, role = "k3s-agent" }),
    templatefile("${path.module}/templates/k3s-common.sh.tftpl", local.k3s_vars),
    templatefile("${path.module}/templates/k3s-agent.sh.tftpl", {
      prefix        = local.p
      server_ip     = var.server_private_ip
      instance_type = var.agent_instance_type
      log_group     = local.log_group
    }),
  ]))

  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
    instance_metadata_tags      = "enabled"
  }

  # 1-minute metrics so target tracking reacts quickly to spikes.
  monitoring { enabled = var.traffic_pattern == "spiky" }

  block_device_mappings {
    device_name = "/dev/sda1"
    ebs {
      volume_type           = "gp3"
      volume_size           = 20
      encrypted             = true
      delete_on_termination = true
    }
  }

  tag_specifications {
    resource_type = "instance"
    tags          = { Name = "${local.p}-k3s-agent", Role = "k3s-agent", Project = local.p }
  }
  tag_specifications {
    resource_type = "volume"
    tags          = { Name = "${local.p}-k3s-agent-root", Project = local.p }
  }
}

resource "aws_autoscaling_group" "agents" {
  name                = "${local.p}-k3s-agents-asg"
  min_size            = var.agent_min_size
  max_size            = var.agent_max_size
  desired_capacity    = var.agent_min_size
  vpc_zone_identifier = var.app_subnet_ids
  # EC2 checks, not ELB: /readyz fails on every node until CI deploys the app
  # (and during a DB failover), and ELB checks would then recycle healthy
  # nodes in a loop. Pods are healed by Kubernetes; dead VMs by the ASG.
  health_check_type         = "EC2"
  health_check_grace_period = 300
  default_instance_warmup   = 120
  target_group_arns         = [aws_lb_target_group.traefik.arn]
  enabled_metrics           = ["GroupInServiceInstances", "GroupDesiredCapacity", "GroupPendingInstances", "GroupTerminatingInstances"]
  capacity_rebalance        = true

  launch_template {
    id      = aws_launch_template.agent.id
    version = aws_launch_template.agent.latest_version
  }

  instance_refresh {
    strategy = "Rolling"
    preferences { min_healthy_percentage = 50 }
  }

  tag {
    key                 = "Name"
    value               = "${local.p}-k3s-agent"
    propagate_at_launch = true
  }

  depends_on = [aws_instance.server]
}

# Spiky traffic -> target tracking (scales out fast, in slowly by design).
resource "aws_autoscaling_policy" "cpu_target" {
  name                      = "${local.p}-agents-cpu-target-${var.agent_cpu_target}"
  autoscaling_group_name    = aws_autoscaling_group.agents.name
  policy_type               = "TargetTrackingScaling"
  estimated_instance_warmup = 180

  target_tracking_configuration {
    predefined_metric_specification {
      predefined_metric_type = "ASGAverageCPUUtilization"
    }
    target_value = var.agent_cpu_target
  }
}

# --- ALB --------------------------------------------------------------------------
resource "aws_lb" "this" {
  name                       = substr("${local.p}-alb", 0, 32)
  load_balancer_type         = "application"
  internal                   = false
  subnets                    = var.public_subnet_ids
  security_groups            = [var.alb_sg_id]
  drop_invalid_header_fields = true
  idle_timeout               = 60
  tags                       = { Name = "${local.p}-alb" }
}

resource "aws_lb_target_group" "traefik" {
  name                 = substr("${local.p}-tg", 0, 32)
  port                 = 30080
  protocol             = "HTTP"
  vpc_id               = var.vpc_id
  target_type          = "instance"
  deregistration_delay = 30

  health_check {
    path                = "/readyz" # through Traefik -> Service -> app pod
    port                = "traffic-port"
    matcher             = "200"
    interval            = 15
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }

  tags = { Name = "${local.p}-tg" }
}

# Self-signed certificate (no domain): the browser warns; a real domain + ACM
# DNS validation removes the warning (ADR 0004). The private key ends up in
# state, which is why the state bucket is locked down.
resource "tls_private_key" "alb" {
  algorithm = "RSA"
  rsa_bits  = 2048
}

resource "tls_self_signed_cert" "alb" {
  private_key_pem       = tls_private_key.alb.private_key_pem
  validity_period_hours = 24 * 90
  allowed_uses          = ["key_encipherment", "digital_signature", "server_auth"]
  dns_names             = [aws_lb.this.dns_name]
  subject {
    common_name  = aws_lb.this.dns_name
    organization = local.p
  }
}

resource "aws_acm_certificate" "alb" {
  private_key      = tls_private_key.alb.private_key_pem
  certificate_body = tls_self_signed_cert.alb.cert_pem
  tags             = { Name = "${local.p}-selfsigned" }
  lifecycle { create_before_destroy = true }
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.this.arn
  port              = 80
  protocol          = "HTTP"
  default_action {
    type = "redirect"
    redirect {
      port        = "443"
      protocol    = "HTTPS"
      status_code = "HTTP_301"
    }
  }
}

resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.this.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = aws_acm_certificate.alb.arn
  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.traefik.arn
  }
}
