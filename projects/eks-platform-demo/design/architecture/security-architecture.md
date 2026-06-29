# Security Architecture
## Project: eks-platform-demo

---

## 1. Overview

Security is a first-class concern for eks-platform-demo. Three overlapping security frameworks govern this platform: PCI-DSS compliance requirements, AWS EKS security best practices, and internal data classification policies for Internal-tier data. The security architecture implements defense-in-depth across four layers: identity and access management (Pod Identity), workload isolation (PSA + Kyverno), network segmentation (NetworkPolicy), and secrets management (ESO).

All security controls operate in audit mode initially, generating evidence of compliance violations without blocking workloads. This approach allows the platform to measure the baseline compliance state, communicate with tenant teams about required remediations, and transition to enforcement mode on a controlled schedule.

---

## 2. Identity and Access Management — Pod Identity

Pod Identity (EKS Pod Identity, not IRSA) is the IAM model for this platform. This choice is critical in the air-gapped context: IRSA requires an OIDC JWKS endpoint that EKS publishes to a public S3 URL by default. In an air-gapped environment, the OIDC discovery endpoint may not be reachable, or requires additional VPC endpoint configuration. Pod Identity's credential vending mechanism operates entirely via the EKS Pod Identity Agent DaemonSet and the STS regional VPC endpoint, both of which are available in the air-gapped configuration.

The Pod Identity flow vends short-lived credentials (1-hour TTL) to pods at runtime via a link-local IP address (169.254.170.23) served by the Pod Identity Agent DaemonSet running on each node. This eliminates the need to store long-lived credentials as Kubernetes Secrets.

```mermaid
sequenceDiagram
    participant Pod as Pod (ServiceAccount)
    participant IMDS as Instance Metadata\nService (IMDS)
    participant EKS as EKS Pod Identity\nAgent (DaemonSet)
    participant STS as AWS STS
    participant SM as Secrets Manager\n/ Parameter Store

    Pod->>EKS: Request credentials via\n169.254.170.23
    EKS->>STS: AssumeRoleForPodIdentity\n(cluster ARN + SA name)
    STS-->>EKS: Temporary credentials\n(1-hour TTL)
    EKS-->>Pod: AWS credentials
    Pod->>SM: GetSecretValue / GetParameter
    SM-->>Pod: Secret value (PCI-DSS encrypted)
    Note over Pod,SM: All traffic via VPC endpoints\n(no internet egress)
```

### IAM Role Design

Each service account that requires AWS API access has a dedicated IAM role following the naming convention `eks-<cluster>-<namespace>-<workload>`. Roles are scoped to the minimum required permissions using resource-level conditions where supported. No wildcard actions (`*`) or wildcard resources (`*`) are used in any role policy attached via Pod Identity.

Platform addon roles are managed by the platform team. Tenant team roles follow a template that the platform team provisions during tenant onboarding, granting access only to the tenant's dedicated Secrets Manager paths (`/eks-platform-demo/<team-name>/*`) and Parameter Store paths (`/eks-platform-demo/<team-name>/*`).

---

## 3. Pod Security Admission Levels

Kubernetes Pod Security Admission (PSA) is enabled at the cluster level with namespace-specific overrides. The separation of platform and tenant namespaces into different PSA levels reflects the practical reality that platform addons (especially those requiring host-level access like the CloudWatch Agent DaemonSet) cannot run under the restricted profile.

| Namespace Category | Namespaces | PSA Level | Rationale |
|-------------------|------------|-----------|-----------|
| Kubernetes system | kube-system | baseline | Node-level access required for system components |
| Platform addons | karpenter, aws-load-balancer-controller, kyverno, external-secrets, kubecost, monitoring | baseline | Addon controllers require pod privilege beyond restricted |
| GPU workloads | gpu-inference, gpu-training | restricted + runtime class exemptions | GPU drivers require device access; exempted per runtime class |
| Tenant workloads | team-alpha, team-beta, team-gamma, team-delta, team-epsilon | restricted | Maximum isolation for tenant applications |

The `restricted` PSA level enforces:
- No privileged containers
- No host namespace access (hostNetwork, hostPID, hostIPC)
- No host path volume mounts
- Non-root user required (runAsNonRoot: true)
- Read-only root filesystem required
- Drop ALL capabilities; add back only specific required capabilities
- Seccomp profile required (RuntimeDefault or Localhost)

