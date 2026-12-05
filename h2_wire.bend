# Wirequill HTTP/2 (RFC 9113) pure framing, flow-control, and stream state machine.
# Adapted from bend-kube-runtime (MIT License, Copyright (c) 2026 Hung-Han (Henry) Chen),
# with RFC 9113 section 5.1 closed/reset-stream tracking, graceful GOAWAY draining,
# client PING ACK events, TLS :scheme normalization, and tail-recursive large-payload ops.
import Base
import ./hpack.bend as Hp

# Error codes (RFC 9113 section 7).
def H2.no_error() -> U32:
  0

def H2.protocol_error() -> U32:
  1

def H2.internal_error() -> U32:
  2

def H2.flow_control_error() -> U32:
  3

def H2.stream_closed() -> U32:
  5

def H2.frame_size_error() -> U32:
  6

def H2.refused_stream() -> U32:
  7

def H2.cancel() -> U32:
  8

def H2.compression_error() -> U32:
  9

def H2.enhance_your_calm() -> U32:
  11

# Tail-recursive byte list utilities (safe for >4 MiB payloads without stack overflow).
def H2.len_go(bs: List<&2, U32>, acc: U32) -> U32:
  match bs:
    case Nil{}: acc
    case Con{_, t}: H2.len_go(t, U32.add(acc, 1))

def H2.len(bs: List<&2, U32>) -> U32:
  H2.len_go(bs, 0)

type ByteSplit is Data:
  ByteSplit{head: List<&2, U32>, tail: List<&2, U32>}

def H2.split_go(bs: List<&2, U32>, +n: U32, zero: Bool, acc: List<&2, U32>) -> ByteSplit:
  match bs zero:
    case rest True{}: ByteSplit{List.reverse(&2, U32, acc), rest}
    case Nil{} False{}: ByteSplit{List.reverse(&2, U32, acc), Nil{}}
    case Con{b, t} False{}:
      +n2 = U32.sub(n, 1)
      H2.split_go(t, n2, U32.is_zero(n2), Con{b, acc})

def H2.split(bs: List<&2, U32>, +n: U32) -> ByteSplit:
  H2.split_go(bs, n, U32.is_zero(n), Nil{})

def H2.append_bytes(a: List<&2, U32>, b: List<&2, U32>) -> List<&2, U32>:
  List.reverse.go(&2, U32, List.reverse(&2, U32, a), b)

def H2.concat_bytes_rev(chunks: List<&2, List<&2, U32>>, acc: List<&2, U32>) -> List<&2, U32>:
  match chunks:
    case Nil{}: acc
    case Con{bs, t}: H2.concat_bytes_rev(t, List.reverse.go(&2, U32, List.reverse(&2, U32, bs), acc))

# Concatenate chunks stored in reverse order (newest first) into forward byte order.
def H2.concat_rev_chunks(rev_chunks: List<&2, List<&2, U32>>) -> List<&2, U32>:
  H2.concat_bytes_rev(rev_chunks, Nil{})

def H2.concat_bytes(chunks: List<&2, List<&2, U32>>) -> List<&2, U32>:
  H2.concat_bytes_rev(List.reverse(&2, List<&2, U32>, chunks), Nil{})

# Frames
# ------

type Frame is Data:
  Frame{ty: U32, flags: U32, sid: U32, payload: List<&2, U32>}

def H2.be32(+x: U32, rest: List<&2, U32>) -> List<&2, U32>:
  Con{U32.shrn(x, 24n), Con{U32.and(U32.shrn(x, 16n), 255), Con{U32.and(U32.shrn(x, 8n), 255),
    Con{U32.and(x, 255), rest}}}}

def H2.get32(bs: List<&2, U32>) -> U32:
  match bs:
    case Con{a, Con{b, Con{c, Con{d, _}}}}:
      U32.or(U32.shln(a, 24n), U32.or(U32.shln(b, 16n), U32.or(U32.shln(c, 8n), d)))
    case _: 0

# A frame's bytes: its 9-byte header, then its payload.
def H2.frame(+ty: U32, +flags: U32, +sid: U32, payload: List<&2, U32>) -> List<&2, U32>:
  +p = payload
  +n = H2.len(p)
  Con{U32.shrn(n, 16n), Con{U32.and(U32.shrn(n, 8n), 255), Con{U32.and(n, 255), Con{ty, Con{flags,
    H2.be32(U32.and(sid, 2147483647), p)}}}}}

# Client connection preface: "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n".
def H2.preface() -> List<&2, U32>:
  [80, 82, 73, 32, 42, 32, 72, 84, 84, 80, 47, 50, 46, 48, 13, 10, 13, 10, 83, 77, 13, 10, 13, 10]

# Reading frames (byte-at-a-time streaming automaton)
# ---------------------------------------------------

type FRd is Data:
  FPre{left: List<&2, U32>}
  FHead{n: U32, acc: List<&2, U32>}
  FBody{ty: U32, flags: U32, sid: U32, left: U32, acc: List<&2, U32>}
  FBad{code: U32, why: String}

type FStep is Data:
  FStep{rd: FRd, got: Maybe<&2, Frame>}

def H2.rd_new(server: Bool) -> FRd:
  match server:
    case True{}: FPre{H2.preface()}
    case False{}: FHead{0, Nil{}}

def H2.rd_pre(ok: Bool, t: List<&2, U32>) -> FStep:
  match ok t:
    case False{} _: FStep{FBad{H2.protocol_error(), "no HTTP/2 connection preface"}, None{}}
    case True{} Nil{}: FStep{FHead{0, Nil{}}, None{}}
    case True{} rest: FStep{FPre{rest}, None{}}

def H2.rd_body(+ty: U32, +flags: U32, +sid: U32, +len: U32, big: Bool, empty: Bool) -> FStep:
  match big empty:
    case True{} _:
      FStep{FBad{H2.frame_size_error(), "frame of " ++ U32.show(len) ++ " bytes exceeds SETTINGS_MAX_FRAME_SIZE"}, None{}}
    case False{} True{}:
      FStep{FHead{0, Nil{}}, Some{Frame{ty, flags, sid, Nil{}}}}
    case False{} False{}:
      FStep{FBody{ty, flags, sid, len, Nil{}}, None{}}

def H2.rd_head(acc: List<&2, U32>, +max: U32) -> FStep:
  match acc:
    case [h8, h7, h6, h5, +flags, +ty, h2, h1, h0]:
      +len = U32.or(U32.shln(h0, 16n), U32.or(U32.shln(h1, 8n), h2))
      H2.rd_body(ty, flags,
        U32.or(U32.shln(U32.and(h5, 127), 24n), U32.or(U32.shln(h6, 16n), U32.or(U32.shln(h7, 8n), h8))),
        len, U32.is_gt(len, max), U32.is_zero(len))
    case _:
      FStep{FBad{H2.internal_error(), "frame header of wrong size"}, None{}}

def H2.rd_more(+n: U32, +acc: List<&2, U32>, +max: U32, last: Bool) -> FStep:
  match last:
    case True{}: H2.rd_head(acc, max)
    case False{}: FStep{FHead{U32.add(n, 1), acc}, None{}}

def H2.rd_pay(+ty: U32, +flags: U32, +sid: U32, +left: U32, acc: List<&2, U32>, last: Bool) -> FStep:
  match last:
    case True{}: FStep{FHead{0, Nil{}}, Some{Frame{ty, flags, sid, List.reverse(&2, U32, acc)}}}
    case False{}: FStep{FBody{ty, flags, sid, U32.sub(left, 1), acc}, None{}}

def H2.rd_step(rd: FRd, +b: U32, +max: U32) -> FStep:
  match rd:
    case FPre{left}:
      match left:
        case Nil{}: FStep{FHead{1, [b]}, None{}}
        case Con{+x, t}: H2.rd_pre(U32.is_eq(x, b), t)
    case FHead{+n, acc}: H2.rd_more(n, Con{b, acc}, max, U32.is_eq(n, 8))
    case FBody{+ty, +flags, +sid, +left, acc}: H2.rd_pay(ty, flags, sid, left, Con{b, acc}, U32.is_eq(left, 1))
    case FBad{code, why}: FStep{FBad{code, why}, None{}}

type FFed is Data:
  FFed{rd: FRd, frames: List<&2, Frame>}

def H2.rd_add(got: Maybe<&2, Frame>, out: List<&2, Frame>) -> List<&2, Frame>:
  match got:
    case None{}: out
    case Some{f}: Con{f, out}

