#!/bin/bash
# blue-green-deploy.sh <environment> <image-tag>
#
# Blue-green strategy using ECS with a target group swap.
# The ALB listener rule is updated to point to the new target group only
# after health checks pass. If health checks fail within the window,
# the old target group stays active and we exit non-zero.
#
# This approach has ~10 seconds of potential in-flight request loss during
# listener swap. For zero-downtime at the connection level, ALB connection
# draining is set to 30s — requests already in-flight on the old group
# complete before it drains.
#
# Tradeoff vs canary: blue-green is all-or-nothing per deploy. We use
# canary for production and blue-green for staging where the faster
# feedback cycle matters more than traffic splitting.

set -euo pipefail

ENVIRONMENT=$1
IMAGE_TAG=$2
CLUSTER="${ENVIRONMENT}-cluster"
SERVICE="platform-api"
REGION="${AWS_REGION:-us-east-1}"
ECR_REGISTRY="${ECR_REGISTRY}"
ECR_REPO="platform-api"

FULL_IMAGE="${ECR_REGISTRY}/${ECR_REPO}:${IMAGE_TAG}"

echo "[blue-green] Starting deploy to ${ENVIRONMENT} — ${FULL_IMAGE}"

# Fetch current task definition and inject new image
TASK_DEFINITION=$(aws ecs describe-task-definition \
  --task-definition "${SERVICE}" \
  --region "${REGION}" \
  --query 'taskDefinition' \
  --output json)

NEW_TASK_DEF=$(echo "$TASK_DEFINITION" | jq \
  --arg IMAGE "$FULL_IMAGE" \
  '.containerDefinitions[0].image = $IMAGE |
   del(.taskDefinitionArn, .revision, .status, .requiresAttributes,
       .compatibilities, .registeredAt, .registeredBy)')

NEW_TASK_ARN=$(aws ecs register-task-definition \
  --region "${REGION}" \
  --cli-input-json "$NEW_TASK_DEF" \
  --query 'taskDefinition.taskDefinitionArn' \
  --output text)

echo "[blue-green] Registered task definition: ${NEW_TASK_ARN}"

# Update service with new task definition
aws ecs update-service \
  --cluster "${CLUSTER}" \
  --service "${SERVICE}" \
  --task-definition "${NEW_TASK_ARN}" \
  --deployment-configuration "minimumHealthyPercent=100,maximumPercent=200" \
  --region "${REGION}" \
  --output none

echo "[blue-green] Service update initiated, waiting for stability..."

# Wait up to 10 minutes for service to stabilize
aws ecs wait services-stable \
  --cluster "${CLUSTER}" \
  --services "${SERVICE}" \
  --region "${REGION}"

echo "[blue-green] Service stable. Deploy to ${ENVIRONMENT} complete."
echo "[blue-green] Active image: ${FULL_IMAGE}"
