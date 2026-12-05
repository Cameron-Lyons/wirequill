import Base
import ./descriptor_wire.bend as W

type Options is Data:
  Options{module_name: String, preserve_unknown: Bool, runtime_package: Maybe<&2, String>}

type Settings is Data:
  Settings{module_name: Maybe<&2, String>, preserve_unknown: Bool, runtime_package: Maybe<&2, String>}

def module_name(+s: String) -> W.Checked(String):
  +lower = String.to_lower(s)
  reserved = String.eq(lower, "runtime")
    || String.eq(lower, "message_values")
    || String.eq(lower, "json_runtime")
    || String.eq(lower, "grpc_runtime")
    || String.eq(lower, "hpack")
    || String.eq(lower, "h2_wire")
    || String.eq(lower, "h2_conn")
    || String.eq(lower, "transport")
  do W.Checked<String>:
    valid : Unit <- W.require(W.is_id(s), "module must be a single identifier")
    free : Unit <- W.require(Bool.not(reserved), "module conflicts with a generated support file: " ++ s)
    return s

def is_lower(+c: U32) -> Bool:
  U32.is_ge(c, 97) && U32.is_le(c, 122)

def is_digit(+c: U32) -> Bool:
  U32.is_ge(c, 48) && U32.is_le(c, 57)

def is_hex_lower(+c: U32) -> Bool:
  is_digit(c) || (U32.is_ge(c, 97) && U32.is_le(c, 102))

def is_pkg_char(+c: U32) -> Bool:
  is_lower(c) || is_digit(c) || U32.is_eq(c, 45)

def hex_tail(s: String, +count: U32) -> Bool:
  match s:
    case SNil{}: U32.is_ge(count, 1) && U32.is_le(count, 64)
    case SCon{Chr{c}, rest}: is_hex_lower(c) && hex_tail(rest, U32.add(count, 1))

def is_hex_package(s: String) -> Bool:
  match s:
    case SCon{'0', SCon{'x', rest}}: hex_tail(rest, 0)
    case _: False{}

def pkg_name_tail(s: String, +count: U32) -> Bool:
  match s:
    case SNil{}: U32.is_le(count, 64)
    case SCon{Chr{c}, rest}: is_pkg_char(c) && pkg_name_tail(rest, U32.add(count, 1))

def is_pkg_name(s: String) -> Bool:
  match s:
    case SNil{}: False{}
    case SCon{Chr{c}, rest}: is_lower(c) && pkg_name_tail(rest, 1)

def all_digits(s: String, +count: U32) -> Bool:
  match s:
    case SNil{}: U32.is_ge(count, 1) && U32.is_le(count, 10)
    case SCon{Chr{c}, rest}: is_digit(c) && all_digits(rest, U32.add(count, 1))

def is_version_part(+part: String) -> Bool:
  all_digits(part, 0) && Maybe.is_some(&2, U32, U32.read(part))

def is_four_part_version(parts: List<&2, String>) -> Bool:
  match parts:
    case [a, b, c, d]:
      is_version_part(a) && is_version_part(b) && is_version_part(c) && is_version_part(d)
    case _: False{}

def is_named_parts(parts: List<&2, String>) -> Bool:
  match parts:
    case [name, version]: is_pkg_name(name) && is_four_part_version(String.split(version, '.'))
    case _: False{}

def is_runtime_package(+s: String) -> Bool:
  is_hex_package(s) || is_named_parts(String.split(s, '@'))

def runtime_package(+s: String) -> W.Checked(String):
  do W.Checked<String>:
    ok : Unit <- W.require(is_runtime_package(s), "runtime_package must be <name>@<a>.<b>.<c>.<d> or 0x<hex>: " ++ s)
    return s

def setting(preserve: Bool, is_module: Bool, is_runtime_pkg: Bool, +arg: String, state: Settings) -> W.Checked(Settings):
  match preserve is_module is_runtime_pkg state:
    case True{} _ _ Settings{name, False{}, pkg}: Done{Settings{name, True{}, pkg}}
    case True{} _ _ Settings{_, True{}, _}: Fail{"Duplicate generator parameter: preserve_unknown"}
    case _ True{} _ Settings{None{}, keep, pkg}:
      do W.Checked<Settings>:
        n : String <- module_name(String.drop(arg, 7n))
        return Settings{Some{n}, keep, pkg}
    case _ True{} _ Settings{Some{_}, _, _}: Fail{"Duplicate generator parameter: module"}
    case _ _ True{} Settings{name, keep, None{}}:
      do W.Checked<Settings>:
        p : String <- runtime_package(String.drop(arg, 16n))
        return Settings{name, keep, Some{p}}
    case _ _ True{} Settings{_, _, Some{_}}: Fail{"Duplicate generator parameter: runtime_package"}
    case _ _ _ _: Fail{"Unknown generator parameter: " ++ arg}

def options(xs: List<&2, String>, state: Settings) -> W.Checked(Options):
  match xs:
    case Nil{}:
      Settings{name, keep, pkg} = state
      Done{Options{Maybe.default(&2, String, name, "schema"), keep, pkg}}
    case Con{+arg, rest}:
      do W.Checked<Options>:
        next : Settings <- setting(
          String.eq(arg, "preserve_unknown"),
          String.starts_with(arg, "module="),
          String.starts_with(arg, "runtime_package="),
          arg, state)
        options(rest, next)

def parse(s: String) -> W.Checked(Options):
  match s:
    case "": Done{Options{"schema", False{}, None{}}}
    case text: options(String.split(text, ','), Settings{None{}, False{}, None{}})
