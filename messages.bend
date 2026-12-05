import Base
import ./model.bend as M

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

def json_scalar_kind(kind: U32) -> String:
  match kind:
    case 1: "double"
    case 2: "float"
    case 3: "int64"
    case 4: "uint64"
    case 5: "int32"
    case 6: "uint64"
    case 7: "uint32"
    case 8: "bool"
    case 9: "string"
    case 12: "bytes"
    case 13: "uint32"
    case 15: "int32"
    case 16: "int64"
    case 17: "int32"
    case 18: "int64"
    case _: "uint32"

def json_to_fn(+kind: U32, target: String) -> String:
  match kind:
    case 11: M.name(target) ++ ".json_put"
    case 14: M.name(target) ++ ".to_json_value"
    case k: "J." ++ json_scalar_kind(k) ++ "_to_json"

def json_from_scalar_fn(kind: U32) -> String:
  "J.json_to_" ++ json_scalar_kind(kind)

def json_key_to_fn(kind: U32) -> String:
  match kind:
    case 8: "J.bool_to_key"
    case 9: "J.string_to_key"
    case k: "J.format_" ++ json_scalar_kind(k)

def json_key_from_fn(kind: U32) -> String:
  "J.key_to_" ++ json_scalar_kind(kind)

def json_nonzero(kind: U32, target: String, label: String) -> String:
  match kind:
    case 1: "Bool.not(J.is_zero_w64(" ++ label ++ "))"
    case 2: "Bool.not(J.is_zero_f32(" ++ label ++ "))"
    case 3: "Bool.not(J.is_zero_w64(" ++ label ++ "))"
    case 4: "Bool.not(J.is_zero_w64(" ++ label ++ "))"
    case 6: "Bool.not(J.is_zero_w64(" ++ label ++ "))"
    case 8: label
    case 9: "Bool.not(String.is_empty(" ++ label ++ "))"
    case 12: "Bool.not(List.is_empty(&2, U32, " ++ label ++ "))"
    case 14: "Bool.not(" ++ M.name(target) ++ ".is_zero(" ++ label ++ "))"
    case 16: "Bool.not(J.is_zero_w64(" ++ label ++ "))"
    case 18: "Bool.not(J.is_zero_w64(" ++ label ++ "))"
    case _: "Bool.not(U32.is_zero(" ++ label ++ "))"

def is_wkt_value(target: String) -> Bool:
  String.eq(target, ".google.protobuf.Value")

def is_wkt_null(target: String) -> Bool:
  String.eq(target, ".google.protobuf.NullValue")

type Slot is Data:
  Slot{label: String, ty: String, zero: String, read: String, write: String, bucket: String, jread: String, jwrite: String}

def field_bucket(num: U32) -> String:
  U32.show(U32.shln(num, 1n))

def oneof_bucket(i: U32) -> String:
  U32.show(U32.add(U32.shln(i, 1n), 1))

def enum_jread(optional: Bool, is_null: Bool, +ty: String, bucket: String, d: String) -> String:
  match optional is_null:
    case True{} True{}: M.cat(["J.read_opt_null_enum(~", ty, ", ~", ty, ".from_json_opt, ignore_unknown, J.bucket(idx, ", bucket, "))"])
    case True{} False{}: M.cat(["J.read_opt_enum(~", ty, ", ~", ty, ".from_json_opt, ignore_unknown, J.bucket(idx, ", bucket, "))"])
    case False{} True{}: M.cat(["J.read_null_enum(~", ty, ", ~", ty, ".from_json_opt, ignore_unknown, J.bucket(idx, ", bucket, "), ", d, ")"])
    case False{} False{}: M.cat(["J.read_enum(~", ty, ", ~", ty, ".from_json_opt, ignore_unknown, J.bucket(idx, ", bucket, "), ", d, ")"])

def scalar_jread(is_enum: Bool, optional: Bool, +kind: U32, target: String, +ty: String, bucket: String, d: String) -> String:
  match is_enum optional:
    case True{} _: enum_jread(optional, is_wkt_null(target), ty, bucket, d)
    case False{} True{}: M.cat(["J.read_optional(~", ty, ", ~", json_from_scalar_fn(kind), ", J.bucket(idx, ", bucket, "))"])
    case False{} False{}: M.cat(["J.read_scalar(~", ty, ", ~", json_from_scalar_fn(kind), ", J.bucket(idx, ", bucket, "), ", d, ")"])

def scalar_jwrite(optional: Bool, +kind: U32, +target: String, +ty: String, +label: String, jname: String) -> String:
  match optional:
    case True{}: M.cat(["J.emit_optional(~", ty, ", ~", json_to_fn(kind, target), ", ", jname, ", ", label, ", entries)"])
    case False{}: M.cat(["J.emit_field_if(", json_nonzero(kind, target, label), ", ", jname, ", ", json_to_fn(kind, target), "(", label, "), entries)"])

def singular_slot(optional: Bool, +n: String, +ty: String, +num: String, +bucket: String, get: String, put: String,
  lookup: String, +d: String, +kind: U32, +target: String, jname: String) -> Slot:
  match optional:
    case True{}:
      jr = scalar_jread(U32.is_eq(kind, 14), True{}, kind, target, ty, bucket, d)
      jw = scalar_jwrite(True{}, kind, target, ty, n, jname)
      Slot{n, "Maybe<&2, " ++ ty ++ ">", "None{}",
        M.cat(["V.optional(~", ty, ", ~", get, ", ", lookup, ")"]),
        M.cat(["V.emit_optional_into(~", ty, ", ~", put, ", ", num, ", ", n, ", out)"]),
        bucket, jr, jw}
    case False{}:
      jr = scalar_jread(U32.is_eq(kind, 14), False{}, kind, target, ty, bucket, d)
      jw = scalar_jwrite(False{}, kind, target, ty, n, jname)
      Slot{n, ty, d,
        M.cat(["V.scalar(~", ty, ", ~", get, ", ", lookup, ", ", d, ")"]),
        M.cat(["V.emit_scalar_into(", num, ", ", put, "(", n, "), out)"]),
        bucket, jr, jw}

