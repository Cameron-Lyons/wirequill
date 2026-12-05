import Base
import ./schema.bend as S
import ./grpc_runtime.bend as GR
import 0xc8d18670ba37041507e7f53cc7972ec6/src/grpc.bend as G
import 0xc8d18670ba37041507e7f53cc7972ec6/src/grpcio.bend as Rpc
import 0xc8d18670ba37041507e7f53cc7972ec6/src/h2io.bend as H2
import 0xc8d18670ba37041507e7f53cc7972ec6/src/h2.bend as Wire
import 0xc8d18670ba37041507e7f53cc7972ec6/src/http.bend as Http
import 0xc8d18670ba37041507e7f53cc7972ec6/src/sys.bend as Sys

def say(ctx: GR.Context, value: S.PB_demo_Value) -> IO(Result<&2, &2, G.GStatus, S.PB_demo_Value>):
  match value:
    case S.PB_demo_Value{13}: IO.pure(Result<&2, &2, G.GStatus, S.PB_demo_Value>, Fail{G.GStatus{7, "denied"}})
    case S.PB_demo_Value{99}:
      do IO<Result<&2, &2, G.GStatus, S.PB_demo_Value>>:
        IO.sleep(500)
        return Done{S.PB_demo_Value{99}}
    case v: IO.pure(Result<&2, &2, G.GStatus, S.PB_demo_Value>, Done{v})

def list_values(ctx: GR.Context, value: S.PB_demo_Value) -> IO(Result<&2, &2, G.GStatus, List<&2, S.PB_demo_Value>>):
  IO.pure(Result<&2, &2, G.GStatus, List<&2, S.PB_demo_Value>>, Done{[S.PB_demo_Value{1}, value]})

def sum(values: List<&2, S.PB_demo_Value>, acc: U32) -> U32:
  match values:
    case Nil{}: acc
    case Con{S.PB_demo_Value{v}, rest}: sum(rest, U32.add(v, acc))

def collected(r: GR.Outcome(List<&2, S.PB_demo_Value>)) -> GR.Outcome(S.PB_demo_Value):
  match r:
    case Fail{st}: Fail{st}
    case Done{values}: Done{S.PB_demo_Value{sum(values, 0)}}

def collect_values(ctx: GR.Context, input: IO(GR.Read<S.PB_demo_Value>)) -> IO(GR.Outcome(S.PB_demo_Value)):
  do IO<GR.Outcome(S.PB_demo_Value)>:
    r : GR.Outcome(List<&2, S.PB_demo_Value>) <- GR.all(~S.PB_demo_Value, input)
    return collected(r)

def echo_each(fuel: Nat, item: GR.Read<S.PB_demo_Value>, output: GR.Write<S.PB_demo_Value>) -> IO(Unit):
  match fuel item output:
    case _ _ GR.FailedWrite{_}: IO.pure(Unit, Unit{})
    case _ GR.End{} GR.Write{_, finish}: finish(G.GStatus{0, ""})
    case _ GR.Refused{st} GR.Write{_, finish}: finish(st)
    case 0n _ GR.Write{_, finish}: finish(G.GStatus{8, "test stream limit exceeded"})
    case 1n+f GR.Item{v, next} GR.Write{send, _}:
      do IO<Unit>:
        writer : GR.Write<S.PB_demo_Value> <- send(v)
        event : GR.Read<S.PB_demo_Value> <- next(Unit{})
        echo_each(f, event, writer)

def chat(ctx: GR.Context, input: IO(GR.Read<S.PB_demo_Value>), out: GR.Write<S.PB_demo_Value>) -> IO(Unit):
  IO.bind(GR.Read<S.PB_demo_Value>, Unit, input, e => echo_each(H2.H2io.fuel(), e, out))

def handle(call: GR.Call) -> IO(Unit):
  S.PB_demo_Echo.accept(S.PB_demo_Echo.Handlers{say, list_values, collect_values, chat}, call)

# The client waits for its first reply before it sends the next request.
# A server that buffers until half-close would deadlock here.
def first_response(first: GR.Read<S.PB_demo_Value>, writer: GR.Write<S.PB_demo_Value>) -> IO(GR.Outcome(S.PB_demo_Value)):
  match first:
    case GR.Item{S.PB_demo_Value{1}, next}:
      GR.client_one(~S.PB_demo_Value, ~S.PB_demo_Value, [S.PB_demo_Value{42}], writer, next(Unit{}))
    case GR.Refused{st}: IO.pure(GR.Outcome(S.PB_demo_Value), Fail{st})
    case _: IO.die(GR.Outcome(S.PB_demo_Value), 1, "wrong first duplex response")

def converse(out: GR.Write<S.PB_demo_Value>, input: IO(GR.Read<S.PB_demo_Value>)) -> IO(GR.Outcome(S.PB_demo_Value)):
  match out:
    case GR.FailedWrite{st}: IO.pure(GR.Outcome(S.PB_demo_Value), Fail{st})
    case GR.Write{send, _}:
      do IO<GR.Outcome(S.PB_demo_Value)>:
        writer : GR.Write<S.PB_demo_Value> <- send(S.PB_demo_Value{1})
        first : GR.Read<S.PB_demo_Value> <- input
        first_response(first, writer)

def empty_calls(collected: GR.Outcome(S.PB_demo_Value), messages: GR.Outcome(List<&2, S.PB_demo_Value>)) -> IO(Unit):
  match collected messages:
    case Done{S.PB_demo_Value{0}} Done{Nil{}}: IO.pure(Unit, Unit{})
    case _ _: IO.die(Unit, 1, "empty stream/half-close failed")

def check(result: Result<&2, &2, G.GStatus, S.PB_demo_Value>) -> IO(Unit):
  match result:
    case Done{S.PB_demo_Value{42}}: IO.pure(Unit, Unit{})
    case Fail{G.GStatus{code, msg}}: IO.die(Unit, 1, "unary RPC failed: " ++ U32.show(code) ++ " " ++ msg)
    case _: IO.die(Unit, 1, "wrong unary response")

def check_stream(result: Result<&2, &2, G.GStatus, List<&2, S.PB_demo_Value>>) -> IO(Unit):
  match result:
    case Done{[S.PB_demo_Value{1}, S.PB_demo_Value{42}]}: IO.pure(Unit, Unit{})
    case Fail{G.GStatus{code, msg}}: IO.die(Unit, 1, "stream RPC failed: " ++ U32.show(code) ++ " " ++ msg)
    case _: IO.die(Unit, 1, "wrong streaming response")

def denied(result: Result<&2, &2, G.GStatus, S.PB_demo_Value>) -> IO(Unit):
  match result:
    case Fail{G.GStatus{7, "denied"}}: IO.pure(Unit, Unit{})
    case _: IO.die(Unit, 1, "application status lost in transit")

def expect_ok(ok: Bool, msg: String) -> IO(Unit):
  match ok:
    case True{}: IO.pure(Unit, Unit{})
    case False{}: IO.die(Unit, 1, msg)

def check_code(label: String, +got: U32, +expected: U32, msg: String) -> IO(Unit):
  expect_ok(U32.is_eq(got, expected),
    label ++ ": expected RPC status " ++ U32.show(expected) ++ ", got " ++ U32.show(got) ++ " (" ++ msg ++ ")")

