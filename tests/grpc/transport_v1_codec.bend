# Wave 1 transport codec & limit integration suite (Transfer / Blob service):
# - gzip message compression (request, response, bidirectional, streaming, wire flag/size check, unsupported/corrupt/bomb)
# - Configurable max receive & send message size (custom small limits, default 4 MiB rejection, >4 MiB 4.4 MB round-trip)
import Base
import ./schema.bend as S
import ./grpc_runtime.bend as GR
import ./h2_conn.bend as H2
import ./h2_wire.bend as Wire
import ./hpack.bend as Hp
import ./transport.bend as Tr

def expect_ok(ok: Bool, why: String) -> IO(Unit):
  match ok:
    case True{}: IO.pure(Unit, Unit{})
    case False{}: IO.die(Unit, 1, why)

def bytes_eq(a: List<&2, U32>, b: List<&2, U32>) -> Bool:
  match a b:
    case Nil{} Nil{}: True{}
    case Con{x, xs} Con{y, ys}: U32.is_eq(x, y) && bytes_eq(xs, ys)
    case _ _: False{}

def maybe_str_eq(m: Maybe<&2, String>, want: String) -> Bool:
  match m:
    case None{}: False{}
    case Some{got}: String.eq(got, want)

def checksum_go(bs: List<&2, U32>, +acc: U32) -> U32:
  match bs:
    case Nil{}: acc
    case Con{b, t}: checksum_go(t, U32.add(U32.mul(acc, 31), U32.add(b, 1)))

def checksum(bs: List<&2, U32>) -> U32:
  checksum_go(bs, 0)

def fill_block(n: Nat, +seed: U32, acc: List<&2, U32>) -> List<&2, U32>:
  match n:
    case 0n: acc
    case 1n+p:
      b = U32.add(65, U32.mod(seed, 26))
      fill_block(p, U32.add(seed, 1), Con{b, acc})

def make_pattern_go(blocks: Nat, +block_len: Nat, +seed: U32, acc: List<&2, U32>) -> List<&2, U32>:
  match blocks:
    case 0n: acc
    case 1n+p:
      make_pattern_go(p, block_len, U32.add(seed, 3), fill_block(block_len, seed, acc))

def make_pattern(blocks: Nat, block_len: Nat, seed: U32) -> List<&2, U32>:
  make_pattern_go(blocks, block_len, seed, Nil{})

def fill_zeros(n: Nat, acc: List<&2, U32>) -> List<&2, U32>:
  match n:
    case 0n: acc
    case 1n+p: fill_zeros(p, Con{0, acc})

def make_zeros_go(blocks: Nat, +block_len: Nat, acc: List<&2, U32>) -> List<&2, U32>:
  match blocks:
    case 0n: acc
    case 1n+p: make_zeros_go(p, block_len, fill_zeros(block_len, acc))

def make_zeros(blocks: Nat, block_len: Nat) -> List<&2, U32>:
  make_zeros_go(blocks, block_len, Nil{})

def unwrap_conn(label: String, r: Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)>) -> IO(Chan(H2.H2Msg)):
  match r:
    case Done{c}: IO.pure(Chan(H2.H2Msg), c)
    case Fail{GR.GStatus{code, msg}}:
      IO.die(Chan(H2.H2Msg), 1, label ++ ": connect failed (" ++ U32.show(code) ++ "): " ++ msg)

def expect_resp_err(-A: Data, label: String, r: GR.ResponseOutcome(A), +want_code: U32) -> IO(Unit):
  match r:
    case Fail{GR.CallError{GR.GStatus{+code, msg}, _}}:
      expect_ok(U32.is_eq(code, want_code),
        label ++ ": expected status " ++ U32.show(want_code) ++ ", got " ++ U32.show(code) ++ " (" ++ msg ++ ")")
    case Done{_}:
      IO.die(Unit, 1, label ++ ": expected RPC error " ++ U32.show(want_code))

