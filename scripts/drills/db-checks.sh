#!/bin/bash
# Evidence for report section 7: replication status, password policy and the
# least-privilege roles (one denied action per limited role).
source "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

log "== replication (replica) =="
ssm_run mysql-replica "mysql -e 'SHOW REPLICA STATUS\G' | grep -E 'Source_Host|Running:|Seconds_Behind_Source|Auto_Position|Last_.*Error:'; mysql -Nse 'SELECT CONCAT(\"read_only=\",@@read_only,\" super_read_only=\",@@super_read_only)'; echo -n 'items on replica: '; mysql -Nse 'SELECT COUNT(*) FROM campus.items'" \
  || log "replica check FAILED (see output above)"

echo -n 'items on primary: '; ssm_run mysql-primary "mysql -Nse 'SELECT COUNT(*) FROM campus.items'" || true

log "== password policy on the primary (variant: length 14, no symbol required) =="
ssm_run mysql-primary "mysql -e \"SHOW VARIABLES LIKE 'validate_password.%'\";
echo '--- weak password (9 chars) must be rejected:';
mysql -e \"CREATE USER 'weak_demo'@'localhost' IDENTIFIED BY 'Short1abc'\" 2>&1 || true;
echo '--- 18 chars, no symbol, must be accepted:';
mysql -e \"SET sql_log_bin=0; CREATE USER 'ok_demo'@'localhost' IDENTIFIED BY 'CampusMapsPoi2026x'; DROP USER 'ok_demo'@'localhost';\" && echo accepted;
mysql -e \"SELECT user, host, plugin FROM mysql.user WHERE user IN ('admin','app_rw','app_ro','repl','mysqlbackup'); SHOW GRANTS FOR 'app_rw'@'10.93.10.0/255.255.254.0'; SHOW GRANTS FOR 'app_ro'@'10.93.10.0/255.255.254.0';\""

log "== denied actions, run from inside the cluster (the roles only accept the app subnets) =="
fetch_kubeconfig && open_tunnel
DIR=$(mktemp -d) && chmod 700 "$DIR"
for u in app_rw app_ro; do
  (umask 077 && aws ssm get-parameter --with-decryption --name "/$PREFIX/db/${u}_password" --query Parameter.Value --output text > "$DIR/$u")
done
kubectl create namespace drills --dry-run=client -o yaml | kubectl apply -f -
kubectl -n drills create secret generic db-check --from-file="$DIR/app_rw" --from-file="$DIR/app_ro" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
rm -rf "$DIR"
kubectl -n drills run db-check --rm -i --restart=Never --image=mysql:8.4 \
  --overrides='{"spec":{"containers":[{"name":"db-check","image":"mysql:8.4","stdin":true,"command":["bash","-c","H=10.93.20.10; echo \"app_rw DROP TABLE:\"; mysql -h$H -uapp_rw -p$(cat /s/app_rw) campus -e \"DROP TABLE items\" 2>&1 | grep -v Warning; echo \"app_rw SELECT on mysql.user:\"; mysql -h$H -uapp_rw -p$(cat /s/app_rw) -e \"SELECT * FROM mysql.user\" 2>&1 | grep -v Warning; echo \"app_ro INSERT:\"; mysql -h$H -uapp_ro -p$(cat /s/app_ro) campus -e \"INSERT INTO items(title,description,created_at) VALUES (\\\"x\\\",\\\"\\\",NOW())\" 2>&1 | grep -v Warning; echo \"app_ro SELECT works:\"; mysql -h$H -uapp_ro -p$(cat /s/app_ro) campus -e \"SELECT COUNT(*) FROM items\" 2>&1 | grep -v Warning"],"volumeMounts":[{"name":"s","mountPath":"/s"}]}],"volumes":[{"name":"s","secret":{"secretName":"db-check"}}]}}' || true
kubectl -n drills delete secret db-check

log "== the same policy in the app: POST /api/admin/check-password =="
URL="$(app_url)"
for pw in Short1abc campusmapspoi2026 CampusMapsPoi2026x; do
  printf '%-20s -> ' "$pw"
  curl -sk -X POST "$URL/api/admin/check-password" -H 'content-type: application/json' -d "{\"password\":\"$pw\"}"
  echo
done
