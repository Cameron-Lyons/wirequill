# Wirequill async HTTP/2 connection engine over h2c (TCP / Unix sockets) and h2s (OpenSSL TLS ALPN "h2" + mTLS).
# Adapted from bend-kube-runtime (MIT License, Copyright (c) 2026 Hung-Han (Henry) Chen),
# extended with TLS full-duplex transport, PING/ACK correlation, graceful GOAWAY draining,
# managed server shutdown, and tail-recursive large-payload collection.
import Base
import ./hpack.bend as Hp
import ./h2_wire.bend as T
import ./transport.bend as Tr

type SEv is Data:
  SOpened{sid: U32}
  SGot{ev: T.H2Ev}
  SGone{why: String}

type H2Msg is Data:
  MIn{bs: List<&2, U32>}
  MEof{}
  MOpen{hs: List<&2, Hp.Header>, end: Bool, back: Chan(SEv)}
  MSend{sid: U32, ch: T.Chunk}
  MReset{sid: U32, code: U32}
  MPing{data: List<&2, U32>, back: Chan(Result<&2, &2, String, Unit>)}
  MDrain{}
  MClose{}

type H2Req is Data:
  H2Req{sid: U32, evs: Chan(SEv), conn: Chan(H2Msg)}

type Route is Data:
  Route{sid: U32, ch: Chan(SEv)}

type PingWait is Data:
  PingWait{data: List<&2, U32>, back: Chan(Result<&2, &2, String, Unit>)}

type TlsServerSpec is Data:
  TlsServerSpec{cert_pem: String, key_pem: String, client_ca_pem: String, require_client_cert: Bool}

type ConnEvent is Data:
  ConnAdd{id: U32, inbox: Chan(H2Msg)}
  ConnDone{id: U32}
  ConnDrain{reply: Chan(Unit)}
  ConnForceClose{}

type ConnHook is Data:
  ConnHook{tracker: Chan(ConnEvent), id: U32}

type ServerCtrl is Data:
  ServerCtrl{stop_accept: Chan(Unit), accept_done: Chan(Unit), tracker: Chan(ConnEvent)}

def H2io.fuel() -> Nat:
  4294967295n

# Plain socket (h2c) reader & writer
# ----------------------------------

type REv is Type:
  RGot{s: Socket, r: Result<&1, &1, U32 & String, Maybe<&1, List<&2, U32>>>}
  RSent{s: Socket, sent: Result<&1, &1, H2Msg, Unit>}

def REv.of(p: Socket & Result<&1, &1, U32 & String, Maybe<&1, List<&2, U32>>>) -> REv:
  match p:
    case (s, r): RGot{s, r}

def H2io.reader(outer: Nat, fuel: Nat, ev: REv, +inbox: Chan(H2Msg)) -> IO(Unit):
  match outer fuel ev:
    case 0n 0n RGot{s, _}: Socket.close(s)
    case 0n 0n RSent{s, _}: Socket.close(s)
    case 1n+o 0n e: H2io.reader(o, H2io.fuel(), e, inbox)
    case o 1n+f RGot{s, Done{Some{bs}}}:
      do IO<Unit>:
        sent : Result<&1, &1, H2Msg, Unit> <- Chan.send(H2Msg, inbox, MIn{bs})
        H2io.reader(o, f, RSent{s, sent}, inbox)
    case o 1n+f RGot{s, _}:
      do IO<Unit>:
        sent : Result<&1, &1, H2Msg, Unit> <- Chan.send(H2Msg, inbox, MEof{})
        Socket.close(s)
    case o 1n+f RSent{s, Fail{_}}: Socket.close(s)
    case o 1n+f RSent{s, Done{_}}:
      do IO<Unit>:
        p : Socket & Result<&1, &1, U32 & String, Maybe<&1, List<&2, U32>>> <- TCP.recv_bytes(s, 65536)
        H2io.reader(o, f, REv.of(p), inbox)

def H2io.read(s: Socket, +inbox: Chan(H2Msg)) -> IO(Unit):
  do IO<Unit>:
    p : Socket & Result<&1, &1, U32 & String, Maybe<&1, List<&2, U32>>> <- TCP.recv_bytes(s, 65536)
    H2io.reader(H2io.fuel(), H2io.fuel(), REv.of(p), inbox)

type WEv is Type:
  WGot{s: Socket, m: Maybe<&1, List<&2, U32>>}
  WSent{s: Socket, r: Result<&1, &1, (U32 & String) & List<&2, U32>, Unit>}

def WEv.sent(p: Socket & Result<&1, &1, (U32 & String) & List<&2, U32>, Unit>) -> WEv:
  match p:
    case (s, r): WSent{s, r}

def H2io.hang_up(s: Socket) -> IO(Unit):
  do IO<Unit>:
    s2 : Socket <- Tr.Transport.shutdown(s)
    Socket.close(s2)

def H2io.writer(outer: Nat, fuel: Nat, ev: WEv, +wr: Chan(List<&2, U32>)) -> IO(Unit):
  match outer fuel ev:
    case 0n 0n WGot{s, _}: H2io.hang_up(s)
    case 0n 0n WSent{s, _}: H2io.hang_up(s)
    case 1n+o 0n e: H2io.writer(o, H2io.fuel(), e, wr)
    case o 1n+f WGot{s, None{}}: H2io.hang_up(s)
    case o 1n+f WGot{s, Some{bs}}:
      do IO<Unit>:
        p : Socket & Result<&1, &1, (U32 & String) & List<&2, U32>, Unit> <- TCP.send_bytes(s, bs)
        H2io.writer(o, f, WEv.sent(p), wr)
    case o 1n+f WSent{s, Done{_}}:
      do IO<Unit>:
        m : Maybe<&1, List<&2, U32>> <- Chan.recv(List<&2, U32>, wr)
        H2io.writer(o, f, WGot{s, m}, wr)
    case o 1n+f WSent{s, Fail{_}}:
      do IO<Unit>:
        Chan.close(List<&2, U32>, wr)
        H2io.hang_up(s)

def H2io.write(s: Socket, +wr: Chan(List<&2, U32>)) -> IO(Unit):
  do IO<Unit>:
    m : Maybe<&1, List<&2, U32>> <- Chan.recv(List<&2, U32>, wr)
    H2io.writer(H2io.fuel(), H2io.fuel(), WGot{s, m}, wr)

# TLS (h2s) reader & writer
# -------------------------

type TREv is Type:
  TRGot{r: Result<&1, &1, U32 & String, Maybe<&1, List<&2, U32>>>}
  TRSent{sent: Result<&1, &1, H2Msg, Unit>}

