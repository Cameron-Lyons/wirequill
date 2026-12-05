# Wirequill

Wirequill generates Bend types and binary codecs for proto3, plus gRPC clients and server dispatchers for all four RPC shapes. The protoc plugin, generated code, runtime adapters, build driver, and test suite are written in Bend.

## Build and generate

From the repository root, run `bend build.bend`. The build driver embeds the support modules, compiles `build/wirequill`, and creates `build/protoc-gen-wirequill` for plugin discovery. The tested toolchain is Bend 2.0.40 with its native compiler and protoc 36.2 on Linux `x86_64` and macOS `arm64`. The plugin reads and writes the plugin protocol through `/dev/stdin` and `/dev/stdout`. Bend fetches its pinned libraries on the first build.

For an input file named `service.proto` in the current directory and an existing output directory named `generated`, run `protoc -I . --plugin=./build/protoc-gen-wirequill --wirequill_out=generated service.proto`. A requested schema containing a service also produces gRPC bindings.

With `<repo>/build` on `PATH`, protoc finds Wirequill automatically and the `--plugin` argument is optional. The build also supplies `protoc-gen-proto` and `protoc-gen-grpc`, so existing `--proto_out` and `--grpc_out` commands work. Run `./build/wirequill --version` (`-V`) to print the plugin version or `./build/wirequill --help` (`-h`) for CLI usage; invoking the binary with no arguments runs the `protoc` plugin on `/dev/stdin` and `/dev/stdout`, and unknown CLI arguments print a usage error to stderr and exit non-zero. To try the examples, run `bend tests/fixtures.bend inputs` with an empty `inputs` directory, then use `-I inputs` and either `fixture.proto` or `echo.proto` in the command above.

Generate related root files in one invocation so they share the same Bend types. By default, Wirequill writes `schema.bend` with messages and enums from the proto3 import closure and service stubs for the requested roots, and copies `runtime.bend`, `message_values.bend`, and, for services, Wirequill’s self-contained HTTP/2 + TLS + gRPC transport modules (`hpack.bend`, `h2_wire.bend`, `transport.bend`, `h2_conn.bend`, `grpc_runtime.bend`, and `effs/transport.{c,js}`) beside the schema. To share the runtime modules from BendHub instead of copying sibling files into every output directory, pass `runtime_package=cameron-lyons-wirequill@0.2.0.0` (or a pinned `0x<hex>` package hash); the repository root includes `package.bend` exporting all runtime modules.

| Generator option | Effect |
| --- | --- |
| `module=NAME` | Writes `NAME.bend`. Choose a distinct module name for each independent invocation that shares an output directory. The name must be a single identifier and the support module names are reserved. |
| `preserve_unknown` | Adds a final `unknown_fields: List<&2, R.Field>` member to every generated message, including nested messages and map entries. Decoding and re-encoding retains unrecognized fields, including groups and known field numbers with a different wire type. |
| `runtime_package=PKG` | Imports `runtime.bend`, `message_values.bend`, and (when services exist) `grpc_runtime.bend` and `h2_conn.bend` from BendHub package `PKG` (`<name>@<a>.<b>.<c>.<d>`, such as `cameron-lyons-wirequill@0.2.0.0`, or `0x<hex>`) instead of copying sibling support files into the output directory. |

For example, `--wirequill_opt=module=orders,preserve_unknown --wirequill_out=generated` writes `generated/orders.bend`. Regenerating with the same module name replaces that schema. Separate schema modules each define their own types for shared imports.

## Messages

The example declares `demo.Value` with one `uint32` field. A sibling Bend module can use its generated type directly.

```bend
import Base
import ./schema.bend as S

def example() -> Maybe<&2, S.PB_demo_Value>:
  do Maybe<&2, S.PB_demo_Value>:
    bytes : List<&2, U32> <- S.PB_demo_Value.encode(S.PB_demo_Value{42})
    S.PB_demo_Value.decode(bytes)
```

