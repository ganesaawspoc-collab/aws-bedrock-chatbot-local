# New data block, conditionally fetching AZs only if we are creating a VPC
data "aws_availability_zones" "az" {
  count = var.create_vpc ? 1 : 0
  state = "available"
}

locals {
  # Use the data source only when it's available (count > 0)
  availability_zones = var.create_vpc ? data.aws_availability_zones.az[0].names : []
  # vpc_cidr           = "192.168.0.0/16"
}

# VPC
resource "aws_vpc" "default" {
  count = var.create_vpc ? 1 : 0

  cidr_block           = local.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags = {
    Name = "${var.project_name}-vpc"
  }
}

# Default Security Group
resource "aws_default_security_group" "default_sg" {
  count  = var.create_vpc ? 1 : 0
  vpc_id = aws_vpc.default[0].id
  # ADDED: Tagging for project name
  tags = {
    Name = "${var.project_name}-default-sg"
  }
}

# Subnets (Three types)
resource "aws_subnet" "public_subnets" {
  count = var.create_vpc ? length(local.availability_zones) : 0

  vpc_id                  = aws_vpc.default[0].id
  cidr_block              = cidrsubnet(local.vpc_cidr, 4, count.index)
  availability_zone       = local.availability_zones[count.index]
  map_public_ip_on_launch = true
  tags = {
    Name = "${var.project_name}-public-subnet-${local.availability_zones[count.index]}",
    Type = "Public"
  }
}

resource "aws_subnet" "webui_private_subnets" {
  count = var.create_vpc ? length(local.availability_zones) : 0

  vpc_id            = aws_vpc.default[0].id
  cidr_block        = cidrsubnet(local.vpc_cidr, 4, count.index + length(local.availability_zones))
  availability_zone = local.availability_zones[count.index]
  tags = {
    Name = "${var.project_name}-webui-private-subnet-${local.availability_zones[count.index]}",
    Type = "Private"
  }
}

resource "aws_subnet" "module_private_subnets" {
  count = var.create_vpc ? length(local.availability_zones) : 0

  vpc_id            = aws_vpc.default[0].id
  cidr_block        = cidrsubnet(local.vpc_cidr, 4, count.index + 2 * length(local.availability_zones))
  availability_zone = local.availability_zones[count.index]
  tags = {
    Name = "${var.project_name}-module-private-subnet-${local.availability_zones[count.index]}",
    Type = "Private"
  }
}

# Internet Gateway
resource "aws_internet_gateway" "igw" {
  count = var.create_vpc ? 1 : 0
  vpc_id = aws_vpc.default[0].id
  # FIX: Added tags to rename the Internet Gateway to webui-bedrock-igw
  tags = {
    Name = "${var.project_name}-igw"
  }
}

resource "aws_route_table" "public_route_table" {
  count = var.create_vpc ? 1 : 0
  vpc_id = aws_vpc.default[0].id
  tags = {
    Name = "${var.project_name}-rt-public"
  }
}

resource "aws_route" "igw_route" {
  count		     = var.create_vpc ? 1 : 0
  route_table_id     = aws_route_table.public_route_table[0].id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id         = aws_internet_gateway.igw[0].id
}

resource "aws_route_table_association" "public_rt_association" {
  count = var.create_vpc ? length(local.availability_zones) : 0

  route_table_id = aws_route_table.public_route_table[0].id
  subnet_id      = aws_subnet.public_subnets[count.index].id
}

# NAT Gateway (Requires EIP and relies on first public subnet)
resource "aws_eip" "eip" {
  count = var.create_vpc ? 1 : 0
  # FIX: Replaced deprecated 'vpc = true' with 'domain = "vpc"'
  domain = "vpc"
  # ADDED: Tagging for project name
  tags = {
    Name = "${var.project_name}-eip"
  }
}

resource "aws_nat_gateway" "natgw" {
  count         = var.create_vpc ? 1 : 0
  allocation_id = aws_eip.eip[0].allocation_id
  subnet_id     = aws_subnet.public_subnets[0].id
  depends_on    = [aws_internet_gateway.igw]
  tags = {
    Name = "${var.project_name}-natgw"
  }
}

