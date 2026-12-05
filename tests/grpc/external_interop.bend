import Base
import ./schema.bend as S
import ./grpc_runtime.bend as GR
import 0xc8d18670ba37041507e7f53cc7972ec6/src/grpc.bend as G
import 0xc8d18670ba37041507e7f53cc7972ec6/src/h2io.bend as H2
import 0xc8d18670ba37041507e7f53cc7972ec6/src/http.bend as Http

def require(ok: Bool, why: String) -> IO(Unit):
  match ok:
    case True{}: IO.pure(Unit, Unit{})
    case False{}: IO.die(Unit, 1, why)

def maybe_eq(got: Maybe<&2, String>, expected: String) -> Bool:
  match got:
    case Some{v}: String.eq(v, expected)
    case None{}: False{}

def has_no_headers(meta: GR.ResponseMeta) -> Bool:
  match meta:
    case GR.ResponseMeta{hs, _}: List.is_empty(&2, Http.Header, hs)

def sum(values: List<&2, S.PB_demo_Value>, acc: U32) -> U32:
  match values:
    case Nil{}: acc
    case Con{S.PB_demo_Value{v}, rest}: sum(rest, U32.add(v, acc))

def collected(r: GR.Outcome(List<&2, S.PB_demo_Value>)) -> GR.Outcome(S.PB_demo_Value):
  match r:
    case Fail{st}: Fail{st}
    case Done{values}: Done{S.PB_demo_Value{sum(values, 0)}}

# Server handlers (Python grpcio client -> Bend server)
def ctx_timeout(ctx: GR.Context) -> U32:
  match ctx:
    case GR.Context{_, ms}: ms

def srv_say(ctx: GR.Context, value: S.PB_demo_Value) -> IO(GR.ServerReply<S.PB_demo_Value>):
  match value:
    case S.PB_demo_Value{13}:
      IO.pure(GR.ServerReply<S.PB_demo_Value>, GR.ServerReply.err(S.PB_demo_Value,
        G.GStatus{7, "denied: café 100%\nnext"},
        [Http.Header{"x-err-init", "before-abort"}],
        [Http.Header{"x-err-trail", "after-abort"}]))
    case S.PB_demo_Value{14}:
      IO.pure(GR.ServerReply<S.PB_demo_Value>, GR.ServerReply.err(S.PB_demo_Value,
        G.GStatus{5, "missing item 50%"},
        Nil{},
        [Http.Header{"x-err-trail", "trailers-only"}]))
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
      IO.pure(GR.ServerReply<S.PB_demo_Value>, GR.ServerReply.ok(S.PB_demo_Value,
        v,
        [
          Http.Header{"x-seen-authority", auth},
          Http.Header{"x-echo-client-id", cid},
          Http.Header{"x-seen-timeout-ms", tms}
        ],
        [
          Http.Header{"x-echo-multi", multi},
          Http.Header{"x-server-trail", "unary-ok"}
        ]))

def srv_list(ctx: GR.Context, value: S.PB_demo_Value, out: GR.MetaWrite<S.PB_demo_Value>) -> IO(Unit):
  +c : GR.Context = ctx
  auth = Maybe.default(&2, String, GR.Context.authority(c), "")
  cid = Maybe.default(&2, String, GR.Context.header(c, "x-client-id"), "")
  GR.write_list_meta(~S.PB_demo_Value, GR.ServerReply.ok(List<&2, S.PB_demo_Value>,
    [S.PB_demo_Value{1}, value],
    [
      Http.Header{"x-stream-init", "list-start"},
      Http.Header{"x-seen-authority", auth},
      Http.Header{"x-echo-client-id", cid}
    ],
    [Http.Header{"x-stream-trail", "list-end"}]), out)

def srv_collect(ctx: GR.Context, input: IO(GR.Read<S.PB_demo_Value>)) -> IO(GR.ServerReply<S.PB_demo_Value>):
  +c : GR.Context = ctx
  auth = Maybe.default(&2, String, GR.Context.authority(c), "")
  cid = Maybe.default(&2, String, GR.Context.header(c, "x-client-id"), "")
  do IO<GR.ServerReply<S.PB_demo_Value>>:
    r : GR.Outcome(List<&2, S.PB_demo_Value>) <- GR.all(~S.PB_demo_Value, input)
    return GR.ServerReply{collected(r), GR.ResponseMeta{
      [Http.Header{"x-collect-init", "collect-start"}, Http.Header{"x-seen-authority", auth}],
      [Http.Header{"x-collect-trail", "collect-end"}, Http.Header{"x-echo-client-id", cid}]}}

