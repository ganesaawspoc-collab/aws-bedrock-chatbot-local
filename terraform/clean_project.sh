#!/bin/bash
set -e

# --------------------------------------------------------------------------------
# --- Load Configuration from Command-line Arguments (Passed by deploy.sh) ---
# --------------------------------------------------------------------------------
REGION="$1"
PROJECT_PREFIX="$2"

if [ -z "$REGION" ] || [ -z "$PROJECT_PREFIX" ]; then
    echo "❌ Error: Required arguments (REGION, PROJECT_PREFIX) not provided to cleanup script."
    echo "Please ensure deploy.sh is passing \$REGION and \$PROJECT_NAME."
    exit 1
fi

# Dynamically construct names using the passed variables
ACCOUNT_ID=$(aws sts get-caller-identity --query "Account" --output text)
CLUSTER_NAME="${PROJECT_PREFIX}-cluster"
TASK_EXECUTION_ROLE_NAME="${CLUSTER_NAME}-task-execution-role"
BAG_SERVICE_ROLE_NAME="${CLUSTER_NAME}-bag-service-role"
WEBUI_ECR_REPO="openwebui"

echo "==================================================="
echo "🧹 AGGRESSIVE CLEANUP: Targeting Resources with Prefix: $PROJECT_PREFIX 🧹"
echo "==================================================="

# --- Helper Functions ---

# ====================================================================
# Function: Delete ECS Services and Cluster
# ====================================================================
delete_ecs_resources() {
    echo "0. Deleting ECS Services and Cluster..."
    if aws ecs describe-clusters --cluster "$CLUSTER_NAME" --region "$REGION" --query 'clusters[0].clusterArn' --output text 2>/dev/null | grep -q 'arn'; then
        # Force-stop all running tasks
        aws ecs list-tasks --cluster "$CLUSTER_NAME" --region "$REGION" --query 'taskArns[]' --output text | tr '\t' '\n' | while read task_arn; do
            if [ -n "$task_arn" ]; then
                echo "  Stopping task: $task_arn"
                aws ecs stop-task --cluster "$CLUSTER_NAME" --task "$task_arn" --reason "Cleanup" --region "$REGION" >/dev/null 2>&1 || true
            fi
        done

        # Delete services
        aws ecs list-services --cluster "$CLUSTER_NAME" --region "$REGION" --query 'serviceArns[]' --output text | tr '\t' '\n' | while read service_arn; do
            if [ -n "$service_arn" ]; then
                service_name=$(basename "$service_arn")
                echo "  Deleting service: $service_name"
                aws ecs update-service --cluster "$CLUSTER_NAME" --service "$service_name" --desired-count 0 --region "$REGION" >/dev/null 2>&1 || true
                aws ecs delete-service --cluster "$CLUSTER_NAME" --service "$service_name" --force --region "$REGION" >/dev/null 2>&1 || true
            fi
        done
        # Delete cluster
        aws ecs delete-cluster --cluster "$CLUSTER_NAME" --region "$REGION" >/dev/null 2>&1 || true
        echo "Deleted ECS Cluster: $CLUSTER_NAME"
    else
        echo "ECS Cluster $CLUSTER_NAME not found."
    fi
}

