#!/usr/bin/env bash
# Builds every kustomization under gitops/, makes Flux's substitutions with example values
# (sample-cluster-vars.env) and the tools cluster's pinned images (releases.yaml), and checks the
# result against Kubernetes' and the CRDs' schemas.
# Needs kustomize, kubeconform and python3. Exits non-zero on any failure.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(dirname "$here")
schemas='https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json'

substitute() {
  # shellcheck disable=SC2016  # the script is Python; $ is not for the shell
  python3 -c '
import re, sys
vals = {}
for line in open(sys.argv[1]):
    line = line.strip()
    if line and not line.startswith("#"):
        k, v = line.split("=", 1)
        vals[k] = v
# The pinned images: the key: value lines of the data in releases.yaml.
for line in open(sys.argv[2]):
    if line.startswith("  ") and not line.lstrip().startswith("#") and ": " in line:
        k, v = line.strip().split(": ", 1)
        vals.setdefault(k, v)
def sub(m):
    name, default = m.group(1), m.group(3)
    if name in vals:
        return vals[name]
    if default is not None:
        return default
    sys.exit("no value for ${%s}: add it to cluster-vars (tofu/modules) and sample-cluster-vars.env, or an image to releases.yaml" % name)
sys.stdout.write(re.sub(r"\$\{([a-z_][a-z0-9_]*)(:=([^}]*))?\}", sub, sys.stdin.read()))
' "$here/sample-cluster-vars.env" "$root/gitops/clusters/tools/releases.yaml"
}

# In the cluster, the release rehearsal's candidate is the release branch's releases.yaml, which Flux
# puts at release-candidate/ (gitops/apps/release-rehearsal); here main's stands in.
if [ ! -e "$root/release-candidate" ]; then
  mkdir "$root/release-candidate"
  cp "$root/gitops/clusters/tools/releases.yaml" "$root/release-candidate/"
  made="$root/release-candidate"
fi
# Likewise the drift request (release/valxel-drift), which Flux puts in drift-now/drift-request/.
drift="$root/gitops/apps/release-rehearsal/drift-now/drift-request"
if [ ! -e "$drift" ]; then
  mkdir "$drift"
  echo "requested: validate" > "$drift/drift-request.yaml"
  made="${made:-} $drift"
fi
# shellcheck disable=SC2086  # the paths made above, without spaces
[ -n "${made:-}" ] && trap 'rm -rf $made' EXIT

status=0
while read -r dir; do
  # A Component is built only inside the kustomizations that use it.
  grep -q '^kind: Component' "$dir/kustomization.yaml" && continue
  if ! rendered=$(kustomize build --load-restrictor LoadRestrictionsNone "$dir" | substitute); then
    echo "FAIL build: $dir"; status=1; continue
  fi
  if ! printf '%s\n' "$rendered" | kubeconform -strict -summary -ignore-missing-schemas \
      -schema-location default -schema-location "$schemas" - | sed "s|^|${dir#"$root"/}: |"; then
    status=1
  fi
done < <(find "$root/gitops" -name kustomization.yaml -exec dirname {} \; | sort)
exit $status
