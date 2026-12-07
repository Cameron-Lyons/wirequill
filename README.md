# Wirequill

Wirequill is a `protoc` compiler plugin and runtime written in Bend 2. It generates typed proto3 binary wire codecs, canonical ProtoJSON codecs with all 16 Well-Known Types, and gRPC-over-HTTP/2 clients and server dispatchers for all four RPC shapes. Supported transports are `h2s` with TLS and mTLS, `h2c`, and Unix domain sockets.

## Build and generate

From the repository root, run `bend build.bend`. The build driver embeds the support modules, compiles `build/wirequill`, and creates `build/protoc-gen-wirequill` for plugin discovery. The tested toolchain is Bend 2.0.40 with its native compiler and protoc 36.2 on Linux `x86_64` and macOS `arm64`. The plugin reads and writes the plugin protocol through `/dev/stdin` and `/dev/stdout`. Bend fetches its two pinned codec libraries, `bend-kit-protobuf@0.2.2.0` and `bend-kit-bytes@0.3.3.1`, on the first build. Wirequill has zero external unnamed-hash dependencies.

For an input file named `service.proto` in the current directory and an existing output directory named `generated`, run `protoc -I . --plugin=./build/protoc-gen-wirequill --wirequill_out=generated service.proto`. A requested schema containing a service also produces gRPC bindings.

With `<repo>/build` on `PATH`, `protoc` finds Wirequill without `--plugin`. The build also supplies `protoc-gen-proto` and `protoc-gen-grpc`, so existing `--proto_out` and `--grpc_out` commands work. Run `./build/wirequill --version` or `-V` to print `wirequill 1.0.0`, and run `./build/wirequill --help` or `-h` for CLI usage. Running the binary with no arguments runs the `protoc` plugin on `/dev/stdin` and `/dev/stdout`. Unknown CLI arguments print a usage error to stderr and exit non-zero. To try the examples, run `bend tests/fixtures.bend inputs` with an empty `inputs` directory, then pass `-I inputs` with `fixture.proto`, `wkt.proto`, or `echo.proto` in the command above.

Generate related root files in one invocation so they share the same Bend types. By default, Wirequill writes `schema.bend` with messages and enums from the proto3 import closure and service stubs for the requested roots. It copies `runtime.bend`, `message_values.bend`, and `json_runtime.bend` beside the schema. When services are present, it also copies the HTTP/2, TLS, and gRPC transport modules: `hpack.bend`, `h2_wire.bend`, `transport.bend`, `h2_conn.bend`, `grpc_runtime.bend`, and `effs/transport.{c,js}`. To share the runtime modules from BendHub instead of copying sibling files into every output directory, pass `runtime_package=cameron-lyons-wirequill@1.0.0.0` or a pinned `0x<hex>` package hash. The repository root includes `package.bend`, which exports `Runtime`, `MessageValues`, `JsonRuntime`, `Hpack`, `H2Wire`, `Transport`, `H2Conn`, and `GrpcRuntime`.

| Generator option | Effect |
| --- | --- |
| `module=NAME` | Writes `NAME.bend`. Choose a distinct module name for each independent invocation that shares an output directory. The name must be a single identifier, and the support module names `runtime`, `message_values`, `json_runtime`, `hpack`, `h2_wire`, `transport`, `h2_conn`, and `grpc_runtime` are reserved. |
| `preserve_unknown` | Adds a final `unknown_fields: List<&2, R.Field>` member to every generated message, including nested messages and map entries. Decoding and re-encoding retains unrecognized wire fields, including groups and known field numbers with a different wire type. |
| `runtime_package=PKG` | Imports `runtime.bend`, `message_values.bend`, `json_runtime.bend`, and, when services exist, `grpc_runtime.bend` and `h2_conn.bend` from BendHub package `PKG` instead of copying sibling support files. `PKG` accepts `<name>@<a>.<b>.<c>.<d>`, such as `cameron-lyons-wirequill@1.0.0.0`, or `0x<hex>`. |

