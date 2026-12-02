import Base
import ./descriptor_wire.bend as W
import ./runtime.bend as R
import ./model.bend as M

type Schema is Data:
  Schema{messages: List<&2, M.Message>, enums: List<&2, M.Enum>, services: List<&2, M.Service>}

def empty() -> Schema:
  Schema{Nil{}, Nil{}, Nil{}}

def nonzero(n: U32) -> Bool:
  Bool.not(U32.is_zero(n))

def packable(+kind: U32) -> Bool:
  Bool.not(U32.is_eq(kind, 9) || U32.is_eq(kind, 11) || U32.is_eq(kind, 12))

def supported_field(+kind: U32, +num: U32, +label: U32) -> Bool:
  valid_type = U32.is_ge(kind, 1) && U32.is_le(kind, 18) && Bool.not(U32.is_eq(kind, 10))
  valid_tag = U32.is_ge(num, 1) && U32.is_le(num, 536870911)
  valid_type && valid_tag && (U32.is_lt(num, 19000) || U32.is_gt(num, 19999)) && (U32.is_eq(label, 1) || U32.is_eq(label, 3))

type FieldScope is Data:
  FieldScope{name: String, groups: U32}

def valid_group(group: Maybe<&2, U32>, count: U32, repeated: Bool, optional: Bool) -> Bool:
  match group:
    case None{}: Bool.not(optional)
    case Some{i}: U32.is_lt(i, count) && Bool.not(repeated)

def require_supported(ok: Bool, scope: String, name: String) -> W.Checked(Unit):
  match ok:
    case True{}: Done{Unit{}}
    case False{}: Fail{"Unsupported field " ++ scope ++ "." ++ name}

def require_group(ok: Bool, scope: String, name: String) -> W.Checked(Unit):
  match ok:
    case True{}: Done{Unit{}}
    case False{}: Fail{"Invalid oneof membership: " ++ scope ++ "." ++ name}

def field(context: FieldScope, v: R.Value) -> W.Checked(M.Field):
  FieldScope{+scope, count} = context
  do W.Checked<M.Field>:
    +doc : W.Doc <- W.object(v)
    +name : String <- W.name(doc)
    +num : U32 <- W.number(doc, 3, 0)
    +label : U32 <- W.number(doc, 4, 1)
    +kind : U32 <- W.number(doc, 5, 0)
    target : String <- W.text(doc, 6)
    +group : Maybe<&2, U32> <- W.maybe_number_at(R.last(9, 0, doc))
    opt : U32 <- W.number(doc, 17, 0)
    opts : W.Doc <- W.sub(doc, 8)
    packed : U32 <- W.number(opts, 2, 1)
    ok : Unit <- require_supported(supported_field(kind, num, label), scope, name)
    +optional : Bool = nonzero(opt)
    +repeated : Bool = U32.is_eq(label, 3)
    grouped : Unit <- require_group(valid_group(group, count, repeated, optional), scope, name)
    oneof_index : Maybe<&2, U32> = Bool.pick(Maybe<&2, U32>, optional, None{}, group)
    use_packed : Bool = repeated && packable(kind) && nonzero(packed)
    return M.Field{name, num, kind, target, repeated, optional, oneof_index, use_packed}

def enum_value(scope: String, v: R.Value) -> W.Checked(M.EnumValue):
  do W.Checked<M.EnumValue>:
    +doc : W.Doc <- W.object(v)
    n : String <- W.name(doc)
    i : U32 <- W.number(doc, 2, 0)
    return M.EnumValue{n, i}

def enum_decl(scope: String, v: R.Value) -> W.Checked(M.Enum):
  do W.Checked<M.Enum>:
    +doc : W.Doc <- W.object(v)
    n : String <- W.name(doc)
    vs : List<&2, M.EnumValue> <- W.many(~String, ~M.EnumValue, ~enum_value, W.values(2, doc), "")
    return M.Enum{scope ++ "." ++ n, vs}

def method(scope: String, v: R.Value) -> W.Checked(M.Method):
  do W.Checked<M.Method>:
    +doc : W.Doc <- W.object(v)
    n : String <- W.name(doc)
    i : String <- W.text(doc, 2)
    o : String <- W.text(doc, 3)
    c : U32 <- W.number(doc, 5, 0)
    s : U32 <- W.number(doc, 6, 0)
    return M.Method{n, i, o, nonzero(c), nonzero(s)}

