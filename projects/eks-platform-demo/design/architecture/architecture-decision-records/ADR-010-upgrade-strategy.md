# ADR-010: Cluster Upgrade Strategy
## Status: Accepted

## Context

eks-platform-demo targets 99.99% availability (approximately 52 minutes downtime per year). EKS version upgrades, if performed as in-place rolling upgrades of worker nodes, introduce risk of pod eviction waves, transient node unavailability, and addon compatibility gaps between the control plane version and the worker node version. The PCI-DSS compliance requirement also demands a documented, auditable upgrade process with rollback capability.

## Decision

Blue-green cluster upgrade strategy: provision a new EKS cluster at the target version in parallel with the existing cluster, migrate workloads, and decommission the old cluster. Route 53 health-based routing shifts traffic between clusters. Upgrades are performed at most once per minor version (EKS 1.36 → 1.37 in one operation, not gradual node rolling).

## Alternatives Considered

| Strategy | Pros | Cons |
|----------|------|------|
| Blue-green cluster upgrade | Zero downtime (traffic shifts at DNS level); clean rollback (revert DNS weights); full PCI-DSS audit trail for what changed (new cluster vs. old cluster); Karpenter NodePool configs validated on new cluster before traffic shift | Higher cost during transition (two full clusters running simultaneously); requires GitOps or declarative IaC to reproduce cluster configuration exactly on new cluster; Route 53 failover requires application statelessness or stateful migration plan |
| In-place rolling node upgrade | Lower cost; no parallel cluster; simpler process | Pod eviction during node drain may violate 99.99% SLA if PDBs are misconfigured; addon version compatibility gap during control plane upgrade (control plane on N+1, nodes on N); rollback requires re-running upgrade in reverse; less clean audit trail |
| Canary upgrade (gradual node migration) | Risk reduction through gradual traffic shift | Complex to implement with Karpenter (requires NodePool label switching for new nodes); longer upgrade window; more complex monitoring during transition |

## Rationale

The 99.99% availability target is incompatible with in-place rolling upgrades that require pod eviction. Even with well-configured PodDisruptionBudgets, a wave of simultaneous node drains can temporarily reduce available replicas below the SLA threshold. Blue-green eliminates this: the new cluster is fully provisioned and validated before any production traffic shifts.

The blue-green approach also provides the cleanest PCI-DSS audit trail. The old cluster and new cluster are discrete, version-stamped infrastructure objects. The upgrade event is a DNS weight change, which is atomic, reversible, and fully logged in Route 53 change history and CloudTrail.

The cost of running two parallel clusters during upgrade windows (typically 2-4 hours for validation before full cutover) is justified by the availability and compliance requirements. Warm standby clusters already exist for DR purposes, and the upgrade process reuses the same blue-green pattern as DR failover.

## Consequences

**Positive:**
- Zero-downtime upgrades (DNS-level traffic shifting)
- Instant rollback capability (revert Route 53 DNS weights)
- Clean PCI-DSS audit trail: upgrade is a discrete infrastructure event
- New cluster can be fully validated (addon compatibility, Kyverno policy enforcement, workload health) before receiving any production traffic
- Blue-green pattern aligns with the existing DR warm standby topology

**Negative/Risks:**
- Requires GitOps or Terraform-managed IaC that can reproduce cluster configuration exactly (no manual configuration drift allowed)
- Stateful workloads (databases on EBS) require a migration plan: EBS volume attachment must be detached from old cluster nodes and reattached to new cluster nodes before DNS cutover
- Double cluster cost during upgrade window; platform team must plan upgrade windows to minimize cost impact
- Tenant teams must be notified of DNS cutover (potential for connection resets on long-lived connections)

## Research Sources
- https://aws.github.io/aws-eks-best-practices/upgrades/
- https://docs.aws.amazon.com/eks/latest/userguide/update-cluster.html
- https://kubernetes.io/docs/concepts/workloads/pods/disruptions/
