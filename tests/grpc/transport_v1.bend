# Comprehensive Wave 1 transport integration suite:
# - Native OpenSSL TLS (h2s ALPN "h2") + mTLS (valid, wrong SNI, wrong CA, missing/untrusted client cert)
# - gzip message compression (request, response, bidirectional, streaming, wire flag/size check, unsupported/corrupt/bomb)
# - Binary metadata (*-bin) headers/trailers + grpc-status-details-bin protobuf round-trip
# - Configurable max receive & send message size (custom small limits, default 4 MiB rejection, >4 MiB 4.4 MB round-trip)
# - Graceful server shutdown (GOAWAY draining active streams before closing)
# - Client PING, background keepalive monitor, and reconnect with exponential backoff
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

def maybe_bytes_eq(m: Maybe<&2, List<&2, U32>>, want: List<&2, U32>) -> Bool:
  match m:
    case None{}: False{}
    case Some{got}: bytes_eq(got, want)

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

def expect_conn_fail(label: String, r: Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)>) -> IO(Unit):
  match r:
    case Fail{_}: IO.pure(Unit, Unit{})
    case Done{c}:
      do IO<Unit>:
        GR.close(c)
        IO.die(Unit, 1, label ++ ": expected connection failure")

def expect_outcome_val(label: String, r: GR.Outcome(S.PB_demo_Value), +want: U32) -> IO(Unit):
  match r:
    case Done{S.PB_demo_Value{+got}}:
      expect_ok(U32.is_eq(got, want), label ++ ": expected " ++ U32.show(want) ++ ", got " ++ U32.show(got))
    case Fail{GR.GStatus{code, msg}}:
      IO.die(Unit, 1, label ++ ": RPC failed (" ++ U32.show(code) ++ "): " ++ msg)

def expect_outcome_list(label: String, r: GR.Outcome(List<&2, S.PB_demo_Value>), +want: U32) -> IO(Unit):
  match r:
    case Done{[S.PB_demo_Value{1}, S.PB_demo_Value{+got}]}:
      expect_ok(U32.is_eq(got, want), label ++ ": expected second value " ++ U32.show(want) ++ ", got " ++ U32.show(got))
    case Fail{GR.GStatus{code, msg}}:
      IO.die(Unit, 1, label ++ ": stream RPC failed (" ++ U32.show(code) ++ "): " ++ msg)
    case _: IO.die(Unit, 1, label ++ ": unexpected stream items")

def expect_resp_err(-A: Data, label: String, r: GR.ResponseOutcome(A), +want_code: U32) -> IO(Unit):
  match r:
    case Fail{GR.CallError{GR.GStatus{+code, msg}, _}}:
      expect_ok(U32.is_eq(code, want_code),
        label ++ ": expected status " ++ U32.show(want_code) ++ ", got " ++ U32.show(code) ++ " (" ++ msg ++ ")")
    case Done{_}:
      IO.die(Unit, 1, label ++ ": expected RPC error " ++ U32.show(want_code))

def expect_any_fail(-A: Data, label: String, r: GR.Outcome(A)) -> IO(Unit):
  match r:
    case Fail{_}: IO.pure(Unit, Unit{})
    case Done{_}: IO.die(Unit, 1, label ++ ": expected RPC failure")

def expect_ping_ok(label: String, r: Result<&2, &2, GR.GStatus, U32>) -> IO(Unit):
  match r:
    case Done{_}: IO.pure(Unit, Unit{})
    case Fail{GR.GStatus{code, msg}}:
      IO.die(Unit, 1, label ++ ": PING failed (" ++ U32.show(code) ++ "): " ++ msg)

def expect_ping_fail(label: String, r: Result<&2, &2, GR.GStatus, U32>) -> IO(Unit):
  match r:
    case Fail{_}: IO.pure(Unit, Unit{})
    case Done{_}: IO.die(Unit, 1, label ++ ": expected PING failure on closed connection")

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

