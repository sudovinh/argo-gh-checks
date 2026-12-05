#!/usr/bin/env bash
# Rendered output for each values file must match tests/golden/. After an
# intended change, regenerate with `make golden` and review the diff.
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

cases() {
  echo "test $root/tests/values/test.yaml"
  echo "tofu $root/examples/tofu/values.yaml"
  echo "go-node-chromium $root/examples/go-node-chromium/values.yaml"
}

if [ "${1:-}" = "--update" ]; then
  cases | while read -r name file; do render "$file" > "$root/tests/golden/$name.yaml"; echo "wrote tests/golden/$name.yaml"; done
  exit 0
fi

while read -r name file; do
  if d=$(render "$file" | diff -u "$root/tests/golden/$name.yaml" -); then
    pass "golden $name"
  else
    fail "golden $name" "$(printf '%s' "$d" | head -40)"
  fi
done < <(cases)
finish
