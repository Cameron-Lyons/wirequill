# Adapter between bend-kit’s wire codec and the byte lists used by Bend gRPC.
import Base
import bend-kit-bytes@0.3.3.1/bytes.bend as B
import bend-kit-protobuf@0.2.2.0/protobuf.bend as P

type Word64 is Data:
  Word64{hi: U32, lo: U32}

type Value is Data:
  Var{hi: U32, lo: U32}
  W64{hi: U32, lo: U32}
  Blob{bytes: List<&2, U32>}
  Group{fields: List<&2, Field>}
  W32{bits: U32}
  Invalid{}

type Field is Data:
  Field{number: U32, value: Value}

def len_u32_go(xs: List<&2, U32>, acc: U32) -> U32:
  match xs:
    case Nil{}: acc
    case Con{_, t}: len_u32_go(t, U32.add(acc, 1))

def checked_len_go(xs: List<&2, U32>, acc: U32, ok: Bool) -> Maybe<&2, U32>:
  match xs ok:
    case _ False{}: None{}
    case Nil{} True{}: Some{acc}
    case Con{h, t} True{}: checked_len_go(t, U32.add(acc, 1), U32.is_le(h, 255))

# bend-kit stores four little-endian bytes per word. Mask each input byte
# as B.set does and leave unused bytes of the final word zero.
def pack_word(a: U32, b: U32, c: U32, d: U32) -> U32:
  ((a .&. 255) .|. ((b .&. 255) << 8n) .|. ((c .&. 255) << 16n) .|. (d << 24n) : U32)

def fill_words(xs: List<&2, U32>, +index: U32, buf: Array<U32>) -> Array<U32>:
  match xs:
    case Nil{}: buf
    case [a]: Array.set(U32, buf, index, pack_word(a, 0, 0, 0))
    case [a, b]: Array.set(U32, buf, index, pack_word(a, b, 0, 0))
    case [a, b, c]: Array.set(U32, buf, index, pack_word(a, b, c, 0))
    case a <> b <> c <> d <> rest:
      fill_words(rest, U32.add(index, 1), Array.set(U32, buf, index, pack_word(a, b, c, d)))

def to_buffer_len(xs: List<&2, U32>, +n: U32) -> B.Bytes:
  B.Bytes{n, fill_words(xs, 0, B.alloc(n))}

def to_buffer(+xs: List<&2, U32>) -> B.Bytes:
  to_buffer_len(xs, len_u32_go(xs, 0))

def prepend_lanes(count: U32, a: U32, b: U32, c: U32, d: U32, rest: List<&2, U32>) -> List<&2, U32>:
  match count:
    case 1: a <> rest
    case 2: a <> b <> rest
    case 3: a <> b <> c <> rest
    case _: a <> b <> c <> d <> rest

def prepend_bytes(count: U32, +w: U32, rest: List<&2, U32>) -> List<&2, U32>:
  a = (w .&. 255 : U32)
  b = ((w >> 8n) .&. 255 : U32)
  c = ((w >> 16n) .&. 255 : U32)
  d = (w >> 24n : U32)
  prepend_lanes(count, a, b, c, d, rest)

def prepend_word4(+w: U32, rest: List<&2, U32>) -> List<&2, U32>:
  (w .&. 255 : U32) <> ((w >> 8n) .&. 255 : U32) <> ((w >> 16n) .&. 255 : U32) <> (w >> 24n : U32) <> rest

