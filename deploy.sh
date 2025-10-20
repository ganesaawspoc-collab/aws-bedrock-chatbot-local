#!/bin/bash
set -e

# --- Configuration ---
TERRAFORM_DIR="./terraform"
BACKEND_ENV=".env"
LOG_FILE="$TERRAFORM_DIR/deployment.log"
SAML_VARS_FILE="$TERRAFORM_DIR/saml.auto.tfvars"
SAML_AUTOMATION_SCRIPT="./saml_automation.sh" 

# --- Argument Processing and Phase Selection ---
# Default to all phases (123) if no argument is provided
PHASES_TO_RUN="${1:-123}"
# Ensure the argument is only digits 1, 2, or 3
if ! [[ "$PHASES_TO_RUN" =~ ^[123]+$ ]]; then
    echo "❌ Error: Invalid argument. Please use a combination of 1, 2, and 3 (e.g., 1, 2, 3, 12, 123)." | tee -a "$LOG_FILE"
    exit 1
fi
echo "====================================================" | tee -a "$LOG_FILE"
echo "Deployment scope: Phases ${PHASES_TO_RUN} will be executed." | tee -a "$LOG_FILE"
echo "====================================================" | tee -a "$LOG_FILE"

# --- Load Configuration and Calculate Names ---
if [ ! -f "$BACKEND_ENV" ]; then
    echo "❌ Error: Configuration file '$BACKEND_ENV' not found." | tee -a "$LOG_FILE"
    exit 1
fi
source "$BACKEND_ENV"

# Export variables required by saml_automation.sh and for general use
export GOOGLE_ADMIN_USER
export AWS_SECRET_NAME_GOOGLE_PASSWORD
export REGION
export AWS_REGION_GLOBAL
export PROJECT_NAME

# Dynamically construct names and check AWS ID
ACCOUNT_ID=${ACCOUNT_ID:-$(aws sts get-caller-identity --query "Account" --output text 2>/dev/null)}
if [ -z "$ACCOUNT_ID" ]; then
    echo "❌ Error: Failed to get AWS Account ID. Is AWS CLI configured?" | tee -a "$LOG_FILE"
    exit 1
fi
BACKEND_BUCKET_NAME="${PROJECT_NAME}-tfstate-${ACCOUNT_ID}"
LOCK_TABLE_NAME="${PROJECT_NAME}-state-lock-table"

# --- Pre-Deployment Cleanup ---
if [[ "$PHASES_TO_RUN" == *1* ]] || [[ "$PHASES_TO_RUN" == *2* ]]; then
    if [ -f "$SAML_VARS_FILE" ]; then
        rm -f "$SAML_VARS_FILE"
        echo "Cleaned up old SAML auto-generated tfvars file: $SAML_VARS_FILE" | tee -a "$LOG_FILE"
    fi
fi

# Determine VPC variables
VPC_VAR=""
VPC_CREATE_FLAG="-var=create_vpc=true"
if [ -n "$VPC_ID" ]; then
    echo "✅ Using existing VPC_ID: $VPC_ID" | tee -a "$LOG_FILE"
    VPC_VAR="-var=vpc_id=$VPC_ID"
    VPC_CREATE_FLAG="-var=create_vpc=false"
else
    echo "⚠️ VPC_ID is empty. A new VPC will be created." | tee -a "$LOG_FILE"
fi

# CRITICAL FIX: Base Variables for all phases
TARGET_VARS=" \
-var=project_name=$PROJECT_NAME \
-var=region=$REGION \
-var=aws_region_global=$AWS_REGION_GLOBAL \
-var=account_id=$ACCOUNT_ID \
-var=profile=$PROFILE \
-var=domain_name=$DOMAIN_NAME \
-var=subdomain_name=$SUBDOMAIN_NAME \
-var=global_acm_arn=$GLOBAL_ACM_ARN \
-var=regional_acm_arn=$REGIONAL_ACM_ARN \
-var=vpc_id=$VPC_ID \
-var=google_admin_user=$GOOGLE_ADMIN_USER \
-var=aws_secret_name_google_password=$AWS_SECRET_NAME_GOOGLE_PASSWORD \
$VPC_VAR \
$VPC_CREATE_FLAG \
"
echo "===================================================="
echo "⚙️ Setting up Remote Terraform Backend Prerequisites ⚙️"
echo "===================================================="
# 1. Ensure S3 Backend Bucket Exists
if aws s3api head-bucket --bucket "$BACKEND_BUCKET_NAME" --region "$REGION" 2>/dev/null; then
    echo "S3 Bucket '$BACKEND_BUCKET_NAME' already exists."
