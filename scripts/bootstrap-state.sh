#!/usr/bin/env bash
# Creates the bucket one account's OpenTofu state lives in, and writes the stack's backend.hcl.
# Run once per account, with that account's admin credentials, before the stack's first
# `tofu init -backend-config=backend.hcl`. Safe to run again.
#
#   scripts/bootstrap-state.sh <stack> [region]      # stack: org, security, tools, nonprod, prod, aws-sandbox, aws-staging
set -euo pipefail
stack=${1:?usage: bootstrap-state.sh <org|security|tools|nonprod|prod|aws-sandbox|aws-staging> [region]}
region=${2:-us-east-1}
root=$(cd "$(dirname "$0")/.." && pwd)
dir="$root/tofu/live/$stack"
[ -d "$dir" ] || { echo "no stack at $dir" >&2; exit 1; }

account=$(aws sts get-caller-identity --query Account --output text)
bucket="valxel-tfstate-$account"

if ! aws s3api head-bucket --bucket "$bucket" 2>/dev/null; then
  if [ "$region" = us-east-1 ]; then
    aws s3api create-bucket --bucket "$bucket" --region "$region" >/dev/null
  else
    aws s3api create-bucket --bucket "$bucket" --region "$region" \
      --create-bucket-configuration LocationConstraint="$region" >/dev/null
  fi
  echo "created s3://$bucket"
fi
# State holds secrets and ids: versioned (recover a bad apply), encrypted, never public,
# TLS only, and old versions expire after a year.
aws s3api put-bucket-versioning --bucket "$bucket" --versioning-configuration Status=Enabled
aws s3api put-bucket-encryption --bucket "$bucket" --server-side-encryption-configuration \
  '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"aws:kms"},"BucketKeyEnabled":true}]}'
aws s3api put-public-access-block --bucket "$bucket" --public-access-block-configuration \
  BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
aws s3api put-bucket-policy --bucket "$bucket" --policy "{
  \"Version\": \"2012-10-17\",
  \"Statement\": [{\"Sid\": \"TLSOnly\", \"Effect\": \"Deny\", \"Principal\": \"*\", \"Action\": \"s3:*\",
    \"Resource\": [\"arn:aws:s3:::$bucket\", \"arn:aws:s3:::$bucket/*\"],
    \"Condition\": {\"Bool\": {\"aws:SecureTransport\": \"false\"}}}]
}"
aws s3api put-bucket-lifecycle-configuration --bucket "$bucket" --lifecycle-configuration \
  '{"Rules":[{"ID":"old-versions","Status":"Enabled","Filter":{},"NoncurrentVersionExpiration":{"NoncurrentDays":365}}]}'

cat > "$dir/backend.hcl" <<HCL
bucket       = "$bucket"
key          = "$stack/terraform.tfstate"
region       = "$region"
encrypt      = true
use_lockfile = true # S3's own conditional writes lock the state; no DynamoDB table
HCL
echo "wrote $dir/backend.hcl; next: cd tofu/live/$stack && tofu init -backend-config=backend.hcl"
