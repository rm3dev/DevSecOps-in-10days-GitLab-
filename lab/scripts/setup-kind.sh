#!/usr/bin/env bash
# =============================================================================
# setup-kind.sh — Create the kind cluster + namespaces for the DevSecOps lab
# Usage:  bash scripts/setup-kind.sh
# Prerequisites: kind, kubectl installed on the host
# =============================================================================
set -euo pipefail

CLUSTER_NAME="devsecops"
HOST_IP="$(hostname -I | awk '{print $1}')"
KIND_CONFIG="/tmp/kind-config-${CLUSTER_NAME}.yaml"

echo "==> Host IP detected: ${HOST_IP}"

# --- Generate kind config with a registry mirror for the GitLab registry ---
# This lets kind nodes pull images from the GitLab registry running on the host.
cat > "${KIND_CONFIG}" <<EOF
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
name: ${CLUSTER_NAME}
networking:
  apiServerAddress: "0.0.0.0"   # reachable from Runner job containers via host-gateway
  apiServerPort: 6443
nodes:
  - role: control-plane
containerdConfigPatches:
  - |-
    [plugins."io.containerd.grpc.v1.cri".registry.mirrors."gitlab:5050"]
      endpoint = ["http://${HOST_IP}:5050"]
EOF

echo "==> Creating kind cluster '${CLUSTER_NAME}'..."
kind create cluster --config "${KIND_CONFIG}"

echo "==> Creating namespaces..."
for ns in dev stage prod security argocd; do
  kubectl create namespace "${ns}" --dry-run=client -o yaml | kubectl apply -f -
done

echo "==> Done! Cluster status:"
kubectl cluster-info
kubectl get namespaces
