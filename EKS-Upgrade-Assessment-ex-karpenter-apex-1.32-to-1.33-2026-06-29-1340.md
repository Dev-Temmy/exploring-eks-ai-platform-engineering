# EKS Upgrade Readiness Assessment

| Field | Value |
|-------|-------|
| Cluster | ex-karpenter-apex |
| Region | us-east-1 |
| Account | 624870858413 |
| Current Version | 1.32 |
| Target Version | 1.33 |
| Assessment Date | 2026-06-29 14:00 |

---

## Readiness Score: 59% — NOT READY

This cluster has one hard blocker that prevents upgrading to Kubernetes 1.33: **Karpenter v1.0.2 is incompatible with k8s 1.33** (the compatibility matrix requires Karpenter ≥ 1.5). Upgrading the control plane while Karpenter v1.0.2 is running will break node provisioning entirely. In addition, Karpenter is currently crash-looping (445+ pod restarts over 38+ hours), meaning this issue must be resolved regardless of any upgrade plans. The arithmetic score is 79%, but the hard blocker caps the final score at 59% — NOT READY.

Once Karpenter is upgraded to ≥ 1.5 (and stabilised), the remaining items are minor: a few add-on updates, two workloads with best-practice gaps, and one drain-blocking PDB. None of those alone would prevent the upgrade.

### Score Breakdown

| Category | Status | Deduction | Details |
|----------|--------|-----------|---------|
| Breaking Changes | ✅ | -0 pts | No removed APIs in use; no AL2 nodes |
| Deprecated APIs | ✅ | -0 pts | All resources use current API versions (policy/v1, apps/v1, etc.) |
| Node Readiness | ✅ | -0 pts | All nodes at v1.32 (skew=1); subnets have 4,059–4,088 free IPs |
| Add-on Compatibility | ⚠️ | -3 pts | vpc-cni, kube-proxy, coredns all need updates; none incompatible |
| Karpenter | ❌ | -10 pts | v1.0.2 incompatible with k8s 1.33 (requires ≥1.5) — **HARD BLOCKER** |
| Workload Risks | ⚠️ | -7 pts | 1 single-replica deploy; drain-blocking PDB; missing probes/requests |
| AWS Upgrade Insights | ✅ | -0 pts | 5/5 insights PASSING |
| AL2 / AMI | ✅ | -0 pts | All nodes run Bottlerocket (Karpenter EC2) or Fargate Minimal — no AL2 |
| Behavioral Changes | ⚠️ | -1 pt | 1.33 tightens anonymous auth defaults |
| Unsupported Version | ✅ | -0 pts | On Extended Support (ends 2027-03-23); not expired |
| **Total** | | **-21 pts (→ 79%)** | **Hard blocker override → 59% NOT READY** |

**Hard blocker applied:** Karpenter v1.0.2 is incompatible with Kubernetes 1.33 → score capped at min(79, 59) = **59%**

---

## Blockers & Critical Actions

### Blocker 1: Karpenter v1.0.2 Incompatible with Kubernetes 1.33

- **Severity:** CRITICAL (Hard Blocker)
- **What we found:** Karpenter v1.0.2 (Helm chart) is installed and manages the cluster's EC2 Spot nodes. The official [Karpenter compatibility matrix](https://karpenter.sh/docs/upgrading/compatibility/) requires Karpenter ≥ 1.5 for Kubernetes 1.33. The current version is 5 minor releases behind the minimum required.
- **Compound risk:** Karpenter is also currently crash-looping (445+ pod restarts, 38+ hours). The controller must be repaired and upgraded before any upgrade attempt.
- **Impact if not addressed:** After upgrading the control plane to 1.33, Karpenter v1.0.2 will fail to launch or manage nodes. The cluster will be unable to scale out, and existing Karpenter-managed nodes may not recover after disruption. The cluster would be effectively broken.
- **Remediation — sequenced upgrade path:**

  > **Warning:** Karpenter has a strict version-skew policy. Each Karpenter minor version only supports a window of Kubernetes minor versions. Upgrade Karpenter in steps (e.g., 1.0 → 1.2 → 1.4 → 1.5+) rather than jumping directly to the latest version. Always check the compatibility matrix for each step.

  **Step 1: Fix the current crash-loop first**
  ```bash
  # Diagnose current failure
  kubectl logs -n karpenter -l app.kubernetes.io/name=karpenter --tail=100

  # Check Karpenter SA and IRSA role
  kubectl get sa -n karpenter karpenter -o yaml
  aws iam get-role --role-name KarpenterController --region us-east-1

  # Check NodePool status
  kubectl describe nodepool default
  ```

  **Step 2: Upgrade Karpenter via Helm to ≥ 1.5 (in steps)**
  ```bash
  # Check installed chart version
  helm list -n karpenter

  # Example: upgrade to v1.5.x (adjust version as appropriate — check GitHub releases first)
  # https://github.com/aws/karpenter-provider-aws/releases
  helm upgrade karpenter oci://public.ecr.aws/karpenter/karpenter \
    --version 1.5.0 \
    --namespace karpenter \
    --reuse-values \
    --wait

  # Verify Karpenter is healthy after upgrade
  kubectl get pods -n karpenter
  kubectl logs -n karpenter -l app.kubernetes.io/name=karpenter --tail=50
  ```

  **Step 3: Update EC2NodeClass AMI family for k8s 1.33**
  ```bash
  # After control plane upgrade, update EC2NodeClass to reference k8s-1.33 AMIs
  kubectl edit ec2nodeclass default
  # Change: amiFamily: Bottlerocket (verify AMI selector for 1.33 Bottlerocket AMIs)
  ```

