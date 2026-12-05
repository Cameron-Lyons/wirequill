# Wirequill gRPC over HTTP/2 runtime: status codes, framing, gzip compression,
# configurable message size limits, binary (*-bin) metadata & grpc-status-details-bin,
# native TLS (h2s + mTLS) & h2c connections, PING keepalive, reconnect, and GOAWAY graceful shutdown.
# Portions of gRPC wire framing and UTF-8/percent-encoding adapted from bend-kube-runtime
# (MIT License, Copyright (c) 2026 Hung-Han (Henry) Chen).
import Base
import ./hpack.bend as Hp
import ./h2_wire.bend as Wire
import ./h2_conn.bend as H2
import ./transport.bend as Tr

# Status codes & core gRPC wire types
# ------------------------------------

type GStatus is Data:
  GStatus{code: U32, msg: String}

def GStatus.msg(st: GStatus) -> String:
  match st:
    case GStatus{_, m}: m

def Grpc.ok() -> U32:
  0

def Grpc.cancelled() -> U32:
  1

def Grpc.unknown() -> U32:
  2

def Grpc.invalid_argument() -> U32:
  3

def Grpc.deadline_exceeded() -> U32:
  4

def Grpc.not_found() -> U32:
  5

def Grpc.already_exists() -> U32:
  6

def Grpc.permission_denied() -> U32:
  7

def Grpc.resource_exhausted() -> U32:
  8

def Grpc.failed_precondition() -> U32:
  9

def Grpc.aborted() -> U32:
  10

def Grpc.out_of_range() -> U32:
  11

def Grpc.unimplemented() -> U32:
  12

def Grpc.internal() -> U32:
  13

def Grpc.unavailable() -> U32:
  14

def Grpc.data_loss() -> U32:
  15

def Grpc.unauthenticated() -> U32:
  16

def Grpc.default_max_message_bytes() -> U32:
  4194304

def Grpc.max() -> U32:
  4194304

def effective_limit(n: U32) -> U32:
  match n:
    case 0: Grpc.default_max_message_bytes()
    case v: v

# Message compression
# -------------------

type Compression is Data:
  Identity{}
  Gzip{}

def Compression.name(c: Compression) -> String:
  match c:
    case Identity{}: "identity"
    case Gzip{}: "gzip"

def parse_encoding_lower(is_id: Bool, is_gz: Bool) -> Maybe<&2, Compression>:
  match is_id is_gz:
    case True{} _: Some{Identity{}}
    case False{} True{}: Some{Gzip{}}
    case False{} False{}: None{}

def Compression.parse(s: String) -> Maybe<&2, Compression>:
  +low = String.to_lower(String.trim(s))
  parse_encoding_lower(String.is_empty(low) || String.eq(low, "identity"), String.eq(low, "gzip"))

def list_has_gzip(parts: List<&2, String>) -> Bool:
  match parts:
    case Nil{}: False{}
    case Con{p, t}: String.eq(String.to_lower(String.trim(p)), "gzip") || list_has_gzip(t)

def accepts_gzip_val(m: Maybe<&2, String>) -> Bool:
  match m:
    case None{}: False{}
    case Some{v}: list_has_gzip(String.split(v, ','))

def accepts_gzip(hs: List<&2, Hp.Header>) -> Bool:
  accepts_gzip_val(Hp.Header.find(hs, "grpc-accept-encoding"))

def negotiate_compression(desired: Compression, hs: List<&2, Hp.Header>) -> Compression:
  match desired:
    case Identity{}: Identity{}
    case Gzip{}: Bool.pick(Compression, accepts_gzip(hs), Gzip{}, Identity{})

def parse_grpc_encoding_val(m: Maybe<&2, String>) -> Maybe<&2, Compression>:
  match m:
    case None{}: Some{Identity{}}
    case Some{v}: Compression.parse(v)

def parse_grpc_encoding(hs: List<&2, Hp.Header>) -> Maybe<&2, Compression>:
  parse_grpc_encoding_val(Hp.Header.find(hs, "grpc-encoding"))

# UTF-8 helpers (tail-recursive)
# ------------------------------

type Utf8St is Data:
  Utf8St{code: U32, need: U32}

def utf8_bad() -> Char:
  Chr{65533}

def utf8_lead_go(a: Bool, c: Bool, two: Bool, three: Bool, four: Bool) -> U32:
  match a c two three four:
    case True{} _ _ _ _: 0
    case False{} True{} _ _ _: 4
    case False{} False{} True{} _ _: 1
    case False{} False{} False{} True{} _: 2
    case False{} False{} False{} False{} True{}: 3
    case _ _ _ _ _: 4

def utf8_lead(+b: U32) -> U32:
  utf8_lead_go(U32.is_lt(b, 128), U32.is_lt(b, 194), U32.is_lt(b, 224), U32.is_lt(b, 240), U32.is_lt(b, 245))

def utf8_is_cont(+b: U32) -> Bool:
  U32.is_eq((b .&. 192 : U32), 128)

def utf8_fresh_st(+b: U32, +k: U32, mid: Bool) -> Utf8St:
  match mid:
    case True{}: Utf8St{U32.and(b, U32.shrn(63, U32.to_nat(k))), k}
    case False{}: Utf8St{0, 0}

def utf8_fresh_out(+b: U32, acc: String, ascii: Bool, bad: Bool) -> String:
  match ascii bad:
    case True{} _: SCon{Chr{b}, acc}
    case False{} True{}: SCon{utf8_bad(), acc}
    case False{} False{}: acc

def utf8_next_cont(+code: U32, +need: U32, done: Bool) -> Utf8St:
  match done:
    case True{}: Utf8St{0, 0}
    case False{}: Utf8St{code, need}

def utf8_next_go(+code: U32, +need: U32, +b: U32, cont: Bool, idle: Bool) -> Utf8St:
  match cont idle:
    case True{} False{}:
      +n2 = U32.sub(need, 1)
      utf8_next_cont(((code << 6n) .|. (b .&. 63) : U32), n2, U32.is_zero(n2))
    case _ _:
      +k = utf8_lead(b)
      utf8_fresh_st(b, k, Bool.not(U32.is_zero(k)) && Bool.not(U32.is_eq(k, 4)))

def utf8_next(st: Utf8St, +b: U32) -> Utf8St:
  match st:
    case Utf8St{+code, +need}: utf8_next_go(code, need, b, utf8_is_cont(b), U32.is_zero(need))

def utf8_emit_cont(+code: U32, acc: String, done: Bool) -> String:
  match done:
    case True{}: SCon{Chr{code}, acc}
    case False{}: acc

def utf8_emit_go(+code: U32, +need: U32, +b: U32, acc: String, cont: Bool, idle: Bool) -> String:
  match cont idle:
    case True{} False{}: utf8_emit_cont(((code << 6n) .|. (b .&. 63) : U32), acc, U32.is_eq(need, 1))
    case False{} False{}:
      +k = utf8_lead(b)
      utf8_fresh_out(b, SCon{utf8_bad(), acc}, U32.is_zero(k), U32.is_eq(k, 4))
    case _ _:
      +k = utf8_lead(b)
      utf8_fresh_out(b, acc, U32.is_zero(k), U32.is_eq(k, 4))

def utf8_emit(st: Utf8St, +b: U32, acc: String) -> String:
  match st:
    case Utf8St{+code, +need}: utf8_emit_go(code, need, b, acc, utf8_is_cont(b), U32.is_zero(need))

def utf8_dec_end(s: String, whole: Bool) -> String:
  match whole:
    case True{}: s
    case False{}: s ++ SCon{utf8_bad(), SNil{}}

def utf8_dec_go(bs: List<&2, U32>, +st: Utf8St, acc: String) -> String:
  match bs st:
    case Nil{} Utf8St{_, need}: utf8_dec_end(String.reverse(acc), U32.is_zero(need))
    case Con{+b, t} cur: utf8_dec_go(t, utf8_next(cur, b), utf8_emit(cur, b, acc))

def utf8_decode_all(bs: List<&2, U32>) -> String:
  utf8_dec_go(bs, Utf8St{0, 0}, SNil{})

def utf8_put_rev(+c: U32, acc: List<&2, U32>, a: Bool, b: Bool, d: Bool) -> List<&2, U32>:
  match a b d:
    case True{} _ _: Con{c, acc}
    case False{} True{} _:
      Con{(128 .|. (c .&. 63) : U32), Con{(192 .|. (c >> 6n) : U32), acc}}
    case False{} False{} True{}:
      Con{(128 .|. (c .&. 63) : U32), Con{(128 .|. ((c >> 6n) .&. 63) : U32),
        Con{(224 .|. (c >> 12n) : U32), acc}}}
    case _ _ _:
      Con{(128 .|. (c .&. 63) : U32), Con{(128 .|. ((c >> 6n) .&. 63) : U32),
        Con{(128 .|. ((c >> 12n) .&. 63) : U32), Con{(240 .|. (c >> 18n) : U32), acc}}}}

def utf8_enc_go(s: String, acc: List<&2, U32>) -> List<&2, U32>:
  match s:
    case SNil{}: List.reverse(&2, U32, acc)
    case SCon{Chr{+c}, t}:
      utf8_enc_go(t, utf8_put_rev(c, acc, U32.is_lt(c, 128), U32.is_lt(c, 2048), U32.is_lt(c, 65536)))

def utf8_encode(s: String) -> List<&2, U32>:
  utf8_enc_go(s, Nil{})

# Strict RFC 4648 Base64 (accepts padded & unpadded on decode; emits standard padded on encode)
# --------------------------------------------------------------------------------------------

def b64_chr_go(+v: U32, up: Bool, low: Bool, dig: Bool, plus: Bool) -> Char:
  match up low dig plus:
    case True{} _ _ _: Chr{U32.add(v, 65)}
    case False{} True{} _ _: Chr{U32.add(v, 71)}
    case False{} False{} True{} _: Chr{U32.sub(v, 4)}
    case False{} False{} False{} True{}: '+'
    case _ _ _ _: '/'

def b64_chr(+v: U32) -> Char:
  b64_chr_go(v, U32.is_lt(v, 26), U32.is_lt(v, 52), U32.is_lt(v, 62), U32.is_eq(v, 62))

def base64_enc_go(bs: List<&2, U32>, acc: String) -> String:
  match bs:
    case Nil{}: String.reverse(acc)
    case Con{+a, Nil{}}:
      c0 = b64_chr(U32.shrn(a, 2n))
      c1 = b64_chr(U32.shln(U32.and(a, 3), 4n))
      String.reverse(SCon{'=', SCon{'=', SCon{c1, SCon{c0, acc}}}})
    case Con{+a, Con{+b, Nil{}}}:
      c0 = b64_chr(U32.shrn(a, 2n))
      c1 = b64_chr(U32.or(U32.shln(U32.and(a, 3), 4n), U32.shrn(b, 4n)))
      c2 = b64_chr(U32.shln(U32.and(b, 15), 2n))
      String.reverse(SCon{'=', SCon{c2, SCon{c1, SCon{c0, acc}}}})
    case Con{+a, Con{+b, Con{+c, t}}}:
      c0 = b64_chr(U32.shrn(a, 2n))
      c1 = b64_chr(U32.or(U32.shln(U32.and(a, 3), 4n), U32.shrn(b, 4n)))
      c2 = b64_chr(U32.or(U32.shln(U32.and(b, 15), 2n), U32.shrn(c, 6n)))
      c3 = b64_chr(U32.and(c, 63))
      base64_enc_go(t, SCon{c3, SCon{c2, SCon{c1, SCon{c0, acc}}}})

def base64_encode(bs: List<&2, U32>) -> String:
  base64_enc_go(bs, SNil{})

# Returns 0..63 for base64 alphabet, 64 for '=', 65 for invalid char.
def b64_val_go(+x: U32, up: Bool, low: Bool, dig: Bool) -> U32:
  match up low dig:
    case True{} _ _: U32.sub(x, 65)
    case False{} True{} _: U32.sub(x, 71)
    case False{} False{} True{}: U32.add(x, 4)
    case _ _ _: 65

def b64_val(c: Char) -> U32:
  match c:
    case '+': 62
    case '/': 63
    case '=': 64
    case Chr{+x}: b64_val_go(x, U32.is_ge(x, 65) && U32.is_le(x, 90),
      U32.is_ge(x, 97) && U32.is_le(x, 122), U32.is_ge(x, 48) && U32.is_le(x, 57))

type B64Dec is Data:
  B64Dec{acc: U32, bits: U32, data_n: U32, pad_n: U32, ok: Bool, out: List<&2, U32>}

def b64_step_pad(st: B64Dec, +pad_n: U32, too_many: Bool) -> B64Dec:
  match st too_many:
    case B64Dec{acc, bits, dn, _, _, out} True{}: B64Dec{acc, bits, dn, pad_n, False{}, out}
    case B64Dec{acc, bits, dn, _, ok, out} False{}: B64Dec{acc, bits, dn, U32.add(pad_n, 1), ok, out}

def b64_step_data(+acc: U32, +bits: U32, +dn: U32, ok: Bool, out: List<&2, U32>, +v: U32,
  after_pad: Bool, full: Bool) -> B64Dec:
  match after_pad full:
    case True{} _: B64Dec{acc, bits, dn, 1, False{}, out}
    case False{} True{}:
      +nb = U32.sub(bits, 2)
      +combined = U32.or(U32.shln(acc, 6n), v)
      byte = U32.and(U32.shrn(combined, U32.to_nat(nb)), 255)
      mask = U32.sub(U32.shln(1, U32.to_nat(nb)), 1)
      B64Dec{U32.and(combined, mask), nb, U32.add(dn, 1), 0, ok, Con{byte, out}}
    case False{} False{}:
      B64Dec{U32.or(U32.shln(acc, 6n), v), U32.add(bits, 6), U32.add(dn, 1), 0, ok, out}

def b64_step_kind(st: B64Dec, +v: U32, is_pad: Bool, is_bad: Bool) -> B64Dec:
  match st is_pad is_bad:
    case B64Dec{acc, bits, dn, pn, _, out} _ True{}: B64Dec{acc, bits, dn, pn, False{}, out}
    case B64Dec{acc, bits, dn, +pn, ok, out} True{} False{}:
      b64_step_pad(B64Dec{acc, bits, dn, pn, ok, out}, pn, U32.is_ge(pn, 2))
    case B64Dec{acc, +bits, dn, +pn, ok, out} False{} False{}:
      b64_step_data(acc, bits, dn, ok, out, v, Bool.not(U32.is_zero(pn)), U32.is_ge(bits, 2))

def b64_step(st: B64Dec, +v: U32) -> B64Dec:
  b64_step_kind(st, v, U32.is_eq(v, 64), U32.is_eq(v, 65))

def b64_valid_len(+dn: U32, +pn: U32) -> Bool:
  +rem = U32.mod(dn, 4)
  no_orphan = Bool.not(U32.is_eq(rem, 1))
  pad_ok = U32.is_zero(pn) || U32.is_zero(U32.mod(U32.add(dn, pn), 4))
  no_orphan && pad_ok

def b64_fin(ok: Bool, out: List<&2, U32>) -> Maybe<&2, List<&2, U32>>:
  match ok:
    case True{}: Some{List.reverse(&2, U32, out)}
    case False{}: None{}

def base64_dec_go(s: String, st: B64Dec) -> Maybe<&2, List<&2, U32>>:
  match s st:
    case SNil{} B64Dec{acc, _, dn, pn, ok, out}: b64_fin(ok && U32.is_zero(acc) && b64_valid_len(dn, pn), out)
    case SCon{c, t} cur: base64_dec_go(t, b64_step(cur, b64_val(c)))

def base64_decode(s: String) -> Maybe<&2, List<&2, U32>>:
  base64_dec_go(s, B64Dec{0, 0, 0, 0, True{}, Nil{}})

def valid_bytes_u8(bs: List<&2, U32>) -> Bool:
  match bs:
    case Nil{}: True{}
    case Con{b, t}: U32.is_le(b, 255) && valid_bytes_u8(t)

# gRPC length-prefixed framing (supports compressed flag 0 or 1 and configurable max size)
# ----------------------------------------------------------------------------------------

def Grpc.len(bs: List<&2, U32>) -> U32:
  Wire.H2.len(bs)

def Grpc.frame_with(compressed: Bool, msg: List<&2, U32>) -> List<&2, U32>:
  +m = msg
  +n = Wire.H2.len(m)
  flag = Bool.to_u32(compressed)
  Con{flag, Con{U32.shrn(n, 24n), Con{U32.and(U32.shrn(n, 16n), 255), Con{U32.and(U32.shrn(n, 8n), 255),
    Con{U32.and(n, 255), m}}}}}

