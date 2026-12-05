import Base
import 0xc8d18670ba37041507e7f53cc7972ec6/src/grpc.bend as G
import 0xc8d18670ba37041507e7f53cc7972ec6/src/grpcio.bend as Rpc
import 0xc8d18670ba37041507e7f53cc7972ec6/src/h2io.bend as H2
import 0xc8d18670ba37041507e7f53cc7972ec6/src/h2.bend as Wire
import 0xc8d18670ba37041507e7f53cc7972ec6/src/http.bend as Http

type Context is Data:
  Context{metadata: List<&2, Http.Header>, timeout_ms: U32}

type CallOptions is Data:
  CallOptions{authority: String, metadata: List<&2, Http.Header>, timeout_ms: U32}

type ResponseMeta is Data:
  ResponseMeta{headers: List<&2, Http.Header>, trailers: List<&2, Http.Header>}

type CallResult<-A: Data> is Data:
  CallResult{value: A, meta: ResponseMeta}

type CallError is Data:
  CallError{status: G.GStatus, meta: ResponseMeta}

def Outcome(-A: Data) -> Data:
  Result<&2, &2, G.GStatus, A>

def ResponseOutcome(-A: Data) -> Data:
  Result<&2, &2, CallError, CallResult<A>>

type ServerReply<-A: Data> is Data:
  ServerReply{outcome: Outcome(A), meta: ResponseMeta}

def CallOptions.default(timeout_ms: U32) -> CallOptions:
  CallOptions{"localhost", Nil{}, timeout_ms}

def CallOptions.with_authority(opts: CallOptions, authority: String) -> CallOptions:
  match opts:
    case CallOptions{_, metadata, timeout_ms}: CallOptions{authority, metadata, timeout_ms}

def CallOptions.with_header(opts: CallOptions, name: String, value: String) -> CallOptions:
  match opts:
    case CallOptions{authority, metadata, timeout_ms}:
      CallOptions{authority, List.append(&2, Http.Header, metadata, [Http.Header{name, value}]), timeout_ms}

def CallOptions.with_metadata(opts: CallOptions, extra: List<&2, Http.Header>) -> CallOptions:
  match opts:
    case CallOptions{authority, metadata, timeout_ms}:
      CallOptions{authority, List.append(&2, Http.Header, metadata, extra), timeout_ms}

def ResponseMeta.empty() -> ResponseMeta:
  ResponseMeta{Nil{}, Nil{}}

def ServerReply.ok(-A: Data, value: A, headers: List<&2, Http.Header>, trailers: List<&2, Http.Header>) -> ServerReply<A>:
  ServerReply{Done{value}, ResponseMeta{headers, trailers}}

def ServerReply.err(-A: Data, status: G.GStatus, headers: List<&2, Http.Header>, trailers: List<&2, Http.Header>) -> ServerReply<A>:
  ServerReply{Fail{status}, ResponseMeta{headers, trailers}}

def ServerReply.plain(-A: Data, outcome: Outcome(A)) -> ServerReply<A>:
  ServerReply{outcome, ResponseMeta.empty()}

def header(hs: List<&2, Http.Header>, name: String) -> Maybe<&2, String>:
  G.Grpc.hdr(hs, name)

def header_all_step(matched: Bool, value: String, acc: List<&2, String>) -> List<&2, String>:
  match matched:
    case True{}: Con{String.trim(value), acc}
    case False{}: acc

def header_all_go(hs: List<&2, Http.Header>, +target: String, acc: List<&2, String>) -> List<&2, String>:
  match hs:
    case Nil{}: List.reverse(&2, String, acc)
    case Con{Http.Header{n, v}, rest}:
      header_all_go(rest, target, header_all_step(String.eq(String.to_lower(n), target), v, acc))

def header_all(hs: List<&2, Http.Header>, name: String) -> List<&2, String>:
  header_all_go(hs, String.to_lower(name), Nil{})

def ResponseMeta.header(meta: ResponseMeta, name: String) -> Maybe<&2, String>:
  match meta:
    case ResponseMeta{headers, _}: header(headers, name)

def ResponseMeta.headers_for(meta: ResponseMeta, name: String) -> List<&2, String>:
  match meta:
    case ResponseMeta{headers, _}: header_all(headers, name)

def ResponseMeta.trailer(meta: ResponseMeta, name: String) -> Maybe<&2, String>:
  match meta:
    case ResponseMeta{_, trailers}: header(trailers, name)

def ResponseMeta.trailers_for(meta: ResponseMeta, name: String) -> List<&2, String>:
  match meta:
    case ResponseMeta{_, trailers}: header_all(trailers, name)

def Context.header(ctx: Context, name: String) -> Maybe<&2, String>:
  match ctx:
    case Context{metadata, _}: header(metadata, name)

def Context.headers_for(ctx: Context, name: String) -> List<&2, String>:
  match ctx:
    case Context{metadata, _}: header_all(metadata, name)

def Context.authority(ctx: Context) -> Maybe<&2, String>:
  Context.header(ctx, ":authority")

# HTTP/2 & gRPC header and :authority validation.
def is_header_name_char(+c: U32) -> Bool:
  (U32.is_ge(c, 97) && U32.is_le(c, 122))
    || (U32.is_ge(c, 48) && U32.is_le(c, 57))
    || U32.is_eq(c, 45)
    || U32.is_eq(c, 95)
    || U32.is_eq(c, 46)

def is_header_name_chars(s: String) -> Bool:
  match s:
    case SNil{}: True{}
    case SCon{Chr{c}, rest}: is_header_name_char(c) && is_header_name_chars(rest)

def is_reserved_header(+name: String) -> Bool:
  String.eq(name, "content-type")
    || String.eq(name, "te")
    || String.eq(name, "grpc-timeout")
    || String.eq(name, "grpc-status")
    || String.eq(name, "grpc-message")
    || String.eq(name, "host")
    || String.eq(name, "connection")
    || String.eq(name, "keep-alive")
    || String.eq(name, "proxy-connection")
    || String.eq(name, "transfer-encoding")
    || String.eq(name, "upgrade")

def valid_header_name(name: String) -> Bool:
  match name:
    case SNil{}: False{}
    case SCon{c, rest}:
      +full : String = SCon{c, rest}
      is_header_name_chars(full) && Bool.not(is_reserved_header(full))

def is_header_value_char(+c: U32) -> Bool:
  U32.is_ge(c, 32) && U32.is_le(c, 126)

def valid_value_tail(s: String, +prev: U32) -> Bool:
  match s:
    case SNil{}: Bool.not(U32.is_eq(prev, 32))
    case SCon{Chr{+c}, rest}: is_header_value_char(c) && valid_value_tail(rest, c)

def valid_header_value(value: String) -> Bool:
  match value:
    case SNil{}: True{}
    case SCon{Chr{+c}, rest}:
      is_header_value_char(c) && Bool.not(U32.is_eq(c, 32)) && valid_value_tail(rest, c)

def valid_header(h: Http.Header) -> Bool:
  match h:
    case Http.Header{name, value}: valid_header_name(name) && valid_header_value(value)

def valid_metadata(hs: List<&2, Http.Header>) -> Bool:
  match hs:
    case Nil{}: True{}
    case Con{h, rest}: valid_header(h) && valid_metadata(rest)

def is_authority_char(+c: U32) -> Bool:
  U32.is_ge(c, 33)
    && U32.is_le(c, 126)
    && Bool.not(U32.is_eq(c, 47))
    && Bool.not(U32.is_eq(c, 63))
    && Bool.not(U32.is_eq(c, 35))
    && Bool.not(U32.is_eq(c, 64))
    && Bool.not(U32.is_eq(c, 92))

def is_authority_chars(s: String) -> Bool:
  match s:
    case SNil{}: True{}
    case SCon{Chr{c}, rest}: is_authority_char(c) && is_authority_chars(rest)

def valid_authority(auth: String) -> Bool:
  match auth:
    case SNil{}: False{}
    case SCon{Chr{+c}, rest}:
      Bool.not(U32.is_eq(c, 58)) && is_authority_char(c) && is_authority_chars(rest)

def resolve_authority_checked(full: String, ok: Bool) -> Maybe<&2, String>:
  match ok:
    case True{}: Some{full}
    case False{}: None{}

def resolve_authority(auth: String) -> Maybe<&2, String>:
  match auth:
    case SNil{}: Some{"localhost"}
    case SCon{c, rest}:
      +full : String = SCon{c, rest}
      resolve_authority_checked(full, valid_authority(full))