def check_status(label: String, result: Result<&2, &2, G.GStatus, List<&2, U32>>, expected: U32) -> IO(Unit):
  match result:
    case Fail{G.GStatus{code, msg}}: check_code(label, code, expected, msg)
    case Done{_}: IO.die(Unit, 1, label ++ ": expected RPC error " ++ U32.show(expected))

def large_batch(n: Nat, +value: S.PB_demo_Value) -> List<&2, S.PB_demo_Value>:
  match n:
    case 0n: Nil{}
    case 1n+m: Con{value, large_batch(m, value)}

def check_count(r: GR.Outcome(List<&2, S.PB_demo_Value>)) -> IO(Unit):
  match r:
    case Done{vs}:
      +n = List.length(&2, S.PB_demo_Value, vs)
      expect_ok(Nat.is_eq(n, 300n), "over_buffer: expected 300 replies, got " ++ Nat.show(n))
    case Fail{G.GStatus{code, msg}}:
      IO.die(Unit, 1, "batch failed while requests and replies were in flight: " ++ U32.show(code) ++ " " ++ msg)

def fragments(opened: Maybe<&1, H2.SEv>, +conn: Chan(H2.H2Msg), +events: Chan(H2.SEv)) -> IO(Unit):
  match opened:
    case Some{H2.SOpened{+sid}}:
      do IO<Unit>:
        # A frame header spans two DATA chunks, and its payload shares a
        # chunk with the next empty and nonempty protobuf messages.
        Rpc.Grpc.put(conn, sid, Wire.CData{[0, 0], False{}})
        Rpc.Grpc.put(conn, sid, Wire.CData{[0, 0, 2, 8, 12, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 8, 30], True{}})
        e : Maybe<&1, H2.SEv> <- Chan.recv(H2.SEv, events)
        wire : Result<&2, &2, String, H2.H2Resp> <- H2.H2io.collect(H2.H2io.fuel(), H2.H2io.fuel(),
          H2.CEv{H2.H2Resp{Nil{}, Nil{}, Nil{}}, e}, events)
        check(Result.bind(&2, &2, G.GStatus, List<&2, U32>, S.PB_demo_Value, Rpc.Grpc.single(Rpc.Grpc.answer(wire)),
          bytes => GR.response(S.PB_demo_Value, S.PB_demo_Value.decode(bytes))))
    case _: IO.die(Unit, 1, "could not open fragmented request")

def raw_requests(+conn: Chan(H2.H2Msg)) -> IO(Unit):
  do IO<Unit>:
    +events : Chan(H2.SEv) <- Chan.new(H2.SEv, 16)
    sent : Result<&1, &1, H2.H2Msg, Unit> <- Chan.send(H2.H2Msg, conn,
      H2.MOpen{G.Grpc.call_headers(S.PB_demo_Echo.path.Collect(), 3000), False{}, events})
    e : Maybe<&1, H2.SEv> <- Chan.recv(H2.SEv, events)
    fragments(e, conn, events)
    extra : Result<&2, &2, String, H2.H2Resp> <- H2.H2io.call(conn, G.Grpc.call_headers(S.PB_demo_Echo.path.Say(), 3000),
      G.Grpc.frames([[], []]))
    check_status("raw_requests extra", Rpc.Grpc.single(Rpc.Grpc.answer(extra)), 3)
    invalid : Result<&2, &2, String, H2.H2Resp> <- H2.H2io.call(conn, G.Grpc.call_headers(S.PB_demo_Echo.path.Collect(), 3000),
      G.Grpc.frames([[], [128]]))
    check_status("raw_requests invalid", Rpc.Grpc.single(Rpc.Grpc.answer(invalid)), 3)
    short : Result<&2, &2, String, H2.H2Resp> <- H2.H2io.call(conn, G.Grpc.call_headers(S.PB_demo_Echo.path.Collect(), 3000), [0, 0])
    check_status("raw_requests short", Rpc.Grpc.single(Rpc.Grpc.answer(short)), 13)

def stalled(out: GR.Write<S.PB_demo_Value>, input: IO(GR.Read<S.PB_demo_Value>)) -> IO(GR.Outcome(Unit)):
  do IO<GR.Outcome(Unit)>:
    IO.sleep(100)
    return Done{Unit{}}

def deadline(r: GR.Outcome(Unit)) -> IO(Unit):
  match r:
    case Fail{G.GStatus{4, _}}: IO.pure(Unit, Unit{})
    case _: IO.die(Unit, 1, "missing deadline status")

# The handler waits for the client's acknowledgement before producing its
# second value. Buffering on either side would keep the gate closed.
def gated_list(gate: Chan(Unit), ctx: GR.Context, value: S.PB_demo_Value, output: GR.Write<S.PB_demo_Value>) -> IO(Unit):
  match output:
    case GR.FailedWrite{_}: IO.pure(Unit, Unit{})
    case GR.Write{send, _}:
      do IO<Unit>:
        next : GR.Write<S.PB_demo_Value> <- send(S.PB_demo_Value{1})
        ack : Maybe<&1, Unit> <- Chan.recv(Unit, gate)
        GR.write_list(~S.PB_demo_Value, Done{[value]}, next)

def streaming_handler(gate: Chan(Unit), call: GR.Call) -> IO(Unit):
  S.PB_demo_Echo.accept_streaming(S.PB_demo_Echo.StreamingHandlers{say, gated_list(gate), collect_values, chat}, call)

def streaming_request(req: Maybe<&1, H2.H2Req>, gate: Chan(Unit)) -> IO(Unit):
  match req:
    case None{}: IO.die(Unit, 1, "streaming server closed")
    case Some{r}: GR.attend(call => streaming_handler(gate, call), r)

def acknowledge(first: GR.Read<S.PB_demo_Value>, gate: Chan(Unit)) -> IO(GR.Outcome(S.PB_demo_Value)):
  match first:
    case GR.Item{S.PB_demo_Value{1}, next}:
      do IO<GR.Outcome(S.PB_demo_Value)>:
        sent : Result<&1, &1, Unit, Unit> <- Chan.send(Unit, gate, Unit{})
        tail : GR.Read<S.PB_demo_Value> <- next(Unit{})
        GR.single(~S.PB_demo_Value, tail, G.GStatus{13, "expected one more reply"})
    case GR.Refused{st}: IO.pure(GR.Outcome(S.PB_demo_Value), Fail{st})
    case _: IO.die(GR.Outcome(S.PB_demo_Value), 1, "wrong first server-streamed response")

def live_server_stream(+path: String) -> IO(Unit):
  do IO<Unit>:
    +gate : Chan(Unit) <- Chan.new(Unit, 1)
    +requests : Chan(H2.H2Req) <- Chan.new(H2.H2Req, 1)
    listener : Listener <- IO.try(Listener, Sys.Sys.unix_listen(path, 384))
    IO.spawn(Unit, H2.H2io.serve(listener, requests))
    IO.spawn(Unit, IO.bind(Maybe<&1, H2.H2Req>, Unit, Chan.recv(H2.H2Req, requests), req => streaming_request(req, gate)))
    socket : Socket <- IO.try(Socket, Sys.Sys.unix_connect(path))
    conn : Chan(H2.H2Msg) <- H2.H2io.client(socket)
    r : GR.Outcome(S.PB_demo_Value) <- S.PB_demo_Echo.stream.List(~S.PB_demo_Value, conn, S.PB_demo_Value{42},
      input => IO.bind(GR.Read<S.PB_demo_Value>, GR.Outcome(S.PB_demo_Value), input, first => acknowledge(first, gate)), 3000)
    check(r)

