#!/usr/bin/env bash
# Renders the tool's chart as each cloud's tools cluster's HelmRelease would
# (gitops/apps/valxel): the chart at the commit source.yaml pins, the plane's and installation's values
# (sample-chart-values/<cloud>.yaml stands in for valxel-values), then the HelmRelease's own values
# with Flux's substitutions (sample-cluster-vars.env, releases.yaml), in Flux's order: valuesFrom first,
# spec.values last. helm refuses what the chart refuses (strict mode's checks), so this fails if the
# two don't fit. Needs helm, kustomize, git and python3 with PyYAML (GitHub's runners have them).
#
#   scripts/render-tools-chart.sh [aws|gcp|azure ...]   (default: all three)
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(dirname "$here")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

commit=$(python3 -c 'import sys,yaml; print(yaml.safe_load(open(sys.argv[1]))["spec"]["ref"]["commit"])' \
  "$root/gitops/apps/valxel/base/source.yaml")
url=$(python3 -c 'import sys,yaml; print(yaml.safe_load(open(sys.argv[1]))["spec"]["url"])' \
  "$root/gitops/apps/valxel/base/source.yaml")
git init -q "$work/chart"
git -C "$work/chart" fetch -q --depth 1 "$url" "$commit"
git -C "$work/chart" checkout -q FETCH_HEAD

status=0
clouds=("$@")
[ ${#clouds[@]} -gt 0 ] || clouds=(aws gcp azure)
for c in "${clouds[@]}"; do
  kustomize build --load-restrictor LoadRestrictionsNone "$root/gitops/apps/valxel/$c" > "$work/$c.yaml"
  python3 - "$work/$c.yaml" "$here/sample-cluster-vars.env" "$root/gitops/clusters/tools/releases.yaml" \
    > "$work/$c-inline.yaml" <<'PY'
import re, sys, yaml
vals = {}
for line in open(sys.argv[2]):
  line = line.strip()
  if line and not line.startswith("#"):
      k, v = line.split("=", 1); vals[k] = v
for line in open(sys.argv[3]):
  if line.startswith("  ") and not line.lstrip().startswith("#") and ": " in line:
      k, v = line.strip().split(": ", 1); vals.setdefault(k, v)
text = re.sub(r"\$\{([a-z_][a-z0-9_]*)(:=([^}]*))?\}", lambda m: vals.get(m.group(1), m.group(3) or ""), open(sys.argv[1]).read())
release = next(d for d in yaml.safe_load_all(text) if d and d["kind"] == "HelmRelease")
yaml.safe_dump(release["spec"]["values"], sys.stdout)
PY
  if helm template valxel "$work/chart/deploy/helm/valxel" --namespace valxel \
      -f "$here/sample-chart-values/$c.yaml" -f "$work/$c-inline.yaml" > "$work/$c-rendered.yaml"; then
    echo "$c: the chart renders ($(grep -c '^kind:' "$work/$c-rendered.yaml") objects)"
  else
    echo "FAIL $c: the chart refuses these values"; status=1
  fi
done
exit $status