def with_h2s_pair(~dispatch: GR.Call -> IO(Unit), pair: Listener & U32, tls: GR.TlsServerConfig, opts: GR.ServeOptions,
  body: U32 -> GR.ServerHandle -> IO(Unit)) -> IO(Unit):
  (l, port) = pair
  do IO<Unit>:
    h : GR.ServerHandle <- GR.serve_tls(~dispatch, l, tls, opts)
    body(port, h)

def with_h2s(~dispatch: GR.Call -> IO(Unit), tls: GR.TlsServerConfig, opts: GR.ServeOptions,
  body: U32 -> GR.ServerHandle -> IO(Unit)) -> IO(Unit):
  do IO<Unit>:
    pair : Listener & U32 <- IO.try(Listener & U32, Tr.Transport.tcp_listen("127.0.0.1", 0))
    with_h2s_pair(~dispatch, pair, tls, opts, body)

# Echo service handlers (used by TLS, mTLS, GOAWAY, PING, reconnect tests)
# ------------------------------------------------------------------------

def echo_say(ctx: GR.Context, value: S.PB_demo_Value) -> IO(GR.Outcome(S.PB_demo_Value)):
  match value:
    case S.PB_demo_Value{88}:
      do IO<GR.Outcome(S.PB_demo_Value)>:
        IO.sleep(250)
        return Done{S.PB_demo_Value{88}}
    case v: IO.pure(GR.Outcome(S.PB_demo_Value), Done{v})

def echo_list(ctx: GR.Context, value: S.PB_demo_Value) -> IO(GR.Outcome(List<&2, S.PB_demo_Value>)):
  IO.pure(GR.Outcome(List<&2, S.PB_demo_Value>), Done{[S.PB_demo_Value{1}, value]})

def sum_vals(vs: List<&2, S.PB_demo_Value>, acc: U32) -> U32:
  match vs:
    case Nil{}: acc
    case Con{S.PB_demo_Value{v}, t}: sum_vals(t, U32.add(v, acc))

def echo_collect_done(r: GR.Outcome(List<&2, S.PB_demo_Value>)) -> GR.Outcome(S.PB_demo_Value):
  match r:
    case Fail{st}: Fail{st}
    case Done{vs}: Done{S.PB_demo_Value{sum_vals(vs, 0)}}

def echo_collect(ctx: GR.Context, input: IO(GR.Read<S.PB_demo_Value>)) -> IO(GR.Outcome(S.PB_demo_Value)):
  do IO<GR.Outcome(S.PB_demo_Value)>:
    r : GR.Outcome(List<&2, S.PB_demo_Value>) <- GR.all(~S.PB_demo_Value, input)
    return echo_collect_done(r)

def echo_chat_go(fuel: Nat, item: GR.Read<S.PB_demo_Value>, out: GR.Write<S.PB_demo_Value>) -> IO(Unit):
  match fuel item out:
    case _ _ GR.FailedWrite{_}: IO.pure(Unit, Unit{})
    case _ GR.End{} GR.Write{_, finish}: finish(GR.GStatus{0, ""})
    case _ GR.Refused{st} GR.Write{_, finish}: finish(st)
    case 0n _ GR.Write{_, finish}: finish(GR.GStatus{8, "limit"})
    case 1n+f GR.Item{v, next} GR.Write{send, _}:
      do IO<Unit>:
        w : GR.Write<S.PB_demo_Value> <- send(v)
        ev : GR.Read<S.PB_demo_Value> <- next(Unit{})
        echo_chat_go(f, ev, w)

def echo_chat(ctx: GR.Context, input: IO(GR.Read<S.PB_demo_Value>), out: GR.Write<S.PB_demo_Value>) -> IO(Unit):
  IO.bind(GR.Read<S.PB_demo_Value>, Unit, input, e => echo_chat_go(H2.H2io.fuel(), e, out))

def handle_echo(call: GR.Call) -> IO(Unit):
  S.PB_demo_Echo.accept(S.PB_demo_Echo.Handlers{echo_say, echo_list, echo_collect, echo_chat}, call)

# Transfer (Blob) service handlers (used by gzip and >4 MiB limit tests)
# ----------------------------------------------------------------------

