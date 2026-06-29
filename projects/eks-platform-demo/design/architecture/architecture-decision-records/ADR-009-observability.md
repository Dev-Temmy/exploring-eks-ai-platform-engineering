# ADR-009: Observability Stack
## Status: Accepted

## Context

eks-platform-demo requires observability across three dimensions: metrics (cluster health, node utilization, pod performance), logs (application logs, control plane audit logs), and cost attribution (per-team, per-namespace cost visibility). The air-gapped environment is the dominant constraint: the observability backend must be reachable via VPC endpoints. Additionally, the platform runs in a single AWS account, making AWS-native services straightforward to integrate.

## Decision

CloudWatch with Container Insights is the metrics and logging backend. The CloudWatch Agent DaemonSet collects node and pod metrics; Fluent Bit DaemonSet ships container logs to CloudWatch Logs. Kubecost provides cost attribution layered on top of CloudWatch metrics.

## Alternatives Considered

| Stack | Pros | Cons |
|-------|------|------|
| CloudWatch + Container Insights | Native AWS integration; VPC endpoint available (cloudwatch.logs VPC endpoint); no additional infrastructure to manage; supports EKS control plane log ingestion directly; IAM-based access control for log group access | Less flexible query language than PromQL; no native trace collection (requires X-Ray or OpenTelemetry for tracing); Grafana dashboards require additional setup for CloudWatch data source |
| Prometheus + Grafana + Loki | Best-in-class metrics (PromQL); rich dashboard ecosystem; self-hosted for data sovereignty | Requires persistent storage (EBS for Prometheus TSDB, EFS or S3 for Loki); Prometheus remote write to external endpoints requires either VPC-hosted Prometheus or internet connectivity; self-hosted adds operational burden for the platform team; no native VPC endpoint (must host entire stack in-cluster with EBS storage) |
| Datadog | Full observability stack; excellent UX; distributed tracing included | External SaaS — requires internet connectivity for the Datadog Agent to reach api.datadoghq.com; incompatible with air-gapped environment; significant per-node cost |

## Rationale

The air-gapped environment eliminates external SaaS observability (Datadog, New Relic, Grafana Cloud) and makes self-hosted Prometheus the primary alternative to CloudWatch. However, self-hosted Prometheus requires persistent storage (EBS for TSDB), high-availability Prometheus deployment (Thanos or Cortex for multi-cluster), and additional operational complexity — all without a VPC endpoint to simplify egress.

CloudWatch's VPC endpoint (com.amazonaws.region.logs and com.amazonaws.region.monitoring) enables all CloudWatch communications to flow within the VPC without internet traversal. Container Insights provides pre-built dashboards for EKS cluster health, node metrics, and pod-level performance. The platform team does not need to build and maintain Grafana dashboards for baseline cluster observability.

Kubecost is deployed as a separate component for cost attribution because CloudWatch does not provide namespace-level cost allocation. Kubecost's cloud billing integration (using Pod Identity to access Cost and Usage Reports in S3) provides per-team, per-namespace cost dashboards that satisfy the cost attribution requirement without requiring external connectivity.

## Consequences

**Positive:**
- Zero additional infrastructure for metrics/logging — CloudWatch is fully managed
- VPC endpoint support satisfies air-gapped requirement
- Native EKS control plane log integration (API server audit logs, controller manager, scheduler)
- IAM-based log group access control satisfies PCI-DSS audit log access requirements
- Container Insights provides pre-built EKS health dashboards

**Negative/Risks:**
- CloudWatch Logs cost can be significant at high log volumes; Fluent Bit log filtering rules must be configured to reduce noise
- CloudWatch Metrics does not support native PromQL; teams accustomed to Prometheus will need to adapt to CloudWatch Metrics Insights query syntax
- Distributed tracing requires additional integration (AWS X-Ray or OpenTelemetry Collector) — not in scope for initial deployment

## Research Sources
- https://docs.aws.amazon.com/AmazonCloudWatch/latest/monitoring/ContainerInsights.html
- https://aws.github.io/aws-eks-best-practices/reliability/docs/application/
- https://www.kubecost.com/kubernetes-cost-optimization/eks-cost-monitoring/
