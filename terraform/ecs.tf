# ----------------------------------------------------------------------
# 1. LOCALS (Consolidated Configuration)
# ----------------------------------------------------------------------

# NOTE: This data source must be here to ensure the EFS mount target 'count' 
# argument is known at plan time. Ensure it is REMOVED from vpc.tf.
data "aws_availability_zones" "az" {
  state = "available"
}

locals {
  project_prefix = var.project_name # Use the variable for consistency

  # ECS Cluster and ALB Naming
  cluster_name = "${local.project_prefix}-cluster"
  alb_name     = "${local.project_prefix}-alb"
  tg_name      = "${local.project_prefix}-target-group"

  # Service Discovery Configuration
  sd_namespace_name = "bedrock.local"

  # ECS Service Definitions (Map for for_each loops)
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
      subnet_ids       = aws_subnet.webui_private_subnets[*].id
      task_role        = module.task_execution_role.arn
      # Only ingress rule needed here is for the external ALB connection
      security_group_ingress = [
        { security_groups = [module.alb_sg.id], port = 8080, protocol = "tcp" }
      ]

      # Container-specific
      image_repo = aws_ecr_repository.openwebui_repository.repository_url
      container_secrets = {
        OPENAI_API_KEY = aws_secretsmanager_secret.bag_api_key_secret.arn
      }
      container_environment = {
        OPENAI_API_BASE_URL = "http://gateway.${local.sd_namespace_name}/api/v1"
      }
      efs_volume = {
        name             = "openwebui-efs-volume"
        mount_path       = "/app/backend/data"
        file_system_id   = aws_efs_file_system.efs_filesystem.id
      }
      alb_enabled = true
      sd_enabled  = false
    },
    # ------------------------------------------------------------------
    # bag service
    # ------------------------------------------------------------------
    bag = {
      name             = "bedrock-access-gateway"
      port             = 80
      cpu              = 512
      memory           = 1024
      subnet_ids       = aws_subnet.module_private_subnets[*].id
      task_role        = module.bag_service_role.arn
      security_group_ingress = []
      image_repo = aws_ecr_repository.bag_repository.repository_url
      container_secrets = {
        API_KEY = aws_secretsmanager_secret.bag_api_key_secret.arn
      }
      container_environment = {}
      efs_volume = null
      alb_enabled = false
      sd_enabled  = true
      sd_name     = "gateway"
    },
    # ------------------------------------------------------------------
    # mcpo service
    # ------------------------------------------------------------------
    mcpo = {
      name             = "mcpo"
      port             = 80
      cpu              = 512
      memory           = 1024
      subnet_ids       = aws_subnet.module_private_subnets[*].id
      task_role        = module.task_execution_role.arn
      security_group_ingress = []
      image_repo = aws_ecr_repository.mcpo_repository.repository_url
      container_secrets = {
        API_KEY                     = aws_secretsmanager_secret.mcpo_api_key_secret.arn
        GITLAB_PERSONAL_ACCESS_TOKEN = aws_secretsmanager_secret.gitlab_token_secret.arn
        LINEAR_API_KEY              = aws_secretsmanager_secret.linear_token_secret.arn
      }
      container_environment = {}
      efs_volume = null
      alb_enabled = false
      sd_enabled  = true
      sd_name     = "mcpo"
    }
  }
}

# ----------------------------------------------------------------------
# 2. ECS CLUSTER & CAPACITY
# ----------------------------------------------------------------------

resource "aws_ecs_cluster" "ecs_cluster" {
  name = local.cluster_name
}

resource "aws_ecs_cluster_capacity_providers" "ecs_cluster_capacity_provider" {
  cluster_name       = aws_ecs_cluster.ecs_cluster.name
  capacity_providers = ["FARGATE"]
}

# ----------------------------------------------------------------------
# 3. APPLICATION LOAD BALANCER (ALB)
# ----------------------------------------------------------------------

module "alb_sg" {
  source = "./modules/security_group"

  name   = "${local.project_prefix}-alb-sg"
  vpc_id = aws_vpc.default.id

  # Simplified egress (all)
  cidr_egresses = [{ cidr_blocks = ["0.0.0.0/0"], port = 0, protocol = "-1" }]

