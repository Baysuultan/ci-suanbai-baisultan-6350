#!/bin/bash
# Evidence for report section 4: services run as non-root, open ports, no SSH,
# automatic security updates. Runs read-only commands on each VM through SSM.
source "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"
for vm in mysql-primary clickhouse k3s-server; do
  log "== $PREFIX-$vm =="
  ssm_run "$vm" '
echo "--- listening ports (ss -tulpn)"; ss -tulpn | grep LISTEN
echo "--- service users"; ps -eo user:12,comm | grep -E "mysqld|clickhouse|k3s|amazon-ssm|cloudwatch" | sort -u
echo "--- ssh"; systemctl is-active ssh 2>/dev/null || echo "ssh: inactive"; systemctl is-enabled ssh 2>/dev/null || true
echo "--- automatic updates"; systemctl is-active unattended-upgrades; grep -h "Unattended-Upgrade \"1\"" /etc/apt/apt.conf.d/20auto-upgrades
echo "--- IMDSv2"; curl -s -o /dev/null -w "IMDSv1 without token: HTTP %{http_code}\n" http://169.254.169.254/latest/meta-data/
for s in mysql clickhouse-server k3s; do systemctl is-active --quiet $s 2>/dev/null && systemctl status $s --no-pager | head -5; done
' || true
done
