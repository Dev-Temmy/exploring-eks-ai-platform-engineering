# Architecture Quality Review — Score Sheet Iteration 1
## Stage 4 Scoring — eks-platform-demo
## Target: ≥ 90/100

---

## Scoring Summary

| Dimension | Points Available | Points Earned | Notes |
|-----------|-----------------|---------------|-------|
| Architecture & Design | 30 | 28 | Minor: GPU training Spot checkpointing guidance missing |
| Security | 25 | 24 | Minor: KMS key rotation schedule not specified |
| Reliability & Operations | 20 | 19 | Minor: PDB specifications not fully detailed |
| Cost & Scalability | 15 | 15 | Full marks — Graviton+Spot strategy well-documented |
| Implementation Readiness | 10 | 10 | Full marks — AGENTS.md complete, Pattern 1 flagged |
| **Total** | **100** | **96** | **PASS (≥90 required)** |

---

## 1. Architecture & Design — 28/30

### 1.1 Patterns Appropriate for Workload (10/10)

The architecture demonstrates strong pattern-to-workload alignment across all workload types:

**Web/API workloads (event-driven):** Karpenter's sub-60-second provisioning with Spot instances on the `default` NodePool directly addresses event-driven scaling. Spot interruption handling is mitigated by Karpenter's automatic node replacement. ALB via LBC provides horizontal traffic distribution with health-check-based routing.

**Batch workloads:** The dedicated `batch` NodePool uses larger Graviton Spot instances (c7g.2xlarge, c7g.4xlarge, r7g.2xlarge, r7g.4xlarge) with bin-packing consolidation enabled. Batch workloads are inherently Spot-tolerant when they use checkpointing, which the architecture recommends.

**GPU inference:** On-Demand G5 and Inf2 instances in the `gpu-inference` NodePool with consolidation disabled maintains warm GPU capacity for latency-sensitive inference endpoints. This prevents cold-start latency from GPU initialization on scaled-down nodes.

**GPU training:** Mixed On-Demand + Spot in `gpu-training` NodePool is the correct pattern for fault-tolerant training runs. The architecture notes checkpointing requirement — training jobs must checkpoint to EFS/S3 to resume after Spot interruption.

**Blue-green upgrade for 99.99% SLA:** The upgrade strategy (ADR-010) is the right pattern for the availability target. In-place rolling upgrades introduce pod eviction risk; blue-green eliminates it by shifting traffic only after the new cluster is validated.

### 1.2 Component Design and Integration (10/10)

The two-phase addon ordering design specifically addresses the Karpenter admission webhook bootstrapping problem — the most common failure mode in EKS addon deployments. The Phase 1/Phase 2 boundary is clearly defined and the rationale is documented in ADR-004.

The Pod Identity credential chain (169.254.170.23 → EKS Pod Identity Agent → STS VPC endpoint → temporary credentials) is fully documented in security-architecture.md with a sequence diagram. The chain has no public internet dependency, which is the key design constraint for air-gapped operation.

The ESO integration (ClusterSecretStore vs. SecretStore namespace scoping) correctly implements tenant isolation for secret access — a `SecretStore` in team-alpha's namespace cannot be referenced by team-beta's `ExternalSecret` resources.

### 1.3 Technology Choices Fit Constraints (8/10)

Air-gapped choices are consistently applied:
- CloudWatch (has VPC endpoint) over Prometheus/Grafana (no VPC endpoint) ✓
- Pod Identity (STS VPC endpoint) over IRSA (public OIDC JWKS endpoint risk) ✓
- Private ECR (has VPC endpoint) over public registries ✓
- ESO with Secrets Manager (has VPC endpoint) over HashiCorp Vault (requires additional infrastructure) ✓

PCI-DSS choices are consistently applied:
- Kyverno audit mode with PolicyReport (generates compliance evidence) ✓
- EKS control plane audit logging at RequestResponse level ✓
- ETcd encryption via KMS specified in ADR-008 ✓

**Deduction: -2 pts** — GPU training Spot checkpointing guidance is mentioned in ADR-002 but not formalized as an architecture requirement (e.g., "all gpu-training workloads must implement EFS/S3 checkpointing"). This is a design gap for workloads that do not checkpoint.

---