For example, `--wirequill_opt=module=orders,preserve_unknown --wirequill_out=generated` writes `generated/orders.bend`. Regenerating with the same module name replaces that schema. Separate schema modules each define their own types for shared imports.

## Messages and canonical ProtoJSON

The example declares `demo.Value` with one `uint32` field. A sibling Bend module can call its generated binary wire and ProtoJSON codecs directly:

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

Every generated proto3 message exposes these codec methods:

- **Binary wire.** `.default()`, `.encode(value)`, `.encode_checked(value)`, and `.decode(bytes)` return `Maybe`. Invalid wire data, out-of-range byte values, and invalid text return `None{}`.
- **Canonical ProtoJSON.** `.to_json(msg) -> String`, `.from_json(json) -> Result<&2, &2, String, Msg>`, `.from_json_with(ignore_unknown, json)`, `.to_json_value(msg) -> J.Json`, and `.from_json_value(ignore_unknown, val)`.

| Proto3 | Generated Bend representation | Canonical ProtoJSON mapping |
| --- | --- | --- |
| 32-bit integers | `U32`, holding signed values as two's-complement bits | JSON number; accepts JSON numbers or decimal and exponent strings |
| 64-bit integers | `R.Word64{hi, lo}`, using two's-complement for signed values | Quoted JSON string; accepts string or integer JSON input |
| `float`, `double` | `F32`, or `R.Word64{hi, lo}` IEEE 754 bits | Shortest-roundtrip JSON number, plus `"NaN"`, `"Infinity"`, and `"-Infinity"` |
| `bool`, `string`, `bytes` | `Bool`, `String`, `List<&2, U32>` | JSON bool or string; `bytes` as standard Base64, accepting standard and URL-safe input |
| Enum | Typed numeric wrapper with `.value_NAME()` | Enum name string, falling back to numbers for unknown values; accepts name or integer |
| Embedded message or explicit `optional` | `Maybe<&2, T>` | Emits present values, including zero and empty; accepts `null` as unset |
| `repeated` | `List<&2, T>` | JSON array; accepts `null` as empty and omits empty arrays |
| `map<K,V>` | Bend `Map` of typed entry records | JSON object with stringified keys, including integer and bool keys |
| `oneof` | Optional discriminated union per group | Emits active branch, including default values; rejects duplicate non-null branches |

`json_runtime.bend` implements canonical ProtoJSON in pure, proof-checked Bend with zero `@unsafe`:

- **Field names.** Encoders emit `lowerCamelCase`, or an explicit `FieldDescriptorProto` `json_name` when set. Decoders accept `lowerCamelCase`, original proto `snake_case`, and explicit `json_name`.
- **Defaults and unknown fields.** Encoders omit singular default or zero fields while keeping present `proto3 optional` fields and active `oneof` branches. Decoders accept explicit `null` as unset or default. `.from_json` rejects unknown fields and unknown enum names, while `.from_json_with(True{}, ...)` skips them.
- **All 16 Well-Known Types.** Wirequill recognizes them by full proto name. `google.protobuf.Timestamp` uses RFC 3339 with 0, 3, 6, or 9 fractional digits and `Z` or `±HH:MM` offsets. `google.protobuf.Duration` formats as `"1.500s"` and parses strings such as `"1.5s"` and `"-3600.5s"`. `google.protobuf.Struct`, `Value`, and `ListValue` map to native JSON objects, values, and arrays, keeping explicit JSON `null`. `google.protobuf.FieldMask` uses a camelCase comma-separated string, and `google.protobuf.Empty` maps to `{}`. The nine `google.protobuf.*Value` wrappers (`BoolValue`, `Int32Value`, `Int64Value`, `UInt32Value`, `UInt64Value`, `FloatValue`, `DoubleValue`, `StringValue`, and `BytesValue`) unwrap to JSON scalars or `null`.

