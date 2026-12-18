# Observability Implementation and Evidence

**Last Updated:** 2026-12-17 (documentation corrections only; no new live validation)
**Purpose:** Records what Epic 11 delivered to Dev, the evidence for it, and what remains open.
**Scope:** PETPLAT-55, 56, 57, 58, 59, 60 and 103
**Environment:** Dev (`petclinic-dev`, EKS 1.36, `eu-central-1`, 3 x t4g.medium). Production was not changed or deployed.
**Date of deployment and verification:** 2026-12-16. Every **[Live]** result below dates from then and has not been re-checked.
**Release history:** see the table below
**Overall status:** **Epic 11: Observability components deployed and live-verified in Dev. Alert triggering and end-to-end notification delivery through Alertmanager remain outstanding.** See [Acceptance summary](#13-acceptance-summary-and-release-status), including the coverage limits of each component.
**Status confirmation:** the project owner confirmed on 2026-12-17 that all Epic 11 components were deployed and verified live in Dev. The recorded evidence is from 2026-12-16; its scope is as stated in each section.

| PR | Merge commit | Content |
|----|--------------|---------|
| #5 | `a7f3cd3` | Observability platform implementation (feature commit `d139cbc`, 42 files) |
| #6 | `d2e1c6a` | Reconcile Dev Terraform configuration with the live environment (commit `a88f721`, 4 files; merged 2026-12-17) |

## Table of contents

- [1. Overview and objectives](#1-overview-and-objectives)
- [2. Architecture and stack](#2-architecture-and-stack)
- [3. Implementation by ticket](#3-implementation-by-ticket)
- [4. EKS worker node upgrade](#4-eks-worker-node-upgrade)
- [5. Deployment and health verification](#5-deployment-and-health-verification)
- [6. Prometheus targets and alert rules](#6-prometheus-targets-and-alert-rules)
- [7. Grafana dashboards and datasources](#7-grafana-dashboards-and-datasources)
- [8. Logging: Loki and Fluent Bit](#8-logging-loki-and-fluent-bit)
- [9. Tracing: Zipkin](#9-tracing-zipkin)
- [10. Alertmanager](#10-alertmanager)
- [11. Access](#11-access)
- [12. Outstanding limitations and deferred work](#12-outstanding-limitations-and-deferred-work)
- [13. Acceptance summary and release status](#13-acceptance-summary-and-release-status)

## How to read the evidence

| Label | Meaning |
|-------|---------|
| **[Live]** | Observed on the Dev EKS cluster |
| **[Local]** | Run on a workstation (containers or jars) with the repository's configuration |
| **[Test data]** | Run against made-up metrics shaped like the real ones. Shows that queries and rules fit, not that the cluster produces that data |

This document contains no screenshots. Any screenshots of browser checks are held separately by the project owner and were not reviewed when writing it.

---

## 1. Overview and objectives

Give the PetClinic platform metrics, dashboards, alerting, centralized logging and distributed tracing, all running inside the cluster with no AWS-side observability resources.

The platform has eight application services. **Seven are running in Dev. `genai-service` is not deployed** (`genai-service-dev` is `OutOfSync` / `Missing`; its `openai-api-key` Secret is not configured), so it has no live metrics, logs or traces.

Coverage is not complete for all eight services (as of 2026-12-16):

| Service | Application metrics | Logs in Loki | Traces in Zipkin |
|---------|---------------------|--------------|------------------|
| `api-gateway` | Scraped | Collected | Observed |
| `customers-service` | Scraped | Collected | Observed |
| `visits-service` | Scraped | Collected | Observed |
| `vets-service` | Scraped | Collected | Observed |
| `config-server` | No scrape job | Collected | None |
| `discovery-server` | No scrape job | Collected | None |
| `admin-server` | No scrape job | Collected | None |
| `genai-service` | Not deployed | Not deployed | Not deployed |

## 2. Architecture and stack

```
 petclinic-dev                                    monitoring
 +------------------------------+   scrape   +--------------------------+
 | gateway, customers, visits,  |<-----------| Prometheus               |--alerts--> Alertmanager --X (no channel)
 | vets  (:9091 /actuator/...)  |            +-----------^--------------+                  ^
 |                              |                        |                                 |
 | all pods: stdout             |   kube-state-metrics, kubelet cAdvisor                   |
 +------|-------------|---------+                        |                                 |
        | logs        | traces                     Grafana --queries--> Prometheus, Loki   |
        v             v                                                                    |
   Fluent Bit ---> Loki (monitoring) -------------- log alert rules -----------------------+
                 Zipkin (tracing namespace)
```

| Component | Version | Namespace | Argo CD app | Storage |
|-----------|---------|-----------|-------------|---------|
| Prometheus | v3.1.0 | `monitoring` | `prometheus-dev` | 10Gi, 7 days (8GB cap) |
| kube-state-metrics | v2.20.0 | `monitoring` | `prometheus-dev` | none |
| Alertmanager | v0.29.0 | `monitoring` | `prometheus-dev` | `emptyDir` |
| Grafana | 12.4.17 | `monitoring` | `grafana-dev` | 5Gi |
| Loki | 3.7.11 | `monitoring` | `logging-dev` | 10Gi, 7 days |
| Fluent Bit | 4.2.8 | `monitoring` | `logging-dev` | node `hostPath` for read positions |
| Zipkin | 3.6.1 | `tracing` | `zipkin-dev` | in memory, 50,000 spans |

All Services are `ClusterIP`; access is by port-forward. There is no `alertmanager-dev` application: Alertmanager is part of `prometheus-dev`.

Manifests: [`k8s/platform/`](../k8s/platform/), [`k8s/argocd/platform/dev/`](../k8s/argocd/platform/dev/), dashboards in [`k8s/base/observability/grafana-dashboards/`](../k8s/base/observability/grafana-dashboards/).

## 3. Implementation by ticket

| Ticket | What was built |
|--------|----------------|
| **55** | Scrape jobs for gateway, customers, visits and vets on management port 9091; a DNS-discovered job for genai that has no target until its Service exists; kube-state-metrics (pods and Deployments in `petclinic-dev` only); kubelet cAdvisor scrape with TLS verification and least-privilege RBAC |
| **56** | Grafana StatefulSet with provisioned Prometheus and Loki datasources; admin credentials from the hand-created Secret `grafana-admin` (not in Git) |
| **57** | 12 dashboards; the 8 per-service ones are generated by [`scripts/generate-grafana-dashboards.py`](../scripts/generate-grafana-dashboards.py) |
| **58** | Six Prometheus alert rules with `promtool` unit tests |
| **59** | Single-binary Loki with two log alert rules; Fluent Bit DaemonSet collecting `petclinic-dev` container logs, labelled `namespace`, `pod`, `container` |
| **60** | Zipkin, plus `MANAGEMENT_TRACING_EXPORT_ZIPKIN_ENDPOINT` in [`helm-values/dev.yaml`](../helm-values/dev.yaml) for the five services that can export traces |
| **103** | Alertmanager with severity routing, grouping, inhibition and a Slack receiver that reads its webhook from an optional Secret |

No application source code was changed. A patch adding Prometheus support to config, discovery and admin was built and tested locally, then **not released**.

## 4. EKS worker node upgrade

The Dev worker nodes were changed from **3 x `t4g.small` to 3 x `t4g.medium`** on 2026-12-15, before the Epic 11 rollout. The change succeeded and was merged to `main` on 2026-12-17 in PR #6 (see [Git status](#git-status-of-the-node-change)).

| | Before | After |
|---|---|---|
| Node group | `petclinic-dev-nodes` | `petclinic-dev-nodes` (same name) |
| Instance type | `t4g.small` (2 vCPU, 2 GiB) | `t4g.medium` (2 vCPU, 4 GiB) |
| Desired / min / max | 3 / 2 / 4 | 3 / 2 / 4 |
| Pod limit per node | 11 (33 total) | 17 (51 total) |
| Allocatable memory per node | about 1,365Mi | about 3,288Mi |
| Kubelet | v1.36.5 | v1.36.7 (newer node AMI) |

### Why

- Two of the three small nodes had gone `NotReady` (kubelet stopped posting status). The remaining node was at its limit of 11 pods, and `prometheus-0` and the Argo CD application controller were `Pending`. **The likely cause was CPU and memory exhaustion; kubelet logs were not captured, so this is not confirmed.**
- A planning estimate (not a measurement) showed that the observability stack did not fit on the small nodes, nor on four of them. It adds Prometheus, Grafana, kube-state-metrics, Alertmanager, Loki, Zipkin and one Fluent Bit pod per node.
- Three medium nodes use 6 of the account's 8 On-Demand vCPUs. Four small nodes would have used all 8.

### How it was done

`instance_types` cannot be changed in place, so Terraform **deleted the old node group and then created the new one** from a saved plan targeted at `module.eks.aws_eks_node_group.this` (`1 added, 0 changed, 1 destroyed`).

| Time (UTC, 2026-12-15) | Event (CloudTrail) |
|------------------------|--------------------|
| 20:24:57 | `DeleteNodegroup` (deletion took about 18 minutes) |
| 20:43:09 | `CreateNodegroup` with `t4g.medium` |
| 20:44 | Three new nodes registered |

- **Downtime:** Dev had no working node group from the deletion until the new nodes joined, about 19 minutes.
- **Storage:** the Prometheus volume (`eu-central-1b`) reattached to a new node.
- **Recovery:** customers and visits were not ready straight after the change; all applications except genai were healthy later the same day.
- **Placement:** the scheduler put most pods on the first node (17 of 17), which later affected the Fluent Bit rollout.
- A blue-green option (`additional_node_group` in `terraform/modules/eks/`) was written but **not applied**. It is unused and still uncommitted, so it is not on `main`.

### Verification (read-only, 2026-12-16)

| Source | Result |
|--------|--------|
| `aws eks describe-nodegroup` | `ACTIVE`, `t4g.medium`, `AL2023_ARM_64_STANDARD`, on demand, 3 desired, no health issues |
| `aws eks list-nodegroups` | only `petclinic-dev-nodes` |
| `kubectl get nodes` | 3 `t4g.medium` arm64 nodes, `Ready`, pod limit 17 |
| Terraform state | `t4g.medium`, 3 desired |
| Health check after the Epic 11 rollout | 36 pods, none pending, unready or restarted |

```bash
export AWS_PROFILE=petclinic-bootstrap
aws eks describe-nodegroup --cluster-name petclinic-dev --nodegroup-name petclinic-dev-nodes --region eu-central-1 --query 'nodegroup.[status,instanceTypes,scalingConfig]'
kubectl --context petclinic-dev-<acct> get nodes -L node.kubernetes.io/instance-type
```

### Git status of the node change

**Merged:** PR #6 (merge commit `d2e1c6a`) put the Dev configuration on `main`: `t4g.medium`, minimum 2, desired 3, maximum 4 (`terraform/environments/dev/main.tf`). The same PR added `ecr:BatchGetImage` to the GitHub OIDC module and its test, and documented the existing-environment variables in `terraform.tfvars.example`.

A plan of commit `a88f721` in an isolated checkout, run on 2026-12-17 before the merge, showed 0 to add, 0 to change and 0 to destroy. It used the existing local `terraform.tfvars`, which is not in Git, so it does not show that a fresh clone works without those values.

**Still uncommitted (not part of PR #5 or PR #6):** the optional second node group code in `terraform/modules/eks/` with its Dev output, and several documentation updates, including this document.

### Related records

- **Cost:** the Graviton free trial noted in [`technical-spec.md`](technical-spec.md) applies to `t4g.small`, not `t4g.medium`, so these nodes are billed.
- **Earlier documentation:** the upgrade was not recorded in `docs/` before this document. [`argocd.md`](argocd.md) has since been updated to reflect 3 x `t4g.medium`, but that update is not yet committed. [`dev-deployment-readiness.md`](dev-deployment-readiness.md) still mentions `t4g.small` (checked 2026-12-17). [`technical-spec.md`](technical-spec.md) and [`jira-backlog.md`](jira-backlog.md) were reported on 2026-12-16 to mention it too; they have not been re-checked.

## 5. Deployment and health verification

**[Live] Deployment sequence**

1. PR #5 merged; `prometheus-dev` synced, and gateway, customers, visits and vets rolled out with new pods.
2. `grafana-dev` applied and verified.
3. `logging-dev` applied with node `ip-10-0-1-249` temporarily cordoned (it had been at its 17-pod limit), then uncordoned.
4. `zipkin-dev` applied and verified.

**[Live] Final health check, 16:31 UTC**

| Component | Result |
|-----------|--------|
| Cluster and nodes | `ACTIVE`; 3 of 3 `Ready`, no pressure conditions, none cordoned |
| Argo CD | `prometheus-dev`, `grafana-dev`, `logging-dev`, `zipkin-dev` `Synced` / `Healthy` on `a7f3cd3` |
| Pods | 36; none pending, unready, crash-looping or restarted |
| Volumes | Prometheus, Grafana and Loki PVCs `Bound` |
| Pods per node | 16/17, 9/17, 11/17 |

**[Local] Checks before release**

| Check | Result |
|-------|--------|
| `scripts/validate-helm.sh` | 13 of 16 pass. The 3 failures are prod DB services with the pre-existing placeholder `REPLACE_WITH_PROD_RDS_ENDPOINT` |
| Production Helm renders | All 8 identical to the renders taken before the change |
| Loki, Fluent Bit, Alertmanager | Own validators pass; a test log line flowed Fluent Bit → Loki → Alertmanager → a stand-in webhook |

## 6. Prometheus targets and alert rules

**[Live, 2026-12-16] Targets: 8 of 8 `up`.** These are 8 scrape targets, **not 8 application services**. Only four of them are PetClinic applications.

| Job | Targets | Type |
|-----|---------|------|
| `api-gateway` | 1 | PetClinic application |
| `customers-service` | 1 | PetClinic application |
| `visits-service` | 1 | PetClinic application |
| `vets-service` | 1 | PetClinic application |
| `kube-state-metrics` | 1 | Infrastructure exporter |
| `kubelet-cadvisor` | 3 (one per node) | Infrastructure (container metrics) |

An `up` target shows that the last scrape succeeded. It does not by itself show that request counts, error rates or latency series exist. **Those have not been freshly verified service by service, and cannot be claimed for all eight services.** A re-check attempted on 2026-12-17 did not run because the workstation's address was not on the EKS endpoint allowlist.

**Application metrics are available only for those four services.** `config-server`, `discovery-server` and `admin-server` have no Prometheus registry in their images and have no scrape job; they are covered by Kubernetes metrics (availability, restarts, memory, CPU). `genai-service` is not deployed.

**[Live, 2026-12-16]** All six rules were loaded with health `ok`; no alert was active. This shows the rules are configured and evaluating, not that they fire correctly.

| Alert | Condition | For | Severity |
|-------|-----------|-----|----------|
| `ServiceDown` | `up == 0` | 1m | critical |
| `DeploymentUnavailable` | a `petclinic-dev` Deployment has no available replica | 5m | critical |
| `HighErrorRate` | 5xx share > 5% (excluding `/actuator`) | 5m | warning |
| `HighLatency` | p95 > 500ms (excluding `/actuator`) | 5m | warning |
| `PodRestartLoop` | more than 3 restarts in 15m | 0m | critical |
| `HighMemoryUsage` | working set > 80% of limit | 5m | warning |

`DeploymentUnavailable` is additional to the five alerts in the ticket. It provides an availability alert for services that cannot be scraped, without raising a false `ServiceDown`.

**[Local]** `promtool` rule unit tests pass, including scenarios for missing application metrics and an absent genai. **No real alert has fired in the live Dev environment**, so firing behaviour is covered by automated tests only.

## 7. Grafana dashboards and datasources

| Dashboard | Content |
|-----------|---------|
| Service overview | Targets, request and error figures, plus Kubernetes replicas, memory and CPU |
| Service health | Scrape status, up/down history |
| Service HTTP | Request rate, errors, latency |
| JVM | Heap, non-heap, GC pauses, threads, CPU |
| Per service (8) | Request rate, error rate, p95/p99 for gateway, customers, visits, vets, genai. Kubernetes panels only for config, discovery, admin |

**[Live]** `grafana-0` ready; 12 dashboards loaded in the `PetClinic` folder; Prometheus and Loki datasource health checks succeed; anonymous access returns 401. Checks were made through Grafana's API from inside the pod; browser login was not tested by these checks.

**[Test data]** All 67 panel expressions returned data.

**Not verified:** provisioning a dashboard is not the same as verifying its data. **Not every panel has been confirmed with live data.** genai panels are empty because it is not deployed.

## 8. Logging: Loki and Fluent Bit

**[Live]**
- Fluent Bit 3 of 3 ready, one per node.
- Logs present in Loki for all seven running services: admin-server, api-gateway, config-server, customers-service, discovery-server, vets-service, visits-service. This is seven of eight: `genai-service` is not deployed.
- Loki rules `LogErrorSpike` and `JVMOutOfMemory` loaded.
- No Fluent Bit errors or dropped chunks in the 30 minutes before the final check.

**Observed issue:** at first deployment Fluent Bit started before Loki was ready and dropped 7 chunks. Errors stopped when Loki became ready. The default is one retry, so this can recur if Loki restarts. No retry setting has been changed.

**Not verified live:** deletion of logs after the 7-day retention period, and a log alert firing.

Query in Grafana Explore (Loki): `{namespace="petclinic-dev"}`

## 9. Tracing: Zipkin

**[Live]**
- Zipkin ready; UI and health endpoint respond through port-forward.
- Traces received from `api-gateway`, `customers-service`, `visits-service`, `vets-service`.
- Cross-service traces confirmed from the gateway to each of customers, vets and visits, using routed requests (`/api/customer/**`, `/api/vet/**`, `/api/visit/**`).

**Known limitations**
- **Gateway combined owner call:** `/api/gateway/owners/{id}` returns correct data, but the downstream spans for its calls to customers and visits are not linked to the gateway trace. The gateway builds that client with a plain `WebClient.builder()` (`ApiGatewayApplication.java` in the application repository), which adds no tracing. Fixing it needs an application change.
- config, discovery and admin have no tracing library; genai is not deployed.
- Most traces are background noise (health checks, scrapes, database connections, periodic HTTP calls). With the 50,000-span in-memory cap, real request traces are pushed out over time.
- Traces are lost when Zipkin restarts.

## 10. Alertmanager

| Setting | Critical | Warning |
|---------|----------|---------|
| First notification | immediately | after 30s |
| Group updates | 1m | 5m |
| Repeat | 1h | 4h |

- Grouped by `alertname`, `job`, `deployment`. One receiver: `slack`.
- Inhibition: `ServiceDown` suppresses `HighErrorRate` and `HighLatency` for the same job.

**[Live, 2026-12-16]** Alertmanager was deployed and healthy.
- Pod ready, no restarts; Service has one endpoint; UI loads through port-forward.
- Prometheus is configured with and connected to `alertmanager.monitoring:9093`; no send errors.
- Routing and the receiver were configured and reviewed: route tests with sample critical and warning labels resolve to `slack`; `amtool check-config` passes.
- A temporary silence that matched no real alert was created (`active`) and then deleted (`expired`), using the API behind the UI.

**Not verified**
- **No real notification has been delivered or verified. End-to-end alert notification delivery is not complete.**
- **Alertmanager has never received an alert from Prometheus** (0 sent, 0 received), because none has fired.
- **No Slack webhook is configured:** none is available, so the optional Secret `alertmanager-slack` is absent and nothing can be delivered. The local stand-in webhook test in section 5 is not delivery evidence for Dev.
- Inhibition has not been observed with real alerts.

Silences are held in an `emptyDir` and are lost if the pod is replaced.

## 11. Access

The EKS public endpoint only accepts allowlisted addresses. Set the profile, then run each port-forward in its own terminal.

```bash
export AWS_PROFILE=petclinic-bootstrap          # PowerShell: $env:AWS_PROFILE = "petclinic-bootstrap"
C=petclinic-dev-<acct>

kubectl --context $C port-forward svc/prometheus   -n monitoring 9090:9090
kubectl --context $C port-forward svc/grafana      -n monitoring 3000:3000
kubectl --context $C port-forward svc/alertmanager -n monitoring 9093:9093
kubectl --context $C port-forward svc/zipkin       -n tracing    9411:9411
```

| Tool | URL | Login |
|------|-----|-------|
| Prometheus | http://localhost:9090 (`/targets`, `/rules`, `/alerts`) | none |
| Grafana | http://localhost:3000 | from Secret `grafana-admin` |
| Alertmanager | http://localhost:9093 | none |
| Zipkin | http://localhost:9411 | none |

## 12. Outstanding limitations and deferred work

| Item | Affects | What is needed |
|------|---------|----------------|
| No notification channel; no verified alert delivery | 103, 58 | Slack webhook (no file change), or SMTP details and a receiver change; then a test alert |
| No application metrics for config, discovery, admin | 55, 57 | Application change (dependency), image rebuild, scrape jobs and dev exposure settings |
| genai not deployed | all | `openai-api-key` Secret and deployment |
| Gateway combined-call tracing | 60 | Application change |
| Zipkin noise | 60 | Filter actuator and similar observations, or adjust sampling |
| Fluent Bit retry | 59 | Set a retry limit |
| Request, error and latency data not freshly verified per service | 55, 57 | Read-only Prometheus queries from an allowlisted address |
| Optional second node group code is uncommitted and unused | none | Decide whether to keep it |
| Pod capacity: one node at 16/17 | 59 | Raise pod capacity (Terraform). Until then a Fluent Bit restart there can be blocked |
| Restart counts for gateway, customers, visits, vets, genai are not on a dashboard | 57 | Add an overview panel |
| Individual pod readiness is not collected; a deleted Deployment raises no alert | 58 | Additional metrics and rules |
| Production values (50Gi, 30/15 days) and production deployment | all | Separate work |

**Differences from [`technical-spec.md`](technical-spec.md):** scrape targets use port 9091 for gateway, customers, visits and vets instead of the application ports.

## 13. Acceptance summary and release status

**Status** describes deployment and live verification. It does not mean that every acceptance criterion is met: see the last column.

| Ticket | Status | Met | Limitations and outstanding items |
|--------|--------|-----|-----------------------------------|
| **55** Prometheus | **Deployed and live-verified** | Deployed, 15s scrape, persistent volume, port-forward access; 8 of 8 targets `up` (4 application, 4 infrastructure) | Application metrics from 4 of 8 services: no scrape job for config, discovery, admin; genai not deployed |
| **56** Grafana | **Deployed and live-verified** | Deployed, both datasources healthy, Secret credentials, persistent volume, port-forward access | Browser login not covered by the recorded checks |
| **57** Dashboards | **Provisioned and live-verified** | Overview and JVM dashboards, JSON in the required path, provisioned by ConfigMap; 12 loaded in live Grafana | Not every panel confirmed with live data; request, error and latency data not available for all 8 services |
| **58** Alert rules | **Deployed, loaded and verified; live alert firing outstanding** | All five required conditions, plus `DeploymentUnavailable`; stored in a ConfigMap; 6 rules loaded with health `ok` | No real alert has fired live; `ServiceDown` covers only scraped services |
| **59** Loki, Fluent Bit | **Deployed and live-verified** | Loki with 10Gi and 7-day setting, DaemonSet on all nodes, log alert rules loaded, Grafana datasource, no IRSA | Logs from 7 of 8 services (genai not deployed); production values; retention deletion not verified |
| **60** Zipkin | **Deployed and live-verified**, with a tracing limitation | Deployed in `tracing`, port 9411, endpoint set by ConfigMap, traces from 4 services | Combined owners call: downstream spans not linked; genai not traced |
| **103** Alertmanager | **Deployed, healthy, configured and verified; alert triggering and delivery outstanding** | Deployed, connected, severity routing and receiver reviewed, inhibition configured, silence created and expired, UI | No Slack webhook; no real alert triggered or received; notification delivery not verified |

Statuses are based on the criteria summarised in this table; they have not been re-checked against the Jira tickets.

**Release status:** released to Dev (PR #5) and healthy at the last check on 2026-12-16. PR #6 merged the node configuration on 2026-12-17. Not released to production. Alert triggering and notification delivery remain outstanding. The other limitations above should be accepted or moved to follow-up tickets before the Epic is closed.
