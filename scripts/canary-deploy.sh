#!/bin/bash
# canary-deploy.sh <environment> <image-tag> <traffic-percent>
#
# Canary deployment using AWS CodeDeploy with an ALB listener rule weight.
# We maintain two ECS task sets simultaneously during the canary window.
# Traffic split is done at the ALB weighted target group level.
#
# Why CodeDeploy over a pure ECS rolling update:
#   - ECS rolling updates don't support traffic percentage splits; they're
#     all-or-nothing at the task level.
#   - CodeDeploy's LINEAR_10PERCENT_EVERY_10MINUTES hook gives us a
#     configurable bake time at each step with automatic rollback on alarm.
#
# Tradeoff: CodeDeploy adds ~2 min overhead per deployment.
# Acceptable for production where safety > speed.

set -euo pipefail

ENVIRONMENT=$1
IMAGE_TAG=$2
TRAFFIC_PCT=$3
CLUSTER="${ENVIRONMENT}-cluster"
SERVICE="platform-api"
REGION="${AWS_REGION:-us-east-1}"
FULL_IMAGE="${ECR_REGISTRY}/platform-api:${IMAGE_TAG}"
APP_NAME="platform-api-${ENVIRONMENT}"
DG_NAME="${ENVIRONMENT}-deployment-group"

echo "[canary] ${ENVIRONMENT} — ${IMAGE_TAG} — ${TRAFFIC_PCT}% traffic"

if [ "$TRAFFIC_PCT" -eq 100 ]; then
  # Full promotion: terminate the canary task set and complete CodeDeploy deployment
  DEPLOYMENT_ID=$(aws deploy list-deployments \
    --application-name "${APP_NAME}" \
    --deployment-group-name "${DG_NAME}" \
    --include-only-statuses InProgress \
    --region "${REGION}" \
    --query 'deployments[0]' \
    --output text)

  if [ "$DEPLOYMENT_ID" != "None" ] && [ -n "$DEPLOYMENT_ID" ]; then
    aws deploy continue-deployment \
      --deployment-id "${DEPLOYMENT_ID}" \
      --deployment-wait-type TERMINATION_WAIT \
      --region "${REGION}"
    echo "[canary] Deployment ${DEPLOYMENT_ID} fully promoted."
  else
    echo "[canary] No in-progress deployment found — performing direct ECS update."
    bash "$(dirname "$0")/blue-green-deploy.sh" "${ENVIRONMENT}" "${IMAGE_TAG}"
  fi
  exit 0
fi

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

echo "[canary] New task def: ${NEW_TASK_ARN}"

# Create CodeDeploy deployment with traffic split at $TRAFFIC_PCT
DEPLOYMENT_ID=$(aws deploy create-deployment \
  --application-name "${APP_NAME}" \
  --deployment-group-name "${DG_NAME}" \
  --deployment-config-name "CodeDeployDefault.ECSCanary${TRAFFIC_PCT}Percent5Minutes" \
  --revision "revisionType=AppSpecContent,appSpecContent={content='{version:0.0,Resources:[{TargetService:{Type:AWS::ECS::Service,Properties:{TaskDefinition:${NEW_TASK_ARN},LoadBalancerInfo:{ContainerName:${SERVICE},ContainerPort:3000}}}}]}'}" \
  --region "${REGION}" \
  --query 'deploymentId' \
  --output text)

echo "[canary] Created deployment ${DEPLOYMENT_ID} at ${TRAFFIC_PCT}% traffic."
echo "[canary] Monitor at: https://console.aws.amazon.com/codesuite/codedeploy/deployments/${DEPLOYMENT_ID}?region=${REGION}"