Qualified type names start with `PB_`. Package and nesting separators become underscores, and literal underscores become `_0`. Field labels use `f_` and oneof slots use `o_`. Constructor arguments follow descriptor field order, with the oneof slots at the end. Import `runtime.bend` as `R` to construct 64-bit values and `json_runtime.bend` as `J` to manipulate `J.Json` values directly.

Singular embedded messages merge repeated wire occurrences. By default, typed decoders discard unknown wire fields. Pass `preserve_unknown` when an older application must forward newer wire fields. Recursive message graphs use `@unsafe` adapters for forward calls that Bend's termination checker cannot certify. Generated types and RPC signatures use proto3 declarations. A proto3 root may import proto2 or Editions files for custom options; requesting those files as roots or using their types in a generated field or RPC produces a diagnostic. The plugin accepts requests up to 64 MiB and descriptor nesting up to 128 messages.

## gRPC

For `rpc Say(Value) returns (Value)` on `demo.Echo`, the client call is `S.PB_demo_Echo.call.Say(conn, S.PB_demo_Value{42}, 3000)`. Here `conn` is a Wirequill HTTP/2 connection channel of type `Chan(H2.H2Msg)` created with `GR.connect_h2s`, `GR.connect_h2c`, `GR.connect_unix`, or `H2.H2io.client`, and the timeout is in milliseconds. The result is `IO(Result<&2, &2, GR.GStatus, S.PB_demo_Value>)`. The canonical path is `S.PB_demo_Echo.path.Say()`.

| RPC shape | Client `.call` input and result payload | Server handler after `GR.Context` |
| --- | --- | --- |
| Unary | One request, one response | Takes one request and returns one response |
| Server streaming | One request, ordered list of responses | Takes one request and returns a list or writes responses incrementally |
| Client streaming | List of requests, one response | Reads requests incrementally and returns one response |
| Bidirectional | List of requests, ordered list of responses | Reads requests and writes responses incrementally |

For incremental server streaming, call `.stream.Method(~ResultType, conn, request, consume, timeout_ms)`. The consumer receives an `IO(GR.Read<Response>)` and can process the first message while the server is still working. When a service declares at least one server-streaming RPC, Wirequill also generates `.StreamingHandlers` and `.accept_streaming` so the server can send replies incrementally through a `GR.Write<Response>`.

For an interactive upload or bidirectional call, use `.exchange.Method(~ResultType, conn, interact, timeout_ms)`. The callback receives a `GR.Write<Request>` and an `IO(GR.Read<Response>)`. Sending one message returns the writer for the next send. Finishing with `GR.GStatus{0, ""}` closes the request side. A read yields `Item{value, next}`, `End{}`, or `Refused{status}`. The client can receive a reply before sending its next request.

### Metadata, binary headers (`*-bin`), and status details

Build `GR.CallOptions` with `GR.CallOptions.default`, `.with_authority`, `.with_header`, `.with_bin_header`, `.with_metadata`, `.with_gzip`, `.with_compression`, `.with_max_recv_size`, and `.with_max_send_size`. Pass those options to the generated metadata-aware client entry points to configure `:authority`, attach ASCII or raw binary `*-bin` request metadata, enable `gzip` compression, change message size limits, and inspect initial response headers and trailing metadata, including on non-OK gRPC statuses:

