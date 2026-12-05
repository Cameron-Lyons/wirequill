# Schema and text-format inputs consumed by protoc during the integration tests.
import Base
import ../tools/host.bend as Host

def common() -> String:
  String.join([
    "syntax = \"proto3\";",
    "package sample.types;",
    "",
    "message Label { string text = 1; }",
    "enum State { UNKNOWN = 0; ENABLED = 1; NEGATIVE = -1; }"
  ], "\n") ++ "\n"

def field_options() -> String:
  String.join([
    "syntax = \"proto2\";",
    "package annotations;",
    "import \"google/protobuf/descriptor.proto\";",
    "extend google.protobuf.FieldOptions { optional string hint = 51001; }"
  ], "\n") ++ "\n"

def item_schema() -> String:
  String.join([
    "syntax = \"proto3\";",
    "package sample;",
    "import \"common.proto\";",
    "import \"field_options.proto\";",
    "",
    "message Item {",
    "  message Metadata { fixed32 checksum = 1; }",
    "  optional uint32 count = 1 [(annotations.hint) = \"cardinality\"];",
    "  repeated sint32 deltas = 2;",
    "  sample.types.Label label = 3;",
    "  bytes payload = 4;",
    "  sample.types.State state = 5;",
    "  map<string, uint64> totals = 6;",
    "  Metadata meta = 7;",
    "  repeated fixed64 ids = 8 [packed = false];",
    "  oneof detail { string note = 9; bool enabled = 10; }",
    "}"
  ], "\n") ++ "\n"

def echo() -> String:
  String.join([
    "syntax = \"proto3\";",
    "package demo;",
    "",
    "message Value {",
    "  uint32 value = 1;",
    "}",
    "",
    "service Echo {",
    "  rpc Say(Value) returns (Value);",
    "  rpc List(Value) returns (stream Value);",
    "  rpc Collect(stream Value) returns (Value);",
    "  rpc Chat(stream Value) returns (stream Value);",
    "}"
  ], "\n") ++ "\n"

def blob() -> String:
  String.join([
    "syntax = \"proto3\";",
    "package demo;",
    "",
    "message Blob {",
    "  bytes data = 1;",
    "}",
    "",
    "service Transfer {",
    "  rpc Echo(Blob) returns (Blob);",
    "  rpc Stream(Blob) returns (stream Blob);",
    "}"
  ], "\n") ++ "\n"

def tree() -> String:
  String.join([
    "syntax = \"proto3\";",
    "package tree;",
    "",
    "message Node {",
    "  string label = 1;",
    "  repeated Node children = 2;",
    "  oneof link {",
    "    Node peer = 3;",
    "    uint32 id = 4;",
    "  }",
    "}",
    "message Envelope { Left value = 1; }",
    "message Left { Right right = 1; }",
    "message Right { Left left = 1; }"
  ], "\n") ++ "\n"

def legacy() -> String:
  String.join([
    "syntax = \"proto2\";",
    "message Old { required bool value = 1; }"
  ], "\n") ++ "\n"

def types_schema() -> String:
  String.join([
    "syntax = \"proto3\";",
    "package types;",
    "",
    "message Entry {",
    "  string title = 1;",
    "  uint32 rank = 2;",
    "}",
    "",
    "message AllScalars {",
    "  double ratio = 1;",
    "  float scale = 2;",
    "  int32 signed32 = 3;",
    "  int64 signed64 = 4;",
    "  uint64 unsigned64 = 5;",
    "  sint64 zigzag64 = 6;",
    "  sfixed32 fixed_s32 = 7;",
    "  sfixed64 fixed_s64 = 8;",
    "  map<int32, string> by_int32 = 9;",
    "  map<bool, uint32> by_bool = 10;",
    "  map<int64, string> by_int64 = 11;",
    "  map<string, Entry> by_name = 12;",
    "  map<int32, Entry> by_id = 13;",
    "}"
  ], "\n") ++ "\n"

def all_scalars_extra(extra: Bool) -> List<&2, String>:
  match extra:
    case False{}: Nil{}
    case True{}: ["by_name { key: \"beta\" value { title: \"second\" rank: 2 } }"]

def all_scalars_text(ratio: String, signed32: String, extra: Bool) -> String:
  String.join(List.append(&2, String, [
    "ratio: " ++ ratio,
    "scale: -3.25",
    "signed32: " ++ signed32,
    "signed64: -9000000000000000000",
    "unsigned64: 12345678901234567890",
    "zigzag64: -1000000000000",
    "fixed_s32: -123456",
    "fixed_s64: -987654321098765432",
    "by_int32 { key: -5 value: \"neg\" }",
    "by_int32 { key: 7 value: \"pos\" }",
    "by_bool { key: false value: 10 }",
    "by_bool { key: true value: 20 }",
    "by_int64 { key: -77 value: \"minus\" }",
    "by_int64 { key: 900 value: \"plus\" }",
    "by_name { key: \"alpha\" value { title: \"first\" rank: 1 } }",
    "by_name { key: \"empty\" value {} }",
    "by_id { key: -5 value { title: \"neg-entry\" rank: 9 } }"
  ], all_scalars_extra(extra)), "\n") ++ "\n"

