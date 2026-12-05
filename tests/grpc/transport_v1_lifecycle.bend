# Wave 1 transport metadata & lifecycle integration suite (Echo service):
# - Binary metadata (*-bin) headers/trailers + grpc-status-details-bin protobuf round-trip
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

def must_encode_val(v: S.PB_demo_Value) -> List<&2, U32>:
  Maybe.default(&2, List<&2, U32>, S.PB_demo_Value.encode(v), Nil{})

# Single unified MetaHandlers dispatch for binary metadata, GOAWAY delay (88), and PING/reconnect.
def echo_meta_say(ctx: GR.Context, value: S.PB_demo_Value) -> IO(GR.ServerReply<S.PB_demo_Value>):
  match value:
    case S.PB_demo_Value{88}:
      do IO<GR.ServerReply<S.PB_demo_Value>>:
        IO.sleep(250)
        return GR.ServerReply.ok(S.PB_demo_Value, S.PB_demo_Value{88}, Nil{}, Nil{})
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

def echo_meta_list(ctx: GR.Context, v: S.PB_demo_Value, out: GR.MetaWrite<S.PB_demo_Value>) -> IO(Unit):
  GR.write_list_meta(~S.PB_demo_Value, GR.ServerReply.ok(List<&2, S.PB_demo_Value>, [v], Nil{}, Nil{}), out)

def echo_meta_collect(ctx: GR.Context, inp: IO(GR.Read<S.PB_demo_Value>)) -> IO(GR.ServerReply<S.PB_demo_Value>):
  IO.pure(GR.ServerReply<S.PB_demo_Value>, GR.ServerReply.ok(S.PB_demo_Value, S.PB_demo_Value{0}, Nil{}, Nil{}))

def echo_meta_chat(ctx: GR.Context, inp: IO(GR.Read<S.PB_demo_Value>), out: GR.MetaWrite<S.PB_demo_Value>) -> IO(Unit):
  GR.write_list_meta(~S.PB_demo_Value, GR.ServerReply.ok(List<&2, S.PB_demo_Value>, Nil{}, Nil{}, Nil{}), out)

def handle_meta(call: GR.Call) -> IO(Unit):
  S.PB_demo_Echo.accept_meta(S.PB_demo_Echo.MetaHandlers{echo_meta_say, echo_meta_list, echo_meta_collect, echo_meta_chat}, call)

def with_h2c_pair(pair: Listener & U32, opts: GR.ServeOptions,
  body: U32 -> GR.ServerHandle -> IO(Unit)) -> IO(Unit):
  (l, port) = pair
  do IO<Unit>:
    h : GR.ServerHandle <- GR.serve_with_options(~handle_meta, l, opts)
    body(port, h)

def with_h2c(opts: GR.ServeOptions,
  body: U32 -> GR.ServerHandle -> IO(Unit)) -> IO(Unit):
  do IO<Unit>:
    pair : Listener & U32 <- IO.try(Listener & U32, Tr.Transport.tcp_listen("127.0.0.1", 0))
    with_h2c_pair(pair, opts, body)

# 1. Binary metadata (*-bin) & grpc-status-details-bin tests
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
        case GR.CallError{GR.GStatus{+code, +msg}, +meta}:
          ok = U32.is_eq(code, 3)
            && String.eq(msg, "structured invalid argument")
            && maybe_bytes_eq(GR.ResponseMeta.bin_header(meta, "x-err-init-bin"), [255, 0, 170, 85])
            && maybe_str_eq(GR.ResponseMeta.trailer(meta, "x-err-kind"), "validation")
            && check_decoded_detail(GR.CallError.status_details(err))
            && check_decoded_detail(GR.ResponseMeta.status_details(meta))
          expect_ok(ok, "grpc-status-details-bin decode mismatch (" ++ U32.show(code) ++ "): " ++ msg)
    case Done{_}: IO.die(Unit, 1, "expected error with grpc-status-details-bin")