# Read backwards so prefixing each full 4-byte word directly builds wire order.
# Bounded 4-level radix fuel covers up to 2^30 words (4 GiB) without U32.to_nat.
def drain_words(f3: Nat, f2: Nat, f1: Nat, f0: Nat, done: Bool, index: U32,
  read: Array<U32> & U32, acc: List<&2, U32>) -> List<&2, U32>:
  match f3 f2 f1 f0:
    case 0n 0n 0n 0n:
      (_, word) = read
      prepend_word4(word, acc)
    case 1n+p3 0n 0n 0n: drain_words(p3, 255n, 255n, 256n, done, index, read, acc)
    case p3 1n+p2 0n 0n: drain_words(p3, p2, 255n, 256n, done, index, read, acc)
    case p3 p2 1n+p1 0n: drain_words(p3, p2, p1, 256n, done, index, read, acc)
    case p3 p2 p1 1n+p0:
      match done:
        case True{}:
          (_, word) = read
          prepend_word4(word, acc)
        case False{}:
          (buf, word) = read
          +previous = U32.sub(index, 1)
          drain_words(p3, p2, p1, p0, U32.is_zero(previous), previous, Array.get(U32, buf, previous), prepend_word4(word, acc))

def from_buffer_last(done: Bool, index: U32, count: U32, read: Array<U32> & U32) -> List<&2, U32>:
  match done:
    case True{}:
      (_, word) = read
      prepend_bytes(count, word, Nil{})
    case False{}:
      (buf, word) = read
      +previous = U32.sub(index, 1)
      drain_words(64n, 255n, 255n, 256n, U32.is_zero(previous), previous, Array.get(U32, buf, previous), prepend_bytes(count, word, Nil{}))

def from_buffer(b: B.Bytes) -> List<&2, U32>:
  match b:
    case B.Bytes{0, _}: Nil{}
    case B.Bytes{n, buf}:
      +last = U32.sub(n, 1)
      +index = U32.shrn(last, 2n)
      count = U32.add(U32.and(last, 3), 1)
      from_buffer_last(U32.is_zero(index), index, count, Array.get(U32, buf, index))

# Scalar conversions are also used by the packed-field helpers.
def from_scalar(v: P.Value) -> Value:
  match v:
    case P.Varint{P.Word64{h, l}}: Var{h, l}
    case P.Fixed64{P.Word64{h, l}}: W64{h, l}
    case P.Blob{b}: Blob{from_buffer(b)}
    case P.Group{xs}: Invalid{}
    case P.Fixed32{w}: W32{w}

# The upstream parser caps group depth at 100. The same bound keeps the
# conversions total while preserving the contents of unknown legacy groups.
def from_fields_go(+depth: Nat, xs: List<&1, P.Field>, acc: List<&2, Field>) -> List<&2, Field>:
  match depth xs:
    case _ Nil{}: List.reverse(&2, Field, acc)
    case 1n+p Con{P.Field{n, P.Group{inner}}, t}:
      from_fields_go(depth, t, Con{Field{n, Group{from_fields_go(p, inner, Nil{})}}, acc})
    case _ Con{P.Field{n, v}, t}:
      from_fields_go(depth, t, Con{Field{n, from_scalar(v)}, acc})

def from_wire(v: P.Value) -> Value:
  match v:
    case P.Group{xs}: Group{from_fields_go(99n, xs, Nil{})}
    case other: from_scalar(other)

def parsed(r: Result<&2, &1, P.Error, List<&1, P.Field>>) -> Maybe<&2, List<&2, Field>>:
  match r:
    case Fail{e}: None{}
    case Done{xs}: Some{from_fields_go(100n, xs, Nil{})}

def parse_checked(len: Maybe<&2, U32>, xs: List<&2, U32>) -> Maybe<&2, List<&2, Field>>:
  match len:
    case None{}: None{}
    case Some{n}: parsed(P.decode(to_buffer_len(xs, n), 2147483647, 100n))

def parse(+xs: List<&2, U32>) -> Maybe<&2, List<&2, Field>>:
  parse_checked(checked_len_go(xs, 0, True{}), xs)

def wire_blob_checked(len: Maybe<&2, U32>, xs: List<&2, U32>) -> Maybe<&1, P.Value>:
  match len:
    case None{}: None{}
    case Some{n}: Some{P.Blob{to_buffer_len(xs, n)}}

