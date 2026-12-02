import Base
import ./model.bend as M

# Scalar maps are indexed by FieldDescriptorProto.Type.
def scalar_name(kind: U32) -> String:
  match kind:
    case 1: "double"
    case 2: "float"
    case 3: "int64"
    case 4: "uint64"
    case 5: "int32"
    case 6: "fixed64"
    case 7: "fixed32"
    case 8: "bool"
    case 9: "string"
    case 12: "bytes"
    case 13: "uint32"
    case 15: "sfixed32"
    case 16: "sfixed64"
    case 17: "sint32"
    case 18: "sint64"
    case _: ""

def wire(kind: U32) -> String:
  match kind:
    case 1: "1"
    case 2: "5"
    case 6: "1"
    case 7: "5"
    case 9: "2"
    case 11: "2"
    case 12: "2"
    case 15: "5"
    case 16: "1"
    case _: "0"

def bare(kind: U32, target: String) -> String:
  match kind:
    case 1: "R.Word64"
    case 2: "F32"
    case 3: "R.Word64"
    case 4: "R.Word64"
    case 6: "R.Word64"
    case 8: "Bool"
    case 9: "String"
    case 11: M.name(target)
    case 12: "List<&2, U32>"
    case 14: M.name(target)
    case 16: "R.Word64"
    case 18: "R.Word64"
    case _: "U32"

def default_value(kind: U32, target: String) -> String:
  match kind:
    case 1: "R.Word64{0, 0}"
    case 2: "0.0"
    case 3: "R.Word64{0, 0}"
    case 4: "R.Word64{0, 0}"
    case 6: "R.Word64{0, 0}"
    case 8: "False{}"
    case 9: "\"\""
    case 11: "None{}"
    case 12: "Nil{}"
    case 14: M.name(target) ++ "{0}"
    case 16: "R.Word64{0, 0}"
    case 18: "R.Word64{0, 0}"
    case _: "0"

def convert(+kind: U32, target: String, +verb: String) -> String:
  match kind:
    case 11: M.name(target) ++ "." ++ verb
    case 14: M.name(target) ++ "." ++ verb
    case _: "R." ++ verb ++ "_" ++ scalar_name(kind)

# Slots bind the generated record label, type, default, and wire expressions
# together so their order is identical in the type, encoder, and decoder.
type Slot is Data:
  Slot{label: String, ty: String, zero: String, read: String, write: String, bucket: String}

def field_bucket(num: U32) -> String:
  U32.show(U32.shln(num, 1n))

def oneof_bucket(i: U32) -> String:
  U32.show(U32.add(U32.shln(i, 1n), 1))

def singular_slot(optional: Bool, +n: String, +ty: String, +num: String, bucket: String, get: String, put: String, lookup: String, +d: String) -> Slot:
  match optional:
    case True{}:
      Slot{n, "Maybe<&2, " ++ ty ++ ">", "None{}",
        M.cat(["V.optional(~", ty, ", ~", get, ", ", lookup, ")"]),
        M.cat(["V.emit_optional_into(~", ty, ", ~", put, ", ", num, ", ", n, ", out)"]),
        bucket}
    case False{}:
      Slot{n, ty, d,
        M.cat(["V.scalar(~", ty, ", ~", get, ", ", lookup, ", ", d, ")"]),
        M.cat(["V.emit_scalar_into(", num, ", ", put, "(", n, "), out)"]),
        bucket}

def last_field(kind: U32, num: String, w: String) -> String:
  match kind:
    case 9: "R.last_string(" ++ num ++ ", fs)"
    case _: "R.last(" ++ num ++ ", " ++ w ++ ", fs)"

def scalar_slot(n: String, +number: U32, +kind: U32, +target: String, optional: Bool) -> Slot:
  +num = U32.show(number)
  lookup = last_field(kind, num, wire(kind))
  singular_slot(optional, n, bare(kind, target), num, field_bucket(number), convert(kind, target, "get"), convert(kind, target, "put"), lookup, default_value(kind, target))

def many_write_into(packed: Bool, +ty: String, put: String, num: String, w: String, value: String) -> String:
  match packed:
    case True{}: M.cat(["V.packed_into(~", ty, ", ~", put, ", ", num, ", ", w, ", ", value, ", out)"])
    case False{}: M.cat(["V.unpacked_into(~", ty, ", ~", put, ", ", num, ", ", value, ", out)"])

