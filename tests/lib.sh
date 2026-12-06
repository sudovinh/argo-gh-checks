# shellcheck shell=bash
# Shared test helpers. Source from a test script; call `finish` at the end.
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
chart="$root/charts/argo-gh-checks"
fails=0
passes=0

pass() { passes=$((passes + 1)); printf '  ok   %s\n' "$1"; }
fail() { fails=$((fails + 1)); printf '  FAIL %s\n' "$1"; [ -z "${2:-}" ] || printf '       %s\n' "$2"; }

# eq <label> <got> <want>
eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "got: $2 | want: $3"; fi; }

# render <values file>...: helm template to stdout.
render() {
  local args=() f
  for f in "$@"; do args+=(-f "$f"); done
  helm template t "$chart" --namespace ci "${args[@]}"
}

finish() {
  printf '%s: %d passed, %d failed\n' "$(basename "$0" .sh)" "$passes" "$fails"
  [ "$fails" -eq 0 ]
}
