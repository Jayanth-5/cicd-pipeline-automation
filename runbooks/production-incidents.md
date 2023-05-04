# Production Incident Runbook — Platform API

## Severity Levels

| Level | Definition | Response Time | Escalation |
|---|---|---|---|
| P1 | Complete service outage or data loss | Immediate | On-call + Eng Manager |
| P2 | Partial outage, >10% error rate | 15 min | On-call |
| P3 | Degraded performance, elevated latency | 1 hour | Slack #platform-alerts |

---

## Runbook: High Error Rate (5xx spike)

**Trigger:** CloudWatch alarm — `HTTPCode_Target_5XX_Count > 50 over 2 minutes`

### Step 1 — Confirm and characterize
```bash
# Check current ECS task health
aws ecs describe-services --cluster production-cluster --services platform-api \
  --query 'services[0].{running:runningCount,desired:desiredCount,deployments:deployments}'

# Recent CloudWatch errors
aws logs filter-log-events \
  --log-group-name /ecs/production/platform-api \
  --start-time $(date -d '15 minutes ago' +%s000) \
  --filter-pattern '"level":"error"' \
  --query 'events[*].message' | jq -r '.[]' | jq .
```

### Step 2 — Is this a bad deploy?
```bash
# Check if a deploy happened in the last 30 minutes
aws ecs describe-services --cluster production-cluster --services platform-api \
  --query 'services[0].deployments'
```

If a deploy is in progress **and** error rate correlates with deploy time → **rollback immediately**:
```bash
# Via GitHub Actions: Actions → Rollback → environment=production, reason="P2 error spike"
# Direct rollback:
bash scripts/rollback.sh production previous
```

### Step 3 — If no recent deploy
```bash
# Check database connectivity
aws rds describe-db-instances --query 'DBInstances[?DBInstanceIdentifier==`production-db`].DBInstanceStatus'

# Check Redis
aws elasticache describe-replication-groups \
  --query 'ReplicationGroups[?ReplicationGroupId==`production-redis`].Status'

# Check ECS task logs for connection errors
aws logs filter-log-events \
  --log-group-name /ecs/production/platform-api \
  --filter-pattern '"db"'
```

### Step 4 — Scale out if capacity issue
```bash
aws ecs update-service --cluster production-cluster --services platform-api \
  --desired-count 6
```

### Step 5 — Post-incident
- File incident report within 24 hours
- Add CloudWatch alarm for root cause metric if not already present
- Update this runbook if steps were missing

---

## Runbook: High Latency (p99 > 3s)

**Trigger:** CloudWatch alarm — `TargetResponseTime p99 > 3000ms`

```bash
# Check for slow DB queries (requires pg_stat_statements)
psql $DATABASE_URL -c "
  SELECT query, calls, mean_exec_time, total_exec_time
  FROM pg_stat_statements
  WHERE mean_exec_time > 1000
  ORDER BY mean_exec_time DESC
  LIMIT 10;"

# Check Redis cache hit rate
redis-cli info stats | grep keyspace

# Check ECS CPU/memory
aws cloudwatch get-metric-statistics \
  --namespace AWS/ECS \
  --metric-name CPUUtilization \
  --dimensions Name=ServiceName,Value=platform-api Name=ClusterName,Value=production-cluster \
  --start-time $(date -d '30 minutes ago' --iso-8601=seconds) \
  --end-time $(date --iso-8601=seconds) \
  --period 300 --statistics Average
```

---

## Runbook: ECS Task Restarts (crash loop)

```bash
# List stopped tasks and their stop reasons
aws ecs list-tasks --cluster production-cluster --service-name platform-api \
  --desired-status STOPPED --query 'taskArns' --output text | \
  xargs aws ecs describe-tasks --cluster production-cluster --tasks \
  --query 'tasks[*].{id:taskArn,stopped:stoppedReason,exit:containers[0].exitCode}'
```

Common causes:
- Exit code 137 → OOM — increase `task_memory` in Terraform
- Exit code 1 + startup → bad environment variable (missing secret) → check Secrets Manager
- Repeated 502s from ALB → health check too aggressive → adjust `startPeriod`

---

## Disaster Recovery

**RTO target: 1 hour | RPO target: 15 minutes**

### Full region failure
1. Activate Route 53 failover to `us-west-2` (secondary region)
2. Confirm RDS read replica promotion is complete
3. Update Secrets Manager `AWS_REGION` in secondary region
4. Validate with smoke tests: `bash scripts/smoke-tests.sh $DR_URL`

### Database corruption
1. Stop ECS service to prevent further writes
2. Identify last clean RDS snapshot
3. Restore to new instance
4. Update Secrets Manager `db_password` if changed
5. Restart ECS service pointing at new endpoint
6. Validate row counts match pre-incident baseline
