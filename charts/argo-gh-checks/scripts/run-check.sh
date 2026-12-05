# One check, in the user's image. Needs only sh, bash, base64 and cp there.
# Each check gets its own copy of the checkout: they run in parallel, and
# one that rewrites files (a build wiping its output dir) must not break
# another mid-run.
COMMAND=$(decode_command "$COMMAND" "$COMMAND_B64") || exit 1
[ -n "$COMMAND" ] || die "empty command"
export_env
echo "==> $CHECK_NAME: $COMMAND"
cp -a "$WORK_DIR/src" "$RUN_DIR"
cd "$RUN_DIR"
exec bash -ec "$COMMAND"
