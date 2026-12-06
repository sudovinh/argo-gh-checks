#!/usr/bin/env bash
# End to end on a throwaway kind cluster: Argo Workflows, Argo Events, the
# chart, signed webhooks in, a full run out. Commit statuses go to a stub
# (tests/e2e/stub.yaml); the clone is real, anonymous, of a pinned commit of
# this repo. Needs docker, kind, kubectl, helm, jq, openssl, curl.
#
# A Sensor only sees events published after its consumers subscribe, and
# "pod Ready" comes before that. So each trigger is first primed by
# resending a delivery until it starts a Workflow. After that every
# delivery is seen, in order, which is what lets "this started nothing" be
# asserted: negatives go in between two deliveries that must run.
#   tests/e2e.sh          create the cluster, test, delete it
#   KEEP=1 tests/e2e.sh   leave the cluster for debugging
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

# Versions this was run against; the README's "tested on" line names them.
ARGO_WORKFLOWS=${ARGO_WORKFLOWS:-v4.1.6}
ARGO_EVENTS=${ARGO_EVENTS:-v1.9.11}
cluster=agc-e2e
ns=ci
repo=sudovinh/argo-gh-checks
sha=a276cd15cb34f3a43df32631ecd9dbab386c7a3d   # tag v0.1.1
secret=e2e-webhook-secret
port=12000

k() { kubectl --context "kind-$cluster" "$@"; }
cleanup() {
  rc=$?
  [ -z "${pf:-}" ] || kill "$pf" 2>/dev/null || true
  # The cluster is about to go: on failure, print what a reader needs first.
  if [ "$rc" -ne 0 ] || [ "$fails" -ne 0 ]; then
    {
      echo "--- diagnostics"
      k get pods -A
      k -n "$ns" get workflows,sensors,eventsources,eventbus
      k -n "$ns" get events --sort-by=.lastTimestamp | tail -30
      k -n "$ns" logs -l sensor-name=e2e-checks --tail=40 --prefix
      k -n "$ns" logs -l eventsource-name=github --tail=40 --prefix
      k -n argo-events logs deploy/controller-manager --tail=20
      k -n "$ns" logs deploy/github-stub --tail=40
    } >&2 2>&1 || true
  fi
  [ -n "${KEEP:-}" ] || kind delete cluster --name "$cluster" >/dev/null 2>&1 || true
}
trap cleanup EXIT
work=$(mktemp -d)

echo "cluster"
kind delete cluster --name "$cluster" >/dev/null 2>&1 || true
kind create cluster -q --name "$cluster" --wait 120s
k create namespace argo >/dev/null
k create namespace argo-events >/dev/null
k create namespace "$ns" >/dev/null
k apply -n argo --server-side -f "https://github.com/argoproj/argo-workflows/releases/download/$ARGO_WORKFLOWS/install.yaml" >/dev/null
k apply -f "https://github.com/argoproj/argo-events/releases/download/$ARGO_EVENTS/install.yaml" >/dev/null
k -n argo rollout status deploy/workflow-controller --timeout=300s >/dev/null
k -n argo-events rollout status deploy/controller-manager --timeout=300s >/dev/null
k apply -n "$ns" -f "$root/tests/e2e/eventbus.yaml" >/dev/null
pass "Argo Workflows $ARGO_WORKFLOWS and Argo Events $ARGO_EVENTS installed"

echo "install"
k -n "$ns" create secret generic github-token --from-literal=token=not-a-real-token >/dev/null
k -n "$ns" create secret generic github-webhook --from-literal=secret="$secret" >/dev/null
k -n "$ns" apply -f "$root/tests/e2e/stub.yaml" >/dev/null
helm --kube-context "kind-$cluster" install agc "$chart" -n "$ns" -f "$root/tests/e2e/values.yaml" >/dev/null
k -n "$ns" rollout status deploy/github-stub --timeout=300s >/dev/null
# wait_pods <label selector>: the controllers create these a moment later.
wait_pods() {
  local i
  for i in $(seq 1 60); do
    [ -n "$(k -n "$ns" get pods -l "$1" -o name)" ] && break
    sleep 5
  done
  k -n "$ns" wait pod -l "$1" --for=condition=Ready --timeout=300s >/dev/null
}
wait_pods eventsource-name=github
wait_pods sensor-name=e2e-checks
pass "chart installed; EventSource and Sensor running"

