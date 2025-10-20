# --- NEW OUTPUTS FOR ALB AND CLOUDFRONT/SSO ARCHITECTURE ---

# 1. NEW ALB/Target Group Outputs
output "alb_arn" {
  description = "The ARN of the newly created Application Load Balancer."
  value       = aws_lb.webui_alb.arn
}

output "webui_target_group_arn" {
  description = "The ARN of the Target Group pointing to the web UI ECS service."
  value       = aws_lb_target_group.webui_tg.arn
}

# 2. REQUIRED MANUAL STEP: DNS Delegation
output "local_hosted_zone_ns_servers" {
  description = "The NS servers of the local delegated Hosted Zone (dev.openwebui.smartwrx.org)."
  value       = local.final_zone_name_servers
}

# 3. Application Access URL
output "webui_sso_url" {
  description = "The final HTTPS URL (dev.smartwrx.org) to access your web UI via CloudFront, protected by WAF and SAML SSO."
  value       = "https://${local.fqdn}"
}

# 4. Cognito SP Metadata (For Google Workspace SAML App Setup)
output "cognito_sp_acs_url" {
  description = "The Assertion Consumer Service (ACS) URL for the Cognito User Pool Client. This is the SAML Destination URL in Google."
  value       = "https://${aws_cognito_user_pool_domain.domain.domain}.auth.${var.region}.amazoncognito.com/saml2/idpresponse"
  sensitive   = true
}

output "cognito_sp_entity_id" {
  description = "The Service Provider (SP) Entity ID (Audience) for the Cognito User Pool Client. This is the Audience URL in Google."
  value       = "urn:amazon:cognito:sp:${aws_cognito_user_pool.pool.id}"
}

output "cognito_sp_signout_url" {
  description = "The Single Logout Service URL (SLO) for the Cognito User Pool Client."
  value       = "https://${aws_cognito_user_pool_domain.domain.domain}.auth.${var.region}.amazoncognito.com/saml2/logout"
}

# CloudFront Distribution Information
output "cloudfront_distribution_id" {
  value       = aws_cloudfront_distribution.sso_webui.id
  description = "CloudFront distribution ID"
}

output "cloudfront_distribution_domain" {
  value       = aws_cloudfront_distribution.sso_webui.domain_name
  description = "CloudFront distribution domain name"
}

output "cloudfront_distribution_url" {
  value       = "https://${aws_cloudfront_distribution.sso_webui.domain_name}"
  description = "CloudFront distribution URL"
}

# Manual invalidation command
output "cloudfront_invalidation_command" {
  value       = "aws cloudfront create-invalidation --distribution-id ${aws_cloudfront_distribution.sso_webui.id} --paths '/*' --profile ${var.profile} --region us-east-1"
  description = "Command to manually invalidate CloudFront cache"
}

# Invalidation status check command
output "cloudfront_check_invalidations_command" {
  value       = "aws cloudfront list-invalidations --distribution-id ${aws_cloudfront_distribution.sso_webui.id} --profile ${var.profile} --region us-east-1"
  description = "Command to check CloudFront invalidation status"
}
