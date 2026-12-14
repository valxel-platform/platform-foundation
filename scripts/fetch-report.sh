#!/usr/bin/env bash
# scripts/fetch-report.sh CLOUD BUCKET NAME OUT: a report (rehearsals/<key>.json, evals/<key>-corpus.json)
# from a plane's report bucket, with the cloud credentials the caller signed in with. Exits non-zero
# when it isn't there yet. BUCKET: an S3 bucket name, a Cloud Storage bucket (gs:// optional), or an
# Azure container URL (https://<account>.blob.core.windows.net/<container>).
set -euo pipefail
cloud=$1 bucket=$2 name=$3 out=$4
case "$cloud" in
  aws) aws s3 cp --quiet "s3://$bucket/$name" "$out" ;;
  gcp) gcloud storage cp --quiet "gs://${bucket#gs://}/$name" "$out" ;;
  azure)
    account=$(echo "$bucket" | sed -E 's#https://([^.]+)\..*#\1#'); container=${bucket##*/}
    az storage blob download --auth-mode login --only-show-errors --account-name "$account" \
      --container-name "$container" --name "$name" --file "$out" >/dev/null ;;
  *) echo "fetch-report.sh: cloud is aws, gcp or azure, not $cloud" >&2; exit 2 ;;
esac
