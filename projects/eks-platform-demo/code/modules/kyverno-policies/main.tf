# Kyverno ClusterPolicies for PCI-DSS audit mode
# All policies start in Audit mode; switch to Enforce after team review

resource "kubectl_manifest" "restrict_image_registries" {
  yaml_body = <<-YAML
    apiVersion: kyverno.io/v1
    kind: ClusterPolicy
    metadata:
      name: restrict-image-registries
      annotations:
        policies.kyverno.io/title: Restrict Image Registries
        policies.kyverno.io/category: Security, PCI-DSS
        policies.kyverno.io/severity: high
    spec:
      validationFailureAction: ${var.validation_action}
      background: true
      rules:
        - name: restrict-to-ecr
          match:
            any:
              - resources:
                  kinds: [Pod]
          validate:
            message: "Images must be pulled from the private ECR registry (${var.ecr_prefix})."
            pattern:
              spec:
                containers:
                  - image: "${var.ecr_prefix}/*"
                =(initContainers):
                  - image: "${var.ecr_prefix}/*"
  YAML
}

resource "kubectl_manifest" "require_pod_requests_limits" {
  yaml_body = <<-YAML
    apiVersion: kyverno.io/v1
    kind: ClusterPolicy
    metadata:
      name: require-pod-requests-limits
      annotations:
        policies.kyverno.io/title: Require Resource Requests and Limits
        policies.kyverno.io/category: Best Practices
        policies.kyverno.io/severity: medium
    spec:
      validationFailureAction: ${var.validation_action}
      background: true
      rules:
        - name: validate-resources
          match:
            any:
              - resources:
                  kinds: [Pod]
          validate:
            message: "CPU and memory requests and memory limits are required."
            pattern:
              spec:
                containers:
                  - resources:
                      requests:
                        memory: "?*"
                        cpu: "?*"
                      limits:
                        memory: "?*"
  YAML
}

resource "kubectl_manifest" "disallow_privilege_escalation" {
  yaml_body = <<-YAML
    apiVersion: kyverno.io/v1
    kind: ClusterPolicy
    metadata:
      name: disallow-privilege-escalation
      annotations:
        policies.kyverno.io/title: Disallow Privilege Escalation
        policies.kyverno.io/category: Security, PCI-DSS
        policies.kyverno.io/severity: high
    spec:
      validationFailureAction: ${var.validation_action}
      background: true
      rules:
        - name: deny-privilege-escalation
          match:
            any:
              - resources:
                  kinds: [Pod]
                  namespaces: ${jsonencode(var.tenant_namespaces)}
          validate:
            message: "Privilege escalation is not allowed in tenant namespaces."
            pattern:
              spec:
                containers:
                  - =(securityContext):
                      =(allowPrivilegeEscalation): "false"
  YAML
}

resource "kubectl_manifest" "require_non_root" {
  yaml_body = <<-YAML
    apiVersion: kyverno.io/v1
    kind: ClusterPolicy
    metadata:
      name: require-run-as-non-root
      annotations:
        policies.kyverno.io/title: Require Non-Root User
        policies.kyverno.io/category: Security, PCI-DSS
        policies.kyverno.io/severity: high
    spec:
      validationFailureAction: ${var.validation_action}
      background: true
      rules:
        - name: check-non-root
          match:
            any:
              - resources:
                  kinds: [Pod]
                  namespaces: ${jsonencode(var.tenant_namespaces)}
          validate:
            message: "Containers must not run as root."
            pattern:
              spec:
                =(securityContext):
                  =(runAsNonRoot): "true"
  YAML
}

# Kyverno generate rule: auto-provision tenant namespace resources on namespace creation
resource "kubectl_manifest" "generate_tenant_resources" {
  yaml_body = <<-YAML
    apiVersion: kyverno.io/v1
    kind: ClusterPolicy
    metadata:
      name: generate-tenant-resources
      annotations:
        policies.kyverno.io/title: Generate Tenant Namespace Resources
        policies.kyverno.io/category: Multi-Tenancy
    spec:
      rules:
        - name: generate-default-deny-networkpolicy
          match:
            any:
              - resources:
                  kinds: [Namespace]
                  selector:
                    matchLabels:
                      tenant: "true"
          generate:
            synchronize: true
            apiVersion: networking.k8s.io/v1
            kind: NetworkPolicy
            name: default-deny-all
            namespace: "{{request.object.metadata.name}}"
            data:
              spec:
                podSelector: {}
                policyTypes: [Ingress, Egress]
        - name: generate-resource-quota
          match:
            any:
              - resources:
                  kinds: [Namespace]
                  selector:
                    matchLabels:
                      tenant: "true"
          generate:
            synchronize: true
            apiVersion: v1
            kind: ResourceQuota
            name: tenant-quota
            namespace: "{{request.object.metadata.name}}"
            data:
              spec:
                hard:
                  requests.cpu: "10"
                  requests.memory: 20Gi
                  limits.cpu: "20"
                  limits.memory: 40Gi
                  pods: "50"
                  persistentvolumeclaims: "10"
  YAML
}
