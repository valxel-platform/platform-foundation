# Products' data planes on Google Cloud and Azure

Internal. How a product gets its own clusters when the installation runs on Google Cloud or Azure
(agentic-sdlc ADR 0010: one cloud per installation, so every product is on the tool's cloud). On AWS
the product gate still proposes `ProductCluster` files to the infrastructure repo; this is the
Google Cloud and Azure path.

## Who does what

| Step | Who | With what |
| --- | --- | --- |
| Make one project or subscription per environment (dev, staging, production) | the customer, guided at inception | their cloud's console (agentic-sdlc `cloud/onboarding.py` has the links) |
| Connect each one, full mode | the customer, once per project or subscription | agentic-sdlc `deploy/gcp-connect` or `deploy/azure-connect` (Cloud Shell) |
| Build the plane | the SDLC tool, at the product gate | this repo's `tofu/stacks/product-plane-<cloud>`, in the `plane-builder` image, as the connection's deploy identity |
| Everything on the cluster | Flux, from `gitops/clusters/product-plane` | cluster-vars written by the stack |
| Register the plane with OpenChoreo | the SDLC tool | the plane's agent CA, as `scripts/register-plane.sh` does by hand |

The connect template makes the platform's identities **with their roles** (Crossplane, db-logins,
cert-manager, External Secrets, the GKE nodes or the AKS cluster) and a state bucket or account. The
deploy identity that applies the stack can bind those identities to the new cluster, but can't give
any identity a broader role: on Google Cloud it holds no project IAM, and on Azure it may grant only
the catalog's data roles. That keeps constitution VX-20: the tool reaches the customer's cloud only
through roles the customer granted, holds no long-lived secret, and the state stays in the customer's
account.

## The stacks

- `tofu/modules/gcp-data-plane`: VPC with pod and service ranges, Cloud NAT, private service access
  for Cloud SQL; GKE Standard, zonal for non-production (GKE's free tier covers one zonal cluster's fee
  per billing account) and regional for production (Dataplane V2, Workload Identity, private nodes, Secrets
  encrypted with Cloud KMS), a system pool and a workload pool (spot off production); the product's
  CMEK key, usable only by the Cloud SQL, Pub/Sub, Firestore and Storage service agents; a public
  Cloud DNS zone; Flux.
- `tofu/modules/azure-data-plane`: resource group, VNet (nodes, private endpoints, delegated
  PostgreSQL subnet), NAT gateway, the private DNS zones the catalog names; AKS, on the Free tier for
  non-production (no SLA, no fee) and Standard for production (Azure CNI overlay
  with Cilium, OIDC issuer, Workload Identity, Entra ID RBAC only, etcd encrypted with a Key Vault
  key); Key Vault with the product's key and the identity services use to reach it; a public DNS
  zone; Flux.
- `tofu/stacks/product-plane-<cloud>`: the root the tool applies, with the backend in the
  customer's account. `terraform.tfvars.example` is what the tool writes.

`images/plane-builder` holds OpenTofu, kubelogin, the stacks and a mirror of their providers, so a
run reaches only the cloud and the cluster. `plane-build <cloud> apply` makes the cluster first,
then everything else, and prints the `plane` output.

## On the cluster

`gitops/clusters/product-plane/platform.yaml` applies, in order, from
`gitops/product-plane/<cloud>`: chart and catalog sources; cert-manager, External Secrets,
Crossplane, Istio ambient, kgateway (each bound to its identity); certificate issuers (DNS-01 in the
plane's zone) and the secret store `default` (Secret Manager or the plane's Key Vault); the catalog's
providers, their `ClusterProviderConfig` (Workload Identity) and the real `EnvironmentConfig`; the
XRDs and the cloud's Compositions; the db-logins controller; OpenChoreo's data plane.

## By hand

To build a plane without the tool (a sandbox, or debugging):

```sh
cd tofu/stacks/product-plane-gcp
cp terraform.tfvars.example terraform.tfvars   # the platform accounts are found by name
export GOOGLE_IMPERSONATE_SERVICE_ACCOUNT=valxel-deploy@<project>.iam.gserviceaccount.com
tofu init -backend-config="bucket=<state bucket>" -backend-config="prefix=<plane>"
tofu apply -target=module.plane.google_container_node_pool.system && tofu apply
```

Then delegate the domain to `plane.name_servers` and register the plane
(`scripts/register-plane.sh`).

## Not yet

- Applied to a real project or subscription: needs the GCP and Azure sandboxes (GATE 1, GATE 4).
- AWS products' planes still go through `ProductCluster` files.
- The gitops repo is read anonymously, as on AWS; a private fork needs Flux's deploy key in the
  customer's cluster.
