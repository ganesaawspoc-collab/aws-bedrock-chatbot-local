#!/bin/bash
set -e

# --- Configuration ---
TERRAFORM_DIR="./terraform"
VARS_TEMPLATE="$TERRAFORM_DIR/terraform.tfvars.template"
VARS_FILE="$TERRAFORM_DIR/terraform.tfvars"
BACKEND_ENV=".env" # Standard configuration file name
LOG_FILE="$TERRAFORM_DIR/deployment.log"

# --- Load Configuration and Calculate Names ---
if [ ! -f "$BACKEND_ENV" ]; then
    echo "❌ Error: Configuration file '$BACKEND_ENV' not found."
    exit 1
fi
source "$BACKEND_ENV"

# Dynamically construct names using shell variables
ACCOUNT_ID=$(aws sts get-caller-identity --query "Account" --output text)
BACKEND_BUCKET_NAME="${PROJECT_NAME}-tfstate-${ACCOUNT_ID}"
LOCK_TABLE_NAME="${PROJECT_NAME}-state-lock-table"

echo "==================================================="
echo "⚙️ Setting up Remote Terraform Backend Prerequisites ⚙️"
echo "==================================================="
echo "Region: $REGION"
echo "Bucket: $BACKEND_BUCKET_NAME | Lock Table: $LOCK_TABLE_NAME"

# 1. Ensure S3 Backend Bucket Exists (Logic Unchanged)
if aws s3api head-bucket --bucket "$BACKEND_BUCKET_NAME" --region "$REGION" 2>/dev/null; then
    echo "S3 Bucket '$BACKEND_BUCKET_NAME' already exists."
else
    echo "Creating S3 Bucket '$BACKEND_BUCKET_NAME'..."
    aws s3api create-bucket \
        --bucket "$BACKEND_BUCKET_NAME" \
        --region "$REGION" \
        --create-bucket-configuration LocationConstraint="$REGION"
fi

# 2. Ensure DynamoDB Lock Table Exists (Logic Unchanged)
if aws dynamodb describe-table --table-name "$LOCK_TABLE_NAME" --region "$REGION" 2>/dev/null; then
    echo "DynamoDB Table '$LOCK_TABLE_NAME' already exists."
else
    echo "Creating DynamoDB Table '$LOCK_TABLE_NAME'..."
    aws dynamodb create-table \
        --table-name "$LOCK_TABLE_NAME" \
        --key-schema AttributeName=LockID,KeyType=HASH \
        --attribute-definitions AttributeName=LockID,AttributeType=S \
        --provisioned-throughput ReadCapacityUnits=5,WriteCapacityUnits=5 \
        --region "$REGION"
fi

echo "Backend prerequisites are satisfied."

# 3. Generate terraform.tfvars file (Logic Unchanged)
echo "-> Generating terraform.tfvars from template..."
if [ -f "$VARS_TEMPLATE" ]; then
    # Simple substitution logic assuming a standard template format
    sed "s/{{PROJECT_NAME}}/$PROJECT_NAME/g" "$VARS_TEMPLATE" \
    | sed "s/{{REGION}}/$REGION/g" \
    | sed "s/{{ACCOUNT_ID}}/$ACCOUNT_ID/g" \
    | sed "s/{{PROFILE}}/$PROFILE/g" \
    > "$VARS_FILE"
    echo "✅ Created $VARS_FILE with substituted values."
else
    echo "❌ Error: Terraform variables template '$VARS_TEMPLATE' not found. Skipping tfvars creation."
    exit 1
fi

echo "==================================================="
echo "🚀 Initiating Terraform Deployment 🚀"
echo "==================================================="

# 4. Initialize Terraform (Connect to S3 Backend Dynamically - Logic Unchanged)
echo "1. Initializing Terraform (connecting to S3 backend)..."
(cd "$TERRAFORM_DIR" && terraform init \
    -upgrade \
    -backend-config="bucket=$BACKEND_BUCKET_NAME" \
    -backend-config="key=${PROJECT_NAME}/terraform.tfstate" \
    -backend-config="region=$REGION" \
    -backend-config="encrypt=true" \
    -backend-config="dynamodb_table=$LOCK_TABLE_NAME")

if [ $? -ne 0 ]; then
    echo "❌ Terraform initialization failed." | tee -a "$LOG_FILE"
    exit 1
fi

# ======================================================================
# 5. CRITICAL FIX: Targeted Application to Resolve Plan-Time Dependencies
# This section must run after a destroy when dependency code is broken.
# ======================================================================

TARGET_VARS="-var=account_id=$ACCOUNT_ID -var=profile=$PROFILE"

echo "2. Applying targets to resolve dependency errors (Subnets and SGs)..."

# A. Target Subnets (Resolves EFS mount target 'count' error)
(cd "$TERRAFORM_DIR" && terraform apply -auto-approve -target=aws_subnet.webui_private_subnets $TARGET_VARS)

# B. Target Parent Security Groups (Resolves SG rule 'for_each' errors)
(cd "$TERRAFORM_DIR" && terraform apply -auto-approve -target=module.alb_sg.aws_security_group._ $TARGET_VARS)
(cd "$TERRAFORM_DIR" && terraform apply -auto-approve -target=module.ecs_module_sg.aws_security_group._ $TARGET_VARS)
(cd "$TERRAFORM_DIR" && terraform apply -auto-approve -target=module.vpc_interface_endpoints.module.vpc_interface_endpoints_sg.aws_security_group._ $TARGET_VARS)

# 6. Run Full Terraform Apply
echo "3. Running final full terraform apply to create remaining infrastructure..."
(cd "$TERRAFORM_DIR" && terraform apply -auto-approve $TARGET_VARS)

if [ $? -ne 0 ]; then
    echo "❌ Terraform apply failed. Check logs for details." | tee -a "$LOG_FILE"
    exit 1
fi

echo "✅ Deployment complete. Infrastructure is now live."
exit 0
