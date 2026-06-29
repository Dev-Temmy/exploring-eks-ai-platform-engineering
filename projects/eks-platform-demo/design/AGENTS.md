<!-- eks-platform-demo Design Handoff for eks-build -->
<agent name="eks-build">
  <required-reading>
    <file path="architecture/system-architecture.md" purpose="Cluster architecture, NodePools, networking, addon list with versions" />
    <file path="architecture/security-architecture.md" purpose="Pod Identity flows, PSA levels, Kyverno policies, ESO config" />
  </required-reading>
  <optional-reading>
    <file path="architecture/architecture-decision-records/" purpose="ADRs for all technology choices" />
    <file path="appendices/architecture-integration-validation.md" purpose="Validation results and service limit analysis" />
  </optional-reading>
  <design-decisions>
    <decision key="pattern" value="1" />
    <decision key="eks-version" value="1.36" />
    <decision key="compute" value="karpenter" />
    <decision key="karpenter-version" value="v1.13.0" />
    <decision key="iam-model" value="pod-identity" />
    <decision key="air-gapped" value="true" />
    <decision key="proxy" value="false" />
    <decision key="private-registry" value="true" />
    <decision key="compliance" value="pci-dss-audit" />
    <decision key="cni-mode" value="prefix-delegation" />
    <decision key="ingress" value="alb-lbc-v3.4.0" />
    <decision key="policy-engine" value="kyverno-v1.18.1" />
    <decision key="secrets" value="eso-v2.7.0" />
    <decision key="observability" value="cloudwatch-container-insights" />
    <decision key="upgrade-strategy" value="blue-green" />
    <decision key="gpu-workloads" value="inference-and-training" />
    <decision key="graviton" value="all-workloads" />
    <decision key="multi-tenancy" value="soft-namespace-rbac-netpol" />
    <decision key="dr-strategy" value="pilot-light-warm-standby" />
    <decision key="availability-target" value="99.99" />
  </design-decisions>
</agent>
