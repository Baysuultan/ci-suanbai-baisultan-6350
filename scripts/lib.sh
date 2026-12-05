#!/bin/bash
# Shared helpers for the operator scripts. Needs: aws CLI v2 with credentials
# for the account, the Session Manager plugin, jq, kubectl.
set -euo pipefail
PREFIX="${PREFIX:-ci-suanbai-baisultan-6350}"
export AWS_REGION="${AWS_REGION:-us-east-1}"
export AWS_DEFAULT_REGION="$AWS_REGION"
KUBECONFIG_PATH="${KUBECONFIG_PATH:-$HOME/.kube/$PREFIX.yaml}"

log() { printf '[%s] %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; }

# instance_id <Name tag suffix>, e.g. k3s-server, mysql-primary, clickhouse
instance_id() {
  aws ec2 describe-instances \
    --filters "Name=tag:Name,Values=$PREFIX-$1" "Name=instance-state-name,Values=running" \
    --query 'Reservations[].Instances[].InstanceId' --output text | awk '{print $1}'
}

# ssm_run <Name tag suffix> <shell command...>: runs as root through SSM, prints stdout/stderr.
ssm_run() {
  local target="$1"; shift
  local id cmd_id status script
  id=$(instance_id "$target")
  [ -n "$id" ] || { log "no running instance $PREFIX-$target"; return 1; }
  # AWS-RunShellScript runs commands with /bin/sh (dash on Ubuntu), which has no
  # pipefail. Ship the script base64-encoded and run it with bash as root.
  script=$(printf 'export HOME=/root\n%s\n' "$*" | base64 -w0)
  cmd_id=$(aws ssm send-command --instance-ids "$id" --document-name AWS-RunShellScript \
    --comment "$PREFIX $target" \
    --parameters "$(jq -n --arg c "echo $script | base64 -d | bash" '{commands: [$c]}')" \
    --query Command.CommandId --output text)
  while :; do
    status=$(aws ssm get-command-invocation --command-id "$cmd_id" --instance-id "$id" \
      --query Status --output text 2>/dev/null || echo Pending)
    case "$status" in Pending | InProgress | Delayed) sleep 2 ;; *) break ;; esac
  done
  aws ssm get-command-invocation --command-id "$cmd_id" --instance-id "$id" \
    --query '[StandardOutputContent, StandardErrorContent]' --output text
  [ "$status" = "Success" ]
}

# Writes the k3s kubeconfig from SSM to $KUBECONFIG_PATH (0600).
fetch_kubeconfig() {
  mkdir -p "$(dirname "$KUBECONFIG_PATH")"
  (umask 077 && aws ssm get-parameter --with-decryption --name "/$PREFIX/k3s/kubeconfig" \
    --query Parameter.Value --output text > "$KUBECONFIG_PATH")
  export KUBECONFIG="$KUBECONFIG_PATH"
}

# Opens an SSM port-forward 127.0.0.1:6443 -> k3s server:6443 in the background.
open_tunnel() {
  local id
  id=$(instance_id k3s-server)
  [ -n "$id" ] || { log "k3s server not running"; return 1; }
  if ! nc -z 127.0.0.1 6443 2>/dev/null; then
    log "opening SSM port forward to $id:6443"
    aws ssm start-session --target "$id" --document-name AWS-StartPortForwardingSession \
      --parameters '{"portNumber":["6443"],"localPortNumber":["6443"]}' >/tmp/"$PREFIX"-tunnel.log 2>&1 &
    echo $! >/tmp/"$PREFIX"-tunnel.pid
    for _ in $(seq 1 30); do nc -z 127.0.0.1 6443 2>/dev/null && break; sleep 1; done
  fi
  nc -z 127.0.0.1 6443 || { log "tunnel failed, see /tmp/$PREFIX-tunnel.log"; return 1; }
}

close_tunnel() {
  [ -f /tmp/"$PREFIX"-tunnel.pid ] && kill "$(cat /tmp/"$PREFIX"-tunnel.pid)" 2>/dev/null || true
  rm -f /tmp/"$PREFIX"-tunnel.pid
}

app_url() { echo "https://$(aws elbv2 describe-load-balancers --names "$PREFIX-alb" --query 'LoadBalancers[0].DNSName' --output text)"; }

# probe_start <url> <outfile>: 5 requests/s in the background, one "epoch status" line each.
probe_start() {
  local url="$1" out="$2"
  : > "$out"
  ( while :; do
      printf '%s %s\n' "$(date +%s.%N | cut -c1-14)" "$(curl -sk -o /dev/null -m 3 -w '%{http_code}' "$url" || echo 000)" >> "$out"
      sleep 0.2
    done ) &
  echo $! > "$out.pid"
}

# probe_stop <outfile>: stops the loop and prints a summary (total, failed, longest outage).
probe_stop() {
  local out="$1"
  kill "$(cat "$out.pid")" 2>/dev/null || true
  rm -f "$out.pid"
  awk '{ n++; if ($2 != "200") { f++; if (!s) s = $1; e = $1 } else if (s) { d = e - s; if (d > m) m = d; s = 0 } }
       END { if (s) { d = e - s; if (d > m) m = d }
             printf "requests=%d failed=%d (%.2f%%) longest_outage=%.1fs\n", n, f, (n ? 100 * f / n : 0), m }' "$out"
}
