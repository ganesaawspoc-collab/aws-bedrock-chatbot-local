#!/bin/bash
set -e

# --- Configuration ---
TERRAFORM_DIR="./terraform"
BACKEND_ENV=".env"
LOG_FILE="$TERRAFORM_DIR/undeployment.log"
CLEANUP_SCRIPT="./clean_project.sh"
# CRITICAL: Path to the new cleanup script
SAML_VARS_FILE="$TERRAFORM_DIR/saml.auto.tfvars"

# --- Argument Processing and Phase Selection ---
# Default to the safest reverse order: External Cleanup (2), AWS Destroy (3), Local Cleanup (1)
PHASES_TO_RUN="${1:-231}"
# Ensure the argument is only digits 1, 2, or 3
if ! [[ "$PHASES_TO_RUN" =~ ^[123]+$ ]]; then
    echo "❌ Error: Invalid argument. Please use a combination of 1, 2, and 3 (e.g., 2, 3, 23, 231)." | tee -a "$LOG_FILE"
    exit 1
fi

echo "====================================================" | tee -a "$LOG_FILE"
echo "💥 Initiating Undeployment (Phases: ${PHASES_TO_RUN}) 💥" | tee -a "$LOG_FILE"
echo "====================================================" | tee -a "$LOG_FILE"

# --- Load Configuration and Calculate Names ---
if [ ! -f "$BACKEND_ENV" ]; then
    echo "❌ Error: Configuration file '$BACKEND_ENV' not found."
    exit 1
fi
source "$BACKEND_ENV"

# Use values from .env (Ensuring all variables are cleanly loaded)
ACCOUNT_ID="${ACCOUNT_ID}"
REGION="${REGION}"
BACKEND_BUCKET_NAME="${PROJECT_NAME}-tfstate-${ACCOUNT_ID}"
LOCK_TABLE_NAME="${PROJECT_NAME}-state-lock-table"

# Construct variable flags
VPC_VAR=""
VPC_CREATE_FLAG="-var=create_vpc=true" # Default flag

if [ -n "$VPC_ID" ]; then
    echo "✅ VPC_ID was set ($VPC_ID) during deployment. Using for destroy."
    VPC_VAR="-var=vpc_id=$VPC_ID"
    # Overwrite create flag to false if VPC_ID is set, for explicit Terraform control
    VPC_CREATE_FLAG="-var=create_vpc=false" 
else
    echo "⚠️ VPC_ID was empty during deployment. Setting create_vpc=true for consistency."
    VPC_CREATE_FLAG="-var=create_vpc=true"
fi

# Multi-line variable definition for TARGET_VARS
TARGET_VARS=" \
-var=account_id=$ACCOUNT_ID \
-var=project_name=$PROJECT_NAME \
-var=region=$REGION \
-var=aws_region_global=$AWS_REGION_GLOBAL \
-var=profile=$PROFILE \
-var=domain_name=$DOMAIN_NAME \
-var=subdomain_name=$SUBDOMAIN_NAME \
-var=global_acm_arn=$GLOBAL_ACM_ARN \
-var=regional_acm_arn=$REGIONAL_ACM_ARN \
-var=google_admin_user=$GOOGLE_ADMIN_USER \
-var=aws_secret_name_google_password=$AWS_SECRET_NAME_GOOGLE_PASSWORD \
$VPC_VAR \
$VPC_CREATE_FLAG \
"

echo "===================================================="
echo "💥 Initiating Terraform Destroy (Undeployment) 💥"
echo "=================================================="

cd "$TERRAFORM_DIR"

# 1. Terraform Init
echo "1. Running Terraform Initialization..."
terraform init -upgrade \
-backend-config="bucket=${PROJECT_NAME}-tfstate-${ACCOUNT_ID}" \
-backend-config="key=${PROJECT_NAME}/terraform.tfstate" \
-backend-config="region=$REGION" \
-backend-config="encrypt=true" \
-backend-config="dynamodb_table=${PROJECT_NAME}-state-lock-table"

if [ $? -ne 0 ]; then
    echo "❌ Terraform initialization failed." | tee -a "$LOG_FILE"
    exit 1
fi
cd .. # Return to root directory

