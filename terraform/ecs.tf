# NOTE: The duplicate data "aws_subnets" blocks and local variables (final_vpc_id, 
# public_subnet_id_list, webui_private_subnet_id_list, module_private_subnet_id_list)
# have been REMOVED from this file. They must now be defined ONLY in alb.tf
# or vpc.tf to avoid conflicts.

locals {
  # ----------------------------------------------------------------------
  # 1. Configuration Variables
  # ----------------------------------------------------------------------
  
  # CRITICAL FIX (1): MUST be uncommented to define the prefix
  #project_prefix = var.project_name 

  # ECS Cluster and ALB Naming
  cluster_name = "${local.project_prefix}-cluster"
  alb_name     = "${local.project_prefix}-alb"
  tg_name      = "${local.project_prefix}-target-group"

  # Service Discovery Configuration
  sd_namespace_name = "bedrock.local"
  
  # Constants to BREAK THE CIRCULAR DEPENDENCY
  OLLAMA_NAME = "ollama"
  OLLAMA_PORT = 11434
  BAG_NAME    = "bedrock-access-gateway"
  BAG_PORT    = 80
  MCPO_NAME   = "mcpo"
  MCPO_PORT   = 80

  # CRITICAL FIX (2): ECR Reference Map (Requires fixed ecr.tf)
  ecr_repositories = {
    openwebui = aws_ecr_repository.repositories["openwebui_repository"] 
    ollama    = aws_ecr_repository.repositories["ollama_repository"]
    bag       = aws_ecr_repository.repositories["bag_repository"]
    mcpo      = aws_ecr_repository.repositories["mcpo_repository"]
  }

  # Map all Security Group module IDs (Must be outside 'services')
  sg_module_ids = {
    openwebui = module.openwebui_sg.id
    ollama    = module.ollama_sg.id
    bag       = module.bag_sg.id
    mcpo      = module.mcpo_sg.id
  }

  efs_sg_id_map = {
    "openwebui" = module.openwebui_efs_sg.security_group_id,
    "ollama"    = module.ollama_efs_sg.security_group_id
  }

  efs_ap_services = {
    openwebui = local.services.openwebui
    ollama    = local.services.ollama
    # Add other services if they need an EFS Access Point
  }

  # ----------------------------------------------------------------------
  # 2. ECS Service Definitions (Map for for_each loops)
  # ----------------------------------------------------------------------
  services = {
    # ------------------------------------------------------------------
    # openwebui service
    # ------------------------------------------------------------------
    openwebui = {
      # Base config
      name             = "openwebui"
      port             = 8080
      cpu              = 2048
      memory           = 4096
      subnet_ids       = local.webui_private_subnet_id_list
      task_role        = module.task_execution_role.arn
      security_group_ingress = {
        alb = {
          port            = 8080
          protocol        = "tcp"
          security_groups = [module.alb_sg.id]
        }
        self = {
          port            = 8080
          protocol        = "tcp"
          security_groups = ["self"]
        }
      }
      # EFS/Volume config
      efs_mount_path     = "/app/backend/data"
      efs_file_system_id = aws_efs_file_system.openwebui_efs.id

      # Environment variables
      environment = {
        OPENAI_API_KEY   = "" 
        OLLAMA_BASE_URL  = "http://${local.OLLAMA_NAME}.${local.sd_namespace_name}:${local.OLLAMA_PORT}"
        BEDROCK_BASE_URL = "http://${local.BAG_NAME}.${local.sd_namespace_name}:${local.BAG_PORT}"
        WEBUI_SECRET_KEY = ""
        
        # Cognito OAuth Configuration
        ENABLE_OAUTH_SIGNUP            = "true"
        OAUTH_MERGE_ACCOUNTS_BY_EMAIL  = "true"
        OAUTH_PROVIDER_NAME            = "Google SSO"
        OAUTH_CLIENT_ID                = aws_cognito_user_pool_client.client.id
        OAUTH_AUTHORIZATION_URL        = "https://${aws_cognito_user_pool_domain.domain.domain}.auth.${var.region}.amazoncognito.com/oauth2/authorize"
        OAUTH_TOKEN_URL                = "https://${aws_cognito_user_pool_domain.domain.domain}.auth.${var.region}.amazoncognito.com/oauth2/token"
        OAUTH_USERINFO_URL             = "https://${aws_cognito_user_pool_domain.domain.domain}.auth.${var.region}.amazoncognito.com/oauth2/userInfo"
        OAUTH_SCOPES                   = "openid email profile"
      }
    }

    # ------------------------------------------------------------------
    # ollama service
    # ------------------------------------------------------------------
    ollama = {
      # Base config
      name             = local.OLLAMA_NAME
      port             = local.OLLAMA_PORT
      cpu              = 4096
      memory           = 8192
      subnet_ids       = local.webui_private_subnet_id_list
      task_role        = module.task_execution_role.arn
      security_group_ingress = {
        openwebui = {
          port            = local.OLLAMA_PORT
          protocol        = "tcp"
          security_groups = [module.openwebui_sg.id]
        }
        self = {
          port            = local.OLLAMA_PORT
          protocol        = "tcp"
          security_groups = ["self"]
        }
      }
      # EFS/Volume config
      efs_mount_path     = "/root/.ollama"
      efs_file_system_id = aws_efs_file_system.ollama_efs.id
      environment = {}
    }

    # ------------------------------------------------------------------
    # bedrock-access-gateway (bag) service
    # ------------------------------------------------------------------
    bag = {
      # Base config
      name             = local.BAG_NAME
      port             = local.BAG_PORT
      cpu              = 1024
      memory           = 2048
      subnet_ids       = local.module_private_subnet_id_list
      task_role        = module.bag_task_role.arn
      security_group_ingress = {
        openwebui = {
          port            = local.BAG_PORT
          protocol        = "tcp"
          security_groups = [module.openwebui_sg.id]
        }
        mcpo = {
          port            = local.BAG_PORT
          protocol        = "tcp"
          security_groups = [module.mcpo_sg.id]
        }
        self = {
          port            = local.BAG_PORT
          protocol        = "tcp"
          security_groups = ["self"]
        }
      }
      environment = {
        PORT      = "80"
        LOG_LEVEL = "info"
      }
    }

    # ------------------------------------------------------------------
    # mcpo service
    # ------------------------------------------------------------------
    mcpo = {
      # Base config
      name             = local.MCPO_NAME
      port             = local.MCPO_PORT
      cpu              = 1024
      memory           = 2048
      subnet_ids       = local.module_private_subnet_id_list
      task_role        = module.task_execution_role.arn
      security_group_ingress = {
        openwebui = {
          port            = local.MCPO_PORT
          protocol        = "tcp"
          security_groups = [module.openwebui_sg.id]
        }
        self = {
          port            = local.MCPO_PORT
          protocol        = "tcp"
          security_groups = ["self"]
        }
      }
      environment = {
        API_KEY_SECRET_ARN = aws_secretsmanager_secret.mcpo_api_key_secret.arn
        BEDROCK_BASE_URL   = "http://${local.BAG_NAME}.${local.sd_namespace_name}:${local.BAG_PORT}"
      }
    }
  } # End of services map
} # End of locals block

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
      aws_secretsmanager_secret.linear_token_secret.arn,
      aws_secretsmanager_secret.cognito_client_secret.arn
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
  # Bedrock permissions
  statement {
    actions   = [
      "bedrock:*",
      "bedrock-runtime:InvokeModel",
      "bedrock-runtime:InvokeModelWithResponseStream"
    ]
    resources = ["*"]
  }
  
  # Secrets Manager permissions for API key
  statement {
    actions = [
      "secretsmanager:GetSecretValue",
      "secretsmanager:DescribeSecret"
    ]
    resources = [
      aws_secretsmanager_secret.bag_api_key_secret.arn
    ]
  }
  
  # CloudWatch Logs permissions
  statement {
    actions = [
      "logs:CreateLogStream",
      "logs:PutLogEvents"
    ]
    resources = ["arn:aws:logs:${var.region}:${var.account_id}:log-group:/ecs/*"]
  }
}

