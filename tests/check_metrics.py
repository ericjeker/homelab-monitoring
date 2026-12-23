"""Run on the Docker host, after two minutes of scrapes. Uses only the stdlib."""

import argparse
import json
from pathlib import Path
import subprocess
from string import Template
from urllib.parse import urlencode
from urllib.request import urlopen


def docker(*args):
    return subprocess.check_output(["docker", *args], text=True).strip()


def query(expr):
    params = urlencode({"query": expr})
    with urlopen(f"http://{metrics_ip}:8428/api/v1/query?{params}", timeout=10) as response:
        result = json.load(response)["data"]["result"]
    if not result or any(row["value"][1] in {"NaN", "+Inf", "-Inf"} for row in result):
        raise ValueError(f"Missing or invalid samples: {expr}")
    return result


args = argparse.ArgumentParser(description=__doc__)
args.add_argument("--fixtures", action="store_true", help="Also check two synthetic Compose projects")
args.add_argument("--coinup", action="store_true", help="Verify the live production feed and all CoinUp dashboards")
opts = args.parse_args()
containers = json.loads(docker("inspect", *docker("compose", "ps", "-q").splitlines()))
services = {c["Config"]["Labels"]["com.docker.compose.service"]: c for c in containers}
for name in ("grafana", "victoria-metrics", "cadvisor", "node-exporter", "runtime-proxy"):
    container = services[name]
    if container["HostConfig"]["PortBindings"] or container["HostConfig"]["NetworkMode"] == "host":
        raise ValueError(f"{name} has unexpected host exposure")

vm = services["victoria-metrics"]
metrics_ip = next(iter(vm["NetworkSettings"]["Networks"].values()))["IPAddress"]
env = dict(pair.split("=", 1) for pair in vm["Config"]["Env"])
variables = dict(host=env["MONITORED_HOST"], environment=env["MONITORED_ENVIRONMENT"], project=".+", service=".+")
stack = vm["Config"]["Labels"]["com.docker.compose.project"]
targets = query(Template('up{environment="$environment",host="$host"}').substitute(variables))
healthy = {row["metric"]["job"] for row in targets if row["value"][1] == "1"}
if not {"node", "victoria-metrics", "cadvisor"} <= healthy:
    raise ValueError(f"Check scrape targets: {targets}")

for path in sorted(Path("grafana/dashboards").glob("*.json")):
    dashboard = json.loads(path.read_text())
    for panel in dashboard["panels"]:
        for target in panel["targets"]:
            # A smoke stack can use a different Compose project to avoid collisions.
            expr = Template(target["expr"]).substitute(variables).replace('project="homelab-monitoring"', f'project="{stack}"')
            query(expr)
            if opts.fixtures and dashboard["uid"] == "homelab-docker":
                for project in ("coinup-fixture", "second-fixture"):
                    selected = query(Template(target["expr"]).substitute(variables, project=project, service="api"))
                    labels = [(r["metric"]["project"], r["metric"]["service"]) for r in selected]
                    if labels != [(project, "api")]:
                        raise ValueError(f"Unexpected service selection for {expr}: {labels}")
    print(f'{dashboard["title"]}: {len(dashboard["panels"])} panels OK')

if opts.coinup:
    receiver = services["metrics-ingest"]["HostConfig"]
    if receiver["PortBindings"] or receiver["NetworkMode"] == "host":
        raise ValueError("CoinUp receiver must only listen on the private Unix socket")
    selector = '{environment="coinup-production",host="coinup-prod-01"}'
    jobs = {"node", "cadvisor", "process", "api-blackbox", "alertmanager", "victoria-metrics"}
    targets = query(f'up{selector} == 1 and (time() - timestamp(up{selector}) < 90)')
    missing = jobs - {row["metric"]["job"] for row in targets}
    if missing:
        raise ValueError(f"Down or stale CoinUp targets: {sorted(missing)}")
    for path in sorted(Path("grafana/coinup").glob("*.json")):
        dashboard = json.loads(path.read_text())
        panels = [p for p in dashboard["panels"] if p["type"] != "row"]
        for panel in panels:
            for target in panel["targets"]:
                query(target["expr"])
        print(f'CoinUp / {dashboard["title"]}: {len(panels)} panels OK')
