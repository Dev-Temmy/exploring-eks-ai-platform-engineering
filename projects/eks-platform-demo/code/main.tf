# =============================================================================
# EKS Cluster
# =============================================================================

module "eks_cluster" {
  source  = "terraform-aws-modules/eks/aws"
  version = "~> 21.0"

  name               = local.cluster_name
  kubernetes_version = var.eks_version

  vpc_id     = local.vpc_id
  subnet_ids = local.private_subnet_ids

  # Public access enabled for workshop (dev environment — not production)
  endpoint_public_access  = true
  endpoint_private_access = true

  # All 5 log types for PCI-DSS audit trail (365-day retention in CloudWatch)
  enabled_log_types = ["api", "audit", "authenticator", "controllerManager", "scheduler"]

  # KMS encryption for Secrets at rest
  create_kms_key = true
  encryption_config = {
    resources = ["secrets"]
  }

  authentication_mode                      = "API_AND_CONFIG_MAP"
  enable_cluster_creator_admin_permissions = true

  # EKS managed addons — Phase 1: CNI and Pod Identity before any nodes
  addons = {
    vpc-cni = {
      most_recent                 = true
      before_compute              = true
      resolve_conflicts_on_create = "OVERWRITE"
      configuration_values = jsonencode({
        env = {
          ENABLE_PREFIX_DELEGATION = "true"
          WARM_PREFIX_TARGET       = "1"
        }
        enableNetworkPolicy = "true"
      })
    }
    eks-pod-identity-agent = {
      most_recent                 = true
      before_compute              = true
      resolve_conflicts_on_create = "OVERWRITE"
    }
    coredns = {
      most_recent                 = true
      resolve_conflicts_on_create = "OVERWRITE"
    }
    kube-proxy = {
      most_recent                 = true
      resolve_conflicts_on_create = "OVERWRITE"
    }
    aws-ebs-csi-driver = {
      most_recent                 = true
      resolve_conflicts_on_create = "OVERWRITE"
    }
    aws-efs-csi-driver = {
      most_recent                 = true
      resolve_conflicts_on_create = "OVERWRITE"
    }
    amazon-cloudwatch-observability = {
      most_recent                 = true
      resolve_conflicts_on_create = "OVERWRITE"
    }
  }

  # Bootstrap MNG: provides initial nodes so EKS managed addons can schedule
  # while Karpenter is being installed. Karpenter takes over after Helm deploy.
  eks_managed_node_groups = {
    bootstrap = {
      instance_types = ["m7g.large"]
      ami_type       = "AL2023_ARM_64_STANDARD"
      min_size       = 2
      max_size       = 4
      desired_size   = 2

      iam_role_additional_policies = {
        AmazonSSMManagedInstanceCore = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
      }
    }
  }

  tags = local.tags
}

# =============================================================================
# Karpenter — compute provisioner (dedicated submodule for IAM + node role)
# =============================================================================

module "karpenter" {
  source  = "terraform-aws-modules/eks/aws//modules/karpenter"
  version = "~> 21.0"

  cluster_name = module.eks_cluster.cluster_name

  create_pod_identity_association = true
  enable_inline_policy            = true # inline policy allows 10240 chars vs 6144 for managed

  node_iam_role_additional_policies = {
    AmazonSSMManagedInstanceCore = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
  }

  tags = local.tags
}

# Spot SLR already exists in this account — skip creation
# resource "aws_iam_service_linked_role" "spot" { ... }

# Tag private subnets for Karpenter subnet discovery
resource "aws_ec2_tag" "private_subnet_karpenter" {
  for_each    = toset(local.private_subnet_ids)
  resource_id = each.value
  key         = "karpenter.sh/discovery"
  value       = local.cluster_name
}

# Tag cluster primary security group for Karpenter discovery
resource "aws_ec2_tag" "cluster_sg_karpenter" {
  resource_id = module.eks_cluster.cluster_primary_security_group_id
  key         = "karpenter.sh/discovery"
  value       = local.cluster_name
}

