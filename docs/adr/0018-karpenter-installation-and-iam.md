# ADR-0018: Karpenter version, IAM and installation boundary

**Last Updated:** 2026-12-18
**Purpose:** Records the pinned Karpenter version, what Terraform creates for it, what is installed outside Terraform, the dev configuration, the verification evidence and the known limitations (PETPLAT-73).

**Status:** Accepted (dev only), with the limitations listed under [Limitations](#limitations)
**Date:** 2026-12-17 (proposed), 2026-12-18 (accepted after dev verification)
**Related:** [Karpenter (spec)](../technical-spec.md#karpenter-node-autoscaling), [IRSA Roles (spec)](../technical-spec.md#irsa-roles), [ADR-0013](0013-eks-1-36-al2023-arm64-nodes.md), [ADR-0014](0014-eks-endpoint-access-and-encryption-posture.md), [Runbook: Karpenter](../runbook.md#karpenter-node-autoscaling-petplat-73), PETPLAT-73, PETPLAT-74

## Table of Contents

1. [Context](#context)
2. [Decision](#decision)
3. [Implemented architecture](#implemented-architecture)
4. [Capacity](#capacity)
5. [Deviations](#deviations)
6. [Verification evidence](#verification-evidence)
7. [Trade-offs](#trade-offs)
8. [Limitations](#limitations)
9. [Status review](#status-review)
10. [Consequences](#consequences)

## Context

Dev runs EKS 1.36 on three On-Demand `t4g.medium` nodes in a managed node group. Karpenter's [compatibility matrix](https://karpenter.sh/docs/upgrading/compatibility/) requires 1.13 or later for Kubernetes 1.36. The On-Demand standard vCPU quota is 8 and the node group uses 6.

## Decision

1. **Karpenter 1.14.5**, a long-term support release (supported until July 2027 per its release notes), rather than the newer 1.15 line.
2. **Terraform (`terraform/modules/karpenter/`, dev only)** creates the IRSA role for `kube-system/karpenter`, four managed policies, a node instance profile, the SQS interruption queue and its policy, and four EventBridge rules with targets (20 resources).
3. **Outside Terraform:** the `karpenter-crd` and `karpenter` Helm charts, and the `NodePool` and `EC2NodeClass` manifests. They are Kubernetes objects; the project installs controllers with Helm scripts and Terraform has no Helm or Kubernetes provider.
4. **Reuse** the OIDC provider, the managed node group's IAM role and its EKS access entry, the public subnets (tag `kubernetes.io/cluster/petclinic-dev=shared`) and the node security group.
5. **Policies** follow the upstream CloudFormation template for 1.14.5. Writes are conditional on the cluster and NodePool tags. Because the instance profile is created by Terraform and set in `spec.instanceProfile`, the controller gets no permission to create, tag, change or delete instance profiles. The zonal shift policy is left out.
6. **On-Demand only** for PETPLAT-73. Spot, and the EC2 Spot service-linked role, belong to PETPLAT-74.

## Implemented architecture

**Controller.** Installed by `scripts/install-karpenter.sh` as two Helm releases in `kube-system`: `karpenter-crd` and `karpenter`, both 1.14.5. The script checks the SHA-256 of both chart archives before installing. The controller image is pinned by digest in the chart. Values (`k8s/platform/karpenter/values.yaml`): 1 replica (the chart default is 2), requests 200m CPU and 256Mi, memory limit 1Gi, `AWS_REGION` set explicitly, `settings.clusterName=petclinic-dev`, `settings.interruptionQueue=petclinic-dev-karpenter`. The chart's affinity keeps the controller off Karpenter-created nodes, so it runs on the managed node group.

**Controller IAM (IRSA).** Role `petclinic-dev-karpenter-role`. Its trust policy allows `sts:AssumeRoleWithWebIdentity` from the cluster's OIDC provider only for the subject `system:serviceaccount:kube-system:karpenter` and the audience `sts.amazonaws.com`. Four customer-managed policies are attached and there are no inline policies:

| Policy | Purpose |
|--------|---------|
| node-lifecycle | Launch, tag and terminate instances; launch templates; writes limited by cluster and NodePool tags |
| iam-integration | `iam:PassRole` for the node role only, and read access to instance profiles |
| cluster-and-queue | `eks:DescribeCluster`, and receive and delete messages on this queue only |
| resource-discovery | Read-only EC2, SSM parameter and pricing lookups |

**Node role and instance profile.** Karpenter nodes reuse the managed node group's role `petclinic-dev-eks-node-role`, so no new node permissions exist. Terraform creates the instance profile `petclinic-dev-karpenter-node-profile` around that role. EKS created an access entry of type `EC2_LINUX` for the role, which lets the new nodes join.

**Interruption handling.** SQS queue `petclinic-dev-karpenter`: server-side encryption, 300-second retention. Its policy lets EventBridge and SQS send messages and denies any request not using TLS. Four EventBridge rules, each with one target, send events to the queue: `petclinic-dev-karpenter-spot-interruption`, `-rebalance`, `-instance-state-change` and `-health-event`.

**EC2NodeClass `default`** (`k8s/platform/karpenter/ec2nodeclass.yaml`): AMI alias `al2023@v20261210`, which is pinned and matches the managed nodes' release; the node class is `Ready` and resolves arm64 standard AMIs. Subnets selected by the `kubernetes.io/cluster/petclinic-dev=shared` tag (2, in eu-central-1a and 1b). Security group selected by `Name=petclinic-dev-eks-node-sg`. IMDSv2 required with hop limit 1. Root volume 20Gi encrypted gp3, deleted on termination. Instances are tagged `ManagedBy=karpenter`, because Terraform does not create them.

**NodePool `default`** (`k8s/platform/karpenter/nodepool.yaml`): arm64 Linux, **On-Demand only**, instance types `t4g.small` and `t4g.medium`. **Limits: 2 vCPU and 4Gi memory.** Taint `petclinic.io/karpenter=dedicated:NoSchedule`, so ordinary application pods never land on Karpenter nodes. Disruption policy `WhenEmptyOrUnderutilized` with `consolidateAfter: 30s`.

## Capacity

Every `t4g` size up to `medium` has 2 vCPUs. DaemonSets request 200m CPU and 232Mi per node.

| Instance | Allocatable memory | Left after DaemonSets | Fits a 2500Mi pod |
|----------|--------------------|-----------------------|-------------------|
| `t4g.medium` | 3288Mi (measured) | about 3056Mi | Yes |
| `t4g.small` | about 1418Mi (estimated, max 11 pods) | about 1186Mi | No |

The `medium` figure is measured on the current nodes. The `small` figure is calculated with Karpenter's default 7.5% memory overhead; no `small` node exists to measure.

`NodePool` limits of 2 vCPU and 4Gi memory allow one node of either size. This matches the quota headroom of one node. Karpenter documents limits as constraints on further provisioning; treat them as a guard, and the vCPU quota as the hard stop. While a Karpenter node runs, all 8 vCPUs of the quota are in use.

## Deviations

| Spec | Here | Reason |
|------|------|--------|
| Controller policy with `ec2:*` and `sqs:*` | Named actions, tag-scoped | Least-privilege rule (CLAUDE.md, PETPLAT-68) |
| Node security group selector `Name: petclinic-{env}-node-sg` | `petclinic-{env}-eks-node-sg` | The spec's value matches no security group |
| `NodePool` limits 8 CPU, 16Gi | 2 CPU, 4Gi | vCPU quota |
| `amiSelectorTerms: al2023@latest` | `al2023@v20261210` | `latest` replaces nodes on each AMI release |
| `EC2NodeClass` volume without encryption | Encrypted gp3, as on the managed nodes | Encryption rule |
| Instance profile and roles for dev and prod | Dev only | Prod is not deployed |
| Controller replicas 2 (chart default) | 1 | Dev cost and capacity; a restart pauses provisioning only |

The spec was updated earlier for the IAM policy and the security group selector (uncommitted). It was not updated for the NodePool limits, the AMI alias, the node class volume or the replica count, so it still shows the left-hand values there.

## Verification evidence

Verified in dev on 2026-12-17 and 2026-12-18.

**Terraform.** The saved plan of 20 additions was applied: 20 added, 0 changed, 0 destroyed. The role trust, the four attached policies, the instance profile, the queue and its policy, and the four enabled rules with one target each were checked against AWS afterwards.

**Installation.** Controller 1/1 Running with no restarts, 4 Karpenter CRDs, IRSA annotation on the service account. The `EC2NodeClass` and `NodePool` both reported `Ready`, with every node class condition true. The controller log showed 0 errors, 0 warnings and 0 AccessDenied responses over the whole run, including the instance-profile checks that run without write permissions.

**Scale-up.** One pod requesting 2500Mi memory and 100m CPU, in a temporary namespace, with the NodePool taint toleration. No managed node had enough unrequested memory (the most was 2160Mi).

| Time (UTC, 2026-12-17) | Controller log message |
|------------------------|------------------------|
| 22:39:27 | `found provisionable pod(s)`, then `computed new nodeclaim(s) to fit pod(s)` |
| 22:39:27 | `created nodeclaim` `default-wbdt6`: requests 300m CPU, 2732Mi memory, 5 pods; instance type `t4g.medium` |
| 22:39:29 | `launched nodeclaim` (instance `i-0d6de638c67f9d4ea`, eu-central-1b, On-Demand) |
| 22:39:49 | `registered nodeclaim` |
| 22:40:00 | `initialized nodeclaim` |

The pod was running about 150 seconds after the scale-up request.

**Scale-down.** After the replicas went to 0 and the namespace was deleted at 11:06:33 on 2026-12-18:

| Time (UTC) | Controller log message |
|------------|------------------------|
| 11:07:18 | `disrupting node(s)`, command `Empty ... delete`, savings $0.04 per hour; node tainted |
| 11:07:52 | `deleted node`, then `deleted nodeclaim` `default-wbdt6` |

The instance reached `terminated` about 91 seconds after scale-down. The instance was never terminated by hand.

**After cleanup.** 0 NodeClaims, no test namespace, 3 managed instances running, no unattached volumes or network interfaces, 0 messages in the queue. The 3 managed nodes stayed `Ready`, and the 39 application pods ended with the same names, phases and restart counts as before the test.

## Trade-offs

- **Helm outside Terraform.** Matches how the other controllers are installed and avoids adding two providers. The cost is that the installed version and the Terraform IAM statements can drift apart; the install script and `local.karpenter_version` must change together.
- **Narrow IAM instead of the upstream template.** The controller cannot create or change instance profiles, so the node class must name an existing one. In exchange the role cannot be used to mint new profiles. Karpenter 1.14.5 ran without those permissions in this test.
- **One NodePool of at most one node.** The quota allows nothing more, so the test proves behaviour but gives little capacity headroom.
- **Taint on the NodePool.** Application pods never move to Karpenter nodes by accident, so scale tests cannot disturb them, but this also means Karpenter does not yet relieve real application pressure. Removing the taint is a separate decision.
- **Reusing the node role.** Fewer roles, but anything that can use the managed nodes' permissions has it on Karpenter nodes too.
- **Pinned AMI alias.** Nodes never change unexpectedly, at the cost of a manual bump to take a new AMI.

## Limitations

- **Start and stop scripts are not verified live.** `scripts/stop-env.sh` now deletes the NodePools and waits for Karpenter instances to terminate before stopping RDS and the node group, and `scripts/start-env.sh` re-applies the node class and NodePool. Both were tested only against stubbed `aws` and `kubectl` commands. A live run would stop RDS and the nodes, so it has not been done.
- **Interruption-event delivery is not verified.** The queue, its policy and the four rules exist, and the controller started its interruption controller. No Spot, rebalance, health or state-change event was observed being consumed: the logs contain no message-handling lines, and the queue was empty when checked. A real test needs a Spot interruption (PETPLAT-74) or a simulated event.
- **On-Demand only.** Spot behaviour and the Spot service-linked role are untested.
- **Cleanup depends on API access.** After the operator's public IP changed, the cluster endpoint was unreachable for about 12 hours and the test node ran until access was restored (about $0.50). The allow-list procedure is in the runbook.
- **Not verified:** a node group deletion's effect on the shared access entry, scale-up on `t4g.small`, behaviour under the real quota limit, and any upgrade path from 1.14.5.
- **`start-env.sh` node counts** (desired 2, maximum 3) still differ from Terraform (3 and 4). This predates Karpenter.
- **Production** has no Karpenter resources.

## Status review

**Moved from Proposed to Accepted for dev.** The decisions (version, IAM boundary, reuse of the node role, installation outside Terraform, On-Demand only, the 2 vCPU limit) are implemented and the end-to-end path has worked: provision on demand, consolidate when empty and terminate, with clean logs and no effect on existing workloads. None of the open items above contradicts a decision; they are verification gaps.

Treat it as accepted *for dev*. It should be reviewed again when the live start and stop run is done, when interruption events are tested with PETPLAT-74, and before any prod use.

## Consequences

- Before any `NodePool` exists in an environment, the stop script must remove Karpenter nodes first, as `scripts/stop-env.sh` now does for dev. The same applies before `terraform destroy`: delete the NodePools and wait for the instances to disappear, or they keep running and billing outside Terraform.
- Karpenter nodes depend on the access entry EKS created for the node role. Whether deleting the managed node group removes it is not verified.
- A Karpenter node uses the quota headroom a node group rolling update may need.
- A version change means updating `local.karpenter_version`, the chart checksums in `scripts/install-karpenter.sh` and the policy statements together.
- If the operator's IP changes, `kubectl` and the stop script cannot reach the cluster; update the allow-list first (runbook, "Update the operator CIDR").