def build_headers_checked(path: String, authority: Maybe<&2, String>, metadata: List<&2, Http.Header>, +ms: U32, ok: Bool) ->
  Result<&2, &2, G.GStatus, List<&2, Http.Header>>:
  match authority ok:
    case None{} _: Fail{G.GStatus{G.Grpc.invalid_argument(), "invalid :authority header"}}
    case Some{_} False{}: Fail{G.GStatus{G.Grpc.invalid_argument(), "invalid request metadata"}}
    case Some{host} True{}:
      base : List<&2, Http.Header> = [
        Http.Header{":method", "POST"},
        Http.Header{":scheme", "http"},
        Http.Header{":path", path},
        Http.Header{":authority", host},
        Http.Header{"content-type", "application/grpc"},
        Http.Header{"te", "trailers"}
      ]
      tail = List.append(&2, Http.Header, G.Grpc.timeout_hdr(ms, U32.is_zero(ms)), metadata)
      Done{List.append(&2, Http.Header, base, tail)}

def build_call_headers(path: String, opts: CallOptions) -> Result<&2, &2, G.GStatus, List<&2, Http.Header>>:
  match opts:
    case CallOptions{authority, +metadata, timeout_ms}:
      build_headers_checked(path, resolve_authority(authority), metadata, timeout_ms, valid_metadata(metadata))

def response(-A: Data, parsed: Maybe<&2, A>) -> Result<&2, &2, G.GStatus, A>:
  match parsed:
    case Some{value}: Done{value}
    case None{}: Fail{G.GStatus{G.Grpc.internal(), "invalid protobuf response"}}

def encoded(bytes: Maybe<&2, List<&2, U32>>) -> Result<&2, &2, G.GStatus, List<&2, U32>>:
  match bytes:
    case None{}: Fail{G.GStatus{G.Grpc.internal(), "invalid protobuf response"}}
    case Some{value}: Done{value}

def send_headers_validated(+sid: U32, +conn: Chan(H2.H2Msg), +headers: List<&2, Http.Header>, ok: Bool) ->
  IO(Result<&2, &2, G.GStatus, Rpc.GSink>):
  match ok:
    case False{}:
      do IO<Result<&2, &2, G.GStatus, Rpc.GSink>>:
        +st : G.GStatus = G.GStatus{G.Grpc.internal(), "invalid response metadata"}
        Rpc.Grpc.finish(Rpc.GSink{sid, conn, False{}}, st)
        return Fail{st}
    case True{}:
      do IO<Result<&2, &2, G.GStatus, Rpc.GSink>>:
        Rpc.Grpc.put(conn, sid, Wire.CHead{List.append(&2, Http.Header, G.Grpc.reply_headers(), headers), False{}})
        return Done{Rpc.GSink{sid, conn, True{}}}

def send_response_headers(sink: Rpc.GSink, +headers: List<&2, Http.Header>) -> IO(Result<&2, &2, G.GStatus, Rpc.GSink>):
  match sink:
    case Rpc.GSink{+sid, +conn, True{}}:
      do IO<Result<&2, &2, G.GStatus, Rpc.GSink>>:
        +st : G.GStatus = G.GStatus{G.Grpc.internal(), "response headers already sent"}
        Rpc.Grpc.finish(Rpc.GSink{sid, conn, True{}}, st)
        return Fail{st}
    case Rpc.GSink{sid, conn, False{}}:
      send_headers_validated(sid, conn, headers, valid_metadata(headers))

def finish_trailers_validated(+sid: U32, +conn: Chan(H2.H2Msg), +started: Bool, status: G.GStatus,
  trailers: List<&2, Http.Header>, ok: Bool) -> IO(Unit):
  match ok:
    case False{}:
      Rpc.Grpc.finish(Rpc.GSink{sid, conn, started}, G.GStatus{G.Grpc.internal(), "invalid response trailers"})
    case True{}:
      Rpc.Grpc.put(conn, sid, Wire.CHead{List.append(&2, Http.Header, G.Grpc.trailers(status, Bool.not(started)), trailers), True{}})

def finish_with_trailers(sink: Rpc.GSink, status: G.GStatus, +trailers: List<&2, Http.Header>) -> IO(Unit):
  match sink:
    case Rpc.GSink{sid, conn, started}:
      finish_trailers_validated(sid, conn, started, status, trailers, valid_metadata(trailers))

def finish_started_err(started: Result<&2, &2, G.GStatus, Rpc.GSink>, st: G.GStatus, trailers: List<&2, Http.Header>) -> IO(Unit):
  match started:
    case Fail{_}: IO.pure(Unit, Unit{})
    case Done{k}: finish_with_trailers(k, st, trailers)

def reply_error_meta(sink: Rpc.GSink, headers: List<&2, Http.Header>, st: G.GStatus, trailers: List<&2, Http.Header>) -> IO(Unit):
  match headers:
    case Nil{}: finish_with_trailers(sink, st, trailers)
    case Con{h, t}:
      do IO<Unit>:
        started : Result<&2, &2, G.GStatus, Rpc.GSink> <- send_response_headers(sink, Con{h, t})
        finish_started_err(started, st, trailers)

def send_started_reply(started: Result<&2, &2, G.GStatus, Rpc.GSink>, msg: List<&2, U32>, trailers: List<&2, Http.Header>) -> IO(Unit):
  match started:
    case Fail{_}: IO.pure(Unit, Unit{})
    case Done{k}:
      do IO<Unit>:
        next : Rpc.GSink <- Rpc.Grpc.send(k, msg)
        finish_with_trailers(next, G.GStatus{0, ""}, trailers)

def reply_meta_checked(ok_h: Bool, ok_t: Bool, answer: Result<&2, &2, G.GStatus, List<&2, U32>>,
  sink: Rpc.GSink, headers: List<&2, Http.Header>, trailers: List<&2, Http.Header>) -> IO(Unit):
  match ok_h ok_t answer:
    case False{} _ _: Rpc.Grpc.finish(sink, G.GStatus{G.Grpc.internal(), "invalid response metadata"})
    case True{} False{} _: Rpc.Grpc.finish(sink, G.GStatus{G.Grpc.internal(), "invalid response trailers"})
    case True{} True{} Fail{st}: reply_error_meta(sink, headers, st, trailers)
    case True{} True{} Done{msg}:
      do IO<Unit>:
        started : Result<&2, &2, G.GStatus, Rpc.GSink> <- send_response_headers(sink, headers)
        send_started_reply(started, msg, trailers)

def reply_with_meta(sink: Rpc.GSink, +headers: List<&2, Http.Header>, answer: Result<&2, &2, G.GStatus, List<&2, U32>>,
  +trailers: List<&2, Http.Header>) -> IO(Unit):
  reply_meta_checked(valid_metadata(headers), valid_metadata(trailers), answer, sink, headers, trailers)

def serve_unary(~A: Data, ~B: Data, ~encode: B -> Maybe<&2, List<&2, U32>>,
  handle: Context -> A -> IO(Result<&2, &2, G.GStatus, B>),
  ctx: Context, req: Maybe<&2, A>, sink: Rpc.GSink) -> IO(Unit):
  match req:
    case None{}: Rpc.Grpc.finish(sink, G.GStatus{G.Grpc.invalid_argument(), "invalid protobuf request"})
    case Some{value}:
      do IO<Unit>:
        answer : Result<&2, &2, G.GStatus, B> <- handle(ctx, value)
        Rpc.Grpc.reply(sink, Result.bind(&2, &2, G.GStatus, B, List<&2, U32>, answer, value => encoded(encode(value))))

def finish_unary_meta(~B: Data, ~encode: B -> Maybe<&2, List<&2, U32>>, reply: ServerReply<B>, sink: Rpc.GSink) -> IO(Unit):
  match reply:
    case ServerReply{answer, ResponseMeta{headers, trailers}}:
      reply_with_meta(sink, headers, Result.bind(&2, &2, G.GStatus, B, List<&2, U32>, answer, v => encoded(encode(v))), trailers)

def serve_unary_meta(~A: Data, ~B: Data, ~encode: B -> Maybe<&2, List<&2, U32>>,
  handle: Context -> A -> IO(ServerReply<B>),
  ctx: Context, req: Maybe<&2, A>, sink: Rpc.GSink) -> IO(Unit):
  match req:
    case None{}: Rpc.Grpc.finish(sink, G.GStatus{G.Grpc.invalid_argument(), "invalid protobuf request"})
    case Some{value}:
      do IO<Unit>:
        reply : ServerReply<B> <- handle(ctx, value)
        finish_unary_meta(~B, ~encode, reply, sink)

type Read<-A: Data> is Type:
  Item{value: A, next: Unit -> IO(Read<A>)}
  End{}
  Refused{status: G.GStatus}

type MetaRead<-A: Data> is Type:
  MetaItem{value: A, headers: List<&2, Http.Header>, next: Unit -> IO(MetaRead<A>)}
  MetaEnd{meta: ResponseMeta}
  MetaRefused{error: CallError}

