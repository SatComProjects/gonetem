# syntax=docker/dockerfile:1

ARG GO_IMAGE=golang:1.27.4-bookworm
ARG DEBIAN_IMAGE=debian:bookworm-slim

# ---------------------------------------------------------------------------
# Build static gonetem-server and gonetem-console binaries
# ---------------------------------------------------------------------------
FROM ${GO_IMAGE} AS builder

WORKDIR /src

COPY go.mod go.sum VERSION ./
RUN go mod download

COPY cmd ./cmd
COPY internal ./internal

RUN VERSION="$(tr -d '[:space:]' < VERSION)" && \
    CGO_ENABLED=0 go build \
      -ldflags "-s -w -X github.com/satcomprojects/gonetem/internal/options.VERSION=${VERSION}" \
      -o /out/gonetem-server ./cmd/gonetem-server && \
    CGO_ENABLED=0 go build \
      -ldflags "-s -w -X github.com/satcomprojects/gonetem/internal/options.VERSION=${VERSION}" \
      -o /out/gonetem-console ./cmd/gonetem-console

# ---------------------------------------------------------------------------
# All-in-one DinD runtime (dockerd + gonetem-server)
# ---------------------------------------------------------------------------
FROM ${DEBIAN_IMAGE} AS runtime

ENV GONETEM_DATA_DIR=/data \
    GONETEM_CONFIG_FILE=/etc/gonetem/config.yaml \
    GONETEM_PULL_IMAGES=core \
    GONETEM_VERBOSE=0 \
    GONETEM_DOCKERD_TIMEOUT=60 \
    GONETEM_DOCKERD_STORAGE_DRIVER=overlay2

# Install Docker Engine (DinD) and networking/namespace runtime tools.
RUN apt-get update && \
    apt-get install -y --no-install-recommends \
      ca-certificates \
      curl \
      gnupg \
      iproute2 \
      iptables \
      kmod \
      procps \
      tcpdump \
      tini \
      util-linux && \
    install -m 0755 -d /etc/apt/keyrings && \
    curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc && \
    chmod a+r /etc/apt/keyrings/docker.asc && \
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian bookworm stable" \
      > /etc/apt/sources.list.d/docker.list && \
    apt-get update && \
    apt-get install -y --no-install-recommends \
      containerd.io \
      docker-ce \
      docker-ce-cli && \
    rm -rf /var/lib/apt/lists/*

COPY --from=builder /out/gonetem-server /usr/local/bin/gonetem-server
COPY --from=builder /out/gonetem-console /usr/local/bin/gonetem-console
COPY docker/all-in-one/config.yaml /etc/gonetem/config.yaml
COPY conf/99-custom-network.conf /etc/sysctl.d/99-custom-network.conf
COPY docker/all-in-one/entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod +x /usr/local/bin/entrypoint.sh

VOLUME ["/var/lib/docker", "/data"]
EXPOSE 10110

HEALTHCHECK --interval=30s --timeout=5s --start-period=120s --retries=3 \
  CMD docker info >/dev/null 2>&1 && bash -c 'exec 3<>/dev/tcp/127.0.0.1/10110' || exit 1

ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/entrypoint.sh"]
