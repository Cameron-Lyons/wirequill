# Bidirectional external gRPC (h2c, h2s TLS/mTLS, gzip, *-bin/status-details,
# >4 MiB limits, multiplexed deadlines, GOAWAY, PING) and ProtoJSON interop
# driver paired with tests/grpc_interop.py.
import Base
import ./schema.bend as S
import ./grpc_runtime.bend as GR
import ./h2_conn.bend as H2
import ./h2_wire.bend as Wire
import ./hpack.bend as Hp
import ./transport.bend as Tr

def require(ok: Bool, why: String) -> IO(Unit):
  match ok:
    case True{}: IO.pure(Unit, Unit{})
    case False{}: IO.die(Unit, 1, why)

def maybe_eq(got: Maybe<&2, String>, expected: String) -> Bool:
  match got:
    case Some{v}: String.eq(v, expected)
    case None{}: False{}

def bytes_eq(a: List<&2, U32>, b: List<&2, U32>) -> Bool:
  match a b:
    case Nil{} Nil{}: True{}
    case Con{x, xt} Con{y, yt}: U32.is_eq(x, y) && bytes_eq(xt, yt)
    case _ _: False{}

def maybe_bytes_eq(m: Maybe<&2, List<&2, U32>>, want: List<&2, U32>) -> Bool:
  match m:
    case Some{got}: bytes_eq(got, want)
    case None{}: False{}

def has_no_headers(meta: GR.ResponseMeta) -> Bool:
  match meta:
    case GR.ResponseMeta{hs, _}: List.is_empty(&2, Hp.Header, hs)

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

def sum(values: List<&2, S.PB_demo_Value>, acc: U32) -> U32:
  match values:
    case Nil{}: acc
    case Con{S.PB_demo_Value{v}, rest}: sum(rest, U32.add(v, acc))

def collected(r: GR.Outcome(List<&2, S.PB_demo_Value>)) -> GR.Outcome(S.PB_demo_Value):
  match r:
    case Fail{st}: Fail{st}
    case Done{values}: Done{S.PB_demo_Value{sum(values, 0)}}

def must_encode_val(v: S.PB_demo_Value) -> List<&2, U32>:
  Maybe.default(&2, List<&2, U32>, S.PB_demo_Value.encode(v), Nil{})

# ---------------------------------------------------------------------------
# Server handlers (Python grpcio client -> Bend server)
# ---------------------------------------------------------------------------

def ctx_timeout(ctx: GR.Context) -> U32:
  match ctx:
    case GR.Context{_, ms}: ms

def attach_req_bin(got: Maybe<&2, List<&2, U32>>, reply: GR.ServerReply<S.PB_demo_Value>) -> GR.ServerReply<S.PB_demo_Value>:
  match got:
    case None{}: reply
    case Some{bs}: GR.ServerReply.with_bin_header(S.PB_demo_Value, reply, "x-echo-req-bin", bs)

def attach_multi_bin(got: List<&2, List<&2, U32>>, reply: GR.ServerReply<S.PB_demo_Value>) -> GR.ServerReply<S.PB_demo_Value>:
  match got:
    case Nil{}: reply
    case Con{h, t}: GR.ServerReply.with_bin_trailer(S.PB_demo_Value, reply, "x-echo-multi-bin", Wire.H2.concat_bytes(Con{h, t}))

def attach_bin_echo(+ctx: GR.Context, reply: GR.ServerReply<S.PB_demo_Value>) -> GR.ServerReply<S.PB_demo_Value>:
  r1 = attach_req_bin(GR.Context.bin_header(ctx, "x-req-bin"), reply)
  attach_multi_bin(GR.Context.bin_headers_for(ctx, "x-multi-bin"), r1)

def srv_say(ctx: GR.Context, value: S.PB_demo_Value) -> IO(GR.ServerReply<S.PB_demo_Value>):
  match value:
    case S.PB_demo_Value{13}:
      IO.pure(GR.ServerReply<S.PB_demo_Value>, GR.ServerReply.err(S.PB_demo_Value,
        GR.GStatus{7, "denied: café 100%\nnext"},
        [Hp.Header{"x-err-init", "before-abort"}],
        [Hp.Header{"x-err-trail", "after-abort"}]))
    case S.PB_demo_Value{14}:
      IO.pure(GR.ServerReply<S.PB_demo_Value>, GR.ServerReply.err(S.PB_demo_Value,
        GR.GStatus{5, "missing item 50%"},
        Nil{},
        [Hp.Header{"x-err-trail", "trailers-only"}]))
    case S.PB_demo_Value{911}:
      details = must_encode_val(S.PB_demo_Value{777})
      IO.pure(GR.ServerReply<S.PB_demo_Value>, GR.ServerReply.err_with_details(S.PB_demo_Value,
        GR.GStatus{3, "structured invalid argument"},
        details,
        [GR.bin_header("x-err-init-bin", [255, 0, 170, 85])],
        [Hp.Header{"x-err-kind", "validation"}]))
    case S.PB_demo_Value{88}:
      do IO<GR.ServerReply<S.PB_demo_Value>>:
        IO.sleep(250)
        return GR.ServerReply.ok(S.PB_demo_Value, S.PB_demo_Value{88}, Nil{}, Nil{})
    case S.PB_demo_Value{99}:
      do IO<GR.ServerReply<S.PB_demo_Value>>:
        IO.sleep(500)
        return GR.ServerReply.ok(S.PB_demo_Value, S.PB_demo_Value{99}, Nil{}, Nil{})
    case v:
      +c : GR.Context = ctx
      auth = Maybe.default(&2, String, GR.Context.authority(c), "")
      cid = Maybe.default(&2, String, GR.Context.header(c, "x-client-id"), "")
      multi = String.join(GR.Context.headers_for(c, "x-multi"), ",")
      tms = U32.show(ctx_timeout(c))
      base = GR.ServerReply.ok(S.PB_demo_Value,
        v,
        [
          Hp.Header{"x-seen-authority", auth},
          Hp.Header{"x-echo-client-id", cid},
          Hp.Header{"x-seen-timeout-ms", tms}
        ],
        [
          Hp.Header{"x-echo-multi", multi},
          Hp.Header{"x-server-trail", "unary-ok"}
        ])
      IO.pure(GR.ServerReply<S.PB_demo_Value>, attach_bin_echo(c, base))