def with_h2c_pair(~dispatch: GR.Call -> IO(Unit), pair: Listener & U32, opts: GR.ServeOptions,
  body: U32 -> GR.ServerHandle -> IO(Unit)) -> IO(Unit):
  (l, port) = pair
  do IO<Unit>:
    h : GR.ServerHandle <- GR.serve_with_options(~dispatch, l, opts)
    body(port, h)

def with_h2c(~dispatch: GR.Call -> IO(Unit), opts: GR.ServeOptions,
  body: U32 -> GR.ServerHandle -> IO(Unit)) -> IO(Unit):
  do IO<Unit>:
    pair : Listener & U32 <- IO.try(Listener & U32, Tr.Transport.tcp_listen("127.0.0.1", 0))
    with_h2c_pair(~dispatch, pair, opts, body)

def blob_echo(ctx: GR.Context, blob: S.PB_demo_Blob) -> IO(GR.Outcome(S.PB_demo_Blob)):
  IO.pure(GR.Outcome(S.PB_demo_Blob), Done{blob})

def blob_stream(ctx: GR.Context, blob: S.PB_demo_Blob) -> IO(GR.Outcome(List<&2, S.PB_demo_Blob>)):
  +b : S.PB_demo_Blob = blob
  IO.pure(GR.Outcome(List<&2, S.PB_demo_Blob>), Done{[b, b]})

def handle_transfer(call: GR.Call) -> IO(Unit):
  S.PB_demo_Transfer.accept(S.PB_demo_Transfer.Handlers{blob_echo, blob_stream}, call)

# 1. gzip compression tests
# -------------------------

def check_blob_resp(label: String, r: GR.ResponseOutcome(S.PB_demo_Blob), +want: List<&2, U32>) -> IO(Unit):
  match r:
    case Done{GR.CallResult{S.PB_demo_Blob{got}, _}}:
      expect_ok(bytes_eq(got, want), label ++ ": blob payload mismatch")
    case Fail{GR.CallError{GR.GStatus{code, msg}, _}}:
      IO.die(Unit, 1, label ++ ": RPC failed (" ++ U32.show(code) ++ "): " ++ msg)

def check_blob_stream(label: String, r: GR.ResponseOutcome(List<&2, S.PB_demo_Blob>), +want: List<&2, U32>) -> IO(Unit):
  match r:
    case Done{GR.CallResult{[S.PB_demo_Blob{a}, S.PB_demo_Blob{b}], _}}:
      expect_ok(bytes_eq(a, want) && bytes_eq(b, want), label ++ ": streamed blob payload mismatch")
    case Fail{GR.CallError{GR.GStatus{code, msg}, _}}:
      IO.die(Unit, 1, label ++ ": stream RPC failed (" ++ U32.show(code) ++ "): " ++ msg)
    case _: IO.die(Unit, 1, label ++ ": wrong blob stream item count")

def check_raw_gzip_body(enc_ok: Bool, +body_len: U32, body: List<&2, U32>, want_raw_len: U32, want_pb: List<&2, U32>) -> IO(Unit):
  match body:
    case Con{1, Con{a, Con{b, Con{c, Con{d, gz_bytes}}}}}:
      +frame_len = U32.or(U32.shln(a, 24n), U32.or(U32.shln(b, 16n), U32.or(U32.shln(c, 8n), d)))
      small_ok = U32.is_lt(frame_len, 512) && U32.is_eq(body_len, U32.add(frame_len, 5))
      do IO<Unit>:
        plain : List<&2, U32> <- IO.try(List<&2, U32>, Tr.Transport.gzip_decompress(gz_bytes, want_raw_len))
        expect_ok(enc_ok && small_ok && bytes_eq(plain, want_pb),
          "raw gzip wire check failed (enc/size/decompress mismatch)")
    case _: IO.die(Unit, 1, "raw gzip response missing compressed flag=1 header")

def check_raw_gzip_wire(resp: Result<&2, &2, String, H2.H2Resp>, want_raw_len: U32, want_pb: List<&2, U32>) -> IO(Unit):
  match resp:
    case Fail{why}: IO.die(Unit, 1, "raw gzip wire call failed: " ++ why)
    case Done{H2.H2Resp{hs, +body, _}}:
      check_raw_gzip_body(maybe_str_eq(GR.header(hs, "grpc-encoding"), "gzip"), Wire.H2.len(body), body, want_raw_len, want_pb)

