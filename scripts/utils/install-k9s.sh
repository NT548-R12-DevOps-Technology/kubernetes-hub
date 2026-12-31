#!/usr/bin/env bash
set -euo pipefail

# Install or upgrade k9s CLI on Linux / WSL2 (amd64 / arm64)
# Usage:
#   ./scripts/utils/install-k9s.sh            # install latest (skip if already installed)
#   ./scripts/utils/install-k9s.sh --force    # reinstall / upgrade to latest
#   K9S_VERSION=v0.50.6 ./scripts/utils/install-k9s.sh --force

FORCE=false
if [[ "${1:-}" == "--force" ]]; then
  FORCE=true
fi

if command -v k9s >/dev/null 2>&1 && [[ "${FORCE}" != "true" ]]; then
  echo "[k9s] Already installed: $(command -v k9s)"
  k9s version --short 2>/dev/null || k9s version
  echo "[k9s] Pass --force to upgrade/reinstall."
  exit 0
fi

OS="$(uname -s)"
if [[ "${OS}" != "Linux" ]]; then
  echo "[k9s] Unsupported OS: ${OS}. This script targets Linux/WSL2." >&2
  exit 1
fi

ARCH_RAW="$(uname -m)"
case "${ARCH_RAW}" in
  x86_64|amd64)   ARCH="amd64" ;;
  aarch64|arm64)  ARCH="arm64" ;;
  *)
    echo "[k9s] Unsupported architecture: ${ARCH_RAW}" >&2
    exit 1
    ;;
esac

if [[ -n "${K9S_VERSION:-}" ]]; then
  VERSION="${K9S_VERSION}"
else
  # Resolve latest tag via HTTP redirect (avoids GitHub REST API rate limits)
  LATEST_URL="$(curl -fsSLI -o /dev/null -w '%{url_effective}' https://github.com/derailed/k9s/releases/latest)"
  VERSION="${LATEST_URL##*/}"
  if [[ -z "${VERSION}" || "${VERSION}" != v* ]]; then
    echo "[k9s] Failed to resolve latest release version (got '${VERSION}')." >&2
    exit 1
  fi
fi

TARBALL="k9s_Linux_${ARCH}.tar.gz"
DOWNLOAD_URL="https://github.com/derailed/k9s/releases/download/${VERSION}/${TARBALL}"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TMP_DIR}"' EXIT

echo "[k9s] Downloading ${VERSION} (${ARCH})..."
curl -fL --progress-bar "${DOWNLOAD_URL}" -o "${TMP_DIR}/${TARBALL}"

echo "[k9s] Extracting..."
tar -xzf "${TMP_DIR}/${TARBALL}" -C "${TMP_DIR}" k9s

INSTALL_DIR="/usr/local/bin"
if [[ -w "${INSTALL_DIR}" ]]; then
  install -m 0755 "${TMP_DIR}/k9s" "${INSTALL_DIR}/k9s"
elif command -v sudo >/dev/null 2>&1; then
  sudo install -m 0755 "${TMP_DIR}/k9s" "${INSTALL_DIR}/k9s"
else
  INSTALL_DIR="${HOME}/.local/bin"
  mkdir -p "${INSTALL_DIR}"
  install -m 0755 "${TMP_DIR}/k9s" "${INSTALL_DIR}/k9s"
  echo "[k9s] Installed to ${INSTALL_DIR}/k9s (ensure ${INSTALL_DIR} is in PATH)."
fi

echo "[k9s] Installed successfully:"
"${INSTALL_DIR}/k9s" version --short 2>/dev/null || "${INSTALL_DIR}/k9s" version

cat <<'EOF'

Quick usage for 3 clusters:
  KUBECONFIG=~/.kube/config-dev     k9s -n dev
  KUBECONFIG=~/.kube/config-staging k9s -n staging
  KUBECONFIG=~/.kube/config-prod    k9s -n prod

Tip inside k9s:
  :app          -> Argo CD Applications (live Sync/Health)
  :pods         -> Pods in current namespace
  <Shift+F>     -> Port-forward
  <l>           -> Stream logs
  <?>           -> Help / shortcuts
EOF
