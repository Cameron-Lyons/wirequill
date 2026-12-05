import Base
import ./host.bend as Host

def wrote(pair: File & Result<&1, &1, U32 & String, Unit>) -> IO(File):
  (f, result) = pair
  do IO<File>:
    ok : Unit <- IO.pass(Unit, result)
    return f

def write(f: File, text: String) -> IO(File):
  IO.bind(File & Result<&1, &1, U32 & String, Unit>, File, File.write(f, text), wrote)

def push(s: String, acc: String) -> String:
  String.reverse.go(s, acc)

def push_literal(reversed: String, acc: String) -> String:
  push(String.quote(String.reverse(reversed)), push("    ", acc))

def literals(text: String, remaining: Nat, reversed: String, lines: Nat, buf: String, f: File) -> IO(File):
  match text remaining lines:
    case SNil{} _ _:
      write(f, String.reverse(push("\n  ])\n\n", push_literal(reversed, buf))))
    case SCon{c, tail} 0n 0n:
      do IO<File>:
        next : File <- write(f, String.reverse(push(",\n", push_literal(reversed, buf))))
        literals(tail, 127n, SCon{c, SNil{}}, 15n, "", next)
    case SCon{c, tail} 0n 1n+l:
      literals(tail, 127n, SCon{c, SNil{}}, l, push(",\n", push_literal(reversed, buf)), f)
    case SCon{c, tail} 1n+p l:
      literals(tail, p, SCon{c, reversed}, l, buf, f)

def asset(f: File, file_path: String, def_name: String) -> IO(File):
  do IO<File>:
    src : String <- Host.read_text(file_path)
    next : File <- write(f, "def " ++ def_name ++ "() -> String:\n  String.concat([\n")
    literals(src, 128n, "", 15n, "", next)

def module(f: File, +name: String) -> IO(File):
  asset(f, name ++ ".bend", name)

def embed(path: String) -> IO(Unit):
  do IO<Unit>:
    f : File <- IO.try(File, File.open(path, "w"))
    start : File <- write(f, "import Base\n\n")
    r : File <- module(start, "runtime")
    v : File <- module(r, "message_values")
    j : File <- module(v, "json_runtime")
    hp : File <- module(j, "hpack")
    hw : File <- module(hp, "h2_wire")
    tr : File <- module(hw, "transport")
    hc : File <- module(tr, "h2_conn")
    g : File <- module(hc, "grpc_runtime")
    ec : File <- asset(g, "effs/transport.c", "effs_transport_c")
    ej : File <- asset(ec, "effs/transport.js", "effs_transport_js")
    File.close(ej)