# ====================================================================
# Function: Delete ALB and Target Group (Targeted by Name)
# ====================================================================
delete_alb_resources() {
    echo "1. Deleting ALB and Target Group (Targeted)..."
    ALB_NAME_PREFIX="${PROJECT_PREFIX}-alb"
    ALB_ARN=$(aws elbv2 describe-load-balancers --region "$REGION" --query "LoadBalancers[?LoadBalancerName=='${ALB_NAME_PREFIX}'].LoadBalancerArn" --output text 2>/dev/null)

    if [ -n "$ALB_ARN" ]; then
        echo "  Found ALB: $ALB_ARN. Deleting..."

        # 1. Delete Listeners and associated rules first
        for listener_arn in $(aws elbv2 describe-listeners --load-balancer-arn "$ALB_ARN" --query 'Listeners[].ListenerArn' --output text --region "$REGION"); do
            aws elbv2 delete-listener --listener-arn "$listener_arn" --region "$REGION" || true
        done

        # 2. Delete the ALB
        aws elbv2 delete-load-balancer --load-balancer-arn "$ALB_ARN" --region "$REGION" || true

        # 3. Wait for ALB to delete (optional, but good practice)
        echo "  Waiting for ALB deletion (up to 60s)..."
        aws elbv2 wait load-balancers-deleted --load-balancer-arns "$ALB_ARN" --region "$REGION" 2>/dev/null || true

        echo "Deleted ALB."
    fi
    # Delete orphaned Target Groups if they exist (Target Group name is derived from project prefix)
    TG_NAME="${PROJECT_PREFIX}-target-group"
    TG_ARN=$(aws elbv2 describe-target-groups --region "$REGION" --query "TargetGroups[?TargetGroupName=='${TG_NAME}'].TargetGroupArn" --output text 2>/dev/null)
    if [ -n "$TG_ARN" ]; then
        echo "  Found orphaned Target Group: $TG_NAME. Deleting..."
        aws elbv2 delete-target-group --target-group-arn "$TG_ARN" --region "$REGION" || true
        echo "Deleted Target Group."
    fi
    echo "ALB and Target Group cleanup attempted."
}

# ====================================================================
# Function: Delete EFS File System (Targeted by Creation Token)
# ====================================================================
delete_efs_resources() {
    echo "2. Deleting EFS File System (Targeted by Creation Token)..."
    EFS_ID=$(aws efs describe-file-systems --region "$REGION" --query "FileSystems[?CreationToken=='${PROJECT_PREFIX}-efs'].FileSystemId" --output text 2>/dev/null)
    if [ -n "$EFS_ID" ]; then
        echo "  Attempting to delete EFS Mount Targets for $EFS_ID..."
        for mount_target_id in $(aws efs describe-mount-targets --file-system-id "$EFS_ID" --query 'MountTargets[].MountTargetId' --output text --region "$REGION"); do
            aws efs delete-mount-target --mount-target-id "$mount_target_id" --region "$REGION" || true
        done
        echo "  Waiting 30 seconds for EFS Mount Targets to clear..."
        sleep 30
        aws efs delete-file-system --file-system-id "$EFS_ID" --region "$REGION" >/dev/null 2>&1 || true
        echo "Deleted EFS File System: $EFS_ID"
    else
        echo "EFS File System not found."
    fi
}

# ====================================================================
# Function: Delete IAM Roles and CloudWatch Logs
# ====================================================================
delete_iam_roles() {
    echo "3. Deleting IAM Roles and CloudWatch Logs..."
    
    # --- Delete IAM Roles ---
    ROLES_TO_DELETE=("$TASK_EXECUTION_ROLE_NAME" "$BAG_SERVICE_ROLE_NAME")
    for role_name in "${ROLES_TO_DELETE[@]}"; do
        if aws iam get-role --role-name "$role_name" --region "$REGION" >/dev/null 2>&1; then
            echo "  Cleaning and deleting $role_name"
            # Detach all policies
            for policy_arn in $(aws iam list-attached-role-policies --role-name "$role_name" --query 'AttachedPolicies[].PolicyArn' --output text --region "$REGION"); do
                aws iam detach-role-policy --role-name "$role_name" --policy-arn "$policy_arn" --region "$REGION" || true
            done
            # Delete the role
            aws iam delete-role --role-name "$role_name" --region "$REGION" || true
        fi
    done
    
    # --- Delete CloudWatch Log Groups for ECS tasks ---
    echo "  Deleting ECS CloudWatch Log Groups..."
    aws logs describe-log-groups \
        --log-group-name-prefix "/ecs/${CLUSTER_NAME}" \
        --query 'logGroups[].logGroupName' \
        --output text \
        --region "$REGION" | while read log_group; do
            echo "  -> Deleting Log Group: $log_group"
            aws logs delete-log-group --log-group-name "$log_group" --region "$REGION" 2>/dev/null || true
    done

    echo "IAM Roles and Log Groups cleanup complete."
}

