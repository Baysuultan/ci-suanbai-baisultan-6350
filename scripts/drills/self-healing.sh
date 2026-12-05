#!/bin/bash
# Self-healing demo: delete an app pod, then terminate one agent VM, while
# probing the site through the ALB. Kubernetes replaces the pod; the ASG
# replaces the VM, which joins the cluster by itself.
source "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"
URL="$(app_url)"
OUT=/tmp/$PREFIX-heal-probe.txt
ASG="$PREFIX-k3s-agents-asg"
fetch_kubeconfig && open_tunnel
probe_start "$URL/" "$OUT"

POD=$(kubectl -n campus get pods -l app=campus-app -o jsonpath='{.items[0].metadata.name}')
log "deleting pod $POD"
kubectl -n campus delete pod "$POD" --wait=false
kubectl -n campus wait --for=condition=Ready pods -l app=campus-app --timeout=120s
kubectl -n campus get pods -o wide

VICTIM=$(aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG" \
  --query 'AutoScalingGroups[0].Instances[0].InstanceId' --output text)
VICTIM_NODE="ip-$(aws ec2 describe-instances --instance-ids "$VICTIM" --query 'Reservations[0].Instances[0].PrivateIpAddress' --output text | tr . -)"
log "terminating agent $VICTIM (desired capacity unchanged -> ASG launches a replacement)"
aws autoscaling terminate-instance-in-auto-scaling-group --instance-id "$VICTIM" --no-should-decrement-desired-capacity
T0=$(date +%s)
for _ in $(seq 1 40); do
  sleep 15
  INST=$(aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG" \
    --query 'AutoScalingGroups[0].Instances[].[InstanceId,AvailabilityZone,LifecycleState]' --output text)
  echo "$INST"
  READY=$(kubectl get nodes --no-headers | awk -v v="$VICTIM_NODE" '$2 == "Ready" && $1 != v' | wc -l)
  INSERVICE=$(echo "$INST" | grep -v "$VICTIM" | grep -c InService || true)
  log "ASG InService (without the victim): $INSERVICE, Ready nodes (without $VICTIM_NODE): $READY"
  [ "$INSERVICE" -ge 2 ] && [ "$READY" -ge 3 ] && break
done
log "replacement agent Ready after $(( $(date +%s) - T0 )) s"
# The terminated VM leaves a NotReady node object behind; remove it.
kubectl delete node "$VICTIM_NODE" --ignore-not-found
kubectl get nodes -L topology.kubernetes.io/zone
kubectl -n campus get pods -o wide
log "user-visible impact: $(probe_stop "$OUT")"