# Karpenter Helm chart
resource "helm_release" "karpenter" {
  name             = "karpenter"
  namespace        = "kube-system"
  create_namespace = false
  chart            = "karpenter"
  repository       = "oci://public.ecr.aws/karpenter"
  version          = "1.13.0"
  wait             = true

  values = [
    jsonencode({
      settings = {
        clusterName       = module.eks_cluster.cluster_name
        clusterEndpoint   = module.eks_cluster.cluster_endpoint
        interruptionQueue = module.karpenter.queue_name
      }
      serviceAccount = {
        annotations = {
          "eks.amazonaws.com/role-arn" = module.karpenter.iam_role_arn
        }
      }
      controller = {
        resources = {
          requests = { cpu = "1", memory = "1Gi" }
          limits   = { memory = "1Gi" }
        }
      }
    })
  ]

  depends_on = [module.eks_cluster]
}

# Karpenter NodePool and EC2NodeClass CRDs
resource "kubectl_manifest" "karpenter_node_class_default" {
  yaml_body = <<-YAML
    apiVersion: karpenter.k8s.aws/v1
    kind: EC2NodeClass
    metadata:
      name: default
    spec:
      role: ${module.karpenter.node_iam_role_name}
      amiSelectorTerms:
        - alias: al2023@latest
      subnetSelectorTerms:
        - tags:
            karpenter.sh/discovery: ${local.cluster_name}
      securityGroupSelectorTerms:
        - tags:
            karpenter.sh/discovery: ${local.cluster_name}
      blockDeviceMappings:
        - deviceName: /dev/xvda
          ebs:
            volumeSize: 100Gi
            volumeType: gp3
            encrypted: true
            iops: 3000
            throughput: 125
      tags:
        karpenter.sh/discovery: ${local.cluster_name}
  YAML

  depends_on = [helm_release.karpenter]
}

resource "kubectl_manifest" "karpenter_node_class_gpu" {
  yaml_body = <<-YAML
    apiVersion: karpenter.k8s.aws/v1
    kind: EC2NodeClass
    metadata:
      name: gpu
    spec:
      role: ${module.karpenter.node_iam_role_name}
      amiSelectorTerms:
        - alias: al2023@latest
      subnetSelectorTerms:
        - tags:
            karpenter.sh/discovery: ${local.cluster_name}
      securityGroupSelectorTerms:
        - tags:
            karpenter.sh/discovery: ${local.cluster_name}
      blockDeviceMappings:
        - deviceName: /dev/xvda
          ebs:
            volumeSize: 200Gi
            volumeType: gp3
            encrypted: true
            iops: 3000
            throughput: 125
      tags:
        karpenter.sh/discovery: ${local.cluster_name}
  YAML

  depends_on = [helm_release.karpenter]
}

resource "kubectl_manifest" "karpenter_node_pool_default" {
  yaml_body = <<-YAML
    apiVersion: karpenter.sh/v1
    kind: NodePool
    metadata:
      name: default
    spec:
      template:
        metadata:
          labels:
            workload-type: default
        spec:
          nodeClassRef:
            group: karpenter.k8s.aws
            kind: EC2NodeClass
            name: default
          requirements:
            - key: kubernetes.io/arch
              operator: In
              values: ["arm64"]
            - key: karpenter.sh/capacity-type
              operator: In
              values: ["spot"]
            - key: karpenter.k8s.aws/instance-family
              operator: In
              values: ["c7g", "m7g"]
      disruption:
        consolidationPolicy: WhenEmptyOrUnderutilized
        consolidateAfter: 1m
        budgets:
          - nodes: "10%"
      limits:
        cpu: "500"
        memory: 1000Gi
      weight: 50
  YAML

  depends_on = [kubectl_manifest.karpenter_node_class_default]
}

