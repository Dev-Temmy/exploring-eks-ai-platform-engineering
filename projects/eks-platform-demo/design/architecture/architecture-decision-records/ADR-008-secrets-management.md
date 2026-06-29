# ADR-008: Secrets Management Strategy
## Status: Accepted

## Context

eks-platform-demo must manage application secrets (database passwords, API keys, TLS certificates) in a way that satisfies PCI-DSS Requirement 8.3 (secure individual authentication factors). Secrets must be encrypted at rest, rotatable without application restart, auditable (who accessed what secret and when), and accessible to pods without long-lived credentials stored in Kubernetes Secrets as plaintext base64. The air-gapped environment constrains which secret backends are accessible.

## Decision

External Secrets Operator (ESO) v2.7.0 is the secrets management layer. ESO synchronizes secrets from AWS Secrets Manager and AWS Parameter Store into Kubernetes Secrets, which are then consumed by pods through volume mounts. Inline environment variable secrets (`env.value` or unmanaged `envFrom.secretRef`) are prohibited by Kyverno policy.

## Alternatives Considered

| Approach | Pros | Cons |
|----------|------|------|
| ESO v2.7.0 | Kubernetes-native CRD model; supports Secrets Manager and Parameter Store (both have VPC endpoints); automatic secret rotation sync; namespace-scoped SecretStore for tenant isolation; arm64 image available | Secrets are materialized as Kubernetes Secret objects (base64 encoded, not encrypted at rest unless etcd encryption is enabled); requires etcd encryption configuration for full PCI-DSS compliance |
| Secrets Store CSI Driver | Secrets mounted as volumes (not materialized as K8s Secrets by default); supports AWS provider | More complex pod configuration (requires volume mounts vs. env vars); pod must be restarted to pick up rotated secrets unless auto-rotation is configured; CSI driver requires DaemonSet |
| AWS Secrets Manager Agent | Sidecar approach; secrets never enter Kubernetes API | Every pod requires a sidecar container (doubles pod count for resource accounting); sidecar must be injected — requires mutating webhook or manual configuration per pod; complex operational model |

## Rationale

ESO is selected because its CRD model (`SecretStore`, `ExternalSecret`) maps naturally to the multi-tenant namespace model. Each tenant team has a `SecretStore` scoped to their namespace and IAM role, preventing one team's `ExternalSecret` from reading another team's secret paths. The `ExternalSecret` refresh interval (1 hour by default, configurable to 5 minutes) ensures rotated secrets are picked up promptly.

The concern about Kubernetes Secrets being base64-encoded (not encrypted) is mitigated by enabling EKS etcd encryption using a KMS key. With etcd encryption enabled, all Kubernetes Secrets are encrypted at rest using KMS-managed keys before being stored in etcd, satisfying PCI-DSS encryption at rest requirements.

Secrets Store CSI Driver's sidecar model adds operational complexity without significant security advantage over ESO + etcd encryption. The AWS Secrets Manager Agent sidecar approach is rejected for the same reason — it adds per-pod complexity that ESO's centralized controller model avoids.

## Consequences

**Positive:**
- Single ESO controller manages secret sync for all tenant namespaces
- Namespace-scoped SecretStore enforces tenant isolation for secret access
- Secrets Manager automatic rotation works with ESO's refresh mechanism
- ESO VPC endpoints (STS + Secrets Manager + Parameter Store) all available in air-gapped environment
- Kyverno policy enforces ESO-only secrets model across the cluster

**Negative/Risks:**
- Etcd encryption must be enabled on the EKS cluster to fully encrypt Kubernetes Secrets at rest (PCI-DSS requirement)
- ESO refresh interval creates a window between secret rotation in Secrets Manager and pickup by ESO; configure 5-minute refresh for critical secrets
- ESO controller is a centralized component — HA deployment (2+ replicas) required in platform NodePool

## Research Sources
- https://external-secrets.io/latest/introduction/overview/
- https://aws.github.io/aws-eks-best-practices/security/docs/data/
- https://docs.aws.amazon.com/secretsmanager/latest/userguide/vpc-endpoint-overview.html