def check_outcome_status(-A: Data, label: String, result: Result<&2, &2, G.GStatus, A>, expected: U32) -> IO(Unit):
  match result:
    case Fail{G.GStatus{code, msg}}: check_code(label, code, expected, msg)
    case Done{_}: IO.die(Unit, 1, label ++ ": expected RPC error " ++ U32.show(expected))

def check_rst_table() -> IO(Unit):
  ok = U32.is_eq(GR.rst_code(0), 13)
    && U32.is_eq(GR.rst_code(1), 13)
    && U32.is_eq(GR.rst_code(2), 13)
    && U32.is_eq(GR.rst_code(3), 13)
    && U32.is_eq(GR.rst_code(4), 13)
    && U32.is_eq(GR.rst_code(5), 14)
    && U32.is_eq(GR.rst_code(6), 13)
    && U32.is_eq(GR.rst_code(7), 14)
    && U32.is_eq(GR.rst_code(8), 1)
    && U32.is_eq(GR.rst_code(9), 13)
    && U32.is_eq(GR.rst_code(10), 13)
    && U32.is_eq(GR.rst_code(11), 8)
    && U32.is_eq(GR.rst_code(12), 7)
    && U32.is_eq(GR.rst_code(13), 14)
    && U32.is_eq(GR.rst_code(99), 14)
  expect_ok(ok, "rst_code mapping table mismatch")

def is_no_deadline(d: GR.Deadline) -> Bool:
  match d:
    case GR.NoDeadline{}: True{}
    case _: False{}

def is_expired(d: GR.Deadline) -> Bool:
  match d:
    case GR.Expired{}: True{}
    case _: False{}

def is_limit(d: GR.Deadline, expected: U32) -> Bool:
  match d:
    case GR.Limit{ms}: U32.is_eq(ms, expected)
    case _: False{}

def check_deadline_parser() -> IO(Unit):
  ok = is_no_deadline(GR.parse_deadline(None{}))
    && is_no_deadline(GR.parse_deadline(Some{"bogus"}))
    && is_expired(GR.parse_deadline(Some{"0H"}))
    && is_expired(GR.parse_deadline(Some{"0M"}))
    && is_expired(GR.parse_deadline(Some{"0S"}))
    && is_expired(GR.parse_deadline(Some{"0m"}))
    && is_expired(GR.parse_deadline(Some{"0u"}))
    && is_expired(GR.parse_deadline(Some{"0n"}))
    && is_limit(GR.parse_deadline(Some{"1n"}), 1)
    && is_limit(GR.parse_deadline(Some{"250m"}), 250)
  expect_ok(ok, "parse_deadline mismatch")

def zero_timeout_headers(path: String, timeout: String) -> List<&2, Http.Header>:
  List.append(&2, Http.Header, G.Grpc.call_headers(path, 0), [Http.Header{"grpc-timeout", timeout}])

def has_rst_cancel(evs: List<&2, Wire.H2Ev>) -> Bool:
  match evs:
    case Nil{}: False{}
    case Con{Wire.EvRst{_, 8}, _}: True{}
    case Con{_, rest}: has_rst_cancel(rest)

def sent_sock(p: Socket & Result<&1, &1, (U32 & String) & List<&2, U32>, Unit>) -> Socket:
  (s, _) = p
  s

def send_if_any(sock: Socket, bs: List<&2, U32>) -> IO(Socket):
  match bs:
    case Nil{}: IO.pure(Socket, sock)
    case Con{h, t}:
      do IO<Socket>:
        p : Socket & Result<&1, &1, (U32 & String) & List<&2, U32>, Unit> <- TCP.send_bytes(sock, Con{h, t})
        return sent_sock(p)

def report_bool(sock: Socket, report: Chan(Bool), ok: Bool) -> IO(Unit):
  do IO<Unit>:
    Socket.close(sock)
    sent : Result<&1, &1, Bool, Unit> <- Chan.send(Bool, report, ok)
    return Unit{}

type CancelState is Type:
  CRead{s: Socket, r: Result<&1, &1, U32 & String, Maybe<&1, List<&2, U32>>>}
  CTake{s: Socket, taken: Wire.H2Take}
  CBranch{hit: Bool, s: Socket, out: List<&2, U32>}

def cancel_read_of(p: Socket & Result<&1, &1, U32 & String, Maybe<&1, List<&2, U32>>>) -> CancelState:
  (s, r) = p
  CRead{s, r}

def cancel_h2_loop(fuel: Nat, +h2: Wire.H2, report: Chan(Bool), st: CancelState) -> IO(Unit):
  match fuel st:
    case 0n CRead{s, _}: report_bool(s, report, False{})
    case 0n CTake{s, _}: report_bool(s, report, False{})
    case 0n CBranch{_, s, _}: report_bool(s, report, False{})
    case 1n+f CRead{s, Done{Some{bytes}}}:
      cancel_h2_loop(f, h2, report, CTake{s, Wire.H2.take(Wire.H2.feed(h2, bytes))})
    case 1n+f CRead{s, _}:
      report_bool(s, report, False{})
    case 1n+f CTake{s, Wire.H2Take{h2_next, out, evs}}:
      cancel_h2_loop(f, h2_next, report, CBranch{has_rst_cancel(evs), s, out})
    case 1n+f CBranch{True{}, s, out}:
      do IO<Unit>:
        s2 : Socket <- send_if_any(s, out)
        report_bool(s2, report, True{})
    case 1n+f CBranch{False{}, s, out}:
      do IO<Unit>:
        s2 : Socket <- send_if_any(s, out)
        p : Socket & Result<&1, &1, U32 & String, Maybe<&1, List<&2, U32>>> <- TCP.recv_bytes(s2, 4096)
        cancel_h2_loop(f, h2, report, cancel_read_of(p))

def cancel_h2_init(s: Socket, taken: Wire.H2Take, report: Chan(Bool)) -> IO(Unit):
  match taken:
    case Wire.H2Take{h2_init, out, _}:
      do IO<Unit>:
        s2 : Socket <- send_if_any(s, out)
        p : Socket & Result<&1, &1, U32 & String, Maybe<&1, List<&2, U32>>> <- TCP.recv_bytes(s2, 4096)
        cancel_h2_loop(256n, h2_init, report, cancel_read_of(p))

def cancel_h2_accept(acc: Listener & Result<&1, &1, U32 & String, Socket>, report: Chan(Bool)) -> IO(Unit):
  (l, res) = acc
  match res:
    case Fail{_}:
      do IO<Unit>:
        Listener.close(l)
        sent : Result<&1, &1, Bool, Unit> <- Chan.send(Bool, report, False{})
        return Unit{}
    case Done{s}:
      do IO<Unit>:
        Listener.close(l)
        cancel_h2_init(s, Wire.H2.take(Wire.H2.new(Wire.H2.cfg(True{}))), report)

def cancel_h2_server(listener: Listener, report: Chan(Bool)) -> IO(Unit):
  do IO<Unit>:
    acc : Listener & Result<&1, &1, U32 & String, Socket> <- TCP.accept(listener)
    cancel_h2_accept(acc, report)