- `.call_with_options.Method(conn, request, options)` returns `IO(GR.ResponseOutcome(ResultPayload))`, which is `Result<&2, &2, GR.CallError, GR.CallResult<T>>`. Both `GR.CallResult{value, meta}` and `GR.CallError{status, meta}` carry `GR.ResponseMeta{headers, trailers}`.
- `.stream_with_options.Method(~A, conn, request, consume, options)` and `.exchange_with_options.Method(~A, conn, interact, options)` deliver `IO(GR.MetaRead<Response>)` with `MetaItem{value, headers, next}`, `MetaEnd{meta}`, and `MetaRefused{error}`. Streaming callers receive initial response headers on the first message and trailers at stream completion.
- Inspect received ASCII headers and trailers on the client with `GR.ResponseMeta.header`, `.headers_for`, `.trailer`, and `.trailers_for`. Inspect Base64-decoded `*-bin` byte values with `GR.ResponseMeta.bin_header`, `.bin_headers_for`, `.bin_trailer`, `.bin_trailers_for`, `GR.ResponseMeta.status_details`, and `GR.CallError.status_details`. On the server, inspect request metadata with `GR.Context.header`, `.headers_for`, `.authority`, `.bin_header`, and `.bin_headers_for`.

Start a server with `GR.serve(~handle, listener)`, `GR.serve_with_options(~handle, listener, serve_opts)`, or `GR.serve_tls(~handle, listener, tls_cfg, serve_opts)`. Standard handlers use `.accept`, `.accept_streaming`, or `.dispatch` for `GR.GCall`. Metadata-aware handlers use `.accept_meta(S.PB_demo_Echo.MetaHandlers{...}, call)` or `.dispatch_meta`. They return `IO(GR.ServerReply<Resp>)` built with `.ok`, `.err`, `.err_with_details`, `.plain`, `.with_header`, `.with_bin_header`, `.with_trailer`, `.with_bin_trailer`, and `.with_status_details`, or write through `GR.MetaWrite<Resp>` using `send_headers`, `send`, `finish(status, trailers)`, or `GR.write_list_meta`.

Wirequill validates all custom header names, header values, `*-bin` Base64 encodings, and `:authority` strings before transmission. It rejects pseudo-header injection, reserved HTTP/2 and gRPC framing headers, uppercase header names, CR/LF/NUL and control characters, leading or trailing spaces in values, invalid Base64 on `*-bin` headers, and malformed `:authority` values. Validation failures return `INVALID_ARGUMENT` on the client and `INTERNAL` on the server.

### Native HTTP/2, TLS (`h2s` and mTLS), `gzip`, limits, and lifecycle

Wirequill bundles its own HTTP/2 (RFC 9113), HPACK (RFC 7541), and gRPC transport with zero external unnamed-hash runtime dependencies:

- **TLS (`h2s`) and mTLS.** `GR.serve_tls` and `GR.connect_h2s` use `GR.TlsServerConfig.with_pem`, `.with_mtls_pem`, `GR.TlsClientConfig.default`, `.with_ca_pem`, and `.with_mtls_pem`. They load OpenSSL dynamically through `dlopen` with no extra link flags on Linux or macOS, enforce TLS 1.2 or higher, negotiate ALPN `"h2"`, verify server SAN and IP hostnames and CA trust chains, and support optional mutual TLS client certificates. Cleartext `h2c` over TCP (`GR.connect_h2c`) and Unix domain sockets (`GR.connect_unix`) are also supported.
- **RFC 9113 section 5.1 closed and reset stream tracking.** Wirequill tracks locally reset streams, such as concurrent client deadline cancellations on a shared connection. It ignores late in-flight `HEADERS`, `DATA`, `RST_STREAM`, and `WINDOW_UPDATE` frames while keeping HPACK dynamic tables and flow control synchronized.
- **`gzip` message compression.** Opt in per call with `GR.CallOptions.with_gzip` or per server with `GR.ServeOptions.with_gzip`. Wirequill negotiates `grpc-encoding: gzip` and `grpc-accept-encoding: identity,gzip`, and loads `libz` through `dlopen` with decompression size limits.
- **Configurable message size limits.** Receive and send limits default to 4 MiB. Configure smaller or larger limits per call with `GR.CallOptions.with_max_recv_size` and `.with_max_send_size`, and per server with `GR.ServeOptions.with_max_recv_size` and `.with_max_send_size`.
- **Graceful shutdown, keepalive, and reconnect.** `GR.serve_with_options` and `GR.serve_tls` return a `GR.ServerHandle`. Calling `GR.ServerHandle.shutdown(handle, drain_timeout_ms)` stops accepting new connections, sends HTTP/2 `GOAWAY`, and waits for active streams to finish. Clients can probe connections with `GR.ping(conn, timeout_ms)`, run a background HTTP/2 `PING` monitor with `GR.keepalive(conn, interval_ms, timeout_ms)`, and retry connection setup with exponential backoff using `GR.reconnect`, `GR.reconnect_h2s`, `GR.reconnect_h2c`, or `GR.reconnect_unix`.

