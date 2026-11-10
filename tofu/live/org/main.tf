# The organization, from the management account (docs/bootstrap.md, steps 1 and 3).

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
    tags = { "vrixel:managed-by" = "platform-foundation", "vrixel:stack" = "org" }
  }
}

module "org" {
  source            = "../../modules/org"
  accounts          = var.accounts
  allowed_regions   = var.allowed_regions
  trail_bucket      = var.trail_bucket
  trail_kms_key_arn = var.trail_kms_key_arn
}

variable "region" {
  type    = string
  default = "us-east-1"
}

variable "accounts" {
  type = map(object({ name = string, email = string, ou = string }))
}

variable "allowed_regions" {
  type    = list(string)
  default = ["us-east-1", "us-east-2", "us-west-2", "ap-south-1"]
}

variable "trail_bucket" {
  type    = string
  default = ""
}

variable "trail_kms_key_arn" {
  type    = string
  default = ""
}

output "account_ids" {
  value = module.org.account_ids
}

output "organization_id" {
  value = module.org.organization_id
}