def repeated_slot(is_map: Bool, +n: String, +number: U32, +kind: U32, +target: String, packed: Bool) -> Slot:
  match is_map:
    case True{}:
      +num = U32.show(number)
      +ty = M.name(target)
      read = M.cat(["Maybe.map(&2, List<&2, ", ty, ">, Map<&2, ", ty, ">, xs => V.to_map(~", ty, ", ~", ty, ".key, xs, MTip{}), V.many(~", ty, ", ~", ty, ".get, ", num, ", 2, fs))"])
      write = many_write_into(False{}, ty, ty ++ ".put", num, "2", "Map.values(&2, " ++ ty ++ ", " ++ n ++ ")")
      Slot{n, "Map<&2, " ++ ty ++ ">", "MTip{}", read, write, field_bucket(number)}
    case False{}:
      +num = U32.show(number)
      +ty = bare(kind, target)
      +w = wire(kind)
      read = M.cat(["V.many(~", ty, ", ~", convert(kind, target, "get"), ", ", num, ", ", w, ", fs)"])
      write = many_write_into(packed, ty, convert(kind, target, "put"), num, w, n)
      Slot{n, "List<&2, " ++ ty ++ ">", "Nil{}", read, write, field_bucket(number)}

def singular_field_slot(is_msg: Bool, +n: String, +number: U32, kind: U32, target: String, optional: Bool) -> Slot:
  match is_msg:
    case True{}:
      +ty = M.name(target)
      +num = U32.show(number)
      read = M.cat(["V.optional(~", ty, ", ~", ty, ".get, R.child(", num, ", fs))"])
      write = M.cat(["V.emit_optional_into(~", ty, ", ~", ty, ".put, ", num, ", ", n, ", out)"])
      Slot{n, "Maybe<&2, " ++ ty ++ ">", "None{}", read, write, field_bucket(number)}
    case False{}: scalar_slot(n, number, kind, target, optional)

def field_slot(repeated: Bool, is_map: Bool, n: String, number: U32, +kind: U32, target: String, optional: Bool, packed: Bool) -> Slot:
  match repeated:
    case True{}: repeated_slot(is_map, n, number, kind, target, packed)
    case False{}: singular_field_slot(U32.is_eq(kind, 11), n, number, kind, target, optional)

def slot_decl(s: Slot) -> String:
  Slot{n, t, _, _, _, _} = s
  n ++ ": " ++ t

def slot_name(s: Slot) -> String:
  Slot{n, _, _, _, _, _} = s
  n

def slot_zero(s: Slot) -> String:
  Slot{_, _, z, _, _, _} = s
  z

def join_slots_go(~show: Slot -> String, xs: List<&2, Slot>, acc: String) -> String:
  match xs:
    case Nil{}: String.reverse(acc)
    case Con{h, Nil{}}: String.reverse(String.reverse.go(show(h), acc))
    case Con{h, Con{hh, tt}}:
      join_slots_go(~show, Con{hh, tt}, String.reverse.go(", ", String.reverse.go(show(h), acc)))

def join_slots(~show: Slot -> String, xs: List<&2, Slot>) -> String:
  join_slots_go(~show, xs, "")

def push_read_bucket(indexed: Bool, key: String, acc: String) -> String:
  match indexed:
    case True{}: String.reverse.go(")\n", String.reverse.go(key, String.reverse.go("    fs : List<&2, R.Field> = V.bucket(index, ", acc)))
    case False{}: acc

def reads_go(xs: List<&2, Slot>, +indexed: Bool, acc: String) -> String:
  match xs:
    case Nil{}: String.reverse(acc)
    case Con{Slot{n, t, _, read, _, key}, rest}:
      a1 = push_read_bucket(indexed, key, acc)
      a2 = String.reverse.go(n, String.reverse.go("    ", a1))
      a3 = String.reverse.go(t, String.reverse.go(" : ", a2))
      a4 = String.reverse.go("\n", String.reverse.go(read, String.reverse.go(" <- ", a3)))
      reads_go(rest, indexed, a4)

def reads(xs: List<&2, Slot>, indexed: Bool) -> String:
  reads_go(xs, indexed, "")

def writes_go(reversed: List<&2, Slot>, acc: String) -> String:
  match reversed:
    case Nil{}: String.reverse(acc)
    case Con{Slot{_, _, _, _, write, _}, rest}:
      writes_go(rest, String.reverse.go("\n", String.reverse.go(write, String.reverse.go("  out = ", acc))))

def writes_encode(preserve: Bool, reversed: List<&2, Slot>) -> String:
  match preserve:
    case False{}: writes_go(reversed, "")
    case True{}:
      match reversed:
        case Nil{}: ""
        case Con{_, rest}: writes_go(rest, "")