GPU workloads in the `gpu-inference` and `gpu-training` namespaces operate under the `restricted` profile with runtime class exemptions that permit the NVIDIA device plugin and Neuron device plugin to run with the necessary host device access, scoped only to pods using the `nvidia` or `neuron` RuntimeClass.

---

## 4. Kyverno Policy Inventory — PCI-DSS Audit Mode

Kyverno v1.18.1 enforces the following ClusterPolicies in audit mode. Each policy generates a `PolicyReport` resource that serves as continuous compliance evidence for PCI-DSS auditors. The `audit` enforcement action logs violations to the PolicyReport without blocking admission — this is the initial state. Policies will transition to `Enforce` after a remediation period has elapsed and baseline compliance rates exceed 95%.

The policies are organized into the PCI-DSS control domains they satisfy:

**Image Provenance (PCI-DSS Requirement 6.3.3)**

Every container image must originate from the centralized private ECR. Images from Docker Hub, quay.io, gcr.io, ghcr.io, or any other public registry are violations. The policy checks the image registry prefix against the allowed ECR account and region.

**Image Integrity (PCI-DSS Requirement 6.3.3)**

All images must reference a content-addressable digest rather than a mutable tag. Tags like `latest`, `stable`, or semantic version strings without a digest suffix (e.g., `v1.2.3` without `@sha256:...`) are violations. This prevents tag mutation attacks where a tag is reassigned to a different image between build and deployment.

**Resource Limits (PCI-DSS Requirement 6.2)**

Every container must declare CPU and memory limits. Unlimited resource consumption can impact availability of co-located workloads, violating the PCI-DSS availability control. This policy pairs with LimitRange resources (auto-provisioned by Kyverno generate) to set defaults for teams that have not yet set explicit limits.

**Read-Only Root Filesystem (PCI-DSS Requirement 7.2)**

All containers must set `readOnlyRootFilesystem: true`. Writable root filesystems allow processes to modify system binaries at runtime, a common post-exploitation technique. Applications requiring write access must use explicitly mounted volumes.

**No Privileged Containers (PCI-DSS Requirement 7.1)**

No container may run with `privileged: true`. Privileged containers have unrestricted host kernel access and can escape namespace isolation. Platform components requiring elevated access are exempt by namespace selector.

**No Host Network/PID (PCI-DSS Requirement 7.1)**

Pod specs may not set `hostNetwork: true` or `hostPID: true`. These configurations break network and process namespace isolation between pods and the host, enabling cross-tenant traffic sniffing and process inspection.

**Secrets from ESO Only (PCI-DSS Requirement 8.3)**

No Pod may reference a Kubernetes Secret directly as an environment variable source (envFrom.secretRef or env.valueFrom.secretKeyRef) unless that Secret is labeled `managed-by: external-secrets`. This enforces the ESO-only secrets model and prevents teams from creating unmanaged secrets with inline plaintext values.

| Policy Name | PCI-DSS Req | Enforcement | Violation Action |
|-------------|------------|-------------|-----------------|
| restrict-image-registries | 6.3.3 | Audit | PolicyReport entry |
| require-image-digest | 6.3.3 | Audit | PolicyReport entry |
| require-resource-limits | 6.2 | Audit | PolicyReport entry |
| require-readonly-rootfs | 7.2 | Audit | PolicyReport entry |
| disallow-privileged | 7.1 | Audit | PolicyReport entry |
| disallow-host-namespaces | 7.1 | Audit | PolicyReport entry |
| require-eso-secrets | 8.3 | Audit | PolicyReport entry |

---

## 5. External Secrets Operator Secret Sync Flow

ESO v2.7.0 provides the Kubernetes-native interface for synchronizing secrets from AWS Secrets Manager and AWS Parameter Store into Kubernetes Secrets. The ESO controller runs in the `external-secrets` namespace under a Pod Identity-bound service account. It authenticates to AWS services via the VPC endpoint for STS, with no internet path required.

The ESO architecture uses two abstraction layers: the `SecretStore` (or `ClusterSecretStore` for platform-wide secrets) defines the AWS backend connection, and the `ExternalSecret` defines the specific secret paths to synchronize and the refresh interval.

```mermaid
graph LR
    subgraph AWS["AWS Services"]
        SM[Secrets Manager]
        PS[Parameter Store]
        IAM[Pod Identity\nIAM Role]
    end
    subgraph K8s["Kubernetes"]
        ESO[ESO Controller\nplatform namespace]
        SS[SecretStore\nper team namespace]
        ES[ExternalSecret\nper application]
        Secret[K8s Secret\nmanaged by ESO]
    end
    subgraph App["Application"]
        Pod[Pod\nServiceAccount bound]
    end
    IAM -->|Grants ESO access| ESO
    ESO -->|Authenticates| SM
    ESO -->|Authenticates| PS
    SM -->|Sync values| ESO
    PS -->|Sync values| ESO
    ESO --> SS --> ES --> Secret --> Pod
```

