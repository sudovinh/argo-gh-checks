# Offline tests: no cluster. Needs helm 3, yq v4, jq, bash; shellcheck and
# kubectl (for the Kustomize example) are used when installed.
# `flox activate -- make test` brings all of them.
.DEFAULT_GOAL := test
CHART := charts/argo-gh-checks
SHELL := bash
export TAG

.PHONY: package e2e test lint shellcheck render scripts filters golden-check golden manifests-check manifests

test: lint shellcheck render scripts filters golden-check manifests-check ## Run every test

lint: ## helm lint with each example
	helm lint --strict $(CHART) -f tests/values/test.yaml
	helm lint --strict $(CHART) -f examples/tofu/values.yaml
	helm lint --strict $(CHART) -f examples/go-node-chromium/values.yaml

# Step scripts are POSIX sh (busybox in the git/curl images). Checked as the
# chart assembles them: `set -eu`, lib.sh, then the step.
shellcheck: ## shellcheck the step scripts and tests, if installed
	@if command -v shellcheck >/dev/null; then \
	  (cd $(CHART)/scripts && for f in *.sh; do [ $$f = lib.sh ] || { echo 'set -eu'; cat lib.sh $$f; } | shellcheck -s sh -S warning -e SC2034 - || exit 1; done) && \
	  shellcheck -x -P SCRIPTDIR -S warning -e SC2034 tests/*.sh && echo "shellcheck: OK"; \
	else echo "shellcheck: not installed, skipped"; fi

render: ## Assertions on rendered manifests
	tests/render.sh

scripts: ## Run the rendered step scripts with stub git/curl
	tests/scripts.sh

filters: ## Sensor filters against sample payloads
	tests/sensor-filters.sh

golden-check: ## Rendered output matches tests/golden
	tests/golden.sh

golden: ## Regenerate tests/golden after an intended change
	tests/golden.sh --update

e2e: ## Full run on a throwaway kind cluster (needs docker)
	tests/e2e.sh

manifests-check: ## manifests/ and the Kustomize example match the chart
	tests/manifests.sh

manifests: ## Regenerate manifests/ and examples/kustomize/sensor.yaml
	tests/manifests.sh --update

# The release workflow runs this with the pushed tag.
package: ## Package the chart into dist/ (TAG=vX.Y.Z must match its version)
	@v=$$(yq '.version' $(CHART)/Chart.yaml); [ "v$$v" = "$$TAG" ] || { echo "tag '$$TAG' is not chart version v$$v"; exit 1; }
	rm -rf dist && helm package $(CHART) -d dist
