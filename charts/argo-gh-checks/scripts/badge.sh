# Static shields-style SVG pushed to the repo's $BRANCH, so a private repo's
# README can show it without the cluster being reachable from the internet.
# The branch is one force-pushed commit holding every badge file; other
# files on it are kept. Callers set continueOn: a badge never changes the
# result.
check_sha "$SHA"
check_repo "$REPO"
case "$LABEL" in *[!A-Za-z0-9\ ._-]*|"") die "bad label";; esac
case "$FILE" in *[!A-Za-z0-9._-]*|.*) die "bad file";; *.svg) ;; *) die "bad file";; esac
case "$BRANCH" in *[!A-Za-z0-9._/-]*|""|-*) die "bad branch";; esac
case "$STATE" in
  success|Succeeded) msg=passing color='#4c1' ;;
  failure|Failed|Error) msg=failing color='#e05d44' ;;
  *) die "bad state: $STATE" ;;
esac
[ -s "$TOKEN_FILE" ] || die "no GitHub token at $TOKEN_FILE"
git_auth "$owner"
# ~7px per char at Verdana 11px, plus padding.
lw=$(( ${#LABEL} * 7 + 10 )); mw=$(( ${#msg} * 7 + 10 )); w=$(( lw + mw ))
git init -q b
cd b
git remote add origin "https://github.com/$REPO.git"
git symbolic-ref HEAD "refs/heads/$BRANCH"
# Runs finish out of order. Only a commit some branch still points at may
# set the badge, so a slow old run cannot overwrite a newer result.
heads=$(git ls-remote origin 'refs/heads/*') || die "can't read $REPO (token?)"
case "$heads" in
  *"$SHA"*) ;;
  *) echo "$SHA is no longer a branch head; badge left as it is"; exit 0 ;;
esac
# Exit 2 = no such branch yet; anything else is an error, not a reason to
# push a branch that drops the other badge files.
if git ls-remote -q --exit-code origin "refs/heads/$BRANCH" >/dev/null; then
  git fetch -q --depth 1 origin "$BRANCH"
  git checkout -q FETCH_HEAD -- .
else
  rc=$?
  [ "$rc" -eq 2 ] || die "can't read $REPO (token?)"
fi
cat > "$FILE" <<SVG
<svg xmlns="http://www.w3.org/2000/svg" width="$w" height="20" role="img" aria-label="$LABEL: $msg"><title>$LABEL: $msg</title><linearGradient id="s" x2="0" y2="100%"><stop offset="0" stop-color="#bbb" stop-opacity=".1"/><stop offset="1" stop-opacity=".1"/></linearGradient><clipPath id="r"><rect width="$w" height="20" rx="3" fill="#fff"/></clipPath><g clip-path="url(#r)"><rect width="$lw" height="20" fill="#555"/><rect x="$lw" width="$mw" height="20" fill="$color"/><rect width="$w" height="20" fill="url(#s)"/></g><g fill="#fff" text-anchor="middle" font-family="Verdana,Geneva,DejaVu Sans,sans-serif" font-size="11"><text x="$(( lw / 2 ))" y="15" fill="#010101" fill-opacity=".3">$LABEL</text><text x="$(( lw / 2 ))" y="14">$LABEL</text><text x="$(( lw + mw / 2 ))" y="15" fill="#010101" fill-opacity=".3">$msg</text><text x="$(( lw + mw / 2 ))" y="14">$msg</text></g></svg>
SVG
git add -A
git -c user.name="$GIT_USER_NAME" -c user.email="$GIT_USER_EMAIL" \
  commit -qm "badge: $LABEL $msg ($WF_NAME)"
git push -qf origin "HEAD:refs/heads/$BRANCH"
echo "pushed $FILE ($msg) to $REPO $BRANCH"
