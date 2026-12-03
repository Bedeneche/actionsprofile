terraform {
  required_version = ">= 1.5.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

variable "aws_region" {
  description = "AWS region containing the ECR repository and ECS service."
  type        = string
  default     = "us-east-1"
}

variable "aws_account_id" {
  description = "AWS account ID that owns the ECR repository."
  type        = string
  default     = "378591035530"
}

variable "github_owner" {
  description = "GitHub repository owner."
  type        = string
  default     = "Bedeneche"
}

variable "github_repository" {
  description = "GitHub repository name."
  type        = string
  default     = "actionsprofile"
}

variable "github_environment" {
  description = "GitHub Actions environment allowed to assume the deploy role."
  type        = string
  default     = "production"
}

variable "ecr_repository_name" {
  description = "ECR repository to which GitHub Actions publishes images."
  type        = string
  default     = "vpro-image-app"
}

variable "ecs_cluster_name" {
  description = "ECS cluster where GitHub Actions will deploy the service."
  type        = string
  default     = "vprofile-cluster"
}

variable "ecs_service_name" {
  description = "ECS service updated by GitHub Actions."
  type        = string
  default     = "vprofile-service"
}

variable "app_image_tag" {
  description = "Image tag for the vprofile application in ECR."
  type        = string
  default     = "latest"
}

variable "db_image_tag" {
  description = "Image tag for the seeded MySQL image in the same ECR repository."
  type        = string
  default     = "db-latest"
}

variable "allowed_ingress_cidr" {
  description = "CIDR range allowed to reach the demo application on port 8080. Restrict this to your public IP where possible."
  type        = string
  default     = "0.0.0.0/0"
}

locals {
  ecr_repository_arn = "arn:aws:ecr:${var.aws_region}:${var.aws_account_id}:repository/${var.ecr_repository_name}"
  ecr_repository_uri = "${var.aws_account_id}.dkr.ecr.${var.aws_region}.amazonaws.com/${var.ecr_repository_name}"
  ecs_cluster_arn    = "arn:aws:ecs:${var.aws_region}:${var.aws_account_id}:cluster/${var.ecs_cluster_name}"
  ecs_service_arn    = "arn:aws:ecs:${var.aws_region}:${var.aws_account_id}:service/${var.ecs_cluster_name}/${var.ecs_service_name}"
}

# GitHub Actions uses short-lived OIDC credentials instead of long-lived AWS keys.
resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

data "aws_iam_policy_document" "github_assume_role" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    # The current workflow uses the GitHub Actions "production" environment.
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["repo:${var.github_owner}/${var.github_repository}:environment:${var.github_environment}"]
    }
  }
}

resource "aws_iam_role" "github_deploy" {
  name               = "github-actions-vprofile-deploy"
  assume_role_policy = data.aws_iam_policy_document.github_assume_role.json
}

data "aws_iam_policy_document" "github_deploy" {
  # GetAuthorizationToken must use Resource "*". Image push operations are scoped below.
  statement {
    sid       = "ECRAuthorization"
    effect    = "Allow"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    sid    = "PushAndInspectApplicationImage"
    effect = "Allow"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:CompleteLayerUpload",
      "ecr:DescribeImages",
      "ecr:InitiateLayerUpload",
      "ecr:PutImage",
      "ecr:UploadLayerPart"
    ]
    resources = [local.ecr_repository_arn]
  }

  # RegisterTaskDefinition does not support resource-level authorization.
  statement {
    sid    = "RegisterTaskDefinition"
    effect = "Allow"
    actions = [
      "ecs:RegisterTaskDefinition",
      "ecs:DescribeTaskDefinition",
      "ecs:ListTaskDefinitions"
    ]
    resources = ["*"]
  }

  statement {
    sid       = "UpdateOnlyVprofileService"
    effect    = "Allow"
    actions   = ["ecs:DescribeServices", "ecs:UpdateService"]
    resources = [local.ecs_service_arn]
  }

  statement {
    sid       = "ReadTargetCluster"
    effect    = "Allow"
    actions   = ["ecs:DescribeClusters"]
    resources = [local.ecs_cluster_arn]
  }

  statement {
    sid    = "PassOnlyEcsTaskRoles"
    effect = "Allow"
    actions = [
      "iam:GetRole",
      "iam:PassRole"
    ]
    resources = [
      aws_iam_role.ecs_task_execution.arn,
      aws_iam_role.ecs_task.arn
    ]

    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["ecs-tasks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role_policy" "github_deploy" {
  name   = "vprofile-ecr-push-ecs-deploy"
  role   = aws_iam_role.github_deploy.id
  policy = data.aws_iam_policy_document.github_deploy.json
}

# ECS assumes these roles at runtime. The task execution role lets ECS pull from
# this private ECR repository and send container logs to CloudWatch Logs.
data "aws_iam_policy_document" "ecs_tasks_assume_role" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [var.aws_account_id]
    }

    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = ["arn:aws:ecs:${var.aws_region}:${var.aws_account_id}:*"]
    }
  }
}

