# CLI ProtoJSON <-> wire converter paired with tests/grpc_interop.py to
# cross-check Wirequill ProtoJSON against Python google.protobuf.json_format.
import Base
import ./wkt.bend as W
import ./types.bend as T
import ./item.bend as I
import ./runtime.bend as R

def finish_read_bytes(r: File & Result<&1, &1, U32 & String, List<&2, U32>>) -> IO(List<&2, U32>):
  (f2, res) = r
  do IO<List<&2, U32>>:
    File.close(f2)
    IO.pass(List<&2, U32>, res)

def read_all_stdin() -> IO(List<&2, U32>):
  do IO<List<&2, U32>>:
    f : File <- IO.try(File, File.open("/dev/stdin", "r"))
    r : File & Result<&1, &1, U32 & String, List<&2, U32>> <- File.read_bytes(f, 1048576)
    finish_read_bytes(r)

def finish_write_bytes(r: File & Result<&1, &1, U32 & String, Unit>) -> IO(Unit):
  (f2, res) = r
  do IO<Unit>:
    File.close(f2)
    IO.pass(Unit, res)

def write_all_stdout(bs: List<&2, U32>) -> IO(Unit):
  do IO<Unit>:
    f : File <- IO.try(File, File.open("/dev/stdout", "w"))
    r : File & Result<&1, &1, U32 & String, Unit> <- File.write_bytes(f, bs)
    finish_write_bytes(r)

def unwrap_utf8(m: Maybe<&2, String>) -> IO(String):
  match m:
    case Some{s}: IO.pure(String, s)
    case None{}: IO.die(String, 1, "invalid UTF-8 on stdin")

def decode_utf8(bs: List<&2, U32>) -> IO(String):
  unwrap_utf8(R.get_string(R.Blob{bs}))

def unwrap_json(-A: Data, r: Result<&2, &2, String, A>) -> IO(A):
  match r:
    case Done{x}: IO.pure(A, x)
    case Fail{e}: IO.die(A, 1, e)

def unwrap_wire(-A: Data, msg: String, m: Maybe<&2, A>) -> IO(A):
  match m:
    case Some{x}: IO.pure(A, x)
    case None{}: IO.die(A, 1, msg)

def dispatch(kind: String, op: String, raw: List<&2, U32>) -> IO(Unit):
  match kind op:
    case "bundle" "json2wire":
      do IO<Unit>:
        js : String <- decode_utf8(raw)
        m : W.PB_wkt_Bundle <- unwrap_json(W.PB_wkt_Bundle, W.PB_wkt_Bundle.from_json(js))
        wire : List<&2, U32> <- unwrap_wire(List<&2, U32>, "encode Bundle failed", W.PB_wkt_Bundle.encode(m))
        write_all_stdout(wire)
    case "bundle" "json2wire_ign":
      do IO<Unit>:
        js : String <- decode_utf8(raw)
        m : W.PB_wkt_Bundle <- unwrap_json(W.PB_wkt_Bundle, W.PB_wkt_Bundle.from_json_with(True{}, js))
        wire : List<&2, U32> <- unwrap_wire(List<&2, U32>, "encode Bundle failed", W.PB_wkt_Bundle.encode(m))
        write_all_stdout(wire)
    case "bundle" "wire2json":
      do IO<Unit>:
        m : W.PB_wkt_Bundle <- unwrap_wire(W.PB_wkt_Bundle, "decode Bundle failed", W.PB_wkt_Bundle.decode(raw))
        IO.write(W.PB_wkt_Bundle.to_json(m))
    case "scalars" "json2wire":
      do IO<Unit>:
        js : String <- decode_utf8(raw)
        m : T.PB_types_AllScalars <- unwrap_json(T.PB_types_AllScalars, T.PB_types_AllScalars.from_json(js))
        wire : List<&2, U32> <- unwrap_wire(List<&2, U32>, "encode AllScalars failed", T.PB_types_AllScalars.encode(m))
        write_all_stdout(wire)
    case "scalars" "wire2json":
      do IO<Unit>:
        m : T.PB_types_AllScalars <- unwrap_wire(T.PB_types_AllScalars, "decode AllScalars failed", T.PB_types_AllScalars.decode(raw))
        IO.write(T.PB_types_AllScalars.to_json(m))
    case "item" "json2wire":
      do IO<Unit>:
        js : String <- decode_utf8(raw)
        m : I.PB_sample_Item <- unwrap_json(I.PB_sample_Item, I.PB_sample_Item.from_json(js))
        wire : List<&2, U32> <- unwrap_wire(List<&2, U32>, "encode Item failed", I.PB_sample_Item.encode(m))
        write_all_stdout(wire)
    case "item" "wire2json":
      do IO<Unit>:
        m : I.PB_sample_Item <- unwrap_wire(I.PB_sample_Item, "decode Item failed", I.PB_sample_Item.decode(raw))
        IO.write(I.PB_sample_Item.to_json(m))
    case _ _: IO.die(Unit, 2, "unknown protojson mode")

def launch(args: List<String>) -> IO(Unit):
  match args:
    case [_, kind, op]:
      do IO<Unit>:
        raw : List<&2, U32> <- read_all_stdin()
        dispatch(kind, op, raw)
    case _: IO.die(Unit, 2, "usage: json_interop_cli <bundle|scalars|item> <json2wire|json2wire_ign|wire2json>")

def main() -> IO(Unit):
  IO.bind(List<String>, Unit, IO.args(), launch)
