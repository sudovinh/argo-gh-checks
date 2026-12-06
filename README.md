# argo-gh-checks

I ran out of free GitHub Actions minutes on my private repos. My homelab
cluster already ran Argo Workflows and Argo Events for image builds, so I
moved the checks there instead of paying for minutes or adding self-hosted
runners. One repo went from about 2,300 Actions minutes a month to zero.
This is that setup, cleaned up so someone else can install it, with the
trade-offs, threat model and failure modes written down.

Runs GitHub PR and push checks on Argo Workflows, started by Argo Events,
with results posted as commit statuses. No CI runners. Installs as a Helm
chart or a Kustomize base; both ship the same objects.

## Requirements

- Argo Workflows watching the install namespace. CI runs the end-to-end
  test on 4.1.6. The fan-out expression and `synchronization.mutexes` need
  a recent release: going by the upstream source, 3.6.14, 3.7.5 or 4.0 at
  least. Older versions are untested. The controller must be able to read
  ServiceAccounts in the namespace; the stock install can.
- Argo Events (CI runs 1.9.11) with a JetStream EventBus in that namespace,
  and a GitHub EventSource (the chart can create one). The older NATS
  Streaming bus rejects a Sensor with two dependencies on one event.
- A webhook endpoint GitHub can reach over HTTPS.
- A GitHub token in a Secret, and one tools image per repo with `bash`,
  `base64`, `cp` and the repo's tools, runnable as uid 1000. An image used
  for `afterSuccess` also needs `git` and `tr`.

## Flow

```mermaid
flowchart LR
  gh[GitHub repo] -- "push / pull_request webhook (HMAC)" --> es[EventSource]
  es --> bus[(EventBus)]
  bus --> sensor["Sensor per repo<br/>anchored filters"]
  sensor -- "submit, sha only" --> wf[repo-checks Workflow]
  wf --> pending[status: pending]
  pending --> clone[git-clone at sha]
  clone --> c1[check 1]
  clone --> c2[check 2]
  clone --> cn[check n]
  c1 & c2 & cn --> after["after-success<br/>(push runs, optional)"]
  after --> exit["exit handler:<br/>status success/failure, badge"]
  exit -- commit status --> gh
```

## Quickstart

```sh
kubectl create namespace ci
kubectl -n ci create secret generic github-token --from-file=token=/dev/stdin  # paste, then Ctrl-D
cat > my-values.yaml <<'EOF'
workflowsUiBaseUrl: https://workflows.example.com
repos:
  - repo: example-org/app
    image: registry.example.com/ci/app-ci:1.0.0
    checks:
      - name: lint
        command: make lint
      - name: test
        command: make test
        timeout: 20m
        memory: 2Gi
EOF
helm upgrade --install argo-gh-checks oci://ghcr.io/sudovinh/charts/argo-gh-checks --version 0.3.0 \
  -n ci -f my-values.yaml
```

The `oci://` URL needs Helm 3.8 or later. From a clone checked out at the
tag, `charts/argo-gh-checks` in its place installs the same chart.

The Sensors listen to an EventSource named `github`. If the cluster has
none, add `eventSource.create: true` and a webhook secret
(`docs/runbook.md`, "Install"). Then add a webhook to the repo with push and
pull request events (`docs/runbook.md`, "Onboard a repo"). Every value is documented in
[`values.yaml`](charts/argo-gh-checks/values.yaml); a mistyped key fails the
install (`values.schema.json`, and the chart's own checks for `repos[]`).

### With Kustomize

`manifests/` is the chart rendered with its defaults, minus the Sensors.
Point a kustomization at it, patch your settings into the
`argo-gh-checks-config` ConfigMap, and add one Sensor per repo, copied from
[`examples/kustomize/`](examples/kustomize/):

```yaml
namespace: ci
resources:
  - github.com/sudovinh/argo-gh-checks//manifests?ref=v0.3.0
  - sensor.yaml
patches:
  - target: {kind: ConfigMap, name: argo-gh-checks-config}
    patch: |-
      - op: replace
        path: /data/allowedOwners
        value: example-org
```

The chart validates its values and writes the Sensor filters for you. With
Kustomize the Sensor is yours: keep its filters anchored and its repo name
regex-escaped, as the example does (`docs/threat-model.md`).

## Tests

`flox activate -- make test` brings its own tools ([Flox](https://flox.dev),
pinned in `.flox/env/manifest.lock`; CI runs the same environment). Without
Flox, `make test` needs helm (3 or 4; CI runs 4), yq v4, jq and bash. No cluster either way. It lints the
chart, asserts on rendered manifests, runs the rendered step scripts against
stub git and curl, checks the Sensor filters against sample payloads,
compares renders with `tests/golden/`, and fails if `manifests/` or the
version pins in the docs have drifted from the chart (`make manifests`
regenerates the former).

`make e2e` needs docker, openssl and curl as well. It creates a kind cluster,
installs Argo Workflows, Argo Events and the chart, and posts signed
webhooks. It expects:

- a PR run and a push run to succeed against a stub GitHub API, the push run
  with its after-success and badge steps
- a failing check to post `failure`
- code under test to find no Kubernetes token in its container
- fork PRs, other branches and bad signatures to start nothing
- a Workflow submitted to the Kustomize base alone, in a second namespace,
  to succeed

## Docs

- [Design](docs/design.md): how it works and what was rejected.
- [Threat model](docs/threat-model.md)
- [Failure modes](docs/failure-modes.md)
- [Runbook](docs/runbook.md)
- [Limitations](docs/limitations.md)
- Examples: [OpenTofu](examples/tofu/), [Go + Node + headless Chromium](examples/go-node-chromium/), [Kustomize](examples/kustomize/)

## License

Apache-2.0

This project is not affiliated with or endorsed by the Argo project. Argo is
a registered trademark of The Linux Foundation.