def H2io.tls_reader(outer: Nat, fuel: Nat, +tid: U32, ev: TREv, +inbox: Chan(H2Msg)) -> IO(Unit):
  match outer fuel ev:
    case 0n 0n _: Tr.Transport.tls_release(tid)
    case 1n+o 0n e: H2io.tls_reader(o, H2io.fuel(), tid, e, inbox)
    case o 1n+f TRGot{Done{Some{bs}}}:
      do IO<Unit>:
        sent : Result<&1, &1, H2Msg, Unit> <- Chan.send(H2Msg, inbox, MIn{bs})
        H2io.tls_reader(o, f, tid, TRSent{sent}, inbox)
    case o 1n+f TRGot{_}:
      do IO<Unit>:
        sent : Result<&1, &1, H2Msg, Unit> <- Chan.send(H2Msg, inbox, MEof{})
        Tr.Transport.tls_release(tid)
    case o 1n+f TRSent{Fail{_}}: Tr.Transport.tls_release(tid)
    case o 1n+f TRSent{Done{_}}:
      do IO<Unit>:
        next : Result<&1, &1, U32 & String, Maybe<&1, List<&2, U32>>> <- Tr.Transport.tls_recv(tid, 65536)
        H2io.tls_reader(o, f, tid, TRGot{next}, inbox)

def H2io.tls_read(+tid: U32, +inbox: Chan(H2Msg)) -> IO(Unit):
  do IO<Unit>:
    r : Result<&1, &1, U32 & String, Maybe<&1, List<&2, U32>>> <- Tr.Transport.tls_recv(tid, 65536)
    H2io.tls_reader(H2io.fuel(), H2io.fuel(), tid, TRGot{r}, inbox)

def H2io.tls_hang_up(+tid: U32) -> IO(Unit):
  do IO<Unit>:
    Tr.Transport.tls_shutdown(tid)
    Tr.Transport.tls_release(tid)

type TWEv is Type:
  TWGot{m: Maybe<&1, List<&2, U32>>}
  TWSent{r: Result<&1, &1, U32 & String, Unit>}

def H2io.tls_writer(outer: Nat, fuel: Nat, +tid: U32, ev: TWEv, +wr: Chan(List<&2, U32>)) -> IO(Unit):
  match outer fuel ev:
    case 0n 0n _: H2io.tls_hang_up(tid)
    case 1n+o 0n e: H2io.tls_writer(o, H2io.fuel(), tid, e, wr)
    case o 1n+f TWGot{None{}}: H2io.tls_hang_up(tid)
    case o 1n+f TWGot{Some{bs}}:
      do IO<Unit>:
        res : Result<&1, &1, U32 & String, Unit> <- Tr.Transport.tls_send(tid, bs)
        H2io.tls_writer(o, f, tid, TWSent{res}, wr)
    case o 1n+f TWSent{Done{_}}:
      do IO<Unit>:
        m : Maybe<&1, List<&2, U32>> <- Chan.recv(List<&2, U32>, wr)
        H2io.tls_writer(o, f, tid, TWGot{m}, wr)
    case o 1n+f TWSent{Fail{_}}:
      do IO<Unit>:
        Chan.close(List<&2, U32>, wr)
        H2io.tls_hang_up(tid)

def H2io.tls_write(+tid: U32, +wr: Chan(List<&2, U32>)) -> IO(Unit):
  do IO<Unit>:
    m : Maybe<&1, List<&2, U32>> <- Chan.recv(List<&2, U32>, wr)
    H2io.tls_writer(H2io.fuel(), H2io.fuel(), tid, TWGot{m}, wr)

# Ping correlation helpers
# ------------------------

def H2io.bytes_eq(a: List<&2, U32>, b: List<&2, U32>) -> Bool:
  match a b:
    case Nil{} Nil{}: True{}
    case Con{x, tx} Con{y, ty}: U32.is_eq(x, y) && H2io.bytes_eq(tx, ty)
    case _ _: False{}

def H2io.reply_ping(+ch: Chan(Result<&2, &2, String, Unit>), res: Result<&2, &2, String, Unit>) -> IO(Unit):
  do IO<Unit>:
    sent : Result<&1, &1, Result<&2, &2, String, Unit>, Unit> <- Chan.send(Result<&2, &2, String, Unit>, ch, res)
    return Unit{}

def H2io.fail_pings(ps: List<&2, PingWait>, +why: String) -> IO(Unit):
  match ps:
    case Nil{}: IO.pure(Unit, Unit{})
    case Con{PingWait{_, ch}, t}:
      do IO<Unit>:
        H2io.reply_ping(ch, Fail{why})
        H2io.fail_pings(t, why)

def H2io.resolve_ping_pick(hit: Bool, p: PingWait, rest: List<&2, PingWait>,
  rec: IO(List<&2, PingWait>)) -> IO(List<&2, PingWait>):
  match hit p:
    case True{} PingWait{_, ch}:
      do IO<List<&2, PingWait>>:
        H2io.reply_ping(ch, Done{Unit{}})
        return rest
    case False{} item:
      do IO<List<&2, PingWait>>:
        kept : List<&2, PingWait> <- rec
        return Con{item, kept}

def H2io.resolve_ping(ps: List<&2, PingWait>, +target: List<&2, U32>) -> IO(List<&2, PingWait>):
  match ps:
    case Nil{}: IO.pure(List<&2, PingWait>, Nil{})
    case Con{PingWait{+d, ch}, +t}:
      H2io.resolve_ping_pick(H2io.bytes_eq(d, target), PingWait{d, ch}, t, H2io.resolve_ping(t, target))

# Connection manager
# ------------------

type Applied is Data:
  Applied{c: T.H2, routes: List<&2, Route>, pings: List<&2, PingWait>, closing: Bool}

type Delivered is Data:
  Delivered{routes: List<&2, Route>, pings: List<&2, PingWait>}

def H2io.route.pick(+ch: Chan(SEv), rest: Maybe<&2, Chan(SEv)>, hit: Bool) -> Maybe<&2, Chan(SEv)>:
  match hit:
    case True{}: Some{ch}
    case False{}: rest

def H2io.route(rs: List<&2, Route>, +sid: U32) -> Maybe<&2, Chan(SEv)>:
  match rs:
    case Nil{}: None{}
    case Con{Route{+id, +ch}, t}:
      H2io.route.pick(ch, H2io.route(t, sid), U32.is_eq(id, sid))

def H2io.unroute.pick(r: Route, rest: List<&2, Route>, hit: Bool) -> List<&2, Route>:
  match hit:
    case True{}: rest
    case False{}: Con{r, rest}

def H2io.unroute(rs: List<&2, Route>, +sid: U32) -> List<&2, Route>:
  match rs:
    case Nil{}: Nil{}
    case Con{Route{+id, ch}, t}:
      H2io.unroute.pick(Route{id, ch}, H2io.unroute(t, sid), U32.is_eq(id, sid))

def H2io.tell(+ch: Chan(SEv), e: SEv) -> IO(Unit):
  do IO<Unit>:
    r : Result<&1, &1, SEv, Unit> <- Chan.send(SEv, ch, e)
    return Unit{}