def service(scope: String, v: R.Value) -> W.Checked(M.Service):
  do W.Checked<M.Service>:
    +doc : W.Doc <- W.object(v)
    n : String <- W.name(doc)
    ms : List<&2, M.Method> <- W.many(~String, ~M.Method, ~method, W.values(2, doc), "")
    return M.Service{scope ++ "." ++ n, ms}

def oneof(scope: String, v: R.Value) -> W.Checked(String):
  do W.Checked<String>:
    doc : W.Doc <- W.object(v)
    W.name(doc)

def len_strings(xs: List<&2, String>, acc: U32) -> U32:
  match xs:
    case Nil{}: acc
    case Con{_, t}: len_strings(t, U32.add(acc, 1))

def take_strings_go(xs: List<&2, String>, done: Bool, n: U32, acc: List<&2, String>) -> List<&2, String>:
  match xs:
    case Nil{}: List.reverse(&2, String, acc)
    case Con{h, t}:
      match done:
        case True{}: List.reverse(&2, String, acc)
        case False{}:
          +rem = U32.sub(n, 1)
          take_strings_go(t, U32.is_zero(rem), rem, Con{h, acc})

def take_strings(xs: List<&2, String>, +n: U32) -> List<&2, String>:
  take_strings_go(xs, U32.is_zero(n), n, Nil{})

def next_group(group: Maybe<&2, U32>, count: U32) -> U32:
  match group:
    case None{}: count
    case Some{i}: U32.max(count, U32.add(i, 1))

type FieldCheck is Data:
  FieldCheck{names: Set(), tags: Set(), groups: U32}

def check_field_tag(tcheck: Set() & Bool, names: Set(), +name: String, +tag: String, scope: String, groups: U32) -> W.Checked(FieldCheck):
  (tags, dup_tag) = tcheck
  match dup_tag:
    case True{}: Fail{"Duplicate field number " ++ tag ++ " in " ++ scope}
    case False{}: Done{FieldCheck{Set.add(names, name), Set.add(tags, tag), groups}}

def check_field_name(ncheck: Set() & Bool, tags: Set(), +name: String, +tag: String, +scope: String, groups: U32) -> W.Checked(FieldCheck):
  (names, dup_name) = ncheck
  match dup_name:
    case True{}: Fail{"Duplicate field name: " ++ scope ++ "." ++ name}
    case False{}: check_field_tag(Set.has(tags, tag), names, name, tag, scope, groups)

# protoc appends one synthetic oneof for every explicitly optional field.
# Check the field identifiers while finding the real oneof prefix. Field.optional
# already represents presence for the trailing synthetic declarations.
def check_fields_go(xs: List<&2, M.Field>, +scope: String, state: W.Checked(FieldCheck)) -> W.Checked(U32):
  match xs state:
    case _ Fail{msg}: Fail{msg}
    case Nil{} Done{FieldCheck{_, _, groups}}: Done{groups}
    case Con{M.Field{+name, number, _, _, _, _, group, _}, t} Done{FieldCheck{names, tags, groups}}:
      check_fields_go(t, scope,
        check_field_name(Set.has(names, name), tags, name, U32.show(number), scope, next_group(group, groups)))

# Accumulate messages and enums into reversed lists so nested declarations avoid
# O(depth * N) list copying.
type DeclAcc is Data:
  DeclAcc{msgs_rev: List<&2, M.Message>, enums_rev: List<&2, M.Enum>}