resource "kubectl_manifest" "karpenter_node_pool_batch" {
  yaml_body = <<-YAML
    apiVersion: karpenter.sh/v1
    kind: NodePool
    metadata:
      name: batch
    spec:
      template:
        metadata:
          labels:
            workload-type: batch
        spec:
          nodeClassRef:
            group: karpenter.k8s.aws
            kind: EC2NodeClass
            name: default
          requirements:
            - key: kubernetes.io/arch
              operator: In
              values: ["arm64"]
            - key: karpenter.sh/capacity-type
              operator: In
              values: ["spot"]
            - key: karpenter.k8s.aws/instance-family
              operator: In
              values: ["c7g", "r7g"]
            - key: karpenter.k8s.aws/instance-size
              operator: In
              values: ["2xlarge", "4xlarge"]
      disruption:
        consolidationPolicy: WhenEmptyOrUnderutilized
        consolidateAfter: 5m
        budgets:
          - nodes: "20%"
      limits:
        cpu: "500"
        memory: 2000Gi
      weight: 30
  YAML

  depends_on = [kubectl_manifest.karpenter_node_class_default]
}

resource "kubectl_manifest" "karpenter_node_pool_gpu_inference" {
  yaml_body = <<-YAML
    apiVersion: karpenter.sh/v1
    kind: NodePool
    metadata:
      name: gpu-inference
    spec:
      template:
        metadata:
          labels:
            workload-type: gpu-inference
        spec:
          nodeClassRef:
            group: karpenter.k8s.aws
            kind: EC2NodeClass
            name: gpu
          taints:
            - key: nvidia.com/gpu
              value: "true"
              effect: NoSchedule
          requirements:
            - key: karpenter.sh/capacity-type
              operator: In
              values: ["on-demand"]
            - key: karpenter.k8s.aws/instance-family
              operator: In
              values: ["g5", "inf2"]
            - key: topology.kubernetes.io/zone
              operator: In
              values: ["us-east-1a", "us-east-1b"]   # AZ pinning for GPU availability
      disruption:
        consolidationPolicy: WhenEmpty
        consolidateAfter: 0s
        budgets:
          - nodes: "0"
      limits:
        cpu: "200"
        memory: 800Gi
      weight: 80
  YAML

  depends_on = [kubectl_manifest.karpenter_node_class_gpu]
}

resource "kubectl_manifest" "karpenter_node_pool_gpu_training" {
  yaml_body = <<-YAML
    apiVersion: karpenter.sh/v1
    kind: NodePool
    metadata:
      name: gpu-training
    spec:
      template:
        metadata:
          labels:
            workload-type: gpu-training
        spec:
          nodeClassRef:
            group: karpenter.k8s.aws
            kind: EC2NodeClass
            name: gpu
          taints:
            - key: nvidia.com/gpu
              value: "true"
              effect: NoSchedule
          requirements:
            - key: karpenter.sh/capacity-type
              operator: In
              values: ["on-demand", "spot"]
            - key: karpenter.k8s.aws/instance-family
              operator: In
              values: ["p4d", "g5"]
      disruption:
        consolidationPolicy: WhenEmpty
        consolidateAfter: 0s
        budgets:
          - nodes: "10%"
      limits:
        cpu: "1000"
        memory: 4000Gi
      weight: 70
  YAML

  depends_on = [kubectl_manifest.karpenter_node_class_gpu]
}

resource "kubectl_manifest" "karpenter_node_pool_platform" {
  yaml_body = <<-YAML
    apiVersion: karpenter.sh/v1
    kind: NodePool
    metadata:
      name: platform
    spec:
      template:
        metadata:
          labels:
            workload-type: platform
        spec:
          nodeClassRef:
            group: karpenter.k8s.aws
            kind: EC2NodeClass
            name: default
          taints:
            - key: workload-type
              value: platform
              effect: NoSchedule
          requirements:
            - key: kubernetes.io/arch
              operator: In
              values: ["arm64"]
            - key: karpenter.sh/capacity-type
              operator: In
              values: ["on-demand"]
            - key: karpenter.k8s.aws/instance-family
              operator: In
              values: ["m7g"]
      disruption:
        consolidationPolicy: WhenEmpty
        consolidateAfter: 0s
        budgets:
          - nodes: "0"
      limits:
        cpu: "100"
        memory: 200Gi
      weight: 100
  YAML

  depends_on = [kubectl_manifest.karpenter_node_class_default]
}