def map_set(msgs: List<&2, M.Message>, acc: Set()) -> Set():
  match msgs:
    case Nil{}: acc
    case Con{M.Message{n, _, _, True{}}, t}: map_set(t, Set.add(acc, n))
    case Con{_, t}: map_set(t, acc)

# Embedded messages normally track presence. A map value instead defaults
# to the empty instance of its declared value type.
def map_value_slot(is_map_val: Bool, number: U32, kind: U32, n: String, target: String, rep: Bool, entry: Bool, opt: Bool, packed: Bool) -> Slot:
  match is_map_val:
    case True{}:
      +ty = M.name(target)
      +name = "f_" ++ M.ident(n)
      read = M.cat(["V.scalar(~", ty, ", ~", ty, ".get, R.child(2, fs), ", ty, ".default())"])
      write = M.cat(["Con{R.Field{2, ", ty, ".put(", name, ")}, out}"])
      Slot{name, ty, ty ++ ".default()", read, write, field_bucket(2)}
    case False{}: field_slot(rep, entry, "f_" ++ M.ident(n), number, kind, target, opt, packed)

def map_value_field(map_entry: Bool, +number: U32, +kind: U32, n: String, target: String, rep: Bool, entry: Bool, opt: Bool, packed: Bool) -> Slot:
  map_value_slot(map_entry && U32.is_eq(number, 2) && U32.is_eq(kind, 11), number, kind, n, target, rep, entry, opt, packed)

def field_checked(check: Set() & Bool, map_entry: Bool, number: U32, kind: U32, n: String, target: String, rep: Bool, opt: Bool, packed: Bool, acc: List<&2, Slot>) -> Set() & List<&2, Slot>:
  (maps, entry) = check
  (maps, Con{map_value_field(map_entry, number, kind, n, target, rep, entry, opt, packed), acc})

def check_map_entry(may_be_map: Bool, maps: Set(), target: String) -> Set() & Bool:
  match may_be_map:
    case True{}: Set.has(maps, target)
    case False{}: (maps, False{})

def fields_go(xs: List<&2, M.Field>, state: Set() & List<&2, Slot>, +map_entry: Bool) -> List<&2, Slot>:
  match xs:
    case Nil{}:
      (_, acc) = state
      List.reverse(&2, Slot, acc)
    case Con{M.Field{_, _, _, _, _, _, Some{_}, _}, rest}: fields_go(rest, state, map_entry)
    case Con{M.Field{n, number, +kind, +target, +rep, opt, None{}, packed}, rest}:
      (maps, acc) = state
      checked = check_map_entry(rep && U32.is_eq(kind, 11), maps, target)
      fields_go(rest, field_checked(checked, map_entry, number, kind, n, target, rep, opt, packed, acc), map_entry)

def fields(xs: List<&2, M.Field>, maps: Set(), map_entry: Bool) -> List<&2, Slot>:
  fields_go(xs, (maps, Nil{}), map_entry)

def same_group(g: Maybe<&2, U32>, i: U32) -> Bool:
  match g:
    case None{}: False{}
    case Some{idx}: U32.is_eq(idx, i)

def group_fields_go(xs: List<&2, M.Field>, +i: U32, acc: List<&2, M.Field>) -> List<&2, M.Field>:
  match xs:
    case Nil{}: List.reverse(&2, M.Field, acc)
    case Con{+f, rest}:
      M.Field{_, _, _, _, _, _, g, _} = f
      group_fields_go(rest, i, List.filter.put(M.Field, f, acc, same_group(g, i)))

def group_fields(xs: List<&2, M.Field>, i: U32) -> List<&2, M.Field>:
  group_fields_go(xs, i, Nil{})

def choice_stem(n: String, i: U32) -> String:
  U32.show(i) ++ "_" ++ n

def choice_type(n: String, i: U32) -> String:
  "Oneof_" ++ choice_stem(n, i)

def choice_con(stem: String, f: String) -> String:
  "Choice_" ++ stem ++ "_" ++ M.ident(f)

def choice_slot(members: List<&2, M.Field>, +n: String, +name: String, +i: U32, acc: List<&2, Slot>) -> List<&2, Slot>:
  match members:
    case Nil{}: acc
    case Con{_, _}:
      +ty = choice_type(n, i)
      +label = "o_" ++ M.ident(name)
      Con{Slot{label, "Maybe<&2, " ++ ty ++ ">", "None{}", ty ++ ".read(fs)", ty ++ ".write_into(" ++ label ++ ", out)", oneof_bucket(i)}, acc}

