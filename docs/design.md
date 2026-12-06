# Design

## What it does

A GitHub webhook reaches an Argo Events EventSource, which checks the HMAC
signature. A per-repo Sensor filters the event and submits a Workflow from
the `repo-checks` WorkflowTemplate. The Workflow posts a `pending` commit
status, clones the commit, runs every configured check in parallel in one
tools image, and posts `success` or `failure` from an exit handler. Push
runs can also update a README badge and run one command after all checks
pass, such as tagging a release.

The chart came out of a homelab where it replaced GitHub Actions for two
private repos. One of them used about 2,300 Actions minutes a month: 6 jobs
per run, each billed as at least one minute, over about 380 runs. That is
now zero.

## Components

| Object | Role |
|---|---|
| `ci-lib` WorkflowTemplate | Shared steps: `git-clone`, `github-status`, `badge`. Callable from other workflows with `templateRef`. |
| `repo-checks` WorkflowTemplate | The pipeline. Parameters: `repo`, `sha`, `image`, `checks`, `context`, `badge`, `clone_depth`, `after_success`, `env`. |
| Sensor per `repos[]` entry | Filters, and the fixed config for that repo. Overwrites only `sha`. |
| `argo-gh-checks-config` ConfigMap | Owner allowlist, GitHub API URL, UI base URL and git identity, read by the step pods as env vars. |
| Sensor and workflow RBAC | Sensor: create Workflows, read WorkflowTemplates. Workflow pods: no API rights, and no token mounted for your commands. Argo's own containers: `workflowtaskresults` only, from a separate account. |
| EventSource (optional) | Off by default, since many clusters already run one. |

## Decisions

**Argo Events and Workflows instead of self-hosted Actions runners.** Runners
(for example Actions Runner Controller) keep `runs-on` as the only change and
keep the YAML in the repo. They also add a controller and a runner set per
repo or org, and on a personal account runners register per repo. The homelab
already ran Argo Workflows and Events for image builds, with the webhook URL,
HMAC check, clone step and bot token in place. Reusing them meant one new
WorkflowTemplate and one Sensor per repo.

**Merging the Actions jobs into one was rejected.** It would have cut the
minutes but kept the repo on the free allowance. The goal was zero.

**A personal access token instead of a GitHub App.** An App gives short-lived,
per-repo tokens and Check Runs with annotations. It also needs a key in the
cluster and a step that mints installation tokens. The homelab already had a
bot account and token for cloning, and commit statuses cover pass/fail. This
is the weakest part of the security model (see `threat-model.md`); an App is
the first thing to change if the token's reach matters to you.

**Check config lives in the Sensor, not in the repo.** An in-repo pipeline
file would let a PR change what runs. Here the Sensor fixes repo, image and
commands; the webhook supplies only the sha. A PR can still change what its
own commands do (a Makefile target, a test), but it cannot change which image
runs, add steps that see the token, or turn checks off. The cost: changing a
check means a deploy to the cluster, and a PR cannot test a new check before
merge.

**One tools image per repo instead of installing tools at runtime.** Each
check runs in an image that already has its tools, built once and pinned by
tag. Installing at runtime would make every run download toolchains and
browsers and depend on those downloads working. The cost is an image to
rebuild when a tool version moves.

**No cache.** Every run is cold: modules, npm packages and build output are
fetched and built again. A cold in-cluster run of the Go + Chromium example
took about 16 minutes (browser check 15.5, server 11), against 14.7 and 6.6
minutes on GitHub-hosted runners. Caching was left out until measured need;
see `limitations.md`.

## Inputs and trust

Only `sha` comes from the webhook. Every step reads its inputs as env vars
and checks them before use; nothing is spliced into shell text. `sha` must be
40 lowercase hex characters. `repo` must be `owner/name` with an owner in
the allowlist (`github.allowedOwners`, or `allowedOwners` in the ConfigMap). Status context and description are limited to
characters that need no JSON escaping, because the curl image has no jq and
the body is built with `printf`.

