#!/bin/bash
set -e

# --- Configuration (MUST MATCH YOUR TERRAFORM FILES) ---
REGION="ap-southeast-2"
VPC_CIDR="10.0.0.0/16"
TERRAFORM_DIR="./terraform"

echo "--- Starting Terraform Import ---"

# 1. Initialize Terraform
cd "$TERRAFORM_DIR"
terraform init

# 2. Find the existing VPC ID
VPC_ID=$(aws ec2 describe-vpcs --filters "Name=cidr-block,Values=$VPC_CIDR" --region "$REGION" --query 'Vpcs[0].VpcId' --output text 2>/dev/null)

if [ "$VPC_ID" == "None" ] || [ -z "$VPC_ID" ]; then
    echo "ERROR: Existing VPC with CIDR $VPC_CIDR not found for import."
    cd ..
    exit 1
fi

echo "Found VPC ID: $VPC_ID. Starting import..."

# 3. Import the existing VPC
# NOTE: Replace 'aws_vpc.main' with the actual resource name used in your main.tf
terraform import aws_vpc.main "$VPC_ID"

# 4. Import other necessary resources (e.g., Internet Gateway, Subnets)
# You would need to add lines here for every resource you want to adopt:
# IGW_ID=$(aws ec2 describe-internet-gateways ... | jq -r '...')
# terraform import aws_internet_gateway.main "$IGW_ID"

# 5. Finalize
echo "Terraform import complete. Run deploy.sh again to finalize the state."
