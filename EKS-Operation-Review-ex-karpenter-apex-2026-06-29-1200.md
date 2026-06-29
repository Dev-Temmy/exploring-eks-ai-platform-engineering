# EKS Operation Review Report
Cluster: ex-karpenter-apex | Region: us-east-1 | Version: 1.32 (eks.46)
Date: 2026-06-29 12:00

---

## Executive Summary

The `ex-karpenter-apex` cluster is a Kubernetes 1.32 cluster provisioned via Terraform using `terraform-aws-modules/eks`, running a mixed compute strategy of Karpenter-managed Spot EC2 nodes plus Fargate for the Karpenter controller itself. The infrastructure foundation is sound — IaC provenance is confirmed, KMS at-rest encryption is enabled, OIDC is configured, and EKS Cluster Insights are fully passing for the next upgrade hop to 1.33. Node health is good with no resource pressure on any node. However, the overall maturity score is **10.5% GREEN / 55.3% AMBER / 34.2% RED**, indicating a cluster that has been deployed but not yet operationally hardened.

The most critical findings fall into three categories. First, **security posture** is significantly exposed: the API server endpoint is publicly accessible to `0.0.0.0/0`, no Pod Security Admission labels exist on any namespace (meaning privileged containers are fully permitted), and no network policies are enforced. Second, **observability is completely absent**: there is no metrics-server, no log aggregation, no Container Insights, and no alerting of any kind — the cluster is operationally blind. Third, **an active production incident exists**: the Karpenter autoscaler has been crash-looping for 38+ hours with 445–461 pod restarts, meaning the cluster cannot scale out if demand increases; this was apparently not detected due to the lack of alerting. Additionally, the cluster is on Kubernetes 1.32, which exited standard support in March 2026 and is now accruing extended support charges (~$0.60/hr vs $0.10/hr).

Addressing the RED findings should be tackled in two waves: immediately fix the Karpenter crash loop and the security exposure (PSA labels, endpoint restrictions), then build out the observability and CI/CD foundations. Many of the AMBER findings represent the normal gap between "deployed" and "production-ready" and can be addressed systematically over 90 days.

---

## Maturity Score

| Rating | Count | Percentage |
|--------|-------|------------|
| 🟢 GREEN | 4 | 10.5% |
| 🟡 AMBER | 21 | 55.3% |
| 🔴 RED | 13 | 34.2% |
| ⬜ UNKNOWN | 0 | — |

**Total rated items:** 38

---

## Findings

### Section 01 — Cluster Lifecycle & Upgrades

