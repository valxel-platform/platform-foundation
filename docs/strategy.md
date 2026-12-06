# Strategy

## Four layers, three ways of changing them

1. **Foundation (OpenTofu).** Things that are slow to make, expensive to get wrong and outside
   any cluster: accounts, guardrails, networks, EKS, the platform's own databases, KMS keys, DNS
   zones, budgets. One state per stack (`tofu/live/*`), planned on every PR, applied on merge
   behind a reviewer. OpenTofu rather than Terraform for the open license and native state
   encryption; the modules are the community `terraform-aws-modules`, pinned by tag.
2. **Cluster platform (Flux).** Controllers every cluster needs, as HelmReleases pinned by
   version. OpenChoreo already uses Flux for GitOps, so the platform and the products share one
   reconciler and one way to see what is deployed. OpenTofu installs Flux and writes one
   ConfigMap (`cluster-vars`); that ConfigMap is the only place account-specific values cross
   into the cluster.
3. **Shared services (managed first).** Where AWS runs it well and the price is fair, AWS runs
   it: RDS for the platform's Postgres, CloudWatch and X-Ray for observability, MSK for
   production Kafka. Where it does not (identity with token exchange and organizations; a cheap
   Kafka for non-production) it runs on the cluster under an operator: Keycloak, Strimzi.
4. **Per-product resources (the catalog).** Not here. A product's design asks for an SQS queue
   or a Postgres database; OpenChoreo renders it from the catalog; Crossplane builds it in that
   environment's account with the guardrails the catalog bakes in (encryption, private access,
   least-privilege roles under a permissions boundary).

## Decisions

| Decision | Why | Revisit when |
| --- | --- | --- |
| One account for non-production (dev and staging share a cluster) | Half the fixed cost; the data is synthetic; OpenChoreo isolates environments by namespace and network policy | a customer requires a staging that mirrors production's isolation |
| Separate accounts for PHI and payments production | HIPAA and PCI scope stays small: an auditor looks at one account | before EMR or APX take real data |
| The SDLC tool on its own EKS cluster in the tools account | It repairs the product clusters, so it cannot depend on them | never |
| OpenChoreo's control plane with the tool, planes in the environment accounts | One console and API; planes dial out, nothing dials in | - |
| Cilium chained on the VPC CNI | Pods keep VPC addresses (security groups, no overlay); Cilium adds OpenChoreo's network policies and Hubble; nodes come up without bootstrapping Cilium first | the cluster runs out of addresses (then prefix delegation, already on) |
| Istio ambient | mTLS and who-may-call-whom without sidecars (`valxel-platform/platform-security`) | - |
| CloudWatch and X-Ray for logs, metrics and traces | OpenChoreo's AWS modules; no OpenSearch or Prometheus to run, size and back up | query cost passes a self-run stack's |
| Self-hosted Langfuse for the tool's agent traces, beside X-Ray; one instance with a project for real work (`valxel`) and one for trials (`valxel-test`) | X-Ray holds structure for every lane; Langfuse adds what evals need (session views, labels, datasets, experiments) in our account, so regulated data never reaches a vendor. The tool runs once, so it has no non-production to mirror: trials get a project, not an instance (agentic-sdlc ADR 0011). ClickHouse is the one new thing to operate | A product ships its own agent (then a Langfuse beside each environment's observability plane), or ClickHouse needs more than one node |
| Strimzi in non-production, MSK in production | A three-node Strimzi cluster costs little and is reset freely; production gets AWS's patching, multi-AZ and support | - |
| Keycloak per environment account | A non-production realm change cannot reach production users | - |
| Karpenter, spot first outside production | Nodes sized to what is pending; spot cuts non-production compute by about two thirds | - |
| AWS only, with portable seams | Every product-facing resource is a catalog API, not an AWS call; a GCP or Azure Composition can sit behind the same API later | a customer or region requires another cloud |

## What it costs (order of magnitude, us-east-1)

| | tools | nonprod | prod |
| --- | --- | --- | --- |
| EKS control plane | $73 | $73 | $73 |
| System nodes (2 x t3.large) | $120 | $120 | $120 |
| Karpenter nodes | small | spot, by load | on-demand, by load |
| NAT | 1 gateway | 1 gateway | 1 per AZ, plus interface endpoints |
| RDS | sdlc, langfuse (t4g.small) | keycloak (t4g.micro) | keycloak (t4g.medium, Multi-AZ) |
| Budget alarm (`monthly_budget_usd`) | 400 | 800 | 1500 |

The budgets tell the SDLC tool at 80% actual and 100% forecast; it raises the cost review it
already runs for products.

## Build order

1. Organization and the security account (`live/aws-org`, `live/aws-security`, then `live/aws-org` again for
   the organization trail).
2. aws-tools: the control plane and the SDLC tool.
3. Valxel's workspace, as a customer (design D16): its own two accounts, made the way the tool's
   onboarding guide tells any customer and connected to the tool; the tool builds the workspace's
   planes at the first product gate; first product to development, then a first promotion.
4. PHI and payments products: the workspace's plane meets the strictest data class present (D11),
   before EMR and APX take real data. MSK for production Kafka when the first production product needs it.

## Not yet

- **AWS Load Balancer Controller.** The gateways use the in-tree NLB (`aws-load-balancer-type: nlb`).
  Install the controller (Pod Identity role in `tofu/modules/cluster`) when you need target type
  `ip`, Elastic IPs or WAF.
- **OpenChoreo builds to ECR.** The workflow plane is installed; its `publish-image`
  ClusterWorkflowTemplate still has to point at the nonprod account's ECR (with a Pod Identity
  role allowed to push), replacing the k3d registry in OpenChoreo's samples.
- **Alarms for catalog Postgres and Valkey.** The SQS, DynamoDB, Kinesis and SNS Compositions
  route alarms; provisioner-crossplane's Postgres and Valkey do not yet.
- **Thunder on Postgres.** Thunder keeps SQLite on a volume with one replica; move it to the
  tools RDS before running two.
