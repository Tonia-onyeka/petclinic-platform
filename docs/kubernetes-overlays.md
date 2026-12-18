# Kubernetes Base and Environment Overlays

**Last Updated:** 2026-11-27
**Purpose:** How the E-8 base manifests and E-9 overlays are laid out, which settings differ between Dev and Prod, and how they translate into Helm values in E-16. Covers PETPLAT-38 to PETPLAT-47.

**Status (2026-11-27):** The manifests render and pass offline validation. **Nothing has been applied to a cluster.** Before a Dev deployment see [dev-deployment-readiness.md](dev-deployment-readiness.md).

**Related:** [Kubernetes Manifests (spec)](technical-spec.md#kubernetes-manifests), [Kubernetes Overlays (spec)](technical-spec.md#kubernetes-overlays), [Helm Charts (spec)](technical-spec.md#helm-charts), [secrets-management.md](secrets-management.md), [database-initialization.md](database-initialization.md)

## Table of Contents

1. [Layout](#layout)
2. [Render and validate](#render-and-validate)
3. [Environment settings](#environment-settings)
4. [Image tags and RDS endpoint](#image-tags-and-rds-endpoint)
5. [Horizontal Pod Autoscaler](#horizontal-pod-autoscaler)
6. [Translation into Helm values](#translation-into-helm-values)
7. [Differences from the sources](#differences-from-the-sources)
8. [Known risks](#known-risks)
9. [Corrective review](#corrective-review)

## Layout

| Path | Content | Applied by |
|------|---------|------------|
| `k8s/base/namespaces.yaml` | Both namespaces (PETPLAT-38) | Its own `kubectl apply -f` |
| `k8s/base/kustomization.yaml` and `k8s/base/{service}/` | Deployment, Service, ConfigMap, ServiceAccount for 8 services | Through an overlay only |
| `k8s/overlays/{dev,prod}/` | Namespace, replicas, images, RDS URL; HPA in Prod | `kubectl apply -k` |
| `k8s/overlays/{dev,prod}/external-secrets/` | Store and ExternalSecrets (E-7) | Separately, before the application overlay |
| `k8s/base/ingress/ingress.yaml` | Dev Ingress (E-6) | Separately; creates a billed ALB |

The three separate items are deliberately not part of the application overlay: the namespaces would collide under the namespace transformer, the transformer would move the `external-secrets-sa` ServiceAccount out of its namespace, and the Ingress starts charges. There is no Prod Ingress yet.

The base uses the namespace `petclinic-ENV`, as the E-7 base does, so applying it directly fails.

## Render and validate

No cluster is needed:

```bash
kubectl kustomize k8s/base
kubectl kustomize k8s/overlays/dev
kubectl kustomize k8s/overlays/prod
```

Client-side check (reads API discovery from the current context, creates nothing):

```bash
kubectl apply --dry-run=client -k k8s/overlays/{env}
```

## Environment settings

| Setting | Dev | Prod |
|---------|-----|------|
| Namespace | `petclinic-dev` | `petclinic-prod` |
| Replicas: config-server, discovery-server, api-gateway | 1 | 2 |
| Replicas: customers, visits, vets | 1 | 2 |
| Replicas: genai-service, admin-server | 1 | 1 |
| CPU request / limit (all but gateway) | 100m / 500m | 100m / 500m |
| CPU request / limit (api-gateway) | 200m / 1000m | 200m / 1000m |
| Memory request / limit | 128Mi / 512Mi | 128Mi / 512Mi |
| HPA | None | 5 services |
| Image tag | Commit SHA | Commit SHA or release tag |

**Resources are the same in both environments.** PETPLAT-45 allows smaller Dev limits and PETPLAT-46 asks for increases "where appropriate", but neither source gives values. Dev keeps the base values: they are already the minimum in the spec, and the project fixes memory at 128Mi / 512Mi. Prod is not increased: the nodes are the same `t4g.small` size and there is no load measurement to size from. Revisit after load testing (PETPLAT-102).

## Image tags and RDS endpoint

Each overlay `kustomization.yaml` holds both values.

| Value | Placeholder | Replace with | When |
|-------|-------------|--------------|------|
| `images[].newTag` (8 entries) | `<TAG>` | Application commit short SHA (Prod: or release tag), never `latest` | PETPLAT-85 |
| JDBC host (one patch) | `RDS_ENDPOINT_DEV`, `RDS_ENDPOINT_PROD` | `terraform -chdir=terraform/environments/{env} output -raw rds_endpoint` | Before deploying |
| `images[].newName` | Set (account `414348678916`, as in the E-7 overlays) | Change only if the account changes | - |

The placeholders are not valid image tags or host names: applied unchanged, pods report `InvalidImageName` and the database services cannot connect.

## Horizontal Pod Autoscaler

Prod only (`k8s/overlays/prod/hpa.yaml`, `autoscaling/v2`, CPU utilization 70%).

| Service | Min | Max |
|---------|-----|-----|
| api-gateway | 2 | 6 |
| customers-service | 2 | 4 |
| visits-service | 2 | 4 |
| vets-service | 2 | 4 |
| genai-service | 1 | 3 |

- **Metrics Server is required.** Terraform manages it as the `metrics-server` EKS add-on, version `v0.9.1-eksbuild.4` (PETPLAT-72, `terraform/modules/eks/`). It was applied to `petclinic-dev` on 2026-12-17 and verified: add-on `ACTIVE`, Deployment 2/2 replicas ready, Metrics API available, `kubectl top nodes` and `kubectl top pods -A` working. It is not yet applied to prod; apply and verify it there before relying on the HPAs. Until then the HPAs show `<unknown>` and do not scale.
- Check after installation: `kubectl get apiservice v1beta1.metrics.k8s.io` and `kubectl get hpa -n petclinic-prod`.
- Utilization is relative to the request (100m for most services), so JVM startup load can trigger scale-up.
- Re-applying the overlay resets scaled Deployments to the overlay replica count. The Helm chart should omit `replicas` when autoscaling is enabled.

## Translation into Helm values

For E-16 (PETPLAT-107 to PETPLAT-109).

| Kustomize source | Helm key | File |
|------------------|----------|------|
| Replica count | `replicaCount` | `helm-values/dev.yaml`: 1. `helm-values/prod.yaml`: 2 |
| Prod genai-service and admin-server: 1 replica | `replicaCount` | See below |
| `images[].newName` | `image.repository` | `petclinic-{env}` registry path per service |
| `images[].newTag` | `image.tag` | Written by CI; the chart default must not be `latest` |
| `imagePullPolicy: Always` | `image.pullPolicy` | The spec chart default is `IfNotPresent`; set `Always` |
| Resources | `resources` | Chart default; api-gateway override in its service file |
| HPA | `autoscaling.enabled`, `.minReplicas`, `.maxReplicas`, `.targetCPUUtilizationPercentage` | Off in `dev.yaml`; per-service bounds |
| Pod disruption budget | `podDisruptionBudget.enabled` | PETPLAT-88; not part of these overlays |
| JDBC URL | `env` or ConfigMap value | Per environment |
| Probes | `probes` | The chart also needs `startupProbe`, and config-server needs `/actuator/health` for all three |
| Init containers | `initContainers` | Per service, including the visits-service wait for customers-service |
| Security context | `securityContext` | Add `seccompProfile` and the container-level settings |

**Precedence trap:** the spec's command passes the environment file after the service file, so the environment file wins. A `replicaCount: 2` in `prod.yaml` overrides a `replicaCount: 1` in `genai-service.yaml`. The same applies to per-service autoscaling bounds. E-16 needs per-service, per-environment values (for example a third values file) or a template rule.

## Differences from the sources

`docs/technical-spec.md` and `docs/jira-backlog.md` are unchanged.

| Source | Says | Implemented | Reason |
|--------|------|-------------|--------|
| Spec, Init Containers | Config and Discovery waits | visits-service also waits for customers-service | Spec Service Inventory: "After Customers (FK dependency)" |
| Spec, SecurityContext | No `seccompProfile` | `RuntimeDefault` at pod level | Requested for E-8; satisfies the `restricted` warning level |
| Spec, SecurityContext | Container block for the application | Also on init containers, with requests and limits | Every container follows the same rules |
| `.claude/rules/kubernetes.md`, E-6/E-7 manifests | `managed-by: kubectl` | `managed-by: Helm`, components `server`, `service`, `gateway`, `admin` | Spec Standard Labels and `CLAUDE.md` |
| Spec, Environment Variables | No `DISCOVERY_SERVER_URL` | Set on api-gateway | PETPLAT-43. The application does not read it |
| Spec, Config Server Details | `GIT_REPO` is for the `native` profile | Set to the Git URL | PETPLAT-39. Unused under the `docker` profile |
| Spec, Manifest File Structure | No token setting | `automountServiceAccountToken: false` on the 8 ServiceAccounts | No service uses the Kubernetes API. Carry into the Helm chart |

## Known risks

Found while checking the application and its configuration repository. None is fixed by these manifests. Measurements are from local Docker containers (2026-11-27), not from the cluster; see [Corrective review](#corrective-review).

| Risk | Detail |
|------|--------|
| Actuator exposed publicly | Confirmed locally: through api-gateway, `/actuator/{env,configprops,threaddump,loggers}` and `/api/customer/actuator/...` answer without authentication, and a `POST` to `loggers` changes log levels. Fix before applying the Ingress |
| Config Server has no real health check | No Actuator: `/actuator/health` is a configuration lookup. With a clone already present, cutting network access still returned 200. A new pod without access to GitHub returns 404, fails its startup probe and restarts. The first lookup took about 22 s at 0.5 CPU (probe timeout 5 s). A slow, rather than unreachable, GitHub was not tested |
| Startup time | The startup probe allows about 5 minutes. All 8 services started natively at their CPU limits in 48 to 208 s. Not measured on `t4g.small` |
| Memory | Idle use measured natively: 170 to 325 MiB per service, about 2.0 GiB for 8, against 1 GiB of requests. Under ARM emulation: up to 490 MiB of the 512Mi limit |
| Two Discovery Server replicas in Prod | Confirmed locally: both replicas are standalone, and one held every registration while the other held none. Lookups through the Service would fail intermittently |
| vets-service cache | `SPRING_PROFILES_ACTIVE=docker,mysql` replaces the `production` profile, so the Caffeine cache is off. The same override removes `production` from genai-service |
| Floating configuration | Config Server follows the `main` branch of the public configuration repository |
| Init image source | `busybox:1.36` comes from Docker Hub, which rate-limits anonymous pulls |

## Corrective review

Proposals from the review of 2026-11-27. **None is implemented**; each needs approval. Tests used the application JARs (commit `e8b747a`) in local containers.

| Topic | Proposal | Verified locally | Not verified |
|-------|----------|------------------|--------------|
| Config Server health | Application repository (read-only here): add `spring-boot-starter-actuator` to `spring-petclinic-config-server/pom.xml`. After that image is deployed, set `startupProbe` and `livenessProbe` to `/actuator/health/liveness`; readiness stays `/actuator/health` | A scratch build returned `UP`; liveness stayed 200 without GitHub, while `/actuator/health` returned 503 on a new instance without it | The probe change itself; a slow GitHub |
| Eureka replication (Prod) | Run discovery-server as a StatefulSet with a headless Service (`publishNotReadyAddresses: true`), keep the `discovery-server` ClusterIP Service, and set on each replica: own `EUREKA_INSTANCE_HOSTNAME`, `EUREKA_INSTANCE_PREFERIPADDRESS=false`, `EUREKA_CLIENT_REGISTERWITHEUREKA=true`, `EUREKA_CLIENT_FETCHREGISTRY=true`, `EUREKA_CLIENT_SERVICEURL_DEFAULTZONE` listing both | Environment variables alone gave two available peers, identical registries, survival of one replica and resync on restart | StatefulSet and Kubernetes DNS names |
| Actuator exposure | Set `MANAGEMENT_ENDPOINTS_WEB_EXPOSURE_INCLUDE=health,info,prometheus` on the services that have Actuator. Optionally also block the paths at the ALB | The variable overrides the configuration repository; `env` and `loggers` returned 404; health, readiness, liveness, Prometheus and an API route returned 200 | Effect on the Admin Server UI (fewer details expected); ALB rules |

An ALB path rule alone is not enough: the application also served `/%61ctuator/env` and `/actuator;x=1/env`. Kubelet probes and the ALB health check reach pods directly, so listener rules do not affect them.

For E-11: the config-server, discovery-server and admin-server JARs contain no Prometheus registry, so their spec scrape targets (`/actuator/prometheus`) are expected to fail.