type Source is Data:
  Source{events: Chan(H2.SEv), response: Bool, headers: List<&2, Http.Header>}
  Closed{status: G.GStatus, meta: ResponseMeta}

type Cursor is Data:
  Cursor{source: Source, part: Cut}

type Cut is Data:
  Need{decoder: G.GRd}
  Found{message: List<&2, U32>, rest: List<&2, U32>}
  BadFrame{status: G.GStatus}

def source_headers(src: Source) -> List<&2, Http.Header>:
  match src:
    case Source{_, _, headers}: headers
    case Closed{_, ResponseMeta{headers, _}}: headers

def source_meta(src: Source) -> ResponseMeta:
  match src:
    case Source{_, _, headers}: ResponseMeta{headers, Nil{}}
    case Closed{_, meta}: meta

def cut_end(step: G.GStep) -> Cut:
  match step:
    case G.GStep{_, Some{message}}: Found{message, Nil{}}
    case G.GStep{G.GBad{st}, _}: BadFrame{st}
    case G.GStep{rd, None{}}: Need{rd}

def cut(bs: List<&2, U32>, step: G.GStep) -> Cut:
  match bs:
    case Nil{}: cut_end(step)
    case Con{b, t}:
      match step:
        case G.GStep{_, Some{message}}: Found{message, Con{b, t}}
        case G.GStep{G.GBad{st}, _}: BadFrame{st}
        case G.GStep{rd, None{}}: cut(t, G.Grpc.rd_step(rd, b))

def ready(source: Source) -> Cursor:
  Cursor{source, Need{G.GHead{0, Nil{}}}}

def single_cursor(bytes: List<&2, U32>) -> Cursor:
  Cursor{Closed{G.GStatus{0, ""}, ResponseMeta.empty()}, Found{bytes, Nil{}}}

def after_data(+events: Chan(H2.SEv), response_side: Bool, headers: List<&2, Http.Header>, ended: Bool) -> Source:
  match response_side ended:
    case _ False{}: Source{events, response_side, headers}
    case False{} True{}: Closed{G.GStatus{0, ""}, ResponseMeta{headers, Nil{}}}
    case True{} True{}: Closed{G.GStatus{G.Grpc.unknown(), "missing gRPC trailers"}, ResponseMeta{headers, Nil{}}}

def after_headers(+events: Chan(H2.SEv), response_side: Bool, prior: List<&2, Http.Header>,
  +headers: List<&2, Http.Header>, ended: Bool) -> Source:
  match response_side ended:
    case False{} fin: after_data(events, False{}, prior, fin)
    case True{} True{}: Closed{G.Grpc.status_of(headers), ResponseMeta{prior, headers}}
    case True{} False{}: Source{events, True{}, List.append(&2, Http.Header, prior, headers)}

def http_status_code(ok_200: Bool, status: String, events: Chan(H2.SEv), prior: List<&2, Http.Header>,
  headers: List<&2, Http.Header>, ended: Bool) -> Source:
  match ok_200:
    case True{}: after_headers(events, True{}, prior, headers, ended)
    case False{}: Closed{Rpc.Grpc.http_status(status), ResponseMeta{List.append(&2, Http.Header, prior, headers), Nil{}}}

def http_response_code(code: Maybe<&2, String>, events: Chan(H2.SEv), prior: List<&2, Http.Header>,
  headers: List<&2, Http.Header>, ended: Bool) -> Source:
  match code:
    case None{}: after_headers(events, True{}, prior, headers, ended)
    case Some{+status}: http_status_code(String.eq(status, "200"), status, events, prior, headers, ended)

def http_response(headers: List<&2, Http.Header>, +events: Chan(H2.SEv), response_side: Bool,
  prior: List<&2, Http.Header>, ended: Bool) -> Source:
  match response_side:
    case False{}: after_headers(events, False{}, prior, headers, ended)
    case True{}:
      +hs = headers
      http_response_code(G.Grpc.hdr(hs, ":status"), events, prior, hs, ended)

# Map HTTP/2 RST_STREAM error codes (RFC 9113) to gRPC status codes.
def rst_code(code: U32) -> U32:
  match code:
    case 0: 13
    case 1: 13
    case 2: 13
    case 3: 13
    case 4: 13
    case 6: 13
    case 7: 14
    case 8: 1
    case 9: 13
    case 10: 13
    case 11: 8
    case 12: 7
    case _: 14

def feed(+events: Chan(H2.SEv), +side: Bool, prior: List<&2, Http.Header>, rd: G.GRd, event: Maybe<&1, H2.SEv>) -> Cursor:
  match event:
    case Some{H2.SGot{Wire.EvData{_, bytes, fin}}}:
      Cursor{after_data(events, side, prior, fin), cut(bytes, G.GStep{rd, None{}})}
    case Some{H2.SGot{Wire.EvHeaders{_, hs, fin}}}:
      Cursor{http_response(hs, events, side, prior, fin), Need{rd}}
    case Some{H2.SGot{Wire.EvRst{_, +code}}}:
      Cursor{Closed{G.GStatus{rst_code(code), "stream reset: " ++ U32.show(code)}, ResponseMeta{prior, Nil{}}}, Need{rd}}
    case Some{H2.SGone{why}}:
      Cursor{Closed{G.GStatus{14, why}, ResponseMeta{prior, Nil{}}}, Need{rd}}
    case None{}:
      Cursor{Closed{G.GStatus{14, "connection closed"}, ResponseMeta{prior, Nil{}}}, Need{rd}}
    case _:
      Cursor{Source{events, side, prior}, Need{rd}}

def finish_read_ok(-A: Data, rd: G.GRd) -> Read<A>:
  match rd:
    case G.GHead{0, _}: End{}
    case _: Refused{G.GStatus{13, "stream ended inside a message"}}

def finish_read(-A: Data, st: G.GStatus, rd: G.GRd) -> Read<A>:
  match st:
    case G.GStatus{0, _}: finish_read_ok(A, rd)
    case status: Refused{status}

def item(-A: Data, x: Maybe<&2, A>, next: Unit -> IO(Read<A>), bad: G.GStatus) -> Read<A>:
  match x:
    case Some{v}: Item{v, next}
    case None{}: Refused{bad}

def reading(~A: Data, ~decode: List<&2, U32> -> Maybe<&2, A>, fuel: Nat, cursor: Cursor, +bad: G.GStatus) -> IO(Read<A>):
  match fuel cursor:
    case 0n _: IO.pure(Read<A>, Refused{G.GStatus{8, "stream limit exceeded"}})
    case 1n+f Cursor{_, BadFrame{st}}: IO.pure(Read<A>, Refused{st})
    case 1n+f Cursor{source, Found{message, rest}}:
      IO.pure(Read<A>, item(A, decode(message), u => reading(~A, ~decode, f,
        Cursor{source, cut(rest, G.GStep{G.GHead{0, Nil{}}, None{}})}, bad), bad))
    case 1n+f Cursor{Closed{st, _}, Need{rd}}: IO.pure(Read<A>, finish_read(A, st, rd))
    case 1n+f Cursor{Source{+events, +side, prior}, Need{rd}}:
      do IO<Read<A>>:
        event : Maybe<&1, H2.SEv> <- Chan.recv(H2.SEv, events)
        reading(~A, ~decode, f, feed(events, side, prior, rd, event), bad)

def read(~A: Data, ~decode: List<&2, U32> -> Maybe<&2, A>, cursor: Cursor, bad: G.GStatus) -> IO(Read<A>):
  reading(~A, ~decode, H2.H2io.fuel(), cursor, bad)

def finish_read_meta_ok(-A: Data, meta: ResponseMeta, rd: G.GRd) -> MetaRead<A>:
  match rd:
    case G.GHead{0, _}: MetaEnd{meta}
    case _: MetaRefused{CallError{G.GStatus{13, "stream ended inside a message"}, meta}}

def finish_read_meta(-A: Data, st: G.GStatus, meta: ResponseMeta, rd: G.GRd) -> MetaRead<A>:
  match st:
    case G.GStatus{0, _}: finish_read_meta_ok(A, meta, rd)
    case status: MetaRefused{CallError{status, meta}}

def meta_item(-A: Data, x: Maybe<&2, A>, headers: List<&2, Http.Header>, next: Unit -> IO(MetaRead<A>),
  bad: G.GStatus, meta: ResponseMeta) -> MetaRead<A>:
  match x:
    case Some{v}: MetaItem{v, headers, next}
    case None{}: MetaRefused{CallError{bad, meta}}

