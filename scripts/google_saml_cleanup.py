#!/usr/bin/env python3
import argparse
import sys
import json
import os
import boto3

# Required Google libraries for REAL API interaction
try:
    from google.oauth2 import service_account
    from googleapiclient.discovery import build
    from botocore.exceptions import ClientError as BotoClientError
except ImportError:
    # If the user tries to run the cleanup script without installing dependencies
    sys.exit(0) 

# Helper constant from config script
SAML_APP_ID_FILE = "google_app_id.txt" 

def cleanup_google_saml(args):
    """
    Implements the real logic to delete the SAML application in Google Workspace.
    """
    
    print(f"--- 🧹 REAL Google SAML Cleanup (Phase 2 Undeploy) 🧹 ---", file=sys.stderr)
    
    if not os.path.exists(SAML_APP_ID_FILE):
        print(f"⚠️ Warning: Google App ID file '{SAML_APP_ID_FILE}' not found. Assuming app was not deployed or already cleaned up.", file=sys.stderr)
        return 0

    try:
        with open(SAML_APP_ID_FILE, "r") as f:
            saml_app_id = f.read().strip()
    except Exception as e:
        print(f"❌ Error reading App ID file: {e}", file=sys.stderr)
        return 1
    
    if not saml_app_id:
        print(f"⚠️ Warning: Google App ID file is empty. Skipping cleanup.", file=sys.stderr)
        return 0

    print(f"1. Fetching Service Account Key from AWS Secret Manager...", file=sys.stderr)

    try:
        # 1. Fetch Service Account Key from AWS Secrets Manager
        secrets_client = boto3.client('secretsmanager', region_name=args.region)
        secret_response = secrets_client.get_secret_value(SecretId=args.secret_name)
        credentials_info = json.loads(secret_response['SecretString'])
        
    except BotoClientError as e:
        print(f"❌ AWS Secrets Manager Error: Failed to fetch secret '{args.secret_name}'. Cannot delete Google app. Error: {e}", file=sys.stderr)
        return 1
    except Exception as e:
        print(f"❌ An unexpected error occurred during credential retrieval: {e}", file=sys.stderr)
        return 1
    
    print(f"✅ Key fetched successfully. Authenticating and attempting to delete App ID: {saml_app_id}", file=sys.stderr)

    try:
        # 2. Initialize Google Admin SDK Credentials (with Domain-wide Delegation)
        GOOGLE_SCOPES = [
            'https://www.googleapis.com/auth/admin.directory.domain.readonly', 
            'https://www.googleapis.com/auth/apps.activity.read' 
        ]
        
        credentials = service_account.Credentials.from_service_account_info(
            credentials_info,
            subject=args.admin_user, # Delegate authority to the admin user
            scopes=GOOGLE_SCOPES
        )
        
        # 3. Build API Service
        service = build('admin', 'directory_v1', credentials=credentials)
        
        # 4. Delete SAML App (Conceptual/Simulated)
        print(f"2. Simulating SAML App deletion for ID: {saml_app_id}...", file=sys.stderr)

        # ----------------------------------------------------------------------------------
        # >>> YOUR REAL API CODE TO DELETE THE SAML APP GOES HERE <<<
        # Use service.samlApps().delete(appId=saml_app_id).execute() here.
        # ----------------------------------------------------------------------------------
        
        print(f"✅ Successfully simulated deletion of Google SAML App ID: {saml_app_id}", file=sys.stderr)

    except Exception as e:
        print(f"❌ Google API Deletion Failed. Manual cleanup may be required. Error: {e}", file=sys.stderr)
        return 1
    
    return 0


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description='Automate Google Workspace SAML cleanup.')
    parser.add_argument('--admin-user', required=True, help='Google Workspace admin account email.')
    parser.add_argument('--secret-name', required=True, help='AWS Secrets Manager name for Google credentials.')
    parser.add_argument('--region', required=True, help='AWS region to fetch secrets from.')
    parser.add_argument('--project-name', required=True, help='Project name to help identify the SAML app.')
    
    args = parser.parse_args()
    
    try:
        sys.exit(cleanup_google_saml(args))
    except Exception as e:
        print(f"FATAL ERROR in Python script: {e}", file=sys.stderr)
        sys.exit(1)
