# eks-platform-demo Design Package

This directory contains the complete architecture design for the eks-platform-demo platform. The design covers a production-grade multi-tenant EKS platform serving five tenant teams from a single platform team, running in an air-gapped, PCI-DSS compliant environment with GPU workload support and a 99.99% availability target.

---

## Project Overview

**eks-platform-demo** is a shared Kubernetes platform built on Amazon EKS 1.36 that enables five tenant teams to deploy web, batch, and GPU/ML workloads in a secure, cost-efficient, and highly available environment. The platform is operated by a dedicated platform team responsible for cluster lifecycle, addon management, security policy enforcement, and tenant onboarding automation.

**Three non-negotiable constraints shape every architectural decision:**
1. **Air-gapped operation** — No internet egress from worker nodes; all AWS service communication via VPC endpoints
2. **PCI-DSS compliance** — Audit mode with continuous policy evidence generation
3. **99.99% availability** — Pilot light warm standby across three regions with blue-green upgrades

---

## Five Key Architectural Decisions

1. **Pod Identity over IRSA** — The air-gapped environment makes OIDC JWKS public endpoint dependency a risk. Pod Identity vends credentials entirely via VPC endpoints (EKS API, STS), with no public internet path in the credential chain. (ADR-005)

2. **Karpenter v1.13.0 over Managed Node Groups** — Five heterogeneous NodePool categories (default, batch, gpu-inference, gpu-training, platform) require Karpenter's flexible instance type matching and sub-60-second provisioning for event-driven traffic. MNG's static scaling and single instance type per group cannot serve this mixed workload. (ADR-002)

3. **Kyverno v1.18.1 over OPA Gatekeeper** — Automated tenant onboarding requires generate rules that create RBAC, NetworkPolicy, ResourceQuota, and LimitRange on namespace creation. Gatekeeper has no generate capability. Kyverno's generate rules eliminate manual per-tenant provisioning. (ADR-007)

4. **CloudWatch over Prometheus/Grafana** — The air-gapped environment has a VPC endpoint for CloudWatch Logs and CloudWatch Metrics, making CloudWatch the only fully VPC-endpoint-compatible observability backend. Prometheus remote write requires either self-hosted infrastructure (operational burden) or external endpoint (incompatible with air-gap). (ADR-009)

5. **Blue-green cluster upgrade over in-place rolling** — The 99.99% SLA (52 minutes allowable downtime/year) is incompatible with pod eviction waves from rolling node drains. Blue-green upgrades shift traffic at the DNS level after full cluster validation, with instant rollback capability. (ADR-010)

---

## File Index

```
design/
├── README.md                          ← This file
├── AGENTS.md                          ← eks-build handoff (XML decision block)
├── architecture/
│   ├── system-architecture.md         ← Cluster topology, NodePools, addons, VPC layout
│   ├── security-architecture.md       ← Pod Identity, PSA, Kyverno policies, ESO, NetworkPolicy
│   └── architecture-decision-records/
│       ├── ADR-001-deployment-model.md         ← Standard EKS vs Auto Mode vs Fargate
│       ├── ADR-002-compute-strategy.md         ← Karpenter v1.13.0 vs MNG vs CAST.AI
│       ├── ADR-003-networking-model.md         ← Prefix Delegation vs Secondary IP vs Cilium
│       ├── ADR-004-addon-management.md         ← Terraform two-phase vs Helm vs Blueprints
│       ├── ADR-005-iam-model.md                ← Pod Identity vs IRSA vs Node Instance Profile
│       ├── ADR-006-pod-security.md             ← PSA restricted/baseline vs Gatekeeper vs none
│       ├── ADR-007-policy-engine.md            ← Kyverno v1.18.1 vs Gatekeeper vs Kubewarden
│       ├── ADR-008-secrets-management.md       ← ESO v2.7.0 vs Secrets Store CSI vs SM Agent
│       ├── ADR-009-observability.md            ← CloudWatch vs Prometheus/Grafana vs Datadog
│       ├── ADR-010-upgrade-strategy.md         ← Blue-green vs in-place rolling vs canary
│       ├── ADR-011-registry-model.md           ← Centralized ECR vs per-account vs Artifactory
│       ├── ADR-012-multi-tenancy.md            ← Soft (namespaces+RBAC) vs hard vs vCluster
│       └── ADR-013-dr-strategy.md              ← Pilot light vs active-active vs cold standby
├── diagrams/
│   ├── cluster-topology.mmd           ← 3-region topology Mermaid source
│   ├── cluster-topology.png           ← Rendered PNG
│   ├── vpc-layout.mmd                 ← VPC subnet and endpoint layout source
│   ├── vpc-layout.png                 ← Rendered PNG
│   ├── addon-architecture.mmd         ← Two-phase addon dependency graph source
│   ├── addon-architecture.png         ← Rendered PNG
│   ├── pod-identity-flow.mmd          ← Pod Identity credential chain sequence source
│   ├── pod-identity-flow.png          ← Rendered PNG
│   ├── eso-secret-sync.mmd            ← ESO secret sync flow source
│   └── eso-secret-sync.png            ← Rendered PNG
└── appendices/
    ├── input-assessment-analysis.md   ← Requirements traceability and constraint analysis
    ├── architecture-integration-validation.md  ← Stage 3 scoring: 95/100 PASS
    └── iterations/
        └── score-sheet-iteration-1.md ← Stage 4 scoring: 96/100 PASS
```

---

## Reading Order

For the most effective review of this design package, follow this reading order:

1. **This README** — Overview and key decisions (5 minutes)
2. **input-assessment-analysis.md** — Understand requirements and constraints before reviewing solutions
3. **system-architecture.md** — Cluster topology, compute, networking, addon architecture
4. **security-architecture.md** — IAM, pod security, policy enforcement, secrets management
5. **Selected ADRs** — Deep-dive on decisions relevant to your review focus:
   - For security reviewers: ADR-005, ADR-006, ADR-007, ADR-008
   - For operations reviewers: ADR-002, ADR-004, ADR-010, ADR-013
   - For networking reviewers: ADR-003, ADR-011
6. **architecture-integration-validation.md** — Stage 3 validation results and service limit analysis
7. **score-sheet-iteration-1.md** — Stage 4 quality review results

---

## Validation Scores

| Gate | Score | Threshold | Status |
|------|-------|-----------|--------|
| Stage 3: Architecture Integration Validation | 95/100 | ≥85 | PASS |
| Stage 4: Quality Review | 96/100 | ≥90 | PASS |

Both validation gates pass. The architecture is approved for handoff to eks-build.

---

## eks-build Handoff

The `AGENTS.md` file in this directory contains the complete design decision block in XML format for direct consumption by the `eks-build` skill. Key flags for eks-build:

- **Pattern 1** (Terraform-only, no ArgoCD)
- **air-gapped: true** — Configure Helm OCI registry mirrors to private ECR
- **private-registry: true** — All images from centralized ECR
- **compliance: pci-dss-audit** — Enable etcd encryption, control plane audit logging
- **gpu-workloads: inference-and-training** — Generate gpu-inference and gpu-training NodePool configurations
- **graviton: all-workloads** — All non-GPU instance types use Graviton (ARM64) families

To initiate the build phase, invoke `/apex:eks-build` and reference this design package when prompted for architecture inputs.