# ====================================================================
# Function: Release EIPs
# ====================================================================
release_eips() {
    echo "4. Releasing orphaned Elastic IPs..."
    EIPS_TO_RELEASE=$(aws ec2 describe-addresses --region "$REGION" --query "Addresses[?AssociationId == null && PublicIp != null].AllocationId" --output text)
    if [ -z "$EIPS_TO_RELEASE" ]; then
        echo "  No unassociated EIPs found to release."
    else
        echo "  Releasing unassociated EIPs: $EIPS_TO_RELEASE"
        for alloc_id in $EIPS_TO_RELEASE; do
            aws ec2 release-address --allocation-id "$alloc_id" --region "$REGION" || true
            echo "  Released EIP with AllocationId: $alloc_id"
        done
    fi
}

# ====================================================================
# Function: Delete Project VPC
# ====================================================================
delete_vpc() {
    echo "5. Deleting Project VPC (Highly Targeted)..."

    # Find VPC by Cluster Name tag (Assumes VPC has a recognizable tag)
    VPC_ID=$(aws ec2 describe-vpcs --filters "Name=tag:Name,Values=*${PROJECT_PREFIX}*" --region "$REGION" --query 'Vpcs[0].VpcId' --output text 2>/dev/null)

    if [ "$VPC_ID" == "None" ] || [ -z "$VPC_ID" ]; then
        echo "VPC with Name tag *${PROJECT_PREFIX}* not found. Proceeding."
        return 0
    fi

    echo "Found VPC: $VPC_ID. Starting aggressive deletion of networking components."

    # 1. Delete NAT Gateways
    NAT_GW_IDS=$(aws ec2 describe-nat-gateways --filter Name=vpc-id,Values="$VPC_ID" --query 'NatGateways[].NatGatewayId' --output text --region "$REGION")
    for nat_gw_id in $NAT_GW_IDS; do
        echo "  Deleting NAT Gateway: $nat_gw_id"
        aws ec2 delete-nat-gateway --nat-gateway-id "$nat_gw_id" --region "$REGION" || true
    done
    if [ -n "$NAT_GW_IDS" ]; then
        echo "  Waiting for NAT Gateway deletion..."
        aws ec2 wait nat-gateway-deleted --nat-gateway-ids $NAT_GW_IDS --region "$REGION" 2>/dev/null || true
    fi

    # 2. Delete Endpoints (Interface and Gateway)
    VPCE_IDS=$(aws ec2 describe-vpc-endpoints --filters Name=vpc-id,Values="$VPC_ID" --query 'VpcEndpoints[].VpcEndpointId' --output text --region "$REGION")
    if [ -n "$VPCE_IDS" ]; then
        echo "  Deleting VPC Endpoints: $VPCE_IDS"
        aws ec2 delete-vpc-endpoints --vpc-endpoint-ids $VPCE_IDS --region "$REGION" || true
    fi

    # 3. Delete Custom Route Tables (MUST disassociate first)
    for rt_id in $(aws ec2 describe-route-tables --filters Name=vpc-id,Values="$VPC_ID" --region "$REGION" --query 'RouteTables[?Associations[0].Main==`false`].RouteTableId' --output text); do
        for rt_assoc_id in $(aws ec2 describe-route-tables --route-table-ids "$rt_id" --query 'RouteTables[].Associations[?Main != `true`].RouteTableAssociationId' --output text --region "$REGION"); do
            aws ec2 disassociate-route-table --association-id "$rt_assoc_id" --region "$REGION" || true
        done
        aws ec2 delete-route-table --route-table-id "$rt_id" --region "$REGION" || true
    done

    # 4. Delete Network Interfaces (Crucial for remaining dependencies)
    for eni_id in $(aws ec2 describe-network-interfaces --filters Name=vpc-id,Values="$VPC_ID" --query 'NetworkInterfaces[].NetworkInterfaceId' --output text --region "$REGION"); do
        aws ec2 delete-network-interface --network-interface-id "$eni_id" --region "$REGION" || true
    done

    # 5. Delete Subnets
    for subnet_id in $(aws ec2 describe-subnets --filters Name=vpc-id,Values="$VPC_ID" --query 'Subnets[].SubnetId' --output text --region "$REGION"); do
        aws ec2 delete-subnet --subnet-id "$subnet_id" --region "$REGION" || true
    done

    # 6. Delete Internet Gateway
    for igw_id in $(aws ec2 describe-internet-gateways --filter Name=attachment.vpc-id,Values="$VPC_ID" --query 'InternetGateways[].InternetGatewayId' --output text --region "$REGION"); do
        aws ec2 detach-internet-gateway --internet-gateway-id "$igw_id" --vpc-id "$VPC_ID" --region "$REGION" || true
        aws ec2 delete-internet-gateway --internet-gateway-id "$igw_id" --region "$REGION" || true
    done

    # 7. Delete VPC
    echo "  Deleting VPC: $VPC_ID"
    aws ec2 delete-vpc --vpc-id "$VPC_ID" --region "$REGION" >/dev/null 2>&1 || true
    echo "Deleted VPC: $VPC_ID"
}

