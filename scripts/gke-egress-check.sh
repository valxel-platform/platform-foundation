#!/usr/bin/env bash
# Checks agent-session egress on a GKE cluster running the Valxel chart (docs/gcp-egress.md).
# Usage: scripts/gke-egress-check.sh [release] [namespace] [sessions-namespace]
set -euo pipefail

release="${1:-valxel}"
ns="${2:-valxel}"
sessions="${3:-valxel-sessions}"
proxy="http://${release}-egress-proxy.${ns}.svc.cluster.local:3128"
gateway="http://${release}-llm-gateway.${ns}.svc.cluster.local:8080/health"
pod="egress-check-$RANDOM"
failed=0

kubectl -n "$sessions" run "$pod" --restart=Never --image=curlimages/curl:8.11.1 \
  --labels="app=agent-session" --overrides='{"spec":{"runtimeClassName":"gvisor","tolerations":[{"key":"sandbox.gke.io/runtime","operator":"Equal","value":"gvisor","effect":"NoSchedule"}]}}' \
  --command -- sleep 600 >/dev/null
trap 'kubectl -n "$sessions" delete pod "$pod" --wait=false >/dev/null' EXIT
kubectl -n "$sessions" wait --for=condition=Ready "pod/$pod" --timeout=180s >/dev/null

run() { kubectl -n "$sessions" exec "$pod" -- sh -c "$1" >/dev/null 2>&1; }
expect() {  # expect <ok|fail> <what> <command>
  if run "$3"; then got=ok; else got=fail; fi
  if [ "$got" = "$1" ]; then echo "PASS  $2"; else echo "FAIL  $2 (got $got)"; failed=1; fi
}

expect ok   "the gateway answers"                         "curl -sf -m 10 $gateway"
expect fail "no direct connection to an allowed host"      "curl -s -m 10 -o /dev/null https://registry.npmjs.org"
expect fail "no direct connection to github.com"           "curl -s -m 10 -o /dev/null https://github.com"
expect ok   "an allowed host through the proxy"            "curl -sf -m 15 -o /dev/null -x $proxy https://registry.npmjs.org"
expect fail "an unlisted host through the proxy"           "curl -sf -m 15 -o /dev/null -x $proxy https://example.com"
expect fail "github.com through the proxy (broker only)"   "curl -sf -m 15 -o /dev/null -x $proxy https://github.com"
expect ok   "the metadata server gives no node identity" \
  "e=\$(curl -s -m 5 -H 'Metadata-Flavor: Google' http://169.254.169.254/computeMetadata/v1/instance/service-accounts/default/email || true); case \"\$e\" in *-nodes@*) exit 1;; esac"

exit "$failed"
