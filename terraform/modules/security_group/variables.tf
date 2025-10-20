variable "name" {
  description = "Name of the security group"
  type        = string
}

variable "vpc_id" {
  description = "VPC ID"
  type        = string
}

variable "cidr_ingresses" {
  description = "Map of CIDR-based ingress rules"
  type = map(object({
    port        = number
    protocol    = string
    cidr_blocks = list(string)
  }))
  default = {}
}

variable "sg_ingresses" {
  description = "Map of security group-based ingress rules (non-self)"
  type = map(object({
    port               = number
    protocol           = string
    security_group_id  = string
  }))
  default = {}
}

variable "self_ingresses" {
  description = "Map of self-referencing ingress rules"
  type = map(object({
    port     = number
    protocol = string
  }))
  default = {}
}

variable "cidr_egresses" {
  description = "Map of egress rules to allow to CIDR blocks"
  type = map(object({
    port        = number
    protocol    = string
    cidr_blocks = list(string)
  }))
  default = {
    "all-traffic" = {
      cidr_blocks = ["0.0.0.0/0"]
      port        = 0
      protocol    = "-1"
    }
  }
}

variable "sg_egresses" {
  description = "Map of security-group-based egress rules"
  type = map(object({
    port              = number
    protocol          = string
    security_group_id = string
  }))
  default     = {}
}