def echo_chat(fuel: Nat, item: GR.Read<S.PB_demo_Value>, out: GR.MetaWrite<S.PB_demo_Value>,
  trailers: List<&2, Http.Header>) -> IO(Unit):
  match fuel item out:
    case _ _ GR.FailedMetaWrite{_}: IO.pure(Unit, Unit{})
    case _ GR.End{} GR.MetaWrite{_, _, finish}: finish(G.GStatus{0, ""}, trailers)
    case _ GR.Refused{st} GR.MetaWrite{_, _, finish}: finish(st, trailers)
    case 0n _ GR.MetaWrite{_, _, finish}: finish(G.GStatus{8, "stream limit exceeded"}, Nil{})
    case 1n+f GR.Item{v, next} GR.MetaWrite{_, send, _}:
      do IO<Unit>:
        w : GR.MetaWrite<S.PB_demo_Value> <- send(v)
        ev : GR.Read<S.PB_demo_Value> <- next(Unit{})
        echo_chat(f, ev, w, trailers)

def start_chat(out: GR.MetaWrite<S.PB_demo_Value>, headers: List<&2, Http.Header>,
  trailers: List<&2, Http.Header>, input: IO(GR.Read<S.PB_demo_Value>)) -> IO(Unit):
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
    [Http.Header{"x-chat-init", "chat-start"}, Http.Header{"x-seen-authority", auth}],
    [Http.Header{"x-chat-trail", "chat-end"}, Http.Header{"x-echo-client-id", cid}],
    input)

def handle_server(call: GR.Call) -> IO(Unit):
  S.PB_demo_Echo.accept_meta(S.PB_demo_Echo.MetaHandlers{srv_say, srv_list, srv_collect, srv_chat}, call)

def run_server(port: U32) -> IO(Unit):
  do IO<Unit>:
    listener : Listener <- IO.try(Listener, TCP.listen("127.0.0.1", port))
    IO.print("READY")
    GR.serve(~handle_server, listener)

# Client checks (Bend client -> Python grpcio server)
def check_unary(r: GR.ResponseOutcome(S.PB_demo_Value)) -> IO(Unit):
  match r:
    case Done{GR.CallResult{S.PB_demo_Value{42}, +meta}}:
      +got_auth = Maybe.default(&2, String, GR.ResponseMeta.header(meta, "x-seen-authority"), "<none>")
      +got_cid = Maybe.default(&2, String, GR.ResponseMeta.header(meta, "x-echo-client-id"), "<none>")
      +got_multi = Maybe.default(&2, String, GR.ResponseMeta.trailer(meta, "x-echo-multi"), "<none>")
      +got_trail = Maybe.default(&2, String, GR.ResponseMeta.trailer(meta, "x-server-trail"), "<none>")
      ok = String.eq(got_auth, "bend-client.interop.test:8443")
        && String.eq(got_cid, "bend-1")
        && String.eq(got_multi, "one,two")
        && String.eq(got_trail, "unary-ok")
      require(ok, "unary interop metadata or authority mismatch: auth=" ++ got_auth
        ++ " cid=" ++ got_cid ++ " multi=" ++ got_multi ++ " trail=" ++ got_trail)
    case Fail{GR.CallError{G.GStatus{code, msg}, _}}:
      IO.die(Unit, 1, "unary interop failed: " ++ U32.show(code) ++ " " ++ msg)
    case _: IO.die(Unit, 1, "unary interop wrong payload")

def check_list(r: GR.ResponseOutcome(List<&2, S.PB_demo_Value>)) -> IO(Unit):
  match r:
    case Done{GR.CallResult{[S.PB_demo_Value{1}, S.PB_demo_Value{42}], +meta}}:
      ok = maybe_eq(GR.ResponseMeta.header(meta, "x-stream-init"), "list-start")
        && maybe_eq(GR.ResponseMeta.header(meta, "x-seen-authority"), "bend-stream.interop.test:8443")
        && maybe_eq(GR.ResponseMeta.header(meta, "x-echo-client-id"), "bend-list")
        && maybe_eq(GR.ResponseMeta.trailer(meta, "x-stream-trail"), "list-end")
      require(ok, "server-stream interop metadata mismatch")
    case Fail{GR.CallError{G.GStatus{code, msg}, _}}:
      IO.die(Unit, 1, "server-stream interop failed: " ++ U32.show(code) ++ " " ++ msg)
    case _: IO.die(Unit, 1, "server-stream interop wrong payload")