def reading_meta(~A: Data, ~decode: List<&2, U32> -> Maybe<&2, A>, fuel: Nat, cursor: Cursor, +bad: G.GStatus) -> IO(MetaRead<A>):
  match fuel cursor:
    case 0n Cursor{source, _}:
      IO.pure(MetaRead<A>, MetaRefused{CallError{G.GStatus{8, "stream limit exceeded"}, source_meta(source)}})
    case 1n+f Cursor{source, BadFrame{st}}:
      IO.pure(MetaRead<A>, MetaRefused{CallError{st, source_meta(source)}})
    case 1n+f Cursor{+source, Found{message, rest}}:
      IO.pure(MetaRead<A>, meta_item(A, decode(message), source_headers(source), u => reading_meta(~A, ~decode, f,
        Cursor{source, cut(rest, G.GStep{G.GHead{0, Nil{}}, None{}})}, bad), bad, source_meta(source)))
    case 1n+f Cursor{Closed{st, meta}, Need{rd}}:
      IO.pure(MetaRead<A>, finish_read_meta(A, st, meta, rd))
    case 1n+f Cursor{Source{+events, +side, prior}, Need{rd}}:
      do IO<MetaRead<A>>:
        event : Maybe<&1, H2.SEv> <- Chan.recv(H2.SEv, events)
        reading_meta(~A, ~decode, f, feed(events, side, prior, rd, event), bad)

def read_meta(~A: Data, ~decode: List<&2, U32> -> Maybe<&2, A>, cursor: Cursor, bad: G.GStatus) -> IO(MetaRead<A>):
  reading_meta(~A, ~decode, H2.H2io.fuel(), cursor, bad)

# The sender returned by send carries the header state for the next write.
type Write<-A: Data> is Type:
  Write{send: A -> IO(Write<A>), finish: G.GStatus -> IO(Unit)}
  FailedWrite{status: G.GStatus}

type MetaWrite<-A: Data> is Type:
  MetaWrite{
    send_headers: List<&2, Http.Header> -> IO(MetaWrite<A>),
    send: A -> IO(MetaWrite<A>),
    finish: G.GStatus -> List<&2, Http.Header> -> IO(Unit)
  }
  FailedMetaWrite{status: G.GStatus}

type Destination is Data:
  Request{sid: U32, conn: Chan(H2.H2Msg)}
  Reply{sink: Rpc.GSink}

def close_request(+sid: U32, +conn: Chan(H2.H2Msg), status: G.GStatus) -> IO(Unit):
  match status:
    case G.GStatus{0, _}: Rpc.Grpc.put(conn, sid, Wire.CData{Nil{}, True{}})
    case _:
      do IO<Unit>:
        r : Result<&1, &1, H2.H2Msg, Unit> <- Chan.send(H2.H2Msg, conn, H2.MReset{sid, Wire.H2.cancel()})
        return Unit{}

def finish(dest: Destination, status: G.GStatus) -> IO(Unit):
  match dest:
    case Request{sid, conn}: close_request(sid, conn, status)
    case Reply{sink}: Rpc.Grpc.finish(sink, status)

def queued(dest: Destination, result: Result<&1, &1, H2.H2Msg, Unit>) -> Result<&2, &2, G.GStatus, Destination>:
  match result:
    case Done{_}: Done{dest}
    case Fail{_}: Fail{G.GStatus{14, "connection closed"}}

def put(+dest: Destination, bytes: Maybe<&2, List<&2, U32>>) -> IO(Result<&2, &2, G.GStatus, Destination>):
  match dest bytes:
    case Reply{k} Some{msg}:
      do IO<Result<&2, &2, G.GStatus, Destination>>:
        next : Rpc.GSink <- Rpc.Grpc.send(k, msg)
        return Done{Reply{next}}
    case Request{sid, conn} Some{msg}:
      do IO<Result<&2, &2, G.GStatus, Destination>>:
        sent : Result<&1, &1, H2.H2Msg, Unit> <- Chan.send(H2.H2Msg, conn, H2.MSend{sid, Wire.CData{G.Grpc.frame(msg), False{}}})
        return queued(dest, sent)
    case Reply{k} None{}:
      do IO<Result<&2, &2, G.GStatus, Destination>>:
        +st : G.GStatus = G.GStatus{13, "invalid protobuf response"}
        Rpc.Grpc.finish(k, st)
        return Fail{st}
    case Request{sid, conn} None{}:
      do IO<Result<&2, &2, G.GStatus, Destination>>:
        +st : G.GStatus = G.GStatus{3, "invalid protobuf request"}
        close_request(sid, conn, st)
        return Fail{st}

def writing(~A: Data, ~encode: A -> Maybe<&2, List<&2, U32>>, fuel: Nat, result: Result<&2, &2, G.GStatus, Destination>) -> Write<A>:
  match fuel result:
    case _ Fail{st}: FailedWrite{st}
    case 0n Done{dest}: FailedWrite{G.GStatus{8, "stream limit exceeded"}}
    case 1n+f Done{+dest}:
      Write{value => IO.bind(Result<&2, &2, G.GStatus, Destination>, Write<A>, put(dest, encode(value)),
          r => IO.pure(Write<A>, writing(~A, ~encode, f, r))), st => finish(dest, st)}

def writer(~A: Data, ~encode: A -> Maybe<&2, List<&2, U32>>, dest: Destination) -> Write<A>:
  writing(~A, ~encode, H2.H2io.fuel(), Done{dest})

def put_sink(k: Rpc.GSink, bytes: Maybe<&2, List<&2, U32>>) -> IO(Result<&2, &2, G.GStatus, Rpc.GSink>):
  match bytes:
    case Some{msg}:
      do IO<Result<&2, &2, G.GStatus, Rpc.GSink>>:
        next : Rpc.GSink <- Rpc.Grpc.send(k, msg)
        return Done{next}
    case None{}:
      do IO<Result<&2, &2, G.GStatus, Rpc.GSink>>:
        +st : G.GStatus = G.GStatus{13, "invalid protobuf response"}
        Rpc.Grpc.finish(k, st)
        return Fail{st}

def meta_writing(~A: Data, ~encode: A -> Maybe<&2, List<&2, U32>>, +fuel: Nat, result: Result<&2, &2, G.GStatus, Rpc.GSink>) -> MetaWrite<A>:
  match fuel result:
    case _ Fail{st}: FailedMetaWrite{st}
    case 0n Done{_}: FailedMetaWrite{G.GStatus{8, "stream limit exceeded"}}
    case 1n+f Done{+sink}:
      MetaWrite{
        hs => IO.bind(Result<&2, &2, G.GStatus, Rpc.GSink>, MetaWrite<A>, send_response_headers(sink, hs),
          r => IO.pure(MetaWrite<A>, meta_writing(~A, ~encode, f, r))),
        value => IO.bind(Result<&2, &2, G.GStatus, Rpc.GSink>, MetaWrite<A>, put_sink(sink, encode(value)),
          r => IO.pure(MetaWrite<A>, meta_writing(~A, ~encode, f, r))),
        st => ts => finish_with_trailers(sink, st, ts)
      }

def meta_writer(~A: Data, ~encode: A -> Maybe<&2, List<&2, U32>>, sink: Rpc.GSink) -> MetaWrite<A>:
  meta_writing(~A, ~encode, H2.H2io.fuel(), Done{sink})

def collect(~A: Data, fuel: Nat, event: Read<A>, acc: List<&2, A>) -> IO(Outcome(List<&2, A>)):
  match fuel event:
    case _ End{}: IO.pure(Outcome(List<&2, A>), Done{List.reverse(&2, A, acc)})
    case _ Refused{st}: IO.pure(Outcome(List<&2, A>), Fail{st})
    case 0n Item{_, _}: IO.pure(Outcome(List<&2, A>), Fail{G.GStatus{8, "stream limit exceeded"}})
    case 1n+f Item{x, next}:
      do IO<Outcome(List<&2, A>)>:
        e : Read<A> <- next(Unit{})
        collect(~A, f, e, Con{x, acc})

def all(~A: Data, input: IO(Read<A>)) -> IO(Outcome(List<&2, A>)):
  IO.bind(Read<A>, Outcome(List<&2, A>), input, e => collect(~A, H2.H2io.fuel(), e, Nil{}))

def collect_meta(~A: Data, fuel: Nat, event: MetaRead<A>, acc: List<&2, A>) -> IO(ResponseOutcome(List<&2, A>)):
  match fuel event:
    case _ MetaEnd{meta}: IO.pure(ResponseOutcome(List<&2, A>), Done{CallResult{List.reverse(&2, A, acc), meta}})
    case _ MetaRefused{err}: IO.pure(ResponseOutcome(List<&2, A>), Fail{err})
    case 0n MetaItem{_, headers, _}:
      IO.pure(ResponseOutcome(List<&2, A>), Fail{CallError{G.GStatus{8, "stream limit exceeded"}, ResponseMeta{headers, Nil{}}}})
    case 1n+f MetaItem{x, _, next}:
      do IO<ResponseOutcome(List<&2, A>)>:
        e : MetaRead<A> <- next(Unit{})
        collect_meta(~A, f, e, Con{x, acc})

