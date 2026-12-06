# Workspaces' data planes

Internal. How a workspace gets its clusters, on any cloud (agentic-sdlc ADR 0010: one cloud per
installation, so every product is on the tool's cloud). One non-production and one production
cluster per workspace (D11), shared by its products, each in the account the workspace connected:
`tofu/stacks/product-plane-<cloud>`, with `tofu/modules/<cloud>-data-plane`.

On AWS the deploy role creates no IAM: the cluster's, nodes' and platform's roles, the flow logs'
role and the workload permissions boundary come from the connect stack (agentic-sdlc
`deploy/customer-stack.yaml`, full mode), passed in by ARN as on the other clouds. Nodes come from a
managed node group (no Karpenter, whose controller would need IAM to launch instances).

## Who does what

| Step | Who | With what |
| --- | --- | --- |
| Make one project or subscription per environment (dev, staging, production) | the customer, guided at inception | their cloud's console (agentic-sdlc `cloud/onboarding.py` has the links) |
| Connect each one, full mode | the customer, once per project or subscription | agentic-sdlc `deploy/gcp-connect` or `deploy/azure-connect` (Cloud Shell) |
| Build the plane | the SDLC tool, at the product gate | this repo's `tofu/stacks/product-plane-<cloud>`, in the `plane-builder` image, as the connection's deploy identity |
| Everything on the cluster | Flux, from `gitops/clusters/product-plane` | cluster-vars written by the stack |
| Register the plane with OpenChoreo | the SDLC tool | the agent CAs of the plane's data and observability planes, as `scripts/register-plane.sh` does by hand |

The connect template makes the platform's identities **with their roles** (Crossplane, db-logins,
cert-manager, External Secrets, observability, telemetry, the GKE nodes or the AKS cluster) and a
state bucket or account. A project or subscription connected before the observability and telemetry
identities existed needs its connect step run again before its plane is built or rebuilt. The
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
XRDs and the cloud's Compositions; the db-logins controller; external-dns, writing the gateway's records
(each route's host, `observer.<domain>`) into the plane's zone as the cert-manager identity, which
already holds the zone for the domain proofs; OpenChoreo's data plane; OpenChoreo's
observability plane; the products' collectors (`gitops/apps/product-telemetry/<cloud>`).

## Observability

Each plane has its own OpenChoreo observability plane, so the console's views and the tool's incident
triage read the plane's logs, traces and metrics through its observer (`observer.<plane domain>`), the
same calls as on AWS. The observer and its adapters are OpenChoreo's community modules, reading the
cloud's own stores, in the customer's project or subscription:

| | Google Cloud | Azure |
| --- | --- | --- |
| Logs | Cloud Logging (GKE sends container logs) | the plane's Log Analytics workspace (AKS's monitoring agent) |
| Traces | Cloud Trace, through the module's collector | Application Insights on that workspace, through the module's collector |
| Metrics | Cloud Monitoring | an Azure Monitor workspace (managed Prometheus) |
| Adapters read as | `valxel-observability` | `valxel-observability` |
| Collectors write as | `valxel-telemetry` (traces and metrics) | the connection string (traces), `valxel-telemetry` (metrics) |

The observer has no gateway of its own: `observer.<plane domain>` is a route on the data plane's
`gateway-default` in the same cluster (`gitops/openchoreo/observability-plane/route.yaml`), under its
wildcard certificate, so a plane runs one load balancer, not two. The route carries the REST API and
MCP (`/mcp`, streamable HTTP), with the chart's streaming timeouts (no request timeout, 24 hours idle).

The products' sampler exports to the module's trace collector, whose own tail sampling is off: traces
arrive already sampled a whole trace at a time. The stack keeps what the observability plane presents
in the plane's own secret store (`valxel__<cluster>__openchoreo__clients` in Secret Manager, the
`valxel--<cluster>--openchoreo--clients` secret in the plane's Key Vault): the alert webhook's token,
which the stack makes, and the observer's client secret, passed in as `TF_VAR_observer_client_secret`
from a Secret in the tool's namespace (the tool's `planes.observerSecret`: Thunder's
`openchoreo-observer-resource-reader-client`, the same client the platform's own observers use).
On Google Cloud the deploy identity may write only secrets named `valxel__…`.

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
