#!/usr/bin/env bash
# Keep Wave 1 transport integration tests split across three binaries.
# Past mistake: 04cf7bf — one combined transport_v1 suite blew past ~5 GiB compile
# RAM on macOS CI. Re-merging the suites or letting any file grow unbounded risks
# the same OOM.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
cd "${ROOT}"

files=(
  tests/grpc/transport_v1.bend
  tests/grpc/transport_v1_codec.bend
  tests/grpc/transport_v1_lifecycle.bend
)

# Soft budget: pre-split combined suite was ~520 lines of body in one file; each
# split file is currently <300 lines. Fail well before a reunified mega-file.
max_lines=400

for f in "${files[@]}"; do
  if [[ ! -f "${f}" ]]; then
    printf 'transport-test-split.sh: missing %s. Keep the three Wave 1 transport suites as separate files (see commit 04cf7bf).\n' "${f}" >&2
    exit 1
  fi
  lines="$(wc -l < "${f}" | tr -d ' ')"
  if (( lines > max_lines )); then
    printf 'transport-test-split.sh: %s has %s lines (budget %s). Split further or move helpers out so macOS CI compile RAM stays under ~7 GiB (04cf7bf).\n' "${f}" "${lines}" "${max_lines}" >&2
    exit 1
  fi
done

suite=tests/suite.bend
for f in "${files[@]}"; do
  base="$(basename "${f}")"
  if ! grep -Fq "${base}" "${suite}"; then
    printf 'transport-test-split.sh: %s does not invoke %s. Wire each split suite from run_grpc_v1 so coverage is not dropped when files stay split.\n' "${suite}" "${base}" >&2
    exit 1
  fi
done

# Detect accidental re-fork of proto+grpc groups that 1227b2d made sequential
# for macOS RAM/CPU. Comment-only is weak; forbidding concurrent forks of both
# groups is the structural rule.
if grep -n 'IO.fork' "${suite}" | grep -E 'run_proto_tests|run_grpc_roundtrip' >/dev/null 2>&1 \
  || { grep -q 'IO.fork(Unit, run_proto_tests' "${suite}" && grep -q 'IO.fork(Unit, run_grpc_roundtrip' "${suite}"; }; then
  printf 'transport-test-split.sh: %s forks proto and grpc integration groups concurrently. Run them sequentially (1227b2d) so smaller CI runners do not OOM.\n' "${suite}" >&2
  exit 1
fi

echo "transport-test-split.sh: Wave 1 transport suites stay split and suite wiring is intact."