- **References:**
  - https://karpenter.sh/docs/upgrading/compatibility/
  - https://github.com/aws/karpenter-provider-aws/releases
  - https://docs.aws.amazon.com/eks/latest/userguide/karpenter.html

---

### Blocker 2: Drain-Blocking PDB (singleton-pdb)

- **Severity:** HIGH
- **What we found:** `singleton-pdb` in namespace `default` has `minAvailable: 1` targeting `singleton-app` (which runs only 1 replica). This results in `disruptionsAllowed: 0`. Any `kubectl drain` will hang indefinitely, blocking node upgrades.
- **Impact if not addressed:** Node drain operations will block indefinitely during the upgrade. The upgrade will stall with nodes stuck in `SchedulingDisabled`.
- **Remediation (choose one before the upgrade window):**

  **Option A — Scale up temporarily:**
  ```bash
  kubectl scale deployment singleton-app -n default --replicas=2
  # After all nodes drain and recover, scale back down if desired
  kubectl scale deployment singleton-app -n default --replicas=1
  ```

  **Option B — Temporarily remove the PDB:**
  ```bash
  kubectl delete pdb singleton-pdb -n default
  # Re-apply after upgrade
  kubectl apply -f singleton-pdb.yaml
  ```

  **Option C — Fix the PDB to allow disruptions:**
  ```bash
  kubectl patch pdb singleton-pdb -n default \
    -p '{"spec":{"minAvailable":0}}'
  ```
- **Reference:** https://docs.aws.amazon.com/eks/latest/best-practices/pod-disruption-budgets.html

---

## Recommended Actions

### Rec 1: Update kube-proxy to v1.33 After Control Plane Upgrade

- **Severity:** MEDIUM
- **What we found:** kube-proxy is currently at `v1.32.13-eksbuild.14`. After the control plane upgrades to 1.33, kube-proxy will be one minor version behind. EKS allows N-1 skew, but updating to the matching version is best practice.
- **Remediation:**
  ```bash
  aws eks update-addon \
    --cluster-name ex-karpenter-apex \
    --addon-name kube-proxy \
    --addon-version v1.33.10-eksbuild.13 \
    --region us-east-1
  ```

### Rec 2: Update vpc-cni to v1.22.2-eksbuild.1

- **Severity:** MEDIUM
- **What we found:** vpc-cni is at `v1.21.2-eksbuild.2`; latest compatible with k8s 1.33 is `v1.22.2-eksbuild.1`. Update recommended before or immediately after the upgrade.
- **Remediation:**
  ```bash
  aws eks update-addon \
    --cluster-name ex-karpenter-apex \
    --addon-name vpc-cni \
    --addon-version v1.22.2-eksbuild.1 \
    --region us-east-1
  ```

### Rec 3: Review Self-Managed CoreDNS Version

