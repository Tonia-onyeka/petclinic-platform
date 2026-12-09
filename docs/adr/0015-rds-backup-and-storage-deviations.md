# ADR-0015: RDS backup retention, storage autoscaling and deletion protection deviations

**Last Updated:** 2026-12-05
**Purpose:** Records where the RDS configuration for Epic 5 differs from the RDS Database table in `docs/technical-spec.md`, and why, so the spec table, the backlog and the Terraform code can be reconciled later.

**Status:** Accepted
**Date:** 2026-11-25
**Related:** [RDS Database (spec)](../technical-spec.md#rds-database), PETPLAT-22, PETPLAT-25, PETPLAT-26, PETPLAT-27, Terraform module `terraform/modules/rds/`, `terraform/environments/{dev,prod}/main.tf`
**Backlog note:** `docs/jira-backlog.md` and `docs/technical-spec.md` are unchanged. This ADR is the only record of the differences.

## Table of Contents

1. [Context](#context)
2. [Decision](#decision)
3. [Account plan update (2026-12-05)](#account-plan-update-2026-12-05)
4. [Consequences](#consequences)
5. [Verification](#verification)

## Context

- The spec RDS table gives the same values for both environments: 7-day backup retention, skip final snapshot `true`, deletion protection `false`, and maximum allocated storage 20 GB (equal to the 20 GB allocated, so no autoscaling headroom).
- The backlog differs from the spec table: PETPLAT-22 asks for storage autoscaling to be enabled, PETPLAT-25 asks for 7-day dev backups, and PETPLAT-27 asks for 30-day prod backups and `skip_final_snapshot = false`.
- The dev instance could not be created with 7-day retention. AWS returned `FreeTierRestrictionError` ("the specified backup retention period exceeds the maximum available to free tier customers") because the AWS account is on the Free account plan. AWS does not publish the cap. A retention of 1 day was accepted, and the cap in between was not probed.
- The account plan was not upgraded. The Free plan also ends on 2027-01-05 (six months after creation, or when its credits are used up).

## Decision

| Setting | Spec table | Backlog | Decision |
|---------|------------|---------|----------|
| Dev backup retention | 7 days | 7 days (PETPLAT-25) | **1 day**, because of the Free plan restriction. Restore to 7 days after the account plan is upgraded. |
| Prod backup retention | 7 days | 30 days (PETPLAT-27) | **30 days**, as the backlog says. |
| Prod final snapshot | skip (`true`) | do not skip (`false`) | **Do not skip**: a final snapshot is taken on deletion. |
| Dev final snapshot | skip (`true`) | skip (`true`) | Skip, as specified. |
| Maximum allocated storage, dev and prod | 20 GB | autoscaling enabled | **100 GB** in both, so autoscaling is enabled. Storage is only billed if the disk actually grows. Allocated storage stays 20 GB. |
| Prod deletion protection | `false` | not specified | **`true`**. The spec's own cost note recommends deletion protection for real production. Dev stays `false`. |
| Master password | generated with `random_password` | `random_password` resource, with the secret values "not in Terraform state as plaintext" (PETPLAT-23) | **Ephemeral `random_password`**, written through the Terraform write-only attributes `password_wo` (RDS) and `secret_string_wo` (Secrets Manager). The password values are kept out of Terraform state and saved plans. Both attributes are driven by one `password_version` variable. |

The module also rejects a backup retention of 0, so backups and point-in-time restore cannot be switched off by a typo. The final snapshot name takes an optional suffix (`final_snapshot_suffix`) so a later deletion does not collide with an earlier final snapshot.

A new password is generated on every Terraform run and is sent to RDS and to Secrets Manager only when `password_version` changes. After any partial or interrupted apply, increment `password_version` and apply the database and Secrets Manager updates together in one run, so both receive the same password. Dev needed this: its secret and its database password were created in separate applies and diverged, and bumping `password_version` from 1 to 2 resynchronized them.

## Account plan update (2026-12-05)

The project owner confirmed on 2026-12-05 that the AWS account has been upgraded to the Paid plan and that advanced features have been activated. This is the owner's statement; it has not been verified against AWS.

- **The Free-plan restriction in Context is now historical.** The `FreeTierRestrictionError` was observed on 2026-11-25, on the Free plan. It is recorded here as history and is not deleted.
- **Fresh AWS verification is required before any prod apply.** It has not been confirmed that AWS accepts a 30-day backup retention on this account under the Paid plan. Do not treat the plan upgrade as proof. Confirm acceptance with a new prod plan and the first prod apply, and record the result here. If AWS still rejects 30 days, stop and obtain an approved lower value recorded in this ADR; do not lower it silently.
- **Approved prod RDS requirements are unchanged:**

| Setting | Prod value |
|---------|------------|
| Backup retention | 30 days |
| `skip_final_snapshot` | `false` |
| Deletion protection | `true` |
| Allocated storage | 20 GB |
| Maximum allocated storage (autoscaling) | 100 GB |
| Multi-AZ | Single-AZ (`multi_az = false`) |

- **Dev is unchanged by this update.** Dev still has 1-day retention. Restoring dev to 7 days is a separate change that needs its own AWS verification.

## Consequences

- **Dev has 1 day of restore history**, not 7. This is below the PETPLAT-25 acceptance criterion and the spec table. It is accepted for a rebuildable dev environment.
- **Prod's 30-day retention cannot be applied while the account is on the Free plan**, because it exceeds the same limit. Before any prod apply, the account plan must be upgraded or a lower prod value approved and recorded here. Prod has been validated only; it has not been planned against AWS or applied. *(Historical, as of 2026-11-25. The account has since been reported upgraded; see [Account plan update](#account-plan-update-2026-12-05). Fresh AWS verification is still required before prod apply.)*
- **Upgrading the plan has billing consequences** (pay-as-you-go with no hard spending cap; remaining credits carry over until they expire) and cannot be assumed reversible. It is the account owner's decision.
- **Prod deletion protection means a destroy fails** until `deletion_protection` is set to `false` and applied. This is intended.
- **The spec table and the backlog still show the old values.** They should be updated to match this ADR, or this ADR superseded, when the account plan changes.
- **Storage autoscaling to 100 GB** can raise cost only if the database grows beyond 20 GB, which is not expected for this data set.
- **Superseded on 2026-12-05: the three EKS inputs are now populated.** Prod `terraform.tfvars` now sets `public_access_cidrs`, `access_entries` and `addon_versions`, so a full prod plan no longer needs temporary values. The two add-on versions previously awaiting confirmation were confirmed on 2026-12-05 from `aws eks describe-addon-versions` output for Kubernetes 1.36 in `eu-central-1`, run independently by the project owner: `aws_ebs_csi_driver = v1.69.0-eksbuild.1` and `vpc_cni = v1.23.3-eksbuild.2`. This records the versions only; it does not mean the prod add-ons have been deployed. The original 2026-11-25 statement follows:
- **(Historical) Prod `terraform.tfvars` lacked three required EKS inputs:** `public_access_cidrs`, `access_entries` and `addon_versions`. They have no defaults and must be supplied before a full prod plan or apply; without them `terraform plan` stops at input validation. The prod plan reviewed on 2026-11-25 used temporary values passed from a separate variable file (see Verification).

## Verification

- Dev (live, 2026-11-25): backup retention 1 day, allocated 20 GB, maximum 100 GB, encrypted, not publicly accessible, deletion protection off.
- Prod: a full plan (no `-target`) was generated and reviewed on 2026-11-25: 62 resources to add, 0 to change and 0 to destroy. Temporary values were supplied for the three required EKS inputs (`public_access_cidrs`, `access_entries`, `addon_versions`) from a variable file kept outside the project configuration. The plan was reviewed but never applied, and prod remains undeployed.
