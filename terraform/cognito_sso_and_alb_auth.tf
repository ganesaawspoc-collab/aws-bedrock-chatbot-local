#####################################################################
# Cognito User Pool (ap-southeast-2)
#####################################################################

# 1. Cognito User Pool
resource "aws_cognito_user_pool" "pool" {
  provider = aws.main
  name     = var.cognito_user_pool_name

  auto_verified_attributes = ["email"]
  username_attributes      = ["email"]

  schema {
    name                = "email"
    attribute_data_type = "String"
    required            = true
    mutable             = true
  }

  user_pool_add_ons {
    advanced_security_mode = "OFF"
  }
}

# 2. Cognito User Pool Domain
resource "aws_cognito_user_pool_domain" "domain" {
  provider     = aws.main
  # Uses the fqdn local defined in acm_waf_cloudfront.tf
  domain       = "auth-${replace(local.fqdn, ".", "-")}"
  user_pool_id = aws_cognito_user_pool.pool.id
}

# 3. SAML Identity Provider (IdP) for Google Workspace
resource "aws_cognito_identity_provider" "saml_idp" {
  provider = aws.main

  # 1: The condition must check the CONTENT variable (saml_idp_metadata_content), 
  # which holds the XML string, not the PATH variable.
  count = var.saml_idp_metadata_content != "" ? 1 : 0

  user_pool_id   = aws_cognito_user_pool.pool.id
  provider_name  = "GoogleWorkspaceSAML"
  provider_type  = "SAML"

  provider_details = {
    # Use MetadataContent, and set its value to the CONTENT variable.
    # This variable holds the raw XML string read by the shell script.
    MetadataFile = var.saml_idp_metadata_content
  }

  attribute_mapping = {
    email    = "http://schemas.xmlsoap.org/ws/2005/05/identity/claims/emailaddress"
    username = "http://schemas.xmlsoap.org/ws/2005/05/identity/claims/emailaddress"
  }
}

# 4. Cognito User Pool Client (App Registration)
resource "aws_cognito_user_pool_client" "client" {
  provider                             = aws.main
  name                                 = "webui-saml-client"
  user_pool_id                         = aws_cognito_user_pool.pool.id
  generate_secret                      = true
  allowed_oauth_flows_user_pool_client = true
  allowed_oauth_flows                  = ["code", "implicit"]
  #allowed_oauth_scopes                 = ["openid", "email", "profile", "aws.cognito.signin.user.admin"]
  allowed_oauth_scopes                 = ["openid", "email", "profile"]

  # Conditionally build the supported providers list. 
  # Use the CONTENT variable to determine if the SAML provider was created.
  supported_identity_providers = concat(
    ["COGNITO"],
    var.saml_idp_metadata_content != "" ? [aws_cognito_identity_provider.saml_idp[0].provider_name] : []
  )

  # Uses the fqdn local defined in acm_waf_cloudfront.tf
callback_urls = [
    "https://${local.fqdn}/oauth/callback",
    "https://${aws_cloudfront_distribution.sso_webui.domain_name}/oauth/callback"
  ]

  logout_urls = [
    "https://${local.fqdn}/",
    "https://${aws_cloudfront_distribution.sso_webui.domain_name}/"
  ]  

  # IMPORTANT: Allow refresh tokens for better UX
  refresh_token_validity         = 30
  access_token_validity          = 60
  id_token_validity              = 60
  token_validity_units {
    refresh_token = "days"
    access_token  = "minutes"
    id_token      = "minutes"
  }

  # Prevent accidental deletion
  prevent_user_existence_errors = "ENABLED"

  depends_on = [
    aws_cognito_user_pool_domain.domain,
    aws_cognito_identity_provider.saml_idp,
    aws_cloudfront_distribution.sso_webui
  ]
}

#####################################################################
# Regional ACM Certificate Lookup and Creation (ap-southeast-2)
#####################################################################

# Local variables for conditional creation and final ARN

locals {
  # Flag: TRUE if the user provided an existing ARN, FALSE if we need to create one.
  regional_cert_exists = var.regional_acm_arn != ""

  # Use the provided ARN if it exists, otherwise use the ARN from the resource being created.
  regional_cert_arn    = local.regional_cert_exists ? var.regional_acm_arn : try(aws_acm_certificate.regional_cert[0].arn, "")
}

# 1. Get Route 53 Zone ID (Required for DNS validation records)
data "aws_route53_zone" "regional_fqdn_zone" {
  name         = "${local.fqdn}."
  private_zone = false
}

# 2. Certificate required for ALB, must be in the same region (ap-southeast-2).
resource "aws_acm_certificate" "regional_cert" {
  # Create only if our check failed (count=1 if local.regional_cert_exists is false)
  count             = local.regional_cert_exists ? 0 : 1
  provider          = aws.main
  domain_name       = local.fqdn
  validation_method = "DNS"
  lifecycle {
    create_before_destroy = true
  }
}


/*
# 3. Add CNAME records in Route53 host zone for local.fqdn
resource "aws_route53_record" "regional_cert_validation_records" {

  # Create records ONLY if we created the cert (count = 1)
  count    = local.regional_cert_exists ? 0 : length(aws_acm_certificate.regional_cert[0].domain_validation_options)
  provider = aws.main

  # Use the Zone ID retrieved from the data lookup on the FQDN
  zone_id  = data.aws_route53_zone.regional_fqdn_zone.zone_id

  # The name comes from the ACM certificate's Domain Validation Options (DVOs)
  name     = aws_acm_certificate.regional_cert[0].domain_validation_options[count.index].resource_record_name

  # The type must be CNAME
  type     = aws_acm_certificate.regional_cert[0].domain_validation_options[count.index].resource_record_type

  # The value is the target provided by ACM
  records  = [
    aws_acm_certificate.regional_cert[0].domain_validation_options[count.index].resource_record_value
  ]
  ttl      = 60
}

# 4. Complete ACM DNS Validation
resource "aws_acm_certificate_validation" "regional_cert_validation" {
  # Create validation only if we created the cert
  count             = length(aws_acm_certificate.regional_cert) > 0 ? 1 : 0
  provider          = aws.main
  certificate_arn   = local.regional_cert_arn

  # Ensure validation only runs when cert is created
  validation_record_fqdns = [for record in aws_route53_record.regional_cert_validation_records : record.fqdn]

  timeouts {
    create = "20m"
  }

  depends_on = [
    aws_route53_record.regional_cert_validation_records,
    aws_route53_record.child_zone_delegation  # Ensure delegation is complete
  ]

}

*/
#####################################################################
# ALB Listener Creation and SAML Configuration
#####################################################################
# Simplified HTTPS Listener - Authentication handled by OpenWebUI
resource "aws_lb_listener" "https_listener" {
  provider          = aws.main
  load_balancer_arn = aws_lb.webui_alb.arn
  port              = 443
  protocol          = "HTTPS"
  certificate_arn   = local.regional_cert_arn
  ssl_policy        = "ELBSecurityPolicy-2016-08"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.webui_tg.arn
  }

  depends_on = [
    aws_acm_certificate_validation.regional_cert_validation
  ]
}

# HTTP Listener - Redirect to HTTPS (not forward)
resource "aws_lb_listener" "http_listener" {
  provider          = aws.main
  load_balancer_arn = aws_lb.webui_alb.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"  # CHANGE FROM "redirect"
    target_group_arn = aws_lb_target_group.webui_tg.arn
  }
}