# =============================================================================
# EBS CSI Pod Identity
# =============================================================================

module "ebs_csi_pod_identity" {
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "~> 2.0"

  name            = "${local.cluster_name}-ebs-csi"
  use_name_prefix = false

  attach_aws_ebs_csi_policy = true
  aws_ebs_csi_policy_name   = "${local.cluster_name}-EBS_CSI"

  tags = local.tags
}

resource "aws_eks_pod_identity_association" "ebs_csi" {
  cluster_name    = module.eks_cluster.cluster_name
  namespace       = "kube-system"
  service_account = "ebs-csi-controller-sa"
  role_arn        = module.ebs_csi_pod_identity.iam_role_arn
}

# EFS CSI Pod Identity
module "efs_csi_pod_identity" {
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "~> 2.0"

  name            = "${local.cluster_name}-efs-csi"
  use_name_prefix = false

  attach_aws_efs_csi_policy = true

  tags = local.tags
}

resource "aws_eks_pod_identity_association" "efs_csi" {
  cluster_name    = module.eks_cluster.cluster_name
  namespace       = "kube-system"
  service_account = "efs-csi-controller-sa"
  role_arn        = module.efs_csi_pod_identity.iam_role_arn
}

# =============================================================================
# Phase 1: LBC (webhook: failurePolicy Fail — must be Ready before Phase 2)
# =============================================================================

module "eks_addons_webhooks" {
  source  = "aws-ia/eks-blueprints-addons/aws"
  version = "1.23.0"

  cluster_name      = module.eks_cluster.cluster_name
  cluster_endpoint  = module.eks_cluster.cluster_endpoint
  cluster_version   = module.eks_cluster.cluster_version
  oidc_provider_arn = module.eks_cluster.oidc_provider_arn

  enable_aws_load_balancer_controller = true
  aws_load_balancer_controller = {
    wait          = true
    chart_version = "3.4.0"
    set = [
      { name = "vpcId", value = local.vpc_id },
      { name = "replicaCount", value = "2" },
    ]
  }

  tags = local.tags

  depends_on = [
    module.eks_cluster,
    helm_release.karpenter,
  ]
}

# =============================================================================
# Phase 2: All remaining addons — depends on Phase 1 webhooks being Ready
# =============================================================================

module "eks_addons" {
  source  = "aws-ia/eks-blueprints-addons/aws"
  version = "1.23.0"

  cluster_name      = module.eks_cluster.cluster_name
  cluster_endpoint  = module.eks_cluster.cluster_endpoint
  cluster_version   = module.eks_cluster.cluster_version
  oidc_provider_arn = module.eks_cluster.oidc_provider_arn

  enable_metrics_server = true
  metrics_server = {
    chart_version = "3.13.1"
  }

  enable_external_secrets = true
  external_secrets = {
    chart_version = "2.7.0"
    set = [
      { name = "replicaCount", value = "2" },
    ]
  }

  # Velero deployed separately below (chart v12 uses array schema incompatible with blueprints-addons dot-notation)
  enable_velero = false

  tags = local.tags

  depends_on = [module.eks_addons_webhooks]
}

# =============================================================================
# Kyverno (custom addon — Phase 2)
# =============================================================================

module "kyverno" {
  source  = "aws-ia/eks-blueprints-addon/aws"
  version = "1.1.1"

