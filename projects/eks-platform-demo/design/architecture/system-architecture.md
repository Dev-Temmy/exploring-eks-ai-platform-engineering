# System Architecture
## Project: eks-platform-demo

---

## 1. Executive Summary

The eks-platform-demo platform is a production-grade, multi-tenant EKS infrastructure designed to serve five tenant teams from a single platform team. The architecture is optimized for three non-negotiable constraints: PCI-DSS compliance, air-gapped network operation, and 99.99% availability. These constraints shape every major technical decision — from the choice of CloudWatch over self-hosted Prometheus (air-gap compatibility), to Pod Identity over IRSA (no OIDC JWKS endpoint required in air-gapped environments), to blue-green cluster upgrades over in-place rolling (zero-downtime maintenance).

The platform runs EKS 1.36 across a primary region (us-east-1) and two warm standby regions (us-west-2, eu-west-1), with Route 53 health-based routing for failover. All compute is Graviton (ARM64) for cost efficiency, with dedicated GPU NodePools for ML inference and training workloads. Karpenter v1.13.0 provisions compute dynamically across five NodePool categories, enabling bin-packing efficiency for event-driven traffic while maintaining dedicated capacity for GPU workloads.

Tenant isolation is implemented through soft multi-tenancy: namespaces, RBAC, network policies, and Kyverno policy enforcement. Kyverno's generate rules automate tenant namespace provisioning — creating RBAC, network policies, resource quotas, and limit ranges in a single admission-time operation.

---

## 2. Requirements Recap

| Dimension | Specification |
|-----------|--------------|
| EKS Version | 1.36 (standard support until Aug 2027) |
| Environments | dev + staging |
| Team Model | 1 platform team, 5 tenant teams |
| Account Model | Single AWS account |
| Cluster Topology | Primary + 2 warm standby regions |
| Compute | Karpenter v1.13.0, Graviton ARM64 |
| GPU Workloads | Inference (G5/Inf2) + Training (P4d/G5) |
| VPC CNI Mode | Prefix Delegation |
| Ingress | ALB via LBC v3.4.0 |
| IAM Model | Pod Identity |
| Pod Security | PSA restricted (tenants) / baseline (platform) |
| Policy Engine | Kyverno v1.18.1 |
| Secrets | ESO v2.7.0 → Secrets Manager + Parameter Store |
| Observability | CloudWatch + Container Insights |
| Addon Management | Terraform two-phase apply |
| Upgrade Strategy | Blue-green |
| Registry | Centralized private ECR |
| Air-Gapped | Yes — VPC endpoints + private ECR |
| Compliance | PCI-DSS audit mode |
| Data Classification | Internal |
| Multi-tenancy | Soft (namespaces + RBAC + network policies) |
| Tenant Onboarding | Automated via Kyverno generate |
| Cost Attribution | Kubecost |
| DR Strategy | Pilot light warm standby |
| Availability Target | 99.99% |
| Backup | Prod hourly/30d, non-prod daily/7d |
| Workload Types | Web, batch, GPU/ML |
| Pod Count | ~100, event-driven |
| Stateful | Databases on K8s + EBS + EFS/FSx |

---

## 3. Cluster Topology

The platform deploys three EKS clusters across three AWS regions. The primary cluster in us-east-1 handles all live traffic. Two warm standby clusters — one in us-west-2 and one in eu-west-1 — run reduced capacity with core infrastructure provisioned but tenant workloads scaled to minimum replicas. Route 53 health checks monitor the primary cluster's ALB endpoints and automatically shift traffic to a standby region if health checks fail for more than 30 seconds.

This pilot-light warm standby topology supports the 99.99% availability target by enabling sub-minute failover for regional events, while avoiding the cost of full active-active replication. The two standby regions provide geographic redundancy — if both us-east-1 and us-west-2 experience simultaneous outages (extremely rare), eu-west-1 remains available.

