# Comprehensive ProtoJSON + canonical Well-Known Types round-trip and negative test suite.
import Base
import ./wkt.bend as W
import ./types.bend as T
import ./runtime.bend as R
import ./json_runtime.bend as J

def require(ok: Bool, why: String) -> IO(Unit):
  match ok:
    case True{}: IO.pure(Unit, Unit{})
    case False{}: IO.die(Unit, 1, why)

def is_fail(-A: Data, r: Result<&2, &2, String, A>) -> Bool:
  match r:
    case Fail{_}: True{}
    case Done{_}: False{}

def unwrap(-A: Data, label: String, r: Result<&2, &2, String, A>) -> IO(A):
  match r:
    case Done{x}: IO.pure(A, x)
    case Fail{err}: IO.die(A, 1, label ++ ": unexpected parse failure: " ++ err)

def bytes_eq(a: List<&2, U32>, b: List<&2, U32>) -> Bool:
  match a b:
    case Nil{} Nil{}: True{}
    case Con{x, xt} Con{y, yt}: U32.is_eq(x, y) && bytes_eq(xt, yt)
    case _ _: False{}

def str_list_eq(a: List<&2, String>, b: List<&2, String>) -> Bool:
  match a b:
    case Nil{} Nil{}: True{}
    case Con{x, xt} Con{y, yt}: String.eq(x, y) && str_list_eq(xt, yt)
    case _ _: False{}

def check_json_eq(label: String, +got: String, +want: String) -> IO(Unit):
  require(String.eq(got, want), label ++ ": expected " ++ want ++ ", got " ++ got)

def fm_paths(fm: W.PB_google_protobuf_FieldMask) -> List<&2, String>:
  W.PB_google_protobuf_FieldMask{ps} = fm
  ps

def bytes_val(bv: W.PB_google_protobuf_BytesValue) -> List<&2, U32>:
  W.PB_google_protobuf_BytesValue{bs} = bv
  bs

def int32_val(iv: W.PB_google_protobuf_Int32Value) -> U32:
  W.PB_google_protobuf_Int32Value{v} = iv
  v

def check_timestamp_tests() -> IO(Unit):
  do IO<Unit>:
    ts0 : W.PB_google_protobuf_Timestamp = W.PB_google_protobuf_Timestamp{R.Word64{0, 0}, 0}
    check_json_eq("ts epoch", W.PB_google_protobuf_Timestamp.to_json(ts0), "\"1970-01-01T00:00:00Z\"")
    ts_ms : W.PB_google_protobuf_Timestamp = W.PB_google_protobuf_Timestamp{R.Word64{0, 0}, 500000000}
    check_json_eq("ts ms", W.PB_google_protobuf_Timestamp.to_json(ts_ms), "\"1970-01-01T00:00:00.500Z\"")
    ts_us : W.PB_google_protobuf_Timestamp = W.PB_google_protobuf_Timestamp{R.Word64{0, 0}, 123456000}
    check_json_eq("ts us", W.PB_google_protobuf_Timestamp.to_json(ts_us), "\"1970-01-01T00:00:00.123456Z\"")
    ts_ns : W.PB_google_protobuf_Timestamp = W.PB_google_protobuf_Timestamp{R.Word64{0, 0}, 1}
    check_json_eq("ts ns", W.PB_google_protobuf_Timestamp.to_json(ts_ns), "\"1970-01-01T00:00:00.000000001Z\"")
    ts_min : W.PB_google_protobuf_Timestamp <- unwrap(W.PB_google_protobuf_Timestamp, "ts min",
      W.PB_google_protobuf_Timestamp.from_json("\"0001-01-01T00:00:00Z\""))
    check_json_eq("ts min rt", W.PB_google_protobuf_Timestamp.to_json(ts_min), "\"0001-01-01T00:00:00Z\"")
    ts_max : W.PB_google_protobuf_Timestamp <- unwrap(W.PB_google_protobuf_Timestamp, "ts max",
      W.PB_google_protobuf_Timestamp.from_json("\"9999-12-31T23:59:59.999999999Z\""))
    check_json_eq("ts max rt", W.PB_google_protobuf_Timestamp.to_json(ts_max), "\"9999-12-31T23:59:59.999999999Z\"")
    ts_off : W.PB_google_protobuf_Timestamp <- unwrap(W.PB_google_protobuf_Timestamp, "ts +02:00",
      W.PB_google_protobuf_Timestamp.from_json("\"1970-01-01T02:00:00.5+02:00\""))
    check_json_eq("ts offset normalized", W.PB_google_protobuf_Timestamp.to_json(ts_off), "\"1970-01-01T00:00:00.500Z\"")
    require(is_fail(W.PB_google_protobuf_Timestamp, W.PB_google_protobuf_Timestamp.from_json("\"2023-02-29T00:00:00Z\"")), "accepted non-leap Feb 29")
    require(is_fail(W.PB_google_protobuf_Timestamp, W.PB_google_protobuf_Timestamp.from_json("\"1970-01-01t00:00:00Z\"")), "accepted lowercase t")
    require(is_fail(W.PB_google_protobuf_Timestamp, W.PB_google_protobuf_Timestamp.from_json("\"1970-01-01T00:00:00z\"")), "accepted lowercase z")
    require(is_fail(W.PB_google_protobuf_Timestamp, W.PB_google_protobuf_Timestamp.from_json("null")), "accepted top-level null timestamp")