def all_meta(~A: Data, input: IO(MetaRead<A>)) -> IO(ResponseOutcome(List<&2, A>)):
  IO.bind(MetaRead<A>, ResponseOutcome(List<&2, A>), input, e => collect_meta(~A, H2.H2io.fuel(), e, Nil{}))

def single_end(-A: Data, value: A, end: Read<A>, bad: G.GStatus) -> Outcome(A):
  match end:
    case End{}: Done{value}
    case Refused{st}: Fail{st}
    case Item{_, _}: Fail{bad}

def single(~A: Data, first: Read<A>, +bad: G.GStatus) -> IO(Outcome(A)):
  match first:
    case End{}: IO.pure(Outcome(A), Fail{bad})
    case Refused{st}: IO.pure(Outcome(A), Fail{st})
    case Item{x, next}:
      do IO<Outcome(A)>:
        e : Read<A> <- next(Unit{})
        return single_end(A, x, e, bad)

def single_meta_end(-A: Data, value: A, end: MetaRead<A>, bad: G.GStatus) -> ResponseOutcome(A):
  match end:
    case MetaEnd{meta}: Done{CallResult{value, meta}}
    case MetaRefused{err}: Fail{err}
    case MetaItem{_, headers, _}: Fail{CallError{bad, ResponseMeta{headers, Nil{}}}}

def single_meta(~A: Data, first: MetaRead<A>, +bad: G.GStatus) -> IO(ResponseOutcome(A)):
  match first:
    case MetaEnd{meta}: IO.pure(ResponseOutcome(A), Fail{CallError{bad, meta}})
    case MetaRefused{err}: IO.pure(ResponseOutcome(A), Fail{err})
    case MetaItem{x, _, next}:
      do IO<ResponseOutcome(A)>:
        e : MetaRead<A> <- next(Unit{})
        return single_meta_end(A, x, e, bad)

def send_all(~A: Data, xs: List<&2, A>, out: Write<A>) -> IO(Outcome(Unit)):
  match xs out:
    case _ FailedWrite{st}: IO.pure(Outcome(Unit), Fail{st})
    case Nil{} Write{_, close}:
      do IO<Outcome(Unit)>:
        close(G.GStatus{0, ""})
        return Done{Unit{}}
    case Con{x, rest} Write{send, _}:
      do IO<Outcome(Unit)>:
        next : Write<A> <- send(x)
        send_all(~A, rest, next)

def send_all_meta(~A: Data, xs: List<&2, A>, out: MetaWrite<A>, trailers: List<&2, Http.Header>) -> IO(Unit):
  match xs out:
    case _ FailedMetaWrite{_}: IO.pure(Unit, Unit{})
    case Nil{} MetaWrite{_, _, close}: close(G.GStatus{0, ""}, trailers)
    case Con{x, rest} MetaWrite{_, send, _}:
      do IO<Unit>:
        next : MetaWrite<A> <- send(x)
        send_all_meta(~A, rest, next, trailers)

def start_meta_headers(~A: Data, headers: List<&2, Http.Header>, out: MetaWrite<A>) -> IO(MetaWrite<A>):
  match headers out:
    case Nil{} w: IO.pure(MetaWrite<A>, w)
    case _ FailedMetaWrite{st}: IO.pure(MetaWrite<A>, FailedMetaWrite{st})
    case hs MetaWrite{send_h, _, _}: send_h(hs)

def finish_list_meta(~A: Data, outcome: Outcome(List<&2, A>), started: MetaWrite<A>, trailers: List<&2, Http.Header>) -> IO(Unit):
  match outcome started:
    case _ FailedMetaWrite{_}: IO.pure(Unit, Unit{})
    case Fail{st} MetaWrite{_, _, close}: close(st, trailers)
    case Done{xs} sink: send_all_meta(~A, xs, sink, trailers)

def write_list_meta_checked(~A: Data, ok_h: Bool, ok_t: Bool, out: MetaWrite<A>, outcome: Outcome(List<&2, A>),
  headers: List<&2, Http.Header>, trailers: List<&2, Http.Header>) -> IO(Unit):
  match ok_h ok_t out:
    case _ _ FailedMetaWrite{_}: IO.pure(Unit, Unit{})
    case False{} _ MetaWrite{_, _, close}: close(G.GStatus{G.Grpc.internal(), "invalid response metadata"}, Nil{})
    case True{} False{} MetaWrite{_, _, close}: close(G.GStatus{G.Grpc.internal(), "invalid response trailers"}, Nil{})
    case True{} True{} w:
      do IO<Unit>:
        started : MetaWrite<A> <- start_meta_headers(~A, headers, w)
        finish_list_meta(~A, outcome, started, trailers)

def write_list_meta(~A: Data, reply: ServerReply<List<&2, A>>, out: MetaWrite<A>) -> IO(Unit):
  match reply:
    case ServerReply{outcome, ResponseMeta{+headers, +trailers}}:
      write_list_meta_checked(~A, valid_metadata(headers), valid_metadata(trailers), out, outcome, headers, trailers)

def list_meta_handler(~A: Data, result: IO(ServerReply<List<&2, A>>), out: MetaWrite<A>) -> IO(Unit):
  IO.bind(ServerReply<List<&2, A>>, Unit, result, r => write_list_meta(~A, r, out))

def after_send(~A: Data, sent: Outcome(Unit), input: IO(Outcome(A))) -> IO(Outcome(A)):
  match sent:
    case Fail{st}: IO.pure(Outcome(A), Fail{st})
    case Done{_}: input

def after_send_meta(~A: Data, sent: Outcome(Unit), input: IO(ResponseOutcome(A))) -> IO(ResponseOutcome(A)):
  match sent:
    case Fail{st}: IO.pure(ResponseOutcome(A), Fail{CallError{st, ResponseMeta.empty()}})
    case Done{_}: input

def response_stream(~A: Data, ~B: Data, request: A, out: Write<A>, answer: IO(Outcome(B))) -> IO(Outcome(B)):
  do IO<Outcome(B)>:
    sent : Outcome(Unit) <- send_all(~A, [request], out)
    after_send(~B, sent, answer)

def response_stream_meta(~A: Data, ~B: Data, request: A, out: Write<A>, answer: IO(ResponseOutcome(B))) -> IO(ResponseOutcome(B)):
  do IO<ResponseOutcome(B)>:
    sent : Outcome(Unit) <- send_all(~A, [request], out)
    after_send_meta(~B, sent, answer)

def write_list(~A: Data, result: Outcome(List<&2, A>), out: Write<A>) -> IO(Unit):
  match result out:
    case _ FailedWrite{_}: IO.pure(Unit, Unit{})
    case Fail{st} Write{_, finish}: finish(st)
    case Done{xs} sink:
      do IO<Unit>:
        sent : Outcome(Unit) <- send_all(~A, xs, sink)
        return Unit{}

def list_handler(~A: Data, result: IO(Outcome(List<&2, A>)), out: Write<A>) -> IO(Unit):
  IO.bind(Outcome(List<&2, A>), Unit, result, r => write_list(~A, r, out))

def batch(~A: Data, ~B: Data, values: List<&2, A>, out: Write<A>, answer: IO(Outcome(B))) -> IO(Outcome(B)):
  do IO<Outcome(B)>:
    result : Chan(Outcome(B)) <- IO.fork(Outcome(B), answer)
    sent : Outcome(Unit) <- send_all(~A, values, out)
    after_send(~B, sent, IO.join(Outcome(B), result))

def batch_meta(~A: Data, ~B: Data, values: List<&2, A>, out: Write<A>, answer: IO(ResponseOutcome(B))) -> IO(ResponseOutcome(B)):
  do IO<ResponseOutcome(B)>:
    result : Chan(ResponseOutcome(B)) <- IO.fork(ResponseOutcome(B), answer)
    sent : Outcome(Unit) <- send_all(~A, values, out)
    after_send_meta(~B, sent, IO.join(ResponseOutcome(B), result))

def client_many(~A: Data, ~B: Data, values: List<&2, A>, out: Write<A>, incoming: IO(Read<B>)) -> IO(Outcome(List<&2, B>)):
  batch(~A, ~List<&2, B>, values, out, all(~B, incoming))

def client_one(~A: Data, ~B: Data, values: List<&2, A>, out: Write<A>, incoming: IO(Read<B>)) -> IO(Outcome(B)):
  batch(~A, ~B, values, out, IO.bind(Read<B>, Outcome(B), incoming,
    e => single(~B, e, G.GStatus{13, "expected one response message"})))