resource "aws_iam_role" "ecs_task_execution" {
  name               = "vprofile-ecs-task-execution"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume_role.json
}

resource "aws_iam_role_policy_attachment" "ecs_task_execution" {
  role       = aws_iam_role.ecs_task_execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

# Empty task role: the application currently has no AWS API permissions.
resource "aws_iam_role" "ecs_task" {
  name               = "vprofile-ecs-task"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume_role.json
}

output "github_actions_role_arn" {
  description = "Set this as AWS_ROLE_TO_ASSUME for the GitHub Actions workflow."
  value       = aws_iam_role.github_deploy.arn
}

output "ecs_task_execution_role_arn" {
  value = aws_iam_role.ecs_task_execution.arn
}

output "ecs_task_role_arn" {
  value = aws_iam_role.ecs_task.arn
}

# Demo ECS deployment. The app, seeded MySQL, RabbitMQ, and Memcached share a
# single Fargate task and communicate over localhost. MySQL storage is ephemeral.
data "aws_vpc" "default" {
  default = true
}

data "aws_subnets" "default" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
}

resource "aws_cloudwatch_log_group" "vprofile" {
  name              = "/ecs/${var.ecs_task_family}"
  retention_in_days = 7
}

variable "ecs_task_family" {
  description = "ECS task definition family name."
  type        = string
  default     = "vprofile-demo"
}

resource "aws_ecs_cluster" "vprofile" {
  name = var.ecs_cluster_name
}