resource "aws_iam_policy" "bag_service_policy" {
  name_prefix = "${local.project_prefix}-bag-service-policy-"
  policy      = data.aws_iam_policy_document.bag_service_policy.json
}

# ----------------------------------------------------------------------
# CloudWatch Log Group for ECS Tasks
# ----------------------------------------------------------------------
resource "aws_cloudwatch_log_group" "webui_log_group" {
  name              = "/ecs/${local.cluster_name}"
  # Set retention days as desired (e.g., 30, 60, 90, 365, etc.)
  retention_in_days = 30 
}

# ----------------------------------------------------------------------
# ECS Cluster and Service Discovery
# ----------------------------------------------------------------------

resource "aws_ecs_cluster" "webui_cluster" {
  name = local.cluster_name
}

# Creates the private service discovery namespace (e.g., bedrock.local)
resource "aws_service_discovery_private_dns_namespace" "webui_sd_namespace" {
  name = local.sd_namespace_name
  vpc  = local.final_vpc_id # Use the centralized VPC ID
}

# ----------------------------------------------------------------------
# EFS File Systems (for persistent data)
# ----------------------------------------------------------------------

# EFS for OpenWebUI persistent data
resource "aws_efs_file_system" "openwebui_efs" {
  encrypted = true
  tags = {
    Name = "${local.project_prefix}-openwebui-efs"
  }
}

