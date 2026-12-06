#!/usr/bin/env bash
# The Kustomize base and the example Sensor are generated from the chart, so
# both packagings ship the same objects. `--update` rewrites them; without
# it, the committed files must match and the example overlay must build.
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

# Helm's own labels mean nothing outside a release.
strip='del(.metadata.labels."helm.sh/chart") | del(.metadata.labels."app.kubernetes.io/managed-by") | del(.metadata.labels."app.kubernetes.io/instance")
  | del(.spec.triggers[]?.template.argoWorkflow.source.resource.metadata.labels."helm.sh/chart")
  | del(.spec.triggers[]?.template.argoWorkflow.source.resource.metadata.labels."app.kubernetes.io/managed-by")
  | del(.spec.triggers[]?.template.argoWorkflow.source.resource.metadata.labels."app.kubernetes.io/instance")'

base() {
  echo "# Generated from charts/argo-gh-checks by \`make manifests\`. Do not edit."
  render "$root/tests/values/manifests.yaml" \
    | yq "$strip | (select(.kind == \"ConfigMap\") | .data.allowedOwners) = \"\""
}
sensor() {
  echo "# Generated from examples/tofu/values.yaml by \`make manifests\`: what the"
  echo "# chart renders for that repo. Copy it and edit repo, image and checks."
  render "$root/examples/tofu/values.yaml" | yq "select(.kind == \"Sensor\") | $strip"
}

if [ "${1:-}" = "--update" ]; then
  base > "$root/manifests/argo-gh-checks.yaml"
  sensor > "$root/examples/kustomize/sensor.yaml"
  echo "wrote manifests/argo-gh-checks.yaml examples/kustomize/sensor.yaml"
  exit 0
fi

if d=$(base | diff -u "$root/manifests/argo-gh-checks.yaml" -); then pass "manifests/ matches the chart"; else fail "manifests/ matches the chart (run make manifests)" "$(printf '%s' "$d" | head -30)"; fi
if d=$(sensor | diff -u "$root/examples/kustomize/sensor.yaml" -); then pass "example Sensor matches the chart"; else fail "example Sensor matches the chart (run make manifests)" "$(printf '%s' "$d" | head -30)"; fi
eq "base has no Sensor or EventSource" "$(yq -N 'select(.kind == "Sensor" or .kind == "EventSource") | .kind' "$root/manifests/argo-gh-checks.yaml")" ""
eq "base ships an empty allowlist" "$(yq -N 'select(.kind == "ConfigMap") | .data.allowedOwners' "$root/manifests/argo-gh-checks.yaml")" ""

# A pin that lags the chart would send readers to an older base.
ver=$(yq '.version' "$chart/Chart.yaml")
eq "tag pins in the docs match the chart version" \
  "$(grep -rhoE 'argo-gh-checks(//manifests\?ref=v| --version )[0-9][0-9A-Za-z.+-]*[0-9A-Za-z]' "$root/README.md" "$root/docs" "$root/examples" "$chart" | sed -E 's/.*(=v|version )//' | sort -u)" "$ver"

if command -v kubectl >/dev/null; then
  out=$(kubectl kustomize "$root/examples/kustomize")
  eq "overlay sets the namespace everywhere" "$(printf '%s' "$out" | yq -N '.metadata.namespace' | sort -u)" "argo"
  eq "overlay moves the RoleBinding subjects" "$(printf '%s' "$out" | yq -N 'select(.kind == "RoleBinding") | .subjects[].namespace' | sort -u)" "argo"
  eq "submitted Workflows follow the Sensor's namespace" "$(printf '%s' "$out" | yq -N 'select(.kind == "Sensor") | .spec.triggers[].template.argoWorkflow.source.resource.metadata.namespace' | sort -u)" "null"
  eq "overlay sets the allowlist" "$(printf '%s' "$out" | yq -N 'select(.kind == "ConfigMap") | .data.allowedOwners')" "example-org"
  eq "overlay renames the token Secret" "$(printf '%s' "$out" | yq -N 'select(.metadata.name == "repo-checks") | .spec.volumes[0].secret.secretName')" "my-github-token"
else
  echo "  skip overlay build: kubectl not installed"
fi
finish
