# Wirequill

Wirequill is a `protoc` compiler plugin and self-contained runtime written in Bend 2 that generates typed proto3 binary wire codecs, canonical Proto3 JSON codecs (including all 16 Well-Known Types), and gRPC-over-HTTP/2 (`h2s` TLS/mTLS, `h2c`, and Unix domain sockets) clients and server dispatchers for all four RPC shapes.

## Build and generate

From the repository root, run `bend build.bend`. The build driver embeds the support modules, compiles `build/wirequill`, and creates `build/protoc-gen-wirequill` for plugin discovery. The tested toolchain is Bend 2.0.40 with its native compiler and protoc 36.2 on Linux `x86_64` and macOS `arm64`. The plugin reads and writes the plugin protocol through `/dev/stdin` and `/dev/stdout`. Bend fetches its two pinned codec libraries (`bend-kit-protobuf@0.2.2.0` and `bend-kit-bytes@0.3.3.1`) on the first build; Wirequill has zero external unnamed-hash dependencies.

For an input file named `service.proto` in the current directory and an existing output directory named `generated`, run `protoc -I . --plugin=./build/protoc-gen-wirequill --wirequill_out=generated service.proto`. A requested schema containing a service also produces gRPC bindings.

With `<repo>/build` on `PATH`, protoc finds Wirequill automatically and the `--plugin` argument is optional. The build also supplies `protoc-gen-proto` and `protoc-gen-grpc`, so existing `--proto_out` and `--grpc_out` commands work. Run `./build/wirequill --version` (`-V`) to print `wirequill 1.0.0` or `./build/wirequill --help` (`-h`) for CLI usage; invoking the binary with no arguments runs the `protoc` plugin on `/dev/stdin` and `/dev/stdout`, and unknown CLI arguments print a usage error to stderr and exit non-zero. To try the examples, run `bend tests/fixtures.bend inputs` with an empty `inputs` directory, then use `-I inputs` and `fixture.proto`, `wkt.proto`, or `echo.proto` in the command above.

Generate related root files in one invocation so they share the same Bend types. By default, Wirequill writes `schema.bend` with messages and enums from the proto3 import closure and service stubs for the requested roots, and copies `runtime.bend`, `message_values.bend`, `json_runtime.bend`, and, for services, Wirequill’s self-contained HTTP/2 + TLS + gRPC transport modules (`hpack.bend`, `h2_wire.bend`, `transport.bend`, `h2_conn.bend`, `grpc_runtime.bend`, and `effs/transport.{c,js}`) beside the schema. To share the runtime modules from BendHub instead of copying sibling files into every output directory, pass `runtime_package=cameron-lyons-wirequill@1.0.0.0` (or a pinned `0x<hex>` package hash); the repository root includes `package.bend` exporting all runtime modules (`Runtime`, `MessageValues`, `JsonRuntime`, `Hpack`, `H2Wire`, `Transport`, `H2Conn`, `GrpcRuntime`).

| Generator option | Effect |
| --- | --- |
| `module=NAME` | Writes `NAME.bend`. Choose a distinct module name for each independent invocation that shares an output directory. The name must be a single identifier and the support module names (`runtime`, `message_values`, `json_runtime`, `hpack`, `h2_wire`, `transport`, `h2_conn`, `grpc_runtime`) are reserved. |
| `preserve_unknown` | Adds a final `unknown_fields: List<&2, R.Field>` member to every generated message, including nested messages and map entries. Decoding and re-encoding retains unrecognized wire fields, including groups and known field numbers with a different wire type. |
| `runtime_package=PKG` | Imports `runtime.bend`, `message_values.bend`, `json_runtime.bend`, and (when services exist) `grpc_runtime.bend` and `h2_conn.bend` from BendHub package `PKG` (`<name>@<a>.<b>.<c>.<d>`, such as `cameron-lyons-wirequill@1.0.0.0`, or `0x<hex>`) instead of copying sibling support files into the output directory. |

For example, `--wirequill_opt=module=orders,preserve_unknown --wirequill_out=generated` writes `generated/orders.bend`. Regenerating with the same module name replaces that schema. Separate schema modules each define their own types for shared imports.

## Messages and Canonical ProtoJSON

The example declares `demo.Value` with one `uint32` field. A sibling Bend module can use its generated binary wire and ProtoJSON codecs directly:

```bend
import Base
import ./schema.bend as S

def wire_roundtrip() -> Maybe<&2, S.PB_demo_Value>:
  do Maybe<&2, S.PB_demo_Value>:
    bytes : List<&2, U32> <- S.PB_demo_Value.encode(S.PB_demo_Value{42})
    S.PB_demo_Value.decode(bytes)

def json_roundtrip() -> Result<&2, &2, String, S.PB_demo_Value>:
  S.PB_demo_Value.from_json(S.PB_demo_Value.to_json(S.PB_demo_Value{42}))
```

