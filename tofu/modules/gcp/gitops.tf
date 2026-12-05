# When Flux runs this plane (var.gitops; docs/tools-clusters.md): the controllers it installs act as
# Google service accounts of their own, through Workload Identity, each with only what it needs.
#
#   eso    External Secrets: reads Secret Manager secrets named valxel-* (the chart's Secrets), no others
#   certs  cert-manager (DNS-01 proofs) and external-dns (the tool's records): DNS Administrator on the
#          project, whose only zone is the tool's (dns.tf); both list zones, which a zone-level grant
#          doesn't allow
locals {
  gitops_accounts = var.gitops ? {
    eso   = { about = "External Secrets: Secret Manager's valxel-* secrets", ksas = ["external-secrets/external-secrets"] }
    certs = { about = "cert-manager and external-dns: the tool's DNS zone", ksas = ["cert-manager/cert-manager", "external-dns/external-dns"] }
  } : {}
  gitops_bindings = var.mode == "down" ? {} : merge([
    for k, a in local.gitops_accounts : { for ksa in a.ksas : "${k}/${ksa}" => { account = k, ksa = ksa } }
  ]...)
}

resource "google_service_account" "gitops" {
  for_each     = local.gitops_accounts
  project      = var.project
  account_id   = "${var.name}-${each.key}"
  display_name = "${var.name}: ${each.value.about}"
}

resource "google_service_account_iam_member" "gitops_workload_identity" {
  for_each           = local.gitops_bindings
  service_account_id = google_service_account.gitops[each.value.account].name
  role               = "roles/iam.workloadIdentityUser"
  member             = "serviceAccount:${var.project}.svc.id.goog[${each.value.ksa}]"
  depends_on         = [google_container_cluster.plane]
}

resource "google_project_iam_member" "eso_secrets" {
  count   = var.gitops ? 1 : 0
  project = var.project
  role    = "roles/secretmanager.secretAccessor"
  member  = "serviceAccount:${google_service_account.gitops["eso"].email}"
  condition {
    title       = "valxel-secrets-only"
    description = "Only the chart's secrets (valxel-*), not the rest of the project's."
    expression  = "resource.name.startsWith(\"projects/${data.google_project.this.number}/secrets/valxel-\")"
  }
}

resource "google_project_iam_member" "certs_dns" {
  count   = var.gitops ? 1 : 0
  project = var.project
  role    = "roles/dns.admin"
  member  = "serviceAccount:${google_service_account.gitops["certs"].email}"
}