def messages_into(+depth: Nat, xs: List<&2, R.Value>, +scope: String, state: W.Checked(DeclAcc)) -> W.Checked(DeclAcc):
  match depth xs state:
    case _ _ Fail{msg}: Fail{msg}
    case _ Nil{} Done{acc}: Done{acc}
    case 0n _ _: Fail{"Descriptor nesting exceeds 128 messages at " ++ scope}
    case 1n+d Con{v, tail} Done{DeclAcc{msgs_rev, enums_rev}}:
      step : W.Checked(DeclAcc) = do W.Checked<DeclAcc>:
        +doc : W.Doc <- W.object(v)
        n : String <- W.name(doc)
        +full : String = scope ++ "." ++ n
        +groups : List<&2, String> <- W.many(~String, ~String, ~oneof, W.values(8, doc), "")
        context : FieldScope = FieldScope{full, len_strings(groups, 0)}
        +fields : List<&2, M.Field> <- W.many(~FieldScope, ~M.Field, ~field, W.values(2, doc), context)
        count : U32 <- check_fields_go(fields, full, Done{FieldCheck{Set.new(), Set.new(), 0}})
        real_groups : List<&2, String> = take_strings(groups, count)
        opts : W.Doc <- W.sub(doc, 7)
        map : U32 <- W.number(opts, 7, 0)
        es : List<&2, M.Enum> <- W.many(~String, ~M.Enum, ~enum_decl, W.values(4, doc), full)
        after_self : DeclAcc = DeclAcc{Con{M.Message{full, fields, real_groups, nonzero(map)}, msgs_rev}, List.reverse.go(&2, M.Enum, es, enums_rev)}
        messages_into(d, W.values(3, doc), full, Done{after_self})
      messages_into(depth, tail, scope, step)

def valid_package(pkg: String) -> Bool:
  match pkg:
    case SNil{}: True{}
    case SCon{h, t}: List.all(~&2, ~String, ~W.is_id, String.split(SCon{h, t}, '.'))

def prefix(pkg: String) -> String:
  match pkg:
    case SNil{}: ""
    case SCon{h, t}: SCon{Chr{46}, SCon{h, t}}

type FileSchema is Data:
  FileSchema{path: String, schema: Schema}

def root_services(root: Bool, doc: W.Doc, scope: String) -> W.Checked(List<&2, M.Service>):
  match root:
    case False{}: Done{Nil{}}
    case True{}: W.many(~String, ~M.Service, ~service, W.values(6, doc), scope)

def finish_file_schema(decls: DeclAcc, es: List<&2, M.Enum>, ss: List<&2, M.Service>) -> Schema:
  DeclAcc{msgs_rev, enums_rev} = decls
  Schema{List.reverse(&2, M.Message, msgs_rev), List.reverse(&2, M.Enum, List.reverse.go(&2, M.Enum, es, enums_rev)), ss}

def require_valid_package(ok: Bool, path: String) -> W.Checked(Unit):
  match ok:
    case True{}: Done{Unit{}}
    case False{}: Fail{"Invalid protobuf package in " ++ path}

def known_non_proto3(known: Bool, path: String) -> W.Checked(Schema):
  match known:
    case True{}: Done{empty()}
    case False{}: Fail{"Unknown protobuf syntax in " ++ path}

def non_proto3_body(requested: Bool, +syntax: String, path: String) -> W.Checked(Schema):
  match requested:
    case True{}: Fail{"Only proto3 schemas are supported as roots: " ++ path}
    case False{}: known_non_proto3(String.is_empty(syntax) || String.eq(syntax, "proto2") || String.eq(syntax, "editions"), path)

# Files used to declare custom options often import descriptor.proto. Their
# proto2 or Editions message semantics only matter if a generated type uses
# them. Reference validation below checks that distinction after pooling files.
def file_body_checked(is_proto3: Bool, syntax: String, requested: Bool, +doc: W.Doc, +path: String) -> W.Checked(Schema):
  match is_proto3:
    case True{}:
      do W.Checked<Schema>:
        +pkg : String <- W.text(doc, 2)
        valid : Unit <- require_valid_package(valid_package(pkg), path)
        +scope : String = prefix(pkg)
        decls : DeclAcc <- messages_into(128n, W.values(4, doc), scope, Done{DeclAcc{Nil{}, Nil{}}})
        es : List<&2, M.Enum> <- W.many(~String, ~M.Enum, ~enum_decl, W.values(5, doc), scope)
        ss : List<&2, M.Service> <- root_services(requested, doc, scope)
        return finish_file_schema(decls, es, ss)
    case False{}: non_proto3_body(requested, syntax, path)

def file_body(+syntax: String, requested: Bool, doc: W.Doc, path: String) -> W.Checked(Schema):
  file_body_checked(String.eq(syntax, "proto3"), syntax, requested, doc, path)

type FilesAcc is Data:
  FilesAcc{roots: Set(), files: List<&2, FileSchema>}