Every generated proto3 message exposes:

- **Binary wire**: `.default()`, `.encode(value)`, `.encode_checked(value)`, and `.decode(bytes)` returning `Maybe`. Invalid wire data, out-of-range byte values, and invalid text return `None{}`.
- **Canonical ProtoJSON**: `.to_json(msg) -> String`, `.from_json(json) -> Result<&2, &2, String, Msg>`, `.from_json_with(ignore_unknown, json)`, `.to_json_value(msg) -> J.Json`, and `.from_json_value(ignore_unknown, val)`.

| Proto3 | Generated Bend representation | Canonical ProtoJSON mapping |
| --- | --- | --- |
| 32-bit integers | `U32` (signed held as two’s-complement bits) | JSON number (accepts JSON number or decimal/exponent string) |
| 64-bit integers | `R.Word64{hi, lo}` (two’s-complement for signed) | Quoted JSON string (accepts string or integer JSON input) |
| `float`, `double` | `F32`, or `R.Word64{hi, lo}` (IEEE 754 bits) | Shortest-roundtrip JSON number, plus `"NaN"`, `"Infinity"`, `"-Infinity"` |
| `bool`, `string`, `bytes` | `Bool`, `String`, `List<&2, U32>` | JSON bool/string; `bytes` as standard Base64 (accepts standard & URL-safe) |
| Enum | Typed numeric wrapper with `.value_NAME()` | Enum name string (numeric fallback for unknown values; accepts name or int) |
| Embedded message or explicit `optional` | `Maybe<&2, T>` | Present values emitted (even zero/empty); `null` accepted as unset |
| `repeated` | `List<&2, T>` | JSON array (`null` accepted as empty; omitted when empty) |
| `map<K,V>` | Bend `Map` of typed entry records | JSON object with stringified keys (including int/bool keys) |
| `oneof` | Optional discriminated union per group | Active branch emitted (even default value); duplicate non-null branches rejected |

Canonical Proto3 JSON details implemented in pure, proof-checked `json_runtime.bend` (zero `@unsafe`):

- **Field names**: Emits `lowerCamelCase` (or explicit `FieldDescriptorProto` `json_name` when set); accepts `lowerCamelCase`, original proto `snake_case`, and explicit `json_name` on input.
- **Defaults & unknown fields**: Omits singular default/zero fields (preserving present `proto3 optional` fields and active `oneof` branches); accepts explicit `null` as unset/default; strictly rejects unknown fields/enum names in `.from_json` and skips them in `.from_json_with(True{}, ...)`.
- **All 16 Well-Known Types** (recognized by full proto name): `google.protobuf.Timestamp` (RFC 3339 with 0/3/6/9 fractional digits and `Z` / `±HH:MM` offsets), `google.protobuf.Duration` (`"1.500s"`, parsing `"1.5s"`/`"-3600.5s"`), `google.protobuf.Struct` / `Value` / `ListValue` (native JSON object/value/array, preserving explicit JSON `null` values), `google.protobuf.FieldMask` (camelCase comma-separated string), `google.protobuf.Empty` (`{}`), and all nine `google.protobuf.*Value` wrappers (`BoolValue`, `Int32Value`, `Int64Value`, `UInt32Value`, `UInt64Value`, `FloatValue`, `DoubleValue`, `StringValue`, `BytesValue` -> unwrapped JSON scalar / `null`).

Qualified type names start with `PB_`. Package and nesting separators become underscores, and literal underscores become `_0`. Field labels use `f_` and oneof slots use `o_`. Constructor arguments follow descriptor field order, with the oneof slots at the end. Import `runtime.bend` as `R` to construct 64-bit values and `json_runtime.bend` as `J` to manipulate `J.Json` values directly.

Singular embedded messages merge repeated wire occurrences. By default, typed decoders discard unknown wire fields; use `preserve_unknown` when an older application must pass newer wire fields through. Recursive message graphs use `@unsafe` adapters for forward calls that Bend’s termination checker cannot certify. Generated types and RPC signatures use proto3 declarations. A proto3 root may import proto2 or Editions files for custom options; requesting those files as roots or using their types in a generated field or RPC produces a diagnostic. The plugin accepts requests up to 64 MiB and descriptor nesting up to 128 messages.

## gRPC