def blob_echo(ctx: GR.Context, blob: S.PB_demo_Blob) -> IO(GR.Outcome(S.PB_demo_Blob)):
  IO.pure(GR.Outcome(S.PB_demo_Blob), Done{blob})

def blob_stream(ctx: GR.Context, blob: S.PB_demo_Blob) -> IO(GR.Outcome(List<&2, S.PB_demo_Blob>)):
  +b : S.PB_demo_Blob = blob
  IO.pure(GR.Outcome(List<&2, S.PB_demo_Blob>), Done{[b, b]})

def handle_transfer(call: GR.Call) -> IO(Unit):
  S.PB_demo_Transfer.accept(S.PB_demo_Transfer.Handlers{blob_echo, blob_stream}, call)

# Binary metadata & grpc-status-details-bin handler
# -------------------------------------------------

def must_encode_val(v: S.PB_demo_Value) -> List<&2, U32>:
  Maybe.default(&2, List<&2, U32>, S.PB_demo_Value.encode(v), Nil{})

def bin_say(ctx: GR.Context, value: S.PB_demo_Value) -> IO(GR.ServerReply<S.PB_demo_Value>):
  match value:
    case S.PB_demo_Value{911}:
      details = must_encode_val(S.PB_demo_Value{777})
      reply0 = GR.ServerReply.err_with_details(S.PB_demo_Value,
        GR.GStatus{3, "structured invalid argument"},
        details,
        [GR.bin_header("x-err-init-bin", [255, 0, 170, 85])],
        [Hp.Header{"x-err-kind", "validation"}])
      IO.pure(GR.ServerReply<S.PB_demo_Value>, reply0)
    case v:
      +c : GR.Context = ctx
      got_req = Maybe.default(&2, List<&2, U32>, GR.Context.bin_header(c, "x-req-bin"), Nil{})
      got_multi = GR.Context.bin_headers_for(c, "x-multi-bin")
      joined = Wire.H2.concat_bytes(got_multi)
      r0 = GR.ServerReply.ok(S.PB_demo_Value, v, Nil{}, Nil{})
      r1 = GR.ServerReply.with_bin_header(S.PB_demo_Value, r0, "x-echo-req-bin", got_req)
      r2 = GR.ServerReply.with_bin_header(S.PB_demo_Value, r1, "x-resp-multi-bin", [1, 2])
      r3 = GR.ServerReply.with_bin_header(S.PB_demo_Value, r2, "x-resp-multi-bin", [254, 255])
      r4 = GR.ServerReply.with_bin_trailer(S.PB_demo_Value, r3, "x-echo-multi-bin", joined)
      IO.pure(GR.ServerReply<S.PB_demo_Value>, r4)

def bin_list(ctx: GR.Context, v: S.PB_demo_Value, out: GR.MetaWrite<S.PB_demo_Value>) -> IO(Unit):
  GR.write_list_meta(~S.PB_demo_Value, GR.ServerReply.ok(List<&2, S.PB_demo_Value>, [v], Nil{}, Nil{}), out)

def bin_collect(ctx: GR.Context, inp: IO(GR.Read<S.PB_demo_Value>)) -> IO(GR.ServerReply<S.PB_demo_Value>):
  IO.pure(GR.ServerReply<S.PB_demo_Value>, GR.ServerReply.ok(S.PB_demo_Value, S.PB_demo_Value{0}, Nil{}, Nil{}))

def bin_chat(ctx: GR.Context, inp: IO(GR.Read<S.PB_demo_Value>), out: GR.MetaWrite<S.PB_demo_Value>) -> IO(Unit):
  GR.write_list_meta(~S.PB_demo_Value, GR.ServerReply.ok(List<&2, S.PB_demo_Value>, Nil{}, Nil{}, Nil{}), out)

def handle_bin(call: GR.Call) -> IO(Unit):
  S.PB_demo_Echo.accept_meta(S.PB_demo_Echo.MetaHandlers{bin_say, bin_list, bin_collect, bin_chat}, call)

