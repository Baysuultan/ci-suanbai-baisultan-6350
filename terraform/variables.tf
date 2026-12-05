# ---------------------------------------------------------------------------
# Personal variant. The values live in terraform.tfvars (no secrets there).
# Validations make a typo in the variant fail at plan time.
# ---------------------------------------------------------------------------

variable "name_prefix" {
  description = "Resource name prefix from the variant; also the Project tag on every resource."
  type        = string
  validation {
    condition     = can(regex("^ci-[a-z]+-[a-z]+-[0-9]{4}$", var.name_prefix))
    error_message = "name_prefix must look like ci-<surname>-<name>-<4 digits>."
  }
}

variable "theme" {
  description = "Variant theme, shown as APP_NAME."
  type        = string
}

variable "region" {
  description = "AWS region."
  type        = string
  default     = "us-east-1"
}

variable "azs" {
  description = "Two availability zones."
  type        = list(string)
  validation {
    condition     = length(var.azs) == 2
    error_message = "Exactly two availability zones are required."
  }
}

variable "vpc_cidr" {
  description = "VPC CIDR from the variant (/16)."
  type        = string
  validation {
    condition     = can(cidrnetmask(var.vpc_cidr)) && endswith(var.vpc_cidr, "/16")
    error_message = "vpc_cidr must be a /16."
  }
}

variable "traffic_pattern" {
  description = "steady | spiky | scheduled-peaks. Drives the scaling policy."
  type        = string
  validation {
    condition     = contains(["steady", "spiky", "scheduled-peaks"], var.traffic_pattern)
    error_message = "traffic_pattern must be steady, spiky or scheduled-peaks."
  }
}

variable "rpo_minutes" {
  description = "Recovery point objective in minutes; the snapshot and dump schedule must be <= this."
  type        = number
}

variable "rto_minutes" {
  description = "Recovery time objective in minutes (documented and measured in the drills)."
  type        = number
}

variable "monthly_budget_usd" {
  description = "Monthly budget cap in USD (the AWS Budget itself lives in terraform/bootstrap)."
  type        = number
}

variable "db_engine" {
  description = "Self-hosted database engine."
  type        = string
  validation {
    condition     = var.db_engine == "mysql"
    error_message = "This platform implements the mysql variant only."
  }
}

variable "clickhouse_required" {
  description = "Whether a self-hosted ClickHouse node is created."
  type        = bool
}

variable "cluster_type" {
  description = "Kubernetes cluster type from the variant."
  type        = string
  validation {
    condition     = var.cluster_type == "k3s-on-autoscaled-vms"
    error_message = "This platform implements k3s-on-autoscaled-vms."
  }
}

variable "hpa_cpu_target" {
  description = "HPA CPU target (%). Used in k8s/hpa.yaml; checked by CI against this value."
  type        = number
}

variable "password_min_length" {
  description = "Password policy: minimum length (DB validate_password, app checker, CI test)."
  type        = number
}

variable "password_require_symbol" {
  description = "Password policy: is a symbol required?"
  type        = bool
}

variable "alert_cpu_pct" {
  description = "CPU alarm threshold (%)."
  type        = number
}

variable "alert_5xx_per_min" {
  description = "5xx alarm threshold (errors per minute)."
  type        = number
}

variable "backup_retention_days" {
  description = "Retention for EBS snapshots and logical backups."
  type        = number
}

# ---------------------------------------------------------------------------
# Sizing (AWS Free plan allows only free-tier instance types: t3.micro/small...)
# ---------------------------------------------------------------------------

variable "k3s_server_instance_type" {
  type    = string
  default = "t3.small"
}

variable "k3s_agent_instance_type" {
  type    = string
  default = "t3.small"
}

variable "mysql_instance_type" {
  type    = string
  default = "t3.micro"
}

variable "clickhouse_instance_type" {
  type    = string
  default = "t3.small"
}

variable "agent_min_size" {
  type    = number
  default = 2
}

variable "agent_max_size" {
  type    = number
  default = 4
}

variable "agent_cpu_target" {
  description = "ASG target-tracking CPU target; a bit below alert_cpu_pct so nodes scale before the alarm fires."
  type        = number
  default     = 60
}

variable "mysql_data_volume_gb" {
  type    = number
  default = 10
}

variable "k3s_channel" {
  description = "k3s release channel (or pin a version with k3s_version)."
  type        = string
  default     = "stable"
}

variable "k3s_version" {
  description = "Optional exact k3s version, e.g. v1.33.5+k3s1. Empty = latest in k3s_channel."
  type        = string
  default     = ""
}

variable "ecr_credential_provider_version" {
  description = "Version of the kubelet ECR credential provider (kubernetes/cloud-provider-aws)."
  type        = string
  default     = "v1.31.0"
}
