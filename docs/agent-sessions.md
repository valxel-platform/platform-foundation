# Agent sessions in sandboxes

The SDLC tool runs each agent session (a coder writing a change, a reviewer reading it, an architect
reading the code) in a sandbox of its own, not in its own container (agentic-sdlc:
`src/valxel_sdlc/session_runner.py`). The pieces here:

| Piece | Where | What it does |
| --- | --- | --- |
| Agent Sandbox v1.0.8 | `gitops/infrastructure/agent-sandbox` | Sandbox, SandboxTemplate, SandboxWarmPool, SandboxClaim; the controller runs with `--extensions` |
| RuntimeClass `gvisor` | same | Pods that ask for it run under gVisor, on the gvisor nodes only |
| Node pool `gvisor` | `gitops/infrastructure/configs/nodepools.yaml` | Tainted on-demand nodes that install a pinned gVisor release tarball at boot (`gvisor_release`, checked against `gvisor_sha512` or gVisor's published SHA-512) |
| Template and warm pool `agent-session` | `gitops/apps/valxel` (the chart) | The tool's image as `valxel session-runner`: no service account token, read-only root, restricted pod security |
| Network | the chart's sessions network policy | In: only the tool, on 8081. Out: the package registries and GitHub in the chart's `sessions.egress` (kept equal to agentic-sdlc's `config/egress.yaml` by the chart's tests), the LLM gateway, the trace collector, and DNS for those names only; on AWS Cilium also limits DNS and FQDNs to those names (`networkPolicy.flavor: cilium`). Denied whatever any policy allows: other sandboxes, the API server, the nodes, instance metadata |
| RBAC | same, `rbac.yaml` | The tool may create, read and delete sandbox claims there, nothing else |
| Workload identity | same, `mesh.yaml`; `gitops/apps/valxel` (the chart) | The namespace is in the ambient mesh: each sandbox is `agent-session` (spiffe://cluster.local/ns/valxel-sessions/sa/agent-session, no token mounted). Mutual TLS is required; only the tool's identity (`valxel/valxel`) may open the runner's port, so the session's spec (a repository token, a gateway session token) crosses the network encrypted to the sandbox it was meant for. The gateway admits only the tool and `agent-session` |

## Turning it on

The tool keeps running sessions in its own container (`VALXEL_SESSION_EXECUTOR=local` in
`gitops/apps/valxel` (the chart)) until this has been checked on the cluster:

1. `kubectl -n agent-sandbox-system rollout status deploy/agent-sandbox-controller`
2. A gvisor node joins when the warm pool asks for one: `kubectl get nodes -l valxel.io/runtime=gvisor`.
   It installs gVisor release `gvisor_release` (cluster var, default 20261102) from its tarball, which
   holds `runsc`, the containerd shim and the `gvisor-bin/` sidecars `runsc` needs. If the node never
   becomes ready, check the boot log for the download: the release folder is
   `storage.googleapis.com/gvisor/releases/release/<release>/x86_64/`. Then record the tarball's
   SHA-512 as the cluster var `gvisor_sha512`, so later nodes check against the hash recorded here
   rather than the one published beside the tarball; move both vars together.
   On it, a pod reports gVisor's kernel: `kubectl -n valxel-sessions exec <pod> -- dmesg | head -1`
   says "Starting gVisor".
3. `kubectl -n valxel-sessions get sandboxwarmpool agent-session` shows ready sandboxes.
4. From a ready sandbox: `github.com` answers; `example.com`, `kubernetes.default`,
   `169.254.169.254` and another sandbox's pod IP don't; and `/var/run/secrets/kubernetes.io/serviceaccount`
   doesn't exist.
4a. The mesh holds a gVisor sandbox too (its redirection is set up in the pod's network namespace,
   which gVisor's traffic still crosses; confirm it here before relying on it):
   `istioctl ztunnel-config workloads | grep valxel-sessions` lists the sandbox with protocol HBONE;
   from the tool's pod the runner answers (`curl -s http://<pod-ip>:8081/healthz`), and from any
   other pod in the mesh it's refused (RBAC: access denied in ztunnel's log). If a sandbox shows
   protocol TCP, or the tool can't reach it, take the `istio.io/dataplane-mode` label off the
   namespace (sessions then work as before, on Cilium's rules alone) and record why.
5. Set `VALXEL_SESSION_EXECUTOR=kubernetes` in `gitops/apps/valxel` (the chart), run a feature
   through build, and watch one session's claim come and go:
   `kubectl -n valxel-sessions get sandboxclaims -w`.

Strict mode (`VALXEL_STRICT=1`) refuses to start the tool in live mode until step 5 is done.

## Codex and product clusters

- Codex sessions run in sandboxes too, with a gateway session token as their only key, so they need
  the LLM gateway on (docs/llm-gateway.md); without it the tool skips its Codex roles.
- Product clusters (nonprod, prod) install Agent Sandbox too, for code-sandbox components'
  sandboxes (platform-resources: code-runner). Set `code_runner_image` in their cluster vars to a
  digest of `ghcr.io/valxel-platform/code-runner` (template-code-sandbox's runner-image workflow).
