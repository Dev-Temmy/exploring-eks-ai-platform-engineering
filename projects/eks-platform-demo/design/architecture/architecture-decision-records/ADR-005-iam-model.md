# ADR-005: IAM Authentication Model for Pods
## Status: Accepted

## Context

Pods in eks-platform-demo require AWS API access for multiple purposes: ESO reads from Secrets Manager and Parameter Store, the CloudWatch Agent ships metrics and logs, Karpenter creates and terminates EC2 instances, LBC creates ALB resources, and tenant workloads may require access to S3, DynamoDB, or other AWS services. The IAM model must satisfy PCI-DSS least-privilege requirements and operate in an air-gapped environment where public OIDC endpoints may not be reachable.

## Decision

EKS Pod Identity is the IAM model for all service accounts requiring AWS API access. Pod Identity replaces IRSA (IAM Roles for Service Accounts) for new service account bindings. IRSA will not be used for new workloads.

## Alternatives Considered

| Model | Pros | Cons |
|-------|------|------|
| EKS Pod Identity | No OIDC JWKS public endpoint required; credentials vended via link-local DaemonSet (works in air-gapped); shorter rotation TTL (1 hour); native support in EKS 1.24+; simpler IAM trust policy (no OIDC thumbprint management) | Requires EKS Pod Identity Agent DaemonSet running on all nodes; not supported on Fargate (not applicable here) |
| IRSA (IAM Roles for Service Accounts) | Widely documented; broad community support; works on all EKS versions | OIDC JWKS endpoint published to public S3 URL by default — in air-gapped environment, this endpoint may not be reachable by IAM for token validation; requires OIDC provider thumbprint rotation; trust policy complexity increases with many service accounts |
| Node Instance Profile | Simple configuration; no per-pod role setup | Grants all pods on a node the same IAM permissions — violates PCI-DSS least-privilege (Requirement 7); cannot isolate tenant team permissions; eliminates auditability of which workload made which API call |

## Rationale

The air-gapped constraint is the decisive factor. IRSA's OIDC provider publishes its JWKS document to a public S3 URL that IAM uses to validate JWT tokens. In an air-gapped VPC-endpoint-only environment, IAM's validation path for OIDC tokens may traverse the public internet — either IAM makes the JWKS fetch itself (from AWS's infrastructure, which may work) or the EKS cluster must publish the JWKS endpoint accessibly (which requires public S3 or additional VPC endpoint configuration).

Pod Identity eliminates this concern entirely: the EKS Pod Identity Agent on each node communicates with the EKS service via the EKS API VPC endpoint. The STS AssumeRoleForPodIdentity call uses the STS regional VPC endpoint. No public endpoints are involved in the credential vending chain.

Node Instance Profile is categorically excluded by PCI-DSS Requirement 7 (restrict access to system components): all pods on a node sharing an IAM profile cannot satisfy least-privilege access controls when different tenant workloads coexist on the same node.

## Consequences

**Positive:**
- Full air-gapped compatibility — all credential vending uses VPC endpoints (EKS API, STS)
- Per-workload IAM isolation satisfying PCI-DSS Requirement 7 least-privilege
- Simpler IAM trust policy than IRSA (no OIDC thumbprint management)
- 1-hour credential TTL reduces blast radius of credential exposure
- Native EKS console integration shows Pod Identity associations per cluster

**Negative/Risks:**
- EKS Pod Identity Agent DaemonSet must be running on all nodes before any Pod Identity-dependent workloads start; bootstrapping order must be managed
- Pod Identity Agent image must be available in private ECR for air-gapped operation
- Operators familiar with IRSA require training on Pod Identity association management

## Research Sources
- https://docs.aws.amazon.com/eks/latest/userguide/pod-identities.html
- https://aws.github.io/aws-eks-best-practices/security/docs/iam/
- https://docs.aws.amazon.com/eks/latest/userguide/pod-id-agent-setup.html
