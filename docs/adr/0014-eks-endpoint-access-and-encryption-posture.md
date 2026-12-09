# ADR-0014: EKS endpoint, access and encryption posture

**Last Updated:** 2026-11-23
**Purpose:** Records how the EKS API is exposed, who may administer the cluster, how Kubernetes secrets are encrypted, and the related node and logging settings, within the all-public design of ADR-0001.

**Status:** Accepted
**Date:** 2026-11-23
**Related:** [ADR-0001](../technical-spec.md#adr-index), [ADR-0012](0012-alb-ip-target-type-and-sg-ownership.md), [ADR-0013](0013-eks-1-36-al2023-arm64-nodes.md), PETPLAT-12, PETPLAT-13, PETPLAT-14, PETPLAT-84
**Backlog note:** `docs/jira-backlog.md` is unchanged. PETPLAT-12 says "API server endpoint access: public (CIDR-restricted where possible)" and PETPLAT-14 says "EKS access entry configured for the deploying IAM principal"; this ADR defines how both are met.

## Table of Contents

1. [Context](#context)
2. [Decision](#decision)
3. [Consequences](#consequences)
4. [Verification](#verification)

## Context

- The design has no private subnets and no NAT gateway (ADR-0001). The EKS API endpoint is public by default and open to the internet unless restricted.
- The nodes sit in public subnets. They must reach the API reliably without depending on the operator's IP address.
- CI never talks to the cluster (GitHub Actions only builds and pushes images; ArgoCD, running in the cluster, deploys). Only human operators use `kubectl` from outside.
- The cluster creator receives implicit administrator rights unless that is disabled, which hides who has access from Terraform.
- No requirement calls for customer-controlled key management of Kubernetes secrets.

## Decision

1. **Public and private endpoint access are both enabled.** Public access is restricted to the CIDRs in `public_access_cidrs`. The variable has no default, and an empty list or `0.0.0.0/0` is rejected. Nodes use the private path through the cluster network interfaces; the existing cluster SG rule (443 from the node SG) covers it. The operator CIDR is set in the git-ignored `terraform.tfvars` at deployment preparation. **Unresolved:** the operator CIDR is not yet known.
2. **Explicit access entries.** `authentication_mode = API_AND_CONFIG_MAP` (as in the spec) and `bootstrap_cluster_creator_admin_permissions = false`. Administrators are `aws_eks_access_entry` and `aws_eks_access_policy_association` resources (`AmazonEKSClusterAdminPolicy`, cluster scope) from the `access_entries` variable, which requires at least one entry. The principal must be an IAM role or user ARN, not an assumed-role session ARN. The ARN is supplied through tfvars and is not recorded in the repository. **Unresolved:** the administrator principal ARN has not yet been confirmed by the project owner; no cluster can be created until it is supplied.
3. **Secrets encryption uses the AWS-owned key** (EKS default envelope encryption). There is no `encryption_config` block and no customer-managed KMS key, so no key cost, key policy or rotation to operate.
4. **Nodes use IMDSv2 only**, with `node_imds_hop_limit` configurable (default `1`) so pods cannot reach the node's instance metadata. AWS documents that the EBS CSI node plugin must be able to reach the instance metadata service for the node-allocatable feature (enabled by default on EKS 1.34 and later, driver 1.46.0 and later; source: [AWS Storage Blog](https://aws.amazon.com/blogs/storage/improve-kubernetes-pod-scheduling-accuracy-using-amazon-ebs/)). Whether the node DaemonSet runs with host networking, which would make the hop limit irrelevant, was not verified. There is no evidence that hop limit 1 breaks the driver, so the default stays 1. The plugin must be verified against hop limit 1 during dev testing (commands under Verification); raise the hop limit to 2 only if that verification fails. The AWS Load Balancer Controller (PETPLAT-29) must then be given the VPC ID and region explicitly.
5. **Control-plane logs** (`api`, `audit`, `authenticator`) go to the log group `/aws/eks/petclinic-{env}/cluster` with `log_retention_days`: 7 for dev and 30 for prod (confirmed by the project owner on 2026-11-23). The values mirror the Loki retention in the backlog and are variables.

## Consequences

**Positive**
- The API is reachable only from listed operator CIDRs and from inside the VPC; node-to-API traffic does not depend on the operator CIDR.
- Everyone with cluster-admin is visible in Terraform; the creator has no hidden access.
- No customer key to manage or pay for.

**Negative / obligations**
- Infrastructure scanners will flag the public endpoint and the absence of a customer-managed key. Both are accepted by this ADR.
- If the operator's public IP changes, `kubectl` stops working until the CIDR is updated and applied. Terraform and ArgoCD are unaffected, because neither uses the public endpoint. This holds only while no Terraform root module configures a `kubernetes` or `helm` provider against the cluster; if one is added, an operator IP change also blocks `terraform apply`.
- If the administrator ARN is wrong, the cluster has no working administrator. An IAM administrator can add an access entry with the AWS CLI (`aws eks create-access-entry`); the procedure is in [`docs/runbook.md`](../runbook.md) (PETPLAT-14). Treat `bootstrap_cluster_creator_admin_permissions` as a create-time setting.
- The AWS-owned key gives no key policy control and no key-usage audit trail for secrets encryption. Revisit if a compliance requirement appears (the EKS-managed key can then be replaced with a customer-managed key).
- Hop limit 1 may break workloads that read instance metadata from a pod; the fallback is hop limit 2, which exposes the node role to pods and should be a conscious change.

## Verification

```bash
# Endpoint access and CIDRs
aws eks describe-cluster --name petclinic-dev --region eu-central-1 --query 'cluster.resourcesVpcConfig.{private:endpointPrivateAccess,public:endpointPublicAccess,cidrs:publicAccessCidrs}'

# Authentication mode and bootstrap admin setting
aws eks describe-cluster --name petclinic-dev --region eu-central-1 --query 'cluster.accessConfig'

# Administrator entries
aws eks list-access-entries --cluster-name petclinic-dev --region eu-central-1

# Log group retention
aws logs describe-log-groups --log-group-name-prefix /aws/eks/petclinic-dev/cluster --region eu-central-1 --query 'logGroups[].retentionInDays'

# EBS CSI driver under hop limit 1 (dev): add-on status, pods, and any metadata (IMDS) errors in the logs
aws eks describe-addon --cluster-name petclinic-dev --addon-name aws-ebs-csi-driver --region eu-central-1 --query 'addon.{status:status,version:addonVersion,issues:health.issues}'
kubectl get all -l app.kubernetes.io/name=aws-ebs-csi-driver -n kube-system
kubectl logs -n kube-system -l app.kubernetes.io/name=aws-ebs-csi-driver --all-containers --tail=100
```

Expected: private and public both `true` with only the operator CIDRs, `API_AND_CONFIG_MAP` with creator bootstrap `false`, the listed administrator entries, and retention `7` (dev) or `30` (prod). For the EBS CSI driver: add-on status `ACTIVE` with no issues, all driver pods `Running`, and no instance-metadata errors in the logs; a test PersistentVolumeClaim must bind and attach. If metadata errors appear, set `node_imds_hop_limit = 2` for dev as a conscious change and record the evidence here. Changing the hop limit changes the launch template version and therefore replaces every node, one at a time.