# A Ready EventSource pod may not be listening yet, and kubectl port-forward
# exits on the first refused connection: restart it until a request lands.
pf=""
up=""
for _ in $(seq 1 30); do
  if [ -z "$pf" ] || ! kill -0 "$pf" 2>/dev/null; then
    k -n "$ns" port-forward svc/github-eventsource-svc "$port:$port" >>"$work/pf.log" 2>&1 &
    pf=$!
    sleep 2
  fi
  if curl -s -o /dev/null "http://127.0.0.1:$port/"; then up=1; break; fi
  sleep 1
done
[ -n "$up" ] || { cat "$work/pf.log" >&2; echo "port-forward to the EventSource never came up" >&2; exit 1; }

# deliver <event> <json> [signing secret]: POST as GitHub would; prints the HTTP code.
deliver() {
  local sig
  sig=$(printf '%s' "$2" | openssl dgst -sha256 -hmac "${3:-$secret}" | sed 's/^.* //')
  curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$port/github" \
    -H 'Content-Type: application/json' -H "X-GitHub-Event: $1" \
    -H "X-GitHub-Delivery: $(date +%s)-$RANDOM" -H "X-Hub-Signature-256: sha256=$sig" -d "$2" || true
}
push() { printf '{"ref":"%s","after":"%s","repository":{"full_name":"%s"}}' "$1" "$2" "$3"; }
pr() { printf '{"action":"%s","pull_request":{"head":{"sha":"%s","repo":{"full_name":"%s"}}},"repository":{"full_name":"%s"}}' "$1" "$sha" "$2" "$repo"; }
good_push=$(push refs/heads/main "$sha" "$repo")
good_pr=$(pr opened "$repo")
# count <generateName prefix>: Workflows started by one trigger.
count() { k -n "$ns" get workflows -o json | jq --arg p "$1" '[.items[] | select(.metadata.name | startswith($p))] | length'; }
# wait_count <prefix> <n>: until that trigger has started n Workflows.
wait_count() {
  local i
  for i in $(seq 1 30); do [ "$(count "$1")" -ge "$2" ] && return 0; sleep 2; done
  return 1
}
# prime <prefix> <event> <json>: resend until the trigger's consumer is live.
prime() {
  local i
  for i in $(seq 1 12); do
    deliver "$2" "$3" >/dev/null
    wait_count "$1" 1 && return 0
  done
  return 1
}

echo "triggers come up"
if prime e2e-pr- pull_request "$good_pr"; then pass "a PR delivery starts a Workflow"; else fail "a PR delivery starts a Workflow"; exit 1; fi
if prime e2e-push- push "$good_push"; then pass "a push delivery starts a Workflow"; else fail "a push delivery starts a Workflow"; exit 1; fi
sleep 5   # let a second primed delivery land before taking the baseline
prs=$(count e2e-pr-); pushes=$(count e2e-push-)
wf=$(k -n "$ns" get workflows --sort-by=.metadata.creationTimestamp -o json | jq -r '[.items[] | select(.metadata.name | startswith("e2e-pr-"))][0].metadata.name')
eq "the Workflow carries the event's sha" \
  "$(k -n "$ns" get workflow "$wf" -o json | jq -r '.spec.arguments.parameters[] | select(.name == "sha") | .value')" "$sha"

