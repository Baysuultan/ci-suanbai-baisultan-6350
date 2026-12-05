# CloudWatch: log groups, alarms (variant thresholds), dashboard, saved query.
# Alarms notify the SNS topic created in terraform/bootstrap (email).

locals {
  p       = var.name_prefix
  actions = [var.sns_topic_arn]
}

resource "aws_cloudwatch_log_group" "this" {
  for_each          = toset(["app", "k3s", "mysql", "clickhouse"])
  name              = "/${local.p}/${each.key}"
  retention_in_days = var.log_retention_days
}

# 1. Variant: CPU above alert_cpu_pct on the k3s agents (ASG average).
resource "aws_cloudwatch_metric_alarm" "cpu_high" {
  alarm_name          = "${local.p}-agents-cpu-above-${var.alert_cpu_pct}"
  alarm_description   = "k3s agents average CPU > ${var.alert_cpu_pct}% for 2 minutes (variant alert_cpu_pct)"
  namespace           = "AWS/EC2"
  metric_name         = "CPUUtilization"
  dimensions          = { AutoScalingGroupName = var.asg_name }
  statistic           = "Average"
  period              = 60
  evaluation_periods  = 2
  threshold           = var.alert_cpu_pct
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

# 2. Variant: 5xx above alert_5xx_per_min (target 5xx + ALB-generated 5xx).
resource "aws_cloudwatch_metric_alarm" "http_5xx" {
  alarm_name          = "${local.p}-5xx-above-${var.alert_5xx_per_min}-per-min"
  alarm_description   = "More than ${var.alert_5xx_per_min} HTTP 5xx per minute at the ALB (variant alert_5xx_per_min)"
  evaluation_periods  = 1
  threshold           = var.alert_5xx_per_min
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions

  metric_query {
    id          = "total"
    expression  = "FILL(target, 0) + FILL(elb, 0)"
    label       = "5xx per minute"
    return_data = true
  }
  metric_query {
    id = "target"
    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "HTTPCode_Target_5XX_Count"
      dimensions  = { LoadBalancer = var.alb_arn_suffix }
      stat        = "Sum"
      period      = 60
    }
  }
  metric_query {
    id = "elb"
    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "HTTPCode_ELB_5XX_Count"
      dimensions  = { LoadBalancer = var.alb_arn_suffix }
      stat        = "Sum"
      period      = 60
    }
  }
}

