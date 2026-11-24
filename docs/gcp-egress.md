# Agent-session egress on GKE (tracker CP-110)

What changes for the agent plane's egress control when the tool runs on Google Cloud, and what
the staging plane checks. Desk research done 2026-11-23; the check on a real cluster is
`scripts/gke-egress-check.sh`, run once the staging plane is up (docs/gcp-staging.md, step 7).

## Findings

- **GKE Dataplane V2 is Cilium, but managed: it does not serve the `CiliumNetworkPolicy` API.**
  Our EKS clusters run Cilium ourselves and the chart's `networkPolicy.flavor: cilium` writes
  `CiliumNetworkPolicy` with `toFQDNs` for the egress proxy. On GKE that resource isn't there.
- **Kubernetes `NetworkPolicy` is always enforced on Dataplane V2.** That is what the chart's
  `networkPolicy.flavor: kubernetes` writes.
- **GKE has its own FQDN policy,** `FQDNNetworkPolicy` (`networking.gke.io/v1alpha1`), turned on per
  cluster (`--enable-fqdn-network-policy`; module input `fqdn_network_policy`). It needs Dataplane V2
  and kube-dns or Cloud DNS, isn't supported with Cloud Service Mesh, and is a priced GKE feature.
  Whether it works beside Istio ambient (open-source, as the chart uses) is to be checked on staging.

## Decision for the GCP plane

The agent sessions don't need FQDN policy any more: since the git broker and the egress proxy
(agentic-sdlc #240), sessions reach only two things, the egress proxy and the LLM gateway, and plain
NetworkPolicy says that. The FQDN allowlist is enforced by the proxy itself (CONNECT allowlist), and
GitHub is reached only through the broker.

So on GKE the chart runs with `networkPolicy.flavor: kubernetes`:

| Hop | Control on EKS (Cilium) | Control on GKE |
|---|---|---|
| session → anything but the proxy and the gateway | CiliumNetworkPolicy | NetworkPolicy (Dataplane V2) |
| proxy → the internet | proxy allowlist + `toFQDNs` | proxy allowlist; optionally FQDNNetworkPolicy |
| session → GitHub | git broker only | git broker only |

What is lost without FQDN policy: if the egress proxy were compromised, it could reach any address on
443. That is the proxy's own process, not an agent's, so it's defence in depth, not the boundary.
`fqdn_network_policy = true` and a chart flavor that writes `FQDNNetworkPolicy` for the proxy add it
back; the chart change is a follow-up once staging shows it works beside Istio ambient.

## What scripts/gke-egress-check.sh checks

From a throwaway pod labelled as an agent session, in the sessions namespace:

1. the egress proxy and the gateway answer;
2. a direct connection to an allowed host (registry.npmjs.org:443) and to github.com:443 fails;
3. through the proxy, the allowed host answers and an unlisted one (example.com) is refused;
4. the metadata server, if reachable at all, doesn't answer as the nodes' service account (GKE_METADATA
   serves the pod's own Workload Identity, which has no grants).
