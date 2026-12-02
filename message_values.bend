import Base
import ./runtime.bend as R

# A missing field is distinct from a present field with an invalid payload.
def optional(~A: Data, ~get: R.Value -> Maybe<&2, A>, v: Maybe<&2, R.Value>) -> Maybe<&2, Maybe<&2, A>>:
  match v:
    case None{}: Some{None{}}
    case Some{x}: Maybe.map(&2, A, Maybe<&2, A>, y => Some{y}, get(x))

def scalar(~A: Data, ~get: R.Value -> Maybe<&2, A>, v: Maybe<&2, R.Value>, d: A) -> Maybe<&2, A>:
  match v:
    case None{}: Some{d}
    case Some{x}: get(x)

def list_prepend(-A: Data, item: Maybe<&2, A>, acc: List<&2, A>) -> Maybe<&2, List<&2, A>>:
  match item:
    case None{}: None{}
    case Some{h}: Some{Con{h, acc}}

def list_go(~A: Data, ~get: R.Value -> Maybe<&2, A>, xs: List<&2, R.Value>, state: Maybe<&2, List<&2, A>>) -> Maybe<&2, List<&2, A>>:
  match xs state:
    case _ None{}: None{}
    case Nil{} Some{acc}: Some{List.reverse(&2, A, acc)}
    case Con{v, t} Some{acc}: list_go(~A, ~get, t, list_prepend(A, get(v), acc))

def list(~A: Data, ~get: R.Value -> Maybe<&2, A>, xs: List<&2, R.Value>) -> Maybe<&2, List<&2, A>>:
  list_go(~A, ~get, xs, Some{Nil{}})

def many(~A: Data, ~get: R.Value -> Maybe<&2, A>, number: U32, wire: U32, fs: List<&2, R.Field>) -> Maybe<&2, List<&2, A>>:
  do Maybe<&2, List<&2, A>>:
    xs : List<&2, R.Value> <- R.read_many(number, wire, fs)
    list_go(~A, ~get, xs, Some{Nil{}})

def emit_optional_into(~A: Data, ~put: A -> R.Value, number: U32, v: Maybe<&2, A>, out: List<&2, R.Field>) -> List<&2, R.Field>:
  match v:
    case None{}: out
    case Some{x}: Con{R.Field{number, put(x)}, out}

def emit_optional(~A: Data, ~put: A -> R.Value, number: U32, v: Maybe<&2, A>) -> List<&2, R.Field>:
  emit_optional_into(~A, ~put, number, v, Nil{})

def emit_unless_into(empty: Bool, number: U32, value: R.Value, out: List<&2, R.Field>) -> List<&2, R.Field>:
  match empty:
    case True{}: out
    case False{}: Con{R.Field{number, value}, out}

def zero(v: R.Value) -> Bool:
  match v:
    case R.Var{hi, lo}: U32.is_zero(hi) && U32.is_zero(lo)
    case R.W32{bits}: U32.is_zero(bits)
    case R.W64{hi, lo}: U32.is_zero(hi) && U32.is_zero(lo)
    case R.Blob{Nil{}}: True{}
    case _: False{}

def emit_scalar_into(number: U32, value: R.Value, out: List<&2, R.Field>) -> List<&2, R.Field>:
  match value:
    case R.Var{+hi, +lo}: emit_unless_into(U32.is_zero(hi) && U32.is_zero(lo), number, R.Var{hi, lo}, out)
    case R.W32{+bits}: emit_unless_into(U32.is_zero(bits), number, R.W32{bits}, out)
    case R.W64{+hi, +lo}: emit_unless_into(U32.is_zero(hi) && U32.is_zero(lo), number, R.W64{hi, lo}, out)
    case R.Blob{Nil{}}: out
    case R.Blob{Con{h, t}}: Con{R.Field{number, R.Blob{Con{h, t}}}, out}
    case other: Con{R.Field{number, other}, out}

def emit_scalar(number: U32, value: R.Value) -> List<&2, R.Field>:
  emit_scalar_into(number, value, Nil{})

def unpacked_rev(~A: Data, ~put: A -> R.Value, +number: U32, xs: List<&2, A>, acc: List<&2, R.Field>) -> List<&2, R.Field>:
  match xs:
    case Nil{}: acc
    case Con{h, t}: unpacked_rev(~A, ~put, number, t, Con{R.Field{number, put(h)}, acc})

