# Input Assessment Analysis
## Project: eks-platform-demo

This document records the structured assessment of all inputs gathered for the eks-platform-demo architecture design. It serves as the traceability record linking business and technical requirements to architectural decisions.

---

## 1. Business Context

### Organizational Model

The eks-platform-demo project serves a platform engineering team that owns and operates a shared Kubernetes infrastructure for five distinct tenant teams. This model reflects a common enterprise pattern where centralized platform expertise is leveraged to reduce per-team operational burden while enabling self-service deployment workflows.

The platform team bears responsibility for cluster lifecycle management, security posture, addon management, and tenant onboarding automation. Tenant teams retain autonomy over their application deployments within defined guardrails enforced by policy.

### Environment Scope

The design covers two environments — development (dev) and staging — housed within a single AWS account. This single-account model simplifies billing and IAM management but requires careful namespace and RBAC design to prevent cross-tenant interference. Both environments share architectural patterns, with the distinction being resource sizing and backup retention policy.

### Availability and SLA Requirements

The 99.99% availability target translates to approximately 52 minutes of allowable downtime per year. Achieving this requires:

- Multi-region architecture with warm standby clusters in two additional regions
- Route 53 health-based failover routing
- Blue-green cluster upgrade strategy to eliminate maintenance windows
- Platform component high-availability configurations with pod disruption budgets

### Compliance Requirements

PCI-DSS compliance in audit mode governs this platform. The audit mode designation means the platform must maintain evidence of controls and policy enforcement rather than active blocking of all non-compliant configurations during the initial phase. Key PCI-DSS implications include:

- Immutable audit logs of all control plane API calls
- Encryption of data at rest and in transit
- Strict image provenance controls (private registry, digest pinning)
- Secrets management through approved vaults (not inline environment variables)
- Network segmentation between tenant workloads

### Data Classification

Internal data classification applies. This permits workloads to operate on shared infrastructure with namespace-level isolation, rather than requiring dedicated clusters per tenant. However, PCI-DSS overlay requirements tighten this to effectively require cryptographic-grade controls for any cardholder data path.

---

## 2. Technical Context

### Kubernetes Platform

EKS version 1.36 is selected, which carries standard support until August 2027. This provides a two-year runway before the next mandatory upgrade cycle, aligning with the blue-green upgrade strategy that requires parallel cluster capacity.

### Compute Strategy

Karpenter v1.13.0 is the compute provisioner. The v1.13.0 release is the stable GA API version (post-v1 graduation), providing the NodePool and EC2NodeClass CRDs that replace the earlier NodeGroup approach. Karpenter's bin-packing algorithm and rapid scale-out (typically under 60 seconds) is critical for event-driven traffic patterns and GPU workload bursts.

Five NodePool categories are required:
- **default**: General web and API workloads on Graviton Spot instances
- **batch**: Data processing and batch jobs on larger Graviton Spot instances
- **gpu-inference**: ML inference on G5 and Inf2 On-Demand instances
- **gpu-training**: ML training on P4d and G5 On-Demand plus Spot
- **platform**: Platform addons (Karpenter itself, LBC, Kyverno, ESO, Kubecost) on Graviton On-Demand

### Graviton Architecture

All workloads run on ARM64 (Graviton) instances, providing approximately 20–40% cost reduction versus equivalent x86 instances with comparable or better performance for most workload types. This constraint requires:

- All container images must be built for linux/arm64 or multi-arch (linux/amd64+linux/arm64)
- GPU instances (G5, P4d, Inf2) use NVIDIA/AWS Neuron drivers compiled for their respective architectures
- Platform addon images (Karpenter, LBC, Kyverno, ESO) must have arm64 variants — all selected versions do

### GPU Workloads

Both inference and training GPU workloads are present. This distinction drives different NodePool configurations:

- **Inference** favors lower-latency, always-on capacity: G5 and Inf2 On-Demand with careful AZ pinning to ensure GPU instance availability
- **Training** favors throughput over latency: P4d and G5 with Spot where acceptable, with capacity reservations for guaranteed training slot availability

### Air-Gapped Network Architecture

The environment operates in an air-gapped mode using VPC endpoints exclusively for AWS service communication. No internet egress is permitted. This requires VPC Interface Endpoints for:

- ECR API and ECR DKR (container registry)
- S3 Gateway endpoint (layer/blob storage for ECR)
- STS (token vending for Pod Identity)
- IAM (policy evaluation)
- CloudWatch Logs (log ingestion)
- SSM (parameter store, Systems Manager)
- EKS API (cluster API server communication)

This air-gapped constraint directly influences observability tooling selection (CloudWatch vs. Prometheus/Grafana) and secrets management tooling selection (ESO with AWS backends vs. Vault).