Each tenant team has a dedicated `SecretStore` resource in their namespace, scoped to their IAM role and their secret path prefix (`/eks-platform-demo/<team-name>/`). This scoping ensures that a misconfigured `ExternalSecret` in team-alpha's namespace cannot inadvertently read secrets from team-beta's path. The ESO RBAC model enforces this: the `SecretStore` resource defines the IAM role, and the namespace-scoped RBAC ensures only that namespace's ESO `ExternalSecret` resources can reference that store.

Secrets are refreshed on a 1-hour interval by default, matching the Pod Identity credential TTL. For secrets requiring faster propagation (e.g., rotated database passwords), the refresh interval can be reduced to 5 minutes per `ExternalSecret` configuration.

---

## 6. Network Policy Tenant Isolation

Kubernetes NetworkPolicy resources enforce network segmentation between tenant namespaces. Kyverno generate rules automatically create a baseline NetworkPolicy set in every new `team-*` namespace, eliminating the risk of a tenant namespace being created without network isolation.

The baseline NetworkPolicy set per tenant namespace implements the following default rules:

```
Default-deny model per tenant namespace:

  ┌─────────────────────────────────────────────────────────────────┐
  │  team-alpha namespace                                           │
  │                                                                 │
  │  ┌──────────┐     ┌──────────┐     ┌──────────┐               │
  │  │ pod-A    │────▶│ pod-B    │     │ pod-C    │               │
  │  └──────────┘     └──────────┘     └──────────┘               │
  │        │               ▲                                        │
  │        │               │                                        │
  │        ▼               │                                        │
  │  ┌──────────────────────────────────────────────────────────┐  │
  │  │ Intra-namespace traffic: ALLOWED (same team namespace)   │  │
  │  └──────────────────────────────────────────────────────────┘  │
  │                                                                 │
  │  ┌──────────────────────────────────────────────────────────┐  │
  │  │ Cross-namespace traffic: DENIED by default               │  │
  │  │ Exception: ingress from aws-load-balancer-controller ns  │  │
  │  │ Exception: egress to kube-dns (CoreDNS port 53)          │  │
  │  │ Exception: egress to VPC endpoints via nodePort range    │  │
  │  └──────────────────────────────────────────────────────────┘  │
  └─────────────────────────────────────────────────────────────────┘

  ┌─────────────────────────────────────────────────────────────────┐
  │  team-beta namespace (separate isolation boundary)              │
  │                                                                 │
  │  team-alpha → team-beta: DENIED                                 │
  │  team-beta → team-alpha: DENIED                                 │
  └─────────────────────────────────────────────────────────────────┘
```

The three explicit exceptions are operational requirements: ALB health checks from the LBC controller namespace must reach application pods; DNS resolution must be available to all pods; and VPC endpoint communication for ECR image pulls, STS calls, and CloudWatch log shipping must egress to the VPC endpoint subnets.

---

## 7. ECR and Audit Logging

### ECR Enhanced Scanning

The centralized private ECR repository has Enhanced Scanning enabled via Amazon Inspector integration. Scans are triggered on image push and on new CVE database updates. Scan results are exposed via ECR scan findings and Inspector findings, both of which are forwarded to Security Hub for centralized alerting.

Images with CRITICAL severity CVEs generate an automated alert to the platform team's SNS topic. Images are not blocked from pull based on scan results in the current audit mode configuration — blocking will be enabled in the enforcement phase.

### EKS Control Plane Audit Logging

The EKS control plane API server audit log captures all Kubernetes API requests at the `RequestResponse` level. This level records the full request and response body for all API calls, providing the complete audit trail required by PCI-DSS. Log categories enabled: `api`, `audit`, `authenticator`, `controllerManager`, `scheduler`.

Audit logs flow to CloudWatch Logs under the log group `/aws/eks/eks-platform-demo/cluster`. Log retention is set to 365 days to meet PCI-DSS audit retention requirements. Log group encryption uses the cluster's KMS key.

CloudTrail organization trail captures all AWS API calls with management events and select data events (S3 object-level, Lambda invocation) enabled. EKS and ECR data events are specifically included to track image pulls and kubectl exec operations.