def Grpc.frame(msg: List<&2, U32>) -> List<&2, U32>:
  Grpc.frame_with(False{}, msg)

def Grpc.frames_go(ms: List<&2, List<&2, U32>>, acc: List<&2, List<&2, U32>>) -> List<&2, U32>:
  match ms:
    case Nil{}: Wire.H2.concat_rev_chunks(acc)
    case Con{m, t}: Grpc.frames_go(t, Con{Grpc.frame(m), acc})

def Grpc.frames(ms: List<&2, List<&2, U32>>) -> List<&2, U32>:
  Grpc.frames_go(ms, Nil{})

type GFrame is Data:
  GFrame{compressed: Bool, payload: List<&2, U32>}

type GRd is Data:
  GHead{n: U32, acc: List<&2, U32>}
  GBody{compressed: Bool, left: U32, acc: List<&2, U32>}
  GBad{st: GStatus}

type GStep is Data:
  GStep{rd: GRd, got: Maybe<&2, GFrame>}

def Grpc.rd_len(+len: U32, +max_recv: U32, flag: U32, big: Bool, empty: Bool) -> GStep:
  match flag big empty:
    case 0 False{} True{}: GStep{GHead{0, Nil{}}, Some{GFrame{False{}, Nil{}}}}
    case 0 False{} False{}: GStep{GBody{False{}, len, Nil{}}, None{}}
    case 1 False{} True{}: GStep{GHead{0, Nil{}}, Some{GFrame{True{}, Nil{}}}}
    case 1 False{} False{}: GStep{GBody{True{}, len, Nil{}}, None{}}
    case 0 True{} _:
      GStep{GBad{GStatus{8, "message of " ++ U32.show(len) ++ " bytes exceeds max receive size of " ++ U32.show(max_recv) ++ " bytes"}}, None{}}
    case 1 True{} _:
      GStep{GBad{GStatus{8, "compressed message of " ++ U32.show(len) ++ " bytes exceeds max receive size of " ++ U32.show(max_recv) ++ " bytes"}}, None{}}
    case _ _ _:
      GStep{GBad{GStatus{13, "invalid gRPC compression flag"}}, None{}}

def Grpc.rd_head(acc: List<&2, U32>, +max_recv: U32) -> GStep:
  match acc:
    case [d, c, b, a, flag]:
      +len = U32.or(U32.shln(a, 24n), U32.or(U32.shln(b, 16n), U32.or(U32.shln(c, 8n), d)))
      Grpc.rd_len(len, max_recv, flag, U32.is_gt(len, max_recv), U32.is_zero(len))
    case _: GStep{GBad{GStatus{13, "gRPC frame header of wrong size"}}, None{}}

def Grpc.rd_more(+n: U32, +acc: List<&2, U32>, +max_recv: U32, last: Bool) -> GStep:
  match last:
    case True{}: Grpc.rd_head(acc, max_recv)
    case False{}: GStep{GHead{U32.add(n, 1), acc}, None{}}

def Grpc.rd_pay(compressed: Bool, +left: U32, acc: List<&2, U32>, last: Bool) -> GStep:
  match last:
    case True{}: GStep{GHead{0, Nil{}}, Some{GFrame{compressed, List.reverse(&2, U32, acc)}}}
    case False{}: GStep{GBody{compressed, U32.sub(left, 1), acc}, None{}}

def Grpc.rd_step_max(rd: GRd, +b: U32, +max_recv: U32) -> GStep:
  match rd:
    case GHead{+n, acc}: Grpc.rd_more(n, Con{b, acc}, max_recv, U32.is_eq(n, 4))
    case GBody{comp, +left, acc}: Grpc.rd_pay(comp, left, Con{b, acc}, U32.is_eq(left, 1))
    case GBad{st}: GStep{GBad{st}, None{}}

def Grpc.rd_step(rd: GRd, +b: U32) -> GStep:
  Grpc.rd_step_max(rd, b, Grpc.default_max_message_bytes())

def Grpc.rd_add_plain(got: Maybe<&2, GFrame>, out: List<&2, List<&2, U32>>) -> Result<&2, &2, GStatus, List<&2, List<&2, U32>>>:
  match got:
    case None{}: Done{out}
    case Some{GFrame{False{}, m}}: Done{Con{m, out}}
    case Some{GFrame{True{}, _}}: Fail{GStatus{12, "compressed messages require async unframing"}}

def Grpc.rd_fin_plain(rd: GRd, out: List<&2, List<&2, U32>>) -> Result<&2, &2, GStatus, List<&2, List<&2, U32>>>:
  match rd:
    case GHead{0, _}: Done{List.reverse(&2, List<&2, U32>, out)}
    case GBad{st}: Fail{st}
    case _: Fail{GStatus{13, "the stream ends inside a message"}}

def Grpc.rd_go_plain(bs: List<&2, U32>, ev: GStep, +max_recv: U32,
  acc: Result<&2, &2, GStatus, List<&2, List<&2, U32>>>) -> Result<&2, &2, GStatus, List<&2, List<&2, U32>>>:
  match bs ev acc:
    case _ _ Fail{st}: Fail{st}
    case Nil{} GStep{rd, got} Done{out}:
      Result.bind(&2, &2, GStatus, List<&2, List<&2, U32>>, List<&2, List<&2, U32>>,
        Grpc.rd_add_plain(got, out), out2 => Grpc.rd_fin_plain(rd, out2))
    case Con{+b, t} GStep{rd, got} Done{out}:
      Grpc.rd_go_plain(t, Grpc.rd_step_max(rd, b, max_recv), max_recv, Grpc.rd_add_plain(got, out))

def Grpc.unframe_max(bs: List<&2, U32>, +max_recv: U32) -> Result<&2, &2, GStatus, List<&2, List<&2, U32>>>:
  Grpc.rd_go_plain(bs, GStep{GHead{0, Nil{}}, None{}}, max_recv, Done{Nil{}})

def Grpc.unframe(bs: List<&2, U32>) -> Result<&2, &2, GStatus, List<&2, List<&2, U32>>>:
  Grpc.unframe_max(bs, Grpc.default_max_message_bytes())

# IO-level frame compression & decompression with max send/receive limits
# -----------------------------------------------------------------------

def compress_result(r: Result<&1, &1, U32 & String, List<&2, U32>>) -> Result<&2, &2, GStatus, List<&2, U32>>:
  match r:
    case Done{gz}: Done{Grpc.frame_with(True{}, gz)}
    case Fail{(_, why)}: Fail{GStatus{13, why}}

def encode_wire_with_comp(msg: List<&2, U32>, comp: Compression) -> IO(Result<&2, &2, GStatus, List<&2, U32>>):
  match comp:
    case Identity{}: IO.pure(Result<&2, &2, GStatus, List<&2, U32>>, Done{Grpc.frame_with(False{}, msg)})
    case Gzip{}:
      do IO<Result<&2, &2, GStatus, List<&2, U32>>>:
        r : Result<&1, &1, U32 & String, List<&2, U32>> <- Tr.Transport.gzip_compress(msg)
        return compress_result(r)

def encode_wire_checked(too_big: Bool, +n: U32, +max_send: U32, msg: List<&2, U32>, comp: Compression) ->
  IO(Result<&2, &2, GStatus, List<&2, U32>>):
  match too_big:
    case True{}:
      IO.pure(Result<&2, &2, GStatus, List<&2, U32>>,
        Fail{GStatus{8, "message of " ++ U32.show(n) ++ " bytes exceeds max send size of " ++ U32.show(max_send) ++ " bytes"}})
    case False{}: encode_wire_with_comp(msg, comp)

def encode_wire_frame(msg: List<&2, U32>, +max_send: U32, comp: Compression) ->
  IO(Result<&2, &2, GStatus, List<&2, U32>>):
  +m = msg
  +n = Wire.H2.len(m)
  +lim = effective_limit(max_send)
  encode_wire_checked(U32.is_gt(n, lim), n, lim, m, comp)

def decompress_status(is_too_big: Bool, why: String) -> GStatus:
  match is_too_big:
    case True{}: GStatus{8, why}
    case False{}: GStatus{13, why}

def decompress_result(r: Result<&1, &1, U32 & String, List<&2, U32>>) -> Result<&2, &2, GStatus, List<&2, U32>>:
  match r:
    case Done{plain}: Done{plain}
    case Fail{(code, +why)}:
      Fail{decompress_status(U32.is_eq(code, 27) || String.contains(why, "exceeds max receive size"), why)}

def decode_wire_frame(compressed: Bool, payload: List<&2, U32>, encoding: Maybe<&2, Compression>, +max_recv: U32) ->
  IO(Result<&2, &2, GStatus, List<&2, U32>>):
  match compressed encoding:
    case _ None{}:
      IO.pure(Result<&2, &2, GStatus, List<&2, U32>>, Fail{GStatus{12, "unsupported grpc-encoding"}})
    case False{} Some{_}:
      IO.pure(Result<&2, &2, GStatus, List<&2, U32>>, Done{payload})
    case True{} Some{Identity{}}:
      IO.pure(Result<&2, &2, GStatus, List<&2, U32>>,
        Fail{GStatus{13, "compressed gRPC frame received with identity encoding"}})
    case True{} Some{Gzip{}}:
      do IO<Result<&2, &2, GStatus, List<&2, U32>>>:
        r : Result<&1, &1, U32 & String, List<&2, U32>> <- Tr.Transport.gzip_decompress(payload, effective_limit(max_recv))
        return decompress_result(r)

# grpc-timeout parsing & formatting
# ---------------------------------

def Grpc.unit(ok: Bool, u: U32, +n: U32) -> Maybe<&2, U32>:
  match ok u:
    case False{} _: None{}
    case True{} 72: Some{U32.mul(U32.min(n, 1193), 3600000)}
    case True{} 77: Some{U32.mul(U32.min(n, 71582), 60000)}
    case True{} 83: Some{U32.mul(U32.min(n, 4294967), 1000)}
    case True{} 109: Some{n}
    case True{} 117: Some{U32.div(U32.add(n, 999), 1000)}
    case True{} 110: Some{U32.div(U32.add(n, 999999), 1000000)}
    case True{} _: None{}

def Grpc.digit(d: Bool, rest: Maybe<&2, U32>) -> Maybe<&2, U32>:
  match d:
    case True{}: rest
    case False{}: None{}

def Grpc.digits(s: List<&2, Char>, +acc: U32, +n: U32) -> Maybe<&2, U32>:
  match s:
    case Nil{}: None{}
    case Con{Chr{+u}, Nil{}}: Grpc.unit(U32.is_ge(n, 1) && U32.is_le(n, 8), u, acc)
    case Con{Chr{+d}, t}:
      Grpc.digit(U32.is_ge(d, 48) && U32.is_le(d, 57),
        Grpc.digits(t, U32.add(U32.mul(acc, 10), U32.sub(d, 48)), U32.add(n, 1)))

def Grpc.timeout(s: String) -> Maybe<&2, U32>:
  Grpc.digits(String.to_list(s), 0, 0)

def Grpc.timeout_show.go(+ms: U32, small: Bool) -> String:
  match small:
    case True{}: U32.show(ms) ++ "m"
    case False{}: U32.show(U32.div(U32.add(ms, 999), 1000)) ++ "S"

def Grpc.timeout_show(+ms: U32) -> String:
  Grpc.timeout_show.go(ms, U32.is_lt(ms, 100000000))

# grpc-message percent-encoding (tail-recursive)
# ----------------------------------------------

def Grpc.hexd.go(+d: U32, digit: Bool) -> Char:
  match digit:
    case True{}: Chr{U32.add(d, 48)}
    case False{}: Chr{U32.add(d, 55)}

def Grpc.hexd(+d: U32) -> Char:
  Grpc.hexd.go(d, U32.is_lt(d, 10))

def Grpc.pct_push(+b: U32, acc: String, plain: Bool) -> String:
  match plain:
    case True{}: SCon{Chr{b}, acc}
    case False{}: SCon{Grpc.hexd(U32.and(b, 15)), SCon{Grpc.hexd(U32.shrn(b, 4n)), SCon{Chr{37}, acc}}}

def Grpc.pct_go(bs: List<&2, U32>, acc: String) -> String:
  match bs:
    case Nil{}: String.reverse(acc)
    case Con{+b, t}:
      Grpc.pct_go(t, Grpc.pct_push(b, acc, U32.is_ge(b, 32) && U32.is_le(b, 126) && Bool.not(U32.is_eq(b, 37))))

def Grpc.pct(bs: List<&2, U32>) -> String:
  Grpc.pct_go(bs, SNil{})

def Grpc.unhex.go(+c: U32, digit: Bool, upper: Bool) -> U32:
  match digit upper:
    case True{} _: U32.sub(c, 48)
    case False{} True{}: U32.sub(c, 55)
    case False{} False{}: U32.sub(c, 87)

def Grpc.unhex(+c: U32) -> U32:
  Grpc.unhex.go(c, U32.is_le(c, 57), U32.is_le(c, 70))

def Grpc.is_hex(+c: U32) -> Bool:
  (U32.is_ge(c, 48) && U32.is_le(c, 57)) || (U32.is_ge(c, 65) && U32.is_le(c, 70)) ||
    (U32.is_ge(c, 97) && U32.is_le(c, 102))

type GPct is Data:
  GPct{out: List<&2, U32>, held: List<&2, U32>}

def Grpc.unpct.three(+a: U32, +b: U32, out: List<&2, U32>, ok: Bool) -> GPct:
  match ok:
    case True{}: GPct{Con{U32.or(U32.shln(Grpc.unhex(a), 4n), Grpc.unhex(b)), out}, Nil{}}
    case False{}: GPct{Con{b, Con{a, Con{37, out}}}, Nil{}}

def Grpc.unpct.plain(+c: U32, out: List<&2, U32>, pct: Bool) -> GPct:
  match pct:
    case True{}: GPct{out, [37]}
    case False{}: GPct{Con{U32.and(c, 255), out}, Nil{}}

def Grpc.unpct.step(st: GPct, +c: U32) -> GPct:
  match st:
    case GPct{out, Nil{}}: Grpc.unpct.plain(c, out, U32.is_eq(c, 37))
    case GPct{out, [37]}: GPct{out, [c, 37]}
    case GPct{out, [+a, 37]}: Grpc.unpct.three(a, c, out, Grpc.is_hex(a) && Grpc.is_hex(c))
    case GPct{out, held}: GPct{Con{U32.and(c, 255), List.append(&2, U32, held, out)}, Nil{}}

def Grpc.unpct.go(s: List<&2, Char>, st: GPct) -> List<&2, U32>:
  match s st:
    case Nil{} GPct{out, held}: List.reverse(&2, U32, List.append(&2, U32, held, out))
    case Con{Chr{+c}, t} x: Grpc.unpct.go(t, Grpc.unpct.step(x, c))

def Grpc.unpct(s: List<&2, Char>) -> List<&2, U32>:
  Grpc.unpct.go(s, GPct{Nil{}, Nil{}})

# gRPC framing headers & status helpers
# -------------------------------------

def Grpc.hdr(hs: List<&2, Hp.Header>, name: String) -> Maybe<&2, String>:
  Hp.Header.find(hs, name)

def Grpc.timeout_hdr(+ms: U32, none: Bool) -> List<&2, Hp.Header>:
  match none:
    case True{}: Nil{}
    case False{}: [Hp.Header{"grpc-timeout", Grpc.timeout_show(ms)}]

def Grpc.encoding_hdr(comp: Compression) -> List<&2, Hp.Header>:
  match comp:
    case Identity{}: Nil{}
    case Gzip{}: [Hp.Header{"grpc-encoding", "gzip"}]

def Grpc.call_headers(method: String, +ms: U32) -> List<&2, Hp.Header>:
  List.append(&2, Hp.Header, [
    Hp.Header{":method", "POST"},
    Hp.Header{":scheme", "http"},
    Hp.Header{":path", method},
    Hp.Header{":authority", "localhost"},
    Hp.Header{"content-type", "application/grpc"},
    Hp.Header{"te", "trailers"},
    Hp.Header{"grpc-accept-encoding", "identity,gzip"}
  ], Grpc.timeout_hdr(ms, U32.is_zero(ms)))

def Grpc.reply_headers_with(comp: Compression) -> List<&2, Hp.Header>:
  List.append(&2, Hp.Header, [
    Hp.Header{":status", "200"},
    Hp.Header{"content-type", "application/grpc"},
    Hp.Header{"grpc-accept-encoding", "identity,gzip"}
  ], Grpc.encoding_hdr(comp))

