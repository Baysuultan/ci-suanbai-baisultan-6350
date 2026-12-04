variable "name_prefix" { type = string }
variable "region" { type = string }
variable "account_id" { type = string }
variable "bucket_arn" { type = string }
variable "ecr_repo_arn" { type = string }
variable "log_group_arns" {
  description = "CloudWatch log group ARNs by role: app, mysql, clickhouse, k3s."
  type        = map(string)
}
