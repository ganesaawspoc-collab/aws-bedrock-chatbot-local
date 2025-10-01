# File: ./terraform/modules/efs_sg/main.tf

resource "aws_security_group" "efs_sg" {
  name        = var.name
  vpc_id      = var.vpc_id
  description = "Security group for EFS mount targets"

  # Standard all-outbound Egress
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# CRITICAL FIX: Use a dedicated rule resource to allow access from ECS tasks
resource "aws_security_group_rule" "allow_nfs_from_ecs" {
  type                     = "ingress"
  from_port                = 2049 # NFS protocol port
  to_port                  = 2049
  protocol                 = "tcp"
  security_group_id        = aws_security_group.efs_sg.id
  # References the ID passed from the calling module
  source_security_group_id = var.ecs_security_group_id 
  description              = "Allow NFS access from ECS Tasks"
}