# ====================================================================
# Function: Delete ECR Repositories
# ====================================================================
delete_ecr_repos() {
    echo "6. Deleting ECR Repositories (Targeted)..."
    # Targeting fixed repo names associated with your app
    for repo in "$WEBUI_ECR_REPO" "mcpo" "bedrock-access-gateway"; do
        if aws ecr describe-repositories --repository-names "$repo" --region "$REGION" >/dev/null 2>&1; then
            echo "  Force deleting ECR repo: $repo"
            # Delete all images first (required for force delete to work)
            IMAGE_IDS_JSON=$(aws ecr list-images --repository-name "$repo" --query 'imageIds[*]' --output json --region "$REGION" 2>/dev/null)
            if [ "$IMAGE_IDS_JSON" != "[]" ] && [ -n "$IMAGE_IDS_JSON" ]; then
                aws ecr batch-delete-image \
                    --repository-name "$repo" \
                    --image-ids "$IMAGE_IDS_JSON" \
                    --region "$REGION" 2>/dev/null || true
            fi
            # Force delete the repository
            aws ecr delete-repository --repository-name "$repo" --force --region "$REGION" >/dev/null 2>&1 || true
        fi
    done

    # Clean up ECR logs
    echo "  Deleting ECR-related CloudWatch Log Groups..."
    aws logs describe-log-groups \
        --log-group-name-prefix "/aws/codebuild/ecr" \
        --query 'logGroups[].logGroupName' \
        --output text \
        --region "$REGION" | grep "$PROJECT_PREFIX" | while read log_group; do
            echo "  -> Deleting Log Group: $log_group"
            aws logs delete-log-group --log-group-name "$log_group" --region "$REGION" 2>/dev/null || true
    done

    echo "ECR Repositories and associated logs cleanup attempted."
}

# --------------------------------------------------------------------------------
# --- EXECUTION ORDER ---
# --------------------------------------------------------------------------------

# 1. Remove high-level infrastructure that depends on networking
delete_ecs_resources
delete_alb_resources
delete_efs_resources
delete_iam_roles

# 2. Cleanup orphaned resources
release_eips

# 3. Aggressive deletion of networking and storage components
delete_vpc
delete_ecr_repos

echo "--- PROJECT CLEANUP COMPLETE ---"
