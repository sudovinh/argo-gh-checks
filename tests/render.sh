#!/usr/bin/env bash
# Assertions on `helm template` output: parameter wiring, commands surviving
# the encoding, per-trigger options, allowlist, and values the chart must
# refuse.
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
values="$root/tests/values/test.yaml"
out="$work/out.yaml"
render "$values" > "$out"

wt() { yq -N "select(.kind == \"WorkflowTemplate\" and .metadata.name == \"$1\")" "$out"; }
sensor() { yq -N "select(.kind == \"Sensor\" and .metadata.name == \"$1\")" "$out"; }
# param <sensor> <trigger> <name>: value of a Workflow parameter.
param() { sensor "$1" | yq -N ".spec.triggers[] | select(.template.name == \"$2\") | .template.argoWorkflow.source.resource.spec.arguments.parameters[] | select(.name == \"$3\") | .value"; }

echo "objects"
eq "one Sensor per repo" "$(yq -N 'select(.kind == "Sensor") | .metadata.name' "$out" | sort | tr '\n' ' ')" \
  "app-checks example-org-infra-tf-checks example-org-push-only-checks "
eq "no EventSource by default" "$(yq -N 'select(.kind == "EventSource") | .metadata.name' "$out")" ""
eq "everything in the release namespace" "$(yq -N '.metadata.namespace' "$out" | sort -u)" "ci"
eq "triggers retry a failed submit" "$(yq -N 'select(.kind == "Sensor") | .spec.triggers[].retryStrategy.steps' "$out" | sort -u)" "3"
eq "commands are not HTML-escaped in the Sensor" "$(grep -c 'u0026' "$out" || true)" "0"
eq "sensor RBAC submits workflows only" \
  "$(yq -N 'select(.kind == "Role" and .metadata.name == "argo-gh-checks-sensor") | .rules[0].verbs | join(",")' "$out")" "create,get,list"

