#!/usr/bin/env bash
# Run `bend --check-only` on every module listed in tools/ci/proof-modules.txt.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "${ROOT}"

if ! command -v bend >/dev/null 2>&1; then
  echo "proof-check.sh: bend not on PATH. Install with tools/ci/install-toolchain.sh first." >&2
  exit 1
fi

while IFS= read -r mod || [[ -n "${mod}" ]]; do
  case "${mod}" in
    ''|\#*) continue ;;
  esac
  if [[ ! -f "${mod}" ]]; then
    echo "proof-check.sh: missing module ${mod} (listed in tools/ci/proof-modules.txt)." >&2
    exit 1
  fi
  echo "Checking ${mod}..."
  bend "${mod}" --check-only
done < "${ROOT}/tools/ci/proof-modules.txt"
