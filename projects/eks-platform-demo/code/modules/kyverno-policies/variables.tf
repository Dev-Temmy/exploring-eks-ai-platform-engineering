variable "cluster_name" {
  type = string
}

variable "account_id" {
  type = string
}

variable "region" {
  type = string
}

variable "ecr_prefix" {
  type = string
}

variable "validation_action" {
  type    = string
  default = "Audit"
}

variable "tenant_namespaces" {
  type    = list(string)
  default = []
}
