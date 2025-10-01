# File: ./terraform/modules/efs_sg/variables.tf

variable "name" {
  description = "The name of the EFS security group."
  type        = string
}

variable "vpc_id" {
  description = "The VPC ID."
  type        = string
}

variable "ecs_security_group_id" {
  description = "The Security Group ID of the ECS tasks (source for NFS)."
  type        = string
}