# EFS for Ollama persistent data (models and configuration)
resource "aws_efs_file_system" "ollama_efs" {
  encrypted = true
  tags = {
    Name = "${local.project_prefix}-ollama-efs"
  }
}

# Create EFS Mount Targets for OpenWebUI (in webui private subnets)
resource "aws_efs_mount_target" "openwebui_mt" {
  for_each        = toset(local.webui_private_subnet_id_list)
  file_system_id  = aws_efs_file_system.openwebui_efs.id
  subnet_id       = each.key
  security_groups = [module.openwebui_efs_sg.security_group_id]
}

# Create EFS Mount Targets for Ollama (in webui private subnets)
resource "aws_efs_mount_target" "ollama_mt" {
  for_each        = toset(local.webui_private_subnet_id_list)
  file_system_id  = aws_efs_file_system.ollama_efs.id
  subnet_id       = each.key
  security_groups = [module.ollama_efs_sg.security_group_id]
}

# ----------------------------------------------------------------------
# EFS Security Group Modules (Allows EFS mounts from the ECS tasks)
# ----------------------------------------------------------------------
# Create EFS Access Points for services that need them
resource "aws_efs_access_point" "service_ap" {
  for_each = local.efs_ap_services
  file_system_id = each.value.efs_file_system_id
  
  posix_user {
    gid = 1000
    uid = 1000
  }
  
  root_directory {
    path = "/${each.key}"
    creation_info {
      owner_gid   = 1000
      owner_uid   = 1000
      permissions = "755"
    }
  }
  
  tags = {
    Name = "${local.project_prefix}-${each.key}-ap"
  }
}

#####################################################################
# IAM Task Role Updates (Attach EFS Policy)
#####################################################################

# Update WebUI Task Role (Example - Adjust the name if necessary)
module "webui_task_role" {
  source              = "./modules/iam_role"
  name                = "${local.project_prefix}-webui-task-role"
  service             = ["ecs-tasks.amazonaws.com"]
  managed_policy_arns = [
    aws_iam_policy.webui_service_policy.arn,
    aws_iam_policy.efs_access_policy.arn
  ]
}

# Update Ollama Task Role (Example - Adjust the name if necessary)
module "ollama_task_role" {
  source              = "./modules/iam_role"
  name                = "${local.project_prefix}-ollama-task-role"
  service             = ["ecs-tasks.amazonaws.com"]
  managed_policy_arns = [
    aws_iam_policy.ollama_service_policy.arn,
    aws_iam_policy.efs_access_policy.arn
  ]
}

# ----------------------------------------------------------------------
# IAM Roles and Policies
# ----------------------------------------------------------------------

module "task_execution_role" {
  source  = "./modules/iam_role"
  name    = "${local.cluster_name}-task-execution-role"
  service = ["ecs-tasks.amazonaws.com"]
  managed_policy_arns = [
    "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy",
    aws_iam_policy.task_execution_policy.arn
  ]
}

# Dedicated Task Role for Bedrock Access Gateway (needs Bedrock permissions)

module "bag_task_role" {
  source  = "./modules/iam_role"
  name    = "${local.cluster_name}-bag-task-role"
  service = ["ecs-tasks.amazonaws.com"]
  managed_policy_arns = [
    aws_iam_policy.bag_service_policy.arn,
    aws_iam_policy.task_execution_policy.arn
  ]
}

# ----------------------------------------------------------------------
# 5. Security Groups
# ----------------------------------------------------------------------

# Security Group for the OpenWebUI ECS Service (WebUI Private Subnets)
module "openwebui_sg" {
  source = "./modules/security_group"
  
  name   = "${local.project_prefix}-openwebui-sg"
  vpc_id = local.final_vpc_id
  