def check_cancel_signal(got: Maybe<&1, Maybe<&1, Bool>>) -> IO(Unit):
  match got:
    case Some{Some{True{}}}: IO.pure(Unit, Unit{})
    case _: IO.die(Unit, 1, "unary timeout did not send RST_STREAM(CANCEL) to server")

def unary_timeout_cancel(+path: String) -> IO(Unit):
  do IO<Unit>:
    +report : Chan(Bool) <- Chan.new(Bool, 1)
    listener : Listener <- IO.try(Listener, Sys.Sys.unix_listen(path, 384))
    IO.spawn(Unit, cancel_h2_server(listener, report))
    socket : Socket <- IO.try(Socket, Sys.Sys.unix_connect(path))
    conn : Chan(H2.H2Msg) <- H2.H2io.client(socket)
    timed_out : GR.Outcome(S.PB_demo_Value) <- S.PB_demo_Echo.call.Say(conn, S.PB_demo_Value{99}, 50)
    check_outcome_status(S.PB_demo_Value, "unary_timeout_cancel", timed_out, 4)
    observed : Maybe<&1, Maybe<&1, Bool>> <- IO.within(Maybe<&1, Bool>, 2000, Chan.recv(Bool, report))
    check_cancel_signal(observed)

def drain_until_end(fuel: Nat, ev: Maybe<&1, H2.SEv>, +events: Chan(H2.SEv)) -> IO(Unit):
  match fuel ev:
    case 0n _: IO.pure(Unit, Unit{})
    case _ None{}: IO.pure(Unit, Unit{})
    case _ Some{H2.SGone{_}}: IO.pure(Unit, Unit{})
    case _ Some{H2.SGot{Wire.EvHeaders{_, _, True{}}}}: IO.pure(Unit, Unit{})
    case _ Some{H2.SGot{Wire.EvData{_, _, True{}}}}: IO.pure(Unit, Unit{})
    case _ Some{H2.SGot{Wire.EvRst{_, _}}}: IO.pure(Unit, Unit{})
    case 1n+f _:
      do IO<Unit>:
        next : Maybe<&1, H2.SEv> <- Chan.recv(H2.SEv, events)
        drain_until_end(f, next, events)

def reset_one(req: Maybe<&1, H2.H2Req>, code: U32) -> IO(Unit):
  match req:
    case None{}: IO.pure(Unit, Unit{})
    case Some{H2.H2Req{sid, +events, conn}}:
      do IO<Unit>:
        first : Maybe<&1, H2.SEv> <- Chan.recv(H2.SEv, events)
        drain_until_end(64n, first, events)
        sent : Result<&1, &1, H2.H2Msg, Unit> <- Chan.send(H2.H2Msg, conn, H2.MReset{sid, code})
        Chan.close(H2.SEv, events)

def reset_server(codes: List<&2, U32>, +requests: Chan(H2.H2Req)) -> IO(Unit):
  match codes:
    case Nil{}: IO.pure(Unit, Unit{})
    case Con{code, rest}:
      do IO<Unit>:
        req : Maybe<&1, H2.H2Req> <- Chan.recv(H2.H2Req, requests)
        reset_one(req, code)
        reset_server(rest, requests)

def rst_mapping(+path: String) -> IO(Unit):
  do IO<Unit>:
    +requests : Chan(H2.H2Req) <- Chan.new(H2.H2Req, 8)
    listener : Listener <- IO.try(Listener, Sys.Sys.unix_listen(path, 384))
    IO.spawn(Unit, H2.H2io.serve(listener, requests))
    IO.spawn(Unit, reset_server([8, 11, 12, 2, 7], requests))
    socket : Socket <- IO.try(Socket, Sys.Sys.unix_connect(path))
    +conn : Chan(H2.H2Msg) <- H2.H2io.client(socket)
    r_cancel : GR.Outcome(S.PB_demo_Value) <- S.PB_demo_Echo.call.Say(conn, S.PB_demo_Value{1}, 3000)
    check_outcome_status(S.PB_demo_Value, "rst_mapping CANCEL", r_cancel, 1)
    r_calm : GR.Outcome(S.PB_demo_Value) <- S.PB_demo_Echo.call.Say(conn, S.PB_demo_Value{1}, 3000)
    check_outcome_status(S.PB_demo_Value, "rst_mapping ENHANCE_YOUR_CALM", r_calm, 8)
    r_sec : GR.Outcome(S.PB_demo_Value) <- S.PB_demo_Echo.call.Say(conn, S.PB_demo_Value{1}, 3000)
    check_outcome_status(S.PB_demo_Value, "rst_mapping INADEQUATE_SECURITY", r_sec, 7)
    r_int : GR.Outcome(S.PB_demo_Value) <- S.PB_demo_Echo.call.Say(conn, S.PB_demo_Value{1}, 3000)
    check_outcome_status(S.PB_demo_Value, "rst_mapping INTERNAL_ERROR", r_int, 13)
    r_refused : GR.Outcome(S.PB_demo_Value) <- S.PB_demo_Echo.call.Say(conn, S.PB_demo_Value{1}, 3000)
    check_outcome_status(S.PB_demo_Value, "rst_mapping REFUSED_STREAM", r_refused, 14)

def maybe_str_eq(got: Maybe<&2, String>, expected: String) -> Bool:
  match got:
    case Some{v}: String.eq(v, expected)
    case None{}: False{}

def check_header_validation() -> IO(Unit):
  ok = GR.valid_header_name("x-request-id")
    && GR.valid_header_name("x_trace.1")
    && GR.valid_header_name("authorization")
    && GR.valid_header_name("grpc-status-details-bin")
    && Bool.not(GR.valid_header_name(""))
    && Bool.not(GR.valid_header_name(":authority"))
    && Bool.not(GR.valid_header_name(":path"))
    && Bool.not(GR.valid_header_name(":status"))
    && Bool.not(GR.valid_header_name("X-Upper"))
    && Bool.not(GR.valid_header_name("bad name"))
    && Bool.not(GR.valid_header_name("bad\r\n"))
    && Bool.not(GR.valid_header_name("content-type"))
    && Bool.not(GR.valid_header_name("te"))
    && Bool.not(GR.valid_header_name("grpc-timeout"))
    && Bool.not(GR.valid_header_name("grpc-status"))
    && Bool.not(GR.valid_header_name("grpc-message"))
    && Bool.not(GR.valid_header_name("host"))
    && Bool.not(GR.valid_header_name("connection"))
    && GR.valid_header_value("")
    && GR.valid_header_value("abc")
    && GR.valid_header_value("hello world")
    && GR.valid_header_value("Bearer tok.123_-")
    && GR.valid_header_value("YWJjZA==")
    && Bool.not(GR.valid_header_value("a\r\nb"))
    && Bool.not(GR.valid_header_value("a\nb"))
    && Bool.not(GR.valid_header_value("a\rb"))
    && Bool.not(GR.valid_header_value(" leading"))
    && Bool.not(GR.valid_header_value("trailing "))
    && Bool.not(GR.valid_header_value("tab\there"))
    && Bool.not(GR.valid_header_value(SCon{Chr{0}, SNil{}}))
    && Bool.not(GR.valid_header_value(SCon{Chr{127}, SNil{}}))
    && Bool.not(GR.valid_header_value("café"))
    && GR.valid_authority("localhost")
    && GR.valid_authority("api.example.com:443")
    && GR.valid_authority("127.0.0.1:50051")
    && GR.valid_authority("[::1]:50051")
    && Bool.not(GR.valid_authority(""))
    && Bool.not(GR.valid_authority(":8080"))
    && Bool.not(GR.valid_authority("bad host"))
    && Bool.not(GR.valid_authority("host/path"))
    && Bool.not(GR.valid_authority("host?q=1"))
    && Bool.not(GR.valid_authority("host#frag"))
    && Bool.not(GR.valid_authority("user@host"))
    && Bool.not(GR.valid_authority("host\r\n"))
    && maybe_str_eq(GR.resolve_authority(""), "localhost")
    && maybe_str_eq(GR.resolve_authority("svc.local:9000"), "svc.local:9000")
    && Maybe.is_none(&2, String, GR.resolve_authority("bad/host"))
  expect_ok(ok, "header/authority validation mismatch")

