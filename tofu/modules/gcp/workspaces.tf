# Each customer workspace's own service account (agentic-sdlc ADR 0014, security fix 9): the tool
# makes one per workspace in a project that holds nothing else, and customers' connect templates
# trust only their workspace's account. So Google refuses one workspace's work in another
# workspace's project.

resource "google_project_service" "workspace_iam" {
  for_each           = var.workspace_project == "" ? toset([]) : toset(["iam.googleapis.com", "iamcredentials.googleapis.com"])
  project            = var.workspace_project
  service            = each.value
  disable_on_destroy = false
}

# Narrowest roles that work: creating accounts (not deleting or changing their policies), and making
# tokens for accounts in this project only. Project-wide on purpose: the accounts are made at run
# time, one per workspace, and this project holds nothing else whose tokens could be made.
resource "google_project_iam_member" "workspace_accounts" {
  for_each = var.workspace_project == "" ? toset([]) : toset([
    "roles/iam.serviceAccountCreator",
    "roles/iam.serviceAccountTokenCreator",
  ])
  project    = var.workspace_project
  role       = each.value
  member     = "serviceAccount:${google_service_account.workloads["tool"].email}"
  depends_on = [google_project_service.workspace_iam]
}