Every message has `.default()`, `.encode(value)`, and `.decode(bytes)`. Both conversions return `Maybe`. Invalid wire data, out-of-range byte values, and invalid text can return `None{}`. The equivalent `.encode_checked(value)` is used by the stubs.

| Proto3 | Generated Bend representation |
| --- | --- |
| 32-bit integers | `U32`, with signed values held as two’s-complement bits |
| 64-bit integers | `R.Word64{hi, lo}`, with signed values held as two’s-complement bits |
| `float`, `double` | `F32`, or `R.Word64{hi, lo}` holding the IEEE 754 double bits |
| `bool`, `string`, `bytes` | `Bool`, `String`, `List<&2, U32>` |
| Enum | Typed numeric wrapper with a `.value_NAME()` function per declared constant. Unknown numeric values survive decoding. |
| Embedded message or explicit `optional` | `Maybe<&2, T>` retains presence, including present zero and empty values. |
| `repeated` | `List<&2, T>` in wire order. Numeric fields accept packed and unpacked occurrences. |
| `map<K,V>` | Bend `Map` of typed entry records. The entry’s `.key(entry)` gives the lookup string. Duplicate keys keep the last entry. |
| `oneof` | One optional discriminated union per group. Its constructor identifies the selected field, including a selected default value. |

Qualified type names start with `PB_`. Package and nesting separators become underscores, and literal underscores become `_0`. Field labels use `f_` and oneof slots use `o_`. Constructor arguments follow descriptor field order, with the oneof slots at the end. Import the generated `runtime.bend` as `R` to construct a 64-bit value.

Singular embedded messages merge repeated wire occurrences. By default, typed decoders discard unknown fields. Use `preserve_unknown` when an older application must pass newer fields through. It preserves their values and relative order. Known fields are emitted first, and the encoder may normalize their binary representation.

Recursive message graphs use `@unsafe` adapters for forward calls that Bend’s termination checker cannot certify. Generated types and RPC signatures use proto3 declarations. A proto3 root may import proto2 or Editions files for custom options. Requesting those files as roots or using their types in a generated field or RPC produces a diagnostic. The plugin accepts requests up to 64 MiB and descriptor nesting up to 128 messages.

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

To configure `:authority`, attach custom request metadata (ASCII or raw binary `*-bin`), configure compression or message size limits, and inspect response initial headers and trailing metadata (including on non-OK gRPC statuses), pass `GR.CallOptions` (constructed with `GR.CallOptions{authority, metadata, timeout_ms}` or built with `GR.CallOptions.default`, `.with_authority`, `.with_header`, `.with_bin_header`, `.with_metadata`, `.with_gzip`, `.with_compression`, `.with_max_recv_size`, `.with_max_send_size`) to the generated metadata-aware client entry points:

- `.call_with_options.Method(conn, request, options)` → `IO(GR.ResponseOutcome(ResultPayload))` (`Result<&2, &2, GR.CallError, GR.CallResult<T>>`), where both `GR.CallResult{value, meta}` and `GR.CallError{status, meta}` carry `GR.ResponseMeta{headers, trailers}`.
- `.stream_with_options.Method(~A, conn, request, consume, options)` and `.exchange_with_options.Method(~A, conn, interact, options)` deliver `IO(GR.MetaRead<Response>)` (`MetaItem{value, headers, next}`, `MetaEnd{meta}`, `MetaRefused{error}`) so streaming callers see initial response headers on the first message and trailers at stream completion.
- Inspect received ASCII headers/trailers with `GR.ResponseMeta.header`, `.headers_for`, `.trailer`, `.trailers_for`, and raw `*-bin` Base64-decoded byte values with `GR.ResponseMeta.bin_header`, `.bin_headers_for`, `.bin_trailer`, `.bin_trailers_for`, `GR.ResponseMeta.status_details`, `GR.CallError.status_details`, and on the server with `GR.Context.header`, `.headers_for`, `.authority`, `.bin_header`, and `.bin_headers_for`.