def file_with_root(check: Set() & Bool, syntax: String, doc: W.Doc, +path: String, files: List<&2, FileSchema>) -> W.Checked(FilesAcc):
  (roots, requested) = check
  do W.Checked<FilesAcc>:
    schema : Schema <- file_body(syntax, requested, doc, path)
    return FilesAcc{roots, Con{FileSchema{path, schema}, files}}

def file_step(v: R.Value, roots: Set(), files: List<&2, FileSchema>) -> W.Checked(FilesAcc):
  do W.Checked<FilesAcc>:
    +doc : W.Doc <- W.file_object(v)
    +path : String <- W.text(doc, 1)
    valid : Unit <- W.require(Bool.not(String.is_empty(path)), "Missing file descriptor name")
    syntax : String <- W.text(doc, 12)
    file_with_root(Set.has(roots, path), syntax, doc, path, files)

def files_go(xs: List<&2, R.Value>, state: W.Checked(FilesAcc)) -> W.Checked(List<&2, FileSchema>):
  match xs state:
    case _ Fail{msg}: Fail{msg}
    case Nil{} Done{FilesAcc{_, rev}}: Done{List.reverse(&2, FileSchema, rev)}
    case Con{v, tail} Done{FilesAcc{roots, rev}}: files_go(tail, file_step(v, roots, rev))

def pool_go(xs: List<&2, FileSchema>, ms: List<&2, M.Message>, es: List<&2, M.Enum>, ss: List<&2, M.Service>) -> Schema:
  match xs:
    case Nil{}: Schema{List.reverse(&2, M.Message, ms), List.reverse(&2, M.Enum, es), List.reverse(&2, M.Service, ss)}
    case Con{FileSchema{_, Schema{m, e, s}}, rest}:
      pool_go(rest, List.reverse.go(&2, M.Message, m, ms), List.reverse.go(&2, M.Enum, e, es), List.reverse.go(&2, M.Service, s, ss))

def pool(xs: List<&2, FileSchema>) -> Schema:
  pool_go(xs, Nil{}, Nil{}, Nil{})

def add_file_path(check: Set() & Bool, +path: String) -> W.Checked(Set()):
  (acc, dup) = check
  match dup:
    case True{}: Fail{"Duplicate file descriptor: " ++ path}
    case False{}: Done{Set.add(acc, path)}

def file_paths_go(xs: List<&2, FileSchema>, state: W.Checked(Set())) -> W.Checked(Set()):
  match xs state:
    case _ Fail{msg}: Fail{msg}
    case Nil{} Done{acc}: Done{acc}
    case Con{FileSchema{+path, _}, t} Done{acc}:
      file_paths_go(t, add_file_path(Set.has(acc, path), path))

def check_root_step(check: Set() & Bool, h: String) -> W.Checked(Set()):
  (files, present) = check
  match present:
    case True{}: Done{files}
    case False{}: Fail{"Missing file descriptor: " ++ h}

def check_roots_go(xs: List<&2, String>, state: W.Checked(Set())) -> W.Checked(Unit):
  match xs state:
    case _ Fail{msg}: Fail{msg}
    case Nil{} Done{_}: Done{Unit{}}
    case Con{+h, t} Done{files}:
      check_roots_go(t, check_root_step(Set.has(files, h), h))

def message_name(m: M.Message) -> String:
  M.Message{name, _, _, _} = m
  name

def enum_name(e: M.Enum) -> String:
  M.Enum{name, _} = e
  name

def service_name(s: M.Service) -> String:
  M.Service{name, _} = s
  name

def add_symbol(check: Map<&2, U32> & Bool, +key: String, kind: U32) -> W.Checked(Map<&2, U32>):
  (acc, exists) = check
  match exists:
    case True{}: Fail{"Duplicate protobuf declaration: " ++ key}
    case False{}: Done{Map.set(&2, U32, acc, key, kind)}

def symbols_go(~A: Data, ~name: A -> String, xs: List<&2, A>, +kind: U32, state: W.Checked(Map<&2, U32>)) -> W.Checked(Map<&2, U32>):
  match xs state:
    case _ Fail{msg}: Fail{msg}
    case Nil{} Done{acc}: Done{acc}
    case Con{x, t} Done{acc}:
      +key = name(x)
      symbols_go(~A, ~name, t, kind, add_symbol(Map.has(&2, U32, acc, key), key, kind))