def last_field(kind: U32, num: String, w: String) -> String:
  match kind:
    case 9: "R.last_string(" ++ num ++ ", fs)"
    case _: "R.last(" ++ num ++ ", " ++ w ++ ", fs)"

def scalar_slot(n: String, +number: U32, +kind: U32, +target: String, optional: Bool, jname: String) -> Slot:
  +num = U32.show(number)
  lookup = last_field(kind, num, wire(kind))
  singular_slot(optional, n, bare(kind, target), num, field_bucket(number), convert(kind, target, "get"), convert(kind, target, "put"), lookup, default_value(kind, target), kind, target, jname)

def many_write_into(packed: Bool, +ty: String, put: String, num: String, w: String, value: String) -> String:
  match packed:
    case True{}: M.cat(["V.packed_into(~", ty, ", ~", put, ", ", num, ", ", w, ", ", value, ", out)"])
    case False{}: M.cat(["V.unpacked_into(~", ty, ", ~", put, ", ", num, ", ", value, ", out)"])

def repeated_jread(+kind: U32, +target: String, +ty: String, bucket: String) -> String:
  match kind:
    case 11:
      allow = Bool.pick(String, is_wkt_value(target), "True{}", "False{}")
      M.cat(["J.read_repeated_msg(~", ty, ", ~", ty, ".json_get, ignore_unknown, ", allow, ", J.bucket(idx, ", bucket, "))"])
    case 14:
      allow = Bool.pick(String, is_wkt_null(target), "True{}", "False{}")
      M.cat(["J.read_repeated_enum(~", ty, ", ~", ty, ".from_json_opt, ignore_unknown, ", allow, ", J.bucket(idx, ", bucket, "))"])
    case k:
      M.cat(["J.read_repeated(~", ty, ", ~", json_from_scalar_fn(k), ", J.bucket(idx, ", bucket, "))"])

def repeated_slot(is_map: Bool, +n: String, +number: U32, +kind: U32, +target: String, packed: Bool, jname: String) -> Slot:
  match is_map:
    case True{}:
      +bkey = field_bucket(number)
      +num = U32.show(number)
      +ty = M.name(target)
      read = M.cat(["Maybe.map(&2, List<&2, ", ty, ">, Map<&2, ", ty, ">, xs => V.to_map(~", ty, ", ~", ty, ".key, xs, MTip{}), V.many(~", ty, ", ~", ty, ".get, ", num, ", 2, fs))"])
      write = many_write_into(False{}, ty, ty ++ ".put", num, "2", "Map.values(&2, " ++ ty ++ ", " ++ n ++ ")")
      jr = M.cat(["J.read_map(~", ty, ", ~", ty, ".key, ~", ty, ".from_json_entry, ignore_unknown, J.bucket(idx, ", bkey, "))"])
      jw = M.cat(["J.emit_map(~", ty, ", ~", ty, ".to_json_entry, ", jname, ", ", n, ", entries)"])
      Slot{n, "Map<&2, " ++ ty ++ ">", "MTip{}", read, write, bkey, jr, jw}
    case False{}:
      +bkey = field_bucket(number)
      +num = U32.show(number)
      +ty = bare(kind, target)
      +w = wire(kind)
      read = M.cat(["V.many(~", ty, ", ~", convert(kind, target, "get"), ", ", num, ", ", w, ", fs)"])
      write = many_write_into(packed, ty, convert(kind, target, "put"), num, w, n)
      jr = repeated_jread(kind, target, ty, bkey)
      jw = M.cat(["J.emit_repeated(~", ty, ", ~", json_to_fn(kind, target), ", ", jname, ", ", n, ", entries)"])
      Slot{n, "List<&2, " ++ ty ++ ">", "Nil{}", read, write, bkey, jr, jw}

def msg_jread(is_val: Bool, +ty: String, bucket: String) -> String:
  match is_val:
    case True{}: M.cat(["J.read_value_message(~", ty, ", ~", ty, ".json_get, ignore_unknown, J.bucket(idx, ", bucket, "))"])
    case False{}: M.cat(["J.read_message(~", ty, ", ~", ty, ".json_get, ignore_unknown, J.bucket(idx, ", bucket, "))"])

def singular_field_slot(is_msg: Bool, +n: String, +number: U32, kind: U32, +target: String, optional: Bool, jname: String) -> Slot:
  match is_msg:
    case True{}:
      +ty = M.name(target)
      +num = U32.show(number)
      +bkey = field_bucket(number)
      read = M.cat(["V.optional(~", ty, ", ~", ty, ".get, R.child(", num, ", fs))"])
      write = M.cat(["V.emit_optional_into(~", ty, ", ~", ty, ".put, ", num, ", ", n, ", out)"])
      jr = msg_jread(is_wkt_value(target), ty, bkey)
      jw = M.cat(["J.emit_optional(~", ty, ", ~", ty, ".json_put, ", jname, ", ", n, ", entries)"])
      Slot{n, "Maybe<&2, " ++ ty ++ ">", "None{}", read, write, bkey, jr, jw}
    case False{}: scalar_slot(n, number, kind, target, optional, jname)

def field_slot(repeated: Bool, is_map: Bool, n: String, number: U32, +kind: U32, target: String, optional: Bool, packed: Bool, jname: String) -> Slot:
  match repeated:
    case True{}: repeated_slot(is_map, n, number, kind, target, packed, jname)
    case False{}: singular_field_slot(U32.is_eq(kind, 11), n, number, kind, target, optional, jname)

def slot_decl(s: Slot) -> String:
  Slot{n, t, _, _, _, _, _, _} = s
  n ++ ": " ++ t

def slot_name(s: Slot) -> String:
  Slot{n, _, _, _, _, _, _, _} = s
  n

def slot_plus_name(s: Slot) -> String:
  Slot{n, _, _, _, _, _, _, _} = s
  "+" ++ n

def slot_zero(s: Slot) -> String:
  Slot{_, _, z, _, _, _, _, _} = s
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
    case Con{Slot{n, t, _, read, _, key, _, _}, rest}:
      a1 = push_read_bucket(indexed, key, acc)
      a2 = String.reverse.go(n, String.reverse.go("    ", a1))
      a3 = String.reverse.go(t, String.reverse.go(" : ", a2))
      a4 = String.reverse.go("\n", String.reverse.go(read, String.reverse.go(" <- ", a3)))
      reads_go(rest, indexed, a4)

