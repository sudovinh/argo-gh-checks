# Threat model

## Assets

- The GitHub token. It can do whatever its account can: with a classic PAT
  that includes writing to every repo the account can write to.
- The cluster: its network, its nodes, and anything reachable from the
  workflow namespace.
- Commit statuses. A required status that lies lets bad code merge.

## Entry points

| Entry | Who controls it | Guard |
|---|---|---|
| Webhook endpoint | Anyone who can reach it | HMAC (`X-Hub-Signature-256`) in the EventSource |
| Event payload | GitHub, and through it anyone who can push or open a PR | Sensor filters; only `sha` is used |
| Code in a PR | Anyone with push access; fork authors if `forkPullRequests` is on | Runs in check pods without the token |
| Chart values, or your own Sensor | Whoever deploys them | Trusted. The chart validates values at render time; a hand-written Sensor is not checked |
| Code on a push branch | Anyone who can merge | Runs `afterSuccess` with the token |

## Controls

- **Signed webhooks only.** The EventSource rejects deliveries without a
  valid signature. An empty webhook secret turns signature checking off, so
  the secret must never be blank.
- **No webhook data in shell text.** Only `sha` comes from the event. It
  reaches scripts as an env var and must be 40 lowercase hex characters.
  Commands come from the Sensor (chart values, or your own manifest).
- **Anchored filters.** Repo and branch names are anchored and
  regex-escaped, so `example-org/app` does not match `example-org/app-old`.
- **Fork PRs off by default.** A fork PR's head repo differs from the base
  repo, and the PR dependency requires them to match.
- **API host from config.** Statuses, and the token with them, go to
  `githubApiUrl` in the ConfigMap, never to a host named in a parameter.
  The chart refuses a plain-http URL unless told otherwise.
- **Owner allowlist.** Every step refuses a repo whose owner is not in the
  allowlist (`allowedOwners` in the ConfigMap), and the token header is scoped to that owner's
  URLs. This binds the built-in steps only: whoever can submit a Workflow
  can set `after_success` and read the token (see "Status forgery").
- **Token kept from PR code.** Check pods do not mount the token and mount
  the checkout read-only. The clone, status and badge pods mount it but run
  no repo code. The after-success pod mounts it and does run repo code, and
  only push triggers set an after-success command.
- **Least RBAC.** The Sensor's account can create Workflows and read
  WorkflowTemplates. Workflow pods run as an account with no API rights
  and mount no Kubernetes token. Argo's own containers in each pod use a
  second account that can only write `workflowtaskresults`, and its token
  is mounted into those containers alone.
- **Non-root pods.** Every pod runs as a fixed non-root uid.

## Residual risks

- **The ConfigMap decides where the token goes.** Whoever can edit
  `argo-gh-checks-config` can point status posts, and so the token, at any
  host, without being able to read the Secret. Guard it like the Secret.
- **The executor token does not expire.** Kubernetes no longer makes token
  Secrets for accounts, and Argo needs one to give its containers a
  different identity from the pod's, so the chart creates a long-lived one.
  It can create and patch `workflowtaskresults` in the namespace; whether
  that can alter another run's result was not established. Anyone who can
  read Secrets in the namespace, or create pods there, can use it. Code
  under test does not mount it, but with log archiving on it can still get
  it: a check that replaces its own log file with a link to the token path
  has the token archived as its log (reproduced on Argo Workflows 4.1.6).
  Anyone who can read archived logs then has it. A Workflow cannot turn
  archiving off if the controller turns it on, so either leave
  `archiveLogs` off or limit who can read the archive. Rotation is in the
  runbook.
- **PR code runs in your cluster.** Check containers hold no GitHub or
  Kubernetes token, but they run
  arbitrary code from anyone who can push a branch, with the pod network.
  Apply a NetworkPolicy to the namespace if that network reaches anything
  sensitive. The chart ships none, since the right policy depends on the
  cluster.
- **The token is broad.** A classic PAT reaches every repo of its account. A
  merged commit on a push branch with `afterSuccess` can read it. Merging to
  such a branch is as trusted as deploying the chart. A fine-grained token
  limited to the onboarded repos, or a GitHub App, narrows this.
- **Status forgery from inside.** Anyone who can create Workflows in the
  namespace can post statuses with the token. Treat the namespace as
  trusted and restrict who can submit there.
- **Headless Chromium without its sandbox.** go-rod adds `--no-sandbox` in
  containers, because the sandbox needs user namespaces that RuntimeDefault
  seccomp blocks. The pod holds no token, runs non-root with default
  capabilities, and is deleted after the run. Restoring the sandbox needs a
  Localhost seccomp profile that allows user namespaces, set on that check
  only; the chart has no per-check seccomp field yet.
- **Any signed delivery is forwarded.** With hook management off, the
  EventSource's repository and event lists are inert. The Sensor filters are
  the only guard on which events start runs.
- **Endpoint exposure.** The webhook endpoint must be reachable from GitHub.
  The homelab put it behind a tunnel and a WAF rule that allowed only
  GitHub's published hook ranges (`api.github.com/meta`, `.hooks`). GitHub
  changes those ranges and does not retry blocked deliveries, so a stale
  list fails silently (see `failure-modes.md`).
