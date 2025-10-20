# API Key secrets for Bedrock Access Gateway
resource "random_password" "bag_api_key" {
  length  = 32
  special = true
}

resource "aws_secretsmanager_secret" "bag_api_key_secret" {
  name_prefix = "bag-api-key-"
}

resource "aws_secretsmanager_secret_version" "bag_api_key_secret_version" {
  secret_id     = aws_secretsmanager_secret.bag_api_key_secret.id
  secret_string = random_password.bag_api_key.result
}

# API Key for MCPO
resource "random_password" "mcpo_api_key" {
  length  = 32
  special = true
}

resource "aws_secretsmanager_secret" "mcpo_api_key_secret" {
  name_prefix = "mcpo-api-key-"
}

resource "aws_secretsmanager_secret_version" "mcpo_api_key_secret_version" {
  secret_id     = aws_secretsmanager_secret.mcpo_api_key_secret.id
  secret_string = random_password.mcpo_api_key.result
}

# GitLab Token Secret
resource "aws_secretsmanager_secret" "gitlab_token_secret" {
  name_prefix = "gitlab-token-"
  description = "GitLab API token for MCPO service"
}

resource "aws_secretsmanager_secret_version" "gitlab_token_secret_version" {
  secret_id = aws_secretsmanager_secret.gitlab_token_secret.id
  # Use variable if provided, otherwise use placeholder
  secret_string = var.gitlab_token != "" ? var.gitlab_token : "placeholder-replace-with-real-gitlab-token"
  
  lifecycle {
    ignore_changes = [secret_string]
  }
}

# Linear Token Secret
resource "aws_secretsmanager_secret" "linear_token_secret" {
  name_prefix = "linear-token-"
  description = "Linear API token for MCPO service"
}

resource "aws_secretsmanager_secret_version" "linear_token_secret_version" {
  secret_id = aws_secretsmanager_secret.linear_token_secret.id
  # Use variable if provided, otherwise use placeholder
  secret_string = var.linear_token != "" ? var.linear_token : "placeholder-replace-with-real-linear-token"
  
  lifecycle {
    ignore_changes = [secret_string]
  }
}

resource "aws_secretsmanager_secret" "cognito_client_secret" {
  name_prefix = "cognito-client-secret-"
}

resource "aws_secretsmanager_secret_version" "cognito_client_secret_version" {
  secret_id     = aws_secretsmanager_secret.cognito_client_secret.id
  secret_string = aws_cognito_user_pool_client.client.client_secret
}
