# ADR-0019: Karpenter Spot NodePool for dev

**Last Updated:** 2026-12-18
**Purpose:** Records how Spot capacity is added to the Karpenter setup of ADR-0018 (PETPLAT-74): the second NodePool, its limits, the one IAM addition, how interruptions are handled, and what has and has not been verified.

**Status:** Proposed (local implementation and checks done; live Spot provisioning and interruption handling not yet verified)
**Date:** 2026-12-18
**Related:** [ADR-0018](0018-karpenter-installation-and-iam.md), [Runbook: Karpenter Spot](../runbook.md#karpenter-spot-capacity-petplat-74), [Karpenter (spec)](../technical-spec.md#karpenter-node-autoscaling), PETPLAT-73, PETPLAT-74

## Table of Contents

1. [Context](#context)
2. [Decision](#decision)
3. [Architecture](#architecture)
4. [Interruption handling](#interruption-handling)
5. [Cost and limits](#cost-and-limits)
6. [Trade-offs](#trade-offs)
7. [Verification status](#verification-status)
8. [Limitations](#limitations)
9. [Consequences](#consequences)

## Context

ADR-0018 installed Karpenter 1.14.5 with one On-Demand NodePool (`default`, 2 vCPU and 4Gi limits) and left Spot to PETPLAT-74. PETPLAT-73 was accepted on evidence from that pool, so it must keep working unchanged. The account has no EC2 Spot service-linked role, and the Spot vCPU quota (8, "All Standard Spot Instance Requests") is separate from the On-Demand quota, whose headroom is one 2-vCPU node.

## Decision

1. **Add a second NodePool, `spot`, and leave `default` and the `EC2NodeClass` as they are.** Nothing PETPLAT-73 verified is edited. The new pool reuses the node class, so the AMI, subnets, security group, instance profile, IMDS settings and encrypted volume are the same.
2. **Prefer Spot by weight.** `spot` has `weight: 100`; `default` has none (0). Karpenter orders NodePools by weight and tries the highest first.
3. **Inside `spot`, allow `spot` and `on-demand`** (`karpenter.sh/capacity-type`). Karpenter takes Spot when it is available and falls back to On-Demand when it is not, so a Spot shortage does not leave pods pending.
4. **Instance types `t4g.small` and `t4g.medium`, arm64**, as the story specifies. These are one instance family (Graviton `t4g`) in two sizes, so diversification is limited (see Limitations).
5. **Limits 4 vCPU and 8Gi**, which is two `t4g.medium` nodes.
6. **Same taint as `default`** (`petclinic.io/karpenter=dedicated:NoSchedule`). Application pods stay on the managed nodes. Only workloads that tolerate the taint can land on Spot nodes.
7. **Consolidation `WhenEmptyOrUnderutilized` after 30 s**, as in `default`. Spot-to-spot replacement consolidation stays off (the chart's `spotToSpotConsolidation` feature gate is false); empty and underutilized Spot nodes are removed, not swapped.
8. **Create the EC2 Spot service-linked role in Terraform** (`terraform/modules/karpenter`, variable `create_spot_service_linked_role`, set to true in dev only). EC2 needs the role before the first Spot launch and the controller role cannot create it, by design (ADR-0018 gives it no `iam:CreateServiceLinkedRole`). The role is account-wide, but once Terraform creates it, it is a managed resource of the dev state: its lifecycle follows Terraform, not the environment (see Consequences).
9. **No change to the controller policies.** The existing statements already allow creating `spot-instances-request` resources (tag-scoped) and `ec2:DescribeSpotPriceHistory`. A module test asserts both and asserts that no policy grants `iam:CreateServiceLinkedRole`.

## Architecture

| Item | `default` (PETPLAT-73) | `spot` (PETPLAT-74) |
|------|------------------------|---------------------|
| File | `k8s/platform/karpenter/nodepool.yaml` | `k8s/platform/karpenter/nodepool-spot.yaml` |
| Weight | none (0) | 100 |
| Capacity types | On-Demand | Spot, On-Demand fallback |
| Limits | 2 vCPU, 4Gi | 4 vCPU, 8Gi |
| Quota used | On-Demand (8, 6 in use) | Spot (8); On-Demand only on fallback |
| Node class | `default` | `default` (shared) |
| Taint | yes | the same |

`scripts/install-karpenter.sh --spot` applies the new pool after checking that the Spot service-linked role and the node class exist. `scripts/start-env.sh dev` re-applies it with the other manifests, and `scripts/stop-env.sh dev` already deletes every NodePool before stopping, so Spot nodes are removed too.

Because `spot` outranks `default`, a pod that tolerates the taint now lands on a Spot node first. To exercise the On-Demand pool, pin the pod with `nodeSelector: karpenter.sh/nodepool: default`. This changes where an unpinned PETPLAT-73 style test goes, but not the PETPLAT-73 resources or its recorded evidence.

## Interruption handling

The queue, its policy and the `spot-interruption` and `rebalance` rules were built for this in PETPLAT-73 and are reused: nothing new is created. When EC2 sends a two-minute interruption warning, EventBridge puts the event on the queue. Karpenter's interruption controller reads it, deletes the NodeClaim (which cordons and drains the node) and launches replacement capacity for the displaced pods. Rebalance recommendations are read but need no action. Events for instances Karpenter does not manage are discarded.

Local evidence: the live `spot-interruption` rule matches a sample Spot interruption warning when tested with `aws events test-event-pattern` (and does not match a rebalance event). That tests the rule only; it does not show that a message reached the queue or that Karpenter acted on it.

Live testing has two tiers, recorded separately in the runbook:
- **Simulated:** `scripts/simulate-spot-interruption.sh` sends a Spot interruption warning for a real Spot node straight to the queue. It exercises the controller's handling, but not the EventBridge rule or a real AWS interruption.
- **Live:** a real interruption, for example from AWS Fault Injection Service (`aws:ec2:send-spot-instance-interruptions`), needs an FIS role and experiment template. Those are new IAM resources and are not part of this change.

## Cost and limits

Observed Spot prices on 2026-12-18: `t4g.medium` $0.0168 to $0.0210 per hour, `t4g.small` $0.0081 to $0.0089, against On-Demand $0.0384 and $0.0192. A public IPv4 address adds about $0.005 per hour per node. The service-linked role and the extra NodePool cost nothing.

- **Worst case at the limits:** two `t4g.medium` Spot nodes, about $0.05 per hour with addresses. If every launch fell back to On-Demand, the On-Demand quota would stop the pool after one node.
- **Live test:** one Spot node for a few minutes, plus one replacement after the simulated interruption, is well under $0.10.
- **Hard stops:** the NodePool limit, the Spot vCPU quota (8) and the On-Demand quota (8). `stop-env.sh dev` removes the nodes.

## Trade-offs

- **Two pools instead of editing `default`.** The recorded PETPLAT-73 evidence stays valid, at the cost of two pools to read. Merging them later is a manifest change.
- **On-Demand fallback inside the Spot pool.** Availability over strict savings: a Spot shortage costs a little more instead of a pending pod. A Spot-only pool would remove the fallback and could leave pods pending.
- **Only two instance types.** The story names `t4g.small` and `t4g.medium`. More families would improve Spot availability, but they are not in the requirements, so they were not added.
- **Service-linked role in Terraform.** It is reviewable and repeatable, but it is account-wide: an existing role makes the apply fail, and removing the resource would remove the role for everyone in the account.
- **Taint kept.** Spot nodes cannot interrupt the application, but they also do not run it. Moving application pods to Spot is a separate decision.
- **Simulation first.** A simulated interruption is cheap and safe, but it proves less than a real one.

## Verification status

Done locally:
- Terraform formatting, validation and 10 module tests pass (3 are new: Spot permissions present and no service-linked-role permission, role off by default, role created when requested).
- A saved dev plan creates exactly one resource, the Spot service-linked role.
- The new NodePool passes client and server-side dry runs, and the configuration checks (capacity types, weight, instance types, limits, consolidation, node class reuse, taint, labels) pass.
- The controller and node class are healthy and unchanged.
- The `spot-interruption` EventBridge rule matches a sample event.
- Script checks pass against stubbed `aws` and `kubectl`: start and stop keep working and restore the Spot pool, and the simulation script refuses an On-Demand, stopped or non-Karpenter instance and builds valid JSON.

**Not done:** applying the service-linked role, applying the NodePool, launching a Spot node, a simulated interruption and a real interruption.

## Limitations

- **No live evidence yet.** Spot provisioning and interruption handling are unverified until the live steps are approved and run. This ADR stays Proposed until then.
- **IAM permission to send to the queue is unconfirmed.** The simulation script needs `sqs:SendMessage` for the operator. IAM policy simulation reported a deny, but it also denied calls that work in practice, so it is not reliable. The first live attempt will show.
- **One instance family.** All Spot capacity comes from `t4g` in two availability zones, so one pool shortage can affect every option.
- **Real interruption path.** The EventBridge delivery to the queue has not been exercised.
- **Prod** has no Karpenter resources.

## Consequences

- **Lifecycle of the Spot service-linked role.** After the apply, Terraform owns the role in the dev state. Destroying the dev environment, or setting `create_spot_service_linked_role` back to false, makes Terraform plan to delete it; it does not stay behind automatically. Deleting it is account-wide, because every Spot user in the account depends on it, and AWS may refuse the deletion while the account still has Spot instances that use it. To keep the role when the environment goes, remove it from state first (`terraform state rm 'module.karpenter.aws_iam_service_linked_role.spot[0]'`) and review the plan. Rolling back only the NodePool (`kubectl delete nodepool spot`) does not touch the role.
- `create_spot_service_linked_role` must stay false anywhere the role already exists.
- The Spot pool draws on the Spot quota, so Spot nodes do not reduce the headroom a managed node group rolling update needs.
- After this change a toleration-bearing pod is scheduled on Spot first. Test pods that must use On-Demand need the node selector.
