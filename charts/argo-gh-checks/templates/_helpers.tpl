{{- define "agc.namespace" -}}
{{- default .Release.Namespace .Values.namespace -}}
{{- end -}}

{{- define "agc.labels" -}}
app.kubernetes.io/name: argo-gh-checks
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version }}
{{- end -}}

{{/* Space-separated owner allowlist; defaults to the owners of repos[]. */}}
{{- define "agc.owners" -}}
{{- $owners := .Values.github.allowedOwners -}}
{{- if not $owners -}}
{{- $owners = list -}}
{{- range .Values.repos }}{{ $owners = append $owners (splitList "/" .repo | first) }}{{ end -}}
{{- end -}}
{{- $owners | uniq | join " " -}}
{{- end -}}

{{/* Sensor name prefix for one repo entry. */}}
{{- define "agc.repoName" -}}
{{- default (.repo | lower | replace "/" "-" | replace "." "-" | replace "_" "-") .name -}}
{{- end -}}

{{- define "agc.events" -}}
{{- $e := default (dict) .events -}}
pullRequest: {{ hasKey $e "pullRequest" | ternary $e.pullRequest true }}
forkPullRequests: {{ default false $e.forkPullRequests }}
pushBranches: {{ hasKey $e "pushBranches" | ternary $e.pushBranches (list "main") | toJson }}
{{- end -}}

{{/* Checks as the JSON list repo-checks takes. */}}
{{- define "agc.checksJson" -}}
{{- $out := list -}}
{{- range .checks -}}
{{- $c := dict "name" .name "command" (toString .command) -}}
{{- if .timeout }}{{ $_ := set $c "timeout" .timeout }}{{ end -}}
{{- if .memory }}{{ $_ := set $c "memory" .memory }}{{ end -}}
{{- $out = append $out $c -}}
{{- end -}}
{{- /* Raw: toJson would write && as \u0026\u0026 in the Sensor. */ -}}
{{- toRawJson $out -}}
{{- end -}}

