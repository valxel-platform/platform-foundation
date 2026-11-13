#!/usr/bin/env bash
# Generates OpenChoreo's secrets once and stores them in Secrets Manager, where the clusters'
# ExternalSecrets read them. Nothing it makes is written to this repo or printed, except the
# first admin's one-time password.
#
#   scripts/openchoreo-secrets.sh <admin email> <tools profile> <nonprod profile> <prod profile>
#
# In the tools account (valxel/valxel-platform/openchoreo/...):
#   thunder-values   Thunder's bootstrap: OpenChoreo's own (v$OPENCHOREO_VERSION) with this
#                    platform's hostnames, its demo users and sample apps removed, one admin, and
#                    every client secret generated
#   clients          JSON: each OpenChoreo client's secret, by client
#   backstage        JSON: the console's session secret
# In nonprod and prod (valxel/valxel-<env>/openchoreo/clients):
#   observer, alert-webhook   what that environment's observability plane presents
#
# Run again with --rotate to replace every secret (then restart Thunder and the planes).
set -euo pipefail
OPENCHOREO_VERSION=${OPENCHOREO_VERSION:-1.3.3}
TOOLS_DOMAIN=${TOOLS_DOMAIN:-tools.valxel.com}
NONPROD_DOMAIN=${NONPROD_DOMAIN:-nonprod.valxel.com}
PROD_DOMAIN=${PROD_DOMAIN:-valxel.com}
rotate=false
if [ "${1:-}" = --rotate ]; then rotate=true; shift; fi
admin=${1:?usage: openchoreo-secrets.sh [--rotate] <admin email> <tools profile> <nonprod profile> <prod profile>}
tools=${2:?tools AWS profile}; nonprod=${3:?nonprod AWS profile}; prod=${4:?prod AWS profile}

work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
curl -fsSL "https://raw.githubusercontent.com/openchoreo/openchoreo/v$OPENCHOREO_VERSION/install/k3d/common/values-thunder.yaml" \
  -o "$work/upstream.yaml"

put() { # profile name value
  if aws --profile "$1" secretsmanager describe-secret --secret-id "$2" >/dev/null 2>&1; then
    if $rotate; then
      aws --profile "$1" secretsmanager put-secret-value --secret-id "$2" --secret-string "$3" >/dev/null
      echo "rotated $2"
    else
      echo "kept $2 (exists; --rotate replaces it)"
    fi
  else
    aws --profile "$1" secretsmanager create-secret --name "$2" --secret-string "$3" \
      --tags Key=valxel:managed-by,Value=openchoreo-secrets.sh >/dev/null
    echo "created $2"
  fi
}

python3 - "$work" "$admin" "$TOOLS_DOMAIN" "$NONPROD_DOMAIN" "$PROD_DOMAIN" <<'PY'
import json, re, secrets, sys
work, admin, tools, nonprod, prod = sys.argv[1:]
text = open(f"{work}/upstream.yaml").read()

# Hostnames: the k3d ones become this platform's, over HTTPS through the gateway.
for old, new in [
    ("http://thunder.openchoreo.localhost:8080", f"https://thunder.{tools}"),
    ("http://api.openchoreo.localhost:8080", f"https://api.{tools}"),
    ("http://observer.openchoreo.localhost:11080", f"https://observer.{nonprod}"),
    ("http://openchoreo.localhost:8080", f"https://console.{tools}"),
    ("thunder.openchoreo.localhost", f"thunder.{tools}"),
]:
    text = text.replace(old, new)
text = re.sub(r'\n\s+- "http://localhost:7007"', "", text)  # Backstage's local dev server

# Drop the sample apps (a demo customer portal, an e2e test client).
blocks = re.split(r"(?m)^(?=    \d\d-[a-z0-9-]+\.yaml: \|$)", text)
blocks = [b for b in blocks if not re.match(r"    (52-default-apps|61-mcp-e2e-subject-app)\.yaml", b)]
text = "".join(blocks)

# One admin (the given email, a generated one-time password) instead of the demo users.
password = secrets.token_urlsafe(18) + "!9a"
demo = ["01900000-0000-7000-8001-000000000031", "01900000-0000-7000-8001-000000000032",
        "01900000-0000-7000-8001-000000000033"]
docs = text.split("\n      ---\n")
docs = [d for d in docs if not any(f"id: {i}" in d and "resource_type: user" in d for i in demo)]
text = "\n      ---\n".join(docs)
for i in demo:
    text = text.replace(f"\n        - id: {i}", "")
text = re.sub(r"(?m)^(      members:)\n(?!        - )", r"\1 []\n", text)
text = text.replace("admin@openchoreo.dev", admin).replace('password: "Admin@123"', f'password: "{password}"')
if "openchoreo.dev\n" in text or "@123" in text:
    sys.exit("a demo user survived; the upstream bootstrap changed shape - check it before storing")

# A generated secret for every client, recorded by the name the clusters read it under.
names = {
    "openchoreo-backstage-client": "backstage",
    "openchoreo-rca-agent": "rca-agent",
    "openchoreo-system-app": "system",
    "service_mcp_client": "sdlc-tool",           # the SDLC tool's service client
    "openchoreo-workload-publisher-client": "workload-publisher",
    "openchoreo-observer-resource-reader-client": "observer",
    "openchoreo-finops-agent": "finops-agent",
}
clients = {}
def swap(m):
    cid = m.group(1)
    if cid not in names:
        sys.exit(f"unknown client {cid}; add it to openchoreo-secrets.sh")
    clients[names[cid]] = secrets.token_urlsafe(32)
    return f"{m.group(0).split('clientSecret:')[0]}clientSecret: {clients[names[cid]]}"
text = re.sub(r"clientId: (\S+)\n\s+clientSecret: \S+", swap, text)
clients["alert-webhook"] = secrets.token_urlsafe(32)

open(f"{work}/thunder-values.yaml", "w").write(text)
open(f"{work}/clients.json", "w").write(json.dumps(clients))
open(f"{work}/env-clients.json", "w").write(json.dumps({k: clients[k] for k in ("observer", "alert-webhook")}))
open(f"{work}/backstage.json", "w").write(json.dumps({"backend-secret": secrets.token_urlsafe(32), "unused": "not-in-use"}))
open(f"{work}/admin-password", "w").write(password)
PY

put "$tools" valxel/valxel-platform/openchoreo/thunder-values "$(cat "$work/thunder-values.yaml")"
put "$tools" valxel/valxel-platform/openchoreo/clients "$(cat "$work/clients.json")"
put "$tools" valxel/valxel-platform/openchoreo/backstage "$(cat "$work/backstage.json")"
put "$nonprod" valxel/valxel-nonprod/openchoreo/clients "$(cat "$work/env-clients.json")"
put "$prod" valxel/valxel-prod/openchoreo/clients "$(cat "$work/env-clients.json")"

echo
echo "Thunder's first admin: $admin, one-time password: $(cat "$work/admin-password")"
echo "(only valid if thunder-values was created or rotated just now; change it at first sign-in)"
echo "The SDLC tool's OpenChoreo client: VALXEL_OPENCHOREO_CLIENT_ID=service_mcp_client, its secret"
echo "is 'sdlc-tool' in valxel/valxel-platform/openchoreo/clients; copy it into valxel/valxel-platform/sdlc/env."