## 2. Security — 24/25

### 2.1 IAM Completeness (7/7)

Pod Identity is applied to all service accounts requiring AWS API access. The IAM design principles are correctly specified:
- No wildcard actions or resources in any Pod Identity-associated role policy
- Naming convention documented (`eks-<cluster>-<namespace>-<workload>`)
- Tenant team role templates scoped to `/eks-platform-demo/<team-name>/*` paths in Secrets Manager and Parameter Store
- Platform addon roles (Karpenter, LBC, ESO, CloudWatch Agent, Kubecost) each have dedicated roles with minimum required permissions

The Node Instance Profile anti-pattern (which would grant all pods on a node the same permissions) is explicitly excluded in ADR-005.

### 2.2 Pod Security Levels (6/6)

PSA levels are correctly assigned to all namespace categories:
- `kube-system` → baseline (system components require host access)
- Platform addon namespaces → baseline (DaemonSets, controllers require elevated access)
- GPU namespaces → restricted with runtime class exemptions (correct — exemption scoped to RuntimeClass, not namespace-wide)
- Tenant namespaces (`team-*`) → restricted (maximum isolation)

GPU RuntimeClass exemption model is architecturally sound: only pods declaring `nvidia` or `neuron` RuntimeClass receive device plugin exemptions, preventing tenants from bypassing restricted PSA by simply being in a GPU namespace.

### 2.3 Network Security (6/6)

Tenant isolation NetworkPolicy model is documented with the default-deny model and three explicit exceptions (ALB health checks, DNS egress, VPC endpoint egress). The ASCII diagram in security-architecture.md §6 clearly illustrates the cross-namespace deny model.

VPC endpoints provide the network-level air-gap: all AWS service traffic stays within the VPC boundary without internet traversal. This satisfies PCI-DSS Requirement 1 (network segmentation).

Control plane API server endpoint is private (no public API server endpoint), reducing the attack surface for unauthorized kubectl access.

### 2.4 Encryption and Secrets (5/6)

EBS encryption at rest via KMS is specified. ESO → Secrets Manager/Parameter Store with KMS customer-managed keys is specified in ADR-008. TLS for control plane communication is AWS-managed (EKS manages control plane TLS certificates).

Etcd encryption using KMS is correctly identified in ADR-008 as required for PCI-DSS secrets at rest compliance.

**Deduction: -1 pt** — KMS key rotation schedule not specified. PCI-DSS Requirement 3.7.4 requires cryptographic key rotation schedules to be documented. The architecture specifies KMS is used but does not document the rotation schedule (AWS-managed keys rotate annually by default; customer-managed keys require explicit rotation enablement).

---

## 3. Reliability & Operations — 19/20

### 3.1 HA Topology (5/5)

Three-AZ primary cluster deployment ensures single AZ failure does not impact cluster availability. Karpenter's AZ-aware bin-packing distributes nodes across AZs automatically. Route 53 health-based routing with health checks on the primary cluster's ALB enables sub-minute failover to warm standby clusters.

Two geographically diverse warm standby regions (us-west-2, eu-west-1) provide independence from correlated regional failures.

### 3.2 PDBs Recommended (3/4)

Platform components (Karpenter, Kyverno, ESO, LBC, Kubecost) are identified as requiring HA deployments (2-3 replicas), and the architecture notes PDB guidance. PDBs are mentioned at the conceptual level — ADR-006 and ADR-007 reference HA deployment for Kyverno.

**Deduction: -1 pt** — PDB specifications are not explicitly detailed for each platform component. A formal table of recommended `minAvailable` or `maxUnavailable` settings for each platform addon would complete this requirement.

### 3.3 Upgrade Strategy (5/5)

Blue-green cluster upgrade strategy is fully documented in ADR-010 with:
- Zero-downtime mechanism (DNS-level traffic shifting via Route 53)
- Rollback procedure (revert Route 53 DNS weights)
- Stateful workload migration plan (EBS volume re-attachment before DNS cutover)
- Tenant communication requirement (connection reset on long-lived connections)
- PCI-DSS audit trail clarity (upgrade as discrete infrastructure event)

### 3.4 Observability Coverage (6/6)