def check_duration_tests() -> IO(Unit):
  do IO<Unit>:
    d0 : W.PB_google_protobuf_Duration = W.PB_google_protobuf_Duration{R.Word64{0, 0}, 0}
    check_json_eq("dur 0", W.PB_google_protobuf_Duration.to_json(d0), "\"0s\"")
    d1 : W.PB_google_protobuf_Duration <- unwrap(W.PB_google_protobuf_Duration, "dur 1.5s",
      W.PB_google_protobuf_Duration.from_json("\"1.5s\""))
    check_json_eq("dur 1.5s out", W.PB_google_protobuf_Duration.to_json(d1), "\"1.500s\"")
    dn : W.PB_google_protobuf_Duration <- unwrap(W.PB_google_protobuf_Duration, "dur -0.5s",
      W.PB_google_protobuf_Duration.from_json("\"-0.5s\""))
    check_json_eq("dur -0.5s out", W.PB_google_protobuf_Duration.to_json(dn), "\"-0.500s\"")
    dmax : W.PB_google_protobuf_Duration <- unwrap(W.PB_google_protobuf_Duration, "dur max",
      W.PB_google_protobuf_Duration.from_json("\"315576000000.999999999s\""))
    check_json_eq("dur max out", W.PB_google_protobuf_Duration.to_json(dmax), "\"315576000000.999999999s\"")
    require(is_fail(W.PB_google_protobuf_Duration, W.PB_google_protobuf_Duration.from_json("\"315576000001s\"")), "accepted out-of-range duration")
    require(is_fail(W.PB_google_protobuf_Duration, W.PB_google_protobuf_Duration.from_json("\"1.5\"")), "accepted duration without s")

def check_field_mask_and_empty() -> IO(Unit):
  do IO<Unit>:
    fm : W.PB_google_protobuf_FieldMask = W.PB_google_protobuf_FieldMask{["foo_bar.baz_qux", "alpha"]}
    check_json_eq("field_mask out", W.PB_google_protobuf_FieldMask.to_json(fm), "\"fooBar.bazQux,alpha\"")
    fm1 : W.PB_google_protobuf_FieldMask <- unwrap(W.PB_google_protobuf_FieldMask, "field_mask in",
      W.PB_google_protobuf_FieldMask.from_json("\"fooBar.bazQux,alpha\""))
    require(str_list_eq(fm_paths(fm1), ["foo_bar.baz_qux", "alpha"]), "field_mask parsed paths mismatch")
    fm2 : W.PB_google_protobuf_FieldMask <- unwrap(W.PB_google_protobuf_FieldMask, "field_mask empty",
      W.PB_google_protobuf_FieldMask.from_json("\"\""))
    require(str_list_eq(fm_paths(fm2), Nil{}), "empty field_mask mismatch")
    require(is_fail(W.PB_google_protobuf_FieldMask, W.PB_google_protobuf_FieldMask.from_json("\"foo_bar\"")), "accepted underscore in FieldMask JSON")
    check_json_eq("empty out", W.PB_google_protobuf_Empty.to_json(W.PB_google_protobuf_Empty{}), "{}")
    e1 : W.PB_google_protobuf_Empty <- unwrap(W.PB_google_protobuf_Empty, "empty ok", W.PB_google_protobuf_Empty.from_json("{}"))
    require(is_fail(W.PB_google_protobuf_Empty, W.PB_google_protobuf_Empty.from_json("{\"x\":1}")), "accepted unknown field in Empty")
    e2 : W.PB_google_protobuf_Empty <- unwrap(W.PB_google_protobuf_Empty, "empty ignore_unknown",
      W.PB_google_protobuf_Empty.from_json_with(True{}, "{\"x\":1}"))
    IO.pure(Unit, Unit{})

