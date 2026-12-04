#!/bin/bash
# Restore test: take the newest logical backup from S3, restore it into a
# fresh database campus_restore_test on the current primary, compare row
# counts with the live database and print how long it took (RTO 30 min).
source "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"
TARGET="${1:-mysql-primary}"
BUCKET="$PREFIX-files"
ssm_run "$TARGET" "$(cat <<CMD
set -euo pipefail
export AWS_DEFAULT_REGION=$AWS_REGION
# take a fresh backup first so the comparison is meaningful
sudo -u mysqlbackup HOME=/tmp /usr/local/bin/mysql-backup.sh $BUCKET
KEY=\$(aws s3api list-objects-v2 --bucket $BUCKET --prefix backups/mysql/ --query 'sort_by(Contents,&LastModified)[-1].Key' --output text)
echo "restoring s3://$BUCKET/\$KEY"
START=\$(date +%s.%N)
mysql -e 'SET sql_log_bin=0; DROP DATABASE IF EXISTS campus_restore_test; CREATE DATABASE campus_restore_test;'
aws s3 cp "s3://$BUCKET/\$KEY" - | gunzip | mysql --init-command='SET sql_log_bin=0' campus_restore_test
END=\$(date +%s.%N)
echo "live items     : \$(mysql -Nse 'SELECT COUNT(*) FROM campus.items')"
echo "restored items : \$(mysql -Nse 'SELECT COUNT(*) FROM campus_restore_test.items')"
echo "restore time   : \$(awk -v s=\$START -v e=\$END 'BEGIN { printf "%.1f", e - s }') s (RTO target 1800 s)"
mysql -e 'SET sql_log_bin=0; DROP DATABASE campus_restore_test;'
aws s3 ls s3://$BUCKET/backups/mysql/ | tail -5
CMD
)"