def struct_text(updated: Bool) -> String:
  match updated:
    case False{}:
      String.join([
        "fields { key: \"num\" value { number_value: -12.5 } }",
        "fields { key: \"flag\" value { bool_value: true } }",
        "fields { key: \"nil\" value { null_value: NULL_VALUE } }",
        "fields { key: \"nested\" value { struct_value { fields { key: \"msg\" value { string_value: \"hi\" } } } } }",
        "fields { key: \"arr\" value { list_value { values { number_value: 42.25 } values { string_value: \"ok\" } } } }"
      ], "\n") ++ "\n"
    case True{}:
      String.join([
        "fields { key: \"num\" value { number_value: -12.5 } }",
        "fields { key: \"flag\" value { bool_value: false } }",
        "fields { key: \"nil\" value { null_value: NULL_VALUE } }",
        "fields { key: \"nested\" value { struct_value { fields { key: \"msg\" value { string_value: \"hi\" } } } } }",
        "fields { key: \"arr\" value { list_value { values { number_value: 42.25 } values { string_value: \"ok\" } } } }",
        "fields { key: \"added\" value { string_value: \"bend\" } }"
      ], "\n") ++ "\n"

def item_with_count(count: U32) -> String:
  String.join([
    "count: " ++ U32.show(count),
    "deltas: -1",
    "deltas: 300",
    "label { text: \"café\" }",
    "payload: \"\\000\\377x\"",
    "state: NEGATIVE",
    "totals { key: \"total\" value: 18446744073709551615 }",
    "meta { checksum: 4294967295 }",
    "ids: 9223372036854775808",
    "enabled: false"
  ], "\n") ++ "\n"

def item_text() -> String:
  item_with_count(0)

def wkt_schema() -> String:
  String.join([
    "syntax = \"proto3\";",
    "package wkt;",
    "import \"google/protobuf/timestamp.proto\";",
    "import \"google/protobuf/duration.proto\";",
    "import \"google/protobuf/struct.proto\";",
    "import \"google/protobuf/field_mask.proto\";",
    "import \"google/protobuf/empty.proto\";",
    "import \"google/protobuf/wrappers.proto\";",
    "",
    "enum Color {",
    "  COLOR_UNSPECIFIED = 0;",
    "  RED = 1;",
    "  GREEN = 2;",
    "}",
    "",
    "message Bundle {",
    "  google.protobuf.Timestamp ts = 1;",
    "  google.protobuf.Duration dur = 2;",
    "  google.protobuf.Struct st = 3;",
    "  google.protobuf.Value val = 4;",
    "  google.protobuf.ListValue lv = 5;",
    "  google.protobuf.FieldMask mask = 6;",
    "  google.protobuf.Empty emp = 7;",
    "  google.protobuf.DoubleValue w_double = 8;",
    "  google.protobuf.FloatValue w_float = 9;",
    "  google.protobuf.Int64Value w_int64 = 10;",
    "  google.protobuf.UInt64Value w_uint64 = 11;",
    "  google.protobuf.Int32Value w_int32 = 12;",
    "  google.protobuf.UInt32Value w_uint32 = 13;",
    "  google.protobuf.BoolValue w_bool = 14;",
    "  google.protobuf.StringValue w_string = 15;",
    "  google.protobuf.BytesValue w_bytes = 16;",
    "  string custom_field = 17 [json_name = \"myCustomName\"];",
    "  Color color = 18;",
    "  repeated Color colors = 19;",
    "  optional int32 opt_int = 20;",
    "  oneof pick {",
    "    string text_pick = 21;",
    "    int32 num_pick = 22;",
    "    google.protobuf.Value val_pick = 23;",
    "  }",
    "  map<string, int64> counts = 24;",
    "  map<bool, string> flags = 25;",
    "  map<int32, Color> by_code = 26;",
    "}"
  ], "\n") ++ "\n"

def save(path: String, contents: String) -> IO(Unit):
  do IO<Unit>:
    file : File <- IO.try(File, File.open(path, "x"))
    result : File & Result<&1, &1, U32 & String, Unit> <- File.write(file, contents)
    Host.finish_write(result)

def write(+dir: String) -> IO(Unit):
  do IO<Unit>:
    save(dir ++ "/common.proto", common())
    save(dir ++ "/field_options.proto", field_options())
    save(dir ++ "/fixture.proto", item_schema())
    save(dir ++ "/echo.proto", echo())
    save(dir ++ "/blob.proto", blob())
    save(dir ++ "/tree.proto", tree())
    save(dir ++ "/old.proto", legacy())
    save(dir ++ "/types.proto", types_schema())
    save(dir ++ "/wkt.proto", wkt_schema())
    save(dir ++ "/item.textproto", item_text())

def run(args: List<String>) -> IO(Unit):
  match args:
    case [_, dir]: write(dir)
    case _: IO.die(Unit, 1, "usage: bend tests/fixtures.bend <empty directory>")

def main() -> IO(Unit):
  IO.bind(List<String>, Unit, IO.args(), run)
