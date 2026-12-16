#!/usr/bin/env python3
"""Generate one Grafana dashboard per Petclinic service (PETPLAT-57).

Usage:
    python scripts/generate-grafana-dashboards.py           # write service-<name>.json
    python scripts/generate-grafana-dashboards.py --check   # fail if the committed files are out of date

Edit SERVICES or the template below, never the generated files. --check also fails when a service's "scraped"
flag disagrees with the active jobs in the dev prometheus.yml, or a file is missing from the ConfigMap generator.
"""
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DASHBOARDS = ROOT / "k8s/base/observability/grafana-dashboards"
PROMETHEUS = ROOT / "k8s/platform/prometheus/overlays/dev/prometheus.yml"
# Hand-written dashboards that share the service-*.json name pattern.
HAND_WRITTEN = {"service-overview.json", "service-health.json", "service-http.json"}

NO_REGISTRY = "Its image has no Prometheus registry, so there is no application scrape."

# name (also the Prometheus job name), scraped, reason when not scraped
SERVICES = [
    ("api-gateway", True, ""),
    ("customers-service", True, ""),
    ("visits-service", True, ""),
    ("vets-service", True, ""),
    ("config-server", False, NO_REGISTRY),
    ("discovery-server", False, NO_REGISTRY),
    ("admin-server", False, NO_REGISTRY),
    ("genai-service", True, ""),
]

DATASOURCE = {"type": "prometheus", "uid": "prometheus"}


def panel(panel_id, kind, title, grid, expr, legend, defaults, description="", options=None):
    return {
        "id": panel_id,
        "type": kind,
        "title": title,
        "description": description,
        "datasource": DATASOURCE,
        "gridPos": dict(zip(("x", "y", "w", "h"), grid)),
        "targets": [{"refId": "A", "datasource": DATASOURCE, "expr": expr, "legendFormat": legend}],
        "fieldConfig": {"defaults": defaults, "overrides": []},
        "options": options or {
            "legend": {"displayMode": "table", "placement": "bottom", "calcs": ["lastNotNull", "max"]},
            "tooltip": {"mode": "multi"},
        },
    }


def text(content, height):
    return {
        "id": 1,
        "type": "text",
        "title": "Data availability",
        "gridPos": {"x": 0, "y": 0, "w": 24, "h": height},
        "options": {"mode": "markdown", "content": content},
    }


def status_panel(name, grid):
    # No data must not look healthy: it is grey and says so.
    return panel(2, "stat", "Scrape status", grid, f'up{{job="{name}"}}', "{{job}}", {
        "unit": "none",
        "noValue": "NOT MONITORED",
        "mappings": [{"type": "value", "options": {"0": {"text": "DOWN", "color": "red"},
                                                   "1": {"text": "UP", "color": "green"}}}],
        "thresholds": {"mode": "absolute", "steps": [{"color": "gray", "value": None}]},
    }, "UP/DOWN is whether Prometheus could scrape the service, not an application health check.",
        {"reduceOptions": {"calcs": ["lastNotNull"]}, "colorMode": "background"})


def kubernetes_panels(name):
    pod = f'namespace="petclinic-dev",container="{name}"'
    return [
        panel(3, "stat", "Available replicas", (6, 6, 6, 5),
              f'kube_deployment_status_replicas_available{{namespace="petclinic-dev",deployment="{name}"}}', "{{deployment}}",
              {"unit": "none", "noValue": "NOT DEPLOYED",
               "thresholds": {"mode": "absolute", "steps": [{"color": "red", "value": None}, {"color": "green", "value": 1}]}},
              "From Kubernetes, not from the application.",
              {"reduceOptions": {"calcs": ["lastNotNull"]}, "colorMode": "background"}),
        panel(4, "stat", "Restarts (15m)", (12, 6, 6, 5),
              f"sum(increase(kube_pod_container_status_restarts_total{{{pod}}}[15m]))", "restarts", {"unit": "none", "decimals": 0},
              options={"reduceOptions": {"calcs": ["lastNotNull"]}}),
        panel(5, "timeseries", "Memory working set", (0, 11, 12, 8),
              f"container_memory_working_set_bytes{{{pod}}}", "{{pod}}", {"unit": "bytes"}),
        panel(6, "timeseries", "CPU cores used", (12, 11, 12, 8),
              f"sum by (pod) (rate(container_cpu_usage_seconds_total{{{pod}}}[5m]))", "{{pod}}", {"unit": "none"}),
    ]