def check_stream_end(ev: GR.MetaRead<S.PB_demo_Value>, first_ok: Bool) -> GR.ResponseOutcome(S.PB_demo_Value):
  match ev first_ok:
    case GR.MetaEnd{meta} True{}: Done{GR.CallResult{S.PB_demo_Value{42}, meta}}
    case GR.MetaEnd{meta} False{}: Fail{GR.CallError{G.GStatus{13, "missing init header on first item"}, meta}}
    case GR.MetaRefused{err} _: Fail{err}
    case GR.MetaItem{_, _, _} _: Fail{GR.CallError{G.GStatus{13, "unexpected extra stream item"}, GR.ResponseMeta.empty()}}

def consume_list_second(ev: GR.MetaRead<S.PB_demo_Value>, first_ok: Bool) -> IO(GR.ResponseOutcome(S.PB_demo_Value)):
  match ev:
    case GR.MetaItem{S.PB_demo_Value{42}, _, next}:
      do IO<GR.ResponseOutcome(S.PB_demo_Value)>:
        end_ev : GR.MetaRead<S.PB_demo_Value> <- next(Unit{})
        return check_stream_end(end_ev, first_ok)
    case GR.MetaRefused{err}: IO.pure(GR.ResponseOutcome(S.PB_demo_Value), Fail{err})
    case _: IO.pure(GR.ResponseOutcome(S.PB_demo_Value), Fail{GR.CallError{G.GStatus{13, "wrong second stream item"}, GR.ResponseMeta.empty()}})

def consume_list_first(ev: GR.MetaRead<S.PB_demo_Value>) -> IO(GR.ResponseOutcome(S.PB_demo_Value)):
  match ev:
    case GR.MetaItem{S.PB_demo_Value{1}, hs, next}:
      first_ok = maybe_eq(GR.header(hs, "x-stream-init"), "list-start")
      do IO<GR.ResponseOutcome(S.PB_demo_Value)>:
        second : GR.MetaRead<S.PB_demo_Value> <- next(Unit{})
        consume_list_second(second, first_ok)
    case GR.MetaRefused{err}: IO.pure(GR.ResponseOutcome(S.PB_demo_Value), Fail{err})
    case _: IO.pure(GR.ResponseOutcome(S.PB_demo_Value), Fail{GR.CallError{G.GStatus{13, "wrong first stream item"}, GR.ResponseMeta.empty()}})

def check_stream_live(r: GR.ResponseOutcome(S.PB_demo_Value)) -> IO(Unit):
  match r:
    case Done{GR.CallResult{S.PB_demo_Value{42}, +meta}}:
      ok = maybe_eq(GR.ResponseMeta.header(meta, "x-stream-init"), "list-start")
        && maybe_eq(GR.ResponseMeta.trailer(meta, "x-stream-trail"), "list-end")
      require(ok, "incremental server-stream interop metadata mismatch")
    case Fail{GR.CallError{G.GStatus{code, msg}, _}}:
      IO.die(Unit, 1, "incremental server-stream failed: " ++ U32.show(code) ++ " " ++ msg)
    case _: IO.die(Unit, 1, "incremental server-stream wrong payload")

def check_collect(r: GR.ResponseOutcome(S.PB_demo_Value)) -> IO(Unit):
  match r:
    case Done{GR.CallResult{S.PB_demo_Value{42}, +meta}}:
      ok = maybe_eq(GR.ResponseMeta.header(meta, "x-collect-init"), "collect-start")
        && maybe_eq(GR.ResponseMeta.header(meta, "x-seen-authority"), "bend-collect.interop.test:8443")
        && maybe_eq(GR.ResponseMeta.trailer(meta, "x-collect-trail"), "collect-end")
        && maybe_eq(GR.ResponseMeta.trailer(meta, "x-echo-client-id"), "bend-collect")
      require(ok, "client-stream interop metadata mismatch")
    case Fail{GR.CallError{G.GStatus{code, msg}, _}}:
      IO.die(Unit, 1, "client-stream interop failed: " ++ U32.show(code) ++ " " ++ msg)
    case _: IO.die(Unit, 1, "client-stream interop wrong payload")

def chat_second_go(ok_h: Bool, hs: List<&2, Http.Header>, next: Unit -> IO(GR.MetaRead<S.PB_demo_Value>),
  writer: GR.Write<S.PB_demo_Value>) -> IO(GR.ResponseOutcome(S.PB_demo_Value)):
  match ok_h:
    case False{}: IO.pure(GR.ResponseOutcome(S.PB_demo_Value), Fail{GR.CallError{G.GStatus{13, "missing x-chat-init"}, GR.ResponseMeta{hs, Nil{}}}})
    case True{}: GR.client_one_meta(~S.PB_demo_Value, ~S.PB_demo_Value, [S.PB_demo_Value{42}], writer, next(Unit{}))

