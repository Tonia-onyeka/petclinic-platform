# ArgoCD installation and access control (PETPLAT-112, PETPLAT-115)

**Last Updated:** 2026-12-10

**Purpose:** Install ArgoCD v3.6.4 on the dev EKS cluster, use it for the first time and control who can do what in it. ArgoCD is the CD half of the pipeline: GitHub Actions builds and pushes images and commits the tag to Git, and ArgoCD, running in the cluster, syncs Git to the cluster. The `Application` manifests are in `k8s/argocd/applications/` (PETPLAT-113 and PETPLAT-114).

## Contents

- [Production Status: Prepared — Deployment Deferred (Cost Management)](#production-status-prepared--deployment-deferred-cost-management)
- [What is installed](#what-is-installed)
- [Version and checksum](#version-and-checksum)
- [Changes to the upstream manifest](#changes-to-the-upstream-manifest)
- [Install](#install)
- [Verify](#verify)
- [Access the UI and CLI](#access-the-ui-and-cli)
- [Change the initial admin password](#change-the-initial-admin-password)
- [Access control (RBAC)](#access-control-rbac)
- [Basic application commands](#basic-application-commands)
- [Upgrade](#upgrade)
- [Troubleshooting](#troubleshooting)

## Production Status: Prepared — Deployment Deferred (Cost Management)

Jira: PETPLAT-114. Status as of 2026-12-10.

| Item | Status |
|---|---|
| Production Application manifests | All eight created and validated: `k8s/argocd/applications/prod/{config-server,discovery-server,api-gateway,customers-service,visits-service,vets-service,genai-service,admin-server}.yaml` |
| Sync mode | Manual sync only. There is no `automated` block in the manifests. The manifests have not been applied to the cluster, so the Production Applications are not yet registered as live ArgoCD Applications |
| Deployed or synced | No. No Production Application has been deployed or synced |
| Active environment | Dev is the only active working environment |
| Production infrastructure | Reviewed through Terraform planning (`terraform/environments/prod/`: 65 resources to add, 0 to change, 0 to destroy). **Not provisioned**: nothing has been applied |
| Reason for deferral | Avoid the additional AWS cost of a second EKS cluster, nodes and database while Dev is the working environment |

**Permissions.** The Developer role can view Production Applications but cannot sync, update or delete them. Admin retains the authorized Production permissions. See [Roles](#roles).

**Do not sync Production yet.** The Application manifests have no cluster to deploy to and no database, images or secrets to run against. Do not apply `k8s/argocd/applications/prod/` or run `argocd app sync *-prod` until the work below is done.

### Required before Production deployment

1. **Cluster and ArgoCD.** A separate Production EKS cluster registered with ArgoCD, or an appropriately designed separate ArgoCD setup. This ArgoCD runs only on the Dev cluster (`petclinic-dev`), and the Production Applications must target the Production cluster.
2. **Database.** Provision Production RDS and obtain a valid database endpoint for the Production configuration.
3. **Images.** Create the Production ECR repositories (`petclinic-prod/{service}`) and define an image-promotion strategy from Dev to Production. ECR tags are immutable and commit-SHA based.
4. **Secrets and credentials.** Provision the Production secrets in AWS Secrets Manager and the External Secrets Operator, ClusterSecretStore and ExternalSecrets for the Production cluster. The Terraform plan covers only the AWS side (the secrets and the IAM role), not the in-cluster Operator. The OpenAI secret is created without a value, so a value must be written for genai-service.
5. **AWS constraints.**
   - **vCPU quota:** the account's On-Demand Standard vCPU quota is 8. Dev uses 6 (three `t4g.medium`), and the two Production nodes need 4 more, so the Production node group would exceed the quota. Request an increase or free capacity first.
   - **RDS backup retention:** Production asks for 30 days, but this account's Free Plan rejected 7 days in Dev, which is capped at 1. Lower the Production value or upgrade the plan before applying.
6. **MySQL engine version.** The Production plan uses the module default `8.0`, whose standard support ended 2026-07-31. Dev uses `8.4`. Align Production with the intended supported version (`8.4`) and regenerate the Terraform plan.

After these are done, re-run the Production Terraform plan review, apply it only through the normal saved-plan workflow with approval, then register the cluster and sync each Production Application manually in dependency order (Config Server, then Discovery Server, then the rest).

## What is installed

| Item | Value |
|---|---|
| Cluster | `petclinic-dev`, account `008093101263`, `eu-central-1`, context `petclinic-dev-008093101263` |
| Namespace | `argocd` |
| Files | `k8s/argocd/install/{namespace.yaml,install.yaml,kustomization.yaml}` |
| Mode | Non-HA upstream install, four components |

Running components:

| Workload | Kind | Requests (CPU / memory) | Limits (CPU / memory) |
|---|---|---|---|
| `argocd-server` | Deployment | 50m / 128Mi | 250m / 256Mi |
| `argocd-repo-server` | Deployment | 100m / 256Mi | 500m / 512Mi |
| `argocd-application-controller` | StatefulSet | 100m / 256Mi | 500m / 512Mi |
| `argocd-redis` | Deployment | 50m / 64Mi | 100m / 128Mi |

Init containers (`copyutil` in repo-server, `secret-init` in Redis) request 25m / 32Mi and are limited to 100m / 128Mi. The four pods request 300m CPU and 704Mi memory in total.

`argocd-dex-server`, `argocd-notifications-controller` and `argocd-applicationset-controller` are scaled to zero. Dex is only needed for SSO, which the learning setup does not use. Notifications and ApplicationSets are not needed for one Application per service. Scale them up in `kustomization.yaml` if that changes.

`repo-server` and `application-controller` set `GOMEMLIMIT=460MiB`, below their 512Mi limit, so the Go runtime collects garbage before the container is OOM-killed.

## Version and checksum

| Item | Value |
|---|---|
| ArgoCD version | `v3.6.4` |
| Source | `https://raw.githubusercontent.com/argoproj/argo-cd/v3.6.4/manifests/install.yaml` |
| SHA-256 of `install.yaml` | `e26d1a14dac27b38af2929a6936954da00f00d4b9721acae37d2fd1c59b2f88d` |

`install.yaml` is the upstream file, unmodified. Never edit it. Check it before every install:

```bash
sha256sum k8s/argocd/install/install.yaml
# expect: e26d1a14dac27b38af2929a6936954da00f00d4b9721acae37d2fd1c59b2f88d
```

To compare with upstream, download the file to a temporary location and compare the hashes. Do not overwrite the one in the repository.

## Changes to the upstream manifest

All changes are inline patches in `kustomization.yaml`:

1. **Namespace.** `namespace: argocd` is applied to every resource. `namespace.yaml` creates the namespace, which the upstream manifest does not.
2. **Scale to zero.** Dex, Notifications and ApplicationSet controller get `replicas: 0`.
3. **Resources.** Requests and limits as in the table above. The upstream manifest sets none.
4. **Placement.** The four running workloads use only the upstream `preferredDuringSchedulingIgnoredDuringExecution` pod anti-affinity, which spreads replicas of the same component. An earlier version of this setup added a required rule that kept ArgoCD off the api-gateway node. It was removed on 2026-12-10: it concentrated ArgoCD on two small nodes, and the three t4g.small nodes ran short of memory during the first Dev syncs, which made nodes go NotReady. The scheduler may now place any ArgoCD pod on any of the three nodes, so all four can end up on one node.

## Install

This changes the cluster, so run it only when you intend to install. Your public IP must be in the EKS `public_access_cidrs` allowlist (ADR-0014).

```bash
export AWS_PROFILE=petclinic-bootstrap
CTX=petclinic-dev-008093101263

# 1. Check the manifest is unmodified
sha256sum k8s/argocd/install/install.yaml

# 2. Render and read the result
kubectl kustomize k8s/argocd/install > /tmp/argocd-rendered.yaml

# 3. Install. Server-side apply is required: the upstream CRDs are too large for client-side apply.
#    Never add --force-conflicts. If it reports a field ownership conflict, stop and find the owner.
kubectl --context "$CTX" apply --server-side -k k8s/argocd/install
```

Check the node capacity first with `kubectl --context "$CTX" describe nodes`. The four pods need about 300m CPU and 704Mi memory in total. The three t4g.medium nodes have about 3.2Gi allocatable memory each and 17 pod slots each.

The RBAC and developer-account ConfigMaps (`k8s/argocd/argocd-rbac-cm.yaml` and `argocd-cm.yaml`) are applied separately, with their own field manager. See [Access control (RBAC)](#access-control-rbac).

## Verify

```bash
CTX=petclinic-dev-008093101263

# All four pods Running, and see which nodes they landed on
kubectl --context "$CTX" -n argocd get pods -o wide

# Rollouts complete
kubectl --context "$CTX" -n argocd rollout status deploy/argocd-server
kubectl --context "$CTX" -n argocd rollout status deploy/argocd-repo-server
kubectl --context "$CTX" -n argocd rollout status deploy/argocd-redis
kubectl --context "$CTX" -n argocd rollout status statefulset/argocd-application-controller

# The three optional components stay at zero
kubectl --context "$CTX" -n argocd get deploy
```

Expected: `argocd-server`, `argocd-repo-server`, `argocd-redis` and `argocd-application-controller` are `1/1` and Running. Dex, Notifications and ApplicationSet show `0/0`.

## Access the UI and CLI

The server is not exposed outside the cluster. Use a port-forward and leave it running in a second terminal:

```bash
kubectl --context petclinic-dev-008093101263 -n argocd port-forward svc/argocd-server 8443:443
```

The UI is then at `https://localhost:8443`. The certificate is self-signed, so the browser warns.

The CLI is not installed by this ticket. Install it separately, using the same version as the server (`v3.6.4`), then check with `argocd version --client`.

Get the initial admin password without writing it to a file or shell history. The secret exists until you delete it:

```bash
# CLI
argocd admin initial-password -n argocd

# or kubectl, printed to the terminal only
kubectl --context petclinic-dev-008093101263 -n argocd get secret argocd-initial-admin-secret \
  -o jsonpath='{.data.password}' | base64 -d; echo
```

Log in. `--insecure` is needed because of the self-signed certificate:

```bash
argocd login localhost:8443 --username admin --insecure
```

Do not record the password in the repository, a ticket or a chat.

## Change the initial admin password

```bash
argocd account update-password
```

It asks for the current password, then the new one. Use a password manager. After it succeeds, delete the initial secret, which is no longer valid:

```bash
kubectl --context petclinic-dev-008093101263 -n argocd delete secret argocd-initial-admin-secret
```

Never commit the new password. Users and permissions are described in [Access control (RBAC)](#access-control-rbac).

## Access control (RBAC)

Files: `k8s/argocd/argocd-rbac-cm.yaml` (permissions) and `k8s/argocd/argocd-cm.yaml` (the Developer account). Jira: PETPLAT-115.

### Roles

| Role | Who | Can | Cannot |
|---|---|---|---|
| Admin | Local `admin` account (built-in `role:admin`, not redefined in Git) | Everything: manage all Applications, clusters, projects and settings | Nothing is restricted |
| Developer | Local `developer` account, bound to `role:developer` | View all Applications (Dev and Prod); sync Dev Applications (`default/*-dev`) | Sync Prod (explicit deny on `default/*-prod`); create, update, delete or override any Application; change clusters or settings |
| Default | Any authenticated user with no role (`policy.default`) | View only (`role:readonly`) | Sync, create, update or delete anything |

Application names are `{service}-{env}` in project `default`, so `default/*-dev` is every Dev Application and `default/*-prod` every Prod Application. Matching is glob. The explicit deny wins over any allow, so Prod sync stays Admin-only even if a broader allow is added later.

### Apply the ConfigMaps

Both ConfigMaps already exist from the install, owned by the field manager `kubectl`. They must be applied with their own field manager, `petclinic-argocd-access`. Without it, applying the one-key `argocd-cm.yaml` as `kubectl` removes every other `argocd-cm` key that the install set (`resource.exclusions` and the `ignoreResourceUpdates` entries). Never use `--force-conflicts`; if there is a conflict, stop.

```bash
CTX=petclinic-dev-008093101263

# 1. Check. The diff must show only additions and no removed lines.
kubectl --context "$CTX" diff --server-side --field-manager=petclinic-argocd-access -f k8s/argocd/argocd-cm.yaml
kubectl --context "$CTX" diff --server-side --field-manager=petclinic-argocd-access -f k8s/argocd/argocd-rbac-cm.yaml

# 2. Apply.
kubectl --context "$CTX" apply --server-side --field-manager=petclinic-argocd-access -f k8s/argocd/argocd-cm.yaml
kubectl --context "$CTX" apply --server-side --field-manager=petclinic-argocd-access -f k8s/argocd/argocd-rbac-cm.yaml
```

ArgoCD reloads both ConfigMaps by itself; no restart is needed. Check the policy offline before applying a change, with the same CLI version as the server:

```bash
argocd admin settings rbac validate --policy-file k8s/argocd/argocd-rbac-cm.yaml
argocd admin settings rbac can developer sync applications default/api-gateway-prod --policy-file k8s/argocd/argocd-rbac-cm.yaml
```

The CLI needs a kubeconfig to exist even for a local policy file.

### Developer account setup

`argocd-cm.yaml` declares the account (`accounts.developer: login`) but sets no password, and it does not enable API keys or tokens. An admin sets the password interactively, so it never appears in Git, a shell history or a ticket:

```bash
kubectl --context petclinic-dev-008093101263 -n argocd port-forward svc/argocd-server 8443:443   # second terminal
argocd login localhost:8443 --username admin --insecure --grpc-web
argocd account update-password --account developer
```

The CLI asks for the admin's password, then the new Developer password twice. Give the Developer the password through a password manager. Stop the port-forward afterwards.

To check the Developer's access, log in with a separate CLI config so the admin session stays intact. `can-i` only asks the server and changes nothing. Do not test Prod with `argocd app sync`: if the permission were wrong, it would deploy to Prod.

```bash
argocd login localhost:8443 --username developer --insecure --grpc-web --config ~/.config/argocd/developer
argocd --config ~/.config/argocd/developer account can-i get    applications 'default/api-gateway-prod'   # yes
argocd --config ~/.config/argocd/developer account can-i sync   applications 'default/api-gateway-dev'    # yes
argocd --config ~/.config/argocd/developer account can-i sync   applications 'default/api-gateway-prod'   # no
argocd --config ~/.config/argocd/developer account can-i delete applications 'default/api-gateway-prod'   # no
```

### SSO (optional future enhancement)

SSO is not configured and not required. Today there are only local accounts. When it is added, configure Dex or OIDC in `argocd-cm` (scale Dex up in `kustomization.yaml` if Dex is used), then map an identity-provider group to the existing roles with one line in `policy.csv`, for example `g, <idp-group>, role:developer`. No role definition needs to change. Keep client secrets in `argocd-secret` or an ExternalSecret, never in these files.

### Verification (2026-12-10)

| Check | Result |
|---|---|
| `argocd admin settings rbac validate` on `argocd-rbac-cm.yaml` (CLI v3.6.4) | Policy is valid |
| Local permission matrix against the policy file | 23 of 23 checks as expected |
| Server-side diff of both ConfigMaps with `--field-manager=petclinic-argocd-access` | Only additions, 0 removed lines |
| Apply of both ConfigMaps | `serverside-applied`, no ownership conflicts |
| Live `argocd-cm` after apply | 10 keys: the 9 install keys unchanged plus `accounts.developer`; labels unchanged |
| Live `argocd-rbac-cm` after apply | `policy.csv`, `policy.default: role:readonly`, `policy.matchMode: glob` |
| Field owners of both ConfigMaps | `kubectl` (install keys) and `petclinic-argocd-access` (new keys) |
| `argocd account list` | `admin` and `developer`, both enabled with the `login` capability |
| Admin session, live `can-i`: get, sync and delete `default/api-gateway-prod`; update clusters; update projects | yes to all |
| Live policy engine against the live ConfigMaps, subject `developer`: get Dev, get Prod, sync Dev | Yes |
| Live policy engine, subject `developer`: sync Prod, delete Prod | No |
| Live policy engine, subject `admin`: sync Prod, delete Prod | Yes |
| Developer account has a password | Yes (the key exists in `argocd-secret`; the value was not read) |

#### Live account checks (operator-reported)

The checks below were run by the operator in their own terminal, with the commands in [Developer account setup](#developer-account-setup). The results are recorded here from the operator's terminal output. They were not re-run when this page was written, and the raw output is not stored in the repository.

| Account | Check | Result |
|---|---|---|
| developer | Login (`argocd login … --username developer`) | Succeeded |
| developer | `argocd account get-user-info` | `Logged In: true`, `Username: developer` |
| developer | Get a Dev Application | Allowed |
| developer | Get a Prod Application | Allowed |
| developer | Sync a Dev Application | Allowed |
| developer | Sync a Prod Application | Denied |
| developer | Delete a Prod Application | Denied |
| admin | Login | Succeeded |
| admin | Sync a Prod Application | Allowed |
| admin | Delete a Prod Application | Allowed |
| admin | Update a Prod Application | Allowed |
| admin | Update clusters | Allowed |

These results match the permission matrix in [Roles](#roles) and the offline and live-policy checks above.

Open item: the `argocd-initial-admin-secret` Secret was still present on 2026-12-10 (a read-only check of its existence), and it should be deleted now that the admin password is changed (see [Change the initial admin password](#change-the-initial-admin-password)).

## Basic application commands

These work once the Application manifests exist (PETPLAT-113 and PETPLAT-114). The Application name is `{service}-{env}`.

```bash
argocd app list
argocd app get api-gateway-dev
argocd app diff api-gateway-dev
argocd app sync api-gateway-dev
argocd app history api-gateway-dev
argocd app rollback api-gateway-dev <ID>
argocd app logs api-gateway-dev
```

Dev auto-syncs. Prod needs a manual `argocd app sync`. See the [runbook](runbook.md) for rollback procedures.

## Upgrade

1. Download the new `install.yaml` for the target tag to a temporary file. Read the upstream release notes.
2. Replace `k8s/argocd/install/install.yaml` with it, unmodified.
3. Update the version and SHA-256 on this page and in `kustomization.yaml`'s header in the same commit.
4. Render, check the patches still apply (container names can change between versions), run `kubectl diff --server-side -k k8s/argocd/install` and read it, then apply with `--server-side`. Never use `--force-conflicts`.

## Troubleshooting

- **`kubectl` times out.** Your public IP is not in the EKS allowlist. See ADR-0014.
- **A pod stays `Pending`.** Run `kubectl -n argocd describe pod <pod>`. The usual cause is no node with enough free memory or pod slots. Check `kubectl describe nodes` for requested memory (above about 90% a node can go NotReady) and pod slots (17 per node).
- **A patch did not apply.** `kubectl kustomize k8s/argocd/install` fails when a patch target is missing. Check the workload and container names against `install.yaml`.
- **`argocd login` rejects the certificate.** Add `--insecure`, or `--grpc-web` if the port-forward drops long connections.
- **The `argocd-initial-admin-secret` is missing.** It was deleted after the password was changed. Reset the password through `argocd-secret` as described in the upstream documentation.
