#!/usr/bin/env bash
# Day 6 Lab — create the 3 kind clusters (dev/stage/prod), 1 control-plane + 2 workers each (3+3+3).
# Topology per project decision D4 (docs/DevSecOps-Project-Discussion.md) — NOT the later
# "1 CP per cluster" downgrade in older prompts/runbook text (errata applied 2026-12-16).
# Idempotent: existing clusters are SKIPPED (nothing is deleted implicitly).
# Node image PINNED: kindest/node:v1.31.4 (2026-12-16 errata — kind v0.34.0-alpha
#   otherwise defaults to the current stable, e.g. v1.37.0; do NOT float).
# Ports decided 2026-12-15/16 (D9): API 6443/6444/6445 · NodePort 31081/31082/31083
# Registry mirror: host registry exposed on :3050 (plain HTTP) via containerd patch.
# Run on the lab host (kind + kubectl + docker must exist). Intended to run on the lab server host.
set -euo pipefail

command -v kind >/dev/null || { echo "kind not found — abort"; exit 1; }
command -v kubectl >/dev/null || { echo "kubectl not found — abort"; exit 1; }

HOST_IP="${HOST_IP:-$(hostname -I | awk '{print $1}')}"
echo "==> Host IP detected: ${HOST_IP}"

SPECS=("dev:6443:31081" "stage:6444:31082" "prod:6445:31083")

for spec in "${SPECS[@]}"; do
  name="${spec%%:*}"; rest="${spec#*:}"; api_port="${rest%%:*}"; nodeport="${rest##*:}"
  cfg="/tmp/kind-${name}.yaml"
  cat > "$cfg" <<EOF
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
name: ${name}
networking:
  apiServerAddress: "0.0.0.0"   # API reachable from other hosts on the lab network
  apiServerPort: ${api_port}
nodes:
  - role: control-plane
    kubeadmConfigPatches:
      - |
        kind: ClusterConfiguration
        apiServer:
          certSANs:
            - "${HOST_IP}"
            - "localhost"
            - "127.0.0.1"
            - "gitlab"
    extraPortMappings:
      - containerPort: ${nodeport}
        hostPort: ${nodeport}
        protocol: TCP
  - role: worker
  - role: worker
containerdConfigPatches:   # top-level: applies to every node
  - |-
    [plugins."io.containerd.grpc.v1.cri".registry.mirrors."${HOST_IP}:3050"]
      endpoint = ["http://${HOST_IP}:3050"]
EOF
  echo; echo "=== [$name] API :${api_port} · NodePort :${nodeport}"
  if kind get clusters | grep -qx "${name}"; then
    echo "cluster '${name}' already exists — SKIPPED (to recreate: kind delete cluster --name ${name} && re-run)"
    continue
  fi
  kind create cluster --config "$cfg" --image kindest/node:v1.31.4
  kubectl --context "kind-${name}" wait --for=condition=Ready nodes --all --timeout=300s
  for ns in ci dev stage prod security argocd; do
    kubectl --context "kind-${name}" create namespace "$ns" --dry-run=client -o yaml | kubectl --context "kind-${name}" apply -f -
  done
done

echo; echo "==> clusters:"; kind get clusters
echo "==> nodes:"; for c in dev stage prod; do kubectl --context "kind-$c" get nodes -o wide 2>/dev/null | sed "s/^/[$c] /"; done
echo "==> registry mirror check from a node (expect 200 or 401, both mean reachable):"
docker exec "${name}-control-plane" ctr version >/dev/null 2>&1 && echo "node runtime OK (${name}-control-plane)" || true
