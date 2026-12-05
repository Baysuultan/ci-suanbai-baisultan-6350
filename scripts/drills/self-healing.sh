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
log "terminating agent $VICTIM (desired capacity unchanged -> ASG launches a replacement)"
aws autoscaling terminate-instance-in-auto-scaling-group --instance-id "$VICTIM" --no-should-decrement-desired-capacity
for _ in $(seq 1 40); do
  sleep 15
  aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG" \
    --query 'AutoScalingGroups[0].Instances[].[InstanceId,AvailabilityZone,LifecycleState,HealthStatus]' --output text
  READY=$(kubectl get nodes --no-headers | grep -cw Ready || true)
  log "Ready nodes: $READY"
  [ "$READY" -ge 3 ] && kubectl get nodes --no-headers | grep -q NotReady && break
done
kubectl get nodes -L topology.kubernetes.io/zone
log "delete the dead node object with: kubectl delete node <NotReady node>"
log "user-visible impact: $(probe_stop "$OUT")"
