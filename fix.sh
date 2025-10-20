#!/bin/bash
# ==============================================================================
# Enhanced Diagnostic Script for Open WebUI Deployment
# Addresses: ALB inaccessibility, CloudFront 502, and DNS resolution issues
# ==============================================================================

set -e

PROFILE="default"
REGION="ap-southeast-2"
CLUSTER="webui-bedrock-cluster"
SERVICE="openwebui"
TERRAFORM_DIR="./terraform"

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m'

print_header() { echo -e "\n${BLUE}========================================${NC}"; echo -e "${BLUE}$1${NC}"; echo -e "${BLUE}========================================${NC}"; }
print_info() { echo -e "${GREEN}[INFO]${NC} $1"; }
print_warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
print_error() { echo -e "${RED}[ERROR]${NC} $1"; }
print_success() { echo -e "${GREEN}[SUCCESS]${NC} $1"; }
print_debug() { echo -e "${CYAN}[DEBUG]${NC} $1"; }

ISSUES_FOUND=0

print_header "Open WebUI Deployment Deep Diagnostic"
echo "Time: $(date)"
echo ""

# ==============================================================================
# Step 1: Verify VPC and Network Configuration
# ==============================================================================
print_header "Step 1: VPC and Network Configuration"

# Get VPC ID
VPC_ID=$(aws ec2 describe-vpcs \
  --filters "Name=tag:Name,Values=webui-bedrock-vpc" \
  --profile $PROFILE \
  --region $REGION \
  --query 'Vpcs[0].VpcId' \
  --output text 2>/dev/null || echo "")

if [ -z "$VPC_ID" ] || [ "$VPC_ID" = "None" ]; then
  print_error "VPC not found! This is a critical issue."
  ISSUES_FOUND=$((ISSUES_FOUND + 1))
  exit 1
fi

print_info "VPC ID: $VPC_ID"

# Check Internet Gateway
IGW_ID=$(aws ec2 describe-internet-gateways \
  --filters "Name=attachment.vpc-id,Values=$VPC_ID" \
  --profile $PROFILE \
  --region $REGION \
  --query 'InternetGateways[0].InternetGatewayId' \
  --output text 2>/dev/null || echo "")

if [ -z "$IGW_ID" ] || [ "$IGW_ID" = "None" ]; then
  print_error "Internet Gateway not attached to VPC!"
  ISSUES_FOUND=$((ISSUES_FOUND + 1))
else
  print_success "Internet Gateway: $IGW_ID"
fi

# Check Public Subnets
PUBLIC_SUBNETS=$(aws ec2 describe-subnets \
  --filters "Name=vpc-id,Values=$VPC_ID" "Name=map-public-ip-on-launch,Values=true" \
  --profile $PROFILE \
  --region $REGION \
  --query 'Subnets[*].[SubnetId,AvailabilityZone,CidrBlock]' \
  --output text)

if [ -z "$PUBLIC_SUBNETS" ]; then
  print_error "No public subnets found!"
  ISSUES_FOUND=$((ISSUES_FOUND + 1))
else
  print_success "Public Subnets Found:"
  echo "$PUBLIC_SUBNETS" | while read -r subnet_id az cidr; do
    print_debug "  $subnet_id ($az) - $cidr"
  done
fi

# Check Route Tables for Public Subnets
print_info "Checking public subnet route tables..."
PUBLIC_SUBNET_IDS=$(echo "$PUBLIC_SUBNETS" | awk '{print $1}')
for subnet_id in $PUBLIC_SUBNET_IDS; do
  RT_ID=$(aws ec2 describe-route-tables \
    --filters "Name=association.subnet-id,Values=$subnet_id" \
    --profile $PROFILE \
    --region $REGION \
    --query 'RouteTables[0].RouteTableId' \
    --output text)
  
  IGW_ROUTE=$(aws ec2 describe-route-tables \
    --route-table-ids $RT_ID \
    --profile $PROFILE \
    --region $REGION \
    --query 'RouteTables[0].Routes[?GatewayId!=`null` && starts_with(GatewayId, `igw-`)]' \
    --output json)
  
  if [ "$(echo $IGW_ROUTE | jq length)" -eq 0 ]; then
    print_error "Subnet $subnet_id has NO route to Internet Gateway!"
    print_warn "This will prevent ALB from being accessible"
    ISSUES_FOUND=$((ISSUES_FOUND + 1))
  else
    print_success "Subnet $subnet_id has route to IGW"
  fi
