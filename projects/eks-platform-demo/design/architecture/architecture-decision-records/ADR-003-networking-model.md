# ADR-003: Networking Model — VPC CNI Mode
## Status: Accepted

## Context

The eks-platform-demo VPC uses a /16 CIDR block (/22 private subnets per AZ). The workload runs approximately 100 pods in the current sizing, but event-driven traffic could scale this to several hundred. The air-gapped environment limits which networking plugins can be used — any plugin requiring external connectivity for certificate management, license validation, or telemetry is excluded. IPv4 is the addressing model (IPv6 is not required).

## Decision

AWS VPC CNI in Prefix Delegation mode is the networking model. Each ENI slot is assigned a /28 IPv4 prefix instead of individual secondary IP addresses, multiplying pod density per node by 16x compared to secondary IP mode.

## Alternatives Considered

| Model | Pros | Cons |
|-------|------|------|
| VPC CNI Prefix Delegation | Native AWS ENI-based networking; no overlay overhead; prefix delegation multiplies pod density; supported VPC endpoint model; arm64 compatible | Requires /28 prefix availability in subnet — subnet must not be heavily fragmented; requires WARM_PREFIX_TARGET tuning for fast scale |
| VPC CNI Secondary IP (default) | Simpler configuration; no prefix management | Low pod density: c7g.large has 3 ENIs × 12 IPs = 36 pod IPs minus 2 reserved = 34; insufficient for burst scenarios |
| Cilium | eBPF-based networking with advanced policy; reduces kube-proxy overhead; network observability with Hubble | Requires Cilium operator to contact Cilium cloud (optional but default); no VPC endpoint for Cilium services; arm64 support present but less tested for GPU workloads; replaces kube-proxy (operational complexity); PCI-DSS audit of eBPF-based policy engine is less mature than Kubernetes NetworkPolicy |

## Rationale

Prefix Delegation is selected because it maximizes pod density within the existing /22 subnet CIDR blocks without requiring additional subnet CIDR allocation. A c7g.xlarge with 4 ENIs in Prefix Delegation mode can address 4 × 16 = 64 pod IPs per node, versus 4 × 14 = 56 individual IPs in secondary IP mode. For GPU nodes (g5.xlarge with 3 ENIs), Prefix Delegation provides 3 × 16 = 48 pod addresses per node.

Cilium is attractive for its eBPF performance and Hubble observability, but the air-gapped requirement makes it risky: Cilium's operator may attempt to contact isovalent.com for license or telemetry, which would fail silently in an air-gapped environment. The Kubernetes NetworkPolicy model (enforced via Kyverno-generated policies) provides adequate tenant isolation for this platform's soft multi-tenancy model without requiring Cilium.

## Consequences

**Positive:**
- 16x increase in addressable pod IPs per ENI slot (from 1 IP to 16 IPs per /28 prefix)
- Native AWS VPC networking — no overlay, no encapsulation overhead
- Fully supported by EKS managed VPC CNI addon with air-gapped VPC endpoint for ECR image pulls
- Compatible with VPC Flow Logs for network audit trail (PCI-DSS Req 10.2)

**Negative/Risks:**
- /28 prefix assignment requires contiguous IP blocks in subnets; fragmented subnets may have fewer available prefixes than expected
- WARM_PREFIX_TARGET and WARM_IP_TARGET tuning required to balance warm capacity vs. IP waste
- Prefix Delegation mode requires VPC CNI v1.12.0 or later (all EKS 1.36-compatible versions qualify)

## Research Sources
- https://docs.aws.amazon.com/eks/latest/userguide/cni-prefix-delegation.html
- https://aws.github.io/aws-eks-best-practices/networking/prefix-mode/ip-optimization-strategies/
- https://docs.cilium.io/en/stable/installation/k8s-install-eks/
