# GitHub Actions OIDC Federation to AWS

**Last Updated:** 2026-12-15
**Purpose:** How GitHub Actions in the application repository gets AWS access to push images to ECR without long-lived keys: the trust relationship, the permissions, the one-time setup, the GitHub Secrets and troubleshooting. Covers PETPLAT-52.

**Status (2026-12-07): deployed to AWS. The first successful GitHub Actions authentication with the role has not been demonstrated.**
- **Deployed.** The IAM OIDC provider (`token.actions.githubusercontent.com`) and the role `petclinic-github-actions-role` with its inline ECR push policy exist in account `008093101263`. They were created by the Dev root from a reviewed saved plan (3 resources added, none changed or destroyed). Before the apply, a read-only check found no existing GitHub OIDC provider in the account.
- **Trust policy verified.** The role's trust policy was read back from AWS (read-only) and matches the intended configuration: the GitHub OIDC provider as the only principal, audience `sts.amazonaws.com`, the single immutable subject in [section 2](#2-trust-relationship), and `StringEquals` only. This verified the policy text, not a real GitHub token.
- **Not demonstrated.** No GitHub Actions run has assumed the role or pushed an image to ECR. The first run of the build workflow failed at startup because of the repository's action allowlist restrictions (reported; the allowlists were corrected afterwards), and a successful rerun is pending.
- **Read back (2026-12-15, read-only).** The inline policy in AWS had one more action than Terraform: `ecr:BatchGetImage`, added by hand on 2026-12-08 ([section 3](#3-permissions)). It is now in the module. The policy has not been exercised by a push.
- **Secrets.** The GitHub Secrets are reported as configured in the application repository ([section 5](#5-github-secrets)). Their values have not been independently verified.

## Table of Contents

1. [What this sets up](#1-what-this-sets-up)
2. [Trust relationship](#2-trust-relationship)
3. [Permissions](#3-permissions)
4. [Setup procedure](#4-setup-procedure)
5. [GitHub Secrets](#5-github-secrets)
6. [Using the role in a workflow](#6-using-the-role-in-a-workflow)
7. [Troubleshooting](#7-troubleshooting)
8. [Limitations and open points](#8-limitations-and-open-points)

## 1. What this sets up

| Item | Value |
|------|-------|
| Terraform module | `terraform/modules/github-oidc/` |
| Wired in | `terraform/environments/dev/main.tf` (`module "github_oidc"`), **Dev only** |
| IAM OIDC provider | `https://token.actions.githubusercontent.com`, audience `sts.amazonaws.com` |
| IAM role | `petclinic-github-actions-role` (AWS account `008093101263`) |
| Application repository (where the build workflow runs) | `Tonia-onyeka/spring-petclinic-microservices` |
| Platform repository | `Tonia-onyeka/petclinic-platform` |
| Terraform output | `github_actions_role_arn` (the role ARN, not a secret) |
| Tests | `terraform/modules/github-oidc/tests/github_oidc.tftest.hcl` (plan-only, no AWS access) |

A workflow job asks GitHub for a short-lived OIDC token and exchanges it with AWS STS for temporary credentials of this role. No access key exists. See [technical-spec.md](technical-spec.md#cicd-pipeline) for the CI design.

The role name has no environment segment (`petclinic-github-actions-role`, not `petclinic-{env}-...`) because the spec fixes it. It is tagged `Environment=dev` because it is created by the Dev root and can only push to Dev repositories.

## 2. Trust relationship

| Condition | Value | Operator |
|-----------|-------|----------|
| Principal (federated) | the GitHub OIDC provider of the account | |
| Action | `sts:AssumeRoleWithWebIdentity` | |
| `token.actions.githubusercontent.com:aud` | `sts.amazonaws.com` | `StringEquals` |
| `token.actions.githubusercontent.com:sub` | `repo:Tonia-onyeka@70706292/spring-petclinic-microservices@1456460333:ref:refs/heads/main` (immutable format, verified, see below) | `StringEquals` |

- **Only pushes to `main` of the application repository** can assume the role. Pull request runs, other branches, tags and runs of other repositories cannot. There is no wildcard and no `StringLike`.
- The module rejects wildcards in the repository, branch and subject variables, and the tests assert the exact values.
- **Matching is case-sensitive.** The owner and repository names must be spelled as GitHub issues them in the `sub` claim.
- **Immutable subject format (verified 2026-12-07).** According to GitHub's documentation, repositories created after 2026-07-15, and repositories that opt in, use the format `repo:OWNER@OWNER-ID/REPO@REPO-ID:ref:refs/heads/BRANCH`. For the application repository, GitHub's read-only API reported: created 2026-11-13, repository ID `1456460333`, owner ID `70706292` (a user account), `use_immutable_subject: true`, and `use_default: true` (no custom claim template). Its subject for `main` is therefore `repo:Tonia-onyeka@70706292/spring-petclinic-microservices@1456460333:ref:refs/heads/main`. The traditional form `repo:Tonia-onyeka/spring-petclinic-microservices:ref:refs/heads/main` does **not** match it. This was read from GitHub's configuration; no workflow token was decoded.
- **How the Dev environment supplies it.** The module default builds the traditional subject, so the Dev root passes the module variable `github_subject` through its own variable of the same name (`terraform/environments/dev/variables.tf`, `main.tf`). The exact subject is set as `github_subject = "..."` in the git-ignored `terraform/environments/dev/terraform.tfvars`, not as a default in committed Terraform. Only this single subject is trusted; the traditional form is not added as an alternative. If `github_subject` is left unset, the role trusts the traditional subject and every workflow run is denied.
- **The plan does not show the subject.** The trust policy contains the provider ARN, which is unknown until the provider is created, so a plan prints the policy as known after apply. Confirm it after the apply with the read-only check in [section 4](#4-setup-procedure), step 6.
- A repository rename or transfer changes the owner or repository name in the subject and breaks the trust until it is updated. The numeric IDs do not change.

## 3. Permissions

The role has one inline policy, `petclinic-github-actions-role-ecr-push`.

| Statement | Actions | Resource |
|-----------|---------|----------|
| `EcrRegistryLogin` | `ecr:GetAuthorizationToken` | `*` |
| `EcrPushToServiceRepositories` | `ecr:BatchCheckLayerAvailability`, `ecr:InitiateLayerUpload`, `ecr:UploadLayerPart`, `ecr:CompleteLayerUpload`, `ecr:PutImage`, `ecr:BatchGetImage` | the 8 exact ARNs of the `petclinic-dev/{service}` repositories, taken from the `ecr` module output `repository_arns` |

**Documented exception to least privilege:** `ecr:GetAuthorizationToken` does not support resource-level permissions in IAM, so it must be allowed on `Resource: "*"`. The action only returns a registry login token and does not allow any image to be read or changed by itself. Every action that can change an image is limited to the exact repositories.

Not granted: any image read action other than `ecr:BatchGetImage` on the 8 repositories, delete actions, repository creation or policy changes, Terraform state access (S3, DynamoDB), EKS or Kubernetes access, and any Prod repository. CI never runs Terraform or `kubectl`.

The repository list is validated: only `arn:aws:ecr:...:repository/petclinic-dev/...` ARNs, no wildcards, not empty. A Prod role would need its own list.

**`ecr:BatchGetImage` (added by hand, now in Terraform):** the permission was added to the live policy in the AWS console on 2026-12-08 (CloudTrail `PutRolePolicy`, by the bootstrap IAM user), not through Terraform, and is reconciled into the module so that the next apply does not remove it. Whether CI needs it is **not confirmed**: the build workflow only runs `docker push` and never pulls, and no `BatchGetImage` call by the role was found in a limited CloudTrail search. It lets the role read images in the same 8 repositories. To drop it, check that a push succeeds without it, then remove it from the module and its test in a reviewed change. Do not widen the resource scope.

## 4. Setup procedure

**Status (2026-12-07):** steps 1 to 4 were carried out for the Dev environment: the provider check (it was absent), the module tests, a reviewed saved plan and its apply, and reading the role ARN. Of step 6, the read-only trust policy check was done; the inline policy check (`list-role-policies`) and the first build workflow run were not. Step 5 (the GitHub Secrets) is reported done and is unverified. Keep the procedure for a rebuild or for another account. Run the Terraform steps from the repository root, with an AWS profile for account `008093101263`, and follow the project's plan-then-apply rule.

**Time:** about 15 minutes. **Who:** a DevOps engineer with IAM create permissions in the account.

1. **Check whether the GitHub OIDC provider already exists** (read-only). An account can hold only one provider for this URL.
   ```bash
   export AWS_PROFILE=petclinic-bootstrap AWS_REGION=eu-central-1
   aws iam list-open-id-connect-providers --query 'OpenIDConnectProviderList[].Arn' --output text
   ```
   - If the output contains `arn:aws:iam::008093101263:oidc-provider/token.actions.githubusercontent.com`, set the Dev root variable `github_oidc_provider_arn` to that ARN (for example `export TF_VAR_github_oidc_provider_arn=...`, or in an uncommitted tfvars file), so the module reuses it. Otherwise the apply fails with `EntityAlreadyExists`.
   - If it is absent, leave the module as it is: it creates the provider.
2. **Run the module tests** (plan-only, no AWS access):
   ```bash
   terraform -chdir=terraform/modules/github-oidc init -backend=false
   terraform -chdir=terraform/modules/github-oidc test
   ```
3. **Plan, review, apply** the Dev root with a saved plan. First make sure `github_subject` is set in the git-ignored `terraform/environments/dev/terraform.tfvars` to the immutable subject in [section 2](#2-trust-relationship).
   ```bash
   terraform -chdir=terraform/environments/dev init -input=false -backend-config="bucket=petclinic-terraform-state-008093101263"
   PLAN_FILE="plan-github-oidc-$(date -u +%Y%m%dT%H%M%SZ).out"
   terraform -chdir=terraform/environments/dev plan -input=false -out="$PLAN_FILE"
   ```
   Review: expected additions are the OIDC provider (unless reused), the role and its inline policy, and nothing else. Then, after approval:
   ```bash
   terraform -chdir=terraform/environments/dev apply "$PLAN_FILE"
   ```
4. **Read the role ARN** (not a secret):
   ```bash
   terraform -chdir=terraform/environments/dev output -raw github_actions_role_arn
   ```
5. **Set the GitHub Secrets** in the application repository ([section 5](#5-github-secrets)).
6. **Verify** with the first run of the build workflow (PETPLAT-49), or with read-only checks:
   ```bash
   aws iam get-role --role-name petclinic-github-actions-role --query 'Role.AssumeRolePolicyDocument'
   aws iam list-role-policies --role-name petclinic-github-actions-role
   ```

**Rollback:** remove the `module "github_oidc"` block and the output, and apply a reviewed plan. This deletes the role. If the module created the provider, it deletes the provider too, so first make sure nothing else in the account uses it.

## 5. GitHub Secrets

Set these in the **application repository** (`Tonia-onyeka/spring-petclinic-microservices`), under Settings, Secrets and variables, Actions. The platform repository's tag-update workflow uses only the built-in `GITHUB_TOKEN` (commit and push) and needs no AWS secret.

| Secret | Value | When |
|--------|-------|------|
| `AWS_ACCOUNT_ID` | `008093101263` (used to build the ECR registry URL) | now |
| `AWS_ROLE_ARN` | the Terraform output `github_actions_role_arn` | **after the role is created** (section 4, step 4) |
| `PLATFORM_REPO_TOKEN` | token for the cross-repository dispatch (PETPLAT-49) | before the first run that dispatches |

**The AWS region is not a GitHub Secret.** The build workflow sets `AWS_REGION: eu-central-1` as a workflow environment value and passes it to the `ecr-login` action. These three secrets are the names configured in the application repository (reported); their values have not been independently verified.

The account ID is documented in this guide. The role ARN is a Terraform output and is not recorded in the repository. `PLATFORM_REPO_TOKEN` is a secret value and must never be recorded in the repository. The account ID and role ARN are identifiers rather than credentials, but the project keeps them as GitHub Secrets, as the spec lists.

### `PLATFORM_REPO_TOKEN`

The build workflow runs in the application repository and fires a `repository_dispatch` event (`app-image-built`) at the platform repository. `GITHUB_TOKEN` cannot do that across repositories, so a separate token is needed. It is a **long-lived credential** and the one exception to the "no long-lived credentials" rule, so keep its reach small.

| Item | Guidance |
|------|----------|
| Type | A fine-grained personal access token (or a GitHub App installation token) |
| Repository access | **Only** `Tonia-onyeka/petclinic-platform` |
| Minimum permission | Repository permission **Contents: Read and write** (plus the automatic read-only Metadata). Nothing else. **Not yet verified:** the permission or scope that GitHub's "Create a repository dispatch event" endpoint requires has not been checked against GitHub's current documentation. Verify it before creating the token and grant no more than the endpoint requires |
| Expiry | Set one, no more than 90 days |
| Storage | Only as a GitHub Secret of the application repository. Never in a file, a workflow or Terraform |
| Rotation | Create the new token, update the Secret, run the build workflow once to confirm the dispatch works, then revoke the old token. Rotate before expiry and whenever someone who had access leaves |
| Failure signs | `401` or `403` or `404` from the dispatch call: expired token, revoked token or wrong repository access |

A GitHub App avoids a personal token tied to one account, and its tokens expire quickly. Consider it if this pipeline outlives the project.

## 6. Using the role in a workflow

The workflows are implemented (PETPLAT-49, PETPLAT-50 and PETPLAT-53): `build-push.yml` and the `ecr-login` composite action in the application repository, and `update-image-tags.yml` and `update-tags.yml` in the platform repository. They are written and checked statically only. **No successful GitHub Actions authentication with the role, no ECR push and no end-to-end run has been demonstrated.** The first run of the build workflow failed at startup because of action allowlist restrictions (reported; since corrected), and a successful rerun is pending. The AWS side is deployed (see the status banner), while the workflow execution is unverified.

The build job uses the role through the `ecr-login` composite action and needs the `id-token: write` permission:

```yaml
env:
  AWS_REGION: eu-central-1   # a workflow value, not a GitHub Secret

jobs:
  build:
    permissions:
      id-token: write   # request the OIDC token
      contents: read    # checkout
    steps:
      - uses: actions/checkout@v4   # a local action is read from the checked-out files
      - uses: ./.github/actions/ecr-login   # runs aws-actions/configure-aws-credentials and amazon-ecr-login
        with:
          role-to-assume: ${{ secrets.AWS_ROLE_ARN }}
          aws-region: ${{ env.AWS_REGION }}
```

The actions are referenced by version tag (`@v4`, `@v2`), not by commit SHA.

## 7. Troubleshooting

| Symptom | Likely cause | Fix |
|---------|--------------|-----|
| `Not authorized to perform sts:AssumeRoleWithWebIdentity` | The `sub` claim differs from the trusted subject: the run is not a push to `main`, the repository name differs in case, the repository was renamed or transferred, or it uses the immutable subject format | Check the run's branch and event. Compare the subject in the role's trust policy with what GitHub issues, and set `github_subject` if needed |
| Same error, on a pull request or tag run | By design: only pushes to `main` are trusted | Run the job from `main`. Do not widen the trust to a wildcard |
| `Credentials could not be loaded` or no token | The job lacks `permissions: id-token: write` | Add it to the workflow or job |
| `Incorrect token audience` | The `aud` claim differs from `sts.amazonaws.com` | Do not set a custom audience on the action |
| `EntityAlreadyExists` on apply (OIDC provider) | The provider already exists in the account | Set the Dev variable `github_oidc_provider_arn` to the existing ARN and plan again |
| `AccessDeniedException` on `ecr:GetAuthorizationToken` | The policy was changed or detached | Re-apply the module |
| `AccessDenied` on `ecr:PutImage` or layer upload | The repository is not in the list, for example a Prod repository or a new service | Add the exact ARN through the `ecr` module output. Do not use a wildcard |
| `AccessDenied` on `ecr:BatchGetImage` | The policy was changed or the manual addition was lost (see section 3) | Re-apply the module, which now includes the action for the same repositories |
| Dispatch call returns 401, 403 or 404 | `PLATFORM_REPO_TOKEN` expired, revoked or lacks access to the platform repository | Rotate the token (section 5) |

## 8. Limitations and open points

- **Deployed, not yet exercised.** The provider and the role exist in AWS (applied 2026-12-07 from the Dev root), and the trust policy was verified. No workflow has authenticated with the role yet. The GitHub Secrets are reported configured, with unverified values.
- **Provider.** No GitHub OIDC provider existed in the account before the apply, so the Dev root created it, and `github_oidc_provider_arn` stays unset.
- **Dev only.** No Production IAM resources were created. A Prod role would reference the provider by `oidc_provider_arn` rather than create a second one, and would use the Prod repositories.
- **One account-wide provider.** Destroying the Dev root's module removes a provider that the module created, which would break any role that uses it.
- **The workflow location is not final.** The backlog places `build-push.yml` in the application repository, and the trust is built for that repository. If the workflow moves, the subject must change.
- **ADR-0005 (GitHub Actions with OIDC) is listed as Accepted in the spec's ADR index, but there is no file** `docs/adr/0005-github-actions-oidc.md`. It has not been created here.
- **The secret names differ in another document.** The technical spec's GitHub Secrets table now matches section 5: `AWS_ROLE_ARN`, `AWS_ACCOUNT_ID` and `PLATFORM_REPO_TOKEN`, with the region as a workflow value. `.claude/rules/pipelines.md` has not been updated and still lists `AWS_REGION` and `ECR_REGISTRY` as secrets, without `AWS_ACCOUNT_ID` and `PLATFORM_REPO_TOKEN`.