# ======================================================================
# PHASE 2: External Cleanup (Google SAML Application) - NOW MANUAL
# ======================================================================
if [[ "$PHASES_TO_RUN" == *2* ]]; then
    echo "----------------------------------------------------" | tee -a "$LOG_FILE"
    echo "2. MANUAL PHASE: External cleanup for Google SAML application." | tee -a "$LOG_FILE"
    echo "----------------------------------------------------" | tee -a "$LOG_FILE"

    echo "⚠️ MANUAL ACTION REQUIRED: The Google SAML application was configured manually." | tee -a "$LOG_FILE"
    echo "Please log into the Google Workspace Admin Console (admin.google.com)." | tee -a "$LOG_FILE"
    echo "Navigate to Apps -> Web and mobile apps, find your OpenWebUI SAML app, and delete it." | tee -a "$LOG_FILE"
    echo "✅ PHASE 2: External cleanup instructions complete." | tee -a "$LOG_FILE"
else
    echo "----------------------------------------------------" | tee -a "$LOG_FILE"
    echo "2. Skipping PHASE 2: External Cleanup." | tee -a "$LOG_FILE"
    echo "----------------------------------------------------" | tee -a "$LOG_FILE"
fi

# ======================================================================
# PHASE 3: AWS Infrastructure Destroy (Terraform Destroy)
# ======================================================================
if [[ "$PHASES_TO_RUN" == *3* ]]; then
    echo "----------------------------------------------------" | tee -a "$LOG_FILE"
    echo "3. Executing PHASE 3: Running full terraform destroy to remove all infrastructure..." | tee -a "$LOG_FILE"
    echo "----------------------------------------------------" | tee -a "$LOG_FILE"
    cd "$TERRAFORM_DIR"

    # FIX: Quote the variable to handle multi-line/space issues
    terraform destroy -auto-approve $TARGET_VARS

    if [ $? -ne 0 ]; then
        echo "❌ Terraform destroy failed. Check logs for details." | tee -a "$LOG_FILE"
        cd ..
        exit 1
    fi
    cd ..
    echo "✅ PHASE 3: AWS Infrastructure Destroy complete." | tee -a "$LOG_FILE"
else
    echo "----------------------------------------------------" | tee -a "$LOG_FILE"
    echo "3. Skipping PHASE 3: AWS Infrastructure Destroy." | tee -a "$LOG_FILE"
    echo "----------------------------------------------------" | tee -a "$LOG_FILE"
fi

# ======================================================================
# PHASE 1: aggressive and Local Cache Cleanup
# ======================================================================
if [[ "$PHASES_TO_RUN" == *1* ]]; then
    echo
    echo "--- 1. Running Local Cleanup (Phase 1) ---" | tee -a "$LOG_FILE"

    if [ -f "$CLEANUP_SCRIPT" ]; then
        if ! "$CLEANUP_SCRIPT" "$REGION" "$PROJECT_NAME"; then
            echo "❌ Aggressive cleanup failed. Manual intervention is required."
            exit 1
        fi
    else
        echo "Note: Cleanup script '$CLEANUP_SCRIPT' not found. Skipping aggressive cleanup."
    fi

    echo "Cleaning up local terraform cache and state files..."
    rm -rf "$TERRAFORM_DIR/.terraform"
    rm -f "$TERRAFORM_DIR/.terraform.lock.hcl"
    # CRITICAL: Clean up the auto-generated SAML variables file
    # 🧹 CLEANUP: Delete the SAML variables file
    if [ -f "$SAML_VARS_FILE" ]; then
        rm -f "$SAML_VARS_FILE"
        echo "Cleaned up auto-generated SAML tfvars file: $SAML_VARS_FILE" | tee -a "$LOG_FILE"
    fi

    echo "✅ PHASE 1: Local Cleanup complete." | tee -a "$LOG_FILE"
else
    # Correct closing else block for the Phase 1 IF statement
    echo "----------------------------------------------------" | tee -a "$LOG_FILE"
    echo "1. Skipping PHASE 1: Local Cleanup." | tee -a "$LOG_FILE"
    echo "----------------------------------------------------" | tee -a "$LOG_FILE"
fi

echo "✅ Undeployment sequence complete."
