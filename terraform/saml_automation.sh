#!/bin/bash
set -e

TERRAFORM_DIR="$1"
VARS_FILE="$TERRAFORM_DIR/terraform.tfvars"
REGION="$2"
SECRET_MANAGER_NAME="$3"
GOOGLE_ADMIN_USER="$4"

# 1. Fetch Google Admin Password from AWS Secrets Manager
echo "-> 1. Fetching Google Admin password from Secrets Manager: $SECRET_MANAGER_NAME..."
GOOGLE_PASSWORD=$(aws secretsmanager get-secret-value \
    --secret-id "$SECRET_MANAGER_NAME" \
    --query SecretString \
    --output text \
    --region "$REGION"
)
if [ -z "$GOOGLE_PASSWORD" ]; then
    echo "❌ Error: Could not retrieve password from Secrets Manager."
    exit 1
fi
echo "✅ Password retrieved."

# 2. Extract Cognito SP Metadata from Terraform State
echo "-> 2. Extracting Cognito SP Metadata from Terraform State..."
SP_ACS_URL=$(cd "$TERRAFORM_DIR" && terraform output -raw cognito_sp_acs_url)
SP_ENTITY_ID=$(cd "$TERRAFORM_DIR" && terraform output -raw cognito_sp_entity_id)
SP_SIGNOUT_URL=$(cd "$TERRAFORM_DIR" && terraform output -raw cognito_sp_signout_url)

if [ -z "$SP_ENTITY_ID" ]; then
    echo "❌ Error: Could not extract Cognito SP Entity ID from state. Has the first apply (Stage 1) run successfully?"
    exit 1
fi
echo "✅ Cognito SP Metadata extracted."

# 3. CRITICAL MANUAL/API STEP: Configure Google Workspace SAML App
echo "-> 3. Attempting to configure Google Workspace SAML App via API..."

# =========================================================================================
# ⚠️ ACTION REQUIRED: IMPLEMENT GOOGLE ADMIN SDK/API INTERACTION HERE ⚠️
# The following section MUST be replaced with code (e.g., Python, Go) that:
# 1. Uses $GOOGLE_ADMIN_USER and $GOOGLE_PASSWORD for authentication.
# 2. Creates/Updates the SAML App in the Google Admin Console using:
#    - ACS URL (Destination URL): $SP_ACS_URL
#    - Entity ID (Audience URL): $SP_ENTITY_ID
#    - SLO URL: $SP_SIGNOUT_URL
# 3. Retrieves the resulting Google IdP Metadata URL.
# =========================================================================================

# Placeholder/Example of the required output:
# In a real script, this variable would be set by the API call.
GOOGLE_IDP_METADATA_URL="https://YOUR-REAL-GOOGLE-IDP-METADATA-URL.com/saml-metadata"

if [ "$GOOGLE_IDP_METADATA_URL" == "https://YOUR-REAL-GOOGLE-IDP-METADATA-URL.com/saml-metadata" ]; then
    echo "⚠️ WARNING: Google API integration is a placeholder. Please replace this with a real tool."
    echo "Using placeholder metadata URL: $GOOGLE_IDP_METADATA_URL"
fi

# 4. Inject the Google IdP Metadata URL back into terraform.tfvars
echo "-> 4. Injecting Google IdP Metadata URL into $VARS_FILE..."
ESCAPED_URL=$(echo "$GOOGLE_IDP_METADATA_URL" | sed 's/[\/&]/\\&/g')

# Use sed to find and replace the saml_idp_metadata_url variable in the tfvars file
sed -i.bak "/^saml_idp_metadata_url/c\saml_idp_metadata_url = \"$ESCAPED_URL\"" "$VARS_FILE"
rm "$VARS_FILE.bak"
echo "✅ $VARS_FILE updated successfully. Ready for Stage 3 deployment."

exit 0