def H2.rd_go(bs: List<&2, U32>, ev: FStep, +max: U32, out: List<&2, Frame>) -> FFed:
  match bs ev:
    case Nil{} FStep{rd, got}: FFed{rd, List.reverse(&2, Frame, H2.rd_add(got, out))}
    case Con{+b, t} FStep{rd, got}: H2.rd_go(t, H2.rd_step(rd, b, max), max, H2.rd_add(got, out))

def H2.read(rd: FRd, bs: List<&2, U32>, +max: U32) -> FFed:
  H2.rd_go(bs, FStep{rd, None{}}, max, Nil{})

# Connection configuration and state
# ----------------------------------

type H2Cfg is Data:
  H2Cfg{server: Bool, tls: Bool, max_frame: U32, init: U32, cwin: U32, max_streams: U32, list_cap: U32}

type H2Peer is Data:
  H2Peer{max_frame: U32, init: U32, max_streams: U32}

type Chunk is Data:
  CHead{hs: List<&2, Hp.Header>, end: Bool}
  CData{bs: List<&2, U32>, end: Bool}

type Strm is Data:
  Strm{id: U32, sw: U32, rused: U32, lend: Bool, rend: Bool, q: List<&2, Chunk>}

type HCont is Data:
  HCont{sid: U32, end: Bool, acc: List<&2, U32>}

type H2Ev is Data:
  EvHeaders{sid: U32, hs: List<&2, Hp.Header>, end: Bool}
  EvData{sid: U32, bs: List<&2, U32>, end: Bool}
  EvRst{sid: U32, code: U32}
  EvGoaway{last: U32, code: U32}
  EvPingAck{data: List<&2, U32>}
  EvFatal{code: U32, why: String}

# reset_sids remembers up to 256 recently locally-reset stream IDs so late
# HEADERS/DATA/RST_STREAM/WINDOW_UPDATE frames are ignored per RFC 9113 s5.1.
# draining is True after a graceful GOAWAY: new streams are rejected while
# existing open streams drain to completion, after which dead becomes True.
type H2 is Data:
  H2{cfg: H2Cfg, peer: H2Peer, rd: FRd, dec: Hp.HDec, enc: Hp.HEnc, csw: U32, crused: U32,
    streams: List<&2, Strm>, reset_sids: List<&2, U32>, cont: Maybe<&2, HCont>,
    last: U32, next: U32, draining: Bool, dead: Bool,
    out: List<&2, List<&2, U32>>, evs: List<&2, H2Ev>}

def H2.bias() -> U32:
  2147483648

def H2.max_window() -> U32:
  2147483647

def H2.cfg(server: Bool) -> H2Cfg:
  H2Cfg{server, False{}, 16384, 1048576, 16777216, 100, 1048576}

def H2.cfg_tls(server: Bool) -> H2Cfg:
  H2Cfg{server, True{}, 16384, 1048576, 16777216, 100, 1048576}

def H2.cfg_with_max_streams(cfg: H2Cfg, max_streams: U32) -> H2Cfg:
  match cfg:
    case H2Cfg{server, tls, mf, init, cwin, _, cap}:
      H2Cfg{server, tls, mf, init, cwin, max_streams, cap}

def H2.setting(+id: U32, +v: U32) -> List<&2, U32>:
  [U32.shrn(id, 8n), U32.and(id, 255), U32.shrn(v, 24n), U32.and(U32.shrn(v, 16n), 255),
    U32.and(U32.shrn(v, 8n), 255), U32.and(v, 255)]

def H2.push_off(server: Bool) -> List<&2, U32>:
  match server:
    case True{}: Nil{}
    case False{}: H2.setting(2, 0)

def H2.wu(+sid: U32, +inc: U32) -> List<&2, U32>:
  H2.frame(8, 0, sid, H2.be32(inc, Nil{}))

def H2.start.go(server: Bool, first: List<&2, List<&2, U32>>) -> List<&2, List<&2, U32>>:
  match server:
    case True{}: List.reverse(&2, List<&2, U32>, first)
    case False{}: List.reverse(&2, List<&2, U32>, Con{H2.preface(), first})

def H2.start(cfg: H2Cfg) -> List<&2, List<&2, U32>>:
  match cfg:
    case H2Cfg{+server, _, _, +init, +cwin, +ms, +cap}:
      H2.start.go(server, [H2.frame(4, 0, 0, H2.concat_bytes([H2.push_off(server), H2.setting(3, ms),
        H2.setting(4, init), H2.setting(6, cap)])), H2.wu(0, U32.sub(cwin, 65535))])

def H2.next_first(server: Bool) -> U32:
  match server:
    case True{}: 2
    case False{}: 1

def H2.new(cfg: H2Cfg) -> H2:
  match cfg:
    case H2Cfg{+server, +tls, +mf, +init, +cwin, +ms, +cap}:
      H2{H2Cfg{server, tls, mf, init, cwin, ms, cap}, H2Peer{16384, 65535, 4294967295}, H2.rd_new(server),
        Hp.Hp.dec_new(4096, cap), Hp.Hp.enc_new(4096, True{}), 65535, 0, Nil{}, Nil{}, None{}, 0,
        H2.next_first(server), False{}, False{}, H2.start(H2Cfg{server, tls, mf, init, cwin, ms, cap}), Nil{}}

# Reset stream ID tracking (bounded FIFO of 256 entries)
# ------------------------------------------------------

def H2.sid_in(xs: List<&2, U32>, +sid: U32) -> Bool:
  match xs:
    case Nil{}: False{}
    case Con{x, t}: U32.is_eq(x, sid) || H2.sid_in(t, sid)

def H2.take_u32_go(xs: List<&2, U32>, n: Nat, acc: List<&2, U32>) -> List<&2, U32>:
  match xs n:
    case _ 0n: List.reverse(&2, U32, acc)
    case Nil{} _: List.reverse(&2, U32, acc)
    case Con{x, t} 1n+p: H2.take_u32_go(t, p, Con{x, acc})

def H2.note_reset_go(present: Bool, rs: List<&2, U32>, sid: U32) -> List<&2, U32>:
  match present:
    case True{}: rs
    case False{}: Con{sid, H2.take_u32_go(rs, 255n, Nil{})}

def H2.note_reset(+rs: List<&2, U32>, +sid: U32) -> List<&2, U32>:
  H2.note_reset_go(H2.sid_in(rs, sid), rs, sid)

def H2.is_reset(c: H2, sid: U32) -> Bool:
  match c:
    case H2{_, _, _, _, _, _, _, _, rs, _, _, _, _, _, _, _}: H2.sid_in(rs, sid)

def H2.with_reset(c: H2, sid: U32) -> H2:
  match c:
    case H2{cfg, peer, rd, dec, enc, csw, crused, ss, rs, cont, last, next, draining, dead, out, evs}:
      H2{cfg, peer, rd, dec, enc, csw, crused, ss, H2.note_reset(rs, sid), cont, last, next, draining, dead, out, evs}

# Fields & accessors
# ------------------

def H2.s_id(s: Strm) -> U32:
  match s:
    case Strm{id, _, _, _, _, _}: id

def H2.s_pick(s: Strm, other: Maybe<&2, Strm>, hit: Bool) -> Maybe<&2, Strm>:
  match hit:
    case True{}: Some{s}
    case False{}: other

def H2.s_keep(s: Strm, rest: List<&2, Strm>, keep: Bool) -> List<&2, Strm>:
  match keep:
    case True{}: Con{s, rest}
    case False{}: rest

def H2.s_put.go(old: Strm, t: List<&2, Strm>, +s: Strm, rec: List<&2, Strm>, hit: Bool) -> List<&2, Strm>:
  match hit:
    case True{}: Con{s, t}
    case False{}: Con{old, rec}

def H2.out1(c: H2, bs: List<&2, U32>) -> H2:
  match c:
    case H2{cfg, peer, rd, dec, enc, csw, crused, ss, rs, cont, last, next, draining, dead, out, evs}:
      H2{cfg, peer, rd, dec, enc, csw, crused, ss, rs, cont, last, next, draining, dead, Con{bs, out}, evs}

def H2.ev1(c: H2, e: H2Ev) -> H2:
  match c:
    case H2{cfg, peer, rd, dec, enc, csw, crused, ss, rs, cont, last, next, draining, dead, out, evs}:
      H2{cfg, peer, rd, dec, enc, csw, crused, ss, rs, cont, last, next, draining, dead, out, Con{e, evs}}