def meta_say(ctx: GR.Context, value: S.PB_demo_Value) -> IO(GR.ServerReply<S.PB_demo_Value>):
  match value:
    case S.PB_demo_Value{13}:
      IO.pure(GR.ServerReply<S.PB_demo_Value>, GR.ServerReply.err(S.PB_demo_Value,
        G.GStatus{7, "denied: 100%\ncafé"},
        [Http.Header{"x-err-init", "init-err"}],
        [Http.Header{"x-err-trail", "trail-err"}]))
    case S.PB_demo_Value{14}:
      IO.pure(GR.ServerReply<S.PB_demo_Value>, GR.ServerReply.err(S.PB_demo_Value,
        G.GStatus{5, "not found"},
        Nil{},
        [Http.Header{"x-trailers-only", "yes"}]))
    case S.PB_demo_Value{15}:
      IO.pure(GR.ServerReply<S.PB_demo_Value>, GR.ServerReply.ok(S.PB_demo_Value,
        S.PB_demo_Value{15},
        [Http.Header{":status", "500"}],
        Nil{}))
    case S.PB_demo_Value{16}:
      IO.pure(GR.ServerReply<S.PB_demo_Value>, GR.ServerReply.ok(S.PB_demo_Value,
        S.PB_demo_Value{16},
        Nil{},
        [Http.Header{"x-bad", "line1\r\nline2"}]))
    case v:
      +c : GR.Context = ctx
      auth = Maybe.default(&2, String, GR.Context.authority(c), "")
      req_id = Maybe.default(&2, String, GR.Context.header(c, "x-req-id"), "")
      tags = String.join(GR.Context.headers_for(c, "x-tag"), ",")
      IO.pure(GR.ServerReply<S.PB_demo_Value>, GR.ServerReply.ok(S.PB_demo_Value,
        v,
        [Http.Header{"x-echo-auth", auth}, Http.Header{"x-echo-req", req_id}],
        [Http.Header{"x-echo-tags", tags}, Http.Header{"x-done", "ok"}]))

def meta_list(ctx: GR.Context, value: S.PB_demo_Value, out: GR.MetaWrite<S.PB_demo_Value>) -> IO(Unit):
  +c : GR.Context = ctx
  auth = Maybe.default(&2, String, GR.Context.authority(c), "")
  req_id = Maybe.default(&2, String, GR.Context.header(c, "x-req-id"), "")
  GR.write_list_meta(~S.PB_demo_Value, GR.ServerReply.ok(List<&2, S.PB_demo_Value>,
    [S.PB_demo_Value{1}, value],
    [Http.Header{"x-stream-auth", auth}, Http.Header{"x-stream-req", req_id}],
    [Http.Header{"x-stream-count", "2"}]), out)

def meta_collect(ctx: GR.Context, input: IO(GR.Read<S.PB_demo_Value>)) -> IO(GR.ServerReply<S.PB_demo_Value>):
  +c : GR.Context = ctx
  auth = Maybe.default(&2, String, GR.Context.authority(c), "")
  req_id = Maybe.default(&2, String, GR.Context.header(c, "x-req-id"), "")
  do IO<GR.ServerReply<S.PB_demo_Value>>:
    r : GR.Outcome(List<&2, S.PB_demo_Value>) <- GR.all(~S.PB_demo_Value, input)
    return GR.ServerReply{collected(r), GR.ResponseMeta{
      [Http.Header{"x-collect-auth", auth}],
      [Http.Header{"x-collect-req", req_id}]}}

def echo_meta_each(fuel: Nat, item: GR.Read<S.PB_demo_Value>, output: GR.MetaWrite<S.PB_demo_Value>,
  trailers: List<&2, Http.Header>) -> IO(Unit):
  match fuel item output:
    case _ _ GR.FailedMetaWrite{_}: IO.pure(Unit, Unit{})
    case _ GR.End{} GR.MetaWrite{_, _, finish}: finish(G.GStatus{0, ""}, trailers)
    case _ GR.Refused{st} GR.MetaWrite{_, _, finish}: finish(st, trailers)
    case 0n _ GR.MetaWrite{_, _, finish}: finish(G.GStatus{8, "test stream limit exceeded"}, Nil{})
    case 1n+f GR.Item{v, next} GR.MetaWrite{_, send, _}:
      do IO<Unit>:
        writer : GR.MetaWrite<S.PB_demo_Value> <- send(v)
        event : GR.Read<S.PB_demo_Value> <- next(Unit{})
        echo_meta_each(f, event, writer, trailers)

def start_meta_chat(out: GR.MetaWrite<S.PB_demo_Value>, auth: String, req_id: String,
  input: IO(GR.Read<S.PB_demo_Value>)) -> IO(Unit):
  match out:
    case GR.FailedMetaWrite{_}: IO.pure(Unit, Unit{})
    case GR.MetaWrite{send_h, _, _}:
      do IO<Unit>:
        w : GR.MetaWrite<S.PB_demo_Value> <- send_h([Http.Header{"x-chat-auth", auth}])
        e : GR.Read<S.PB_demo_Value> <- input
        echo_meta_each(H2.H2io.fuel(), e, w, [Http.Header{"x-chat-req", req_id}])

def meta_chat(ctx: GR.Context, input: IO(GR.Read<S.PB_demo_Value>), out: GR.MetaWrite<S.PB_demo_Value>) -> IO(Unit):
  +c : GR.Context = ctx
  auth = Maybe.default(&2, String, GR.Context.authority(c), "")
  req_id = Maybe.default(&2, String, GR.Context.header(c, "x-req-id"), "")
  start_meta_chat(out, auth, req_id, input)

def handle_meta(call: GR.Call) -> IO(Unit):
  S.PB_demo_Echo.accept_meta(S.PB_demo_Echo.MetaHandlers{meta_say, meta_list, meta_collect, meta_chat}, call)