def H2io.tell_all(rs: List<&2, Route>, +e: SEv) -> IO(Unit):
  match rs:
    case Nil{}: IO.pure(Unit, Unit{})
    case Con{Route{_, ch}, t}:
      do IO<Unit>:
        H2io.tell(ch, e)
        H2io.tell_all(t, e)

def H2io.keep(rs: List<&2, Route>, +sid: U32, done: Bool) -> List<&2, Route>:
  match done:
    case True{}: H2io.unroute(rs, sid)
    case False{}: rs

def H2io.accept(q: Maybe<&2, Chan(H2Req)>, +sid: U32, e: SEv, done: Bool, rs: List<&2, Route>,
  +inbox: Chan(H2Msg)) -> IO(List<&2, Route>):
  match q:
    case None{}: IO.pure(List<&2, Route>, rs)
    case Some{+reqs}:
      do IO<List<&2, Route>>:
        +ch : Chan(SEv) <- Chan.new(SEv, 256)
        r : Result<&1, &1, H2Req, Unit> <- Chan.send(H2Req, reqs, H2Req{sid, ch, inbox})
        H2io.tell(ch, e)
        return H2io.keep(Con{Route{sid, ch}, rs}, sid, done)

def H2io.to(m: Maybe<&2, Chan(SEv)>, +sid: U32, e: SEv, +done: Bool, rs: List<&2, Route>, +inbox: Chan(H2Msg),
  q: Maybe<&2, Chan(H2Req)>, fresh: Bool) -> IO(List<&2, Route>):
  match m fresh:
    case Some{ch} _:
      do IO<List<&2, Route>>:
        H2io.tell(ch, e)
        return H2io.keep(rs, sid, done)
    case None{} True{}: H2io.accept(q, sid, e, done, rs, inbox)
    case None{} False{}: IO.pure(List<&2, Route>, rs)

def H2io.deliver1(e: T.H2Ev, d: Delivered, +inbox: Chan(H2Msg),
  q: Maybe<&2, Chan(H2Req)>) -> IO(Delivered):
  match e d:
    case T.EvHeaders{+sid, hs, +end} Delivered{+rs, ps}:
      do IO<Delivered>:
        rs2 : List<&2, Route> <- H2io.to(H2io.route(rs, sid), sid, SGot{T.EvHeaders{sid, hs, end}}, end, rs, inbox, q, True{})
        return Delivered{rs2, ps}
    case T.EvData{+sid, bs, +end} Delivered{+rs, ps}:
      do IO<Delivered>:
        rs2 : List<&2, Route> <- H2io.to(H2io.route(rs, sid), sid, SGot{T.EvData{sid, bs, end}}, end, rs, inbox, q, False{})
        return Delivered{rs2, ps}
    case T.EvRst{+sid, code} Delivered{+rs, ps}:
      do IO<Delivered>:
        rs2 : List<&2, Route> <- H2io.to(H2io.route(rs, sid), sid, SGot{T.EvRst{sid, code}}, True{}, rs, inbox, q, False{})
        return Delivered{rs2, ps}
    case T.EvGoaway{last, code} Delivered{+rs, ps}:
      do IO<Delivered>:
        H2io.tell_all(rs, SGot{T.EvGoaway{last, code}})
        return Delivered{rs, ps}
    case T.EvPingAck{data} Delivered{rs, ps}:
      do IO<Delivered>:
        ps2 : List<&2, PingWait> <- H2io.resolve_ping(ps, data)
        return Delivered{rs, ps2}
    case T.EvFatal{_, +why} Delivered{rs, ps}:
      do IO<Delivered>:
        H2io.tell_all(rs, SGone{why})
        H2io.fail_pings(ps, why)
        return Delivered{Nil{}, Nil{}}

def H2io.deliver(evs: List<&2, T.H2Ev>, d: Delivered, +inbox: Chan(H2Msg),
  +q: Maybe<&2, Chan(H2Req)>) -> IO(Delivered):
  match evs:
    case Nil{}: IO.pure(Delivered, d)
    case Con{e, t}:
      IO.bind(Delivered, Delivered, H2io.deliver1(e, d, inbox, q), d2 => H2io.deliver(t, d2, inbox, q))

def H2io.send_out(bs: List<&2, U32>, +wr: Chan(List<&2, U32>), empty: Bool) -> IO(Unit):
  match empty:
    case True{}: IO.pure(Unit, Unit{})
    case False{}:
      do IO<Unit>:
        r : Result<&1, &1, List<&2, U32>, Unit> <- Chan.send(List<&2, U32>, wr, bs)
        return Unit{}

def H2io.start_close(+wr: Chan(List<&2, U32>), now: Bool) -> IO(Unit):
  match now:
    case True{}: Chan.close(List<&2, U32>, wr)
    case False{}: IO.pure(Unit, Unit{})

def H2io.applied_of(c: T.H2, d: Delivered, cl: Bool) -> Applied:
  match d:
    case Delivered{rs2, ps2}: Applied{c, rs2, ps2, cl}

def H2io.flush.go(t: T.H2Take, rs: List<&2, Route>, ps: List<&2, PingWait>, +cl: Bool,
  +wr: Chan(List<&2, U32>), +inbox: Chan(H2Msg), +q: Maybe<&2, Chan(H2Req)>) -> IO(Applied):
  match t:
    case T.H2Take{+c, +bs, evs}:
      do IO<Applied>:
        H2io.send_out(bs, wr, List.is_empty(&2, U32, bs))
        d : Delivered <- H2io.deliver(evs, Delivered{rs, ps}, inbox, q)
        H2io.start_close(wr, T.H2.over(c) && Bool.not(cl))
        return H2io.applied_of(c, d, cl || T.H2.over(c))

def H2io.flush(a: Applied, +wr: Chan(List<&2, U32>), +inbox: Chan(H2Msg), +q: Maybe<&2, Chan(H2Req)>) -> IO(Applied):
  match a:
    case Applied{c, rs, ps, cl}: H2io.flush.go(T.H2.take(c), rs, ps, cl, wr, inbox, q)

def H2io.opened.go(c: T.H2, +sid: U32, rs: List<&2, Route>, ps: List<&2, PingWait>, cl: Bool,
  +back: Chan(SEv), none: Bool) -> IO(Applied):
  match none:
    case True{}:
      do IO<Applied>:
        H2io.tell(back, SGone{"the connection takes no new streams"})
        return Applied{c, rs, ps, cl}
    case False{}:
      do IO<Applied>:
        H2io.tell(back, SOpened{sid})
        return Applied{c, Con{Route{sid, back}, rs}, ps, cl}

def H2io.opened(o: T.H2Opened, rs: List<&2, Route>, ps: List<&2, PingWait>, cl: Bool, +back: Chan(SEv)) -> IO(Applied):
  match o:
    case T.H2Opened{c, +sid}: H2io.opened.go(c, sid, rs, ps, cl, back, U32.is_zero(sid))

