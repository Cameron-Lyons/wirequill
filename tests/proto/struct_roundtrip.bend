import Base
import ./schema.bend as S
import ./struct_keep.bend as SK
import ./runtime.bend as R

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

def is_msg_entry(e: S.PB_google_protobuf_Struct_FieldsEntry) -> Bool:
  match e:
    case S.PB_google_protobuf_Struct_FieldsEntry{"msg", S.PB_google_protobuf_Value{Some{S.Choice_0_PB_google_protobuf_Value_string_0value{"hi"}}}}: True{}
    case _: False{}

def check_nested(s: S.PB_google_protobuf_Struct) -> Bool:
  match s:
    case S.PB_google_protobuf_Struct{fields}:
      pop_empty(S.PB_google_protobuf_Struct_FieldsEntry,
        Map.pop(&2, S.PB_google_protobuf_Struct_FieldsEntry, fields, "msg"),
        is_msg_entry)

def check_list(lv: S.PB_google_protobuf_ListValue) -> Bool:
  match lv:
    case S.PB_google_protobuf_ListValue{[
      S.PB_google_protobuf_Value{Some{S.Choice_0_PB_google_protobuf_Value_number_0value{R.Word64{1078272000, 0}}}},
      S.PB_google_protobuf_Value{Some{S.Choice_0_PB_google_protobuf_Value_string_0value{"ok"}}}
    ]}: True{}
    case _: False{}

def is_num_entry(e: S.PB_google_protobuf_Struct_FieldsEntry) -> Bool:
  match e:
    case S.PB_google_protobuf_Struct_FieldsEntry{"num", S.PB_google_protobuf_Value{Some{S.Choice_0_PB_google_protobuf_Value_number_0value{R.Word64{3223912448, 0}}}}}: True{}
    case _: False{}

def is_flag_entry(e: S.PB_google_protobuf_Struct_FieldsEntry) -> Bool:
  match e:
    case S.PB_google_protobuf_Struct_FieldsEntry{"flag", S.PB_google_protobuf_Value{Some{S.Choice_0_PB_google_protobuf_Value_bool_0value{True{}}}}}: True{}
    case _: False{}

def is_nil_entry(e: S.PB_google_protobuf_Struct_FieldsEntry) -> Bool:
  match e:
    case S.PB_google_protobuf_Struct_FieldsEntry{"nil", S.PB_google_protobuf_Value{Some{S.Choice_0_PB_google_protobuf_Value_null_0value{S.PB_google_protobuf_NullValue{0}}}}}: True{}
    case _: False{}

def is_nested_entry(e: S.PB_google_protobuf_Struct_FieldsEntry) -> Bool:
  match e:
    case S.PB_google_protobuf_Struct_FieldsEntry{"nested", S.PB_google_protobuf_Value{Some{S.Choice_0_PB_google_protobuf_Value_struct_0value{inner}}}}: check_nested(inner)
    case _: False{}

def is_arr_entry(e: S.PB_google_protobuf_Struct_FieldsEntry) -> Bool:
  match e:
    case S.PB_google_protobuf_Struct_FieldsEntry{"arr", S.PB_google_protobuf_Value{Some{S.Choice_0_PB_google_protobuf_Value_list_0value{lv}}}}: check_list(lv)
    case _: False{}

def check_fields(m: Map<&2, S.PB_google_protobuf_Struct_FieldsEntry>) -> Bool:
  pop_then(S.PB_google_protobuf_Struct_FieldsEntry,
    Map.pop(&2, S.PB_google_protobuf_Struct_FieldsEntry, m, "num"), is_num_entry,
    m1 => pop_then(S.PB_google_protobuf_Struct_FieldsEntry,
      Map.pop(&2, S.PB_google_protobuf_Struct_FieldsEntry, m1, "flag"), is_flag_entry,
      m2 => pop_then(S.PB_google_protobuf_Struct_FieldsEntry,
        Map.pop(&2, S.PB_google_protobuf_Struct_FieldsEntry, m2, "nil"), is_nil_entry,
        m3 => pop_then(S.PB_google_protobuf_Struct_FieldsEntry,
          Map.pop(&2, S.PB_google_protobuf_Struct_FieldsEntry, m3, "nested"), is_nested_entry,
          m4 => pop_empty(S.PB_google_protobuf_Struct_FieldsEntry,
            Map.pop(&2, S.PB_google_protobuf_Struct_FieldsEntry, m4, "arr"), is_arr_entry)))))

