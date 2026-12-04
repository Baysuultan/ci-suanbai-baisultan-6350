#!/bin/bash
# Gives you kubectl access to the k3s cluster without exposing the API:
# kubeconfig from SSM + SSM port forwarding to the server's 6443.
#   source scripts/kube-tunnel.sh      # then: kubectl get nodes -L topology.kubernetes.io/zone
#   scripts/kube-tunnel.sh close
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
if [ "${1:-}" = "close" ]; then close_tunnel; exit 0; fi
fetch_kubeconfig
open_tunnel
log "KUBECONFIG=$KUBECONFIG_PATH (export it if you did not source this script)"
kubectl get nodes -L topology.kubernetes.io/zone -o wide
