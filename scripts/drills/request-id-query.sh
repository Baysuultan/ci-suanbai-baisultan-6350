#!/bin/bash
# Evidence for report section 12: send one request with a known request id and
# follow it in CloudWatch Logs Insights (same query as the saved
# "<prefix>/follow-request-id" query definition).
source "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"
URL="$(app_url)"
RID="demo$(date +%H%M%S)"
log "request with x-request-id: $RID"
curl -sk -D - -o /dev/null -H "x-request-id: $RID" "$URL/api/items?limit=1" | grep -i -E "^HTTP|x-request-id"
log "waiting 60 s for Fluent Bit to ship the log line"
sleep 60
Q="fields @timestamp, kubernetes.pod_name, request_id, method, path, status, duration_ms
| filter request_id = \"$RID\" or @message like \"$RID\" | sort @timestamp asc"
QID=$(aws logs start-query --log-group-names "/$PREFIX/app" \
  --start-time $(( $(date +%s) - 900 )) --end-time $(( $(date +%s) + 60 )) \
  --query-string "$Q" --query queryId --output text)
until [ "$(aws logs get-query-results --query-id "$QID" --query status --output text)" = "Complete" ]; do sleep 2; done
aws logs get-query-results --query-id "$QID" --query 'results[*][?field!=`@ptr`].[field,value]' --output text
log "Console: CloudWatch > Logs Insights > Saved queries > $PREFIX/follow-request-id, replace the id with $RID"