def to_scalar(v: Value) -> Maybe<&1, P.Value>:
  match v:
    case Var{h, l}: Some{P.Varint{P.Word64{h, l}}}
    case W64{h, l}: Some{P.Fixed64{P.Word64{h, l}}}
    case Blob{+xs}: wire_blob_checked(checked_len_go(xs, 0, True{}), xs)
    case W32{w}: Some{P.Fixed32{w}}
    case _: None{}

def prepend_pfield(n: U32, w: Maybe<&1, P.Value>, acc: List<&1, P.Field>) -> Maybe<&1, List<&1, P.Field>>:
  match w:
    case None{}: None{}
    case Some{v}: Some{Con{P.Field{n, v}, acc}}

def prepend_pgroup(n: U32, g: Maybe<&1, List<&1, P.Field>>, acc: List<&1, P.Field>) -> Maybe<&1, List<&1, P.Field>>:
  match g:
    case None{}: None{}
    case Some{inner}: Some{Con{P.Field{n, P.Group{inner}}, acc}}

def to_fields_go(+depth: Nat, xs: List<&2, Field>, state: Maybe<&1, List<&1, P.Field>>) -> Maybe<&1, List<&1, P.Field>>:
  match depth xs state:
    case _ _ None{}: None{}
    case _ Nil{} Some{acc}: Some{List.reverse(&1, P.Field, acc)}
    case 1n+p Con{Field{n, Group{inner}}, t} Some{acc}:
      to_fields_go(depth, t, prepend_pgroup(n, to_fields_go(p, inner, Some{Nil{}}), acc))
    case _ Con{Field{n, v}, t} Some{acc}:
      to_fields_go(depth, t, prepend_pfield(n, to_scalar(v), acc))

def encoded(r: Result<&2, &1, P.Error, B.Bytes>) -> Maybe<&2, List<&2, U32>>:
  match r:
    case Fail{e}: None{}
    case Done{b}: Some{from_buffer(b)}

def render_fields(r: Maybe<&1, List<&1, P.Field>>) -> Maybe<&2, List<&2, U32>>:
  match r:
    case None{}: None{}
    case Some{xs}: encoded(P.encode(xs, 2147483647, 100n))

def render_checked(xs: List<&2, Field>) -> Maybe<&2, List<&2, U32>>:
  render_fields(to_fields_go(100n, xs, Some{Nil{}}))

def wire_kind(v: Value) -> U32:
  match v:
    case Var{h, l}: 0
    case W64{h, l}: 1
    case Blob{b}: 2
    case Group{fs}: 3
    case W32{w}: 5
    case Invalid{}: 7

# Return both the value and its wire kind without copying Blob payloads.
def tag_of(v: Value) -> Value & U32:
  match v:
    case Var{h, l}: (Var{h, l}, 0)
    case W64{h, l}: (W64{h, l}, 1)
    case Blob{b}: (Blob{b}, 2)
    case Group{fs}: (Group{fs}, 3)
    case W32{w}: (W32{w}, 5)
    case Invalid{}: (Invalid{}, 7)

def matches(kind: U32, v: Value) -> Bool:
  U32.is_eq(kind, wire_kind(v))

def pick_last_tag(ok: Bool, v: Value, acc: Maybe<&2, Value>) -> Maybe<&2, Value>:
  match ok:
    case True{}: Some{v}
    case False{}: acc

def last_check_tag(pair: Value & U32, kind: U32, acc: Maybe<&2, Value>) -> Maybe<&2, Value>:
  (v, tag) = pair
  pick_last_tag(U32.is_eq(kind, tag), v, acc)

def last_match_num(same: Bool, v: Value, kind: U32, acc: Maybe<&2, Value>) -> Maybe<&2, Value>:
  match same:
    case False{}: acc
    case True{}: last_check_tag(tag_of(v), kind, acc)

def last_go(xs: List<&2, Field>, +number: U32, +kind: U32, acc: Maybe<&2, Value>) -> Maybe<&2, Value>:
  match xs:
    case Nil{}: acc
    case Con{Field{n, v}, t}:
      last_go(t, number, kind, last_match_num(U32.is_eq(n, number), v, kind, acc))

