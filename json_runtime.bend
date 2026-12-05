# Pure Bend RFC 8259 JSON parser/serializer and canonical Proto3 JSON runtime.
import Base
import ./runtime.bend as R

# Core JSON AST. Numbers keep their validated RFC 8259 lexeme so 64-bit
# integers and IEEE 754 doubles never lose precision through F32.
type Json is Data:
  JNull{}
  JBool{value: Bool}
  JNum{raw: String}
  JStr{value: String}
  JArr{items: List<&2, Json>}
  JObj{entries: List<&2, JEntry>}

type JEntry is Data:
  JEntry{key: String, value: Json}

# ---------------------------------------------------------------------------
# Small character and string helpers
# ---------------------------------------------------------------------------

def is_ws(+c: U32) -> Bool:
  U32.is_eq(c, 32) || U32.is_eq(c, 9) || U32.is_eq(c, 10) || U32.is_eq(c, 13)

def is_digit(+c: U32) -> Bool:
  U32.is_ge(c, 48) && U32.is_le(c, 57)

def is_nonzero_digit(+c: U32) -> Bool:
  U32.is_ge(c, 49) && U32.is_le(c, 57)

def is_upper(+c: U32) -> Bool:
  U32.is_ge(c, 65) && U32.is_le(c, 90)

def is_lower(+c: U32) -> Bool:
  U32.is_ge(c, 97) && U32.is_le(c, 122)

def hex_val_go(+c: U32, dig: Bool, up: Bool, low: Bool) -> U32:
  match dig up low:
    case True{} _ _: U32.sub(c, 48)
    case _ True{} _: U32.sub(c, 55)
    case _ _ True{}: U32.sub(c, 87)
    case _ _ _: 16

def hex_val(+c: U32) -> U32:
  hex_val_go(c, is_digit(c), U32.is_ge(c, 65) && U32.is_le(c, 70), U32.is_ge(c, 97) && U32.is_le(c, 102))

def hex_nibble(+n: U32) -> Char:
  Chr{Bool.pick(U32, U32.is_lt(n, 10), U32.add(48, n), U32.add(87, n))}

def push_str(s: String, acc: String) -> String:
  String.reverse.go(s, acc)

def str_len_u32_go(s: String, acc: U32) -> U32:
  match s:
    case SNil{}: acc
    case SCon{_, t}: str_len_u32_go(t, U32.add(acc, 1))

def str_len_u32(s: String) -> U32:
  str_len_u32_go(s, 0)

def repeat_char_go(fuel: Nat, done: Bool, n: U32, +c: Char, acc: String) -> String:
  match fuel done:
    case 0n _: acc
    case _ True{}: acc
    case 1n+p False{}:
      +next = U32.sub(n, 1)
      repeat_char_go(p, U32.is_zero(next), next, c, SCon{c, acc})

def repeat_char(fuel: Nat, +n: U32, c: Char, acc: String) -> String:
  repeat_char_go(fuel, U32.is_zero(n), n, c, acc)

def pad_zero(n: U32, +width: U32) -> String:
  +s = U32.show(n)
  +len = str_len_u32(s)
  pad = Bool.pick(U32, U32.is_lt(len, width), U32.sub(width, len), 0)
  String.reverse(push_str(s, repeat_char(16n, pad, '0', "")))

def is_zero_w64(w: R.Word64) -> Bool:
  R.Word64{hi, lo} = w
  U32.is_zero(hi) && U32.is_zero(lo)

def is_zero_f32(f: F32) -> Bool:
  U32.is_zero(F32.bits(f))

# ---------------------------------------------------------------------------
# RFC 8259 JSON Serializer
# ---------------------------------------------------------------------------

def escape_ctrl(+c: U32, acc: String) -> String:
  hi = hex_nibble(U32.and(U32.shrn(c, 4n), 15))
  lo = hex_nibble(U32.and(c, 15))
  SCon{lo, SCon{hi, push_str("\\u00", acc)}}

def escape_other(is_ctrl: Bool, c: U32, acc: String) -> String:
  match is_ctrl:
    case True{}: escape_ctrl(c, acc)
    case False{}: SCon{Chr{c}, acc}

def escape_char(+c: U32, acc: String) -> String:
  match c:
    case 34: push_str("\\\"", acc)
    case 92: push_str("\\\\", acc)
    case 8: push_str("\\b", acc)
    case 12: push_str("\\f", acc)
    case 10: push_str("\\n", acc)
    case 13: push_str("\\r", acc)
    case 9: push_str("\\t", acc)
    case n: escape_other(U32.is_lt(n, 32), n, acc)

def escape_str_go(s: String, acc: String) -> String:
  match s:
    case SNil{}: SCon{'"', acc}
    case SCon{Chr{c}, t}: escape_str_go(t, escape_char(c, acc))

def push_json_str(s: String, acc: String) -> String:
  escape_str_go(s, SCon{'"', acc})

type StrItem is Data:
  StrJson{j: Json}
  StrRaw{text: String}
  StrKey{key: String}

def arr_items_go(xs: List<&2, Json>, first: Bool, acc: List<&2, StrItem>) -> List<&2, StrItem>:
  match xs first:
    case Nil{} _: List.reverse(&2, StrItem, acc)
    case Con{h, t} True{}: arr_items_go(t, False{}, Con{StrJson{h}, acc})
    case Con{h, t} False{}: arr_items_go(t, False{}, Con{StrJson{h}, Con{StrRaw{","}, acc}})

def obj_items_go(xs: List<&2, JEntry>, first: Bool, acc: List<&2, StrItem>) -> List<&2, StrItem>:
  match xs first:
    case Nil{} _: List.reverse(&2, StrItem, acc)
    case Con{JEntry{k, v}, t} True{}: obj_items_go(t, False{}, Con{StrJson{v}, Con{StrKey{k}, acc}})
    case Con{JEntry{k, v}, t} False{}: obj_items_go(t, False{}, Con{StrJson{v}, Con{StrKey{k}, Con{StrRaw{","}, acc}}})

def stringify_go(+depth: Nat, xs: List<&2, StrItem>, acc: String) -> String:
  match depth xs:
    case _ Nil{}: acc
    case _ Con{StrRaw{s}, t}: stringify_go(depth, t, push_str(s, acc))
    case _ Con{StrKey{k}, t}: stringify_go(depth, t, SCon{':', push_json_str(k, acc)})
    case 1n+p Con{StrJson{JArr{items}}, t}:
      stringify_go(depth, t, SCon{']', stringify_go(p, arr_items_go(items, True{}, Nil{}), SCon{'[', acc})})
    case 1n+p Con{StrJson{JObj{entries}}, t}:
      stringify_go(depth, t, SCon{'}', stringify_go(p, obj_items_go(entries, True{}, Nil{}), SCon{'{', acc})})
    case 0n Con{StrJson{JArr{_}}, t}: stringify_go(0n, t, push_str("null", acc))
    case 0n Con{StrJson{JObj{_}}, t}: stringify_go(0n, t, push_str("null", acc))
    case _ Con{StrJson{JNull{}}, t}: stringify_go(depth, t, push_str("null", acc))
    case _ Con{StrJson{JBool{True{}}}, t}: stringify_go(depth, t, push_str("true", acc))
    case _ Con{StrJson{JBool{False{}}}, t}: stringify_go(depth, t, push_str("false", acc))
    case _ Con{StrJson{JNum{raw}}, t}: stringify_go(depth, t, push_str(raw, acc))
    case _ Con{StrJson{JStr{s}}, t}: stringify_go(depth, t, push_json_str(s, acc))

def stringify(j: Json) -> String:
  String.reverse(stringify_go(256n, [StrJson{j}], ""))

# ---------------------------------------------------------------------------
# RFC 8259 JSON Lexer (pure, structurally recursive on input String)
# ---------------------------------------------------------------------------

type Tok is Data:
  TLBrace{}
  TRBrace{}
  TLBrack{}
  TRBrack{}
  TColon{}
  TComma{}
  TNull{}
  TBool{value: Bool}
  TNum{raw: String}
  TStr{value: String}

type NumPhase is Data:
  NumAfterMinus{}
  NumZero{}
  NumInt{}
  NumDot{}
  NumFrac{}
  NumExpSign{}
  NumExpNeed{}
  NumExp{}

type LexAcc is Data:
  LexAcc{state: LexState, toks: List<&2, Tok>}

type LexState is Data:
  LexIdle{}
  LexStr{acc: String}
  LexEsc{acc: String}
  LexU{acc: String, count: U32, code: U32}
  LexSurrSlash{acc: String, hi: U32}
  LexSurrU{acc: String, hi: U32}
  LexSurrHex{acc: String, hi: U32, count: U32, lo: U32}
  LexNum{phase: NumPhase, acc: String}
  LexWord{acc: String}

def num_accepting(p: NumPhase) -> Bool:
  match p:
    case NumZero{}: True{}
    case NumInt{}: True{}
    case NumFrac{}: True{}
    case NumExp{}: True{}
    case _: False{}

def num_after_minus(is_zero: Bool, c: U32) -> Maybe<&2, NumPhase>:
  match is_zero:
    case True{}: Some{NumZero{}}
    case False{}: Bool.pick(Maybe<&2, NumPhase>, is_nonzero_digit(c), Some{NumInt{}}, None{})

def num_step(p: NumPhase, +c: U32) -> Maybe<&2, NumPhase>:
  match p:
    case NumAfterMinus{}: num_after_minus(U32.is_eq(c, 48), c)
    case NumZero{}:
      match c:
        case 46: Some{NumDot{}}
        case 101: Some{NumExpSign{}}
        case 69: Some{NumExpSign{}}
        case _: None{}
    case NumInt{}:
      match c:
        case 46: Some{NumDot{}}
        case 101: Some{NumExpSign{}}
        case 69: Some{NumExpSign{}}
        case n: Bool.pick(Maybe<&2, NumPhase>, is_digit(n), Some{NumInt{}}, None{})
    case NumDot{}:
      Bool.pick(Maybe<&2, NumPhase>, is_digit(c), Some{NumFrac{}}, None{})
    case NumFrac{}:
      match c:
        case 101: Some{NumExpSign{}}
        case 69: Some{NumExpSign{}}
        case n: Bool.pick(Maybe<&2, NumPhase>, is_digit(n), Some{NumFrac{}}, None{})
    case NumExpSign{}:
      match c:
        case 43: Some{NumExpNeed{}}
        case 45: Some{NumExpNeed{}}
        case n: Bool.pick(Maybe<&2, NumPhase>, is_digit(n), Some{NumExp{}}, None{})
    case NumExpNeed{}:
      Bool.pick(Maybe<&2, NumPhase>, is_digit(c), Some{NumExp{}}, None{})
    case NumExp{}:
      Bool.pick(Maybe<&2, NumPhase>, is_digit(c), Some{NumExp{}}, None{})

def match_word(s: String) -> Result<&2, &2, String, Tok>:
  match s:
    case "true": Done{TBool{True{}}}
    case "false": Done{TBool{False{}}}
    case "null": Done{TNull{}}
    case other: Fail{"Unexpected JSON token: " ++ other}

def finish_word(rev: String) -> Result<&2, &2, String, Tok>:
  match_word(String.reverse(rev))

def finish_num_go(ok: Bool, rev: String) -> Result<&2, &2, String, Tok>:
  match ok:
    case True{}: Done{TNum{String.reverse(rev)}}
    case False{}: Fail{"Invalid JSON number: " ++ String.reverse(rev)}

def finish_num(p: NumPhase, rev: String) -> Result<&2, &2, String, Tok>:
  finish_num_go(num_accepting(p), rev)

def lex_idle_other(is_nz: Bool, is_lo: Bool, n: U32, toks: List<&2, Tok>) -> Result<&2, &2, String, LexAcc>:
  match is_nz is_lo:
    case True{} _: Done{LexAcc{LexNum{NumInt{}, SCon{Chr{n}, SNil{}}}, toks}}
    case False{} True{}: Done{LexAcc{LexWord{SCon{Chr{n}, SNil{}}}, toks}}
    case False{} False{}: Fail{"Unexpected character in JSON"}

def lex_idle_char(+c: U32, toks: List<&2, Tok>) -> Result<&2, &2, String, LexAcc>:
  match c:
    case 32: Done{LexAcc{LexIdle{}, toks}}
    case 9: Done{LexAcc{LexIdle{}, toks}}
    case 10: Done{LexAcc{LexIdle{}, toks}}
    case 13: Done{LexAcc{LexIdle{}, toks}}
    case 123: Done{LexAcc{LexIdle{}, Con{TLBrace{}, toks}}}
    case 125: Done{LexAcc{LexIdle{}, Con{TRBrace{}, toks}}}
    case 91: Done{LexAcc{LexIdle{}, Con{TLBrack{}, toks}}}
    case 93: Done{LexAcc{LexIdle{}, Con{TRBrack{}, toks}}}
    case 58: Done{LexAcc{LexIdle{}, Con{TColon{}, toks}}}
    case 44: Done{LexAcc{LexIdle{}, Con{TComma{}, toks}}}
    case 34: Done{LexAcc{LexStr{""}, toks}}
    case 45: Done{LexAcc{LexNum{NumAfterMinus{}, "-"}, toks}}
    case 48: Done{LexAcc{LexNum{NumZero{}, "0"}, toks}}
    case n: lex_idle_other(is_nonzero_digit(n), is_lower(n), n, toks)

def is_delim(+c: U32) -> Bool:
  is_ws(c) || U32.is_eq(c, 44) || U32.is_eq(c, 125) || U32.is_eq(c, 93) || U32.is_eq(c, 58)

def lex_delim_tok(r: Result<&2, &2, String, Tok>, c: U32, toks: List<&2, Tok>) -> Result<&2, &2, String, LexAcc>:
  match r:
    case Fail{e}: Fail{e}
    case Done{tok}: lex_idle_char(c, Con{tok, toks})

def lex_num_delim(delim: Bool, p: NumPhase, acc: String, c: U32, toks: List<&2, Tok>) -> Result<&2, &2, String, LexAcc>:
  match delim:
    case True{}: lex_delim_tok(finish_num(p, acc), c, toks)
    case False{}: Fail{"Invalid character in JSON number"}

def lex_num_step(step: Maybe<&2, NumPhase>, p: NumPhase, acc: String, +c: U32, toks: List<&2, Tok>) -> Result<&2, &2, String, LexAcc>:
  match step:
    case Some{next}: Done{LexAcc{LexNum{next, SCon{Chr{c}, acc}}, toks}}
    case None{}: lex_num_delim(is_delim(c), p, acc, c, toks)

def lex_num_char(+p: NumPhase, acc: String, +c: U32, toks: List<&2, Tok>) -> Result<&2, &2, String, LexAcc>:
  lex_num_step(num_step(p, c), p, acc, c, toks)

def lex_word_go(is_lo: Bool, delim: Bool, acc: String, c: U32, toks: List<&2, Tok>) -> Result<&2, &2, String, LexAcc>:
  match is_lo delim:
    case True{} _: Done{LexAcc{LexWord{SCon{Chr{c}, acc}}, toks}}
    case False{} True{}: lex_delim_tok(finish_word(acc), c, toks)
    case False{} False{}: Fail{"Invalid character in JSON token"}

def lex_word_char(acc: String, +c: U32, toks: List<&2, Tok>) -> Result<&2, &2, String, LexAcc>:
  lex_word_go(is_lower(c), is_delim(c), acc, c, toks)

def lex_str_other(ctrl: Bool, acc: String, n: U32, toks: List<&2, Tok>) -> Result<&2, &2, String, LexAcc>:
  match ctrl:
    case True{}: Fail{"Unescaped control character in JSON string"}
    case False{}: Done{LexAcc{LexStr{SCon{Chr{n}, acc}}, toks}}

def lex_str_char(acc: String, +c: U32, toks: List<&2, Tok>) -> Result<&2, &2, String, LexAcc>:
  match c:
    case 34: Done{LexAcc{LexIdle{}, Con{TStr{String.reverse(acc)}, toks}}}
    case 92: Done{LexAcc{LexEsc{acc}, toks}}
    case n: lex_str_other(U32.is_lt(n, 32), acc, n, toks)

def lex_esc_char(acc: String, c: U32, toks: List<&2, Tok>) -> Result<&2, &2, String, LexAcc>:
  match c:
    case 34: Done{LexAcc{LexStr{SCon{'"', acc}}, toks}}
    case 92: Done{LexAcc{LexStr{SCon{'\\', acc}}, toks}}
    case 47: Done{LexAcc{LexStr{SCon{'/', acc}}, toks}}
    case 98: Done{LexAcc{LexStr{SCon{Chr{8}, acc}}, toks}}
    case 102: Done{LexAcc{LexStr{SCon{Chr{12}, acc}}, toks}}
    case 110: Done{LexAcc{LexStr{SCon{Chr{10}, acc}}, toks}}
    case 114: Done{LexAcc{LexStr{SCon{Chr{13}, acc}}, toks}}
    case 116: Done{LexAcc{LexStr{SCon{Chr{9}, acc}}, toks}}
    case 117: Done{LexAcc{LexU{acc, 0, 0}, toks}}
    case _: Fail{"Invalid escape sequence in JSON string"}

def lex_u_finish_go(is_hi: Bool, is_lo: Bool, acc: String, code: U32, toks: List<&2, Tok>) -> Result<&2, &2, String, LexAcc>:
  match is_hi is_lo:
    case True{} _: Done{LexAcc{LexSurrSlash{acc, code}, toks}}
    case False{} True{}: Fail{"Unpaired low UTF-16 surrogate in JSON string"}
    case False{} False{}: Done{LexAcc{LexStr{SCon{Chr{code}, acc}}, toks}}

def lex_u_finish(acc: String, +code: U32, toks: List<&2, Tok>) -> Result<&2, &2, String, LexAcc>:
  lex_u_finish_go(
    U32.is_ge(code, 55296) && U32.is_le(code, 56319),
    U32.is_ge(code, 56320) && U32.is_le(code, 57343),
    acc, code, toks)

def lex_u_step(bad: Bool, last: Bool, acc: String, count: U32, next_code: U32, toks: List<&2, Tok>) -> Result<&2, &2, String, LexAcc>:
  match bad last:
    case True{} _: Fail{"Invalid hex digit in \\u escape"}
    case False{} True{}: lex_u_finish(acc, next_code, toks)
    case False{} False{}: Done{LexAcc{LexU{acc, U32.add(count, 1), next_code}, toks}}

def lex_u_char(acc: String, +count: U32, code: U32, c: U32, toks: List<&2, Tok>) -> Result<&2, &2, String, LexAcc>:
  +hv = hex_val(c)
  lex_u_step(U32.is_ge(hv, 16), U32.is_eq(count, 3), acc, count, U32.or(U32.shln(code, 4n), hv), toks)

def lex_surr_finish_go(is_lo: Bool, acc: String, hi: U32, lo: U32, toks: List<&2, Tok>) -> Result<&2, &2, String, LexAcc>:
  match is_lo:
    case False{}: Fail{"Expected low UTF-16 surrogate after high surrogate"}
    case True{}:
      cp = U32.add(65536, U32.add(U32.shln(U32.sub(hi, 55296), 10n), U32.sub(lo, 56320)))
      Done{LexAcc{LexStr{SCon{Chr{cp}, acc}}, toks}}

def lex_surr_finish(acc: String, hi: U32, +lo: U32, toks: List<&2, Tok>) -> Result<&2, &2, String, LexAcc>:
  lex_surr_finish_go(U32.is_ge(lo, 56320) && U32.is_le(lo, 57343), acc, hi, lo, toks)

