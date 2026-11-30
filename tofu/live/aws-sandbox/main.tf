# What Valxel's AWS sandbox keeps between release runs (docs/staging-runs.md): the nightly checks'
# keyless way in and their test resources, in the sandbox non-production account, and the budget
# alert on the three sandbox accounts, in the management account. Applied from the management
# account (scripts/bootstrap-aws-sandbox.sh), which reaches the sandbox account through the role
# AWS makes in every new account. Nothing here runs.
#
# The staging plane and its release identity come with tofu/live/aws-staging (CP-133).

terraform {
  required_version = ">= 1.10"
  backend "s3" {}
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.0" }
  }
}

# The management account: the budget.
provider "aws" {
  region = var.region
  default_tags {
    tags = { "valxel:managed-by" = "platform-foundation", "valxel:stack" = "aws-sandbox" }
  }
}

provider "aws" {
  alias  = "nonprod"
  region = var.region
  assume_role {
    role_arn     = "arn:aws:iam::${var.accounts.nonprod}:role/OrganizationAccountAccessRole"
    session_name = "aws-sandbox"
  }
  default_tags {
    tags = { "valxel:managed-by" = "platform-foundation", "valxel:stack" = "aws-sandbox" }
  }
}

locals {
  # GitHub's token subject for each repository: repo:<org>@<org id>/<repo>@<repo id> when the
  # organization uses immutable subject claims (var.github_subject_ids), else repo:<org>/<repo>.
  repo = { for name, id in var.repository_ids : name => (var.github_subject_ids ?
  "repo:${var.github_org}@${var.github_owner_id}/${name}@${id}" : "repo:${var.github_org}/${name}") }
}

provider "aws" {
  alias  = "prod"
  region = var.region
  assume_role {
    role_arn     = "arn:aws:iam::${var.accounts.prod}:role/OrganizationAccountAccessRole"
    session_name = "aws-sandbox"
  }
  default_tags {
    tags = { "valxel:managed-by" = "platform-foundation", "valxel:stack" = "aws-sandbox" }
  }
}

# The release run's reach into the sandbox customer, as on Google Cloud (Editor) and Azure
# (Contributor): the staging account's release role (valxel-foundation-apply, which only
# platform-foundation's protected `staging` environment may assume) may assume valxel-release here,
# to set up and remove what a test run puts in the customer's accounts. Nothing in production.
data "aws_iam_policy_document" "release_trust" {
  statement {
    actions = ["sts:AssumeRole", "sts:TagSession"]
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${var.accounts.staging}:role/valxel-foundation-apply"]
    }
  }
}

resource "aws_iam_role" "release_nonprod" {
  provider             = aws.nonprod
  name                 = "valxel-release"
  assume_role_policy   = data.aws_iam_policy_document.release_trust.json
  max_session_duration = 3600
}

resource "aws_iam_role_policy_attachment" "release_nonprod" {
  provider   = aws.nonprod
  role       = aws_iam_role.release_nonprod.name
  policy_arn = "arn:aws:iam::aws:policy/PowerUserAccess"
}

resource "aws_iam_role" "release_prod" {
  provider             = aws.prod
  name                 = "valxel-release"
  assume_role_policy   = data.aws_iam_policy_document.release_trust.json
  max_session_duration = 3600
}

resource "aws_iam_role_policy_attachment" "release_prod" {
  provider   = aws.prod
  role       = aws_iam_role.release_prod.name
  policy_arn = "arn:aws:iam::aws:policy/PowerUserAccess"
}

module "conformance" {
  source    = "../../modules/aws-conformance"
  providers = { aws = aws.nonprod }
  subjects  = ["${local.repo["agentic-sdlc"]}:ref:refs/heads/main"]
}

resource "aws_budgets_budget" "sandbox" {
  name         = "valxel-sandbox"
  budget_type  = "COST"
  limit_amount = tostring(var.monthly_budget_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  cost_filter {
    name   = "LinkedAccount"
    values = [var.accounts.staging, var.accounts.nonprod, var.accounts.prod]
  }

  dynamic "notification" {
    for_each = [50, 90, 100]
    content {
      comparison_operator        = "GREATER_THAN"
      threshold                  = notification.value
      threshold_type             = "PERCENTAGE"
      notification_type          = "ACTUAL"
      subscriber_email_addresses = [var.budget_email]
    }
  }
}