echo "deliveries that must not run"
eq "bad signature is rejected" "$(deliver push "$good_push" wrong-secret)" 400
eq "fork PR is received" "$(deliver pull_request "$(pr opened stranger/argo-gh-checks)")" 200
eq "PR close is received" "$(deliver pull_request "$(pr closed "$repo")")" 200
eq "feature-branch push is received" "$(deliver push "$(push refs/heads/feature "$sha" "$repo")")" 200
eq "branch deletion is received" "$(deliver push "$(push refs/heads/main 0000000000000000000000000000000000000000 "$repo")")" 200
eq "another repo's push is received" "$(deliver push "$(push refs/heads/main "$sha" "sudovinh/argo-gh-checks-old")")" 200
# Each trigger handles its events in order, so once these two have started
# their Workflows the ones above have been seen and dropped.
eq "a PR open after them is received" "$(deliver pull_request "$good_pr")" 200
eq "a push to main after them is received" "$(deliver push "$good_push")" 200
wait_count e2e-pr- $((prs + 1)) || true
wait_count e2e-push- $((pushes + 1)) || true
sleep 5
eq "fork PR and PR close started nothing" "$(count e2e-pr-)" "$((prs + 1))"
eq "bad signature, other branch, deletion and other repo started nothing" "$(count e2e-push-)" "$((pushes + 1))"

# wait_phase <workflow>: prints its final phase.
wait_phase() {
  local phase=""
  for _ in $(seq 1 120); do
    phase=$(k -n "$ns" get workflow "$1" -o jsonpath='{.status.phase}')
    case "$phase" in Succeeded|Failed|Error) break;; esac
    sleep 5
  done
  echo "$phase"
}
# show <workflow>: its steps and pod logs, for a failed assertion.
show() {
  k -n "$ns" get workflow "$1" -o json | jq -r '.status.message // "", (.status.nodes // {} | to_entries[] | .value | select(.type == "Pod") | [.displayName, .phase, (.message // "")] | @tsv)' >&2
  k -n "$ns" logs -l "workflows.argoproj.io/workflow=$1" -c main --tail=20 --prefix >&2 || true
}
# statuses <workflow>: "state" of each status the stub got for it, in order.
statuses() {
  k -n "$ns" logs deploy/github-stub | grep '^STATUS' | grep -F "/workflows/$ns/$1\"" | cut -d' ' -f4- | jq -r .state | tr '\n' ' ' || true
}

echo "a run that passes"
phase=$(wait_phase "$wf")
[ "$phase" = Succeeded ] || show "$wf"
eq "the run succeeds" "$phase" Succeeded
nodes=$(k -n "$ns" get workflow "$wf" -o json | jq -r '.status.nodes | to_entries[] | .value | select(.type == "Pod") | (.templateName // .templateRef.template) + ":" + .phase' | sort | uniq -c | tr -s ' ' | tr '\n' ';')
eq "all three checks ran as pods and passed" "$(printf '%s' "$nodes" | grep -o '3 check:Succeeded' || true)" "3 check:Succeeded"
eq "a PR run has no badge or after-success step" "$(printf '%s' "$nodes" | grep -oE 'badge|after-success' || true)" ""
eq "pending then success were posted" "$(statuses "$wf")" "pending success "
line=$(k -n "$ns" logs deploy/github-stub | grep '^STATUS' | grep -F "/workflows/$ns/$wf\"" | tail -1)
eq "to the commit's statuses, with the token" "$(printf '%s' "$line" | cut -d' ' -f2-3)" "/repos/$repo/statuses/$sha token-ok"
eq "the status names the context and links to the run" \
  "$(printf '%s' "$line" | cut -d' ' -f4- | jq -r '[.context, .target_url] | join(" ")')" \
  "argo-gh-checks https://workflows.example.com/workflows/$ns/$wf"

echo "a push run"
pwf=$(k -n "$ns" get workflows --sort-by=.metadata.creationTimestamp -o json | jq -r '[.items[] | select(.metadata.name | startswith("e2e-push-"))][0].metadata.name')
phase=$(wait_phase "$pwf")
[ "$phase" = Succeeded ] || show "$pwf"
eq "the push run succeeds" "$phase" Succeeded
nodes=$(k -n "$ns" get workflow "$pwf" -o json | jq -r '.status.nodes | to_entries[] | .value | select(.type == "Pod") | (.templateName // .templateRef.template) + ":" + .phase' | sort | uniq -c | tr -s ' ' | tr '\n' ';')
eq "the push run carries the event's sha" \
  "$(k -n "$ns" get workflow "$pwf" -o json | jq -r '.spec.arguments.parameters[] | select(.name == "sha") | .value')" "$sha"
