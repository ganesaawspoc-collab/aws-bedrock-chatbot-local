#####################################################################
# Local Variables
#####################################################################

locals {
  # FQDN used across multiple resources
  fqdn = "${var.subdomain_name}.${var.domain_name}"
  
  # Certificate existence flags
  global_cert_exists   = var.global_acm_arn != ""
  
  # Final certificate ARNs
  global_cert_arn   = local.global_cert_exists ? var.global_acm_arn : try(aws_acm_certificate.global_cert[0].arn, "")
  
  # CloudFront distribution ID for reference
  cloudfront_distribution_id = aws_cloudfront_distribution.sso_webui.id

  # Create a hash of important distribution configuration
  distribution_config_hash = md5(jsonencode({
    origin_domain       = aws_lb.webui_alb.dns_name
  #  function_code       = aws_cloudfront_function.webui_host_override.code
    cache_policy        = "658327ea-f89d-4fab-a63d-7e88639e58f6"
    origin_request_policy = aws_cloudfront_origin_request_policy.forward_targethost_header.id
  }))
}

#####################################################################
# ACM Certificate Lookup and Creation (us-east-1)
#####################################################################

# 1. Get Route 53 Zone ID (Required for DNS validation records)
data "aws_route53_zone" "global_fqdn_zone" {
  name         = "${local.fqdn}."
  private_zone = false
}

# 2. Request the ACM Certificate in us-east-1 - Only if NOT provided
resource "aws_acm_certificate" "global_cert" {
  count                     = local.global_cert_exists ? 0 : 1 
  provider                  = aws.global
  domain_name               = local.fqdn
  validation_method         = "DNS"
  subject_alternative_names = []
  
  lifecycle {
    create_before_destroy = true
  }
}

#####################################################################
# WAFv2 Setup (Global)
#####################################################################

# 1. Create the IP Set (Optional)
resource "aws_wafv2_ip_set" "allowed_ips" {
  count                  = 0 # Disabled
  provider               = aws.global
  name                   = "${var.project_name}-webui-allowed-ips"
  scope                  = "CLOUDFRONT"
  ip_address_version     = "IPV4"
}

# 2. Create the WAF Web ACL
resource "aws_wafv2_web_acl" "webui_acl" {
  provider = aws.global
  name     = "${var.project_name}-webui-acl"
  scope    = "CLOUDFRONT"
  
  default_action {
    allow {}
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "${var.project_name}-webui-acl-metrics"
    sampled_requests_enabled   = true
  }

  # AWS Managed Rules
  rule {
    name     = "AWSManagedRulesCommonRuleSet"
    priority = 1
    
    override_action {
      none {}
    }
    
    statement {
      managed_rule_group_statement {
        vendor_name = "AWS"
        name        = "AWSManagedRulesCommonRuleSet"
      }
    }
    
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "AWSManagedRulesCommonRuleSet"
      sampled_requests_enabled   = true
    }
  }
}

#####################################################################
# CloudFront Logging Bucket
#####################################################################

# 1. CloudFront Log Bucket
resource "aws_s3_bucket" "cloudfront_logs" {
  provider      = aws.main
  bucket        = "${var.project_name}-cf-logs-${data.aws_caller_identity.current.account_id}"
  force_destroy = true

  tags = {
    Name = "${var.project_name}-cf-logs"
  }
}

# 2. Enable ACLs for the bucket
resource "aws_s3_bucket_ownership_controls" "cloudfront_logs" {
  provider = aws.main
  bucket   = aws_s3_bucket.cloudfront_logs.id

  rule {
    object_ownership = "BucketOwnerPreferred"
  }
}

# 3. Set the ACL
resource "aws_s3_bucket_acl" "cloudfront_logs" {
  provider   = aws.main
  bucket     = aws_s3_bucket.cloudfront_logs.id
  acl        = "private"
  
  depends_on = [aws_s3_bucket_ownership_controls.cloudfront_logs]
}

# 4. Grant CloudFront permission to write logs
resource "aws_s3_bucket_policy" "cloudfront_logs" {
  provider = aws.main
  bucket   = aws_s3_bucket.cloudfront_logs.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "AWSCloudFrontWrite"
        Effect = "Allow"
        Principal = {
          Service = "cloudfront.amazonaws.com"
        }
        Action   = "s3:PutObject"
        Resource = "${aws_s3_bucket.cloudfront_logs.arn}/*"
        Condition = {
          StringEquals = {
            "aws:SourceAccount" = data.aws_caller_identity.current.account_id
          }
        }
      }
    ]
  })
}

#####################################################################
# CloudFront Function for Host Header Override
#####################################################################