For `rpc Say(Value) returns (Value)` on `demo.Echo`, the client call is `S.PB_demo_Echo.call.Say(conn, S.PB_demo_Value{42}, 3000)`. Here `conn` is a Wirequill HTTP/2 connection channel (`Chan(H2.H2Msg)`) created with `GR.connect_h2s`, `GR.connect_h2c`, `GR.connect_unix`, or `H2.H2io.client`, and the timeout is in milliseconds. The result is `IO(Result<&2, &2, GR.GStatus, S.PB_demo_Value>)`. The canonical path is available as `S.PB_demo_Echo.path.Say()`.

| RPC shape | Client `.call` input and result payload | Server handler after `GR.Context` |
| --- | --- | --- |
| Unary | One request → one response | Takes one request and returns one response |
| Server streaming | One request → ordered list of responses | Takes one request and returns a list or writes responses incrementally |
| Client streaming | List of requests → one response | Reads requests incrementally and returns one response |
| Bidirectional | List of requests → ordered list of responses | Reads requests and writes responses incrementally |

For incremental server streaming, call `.stream.Method(~ResultType, conn, request, consume, timeout_ms)`. The consumer receives an `IO(GR.Read<Response>)` and can process the first message while the server is still working. When a service declares at least one server-streaming RPC, Wirequill also generates `.StreamingHandlers` and `.accept_streaming` so the server can send replies incrementally through a `GR.Write<Response>`.

For an interactive upload or bidirectional call, use `.exchange.Method(~ResultType, conn, interact, timeout_ms)`. The callback receives a `GR.Write<Request>` and an `IO(GR.Read<Response>)`. Sending one message returns the writer for the next send. Finishing with `GR.GStatus{0, ""}` closes the request side. A read yields `Item{value, next}`, `End{}`, or `Refused{status}`. The client can receive a reply before sending its next request.

### Metadata, binary headers (`*-bin`), and status details

To configure `:authority`, attach custom request metadata (ASCII or raw binary `*-bin`), enable `gzip` compression, raise or lower message size limits, and inspect response initial headers and trailing metadata (including on non-OK gRPC statuses), pass `GR.CallOptions` (`GR.CallOptions.default`, `.with_authority`, `.with_header`, `.with_bin_header`, `.with_metadata`, `.with_gzip`, `.with_compression`, `.with_max_recv_size`, `.with_max_send_size`) to the generated metadata-aware client entry points:

- `.call_with_options.Method(conn, request, options)` → `IO(GR.ResponseOutcome(ResultPayload))` (`Result<&2, &2, GR.CallError, GR.CallResult<T>>`), where both `GR.CallResult{value, meta}` and `GR.CallError{status, meta}` carry `GR.ResponseMeta{headers, trailers}`.
- `.stream_with_options.Method(~A, conn, request, consume, options)` and `.exchange_with_options.Method(~A, conn, interact, options)` deliver `IO(GR.MetaRead<Response>)` (`MetaItem{value, headers, next}`, `MetaEnd{meta}`, `MetaRefused{error}`) so streaming callers see initial response headers on the first message and trailers at stream completion.
- Inspect received ASCII headers/trailers with `GR.ResponseMeta.header`, `.headers_for`, `.trailer`, `.trailers_for`, and raw `*-bin` Base64-decoded byte values with `GR.ResponseMeta.bin_header`, `.bin_headers_for`, `.bin_trailer`, `.bin_trailers_for`, `GR.ResponseMeta.status_details`, `GR.CallError.status_details`, and on the server with `GR.Context.header`, `.headers_for`, `.authority`, `.bin_header`, and `.bin_headers_for`.

On the server, start a server with `GR.serve(~handle, listener)`, `GR.serve_with_options(~handle, listener, serve_opts)`, or `GR.serve_tls(~handle, listener, tls_cfg, serve_opts)`. Standard handlers use `.accept` / `.accept_streaming` (and `.dispatch` for `GR.GCall`); metadata-aware handlers use `.accept_meta(S.PB_demo_Echo.MetaHandlers{...}, call)` (or `.dispatch_meta`), returning `IO(GR.ServerReply<Resp>)` (`.ok`, `.err`, `.err_with_details`, `.plain`, `.with_header`, `.with_bin_header`, `.with_trailer`, `.with_bin_trailer`, `.with_status_details`) or writing through `GR.MetaWrite<Resp>` (`send_headers`, `send`, `finish(status, trailers)`, or `GR.write_list_meta`).

All custom header names, header values, `*-bin` Base64 encodings, and `:authority` strings are validated before transmission: pseudo-header injection, reserved HTTP/2 and gRPC framing headers, uppercase header names, CR/LF/NUL/control characters, leading or trailing spaces in values, invalid Base64 on `*-bin` headers, and malformed `:authority` values are rejected cleanly (`INVALID_ARGUMENT` on the client, `INTERNAL` on the server).