def http_panels(name):
    select = f'job="{name}",uri!~"/actuator.*"'
    count = "http_server_requests_seconds_count"
    error_rate = (f'sum(rate({count}{{job="{name}",status=~"5..",uri!~"/actuator.*"}}[5m])) / '
                  f'clamp_min(sum(rate({count}{{{select}}}[5m])), 1e-10) or max(up{{job="{name}"}} == 1) * 0')

    def quantile(q):
        return f"histogram_quantile({q}, sum by (le) (rate(http_server_requests_seconds_bucket{{{select}}}[5m])))"

    blank = "From histogram buckets over 5m. Blank when there were no requests."
    return [
        panel(3, "timeseries", "Request rate (RPS)", (6, 4, 18, 6), f"sum(rate({count}{{{select}}}[5m]))", "rps",
              {"unit": "reqps"}, "Application requests only; /actuator/* is excluded."),
        panel(4, "timeseries", "HTTP error rate (5xx)", (0, 10, 24, 7), error_rate, "5xx",
              {"unit": "percentunit", "min": 0}, "0% while the service is up with no 5xx responses."),
        panel(5, "timeseries", "Latency p95", (0, 17, 12, 8), quantile("0.95"), "p95", {"unit": "s"}, blank),
        panel(6, "timeseries", "Latency p99", (12, 17, 12, 8), quantile("0.99"), "p99", {"unit": "s"}, blank),
    ]


def dashboard(name, scraped, reason):
    if scraped:
        note = (f"**{name}** is scraped by Prometheus inside the cluster. Request figures exclude "
                "`/actuator/*` (probes, health checks, scrapes). DOWN means the scrape failed. NOT MONITORED means "
                "there is no target, which is the case for genai-service until it is deployed.")
        panels = [text(note, 4), status_panel(name, (0, 4, 6, 6))] + http_panels(name)
    else:
        note = (f"**Application metrics are not available for {name}.** {reason}\n\nThe panels below come from "
                "Kubernetes: availability, restarts, memory and CPU. There are no request rate, error rate or "
                "latency figures.")
        panels = [text(note, 6)] + kubernetes_panels(name)
    return {
        "uid": f"petclinic-svc-{name}",
        "title": f"PetClinic - {name}",
        "tags": ["petclinic", "service"],
        "timezone": "browser",
        "schemaVersion": 39,
        "version": 1,
        "editable": False,
        "refresh": "30s",
        "time": {"from": "now-1h", "to": "now"},
        "templating": {"list": []},
        "annotations": {"list": []},
        "panels": panels,
    }


def generated():
    return {f"service-{name}.json": json.dumps(dashboard(name, scraped, reason), indent=2) + "\n"
            for name, scraped, reason in SERVICES}


def read_lf(path):
    return path.read_bytes().decode("utf-8").replace("\r\n", "\n")


def check():
    problems = []
    files = generated()
    for filename, content in files.items():
        path = DASHBOARDS / filename
        if not path.is_file():
            problems.append(f"missing: {filename}")
        elif read_lf(path) != content:
            problems.append(f"out of date: {filename}")
    for path in DASHBOARDS.glob("service-*.json"):
        if path.name not in files and path.name not in HAND_WRITTEN:
            problems.append(f"not produced by the generator: {path.name}")
    listed = re.findall(r"^\s+- (\S+\.json)\s*$", read_lf(DASHBOARDS / "kustomization.yaml"), re.M)
    problems += [f"not in the ConfigMap generator: {f}" for f in files if f not in listed]
    jobs = set(re.findall(r"^  - job_name: (\S+)\s*$", read_lf(PROMETHEUS), re.M))
    for name, scraped, _ in SERVICES:
        if scraped != (name in jobs):
            problems.append(f"{name}: scraped={scraped} but prometheus.yml {'has' if name in jobs else 'has no'} job")
    return problems


def main(argv):
    if argv == ["--check"]:
        problems = check()
        for problem in problems:
            print(f"FAIL {problem}")
        print(f"{len(SERVICES)} dashboards checked: " + ("out of date" if problems else "up to date"))
        return 1 if problems else 0
    if argv:
        print(__doc__)
        return 2
    # Match the line endings of the hand-written dashboards in this checkout.
    newline = "\r\n" if b"\r\n" in (DASHBOARDS / "jvm.json").read_bytes() else "\n"
    for filename, content in generated().items():
        (DASHBOARDS / filename).write_bytes(content.replace("\n", newline).encode("utf-8"))
        print(f"wrote {filename}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