echo "wiring"
for s in example-org-infra-tf-checks app-checks example-org-push-only-checks; do
  for t in $(sensor "$s" | yq -N '.spec.triggers[].template.name'); do
    kind=${t#checks-}
    eq "$s $t: condition is its own dependency" \
      "$(sensor "$s" | yq -N ".spec.triggers[] | select(.template.name == \"$t\") | .template.conditions")" "$kind"
    eq "$s $t: only parameter 1 comes from the event" \
      "$(sensor "$s" | yq -N "[.spec.triggers[] | select(.template.name == \"$t\") | .template.argoWorkflow.parameters[].dest] | join(\",\")")" \
      "spec.arguments.parameters.1.value"
    eq "$s $t: parameter 1 is sha" \
      "$(sensor "$s" | yq -N ".spec.triggers[] | select(.template.name == \"$t\") | .template.argoWorkflow.source.resource.spec.arguments.parameters[1].name")" sha
    want=body.after; [ "$kind" = pr ] && want=body.pull_request.head.sha
    eq "$s $t: sha from $want" \
      "$(sensor "$s" | yq -N ".spec.triggers[] | select(.template.name == \"$t\") | .template.argoWorkflow.parameters[0].src.dataKey")" "$want"
  done
done
# Workflow parameters the Sensor sets must exist in the template, in any order.
eq "Sensor parameters match the template's" \
  "$(sensor app-checks | yq -N '[.spec.triggers[0].template.argoWorkflow.source.resource.spec.arguments.parameters[].name] | sort | join(",")')" \
  "$(wt repo-checks | yq '[.spec.arguments.parameters[].name] | sort | join(",")')"

echo "commands"
for i in 0 1 2; do
  repo=$(yq -N ".repos[$i].repo" "$values")
  s=$(yq -N 'select(.kind == "Sensor") | select(.spec.triggers[0].template.argoWorkflow.source.resource.spec.arguments.parameters[0].value == "'"$repo"'") | .metadata.name' "$out")
  t=$(sensor "$s" | yq -N '.spec.triggers[0].template.name')
  eq "$repo: commands reach the Workflow byte for byte" \
    "$(param "$s" "$t" checks | yq -N -p json '.[].command')" \
    "$(yq -N ".repos[$i].checks[].command" "$values")"
done
eq "checks list carries timeout and memory when set" \
  "$(param example-org-infra-tf-checks checks-pr checks | yq -N -p json -o json -I0 '.[1] | del(.command)')" \
  '{"memory":"2Gi","name":"quotes","timeout":"20m"}'
eq "template defaults come from checkDefaults" \
  "$(yq -N 'select(.metadata.name == "repo-checks") | .spec.templates[0].steps[2][0].arguments.parameters[] | select(.name == "timeout") | .value' "$out")" \
  "{{=item.timeout ?? '15m'}}"

echo "per-trigger options"
eq "badge off on PRs" "$(param example-org-infra-tf-checks checks-pr badge)" "false"
eq "badge on for pushes" "$(param example-org-infra-tf-checks checks-push badge)" "true"
eq "afterSuccess not on PRs" "$(param app-checks checks-pr after_success)" ""
eq "afterSuccess on pushes" "$(param app-checks checks-push after_success)" 'scripts/release.sh "patch"'
eq "PR clone depth" "$(param app-checks checks-pr clone_depth)" "1"
eq "afterSuccess clone depth on pushes" "$(param app-checks checks-push clone_depth)" "0"
eq "context override" "$(param app-checks checks-pr context)" "ci/app"
eq "context default" "$(param example-org-infra-tf-checks checks-pr context)" "argo-gh-checks"
eq "repo env travels as NAME=value lines" "$(param example-org-infra-tf-checks checks-pr env)" "TF_DATA_DIR=/tmp/tf-data"
eq "commands are encoded in the workflow, from the raw parameter" \
  "$(wt repo-checks | yq '.spec.templates[0].steps[2][0].arguments.parameters[] | select(.name == "command_b64") | .value')" \
  "{{=sprig.b64enc(jsonpath(workflow.parameters.checks, '\$[?(@.name==\"' + item.name + '\")].command')[0])}}"
eq "no step splices an item command into a pod" "$(grep -c 'item\.command}}' "$out" || true)" "0"
eq "push-only repo has no PR trigger" "$(sensor example-org-push-only-checks | yq -N '[.spec.triggers[].template.name] | join(",")')" "checks-push"
eq "status links to the UI" \
  "$(yq -N 'select(.metadata.name == "ci-lib") | .spec.templates[] | select(.name == "github-status") | .container.env[] | select(.name == "WF_URL") | .value' "$out")" \
  '$(UI_BASE_URL)/workflows/{{workflow.namespace}}/{{workflow.name}}'
eq "UI base URL in the ConfigMap, trailing slash trimmed" \
  "$(yq -N 'select(.kind == "ConfigMap") | .data.workflowsUiBaseUrl' "$out")" "https://workflows.example.com"

echo "token exposure"
eq "check pods mount no token" \
  "$(wt repo-checks | yq '.spec.templates[] | select(.name == "check") | [.container.volumeMounts[].name] | join(",")')" "work"
eq "check pods mount the checkout read-only" \
  "$(yq -N 'select(.metadata.name == "repo-checks") | .spec.templates[] | select(.name == "check") | .container.volumeMounts[0].readOnly' "$out")" "true"

echo "run always ends"
eq "exit handler is wired" "$(wt repo-checks | yq '.spec.onExit')" "exit-handler"
eq "exit handler posts the run's status first" \
  "$(wt repo-checks | yq '.spec.templates[] | select(.name == "exit-handler") | .steps[0][0] | .name + " " + (.arguments.parameters[] | select(.name == "state") | .value)')" \
  "status {{workflow.status}}"
eq "every built-in step has its own deadline" "$(wt ci-lib | yq '[.spec.templates[].activeDeadlineSeconds] | join(",")')" "600,600,600"
eq "status posts are retried" "$(wt ci-lib | yq '.spec.templates[] | select(.name == "github-status") | .retryStrategy.limit')" "2"
eq "after-success holds a per-repo lock" \
  "$(wt repo-checks | yq '.spec.templates[] | select(.name == "after-success") | .synchronization.mutexes | length')" "1"

echo "pod security"
eq "no container may escalate" \
  "$(yq -N 'select(.kind == "WorkflowTemplate") | .spec.templates[] | select(has("container")) | .container.securityContext.allowPrivilegeEscalation' "$out" | sort -u)" "false"
eq "every container drops all capabilities" \
  "$(yq -N 'select(.kind == "WorkflowTemplate") | .spec.templates[] | select(has("container")) | .container.securityContext.capabilities.drop | join(",")' "$out" | sort -u)" "ALL"
eq "the volume is writable by the run's group" "$(wt repo-checks | yq '.spec.securityContext.fsGroup')" "1000"

eq "repo-checks turns token automount off" "$(wt repo-checks | yq '.spec.automountServiceAccountToken')" "false"
eq "Argo's containers use the executor account" "$(wt repo-checks | yq '.spec.executor.serviceAccountName')" "argo-gh-checks-executor"
eq "no template overrides the account, automount or executor" \
  "$(yq -N 'select(.kind == "WorkflowTemplate") | .spec.templates[] | select(has("serviceAccountName") or has("automountServiceAccountToken") or has("executor")) | .name' "$out")" ""
eq "only the executor and Sensor accounts are bound to a Role" \
  "$(yq -N 'select(.kind == "RoleBinding") | .subjects[].name' "$out" | sort | tr '\n' ' ')" "argo-gh-checks-executor argo-gh-checks-sensor "
eq "the executor may only write task results" \
  "$(yq -N 'select(.kind == "Role" and .metadata.name == "argo-gh-checks-executor") | .rules | map(.resources[] + ":" + (.verbs | join("+"))) | join(",")' "$out")" "workflowtaskresults:create+patch"
eq "its token Secret is named as Argo looks it up" \
  "$(yq -N 'select(.kind == "Secret") | .metadata.name + " " + .type + " " + .metadata.annotations."kubernetes.io/service-account.name"' "$out")" \
  "argo-gh-checks-executor.service-account-token kubernetes.io/service-account-token argo-gh-checks-executor"

noexec=$(helm template t "$chart" -n ci -f "$values" --set workflow.executorServiceAccount.create=false --set workflow.executorServiceAccount.name=mine)
eq "create=false ships no executor account, Secret or Role" \
  "$(printf '%s' "$noexec" | yq -N 'select(.kind == "Secret" or (.metadata.name | test("executor|mine"))) | .kind' | tr '\n' ' ')" ""
eq "and repo-checks names the given account" \
  "$(printf '%s' "$noexec" | yq -N 'select(.metadata.name == "repo-checks") | .spec.executor.serviceAccountName')" "mine"

echo "eventsource"
es=$(helm template t "$chart" -n ci -f "$values" --set eventSource.create=true --set eventSource.url=https://hooks.example.com | yq -N 'select(.kind == "EventSource")')
eq "EventSource lists the allowed owners" "$(printf '%s' "$es" | yq -N '[.spec.github.github.repositories[].owner] | join(",")')" "example-org,other-org"
eq "EventSource takes push and pull_request" "$(printf '%s' "$es" | yq -N '.spec.github.github.events | join(",")')" "push,pull_request"

echo "default owners"
eq "owners default to the repos' owners" \
  "$(helm template t "$chart" --set 'repos[0].repo=a-org/x,repos[0].image=i,repos[0].checks[0].name=c,repos[0].checks[0].command=true' \
     | yq -N 'select(.kind == "ConfigMap") | .data.allowedOwners')" "a-org"

echo "refused values"
# refuses <label> <message substring> <--set args...>
refuses() {
  local label="$1" msg="$2"; shift 2
  local err
  if err=$(helm template t "$chart" -f "$values" "$@" 2>&1 >/dev/null); then
    fail "$label" "rendered without error"
  elif printf '%s' "$err" | grep -qF -- "$msg"; then
    pass "$label"
  else
    fail "$label" "$err"
  fi
}
refuses "repo owner outside the allowlist" "not in github.allowedOwners" --set 'repos[0].repo=evil-org/x'
refuses "repo with a path" "want owner/name" --set 'repos[0].repo=example-org/a/b'
refuses "empty allowlist and no repos" "set github.allowedOwners" --set 'repos=null' --set 'github.allowedOwners=null'
refuses "check name with spaces" "lowercase, digits and -" --set 'repos[0].checks[0].name=bad name'
refuses "duplicate check names" "used twice" --set 'repos[0].checks[1].name=fmt'
refuses "bad timeout" "timeout: e.g." --set 'repos[0].checks[0].timeout=soon'
refuses "bad memory" "memory: e.g." --set 'repos[0].checks[0].memory=lots'
refuses "missing command" "command is required" --set 'repos[0].checks[0].command='
refuses "missing image" "image is required" --set 'repos[0].image='
refuses "badge without push branches" "list pushBranches" --set 'repos[0].events.pushBranches=null'
refuses "no events at all" "enable pullRequest or list pushBranches" --set 'repos[0].events.pullRequest=false' --set 'repos[0].events.pushBranches=null' --set 'repos[0].badge=false'
refuses "branch with regex metacharacters" "bad branch" --set 'repos[1].events.pushBranches[0]=ma*n'
refuses "context needing JSON escaping" "context: use" --set 'repos[1].context=a"b'
refuses "UI url with a quote" "workflowsUiBaseUrl" --set 'workflowsUiBaseUrl=https://x/"'
refuses "reserved env name" "set by the chart" --set 'repos[0].env[0].name=COMMAND_B64'
refuses "duplicate Sensor names" "used twice" --set 'repos[2].name=app'
refuses "negative clone depth" "cloneDepth must be" --set 'repos[1].afterSuccess.cloneDepth=-1'
refuses "plain-http API url" "clear text" --set 'github.apiUrl=http://api.example.com'
refuses "API url with a quote" "github.apiUrl" --set 'github.apiUrl=https://x/"'
refuses "badge branch that is also a push branch" "is the badge branch" --set badge.branch=main
refuses "badge file with a path" "badge.file" --set badge.file=../x.svg
refuses "mistyped repo key" 'unknown key "afterSucess"' --set 'repos[0].afterSucess.command=x'
refuses "mistyped events key" 'unknown key "pushbranches"' --set 'repos[0].events.pushbranches[0]=main'
refuses "mistyped check key" 'unknown key "timout"' --set 'repos[0].checks[0].timout=5m'
refuses "numeric env value" "quoted string" --set 'repos[0].env[0].value=420'
refuses "env value with a line break" "line break" --set-json 'repos[0].env=[{"name":"A","value":"a\nB=c"}]'
refuses "env without a value" "quoted string" --set 'repos[0].env[0].value=null'
refuses "mistyped top-level key" "workflowUiBaseUrl" --set workflowUiBaseUrl=https://x
refuses "mistyped nested key" "apiURL" --set github.apiURL=https://x
refuses "string where a number goes" "stepDeadlineSeconds" --set-string workflow.stepDeadlineSeconds=ten
refuses "mistyped resources key" "limts" --set workflow.checkResources.limts.memory=1Gi
refuses "one account for pods and executor" "must differ" --set workflow.executorServiceAccount.name=argo-gh-checks-workflow
refuses "empty executor account name" "executorServiceAccount" --set workflow.executorServiceAccount.name=
refuses "EventSource without a secret" "webhookSecret.name is required" --set eventSource.create=true --set eventSource.webhookSecret.name=

echo "schema"
# A key dropped from values.yaml but left in the schema would go on being
# accepted. `global` and `enabled` are for parent charts; repos[] is checked
# in _helpers.tpl.
schema_keys=$(jq -r '[paths(objects) | select(.[-2]? == "properties") | map(select(. != "properties")) | join(".")] | sort | .[]' "$chart/values.schema.json" \
  | grep -vE '^(global|enabled)$|\.(requests|limits)$')
values_keys=$(yq -o json "$chart/values.yaml" | jq -r '[paths | select(all(type == "string")) | join(".")] | sort | .[]' \
  | grep -vE '\.(requests|limits)(\.|$)')
eq "schema and values.yaml list the same keys" "$schema_keys" "$values_keys"

finish