- **Severity:** MEDIUM
- **What we found:** CoreDNS is self-managed (not an EKS managed add-on) running image `v1.11.4-eksbuild.39`. The latest EKS-managed CoreDNS for k8s 1.33 is `v1.13.2-eksbuild.11`. While CoreDNS v1.11 is functional with k8s 1.33, consider adopting the EKS managed add-on or updating the self-managed deployment.
- **Remediation:**
  ```bash
  # Option A: Convert to EKS managed add-on
  aws eks create-addon \
    --cluster-name ex-karpenter-apex \
    --addon-name coredns \
    --addon-version v1.13.2-eksbuild.11 \
    --region us-east-1

  # Option B: Update the self-managed deployment image
  kubectl set image deployment/coredns -n kube-system \
    coredns=602401143452.dkr.ecr.us-east-1.amazonaws.com/eks/coredns:v1.13.2-eksbuild.11
  ```

### Rec 4: inflate — Add Memory Requests and PodDisruptionBudget

- **Severity:** MEDIUM
- **What we found:** `inflate` (3 replicas) is missing memory resource requests and has no PodDisruptionBudget. Without memory requests, Karpenter cannot bin-pack nodes efficiently. Without a PDB, node drains may terminate all 3 pods simultaneously.
- **Remediation:**
  ```bash
  # Add memory requests to the inflate deployment
  kubectl patch deployment inflate -n default \
    --type='json' \
    -p='[{"op":"add","path":"/spec/template/spec/containers/0/resources/requests/memory","value":"128Mi"}]'

  # Create a PDB for inflate
  cat <<EOF | kubectl apply -f -
  apiVersion: policy/v1
  kind: PodDisruptionBudget
  metadata:
    name: inflate-pdb
    namespace: default
  spec:
    minAvailable: 2
    selector:
      matchLabels:
        app: inflate
  EOF
  ```

### Rec 5: Add Readiness Probes to inflate and singleton-app

- **Severity:** MEDIUM
- **What we found:** Both `inflate` and `singleton-app` are missing `readinessProbe` definitions. Without readiness probes, Kubernetes routes traffic to pods before they are ready, causing errors during rolling restarts.
- **Remediation:** Add appropriate readiness probes to both deployments based on the application's health endpoint or command.

---

## Informational Findings

### Info 1: Cluster on Extended Support (additional cost in effect)

Kubernetes 1.32 standard support ended 2026-03-23. The cluster is currently on Extended Support, which runs until 2027-03-23. Extended Support carries an additional charge of ~$0.60/cluster/hour (~$432/month) on top of standard EKS pricing. Upgrading to 1.33 (standard support) eliminates this surcharge.

### Info 2: Kubernetes 1.33 Anonymous Auth Default Tightening

Kubernetes 1.33 continues to tighten anonymous authentication defaults. The cluster has a `system:public-info-viewer` ClusterRoleBinding granting `system:unauthenticated` subjects read access to `/healthz`, `/livez`, `/readyz`, and `/version`. This is a default EKS-created binding. Review whether unauthenticated access to these endpoints is intentional. No action required if this is acceptable.

```bash
# Review the binding
kubectl get clusterrolebinding system:public-info-viewer -o yaml

# To remove if not needed
kubectl delete clusterrolebinding system:public-info-viewer
```

### Info 3: Karpenter Uses IRSA (Pod Identity Not Yet Migrated)

Karpenter's service account uses IRSA for IAM delegation. The cluster has the Pod Identity Agent installed. After the Karpenter upgrade, consider migrating to EKS Pod Identity for simpler credential management.

### Info 4: inflate Has terminationGracePeriodSeconds=0

The `inflate` deployment sets `terminationGracePeriodSeconds: 0`, meaning pods are killed immediately on drain with no grace period. This is intentional for demo/scaling workloads but should be reviewed if `inflate` runs real workloads.

---

## Evidence

### Add-on Inventory

| Add-on | Type | Version | Status | Latest for 1.33 | Verdict | Source |
|--------|------|---------|--------|-----------------|---------|--------|
| vpc-cni | EKS Managed | v1.21.2-eksbuild.2 | ACTIVE | v1.22.2-eksbuild.1 | UPDATE_RECOMMENDED | managed |
| kube-proxy | EKS Managed | v1.32.13-eksbuild.14 | ACTIVE | v1.33.10-eksbuild.13 | UPDATE_RECOMMENDED | managed |
| eks-pod-identity-agent | EKS Managed | v1.3.10-eksbuild.3 | ACTIVE | v1.3.10-eksbuild.3 | COMPATIBLE | managed |
| coredns | Self-managed | v1.11.4-eksbuild.39 | Running | v1.13.2-eksbuild.11 (EKS) | UPDATE_RECOMMENDED | self-managed |
| karpenter | Helm (OSS) | 1.0.2 | crash-looping | ≥ 1.5 required | **INCOMPATIBLE** | https://karpenter.sh/docs/upgrading/compatibility/ |

