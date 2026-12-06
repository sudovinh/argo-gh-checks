# Commit status on GitHub. STATE is pending/success/failure, or an Argo
# phase from an exit handler: Succeeded -> success, Failed/Error -> failure.
# No token, or a rejected one, fails the step: a status that silently never
# posts looks like a stuck check.
check_sha "$SHA"
check_repo "$REPO"
case "$STATE" in
  pending|success|failure) s="$STATE" ;;
  Succeeded) s=success ;;
  Failed|Error) s=failure ;;
  *) die "bad state: $STATE" ;;
esac
if [ -z "$DESCRIPTION" ]; then
  case "$s" in
    pending) DESCRIPTION="running" ;;
    success) DESCRIPTION="all checks passed" ;;
    failure) DESCRIPTION="checks failed" ;;
  esac
fi
# No jq in this image: the body is built with printf, so every field is
# limited to characters that need no JSON escaping.
for v in "$CONTEXT" "$DESCRIPTION"; do
  case "$v" in *[!A-Za-z0-9\ ./:_-]*|"") die "bad context/description";; esac
done
# No UI base URL configured: the value is just the path.
case "$WF_URL" in /*) WF_URL="" ;; esac
if [ -n "$WF_URL" ]; then
  case "$WF_URL" in https://*|http://*) ;; *) die "bad workflow url";; esac
  case "$WF_URL" in *[!A-Za-z0-9./:_-]*) die "bad workflow url";; esac
  link=$(printf ',"target_url":"%s"' "$WF_URL")
else
  link=""
fi
# The token goes to this host, so it is config (the ConfigMap), never a
# parameter. Unset = a ConfigMap from before the key existed.
GITHUB_API_URL=${GITHUB_API_URL:-https://api.github.com}
case "$GITHUB_API_URL" in https://*|http://*) ;; *) die "bad API url";; esac
case "$GITHUB_API_URL" in *[!A-Za-z0-9./:_-]*) die "bad API url";; esac
[ -s "$TOKEN_FILE" ] || die "no GitHub token at $TOKEN_FILE"
tmp=${TMPDIR:-/tmp}
umask 077
printf 'Authorization: Bearer %s\n' "$(tr -d ' \r\n' < "$TOKEN_FILE")" > "$tmp/auth"
body=$(printf '{"state":"%s","context":"%s","description":"%s"%s}' \
  "$s" "$CONTEXT" "$DESCRIPTION" "$link")
curl -sS --fail-with-body --retry 3 --connect-timeout 10 --max-time 60 -o "$tmp/out" \
  -H "@$tmp/auth" -H 'Accept: application/vnd.github+json' \
  -d "$body" "${GITHUB_API_URL%/}/repos/$REPO/statuses/$SHA" \
  || { cat "$tmp/out" 2>/dev/null || true; echo; die "status post failed (token expired?)"; }
echo "posted $CONTEXT=$s for $SHA"