def reads(xs: List<&2, Slot>, indexed: Bool) -> String:
  reads_go(xs, indexed, "")

def jreads_go(xs: List<&2, Slot>, acc: String) -> String:
  match xs:
    case Nil{}: String.reverse(acc)
    case Con{Slot{n, t, _, _, _, _, jread, _}, rest}:
      a1 = String.reverse.go(n, String.reverse.go("    ", acc))
      a2 = String.reverse.go(t, String.reverse.go(" : ", a1))
      a3 = String.reverse.go("\n", String.reverse.go(jread, String.reverse.go(" <- ", a2)))
      jreads_go(rest, a3)

def jreads(xs: List<&2, Slot>) -> String:
  jreads_go(xs, "")

def writes_go(reversed: List<&2, Slot>, acc: String) -> String:
  match reversed:
    case Nil{}: String.reverse(acc)
    case Con{Slot{_, _, _, _, write, _, _, _}, rest}:
      writes_go(rest, String.reverse.go("\n", String.reverse.go(write, String.reverse.go("  out = ", acc))))

def writes_encode(preserve: Bool, reversed: List<&2, Slot>) -> String:
  match preserve:
    case False{}: writes_go(reversed, "")
    case True{}:
      match reversed:
        case Nil{}: ""
        case Con{_, rest}: writes_go(rest, "")

def jwrites_go(reversed: List<&2, Slot>, acc: String) -> String:
  match reversed:
    case Nil{}: String.reverse(acc)
    case Con{Slot{_, _, _, _, _, _, _, jwrite}, rest}:
      jwrites_go(rest, String.reverse.go("\n", String.reverse.go(jwrite, String.reverse.go("  entries = ", acc))))

def jwrites_encode(preserve: Bool, reversed: List<&2, Slot>) -> String:
  match preserve:
    case False{}: jwrites_go(reversed, "")
    case True{}:
      match reversed:
        case Nil{}: ""
        case Con{_, rest}: jwrites_go(rest, "")

def map_set(msgs: List<&2, M.Message>, acc: Set()) -> Set():
  match msgs:
    case Nil{}: acc
    case Con{M.Message{n, _, _, True{}}, t}: map_set(t, Set.add(acc, n))
    case Con{_, t}: map_set(t, acc)

# Embedded messages normally track presence. A map value instead defaults
# to the empty instance of its declared value type.
def map_value_slot(is_map_val: Bool, number: U32, kind: U32, n: String, target: String, rep: Bool, entry: Bool, opt: Bool, packed: Bool, jname: String) -> Slot:
  match is_map_val:
    case True{}:
      +ty = M.name(target)
      +name = "f_" ++ M.ident(n)
      +bkey = field_bucket(2)
      read = M.cat(["V.scalar(~", ty, ", ~", ty, ".get, R.child(2, fs), ", ty, ".default())"])
      write = M.cat(["V.emit_field_into(2, ", ty, ".put(", name, "), out)"])
      jr = M.cat(["J.read_map_msg_val(~", ty, ", ~", ty, ".json_get, ignore_unknown, J.bucket(idx, ", bkey, "), ", ty, ".default())"])
      jw = M.cat(["J.emit_field_if(True{}, ", jname, ", ", ty, ".json_put(", name, "), entries)"])
      Slot{name, ty, ty ++ ".default()", read, write, bkey, jr, jw}
    case False{}: field_slot(rep, entry, "f_" ++ M.ident(n), number, kind, target, opt, packed, jname)

def map_value_field(map_entry: Bool, +number: U32, +kind: U32, n: String, target: String, rep: Bool, entry: Bool, opt: Bool, packed: Bool, jname: String) -> Slot:
  map_value_slot(map_entry && U32.is_eq(number, 2) && U32.is_eq(kind, 11), number, kind, n, target, rep, entry, opt, packed, jname)

def field_checked(check: Set() & Bool, map_entry: Bool, number: U32, kind: U32, n: String, target: String, rep: Bool, opt: Bool, packed: Bool, jname: String, acc: List<&2, Slot>) -> Set() & List<&2, Slot>:
  (maps, entry) = check
  (maps, Con{map_value_field(map_entry, number, kind, n, target, rep, entry, opt, packed, jname), acc})

def check_map_entry(may_be_map: Bool, maps: Set(), target: String) -> Set() & Bool:
  match may_be_map:
    case True{}: Set.has(maps, target)
    case False{}: (maps, False{})

def fields_go(xs: List<&2, M.Field>, state: Set() & List<&2, Slot>, +map_entry: Bool) -> List<&2, Slot>:
  match xs:
    case Nil{}:
      (_, acc) = state
      List.reverse(&2, Slot, acc)
    case Con{M.Field{_, _, _, _, _, _, Some{_}, _, _}, rest}: fields_go(rest, state, map_entry)
    case Con{M.Field{n, number, +kind, +target, +rep, opt, None{}, packed, jn}, rest}:
      (maps, acc) = state
      checked = check_map_entry(rep && U32.is_eq(kind, 11), maps, target)
      fields_go(rest, field_checked(checked, map_entry, number, kind, n, target, rep, opt, packed, String.quote(jn), acc), map_entry)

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
      M.Field{_, _, _, _, _, _, g, _, _} = f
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
      +bkey = oneof_bucket(i)
      jr = M.cat([ty, ".json_read(ignore_unknown, J.bucket(idx, ", bkey, "))"])
      jw = M.cat([ty, ".json_write_into(", label, ", entries)"])
      Con{Slot{label, "Maybe<&2, " ++ ty ++ ">", "None{}", ty ++ ".read(fs)", ty ++ ".write_into(" ++ label ++ ", out)", bkey, jr, jw}, acc}

def choices_go(gs: List<&2, String>, +n: String, +xs: List<&2, M.Field>, +i: U32, acc: List<&2, Slot>) -> List<&2, Slot>:
  match gs:
    case Nil{}: List.reverse(&2, Slot, acc)
    case Con{g, t}: choices_go(t, n, xs, U32.add(i, 1), choice_slot(group_fields(xs, i), n, g, i, acc))

