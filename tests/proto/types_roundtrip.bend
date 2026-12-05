import Base
import ./types.bend as T
import ./types_keep.bend as TK
import ./runtime.bend as R
import ./message_values.bend as V

def pop_empty(-A: Data, p: Map<&2, A> & Maybe<&2, A>, check: A -> Bool) -> Bool:
  (rem, found) = p
  match rem found:
    case MTip{} Some{v}: check(v)
    case _ _: False{}

def pop_then(-A: Data, p: Map<&2, A> & Maybe<&2, A>, check: A -> Bool, next: Map<&2, A> -> Bool) -> Bool:
  (rem, found) = p
  match found:
    case Some{v}: check(v) && next(rem)
    case None{}: False{}

def is_int32_entry(e: T.PB_types_AllScalars_ByInt32Entry, key: U32, val: String) -> Bool:
  match e:
    case T.PB_types_AllScalars_ByInt32Entry{k, v}: U32.is_eq(k, key) && String.eq(v, val)

def check_int32_map(m: Map<&2, T.PB_types_AllScalars_ByInt32Entry>) -> Bool:
  pop_then(T.PB_types_AllScalars_ByInt32Entry,
    Map.pop(&2, T.PB_types_AllScalars_ByInt32Entry, m, "4294967291"),
    e => is_int32_entry(e, 4294967291, "neg"),
    m1 => pop_empty(T.PB_types_AllScalars_ByInt32Entry,
      Map.pop(&2, T.PB_types_AllScalars_ByInt32Entry, m1, "7"),
      e => is_int32_entry(e, 7, "pos")))

def is_bool_entry(e: T.PB_types_AllScalars_ByBoolEntry, key: Bool, val: U32) -> Bool:
  match e key:
    case T.PB_types_AllScalars_ByBoolEntry{False{}, v} False{}: U32.is_eq(v, val)
    case T.PB_types_AllScalars_ByBoolEntry{True{}, v} True{}: U32.is_eq(v, val)
    case _ _: False{}

def check_bool_map(m: Map<&2, T.PB_types_AllScalars_ByBoolEntry>) -> Bool:
  pop_then(T.PB_types_AllScalars_ByBoolEntry,
    Map.pop(&2, T.PB_types_AllScalars_ByBoolEntry, m, "0"),
    e => is_bool_entry(e, False{}, 10),
    m1 => pop_empty(T.PB_types_AllScalars_ByBoolEntry,
      Map.pop(&2, T.PB_types_AllScalars_ByBoolEntry, m1, "1"),
      e => is_bool_entry(e, True{}, 20)))

def is_int64_entry(e: T.PB_types_AllScalars_ByInt64Entry, hi: U32, lo: U32, val: String) -> Bool:
  match e:
    case T.PB_types_AllScalars_ByInt64Entry{R.Word64{h, l}, v}:
      U32.is_eq(h, hi) && U32.is_eq(l, lo) && String.eq(v, val)

def check_int64_map(m: Map<&2, T.PB_types_AllScalars_ByInt64Entry>) -> Bool:
  pop_then(T.PB_types_AllScalars_ByInt64Entry,
    Map.pop(&2, T.PB_types_AllScalars_ByInt64Entry, m, V.word_key(R.Word64{4294967295, 4294967219})),
    e => is_int64_entry(e, 4294967295, 4294967219, "minus"),
    m1 => pop_empty(T.PB_types_AllScalars_ByInt64Entry,
      Map.pop(&2, T.PB_types_AllScalars_ByInt64Entry, m1, V.word_key(R.Word64{0, 900})),
      e => is_int64_entry(e, 0, 900, "plus")))

def is_name_entry(e: T.PB_types_AllScalars_ByNameEntry, key: String, title: String, rank: U32) -> Bool:
  match e:
    case T.PB_types_AllScalars_ByNameEntry{k, T.PB_types_Entry{t, r}}:
      String.eq(k, key) && String.eq(t, title) && U32.is_eq(r, rank)

def check_name_map(m: Map<&2, T.PB_types_AllScalars_ByNameEntry>) -> Bool:
  pop_then(T.PB_types_AllScalars_ByNameEntry,
    Map.pop(&2, T.PB_types_AllScalars_ByNameEntry, m, "alpha"),
    e => is_name_entry(e, "alpha", "first", 1),
    m1 => pop_empty(T.PB_types_AllScalars_ByNameEntry,
      Map.pop(&2, T.PB_types_AllScalars_ByNameEntry, m1, "empty"),
      e => is_name_entry(e, "empty", "", 0)))

def is_id_entry(e: T.PB_types_AllScalars_ByIdEntry, key: U32, title: String, rank: U32) -> Bool:
  match e:
    case T.PB_types_AllScalars_ByIdEntry{k, T.PB_types_Entry{t, r}}:
      U32.is_eq(k, key) && String.eq(t, title) && U32.is_eq(r, rank)

def check_id_map(m: Map<&2, T.PB_types_AllScalars_ByIdEntry>) -> Bool:
  pop_empty(T.PB_types_AllScalars_ByIdEntry,
    Map.pop(&2, T.PB_types_AllScalars_ByIdEntry, m, "4294967291"),
    e => is_id_entry(e, 4294967291, "neg-entry", 9))

def encode_if(ok: Bool, msg: T.PB_types_AllScalars) -> Maybe<&2, List<&2, U32>>:
  match ok:
    case False{}: None{}
    case True{}: T.PB_types_AllScalars.encode(msg)