### Native HTTP/2, TLS (`h2s` + mTLS), `gzip`, limits, and lifecycle

Wirequill owns and bundles its complete HTTP/2 (RFC 9113) + HPACK (RFC 7541) + gRPC transport with zero external unnamed-hash runtime dependencies:

- **TLS (`h2s`) & mTLS**: `GR.serve_tls` and `GR.connect_h2s` (`GR.TlsServerConfig.with_pem`, `.with_mtls_pem`, `GR.TlsClientConfig.default`, `.with_ca_pem`, `.with_mtls_pem`) load OpenSSL dynamically via `dlopen` (no extra link flags on Linux or macOS), enforce TLS 1.2+, negotiate ALPN `"h2"`, verify server SAN/IP hostnames and CA trust chains, and support optional mutual TLS client certificates. Cleartext `h2c` over TCP (`GR.connect_h2c`) and Unix domain sockets (`GR.connect_unix`) remain fully supported.
- **RFC 9113 §5.1 closed/reset stream tracking**: Locally reset streams (such as concurrent client deadline cancellations on a shared connection) are tracked so in-flight late `HEADERS`/`DATA`/`RST_STREAM`/`WINDOW_UPDATE` frames are ignored cleanly while keeping HPACK dynamic tables and flow control synchronized.
- **`gzip` message compression**: Opt in per call via `GR.CallOptions.with_gzip` or per server via `GR.ServeOptions.with_gzip` (negotiated via `grpc-encoding: gzip` and `grpc-accept-encoding: identity,gzip`, loaded via `dlopen` `libz` with strict decompression bomb limits).
- **Configurable message size limits**: Default 4 MiB receive and send limits, configurable per call (`GR.CallOptions.with_max_recv_size`, `.with_max_send_size`) and per server (`GR.ServeOptions.with_max_recv_size`, `.with_max_send_size`) for payloads larger or smaller than 4 MiB.
- **Graceful shutdown, keepalive, and reconnect**: `GR.serve_with_options` and `GR.serve_tls` return a `GR.ServerHandle`; `GR.ServerHandle.shutdown(handle, drain_timeout_ms)` stops accepting, sends HTTP/2 `GOAWAY`, and waits for active streams to complete cleanly. Clients can probe connections with `GR.ping(conn, timeout_ms)`, run a background HTTP/2 `PING` monitor with `GR.keepalive(conn, interval_ms, timeout_ms)`, and retry connection setup with exponential backoff via `GR.reconnect`, `GR.reconnect_h2s`, `GR.reconnect_h2c`, or `GR.reconnect_unix`.

[Example schemas](tests/fixtures.bend) · [ProtoJSON + WKT tests](tests/proto/json_roundtrip.bend) · [Handlers and client calls](tests/grpc/roundtrip.bend) · [TLS/gzip/limits/lifecycle tests](tests/grpc/transport_v1.bend) · [External Python `grpcio` + ProtoJSON interop](tests/grpc_interop.py)

## Verification, Fuzzing, and Benchmarks

- **Full self-contained test suite**: Run `bend test.bend` from the project root (no Python `grpcio` required). It builds Wirequill, checks the generator and its imports with `--check-only`, exercises all three plugin names through `protoc`, verifies `runtime_package=` generation and validation, compares two independent generations byte for byte, runs binary wire + ProtoJSON/WKT + unknown-field tests, and runs in-process HTTP/2 Unix, TCP `h2c`, and native TLS `h2s`/mTLS gRPC suites.
- **Pure module proof checks (`--check-only`)**: Every pure module passes Bend’s type, linearity, and termination checker with `ALL PROOFS CHECK` (zero `@unsafe`):
  ```bash
  for m in main.bend runtime.bend message_values.bend json_runtime.bend hpack.bend h2_wire.bend options.bend tests/fuzz.bend tests/benchmark.bend; do
    bend "$m" --check-only
  done
  ```
  (Modules importing `transport.bend` — generated service schemas and `package.bend` — bind foreign C effects in `effs/transport.c`, so `--check-only` reports `SOME PROOFS FAIL` on those foreign-effect declarations while all Bend definitions type-check and compile natively.)
