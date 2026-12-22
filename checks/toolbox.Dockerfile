# The one image every check runs in. Everything a check needs lives here, at pinned versions, so the Mac only needs
# Docker: nothing is installed on it. Built once and reused; `python3 checks/run.py --rebuild` builds it again.
FROM python:3.13-slim-bookworm
ARG TARGETARCH
ARG HELM=v3.19.0 KUBECONFORM=v0.7.0 TOFU=1.11.5 TFLINT=v0.59.1 KIND=v0.30.0 KUBECTL=v1.33.0 CHECKOV=3.4.6
LABEL io.caseforge.checks=toolbox
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl git make openssh-client unzip xz-utils jq openjdk-17-jdk-headless \
 && rm -rf /var/lib/apt/lists/*
COPY --from=ghcr.io/astral-sh/uv:0.11 /uv /uvx /usr/local/bin/
# Debian's own ShellCheck (0.9.0) reports SC2015 on `A && B || die`, which 0.11 knows is safe
COPY --from=koalaman/shellcheck:v0.11.0 /bin/shellcheck /usr/local/bin/
COPY --from=node:22-bookworm-slim /usr/local/bin/node /usr/local/bin/
COPY --from=node:22-bookworm-slim /usr/local/lib/node_modules /usr/local/lib/node_modules
RUN ln -s ../lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm && ln -s ../lib/node_modules/npm/bin/npx-cli.js /usr/local/bin/npx
COPY --from=docker:29-cli /usr/local/bin/docker /usr/local/bin/
COPY --from=aquasec/trivy:latest /usr/local/bin/trivy /usr/local/bin/
COPY --from=docker:29-cli /usr/local/libexec/docker/cli-plugins /usr/local/libexec/docker/cli-plugins
RUN set -eux; a="$TARGETARCH"; \
  curl -fsSL "https://get.helm.sh/helm-${HELM}-linux-${a}.tar.gz" | tar -xz --strip-components=1 -C /usr/local/bin "linux-${a}/helm"; \
  curl -fsSL "https://github.com/yannh/kubeconform/releases/download/${KUBECONFORM}/kubeconform-linux-${a}.tar.gz" | tar -xz -C /usr/local/bin kubeconform; \
  curl -fsSL -o /tmp/tofu.zip "https://github.com/opentofu/opentofu/releases/download/v${TOFU}/tofu_${TOFU}_linux_${a}.zip"; unzip -o /tmp/tofu.zip tofu -d /usr/local/bin; \
  curl -fsSL -o /tmp/tflint.zip "https://github.com/terraform-linters/tflint/releases/download/${TFLINT}/tflint_linux_${a}.zip"; unzip -o /tmp/tflint.zip -d /usr/local/bin; \
  curl -fsSLo /usr/local/bin/kind "https://kind.sigs.k8s.io/dl/${KIND}/kind-linux-${a}"; \
  curl -fsSLo /usr/local/bin/kubectl "https://dl.k8s.io/release/${KUBECTL}/bin/linux/${a}/kubectl"; \
  chmod +x /usr/local/bin/*; rm -f /tmp/*.zip
RUN python -m venv /opt/checkov && /opt/checkov/bin/pip install --no-cache-dir --disable-pip-version-check "checkov==${CHECKOV}" \
 && ln -s /opt/checkov/bin/checkov /usr/local/bin/checkov
RUN git config --system --add safe.directory '*' && useradd --create-home checker  # for tests that must not run as root
WORKDIR /work