def choices_go(gs: List<&2, String>, +n: String, +xs: List<&2, M.Field>, +i: U32, acc: List<&2, Slot>) -> List<&2, Slot>:
  match gs:
    case Nil{}: List.reverse(&2, Slot, acc)
    case Con{g, t}: choices_go(t, n, xs, U32.add(i, 1), choice_slot(group_fields(xs, i), n, g, i, acc))

def variants_go(xs: List<&2, M.Field>, +stem: String, acc: String) -> String:
  match xs:
    case Nil{}: String.reverse(acc)
    case Con{M.Field{f, _, k, target, _, _, _, _}, t}:
      a1 = String.reverse.go(choice_con(stem, f), String.reverse.go("  ", acc))
      a2 = String.reverse.go("}\n", String.reverse.go(bare(k, target), String.reverse.go("{value: ", a1)))
      variants_go(t, stem, a2)

def choice_decls(mem: List<&2, M.Field>, +stem: String) -> String:
  match mem:
    case Nil{}: ""
    case Con{h, t}: M.cat(["type Oneof_", stem, " is Data:\n", variants_go(Con{h, t}, stem, ""), "\n"])

def oneof_decls_go(gs: List<&2, String>, +n: String, +xs: List<&2, M.Field>, +i: U32, acc: String) -> String:
  match gs:
    case Nil{}: String.reverse(acc)
    case Con{_, t}:
      oneof_decls_go(t, n, xs, U32.add(i, 1), String.reverse.go(choice_decls(group_fields(xs, i), choice_stem(n, i)), acc))

def reads_blob(kind: U32, +num: String, w: String) -> String:
  match kind:
    case 11: "R.child(" ++ num ++ ", fs)"
    case k: last_field(k, num, w)

def choice_reads_go(ms: List<&2, M.Field>, +choice: String, +stem: String, acc: String) -> String:
  match ms:
    case Nil{}: String.reverse(String.reverse.go("    case _: Some{None{}}\n\n", acc))
    case Con{M.Field{f, number, +kind, +target, _, _, _, _}, t}:
      +num = U32.show(number)
      ty = bare(kind, target)
      selected = reads_blob(kind, num, wire(kind))
      # Selected cases have a present, correctly tagged wire value.
      item = M.cat(["    case ", num, ":\n      do Maybe<&2, Maybe<&2, ", choice, ">>:\n        raw : R.Value <- ",
        selected, "\n        v : ", ty, " <- ", convert(kind, target, "get"), "(raw)\n        return Some{",
        choice_con(stem, f), "{v}}\n"])
      choice_reads_go(t, choice, stem, String.reverse.go(item, acc))

def choice_writes_into_go(ms: List<&2, M.Field>, +stem: String, acc: String) -> String:
  match ms:
    case Nil{}: String.reverse(SCon{'\n', acc})
    case Con{M.Field{f, number, kind, target, _, _, _, _}, t}:
      item = M.cat(["        case ", choice_con(stem, f), "{v}: Con{R.Field{", U32.show(number), ", ", convert(kind, target, "put"), "(v)}, out}\n"])
      choice_writes_into_go(t, stem, String.reverse.go(item, acc))

def validate_member(kind: U32, number: U32, +target: String) -> String:
  match kind:
    case 9: "    case " ++ U32.show(number) ++ ": Maybe.is_some(&2, String, R.get_string(v))\n"
    case 11:
      +ty = M.name(target)
      M.cat(["    case ", U32.show(number), ": Maybe.is_some(&2, ", ty, ", ", ty, ".get(v))\n"])
    case _: ""

def validate_cases_go(ms: List<&2, M.Field>, acc: String) -> String:
  match ms:
    case Nil{}: String.reverse(acc)
    case Con{M.Field{_, num, k, target, _, _, _, _}, t}:
      validate_cases_go(t, String.reverse.go(validate_member(k, num, target), acc))

def choice_validation(cases: String, +ty: String, +opt: String) -> String:
  match cases:
    case SNil{}:
      M.cat(["def ", ty, ".validate(s: V.Choice) -> Maybe<&2, ", opt, ">:\n  V.Choice{n, fields, _} = s\n  ", ty, ".selected(n, fields)\n\n"])
    case SCon{h, t}:
      M.cat([
        "def ", ty, ".valid(f: R.Field) -> Bool:\n  R.Field{n, v} = f\n  match n:\n", SCon{h, t}, "    case _: True{}\n\n",
        "def ", ty, ".validate(s: V.Choice) -> Maybe<&2, ", opt, ">:\n  V.Choice{n, fields, discarded} = s\n  do Maybe<&2, ", opt, ">:\n    ok : Unit <- V.checked(List.all(~&2, ~R.Field, ~", ty, ".valid, discarded))\n    ", ty, ".selected(n, fields)\n\n"
      ])

