#!/bin/bash
# Zone-failure drill: take every k3s agent in one zone out (cordon + drain),
# optionally remove that zone's subnet from the ASG, and measure what users see.
#   scripts/drills/zone-drill.sh [us-east-1b] [--remove-subnet]
# Undo: kubectl uncordon <nodes>; terraform apply (restores the ASG subnets).
source "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"
ZONE="${1:-us-east-1b}"
URL="$(app_url)"
OUT=/tmp/$PREFIX-zone-probe.txt
fetch_kubeconfig && open_tunnel

kubectl get nodes -L topology.kubernetes.io/zone
kubectl -n campus get pods -o wide
probe_start "$URL/" "$OUT"
NODES=$(kubectl get nodes -l "topology.kubernetes.io/zone=$ZONE,!node-role.campus/control-plane" -o name)
log "draining zone $ZONE: $NODES"
for n in $NODES; do kubectl cordon "$n"; done
for n in $NODES; do kubectl drain "$n" --ignore-daemonsets --delete-emptydir-data --timeout=180s; done

if [ "${2:-}" = "--remove-subnet" ]; then
  ASG="$PREFIX-k3s-agents-asg"
  KEEP=$(aws ec2 describe-subnets --filters "Name=tag:Tier,Values=app" "Name=tag:Project,Values=$PREFIX" \
    --query "Subnets[?AvailabilityZone!='$ZONE'].SubnetId" --output text | tr '\t' ',')
  log "ASG $ASG now only in $KEEP"
  aws autoscaling update-auto-scaling-group --auto-scaling-group-name "$ASG" --vpc-zone-identifier "$KEEP"
fi

sleep 30
kubectl -n campus get pods -o wide
kubectl get nodes -L topology.kubernetes.io/zone
log "user-visible impact while draining: $(probe_stop "$OUT")"
log "restore with: kubectl uncordon $(echo "$NODES" | tr '\n' ' ') && (cd terraform && terraform apply)"