def variants_go(xs: List<&2, M.Field>, +stem: String, acc: String) -> String:
  match xs:
    case Nil{}: String.reverse(acc)
    case Con{M.Field{f, _, k, target, _, _, _, _, _}, t}:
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
    case Con{M.Field{f, number, +kind, +target, _, _, _, _, _}, t}:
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
    case Con{M.Field{f, number, kind, target, _, _, _, _, _}, t}:
      item = M.cat(["        case ", choice_con(stem, f), "{v}: Con{R.Field{", U32.show(number), ", ", convert(kind, target, "put"), "(v)}, out}\n"])
      choice_writes_into_go(t, stem, String.reverse.go(item, acc))

def choice_json_writes_go(ms: List<&2, M.Field>, +stem: String, acc: String) -> String:
  match ms:
    case Nil{}: String.reverse(SCon{'\n', acc})
    case Con{M.Field{f, _, kind, target, _, _, _, _, jn}, t}:
      item = M.cat(["        case ", choice_con(stem, f), "{v}: Con{J.JEntry{", String.quote(jn), ", ", json_to_fn(kind, target), "(v)}, acc}\n"])
      choice_json_writes_go(t, stem, String.reverse.go(item, acc))

def choice_branch_expr(+kind: U32, +target: String, choice: String, con: String) -> String:
  match kind:
    case 11:
      +ty = M.name(target)
      wrap = "~(x => " ++ con ++ "{x})"
      allow = Bool.pick(String, is_wkt_value(target), "True{}", "False{}")
      M.cat(["J.parse_oneof_msg(~", ty, ", ~", choice, ", ~", ty, ".json_get, ", wrap, ", ignore_unknown, ", allow, ", v)"])
    case 14:
      +ty = M.name(target)
      wrap = "~(x => " ++ con ++ "{x})"
      allow = Bool.pick(String, is_wkt_null(target), "True{}", "False{}")
      M.cat(["J.parse_oneof_enum(~", ty, ", ~", choice, ", ~", ty, ".from_json_opt, ", wrap, ", ignore_unknown, ", allow, ", v)"])
    case k:
      ty = bare(k, target)
      wrap = "~(x => " ++ con ++ "{x})"
      M.cat(["J.parse_oneof_scalar(~", ty, ", ~", choice, ", ~", json_from_scalar_fn(k), ", ", wrap, ", v)"])

def push_nc_item(first: Bool, name: String, code: String, acc: String) -> String:
  sep = Bool.pick(String, first, "    ", ",\n    ")
  String.reverse.go("}", String.reverse.go(code, String.reverse.go(", ", String.reverse.go(String.quote(name), String.reverse.go("J.NameCode{", String.reverse.go(sep, acc))))))

def push_oneof_nc(same: Bool, first: Bool, name: String, jname: String, +num: String, acc: String) -> String:
  match same:
    case True{}: push_nc_item(first, jname, num, acc)
    case False{}: push_nc_item(False{}, name, num, push_nc_item(first, jname, num, acc))

def choice_json_names_go(ms: List<&2, M.Field>, first: Bool, acc: String) -> String:
  match ms:
    case Nil{}: String.reverse(acc)
    case Con{M.Field{+f, num, _, _, _, _, _, _, +jn}, t}:
      choice_json_names_go(t, False{}, push_oneof_nc(String.eq(f, jn), first, f, jn, U32.show(num), acc))

def choice_json_num_cases_go(ms: List<&2, M.Field>, +choice: String, +stem: String, acc: String) -> String:
  match ms:
    case Nil{}: String.reverse(String.reverse.go("    case _: Done{None{}}\n\n", acc))
    case Con{M.Field{+f, num, kind, target, _, _, _, _, _}, t}:
      rhs = choice_branch_expr(kind, target, choice, choice_con(stem, f))
      item = M.cat(["    case ", U32.show(num), ": ", rhs, "\n"])
      choice_json_num_cases_go(t, choice, stem, String.reverse.go(item, acc))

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
    case Con{M.Field{_, num, k, target, _, _, _, _, _}, t}:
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
        "def ", ty, ".write(x: ", opt, ") -> List<&2, R.Field>:\n  ", ty, ".write_into(x, Nil{})\n\n",
        "def ", ty, ".json_write_into(x: ", opt, ", acc: List<&2, J.JEntry>) -> List<&2, J.JEntry>:\n  match x:\n    case None{}: acc\n    case Some{c}:\n      match c:\n", choice_json_writes_go(xs, stem, ""),
        "def ", ty, ".json_branch_num(ignore_unknown: Bool, num: U32, v: J.Json) -> Result<&2, &2, String, ", opt, ">:\n  match num:\n", choice_json_num_cases_go(xs, ty, stem, ""),
        "def ", ty, ".json_branch(ignore_unknown: Bool, k: String, v: J.Json) -> Result<&2, &2, String, ", opt, ">:\n  ", ty, ".json_branch_num(ignore_unknown, J.lookup_code([\n", choice_json_names_go(xs, True{}, ""), "\n  ], k), v)\n\n",
        "def ", ty, ".json_read(ignore_unknown: Bool, entries: List<&2, J.JEntry>) -> Result<&2, &2, String, ", opt, ">:\n  J.read_oneof(~", ty, ", ~", ty, ".json_branch, ignore_unknown, entries)\n\n"
      ])

def oneof_defs_go(gs: List<&2, String>, +n: String, +xs: List<&2, M.Field>, +i: U32, acc: String) -> String:
  match gs:
    case Nil{}: String.reverse(acc)
    case Con{_, t}:
      oneof_defs_go(t, n, xs, U32.add(i, 1), String.reverse.go(oneof_code(group_fields(xs, i), choice_stem(n, i)), acc))

def unknown_slot(preserve: Bool) -> List<&2, Slot>:
  match preserve:
    case False{}: Nil{}
    case True{}: [Slot{"unknown_fields", "List<&2, R.Field>", "Nil{}", "Some{fs}", "unknown_fields", "0", "Done{Nil{}}", "entries"}]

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