def oneof_code(ms: List<&2, M.Field>, +stem: String) -> String:
  match ms:
    case Nil{}: ""
    case Con{+h, +t}:
      +xs = {Con{h, t} : List<&2, M.Field>}
      +ty = "Oneof_" ++ stem
      +opt = "Maybe<&2, " ++ ty ++ ">"
      M.cat([
        "def ", ty, ".selected(n: U32, fs: List<&2, R.Field>) -> Maybe<&2, ", opt, ">:\n  match n:\n", choice_reads_go(xs, ty, stem, ""),
        choice_validation(validate_cases_go(xs, ""), ty, opt),
        "def ", ty, ".read(fs: List<&2, R.Field>) -> Maybe<&2, ", opt, ">:\n  ", ty, ".validate(V.select_known(fs, V.Choice{0, Nil{}, Nil{}}))\n\n",
        "def ", ty, ".write_into(x: ", opt, ", out: List<&2, R.Field>) -> List<&2, R.Field>:\n  match x:\n    case None{}: out\n    case Some{c}:\n      match c:\n", choice_writes_into_go(xs, stem, ""),
        "def ", ty, ".write(x: ", opt, ") -> List<&2, R.Field>:\n  ", ty, ".write_into(x, Nil{})\n\n"
      ])

def oneof_defs_go(gs: List<&2, String>, +n: String, +xs: List<&2, M.Field>, +i: U32, acc: String) -> String:
  match gs:
    case Nil{}: String.reverse(acc)
    case Con{_, t}:
      oneof_defs_go(t, n, xs, U32.add(i, 1), String.reverse.go(oneof_code(group_fields(xs, i), choice_stem(n, i)), acc))

def unknown_slot(preserve: Bool) -> List<&2, Slot>:
  match preserve:
    case False{}: Nil{}
    case True{}: [Slot{"unknown_fields", "List<&2, R.Field>", "Nil{}", "Some{fs}", "unknown_fields", "0"}]

def message_slots(+fs: List<&2, M.Field>, gs: List<&2, String>, name: String, maps: Set(), entry: Bool, preserve: Bool) -> List<&2, Slot>:
  List.append(&2, Slot, fields(fs, maps, entry), List.append(&2, Slot, choices_go(gs, name, fs, 0, Nil{}), unknown_slot(preserve)))

def message_decl(m: M.Message, maps: Set(), preserve: Bool) -> String:
  M.Message{raw, +fs, +gs, entry} = m
  +n = M.name(raw)
  slots = message_slots(fs, gs, n, maps, entry, preserve)
  M.cat([oneof_decls_go(gs, n, fs, 0, ""), "type ", n, " is Data:\n  ", n, "{", join_slots(~slot_decl, slots), "}\n\n"])

def message_decls_rev(msgs: List<&2, M.Message>, +maps: Set(), +preserve: Bool, acc: List<(Unit -> String)>) -> List<(Unit -> String)>:
  match msgs:
    case Nil{}: acc
    case Con{m, t}: message_decls_rev(t, maps, preserve, Con{u => message_decl(m, maps, preserve), acc})

# Each enum is an open numeric type. Named constants and unknown numbers
# therefore take exactly the same round trip, including negative int32 values.
def constants_go(xs: List<&2, M.EnumValue>, +n: String, acc: String) -> String:
  match xs:
    case Nil{}: String.reverse(acc)
    case Con{M.EnumValue{name, v}, t}:
      a1 = String.reverse.go(n, String.reverse.go("def ", acc))
      a2 = String.reverse.go(M.ident(name), String.reverse.go(".value_", a1))
      a3 = String.reverse.go(n, String.reverse.go("() -> ", a2))
      a4 = String.reverse.go(n, String.reverse.go(":\n  ", a3))
      a5 = String.reverse.go("}\n\n", String.reverse.go(U32.show(v), String.reverse.go("{", a4)))
      constants_go(t, n, a5)

def enum_def(e: M.Enum) -> String:
  M.Enum{raw, vals} = e
  +n = M.name(raw)
  M.cat([
    "type ", n, " is Data:\n  ", n, "{number: U32}\n\n",
    constants_go(vals, n, ""),
    "def ", n, ".get(v: R.Value) -> Maybe<&2, ", n, ">:\n  Maybe.map(&2, U32, ", n, ", x => ", n, "{x}, R.get_int32(v))\n\n",
    "def ", n, ".put(x: ", n, ") -> R.Value:\n  ", n, "{v} = x\n  R.put_int32(v)\n\n"
  ])

