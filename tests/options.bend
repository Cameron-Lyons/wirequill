import Base
import ../options.bend as Opt
import ../descriptor_wire.bend as W

def check(ok: Bool, msg: String) -> IO(Unit):
  match ok:
    case True{}: IO.pure(Unit, Unit{})
    case False{}: IO.die(Unit, 1, msg)

def bool_eq(a: Bool, b: Bool) -> Bool:
  match a b:
    case True{} True{}: True{}
    case False{} False{}: True{}
    case _ _: False{}

def is_ok(r: W.Checked(Opt.Options), expected_mod: String, expected_keep: Bool, expected_pkg: Maybe<&2, String>) -> Bool:
  match r expected_pkg:
    case Done{Opt.Options{mod, keep, None{}}} None{}:
      String.eq(mod, expected_mod) && bool_eq(keep, expected_keep)
    case Done{Opt.Options{mod, keep, Some{pkg}}} Some{want}:
      String.eq(mod, expected_mod) && bool_eq(keep, expected_keep) && String.eq(pkg, want)
    case _ _: False{}

def is_fail(r: W.Checked(Opt.Options), expected: String) -> Bool:
  match r:
    case Fail{msg}: String.contains(msg, expected)
    case Done{_}: False{}

def main() -> IO(Unit):
  do IO<Unit>:
    check(is_ok(Opt.parse(""), "schema", False{}, None{}), "empty options failed")
    check(is_ok(Opt.parse("runtime_package=cameron-lyons-wirequill@1.0.0.0"), "schema", False{},
      Some{"cameron-lyons-wirequill@1.0.0.0"}), "valid 4-part runtime_package failed")
    check(is_ok(Opt.parse("module=orders,preserve_unknown,runtime_package=0x0123456789abcdef0123456789abcdef"),
      "orders", True{}, Some{"0x0123456789abcdef0123456789abcdef"}), "valid hex runtime_package combined failed")
    check(is_ok(Opt.parse("runtime_package=a@0.0.0.0"), "schema", False{}, Some{"a@0.0.0.0"}), "minimal named package failed")
    check(is_fail(Opt.parse("runtime_package="), "runtime_package must be"), "accepted empty runtime_package")
    check(is_fail(Opt.parse("runtime_package=cameron-lyons-wirequill@0.2.0"), "runtime_package must be"), "accepted 3-part version")
    check(is_fail(Opt.parse("runtime_package=cameron-lyons-wirequill@0.2.0.0.1"), "runtime_package must be"), "accepted 5-part version")
    check(is_fail(Opt.parse("runtime_package=Foo-Bar@0.2.0.0"), "runtime_package must be"), "accepted uppercase package name")
    check(is_fail(Opt.parse("runtime_package=foo_bar@0.2.0.0"), "runtime_package must be"), "accepted underscore in package name")
    check(is_fail(Opt.parse("runtime_package=1foo@0.2.0.0"), "runtime_package must be"), "accepted leading digit in package name")
    check(is_fail(Opt.parse("runtime_package=-foo@0.2.0.0"), "runtime_package must be"), "accepted leading dash in package name")
    check(is_fail(Opt.parse("runtime_package=../evil@0.2.0.0"), "runtime_package must be"), "accepted path traversal")
    check(is_fail(Opt.parse("runtime_package=foo@0.2.0.a"), "runtime_package must be"), "accepted non-digit version")
    check(is_fail(Opt.parse("runtime_package=0x"), "runtime_package must be"), "accepted empty hex hash")
    check(is_fail(Opt.parse("runtime_package=0xABCDEF"), "runtime_package must be"), "accepted uppercase hex hash")
    check(is_fail(Opt.parse("runtime_package=0xzzzz"), "runtime_package must be"), "accepted non-hex hash")
    check(is_fail(Opt.parse("runtime_package=a@0.1.0.0,runtime_package=b@0.1.0.0"), "Duplicate generator parameter: runtime_package"),
      "accepted duplicate runtime_package")
    check(is_fail(Opt.parse("module=hpack"), "support file"), "accepted reserved hpack module")
    check(is_fail(Opt.parse("module=h2_wire"), "support file"), "accepted reserved h2_wire module")
    check(is_fail(Opt.parse("module=h2_conn"), "support file"), "accepted reserved h2_conn module")
    check(is_fail(Opt.parse("module=transport"), "support file"), "accepted reserved transport module")
    check(is_fail(Opt.parse("module=grpc_runtime"), "support file"), "accepted reserved grpc_runtime module")
    check(is_fail(Opt.parse("module=json_runtime"), "support file"), "accepted reserved json_runtime module")
