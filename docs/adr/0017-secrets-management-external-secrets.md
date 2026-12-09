# ADR-0017: Application secrets and External Secrets Operator

**Last Updated:** 2026-11-27
**Purpose:** Records how non-RDS secrets are created without storing their values in Terraform state, how External Secrets Operator (ESO) is installed and authorised, and where this differs from the spec and backlog (E-7).

**Status:** Proposed
**Date:** 2026-11-26
**Related:** [Secrets Management (spec)](../technical-spec.md#secrets-management), [IRSA Roles (spec)](../technical-spec.md#irsa-roles), [secrets-management.md](../secrets-management.md), [ADR-0015](0015-rds-backup-and-storage-deviations.md), PETPLAT-33 to PETPLAT-37
**Backlog note:** `docs/jira-backlog.md` and `docs/technical-spec.md` are unchanged. Differences are listed under [Deviations](#deviations).

## Table of Contents

1. [Context](#context)
2. [Decision](#decision)
3. [Secret values and Terraform state](#secret-values-and-terraform-state)
4. [Deviations](#deviations)
5. [Consequences](#consequences)

## Context

A Terraform variable marked `sensitive` is only hidden in CLI output. Its value is still written to state and saved plan files when it feeds an ordinary resource argument. The RDS module already avoids this with write-only attributes (ADR-0015). ESO reads Secrets Manager with an IAM role bound to a Kubernetes service account.

## Decision

1. **Write-only secret values.** Secret values are `ephemeral` and `sensitive` variables written through `secret_string_wo`. A `*_version` number controls writing.
2. **Nothing is written by default.** `openai_api_key_version = 0` creates the secret `petclinic/{env}/openai-api-key` without a value. The optional Config Server Git secrets are created only when their version is above 0. No placeholder values are used.
3. **Separate `eso` module** for the IRSA role, like `lb-controller`. The role may call `GetSecretValue` and `DescribeSecret` on the **exact ARNs** of that environment's secrets. The module rejects wildcards and other environments' paths.
4. **No `kms:Decrypt`.** All secrets use the AWS managed key `aws/secretsmanager`. Whether decryption works without an explicit permission is confirmed only when ESO first reads a secret.
5. **ESO v2.13.0**, installed with `kubectl apply` of the upstream release manifest (checksum-pinned, not copied into the repository), rendered into `external-secrets` with Kustomize. It is the newest release whose support matrix lists Kubernetes 1.36; later releases list 1.37.
6. **One base, two overlays.** `k8s/base/external-secrets/` holds neutral manifests with `ENV` placeholders; `k8s/overlays/{dev,prod}/external-secrets/` set namespace, secret paths and role. The base cannot be applied by mistake.
7. **The ClusterSecretStore is limited** to the environment's application namespace. Its service account is separate from the operator's own accounts and is mounted by no pod.

## Secret values and Terraform state

| Risk | State of this design |
|---|---|
| Value in state or saved plan | Not stored: `ephemeral` variable and write-only attribute. The AWS provider also leaves `secret_string` empty when a version was written this way (provider 5.100.0 source) |
| `terraform import` of a secret version | **Do not import** `aws_secretsmanager_secret_version`: an import has no write-only marker and can store the value in state |
| The Terraform principal reads values | The provider reads the secret version during refresh, so whoever runs Terraform needs `GetSecretValue` |
| Values in tfvars, shell history or logs | Pass values only as `TF_VAR_*` environment variables, read without echo ([procedure](../secrets-management.md#write-or-rotate-the-openai-api-key)) |
| Debug logging | `TF_LOG` can log API requests. Never enable it while a secret value is supplied |
| Copies in the cluster | ESO creates ordinary Kubernetes Secrets. Anyone who can read Secrets in the namespace, or create pods there, can read them. EKS encrypts them at rest with an AWS owned key (ADR-0014) |

## Deviations

| Source | Says | Implemented | Reason |
|---|---|---|---|
| Spec, ClusterSecretStore | `external-secrets.io/v1beta1` | `external-secrets.io/v1` | ESO 2.13.0 does not serve `v1beta1` |
| PETPLAT-37 and spec IRSA table | Resource `...:secret:petclinic/*` | Exact ARNs per environment | `petclinic/*` would let Dev read Prod secrets in the same account |
| PETPLAT-37 | `kms:Decrypt` if a custom key is used | Not granted | No custom key |
| Spec, `secrets` inputs | `openai_api_key` without default | Default `null`, plus version numbers | Plans must work before a key exists; no invented value |
| Spec, `secrets` outputs | `openai_secret_arn` | Also name, Git secret ARNs and a list | PETPLAT-33 asks for each ARN |
| Spec, module list | No `eso` module | `terraform/modules/eso/` | IRSA roles are created by their own stories |
| CLAUDE.md labels | `managed-by=Helm` | `kubectl` on authored manifests; upstream manifest keeps its own labels | `.claude/rules/kubernetes.md` |
| Project rule | Liveness and readiness probes | Upstream probes unchanged | Third-party workloads, not Spring Boot |

## Consequences

**Positive**
- Secret values are absent from Git, state and plan files.
- Each environment's operator can read only its own secrets.

**Negative / obligations**
- While a `*_version` is above 0, **every plan and apply needs the value again** (the provider requires `secret_string_wo`). A saved plan also needs it at apply time. Changing the value without increasing the version writes nothing.
- Setting the OpenAI version back to 0 removes the Terraform version resource but leaves the value in AWS. Setting the Git version to 0 deletes both Git secrets.
- Adding a secret means changing Terraform too, so the role's ARN list includes it.
- ESO supports only its newest release: **2.13.0 receives no further fixes**. Moving to a newer one means accepting a release listed only for Kubernetes 1.37, or upgrading the cluster.
- ESO's own controller can read and write Secrets cluster-wide (upstream RBAC).
- The same controller role (`external-secrets-controller`) may **create a token for any service account** in the cluster (`serviceaccounts/token`, no `resourceNames`). Whoever can create or change a `ClusterSecretStore` can point it at another service account, including one bound to a more privileged IAM role. Upstream also ships `external-secrets-edit`, aggregated into the `admin` and `edit` ClusterRoles, which may write `ClusterSecretStore`: **never grant `admin` or `edit` through a ClusterRoleBinding** to anyone who is not a platform administrator. Limiting the token rule to `external-secrets-sa` with a patch is possible but not done; it changes upstream RBAC and is untested.
- The ESO admission webhooks apply cluster-wide with `failurePolicy: Fail`. While the single webhook pod is unavailable, no ESO store or ExternalSecret can be created, updated or deleted. `Ignore` would avoid that and lose validation; the upstream setting is kept.
- Three more pods on small nodes (check free pod slots before installing); memory requests are raised to 128Mi each. A single replica of each means no redundancy.
- Each secret costs about USD 0.40 per month.