On the server, start a server with `GR.serve(~handle, listener)`, `GR.serve_with_options(~handle, listener, serve_opts)`, or `GR.serve_tls(~handle, listener, tls_cfg, serve_opts)`. For standard handlers without custom response metadata, use `S.PB_demo_Echo.accept(S.PB_demo_Echo.Handlers{...}, call)` or `.accept_streaming` (and `.dispatch` for `GR.GCall`). To send custom response initial headers, trailing metadata, `*-bin` headers, or `grpc-status-details-bin` payloads, use `S.PB_demo_Echo.accept_meta(S.PB_demo_Echo.MetaHandlers{...}, call)` (or `.dispatch_meta`): unary and client-streaming handlers return `IO(GR.ServerReply<Resp>)` (`GR.ServerReply.ok`, `.err`, `.err_with_details`, `.plain`, `.with_header`, `.with_bin_header`, `.with_trailer`, `.with_bin_trailer`, `.with_status_details`), and server-streaming and bidirectional handlers write through `GR.MetaWrite<Resp>` (`send_headers`, `send`, `finish(status, trailers)`, or `GR.write_list_meta`).

All custom header names, header values, `*-bin` Base64 encodings, and `:authority` strings are validated before transmission: pseudo-header injection (`:path`, `:status`, etc.), reserved HTTP/2 and gRPC framing headers (`content-type`, `te`, `grpc-timeout`, `grpc-status`, `grpc-message`, `grpc-encoding`, `grpc-accept-encoding`, `host`, `connection`, etc.), uppercase header names, CR/LF/NUL/control characters, leading or trailing spaces in values, invalid Base64 on `*-bin` headers, and malformed `:authority` values are rejected cleanly (`INVALID_ARGUMENT` on the client, `INTERNAL` on the server).

### Native HTTP/2, TLS (`h2s` + mTLS), `gzip`, limits, and lifecycle

Wirequill bundles its own HTTP/2 (RFC 9113) + HPACK (RFC 7541) + gRPC transport with zero external runtime package dependencies:

- **TLS (`h2s`) & mTLS**: `GR.serve_tls` and `GR.connect_h2s` (`GR.TlsServerConfig.with_pem`, `.with_mtls_pem`, `GR.TlsClientConfig.default`, `.with_ca_pem`, `.with_mtls_pem`) load OpenSSL dynamically via `dlopen` (no extra link flags on Linux or macOS), enforce TLS 1.2+, negotiate ALPN `"h2"`, verify server SAN/IP hostnames and CA trust chains, and support optional mutual TLS client certificates. Cleartext `h2c` over TCP (`GR.connect_h2c`) and Unix domain sockets (`GR.connect_unix`) remain fully supported.
- **RFC 9113 §5.1 closed/reset stream tracking**: Locally reset streams (such as concurrent client deadline cancellations on a shared connection) are tracked so in-flight late `HEADERS`/`DATA`/`RST_STREAM`/`WINDOW_UPDATE` frames are ignored cleanly while keeping HPACK dynamic tables and flow control synchronized.
- **`gzip` message compression**: Opt in per call via `GR.CallOptions.with_gzip` or per server via `GR.ServeOptions.with_gzip` (negotiated via `grpc-encoding: gzip` and `grpc-accept-encoding: identity,gzip`, loaded via `dlopen` `libz` with strict decompression bomb limits).
- **Configurable message size limits**: Default 4 MiB receive and send limits, configurable per call (`GR.CallOptions.with_max_recv_size`, `.with_max_send_size`) and per server (`GR.ServeOptions.with_max_recv_size`, `.with_max_send_size`) for payloads larger or smaller than 4 MiB.
- **Graceful shutdown, keepalive, and reconnect**: `GR.serve_with_options` and `GR.serve_tls` return a `GR.ServerHandle`; `GR.ServerHandle.shutdown(handle, drain_timeout_ms)` stops accepting, sends HTTP/2 `GOAWAY`, and waits for active streams to complete cleanly. Clients can probe connections with `GR.ping(conn, timeout_ms)`, run a background HTTP/2 `PING` monitor with `GR.keepalive(conn, interval_ms, timeout_ms)`, and retry connection setup with exponential backoff via `GR.reconnect`, `GR.reconnect_h2s`, `GR.reconnect_h2c`, or `GR.reconnect_unix`.