```mermaid
graph TB
    subgraph Primary["Primary Region (us-east-1)"]
        EKS1[EKS 1.36 Cluster\neks-platform-demo-primary]
        subgraph NodePools1["NodePools"]
            NP1[default\nc7g/m7g Spot]
            NP2[batch\nc7g/r7g Spot]
            NP3[gpu-inference\ng5/inf2 On-Demand]
            NP4[gpu-training\np4d/g5 On-Demand+Spot]
            NP5[platform\nm7g On-Demand]
        end
    end
    subgraph DR1["Warm Standby 1 (us-west-2)"]
        EKS2[EKS 1.36 Cluster\neks-platform-demo-dr1]
    end
    subgraph DR2["Warm Standby 2 (eu-west-1)"]
        EKS3[EKS 1.36 Cluster\neks-platform-demo-dr2]
    end
    R53[Route 53\nHealth-Based Routing]
    R53 --> EKS1
    R53 -.->|Failover| EKS2
    R53 -.->|Failover| EKS3
    ECR[Centralized ECR\nPrivate Registry] --> EKS1
    ECR --> EKS2
    ECR --> EKS3
```

---

## 4. VPC and Networking Layout

Each cluster VPC spans three Availability Zones with a /16 CIDR block. Prefix Delegation mode for the VPC CNI assigns a /28 IPv4 prefix per ENI slot rather than individual secondary IP addresses, dramatically increasing pod density per node — a c7g.xlarge with 4 ENIs and 14 IP slots per ENI can host 14 × 4 = 56 pods in secondary IP mode, but with Prefix Delegation assigns /28 blocks yielding 224 addressable pod IPs before IP exhaustion.

Public subnets host only NAT Gateways and Application Load Balancers. Worker nodes reside exclusively in private subnets and communicate with AWS services via VPC endpoints — no internet routing path exists for node traffic. This air-gapped configuration satisfies PCI-DSS network segmentation requirements and eliminates the attack surface of outbound internet access from workloads.

```mermaid
graph TB
    subgraph VPC["VPC (10.0.0.0/16) — Prefix Delegation enabled"]
        subgraph AZ1["Availability Zone A"]
            PUB1[Public Subnet\n10.0.1.0/24\nNAT Gateway]
            PRIV1[Private Subnet\n10.0.10.0/22\nWorker Nodes]
        end
        subgraph AZ2["Availability Zone B"]
            PUB2[Public Subnet\n10.0.2.0/24\nNAT Gateway]
            PRIV2[Private Subnet\n10.0.14.0/22\nWorker Nodes]
        end
        subgraph AZ3["Availability Zone C"]
            PUB3[Public Subnet\n10.0.3.0/24\nNAT Gateway]
            PRIV3[Private Subnet\n10.0.18.0/22\nWorker Nodes]
        end
        subgraph Endpoints["VPC Endpoints (Air-gapped)"]
            EP1[ECR API + DKR]
            EP2[S3 Gateway]
            EP3[STS / IAM]
            EP4[CloudWatch Logs]
            EP5[SSM]
            EP6[EKS API]
        end
        ALB[Application Load Balancer\nvia LBC v3.4.0]
    end
    Internet[Internet] --> ALB
    PUB1 --> PRIV1
    PUB2 --> PRIV2
    PUB3 --> PRIV3
    PRIV1 & PRIV2 & PRIV3 --> Endpoints
```

The private subnet /22 blocks allocate 1,024 IP addresses per AZ. With Prefix Delegation, each /28 prefix provides 16 pod IPs; a single /22 subnet can theoretically support over 60 /28 prefix assignments while leaving capacity for node primary IPs. At the expected ~100 pod count, IP exhaustion is not a near-term concern.

---

## 5. Addon Architecture

Platform addons are deployed in two ordered phases via Terraform. Phase 1 installs core networking and storage addons before any worker nodes are provisioned — this is critical because the VPC CNI must be configured for Prefix Delegation before nodes join the cluster. Phase 2 deploys workload-layer addons that depend on running compute: Karpenter (needs nodes to schedule its own controller), LBC (needs Karpenter nodes), Kyverno (needs nodes to run admission webhooks), and so on.