def lex_surr_step(bad: Bool, last: Bool, acc: String, hi: U32, count: U32, next_lo: U32, toks: List<&2, Tok>) -> Result<&2, &2, String, LexAcc>:
  match bad last:
    case True{} _: Fail{"Invalid hex digit in surrogate \\u escape"}
    case False{} True{}: lex_surr_finish(acc, hi, next_lo, toks)
    case False{} False{}: Done{LexAcc{LexSurrHex{acc, hi, U32.add(count, 1), next_lo}, toks}}

def lex_surr_hex(acc: String, hi: U32, +count: U32, lo: U32, c: U32, toks: List<&2, Tok>) -> Result<&2, &2, String, LexAcc>:
  +hv = hex_val(c)
  lex_surr_step(U32.is_ge(hv, 16), U32.is_eq(count, 3), acc, hi, count, U32.or(U32.shln(lo, 4n), hv), toks)

def lex_step(st: LexState, c: U32, toks: List<&2, Tok>) -> Result<&2, &2, String, LexAcc>:
  match st:
    case LexIdle{}: lex_idle_char(c, toks)
    case LexStr{acc}: lex_str_char(acc, c, toks)
    case LexEsc{acc}: lex_esc_char(acc, c, toks)
    case LexU{acc, count, code}: lex_u_char(acc, count, code, c, toks)
    case LexSurrSlash{acc, hi}:
      match c:
        case 92: Done{LexAcc{LexSurrU{acc, hi}, toks}}
        case _: Fail{"Unpaired high UTF-16 surrogate in JSON string"}
    case LexSurrU{acc, hi}:
      match c:
        case 117: Done{LexAcc{LexSurrHex{acc, hi, 0, 0}, toks}}
        case _: Fail{"Unpaired high UTF-16 surrogate in JSON string"}
    case LexSurrHex{acc, hi, count, lo}: lex_surr_hex(acc, hi, count, lo, c, toks)
    case LexNum{p, acc}: lex_num_char(p, acc, c, toks)
    case LexWord{acc}: lex_word_char(acc, c, toks)

def lex_eof(st: LexState, toks: List<&2, Tok>) -> Result<&2, &2, String, List<&2, Tok>>:
  match st:
    case LexIdle{}: Done{List.reverse(&2, Tok, toks)}
    case LexNum{p, acc}:
      do Result<&2, &2, String, List<&2, Tok>>:
        tok : Tok <- finish_num(p, acc)
        return List.reverse(&2, Tok, Con{tok, toks})
    case LexWord{acc}:
      do Result<&2, &2, String, List<&2, Tok>>:
        tok : Tok <- finish_word(acc)
        return List.reverse(&2, Tok, Con{tok, toks})
    case _: Fail{"Unterminated JSON string or escape"}

def lex_go(s: String, res: Result<&2, &2, String, LexAcc>) -> Result<&2, &2, String, List<&2, Tok>>:
  match s res:
    case _ Fail{e}: Fail{e}
    case SNil{} Done{LexAcc{st, toks}}: lex_eof(st, toks)
    case SCon{Chr{c}, rest} Done{LexAcc{st, toks}}: lex_go(rest, lex_step(st, c, toks))

def lex(s: String) -> Result<&2, &2, String, List<&2, Tok>>:
  lex_go(s, Done{LexAcc{LexIdle{}, Nil{}}})

# ---------------------------------------------------------------------------
# Explicit-stack JSON Parser (pure, structurally recursive on token list)
# ---------------------------------------------------------------------------

type Frame is Data:
  InArr{items_rev: List<&2, Json>}
  InObj{entries_rev: List<&2, JEntry>, key: String}

type PState is Data:
  ExpectVal{}
  ExpectArrFirst{}
  ExpectArrNext{}
  ExpectObjFirst{}
  ExpectObjKey{}
  ExpectObjColon{}
  ExpectObjNext{}
  ExpectDone{value: Json}

type Parser is Data:
  Parser{state: PState, stack: List<&2, Frame>, depth: U32}

def deliver(val: Json, stack: List<&2, Frame>, depth: U32) -> Result<&2, &2, String, Parser>:
  match stack:
    case Nil{}: Done{Parser{ExpectDone{val}, Nil{}, depth}}
    case Con{InArr{rev}, rest}:
      Done{Parser{ExpectArrNext{}, Con{InArr{Con{val, rev}}, rest}, depth}}
    case Con{InObj{rev, key}, rest}:
      Done{Parser{ExpectObjNext{}, Con{InObj{Con{JEntry{key, val}, rev}, ""}, rest}, depth}}

def open_container_go(too_deep: Bool, next_state: PState, frame: Frame, stack: List<&2, Frame>, depth: U32) -> Result<&2, &2, String, Parser>:
  match too_deep:
    case True{}: Fail{"JSON nesting exceeds maximum depth of 128"}
    case False{}: Done{Parser{next_state, Con{frame, stack}, U32.add(depth, 1)}}

def open_container(next_state: PState, frame: Frame, stack: List<&2, Frame>, +depth: U32) -> Result<&2, &2, String, Parser>:
  open_container_go(U32.is_ge(depth, 128), next_state, frame, stack, depth)

def parse_val_tok(tok: Tok, stack: List<&2, Frame>, depth: U32) -> Result<&2, &2, String, Parser>:
  match tok:
    case TNull{}: deliver(JNull{}, stack, depth)
    case TBool{b}: deliver(JBool{b}, stack, depth)
    case TNum{raw}: deliver(JNum{raw}, stack, depth)
    case TStr{s}: deliver(JStr{s}, stack, depth)
    case TLBrack{}: open_container(ExpectArrFirst{}, InArr{Nil{}}, stack, depth)
    case TLBrace{}: open_container(ExpectObjFirst{}, InObj{Nil{}, ""}, stack, depth)
    case _: Fail{"Expected JSON value"}

def close_arr(stack: List<&2, Frame>, depth: U32) -> Result<&2, &2, String, Parser>:
  match stack:
    case Con{InArr{rev}, rest}: deliver(JArr{List.reverse(&2, Json, rev)}, rest, U32.sub(depth, 1))
    case _: Fail{"Mismatched closing bracket in JSON"}

def close_obj(stack: List<&2, Frame>, depth: U32) -> Result<&2, &2, String, Parser>:
  match stack:
    case Con{InObj{rev, _}, rest}: deliver(JObj{List.reverse(&2, JEntry, rev)}, rest, U32.sub(depth, 1))
    case _: Fail{"Mismatched closing brace in JSON"}

def set_obj_key(key: String, stack: List<&2, Frame>, depth: U32) -> Result<&2, &2, String, Parser>:
  match stack:
    case Con{InObj{rev, _}, rest}: Done{Parser{ExpectObjColon{}, Con{InObj{rev, key}, rest}, depth}}
    case _: Fail{"Internal JSON object state error"}

def parse_step(p: Parser, tok: Tok) -> Result<&2, &2, String, Parser>:
  match p:
    case Parser{ExpectVal{}, stack, depth}: parse_val_tok(tok, stack, depth)
    case Parser{ExpectArrFirst{}, stack, depth}:
      match tok:
        case TRBrack{}: close_arr(stack, depth)
        case other: parse_val_tok(other, stack, depth)
    case Parser{ExpectArrNext{}, stack, depth}:
      match tok:
        case TComma{}: Done{Parser{ExpectVal{}, stack, depth}}
        case TRBrack{}: close_arr(stack, depth)
        case _: Fail{"Expected ',' or ']' in JSON array"}
    case Parser{ExpectObjFirst{}, stack, depth}:
      match tok:
        case TRBrace{}: close_obj(stack, depth)
        case TStr{k}: set_obj_key(k, stack, depth)
        case _: Fail{"Expected string key or '}' in JSON object"}
    case Parser{ExpectObjKey{}, stack, depth}:
      match tok:
        case TStr{k}: set_obj_key(k, stack, depth)
        case _: Fail{"Expected string key after ',' in JSON object"}
    case Parser{ExpectObjColon{}, stack, depth}:
      match tok:
        case TColon{}: Done{Parser{ExpectVal{}, stack, depth}}
        case _: Fail{"Expected ':' after JSON object key"}
    case Parser{ExpectObjNext{}, stack, depth}:
      match tok:
        case TComma{}: Done{Parser{ExpectObjKey{}, stack, depth}}
        case TRBrace{}: close_obj(stack, depth)
        case _: Fail{"Expected ',' or '}' in JSON object"}
    case Parser{ExpectDone{_}, _, _}: Fail{"Unexpected trailing token after JSON value"}

def parse_toks_go(toks: List<&2, Tok>, state: Result<&2, &2, String, Parser>) -> Result<&2, &2, String, Json>:
  match toks state:
    case _ Fail{e}: Fail{e}
    case Nil{} Done{Parser{ExpectDone{val}, Nil{}, 0}}: Done{val}
    case Nil{} Done{_}: Fail{"Unexpected end of JSON input"}
    case Con{tok, rest} Done{p}: parse_toks_go(rest, parse_step(p, tok))

def parse(s: String) -> Result<&2, &2, String, Json>:
  do Result<&2, &2, String, Json>:
    toks : List<&2, Tok> <- lex(s)
    parse_toks_go(toks, Done{Parser{ExpectVal{}, Nil{}, 0}})

# ---------------------------------------------------------------------------
# 64-bit integer arithmetic and exact decimal integer conversion
# ---------------------------------------------------------------------------

def w64_neg(w: R.Word64) -> R.Word64:
  R.Word64{hi, +lo} = w
  lo_neg = U32.sub(0, lo)
  borrow = Bool.to_u32(Bool.not(U32.is_zero(lo)))
  hi_neg = U32.sub(U32.sub(0, hi), borrow)
  R.Word64{hi_neg, lo_neg}

def w64_add(a: R.Word64, b: R.Word64) -> R.Word64:
  R.Word64{ah, +al} = a
  R.Word64{bh, bl} = b
  +lo = U32.add(al, bl)
  carry = Bool.to_u32(U32.is_lt(lo, al))
  R.Word64{U32.add(U32.add(ah, bh), carry), lo}

def w64_sub(a: R.Word64, b: R.Word64) -> R.Word64:
  R.Word64{ah, +al} = a
  R.Word64{bh, +bl} = b
  lo = U32.sub(al, bl)
  borrow = Bool.to_u32(U32.is_lt(al, bl))
  R.Word64{U32.sub(U32.sub(ah, bh), borrow), lo}

def w64_cmp_hi(c: Cmp, al: U32, bl: U32) -> Cmp:
  match c:
    case EQ{}: U32.cmp(al, bl)
    case other: other

def w64_cmp_u(a: R.Word64, b: R.Word64) -> Cmp:
  R.Word64{ah, al} = a
  R.Word64{bh, bl} = b
  w64_cmp_hi(U32.cmp(ah, bh), al, bl)

def w64_is_neg(w: R.Word64) -> Bool:
  R.Word64{hi, _} = w
  U32.is_ge(hi, 2147483648)

def w64_div10(w: R.Word64) -> R.Word64:
  R.Word64{+hi, +lo} = w
  q_hi = U32.div(hi, 10)
  +r_hi = U32.mod(hi, 10)
  lo_q = U32.div(lo, 10)
  lo_r = U32.mod(lo, 10)
  cs = U32.add(U32.mul(r_hi, 6), lo_r)
  q_lo = U32.add(U32.add(U32.mul(r_hi, 429496729), lo_q), U32.div(cs, 10))
  R.Word64{q_hi, q_lo}

def w64_mod10(w: R.Word64) -> U32:
  R.Word64{hi, lo} = w
  r_hi = U32.mod(hi, 10)
  lo_r = U32.mod(lo, 10)
  U32.mod(U32.add(U32.mul(r_hi, 6), lo_r), 10)

def format_u64_go(fuel: Nat, done: Bool, +w: R.Word64, acc: String) -> String:
  match fuel done:
    case 0n _: acc
    case _ True{}: acc
    case 1n+p False{}:
      +q = w64_div10(w)
      d = w64_mod10(w)
      format_u64_go(p, is_zero_w64(q), q, SCon{Chr{U32.add(48, d)}, acc})

def format_uint64_if(z: Bool, w: R.Word64) -> String:
  match z:
    case True{}: "0"
    case False{}: format_u64_go(24n, False{}, w, "")

def format_uint64(+w: R.Word64) -> String:
  format_uint64_if(is_zero_w64(w), w)

def format_int64_if(neg: Bool, w: R.Word64) -> String:
  match neg:
    case False{}: format_uint64(w)
    case True{}: SCon{'-', format_uint64(w64_neg(w))}

def format_int64(+w: R.Word64) -> String:
  format_int64_if(w64_is_neg(w), w)

def format_uint32(n: U32) -> String:
  U32.show(n)

def format_int32_if(neg: Bool, n: U32) -> String:
  match neg:
    case False{}: U32.show(n)
    case True{}: SCon{'-', U32.show(U32.sub(0, n))}

def format_int32(+n: U32) -> String:
  format_int32_if(U32.is_ge(n, 2147483648), n)

def w64_mul10_fin(ok: Bool, hi: U32, lo: U32) -> Maybe<&2, R.Word64>:
  match ok:
    case False{}: None{}
    case True{}: Some{R.Word64{hi, lo}}

def w64_mul10_add(w: R.Word64, d: U32) -> Maybe<&2, R.Word64>:
  R.Word64{+hi, +lo} = w
  lo_hi = U32.shrn(lo, 16n)
  lo_lo = U32.and(lo, 65535)
  +p0 = U32.add(U32.mul(lo_lo, 10), d)
  +p1 = U32.add(U32.mul(lo_hi, 10), U32.shrn(p0, 16n))
  new_lo = U32.or(U32.shln(U32.and(p1, 65535), 16n), U32.and(p0, 65535))
  c_lo = U32.shrn(p1, 16n)
  hi_hi = U32.shrn(hi, 16n)
  hi_lo = U32.and(hi, 65535)
  +q0 = U32.add(U32.mul(hi_lo, 10), c_lo)
  +q1 = U32.add(U32.mul(hi_hi, 10), U32.shrn(q0, 16n))
  new_hi = U32.or(U32.shln(U32.and(q1, 65535), 16n), U32.and(q0, 65535))
  w64_mul10_fin(U32.is_zero(U32.shrn(q1, 16n)), new_hi, new_lo)

# Signed small integer for decimal/binary exponents
type SInt is Data:
  SInt{neg: Bool, mag: U32}

def sint_zero() -> SInt:
  SInt{False{}, 0}

def sint_pos(n: U32) -> SInt:
  SInt{False{}, n}

def sint_neg(+n: U32) -> SInt:
  SInt{Bool.not(U32.is_zero(n)), n}

def sint_negate(a: SInt) -> SInt:
  SInt{neg, +mag} = a
  SInt{Bool.not(neg) && Bool.not(U32.is_zero(mag)), mag}

def sint_add_same(neg: Bool, a: U32, b: U32) -> SInt:
  +s = U32.add(a, b)
  SInt{neg && Bool.not(U32.is_zero(s)), s}

def sint_add_diff_cmp(c: Cmp, a_neg: Bool, a: U32, b: U32) -> SInt:
  match c:
    case EQ{}: sint_zero()
    case GT{}: SInt{a_neg, U32.sub(a, b)}
    case LT{}: SInt{Bool.not(a_neg), U32.sub(b, a)}

def sint_add_diff(a_neg: Bool, +a: U32, +b: U32) -> SInt:
  sint_add_diff_cmp(U32.cmp(a, b), a_neg, a, b)

def sint_add(a: SInt, b: SInt) -> SInt:
  match a b:
    case SInt{False{}, am} SInt{False{}, bm}: sint_add_same(False{}, am, bm)
    case SInt{True{}, am} SInt{True{}, bm}: sint_add_same(True{}, am, bm)
    case SInt{False{}, am} SInt{True{}, bm}: sint_add_diff(False{}, am, bm)
    case SInt{True{}, am} SInt{False{}, bm}: sint_add_diff(True{}, am, bm)

def sint_sub(a: SInt, b: SInt) -> SInt:
  sint_add(a, sint_negate(b))

def sint_cmp(a: SInt, b: SInt) -> Cmp:
  match a b:
    case SInt{True{}, _} SInt{False{}, _}: LT{}
    case SInt{False{}, _} SInt{True{}, _}: GT{}
    case SInt{False{}, am} SInt{False{}, bm}: U32.cmp(am, bm)
    case SInt{True{}, am} SInt{True{}, bm}: U32.cmp(bm, am)

def sint_is_lt(a: SInt, b: SInt) -> Bool:
  Cmp.is_lt(sint_cmp(a, b))

def sint_is_gt(a: SInt, b: SInt) -> Bool:
  Cmp.is_gt(sint_cmp(a, b))

# Parsed decimal number (shared by exact integer and IEEE 754 float/double parsers)
type DecParts is Data:
  DecParts{neg: Bool, digits: String, exp10: SInt, sticky: Bool}

def clamp_exp_add(+acc: U32, d: U32) -> U32:
  Bool.pick(U32, U32.is_ge(acc, 100000), 100000, U32.add(U32.mul(acc, 10), d))

type ExpSt is Data:
  ExpSt{saw: Bool, val: U32}

def exp_digit_step(ok: Bool, val: U32, c: U32) -> Result<&2, &2, String, ExpSt>:
  match ok:
    case True{}: Done{ExpSt{True{}, clamp_exp_add(val, U32.sub(c, 48))}}
    case False{}: Fail{"Invalid character in number exponent"}

def parse_exp_digits_go(s: String, state: Result<&2, &2, String, ExpSt>) -> Result<&2, &2, String, U32>:
  match s state:
    case _ Fail{e}: Fail{e}
    case SNil{} Done{ExpSt{True{}, acc}}: Done{acc}
    case SNil{} Done{ExpSt{False{}, _}}: Fail{"Missing exponent digits"}
    case SCon{Chr{+c}, rest} Done{ExpSt{_, acc}}:
      parse_exp_digits_go(rest, exp_digit_step(is_digit(c), acc, c))

def parse_exp_digits(s: String, saw: Bool, acc: U32) -> Result<&2, &2, String, U32>:
  parse_exp_digits_go(s, Done{ExpSt{saw, acc}})

def parse_exp_part(s: String) -> Result<&2, &2, String, SInt>:
  match s:
    case SCon{'+', rest}:
      do Result<&2, &2, String, SInt>:
        m : U32 <- parse_exp_digits(rest, False{}, 0)
        return sint_pos(m)
    case SCon{'-', rest}:
      do Result<&2, &2, String, SInt>:
        m : U32 <- parse_exp_digits(rest, False{}, 0)
        return sint_neg(m)
    case rest:
      do Result<&2, &2, String, SInt>:
        m : U32 <- parse_exp_digits(rest, False{}, 0)
        return sint_pos(m)

type SigAcc is Data:
  SigAcc{rev: String, count: U32, dropped_exp: U32, sticky: Bool}

type NumScan is Data:
  NumScan{sig: SigAcc, frac_kept: U32, exp: SInt}

def push_sig_go(leading_zero: Bool, full: Bool, rev: String, count: U32, +dropped: U32, sticky: Bool, c: U32,
  is_zero: Bool, is_frac: Bool) -> SigAcc:
  match leading_zero full:
    case True{} _: SigAcc{rev, 0, dropped, sticky}
    case False{} True{}:
      next_drop = Bool.pick(U32, is_frac, dropped, U32.add(dropped, 1))
      SigAcc{rev, count, next_drop, sticky || Bool.not(is_zero)}
    case False{} False{}:
      SigAcc{SCon{Chr{c}, rev}, U32.add(count, 1), dropped, sticky}

