# Runs once after every check passed, with git push auth for the repo's
# owner. The command can read that auth from its env, so only trusted
# config (a push trigger in the chart values) sets it.
check_sha "$SHA"
check_repo "$REPO"
COMMAND=$(decode_command "$COMMAND" "$COMMAND_B64") || exit 1
[ -n "$COMMAND" ] || die "empty command"
cd "$WORK_DIR/src"
[ "$(git rev-parse HEAD)" = "$SHA" ] || die "HEAD is not $SHA"
[ -s "$TOKEN_FILE" ] || die "no GitHub token at $TOKEN_FILE"
export_env
git_auth "$owner"
echo "==> after_success: $COMMAND"
exec bash -ec "$COMMAND"
