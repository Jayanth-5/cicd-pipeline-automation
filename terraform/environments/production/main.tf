terraform {
  required_version = ">= 1.5"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 5.0" }
  }
  backend "s3" {
    bucket         = "platform-terraform-state-prod"
    key            = "production/terraform.tfstate"
    region         = "us-east-1"
    dynamodb_table = "terraform-locks"
    encrypt        = true
  }
}

provider "aws" {
  region = "us-east-1"
  default_tags {
    tags = { Environment = "production", ManagedBy = "terraform", Project = "platform-api" }
  }
}

module "networking" {
  source      = "../../modules/networking"
  environment = "production"
  vpc_cidr    = "10.2.0.0/16"
  az_count    = 3  # 3 AZs in production for higher fault tolerance
}

module "ecs" {
  source          = "../../modules/ecs"
  environment     = "production"
  image_uri       = var.image_uri
  task_cpu        = 1024
  task_memory     = 2048
  desired_count   = 3
  vpc_id          = module.networking.vpc_id
  private_subnets = module.networking.private_subnets
  public_subnets  = module.networking.public_subnets
  secrets_arn     = data.aws_secretsmanager_secret.app.arn
}

data "aws_secretsmanager_secret" "app" {
  name = "production/platform-api"
}

variable "image_uri" {
  description = "Full ECR image URI including tag — supplied by CI pipeline"
  type        = string
}

output "cluster_name" { value = module.ecs.cluster_name }
output "service_name" { value = module.ecs.service_name }