def push_sig_digit(st: SigAcc, +c: U32, is_frac: Bool) -> SigAcc:
  SigAcc{rev, +count, dropped, sticky} = st
  +iz = U32.is_eq(c, 48)
  push_sig_go(U32.is_zero(count) && iz, U32.is_ge(count, 770), rev, count, dropped, sticky, c, iz, is_frac)

type FracSt is Data:
  FracSt{saw: Bool, sig: SigAcc, frac_kept: U32}

def frac_digit_step(ok: Bool, c: U32, sig: SigAcc, +frac_kept: U32) -> Result<&2, &2, String, FracSt>:
  match ok:
    case False{}: Fail{"Invalid character in fractional part"}
    case True{}:
      SigAcc{rev, +cnt, dropped, sticky} = sig
      next_sig = push_sig_digit(SigAcc{rev, cnt, dropped, sticky}, c, True{})
      next_fk = Bool.pick(U32, U32.is_lt(cnt, 770), U32.add(frac_kept, 1), frac_kept)
      Done{FracSt{True{}, next_sig, next_fk}}

def parse_frac_exp(saw: Bool, rest: String, sig: SigAcc, frac_kept: U32) -> Result<&2, &2, String, NumScan>:
  match saw:
    case False{}: Fail{"Missing fractional digits before exponent"}
    case True{}:
      do Result<&2, &2, String, NumScan>:
        e : SInt <- parse_exp_part(rest)
        return NumScan{sig, frac_kept, e}

def parse_frac_go_st(s: String, state: Result<&2, &2, String, FracSt>) -> Result<&2, &2, String, NumScan>:
  match s state:
    case _ Fail{e}: Fail{e}
    case SNil{} Done{FracSt{True{}, sig, fk}}: Done{NumScan{sig, fk, sint_zero()}}
    case SNil{} Done{FracSt{False{}, _, _}}: Fail{"Missing fractional digits"}
    case SCon{'e', rest} Done{FracSt{saw, sig, fk}}: parse_frac_exp(saw, rest, sig, fk)
    case SCon{'E', rest} Done{FracSt{saw, sig, fk}}: parse_frac_exp(saw, rest, sig, fk)
    case SCon{Chr{+c}, rest} Done{FracSt{_, sig, fk}}:
      parse_frac_go_st(rest, frac_digit_step(is_digit(c), c, sig, fk))

def parse_frac_go(s: String, saw: Bool, sig: SigAcc, frac_kept: U32) -> Result<&2, &2, String, NumScan>:
  parse_frac_go_st(s, Done{FracSt{saw, sig, frac_kept}})

def int_digit_step(ok: Bool, c: U32, sig: SigAcc) -> Result<&2, &2, String, SigAcc>:
  match ok:
    case True{}: Done{push_sig_digit(sig, c, False{})}
    case False{}: Fail{"Invalid character in number"}

def parse_int_go_st(s: String, state: Result<&2, &2, String, SigAcc>) -> Result<&2, &2, String, NumScan>:
  match s state:
    case _ Fail{e}: Fail{e}
    case SNil{} Done{sig}: Done{NumScan{sig, 0, sint_zero()}}
    case SCon{'.', rest} Done{sig}: parse_frac_go(rest, False{}, sig, 0)
    case SCon{'e', rest} Done{sig}:
      do Result<&2, &2, String, NumScan>:
        e : SInt <- parse_exp_part(rest)
        return NumScan{sig, 0, e}
    case SCon{'E', rest} Done{sig}:
      do Result<&2, &2, String, NumScan>:
        e : SInt <- parse_exp_part(rest)
        return NumScan{sig, 0, e}
    case SCon{Chr{+c}, rest} Done{sig}:
      parse_int_go_st(rest, int_digit_step(is_digit(c), c, sig))

def parse_int_go(s: String, sig: SigAcc) -> Result<&2, &2, String, NumScan>:
  parse_int_go_st(s, Done{sig})

def parse_after_zero(s: String) -> Result<&2, &2, String, NumScan>:
  match s:
    case SNil{}: Done{NumScan{SigAcc{"", 0, 0, False{}}, 0, sint_zero()}}
    case SCon{'.', rest}: parse_frac_go(rest, False{}, SigAcc{"", 0, 0, False{}}, 0)
    case SCon{'e', rest}:
      do Result<&2, &2, String, NumScan>:
        e : SInt <- parse_exp_part(rest)
        return NumScan{SigAcc{"", 0, 0, False{}}, 0, e}
    case SCon{'E', rest}:
      do Result<&2, &2, String, NumScan>:
        e : SInt <- parse_exp_part(rest)
        return NumScan{SigAcc{"", 0, 0, False{}}, 0, e}
    case _: Fail{"Leading zeros are not allowed in JSON numbers"}

def parse_num_nz(ok: Bool, c: U32, rest: String) -> Result<&2, &2, String, NumScan>:
  match ok:
    case True{}: parse_int_go(rest, SigAcc{SCon{Chr{c}, SNil{}}, 1, 0, False{}})
    case False{}: Fail{"Invalid number syntax"}

def parse_num_body(s: String) -> Result<&2, &2, String, NumScan>:
  match s:
    case SNil{}: Fail{"Empty number"}
    case SCon{'0', rest}: parse_after_zero(rest)
    case SCon{Chr{+c}, rest}: parse_num_nz(is_nonzero_digit(c), c, rest)

def strip_trail_zeros(rev: String, stripped: U32) -> String & U32:
  match rev:
    case SCon{'0', rest}: strip_trail_zeros(rest, U32.add(stripped, 1))
    case other: (String.reverse(other), stripped)

def finish_dec_clean(neg: Bool, pair: String & U32, dropped: U32, frac_kept: U32, exp_raw: SInt) -> DecParts:
  (digits, tz) = pair
  exp1 = sint_sub(sint_add(exp_raw, sint_pos(U32.add(dropped, tz))), sint_pos(frac_kept))
  DecParts{neg, digits, exp1, False{}}

def finish_dec(neg: Bool, triple: NumScan) -> DecParts:
  match triple:
    case NumScan{SigAcc{rev, _, dropped, True{}}, frac_kept, exp_raw}:
      exp1 = sint_sub(sint_add(exp_raw, sint_pos(dropped)), sint_pos(frac_kept))
      DecParts{neg, String.reverse(rev), exp1, True{}}
    case NumScan{SigAcc{rev, _, dropped, False{}}, frac_kept, exp_raw}:
      finish_dec_clean(neg, strip_trail_zeros(rev, 0), dropped, frac_kept, exp_raw)

def parse_decimal(s: String) -> Result<&2, &2, String, DecParts>:
  match s:
    case SCon{'-', rest}:
      do Result<&2, &2, String, DecParts>:
        t : NumScan <- parse_num_body(rest)
        return finish_dec(True{}, t)
    case other:
      do Result<&2, &2, String, DecParts>:
        t : NumScan <- parse_num_body(other)
        return finish_dec(False{}, t)

def accum_w64_digits(s: String, cur: Maybe<&2, R.Word64>) -> Maybe<&2, R.Word64>:
  match s cur:
    case _ None{}: None{}
    case SNil{} Some{w}: Some{w}
    case SCon{Chr{c}, rest} Some{w}: accum_w64_digits(rest, w64_mul10_add(w, U32.sub(c, 48)))

def accum_w64_zeros(fuel: Nat, done: Bool, n: U32, cur: Maybe<&2, R.Word64>) -> Maybe<&2, R.Word64>:
  match fuel done cur:
    case _ _ None{}: None{}
    case 0n _ _: None{}
    case _ True{} Some{w}: Some{w}
    case 1n+p False{} Some{w}:
      +next = U32.sub(n, 1)
      accum_w64_zeros(p, U32.is_zero(next), next, w64_mul10_add(w, 0))

type SignedW64 is Data:
  SignedW64{neg: Bool, mag: R.Word64}

def finish_exact_u64(neg: Bool, r: Maybe<&2, R.Word64>) -> Result<&2, &2, String, SignedW64>:
  match r:
    case None{}: Fail{"Integer out of 64-bit range"}
    case Some{w}: Done{SignedW64{neg, w}}

def dec_to_u64_len(too_big: Bool, neg: Bool, digits: String, +emag: U32) -> Result<&2, &2, String, SignedW64>:
  match too_big:
    case True{}: Fail{"Integer out of 64-bit range"}
    case False{}:
      r1 = accum_w64_digits(digits, Some{R.Word64{0, 0}})
      finish_exact_u64(neg, accum_w64_zeros(24n, U32.is_zero(emag), emag, r1))

def dec_to_exact_u64(d: DecParts) -> Result<&2, &2, String, SignedW64>:
  match d:
    case DecParts{_, SNil{}, _, _}: Done{SignedW64{False{}, R.Word64{0, 0}}}
    case DecParts{_, _, _, True{}}: Fail{"Integer out of 64-bit range"}
    case DecParts{_, _, SInt{True{}, _}, False{}}: Fail{"Non-integer fractional value for integer field"}
    case DecParts{neg, +digits, SInt{False{}, +emag}, False{}}:
      total = U32.add(str_len_u32(digits), emag)
      dec_to_u64_len(U32.is_gt(total, 20), neg, digits, emag)

def parse_exact_int_str(s: String) -> Result<&2, &2, String, SignedW64>:
  do Result<&2, &2, String, SignedW64>:
    d : DecParts <- parse_decimal(s)
    dec_to_exact_u64(d)

def json_int_str(j: Json) -> Result<&2, &2, String, String>:
  match j:
    case JNum{raw}: Done{raw}
    case JStr{s}: Done{s}
    case _: Fail{"Expected JSON number or numeric string for integer field"}

def check_int32_go(neg: Bool, hi_zero: Bool, pos_ok: Bool, neg_ok: Bool, lo: U32) -> Result<&2, &2, String, U32>:
  match neg hi_zero pos_ok neg_ok:
    case _ False{} _ _: Fail{"int32 value out of range"}
    case False{} True{} True{} _: Done{lo}
    case True{} True{} _ True{}: Done{U32.sub(0, lo)}
    case _ _ _ _: Fail{"int32 value out of range"}

def check_int32(pair: SignedW64) -> Result<&2, &2, String, U32>:
  SignedW64{neg, R.Word64{hi, +lo}} = pair
  check_int32_go(neg, U32.is_zero(hi), U32.is_le(lo, 2147483647), U32.is_le(lo, 2147483648), lo)

def check_uint32_go(ok: Bool, lo: U32) -> Result<&2, &2, String, U32>:
  match ok:
    case True{}: Done{lo}
    case False{}: Fail{"uint32 value out of range"}

def check_uint32(pair: SignedW64) -> Result<&2, &2, String, U32>:
  SignedW64{neg, R.Word64{hi, lo}} = pair
  check_uint32_go(Bool.not(neg) && U32.is_zero(hi), lo)

def check_int64_go(neg: Bool, ok: Bool, w: R.Word64) -> Result<&2, &2, String, R.Word64>:
  match neg ok:
    case _ False{}: Fail{"int64 value out of range"}
    case False{} True{}: Done{w}
    case True{} True{}: Done{w64_neg(w)}

def check_int64(pair: SignedW64) -> Result<&2, &2, String, R.Word64>:
  SignedW64{+neg, +w} = pair
  R.Word64{+hi, lo} = w
  ok = Bool.pick(Bool, neg,
    U32.is_lt(hi, 2147483648) || (U32.is_eq(hi, 2147483648) && U32.is_zero(lo)),
    U32.is_lt(hi, 2147483648))
  check_int64_go(neg, ok, w)

def check_uint64(pair: SignedW64) -> Result<&2, &2, String, R.Word64>:
  match pair:
    case SignedW64{False{}, w}: Done{w}
    case SignedW64{True{}, _}: Fail{"uint64 value cannot be negative"}

def key_to_int32(s: String) -> Result<&2, &2, String, U32>:
  do Result<&2, &2, String, U32>:
    p : SignedW64 <- parse_exact_int_str(s)
    check_int32(p)

def key_to_uint32(s: String) -> Result<&2, &2, String, U32>:
  do Result<&2, &2, String, U32>:
    p : SignedW64 <- parse_exact_int_str(s)
    check_uint32(p)

def key_to_int64(s: String) -> Result<&2, &2, String, R.Word64>:
  do Result<&2, &2, String, R.Word64>:
    p : SignedW64 <- parse_exact_int_str(s)
    check_int64(p)

def key_to_uint64(s: String) -> Result<&2, &2, String, R.Word64>:
  do Result<&2, &2, String, R.Word64>:
    p : SignedW64 <- parse_exact_int_str(s)
    check_uint64(p)

def key_to_bool(s: String) -> Result<&2, &2, String, Bool>:
  match s:
    case "true": Done{True{}}
    case "false": Done{False{}}
    case other: Fail{"Invalid boolean map key: " ++ other}

def key_to_string(s: String) -> Result<&2, &2, String, String>:
  Done{s}

def bool_to_key(b: Bool) -> String:
  match b:
    case True{}: "true"
    case False{}: "false"

def string_to_key(s: String) -> String:
  s

def int32_to_json(n: U32) -> Json:
  JNum{format_int32(n)}

def uint32_to_json(n: U32) -> Json:
  JNum{format_uint32(n)}

def int64_to_json(w: R.Word64) -> Json:
  JStr{format_int64(w)}

def uint64_to_json(w: R.Word64) -> Json:
  JStr{format_uint64(w)}

def bool_to_json(b: Bool) -> Json:
  JBool{b}

def string_to_json(s: String) -> Json:
  JStr{s}

def json_to_int32(j: Json) -> Result<&2, &2, String, U32>:
  do Result<&2, &2, String, U32>:
    s : String <- json_int_str(j)
    key_to_int32(s)

def json_to_uint32(j: Json) -> Result<&2, &2, String, U32>:
  do Result<&2, &2, String, U32>:
    s : String <- json_int_str(j)
    key_to_uint32(s)

def json_to_int64(j: Json) -> Result<&2, &2, String, R.Word64>:
  do Result<&2, &2, String, R.Word64>:
    s : String <- json_int_str(j)
    key_to_int64(s)

def json_to_uint64(j: Json) -> Result<&2, &2, String, R.Word64>:
  do Result<&2, &2, String, R.Word64>:
    s : String <- json_int_str(j)
    key_to_uint64(s)

def json_to_bool(j: Json) -> Result<&2, &2, String, Bool>:
  match j:
    case JBool{b}: Done{b}
    case _: Fail{"Expected JSON boolean"}

def json_to_string(j: Json) -> Result<&2, &2, String, String>:
  match j:
    case JStr{s}: Done{s}
    case _: Fail{"Expected JSON string"}

# ---------------------------------------------------------------------------
# Pure base-2^15 BigUint for exact IEEE 754 float/double formatting & parsing
# ---------------------------------------------------------------------------

def big_strip_rev(xs: List<&2, U32>) -> List<&2, U32>:
  match xs:
    case Con{0, t}: big_strip_rev(t)
    case other: other

def big_norm(xs: List<&2, U32>) -> List<&2, U32>:
  List.reverse(&2, U32, big_strip_rev(List.reverse(&2, U32, xs)))

def big_from_u32(+n: U32) -> List<&2, U32>:
  l0 = U32.and(n, 32767)
  +r1 = U32.shrn(n, 15n)
  l1 = U32.and(r1, 32767)
  l2 = U32.shrn(r1, 15n)
  big_norm([l0, l1, l2])

def big_from_w64(w: R.Word64) -> List<&2, U32>:
  R.Word64{+hi, +lo} = w
  l0 = U32.and(lo, 32767)
  l1 = U32.and(U32.shrn(lo, 15n), 32767)
  l2 = U32.or(U32.shrn(lo, 30n), U32.shln(U32.and(hi, 8191), 2n))
  l3 = U32.and(U32.shrn(hi, 13n), 32767)
  l4 = U32.shrn(hi, 28n)
  big_norm([l0, l1, l2, l3, l4])

def big_len_go(xs: List<&2, U32>, acc: U32) -> U32:
  match xs:
    case Nil{}: acc
    case Con{_, t}: big_len_go(t, U32.add(acc, 1))

def big_cmp_rev_go(a: List<&2, U32>, b: List<&2, U32>, cur: Cmp) -> Cmp:
  match a b cur:
    case _ _ LT{}: LT{}
    case _ _ GT{}: GT{}
    case Nil{} Nil{} EQ{}: EQ{}
    case Con{x, xt} Con{y, yt} EQ{}: big_cmp_rev_go(xt, yt, U32.cmp(x, y))
    case Nil{} Con{_, _} EQ{}: LT{}
    case Con{_, _} Nil{} EQ{}: GT{}

def big_cmp_rev(a: List<&2, U32>, b: List<&2, U32>) -> Cmp:
  big_cmp_rev_go(a, b, EQ{})

def big_cmp_len(c: Cmp, a: List<&2, U32>, b: List<&2, U32>) -> Cmp:
  match c:
    case EQ{}: big_cmp_rev(List.reverse(&2, U32, a), List.reverse(&2, U32, b))
    case other: other

def big_cmp(+a: List<&2, U32>, +b: List<&2, U32>) -> Cmp:
  big_cmp_len(U32.cmp(big_len_go(a, 0), big_len_go(b, 0)), a, b)

def big_add_end(z: Bool, carry: U32, acc: List<&2, U32>) -> List<&2, U32>:
  match z:
    case True{}: List.reverse(&2, U32, acc)
    case False{}: List.reverse(&2, U32, Con{carry, acc})

def big_add_go(a: List<&2, U32>, b: List<&2, U32>, +carry: U32, acc: List<&2, U32>) -> List<&2, U32>:
  match a b:
    case Nil{} Nil{}: big_add_end(U32.is_zero(carry), carry, acc)
    case Con{x, xt} Nil{}:
      +s = U32.add(x, carry)
      big_add_go(xt, Nil{}, U32.shrn(s, 15n), Con{U32.and(s, 32767), acc})
    case Nil{} Con{y, yt}:
      +s = U32.add(y, carry)
      big_add_go(Nil{}, yt, U32.shrn(s, 15n), Con{U32.and(s, 32767), acc})
    case Con{x, xt} Con{y, yt}:
      +s = U32.add(U32.add(x, y), carry)
      big_add_go(xt, yt, U32.shrn(s, 15n), Con{U32.and(s, 32767), acc})

def big_add(a: List<&2, U32>, b: List<&2, U32>) -> List<&2, U32>:
  big_add_go(a, b, 0, Nil{})

def big_sub_go(a: List<&2, U32>, b: List<&2, U32>, +borrow: U32, acc: List<&2, U32>) -> List<&2, U32>:
  match a b:
    case Nil{} _: List.reverse(&2, U32, big_strip_rev(acc))
    case Con{+x, xt} Nil{}:
      +ge = U32.is_ge(x, borrow)
      d = Bool.pick(U32, ge, U32.sub(x, borrow), U32.sub(U32.add(x, 32768), borrow))
      nb = Bool.pick(U32, ge, 0, 1)
      big_sub_go(xt, Nil{}, nb, Con{d, acc})
    case Con{+x, xt} Con{y, yt}:
      +need = U32.add(y, borrow)
      +ge = U32.is_ge(x, need)
      d = Bool.pick(U32, ge, U32.sub(x, need), U32.sub(U32.add(x, 32768), need))
      nb = Bool.pick(U32, ge, 0, 1)
      big_sub_go(xt, yt, nb, Con{d, acc})

def big_sub(a: List<&2, U32>, b: List<&2, U32>) -> List<&2, U32>:
  big_sub_go(a, b, 0, Nil{})