else
    echo "Creating S3 Bucket '$BACKEND_BUCKET_NAME'..."
    aws s3api create-bucket \
        --bucket "$BACKEND_BUCKET_NAME" \
        --region "$REGION" \
        --create-bucket-configuration LocationConstraint="$REGION"
fi
# 2. Ensure DynamoDB Lock Table Exists
if aws dynamodb describe-table --table-name "$LOCK_TABLE_NAME" --region "$REGION" 2>/dev/null; then
    echo "DynamoDB Lock Table '$LOCK_TABLE_NAME' already exists."
else
    echo "Creating DynamoDB Lock Table '$LOCK_TABLE_NAME'..."
    aws dynamodb create-table \
        --table-name "$LOCK_TABLE_NAME" \
        --region "$REGION" \
        --attribute-definitions AttributeName=LockID,AttributeType=S \
        --key-schema AttributeName=LockID,KeyType=HASH \
        --provisioned-throughput ReadCapacityUnits=5,WriteCapacityUnits=5
    aws dynamodb wait table-exists --table-name "$LOCK_TABLE_NAME" --region "$REGION"
fi

# 3. Terraform Init
echo "1. Running Terraform Initialization..."
(cd "$TERRAFORM_DIR" && terraform init \
    -reconfigure \
    -upgrade \
    -backend-config="bucket=$BACKEND_BUCKET_NAME" \
    -backend-config="key=${PROJECT_NAME}/terraform.tfstate" \
    -backend-config="region=$REGION" \
    -backend-config="encrypt=true" \
    -backend-config="dynamodb_table=$LOCK_TABLE_NAME" \
    $TARGET_VARS)

if [ $? -ne 0 ]; then
    echo "❌ Terraform initialization failed." | tee -a "$LOG_FILE"
    exit 1
fi

# ======================================================================
# PHASE 1: Initial Deploy (Creates VPC, Subnets, IGW, Routes, ECS, ALB)
# ======================================================================
if [[ "$PHASES_TO_RUN" == *1* ]]; then
    echo "2. PHASE 1: Initial deploy to establish VPC, ECS, ALB, and Cognito User Pool..."

    # 1. Target VPC and Subnets (Foundation)
    (cd "$TERRAFORM_DIR" && terraform apply -auto-approve -target=aws_vpc.default $TARGET_VARS)
    (cd "$TERRAFORM_DIR" && terraform apply -auto-approve -target=aws_subnet.public_subnets $TARGET_VARS)
    (cd "$TERRAFORM_DIR" && terraform apply -auto-approve -target=aws_subnet.webui_private_subnets $TARGET_VARS)
    (cd "$TERRAFORM_DIR" && terraform apply -auto-approve -target=aws_subnet.module_private_subnets $TARGET_VARS)

    # 2. Target Internet Connectivity (CRITICAL FIX for ALB error)
    # Force creation of IGW, Public Route Table, Route, and Subnet Association.
    # This must happen BEFORE the ALB attempts to use the public subnets.
    (cd "$TERRAFORM_DIR" && terraform apply -auto-approve -target=aws_internet_gateway.igw $TARGET_VARS)
    (cd "$TERRAFORM_DIR" && terraform apply -auto-approve -target=aws_route_table.public_route_table $TARGET_VARS)
    (cd "$TERRAFORM_DIR" && terraform apply -auto-approve -target=aws_route.igw_route $TARGET_VARS)
    (cd "$TERRAFORM_DIR" && terraform apply -auto-approve -target=aws_route_table_association.public_rt_association $TARGET_VARS)

    # 3. Target Security Groups (using the unified names)
    (cd "$TERRAFORM_DIR" && terraform apply -auto-approve -target=module.alb_sg.aws_security_group._ $TARGET_VARS)
    (cd "$TERRAFORM_DIR" && terraform apply -auto-approve -target=module.openwebui_sg.aws_security_group._ $TARGET_VARS)
    (cd "$TERRAFORM_DIR" && terraform apply -auto-approve -target=module.ollama_sg.aws_security_group._ $TARGET_VARS)
    (cd "$TERRAFORM_DIR" && terraform apply -auto-approve -target=module.bag_sg.aws_security_group._ $TARGET_VARS)
    (cd "$TERRAFORM_DIR" && terraform apply -auto-approve -target=module.mcpo_sg.aws_security_group._ $TARGET_VARS)
    # NOTE: Removed redundant EFS SG target, as it likely depends on the service SGs

    # 4. Target ALB (Now that subnets are confirmed public-facing)
    (cd "$TERRAFORM_DIR" && terraform apply -auto-approve -target=aws_lb.webui_alb $TARGET_VARS)

    # 5. Apply the remaining state (Task Defs, Services, Cognito, etc.)
    # Apply the entire state up to this point. The SAML IdP is conditionally skipped.
    (cd "$TERRAFORM_DIR" && terraform apply -auto-approve $TARGET_VARS)

    if [ $? -ne 0 ]; then
        echo "❌ PHASE 1 Terraform apply failed." | tee -a "$LOG_FILE"
        exit 1
    fi
    if [[ "$PHASES_TO_RUN" == *1* ]]; then
        # ... existing Phase 1 code ...

        echo "âœ… Phase 1 complete. Waiting 60 seconds for DNS propagation..."
        sleep 60

        echo "âœ… Initial Deploy finished successfully. Proceed to Phase 2."
    fi
    echo "✅ Initial Deploy (Creates VPC, Subnets, IGW, Routes, ECS, ALB) finished successfully. Proceed to Phase 2."