[Example schemas](tests/fixtures.bend) · [Handlers and client calls](tests/grpc/roundtrip.bend) · [TLS/gzip/limits/lifecycle tests](tests/grpc/transport_v1.bend) · [External Python `grpcio` interop](tests/grpc_interop.py)

## Verification

Run `bend test.bend` from the project root to reproduce the self-contained CI checks (no Python `grpcio` required). The runner builds Wirequill, checks the generator and its imports with `--check-only`, and writes the schema fixtures into a temporary directory. It exercises all three plugin names through normal `protoc` discovery, verifies `runtime_package=` generation and validation, and compares two independent generations of the same service byte for byte. The pure modules (`main.bend`, `hpack.bend`, `h2_wire.bend`) and non-recursive message-only schemas pass `bend <file>.bend --check-only` with `ALL PROOFS CHECK`; generated service schemas and `package.bend` import `transport.bend` (which binds foreign C effects in `effs/transport.c`), so `--check-only` reports `SOME PROOFS FAIL` on those foreign-effect declarations even though all Bend definitions type-check and compile natively.

To run the external bidirectional gRPC interoperability test against Python `grpcio` over TCP `127.0.0.1` (`h2c`), install `grpcio` and `grpcio-tools` in a virtual environment and run `python3 tests/grpc_interop.py` (which compiles [tests/grpc/external_interop.bend](tests/grpc/external_interop.bend) and tests both Bend client → Python `grpcio` server and Python `grpcio` client → Bend server across all four RPC shapes, metadata, `:authority`, percent-encoded error statuses, and timeouts).

GitHub Actions runs **Verify Wirequill (linux-x86_64)** on `ubuntu-26.04` (Clang 23, `bend test.bend`, and the Python `grpcio` external interop suite) and **Verify Wirequill (darwin-arm64)** on `macos-15` (Apple Clang and `bend test.bend`), verifying the SHA-256 digests of Bend 2.0.40 and protoc 36.2 on both platforms. [CI workflow](.github/workflows/ci.yml)

The tests invoke the plugin through `protoc`, compile its output with Bend, change a typed message between `protoc --encode` and `protoc --decode`, and run clients and servers over HTTP/2 Unix sockets, TCP `h2c`, and native OpenSSL TLS `h2s`/mTLS. They exercise all four RPC shapes, multiplexed concurrent deadline cancellations on a shared connection, `gzip` compression, `*-bin` metadata and `grpc-status-details-bin`, configurable >4 MiB message limits, graceful `GOAWAY` shutdown, `PING`/keepalive/`reconnect`, custom metadata and `:authority`, header sanitization, `runtime_package=` BendHub imports, malformed frames, descriptor diagnostics, custom-option imports, and unknown fields carried through a typed edit. For local runs, `CC` selects Clang and `PROTOC` selects the protobuf compiler.

The Bend CLI runs the byte-stream helper with `bend-kit-process@0.5.2.1`. This avoids a native compilation issue in that dependency on glibc 2.44. The plugin and generated bindings are tested as native executables.

The generated codecs use `bend-kit-protobuf@0.2.2.0` and `bend-kit-bytes@0.3.3.1`. Wirequill owns its HTTP/2, HPACK, TLS, and gRPC transport modules directly (see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for MIT attribution of adapted framing code). The codec repository also ships a Python message generator. This project implements its own descriptor reader and generator in Bend. [Wire codec](https://github.com/paymog/bend-kit/tree/main/protobuf) · [Official plugin protocol](https://github.com/protocolbuffers/protobuf/blob/main/src/google/protobuf/compiler/plugin.proto)

## License

Wirequill is available under the [MIT License](LICENSE).