def big_mul_carry_fin(c1_z: Bool, c0: U32, c1: U32, acc: List<&2, U32>) -> List<&2, U32>:
  match c1_z:
    case True{}: List.reverse(&2, U32, Con{c0, acc})
    case False{}: List.reverse(&2, U32, Con{c1, Con{c0, acc}})

def big_mul_end(cz: Bool, +carry: U32, acc: List<&2, U32>) -> List<&2, U32>:
  match cz:
    case True{}: List.reverse(&2, U32, acc)
    case False{}:
      c0 = U32.and(carry, 32767)
      +c1 = U32.shrn(carry, 15n)
      big_mul_carry_fin(U32.is_zero(c1), c0, c1, acc)

def big_mul_u32_go(a: List<&2, U32>, +k: U32, +carry: U32, acc: List<&2, U32>) -> List<&2, U32>:
  match a:
    case Nil{}: big_mul_end(U32.is_zero(carry), carry, acc)
    case Con{x, xt}:
      +p = U32.add(U32.mul(x, k), carry)
      big_mul_u32_go(xt, k, U32.shrn(p, 15n), Con{U32.and(p, 32767), acc})

def big_mul_u32_if(kz: Bool, a: List<&2, U32>, k: U32) -> List<&2, U32>:
  match kz:
    case True{}: Nil{}
    case False{}: big_mul_u32_go(a, k, 0, Nil{})

def big_mul_u32(a: List<&2, U32>, +k: U32) -> List<&2, U32>:
  big_mul_u32_if(U32.is_zero(k), a, k)

def big_prepend_zero(xs: List<&2, U32>) -> List<&2, U32>:
  match xs:
    case Nil{}: Nil{}
    case Con{h, t}: Con{0, Con{h, t}}

def big_mul_go(+a: List<&2, U32>, b: List<&2, U32>) -> List<&2, U32>:
  match b:
    case Nil{}: Nil{}
    case Con{d, rest}:
      hi_part = big_prepend_zero(big_mul_go(a, rest))
      big_add(big_mul_u32(a, d), hi_part)

def big_mul(a: List<&2, U32>, b: List<&2, U32>) -> List<&2, U32>:
  match a:
    case Nil{}: Nil{}
    case Con{h, t}: big_mul_go(Con{h, t}, b)

def pow2_small(k: U32) -> U32:
  match k:
    case 0: 1
    case 1: 2
    case 2: 4
    case 3: 8
    case 4: 16
    case 5: 32
    case 6: 64
    case 7: 128
    case 8: 256
    case 9: 512
    case 10: 1024
    case 11: 2048
    case 12: 4096
    case 13: 8192
    case 14: 16384
    case _: 32768

def big_prepend_zeros(fuel: Nat, done: Bool, n: U32, xs: List<&2, U32>) -> List<&2, U32>:
  match fuel done:
    case 0n _: xs
    case _ True{}: xs
    case 1n+p False{}:
      +next = U32.sub(n, 1)
      big_prepend_zeros(p, U32.is_zero(next), next, Con{0, xs})

def big_shl_bits(a: List<&2, U32>, +shift: U32) -> List<&2, U32>:
  match a:
    case Nil{}: Nil{}
    case Con{h, t}:
      +words = U32.div(shift, 15)
      rem = U32.mod(shift, 15)
      shifted = big_mul_u32(Con{h, t}, pow2_small(rem))
      big_prepend_zeros(128n, U32.is_zero(words), words, shifted)

def big_shl1(a: List<&2, U32>) -> List<&2, U32>:
  big_mul_u32(a, 2)

def big_pow5_go(fuel: Nat, done: Bool, +base: List<&2, U32>, +exp: U32, +acc: List<&2, U32>) -> List<&2, U32>:
  match fuel done:
    case 0n _: acc
    case _ True{}: acc
    case 1n+p False{}:
      next_acc = Bool.pick(List<&2, U32>, U32.is_zero(U32.and(exp, 1)), acc, big_mul(acc, base))
      +next_exp = U32.shr(exp)
      next_base = Bool.pick(List<&2, U32>, U32.is_zero(next_exp), base, big_mul(base, base))
      big_pow5_go(p, U32.is_zero(next_exp), next_base, next_exp, next_acc)

def big_pow5(+exp: U32) -> List<&2, U32>:
  big_pow5_go(16n, U32.is_zero(exp), [5], exp, [1])

def big_pow10(+exp: U32) -> List<&2, U32>:
  big_shl_bits(big_pow5(exp), exp)

def u32_bitlen_go(fuel: Nat, done: Bool, n: U32, acc: U32) -> U32:
  match fuel done:
    case 0n _: acc
    case _ True{}: acc
    case 1n+p False{}:
      +next = U32.shr(n)
      u32_bitlen_go(p, U32.is_zero(next), next, U32.add(acc, 1))

def u32_bitlen(+n: U32) -> U32:
  u32_bitlen_go(32n, U32.is_zero(n), n, 0)

def big_top_go(xs: List<&2, U32>, count: U32, top: U32) -> U32 & U32:
  match xs:
    case Nil{}: (count, top)
    case Con{h, t}: big_top_go(t, U32.add(count, 1), h)

def big_bitlen_pair(p: U32 & U32) -> U32:
  match p:
    case (0, _): 0
    case (cnt, top): U32.add(U32.mul(U32.sub(cnt, 1), 15), u32_bitlen(top))

def big_bitlen(a: List<&2, U32>) -> U32:
  big_bitlen_pair(big_top_go(a, 0, 0))

def big_from_decimal_go(s: String, acc: List<&2, U32>) -> List<&2, U32>:
  match s:
    case SNil{}: acc
    case SCon{Chr{c}, t}:
      d = U32.sub(c, 48)
      next = big_add(big_mul_u32(acc, 10), big_from_u32(d))
      big_from_decimal_go(t, next)

def big_from_decimal(s: String) -> List<&2, U32>:
  big_from_decimal_go(s, Nil{})

# ---------------------------------------------------------------------------
# Dragon4 shortest round-trip IEEE 754 binary32 & binary64 formatting
# ---------------------------------------------------------------------------

def div_digit_try_go(ge: Bool, r: List<&2, U32>, step: List<&2, U32>, bit: U32, d: U32) -> U32 & List<&2, U32>:
  match ge:
    case True{}: (U32.add(d, bit), big_sub(r, step))
    case False{}: (d, r)

def div_digit_try(+r: List<&2, U32>, +step: List<&2, U32>, bit: U32, d: U32) -> U32 & List<&2, U32>:
  div_digit_try_go(Cmp.is_ge(big_cmp(r, step)), r, step, bit, d)

def big_div_step(p: U32 & List<&2, U32>, step: List<&2, U32>, bit: U32) -> U32 & List<&2, U32>:
  (d, r) = p
  div_digit_try(r, step, bit, d)

def big_div_digit(r0: List<&2, U32>, +s1: List<&2, U32>) -> U32 & List<&2, U32>:
  +s2 = big_shl1(s1)
  +s4 = big_shl1(s2)
  s8 = big_shl1(s4)
  p1 = div_digit_try(r0, s8, 8, 0)
  p2 = big_div_step(p1, s4, 4)
  p3 = big_div_step(p2, s2, 2)
  big_div_step(p3, s1, 1)

def d4_cmp_low(even: Bool, r: List<&2, U32>, mm: List<&2, U32>) -> Bool:
  match even:
    case True{}: Cmp.is_le(big_cmp(r, mm))
    case False{}: Cmp.is_lt(big_cmp(r, mm))

def d4_cmp_high(even: Bool, r: List<&2, U32>, mp: List<&2, U32>, s: List<&2, U32>) -> Bool:
  match even:
    case True{}: Cmp.is_ge(big_cmp(big_add(r, mp), s))
    case False{}: Cmp.is_gt(big_cmp(big_add(r, mp), s))

def d4_tie_cmp(c: Cmp, +d: U32) -> U32:
  match c:
    case LT{}: d
    case GT{}: U32.add(d, 1)
    case EQ{}: Bool.pick(U32, U32.is_even(d), d, U32.add(d, 1))

def d4_tie_digit(d: U32, r: List<&2, U32>, s: List<&2, U32>) -> U32:
  d4_tie_cmp(big_cmp(big_shl1(r), s), d)

type D4Step is Data:
  D4Run{r: List<&2, U32>, mp: List<&2, U32>, mm: List<&2, U32>, acc: String}
  D4Done{out: String}

def d4_digits_branch(low: Bool, high: Bool, +d: U32, rem: List<&2, U32>, +s: List<&2, U32>,
  mp10: List<&2, U32>, mm10: List<&2, U32>, acc: String) -> D4Step:
  match low high:
    case False{} False{}:
      D4Run{rem, mp10, mm10, SCon{Chr{U32.add(48, d)}, acc}}
    case True{} False{}:
      D4Done{String.reverse(SCon{Chr{U32.add(48, d)}, acc})}
    case False{} True{}:
      D4Done{String.reverse(SCon{Chr{U32.add(49, d)}, acc})}
    case True{} True{}:
      fd = d4_tie_digit(d, rem, s)
      D4Done{String.reverse(SCon{Chr{U32.add(48, fd)}, acc})}

def d4_digits_step(pair: U32 & List<&2, U32>, +s: List<&2, U32>, +mp10: List<&2, U32>, +mm10: List<&2, U32>,
  +even: Bool, acc: String) -> D4Step:
  (d, +rem) = pair
  low = d4_cmp_low(even, rem, mm10)
  high = d4_cmp_high(even, rem, mp10, s)
  d4_digits_branch(low, high, d, rem, s, mp10, mm10, acc)

def d4_digits_loop(fuel: Nat, +s: List<&2, U32>, +even: Bool, st: D4Step) -> String:
  match fuel st:
    case _ D4Done{out}: out
    case 0n D4Run{_, _, _, acc}: String.reverse(acc)
    case 1n+p D4Run{r, mp, mm, acc}:
      r10 = big_mul_u32(r, 10)
      mp10 = big_mul_u32(mp, 10)
      mm10 = big_mul_u32(mm, 10)
      d4_digits_loop(p, s, even, d4_digits_step(big_div_digit(r10, s), s, mp10, mm10, even, acc))

def d4_digits_go(fuel: Nat, r: List<&2, U32>, s: List<&2, U32>, mp: List<&2, U32>, mm: List<&2, U32>,
  even: Bool, acc: String) -> String:
  d4_digits_loop(fuel, s, even, D4Run{r, mp, mm, acc})

type D4State is Data:
  D4State{r: List<&2, U32>, s: List<&2, U32>, mp: List<&2, U32>, mm: List<&2, U32>, k: SInt}

def d4_need_up(st: D4State, even: Bool) -> Bool:
  D4State{r, s, mp, _, _} = st
  d4_cmp_high(even, r, mp, s)

def d4_adj_up_go(fuel: Nat, go: Bool, st: D4State, +even: Bool) -> D4State:
  match fuel go:
    case 0n _: st
    case _ False{}: st
    case 1n+p True{}:
      D4State{r, s, mp, mm, k} = st
      +next : D4State = D4State{r, big_mul_u32(s, 10), mp, mm, sint_add(k, sint_pos(1))}
      d4_adj_up_go(p, d4_need_up(next, even), next, even)

def d4_adj_up(fuel: Nat, +st: D4State, +even: Bool) -> D4State:
  d4_adj_up_go(fuel, d4_need_up(st, even), st, even)

def d4_need_down(st: D4State, +even: Bool) -> Bool:
  D4State{r, s, mp, _, _} = st
  lhs = big_mul_u32(big_add(r, mp), 10)
  +c = big_cmp(lhs, s)
  Bool.pick(Bool, even, Cmp.is_lt(c), Cmp.is_le(c))

def d4_adj_down_go(fuel: Nat, go: Bool, st: D4State, +even: Bool) -> D4State:
  match fuel go:
    case 0n _: st
    case _ False{}: st
    case 1n+p True{}:
      D4State{r, s, mp, mm, k} = st
      +next : D4State = D4State{big_mul_u32(r, 10), s, big_mul_u32(mp, 10), big_mul_u32(mm, 10), sint_sub(k, sint_pos(1))}
      d4_adj_down_go(p, d4_need_down(next, even), next, even)

def d4_adj_down(fuel: Nat, +st: D4State, +even: Bool) -> D4State:
  d4_adj_down_go(fuel, d4_need_down(st, even), st, even)

def d4_scale_go(z: Bool, neg: Bool, mag: U32, r: List<&2, U32>, s: List<&2, U32>, mp: List<&2, U32>, mm: List<&2, U32>, k: SInt) -> D4State:
  match z neg:
    case True{} _: D4State{r, s, mp, mm, k}
    case False{} False{}:
      p10 = big_pow10(mag)
      D4State{r, big_mul(s, p10), mp, mm, k}
    case False{} True{}:
      +p10 = big_pow10(mag)
      D4State{big_mul(r, p10), s, big_mul(mp, p10), big_mul(mm, p10), k}

def d4_scale(r: List<&2, U32>, s: List<&2, U32>, mp: List<&2, U32>, mm: List<&2, U32>, +k: SInt) -> D4State:
  SInt{neg, +mag} = k
  d4_scale_go(U32.is_zero(mag), neg, mag, r, s, mp, mm, k)

def est_k(b: SInt) -> SInt:
  match b:
    case SInt{False{}, mag}: sint_pos(U32.div(U32.mul(mag, 30103), 100000))
    case SInt{True{}, mag}: sint_neg(U32.div(U32.add(U32.mul(mag, 30103), 99999), 100000))

def split_at_go(s: String, done: Bool, n: U32, acc: String) -> String & String:
  match s done:
    case _ True{}: (String.reverse(acc), s)
    case SNil{} False{}: (String.reverse(acc), "")
    case SCon{c, t} False{}:
      +next = U32.sub(n, 1)
      split_at_go(t, U32.is_zero(next), next, SCon{c, acc})

def split_at(s: String, +n: U32) -> String & String:
  split_at_go(s, U32.is_zero(n), n, "")

def render_sci_go(digits: String, estr: String) -> String:
  match digits:
    case SCon{h, SNil{}}: SCon{h, estr}
    case SCon{h, t}: SCon{h, SCon{'.', t ++ estr}}
    case SNil{}: "0"

def render_sci(digits: String, exp10: SInt) -> String:
  SInt{eneg, emag} = exp10
  esym = Bool.pick(String, eneg, "e-", "e+")
  render_sci_go(digits, esym ++ U32.show(emag))

def join_dot(pair: String & String) -> String:
  (head, tail) = pair
  head ++ "." ++ tail

def render_fixed_pos_if(pad: Bool, digits: String, len: U32, int_places: U32) -> String:
  match pad:
    case True{}:
      zeros = U32.sub(int_places, len)
      digits ++ String.reverse(repeat_char(32n, zeros, '0', ""))
    case False{}: join_dot(split_at(digits, int_places))

def render_fixed_pos(+digits: String, +len: U32, +int_places: U32) -> String:
  render_fixed_pos_if(U32.is_le(len, int_places), digits, len, int_places)

def render_dec_body(in_fixed: Bool, eneg: Bool, emag: U32, +digits: String, exp10: SInt) -> String:
  match in_fixed eneg:
    case True{} False{}: render_fixed_pos(digits, str_len_u32(digits), U32.add(emag, 1))
    case True{} True{}:
      zeros = U32.sub(emag, 1)
      "0." ++ String.reverse(repeat_char(16n, zeros, '0', "")) ++ digits
    case False{} _: render_sci(digits, exp10)

def render_dec(neg: Bool, digits: String, +exp10: SInt) -> String:
  SInt{+eneg, +emag} = exp10
  in_fixed = Bool.pick(Bool, eneg, U32.is_le(emag, 4), U32.is_lt(emag, 16))
  +body = render_dec_body(in_fixed, eneg, emag, digits, exp10)
  Bool.pick(String, neg, SCon{'-', body}, body)

def d4_init(m: List<&2, U32>, e: SInt, unequal: Bool) -> (List<&2, U32> & List<&2, U32>) & (List<&2, U32> & List<&2, U32>):
  match e unequal:
    case SInt{False{}, +mag} False{}:
      +mp = big_shl_bits([1], mag)
      ((big_shl_bits(m, U32.add(mag, 1)), [2]), (mp, mp))
    case SInt{True{}, mag} False{}:
      ((big_shl1(m), big_shl_bits([1], U32.add(mag, 1))), ([1], [1]))
    case SInt{False{}, +mag} True{}:
      ((big_shl_bits(m, U32.add(mag, 2)), [4]), (big_shl_bits([1], U32.add(mag, 1)), big_shl_bits([1], mag)))
    case SInt{True{}, mag} True{}:
      ((big_shl_bits(m, 2), big_shl_bits([1], U32.add(mag, 2))), ([2], [1]))

def dragon4_fin(neg: Bool, st: D4State, even: Bool) -> String:
  D4State{r, s, mp, mm, k} = st
  digits = d4_digits_go(24n, r, s, mp, mm, even, "")
  render_dec(neg, digits, sint_sub(k, sint_pos(1)))

def dragon4_init(neg: Bool, init: (List<&2, U32> & List<&2, U32>) & (List<&2, U32> & List<&2, U32>), k0: SInt, +even: Bool) -> String:
  ((r0, s0), (mp0, mm0)) = init
  st1 = d4_scale(r0, s0, mp0, mm0, k0)
  st2 = d4_adj_up(4n, st1, even)
  dragon4_fin(neg, d4_adj_down(4n, st2, even), even)

def dragon4(neg: Bool, +m: List<&2, U32>, +e: SInt, even: Bool, unequal: Bool) -> String:
  b = sint_add(e, sint_pos(U32.sub(big_bitlen(m), 1)))
  dragon4_init(neg, d4_init(m, e, unequal), est_k(b), even)

def double_to_json_go(is_max: Bool, is_zexp: Bool, +frac_zero: Bool, neg: Bool, +exp: U32, fhi: U32, +lo: U32) -> Json:
  match is_max is_zexp frac_zero:
    case True{} _ False{}: JStr{"NaN"}
    case True{} _ True{}: JStr{Bool.pick(String, neg, "-Infinity", "Infinity")}
    case False{} True{} True{}: JNum{Bool.pick(String, neg, "-0.0", "0")}
    case False{} True{} False{}:
      m = big_from_w64(R.Word64{fhi, lo})
      JNum{dragon4(neg, m, sint_neg(1074), U32.is_even(lo), False{})}
    case False{} False{} _:
      m = big_from_w64(R.Word64{U32.or(fhi, 1048576), lo})
      e = sint_sub(sint_pos(exp), sint_pos(1075))
      unequal = frac_zero && U32.is_gt(exp, 1)
      JNum{dragon4(neg, m, e, U32.is_even(lo), unequal)}

def double_to_json(w: R.Word64) -> Json:
  R.Word64{+hi, +lo} = w
  neg = Bool.not(U32.is_zero(U32.shrn(hi, 31n)))
  +exp = U32.and(U32.shrn(hi, 20n), 2047)
  +fhi = U32.and(hi, 1048575)
  frac_zero = U32.is_zero(fhi) && U32.is_zero(lo)
  double_to_json_go(U32.is_eq(exp, 2047), U32.is_zero(exp), frac_zero, neg, exp, fhi, lo)

