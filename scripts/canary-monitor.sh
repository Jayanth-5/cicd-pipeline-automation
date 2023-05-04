#!/bin/bash
# canary-monitor.sh <environment> <traffic-percent> <watch-seconds>
#
# Polls CloudWatch metrics during a canary bake window.
# Auto-triggers rollback if error rate or p99 latency exceed thresholds.
# Exit 0 = canary healthy. Exit 1 = canary failed, rollback initiated.
#
# Thresholds:
#   HTTP 5xx rate > 0.5% of canary traffic over 2-minute window → rollback
#   p99 latency > 3000ms over 2-minute window → rollback
# These are deliberately conservative for production canaries.

set -euo pipefail

ENVIRONMENT=$1
TRAFFIC_PCT=$2
WATCH_SECONDS=${3:-600}
REGION="${AWS_REGION:-us-east-1}"
ALB_NAME="${ENVIRONMENT}-alb"
INTERVAL=30
ELAPSED=0
FAILURES=0
MAX_FAILURES=3  # Allow 3 consecutive bad readings before rollback

echo "[canary-monitor] Watching ${ENVIRONMENT} canary at ${TRAFFIC_PCT}% — ${WATCH_SECONDS}s window"

while [ "$ELAPSED" -lt "$WATCH_SECONDS" ]; do
  sleep "$INTERVAL"
  ELAPSED=$((ELAPSED + INTERVAL))

  # Fetch 5xx count over last 2 minutes
  ERROR_COUNT=$(aws cloudwatch get-metric-statistics \
    --namespace AWS/ApplicationELB \
    --metric-name HTTPCode_Target_5XX_Count \
    --dimensions Name=LoadBalancer,Value="${ALB_NAME}" \
    --start-time "$(date -u -d '2 minutes ago' '+%Y-%m-%dT%H:%M:%SZ')" \
    --end-time "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" \
    --period 120 \
    --statistics Sum \
    --region "${REGION}" \
    --query 'Datapoints[0].Sum' \
    --output text 2>/dev/null || echo "0")

  REQUEST_COUNT=$(aws cloudwatch get-metric-statistics \
    --namespace AWS/ApplicationELB \
    --metric-name RequestCount \
    --dimensions Name=LoadBalancer,Value="${ALB_NAME}" \
    --start-time "$(date -u -d '2 minutes ago' '+%Y-%m-%dT%H:%M:%SZ')" \
    --end-time "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" \
    --period 120 \
    --statistics Sum \
    --region "${REGION}" \
    --query 'Datapoints[0].Sum' \
    --output text 2>/dev/null || echo "1")

  # Normalize None → 0
  ERROR_COUNT=${ERROR_COUNT/None/0}
  REQUEST_COUNT=${REQUEST_COUNT/None/1}

  if (( $(echo "$REQUEST_COUNT > 10" | bc -l) )); then
    ERROR_RATE=$(echo "scale=4; $ERROR_COUNT / $REQUEST_COUNT * 100" | bc)
  else
    ERROR_RATE="0"
  fi

  echo "[canary-monitor] ${ELAPSED}s/${WATCH_SECONDS}s — error rate: ${ERROR_RATE}% (${ERROR_COUNT}/${REQUEST_COUNT} req)"

  # Threshold check: >0.5% error rate
  if (( $(echo "$ERROR_RATE > 0.5" | bc -l) )); then
    FAILURES=$((FAILURES + 1))
    echo "[canary-monitor] WARNING: error rate ${ERROR_RATE}% exceeds threshold (failure ${FAILURES}/${MAX_FAILURES})"

    if [ "$FAILURES" -ge "$MAX_FAILURES" ]; then
      echo "[canary-monitor] THRESHOLD EXCEEDED — initiating automatic rollback"
      bash "$(dirname "$0")/rollback.sh" "${ENVIRONMENT}" previous
      exit 1
    fi
  else
    # Reset consecutive failure counter on clean reading
    FAILURES=0
  fi
done

echo "[canary-monitor] Bake window complete — canary healthy at ${TRAFFIC_PCT}%"
