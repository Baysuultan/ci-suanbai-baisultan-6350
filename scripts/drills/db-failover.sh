#!/bin/bash
# DB failover drill (RTO 30 min, RPO 1 h):
#   1. record items count + GTID position, start probing the site
#   2. stop MySQL on the primary (simulated failure)
#   3. promote the replica (stop replication, read_only OFF, persisted)
#   4. point the app to the replica (ConfigMap DB_URL) and restart the pods
#   5. print downtime and data loss
# Afterwards the old primary is stale: rebuild it with `terraform apply -replace`
# of both MySQL instances, or follow docs/RUNBOOK.ru.md "failback".
source "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"
PRIMARY_IP=10.93.20.10
REPLICA_IP=10.93.21.10
URL="$(app_url)"
OUT=/tmp/$PREFIX-failover-probe.txt
fetch_kubeconfig && open_tunnel

before=$(curl -sk "$URL/metrics" | awk '/^items_total/ {print int($2)}')
log "items before: $before"
ssm_run mysql-primary "mysql -Nse 'SELECT @@global.gtid_executed'" | sed 's/^/primary gtid: /'
ssm_run mysql-replica "mysql -e 'SHOW REPLICA STATUS\G' | grep -E 'Running:|Seconds_Behind|Executed_Gtid'"

probe_start "$URL/readyz" "$OUT"
T0=$(date +%s)
log "STEP 1: stopping MySQL on the primary ($PRIMARY_IP)"
ssm_run mysql-primary "systemctl stop mysql && systemctl is-active mysql || true"

log "STEP 2: promoting the replica ($REPLICA_IP)"
ssm_run mysql-replica "mysql -e \"STOP REPLICA; RESET REPLICA ALL; SET PERSIST super_read_only = OFF; SET PERSIST read_only = OFF;\" && mysql -Nse 'SELECT @@hostname, @@read_only, @@super_read_only'"
T1=$(date +%s)

log "STEP 3: switching the app to $REPLICA_IP"
kubectl -n campus patch configmap campus-config --type merge \
  -p "{\"data\":{\"DB_URL\":\"mysql+pymysql://app_rw:\${DB_PASSWORD}@$REPLICA_IP:3306/campus\"}}"
kubectl -n campus rollout restart deploy/campus-app
kubectl -n campus rollout status deploy/campus-app --timeout=300s
until [ "$(curl -sk -o /dev/null -w '%{http_code}' "$URL/readyz")" = "200" ]; do sleep 1; done
T2=$(date +%s)
sleep 5
summary=$(probe_stop "$OUT")

after=$(curl -sk "$URL/metrics" | awk '/^items_total/ {print int($2)}')
cat <<REPORT
===== DB failover drill ($PREFIX) =====
promotion took        : $((T1 - T0)) s
total time to recover : $((T2 - T0)) s   (RTO target 30 min = 1800 s)
items before / after  : $before / $after (data loss: $((before - after)) items; RPO target 1 h)
probe on /readyz      : $summary
REPORT
log "Remember: commit nothing; the ConfigMap in git still points to $PRIMARY_IP (restored on next deploy)."
