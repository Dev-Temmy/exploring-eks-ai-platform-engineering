# ADR-006: Pod Security Model
## Status: Accepted

## Context

eks-platform-demo hosts five tenant teams' workloads alongside platform-managed addons (Karpenter, LBC, Kyverno, ESO, Kubecost, CloudWatch Agent) in a soft multi-tenant model. The security posture must satisfy PCI-DSS requirements for workload isolation while not blocking the operational needs of platform components that require elevated host access (DaemonSets, controllers with host network access). The security model must be enforceable at admission time, not only at runtime.

## Decision

Pod Security Admission (PSA) is the baseline pod security mechanism, configured per namespace. Tenant namespaces (`team-*`) use the `restricted` PSA level. Platform addon namespaces (karpenter, aws-load-balancer-controller, kyverno, external-secrets, kubecost, monitoring) use the `baseline` PSA level. Kyverno policies layer additional controls on top of PSA for PCI-DSS-specific requirements (image provenance, digest pinning, ESO-only secrets) that PSA does not cover.

## Alternatives Considered

| Approach | Pros | Cons |
|----------|------|------|
| PSA (built-in) + Kyverno layer | PSA is zero-cost, built-in Kubernetes; no additional controller overhead for admission; Kyverno handles complex policies PSA cannot express (image registry, digest pinning, secret source) | PSA alone cannot enforce PCI-DSS-specific policies beyond basic pod privileges |
| OPA Gatekeeper | Mature; widely used; rego policies are powerful | Gatekeeper does not have generate rules (cannot auto-create RBAC/NetworkPolicy on namespace creation); Kyverno was already chosen as policy engine (ADR-007), running both would duplicate controller overhead |
| No PSA, Kyverno only | Single policy engine | Kyverno webhook failures (even brief) would leave pods without security enforcement; PSA provides a reliable fallback at the API server level |

## Rationale

The layered approach of PSA (built-in, always-on) + Kyverno (rich policy expressions) provides defense-in-depth at the pod admission layer. PSA at the `restricted` level for tenant namespaces blocks the most dangerous pod configurations (privileged, host network, host PID, writable root filesystem) without requiring any external webhook — it is enforced directly in the Kubernetes API server. Kyverno then adds the domain-specific PCI-DSS controls that PSA cannot express: image registry restrictions, digest pinning, and ESO-only secret sourcing.

GPU namespaces are a special case: the `restricted` PSA level requires non-root execution and read-only root filesystem, which the GPU device plugin requires exemptions for. These exemptions are granted via runtime class specifications rather than lowering the entire namespace to `baseline` — only pods that explicitly declare the `nvidia` or `neuron` RuntimeClass receive the device plugin exemptions.

## Consequences

**Positive:**
- PSA enforcement at API server level provides always-on baseline protection even if Kyverno webhook is temporarily unavailable
- Tenant namespace `restricted` level blocks the most common container escape techniques
- Layered model satisfies PCI-DSS depth-of-defense requirement
- GPU exemptions are scoped to RuntimeClass, not namespace-wide

**Negative/Risks:**
- Platform team must carefully classify namespaces — accidentally placing a tenant workload in a `baseline` namespace bypasses `restricted` controls
- GPU pod exemption management adds operational complexity: runtime class selection must be documented in tenant onboarding guides
- PSA `restricted` may block some legacy tenant applications that rely on default capabilities or mutable filesystems; migration effort required for those tenants

## Research Sources
- https://kubernetes.io/docs/concepts/security/pod-security-admission/
- https://aws.github.io/aws-eks-best-practices/security/docs/pods/
- https://kyverno.io/docs/writing-policies/generate/
