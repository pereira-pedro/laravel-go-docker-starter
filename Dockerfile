# syntax=docker/dockerfile:1.29.0

# =============================================================================
# Laravel Go - multi-stage image
#
#   base         Ubuntu 26.04 + TLS certificates + non-root user (shared)
#   toolchain    base + compilers + Go SDK + Node.js (never shipped to production)
#   development  toolchain + Laravel CLI + Delve + diagnostics (docker-compose.dev.yml)
#   builder      toolchain + compiles the frontend assets and the Go binary
#   production   base + Supervisor + binary + public/ + storage/ (docker-compose.prod.yml)
#
# Requires BuildKit (default in Docker Compose V2).
# Every external download is pinned to a version and verified with SHA-256.
# To upgrade a tool, change its version and the matching checksums together.
# =============================================================================

# -- Pinned versions ----------------------------------------------------------
# Go: https://go.dev/dl/?mode=json (sha256 of go<version>.linux-<arch>.tar.gz)
ARG GO_VERSION=1.27.4
ARG GO_SHA256_AMD64=7226736c2339719cda28fbf3a54d71aa63bcefe376e98cef00034268dab24840
ARG GO_SHA256_ARM64=3392582988a273a87ab5043ee1b2c9c17a2c3c00580bf9326c47a2e0aaaeac92
# Node.js LTS: https://nodejs.org/dist/v<version>/SHASUMS256.txt (linux-x64 / linux-arm64 .tar.xz)
ARG NODE_VERSION=26.14.0
ARG NODE_SHA256_AMD64=9d71dc178e15eb59247e7acfc863b1ad501d0c8feffbec81ff775d43cfb0e8f1
ARG NODE_SHA256_ARM64=99064162db575e6a4cf77a6c34ea278b41d535808078766ec6ebd833915e872b
# Delve (Go debugger)
ARG DELVE_VERSION=v1.27.2
# Laravel CLI installer. The script embeds the CLI version and the checksums of
# its release artifacts, so pinning the script hash pins the CLI as well.
ARG LARAVEL_INSTALLER_URL=https://github.com/laravel/cli-releases/releases/download/v0.5.5/laravel-cli-installer.sh
ARG LARAVEL_INSTALLER_SHA256=9eaa465b09550323f510ce4877a59c8b8c565f0ffb69d72475bebb972428f78f

# =============================================================================
# base
# =============================================================================
FROM ubuntu:26.04 AS base

# The unprivileged runtime user. Development passes the host UID/GID so files
# written to the bind mount keep the developer's ownership.
ARG APP_UID=10001
ARG APP_GID=10001

ENV TZ=UTC \
    LANG=C.UTF-8

# Every RUN in every stage uses bash with pipefail, so a failure on the left side of a pipe
# (for example a failed download piped into a checksum) can never be masked.
SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# Keep downloaded .deb files in the BuildKit cache mounts instead of deleting them.
RUN rm -f /etc/apt/apt.conf.d/docker-clean \
 && echo 'Binary::apt::APT::Keep-Downloaded-Packages "true";' > /etc/apt/apt.conf.d/keep-cache

RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt,sharing=locked \
    set -eux; \
    apt-get update; \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        ca-certificates \
        curl \
        tzdata

# Ubuntu 24.04+ images ship a default "ubuntu" user (UID/GID 1000); remove it so
# the application user can use any UID/GID, including 1000.
RUN set -eux; \
    if [ "${APP_UID}" -eq 0 ] || [ "${APP_GID}" -eq 0 ]; then \
        echo "APP_UID and APP_GID must not be 0: the application must not run as root" >&2; exit 1; \
    fi; \
    if getent passwd ubuntu >/dev/null; then userdel --remove ubuntu; fi; \
    if getent group ubuntu >/dev/null; then groupdel ubuntu; fi; \
    groupadd --gid "${APP_GID}" --non-unique app; \
    useradd --uid "${APP_UID}" --gid "${APP_GID}" --non-unique \
            --create-home --home-dir /home/app --shell /bin/bash app

# =============================================================================
# toolchain: compilers, Go and Node.js. Used by "development" and "builder" only.
# =============================================================================
FROM base AS toolchain

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

ARG TARGETARCH
ARG GO_VERSION
ARG GO_SHA256_AMD64
ARG GO_SHA256_ARM64
ARG NODE_VERSION
ARG NODE_SHA256_AMD64
ARG NODE_SHA256_ARM64

RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt,sharing=locked \
    set -eux; \
    apt-get update; \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        build-essential \
        git \
        openssl \
        pkg-config \
        unzip \
        wget \
        xz-utils

# Go SDK from the official distribution (not from APT), verified with SHA-256.
RUN set -eux; \
    case "${TARGETARCH}" in \
        amd64) go_sha256="${GO_SHA256_AMD64}" ;; \
        arm64) go_sha256="${GO_SHA256_ARM64}" ;; \
        *) echo "Unsupported TARGETARCH: ${TARGETARCH} (supported: amd64, arm64)" >&2; exit 1 ;; \
    esac; \
    curl -fsSL --retry 3 -o /tmp/go.tar.gz "https://go.dev/dl/go${GO_VERSION}.linux-${TARGETARCH}.tar.gz"; \
    echo "${go_sha256}  /tmp/go.tar.gz" | sha256sum -c -; \
    tar -C /usr/local -xzf /tmp/go.tar.gz; \
    rm -f /tmp/go.tar.gz

# Node.js LTS from the official distribution, verified with SHA-256.
RUN set -eux; \
    case "${TARGETARCH}" in \
        amd64) node_sha256="${NODE_SHA256_AMD64}"; node_arch="x64" ;; \
        arm64) node_sha256="${NODE_SHA256_ARM64}"; node_arch="arm64" ;; \
    esac; \
    curl -fsSL --retry 3 -o /tmp/node.tar.xz "https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-${node_arch}.tar.xz"; \
    echo "${node_sha256}  /tmp/node.tar.xz" | sha256sum -c -; \
    mkdir -p /usr/local/node; \
    tar -C /usr/local/node --strip-components=1 -xJf /tmp/node.tar.xz; \
    rm -f /tmp/node.tar.xz

# GOTOOLCHAIN=local keeps the checksum-verified SDK in charge: Go never silently
# downloads another toolchain if go.mod asks for a newer one. Likewise
# NPM_CONFIG_ENGINE_STRICT makes npm refuse to install when package.json "engines" does not
# accept the pinned Node.js, so an incompatible Node.js fails the build instead of the app.
ENV GOROOT=/usr/local/go \
    GOPATH=/go \
    GOMODCACHE=/go/pkg/mod \
    GOCACHE=/go/build-cache \
    GOTOOLCHAIN=local \
    NPM_CONFIG_CACHE=/npm-cache \
    NPM_CONFIG_ENGINE_STRICT=true \
    NPM_CONFIG_UPDATE_NOTIFIER=false \
    NPM_CONFIG_FUND=false \
    NPM_CONFIG_AUDIT=false \
    PATH=/usr/local/go/bin:/usr/local/node/bin:/go/bin:${PATH}

# Cache directories are created with the application user as owner so the named
# volumes mounted there in development inherit writable permissions.
RUN set -eux; \
    mkdir -p /go/pkg/mod /go/build-cache /npm-cache; \
    chown -R app:app /go /npm-cache; \
    go version | grep -F "go${GO_VERSION} linux/${TARGETARCH}"; \
    node --version | grep -Fx "v${NODE_VERSION}"; \
    npm --version

# =============================================================================
# development: everything needed to work on the application inside Docker
# =============================================================================
FROM toolchain AS development

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

ARG DELVE_VERSION
ARG LARAVEL_INSTALLER_URL
ARG LARAVEL_INSTALLER_SHA256

RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt,sharing=locked \
    set -eux; \
    apt-get update; \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        bind9-dnsutils \
        iproute2 \
        iputils-ping \
        jq \
        less \
        lsof \
        netcat-openbsd \
        postgresql-client \
        procps \
        redis-tools \
        rsync

# Delve, installed outside GOPATH so mounting a volume on /go does not hide it.
RUN --mount=type=cache,target=/go/pkg/mod \
    --mount=type=cache,target=/go/build-cache \
    GOBIN=/usr/local/bin go install "github.com/go-delve/delve/cmd/dlv@${DELVE_VERSION}" \
 && dlv version

# The Delve install can leave the Go checksum database owned by root. Air updates
# it as the development user when fetching tools on the first run.
RUN mkdir -p /go/pkg/sumdb /app/node_modules /home/app/.laravel \
        /app/storage/app/private /app/storage/app/public \
        /app/storage/framework/sessions /app/storage/logs \
 && chown -R app:app /go/pkg/sumdb /app /home/app

COPY --chmod=0755 docker/scripts/lib.sh docker/scripts/entrypoint.dev.sh /usr/local/lib/laravel-go/

USER app
WORKDIR /app