def H2io.apply_ping(+c: T.H2, rs: List<&2, Route>, ps: List<&2, PingWait>, cl: Bool,
  +data: List<&2, U32>, +back: Chan(Result<&2, &2, String, Unit>), dead: Bool) -> IO(Applied):
  match dead:
    case True{}:
      do IO<Applied>:
        H2io.reply_ping(back, Fail{"connection closed"})
        return Applied{c, rs, ps, cl}
    case False{}:
      +p8 = T.H2.pad8(8n, data)
      IO.pure(Applied, Applied{T.H2.ping(c, p8), rs, Con{PingWait{p8, back}, ps}, cl})

def H2io.apply(+c: T.H2, rs: List<&2, Route>, ps: List<&2, PingWait>, cl: Bool, m: H2Msg) -> IO(Applied):
  match m:
    case MIn{bs}: IO.pure(Applied, Applied{T.H2.feed(c, bs), rs, ps, cl})
    case MEof{}: IO.pure(Applied, Applied{c, rs, ps, cl})
    case MOpen{hs, end, back}: H2io.opened(T.H2.open(c, hs, end), rs, ps, cl, back)
    case MSend{sid, ch}: IO.pure(Applied, Applied{T.H2.send(c, sid, ch), rs, ps, cl})
    case MReset{+sid, code}: IO.pure(Applied, Applied{T.H2.reset(c, sid, code), H2io.unroute(rs, sid), ps, cl})
    case MPing{data, back}: H2io.apply_ping(c, rs, ps, cl, data, back, T.H2.over(c))
    case MDrain{}: IO.pure(Applied, Applied{T.H2.drain_close(c, T.H2.no_error()), rs, ps, cl})
    case MClose{}: IO.pure(Applied, Applied{T.H2.close(c, T.H2.no_error()), rs, ps, cl})

type MEv is Type:
  MEv{a: Applied, m: Maybe<&1, H2Msg>}
  MFlushed{a: Applied, over: Bool}

def MEv.of(a: Applied, m: Maybe<&1, H2Msg>) -> MEv:
  MEv{a, m}

def H2io.applied_over(b: Applied) -> Bool:
  match b:
    case Applied{c, _, _, _}: T.H2.over(c)

def H2io.notify_hook(hook: Maybe<&2, ConnHook>) -> IO(Unit):
  match hook:
    case None{}: IO.pure(Unit, Unit{})
    case Some{ConnHook{tracker, id}}:
      do IO<Unit>:
        sent : Result<&1, &1, ConnEvent, Unit> <- Chan.send(ConnEvent, tracker, ConnDone{id})
        return Unit{}

def H2io.end(rs: List<&2, Route>, ps: List<&2, PingWait>, +wr: Chan(List<&2, U32>), +inbox: Chan(H2Msg),
  cl: Bool, hook: Maybe<&2, ConnHook>) -> IO(Unit):
  do IO<Unit>:
    H2io.tell_all(rs, SGone{"the connection ended"})
    H2io.fail_pings(ps, "the connection ended")
    H2io.start_close(wr, Bool.not(cl))
    Chan.close(H2Msg, inbox)
    H2io.notify_hook(hook)

def H2io.mgr(outer: Nat, fuel: Nat, ev: MEv, +inbox: Chan(H2Msg), +wr: Chan(List<&2, U32>),
  +q: Maybe<&2, Chan(H2Req)>, +hook: Maybe<&2, ConnHook>) -> IO(Unit):
  match outer fuel ev:
    case 0n 0n MEv{Applied{_, rs, ps, cl}, _}: H2io.end(rs, ps, wr, inbox, cl, hook)
    case 0n 0n MFlushed{Applied{_, rs, ps, cl}, _}: H2io.end(rs, ps, wr, inbox, cl, hook)
    case 1n+o 0n e: H2io.mgr(o, H2io.fuel(), e, inbox, wr, q, hook)
    case o 1n+f MEv{Applied{_, rs, ps, cl}, None{}}: H2io.end(rs, ps, wr, inbox, cl, hook)
    case o 1n+f MEv{Applied{_, rs, ps, cl}, Some{MEof{}}}: H2io.end(rs, ps, wr, inbox, cl, hook)
    case o 1n+f MFlushed{Applied{_, rs, ps, cl}, True{}}: H2io.end(rs, ps, wr, inbox, cl, hook)
    case o 1n+f MFlushed{Applied{c, rs, ps, cl}, False{}}:
      do IO<Unit>:
        m : Maybe<&1, H2Msg> <- Chan.recv(H2Msg, inbox)
        H2io.mgr(o, f, MEv.of(Applied{c, rs, ps, cl}, m), inbox, wr, q, hook)
    case o 1n+f MEv{Applied{c, rs, ps, cl}, Some{msg}}:
      do IO<Unit>:
        a : Applied <- H2io.apply(c, rs, ps, cl, msg)
        +b : Applied <- H2io.flush(a, wr, inbox, q)
        H2io.mgr(o, f, MFlushed{b, H2io.applied_over(b)}, inbox, wr, q, hook)

def H2io.split(p: Socket & Result<&1, &1, U32 & String, Socket>, cfg: T.H2Cfg, +q: Maybe<&2, Chan(H2Req)>,
  +inbox: Chan(H2Msg), +wr: Chan(List<&2, U32>), hook: Maybe<&2, ConnHook>) -> IO(Unit):
  match p:
    case (s, Done{s2}):
      do IO<Unit>:
        IO.spawn(Unit, H2io.read(s, inbox))
        IO.spawn(Unit, H2io.write(s2, wr))
        IO.spawn(Unit, H2io.mgr(H2io.fuel(), H2io.fuel(),
          MEv{Applied{T.H2.new(cfg), Nil{}, Nil{}, False{}}, Some{MIn{Nil{}}}},
          inbox, wr, q, hook))
    case (s, Fail{_}):
      do IO<Unit>:
        Socket.close(s)
        Chan.close(H2Msg, inbox)
        H2io.notify_hook(hook)

def H2io.conn_hooked(s: Socket, cfg: T.H2Cfg, +q: Maybe<&2, Chan(H2Req)>, hook: Maybe<&2, ConnHook>) -> IO(Chan(H2Msg)):
  do IO<Chan(H2Msg)>:
    +inbox : Chan(H2Msg) <- Chan.new(H2Msg, 1024)
    wr : Chan(List<&2, U32>) <- Chan.new(List<&2, U32>, 1024)
    p : Socket & Result<&1, &1, U32 & String, Socket> <- Tr.Transport.dup(s)
    H2io.split(p, cfg, q, inbox, wr, hook)
    return inbox

def H2io.conn(s: Socket, cfg: T.H2Cfg, +q: Maybe<&2, Chan(H2Req)>) -> IO(Chan(H2Msg)):
  H2io.conn_hooked(s, cfg, q, None{})