def H2.streams(c: H2) -> List<&2, Strm>:
  match c:
    case H2{_, _, _, _, _, _, _, ss, _, _, _, _, _, _, _, _}: ss

def H2.drain_check(draining: Bool, dead: Bool, ss: List<&2, Strm>) -> Bool:
  dead || (draining && List.is_empty(&2, Strm, ss))

def H2.with_streams(c: H2, +nss: List<&2, Strm>) -> H2:
  match c:
    case H2{cfg, peer, rd, dec, enc, csw, crused, _, rs, cont, last, next, +draining, +dead, out, evs}:
      H2{cfg, peer, rd, dec, enc, csw, crused, nss, rs, cont, last, next, draining,
        H2.drain_check(draining, dead, nss), out, evs}

def H2.is_dead(c: H2) -> Bool:
  match c:
    case H2{_, _, _, _, _, _, _, _, _, _, _, _, _, dead, _, _}: dead

def H2.is_draining(c: H2) -> Bool:
  match c:
    case H2{_, _, _, _, _, _, _, _, _, _, _, _, draining, _, _, _}: draining

def H2.cfg_of(c: H2) -> H2Cfg:
  match c:
    case H2{cfg, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _}: cfg

def H2.peer_of(c: H2) -> H2Peer:
  match c:
    case H2{_, peer, _, _, _, _, _, _, _, _, _, _, _, _, _, _}: peer

def H2.cont_of(c: H2) -> Maybe<&2, HCont>:
  match c:
    case H2{_, _, _, _, _, _, _, _, _, cont, _, _, _, _, _, _}: cont

def H2.with_cont(c: H2, k: Maybe<&2, HCont>) -> H2:
  match c:
    case H2{cfg, peer, rd, dec, enc, csw, crused, ss, rs, _, last, next, draining, dead, out, evs}:
      H2{cfg, peer, rd, dec, enc, csw, crused, ss, rs, k, last, next, draining, dead, out, evs}

def H2.last_of(c: H2) -> U32:
  match c:
    case H2{_, _, _, _, _, _, _, _, _, _, last, _, _, _, _, _}: last

def H2.next_of(c: H2) -> U32:
  match c:
    case H2{_, _, _, _, _, _, _, _, _, _, _, next, _, _, _, _}: next

def H2.cfg_server(cfg: H2Cfg) -> Bool:
  match cfg:
    case H2Cfg{server, _, _, _, _, _, _}: server

def H2.cfg_tls_flag(cfg: H2Cfg) -> Bool:
  match cfg:
    case H2Cfg{_, tls, _, _, _, _, _}: tls

def H2.server(c: H2) -> Bool:
  H2.cfg_server(H2.cfg_of(c))

def H2.is_tls(c: H2) -> Bool:
  H2.cfg_tls_flag(H2.cfg_of(c))

def H2.mine(+id: U32, server: Bool) -> Bool:
  Bool.xor(server, Bool.not(U32.is_even(id)))

def H2.was_opened_go(is_mine: Bool, +sid: U32, last: U32, next: U32) -> Bool:
  match is_mine:
    case True{}: U32.is_lt(sid, next)
    case False{}: U32.is_le(sid, last)

def H2.was_opened(+c: H2, +sid: U32) -> Bool:
  Bool.not(U32.is_zero(sid)) && H2.was_opened_go(H2.mine(sid, H2.server(c)), sid, H2.last_of(c), H2.next_of(c))

# A connection error: GOAWAY with code, application notified, connection closed.
def H2.fail(c: H2, +code: U32, +why: String) -> H2:
  match c:
    case H2{cfg, peer, rd, dec, enc, csw, crused, ss, rs, cont, +last, next, draining, dead, out, evs}:
      match dead:
        case True{}:
          H2{cfg, peer, rd, dec, enc, csw, crused, ss, rs, cont, last, next, draining, True{}, out, evs}
        case False{}:
          H2{cfg, peer, rd, dec, enc, csw, crused, ss, rs, cont, last, next, True{}, True{},
            Con{H2.frame(7, 0, 0, H2.be32(last, H2.be32(code, Hp.Hp.bytes(why)))), out},
            Con{EvFatal{code, why}, evs}}

# Streams
# -------

def H2.s_get(ss: List<&2, Strm>, +sid: U32) -> Maybe<&2, Strm>:
  match ss:
    case Nil{}: None{}
    case Con{Strm{+id, sw, ru, le, re, q}, t}:
      H2.s_pick(Strm{id, sw, ru, le, re, q}, H2.s_get(t, sid), U32.is_eq(id, sid))

def H2.s_del(ss: List<&2, Strm>, +sid: U32) -> List<&2, Strm>:
  match ss:
    case Nil{}: Nil{}
    case Con{Strm{+id, sw, ru, le, re, q}, t}:
      H2.s_keep(Strm{id, sw, ru, le, re, q}, H2.s_del(t, sid), Bool.not(U32.is_eq(id, sid)))

def H2.s_put(ss: List<&2, Strm>, +s: Strm) -> List<&2, Strm>:
  match ss:
    case Nil{}: [s]
    case Con{Strm{+id, sw, ru, le, re, q}, +t}:
      H2.s_put.go(Strm{id, sw, ru, le, re, q}, t, s, H2.s_put(t, s), U32.is_eq(id, H2.s_id(s)))

def H2.s_count(ss: List<&2, Strm>, +server: Bool) -> U32:
  match ss:
    case Nil{}: 0
    case Con{Strm{id, _, _, _, _, _}, t}:
      U32.add(Bool.to_u32(Bool.xor(server, U32.is_even(id))), H2.s_count(t, server))

def H2.s_done(s: Strm) -> Bool:
  match s:
    case Strm{_, _, _, le, re, q}: le && re && List.is_empty(&2, Chunk, q)

# Sending
# -------

def H2.hty(first: Bool) -> U32:
  match first:
    case True{}: 1
    case False{}: 9

def H2.flag(b: Bool, +bit: U32) -> U32:
  match b:
    case True{}: bit
    case False{}: 0

def H2.split_head(s: ByteSplit) -> List<&2, U32>:
  match s:
    case ByteSplit{hd, _}: hd

def H2.split_tail(s: ByteSplit) -> List<&2, U32>:
  match s:
    case ByteSplit{_, tl}: tl

def H2.hblock(fuel: Nat, +sid: U32, +first: Bool, +end: Bool, bs: List<&2, U32>, +mf: U32,
  out: List<&2, List<&2, U32>>, +n: U32, fits: Bool) -> List<&2, List<&2, U32>>:
  match fuel fits:
    case 0n _: out
    case 1n+f True{}:
      Con{H2.frame(H2.hty(first), U32.or(4, H2.flag(first && end, 1)), sid, bs), out}
    case 1n+f False{}:
      +sp = H2.split(bs, mf)
      +rem = U32.sub(n, mf)
      H2.hblock(f, sid, False{}, end, H2.split_tail(sp), mf,
        Con{H2.frame(H2.hty(first), H2.flag(first && end, 1), sid, H2.split_head(sp)), out},
        rem, U32.is_le(rem, mf))

def H2.dsplit(fuel: Nat, +sid: U32, +end: Bool, bs: List<&2, U32>, +mf: U32,
  out: List<&2, List<&2, U32>>, +n: U32, fits: Bool) -> List<&2, List<&2, U32>>:
  match fuel fits:
    case 0n _: out
    case 1n+f True{}:
      Con{H2.frame(0, H2.flag(end, 1), sid, bs), out}
    case 1n+f False{}:
      +sp = H2.split(bs, mf)
      +rem = U32.sub(n, mf)
      H2.dsplit(f, sid, end, H2.split_tail(sp), mf,
        Con{H2.frame(0, 0, sid, H2.split_head(sp)), out},
        rem, U32.is_le(rem, mf))

def H2.frames(+n: U32, +mf: U32) -> Nat:
  U32.to_nat(U32.add(U32.div(n, mf), 1))

type DEv is Data:
  DEv{id: U32, sw: U32, ru: U32, le: Bool, re: Bool, csw: U32, enc: Hp.HEnc, mf: U32, out: List<&2, List<&2, U32>>}

type DStep is Data:
  DGo{ev: DEv}
  DStop{ev: DEv, left: Chunk}