# 1. Native OpenSSL TLS (h2s ALPN "h2") + mTLS tests
# --------------------------------------------------

# In TLS 1.3 a server rejects a missing/untrusted client cert after the client's
# Finished message, so either connect_h2s fails directly OR the first RPC fails.
def expect_mtls_rejected(label: String, conn_res: Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)>) -> IO(Unit):
  match conn_res:
    case Fail{_}: IO.pure(Unit, Unit{})
    case Done{+c}:
      do IO<Unit>:
        rpc : GR.Outcome(S.PB_demo_Value) <- S.PB_demo_Echo.call.Say(c, S.PB_demo_Value{1}, 2000)
        GR.close(c)
        expect_any_fail(S.PB_demo_Value, label, rpc)

def test_tls_and_mtls(+certs: String) -> IO(Unit):
  do IO<Unit>:
    +ca_pem : String <- IO.try(String, Tr.Transport.read_pem(certs ++ "/ca.pem"))
    +srv_cert : String <- IO.try(String, Tr.Transport.read_pem(certs ++ "/server.pem"))
    +srv_key : String <- IO.try(String, Tr.Transport.read_pem(certs ++ "/server.key"))
    +cli_cert : String <- IO.try(String, Tr.Transport.read_pem(certs ++ "/client.pem"))
    +cli_key : String <- IO.try(String, Tr.Transport.read_pem(certs ++ "/client.key"))
    +other_ca : String <- IO.try(String, Tr.Transport.read_pem(certs ++ "/other_ca.pem"))
    +other_cert : String <- IO.try(String, Tr.Transport.read_pem(certs ++ "/other_client.pem"))
    +other_key : String <- IO.try(String, Tr.Transport.read_pem(certs ++ "/other_client.key"))

    # 1a. Server TLS (h2s) with ALPN "h2"
    with_h2s(~handle_echo, GR.TlsServerConfig.with_pem(srv_cert, srv_key), GR.ServeOptions.default(),
      +port => handle => do IO<Unit>:
        c_res : Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)> <-
          GR.connect_h2s("127.0.0.1", port, GR.TlsClientConfig.with_ca_pem("localhost", ca_pem), 5000)
        +conn : Chan(H2.H2Msg) <- unwrap_conn("h2s localhost", c_res)
        u_res : GR.Outcome(S.PB_demo_Value) <- S.PB_demo_Echo.call.Say(conn, S.PB_demo_Value{42}, 3000)
        expect_outcome_val("h2s unary", u_res, 42)
        s_res : GR.Outcome(List<&2, S.PB_demo_Value>) <- S.PB_demo_Echo.call.List(conn, S.PB_demo_Value{42}, 3000)
        expect_outcome_list("h2s stream", s_res, 42)
        p_res : Result<&2, &2, GR.GStatus, U32> <- GR.ping(conn, 2000)
        expect_ping_ok("h2s ping", p_res)
        GR.close(conn)

        # IP SAN verification ("127.0.0.1")
        ip_res : Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)> <-
          GR.connect_h2s("127.0.0.1", port, GR.TlsClientConfig.with_ca_pem("127.0.0.1", ca_pem), 5000)
        +ip_conn : Chan(H2.H2Msg) <- unwrap_conn("h2s IP SAN", ip_res)
        ip_u : GR.Outcome(S.PB_demo_Value) <- S.PB_demo_Echo.call.Say(ip_conn, S.PB_demo_Value{7}, 3000)
        expect_outcome_val("h2s IP SAN unary", ip_u, 7)
        GR.close(ip_conn)

        # Wrong SNI hostname must be rejected
        bad_sni : Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)> <-
          GR.connect_h2s("127.0.0.1", port, GR.TlsClientConfig.with_ca_pem("wrong.example.test", ca_pem), 5000)
        expect_conn_fail("h2s wrong SNI", bad_sni)

        # Untrusted CA must be rejected
        bad_ca : Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)> <-
          GR.connect_h2s("127.0.0.1", port, GR.TlsClientConfig.with_ca_pem("localhost", other_ca), 5000)
        expect_conn_fail("h2s wrong CA", bad_ca)

        GR.ServerHandle.shutdown(handle, 3000))

    # 1b. Mutual TLS (mTLS)
    with_h2s(~handle_echo, GR.TlsServerConfig.with_mtls_pem(srv_cert, srv_key, ca_pem), GR.ServeOptions.default(),
      +mport => mhandle => do IO<Unit>:
        # Valid client cert succeeds
        m_res : Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)> <-
          GR.connect_h2s("127.0.0.1", mport, GR.TlsClientConfig.with_mtls_pem("localhost", ca_pem, cli_cert, cli_key), 5000)
        +mconn : Chan(H2.H2Msg) <- unwrap_conn("mTLS valid client", m_res)
        mu : GR.Outcome(S.PB_demo_Value) <- S.PB_demo_Echo.call.Say(mconn, S.PB_demo_Value{42}, 3000)
        expect_outcome_val("mTLS unary", mu, 42)
        mc : GR.Outcome(List<&2, S.PB_demo_Value>) <- S.PB_demo_Echo.call.Chat(mconn, [S.PB_demo_Value{1}, S.PB_demo_Value{42}], 3000)
        expect_outcome_list("mTLS bidi chat", mc, 42)
        GR.close(mconn)

        # Missing client cert rejected
        no_cli : Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)> <-
          GR.connect_h2s("127.0.0.1", mport, GR.TlsClientConfig.with_ca_pem("localhost", ca_pem), 5000)
        expect_mtls_rejected("mTLS missing client cert", no_cli)

        # Untrusted client cert rejected
        bad_cli : Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)> <-
          GR.connect_h2s("127.0.0.1", mport, GR.TlsClientConfig.with_mtls_pem("localhost", ca_pem, other_cert, other_key), 5000)
        expect_mtls_rejected("mTLS untrusted client cert", bad_cli)

        GR.ServerHandle.shutdown(mhandle, 3000))

