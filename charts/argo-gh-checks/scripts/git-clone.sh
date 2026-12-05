# Fetch one commit into $WORK_DIR/src. DEPTH 0 fetches full history and all
# tags (e.g. to compute the next version tag).
check_sha "$SHA"
check_repo "$REPO"
case "$DEPTH" in *[!0-9]*|"") die "bad depth";; esac
if [ "$DEPTH" -eq 0 ]; then set -- --tags; else set -- --depth "$DEPTH"; fi
if [ -s "$TOKEN_FILE" ]; then
  git_auth "$owner"
else
  echo "no token at $TOKEN_FILE; cloning anonymously"
fi
mkdir "$WORK_DIR/src"
cd "$WORK_DIR/src"
git init -q
git remote add origin "https://github.com/$REPO.git"
# A bad token 401s even on public repos; retry so those still work.
git fetch -q "$@" origin "$SHA" || {
  [ -n "${GIT_CONFIG_COUNT:-}" ] || exit 1
  echo "clone token rejected (expired?); retrying anonymously"
  unset GIT_CONFIG_COUNT
  git fetch -q "$@" origin "$SHA"
}
git checkout -q FETCH_HEAD
