# ADR-001: Deployment Model Selection
## Status: Accepted

## Context

The eks-platform-demo platform must support PCI-DSS compliance in audit mode, serve five tenant teams from a single platform team, and operate in an air-gapped environment with VPC endpoints only. The deployment model determines the degree of control the platform team has over the Kubernetes control plane, worker node configuration, and addon lifecycle. Three AWS EKS deployment models were evaluated.

## Decision

Standard EKS with self-managed addons is the selected deployment model. The EKS control plane is AWS-managed (etcd, API server, controller manager, scheduler), while worker nodes and all addons are managed by the platform team through Terraform.

## Alternatives Considered

| Model | Pros | Cons |
|-------|------|------|
| EKS Auto Mode | Minimal operational overhead; AWS manages node lifecycle, networking, scaling | Reduced control over node configuration; less flexibility for GPU NodePool customization; PCI-DSS audit trail for node-level changes is AWS-managed, not customer-visible; air-gapped customization not supported |
| AWS Fargate on EKS | No node management; per-pod isolation for tenants | No GPU support (Fargate does not support GPU instance types); no DaemonSet support (blocks CloudWatch Agent, Kyverno, ESO patterns that rely on DaemonSets); significant cost premium for batch workloads |
| Standard EKS (self-managed addons) | Full control over node AMIs, addon versions, node configuration; GPU support; DaemonSet support; PCI-DSS-compatible audit logging at all layers | Higher operational burden; platform team responsible for addon upgrades |

## Rationale

PCI-DSS audit mode requires demonstrable control over the full software stack and the ability to produce evidence of policy enforcement at every layer. EKS Auto Mode abstracts node lifecycle management to AWS, reducing the platform team's visibility and control over the node configuration audit trail. For PCI-DSS, the platform team must own the node AMI selection (to verify no backdoors in base images), the addon version pinning (for vulnerability management), and the network policy enforcement model (for cardholder data network segmentation). Standard EKS provides this control.

Additionally, the GPU workload requirement (inference + training) eliminates Fargate as an option. The air-gapped requirement eliminates EKS Auto Mode's reliance on AWS-managed pull-through cache configuration that assumes internet accessibility for public ECR.

## Consequences

**Positive:**
- Full control over node AMI selection, enabling custom AMI builds for air-gapped environments
- Complete addon version pinning via Terraform, satisfying PCI-DSS change management requirements
- GPU instance type support across G5, Inf2, and P4d families
- Visible audit trail for all node-level and addon-level changes via Terraform state and CI/CD pipelines

**Negative/Risks:**
- Platform team carries operational burden of addon lifecycle management (upgrades, security patches)
- Custom AMI build pipeline required for air-gapped operation (adds infrastructure complexity)
- EKS version upgrades require blue-green cluster rotation (see ADR-010), adding operational complexity

## Research Sources
- https://docs.aws.amazon.com/eks/latest/userguide/eks-compute.html
- https://aws.github.io/aws-eks-best-practices/networking/vpc-cni/
- https://docs.aws.amazon.com/eks/latest/userguide/eks-add-ons.html