def enum_nc_list_go(xs: List<&2, M.EnumValue>, first: Bool, acc: String) -> String:
  match xs:
    case Nil{}: String.reverse(acc)
    case Con{M.EnumValue{name, v}, t}:
      enum_nc_list_go(t, False{}, push_nc_item(first, name, U32.show(v), acc))

def enum_json_defs(is_null: Bool, +n: String, +vals: List<&2, M.EnumValue>) -> String:
  match is_null:
    case True{}:
      M.cat([
        "def ", n, ".is_zero(x: ", n, ") -> Bool:\n  ", n, "{v} = x\n  U32.is_zero(v)\n\n",
        "def ", n, ".to_json_value(x: ", n, ") -> J.Json:\n  J.JNull{}\n\n",
        "def ", n, ".from_json_opt(ignore_unknown: Bool, v: J.Json) -> Result<&2, &2, String, Maybe<&2, ", n, ">>:\n",
        "  do Result<&2, &2, String, Maybe<&2, ", n, ">>:\n",
        "    m : Maybe<&2, U32> <- J.parse_enum_null(ignore_unknown, v)\n",
        "    return Maybe.map(&2, U32, ", n, ", i => ", n, "{i}, m)\n\n"
      ])
    case False{}:
      M.cat([
        "def ", n, ".is_zero(x: ", n, ") -> Bool:\n  ", n, "{v} = x\n  U32.is_zero(v)\n\n",
        "def ", n, ".values() -> List<&2, J.NameCode>:\n  [\n", enum_nc_list_go(vals, True{}, ""), "\n  ]\n\n",
        "def ", n, ".name_of(v: U32) -> Maybe<&2, String>:\n  J.lookup_name(", n, ".values(), v)\n\n",
        "def ", n, ".from_name(s: String) -> Maybe<&2, U32>:\n  J.lookup_code_opt(", n, ".values(), s)\n\n",
        "def ", n, ".to_json_value(x: ", n, ") -> J.Json:\n  ", n, "{+v} = x\n  J.enum_to_json(", n, ".name_of(v), v)\n\n",
        "def ", n, ".from_json_opt(ignore_unknown: Bool, v: J.Json) -> Result<&2, &2, String, Maybe<&2, ", n, ">>:\n",
        "  do Result<&2, &2, String, Maybe<&2, ", n, ">>:\n",
        "    m : Maybe<&2, U32> <- J.parse_enum_std(~", n, ".from_name, ignore_unknown, v)\n",
        "    return Maybe.map(&2, U32, ", n, ", i => ", n, "{i}, m)\n\n"
      ])