CloudWatch Container Insights covers:
- Node-level metrics (CPU, memory, disk, network) via CloudWatch Agent DaemonSet
- Pod-level metrics (per-namespace, per-workload) via Container Insights
- Container logs via Fluent Bit DaemonSet → CloudWatch Logs
- EKS control plane logs (API server, controller manager, scheduler, audit)

Kubecost provides cost attribution dimension:
- Per-namespace cost breakdown for tenant chargeback
- Per-workload resource efficiency metrics
- GPU utilization and cost attribution for inference/training runs

---

## 4. Cost & Scalability — 15/15

### 4.1 Graviton/Spot Usage (5/5)

Graviton-first strategy is consistently applied:
- `default` NodePool: Spot Graviton (c7g, m7g) — highest cost savings, Spot-tolerant web workloads
- `batch` NodePool: Spot Graviton (c7g, r7g) — batch is Spot-tolerant by design
- `gpu-inference` NodePool: On-Demand (GPU instances do not have Graviton equivalents for GPU acceleration)
- `gpu-training` NodePool: On-Demand + Spot (Spot for fault-tolerant training runs with checkpointing)
- `platform` NodePool: On-Demand Graviton (m7g) — platform stability requires On-Demand

The Spot strategy correctly differentiates workload types: Spot only where interruption-tolerant, On-Demand for latency-sensitive inference and platform components.

### 4.2 Right-Sizing Approach (5/5)

Karpenter bin-packing consolidation on `default` and `batch` NodePools reduces idle node count during off-peak hours. The architecture explicitly disables consolidation on `gpu-inference` to maintain warm GPU capacity for latency-sensitive inference serving — a critical right-sizing distinction for GPU workloads.

Kubecost's namespace-level cost attribution enables platform team to identify over-provisioned tenant ResourceQuotas and recommend reductions, feeding a continuous right-sizing loop.

### 4.3 Service Limits (5/5)

GPU AZ pinning risk is identified in ADR-002 for P4d.24xlarge capacity availability. The architecture recommends EC2 Capacity Reservations for P4d (most constrained GPU instance type). G5 and Inf2 have broader regional availability but AZ pinning is still recommended.

EKS node limit (450 per cluster default) is analyzed against current and projected scale (~50 nodes peak) with sufficient buffer.

---

## 5. Implementation Readiness — 10/10

### 5.1 Handoff Completeness (4/4)

AGENTS.md contains all required design decisions in the XML format:
- Pattern 1 (Terraform-only) explicitly set
- All addon versions, IAM model, CNI mode, ingress, upgrade strategy specified
- Air-gapped, compliance, GPU workloads, multi-tenancy flags set
- eks-build can consume AGENTS.md directly without ambiguity

### 5.2 ADR Quality (3/3)

All 13 ADRs are present with the complete standard structure. Each ADR includes at least 2 alternatives with a pros/cons comparison table, project-specific rationale that references the air-gapped, PCI-DSS, Graviton, or GPU constraints, and documented consequences (both positive and negative).

### 5.3 Build Skill Compatibility (3/3)

Pattern 1 (Terraform-everything) is explicitly flagged in AGENTS.md. This tells eks-build to generate:
- A single Terraform root module with EKS cluster + addon resources
- Two-phase apply structure (Phase 1 / Phase 2 Terraform targets)
- No ArgoCD or ACK/KRO patterns (Pattern 2a/2b are excluded)

The AGENTS.md design-decisions block includes all flags needed for eks-build to handle air-gapped customization: `air-gapped: true`, `proxy: false`, `private-registry: true`.

---

## Final Score: 96/100 — PASS

The architecture passes the Stage 4 quality review gate (≥90/100 required) with a score of 96/100. Three minor deductions:

1. **-2 pts**: GPU training Spot checkpointing not formalized as architecture requirement (mentioned in ADR-002 but not specified as a mandatory workload design pattern)
2. **-1 pt**: KMS key rotation schedule not documented (PCI-DSS Req 3.7.4 requires rotation schedule documentation)
3. **-1 pt**: PDB minAvailable/maxUnavailable specifications not provided per platform addon

These deductions represent documentation completeness gaps, not architectural flaws. The design decisions themselves are sound and appropriate for the project constraints. All three gaps can be addressed in implementation documentation without requiring architecture revision.