- **Deterministic adversarial fuzz & property suite**: Compile and run [tests/fuzz.bend](tests/fuzz.bend) (`bend tests/fuzz.bend -o /tmp/wirequill-fuzz && /tmp/wirequill-fuzz`) to hammer `runtime.bend` wire decoding, `json_runtime.bend` JSON/scalar/WKT codecs, `hpack.bend`, and `h2_wire.bend` framing/state machines with seeded malformed, truncated, boundary, and generated round-trip inputs.
- **External bidirectional interop**: Install `grpcio` and `grpcio-tools` in a virtual environment and run `python3 tests/grpc_interop.py`. It tests **both directions** (Bend client → Python `grpcio` server and Python `grpcio` client → Bend server) over `h2c`, `h2s` TLS, and `h2s` mTLS (including rejection of missing/untrusted client certificates), covering all four RPC shapes, `gzip` compression, `*-bin` metadata and `grpc-status-details-bin`, 4.5 MiB payloads (>4 MiB limit), multiplexed concurrent deadline cancellations on one shared connection, graceful `GOAWAY` draining, `PING`, and bidirectional ProtoJSON cross-checks against `google.protobuf.json_format.MessageToJson` and `Parse`.
- **Pure codec & framing benchmarks**: Run [tests/benchmark.bend](tests/benchmark.bend) (`bend tests/benchmark.bend -o /tmp/wirequill-bench && /tmp/wirequill-bench`). Representative native results on Linux `x86_64` (Bend 2.0.40, Clang):

| Workload | Throughput (5,000 ops) |
| --- | --- |
| Protobuf wire encode + decode (6 fields) | ~238,000 ops/s (21 ms) |
| ProtoJSON stringify + parse (nested object) | ~102,000 ops/s (49 ms) |
| ProtoJSON IEEE 754 double + RFC 3339 Timestamp + Base64 round-trip | ~15,600 ops/s (319 ms) |
| HPACK stateful encode + decode (9 gRPC headers, Huffman) | ~49,500 ops/s (101 ms) |
| HTTP/2 frame encode + streaming decode (256B DATA) | ~76,900 ops/s (65 ms) |

GitHub Actions runs **Verify Wirequill (linux-x86_64)** on `ubuntu-26.04` (Clang 23, `bend test.bend`, all pure `--check-only` proofs, `tests/fuzz.bend`, and `tests/grpc_interop.py`) and **Verify Wirequill (darwin-arm64)** on `macos-15` (Apple Clang, `bend test.bend`, pure `--check-only` proofs, and `tests/fuzz.bend`), verifying SHA-256 digests of pinned Bend 2.0.40 and protoc 36.2 on both platforms. [CI workflow](.github/workflows/ci.yml) · [Release workflow](.github/workflows/release.yml)

The Bend CLI runs the byte-stream helper with `bend-kit-process@0.5.2.1` to avoid a native compilation issue in that dependency on glibc 2.44; the plugin and generated bindings are tested as native executables.

## Stability policy (v1.0.0)

Starting with `v1.0.0`, Wirequill follows [Semantic Versioning 2.0.0](https://semver.org/spec/v2.0.0.html):

- **Guaranteed stable across `1.x`**: CLI flags (`--version`/`-V`, `--help`/`-h`), `protoc` plugin options (`module=`, `preserve_unknown`, `runtime_package=`), generated Bend type/field/oneof/enum naming (`PB_*`, `f_*`, `o_*`), generated binary wire methods (`.default`, `.encode`, `.encode_checked`, `.decode`), generated ProtoJSON methods (`.to_json`, `.from_json`, `.from_json_with`, `.to_json_value`, `.from_json_value`), generated gRPC client/server entry points (`.call`, `.stream`, `.exchange`, `*_with_options`, `.Handlers`, `.StreamingHandlers`, `.MetaHandlers`, `.accept*`, `.dispatch*`), and public `GR.*` / `J.*` / `R.*` runtime APIs.
- **Additive minor releases (`1.y.0`)**: New optional helpers, generator flags, and backwards-compatible runtime functions may be added without breaking existing generated schemas or callers.
- **Breaking changes (`2.0.0`)**: Any breaking change to generated code signatures, wire/JSON semantics, or public runtime APIs requires a major version bump.

## Dependencies and attribution

The generated codecs use `bend-kit-protobuf@0.2.2.0` and `bend-kit-bytes@0.3.3.1` (zero external unnamed-hash dependencies). Wirequill owns its ProtoJSON, HTTP/2, HPACK, TLS, zlib, and gRPC transport modules directly (see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for MIT attribution of adapted HTTP/2/HPACK/socket framing code). [Wire codec](https://github.com/paymog/bend-kit/tree/main/protobuf) · [Official plugin protocol](https://github.com/protocolbuffers/protobuf/blob/main/src/google/protobuf/compiler/plugin.proto)

## License

Wirequill is available under the [MIT License](LICENSE).
