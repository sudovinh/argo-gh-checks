#!/usr/bin/env bash
# Check the rendered Sensors' data filters against sample webhook payloads,
# no cluster. Models argo-events string filters: each value is an unanchored
# regexp match; "=" passes if any value matches, "!=" if any value doesn't;
# a dependency passes when all its filters pass (dataLogicalOperator: and);
# a missing path fails the filter. A Sensor fires if any dependency passes.
# The model uses grep -E, close to but not the same engine as Go's regexp:
# the chart only emits ^, $, literal text and \-escapes, which both agree on.
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
render "$root/tests/values/test.yaml" > "$work/out.yaml"
for s in example-org-infra-tf-checks app-checks example-org-push-only-checks; do
  yq -N "select(.kind == \"Sensor\" and .metadata.name == \"$s\")" "$work/out.yaml" > "$work/$s.yaml"
done

# dep_passes <sensor file> <dependency name> <payload json>
dep_passes() {
  local file="$1" dep="$2" payload="$3" n i path cmp vals got v hit
  n=$(yq ".spec.dependencies[] | select(.name == \"$dep\") | .filters.data | length" "$file")
  for ((i = 0; i < n; i++)); do
    path=$(yq ".spec.dependencies[] | select(.name == \"$dep\") | .filters.data[$i].path" "$file")
    cmp=$(yq ".spec.dependencies[] | select(.name == \"$dep\") | .filters.data[$i].comparator // \"=\"" "$file")
    vals=$(yq ".spec.dependencies[] | select(.name == \"$dep\") | .filters.data[$i].value[]" "$file")
    got=$(printf '%s' "$payload" | yq -p json -o yaml ".$path")
    [ "$got" != "null" ] || return 1
    hit=1
    while IFS= read -r v; do
      if printf '%s' "$got" | grep -Eq -- "$v"; then
        [ "$cmp" = "=" ] && { hit=0; break; }
      else
        [ "$cmp" = "!=" ] && { hit=0; break; }
      fi
    done <<<"$vals"
    [ "$hit" -eq 0 ] || return 1
  done
  return 0
}

# fired_by <sensor file> <payload json>: the dependency that fires, or "no".
fired_by() {
  local d
  for d in $(yq '.spec.dependencies[].name' "$1"); do
    dep_passes "$1" "$d" "$2" && { echo "$d"; return; }
  done
  echo no
}

# expect <pr|push|no> <sensor> <label> <payload json>
expect() { eq "$(printf '%-28s %-34s' "$2" "$3")" "$(fired_by "$work/$2.yaml" "$4")" "$1"; }

zeros=0000000000000000000000000000000000000000
sha=143e37fe49b50d5c95646381f707c05d66db374b
# pr <repo> <action> [head repo]
pr() { printf '{"body":{"action":"%s","repository":{"full_name":"%s"},"pull_request":{"head":{"sha":"%s","repo":{"full_name":"%s"}}}}}' "$2" "$1" "$sha" "${3:-$1}"; }
# push <repo> <ref> [after]
push() { printf '{"body":{"ref":"%s","after":"%s","repository":{"full_name":"%s"}}}' "$2" "${3:-$sha}" "$1"; }
ping='{"body":{"zen":"Keep it logically awesome.","hook_id":1,"repository":{"full_name":"example-org/infra.tf"}}}'

i=example-org-infra-tf-checks
expect pr   $i "PR opened"                "$(pr example-org/infra.tf opened)"
expect pr   $i "PR synchronize"           "$(pr example-org/infra.tf synchronize)"
expect pr   $i "PR reopened"              "$(pr example-org/infra.tf reopened)"
expect no   $i "PR closed"                "$(pr example-org/infra.tf closed)"
expect no   $i "PR labeled"               "$(pr example-org/infra.tf labeled)"
expect no   $i "PR edited"                "$(pr example-org/infra.tf edited)"
expect no   $i "PR opened from a fork"    "$(pr example-org/infra.tf opened stranger/infra.tf)"
expect push $i "push main"                "$(push example-org/infra.tf refs/heads/main)"
expect no   $i "push maintenance"         "$(push example-org/infra.tf refs/heads/maintenance)"
expect no   $i "push badges"              "$(push example-org/infra.tf refs/heads/badges)"
expect no   $i "push feature branch"      "$(push example-org/infra.tf refs/heads/feat/x)"
expect no   $i "push tag"                 "$(push example-org/infra.tf refs/tags/v1.0.0)"
expect no   $i "main deleted"             "$(push example-org/infra.tf refs/heads/main "$zeros")"
expect no   $i "ping"                     "$ping"
# The dot in the repo name is literal, and the match is anchored.
expect no   $i "infraXtf push main"       "$(push example-org/infraXtf refs/heads/main)"
expect no   $i "infra.tf-old push main"   "$(push example-org/infra.tf-old refs/heads/main)"
expect no   $i "xexample-org PR opened"   "$(pr xexample-org/infra.tf opened)"
expect no   $i "other repo PR opened"     "$(pr other-org/app opened)"

a=app-checks
expect pr   $a "PR opened from a fork"    "$(pr other-org/app opened stranger/app)"
expect push $a "push main"                "$(push other-org/app refs/heads/main)"
expect push $a "push release/v1"          "$(push other-org/app refs/heads/release/v1)"
expect no   $a "push release/v10"         "$(push other-org/app refs/heads/release/v10)"
expect no   $a "push release/v1x"         "$(push other-org/app refs/heads/release/v1x)"
expect no   $a "infra.tf push main"       "$(push example-org/infra.tf refs/heads/main)"

p=example-org-push-only-checks
expect no   $p "PR opened"                "$(pr example-org/push-only opened)"
expect push $p "push main"                "$(push example-org/push-only refs/heads/main)"

finish
