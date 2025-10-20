locals {
  # Simply pass through the variables without filtering
  # The caller is responsible for separating self vs non-self rules
  cidr_ingresses_map     = var.cidr_ingresses
  sg_ingresses_map       = var.sg_ingresses
  self_ingresses_map     = var.self_ingresses
  sg_egresses_map        = var.sg_egresses
}
