# Failure modes

Each entry: what you see, what happens, how to recover.

## Webhook never arrives

**Seen:** no status on the commit. **Behaviour:** nothing runs. GitHub does
not retry failed deliveries, so an outage of the endpoint, tunnel or
EventSource loses those events. **Recover:** repo, Settings, Webhooks,
Recent Deliveries, Redeliver. Or submit the run by hand (`runbook.md`).

## Webhook blocked by an IP allowlist

**Seen:** as above, and Recent Deliveries shows failures. **Behaviour:** if
the endpoint only accepts GitHub's hook ranges, a range GitHub added since
the list was written is blocked. **Recover:** compare the list with
`gh api meta --jq .hooks`, update it, then redeliver.

## GitHub's test delivery runs nothing

**Seen:** "test delivery" succeeds but no Workflow starts. **Behaviour:** the
synthesized payload fails the filters (no `action` or matching `ref`).
**Recover:** nothing to fix. Push a real commit to prove the hook.

## Token expired or revoked

**Seen:** the run fails at `status-pending`; the commit gets no status, or
keeps an old one. **Behaviour:** the clone step retries anonymously after a
401, so public repos would still clone, but the status step fails on purpose:
a status that silently never posts looks like a stuck check. **Recover:**
rotate the token in the Secret; pods read it at start, so the next run uses
it. Redeliver or resubmit the affected commits.

## A check fails or times out

**Seen:** status `failure`, linked to the run. **Behaviour:** the check's pod
log has the command and its output. A check over its `timeout` is killed and
counts as failed. Other checks still finish. **Recover:** fix the code, or
raise `timeout` or `memory` for that check. A pod killed for memory shows
`OOMKilled` in the run.

## Whole run exceeds the deadline

**Seen:** status `failure`. **Behaviour:** `activeDeadlineSeconds` stops the
run; the exit handler still posts the status. **Recover:** raise
`workflow.activeDeadlineSeconds` above the longest check timeout plus clone,
image pulls and after-success.

## Tools image cannot be pulled

**Seen:** status `failure`, check pods in `ImagePullBackOff` until the
deadline or timeout. **Recover:** fix the tag or registry access in the
repo's values.

## Badge push fails

**Seen:** the badge step is red in the run; the status is unaffected.
**Behaviour:** the badge runs last with `continueOn`, so it cannot change
the result. If the badge branch cannot be read, the step stops rather than
push a branch that drops other badge files. **Recover:** check the token can
write to the repo.

## After-success fails

**Seen:** status `failure` although every check passed. **Behaviour:** the
command's failure fails the run, by design: a release step that silently
fails would be worse. Runs of the same repo take a lock for this step, so
two never run it at once. The lock does not order them: if a later push
finishes its checks first, its command runs first. A command that tags or
deploys should check that `$SHA` is still the branch head. **Recover:** fix the cause and resubmit with
the same sha (`runbook.md`).

## Pods stuck in ContainerCreating

**Seen:** no status at all; the first pod of every run waits with a
`FailedMount` event. **Behaviour:** the executor's token Secret
(`<executor account>.service-account-token`) is missing, so no pod can
start; each waits out its deadline. A missing executor account fails the
run at once instead. **Recover:** re-apply the chart or base, which
recreates the Secret, then resubmit.

## Status stuck on pending

**Seen:** the commit stays `pending` after the run is gone, or a run stays
Running. **Behaviour:** the exit handler posts the final status, retried
twice. It never runs if the Workflow is deleted or stopped with
`argo terminate`, and it fails if the GitHub token Secret, the executor token Secret or the
settings ConfigMap
is removed or loses a key mid-run (for example a `helm uninstall`). A status
pod that cannot start is ended by its own deadline
(`workflow.stepDeadlineSeconds`). **Recover:** resubmit the commit
(`runbook.md`); the new run overwrites the status.

## Cluster or Argo down

**Seen:** no status. If the status is required by branch protection, merges
block. **Behaviour:** events sent while the EventSource is down are lost
(see the first entry). **Recover:** keep a manual fallback. The homelab kept
each repo's old GitHub Actions workflow with `workflow_dispatch` only, so a
check could still run by hand during an outage.

## Node lost mid-run

**Seen:** run fails or hangs on pending pods. **Behaviour:** with a
node-local volume the run's pods are pinned to the clone's node. **Recover:**
resubmit; the new run gets a new volume.

## Superseded runs

**Seen:** a new push to a PR while the previous run is still going.
**Behaviour:** both run to completion; each posts to its own sha. Nothing is
cancelled. **Recover:** none needed; old runs only use capacity.
