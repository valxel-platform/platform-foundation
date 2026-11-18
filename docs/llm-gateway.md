# The SDLC tool's LLM gateway

Every model call the SDLC tool makes, and every call its agent sessions make, goes through one
ss-llm-gateway in the tools cluster (`gitops/apps/llm-gateway`), not straight to the provider:

| Who | With what | What the gateway does |
| --- | --- | --- |
| The tool's own calls (spec, design, plan, critic, ...) | The tool's gateway key | Applies the rule of the data class each call declares, audits it, meters it |
| A Claude Code session (coder, reviewer, architect) | A token the tool mints for that session and revokes when it ends | The same, held to the session's budget, models, labels and data class |

The model provider's key is only in the gateway. The tool keeps its roles, fallbacks, budgets and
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
- `llm_gateway_version` (default `main`): the gateway image's tag.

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

## Limits

- One replica: tokens and the spend ledger are in memory. A restart ends open sessions; their next
  call fails and the tool's fallbacks apply.
- Audit records go to the gateway's log: the tools cluster has no audit sink yet.
- A changed key or policy takes effect at the next restart.