done

# ==============================================================================
# Step 2: Check ALB Configuration and Connectivity
# ==============================================================================
print_header "Step 2: Application Load Balancer Analysis"

ALB_ARN=$(cd $TERRAFORM_DIR && terraform output -raw alb_arn 2>/dev/null || echo "")

if [ -z "$ALB_ARN" ]; then
  print_error "Cannot retrieve ALB ARN from Terraform output!"
  ISSUES_FOUND=$((ISSUES_FOUND + 1))
else
  print_info "ALB ARN: $ALB_ARN"
  
  # Get ALB details
  ALB_DETAILS=$(aws elbv2 describe-load-balancers \
    --load-balancer-arns $ALB_ARN \
    --profile $PROFILE \
    --region $REGION)
  
  ALB_DNS=$(echo "$ALB_DETAILS" | jq -r '.LoadBalancers[0].DNSName')
  ALB_STATE=$(echo "$ALB_DETAILS" | jq -r '.LoadBalancers[0].State.Code')
  ALB_SCHEME=$(echo "$ALB_DETAILS" | jq -r '.LoadBalancers[0].Scheme')
  ALB_SUBNETS=$(echo "$ALB_DETAILS" | jq -r '.LoadBalancers[0].AvailabilityZones[].SubnetId' | tr '\n' ' ')
  
  print_info "ALB DNS: $ALB_DNS"
  print_info "ALB State: $ALB_STATE"
  print_info "ALB Scheme: $ALB_SCHEME"
  print_info "ALB Subnets: $ALB_SUBNETS"
  
  # Verify ALB is internet-facing
  if [ "$ALB_SCHEME" != "internet-facing" ]; then
    print_error "ALB is NOT internet-facing! It should be 'internet-facing'"
    ISSUES_FOUND=$((ISSUES_FOUND + 1))
  else
    print_success "ALB is internet-facing"
  fi
  
  # Check if ALB subnets are truly public
  print_info "Verifying ALB subnets are public..."
  for subnet in $ALB_SUBNETS; do
    MAP_PUBLIC_IP=$(aws ec2 describe-subnets \
      --subnet-ids $subnet \
      --profile $PROFILE \
      --region $REGION \
      --query 'Subnets[0].MapPublicIpOnLaunch' \
      --output text)
    
    if [ "$MAP_PUBLIC_IP" != "True" ]; then
      print_error "Subnet $subnet is NOT configured as public (MapPublicIpOnLaunch=false)"
      ISSUES_FOUND=$((ISSUES_FOUND + 1))
    else
      print_success "Subnet $subnet is public"
    fi
  done
  
  # Check ALB Listeners
  print_info "Checking ALB Listeners..."
  LISTENERS=$(aws elbv2 describe-listeners \
    --load-balancer-arn $ALB_ARN \
    --profile $PROFILE \
    --region $REGION)
  
  HTTPS_LISTENER=$(echo "$LISTENERS" | jq -r '.Listeners[] | select(.Protocol == "HTTPS") | .ListenerArn')
  
  if [ -z "$HTTPS_LISTENER" ]; then
    print_error "No HTTPS listener configured on ALB!"
    ISSUES_FOUND=$((ISSUES_FOUND + 1))
  else
    print_success "HTTPS Listener configured"
    
    # Check listener certificate
    CERT_ARN=$(echo "$LISTENERS" | jq -r '.Listeners[] | select(.Protocol == "HTTPS") | .Certificates[0].CertificateArn')
    print_info "Certificate: $CERT_ARN"
    
    # Verify certificate status
    CERT_STATUS=$(aws acm describe-certificate \
      --certificate-arn $CERT_ARN \
      --profile $PROFILE \
      --region $REGION \
      --query 'Certificate.Status' \
      --output text 2>/dev/null || echo "UNKNOWN")
    
    if [ "$CERT_STATUS" != "ISSUED" ]; then
      print_error "Certificate status is: $CERT_STATUS (should be ISSUED)"
      ISSUES_FOUND=$((ISSUES_FOUND + 1))
    else
      print_success "Certificate is ISSUED"
    fi
  fi
  
  # Test ALB connectivity
  print_info "Testing ALB connectivity (HTTP)..."
  HTTP_CODE=$(curl -s -o /dev/null -w "%{http_code}" --max-time 10 "http://$ALB_DNS/" 2>/dev/null || echo "000")
  print_info "HTTP Response: $HTTP_CODE"
  
  print_info "Testing ALB connectivity (HTTPS)..."
  HTTPS_CODE=$(curl -k -s -o /dev/null -w "%{http_code}" --max-time 10 "https://$ALB_DNS/" 2>/dev/null || echo "000")
  print_info "HTTPS Response: $HTTPS_CODE"
  
  if [ "$HTTPS_CODE" = "000" ]; then
    print_error "ALB is NOT reachable via HTTPS! This will cause CloudFront 502 errors"
    ISSUES_FOUND=$((ISSUES_FOUND + 1))
  elif [ "$HTTPS_CODE" = "502" ] || [ "$HTTPS_CODE" = "503" ] || [ "$HTTPS_CODE" = "504" ]; then
    print_warn "ALB is reachable but returning $HTTPS_CODE - backend issue"
    ISSUES_FOUND=$((ISSUES_FOUND + 1))
  fi
