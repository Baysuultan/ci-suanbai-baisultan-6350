#!/bin/bash
# Evidence for report section 3: MySQL (3306) and ClickHouse (8123) cannot be
# reached from the internet or from the public tier.
#   1. the DB VMs have no public IP; 3306 on the ALB (the only public endpoint) times out
#   2. a temporary VM in the public subnet (own SG, egress only) tries 3306/8123 -> timeout
#   3. for contrast, the same check from the k3s server (app tier) succeeds
# The temporary VM and its security group are removed at the end.
source "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"
ALB=$(aws elbv2 describe-load-balancers --names "$PREFIX-alb" --query 'LoadBalancers[0].DNSName' --output text)

log "== 1. from the internet =="
aws ec2 describe-instances \
  --filters "Name=tag:Name,Values=$PREFIX-mysql-*,$PREFIX-clickhouse" "Name=instance-state-name,Values=running" \
  --query 'Reservations[].Instances[].[Tags[?Key==`Name`]|[0].Value,PrivateIpAddress,PublicIpAddress||`none`]' --output table
nc -zv -w 5 "$ALB" 3306 2>&1 || echo "3306 on the ALB: not reachable (expected)"

log "== 2. from the public tier =="
VPC=$(aws ec2 describe-vpcs --filters "Name=tag:Name,Values=$PREFIX-vpc" --query 'Vpcs[0].VpcId' --output text)
SUBNET=$(aws ec2 describe-subnets --filters "Name=tag:Name,Values=$PREFIX-public-a" --query 'Subnets[0].SubnetId' --output text)
AMI=$(aws ssm get-parameter --name /aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id --query Parameter.Value --output text)
SG=$(aws ec2 create-security-group --group-name "$PREFIX-public-probe-sg" --description "temporary probe, egress only" \
  --vpc-id "$VPC" --query GroupId --output text)
ID=$(aws ec2 run-instances --image-id "$AMI" --instance-type t3.micro --subnet-id "$SUBNET" \
  --security-group-ids "$SG" --associate-public-ip-address \
  --iam-instance-profile Name="$PREFIX-clickhouse-profile" \
  --metadata-options HttpTokens=required \
  --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=$PREFIX-public-probe},{Key=Project,Value=$PREFIX}]" \
  --query 'Instances[0].InstanceId' --output text)
cleanup() {
  log "removing the probe VM $ID and $SG"
  aws ec2 terminate-instances --instance-ids "$ID" >/dev/null
  aws ec2 wait instance-terminated --instance-ids "$ID"
  aws ec2 delete-security-group --group-id "$SG"
}
trap cleanup EXIT
log "probe $ID in $SUBNET, waiting for SSM (about 1-2 min)"
for _ in $(seq 1 60); do
  [ "$(aws ssm describe-instance-information --filters "Key=InstanceIds,Values=$ID" \
      --query 'InstanceInformationList[0].PingStatus' --output text)" = "Online" ] && break
  sleep 5
done
ssm_run public-probe 'echo "probe IP: $(hostname -I)";
for t in 10.93.20.10:3306 10.93.21.10:3306 10.93.20.20:8123; do
  nc -zv -w 5 ${t%:*} ${t#*:} 2>&1 || echo "$t: NOT reachable from the public tier (expected)"
done' || true

log "== 3. contrast: from the app tier (k3s server) =="
ssm_run k3s-server 'echo "app-tier IP: $(hostname -I | cut -d" " -f1)"; nc -zv -w 5 10.93.20.10 3306 2>&1' || true