def check_struct_and_value() -> IO(Unit):
  do IO<Unit>:
    raw : String = "{\"arr\":[42.25,\"ok\",null,true],\"nested\":{\"k\":\"v\"},\"nil\":null,\"num\":-12.5}"
    +st : W.PB_google_protobuf_Struct <- unwrap(W.PB_google_protobuf_Struct, "struct parse",
      W.PB_google_protobuf_Struct.from_json(raw))
    st_json : String = W.PB_google_protobuf_Struct.to_json(st)
    st2 : W.PB_google_protobuf_Struct <- unwrap(W.PB_google_protobuf_Struct, "struct reparse",
      W.PB_google_protobuf_Struct.from_json(st_json))
    w1 : List<&2, U32> = Maybe.default(&2, List<&2, U32>, W.PB_google_protobuf_Struct.encode(st), Nil{})
    w2 : List<&2, U32> = Maybe.default(&2, List<&2, U32>, W.PB_google_protobuf_Struct.encode(st2), Nil{})
    require(bytes_eq(w1, w2), "Struct JSON round-trip wire mismatch")
    v_null : W.PB_google_protobuf_Value <- unwrap(W.PB_google_protobuf_Value, "value null",
      W.PB_google_protobuf_Value.from_json("null"))
    check_json_eq("value null out", W.PB_google_protobuf_Value.to_json(v_null), "null")
    lv : W.PB_google_protobuf_ListValue <- unwrap(W.PB_google_protobuf_ListValue, "listvalue",
      W.PB_google_protobuf_ListValue.from_json("[1,null,\"hi\",false]"))
    check_json_eq("listvalue out", W.PB_google_protobuf_ListValue.to_json(lv), "[1,null,\"hi\",false]")

def check_wrappers() -> IO(Unit):
  do IO<Unit>:
    check_json_eq("Int32Value(0)", W.PB_google_protobuf_Int32Value.to_json(W.PB_google_protobuf_Int32Value{0}), "0")
    check_json_eq("Int64Value(-42)", W.PB_google_protobuf_Int64Value.to_json(W.PB_google_protobuf_Int64Value{R.Word64{4294967295, 4294967254}}), "\"-42\"")
    check_json_eq("UInt64Value max", W.PB_google_protobuf_UInt64Value.to_json(W.PB_google_protobuf_UInt64Value{R.Word64{4294967295, 4294967295}}), "\"18446744073709551615\"")
    check_json_eq("BoolValue(false)", W.PB_google_protobuf_BoolValue.to_json(W.PB_google_protobuf_BoolValue{False{}}), "false")
    check_json_eq("StringValue empty", W.PB_google_protobuf_StringValue.to_json(W.PB_google_protobuf_StringValue{""}), "\"\"")
    check_json_eq("BytesValue", W.PB_google_protobuf_BytesValue.to_json(W.PB_google_protobuf_BytesValue{[0, 255, 120]}), "\"AP94\"")
    bv : W.PB_google_protobuf_BytesValue <- unwrap(W.PB_google_protobuf_BytesValue, "url-safe b64",
      W.PB_google_protobuf_BytesValue.from_json("\"-_8\""))
    require(bytes_eq(bytes_val(bv), [251, 255]), "URL-safe base64 decode mismatch")
    fv : W.PB_google_protobuf_FloatValue <- unwrap(W.PB_google_protobuf_FloatValue, "float NaN",
      W.PB_google_protobuf_FloatValue.from_json("\"NaN\""))
    check_json_eq("float NaN out", W.PB_google_protobuf_FloatValue.to_json(fv), "\"NaN\"")
    dv_inf : W.PB_google_protobuf_DoubleValue <- unwrap(W.PB_google_protobuf_DoubleValue, "double -Inf",
      W.PB_google_protobuf_DoubleValue.from_json("\"-Infinity\""))
    check_json_eq("double -Inf out", W.PB_google_protobuf_DoubleValue.to_json(dv_inf), "\"-Infinity\"")
    dv_pi : W.PB_google_protobuf_DoubleValue <- unwrap(W.PB_google_protobuf_DoubleValue, "double pi",
      W.PB_google_protobuf_DoubleValue.from_json("3.141592653589793"))
    check_json_eq("double pi out", W.PB_google_protobuf_DoubleValue.to_json(dv_pi), "3.141592653589793")
    dv_min : W.PB_google_protobuf_DoubleValue <- unwrap(W.PB_google_protobuf_DoubleValue, "double subnormal",
      W.PB_google_protobuf_DoubleValue.from_json("5e-324"))
    check_json_eq("double subnormal out", W.PB_google_protobuf_DoubleValue.to_json(dv_min), "5e-324")
    dv_max : W.PB_google_protobuf_DoubleValue <- unwrap(W.PB_google_protobuf_DoubleValue, "double max",
      W.PB_google_protobuf_DoubleValue.from_json("1.7976931348623157e+308"))
    check_json_eq("double max out", W.PB_google_protobuf_DoubleValue.to_json(dv_max), "1.7976931348623157e+308")
    require(is_fail(W.PB_google_protobuf_FloatValue, W.PB_google_protobuf_FloatValue.from_json("3.5e38")), "accepted float overflow")
    require(is_fail(W.PB_google_protobuf_DoubleValue, W.PB_google_protobuf_DoubleValue.from_json("1e309")), "accepted double overflow")
    iv100 : W.PB_google_protobuf_Int32Value <- unwrap(W.PB_google_protobuf_Int32Value, "int32 1e2",
      W.PB_google_protobuf_Int32Value.from_json("1e2"))
    require(U32.is_eq(int32_val(iv100), 100), "int32 1e2 != 100")
    iv1 : W.PB_google_protobuf_Int32Value <- unwrap(W.PB_google_protobuf_Int32Value, "int32 1.0",
      W.PB_google_protobuf_Int32Value.from_json("1.0"))
    require(U32.is_eq(int32_val(iv1), 1), "int32 1.0 != 1")
    require(is_fail(W.PB_google_protobuf_Int32Value, W.PB_google_protobuf_Int32Value.from_json("1.5")), "accepted fractional int32")
    require(is_fail(W.PB_google_protobuf_Int32Value, W.PB_google_protobuf_Int32Value.from_json("2147483648")), "accepted int32 overflow")

