# Changelog

All notable changes to Wirequill are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.0.0] - 2026-12-05

### Added

- Canonical Proto3 JSON codecs (`to_json`, `from_json`, `from_json_with`, `to_json_value`, `from_json_value`) generated on all proto3 messages alongside a pure, proof-checked JSON runtime (`json_runtime.bend` — zero `@unsafe`, passes `bend json_runtime.bend --check-only` with `ALL PROOFS CHECK`). Supports `lowerCamelCase` output, `lowerCamelCase` + snake_case + `FieldDescriptorProto.json_name` input, omission of default singular fields, explicit `null` handling, 64-bit integer string encoding, exact IEEE 754 `float`/`double` shortest-roundtrip formatting/parsing including `"NaN"`/`"Infinity"`/`"-Infinity"`, standard and URL-safe Base64 `bytes`, enum name/integer mapping, `repeated`, `map<K,V>` (including integer and bool keys), `oneof` duplicate-branch rejection, nested/recursive messages, `ignore_unknown`, and all 16 canonical Well-Known Types (`Timestamp`, `Duration`, `Struct`, `Value`, `ListValue`, `FieldMask`, `Empty`, and all nine `*Value` wrappers).
- Self-contained, Wirequill-owned HTTP/2 (RFC 9113), HPACK (RFC 7541), and native socket/TLS/zlib transport (`hpack.bend`, `h2_wire.bend`, `h2_conn.bend`, `transport.bend`, `effs/transport.{c,js}`), replacing the external unnamed-hash `bend-kube-runtime` dependency.
- Native TLS (`h2s`) and mutual TLS (mTLS) via `dlopen` OpenSSL (`GR.serve_tls`, `GR.connect_h2s`, `GR.TlsServerConfig`, `GR.TlsClientConfig`) with TLS 1.2+, ALPN `"h2"`, server SAN/IP hostname verification, and client-certificate validation with zero extra link flags.
- `gzip` message compression (`GR.CallOptions.with_gzip`, `GR.ServeOptions.with_gzip`, `dlopen` `libz` with decompression bomb protection), `*-bin` binary metadata helpers and `grpc-status-details-bin` (`GR.ResponseMeta.bin_header`/`status_details`, `GR.ServerReply.with_bin_header`/`err_with_details`), and configurable send/receive message size limits beyond 4 MiB.
- HTTP/2 connection lifecycle primitives: graceful `GOAWAY` server draining (`GR.ServerHandle.shutdown`), `PING` probes (`GR.ping`), background keepalive monitoring (`GR.keepalive`), and exponential-backoff reconnection (`GR.reconnect`, `GR.reconnect_h2s`, `GR.reconnect_h2c`, `GR.reconnect_unix`).
- Expanded bidirectional Python `grpcio` + `google.protobuf.json_format` interoperability suite (`tests/grpc_interop.py`, `tests/grpc/external_interop.bend`, `tests/proto/json_interop_cli.bend`) covering `h2c`, `h2s` TLS, `h2s` mTLS, `gzip`, `*-bin`/`grpc-status-details-bin`, 4.5 MiB payloads, multiplexed concurrent deadline cancellations on a shared connection, graceful `GOAWAY` draining, `PING`, and ProtoJSON WKT/scalar parity.
- Deterministic seeded adversarial fuzz and property test suite (`tests/fuzz.bend`) hammering protobuf wire decoding, ProtoJSON parsing/codecs, HPACK decoding, and HTTP/2 frame/state-machine parsing, plus a pure codec and framing throughput benchmark (`tests/benchmark.bend`).

### Fixed

- Added RFC 9113 §5.1 closed/reset stream tracking in `h2_wire.bend` so late in-flight peer frames arriving after local stream cancellation (`RST_STREAM`) are ignored cleanly without desynchronizing HPACK tables or flow control.
- Fixed empty response header/trailer handling (`H2.hdrs_none`) and made HTTP/2 byte-list helpers tail-recursive so payloads larger than 4 MiB transfer without stack overflow.

### Changed

- Froze the `1.0.0` API and SemVer stability policy, bumped CLI `--version` to `wirequill 1.0.0`, updated `package.bend` and `tools/embed.bend` to ship `json_runtime.bend` and the Wirequill-owned HTTP/2/TLS modules (supporting `runtime_package=cameron-lyons-wirequill@1.0.0.0`), added pure `--check-only` and fuzzing steps to `.github/workflows/ci.yml` and `.github/workflows/release.yml`, and included `THIRD_PARTY_NOTICES.md` in release tarballs.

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
