#!/usr/bin/env bash
# Run the step scripts exactly as rendered into the WorkflowTemplates, with
# stub git and curl, no cluster. Each case sets the env the pod would get.
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
rendered="$work/rendered.yaml"
render "$root/tests/values/test.yaml" > "$rendered"

# extract <WorkflowTemplate> <template> <out file>
extract() {
  yq "select(.kind == \"WorkflowTemplate\" and .metadata.name == \"$1\") | .spec.templates[] | select(.name == \"$2\") | .container.args[0]" "$rendered" > "$3"
}
extract ci-lib git-clone "$work/git-clone.sh"
extract ci-lib github-status "$work/github-status.sh"
extract ci-lib badge "$work/badge.sh"
extract repo-checks check "$work/run-check.sh"
extract repo-checks after-success "$work/after-success.sh"
# Scripts must not contain Argo template syntax: Argo would substitute it.
for s in git-clone github-status badge run-check after-success; do
  if grep -q '{{' "$work/$s.sh"; then fail "$s: no {{ in script"; else pass "$s: no {{ in script"; fi
done
eq "ALLOWED_OWNERS rendered" \
  "$(yq 'select(.kind == "ConfigMap") | .data.allowedOwners' "$rendered")" \
  "example-org other-org"

# Stubs: log every call and the git auth env, never touch the network.
mkdir -p "$work/bin"
cat > "$work/bin/git" <<'EOF'
#!/bin/sh
printf 'git %s | cfg=%s %s\n' "$*" "${GIT_CONFIG_COUNT:-}" "${GIT_CONFIG_KEY_0:-}" >> "$LOG"
case "$1" in
  init) [ "$2" = "-q" ] && [ -n "${3:-}" ] && mkdir -p "$3"; exit 0 ;;
  fetch)
    # FAKE_FETCH=authfail: reject requests that carry the token header.
    [ "${FAKE_FETCH:-}" = authfail ] && [ -n "${GIT_CONFIG_COUNT:-}" ] && exit 128
    exit 0 ;;
  ls-remote)
    # Branch heads listing vs. the badge-branch existence probe.
    case "$*" in *'refs/heads/*'*) printf '%s\n' "${FAKE_HEADS:-}"; exit "${FAKE_HEADS_RC:-0}" ;; esac
    exit "${FAKE_LSREMOTE_RC:-2}" ;;
  rev-parse) echo "${FAKE_HEAD:-}" ;;
esac
exit 0
EOF
cat > "$work/bin/curl" <<'EOF'
#!/bin/sh
printf 'curl %s\n' "$*" >> "$LOG"
while [ $# -gt 0 ]; do
  case "$1" in
    -d) printf '%s' "$2" > "$BODY"; shift ;;
    -H) case "$2" in @*) cp "${2#@}" "$AUTHCOPY" ;; esac; shift ;;
    -o) echo '{"message":"Bad credentials"}' > "$2"; shift ;;
  esac
  shift
done
exit "${FAKE_CURL_RC:-0}"
EOF
chmod +x "$work/bin/git" "$work/bin/curl"

token=ghp_testtoken123
sha=143e37fe49b50d5c95646381f707c05d66db374b
printf '%s\n' "$token" > "$work/token"
: > "$work/empty-token"

# run <script> [VAR=value...]: runs it in a fresh dir; sets $out, $rc.
run() {
  local script="$1"; shift
  rm -rf "$work/w" "$work/run" "$work/log" "$work/body" "$work/auth"
  mkdir -p "$work/w" "$work/tmp"
  set +e
  out=$(cd "$work/w" && env -i PATH="$work/bin:$PATH" HOME="$work/tmp" TMPDIR="$work/tmp" \
    LOG="$work/log" BODY="$work/body" AUTHCOPY="$work/auth" \
    ALLOWED_OWNERS="example-org other-org" TOKEN_FILE="$work/token" WORK_DIR="$work/w" \
    "$@" sh -c "$(cat "$work/$script.sh")" 2>&1)
  rc=$?
  set -e
  touch "$work/log"
}
ok() { if [ "$rc" -eq 0 ]; then pass "$1"; else fail "$1" "rc=$rc: $out"; fi; }
rejects() { if [ "$rc" -ne 0 ] && printf '%s' "$out" | grep -q -- "$2"; then pass "$1"; else fail "$1" "rc=$rc: $out"; fi; }
logged() { if grep -qF -- "$2" "$work/log"; then pass "$1"; else fail "$1" "log: $(cat "$work/log")"; fi; }
not_logged() { if grep -qF -- "$2" "$work/log"; then fail "$1" "log: $(cat "$work/log")"; else pass "$1"; fi; }