def client_many_meta(~A: Data, ~B: Data, values: List<&2, A>, out: Write<A>, incoming: IO(MetaRead<B>)) -> IO(ResponseOutcome(List<&2, B>)):
  batch_meta(~A, ~List<&2, B>, values, out, all_meta(~B, incoming))

def client_one_meta(~A: Data, ~B: Data, values: List<&2, A>, out: Write<A>, incoming: IO(MetaRead<B>)) -> IO(ResponseOutcome(B)):
  batch_meta(~A, ~B, values, out, IO.bind(MetaRead<B>, ResponseOutcome(B), incoming,
    e => single_meta(~B, e, G.GStatus{13, "expected one response message"})))

def registered(~A: Data, active: Result<&1, &1, U32, Unit>, action: IO(Outcome(A))) -> IO(Outcome(A)):
  match active:
    case Done{_}: action
    case Fail{_}: IO.pure(Outcome(A), Fail{G.GStatus{4, "deadline exceeded"}})

def registered_meta(~A: Data, active: Result<&1, &1, U32, Unit>, action: IO(ResponseOutcome(A))) -> IO(ResponseOutcome(A)):
  match active:
    case Done{_}: action
    case Fail{_}: IO.pure(ResponseOutcome(A), Fail{CallError{G.GStatus{4, "deadline exceeded"}, ResponseMeta.empty()}})

def finish_if_not_timed_out(flag: Result<&1, &1, Unit, Unit>, sid: U32, conn: Chan(H2.H2Msg)) -> IO(Unit):
  match flag:
    case Done{_}: close_request(sid, conn, G.GStatus{1, "exchange finished"})
    case Fail{_}: IO.pure(Unit, Unit{})

def opened(~A: Data, interact: U32 -> IO(Outcome(A)), +conn: Chan(H2.H2Msg), +events: Chan(H2.SEv),
  slot: Chan(U32), cancelled: Chan(Unit), event: Maybe<&1, H2.SEv>) -> IO(Outcome(A)):
  match event:
    case Some{H2.SOpened{+sid}}:
      do IO<Outcome(A)>:
        active : Result<&1, &1, U32, Unit> <- Chan.send(U32, slot, sid)
        result : Outcome(A) <- registered(~A, active, interact(sid))
        Chan.close(H2.SEv, events)
        not_timed_out : Result<&1, &1, Unit, Unit> <- Chan.send(Unit, cancelled, Unit{})
        finish_if_not_timed_out(not_timed_out, sid, conn)
        return result
    case Some{H2.SGone{why}}: IO.pure(Outcome(A), Fail{G.GStatus{14, why}})
    case _: IO.pure(Outcome(A), Fail{G.GStatus{14, "connection closed"}})

def opened_meta(~A: Data, interact: U32 -> IO(ResponseOutcome(A)), +conn: Chan(H2.H2Msg), +events: Chan(H2.SEv),
  slot: Chan(U32), cancelled: Chan(Unit), event: Maybe<&1, H2.SEv>) -> IO(ResponseOutcome(A)):
  match event:
    case Some{H2.SOpened{+sid}}:
      do IO<ResponseOutcome(A)>:
        active : Result<&1, &1, U32, Unit> <- Chan.send(U32, slot, sid)
        result : ResponseOutcome(A) <- registered_meta(~A, active, interact(sid))
        Chan.close(H2.SEv, events)
        not_timed_out : Result<&1, &1, Unit, Unit> <- Chan.send(Unit, cancelled, Unit{})
        finish_if_not_timed_out(not_timed_out, sid, conn)
        return result
    case Some{H2.SGone{why}}: IO.pure(ResponseOutcome(A), Fail{CallError{G.GStatus{14, why}, ResponseMeta.empty()}})
    case _: IO.pure(ResponseOutcome(A), Fail{CallError{G.GStatus{14, "connection closed"}, ResponseMeta.empty()}})

def opening(~A: Data, interact: U32 -> IO(Outcome(A)), +conn: Chan(H2.H2Msg), +events: Chan(H2.SEv),
  slot: Chan(U32), cancelled: Chan(Unit), result: Result<&1, &1, H2.H2Msg, Unit>) -> IO(Outcome(A)):
  match result:
    case Fail{_}: IO.pure(Outcome(A), Fail{G.GStatus{14, "connection closed"}})
    case Done{_}:
      do IO<Outcome(A)>:
        e : Maybe<&1, H2.SEv> <- Chan.recv(H2.SEv, events)
        opened(~A, interact, conn, events, slot, cancelled, e)

def opening_meta(~A: Data, interact: U32 -> IO(ResponseOutcome(A)), +conn: Chan(H2.H2Msg), +events: Chan(H2.SEv),
  slot: Chan(U32), cancelled: Chan(Unit), result: Result<&1, &1, H2.H2Msg, Unit>) -> IO(ResponseOutcome(A)):
  match result:
    case Fail{_}: IO.pure(ResponseOutcome(A), Fail{CallError{G.GStatus{14, "connection closed"}, ResponseMeta.empty()}})
    case Done{_}:
      do IO<ResponseOutcome(A)>:
        e : Maybe<&1, H2.SEv> <- Chan.recv(H2.SEv, events)
        opened_meta(~A, interact, conn, events, slot, cancelled, e)

def cancel_active(id: Maybe<&1, U32>, conn: Chan(H2.H2Msg), events: Chan(H2.SEv)) -> IO(Unit):
  match id:
    case None{}: IO.pure(Unit, Unit{})
    case Some{sid}:
      do IO<Unit>:
        Chan.close(H2.SEv, events)
        IO.spawn(Unit, IO.bind(Unit, Unit, IO.sleep(25), u => close_request(sid, conn, G.GStatus{4, "deadline exceeded"})))

def client_timeout(~A: Data, result: Maybe<&1, Outcome(A)>, +slot: Chan(U32), cancelled: Chan(Unit),
  conn: Chan(H2.H2Msg), events: Chan(H2.SEv)) -> IO(Outcome(A)):
  match result:
    case Some{r}: IO.pure(Outcome(A), r)
    case None{}:
      do IO<Outcome(A)>:
        Chan.close(Unit, cancelled)
        Chan.close(U32, slot)
        id : Maybe<&1, U32> <- Chan.recv(U32, slot)
        cancel_active(id, conn, events)
        return Fail{G.GStatus{4, "deadline exceeded"}}

def client_timeout_meta(~A: Data, result: Maybe<&1, ResponseOutcome(A)>, +slot: Chan(U32), cancelled: Chan(Unit),
  conn: Chan(H2.H2Msg), events: Chan(H2.SEv)) -> IO(ResponseOutcome(A)):
  match result:
    case Some{r}: IO.pure(ResponseOutcome(A), r)
    case None{}:
      do IO<ResponseOutcome(A)>:
        Chan.close(Unit, cancelled)
        Chan.close(U32, slot)
        id : Maybe<&1, U32> <- Chan.recv(U32, slot)
        cancel_active(id, conn, events)
        return Fail{CallError{G.GStatus{4, "deadline exceeded"}, ResponseMeta.empty()}}

def timed(~A: Data, ms: U32, action: IO(Outcome(A)), slot: Chan(U32), cancelled: Chan(Unit),
  conn: Chan(H2.H2Msg), events: Chan(H2.SEv)) -> IO(Outcome(A)):
  match ms:
    case 0: action
    case delay:
      do IO<Outcome(A)>:
        r : Maybe<&1, Outcome(A)> <- IO.within(Outcome(A), delay, action)
        client_timeout(~A, r, slot, cancelled, conn, events)

def timed_meta(~A: Data, ms: U32, action: IO(ResponseOutcome(A)), slot: Chan(U32), cancelled: Chan(Unit),
  conn: Chan(H2.H2Msg), events: Chan(H2.SEv)) -> IO(ResponseOutcome(A)):
  match ms:
    case 0: action
    case delay:
      do IO<ResponseOutcome(A)>:
        r : Maybe<&1, ResponseOutcome(A)> <- IO.within(ResponseOutcome(A), delay, action)
        client_timeout_meta(~A, r, slot, cancelled, conn, events)

def exchange(~A: Data, ~B: Data, ~C: Data, ~encode: A -> Maybe<&2, List<&2, U32>>, ~decode: List<&2, U32> -> Maybe<&2, B>,
  +conn: Chan(H2.H2Msg), path: String, interact: Write<A> -> IO(Read<B>) -> IO(Outcome(C)), +ms: U32) -> IO(Outcome(C)):
  do IO<Outcome(C)>:
    +events : Chan(H2.SEv) <- Chan.new(H2.SEv, 256)
    +slot : Chan(U32) <- Chan.new(U32, 1)
    +cancelled : Chan(Unit) <- Chan.new(Unit, 1)
    start : (U32 -> IO(Outcome(C))) = sid => interact(writer(~A, ~encode, Request{sid, conn}),
      read(~B, ~decode, ready(Source{events, True{}, Nil{}}), G.GStatus{13, "invalid protobuf response"}))
    action : IO(Outcome(C)) = IO.bind(Result<&1, &1, H2.H2Msg, Unit>, Outcome(C),
      Chan.send(H2.H2Msg, conn, H2.MOpen{G.Grpc.call_headers(path, ms), False{}, events}),
      ok => opening(~C, start, conn, events, slot, cancelled, ok))
    timed(~C, ms, action, slot, cancelled, conn, events)