def Grpc.reply_headers() -> List<&2, Hp.Header>:
  Grpc.reply_headers_with(Identity{})

def Grpc.status_headers.go(+code: U32, msg: String, empty: Bool) -> List<&2, Hp.Header>:
  match empty:
    case True{}: [Hp.Header{"grpc-status", U32.show(code)}]
    case False{}: [Hp.Header{"grpc-status", U32.show(code)}, Hp.Header{"grpc-message", Grpc.pct(utf8_encode(msg))}]

def Grpc.status_headers(st: GStatus) -> List<&2, Hp.Header>:
  match st:
    case GStatus{+code, +msg}: Grpc.status_headers.go(code, msg, String.is_empty(msg))

def Grpc.trailers(st: GStatus, only: Bool) -> List<&2, Hp.Header>:
  match only:
    case True{}: List.append(&2, Hp.Header, Grpc.reply_headers(), Grpc.status_headers(st))
    case False{}: Grpc.status_headers(st)

def Grpc.code(m: Maybe<&2, String>) -> U32:
  match m:
    case None{}: 2
    case Some{s}: Maybe.default(&2, U32, U32.read(s), 2)

def Grpc.status_of(hs: List<&2, Hp.Header>) -> GStatus:
  +hs = hs
  GStatus{Grpc.code(Grpc.hdr(hs, "grpc-status")),
    utf8_decode_all(Grpc.unpct(String.to_list(Maybe.default(&2, String, Grpc.hdr(hs, "grpc-message"), ""))))}

def Grpc.is_call(hs: List<&2, Hp.Header>) -> Bool:
  +hs = hs
  String.eq(Maybe.default(&2, String, Grpc.hdr(hs, ":method"), ""), "POST") &&
    String.starts_with(Maybe.default(&2, String, Grpc.hdr(hs, "content-type"), ""), "application/grpc")

def Grpc.http_status.go(s: String, missing: Bool, busy: Bool) -> GStatus:
  match missing busy:
    case True{} _: GStatus{Grpc.unimplemented(), "HTTP " ++ s}
    case False{} True{}: GStatus{Grpc.unavailable(), "HTTP " ++ s}
    case False{} False{}: GStatus{Grpc.unknown(), "HTTP " ++ s}

def Grpc.http_status(+s: String) -> GStatus:
  Grpc.http_status.go(s, String.eq(s, "404"),
    String.eq(s, "503") || String.eq(s, "502") || String.eq(s, "504") || String.eq(s, "429"))

# Server sink & low-level RPC helpers (replaces bend-kube-runtime grpcio.bend)
# ----------------------------------------------------------------------------

type GSink is Data:
  GSink{sid: U32, conn: Chan(H2.H2Msg), started: Bool, max_send: U32, compression: Compression}

type GCall is Data:
  GCall{method: String, md: List<&2, Hp.Header>, msg: List<&2, U32>, deadline: U32, sink: GSink}

def GSink.new(sid: U32, conn: Chan(H2.H2Msg)) -> GSink:
  GSink{sid, conn, False{}, Grpc.default_max_message_bytes(), Identity{}}

def Grpc.put(+conn: Chan(H2.H2Msg), +sid: U32, ch: Wire.Chunk) -> IO(Unit):
  do IO<Unit>:
    r : Result<&1, &1, H2.H2Msg, Unit> <- Chan.send(H2.H2Msg, conn, H2.MSend{sid, ch})
    return Unit{}

def Grpc.start(+conn: Chan(H2.H2Msg), +sid: U32, started: Bool, comp: Compression) -> IO(Unit):
  match started:
    case True{}: IO.pure(Unit, Unit{})
    case False{}: Grpc.put(conn, sid, Wire.CHead{Grpc.reply_headers_with(comp), False{}})

def Grpc.finish(k: GSink, st: GStatus) -> IO(Unit):
  match k:
    case GSink{+sid, +conn, +started, _, _}:
      Grpc.put(conn, sid, Wire.CHead{Grpc.trailers(st, Bool.not(started)), True{}})

def Grpc.send_framed(+sid: U32, +conn: Chan(H2.H2Msg), +started: Bool, +max_send: U32, +comp: Compression,
  framed: Result<&2, &2, GStatus, List<&2, U32>>) -> IO(Result<&2, &2, GStatus, GSink>):
  match framed:
    case Fail{+st}:
      do IO<Result<&2, &2, GStatus, GSink>>:
        Grpc.finish(GSink{sid, conn, started, max_send, comp}, st)
        return Fail{st}
    case Done{wire_bytes}:
      do IO<Result<&2, &2, GStatus, GSink>>:
        Grpc.start(conn, sid, started, comp)
        Grpc.put(conn, sid, Wire.CData{wire_bytes, False{}})
        return Done{GSink{sid, conn, True{}, max_send, comp}}

def Grpc.send_checked(k: GSink, msg: List<&2, U32>) -> IO(Result<&2, &2, GStatus, GSink>):
  match k:
    case GSink{+sid, +conn, +started, +max_send, +comp}:
      do IO<Result<&2, &2, GStatus, GSink>>:
        framed : Result<&2, &2, GStatus, List<&2, U32>> <- encode_wire_frame(msg, max_send, comp)
        Grpc.send_framed(sid, conn, started, max_send, comp, framed)

def Grpc.send_unwrap(sid: U32, conn: Chan(H2.H2Msg), max_send: U32, comp: Compression,
  r: Result<&2, &2, GStatus, GSink>) -> GSink:
  match r:
    case Done{k2}: k2
    case Fail{_}: GSink{sid, conn, True{}, max_send, comp}

def Grpc.send(k: GSink, msg: List<&2, U32>) -> IO(GSink):
  match k:
    case GSink{+sid, +conn, +started, +max_send, +comp}:
      do IO<GSink>:
        r : Result<&2, &2, GStatus, GSink> <- Grpc.send_checked(GSink{sid, conn, started, max_send, comp}, msg)
        return Grpc.send_unwrap(sid, conn, max_send, comp, r)

def Grpc.reply_sent(r: Result<&2, &2, GStatus, GSink>) -> IO(Unit):
  match r:
    case Fail{_}: IO.pure(Unit, Unit{})
    case Done{k2}: Grpc.finish(k2, GStatus{0, ""})

def Grpc.reply(k: GSink, r: Result<&2, &2, GStatus, List<&2, U32>>) -> IO(Unit):
  match r:
    case Fail{st}: Grpc.finish(k, st)
    case Done{msg}:
      do IO<Unit>:
        sent : Result<&2, &2, GStatus, GSink> <- Grpc.send_checked(k, msg)
        Grpc.reply_sent(sent)

def Grpc.answer.ok(st: GStatus, body: List<&2, U32>) -> Result<&2, &2, GStatus, List<&2, List<&2, U32>>>:
  match st:
    case GStatus{0, _}: Grpc.unframe(body)
    case GStatus{c, m}: Fail{GStatus{c, m}}

def Grpc.answer.trailers(hs: List<&2, Hp.Header>, t: List<&2, Hp.Header>, body: List<&2, U32>) ->
  Result<&2, &2, GStatus, List<&2, List<&2, U32>>>:
  match t:
    case Nil{}: Grpc.answer.ok(Grpc.status_of(hs), body)
    case tt: Grpc.answer.ok(Grpc.status_of(tt), body)

def Grpc.answer.http.go(+status: String, hs: List<&2, Hp.Header>, t: List<&2, Hp.Header>, body: List<&2, U32>, ok: Bool) ->
  Result<&2, &2, GStatus, List<&2, List<&2, U32>>>:
  match ok:
    case True{}: Grpc.answer.trailers(hs, t, body)
    case False{}: Fail{Grpc.http_status(status)}

def Grpc.answer.http(+status: String, hs: List<&2, Hp.Header>, t: List<&2, Hp.Header>, body: List<&2, U32>) ->
  Result<&2, &2, GStatus, List<&2, List<&2, U32>>>:
  Grpc.answer.http.go(status, hs, t, body, String.eq(status, "200"))

def Grpc.answer(r: Result<&2, &2, String, H2.H2Resp>) -> Result<&2, &2, GStatus, List<&2, List<&2, U32>>>:
  match r:
    case Fail{e}: Fail{GStatus{Grpc.unavailable(), e}}
    case Done{H2.H2Resp{+hs, body, t}}:
      Grpc.answer.http(Maybe.default(&2, String, Grpc.hdr(hs, ":status"), ""), hs, t, body)

def Grpc.timely(r: Maybe<&1, Result<&2, &2, String, H2.H2Resp>>) -> Result<&2, &2, GStatus, List<&2, List<&2, U32>>>:
  match r:
    case None{}: Fail{GStatus{Grpc.deadline_exceeded(), "the deadline passed"}}
    case Some{x}: Grpc.answer(x)

def Grpc.call(+conn: Chan(H2.H2Msg), +method: String, msg: List<&2, U32>, +ms: U32, none: Bool) ->
  IO(Result<&2, &2, GStatus, List<&2, List<&2, U32>>>):
  match none:
    case True{}:
      IO.bind(Result<&2, &2, String, H2.H2Resp>, Result<&2, &2, GStatus, List<&2, List<&2, U32>>>,
        H2.H2io.call(conn, Grpc.call_headers(method, 0), Grpc.frame(msg)),
        r => IO.pure(Result<&2, &2, GStatus, List<&2, List<&2, U32>>>, Grpc.answer(r)))
    case False{}:
      IO.bind(Maybe<&1, Result<&2, &2, String, H2.H2Resp>>, Result<&2, &2, GStatus, List<&2, List<&2, U32>>>,
        IO.within(Result<&2, &2, String, H2.H2Resp>, ms, H2.H2io.call(conn, Grpc.call_headers(method, ms), Grpc.frame(msg))),
        r => IO.pure(Result<&2, &2, GStatus, List<&2, List<&2, U32>>>, Grpc.timely(r)))

def Grpc.stream(+conn: Chan(H2.H2Msg), +method: String, msg: List<&2, U32>, +ms: U32) ->
  IO(Result<&2, &2, GStatus, List<&2, List<&2, U32>>>):
  Grpc.call(conn, method, msg, ms, U32.is_zero(ms))

def Grpc.single(r: Result<&2, &2, GStatus, List<&2, List<&2, U32>>>) -> Result<&2, &2, GStatus, List<&2, U32>>:
  match r:
    case Fail{st}: Fail{st}
    case Done{[m]}: Done{m}
    case Done{_}: Fail{GStatus{Grpc.internal(), "a unary call answered with other than one message"}}

def Grpc.unary(+conn: Chan(H2.H2Msg), +method: String, msg: List<&2, U32>, +ms: U32) ->
  IO(Result<&2, &2, GStatus, List<&2, U32>>):
  IO.bind(Result<&2, &2, GStatus, List<&2, List<&2, U32>>>, Result<&2, &2, GStatus, List<&2, U32>>,
    Grpc.stream(conn, method, msg, ms), r => IO.pure(Result<&2, &2, GStatus, List<&2, U32>>, Grpc.single(r)))

# Public Wirequill gRPC Context, CallOptions, ResponseMeta, ServerReply, TLS & ServeOptions
# -----------------------------------------------------------------------------------------

type Context is Data:
  Context{metadata: List<&2, Hp.Header>, timeout_ms: U32}

# CallOptions retains its 3-field v0.2.0 constructor for full backward compatibility,
# while CallOptionsEx adds configurable max_recv_bytes, max_send_bytes, and compression.
type CallOptions is Data:
  CallOptions{authority: String, metadata: List<&2, Hp.Header>, timeout_ms: U32}
  CallOptionsEx{
    authority: String,
    metadata: List<&2, Hp.Header>,
    timeout_ms: U32,
    max_recv_bytes: U32,
    max_send_bytes: U32,
    compression: Compression
  }

type ResponseMeta is Data:
  ResponseMeta{headers: List<&2, Hp.Header>, trailers: List<&2, Hp.Header>}

type CallResult<-A: Data> is Data:
  CallResult{value: A, meta: ResponseMeta}

type CallError is Data:
  CallError{status: GStatus, meta: ResponseMeta}

def Outcome(-A: Data) -> Data:
  Result<&2, &2, GStatus, A>

def ResponseOutcome(-A: Data) -> Data:
  Result<&2, &2, CallError, CallResult<A>>

type ServerReply<-A: Data> is Data:
  ServerReply{outcome: Outcome(A), meta: ResponseMeta}

type TlsClientConfig is Data:
  TlsClientConfig{server_name: String, ca_pem: String, client_cert_pem: String, client_key_pem: String}

type TlsServerConfig is Data:
  TlsServerConfig{cert_pem: String, key_pem: String, client_ca_pem: String, require_client_cert: Bool}

type ServeOptions is Data:
  ServeOptions{max_recv_bytes: U32, max_send_bytes: U32, compression: Compression, max_concurrent_streams: U32}

type ServerHandle is Data:
  ServerHandle{ctrl: H2.ServerCtrl, reqs: Chan(H2.H2Req)}

def TlsClientConfig.default(server_name: String) -> TlsClientConfig:
  TlsClientConfig{server_name, "", "", ""}

def TlsClientConfig.with_ca_pem(server_name: String, ca_pem: String) -> TlsClientConfig:
  TlsClientConfig{server_name, ca_pem, "", ""}

def TlsClientConfig.with_mtls_pem(server_name: String, ca_pem: String, cert_pem: String, key_pem: String) -> TlsClientConfig:
  TlsClientConfig{server_name, ca_pem, cert_pem, key_pem}

def TlsServerConfig.with_pem(cert_pem: String, key_pem: String) -> TlsServerConfig:
  TlsServerConfig{cert_pem, key_pem, "", False{}}

def TlsServerConfig.with_mtls_pem(cert_pem: String, key_pem: String, client_ca_pem: String) -> TlsServerConfig:
  TlsServerConfig{cert_pem, key_pem, client_ca_pem, True{}}

def ServeOptions.default() -> ServeOptions:
  ServeOptions{Grpc.default_max_message_bytes(), Grpc.default_max_message_bytes(), Identity{}, 100}

def ServeOptions.with_max_recv_size(opts: ServeOptions, max_bytes: U32) -> ServeOptions:
  match opts:
    case ServeOptions{_, ms, c, mcs}: ServeOptions{max_bytes, ms, c, mcs}

def ServeOptions.with_max_send_size(opts: ServeOptions, max_bytes: U32) -> ServeOptions:
  match opts:
    case ServeOptions{mr, _, c, mcs}: ServeOptions{mr, max_bytes, c, mcs}

def ServeOptions.with_compression(opts: ServeOptions, comp: Compression) -> ServeOptions:
  match opts:
    case ServeOptions{mr, ms, _, mcs}: ServeOptions{mr, ms, comp, mcs}

def ServeOptions.with_gzip(opts: ServeOptions) -> ServeOptions:
  ServeOptions.with_compression(opts, Gzip{})

def ServeOptions.with_max_concurrent_streams(opts: ServeOptions, max_streams: U32) -> ServeOptions:
  match opts:
    case ServeOptions{mr, ms, c, _}: ServeOptions{mr, ms, c, max_streams}

# Binary metadata (*-bin) & grpc-status-details-bin helpers
# ---------------------------------------------------------

def is_bin_header(+name: String) -> Bool:
  +low = String.to_lower(name)
  String.ends_with(low, "-bin") && Bool.not(String.eq(low, "-bin"))

def bin_header_checked(ok: Bool, name: String, bytes: List<&2, U32>) -> Hp.Header:
  match ok:
    case True{}: Hp.Header{name, base64_encode(bytes)}
    case False{}: Hp.Header{name, "!invalid-bin-header!"}

# Build a binary metadata Header (name MUST end with "-bin"; bytes are base64-encoded on wire).
def bin_header(+name: String, +bytes: List<&2, U32>) -> Hp.Header:
  bin_header_checked(is_bin_header(name) && valid_bytes_u8(bytes), name, bytes)

def status_details_header() -> String:
  "grpc-status-details-bin"

def status_details_header_of(details: List<&2, U32>) -> Hp.Header:
  bin_header(status_details_header(), details)

def header(hs: List<&2, Hp.Header>, name: String) -> Maybe<&2, String>:
  Grpc.hdr(hs, name)

def header_all_step(matched: Bool, value: String, acc: List<&2, String>) -> List<&2, String>:
  match matched:
    case True{}: Con{String.trim(value), acc}
    case False{}: acc

def header_all_go(hs: List<&2, Hp.Header>, +target: String, acc: List<&2, String>) -> List<&2, String>:
  match hs:
    case Nil{}: List.reverse(&2, String, acc)
    case Con{Hp.Header{n, v}, rest}:
      header_all_go(rest, target, header_all_step(String.eq(String.to_lower(n), target), v, acc))

