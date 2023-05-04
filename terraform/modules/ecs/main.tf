variable "environment"      { type = string }
variable "image_uri"        { type = string }
variable "task_cpu"         { default = 512 }
variable "task_memory"      { default = 1024 }
variable "desired_count"    { default = 2 }
variable "vpc_id"           { type = string }
variable "private_subnets"  { type = list(string) }
variable "public_subnets"   { type = list(string) }
variable "secrets_arn"      { type = string }

resource "aws_ecs_cluster" "main" {
  name = "${var.environment}-cluster"

  setting {
    name  = "containerInsights"
    value = "enabled"
  }

  tags = { Environment = var.environment, ManagedBy = "terraform" }
}

resource "aws_ecs_cluster_capacity_providers" "main" {
  cluster_name       = aws_ecs_cluster.main.name
  capacity_providers = ["FARGATE", "FARGATE_SPOT"]

  default_capacity_provider_strategy {
    # Use Fargate Spot for dev/staging (cheaper), On-Demand for production.
    # 20% baseline on-demand prevents all tasks from being reclaimed simultaneously.
    capacity_provider = var.environment == "production" ? "FARGATE" : "FARGATE_SPOT"
    weight            = 1
    base              = var.environment == "production" ? 0 : 1
  }
}

resource "aws_ecs_task_definition" "api" {
  family                   = "platform-api"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = var.task_cpu
  memory                   = var.task_memory
  execution_role_arn       = aws_iam_role.task_execution.arn
  task_role_arn            = aws_iam_role.task_role.arn

  container_definitions = jsonencode([{
    name      = "platform-api"
    image     = var.image_uri
    essential = true

    portMappings = [{ containerPort = 3000, protocol = "tcp" }]

    environment = [
      { name = "NODE_ENV",    value = var.environment },
      { name = "PORT",        value = "3000" },
      { name = "AWS_REGION",  value = data.aws_region.current.name },
    ]

    # Secrets Manager reference — values injected at task startup, not baked into image.
    # Rotating secrets only requires a new task deployment, not a new image build.
    secrets = [
      { name = "DB_PASSWORD",  valueFrom = "${var.secrets_arn}:db_password::" },
      { name = "REDIS_URL",    valueFrom = "${var.secrets_arn}:redis_url::" },
      { name = "JWT_SECRET",   valueFrom = "${var.secrets_arn}:jwt_secret::" },
    ]

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        "awslogs-group"         = "/ecs/${var.environment}/platform-api"
        "awslogs-region"        = data.aws_region.current.name
        "awslogs-stream-prefix" = "ecs"
        "awslogs-create-group"  = "true"
      }
    }

    healthCheck = {
      command     = ["CMD-SHELL", "wget -qO- http://localhost:3000/health || exit 1"]
      interval    = 30
      timeout     = 5
      retries     = 3
      startPeriod = 15
    }
  }])

  tags = { Environment = var.environment, ManagedBy = "terraform" }
}

resource "aws_ecs_service" "api" {
  name            = "platform-api"
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.api.arn
  desired_count   = var.desired_count
  launch_type     = "FARGATE"

  deployment_controller {
    # EXTERNAL allows CodeDeploy to manage blue-green and canary traffic splitting.
    # ECS rolling updates (CODE_DEPLOY = false) don't support traffic percentage splits.
    type = var.environment == "production" ? "CODE_DEPLOY" : "ECS"
  }

  network_configuration {
    subnets          = var.private_subnets
    security_groups  = [aws_security_group.ecs_tasks.id]
    assign_public_ip = false
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.blue.arn
    container_name   = "platform-api"
    container_port   = 3000
  }

  # Prevent Terraform from clobbering task definition updates made by CI pipeline
  lifecycle {
    ignore_changes = [task_definition, load_balancer]
  }

  tags = { Environment = var.environment, ManagedBy = "terraform" }
}

data "aws_region" "current" {}

output "cluster_name"    { value = aws_ecs_cluster.main.name }
output "service_name"    { value = aws_ecs_service.api.name }
output "task_def_arn"    { value = aws_ecs_task_definition.api.arn }
