# Shared input checks, prepended to every step script by the chart.
# Every input arrives as an env var and is checked here before use: `sha`
# comes from a webhook payload, so nothing is ever spliced into shell text.
# POSIX sh: the git and curl images ship busybox, not bash.

die() { echo "$*" >&2; exit 1; }

check_sha() {
  case "$1" in *[!0-9a-f]*|"") die "bad sha";; esac
  [ "${#1}" -eq 40 ] || die "bad sha"
}

# owner/name, one slash, owner in ALLOWED_OWNERS (space-separated, set by
# the chart). The token is only ever sent to github.com/<allowed owner>/.
check_repo() {
  case "$1" in *[!A-Za-z0-9._/-]*|"") die "bad repo";; esac
  owner=${1%%/*}
  name=${1#*/}
  [ "$owner" != "$1" ] && [ -n "$owner" ] && [ -n "$name" ] || die "bad repo"
  case "$name" in */*|.|..) die "bad repo";; esac
  for o in $ALLOWED_OWNERS; do
    [ "$o" = "$owner" ] && return 0
  done
  die "bad repo: owner $owner is not in ALLOWED_OWNERS"
}

# Token as an env-var git config header, scoped to one owner's URLs: not in
# argv, the remote URL or .git/config.
git_auth() {
  auth=$(printf 'x-access-token:%s' "$(tr -d ' \r\n' < "$TOKEN_FILE")" | base64 | tr -d '\n')
  export GIT_CONFIG_COUNT=1 \
    GIT_CONFIG_KEY_0="http.https://github.com/$1/.extraHeader" \
    GIT_CONFIG_VALUE_0="Authorization: Basic $auth"
  unset auth
}

# Commands travel base64-encoded (docs/design.md, "Passing commands"). An
# empty encoded value falls back to the plain one, for hand-submitted runs.
decode_command() {
  if [ -n "${2:-}" ]; then
    # Some base64 builds decode garbage leniently; check the alphabet first.
    case "$2" in *[!A-Za-z0-9+/=]*) die "bad base64 command";; esac
    printf '%s' "$2" | base64 -d 2>/dev/null || die "bad base64 command"
  else
    printf '%s' "$1"
  fi
}

# ENV_B64: base64 of NAME=value lines (per-repo env from the chart). Each
# line is exported as one word, never evaluated.
export_env() {
  [ -n "${ENV_B64:-}" ] || return 0
  case "$ENV_B64" in *[!A-Za-z0-9+/=]*) die "bad base64 env";; esac
  envs=$(printf '%s' "$ENV_B64" | base64 -d 2>/dev/null) || die "bad base64 env"
  while IFS= read -r kv; do
    [ -n "$kv" ] || continue
    case "$kv" in *=*) ;; *) die "bad env line";; esac
    case "${kv%%=*}" in ""|[0-9]*|*[!A-Za-z0-9_]*) die "bad env name";; esac
    # shellcheck disable=SC2163  # $kv is NAME=value: export it as written
    export "$kv"
  done <<ENV
$envs
ENV
}