def check_raw_status_go(label: String, r: Result<&2, &2, GR.GStatus, List<&2, U32>>, +want_code: U32) -> IO(Unit):
  match r:
    case Fail{GR.GStatus{+code, msg}}:
      expect_ok(U32.is_eq(code, want_code),
        label ++ ": expected status " ++ U32.show(want_code) ++ ", got " ++ U32.show(code) ++ " (" ++ msg ++ ")")
    case Done{_}: IO.die(Unit, 1, label ++ ": expected raw RPC error " ++ U32.show(want_code))

def check_raw_status(label: String, resp: Result<&2, &2, String, H2.H2Resp>, want_code: U32) -> IO(Unit):
  check_raw_status_go(label, GR.Grpc.single(GR.Grpc.answer(resp)), want_code)

def test_gzip() -> IO(Unit):
  +payload : List<&2, U32> = make_pattern(32n, 256n, 0)
  +pb_bytes : List<&2, U32> = Maybe.default(&2, List<&2, U32>, S.PB_demo_Blob.encode(S.PB_demo_Blob{payload}), Nil{})
  do IO<Unit>:
    with_h2c(~handle_transfer, GR.ServeOptions.with_gzip(GR.ServeOptions.default()),
      port => handle => do IO<Unit>:
        c_res : Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)> <- GR.connect_h2c("127.0.0.1", port, 3000)
        +conn : Chan(H2.H2Msg) <- unwrap_conn("gzip connect", c_res)

        # 1a. Both client & server use gzip (unary + streaming)
        +gz_opts : GR.CallOptions = GR.CallOptions.with_gzip(GR.CallOptions.default(5000))
        r_u : GR.ResponseOutcome(S.PB_demo_Blob) <- S.PB_demo_Transfer.call_with_options.Echo(conn, S.PB_demo_Blob{payload}, gz_opts)
        check_blob_resp("gzip both unary", r_u, payload)
        r_s : GR.ResponseOutcome(List<&2, S.PB_demo_Blob>) <- S.PB_demo_Transfer.call_with_options.Stream(conn, S.PB_demo_Blob{payload}, gz_opts)
        check_blob_stream("gzip both stream", r_s, payload)

        # 1b. Client uncompressed request -> server gzip response
        r_srv_only : GR.ResponseOutcome(S.PB_demo_Blob) <-
          S.PB_demo_Transfer.call_with_options.Echo(conn, S.PB_demo_Blob{payload}, GR.CallOptions.default(5000))
        check_blob_resp("gzip server-only", r_srv_only, payload)

        # 1c. Wire check: verify grpc-encoding: gzip, compressed flag 1, small compressed size
        gz_req : List<&2, U32> <- IO.try(List<&2, U32>, Tr.Transport.gzip_compress(pb_bytes))
        raw_hs : List<&2, Hp.Header> = List.append(&2, Hp.Header, GR.Grpc.call_headers(S.PB_demo_Transfer.path.Echo(), 5000),
          [Hp.Header{"grpc-encoding", "gzip"}])
        raw_resp : Result<&2, &2, String, H2.H2Resp> <- H2.H2io.call(conn, raw_hs, GR.Grpc.frame_with(True{}, gz_req))
        check_raw_gzip_wire(raw_resp, 16384, pb_bytes)

        # 1d. Unsupported grpc-encoding: snappy -> UNIMPLEMENTED (12)
        bad_enc_hs : List<&2, Hp.Header> = List.append(&2, Hp.Header, GR.Grpc.call_headers(S.PB_demo_Transfer.path.Echo(), 5000),
          [Hp.Header{"grpc-encoding", "snappy"}])
        bad_enc : Result<&2, &2, String, H2.H2Resp> <- H2.H2io.call(conn, bad_enc_hs, GR.Grpc.frame_with(True{}, [1, 2, 3]))
        check_raw_status("gzip unsupported snappy", bad_enc, 12)

        # Corrupt gzip payload -> INTERNAL (13)
        corrupt_hs : List<&2, Hp.Header> = List.append(&2, Hp.Header, GR.Grpc.call_headers(S.PB_demo_Transfer.path.Echo(), 5000),
          [Hp.Header{"grpc-encoding", "gzip"}])
        corrupt : Result<&2, &2, String, H2.H2Resp> <- H2.H2io.call(conn, corrupt_hs, GR.Grpc.frame_with(True{}, [1, 2, 3, 4, 5]))
        check_raw_status("gzip corrupt payload", corrupt, 13)

        GR.close(conn)
        GR.ServerHandle.shutdown(handle, 3000))

    # 1e. Gzip decompression bomb guard -> RESOURCE_EXHAUSTED (8)
    with_h2c(~handle_transfer, GR.ServeOptions.with_max_recv_size(GR.ServeOptions.default(), 4096),
      bport => bhandle => do IO<Unit>:
        bc_res : Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)> <- GR.connect_h2c("127.0.0.1", bport, 3000)
        +bconn : Chan(H2.H2Msg) <- unwrap_conn("gzip bomb connect", bc_res)
        zeros : List<&2, U32> = make_zeros(32n, 1024n)
        bomb_pb : List<&2, U32> = Maybe.default(&2, List<&2, U32>, S.PB_demo_Blob.encode(S.PB_demo_Blob{zeros}), Nil{})
        bomb_gz : List<&2, U32> <- IO.try(List<&2, U32>, Tr.Transport.gzip_compress(bomb_pb))
        bomb_hs : List<&2, Hp.Header> = List.append(&2, Hp.Header, GR.Grpc.call_headers(S.PB_demo_Transfer.path.Echo(), 5000),
          [Hp.Header{"grpc-encoding", "gzip"}])
        bomb_resp : Result<&2, &2, String, H2.H2Resp> <- H2.H2io.call(bconn, bomb_hs, GR.Grpc.frame_with(True{}, bomb_gz))
        check_raw_status("gzip bomb guard", bomb_resp, 8)
        GR.close(bconn)
        GR.ServerHandle.shutdown(bhandle, 3000))