{{/*
Render-time validation. Values are trusted config, but a typo here would
otherwise surface as a confusing runtime failure (or a filter that matches
too much), so fail the render instead. values.schema.json covers types and
unknown keys outside repos[]; formats and repos[] are checked here.
*/}}
{{- define "agc.validate" -}}
{{- $owners := splitList " " (include "agc.owners" .) | compact -}}
{{- if not $owners }}{{ fail "set github.allowedOwners or add repos: the pipeline only talks to allowed owners" }}{{ end -}}
{{- range $owners -}}
{{- if not (regexMatch "^[A-Za-z0-9-]+$" .) }}{{ fail (printf "github.allowedOwners: bad owner %q" .) }}{{ end -}}
{{- end -}}
{{- if not (regexMatch "^https?://[A-Za-z0-9./:_-]+$" .Values.github.apiUrl) }}{{ fail "github.apiUrl: must be http(s):// with letters, digits and ./:_- only" }}{{ end -}}
{{- if and (hasPrefix "http://" .Values.github.apiUrl) (not .Values.github.allowInsecureApiUrl) }}{{ fail "github.apiUrl: http:// would send the token in clear text; set github.allowInsecureApiUrl to allow it" }}{{ end -}}
{{- if not (regexMatch "^[A-Za-z0-9 ./:_-]+$" .Values.statusContext) }}{{ fail "statusContext: use letters, digits, space and ./:_-" }}{{ end -}}
{{- with .Values.workflowsUiBaseUrl -}}
{{- if not (regexMatch "^https?://[A-Za-z0-9./:_-]+$" .) }}{{ fail "workflowsUiBaseUrl: must be http(s):// with letters, digits and ./:_- only" }}{{ end -}}
{{- end -}}
{{- if not (regexMatch "^[A-Za-z0-9 ._-]+$" .Values.gitUser.name) }}{{ fail "gitUser.name: use letters, digits, space and ._-" }}{{ end -}}
{{- if not (regexMatch "^[A-Za-z0-9._+-]+@[A-Za-z0-9.-]+$" .Values.gitUser.email) }}{{ fail "gitUser.email: not an email address" }}{{ end -}}
{{- if not (regexMatch "^[0-9]+[smh]$" .Values.workflow.checkDefaults.timeout) }}{{ fail "workflow.checkDefaults.timeout: e.g. 15m" }}{{ end -}}
{{- if not (regexMatch "^[0-9]+(Mi|Gi)$" .Values.workflow.checkDefaults.memory) }}{{ fail "workflow.checkDefaults.memory: e.g. 1Gi" }}{{ end -}}
{{- if not (regexMatch "^[A-Za-z0-9._/-]+$" .Values.badge.branch) }}{{ fail "badge.branch: use letters, digits and ._/-" }}{{ end -}}
{{- if not (regexMatch "^[A-Za-z0-9 ._-]+$" .Values.badge.label) }}{{ fail "badge.label: use letters, digits, space and ._-" }}{{ end -}}
{{- if not (regexMatch "^[A-Za-z0-9_-][A-Za-z0-9._-]*\\.svg$" .Values.badge.file) }}{{ fail "badge.file: a .svg file name" }}{{ end -}}
{{- if eq .Values.workflow.executorServiceAccount.name .Values.workflow.serviceAccount.name }}{{ fail "workflow.executorServiceAccount.name must differ from workflow.serviceAccount.name: the pod account gets no API rights" }}{{ end -}}
{{- if and .Values.eventSource.create (not .Values.eventSource.webhookSecret.name) }}{{ fail "eventSource.webhookSecret.name is required" }}{{ end -}}
{{- $seen := dict -}}
{{- range $i, $r := .Values.repos -}}
{{- $where := printf "repos[%d]" $i -}}
{{- /* A mistyped key would otherwise be ignored: afterSucess never releases. */ -}}
{{- range $k, $_ := $r }}{{ if not (has $k (list "repo" "name" "image" "context" "checks" "env" "events" "cloneDepth" "badge" "afterSuccess")) }}{{ fail (printf "%s: unknown key %q" $where $k) }}{{ end }}{{ end -}}
{{- range $k, $_ := (default (dict) $r.events) }}{{ if not (has $k (list "pullRequest" "forkPullRequests" "pushBranches")) }}{{ fail (printf "%s.events: unknown key %q" $where $k) }}{{ end }}{{ end -}}
{{- range $k, $_ := (default (dict) $r.afterSuccess) }}{{ if not (has $k (list "command" "cloneDepth")) }}{{ fail (printf "%s.afterSuccess: unknown key %q" $where $k) }}{{ end }}{{ end -}}
{{- if not (regexMatch "^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$" (default "" $r.repo)) }}{{ fail (printf "%s.repo: want owner/name, got %q" $where $r.repo) }}{{ end -}}
{{- if not (has (splitList "/" $r.repo | first) $owners) }}{{ fail (printf "%s.repo: owner of %s is not in github.allowedOwners" $where $r.repo) }}{{ end -}}
{{- $name := include "agc.repoName" $r -}}
{{- if not (regexMatch "^[a-z0-9]([a-z0-9-]{0,38}[a-z0-9])?$" $name) }}{{ fail (printf "%s.name: %q is not a valid name (lowercase, digits, -, max 40)" $where $name) }}{{ end -}}
{{- if hasKey $seen $name }}{{ fail (printf "%s: Sensor name %q is used twice" $where $name) }}{{ end -}}
{{- $_ := set $seen $name true -}}
{{- if not (regexMatch "^[^[:space:]]+$" (default "" $r.image)) }}{{ fail (printf "%s.image is required" $where) }}{{ end -}}
{{- with $r.context }}{{ if not (regexMatch "^[A-Za-z0-9 ./:_-]+$" .) }}{{ fail (printf "%s.context: use letters, digits, space and ./:_-" $where) }}{{ end }}{{ end -}}
{{- if not $r.checks }}{{ fail (printf "%s.checks: at least one check" $where) }}{{ end -}}
{{- $checkNames := dict -}}
{{- range $j, $c := $r.checks -}}
{{- if not (regexMatch "^[a-z0-9]([a-z0-9-]*[a-z0-9])?$" (default "" $c.name)) }}{{ fail (printf "%s.checks[%d].name: lowercase, digits and -" $where $j) }}{{ end -}}
{{- if hasKey $checkNames $c.name }}{{ fail (printf "%s.checks: name %q is used twice" $where $c.name) }}{{ end -}}
{{- $_ := set $checkNames $c.name true -}}
{{- range $k, $_ := $c }}{{ if not (has $k (list "name" "command" "timeout" "memory")) }}{{ fail (printf "%s.checks[%d]: unknown key %q" $where $j $k) }}{{ end }}{{ end -}}
{{- if not $c.command }}{{ fail (printf "%s.checks[%d].command is required" $where $j) }}{{ end -}}
{{- with $c.timeout }}{{ if not (regexMatch "^[0-9]+[smh]$" .) }}{{ fail (printf "%s.checks[%d].timeout: e.g. 20m" $where $j) }}{{ end }}{{ end -}}
{{- with $c.memory }}{{ if not (regexMatch "^[0-9]+(Mi|Gi)$" .) }}{{ fail (printf "%s.checks[%d].memory: e.g. 2Gi" $where $j) }}{{ end }}{{ end -}}
{{- end -}}
{{- range $r.env -}}
{{- if not (regexMatch "^[A-Za-z_][A-Za-z0-9_]*$" (default "" .name)) }}{{ fail (printf "%s.env: bad name %q" $where .name) }}{{ end -}}
{{- if has .name (list "CHECK_NAME" "COMMAND" "COMMAND_B64" "ENV_B64" "WORK_DIR" "RUN_DIR" "ALLOWED_OWNERS" "TOKEN_FILE") }}{{ fail (printf "%s.env: %s is set by the chart" $where .name) }}{{ end -}}
{{- /* Strings only: YAML turns 0644 into 420 and 1000000 into 1e+06. */ -}}
{{- if not (kindIs "string" .value) }}{{ fail (printf "%s.env: %s needs a quoted string value" $where .name) }}{{ end -}}
{{- if contains "\n" .value }}{{ fail (printf "%s.env: %s has a line break" $where .name) }}{{ end -}}
{{- end -}}
{{- $ev := include "agc.events" $r | fromYaml -}}
{{- if and (not $ev.pullRequest) (not $ev.pushBranches) }}{{ fail (printf "%s.events: enable pullRequest or list pushBranches" $where) }}{{ end -}}
{{- range $ev.pushBranches -}}
{{- if not (regexMatch "^[A-Za-z0-9._/-]+$" .) }}{{ fail (printf "%s.events.pushBranches: bad branch %q" $where .) }}{{ end -}}
{{- /* The badge step force-pushes its branch as one parentless commit. */ -}}
{{- if eq . $.Values.badge.branch }}{{ fail (printf "%s.events.pushBranches: %q is the badge branch" $where .) }}{{ end -}}
{{- end -}}
{{- if and (or $r.badge $r.afterSuccess) (not $ev.pushBranches) }}{{ fail (printf "%s: badge and afterSuccess run on push events; list pushBranches" $where) }}{{ end -}}
{{- with $r.afterSuccess }}{{ if not .command }}{{ fail (printf "%s.afterSuccess.command is required" $where) }}{{ end }}{{ end -}}
{{- range list (include "agc.cloneDepth" $r) (include "agc.afterSuccessCloneDepth" $r) -}}
{{- if not (regexMatch "^[0-9]+$" .) }}{{ fail (printf "%s: cloneDepth must be an integer >= 0" $where) }}{{ end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/* hasKey, not default: default would turn an explicit 0 into 1. */}}
{{- define "agc.cloneDepth" -}}
{{- hasKey . "cloneDepth" | ternary .cloneDepth 1 | toString -}}
{{- end -}}

