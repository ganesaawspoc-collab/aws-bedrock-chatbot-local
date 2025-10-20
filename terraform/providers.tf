terraform {
  required_version = ">= 1.1.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.52.0"
    }
    null = {
      source  = "hashicorp/null"
      version = ">= 3.2.4"
    }
    random = {
      source  = "hashicorp/random"
      version = ">= 3.7.2"
    }
  }

  # The backend configuration is intentionally omitted here.
  # It is passed dynamically via the '-backend-config' flag in deploy.sh.
}

data "aws_caller_identity" "current" {}

# Default Provider (no alias) - Required for resources without explicit provider
provider "aws" {
  region  = var.region
  profile = var.profile
}

# Default Provider (for main region, e.g., ap-southeast-2)
provider "aws" {
  # CRITICAL FIX: Add explicit 'main' alias for regional resources
  alias   = "main"
  region  = var.region
  profile = var.profile
}

# Provider for Global Services (e.g., CloudFront, ACM)
provider "aws" {
  alias   = "global"
  region  = var.aws_region_global # Should be us-east-1 for CloudFront/ACM
  profile = var.profile
}

# The random_integer resource is kept as it was in your previous configuration
resource "random_integer" "timestamp" {
  min = 1000
  max = 9999
}