def H2io.tls_split(+tid: U32, dup_res: Result<&1, &1, U32 & String, U32>, cfg: T.H2Cfg,
  +q: Maybe<&2, Chan(H2Req)>, +inbox: Chan(H2Msg), +wr: Chan(List<&2, U32>), hook: Maybe<&2, ConnHook>) -> IO(Unit):
  match dup_res:
    case Done{tid2}:
      do IO<Unit>:
        IO.spawn(Unit, H2io.tls_read(tid, inbox))
        IO.spawn(Unit, H2io.tls_write(tid2, wr))
        IO.spawn(Unit, H2io.mgr(H2io.fuel(), H2io.fuel(),
          MEv{Applied{T.H2.new(cfg), Nil{}, Nil{}, False{}}, Some{MIn{Nil{}}}},
          inbox, wr, q, hook))
    case Fail{_}:
      do IO<Unit>:
        Tr.Transport.tls_release(tid)
        Chan.close(H2Msg, inbox)
        H2io.notify_hook(hook)

def H2io.conn_tls_hooked(+tid: U32, cfg: T.H2Cfg, +q: Maybe<&2, Chan(H2Req)>, hook: Maybe<&2, ConnHook>) -> IO(Chan(H2Msg)):
  do IO<Chan(H2Msg)>:
    +inbox : Chan(H2Msg) <- Chan.new(H2Msg, 1024)
    wr : Chan(List<&2, U32>) <- Chan.new(List<&2, U32>, 1024)
    dup_res : Result<&1, &1, U32 & String, U32> <- Tr.Transport.tls_dup(tid)
    H2io.tls_split(tid, dup_res, cfg, q, inbox, wr, hook)
    return inbox

# Client connections (h2c and h2s)
# --------------------------------

def H2io.client(s: Socket) -> IO(Chan(H2Msg)):
  H2io.conn(s, T.H2.cfg(False{}), None{})

def H2io.client_tls(tid: U32) -> IO(Chan(H2Msg)):
  H2io.conn_tls_hooked(tid, T.H2.cfg_tls(False{}), None{}, None{})

def H2io.close(+conn: Chan(H2Msg)) -> IO(Unit):
  do IO<Unit>:
    r : Result<&1, &1, H2Msg, Unit> <- Chan.send(H2Msg, conn, MClose{})
    return Unit{}

def H2io.drain(+conn: Chan(H2Msg)) -> IO(Unit):
  do IO<Unit>:
    r : Result<&1, &1, H2Msg, Unit> <- Chan.send(H2Msg, conn, MDrain{})
    return Unit{}

# Client PING helper
# ------------------

def H2io.ping_finish(t0: Nat, got: Maybe<&1, Maybe<&1, Result<&2, &2, String, Unit>>>,
  back: Chan(Result<&2, &2, String, Unit>)) -> IO(Result<&2, &2, String, U32>):
  match got:
    case None{}:
      do IO<Result<&2, &2, String, U32>>:
        Chan.close(Result<&2, &2, String, Unit>, back)
        return Fail{"ping timed out"}
    case Some{None{}}:
      do IO<Result<&2, &2, String, U32>>:
        Chan.close(Result<&2, &2, String, Unit>, back)
        return Fail{"connection closed"}
    case Some{Some{Fail{why}}}:
      do IO<Result<&2, &2, String, U32>>:
        Chan.close(Result<&2, &2, String, Unit>, back)
        return Fail{why}
    case Some{Some{Done{_}}}:
      do IO<Result<&2, &2, String, U32>>:
        Chan.close(Result<&2, &2, String, Unit>, back)
        t1 : Nat <- IO.now()
        return Done{U32.from_nat(Nat.sub(t1, t0))}

def H2io.ping_wait(t0: Nat, timeout_ms: U32, +back: Chan(Result<&2, &2, String, Unit>)) ->
  IO(Result<&2, &2, String, U32>):
  match timeout_ms:
    case 0:
      do IO<Result<&2, &2, String, U32>>:
        m : Maybe<&1, Result<&2, &2, String, Unit>> <- Chan.recv(Result<&2, &2, String, Unit>, back)
        H2io.ping_finish(t0, Some{m}, back)
    case ms:
      do IO<Result<&2, &2, String, U32>>:
        w : Maybe<&1, Maybe<&1, Result<&2, &2, String, Unit>>> <-
          IO.within(Maybe<&1, Result<&2, &2, String, Unit>>, ms, Chan.recv(Result<&2, &2, String, Unit>, back))
        H2io.ping_finish(t0, w, back)

def H2io.ping_sent(t0: Nat, timeout_ms: U32, sent: Result<&1, &1, H2Msg, Unit>,
  back: Chan(Result<&2, &2, String, Unit>)) -> IO(Result<&2, &2, String, U32>):
  match sent:
    case Fail{_}:
      do IO<Result<&2, &2, String, U32>>:
        Chan.close(Result<&2, &2, String, Unit>, back)
        return Fail{"connection closed"}
    case Done{_}: H2io.ping_wait(t0, timeout_ms, back)

def H2io.ping_u32(r: Result<&1, &1, U32 & String, U32>) -> U32:
  match r:
    case Done{v}: v
    case Fail{_}: 1146047817

def H2io.ping(+conn: Chan(H2Msg), timeout_ms: U32) -> IO(Result<&2, &2, String, U32>):
  do IO<Result<&2, &2, String, U32>>:
    r1 : Result<&1, &1, U32 & String, U32> <- IO.random_u32()
    r2 : Result<&1, &1, U32 & String, U32> <- IO.random_u32()
    payload : List<&2, U32> = T.H2.be32(H2io.ping_u32(r1), T.H2.be32(H2io.ping_u32(r2), Nil{}))
    +back : Chan(Result<&2, &2, String, Unit>) <- Chan.new(Result<&2, &2, String, Unit>, 1)
    t0 : Nat <- IO.now()
    sent : Result<&1, &1, H2Msg, Unit> <- Chan.send(H2Msg, conn, MPing{payload, back})
    H2io.ping_sent(t0, timeout_ms, sent, back)

# Server connection tracker (for graceful GOAWAY shutdown)
# --------------------------------------------------------

type TrackedConn is Data:
  TrackedConn{id: U32, inbox: Chan(H2Msg)}

def H2io.drop_tracked_pick(item: TrackedConn, rest: List<&2, TrackedConn>, hit: Bool) -> List<&2, TrackedConn>:
  match hit:
    case True{}: rest
    case False{}: Con{item, rest}

def H2io.drop_tracked(cs: List<&2, TrackedConn>, +cid: U32) -> List<&2, TrackedConn>:
  match cs:
    case Nil{}: Nil{}
    case Con{TrackedConn{+id, inbox}, t}:
      H2io.drop_tracked_pick(TrackedConn{id, inbox}, H2io.drop_tracked(t, cid), U32.is_eq(id, cid))