def float_to_json_go(is_max: Bool, is_zexp: Bool, +frac_zero: Bool, neg: Bool, +exp: U32, +frac: U32) -> Json:
  match is_max is_zexp frac_zero:
    case True{} _ False{}: JStr{"NaN"}
    case True{} _ True{}: JStr{Bool.pick(String, neg, "-Infinity", "Infinity")}
    case False{} True{} True{}: JNum{Bool.pick(String, neg, "-0.0", "0")}
    case False{} True{} False{}:
      m = big_from_u32(frac)
      JNum{dragon4(neg, m, sint_neg(149), U32.is_even(frac), False{})}
    case False{} False{} _:
      m = big_from_u32(U32.or(frac, 8388608))
      e = sint_sub(sint_pos(exp), sint_pos(150))
      unequal = frac_zero && U32.is_gt(exp, 1)
      JNum{dragon4(neg, m, e, U32.is_even(frac), unequal)}

def float_to_json(f: F32) -> Json:
  +bits = F32.bits(f)
  neg = Bool.not(U32.is_zero(U32.shrn(bits, 31n)))
  +exp = U32.and(U32.shrn(bits, 23n), 255)
  +frac = U32.and(bits, 8388607)
  float_to_json_go(U32.is_eq(exp, 255), U32.is_zero(exp), U32.is_zero(frac), neg, exp, frac)

# ---------------------------------------------------------------------------
# Exact IEEE 754 binary32 & binary64 decimal parser
# ---------------------------------------------------------------------------

def w64_shl1_add(w: R.Word64, bit: U32) -> R.Word64:
  R.Word64{hi, +lo} = w
  carry = U32.shrn(lo, 31n)
  R.Word64{U32.or(U32.shl(hi), carry), U32.or(U32.shl(lo), bit)}

type IeeeDivSt is Data:
  IeeeDivSt{rem: List<&2, U32>, q: R.Word64}

def ieee_div_step(ge: Bool, r2: List<&2, U32>, den_s: List<&2, U32>, q: R.Word64) -> IeeeDivSt:
  match ge:
    case True{}: IeeeDivSt{big_sub(r2, den_s), w64_shl1_add(q, 1)}
    case False{}: IeeeDivSt{r2, w64_shl1_add(q, 0)}

def ieee_div_loop(fuel: Nat, +den_s: List<&2, U32>, st: IeeeDivSt) -> R.Word64 & List<&2, U32>:
  match fuel st:
    case 0n IeeeDivSt{rem, q}: (q, rem)
    case 1n+p IeeeDivSt{rem, q}:
      +r2 = big_shl1(rem)
      ieee_div_loop(p, den_s, ieee_div_step(Cmp.is_ge(big_cmp(r2, den_s)), r2, den_s, q))

def ieee_div_go(fuel: Nat, rem: List<&2, U32>, den_s: List<&2, U32>, q: R.Word64) -> R.Word64 & List<&2, U32>:
  ieee_div_loop(fuel, den_s, IeeeDivSt{rem, q})

type IeeeScaled is Data:
  IeeeScaled{num: List<&2, U32>, den: List<&2, U32>, q_exp: SInt}

def ieee_need_up(st: IeeeScaled, prec: U32) -> Bool:
  IeeeScaled{num, den, _} = st
  Cmp.is_ge(big_cmp(num, big_shl_bits(den, prec)))

def ieee_adj_up_go(fuel: Nat, go: Bool, st: IeeeScaled, +prec: U32) -> IeeeScaled:
  match fuel go:
    case 0n _: st
    case _ False{}: st
    case 1n+p True{}:
      IeeeScaled{num, den, q_exp} = st
      +next : IeeeScaled = IeeeScaled{num, big_shl1(den), sint_add(q_exp, sint_pos(1))}
      ieee_adj_up_go(p, ieee_need_up(next, prec), next, prec)

def ieee_adj_up(fuel: Nat, +st: IeeeScaled, +prec: U32) -> IeeeScaled:
  ieee_adj_up_go(fuel, ieee_need_up(st, prec), st, prec)

def ieee_need_down(st: IeeeScaled, prec: U32, min_e: SInt) -> Bool:
  IeeeScaled{num, den, q_exp} = st
  sint_is_gt(q_exp, min_e) && Cmp.is_lt(big_cmp(num, big_shl_bits(den, U32.sub(prec, 1))))

def ieee_adj_down_go(fuel: Nat, go: Bool, st: IeeeScaled, +prec: U32, +min_e: SInt) -> IeeeScaled:
  match fuel go:
    case 0n _: st
    case _ False{}: st
    case 1n+p True{}:
      IeeeScaled{num, den, q_exp} = st
      +next : IeeeScaled = IeeeScaled{big_shl1(num), den, sint_sub(q_exp, sint_pos(1))}
      ieee_adj_down_go(p, ieee_need_down(next, prec, min_e), next, prec, min_e)

def ieee_adj_down(fuel: Nat, +st: IeeeScaled, +prec: U32, +min_e: SInt) -> IeeeScaled:
  ieee_adj_down_go(fuel, ieee_need_down(st, prec, min_e), st, prec, min_e)

def ieee_round_cmp(c: Cmp, +q: R.Word64) -> R.Word64:
  match c:
    case GT{}: w64_add(q, R.Word64{0, 1})
    case EQ{}:
      R.Word64{_, lo} = q
      Bool.pick(R.Word64, U32.is_even(lo), q, w64_add(q, R.Word64{0, 1}))
    case LT{}: q

def ieee_round_q(q: R.Word64, rem: List<&2, U32>, den_s: List<&2, U32>) -> R.Word64:
  ieee_round_cmp(big_cmp(big_shl1(rem), den_s), q)

def w64_shr1(w: R.Word64) -> R.Word64:
  R.Word64{+hi, lo} = w
  R.Word64{U32.shr(hi), U32.or(U32.shr(lo), U32.shln(U32.and(hi, 1), 31n))}

def apply_sticky(sticky: Bool, sig0: List<&2, U32>, exp0: SInt) -> List<&2, U32> & SInt:
  match sticky:
    case False{}: (sig0, exp0)
    case True{}: (big_add(big_mul_u32(sig0, 10), [1]), sint_sub(exp0, sint_pos(1)))

def scale_rat10(eneg: Bool, emag: U32, sig: List<&2, U32>) -> List<&2, U32> & List<&2, U32>:
  match eneg:
    case False{}: (big_mul(sig, big_pow10(emag)), [1])
    case True{}: (sig, big_pow10(emag))

def scale_rat2(qneg: Bool, qmag: U32, num0: List<&2, U32>, den0: List<&2, U32>) -> List<&2, U32> & List<&2, U32>:
  match qneg:
    case False{}: (num0, big_shl_bits(den0, qmag))
    case True{}: (big_shl_bits(num0, qmag), den0)

def carry_check(carried: Bool, half_w64: R.Word64, q_rnd: R.Word64, q_exp2: SInt) -> R.Word64 & SInt:
  match carried:
    case True{}: (half_w64, sint_add(q_exp2, sint_pos(1)))
    case False{}: (q_rnd, q_exp2)

type IeeeParts is Data:
  IeeeParts{neg: Bool, exp: U32, frac: R.Word64}

def finish_ieee_normal(overflow: Bool, neg: Bool, ef_mag: U32, q_fin: R.Word64, half_w64: R.Word64) -> Result<&2, &2, String, IeeeParts>:
  match overflow:
    case True{}: Fail{"Floating-point value out of range"}
    case False{}: Done{IeeeParts{neg, ef_mag, w64_sub(q_fin, half_w64)}}

def finish_ieee_ef(ef: SInt, neg: Bool, q_fin: R.Word64, half_w64: R.Word64, emax: U32) -> Result<&2, &2, String, IeeeParts>:
  SInt{ef_neg, +ef_mag} = ef
  finish_ieee_normal(ef_neg || U32.is_ge(ef_mag, emax), neg, ef_mag, q_fin, half_w64)

def finish_ieee_q(is_z: Bool, is_sub: Bool, neg: Bool, q_fin: R.Word64, half_w64: R.Word64,
  q_exp_fin: SInt, prec: U32, bias: U32, emax: U32) -> Result<&2, &2, String, IeeeParts>:
  match is_z is_sub:
    case True{} _: Done{IeeeParts{neg, 0, R.Word64{0, 0}}}
    case False{} True{}: Done{IeeeParts{neg, 0, q_fin}}
    case False{} False{}:
      finish_ieee_ef(sint_add(q_exp_fin, sint_pos(U32.add(U32.sub(prec, 1), bias))), neg, q_fin, half_w64, emax)

def parse_ieee_s5(carried: R.Word64 & SInt, neg: Bool, +half_w64: R.Word64, prec: U32, bias: U32, emax: U32) -> Result<&2, &2, String, IeeeParts>:
  (+q_fin, q_exp_fin) = carried
  finish_ieee_q(is_zero_w64(q_fin), Cmp.is_lt(w64_cmp_u(q_fin, half_w64)), neg, q_fin, half_w64, q_exp_fin, prec, bias, emax)

def parse_ieee_s4(div_res: R.Word64 & List<&2, U32>, den_s: List<&2, U32>, q_exp2: SInt, neg: Bool, +prec: U32, bias: U32, emax: U32) -> Result<&2, &2, String, IeeeParts>:
  (q_raw, rem) = div_res
  +q_rnd = ieee_round_q(q_raw, rem, den_s)
  +top_w64 = Bool.pick(R.Word64, U32.is_eq(prec, 53), R.Word64{2097152, 0}, R.Word64{0, 16777216})
  +half_w64 = w64_shr1(top_w64)
  parse_ieee_s5(carry_check(Cmp.is_eq(w64_cmp_u(q_rnd, top_w64)), half_w64, q_rnd, q_exp2), neg, half_w64, prec, bias, emax)

def parse_ieee_s3(st2: IeeeScaled, neg: Bool, +prec: U32, prec_nat: Nat, bias: U32, emax: U32) -> Result<&2, &2, String, IeeeParts>:
  IeeeScaled{num2, den2, q_exp2} = st2
  +den_s = big_shl_bits(den2, prec)
  parse_ieee_s4(ieee_div_go(prec_nat, num2, den_s, R.Word64{0, 0}), den_s, q_exp2, neg, prec, bias, emax)

def parse_ieee_s2(rat2: List<&2, U32> & List<&2, U32>, q_exp0: SInt, min_e: SInt, neg: Bool, +prec: U32, prec_nat: Nat, bias: U32, emax: U32) -> Result<&2, &2, String, IeeeParts>:
  (num1, den1) = rat2
  st1 = ieee_adj_up(4n, IeeeScaled{num1, den1, q_exp0}, prec)
  parse_ieee_s3(ieee_adj_down(4n, st1, prec, min_e), neg, prec, prec_nat, bias, emax)

def parse_ieee_s1_q(q_exp0: SInt, num0: List<&2, U32>, den0: List<&2, U32>, min_e: SInt, neg: Bool, prec: U32, prec_nat: Nat, bias: U32, emax: U32) -> Result<&2, &2, String, IeeeParts>:
  SInt{+qneg, +qmag} = q_exp0
  parse_ieee_s2(scale_rat2(qneg, qmag, num0, den0), SInt{qneg, qmag}, min_e, neg, prec, prec_nat, bias, emax)

def parse_ieee_s1(rat10: List<&2, U32> & List<&2, U32>, neg: Bool, +prec: U32, prec_nat: Nat, +bias: U32, emax: U32) -> Result<&2, &2, String, IeeeParts>:
  (+num0, +den0) = rat10
  b = sint_sub(sint_pos(big_bitlen(num0)), sint_pos(big_bitlen(den0)))
  +min_e = sint_neg(U32.sub(U32.add(bias, U32.sub(prec, 1)), 1))
  +q0_raw = sint_sub(b, sint_pos(U32.sub(prec, 1)))
  q_exp0 = Bool.pick(SInt, sint_is_lt(q0_raw, min_e), min_e, q0_raw)
  parse_ieee_s1_q(q_exp0, num0, den0, min_e, neg, prec, prec_nat, bias, emax)

def parse_ieee_s0(pair: List<&2, U32> & SInt, neg: Bool, prec: U32, prec_nat: Nat, bias: U32, emax: U32) -> Result<&2, &2, String, IeeeParts>:
  (sig, SInt{eneg, emag}) = pair
  parse_ieee_s1(scale_rat10(eneg, emag, sig), neg, prec, prec_nat, bias, emax)

def parse_ieee_inrange(over: Bool, under: Bool, neg: Bool, digits: String, exp10_raw: SInt, sticky: Bool,
  prec: U32, prec_nat: Nat, bias: U32, emax: U32) -> Result<&2, &2, String, IeeeParts>:
  match over under:
    case True{} _: Fail{"Floating-point value out of range"}
    case False{} True{}: Done{IeeeParts{neg, 0, R.Word64{0, 0}}}
    case False{} False{}:
      parse_ieee_s0(apply_sticky(sticky, big_from_decimal(digits), exp10_raw), neg, prec, prec_nat, bias, emax)

def parse_ieee_parts(d: DecParts, prec: U32, prec_nat: Nat, bias: U32, emax: U32,
  max_dec: U32, min_dec_mag: U32) -> Result<&2, &2, String, IeeeParts>:
  match d:
    case DecParts{neg, SNil{}, _, _}: Done{IeeeParts{neg, 0, R.Word64{0, 0}}}
    case DecParts{neg, +digits, +exp10_raw, sticky}:
      nd = str_len_u32(digits)
      +sci_exp = sint_add(exp10_raw, sint_pos(U32.sub(nd, 1)))
      parse_ieee_inrange(
        sint_is_gt(sci_exp, sint_pos(max_dec)),
        sint_is_lt(sci_exp, sint_neg(min_dec_mag)),
        neg, digits, exp10_raw, sticky, prec, prec_nat, bias, emax)

def pack_double(triple: IeeeParts) -> R.Word64:
  IeeeParts{neg, exp, R.Word64{fhi, flo}} = triple
  sign_bit = Bool.pick(U32, neg, 2147483648, 0)
  R.Word64{U32.or(sign_bit, U32.or(U32.shln(exp, 20n), fhi)), flo}

def pack_float(triple: IeeeParts) -> F32:
  IeeeParts{neg, exp, R.Word64{_, flo}} = triple
  sign_bit = Bool.pick(U32, neg, 2147483648, 0)
  bits = U32.or(sign_bit, U32.or(U32.shln(exp, 23n), flo))
  Maybe.default(&2, F32, R.get_float(R.W32{bits}), 0.0)

def parse_double_str(s: String) -> Result<&2, &2, String, R.Word64>:
  do Result<&2, &2, String, R.Word64>:
    d : DecParts <- parse_decimal(s)
    t : IeeeParts <- parse_ieee_parts(d, 53, 53n, 1023, 2047, 309, 326)
    return pack_double(t)

def parse_float_str(s: String) -> Result<&2, &2, String, F32>:
  do Result<&2, &2, String, F32>:
    d : DecParts <- parse_decimal(s)
    t : IeeeParts <- parse_ieee_parts(d, 24, 24n, 127, 255, 39, 47)
    return pack_float(t)

def json_to_double(j: Json) -> Result<&2, &2, String, R.Word64>:
  match j:
    case JNum{raw}: parse_double_str(raw)
    case JStr{"NaN"}: Done{R.Word64{2146959360, 0}}
    case JStr{"Infinity"}: Done{R.Word64{2146435072, 0}}
    case JStr{"-Infinity"}: Done{R.Word64{4293918720, 0}}
    case JStr{s}: parse_double_str(s)
    case _: Fail{"Expected JSON number or float string for double field"}

def json_to_float(j: Json) -> Result<&2, &2, String, F32>:
  match j:
    case JNum{raw}: parse_float_str(raw)
    case JStr{"NaN"}: Done{Maybe.default(&2, F32, R.get_float(R.W32{2143289344}), 0.0)}
    case JStr{"Infinity"}: Done{Maybe.default(&2, F32, R.get_float(R.W32{2139095040}), 0.0)}
    case JStr{"-Infinity"}: Done{Maybe.default(&2, F32, R.get_float(R.W32{4286578688}), 0.0)}
    case JStr{s}: parse_float_str(s)
    case _: Fail{"Expected JSON number or float string for float field"}

# ---------------------------------------------------------------------------
# Base64 (standard output with padding; standard + URL-safe with/without pad input)
# ---------------------------------------------------------------------------

def b64_chr_go(+v: U32, up: Bool, low: Bool, dig: Bool, plus: Bool) -> Char:
  match up low dig plus:
    case True{} _ _ _: Chr{U32.add(65, v)}
    case _ True{} _ _: Chr{U32.add(71, v)}
    case _ _ True{} _: Chr{U32.sub(v, 4)}
    case _ _ _ True{}: '+'
    case _ _ _ _: '/'

def b64_chr(+v: U32) -> Char:
  b64_chr_go(v, U32.is_lt(v, 26), U32.is_lt(v, 52), U32.is_lt(v, 62), U32.is_eq(v, 62))

def b64_enc_go(bs: List<&2, U32>, acc: String) -> String:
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
    case Con{+a, Con{+b, Con{+c, rest}}}:
      c0 = b64_chr(U32.shrn(a, 2n))
      c1 = b64_chr(U32.or(U32.shln(U32.and(a, 3), 4n), U32.shrn(b, 4n)))
      c2 = b64_chr(U32.or(U32.shln(U32.and(b, 15), 2n), U32.shrn(c, 6n)))
      c3 = b64_chr(U32.and(c, 63))
      b64_enc_go(rest, SCon{c3, SCon{c2, SCon{c1, SCon{c0, acc}}}})

def bytes_to_json(bs: List<&2, U32>) -> Json:
  JStr{b64_enc_go(bs, "")}

def b64_val_go(+x: U32, up: Bool, low: Bool, dig: Bool) -> U32:
  match up low dig:
    case True{} _ _: U32.sub(x, 65)
    case _ True{} _: U32.sub(x, 71)
    case _ _ True{}: U32.add(x, 4)
    case _ _ _: 66

def b64_val(+x: U32) -> U32:
  match x:
    case 43: 62
    case 45: 62
    case 47: 63
    case 95: 63
    case 61: 64
    case c: b64_val_go(c, is_upper(c), is_lower(c), is_digit(c))

type B64St is Data:
  B64St{acc: U32, bits: U32, dcount: U32, pcount: U32, ok: Bool, out: List<&2, U32>}

def b64_emit_byte(emit: Bool, +a1: U32, +b1: U32, dn: U32, out: List<&2, U32>) -> B64St:
  match emit:
    case True{}:
      +b2 = U32.sub(b1, 8)
      byte = U32.and(U32.shrn(a1, U32.to_nat(b2)), 255)
      B64St{a1, b2, U32.add(dn, 1), 0, True{}, Con{byte, out}}
    case False{}:
      B64St{a1, b1, U32.add(dn, 1), 0, True{}, out}

def b64_step_kind(is_pad: Bool, is_bad: Bool, pn_zero: Bool, acc: U32, bits: U32, dn: U32, +pn: U32, out: List<&2, U32>, v: U32) -> B64St:
  match is_pad is_bad pn_zero:
    case _ True{} _: B64St{acc, bits, dn, pn, False{}, out}
    case True{} False{} _: B64St{acc, bits, dn, U32.add(pn, 1), U32.is_lt(pn, 2), out}
    case False{} False{} False{}: B64St{acc, bits, dn, pn, False{}, out}
    case False{} False{} True{}:
      +a1 = U32.or(U32.shln(acc, 6n), v)
      +b1 = U32.add(bits, 6)
      b64_emit_byte(U32.is_ge(b1, 8), a1, b1, dn, out)

