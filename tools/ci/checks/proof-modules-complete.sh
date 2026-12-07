#!/usr/bin/env bash
# Fail when a pure root/tool module is missing from tools/ci/proof-modules.txt.
# Past mistake: README claimed every pure module is --check-only'd, but the CI
# list omitted model/request/response/descriptors/descriptor_wire/messages/services
# (and the build/test/tool drivers), so new pure modules were easy to skip.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
cd "${ROOT}"

listed="$(grep -E '^[A-Za-z0-9_./-]+\.bend$' tools/ci/proof-modules.txt | sort -u)"

# Modules that import foreign transport effects and are expected to report
# SOME PROOFS FAIL under --check-only.
impure_root=(
  package.bend
  grpc_runtime.bend
  h2_conn.bend
  transport.bend
)

is_impure_root() {
  local f="$1"
  local x
  for x in "${impure_root[@]}"; do
    if [[ "${f}" == "${x}" ]]; then
      return 0
    fi
  done
  return 1
}

missing=()
for f in *.bend; do
  if is_impure_root "${f}"; then
    continue
  fi
  if ! grep -Fxq "${f}" <<< "${listed}"; then
    missing+=("${f}")
  fi
done

for f in tools/*.bend; do
  if ! grep -Fxq "${f}" <<< "${listed}"; then
    missing+=("${f}")
  fi
done

if ((${#missing[@]} > 0)); then
  printf 'proof-modules-complete.sh: pure module(s) missing from tools/ci/proof-modules.txt:\n' >&2
  printf '  %s\n' "${missing[@]}" >&2
  printf 'Add each path to tools/ci/proof-modules.txt and the README proof-check loop, or if the module imports transport foreign effects, add it to the impure_root list in this script.\n' >&2
  exit 1
fi

for f in "${impure_root[@]}"; do
  if grep -Fxq "${f}" <<< "${listed}"; then
    printf 'proof-modules-complete.sh: %s is impure (foreign transport effects) but is listed in tools/ci/proof-modules.txt. Remove it; --check-only reports SOME PROOFS FAIL.\n' "${f}" >&2
    exit 1
  fi
done

echo "proof-modules-complete.sh: every pure root/tool module is listed."
