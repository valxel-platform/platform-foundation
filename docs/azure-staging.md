# The Azure staging plane (tracker CP-408; gate 4)

Internal. How the SDLC tool's staging plane on Azure is brought up, and how gate 4 is checked:
**the tool installs on AKS and passes strict mode.** The stack is `tofu/live/azure-staging`, built
from `tofu/modules/azure` with staging's sizes (the Free tier, a 100 GiB share). GitHub's trust and
the nightly checks' resources are `tofu/live/azure-sandbox`. Apply both by hand the first time;
afterwards the plane comes up for a release run and goes down after it with `scripts/staging.sh`
(docs/staging-runs.md).

## Before you start

- Three subscriptions in the Valxel tenant's `valxel-sandbox` management group, with a budget
  alert: staging, sandbox non-production and sandbox production.
- An Entra ID group for the plane's admins (`admin_group_object_id`): it administers the cluster
  (Azure RBAC, no local accounts), the database (Entra admin) and the Key Vaults.
- `az`, `tofu` 1.13, `kubectl`, `kubelogin` and `helm`, and Owner on the subscription for the first
  apply (it creates role assignments and a custom role).
- A storage account for state, versioned, with a blob container; Entra auth only.
- Pod Sandboxing needs a Generation 2 VM size with nested virtualization (`sandbox_vm_size`; the
  D*ds_v5 sizes qualify) and quota for it in the region.

## 1. Apply the stack

```sh
cd tofu/live/azure-staging
cp terraform.tfvars.example terraform.tfvars   # subscription, domain, admin ranges and group
tofu init -backend-config="storage_account_name=<state account>" \
  -backend-config="container_name=tfstate" -backend-config="key=azure-staging.tfstate" \
  -backend-config="use_azuread_auth=true"
tofu plan -out plan && tofu apply plan
```

The first apply takes about 30 minutes, mostly the cluster and PostgreSQL. Delegate the domain to
`name_servers`.

## 2. Import the GitHub Apps' keys into Key Vault

Each App's key goes into its own vault (`github_app_keys` says which), as an HSM key, so only that
App's signer can use it and no process ever holds it again:

```sh
umask 077; cd "$(mktemp -d)"
az keyvault key import --vault-name <vault> --name github-app-delivery --pem-file app.pem \
  --protection hsm --ops sign verify
# The two hashes must match:
az keyvault key download --vault-name <vault> --name github-app-delivery --file pub.pem
openssl pkey -pubin -in pub.pem -outform DER | sha256sum
openssl pkey -in app.pem -pubout -outform DER | sha256sum
```

Shred the directory afterwards. Do the same for `github-app-provisioner` in its vault.

## 3. Second apply: the key versions

Put each imported key's version (the last part of its `kid`, 32 hex characters) in
`github_app_key_versions` and apply again; `helm_values.github.*KmsKeyId` are then filled in.

## 4. Databases and logins

The server has the three databases (`valxel`, `llm_gateway`, `audit`). As a member of the admin
group (`az login`, then `psql` with an Entra token from inside the VNet), make the logins as
docs/bootstrap.md does for RDS and put their URLs in the tool's Key Vault and the chart's Secrets.
The tool's login must not be `azure_pg_admin`, so row-level security applies.

## 5. Install the tool

Values from `tofu output -json helm_values`, plus the staging overlay:

- `cloud.*` and `archives.*` as given (`cloud.provider: azure`);
- each service account's `azure.workload.identity/client-id` annotation from
  `serviceAccountAnnotations`;
- `networkPolicy.flavor: kubernetes` (sessions reach only the egress proxy and the gateway);
- `sessions.runtimeClassName: kata-vm-isolation`, `sessions.nodeSelector: {valxel.dev/pool: sessions}`
  and a toleration for `valxel.dev/sessions=true:NoSchedule`;
- `auth.mode: oidc` with `VALXEL_OIDC_PROFILE=entra` and `VALXEL_OIDC_TENANT=<tenant id>`;
- `artifacts`: a static PersistentVolume on the Azure Files CSI driver, protocol `nfs`, at
  `files.path`, and a claim for it;
- the gateway's `foundry` provider, once `foundry_resource_id` is set and applied.

## 6. Gate 4: strict mode

```sh
kubectl -n valxel logs deploy/valxel-api | grep -i "strict mode"
kubectl -n valxel exec deploy/valxel-api -- valxel doctor
```

Strict mode refuses to start on any stand-in, so a running API is most of the check. Gate 4 also
needs: a sign-in through Entra ID; a GitHub App token signed through Key Vault (connect a test org);
one regulated-lane run whose checkpoints land, locked, in the checkpoints container; the anchor
job's first blob in the anchors container; and an Azure connection to a sandbox subscription through
the Bicep connect template.

## 7. A product data plane

`tofu output -json data_plane` gives the `valxel-azure` EnvironmentConfig's fields this plane decides
(platform-resources `azure/environment-config.yaml`); add the data plane's own `resourceGroup`,
`environment` and, if alerts route anywhere, `alarmActionGroup` (a plane the tool builds gets its
action group from its own OpenTofu, `tofu/modules/azure-data-plane/alarms.tf`).