def header_all(hs: List<&2, Hp.Header>, name: String) -> List<&2, String>:
  header_all_go(hs, String.to_lower(name), Nil{})

def decode_bin_maybe(m: Maybe<&2, String>) -> Maybe<&2, List<&2, U32>>:
  match m:
    case None{}: None{}
    case Some{v}: base64_decode(v)

def bin_header_find(ok_name: Bool, hs: List<&2, Hp.Header>, name: String) -> Maybe<&2, List<&2, U32>>:
  match ok_name:
    case False{}: None{}
    case True{}: decode_bin_maybe(header(hs, name))

def decode_bin_list_step(m: Maybe<&2, List<&2, U32>>, acc: List<&2, List<&2, U32>>) -> List<&2, List<&2, U32>>:
  match m:
    case None{}: acc
    case Some{bs}: Con{bs, acc}

def decode_bin_list(vs: List<&2, String>, acc: List<&2, List<&2, U32>>) -> List<&2, List<&2, U32>>:
  match vs:
    case Nil{}: List.reverse(&2, List<&2, U32>, acc)
    case Con{v, t}: decode_bin_list(t, decode_bin_list_step(base64_decode(v), acc))

def bin_headers_find(ok_name: Bool, hs: List<&2, Hp.Header>, name: String) -> List<&2, List<&2, U32>>:
  match ok_name:
    case False{}: Nil{}
    case True{}: decode_bin_list(header_all(hs, name), Nil{})

def CallOptions.default(timeout_ms: U32) -> CallOptions:
  CallOptions{"localhost", Nil{}, timeout_ms}

def CallOptions.with_authority(opts: CallOptions, authority: String) -> CallOptions:
  match opts:
    case CallOptions{_, metadata, timeout_ms}: CallOptions{authority, metadata, timeout_ms}
    case CallOptionsEx{_, metadata, timeout_ms, mr, ms, comp}: CallOptionsEx{authority, metadata, timeout_ms, mr, ms, comp}

def CallOptions.with_header(opts: CallOptions, name: String, value: String) -> CallOptions:
  match opts:
    case CallOptions{authority, metadata, timeout_ms}:
      CallOptions{authority, List.append(&2, Hp.Header, metadata, [Hp.Header{name, value}]), timeout_ms}
    case CallOptionsEx{authority, metadata, timeout_ms, mr, ms, comp}:
      CallOptionsEx{authority, List.append(&2, Hp.Header, metadata, [Hp.Header{name, value}]), timeout_ms, mr, ms, comp}

def CallOptions.with_bin_header(opts: CallOptions, name: String, value: List<&2, U32>) -> CallOptions:
  match opts:
    case CallOptions{authority, metadata, timeout_ms}:
      CallOptions{authority, List.append(&2, Hp.Header, metadata, [bin_header(name, value)]), timeout_ms}
    case CallOptionsEx{authority, metadata, timeout_ms, mr, ms, comp}:
      CallOptionsEx{authority, List.append(&2, Hp.Header, metadata, [bin_header(name, value)]), timeout_ms, mr, ms, comp}

def CallOptions.with_metadata(opts: CallOptions, extra: List<&2, Hp.Header>) -> CallOptions:
  match opts:
    case CallOptions{authority, metadata, timeout_ms}:
      CallOptions{authority, List.append(&2, Hp.Header, metadata, extra), timeout_ms}
    case CallOptionsEx{authority, metadata, timeout_ms, mr, ms, comp}:
      CallOptionsEx{authority, List.append(&2, Hp.Header, metadata, extra), timeout_ms, mr, ms, comp}

def CallOptions.with_max_recv_size(opts: CallOptions, max_bytes: U32) -> CallOptions:
  match opts:
    case CallOptions{authority, metadata, timeout_ms}:
      CallOptionsEx{authority, metadata, timeout_ms, max_bytes, Grpc.default_max_message_bytes(), Identity{}}
    case CallOptionsEx{authority, metadata, timeout_ms, _, ms, comp}:
      CallOptionsEx{authority, metadata, timeout_ms, max_bytes, ms, comp}

def CallOptions.with_max_send_size(opts: CallOptions, max_bytes: U32) -> CallOptions:
  match opts:
    case CallOptions{authority, metadata, timeout_ms}:
      CallOptionsEx{authority, metadata, timeout_ms, Grpc.default_max_message_bytes(), max_bytes, Identity{}}
    case CallOptionsEx{authority, metadata, timeout_ms, mr, _, comp}:
      CallOptionsEx{authority, metadata, timeout_ms, mr, max_bytes, comp}

def CallOptions.with_compression(opts: CallOptions, comp: Compression) -> CallOptions:
  match opts:
    case CallOptions{authority, metadata, timeout_ms}:
      CallOptionsEx{authority, metadata, timeout_ms, Grpc.default_max_message_bytes(), Grpc.default_max_message_bytes(), comp}
    case CallOptionsEx{authority, metadata, timeout_ms, mr, ms, _}:
      CallOptionsEx{authority, metadata, timeout_ms, mr, ms, comp}

def CallOptions.with_gzip(opts: CallOptions) -> CallOptions:
  CallOptions.with_compression(opts, Gzip{})

def ResponseMeta.empty() -> ResponseMeta:
  ResponseMeta{Nil{}, Nil{}}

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

def ResponseMeta.bin_header(meta: ResponseMeta, +name: String) -> Maybe<&2, List<&2, U32>>:
  match meta:
    case ResponseMeta{headers, _}: bin_header_find(is_bin_header(name), headers, name)

def ResponseMeta.bin_headers_for(meta: ResponseMeta, +name: String) -> List<&2, List<&2, U32>>:
  match meta:
    case ResponseMeta{headers, _}: bin_headers_find(is_bin_header(name), headers, name)

def ResponseMeta.bin_trailer(meta: ResponseMeta, +name: String) -> Maybe<&2, List<&2, U32>>:
  match meta:
    case ResponseMeta{_, trailers}: bin_header_find(is_bin_header(name), trailers, name)

def ResponseMeta.bin_trailers_for(meta: ResponseMeta, +name: String) -> List<&2, List<&2, U32>>:
  match meta:
    case ResponseMeta{_, trailers}: bin_headers_find(is_bin_header(name), trailers, name)

def ResponseMeta.status_details(meta: ResponseMeta) -> Maybe<&2, List<&2, U32>>:
  ResponseMeta.bin_trailer(meta, status_details_header())

def CallError.status_details(err: CallError) -> Maybe<&2, List<&2, U32>>:
  match err:
    case CallError{_, meta}: ResponseMeta.status_details(meta)

def ServerReply.ok(-A: Data, value: A, headers: List<&2, Hp.Header>, trailers: List<&2, Hp.Header>) -> ServerReply<A>:
  ServerReply{Done{value}, ResponseMeta{headers, trailers}}

def ServerReply.err(-A: Data, status: GStatus, headers: List<&2, Hp.Header>, trailers: List<&2, Hp.Header>) -> ServerReply<A>:
  ServerReply{Fail{status}, ResponseMeta{headers, trailers}}

def ServerReply.plain(-A: Data, outcome: Outcome(A)) -> ServerReply<A>:
  ServerReply{outcome, ResponseMeta.empty()}

def ServerReply.with_header(-A: Data, reply: ServerReply<A>, name: String, value: String) -> ServerReply<A>:
  match reply:
    case ServerReply{out, ResponseMeta{hs, ts}}:
      ServerReply{out, ResponseMeta{List.append(&2, Hp.Header, hs, [Hp.Header{name, value}]), ts}}

def ServerReply.with_bin_header(-A: Data, reply: ServerReply<A>, name: String, value: List<&2, U32>) -> ServerReply<A>:
  match reply:
    case ServerReply{out, ResponseMeta{hs, ts}}:
      ServerReply{out, ResponseMeta{List.append(&2, Hp.Header, hs, [bin_header(name, value)]), ts}}

def ServerReply.with_trailer(-A: Data, reply: ServerReply<A>, name: String, value: String) -> ServerReply<A>:
  match reply:
    case ServerReply{out, ResponseMeta{hs, ts}}:
      ServerReply{out, ResponseMeta{hs, List.append(&2, Hp.Header, ts, [Hp.Header{name, value}])}}

def ServerReply.with_bin_trailer(-A: Data, reply: ServerReply<A>, name: String, value: List<&2, U32>) -> ServerReply<A>:
  match reply:
    case ServerReply{out, ResponseMeta{hs, ts}}:
      ServerReply{out, ResponseMeta{hs, List.append(&2, Hp.Header, ts, [bin_header(name, value)])}}

def ServerReply.with_status_details(-A: Data, reply: ServerReply<A>, details: List<&2, U32>) -> ServerReply<A>:
  ServerReply.with_bin_trailer(A, reply, status_details_header(), details)

def ServerReply.err_with_details(-A: Data, status: GStatus, details: List<&2, U32>,
  headers: List<&2, Hp.Header>, trailers: List<&2, Hp.Header>) -> ServerReply<A>:
  ServerReply{Fail{status}, ResponseMeta{headers, List.append(&2, Hp.Header, trailers, [status_details_header_of(details)])}}

def Context.header(ctx: Context, name: String) -> Maybe<&2, String>:
  match ctx:
    case Context{metadata, _}: header(metadata, name)

def Context.headers_for(ctx: Context, name: String) -> List<&2, String>:
  match ctx:
    case Context{metadata, _}: header_all(metadata, name)

def Context.authority(ctx: Context) -> Maybe<&2, String>:
  Context.header(ctx, ":authority")

def Context.bin_header(ctx: Context, +name: String) -> Maybe<&2, List<&2, U32>>:
  match ctx:
    case Context{metadata, _}: bin_header_find(is_bin_header(name), metadata, name)

def Context.bin_headers_for(ctx: Context, +name: String) -> List<&2, List<&2, U32>>:
  match ctx:
    case Context{metadata, _}: bin_headers_find(is_bin_header(name), metadata, name)

# HTTP/2 & gRPC header, *-bin base64, and :authority validation
# -------------------------------------------------------------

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
    || String.eq(name, "grpc-encoding")
    || String.eq(name, "grpc-accept-encoding")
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
      is_header_name_chars(full) && Bool.not(is_reserved_header(full)) && Bool.not(String.eq(full, "-bin"))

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

def valid_bin_value(is_bin: Bool, value: String) -> Bool:
  match is_bin:
    case False{}: True{}
    case True{}: Maybe.is_some(&2, List<&2, U32>, base64_decode(value))

def valid_header(h: Hp.Header) -> Bool:
  match h:
    case Hp.Header{+name, +value}:
      valid_header_name(name) && valid_header_value(value) && valid_bin_value(is_bin_header(name), value)

def valid_metadata(hs: List<&2, Hp.Header>) -> Bool:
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

type NormalizedOpts is Data:
  NormalizedOpts{
    authority: String,
    metadata: List<&2, Hp.Header>,
    timeout_ms: U32,
    max_recv_bytes: U32,
    max_send_bytes: U32,
    compression: Compression
  }

def normalize_opts(opts: CallOptions) -> NormalizedOpts:
  match opts:
    case CallOptions{auth, md, ms}:
      NormalizedOpts{auth, md, ms, Grpc.default_max_message_bytes(), Grpc.default_max_message_bytes(), Identity{}}
    case CallOptionsEx{auth, md, ms, mr, msend, comp}:
      NormalizedOpts{auth, md, ms, effective_limit(mr), effective_limit(msend), comp}

def build_headers_checked(path: String, authority: Maybe<&2, String>, metadata: List<&2, Hp.Header>,
  +ms: U32, comp: Compression, ok: Bool) -> Result<&2, &2, GStatus, List<&2, Hp.Header>>:
  match authority ok:
    case None{} _: Fail{GStatus{Grpc.invalid_argument(), "invalid :authority header"}}
    case Some{_} False{}: Fail{GStatus{Grpc.invalid_argument(), "invalid request metadata"}}
    case Some{host} True{}:
      base : List<&2, Hp.Header> = [
        Hp.Header{":method", "POST"},
        Hp.Header{":scheme", "http"},
        Hp.Header{":path", path},
        Hp.Header{":authority", host},
        Hp.Header{"content-type", "application/grpc"},
        Hp.Header{"te", "trailers"},
        Hp.Header{"grpc-accept-encoding", "identity,gzip"}
      ]
      enc_part = List.append(&2, Hp.Header, Grpc.encoding_hdr(comp), Grpc.timeout_hdr(ms, U32.is_zero(ms)))
      tail = List.append(&2, Hp.Header, enc_part, metadata)
      Done{List.append(&2, Hp.Header, base, tail)}

def build_call_headers_norm(path: String, opts: NormalizedOpts) -> Result<&2, &2, GStatus, List<&2, Hp.Header>>:
  match opts:
    case NormalizedOpts{authority, +metadata, timeout_ms, _, _, comp}:
      build_headers_checked(path, resolve_authority(authority), metadata, timeout_ms, comp, valid_metadata(metadata))

def build_call_headers(path: String, opts: CallOptions) -> Result<&2, &2, GStatus, List<&2, Hp.Header>>:
  build_call_headers_norm(path, normalize_opts(opts))

def response(-A: Data, parsed: Maybe<&2, A>) -> Result<&2, &2, GStatus, A>:
  match parsed:
    case Some{value}: Done{value}
    case None{}: Fail{GStatus{Grpc.internal(), "invalid protobuf response"}}

def encoded(bytes: Maybe<&2, List<&2, U32>>) -> Result<&2, &2, GStatus, List<&2, U32>>:
  match bytes:
    case None{}: Fail{GStatus{Grpc.internal(), "invalid protobuf response"}}
    case Some{value}: Done{value}

# Server response header/trailer writing
# --------------------------------------

def send_headers_validated(+sid: U32, +conn: Chan(H2.H2Msg), +max_send: U32, +comp: Compression,
  +headers: List<&2, Hp.Header>, ok: Bool) -> IO(Result<&2, &2, GStatus, GSink>):
  match ok:
    case False{}:
      do IO<Result<&2, &2, GStatus, GSink>>:
        +st : GStatus = GStatus{Grpc.internal(), "invalid response metadata"}
        Grpc.finish(GSink{sid, conn, False{}, max_send, comp}, st)
        return Fail{st}
    case True{}:
      do IO<Result<&2, &2, GStatus, GSink>>:
        Grpc.put(conn, sid, Wire.CHead{List.append(&2, Hp.Header, Grpc.reply_headers_with(comp), headers), False{}})
        return Done{GSink{sid, conn, True{}, max_send, comp}}

def send_response_headers(sink: GSink, +headers: List<&2, Hp.Header>) -> IO(Result<&2, &2, GStatus, GSink>):
  match sink:
    case GSink{+sid, +conn, True{}, max_send, comp}:
      do IO<Result<&2, &2, GStatus, GSink>>:
        +st : GStatus = GStatus{Grpc.internal(), "response headers already sent"}
        Grpc.finish(GSink{sid, conn, True{}, max_send, comp}, st)
        return Fail{st}
    case GSink{sid, conn, False{}, max_send, comp}:
      send_headers_validated(sid, conn, max_send, comp, headers, valid_metadata(headers))

def finish_trailers_validated(+sid: U32, +conn: Chan(H2.H2Msg), +started: Bool, max_send: U32, comp: Compression,
  status: GStatus, trailers: List<&2, Hp.Header>, ok: Bool) -> IO(Unit):
  match ok:
    case False{}:
      Grpc.finish(GSink{sid, conn, started, max_send, comp}, GStatus{Grpc.internal(), "invalid response trailers"})
    case True{}:
      Grpc.put(conn, sid, Wire.CHead{List.append(&2, Hp.Header, Grpc.trailers(status, Bool.not(started)), trailers), True{}})

def finish_with_trailers(sink: GSink, status: GStatus, +trailers: List<&2, Hp.Header>) -> IO(Unit):
  match sink:
    case GSink{sid, conn, started, max_send, comp}:
      finish_trailers_validated(sid, conn, started, max_send, comp, status, trailers, valid_metadata(trailers))

def finish_started_err(started: Result<&2, &2, GStatus, GSink>, st: GStatus, trailers: List<&2, Hp.Header>) -> IO(Unit):
  match started:
    case Fail{_}: IO.pure(Unit, Unit{})
    case Done{k}: finish_with_trailers(k, st, trailers)