# 2. gzip compression tests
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

        # 2a. Both client & server use gzip (unary + streaming)
        +gz_opts : GR.CallOptions = GR.CallOptions.with_gzip(GR.CallOptions.default(5000))
        r_u : GR.ResponseOutcome(S.PB_demo_Blob) <- S.PB_demo_Transfer.call_with_options.Echo(conn, S.PB_demo_Blob{payload}, gz_opts)
        check_blob_resp("gzip both unary", r_u, payload)
        r_s : GR.ResponseOutcome(List<&2, S.PB_demo_Blob>) <- S.PB_demo_Transfer.call_with_options.Stream(conn, S.PB_demo_Blob{payload}, gz_opts)
        check_blob_stream("gzip both stream", r_s, payload)

        # 2b. Client uncompressed request -> server gzip response
        r_srv_only : GR.ResponseOutcome(S.PB_demo_Blob) <-
          S.PB_demo_Transfer.call_with_options.Echo(conn, S.PB_demo_Blob{payload}, GR.CallOptions.default(5000))
        check_blob_resp("gzip server-only", r_srv_only, payload)

        # 2c. Wire check: verify grpc-encoding: gzip, compressed flag 1, small compressed size
        gz_req : List<&2, U32> <- IO.try(List<&2, U32>, Tr.Transport.gzip_compress(pb_bytes))
        raw_hs : List<&2, Hp.Header> = List.append(&2, Hp.Header, GR.Grpc.call_headers(S.PB_demo_Transfer.path.Echo(), 5000),
          [Hp.Header{"grpc-encoding", "gzip"}])
        raw_resp : Result<&2, &2, String, H2.H2Resp> <- H2.H2io.call(conn, raw_hs, GR.Grpc.frame_with(True{}, gz_req))
        check_raw_gzip_wire(raw_resp, 16384, pb_bytes)

        # 2d. Unsupported grpc-encoding: snappy -> UNIMPLEMENTED (12)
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

    # 2e. Gzip decompression bomb guard -> RESOURCE_EXHAUSTED (8)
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

# 3. Binary metadata (*-bin) & grpc-status-details-bin tests
# ----------------------------------------------------------