def srv_list(ctx: GR.Context, value: S.PB_demo_Value, out: GR.MetaWrite<S.PB_demo_Value>) -> IO(Unit):
  +c : GR.Context = ctx
  auth = Maybe.default(&2, String, GR.Context.authority(c), "")
  cid = Maybe.default(&2, String, GR.Context.header(c, "x-client-id"), "")
  GR.write_list_meta(~S.PB_demo_Value, GR.ServerReply.ok(List<&2, S.PB_demo_Value>,
    [S.PB_demo_Value{1}, value],
    [
      Hp.Header{"x-stream-init", "list-start"},
      Hp.Header{"x-seen-authority", auth},
      Hp.Header{"x-echo-client-id", cid}
    ],
    [Hp.Header{"x-stream-trail", "list-end"}]), out)

def srv_collect(ctx: GR.Context, input: IO(GR.Read<S.PB_demo_Value>)) -> IO(GR.ServerReply<S.PB_demo_Value>):
  +c : GR.Context = ctx
  auth = Maybe.default(&2, String, GR.Context.authority(c), "")
  cid = Maybe.default(&2, String, GR.Context.header(c, "x-client-id"), "")
  do IO<GR.ServerReply<S.PB_demo_Value>>:
    r : GR.Outcome(List<&2, S.PB_demo_Value>) <- GR.all(~S.PB_demo_Value, input)
    return GR.ServerReply{collected(r), GR.ResponseMeta{
      [Hp.Header{"x-collect-init", "collect-start"}, Hp.Header{"x-seen-authority", auth}],
      [Hp.Header{"x-collect-trail", "collect-end"}, Hp.Header{"x-echo-client-id", cid}]}}

def echo_chat(fuel: Nat, item: GR.Read<S.PB_demo_Value>, out: GR.MetaWrite<S.PB_demo_Value>,
  trailers: List<&2, Hp.Header>) -> IO(Unit):
  match fuel item out:
    case _ _ GR.FailedMetaWrite{_}: IO.pure(Unit, Unit{})
    case _ GR.End{} GR.MetaWrite{_, _, finish}: finish(GR.GStatus{0, ""}, trailers)
    case _ GR.Refused{st} GR.MetaWrite{_, _, finish}: finish(st, trailers)
    case 0n _ GR.MetaWrite{_, _, finish}: finish(GR.GStatus{8, "stream limit exceeded"}, Nil{})
    case 1n+f GR.Item{v, next} GR.MetaWrite{_, send, _}:
      do IO<Unit>:
        w : GR.MetaWrite<S.PB_demo_Value> <- send(v)
        ev : GR.Read<S.PB_demo_Value> <- next(Unit{})
        echo_chat(f, ev, w, trailers)

def start_chat(out: GR.MetaWrite<S.PB_demo_Value>, headers: List<&2, Hp.Header>,
  trailers: List<&2, Hp.Header>, input: IO(GR.Read<S.PB_demo_Value>)) -> IO(Unit):
  match out:
    case GR.FailedMetaWrite{_}: IO.pure(Unit, Unit{})
    case GR.MetaWrite{send_h, _, _}:
      do IO<Unit>:
        w : GR.MetaWrite<S.PB_demo_Value> <- send_h(headers)
        ev : GR.Read<S.PB_demo_Value> <- input
        echo_chat(H2.H2io.fuel(), ev, w, trailers)

def srv_chat(ctx: GR.Context, input: IO(GR.Read<S.PB_demo_Value>), out: GR.MetaWrite<S.PB_demo_Value>) -> IO(Unit):
  +c : GR.Context = ctx
  auth = Maybe.default(&2, String, GR.Context.authority(c), "")
  cid = Maybe.default(&2, String, GR.Context.header(c, "x-client-id"), "")
  start_chat(out,
    [Hp.Header{"x-chat-init", "chat-start"}, Hp.Header{"x-seen-authority", auth}],
    [Hp.Header{"x-chat-trail", "chat-end"}, Hp.Header{"x-echo-client-id", cid}],
    input)

def srv_blob_echo(ctx: GR.Context, blob: S.PB_demo_Blob) -> IO(GR.Outcome(S.PB_demo_Blob)):
  IO.pure(GR.Outcome(S.PB_demo_Blob), Done{blob})

def srv_blob_stream(ctx: GR.Context, blob: S.PB_demo_Blob) -> IO(GR.Outcome(List<&2, S.PB_demo_Blob>)):
  +b : S.PB_demo_Blob = blob
  IO.pure(GR.Outcome(List<&2, S.PB_demo_Blob>), Done{[b, b]})