def encode_if(ok: Bool, s: S.PB_google_protobuf_Struct) -> Maybe<&2, List<&2, U32>>:
  match ok:
    case False{}: None{}
    case True{}: S.PB_google_protobuf_Struct.encode(s)

def update(value: Maybe<&2, S.PB_google_protobuf_Struct>) -> Maybe<&2, List<&2, U32>>:
  match value:
    case Some{S.PB_google_protobuf_Struct{+fields}}:
      ok = check_fields(fields)
      m1 = Map.set(&2, S.PB_google_protobuf_Struct_FieldsEntry, fields, "flag",
        S.PB_google_protobuf_Struct_FieldsEntry{"flag", S.PB_google_protobuf_Value{Some{S.Choice_0_PB_google_protobuf_Value_bool_0value{False{}}}}})
      m2 = Map.set(&2, S.PB_google_protobuf_Struct_FieldsEntry, m1, "added",
        S.PB_google_protobuf_Struct_FieldsEntry{"added", S.PB_google_protobuf_Value{Some{S.Choice_0_PB_google_protobuf_Value_string_0value{"bend"}}}})
      encode_if(ok, S.PB_google_protobuf_Struct{m2})
    case None{}: None{}

def same_bytes(xs: List<&2, U32>, ys: List<&2, U32>) -> Bool:
  match xs ys:
    case Nil{} Nil{}: True{}
    case Con{x, xt} Con{y, yt}: U32.is_eq(x, y) && same_bytes(xt, yt)
    case _ _: False{}

def edit_keep_popped(p: Map<&2, SK.PB_google_protobuf_Struct_FieldsEntry> & Maybe<&2, SK.PB_google_protobuf_Struct_FieldsEntry>,
  unk: List<&2, R.Field>) -> Maybe<&2, List<&2, U32>>:
  (rem, found) = p
  match rem found:
    case MTip{} Some{SK.PB_google_protobuf_Struct_FieldsEntry{"x", SK.PB_google_protobuf_Value{Some{SK.Choice_0_PB_google_protobuf_Value_string_0value{"v"}}, vunk}, eunk}}:
      updated_val : SK.PB_google_protobuf_Value = SK.PB_google_protobuf_Value{Some{SK.Choice_0_PB_google_protobuf_Value_string_0value{"w"}}, vunk}
      updated_entry : SK.PB_google_protobuf_Struct_FieldsEntry = SK.PB_google_protobuf_Struct_FieldsEntry{"x", updated_val, eunk}
      SK.PB_google_protobuf_Struct.encode(SK.PB_google_protobuf_Struct{
        Map.set(&2, SK.PB_google_protobuf_Struct_FieldsEntry, MTip{}, "x", updated_entry), unk})
    case _ _: None{}

def edit_keep(value: Maybe<&2, SK.PB_google_protobuf_Struct>) -> Maybe<&2, List<&2, U32>>:
  match value:
    case Some{SK.PB_google_protobuf_Struct{fields, unk}}:
      edit_keep_popped(Map.pop(&2, SK.PB_google_protobuf_Struct_FieldsEntry, fields, "x"), unk)
    case None{}: None{}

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
    case None{}: IO.die(Unit, 1, "google.protobuf.Struct did not match the protoc fixture")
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
    emit(update(S.PB_google_protobuf_Struct.decode(bytes)))

def main() -> IO(Unit):
  keep_in : List<&2, U32> = [10, 14, 10, 1, 120, 18, 6, 26, 1, 118, 232, 4, 55, 144, 3, 44, 152, 6, 33]
  keep_out : List<&2, U32> = [10, 14, 10, 1, 120, 18, 6, 26, 1, 119, 232, 4, 55, 144, 3, 44, 152, 6, 33]
  do IO<Unit>:
    verify(check_keep_bytes(edit_keep(SK.PB_google_protobuf_Struct.decode(keep_in)), keep_out), "preserve_unknown lost unknown fields in google.protobuf.Struct")
    f : File <- IO.try(File, File.open("/dev/stdin", "r"))
    r : File & Result<&1, &1, U32 & String, List<&2, U32>> <- File.read_bytes(f, 4096)
    received(r)