def check_multi_bin(xs: List<&2, List<&2, U32>>) -> Bool:
  match xs:
    case [a, b]: bytes_eq(a, [1, 2]) && bytes_eq(b, [254, 255])
    case _: False{}

def check_bin_ok(r: GR.ResponseOutcome(S.PB_demo_Value), want_req: List<&2, U32>, want_joined: List<&2, U32>) -> IO(Unit):
  match r:
    case Done{GR.CallResult{S.PB_demo_Value{42}, +meta}}:
      ok = maybe_bytes_eq(GR.ResponseMeta.bin_header(meta, "x-echo-req-bin"), want_req)
        && check_multi_bin(GR.ResponseMeta.bin_headers_for(meta, "x-resp-multi-bin"))
        && maybe_bytes_eq(GR.ResponseMeta.bin_trailer(meta, "x-echo-multi-bin"), want_joined)
      expect_ok(ok, "*-bin metadata round-trip mismatch")
    case Fail{GR.CallError{GR.GStatus{code, msg}, _}}:
      IO.die(Unit, 1, "*-bin RPC failed (" ++ U32.show(code) ++ "): " ++ msg)
    case _: IO.die(Unit, 1, "*-bin wrong response value")

def is_val_777(m: Maybe<&2, S.PB_demo_Value>) -> Bool:
  match m:
    case Some{S.PB_demo_Value{777}}: True{}
    case _: False{}

def check_decoded_detail(m: Maybe<&2, List<&2, U32>>) -> Bool:
  match m:
    case None{}: False{}
    case Some{bs}: is_val_777(S.PB_demo_Value.decode(bs))

def check_bin_err_details(r: GR.ResponseOutcome(S.PB_demo_Value)) -> IO(Unit):
  match r:
    case Fail{+err}:
      match err:
        case GR.CallError{GR.GStatus{3, "structured invalid argument"}, +meta}:
          ok = maybe_bytes_eq(GR.ResponseMeta.bin_header(meta, "x-err-init-bin"), [255, 0, 170, 85])
            && maybe_str_eq(GR.ResponseMeta.trailer(meta, "x-err-kind"), "validation")
            && check_decoded_detail(GR.CallError.status_details(err))
            && check_decoded_detail(GR.ResponseMeta.status_details(meta))
          expect_ok(ok, "grpc-status-details-bin decode mismatch")
        case GR.CallError{GR.GStatus{code, msg}, _}:
          IO.die(Unit, 1, "status details wrong status: " ++ U32.show(code) ++ " " ++ msg)
    case Done{_}: IO.die(Unit, 1, "expected error with grpc-status-details-bin")

def test_bin_metadata_and_details() -> IO(Unit):
  +raw_req : List<&2, U32> = [0, 1, 2, 127, 128, 254, 255]
  +part1 : List<&2, U32> = [10, 0, 20]
  +part2 : List<&2, U32> = [250, 255]
  with_h2c(~handle_bin, GR.ServeOptions.default(), port => handle => do IO<Unit>:
    c_res : Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)> <- GR.connect_h2c("127.0.0.1", port, 3000)
    +conn : Chan(H2.H2Msg) <- unwrap_conn("bin meta connect", c_res)

    opts0 : GR.CallOptions = GR.CallOptions.default(3000)
    opts1 : GR.CallOptions = GR.CallOptions.with_bin_header(opts0, "x-req-bin", raw_req)
    opts2 : GR.CallOptions = GR.CallOptions.with_bin_header(opts1, "x-multi-bin", part1)
    opts3 : GR.CallOptions = GR.CallOptions.with_bin_header(opts2, "x-multi-bin", part2)
    r_ok : GR.ResponseOutcome(S.PB_demo_Value) <- S.PB_demo_Echo.call_with_options.Say(conn, S.PB_demo_Value{42}, opts3)
    check_bin_ok(r_ok, raw_req, Wire.H2.append_bytes(part1, part2))

    r_det : GR.ResponseOutcome(S.PB_demo_Value) <- S.PB_demo_Echo.call_with_options.Say(conn, S.PB_demo_Value{911}, GR.CallOptions.default(3000))
    check_bin_err_details(r_det)

    # Invalid base64 in raw *-bin header must fail validation locally with INVALID_ARGUMENT (3)
    bad_opts : GR.CallOptions = GR.CallOptions.with_header(GR.CallOptions.default(3000), "x-bad-bin", "not!valid!b64")
    r_bad : GR.ResponseOutcome(S.PB_demo_Value) <- S.PB_demo_Echo.call_with_options.Say(conn, S.PB_demo_Value{1}, bad_opts)
    expect_resp_err(S.PB_demo_Value, "invalid *-bin base64", r_bad, 3)

    GR.close(conn)
    GR.ServerHandle.shutdown(handle, 3000))