else
    echo "----------------------------------------------------" | tee -a "$LOG_FILE"
    echo "2. Skipping PHASE 1." | tee -a "$LOG_FILE"
    echo "----------------------------------------------------" | tee -a "$LOG_FILE"
fi

# ======================================================================
# PHASE 2 (MANUAL): Read IdP Metadata Content from local file
# ======================================================================
echo
echo "----------------------------------------------------"
echo "2. Executing MANUAL PHASE: Injecting IdP Metadata Content from file."
echo "----------------------------------------------------"

# Check if the path variable was set
if [ -z "$SAML_METADATA_FILE_PATH" ]; then
    echo "❌ Error: SAML_METADATA_FILE_PATH must be set in $BACKEND_ENV."
    exit 1
fi

# Check for local file existence
if [ ! -f "$SAML_METADATA_FILE_PATH" ]; then
    echo "❌ Error: Google IdP metadata XML file not found at: $SAML_METADATA_FILE_PATH"
    echo "Please download the XML file from Google Workspace and place it at the configured path."
    exit 1
fi

# Read the entire XML file content into a shell variable.
IDP_METADATA_CONTENT=$(cat "${SAML_METADATA_FILE_PATH}" | sed 's/"/\\"/g' | tr -d '\n')
#IDP_METADATA_CONTENT=$(base64 -w 0 "${SAML_METADATA_FILE_PATH}")

if [ -z "$IDP_METADATA_CONTENT" ]; then
    echo "❌ Error: Metadata file ($SAML_METADATA_FILE_PATH) is empty."
    exit 1
fi

echo "✅ Metadata XML content read successfully from: $SAML_METADATA_FILE_PATH"

# 3. Inject IdP Metadata CONTENT into Terraform for Phase 3
echo
echo "3. Injecting IdP Metadata CONTENT into $SAML_VARS_FILE for Phase 3..."

# Create or overwrite the auto-generated tfvars file inside the terraform directory
cat > "$SAML_VARS_FILE" << EOF
# Auto-generated by saml_automation.sh (Manual Content Flow)
saml_idp_metadata_content = "$IDP_METADATA_CONTENT"
EOF

echo "✅ Terraform variable file created successfully. Proceed to Phase 3."

# ======================================================================
# PHASE 3: Final Deploy (Completes SAML configuration)
# ======================================================================
if [[ "$PHASES_TO_RUN" == *3* ]]; then
    echo "4. PHASE 3: Final deploy to apply SAML IdP and ALB Listener changes..."

    # Re-run the full apply. Terraform will now automatically find and load the 
    # 'saml.auto.tfvars' file, which sets the variable to enable the conditional SAML resources.
    (cd "$TERRAFORM_DIR" && terraform apply -auto-approve $TARGET_VARS)

    if [ $? -ne 0 ]; then
        echo "❌ Final Terraform apply failed." | tee -a "$LOG_FILE"
        exit 1
    fi

    echo "===================================================="
    echo "✅ Deployment Complete! Infrastructure is fully configured."
    echo "===================================================="

    # Output the final URL for user access
    WEBUI_URL=$(cd "$TERRAFORM_DIR" && terraform output -raw webui_sso_url)
    echo "Access URL (SSO Protected): $WEBUI_URL"
else
    echo "----------------------------------------------------" | tee -a "$LOG_FILE"
    echo "4. Skipping PHASE 3." | tee -a "$LOG_FILE"
    echo "----------------------------------------------------" | tee -a "$LOG_FILE"
    
    if [[ "$PHASES_TO_RUN" == *1* ]]; then
        echo "NOTE: Deployment halted after Phase 1. Run './deploy.sh 23' or './deploy.sh' to complete." | tee -a "$LOG_FILE"
    fi
fi