def dispatch_service(is_transfer: Bool, path: String, ctx: GR.Context, inp: GR.Cursor, sink: GR.GSink) -> IO(Unit):
  match is_transfer:
    case True{}: S.PB_demo_Transfer.accept(S.PB_demo_Transfer.Handlers{srv_blob_echo, srv_blob_stream}, GR.Call{path, ctx, inp, sink})
    case False{}: S.PB_demo_Echo.accept_meta(S.PB_demo_Echo.MetaHandlers{srv_say, srv_list, srv_collect, srv_chat}, GR.Call{path, ctx, inp, sink})

def handle_server(call: GR.Call) -> IO(Unit):
  GR.Call{+path, ctx, inp, sink} = call
  dispatch_service(String.starts_with(path, "/demo.Transfer/"), path, ctx, inp, sink)

def server_opts() -> GR.ServeOptions:
  s0 = GR.ServeOptions.with_gzip(GR.ServeOptions.default())
  s1 = GR.ServeOptions.with_max_recv_size(s0, 8388608)
  GR.ServeOptions.with_max_send_size(s1, 8388608)

def finish_shutdown(r: File & Result<&1, &1, U32 & String, List<&2, U32>>, handle: GR.ServerHandle) -> IO(Unit):
  (f2, _) = r
  do IO<Unit>:
    File.close(f2)
    GR.ServerHandle.shutdown(handle, 5000)
    IO.print("SHUTDOWN_OK")
    IO.exit(0)

def wait_shutdown_signal(handle: GR.ServerHandle) -> IO(Unit):
  do IO<Unit>:
    f : File <- IO.try(File, File.open("/dev/stdin", "r"))
    r : File & Result<&1, &1, U32 & String, List<&2, U32>> <- File.read_bytes(f, 1)
    finish_shutdown(r, handle)

def run_server_h2c(port: U32) -> IO(Unit):
  do IO<Unit>:
    listener : Listener <- IO.try(Listener, TCP.listen("127.0.0.1", port))
    handle : GR.ServerHandle <- GR.serve_with_options(~handle_server, listener, server_opts())
    IO.print("READY")
    wait_shutdown_signal(handle)

def load_server_tls(cert_pem: String, key_pem: String, ca_path: Maybe<&2, String>) -> IO(GR.TlsServerConfig):
  match ca_path:
    case None{}: IO.pure(GR.TlsServerConfig, GR.TlsServerConfig.with_pem(cert_pem, key_pem))
    case Some{cp}:
      do IO<GR.TlsServerConfig>:
        ca_pem : String <- IO.try(String, Tr.Transport.read_pem(cp))
        return GR.TlsServerConfig.with_mtls_pem(cert_pem, key_pem, ca_pem)

def run_server_h2s(port: U32, cert_path: String, key_path: String, ca_path: Maybe<&2, String>) -> IO(Unit):
  do IO<Unit>:
    cert_pem : String <- IO.try(String, Tr.Transport.read_pem(cert_path))
    key_pem : String <- IO.try(String, Tr.Transport.read_pem(key_path))
    tls : GR.TlsServerConfig <- load_server_tls(cert_pem, key_pem, ca_path)
    listener : Listener <- IO.try(Listener, TCP.listen("127.0.0.1", port))
    handle : GR.ServerHandle <- GR.serve_tls(~handle_server, listener, tls, server_opts())
    IO.print("READY")
    wait_shutdown_signal(handle)

# ---------------------------------------------------------------------------
# Client checks (Bend client -> Python grpcio server)
# ---------------------------------------------------------------------------

def unwrap_conn(label: String, r: Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)>) -> IO(Chan(H2.H2Msg)):
  match r:
    case Done{c}: IO.pure(Chan(H2.H2Msg), c)
    case Fail{GR.GStatus{code, msg}}:
      IO.die(Chan(H2.H2Msg), 1, label ++ ": connect failed (" ++ U32.show(code) ++ "): " ++ msg)

def check_unary(r: GR.ResponseOutcome(S.PB_demo_Value), want_auth: String) -> IO(Unit):
  match r:
    case Done{GR.CallResult{S.PB_demo_Value{42}, +meta}}:
      +got_auth = Maybe.default(&2, String, GR.ResponseMeta.header(meta, "x-seen-authority"), "<none>")
      +got_cid = Maybe.default(&2, String, GR.ResponseMeta.header(meta, "x-echo-client-id"), "<none>")
      +got_multi = Maybe.default(&2, String, GR.ResponseMeta.trailer(meta, "x-echo-multi"), "<none>")
      +got_trail = Maybe.default(&2, String, GR.ResponseMeta.trailer(meta, "x-server-trail"), "<none>")
      ok = String.eq(got_auth, want_auth)
        && String.eq(got_cid, "bend-1")
        && String.eq(got_multi, "one,two")
        && String.eq(got_trail, "unary-ok")
      require(ok, "unary interop metadata or authority mismatch: auth=" ++ got_auth
        ++ " cid=" ++ got_cid ++ " multi=" ++ got_multi ++ " trail=" ++ got_trail)
    case Fail{GR.CallError{GR.GStatus{code, msg}, _}}:
      IO.die(Unit, 1, "unary interop failed: " ++ U32.show(code) ++ " " ++ msg)
    case _: IO.die(Unit, 1, "unary interop wrong payload")