# 4. Configurable max receive & send message size tests (including >4 MiB!)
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
    # 4a. Client max_send_size, max_recv_size, and default 4 MiB rejection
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

    # 4b. Server max_recv_size enforcement
    with_h2c(~handle_transfer, GR.ServeOptions.with_max_recv_size(GR.ServeOptions.default(), 1024),
      p2 => h2 => do IO<Unit>:
        c2_res : Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)> <- GR.connect_h2c("127.0.0.1", p2, 3000)
        +c2 : Chan(H2.H2Msg) <- unwrap_conn("limits c2", c2_res)
        r_srecv : GR.ResponseOutcome(S.PB_demo_Blob) <- S.PB_demo_Transfer.call_with_options.Echo(c2,
          S.PB_demo_Blob{medium}, GR.CallOptions.default(3000))
        expect_resp_err(S.PB_demo_Blob, "server max_recv_size", r_srecv, 8)
        GR.close(c2)
        GR.ServerHandle.shutdown(h2, 3000))

    # 4c. Server max_send_size enforcement
    with_h2c(~handle_transfer, GR.ServeOptions.with_max_send_size(GR.ServeOptions.default(), 1024),
      p3 => h3 => do IO<Unit>:
        c3_res : Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)> <- GR.connect_h2c("127.0.0.1", p3, 3000)
        +c3 : Chan(H2.H2Msg) <- unwrap_conn("limits c3", c3_res)
        r_ssend : GR.ResponseOutcome(S.PB_demo_Blob) <- S.PB_demo_Transfer.call_with_options.Echo(c3,
          S.PB_demo_Blob{medium}, GR.CallOptions.default(3000))
        expect_resp_err(S.PB_demo_Blob, "server max_send_size", r_ssend, 8)
        GR.close(c3)
        GR.ServerHandle.shutdown(h3, 3000))

    # 4d. Raised 8 MiB limits round-trip a 4,400,000-byte (>4 MiB) payload cleanly!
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

# 5. Graceful server shutdown (GOAWAY draining active streams)
# ------------------------------------------------------------

def test_goaway_shutdown() -> IO(Unit):
  with_h2c(~handle_echo, GR.ServeOptions.default(), +port => handle => do IO<Unit>:
    c_res : Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)> <- GR.connect_h2c("127.0.0.1", port, 3000)
    +conn : Chan(H2.H2Msg) <- unwrap_conn("goaway connect", c_res)

    # Confirm connection is live, then start an in-flight 250ms RPC.
    warm : GR.Outcome(S.PB_demo_Value) <- S.PB_demo_Echo.call.Say(conn, S.PB_demo_Value{1}, 3000)
    expect_outcome_val("goaway warmup", warm, 1)
    inflight : Chan(GR.Outcome(S.PB_demo_Value)) <-
      IO.fork(GR.Outcome(S.PB_demo_Value), S.PB_demo_Echo.call.Say(conn, S.PB_demo_Value{88}, 5000))
    IO.sleep(40)

    # Trigger graceful GOAWAY shutdown while stream is in flight.
    t0 : Nat <- IO.now()
    GR.ServerHandle.shutdown(handle, 5000)
    t1 : Nat <- IO.now()
    elapsed : U32 = U32.from_nat(Nat.sub(t1, t0))
    expect_ok(U32.is_lt(elapsed, 3000), "GOAWAY shutdown waited for drain timeout instead of draining cleanly")

    # In-flight RPC MUST have completed cleanly before close.
    got : GR.Outcome(S.PB_demo_Value) <- IO.join(GR.Outcome(S.PB_demo_Value), inflight)
    expect_outcome_val("goaway in-flight RPC", got, 88)

    # Subsequent RPC on old conn and new TCP connect must both fail.
    after : GR.Outcome(S.PB_demo_Value) <- S.PB_demo_Echo.call.Say(conn, S.PB_demo_Value{2}, 1000)
    expect_any_fail(S.PB_demo_Value, "goaway post-shutdown RPC", after)
    new_c : Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)> <- GR.connect_h2c("127.0.0.1", port, 500)
    expect_conn_fail("goaway post-shutdown connect", new_c))