def check_bundle_semantics() -> IO(Unit):
  do IO<Unit>:
    check_json_eq("default bundle", W.PB_wkt_Bundle.to_json(W.PB_wkt_Bundle.default()), "{}")
    input1 : String = "{\"myCustomName\":\"hi\",\"w_int32\":0,\"wBool\":null,\"val\":null,\"opt_int\":0,\"textPick\":\"\",\"numPick\":null,\"color\":\"RED\",\"colors\":[\"GREEN\",99]}"
    +b1 : W.PB_wkt_Bundle <- unwrap(W.PB_wkt_Bundle, "bundle1", W.PB_wkt_Bundle.from_json(input1))
    +j1 : String = W.PB_wkt_Bundle.to_json(b1)
    require(String.contains(j1, "\"myCustomName\":\"hi\""), "missing custom json_name: " ++ j1)
    require(String.contains(j1, "\"wInt32\":0"), "missing present zero Int32Value: " ++ j1)
    require(Bool.not(String.contains(j1, "wBool")), "null wrapper should be omitted: " ++ j1)
    require(String.contains(j1, "\"val\":null"), "Value set to null must remain present: " ++ j1)
    require(String.contains(j1, "\"optInt\":0"), "present optional 0 must be emitted: " ++ j1)
    require(String.contains(j1, "\"textPick\":\"\""), "active empty oneof must be emitted: " ++ j1)
    require(String.contains(j1, "\"color\":\"RED\""), "enum name mismatch: " ++ j1)
    require(String.contains(j1, "\"colors\":[\"GREEN\",99]"), "repeated enum with unknown number mismatch: " ++ j1)
    b_snake : W.PB_wkt_Bundle <- unwrap(W.PB_wkt_Bundle, "bundle snake",
      W.PB_wkt_Bundle.from_json("{\"custom_field\":\"snake\"}"))
    check_json_eq("snake emitted as json_name", W.PB_wkt_Bundle.to_json(b_snake), "{\"myCustomName\":\"snake\"}")
    require(is_fail(W.PB_wkt_Bundle, W.PB_wkt_Bundle.from_json("{\"textPick\":\"a\",\"numPick\":1}")), "accepted two oneof branches")
    require(is_fail(W.PB_wkt_Bundle, W.PB_wkt_Bundle.from_json("{\"textPick\":\"a\",\"text_pick\":\"b\"}")), "accepted duplicate oneof branch")
    require(is_fail(W.PB_wkt_Bundle, W.PB_wkt_Bundle.from_json("{\"unknownField\":123}")), "accepted unknown field")
    b_ign : W.PB_wkt_Bundle <- unwrap(W.PB_wkt_Bundle, "ignore unknown",
      W.PB_wkt_Bundle.from_json_with(True{}, "{\"unknownField\":{\"a\":[1,2]},\"color\":\"BOGUS\",\"colors\":[\"RED\",\"BOGUS\",2]}"))
    check_json_eq("ignore_unknown enum result", W.PB_wkt_Bundle.to_json(b_ign), "{\"colors\":[\"RED\",\"GREEN\"]}")
    require(is_fail(W.PB_wkt_Bundle, W.PB_wkt_Bundle.from_json("{\"color\":\"BOGUS\"}")), "accepted unknown enum with ignore_unknown=False")
    require(is_fail(W.PB_wkt_Bundle, W.PB_wkt_Bundle.from_json("{\"flags\":{\"1\":\"bad\"}}")), "accepted non-bool map key")
    b_map : W.PB_wkt_Bundle <- unwrap(W.PB_wkt_Bundle, "maps",
      W.PB_wkt_Bundle.from_json("{\"counts\":{\"a\":\"-9000000000000000000\",\"b\":42},\"flags\":{\"true\":\"yes\",\"false\":\"no\"},\"byCode\":{\"-5\":\"GREEN\"}}"))
    +jm : String = W.PB_wkt_Bundle.to_json(b_map)
    require(String.contains(jm, "\"-9000000000000000000\""), "int64 map value not quoted string: " ++ jm)
    require(String.contains(jm, "\"true\":\"yes\""), "bool map key mismatch: " ++ jm)
    require(String.contains(jm, "\"-5\":\"GREEN\""), "int32->enum map mismatch: " ++ jm)
    b_surr : W.PB_wkt_Bundle <- unwrap(W.PB_wkt_Bundle, "surrogate pair",
      W.PB_wkt_Bundle.from_json("{\"myCustomName\":\"\\uD83D\\uDE00\\n\\t\\\"\\\\\"}"))
    check_json_eq("surrogate roundtrip", W.PB_wkt_Bundle.to_json(b_surr), "{\"myCustomName\":\"😀\\n\\t\\\"\\\\\"}")
    require(is_fail(W.PB_wkt_Bundle, W.PB_wkt_Bundle.from_json("{\"myCustomName\":\"\\uD83D\"}")), "accepted lone high surrogate")
    require(is_fail(W.PB_wkt_Bundle, W.PB_wkt_Bundle.from_json("{\"myCustomName\":\"\\uDE00\"}")), "accepted lone low surrogate")

