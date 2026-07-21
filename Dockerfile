# syntax=docker/dockerfile:1.7

FROM debian:bookworm-slim@sha256:7b140f374b289a7c2befc338f42ebe6441b7ea838a042bbd5acbfca6ec875818

ARG CODEX_VERSION=0.145.0
ARG TARGETARCH

LABEL org.opencontainers.image.title="Codex NAS SSH"
LABEL org.opencontainers.image.description="A small SSH target for using the Codex desktop app with projects on a NAS"
LABEL org.opencontainers.image.licenses="MIT"

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install --yes --no-install-recommends \
        bash \
        ca-certificates \
        curl \
        git \
        less \
        openssh-client \
        openssh-server \
        procps \
        tini \
    && rm -f /etc/ssh/ssh_host_* \
    && rm -rf /var/lib/apt/lists/*

RUN groupadd --gid 1000 codex \
    && useradd --uid 1000 --gid codex --create-home --shell /bin/bash codex \
    && passwd --delete codex \
    && install --directory --mode 0755 /opt/codex /workspace \
    && install --directory --mode 0700 /var/lib/codex-ssh \
    && chown codex:codex /workspace

# These digests are from OpenAI's codex-package_SHA256SUMS for rust-v0.145.0.
# Update the version and both digests together.
RUN set -eux; \
    case "${TARGETARCH}" in \
      amd64) \
        codex_target="x86_64-unknown-linux-musl"; \
        codex_sha256="71a28d362c96ac9829bf8203a2c71be451aeb726adb843167fdaf0eae8fe7dd9" \
        ;; \
      arm64) \
        codex_target="aarch64-unknown-linux-musl"; \
        codex_sha256="54f79a05aba6f9abf8ef988abcae8bf2fcefba20beb549b4ff2b3acdb2cb6f54" \
        ;; \
      *) \
        echo "Unsupported architecture: ${TARGETARCH}" >&2; \
        exit 1 \
        ;; \
    esac; \
    codex_archive="codex-package-${codex_target}.tar.gz"; \
    curl --fail --show-error --silent --location \
      --proto '=https' --tlsv1.2 --retry 5 --retry-all-errors \
      "https://github.com/openai/codex/releases/download/rust-v${CODEX_VERSION}/${codex_archive}" \
      --output "/tmp/${codex_archive}"; \
    printf '%s  %s\n' "${codex_sha256}" "/tmp/${codex_archive}" | sha256sum --check --strict -; \
    tar --extract --gzip --file "/tmp/${codex_archive}" --directory /opt/codex --no-same-owner; \
    rm "/tmp/${codex_archive}"; \
    chmod 0755 \
      /opt/codex/bin/codex \
      /opt/codex/bin/codex-code-mode-host \
      /opt/codex/codex-path/rg; \
    if [[ -f /opt/codex/codex-resources/bwrap ]]; then \
      chmod 0755 /opt/codex/codex-resources/bwrap; \
    fi; \
    ln --symbolic bin/codex /opt/codex/codex; \
    /opt/codex/bin/codex --version | grep --fixed-strings "${CODEX_VERSION}"

COPY container-entrypoint /usr/local/sbin/container-entrypoint
COPY codex-launcher /usr/local/bin/codex
COPY sshd_config /etc/ssh/sshd_config

RUN chmod 0755 /usr/local/sbin/container-entrypoint /usr/local/bin/codex \
    && chmod 0600 /etc/ssh/sshd_config

EXPOSE 22

STOPSIGNAL SIGTERM

HEALTHCHECK --interval=30s --timeout=3s --start-period=10s --retries=3 \
  CMD /usr/sbin/sshd -t -f /etc/ssh/sshd_config || exit 1

ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/sbin/container-entrypoint"]
CMD ["/usr/sbin/sshd", "-D", "-e", "-f", "/etc/ssh/sshd_config"]