  # Simplified Ingress (HTTP/HTTPS from anywhere)
  cidr_ingresses = [
    { cidr_blocks = ["0.0.0.0/0"], port = 80, protocol = "tcp" },
    { cidr_blocks = ["0.0.0.0/0"], port = 443, protocol = "tcp" }
  ]
}

resource "aws_lb" "alb" {
  name               = local.alb_name
  internal           = false
  load_balancer_type = "application"
  security_groups    = [module.alb_sg.id]
  subnets            = aws_subnet.public_subnets[*].id
}

resource "aws_lb_target_group" "alb_target_group" {
  name        = local.tg_name
  port        = 80
  protocol    = "HTTP"
  vpc_id      = aws_vpc.default.id
  target_type = "ip"

  health_check {
    path                = "/"
    interval            = 45
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 2
    matcher             = "200"
  }
}

resource "aws_lb_listener" "alb_listener_http" {
  load_balancer_arn = aws_lb.alb.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.alb_target_group.arn
  }
}

# ----------------------------------------------------------------------
# 4. ECS SERVICE INFRASTRUCTURE (DRY - Using for_each)
# ----------------------------------------------------------------------

# Consolidated Security Group for all internal modules/services
module "ecs_module_sg" {
  source = "./modules/security_group"
  name   = "${local.project_prefix}-module-sg"
  vpc_id = aws_vpc.default.id

  cidr_egresses = [{ cidr_blocks = ["0.0.0.0/0"], port = 0, protocol = "-1" }]

  # CRITICAL FIX: Wrap the merge result with values() to convert the map back to a list
  # This fixes the "list of object required" error while keeping the map structure 
  # for static key generation, which fixes the underlying dependency error.
  security_group_ingresses = values(merge(
    # External Ingress rules (from ALB to openwebui:8080)
    {
      for idx, rule in flatten([for name, svc in local.services : svc.security_group_ingress if length(svc.security_group_ingress) > 0]) : "external_ingress_${idx}" => rule
    },
    # Inter-service rules (Self-reference)
    {
      self_bag  = { security_groups = ["self"], port = 80, protocol = "tcp" },
      self_webui = { security_groups = ["self"], port = 8080, protocol = "tcp" }
    }
  ))
}

# Task Definitions
resource "aws_ecs_task_definition" "task_definition" {
  for_each = local.services

  family                 = each.value.name
  network_mode           = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  memory                 = each.value.memory
  cpu                    = each.value.cpu
  execution_role_arn     = module.task_execution_role.arn
  task_role_arn          = each.value.task_role

  runtime_platform {
    cpu_architecture    = "ARM64"
    operating_system_family = "LINUX"
  }

  # EFS Volume definition 
  dynamic "volume" {
    for_each = each.value.efs_volume != null ? [each.value.efs_volume] : []
    content {
      name = volume.value.name
      efs_volume_configuration {
        file_system_id     = volume.value.file_system_id
        root_directory     = "/"
        transit_encryption = "ENABLED"
      }
    }
  }

  container_definitions = jsonencode([
    {
      name      = each.key
      image     = "${each.value.image_repo}:latest"
      essential = true
      
      # Basic Configuration
      portMappings = [{
        containerPort = each.value.port
        hostPort      = each.value.port
        protocol      = "tcp"
      }]

      environment = [
        for k, v in each.value.container_environment : { name = k, value = v }
      ]
      secrets = [
        for k, v in each.value.container_secrets : { name = k, valueFrom = v }
      ]

      logConfiguration = {
        logDriver = "awslogs",
        options = {
          awslogs-group         = "/ecs/${local.cluster_name}/${each.key}"
          awslogs-region        = var.region
          awslogs-create-group  = "true"
          awslogs-stream-prefix = "ecs"
        }
      }

      # EFS Mount Point definition
      mountPoints = each.value.efs_volume != null ? [{
        containerPath = each.value.efs_volume.mount_path
        sourceVolume  = each.value.efs_volume.name # References the 'volume' defined above
        readOnly      = lookup(each.value.efs_volume, "read_only", false)
      }] : []
    }
  ])
}