def b64_step(st: B64St, +v: U32) -> B64St:
  match st:
    case B64St{acc, bits, dn, pn, False{}, out}: B64St{acc, bits, dn, pn, False{}, out}
    case B64St{acc, bits, dn, +pn, True{}, out}: b64_step_kind(U32.is_eq(v, 64), U32.is_ge(v, 65), U32.is_zero(pn), acc, bits, dn, pn, out, v)

def b64_finish_if(valid: Bool, out: List<&2, U32>) -> Result<&2, &2, String, List<&2, U32>>:
  match valid:
    case True{}: Done{List.reverse(&2, U32, out)}
    case False{}: Fail{"Invalid base64 encoding for bytes field"}

def b64_finish(st: B64St) -> Result<&2, &2, String, List<&2, U32>>:
  B64St{_, _, dn, +pn, ok, out} = st
  +rem = U32.mod(dn, 4)
  valid_pad = Bool.pick(Bool, U32.is_zero(pn),
    Bool.not(U32.is_eq(rem, 1)),
    (U32.is_eq(rem, 2) && U32.is_eq(pn, 2)) || (U32.is_eq(rem, 3) && U32.is_eq(pn, 1)))
  b64_finish_if(ok && valid_pad, out)

def b64_dec_go(s: String, st: B64St) -> Result<&2, &2, String, List<&2, U32>>:
  match s:
    case SNil{}: b64_finish(st)
    case SCon{Chr{c}, rest}: b64_dec_go(rest, b64_step(st, b64_val(c)))

def json_to_bytes(j: Json) -> Result<&2, &2, String, List<&2, U32>>:
  match j:
    case JStr{s}: b64_dec_go(s, B64St{0, 0, 0, 0, True{}, Nil{}})
    case _: Fail{"Expected base64 JSON string for bytes field"}

# ---------------------------------------------------------------------------
# Well-Known Type helpers: Timestamp, Duration, FieldMask
# ---------------------------------------------------------------------------

def format_frac_go(z: Bool, ms: Bool, us: Bool, nanos: U32) -> String:
  match z ms us:
    case True{} _ _: ""
    case False{} True{} _: "." ++ pad_zero(U32.div(nanos, 1000000), 3)
    case False{} False{} True{}: "." ++ pad_zero(U32.div(nanos, 1000), 6)
    case False{} False{} False{}: "." ++ pad_zero(nanos, 9)

def format_frac_nanos(+nanos: U32) -> String:
  format_frac_go(
    U32.is_zero(nanos),
    U32.is_zero(U32.mod(nanos, 1000000)),
    U32.is_zero(U32.mod(nanos, 1000)),
    nanos)

# 64-bit unsigned division by 86400 (returns quotient <= 3652058 as U32 and rem < 86400)
# 2^32 = 49710 * 86400 + 23296
def div_mod_86400(w: R.Word64) -> U32 & U32:
  R.Word64{+hi, +lo} = w
  lo_q = U32.div(lo, 86400)
  lo_r = U32.mod(lo, 86400)
  +rem_sum = U32.add(U32.mul(hi, 23296), lo_r)
  q = U32.add(U32.add(U32.mul(hi, 49710), lo_q), U32.div(rem_sum, 86400))
  r = U32.mod(rem_sum, 86400)
  (q, r)

# Multiply u32 <= 3652058 by 86400 into Word64 (86400 = 1 * 65536 + 20864)
def mul_86400_w64(+days: U32) -> R.Word64:
  +d_hi = U32.shrn(days, 16n)
  +d_lo = U32.and(days, 65535)
  +p0 = U32.mul(d_lo, 20864)
  +p1 = U32.add(U32.add(d_lo, U32.mul(d_hi, 20864)), U32.shrn(p0, 16n))
  lo = U32.or(U32.shln(U32.and(p1, 65535), 16n), U32.and(p0, 65535))
  hi = U32.add(d_hi, U32.shrn(p1, 16n))
  R.Word64{hi, lo}

# Offset from 0001-01-01T00:00:00Z to 1970-01-01T00:00:00Z is 62135596800 seconds
# 62135596800 = 14 * 2^32 + 2006054656
def epoch_offset_w64() -> R.Word64:
  R.Word64{14, 2006054656}

# Max seconds since 0001-01-01T00:00:00Z: 9999-12-31T23:59:59Z = 315537897599
# 315537897599 = 73 * 2^32 + 2005284991
def max_ts_offset_w64() -> R.Word64:
  R.Word64{73, 2005284991}

def format_timestamp_pair(pair: U32 & U32, nanos: U32) -> Json:
  (days0, +sod) = pair
  +z = U32.add(days0, 306)
  +era = U32.div(z, 146097)
  +doe = U32.mod(z, 146097)
  +yoe = U32.div(U32.sub(U32.add(U32.sub(doe, U32.div(doe, 1460)), U32.div(doe, 36524)), U32.div(doe, 146096)), 365)
  +y = U32.add(yoe, U32.mul(era, 400))
  +doy = U32.sub(doe, U32.sub(U32.add(U32.mul(365, yoe), U32.div(yoe, 4)), U32.div(yoe, 100)))
  +mp = U32.div(U32.add(U32.mul(5, doy), 2), 153)
  d = U32.add(U32.sub(doy, U32.div(U32.add(U32.mul(153, mp), 2), 5)), 1)
  +m = Bool.pick(U32, U32.is_lt(mp, 10), U32.add(mp, 3), U32.sub(mp, 9))
  year = Bool.pick(U32, U32.is_le(m, 2), U32.add(y, 1), y)
  hh = U32.div(sod, 3600)
  +rem_m = U32.mod(sod, 3600)
  mm = U32.div(rem_m, 60)
  ss = U32.mod(rem_m, 60)
  s = pad_zero(year, 4) ++ "-" ++ pad_zero(m, 2) ++ "-" ++ pad_zero(d, 2)
    ++ "T" ++ pad_zero(hh, 2) ++ ":" ++ pad_zero(mm, 2) ++ ":" ++ pad_zero(ss, 2)
    ++ format_frac_nanos(nanos) ++ "Z"
  JStr{s}

def format_timestamp(seconds: R.Word64, nanos: U32) -> Json:
  format_timestamp_pair(div_mod_86400(w64_add(seconds, epoch_offset_w64())), nanos)

def is_leap_year(+y: U32) -> Bool:
  U32.is_zero(U32.mod(y, 4)) && (Bool.not(U32.is_zero(U32.mod(y, 100))) || U32.is_zero(U32.mod(y, 400)))

def days_in_month(y: U32, m: U32) -> U32:
  match m:
    case 1: 31
    case 2: Bool.pick(U32, is_leap_year(y), 29, 28)
    case 3: 31
    case 4: 30
    case 5: 31
    case 6: 30
    case 7: 31
    case 8: 31
    case 9: 30
    case 10: 31
    case 11: 30
    case 12: 31
    case _: 0

type U32Rest is Data:
  U32Rest{value: U32, rest: String}

type TzOff is Data:
  TzOff{neg: Bool, seconds: U32}

type SecNanos is Data:
  SecNanos{seconds: R.Word64, nanos: U32}

def take_n_digits_step(ok: Bool, acc: U32, c: U32) -> Result<&2, &2, String, U32>:
  match ok:
    case True{}: Done{U32.add(U32.mul(acc, 10), U32.sub(c, 48))}
    case False{}: Fail{"Expected digit in timestamp"}

def take_n_digits_loop(s: String, n: Nat, state: Result<&2, &2, String, U32>) -> Result<&2, &2, String, U32Rest>:
  match s n state:
    case _ _ Fail{e}: Fail{e}
    case rest 0n Done{acc}: Done{U32Rest{acc, rest}}
    case SCon{Chr{+c}, rest} 1n+p Done{acc}: take_n_digits_loop(rest, p, take_n_digits_step(is_digit(c), acc, c))
    case SNil{} _ _: Fail{"Unexpected end of timestamp"}

def take_n_digits_go(s: String, n: Nat, acc: U32) -> Result<&2, &2, String, U32Rest>:
  take_n_digits_loop(s, n, Done{acc})

def expect_chr_if(ok: Bool, rest: String) -> Result<&2, &2, String, String>:
  match ok:
    case True{}: Done{rest}
    case False{}: Fail{"Unexpected separator in timestamp"}

def expect_chr(s: String, want: U32) -> Result<&2, &2, String, String>:
  match s:
    case SCon{Chr{c}, rest}: expect_chr_if(U32.is_eq(c, want), rest)
    case SNil{}: Fail{"Unexpected end of timestamp"}

def scale_nanos(fuel: Nat, done: Bool, n: U32, val: U32) -> U32:
  match fuel done:
    case 0n _: val
    case _ True{}: val
    case 1n+p False{}:
      +next = U32.sub(n, 1)
      scale_nanos(p, U32.is_zero(next), next, U32.mul(val, 10))

type TsFracSt is Data:
  TsFracRun{cnt: U32, acc: U32}
  TsFracEnd{out: U32Rest}

def ts_frac_step(is_d: Bool, under9: Bool, cnt_z: Bool, c: U32, rest: String, +cnt: U32, acc: U32) -> Result<&2, &2, String, TsFracSt>:
  match is_d under9 cnt_z:
    case True{} True{} _: Done{TsFracRun{U32.add(cnt, 1), U32.add(U32.mul(acc, 10), U32.sub(c, 48))}}
    case True{} False{} _: Fail{"Timestamp fractional seconds exceed 9 digits"}
    case False{} _ True{}: Fail{"Missing fractional digits in timestamp"}
    case False{} _ False{}:
      +pad = U32.sub(9, cnt)
      Done{TsFracEnd{U32Rest{scale_nanos(10n, U32.is_zero(pad), pad, acc), SCon{Chr{c}, rest}}}}

def parse_ts_frac_loop(s: String, state: Result<&2, &2, String, TsFracSt>) -> Result<&2, &2, String, U32Rest>:
  match s state:
    case _ Fail{e}: Fail{e}
    case _ Done{TsFracEnd{out}}: Done{out}
    case SNil{} Done{TsFracRun{_, _}}: Fail{"Missing timezone in timestamp"}
    case SCon{Chr{+c}, +rest} Done{TsFracRun{+cnt, acc}}:
      parse_ts_frac_loop(rest, ts_frac_step(is_digit(c), U32.is_lt(cnt, 9), U32.is_zero(cnt), c, rest, cnt, acc))

def parse_ts_frac_go(s: String, cnt: U32, acc: U32) -> Result<&2, &2, String, U32Rest>:
  parse_ts_frac_loop(s, Done{TsFracRun{cnt, acc}})

def parse_ts_frac(s: String) -> Result<&2, &2, String, U32Rest>:
  match s:
    case SCon{'.', rest}: parse_ts_frac_go(rest, 0, 0)
    case other: Done{U32Rest{0, other}}

def finish_tz(ok: Bool, neg: Bool, hh: U32, mm: U32) -> Result<&2, &2, String, TzOff>:
  match ok:
    case True{}: Done{TzOff{neg, U32.add(U32.mul(hh, 3600), U32.mul(mm, 60))}}
    case False{}: Fail{"Invalid timezone offset in timestamp"}

def parse_ts_tz_off2(neg: Bool, +hh: U32, p2: U32Rest) -> Result<&2, &2, String, TzOff>:
  U32Rest{+mm, r3} = p2
  finish_tz(String.is_empty(r3) && U32.is_le(hh, 23) && U32.is_le(mm, 59), neg, hh, mm)

def parse_ts_tz_off1(neg: Bool, p1: U32Rest) -> Result<&2, &2, String, TzOff>:
  U32Rest{hh, r1} = p1
  do Result<&2, &2, String, TzOff>:
    r2 : String <- expect_chr(r1, 58)
    p2 : U32Rest <- take_n_digits_go(r2, 2n, 0)
    parse_ts_tz_off2(neg, hh, p2)

def parse_ts_tz_off(neg: Bool, rest: String) -> Result<&2, &2, String, TzOff>:
  do Result<&2, &2, String, TzOff>:
    p1 : U32Rest <- take_n_digits_go(rest, 2n, 0)
    parse_ts_tz_off1(neg, p1)

def parse_ts_tz(s: String) -> Result<&2, &2, String, TzOff>:
  match s:
    case "Z": Done{TzOff{False{}, 0}}
    case SCon{'+', rest}: parse_ts_tz_off(False{}, rest)
    case SCon{'-', rest}: parse_ts_tz_off(True{}, rest)
    case _: Fail{"Invalid timezone suffix in timestamp"}

def check_ts_utc(ok: Bool, utc: R.Word64) -> Result<&2, &2, String, R.Word64>:
  match ok:
    case True{}: Done{w64_sub(utc, epoch_offset_w64())}
    case False{}: Fail{"Timestamp out of range"}

def apply_tz_pos(underflow: Bool, local_w64: R.Word64, tz_w64: R.Word64) -> Result<&2, &2, String, R.Word64>:
  match underflow:
    case True{}: Fail{"Timestamp out of range"}
    case False{}:
      +utc = w64_sub(local_w64, tz_w64)
      check_ts_utc(Cmp.is_le(w64_cmp_u(utc, max_ts_offset_w64())), utc)

def apply_tz_and_check(+local_w64: R.Word64, tz_neg: Bool, tz_sec: U32) -> Result<&2, &2, String, R.Word64>:
  match tz_neg:
    case False{}:
      +tz_w64 : R.Word64 = R.Word64{0, tz_sec}
      apply_tz_pos(Cmp.is_lt(w64_cmp_u(local_w64, tz_w64)), local_w64, tz_w64)
    case True{}:
      +utc = w64_add(local_w64, R.Word64{0, tz_sec})
      check_ts_utc(Cmp.is_le(w64_cmp_u(utc, max_ts_offset_w64())), utc)

def build_timestamp(valid: Bool, +year: U32, +mon: U32, day: U32, hh: U32, mm: U32, ss: U32,
  nanos: U32, tz_neg: Bool, tz_sec: U32) -> Result<&2, &2, String, SecNanos>:
  match valid:
    case False{}: Fail{"Timestamp date or time component out of range"}
    case True{}:
      +y = Bool.pick(U32, U32.is_le(mon, 2), U32.sub(year, 1), year)
      era = U32.div(y, 400)
      +yoe = U32.mod(y, 400)
      mp = Bool.pick(U32, U32.is_gt(mon, 2), U32.sub(mon, 3), U32.add(mon, 9))
      doy = U32.sub(U32.add(U32.div(U32.add(U32.mul(153, mp), 2), 5), day), 1)
      doe = U32.add(U32.sub(U32.add(U32.mul(yoe, 365), U32.div(yoe, 4)), U32.div(yoe, 100)), doy)
      days_since_0001 = U32.sub(U32.add(U32.mul(era, 146097), doe), 306)
      sod = U32.add(U32.add(U32.mul(hh, 3600), U32.mul(mm, 60)), ss)
      local_w64 = w64_add(mul_86400_w64(days_since_0001), R.Word64{0, sod})
      do Result<&2, &2, String, SecNanos>:
        utc : R.Word64 <- apply_tz_and_check(local_w64, tz_neg, tz_sec)
        return SecNanos{utc, nanos}

def parse_ts_s8(+year: U32, +mon: U32, +day: U32, +hh: U32, +mm: U32, +ss: U32, nanos: U32, p8: TzOff) -> Result<&2, &2, String, SecNanos>:
  TzOff{tz_neg, tz_sec} = p8
  valid = U32.is_ge(year, 1) && U32.is_le(year, 9999)
    && U32.is_ge(mon, 1) && U32.is_le(mon, 12)
    && U32.is_ge(day, 1) && U32.is_le(day, days_in_month(year, mon))
    && U32.is_le(hh, 23) && U32.is_le(mm, 59) && U32.is_le(ss, 59)
  build_timestamp(valid, year, mon, day, hh, mm, ss, nanos, tz_neg, tz_sec)

def parse_ts_s7(year: U32, mon: U32, day: U32, hh: U32, mm: U32, ss: U32, p7: U32Rest) -> Result<&2, &2, String, SecNanos>:
  U32Rest{nanos, r12} = p7
  do Result<&2, &2, String, SecNanos>:
    p8 : TzOff <- parse_ts_tz(r12)
    parse_ts_s8(year, mon, day, hh, mm, ss, nanos, p8)

def parse_ts_s6(year: U32, mon: U32, day: U32, hh: U32, mm: U32, p6: U32Rest) -> Result<&2, &2, String, SecNanos>:
  U32Rest{ss, r11} = p6
  do Result<&2, &2, String, SecNanos>:
    p7 : U32Rest <- parse_ts_frac(r11)
    parse_ts_s7(year, mon, day, hh, mm, ss, p7)

def parse_ts_s5(year: U32, mon: U32, day: U32, hh: U32, p5: U32Rest) -> Result<&2, &2, String, SecNanos>:
  U32Rest{mm, r9} = p5
  do Result<&2, &2, String, SecNanos>:
    r10 : String <- expect_chr(r9, 58)
    p6 : U32Rest <- take_n_digits_go(r10, 2n, 0)
    parse_ts_s6(year, mon, day, hh, mm, p6)

def parse_ts_s4(year: U32, mon: U32, day: U32, p4: U32Rest) -> Result<&2, &2, String, SecNanos>:
  U32Rest{hh, r7} = p4
  do Result<&2, &2, String, SecNanos>:
    r8 : String <- expect_chr(r7, 58)
    p5 : U32Rest <- take_n_digits_go(r8, 2n, 0)
    parse_ts_s5(year, mon, day, hh, p5)

def parse_ts_s3(year: U32, mon: U32, p3: U32Rest) -> Result<&2, &2, String, SecNanos>:
  U32Rest{day, r5} = p3
  do Result<&2, &2, String, SecNanos>:
    r6 : String <- expect_chr(r5, 84)
    p4 : U32Rest <- take_n_digits_go(r6, 2n, 0)
    parse_ts_s4(year, mon, day, p4)

def parse_ts_s2(year: U32, p2: U32Rest) -> Result<&2, &2, String, SecNanos>:
  U32Rest{mon, r3} = p2
  do Result<&2, &2, String, SecNanos>:
    r4 : String <- expect_chr(r3, 45)
    p3 : U32Rest <- take_n_digits_go(r4, 2n, 0)
    parse_ts_s3(year, mon, p3)

def parse_ts_s1(p1: U32Rest) -> Result<&2, &2, String, SecNanos>:
  U32Rest{year, r1} = p1
  do Result<&2, &2, String, SecNanos>:
    r2 : String <- expect_chr(r1, 45)
    p2 : U32Rest <- take_n_digits_go(r2, 2n, 0)
    parse_ts_s2(year, p2)

def parse_timestamp_str(s: String) -> Result<&2, &2, String, SecNanos>:
  do Result<&2, &2, String, SecNanos>:
    p1 : U32Rest <- take_n_digits_go(s, 4n, 0)
    parse_ts_s1(p1)

def parse_timestamp(j: Json) -> Result<&2, &2, String, SecNanos>:
  match j:
    case JStr{s}: parse_timestamp_str(s)
    case _: Fail{"Expected RFC 3339 string for google.protobuf.Timestamp"}

# Duration: max abs seconds = 315576000000 = 73 * 2^32 + 2043387392
def max_dur_w64() -> R.Word64:
  R.Word64{73, 2043387392}

def format_duration(+seconds: R.Word64, +nanos: U32) -> Json:
  +neg_s = w64_is_neg(seconds)
  +neg_n = U32.is_ge(nanos, 2147483648)
  neg = neg_s || neg_n
  abs_s = Bool.pick(R.Word64, neg_s, w64_neg(seconds), seconds)
  abs_n = Bool.pick(U32, neg_n, U32.sub(0, nanos), nanos)
  sign = Bool.pick(String, neg, "-", "")
  JStr{sign ++ format_uint64(abs_s) ++ format_frac_nanos(abs_n) ++ "s"}