def last(number: U32, kind: U32, fields: List<&2, Field>) -> Maybe<&2, Value>:
  last_go(fields, number, kind, None{})

def from_values_into(xs: List<&1, P.Value>, acc: List<&2, Value>) -> List<&2, Value>:
  match xs:
    case Nil{}: acc
    case Con{h, t}: from_values_into(t, Con{from_scalar(h), acc})

def unpacked_into(r: Result<&2, &1, P.Error, List<&1, P.Value>>, acc: List<&2, Value>) -> Maybe<&2, List<&2, Value>>:
  match r:
    case Fail{e}: None{}
    case Done{vs}: Some{from_values_into(vs, acc)}

def read_occurrence_kind(direct: Bool, kind: U32, v: Value, acc: List<&2, Value>) -> Maybe<&2, List<&2, Value>>:
  match direct:
    case True{}: Some{Con{v, acc}}
    case False{}:
      match v:
        case Blob{xs}: unpacked_into(P.packed_decode(kind, to_buffer(xs), 2147483647), acc)
        case _: Some{acc}

def read_occurrence_tag(pair: Value & U32, +kind: U32, acc: List<&2, Value>) -> Maybe<&2, List<&2, Value>>:
  (v, tag) = pair
  read_occurrence_kind(U32.is_eq(kind, tag), kind, v, acc)

# A repeated numeric field accepts interleaved packed and unpacked occurrences.
def read_occurrence_into(same: Bool, kind: U32, v: Value, acc: List<&2, Value>) -> Maybe<&2, List<&2, Value>>:
  match same:
    case False{}: Some{acc}
    case True{}: read_occurrence_tag(tag_of(v), kind, acc)

def read_many_go(xs: List<&2, Field>, +number: U32, +kind: U32, state: Maybe<&2, List<&2, Value>>) -> Maybe<&2, List<&2, Value>>:
  match xs state:
    case _ None{}: None{}
    case Nil{} Some{acc}: Some{List.reverse(&2, Value, acc)}
    case Con{Field{n, v}, t} Some{acc}:
      read_many_go(t, number, kind, read_occurrence_into(U32.is_eq(n, number), kind, v, acc))

def read_many(number: U32, kind: U32, fields: List<&2, Field>) -> Maybe<&2, List<&2, Value>>:
  read_many_go(fields, number, kind, Some{Nil{}})

def packed_wire(ok: Bool, v: Value) -> Maybe<&1, P.Value>:
  match ok:
    case False{}: None{}
    case True{}: to_scalar(v)

def prepend_pvalue(w: Maybe<&1, P.Value>, acc: List<&1, P.Value>) -> Maybe<&1, List<&1, P.Value>>:
  match w:
    case None{}: None{}
    case Some{v}: Some{Con{v, acc}}

def to_packed_go(xs: List<&2, Value>, +kind: U32, state: Maybe<&1, List<&1, P.Value>>) -> Maybe<&1, List<&1, P.Value>>:
  match xs state:
    case _ None{}: None{}
    case Nil{} Some{acc}: Some{List.reverse(&1, P.Value, acc)}
    case Con{+v, t} Some{acc}:
      to_packed_go(t, kind, prepend_pvalue(packed_wire(matches(kind, v), v), acc))

def packed_bytes(r: Result<&2, &1, P.Error, B.Bytes>) -> Value:
  match r:
    case Fail{e}: Invalid{}
    case Done{b}: Blob{from_buffer(b)}

def packed(r: Maybe<&1, List<&1, P.Value>>) -> Value:
  match r:
    case None{}: Invalid{}
    case Some{vs}: packed_bytes(P.packed_encode(vs, 2147483647))

def pack(kind: U32, values: List<&2, Value>) -> Value:
  packed(to_packed_go(values, kind, Some{Nil{}}))