### AWS Upgrade Insights

| Insight | Status | Notes |
|---------|--------|-------|
| Kubelet version skew | ✅ PASSING | All nodes at v1.32, matched to control plane |
| kube-proxy version skew | ✅ PASSING | Currently matched; update needed post-upgrade |
| Cluster health issues | ✅ PASSING | No health issues detected by AWS |
| EKS add-on version compatibility | ✅ PASSING | All managed add-ons compatible with 1.33 |
| Amazon Linux 2 compatibility | ✅ PASSING | No AL2 nodes detected |

### Node Group Summary

| Node Group | Kubelet | AMI Type | Instance | Zone | Skew | Status |
|------------|---------|----------|----------|------|------|--------|
| Fargate (karpenter ns) | v1.32 | Fargate Minimal | — | us-east-1a, 1b | 1 | ✅ Auto-upgrades with CP |
| Karpenter Spot (c5a.xlarge) | v1.32 | Bottlerocket 1.62.1 | Spot | us-east-1b | 1 | ✅ Karpenter will roll |
| Karpenter Spot (c6a.xlarge) | v1.32 | Bottlerocket 1.62.1 | Spot | us-east-1c | 1 | ✅ Karpenter will roll |

Note: No managed node groups. Fargate nodes upgrade automatically when the control plane upgrades. Karpenter-managed EC2 nodes will be rolled by Karpenter after the EC2NodeClass AMI family is updated to reference k8s-1.33 Bottlerocket AMIs.

### Workload Risk Summary (non-system namespaces only)

| Workload | Replicas | Strategy | Readiness Probe | Memory Req | PDB | tgp | Risk Score |
|----------|----------|----------|----------------|------------|-----|-----|------------|
| default/inflate | 3 | RollingUpdate | ❌ missing | ❌ missing | ❌ none | 0s | 3 pts (probe+mem+no-pdb) |
| default/singleton-app | 1 | RollingUpdate | ❌ missing | ✅ 128Mi | ✅ singleton-pdb (⛔ blocking) | 30s | 4 pts (single-replica+probe) |

| PDB | Selector | disruptionsAllowed | Status |
|-----|----------|--------------------|--------|
| default/singleton-pdb | app=singleton-app | **0** | ⛔ DRAIN BLOCKING |

**Workload deduction breakdown:**
- HIGH risks: singleton-app replicas=1 → 3 pts; sum=3 → min(3,8)=3
- MEDIUM risks: inflate(probe+mem+no-pdb)=3 + singleton-app(probe)=1 + singleton-pdb(drain)=2 = 6 → min(6,4)=4
- Total: min(3+4, 10) = **7 pts**

---

## Upgrade Plan

### Pre-Upgrade Checklist

- [ ] **BLOCKER:** Repair and upgrade Karpenter to ≥ 1.5 (fix crash-loop first)
- [ ] **BLOCKER:** Resolve drain-blocking singleton-pdb (scale to ≥2 replicas or relax PDB)
- [ ] Update vpc-cni: `v1.21.2-eksbuild.2` → `v1.22.2-eksbuild.1`
- [ ] Update coredns (self-managed) or convert to EKS managed add-on
- [ ] Tag current Terraform state: `git tag pre-upgrade-1.33`
- [ ] Verify all pods healthy: `kubectl get pods -A | grep -Ev 'Running|Completed'`
- [ ] Confirm no pending node group operations

### Step 1: Repair Karpenter (Required First)

```bash
# Check crash-loop root cause
kubectl logs -n karpenter -l app.kubernetes.io/name=karpenter --tail=100
kubectl describe deployment -n karpenter karpenter

# Fix root cause (check IAM, SubnetsReady condition, etc.)
kubectl describe nodepool default

# Upgrade Karpenter to ≥ 1.5 (upgrade in steps per compatibility matrix)
helm upgrade karpenter oci://public.ecr.aws/karpenter/karpenter \
  --version 1.5.0 \
  --namespace karpenter \
  --reuse-values \
  --wait

# Verify Karpenter is stable
kubectl rollout status deployment/karpenter -n karpenter
kubectl get pods -n karpenter
```

### Step 2: Update Add-ons Pre-Upgrade