def chat_second(first: GR.MetaRead<S.PB_demo_Value>, writer: GR.Write<S.PB_demo_Value>) -> IO(GR.ResponseOutcome(S.PB_demo_Value)):
  match first:
    case GR.MetaItem{S.PB_demo_Value{1}, +hs, next}:
      chat_second_go(maybe_eq(GR.header(hs, "x-chat-init"), "chat-start"), hs, next, writer)
    case GR.MetaRefused{err}: IO.pure(GR.ResponseOutcome(S.PB_demo_Value), Fail{err})
    case _: IO.pure(GR.ResponseOutcome(S.PB_demo_Value), Fail{GR.CallError{G.GStatus{13, "wrong first duplex chat item"}, GR.ResponseMeta.empty()}})

def chat_duplex(out: GR.Write<S.PB_demo_Value>, input: IO(GR.MetaRead<S.PB_demo_Value>)) -> IO(GR.ResponseOutcome(S.PB_demo_Value)):
  match out:
    case GR.FailedWrite{st}: IO.pure(GR.ResponseOutcome(S.PB_demo_Value), Fail{GR.CallError{st, GR.ResponseMeta.empty()}})
    case GR.Write{send, _}:
      do IO<GR.ResponseOutcome(S.PB_demo_Value)>:
        w : GR.Write<S.PB_demo_Value> <- send(S.PB_demo_Value{1})
        first : GR.MetaRead<S.PB_demo_Value> <- input
        chat_second(first, w)

def check_chat_duplex(r: GR.ResponseOutcome(S.PB_demo_Value)) -> IO(Unit):
  match r:
    case Done{GR.CallResult{S.PB_demo_Value{42}, +meta}}:
      ok = maybe_eq(GR.ResponseMeta.header(meta, "x-chat-init"), "chat-start")
        && maybe_eq(GR.ResponseMeta.header(meta, "x-seen-authority"), "bend-chat.interop.test:8443")
        && maybe_eq(GR.ResponseMeta.trailer(meta, "x-chat-trail"), "chat-end")
        && maybe_eq(GR.ResponseMeta.trailer(meta, "x-echo-client-id"), "bend-chat")
      require(ok, "duplex bidi-stream interop metadata mismatch")
    case Fail{GR.CallError{G.GStatus{code, msg}, _}}:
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
    case Fail{GR.CallError{G.GStatus{7, +msg}, +meta}}:
      ok = String.eq(msg, "denied: café 100%\nnext")
        && maybe_eq(GR.ResponseMeta.header(meta, "x-err-init"), "before-abort")
        && maybe_eq(GR.ResponseMeta.trailer(meta, "x-err-trail"), "after-abort")
      require(ok, "error status/message/metadata mismatch: " ++ msg)
    case Fail{GR.CallError{G.GStatus{code, msg}, _}}:
      IO.die(Unit, 1, "wrong error status: " ++ U32.show(code) ++ " " ++ msg)
    case Done{_}: IO.die(Unit, 1, "expected PERMISSION_DENIED error")

def check_err_trailers_only(r: GR.ResponseOutcome(S.PB_demo_Value)) -> IO(Unit):
  match r:
    case Fail{GR.CallError{G.GStatus{5, +msg}, +meta}}:
      ok = String.eq(msg, "missing item 50%")
        && has_no_headers(meta)
        && maybe_eq(GR.ResponseMeta.trailer(meta, "x-err-trail"), "trailers-only")
      require(ok, "trailers-only error mismatch: " ++ msg)
    case Fail{GR.CallError{G.GStatus{code, msg}, _}}:
      IO.die(Unit, 1, "wrong trailers-only error status: " ++ U32.show(code) ++ " " ++ msg)
    case Done{_}: IO.die(Unit, 1, "expected NOT_FOUND error")

def check_timeout(r: GR.ResponseOutcome(S.PB_demo_Value)) -> IO(Unit):
  match r:
    case Fail{GR.CallError{G.GStatus{4, _}, _}}: IO.pure(Unit, Unit{})
    case Fail{GR.CallError{G.GStatus{code, msg}, _}}:
      IO.die(Unit, 1, "expected DEADLINE_EXCEEDED (4), got " ++ U32.show(code) ++ " " ++ msg)
    case Done{_}: IO.die(Unit, 1, "expected DEADLINE_EXCEEDED error")