# Laravel CLI: the installer is downloaded first, verified against its pinned
# SHA-256 and only then executed. It installs into $HOME/.laravel/bin.
RUN set -eux; \
    curl -fsSL --retry 3 -o /tmp/laravel-install.sh "${LARAVEL_INSTALLER_URL}"; \
    echo "${LARAVEL_INSTALLER_SHA256}  /tmp/laravel-install.sh" | sha256sum -c -; \
    LARAVEL_CLI_NO_MODIFY_PATH=1 LARAVEL_CLI_DISABLE_UPDATE=1 sh /tmp/laravel-install.sh; \
    rm -f /tmp/laravel-install.sh

ENV PATH=/home/app/.laravel/bin:${PATH}

# Make sure "laravel" is the new Laravel CLI and not the legacy Composer installer.
RUN laravel --version | tee /dev/stderr | grep -q '^Laravel CLI'

EXPOSE 8000 5173 2345
ENTRYPOINT ["/usr/local/lib/laravel-go/entrypoint.dev.sh"]
CMD ["laravel", "dev"]

# =============================================================================
# builder: installs dependencies from the lockfiles, then compiles the frontend
# assets and the Go binary. Nothing from this stage except the build output
# reaches the production image.
# =============================================================================
FROM toolchain AS builder

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

ARG TARGETARCH
# CGO is disabled because the framework and its default dependencies are pure Go
# (pgx, go-redis). Set CGO_ENABLED=1 if a future dependency needs cgo; this stage
# already has the C toolchain and the runtime image has libc.
ARG CGO_ENABLED=0

WORKDIR /src

COPY go.mod go.sum ./
RUN --mount=type=cache,target=/go/pkg/mod \
    go mod download && go mod verify

COPY package.json package-lock.json ./
RUN --mount=type=cache,target=/npm-cache \
    npm ci

COPY . .
RUN mkdir -p storage/app/private storage/app/public storage/framework/sessions storage/logs

RUN npm run build

RUN --mount=type=cache,target=/go/pkg/mod \
    --mount=type=cache,target=/go/build-cache \
    CGO_ENABLED="${CGO_ENABLED}" GOOS=linux GOARCH="${TARGETARCH}" \
    go build -trimpath -buildvcs=false -ldflags="-s -w" -o /build/app .

# =============================================================================
# production: runtime only. No Go, Node.js, npm, compilers, Laravel CLI, git,
# Delve or source code. This is the last stage, so a plain `docker build .`
# produces the production image.
# =============================================================================
FROM base AS production

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

ARG APP_UID=10001
ARG APP_GID=10001
ARG VERSION=unknown
ARG REVISION=unknown
ARG BUILD_DATE=unknown

LABEL org.opencontainers.image.title="Laravel Go application" \
      org.opencontainers.image.version="${VERSION}" \
      org.opencontainers.image.revision="${REVISION}" \
      org.opencontainers.image.created="${BUILD_DATE}"

RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt,sharing=locked \
    set -eux; \
    apt-get update; \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends supervisor

# Safe defaults baked into the image; the compose file sets the rest.
ENV APP_ENV=production \
    APP_DEBUG=false \
    APP_BASE_PATH=/app \
    SERVER_HOST=0.0.0.0 \
    SERVER_PORT=8000 \
    PYTHONDONTWRITEBYTECODE=1 \
    SERVER_STOP_TIMEOUT=30 \
    WORKER_STOP_TIMEOUT=120 \
    QUEUE_WORKER_ARGS=

WORKDIR /app

# Code and assets are owned by root and read-only for the application user.
# Only storage/ is writable.
COPY --from=builder /build/app /app/app
COPY --from=builder /src/public /app/public
COPY --from=builder --chown=${APP_UID}:${APP_GID} /src/storage /app/storage

COPY docker/supervisor/supervisord.conf /etc/supervisor/supervisord.conf
COPY --chmod=0755 docker/supervisor/exit-on-fatal.sh /usr/local/lib/laravel-go/supervisor-exit-on-fatal.sh
COPY --chmod=0755 docker/scripts/lib.sh docker/scripts/entrypoint.prod.sh docker/scripts/healthcheck.sh docker/scripts/migrate.sh /usr/local/lib/laravel-go/

USER ${APP_UID}:${APP_GID}

EXPOSE 8000
STOPSIGNAL SIGTERM
ENTRYPOINT ["/usr/local/lib/laravel-go/entrypoint.prod.sh"]
CMD ["supervisord", "-n", "-c", "/etc/supervisor/supervisord.conf"]
