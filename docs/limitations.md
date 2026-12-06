# Limitations

- **Recent Argo Workflows only.** Tested on 4.1; see the README for the
  minimum the upstream source implies.
- **github.com only.** The API URL is a setting (`github.apiUrl`) but git
  still clones from github.com, so GitHub Enterprise Server does not work.
- **One commit status per run.** All checks report as one context. There are
  no per-check statuses, no Check Runs, no annotations, and no re-run button
  in the GitHub UI. Re-run by redelivering the webhook or by hand.
- **Checks change with the Sensor, not the PR.** A PR cannot add or change a
  check and test it before merge.
- **No cache.** Every run downloads modules and packages and builds from
  scratch. A cold run of the Go + Chromium example took about 16 minutes
  in-cluster (browser check 15.5, server 11) against 14.7 and 6.6 minutes on
  GitHub-hosted runners.
- **After-success runs are not ordered.** They are serialized per repo, but
  an older commit's can run after a newer one's.
- **No cancellation.** A new push does not stop the previous run of the same
  PR.
- **Fork PRs are off by default.** Turning them on runs strangers' code in
  the cluster. There is no approval step.
- **One node per run.** The shared ReadWriteOnce volume pins a run's pods to
  one node, so a run's parallelism is bounded by that node.
- **One token for every repo.** Scope it as narrowly as your setup allows
  (`threat-model.md`).
- **Owner match is case-sensitive.** `github.allowedOwners` must match the
  owner's case as GitHub sends it in `repository.full_name`.
- **Check names must be unique.** A check's command is looked up by name;
  the chart refuses duplicates, a hand-written Sensor is not checked.
- **Kustomize Sensors are unvalidated.** The chart's render-time checks and
  generated filters do not apply to a Sensor you write yourself.
- **No per-check security settings.** Every check runs with the same
  security context, so a Chromium check cannot get a seccomp profile that
  allows its sandbox.
- **Lost webhooks stay lost.** GitHub does not retry failed deliveries.
- **What the end-to-end test does not cover.** `make e2e` covers PR and
  push runs, after-success, a failing check and the Kustomize base on kind.
  It never pushes to GitHub: the badge step runs without a real token, and no
  after-success command pushes. Both pushes were checked by hand in a
  cluster. The example overlay with its Sensor is only built offline.
- **JetStream EventBus only.** See the README.