def H2.avail(+csw: U32, +sw: U32) -> U32:
  U32.min(csw, U32.sub(U32.max(sw, H2.bias()), H2.bias()))

def H2.d_head(b: Hp.HEBlock, +id: U32, +sw: U32, +ru: U32, +end: Bool, +re: Bool, +csw: U32, +mf: U32,
  out: List<&2, List<&2, U32>>) -> DStep:
  match b:
    case Hp.HEBlock{e2, +bs}:
      +n = H2.len(bs)
      DGo{DEv{id, sw, ru, end, re, csw, e2, mf,
        H2.hblock(H2.frames(n, mf), id, True{}, end, bs, mf, out, n, U32.is_le(n, mf))}}

def H2.d_data_part(+id: U32, +sw: U32, +ru: U32, +le: Bool, +re: Bool, +csw: U32, enc: Hp.HEnc, +mf: U32,
  out: List<&2, List<&2, U32>>, split: ByteSplit, +end: Bool, +av: U32) -> DStep:
  match split:
    case ByteSplit{hd, tl}:
      DStop{DEv{id, U32.sub(sw, av), ru, le, re, U32.sub(csw, av), enc, mf,
        H2.dsplit(H2.frames(av, mf), id, False{}, hd, mf, out, av, U32.is_le(av, mf))},
        CData{tl, end}}

def H2.d_data(+id: U32, +sw: U32, +ru: U32, +le: Bool, +re: Bool, +csw: U32, enc: Hp.HEnc, +mf: U32,
  out: List<&2, List<&2, U32>>, bs: List<&2, U32>, +end: Bool, +n: U32, +av: U32, all: Bool, some: Bool) -> DStep:
  match all some:
    case True{} _:
      DGo{DEv{id, U32.sub(sw, n), ru, end, re, U32.sub(csw, n), enc, mf,
        H2.dsplit(H2.frames(n, mf), id, end, bs, mf, out, n, U32.is_le(n, mf))}}
    case False{} True{}:
      H2.d_data_part(id, sw, ru, le, re, csw, enc, mf, out, H2.split(bs, av), end, av)
    case False{} False{}:
      DStop{DEv{id, sw, ru, le, re, csw, enc, mf, out}, CData{bs, end}}

def H2.d_one(ch: Chunk, ev: DEv) -> DStep:
  match ch ev:
    case CHead{hs, +end} DEv{+id, +sw, +ru, _, +re, +csw, enc, +mf, out}:
      H2.d_head(Hp.Hp.encode(enc, hs), id, sw, ru, end, re, csw, mf, out)
    case CData{+bs, +end} DEv{+id, +sw, +ru, +le, +re, +csw, enc, +mf, out}:
      +n = H2.len(bs)
      +av = H2.avail(csw, sw)
      H2.d_data(id, sw, ru, le, re, csw, enc, mf, out, bs, end, n, av,
        U32.is_le(n, av), U32.is_gt(av, 0))

type DOut is Data:
  DOut{s: Strm, csw: U32, enc: Hp.HEnc, out: List<&2, List<&2, U32>>}

def H2.d_fin(ev: DEv, q: List<&2, Chunk>) -> DOut:
  match ev:
    case DEv{id, sw, ru, le, re, csw, enc, _, out}:
      DOut{Strm{id, sw, ru, le, re, q}, csw, enc, out}

def H2.drain(q: List<&2, Chunk>, st: DStep) -> DOut:
  match q st:
    case rest DStop{ev, left}: H2.d_fin(ev, Con{left, rest})
    case Nil{} DGo{ev}: H2.d_fin(ev, Nil{})
    case Con{ch, rest} DGo{ev}: H2.drain(rest, H2.d_one(ch, ev))

type FEv is Data:
  FEv{csw: U32, enc: Hp.HEnc, mf: U32, out: List<&2, List<&2, U32>>, kept: List<&2, Strm>}

def H2.f_merge(d: DOut, +mf: U32, kept: List<&2, Strm>) -> FEv:
  match d:
    case DOut{+s, csw, enc, out}:
      FEv{csw, enc, mf, out, H2.s_keep(s, kept, Bool.not(H2.s_done(s)))}

def H2.f_one(s: Strm, ev: FEv) -> FEv:
  match s ev:
    case Strm{id, sw, ru, le, re, q} FEv{csw, enc, +mf, out, kept}:
      H2.f_merge(H2.drain(q, DGo{DEv{id, sw, ru, le, re, csw, enc, mf, out}}), mf, kept)

def H2.f_go(ss: List<&2, Strm>, ev: FEv) -> FEv:
  match ss:
    case Nil{}: ev
    case Con{s, t}: H2.f_go(t, H2.f_one(s, ev))

def H2.peer_mf(p: H2Peer) -> U32:
  match p:
    case H2Peer{mf, _, _}: mf

def H2.f_fin(c: H2, ev: FEv) -> H2:
  match c ev:
    case H2{cfg, peer, rd, dec, _, _, crused, _, rs, cont, last, next, +draining, +dead, _, evs} FEv{csw, enc, _, out, kept}:
      +nss = List.reverse(&2, Strm, kept)
      H2{cfg, peer, rd, dec, enc, csw, crused, nss, rs, cont, last, next, draining,
        H2.drain_check(draining, dead, nss), out, evs}

def H2.flush(c: H2) -> H2:
  match c:
    case H2{cfg, +peer, rd, dec, +enc, +csw, crused, +ss, rs, cont, last, next, draining, dead, +out, evs}:
      H2.f_fin(H2{cfg, peer, rd, dec, enc, csw, crused, ss, rs, cont, last, next, draining, dead, out, evs},
        H2.f_go(ss, FEv{csw, enc, H2.peer_mf(peer), out, Nil{}}))

# Receiving
# ---------

def H2.with_dec(c: H2, d: Hp.HDec) -> H2:
  match c:
    case H2{cfg, peer, rd, _, enc, csw, crused, ss, rs, cont, last, next, draining, dead, out, evs}:
      H2{cfg, peer, rd, d, enc, csw, crused, ss, rs, cont, last, next, draining, dead, out, evs}

def H2.with_enc(c: H2, e: Hp.HEnc) -> H2:
  match c:
    case H2{cfg, peer, rd, dec, _, csw, crused, ss, rs, cont, last, next, draining, dead, out, evs}:
      H2{cfg, peer, rd, dec, e, csw, crused, ss, rs, cont, last, next, draining, dead, out, evs}

def H2.enc_of(c: H2) -> Hp.HEnc:
  match c:
    case H2{_, _, _, _, enc, _, _, _, _, _, _, _, _, _, _, _}: enc

def H2.with_peer(c: H2, p: H2Peer) -> H2:
  match c:
    case H2{cfg, _, rd, dec, enc, csw, crused, ss, rs, cont, last, next, draining, dead, out, evs}:
      H2{cfg, p, rd, dec, enc, csw, crused, ss, rs, cont, last, next, draining, dead, out, evs}

def H2.with_last(c: H2, +l: U32) -> H2:
  match c:
    case H2{cfg, peer, rd, dec, enc, csw, crused, ss, rs, cont, _, next, draining, dead, out, evs}:
      H2{cfg, peer, rd, dec, enc, csw, crused, ss, rs, cont, l, next, draining, dead, out, evs}

def H2.with_next(c: H2, +n: U32) -> H2:
  match c:
    case H2{cfg, peer, rd, dec, enc, csw, crused, ss, rs, cont, last, _, draining, dead, out, evs}:
      H2{cfg, peer, rd, dec, enc, csw, crused, ss, rs, cont, last, n, draining, dead, out, evs}

def H2.with_csw(c: H2, +w: U32) -> H2:
  match c:
    case H2{cfg, peer, rd, dec, enc, _, crused, ss, rs, cont, last, next, draining, dead, out, evs}:
      H2{cfg, peer, rd, dec, enc, w, crused, ss, rs, cont, last, next, draining, dead, out, evs}

def H2.csw_of(c: H2) -> U32:
  match c:
    case H2{_, _, _, _, _, csw, _, _, _, _, _, _, _, _, _, _}: csw

def H2.cfg_init(cfg: H2Cfg) -> U32:
  match cfg:
    case H2Cfg{_, _, _, init, _, _, _}: init

def H2.cfg_cwin(cfg: H2Cfg) -> U32:
  match cfg:
    case H2Cfg{_, _, _, _, cwin, _, _}: cwin

def H2.cfg_ms(cfg: H2Cfg) -> U32:
  match cfg:
    case H2Cfg{_, _, _, _, _, ms, _}: ms