# NOTE: CloudFront automatically sends the Host header as the origin domain (ALB DNS)
# We only need this function to preserve the original viewer host for the application
/*
resource "aws_cloudfront_function" "webui_host_override" {
  provider = aws.global
  name     = "Webui-preserve-original-host"
  runtime  = "cloudfront-js-2.0"
  comment  = "Sets proper Host header for ALB"
  publish  = true

  code = <<EOF
function handler(event) {
    var request = event.request;
    // var TARGET_HOST = '${aws_lb.webui_alb.dns_name}';
    // request.headers['host'] = { value: viewerHost };
    request.headers['host'] = { value: '${aws_lb.webui_alb.dns_name}' };
    // Preserve the original Host header in X-Forwarded-Host
    // request.headers['host'] = { value: '${aws_lb.webui_alb.dns_name}' };
    return request;
}
EOF

  code = templatefile("${path.module}/cloudfront_function.js", {
    alb_dns = aws_lb.webui_alb.dns_name
  })
}


resource "aws_cloudfront_function" "webui_host_override" {
  provider = aws.global
  name     = "Webui-preserve-original-host"
  runtime  = "cloudfront-js-2.0"
  comment  = "Sets proper Host header for ALB"
  publish  = true

  code = <<EOF
function handler(event) {
    var request = event.request;
    request.headers['host'] = { value: '${aws_lb.webui_alb.dns_name}' };
    return request;
}
EOF

  lifecycle {
    create_before_destroy = true
  }
}
*/
#####################################################################
# CloudFront Origin Request Policy
#####################################################################

resource "aws_cloudfront_origin_request_policy" "forward_targethost_header" {
  provider = aws.global
  name     = "Forward-TargetHost-Header-WebUI"
  comment  = "Forwards X-Forwarded-Host, Origin, and all cookies/queries to ALB"

  headers_config {
    header_behavior = "whitelist" 
    headers {
      items = [
        "Host",
        "X-Forwarded-Host",
        "Origin", 
        "Referer",
        "CloudFront-Viewer-Country",
        "CloudFront-Is-Desktop-Viewer",
        "CloudFront-Is-Mobile-Viewer"
      ]
    }
  }

  cookies_config {
    cookie_behavior = "all"
  }

  query_strings_config {
    query_string_behavior = "all"
  }
}

#####################################################################
# CloudFront Distribution
#####################################################################

resource "aws_cloudfront_distribution" "sso_webui" {
  provider        = aws.global
  enabled         = true
  is_ipv6_enabled = true
  comment         = "CloudFront for private webui with SSO"
  web_acl_id      = aws_wafv2_web_acl.webui_acl.arn

  aliases = [local.fqdn]
  
  viewer_certificate {
    cloudfront_default_certificate = false
    acm_certificate_arn            = local.global_cert_arn 
    ssl_support_method             = "sni-only"
    minimum_protocol_version       = "TLSv1.2_2021"
  }

  logging_config {
    include_cookies = true
    bucket          = aws_s3_bucket.cloudfront_logs.bucket_domain_name
    prefix          = "webui-cf-logs"
  }

  depends_on = [
    aws_s3_bucket_policy.cloudfront_logs,
    aws_s3_bucket_acl.cloudfront_logs
  ]

  # Origin pointing to the ALB
  origin {
    origin_id   = "alb-webui-origin"
    domain_name = aws_lb.webui_alb.dns_name 

    custom_origin_config {
      http_port              = 80
      https_port             = 443
      origin_protocol_policy = "http-only"
      origin_ssl_protocols   = ["TLSv1.2"]
      origin_keepalive_timeout     = 60
      origin_read_timeout          = 60
    }

    # Tell CloudFront to accept any valid AWS certificate
    custom_header {
      name  = "X-Custom-Header"
      value = "CloudFront-Origin"
    }
  }

  default_cache_behavior {
    target_origin_id       = "alb-webui-origin"
    viewer_protocol_policy = "allow-all"   # CHANGE FROM "redirect-to-https"
    allowed_methods        = ["GET", "HEAD", "OPTIONS", "PUT", "POST", "PATCH", "DELETE"]
    cached_methods         = ["GET", "HEAD"]

    # Use custom Origin Request Policy
    origin_request_policy_id = aws_cloudfront_origin_request_policy.forward_targethost_header.id 

    # Use Managed-AllViewer for Caching Policy
    cache_policy_id = "658327ea-f89d-4fab-a63d-7e88639e58f6" 
/*
    # Add CloudFront Function Association
    function_association {
      event_type   = "viewer-request"
      function_arn = aws_cloudfront_function.webui_host_override.arn
    }
*/
  }
  # Custom error response (keep your original working version)
  custom_error_response {
    error_code            = 403
    response_code         = 403
    response_page_path    = "/index.html"
    error_caching_min_ttl = 300
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  tags = {
    Name = "${var.project_name}-cf-dist"
  }
}

#####################################################################
# CloudFront Cache Invalidation (With Wait)
#####################################################################

resource "null_resource" "cloudfront_invalidation" {
  triggers = {
    distribution_config = local.distribution_config_hash
  }

  provisioner "local-exec" {
    command = <<-EOT
      echo "Creating CloudFront invalidation..."
      INVALIDATION_ID=$(aws cloudfront create-invalidation \
        --distribution-id ${aws_cloudfront_distribution.sso_webui.id} \
        --paths "/*" \
        --profile ${var.profile} \
        --region us-east-1 \
        --output text \
        --query 'Invalidation.Id')
      
      echo "Invalidation created: $INVALIDATION_ID"
      echo "Waiting for invalidation to complete..."
      
      aws cloudfront wait invalidation-completed \
        --distribution-id ${aws_cloudfront_distribution.sso_webui.id} \
        --id $INVALIDATION_ID \
        --profile ${var.profile} \
        --region us-east-1
      
      echo "CloudFront cache invalidation completed successfully"
    EOT
  }

  depends_on = [
    #aws_cloudfront_function.webui_host_override,
    aws_cloudfront_distribution.sso_webui
  ]
}
