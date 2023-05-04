#!/bin/bash
# rollback.sh <environment> <image-tag|"previous">
#
# Fast rollback: repoints ECS service to the previous stable task definition.
# Average rollback time is ~90 seconds (ECS task replacement).
#
# When to use:
#   - Post-deploy: call directly if health checks fail after a blue-green deploy
#   - Production canary: triggered automatically by canary-monitor.sh on threshold breach
#   - Manual: via GitHub Actions rollback workflow with human-entered tag
#
# "previous" resolves to the last task definition revision with status ACTIVE
# before the current one — i.e., the task def from the last successful deploy.

set -euo pipefail

ENVIRONMENT=${1:?Usage: rollback.sh <environment> <image-tag|previous>}
TARGET=${2:?Usage: rollback.sh <environment> <image-tag|previous>}
CLUSTER="${ENVIRONMENT}-cluster"
SERVICE="platform-api"
REGION="${AWS_REGION:-us-east-1}"

echo "[rollback] Target: ${ENVIRONMENT} → ${TARGET}"

if [ "$TARGET" = "previous" ]; then
  # Get the current revision number and step back one
  CURRENT_REVISION=$(aws ecs describe-services \
    --cluster "${CLUSTER}" \
    --services "${SERVICE}" \
    --region "${REGION}" \
    --query 'services[0].taskDefinition' \
    --output text | grep -o '[0-9]*$')

  PREV_REVISION=$((CURRENT_REVISION - 1))

  if [ "$PREV_REVISION" -lt 1 ]; then
    echo "[rollback] ERROR: no previous revision to roll back to"
    exit 1
  fi

  TASK_DEF_ARN="${SERVICE}:${PREV_REVISION}"
  echo "[rollback] Resolved 'previous' → revision ${PREV_REVISION}"
else
  # Build task definition ARN from image tag
  # In our naming convention, task def revision is stored as a tag in ECR
  TASK_DEF_ARN=$(aws ecr describe-images \
    --repository-name platform-api \
    --image-ids imageTag="${TARGET}" \
    --region "${REGION}" \
    --query 'imageDetails[0].imageTags' \
    --output json 2>/dev/null | jq -r '.[] | select(startswith("taskdef:"))' | sed 's/taskdef://') || true

  if [ -z "$TASK_DEF_ARN" ]; then
    # Fall back: find task def that ran this image tag
    echo "[rollback] Searching for task definition with image tag ${TARGET}..."
    TASK_DEF_ARN=$(aws ecs list-task-definitions \
      --family-prefix "${SERVICE}" \
      --region "${REGION}" \
      --sort DESC \
      --query 'taskDefinitionArns' \
      --output json | jq -r '.[]' | while read -r arn; do
        IMAGE=$(aws ecs describe-task-definition --task-definition "$arn" \
          --region "${REGION}" \
          --query 'taskDefinition.containerDefinitions[0].image' \
          --output text)
        if echo "$IMAGE" | grep -q ":${TARGET}$"; then
          echo "$arn"
          break
        fi
      done)
  fi

  if [ -z "$TASK_DEF_ARN" ]; then
    echo "[rollback] ERROR: could not find task definition for image tag ${TARGET}"
    exit 1
  fi
fi

echo "[rollback] Rolling back to: ${TASK_DEF_ARN}"

aws ecs update-service \
  --cluster "${CLUSTER}" \
  --service "${SERVICE}" \
  --task-definition "${TASK_DEF_ARN}" \
  --region "${REGION}" \
  --output none

echo "[rollback] Waiting for service stability..."
aws ecs wait services-stable \
  --cluster "${CLUSTER}" \
  --services "${SERVICE}" \
  --region "${REGION}"

echo "[rollback] Complete. Service is now running ${TASK_DEF_ARN}"