def check_all_scalars_json() -> IO(Unit):
  do IO<Unit>:
    js : String = "{\"ratio\":-12.5,\"scale\":-3.25,\"signed32\":-42,\"signed64\":\"-9000000000000000000\",\"unsigned64\":\"12345678901234567890\",\"zigzag64\":\"-1000000000000\",\"fixedS32\":-123456,\"fixedS64\":\"-987654321098765432\",\"byInt32\":{\"-5\":\"neg\",\"7\":\"pos\"},\"byBool\":{\"false\":10,\"true\":20},\"byInt64\":{\"-77\":\"minus\",\"900\":\"plus\"},\"byName\":{\"alpha\":{\"title\":\"first\",\"rank\":1},\"empty\":{}},\"byId\":{\"-5\":{\"title\":\"neg-entry\",\"rank\":9}}}"
    +m1 : T.PB_types_AllScalars <- unwrap(T.PB_types_AllScalars, "AllScalars from_json", T.PB_types_AllScalars.from_json(js))
    +j1 : String = T.PB_types_AllScalars.to_json(m1)
    m2 : T.PB_types_AllScalars <- unwrap(T.PB_types_AllScalars, "AllScalars reparse", T.PB_types_AllScalars.from_json(j1))
    w1 : List<&2, U32> = Maybe.default(&2, List<&2, U32>, T.PB_types_AllScalars.encode(m1), Nil{})
    w2 : List<&2, U32> = Maybe.default(&2, List<&2, U32>, T.PB_types_AllScalars.encode(m2), Nil{})
    require(bytes_eq(w1, w2), "AllScalars JSON round-trip wire mismatch: " ++ j1)

def main() -> IO(Unit):
  do IO<Unit>:
    check_timestamp_tests()
    check_duration_tests()
    check_field_mask_and_empty()
    check_struct_and_value()
    check_wrappers()
    check_bundle_semantics()
    check_all_scalars_json()
    IO.print("ProtoJSON + WKT round-trip tests passed.")
