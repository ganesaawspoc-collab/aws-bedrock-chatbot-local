#######################################
# Security Group
#######################################
resource "aws_security_group" "_" {
  name        = var.name
  vpc_id      = var.vpc_id
  description = "Managed by Terraform"

  # --- EGRESS Rules (CIDR-based) ---
  dynamic "egress" {
    for_each = var.cidr_egresses
    content {
      cidr_blocks = egress.value.cidr_blocks
      from_port   = egress.value.port
      to_port     = egress.value.port
      protocol    = egress.value.protocol
    }
  }
}

# --- INGRESS Rules (CIDR-based) ---
resource "aws_security_group_rule" "cidr_ingresses" {
  for_each = { for i, rule in var.cidr_ingresses : i => rule }
  type              = "ingress"
  from_port         = each.value.port
  to_port           = each.value.port
  protocol          = each.value.protocol
  cidr_blocks       = each.value.cidr_blocks
  security_group_id = aws_security_group._.id
}

# --- INGRESS Rules (Security Group ID-based - NO "self") ---
resource "aws_security_group_rule" "sg_ingresses" {
  # This block assumes the input is a map with static keys, which fixes the core dependency error
  for_each = {
    for k, rule in var.security_group_ingresses : tostring(k) => rule
    if !contains(rule.security_groups, "self")
  }
  type                     = "ingress"
  from_port                = each.value.port
  to_port                  = each.value.port
  protocol                 = each.value.protocol
  security_group_id        = aws_security_group._.id
  source_security_group_id = each.value.security_groups[0]
}

# --- INGRESS Rules (Self-Referencing - USES "self = true") ---
resource "aws_security_group_rule" "self_ingresses" {
  # This block assumes the input is a map with static keys
  for_each = {
    for k, rule in var.security_group_ingresses : tostring(k) => rule
    if contains(rule.security_groups, "self")
  }
  type              = "ingress"
  from_port         = each.value.port
  to_port           = each.value.port
  protocol          = each.value.protocol
  security_group_id = aws_security_group._.id
  self              = true
}
