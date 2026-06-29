locals {
  project_name = "eks-platform-demo"
  cluster_name = "eks-platform-demo-primary"
  region       = "us-east-1"
  account_id   = data.aws_caller_identity.current.account_id

  ecr_prefix = "${local.account_id}.dkr.ecr.${local.region}.amazonaws.com"

  vpc_id = "vpc-0c467ed400a15ef9a"
  private_subnet_ids = [
    "subnet-0948aa683f9a033ff",
    "subnet-03941de3b7d4b0adb",
    "subnet-0ce21e7573f92df50",
  ]

  tags = {
    Project     = local.project_name
    Cluster     = local.cluster_name
    Environment = "development"
    ManagedBy   = "terraform"
  }

  # Velero S3 bucket name — created by this config
  velero_bucket_name = "${local.cluster_name}-velero-backup"
}
