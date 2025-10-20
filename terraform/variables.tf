variable "account_id" {
  description = "AWS Account ID"
  type        = string
}

variable "region" {
  description = "AWS Region (Main infrastructure region: ap-southeast-2)"
  type        = string
  default     = "ap-southeast-2"
}

variable "project_name" {
  description = "A unique identifier for the project."
  type        = string
  default     = "webui-bedrock"
}

variable "profile" {
  description = "AWS Profile"
  type        = string
}

# --- AWS Configuration (Global Region for CloudFront, WAF, ACM)
variable "aws_region_global" {
  description = "The AWS region for global services (ACM, CloudFront, WAF). Must be us-east-1."
  type        = string
  default     = "us-east-1"
}

# Global Certificate ARN (us-east-1) - Used for CloudFront
variable "global_acm_arn" {
  description = "Existing ARN of the global ACM certificate (us-east-1). If blank, a new one will be created."
  type        = string
  default     = ""
}

# Regional Certificate ARN (e.g., ap-southeast-2) - Used for ALB
variable "regional_acm_arn" {
  description = "Existing ARN of the regional ACM certificate. If blank, a new one will be created."
  type        = string
  default     = ""
}

# --- Domain & DNS Configuration ---
variable "domain_name" {
  description = "The root domain name (e.g., smartwrx.org)."
  type        = string
}

variable "subdomain_name" {
  description = "The subdomain to be used for the web UI (e.g., dev)."
  type        = string
  default     = "dev"
}

# --- VPC ID Reference (Conditional) ---
variable "vpc_id" {
  description = "The ID of the existing VPC to deploy resources into. If empty (''), a new VPC is created."
  type        = string
  default     = "" # Default to empty string
}

# NEW: Control variable for conditional VPC creation. Set by deploy.sh.
variable "create_vpc" {
  description = "If true, a new VPC will be created. Set by the deploy script based on vpc_id."
  type        = bool
}

# --- Cognito & SAML SSO Configuration ---
variable "cognito_user_pool_name" {
  description = "Name for the new Cognito User Pool."
  type        = string
  default     = "webui-sso-pool"
}

# This is the URL provided by Google Workspace after the SAML app is configured.
# It is injected by the saml_automation.sh script during the deployment process.
variable "saml_idp_metadata_content" {
  description = "The XML content of google idp metadata for sso configuration."
  type        = string
  default     = ""
}

# --- Automation Credentials (Used by deploy.sh for SAML setup) ---
variable "google_admin_user" {
  description = "The Google Workspace admin account email for API access."
  type        = string
}

variable "aws_secret_name_google_password" {
  description = "The AWS Secrets Manager name holding the Google Workspace admin password."
  type        = string
}

# --- MCPO Service Integration Tokens (Optional) ---
variable "gitlab_token" {
  description = "GitLab API token for MCPO service. If not provided, a placeholder will be used that must be updated manually."
  type        = string
  default     = ""
  sensitive   = true
}

variable "linear_token" {
  description = "Linear API token for MCPO service. If not provided, a placeholder will be used that must be updated manually."
  type        = string
  default     = ""
  sensitive   = true
}