fi

# ==============================================================================
# Step 3: Check Target Group Health
# ==============================================================================
print_header "Step 3: Target Group Health Check"

TG_ARN=$(cd $TERRAFORM_DIR && terraform output -raw webui_target_group_arn 2>/dev/null || echo "")

if [ -n "$TG_ARN" ]; then
  print_info "Target Group ARN: $TG_ARN"
  
  # Get target health
  TARGET_HEALTH=$(aws elbv2 describe-target-health \
    --target-group-arn $TG_ARN \
    --profile $PROFILE \
    --region $REGION)
  
  echo "$TARGET_HEALTH" | jq -r '.TargetHealthDescriptions[] | "Target: \(.Target.Id):\(.Target.Port)\nState: \(.TargetHealth.State)\nReason: \(.TargetHealth.Reason // "N/A")\nDescription: \(.TargetHealth.Description // "N/A")\n"'
  
  UNHEALTHY=$(echo "$TARGET_HEALTH" | jq '[.TargetHealthDescriptions[] | select(.TargetHealth.State != "healthy")] | length')
  TOTAL=$(echo "$TARGET_HEALTH" | jq '.TargetHealthDescriptions | length')
  
  print_info "Health Status: $((TOTAL - UNHEALTHY))/$TOTAL healthy"
  
  if [ "$UNHEALTHY" -gt 0 ]; then
    print_error "$UNHEALTHY unhealthy targets detected"
    ISSUES_FOUND=$((ISSUES_FOUND + 1))
    
    # Show health check configuration
    print_info "Health Check Configuration:"
    aws elbv2 describe-target-groups \
      --target-group-arns $TG_ARN \
      --profile $PROFILE \
      --region $REGION \
      | jq -r '.TargetGroups[0] | "Path: \(.HealthCheckPath)\nInterval: \(.HealthCheckIntervalSeconds)s\nTimeout: \(.HealthCheckTimeoutSeconds)s\nHealthy Threshold: \(.HealthyThresholdCount)\nUnhealthy Threshold: \(.UnhealthyThresholdCount)\nMatcher: \(.Matcher.HttpCode)"'
  fi
fi

