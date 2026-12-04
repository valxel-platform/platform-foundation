# GitHub Actions signs in to Google Cloud without a key (docs/staging-runs.md): GitHub signs a token
# for each job naming its repository, branch or environment and workflow; this pool's provider
# accepts tokens from the organization's listed repositories only, and each service account here
# may be impersonated only by a token with one of its exact subjects, e.g.
# repo:valxel-platform@<org id>/agentic-sdlc@<repo id>:ref:refs/heads/main or
# repo:valxel-platform@<org id>/platform-foundation@<repo id>:environment:staging (the organization
# uses GitHub's immutable subject claims; the stacks build these).

terraform {
  required_version = ">= 1.10"
  required_providers {
    google = { source = "hashicorp/google", version = "~> 7.0" }
  }
}

resource "google_project_service" "apis" {
  for_each           = toset(["iam.googleapis.com", "iamcredentials.googleapis.com", "sts.googleapis.com"])
  project            = var.project
  service            = each.value
  disable_on_destroy = false
}

resource "google_iam_workload_identity_pool" "github" {
  project                   = var.project
  workload_identity_pool_id = var.pool_id
  display_name              = "GitHub Actions"
  description               = "Workflows in ${var.github_owner}'s listed repositories"
  depends_on                = [google_project_service.apis]
}

resource "google_iam_workload_identity_pool_provider" "github" {
  #checkov:skip=CKV_GCP_125:The subject is checked per identity, exactly (google_service_account_iam_member.subjects); this condition pins the organization and repositories by numeric ID
  project                            = var.project
  workload_identity_pool_id          = google_iam_workload_identity_pool.github.workload_identity_pool_id
  workload_identity_pool_provider_id = "github-actions"
  display_name                       = "GitHub Actions"

  oidc {
    issuer_uri = "https://token.actions.githubusercontent.com"
  }

  attribute_mapping = {
    "google.subject"          = "assertion.sub"
    "attribute.repository"    = "assertion.repository"
    "attribute.repository_id" = "assertion.repository_id"
    "attribute.ref"           = "assertion.ref"
  }

  # Numeric IDs: a renamed or re-created organization or repository doesn't inherit the trust. And
  # only runs on the listed refs (main): an environment that let another branch in still gets no
  # token here.
  attribute_condition = join(" && ", [
    "assertion.repository_owner_id == '${var.github_owner_id}'",
    "assertion.repository_id in [${join(", ", [for id in values(var.repository_ids) : "'${id}'"])}]",
    "assertion.ref in [${join(", ", [for r in var.refs : "'${r}'"])}]",
  ])
}

resource "google_service_account" "identities" {
  for_each     = var.identities
  project      = var.project
  account_id   = "gh-${each.key}"
  display_name = "GitHub: ${each.value.description}"
}

# Only a token with one of the identity's exact subjects may act as it.
resource "google_service_account_iam_member" "subjects" {
  for_each = merge([for k, v in var.identities : { for s in v.subjects : "${k}|${s}" => { identity = k, subject = s } }]...)

  service_account_id = google_service_account.identities[each.value.identity].name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principal://iam.googleapis.com/${google_iam_workload_identity_pool.github.name}/subject/${each.value.subject}"
}