def check_list(r: GR.ResponseOutcome(List<&2, S.PB_demo_Value>), want_auth: String) -> IO(Unit):
  match r:
    case Done{GR.CallResult{[S.PB_demo_Value{1}, S.PB_demo_Value{42}], +meta}}:
      ok = maybe_eq(GR.ResponseMeta.header(meta, "x-stream-init"), "list-start")
        && maybe_eq(GR.ResponseMeta.header(meta, "x-seen-authority"), want_auth)
        && maybe_eq(GR.ResponseMeta.header(meta, "x-echo-client-id"), "bend-list")
        && maybe_eq(GR.ResponseMeta.trailer(meta, "x-stream-trail"), "list-end")
      require(ok, "server-stream interop metadata mismatch")
    case Fail{GR.CallError{GR.GStatus{code, msg}, _}}:
      IO.die(Unit, 1, "server-stream interop failed: " ++ U32.show(code) ++ " " ++ msg)
    case _: IO.die(Unit, 1, "server-stream interop wrong payload")

def check_stream_end(ev: GR.MetaRead<S.PB_demo_Value>, first_ok: Bool) -> GR.ResponseOutcome(S.PB_demo_Value):
  match ev first_ok:
    case GR.MetaEnd{meta} True{}: Done{GR.CallResult{S.PB_demo_Value{42}, meta}}
    case GR.MetaEnd{meta} False{}: Fail{GR.CallError{GR.GStatus{13, "missing init header on first item"}, meta}}
    case GR.MetaRefused{err} _: Fail{err}
    case GR.MetaItem{_, _, _} _: Fail{GR.CallError{GR.GStatus{13, "unexpected extra stream item"}, GR.ResponseMeta.empty()}}

def consume_list_second(ev: GR.MetaRead<S.PB_demo_Value>, first_ok: Bool) -> IO(GR.ResponseOutcome(S.PB_demo_Value)):
  match ev:
    case GR.MetaItem{S.PB_demo_Value{42}, _, next}:
      do IO<GR.ResponseOutcome(S.PB_demo_Value)>:
        end_ev : GR.MetaRead<S.PB_demo_Value> <- next(Unit{})
        return check_stream_end(end_ev, first_ok)
    case GR.MetaRefused{err}: IO.pure(GR.ResponseOutcome(S.PB_demo_Value), Fail{err})
    case _: IO.pure(GR.ResponseOutcome(S.PB_demo_Value), Fail{GR.CallError{GR.GStatus{13, "wrong second stream item"}, GR.ResponseMeta.empty()}})

def consume_list_first(ev: GR.MetaRead<S.PB_demo_Value>) -> IO(GR.ResponseOutcome(S.PB_demo_Value)):
  match ev:
    case GR.MetaItem{S.PB_demo_Value{1}, hs, next}:
      first_ok = maybe_eq(GR.header(hs, "x-stream-init"), "list-start")
      do IO<GR.ResponseOutcome(S.PB_demo_Value)>:
        second : GR.MetaRead<S.PB_demo_Value> <- next(Unit{})
        consume_list_second(second, first_ok)
    case GR.MetaRefused{err}: IO.pure(GR.ResponseOutcome(S.PB_demo_Value), Fail{err})
    case _: IO.pure(GR.ResponseOutcome(S.PB_demo_Value), Fail{GR.CallError{GR.GStatus{13, "wrong first stream item"}, GR.ResponseMeta.empty()}})

def check_stream_live(r: GR.ResponseOutcome(S.PB_demo_Value)) -> IO(Unit):
  match r:
    case Done{GR.CallResult{S.PB_demo_Value{42}, +meta}}:
      ok = maybe_eq(GR.ResponseMeta.header(meta, "x-stream-init"), "list-start")
        && maybe_eq(GR.ResponseMeta.trailer(meta, "x-stream-trail"), "list-end")
      require(ok, "incremental server-stream interop metadata mismatch")
    case Fail{GR.CallError{GR.GStatus{code, msg}, _}}:
      IO.die(Unit, 1, "incremental server-stream failed: " ++ U32.show(code) ++ " " ++ msg)
    case _: IO.die(Unit, 1, "incremental server-stream wrong payload")

def check_collect(r: GR.ResponseOutcome(S.PB_demo_Value), want_auth: String) -> IO(Unit):
  match r:
    case Done{GR.CallResult{S.PB_demo_Value{42}, +meta}}:
      ok = maybe_eq(GR.ResponseMeta.header(meta, "x-collect-init"), "collect-start")
        && maybe_eq(GR.ResponseMeta.header(meta, "x-seen-authority"), want_auth)
        && maybe_eq(GR.ResponseMeta.trailer(meta, "x-collect-trail"), "collect-end")
        && maybe_eq(GR.ResponseMeta.trailer(meta, "x-echo-client-id"), "bend-collect")
      require(ok, "client-stream interop metadata mismatch")
    case Fail{GR.CallError{GR.GStatus{code, msg}, _}}:
      IO.die(Unit, 1, "client-stream interop failed: " ++ U32.show(code) ++ " " ++ msg)
    case _: IO.die(Unit, 1, "client-stream interop wrong payload")

def chat_second_go(ok_h: Bool, hs: List<&2, Hp.Header>, next: Unit -> IO(GR.MetaRead<S.PB_demo_Value>),
  writer: GR.Write<S.PB_demo_Value>) -> IO(GR.ResponseOutcome(S.PB_demo_Value)):
  match ok_h:
    case False{}: IO.pure(GR.ResponseOutcome(S.PB_demo_Value), Fail{GR.CallError{GR.GStatus{13, "missing x-chat-init"}, GR.ResponseMeta{hs, Nil{}}}})
    case True{}: GR.client_one_meta(~S.PB_demo_Value, ~S.PB_demo_Value, [S.PB_demo_Value{42}], writer, next(Unit{}))

