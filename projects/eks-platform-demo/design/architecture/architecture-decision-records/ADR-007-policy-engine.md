# ADR-007: Kubernetes Policy Engine
## Status: Accepted

## Context

eks-platform-demo requires a policy engine that can: enforce PCI-DSS security controls at admission time, automatically provision tenant resources on namespace creation (RBAC, NetworkPolicy, ResourceQuota, LimitRange), generate PolicyReport resources for PCI-DSS audit evidence, and operate in an air-gapped environment. The policy engine must support both audit (report-only) and enforce (blocking) modes to enable a phased rollout.

## Decision

Kyverno v1.18.1 is the policy engine. It handles both admission control (validate/mutate) and resource generation (generate rules for automated tenant onboarding).

## Alternatives Considered

| Engine | Pros | Cons |
|--------|------|------|
| Kyverno v1.18.1 | YAML-native policy language (no rego); generate rules for automated resource provisioning; PolicyReport CRD for audit evidence; audit/enforce mode per policy; arm64 image available; active development | Higher memory footprint than Gatekeeper at scale (v1.18+ improved); HA deployment requires 3 replicas |
| OPA Gatekeeper | Mature; rego is powerful for complex logic; good community | No generate rules — cannot auto-create RBAC/NetworkPolicy on namespace creation; rego learning curve for platform team; would require separate solution for tenant onboarding automation |
| Kubewarden | Wasm-based policies; multi-language support | Relatively newer; smaller community; arm64 support less tested; PolicyReport integration less mature; adds WebAssembly runtime overhead |

## Rationale

The tenant onboarding automation requirement is the decisive factor. When a new `team-*` namespace is created, the platform team needs RBAC roles and bindings, a default-deny NetworkPolicy, a ResourceQuota, and a LimitRange to appear automatically in that namespace — without requiring manual intervention or a separate automation script. Kyverno's generate rules accomplish this: a single ClusterPolicy with generate rules creates all four resource types in response to a Namespace creation event.

OPA Gatekeeper's lack of generate rules would require a separate operator (e.g., a custom controller or GitOps pipeline trigger) to provision tenant resources on namespace creation. This adds architectural complexity and a coordination dependency between the policy engine and the resource provisioner.

Kyverno v1.18.1 is selected over earlier versions because v1.18 includes significant memory optimization improvements and the PolicyReport v1alpha2 API stabilization.

## Consequences

**Positive:**
- Generate rules eliminate manual tenant onboarding steps — namespace creation triggers automatic RBAC, NetworkPolicy, ResourceQuota, LimitRange provisioning
- YAML-native policies are accessible to platform team members without rego expertise
- PolicyReport CRD provides structured, queryable PCI-DSS audit evidence
- Audit/enforce mode per policy enables phased rollout without blocking existing workloads

**Negative/Risks:**
- Kyverno HA deployment (3 replicas) required in the platform NodePool to survive node interruptions without policy enforcement gaps
- Webhook failure mode must be configured: `failurePolicy: Ignore` for non-blocking policies, `failurePolicy: Fail` for critical security controls — incorrect configuration could block pod creation
- Kyverno image must be mirrored to private ECR for air-gapped operation

## Research Sources
- https://kyverno.io/docs/introduction/
- https://aws.github.io/aws-eks-best-practices/security/docs/network/
- https://kyverno.io/docs/writing-policies/generate/
