# ----------------------------------------------------------------------
# Data Sources for Existing Subnets (Only run if we are using an existing VPC)
# ----------------------------------------------------------------------

# Data Source for Existing Public Subnets
data "aws_subnets" "public" {
  count = var.vpc_id != "" ? 1 : 0

  filter {
    name   = "vpc-id"
    values = [var.vpc_id]
  }

  filter {
    name   = "map-public-ip-on-launch"
    values = ["true"]
  }
}

# Data source to look up existing private webui subnets if using existing VPC
data "aws_subnets" "webui_private" {
  count = var.vpc_id != "" ? 1 : 0

  filter {
    name   = "vpc-id"
    values = [var.vpc_id]
  }

  tags = {
    Name = "${var.project_name}-webui-private-subnet-*"
  }
}

# Data source to look up existing private module subnets if using existing VPC
data "aws_subnets" "module_private" {
  count = var.vpc_id != "" ? 1 : 0

  filter {
    name   = "vpc-id"
    values = [var.vpc_id]
  }

  tags = {
    Name = "${var.project_name}-module-private-subnet-*"
  }
}

# ----------------------------------------------------------------------
# Unified references for networking values based on the 'create_vpc' flag
# CRITICAL: These locals are now the centralized source of truth for all network IDs
# ----------------------------------------------------------------------

locals {
  project_prefix = var.project_name

  # Centralized VPC ID reference (Requires aws_vpc.default to be defined in vpc.tf)
  final_vpc_id = var.create_vpc ? aws_vpc.default[0].id : var.vpc_id

  # Compute whether we're creating a new VPC
  create_vpc = var.create_vpc

  # Unified Public Subnets
  public_subnet_id_list = var.create_vpc ? aws_subnet.public_subnets[*].id : data.aws_subnets.public[0].ids

  # Unified WebUI Private Subnets (Used by OpenWebUI and Ollama)
  webui_private_subnet_id_list = var.create_vpc ? aws_subnet.webui_private_subnets[*].id : data.aws_subnets.webui_private[0].ids

  # Use the VPC's main CIDR for egress, which is always available (defined in vpc.tf)
  webui_private_subnet_cidr_list = [local.vpc_cidr] 

  # Unified WebUI Private Subnet CIDRs
  #webui_private_subnet_cidr_list = var.create_vpc ? aws_subnet.webui_private_subnets[*].cidr_block : data.aws_subnets.webui_private[0].cidr_blocks

  vpc_cidr = var.create_vpc ? "192.168.0.0/16" : data.aws_vpc.existing[0].cidr_block

  # Unified Module Private Subnets (Used by BAG and MCPO)
  module_private_subnet_id_list = var.create_vpc ? aws_subnet.module_private_subnets[*].id : data.aws_subnets.module_private[0].ids
}

data "aws_vpc" "existing" {
  count = var.create_vpc ? 0 : 1
  id    = var.vpc_id
}

#####################################################################
# ALB Security Group
#####################################################################

# Security Group for the Application Load Balancer
module "alb_sg" {
  source = "./modules/security_group"
  name   = "${local.project_prefix}-alb-sg"
  vpc_id = local.final_vpc_id

  # Ingress: Allow traffic from anywhere (0.0.0.0/0) on port 443 (from CloudFront)
  cidr_ingresses = {
    "https-443" = {
      cidr_blocks = ["0.0.0.0/0"]
      port        = 443
      protocol    = "tcp"
    }
    # Also allow HTTP for health checks if needed
    "http-80" = {
      cidr_blocks = ["0.0.0.0/0"]
      port        = 80
      protocol    = "tcp"
    }
  }

  # Egress: Allow outbound to the private webui subnets on the webui port (8080)
  cidr_egresses = {
    "to-ecs-8080" = {
      cidr_blocks = [local.vpc_cidr]
      port        = 8080
      protocol    = "tcp"
    }
    # Allow all outbound for HTTPS connections
    "https-outbound" = {
      cidr_blocks = ["0.0.0.0/0"]
      port        = 443
      protocol    = "tcp"
    }
  }
}

#####################################################################
# Application Load Balancer (ALB)
#####################################################################

# 1. Create the Internet-facing ALB
resource "aws_lb" "webui_alb" {
  name                 = "${local.project_prefix}-alb"
  internal             = false
  load_balancer_type   = "application"

  # Use the dedicated SG
  security_groups      = [module.alb_sg.id]
  # ALB must be deployed to public subnets
  subnets              = local.public_subnet_id_list

  enable_deletion_protection = false

  tags = {
    Name = "${local.project_prefix}-alb"
  }
  depends_on = [
    null_resource.public_route_ready
  ]
}

# 2. Create the Target Group for the WebUI ECS Service
resource "aws_lb_target_group" "webui_tg" {
  name     = "${local.project_prefix}-tg"
  port     = 8080 # OpenWebUI container port
  protocol = "HTTP"
  target_type = "ip"

  # Use the unified local variable for VPC ID
  vpc_id   = local.final_vpc_id

  health_check {
    path                = "/"
    port                = "traffic-port"
    protocol            = "HTTP"
    matcher             = "200-299"
    interval            = 30
    timeout             = 10
    healthy_threshold   = 2
    unhealthy_threshold = 10
  }

  deregistration_delay = 30

  tags = {
    Name = "${local.project_prefix}-webui-tg"
  }
}
