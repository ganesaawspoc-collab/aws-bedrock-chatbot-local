# File: ./terraform/modules/efs_sg/outputs.tf

output "security_group_id" {
  description = "The ID of the EFS Security Group."
  value       = aws_security_group.efs_sg.id
}