def chat_second(first: GR.MetaRead<S.PB_demo_Value>, writer: GR.Write<S.PB_demo_Value>) -> IO(GR.ResponseOutcome(S.PB_demo_Value)):
  match first:
    case GR.MetaItem{S.PB_demo_Value{1}, +hs, next}:
      chat_second_go(maybe_eq(GR.header(hs, "x-chat-init"), "chat-start"), hs, next, writer)
    case GR.MetaRefused{err}: IO.pure(GR.ResponseOutcome(S.PB_demo_Value), Fail{err})
    case _: IO.pure(GR.ResponseOutcome(S.PB_demo_Value), Fail{GR.CallError{GR.GStatus{13, "wrong first duplex chat item"}, GR.ResponseMeta.empty()}})

def chat_duplex(out: GR.Write<S.PB_demo_Value>, input: IO(GR.MetaRead<S.PB_demo_Value>)) -> IO(GR.ResponseOutcome(S.PB_demo_Value)):
  match out:
    case GR.FailedWrite{st}: IO.pure(GR.ResponseOutcome(S.PB_demo_Value), Fail{GR.CallError{st, GR.ResponseMeta.empty()}})
    case GR.Write{send, _}:
      do IO<GR.ResponseOutcome(S.PB_demo_Value)>:
        w : GR.Write<S.PB_demo_Value> <- send(S.PB_demo_Value{1})
        first : GR.MetaRead<S.PB_demo_Value> <- input
        chat_second(first, w)

def check_chat_duplex(r: GR.ResponseOutcome(S.PB_demo_Value), want_auth: String) -> IO(Unit):
  match r:
    case Done{GR.CallResult{S.PB_demo_Value{42}, +meta}}:
      ok = maybe_eq(GR.ResponseMeta.header(meta, "x-chat-init"), "chat-start")
        && maybe_eq(GR.ResponseMeta.header(meta, "x-seen-authority"), want_auth)
        && maybe_eq(GR.ResponseMeta.trailer(meta, "x-chat-trail"), "chat-end")
        && maybe_eq(GR.ResponseMeta.trailer(meta, "x-echo-client-id"), "bend-chat")
      require(ok, "duplex bidi-stream interop metadata mismatch")
    case Fail{GR.CallError{GR.GStatus{code, msg}, _}}:
      IO.die(Unit, 1, "duplex bidi-stream interop failed: " ++ U32.show(code) ++ " " ++ msg)
    case _: IO.die(Unit, 1, "duplex bidi-stream interop wrong payload")

def check_chat_batch(r: GR.ResponseOutcome(List<&2, S.PB_demo_Value>)) -> IO(Unit):
  match r:
    case Done{GR.CallResult{[S.PB_demo_Value{3}, S.PB_demo_Value{4}], +meta}}:
      ok = maybe_eq(GR.ResponseMeta.header(meta, "x-chat-init"), "chat-start")
        && maybe_eq(GR.ResponseMeta.trailer(meta, "x-chat-trail"), "chat-end")
      require(ok, "batch bidi-stream interop metadata mismatch")
    case _: IO.die(Unit, 1, "batch bidi-stream interop failed")

def check_err_with_init(r: GR.ResponseOutcome(S.PB_demo_Value)) -> IO(Unit):
  match r:
    case Fail{GR.CallError{GR.GStatus{7, +msg}, +meta}}:
      ok = String.eq(msg, "denied: café 100%\nnext")
        && maybe_eq(GR.ResponseMeta.header(meta, "x-err-init"), "before-abort")
        && maybe_eq(GR.ResponseMeta.trailer(meta, "x-err-trail"), "after-abort")
      require(ok, "error status/message/metadata mismatch: " ++ msg)
    case Fail{GR.CallError{GR.GStatus{code, msg}, _}}:
      IO.die(Unit, 1, "wrong error status: " ++ U32.show(code) ++ " " ++ msg)
    case Done{_}: IO.die(Unit, 1, "expected PERMISSION_DENIED error")

def check_err_trailers_only(r: GR.ResponseOutcome(S.PB_demo_Value)) -> IO(Unit):
  match r:
    case Fail{GR.CallError{GR.GStatus{5, +msg}, +meta}}:
      ok = String.eq(msg, "missing item 50%")
        && has_no_headers(meta)
        && maybe_eq(GR.ResponseMeta.trailer(meta, "x-err-trail"), "trailers-only")
      require(ok, "trailers-only error mismatch: " ++ msg)
    case Fail{GR.CallError{GR.GStatus{code, msg}, _}}:
      IO.die(Unit, 1, "wrong trailers-only error status: " ++ U32.show(code) ++ " " ++ msg)
    case Done{_}: IO.die(Unit, 1, "expected NOT_FOUND error")

def check_timeout(r: GR.ResponseOutcome(S.PB_demo_Value)) -> IO(Unit):
  match r:
    case Fail{GR.CallError{GR.GStatus{4, _}, _}}: IO.pure(Unit, Unit{})
    case Fail{GR.CallError{GR.GStatus{code, msg}, _}}:
      IO.die(Unit, 1, "expected DEADLINE_EXCEEDED (4), got " ++ U32.show(code) ++ " " ++ msg)
    case Done{_}: IO.die(Unit, 1, "expected DEADLINE_EXCEEDED error")

def is_val_777(m: Maybe<&2, S.PB_demo_Value>) -> Bool:
  match m:
    case Some{S.PB_demo_Value{777}}: True{}
    case _: False{}