def check_meta_unary(r: GR.ResponseOutcome(S.PB_demo_Value), want_val: U32, want_auth: String,
  want_req: String, want_tags: String) -> IO(Unit):
  match r:
    case Done{GR.CallResult{S.PB_demo_Value{v}, +meta}}:
      ok = U32.is_eq(v, want_val)
        && maybe_str_eq(GR.ResponseMeta.header(meta, "x-echo-auth"), want_auth)
        && maybe_str_eq(GR.ResponseMeta.header(meta, "x-echo-req"), want_req)
        && maybe_str_eq(GR.ResponseMeta.trailer(meta, "x-echo-tags"), want_tags)
        && maybe_str_eq(GR.ResponseMeta.trailer(meta, "x-done"), "ok")
      expect_ok(ok, "meta unary metadata mismatch")
    case Fail{GR.CallError{G.GStatus{code, msg}, _}}:
      IO.die(Unit, 1, "meta unary RPC failed: " ++ U32.show(code) ++ " " ++ msg)

def has_no_headers(meta: GR.ResponseMeta) -> Bool:
  match meta:
    case GR.ResponseMeta{hs, _}: List.is_empty(&2, Http.Header, hs)

def check_meta_err(r: GR.ResponseOutcome(S.PB_demo_Value), want_code: U32, want_msg: String,
  want_init: Maybe<&2, String>, want_trail: String, want_trail_val: String) -> IO(Unit):
  match r want_init:
    case Fail{GR.CallError{G.GStatus{code, msg}, +meta}} Some{init_val}:
      ok = U32.is_eq(code, want_code)
        && String.eq(msg, want_msg)
        && maybe_str_eq(GR.ResponseMeta.header(meta, "x-err-init"), init_val)
        && maybe_str_eq(GR.ResponseMeta.trailer(meta, want_trail), want_trail_val)
      expect_ok(ok, "meta error with initial headers mismatch")
    case Fail{GR.CallError{G.GStatus{code, msg}, +meta}} None{}:
      ok = U32.is_eq(code, want_code)
        && String.eq(msg, want_msg)
        && has_no_headers(meta)
        && maybe_str_eq(GR.ResponseMeta.trailer(meta, want_trail), want_trail_val)
      expect_ok(ok, "meta trailers-only error mismatch")
    case _ _: IO.die(Unit, 1, "expected metadata error response")

def check_meta_err_code(-A: Data, label: String, r: GR.ResponseOutcome(A), expected: U32) -> IO(Unit):
  match r:
    case Fail{GR.CallError{G.GStatus{code, msg}, _}}: check_code(label, code, expected, msg)
    case Done{_}: IO.die(Unit, 1, label ++ ": expected metadata RPC error " ++ U32.show(expected))

def check_meta_list(r: GR.ResponseOutcome(List<&2, S.PB_demo_Value>), want_auth: String, want_req: String) -> IO(Unit):
  match r:
    case Done{GR.CallResult{[S.PB_demo_Value{1}, S.PB_demo_Value{42}], +meta}}:
      ok = maybe_str_eq(GR.ResponseMeta.header(meta, "x-stream-auth"), want_auth)
        && maybe_str_eq(GR.ResponseMeta.header(meta, "x-stream-req"), want_req)
        && maybe_str_eq(GR.ResponseMeta.trailer(meta, "x-stream-count"), "2")
      expect_ok(ok, "meta server-stream metadata mismatch")
    case _: IO.die(Unit, 1, "meta server-stream response mismatch")

def consume_stream_meta_end(end_ev: GR.MetaRead<S.PB_demo_Value>, first_ok: Bool) -> GR.ResponseOutcome(S.PB_demo_Value):
  match end_ev first_ok:
    case GR.MetaEnd{meta} True{}: Done{GR.CallResult{S.PB_demo_Value{42}, meta}}
    case GR.MetaEnd{meta} False{}: Fail{GR.CallError{G.GStatus{13, "missing header on first item"}, meta}}
    case GR.MetaRefused{err} _: Fail{err}
    case GR.MetaItem{_, _, _} _: Fail{GR.CallError{G.GStatus{13, "unexpected extra item"}, GR.ResponseMeta.empty()}}

def consume_stream_meta_tail(ev: GR.MetaRead<S.PB_demo_Value>, first_ok: Bool) -> IO(GR.ResponseOutcome(S.PB_demo_Value)):
  match ev:
    case GR.MetaItem{S.PB_demo_Value{42}, _, next}:
      do IO<GR.ResponseOutcome(S.PB_demo_Value)>:
        end_ev : GR.MetaRead<S.PB_demo_Value> <- next(Unit{})
        return consume_stream_meta_end(end_ev, first_ok)
    case GR.MetaRefused{err}: IO.pure(GR.ResponseOutcome(S.PB_demo_Value), Fail{err})
    case _: IO.pure(GR.ResponseOutcome(S.PB_demo_Value), Fail{GR.CallError{G.GStatus{13, "unexpected stream tail"}, GR.ResponseMeta.empty()}})

def consume_stream_meta(ev: GR.MetaRead<S.PB_demo_Value>) -> IO(GR.ResponseOutcome(S.PB_demo_Value)):
  match ev:
    case GR.MetaItem{S.PB_demo_Value{1}, hs, next}:
      first_ok = maybe_str_eq(GR.header(hs, "x-stream-auth"), "stream.local:9000")
      do IO<GR.ResponseOutcome(S.PB_demo_Value)>:
        second : GR.MetaRead<S.PB_demo_Value> <- next(Unit{})
        consume_stream_meta_tail(second, first_ok)
    case GR.MetaRefused{err}: IO.pure(GR.ResponseOutcome(S.PB_demo_Value), Fail{err})
    case _: IO.pure(GR.ResponseOutcome(S.PB_demo_Value), Fail{GR.CallError{G.GStatus{13, "unexpected first item"}, GR.ResponseMeta.empty()}})

def check_stream_meta_res(r: GR.ResponseOutcome(S.PB_demo_Value)) -> IO(Unit):
  match r:
    case Done{GR.CallResult{S.PB_demo_Value{42}, +meta}}:
      ok = maybe_str_eq(GR.ResponseMeta.header(meta, "x-stream-auth"), "stream.local:9000")
        && maybe_str_eq(GR.ResponseMeta.trailer(meta, "x-stream-count"), "2")
      expect_ok(ok, "stream_with_options metadata mismatch")
    case _: IO.die(Unit, 1, "stream_with_options response mismatch")

def check_collect_meta(r: GR.ResponseOutcome(S.PB_demo_Value)) -> IO(Unit):
  match r:
    case Done{GR.CallResult{S.PB_demo_Value{42}, +meta}}:
      ok = maybe_str_eq(GR.ResponseMeta.header(meta, "x-collect-auth"), "collect.local:9000")
        && maybe_str_eq(GR.ResponseMeta.trailer(meta, "x-collect-req"), "col-1")
      expect_ok(ok, "meta client-stream metadata mismatch")
    case _: IO.die(Unit, 1, "meta client-stream response mismatch")

def check_chat_meta(r: GR.ResponseOutcome(List<&2, S.PB_demo_Value>)) -> IO(Unit):
  match r:
    case Done{GR.CallResult{[S.PB_demo_Value{1}, S.PB_demo_Value{42}], +meta}}:
      ok = maybe_str_eq(GR.ResponseMeta.header(meta, "x-chat-auth"), "chat.local:9000")
        && maybe_str_eq(GR.ResponseMeta.trailer(meta, "x-chat-req"), "chat-1")
      expect_ok(ok, "meta bidi-stream metadata mismatch")
    case _: IO.die(Unit, 1, "meta bidi-stream response mismatch")