def run_client(port: U32) -> IO(Unit):
  do IO<Unit>:
    sock : Socket <- IO.try(Socket, TCP.connect("127.0.0.1", port))
    +conn : Chan(H2.H2Msg) <- H2.H2io.client(sock)
    +unary_opts : GR.CallOptions = GR.CallOptions{"bend-client.interop.test:8443", [
      Http.Header{"x-client-id", "bend-1"},
      Http.Header{"x-multi", "one"},
      Http.Header{"x-multi", "two"}
    ], 5000}
    r_u : GR.ResponseOutcome(S.PB_demo_Value) <- S.PB_demo_Echo.call_with_options.Say(conn, S.PB_demo_Value{42}, unary_opts)
    check_unary(r_u)
    list_opts : GR.CallOptions = GR.CallOptions{"bend-stream.interop.test:8443", [
      Http.Header{"x-client-id", "bend-list"}
    ], 5000}
    r_l : GR.ResponseOutcome(List<&2, S.PB_demo_Value>) <- S.PB_demo_Echo.call_with_options.List(conn, S.PB_demo_Value{42}, list_opts)
    check_list(r_l)
    r_ls : GR.ResponseOutcome(S.PB_demo_Value) <- S.PB_demo_Echo.stream_with_options.List(~S.PB_demo_Value, conn, S.PB_demo_Value{42},
      input => IO.bind(GR.MetaRead<S.PB_demo_Value>, GR.ResponseOutcome(S.PB_demo_Value), input, consume_list_first),
      GR.CallOptions{"bend-stream.interop.test:8443", [Http.Header{"x-client-id", "bend-list"}], 5000})
    check_stream_live(r_ls)
    col_opts : GR.CallOptions = GR.CallOptions{"bend-collect.interop.test:8443", [
      Http.Header{"x-client-id", "bend-collect"}
    ], 5000}
    r_c : GR.ResponseOutcome(S.PB_demo_Value) <- S.PB_demo_Echo.call_with_options.Collect(conn, [S.PB_demo_Value{12}, S.PB_demo_Value{30}], col_opts)
    check_collect(r_c)
    chat_opts : GR.CallOptions = GR.CallOptions{"bend-chat.interop.test:8443", [
      Http.Header{"x-client-id", "bend-chat"}
    ], 5000}
    r_bd : GR.ResponseOutcome(S.PB_demo_Value) <- S.PB_demo_Echo.exchange_with_options.Chat(~S.PB_demo_Value, conn, chat_duplex, chat_opts)
    check_chat_duplex(r_bd)
    r_bb : GR.ResponseOutcome(List<&2, S.PB_demo_Value>) <- S.PB_demo_Echo.call_with_options.Chat(conn, [S.PB_demo_Value{3}, S.PB_demo_Value{4}],
      GR.CallOptions{"bend-chat.interop.test:8443", [Http.Header{"x-client-id", "bend-chat"}], 5000})
    check_chat_batch(r_bb)
    r_e1 : GR.ResponseOutcome(S.PB_demo_Value) <- S.PB_demo_Echo.call_with_options.Say(conn, S.PB_demo_Value{13}, GR.CallOptions.default(5000))
    check_err_with_init(r_e1)
    r_e2 : GR.ResponseOutcome(S.PB_demo_Value) <- S.PB_demo_Echo.call_with_options.Say(conn, S.PB_demo_Value{14}, GR.CallOptions.default(5000))
    check_err_trailers_only(r_e2)
    r_to : GR.ResponseOutcome(S.PB_demo_Value) <- S.PB_demo_Echo.call_with_options.Say(conn, S.PB_demo_Value{99}, GR.CallOptions.default(50))
    check_timeout(r_to)
    r_after : GR.ResponseOutcome(S.PB_demo_Value) <- S.PB_demo_Echo.call_with_options.Say(conn, S.PB_demo_Value{42}, unary_opts)
    check_unary(r_after)
    IO.print("Bend client -> Python grpcio server passed")
    IO.exit(0)

def parse_port_val(raw: String, m: Maybe<&2, U32>) -> IO(U32):
  match m:
    case Some{p}: IO.pure(U32, p)
    case None{}: IO.die(U32, 2, "invalid port: " ++ raw)

def parse_port(+s: String) -> IO(U32):
  parse_port_val(s, U32.read(s))

def dispatch(mode: String, port: U32) -> IO(Unit):
  match mode:
    case "server": run_server(port)
    case "client": run_client(port)
    case other: IO.die(Unit, 2, "unknown mode: " ++ other)

def launch(args: List<String>) -> IO(Unit):
  match args:
    case [_, mode, port_str]:
      do IO<Unit>:
        port : U32 <- parse_port(port_str)
        dispatch(mode, port)
    case _: IO.die(Unit, 2, "usage: external_interop <client|server> <port>")

def main() -> IO(Unit):
  IO.bind(List<String>, Unit, IO.args(), launch)