def check_decoded_detail(m: Maybe<&2, List<&2, U32>>) -> Bool:
  match m:
    case None{}: False{}
    case Some{bs}: is_val_777(S.PB_demo_Value.decode(bs))

def check_bin_ok(r: GR.ResponseOutcome(S.PB_demo_Value), want_req: List<&2, U32>, want_joined: List<&2, U32>) -> IO(Unit):
  match r:
    case Done{GR.CallResult{S.PB_demo_Value{42}, +meta}}:
      ok = maybe_bytes_eq(GR.ResponseMeta.bin_header(meta, "x-echo-req-bin"), want_req)
        && maybe_bytes_eq(GR.ResponseMeta.bin_trailer(meta, "x-echo-multi-bin"), want_joined)
      require(ok, "*-bin metadata interop mismatch")
    case Fail{GR.CallError{GR.GStatus{code, msg}, _}}:
      IO.die(Unit, 1, "*-bin RPC failed: " ++ U32.show(code) ++ " " ++ msg)
    case _: IO.die(Unit, 1, "*-bin wrong payload")

def check_bin_err_details(r: GR.ResponseOutcome(S.PB_demo_Value)) -> IO(Unit):
  match r:
    case Fail{+err}:
      match err:
        case GR.CallError{GR.GStatus{3, "structured invalid argument"}, +meta}:
          ok = maybe_bytes_eq(GR.ResponseMeta.bin_header(meta, "x-err-init-bin"), [255, 0, 170, 85])
            && maybe_eq(GR.ResponseMeta.trailer(meta, "x-err-kind"), "validation")
            && check_decoded_detail(GR.CallError.status_details(err))
          require(ok, "grpc-status-details-bin interop mismatch")
        case GR.CallError{GR.GStatus{code, msg}, _}:
          IO.die(Unit, 1, "status-details wrong error: " ++ U32.show(code) ++ " " ++ msg)
    case Done{_}: IO.die(Unit, 1, "expected status-details error")

def check_blob_len_sum(label: String, r: GR.ResponseOutcome(S.PB_demo_Blob), +want_len: U32, +want_sum: U32) -> IO(Unit):
  match r:
    case Done{GR.CallResult{S.PB_demo_Blob{+got}, _}}:
      +gl = Wire.H2.len(got)
      +gs = checksum(got)
      require(U32.is_eq(gl, want_len) && U32.is_eq(gs, want_sum),
        label ++ ": expected len=" ++ U32.show(want_len) ++ " sum=" ++ U32.show(want_sum)
        ++ ", got len=" ++ U32.show(gl) ++ " sum=" ++ U32.show(gs))
    case Fail{GR.CallError{GR.GStatus{code, msg}, _}}:
      IO.die(Unit, 1, label ++ " failed: " ++ U32.show(code) ++ " " ++ msg)

def check_ping(label: String, r: Result<&2, &2, GR.GStatus, U32>) -> IO(Unit):
  match r:
    case Done{_}: IO.pure(Unit, Unit{})
    case Fail{GR.GStatus{code, msg}}:
      IO.die(Unit, 1, label ++ " PING failed: " ++ U32.show(code) ++ " " ++ msg)

def run_large_check(do_large: Bool, conn: Chan(H2.H2Msg), auth: String) -> IO(Unit):
  match do_large:
    case False{}: IO.pure(Unit, Unit{})
    case True{}:
      +big : List<&2, U32> = make_pattern(4608n, 1024n, 7)
      +bsum : U32 = checksum(big)
      bopts = GR.CallOptions.with_max_send_size(
        GR.CallOptions.with_max_recv_size(
          GR.CallOptions.with_authority(GR.CallOptions.default(30000), auth), 8388608), 8388608)
      do IO<Unit>:
        r_big : GR.ResponseOutcome(S.PB_demo_Blob) <- S.PB_demo_Transfer.call_with_options.Echo(conn, S.PB_demo_Blob{big}, bopts)
        check_blob_len_sum("4.5 MiB interop", r_big, 4718592, bsum)