def meta_chat_second(ok_h: Bool, hs: List<&2, Http.Header>, next: Unit -> IO(GR.MetaRead<S.PB_demo_Value>),
  writer: GR.Write<S.PB_demo_Value>) -> IO(GR.ResponseOutcome(S.PB_demo_Value)):
  match ok_h:
    case False{}: IO.pure(GR.ResponseOutcome(S.PB_demo_Value), Fail{GR.CallError{G.GStatus{13, "missing x-chat-auth"}, GR.ResponseMeta{hs, Nil{}}}})
    case True{}: GR.client_one_meta(~S.PB_demo_Value, ~S.PB_demo_Value, [S.PB_demo_Value{42}], writer, next(Unit{}))

def meta_chat_first(first: GR.MetaRead<S.PB_demo_Value>, writer: GR.Write<S.PB_demo_Value>) -> IO(GR.ResponseOutcome(S.PB_demo_Value)):
  match first:
    case GR.MetaItem{S.PB_demo_Value{1}, +hs, next}:
      meta_chat_second(maybe_str_eq(GR.header(hs, "x-chat-auth"), "chat.local:9000"), hs, next, writer)
    case GR.MetaRefused{err}: IO.pure(GR.ResponseOutcome(S.PB_demo_Value), Fail{err})
    case _: IO.pure(GR.ResponseOutcome(S.PB_demo_Value), Fail{GR.CallError{G.GStatus{13, "wrong first meta duplex response"}, GR.ResponseMeta.empty()}})

def meta_converse(out: GR.Write<S.PB_demo_Value>, input: IO(GR.MetaRead<S.PB_demo_Value>)) -> IO(GR.ResponseOutcome(S.PB_demo_Value)):
  match out:
    case GR.FailedWrite{st}: IO.pure(GR.ResponseOutcome(S.PB_demo_Value), Fail{GR.CallError{st, GR.ResponseMeta.empty()}})
    case GR.Write{send, _}:
      do IO<GR.ResponseOutcome(S.PB_demo_Value)>:
        w : GR.Write<S.PB_demo_Value> <- send(S.PB_demo_Value{1})
        first : GR.MetaRead<S.PB_demo_Value> <- input
        meta_chat_first(first, w)

def check_chat_duplex_meta(r: GR.ResponseOutcome(S.PB_demo_Value)) -> IO(Unit):
  match r:
    case Done{GR.CallResult{S.PB_demo_Value{42}, +meta}}:
      ok = maybe_str_eq(GR.ResponseMeta.header(meta, "x-chat-auth"), "chat.local:9000")
        && maybe_str_eq(GR.ResponseMeta.trailer(meta, "x-chat-req"), "chat-2")
      expect_ok(ok, "exchange_with_options metadata mismatch")
    case _: IO.die(Unit, 1, "exchange_with_options response mismatch")

def meta_roundtrip(+path: String) -> IO(Unit):
  do IO<Unit>:
    check_header_validation()
    l : Listener <- IO.try(Listener, Sys.Sys.unix_listen(path, 384))
    IO.spawn(Unit, GR.serve(~handle_meta, l))
    socket : Socket <- IO.try(Socket, Sys.Sys.unix_connect(path))
    +conn : Chan(H2.H2Msg) <- H2.H2io.client(socket)
    opts1 : GR.CallOptions = GR.CallOptions{"echo.internal:8443", [
      Http.Header{"x-req-id", "req-42"},
      Http.Header{"x-tag", "alpha"},
      Http.Header{"x-tag", "beta"}
    ], 3000}
    r1 : GR.ResponseOutcome(S.PB_demo_Value) <- S.PB_demo_Echo.call_with_options.Say(conn, S.PB_demo_Value{42}, opts1)
    check_meta_unary(r1, 42, "echo.internal:8443", "req-42", "alpha,beta")
    r_def : GR.ResponseOutcome(S.PB_demo_Value) <- S.PB_demo_Echo.call_with_options.Say(conn, S.PB_demo_Value{7}, GR.CallOptions{"", [Http.Header{"x-req-id", "def"}], 3000})
    check_meta_unary(r_def, 7, "localhost", "def", "")
    r_err : GR.ResponseOutcome(S.PB_demo_Value) <- S.PB_demo_Echo.call_with_options.Say(conn, S.PB_demo_Value{13}, GR.CallOptions.default(3000))
    check_meta_err(r_err, 7, "denied: 100%\ncafé", Some{"init-err"}, "x-err-trail", "trail-err")
    r_to : GR.ResponseOutcome(S.PB_demo_Value) <- S.PB_demo_Echo.call_with_options.Say(conn, S.PB_demo_Value{14}, GR.CallOptions.default(3000))
    check_meta_err(r_to, 5, "not found", None{}, "x-trailers-only", "yes")
    r_bad_sh : GR.ResponseOutcome(S.PB_demo_Value) <- S.PB_demo_Echo.call_with_options.Say(conn, S.PB_demo_Value{15}, GR.CallOptions.default(3000))
    check_meta_err_code(S.PB_demo_Value, "meta bad server header", r_bad_sh, 13)
    r_bad_st : GR.ResponseOutcome(S.PB_demo_Value) <- S.PB_demo_Echo.call_with_options.Say(conn, S.PB_demo_Value{16}, GR.CallOptions.default(3000))
    check_meta_err_code(S.PB_demo_Value, "meta bad server trailer", r_bad_st, 13)
    r_bad_auth : GR.ResponseOutcome(S.PB_demo_Value) <- S.PB_demo_Echo.call_with_options.Say(conn, S.PB_demo_Value{1}, GR.CallOptions{"bad/auth", Nil{}, 3000})
    check_meta_err_code(S.PB_demo_Value, "meta bad authority", r_bad_auth, 3)
    r_bad_pseudo : GR.ResponseOutcome(S.PB_demo_Value) <- S.PB_demo_Echo.call_with_options.Say(conn, S.PB_demo_Value{1}, GR.CallOptions{"localhost", [Http.Header{":path", "/evil"}], 3000})
    check_meta_err_code(S.PB_demo_Value, "meta bad pseudo-header", r_bad_pseudo, 3)
    r_bad_crlf : GR.ResponseOutcome(S.PB_demo_Value) <- S.PB_demo_Echo.call_with_options.Say(conn, S.PB_demo_Value{1}, GR.CallOptions{"localhost", [Http.Header{"x-req", "a\r\nb"}], 3000})
    check_meta_err_code(S.PB_demo_Value, "meta bad crlf header", r_bad_crlf, 3)
    r_bad_res : GR.ResponseOutcome(S.PB_demo_Value) <- S.PB_demo_Echo.call_with_options.Say(conn, S.PB_demo_Value{1}, GR.CallOptions{"localhost", [Http.Header{"grpc-status", "0"}], 3000})
    check_meta_err_code(S.PB_demo_Value, "meta reserved header", r_bad_res, 3)
    r_list : GR.ResponseOutcome(List<&2, S.PB_demo_Value>) <- S.PB_demo_Echo.call_with_options.List(conn, S.PB_demo_Value{42},
      GR.CallOptions{"stream.local:9000", [Http.Header{"x-req-id", "ls-1"}], 3000})
    check_meta_list(r_list, "stream.local:9000", "ls-1")
    r_stream : GR.ResponseOutcome(S.PB_demo_Value) <- S.PB_demo_Echo.stream_with_options.List(~S.PB_demo_Value, conn, S.PB_demo_Value{42},
      input => IO.bind(GR.MetaRead<S.PB_demo_Value>, GR.ResponseOutcome(S.PB_demo_Value), input, consume_stream_meta),
      GR.CallOptions{"stream.local:9000", [Http.Header{"x-req-id", "ls-2"}], 3000})
    check_stream_meta_res(r_stream)
    r_col : GR.ResponseOutcome(S.PB_demo_Value) <- S.PB_demo_Echo.call_with_options.Collect(conn, [S.PB_demo_Value{12}, S.PB_demo_Value{30}],
      GR.CallOptions{"collect.local:9000", [Http.Header{"x-req-id", "col-1"}], 3000})
    check_collect_meta(r_col)
    r_chat : GR.ResponseOutcome(List<&2, S.PB_demo_Value>) <- S.PB_demo_Echo.call_with_options.Chat(conn, [S.PB_demo_Value{1}, S.PB_demo_Value{42}],
      GR.CallOptions{"chat.local:9000", [Http.Header{"x-req-id", "chat-1"}], 3000})
    check_chat_meta(r_chat)
    r_chat_ex : GR.ResponseOutcome(S.PB_demo_Value) <- S.PB_demo_Echo.exchange_with_options.Chat(~S.PB_demo_Value, conn, meta_converse,
      GR.CallOptions{"chat.local:9000", [Http.Header{"x-req-id", "chat-2"}], 3000})
    check_chat_duplex_meta(r_chat_ex)