def unpacked_into(~A: Data, ~put: A -> R.Value, number: U32, xs: List<&2, A>, out: List<&2, R.Field>) -> List<&2, R.Field>:
  List.reverse.go(&2, R.Field, unpacked_rev(~A, ~put, number, xs, Nil{}), out)

def unpacked(~A: Data, ~put: A -> R.Value, number: U32, xs: List<&2, A>) -> List<&2, R.Field>:
  unpacked_into(~A, ~put, number, xs, Nil{})

def values_go(~A: Data, ~put: A -> R.Value, xs: List<&2, A>, acc: List<&2, R.Value>) -> List<&2, R.Value>:
  match xs:
    case Nil{}: List.reverse(&2, R.Value, acc)
    case Con{h, t}: values_go(~A, ~put, t, Con{put(h), acc})

def values(~A: Data, ~put: A -> R.Value, xs: List<&2, A>) -> List<&2, R.Value>:
  values_go(~A, ~put, xs, Nil{})

def packed_into(~A: Data, ~put: A -> R.Value, number: U32, wire: U32, xs: List<&2, A>, out: List<&2, R.Field>) -> List<&2, R.Field>:
  match xs:
    case Nil{}: out
    case Con{h, t}: Con{R.Field{number, R.pack(wire, values_go(~A, ~put, t, [put(h)]))}, out}

def packed(~A: Data, ~put: A -> R.Value, number: U32, wire: U32, xs: List<&2, A>) -> List<&2, R.Field>:
  packed_into(~A, ~put, number, wire, xs, Nil{})

def to_map(~A: Data, ~key: A -> String, xs: List<&2, A>, acc: Map<&2, A>) -> Map<&2, A>:
  match xs:
    case Nil{}: acc
    case Con{+entry, rest}:
      to_map(~A, ~key, rest, Map.set(&2, A, acc, key(entry), entry))

def word_key(w: R.Word64) -> String:
  R.Word64{hi, lo} = w
  U32.show(hi) ++ "/" ++ U32.show(lo)

def blob(b: Maybe<&2, List<&2, U32>>) -> R.Value:
  match b:
    case None{}: R.Invalid{}
    case Some{bs}: R.Blob{bs}

def checked(ok: Bool) -> Maybe<&2, Unit>:
  match ok:
    case False{}: None{}
    case True{}: Some{Unit{}}

# For message-valued oneof members, only the final uninterrupted run of the
# active member merges. Unrelated fields and mismatched wire types are ignored.
type Choice is Data:
  Choice{number: U32, fields: List<&2, R.Field>, discarded: List<&2, R.Field>}

def select_step(hit: Bool, same: Bool, +n: U32, v: R.Value, active: U32, acc: List<&2, R.Field>, discarded: List<&2, R.Field>) -> Choice:
  match hit same:
    case False{} _: Choice{active, acc, discarded}
    case True{} False{}: Choice{n, [R.Field{n, v}], List.reverse.go(&2, R.Field, acc, discarded)}
    case True{} True{}: Choice{n, Con{R.Field{n, v}, acc}, discarded}

def select_known(fs: List<&2, R.Field>, state: Choice) -> Choice:
  match fs:
    case Nil{}:
      Choice{n, acc, discarded} = state
      Choice{n, List.reverse(&2, R.Field, acc), discarded}
    case Con{R.Field{+n, v}, t}:
      Choice{+i, acc, discarded} = state
      select_known(t, select_step(True{}, U32.is_eq(n, i), n, v, i, acc, discarded))

# Schemas generated before indexed decoding supplied the member list at
# selection time. They may share this module with newly generated schemas.
type Member is Data:
  Member{number: U32, wire: U32}

def belongs_go(xs: List<&2, Member>, +n: U32, +w: U32, hit: Bool) -> Bool:
  match xs hit:
    case _ True{}: True{}
    case Nil{} False{}: False{}
    case Con{Member{i, mw}, t} False{}: belongs_go(t, n, w, U32.is_eq(i, n) && U32.is_eq(mw, w))

def belongs(xs: List<&2, Member>, n: U32, v: R.Value) -> Bool:
  belongs_go(xs, n, R.wire_kind(v), False{})

def select(fs: List<&2, R.Field>, +members: List<&2, Member>, state: Choice) -> Choice:
  match fs:
    case Nil{}: select_known(Nil{}, state)
    case Con{R.Field{+n, +v}, t}:
      Choice{+i, acc, discarded} = state
      select(t, members, select_step(belongs(members, n, v), U32.is_eq(n, i), n, v, i, acc, discarded))