def reply_error_meta(sink: GSink, headers: List<&2, Hp.Header>, st: GStatus, trailers: List<&2, Hp.Header>) -> IO(Unit):
  match headers:
    case Nil{}: finish_with_trailers(sink, st, trailers)
    case Con{h, t}:
      do IO<Unit>:
        started : Result<&2, &2, GStatus, GSink> <- send_response_headers(sink, Con{h, t})
        finish_started_err(started, st, trailers)

def send_started_reply_done(sent: Result<&2, &2, GStatus, GSink>, trailers: List<&2, Hp.Header>) -> IO(Unit):
  match sent:
    case Fail{_}: IO.pure(Unit, Unit{})
    case Done{next}: finish_with_trailers(next, GStatus{0, ""}, trailers)

def send_started_reply(started: Result<&2, &2, GStatus, GSink>, msg: List<&2, U32>, trailers: List<&2, Hp.Header>) -> IO(Unit):
  match started:
    case Fail{_}: IO.pure(Unit, Unit{})
    case Done{k}:
      do IO<Unit>:
        sent : Result<&2, &2, GStatus, GSink> <- Grpc.send_checked(k, msg)
        send_started_reply_done(sent, trailers)

def reply_meta_checked(ok_h: Bool, ok_t: Bool, answer: Result<&2, &2, GStatus, List<&2, U32>>,
  sink: GSink, headers: List<&2, Hp.Header>, trailers: List<&2, Hp.Header>) -> IO(Unit):
  match ok_h ok_t answer:
    case False{} _ _: Grpc.finish(sink, GStatus{Grpc.internal(), "invalid response metadata"})
    case True{} False{} _: Grpc.finish(sink, GStatus{Grpc.internal(), "invalid response trailers"})
    case True{} True{} Fail{st}: reply_error_meta(sink, headers, st, trailers)
    case True{} True{} Done{msg}:
      do IO<Unit>:
        started : Result<&2, &2, GStatus, GSink> <- send_response_headers(sink, headers)
        send_started_reply(started, msg, trailers)

def reply_with_meta(sink: GSink, +headers: List<&2, Hp.Header>, answer: Result<&2, &2, GStatus, List<&2, U32>>,
  +trailers: List<&2, Hp.Header>) -> IO(Unit):
  reply_meta_checked(valid_metadata(headers), valid_metadata(trailers), answer, sink, headers, trailers)

def serve_unary(~A: Data, ~B: Data, ~encode: B -> Maybe<&2, List<&2, U32>>,
  handle: Context -> A -> IO(Result<&2, &2, GStatus, B>),
  ctx: Context, req: Maybe<&2, A>, sink: GSink) -> IO(Unit):
  match req:
    case None{}: Grpc.finish(sink, GStatus{Grpc.invalid_argument(), "invalid protobuf request"})
    case Some{value}:
      do IO<Unit>:
        answer : Result<&2, &2, GStatus, B> <- handle(ctx, value)
        Grpc.reply(sink, Result.bind(&2, &2, GStatus, B, List<&2, U32>, answer, v => encoded(encode(v))))

def finish_unary_meta(~B: Data, ~encode: B -> Maybe<&2, List<&2, U32>>, reply: ServerReply<B>, sink: GSink) -> IO(Unit):
  match reply:
    case ServerReply{answer, ResponseMeta{headers, trailers}}:
      reply_with_meta(sink, headers, Result.bind(&2, &2, GStatus, B, List<&2, U32>, answer, v => encoded(encode(v))), trailers)

def serve_unary_meta(~A: Data, ~B: Data, ~encode: B -> Maybe<&2, List<&2, U32>>,
  handle: Context -> A -> IO(ServerReply<B>),
  ctx: Context, req: Maybe<&2, A>, sink: GSink) -> IO(Unit):
  match req:
    case None{}: Grpc.finish(sink, GStatus{Grpc.invalid_argument(), "invalid protobuf request"})
    case Some{value}:
      do IO<Unit>:
        reply : ServerReply<B> <- handle(ctx, value)
        finish_unary_meta(~B, ~encode, reply, sink)

# Streaming reader (with configurable max_recv_bytes and gzip decompression)
# --------------------------------------------------------------------------

type Read<-A: Data> is Type:
  Item{value: A, next: Unit -> IO(Read<A>)}
  End{}
  Refused{status: GStatus}

type MetaRead<-A: Data> is Type:
  MetaItem{value: A, headers: List<&2, Hp.Header>, next: Unit -> IO(MetaRead<A>)}
  MetaEnd{meta: ResponseMeta}
  MetaRefused{error: CallError}

type Source is Data:
  Source{
    events: Chan(H2.SEv),
    response: Bool,
    headers: List<&2, Hp.Header>,
    encoding: Maybe<&2, Compression>,
    max_recv: U32
  }
  Closed{status: GStatus, meta: ResponseMeta, encoding: Maybe<&2, Compression>, max_recv: U32}

type Cut is Data:
  Need{decoder: GRd}
  Found{compressed: Bool, message: List<&2, U32>, rest: List<&2, U32>}
  BadFrame{status: GStatus}

type Cursor is Data:
  Cursor{source: Source, part: Cut}

def source_headers(src: Source) -> List<&2, Hp.Header>:
  match src:
    case Source{_, _, headers, _, _}: headers
    case Closed{_, ResponseMeta{headers, _}, _, _}: headers

def source_meta(src: Source) -> ResponseMeta:
  match src:
    case Source{_, _, headers, _, _}: ResponseMeta{headers, Nil{}}
    case Closed{_, meta, _, _}: meta

def source_encoding(src: Source) -> Maybe<&2, Compression>:
  match src:
    case Source{_, _, _, enc, _}: enc
    case Closed{_, _, enc, _}: enc

def source_max_recv(src: Source) -> U32:
  match src:
    case Source{_, _, _, _, mr}: mr
    case Closed{_, _, _, mr}: mr

def cut_end(step: GStep) -> Cut:
  match step:
    case GStep{_, Some{GFrame{comp, message}}}: Found{comp, message, Nil{}}
    case GStep{GBad{st}, _}: BadFrame{st}
    case GStep{rd, None{}}: Need{rd}

def cut(bs: List<&2, U32>, step: GStep, +max_recv: U32) -> Cut:
  match bs:
    case Nil{}: cut_end(step)
    case Con{b, t}:
      match step:
        case GStep{_, Some{GFrame{comp, message}}}: Found{comp, message, Con{b, t}}
        case GStep{GBad{st}, _}: BadFrame{st}
        case GStep{rd, None{}}: cut(t, Grpc.rd_step_max(rd, b, max_recv), max_recv)

def ready(source: Source) -> Cursor:
  Cursor{source, Need{GHead{0, Nil{}}}}

def single_cursor(bytes: List<&2, U32>) -> Cursor:
  Cursor{Closed{GStatus{0, ""}, ResponseMeta.empty(), Some{Identity{}}, Grpc.default_max_message_bytes()},
    Found{False{}, bytes, Nil{}}}

def after_data(+events: Chan(H2.SEv), response_side: Bool, headers: List<&2, Hp.Header>,
  enc: Maybe<&2, Compression>, max_recv: U32, ended: Bool) -> Source:
  match response_side ended:
    case _ False{}: Source{events, response_side, headers, enc, max_recv}
    case False{} True{}: Closed{GStatus{0, ""}, ResponseMeta{headers, Nil{}}, enc, max_recv}
    case True{} True{}: Closed{GStatus{Grpc.unknown(), "missing gRPC trailers"}, ResponseMeta{headers, Nil{}}, enc, max_recv}

def after_headers(+events: Chan(H2.SEv), response_side: Bool, prior: List<&2, Hp.Header>,
  +headers: List<&2, Hp.Header>, enc: Maybe<&2, Compression>, max_recv: U32, ended: Bool) -> Source:
  match response_side ended:
    case False{} fin: after_data(events, False{}, prior, enc, max_recv, fin)
    case True{} True{}: Closed{Grpc.status_of(headers), ResponseMeta{prior, headers}, enc, max_recv}
    case True{} False{}:
      +merged = List.append(&2, Hp.Header, prior, headers)
      Source{events, True{}, merged, parse_grpc_encoding(merged), max_recv}

def http_status_code(ok_200: Bool, status: String, events: Chan(H2.SEv), prior: List<&2, Hp.Header>,
  headers: List<&2, Hp.Header>, enc: Maybe<&2, Compression>, max_recv: U32, ended: Bool) -> Source:
  match ok_200:
    case True{}: after_headers(events, True{}, prior, headers, enc, max_recv, ended)
    case False{}:
      Closed{Grpc.http_status(status), ResponseMeta{List.append(&2, Hp.Header, prior, headers), Nil{}}, enc, max_recv}

def http_response_code(code: Maybe<&2, String>, events: Chan(H2.SEv), prior: List<&2, Hp.Header>,
  headers: List<&2, Hp.Header>, enc: Maybe<&2, Compression>, max_recv: U32, ended: Bool) -> Source:
  match code:
    case None{}: after_headers(events, True{}, prior, headers, enc, max_recv, ended)
    case Some{+status}: http_status_code(String.eq(status, "200"), status, events, prior, headers, enc, max_recv, ended)

def http_response(headers: List<&2, Hp.Header>, +events: Chan(H2.SEv), response_side: Bool,
  prior: List<&2, Hp.Header>, enc: Maybe<&2, Compression>, max_recv: U32, ended: Bool) -> Source:
  match response_side:
    case False{}: after_headers(events, False{}, prior, headers, enc, max_recv, ended)
    case True{}:
      +hs = headers
      http_response_code(Grpc.hdr(hs, ":status"), events, prior, hs, enc, max_recv, ended)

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

def feed(+events: Chan(H2.SEv), +side: Bool, prior: List<&2, Hp.Header>, enc: Maybe<&2, Compression>,
  +max_recv: U32, rd: GRd, event: Maybe<&1, H2.SEv>) -> Cursor:
  match event:
    case Some{H2.SGot{Wire.EvData{_, bytes, fin}}}:
      Cursor{after_data(events, side, prior, enc, max_recv, fin), cut(bytes, GStep{rd, None{}}, max_recv)}
    case Some{H2.SGot{Wire.EvHeaders{_, hs, fin}}}:
      Cursor{http_response(hs, events, side, prior, enc, max_recv, fin), Need{rd}}
    case Some{H2.SGot{Wire.EvRst{_, +code}}}:
      Cursor{Closed{GStatus{rst_code(code), "stream reset: " ++ U32.show(code)}, ResponseMeta{prior, Nil{}}, enc, max_recv}, Need{rd}}
    case Some{H2.SGone{why}}:
      Cursor{Closed{GStatus{14, why}, ResponseMeta{prior, Nil{}}, enc, max_recv}, Need{rd}}
    case None{}:
      Cursor{Closed{GStatus{14, "connection closed"}, ResponseMeta{prior, Nil{}}, enc, max_recv}, Need{rd}}
    case _:
      Cursor{Source{events, side, prior, enc, max_recv}, Need{rd}}

def finish_read_ok(-A: Data, rd: GRd) -> Read<A>:
  match rd:
    case GHead{0, _}: End{}
    case _: Refused{GStatus{13, "stream ended inside a message"}}

def finish_read(-A: Data, st: GStatus, rd: GRd) -> Read<A>:
  match st:
    case GStatus{0, _}: finish_read_ok(A, rd)
    case status: Refused{status}

def item(-A: Data, x: Maybe<&2, A>, next: Unit -> IO(Read<A>), bad: GStatus) -> Read<A>:
  match x:
    case Some{v}: Item{v, next}
    case None{}: Refused{bad}

def read_decoded(-A: Data, decode: List<&2, U32> -> Maybe<&2, A>,
  wire: Result<&2, &2, GStatus, List<&2, U32>>, next: Unit -> IO(Read<A>), bad: GStatus) -> Read<A>:
  match wire:
    case Fail{st}: Refused{st}
    case Done{plain}: item(A, decode(plain), next, bad)

def reading(~A: Data, ~decode: List<&2, U32> -> Maybe<&2, A>, fuel: Nat, cursor: Cursor, +bad: GStatus) -> IO(Read<A>):
  match fuel cursor:
    case 0n _: IO.pure(Read<A>, Refused{GStatus{8, "stream limit exceeded"}})
    case 1n+f Cursor{_, BadFrame{st}}: IO.pure(Read<A>, Refused{st})
    case 1n+f Cursor{+source, Found{comp, message, rest}}:
      +mr = source_max_recv(source)
      do IO<Read<A>>:
        wire : Result<&2, &2, GStatus, List<&2, U32>> <- decode_wire_frame(comp, message, source_encoding(source), mr)
        return read_decoded(A, decode, wire,
          u => reading(~A, ~decode, f, Cursor{source, cut(rest, GStep{GHead{0, Nil{}}, None{}}, mr)}, bad), bad)
    case 1n+f Cursor{Closed{st, _, _, _}, Need{rd}}: IO.pure(Read<A>, finish_read(A, st, rd))
    case 1n+f Cursor{Source{+events, +side, prior, enc, +mr}, Need{rd}}:
      do IO<Read<A>>:
        event : Maybe<&1, H2.SEv> <- Chan.recv(H2.SEv, events)
        reading(~A, ~decode, f, feed(events, side, prior, enc, mr, rd, event), bad)

def read(~A: Data, ~decode: List<&2, U32> -> Maybe<&2, A>, cursor: Cursor, bad: GStatus) -> IO(Read<A>):
  reading(~A, ~decode, H2.H2io.fuel(), cursor, bad)

def finish_read_meta_ok(-A: Data, meta: ResponseMeta, rd: GRd) -> MetaRead<A>:
  match rd:
    case GHead{0, _}: MetaEnd{meta}
    case _: MetaRefused{CallError{GStatus{13, "stream ended inside a message"}, meta}}

def finish_read_meta(-A: Data, st: GStatus, meta: ResponseMeta, rd: GRd) -> MetaRead<A>:
  match st:
    case GStatus{0, _}: finish_read_meta_ok(A, meta, rd)
    case status: MetaRefused{CallError{status, meta}}

def meta_item(-A: Data, x: Maybe<&2, A>, headers: List<&2, Hp.Header>, next: Unit -> IO(MetaRead<A>),
  bad: GStatus, meta: ResponseMeta) -> MetaRead<A>:
  match x:
    case Some{v}: MetaItem{v, headers, next}
    case None{}: MetaRefused{CallError{bad, meta}}

def read_meta_decoded(-A: Data, decode: List<&2, U32> -> Maybe<&2, A>,
  wire: Result<&2, &2, GStatus, List<&2, U32>>, headers: List<&2, Hp.Header>,
  next: Unit -> IO(MetaRead<A>), bad: GStatus, meta: ResponseMeta) -> MetaRead<A>:
  match wire:
    case Fail{st}: MetaRefused{CallError{st, meta}}
    case Done{plain}: meta_item(A, decode(plain), headers, next, bad, meta)

def reading_meta(~A: Data, ~decode: List<&2, U32> -> Maybe<&2, A>, fuel: Nat, cursor: Cursor, +bad: GStatus) -> IO(MetaRead<A>):
  match fuel cursor:
    case 0n Cursor{source, _}:
      IO.pure(MetaRead<A>, MetaRefused{CallError{GStatus{8, "stream limit exceeded"}, source_meta(source)}})
    case 1n+f Cursor{source, BadFrame{st}}:
      IO.pure(MetaRead<A>, MetaRefused{CallError{st, source_meta(source)}})
    case 1n+f Cursor{+source, Found{comp, message, rest}}:
      +mr = source_max_recv(source)
      do IO<MetaRead<A>>:
        wire : Result<&2, &2, GStatus, List<&2, U32>> <- decode_wire_frame(comp, message, source_encoding(source), mr)
        return read_meta_decoded(A, decode, wire, source_headers(source),
          u => reading_meta(~A, ~decode, f, Cursor{source, cut(rest, GStep{GHead{0, Nil{}}, None{}}, mr)}, bad),
          bad, source_meta(source))
    case 1n+f Cursor{Closed{st, meta, _, _}, Need{rd}}:
      IO.pure(MetaRead<A>, finish_read_meta(A, st, meta, rd))
    case 1n+f Cursor{Source{+events, +side, prior, enc, +mr}, Need{rd}}:
      do IO<MetaRead<A>>:
        event : Maybe<&1, H2.SEv> <- Chan.recv(H2.SEv, events)
        reading_meta(~A, ~decode, f, feed(events, side, prior, enc, mr, rd, event), bad)

def read_meta(~A: Data, ~decode: List<&2, U32> -> Maybe<&2, A>, cursor: Cursor, bad: GStatus) -> IO(MetaRead<A>):
  reading_meta(~A, ~decode, H2.H2io.fuel(), cursor, bad)

