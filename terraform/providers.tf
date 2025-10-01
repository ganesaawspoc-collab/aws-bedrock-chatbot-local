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

provider "aws" {
  region  = var.region
  profile = var.profile # Uses the profile variable if defined in terraform/variables.tf
}

# The random_integer resource is kept as it was in your previous configuration
resource "random_integer" "timestamp" {
  min = 1000
  max = 9999
}
