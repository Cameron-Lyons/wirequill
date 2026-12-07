#!/usr/bin/env bash
# Static guards for CI/release drift. Error messages name the fix.
# Past mistakes this catches:
# - 1227b2d raised CI macOS timeout-minutes to 35 but left release.yml at 25
# - Bend/protoc pins and the proof-module list were copy-pasted four times
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "${ROOT}"
# shellcheck disable=SC1091
source "${ROOT}/tools/ci/toolchain.env"

fail() {
  printf 'verify-static.sh: %s\n' "$*" >&2
  exit 1
}

require_contains() {
  local file="$1" needle="$2" hint="$3"
  if ! grep -Fq "${needle}" "${file}"; then
    fail "${file} must ${hint}"
  fi
}

forbid_pattern() {
  local file="$1" pattern="$2" hint="$3"
  if grep -E -q "${pattern}" "${file}"; then
    fail "${file} still has ${hint}"
  fi
}

for wf in .github/workflows/ci.yml .github/workflows/release.yml; do
  [[ -f "${wf}" ]] || fail "missing ${wf}"
  require_contains "${wf}" 'tools/ci/install-toolchain.sh' \
    "call tools/ci/install-toolchain.sh instead of inlining Bend/protoc download pins"
  require_contains "${wf}" 'tools/ci/proof-check.sh' \
    "call tools/ci/proof-check.sh instead of inlining the pure-module loop"
  require_contains "${wf}" 'tools/ci/verify-static.sh' \
    "run tools/ci/verify-static.sh so pin/timeout drift fails in CI"
  forbid_pattern "${wf}" 'BEND_VERSION:' \
    "inline BEND_VERSION; keep pins only in tools/ci/toolchain.env"
  forbid_pattern "${wf}" 'PROTOC_VERSION:' \
    "inline PROTOC_VERSION; keep pins only in tools/ci/toolchain.env"
  forbid_pattern "${wf}" 'for mod in main\.bend' \
    "an inline proof-module loop; use tools/ci/proof-modules.txt via proof-check.sh"
done

macos_timeouts="$(
  awk '
    /runs-on:[[:space:]]*macos-/ { in_macos=1; next }
    in_macos && /timeout-minutes:[[:space:]]*[0-9]+/ {
      if (match($0, /[0-9]+/)) print substr($0, RSTART, RLENGTH)
      in_macos=0
    }
    in_macos && /^[[:space:]]*[a-zA-Z0-9_-]+:/ && $0 !~ /timeout-minutes/ && $0 !~ /^[[:space:]]+#/ {
      # left the job header without seeing timeout-minutes
    }
  ' .github/workflows/ci.yml .github/workflows/release.yml
)"
[[ -n "${macos_timeouts}" ]] || fail "could not find macOS job timeout-minutes in workflows"

while IFS= read -r t; do
  [[ -n "${t}" ]] || continue
  if [[ "${t}" != "${MACOS_JOB_TIMEOUT_MINUTES}" ]]; then
    fail "macOS job timeout-minutes is ${t}, but tools/ci/toolchain.env sets MACOS_JOB_TIMEOUT_MINUTES=${MACOS_JOB_TIMEOUT_MINUTES}. Set every macos-* job timeout-minutes to ${MACOS_JOB_TIMEOUT_MINUTES} (release.yml drifted to 25 after CI moved to 35 in 1227b2d)."
  fi
done <<< "${macos_timeouts}"

linux_timeouts="$(
  awk '
    /runs-on:[[:space:]]*ubuntu-/ { in_linux=1; next }
    in_linux && /timeout-minutes:[[:space:]]*[0-9]+/ {
      if (match($0, /[0-9]+/)) print substr($0, RSTART, RLENGTH)
      in_linux=0
    }
  ' .github/workflows/ci.yml .github/workflows/release.yml
)"
# Release publish job is intentionally shorter; only compare build/verify jobs (>=20).
while IFS= read -r t; do
  [[ -n "${t}" ]] || continue
  if [[ "${t}" -ge 20 && "${t}" != "${LINUX_JOB_TIMEOUT_MINUTES}" ]]; then
    fail "linux verify/build timeout-minutes is ${t}, but tools/ci/toolchain.env sets LINUX_JOB_TIMEOUT_MINUTES=${LINUX_JOB_TIMEOUT_MINUTES}."
  fi
done <<< "${linux_timeouts}"

readme_line="$(grep -E 'for m in .+\.bend' README.md | head -n 1 || true)"
[[ -n "${readme_line}" ]] || fail "README.md is missing the pure-module proof-check loop; keep it and sync it with tools/ci/proof-modules.txt"

readme_mods="$(
  printf '%s\n' "${readme_line}" \
    | sed -E 's/.*for m in //; s/; do.*//' \
    | tr ' ' '\n' \
    | grep -E '\.bend$' || true
)"
file_mods="$(
  grep -E '^[A-Za-z0-9_./-]+\.bend$' tools/ci/proof-modules.txt || true
)"
if [[ "$(printf '%s\n' "${readme_mods}" | sort)" != "$(printf '%s\n' "${file_mods}" | sort)" ]]; then
  fail "README.md proof-check module list diverges from tools/ci/proof-modules.txt. Update both together."
fi

while IFS= read -r mod || [[ -n "${mod}" ]]; do
  case "${mod}" in
    ''|\#*) continue ;;
  esac
  [[ -f "${mod}" ]] || fail "tools/ci/proof-modules.txt lists missing file ${mod}"
done < tools/ci/proof-modules.txt

if [[ ! -d tools/ci/checks ]]; then
  fail "missing tools/ci/checks (add guard scripts here; verify-static.sh runs them)"
fi
shopt -s nullglob
for check in tools/ci/checks/*.sh; do
  # shellcheck disable=SC1090
  bash "${check}"
done

echo "verify-static.sh: CI pin, timeout, and proof-module guards passed."