def run_client_suite(+conn: Chan(H2.H2Msg), +auth: String, run_large: Bool) -> IO(Unit):
  +raw_req : List<&2, U32> = [0, 1, 2, 127, 128, 254, 255]
  +p1 : List<&2, U32> = [10, 0, 20]
  +p2 : List<&2, U32> = [250, 255]
  +gz_data : List<&2, U32> = make_pattern(64n, 256n, 2)
  +gz_sum : U32 = checksum(gz_data)
  do IO<Unit>:
    +unary_opts : GR.CallOptions = GR.CallOptions.with_metadata(
      GR.CallOptions.with_authority(GR.CallOptions.default(5000), auth),
      [Hp.Header{"x-client-id", "bend-1"}, Hp.Header{"x-multi", "one"}, Hp.Header{"x-multi", "two"}])
    r_u : GR.ResponseOutcome(S.PB_demo_Value) <- S.PB_demo_Echo.call_with_options.Say(conn, S.PB_demo_Value{42}, unary_opts)
    check_unary(r_u, auth)

    list_opts : GR.CallOptions = GR.CallOptions.with_metadata(
      GR.CallOptions.with_authority(GR.CallOptions.default(5000), auth),
      [Hp.Header{"x-client-id", "bend-list"}])
    r_l : GR.ResponseOutcome(List<&2, S.PB_demo_Value>) <- S.PB_demo_Echo.call_with_options.List(conn, S.PB_demo_Value{42}, list_opts)
    check_list(r_l, auth)

    r_ls : GR.ResponseOutcome(S.PB_demo_Value) <- S.PB_demo_Echo.stream_with_options.List(~S.PB_demo_Value, conn, S.PB_demo_Value{42},
      input => IO.bind(GR.MetaRead<S.PB_demo_Value>, GR.ResponseOutcome(S.PB_demo_Value), input, consume_list_first),
      GR.CallOptions.with_metadata(GR.CallOptions.with_authority(GR.CallOptions.default(5000), auth),
        [Hp.Header{"x-client-id", "bend-list"}]))
    check_stream_live(r_ls)

    col_opts : GR.CallOptions = GR.CallOptions.with_metadata(
      GR.CallOptions.with_authority(GR.CallOptions.default(5000), auth),
      [Hp.Header{"x-client-id", "bend-collect"}])
    r_c : GR.ResponseOutcome(S.PB_demo_Value) <- S.PB_demo_Echo.call_with_options.Collect(conn, [S.PB_demo_Value{12}, S.PB_demo_Value{30}], col_opts)
    check_collect(r_c, auth)

    chat_opts : GR.CallOptions = GR.CallOptions.with_metadata(
      GR.CallOptions.with_authority(GR.CallOptions.default(5000), auth),
      [Hp.Header{"x-client-id", "bend-chat"}])
    r_bd : GR.ResponseOutcome(S.PB_demo_Value) <- S.PB_demo_Echo.exchange_with_options.Chat(~S.PB_demo_Value, conn, chat_duplex, chat_opts)
    check_chat_duplex(r_bd, auth)

    r_bb : GR.ResponseOutcome(List<&2, S.PB_demo_Value>) <- S.PB_demo_Echo.call_with_options.Chat(conn, [S.PB_demo_Value{3}, S.PB_demo_Value{4}],
      GR.CallOptions.with_metadata(GR.CallOptions.with_authority(GR.CallOptions.default(5000), auth),
        [Hp.Header{"x-client-id", "bend-chat"}]))
    check_chat_batch(r_bb)

    # Error statuses & metadata
    r_e1 : GR.ResponseOutcome(S.PB_demo_Value) <- S.PB_demo_Echo.call_with_options.Say(conn, S.PB_demo_Value{13}, GR.CallOptions.default(5000))
    check_err_with_init(r_e1)
    r_e2 : GR.ResponseOutcome(S.PB_demo_Value) <- S.PB_demo_Echo.call_with_options.Say(conn, S.PB_demo_Value{14}, GR.CallOptions.default(5000))
    check_err_trailers_only(r_e2)

    # *-bin binary metadata & grpc-status-details-bin
    bopts0 : GR.CallOptions = GR.CallOptions.with_authority(GR.CallOptions.default(5000), auth)
    bopts1 : GR.CallOptions = GR.CallOptions.with_bin_header(bopts0, "x-req-bin", raw_req)
    bopts2 : GR.CallOptions = GR.CallOptions.with_bin_header(bopts1, "x-multi-bin", p1)
    bopts3 : GR.CallOptions = GR.CallOptions.with_bin_header(bopts2, "x-multi-bin", p2)
    r_bin : GR.ResponseOutcome(S.PB_demo_Value) <- S.PB_demo_Echo.call_with_options.Say(conn, S.PB_demo_Value{42}, bopts3)
    check_bin_ok(r_bin, raw_req, Wire.H2.append_bytes(p1, p2))
    r_det : GR.ResponseOutcome(S.PB_demo_Value) <- S.PB_demo_Echo.call_with_options.Say(conn, S.PB_demo_Value{911}, GR.CallOptions.default(5000))
    check_bin_err_details(r_det)

    # gzip compression (both directions against Python grpcio)
    gz_opts : GR.CallOptions = GR.CallOptions.with_gzip(GR.CallOptions.with_authority(GR.CallOptions.default(10000), auth))
    r_gz : GR.ResponseOutcome(S.PB_demo_Blob) <- S.PB_demo_Transfer.call_with_options.Echo(conn, S.PB_demo_Blob{gz_data}, gz_opts)
    check_blob_len_sum("gzip interop", r_gz, 16384, gz_sum)

    # Configurable >4 MiB payload (4.5 MiB = 4,718,592 bytes)
    run_large_check(run_large, conn, auth)

    # Multiplexed concurrent deadline cancellations on ONE shared HTTP/2 connection
    t1 : Chan(GR.ResponseOutcome(S.PB_demo_Value)) <- IO.fork(GR.ResponseOutcome(S.PB_demo_Value),
      S.PB_demo_Echo.call_with_options.Say(conn, S.PB_demo_Value{99}, GR.CallOptions.default(40)))
    t2 : Chan(GR.ResponseOutcome(S.PB_demo_Value)) <- IO.fork(GR.ResponseOutcome(S.PB_demo_Value),
      S.PB_demo_Echo.call_with_options.Say(conn, S.PB_demo_Value{42}, unary_opts))
    t3 : Chan(GR.ResponseOutcome(S.PB_demo_Value)) <- IO.fork(GR.ResponseOutcome(S.PB_demo_Value),
      S.PB_demo_Echo.call_with_options.Say(conn, S.PB_demo_Value{99}, GR.CallOptions.default(50)))
    t4 : Chan(GR.ResponseOutcome(S.PB_demo_Value)) <- IO.fork(GR.ResponseOutcome(S.PB_demo_Value),
      S.PB_demo_Echo.call_with_options.Say(conn, S.PB_demo_Value{42}, unary_opts))
    t5 : Chan(GR.ResponseOutcome(S.PB_demo_Value)) <- IO.fork(GR.ResponseOutcome(S.PB_demo_Value),
      S.PB_demo_Echo.call_with_options.Say(conn, S.PB_demo_Value{99}, GR.CallOptions.default(45)))
    t6 : Chan(GR.ResponseOutcome(S.PB_demo_Value)) <- IO.fork(GR.ResponseOutcome(S.PB_demo_Value),
      S.PB_demo_Echo.call_with_options.Say(conn, S.PB_demo_Value{42}, unary_opts))
    r1 : GR.ResponseOutcome(S.PB_demo_Value) <- IO.join(GR.ResponseOutcome(S.PB_demo_Value), t1)
    r2 : GR.ResponseOutcome(S.PB_demo_Value) <- IO.join(GR.ResponseOutcome(S.PB_demo_Value), t2)
    r3 : GR.ResponseOutcome(S.PB_demo_Value) <- IO.join(GR.ResponseOutcome(S.PB_demo_Value), t3)
    r4 : GR.ResponseOutcome(S.PB_demo_Value) <- IO.join(GR.ResponseOutcome(S.PB_demo_Value), t4)
    r5 : GR.ResponseOutcome(S.PB_demo_Value) <- IO.join(GR.ResponseOutcome(S.PB_demo_Value), t5)
    r6 : GR.ResponseOutcome(S.PB_demo_Value) <- IO.join(GR.ResponseOutcome(S.PB_demo_Value), t6)
    check_timeout(r1)
    check_unary(r2, auth)
    check_timeout(r3)
    check_unary(r4, auth)
    check_timeout(r5)
    check_unary(r6, auth)

    # PING and post-multiplexed-cancellation health check
    p_res : Result<&2, &2, GR.GStatus, U32> <- GR.ping(conn, 5000)
    check_ping("client ping", p_res)
    r_after : GR.ResponseOutcome(S.PB_demo_Value) <- S.PB_demo_Echo.call_with_options.Say(conn, S.PB_demo_Value{42}, unary_opts)
    check_unary(r_after, auth)

