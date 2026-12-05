# Changelog

All notable changes to Wirequill are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.2.0] - 2026-12-05

### Added

- Configurable `:authority`, custom request metadata, and client access to response initial headers and trailing metadata (on both success and non-OK statuses) via `GR.CallOptions`, `GR.ResponseMeta`, `GR.CallResult`, `GR.CallError`, `GR.ResponseOutcome`, `GR.MetaRead`, and generated `.call_with_options`, `.stream_with_options`, and `.exchange_with_options` client methods across all four RPC shapes.
- Server-side request metadata lookup helpers (`GR.Context.header`, `GR.Context.headers_for`, `GR.Context.authority`) and custom response initial headers and trailing metadata via `GR.ServerReply`, `GR.MetaWrite`, `GR.write_list_meta`, and generated `.MetaHandlers`, `.route_meta`, `.accept_meta`, and `.dispatch_meta` entry points, while keeping all v0.1.0 `.call`, `.stream`, `.exchange`, `.Handlers`, `.StreamingHandlers`, `.accept`, `.accept_streaming`, and `.dispatch` APIs 100% backward compatible.
- HTTP/2 header and `:authority` validation in `grpc_runtime.bend` rejecting pseudo-header injection, reserved framing headers, uppercase names, CR/LF/NUL/control characters, leading/trailing spaces in values, and malformed `:authority` strings.
- Optional `runtime_package=<pkg>` generator option accepting Bend 2.0.40 BendHub package references (`<name>@<a>.<b>.<c>.<d>`, e.g. `cameron-lyons-wirequill@0.2.0.0`, or `0x<hex>`) to emit BendHub runtime imports instead of copying sibling runtime modules, plus root `package.bend` for publishing the shared runtime modules (`runtime.bend`, `message_values.bend`, `grpc_runtime.bend`) to BendHub.
- Bidirectional external gRPC over TCP/`h2c` interoperability test suite (`tests/grpc_interop.py` and `tests/grpc/external_interop.bend`) validating Wirequill against Python `grpcio` in both directions across unary, server-streaming, client-streaming, bidirectional streaming, custom metadata, custom `:authority`, percent-encoded error messages, and timeout cancellation, wired into CI.
- macOS `arm64` CI verification job (`verify-macos` on `macos-15`) and multi-platform release packaging (`linux-x86_64` and `darwin-arm64` tarballs with combined `SHA256SUMS`).

### Fixed

- Server-side `grpc-timeout` deadline expiration now tracks whether response headers were already sent and closes expired streams cleanly with gRPC status `DEADLINE_EXCEEDED` (Trailers-Only or trailing `HEADERS`) instead of resetting the stream with `RST_STREAM(CANCEL)`, eliminating client/server timeout status races with external gRPC clients such as Python `grpcio`.

### Changed

- Bumped CLI `--version` output to `wirequill 0.2.0`, added `runtime_package=PKG` to `--help`, and documented the cleartext `h2c` transport scope and `h2s` TLS readiness in `README.md`.

## [0.1.0] - 2026-12-05

### Added

- `protoc` compiler plugin (`wirequill`, with `protoc-gen-wirequill`, `protoc-gen-proto`, and `protoc-gen-grpc` symlinks) written in Bend 2.
- Proto3 code generator supporting all scalar types, open numeric enums, explicit `optional` fields, packed and unpacked `repeated` fields, `map<K, V>` (with scalar and message values and string or non-string keys), `oneof` unions, nested and mutually recursive message graphs (including `google/protobuf/struct.proto`), and `preserve_unknown` wire pass-through.
- Generator options `module=NAME` and `preserve_unknown`.
- gRPC-over-HTTP/2 (`h2c`) client and server code generation for unary, server-streaming (buffered and incremental via `.StreamingHandlers`/`.accept_streaming`), client-streaming, and bidirectional RPCs.
- Hardened `grpc_runtime.bend` transport with unary client timeout stream cancellation (`RST_STREAM(CANCEL)`), gRPC-over-HTTP/2 `RST_STREAM` error code mapping, and explicit zero-duration `grpc-timeout` deadline expiration (`DEADLINE_EXCEEDED`).
- CLI flags `--version` (`-V`) and `--help` (`-h`) with non-zero exit and usage diagnostics on unknown arguments.
- End-to-end integration test suite (`bend test.bend`), GitHub Actions CI workflow, and Linux `x86_64` GitHub Release workflow.
