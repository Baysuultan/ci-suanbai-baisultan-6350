# Personal final-project variant (CSS4005). This file holds ONLY the variant
# values and sizing: no secrets. Every value below is applied somewhere; the
# README "Variant applied" table says where.

theme       = "Campus maps POIs"
name_prefix = "ci-suanbai-baisultan-6350"
region      = "us-east-1"
azs         = ["us-east-1a", "us-east-1b"]
vpc_cidr    = "10.93.0.0/16"

traffic_pattern     = "spiky" # -> ASG target tracking + HPA fast scale-up
rpo_minutes         = 60      # 1 h  -> hourly EBS snapshots + hourly mysqldump + async replication
rto_minutes         = 30      # 30 min -> restore and failover drills must finish within it
monthly_budget_usd  = 40      # -> AWS Budget in terraform/bootstrap
db_engine           = "mysql" # self-hosted MySQL primary + replica on EC2
clickhouse_required = true
cluster_type        = "k3s-on-autoscaled-vms"
hpa_cpu_target      = 70

password_min_length     = 14
password_require_symbol = false

alert_cpu_pct         = 70
alert_5xx_per_min     = 20
backup_retention_days = 30

# Sizing: free-tier instance types only (AWS Free plan).
k3s_server_instance_type = "t3.small"
k3s_agent_instance_type  = "t3.small"
mysql_instance_type      = "t3.micro"
clickhouse_instance_type = "t3.small"
agent_min_size           = 2
agent_max_size           = 4
agent_cpu_target         = 60