```bash
# Update vpc-cni
aws eks update-addon \
  --cluster-name ex-karpenter-apex \
  --addon-name vpc-cni \
  --addon-version v1.22.2-eksbuild.1 \
  --region us-east-1

# Wait for update to complete
aws eks wait addon-active \
  --cluster-name ex-karpenter-apex \
  --addon-name vpc-cni \
  --region us-east-1
```

### Step 3: Upgrade Control Plane

```bash
aws eks update-cluster-version \
  --name ex-karpenter-apex \
  --kubernetes-version 1.33 \
  --region us-east-1
```

### Step 4: Monitor Control Plane Upgrade Progress

```bash
# Get the update ID from Step 3 output, then watch progress
aws eks list-updates \
  --name ex-karpenter-apex \
  --region us-east-1

aws eks describe-update \
  --name ex-karpenter-apex \
  --update-id <UPDATE_ID> \
  --region us-east-1
```

Control plane upgrade typically takes 10-20 minutes. Fargate nodes will auto-upgrade to 1.33 automatically.

### Step 5: Update kube-proxy Post-Upgrade

```bash
aws eks update-addon \
  --cluster-name ex-karpenter-apex \
  --addon-name kube-proxy \
  --addon-version v1.33.10-eksbuild.13 \
  --region us-east-1
```

### Step 6: Roll Karpenter EC2 Nodes

After control plane upgrade, update EC2NodeClass to reference k8s-1.33 Bottlerocket AMIs:

```bash
# Update EC2NodeClass AMI selector
kubectl edit ec2nodeclass default
# Ensure amiFamily: Bottlerocket with appropriate k8s-1.33 alias

# Force node rotation by cordoning and deleting existing nodes
# Karpenter will provision replacement nodes on 1.33 Bottlerocket AMIs
kubectl cordon ip-10-0-31-225.ec2.internal
kubectl cordon ip-10-0-44-210.ec2.internal
kubectl drain ip-10-0-31-225.ec2.internal --delete-emptydir-data --ignore-daemonsets
kubectl drain ip-10-0-44-210.ec2.internal --delete-emptydir-data --ignore-daemonsets
```

### Step 7: Verify

```bash
# All nodes on 1.33
kubectl get nodes -o wide

# All pods healthy
kubectl get pods -A | grep -Ev 'Running|Completed'

# Karpenter healthy
kubectl get pods -n karpenter
kubectl describe nodepool default | grep -A5 "Conditions:"

# Confirm add-on versions
aws eks list-addons --cluster-name ex-karpenter-apex --region us-east-1 \
  --query 'addons' --output text | xargs -I{} aws eks describe-addon \
  --cluster-name ex-karpenter-apex --addon-name {} --region us-east-1 \
  --query 'addon.{Name:addonName,Version:addonVersion,Status:status}' --output table
```

---

## AWS Reference Links

**EKS Upgrade Documentation**
- EKS Upgrade Guide: https://docs.aws.amazon.com/eks/latest/userguide/update-cluster.html
- Kubernetes Version Support Calendar: https://docs.aws.amazon.com/eks/latest/userguide/kubernetes-versions.html
- EKS Extended Support: https://docs.aws.amazon.com/eks/latest/userguide/kubernetes-versions-standard.html

**Karpenter**
- Karpenter Compatibility Matrix: https://karpenter.sh/docs/upgrading/compatibility/
- Karpenter Upgrade Guide: https://karpenter.sh/docs/upgrading/upgrade-guide/
- Karpenter GitHub Releases: https://github.com/aws/karpenter-provider-aws/releases

**Add-ons**
- EKS Managed Add-on Versions: https://docs.aws.amazon.com/eks/latest/userguide/managing-add-ons.html
- vpc-cni Releases: https://github.com/aws/amazon-vpc-cni-k8s/releases
- CoreDNS for EKS: https://docs.aws.amazon.com/eks/latest/userguide/managing-coredns.html

**Workload Readiness**
- Pod Disruption Budgets: https://docs.aws.amazon.com/eks/latest/best-practices/pod-disruption-budgets.html
- Node Draining: https://docs.aws.amazon.com/eks/latest/userguide/node-updates-graceful.html
- Bottlerocket AMI Families: https://docs.aws.amazon.com/eks/latest/userguide/eks-optimized-ami-bottlerocket.html

---

*This report was generated by a Claude Code skill provided as sample code for educational and demonstration purposes only. Findings should be reviewed and validated before acting on them. See the project's README and LICENSE for full terms.*