# ==============================================================================
# Step 4: Check ECS Tasks and Container Status
# ==============================================================================
print_header "Step 4: ECS Tasks and Containers"

RUNNING_TASKS=$(aws ecs list-tasks \
  --cluster $CLUSTER \
  --service-name $SERVICE \
  --desired-status RUNNING \
  --profile $PROFILE \
  --region $REGION \
  --query 'taskArns' \
  --output json)

TASK_COUNT=$(echo $RUNNING_TASKS | jq length)
print_info "Running Tasks: $TASK_COUNT"

if [ "$TASK_COUNT" -eq 0 ]; then
  print_error "No running tasks found!"
  ISSUES_FOUND=$((ISSUES_FOUND + 1))
  
  # Check stopped tasks
  STOPPED_TASK=$(aws ecs list-tasks \
    --cluster $CLUSTER \
    --service-name $SERVICE \
    --desired-status STOPPED \
    --profile $PROFILE \
    --region $REGION \
    --query 'taskArns[0]' \
    --output text)
  
  if [ -n "$STOPPED_TASK" ] && [ "$STOPPED_TASK" != "None" ]; then
    print_info "Analyzing last stopped task..."
    aws ecs describe-tasks \
      --cluster $CLUSTER \
      --tasks $STOPPED_TASK \
      --profile $PROFILE \
      --region $REGION \
      | jq -r '.tasks[0] | "Stop Reason: \(.stoppedReason)\nContainer Reason: \(.containers[0].reason // "N/A")\nExit Code: \(.containers[0].exitCode // "N/A")"'
  fi
else
  TASK_ARN=$(echo $RUNNING_TASKS | jq -r '.[0]')
  print_success "Task ARN: $TASK_ARN"
  
  TASK_DETAILS=$(aws ecs describe-tasks \
    --cluster $CLUSTER \
    --tasks $TASK_ARN \
    --profile $PROFILE \
    --region $REGION)
  
  TASK_STATUS=$(echo "$TASK_DETAILS" | jq -r '.tasks[0].lastStatus')
  HEALTH_STATUS=$(echo "$TASK_DETAILS" | jq -r '.tasks[0].healthStatus // "UNKNOWN"')
  CONTAINER_STATUS=$(echo "$TASK_DETAILS" | jq -r '.tasks[0].containers[0].lastStatus')
  
  print_info "Task Status: $TASK_STATUS"
  print_info "Health Status: $HEALTH_STATUS"
  print_info "Container Status: $CONTAINER_STATUS"
  
  # Get task ENI and private IP
  ENI_ID=$(echo "$TASK_DETAILS" | jq -r '.tasks[0].attachments[0].details[] | select(.name == "networkInterfaceId") | .value')
  PRIVATE_IP=$(echo "$TASK_DETAILS" | jq -r '.tasks[0].attachments[0].details[] | select(.name == "privateIPv4Address") | .value')
  
  print_info "Task ENI: $ENI_ID"
  print_info "Task Private IP: $PRIVATE_IP"
  
  # Check if task is in correct subnet
  TASK_SUBNET=$(aws ec2 describe-network-interfaces \
    --network-interface-ids $ENI_ID \
    --profile $PROFILE \
    --region $REGION \
    --query 'NetworkInterfaces[0].SubnetId' \
    --output text)
  
  print_info "Task Subnet: $TASK_SUBNET"
  
  # Test connectivity to task from ALB subnets perspective
  print_info "Checking if task is reachable on port 8080..."
  # This is a logical check - in practice, you'd need to be on an EC2 instance in the VPC
fi

# ==============================================================================
# Step 5: Security Group Analysis
# ==============================================================================
print_header "Step 5: Security Group Configuration"

