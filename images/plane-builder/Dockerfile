# syntax=docker/dockerfile:1
# The image the SDLC tool runs to build a product's data plane on Google Cloud or Azure
# (tofu/stacks/product-plane-*): OpenTofu, kubelogin, the stacks and modules, and the providers they
# use, mirrored in, so a run reaches only the cloud's APIs and the cluster, never a registry.
# Build from the repo's root: docker build -f images/plane-builder/Dockerfile .
# Renovate pins the base image's digest.
FROM debian:bookworm-slim AS tools
ARG TOFU_VERSION=1.13.10
ARG TOFU_SHA256=c1f0d6b34d8328f963d3b1ad10896fae30a6c6890596190ffef477dab991090f
ARG KUBELOGIN_VERSION=0.2.22
ARG KUBELOGIN_SHA256=716cbcb1880bca8f0e976b8917d06fcfe04de2c1e737eaaabbb26e2782330119
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl unzip git \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /dl
# Pinned by checksum: a bump changes the version and its sum together.
RUN curl -fsSLo tofu.zip "https://github.com/opentofu/opentofu/releases/download/v${TOFU_VERSION}/tofu_${TOFU_VERSION}_linux_amd64.zip" \
 && echo "${TOFU_SHA256}  tofu.zip" | sha256sum -c - \
 && unzip -q tofu.zip tofu -d /usr/local/bin
RUN curl -fsSLo kubelogin.zip "https://github.com/Azure/kubelogin/releases/download/v${KUBELOGIN_VERSION}/kubelogin-linux-amd64.zip" \
 && echo "${KUBELOGIN_SHA256}  kubelogin.zip" | sha256sum -c - \
 && unzip -q kubelogin.zip -d /dl/kl && mv /dl/kl/bin/linux_amd64/kubelogin /usr/local/bin/
COPY tofu/modules/gcp-data-plane /stacks/modules/gcp-data-plane
COPY tofu/modules/azure-data-plane /stacks/modules/azure-data-plane
COPY tofu/modules/aws-data-plane /stacks/modules/aws-data-plane
COPY tofu/modules/network /stacks/modules/network
COPY tofu/modules/heartbeats-aws /stacks/modules/heartbeats-aws
COPY tofu/modules/heartbeats-gcp /stacks/modules/heartbeats-gcp
COPY tofu/modules/heartbeats-azure /stacks/modules/heartbeats-azure
COPY tofu/stacks /stacks/stacks
# Providers into the mirror; modules (AWS's come from git, pinned by tag) kept in each stack's
# .terraform/modules, so a run initialises with -get=false and never fetches code.
RUN for s in /stacks/stacks/*/; do \
      tofu -chdir="$s" init -backend=false -input=false >/dev/null && tofu -chdir="$s" providers mirror /providers \
      && rm -rf "$s/.terraform/providers" "$s/.terraform.lock.hcl"; \
    done

FROM debian:bookworm-slim
RUN apt-get update && apt-get upgrade -y --no-install-recommends \
 && apt-get install -y --no-install-recommends ca-certificates && rm -rf /var/lib/apt/lists/* \
 && useradd --uid 10001 --create-home builder
COPY --from=tools /usr/local/bin/tofu /usr/local/bin/kubelogin /usr/local/bin/
COPY --from=tools /stacks /stacks
# The heartbeat modules read their component list from the watchdog's overlay (../../../gitops from them).
COPY gitops/apps/valxel-watchdog/plane/kustomization.yaml /gitops/apps/valxel-watchdog/plane/kustomization.yaml
COPY --from=tools /providers /providers
COPY images/plane-builder/tofurc /etc/tofurc
COPY images/plane-builder/plane-build /usr/local/bin/plane-build
ENV TF_CLI_CONFIG_FILE=/etc/tofurc TF_IN_AUTOMATION=1 TF_INPUT=0
USER 10001
WORKDIR /home/builder
ENTRYPOINT ["plane-build"]