def enum_defs_rev(es: List<&2, M.Enum>, acc: List<(Unit -> String)>) -> List<(Unit -> String)>:
  match es:
    case Nil{}: acc
    case Con{e, t}: enum_defs_rev(t, Con{u => enum_def(e), acc})

def key_code(k: U32, n: String) -> String:
  match k:
    case 3: "V.word_key(" ++ n ++ ")"
    case 4: "V.word_key(" ++ n ++ ")"
    case 6: "V.word_key(" ++ n ++ ")"
    case 8: "U32.show(Bool.to_u32(" ++ n ++ "))"
    case 9: n
    case 16: "V.word_key(" ++ n ++ ")"
    case 18: "V.word_key(" ++ n ++ ")"
    case _: "U32.show(" ++ n ++ ")"

def find_map_key_kind(xs: List<&2, M.Field>) -> Maybe<&2, U32>:
  match xs:
    case Nil{}: None{}
    case Con{M.Field{_, 1, k, _, _, _, _, _}, _}: Some{k}
    case Con{_, rest}: find_map_key_kind(rest)

def map_key_body(found: Maybe<&2, U32>, +n: String, preserve: Bool) -> String:
  match found:
    case None{}: ""
    case Some{k}:
      M.cat(["def ", n, ".key(entry: ", n, ") -> String:\n  ", n, Bool.pick(String, preserve, "{key, _, _}", "{key, _}"), " = entry\n  ", key_code(k, "key"), "\n\n"])

def map_key(entry: Bool, n: String, xs: List<&2, M.Field>, preserve: Bool) -> String:
  match entry:
    case False{}: ""
    case True{}: map_key_body(find_map_key_kind(xs), n, preserve)

def adapters(+n: String, +prefix: String) -> String:
  M.cat([
    prefix, "def ", n, ".get(v: R.Value) -> Maybe<&2, ", n, ">:\n  do Maybe<&2, ", n, ">:\n    bytes : List<&2, U32> <- R.get_bytes(v)\n    ", n, ".decode(bytes)\n\n",
    prefix, "def ", n, ".put(x: ", n, ") -> R.Value:\n  V.blob(", n, ".encode_checked(x))\n\n"
  ])

def trailing_adapters(cyclic: Bool, n: String) -> String:
  match cyclic:
    case True{}: ""
    case False{}: adapters(n, "")

def init_message(m: M.Message, maps: Set(), +preserve: Bool) -> String:
  M.Message{raw, +fs, gs, +entry} = m
  +n = M.name(raw)
  slots = message_slots(fs, gs, n, maps, entry, preserve)
  M.cat(["def ", n, ".default() -> ", n, ":\n  ", n, "{", join_slots(~slot_zero, slots), "}\n\n", map_key(entry, n, fs, preserve)])

def defaults_split_rev(xs: List<&2, M.Message>, +maps: Set(), +preserve: Bool,
  ordinary: List<(Unit -> String)>, entries: List<(Unit -> String)>) -> List<(Unit -> String)> & List<(Unit -> String)>:
  match xs:
    case Nil{}: (ordinary, entries)
    case Con{+m, t}:
      M.Message{_, _, _, entry} = m
      match entry:
        case False{}: defaults_split_rev(t, maps, preserve, Con{u => init_message(m, maps, preserve), ordinary}, entries)
        case True{}: defaults_split_rev(t, maps, preserve, ordinary, Con{u => init_message(m, maps, preserve), entries})

def route_bucket(group: Maybe<&2, U32>, number: U32) -> String:
  match group:
    case None{}: field_bucket(number)
    case Some{i}: oneof_bucket(i)

def wire_test(repeated: Bool, w: String) -> String:
  match repeated:
    case True{}: "V.repeated_wire(" ++ w ++ ", wire)"
    case False{}: "U32.is_eq(wire, " ++ w ++ ")"

def route_cases_go(fs: List<&2, M.Field>, acc: String) -> String:
  match fs:
    case Nil{}: String.reverse(String.reverse.go("    case _: 0\n\n", acc))
    case Con{M.Field{_, +num, k, _, rep, _, g, _}, t}:
      a1 = String.reverse.go(": Bool.pick(U32, ", String.reverse.go(U32.show(num), String.reverse.go("    case ", acc)))
      a2 = String.reverse.go(", ", String.reverse.go(wire_test(rep, wire(k)), a1))
      a3 = String.reverse.go(", 0)\n", String.reverse.go(route_bucket(g, num), a2))
      route_cases_go(t, a3)

def in_oneof(f: M.Field) -> Bool:
  M.Field{_, _, _, _, _, _, group, _} = f
  Maybe.is_some(&2, U32, group)

