# The Google Cloud staging plane (tracker CP-109, CP-110, CP-114; gate 1)

Internal. How the SDLC tool's staging plane on Google Cloud is brought up, and how gate 1 is checked:
**the tool installs on GKE and passes strict mode.** The stack is `tofu/live/gcp-staging`, built
from `tofu/modules/gcp`, with staging's sizes (one zone, two system nodes). The sandbox projects'
side (GitHub's trust, the nightly checks' resources, the sandbox customer's billing export) is
`tofu/live/gcp-sandbox`. Apply both by hand the first time; afterwards the plane comes up for a
release run and goes down after it with `scripts/staging.sh` (docs/staging-runs.md).

## Before you start

- Three projects in the Valxel organization's `valxel-sandbox` folder, on the staging billing
  account with a budget alert: the **staging project** for the plane, and the **sandbox
  non-production** and **sandbox production** projects, standing in for a customer.
- `gcloud`, `tofu` 1.13, `kubectl` and `helm`, and Owner on the three projects for the first apply.
- A GCS bucket for state, versioned, in the staging project.

## 1. Apply the stack

```sh
cd tofu/live/gcp-staging
cp terraform.tfvars.example terraform.tfvars   # fill in the project, domain and admin ranges
tofu init -backend-config="bucket=<state bucket>" -backend-config="prefix=gcp-staging"
tofu plan -out plan && tofu apply plan

cd ../gcp-sandbox
cp terraform.tfvars.example terraform.tfvars   # the three projects; the IDs are filled in
tofu init -backend-config="bucket=<state bucket>" -backend-config="prefix=gcp-sandbox"
tofu plan -out plan && tofu apply plan
```

The first apply takes about 30 minutes, mostly the cluster and Cloud SQL. Delegate the domain to
`plane.name_servers`. Then set the repository variables `gcp-sandbox` prints
(docs/staging-runs.md, setting it up).

## 2. Import the GitHub Apps' keys into Cloud KMS

The two keys are import-only (no process ever holds them). For each App's PEM:

```sh
umask 077; cd "$(mktemp -d)"
openssl pkcs8 -topk8 -nocrypt -inform PEM -in app.pem -outform DER -out key.der
gcloud kms keys versions import --location <region> --keyring valxel-staging \
  --key github-app-delivery --import-job <import_job output> \
  --algorithm rsa-sign-pkcs1-2048-sha256 --target-key-file key.der
# The two hashes must match:
gcloud kms keys versions get-public-key 1 --location <region> --keyring valxel-staging \
  --key github-app-delivery --output-file pub.pem
openssl pkey -pubin -in pub.pem -outform DER | sha256sum
openssl pkey -in app.pem -pubout -outform DER | sha256sum
```

Shred the directory afterwards. The chart's `github.*KmsKeyId` values are in `plane.helm_values`.

## 3. Databases and logins

Make the three logins (`valxel`, `llm_gateway`, `audit_sink`, and the sink's writer) the way
docs/bootstrap.md does for RDS, through Cloud SQL Studio or the Auth Proxy, and put their URLs in
the chart's Secrets. The tool's login must not be `cloudsqlsuperuser`, so row-level security applies.

## 4. Install the tool

Values from `tofu output -json plane`, plus the staging overlay:

- `cloud.*` and `archives.*` from `helm_values`;
- each service account's `iam.gke.io/gcp-service-account` annotation from
  `helm_values.serviceAccountAnnotations`;
- `networkPolicy.flavor: kubernetes` (docs/gcp-egress.md);
- `auth.mode: oidc` with `VALXEL_OIDC_PROFILE=google` and `VALXEL_OIDC_HOSTED_DOMAIN=valxel.com`;
- `artifacts.storageClassName`: a Filestore CSI class on the plane's network.

## 5. Turn on the billing export (once, in the console)

Google has no API for it. A billing account administrator opens Billing, then Billing export, then
BigQuery export, and turns on **Standard usage cost** and **Detailed usage cost** into the dataset in
`gcp-sandbox`'s `agentic_sdlc_variables.GCP_BILLING_DATASET`. Data collects from that day, and the first rows take up to a day. Do this
early: phase 2's cost checks (gate 2, Feb 5) need some history.

## 6. Gate 1: strict mode

```sh
kubectl -n valxel logs deploy/valxel-api | grep -i "strict mode"
kubectl -n valxel exec deploy/valxel-api -- valxel doctor
```

Strict mode refuses to start on any stand-in, so a running API is most of the check. Gate 1 also
needs: a sign-in through Google Workspace; a GitHub App token minted through Cloud KMS (connect a
test org); one regulated-lane run whose checkpoints land, Locked, in the checkpoint bucket; and the
anchor job's first object in the anchors bucket.

## 7. Agent-session egress

```sh
scripts/gke-egress-check.sh valxel valxel valxel-sessions
```

Every line must say PASS (docs/gcp-egress.md says what each means).

## 8. A product data plane's settings

A product environment's resources (platform-resources `gcp/`) read the data plane's `valxel-gcp`
EnvironmentConfig. Its `network` is this stack's `plane.network` output: the VPC already has
private services access, so each `postgres` resource's Cloud SQL instance gets a private IP on it
and no public address. The reserved range is a /20, which Cloud SQL shares across its instances.