def H2io.send_all_conns(cs: List<&2, TrackedConn>, +msg: H2Msg) -> IO(Unit):
  match cs:
    case Nil{}: IO.pure(Unit, Unit{})
    case Con{TrackedConn{_, inbox}, t}:
      do IO<Unit>:
        r : Result<&1, &1, H2Msg, Unit> <- Chan.send(H2Msg, inbox, msg)
        H2io.send_all_conns(t, msg)

def H2io.signal_drained(waiter: Maybe<&2, Chan(Unit)>) -> IO(Unit):
  match waiter:
    case None{}: IO.pure(Unit, Unit{})
    case Some{ch}:
      do IO<Unit>:
        r : Result<&1, &1, Unit, Unit> <- Chan.send(Unit, ch, Unit{})
        return Unit{}

def H2io.maybe_finish_drain_go(draining: Bool, empty: Bool, waiter: Maybe<&2, Chan(Unit)>) ->
  IO(Maybe<&2, Chan(Unit)>):
  match draining empty:
    case True{} True{}:
      do IO<Maybe<&2, Chan(Unit)>>:
        H2io.signal_drained(waiter)
        return None{}
    case _ _: IO.pure(Maybe<&2, Chan(Unit)>, waiter)

def H2io.maybe_finish_drain(cs: List<&2, TrackedConn>, draining: Bool, waiter: Maybe<&2, Chan(Unit)>) ->
  IO(Maybe<&2, Chan(Unit)>):
  H2io.maybe_finish_drain_go(draining, List.is_empty(&2, TrackedConn, cs), waiter)

def H2io.drain_if(draining: Bool, +inbox: Chan(H2Msg)) -> IO(Unit):
  match draining:
    case True{}: H2io.drain(inbox)
    case False{}: IO.pure(Unit, Unit{})

type TrackerStep is Type:
  TrackerStep{cs: List<&2, TrackedConn>, draining: Bool, waiter: Maybe<&2, Chan(Unit)>, ev: Maybe<&1, ConnEvent>}

def H2io.tracker_loop(outer: Nat, fuel: Nat, st: TrackerStep, +ch: Chan(ConnEvent)) -> IO(Unit):
  match outer fuel st:
    case 0n 0n TrackerStep{_, _, waiter, _}: H2io.signal_drained(waiter)
    case 1n+o 0n step: H2io.tracker_loop(o, H2io.fuel(), step, ch)
    case o 1n+f TrackerStep{_, _, waiter, None{}}: H2io.signal_drained(waiter)
    case o 1n+f TrackerStep{cs, +draining, waiter, Some{ConnAdd{+id, +inbox}}}:
      do IO<Unit>:
        H2io.drain_if(draining, inbox)
        next : Maybe<&1, ConnEvent> <- Chan.recv(ConnEvent, ch)
        H2io.tracker_loop(o, f, TrackerStep{Con{TrackedConn{id, inbox}, cs}, draining, waiter, next}, ch)
    case o 1n+f TrackerStep{cs, +draining, waiter, Some{ConnDone{id}}}:
      +cs2 = H2io.drop_tracked(cs, id)
      do IO<Unit>:
        w2 : Maybe<&2, Chan(Unit)> <- H2io.maybe_finish_drain(cs2, draining, waiter)
        next : Maybe<&1, ConnEvent> <- Chan.recv(ConnEvent, ch)
        H2io.tracker_loop(o, f, TrackerStep{cs2, draining, w2, next}, ch)
    case o 1n+f TrackerStep{+cs, _, _, Some{ConnDrain{reply}}}:
      do IO<Unit>:
        H2io.send_all_conns(cs, MDrain{})
        w2 : Maybe<&2, Chan(Unit)> <- H2io.maybe_finish_drain(cs, True{}, Some{reply})
        next : Maybe<&1, ConnEvent> <- Chan.recv(ConnEvent, ch)
        H2io.tracker_loop(o, f, TrackerStep{cs, True{}, w2, next}, ch)
    case o 1n+f TrackerStep{cs, _, waiter, Some{ConnForceClose{}}}:
      do IO<Unit>:
        H2io.send_all_conns(cs, MClose{})
        H2io.signal_drained(waiter)
        next : Maybe<&1, ConnEvent> <- Chan.recv(ConnEvent, ch)
        H2io.tracker_loop(o, f, TrackerStep{Nil{}, True{}, None{}, next}, ch)

def H2io.start_tracker(+ch: Chan(ConnEvent)) -> IO(Unit):
  do IO<Unit>:
    first : Maybe<&1, ConnEvent> <- Chan.recv(ConnEvent, ch)
    H2io.tracker_loop(H2io.fuel(), H2io.fuel(), TrackerStep{Nil{}, False{}, None{}, first}, ch)

# Serving (unmanaged & managed h2c / h2s)
# ---------------------------------------

type AEv is Type:
  AGot{l: Listener, r: Result<&1, &1, U32 & String, Socket>}

def AEv.of(p: Listener & Result<&1, &1, U32 & String, Socket>) -> AEv:
  match p:
    case (l, r): AGot{l, r}

def H2io.serve1(r: Result<&1, &1, U32 & String, Socket>, +reqs: Chan(H2Req)) -> IO(Unit):
  match r:
    case Done{s}:
      do IO<Unit>:
        inbox : Chan(H2Msg) <- H2io.conn(s, T.H2.cfg(True{}), Some{reqs})
        return Unit{}
    case Fail{_}: IO.pure(Unit, Unit{})

def H2io.accepting(outer: Nat, fuel: Nat, ev: AEv, +reqs: Chan(H2Req)) -> IO(Unit):
  match outer fuel ev:
    case 0n 0n AGot{l, _}: Listener.close(l)
    case 1n+o 0n e: H2io.accepting(o, H2io.fuel(), e, reqs)
    case o 1n+f AGot{l, r}:
      do IO<Unit>:
        H2io.serve1(r, reqs)
        p : Listener & Result<&1, &1, U32 & String, Socket> <- TCP.accept(l)
        H2io.accepting(o, f, AEv.of(p), reqs)

def H2io.serve(l: Listener, +reqs: Chan(H2Req)) -> IO(Unit):
  do IO<Unit>:
    p : Listener & Result<&1, &1, U32 & String, Socket> <- TCP.accept(l)
    H2io.accepting(H2io.fuel(), H2io.fuel(), AEv.of(p), reqs)

def H2io.register_conn(+tracker: Chan(ConnEvent), id: U32, inbox: Chan(H2Msg)) -> IO(Unit):
  do IO<Unit>:
    r : Result<&1, &1, ConnEvent, Unit> <- Chan.send(ConnEvent, tracker, ConnAdd{id, inbox})
    return Unit{}

