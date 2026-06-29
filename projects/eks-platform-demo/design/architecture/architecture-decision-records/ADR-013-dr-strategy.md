# ADR-013: Disaster Recovery Strategy
## Status: Accepted

## Context

eks-platform-demo targets 99.99% availability, which requires a DR strategy capable of recovering from a full primary region outage. The single-account model simplifies IAM but means all environments share the same AWS account limits and any account-level service disruptions. The DR strategy must define RPO (Recovery Point Objective) and RTO (Recovery Time Objective) targets, the warm standby topology, and the failover mechanism.

## Decision

Pilot light warm standby DR with two standby clusters (us-west-2, eu-west-1). Standby clusters run at minimum capacity (platform addons running, tenant workloads at minimum replicas). Route 53 health-based routing enables sub-minute DNS-level failover. RPO: 5 minutes. RTO: 10 minutes.

## Alternatives Considered

| Strategy | Pros | Cons |
|----------|------|------|
| Pilot light warm standby | Two active standby regions ready for traffic; sub-minute failover via Route 53; lower cost than active-active; RPO/RTO suitable for 99.99% SLA | Standby clusters have steady-state cost even when idle; stateful workload failover requires replicated storage (EBS cross-region snapshots, EFS replication) |
| Active-active multi-region | Zero-downtime for any single region failure; lowest RTO | 3x infrastructure cost; stateful data synchronization complexity (distributed database, cross-region write conflicts); significantly more complex traffic routing; overkill for 99.99% target |
| Cold standby | Lowest cost (infrastructure provisioned on demand) | RTO of 30-60 minutes to provision cluster from scratch; incompatible with 99.99% SLA target (~52 minutes/year downtime budget) |

## Rationale

The 99.99% availability target requires the failover mechanism to complete in minutes, not hours. Cold standby's 30-60 minute provisioning time would consume the entire annual downtime budget in a single regional failover event. Active-active would provide the lowest RTO but at 3x the cost — unnecessary for a 99.99% target that permits approximately 52 minutes of downtime per year, which is achievable with a 10-minute RTO warm standby.

Pilot light warm standby is the balance point: standby clusters maintain running platform addons (Karpenter, LBC, Kyverno, ESO ready to accept workloads) and scaled-down tenant workloads (1 replica of each deployment, not 0). This means a Route 53 failover can immediately route traffic to a standby cluster without waiting for pod startup — a cold pod start (pulling images, initializing) adds 30-90 seconds to RTO that would be unacceptable under tight SLA constraints.

The two standby regions (us-west-2 and eu-west-1) provide geographic diversity: a single us-east-1 + us-west-2 pair could theoretically be impacted by coordinated east-coast/west-coast events; the eu-west-1 standby provides a truly independent geographic option.

## Consequences

**Positive:**
- Sub-minute DNS failover via Route 53 weighted health checks
- Two geographically diverse standby regions for independent failure scenarios
- Standby clusters are also used as staging environments for blue-green upgrades (ADR-010), amortizing the warm standby cost
- 10-minute RTO satisfies 99.99% availability target with significant margin

**Negative/Risks:**
- Steady-state cost of two warm standby clusters (minimum capacity); estimate 30-40% of primary cluster cost per standby
- Stateful workloads (EBS-backed databases) require cross-region snapshot replication; current RPO of 5 minutes is achievable with hourly snapshots + continuous EBS replication (EBS replication to standby regions is not native — requires backup solutions like AWS Backup with cross-region copy)
- Tenant teams must design applications for multi-region: no hardcoded region-specific endpoints; DNS-based service discovery required

## Research Sources
- https://aws.amazon.com/blogs/architecture/disaster-recovery-dr-architecture-on-aws-part-iv-multi-site-active-active/
- https://aws.github.io/aws-eks-best-practices/reliability/docs/controlplane/
- https://docs.aws.amazon.com/r53recovery/latest/dg/what-is-route53-recovery.html
