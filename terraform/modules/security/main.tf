# Security groups chained by SG reference (not by CIDR):
#   internet --80/443--> alb-sg --30080--> node-sg --3306--> mysql-sg
#                                          node-sg --8123--> clickhouse-sg
# The only 0.0.0.0/0 ingress in the whole VPC is the ALB on 80/443.
# No SSH anywhere: operators use SSM Session Manager.

locals { p = var.name_prefix }

resource "aws_security_group" "alb" {
  name        = "${local.p}-alb-sg"
  description = "ALB: HTTP/HTTPS from the internet"
  vpc_id      = var.vpc_id
  tags        = { Name = "${local.p}-alb-sg" }
}

resource "aws_security_group" "node" {
  name        = "${local.p}-node-sg"
  description = "k3s server and agents"
  vpc_id      = var.vpc_id
  tags        = { Name = "${local.p}-node-sg" }
}

resource "aws_security_group" "mysql" {
  name        = "${local.p}-mysql-sg"
  description = "MySQL primary and replica"
  vpc_id      = var.vpc_id
  tags        = { Name = "${local.p}-mysql-sg" }
}

resource "aws_security_group" "clickhouse" {
  name        = "${local.p}-clickhouse-sg"
  description = "ClickHouse analytics node"
  vpc_id      = var.vpc_id
  tags        = { Name = "${local.p}-clickhouse-sg" }
}

# --- ALB -------------------------------------------------------------------
resource "aws_vpc_security_group_ingress_rule" "alb_http" {
  security_group_id = aws_security_group.alb.id
  description       = "HTTP from internet (redirected to HTTPS)"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
}

resource "aws_vpc_security_group_ingress_rule" "alb_https" {
  security_group_id = aws_security_group.alb.id
  description       = "HTTPS from internet"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

resource "aws_vpc_security_group_egress_rule" "alb_to_nodes" {
  security_group_id            = aws_security_group.alb.id
  description                  = "ALB to Traefik NodePort on k3s nodes"
  referenced_security_group_id = aws_security_group.node.id
  ip_protocol                  = "tcp"
  from_port                    = 30080
  to_port                      = 30080
}

# --- k3s nodes ---------------------------------------------------------------
resource "aws_vpc_security_group_ingress_rule" "node_from_alb" {
  security_group_id            = aws_security_group.node.id
  description                  = "Traefik NodePort from ALB only"
  referenced_security_group_id = aws_security_group.alb.id
  ip_protocol                  = "tcp"
  from_port                    = 30080
  to_port                      = 30080
}

resource "aws_vpc_security_group_ingress_rule" "node_api" {
  security_group_id            = aws_security_group.node.id
  description                  = "k3s API / supervisor between nodes"
  referenced_security_group_id = aws_security_group.node.id
  ip_protocol                  = "tcp"
  from_port                    = 6443
  to_port                      = 6443
}

resource "aws_vpc_security_group_ingress_rule" "node_kubelet" {
  security_group_id            = aws_security_group.node.id
  description                  = "kubelet (metrics-server, logs, exec)"
  referenced_security_group_id = aws_security_group.node.id
  ip_protocol                  = "tcp"
  from_port                    = 10250
  to_port                      = 10250
}

resource "aws_vpc_security_group_ingress_rule" "node_flannel" {
  security_group_id            = aws_security_group.node.id
  description                  = "flannel VXLAN pod network"
  referenced_security_group_id = aws_security_group.node.id
  ip_protocol                  = "udp"
  from_port                    = 8472
  to_port                      = 8472
}

resource "aws_vpc_security_group_ingress_rule" "node_exporter" {
  security_group_id            = aws_security_group.node.id
  description                  = "Prometheus node-exporter scraped from inside the cluster"
  referenced_security_group_id = aws_security_group.node.id
  ip_protocol                  = "tcp"
  from_port                    = 9100
  to_port                      = 9100
}

resource "aws_vpc_security_group_egress_rule" "node_all" {
  security_group_id = aws_security_group.node.id
  description       = "Outbound via NAT (images, packages, AWS APIs) and to DB tier"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

# --- MySQL -------------------------------------------------------------------
resource "aws_vpc_security_group_ingress_rule" "mysql_from_nodes" {
  security_group_id            = aws_security_group.mysql.id
  description                  = "App pods (SNAT to node IP) to MySQL"
  referenced_security_group_id = aws_security_group.node.id
  ip_protocol                  = "tcp"
  from_port                    = 3306
  to_port                      = 3306
}

resource "aws_vpc_security_group_ingress_rule" "mysql_replication" {
  security_group_id            = aws_security_group.mysql.id
  description                  = "Replica to primary (binlog replication)"
  referenced_security_group_id = aws_security_group.mysql.id
  ip_protocol                  = "tcp"
  from_port                    = 3306
  to_port                      = 3306
}

resource "aws_vpc_security_group_egress_rule" "mysql_all" {
  security_group_id = aws_security_group.mysql.id
  description       = "Outbound via NAT/S3 endpoint (packages, backups to S3, SSM, CloudWatch)"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

# --- ClickHouse --------------------------------------------------------------
resource "aws_vpc_security_group_ingress_rule" "clickhouse_from_nodes" {
  security_group_id            = aws_security_group.clickhouse.id
  description                  = "App pods to ClickHouse HTTP interface"
  referenced_security_group_id = aws_security_group.node.id
  ip_protocol                  = "tcp"
  from_port                    = 8123
  to_port                      = 8123
}

resource "aws_vpc_security_group_egress_rule" "clickhouse_all" {
  security_group_id = aws_security_group.clickhouse.id
  description       = "Outbound via NAT (packages, SSM, CloudWatch)"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}