def H2io.accept_h2c_one(s: Socket, cfg: T.H2Cfg, +reqs: Chan(H2Req), +tracker: Chan(ConnEvent), +cid: U32) -> IO(Unit):
  do IO<Unit>:
    inbox : Chan(H2Msg) <- H2io.conn_hooked(s, cfg, Some{reqs}, Some{ConnHook{tracker, cid}})
    H2io.register_conn(tracker, cid, inbox)

def H2io.tls_accepted_check(ok_h2: Bool, +tid: U32, cfg: T.H2Cfg, +reqs: Chan(H2Req),
  +tracker: Chan(ConnEvent), +cid: U32) -> IO(Unit):
  match ok_h2:
    case False{}:
      do IO<Unit>:
        Tr.Transport.tls_shutdown(tid)
        Tr.Transport.tls_release(tid)
    case True{}:
      do IO<Unit>:
        inbox : Chan(H2Msg) <- H2io.conn_tls_hooked(tid, cfg, Some{reqs}, Some{ConnHook{tracker, cid}})
        H2io.register_conn(tracker, cid, inbox)

def H2io.tls_accepted(res: Result<&1, &1, U32 & String, U32 & String>, cfg: T.H2Cfg, +reqs: Chan(H2Req),
  +tracker: Chan(ConnEvent), +cid: U32) -> IO(Unit):
  match res:
    case Fail{_}: IO.pure(Unit, Unit{})
    case Done{(tid, alpn)}: H2io.tls_accepted_check(String.eq(alpn, "h2"), tid, cfg, reqs, tracker, cid)

def H2io.accept_tls_one(s: Socket, tls: TlsServerSpec, cfg: T.H2Cfg, +reqs: Chan(H2Req),
  +tracker: Chan(ConnEvent), +cid: U32) -> IO(Unit):
  match tls:
    case TlsServerSpec{cert, key, ca, req_client}:
      do IO<Unit>:
        res : Result<&1, &1, U32 & String, U32 & String> <-
          Tr.Transport.tls_accept(s, cert, key, ca, Bool.to_u32(req_client), "h2", 15000)
        H2io.tls_accepted(res, cfg, reqs, tracker, cid)

def H2io.spawn_accepted(tls: Maybe<&2, TlsServerSpec>, r: Result<&1, &1, U32 & String, Socket>,
  cfg: T.H2Cfg, +reqs: Chan(H2Req), +tracker: Chan(ConnEvent), cid: U32) -> IO(Unit):
  match tls r:
    case _ Fail{_}: IO.pure(Unit, Unit{})
    case None{} Done{s}: H2io.accept_h2c_one(s, cfg, reqs, tracker, cid)
    case Some{spec} Done{s}: IO.spawn(Unit, H2io.accept_tls_one(s, spec, cfg, reqs, tracker, cid))

def H2io.close_listener_done(l: Listener, +done: Chan(Unit)) -> IO(Unit):
  do IO<Unit>:
    Listener.close(l)
    r : Result<&1, &1, Unit, Unit> <- Chan.send(Unit, done, Unit{})
    return Unit{}

type ManagedEv is Type:
  MCheck{l: Listener, chk: Poll<&1, &1, Maybe<&1, Unit>, Unit>}
  MAccept{l: Listener, got: Poll<&1, &1, Result<&1, &1, U32 & String, Socket>, Unit>}

def ManagedEv.of_accept(p: Listener & Poll<&1, &1, Result<&1, &1, U32 & String, Socket>, Unit>) -> ManagedEv:
  match p:
    case (l, got): MAccept{l, got}

def H2io.managed_loop(outer: Nat, fuel: Nat, ev: ManagedEv, +tls: Maybe<&2, TlsServerSpec>,
  +cfg: T.H2Cfg, +reqs: Chan(H2Req), +stop: Chan(Unit), +done: Chan(Unit),
  +tracker: Chan(ConnEvent), +next_id: U32) -> IO(Unit):
  match outer fuel ev:
    case 0n 0n MCheck{l, _}: H2io.close_listener_done(l, done)
    case 0n 0n MAccept{l, _}: H2io.close_listener_done(l, done)
    case 1n+o 0n e: H2io.managed_loop(o, H2io.fuel(), e, tls, cfg, reqs, stop, done, tracker, next_id)
    case o 1n+f MCheck{l, Ready{_}}: H2io.close_listener_done(l, done)
    case o 1n+f MCheck{l, Wait{_}}:
      do IO<Unit>:
        p : Listener & Poll<&1, &1, Result<&1, &1, U32 & String, Socket>, Unit> <- TCP.try_accept(l, 25)
        H2io.managed_loop(o, f, ManagedEv.of_accept(p), tls, cfg, reqs, stop, done, tracker, next_id)
    case o 1n+f MAccept{l, Wait{_}}:
      do IO<Unit>:
        chk : Poll<&1, &1, Maybe<&1, Unit>, Unit> <- Chan.try_recv(Unit, stop, 0)
        H2io.managed_loop(o, f, MCheck{l, chk}, tls, cfg, reqs, stop, done, tracker, next_id)
    case o 1n+f MAccept{l, Ready{res}}:
      do IO<Unit>:
        H2io.spawn_accepted(tls, res, cfg, reqs, tracker, next_id)
        chk : Poll<&1, &1, Maybe<&1, Unit>, Unit> <- Chan.try_recv(Unit, stop, 0)
        H2io.managed_loop(o, f, MCheck{l, chk}, tls, cfg, reqs, stop, done, tracker, U32.add(next_id, 1))

def H2io.start_managed(l: Listener, tls: Maybe<&2, TlsServerSpec>, cfg: T.H2Cfg, +reqs: Chan(H2Req),
  +stop: Chan(Unit), +done: Chan(Unit), +tracker: Chan(ConnEvent)) -> IO(Unit):
  do IO<Unit>:
    chk : Poll<&1, &1, Maybe<&1, Unit>, Unit> <- Chan.try_recv(Unit, stop, 0)
    H2io.managed_loop(H2io.fuel(), H2io.fuel(), MCheck{l, chk}, tls, cfg, reqs, stop, done, tracker, 1)

def H2io.serve_managed_with(l: Listener, tls: Maybe<&2, TlsServerSpec>, cfg: T.H2Cfg, +reqs: Chan(H2Req)) -> IO(ServerCtrl):
  do IO<ServerCtrl>:
    +stop : Chan(Unit) <- Chan.new(Unit, 1)
    +done : Chan(Unit) <- Chan.new(Unit, 1)
    +tracker : Chan(ConnEvent) <- Chan.new(ConnEvent, 256)
    IO.spawn(Unit, H2io.start_tracker(tracker))
    IO.spawn(Unit, H2io.start_managed(l, tls, cfg, reqs, stop, done, tracker))
    return ServerCtrl{stop, done, tracker}

def H2io.serve_managed(l: Listener, cfg: T.H2Cfg, +reqs: Chan(H2Req)) -> IO(ServerCtrl):
  H2io.serve_managed_with(l, None{}, cfg, reqs)

