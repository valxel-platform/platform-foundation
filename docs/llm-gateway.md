# The SDLC tool's LLM gateway

Every model call the SDLC tool makes, and every call its agent sessions make, goes through one
ss-llm-gateway in the tools cluster (`gitops/apps/llm-gateway`), not straight to the provider:

| Who | With what | What the gateway does |
| --- | --- | --- |
| The tool's own calls (spec, design, plan, critic, ...) | The tool's gateway key | Applies the rule of the data class each call declares, audits it, meters it |
| A Claude Code session (coder, reviewer, architect) | A token the tool mints for that session and revokes when it ends | The same, held to the session's budget, models, labels and data class |

The model provider's key is only in the gateway. Only two workload identities may connect to it,
over mutual TLS (`gitops/apps/llm-gateway/mesh.yaml`): the tool (`valxel-sdlc`) and its sessions
(`agent-session`); the key or session token then decides what the call may do. The tool keeps its roles, fallbacks, budgets and
ledger (agentic-sdlc: `gateway_sessions.py`). Codex can't go through the gateway yet, so with it on,
the tool skips Codex roles.

## Secrets

`valxel/<cluster>/llm-gateway/env` in Secrets Manager, JSON:

- `ANTHROPIC_API_KEY`: the provider key. Move it here from `valxel/<cluster>/sdlc/env`.
- `SDLC_TOOL_KEY`: the tool's gateway key, any long random string:
  `python -c "import secrets;print(secrets.token_urlsafe(32))"`. The gateway's policy holds only its SHA-256.

## Cluster variables

- `anthropic_baa` (default `false`): whether a BAA covers the Anthropic account. Until it's `true`,
  the gateway refuses work on PHI products.
- `sdlc_llm_budget_usd` (default 500): the tool's daily spend limit at the gateway, sessions included.

The gateway's image is pinned by digest in `gitops/clusters/tools/releases.yaml` (`llm_gateway_image`);
see [upgrades](runbooks/upgrades.md#the-tool-and-the-shared-services).

## Turning it on

1. Create the secret above. Check the gateway is ready:
   `kubectl -n valxel-llm-gateway rollout status deploy/llm-gateway`.
2. From the tool's pod, check the key works:
   `curl -s -X POST $URL/v1/messages -H "x-api-key: $VALXEL_LLM_GATEWAY_API_KEY" -H 'content-type: application/json' -d '{"model":"claude-haiku-5-5","max_tokens":10,"messages":[{"role":"user","content":"hi"}]}'`.
3. Set `VALXEL_LLM_GATEWAY_URL` in `gitops/apps/sdlc-tool/deployment.yaml` to
   `http://llm-gateway.valxel-llm-gateway.svc.cluster.local:8080`, and take `ANTHROPIC_API_KEY` out of
   `valxel/<cluster>/sdlc/env` (strict mode flags it once the gateway is on).
4. Run a feature through build. The gateway's log has an `llm.session.minted` and an
   `llm.session.revoked` for each session, and `llm.request` records labelled with the feature.

Sessions in sandboxes (`docs/agent-sessions.md`) can reach only the gateway, not the provider, so
turn the gateway on before `VALXEL_SESSION_EXECUTOR=kubernetes`.

## Codex

Codex sessions go through the gateway too: each gets a session token capped at its role's budget,
and calls the gateway's Responses API (ss-llm-gateway `POST /v1/responses`). The gateway refuses a
session's next call once its budget is spent: Codex's only live dollar cap. To turn it on:

1. Add `OPENAI_API_KEY` to `valxel/<cluster>/llm-gateway/env`. The gateway's policy then has an
   OpenAI provider for `gpt-*`, Responses API only, never PHI (no BAA).
2. Add each Codex model's price under `pricing` in `gitops/apps/llm-gateway/secrets.yaml`, from
   OpenAI's price list (`"gpt-5.4": { input: ..., output: ..., cache_read: ... }`, dollars per
   million tokens), and the same price under `prices` in the tool's models.yaml. The gateway refuses
   sessions on a model with no price, since a budget couldn't hold it.
3. Set `VALXEL_LLM_GATEWAY_CODEX: "on"` in `gitops/apps/sdlc-tool/settings.yaml`: the tool then
   counts its Codex roles (the coder's fallback, the reviewer's second opinion) as available.

## Limits

- Two replicas share one budget through the gateway's database (the `llm-gateway` entry in the
  tools stack's `databases`): each call reserves its worst-case cost before it's sent, so calls in
  flight can't together pass a budget, and a restart loses neither spend nor open sessions.
- Audit records go to the tools cluster's audit Kafka and ss-audit-sink ([audit.md](audit.md)).
- A changed key or policy takes effect at the next restart.
