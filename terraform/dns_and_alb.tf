#####################################################################
# Route 53 Zone Lookups and Creation
#####################################################################

# 1. Lookup the PARENT Zone (openwebui.smartwrx.org) - Always required for delegation
data "aws_route53_zone" "parent" {
  provider = aws.main
  name     = var.domain_name 
}

# 2. Try to look up the CHILD Zone (dev.openwebui.smartwrx.org)
data "aws_route53_zone" "child_lookup" {
  provider = aws.main
  name     = local.fqdn
  # Use the `try` function in a separate local to check for existence, as data lookup can fail hard.
}

# 3. Local: Safely determine if the child zone exists
locals {
  # Check if the lookup succeeded using can(). If it did, zone exists.
  child_zone_exists = can(data.aws_route53_zone.child_lookup.zone_id)
}

# 4. Conditional: Create the CHILD Zone (dev.openwebui.smartwrx.org) if it DOES NOT EXIST
resource "aws_route53_zone" "child_creation" {
  # Count is 1 if the zone was NOT found
  count    = local.child_zone_exists ? 0 : 1 
  provider = aws.main
  name     = local.fqdn 
}

# 5. Local: Determine the Final Zone ID and Name Servers to be used by all records
locals {
  # If the zone exists, use the lookup data; otherwise, use the created resource.
  final_zone_id = local.child_zone_exists ? data.aws_route53_zone.child_lookup.zone_id : aws_route53_zone.child_creation[0].zone_id
  # Get the Name Servers for delegation (only required if created)
  final_zone_name_servers = local.child_zone_exists ? data.aws_route53_zone.child_lookup.name_servers : aws_route53_zone.child_creation[0].name_servers
}

# 6. Conditional: Create NS delegation records in the PARENT zone
resource "aws_route53_record" "child_zone_delegation" {
  # Only create delegation records if we created the child zone.
  count   = local.child_zone_exists ? 0 : 1 

  provider = aws.main
  zone_id  = data.aws_route53_zone.parent.zone_id
  name     = local.fqdn
  type     = "NS"
  ttl      = 300
  
  records = local.final_zone_name_servers

  # Dependency on creation is only needed if count > 0, but is safe here.
  depends_on = [aws_route53_zone.child_creation]
}

#####################################################################
# ACM Validation Records (Required only if Certificate was created)
#####################################################################

# 7. Create CNAME records for the GLOBAL Certificate (for CloudFront)
resource "aws_route53_record" "global_cert_validation_records" {

  for_each = length(aws_acm_certificate.global_cert) > 0 ? {
    for dvo in aws_acm_certificate.global_cert[0].domain_validation_options : dvo.domain_name => dvo
  } : {}

  provider        = aws.main
  allow_overwrite = true
  name            = each.value.resource_record_name
  records         = [each.value.resource_record_value]
  type            = each.value.resource_record_type
  zone_id         = local.final_zone_id
  ttl             = 60

  lifecycle {
    create_before_destroy = true
    ignore_changes = [name, records, type]  # Prevent recreation if unchanged
  }

  depends_on = [aws_acm_certificate.global_cert]
}

# 8. Create CNAME records for the REGIONAL Certificate (for ALB)
resource "aws_route53_record" "regional_cert_validation_records" {

  for_each = length(aws_acm_certificate.regional_cert) > 0 ? {
    for dvo in aws_acm_certificate.regional_cert[0].domain_validation_options : dvo.domain_name => dvo
  } : {}

  provider        = aws.main
  allow_overwrite = true
  name            = each.value.resource_record_name
  records         = [each.value.resource_record_value]
  type            = each.value.resource_record_type
  zone_id         = local.final_zone_id
  ttl             = 60

  depends_on = [aws_acm_certificate.regional_cert]
}

# 9. Complete ACM DNS Validation for the REGIONAL Certificate
resource "aws_acm_certificate_validation" "regional_cert_validation" {
  # Only validate if we created the certificate
  count                   = length(aws_acm_certificate.regional_cert) > 0 ? 1 : 0
  provider                = aws.main
  certificate_arn         = local.regional_cert_arn
  validation_record_fqdns = [for record in aws_route53_record.regional_cert_validation_records : record.fqdn]

  timeouts {
    create = "20m"
  }

  depends_on = [
    aws_route53_record.regional_cert_validation_records,
    aws_route53_record.child_zone_delegation  # Ensure delegation is complete
  ]
}


#####################################################################
# Route 53 Aliases
#####################################################################

# 10. Create the final A record Alias pointing to CloudFront
resource "aws_route53_record" "cloudfront_alias" {
  provider = aws.main
  zone_id  = local.final_zone_id
  name     = "" 
  type     = "A"

  alias {
    name                   = aws_cloudfront_distribution.sso_webui.domain_name
    zone_id                = aws_cloudfront_distribution.sso_webui.hosted_zone_id
    evaluate_target_health = true
  }

  depends_on = [aws_cloudfront_distribution.sso_webui]
}
