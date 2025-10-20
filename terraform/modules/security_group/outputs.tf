# If your module uses 'id'
output "id" {
  description = "The ID of the security group"
  value       = aws_security_group._.id
}

# If your module intended to use 'security_group_id'
output "security_group_id" {
  description = "The ID of the security group (alias for compatibility)."
  value       = aws_security_group._.id
}