# Streaming writer (client requests & server replies)
# ---------------------------------------------------

type Write<-A: Data> is Type:
  Write{send: A -> IO(Write<A>), finish: GStatus -> IO(Unit)}
  FailedWrite{status: GStatus}

type MetaWrite<-A: Data> is Type:
  MetaWrite{
    send_headers: List<&2, Hp.Header> -> IO(MetaWrite<A>),
    send: A -> IO(MetaWrite<A>),
    finish: GStatus -> List<&2, Hp.Header> -> IO(Unit)
  }
  FailedMetaWrite{status: GStatus}

type Destination is Data:
  Request{sid: U32, conn: Chan(H2.H2Msg), max_send: U32, compression: Compression}
  Reply{sink: GSink}

def close_request(+sid: U32, +conn: Chan(H2.H2Msg), status: GStatus) -> IO(Unit):
  match status:
    case GStatus{0, _}: Grpc.put(conn, sid, Wire.CData{Nil{}, True{}})
    case _:
      do IO<Unit>:
        r : Result<&1, &1, H2.H2Msg, Unit> <- Chan.send(H2.H2Msg, conn, H2.MReset{sid, Wire.H2.cancel()})
        return Unit{}

def finish(dest: Destination, status: GStatus) -> IO(Unit):
  match dest:
    case Request{sid, conn, _, _}: close_request(sid, conn, status)
    case Reply{sink}: Grpc.finish(sink, status)

def queued(dest: Destination, result: Result<&1, &1, H2.H2Msg, Unit>) -> Result<&2, &2, GStatus, Destination>:
  match result:
    case Done{_}: Done{dest}
    case Fail{_}: Fail{GStatus{14, "connection closed"}}

def put_reply_res(r: Result<&2, &2, GStatus, GSink>) -> Result<&2, &2, GStatus, Destination>:
  match r:
    case Fail{st}: Fail{st}
    case Done{k}: Done{Reply{k}}

def put_req_framed(+dest: Destination, +sid: U32, +conn: Chan(H2.H2Msg),
  framed: Result<&2, &2, GStatus, List<&2, U32>>) -> IO(Result<&2, &2, GStatus, Destination>):
  match framed:
    case Fail{+st}:
      do IO<Result<&2, &2, GStatus, Destination>>:
        close_request(sid, conn, st)
        return Fail{st}
    case Done{wire_bytes}:
      do IO<Result<&2, &2, GStatus, Destination>>:
        sent : Result<&1, &1, H2.H2Msg, Unit> <- Chan.send(H2.H2Msg, conn, H2.MSend{sid, Wire.CData{wire_bytes, False{}}})
        return queued(dest, sent)

def put(+dest: Destination, bytes: Maybe<&2, List<&2, U32>>) -> IO(Result<&2, &2, GStatus, Destination>):
  match dest bytes:
    case Reply{k} Some{msg}:
      do IO<Result<&2, &2, GStatus, Destination>>:
        r : Result<&2, &2, GStatus, GSink> <- Grpc.send_checked(k, msg)
        return put_reply_res(r)
    case Request{+sid, +conn, +max_send, +comp} Some{msg}:
      do IO<Result<&2, &2, GStatus, Destination>>:
        framed : Result<&2, &2, GStatus, List<&2, U32>> <- encode_wire_frame(msg, max_send, comp)
        put_req_framed(Request{sid, conn, max_send, comp}, sid, conn, framed)
    case Reply{k} None{}:
      do IO<Result<&2, &2, GStatus, Destination>>:
        +st : GStatus = GStatus{13, "invalid protobuf response"}
        Grpc.finish(k, st)
        return Fail{st}
    case Request{sid, conn, _, _} None{}:
      do IO<Result<&2, &2, GStatus, Destination>>:
        +st : GStatus = GStatus{3, "invalid protobuf request"}
        close_request(sid, conn, st)
        return Fail{st}

def writing(~A: Data, ~encode: A -> Maybe<&2, List<&2, U32>>, fuel: Nat, result: Result<&2, &2, GStatus, Destination>) -> Write<A>:
  match fuel result:
    case _ Fail{st}: FailedWrite{st}
    case 0n Done{_}: FailedWrite{GStatus{8, "stream limit exceeded"}}
    case 1n+f Done{+dest}:
      Write{value => IO.bind(Result<&2, &2, GStatus, Destination>, Write<A>, put(dest, encode(value)),
          r => IO.pure(Write<A>, writing(~A, ~encode, f, r))), st => finish(dest, st)}

def writer(~A: Data, ~encode: A -> Maybe<&2, List<&2, U32>>, dest: Destination) -> Write<A>:
  writing(~A, ~encode, H2.H2io.fuel(), Done{dest})

def put_sink(k: GSink, bytes: Maybe<&2, List<&2, U32>>) -> IO(Result<&2, &2, GStatus, GSink>):
  match bytes:
    case Some{msg}: Grpc.send_checked(k, msg)
    case None{}:
      do IO<Result<&2, &2, GStatus, GSink>>:
        +st : GStatus = GStatus{13, "invalid protobuf response"}
        Grpc.finish(k, st)
        return Fail{st}

def meta_writing(~A: Data, ~encode: A -> Maybe<&2, List<&2, U32>>, +fuel: Nat, result: Result<&2, &2, GStatus, GSink>) -> MetaWrite<A>:
  match fuel result:
    case _ Fail{st}: FailedMetaWrite{st}
    case 0n Done{_}: FailedMetaWrite{GStatus{8, "stream limit exceeded"}}
    case 1n+f Done{+sink}:
      MetaWrite{
        hs => IO.bind(Result<&2, &2, GStatus, GSink>, MetaWrite<A>, send_response_headers(sink, hs),
          r => IO.pure(MetaWrite<A>, meta_writing(~A, ~encode, f, r))),
        value => IO.bind(Result<&2, &2, GStatus, GSink>, MetaWrite<A>, put_sink(sink, encode(value)),
          r => IO.pure(MetaWrite<A>, meta_writing(~A, ~encode, f, r))),
        st => ts => finish_with_trailers(sink, st, ts)
      }

def meta_writer(~A: Data, ~encode: A -> Maybe<&2, List<&2, U32>>, sink: GSink) -> MetaWrite<A>:
  meta_writing(~A, ~encode, H2.H2io.fuel(), Done{sink})

# Stream combinators
# ------------------

def collect(~A: Data, fuel: Nat, event: Read<A>, acc: List<&2, A>) -> IO(Outcome(List<&2, A>)):
  match fuel event:
    case _ End{}: IO.pure(Outcome(List<&2, A>), Done{List.reverse(&2, A, acc)})
    case _ Refused{st}: IO.pure(Outcome(List<&2, A>), Fail{st})
    case 0n Item{_, _}: IO.pure(Outcome(List<&2, A>), Fail{GStatus{8, "stream limit exceeded"}})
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
      IO.pure(ResponseOutcome(List<&2, A>), Fail{CallError{GStatus{8, "stream limit exceeded"}, ResponseMeta{headers, Nil{}}}})
    case 1n+f MetaItem{x, _, next}:
      do IO<ResponseOutcome(List<&2, A>)>:
        e : MetaRead<A> <- next(Unit{})
        collect_meta(~A, f, e, Con{x, acc})

def all_meta(~A: Data, input: IO(MetaRead<A>)) -> IO(ResponseOutcome(List<&2, A>)):
  IO.bind(MetaRead<A>, ResponseOutcome(List<&2, A>), input, e => collect_meta(~A, H2.H2io.fuel(), e, Nil{}))

def single_end(-A: Data, value: A, end: Read<A>, bad: GStatus) -> Outcome(A):
  match end:
    case End{}: Done{value}
    case Refused{st}: Fail{st}
    case Item{_, _}: Fail{bad}

def single(~A: Data, first: Read<A>, +bad: GStatus) -> IO(Outcome(A)):
  match first:
    case End{}: IO.pure(Outcome(A), Fail{bad})
    case Refused{st}: IO.pure(Outcome(A), Fail{st})
    case Item{x, next}:
      do IO<Outcome(A)>:
        e : Read<A> <- next(Unit{})
        return single_end(A, x, e, bad)

def single_meta_end(-A: Data, value: A, end: MetaRead<A>, bad: GStatus) -> ResponseOutcome(A):
  match end:
    case MetaEnd{meta}: Done{CallResult{value, meta}}
    case MetaRefused{err}: Fail{err}
    case MetaItem{_, headers, _}: Fail{CallError{bad, ResponseMeta{headers, Nil{}}}}

def single_meta(~A: Data, first: MetaRead<A>, +bad: GStatus) -> IO(ResponseOutcome(A)):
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
        close(GStatus{0, ""})
        return Done{Unit{}}
    case Con{x, rest} Write{send, _}:
      do IO<Outcome(Unit)>:
        next : Write<A> <- send(x)
        send_all(~A, rest, next)

def send_all_meta(~A: Data, xs: List<&2, A>, out: MetaWrite<A>, trailers: List<&2, Hp.Header>) -> IO(Unit):
  match xs out:
    case _ FailedMetaWrite{_}: IO.pure(Unit, Unit{})
    case Nil{} MetaWrite{_, _, close}: close(GStatus{0, ""}, trailers)
    case Con{x, rest} MetaWrite{_, send, _}:
      do IO<Unit>:
        next : MetaWrite<A> <- send(x)
        send_all_meta(~A, rest, next, trailers)

def start_meta_headers(~A: Data, headers: List<&2, Hp.Header>, out: MetaWrite<A>) -> IO(MetaWrite<A>):
  match headers out:
    case Nil{} w: IO.pure(MetaWrite<A>, w)
    case _ FailedMetaWrite{st}: IO.pure(MetaWrite<A>, FailedMetaWrite{st})
    case hs MetaWrite{send_h, _, _}: send_h(hs)

def finish_list_meta(~A: Data, outcome: Outcome(List<&2, A>), started: MetaWrite<A>, trailers: List<&2, Hp.Header>) -> IO(Unit):
  match outcome started:
    case _ FailedMetaWrite{_}: IO.pure(Unit, Unit{})
    case Fail{st} MetaWrite{_, _, close}: close(st, trailers)
    case Done{xs} sink: send_all_meta(~A, xs, sink, trailers)

def write_list_meta_checked(~A: Data, ok_h: Bool, ok_t: Bool, out: MetaWrite<A>, outcome: Outcome(List<&2, A>),
  headers: List<&2, Hp.Header>, trailers: List<&2, Hp.Header>) -> IO(Unit):
  match ok_h ok_t out:
    case _ _ FailedMetaWrite{_}: IO.pure(Unit, Unit{})
    case False{} _ MetaWrite{_, _, close}: close(GStatus{Grpc.internal(), "invalid response metadata"}, Nil{})
    case True{} False{} MetaWrite{_, _, close}: close(GStatus{Grpc.internal(), "invalid response trailers"}, Nil{})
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
    e => single(~B, e, GStatus{13, "expected one response message"})))

def client_many_meta(~A: Data, ~B: Data, values: List<&2, A>, out: Write<A>, incoming: IO(MetaRead<B>)) -> IO(ResponseOutcome(List<&2, B>)):
  batch_meta(~A, ~List<&2, B>, values, out, all_meta(~B, incoming))

def client_one_meta(~A: Data, ~B: Data, values: List<&2, A>, out: Write<A>, incoming: IO(MetaRead<B>)) -> IO(ResponseOutcome(B)):
  batch_meta(~A, ~B, values, out, IO.bind(MetaRead<B>, ResponseOutcome(B), incoming,
    e => single_meta(~B, e, GStatus{13, "expected one response message"})))

# Client stream lifecycle & prompt deadline cancellation
# ------------------------------------------------------

def registered(~A: Data, active: Result<&1, &1, U32, Unit>, sid: U32, conn: Chan(H2.H2Msg),
  action: IO(Outcome(A))) -> IO(Outcome(A)):
  match active:
    case Done{_}: action
    case Fail{_}:
      do IO<Outcome(A)>:
        close_request(sid, conn, GStatus{4, "deadline exceeded"})
        return Fail{GStatus{4, "deadline exceeded"}}

def registered_meta(~A: Data, active: Result<&1, &1, U32, Unit>, sid: U32, conn: Chan(H2.H2Msg),
  action: IO(ResponseOutcome(A))) -> IO(ResponseOutcome(A)):
  match active:
    case Done{_}: action
    case Fail{_}:
      do IO<ResponseOutcome(A)>:
        close_request(sid, conn, GStatus{4, "deadline exceeded"})
        return Fail{CallError{GStatus{4, "deadline exceeded"}, ResponseMeta.empty()}}

def finish_if_not_timed_out(flag: Result<&1, &1, Unit, Unit>, sid: U32, conn: Chan(H2.H2Msg)) -> IO(Unit):
  match flag:
    case Done{_}: close_request(sid, conn, GStatus{1, "exchange finished"})
    case Fail{_}: IO.pure(Unit, Unit{})

def opened(~A: Data, interact: U32 -> IO(Outcome(A)), +conn: Chan(H2.H2Msg), +events: Chan(H2.SEv),
  slot: Chan(U32), cancelled: Chan(Unit), event: Maybe<&1, H2.SEv>) -> IO(Outcome(A)):
  match event:
    case Some{H2.SOpened{+sid}}:
      do IO<Outcome(A)>:
        active : Result<&1, &1, U32, Unit> <- Chan.send(U32, slot, sid)
        result : Outcome(A) <- registered(~A, active, sid, conn, interact(sid))
        Chan.close(H2.SEv, events)
        not_timed_out : Result<&1, &1, Unit, Unit> <- Chan.send(Unit, cancelled, Unit{})
        finish_if_not_timed_out(not_timed_out, sid, conn)
        return result
    case Some{H2.SGone{why}}: IO.pure(Outcome(A), Fail{GStatus{14, why}})
    case _: IO.pure(Outcome(A), Fail{GStatus{14, "connection closed"}})

def opened_meta(~A: Data, interact: U32 -> IO(ResponseOutcome(A)), +conn: Chan(H2.H2Msg), +events: Chan(H2.SEv),
  slot: Chan(U32), cancelled: Chan(Unit), event: Maybe<&1, H2.SEv>) -> IO(ResponseOutcome(A)):
  match event:
    case Some{H2.SOpened{+sid}}:
      do IO<ResponseOutcome(A)>:
        active : Result<&1, &1, U32, Unit> <- Chan.send(U32, slot, sid)
        result : ResponseOutcome(A) <- registered_meta(~A, active, sid, conn, interact(sid))
        Chan.close(H2.SEv, events)
        not_timed_out : Result<&1, &1, Unit, Unit> <- Chan.send(Unit, cancelled, Unit{})
        finish_if_not_timed_out(not_timed_out, sid, conn)
        return result
    case Some{H2.SGone{why}}: IO.pure(ResponseOutcome(A), Fail{CallError{GStatus{14, why}, ResponseMeta.empty()}})
    case _: IO.pure(ResponseOutcome(A), Fail{CallError{GStatus{14, "connection closed"}, ResponseMeta.empty()}})

def opening(~A: Data, interact: U32 -> IO(Outcome(A)), +conn: Chan(H2.H2Msg), +events: Chan(H2.SEv),
  slot: Chan(U32), cancelled: Chan(Unit), result: Result<&1, &1, H2.H2Msg, Unit>) -> IO(Outcome(A)):
  match result:
    case Fail{_}: IO.pure(Outcome(A), Fail{GStatus{14, "connection closed"}})
    case Done{_}:
      do IO<Outcome(A)>:
        e : Maybe<&1, H2.SEv> <- Chan.recv(H2.SEv, events)
        opened(~A, interact, conn, events, slot, cancelled, e)

def opening_meta(~A: Data, interact: U32 -> IO(ResponseOutcome(A)), +conn: Chan(H2.H2Msg), +events: Chan(H2.SEv),
  slot: Chan(U32), cancelled: Chan(Unit), result: Result<&1, &1, H2.H2Msg, Unit>) -> IO(ResponseOutcome(A)):
  match result:
    case Fail{_}: IO.pure(ResponseOutcome(A), Fail{CallError{GStatus{14, "connection closed"}, ResponseMeta.empty()}})
    case Done{_}:
      do IO<ResponseOutcome(A)>:
        e : Maybe<&1, H2.SEv> <- Chan.recv(H2.SEv, events)
        opened_meta(~A, interact, conn, events, slot, cancelled, e)