def exchange_open(~A: Data, ~B: Data, ~C: Data, ~encode: A -> Maybe<&2, List<&2, U32>>, ~decode: List<&2, U32> -> Maybe<&2, B>,
  +conn: Chan(H2.H2Msg), headers: List<&2, Http.Header>, interact: Write<A> -> IO(MetaRead<B>) -> IO(ResponseOutcome(C)),
  +ms: U32) -> IO(ResponseOutcome(C)):
  do IO<ResponseOutcome(C)>:
    +events : Chan(H2.SEv) <- Chan.new(H2.SEv, 256)
    +slot : Chan(U32) <- Chan.new(U32, 1)
    +cancelled : Chan(Unit) <- Chan.new(Unit, 1)
    start : (U32 -> IO(ResponseOutcome(C))) = sid => interact(writer(~A, ~encode, Request{sid, conn}),
      read_meta(~B, ~decode, ready(Source{events, True{}, Nil{}}), G.GStatus{13, "invalid protobuf response"}))
    action : IO(ResponseOutcome(C)) = IO.bind(Result<&1, &1, H2.H2Msg, Unit>, ResponseOutcome(C),
      Chan.send(H2.H2Msg, conn, H2.MOpen{headers, False{}, events}),
      ok => opening_meta(~C, start, conn, events, slot, cancelled, ok))
    timed_meta(~C, ms, action, slot, cancelled, conn, events)

def exchange_built(~A: Data, ~B: Data, ~C: Data, ~encode: A -> Maybe<&2, List<&2, U32>>, ~decode: List<&2, U32> -> Maybe<&2, B>,
  conn: Chan(H2.H2Msg), built: Result<&2, &2, G.GStatus, List<&2, Http.Header>>,
  interact: Write<A> -> IO(MetaRead<B>) -> IO(ResponseOutcome(C)), ms: U32) -> IO(ResponseOutcome(C)):
  match built:
    case Fail{st}: IO.pure(ResponseOutcome(C), Fail{CallError{st, ResponseMeta.empty()}})
    case Done{headers}: exchange_open(~A, ~B, ~C, ~encode, ~decode, conn, headers, interact, ms)

def exchange_with_options(~A: Data, ~B: Data, ~C: Data, ~encode: A -> Maybe<&2, List<&2, U32>>, ~decode: List<&2, U32> -> Maybe<&2, B>,
  conn: Chan(H2.H2Msg), path: String, interact: Write<A> -> IO(MetaRead<B>) -> IO(ResponseOutcome(C)),
  opts: CallOptions) -> IO(ResponseOutcome(C)):
  match opts:
    case CallOptions{authority, metadata, +ms}:
      exchange_built(~A, ~B, ~C, ~encode, ~decode, conn, build_call_headers(path, CallOptions{authority, metadata, ms}), interact, ms)

def unary_sent(~A: Data, sent: Result<&1, &1, H2.H2Msg, Unit>, incoming: IO(Read<A>)) -> IO(Outcome(A)):
  match sent:
    case Fail{_}: IO.pure(Outcome(A), Fail{G.GStatus{14, "connection closed"}})
    case Done{_}:
      IO.bind(Read<A>, Outcome(A), incoming,
        e => single(~A, e, G.GStatus{13, "expected one response message"}))

def unary_sent_meta(~A: Data, sent: Result<&1, &1, H2.H2Msg, Unit>, incoming: IO(MetaRead<A>)) -> IO(ResponseOutcome(A)):
  match sent:
    case Fail{_}: IO.pure(ResponseOutcome(A), Fail{CallError{G.GStatus{14, "connection closed"}, ResponseMeta.empty()}})
    case Done{_}:
      IO.bind(MetaRead<A>, ResponseOutcome(A), incoming,
        e => single_meta(~A, e, G.GStatus{13, "expected one response message"}))

def unary_call(~A: Data, ~decode: List<&2, U32> -> Maybe<&2, A>, +conn: Chan(H2.H2Msg),
  path: String, bytes: List<&2, U32>, +ms: U32) -> IO(Outcome(A)):
  do IO<Outcome(A)>:
    +events : Chan(H2.SEv) <- Chan.new(H2.SEv, 256)
    +slot : Chan(U32) <- Chan.new(U32, 1)
    +cancelled : Chan(Unit) <- Chan.new(Unit, 1)
    start : (U32 -> IO(Outcome(A))) = sid => IO.bind(Result<&1, &1, H2.H2Msg, Unit>, Outcome(A),
      Chan.send(H2.H2Msg, conn, H2.MSend{sid, Wire.CData{G.Grpc.frame(bytes), True{}}}),
      sent => unary_sent(~A, sent, read(~A, ~decode, ready(Source{events, True{}, Nil{}}), G.GStatus{13, "invalid protobuf response"})))
    action : IO(Outcome(A)) = IO.bind(Result<&1, &1, H2.H2Msg, Unit>, Outcome(A),
      Chan.send(H2.H2Msg, conn, H2.MOpen{G.Grpc.call_headers(path, ms), False{}, events}),
      ok => opening(~A, start, conn, events, slot, cancelled, ok))
    timed(~A, ms, action, slot, cancelled, conn, events)

def unary_call_open(~A: Data, ~decode: List<&2, U32> -> Maybe<&2, A>, +conn: Chan(H2.H2Msg),
  headers: List<&2, Http.Header>, bytes: List<&2, U32>, +ms: U32) -> IO(ResponseOutcome(A)):
  do IO<ResponseOutcome(A)>:
    +events : Chan(H2.SEv) <- Chan.new(H2.SEv, 256)
    +slot : Chan(U32) <- Chan.new(U32, 1)
    +cancelled : Chan(Unit) <- Chan.new(Unit, 1)
    start : (U32 -> IO(ResponseOutcome(A))) = sid => IO.bind(Result<&1, &1, H2.H2Msg, Unit>, ResponseOutcome(A),
      Chan.send(H2.H2Msg, conn, H2.MSend{sid, Wire.CData{G.Grpc.frame(bytes), True{}}}),
      sent => unary_sent_meta(~A, sent, read_meta(~A, ~decode, ready(Source{events, True{}, Nil{}}), G.GStatus{13, "invalid protobuf response"})))
    action : IO(ResponseOutcome(A)) = IO.bind(Result<&1, &1, H2.H2Msg, Unit>, ResponseOutcome(A),
      Chan.send(H2.H2Msg, conn, H2.MOpen{headers, False{}, events}),
      ok => opening_meta(~A, start, conn, events, slot, cancelled, ok))
    timed_meta(~A, ms, action, slot, cancelled, conn, events)

def client_unary(~A: Data, ~decode: List<&2, U32> -> Maybe<&2, A>, conn: Chan(H2.H2Msg),
  path: String, request: Maybe<&2, List<&2, U32>>, ms: U32) -> IO(Result<&2, &2, G.GStatus, A>):
  match request:
    case None{}: IO.pure(Result<&2, &2, G.GStatus, A>, Fail{G.GStatus{G.Grpc.invalid_argument(), "invalid protobuf request"}})
    case Some{bytes}: unary_call(~A, ~decode, conn, path, bytes, ms)

def client_unary_built(~A: Data, ~decode: List<&2, U32> -> Maybe<&2, A>, conn: Chan(H2.H2Msg),
  built: Result<&2, &2, G.GStatus, List<&2, Http.Header>>, bytes: List<&2, U32>, ms: U32) -> IO(ResponseOutcome(A)):
  match built:
    case Fail{st}: IO.pure(ResponseOutcome(A), Fail{CallError{st, ResponseMeta.empty()}})
    case Done{headers}: unary_call_open(~A, ~decode, conn, headers, bytes, ms)

def client_unary_with_options(~A: Data, ~decode: List<&2, U32> -> Maybe<&2, A>, conn: Chan(H2.H2Msg),
  path: String, request: Maybe<&2, List<&2, U32>>, opts: CallOptions) -> IO(ResponseOutcome(A)):
  match request opts:
    case None{} _:
      IO.pure(ResponseOutcome(A), Fail{CallError{G.GStatus{G.Grpc.invalid_argument(), "invalid protobuf request"}, ResponseMeta.empty()}})
    case Some{bytes} CallOptions{authority, metadata, +ms}:
      client_unary_built(~A, ~decode, conn, build_call_headers(path, CallOptions{authority, metadata, ms}), bytes, ms)