The two-phase ordering prevents the admission webhook ordering problem: if Kyverno's admission webhook registers before its pod is running, all subsequent pod creation attempts (including Kyverno's own pod) will be blocked by the unavailable webhook endpoint. Phase 1 does not include any admission webhook controllers; Phase 2 deploys webhooks only after Phase 1 workloads are confirmed healthy.

```mermaid
graph LR
    subgraph Phase1["Phase 1 Addons (before compute)"]
        VPC_CNI[VPC CNI\nPrefix Delegation]
        CoreDNS[CoreDNS]
        KubeProxy[Kube-Proxy]
        EBS_CSI[EBS CSI Driver]
        EFS_CSI[EFS CSI Driver]
    end
    subgraph Phase2["Phase 2 Addons (after compute ready)"]
        Karpenter[Karpenter v1.13.0]
        LBC[LBC v3.4.0\nALB Ingress]
        Kyverno[Kyverno v1.18.1\nPolicy Engine]
        ESO[ESO v2.7.0\nSecret Sync]
        Kubecost[Kubecost\nCost Attribution]
        ContainerInsights[Container Insights\nCloudWatch]
    end
    subgraph Storage["Storage Layer"]
        EBS[EBS gp3\nStateful DBs]
        EFS[EFS\nShared Storage]
    end
    Phase1 --> Phase2
    EBS_CSI --> EBS
    EFS_CSI --> EFS
    Karpenter -->|Provision NodePools| Nodes[Worker Nodes\nGraviton arm64]
    LBC -->|Provision ALBs| ALB_AWS[AWS ALB]
    Kyverno -->|Enforce Policies| Tenants[Tenant Namespaces]
    ESO -->|Sync Secrets| SM[Secrets Manager\nParameter Store]
```

---

## 6. NodePool Specifications

Karpenter manages five NodePool categories, each with distinct instance type families, capacity types, and workload targeting. All NodePools use Graviton (ARM64) instance types. GPU NodePools include appropriate NVIDIA or AWS Neuron device plugin node selectors to ensure GPU pods schedule only on nodes with accelerator support.

| NodePool | Instance Types | Capacity | Workload |
|----------|---------------|---------|---------|
| default | c7g.large, c7g.xlarge, m7g.large, m7g.xlarge | Spot | Web services, APIs |
| batch | c7g.2xlarge, c7g.4xlarge, r7g.2xlarge, r7g.4xlarge | Spot | Batch jobs, data processing |
| gpu-inference | g5.xlarge, g5.2xlarge, inf2.xlarge | On-Demand | ML inference workloads |
| gpu-training | p4d.24xlarge, g5.12xlarge, g5.48xlarge | On-Demand + Spot | ML training runs |
| platform | m7g.large, m7g.xlarge | On-Demand | Karpenter, LBC, Kyverno, ESO, Kubecost |

The platform NodePool uses On-Demand exclusively because platform components must remain stable during Spot interruption events that may simultaneously affect the default and batch pools. GPU inference is On-Demand because inference endpoints are latency-sensitive and cannot tolerate interruption-driven cold starts. GPU training uses a mix of On-Demand (for guaranteed capacity on critical runs) and Spot (for cost optimization on fault-tolerant training jobs that use checkpointing).

Karpenter's consolidation policy is enabled for the default and batch pools, allowing bin-packing to reduce idle node count during off-peak periods. The gpu-inference pool disables consolidation to maintain warm GPU capacity for low-latency inference serving.

---

## 7. Addon Versions

All addon versions are pinned in Terraform to prevent uncontrolled upgrades. Version selections are based on compatibility with EKS 1.36 and availability as multi-arch (linux/arm64) images.

| Addon | Version | Deployment Method |
|-------|---------|-------------------|
| VPC CNI | v1.19.x (EKS managed) | EKS Managed Addon |
| CoreDNS | v1.11.x (EKS managed) | EKS Managed Addon |
| Kube-Proxy | v1.36.x (EKS managed) | EKS Managed Addon |
| EBS CSI Driver | v1.41.x (EKS managed) | EKS Managed Addon |
| EFS CSI Driver | v2.1.x (EKS managed) | EKS Managed Addon |
| Karpenter | v1.13.0 | Helm (self-managed) |
| AWS LBC | v3.4.0 | Helm (self-managed) |
| Kyverno | v1.18.1 | Helm (self-managed) |
| External Secrets Operator | v2.7.0 | Helm (self-managed) |
| Kubecost | v2.x (latest stable) | Helm (self-managed) |
| CloudWatch Agent (Container Insights) | v1.3.x | DaemonSet via Terraform |