# A singular embedded message merges occurrences, equivalent to decoding their
# concatenated contents. Validate each boundary first so that a truncated
# occurrence cannot consume bytes from the following occurrence.
def valid_message(r: Result<&2, &1, P.Error, List<&1, P.Field>>) -> Bool:
  match r:
    case Fail{e}: False{}
    case Done{fs}: True{}

type ChildAcc is Data:
  ChildNone{}
  ChildOne{bytes: List<&2, U32>}
  ChildMany{rev: List<&2, U32>}
  ChildBad{}

def child_push(ok: Bool, xs: List<&2, U32>, rev: List<&2, U32>) -> ChildAcc:
  match ok:
    case False{}: ChildBad{}
    case True{}: ChildMany{List.reverse.go(&2, U32, xs, rev)}

def child_merge_two(ok1: Bool, first: List<&2, U32>, +second: List<&2, U32>) -> ChildAcc:
  match ok1:
    case False{}: ChildBad{}
    case True{}:
      ok2 = valid_message(P.decode(to_buffer(second), 2147483647, 100n))
      child_push(ok2, second, List.reverse(&2, U32, first))

def child_step(same: Bool, v: Value, acc: ChildAcc) -> ChildAcc:
  match same:
    case False{}: acc
    case True{}:
      match v:
        case Blob{xs}:
          match acc:
            case ChildNone{}: ChildOne{xs}
            case ChildOne{+first}:
              ok1 = valid_message(P.decode(to_buffer(first), 2147483647, 100n))
              child_merge_two(ok1, first, xs)
            case ChildMany{rev}:
              +bytes = xs
              child_push(valid_message(P.decode(to_buffer(bytes), 2147483647, 100n)), bytes, rev)
            case ChildBad{}: ChildBad{}
        case _: acc

def child_finish(acc: ChildAcc) -> Maybe<&2, Value>:
  match acc:
    case ChildNone{}: None{}
    case ChildOne{xs}: Some{Blob{xs}}
    case ChildMany{rev}: Some{Blob{List.reverse(&2, U32, rev)}}
    case ChildBad{}: Some{Invalid{}}

def child_go(xs: List<&2, Field>, +number: U32, acc: ChildAcc) -> Maybe<&2, Value>:
  match xs:
    case Nil{}: child_finish(acc)
    case Con{Field{n, v}, t}: child_go(t, number, child_step(U32.is_eq(n, number), v, acc))

def child(number: U32, fields: List<&2, Field>) -> Maybe<&2, Value>:
  child_go(fields, number, ChildNone{})

def get_bytes(v: Value) -> Maybe<&2, List<&2, U32>>:
  match v:
    case Blob{xs}: Some{xs}
    case _: None{}

def put_bytes(xs: List<&2, U32>) -> Value:
  Blob{xs}

def got_string(r: Result<&2, &2, P.Error, String>) -> Maybe<&2, String>:
  match r:
    case Fail{e}: None{}
    case Done{s}: Some{s}

def read_string_checked(len: Maybe<&2, U32>, xs: List<&2, U32>) -> Maybe<&2, String>:
  match len:
    case None{}: None{}
    case Some{n}: got_string(P.to_string(P.Blob{to_buffer_len(xs, n)}))

def get_string(v: Value) -> Maybe<&2, String>:
  match v:
    case Blob{+xs}: read_string_checked(checked_len_go(xs, 0, True{}), xs)
    case _: None{}

# Strings must be valid UTF-8 even if another singular occurrence overwrites
# them. The ordinary typed getter will validate the final occurrence.
def replace_string(prev: Maybe<&2, Value>, next: Value) -> Maybe<&2, Value>:
  match prev:
    case None{}: Some{next}
    case Some{v}:
      Some{Bool.pick(Value, Maybe.is_some(&2, String, get_string(v)), next, Invalid{})}

def last_string_match(same: Bool, v: Value, prev: Maybe<&2, Value>) -> Maybe<&2, Value>:
  match same:
    case False{}: prev
    case True{}:
      match v:
        case Blob{xs}: replace_string(prev, Blob{xs})
        case _: prev