# Small plain records decode faster with direct lookups. A shared index wins
# for wider records and also supplies oneof ordering and the unknown-field bag.
def need_index(slots: List<&2, Slot>, fields: List<&2, M.Field>, preserve: Bool) -> Bool:
  wide = Bool.not(List.is_empty(&2, Slot, List.drop(&2, Slot, slots, 4n)))
  preserve || wide || List.any(~&2, ~M.Field, ~in_oneof, fields)

def classifier(indexed: Bool, name: String, fs: List<&2, M.Field>) -> String:
  match indexed:
    case False{}: ""
    case True{}: M.cat(["def ", name, ".bucket(number: U32, wire: U32) -> U32:\n  match number:\n", route_cases_go(fs, "")])

def build_index(indexed: Bool, name: String, preserve: Bool) -> String:
  match indexed:
    case False{}: ""
    case True{}: M.cat(["    +index : V.FieldIndex = V.index(~", name, ".bucket, ", Bool.pick(String, preserve, "True{}", "False{}"), ", fs)\n"])

def message_defs(m: M.Message, maps: Set(), cyclic: Bool, +preserve: Bool) -> String:
  M.Message{raw, +fs, +gs, map_entry} = m
  +n = M.name(raw)
  +slots = message_slots(fs, gs, n, maps, map_entry, preserve)
  +indexed = need_index(slots, fs, preserve)
  +record = M.cat([n, "{", join_slots(~slot_name, slots), "}"])
  fs_bind = Bool.pick(String, indexed, "    fs", "    +fs")
  out_init = Bool.pick(String, preserve, "unknown_fields", "Nil{}")
  M.cat([
    classifier(indexed, n, fs),
    oneof_defs_go(gs, n, fs, 0, ""),
    "def ", n, ".decode(bytes: List<&2, U32>) -> Maybe<&2, ", n, ">:\n  do Maybe<&2, ", n, ">:\n", fs_bind, " : List<&2, R.Field> <- R.parse(bytes)\n",
    build_index(indexed, n, preserve),
    reads(slots, indexed),
    "    return ", record, "\n\n",
    "def ", n, ".encode_checked(x: ", n, ") -> Maybe<&2, List<&2, U32>>:\n  ", record, " = x\n  out : List<&2, R.Field> = ", out_init, "\n",
    writes_encode(preserve, List.reverse(&2, Slot, slots)),
    "  R.render_checked(out)\n\n",
    "def ", n, ".encode(x: ", n, ") -> Maybe<&2, List<&2, U32>>:\n  ", n, ".encode_checked(x)\n\n",
    trailing_adapters(cyclic, n)
  ])

# Visit child types before emitting the codec that calls them. A reference to
# an active ancestor needs a forward adapter. All other adapters can follow
# their codec definitions, including users of a recursive type.
type Visit is Data:
  EnterType{name: String}
  FinishType{message: M.Message}

type Walk is Data:
  Walk{todo: List<&2, Visit>, unvisited: Map<&2, M.Message>, active: Set(), forward: Set(), finished: List<&2, M.Message>}

def visit_fields_rev(xs: List<&2, M.Field>, rev: List<&2, Visit>) -> List<&2, Visit>:
  match xs:
    case Nil{}: rev
    case Con{M.Field{_, _, 11, name, _, _, _, _}, t}: visit_fields_rev(t, Con{EnterType{name}, rev})
    case Con{_, t}: visit_fields_rev(t, rev)

def visit_fields(xs: List<&2, M.Field>, rest: List<&2, Visit>) -> List<&2, Visit>:
  List.reverse.go(&2, Visit, visit_fields_rev(xs, Nil{}), rest)

def forward_if(active: Bool, names: Set(), target: String) -> Set():
  match active:
    case True{}: Set.add(names, target)
    case False{}: names

def enter_seen(check: Set() & Bool, name: String, todo: List<&2, Visit>, remaining: Map<&2, M.Message>, forward: Set(), finished: List<&2, M.Message>) -> Walk:
  (active, back_edge) = check
  Walk{todo, remaining, active, forward_if(back_edge, forward, name), finished}

def enter(popped: Map<&2, M.Message> & Maybe<&2, M.Message>, +name: String, todo: List<&2, Visit>, active: Set(), forward: Set(), finished: List<&2, M.Message>) -> Walk:
  match popped:
    case Tuple{remaining, Some{+m}}:
      M.Message{_, fields, _, _} = m
      Walk{visit_fields(fields, Con{FinishType{m}, todo}), remaining, Set.add(active, name), forward, finished}
    case Tuple{remaining, None{}}:
      enter_seen(Set.has(active, name), name, todo, remaining, forward, finished)