# 2. Configurable max receive & send message size tests (including >4 MiB!)
# -------------------------------------------------------------------------

def check_big_blob(label: String, r: GR.ResponseOutcome(S.PB_demo_Blob), +want_len: U32, +want_sum: U32) -> IO(Unit):
  match r:
    case Done{GR.CallResult{S.PB_demo_Blob{+got}, _}}:
      +got_len = Wire.H2.len(got)
      +got_sum = checksum(got)
      expect_ok(U32.is_eq(got_len, want_len) && U32.is_eq(got_sum, want_sum),
        label ++ ": expected len=" ++ U32.show(want_len) ++ " sum=" ++ U32.show(want_sum)
        ++ ", got len=" ++ U32.show(got_len) ++ " sum=" ++ U32.show(got_sum))
    case Fail{GR.CallError{GR.GStatus{code, msg}, _}}:
      IO.die(Unit, 1, label ++ ": large payload RPC failed (" ++ U32.show(code) ++ "): " ++ msg)

def test_message_size_limits() -> IO(Unit):
  +medium : List<&2, U32> = make_pattern(8n, 256n, 5)
  +big_data : List<&2, U32> = make_pattern(4400n, 1000n, 1)
  +big_sum : U32 = checksum(big_data)
  do IO<Unit>:
    # 2a. Client max_send_size, max_recv_size, and default 4 MiB rejection
    with_h2c(~handle_transfer, GR.ServeOptions.default(), p1 => h1 => do IO<Unit>:
      c1_res : Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)> <- GR.connect_h2c("127.0.0.1", p1, 3000)
      +c1 : Chan(H2.H2Msg) <- unwrap_conn("limits c1", c1_res)

      r_csend : GR.ResponseOutcome(S.PB_demo_Blob) <- S.PB_demo_Transfer.call_with_options.Echo(c1,
        S.PB_demo_Blob{medium}, GR.CallOptions.with_max_send_size(GR.CallOptions.default(3000), 1024))
      expect_resp_err(S.PB_demo_Blob, "client max_send_size", r_csend, 8)

      r_crecv : GR.ResponseOutcome(S.PB_demo_Blob) <- S.PB_demo_Transfer.call_with_options.Echo(c1,
        S.PB_demo_Blob{medium}, GR.CallOptions.with_max_recv_size(GR.CallOptions.default(3000), 1024))
      expect_resp_err(S.PB_demo_Blob, "client max_recv_size", r_crecv, 8)

      r_def_big : GR.ResponseOutcome(S.PB_demo_Blob) <- S.PB_demo_Transfer.call_with_options.Echo(c1,
        S.PB_demo_Blob{big_data}, GR.CallOptions.default(10000))
      expect_resp_err(S.PB_demo_Blob, "default 4 MiB rejects 4.4 MB", r_def_big, 8)

      GR.close(c1)
      GR.ServerHandle.shutdown(h1, 3000))

    # 2b. Server max_recv_size enforcement
    with_h2c(~handle_transfer, GR.ServeOptions.with_max_recv_size(GR.ServeOptions.default(), 1024),
      p2 => h2 => do IO<Unit>:
        c2_res : Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)> <- GR.connect_h2c("127.0.0.1", p2, 3000)
        +c2 : Chan(H2.H2Msg) <- unwrap_conn("limits c2", c2_res)
        r_srecv : GR.ResponseOutcome(S.PB_demo_Blob) <- S.PB_demo_Transfer.call_with_options.Echo(c2,
          S.PB_demo_Blob{medium}, GR.CallOptions.default(3000))
        expect_resp_err(S.PB_demo_Blob, "server max_recv_size", r_srecv, 8)
        GR.close(c2)
        GR.ServerHandle.shutdown(h2, 3000))

    # 2c. Server max_send_size enforcement
    with_h2c(~handle_transfer, GR.ServeOptions.with_max_send_size(GR.ServeOptions.default(), 1024),
      p3 => h3 => do IO<Unit>:
        c3_res : Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)> <- GR.connect_h2c("127.0.0.1", p3, 3000)
        +c3 : Chan(H2.H2Msg) <- unwrap_conn("limits c3", c3_res)
        r_ssend : GR.ResponseOutcome(S.PB_demo_Blob) <- S.PB_demo_Transfer.call_with_options.Echo(c3,
          S.PB_demo_Blob{medium}, GR.CallOptions.default(3000))
        expect_resp_err(S.PB_demo_Blob, "server max_send_size", r_ssend, 8)
        GR.close(c3)
        GR.ServerHandle.shutdown(h3, 3000))

    # 2d. Raised 8 MiB limits round-trip a 4,400,000-byte (>4 MiB) payload cleanly!
    with_h2c(~handle_transfer,
      GR.ServeOptions.with_max_send_size(GR.ServeOptions.with_max_recv_size(GR.ServeOptions.default(), 8388608), 8388608),
      p4 => h4 => do IO<Unit>:
        c4_res : Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)> <- GR.connect_h2c("127.0.0.1", p4, 3000)
        +c4 : Chan(H2.H2Msg) <- unwrap_conn("limits c4", c4_res)
        big_cli : GR.CallOptions = GR.CallOptions.with_max_send_size(
          GR.CallOptions.with_max_recv_size(GR.CallOptions.default(20000), 8388608), 8388608)
        r_big : GR.ResponseOutcome(S.PB_demo_Blob) <- S.PB_demo_Transfer.call_with_options.Echo(c4,
          S.PB_demo_Blob{big_data}, big_cli)
        check_big_blob("8 MiB limit >4 MiB payload", r_big, 4400000, big_sum)
        GR.close(c4)
        GR.ServerHandle.shutdown(h4, 3000))

def main() -> IO(Unit):
  do IO<Unit>:
    test_gzip()
    test_message_size_limits()
    IO.print("Wave 1 transport codec & limit tests passed")
    IO.exit(0)
