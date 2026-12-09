# Dev Deployment Readiness (PETPLAT-48)

**Last Updated:** 2026-12-07
**Purpose:** What must be true before the 8 services are deployed to `petclinic-dev`, and how each PETPLAT-48 acceptance criterion will be verified.

**Status (2026-11-27): not ready, nothing deployed.** AWS and the EKS cluster were not contacted while writing this. Statuses marked "unverified" mean exactly that.

**Related:** [kubernetes-overlays.md](kubernetes-overlays.md), [runbook.md](runbook.md), [secrets-management.md](secrets-management.md), [database-initialization.md](database-initialization.md)

## Table of Contents

1. [Prerequisite checklist](#prerequisite-checklist)
2. [Capacity](#capacity)
3. [CI image scanning (PETPLAT-105)](#ci-image-scanning-petplat-105)
4. [Image Tag Update Mechanism (PETPLAT-87)](#image-tag-update-mechanism-petplat-87)
5. [Deployment order](#deployment-order)
6. [Acceptance criteria and checks](#acceptance-criteria-and-checks)

## Prerequisite checklist

| # | Item | Story | Status |
|---|------|-------|--------|
| 1 | Dev EKS cluster up, nodes `Ready`, operator access | PETPLAT-16 | Unverified |
| 2 | Enough pod slots and memory ([Capacity](#capacity)) | - | **Likely blocker** |
| 3 | Images for all 8 services in `petclinic-dev` ECR, `linux/arm64` | PETPLAT-85 | Unverified in ECR. Local arm64 images tagged `e8b747a` (application HEAD) exist on one workstation |
| 4 | `<TAG>` replaced in `k8s/overlays/dev/kustomization.yaml` | PETPLAT-85 | Open |
| 5 | `RDS_ENDPOINT_DEV` replaced in the same file | PETPLAT-45 | Open |
| 6 | RDS `available`, reachable from the nodes | PETPLAT-26 | Recorded as verified from a test pod on 2026-11-25; recheck |
| 7 | Database schema | PETPLAT-24 | Schema recorded as created on 2026-11-25, no seed data. Service connectivity never tested |
| 8 | Terraform `secrets` and `eso` modules applied | PETPLAT-33, 37 | Unverified |
| 9 | OpenAI secret has a value (`openai_api_key_version` above 0) | PETPLAT-33 | Unverified. Without it genai-service cannot start |
| 10 | ESO installed and healthy; Dev store and ExternalSecrets applied | PETPLAT-34 | Last recorded (2026-11-26) as not applied |
| 11 | Secrets `rds-credentials` and `openai-api-key` synced | PETPLAT-35, 36 | Open |
| 12 | Nodes can pull `busybox:1.36` from Docker Hub and Config Server can reach GitHub | - | Unverified |
| 13 | Ingress only: controller healthy, certificate `ISSUED`, DNS delegated | PETPLAT-29 to 32 | Unverified |
| 14 | Ingress only: restrict public `/actuator` ([proposal](kubernetes-overlays.md#corrective-review)) | - | Open; unauthenticated access confirmed locally |

Metrics Server is not needed for Dev (no HPA).

## Capacity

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
- ArgoCD and Metrics Server are not installed.

**Actual CPU and memory usage is unknown.** Requests are scheduling reservations, not consumption. Without Metrics Server, real headroom is unmeasured.

**Why not 2 nodes yet:**

- Pod slots and memory: 2 nodes give 22 slots and about 2,730Mi allocatable memory. The 8 services, system pods and the planned ArgoCD pods do not leave margin for a rolling update or the loss of a node.
- ArgoCD is not installed yet and will add pods and memory requests.
- Placement restrictions (below) pin two services to specific nodes or a zone.

**Placement restrictions to review before any node replacement or scaling change.** Both are defined in `k8s/overlays/dev/kustomization.yaml`, not in the Helm chart:

- `api-gateway`: `nodeSelector` on `kubernetes.io/hostname` (one named node). A replaced node gets a new name, so the pod would stay `Pending`.
- `visits-service`: `nodeSelector` on `topology.kubernetes.io/zone: eu-central-1a`, with `maxSurge: 0`. Only one node is in that zone.

Revisit the node count after Metrics Server shows real usage, ArgoCD is installed and these two restrictions are reviewed.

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

After an image build, CI writes the new image tag into the platform repository, so that ArgoCD can deploy it from Git. Three workflow files take part (the split of the platform workflow into a caller and a reusable workflow is PETPLAT-53). **Status: written and checked locally; the end-to-end flow has not run.** See [Verification status](#verification-status-petplat-87).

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
| 6. Deployment | ArgoCD is intended to detect the commit and sync. This part is not configured yet. |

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

Neither workflow runs `kubectl apply`, Helm install or upgrade commands, or `aws eks update-kubeconfig`, and neither has cluster credentials. CI builds, scans, pushes and commits tags. ArgoCD is intended to detect the Git change and deploy it.

| Environment | Documented requirement | Status |
|-------------|------------------------|--------|
| Dev | ArgoCD auto-sync (prune and self-heal) | Not configured, not verified |
| Prod | ArgoCD manual sync | Not configured, not verified |

The specification defines these sync policies. No ArgoCD installation or `Application` manifest exists yet (PETPLAT-112 to PETPLAT-114). Dev is currently deployed from the Kustomize overlay, so nothing consumes the tags in `helm-values/`.

### Verification status (PETPLAT-87)

| Item | Status |
|------|--------|
| Workflow YAML parses, no duplicate keys, shell syntax valid | Checked locally |
| Payload validation | Checked locally with 22 good and bad inputs |
| Comment-comparison helper | Checked locally with 7 cases |
| The eight values files parse, each has a string `image.tag` | Checked locally |
| Image tag and dispatch payload use the same seven characters | Checked by reading both workflows |
| Caller and reusable workflow split (`update-image-tags.yml` calls `update-tags.yml`) | Checked locally: the step logic is identical to the version before the split, apart from the two input lines. **Whether GitHub accepts the local reusable workflow and the local composite action under the repository's action allowlist is not verified** |
| yq edit on the real files, and the formatting it produces | **Not verified** (the binary was not run) |
| `queue: max` accepted by GitHub | **Not verified** |
| First run of the application workflow | **Failed at startup** because of the repository's action allowlist restrictions. The allowlists were corrected afterwards. **A successful rerun is still pending.** |
| Dispatch received, platform run, commit on the default branch | **Not run** |
| Three application secrets (`AWS_ROLE_ARN`, `AWS_ACCOUNT_ID`, `PLATFORM_REPO_TOKEN`) | Names are reported present; **values not independently verified** |
| ArgoCD detects the commit and deploys the image | **Not possible yet** |

Done when: a build of one service produces a single commit changing only that service's `image.tag`, the message has the format above, and ArgoCD deploys the image.

## Deployment order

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

## Acceptance criteria and checks

All are **not verified**. Run the checks from the workstation through a port-forward.

| Criterion | Check |
|-----------|-------|
| All 8 deployments running in `petclinic-dev` | `kubectl -n petclinic-dev get deployments` |
| All pods Ready | `kubectl -n petclinic-dev get pods` |
| Config Server healthy | `kubectl -n petclinic-dev port-forward svc/config-server 8888`, then `curl localhost:8888/actuator/health` (returns configuration JSON with HTTP 200, not `UP`) |
| All services registered | Port-forward `discovery-server` 8761, `curl localhost:8761/eureka/apps`. The server does not register itself, and config-server is not a Eureka client |
| Gateway routes to domain services | Port-forward `api-gateway` 8080; `curl localhost:8080/api/customer/owners`, `/api/vet/vets`, `/api/visit/pets/visits?petId=1` |
| Domain services read and write RDS | Create and read back a record through the gateway; check seed rows ([table check](database-initialization.md#procedure-check-the-tables-after-the-services-have-started)). Confirm the logs show the RDS host, not HSQLDB or `localhost` |
| GenAI responds | Send a chat request through `/api/genai/` with a valid key |
| Admin Server shows all services | Port-forward `admin-server` 9090 and open the UI. It discovers services through Eureka, so config-server and discovery-server may be absent; a local test registered the other 6 |

Prefix every `kubectl` command with `--context "$CTX"`.