def update(value: Maybe<&2, T.PB_types_AllScalars>) -> Maybe<&2, List<&2, U32>>:
  match value:
    case Some{T.PB_types_AllScalars{
      R.Word64{3223912448, 0},
      +scale,
      4294967254,
      R.Word64{2199491503, 494665728},
      R.Word64{2874452364, 3944680146},
      R.Word64{4294967063, 727379968},
      4294843840,
      R.Word64{4065011104, 3053931400},
      +by_int32,
      +by_bool,
      +by_int64,
      +by_name,
      +by_id
    }}:
      ok = U32.is_eq(F32.bits(scale), 3226468352)
        && check_int32_map(by_int32)
        && check_bool_map(by_bool)
        && check_int64_map(by_int64)
        && check_name_map(by_name)
        && check_id_map(by_id)
      next_names = Map.set(&2, T.PB_types_AllScalars_ByNameEntry, by_name, "beta",
        T.PB_types_AllScalars_ByNameEntry{"beta", T.PB_types_Entry{"second", 2}})
      updated : T.PB_types_AllScalars = T.PB_types_AllScalars{
        R.Word64{1078272000, 0},
        scale,
        99,
        R.Word64{2199491503, 494665728},
        R.Word64{2874452364, 3944680146},
        R.Word64{4294967063, 727379968},
        4294843840,
        R.Word64{4065011104, 3053931400},
        by_int32,
        by_bool,
        by_int64,
        next_names,
        by_id
      }
      encode_if(ok, updated)
    case _: None{}

# Duplicate map keys keep the last entry, and a map entry omitting its
# message value field decodes to the value type's default instance.
def check_dup_map(value: Maybe<&2, T.PB_types_AllScalars>) -> Bool:
  match value:
    case Some{T.PB_types_AllScalars{_, _, _, _, _, _, _, _, _, _, _, m, _}}:
      pop_then(T.PB_types_AllScalars_ByNameEntry,
        Map.pop(&2, T.PB_types_AllScalars_ByNameEntry, m, "a"),
        e => is_name_entry(e, "a", "", 0),
        m1 => pop_empty(T.PB_types_AllScalars_ByNameEntry,
          Map.pop(&2, T.PB_types_AllScalars_ByNameEntry, m1, "b"),
          e => is_name_entry(e, "b", "second", 2)))
    case _: False{}

def same_bytes(xs: List<&2, U32>, ys: List<&2, U32>) -> Bool:
  match xs ys:
    case Nil{} Nil{}: True{}
    case Con{x, xt} Con{y, yt}: U32.is_eq(x, y) && same_bytes(xt, yt)
    case _ _: False{}

def edit_keep(value: Maybe<&2, TK.PB_types_AllScalars>) -> Maybe<&2, List<&2, U32>>:
  match value:
    case Some{TK.PB_types_AllScalars{r, sc, 5, s64, u64, z64, fs32, fs64, bi32, bb, bi64, bn, bid, unk}}:
      TK.PB_types_AllScalars.encode(TK.PB_types_AllScalars{r, sc, 6, s64, u64, z64, fs32, fs64, bi32, bb, bi64, bn, bid, unk})
    case _: None{}

def check_keep_bytes(actual: Maybe<&2, List<&2, U32>>, expected: List<&2, U32>) -> Bool:
  match actual:
    case None{}: False{}
    case Some{bs}: same_bytes(bs, expected)

def verify(ok: Bool, why: String) -> IO(Unit):
  match ok:
    case True{}: IO.pure(Unit, Unit{})
    case False{}: IO.die(Unit, 1, why)

def written(r: File & Result<&1, &1, U32 & String, Unit>) -> IO(Unit):
  (f, ok) = r
  do IO<Unit>:
    File.close(f)
    IO.pass(Unit, ok)

def emit(out: Maybe<&2, List<&2, U32>>) -> IO(Unit):
  match out:
    case None{}: IO.die(Unit, 1, "typed AllScalars message did not match the protoc fixture")
    case Some{bytes}:
      do IO<Unit>:
        f : File <- IO.try(File, File.open("/dev/stdout", "w"))
        r : File & Result<&1, &1, U32 & String, Unit> <- File.write_bytes(f, bytes)
        written(r)

def received(r: File & Result<&1, &1, U32 & String, List<&2, U32>>) -> IO(Unit):
  (f, data) = r
  do IO<Unit>:
    File.close(f)
    bytes : List<&2, U32> <- IO.pass(List<&2, U32>, data)
    emit(update(T.PB_types_AllScalars.decode(bytes)))

def main() -> IO(Unit):
  dup_wire : List<&2, U32> = [98, 12, 10, 1, 97, 18, 7, 10, 3, 111, 108, 100, 16, 1, 98, 3, 10, 1, 97, 98, 14, 10, 1, 98, 18, 9, 10, 5, 102, 105, 114, 115, 116, 16, 1, 98, 15, 10, 1, 98, 18, 10, 10, 6, 115, 101, 99, 111, 110, 100, 16, 2]
  keep_in : List<&2, U32> = [24, 5, 98, 17, 10, 1, 107, 18, 9, 10, 2, 111, 107, 16, 3, 232, 4, 99, 144, 3, 88, 152, 6, 123]
  keep_out : List<&2, U32> = [24, 6, 98, 17, 10, 1, 107, 18, 9, 10, 2, 111, 107, 16, 3, 232, 4, 99, 144, 3, 88, 152, 6, 123]
  do IO<Unit>:
    verify(check_dup_map(T.PB_types_AllScalars.decode(dup_wire)), "map<string, Entry> duplicate key or default value failed")
    verify(check_keep_bytes(edit_keep(TK.PB_types_AllScalars.decode(keep_in)), keep_out), "preserve_unknown lost unknown fields in map<string, Entry>")
    f : File <- IO.try(File, File.open("/dev/stdin", "r"))
    r : File & Result<&1, &1, U32 & String, List<&2, U32>> <- File.read_bytes(f, 4096)
    received(r)