def enum_def(e: M.Enum) -> String:
  M.Enum{+raw, +vals} = e
  +n = M.name(raw)
  M.cat([
    "type ", n, " is Data:\n  ", n, "{number: U32}\n\n",
    constants_go(vals, n, ""),
    "def ", n, ".get(v: R.Value) -> Maybe<&2, ", n, ">:\n  Maybe.map(&2, U32, ", n, ", x => ", n, "{x}, R.get_int32(v))\n\n",
    "def ", n, ".put(x: ", n, ") -> R.Value:\n  ", n, "{v} = x\n  R.put_int32(v)\n\n",
    enum_json_defs(is_wkt_null(raw), n, vals)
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
    case Con{M.Field{_, 1, k, _, _, _, _, _, _}, _}: Some{k}
    case Con{_, rest}: find_map_key_kind(rest)

def find_map_val_field(xs: List<&2, M.Field>) -> Maybe<&2, M.Field>:
  match xs:
    case Nil{}: None{}
    case Con{M.Field{n, 2, k, tg, rep, opt, g, pk, jn}, _}: Some{M.Field{n, 2, k, tg, rep, opt, g, pk, jn}}
    case Con{_, rest}: find_map_val_field(rest)

def map_key_body(found: Maybe<&2, U32>, +n: String, preserve: Bool) -> String:
  match found:
    case None{}: ""
    case Some{k}:
      M.cat(["def ", n, ".key(entry: ", n, ") -> String:\n  ", n, Bool.pick(String, preserve, "{key, _, _}", "{key, _}"), " = entry\n  ", key_code(k, "key"), "\n\n"])

def map_key(entry: Bool, n: String, xs: List<&2, M.Field>, preserve: Bool) -> String:
  match entry:
    case False{}: ""
    case True{}: map_key_body(find_map_key_kind(xs), n, preserve)

def map_entry_from_body(+n: String, +k_kind: U32, +v_kind: U32, +v_target: String, preserve: Bool) -> String:
  match v_kind:
    case 11:
      k_ty = bare(k_kind, "")
      +v_ty = M.name(v_target)
      unk = Bool.pick(String, preserve, ", Nil{}", "")
      allow = Bool.pick(String, is_wkt_value(v_target), "True{}", "False{}")
      M.cat([
        "def ", n, ".from_json_entry(ignore_unknown: Bool, k_str: String, v_json: J.Json) -> Result<&2, &2, String, Maybe<&2, ", n, ">>:\n",
        "  do Result<&2, &2, String, Maybe<&2, ", n, ">>:\n",
        "    k : ", k_ty, " <- ", json_key_from_fn(k_kind), "(k_str)\n",
        "    vc : J.Json <- J.reject_null_in_map(", allow, ", v_json)\n",
        "    v : ", v_ty, " <- ", v_ty, ".json_get(ignore_unknown, vc)\n",
        "    return Some{", n, "{k, v", unk, "}}\n\n"
      ])
    case 14:
      k_ty = bare(k_kind, "")
      +v_ty = M.name(v_target)
      unk = Bool.pick(String, preserve, ", Nil{}", "")
      allow = Bool.pick(String, is_wkt_null(v_target), "True{}", "False{}")
      M.cat([
        "def ", n, ".from_json_entry(ignore_unknown: Bool, k_str: String, v_json: J.Json) -> Result<&2, &2, String, Maybe<&2, ", n, ">>:\n",
        "  do Result<&2, &2, String, Maybe<&2, ", n, ">>:\n",
        "    +k : ", k_ty, " <- ", json_key_from_fn(k_kind), "(k_str)\n",
        "    vc : J.Json <- J.reject_null_in_map(", allow, ", v_json)\n",
        "    mv : Maybe<&2, ", v_ty, "> <- ", v_ty, ".from_json_opt(ignore_unknown, vc)\n",
        "    return Maybe.map(&2, ", v_ty, ", ", n, ", val => ", n, "{k, val", unk, "}, mv)\n\n"
      ])
    case vk:
      k_ty = bare(k_kind, "")
      v_ty = bare(vk, v_target)
      unk = Bool.pick(String, preserve, ", Nil{}", "")
      M.cat([
        "def ", n, ".from_json_entry(ignore_unknown: Bool, k_str: String, v_json: J.Json) -> Result<&2, &2, String, Maybe<&2, ", n, ">>:\n",
        "  do Result<&2, &2, String, Maybe<&2, ", n, ">>:\n",
        "    k : ", k_ty, " <- ", json_key_from_fn(k_kind), "(k_str)\n",
        "    vc : J.Json <- J.reject_null_in_map(False{}, v_json)\n",
        "    v : ", v_ty, " <- ", json_from_scalar_fn(vk), "(vc)\n",
        "    return Some{", n, "{k, v", unk, "}}\n\n"
      ])

def map_entry_json_pair(kk: Maybe<&2, U32>, vf: Maybe<&2, M.Field>, +n: String, +preserve: Bool) -> String:
  match kk vf:
    case Some{+k_kind} Some{M.Field{_, _, +v_kind, +v_target, _, _, _, _, _}}:
      pat = Bool.pick(String, preserve, "{k, v, _}", "{k, v}")
      M.cat([
        "def ", n, ".to_json_entry(e: ", n, ") -> J.JEntry:\n  ", n, pat, " = e\n  J.JEntry{",
        json_key_to_fn(k_kind), "(k), ", json_to_fn(v_kind, v_target), "(v)}\n\n",
        map_entry_from_body(n, k_kind, v_kind, v_target, preserve)
      ])
    case _ _: ""

def map_entry_json(entry: Bool, n: String, +xs: List<&2, M.Field>, preserve: Bool) -> String:
  match entry:
    case False{}: ""
    case True{}: map_entry_json_pair(find_map_key_kind(xs), find_map_val_field(xs), n, preserve)

def adapters(+n: String, +prefix: String) -> String:
  M.cat([
    prefix, "def ", n, ".get(v: R.Value) -> Maybe<&2, ", n, ">:\n  do Maybe<&2, ", n, ">:\n    bytes : List<&2, U32> <- R.get_bytes(v)\n    ", n, ".decode(bytes)\n\n",
    prefix, "def ", n, ".put(x: ", n, ") -> R.Value:\n  V.blob(", n, ".encode_checked(x))\n\n",
    prefix, "def ", n, ".json_put(x: ", n, ") -> J.Json:\n  ", n, ".to_json_value(x)\n\n",
    prefix, "def ", n, ".json_get(ignore_unknown: Bool, v: J.Json) -> Result<&2, &2, String, ", n, ">:\n  ", n, ".from_json_value(ignore_unknown, v)\n\n"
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
    case Con{M.Field{_, +num, k, _, rep, _, g, _, _}, t}:
      a1 = String.reverse.go(": Bool.pick(U32, ", String.reverse.go(U32.show(num), String.reverse.go("    case ", acc)))
      a2 = String.reverse.go(", ", String.reverse.go(wire_test(rep, wire(k)), a1))
      a3 = String.reverse.go(", 0)\n", String.reverse.go(route_bucket(g, num), a2))
      route_cases_go(t, a3)

def jroute_add_one(check: Set() & Bool, +key: String, rhs: String, first: Bool, acc: String) -> Set() & (Bool & String):
  (seen, dup) = check
  match dup:
    case True{}: (seen, (first, acc))
    case False{}: (Set.add(seen, key), (False{}, push_nc_item(first, key, rhs, acc)))

def jroute_add_second(st1: Set() & (Bool & String), +name: String, rhs: String) -> Set() & (Bool & String):
  (s1, (f1, a1)) = st1
  jroute_add_one(Set.has(s1, name), name, rhs, f1, a1)

def jroute_cases_go(fs: List<&2, M.Field>, state: Set() & (Bool & String)) -> String:
  match fs:
    case Nil{}:
      (_, (_, acc)) = state
      String.reverse(acc)
    case Con{M.Field{+name, num, _, _, _, _, g, _, +jn}, t}:
      (s0, (f0, a0)) = state
      +rhs = route_bucket(g, num)
      jroute_cases_go(t, jroute_add_second(jroute_add_one(Set.has(s0, jn), jn, rhs, f0, a0), name, rhs))

def json_router(name: String, fs: List<&2, M.Field>) -> String:
  match fs:
    case Nil{}: M.cat(["def ", name, ".json_route(k: String) -> U32:\n  0\n\n"])
    case Con{h, t}: M.cat(["def ", name, ".json_route(k: String) -> U32:\n  J.lookup_code([\n", jroute_cases_go(Con{h, t}, (Set.new(), (True{}, ""))), "\n  ], k)\n\n"])

def in_oneof(f: M.Field) -> Bool:
  M.Field{_, _, _, _, _, _, group, _, _} = f
  Maybe.is_some(&2, U32, group)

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

def wrapper_json_defs(+n: String, ty: String, to_fn: String, from_fn: String, +preserve: Bool) -> String:
  unk_pat = Bool.pick(String, preserve, ", _", "")
  unk_val = Bool.pick(String, preserve, ", Nil{}", "")
  M.cat([
    "def ", n, ".to_json_value(x: ", n, ") -> J.Json:\n  ", n, "{v", unk_pat, "} = x\n  ", to_fn, "(v)\n\n",
    "def ", n, ".from_json_value(ignore_unknown: Bool, v: J.Json) -> Result<&2, &2, String, ", n, ">:\n",
    "  do Result<&2, &2, String, ", n, ">:\n",
    "    x : ", ty, " <- ", from_fn, "(v)\n",
    "    return ", n, "{x", unk_val, "}\n\n"
  ])

def sec_nanos_wkt(+n: String, fmt_fn: String, parse_fn: String, +preserve: Bool) -> String:
  unk_pat = Bool.pick(String, preserve, ", _", "")
  unk_val = Bool.pick(String, preserve, ", Nil{}", "")
  M.cat([
    "def ", n, ".from_sec_nanos(sn: J.SecNanos) -> ", n, ":\n  J.SecNanos{s, ns} = sn\n  ", n, "{s, ns", unk_val, "}\n\n",
    "def ", n, ".to_json_value(x: ", n, ") -> J.Json:\n  ", n, "{s, ns", unk_pat, "} = x\n  ", fmt_fn, "(s, ns)\n\n",
    "def ", n, ".from_json_value(ignore_unknown: Bool, v: J.Json) -> Result<&2, &2, String, ", n, ">:\n",
    "  do Result<&2, &2, String, ", n, ">:\n",
    "    sn : J.SecNanos <- ", parse_fn, "(v)\n",
    "    return ", n, ".from_sec_nanos(sn)\n\n"
  ])

def generic_json_defs(+n: String, fs: List<&2, M.Field>, +slots: List<&2, Slot>, +preserve: Bool) -> String:
  record = M.cat([n, "{", join_slots(~slot_name, slots), "}"])
  plus_record = M.cat([n, "{", join_slots(~slot_plus_name, slots), "}"])
  M.cat([
    json_router(n, fs),
    "def ", n, ".to_json_value(x: ", n, ") -> J.Json:\n  ", plus_record, " = x\n  entries : List<&2, J.JEntry> = Nil{}\n",
    jwrites_encode(preserve, List.reverse(&2, Slot, slots)),
    "  J.JObj{entries}\n\n",
    "def ", n, ".from_json_value(+ignore_unknown: Bool, v: J.Json) -> Result<&2, &2, String, ", n, ">:\n",
    "  do Result<&2, &2, String, ", n, ">:\n",
    "    entries : List<&2, J.JEntry> <- J.expect_object(v)\n",
    "    +idx : J.JsonIndex <- J.index_entries(~", n, ".json_route, ignore_unknown, entries)\n",
    jreads(slots),
    "    return ", record, "\n\n"
  ])

def wkt_json_defs(raw: String, +n: String, fs: List<&2, M.Field>, slots: List<&2, Slot>, +preserve: Bool) -> String:
  match raw:
    case ".google.protobuf.Timestamp": sec_nanos_wkt(n, "J.format_timestamp", "J.parse_timestamp", preserve)
    case ".google.protobuf.Duration": sec_nanos_wkt(n, "J.format_duration", "J.parse_duration", preserve)
    case ".google.protobuf.FieldMask":
      unk_pat = Bool.pick(String, preserve, ", _", "")
      unk_val = Bool.pick(String, preserve, ", Nil{}", "")
      M.cat([
        "def ", n, ".to_json_value(x: ", n, ") -> J.Json:\n  ", n, "{paths", unk_pat, "} = x\n  J.format_field_mask(paths)\n\n",
        "def ", n, ".from_json_value(ignore_unknown: Bool, v: J.Json) -> Result<&2, &2, String, ", n, ">:\n",
        "  do Result<&2, &2, String, ", n, ">:\n",
        "    paths : List<&2, String> <- J.parse_field_mask(v)\n",
        "    return ", n, "{paths", unk_val, "}\n\n"
      ])
    case ".google.protobuf.Empty":
      empty_arg = Bool.pick(String, preserve, "Nil{}", "")
      M.cat([
        "def ", n, ".to_json_value(x: ", n, ") -> J.Json:\n  J.JObj{Nil{}}\n\n",
        "def ", n, ".from_json_value(ignore_unknown: Bool, v: J.Json) -> Result<&2, &2, String, ", n, ">:\n",
        "  do Result<&2, &2, String, ", n, ">:\n",
        "    ok : Unit <- J.expect_empty_object(ignore_unknown, v)\n",
        "    return ", n, "{", empty_arg, "}\n\n"
      ])
    case ".google.protobuf.Struct":
      unk_pat = Bool.pick(String, preserve, ", _", "")
      unk_val = Bool.pick(String, preserve, ", Nil{}", "")
      +fe : String = "PB_google_protobuf_Struct_FieldsEntry"
      M.cat([
        "def ", n, ".to_json_value(x: ", n, ") -> J.Json:\n  ", n, "{fields", unk_pat, "} = x\n  J.wkt_struct_json(~", fe, ", ~", fe, ".to_json_entry, fields)\n\n",
        "def ", n, ".from_json_value(ignore_unknown: Bool, v: J.Json) -> Result<&2, &2, String, ", n, ">:\n",
        "  do Result<&2, &2, String, ", n, ">:\n",
        "    m : Map<&2, ", fe, "> <- J.read_map_obj(~", fe, ", ~", fe, ".key, ~", fe, ".from_json_entry, ignore_unknown, v)\n",
        "    return ", n, "{m", unk_val, "}\n\n"
      ])
    case ".google.protobuf.ListValue":
      unk_pat = Bool.pick(String, preserve, ", _", "")
      unk_val = Bool.pick(String, preserve, ", Nil{}", "")
      +vt : String = "PB_google_protobuf_Value"
      M.cat([
        "def ", n, ".to_json_value(x: ", n, ") -> J.Json:\n  ", n, "{values", unk_pat, "} = x\n  J.wkt_list_json(~", vt, ", ~", vt, ".json_put, values)\n\n",
        "def ", n, ".from_json_value(ignore_unknown: Bool, v: J.Json) -> Result<&2, &2, String, ", n, ">:\n",
        "  do Result<&2, &2, String, ", n, ">:\n",
        "    xs : List<&2, ", vt, "> <- J.read_list_val(~", vt, ", ~", vt, ".json_get, ignore_unknown, v)\n",
        "    return ", n, "{xs", unk_val, "}\n\n"
      ])
    case ".google.protobuf.Value":
      +unk_pat = Bool.pick(String, preserve, ", _", "")
      +unk_val = Bool.pick(String, preserve, ", Nil{}", "")
      +p : String = "Choice_0_PB_google_protobuf_Value_"
      M.cat([
        "def ", n, ".to_json_value(x: ", n, ") -> J.Json:\n  match x:\n",
        "    case ", n, "{None{}", unk_pat, "}: J.JNull{}\n",
        "    case ", n, "{Some{", p, "null_0value{_}}", unk_pat, "}: J.JNull{}\n",
        "    case ", n, "{Some{", p, "number_0value{num}}", unk_pat, "}: J.double_to_json(num)\n",
        "    case ", n, "{Some{", p, "string_0value{s}}", unk_pat, "}: J.string_to_json(s)\n",
        "    case ", n, "{Some{", p, "bool_0value{b}}", unk_pat, "}: J.bool_to_json(b)\n",
        "    case ", n, "{Some{", p, "struct_0value{st}}", unk_pat, "}: PB_google_protobuf_Struct.json_put(st)\n",
        "    case ", n, "{Some{", p, "list_0value{lv}}", unk_pat, "}: PB_google_protobuf_ListValue.json_put(lv)\n\n",
        "def ", n, ".from_json_value(ignore_unknown: Bool, v: J.Json) -> Result<&2, &2, String, ", n, ">:\n  match v:\n",
        "    case J.JNull{}: Done{", n, "{Some{", p, "null_0value{PB_google_protobuf_NullValue{0}}}", unk_val, "}}\n",
        "    case J.JBool{b}: Done{", n, "{Some{", p, "bool_0value{b}}", unk_val, "}}\n",
        "    case J.JStr{s}: Done{", n, "{Some{", p, "string_0value{s}}", unk_val, "}}\n",
        "    case J.JNum{raw}:\n      do Result<&2, &2, String, ", n, ">:\n",
        "        num : R.Word64 <- J.parse_double_str(raw)\n",
        "        return ", n, "{Some{", p, "number_0value{num}}", unk_val, "}\n",
        "    case J.JObj{es}:\n      do Result<&2, &2, String, ", n, ">:\n",
        "        st : PB_google_protobuf_Struct <- PB_google_protobuf_Struct.json_get(ignore_unknown, J.JObj{es})\n",
        "        return ", n, "{Some{", p, "struct_0value{st}}", unk_val, "}\n",
        "    case J.JArr{items}:\n      do Result<&2, &2, String, ", n, ">:\n",
        "        lv : PB_google_protobuf_ListValue <- PB_google_protobuf_ListValue.json_get(ignore_unknown, J.JArr{items})\n",
        "        return ", n, "{Some{", p, "list_0value{lv}}", unk_val, "}\n\n"
      ])
    case ".google.protobuf.DoubleValue": wrapper_json_defs(n, "R.Word64", "J.double_to_json", "J.json_to_double", preserve)
    case ".google.protobuf.FloatValue": wrapper_json_defs(n, "F32", "J.float_to_json", "J.json_to_float", preserve)
    case ".google.protobuf.Int64Value": wrapper_json_defs(n, "R.Word64", "J.int64_to_json", "J.json_to_int64", preserve)
    case ".google.protobuf.UInt64Value": wrapper_json_defs(n, "R.Word64", "J.uint64_to_json", "J.json_to_uint64", preserve)
    case ".google.protobuf.Int32Value": wrapper_json_defs(n, "U32", "J.int32_to_json", "J.json_to_int32", preserve)
    case ".google.protobuf.UInt32Value": wrapper_json_defs(n, "U32", "J.uint32_to_json", "J.json_to_uint32", preserve)
    case ".google.protobuf.BoolValue": wrapper_json_defs(n, "Bool", "J.bool_to_json", "J.json_to_bool", preserve)
    case ".google.protobuf.StringValue": wrapper_json_defs(n, "String", "J.string_to_json", "J.json_to_string", preserve)
    case ".google.protobuf.BytesValue": wrapper_json_defs(n, "List<&2, U32>", "J.bytes_to_json", "J.json_to_bytes", preserve)
    case _: generic_json_defs(n, fs, slots, preserve)

def message_json_api(+n: String) -> String:
  M.cat([
    "def ", n, ".to_json(x: ", n, ") -> String:\n  J.stringify(", n, ".to_json_value(x))\n\n",
    "def ", n, ".from_json_with(ignore_unknown: Bool, json: String) -> Result<&2, &2, String, ", n, ">:\n",
    "  do Result<&2, &2, String, ", n, ">:\n",
    "    j : J.Json <- J.parse(json)\n",
    "    ", n, ".from_json_value(ignore_unknown, j)\n\n",
    "def ", n, ".from_json(json: String) -> Result<&2, &2, String, ", n, ">:\n  ", n, ".from_json_with(False{}, json)\n\n"
  ])

def message_defs(m: M.Message, maps: Set(), cyclic: Bool, +preserve: Bool) -> String:
  M.Message{+raw, +fs, +gs, +map_entry} = m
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
    map_entry_json(map_entry, n, fs, preserve),
    wkt_json_defs(raw, n, fs, slots, preserve),
    message_json_api(n),
    trailing_adapters(cyclic, n)
  ])

type Visit is Data:
  EnterType{name: String}
  FinishType{message: M.Message}

type Walk is Data:
  Walk{todo: List<&2, Visit>, unvisited: Map<&2, M.Message>, active: Set(), forward: Set(), finished: List<&2, M.Message>}

def visit_fields_rev(xs: List<&2, M.Field>, rev: List<&2, Visit>) -> List<&2, Visit>:
  match xs:
    case Nil{}: rev
    case Con{M.Field{_, _, 11, name, _, _, _, _, _}, t}: visit_fields_rev(t, Con{EnterType{name}, rev})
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

def emit_chunks(+msgs: List<&2, M.Message>, enums: List<&2, M.Enum>, +preserve_unknown: Bool) -> List<(Unit -> String)>:
  +maps = map_set(msgs, Set.new())
  decls_rev = message_decls_rev(msgs, maps, preserve_unknown, Nil{})
  defs_rev = defaults_split_rev(msgs, maps, preserve_unknown, Nil{}, Nil{})
  impls = ordered_definitions(order(msgs, MTip{}, Nil{}, 0n), maps, preserve_unknown)
  assemble_chunks(enum_defs_rev(enums, Nil{}), decls_rev, defs_rev, impls)