{{- define "agc.afterSuccessCloneDepth" -}}
{{- $a := default (dict) .afterSuccess -}}
{{- hasKey $a "cloneDepth" | ternary $a.cloneDepth (include "agc.cloneDepth" .) | toString -}}
{{- end -}}

{{/*
Per-pod deadline for the built-in steps. The workflow deadline does not
apply to exit-handler pods, so without this a status pod that cannot start
(missing Secret, image pull) would keep the run alive for good.
*/}}
{{- define "agc.stepDeadline" -}}
activeDeadlineSeconds: {{ .Values.workflow.stepDeadlineSeconds }}
{{- end -}}

{{- define "agc.containerSecurity" -}}
securityContext:
  allowPrivilegeEscalation: false
  capabilities:
    drop: [ALL]
{{- end -}}

{{/* A step script: shared checks + the step, under `set -eu`. */}}
{{- define "agc.script" -}}
{{- $root := index . 0 -}}
{{- printf "set -eu\n%s\n%s" ($root.Files.Get "scripts/lib.sh") ($root.Files.Get (printf "scripts/%s.sh" (index . 1))) -}}
{{- end -}}

{{/* Env every step script needs. */}}
{{- define "agc.scriptEnv" -}}
- name: ALLOWED_OWNERS
  valueFrom:
    configMapKeyRef:
      name: {{ .Values.configMapName }}
      key: allowedOwners
- name: TOKEN_FILE
  value: /gh/token
- name: WORK_DIR
  value: /work
- name: HOME
  value: /tmp
{{- end -}}
