#!/bin/bash
# Used by CI (and by hand): deploy IMAGE to the cluster and wait for readiness.
# Fails (and rolls back) if the new pods do not become Ready.
#   scripts/ci/deploy.sh <image>          deploy
#   scripts/ci/deploy.sh --rollback [rev] kubectl rollout undo
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$ROOT/scripts/lib.sh"
TIMEOUT="${ROLLOUT_TIMEOUT:-240s}"

fetch_kubeconfig
open_tunnel
trap close_tunnel EXIT

sync_secret() {
  # Secret values go from SSM straight into the cluster; never printed, never on disk unencrypted for long.
  local dir
  dir=$(mktemp -d) && chmod 700 "$dir"
  for name in db_password secret_key clickhouse_url; do
    (umask 077 && aws ssm get-parameter --with-decryption --name "/$PREFIX/app/$name" \
      --query Parameter.Value --output text > "$dir/$name")
  done
  kubectl create namespace campus --dry-run=client -o yaml | kubectl apply -f -
  kubectl -n campus create secret generic campus-secrets --from-file="$dir/db_password" \
    --from-file="$dir/secret_key" --from-file="$dir/clickhouse_url" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  rm -rf "$dir"
  log "secret campus/campus-secrets synced from SSM"
}

if [ "${1:-}" = "--rollback" ]; then
  if [ -n "${2:-}" ]; then kubectl -n campus rollout undo deploy/campus-app --to-revision="$2"
  else kubectl -n campus rollout undo deploy/campus-app; fi
  kubectl -n campus rollout status deploy/campus-app --timeout="$TIMEOUT"
  kubectl -n campus rollout history deploy/campus-app
  exit 0
fi

IMAGE="${1:?usage: deploy.sh <image>}"
sync_secret
WORK=$(mktemp -d)
cp -r "$ROOT/k8s/app/." "$WORK/"
(cd "$WORK" && \
  sed -i "s#^  - name: campus-app\$#  - name: campus-app\n    newName: ${IMAGE%:*}\n    newTag: ${IMAGE##*:}#" kustomization.yaml)
kubectl apply -k "$WORK"
kubectl -n campus annotate deploy/campus-app kubernetes.io/change-cause="deploy ${IMAGE##*:} $(date -u +%FT%TZ)" --overwrite
if ! kubectl -n campus rollout status deploy/campus-app --timeout="$TIMEOUT"; then
  log "rollout did not become ready: rolling back"
  kubectl -n campus describe pods -l app=campus-app | tail -40 || true
  kubectl -n campus rollout undo deploy/campus-app
  kubectl -n campus rollout status deploy/campus-app --timeout="$TIMEOUT" || true
  exit 1
fi
kubectl -n campus rollout history deploy/campus-app | tail -5
kubectl -n campus get pods -o wide