  # Separate non-self rules
  sg_ingresses = {
    "alb-8080" = {
      port              = 8080
      protocol          = "tcp"
      security_group_id = module.alb_sg.id
    }
    "ollama-8080" = {
      port              = 8080
      protocol          = "tcp"
      security_group_id = module.ollama_sg.id
    }
    "mcpo-8080" = {
      port              = 8080
      protocol          = "tcp"
      security_group_id = module.mcpo_sg.id
    }
    "efs-nfs-2049" = {
      port              = 2049
      protocol          = "tcp"
      security_group_id = module.openwebui_efs_sg.security_group_id
    }
  }
  
  # Separate self rules
  self_ingresses = {
    "self-8080" = {
      port     = 8080
      protocol = "tcp"
    }
  }

  # Add egress rule for NFS to EFS
  sg_egresses = {
    "efs-nfs-2049" = {
      port              = 2049
      protocol          = "tcp"
      security_group_id = module.openwebui_efs_sg.security_group_id
    }
  }
  
  # Default egress for internet access
  cidr_egresses = {
    "all-traffic" = {
      port        = 0
      protocol    = "-1"
      cidr_blocks = ["0.0.0.0/0"]
    }
  }  
}

# Security Group for the Ollama ECS Service (WebUI Private Subnets)
module "ollama_sg" {
  source = "./modules/security_group"
  
  name   = "${local.project_prefix}-ollama-sg"
  vpc_id = local.final_vpc_id
 
  sg_ingresses = {
    "openwebui-11434" = {
      port              = 11434
      protocol          = "tcp"
      security_group_id = module.openwebui_sg.id
    }
  }
  
  self_ingresses = {
    "self-11434" = {
      port     = 11434
      protocol = "tcp"
    }
  }
  
  sg_egresses = {
    "efs-nfs-2049" = {
      port              = 2049
      protocol          = "tcp"
      security_group_id = module.ollama_efs_sg.security_group_id
    }
  }
  
  cidr_egresses = {
    "all-traffic" = {
      port        = 0
      protocol    = "-1"
      cidr_blocks = ["0.0.0.0/0"]
    }
  }
}

# Security Group for the Bedrock Access Gateway (Module Private Subnets)
module "bag_sg" {
  source = "./modules/security_group"
  
  name   = "${local.project_prefix}-bag-sg"
  vpc_id = local.final_vpc_id

  sg_ingresses = {
    "openwebui-80" = {
      port              = 80
      protocol          = "tcp"
      security_group_id = module.openwebui_sg.id
    }
    "mcpo-80" = {
      port              = 80
      protocol          = "tcp"
      security_group_id = module.mcpo_sg.id
    }
  }
  
  self_ingresses = {
    "self-80" = {
      port     = 80
      protocol = "tcp"
    }
  }
  
  cidr_egresses = {
    "all-traffic" = {
      port        = 0
      protocol    = "-1"
      cidr_blocks = ["0.0.0.0/0"]
    }
  } 
}

# Security Group for the MCPO Service (Module Private Subnets)
module "mcpo_sg" {
  source = "./modules/security_group"
  
  name   = "${local.project_prefix}-mcpo-sg"
  vpc_id = local.final_vpc_id

  sg_ingresses = {
    "openwebui-80" = {
      port              = 80
      protocol          = "tcp"
      security_group_id = module.openwebui_sg.id
    }
  }
  
  self_ingresses = {
    "self-80" = {
      port     = 80
      protocol = "tcp"
    }
  }
  
  cidr_egresses = {
    "all-traffic" = {
      port        = 0
      protocol    = "-1"
      cidr_blocks = ["0.0.0.0/0"]
    }
  }
}

# EFS Security Group Modules (NFS access rules)
module "openwebui_efs_sg" {
  source              = "./modules/efs_sg"
  name                = "${local.project_prefix}-openwebui-efs-sg"
  vpc_id              = local.final_vpc_id
  # Allow NFS from the OpenWebUI ECS task security group
  ecs_security_group_id = module.openwebui_sg.id
}

module "ollama_efs_sg" {
  source              = "./modules/efs_sg"
  name                = "${local.project_prefix}-ollama-efs-sg"
  vpc_id              = local.final_vpc_id
  # Allow NFS from the Ollama ECS task security group
  ecs_security_group_id = module.ollama_sg.id
}

# ----------------------------------------------------------------------
# 6. ECS Task Definitions
# ----------------------------------------------------------------------