EKS managed addons (VPC CNI, CoreDNS, Kube-Proxy, EBS CSI, EFS CSI) benefit from AWS-managed version compatibility validation. Self-managed addons (Karpenter, LBC, Kyverno, ESO, Kubecost) are pinned to specific Helm chart versions in Terraform to enable controlled upgrades via pull requests with plan/apply review.

---

## 8. Integration Points

### CI/CD to Cluster

The build pipeline produces container images and pushes them to the centralized private ECR. Kyverno's image registry policy enforces that all pods must pull from this registry exclusively — any attempt to use a public registry (Docker Hub, quay.io, ghcr.io) is blocked by policy admission control. The ECR Enhanced Scanning integration with Amazon Inspector scans images on push; images with critical or high CVEs are tagged but not blocked (audit mode), with automated alerts routed to the platform team.

### CloudWatch Observability Integration

The CloudWatch Agent DaemonSet (Container Insights mode) collects node-level metrics (CPU, memory, disk, network) and pod-level metrics (per-namespace, per-workload). The Fluent Bit DaemonSet ships container logs from all nodes to CloudWatch Logs log groups organized by cluster, namespace, and workload. All CloudWatch communications traverse the CloudWatch Logs VPC endpoint, satisfying the air-gapped requirement.

### Kubecost Cost Attribution

Kubecost runs in the platform namespace and scrapes Kubernetes metrics to attribute AWS cost to namespaces, labels, and workloads. It uses the Kubecost cloud billing integration to correlate EC2 and EBS costs. Each tenant team has a namespace with the `team=<name>` label, enabling per-team cost reporting. Kubecost data is exported to S3 for long-term trend analysis.

---

## 9. Air-Gapped Customization Requirements

Operating without internet egress requires explicit attention to the following before cluster provisioning:

All Helm chart OCI artifacts and dependencies must be mirrored to the private ECR OCI repository or a private S3-backed Helm repository before the Terraform apply. The Terraform Helm provider must be configured with a registry mirror pointing to the private ECR.

The Karpenter EC2NodeClass must reference an AMI selector that uses private AMI copies — the public EKS optimized AMIs are not accessible from VPC-endpoint-only nodes at bootstrap time (userdata scripts may attempt to reach public SSM or EC2 metadata endpoints). A custom AMI build pipeline should produce arm64 EKS-optimized AMIs that are stored in the account's private AMI catalog.

The EKS Pod Identity Agent DaemonSet image must be pulled from the private ECR mirror. The bootstrap configuration must ensure this DaemonSet is pulled before any Pod Identity-dependent workloads start.

---

## 10. PCI-DSS Compliance Requirements

The following controls are implemented to support PCI-DSS audit mode:

The EKS control plane API server audit log is enabled at the `RequestResponse` level for all API groups. These logs flow to CloudWatch Logs with a 365-day retention policy. CloudTrail organization trail captures all AWS API calls with data events enabled for EKS and ECR.

All EBS volumes use gp3 with AES-256 encryption via AWS managed keys (or customer managed keys for cardholder data paths). EFS file systems use AWS managed encryption at rest. Secrets Manager secrets use customer-managed KMS keys with automatic rotation enabled.

Kyverno policies in audit mode generate `PolicyReport` resources that serve as continuous compliance evidence. These reports are exported to S3 for archival. A Kyverno ClusterPolicy exists for each PCI-DSS relevant control (see security-architecture.md for the full policy list).

Network segmentation between tenant namespaces is enforced via Kubernetes NetworkPolicy resources, automatically provisioned by Kyverno generate rules on namespace creation. No cross-tenant pod-to-pod traffic is permitted unless explicitly allowed by a NetworkPolicy in the receiving namespace.
