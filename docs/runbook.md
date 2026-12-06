# Runbook

Commands assume the namespace `ci` and the default names in `values.yaml`.

## Install

1. Argo Workflows and Argo Events watch the namespace, and it has an
   EventBus.
2. Create the token Secret. The token needs repo read, commit status
   write, and contents write if you use `badge` or `afterSuccess`:

   ```sh
   kubectl -n ci create secret generic github-token --from-file=token=/dev/stdin
   ```

3. With `eventSource.create=true`, create the webhook secret too, never
   empty, and expose the Service `github-eventsource-svc` port 12000 at a
   public HTTPS URL.
4. `helm upgrade --install argo-gh-checks oci://ghcr.io/sudovinh/charts/argo-gh-checks --version 0.3.0 -n ci -f my-values.yaml`

With Kustomize, steps 1 to 3 are the same; then build an overlay like
`examples/kustomize/` and patch `allowedOwners` in the
`argo-gh-checks-config` ConfigMap. Where this runbook says "values", edit
that ConfigMap or your Sensor.

## Onboard a repo

1. Build a tools image with everything the checks need, runnable as uid
   1000 with `bash`, `base64` and `cp` (plus `git` and `tr` if the repo
   uses `afterSuccess`). See `examples/*/Dockerfile`.
2. Add an entry to `repos[]`. Run `make test` if you keep values in this
   repo, or `helm template` to see the Sensor.
3. In the repo: Settings, Webhooks, Add. Payload URL is the EventSource's
   public URL plus `eventSource.endpoint`, content type `application/json`,
   the shared secret, events "Pushes" and "Pull requests".
4. For a private repo, give the token's account read access (write for
   `badge` or `afterSuccess`).
5. Open a PR. The status `statusContext` should go `pending`, then
   `success` or `failure`.

## Verify a new install

`make e2e` checks items 1, 4, 5, 6, 7 and 8 on kind. On your own cluster, with your
storage class and Argo versions, check after the first install:

1. A check whose command contains double quotes, `$(...)` and single quotes
   (the `quotes` check in `tests/values/test.yaml`) prints exactly that
   command after `==>` in its pod log and passes.
2. The `timeout` and `memory` defaults apply to a check that sets neither:
   `kubectl get pod -o yaml` shows the memory limit, and the node's
   `timeout` matches.
3. A hand-submitted run with the same command runs it.
4. A push run with `afterSuccess` runs it once, after all checks, and a PR
   run does not.
5. `env` values appear in the check pod's environment.
6. The status links to the run when `workflowsUiBaseUrl` is set.
7. A PR from a fork starts no Workflow (Sensor logs show the filter drop).
8. A check running `test ! -e /var/run/secrets/kubernetes.io/serviceaccount`
   passes: code under test has no Kubernetes token.

## Run checks by hand

After an outage, or to re-run a commit. Take the whole Workflow from the
Sensor in the cluster, so image, checks, env and status context all match,
and set the sha. `checks-pr` is the PR trigger; `checks-push` also runs the
badge and after-success:

```sh
kubectl -n ci get sensor infra-checks -o yaml \
  | SHA=<full sha> yq '.spec.triggers[] | select(.template.name == "checks-pr")
      | .template.argoWorkflow.source.resource
      | (.spec.arguments.parameters[] | select(.name == "sha")).value = strenv(SHA)' \
  | kubectl -n ci create -f -
```

To build one from scratch instead:

```sh
argo submit -n ci --from workflowtemplate/repo-checks \
  -p repo=example-org/infra -p sha=<full sha> \
  -p image=registry.example.com/ci/infra-ci:1.0.0 \
  -p checks='[{"name":"lint","command":"make lint"}]' --wait
```

Add `-p clone_depth=0 -p after_success='scripts/release.sh patch'` to run a
release step, and `-p context=...` if the repo overrides the status context.

## Read the commands of a run

```sh
argo get -n ci <workflow> -o json | jq -r '.spec.arguments.parameters[] | select(.name == "checks") | .value' \
  | yq -p json '.[] | .name + ": " + .command'
```

## No status on a PR

1. Repo, Settings, Webhooks, Recent Deliveries: was it delivered, what
   response code? Redeliver if it failed.
2. EventSource pod logs: signature errors mean the secrets differ.
3. Sensor pod logs: was the event dropped by a filter? Check the repo name,
   the action, the branch, and whether the PR came from a fork.
4. `argo list -n ci`: did a Workflow start? If so, `argo logs` on its
   failed step. `status-pending` failing means the token.

## Rotate the GitHub token

Update the Secret's `token` key. Pods read it when they start, so nothing
needs a restart. Runs that failed meanwhile need a redeliver or a manual
run.

## Rotate the executor token

Delete the executor ServiceAccount and its Secret, then re-apply the chart
or base at once. A new account gets a new token; deleting only the Secret
may not. Runs in between fail: do it while idle.

```sh
kubectl -n ci delete serviceaccount argo-gh-checks-executor
kubectl -n ci delete secret argo-gh-checks-executor.service-account-token
```

## Upgrade to 0.3

Workflow pods stop mounting a Kubernetes token; Argo's own containers use a
new account, `argo-gh-checks-executor`, and its token Secret.

- Upgrade while no runs are in flight. A run started before the upgrade
  fails and can leave its commit `pending`; resubmit it.
- Kustomize does not prune: afterwards run
  `kubectl -n ci delete role,rolebinding argo-gh-checks-workflow`.
- Your own Workflows that ran as `argo-gh-checks-workflow` need
  `automountServiceAccountToken: false` and
  `executor.serviceAccountName: argo-gh-checks-executor`, or their own account.

## Update a tools image

Build and push a new tag, then change `image` in the repo's values and
upgrade the release. For the Go example, bump `ROD_VERSION` with the rod
version in the repo's `go.mod`, or the browser check downloads Chromium on
every run.

## Change a check

Edit the repo's `checks` in values and upgrade. Runs already started keep
the old list: it is a parameter of each Workflow.

## Release

1. Set the new version in `Chart.yaml` and in the pins (`make test` lists
   any it finds stale), then `make golden manifests`.
2. `make test e2e`, commit, push to main and wait for CI.
3. Tag that commit `v<version>` and push the tag. The `release` workflow
   publishes the chart to `oci://ghcr.io/sudovinh/charts` and opens a GitHub
   release. Until it finishes, the pins on main point at a version that does
   not exist, so tag right after the push.

A published version is never replaced. The workflow skips the push if the
version exists, so a fix means a new version, not a moved tag.

The package on ghcr took the repo's public visibility on its first push. If
the workflow ever warns that anonymous pulls fail, set the package to public
under its settings on GitHub.