# Repeated numeric values may be packed. For strings, bytes, and messages
# the ordinary wire type is already length-delimited.
def repeated_wire(normal: U32, +wire: U32) -> Bool:
  U32.is_eq(wire, normal) || U32.is_eq(wire, 2)

# The generated classifier assigns each declared field or oneof a numeric
# bucket. Key zero collects unknowns in schemas generated with preserve_unknown.
# Descend by low key bits so ordinary low field numbers need only a few nodes.
type FieldIndex is Data:
  EmptyIndex{}
  FieldNode{here: List<&2, R.Field>, even: FieldIndex, odd: FieldIndex}

# Each step shifts one bit out of a U32. The zero-fuel case has key zero.
def even_key(key: U32) -> Bool:
  U32.is_zero(U32.and(key, 1))

def index_here(field: R.Field, index: FieldIndex) -> FieldIndex:
  match index:
    case EmptyIndex{}: FieldNode{[field], EmptyIndex{}, EmptyIndex{}}
    case FieldNode{here, even, odd}: FieldNode{Con{field, here}, even, odd}

def index_put_go(fuel: Nat, done: Bool, is_even: Bool, key: U32, field: R.Field, index: FieldIndex) -> FieldIndex:
  match fuel:
    case 0n: index
    case 1n+p:
      match done:
        case True{}: index_here(field, index)
        case False{}:
          match is_even:
            case True{}:
              match index:
                case EmptyIndex{}:
                  +next = U32.shr(key)
                  FieldNode{Nil{}, index_put_go(p, U32.is_zero(next), even_key(next), next, field, EmptyIndex{}), EmptyIndex{}}
                case FieldNode{here, even, odd}:
                  +next = U32.shr(key)
                  FieldNode{here, index_put_go(p, U32.is_zero(next), even_key(next), next, field, even), odd}
            case False{}:
              match index:
                case EmptyIndex{}:
                  +next = U32.shr(key)
                  FieldNode{Nil{}, EmptyIndex{}, index_put_go(p, U32.is_zero(next), even_key(next), next, field, EmptyIndex{})}
                case FieldNode{here, even, odd}:
                  +next = U32.shr(key)
                  FieldNode{here, even, index_put_go(p, U32.is_zero(next), even_key(next), next, field, odd)}

def index_put(fuel: Nat, +key: U32, field: R.Field, index: FieldIndex) -> FieldIndex:
  index_put_go(fuel, U32.is_zero(key), even_key(key), key, field, index)

def index_step_keep(skip: Bool, key: U32, f: R.Field, index: FieldIndex) -> FieldIndex:
  match skip:
    case True{}: index
    case False{}: index_put(32n, key, f, index)

def index_step(+key: U32, keep_unknown: Bool, f: R.Field, index: FieldIndex) -> FieldIndex:
  index_step_keep(U32.is_zero(key) && Bool.not(keep_unknown), key, f, index)

def index_field(~route: U32 -> U32 -> U32, keep_unknown: Bool, +n: U32, pair: R.Value & U32, index: FieldIndex) -> FieldIndex:
  (v, tag) = pair
  index_step(route(n, tag), keep_unknown, R.Field{n, v}, index)

def index_go(~route: U32 -> U32 -> U32, +keep_unknown: Bool, fs: List<&2, R.Field>, index: FieldIndex) -> FieldIndex:
  match fs:
    case Nil{}: index
    case Con{R.Field{n, v}, rest}:
      index_go(~route, keep_unknown, rest, index_field(~route, keep_unknown, n, R.tag_of(v), index))

def index(~route: U32 -> U32 -> U32, keep_unknown: Bool, fs: List<&2, R.Field>) -> FieldIndex:
  index_go(~route, keep_unknown, List.reverse(&2, R.Field, fs), EmptyIndex{})

def bucket_go(index: FieldIndex, done: Bool, is_even: Bool, key: U32) -> List<&2, R.Field>:
  match index:
    case EmptyIndex{}: Nil{}
    case FieldNode{fs, even, odd}:
      match done:
        case True{}: fs
        case False{}:
          match is_even:
            case True{}:
              +next = U32.shr(key)
              bucket_go(even, U32.is_zero(next), even_key(next), next)
            case False{}:
              +next = U32.shr(key)
              bucket_go(odd, U32.is_zero(next), even_key(next), next)

def bucket(index: FieldIndex, +key: U32) -> List<&2, R.Field>:
  bucket_go(index, U32.is_zero(key), even_key(key), key)