echo "git-clone"
run git-clone REPO=example-org/infra.tf SHA=$sha DEPTH=1
ok "clones an allowed repo"
logged "fetches one commit at depth 1" "git fetch -q --depth 1 origin $sha"
logged "token header scoped to the owner" "cfg=1 http.https://github.com/example-org/.extraHeader"
not_logged "token never in argv" "$token"
run git-clone REPO=example-org/infra.tf SHA=$sha DEPTH=0
logged "depth 0 fetches history and tags" "git fetch -q --tags origin $sha"
run git-clone REPO=example-org/infra.tf SHA=$sha DEPTH=1 FAKE_FETCH=authfail
ok "rejected token retries anonymously"
logged "anonymous retry has no header" "git fetch -q --depth 1 origin $sha | cfg= "
run git-clone REPO=example-org/infra.tf SHA=$sha DEPTH=1 TOKEN_FILE="$work/empty-token"
ok "no token clones anonymously"
not_logged "no header without a token" "extraHeader"
for bad in "${sha:0:39}" "${sha}0" "$(printf '%s' "$sha" | tr a-f A-F)" '$(id)' ''; do
  run git-clone REPO=example-org/infra.tf SHA="$bad" DEPTH=1
  rejects "rejects sha '${bad:0:12}'" "bad sha"
done
for bad in evil-org/repo example-org/a/b example-org/.. example-org example-org/ /repo 'example-org/x;id' 'Example-Org/infra.tf'; do
  run git-clone REPO="$bad" SHA=$sha DEPTH=1
  rejects "rejects repo '$bad'" "bad repo"
done
run git-clone REPO=example-org/infra.tf SHA=$sha DEPTH=-1
rejects "rejects depth -1" "bad depth"

