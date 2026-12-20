#!/usr/bin/python3 -I
"""Gera métricas de pods (fase e restarts) no formato do textfile collector. Só nomes; sem labels/envs do pod."""
import json
import os
import subprocess
import sys

KUBECTL = os.environ.get("KUBECTL", "/usr/local/bin/k3s kubectl").split()


def render(pods):
    phases = ["# TYPE kube_pod_status_phase gauge"]
    restarts = ["# TYPE kube_pod_container_status_restarts_total counter"]
    for pod in pods:
        base = f'namespace="{pod["metadata"]["namespace"]}",pod="{pod["metadata"]["name"]}"'
        status = pod.get("status", {})
        phases.append(f'kube_pod_status_phase{{{base},phase="{status.get("phase", "Unknown")}"}} 1')
        for c in status.get("containerStatuses", []):
            restarts.append(f'kube_pod_container_status_restarts_total{{{base},container="{c["name"]}"}} {int(c["restartCount"])}')
    return "\n".join(phases + restarts) + "\n"


def main(path):
    out = subprocess.run(KUBECTL + ["get", "pods", "-A", "-o", "json"], check=True, capture_output=True, timeout=30).stdout
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        f.write(render(json.loads(out)["items"]))
    os.chmod(tmp, 0o644)
    os.replace(tmp, path)


if __name__ == "__main__":
    main(sys.argv[1])
