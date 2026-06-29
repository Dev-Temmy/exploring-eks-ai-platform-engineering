# ADR-012: Multi-Tenancy Model
## Status: Accepted

## Context

Five tenant teams deploy applications to the eks-platform-demo platform. The platform team owns cluster-level resources. Tenant teams need self-service deployment capability within guardrails. The platform must balance isolation (prevent cross-tenant interference) with efficiency (shared infrastructure reduces per-team cost). PCI-DSS requires network segmentation between workloads, though the data classification is Internal (not requiring cryptographic-strength isolation between all tenant pairs).

## Decision

Soft multi-tenancy using namespaces, RBAC, and NetworkPolicy is the isolation model. Each tenant team gets a dedicated namespace (`team-<name>`) with RBAC roles scoped to that namespace, a default-deny NetworkPolicy, a ResourceQuota, and a LimitRange — all automatically provisioned by Kyverno generate rules on namespace creation.

## Alternatives Considered

| Model | Pros | Cons |
|-------|------|------|
| Soft multi-tenancy (namespaces + RBAC + NetworkPolicy) | Cost-efficient (shared cluster); automated tenant onboarding via Kyverno generate; sufficient isolation for Internal data classification; Kubernetes-native model; supports 5 tenants at current scale | Not cryptographic-strength isolation; a kernel vulnerability could theoretically allow namespace escape; noisy-neighbor risk for CPU/memory (mitigated by ResourceQuota) |
| Hard multi-tenancy (separate cluster per tenant) | Maximum isolation; separate blast radius per tenant; separate upgrade schedule per team | 5x cluster infrastructure cost; 5x platform team operational burden; cannot share Karpenter bin-packing efficiency across teams; contradicts single-account model |
| vCluster (virtual clusters) | Lightweight virtual clusters with stronger isolation than namespaces; shared worker nodes | Additional control plane overhead per tenant (vCluster API server pods); networking complexity for shared ingress; vCluster addon management separate from platform addons; less mature for GPU workloads |

## Rationale

Soft multi-tenancy is appropriate for this platform's Internal data classification and five-team scale. The PCI-DSS requirement for network segmentation is satisfied by NetworkPolicy enforcement via Kyverno generate rules — every tenant namespace gets a default-deny ingress/egress policy with only necessary exceptions (DNS, ALB health checks, VPC endpoint egress). This provides network segmentation without requiring separate clusters.

The cost argument is significant: five separate clusters would require five separate Karpenter deployments, five separate platform addon stacks (LBC, Kyverno, ESO, Kubecost, Container Insights), and five separate sets of GPU NodePools — dramatically reducing the utilization efficiency that makes GPU On-Demand capacity economically viable.

Kyverno's generate rules are the operational enabler for soft multi-tenancy at scale: the tenant onboarding workflow reduces to creating a namespace with the appropriate labels, after which Kyverno automatically provisions all isolation resources. This eliminates the operational burden of manual per-tenant RBAC configuration.

## Consequences

**Positive:**
- 5x cost reduction versus per-team cluster model (shared Karpenter, shared platform addons, shared GPU NodePools)
- Automated tenant onboarding via Kyverno generate — namespace creation triggers full isolation resource set
- Kubernetes-native model with well-understood tooling
- Kubecost namespace-level cost attribution provides per-team cost visibility without separate clusters

**Negative/Risks:**
- Noisy-neighbor risk for CPU/memory mitigated by ResourceQuota but not eliminated for bursty workloads; requires ResourceQuota tuning per tenant
- Namespace escape via kernel vulnerability is a theoretical risk; mitigated by regular node patching (blue-green upgrade cadence) and runtime security monitoring
- If a tenant team's workload grows to require dedicated GPU nodes, NodePool node selector labels must be updated — initial shared GPU pool may need partition as usage grows

## Research Sources
- https://aws.github.io/aws-eks-best-practices/security/docs/multitenancy/
- https://kubernetes.io/docs/concepts/security/multi-tenancy/
- https://kyverno.io/docs/writing-policies/generate/