type DurFracSt is Data:
  DurFracSt{cnt: U32, acc: U32}

def parse_dur_frac_end(cnt_z: Bool, cnt: U32, acc: U32) -> Result<&2, &2, String, U32>:
  match cnt_z:
    case True{}: Fail{"Missing fractional digits in duration"}
    case False{}:
      +pad = U32.sub(9, cnt)
      Done{scale_nanos(10n, U32.is_zero(pad), pad, acc)}

def parse_dur_frac_step(is_d: Bool, under9: Bool, is_z: Bool, c: U32, cnt: U32, acc: U32) -> Result<&2, &2, String, DurFracSt>:
  match is_d under9 is_z:
    case False{} _ _: Fail{"Invalid character in duration fraction"}
    case True{} True{} _: Done{DurFracSt{U32.add(cnt, 1), U32.add(U32.mul(acc, 10), U32.sub(c, 48))}}
    case True{} False{} True{}: Done{DurFracSt{cnt, acc}}
    case True{} False{} False{}: Fail{"Duration fractional seconds exceed nanosecond precision"}

def parse_dur_frac_loop(s: String, state: Result<&2, &2, String, DurFracSt>) -> Result<&2, &2, String, U32>:
  match s state:
    case _ Fail{e}: Fail{e}
    case "s" Done{DurFracSt{+cnt, acc}}: parse_dur_frac_end(U32.is_zero(cnt), cnt, acc)
    case SCon{Chr{+c}, rest} Done{DurFracSt{+cnt, acc}}:
      parse_dur_frac_loop(rest, parse_dur_frac_step(is_digit(c), U32.is_lt(cnt, 9), U32.is_eq(c, 48), c, cnt, acc))
    case SNil{} Done{_}: Fail{"Duration must end with 's'"}

def parse_dur_frac(s: String, cnt: U32, acc: U32) -> Result<&2, &2, String, U32>:
  parse_dur_frac_loop(s, Done{DurFracSt{cnt, acc}})

type DurIntSt is Data:
  DurIntSt{saw: Bool, cur: Maybe<&2, R.Word64>}

def parse_dur_int_step(ok: Bool, c: U32, w: R.Word64) -> Result<&2, &2, String, DurIntSt>:
  match ok:
    case True{}: Done{DurIntSt{True{}, w64_mul10_add(w, U32.sub(c, 48))}}
    case False{}: Fail{"Invalid character in duration"}

def parse_dur_int_loop(s: String, state: Result<&2, &2, String, DurIntSt>) -> Result<&2, &2, String, SecNanos>:
  match s state:
    case _ Fail{e}: Fail{e}
    case _ Done{DurIntSt{_, None{}}}: Fail{"Duration seconds out of range"}
    case "s" Done{DurIntSt{True{}, Some{w}}}: Done{SecNanos{w, 0}}
    case "s" Done{DurIntSt{False{}, Some{_}}}: Fail{"Missing seconds in duration"}
    case SCon{'.', _} Done{DurIntSt{False{}, Some{_}}}: Fail{"Missing seconds before '.' in duration"}
    case SCon{'.', rest} Done{DurIntSt{True{}, Some{w}}}:
      do Result<&2, &2, String, SecNanos>:
        nanos : U32 <- parse_dur_frac(rest, 0, 0)
        return SecNanos{w, nanos}
    case SCon{Chr{+c}, rest} Done{DurIntSt{_, Some{w}}}:
      parse_dur_int_loop(rest, parse_dur_int_step(is_digit(c), c, w))
    case SNil{} Done{_}: Fail{"Duration must end with 's'"}

def parse_dur_int(s: String, saw: Bool, cur: Maybe<&2, R.Word64>) -> Result<&2, &2, String, SecNanos>:
  parse_dur_int_loop(s, Done{DurIntSt{saw, cur}})

def finish_duration_go(ok: Bool, neg: Bool, abs_s: R.Word64, abs_n: U32) -> Result<&2, &2, String, SecNanos>:
  match ok neg:
    case False{} _: Fail{"Duration seconds out of range [-315576000000, 315576000000]"}
    case True{} False{}: Done{SecNanos{abs_s, abs_n}}
    case True{} True{}: Done{SecNanos{w64_neg(abs_s), U32.sub(0, abs_n)}}

def finish_duration(neg: Bool, pair: SecNanos) -> Result<&2, &2, String, SecNanos>:
  SecNanos{+abs_s, abs_n} = pair
  finish_duration_go(Cmp.is_le(w64_cmp_u(abs_s, max_dur_w64())), neg, abs_s, abs_n)

def parse_duration_str(s: String) -> Result<&2, &2, String, SecNanos>:
  match s:
    case SCon{'-', rest}:
      do Result<&2, &2, String, SecNanos>:
        p : SecNanos <- parse_dur_int(rest, False{}, Some{R.Word64{0, 0}})
        finish_duration(True{}, p)
    case other:
      do Result<&2, &2, String, SecNanos>:
        p : SecNanos <- parse_dur_int(other, False{}, Some{R.Word64{0, 0}})
        finish_duration(False{}, p)

def parse_duration(j: Json) -> Result<&2, &2, String, SecNanos>:
  match j:
    case JStr{s}: parse_duration_str(s)
    case _: Fail{"Expected duration string for google.protobuf.Duration"}

# FieldMask snake_case <-> lowerCamelCase
def snake_to_camel_go(s: String, cap: Bool, acc: String) -> String:
  match s:
    case SNil{}: String.reverse(acc)
    case SCon{'_', rest}: snake_to_camel_go(rest, True{}, acc)
    case SCon{Chr{+c}, rest}:
      out_c = Bool.pick(U32, cap && is_lower(c), U32.sub(c, 32), c)
      snake_to_camel_go(rest, False{}, SCon{Chr{out_c}, acc})

def snake_to_camel(s: String) -> String:
  snake_to_camel_go(s, False{}, "")

def camel_to_snake_go(s: String, prev_dot: Bool, +acc: String) -> Result<&2, &2, String, String>:
  match s prev_dot:
    case SNil{} True{}: Fail{"FieldMask path must not have empty segment"}
    case SNil{} False{}: Done{String.reverse(acc)}
    case SCon{'_', _} _: Fail{"FieldMask JSON path must not contain '_'"}
    case SCon{'.', _} True{}: Fail{"FieldMask path must not have empty segment"}
    case SCon{'.', rest} False{}: camel_to_snake_go(rest, True{}, SCon{'.', acc})
    case SCon{Chr{+c}, rest} _:
      next = Bool.pick(String, is_upper(c), SCon{Chr{U32.add(c, 32)}, SCon{'_', acc}}, SCon{Chr{c}, acc})
      camel_to_snake_go(rest, False{}, next)

def format_field_mask_go(xs: List<&2, String>, acc: List<&2, String>) -> String:
  match xs:
    case Nil{}: String.join(List.reverse(&2, String, acc), ",")
    case Con{p, t}: format_field_mask_go(t, Con{snake_to_camel(p), acc})

def format_field_mask(paths: List<&2, String>) -> Json:
  JStr{format_field_mask_go(paths, Nil{})}

def push_mask_item(res: Result<&2, &2, String, String>, acc: List<&2, String>) -> Result<&2, &2, String, List<&2, String>>:
  match res:
    case Fail{e}: Fail{e}
    case Done{sn}: Done{Con{sn, acc}}

def parse_mask_one(empty: Bool, p: String, acc: List<&2, String>) -> Result<&2, &2, String, List<&2, String>>:
  match empty:
    case True{}: Fail{"Empty path in FieldMask"}
    case False{}: push_mask_item(camel_to_snake_go(p, True{}, ""), acc)

def parse_field_mask_loop(parts: List<&2, String>, state: Result<&2, &2, String, List<&2, String>>) -> Result<&2, &2, String, List<&2, String>>:
  match parts state:
    case _ Fail{e}: Fail{e}
    case Nil{} Done{acc}: Done{List.reverse(&2, String, acc)}
    case Con{+p, t} Done{acc}: parse_field_mask_loop(t, parse_mask_one(String.is_empty(p), p, acc))

def parse_field_mask_list(parts: List<&2, String>, acc: List<&2, String>) -> Result<&2, &2, String, List<&2, String>>:
  parse_field_mask_loop(parts, Done{acc})

def parse_field_mask(j: Json) -> Result<&2, &2, String, List<&2, String>>:
  match j:
    case JStr{""}: Done{Nil{}}
    case JStr{s}: parse_field_mask_list(String.split(s, ','), Nil{})
    case _: Fail{"Expected string for google.protobuf.FieldMask"}

# ---------------------------------------------------------------------------
# Generated message JSON indexing, reading, and emitting helpers
# ---------------------------------------------------------------------------

def expect_object(j: Json) -> Result<&2, &2, String, List<&2, JEntry>>:
  match j:
    case JObj{entries}: Done{entries}
    case _: Fail{"Expected JSON object"}

def expect_empty_object(ignore_unknown: Bool, j: Json) -> Result<&2, &2, String, Unit>:
  match ignore_unknown j:
    case _ JObj{Nil{}}: Done{Unit{}}
    case True{} JObj{Con{_, _}}: Done{Unit{}}
    case False{} JObj{Con{JEntry{k, _}, _}}: Fail{"Unknown field in Empty: " ++ k}
    case _ _: Fail{"Expected JSON object for google.protobuf.Empty"}

# Binary-trie index from U32 bucket key to list of (field_name, Json) entries.
type JsonIndex is Data:
  JEmptyIndex{}
  JNode{here: List<&2, JEntry>, even: JsonIndex, odd: JsonIndex}

def jidx_even(k: U32) -> Bool:
  U32.is_zero(U32.and(k, 1))

def jidx_here(item: JEntry, idx: JsonIndex) -> JsonIndex:
  match idx:
    case JEmptyIndex{}: JNode{[item], JEmptyIndex{}, JEmptyIndex{}}
    case JNode{here, ev, od}: JNode{Con{item, here}, ev, od}

def jidx_put_go(fuel: Nat, done: Bool, is_ev: Bool, key: U32, item: JEntry, idx: JsonIndex) -> JsonIndex:
  match fuel:
    case 0n: idx
    case 1n+p:
      match done:
        case True{}: jidx_here(item, idx)
        case False{}:
          match is_ev:
            case True{}:
              match idx:
                case JEmptyIndex{}:
                  +next = U32.shr(key)
                  JNode{Nil{}, jidx_put_go(p, U32.is_zero(next), jidx_even(next), next, item, JEmptyIndex{}), JEmptyIndex{}}
                case JNode{here, ev, od}:
                  +next = U32.shr(key)
                  JNode{here, jidx_put_go(p, U32.is_zero(next), jidx_even(next), next, item, ev), od}
            case False{}:
              match idx:
                case JEmptyIndex{}:
                  +next = U32.shr(key)
                  JNode{Nil{}, JEmptyIndex{}, jidx_put_go(p, U32.is_zero(next), jidx_even(next), next, item, JEmptyIndex{})}
                case JNode{here, ev, od}:
                  +next = U32.shr(key)
                  JNode{here, ev, jidx_put_go(p, U32.is_zero(next), jidx_even(next), next, item, od)}

def jidx_put(+key: U32, item: JEntry, idx: JsonIndex) -> JsonIndex:
  jidx_put_go(32n, U32.is_zero(key), jidx_even(key), key, item, idx)

def jidx_step_if(is_unk: Bool, bucket_key: U32, ignore_unknown: Bool, k: String, v: Json, idx: JsonIndex) -> Result<&2, &2, String, JsonIndex>:
  match is_unk ignore_unknown:
    case True{} True{}: Done{idx}
    case True{} False{}: Fail{"Unknown JSON field: " ++ k}
    case False{} _: Done{jidx_put(bucket_key, JEntry{k, v}, idx)}

def jidx_step(+bucket_key: U32, ignore_unknown: Bool, k: String, v: Json, idx: JsonIndex) -> Result<&2, &2, String, JsonIndex>:
  jidx_step_if(U32.is_zero(bucket_key), bucket_key, ignore_unknown, k, v, idx)

def index_entries_go(~route: String -> U32, +ignore_unknown: Bool, entries: List<&2, JEntry>,
  state: Result<&2, &2, String, JsonIndex>) -> Result<&2, &2, String, JsonIndex>:
  match entries state:
    case _ Fail{e}: Fail{e}
    case Nil{} Done{idx}: Done{idx}
    case Con{JEntry{+k, v}, rest} Done{idx}:
      index_entries_go(~route, ignore_unknown, rest, jidx_step(route(k), ignore_unknown, k, v, idx))

def index_entries(~route: String -> U32, ignore_unknown: Bool, entries: List<&2, JEntry>) -> Result<&2, &2, String, JsonIndex>:
  index_entries_go(~route, ignore_unknown, List.reverse(&2, JEntry, entries), Done{JEmptyIndex{}})

def bucket_go(idx: JsonIndex, done: Bool, is_ev: Bool, key: U32) -> List<&2, JEntry>:
  match idx:
    case JEmptyIndex{}: Nil{}
    case JNode{here, ev, od}:
      match done:
        case True{}: here
        case False{}:
          match is_ev:
            case True{}:
              +next = U32.shr(key)
              bucket_go(ev, U32.is_zero(next), jidx_even(next), next)
            case False{}:
              +next = U32.shr(key)
              bucket_go(od, U32.is_zero(next), jidx_even(next), next)

def bucket(idx: JsonIndex, +key: U32) -> List<&2, JEntry>:
  bucket_go(idx, U32.is_zero(key), jidx_even(key), key)

# Last JSON value in a bucket (for non-oneof fields)
def last_entry_go(xs: List<&2, JEntry>, acc: Maybe<&2, Json>) -> Maybe<&2, Json>:
  match xs:
    case Nil{}: acc
    case Con{JEntry{_, v}, rest}: last_entry_go(rest, Some{v})

def last_entry(xs: List<&2, JEntry>) -> Maybe<&2, Json>:
  last_entry_go(xs, None{})

# Emitting helpers
def emit_field_if(cond: Bool, name: String, val: Json, acc: List<&2, JEntry>) -> List<&2, JEntry>:
  match cond:
    case True{}: Con{JEntry{name, val}, acc}
    case False{}: acc

def emit_optional(~A: Data, ~to_j: A -> Json, name: String, v: Maybe<&2, A>, acc: List<&2, JEntry>) -> List<&2, JEntry>:
  match v:
    case None{}: acc
    case Some{x}: Con{JEntry{name, to_j(x)}, acc}

def map_to_json_list_go(~A: Data, ~to_j: A -> Json, xs: List<&2, A>, acc: List<&2, Json>) -> List<&2, Json>:
  match xs:
    case Nil{}: List.reverse(&2, Json, acc)
    case Con{h, t}: map_to_json_list_go(~A, ~to_j, t, Con{to_j(h), acc})

def emit_repeated(~A: Data, ~to_j: A -> Json, name: String, xs: List<&2, A>, acc: List<&2, JEntry>) -> List<&2, JEntry>:
  match xs:
    case Nil{}: acc
    case Con{h, t}: Con{JEntry{name, JArr{map_to_json_list_go(~A, ~to_j, Con{h, t}, Nil{})}}, acc}

def map_entries_to_json_go(~E: Data, ~to_pair: E -> JEntry, xs: List<&2, E>, acc: List<&2, JEntry>) -> List<&2, JEntry>:
  match xs:
    case Nil{}: List.reverse(&2, JEntry, acc)
    case Con{e, t}: map_entries_to_json_go(~E, ~to_pair, t, Con{to_pair(e), acc})

def emit_map(~E: Data, ~to_pair: E -> JEntry, name: String, m: Map<&2, E>, acc: List<&2, JEntry>) -> List<&2, JEntry>:
  match m:
    case MTip{}: acc
    case other: Con{JEntry{name, JObj{map_entries_to_json_go(~E, ~to_pair, Map.values(&2, E, other), Nil{})}}, acc}

# Reading helpers for generated from_json_value
def read_scalar_m(~A: Data, ~parse_v: Json -> Result<&2, &2, String, A>, m: Maybe<&2, Json>, d: A) -> Result<&2, &2, String, A>:
  match m:
    case None{}: Done{d}
    case Some{JNull{}}: Done{d}
    case Some{v}: parse_v(v)

def read_scalar(~A: Data, ~parse_v: Json -> Result<&2, &2, String, A>, entries: List<&2, JEntry>, d: A) -> Result<&2, &2, String, A>:
  read_scalar_m(~A, ~parse_v, last_entry(entries), d)

def read_optional_m(~A: Data, ~parse_v: Json -> Result<&2, &2, String, A>, m: Maybe<&2, Json>) -> Result<&2, &2, String, Maybe<&2, A>>:
  match m:
    case None{}: Done{None{}}
    case Some{JNull{}}: Done{None{}}
    case Some{v}:
      do Result<&2, &2, String, Maybe<&2, A>>:
        x : A <- parse_v(v)
        return Some{x}

def read_optional(~A: Data, ~parse_v: Json -> Result<&2, &2, String, A>, entries: List<&2, JEntry>) -> Result<&2, &2, String, Maybe<&2, A>>:
  read_optional_m(~A, ~parse_v, last_entry(entries))

def read_enum_m(~A: Data, ~parse_opt: Bool -> Json -> Result<&2, &2, String, Maybe<&2, A>>, ignore_unknown: Bool,
  m: Maybe<&2, Json>, d: A) -> Result<&2, &2, String, A>:
  match m:
    case None{}: Done{d}
    case Some{JNull{}}: Done{d}
    case Some{v}:
      do Result<&2, &2, String, A>:
        res : Maybe<&2, A> <- parse_opt(ignore_unknown, v)
        return Maybe.default(&2, A, res, d)

def read_enum(~A: Data, ~parse_opt: Bool -> Json -> Result<&2, &2, String, Maybe<&2, A>>, ignore_unknown: Bool,
  entries: List<&2, JEntry>, d: A) -> Result<&2, &2, String, A>:
  read_enum_m(~A, ~parse_opt, ignore_unknown, last_entry(entries), d)

def read_null_enum_m(~A: Data, ~parse_opt: Bool -> Json -> Result<&2, &2, String, Maybe<&2, A>>, ignore_unknown: Bool,
  m: Maybe<&2, Json>, d: A) -> Result<&2, &2, String, A>:
  match m:
    case None{}: Done{d}
    case Some{v}:
      do Result<&2, &2, String, A>:
        res : Maybe<&2, A> <- parse_opt(ignore_unknown, v)
        return Maybe.default(&2, A, res, d)

def read_null_enum(~A: Data, ~parse_opt: Bool -> Json -> Result<&2, &2, String, Maybe<&2, A>>, ignore_unknown: Bool,
  entries: List<&2, JEntry>, d: A) -> Result<&2, &2, String, A>:
  read_null_enum_m(~A, ~parse_opt, ignore_unknown, last_entry(entries), d)

def read_opt_enum_m(~A: Data, ~parse_opt: Bool -> Json -> Result<&2, &2, String, Maybe<&2, A>>, ignore_unknown: Bool,
  m: Maybe<&2, Json>) -> Result<&2, &2, String, Maybe<&2, A>>:
  match m:
    case None{}: Done{None{}}
    case Some{JNull{}}: Done{None{}}
    case Some{v}: parse_opt(ignore_unknown, v)

