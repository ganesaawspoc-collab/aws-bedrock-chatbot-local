data "aws_iam_policy_document" "assume_role" {
  statement {
    actions = ["sts:AssumeRole"]

    dynamic "principals" {
      for_each = var.service != null ? [1] : []
      content {
        type        = "Service"
        identifiers = var.service
      }
    }
  }
}

resource "aws_iam_role" "_" {
  name                = var.name
  assume_role_policy  = data.aws_iam_policy_document.assume_role.json
  managed_policy_arns = var.managed_policy_arns
}

#####################################################################
# EFS IAM ACCESS POLICY (CRITICAL FIX FOR 503)
#####################################################################

# Define the EFS permissions required by the ECS Task Role
data "aws_iam_policy_document" "efs_access_policy" {
  statement {
    actions = [
      "elasticfilesystem:ClientMount",
      "elasticfilesystem:ClientWrite",
      "elasticfilesystem:ClientRootAccess",
    ]
    resources = [
      aws_efs_file_system.openwebui_efs.arn,
      aws_efs_file_system.ollama_efs.arn
    ]
    effect = "Allow"
  }
}

resource "aws_iam_policy" "efs_access_policy" {
  name_prefix = "${local.project_prefix}-efs-access-policy-"
  policy      = data.aws_iam_policy_document.efs_access_policy.json
}

#####################################################################
# OpenWebUI Service Policy (Missing Definition)
#####################################################################
data "aws_iam_policy_document" "webui_service_policy" {
  statement {
    actions = [
      # BEDROCK: Core permissions for invoking models (essential for a chatbot)
      "bedrock:InvokeModel",
      "bedrock:InvokeModelWithResponseStream",
      "bedrock:ListFoundationModels",

      # SECRETS MANAGER: To fetch OLLAMA passwords, API keys, etc.
      "secretsmanager:GetSecretValue",

      # PARAMETER STORE (SSM): Alternative for storing configurations
      "ssm:GetParameters",

      # S3 (Optional, but common for RAG/File Storage)
      "s3:GetObject",         # To read files for RAG/document retrieval
      "s3:ListBucket",        # To list files in a configured bucket

      # COGNITO (If integrating directly for user data)
      "cognito-idp:AdminGetUser",
      "cognito-idp:ListUsers",
    ]
    # Restrict this to only the necessary resources in production
    resources = ["*"] # Be specific with ARNs in production
    effect  = "Allow"
  }
}


resource "aws_iam_policy" "webui_service_policy" {
  name_prefix = "${local.project_prefix}-webui-service-policy-"
  policy      = data.aws_iam_policy_document.webui_service_policy.json
}

#####################################################################
# Ollama Service Policy (Missing Definition)
#####################################################################
data "aws_iam_policy_document" "ollama_service_policy" {
  statement {
    actions = [
      "s3:GetObject", # If Ollama fetches models from S3
      "s3:ListBucket",
    ]
    resources = ["*"] # Be specific with ARNs
    effect  = "Allow"
  }
}

resource "aws_iam_policy" "ollama_service_policy" {
  name_prefix = "${local.project_prefix}-ollama-service-policy-"
  policy      = data.aws_iam_policy_document.ollama_service_policy.json
}

# ----------------------------------------------------------------------
# IAM Roles and Policies for other ecs components
# ----------------------------------------------------------------------

# Task Execution Policy (Allow pulling images from ECR, logging to CloudWatch, and reading secrets)
data "aws_iam_policy_document" "task_execution_policy" {
  statement {
    actions = [
      "ecr:GetAuthorizationToken",
      "ecr:BatchCheckLayerAvailability",
      "ecr:GetDownloadUrlForLayer",
      "ecr:BatchGetImage"
    ]
    resources = ["*"]
  }

  statement {
    actions = [
      "logs:CreateLogStream",
      "logs:PutLogEvents"
    ]
    resources = ["arn:aws:logs:${var.region}:${var.account_id}:log-group:/ecs/*"]
  }

  # Allow reading secrets from Secrets Manager for environment injection
  statement {
    actions = [
      "secretsmanager:GetSecretValue",
      "secretsmanager:DescribeSecret"
    ]
    resources = [
      aws_secretsmanager_secret.bag_api_key_secret.arn,
      aws_secretsmanager_secret.mcpo_api_key_secret.arn,
      aws_secretsmanager_secret.gitlab_token_secret.arn,
      aws_secretsmanager_secret.linear_token_secret.arn
    ]
  }

  statement {
    actions = [
      "ssmmessages:CreateControlChannel",
      "ssmmessages:CreateDataChannel",
      "ssmmessages:OpenControlChannel",
      "ssmmessages:OpenDataChannel"
    ]
    resources = ["*"]
  }
}

resource "aws_iam_policy" "task_execution_policy" {
  name_prefix = "${local.project_prefix}-task-execution-policy-"
  policy      = data.aws_iam_policy_document.task_execution_policy.json
}

# Dedicated Task Role for Bedrock Access Gateway (needs Bedrock permissions)
data "aws_iam_policy_document" "bag_service_policy" {
  statement {
    actions   = ["bedrock:*"]
    resources = ["*"]
  }
}

resource "aws_iam_policy" "bag_service_policy" {
  name_prefix = "${local.project_prefix}-bag-service-policy-"
  policy      = data.aws_iam_policy_document.bag_service_policy.json
}
