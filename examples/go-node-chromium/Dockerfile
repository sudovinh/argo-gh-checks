# Tools image for examples/go-node-chromium/values.yaml: Go + gcc (race
# detector), Node, tini, and go-rod's Chromium pre-downloaded for uid 1000.
FROM node:26.14.0-bookworm-slim AS node

FROM golang:1.25.14-bookworm

# Keep in step with github.com/go-rod/rod in the repo's go.mod: the rod
# version fixes the Chromium revision it looks for. A mismatch makes the
# browser check download Chromium on every run.
ARG ROD_VERSION=v0.116.2

# Private modules: point GOPROXY at a proxy that holds the credentials
# (e.g. Athens) and list them in GONOSUMDB, so the image needs no deploy key.
# GOTOOLCHAIN=local: never download another Go at test time.
ARG GOPROXY="https://proxy.golang.org,direct"
ARG GONOSUMDB=""
ENV GOPROXY="$GOPROXY" \
    GONOSUMDB="$GONOSUMDB" \
    GOTOOLCHAIN=local

# gcc, git and bash come with the golang image. The rest are the shared
# libraries and fonts headless Chromium needs.
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      jq tini libasound2 libatk-bridge2.0-0 libcups2 libdrm2 libgbm1 libgtk-3-0 \
      libnss3 libxcomposite1 libxdamage1 libxkbcommon0 libxrandr2 libxss1 \
      libxtst6 fonts-liberation \
 && rm -rf /var/lib/apt/lists/*

COPY --from=node /usr/local/bin/node /usr/local/bin/node
COPY --from=node /usr/local/lib/node_modules /usr/local/lib/node_modules
RUN ln -s ../lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm \
 && ln -s ../lib/node_modules/npm/bin/npx-cli.js /usr/local/bin/npx

RUN useradd -m -u 1000 ci
USER 1000
WORKDIR /home/ci

# rod's Chromium in rod's default dir for HOME=/home/ci. Fails the build if
# a library is missing. --no-sandbox as in a pod: rod adds it in any
# container, since Chromium's sandbox needs user namespaces that
# RuntimeDefault seccomp blocks (docs/limitations.md).
RUN set -eu; \
    d=$(mktemp -d); cd "$d"; \
    go mod init rodget >/dev/null 2>&1; \
    go get "github.com/go-rod/rod@${ROD_VERSION}"; \
    go run github.com/go-rod/rod/lib/utils/get-browser; \
    bin=$(ls /home/ci/.cache/rod/browser/chromium-*/chrome); \
    if ldd "$bin" | grep 'not found'; then exit 1; fi; \
    "$bin" --headless --no-sandbox --disable-gpu --dump-dom about:blank >/dev/null; \
    cd /; rm -rf "$d"; go clean -cache -modcache