# Its command checks HEAD against $SHA and that no Kubernetes token is mounted.
eq "after-success ran once and its command passed" "$(printf '%s' "$nodes" | grep -o '1 after-success:Succeeded' || true)" "1 after-success:Succeeded"
# The token is not real, so the badge step cannot read the repo and fails;
# the run above succeeded all the same.
eq "the badge step ran" "$(printf '%s' "$nodes" | grep -oE '1 badge:(Succeeded|Failed)' | cut -d: -f1 || true)" "1 badge"
eq "pending then success were posted" "$(statuses "$pwf")" "pending success "

eq "the pod account may not write task results" \
  "$(k auth can-i create workflowtaskresults.argoproj.io -n "$ns" --as "system:serviceaccount:$ns:argo-gh-checks-workflow" 2>/dev/null || true)" "no"
eq "the executor account may" \
  "$(k auth can-i create workflowtaskresults.argoproj.io -n "$ns" --as "system:serviceaccount:$ns:argo-gh-checks-executor" 2>/dev/null || true)" "yes"

echo "the Kustomize base alone"
k create namespace kz >/dev/null
k -n kz create secret generic github-token --from-literal=token=not-a-real-token >/dev/null
k apply -k "$root/tests/e2e/kustomize" >/dev/null
kwf=$(k -n kz create -o jsonpath='{.metadata.name}' -f - <<YAML
apiVersion: argoproj.io/v1alpha1
kind: Workflow
metadata:
  generateName: kz-
spec:
  workflowTemplateRef:
    name: repo-checks
  arguments:
    parameters:
      - {name: repo, value: $repo}
      - {name: sha, value: $sha}
      - {name: image, value: "buildpack-deps:bookworm-scm"}
      - name: checks
        value: '[{"name":"files","command":"test -f README.md"}]'
YAML
)
phase=""
for _ in $(seq 1 120); do
  phase=$(k -n kz get workflow "$kwf" -o jsonpath='{.status.phase}')
  case "$phase" in Succeeded|Failed|Error) break;; esac
  sleep 5
done
[ "$phase" = Succeeded ] || k -n kz get workflow "$kwf" -o json | jq -r '.status.message // "", (.status.nodes // {} | to_entries[] | .value | [.displayName, .phase, (.message // "")] | @tsv)' >&2
eq "a Workflow from the base's repo-checks succeeds" "$phase" Succeeded
eq "and posts pending then success" \
  "$(k -n "$ns" logs deploy/github-stub | grep '^STATUS' | grep -F "/workflows/kz/$kwf\"" | cut -d' ' -f4- | jq -r .state | tr '\n' ' ' || true)" "pending success "

echo "a run that fails"
# The same Workflow the Sensor submits, with one check that fails.
bad=$(k -n "$ns" get sensor e2e-checks -o json \
  | jq --arg sha "$sha" '.spec.triggers[] | select(.template.name == "checks-pr") | .template.argoWorkflow.source.resource
      | .metadata.generateName = "e2e-fail-"
      | (.spec.arguments.parameters[] | select(.name == "sha")).value = $sha
      | (.spec.arguments.parameters[] | select(.name == "checks")).value = "[{\"name\":\"boom\",\"command\":\"echo \\\"about to fail\\\"; exit 3\"}]"' \
  | k -n "$ns" create -f - -o jsonpath='{.metadata.name}')
phase=$(wait_phase "$bad")
[ "$phase" = Failed ] || show "$bad"
eq "a failing check fails the run" "$phase" Failed
eq "pending then failure were posted" "$(statuses "$bad")" "pending failure "
finish
