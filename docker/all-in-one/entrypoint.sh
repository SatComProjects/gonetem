#!/usr/bin/env bash
set -euo pipefail

DATA_DIR="${GONETEM_DATA_DIR:-/data}"
CONFIG_FILE="${GONETEM_CONFIG_FILE:-/etc/gonetem/config.yaml}"
PULL_MODE="${GONETEM_PULL_IMAGES:-core}"
VERBOSE="${GONETEM_VERBOSE:-0}"
DOCKERD_TIMEOUT="${GONETEM_DOCKERD_TIMEOUT:-60}"
DOCKERD_LOG="${GONETEM_DOCKERD_LOG:-${DATA_DIR}/dockerd.log}"
DOCKERD_STORAGE_DRIVER="${GONETEM_DOCKERD_STORAGE_DRIVER:-overlay2}"
IMAGE_VERSION="${GONETEM_IMAGE_VERSION:-0.6.0}"

CORE_IMAGES=(
  "mroy31/gonetem-frr:${IMAGE_VERSION}"
  "mroy31/gonetem-host:${IMAGE_VERSION}"
  "mroy31/gonetem-server:${IMAGE_VERSION}"
  "mroy31/gonetem-ovs:${IMAGE_VERSION}"
  "jariassuarez/sgnt:satellite"
  "jariassuarez/sgnt:ground-station"
)

EXTRA_IMAGES=(
  "mroy31/gonetem-bmv2:${IMAGE_VERSION}"
)

DOCKERD_PID=""
SERVER_PID=""
SHUTTING_DOWN=0

log() {
  printf '[gonetem-entrypoint] %s\n' "$*" >&2
}

stop_pid() {
  local name="$1"
  local pid="$2"
  if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
    log "Stopping ${name} (pid ${pid})..."
    kill -TERM "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  fi
}

cleanup() {
  if [[ "$SHUTTING_DOWN" -eq 1 ]]; then
    return
  fi
  SHUTTING_DOWN=1
  stop_pid "gonetem-server" "$SERVER_PID"
  stop_pid "dockerd" "$DOCKERD_PID"
}

on_signal() {
  cleanup
  exit 0
}

trap on_signal SIGTERM SIGINT
trap cleanup EXIT

prepare_dirs() {
  mkdir -p "${DATA_DIR}/workdir" "${DATA_DIR}/certs" /run/netns
}

apply_sysctls() {
  if [[ -f /etc/sysctl.d/99-custom-network.conf ]]; then
    sysctl -p /etc/sysctl.d/99-custom-network.conf >/dev/null 2>&1 || true
  fi
}

start_dockerd() {
  rm -f /var/run/docker.pid /run/docker.pid 2>/dev/null || true
  mkdir -p "$(dirname "${DOCKERD_LOG}")"
  log "Starting inner dockerd (storage-driver=${DOCKERD_STORAGE_DRIVER})..."
  dockerd --storage-driver="${DOCKERD_STORAGE_DRIVER}" >"${DOCKERD_LOG}" 2>&1 &
  DOCKERD_PID=$!

  local elapsed=0
  while ! docker info >/dev/null 2>&1; do
    if ! kill -0 "$DOCKERD_PID" 2>/dev/null; then
      log "ERROR: inner dockerd exited prematurely. Check ${DOCKERD_LOG}."
      cat "${DOCKERD_LOG}" >&2 || true
      exit 1
    fi
    if (( elapsed >= DOCKERD_TIMEOUT )); then
      log "ERROR: inner dockerd did not become ready within ${DOCKERD_TIMEOUT}s."
      exit 1
    fi
    sleep 1
    elapsed=$((elapsed + 1))
  done
  log "Inner dockerd is ready."
}

cleanup_stale_containers() {
  local stale
  stale="$(docker ps -aq --filter status=exited --filter 'name=^/ntm' 2>/dev/null || true)"
  if [[ -n "$stale" ]]; then
    log "Removing stale exited GoNetEm containers..."
    # shellcheck disable=SC2086
    docker rm -f $stale >/dev/null 2>&1 || true
  fi
}

pull_images() {
  local images=()
  case "${PULL_MODE}" in
    none)
      log "Skipping node image pull (GONETEM_PULL_IMAGES=none)."
      return
      ;;
    core)
      images=("${CORE_IMAGES[@]}")
      ;;
    all)
      images=("${CORE_IMAGES[@]}" "${EXTRA_IMAGES[@]}")
      ;;
    *)
      log "WARNING: unknown GONETEM_PULL_IMAGES='${PULL_MODE}'; defaulting to 'core'."
      images=("${CORE_IMAGES[@]}")
      ;;
  esac

  for img in "${images[@]}"; do
    if docker image inspect "$img" >/dev/null 2>&1; then
      log "Image already cached: ${img}"
    else
      log "Pulling node image: ${img}..."
      docker pull "$img"
    fi
  done
}

prepare_dirs
apply_sysctls
start_dockerd
cleanup_stale_containers
pull_images

SERVER_ARGS=(-conf-file "${CONFIG_FILE}")
if [[ "${VERBOSE}" == "1" || "${VERBOSE}" == "true" ]]; then
  SERVER_ARGS+=(-verbose)
fi

log "Starting gonetem-server (config=${CONFIG_FILE})..."
gonetem-server "${SERVER_ARGS[@]}" "$@" &
SERVER_PID=$!

wait "$SERVER_PID"
