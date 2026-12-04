# What Valxel's Azure sandbox keeps between release runs, outside the staging plane
# (docs/staging-runs.md): GitHub's keyless sign-in and the nightly checks' test resources. Applied
# once by hand, by someone with Owner on the three subscriptions; nothing here runs.
#
#   nightly   agentic-sdlc's cloud-conformance job, from main: the test resources in the sandbox
#             non-production subscription, Reader and Cost Management Reader there
#   release   platform-foundation's staging-run and staging-sweep jobs, in the protected `staging`
#             environment: Owner on the staging subscription (it applies tofu/live/azure-staging and
#             assigns roles there), Contributor on the sandbox subscriptions (it removes what a
#             failed run left there)

terraform {
  required_version = ">= 1.11"
  backend "azurerm" {}
  required_providers {
    azurerm = { source = "hashicorp/azurerm", version = "~> 4.40" }
  }
}

provider "azurerm" {
  subscription_id     = var.staging_subscription
  storage_use_azuread = true
  features {}
}

provider "azurerm" {
  alias               = "nonprod"
  subscription_id     = var.sandbox_subscriptions.nonprod
  storage_use_azuread = true
  features {}
}

locals {
  # GitHub's token subject for each repository: repo:<org>@<org id>/<repo>@<repo id> when the
  # organization uses immutable subject claims (var.github_subject_ids), else repo:<org>/<repo>.
  repo = { for name, id in var.repository_ids : name => (var.github_subject_ids ?
  "repo:${local.org}@${var.github_owner_id}/${name}@${id}" : "repo:${local.org}/${name}") }
  org  = "valxel-platform"
  tags = { "valxel:managed-by" = "platform-foundation", "valxel:stack" = "azure-sandbox" }
}

resource "azurerm_resource_group" "github" {
  name     = "valxel-github"
  location = var.location
  tags     = local.tags
}

module "github" {
  source              = "../../modules/azure-github-oidc"
  resource_group_name = azurerm_resource_group.github.name
  location            = var.location
  tags                = local.tags
  identities = {
    nightly = {
      description = "agentic-sdlc's nightly cloud checks"
      subjects    = ["${local.repo["agentic-sdlc"]}:ref:refs/heads/main"]
    }
    release = {
      description = "platform-foundation's staging release runs"
      subjects    = concat(var.github_subject_ref == "ref" ? [] : ["${local.repo["platform-foundation"]}:environment:staging"], var.github_subject_ref == "default" ? [] : ["${local.repo["platform-foundation"]}:environment:staging:ref:refs/heads/main"])
    }
  }
}

resource "azurerm_role_assignment" "release_staging" {
  scope                = "/subscriptions/${var.staging_subscription}"
  role_definition_name = "Owner"
  principal_id         = module.github.identities["release"].principal_id
}

resource "azurerm_role_assignment" "release_sandboxes" {
  for_each             = toset([var.sandbox_subscriptions.nonprod, var.sandbox_subscriptions.prod])
  scope                = "/subscriptions/${each.value}"
  role_definition_name = "Contributor"
  principal_id         = module.github.identities["release"].principal_id
}

module "conformance" {
  source       = "../../modules/azure-conformance"
  providers    = { azurerm = azurerm.nonprod }
  location     = var.location
  principal_id = module.github.identities["nightly"].principal_id
  tags         = local.tags
}