def read_opt_enum(~A: Data, ~parse_opt: Bool -> Json -> Result<&2, &2, String, Maybe<&2, A>>, ignore_unknown: Bool,
  entries: List<&2, JEntry>) -> Result<&2, &2, String, Maybe<&2, A>>:
  read_opt_enum_m(~A, ~parse_opt, ignore_unknown, last_entry(entries))

def read_opt_null_enum_m(~A: Data, ~parse_opt: Bool -> Json -> Result<&2, &2, String, Maybe<&2, A>>, ignore_unknown: Bool,
  m: Maybe<&2, Json>) -> Result<&2, &2, String, Maybe<&2, A>>:
  match m:
    case None{}: Done{None{}}
    case Some{v}: parse_opt(ignore_unknown, v)

def read_opt_null_enum(~A: Data, ~parse_opt: Bool -> Json -> Result<&2, &2, String, Maybe<&2, A>>, ignore_unknown: Bool,
  entries: List<&2, JEntry>) -> Result<&2, &2, String, Maybe<&2, A>>:
  read_opt_null_enum_m(~A, ~parse_opt, ignore_unknown, last_entry(entries))

def read_message_m(~A: Data, ~parse_m: Bool -> Json -> Result<&2, &2, String, A>, ignore_unknown: Bool,
  m: Maybe<&2, Json>) -> Result<&2, &2, String, Maybe<&2, A>>:
  match m:
    case None{}: Done{None{}}
    case Some{JNull{}}: Done{None{}}
    case Some{v}:
      do Result<&2, &2, String, Maybe<&2, A>>:
        x : A <- parse_m(ignore_unknown, v)
        return Some{x}

def read_message(~A: Data, ~parse_m: Bool -> Json -> Result<&2, &2, String, A>, ignore_unknown: Bool,
  entries: List<&2, JEntry>) -> Result<&2, &2, String, Maybe<&2, A>>:
  read_message_m(~A, ~parse_m, ignore_unknown, last_entry(entries))

# For google.protobuf.Value fields, JSON null represents a present Value{null_value: NULL_VALUE}.
def read_value_message_m(~A: Data, ~parse_m: Bool -> Json -> Result<&2, &2, String, A>, ignore_unknown: Bool,
  m: Maybe<&2, Json>) -> Result<&2, &2, String, Maybe<&2, A>>:
  match m:
    case None{}: Done{None{}}
    case Some{v}:
      do Result<&2, &2, String, Maybe<&2, A>>:
        x : A <- parse_m(ignore_unknown, v)
        return Some{x}

def read_value_message(~A: Data, ~parse_m: Bool -> Json -> Result<&2, &2, String, A>, ignore_unknown: Bool,
  entries: List<&2, JEntry>) -> Result<&2, &2, String, Maybe<&2, A>>:
  read_value_message_m(~A, ~parse_m, ignore_unknown, last_entry(entries))

def read_map_msg_val_m(~A: Data, ~parse_m: Bool -> Json -> Result<&2, &2, String, A>, ignore_unknown: Bool,
  m: Maybe<&2, Json>, d: A) -> Result<&2, &2, String, A>:
  match m:
    case None{}: Done{d}
    case Some{JNull{}}: Done{d}
    case Some{v}: parse_m(ignore_unknown, v)

def read_map_msg_val(~A: Data, ~parse_m: Bool -> Json -> Result<&2, &2, String, A>, ignore_unknown: Bool,
  entries: List<&2, JEntry>, d: A) -> Result<&2, &2, String, A>:
  read_map_msg_val_m(~A, ~parse_m, ignore_unknown, last_entry(entries), d)

def prepend_res(-A: Data, item: Result<&2, &2, String, A>, acc: List<&2, A>) -> Result<&2, &2, String, List<&2, A>>:
  match item:
    case Fail{e}: Fail{e}
    case Done{x}: Done{Con{x, acc}}

def read_rep_go(~A: Data, ~parse_v: Json -> Result<&2, &2, String, A>, xs: List<&2, Json>,
  state: Result<&2, &2, String, List<&2, A>>) -> Result<&2, &2, String, List<&2, A>>:
  match xs state:
    case _ Fail{e}: Fail{e}
    case Nil{} Done{acc}: Done{List.reverse(&2, A, acc)}
    case Con{JNull{}, _} Done{_}: Fail{"null is not allowed inside repeated field"}
    case Con{v, t} Done{acc}: read_rep_go(~A, ~parse_v, t, prepend_res(A, parse_v(v), acc))

def read_repeated_m(~A: Data, ~parse_v: Json -> Result<&2, &2, String, A>, m: Maybe<&2, Json>) -> Result<&2, &2, String, List<&2, A>>:
  match m:
    case None{}: Done{Nil{}}
    case Some{JNull{}}: Done{Nil{}}
    case Some{JArr{xs}}: read_rep_go(~A, ~parse_v, xs, Done{Nil{}})
    case Some{_}: Fail{"Expected JSON array for repeated field"}

def read_repeated(~A: Data, ~parse_v: Json -> Result<&2, &2, String, A>, entries: List<&2, JEntry>) -> Result<&2, &2, String, List<&2, A>>:
  read_repeated_m(~A, ~parse_v, last_entry(entries))

def read_rep_msg_go(~A: Data, ~parse_m: Bool -> Json -> Result<&2, &2, String, A>, +ignore_unknown: Bool,
  +allow_null: Bool, xs: List<&2, Json>, state: Result<&2, &2, String, List<&2, A>>) -> Result<&2, &2, String, List<&2, A>>:
  match allow_null xs state:
    case _ _ Fail{e}: Fail{e}
    case _ Nil{} Done{acc}: Done{List.reverse(&2, A, acc)}
    case False{} Con{JNull{}, _} Done{_}: Fail{"null is not allowed inside repeated message field"}
    case True{} Con{JNull{}, t} Done{acc}:
      read_rep_msg_go(~A, ~parse_m, ignore_unknown, True{}, t, prepend_res(A, parse_m(ignore_unknown, JNull{}), acc))
    case _ Con{v, t} Done{acc}:
      read_rep_msg_go(~A, ~parse_m, ignore_unknown, allow_null, t, prepend_res(A, parse_m(ignore_unknown, v), acc))

def read_repeated_msg_m(~A: Data, ~parse_m: Bool -> Json -> Result<&2, &2, String, A>, ignore_unknown: Bool,
  allow_null: Bool, m: Maybe<&2, Json>) -> Result<&2, &2, String, List<&2, A>>:
  match m:
    case None{}: Done{Nil{}}
    case Some{JNull{}}: Done{Nil{}}
    case Some{JArr{xs}}: read_rep_msg_go(~A, ~parse_m, ignore_unknown, allow_null, xs, Done{Nil{}})
    case Some{_}: Fail{"Expected JSON array for repeated field"}

def read_repeated_msg(~A: Data, ~parse_m: Bool -> Json -> Result<&2, &2, String, A>, ignore_unknown: Bool,
  allow_null: Bool, entries: List<&2, JEntry>) -> Result<&2, &2, String, List<&2, A>>:
  read_repeated_msg_m(~A, ~parse_m, ignore_unknown, allow_null, last_entry(entries))

def prepend_opt_res(-A: Data, item: Result<&2, &2, String, Maybe<&2, A>>, acc: List<&2, A>) -> Result<&2, &2, String, List<&2, A>>:
  match item:
    case Fail{e}: Fail{e}
    case Done{None{}}: Done{acc}
    case Done{Some{x}}: Done{Con{x, acc}}

def read_rep_enum_go(~A: Data, ~parse_opt: Bool -> Json -> Result<&2, &2, String, Maybe<&2, A>>,
  +ignore_unknown: Bool, +allow_null: Bool, xs: List<&2, Json>,
  state: Result<&2, &2, String, List<&2, A>>) -> Result<&2, &2, String, List<&2, A>>:
  match allow_null xs state:
    case _ _ Fail{e}: Fail{e}
    case _ Nil{} Done{acc}: Done{List.reverse(&2, A, acc)}
    case False{} Con{JNull{}, _} Done{_}: Fail{"null is not allowed inside repeated enum field"}
    case True{} Con{JNull{}, t} Done{acc}:
      read_rep_enum_go(~A, ~parse_opt, ignore_unknown, True{}, t, prepend_opt_res(A, parse_opt(ignore_unknown, JNull{}), acc))
    case _ Con{v, t} Done{acc}:
      read_rep_enum_go(~A, ~parse_opt, ignore_unknown, allow_null, t, prepend_opt_res(A, parse_opt(ignore_unknown, v), acc))

def read_repeated_enum_m(~A: Data, ~parse_opt: Bool -> Json -> Result<&2, &2, String, Maybe<&2, A>>,
  ignore_unknown: Bool, allow_null: Bool, m: Maybe<&2, Json>) -> Result<&2, &2, String, List<&2, A>>:
  match m:
    case None{}: Done{Nil{}}
    case Some{JNull{}}: Done{Nil{}}
    case Some{JArr{xs}}: read_rep_enum_go(~A, ~parse_opt, ignore_unknown, allow_null, xs, Done{Nil{}})
    case Some{_}: Fail{"Expected JSON array for repeated enum field"}

def read_repeated_enum(~A: Data, ~parse_opt: Bool -> Json -> Result<&2, &2, String, Maybe<&2, A>>,
  ignore_unknown: Bool, allow_null: Bool, entries: List<&2, JEntry>) -> Result<&2, &2, String, List<&2, A>>:
  read_repeated_enum_m(~A, ~parse_opt, ignore_unknown, allow_null, last_entry(entries))

# Map reading helpers
def insert_entry_res(~E: Data, ~key_of: E -> String, item: Result<&2, &2, String, Maybe<&2, E>>,
  acc: Map<&2, E>) -> Result<&2, &2, String, Map<&2, E>>:
  match item:
    case Fail{e}: Fail{e}
    case Done{None{}}: Done{acc}
    case Done{Some{+entry}}: Done{Map.set(&2, E, acc, key_of(entry), entry)}

def read_map_go(~E: Data, ~key_of: E -> String, ~parse_entry: Bool -> String -> Json -> Result<&2, &2, String, Maybe<&2, E>>,
  +ignore_unknown: Bool, kvs: List<&2, JEntry>,
  state: Result<&2, &2, String, Map<&2, E>>) -> Result<&2, &2, String, Map<&2, E>>:
  match kvs state:
    case _ Fail{e}: Fail{e}
    case Nil{} Done{acc}: Done{acc}
    case Con{JEntry{k, v}, rest} Done{acc}:
      read_map_go(~E, ~key_of, ~parse_entry, ignore_unknown, rest,
        insert_entry_res(~E, ~key_of, parse_entry(ignore_unknown, k, v), acc))

def read_map_m(~E: Data, ~key_of: E -> String, ~parse_entry: Bool -> String -> Json -> Result<&2, &2, String, Maybe<&2, E>>,
  ignore_unknown: Bool, m: Maybe<&2, Json>) -> Result<&2, &2, String, Map<&2, E>>:
  match m:
    case None{}: Done{MTip{}}
    case Some{JNull{}}: Done{MTip{}}
    case Some{JObj{kvs}}: read_map_go(~E, ~key_of, ~parse_entry, ignore_unknown, kvs, Done{MTip{}})
    case Some{_}: Fail{"Expected JSON object for map field"}

def read_map(~E: Data, ~key_of: E -> String, ~parse_entry: Bool -> String -> Json -> Result<&2, &2, String, Maybe<&2, E>>,
  ignore_unknown: Bool, entries: List<&2, JEntry>) -> Result<&2, &2, String, Map<&2, E>>:
  read_map_m(~E, ~key_of, ~parse_entry, ignore_unknown, last_entry(entries))

def reject_null_in_map(allow_null: Bool, v: Json) -> Result<&2, &2, String, Json>:
  match allow_null v:
    case False{} JNull{}: Fail{"null is not allowed as map value"}
    case _ other: Done{other}

# Oneof reading helper: ensures at most one branch is non-null / active
def oneof_step_res(-O: Data, cur: Maybe<&2, O>, next: Result<&2, &2, String, Maybe<&2, O>>) -> Result<&2, &2, String, Maybe<&2, O>>:
  match cur next:
    case _ Fail{e}: Fail{e}
    case prev Done{None{}}: Done{prev}
    case None{} Done{Some{v}}: Done{Some{v}}
    case Some{_} Done{Some{_}}: Fail{"Multiple fields set for oneof"}

def read_oneof_go(~O: Data, ~parse_branch: Bool -> String -> Json -> Result<&2, &2, String, Maybe<&2, O>>,
  +ignore_unknown: Bool, entries: List<&2, JEntry>,
  state: Result<&2, &2, String, Maybe<&2, O>>) -> Result<&2, &2, String, Maybe<&2, O>>:
  match entries state:
    case _ Fail{e}: Fail{e}
    case Nil{} Done{acc}: Done{acc}
    case Con{JEntry{k, v}, rest} Done{acc}:
      read_oneof_go(~O, ~parse_branch, ignore_unknown, rest,
        oneof_step_res(O, acc, parse_branch(ignore_unknown, k, v)))

def read_oneof(~O: Data, ~parse_branch: Bool -> String -> Json -> Result<&2, &2, String, Maybe<&2, O>>,
  ignore_unknown: Bool, entries: List<&2, JEntry>) -> Result<&2, &2, String, Maybe<&2, O>>:
  read_oneof_go(~O, ~parse_branch, ignore_unknown, entries, Done{None{}})

# Enum helpers for generated enums
def check_null_enum_num(z: Bool, ignore_unknown: Bool) -> Result<&2, &2, String, Maybe<&2, U32>>:
  match z ignore_unknown:
    case True{} _: Done{Some{0}}
    case False{} True{}: Done{None{}}
    case False{} False{}: Fail{"Invalid google.protobuf.NullValue number"}

def parse_enum_null(ignore_unknown: Bool, v: Json) -> Result<&2, &2, String, Maybe<&2, U32>>:
  match ignore_unknown v:
    case _ JNull{}: Done{Some{0}}
    case _ JStr{"NULL_VALUE"}: Done{Some{0}}
    case _ JNum{raw}:
      do Result<&2, &2, String, Maybe<&2, U32>>:
        n : U32 <- key_to_int32(raw)
        check_null_enum_num(U32.is_zero(n), ignore_unknown)
    case True{} JStr{_}: Done{None{}}
    case False{} JStr{other}: Fail{"Invalid google.protobuf.NullValue: " ++ other}
    case _ _: Fail{"Expected null for google.protobuf.NullValue"}

def finish_enum_lookup(found: Maybe<&2, U32>, ignore_unknown: Bool, name: String) -> Result<&2, &2, String, Maybe<&2, U32>>:
  match found ignore_unknown:
    case Some{n} _: Done{Some{n}}
    case None{} True{}: Done{None{}}
    case None{} False{}: Fail{"Unknown enum value: " ++ name}

def parse_enum_std(~lookup: String -> Maybe<&2, U32>, ignore_unknown: Bool, v: Json) -> Result<&2, &2, String, Maybe<&2, U32>>:
  match v:
    case JStr{+name}: finish_enum_lookup(lookup(name), ignore_unknown, name)
    case JNum{raw}:
      do Result<&2, &2, String, Maybe<&2, U32>>:
        n : U32 <- key_to_int32(raw)
        return Some{n}
    case _: Fail{"Expected enum string or integer"}

def enum_to_json(found: Maybe<&2, String>, num: U32) -> Json:
  match found:
    case Some{name}: JStr{name}
    case None{}: int32_to_json(num)

def read_map_obj(~E: Data, ~key_of: E -> String, ~parse_entry: Bool -> String -> Json -> Result<&2, &2, String, Maybe<&2, E>>,
  ignore_unknown: Bool, v: Json) -> Result<&2, &2, String, Map<&2, E>>:
  match v:
    case JObj{kvs}: read_map_go(~E, ~key_of, ~parse_entry, ignore_unknown, kvs, Done{MTip{}})
    case _: Fail{"Expected JSON object for google.protobuf.Struct"}

def read_list_val(~A: Data, ~parse_m: Bool -> Json -> Result<&2, &2, String, A>, ignore_unknown: Bool,
  v: Json) -> Result<&2, &2, String, List<&2, A>>:
  match v:
    case JArr{xs}: read_rep_msg_go(~A, ~parse_m, ignore_unknown, True{}, xs, Done{Nil{}})
    case _: Fail{"Expected JSON array for google.protobuf.ListValue"}

def parse_oneof_scalar(~A: Data, ~O: Data, ~parse_v: Json -> Result<&2, &2, String, A>, ~wrap: A -> O,
  v: Json) -> Result<&2, &2, String, Maybe<&2, O>>:
  match v:
    case JNull{}: Done{None{}}
    case other:
      do Result<&2, &2, String, Maybe<&2, O>>:
        x : A <- parse_v(other)
        return Some{wrap(x)}

def parse_oneof_msg(~A: Data, ~O: Data, ~parse_m: Bool -> Json -> Result<&2, &2, String, A>, ~wrap: A -> O,
  ignore_unknown: Bool, allow_null: Bool, v: Json) -> Result<&2, &2, String, Maybe<&2, O>>:
  match allow_null v:
    case False{} JNull{}: Done{None{}}
    case _ other:
      do Result<&2, &2, String, Maybe<&2, O>>:
        x : A <- parse_m(ignore_unknown, other)
        return Some{wrap(x)}

def parse_oneof_enum(~A: Data, ~O: Data, ~parse_opt: Bool -> Json -> Result<&2, &2, String, Maybe<&2, A>>, ~wrap: A -> O,
  ignore_unknown: Bool, allow_null: Bool, v: Json) -> Result<&2, &2, String, Maybe<&2, O>>:
  match allow_null v:
    case False{} JNull{}: Done{None{}}
    case _ other:
      do Result<&2, &2, String, Maybe<&2, O>>:
        m : Maybe<&2, A> <- parse_opt(ignore_unknown, other)
        return Maybe.map(&2, A, O, wrap, m)

def wkt_struct_json(~E: Data, ~to_pair: E -> JEntry, m: Map<&2, E>) -> Json:
  JObj{map_entries_to_json_go(~E, ~to_pair, Map.values(&2, E, m), Nil{})}

def wkt_list_json(~A: Data, ~to_j: A -> Json, xs: List<&2, A>) -> Json:
  JArr{map_to_json_list_go(~A, ~to_j, xs, Nil{})}

type NameCode is Data:
  NameCode{name: String, code: U32}

def lookup_code_go(xs: List<&2, NameCode>, +k: String, found: Maybe<&2, U32>) -> Maybe<&2, U32>:
  match xs found:
    case _ Some{c}: Some{c}
    case Nil{} None{}: None{}
    case Con{NameCode{n, c}, t} None{}:
      lookup_code_go(t, k, Bool.pick(Maybe<&2, U32>, String.eq(k, n), Some{c}, None{}))

def lookup_code(xs: List<&2, NameCode>, k: String) -> U32:
  Maybe.default(&2, U32, lookup_code_go(xs, k, None{}), 0)

def lookup_code_opt(xs: List<&2, NameCode>, k: String) -> Maybe<&2, U32>:
  lookup_code_go(xs, k, None{})

def lookup_name_go(xs: List<&2, NameCode>, +code: U32, found: Maybe<&2, String>) -> Maybe<&2, String>:
  match xs found:
    case _ Some{n}: Some{n}
    case Nil{} None{}: None{}
    case Con{NameCode{n, c}, t} None{}:
      lookup_name_go(t, code, Bool.pick(Maybe<&2, String>, U32.is_eq(code, c), Some{n}, None{}))

def lookup_name(xs: List<&2, NameCode>, code: U32) -> Maybe<&2, String>:
  lookup_name_go(xs, code, None{})
