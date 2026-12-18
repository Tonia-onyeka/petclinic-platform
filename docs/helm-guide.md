# Helm Deployment Guide

**Last Updated:** 2026-12-11
**Purpose:** How the generic `petclinic-service` Helm chart, its values files and the validation script work, and how to deploy, extend and change the 8 Petclinic services with them. Covers PETPLAT-111.

## Status at a glance

| Item | State |
|------|-------|
| Chart, 8 service values files, `dev.yaml`, `prod.yaml`, `scripts/validate-helm.sh` | **Implemented** |
| Dev: all 8 services, `helm lint`, `helm template`, assertions and `kubectl apply --dry-run=client` | **Validated** (historical result, 2026-12-04 and 2026-12-06): 8 of 8 passed, 260 assertions, 0 failures, exit code 0. The 2026-12-06 re-run with `--kube-dry-run` also passed the client-side dry-run, which only checks the rendered manifests and applies nothing. This is a validation result, not a deployment record: see the Argo CD rows below for the deployed state |
| Prod: all 8 services | **Partly validated** (historical result, 2026-12-04): 5 passed (config-server, discovery-server, api-gateway, genai-service, admin-server). 3 **failed** (customers-service, visits-service, vets-service) because of `REPLACE_WITH_PROD_RDS_ENDPOINT` |
| `kubectl apply --dry-run=client` on the rendered output | **Dev: passed**, 8 of 8 (2026-12-06, opt-in `--kube-dry-run`). **Prod: not run** (outstanding; Prod still fails to render for 3 services, see section 8) |
| Manual `helm upgrade --install` | **Documented, untested.** Dev is not deployed this way: Argo CD renders the chart (section 6) |
| Dev deployment through Argo CD | **Deployed.** Seven of the eight Dev applications are Synced and Healthy. `genai-service-dev` is OutOfSync / Missing because the `openai-api-key` Kubernetes secret is not configured (known exception), so not all eight are healthy. The `admin-server` deployment and rollback test (PETPLAT-116) passed: [results](dev-deployment-readiness.md#end-to-end-gitops-test-petplat-116) |
| Prod Argo CD Applications | **Manifests prepared, not applied, not deployed** (manual sync only; see [argocd.md](argocd.md)) |
| CI that updates image tags | **Implemented in the repository** (`update-image-tags.yml`, `update-tags.yml`). Its end-to-end behaviour is tracked in [dev-deployment-readiness.md](dev-deployment-readiness.md#verification-status-petplat-87) and was **not validated by PETPLAT-116**, which used manual tag commits |

Legend used in this guide: **Implemented** = files exist in the repository. **Locally validated** = checked with `helm lint`, `helm template` and the validation script, with no cluster involved. The optional `--kube-dry-run` check contacts the cluster API for discovery but creates and changes nothing. **Deployed** = running in a cluster (Dev only; nothing from this chart is deployed in Prod).

## Table of Contents

1. [Chart structure](#1-chart-structure)
2. [Values hierarchy and merge order](#2-values-hierarchy-and-merge-order)
3. [Deploy a service manually (documented, untested)](#3-deploy-a-service-manually-documented-untested)
4. [Add a new service](#4-add-a-new-service)
5. [Change resources, replicas, environment variables, probes, HPA and PDB](#5-change-resources-replicas-environment-variables-probes-hpa-and-pdb)
6. [ArgoCD integration](#6-argocd-integration)
7. [Validate with `scripts/validate-helm.sh`](#7-validate-with-scriptsvalidate-helmsh)
8. [Current limitations and PETPLAT-110 status](#8-current-limitations-and-petplat-110-status)

## 1. Chart structure

One generic chart, `helm/petclinic-service/`, deploys all 8 services (Chart version 0.1.0, no `appVersion`: each service is versioned by its image tag). Per-service and per-environment differences live only in `helm-values/`.

```
helm/petclinic-service/
├── Chart.yaml
├── values.yaml                 # defaults for every service
└── templates/
    ├── _helpers.tpl            # names, labels, selector labels, effective-values merge
    ├── deployment.yaml         # Deployment: probes, resources, init containers, env, secrets
    ├── service.yaml            # Service
    ├── configmap.yaml          # non-secret settings, passed to the pod as environment variables
    ├── serviceaccount.yaml     # ServiceAccount
    ├── hpa.yaml                # HorizontalPodAutoscaler, rendered only when enabled
    └── pdb.yaml                # PodDisruptionBudget, rendered only when enabled
```

| Template | What it renders | Notes |
|----------|-----------------|-------|
| `deployment.yaml` | Deployment named after the service | Image is `{image.registry}/{image.name}:{image.tag}`. Fails if `image.tag` or `image.name` is empty. Startup, readiness and liveness probes use the `http` port. `envFrom` references the ConfigMap. Omits `replicas` when autoscaling is enabled, so the HPA owns the count. Adds a `checksum/config` annotation so a ConfigMap change rolls the pods |
| `service.yaml` | Service named after the service | `type` comes from `service.type` (default `ClusterIP`). The port is `service.port`, and falls back to `containerPort` when `service.port` is not set. The chart default for `service.port` is 8080, and every service file sets its own |
| `configmap.yaml` | ConfigMap with `SPRING_PROFILES_ACTIVE` (from `springProfiles`) plus every key under `config` | Non-secret values only |
| `serviceaccount.yaml` | ServiceAccount | `automountServiceAccountToken: false` by default, no service uses the Kubernetes API |
| `hpa.yaml` | `autoscaling/v2` HPA | Only when `autoscaling.enabled`. Fails the render on invalid bounds or when no metric is set |
| `pdb.yaml` | `policy/v1` PDB | Only when `podDisruptionBudget.enabled`. Exactly one of `minAvailable` or `maxUnavailable` must be set |
| `_helpers.tpl` | Helpers | `fullname`, labels, selector labels and `petclinic-service.values` (the `serviceOverrides` merge) |

Every resource gets the `app.kubernetes.io/name`, `part-of=petclinic`, `managed-by` (`.Release.Service`, which is `Helm`) and `component` labels, plus `helm.sh/chart`. The chart has **no Ingress template**: the dev Ingress is a separate manifest in `k8s/base/ingress/`.

Naming: `fullnameOverride` in each service file sets the name of every resource and the Service DNS name (for example `config-server`). It is deliberately not derived from the release name, because pods reach each other by Service name and ArgoCD names releases `{service}-{env}`.

Setting `enabled: false` renders nothing for that service.

## 2. Values hierarchy and merge order

Helm values files are merged in this order, **later wins**:

1. **Chart defaults:** `helm/petclinic-service/values.yaml`
2. **Per-service:** `helm-values/{service}.yaml`
3. **Per-environment:** `helm-values/{env}.yaml` (`dev.yaml` or `prod.yaml`)

On the command line that is `-f helm-values/{service}.yaml -f helm-values/{env}.yaml`: the chart's own `values.yaml` is always first.

Maps merge key by key. **Lists are replaced as a whole, never merged item by item.** If you override `initContainers` (or `secrets`, `env`, `tolerations`), you must give the complete list.

### Where each setting lives

| Setting | File |
|---------|------|
| `image.registry` (ECR host plus `petclinic-{env}` prefix) | `helm-values/{env}.yaml` |
| `image.name`, `image.tag` | `helm-values/{service}.yaml` |
| `fullnameOverride`, `component`, `containerPort`, `service.port`, `springProfiles`, `config`, `secrets`, `initContainers`, probe or resource tweaks | `helm-values/{service}.yaml` |
| Replica count, HPA, PDB, environment-specific `config` (such as the database URL) | `helm-values/{env}.yaml`, through `serviceOverrides` |

### The `serviceOverrides` mechanism

An environment file is applied after the service file, so a top-level key in `{env}.yaml` overrides **every** service. To change one service in one environment, use `serviceOverrides`, keyed by the service's `fullnameOverride`:

```yaml
# helm-values/prod.yaml (excerpt)
replicaCount: 2                # default for every service
serviceOverrides:
  discovery-server:
    replicaCount: 1            # only this service
  api-gateway:
    autoscaling:
      enabled: true
      minReplicas: 2
      maxReplicas: 6
```

At render time the entry for the current service is **deep-merged over the merged values** (`petclinic-service.values` in `_helpers.tpl`), so only the keys listed change and everything else in the service file is kept. Entries for other services are ignored. Lists inside an override are still replaced whole.

Both environment files use this: `dev.yaml` sets the database URL for customers, visits and vets this way, and `prod.yaml` sets replicas, HPA, PDB and the database URL per service.

### Image tags and secrets

- **Tags:** `image.tag` is intentionally empty in the chart defaults, so rendering fails until a tag is set. Use a commit SHA (7 characters). **Never use `latest`.** The tag is written either by a manual commit to `helm-values/{service}.yaml` (as in PETPLAT-116) or by the CI tag-update workflow (see [section 6](#6-argocd-integration)).
- **Secrets:** Helm values never contain secret values. A secret is **referenced** by name as an environment variable read from an existing Kubernetes Secret:

  ```yaml
  secrets:
    - name: SPRING_DATASOURCE_PASSWORD   # environment variable in the container
      secretName: rds-credentials        # existing Kubernetes Secret
      key: password                      # key in that Secret
  ```

  The Secrets are created by External Secrets Operator from AWS Secrets Manager, not by this chart (see [secrets-management.md](secrets-management.md)). Never put a password, API key or token in any values file.

## 3. Deploy a service manually (documented, untested)

> **Not tested.** These manual commands are not recorded as having been run against a cluster, and the chart's own validation is `helm lint` and `helm template` (section 7). Prod cannot be deployed yet (section 8). Dev is deployed by Argo CD ([section 6](#6-argocd-integration)), whose Dev Applications use auto-sync with prune and self-heal, so change Dev through Git rather than with manual `helm` commands.

Prerequisites (each is outside this chart):
- The namespace exists (`petclinic-dev` or `petclinic-prod`, defined in `k8s/base/namespaces.yaml`).
- The Secrets the service references exist in that namespace (External Secrets Operator).
- The image tag set in `helm-values/{service}.yaml` exists in the environment's ECR repository.
- `kubectl` points at the right cluster. Always check the context first.

Render locally first (this part is validated and needs no cluster):

```bash
helm template customers-service-dev helm/petclinic-service/ \
  -n petclinic-dev \
  -f helm-values/customers-service.yaml \
  -f helm-values/dev.yaml
```

Install or upgrade (documented, untested):

```bash
helm upgrade --install customers-service-dev helm/petclinic-service/ \
  -n petclinic-dev \
  -f helm-values/customers-service.yaml \
  -f helm-values/dev.yaml
```

- Release name `{service}-{env}` matches what ArgoCD uses. The resource names do not depend on it (`fullnameOverride`).
- `-n` is required: the templates use `.Release.Namespace`, and the values files do not set a namespace.
- To try another image without editing a file you can add `--set image.tag=<sha>`. Prefer committing the tag to `helm-values/{service}.yaml` so Git stays the source of truth.
- Deploy in startup order: config-server, then discovery-server, then the rest. The init containers also wait for their dependencies.

Check and roll back (documented, untested):

```bash
helm -n petclinic-dev status customers-service-dev
helm -n petclinic-dev history customers-service-dev
helm -n petclinic-dev rollback customers-service-dev <revision>
```

## 4. Add a new service

1. **Create the service file** `helm-values/<new-service>.yaml`. Copy the closest existing file (for example `api-gateway.yaml` for a web service, `customers-service.yaml` for a database service) and set:
   - `fullnameOverride` (the Service DNS name), `component` (`server`, `service`, `gateway` or `admin`)
   - `image.name` (the ECR repository name under `petclinic-{env}/`) and `image.tag` (a commit SHA)
   - `containerPort` and `service.port`
   - `springProfiles` (`docker`, or `docker,mysql` for database services)
   - `config` (at least `CONFIG_SERVER_URL`), `secrets` (references only) and `initContainers` (complete container specs that wait for config-server and discovery-server)
   - **Do not copy the probe settings from `config-server.yaml`.** Keep the chart's default probe paths unless the new service really lacks the Actuator health groups (see the probe warning in [section 5](#5-change-resources-replicas-environment-variables-probes-hpa-and-pdb))
2. **Add per-environment settings**, only if they differ from the defaults, under `serviceOverrides.<new-service>` in `helm-values/dev.yaml` and `helm-values/prod.yaml` (replicas, HPA, PDB, database URL).
3. **Create the ECR repository** `petclinic-{env}/<new-service>` and push an image. The repositories are created by the Terraform ECR module from a list of service names.
4. **Teach the validation script about it.** `scripts/validate-helm.sh` has a fixed list of services and hard-coded expectations (port, init containers, replicas, ConfigMap keys, HPA, PDB). Add the new service there, otherwise it is not validated.
5. **Validate** with `bash scripts/validate-helm.sh --env dev --service <new-service>`, then the same for `prod`.
6. **Add the ArgoCD Applications:** one Application per service per environment, stored under `k8s/argocd/applications/{dev,prod}/` (shape in [section 6](#application-manifest-shape)). Committing a new or changed Application manifest to Git is not enough on its own: in PETPLAT-116 the live Application required a manual `kubectl apply` after its Git manifest changed.

## 5. Change resources, replicas, environment variables, probes, HPA and PDB

Make the change in the narrowest place that works, then re-run the validation script (section 7).

| To change | Where | Example |
|-----------|-------|---------|
| Resources for one service in all environments | `helm-values/{service}.yaml` | `resources: {requests: {cpu: 200m}, limits: {cpu: 1000m}}` (maps merge, so memory keeps the chart default of 128Mi request and 512Mi limit) |
| Resources for one service in one environment | `serviceOverrides.<service>.resources` in `{env}.yaml` | same shape |
| Replicas for all services in an environment | top-level `replicaCount` in `{env}.yaml` | `replicaCount: 2` |
| Replicas for one service in one environment | `serviceOverrides.<service>.replicaCount` | `replicaCount: 1` |
| Non-secret environment variable | `config:` in `{service}.yaml` (or `serviceOverrides.<service>.config` in `{env}.yaml`) | `CONFIG_SERVER_URL: "http://config-server:8888"`. Every key becomes an environment variable through the ConfigMap |
| Extra plain environment variable | `env:` list | `- {name: FOO, value: bar}`. This is a list: it is replaced whole when overridden |
| Secret-backed variable | `secrets:` list | name, Secret and key only. Never a value |
| Probe path or timing | `probes.startup`, `probes.readiness`, `probes.liveness` | `probes: {liveness: {periodSeconds: 20}}`. Maps merge, so the other probe fields keep their defaults. See the config-server warning below before changing a path |
| HPA | `autoscaling` (`enabled`, `minReplicas`, `maxReplicas`, `targetCPUUtilizationPercentage`) | needs at least one metric. Services with an HPA ignore `replicaCount` |
| PDB | `podDisruptionBudget` (`enabled`, `minAvailable` or `maxUnavailable`) | set exactly one of the two |

Rules and traps:
- **Do not use `latest`** or an empty tag.
- **Lists replace, maps merge.** To add one init container you must repeat the existing ones.
- **A top-level key in `{env}.yaml` beats the service file for every service**, which can silently undo a per-service setting. Use `serviceOverrides` for a single service.
- **Probe paths: config-server is a special case.** The chart defaults are `/actuator/health` for startup, `/actuator/health/readiness` for readiness and `/actuator/health/liveness` for liveness. `helm-values/config-server.yaml` overrides readiness and liveness to `/actuator/health`, because (as its comments explain) the Config Server image has no Actuator, `/actuator/health` is answered by the config endpoint, and the `/readiness` and `/liveness` sub-paths return 404. **Do not copy this override to other services.** Pointing another service's readiness and liveness probes at the generic `/actuator/health` weakens the check (it no longer separates "ready" from "alive"), and copying the file wholesale as a template carries the override along. For a new service, start from a file of a service that uses the default paths, and change a probe path only when you have confirmed the service needs it.
- HPA needs Metrics Server on the cluster. Terraform manages it as the `metrics-server` EKS add-on, version `v0.9.1-eksbuild.4` (PETPLAT-72, `terraform/modules/eks/`). It was applied to `petclinic-dev` on 2026-12-17 and verified: add-on `ACTIVE`, Deployment 2/2 replicas ready, Metrics API available, `kubectl top nodes` and `kubectl top pods -A` working. It is not yet applied to prod. Without Metrics Server the HPAs render but cannot scale.
- Changing a ConfigMap value changes the `checksum/config` annotation and rolls the pods on the next sync or upgrade.
- `scripts/validate-helm.sh` encodes the expected configuration (see section 7). A deliberate change to ports, replicas, HPA, PDB, probes, init containers or ConfigMap keys makes the script fail until you update its expectations in the same change.

## 6. ArgoCD integration

Argo CD (v3.6.4) is installed on the Dev cluster and manages the Dev applications. Epic 17 is complete for Dev: installation (PETPLAT-112), Dev Applications (PETPLAT-113), RBAC (PETPLAT-115) and the end-to-end test (PETPLAT-116). The Prod configuration (PETPLAT-114) is complete as prepared manifests only. Install, access and RBAC are in [argocd.md](argocd.md).

| | Dev | Prod |
|---|-----|------|
| Application manifests | `k8s/argocd/applications/dev/`, 8 files (PETPLAT-113) | `k8s/argocd/applications/prod/`, 8 files (PETPLAT-114) |
| Sync policy | Automated, with prune and self-heal: a Git change to the chart or values files deploys to `petclinic-dev` | No `automated` block: manual sync only (`argocd app sync {service}-prod` or the UI) |
| State | **Implemented and deployed.** Seven of the eight applications are Synced and Healthy. `genai-service-dev` is OutOfSync / Missing because the `openai-api-key` Kubernetes secret is not configured, so not all eight are healthy | **Prepared, not applied.** The Applications are not registered in the cluster and nothing is deployed to Prod |

Also in `k8s/argocd/`: `install/` (`install.yaml`, `kustomization.yaml`, `namespace.yaml`) and the configuration files `argocd-cm.yaml` and `argocd-rbac-cm.yaml`.

How the Applications use this chart:
- One Application per service per environment (16 files in total), named `{service}-{env}`, which is also the release name and is why `fullnameOverride` exists: resource names must not follow the release name.
- Each Application uses this chart with `helm-values/{service}.yaml` first and `helm-values/{env}.yaml` second (the order in section 2), and deploys to `petclinic-dev` or `petclinic-prod`.
- `helm-values/dev.yaml` sets the Dev-only rollout `strategy`: `RollingUpdate` with `maxSurge: 0` and `maxUnavailable: 1`.

**Image tags.** CI is designed to build and push images and commit the new tag to `helm-values/{service}.yaml`; Argo CD then syncs it, and CI never runs `kubectl apply`. The CI workflow is described in [dev-deployment-readiness.md](dev-deployment-readiness.md#image-tag-update-mechanism-petplat-87), with its own verification status. PETPLAT-116 changed the `admin-server` tag with manual commits and verified the Argo CD auto-sync deployment and rollback in Dev ([results](dev-deployment-readiness.md#end-to-end-gitops-test-petplat-116)). It did not test Prod and did not validate the CI workflow.

### Application manifest shape

This is `k8s/argocd/applications/dev/customers-service.yaml` as it exists in the repository, with the repository URL replaced by a placeholder (the real file holds the platform repository's GitHub URL). `helm.valueFiles` paths are relative to the chart directory, which is why they climb out of `helm/petclinic-service/`.

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: customers-service-dev
  namespace: argocd
  labels:
    app.kubernetes.io/name: customers-service-dev
    app.kubernetes.io/part-of: petclinic
    app.kubernetes.io/managed-by: kubectl
    app.kubernetes.io/component: infrastructure
    environment: dev
spec:
  project: default
  source:
    repoURL: <platform-repository-url>
    targetRevision: main
    path: helm/petclinic-service/
    helm:
      valueFiles:
        - ../../helm-values/customers-service.yaml
        - ../../helm-values/dev.yaml
  destination:
    server: https://kubernetes.default.svc
    namespace: petclinic-dev
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
```

The Prod manifest (`applications/prod/customers-service.yaml`, prepared, not applied) differs in the name (`customers-service-prod`), the `environment: prod` label, the second value file (`../../helm-values/prod.yaml`), the namespace (`petclinic-prod`) and in having **no `syncPolicy.automated` block**. A Prod sync is therefore manual (`argocd app sync customers-service-prod` or the UI). Adding a new service means adding one such file per environment. In PETPLAT-116 the live Application required a manual `kubectl apply` after its Git manifest changed.

The tag-update step that the CI workflow runs (`update-tags.yml`) is:

```bash
yq -i '.image.tag = strenv(TAG)' helm-values/${service}.yaml
```

## 7. Validate with `scripts/validate-helm.sh`

Local validation only: it uses `helm lint` and `helm template` and text assertions on the output. It does not contact AWS or a cluster unless you pass `--kube-dry-run`. Run it from the repository root in a bash shell (Git Bash or WSL on Windows). It needs only `helm` and standard shell tools.

```bash
bash scripts/validate-helm.sh                                  # all 16 combinations
bash scripts/validate-helm.sh --env dev                        # 8 Dev services
bash scripts/validate-helm.sh --env prod                       # 8 Prod services
bash scripts/validate-helm.sh --env dev --service genai-service
bash scripts/validate-helm.sh --help
```

Optional checks (off by default):
- `--kube-dry-run`: runs `kubectl apply --dry-run=client` on each rendered file. It reads the current kubeconfig context and may contact its API server for discovery. Skipped (reported `SKIP`) when `kubectl` or a context is missing. `--dry-run=server` is never used.
- `--kubeconform` with `--schema-dir <dir>`: schema check against local schemas. Needs `kubeconform` installed. Never downloads schemas.

For each service and environment the script:
1. Runs `helm lint` (service file, then environment file).
2. Runs `helm template` with release name `<service>-<env>` and namespace `petclinic-<env>`.
3. Checks the rendered manifests: ports, ConfigMap keys and values, `envFrom`, pod labels against selectors, secret references, probes, init containers in full, replicas, HPA, PDB, the exact set of resources, and the absence of `REPLACE_WITH_*` placeholders.

Reading the output:

| Output | Meaning |
|--------|---------|
| `[PASS] dev/config-server (lint, template, 31 assertions)` | Lint, render and all assertions passed |
| `[FAIL] prod/customers-service (1 problem(s), 50 assertions run)` followed by indented `- …` lines | The listed problems failed. The other assertions ran |
| `Summary: 8 combination(s), 5 passed, 3 failed` and a `Failed:` list | Totals |
| `Not run: kubectl client dry-run` | The optional dry-run was not requested |

Exit status: `0` all selected checks passed (skips do not fail), `1` a check failed, `2` usage or setup error.

Troubleshooting:

| Message or symptom | Cause | Fix |
|--------------------|-------|-----|
| `unresolved placeholders in rendered output: REPLACE_WITH_PROD_RDS_ENDPOINT` | A value still holds a placeholder | Set the real value in the values file. Do not invent one |
| `image.tag is required (commit SHA, set by CI)` | `image.tag` is empty | Set a commit SHA in `helm-values/{service}.yaml` |
| `image.name is required` | Missing `image.name` | Set it in the service file |
| `autoscaling.enabled is true but no metric is configured`, or `maxReplicas … must be at least minReplicas` | Invalid HPA settings | Fix `autoscaling` (whole numbers >= 1, at least one metric) |
| `podDisruptionBudget: set exactly one of minAvailable … or maxUnavailable` | Both or neither set | Set one. Use `minAvailable: null` to drop the default |
| `secrets[0].secretName is required` and similar | Incomplete secret reference | Give name, `secretName` and `key` |
| Assertion fails after an intended change (ports, replicas, init containers, ConfigMap keys, HPA, PDB) | The script's hard-coded expectations are out of date | Update the expectations in `scripts/validate-helm.sh` in the same change |
| `resource kinds: expected [<kinds>], got [<kinds>]` | The rendered set of resources differs from what the script expects for that service and environment: an extra resource, a missing one, or a duplicate or unrecognised document | Check `enabled`, `autoscaling.enabled` and `podDisruptionBudget.enabled` for that service and environment. If the change is intended, update the expectations in `scripts/validate-helm.sh` |
| `error: helm is not installed or not on PATH` (exit 2) | Helm missing | Install Helm |
| YAML or template parse error from `helm lint` | Invalid YAML in a values file | Fix the syntax. YAML validity is established by Helm, not by the script |
| `SKIP` for `--kube-dry-run` | No `kubectl` or context | Install `kubectl` or set a context. The check stays outstanding |

Note: the assertions are text-based checks on Helm's output, not full YAML validation.

## 8. Current limitations and PETPLAT-110 status

PETPLAT-111 depends on PETPLAT-110 (Helm template validation). PETPLAT-110 is **not complete**: Dev validation passed (2026-12-06), Prod validation is outstanding. The table records those validation results (historical, as of 2026-12-04 to 2026-12-06; Prod was not re-run since). It is separate from the deployment state in section 6.

| PETPLAT-110 criterion | Status (historical) |
|-----------------------|--------|
| `helm lint helm/petclinic-service/` passes | Done (run by the script for every service) |
| `helm template` valid for 8 services with Dev values | **Done**: 8 of 8 passed, 260 assertions, 0 failures, exit code 0 (first run 2026-12-04, re-run 2026-12-06) |
| `helm template` valid for 8 services with Prod values | **Not met**: 5 passed (config-server, discovery-server, api-gateway, genai-service, admin-server), 3 failed (customers-service, visits-service, vets-service) |
| `kubectl apply --dry-run=client` passes | **Met for Dev**: 8 of 8 passed (2026-12-06). **Not met for Prod**: not run |
| Rendered output matches expected | Met for the 8 Dev services and the 5 passing Prod services |
| `scripts/validate-helm.sh` exists | Done |

Dev client dry-run (historical, 2026-12-06): `bash scripts/validate-helm.sh --env dev --kube-dry-run`, run against the `petclinic-dev` EKS cluster with a temporary kubeconfig. All 8 Dev services passed Helm lint, template rendering, assertions (260 in total, 0 failures) and `kubectl apply --dry-run=client`. Only client-side dry-run was used. The cluster API was contacted for discovery, and no resource was created, changed or deployed, so this result says nothing about the state of the running Dev workloads. For the deployed Dev state, see section 6.

Why the three Prod services fail: `helm-values/prod.yaml` still contains `REPLACE_WITH_PROD_RDS_ENDPOINT` for customers, visits and vets. The failure is an unresolved placeholder, not a chart error. The placeholder cannot be filled yet because no Prod RDS instance exists, and Prod RDS has an unresolved backup-retention constraint (see [ADR-0015](adr/0015-rds-backup-and-storage-deviations.md)).

Other limitations:
- **Dev is deployed from this chart through Argo CD** (section 6). Seven of the eight Dev applications are Synced and Healthy, and the PETPLAT-116 deployment and rollback test passed for `admin-server`. `genai-service-dev` is OutOfSync / Missing because the `openai-api-key` secret is not configured (not created during PETPLAT-116), so GenAI is not deployed and not all eight Dev applications are healthy. The record is in [dev-deployment-readiness.md](dev-deployment-readiness.md). **Nothing from this chart is deployed to Prod.**
- **Prod images:** an earlier read-only AWS inspection (2026-12-04) found none of the 8 `petclinic-prod/{service}` ECR repositories, so no Prod images existed then. This guide does not re-check AWS, so confirm before relying on it. The `image.tag` lives in the shared service files, so Dev and Prod currently use the same tag (`e8b747a`), which was built and pushed for Dev.
- **Prod Argo CD Applications are prepared but not applied** (section 6).
- **CI tag-update workflow:** implemented in the repository. PETPLAT-116 did not validate it (it used manual tag commits), and its current verification status is not established there (see [dev-deployment-readiness.md](dev-deployment-readiness.md#verification-status-petplat-87)).
- **Metrics Server:** Terraform manages it as the `metrics-server` EKS add-on, version `v0.9.1-eksbuild.4` (PETPLAT-72, `terraform/modules/eks/`). It was applied to `petclinic-dev` on 2026-12-17 and verified: add-on `ACTIVE`, Deployment 2/2 replicas ready, Metrics API available, `kubectl top nodes` and `kubectl top pods -A` working. It is not yet applied to prod. The Prod HPAs cannot scale without it.
- **The chart has no Ingress template**; the Dev Ingress is a separate manifest.
- The older Kustomize overlays in `k8s/overlays/` remain in the repository for reference. Dev is deployed through Helm and Argo CD, and this guide documents the Helm path only.