resource "aws_security_group" "vprofile_task" {
  name        = "${var.ecs_service_name}-task"
  description = "Browser access to the Vprofile demo task on port 8080."
  vpc_id      = data.aws_vpc.default.id

  ingress {
    description = "Vprofile web app"
    protocol    = "tcp"
    from_port   = 8080
    to_port     = 8080
    cidr_blocks = [var.allowed_ingress_cidr]
  }

  egress {
    description = "Outbound access for image pulls and container dependencies"
    protocol    = "-1"
    from_port   = 0
    to_port     = 0
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_ecs_task_definition" "vprofile" {
  family                   = var.ecs_task_family
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = "1024"
  memory                   = "3072"
  execution_role_arn       = aws_iam_role.ecs_task_execution.arn
  task_role_arn            = aws_iam_role.ecs_task.arn

  volume {
    name = "rabbitmq-data"
  }

  container_definitions = jsonencode([
    {
      name      = "database"
      image     = "${local.ecr_repository_uri}:${var.db_image_tag}"
      essential = true
      cpu       = 256
      memory    = 1024
      environment = [
        { name = "MYSQL_ROOT_PASSWORD", value = "vprodbpass" },
        { name = "MYSQL_DATABASE", value = "accounts" }
      ]
      healthCheck = {
        command     = ["CMD-SHELL", "mysqladmin ping -h 127.0.0.1 -p$MYSQL_ROOT_PASSWORD || exit 1"]
        interval    = 20
        timeout     = 5
        retries     = 5
        startPeriod = 60
      }
      logConfiguration = {
        logDriver = "awslogs"
        options = {
          awslogs-group         = aws_cloudwatch_log_group.vprofile.name
          awslogs-region        = var.aws_region
          awslogs-stream-prefix = "database"
        }
      }
    },
    {
      name       = "rabbitmq-data-init"
      image      = "rabbitmq:3.13-alpine"
      essential  = false
      user       = "0"
      entryPoint = ["/bin/sh", "-c"]
      command    = ["mkdir -p /rabbitmq-data && head -c 48 /dev/urandom | base64 | tr -cd 'A-Za-z0-9' | head -c 32 > /rabbitmq-data/.erlang.cookie && chown rabbitmq:rabbitmq /rabbitmq-data /rabbitmq-data/.erlang.cookie && chmod 700 /rabbitmq-data && chmod 400 /rabbitmq-data/.erlang.cookie"]
      mountPoints = [
        { sourceVolume = "rabbitmq-data", containerPath = "/rabbitmq-data" }
      ]
      logConfiguration = {
        logDriver = "awslogs"
        options = {
          awslogs-group         = aws_cloudwatch_log_group.vprofile.name
          awslogs-region        = var.aws_region
          awslogs-stream-prefix = "rabbitmq-init"
        }
      }
    },
    {
      name      = "memcached"
      image     = "memcached:1.6-alpine"
      essential = true
      cpu       = 64
      memory    = 128
      logConfiguration = {
        logDriver = "awslogs"
        options = {
          awslogs-group         = aws_cloudwatch_log_group.vprofile.name
          awslogs-region        = var.aws_region
          awslogs-stream-prefix = "memcached"
        }
      }
    },
    {
      name      = "rabbitmq"
      image     = "rabbitmq:3.13-alpine"
      essential = true
      cpu       = 128
      memory    = 384
      environment = [
        { name = "RABBITMQ_DEFAULT_USER", value = "guest" },
        { name = "RABBITMQ_DEFAULT_PASS", value = "guest" }
      ]
      dependsOn = [
        { containerName = "rabbitmq-data-init", condition = "SUCCESS" }
      ]
      mountPoints = [
        { sourceVolume = "rabbitmq-data", containerPath = "/var/lib/rabbitmq" }
      ]
      healthCheck = {
        command     = ["CMD-SHELL", "rabbitmq-diagnostics -q ping"]
        interval    = 20
        timeout     = 5
        retries     = 5
        startPeriod = 60
      }
      logConfiguration = {
        logDriver = "awslogs"
        options = {
          awslogs-group         = aws_cloudwatch_log_group.vprofile.name
          awslogs-region        = var.aws_region
          awslogs-stream-prefix = "rabbitmq"
        }
      }
    },
    {
      name      = "app"
      image     = "${local.ecr_repository_uri}:${var.app_image_tag}"
      essential = true
      cpu       = 576
      memory    = 1536
      dependsOn = [
        { containerName = "database", condition = "HEALTHY" },
        { containerName = "rabbitmq", condition = "HEALTHY" },
        { containerName = "memcached", condition = "START" }
      ]
      portMappings = [
        { containerPort = 8080, hostPort = 8080, protocol = "tcp" }
      ]
      environment = [
        { name = "JAVA_TOOL_OPTIONS", value = "-Djdbc.url=jdbc:mysql://127.0.0.1:3306/accounts?useUnicode=true&characterEncoding=UTF-8&zeroDateTimeBehavior=convertToNull -Djdbc.username=root -Djdbc.password=vprodbpass -Dmemcached.active.host=127.0.0.1 -Dmemcached.standBy.host=127.0.0.1 -Drabbitmq.address=127.0.0.1 -Drabbitmq.username=guest -Drabbitmq.password=guest -Delasticsearch.host=127.0.0.1" }
      ]
      logConfiguration = {
        logDriver = "awslogs"
        options = {
          awslogs-group         = aws_cloudwatch_log_group.vprofile.name
          awslogs-region        = var.aws_region
          awslogs-stream-prefix = "app"
        }
      }
    }
  ])
}

resource "aws_ecs_service" "vprofile" {
  name            = var.ecs_service_name
  cluster         = aws_ecs_cluster.vprofile.id
  task_definition = aws_ecs_task_definition.vprofile.arn
  desired_count   = 1
  launch_type     = "FARGATE"

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  network_configuration {
    subnets          = data.aws_subnets.default.ids
    security_groups  = [aws_security_group.vprofile_task.id]
    assign_public_ip = true
  }

  depends_on = [aws_cloudwatch_log_group.vprofile]
}

output "ecs_cluster_name" {
  value = aws_ecs_cluster.vprofile.name
}

output "ecs_service_name" {
  value = aws_ecs_service.vprofile.name
}

output "ecs_application_port" {
  value = 8080
}
