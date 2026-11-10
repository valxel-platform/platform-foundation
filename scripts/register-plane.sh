#!/usr/bin/env bash
# Registers one environment cluster's OpenChoreo planes with the control plane in the tools
# cluster. Run after both clusters exist and Flux has installed the planes:
#
#   scripts/register-plane.sh <nonprod|prod> <tools kube context> <env kube context>
#
# It writes two things into this repo, which you commit and merge (Flux does the rest):
#   gitops/openchoreo/shared/cluster-gateway-ca/ca.crt   the control plane's CA, which every
#                                                        plane's agent trusts when it dials in
#   gitops/clusters/tools/planes/<env>.yaml              ClusterDataPlane, ClusterObservabilityPlane
#                                                        (and ClusterWorkflowPlane for nonprod), each
#                                                        with that plane agent's CA
# Both are public certificates. Run it again after either side's CA is rotated.
set -euo pipefail
env=${1:?usage: register-plane.sh <nonprod|prod> <tools context> <env context>}
tools=${2:?tools cluster kube context}
ctx=${3:?environment cluster kube context}
root=$(cd "$(dirname "$0")/.." && pwd)
domain=$(kubectl --context "$ctx" -n flux-system get configmap cluster-vars -o jsonpath='{.data.domain}')

kubectl --context "$tools" -n openchoreo-control-plane get secret cluster-gateway-ca \
  -o jsonpath='{.data.ca\.crt}' | base64 -d > "$root/gitops/openchoreo/shared/cluster-gateway-ca/ca.crt"

agent_ca() {
  kubectl --context "$ctx" -n "$1" get secret cluster-agent-tls -o jsonpath='{.data.ca\.crt}' \
    | base64 -d | sed 's/^/        /'
}

out="$root/gitops/clusters/tools/planes/$env.yaml"
{
  echo "# Written by scripts/register-plane.sh $env: the $env cluster's planes and their agents' CAs."
  cat <<YAML
apiVersion: openchoreo.dev/v1alpha1
kind: ClusterObservabilityPlane
metadata:
  name: $env
spec:
  planeID: $env
  observerURL: https://observer.$domain
  clusterAgent:
    clientCA:
      value: |
$(agent_ca openchoreo-observability-plane)
---
apiVersion: openchoreo.dev/v1alpha1
kind: ClusterDataPlane
metadata:
  name: $env
spec:
  planeID: $env
  clusterAgent:
    clientCA:
      value: |
$(agent_ca openchoreo-data-plane)
  secretStoreRef:
    name: default
  observabilityPlaneRef:
    kind: ClusterObservabilityPlane
    name: $env
  gateway:
    ingress:
      external:
        name: gateway-default
        namespace: openchoreo-data-plane
        https:
          host: apps.$domain
          listenerName: https
          port: 443
YAML
  if kubectl --context "$ctx" get namespace openchoreo-workflow-plane >/dev/null 2>&1; then
    cat <<YAML
---
apiVersion: openchoreo.dev/v1alpha1
kind: ClusterWorkflowPlane
metadata:
  name: $env
spec:
  planeID: $env
  clusterAgent:
    clientCA:
      value: |
$(agent_ca openchoreo-workflow-plane)
  secretStoreRef:
    name: default
YAML
  fi
} > "$out"

kust="$root/gitops/clusters/tools/planes/kustomization.yaml"
python3 - "$kust" "$env.yaml" <<'PY'
import sys
path, name = sys.argv[1], sys.argv[2]
lines = open(path).read().splitlines()
entries = sorted({l.strip()[2:] for l in lines if l.strip().startswith("- ")} | {name})
head = [l for l in lines if not l.startswith("resources") and not l.strip().startswith("- ")]
open(path, "w").write("\n".join(head + ["resources:"] + [f"  - {e}" for e in entries]) + "\n")
PY
echo "wrote $out and the control plane's CA; commit both and merge"
