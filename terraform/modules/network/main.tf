# 3 tiers x 2 AZs carved from the variant /16:
#   public 10.93.0.0/24, 10.93.1.0/24   (ALB, NAT)        -> IGW
#   app    10.93.10.0/24, 10.93.11.0/24 (k3s nodes)       -> NAT
#   db     10.93.20.0/24, 10.93.21.0/24 (MySQL, ClickHouse) -> NAT
# One NAT Gateway for both zones (cost trade-off, ADR 0001).

locals {
  p = var.name_prefix
  tiers = {
    public = { offset = 0, rt = "public" }
    app    = { offset = 10, rt = "private" }
    db     = { offset = 20, rt = "private" }
  }
  subnets = merge([
    for tier, t in local.tiers : {
      for i, az in var.azs : "${tier}-${i}" => {
        tier = tier
        az   = az
        cidr = cidrsubnet(var.vpc_cidr, 8, t.offset + i)
      }
    }
  ]...)
}

resource "aws_vpc" "this" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = { Name = "${local.p}-vpc" }
}

# Lock down the default SG: nothing in, nothing out (CIS 5.4).
resource "aws_default_security_group" "default" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${local.p}-default-sg-unused" }
}

resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${local.p}-igw" }
}

resource "aws_subnet" "this" {
  for_each = local.subnets

  vpc_id                  = aws_vpc.this.id
  availability_zone       = each.value.az
  cidr_block              = each.value.cidr
  map_public_ip_on_launch = false
  tags = {
    Name = "${local.p}-${each.value.tier}-${substr(each.value.az, -1, 1)}"
    Tier = each.value.tier
  }
}

resource "aws_eip" "nat" {
  domain = "vpc"
  tags   = { Name = "${local.p}-nat-eip" }
}

resource "aws_nat_gateway" "this" {
  allocation_id = aws_eip.nat.id
  subnet_id     = aws_subnet.this["public-0"].id
  tags          = { Name = "${local.p}-nat-a" }
  depends_on    = [aws_internet_gateway.this]
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${local.p}-rt-public" }
}

resource "aws_route" "public_default" {
  route_table_id         = aws_route_table.public.id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.this.id
}

resource "aws_route_table" "private" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${local.p}-rt-private" }
}

resource "aws_route" "private_default" {
  route_table_id         = aws_route_table.private.id
  destination_cidr_block = "0.0.0.0/0"
  nat_gateway_id         = aws_nat_gateway.this.id
}

resource "aws_route_table_association" "this" {
  for_each       = local.subnets
  subnet_id      = aws_subnet.this[each.key].id
  route_table_id = each.value.tier == "public" ? aws_route_table.public.id : aws_route_table.private.id
}

# Free S3 gateway endpoint: backups, attachments and ECR layers (stored in S3)
# bypass the NAT Gateway, which saves NAT data-processing charges.
resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.this.id
  service_name      = "com.amazonaws.${var.region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = [aws_route_table.private.id]
  tags              = { Name = "${local.p}-vpce-s3" }
}

# ---------------------------------------------------------------------------
# Second layer: a stateless NACL on the db subnets. SGs already restrict DB
# ports to the node SG; the NACL independently drops DB ports from anything
# outside the app and db tiers, even if an SG is misconfigured.
# ---------------------------------------------------------------------------
resource "aws_network_acl" "db" {
  vpc_id     = aws_vpc.this.id
  subnet_ids = [for k, s in aws_subnet.this : s.id if local.subnets[k].tier == "db"]
  tags       = { Name = "${local.p}-nacl-db" }

  # MySQL from the app tier (k3s nodes) and between db subnets (replication).
  ingress {
    rule_no    = 100
    action     = "allow"
    protocol   = "tcp"
    cidr_block = local.app_supernet
    from_port  = 3306
    to_port    = 3306
  }
  ingress {
    rule_no    = 110
    action     = "allow"
    protocol   = "tcp"
    cidr_block = local.db_supernet
    from_port  = 3306
    to_port    = 3306
  }
  # ClickHouse HTTP from the app tier only.
  ingress {
    rule_no    = 120
    action     = "allow"
    protocol   = "tcp"
    cidr_block = local.app_supernet
    from_port  = 8123
    to_port    = 8123
  }
  # Explicit denies BEFORE the ephemeral-port allow below, because 3306, 8123
  # and 9000-9009 fall inside 1024-65535.
  ingress {
    rule_no    = 200
    action     = "deny"
    protocol   = "tcp"
    cidr_block = "0.0.0.0/0"
    from_port  = 3306
    to_port    = 3306
  }
  ingress {
    rule_no    = 210
    action     = "deny"
    protocol   = "tcp"
    cidr_block = "0.0.0.0/0"
    from_port  = 8123
    to_port    = 8123
  }
  ingress {
    rule_no    = 220
    action     = "deny"
    protocol   = "tcp"
    cidr_block = "0.0.0.0/0"
    from_port  = 9000
    to_port    = 9009
  }
  # Return traffic for connections the DB VMs open (apt, S3, SSM, CloudWatch).
  ingress {
    rule_no    = 300
    action     = "allow"
    protocol   = "tcp"
    cidr_block = "0.0.0.0/0"
    from_port  = 1024
    to_port    = 65535
  }
  ingress {
    rule_no    = 310
    action     = "allow"
    protocol   = "udp"
    cidr_block = "0.0.0.0/0"
    from_port  = 1024
    to_port    = 65535
  }
  # No SSH/RDP/anything else: implicit deny.

  egress {
    rule_no    = 100
    action     = "allow"
    protocol   = "-1"
    cidr_block = "0.0.0.0/0"
    from_port  = 0
    to_port    = 0
  }
}

locals {
  public_supernet = cidrsubnet(var.vpc_cidr, 7, 0)  # 10.93.0.0/23 = both public subnets
  app_supernet    = cidrsubnet(var.vpc_cidr, 7, 5)  # 10.93.10.0/23 = both app subnets
  db_supernet     = cidrsubnet(var.vpc_cidr, 7, 10) # 10.93.20.0/23 = both db subnets
}