| Item | Status | Current State | Recommendation | References |
|------|--------|---------------|----------------|------------|
| 1.1 Control Plane Version Currency | 🔴 RED | v1.32 — Standard Support ended March 23, 2026; on Extended Support for ~3 months, incurring $0.60/hr vs $0.10/hr | Plan upgrade path: 1.32 → 1.33 → 1.34 → 1.35. EKS Insights confirm 1.33 is unblocked. | [Version calendar](https://docs.aws.amazon.com/eks/latest/userguide/kubernetes-versions.html) · [Upgrade guide](https://docs.aws.amazon.com/eks/latest/userguide/update-cluster.html) |
| 1.2 Data Plane Version Alignment | 🟢 GREEN | All 4 nodes (2 Karpenter Spot EC2, 2 Fargate) running v1.32 matching control plane; no skew | No action required. Roll nodes as part of control-plane upgrade sequence. | [Managed node groups](https://docs.aws.amazon.com/eks/latest/userguide/managed-node-groups.html) |
| 1.3 Upgrade Readiness & Deprecated API Detection | 🟢 GREEN | All 5 EKS Insights for 1.33 upgrade are PASSING; no PSP resources detected | No blockers for the 1.32 → 1.33 hop | [Version calendar](https://docs.aws.amazon.com/eks/latest/userguide/kubernetes-versions.html) |
| 1.4 Add-on Version Compatibility | 🟡 AMBER | vpc-cni v1.21.2 (latest: v1.22.2); kube-proxy v1.32.13-eksbuild.14 (latest: -eksbuild.16); coredns not managed as EKS add-on; eks-pod-identity-agent is current | Update vpc-cni and kube-proxy via `aws eks update-addon`; adopt coredns as EKS managed add-on | [Managed add-ons](https://docs.aws.amazon.com/eks/latest/userguide/managing-add-ons.html) |
| 1.5 Upgrade Process Maturity | 🟡 AMBER | Terraform tags confirm IaC management; local state (no remote backend); no upgrade runbook evidence; upgradePolicy.supportType=EXTENDED | Document upgrade runbook; migrate Terraform state to S3 + DynamoDB; validate upgrades on non-prod first | [Upgrade best practices](https://docs.aws.amazon.com/eks/latest/best-practices/cluster-upgrades.html) |

---

### Section 02 — Infrastructure as Code & GitOps

| Item | Status | Current State | Recommendation | References |
|------|--------|---------------|----------------|------------|
| 2.1 Cluster Provisioned via IaC | 🟢 GREEN | Terraform confirmed via workspace files and cluster tags (`terraform-aws-modules: eks`). terraform-aws-modules/eks module used. | Ensure all cluster changes flow through Terraform, not ad-hoc kubectl/console | [EKS best practices](https://docs.aws.amazon.com/eks/latest/best-practices/) |
| 2.2 Terraform State Backend | 🟡 AMBER | State stored locally (`terraform.tfstate`) — no remote backend or state locking configured | Migrate to S3 + DynamoDB backend before a second operator touches the cluster | [EKS User Guide](https://docs.aws.amazon.com/eks/latest/userguide/) |
| 2.3 Workload Deployment via GitOps or CI/CD | 🔴 RED | No GitOps controller (ArgoCD, Flux) detected; no CI/CD pipeline files; manifests applied imperatively | Adopt Flux CD or ArgoCD for continuous reconciliation; at minimum establish PR-based pipeline for kubectl apply | [EKS best practices](https://docs.aws.amazon.com/eks/latest/best-practices/) |
| 2.4 Access Control & RBAC in Code | 🟡 AMBER | Auth mode is API_AND_CONFIG_MAP (hybrid, not fully migrated to API mode); RBAC resources have no GitOps management labels; EC2 instance role has standing cluster-admin-equivalent via access entry | Migrate to pure API auth mode; tag RBAC resources with IaC ownership labels; scope instance role access to minimum required | [Access entries](https://docs.aws.amazon.com/eks/latest/userguide/access-entries.html) |

---

### Section 03 — Access & Identity

| Item | Status | Current State | Recommendation | References |
|------|--------|---------------|----------------|------------|
| 3.1 Pod-Level AWS Permissions (IRSA / Pod Identity) | 🟡 AMBER | Only Karpenter SA has IRSA; Pod Identity agent is ACTIVE with 0 associations; aws-node CNI uses the node IAM role (not least-privilege); no other workload has pod-level IAM | Migrate aws-node to IRSA; assign Pod Identity/IRSA to all AWS-calling workloads; enable IMDS hop-limit=1 to block pod metadata access | [IRSA](https://docs.aws.amazon.com/eks/latest/userguide/iam-roles-for-service-accounts.html) · [Pod Identity](https://docs.aws.amazon.com/eks/latest/userguide/pod-identities.html) |
| 3.2 Least Privilege RBAC | 🟡 AMBER | Kubernetes RBAC layer is clean (only system cluster-admin bindings); auth mode still API_AND_CONFIG_MAP; EC2 instance role has AmazonEKSClusterAdminPolicy via access entry (standing privilege) | Migrate to API-only auth mode; time-scope or replace standing cluster-admin access entry with least-privilege scoped policy | [RBAC hardening](https://docs.aws.amazon.com/eks/latest/userguide/rbac-hardening.html) · [Grant K8s access](https://docs.aws.amazon.com/eks/latest/userguide/grant-k8s-access.html) |
| 3.3 EKS API Server Endpoint & Network Access | 🔴 RED | Public endpoint open to `0.0.0.0/0`; private endpoint also enabled; audit logging enabled | Restrict `publicAccessCidrs` to known IP ranges or disable public endpoint; run `aws eks update-cluster-config` | [API server endpoint](https://docs.aws.amazon.com/eks/latest/userguide/cluster-endpoint.html) · [Security best practices](https://docs.aws.amazon.com/eks/latest/best-practices/security.html) |
| 3.4 Pod Security Admission (PSA) | 🔴 RED | Zero PSA labels on any namespace — no pod security enforcement or auditing anywhere; privileged containers are fully permitted | Apply PSA labels immediately: `privileged` enforce on kube-system/karpenter; `baseline` enforce on workload namespaces (start with `warn`/`audit` mode first) | [Pod Security Standards](https://docs.aws.amazon.com/eks/latest/best-practices/pod-security.html) |

---

### Section 04 — Observability

| Item | Status | Current State | Recommendation | References |
|------|--------|---------------|----------------|------------|
| 4.1 EKS Control Plane Logging | 🟡 AMBER | api, audit, authenticator logs enabled (90-day retention); controllerManager and scheduler disabled; no workload log groups | Enable controllerManager and scheduler log types (`aws eks update-cluster-config --logging`) | [Control plane logging](https://docs.aws.amazon.com/eks/latest/userguide/control-plane-logs.html) |
| 4.2 Metrics Collection & Dashboards | 🔴 RED | No metrics-server, no Container Insights, no Prometheus, no Grafana — cluster has zero metrics visibility; HPA is non-functional without metrics-server | Deploy metrics-server immediately (prerequisite for HPA); enable Container Insights add-on or deploy kube-prometheus-stack | [Observability overview](https://docs.aws.amazon.com/eks/latest/userguide/eks-observe.html) |
| 4.3 Alerting Defined and Actionable | 🔴 RED | No Prometheus Alertmanager, no CloudWatch alarms for EKS/ContainerInsights — zero alerting configured | Deploy Alertmanager or create CloudWatch alarms for NodeNotReady, PodCrashLooping, IP exhaustion as a minimum viable baseline | [Observability overview](https://docs.aws.amazon.com/eks/latest/userguide/eks-observe.html) |
| 4.4 Centralized Log Aggregation | 🔴 RED | No Fluent Bit DaemonSet, no CloudWatch agent, no OTEL collector — teams must use `kubectl logs` for any log access | Deploy AWS for Fluent Bit DaemonSet to ship pod logs to CloudWatch; consider ADOT for traces | [Observability overview](https://docs.aws.amazon.com/eks/latest/userguide/eks-observe.html) |

---

### Section 05 — Workload Configuration

| Item | Status | Current State | Recommendation | References |
|------|--------|---------------|----------------|------------|
| 5.1 Resource Requests and Limits | 🟡 AMBER | 4 of 14 pods missing requests (karpenter controller x2, eks-pod-identity-agent x2); no LimitRange or ResourceQuota in any namespace | Add requests/limits to karpenter and pod-identity-agent; create LimitRange in default namespace | [Reliability best practices](https://docs.aws.amazon.com/eks/latest/best-practices/reliability.html) |
| 5.2 Health Probes Configured | 🔴 RED | `inflate` and `singleton-app` deployments have no readiness or liveness probes; karpenter and coredns are correctly configured | Add readinessProbe and livenessProbe to inflate and singleton-app; without readiness probe traffic is routed to unready pods | [Reliability best practices](https://docs.aws.amazon.com/eks/latest/best-practices/reliability.html) |
| 5.3 Pod Disruption Budgets (PDBs) | 🟡 AMBER | PDBs exist for singleton-app, karpenter, coredns; singleton-pdb is broken (minAvailable=1 on 1-replica deployment → disruptionsAllowed=0, blocking all node drains); inflate (3 replicas) has no PDB | Fix singleton-pdb (scale to 2 replicas or set maxUnavailable=1); add PDB for inflate | [Reliability best practices](https://docs.aws.amazon.com/eks/latest/best-practices/reliability.html) |
| 5.4 LimitRange / ResourceQuota | 🟡 AMBER | No LimitRange or ResourceQuota in any namespace; no enforcement of default requests | Create LimitRange in default namespace and any future tenant namespaces | [Reliability best practices](https://docs.aws.amazon.com/eks/latest/best-practices/reliability.html) |
| 5.5 Persistent Volume & Stateful Workload Config | 🔴 RED | Only `gp2` StorageClass using legacy in-tree provisioner (`kubernetes.io/aws-ebs`); no EBS CSI driver; no snapshot controller; no default StorageClass set; EFS CSIDriver registered but no StorageClass | Install aws-ebs-csi-driver EKS add-on; create gp3 StorageClass as default; deploy snapshot controller | [EBS CSI driver](https://docs.aws.amazon.com/eks/latest/userguide/ebs-csi.html) |

---

### Section 06 — Networking

| Item | Status | Current State | Recommendation | References |
|------|--------|---------------|----------------|------------|
| 6.1 VPC and Subnet IP Capacity | 🟡 AMBER | ~12,961 available IPs across 6 subnets; prefix delegation disabled (ENABLE_PREFIX_DELEGATION=false); WARM_PREFIX_TARGET=1 set but ineffective | Enable ENABLE_PREFIX_DELEGATION=true on aws-node DaemonSet; patch node annotation; coordinate with node roll | [Prefix delegation](https://docs.aws.amazon.com/eks/latest/userguide/cni-increase-ip-addresses.html) · [VPC CNI](https://docs.aws.amazon.com/eks/latest/userguide/managing-vpc-cni.html) |
| 6.2 CoreDNS Health and Scaling | 🟡 AMBER | 2 replicas with soft AZ spread (ScheduleAnyway); no HPA; no NodeLocal DNSCache; adequate at 14 pods but will become a bottleneck as cluster scales | Deploy NodeLocal DNSCache DaemonSet; add CoreDNS HPA (1 replica per 8 nodes rule); harden spread to DoNotSchedule | [CoreDNS](https://docs.aws.amazon.com/eks/latest/userguide/managing-coredns.html) · [Networking best practices](https://docs.aws.amazon.com/eks/latest/best-practices/networking.html) |
| 6.3 Network Policies & Segmentation | 🟡 AMBER | Zero NetworkPolicies cluster-wide; ENABLE_NETWORK_POLICY absent from aws-node (enforcement disabled); all pods communicate freely | Enable ENABLE_NETWORK_POLICY=true on aws-node; implement default-deny NetworkPolicies per namespace; add explicit allow policies | [Networking best practices](https://docs.aws.amazon.com/eks/latest/best-practices/networking.html) |

---

### Section 07 — Autoscaling

| Item | Status | Current State | Recommendation | References |
|------|--------|---------------|----------------|------------|
| 7.1 Cluster Autoscaling Strategy | 🟡 AMBER | Karpenter v1.0.2 present (correct — no conflicting CAS); NodePool consolidationPolicy=WhenEmpty (not WhenUnderutilized); NodePool shows SubnetsReady=False/UnhealthyDependents (scale-out blocked until fixed); no memory limit on NodePool | Fix EC2NodeClass subnet issue (SubnetsReady=False) urgently; change consolidationPolicy to WhenUnderutilized; add memory limit to NodePool | [Karpenter best practices](https://docs.aws.amazon.com/eks/latest/best-practices/karpenter.html) |
| 7.2 Horizontal Pod Autoscaler (HPA) | 🟡 AMBER | No HPAs, KEDA ScaledObjects, or VPA exist anywhere; inflate and singleton-app have static replica counts; no metrics-server (HPA dependency) | Deploy metrics-server; add HPA to inflate; deploy VPA in recommendation mode to right-size requests | [Scalability best practices](https://docs.aws.amazon.com/eks/latest/best-practices/scalability.html) |
| 7.3 Pod Topology Spread & AZ Resilience | 🟡 AMBER | inflate and singleton-app have neither topologySpreadConstraints nor podAntiAffinity; karpenter and coredns are correctly spread; all 3 inflate replicas could land in one AZ | Add topologySpreadConstraints to inflate (maxSkew:1, zone key, DoNotSchedule); review singleton-app AZ placement | [Scalability best practices](https://docs.aws.amazon.com/eks/latest/best-practices/scalability.html) |

---

### Section 08 — Deployment Practices

| Item | Status | Current State | Recommendation | References |
|------|--------|---------------|----------------|------------|
| 8.1 Deployment Strategy & Rollback | 🟡 AMBER | All deployments use RollingUpdate; inflate has terminationGracePeriodSeconds=0 (forceful kill, drops in-flight requests); no preStop hooks; no Argo Rollouts or Flagger for progressive delivery | Fix inflate terminationGracePeriodSeconds to 30s; add preStop sleep hooks to all externally-facing deployments | [Reliability best practices](https://docs.aws.amazon.com/eks/latest/best-practices/reliability.html) |
| 8.2 Image Tag Hygiene | 🔴 RED | singleton-app running `nginx:latest` (mutable, non-deterministic deployments; rollbacks unreliable); no ECR repositories found | Pin to explicit version tag (e.g., `nginx:1.27.0`) or digest; enforce via Kyverno/OPA admission policy prohibiting `:latest` in production | [Reliability best practices](https://docs.aws.amazon.com/eks/latest/best-practices/reliability.html) |
| 8.3 CI/CD Pipeline Integration | 🔴 RED | No CI/CD pipeline (no GitHub Actions, GitLab CI, ArgoCD, or Flux); no image scanning; manifests applied imperatively; no audit trail of deployments | Adopt GitOps (ArgoCD or Flux); implement CI pipeline with image scanning (Trivy/ECR scan) and admission gates | [Reliability best practices](https://docs.aws.amazon.com/eks/latest/best-practices/reliability.html) |

---

### Section 09 — Operational Processes

| Item | Status | Current State | Recommendation | References |
|------|--------|---------------|----------------|------------|
| 9.1 Cluster Health Indicators | 🔴 RED | Karpenter crash-looping for 38+ hours (445–461 pod restarts); one replica currently NotReady; BackOff events in last hour; autoscaler is broken — cluster cannot scale out | Pull previous pod logs (`kubectl logs -n karpenter <pod> --previous`); fix IAM/NodePool/EC2NodeClass root cause; consider running Karpenter on dedicated MNG | [Reliability best practices](https://docs.aws.amazon.com/eks/latest/best-practices/reliability.html) |
| 9.2 On-Call Rotation & Scheduling | 🟡 AMBER | No pending pods now; but Karpenter down means no scale-out capability; Fargate nodes show InvalidDiskCapacity and CgroupV1 warnings | Resolve Karpenter crash loop; investigate Fargate platform version for InvalidDiskCapacity; plan cgroup v2 migration | [Reliability best practices](https://docs.aws.amazon.com/eks/latest/best-practices/reliability.html) |
| 9.3 Disaster Recovery & Backup | 🟡 AMBER | No Velero, no VolumeSnapshot CRD, no StatefulSets — no immediate data at risk; but zero backup posture if stateful workloads are introduced | Install Velero and VolumeSnapshot CRD now, before stateful workloads are deployed; define and document RTO/RPO | [Reliability best practices](https://docs.aws.amazon.com/eks/latest/best-practices/reliability.html) |
| 9.4 Operational Process Maturity | 🔴 RED | No runbooks, no alerting (confirmed by 38hr undetected Karpenter crash loop), no documented on-call process; no PIR evidence | Create runbooks for critical component failures starting with Karpenter; configure CloudWatch alarms on pod restart counts; define on-call rotation | [Reliability best practices](https://docs.aws.amazon.com/eks/latest/best-practices/reliability.html) |

---

### Section 10 — Add-on & Component Management

| Item | Status | Current State | Recommendation | References |
|------|--------|---------------|----------------|------------|
| 10.1 Core Add-ons Managed via EKS Managed Add-ons | 🟡 AMBER | 3 managed add-ons: eks-pod-identity-agent (current), kube-proxy (2 builds behind), vpc-cni (1 minor behind); coredns is self-managed (not an EKS add-on); eks-node-monitoring-agent not installed | Update vpc-cni and kube-proxy; adopt coredns as EKS managed add-on; install eks-node-monitoring-agent | [Managed add-ons](https://docs.aws.amazon.com/eks/latest/userguide/managing-add-ons.html) |
| 10.2 Node Health Monitoring & Auto-Repair | 🟢 GREEN | All 4 nodes report Ready=True; no MemoryPressure, DiskPressure, or PIDPressure on any node; EKS Insights confirm no cluster health issues | No immediate action; install eks-node-monitoring-agent for enhanced EC2 node telemetry | [Node health & auto-repair](https://docs.aws.amazon.com/eks/latest/userguide/node-health.html) |
| 10.3 EKS Cluster Insights Reviewed | 🟡 AMBER | All 5 upgrade-readiness Insights are PASSING for 1.33; Karpenter is self-managed via Helm (no lifecycle management by EKS); eks-node-monitoring-agent absent reduces insight coverage | Track Karpenter Helm releases; install eks-node-monitoring-agent for broader insight coverage | [Managed add-ons](https://docs.aws.amazon.com/eks/latest/userguide/managing-add-ons.html) |

---

## Prioritized Actions

### Critical — Address within 30 days

*Ordered by blast radius: security → availability → cost*

| # | Finding | Action | References |
|---|---------|--------|------------|
| 1 | 3.3 — API Server Endpoint 🔴 | Restrict `publicAccessCidrs` to known corporate/VPN IP ranges: `aws eks update-cluster-config --name ex-karpenter-apex --resources-vpc-config publicAccessCidrs=<YOUR_CIDR>` | [API server endpoint](https://docs.aws.amazon.com/eks/latest/userguide/cluster-endpoint.html) |
| 2 | 3.4 — Pod Security Admission 🔴 | Apply PSA labels to all namespaces; start with `warn`/`audit` mode, then `enforce`: `kubectl label ns kube-system pod-security.kubernetes.io/enforce=privileged` and `kubectl label ns default pod-security.kubernetes.io/warn=baseline` | [Pod Security Standards](https://docs.aws.amazon.com/eks/latest/best-practices/pod-security.html) |
| 3 | 9.1 — Karpenter Crash Loop 🔴 | P1 incident: `kubectl logs -n karpenter -l app.kubernetes.io/name=karpenter --previous`; fix IAM/EC2NodeClass subnet root cause; restore autoscaling capability | [Karpenter best practices](https://docs.aws.amazon.com/eks/latest/best-practices/karpenter.html) |
| 4 | 4.3 — No Alerting 🔴 | Create CloudWatch alarms for Karpenter restart count (threshold ≥ 5), NodeNotReady, and PodCrashLooping; these are the minimum viable alerts given the current active incident | [Observability overview](https://docs.aws.amazon.com/eks/latest/userguide/eks-observe.html) |
| 5 | 5.2 — No Health Probes 🔴 | Add readinessProbe and livenessProbe to `inflate` and `singleton-app` deployments to prevent traffic routing to unready pods | [Reliability best practices](https://docs.aws.amazon.com/eks/latest/best-practices/reliability.html) |
| 6 | 4.2 — No Metrics Collection 🔴 | Deploy metrics-server (prerequisite for HPA); then enable Container Insights add-on for CloudWatch dashboards | [Observability overview](https://docs.aws.amazon.com/eks/latest/userguide/eks-observe.html) |
| 7 | 4.4 — No Log Aggregation 🔴 | Deploy AWS for Fluent Bit DaemonSet to ship pod logs to CloudWatch; set log group retention policy | [Observability overview](https://docs.aws.amazon.com/eks/latest/userguide/eks-observe.html) |
| 8 | 9.4 — No Operational Process 🔴 | Document runbooks for Karpenter failure, node NotReady, pod CrashLoopBackOff; define on-call rotation; link runbooks from alert definitions | [Reliability best practices](https://docs.aws.amazon.com/eks/latest/best-practices/reliability.html) |
| 9 | 2.3 — No GitOps 🔴 | Install ArgoCD or Flux for continuous reconciliation; at minimum, move to PR-based pipeline for all manifest changes | [EKS best practices](https://docs.aws.amazon.com/eks/latest/best-practices/) |
| 10 | 8.2 — nginx:latest Image Tag 🔴 | Replace `nginx:latest` in singleton-app with explicit pinned version (`nginx:1.27.0`); enforce no-latest via admission policy | [Reliability best practices](https://docs.aws.amazon.com/eks/latest/best-practices/reliability.html) |
| 11 | 8.3 — No CI/CD Pipeline 🔴 | Adopt GitOps (ArgoCD/Flux) + CI pipeline with image scanning; at minimum version-control all manifests and use pipeline for apply | [Reliability best practices](https://docs.aws.amazon.com/eks/latest/best-practices/reliability.html) |
| 12 | 5.5 — Legacy In-Tree EBS Provisioner 🔴 | Install `aws-ebs-csi-driver` EKS managed add-on; create gp3 StorageClass; set as cluster default; remove or demote gp2 | [EBS CSI driver](https://docs.aws.amazon.com/eks/latest/userguide/ebs-csi.html) |
| 13 | 1.1 — Extended Support Billing 🔴 | Plan upgrade: 1.32 → 1.33 → 1.34 → 1.35; EKS Insights are all PASSING for 1.33; estimated billing exposure ~$4,300/month at $0.60/hr | [Upgrade guide](https://docs.aws.amazon.com/eks/latest/userguide/update-cluster.html) · [Upgrade best practices](https://docs.aws.amazon.com/eks/latest/best-practices/cluster-upgrades.html) |

---

### Important — Address within 90 days

| # | Finding | Action | References |
|---|---------|--------|------------|
| 1 | 1.4 — Add-on Version Currency 🟡 | Update vpc-cni to v1.22.2-eksbuild.1; update kube-proxy to v1.32.13-eksbuild.16: `aws eks update-addon` for each | [Managed add-ons](https://docs.aws.amazon.com/eks/latest/userguide/managing-add-ons.html) |
| 2 | 1.5 — Upgrade Process Maturity 🟡 | Document upgrade runbook; migrate Terraform state to S3+DynamoDB backend | [Upgrade best practices](https://docs.aws.amazon.com/eks/latest/best-practices/cluster-upgrades.html) |
| 3 | 2.2 — Terraform Local State 🟡 | Migrate to remote backend: `terraform { backend "s3" { bucket = "..." key = "..." region = "us-east-1" } }` + DynamoDB lock table | [EKS best practices](https://docs.aws.amazon.com/eks/latest/best-practices/) |
| 4 | 2.4 — RBAC in Code 🟡 | Migrate from API_AND_CONFIG_MAP to API-only auth mode; tag RBAC resources with IaC ownership; audit EC2 instance role cluster-admin access entry | [Access entries](https://docs.aws.amazon.com/eks/latest/userguide/access-entries.html) |
| 5 | 3.1 — Pod Identity Adoption 🟡 | Migrate aws-node CNI to IRSA; create Pod Identity associations for new workloads; enable IMDS hop-limit=1 | [Pod Identity](https://docs.aws.amazon.com/eks/latest/userguide/pod-identities.html) |
| 6 | 3.2 — RBAC Least Privilege 🟡 | Migrate to API-only auth mode; scope standing EC2 instance role access entry to minimum required permissions | [RBAC hardening](https://docs.aws.amazon.com/eks/latest/userguide/rbac-hardening.html) |
| 7 | 4.1 — Control Plane Logging 🟡 | Enable controllerManager and scheduler log types: `aws eks update-cluster-config --logging '{"clusterLogging":[{"types":["api","audit","authenticator","controllerManager","scheduler"],"enabled":true}]}'` | [Control plane logging](https://docs.aws.amazon.com/eks/latest/userguide/control-plane-logs.html) |
| 8 | 5.1 — Resource Requests/Limits 🟡 | Add requests/limits to karpenter controller and eks-pod-identity-agent; create LimitRange in default namespace | [Reliability best practices](https://docs.aws.amazon.com/eks/latest/best-practices/reliability.html) |
| 9 | 5.3 — PDB Misconfiguration 🟡 | Fix singleton-pdb (scale to 2 replicas or change to maxUnavailable=1); add PDB for inflate | [Reliability best practices](https://docs.aws.amazon.com/eks/latest/best-practices/reliability.html) |
| 10 | 5.4 — No LimitRange/ResourceQuota 🟡 | Create LimitRange and ResourceQuota in default and all tenant namespaces | [Reliability best practices](https://docs.aws.amazon.com/eks/latest/best-practices/reliability.html) |
| 11 | 6.1 — Prefix Delegation Disabled 🟡 | Enable ENABLE_PREFIX_DELEGATION=true; patch aws-node DaemonSet env var; roll nodes to activate | [Prefix delegation](https://docs.aws.amazon.com/eks/latest/userguide/cni-increase-ip-addresses.html) |
| 12 | 6.2 — CoreDNS Scaling 🟡 | Deploy NodeLocal DNSCache; add CoreDNS HPA; change topology spread to DoNotSchedule | [CoreDNS](https://docs.aws.amazon.com/eks/latest/userguide/managing-coredns.html) |
| 13 | 6.3 — Network Policies 🟡 | Enable ENABLE_NETWORK_POLICY on aws-node; apply default-deny NetworkPolicy per namespace; add explicit allow policies | [Networking best practices](https://docs.aws.amazon.com/eks/latest/best-practices/networking.html) |
| 14 | 7.1 — Karpenter Consolidation 🟡 | Fix EC2NodeClass SubnetsReady=False; change consolidationPolicy to WhenUnderutilized; add memory limit to NodePool | [Karpenter best practices](https://docs.aws.amazon.com/eks/latest/best-practices/karpenter.html) |
| 15 | 7.2 — No HPAs 🟡 | Add HPA to inflate once metrics-server is deployed; deploy VPA in recommendation mode | [Scalability best practices](https://docs.aws.amazon.com/eks/latest/best-practices/scalability.html) |
| 16 | 7.3 — No Topology Spread 🟡 | Add topologySpreadConstraints to inflate (zone key, maxSkew=1, DoNotSchedule) | [Scalability best practices](https://docs.aws.amazon.com/eks/latest/best-practices/scalability.html) |
| 17 | 8.1 — Deployment Rollback / Graceful Shutdown 🟡 | Fix inflate terminationGracePeriodSeconds=0 → 30s; add preStop sleep hooks to all externally-facing deployments | [Reliability best practices](https://docs.aws.amazon.com/eks/latest/best-practices/reliability.html) |
| 18 | 9.2 — Scheduling Health 🟡 | Investigate Fargate InvalidDiskCapacity warning; plan cgroup v2 migration; restore Karpenter after 9.1 fix | [Reliability best practices](https://docs.aws.amazon.com/eks/latest/best-practices/reliability.html) |
| 19 | 9.3 — Backup Strategy 🟡 | Install Velero and VolumeSnapshot CRD; define RTO/RPO; schedule backup validation drills | [Reliability best practices](https://docs.aws.amazon.com/eks/latest/best-practices/reliability.html) |
| 20 | 10.1 — Add-on Lifecycle 🟡 | Adopt coredns as EKS managed add-on; install eks-node-monitoring-agent | [Managed add-ons](https://docs.aws.amazon.com/eks/latest/userguide/managing-add-ons.html) |
| 21 | 10.3 — Cluster Insights Coverage 🟡 | Install eks-node-monitoring-agent for enhanced EC2 node insights; track Karpenter Helm release cadence | [Node health & auto-repair](https://docs.aws.amazon.com/eks/latest/userguide/node-health.html) |

---

### Quick Wins — Under 1 Hour Each

| # | Finding | Action | Effort | Impact | References |
|---|---------|--------|--------|--------|------------|
| 1 | 3.4 — PSA Labels 🔴 | `kubectl label ns kube-system pod-security.kubernetes.io/warn=baseline` (repeat for each ns) | 10 min | Immediate audit visibility into pod security violations | [Pod Security Standards](https://docs.aws.amazon.com/eks/latest/best-practices/pod-security.html) |
| 2 | 4.1 — Enable Missing Log Types 🟡 | `aws eks update-cluster-config` to enable controllerManager + scheduler logs | 5 min | Complete control plane audit surface | [Control plane logging](https://docs.aws.amazon.com/eks/latest/userguide/control-plane-logs.html) |
| 3 | 8.2 — Pin nginx:latest 🔴 | Edit singleton-app Deployment: `image: nginx:1.27.0` | 5 min | Deterministic, rollback-safe image | [Reliability best practices](https://docs.aws.amazon.com/eks/latest/best-practices/reliability.html) |
| 4 | 5.4 — Create LimitRange 🟡 | Apply a LimitRange manifest to default namespace with sensible CPU/memory defaults | 15 min | Prevents unbounded pod resource consumption | [Reliability best practices](https://docs.aws.amazon.com/eks/latest/best-practices/reliability.html) |
| 5 | 6.3 — Enable Network Policy Controller 🟡 | `kubectl patch ds aws-node -n kube-system --type merge -p '{"spec":{"template":{"spec":{"containers":[{"name":"aws-node","env":[{"name":"ENABLE_NETWORK_POLICY","value":"true"}]}]}}}}'` | 10 min | Activates NetworkPolicy enforcement — prepares for policies to have effect | [Networking best practices](https://docs.aws.amazon.com/eks/latest/best-practices/networking.html) |
| 6 | 8.1 — Fix inflate terminationGracePeriodSeconds 🟡 | Patch inflate Deployment: set `terminationGracePeriodSeconds: 30` | 5 min | Prevents dropped requests during pod termination | [Reliability best practices](https://docs.aws.amazon.com/eks/latest/best-practices/reliability.html) |

---

## Items to Investigate Manually

All items below were rated UNKNOWN or have process-dependent aspects that cannot be detected from cluster state alone.

**9.1 — Operational Runbooks**
- Do you have documented runbooks for: node NotReady, Karpenter controller crash, IP exhaustion, DNS failures?
- Are runbooks linked from alert definitions?
- Who owns the Karpenter crash loop (38 hours without remediation) — is there an on-call process?

**9.2 — On-Call Rotation**
- Is there a formal on-call rotation for this cluster?
- What is the escalation path when on-call cannot resolve within 30 minutes?
- What AWS Support plan is active on this account?

**9.3 — Disaster Recovery**
- Has a restore from backup ever been tested?
- Are etcd snapshots or cluster configuration backups validated periodically?

**7.1 — Karpenter EC2NodeClass Subnet Issue**
- What does `kubectl describe ec2nodeclass default` show for the SubnetsReady condition?
- Are the Karpenter subnet tags (`karpenter.sh/discovery: ex-karpenter-apex`) present on the correct subnets?

**6.1 — Subnet Sharing**
- Are the cluster subnets shared with other workloads or accounts? (Affects available IP headroom calculation)

---

## AWS Reference Links

### Cluster Lifecycle & Upgrades
- [EKS Version Calendar](https://docs.aws.amazon.com/eks/latest/userguide/kubernetes-versions.html)
- [Upgrade Cluster](https://docs.aws.amazon.com/eks/latest/userguide/update-cluster.html)
- [Upgrade Best Practices](https://docs.aws.amazon.com/eks/latest/best-practices/cluster-upgrades.html)
- [Platform Versions](https://docs.aws.amazon.com/eks/latest/userguide/platform-versions.html)

### Infrastructure as Code & GitOps
- [EKS Best Practices Guide](https://docs.aws.amazon.com/eks/latest/best-practices/)
- [EKS User Guide](https://docs.aws.amazon.com/eks/latest/userguide/)

### Access & Identity
- [IRSA](https://docs.aws.amazon.com/eks/latest/userguide/iam-roles-for-service-accounts.html)
- [EKS Pod Identity](https://docs.aws.amazon.com/eks/latest/userguide/pod-identities.html)
- [Access Entries](https://docs.aws.amazon.com/eks/latest/userguide/access-entries.html)
- [Grant Kubernetes Access](https://docs.aws.amazon.com/eks/latest/userguide/grant-k8s-access.html)
- [RBAC Hardening](https://docs.aws.amazon.com/eks/latest/userguide/rbac-hardening.html)
- [API Server Endpoint](https://docs.aws.amazon.com/eks/latest/userguide/cluster-endpoint.html)
- [Security Best Practices](https://docs.aws.amazon.com/eks/latest/best-practices/security.html)
- [Pod Security Standards](https://docs.aws.amazon.com/eks/latest/best-practices/pod-security.html)

### Observability
- [Control Plane Logging](https://docs.aws.amazon.com/eks/latest/userguide/control-plane-logs.html)
- [Observability Overview](https://docs.aws.amazon.com/eks/latest/userguide/eks-observe.html)

### Workload Configuration
- [EBS CSI Driver](https://docs.aws.amazon.com/eks/latest/userguide/ebs-csi.html)
- [Reliability Best Practices](https://docs.aws.amazon.com/eks/latest/best-practices/reliability.html)

### Networking
- [VPC CNI](https://docs.aws.amazon.com/eks/latest/userguide/managing-vpc-cni.html)
- [Prefix Delegation](https://docs.aws.amazon.com/eks/latest/userguide/cni-increase-ip-addresses.html)
- [CoreDNS Management](https://docs.aws.amazon.com/eks/latest/userguide/managing-coredns.html)
- [Networking Best Practices](https://docs.aws.amazon.com/eks/latest/best-practices/networking.html)

### Autoscaling
- [Karpenter Best Practices](https://docs.aws.amazon.com/eks/latest/best-practices/karpenter.html)
- [Scalability Best Practices](https://docs.aws.amazon.com/eks/latest/best-practices/scalability.html)
- [Cost Optimization](https://docs.aws.amazon.com/eks/latest/best-practices/cost-opt.html)

### Add-on Management
- [Managing Add-ons](https://docs.aws.amazon.com/eks/latest/userguide/managing-add-ons.html)
- [Node Health & Auto-Repair](https://docs.aws.amazon.com/eks/latest/userguide/node-health.html)

---

*This report was generated by a Claude Code skill provided as sample code for educational and demonstration purposes only. Findings should be reviewed and validated before acting on them. See the project's README and LICENSE for full terms.*