  name             = "kyverno"
  namespace        = "kyverno"
  create_namespace = true
  chart            = "kyverno"
  chart_version    = "3.8.1"
  repository       = "https://kyverno.github.io/kyverno"

  set = [
    { name = "replicaCount", value = "3" },
    { name = "admissionController.replicas", value = "3" },
  ]

  depends_on = [module.eks_addons_webhooks]
}

# =============================================================================
# Velero (standalone — chart v12 needs array-format backupStorageLocation)
# =============================================================================

resource "helm_release" "velero" {
  name             = "velero"
  namespace        = "velero"
  create_namespace = true
  repository       = "https://vmware-tanzu.github.io/helm-charts"
  chart            = "velero"
  version          = "12.1.0"

  set {
    name  = "credentials.useSecret"
    value = "false"
  }
  set {
    name  = "upgradeCRDs"
    value = "false"
  }
  set {
    name  = "kubectl.image.tag"
    value = "1.32"
  }
  set {
    name  = "serviceAccount.server.name"
    value = "velero-server"
  }
  set {
    name  = "serviceAccount.server.annotations.eks\\.amazonaws\\.com/role-arn"
    value = module.velero_pod_identity.iam_role_arn
  }

  set {
    name  = "configuration.backupStorageLocation[0].name"
    value = "default"
  }
  set {
    name  = "configuration.backupStorageLocation[0].provider"
    value = "aws"
  }
  set {
    name  = "configuration.backupStorageLocation[0].bucket"
    value = local.velero_bucket_name
  }
  set {
    name  = "configuration.backupStorageLocation[0].config.region"
    value = local.region
  }
  set {
    name  = "configuration.volumeSnapshotLocation[0].name"
    value = "default"
  }
  set {
    name  = "configuration.volumeSnapshotLocation[0].provider"
    value = "aws"
  }
  set {
    name  = "configuration.volumeSnapshotLocation[0].config.region"
    value = local.region
  }

  depends_on = [module.eks_addons_webhooks, module.velero_pod_identity]
}

# =============================================================================
# Velero Pod Identity
# =============================================================================

module "velero_pod_identity" {
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "~> 2.0"

  name            = "${local.cluster_name}-velero"
  use_name_prefix = false

  attach_velero_policy       = true
  velero_s3_bucket_arns      = ["${aws_s3_bucket.velero.arn}"]
  velero_s3_bucket_path_arns = ["${aws_s3_bucket.velero.arn}/*"]

  tags = local.tags
}

resource "aws_eks_pod_identity_association" "velero" {
  cluster_name    = module.eks_cluster.cluster_name
  namespace       = "velero"
  service_account = "velero-server"
  role_arn        = module.velero_pod_identity.iam_role_arn
}

# =============================================================================
# Velero S3 backup bucket
# =============================================================================

resource "aws_s3_bucket" "velero" {
  bucket = local.velero_bucket_name
  tags   = local.tags
}

resource "aws_s3_bucket_versioning" "velero" {
  bucket = aws_s3_bucket.velero.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "velero" {
  bucket = aws_s3_bucket.velero.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "aws:kms"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "velero" {
  bucket                  = aws_s3_bucket.velero.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# =============================================================================
# Kyverno policies module — PCI-DSS audit mode
# =============================================================================

module "kyverno_policies" {
  source = "./modules/kyverno-policies"

  cluster_name      = local.cluster_name
  account_id        = local.account_id
  region            = local.region
  ecr_prefix        = local.ecr_prefix
  validation_action = "Audit"
  tenant_namespaces = ["team-alpha", "team-beta", "team-gamma", "team-delta", "team-epsilon"]

  depends_on = [module.kyverno]
}

# =============================================================================
# Tenant namespaces
# =============================================================================

module "eks_tenants" {
  source = "./modules/eks-tenants"

  tenant_names = ["team-alpha", "team-beta", "team-gamma", "team-delta", "team-epsilon"]
  pss_level    = "restricted"

  depends_on = [module.kyverno]
}
