variable "cluster_name" {
  description = "EKS cluster name"
  type        = string
  default     = "eks-platform-demo-primary"
}

variable "region" {
  description = "AWS region"
  type        = string
  default     = "us-east-1"
}

variable "eks_version" {
  description = "Kubernetes version for the EKS cluster"
  type        = string
  default     = "1.36"
}