def walk_step(state: Walk) -> Walk:
  match state:
    case Walk{Con{EnterType{+name}, rest}, remaining, active, forward, finished}:
      enter(Map.pop(&2, M.Message, remaining, name), name, rest, active, forward, finished)
    case Walk{Con{FinishType{+m}, rest}, remaining, active, forward, finished}:
      M.Message{name, _, _, _} = m
      Walk{rest, remaining, Set.del(active, name), forward, Con{m, finished}}
    case done: done

def walk(fuel: Nat, state: Walk) -> Set() & List<&2, M.Message>:
  match fuel state:
    case 0n Walk{_, _, _, forward, finished}: (forward, List.reverse(&2, M.Message, finished))
    case 1n+p Walk{Nil{}, _, _, forward, finished}: (forward, List.reverse(&2, M.Message, finished))
    case 1n+p state: walk(p, walk_step(state))

# Every root is entered once and every visited message adds one leave event
# and at most one enter per field. This bounds the work even for mutual cycles.
def order(xs: List<&2, M.Message>, remaining: Map<&2, M.Message>, roots: List<&2, Visit>, fuel: Nat) -> Set() & List<&2, M.Message>:
  match xs:
    case Nil{}: walk(fuel, Walk{List.reverse(&2, Visit, roots), remaining, Set.new(), Set.new(), Nil{}})
    case Con{+m, t}:
      M.Message{+name, fields, _, _} = m
      budget = Nat.add(2n, List.length(&2, M.Field, fields))
      order(t, Map.set(&2, M.Message, remaining, name, m), Con{EnterType{name}, roots}, Nat.add(budget, fuel))

def def_step(check: Set() & Bool, m: M.Message, maps: Set(), preserve: Bool, acc: List<(Unit -> String)>) -> Set() & List<(Unit -> String)>:
  (forward, declared) = check
  (forward, Con{u => message_defs(m, maps, declared, preserve), acc})

def definitions_rev(xs: List<&2, M.Message>, state: Set() & List<(Unit -> String)>, +maps: Set(), +preserve: Bool) -> List<(Unit -> String)>:
  match xs:
    case Nil{}:
      (_, acc) = state
      acc
    case Con{+m, t}:
      M.Message{name, _, _, _} = m
      (forward, acc) = state
      definitions_rev(t, def_step(Set.has(forward, name), m, maps, preserve, acc), maps, preserve)

def forward_adapters_rev(names: List<&2, String>, acc: List<(Unit -> String)>) -> List<(Unit -> String)>:
  match names:
    case Nil{}: acc
    case Con{n, t}: forward_adapters_rev(t, Con{u => adapters(M.name(n), "@unsafe "), acc})

def ordered_definitions(result: Set() & List<&2, M.Message>, maps: Set(), preserve: Bool) -> List<(Unit -> String)>:
  (+forward, xs) = result
  defs = List.reverse(&1, Unit -> String, definitions_rev(xs, (forward, Nil{}), maps, preserve))
  List.reverse.go(&1, Unit -> String, forward_adapters_rev(Set.to_list(forward), Nil{}), defs)

def assemble_chunks(enums_rev: List<(Unit -> String)>, decls_rev: List<(Unit -> String)>,
  defs_rev: List<(Unit -> String)> & List<(Unit -> String)>, impls: List<(Unit -> String)>) -> List<(Unit -> String)>:
  (ordinary_rev, entries_rev) = defs_rev
  c1 = List.reverse.go(&1, Unit -> String, entries_rev, impls)
  c2 = List.reverse.go(&1, Unit -> String, ordinary_rev, c1)
  c3 = List.reverse.go(&1, Unit -> String, decls_rev, c2)
  List.reverse.go(&1, Unit -> String, enums_rev, c3)

# Keep each emission lazy. The plugin writes and releases each source fragment
# as it goes, including when a request contains thousands of message types.
def emit_chunks(+msgs: List<&2, M.Message>, enums: List<&2, M.Enum>, +preserve_unknown: Bool) -> List<(Unit -> String)>:
  +maps = map_set(msgs, Set.new())
  decls_rev = message_decls_rev(msgs, maps, preserve_unknown, Nil{})
  defs_rev = defaults_split_rev(msgs, maps, preserve_unknown, Nil{}, Nil{})
  impls = ordered_definitions(order(msgs, MTip{}, Nil{}, 0n), maps, preserve_unknown)
  assemble_chunks(enum_defs_rev(enums, Nil{}), decls_rev, defs_rev, impls)
