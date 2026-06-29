# ADR-004: Addon Management and Deployment Ordering
## Status: Accepted

## Context

The eks-platform-demo platform requires careful addon deployment ordering to avoid the Kubernetes admission webhook bootstrapping problem. Specifically, Karpenter's webhook must not be registered before Karpenter pods are running, because a registered but unavailable webhook will block all pod creation on the cluster — including Karpenter's own pods. The same ordering constraint applies to Kyverno's admission webhook. The addon management strategy must handle this ordering reliably across initial deployments and upgrades.

## Decision

Terraform with two-phase apply is the addon management strategy. Phase 1 deploys the EKS cluster and core networking/storage addons (VPC CNI, CoreDNS, Kube-Proxy, EBS CSI, EFS CSI). Phase 2 deploys compute-dependent addons (Karpenter, LBC, Kyverno, ESO, Kubecost, Container Insights) after Phase 1 workloads are confirmed healthy.

## Alternatives Considered

| Strategy | Pros | Cons |
|----------|------|------|
| Terraform two-phase apply | Deterministic ordering; state management in Terraform for all addons; explicit depends_on chains prevent ordering issues; air-gapped compatible (no Helm registry connectivity required if OCI mirrors configured) | Two separate terraform apply runs required; CI/CD pipeline must enforce phase ordering; Helm chart OCI artifacts must be mirrored for air-gapped |
| Helm standalone | Flexible; Helm hooks can encode ordering | Helm state separate from Terraform cluster state; coordination between Terraform (cluster) and Helm (addons) requires additional tooling; Helm ordering via hooks is fragile across upgrades |
| EKS Blueprints Addons | Pre-built addon modules with tested combinations | Limited flexibility for custom addon versions; EKS Blueprints v5 module pinning less granular than direct Helm chart version pinning; less transparency for PCI-DSS audit of exact versions deployed |

## Rationale

The two-phase Terraform approach is selected because it provides deterministic ordering through explicit Terraform resource dependencies (`depends_on`) while keeping all infrastructure state in a single Terraform state backend. This simplifies the operational model: the platform team manages one Terraform codebase for both the cluster infrastructure and addon deployment, with clear phase boundaries encoded as separate Terraform workspace targets or as ordered null_resource triggers.

The two-phase pattern specifically addresses the admission webhook bootstrapping problem: Phase 1 creates the cluster and essential addons with no webhook controllers. Phase 2, executed only after Phase 1 outputs are healthy (verified by a post-apply health check step in CI/CD), deploys all webhook-bearing controllers. By the time Phase 2 runs, the cluster has running worker nodes (from Phase 1's node provisioning) capable of hosting the webhook controllers.

## Consequences

**Positive:**
- Single Terraform state for entire cluster stack (cluster + addons)
- Explicit ordering prevents admission webhook bootstrapping failures
- All addon versions version-pinned in Terraform, satisfying PCI-DSS change management
- Air-gapped compatible: Helm provider configured with OCI registry mirror pointing to private ECR

**Negative/Risks:**
- CI/CD pipeline must enforce phase ordering — incorrect pipeline configuration could attempt Phase 2 before Phase 1 completes
- Terraform Helm provider requires OCI registry mirror configuration for air-gapped Helm chart delivery
- Phase 2 apply failures may leave the cluster in a partial state; Terraform state must accurately reflect partially-applied resources for safe re-apply

## Research Sources
- https://aws.github.io/aws-eks-best-practices/security/docs/runtime/
- https://karpenter.sh/docs/getting-started/getting-started-with-karpenter/
- https://registry.terraform.io/providers/hashicorp/helm/latest/docs
