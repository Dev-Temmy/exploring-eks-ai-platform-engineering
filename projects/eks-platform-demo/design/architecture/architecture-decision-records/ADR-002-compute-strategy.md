# ADR-002: Compute Provisioning Strategy
## Status: Accepted

## Context

The eks-platform-demo workload mix is heterogeneous: web APIs with event-driven traffic spikes, batch data processing jobs, ML inference endpoints, and ML training runs. Additionally, all compute must use Graviton (ARM64) architecture, and the platform must operate in an air-gapped environment. The compute provisioning strategy must handle five distinct NodePool categories with different scaling, capacity, and interruption tolerance requirements.

## Decision

Karpenter v1.13.0 is the compute provisioner, managing five EC2NodeClass and NodePool configurations: default (web/API Spot), batch (data processing Spot), gpu-inference (On-Demand), gpu-training (On-Demand + Spot), and platform (On-Demand).

## Alternatives Considered

| Strategy | Pros | Cons |
|----------|------|------|
| Karpenter v1.13.0 | Sub-60-second node provisioning; bin-packing consolidation reduces idle capacity; single Karpenter deployment manages all NodePool categories; native NodePool API for diverse instance type families; v1.13.0 is GA stable API | Requires two-phase Terraform apply (Karpenter webhook must be deployed before NodePool CRDs are applied); air-gapped requires private AMI and private Helm chart |
| Managed Node Groups (MNG) | AWS-managed node upgrade with surge replacement; simpler operational model | Static scaling with min/max/desired; does not bin-pack; requires one MNG per instance type family; GPU and Graviton MNGs require separate groups; slower scale-out (minutes vs. seconds for Karpenter) |
| CAST.AI | Advanced cost optimization with cross-cloud support; ML-based bin-packing | External SaaS dependency — incompatible with air-gapped environment (requires CAST.AI cloud connectivity); additional cost; not AWS-native (complicates PCI-DSS vendor assessment) |

## Rationale

The event-driven traffic profile requires fast scale-out. Karpenter's ability to provision a new node in under 60 seconds (vs. 3-5 minutes for Cluster Autoscaler + MNG) is critical for web API burst handling. The heterogeneous instance requirement (Graviton web, Graviton batch, GPU inference, GPU training) maps naturally to Karpenter's NodePool model, where each NodePool defines acceptable instance families, capacity types, and workload targeting via node selectors.

CAST.AI is eliminated because the air-gapped environment prohibits the outbound connectivity CAST.AI requires to its management plane.

Karpenter v1.13.0 is the v1 GA API (NodePool + EC2NodeClass), providing a stable upgrade path and avoiding the deprecated AWSNodeTemplate and Provisioner APIs from pre-v1 versions. The v1 API is directly supported by the terraform-aws-modules/terraform-aws-eks module.

## Consequences

**Positive:**
- Sub-60-second node provisioning for event-driven traffic bursts
- Bin-packing consolidation reduces idle node cost during off-peak hours
- Single Karpenter deployment manages all five NodePool categories
- Native GPU support through NodePool EC2NodeClass device plugin configuration
- Graviton instance type support across all NodePool categories

**Negative/Risks:**
- Two-phase Terraform apply required: Phase 1 deploys cluster and Phase 2 CRDs, Phase 2 applies NodePool resources (ordering constraint)
- Air-gapped environment requires Karpenter controller image and Helm chart mirrored to private ECR and private OCI/Helm repository
- GPU AZ pinning must be explicitly configured in EC2NodeClass to avoid Karpenter scheduling GPU pods to AZs where P4d capacity is unavailable

## Research Sources
- https://karpenter.sh/docs/concepts/nodepools/
- https://aws.github.io/aws-eks-best-practices/karpenter/
- https://docs.aws.amazon.com/eks/latest/userguide/managed-node-groups.html