def test_bin_metadata_and_details() -> IO(Unit):
  +raw_req : List<&2, U32> = [0, 1, 2, 127, 128, 254, 255]
  +part1 : List<&2, U32> = [10, 0, 20]
  +part2 : List<&2, U32> = [250, 255]
  with_h2c(GR.ServeOptions.default(), port => handle => do IO<Unit>:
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

# 2. Graceful server shutdown (GOAWAY draining active streams)
# ------------------------------------------------------------

def test_goaway_shutdown() -> IO(Unit):
  with_h2c(GR.ServeOptions.default(), +port => handle => do IO<Unit>:
    c_res : Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)> <- GR.connect_h2c("127.0.0.1", port, 3000)
    +conn : Chan(H2.H2Msg) <- unwrap_conn("goaway connect", c_res)

    warm : GR.Outcome(S.PB_demo_Value) <- S.PB_demo_Echo.call.Say(conn, S.PB_demo_Value{1}, 3000)
    expect_outcome_val("goaway warmup", warm, 1)
    inflight : Chan(GR.Outcome(S.PB_demo_Value)) <-
      IO.fork(GR.Outcome(S.PB_demo_Value), S.PB_demo_Echo.call.Say(conn, S.PB_demo_Value{88}, 5000))
    IO.sleep(40)

    t0 : Nat <- IO.now()
    GR.ServerHandle.shutdown(handle, 5000)
    t1 : Nat <- IO.now()
    elapsed : U32 = U32.from_nat(Nat.sub(t1, t0))
    expect_ok(U32.is_lt(elapsed, 3000), "GOAWAY shutdown waited for drain timeout instead of draining cleanly")

    got : GR.Outcome(S.PB_demo_Value) <- IO.join(GR.Outcome(S.PB_demo_Value), inflight)
    expect_outcome_val("goaway in-flight RPC", got, 88)

    after : GR.Outcome(S.PB_demo_Value) <- S.PB_demo_Echo.call.Say(conn, S.PB_demo_Value{2}, 1000)
    expect_any_fail(S.PB_demo_Value, "goaway post-shutdown RPC", after)
    new_c : Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)> <- GR.connect_h2c("127.0.0.1", port, 500)
    expect_conn_fail("goaway post-shutdown connect", new_c))

# 3. Client PING, background keepalive, and reconnect helper
# ----------------------------------------------------------

def delayed_unix_server(path: String, delay_ms: U32) -> IO(Unit):
  do IO<Unit>:
    IO.sleep(delay_ms)
    l : Listener <- IO.try(Listener, Tr.Transport.unix_listen(path, 384))
    _ : GR.ServerHandle <- GR.serve_with_options(~handle_meta, l, GR.ServeOptions.default())
    return Unit{}

def test_ping_keepalive_reconnect(+sock_dir: String) -> IO(Unit):
  do IO<Unit>:
    with_h2c(GR.ServeOptions.default(), port => handle => do IO<Unit>:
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

    +delayed : String = sock_dir ++ "/reconnect.sock"
    IO.spawn(Unit, delayed_unix_server(delayed, 120))
    rc_res : Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)> <-
      GR.reconnect_unix(delayed, 12, 30)
    +rconn : Chan(H2.H2Msg) <- unwrap_conn("reconnect delayed unix", rc_res)
    ru : GR.Outcome(S.PB_demo_Value) <- S.PB_demo_Echo.call.Say(rconn, S.PB_demo_Value{42}, 3000)
    expect_outcome_val("reconnect RPC", ru, 42)
    GR.close(rconn)

    bad_rc : Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)> <-
      GR.reconnect(~String, ~GR.connect_unix, sock_dir ++ "/never_exists.sock", 2, 10)
    expect_conn_fail("reconnect exhausted", bad_rc)

def run(args: List<String>) -> IO(Unit):
  match args:
    case [_, sock_dir]:
      do IO<Unit>:
        test_bin_metadata_and_details()
        test_goaway_shutdown()
        test_ping_keepalive_reconnect(sock_dir)
        IO.print("Wave 1 transport metadata & lifecycle tests passed")
        IO.exit(0)
    case _: IO.die(Unit, 1, "usage: transport_v1_lifecycle <sock_dir>")

def main() -> IO(Unit):
  IO.bind(List<String>, Unit, IO.args(), run)