resource "aws_route_table" "private_route_table" {
  count = var.create_vpc ? length(local.availability_zones) : 0

  vpc_id = aws_vpc.default[0].id
  tags = {
    Name = "${var.project_name}-rt-private-${count.index}"
  }
}

resource "aws_route" "private_nat_route" {
  count = var.create_vpc ? length(local.availability_zones) : 0

  route_table_id     = aws_route_table.private_route_table[count.index].id
  destination_cidr_block = "0.0.0.0/0"
  nat_gateway_id     = aws_nat_gateway.natgw[0].id
}

resource "aws_route_table_association" "private_rt_association_webui" {
  count = var.create_vpc ? length(local.availability_zones) : 0

  route_table_id = aws_route_table.private_route_table[count.index].id
  subnet_id      = aws_subnet.webui_private_subnets[count.index].id
}

resource "aws_route_table_association" "private_rt_association_module" {
  count = var.create_vpc ? length(local.availability_zones) : 0

  route_table_id = aws_route_table.private_route_table[count.index].id
  subnet_id      = aws_subnet.module_private_subnets[count.index].id
}

# ----------------------------------------------------------------------
# NULL RESOURCE: Forces Dependency Resolution
# ----------------------------------------------------------------------
# This resource exists only when the VPC is created. It forces the ALB 
# (which depends on it) to wait for the public route table association to finish.
resource "null_resource" "public_route_ready" {
  count = var.create_vpc ? 1 : 0
  
  # This dependency forces the null_resource to wait for all public subnets 
  # to be correctly associated with the IGW route table.
  depends_on = [
    aws_route_table_association.public_rt_association
  ]
}

# VPC Endpoints (Policy Documents are data sources and do not need counting)
data "aws_iam_policy_document" "secretsmanager_endpoint_policy" {
  statement {
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = [var.account_id]
    }
    actions   = ["secretsmanager:GetSecretValue"]
    resources = ["arn:aws:secretsmanager:*:${var.account_id}:secret:*"]
  }
}

data "aws_iam_policy_document" "logs_endpoint_policy" {
  statement {
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = [var.account_id]
    }
    actions = [
      "logs:CreateLogGroup",
      "logs:CreateLogStream",
      "logs:PutLogEvents",
      "logs:DescribeLogGroups",
      "logs:CreateExportTask",
      "logs:DescribeExportTasks",
      "logs:ListTagsLogGroup"
    ]
    resources = ["*"]
  }
}
data "aws_iam_policy_document" "kms_endpoint_policy" {
  statement {
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = [var.account_id]
    }
    actions = [
      "kms:Decrypt",
      "kms:Encrypt",
      "kms:GenerateDataKey*",
      "kms:Sign"
    ]
    resources = [
      "arn:aws:kms:*:${var.account_id}:key/*"
    ]
  }
}

# VPC Endpoints Module
module "vpc_interface_endpoints" {
  count = var.create_vpc ? 1 : 0
  source = "./modules/vpc_endpoints_interface"

  region = var.region

  vpc = {
    id         = aws_vpc.default[0].id
    cidr       = local.vpc_cidr
    subnet_ids = aws_subnet.module_private_subnets[*].id
  }

  vpc_interface_endpoints = [
    {
      name = "bedrock"
    },
    {
      name = "bedrock-runtime"
    },
    {
      name = "elasticfilesystem"
    },
    {
      name = "elasticfilesystem-fips"
    },
    {
      name    = "secretsmanager"
      policy  = data.aws_iam_policy_document.secretsmanager_endpoint_policy.json
    },
    {
      name = "ecr.api"
    },
    {
      name = "ecr.dkr"
    },
    {
      name    = "logs"
      policy  = data.aws_iam_policy_document.logs_endpoint_policy.json
    },
    {
      name    = "kms"
      policy  = data.aws_iam_policy_document.kms_endpoint_policy.json
    }
  ]
}
