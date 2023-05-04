# Platform CI/CD Pipeline

Production-grade pipeline for a containerized Node.js API deployed to AWS ECS Fargate. Handles multi-environment promotion, canary deployments, automatic rollback, and infrastructure-as-code lifecycle.

## Pipeline Overview

```
PR / push to develop
  └── Quality Gate (lint, test, coverage, SonarQube)
  └── Security Scan (npm audit, Trivy container scan)
      └── Build & Push (multi-arch Docker → ECR)
          └── Deploy → Dev  (rolling update, auto)
          └── Deploy → Staging  (blue-green, auto on main)
              └── [manual approval]
                  └── Deploy → Production  (canary: 10% → 50% → 100%)
```

## Deployment Strategies

**Dev** — ECS rolling update. Speed over safety. Zero infrastructure overhead.

**Staging** — Blue-green via ECS task definition swap. Both versions run simultaneously during the swap (~90s window). ALB listener rule flips atomically after health check passes. Rollback is instant — repoint the listener rule.

**Production** — Canary via AWS CodeDeploy. Traffic splits over 30 minutes (10% → 50% → 100%). Each step has a 10-minute bake window monitored by `canary-monitor.sh`. If 5xx rate exceeds 0.5% for 3 consecutive checks, rollback triggers automatically.

**Why CodeDeploy for canary, not ECS native?**
ECS rolling updates replace tasks without traffic splitting — you can't send 10% of traffic to new tasks. CodeDeploy's weighted ALB target groups provide true traffic-level canary control at the cost of ~2 min deployment overhead.

## Rollback

Rollback is a first-class operation, not an afterthought:

```bash
# Via GitHub Actions UI (preferred — recorded in audit trail)
# Actions → Rollback → Select environment → Enter reason

# Direct (emergency only)
bash scripts/rollback.sh production previous
bash scripts/rollback.sh staging abc1234
```

Average rollback time: ~90 seconds (ECS task replacement).

## Infrastructure

```
terraform/
├── modules/
│   ├── ecs/         # ECS cluster, task definition, service, IAM
│   ├── networking/  # VPC, subnets, NAT gateways, route tables
│   └── secrets/     # Secrets Manager, IAM policies
└── environments/
    ├── dev/
    ├── staging/
    └── production/  # 3 AZs, CodeDeploy enabled, 3 desired tasks
```

Apply infrastructure changes:
```bash
cd terraform/environments/production
terraform plan -var="image_uri=$ECR_REGISTRY/platform-api:latest"
terraform apply
```

## GitHub Secrets Required

| Secret | Description |
|---|---|
| `AWS_ACCESS_KEY_ID` | Dev/staging deploy role |
| `AWS_SECRET_ACCESS_KEY` | Dev/staging deploy role |
| `AWS_PROD_ACCESS_KEY_ID` | Production deploy role (separate) |
| `AWS_PROD_SECRET_ACCESS_KEY` | Production deploy role |
| `ECR_REGISTRY` | `<account>.dkr.ecr.us-east-1.amazonaws.com` |
| `SLACK_WEBHOOK` | Deploy notifications channel |
| `SONAR_TOKEN` | SonarCloud analysis |
| `CODECOV_TOKEN` | Coverage reporting |

## Monitoring & Alerting

Key CloudWatch alarms (configured in Terraform):
- `HTTPCode_Target_5XX_Count > 50/2min` → P2 page
- `TargetResponseTime p99 > 3s` → P3 Slack alert
- `ECS CPUUtilization > 85%` → scale-out trigger
- `ECS task stopped with exit code != 0` → P2 page

See `runbooks/production-incidents.md` for response procedures.

## Local Development

```bash
docker-compose up --build
curl http://localhost:3000/health
```
