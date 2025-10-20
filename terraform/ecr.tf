locals {
  # Assuming the corrected relative path from the previous interaction is what you are using:
  bag_working_dir       = "assets/bedrock-access-gateway/src"
  openwebui_working_dir = "assets/open-webui"
  mcpo_working_dir      = "assets/mcpo"
  ecr_config = {
    "openwebui_repository" = "openwebui"
    "ollama_repository"    = "ollama"
    "bag_repository"       = "bedrock-access-gateway"
    "mcpo_repository"      = "mcpo"
  }
}

# Dynamic ECR Repositories creation
resource "aws_ecr_repository" "repositories" {
  for_each             = local.ecr_config
  name                 = each.value # The repository name (e.g., "openwebui")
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
        -t ${aws_ecr_repository.repositories["bag_repository"].repository_url}:latest \
        -f Dockerfile_ecs --platform=linux/arm64 . \
        --push
    EOF
  }

  depends_on = [aws_ecr_repository.repositories["bag_repository"]]
}

resource "null_resource" "build_webui_image" {
  triggers = {
    # Keep the triggers to rebuild the image if the source directory changes
    dir_sha1 = sha1(join("", [for f in fileset(local.openwebui_working_dir, "**") : filesha1("${local.openwebui_working_dir}/${f}")]))
  }

  provisioner "local-exec" {
    command = <<-EOT
      # 1. Login to ECR (Updated Reference)
      aws ecr get-login-password --region ${var.region} --profile ${var.profile} | docker login --username AWS --password-stdin ${aws_ecr_repository.repositories["openwebui_repository"].repository_url}

      # 2. PULL the official pre-built image
      docker pull --platform=linux/arm64 ghcr.io/open-webui/open-webui:latest

      # 3. Re-TAG the pulled image for your ECR repository (Updated Reference)
      docker tag ghcr.io/open-webui/open-webui:latest ${aws_ecr_repository.repositories["openwebui_repository"].repository_url}:latest

      # 4. PUSH the re-tagged image to your ECR repository (Updated Reference)
      docker push ${aws_ecr_repository.repositories["openwebui_repository"].repository_url}:latest
    EOT
  }

  # CRITICAL FIX: Add explicit dependency on the new ECR resource reference
  depends_on = [
    aws_ecr_repository.repositories["openwebui_repository"]
  ]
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
        -t ${aws_ecr_repository.repositories["mcpo_repository"].repository_url}:latest \
        --platform=linux/arm64 . \
        --push
    EOF
  }

  depends_on = [aws_ecr_repository.repositories["mcpo_repository"]]
}

resource "null_resource" "build_ollama_image" {
  # Since Ollama typically doesn't have local code changes, we omit the trigger,
  # but rely on the explicit dependency to ensure the ECR repository exists first.
  
  provisioner "local-exec" {
    command = <<-EOT
      # 1. Login to ECR
      aws ecr get-login-password --region ${var.region} --profile ${var.profile} | docker login --username AWS --password-stdin ${aws_ecr_repository.repositories["ollama_repository"].repository_url}

      # 2. PULL the official image (Ensure platform matches your Fargate task definition, assuming ARM64 from other builds)
      docker pull --platform=linux/arm64 ollama/ollama:latest

      # 3. Re-TAG the pulled image for your ECR repository
      docker tag ollama/ollama:latest ${aws_ecr_repository.repositories["ollama_repository"].repository_url}:latest

      # 4. PUSH the re-tagged image to your ECR repository
      docker push ${aws_ecr_repository.repositories["ollama_repository"].repository_url}:latest
    EOT
  }

  depends_on = [
    aws_ecr_repository.repositories["ollama_repository"]
  ]
}