if [ -n "$ALB_ARN" ]; then
  ALB_SG=$(aws elbv2 describe-load-balancers \
    --load-balancer-arns $ALB_ARN \
    --profile $PROFILE \
    --region $REGION \
    --query 'LoadBalancers[0].SecurityGroups[0]' \
    --output text)
  
  print_info "ALB Security Group: $ALB_SG"
  
  print_info "ALB Security Group Rules:"
  aws ec2 describe-security-groups \
    --group-ids $ALB_SG \
    --profile $PROFILE \
    --region $REGION \
    | jq -r '.SecurityGroups[0] | "=== INGRESS ===", (.IpPermissions[] | "Port: \(.FromPort // "All") | Protocol: \(.IpProtocol) | Source: \(.IpRanges[0].CidrIp // .UserIdGroupPairs[0].GroupId // "All")"), "\n=== EGRESS ===", (.IpPermissionsEgress[] | "Port: \(.FromPort // "All") | Protocol: \(.IpProtocol) | Dest: \(.IpRanges[0].CidrIp // .UserIdGroupPairs[0].GroupId // "All")")'
  
  # Check for required egress on port 8080
  HAS_8080_EGRESS=$(aws ec2 describe-security-groups \
    --group-ids $ALB_SG \
    --profile $PROFILE \
    --region $REGION \
    --query 'SecurityGroups[0].IpPermissionsEgress[?FromPort==`8080` || IpProtocol==`-1`]' \
    --output json | jq length)
  
  if [ "$HAS_8080_EGRESS" -eq 0 ]; then
    print_error "ALB Security Group is missing egress rule for port 8080!"
    print_warn "This prevents ALB from reaching ECS tasks"
    ISSUES_FOUND=$((ISSUES_FOUND + 1))
  else
    print_success "ALB can send traffic to port 8080"
  fi
fi

if [ -n "$ENI_ID" ]; then
  ECS_SG=$(aws ec2 describe-network-interfaces \
    --network-interface-ids $ENI_ID \
    --profile $PROFILE \
    --region $REGION \
    --query 'NetworkInterfaces[0].Groups[0].GroupId' \
    --output text)
  
  print_info "ECS Task Security Group: $ECS_SG"
  
  print_info "ECS Task Security Group Rules:"
  aws ec2 describe-security-groups \
    --group-ids $ECS_SG \
    --profile $PROFILE \
    --region $REGION \
    | jq -r '.SecurityGroups[0] | "=== INGRESS ===", (.IpPermissions[] | "Port: \(.FromPort // "All") | Protocol: \(.IpProtocol) | Source: \(.IpRanges[0].CidrIp // .UserIdGroupPairs[0].GroupId // "All")"), "\n=== EGRESS ===", (.IpPermissionsEgress[] | "Port: \(.FromPort // "All") | Protocol: \(.IpProtocol) | Dest: \(.IpRanges[0].CidrIp // .UserIdGroupPairs[0].GroupId // "All")")'
  
  # Check if ECS accepts from ALB
  HAS_ALB_INGRESS=$(aws ec2 describe-security-groups \
    --group-ids $ECS_SG \
    --profile $PROFILE \
    --region $REGION \
    --query "SecurityGroups[0].IpPermissions[?FromPort==\`8080\` && (IpRanges[0].CidrIp!=\`null\` || UserIdGroupPairs[?GroupId==\`$ALB_SG\`])]" \
    --output json | jq length)
  
  if [ "$HAS_ALB_INGRESS" -eq 0 ]; then
    print_error "ECS Task Security Group does NOT allow ingress from ALB on port 8080!"
    ISSUES_FOUND=$((ISSUES_FOUND + 1))
  else
    print_success "ECS tasks can receive traffic from ALB"
  fi
fi

# ==============================================================================
# Step 6: CloudFront Configuration
# ==============================================================================
print_header "Step 6: CloudFront Distribution"

CF_ID=$(cd $TERRAFORM_DIR && terraform output -raw cloudfront_distribution_id 2>/dev/null || echo "")