def H2io.serve_tls_managed(l: Listener, tls: TlsServerSpec, cfg: T.H2Cfg, +reqs: Chan(H2Req)) -> IO(ServerCtrl):
  H2io.serve_managed_with(l, Some{tls}, cfg, reqs)

def H2io.drain_timeout(w: Maybe<&1, Maybe<&1, Unit>>, +tracker: Chan(ConnEvent)) -> IO(Unit):
  match w:
    case Some{_}: Chan.close(ConnEvent, tracker)
    case None{}:
      do IO<Unit>:
        sent : Result<&1, &1, ConnEvent, Unit> <- Chan.send(ConnEvent, tracker, ConnForceClose{})
        Chan.close(ConnEvent, tracker)

def H2io.drain_wait(drain_timeout_ms: U32, drained: Chan(Unit), +tracker: Chan(ConnEvent)) -> IO(Unit):
  match drain_timeout_ms:
    case 0:
      do IO<Unit>:
        m : Maybe<&1, Unit> <- Chan.recv(Unit, drained)
        Chan.close(ConnEvent, tracker)
    case ms:
      do IO<Unit>:
        w : Maybe<&1, Maybe<&1, Unit>> <- IO.within(Maybe<&1, Unit>, ms, Chan.recv(Unit, drained))
        H2io.drain_timeout(w, tracker)

def H2io.shutdown_server(ctrl: ServerCtrl, drain_timeout_ms: U32) -> IO(Unit):
  match ctrl:
    case ServerCtrl{stop, done, +tracker}:
      do IO<Unit>:
        Chan.close(Unit, stop)
        ack : Maybe<&1, Unit> <- Chan.recv(Unit, done)
        +drained : Chan(Unit) <- Chan.new(Unit, 1)
        sent : Result<&1, &1, ConnEvent, Unit> <- Chan.send(ConnEvent, tracker, ConnDrain{drained})
        H2io.drain_wait(drain_timeout_ms, drained, tracker)

# Whole-response call helper
# --------------------------

type H2Resp is Data:
  H2Resp{headers: List<&2, Hp.Header>, body: List<&2, U32>, trailers: List<&2, Hp.Header>}

def H2io.got_headers(r: H2Resp, hs: List<&2, Hp.Header>) -> H2Resp:
  match r:
    case H2Resp{Nil{}, b, t}: H2Resp{hs, b, t}
    case H2Resp{h, b, t}: H2Resp{h, b, List.append(&2, Hp.Header, t, hs)}

# Body is kept reversed while collecting (tail-recursive, O(1) stack for >4 MiB).
def H2io.got_data(r: H2Resp, bs: List<&2, U32>) -> H2Resp:
  match r:
    case H2Resp{h, b, t}: H2Resp{h, List.reverse.go(&2, U32, bs, b), t}

def H2io.fin(r: H2Resp) -> H2Resp:
  match r:
    case H2Resp{h, b, t}: H2Resp{h, List.reverse(&2, U32, b), t}

type CEv is Type:
  CEv{r: H2Resp, m: Maybe<&1, SEv>}

def H2io.collect(outer: Nat, fuel: Nat, ev: CEv, +back: Chan(SEv)) -> IO(Result<&2, &2, String, H2Resp>):
  match outer fuel ev:
    case 0n 0n _: IO.pure(Result<&2, &2, String, H2Resp>, Fail{"the response never ended"})
    case 1n+o 0n e: H2io.collect(o, H2io.fuel(), e, back)
    case o 1n+f CEv{r, Some{SGot{T.EvHeaders{_, hs, True{}}}}}:
      IO.pure(Result<&2, &2, String, H2Resp>, Done{H2io.fin(H2io.got_headers(r, hs))})
    case o 1n+f CEv{r, Some{SGot{T.EvData{_, bs, True{}}}}}:
      IO.pure(Result<&2, &2, String, H2Resp>, Done{H2io.fin(H2io.got_data(r, bs))})
    case o 1n+f CEv{r, Some{SGot{T.EvHeaders{_, hs, False{}}}}}:
      do IO<Result<&2, &2, String, H2Resp>>:
        m : Maybe<&1, SEv> <- Chan.recv(SEv, back)
        H2io.collect(o, f, CEv{H2io.got_headers(r, hs), m}, back)
    case o 1n+f CEv{r, Some{SGot{T.EvData{_, bs, False{}}}}}:
      do IO<Result<&2, &2, String, H2Resp>>:
        m : Maybe<&1, SEv> <- Chan.recv(SEv, back)
        H2io.collect(o, f, CEv{H2io.got_data(r, bs), m}, back)
    case o 1n+f CEv{_, Some{SGot{T.EvRst{_, code}}}}:
      IO.pure(Result<&2, &2, String, H2Resp>, Fail{"the stream was reset with code " ++ U32.show(code)})
    case o 1n+f CEv{_, Some{SGone{why}}}:
      IO.pure(Result<&2, &2, String, H2Resp>, Fail{why})
    case o 1n+f CEv{r, Some{_}}:
      do IO<Result<&2, &2, String, H2Resp>>:
        m : Maybe<&1, SEv> <- Chan.recv(SEv, back)
        H2io.collect(o, f, CEv{r, m}, back)
    case o 1n+f CEv{_, None{}}:
      IO.pure(Result<&2, &2, String, H2Resp>, Fail{"the connection ended"})

def H2io.call.opened(m: Maybe<&1, SEv>, +conn: Chan(H2Msg), +back: Chan(SEv), body: List<&2, U32>) ->
  IO(Result<&2, &2, String, H2Resp>):
  match m:
    case Some{SOpened{+sid}}:
      do IO<Result<&2, &2, String, H2Resp>>:
        r : Result<&1, &1, H2Msg, Unit> <- Chan.send(H2Msg, conn, MSend{sid, T.CData{body, True{}}})
        n : Maybe<&1, SEv> <- Chan.recv(SEv, back)
        H2io.collect(H2io.fuel(), H2io.fuel(), CEv{H2Resp{Nil{}, Nil{}, Nil{}}, n}, back)
    case Some{SGone{why}}: IO.pure(Result<&2, &2, String, H2Resp>, Fail{why})
    case _: IO.pure(Result<&2, &2, String, H2Resp>, Fail{"the connection ended"})

def H2io.call(+conn: Chan(H2Msg), hs: List<&2, Hp.Header>, body: List<&2, U32>) -> IO(Result<&2, &2, String, H2Resp>):
  do IO<Result<&2, &2, String, H2Resp>>:
    +back : Chan(SEv) <- Chan.new(SEv, 256)
    r : Result<&1, &1, H2Msg, Unit> <- Chan.send(H2Msg, conn, MOpen{hs, False{}, back})
    m : Maybe<&1, SEv> <- Chan.recv(SEv, back)
    H2io.call.opened(m, conn, back, body)