### Registry Model

A centralized private ECR registry serves all three clusters (primary + 2 warm standby regions). Images are scanned with ECR Enhanced Scanning (Amazon Inspector integration) before promotion to any environment. The air-gapped constraint means all base images must be mirrored to this private ECR — public Docker Hub, quay.io, and ghcr.io images are not accessible.

---

## 3. Constraints Analysis

### Constraint: Single AWS Account

**Impact**: All environments (dev, staging) and all tenant teams share a single AWS account.

**Architectural Response**: Namespace-level isolation with Kyverno generate rules for automated tenant onboarding. Cost attribution via Kubecost with namespace-level labels. IAM roles use Pod Identity with separate service accounts per tenant team to maintain least-privilege even within the shared account.

**Risk**: Blast radius for account-level events (quota exhaustion, IAM policy misconfiguration) affects all tenants. Mitigated by service quota monitoring via Container Insights and proactive alerting.

### Constraint: Air-Gapped Network with VPC Endpoints Only

**Impact**: No public internet access for nodes or pods. All external service communication must traverse VPC endpoints.

**Architectural Response**:
- Observability: CloudWatch (has VPC endpoint) selected over self-hosted Prometheus (would require egress for remote write or additional infrastructure)
- Secrets: ESO with Secrets Manager and Parameter Store (both have VPC endpoints) over HashiCorp Vault (requires additional VM infrastructure or HCP connectivity)
- Image distribution: Centralized private ECR with VPC endpoints over any cloud-agnostic registry
- Addon management: All Helm chart dependencies must be pre-mirrored to private ECR or S3

**Risk**: VPC endpoint costs can be significant at scale (per-AZ, per-GB). Mitigated by S3 Gateway endpoint for ECR blob traffic (no per-GB cost) and CloudWatch log filtering at the source.

### Constraint: PCI-DSS Audit Mode Compliance

**Impact**: Must demonstrate policy enforcement controls are in place and producing audit evidence.

**Architectural Response**:
- EKS control plane audit logging enabled (all API categories)
- Kyverno policies in audit mode initially, with evidence reports generated
- CloudTrail integration for API-level audit trail
- ESO enforced via Kyverno policy (no inline secrets permitted)
- Image digest pinning enforced via Kyverno (no mutable tags)

**Risk**: Audit mode means violations are logged but not necessarily blocked. A gap exists between detection and enforcement. The phased enforcement plan (audit → enforce) is documented in ADR-006 and ADR-007.

### Constraint: Graviton arm64 for All Workloads

**Impact**: Every container image must support linux/arm64. Third-party images must be verified for arm64 support before adoption.

**Architectural Response**:
- CI/CD pipeline includes arm64 build stage
- Kyverno policy enforces node selector for arm64 on non-GPU workloads
- GPU NodePools use architecture-appropriate AMIs (Graviton for CPU components, NVIDIA/Neuron AMIs for GPU nodes)

**Risk**: Some third-party tools (legacy monitoring agents, security scanners) may not have arm64 images. Mitigated by maintaining a list of approved images with arm64 availability confirmed, and using QEMU emulation only for non-critical build tools.

---

## 4. Requirement Field Coverage Summary

| Category | Fields | Status |
|----------|--------|--------|
| Deployment model | Standard EKS | Assessed |
| Compute | Karpenter v1.13.0, Graviton, GPU (inference+training) | Assessed |
| Networking | Prefix Delegation, ALB/LBC v3.4.0, air-gapped VPC endpoints | Assessed |
| IAM | Pod Identity, no OIDC JWKS | Assessed |
| Security | PSA restricted/baseline, Kyverno v1.18.1, PCI-DSS | Assessed |
| Secrets | ESO v2.7.0, Secrets Manager + Parameter Store | Assessed |
| Observability | CloudWatch Container Insights, Kubecost | Assessed |
| Upgrade | Blue-green, EKS 1.36 standard support | Assessed |
| Registry | Centralized ECR, private, air-gapped | Assessed |
| Multi-tenancy | Soft (namespaces+RBAC+network policies), Kyverno generate | Assessed |
| DR | Pilot light warm standby, 3-region | Assessed |
| Availability | 99.99%, Route 53 health routing | Assessed |
| Backup | Standard tiers (prod hourly/30d, non-prod daily/7d) | Assessed |
| Workloads | Web, batch, GPU/ML, ~100 pods, event-driven | Assessed |
| Stateful | Databases on K8s + EBS + EFS/FSx | Assessed |

All 35 requirement fields from the intake are accounted for in the architecture. No fields were deferred or unresolved.