if [ -n "$CF_ID" ]; then
  print_info "CloudFront Distribution ID: $CF_ID"
  
  CF_CONFIG=$(aws cloudfront get-distribution \
    --id $CF_ID \
    --profile $PROFILE \
    --region us-east-1)
  
  CF_STATUS=$(echo "$CF_CONFIG" | jq -r '.Distribution.Status')
  CF_DOMAIN=$(echo "$CF_CONFIG" | jq -r '.Distribution.DomainName')
  ORIGIN_DOMAIN=$(echo "$CF_CONFIG" | jq -r '.Distribution.DistributionConfig.Origins.Items[0].DomainName')
  
  print_info "CloudFront Status: $CF_STATUS"
  print_info "CloudFront Domain: $CF_DOMAIN"
  print_info "Origin (ALB): $ORIGIN_DOMAIN"
  
  if [ "$CF_STATUS" != "Deployed" ]; then
    print_warn "CloudFront is still deploying. This can take 15-30 minutes."
    ISSUES_FOUND=$((ISSUES_FOUND + 1))
  fi
  
  print_info "Testing CloudFront endpoint..."
  CF_RESPONSE=$(curl -s -o /dev/null -w "%{http_code}" --max-time 10 "https://$CF_DOMAIN/" 2>/dev/null || echo "000")
  print_info "CloudFront Response: $CF_RESPONSE"
  
  if [ "$CF_RESPONSE" = "502" ]; then
    print_error "CloudFront returning 502 - origin (ALB) is not reachable"
    ISSUES_FOUND=$((ISSUES_FOUND + 1))
  fi
fi

# ==============================================================================
# Step 7: DNS Configuration
# ==============================================================================
print_header "Step 7: DNS Configuration"

CUSTOM_DOMAIN=$(cd $TERRAFORM_DIR && terraform output -raw webui_sso_url 2>/dev/null | sed 's|https://||' || echo "")

if [ -n "$CUSTOM_DOMAIN" ]; then
  print_info "Custom Domain: $CUSTOM_DOMAIN"
  
  print_info "DNS Resolution:"
  dig +short $CUSTOM_DOMAIN | head -10
  
  print_info "Testing custom domain..."
  DOMAIN_RESPONSE=$(curl -s -o /dev/null -w "%{http_code}" --max-time 10 "https://$CUSTOM_DOMAIN/" 2>/dev/null || echo "000")
  print_info "Custom Domain Response: $DOMAIN_RESPONSE"
fi

# ==============================================================================
# Step 8: Check CloudWatch Logs
# ==============================================================================
print_header "Step 8: Recent Container Logs (Last 20 lines)"

print_info "Fetching recent logs..."
aws logs tail /ecs/$CLUSTER \
  --since 15m \
  --filter-pattern "openwebui" \
  --profile $PROFILE \
  --region $REGION \
  --format short 2>/dev/null \
  | tail -20 \
  || print_warn "No recent logs found or insufficient permissions"

# ==============================================================================
# Summary and Actionable Recommendations
# ==============================================================================
print_header "Diagnostic Summary"

echo ""
if [ $ISSUES_FOUND -eq 0 ]; then
  print_success "No critical issues detected!"
  print_info "If you're still experiencing problems, they may be transient."
  print_info "Wait 10-15 minutes and try again."
else
  print_error "Found $ISSUES_FOUND issue(s) that need attention"
  echo ""
  print_header "Recommended Actions"
  echo ""
  
  echo "1. If ALB is not reachable:"
  echo "   - Verify public subnets have route to Internet Gateway"
  echo "   - Check ALB security group allows inbound on port 443"
  echo "   - Verify ALB certificate is in ISSUED status"
  echo ""
  
  echo "2. If Target Group is unhealthy:"
  echo "   - Check ECS tasks are running"
  echo "   - Verify security groups allow ALB -> ECS on port 8080"
  echo "   - Review container logs for startup errors"
  echo ""
  
  echo "3. If CloudFront returns 502:"
  echo "   - Ensure ALB is accessible via HTTPS first"
  echo "   - Wait for CloudFront deployment to complete"
  echo "   - Create cache invalidation"
  echo ""
  
  echo "To fix automatically, run:"
  echo "  ./auto-fix.sh"
fi

print_header "Diagnostic Complete"
echo "Time: $(date)"
