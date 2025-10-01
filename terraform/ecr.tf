locals {
  # Assuming the corrected relative path from the previous interaction is what you are using:
  bag_working_dir       = "assets/bedrock-access-gateway/src"
  openwebui_working_dir = "assets/open-webui"
  mcpo_working_dir      = "assets/mcpo"
}

# ECR Repositories
resource "aws_ecr_repository" "bag_repository" {
  name                 = "bedrock-access-gateway"
  image_tag_mutability = "MUTABLE"
  force_delete         = true
}

resource "aws_ecr_repository" "openwebui_repository" {
  name                 = "openwebui"
  image_tag_mutability = "MUTABLE"
  force_delete         = true
}

resource "aws_ecr_repository" "mcpo_repository" {
  name                 = "mcpo"
  image_tag_mutability = "MUTABLE"
  force_delete         = true
}

# Build and push Docker images to ECR (using docker buildx for multi-platform support)

# Ensure you have initialized and are using a 'docker buildx' builder before running 'terraform apply'.
# Run: docker buildx create --use

resource "null_resource" "build_bag_image" {
  triggers = {
    dir_sha1 = sha1(join("", [for f in fileset(local.bag_working_dir, "**") : filesha1("${local.bag_working_dir}/${f}")]))
  }

  provisioner "local-exec" {
    working_dir = local.bag_working_dir
    command     = <<EOF
        aws ecr get-login-password --region ${var.region} --profile ${var.profile} | docker login --username AWS --password-stdin ${var.account_id}.dkr.ecr.${var.region}.amazonaws.com
        
        # FIX: Use 'docker buildx build' with '--push' for reliable cross-architecture building.
        # This resolves the 'exec format error'.
        docker buildx build \
        -t ${aws_ecr_repository.bag_repository.repository_url}:latest \
        -f Dockerfile_ecs --platform=linux/arm64 . \
        --push
    EOF
  }

  depends_on = [aws_ecr_repository.bag_repository]
}

resource "null_resource" "build_webui_image" {
  # ... other configuration ...

  provisioner "local-exec" {
    # Replace the existing command with this sequence:
    command = <<-EOT
      # 1. Login to ECR
      aws ecr get-login-password --region ${var.region} --profile default | docker login --username AWS --password-stdin ${aws_ecr_repository.openwebui_repository.repository_url}

      # 2. PULL the official pre-built image (assuming the official tag is openwebui/openwebui:latest)
      #    Ensure this pull command is specific to your target architecture (arm64)
      docker pull --platform=linux/arm64 ghcr.io/open-webui/open-webui:latest
      
      # 3. Re-TAG the pulled image for your ECR repository
      docker tag ghcr.io/open-webui/open-webui:latest ${aws_ecr_repository.openwebui_repository.repository_url}:latest

      # 4. PUSH the re-tagged image to your ECR repository
      docker push ${aws_ecr_repository.openwebui_repository.repository_url}:latest
    EOT
    
    # ... rest of the block ...
  }
}

resource "null_resource" "build_mcpo_image" {
  triggers = {
    dir_sha1 = sha1(join("", [for f in fileset(local.mcpo_working_dir, "**") : filesha1("${local.mcpo_working_dir}/${f}")]))
  }

  provisioner "local-exec" {
    working_dir = local.mcpo_working_dir
    command     = <<EOF
        aws ecr get-login-password --region ${var.region} --profile ${var.profile} | docker login --username AWS --password-stdin ${var.account_id}.dkr.ecr.${var.region}.amazonaws.com
        
        # FIX: Use 'docker buildx build' with '--push'
        docker buildx build \
        -t ${aws_ecr_repository.mcpo_repository.repository_url}:latest \
        --platform=linux/arm64 . \
        --push
    EOF
  }

  depends_on = [aws_ecr_repository.mcpo_repository]
}
