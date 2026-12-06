# The security account: the organization's audit trail and threat detection (docs/bootstrap.md, step 2).

terraform {
  required_version = ">= 1.10"
  backend "s3" {}
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.0" }
  }
}

provider "aws" {
  region = var.region
  default_tags {
    tags = { "valxel:managed-by" = "platform-foundation", "valxel:stack" = "security" }
  }
}

module "baseline" {
  source                 = "../../modules/account-baseline"
  env                    = "security"
  monthly_budget_usd     = var.monthly_budget_usd
  trail_for_organization = var.organization_id
}

# GuardDuty and Security Hub for every account, run from here.
resource "aws_guardduty_detector" "this" {
  enable = true
}

resource "aws_guardduty_organization_configuration" "all" {
  detector_id                      = aws_guardduty_detector.this.id
  auto_enable_organization_members = "ALL"
}

resource "aws_securityhub_account" "this" {}

resource "aws_securityhub_organization_configuration" "all" {
  auto_enable           = true
  auto_enable_standards = "DEFAULT"
  depends_on            = [aws_securityhub_account.this]
}

variable "region" {
  type    = string
  default = "us-east-1"
}

variable "organization_id" {
  type = string
}

variable "monthly_budget_usd" {
  type    = number
  default = 50
}

output "trail_bucket" {
  value = module.baseline.trail_bucket
}

output "trail_kms_key_arn" {
  value = module.baseline.platform_kms_key_arn
}
