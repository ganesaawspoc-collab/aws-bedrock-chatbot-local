variable "account_id" {
  description = "AWS Account ID"
  type        = string
}

variable "region" {
  description = "AWS Region"
  type        = string
  default     = "ap-southeast-2"
}

variable "project_name" {
  description = "A unique identifier for the project."
  type        = string
  default     = "webui-bedrock"
}

variable "profile" {
  description = "AWS Profile"
  type        = string
}