def H2.cfg_cap(cfg: H2Cfg) -> U32:
  match cfg:
    case H2Cfg{_, _, _, _, _, _, cap}: cap

def H2.cfg_mf(cfg: H2Cfg) -> U32:
  match cfg:
    case H2Cfg{_, _, mf, _, _, _, _}: mf

# Resets sid: sends RST_STREAM, removes stream, records sid in reset_sids, notifies app.
def H2.rst(+c: H2, +sid: U32, +code: U32) -> H2:
  H2.ev1(H2.with_reset(H2.with_streams(H2.out1(c, H2.frame(3, 0, sid, H2.be32(code, Nil{}))),
    H2.s_del(H2.streams(c), sid)), sid), EvRst{sid, code})

# Resets sid quietly without emitting EvRst (used for rejecting refused/closed streams).
def H2.rst_quiet(+c: H2, +sid: U32, +code: U32) -> H2:
  H2.with_reset(H2.with_streams(H2.out1(c, H2.frame(3, 0, sid, H2.be32(code, Nil{}))),
    H2.s_del(H2.streams(c), sid)), sid)

def H2.put_strm.go(+c: H2, +s: Strm, done: Bool) -> H2:
  match done:
    case True{}: H2.with_streams(c, H2.s_del(H2.streams(c), H2.s_id(s)))
    case False{}: H2.with_streams(c, H2.s_put(H2.streams(c), s))

def H2.put_strm(c: H2, +s: Strm) -> H2:
  H2.put_strm.go(c, s, H2.s_done(s))

def H2.bit(+flags: U32, +b: U32) -> Bool:
  Bool.not(U32.is_zero(U32.and(flags, b)))

def H2.unpad_split(split: ByteSplit) -> Maybe<&2, List<&2, U32>>:
  match split:
    case ByteSplit{hd, _}: Some{hd}

def H2.unpad.go(t: List<&2, U32>, +n: U32, +tlen: U32, bad: Bool) -> Maybe<&2, List<&2, U32>>:
  match bad:
    case True{}: None{}
    case False{}: H2.unpad_split(H2.split(t, U32.sub(tlen, n)))

def H2.unpad(padded: Bool, p: List<&2, U32>) -> Maybe<&2, List<&2, U32>>:
  match padded p:
    case False{} q: Some{q}
    case True{} Nil{}: None{}
    case True{} Con{+n, +t}:
      +tlen = H2.len(t)
      H2.unpad.go(t, n, tlen, U32.is_gt(n, tlen))

def H2.unprio(prio: Bool, m: Maybe<&2, List<&2, U32>>) -> Maybe<&2, List<&2, U32>>:
  match prio m:
    case False{} x: x
    case True{} None{}: None{}
    case True{} Some{Con{_, Con{_, Con{_, Con{_, Con{_, t}}}}}}: Some{t}
    case True{} Some{_}: None{}

def H2.crused_of(c: H2) -> U32:
  match c:
    case H2{_, _, _, _, _, _, crused, _, _, _, _, _, _, _, _, _}: crused

def H2.c_replenish.go(full: Bool, c: H2) -> H2:
  match full c:
    case True{} H2{cfg, peer, rd, dec, enc, csw, +crused, ss, rs, cont, last, next, draining, dead, out, evs}:
      H2{cfg, peer, rd, dec, enc, csw, 0, ss, rs, cont, last, next, draining, dead, Con{H2.wu(0, crused), out}, evs}
    case False{} x: x

def H2.add_crused(c: H2, +n: U32) -> H2:
  match c:
    case H2{cfg, peer, rd, dec, enc, csw, crused, ss, rs, cont, last, next, draining, dead, out, evs}:
      H2{cfg, peer, rd, dec, enc, csw, U32.add(crused, n), ss, rs, cont, last, next, draining, dead, out, evs}

def H2.c_replenish(+c: H2) -> H2:
  H2.c_replenish.go(U32.is_ge(H2.crused_of(c), U32.div(H2.cfg_cwin(H2.cfg_of(c)), 2)), c)

def H2.s_replenish.go(c: H2, +id: U32, +sw: U32, +ru: U32, +le: Bool, +re: Bool, q: List<&2, Chunk>, full: Bool) -> H2:
  match full:
    case True{}: H2.put_strm(H2.out1(c, H2.wu(id, ru)), Strm{id, sw, 0, le, re, q})
    case False{}: H2.put_strm(c, Strm{id, sw, ru, le, re, q})

def H2.s_replenish(c: H2, s: Strm, +half: U32) -> H2:
  match s:
    case Strm{+id, sw, +ru, le, +re, q}:
      H2.s_replenish.go(c, id, sw, ru, le, re, q, U32.is_ge(ru, half) && Bool.not(re))

# DATA
# ----

def H2.data_ok(+c: H2, d: Maybe<&2, List<&2, U32>>, s: Strm, +sid: U32, +end: Bool, +n: U32) -> H2:
  match d s:
    case None{} _: H2.fail(c, H2.protocol_error(), "DATA padding as long as its payload")
    case Some{bs} Strm{id, sw, ru, le, _, q}:
      H2.s_replenish(H2.ev1(c, EvData{sid, bs, end}), Strm{id, sw, U32.add(ru, n), le, end, q},
        U32.div(H2.cfg_init(H2.cfg_of(c)), 2))

def H2.data_s.go(+c: H2, s: Strm, +sid: U32, +flags: U32, p: List<&2, U32>, +n: U32, closed: Bool, over: Bool) -> H2:
  match closed over:
    case True{} _: H2.rst(c, sid, H2.stream_closed())
    case False{} True{}: H2.rst(c, sid, H2.flow_control_error())
    case False{} False{}: H2.data_ok(c, H2.unpad(H2.bit(flags, 8), p), s, sid, H2.bit(flags, 1), n)

def H2.data_missing(+c: H2, +sid: U32, was_reset: Bool, was_opened: Bool) -> H2:
  match was_reset was_opened:
    # RFC 9113 s5.1: ignore late DATA on a stream we already sent RST_STREAM for.
    case True{} _: c
    case False{} True{}: H2.rst_quiet(c, sid, H2.stream_closed())
    case False{} False{}: H2.fail(c, H2.protocol_error(), "DATA on idle stream " ++ U32.show(sid))

def H2.data_s(+c: H2, m: Maybe<&2, Strm>, +sid: U32, +flags: U32, p: List<&2, U32>, +n: U32) -> H2:
  match m:
    case None{}: H2.data_missing(c, sid, H2.is_reset(c, sid), H2.was_opened(c, sid))
    case Some{Strm{id, sw, +ru, le, +re, q}}:
      H2.data_s.go(c, Strm{id, sw, ru, le, re, q}, sid, flags, p, n, re,
        U32.is_gt(U32.add(ru, n), H2.cfg_init(H2.cfg_of(c))))

def H2.data_in.go(+c: H2, +sid: U32, +flags: U32, p: List<&2, U32>, +n: U32, zero: Bool, over: Bool) -> H2:
  match zero over:
    case True{} _: H2.fail(c, H2.protocol_error(), "DATA on stream 0")
    case False{} True{}: H2.fail(c, H2.flow_control_error(), "DATA past the connection's window")
    case False{} False{}:
      H2.c_replenish(H2.data_s(H2.add_crused(c, n), H2.s_get(H2.streams(c), sid), sid, flags, p, n))

def H2.data_in(+c: H2, +sid: U32, +flags: U32, +p: List<&2, U32>) -> H2:
  +n = H2.len(p)
  H2.data_in.go(c, sid, flags, p, n, U32.is_zero(sid),
    U32.is_gt(U32.add(H2.crused_of(c), n), H2.cfg_cwin(H2.cfg_of(c))))

# HEADERS and CONTINUATION
# ------------------------

def H2.dec_of(c: H2) -> Hp.HDec:
  match c:
    case H2{_, _, _, dec, _, _, _, _, _, _, _, _, _, _, _, _}: dec

def H2.hdrs_old(c: H2, s: Strm, +sid: U32, hs: List<&2, Hp.Header>, +end: Bool) -> H2:
  match s:
    case Strm{id, sw, ru, le, re, q}:
      match re:
        case True{}: H2.rst(c, sid, H2.stream_closed())
        case False{}: H2.put_strm(H2.ev1(c, EvHeaders{sid, hs, end}), Strm{id, sw, ru, le, end, q})

