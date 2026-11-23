# ADR-0012: ALB `ip` target type and Terraform-owned ALB security groups

**Last Updated:** 2026-11-23
**Purpose:** Records why the ALB targets pod IPs on TCP 8080 (no NodePort rules) and why Terraform, not the AWS Load Balancer Controller, owns the ALB security-group rules.

**Status:** Accepted
**Date:** 2026-11-23
**Related:** [ADR-0001](../technical-spec.md#adr-index), PETPLAT-8, PETPLAT-12, PETPLAT-13, PETPLAT-29, PETPLAT-30
**Backlog note:** `docs/jira-backlog.md` is unchanged by this ADR and its acceptance criteria stand. The node group requirement (PETPLAT-12/13: attach the Terraform node SG through an `aws_launch_template`) was approved on 2026-11-23 as the implementation of the existing criteria "Cluster security group attached" (PETPLAT-12) and "Node security group attached" (PETPLAT-13). The follow-ups for PETPLAT-29 (pin controller version) and PETPLAT-30 (Ingress annotations) are recorded here and in `docs/technical-spec.md` only; they have not been added to the backlog.

## Table of Contents

1. [Context](#context)
2. [Decision](#decision)
3. [Rationale](#rationale)
4. [Consequences](#consequences)
5. [Verification](#verification)

## Context

The original spec (`docs/technical-spec.md`) was internally inconsistent:

- The Ingress used `alb.ingress.kubernetes.io/target-type: ip` with `healthcheck-port: "8080"`.
- The security groups still allowed ALB to nodes on TCP 30000-32767 (the NodePort range), a leftover of the `instance` target-type pattern.
- Every Service is ClusterIP (spec Helm chart section, PETPLAT backlog). No NodePort Service exists or is planned, so nothing listens on that range.
- The Ingress had no `security-groups` annotation. In that case the AWS Load Balancer Controller creates its own ALB security group and edits the node/pod security group, so the Terraform `alb` SG would sit unused.

Per the controller documentation (`docs/guide/ingress/annotations.md`, `docs/deploy/security_groups.md`): without the `security-groups` annotation the controller auto-creates a frontend SG and modifies the node/pod SG; with it, the controller adds no backend rules by default, and `manage-backend-security-group-rules` applies only in that case. In `ip` mode the controller selects the SG on each pod's ENI.

## Decision

1. **Use `target-type: ip` and remove the NodePort rules.** The node SG allows TCP 8080 from the ALB SG, and the ALB SG allows egress TCP 8080 to the node SG. These two rules carry both traffic and health checks.
2. **Terraform owns the ALB security groups.** The Ingress sets `alb.ingress.kubernetes.io/security-groups` to the Terraform `alb_sg_id` output and `alb.ingress.kubernetes.io/manage-backend-security-group-rules: "false"` (explicit, even though it is the default with a custom SG).
3. **Node group must use the Terraform node SG.** Because pod ENIs inherit the node SGs, the managed node group (PETPLAT-12 / PETPLAT-13) must attach `eks_node_sg_id` through an `aws_launch_template`.

## Rationale

- `ip` is the standard AWS Load Balancer Controller mode on EKS with the VPC CNI. It removes the extra kube-proxy hop and needs no NodePort Services.
- Removing the 30000-32767 rules narrows the perimeter by about 2,700 ports, in line with the "security groups are the perimeter" rule of ADR-0001.
- A single owner for the SG rules avoids drift: the controller does not edit Terraform-managed groups, and `terraform plan` stays a faithful view of the network perimeter.
- Choosing the controller-managed model instead would work, but the Terraform `alb` SG and its rules would be dead code, and the node SG would gain rules that are not in Terraform.

## Consequences

**Positive**
- Smaller attack surface; the SG rules match the real traffic path.
- One source of truth (Terraform) for who can reach the pods.

**Negative / obligations**
- The Ingress (PETPLAT-30) must carry both annotations. Forgetting `security-groups` makes the controller create its own SG and silently bypass the Terraform ALB SG.
- If a Service ever needs another port reachable from the ALB, a Terraform rule must be added (the controller will not add it).
- The node group must use the Terraform node SG (spec: Node Security Group Requirement). If it does not, the ALB cannot reach pods and the 3306 rule from nodes to RDS will not match the nodes.
- The controller version is not yet pinned. PETPLAT-29 must pin it and re-check the annotation behaviour against that release.

## Verification

```bash
# No NodePort range anywhere in Terraform or the spec's security-group tables
grep -rn "30000\|32767" terraform/ --include=*.tf
grep -n "30000-32767" docs/technical-spec.md

# Module tests (from the module directory)
terraform -chdir=terraform/modules/vpc init -backend=false
terraform -chdir=terraform/modules/vpc test
```

Expected: the first `grep` returns nothing; the second returns only the sentence stating that no NodePort rules exist.