See [example schemas](tests/fixtures.bend), [ProtoJSON and Well-Known Type tests](tests/proto/json_roundtrip.bend), [handlers and client calls](tests/grpc/roundtrip.bend), [TLS and mTLS tests](tests/grpc/transport_v1.bend), [gzip and limit tests](tests/grpc/transport_v1_codec.bend), [metadata and lifecycle tests](tests/grpc/transport_v1_lifecycle.bend), and [external Python `grpcio` and ProtoJSON interop](tests/grpc_interop.py).

## Verification, fuzzing, and benchmarks

- **Self-contained test suite.** Run `bend test.bend` from the project root without Python `grpcio`. It builds Wirequill, checks the generator and its imports with `--check-only`, exercises all three plugin names through `protoc`, verifies `runtime_package=` generation and validation, and compares two independent generations byte for byte. It also runs binary wire, ProtoJSON, Well-Known Type, and unknown-field tests alongside in-process HTTP/2 Unix, TCP `h2c`, and native TLS `h2s` and mTLS gRPC suites.
- **Pure module proof checks (`--check-only`).** Every pure module has zero `@unsafe` and passes Bend's type, linearity, and termination checker with `ALL PROOFS CHECK`:
  ```
  for m in main.bend model.bend request.bend response.bend descriptors.bend descriptor_wire.bend messages.bend services.bend runtime.bend message_values.bend json_runtime.bend hpack.bend h2_wire.bend options.bend build.bend test.bend tools/host.bend tools/embed.bend tests/fuzz.bend tests/benchmark.bend; do
    bend "$m" --check-only
  done
  ```
  Modules importing `transport.bend`, including generated service schemas and `package.bend`, bind foreign C effects in `effs/transport.c`. Because of those foreign-effect declarations, `--check-only` reports `SOME PROOFS FAIL` on them, while all Bend definitions type-check and compile natively.
- **Deterministic fuzz and property suite.** Compile and run [tests/fuzz.bend](tests/fuzz.bend) with `bend tests/fuzz.bend -o /tmp/wirequill-fuzz && /tmp/wirequill-fuzz`. It tests `runtime.bend` wire decoding, `json_runtime.bend` JSON, scalar, and Well-Known Type codecs, `hpack.bend`, and `h2_wire.bend` framing and state machines with seeded malformed, truncated, boundary, and generated round-trip inputs.
- **External bidirectional interop.** Install `grpcio` and `grpcio-tools` in a virtual environment and run `python3 tests/grpc_interop.py`. It tests both directions, Bend client to Python `grpcio` server and Python `grpcio` client to Bend server, over `h2c`, `h2s` TLS, and `h2s` mTLS, including rejection of missing or untrusted client certificates. The suite covers all four RPC shapes, `gzip` compression, `*-bin` metadata and `grpc-status-details-bin`, 4.5 MiB payloads above the 4 MiB default limit, multiplexed concurrent deadline cancellations on one shared connection, graceful `GOAWAY` draining, `PING`, and bidirectional ProtoJSON cross-checks against `google.protobuf.json_format.MessageToJson` and `Parse`.
- **Pure codec and framing benchmarks.** Compile and run [tests/benchmark.bend](tests/benchmark.bend) with `bend tests/benchmark.bend -o /tmp/wirequill-bench && /tmp/wirequill-bench`. Representative native results on Linux `x86_64` using Bend 2.0.40 and Clang:

| Workload | Throughput (5,000 ops) |
| --- | --- |
| Protobuf wire encode + decode (6 fields) | ~238,000 ops/s (21 ms) |
| ProtoJSON stringify + parse (nested object) | ~102,000 ops/s (49 ms) |
| ProtoJSON IEEE 754 double + RFC 3339 Timestamp + Base64 round-trip | ~15,600 ops/s (319 ms) |
| HPACK stateful encode + decode (9 gRPC headers, Huffman) | ~49,500 ops/s (101 ms) |
| HTTP/2 frame encode + streaming decode (256B DATA) | ~76,900 ops/s (65 ms) |

GitHub Actions runs `Verify Wirequill (linux-x86_64)` on `ubuntu-26.04` with Clang 23 for `bend test.bend`, pure `--check-only` proofs, `tests/fuzz.bend`, and `tests/grpc_interop.py`. It also runs `Verify Wirequill (darwin-arm64)` on `macos-15` with Apple Clang for `bend test.bend`, pure `--check-only` proofs, and `tests/fuzz.bend`. Both jobs verify the SHA-256 digests of pinned Bend 2.0.40 and protoc 36.2 from [tools/ci/toolchain.env](tools/ci/toolchain.env), run [tools/ci/verify-static.sh](tools/ci/verify-static.sh) against workflow drift, and proof-check the modules in [tools/ci/proof-modules.txt](tools/ci/proof-modules.txt). See the [CI workflow](.github/workflows/ci.yml) and [release workflow](.github/workflows/release.yml).

The Bend CLI runs the byte-stream helper with `bend-kit-process@0.5.2.1` to avoid a native compilation issue in that dependency on glibc 2.44. The test suite runs the plugin and generated bindings as native executables.

## Stability policy (v1.0.0)

Starting with `v1.0.0`, Wirequill follows [Semantic Versioning 2.0.0](https://semver.org/spec/v2.0.0.html):

- **Stable across `1.x`.** CLI flags (`--version`, `-V`, `--help`, `-h`), `protoc` plugin options (`module=`, `preserve_unknown`, `runtime_package=`), generated Bend naming (`PB_*`, `f_*`, `o_*`), generated binary wire methods (`.default`, `.encode`, `.encode_checked`, `.decode`), generated ProtoJSON methods (`.to_json`, `.from_json`, `.from_json_with`, `.to_json_value`, `.from_json_value`), generated gRPC client and server entry points (`.call`, `.stream`, `.exchange`, `*_with_options`, `.Handlers`, `.StreamingHandlers`, `.MetaHandlers`, `.accept*`, `.dispatch*`), and public `GR.*`, `J.*`, and `R.*` runtime APIs.
- **Additive minor releases (`1.y.0`).** Minor releases may add optional helpers, generator flags, and backwards-compatible runtime functions without breaking existing generated schemas or callers.
- **Breaking changes (`2.0.0`).** Any breaking change to generated code signatures, wire or JSON semantics, or public runtime APIs requires a major version bump.

## Dependencies and attribution

The generated codecs use `bend-kit-protobuf@0.2.2.0` and `bend-kit-bytes@0.3.3.1`, with zero external unnamed-hash dependencies. Wirequill bundles its ProtoJSON, HTTP/2, HPACK, TLS, zlib, and gRPC transport modules directly. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for MIT attribution of adapted HTTP/2, HPACK, and socket framing code, plus the upstream [wire codec](https://github.com/paymog/bend-kit/tree/main/protobuf) and [official plugin protocol](https://github.com/protocolbuffers/protobuf/blob/main/src/google/protobuf/compiler/plugin.proto).

## License

Wirequill is available under the [MIT License](LICENSE).