def H2.peer_init(p: H2Peer) -> U32:
  match p:
    case H2Peer{_, init, _}: init

def H2.hdrs_new(+c: H2, +sid: U32, hs: List<&2, Hp.Header>, +end: Bool, draining: Bool, full: Bool) -> H2:
  match draining full:
    # RFC 9113 s6.8: after sending GOAWAY, refuse new streams > last without advancing last.
    case True{} _: H2.rst_quiet(c, sid, H2.refused_stream())
    case False{} True{}: H2.rst(H2.with_last(c, sid), sid, H2.refused_stream())
    case False{} False{}:
      H2.ev1(H2.put_strm(H2.with_last(c, sid),
        Strm{sid, U32.add(H2.bias(), H2.peer_init(H2.peer_of(c))), 0, False{}, end, Nil{}}),
        EvHeaders{sid, hs, end})

# RFC 9113 s5.1:
#  1. If we already sent RST_STREAM on sid (in reset_sids), silently ignore late HEADERS
#     (HPACK decoder state has already been updated by H2.block!).
#  2. If sid opens a new client-initiated stream on a server, accept (unless draining/full).
#  3. If sid was previously opened (by either side) and closed, reply with RST_STREAM(STREAM_CLOSED)
#     rather than tearing down the connection with PROTOCOL_ERROR.
#  4. Otherwise (truly idle/invalid stream), connection PROTOCOL_ERROR.
def H2.hdrs_none(+c: H2, +sid: U32, hs: List<&2, Hp.Header>, +end: Bool,
  was_reset: Bool, opens: Bool, closed: Bool) -> H2:
  match was_reset opens closed:
    case True{} _ _: c
    case False{} True{} _:
      H2.hdrs_new(c, sid, hs, end, H2.is_draining(c),
        U32.is_ge(H2.s_count(H2.streams(c), H2.server(c)), H2.cfg_ms(H2.cfg_of(c))))
    case False{} False{} True{}:
      H2.rst_quiet(c, sid, H2.stream_closed())
    case False{} False{} False{}:
      H2.fail(c, H2.protocol_error(), "HEADERS on stream " ++ U32.show(sid) ++ ", which no one opened")

def H2.hdrs(+c: H2, m: Maybe<&2, Strm>, +sid: U32, hs: List<&2, Hp.Header>, +end: Bool) -> H2:
  match m:
    case Some{st}: H2.hdrs_old(c, st, sid, hs, end)
    case None{}:
      H2.hdrs_none(c, sid, hs, end,
        H2.is_reset(c, sid),
        H2.server(c) && Bool.not(U32.is_even(sid)) && U32.is_gt(sid, H2.last_of(c)),
        H2.was_opened(c, sid))

def H2.block.got(+c: H2, r: Result<&2, &2, String, Hp.HBlock>, +sid: U32, +end: Bool) -> H2:
  match r:
    case Fail{e}: H2.fail(c, H2.compression_error(), e)
    case Done{Hp.HBlock{d2, hs}}: H2.hdrs(H2.with_dec(c, d2), H2.s_get(H2.streams(c), sid), sid, hs, end)

def H2.block(+c: H2, +sid: U32, +end: Bool, bs: List<&2, U32>) -> H2:
  H2.block.got(c, Hp.Hp.decode(H2.dec_of(c), bs), sid, end)

def H2.frag(+c: H2, +sid: U32, +end: Bool, +bs: List<&2, U32>, big: Bool, done: Bool) -> H2:
  match big done:
    case True{} _: H2.fail(c, H2.enhance_your_calm(), "header block exceeds header list limit")
    case False{} True{}: H2.block(H2.with_cont(c, None{}), sid, end, bs)
    case False{} False{}: H2.with_cont(c, Some{HCont{sid, end, bs}})

def H2.frag_in(+c: H2, +sid: U32, +end: Bool, +bs: List<&2, U32>, done: Bool) -> H2:
  H2.frag(c, sid, end, bs, U32.is_gt(H2.len(bs), H2.cfg_cap(H2.cfg_of(c))), done)

def H2.headers_in.go(+c: H2, +sid: U32, +flags: U32, m: Maybe<&2, List<&2, U32>>) -> H2:
  match m:
    case None{}: H2.fail(c, H2.protocol_error(), "HEADERS padding or priority past its payload")
    case Some{bs}: H2.frag_in(c, sid, H2.bit(flags, 1), bs, H2.bit(flags, 4))

def H2.headers_in(+c: H2, +sid: U32, +flags: U32, p: List<&2, U32>, zero: Bool) -> H2:
  match zero:
    case True{}: H2.fail(c, H2.protocol_error(), "HEADERS on stream 0")
    case False{}: H2.headers_in.go(c, sid, flags, H2.unprio(H2.bit(flags, 32), H2.unpad(H2.bit(flags, 8), p)))

def H2.cont_in.go(+c: H2, +ksid: U32, +end: Bool, acc: List<&2, U32>, +flags: U32, p: List<&2, U32>, ok: Bool) -> H2:
  match ok:
    case True{}: H2.frag_in(c, ksid, end, H2.append_bytes(acc, p), H2.bit(flags, 4))
    case False{}: H2.fail(c, H2.protocol_error(), "unexpected frame inside a header block")

def H2.cont_in(+c: H2, k: HCont, +ty: U32, +sid: U32, +flags: U32, p: List<&2, U32>) -> H2:
  match k:
    case HCont{+ksid, +end, acc}:
      H2.cont_in.go(c, ksid, end, acc, flags, p, U32.is_eq(ty, 9) && U32.is_eq(sid, ksid))

# SETTINGS
# --------

def H2.s_shift(ss: List<&2, Strm>, +old: U32, +new: U32) -> List<&2, Strm>:
  match ss:
    case Nil{}: Nil{}
    case Con{Strm{id, sw, ru, le, re, q}, t}:
      Con{Strm{id, U32.add(U32.sub(sw, old), new), ru, le, re, q}, H2.s_shift(t, old, new)}

def H2.set_window.go(+c: H2, +v: U32, p: H2Peer) -> H2:
  match p:
    case H2Peer{mf, +init, ms}:
      H2.with_peer(H2.with_streams(c, H2.s_shift(H2.streams(c), init, v)), H2Peer{mf, v, ms})

def H2.set_window(+c: H2, +v: U32, big: Bool) -> H2:
  match big:
    case True{}: H2.fail(c, H2.flow_control_error(), "SETTINGS_INITIAL_WINDOW_SIZE past 2^31-1")
    case False{}: H2.set_window.go(c, v, H2.peer_of(c))

def H2.set_frame.go(c: H2, +v: U32, p: H2Peer) -> H2:
  match p:
    case H2Peer{_, init, ms}: H2.with_peer(c, H2Peer{v, init, ms})

def H2.set_frame(+c: H2, +v: U32, bad: Bool) -> H2:
  match bad:
    case True{}: H2.fail(c, H2.protocol_error(), "SETTINGS_MAX_FRAME_SIZE out of range")
    case False{}: H2.set_frame.go(c, v, H2.peer_of(c))

def H2.set_streams.go(c: H2, +v: U32, p: H2Peer) -> H2:
  match p:
    case H2Peer{mf, init, _}: H2.with_peer(c, H2Peer{mf, init, v})

def H2.set_streams(+c: H2, +v: U32) -> H2:
  H2.set_streams.go(c, v, H2.peer_of(c))

def H2.set_push(+c: H2, bad: Bool) -> H2:
  match bad:
    case True{}: H2.fail(c, H2.protocol_error(), "SETTINGS_ENABLE_PUSH neither 0 nor 1")
    case False{}: c

def H2.set1(+c: H2, id: U32, +v: U32) -> H2:
  match id:
    case 1: H2.with_enc(c, Hp.Hp.enc_resize(H2.enc_of(c), U32.min(v, 4096)))
    case 2: H2.set_push(c, U32.is_gt(v, 1))
    case 3: H2.set_streams(c, v)
    case 4: H2.set_window(c, v, U32.is_gt(v, H2.max_window()))
    case 5: H2.set_frame(c, v, U32.is_lt(v, 16384) || U32.is_gt(v, 16777215))
    case _: c

def H2.set_all(p: List<&2, U32>, c: H2) -> H2:
  match p:
    case Con{a, Con{b, Con{w, Con{x, Con{y, Con{z, t}}}}}}:
      H2.set_all(t, H2.set1(c, U32.or(U32.shln(a, 8n), b),
        U32.or(U32.shln(w, 24n), U32.or(U32.shln(x, 16n), U32.or(U32.shln(y, 8n), z)))))
    case _: c