# Prompt cancellation on client timeout: sends RST_STREAM(CANCEL) immediately without sleeping.
# Wirequill's RFC 9113 s5.1 reset_sids tracking safely ignores late peer frames on the shared connection.
def cancel_active(id: Maybe<&1, U32>, conn: Chan(H2.H2Msg), events: Chan(H2.SEv)) -> IO(Unit):
  match id:
    case None{}: IO.pure(Unit, Unit{})
    case Some{sid}:
      do IO<Unit>:
        Chan.close(H2.SEv, events)
        close_request(sid, conn, GStatus{4, "deadline exceeded"})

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
        return Fail{GStatus{4, "deadline exceeded"}}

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
        return Fail{CallError{GStatus{4, "deadline exceeded"}, ResponseMeta.empty()}}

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
    +def_max : U32 = Grpc.default_max_message_bytes()
    start : (U32 -> IO(Outcome(C))) = sid => interact(writer(~A, ~encode, Request{sid, conn, def_max, Identity{}}),
      read(~B, ~decode, ready(Source{events, True{}, Nil{}, Some{Identity{}}, def_max}), GStatus{13, "invalid protobuf response"}))
    action : IO(Outcome(C)) = IO.bind(Result<&1, &1, H2.H2Msg, Unit>, Outcome(C),
      Chan.send(H2.H2Msg, conn, H2.MOpen{Grpc.call_headers(path, ms), False{}, events}),
      ok => opening(~C, start, conn, events, slot, cancelled, ok))
    timed(~C, ms, action, slot, cancelled, conn, events)

def exchange_open(~A: Data, ~B: Data, ~C: Data, ~encode: A -> Maybe<&2, List<&2, U32>>, ~decode: List<&2, U32> -> Maybe<&2, B>,
  +conn: Chan(H2.H2Msg), headers: List<&2, Hp.Header>, interact: Write<A> -> IO(MetaRead<B>) -> IO(ResponseOutcome(C)),
  +ms: U32, +max_recv: U32, +max_send: U32, +comp: Compression) -> IO(ResponseOutcome(C)):
  do IO<ResponseOutcome(C)>:
    +events : Chan(H2.SEv) <- Chan.new(H2.SEv, 256)
    +slot : Chan(U32) <- Chan.new(U32, 1)
    +cancelled : Chan(Unit) <- Chan.new(Unit, 1)
    start : (U32 -> IO(ResponseOutcome(C))) = sid => interact(writer(~A, ~encode, Request{sid, conn, max_send, comp}),
      read_meta(~B, ~decode, ready(Source{events, True{}, Nil{}, Some{Identity{}}, max_recv}), GStatus{13, "invalid protobuf response"}))
    action : IO(ResponseOutcome(C)) = IO.bind(Result<&1, &1, H2.H2Msg, Unit>, ResponseOutcome(C),
      Chan.send(H2.H2Msg, conn, H2.MOpen{headers, False{}, events}),
      ok => opening_meta(~C, start, conn, events, slot, cancelled, ok))
    timed_meta(~C, ms, action, slot, cancelled, conn, events)

def exchange_built(~A: Data, ~B: Data, ~C: Data, ~encode: A -> Maybe<&2, List<&2, U32>>, ~decode: List<&2, U32> -> Maybe<&2, B>,
  conn: Chan(H2.H2Msg), built: Result<&2, &2, GStatus, List<&2, Hp.Header>>,
  interact: Write<A> -> IO(MetaRead<B>) -> IO(ResponseOutcome(C)),
  ms: U32, max_recv: U32, max_send: U32, comp: Compression) -> IO(ResponseOutcome(C)):
  match built:
    case Fail{st}: IO.pure(ResponseOutcome(C), Fail{CallError{st, ResponseMeta.empty()}})
    case Done{headers}: exchange_open(~A, ~B, ~C, ~encode, ~decode, conn, headers, interact, ms, max_recv, max_send, comp)

def exchange_with_norm(~A: Data, ~B: Data, ~C: Data, ~encode: A -> Maybe<&2, List<&2, U32>>, ~decode: List<&2, U32> -> Maybe<&2, B>,
  conn: Chan(H2.H2Msg), path: String, interact: Write<A> -> IO(MetaRead<B>) -> IO(ResponseOutcome(C)),
  nopts: NormalizedOpts) -> IO(ResponseOutcome(C)):
  match nopts:
    case NormalizedOpts{auth, md, +ms, +max_recv, +max_send, +comp}:
      exchange_built(~A, ~B, ~C, ~encode, ~decode, conn,
        build_call_headers_norm(path, NormalizedOpts{auth, md, ms, max_recv, max_send, comp}),
        interact, ms, max_recv, max_send, comp)

def exchange_with_options(~A: Data, ~B: Data, ~C: Data, ~encode: A -> Maybe<&2, List<&2, U32>>, ~decode: List<&2, U32> -> Maybe<&2, B>,
  conn: Chan(H2.H2Msg), path: String, interact: Write<A> -> IO(MetaRead<B>) -> IO(ResponseOutcome(C)),
  opts: CallOptions) -> IO(ResponseOutcome(C)):
  exchange_with_norm(~A, ~B, ~C, ~encode, ~decode, conn, path, interact, normalize_opts(opts))

def unary_sent(~A: Data, sent: Result<&1, &1, H2.H2Msg, Unit>, incoming: IO(Read<A>)) -> IO(Outcome(A)):
  match sent:
    case Fail{_}: IO.pure(Outcome(A), Fail{GStatus{14, "connection closed"}})
    case Done{_}:
      IO.bind(Read<A>, Outcome(A), incoming,
        e => single(~A, e, GStatus{13, "expected one response message"}))

def unary_sent_meta(~A: Data, sent: Result<&1, &1, H2.H2Msg, Unit>, incoming: IO(MetaRead<A>)) -> IO(ResponseOutcome(A)):
  match sent:
    case Fail{_}: IO.pure(ResponseOutcome(A), Fail{CallError{GStatus{14, "connection closed"}, ResponseMeta.empty()}})
    case Done{_}:
      IO.bind(MetaRead<A>, ResponseOutcome(A), incoming,
        e => single_meta(~A, e, GStatus{13, "expected one response message"}))

def unary_call_framed(~A: Data, ~decode: List<&2, U32> -> Maybe<&2, A>, +conn: Chan(H2.H2Msg),
  path: String, wire_bytes: List<&2, U32>, +ms: U32, +max_recv: U32) -> IO(Outcome(A)):
  do IO<Outcome(A)>:
    +events : Chan(H2.SEv) <- Chan.new(H2.SEv, 256)
    +slot : Chan(U32) <- Chan.new(U32, 1)
    +cancelled : Chan(Unit) <- Chan.new(Unit, 1)
    start : (U32 -> IO(Outcome(A))) = sid => IO.bind(Result<&1, &1, H2.H2Msg, Unit>, Outcome(A),
      Chan.send(H2.H2Msg, conn, H2.MSend{sid, Wire.CData{wire_bytes, True{}}}),
      sent => unary_sent(~A, sent, read(~A, ~decode, ready(Source{events, True{}, Nil{}, Some{Identity{}}, max_recv}),
        GStatus{13, "invalid protobuf response"})))
    action : IO(Outcome(A)) = IO.bind(Result<&1, &1, H2.H2Msg, Unit>, Outcome(A),
      Chan.send(H2.H2Msg, conn, H2.MOpen{Grpc.call_headers(path, ms), False{}, events}),
      ok => opening(~A, start, conn, events, slot, cancelled, ok))
    timed(~A, ms, action, slot, cancelled, conn, events)

def unary_call_checked(~A: Data, ~decode: List<&2, U32> -> Maybe<&2, A>, conn: Chan(H2.H2Msg),
  path: String, framed: Result<&2, &2, GStatus, List<&2, U32>>, ms: U32, max_recv: U32) -> IO(Outcome(A)):
  match framed:
    case Fail{st}: IO.pure(Outcome(A), Fail{st})
    case Done{wire_bytes}: unary_call_framed(~A, ~decode, conn, path, wire_bytes, ms, max_recv)

def unary_call(~A: Data, ~decode: List<&2, U32> -> Maybe<&2, A>, conn: Chan(H2.H2Msg),
  path: String, bytes: List<&2, U32>, ms: U32) -> IO(Outcome(A)):
  +def_max = Grpc.default_max_message_bytes()
  do IO<Outcome(A)>:
    framed : Result<&2, &2, GStatus, List<&2, U32>> <- encode_wire_frame(bytes, def_max, Identity{})
    unary_call_checked(~A, ~decode, conn, path, framed, ms, def_max)

def unary_call_open(~A: Data, ~decode: List<&2, U32> -> Maybe<&2, A>, +conn: Chan(H2.H2Msg),
  headers: List<&2, Hp.Header>, wire_bytes: List<&2, U32>, +ms: U32, +max_recv: U32) -> IO(ResponseOutcome(A)):
  do IO<ResponseOutcome(A)>:
    +events : Chan(H2.SEv) <- Chan.new(H2.SEv, 256)
    +slot : Chan(U32) <- Chan.new(U32, 1)
    +cancelled : Chan(Unit) <- Chan.new(Unit, 1)
    start : (U32 -> IO(ResponseOutcome(A))) = sid => IO.bind(Result<&1, &1, H2.H2Msg, Unit>, ResponseOutcome(A),
      Chan.send(H2.H2Msg, conn, H2.MSend{sid, Wire.CData{wire_bytes, True{}}}),
      sent => unary_sent_meta(~A, sent, read_meta(~A, ~decode, ready(Source{events, True{}, Nil{}, Some{Identity{}}, max_recv}),
        GStatus{13, "invalid protobuf response"})))
    action : IO(ResponseOutcome(A)) = IO.bind(Result<&1, &1, H2.H2Msg, Unit>, ResponseOutcome(A),
      Chan.send(H2.H2Msg, conn, H2.MOpen{headers, False{}, events}),
      ok => opening_meta(~A, start, conn, events, slot, cancelled, ok))
    timed_meta(~A, ms, action, slot, cancelled, conn, events)

def client_unary(~A: Data, ~decode: List<&2, U32> -> Maybe<&2, A>, conn: Chan(H2.H2Msg),
  path: String, request: Maybe<&2, List<&2, U32>>, ms: U32) -> IO(Result<&2, &2, GStatus, A>):
  match request:
    case None{}: IO.pure(Result<&2, &2, GStatus, A>, Fail{GStatus{Grpc.invalid_argument(), "invalid protobuf request"}})
    case Some{bytes}: unary_call(~A, ~decode, conn, path, bytes, ms)

def client_unary_framed(~A: Data, ~decode: List<&2, U32> -> Maybe<&2, A>, conn: Chan(H2.H2Msg),
  headers: List<&2, Hp.Header>, framed: Result<&2, &2, GStatus, List<&2, U32>>, ms: U32, max_recv: U32) -> IO(ResponseOutcome(A)):
  match framed:
    case Fail{st}: IO.pure(ResponseOutcome(A), Fail{CallError{st, ResponseMeta.empty()}})
    case Done{wire_bytes}: unary_call_open(~A, ~decode, conn, headers, wire_bytes, ms, max_recv)

def client_unary_built(~A: Data, ~decode: List<&2, U32> -> Maybe<&2, A>, conn: Chan(H2.H2Msg),
  built: Result<&2, &2, GStatus, List<&2, Hp.Header>>, bytes: List<&2, U32>,
  ms: U32, max_recv: U32, max_send: U32, comp: Compression) -> IO(ResponseOutcome(A)):
  match built:
    case Fail{st}: IO.pure(ResponseOutcome(A), Fail{CallError{st, ResponseMeta.empty()}})
    case Done{headers}:
      do IO<ResponseOutcome(A)>:
        framed : Result<&2, &2, GStatus, List<&2, U32>> <- encode_wire_frame(bytes, max_send, comp)
        client_unary_framed(~A, ~decode, conn, headers, framed, ms, max_recv)

def client_unary_with_norm(~A: Data, ~decode: List<&2, U32> -> Maybe<&2, A>, conn: Chan(H2.H2Msg),
  path: String, bytes: List<&2, U32>, nopts: NormalizedOpts) -> IO(ResponseOutcome(A)):
  match nopts:
    case NormalizedOpts{auth, md, +ms, +max_recv, +max_send, +comp}:
      client_unary_built(~A, ~decode, conn,
        build_call_headers_norm(path, NormalizedOpts{auth, md, ms, max_recv, max_send, comp}),
        bytes, ms, max_recv, max_send, comp)

def client_unary_with_options(~A: Data, ~decode: List<&2, U32> -> Maybe<&2, A>, conn: Chan(H2.H2Msg),
  path: String, request: Maybe<&2, List<&2, U32>>, opts: CallOptions) -> IO(ResponseOutcome(A)):
  match request:
    case None{}:
      IO.pure(ResponseOutcome(A), Fail{CallError{GStatus{Grpc.invalid_argument(), "invalid protobuf request"}, ResponseMeta.empty()}})
    case Some{bytes}:
      client_unary_with_norm(~A, ~decode, conn, path, bytes, normalize_opts(opts))

# Server call dispatch, deadlines, and managed serving (h2c + h2s + GOAWAY shutdown)
# ----------------------------------------------------------------------------------

type Call is Data:
  Call{path: String, context: Context, input: Cursor, sink: GSink}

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
    case Some{s}: deadline_ms(Grpc.timeout(s))

def deadline_finish(+sid: U32, +conn: Chan(H2.H2Msg), started: Bool, ended: Bool, timed_out: Maybe<&1, Bool>) -> IO(Unit):
  match ended timed_out:
    case False{} Some{True{}}:
      Grpc.finish(GSink{sid, conn, started, Grpc.default_max_message_bytes(), Identity{}},
        GStatus{Grpc.deadline_exceeded(), "deadline exceeded"})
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

def run_call(deadline: Deadline, dispatch: Call -> IO(Unit), hs: List<&2, Hp.Header>,
  path: String, input: Cursor, +sid: U32, +conn: Chan(H2.H2Msg), max_send: U32, resp_comp: Compression) -> IO(Unit):
  match deadline:
    case Expired{}:
      Grpc.finish(GSink{sid, conn, False{}, max_send, resp_comp}, GStatus{Grpc.deadline_exceeded(), "deadline exceeded"})
    case NoDeadline{}:
      dispatch(Call{path, Context{hs, 0}, input, GSink{sid, conn, False{}, max_send, resp_comp}})
    case Limit{+delay}:
      do IO<Unit>:
        +proxy : Chan(H2.H2Msg) <- Chan.new(H2.H2Msg, 64)
        +done_ch : Chan(Bool) <- Chan.new(Bool, 1)
        fwd : Chan(Unit) <- IO.fork(Unit, start_deadline_proxy(sid, proxy, conn, done_ch))
        r : Maybe<&1, Unit> <- IO.within(Unit, delay,
          dispatch(Call{path, Context{hs, delay}, input, GSink{sid, proxy, False{}, max_send, resp_comp}}))
        sent : Result<&1, &1, Bool, Unit> <- Chan.send(Bool, done_ch, is_timed_out(r))
        Chan.close(H2.H2Msg, proxy)
        IO.join(Unit, fwd)

def start_call_enc(dispatch: Call -> IO(Unit), +hs: List<&2, Hp.Header>, ended: Bool, +events: Chan(H2.SEv),
  +sid: U32, +conn: Chan(H2.H2Msg), req_enc: Maybe<&2, Compression>, opts: ServeOptions) -> IO(Unit):
  match req_enc opts:
    case None{} _:
      Grpc.finish(GSink{sid, conn, False{}, Grpc.default_max_message_bytes(), Identity{}},
        GStatus{Grpc.unimplemented(), "unsupported grpc-encoding"})
    case Some{enc} ServeOptions{mr, ms, desired_comp, _}:
      +max_recv = effective_limit(mr)
      +max_send = effective_limit(ms)
      resp_comp = negotiate_compression(desired_comp, hs)
      deadline = parse_deadline(Grpc.hdr(hs, "grpc-timeout"))
      path = Maybe.default(&2, String, Grpc.hdr(hs, ":path"), "")
      input : Cursor = ready(after_data(events, False{}, Nil{}, Some{enc}, max_recv, ended))
      run_call(deadline, dispatch, hs, path, input, sid, conn, max_send, resp_comp)

def start_call(dispatch: Call -> IO(Unit), +hs: List<&2, Hp.Header>, ended: Bool, +events: Chan(H2.SEv),
  +sid: U32, +conn: Chan(H2.H2Msg), valid: Bool, opts: ServeOptions) -> IO(Unit):
  match valid:
    case False{}: Grpc.put(conn, sid, Wire.CHead{[Hp.Header{":status", "415"}], True{}})
    case True{}: start_call_enc(dispatch, hs, ended, events, sid, conn, parse_grpc_encoding(hs), opts)

