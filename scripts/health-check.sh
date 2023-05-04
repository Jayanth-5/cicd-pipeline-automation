#!/bin/bash
# health-check.sh <base-url> <max-attempts> <interval-seconds>
#
# Polls the /health endpoint with exponential-ish backoff.
# Returns 0 when health check passes, 1 after max-attempts failures.
# Used post-deploy in CI and by the canary monitor as a first check.

set -euo pipefail

BASE_URL=${1:?Usage: health-check.sh <base-url> <max-attempts> <interval-seconds>}
MAX_ATTEMPTS=${2:-15}
INTERVAL=${3:-10}
HEALTH_ENDPOINT="${BASE_URL%/}/health"
ATTEMPT=0

echo "[health-check] ${HEALTH_ENDPOINT} — max ${MAX_ATTEMPTS} attempts at ${INTERVAL}s intervals"

until [ "$ATTEMPT" -ge "$MAX_ATTEMPTS" ]; do
  ATTEMPT=$((ATTEMPT + 1))

  RESPONSE=$(curl -sf --max-time 5 \
    -w '\n{"http_code":"%{http_code}","time_total":"%{time_total}"}' \
    "${HEALTH_ENDPOINT}" 2>/dev/null) || true

  HTTP_CODE=$(echo "$RESPONSE" | tail -1 | python3 -c "import sys,json; print(json.load(sys.stdin)['http_code'])" 2>/dev/null || echo "000")
  TIME_TOTAL=$(echo "$RESPONSE" | tail -1 | python3 -c "import sys,json; print(json.load(sys.stdin)['time_total'])" 2>/dev/null || echo "0")

  if [ "$HTTP_CODE" = "200" ]; then
    echo "[health-check] PASS (attempt ${ATTEMPT}/${MAX_ATTEMPTS}) — ${HTTP_CODE} in ${TIME_TOTAL}s"
    exit 0
  fi

  echo "[health-check] attempt ${ATTEMPT}/${MAX_ATTEMPTS} — got ${HTTP_CODE:-no response}, waiting ${INTERVAL}s..."
  sleep "$INTERVAL"
done

echo "[health-check] FAILED after ${MAX_ATTEMPTS} attempts"
exit 1