def last_string_go(xs: List<&2, Field>, +number: U32, prev: Maybe<&2, Value>) -> Maybe<&2, Value>:
  match xs:
    case Nil{}: prev
    case Con{Field{n, v}, t}:
      last_string_go(t, number, last_string_match(U32.is_eq(number, n), v, prev))

def last_string(number: U32, fields: List<&2, Field>) -> Maybe<&2, Value>:
  last_string_go(fields, number, None{})

def string_value(r: Result<&2, &1, P.Error, P.Value>) -> Value:
  match r:
    case Fail{e}: Invalid{}
    case Done{v}: from_scalar(v)

def put_string(s: String) -> Value:
  string_value(P.from_string(s))

# Protobuf's 32-bit scalar conversions truncate varints to their low 32 bits.
def get_uint32(v: Value) -> Maybe<&2, U32>:
  match v:
    case Var{h, l}: Some{l}
    case _: None{}

def put_uint32(n: U32) -> Value:
  Var{0, n}

def get_int32(v: Value) -> Maybe<&2, U32>:
  get_uint32(v)

def put_int32(n: U32) -> Value:
  from_scalar(P.from_int32(n))

def get_sint32(v: Value) -> Maybe<&2, U32>:
  Maybe.map(&2, U32, U32, x => P.unzigzag32(x), get_uint32(v))

def put_sint32(n: U32) -> Value:
  from_scalar(P.from_sint32(n))

def get_fixed32(v: Value) -> Maybe<&2, U32>:
  match v:
    case W32{w}: Some{w}
    case _: None{}

def put_fixed32(n: U32) -> Value:
  W32{n}

def get_sfixed32(v: Value) -> Maybe<&2, U32>:
  get_fixed32(v)

def put_sfixed32(n: U32) -> Value:
  put_fixed32(n)

def get_uint64(v: Value) -> Maybe<&2, Word64>:
  match v:
    case Var{h, l}: Some{Word64{h, l}}
    case _: None{}

def put_uint64(n: Word64) -> Value:
  Word64{h, l} = n
  Var{h, l}

def get_int64(v: Value) -> Maybe<&2, Word64>:
  get_uint64(v)

def put_int64(w: Word64) -> Value:
  put_uint64(w)

def word_of(w: P.Word64) -> Word64:
  P.Word64{h, l} = w
  Word64{h, l}

def get_sint64(v: Value) -> Maybe<&2, Word64>:
  match v:
    case Var{h, l}: Some{word_of(P.Word64.unzigzag(P.Word64{h, l}))}
    case _: None{}

def put_sint64(w: Word64) -> Value:
  Word64{h, l} = w
  from_scalar(P.from_sint64(P.Word64{h, l}))

def get_fixed64(v: Value) -> Maybe<&2, Word64>:
  match v:
    case W64{h, l}: Some{Word64{h, l}}
    case _: None{}

def put_fixed64(w: Word64) -> Value:
  Word64{h, l} = w
  W64{h, l}

def get_sfixed64(v: Value) -> Maybe<&2, Word64>:
  get_fixed64(v)

def put_sfixed64(w: Word64) -> Value:
  put_fixed64(w)

def get_bool(v: Value) -> Maybe<&2, Bool>:
  match v:
    case Var{h, l}: Some{Bool.not(U32.is_zero(U32.or(h, l)))}
    case _: None{}

def put_bool(b: Bool) -> Value:
  put_uint32(Bool.to_u32(b))

def get_float(v: Value) -> Maybe<&2, F32>:
  Maybe.map(&2, U32, F32, P.float_of_bits, get_fixed32(v))

def put_float(f: F32) -> Value:
  W32{F32.bits(f)}

# Doubles preserve all IEEE-754 payload bits, including signed zero and NaNs.
def get_double(v: Value) -> Maybe<&2, Word64>:
  get_fixed64(v)

def put_double(w: Word64) -> Value:
  put_fixed64(w)
