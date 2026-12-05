# Tools image for examples/tofu/values.yaml: tofu, yq, yamllint, bash, git.
# Runs as uid 1000 (the chart's workflow.runAsUser).
FROM alpine:3.24.4

ARG TARGETARCH
ARG TOFU_VERSION=1.13.10
ARG YQ_VERSION=4.44.3
ARG YAMLLINT_VERSION=1.38.0

RUN apk add --no-cache bash ca-certificates curl findutils git jq python3

# Release assets are checked against pinned sha256s, not the release's own
# checksum file, so a swapped asset fails the build. Update both together.
RUN set -eu; \
    case "$TARGETARCH" in \
      amd64) tofu_sha=f606b6117ee03177374806d56d580bde7b512aff69f86d2b9f3148dced4ca375; \
             yq_sha=a2c097180dd884a8d50c956ee16a9cec070f30a7947cf4ebf87d5f36213e9ed7 ;; \
      arm64) tofu_sha=9dcdabf93c5209feaa35a7bb6d41f4d71b0880c4c4dfaf275d612f5b6facc28a; \
             yq_sha=0e7e1524f68d91b3ff9b089872d185940ab0fa020a5a9052046ef10547023156 ;; \
      *) echo "unsupported arch: $TARGETARCH"; exit 1 ;; \
    esac; \
    cd /tmp; \
    curl -fsSLo tofu.tgz "https://github.com/opentofu/opentofu/releases/download/v${TOFU_VERSION}/tofu_${TOFU_VERSION}_linux_${TARGETARCH}.tar.gz"; \
    echo "$tofu_sha  tofu.tgz" | sha256sum -c -; \
    tar -xzf tofu.tgz -C /usr/local/bin tofu; \
    curl -fsSLo /usr/local/bin/yq "https://github.com/mikefarah/yq/releases/download/v${YQ_VERSION}/yq_linux_${TARGETARCH}"; \
    echo "$yq_sha  /usr/local/bin/yq" | sha256sum -c -; \
    chmod 0755 /usr/local/bin/yq; \
    rm -f tofu.tgz

# Alpine 3.24 has no yamllint package; a venv keeps pip off the system python.
RUN python3 -m venv /opt/yamllint \
 && /opt/yamllint/bin/pip install --no-cache-dir "yamllint==${YAMLLINT_VERSION}" \
 && ln -s /opt/yamllint/bin/yamllint /usr/local/bin/yamllint

RUN adduser -D -u 1000 ci
USER 1000
WORKDIR /home/ci