# 6. Client PING, background keepalive, and reconnect helper
# ----------------------------------------------------------

def delayed_unix_server(path: String, delay_ms: U32) -> IO(Unit):
  do IO<Unit>:
    IO.sleep(delay_ms)
    l : Listener <- IO.try(Listener, Tr.Transport.unix_listen(path, 384))
    GR.serve(~handle_echo, l)

def test_ping_keepalive_reconnect(+sock_dir: String) -> IO(Unit):
  do IO<Unit>:
    with_h2c(~handle_echo, GR.ServeOptions.default(), port => handle => do IO<Unit>:
      c_res : Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)> <- GR.connect_h2c("127.0.0.1", port, 3000)
      +conn : Chan(H2.H2Msg) <- unwrap_conn("ping connect", c_res)

      p1 : Result<&2, &2, GR.GStatus, U32> <- GR.ping(conn, 2000)
      expect_ping_ok("h2c ping", p1)

      stop : Chan(Unit) <- GR.keepalive(conn, 40, 1000)
      IO.sleep(130)
      u1 : GR.Outcome(S.PB_demo_Value) <- S.PB_demo_Echo.call.Say(conn, S.PB_demo_Value{42}, 3000)
      expect_outcome_val("after keepalive pings", u1, 42)
      Chan.close(Unit, stop)

      GR.close(conn)
      IO.sleep(25)
      p_closed : Result<&2, &2, GR.GStatus, U32> <- GR.ping(conn, 500)
      expect_ping_fail("ping after close", p_closed)
      GR.ServerHandle.shutdown(handle, 3000))

    # GR.reconnect_unix / GR.reconnect retries until delayed Unix server comes up
    +delayed : String = sock_dir ++ "/reconnect.sock"
    IO.spawn(Unit, delayed_unix_server(delayed, 120))
    rc_res : Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)> <-
      GR.reconnect_unix(delayed, 12, 30)
    +rconn : Chan(H2.H2Msg) <- unwrap_conn("reconnect delayed unix", rc_res)
    ru : GR.Outcome(S.PB_demo_Value) <- S.PB_demo_Echo.call.Say(rconn, S.PB_demo_Value{42}, 3000)
    expect_outcome_val("reconnect RPC", ru, 42)
    GR.close(rconn)

    # GR.reconnect fails cleanly when attempts exhausted
    bad_rc : Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)> <-
      GR.reconnect(~String, ~GR.connect_unix, sock_dir ++ "/never_exists.sock", 2, 10)
    expect_conn_fail("reconnect exhausted", bad_rc)

def run(args: List<String>) -> IO(Unit):
  match args:
    case [_, certs, sock_dir]:
      do IO<Unit>:
        test_tls_and_mtls(certs)
        test_gzip()
        test_bin_metadata_and_details()
        test_message_size_limits()
        test_goaway_shutdown()
        test_ping_keepalive_reconnect(sock_dir)
        IO.print("Wave 1 transport v1.0 integration tests passed")
        IO.exit(0)
    case _: IO.die(Unit, 1, "usage: transport_v1 <certs_dir> <sock_dir>")

def main() -> IO(Unit):
  IO.bind(List<String>, Unit, IO.args(), run)