def check_ref_ok(ok: Bool, types: Map<&2, U32>, target: String, scope: String, sep: String, member: String) -> W.Checked(Map<&2, U32>):
  match ok:
    case True{}: Done{types}
    case False{}: Fail{"Expected a declared proto3 type for " ++ scope ++ sep ++ member ++ ": " ++ target}

def check_ref(found: Map<&2, U32> & U32, target: String, kind: U32, scope: String, sep: String, member: String) -> W.Checked(Map<&2, U32>):
  (types, actual) = found
  check_ref_ok(U32.is_eq(actual, kind), types, target, scope, sep, member)

def field_ref_step(is_ref: Bool, types: Map<&2, U32>, +target: String, kind: U32, scope: String, name: String) -> W.Checked(Map<&2, U32>):
  match is_ref:
    case False{}: Done{types}
    case True{}: check_ref(Map.get(U32, 0, types, target), target, kind, scope, ".", name)

def field_references(xs: List<&2, M.Field>, +scope: String, state: W.Checked(Map<&2, U32>)) -> W.Checked(Map<&2, U32>):
  match xs state:
    case _ Fail{msg}: Fail{msg}
    case Nil{} Done{types}: Done{types}
    case Con{M.Field{name, _, +kind, target, _, _, _, _}, t} Done{types}:
      is_ref = U32.is_eq(kind, 11) || U32.is_eq(kind, 14)
      field_references(t, scope, field_ref_step(is_ref, types, target, kind, scope, name))

def message_references(xs: List<&2, M.Message>, state: W.Checked(Map<&2, U32>)) -> W.Checked(Map<&2, U32>):
  match xs state:
    case _ Fail{msg}: Fail{msg}
    case Nil{} Done{types}: Done{types}
    case Con{M.Message{n, fs, _, _}, t} Done{types}:
      message_references(t, field_references(fs, n, Done{types}))

def method_references(xs: List<&2, M.Method>, +scope: String, state: W.Checked(Map<&2, U32>)) -> W.Checked(Map<&2, U32>):
  match xs state:
    case _ Fail{msg}: Fail{msg}
    case Nil{} Done{types}: Done{types}
    case Con{M.Method{+name, +input, +output, _, _}, t} Done{types}:
      do W.Checked<Map<&2, U32>>:
        t1 : Map<&2, U32> <- check_ref(Map.get(U32, 0, types, input), input, 11, scope, "/", name)
        method_references(t, scope, check_ref(Map.get(U32, 0, t1, output), output, 11, scope, "/", name))

def service_references(xs: List<&2, M.Service>, state: W.Checked(Map<&2, U32>)) -> W.Checked(Unit):
  match xs state:
    case _ Fail{msg}: Fail{msg}
    case Nil{} Done{_}: Done{Unit{}}
    case Con{M.Service{name, ms}, t} Done{types}:
      service_references(t, method_references(ms, name, Done{types}))

def resolve(+schema: Schema) -> W.Checked(Schema):
  Schema{ms, es, ss} = schema
  do W.Checked<Schema>:
    a : Map<&2, U32> <- symbols_go(~M.Message, ~message_name, ms, 11, Done{MTip{}})
    b : Map<&2, U32> <- symbols_go(~M.Enum, ~enum_name, es, 14, Done{a})
    c : Map<&2, U32> <- symbols_go(~M.Service, ~service_name, ss, 0, Done{b})
    d : Map<&2, U32> <- message_references(ms, Done{c})
    service_references(ss, Done{d})
    return schema

def root_name(context: String, v: R.Value) -> W.Checked(String):
  W.text_value(v)

def nonempty(xs: List<&2, String>) -> Bool:
  match xs:
    case Nil{}: False{}
    case Con{x, t}: True{}

def request(+doc: W.Doc) -> W.Checked(Schema):
  do W.Checked<Schema>:
    +roots : List<&2, String> <- W.many(~String, ~String, ~root_name, W.values(1, doc), "")
    any : Unit <- W.require(nonempty(roots), "No .proto files requested")
    +files : List<&2, FileSchema> <- files_go(W.values(15, doc), Done{FilesAcc{Set.from_list(roots), Nil{}}})
    paths : Set() <- file_paths_go(files, Done{Set.new()})
    found : Unit <- check_roots_go(roots, Done{paths})
    resolve(pool(files))