The token reaches git as an env-var `http.<url>.extraHeader` scoped to
`https://github.com/<owner>/`. It is not in argv, the remote URL or
`.git/config`. Check pods do not mount it. The after-success pod does, and
its command can read it from the environment, so only push triggers set it.

## Passing commands through Argo

Checks fan out with `withParam` over a JSON list. Argo substitutes
`{{item.command}}` into the step's JSON and escapes string values on the
way, then substitutes the input parameter again into the container env. A
double quote in a command came out in bash as a literal backslash-quote. The
homelab worked around it by banning double quotes in commands, which ruled
out `test -z "$(gofmt -l .)"`.

The fan-out step never passes `{{item.command}}` on. It reads the command
back out of the raw `checks` parameter with an expression and base64-encodes
it there (`sprig.b64enc(jsonpath(workflow.parameters.checks, ...))`). The raw
parameter has been through no substitution, and the base64 alphabet
(`A-Za-z0-9+/=`) has nothing a later one touches. The pod decodes it with
`base64 -d`, so the tools image needs only `sh`, `bash`, `base64` and `cp`,
which coreutils or busybox provide (the after-success step also uses `git`
and `tr`). The decoded command goes to `bash -ec`
as an argument, never into template text. Per-repo env and the after-success
command are encoded the same way.

Sensors and hand-submitted runs therefore pass commands as plain text, and
the Argo UI shows them as written. The lookup is by check name, so names
must be unique.

Rejected alternatives:

- Encode at render time in the chart. Only Helm can do that: a hand-written
  Sensor would need its commands base64-encoded by hand, and the Argo UI
  would show base64.
- Pass the whole list and an index, and parse JSON in the pod. Needs jq in
  every tools image.
- A ConfigMap per repo with one file per check. No escaping, but the
  Workflow would read config that can change mid-run, and hand-submitted runs
  could not pass their own checks.

The decoding is tested offline (`tests/scripts.sh`). The in-workflow
encoding needs a controller, so `make e2e` covers it on a kind cluster: a
command with double quotes, single quotes, `$(...)` and a backslash has to
pass there.

## Two packagings, one source

The Helm chart is the source. `manifests/` is the chart rendered with its
defaults, Sensors left out, and `make test` fails if the two differ. To make
that possible the settings a Kustomize user must change (owner allowlist, UI
URL, git identity) live in a ConfigMap the pods read, not in template text.

What Kustomize users give up: the chart validates values at render time and
generates each Sensor with anchored, regex-escaped filters. A hand-written
Sensor gets neither; `examples/kustomize/sensor.yaml` is chart output to
copy from. The base ships an empty allowlist, so an install that skips the
ConfigMap patch refuses every run instead of trusting every owner.

## What counts as the interface

Hand-written Sensors and other workflows depend on these, so changing one
is a breaking change: the `repo-checks` parameter names, and `sha` being
its second parameter (Sensors overwrite it by index); the `ci-lib` template
names and their inputs; the ConfigMap's keys; and the `repos[]` shape in
`values.yaml`. Everything else, including the step scripts, can change in
any release.

## Filters

argo-events string filters are `regexp.Match`, a substring match, so every
value is anchored, and repo and branch names go through `regexQuoteMeta`
(the `.` in `infra.tf` is literal). PR runs need action `opened`,
`synchronize` or `reopened`, and by default a head repo equal to the base
repo, so fork PRs do not run. Push runs need a listed branch and a non-zero
`after` (branch deletion sends zeros). Events missing a path, such as `ping`,
fail the filter. Each trigger names its one dependency in `conditions`, so a
PR event never waits for a push event.

## Storage and scheduling

One ReadWriteOnce volume per run holds the checkout. With a node-local
storage class that binds on first use, every pod of a run lands on the node
that ran the clone. Each check copies the checkout to pod-local `/tmp/src`
before it runs, because parallel checks shared one checkout in the homelab
and a web build wiped a file the Go build embedded.