# Task Definition for all services
resource "aws_ecs_task_definition" "webui_task_definition" {
  for_each                = local.services
  family                  = "${local.project_prefix}-${each.key}-task"
  cpu                     = each.value.cpu
  memory                  = each.value.memory
  network_mode            = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  execution_role_arn      = module.task_execution_role.arn
  task_role_arn           = each.value.task_role

  runtime_platform {
    cpu_architecture = "ARM64"
    operating_system_family = "LINUX"
  }

  #ephemeral_storage {
    # Set to 30 GiB, the default for 4 vCPU tasks is 20 GiB, 
    # but this explicitly ensures space for the 2.7GB image and overhead.
    #size_in_gib = 30 
  #}

  container_definitions = jsonencode([{
    name      = each.key
    image     = "${local.ecr_repositories[each.key].repository_url}:latest"
    cpu       = each.value.cpu
    memory    = each.value.memory
    essential = true
    
    environment = concat(
      [
        for k, v in each.value.environment : { name = k, value = v }
        if k != "API_KEY_SECRET_ARN"  # Exclude secret ARNs from environment
      ],
      [
        { name = "AWS_REGION", value = var.region }
      ]
    )

    secrets = concat(
      each.key == "openwebui" ? [
        {
          name      = "OAUTH_CLIENT_SECRET"
          valueFrom = aws_secretsmanager_secret.cognito_client_secret.arn
        }
      ] : [],
      # Add API key secret for bag and mcpo services
      each.key == "bag" ? [
        {
          name      = "API_KEY"
          valueFrom = aws_secretsmanager_secret.bag_api_key_secret.arn
        }
      ] : [],
      each.key == "mcpo" ? [
        {
          name      = "API_KEY"
          valueFrom = aws_secretsmanager_secret.mcpo_api_key_secret.arn
        },
        {
          name      = "GITLAB_TOKEN"
          valueFrom = aws_secretsmanager_secret.gitlab_token_secret.arn
        },
        {
          name      = "LINEAR_TOKEN"
          valueFrom = aws_secretsmanager_secret.linear_token_secret.arn
        }
      ] : []
    )
    
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        "awslogs-group"         = aws_cloudwatch_log_group.webui_log_group.name
        "awslogs-region"        = var.region
        "awslogs-stream-prefix" = each.key
      }
    }
    
    mountPoints = lookup(each.value, "efs_mount_path", null) != null ? [{
      sourceVolume  = "efs-volume-${each.key}"
      containerPath = each.value.efs_mount_path
      readOnly      = false
    }] : []
    
    portMappings = [{
      containerPort = each.value.port
      protocol      = "tcp"
      # Don't specify hostPort with awsvpc mode
    }]
  }])

  dynamic "volume" {
    for_each = lookup(each.value, "efs_file_system_id", null) != null ? [1] : []
    content {
      name = "efs-volume-${each.key}"
      
      efs_volume_configuration {
        file_system_id     = each.value.efs_file_system_id
        transit_encryption = "ENABLED"
        
        authorization_config {
          access_point_id = aws_efs_access_point.service_ap[each.key].id
          iam             = "ENABLED"
        }
      }
    }
  }
}  

# ----------------------------------------------------------------------
# 7. ECS Services
# ----------------------------------------------------------------------

resource "aws_ecs_service" "webui_service" {
  for_each                            = local.services
  name                                = each.key
  cluster                             = aws_ecs_cluster.webui_cluster.id
  task_definition                     = aws_ecs_task_definition.webui_task_definition[each.key].arn
  launch_type                         = "FARGATE"
  desired_count                       = 1
  deployment_minimum_healthy_percent  = 50
  deployment_maximum_percent          = 200
  force_new_deployment                = true

  # Service Discovery Configuration
  service_registries {
    registry_arn = aws_service_discovery_service.webui_sd_service[each.key].arn
  }

  network_configuration {
    subnets = each.value.subnet_ids
    # Use dynamic module lookup syntax for the EFS SG module.
    # The module name is a concatenation of a prefix and the service key.
    security_groups = [local.sg_module_ids[each.key]]
  }

  # ALB Integration (only for OpenWebUI)
  dynamic "load_balancer" {
    for_each = each.key == "openwebui" ? [1] : []
    content {
      target_group_arn = aws_lb_target_group.webui_tg.arn
      container_name   = "openwebui"
      container_port   = 8080
    }
  }

}

# Service Discovery Service Definition
resource "aws_service_discovery_service" "webui_sd_service" {
  for_each = local.services
  name     = each.key

  dns_config {
    namespace_id = aws_service_discovery_private_dns_namespace.webui_sd_namespace.id
    dns_records {
      ttl  = 10
      type = "A"
    }
    routing_policy = "MULTIVALUE"
  }

  health_check_custom_config {
    failure_threshold = 1
  }
}
