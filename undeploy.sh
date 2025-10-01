#!/bin/bash
set -e

# --- Configuration ---
PROJECT_ROOT=$(pwd) # Ensure PROJECT_ROOT is defined for robust pathing
TERRAFORM_DIR="./terraform"
CLEANUP_SCRIPT="$TERRAFORM_DIR/clean_project.sh"
LOG_FILE="$TERRAFORM_DIR/undeployment.log"
BACKEND_ENV="$PROJECT_ROOT/.env"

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
echo "💥 Initiating full infrastructure UNDEPLOYMENT 💥"
echo "==================================================="

# 1. Initialize Terraform (Connect to S3 Backend Dynamically)
echo "1. Initializing Terraform (connecting to S3 backend)..."

# Pass all backend parameters dynamically using -backend-config
(cd "$TERRAFORM_DIR" && terraform init \
    -backend-config="bucket=$BACKEND_BUCKET_NAME" \
    -backend-config="key=${PROJECT_NAME}/terraform.tfstate" \
    -backend-config="region=$REGION" \
    -backend-config="encrypt=true" \
    -backend-config="dynamodb_table=$LOCK_TABLE_NAME")
if [ $? -ne 0 ]; then
    echo "❌ Terraform initialization failed. Cannot connect to S3 state." | tee -a "$LOG_FILE"
    exit 1
fi

# 2. Running terraform destroy to remove all managed infrastructure...
# Pass both the 'account_id' AND the 'profile' variables using -var flags.
(cd "$TERRAFORM_DIR" && terraform destroy -auto-approve \
    -var="account_id=$ACCOUNT_ID" \
    -var="profile=$PROFILE")
DESTROY_STATUS=$?

if [ $DESTROY_STATUS -ne 0 ]; then
    echo "💣 WARNING: Terraform destroy FAILED or was incomplete. Managed resources may still exist." | tee -a "$LOG_FILE"
    echo "Proceeding to aggressive cleanup for residuals..."
fi

# 3. Aggressive Cleanup (for Unmanaged/Residual Resources Only)
echo
echo "3. Running aggressive cleanup script to remove residual AWS resources..."

# CRITICAL CHANGE: Pass variables as arguments to the cleanup script.
if ! "$CLEANUP_SCRIPT" "$REGION" "$PROJECT_NAME"; then
    echo "❌ Aggressive cleanup failed. Manual intervention is required."
    exit 1
fi

# 4. Local Cache Cleanup
echo
echo "4. Removing local cache (.terraform) for a fresh start later..."
rm -rf "$TERRAFORM_DIR/.terraform"

echo
echo "✅ Undeployment and Cleanup complete."
exit 0
