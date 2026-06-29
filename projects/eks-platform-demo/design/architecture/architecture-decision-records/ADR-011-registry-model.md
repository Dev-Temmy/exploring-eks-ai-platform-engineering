# ADR-011: Container Registry Model
## Status: Accepted

## Context

eks-platform-demo runs in an air-gapped environment with no internet egress from worker nodes. All container images must be accessible from within the VPC. The platform serves five tenant teams with potentially hundreds of images, plus platform addons (Karpenter, LBC, Kyverno, ESO, Kubecost, CloudWatch Agent) that are sourced from public registries upstream. A registry model is needed that centralizes image storage, supports ECR VPC endpoints, and enforces image provenance controls for PCI-DSS.

## Decision

Centralized private ECR in the primary region serves as the single registry for all container images. Images are mirrored to the ECR registry in each warm standby region for DR availability. A Kyverno policy enforces that all pod images must originate from this private ECR. ECR Enhanced Scanning (Amazon Inspector) is enabled for all repositories.

## Alternatives Considered

| Model | Pros | Cons |
|-------|------|------|
| Centralized private ECR | Native AWS integration; VPC endpoint support; ECR pull-through cache for upstream mirroring; IAM-based access control; cross-region replication; Enhanced Scanning via Inspector | Single point of failure if primary ECR is unavailable (mitigated by cross-region replication and warm standby ECR in each region); pull-through cache requires initial internet connectivity for upstream sync (mitigated by pre-mirroring workflow) |
| Per-account ECR (separate registry per env) | Environment isolation; separate IAM policies per environment | Single account model makes per-account meaningless here; doubles registry infrastructure and image sync complexity; cross-cluster (DR) image access requires cross-account IAM |
| JFrog Artifactory | Universal artifact management (containers, Helm, Maven, npm); advanced proxying | External infrastructure to manage (on EC2 or ECS); high licensing cost; additional operational burden; not AWS-native (complex VPC endpoint model) |

## Rationale

ECR's native VPC endpoint (com.amazonaws.region.ecr.api and com.amazonaws.region.ecr.dkr) makes it the only registry option compatible with the air-gapped requirement without adding external infrastructure. The pull-through cache feature can be configured to pre-mirror public images (Docker Hub, quay.io, ghcr.io) to private ECR repositories during a controlled image promotion workflow, after which those images are available from private ECR with no public internet access required.

Cross-region replication from the primary ECR to the warm standby region ECRs ensures DR clusters can pull images without depending on the primary region being available — critical for the 99.99% SLA target.

The Kyverno image registry policy (ADR-007) enforces that all pods must pull from this private ECR, closing the loop between registry selection and policy enforcement.

## Consequences

**Positive:**
- VPC endpoint support satisfies air-gapped requirement for all image pulls
- ECR Enhanced Scanning provides automated vulnerability assessment on image push
- Cross-region replication supports DR warm standby image availability
- IAM-based ECR access control integrates with Pod Identity for pull permissions
- Kyverno policy enforces single source of truth for all images

**Negative/Risks:**
- All upstream images (platform addon images, base images) must be pre-mirrored before cluster provisioning — day-one bootstrap requires an image promotion pipeline
- Pull-through cache initial population requires a one-time internet-accessible build host (or pre-mirrored in a separate connected environment)
- Cross-region ECR replication adds cost (per-GB replication transfer); estimate based on image churn rate

## Research Sources
- https://docs.aws.amazon.com/AmazonECR/latest/userguide/vpc-endpoints.html
- https://docs.aws.amazon.com/AmazonECR/latest/userguide/replication.html
- https://aws.github.io/aws-eks-best-practices/security/docs/image/