# 3. Unhealthy targets behind the ALB.
resource "aws_cloudwatch_metric_alarm" "unhealthy_targets" {
  alarm_name          = "${local.p}-unhealthy-targets"
  alarm_description   = "At least one k3s agent fails the /readyz health check for 2 minutes"
  namespace           = "AWS/ApplicationELB"
  metric_name         = "UnHealthyHostCount"
  dimensions          = { LoadBalancer = var.alb_arn_suffix, TargetGroup = var.tg_arn_suffix }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 2
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

# 4. p95 latency.
resource "aws_cloudwatch_metric_alarm" "p95_latency" {
  alarm_name          = "${local.p}-p95-latency-above-1s"
  alarm_description   = "ALB target p95 response time > 1 s for 3 minutes"
  namespace           = "AWS/ApplicationELB"
  metric_name         = "TargetResponseTime"
  dimensions          = { LoadBalancer = var.alb_arn_suffix }
  extended_statistic  = "p95"
  period              = 60
  evaluation_periods  = 3
  threshold           = 1
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

# 5. MySQL replication lag (custom metric pushed every minute by the replica).
resource "aws_cloudwatch_metric_alarm" "replica_lag" {
  alarm_name          = "${local.p}-mysql-replica-lag"
  alarm_description   = "MySQL replica lag > ${var.replica_lag_seconds}s or replication broken (99999); missing data = no replica reporting"
  namespace           = "${local.p}/MySQL"
  metric_name         = "ReplicaLagSeconds"
  dimensions          = { Cluster = "${local.p}-mysql" }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 5
  datapoints_to_alarm = 3
  threshold           = var.replica_lag_seconds
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

# 6. MySQL data disk usage (CloudWatch agent).
resource "aws_cloudwatch_metric_alarm" "mysql_disk" {
  for_each            = { primary = var.mysql_instance_ids[0], replica = var.mysql_instance_ids[1] }
  alarm_name          = "${local.p}-mysql-${each.key}-disk-above-80"
  alarm_description   = "/var/lib/mysql more than 80% full on the ${each.key}"
  namespace           = "CWAgent"
  metric_name         = "disk_used_percent"
  dimensions          = { InstanceId = each.value, path = "/var/lib/mysql", fstype = "ext4" }
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 80
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

# Saved Logs Insights query: follow one request_id through the app logs.
resource "aws_cloudwatch_query_definition" "request_id" {
  name            = "${local.p}/follow-request-id"
  log_group_names = [aws_cloudwatch_log_group.this["app"].name, aws_cloudwatch_log_group.this["k3s"].name]
  query_string    = <<-EOT
    # Replace the id (from the x-request-id response header) and run.
    fields @timestamp, kubernetes.pod_name, request_id, method, path, status, duration_ms, message
    | filter request_id = "REPLACE_WITH_REQUEST_ID" or @message like "REPLACE_WITH_REQUEST_ID"
    | sort @timestamp asc
  EOT
}

resource "aws_cloudwatch_query_definition" "errors" {
  name            = "${local.p}/app-5xx-and-errors"
  log_group_names = [aws_cloudwatch_log_group.this["app"].name]
  query_string    = <<-EOT
    fields @timestamp, kubernetes.pod_name, request_id, path, status, level, message
    | filter status >= 500 or level = "ERROR"
    | sort @timestamp desc
    | limit 100
  EOT
}

resource "aws_cloudwatch_dashboard" "main" {
  dashboard_name = "${local.p}-platform"
  dashboard_body = jsonencode({
    widgets = [
      {
        type = "metric", x = 0, y = 0, width = 8, height = 6
        properties = {
          title = "ALB requests / 5xx (per minute)", region = var.region, stat = "Sum", period = 60, view = "timeSeries"
          metrics = [
            ["AWS/ApplicationELB", "RequestCount", "LoadBalancer", var.alb_arn_suffix],
            [".", "HTTPCode_Target_5XX_Count", ".", "."],
            [".", "HTTPCode_ELB_5XX_Count", ".", "."],
          ]
          annotations = { horizontal = [{ label = "5xx alarm", value = var.alert_5xx_per_min }] }
        }
      },
      {
        type = "metric", x = 8, y = 0, width = 8, height = 6
        properties = {
          title = "ALB latency p50 / p95 (s)", region = var.region, period = 60, view = "timeSeries"
          metrics = [
            ["AWS/ApplicationELB", "TargetResponseTime", "LoadBalancer", var.alb_arn_suffix, { stat = "p50" }],
            ["...", { stat = "p95" }],
          ]
        }
      },
      {
        type = "metric", x = 16, y = 0, width = 8, height = 6
        properties = {
          title = "Healthy / unhealthy targets", region = var.region, stat = "Maximum", period = 60, view = "timeSeries"
          metrics = [
            ["AWS/ApplicationELB", "HealthyHostCount", "TargetGroup", var.tg_arn_suffix, "LoadBalancer", var.alb_arn_suffix],
            [".", "UnHealthyHostCount", ".", ".", ".", "."],
          ]
        }
      },
      {
        type = "metric", x = 0, y = 6, width = 8, height = 6
        properties = {
          title = "k3s agents CPU % (ASG avg)", region = var.region, stat = "Average", period = 60, view = "timeSeries"
          metrics = [
            ["AWS/EC2", "CPUUtilization", "AutoScalingGroupName", var.asg_name],
            [".", ".", "InstanceId", var.k3s_server_id, { label = "k3s server" }],
          ]
          annotations = { horizontal = [{ label = "CPU alarm", value = var.alert_cpu_pct }] }
        }
      },
      {
        type = "metric", x = 8, y = 6, width = 8, height = 6
        properties = {
          title = "Node memory used % (CloudWatch agent)", region = var.region, period = 60, view = "timeSeries"
          metrics = [
            [{ expression = "SEARCH('{CWAgent,InstanceId} MetricName=\"mem_used_percent\"', 'Average', 60)", id = "mem" }],
          ]
        }
      },
      {
        type = "metric", x = 16, y = 6, width = 8, height = 6
        properties = {
          title = "ASG agents: desired / in service", region = var.region, stat = "Maximum", period = 60, view = "timeSeries"
          metrics = [
            ["AWS/AutoScaling", "GroupDesiredCapacity", "AutoScalingGroupName", var.asg_name],
            [".", "GroupInServiceInstances", ".", "."],
          ]
        }
      },
      {
        type = "metric", x = 0, y = 12, width = 8, height = 6
        properties = {
          title   = "MySQL replica lag (s)", region = var.region, stat = "Maximum", period = 60, view = "timeSeries"
          metrics = [["${local.p}/MySQL", "ReplicaLagSeconds", "Cluster", "${local.p}-mysql"]]
        }
      },
      {
        type = "metric", x = 8, y = 12, width = 8, height = 6
        properties = {
          title = "DB tier CPU %", region = var.region, stat = "Average", period = 300, view = "timeSeries"
          metrics = concat(
            [for i, id in var.mysql_instance_ids : ["AWS/EC2", "CPUUtilization", "InstanceId", id, { label = i == 0 ? "mysql primary" : "mysql replica" }]],
            var.clickhouse_id == "" ? [] : [["AWS/EC2", "CPUUtilization", "InstanceId", var.clickhouse_id, { label = "clickhouse" }]],
          )
        }
      },
      {
        type = "metric", x = 16, y = 12, width = 8, height = 6
        properties = {
          title = "Disk used % (/var/lib/mysql, /)", region = var.region, period = 300, view = "timeSeries"
          metrics = [
            [{ expression = "SEARCH('{CWAgent,InstanceId,path,fstype} MetricName=\"disk_used_percent\"', 'Maximum', 300)", id = "disk" }],
          ]
        }
      },
      {
        type = "alarm", x = 0, y = 18, width = 24, height = 4
        properties = {
          title = "Alarms"
          alarms = concat(
            [
              aws_cloudwatch_metric_alarm.cpu_high.arn,
              aws_cloudwatch_metric_alarm.http_5xx.arn,
              aws_cloudwatch_metric_alarm.unhealthy_targets.arn,
              aws_cloudwatch_metric_alarm.p95_latency.arn,
              aws_cloudwatch_metric_alarm.replica_lag.arn,
            ],
            [for a in aws_cloudwatch_metric_alarm.mysql_disk : a.arn],
          )
        }
      },
    ]
  })
}