def run_client_h2c(port: U32) -> IO(Unit):
  do IO<Unit>:
    c_res : Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)> <- GR.connect_h2c("127.0.0.1", port, 5000)
    +conn : Chan(H2.H2Msg) <- unwrap_conn("client h2c", c_res)
    run_client_suite(conn, "bend-client.interop.test:8443", True{})
    GR.close(conn)
    IO.print("Bend client (h2c) -> Python grpcio server passed")
    IO.exit(0)

type CertPair is Data:
  CertPair{cert: String, key: String}

def load_client_tls(ca_pem: String, mtls_paths: Maybe<&2, CertPair>) -> IO(GR.TlsClientConfig):
  match mtls_paths:
    case None{}: IO.pure(GR.TlsClientConfig, GR.TlsClientConfig.with_ca_pem("localhost", ca_pem))
    case Some{CertPair{cp, kp}}:
      do IO<GR.TlsClientConfig>:
        cli_cert : String <- IO.try(String, Tr.Transport.read_pem(cp))
        cli_key : String <- IO.try(String, Tr.Transport.read_pem(kp))
        return GR.TlsClientConfig.with_mtls_pem("localhost", ca_pem, cli_cert, cli_key)

def run_client_h2s(port: U32, ca_path: String, mtls_paths: Maybe<&2, CertPair>) -> IO(Unit):
  do IO<Unit>:
    ca_pem : String <- IO.try(String, Tr.Transport.read_pem(ca_path))
    tls : GR.TlsClientConfig <- load_client_tls(ca_pem, mtls_paths)
    c_res : Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)> <- GR.connect_h2s("127.0.0.1", port, tls, 5000)
    +conn : Chan(H2.H2Msg) <- unwrap_conn("client h2s", c_res)
    run_client_suite(conn, "localhost", True{})
    GR.close(conn)
    IO.print("Bend client (h2s) -> Python grpcio server passed")
    IO.exit(0)

def parse_port_val(raw: String, m: Maybe<&2, U32>) -> IO(U32):
  match m:
    case Some{p}: IO.pure(U32, p)
    case None{}: IO.die(U32, 2, "invalid port: " ++ raw)

def parse_port(+s: String) -> IO(U32):
  parse_port_val(s, U32.read(s))

def launch(args: List<String>) -> IO(Unit):
  match args:
    case [_, "server", port_str]:
      do IO<Unit>:
        port : U32 <- parse_port(port_str)
        run_server_h2c(port)
    case [_, "server-h2s", port_str, cert_p, key_p]:
      do IO<Unit>:
        port : U32 <- parse_port(port_str)
        run_server_h2s(port, cert_p, key_p, None{})
    case [_, "server-mtls", port_str, cert_p, key_p, ca_p]:
      do IO<Unit>:
        port : U32 <- parse_port(port_str)
        run_server_h2s(port, cert_p, key_p, Some{ca_p})
    case [_, "client", port_str]:
      do IO<Unit>:
        port : U32 <- parse_port(port_str)
        run_client_h2c(port)
    case [_, "client-h2s", port_str, ca_p]:
      do IO<Unit>:
        port : U32 <- parse_port(port_str)
        run_client_h2s(port, ca_p, None{})
    case [_, "client-mtls", port_str, ca_p, cert_p, key_p]:
      do IO<Unit>:
        port : U32 <- parse_port(port_str)
        run_client_h2s(port, ca_p, Some{CertPair{cert_p, key_p}})
    case _: IO.die(Unit, 2, "invalid external_interop arguments")

def main() -> IO(Unit):
  IO.bind(List<String>, Unit, IO.args(), launch)