echo "github-status"
st() { run github-status GITHUB_API_URL=https://api.github.com REPO=other-org/app SHA=$sha CONTEXT=ci/app DESCRIPTION= "$@"; }
st STATE=pending WF_URL=https://workflows.example.com/workflows/ci/app-pr-x
ok "posts pending"
eq "body with link" "$(jq -c . "$work/body")" \
  '{"state":"pending","context":"ci/app","description":"running","target_url":"https://workflows.example.com/workflows/ci/app-pr-x"}'
logged "posts to the commit's statuses" "https://api.github.com/repos/other-org/app/statuses/$sha"
not_logged "token never in argv" "$token"
eq "token sent from a header file" "$(cat "$work/auth")" "Authorization: Bearer $token"
st STATE=Succeeded WF_URL=
eq "Succeeded -> success, no link when no UI url" "$(jq -c . "$work/body")" \
  '{"state":"success","context":"ci/app","description":"all checks passed"}'
st STATE=Succeeded WF_URL=/workflows/ci/app-pr-x
eq "no link when the UI base URL is empty" "$(jq -c . "$work/body")" \
  '{"state":"success","context":"ci/app","description":"all checks passed"}'
st STATE=Error WF_URL=
eq "Error -> failure" "$(jq -r .state "$work/body")" failure
st STATE=Failed WF_URL=
eq "Failed -> failure" "$(jq -r .state "$work/body")" failure
st STATE=Running WF_URL=
rejects "rejects unknown state" "bad state"
run github-status GITHUB_API_URL=https://api.github.com REPO=other-org/app SHA=$sha CONTEXT='ci"x' DESCRIPTION= STATE=pending WF_URL=
rejects "rejects context needing JSON escaping" "bad context"
st STATE=pending WF_URL='https://x/"}'
rejects "rejects odd workflow url" "bad workflow url"
st STATE=pending WF_URL= GITHUB_API_URL=https://ghe.example.com/api/v3/
logged "posts to a configured API, trailing slash trimmed" "https://ghe.example.com/api/v3/repos/other-org/app/statuses/$sha"
st STATE=pending WF_URL= GITHUB_API_URL=
logged "falls back to api.github.com when the key is missing" "https://api.github.com/repos/other-org/app/statuses/$sha"
st STATE=pending WF_URL= GITHUB_API_URL='https://x/$(id)'
rejects "rejects an API url with shell characters" "bad API url"
st STATE=pending WF_URL= TOKEN_FILE="$work/empty-token"
rejects "no token fails the step" "no GitHub token"
st STATE=pending WF_URL= FAKE_CURL_RC=22
rejects "rejected post fails the step" "status post failed"

echo "badge"
bd() { run badge REPO=example-org/infra.tf SHA=$sha FAKE_HEADS="$sha refs/heads/main" LABEL=checks FILE=checks.svg BRANCH=badges WF_NAME=wf-1 \
  GIT_USER_NAME=argo-gh-checks GIT_USER_EMAIL=argo-gh-checks@users.noreply.github.com "$@"; }
bd STATE=Succeeded
ok "pushes a badge"
if grep -q '>passing<' "$work/w/b/checks.svg"; then pass "svg says passing"; else fail "svg says passing"; fi
logged "force-pushes the badge branch" "git push -qf origin HEAD:refs/heads/badges"
logged "commits as the configured identity" "user.name=argo-gh-checks"
bd STATE=Failed FAKE_LSREMOTE_RC=0
logged "keeps an existing branch's files" "git checkout -q FETCH_HEAD -- ."
if grep -q '>failing<' "$work/w/b/checks.svg"; then pass "svg says failing"; else fail "svg says failing"; fi
bd STATE=Failed FAKE_LSREMOTE_RC=128
rejects "unreadable repo does not push" "can't read"
not_logged "no push after a read error" "git push"
bd STATE=Failed FAKE_HEADS="0000000000000000000000000000000000000000 refs/heads/main"
ok "superseded commit is not an error"
not_logged "superseded commit does not push" "git push"
bd STATE=Succeeded FAKE_HEADS_RC=128
rejects "unreadable heads do not push" "can't read"
bd STATE=Succeeded LABEL='a<b'
rejects "rejects label with markup" "bad label"
bd STATE=Succeeded FILE=../x.svg
rejects "rejects file path" "bad file"

echo "run-check"
quoted='test -z "$(printf "")" && printf "%s|" "a \"b\"" '"'c'"
b64() { printf '%s' "$1" | base64 | tr -d '\n'; }
run_check() {
  rm -rf "$work/w" "$work/run" "$work/log"; mkdir -p "$work/w/src"; echo hi > "$work/w/src/f"
  set +e
  out=$(cd "$work/w" && env -i PATH="$work/bin:$PATH" HOME="$work/tmp" WORK_DIR="$work/w" RUN_DIR="$work/run" \
    CHECK_NAME=t "$@" sh -c "$(cat "$work/run-check.sh")" 2>&1)
  rc=$?
  set -e
}
run_check COMMAND= COMMAND_B64="$(b64 "$quoted")" ENV_B64=
ok "base64 command runs"
eq "double quotes reach bash intact" "$(printf '%s' "$out" | tail -n 1)" 'a "b"|c|'
run_check COMMAND='echo plain' COMMAND_B64= ENV_B64=
eq "plain command fallback" "$(printf '%s' "$out" | tail -n 1)" plain
run_check COMMAND= COMMAND_B64='not base64!' ENV_B64=
rejects "rejects bad base64" "bad base64 command"
run_check COMMAND= COMMAND_B64= ENV_B64=
rejects "rejects empty command" "empty command"
run_check COMMAND= COMMAND_B64="$(b64 'echo "$A|$B"')" ENV_B64="$(b64 "$(printf 'A=x y\nB=$(id)')")"
eq "env exported verbatim, never evaluated" "$(printf '%s' "$out" | tail -n 1)" 'x y|$(id)'
run_check COMMAND= COMMAND_B64="$(b64 true)" ENV_B64="$(b64 'A B=1')"
rejects "rejects bad env name" "bad env name"
run_check COMMAND= COMMAND_B64="$(b64 'rm f && touch g && pwd')" ENV_B64=
if [ -f "$work/w/src/f" ] && [ ! -e "$work/w/src/g" ]; then pass "check works on its own copy"; else fail "check works on its own copy"; fi
eq "runs in RUN_DIR" "$(printf '%s' "$out" | tail -n 1)" "$work/run"
run_check COMMAND= COMMAND_B64="$(b64 'false; echo unreachable')" ENV_B64=
if [ "$rc" -ne 0 ] && [ "$(printf '%s' "$out" | tail -n 1)" != unreachable ]; then pass "bash -e stops at first failure"; else fail "bash -e stops at first failure" "$out"; fi

echo "after-success"
as() {
  rm -rf "$work/w" "$work/log"; mkdir -p "$work/w/src"
  set +e
  out=$(env -i PATH="$work/bin:$PATH" HOME="$work/tmp" LOG="$work/log" \
    ALLOWED_OWNERS="example-org other-org" TOKEN_FILE="$work/token" WORK_DIR="$work/w" \
    REPO=other-org/app SHA=$sha COMMAND= ENV_B64= "$@" sh -c "$(cat "$work/after-success.sh")" 2>&1)
  rc=$?
  set -e
  touch "$work/log"
}
as FAKE_HEAD=$sha COMMAND_B64="$(b64 'echo "$GIT_CONFIG_KEY_0 $SHA"')"
ok "runs after-success"
eq "push auth scoped to the owner, SHA set" "$(printf '%s' "$out" | tail -n 1)" "http.https://github.com/other-org/.extraHeader $sha"
as FAKE_HEAD=0000000000000000000000000000000000000000 COMMAND_B64="$(b64 true)"
rejects "refuses when HEAD is not the sha" "HEAD is not"
as FAKE_HEAD=$sha COMMAND_B64="$(b64 true)" TOKEN_FILE="$work/empty-token"
rejects "no token fails" "no GitHub token"
as FAKE_HEAD=$sha COMMAND_B64="$(b64 true)" REPO=evil-org/app
rejects "rejects a repo outside the allowlist" "bad repo"

finish