def H2.ack_settings.go(c: H2, dead: Bool) -> H2:
  match dead:
    case True{}: c
    case False{}: H2.out1(c, H2.frame(4, 1, 0, Nil{}))

def H2.ack_settings(+c: H2) -> H2:
  H2.ack_settings.go(c, H2.is_dead(c))

def H2.settings_in.go(+c: H2, p: List<&2, U32>, zero: Bool, ack: Bool, empty: Bool, whole: Bool) -> H2:
  match zero ack empty whole:
    case False{} _ _ _: H2.fail(c, H2.protocol_error(), "SETTINGS on a stream")
    case True{} True{} True{} _: c
    case True{} True{} False{} _: H2.fail(c, H2.frame_size_error(), "SETTINGS ACK with a payload")
    case True{} False{} _ False{}: H2.fail(c, H2.frame_size_error(), "SETTINGS not a multiple of 6 bytes")
    case True{} False{} _ True{}: H2.flush(H2.ack_settings(H2.set_all(p, c)))

def H2.settings_in(+c: H2, +sid: U32, +flags: U32, +p: List<&2, U32>) -> H2:
  H2.settings_in.go(c, p, U32.is_zero(sid), H2.bit(flags, 1), List.is_empty(&2, U32, p),
    U32.is_zero(U32.mod(H2.len(p), 6)))

# PING, GOAWAY, WINDOW_UPDATE, RST_STREAM, PRIORITY
# -------------------------------------------------

def H2.ping_in(+c: H2, zero: Bool, eight: Bool, ack: Bool, p: List<&2, U32>) -> H2:
  match zero eight ack:
    case False{} _ _: H2.fail(c, H2.protocol_error(), "PING on a stream")
    case True{} False{} _: H2.fail(c, H2.frame_size_error(), "PING payload not 8 bytes")
    case True{} True{} True{}: H2.ev1(c, EvPingAck{p})
    case True{} True{} False{}: H2.out1(c, H2.frame(6, 1, 0, p))

def H2.refused.pick(+id: U32, rest: List<&2, U32>, hit: Bool) -> List<&2, U32>:
  match hit:
    case True{}: Con{id, rest}
    case False{}: rest

def H2.refused(ss: List<&2, Strm>, +last: U32, +server: Bool) -> List<&2, U32>:
  match ss:
    case Nil{}: Nil{}
    case Con{Strm{+id, _, _, _, _, _}, t}:
      H2.refused.pick(id, H2.refused(t, last, server), H2.mine(id, server) && U32.is_gt(id, last))

def H2.refuse_all(ids: List<&2, U32>, +c: H2) -> H2:
  match ids:
    case Nil{}: c
    case Con{+id, t}:
      H2.refuse_all(t, H2.ev1(H2.with_streams(c, H2.s_del(H2.streams(c), id)), EvRst{id, H2.refused_stream()}))

def H2.goaway_in(+c: H2, zero: Bool, short: Bool, +p: List<&2, U32>) -> H2:
  match zero short:
    case False{} _: H2.fail(c, H2.protocol_error(), "GOAWAY on a stream")
    case True{} True{}: H2.fail(c, H2.frame_size_error(), "GOAWAY under 8 bytes")
    case True{} False{}:
      +last = U32.and(H2.get32(p), H2.max_window())
      H2.refuse_all(H2.refused(H2.streams(c), last, H2.server(c)),
        H2.ev1(H2.with_next(c, 4294967295), EvGoaway{last, H2.get32(List.drop(&2, U32, p, 4n))}))

def H2.wu_conn(+c: H2, +inc: U32, zero: Bool, over: Bool) -> H2:
  match zero over:
    case True{} _: H2.fail(c, H2.protocol_error(), "WINDOW_UPDATE of 0")
    case False{} True{}: H2.fail(c, H2.flow_control_error(), "connection window past 2^31-1")
    case False{} False{}: H2.flush(H2.with_csw(c, U32.add(H2.csw_of(c), inc)))

def H2.wu_strm.go(+c: H2, +inc: U32, zero: Bool, over: Bool, s: Strm) -> H2:
  match zero over s:
    case True{} _ Strm{+id, _, _, _, _, _}: H2.rst(c, id, H2.protocol_error())
    case False{} True{} Strm{+id, _, _, _, _, _}: H2.rst(c, id, H2.flow_control_error())
    case False{} False{} Strm{id, sw, ru, le, re, q}:
      H2.flush(H2.put_strm(c, Strm{id, U32.add(sw, inc), ru, le, re, q}))

def H2.wu_strm(+c: H2, m: Maybe<&2, Strm>, +inc: U32) -> H2:
  match m:
    case None{}: c
    case Some{Strm{id, +sw, ru, le, re, q}}:
      H2.wu_strm.go(c, inc, U32.is_zero(inc), U32.is_gt(inc, U32.sub(4294967295, sw)),
        Strm{id, sw, ru, le, re, q})

def H2.wu_in.go(+c: H2, +sid: U32, +inc: U32, conn: Bool) -> H2:
  match conn:
    case True{}: H2.wu_conn(c, inc, U32.is_zero(inc), U32.is_gt(inc, U32.sub(H2.max_window(), H2.csw_of(c))))
    case False{}: H2.wu_strm(c, H2.s_get(H2.streams(c), sid), inc)

def H2.wu_in(+c: H2, +sid: U32, four: Bool, +p: List<&2, U32>) -> H2:
  match four:
    case False{}: H2.fail(c, H2.frame_size_error(), "WINDOW_UPDATE not 4 bytes")
    case True{}: H2.wu_in.go(c, sid, U32.and(H2.get32(p), H2.max_window()), U32.is_zero(sid))

def H2.rst_in.go(+c: H2, m: Maybe<&2, Strm>, +sid: U32, +code: U32) -> H2:
  match m:
    case None{}: c
    case Some{_}: H2.ev1(H2.with_streams(c, H2.s_del(H2.streams(c), sid)), EvRst{sid, code})

def H2.rst_in(+c: H2, +sid: U32, zero: Bool, four: Bool, +p: List<&2, U32>) -> H2:
  match zero four:
    case True{} _: H2.fail(c, H2.protocol_error(), "RST_STREAM on stream 0")
    case False{} False{}: H2.fail(c, H2.frame_size_error(), "RST_STREAM not 4 bytes")
    case False{} True{}: H2.rst_in.go(c, H2.s_get(H2.streams(c), sid), sid, H2.get32(p))

def H2.prio_in(+c: H2, +sid: U32, zero: Bool, five: Bool) -> H2:
  match zero five:
    case True{} _: H2.fail(c, H2.protocol_error(), "PRIORITY on stream 0")
    case False{} False{}: H2.rst(c, sid, H2.frame_size_error())
    case False{} True{}: c

# Frame dispatch
# --------------

def H2.on.ty(+c: H2, ty: U32, +flags: U32, +sid: U32, +p: List<&2, U32>) -> H2:
  match ty:
    case 0: H2.data_in(c, sid, flags, p)
    case 1: H2.headers_in(c, sid, flags, p, U32.is_zero(sid))
    case 2: H2.prio_in(c, sid, U32.is_zero(sid), U32.is_eq(H2.len(p), 5))
    case 3: H2.rst_in(c, sid, U32.is_zero(sid), U32.is_eq(H2.len(p), 4), p)
    case 4: H2.settings_in(c, sid, flags, p)
    case 5: H2.fail(c, H2.protocol_error(), "PUSH_PROMISE received with push disabled")
    case 6: H2.ping_in(c, U32.is_zero(sid), U32.is_eq(H2.len(p), 8), H2.bit(flags, 1), p)
    case 7: H2.goaway_in(c, U32.is_zero(sid), U32.is_lt(H2.len(p), 8), p)
    case 8: H2.wu_in(c, sid, U32.is_eq(H2.len(p), 4), p)
    case 9: H2.fail(c, H2.protocol_error(), "CONTINUATION outside a header block")
    case _: c

def H2.on.go(dead: Bool, k: Maybe<&2, HCont>, +c: H2, f: Frame) -> H2:
  match dead k f:
    case True{} _ _: c
    case False{} Some{kk} Frame{+ty, +flags, +sid, p}: H2.cont_in(c, kk, ty, sid, flags, p)
    case False{} None{} Frame{ty, +flags, +sid, +p}: H2.on.ty(c, ty, flags, sid, p)