def roundtrip(+path: String) -> IO(Unit):
  do IO<Unit>:
    check_rst_table()
    check_deadline_parser()
    meta_roundtrip(path ++ ".m")
    l : Listener <- IO.try(Listener, Sys.Sys.unix_listen(path, 384))
    IO.spawn(Unit, GR.serve(~handle, l))
    socket : Socket <- IO.try(Socket, Sys.Sys.unix_connect(path))
    +conn : Chan(H2.H2Msg) <- H2.H2io.client(socket)
    unary : Result<&2, &2, G.GStatus, S.PB_demo_Value> <- S.PB_demo_Echo.call.Say(conn, S.PB_demo_Value{42}, 3000)
    check(unary)
    no_deadline : Result<&2, &2, G.GStatus, S.PB_demo_Value> <- S.PB_demo_Echo.call.Say(conn, S.PB_demo_Value{42}, 0)
    check(no_deadline)
    zero_m : Result<&2, &2, String, H2.H2Resp> <- H2.H2io.call(conn,
      zero_timeout_headers(S.PB_demo_Echo.path.Say(), "0m"), G.Grpc.frame([8, 42]))
    check_status("zero_m timeout", Rpc.Grpc.single(Rpc.Grpc.answer(zero_m)), 4)
    zero_s : Result<&2, &2, String, H2.H2Resp> <- H2.H2io.call(conn,
      zero_timeout_headers(S.PB_demo_Echo.path.Say(), "0S"), G.Grpc.frame([8, 42]))
    check_status("zero_s timeout", Rpc.Grpc.single(Rpc.Grpc.answer(zero_s)), 4)
    rejection : Result<&2, &2, G.GStatus, S.PB_demo_Value> <- S.PB_demo_Echo.call.Say(conn, S.PB_demo_Value{13}, 3000)
    denied(rejection)
    stream : Result<&2, &2, G.GStatus, List<&2, S.PB_demo_Value>> <- S.PB_demo_Echo.call.List(conn, S.PB_demo_Value{42}, 3000)
    check_stream(stream)
    live_server_stream(path ++ ".stream")
    server_deadline : Result<&2, &2, String, H2.H2Resp> <- H2.H2io.call(conn,
      zero_timeout_headers(S.PB_demo_Echo.path.Say(), "50m"), G.Grpc.frame([8, 99]))
    check_status("server_deadline timeout", Rpc.Grpc.single(Rpc.Grpc.answer(server_deadline)), 4)
    after_timeout : Result<&2, &2, G.GStatus, S.PB_demo_Value> <- S.PB_demo_Echo.call.Say(conn, S.PB_demo_Value{42}, 3000)
    check(after_timeout)
    # Run client-cancelled deadline calls on dedicated connections: if client
    # RST_STREAM(CANCEL) races with server deadline trailers, bend-kit's H2
    # state machine treats late HEADERS on a locally-reset client stream as a
    # connection error.
    slow_sock : Socket <- IO.try(Socket, Sys.Sys.unix_connect(path))
    slow_conn : Chan(H2.H2Msg) <- H2.H2io.client(slow_sock)
    slow_unary : Result<&2, &2, G.GStatus, S.PB_demo_Value> <- S.PB_demo_Echo.call.Say(slow_conn, S.PB_demo_Value{99}, 50)
    check_outcome_status(S.PB_demo_Value, "slow_unary timeout", slow_unary, 4)
    unary_timeout_cancel(path ++ ".cancel")
    rst_mapping(path ++ ".rst")
    upload : GR.Outcome(S.PB_demo_Value) <- S.PB_demo_Echo.call.Collect(conn, [S.PB_demo_Value{12}, S.PB_demo_Value{30}], 3000)
    check(upload)
    bidirectional : GR.Outcome(S.PB_demo_Value) <- S.PB_demo_Echo.exchange.Chat(~S.PB_demo_Value, conn, converse, 3000)
    check(bidirectional)
    batch : GR.Outcome(List<&2, S.PB_demo_Value>) <- S.PB_demo_Echo.call.Chat(conn, [S.PB_demo_Value{1}, S.PB_demo_Value{42}], 0)
    check_stream(batch)
    no_input : GR.Outcome(S.PB_demo_Value) <- S.PB_demo_Echo.call.Collect(conn, Nil{}, 3000)
    no_output : GR.Outcome(List<&2, S.PB_demo_Value>) <- S.PB_demo_Echo.call.Chat(conn, Nil{}, 3000)
    empty_calls(no_input, no_output)
    over_buffer : GR.Outcome(List<&2, S.PB_demo_Value>) <- S.PB_demo_Echo.call.Chat(conn, large_batch(300n, S.PB_demo_Value{7}), 5000)
    check_count(over_buffer)
    raw_requests(conn)
    late_sock : Socket <- IO.try(Socket, Sys.Sys.unix_connect(path))
    late_conn : Chan(H2.H2Msg) <- H2.H2io.client(late_sock)
    late : GR.Outcome(Unit) <- S.PB_demo_Echo.exchange.Chat(~Unit, late_conn, stalled, 25)
    deadline(late)
    malformed : Result<&2, &2, G.GStatus, List<&2, U32>> <- Rpc.Grpc.unary(conn, "/demo.Echo/Say", [128], 3000)
    check_status("malformed request", malformed, 3)
    missing : Result<&2, &2, G.GStatus, List<&2, U32>> <- Rpc.Grpc.unary(conn, "/demo.Echo/Missing", [], 3000)
    check_status("missing method", missing, 12)
    IO.print("gRPC round trip passed")
    IO.exit(0)

def run(args: List<String>) -> IO(Unit):
  match args:
    case [_, path]: roundtrip(path)
    case _: IO.die(Unit, 1, "supply a fresh Unix socket path")

def main() -> IO(Unit):
  IO.bind(List<String>, Unit, IO.args(), run)