def accepted(dispatch: Call -> IO(Unit), e: Maybe<&1, H2.SEv>, +events: Chan(H2.SEv),
  sid: U32, conn: Chan(H2.H2Msg), opts: ServeOptions) -> IO(Unit):
  match e:
    case Some{H2.SGot{Wire.EvHeaders{_, +hs, ended}}}:
      start_call(dispatch, hs, ended, events, sid, conn, Grpc.is_call(hs), opts)
    case _: IO.pure(Unit, Unit{})

def attend_with(dispatch: Call -> IO(Unit), req: H2.H2Req, opts: ServeOptions) -> IO(Unit):
  match req:
    case H2.H2Req{sid, +events, conn}:
      do IO<Unit>:
        e : Maybe<&1, H2.SEv> <- Chan.recv(H2.SEv, events)
        accepted(dispatch, e, events, sid, conn, opts)
        Chan.close(H2.SEv, events)

def attend(dispatch: Call -> IO(Unit), req: H2.H2Req) -> IO(Unit):
  attend_with(dispatch, req, ServeOptions.default())

def intake(~dispatch: Call -> IO(Unit), fuel: Nat, req: Maybe<&1, H2.H2Req>,
  +requests: Chan(H2.H2Req), +opts: ServeOptions) -> IO(Unit):
  match fuel req:
    case 0n _: IO.pure(Unit, Unit{})
    case _ None{}: IO.pure(Unit, Unit{})
    case 1n+f Some{r}:
      do IO<Unit>:
        IO.spawn(Unit, attend_with(dispatch, r, opts))
        next : Maybe<&1, H2.H2Req> <- Chan.recv(H2.H2Req, requests)
        intake(~dispatch, f, next, requests, opts)

def serve_cfg(tls: Bool, opts: ServeOptions) -> Wire.H2Cfg:
  match opts:
    case ServeOptions{_, _, _, +mcs}:
      base = Bool.pick(Wire.H2Cfg, tls, Wire.H2.cfg_tls(True{}), Wire.H2.cfg(True{}))
      Wire.H2.cfg_with_max_streams(base, Bool.pick(U32, U32.is_zero(mcs), 100, mcs))

def serve(~dispatch: Call -> IO(Unit), listener: Listener) -> IO(Unit):
  do IO<Unit>:
    +requests : Chan(H2.H2Req) <- Chan.new(H2.H2Req, 256)
    IO.spawn(Unit, IO.bind(Maybe<&1, H2.H2Req>, Unit, Chan.recv(H2.H2Req, requests),
      r => intake(~dispatch, H2.H2io.fuel(), r, requests, ServeOptions.default())))
    H2.H2io.serve(listener, requests)

def serve_with_options(~dispatch: Call -> IO(Unit), listener: Listener, +opts: ServeOptions) -> IO(ServerHandle):
  do IO<ServerHandle>:
    +requests : Chan(H2.H2Req) <- Chan.new(H2.H2Req, 256)
    IO.spawn(Unit, IO.bind(Maybe<&1, H2.H2Req>, Unit, Chan.recv(H2.H2Req, requests),
      r => intake(~dispatch, H2.H2io.fuel(), r, requests, opts)))
    ctrl : H2.ServerCtrl <- H2.H2io.serve_managed(listener, serve_cfg(False{}, opts), requests)
    return ServerHandle{ctrl, requests}

def serve_tls(~dispatch: Call -> IO(Unit), listener: Listener, tls: TlsServerConfig, +opts: ServeOptions) -> IO(ServerHandle):
  match tls:
    case TlsServerConfig{cert, key, ca, req_client}:
      do IO<ServerHandle>:
        +requests : Chan(H2.H2Req) <- Chan.new(H2.H2Req, 256)
        IO.spawn(Unit, IO.bind(Maybe<&1, H2.H2Req>, Unit, Chan.recv(H2.H2Req, requests),
          r => intake(~dispatch, H2.H2io.fuel(), r, requests, opts)))
        spec : H2.TlsServerSpec = H2.TlsServerSpec{cert, key, ca, req_client}
        ctrl : H2.ServerCtrl <- H2.H2io.serve_tls_managed(listener, spec, serve_cfg(True{}, opts), requests)
        return ServerHandle{ctrl, requests}

def ServerHandle.shutdown(handle: ServerHandle, drain_timeout_ms: U32) -> IO(Unit):
  match handle:
    case ServerHandle{ctrl, reqs}:
      do IO<Unit>:
        H2.H2io.shutdown_server(ctrl, drain_timeout_ms)
        Chan.close(H2.H2Req, reqs)

# High-level client connection (h2c / Unix / h2s), PING keepalive, and reconnect helpers
# --------------------------------------------------------------------------------------

def connected_h2c(res: Result<&1, &1, U32 & String, Socket>) -> IO(Result<&2, &2, GStatus, Chan(H2.H2Msg)>):
  match res:
    case Fail{(_, why)}: IO.pure(Result<&2, &2, GStatus, Chan(H2.H2Msg)>, Fail{GStatus{Grpc.unavailable(), why}})
    case Done{sock}:
      do IO<Result<&2, &2, GStatus, Chan(H2.H2Msg)>>:
        conn : Chan(H2.H2Msg) <- H2.H2io.client(sock)
        return Done{conn}

def connect_h2c(host: String, port: U32, timeout_ms: U32) -> IO(Result<&2, &2, GStatus, Chan(H2.H2Msg)>):
  do IO<Result<&2, &2, GStatus, Chan(H2.H2Msg)>>:
    r : Result<&1, &1, U32 & String, Socket> <- Tr.Transport.tcp_connect(host, port, timeout_ms)
    connected_h2c(r)

def connect_unix(path: String) -> IO(Result<&2, &2, GStatus, Chan(H2.H2Msg)>):
  do IO<Result<&2, &2, GStatus, Chan(H2.H2Msg)>>:
    r : Result<&1, &1, U32 & String, Socket> <- Tr.Transport.unix_connect(path)
    connected_h2c(r)

def connected_tls_alpn(ok_h2: Bool, +tid: U32, alpn: String) -> IO(Result<&2, &2, GStatus, Chan(H2.H2Msg)>):
  match ok_h2:
    case False{}:
      do IO<Result<&2, &2, GStatus, Chan(H2.H2Msg)>>:
        Tr.Transport.tls_shutdown(tid)
        Tr.Transport.tls_release(tid)
        return Fail{GStatus{Grpc.unavailable(), "TLS ALPN did not negotiate h2 (got " ++ String.quote(alpn) ++ ")"}}
    case True{}:
      do IO<Result<&2, &2, GStatus, Chan(H2.H2Msg)>>:
        conn : Chan(H2.H2Msg) <- H2.H2io.client_tls(tid)
        return Done{conn}

def connected_tls_hs(res: Result<&1, &1, U32 & String, U32 & String>) -> IO(Result<&2, &2, GStatus, Chan(H2.H2Msg)>):
  match res:
    case Fail{(_, why)}: IO.pure(Result<&2, &2, GStatus, Chan(H2.H2Msg)>, Fail{GStatus{Grpc.unavailable(), why}})
    case Done{(tid, +alpn)}: connected_tls_alpn(String.eq(alpn, "h2"), tid, alpn)

def connect_h2s_tcp(res: Result<&1, &1, U32 & String, Socket>, tls: TlsClientConfig, timeout_ms: U32) ->
  IO(Result<&2, &2, GStatus, Chan(H2.H2Msg)>):
  match res tls:
    case Fail{(_, why)} _: IO.pure(Result<&2, &2, GStatus, Chan(H2.H2Msg)>, Fail{GStatus{Grpc.unavailable(), why}})
    case Done{sock} TlsClientConfig{sni, ca, cert, key}:
      do IO<Result<&2, &2, GStatus, Chan(H2.H2Msg)>>:
        hs : Result<&1, &1, U32 & String, U32 & String> <-
          Tr.Transport.tls_connect(sock, sni, ca, cert, key, "h2", timeout_ms)
        connected_tls_hs(hs)

def connect_h2s(host: String, port: U32, tls: TlsClientConfig, +timeout_ms: U32) -> IO(Result<&2, &2, GStatus, Chan(H2.H2Msg)>):
  do IO<Result<&2, &2, GStatus, Chan(H2.H2Msg)>>:
    r : Result<&1, &1, U32 & String, Socket> <- Tr.Transport.tcp_connect(host, port, timeout_ms)
    connect_h2s_tcp(r, tls, timeout_ms)

def close(conn: Chan(H2.H2Msg)) -> IO(Unit):
  H2.H2io.close(conn)

def ping_result(r: Result<&2, &2, String, U32>) -> Result<&2, &2, GStatus, U32>:
  match r:
    case Done{ms}: Done{ms}
    case Fail{why}: Fail{GStatus{Grpc.unavailable(), why}}

def ping(conn: Chan(H2.H2Msg), timeout_ms: U32) -> IO(Result<&2, &2, GStatus, U32>):
  do IO<Result<&2, &2, GStatus, U32>>:
    r : Result<&2, &2, String, U32> <- H2.H2io.ping(conn, timeout_ms)
    return ping_result(r)

type KeepaliveStep is Type:
  KWait{polled: Poll<&1, &1, Maybe<&1, Unit>, Unit>}
  KPinged{res: Result<&2, &2, GStatus, U32>}

def keepalive_loop(outer: Nat, fuel: Nat, step: KeepaliveStep, +conn: Chan(H2.H2Msg),
  +interval_ms: U32, +timeout_ms: U32, +stop: Chan(Unit)) -> IO(Unit):
  match outer fuel step:
    case 0n 0n _: IO.pure(Unit, Unit{})
    case 1n+o 0n st: keepalive_loop(o, H2.H2io.fuel(), st, conn, interval_ms, timeout_ms, stop)
    case _ 1n+_ KWait{Ready{_}}: IO.pure(Unit, Unit{})
    case o 1n+f KWait{Wait{_}}:
      do IO<Unit>:
        res : Result<&2, &2, GStatus, U32> <- ping(conn, timeout_ms)
        keepalive_loop(o, f, KPinged{res}, conn, interval_ms, timeout_ms, stop)
    case _ 1n+_ KPinged{Fail{_}}: close(conn)
    case o 1n+f KPinged{Done{_}}:
      do IO<Unit>:
        polled : Poll<&1, &1, Maybe<&1, Unit>, Unit> <- Chan.try_recv(Unit, stop, interval_ms)
        keepalive_loop(o, f, KWait{polled}, conn, interval_ms, timeout_ms, stop)

def keepalive_start(+conn: Chan(H2.H2Msg), +interval_ms: U32, +timeout_ms: U32, +stop: Chan(Unit)) -> IO(Unit):
  do IO<Unit>:
    polled : Poll<&1, &1, Maybe<&1, Unit>, Unit> <- Chan.try_recv(Unit, stop, interval_ms)
    keepalive_loop(H2.H2io.fuel(), H2.H2io.fuel(), KWait{polled}, conn, interval_ms, timeout_ms, stop)

# Spawns a background HTTP/2 PING keepalive monitor; closes conn if a ping fails or times out.
# Close the returned Chan(Unit) to stop the keepalive monitor cleanly.
def keepalive(+conn: Chan(H2.H2Msg), +interval_ms: U32, +timeout_ms: U32) -> IO(Chan(Unit)):
  do IO<Chan(Unit)>:
    +stop : Chan(Unit) <- Chan.new(Unit, 1)
    +iv : U32 = Bool.pick(U32, U32.is_zero(interval_ms), 10000, interval_ms)
    +to : U32 = Bool.pick(U32, U32.is_zero(timeout_ms), 5000, timeout_ms)
    IO.spawn(Unit, keepalive_start(conn, iv, to, stop))
    return stop

def next_backoff(+cur: U32) -> U32:
  U32.min(U32.mul(Bool.pick(U32, U32.is_zero(cur), 10, cur), 2), 5000)

def reconnect_step(~A: Data, ~connect: A -> IO(Result<&2, &2, GStatus, Chan(H2.H2Msg)>),
  +target: A, rem: Nat, +backoff: U32, last: Result<&2, &2, GStatus, Chan(H2.H2Msg)>) ->
  IO(Result<&2, &2, GStatus, Chan(H2.H2Msg)>):
  match rem last:
    case _ Done{conn}: IO.pure(Result<&2, &2, GStatus, Chan(H2.H2Msg)>, Done{conn})
    case 0n Fail{st}: IO.pure(Result<&2, &2, GStatus, Chan(H2.H2Msg)>, Fail{st})
    case 1n+more Fail{_}:
      do IO<Result<&2, &2, GStatus, Chan(H2.H2Msg)>>:
        IO.sleep(backoff)
        attempt : Result<&2, &2, GStatus, Chan(H2.H2Msg)> <- connect(target)
        reconnect_step(~A, ~connect, target, more, next_backoff(backoff), attempt)

def reconnect(~A: Data, ~connect: A -> IO(Result<&2, &2, GStatus, Chan(H2.H2Msg)>),
  +target: A, +max_attempts: U32, +initial_backoff_ms: U32) -> IO(Result<&2, &2, GStatus, Chan(H2.H2Msg)>):
  +tries = Bool.pick(U32, U32.is_zero(max_attempts), 1, max_attempts)
  +wait0 = Bool.pick(U32, U32.is_zero(initial_backoff_ms), 25, initial_backoff_ms)
  do IO<Result<&2, &2, GStatus, Chan(H2.H2Msg)>>:
    first : Result<&2, &2, GStatus, Chan(H2.H2Msg)> <- connect(target)
    reconnect_step(~A, ~connect, target, U32.to_nat(U32.sub(tries, 1)), wait0, first)

type H2cTarget is Data:
  H2cTarget{host: String, port: U32, timeout_ms: U32}

type H2sTarget is Data:
  H2sTarget{host: String, port: U32, tls: TlsClientConfig, timeout_ms: U32}

def connect_h2c_target(t: H2cTarget) -> IO(Result<&2, &2, GStatus, Chan(H2.H2Msg)>):
  match t:
    case H2cTarget{host, port, ms}: connect_h2c(host, port, ms)

def connect_h2s_target(t: H2sTarget) -> IO(Result<&2, &2, GStatus, Chan(H2.H2Msg)>):
  match t:
    case H2sTarget{host, port, tls, ms}: connect_h2s(host, port, tls, ms)

def reconnect_unix(path: String, max_attempts: U32, initial_backoff_ms: U32) -> IO(Result<&2, &2, GStatus, Chan(H2.H2Msg)>):
  reconnect(~String, ~connect_unix, path, max_attempts, initial_backoff_ms)

def reconnect_h2c(host: String, port: U32, timeout_ms: U32, max_attempts: U32, initial_backoff_ms: U32) ->
  IO(Result<&2, &2, GStatus, Chan(H2.H2Msg)>):
  reconnect(~H2cTarget, ~connect_h2c_target, H2cTarget{host, port, timeout_ms}, max_attempts, initial_backoff_ms)

def reconnect_h2s(host: String, port: U32, tls: TlsClientConfig, timeout_ms: U32, max_attempts: U32, initial_backoff_ms: U32) ->
  IO(Result<&2, &2, GStatus, Chan(H2.H2Msg)>):
  reconnect(~H2sTarget, ~connect_h2s_target, H2sTarget{host, port, tls, timeout_ms}, max_attempts, initial_backoff_ms)

# Generated service stub helpers
# ------------------------------

def unary_result(~A: Data, ~encode: A -> Maybe<&2, List<&2, U32>>, answer: Outcome(A), k: GSink) -> IO(Unit):
  Grpc.reply(k, Result.bind(&2, &2, GStatus, A, List<&2, U32>, answer, x => encoded(encode(x))))

def unary_result_meta(~A: Data, ~encode: A -> Maybe<&2, List<&2, U32>>, reply: ServerReply<A>, k: GSink) -> IO(Unit):
  match reply:
    case ServerReply{answer, ResponseMeta{headers, trailers}}:
      reply_with_meta(k, headers, Result.bind(&2, &2, GStatus, A, List<&2, U32>, answer, x => encoded(encode(x))), trailers)

def apply_single(~A: Data, result: Outcome(A), handle: A -> IO(Unit), k: GSink) -> IO(Unit):
  match result:
    case Fail{st}: Grpc.finish(k, st)
    case Done{x}: handle(x)

def one_request(~A: Data, incoming: IO(Read<A>), handle: A -> IO(Unit), k: GSink) -> IO(Unit):
  do IO<Unit>:
    e : Read<A> <- incoming
    r : Outcome(A) <- single(~A, e, GStatus{3, "expected one request message"})
    apply_single(~A, r, handle, k)
