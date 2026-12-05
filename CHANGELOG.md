# Changelog

All notable changes to Wirequill are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.1.0] - 2026-12-05

### Added

- `protoc` compiler plugin (`wirequill`, with `protoc-gen-wirequill`, `protoc-gen-proto`, and `protoc-gen-grpc` symlinks) written in Bend 2.
- Proto3 code generator supporting all scalar types, open numeric enums, explicit `optional` fields, packed and unpacked `repeated` fields, `map<K, V>` (with scalar and message values and string or non-string keys), `oneof` unions, nested and mutually recursive message graphs (including `google/protobuf/struct.proto`), and `preserve_unknown` wire pass-through.
- Generator options `module=NAME` and `preserve_unknown`.
- gRPC-over-HTTP/2 (`h2c`) client and server code generation for unary, server-streaming (buffered and incremental via `.StreamingHandlers`/`.accept_streaming`), client-streaming, and bidirectional RPCs.
- Hardened `grpc_runtime.bend` transport with unary client timeout stream cancellation (`RST_STREAM(CANCEL)`), gRPC-over-HTTP/2 `RST_STREAM` error code mapping, and explicit zero-duration `grpc-timeout` deadline expiration (`DEADLINE_EXCEEDED`).
- CLI flags `--version` (`-V`) and `--help` (`-h`) with non-zero exit and usage diagnostics on unknown arguments.
- End-to-end integration test suite (`bend test.bend`), GitHub Actions CI workflow, and Linux `x86_64` GitHub Release workflow.
