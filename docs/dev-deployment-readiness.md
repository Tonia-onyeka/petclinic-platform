# Dev Deployment Readiness (PETPLAT-48)

**Last Updated:** 2026-12-11
**Purpose:** Current status of the Dev deployment, plus the original PETPLAT-48 record of what had to be true before the 8 services were deployed to `petclinic-dev` and how each acceptance criterion would be verified (kept as historical sections).

**Current status (2026-12-11):**

| Environment | State |
|-------------|-------|
| Dev | **Deployed and managed through Argo CD** (Helm chart, auto-sync with prune and self-heal). Seven of the eight Dev applications passed the final status check, **Synced and Healthy**. `genai-service-dev` is a known exception: OutOfSync / Missing because the `openai-api-key` Kubernetes secret is not configured. **Not all eight Dev applications are healthy.** The deployment and rollback test is in [End-to-end GitOps test (PETPLAT-116)](#end-to-end-gitops-test-petplat-116) |
| Prod | **Manifests prepared, not applied, not deployed** (deferred for cost). See [argocd.md](argocd.md) |

**Epic 17 (GitOps with Argo CD) status:**

| Ticket | Scope | Status |
|--------|-------|--------|
| PETPLAT-112 | Argo CD installation and setup | Completed |
| PETPLAT-113 | Dev GitOps configuration (Dev Applications) | Completed |
| PETPLAT-114 | Production GitOps configuration | Completed as **prepared manifests only**: not applied to the cluster, nothing deployed to Prod |
| PETPLAT-115 | Argo CD RBAC | Completed |
| PETPLAT-116 | End-to-end Dev GitOps test (deployment and rollback of `admin-server`) | Completed ([results](#end-to-end-gitops-test-petplat-116)). Dev only; it did not test Prod and did not validate the CI image-update workflow |

**Historical status (2026-11-27): not ready, nothing deployed.** This was the state when the rest of this document was first written (AWS and the EKS cluster were not contacted then). Parts of the document that still describe that state are labelled "historical" and must not be read as the current state. Statuses marked "unverified" mean exactly that.

**Related:** [argocd.md](argocd.md), [helm-guide.md](helm-guide.md), [kubernetes-overlays.md](kubernetes-overlays.md), [runbook.md](runbook.md), [secrets-management.md](secrets-management.md), [database-initialization.md](database-initialization.md)

## Table of Contents

1. [Current Dev deployment path](#current-dev-deployment-path)
2. [End-to-end GitOps test (PETPLAT-116)](#end-to-end-gitops-test-petplat-116)
3. [Prerequisite checklist (historical, superseded)](#prerequisite-checklist-historical-superseded)
4. [Capacity (historical)](#capacity-historical)
5. [CI image scanning (PETPLAT-105)](#ci-image-scanning-petplat-105)
6. [Image Tag Update Mechanism (PETPLAT-87)](#image-tag-update-mechanism-petplat-87)
7. [Historical: Kustomize deployment order (superseded)](#historical-kustomize-deployment-order-superseded)
8. [Acceptance criteria and checks (historical criteria)](#acceptance-criteria-and-checks-historical-criteria)

## Current Dev deployment path

**Dev is deployed with Argo CD and Helm, not with Kustomize.** Argo CD deploys from `helm/petclinic-service/` with `helm-values/{service}.yaml` and `helm-values/dev.yaml`. A change reaches Dev through a Git commit to those files, and the Dev Applications auto-sync (prune and self-heal). The Application manifests are in `k8s/argocd/applications/dev/`. In PETPLAT-116 the live Application required a manual `kubectl apply` after its Git manifest changed. Procedures: [argocd.md](argocd.md), [runbook](runbook.md), [helm-guide.md](helm-guide.md#6-argocd-integration). Prod is not deployed: its manifests are prepared and not applied.

## End-to-end GitOps test (PETPLAT-116)

Dev only, `admin-server` only. The Dev-only deployment and rollback test **completed successfully**. It is not a Production deployment or rollback, and `genai-service` was excluded.

| Step | Result |
|------|--------|
| Original image tag | `e8b747a` |
| Test image tag | `ad6ed36` |
| Deployment commit | `70aa1b3` "Test Dev GitOps deployment". The tag was overridden temporarily through `helm-values/admin-server-dev.yaml`, added to the Dev Application manifest |
| Render checks | `helm template` produced the expected ECR image. `helm lint` passed |
| Applying the Application change | The live Application required a manual `kubectl apply` after its Git manifest was changed |
| Sync | Argo CD auto-synced the change. The Deployment ran `ad6ed36` and the pod was `1/1 Running` (Ready, 0 restarts) |
| Rollback commit | `4c747cf` "Test Dev GitOps rollback". Image reverted to `e8b747a`. Argo CD synced the rollback and reported Synced and Healthy. The Deployment returned to `e8b747a` and the replacement pod was `1/1 Running` (Ready, 0 restarts) |
| Cleanup commit | `4f8bd4c`, pushed. Removed `helm-values/admin-server-dev.yaml`, restored the Application manifest to its two value files (`../../helm-values/admin-server.yaml`, `../../helm-values/dev.yaml`), and the user manually applied the restored manifest to the live cluster. Final image `e8b747a` |

Functional checks, all completed:

- Admin Server logs show successful Config Server communication.
- Eureka returned HTTP 200 and Admin Server registered with status UP.
- Admin Server started on port 9090.
- The PetClinic homepage was checked in a browser by the user, including the Owners, Vets and Visits pages.

Final Argo CD status: seven Dev applications passed the status check, **Synced and Healthy**: `admin-server-dev`, `api-gateway-dev`, `config-server-dev`, `customers-service-dev`, `discovery-server-dev`, `vets-service-dev`, `visits-service-dev`.

**Known exception:** `genai-service-dev` remains OutOfSync / Missing because the `openai-api-key` Kubernetes secret is not configured. That secret was **not created as part of this test**, GenAI was not deployed, and not all eight Dev applications are healthy.

The Dev-only zero-surge `strategy` (`RollingUpdate`, `maxSurge: 0`, `maxUnavailable: 1`) in `helm-values/dev.yaml` remained in place. The tracked working tree was clean afterwards; the untracked `terraform/modules/eks/.terraform.lock.hcl` is unrelated and was not touched.

## Prerequisite checklist (historical, superseded)

> **Historical and superseded: this is not a list of outstanding work.** It was written before Dev was deployed, to record what had to be true for a deployment that has since happened through Argo CD and Helm. The Status column is what was recorded between 2026-11-27 and 2026-12-07 ("Open", "Unverified" and "Likely blocker" describe that time) and was not re-verified. Rows 4 and 5 describe the Kustomize path, which Dev does not use. The one item that is still genuinely open is row 9: the `openai-api-key` Kubernetes secret is not configured (the GenAI exception).

| # | Item | Story | Status as recorded then (historical) |
|---|------|-------|--------|
| 1 | Dev EKS cluster up, nodes `Ready`, operator access | PETPLAT-16 | Unverified |
| 2 | Enough pod slots and memory ([Capacity](#capacity-historical)) | - | **Likely blocker** |
| 3 | Images for all 8 services in `petclinic-dev` ECR, `linux/arm64` | PETPLAT-85 | Unverified in ECR. Local arm64 images tagged `e8b747a` (application HEAD) exist on one workstation |
| 4 | `<TAG>` replaced in `k8s/overlays/dev/kustomization.yaml` | PETPLAT-85 | Open. **Superseded:** Dev tags now come from `helm-values/{service}.yaml` |
| 5 | `RDS_ENDPOINT_DEV` replaced in the same file | PETPLAT-45 | Open. **Superseded:** the Dev database URL is set in `helm-values/dev.yaml` |
| 6 | RDS `available`, reachable from the nodes | PETPLAT-26 | Recorded as verified from a test pod on 2026-11-25; recheck |
| 7 | Database schema | PETPLAT-24 | Schema recorded as created on 2026-11-25, no seed data. Service connectivity never tested |
| 8 | Terraform `secrets` and `eso` modules applied | PETPLAT-33, 37 | Unverified |
| 9 | OpenAI secret has a value (`openai_api_key_version` above 0) | PETPLAT-33 | Unverified. Without it genai-service cannot start. **Still open:** the `openai-api-key` Kubernetes secret is not configured, so `genai-service-dev` is OutOfSync / Missing |
| 10 | ESO installed and healthy; Dev store and ExternalSecrets applied | PETPLAT-34 | Last recorded (2026-11-26) as not applied |
| 11 | Secrets `rds-credentials` and `openai-api-key` synced | PETPLAT-35, 36 | Open |
| 12 | Nodes can pull `busybox:1.36` from Docker Hub and Config Server can reach GitHub | - | Unverified |
| 13 | Ingress only: controller healthy, certificate `ISSUED`, DNS delegated | PETPLAT-29 to 32 | Unverified |
| 14 | Ingress only: restrict public `/actuator` ([proposal](kubernetes-overlays.md#corrective-review)) | - | Open; unauthenticated access confirmed locally |

Metrics Server is not needed for Dev (no HPA).

## Capacity (historical)

> **Historical.** Written before the Argo CD deployment, from 2026-11-27 to 2026-12-07. References below to Argo CD as not yet installed describe that time. Capacity was not re-assessed in this update.

Calculated from the repository and local tests. Nothing was measured on the cluster.

- Dev runs `t4g.small` nodes, now 3 (desired 3, min 2, max 4; `terraform/environments/dev/main.tf`). The calculation in this list was made for 2 nodes (22 slots); for the measured 3-node state see [Decision: retain three nodes](#decision-retain-three-nodes-dev). A `t4g.small` has 2 vCPU and 2 GiB. The project documents do not state its pod limit; the AWS default for this type without prefix delegation (none is configured) is 11, giving **22 slots**. Confirm with the command below.
- Expected system pods: about **14** (`aws-node`, `kube-proxy`, `ebs-csi-node` per node; 2 CoreDNS; 2 EBS CSI controllers; 1 load balancer controller; 3 ESO).
- The application needs **8**. That leaves **0** spare slots, and a rolling update needs at least one extra.
- Application requests total 900m CPU and 1024Mi memory; limits total 4500m and 4096Mi. The load balancer controller and ESO add requests of 160m and 512Mi. EKS add-on requests are not documented.
- Memory requests understate real use: the 8 services used about 2.0 GiB idle in a native local test, out of 4 GiB physical for both nodes, before system pods and node reservations.

Plan for at least one more node before deploying (`node_max_size` is 4). This costs money and needs approval.

```bash
CTX=arn:aws:eks:eu-central-1:<ACCOUNT_ID>:cluster/petclinic-dev
kubectl --context "$CTX" get nodes -o custom-columns=NAME:.metadata.name,PODS:.status.allocatable.pods,MEMORY:.status.allocatable.memory
kubectl --context "$CTX" get pods -A --field-selector=status.phase!=Succeeded,status.phase!=Failed --no-headers | wc -l
```

### Decision: retain three nodes (Dev)

**Decision (2026-12-07):** keep the Dev node group at 3 `t4g.small` nodes (desired 3, min 2, max 4). Do not reduce to 2 yet.

**Evidence** (read-only `kubectl` assessment, 2026-12-07; requests, not usage):

- 3 nodes `Ready`; 23 pods `Running`; no pending or failed pods.
- CPU requests 1,760m of 5,790m allocatable (30%).
- Memory requests 2,092Mi of about 4,094Mi allocatable (51%).
- 23 of 33 pod slots used (11 per node).
- ArgoCD and Metrics Server were not installed at that time (Argo CD has been installed on Dev since).

**Actual CPU and memory usage is unknown.** Requests are scheduling reservations, not consumption. Without Metrics Server, real headroom is unmeasured.

**Why not 2 nodes yet:**

- Pod slots and memory: 2 nodes give 22 slots and about 2,730Mi allocatable memory. The 8 services, system pods and the expected ArgoCD pods do not leave margin for a rolling update or the loss of a node.
- ArgoCD was not installed yet and was expected to add pods and memory requests.
- Placement restrictions (below) pin two services to specific nodes or a zone.

**Placement restrictions to review before any node replacement or scaling change.** Both are defined in `k8s/overlays/dev/kustomization.yaml`, not in the Helm chart. The Helm values files under `helm-values/` set no `nodeSelector`, so these restrictions apply only to the Kustomize path, which Dev no longer uses:

- `api-gateway`: `nodeSelector` on `kubernetes.io/hostname` (one named node). A replaced node gets a new name, so the pod would stay `Pending`.
- `visits-service`: `nodeSelector` on `topology.kubernetes.io/zone: eu-central-1a`, with `maxSurge: 0`. Only one node is in that zone.

Revisit the node count after Metrics Server shows real usage. (The original conditions also named installing ArgoCD, now done for Dev, and reviewing these two restrictions, which do not apply to the Helm values.)

Prod is tighter: 14 application pods before any autoscaling, and no node autoscaler until E-14.

## CI image scanning (PETPLAT-105)

The build workflow (`.github/workflows/build-push.yml` in the application repository) scans each changed service's `linux/arm64` image with Trivy after the build and before the ECR push. Both scans read the same local image that is pushed afterwards. **Status: written and syntax-checked. The first run of the workflow failed at startup because of the repository's action allowlist restrictions. The allowlists were corrected afterwards, and a successful rerun is pending.** It also needs the PETPLAT-52 role and the GitHub Secrets.

| Result | Effect |
|--------|--------|
| CRITICAL found | The scan step exits 1, the job fails and that service's image is **not pushed**. Because the platform notification runs only when every build job succeeds, **no service in that run is announced** to the platform repository, including ones already pushed |
| HIGH found | Never fails the job. One warning annotation with the count appears on the run, and the job summary lists up to 50 findings (ID, package, installed and fixed version, title) |
| Nothing found | The summary shows a count of 0 |

**Where the reports are.** Open the workflow run in the application repository, then Artifacts at the bottom of the run page. Each service has one artifact, `trivy-<service>-<7-character SHA>`, kept for 90 days. It holds `trivy-<service>.json` (CRITICAL scan) and `trivy-high-<service>.json` (HIGH scan). The artifact is uploaded even when the scan fails.

**Review a report** (the `.Results[]?` path covers scans with no findings):

```bash
jq -r '.Results[]?.Vulnerabilities[]? | [.VulnerabilityID, .PkgName, .InstalledVersion, (.FixedVersion // "none"), .Title] | @tsv' trivy-<service>.json
```

Preferred fix: update the base image or the dependency (a fixed version is shown when one exists), then rebuild.

**Approved exceptions.** They live in `.trivyignore` at the root of the application repository, and both scans read it. The workflow fails if the file is missing. It has **no active exceptions**.

1. Get approval from the team lead and record the ticket.
2. Add one line per finding, with the exact ID and an expiry date, under a comment that states the reason, the approver and the ticket: `CVE-YYYY-NNNN exp:YYYY-MM-DD`.
3. No wildcards, no package-wide entries. The file is shared by all 8 services, so an entry applies to every service.
4. Remove the entry when the fix is available. Trivy ignores an entry after its expiry date, so the finding then blocks (CRITICAL) or warns (HIGH) again.

The plain `.trivyignore` format is used because the Trivy action merges ignore files into one file without an extension; a `.trivyignore.yaml` is not expected to work through it (inferred from the action's script, not tested).

## Image Tag Update Mechanism (PETPLAT-87)

After an image build, CI writes the new image tag into the platform repository, so that ArgoCD can deploy it from Git. Three workflow files take part (the split of the platform workflow into a caller and a reusable workflow is PETPLAT-53). **Status: written and checked locally. The Git-to-cluster half (a tag change in Git, then Argo CD sync and rollback) was verified for Dev by [PETPLAT-116](#end-to-end-gitops-test-petplat-116); that test changed the tag with manual commits, so the CI dispatch half is covered only by the items in the [Verification status](#verification-status-petplat-87) table.**

| File | Repository | Responsibility |
|------|------------|----------------|
| `.github/workflows/build-push.yml` | Application | Builds, scans and pushes the images, then sends the `app-image-built` event. |
| `.github/workflows/update-image-tags.yml` | Platform (published on `main`) | **Caller only.** Receives the `repository_dispatch` event, sets the concurrency rule and the `contents: write` permission, and calls the reusable workflow with the payload's `sha` and `services` as inputs. It contains no tag-update logic. |
| `.github/workflows/update-tags.yml` | Platform | **The implementation**, a reusable `workflow_call` workflow with the inputs `sha` and `services`. It validates the payload, updates `image.tag` in the listed `helm-values/{service}.yaml` files, and commits the change. |

### Flow

| Step | What happens |
|------|--------------|
| 1. Image tag | The build workflow tags each image with the first seven characters of the commit SHA, `${GITHUB_SHA::7}`, and pushes it to ECR. |
| 2. Notification | After **all** image pushes succeed, the application repository sends a `repository_dispatch` event named `app-image-built` to the platform repository. The payload has `sha` (the same seven characters) and `services` (the changed services, separated by single spaces). If any build job fails, nothing is sent. |
| 3. Validation | `update-image-tags.yml` passes the payload to `update-tags.yml`, which validates it before it edits anything (below). |
| 4. Values update | `update-tags.yml` sets `image.tag` in `helm-values/{service}.yaml` for the listed services only. |
| 5. Commit | `update-tags.yml` commits the changed files to the default branch through the GitHub Git Data API. |
| 6. Deployment | Argo CD detects the commit and syncs it to Dev (auto-sync with prune and self-heal). Verified for Dev in PETPLAT-116. Prod is manual sync and not deployed. |

`repository_dispatch` workflows run only from the default branch, which is why `update-image-tags.yml` must be on the platform repository's `main` branch. It calls `update-tags.yml` by its path in the same repository, so both files must be on `main`.

### Payload validation

The reusable workflow (`update-tags.yml`) stops with an error if any rule fails. Values reach the shell only through environment variables.

- `sha` and `services` must both be present, and each must be a single line.
- `sha` must be exactly seven lowercase hexadecimal characters.
- `services` must be lowercase names separated by single spaces, with no other characters.
- Every name must be one of the allowed services: `config-server`, `discovery-server`, `api-gateway`, `customers-service`, `visits-service`, `vets-service`, `genai-service`, `admin-server`.
- A repeated name is rejected.

Only a validated name reaches the file path, so only these eight files can be edited.

### Values update

yq v4.54.3 is downloaded at a pinned version and checked against its SHA-256 before use. The files are edited in the runner's workspace, which holds the default-branch head commit that the workflow resolved at the start of the run. For each listed service the workflow runs:

```bash
yq -i '.image.tag = strenv(TAG)' helm-values/{service}.yaml
```

`strenv(TAG)` takes the value from the environment and keeps it a string, instead of putting it into the expression text. A service whose tag already equals the SHA is skipped, and if no file changes, no commit is made.

After each edit the workflow fails the run unless all of these hold:

1. `image.tag` equals the validated SHA and is a string.
2. The parsed file is identical to the original except for `image.tag`.
3. The comment-only lines are unchanged (indentation is ignored).

If the number of changed lines differs from two, it only emits a warning (formatting changed, content unchanged). Review the commit diff when this warning appears.

The tag is stored in the shared `helm-values/{service}.yaml`, so it applies to **every environment** that merges that file, Prod included.

### Commit

The workflow does not use local git commands. It calls the GitHub Git Data API:

1. Read the default branch and its head commit.
2. Create a tree from the changed files, using the head commit's tree as the base.
3. Create a commit whose parent is that head commit, with the message `ci: update image tags to {sha} ({service-list})`, for example `ci: update image tags to a1b2c3d (customers-service vets-service)`.
4. Move the branch to the new commit with `force: false`. If the branch moved after step 1, the update is rejected and the run fails instead of overwriting anything.

Permissions: none at workflow level in both files. The job in `update-image-tags.yml` grants `contents: write`, and the job in `update-tags.yml` uses it (a called workflow cannot raise its own permissions). The commit uses the workflow's `GITHUB_TOKEN`; the platform workflows use no custom secrets.

### Concurrency

Set in the caller, `update-image-tags.yml`. Runs are serialized: one runs at a time (group `update-image-tags`, no cancellation), and up to 100 wait in a queue (`queue: max`); runs beyond 100 waiting are cancelled. Waiting runs start in the order they began waiting, not the order they were dispatched, so two builds of the same service can be applied out of order and leave the older SHA as the final tag. Check the tag after bursts of builds.

### No direct deployment from CI

Neither workflow runs `kubectl apply`, Helm install or upgrade commands, or `aws eks update-kubeconfig`, and neither has cluster credentials. CI builds, scans, pushes and commits tags. Argo CD detects the Git change and deploys it (verified for Dev with a manually committed tag, PETPLAT-116).

| Environment | Documented requirement | Status |
|-------------|------------------------|--------|
| Dev | ArgoCD auto-sync (prune and self-heal) | Configured. Deployment and rollback verified for `admin-server` (PETPLAT-116) |
| Prod | ArgoCD manual sync | Manifests prepared, not applied, not deployed (see [argocd.md](argocd.md)) |

Dev applications are deployed by Argo CD from `helm/petclinic-service/` and the values files, so the tags in `helm-values/` are consumed. The Kustomize overlay is no longer the Dev deployment path.

### Verification status (PETPLAT-87)

> **Historical record of the CI workflow checks (PETPLAT-87).** These rows were not re-verified by PETPLAT-116. That test changed the image tag with manual commits, so it does not validate the CI-driven update workflow, and the CI rows below neither gain nor lose status from it.

| Item | Status (historical, not re-verified) |
|------|--------|
| Workflow YAML parses, no duplicate keys, shell syntax valid | Checked locally |
| Payload validation | Checked locally with 22 good and bad inputs |
| Comment-comparison helper | Checked locally with 7 cases |
| The eight values files parse, each has a string `image.tag` | Checked locally |
| Image tag and dispatch payload use the same seven characters | Checked by reading both workflows |
| Caller and reusable workflow split (`update-image-tags.yml` calls `update-tags.yml`) | Checked locally: the step logic is identical to the version before the split, apart from the two input lines. **Whether GitHub accepts the local reusable workflow and the local composite action under the repository's action allowlist is not verified** |
| yq edit on the real files, and the formatting it produces | **Not verified** (the binary was not run) |
| `queue: max` accepted by GitHub | **Not verified** |
| First run of the application workflow | **Failed at startup** because of the repository's action allowlist restrictions. The allowlists were corrected afterwards. **A successful rerun was pending when this was written; the current status is not established here** |
| Dispatch received, platform run, commit on the default branch | **Not run when this was written. Current status not established here:** the repository history contains commits with this workflow's message format (for example `d56974a`), which suggests the platform workflow has run since, but this was not verified |
| Three application secrets (`AWS_ROLE_ARN`, `AWS_ACCOUNT_ID`, `PLATFORM_REPO_TOKEN`) | Names are reported present; **values not independently verified** |
| ArgoCD detects the commit and deploys the image | **Current: verified for Dev** with manual tag commits (PETPLAT-116). Not shown by PETPLAT-116 for a commit made by the CI workflow |

Done when: a build of one service produces a single commit changing only that service's `image.tag`, the message has the format above, and ArgoCD deploys the image.

## Historical: Kustomize deployment order (superseded)

> **Historical, not the current Dev procedure.** This is the original plan to deploy Dev from `k8s/overlays/dev`, written before the Argo CD deployment. It was never recorded as executed. Dev is now managed by Argo CD, so do not use these steps or the rollback below for Dev. They are retained as a record of the original plan.

Not executed. Each step changes the cluster and needs approval. Always pass `--context`.

1. `kubectl --context "$CTX" apply -f k8s/base/namespaces.yaml`
2. Install ESO and apply `k8s/overlays/dev/external-secrets` ([procedure](secrets-management.md#deployment-order)).
3. Confirm both ExternalSecrets are `Ready`:
   `kubectl --context "$CTX" -n petclinic-dev get externalsecret`
4. Confirm no placeholder is left (expect no output):
   `kubectl kustomize k8s/overlays/dev | grep -E '<TAG>|RDS_ENDPOINT'`
5. `kubectl --context "$CTX" apply -k k8s/overlays/dev` (init containers enforce the startup order).
6. `kubectl --context "$CTX" -n petclinic-dev rollout status deployment/<service> --timeout=10m` for each service.
7. Ingress and alias record ([runbook](runbook.md#procedure-create-the-ingress-and-the-alias-record-petplat-30-petplat-31)).

**Rollback:** `kubectl --context "$CTX" delete -k k8s/overlays/dev` (delete the Ingress first, as in the runbook).

## Acceptance criteria and checks (historical criteria)

> **Historical criteria, preserved.** The Criterion and Check columns are the original PETPLAT-48 acceptance criteria, written 2026-11-27 when nothing was deployed. They are kept because they are still a useful checklist. The Status column was added later and shows only the Dev results recorded in this document (see [PETPLAT-116](#end-to-end-gitops-test-petplat-116)). "Not recorded" means the check has neither been shown to pass nor to fail here. Run the checks from the workstation through a port-forward.

| Criterion | Check | Status |
|-----------|-------|--------|
| All 8 deployments running in `petclinic-dev` | `kubectl -n petclinic-dev get deployments` | **Not met: 7 of 8.** Seven applications Synced and Healthy. `genai-service-dev` is OutOfSync / Missing (`openai-api-key` secret not configured) |
| All pods Ready | `kubectl -n petclinic-dev get pods` | Seven applications Healthy in Argo CD. `admin-server` pod `1/1 Running` with 0 restarts (PETPLAT-116). No `genai-service` pod |
| Config Server healthy | `kubectl -n petclinic-dev port-forward svc/config-server 8888`, then `curl localhost:8888/actuator/health` (returns configuration JSON with HTTP 200, not `UP`) | `config-server-dev` Synced and Healthy. Admin Server logs confirmed successful Config Server communication. The direct `curl` check is not recorded |
| All services registered | Port-forward `discovery-server` 8761, `curl localhost:8761/eureka/apps`. The server does not register itself, and config-server is not a Eureka client | Partly: Eureka returned HTTP 200 and Admin Server registered with status UP. The full list of registered services is not recorded |
| Gateway routes to domain services | Port-forward `api-gateway` 8080; `curl localhost:8080/api/customer/owners`, `/api/vet/vets`, `/api/visit/pets/visits?petId=1` | The user checked the PetClinic homepage in a browser, including the Owners, Vets and Visits pages. The `curl` checks are not recorded |
| Domain services read and write RDS | Create and read back a record through the gateway; check seed rows ([table check](database-initialization.md#procedure-check-the-tables-after-the-services-have-started)). Confirm the logs show the RDS host, not HSQLDB or `localhost` | Not recorded |
| GenAI responds | Send a chat request through `/api/genai/` with a valid key | **Not met.** `genai-service` is not deployed because the `openai-api-key` secret is not configured. It was not created during PETPLAT-116 |
| Admin Server shows all services | Port-forward `admin-server` 9090 and open the UI. It discovers services through Eureka, so config-server and discovery-server may be absent; a local test registered the other 6 | Admin Server started on port 9090 and registered UP in Eureka. The UI check is not recorded |

Prefix every `kubectl` command with `--context "$CTX"`.