# ECS Services
resource "aws_ecs_service" "ecs_service" {
  for_each = local.services

  name                     = each.value.name
  cluster                  = aws_ecs_cluster.ecs_cluster.id
  task_definition          = aws_ecs_task_definition.task_definition[each.key].arn
  desired_count            = 1
  launch_type              = "FARGATE"
  force_new_deployment     = true
  enable_execute_command = each.key == "openwebui" ? true : false
  network_configuration {
    subnets          = each.value.subnet_ids
    security_groups  = [module.ecs_module_sg.id] # Use the consolidated SG module
    # Only assign public IP to the mcpo service since it needs to connect to external Gitlab/Linear
    assign_public_ip = each.key == "mcpo" ? true : false 
  }

  # Load Balancer Integration
  dynamic "load_balancer" {
    for_each = each.value.alb_enabled ? [1] : []
    content {
      target_group_arn = aws_lb_target_group.alb_target_group.arn
      container_name   = each.key
      container_port   = each.value.port
    }
  }

  # Service Discovery Integration
  dynamic "service_registries" {
    for_each = each.value.sd_enabled ? [1] : []
    content {
      registry_arn = aws_service_discovery_service.sd_discovery_service[each.key].arn
    }
  }
}

# ----------------------------------------------------------------------
# 5. EFS (Cleaned Up)
# ----------------------------------------------------------------------

# EFS Security Group
module "efs_sg" {
  source = "./modules/efs_sg" 
  name   = "webui-bedrock-efs-sg"
  vpc_id = aws_vpc.default.id

  # CRITICAL: Pass the ECS Security Group ID. 
  ecs_security_group_id = module.ecs_module_sg.id
}

# Define the EFS File System
resource "aws_efs_file_system" "efs_filesystem" {
  creation_token  = "${local.project_prefix}-efs"
  encrypted       = true
  throughput_mode = "elastic"

  # FIX: Define each lifecycle transition in its own separate block
  lifecycle_policy {
    transition_to_ia = "AFTER_30_DAYS"
  }

  lifecycle_policy {
    transition_to_archive = "AFTER_90_DAYS"
  }
}

# EFS Mount Targets (This block is kept and corrected)
resource "aws_efs_mount_target" "efs_mount" {
  # CRITICAL FIX: Change count to rely on the data source length (always known at plan time)
  count = length(data.aws_availability_zones.az.names)

  file_system_id  = aws_efs_file_system.efs_filesystem.id
  # Index the subnet list using the known count index
  subnet_id       = aws_subnet.webui_private_subnets[count.index].id
  
  # Assuming 'efs_sg' module exposes 'security_group_id' as an output.
  security_groups = [module.efs_sg.security_group_id] 
}

# ----------------------------------------------------------------------
# 6. SERVICE DISCOVERY (DRY - Using for_each)
# ----------------------------------------------------------------------

resource "aws_service_discovery_private_dns_namespace" "sd_dns_namespace" {
  name = local.sd_namespace_name
  vpc  = aws_vpc.default.id
}

resource "aws_service_discovery_service" "sd_discovery_service" {
  for_each = {
    for k, v in local.services : k => v
    if v.sd_enabled == true
  }

  name = each.value.sd_name

  dns_config {
    namespace_id = aws_service_discovery_private_dns_namespace.sd_dns_namespace.id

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

# ----------------------------------------------------------------------
# 7. IAM ROLES (Minimal Changes - Consolidated to use local.project_prefix)
# ----------------------------------------------------------------------

data "aws_iam_policy_document" "task_execution_policy" {
  statement {
    actions   = ["logs:CreateLogGroup"]
    resources = ["arn:aws:logs:${var.region}:*:*"]
  }

  statement {
    actions = ["secretsmanager:GetSecretValue"]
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

module "task_execution_role" {
  source  = "./modules/iam_role"
  name    = "${local.cluster_name}-task-execution-role"
  service = ["ecs-tasks.amazonaws.com"]
  managed_policy_arns = [
    "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy",
    aws_iam_policy.task_execution_policy.arn
  ]
}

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

module "bag_service_role" {
  source            = "./modules/iam_role"
  name              = "${local.cluster_name}-bag-service-role"
  service           = ["ecs-tasks.amazonaws.com"]
  managed_policy_arns = [aws_iam_policy.bag_service_policy.arn]
}
