#!/usr/bin/env bash
# Install the pinned Bend + protoc releases from tools/ci/toolchain.env into
# the current working directory (CI uses ${{ runner.temp }}).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck disable=SC1091
source "${ROOT}/tools/ci/toolchain.env"

os="$(uname -s)"
arch="$(uname -m)"
case "${os}:${arch}" in
  Linux:x86_64)
    bend_asset="bend-${BEND_VERSION}-linux-x64.tar.gz"
    bend_sha="${BEND_SHA256_LINUX_X64}"
    protoc_asset="protoc-${PROTOC_VERSION}-linux-x86_64.zip"
    protoc_sha="${PROTOC_SHA256_LINUX_X86_64}"
    checksum() { sha256sum --check --strict; }
    ;;
  Darwin:arm64)
    bend_asset="bend-${BEND_VERSION}-darwin-arm64.tar.gz"
    bend_sha="${BEND_SHA256_DARWIN_ARM64}"
    protoc_asset="protoc-${PROTOC_VERSION}-osx-aarch_64.zip"
    protoc_sha="${PROTOC_SHA256_OSX_AARCH64}"
    checksum() { shasum -a 256 -c -; }
    ;;
  *)
    echo "install-toolchain.sh: unsupported platform ${os}/${arch}." >&2
    echo "Add SHA pins to tools/ci/toolchain.env and a case arm here." >&2
    exit 1
    ;;
esac

curl -fsSL --retry 3 -o bend.tar.gz \
  "https://github.com/bendlang/bend/releases/download/v${BEND_VERSION}/${bend_asset}"
curl -fsSL --retry 3 -o protoc.zip \
  "https://github.com/protocolbuffers/protobuf/releases/download/v${PROTOC_VERSION}/${protoc_asset}"
printf '%s  %s\n' "${bend_sha}" bend.tar.gz "${protoc_sha}" protoc.zip | checksum
tar -xzf bend.tar.gz
unzip -q protoc.zip -d protoc
if [[ -n "${GITHUB_PATH:-}" ]]; then
  printf '%s\n' "${PWD}/bend/bin" "${PWD}/protoc/bin" >> "${GITHUB_PATH}"
fi