def H2.on(+c: H2, f: Frame) -> H2:
  H2.on.go(H2.is_dead(c), H2.cont_of(c), c, f)

# Bytes in
# --------

def H2.on_all(fs: List<&2, Frame>, c: H2) -> H2:
  match fs:
    case Nil{}: c
    case Con{f, t}: H2.on_all(t, H2.on(c, f))

def H2.rd_err(+c: H2, rd: FRd) -> H2:
  match rd:
    case FBad{code, why}: H2.fail(c, code, why)
    case _: c

def H2.rd_of(c: H2) -> FRd:
  match c:
    case H2{_, _, rd, _, _, _, _, _, _, _, _, _, _, _, _, _}: rd

def H2.with_rd(c: H2, r: FRd) -> H2:
  match c:
    case H2{cfg, peer, _, dec, enc, csw, crused, ss, rs, cont, last, next, draining, dead, out, evs}:
      H2{cfg, peer, r, dec, enc, csw, crused, ss, rs, cont, last, next, draining, dead, out, evs}

def H2.feed.got(c: H2, fed: FFed) -> H2:
  match fed:
    case FFed{+r, frames}: H2.rd_err(H2.on_all(frames, H2.with_rd(c, r)), r)

def H2.feed(+c: H2, bs: List<&2, U32>) -> H2:
  H2.feed.got(c, H2.read(H2.rd_of(c), bs, H2.cfg_mf(H2.cfg_of(c))))

# Application operations
# ----------------------

type H2Opened is Data:
  H2Opened{c: H2, sid: U32}

def H2.rewrite_scheme_one(h: Hp.Header) -> Hp.Header:
  match h:
    case Hp.Header{":scheme", "http"}: Hp.Header{":scheme", "https"}
    case other: other

def H2.rewrite_scheme(tls: Bool, hs: List<&2, Hp.Header>) -> List<&2, Hp.Header>:
  match tls hs:
    case False{} list: list
    case True{} Nil{}: Nil{}
    case True{} Con{h, t}: Con{H2.rewrite_scheme_one(h), H2.rewrite_scheme(True{}, t)}

def H2.open.go(+c: H2, hs: List<&2, Hp.Header>, +end: Bool, +sid: U32, ok: Bool) -> H2Opened:
  match ok:
    case True{}:
      H2Opened{H2.flush(H2.put_strm(H2.with_next(c, U32.add(sid, 2)),
        Strm{sid, U32.add(H2.bias(), H2.peer_init(H2.peer_of(c))), 0, False{}, False{},
          [CHead{H2.rewrite_scheme(H2.is_tls(c), hs), end}]})), sid}
    case False{}:
      H2Opened{c, 0}

def H2.open(+c: H2, hs: List<&2, Hp.Header>, +end: Bool) -> H2Opened:
  H2.open.go(c, hs, end, H2.next_of(c),
    Bool.not(H2.is_dead(c) || H2.is_draining(c) || H2.server(c)) && U32.is_le(H2.next_of(c), H2.max_window()))

def H2.send.go(c: H2, m: Maybe<&2, Strm>, ch: Chunk) -> H2:
  match m:
    case None{}: c
    case Some{Strm{id, sw, ru, le, re, q}}:
      match le:
        case True{}: c
        case False{}: H2.flush(H2.put_strm(c, Strm{id, sw, ru, le, re, List.append(&2, Chunk, q, [ch])}))

def H2.send(+c: H2, +sid: U32, ch: Chunk) -> H2:
  H2.send.go(c, H2.s_get(H2.streams(c), sid), ch)

# Reset sid (e.g. CANCEL on deadline): sends RST_STREAM, removes sid from active streams,
# AND records sid in reset_sids so late in-flight peer frames are silently ignored!
def H2.reset.go(+c: H2, m: Maybe<&2, Strm>, +sid: U32, +code: U32) -> H2:
  match m:
    case None{}: c
    case Some{_}:
      H2.with_reset(H2.with_streams(H2.out1(c, H2.frame(3, 0, sid, H2.be32(code, Nil{}))),
        H2.s_del(H2.streams(c), sid)), sid)

def H2.reset(+c: H2, +sid: U32, +code: U32) -> H2:
  H2.reset.go(c, H2.s_get(H2.streams(c), sid), sid, code)

# Queue an 8-byte PING frame (padded/truncated to 8 bytes if needed).
def H2.pad8(n: Nat, bs: List<&2, U32>) -> List<&2, U32>:
  match n bs:
    case 0n _: Nil{}
    case 1n+p Nil{}: Con{0, H2.pad8(p, Nil{})}
    case 1n+p Con{b, t}: Con{U32.and(b, 255), H2.pad8(p, t)}

def H2.ping(c: H2, data: List<&2, U32>) -> H2:
  match c:
    case H2{cfg, peer, rd, dec, enc, csw, crused, ss, rs, cont, last, next, draining, +dead, out, evs}:
      match dead:
        case True{}:
          H2{cfg, peer, rd, dec, enc, csw, crused, ss, rs, cont, last, next, draining, True{}, out, evs}
        case False{}:
          H2{cfg, peer, rd, dec, enc, csw, crused, ss, rs, cont, last, next, draining, False{},
            Con{H2.frame(6, 0, 0, H2.pad8(8n, data)), out}, evs}

# Graceful GOAWAY drain: sends GOAWAY(last, code) and rejects new streams while letting
# active streams finish; transitions dead = True as soon as active streams become empty.
def H2.drain_close(c: H2, +code: U32) -> H2:
  match c:
    case H2{cfg, peer, rd, dec, enc, csw, crused, +ss, rs, cont, +last, next, draining, dead, out, evs}:
      match draining dead:
        case _ True{}:
          H2{cfg, peer, rd, dec, enc, csw, crused, ss, rs, cont, last, next, True{}, True{}, out, evs}
        case True{} False{}:
          H2{cfg, peer, rd, dec, enc, csw, crused, ss, rs, cont, last, next, True{},
            List.is_empty(&2, Strm, ss), out, evs}
        case False{} False{}:
          H2{cfg, peer, rd, dec, enc, csw, crused, ss, rs, cont, last, next, True{},
            List.is_empty(&2, Strm, ss),
            Con{H2.frame(7, 0, 0, H2.be32(last, H2.be32(code, Nil{}))), out}, evs}

# Immediate close: sends GOAWAY (unless already sent while draining) and marks dead = True.
def H2.close(c: H2, +code: U32) -> H2:
  match c:
    case H2{cfg, peer, rd, dec, enc, csw, crused, ss, rs, cont, +last, next, draining, dead, out, evs}:
      match draining dead:
        case _ True{}:
          H2{cfg, peer, rd, dec, enc, csw, crused, ss, rs, cont, last, next, True{}, True{}, out, evs}
        case True{} False{}:
          H2{cfg, peer, rd, dec, enc, csw, crused, ss, rs, cont, last, next, True{}, True{}, out, evs}
        case False{} False{}:
          H2{cfg, peer, rd, dec, enc, csw, crused, ss, rs, cont, last, next, True{}, True{},
            Con{H2.frame(7, 0, 0, H2.be32(last, H2.be32(code, Nil{}))), out}, evs}

type H2Take is Data:
  H2Take{c: H2, bytes: List<&2, U32>, evs: List<&2, H2Ev>}

def H2.take(c: H2) -> H2Take:
  match c:
    case H2{cfg, peer, rd, dec, enc, csw, crused, ss, rs, cont, last, next, draining, dead, out, evs}:
      H2Take{H2{cfg, peer, rd, dec, enc, csw, crused, ss, rs, cont, last, next, draining, dead, Nil{}, Nil{}},
        H2.concat_rev_chunks(out), List.reverse(&2, H2Ev, evs)}

def H2.over(c: H2) -> Bool:
  H2.is_dead(c)

def H2.take_bytes(t: H2Take) -> List<&2, U32>:
  match t:
    case H2Take{_, bs, _}: bs

def H2.take_evs(t: H2Take) -> List<&2, H2Ev>:
  match t:
    case H2Take{_, _, es}: es

def H2.opened(o: H2Opened) -> H2:
  match o:
    case H2Opened{c, _}: c

def H2.opened_sid(o: H2Opened) -> U32:
  match o:
    case H2Opened{_, sid}: sid