type Call is Data:
  Call{path: String, context: Context, input: Cursor, sink: Rpc.GSink}

type Deadline is Data:
  NoDeadline{}
  Expired{}
  Limit{ms: U32}

def deadline_ms(parsed: Maybe<&2, U32>) -> Deadline:
  match parsed:
    case None{}: NoDeadline{}
    case Some{0}: Expired{}
    case Some{ms}: Limit{ms}

def parse_deadline(header: Maybe<&2, String>) -> Deadline:
  match header:
    case None{}: NoDeadline{}
    case Some{s}: deadline_ms(G.Grpc.timeout(s))

def deadline_finish(+sid: U32, +conn: Chan(H2.H2Msg), started: Bool, ended: Bool, timed_out: Maybe<&1, Bool>) -> IO(Unit):
  match ended timed_out:
    case False{} Some{True{}}:
      Rpc.Grpc.finish(Rpc.GSink{sid, conn, started}, G.GStatus{G.Grpc.deadline_exceeded(), "deadline exceeded"})
    case _ _: IO.pure(Unit, Unit{})

def proxy_started(started: Bool, msg: H2.H2Msg) -> Bool:
  match msg:
    case H2.MSend{_, Wire.CHead{_, _}}: True{}
    case _: started

def proxy_ended(ended: Bool, msg: H2.H2Msg) -> Bool:
  match msg:
    case H2.MSend{_, Wire.CHead{_, fin}}: ended || fin
    case H2.MSend{_, Wire.CData{_, fin}}: ended || fin
    case H2.MReset{_, _}: True{}
    case _: ended

def deadline_proxy(fuel: Nat, msg: Maybe<&1, H2.H2Msg>, +sid: U32, +started: Bool, +ended: Bool,
  +proxy: Chan(H2.H2Msg), +conn: Chan(H2.H2Msg), done_ch: Chan(Bool)) -> IO(Unit):
  match fuel msg:
    case 0n _: IO.pure(Unit, Unit{})
    case _ None{}:
      do IO<Unit>:
        timed_out : Maybe<&1, Bool> <- Chan.recv(Bool, done_ch)
        deadline_finish(sid, conn, started, ended, timed_out)
    case 1n+f Some{+m}:
      next_started = proxy_started(started, m)
      next_ended = proxy_ended(ended, m)
      do IO<Unit>:
        r : Result<&1, &1, H2.H2Msg, Unit> <- Chan.send(H2.H2Msg, conn, m)
        next : Maybe<&1, H2.H2Msg> <- Chan.recv(H2.H2Msg, proxy)
        deadline_proxy(f, next, sid, next_started, next_ended, proxy, conn, done_ch)

def start_deadline_proxy(sid: U32, +proxy: Chan(H2.H2Msg), conn: Chan(H2.H2Msg), done_ch: Chan(Bool)) -> IO(Unit):
  do IO<Unit>:
    first : Maybe<&1, H2.H2Msg> <- Chan.recv(H2.H2Msg, proxy)
    deadline_proxy(H2.H2io.fuel(), first, sid, False{}, False{}, proxy, conn, done_ch)

def is_timed_out(r: Maybe<&1, Unit>) -> Bool:
  match r:
    case None{}: True{}
    case Some{_}: False{}

def run_call(deadline: Deadline, dispatch: Call -> IO(Unit), hs: List<&2, Http.Header>,
  path: String, input: Cursor, +sid: U32, +conn: Chan(H2.H2Msg)) -> IO(Unit):
  match deadline:
    case Expired{}:
      Rpc.Grpc.finish(Rpc.GSink{sid, conn, False{}}, G.GStatus{G.Grpc.deadline_exceeded(), "deadline exceeded"})
    case NoDeadline{}:
      dispatch(Call{path, Context{hs, 0}, input, Rpc.GSink{sid, conn, False{}}})
    case Limit{+delay}:
      do IO<Unit>:
        +proxy : Chan(H2.H2Msg) <- Chan.new(H2.H2Msg, 64)
        +done_ch : Chan(Bool) <- Chan.new(Bool, 1)
        fwd : Chan(Unit) <- IO.fork(Unit, start_deadline_proxy(sid, proxy, conn, done_ch))
        r : Maybe<&1, Unit> <- IO.within(Unit, delay,
          dispatch(Call{path, Context{hs, delay}, input, Rpc.GSink{sid, proxy, False{}}}))
        sent : Result<&1, &1, Bool, Unit> <- Chan.send(Bool, done_ch, is_timed_out(r))
        Chan.close(H2.H2Msg, proxy)
        IO.join(Unit, fwd)

def start_call(dispatch: Call -> IO(Unit), +hs: List<&2, Http.Header>, ended: Bool, +events: Chan(H2.SEv),
  +sid: U32, +conn: Chan(H2.H2Msg), valid: Bool) -> IO(Unit):
  match valid:
    case False{}: Rpc.Grpc.put(conn, sid, Wire.CHead{[Http.Header{":status", "415"}], True{}})
    case True{}:
      deadline = parse_deadline(G.Grpc.hdr(hs, "grpc-timeout"))
      path = Maybe.default(&2, String, G.Grpc.hdr(hs, ":path"), "")
      input : Cursor = ready(after_data(events, False{}, Nil{}, ended))
      run_call(deadline, dispatch, hs, path, input, sid, conn)

def accepted(dispatch: Call -> IO(Unit), e: Maybe<&1, H2.SEv>, +events: Chan(H2.SEv), sid: U32, conn: Chan(H2.H2Msg)) -> IO(Unit):
  match e:
    case Some{H2.SGot{Wire.EvHeaders{_, +hs, ended}}}: start_call(dispatch, hs, ended, events, sid, conn, G.Grpc.is_call(hs))
    case _: IO.pure(Unit, Unit{})

def attend(dispatch: Call -> IO(Unit), req: H2.H2Req) -> IO(Unit):
  match req:
    case H2.H2Req{sid, +events, conn}:
      do IO<Unit>:
        e : Maybe<&1, H2.SEv> <- Chan.recv(H2.SEv, events)
        accepted(dispatch, e, events, sid, conn)
        Chan.close(H2.SEv, events)

def intake(~dispatch: Call -> IO(Unit), fuel: Nat, req: Maybe<&1, H2.H2Req>, +requests: Chan(H2.H2Req)) -> IO(Unit):
  match fuel req:
    case 0n _: IO.pure(Unit, Unit{})
    case _ None{}: IO.pure(Unit, Unit{})
    case 1n+f Some{r}:
      do IO<Unit>:
        IO.spawn(Unit, attend(dispatch, r))
        next : Maybe<&1, H2.H2Req> <- Chan.recv(H2.H2Req, requests)
        intake(~dispatch, f, next, requests)

def serve(~dispatch: Call -> IO(Unit), listener: Listener) -> IO(Unit):
  do IO<Unit>:
    +requests : Chan(H2.H2Req) <- Chan.new(H2.H2Req, 256)
    IO.spawn(Unit, IO.bind(Maybe<&1, H2.H2Req>, Unit, Chan.recv(H2.H2Req, requests),
      r => intake(~dispatch, H2.H2io.fuel(), r, requests)))
    H2.H2io.serve(listener, requests)

def unary_result(~A: Data, ~encode: A -> Maybe<&2, List<&2, U32>>, answer: Outcome(A), k: Rpc.GSink) -> IO(Unit):
  Rpc.Grpc.reply(k, Result.bind(&2, &2, G.GStatus, A, List<&2, U32>, answer, x => encoded(encode(x))))

def unary_result_meta(~A: Data, ~encode: A -> Maybe<&2, List<&2, U32>>, reply: ServerReply<A>, k: Rpc.GSink) -> IO(Unit):
  match reply:
    case ServerReply{answer, ResponseMeta{headers, trailers}}:
      reply_with_meta(k, headers, Result.bind(&2, &2, G.GStatus, A, List<&2, U32>, answer, x => encoded(encode(x))), trailers)

def apply_single(~A: Data, result: Outcome(A), handle: A -> IO(Unit), k: Rpc.GSink) -> IO(Unit):
  match result:
    case Fail{st}: Rpc.Grpc.finish(k, st)
    case Done{x}: handle(x)

def one_request(~A: Data, incoming: IO(Read<A>), handle: A -> IO(Unit), k: Rpc.GSink) -> IO(Unit):
  do IO<Unit>:
    e : Read<A> <- incoming
    r : Outcome(A) <- single(~A, e, G.GStatus{3, "expected one request message"})
    apply_single(~A, r, handle, k)
