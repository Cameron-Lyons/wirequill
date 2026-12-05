# Deterministic seeded adversarial fuzz and property test suite for Wirequill's
# pure parsers and codecs: protobuf wire (runtime.bend), ProtoJSON (json_runtime.bend),
# HPACK (hpack.bend), and HTTP/2 framing/state machine (h2_wire.bend).
import Base
import ../runtime.bend as R
import ../json_runtime.bend as J
import ../hpack.bend as Hp
import ../h2_wire.bend as Wire

# ---------------------------------------------------------------------------
# Deterministic xorshift32 PRNG and common helpers
# ---------------------------------------------------------------------------

def rng(seed: U32) -> U32:
  U32.add(U32.mul(seed, 1664525), 1013904223)

type BytesRng is Data:
  BytesRng{bs: List<&2, U32>, seed: U32}

def br_bs(r: BytesRng) -> List<&2, U32>:
  match r:
    case BytesRng{bs, _}: bs

def br_seed(r: BytesRng) -> U32:
  match r:
    case BytesRng{_, s}: s

def rand_bytes_go(n: Nat, seed: U32, acc: List<&2, U32>) -> BytesRng:
  match n:
    case 0n: BytesRng{List.reverse(&2, U32, acc), seed}
    case 1n+p:
      +s1 = rng(seed)
      rand_bytes_go(p, s1, Con{U32.and(s1, 255), acc})

def rand_bytes(n: Nat, seed: U32) -> BytesRng:
  rand_bytes_go(n, seed, Nil{})

def u32_list_eq(a: List<&2, U32>, b: List<&2, U32>) -> Bool:
  match a b:
    case Nil{} Nil{}: True{}
    case Con{x, xt} Con{y, yt}: U32.is_eq(x, y) && u32_list_eq(xt, yt)
    case _ _: False{}

def w64_eq(a: R.Word64, b: R.Word64) -> Bool:
  match a b:
    case R.Word64{ah, al} R.Word64{bh, bl}: U32.is_eq(ah, bh) && U32.is_eq(al, bl)

def str_list_eq(a: List<&2, String>, b: List<&2, String>) -> Bool:
  match a b:
    case Nil{} Nil{}: True{}
    case Con{x, xt} Con{y, yt}: String.eq(x, y) && str_list_eq(xt, yt)
    case _ _: False{}

def repeat_char(n: Nat, +c: Char, acc: String) -> String:
  match n:
    case 0n: acc
    case 1n+p: repeat_char(p, c, SCon{c, acc})

def require(ok: Bool, msg: String) -> Result<&2, &2, String, Unit>:
  match ok:
    case True{}: Done{Unit{}}
    case False{}: Fail{msg}

def check_fail_j(r: Result<&2, &2, String, J.Json>) -> Bool:
  match r:
    case Fail{_}: True{}
    case Done{_}: False{}

def check_fail_u32(r: Result<&2, &2, String, U32>) -> Bool:
  match r:
    case Fail{_}: True{}
    case Done{_}: False{}

def check_fail_w64(r: Result<&2, &2, String, R.Word64>) -> Bool:
  match r:
    case Fail{_}: True{}
    case Done{_}: False{}

def check_fail_f32(r: Result<&2, &2, String, F32>) -> Bool:
  match r:
    case Fail{_}: True{}
    case Done{_}: False{}

def check_fail_bytes(r: Result<&2, &2, String, List<&2, U32>>) -> Bool:
  match r:
    case Fail{_}: True{}
    case Done{_}: False{}

def check_fail_sn(r: Result<&2, &2, String, J.SecNanos>) -> Bool:
  match r:
    case Fail{_}: True{}
    case Done{_}: False{}

def check_fail_strs(r: Result<&2, &2, String, List<&2, String>>) -> Bool:
  match r:
    case Fail{_}: True{}
    case Done{_}: False{}

def check_fail_hp(r: Result<&2, &2, String, Hp.HBlock>) -> Bool:
  match r:
    case Fail{_}: True{}
    case Done{_}: False{}

def check_none_fields(m: Maybe<&2, List<&2, R.Field>>) -> Bool:
  match m:
    case None{}: True{}
    case Some{_}: False{}

# ---------------------------------------------------------------------------
# 1. Protobuf wire fuzzing & property round-trips (runtime.bend)
# ---------------------------------------------------------------------------

type WireEq is Data:
  WEVal{a: R.Value, b: R.Value}
  WEList{a: List<&2, R.Field>, b: List<&2, R.Field>}

def wire_eq(+fuel: Nat, task: WireEq) -> Bool:
  match fuel task:
    case 0n _: False{}
    case 1n+p WEVal{R.Var{ah, al}, R.Var{bh, bl}}: U32.is_eq(ah, bh) && U32.is_eq(al, bl)
    case 1n+p WEVal{R.W64{ah, al}, R.W64{bh, bl}}: U32.is_eq(ah, bh) && U32.is_eq(al, bl)
    case 1n+p WEVal{R.Blob{ax}, R.Blob{bx}}: u32_list_eq(ax, bx)
    case 1n+p WEVal{R.W32{aw}, R.W32{bw}}: U32.is_eq(aw, bw)
    case 1n+p WEVal{R.Group{af}, R.Group{bf}}: wire_eq(p, WEList{af, bf})
    case 1n+p WEVal{_, _}: False{}
    case 1n+p WEList{Nil{}, Nil{}}: True{}
    case 1n+p WEList{Con{R.Field{an, av}, at}, Con{R.Field{bn, bv}, bt}}:
      U32.is_eq(an, bn) && wire_eq(p, WEVal{av, bv}) && wire_eq(p, WEList{at, bt})
    case 1n+p WEList{_, _}: False{}

def wire_parse_touch(m: Maybe<&2, List<&2, R.Field>>) -> U32:
  match m:
    case None{}: 0
    case Some{Nil{}}: 1
    case Some{Con{R.Field{n, _}, _}}: U32.add(n, 2)

def fuzz_wire_random(n: Nat, seed: U32, acc: U32) -> U32:
  match n:
    case 0n: acc
    case 1n+p:
      +s1 = rng(seed)
      +br = rand_bytes(U32.to_nat(U32.mod(s1, 96)), s1)
      fuzz_wire_random(p, br_seed(br), U32.xor(acc, wire_parse_touch(R.parse(br_bs(br)))))

def check_wire_adversarial() -> Result<&2, &2, String, Unit>:
  require(
    check_none_fields(R.parse([0]))
    && check_none_fields(R.parse([8, 128, 128, 128]))
    && check_none_fields(R.parse([8, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 1]))
    && check_none_fields(R.parse([14, 1, 2]))
    && check_none_fields(R.parse([15, 1, 2]))
    && check_none_fields(R.parse([10, 50, 1, 2, 3]))
    && check_none_fields(R.parse([12]))
    && check_none_fields(R.parse([11, 8, 1]))
    && check_none_fields(R.parse([13, 1, 2]))
    && check_none_fields(R.parse([9, 1, 2, 3]))
    && check_none_fields(R.parse([256])),
    "wire adversarial corpus failed")

type FieldRng is Data:
  FieldRng{f: R.Field, seed: U32}

def fr_f(r: FieldRng) -> R.Field:
  match r:
    case FieldRng{f, _}: f

def fr_seed(r: FieldRng) -> U32:
  match r:
    case FieldRng{_, s}: s

type FieldsRng is Data:
  FieldsRng{fs: List<&2, R.Field>, seed: U32}

def fsr_fs(r: FieldsRng) -> List<&2, R.Field>:
  match r:
    case FieldsRng{fs, _}: fs

def fsr_seed(r: FieldsRng) -> U32:
  match r:
    case FieldsRng{_, s}: s

def rand_wire_leaf(kind: U32, num: U32, seed: U32) -> FieldRng:
  match kind:
    case 0:
      +hi = rng(seed)
      +lo = rng(hi)
      FieldRng{R.Field{num, R.Var{hi, lo}}, lo}
    case 1:
      +hi = rng(seed)
      +lo = rng(hi)
      FieldRng{R.Field{num, R.W64{hi, lo}}, lo}
    case 2:
      +bl = rng(seed)
      +br = rand_bytes(U32.to_nat(U32.mod(bl, 24)), bl)
      FieldRng{R.Field{num, R.Blob{br_bs(br)}}, br_seed(br)}
    case _:
      +w = rng(seed)
      FieldRng{R.Field{num, R.W32{w}}, w}

def rand_wire_leaves(count: Nat, seed: U32, acc: List<&2, R.Field>) -> FieldsRng:
  match count:
    case 0n: FieldsRng{List.reverse(&2, R.Field, acc), seed}
    case 1n+p:
      +s1 = rng(seed)
      +s2 = rng(s1)
      +fr = rand_wire_leaf(U32.mod(s1, 4), U32.add(U32.mod(s2, 2000), 1), s2)
      rand_wire_leaves(p, fr_seed(fr), Con{fr_f(fr), acc})

def rand_wire_top_kind(kind: U32, num: U32, seed: U32) -> FieldRng:
  match kind:
    case 4:
      +fsr = rand_wire_leaves(3n, seed, Nil{})
      FieldRng{R.Field{num, R.Group{fsr_fs(fsr)}}, fsr_seed(fsr)}
    case other: rand_wire_leaf(other, num, seed)

def rand_wire_top(count: Nat, seed: U32, acc: List<&2, R.Field>) -> FieldsRng:
  match count:
    case 0n: FieldsRng{List.reverse(&2, R.Field, acc), seed}
    case 1n+p:
      +s1 = rng(seed)
      +s2 = rng(s1)
      +fr = rand_wire_top_kind(U32.mod(s1, 5), U32.add(U32.mod(s2, 2000), 1), s2)
      rand_wire_top(p, fr_seed(fr), Con{fr_f(fr), acc})

def check_wire_rt_parsed(fs: List<&2, R.Field>, m: Maybe<&2, List<&2, R.Field>>) -> Bool:
  match m:
    case None{}: False{}
    case Some{fs2}: wire_eq(64n, WEList{fs, fs2})

def check_wire_rt_rendered(fs: List<&2, R.Field>, m: Maybe<&2, List<&2, U32>>) -> Bool:
  match m:
    case None{}: False{}
    case Some{bs}: check_wire_rt_parsed(fs, R.parse(bs))

def check_wire_rt_one(+fs: List<&2, R.Field>) -> Bool:
  check_wire_rt_rendered(fs, R.render_checked(fs))

def fuzz_wire_roundtrip_go(n: Nat, seed: U32, ok: Bool) -> Result<&2, &2, String, Unit>:
  match n ok:
    case _ False{}: Fail{"wire property round-trip mismatch"}
    case 0n True{}: Done{Unit{}}
    case 1n+p True{}:
      +s1 = rng(seed)
      +fsr = rand_wire_top(U32.to_nat(U32.mod(s1, 8)), s1, Nil{})
      fuzz_wire_roundtrip_go(p, fsr_seed(fsr), check_wire_rt_one(fsr_fs(fsr)))

def fuzz_wire_roundtrip(n: Nat, seed: U32) -> Result<&2, &2, String, Unit>:
  fuzz_wire_roundtrip_go(n, seed, True{})

# ---------------------------------------------------------------------------
# 2. ProtoJSON fuzzing & property round-trips (json_runtime.bend)
# ---------------------------------------------------------------------------

def json_alphabet(idx: U32) -> Char:
  match idx:
    case 0: Chr{123}
    case 1: Chr{125}
    case 2: Chr{91}
    case 3: Chr{93}
    case 4: Chr{34}
    case 5: Chr{58}
    case 6: Chr{44}
    case 7: Chr{92}
    case 8: Chr{117}
    case 9: Chr{48}
    case 10: Chr{49}
    case 11: Chr{45}
    case 12: Chr{43}
    case 13: Chr{46}
    case 14: Chr{101}
    case 15: Chr{116}
    case 16: Chr{114}
    case 17: Chr{102}
    case 18: Chr{110}
    case 19: Chr{108}
    case 20: Chr{32}
    case 21: Chr{10}
    case 22: Chr{68}
    case 23: Chr{56}
    case _: Chr{97}

type StrRng is Data:
  StrRng{s: String, seed: U32}

def sr_s(r: StrRng) -> String:
  match r:
    case StrRng{s, _}: s

def sr_seed(r: StrRng) -> U32:
  match r:
    case StrRng{_, s}: s

def rand_json_str_go(n: Nat, seed: U32, acc: String) -> StrRng:
  match n:
    case 0n: StrRng{acc, seed}
    case 1n+p:
      +s1 = rng(seed)
      rand_json_str_go(p, s1, SCon{json_alphabet(U32.mod(s1, 25)), acc})

def json_touch(r: Result<&2, &2, String, J.Json>) -> U32:
  match r:
    case Fail{_}: 0
    case Done{J.JNull{}}: 1
    case Done{J.JBool{_}}: 2
    case Done{J.JNum{_}}: 3
    case Done{J.JStr{_}}: 4
    case Done{J.JArr{_}}: 5
    case Done{J.JObj{_}}: 6

def fuzz_json_random(n: Nat, seed: U32, acc: U32) -> U32:
  match n:
    case 0n: acc
    case 1n+p:
      +s1 = rng(seed)
      +sr = rand_json_str_go(U32.to_nat(U32.mod(s1, 72)), s1, "")
      fuzz_json_random(p, sr_seed(sr), U32.xor(acc, json_touch(J.parse(sr_s(sr)))))

def check_json_adv_syntax() -> Bool:
  deep = repeat_char(140n, Chr{91}, repeat_char(140n, Chr{93}, ""))
  check_fail_j(J.parse(""))
    && check_fail_j(J.parse("   "))
    && check_fail_j(J.parse("{"))
    && check_fail_j(J.parse("[1,2,]"))
    && check_fail_j(J.parse("{\"a\":1,}"))
    && check_fail_j(J.parse("01"))
    && check_fail_j(J.parse("-01"))
    && check_fail_j(J.parse(".5"))
    && check_fail_j(J.parse("1."))
    && check_fail_j(J.parse("1e"))
    && check_fail_j(J.parse("1e+"))
    && check_fail_j(J.parse("NaN"))
    && check_fail_j(J.parse("Infinity"))
    && check_fail_j(J.parse("true false"))
    && check_fail_j(J.parse(deep))

def check_json_adv_strings() -> Bool:
  check_fail_j(J.parse("\"\\uD800\""))
    && check_fail_j(J.parse("\"\\uDC00\""))
    && check_fail_j(J.parse("\"\\uD800\\u0041\""))
    && check_fail_j(J.parse("\"\\x41\""))
    && check_fail_j(J.parse("\"unterminated"))
    && check_fail_j(J.parse(SCon{Chr{34}, SCon{Chr{1}, SCon{Chr{34}, SNil{}}}}))

def check_json_adv_scalars() -> Bool:
  check_fail_u32(J.json_to_int32(J.JNum{"2147483648"}))
    && check_fail_u32(J.json_to_int32(J.JNum{"-2147483649"}))
    && check_fail_u32(J.json_to_int32(J.JNum{"1.5"}))
    && check_fail_u32(J.json_to_uint32(J.JNum{"-1"}))
    && check_fail_u32(J.json_to_uint32(J.JNum{"4294967296"}))
    && check_fail_w64(J.json_to_int64(J.JStr{"9223372036854775808"}))
    && check_fail_w64(J.json_to_int64(J.JStr{"-9223372036854775809"}))
    && check_fail_w64(J.json_to_uint64(J.JStr{"-1"}))
    && check_fail_w64(J.json_to_uint64(J.JStr{"18446744073709551616"}))
    && check_fail_f32(J.json_to_float(J.JNum{"1e39"}))
    && check_fail_w64(J.json_to_double(J.JNum{"1e309"}))
    && check_fail_bytes(J.json_to_bytes(J.JStr{"!!!not-base64!!!"}))
    && check_fail_bytes(J.json_to_bytes(J.JStr{"A"}))

def check_json_adv_wkts() -> Bool:
  check_fail_sn(J.parse_timestamp(J.JStr{"1970-01-01t00:00:00Z"}))
    && check_fail_sn(J.parse_timestamp(J.JStr{"1970-01-01T00:00:00z"}))
    && check_fail_sn(J.parse_timestamp(J.JStr{"0000-01-01T00:00:00Z"}))
    && check_fail_sn(J.parse_timestamp(J.JStr{"2024-02-30T00:00:00Z"}))
    && check_fail_sn(J.parse_duration(J.JStr{"1.5"}))
    && check_fail_sn(J.parse_duration(J.JStr{"315576000001s"}))
    && check_fail_strs(J.parse_field_mask(J.JStr{"foo_bar"}))
    && check_fail_strs(J.parse_field_mask(J.JStr{"foo..bar"}))
    && check_fail_strs(J.parse_field_mask(J.JStr{".foo"}))

def check_json_adversarial() -> Result<&2, &2, String, Unit>:
  do Result<&2, &2, String, Unit>:
    _ : Unit <- require(check_json_adv_syntax(), "JSON adversarial syntax failed")
    _ : Unit <- require(check_json_adv_strings(), "JSON adversarial strings failed")
    _ : Unit <- require(check_json_adv_scalars(), "JSON adversarial scalars failed")
    _ : Unit <- require(check_json_adv_wkts(), "JSON adversarial WKTs failed")
    return Unit{}

type JsonEq is Data:
  JEVal{a: J.Json, b: J.Json}
  JEArr{a: List<&2, J.Json>, b: List<&2, J.Json>}
  JEObj{a: List<&2, J.JEntry>, b: List<&2, J.JEntry>}

def json_eq(+fuel: Nat, task: JsonEq) -> Bool:
  match fuel task:
    case 0n _: False{}
    case 1n+p JEVal{J.JNull{}, J.JNull{}}: True{}
    case 1n+p JEVal{J.JBool{True{}}, J.JBool{True{}}}: True{}
    case 1n+p JEVal{J.JBool{False{}}, J.JBool{False{}}}: True{}
    case 1n+p JEVal{J.JNum{x}, J.JNum{y}}: String.eq(x, y)
    case 1n+p JEVal{J.JStr{x}, J.JStr{y}}: String.eq(x, y)
    case 1n+p JEVal{J.JArr{ax}, J.JArr{bx}}: json_eq(p, JEArr{ax, bx})
    case 1n+p JEVal{J.JObj{ax}, J.JObj{bx}}: json_eq(p, JEObj{ax, bx})
    case 1n+p JEVal{_, _}: False{}
    case 1n+p JEArr{Nil{}, Nil{}}: True{}
    case 1n+p JEArr{Con{ah, at}, Con{bh, bt}}:
      json_eq(p, JEVal{ah, bh}) && json_eq(p, JEArr{at, bt})
    case 1n+p JEArr{_, _}: False{}
    case 1n+p JEObj{Nil{}, Nil{}}: True{}
    case 1n+p JEObj{Con{J.JEntry{ak, av}, at}, Con{J.JEntry{bk, bv}, bt}}:
      String.eq(ak, bk) && json_eq(p, JEVal{av, bv}) && json_eq(p, JEObj{at, bt})
    case 1n+p JEObj{_, _}: False{}

def rand_safe_char(idx: U32) -> Char:
  match idx:
    case 0: Chr{97}
    case 1: Chr{66}
    case 2: Chr{55}
    case 3: Chr{34}
    case 4: Chr{92}
    case 5: Chr{10}
    case 6: Chr{9}
    case 7: Chr{1}
    case 8: Chr{233}
    case _: Chr{128512}

def rand_str_go(n: Nat, seed: U32, acc: String) -> StrRng:
  match n:
    case 0n: StrRng{acc, seed}
    case 1n+p:
      +s1 = rng(seed)
      rand_str_go(p, s1, SCon{rand_safe_char(U32.mod(s1, 10)), acc})

type JsonRng is Data:
  JsonRng{val: J.Json, seed: U32}

def jr_val(r: JsonRng) -> J.Json:
  match r:
    case JsonRng{v, _}: v

def jr_seed(r: JsonRng) -> U32:
  match r:
    case JsonRng{_, s}: s

type JsonArrRng is Data:
  JsonArrRng{xs: List<&2, J.Json>, seed: U32}

def jar_xs(r: JsonArrRng) -> List<&2, J.Json>:
  match r:
    case JsonArrRng{xs, _}: xs

def jar_seed(r: JsonArrRng) -> U32:
  match r:
    case JsonArrRng{_, s}: s

type JsonObjRng is Data:
  JsonObjRng{es: List<&2, J.JEntry>, seed: U32}

def jor_es(r: JsonObjRng) -> List<&2, J.JEntry>:
  match r:
    case JsonObjRng{es, _}: es

def jor_seed(r: JsonObjRng) -> U32:
  match r:
    case JsonObjRng{_, s}: s

def rand_json_leaf_kind(kind: U32, seed: U32) -> JsonRng:
  match kind:
    case 0: JsonRng{J.JNull{}, seed}
    case 1:
      +s1 = rng(seed)
      JsonRng{J.JBool{U32.is_zero(U32.and(s1, 1))}, s1}
    case 2:
      +s1 = rng(seed)
      JsonRng{J.int32_to_json(s1), s1}
    case _:
      +s1 = rng(seed)
      +sr = rand_str_go(U32.to_nat(U32.mod(s1, 12)), s1, "")
      JsonRng{J.JStr{sr_s(sr)}, sr_seed(sr)}

def rand_json_leaf(seed: U32) -> JsonRng:
  +s1 = rng(seed)
  rand_json_leaf_kind(U32.mod(s1, 4), s1)

def rand_arr_l1(cnt: Nat, seed: U32, acc: List<&2, J.Json>) -> JsonArrRng:
  match cnt:
    case 0n: JsonArrRng{List.reverse(&2, J.Json, acc), seed}
    case 1n+p:
      +jr = rand_json_leaf(seed)
      rand_arr_l1(p, jr_seed(jr), Con{jr_val(jr), acc})

def rand_obj_l1(cnt: Nat, seed: U32, acc: List<&2, J.JEntry>) -> JsonObjRng:
  match cnt:
    case 0n: JsonObjRng{List.reverse(&2, J.JEntry, acc), seed}
    case 1n+p:
      +s1 = rng(seed)
      +sr = rand_str_go(U32.to_nat(U32.mod(s1, 8)), s1, "")
      +jr = rand_json_leaf(sr_seed(sr))
      rand_obj_l1(p, jr_seed(jr), Con{J.JEntry{sr_s(sr), jr_val(jr)}, acc})

def rand_json_l1_kind(k: U32, seed: U32) -> JsonRng:
  match k:
    case 4:
      +s1 = rng(seed)
      +ar = rand_arr_l1(U32.to_nat(U32.mod(s1, 5)), s1, Nil{})
      JsonRng{J.JArr{jar_xs(ar)}, jar_seed(ar)}
    case 5:
      +s1 = rng(seed)
      +or1 = rand_obj_l1(U32.to_nat(U32.mod(s1, 5)), s1, Nil{})
      JsonRng{J.JObj{jor_es(or1)}, jor_seed(or1)}
    case other: rand_json_leaf_kind(other, seed)

def rand_json_l1(seed: U32) -> JsonRng:
  +s1 = rng(seed)
  rand_json_l1_kind(U32.mod(s1, 6), s1)

def rand_obj_l2(cnt: Nat, seed: U32, acc: List<&2, J.JEntry>) -> JsonObjRng:
  match cnt:
    case 0n: JsonObjRng{List.reverse(&2, J.JEntry, acc), seed}
    case 1n+p:
      +s1 = rng(seed)
      +sr = rand_str_go(U32.to_nat(U32.mod(s1, 8)), s1, "")
      +jr = rand_json_l1(sr_seed(sr))
      rand_obj_l2(p, jr_seed(jr), Con{J.JEntry{sr_s(sr), jr_val(jr)}, acc})

def check_json_tree_parsed(v: J.Json, r: Result<&2, &2, String, J.Json>) -> Bool:
  match r:
    case Fail{_}: False{}
    case Done{v2}: json_eq(64n, JEVal{v, v2})

def check_json_tree_rt(+v: J.Json) -> Bool:
  check_json_tree_parsed(v, J.parse(J.stringify(v)))

def fuzz_json_trees_go(n: Nat, seed: U32, ok: Bool) -> Result<&2, &2, String, Unit>:
  match n ok:
    case _ False{}: Fail{"JSON stringify/parse tree round-trip mismatch"}
    case 0n True{}: Done{Unit{}}
    case 1n+p True{}:
      +s1 = rng(seed)
      +or1 = rand_obj_l2(U32.to_nat(U32.mod(s1, 5)), s1, Nil{})
      fuzz_json_trees_go(p, jor_seed(or1), check_json_tree_rt(J.JObj{jor_es(or1)}))

def fuzz_json_trees(n: Nat, seed: U32) -> Result<&2, &2, String, Unit>:
  fuzz_json_trees_go(n, seed, True{})

# Scalar & WKT property round-trips
def check_u32_rt_res(x: U32, r: Result<&2, &2, String, U32>) -> Bool:
  match r:
    case Done{y}: U32.is_eq(x, y)
    case Fail{_}: False{}

def check_int32_rt(+x: U32) -> Bool:
  check_u32_rt_res(x, J.json_to_int32(J.int32_to_json(x)))

def check_uint32_rt(+x: U32) -> Bool:
  check_u32_rt_res(x, J.json_to_uint32(J.uint32_to_json(x)))

def check_w64_rt_res(x: R.Word64, r: Result<&2, &2, String, R.Word64>) -> Bool:
  match r:
    case Done{y}: w64_eq(x, y)
    case Fail{_}: False{}

def check_int64_rt(+x: R.Word64) -> Bool:
  check_w64_rt_res(x, J.json_to_int64(J.int64_to_json(x)))

def check_uint64_rt(+x: R.Word64) -> Bool:
  check_w64_rt_res(x, J.json_to_uint64(J.uint64_to_json(x)))

def is_f64_nan(w: R.Word64) -> Bool:
  match w:
    case R.Word64{+hi, lo}:
      exp = U32.and(U32.shrn(hi, 20n), 2047)
      frac_hi = U32.and(hi, 1048575)
      U32.is_eq(exp, 2047) && Bool.not(U32.is_zero(frac_hi) && U32.is_zero(lo))

def check_double_cmp(nan: Bool, w: R.Word64, w2: R.Word64) -> Bool:
  match nan:
    case True{}: is_f64_nan(w2)
    case False{}: w64_eq(w, w2)

def check_double_res(+w: R.Word64, r: Result<&2, &2, String, R.Word64>) -> Bool:
  match r:
    case Fail{_}: False{}
    case Done{w2}: check_double_cmp(is_f64_nan(w), w, w2)

def check_double_rt(+w: R.Word64) -> Bool:
  check_double_res(w, J.json_to_double(J.double_to_json(w)))

def is_f32_nan(+bits: U32) -> Bool:
  exp = U32.and(U32.shrn(bits, 23n), 255)
  frac = U32.and(bits, 8388607)
  U32.is_eq(exp, 255) && Bool.not(U32.is_zero(frac))

def check_float_cmp(nan: Bool, bits: U32, b2: U32) -> Bool:
  match nan:
    case True{}: is_f32_nan(b2)
    case False{}: U32.is_eq(bits, b2)

def check_float_res(+bits: U32, r: Result<&2, &2, String, F32>) -> Bool:
  match r:
    case Fail{_}: False{}
    case Done{f2}: check_float_cmp(is_f32_nan(bits), bits, F32.bits(f2))

def check_float_of(bits: U32, mf: Maybe<&2, F32>) -> Bool:
  match mf:
    case None{}: False{}
    case Some{f}: check_float_res(bits, J.json_to_float(J.float_to_json(f)))

def check_float_rt(+bits: U32) -> Bool:
  check_float_of(bits, R.get_float(R.W32{bits}))

def check_bytes_res(bs: List<&2, U32>, r: Result<&2, &2, String, List<&2, U32>>) -> Bool:
  match r:
    case Done{bs2}: u32_list_eq(bs, bs2)
    case Fail{_}: False{}

def check_bytes_rt(+bs: List<&2, U32>) -> Bool:
  check_bytes_res(bs, J.json_to_bytes(J.bytes_to_json(bs)))

def check_sn_res(sec: R.Word64, nanos: U32, r: Result<&2, &2, String, J.SecNanos>) -> Bool:
  match r:
    case Fail{_}: False{}
    case Done{J.SecNanos{sec2, n2}}: w64_eq(sec, sec2) && U32.is_eq(nanos, n2)

def check_ts_rt(+sec: R.Word64, +nanos: U32) -> Bool:
  check_sn_res(sec, nanos, J.parse_timestamp(J.format_timestamp(sec, nanos)))

def check_dur_rt(+sec: R.Word64, +nanos: U32) -> Bool:
  check_sn_res(sec, nanos, J.parse_duration(J.format_duration(sec, nanos)))

def check_mask_parsed(ps: List<&2, String>, r: Result<&2, &2, String, List<&2, String>>) -> Bool:
  match r:
    case Fail{_}: False{}
    case Done{ps2}: str_list_eq(ps, ps2)

def check_mask_rt(+ps: List<&2, String>) -> Bool:
  check_mask_parsed(ps, J.parse_field_mask(J.format_field_mask(ps)))

def mk_ts_sec(neg: Bool, a: U32) -> R.Word64:
  match neg:
    case True{}: R.Word64{4294967295, U32.sub(4294967295, U32.mod(a, 2000000000))}
    case False{}: R.Word64{0, U32.mod(a, 4000000000)}

def mk_dur_sec(neg: Bool, a: U32) -> R.Word64:
  match neg:
    case True{}: R.Word64{4294967295, U32.sub(0, U32.add(U32.mod(a, 1000000000), 1))}
    case False{}: R.Word64{0, U32.mod(a, 1000000000)}

def mk_dur_nanos(neg: Bool, b: U32) -> U32:
  match neg:
    case True{}: U32.sub(0, U32.mod(b, 1000000000))
    case False{}: U32.mod(b, 1000000000)

def fuzz_json_scalars_go(n: Nat, seed: U32, ok: Bool) -> Result<&2, &2, String, Unit>:
  match n ok:
    case _ False{}: Fail{"ProtoJSON scalar/WKT property round-trip mismatch"}
    case 0n True{}: Done{Unit{}}
    case 1n+p True{}:
      +a = rng(seed)
      +b = rng(a)
      +c = rng(b)
      +br = rand_bytes(U32.to_nat(U32.mod(c, 48)), c)
      +w : R.Word64 = R.Word64{a, b}
      +dneg = U32.is_zero(U32.and(c, 2))
      next_ok = check_int32_rt(a)
        && check_uint32_rt(b)
        && check_int64_rt(w)
        && check_uint64_rt(w)
        && check_double_rt(w)
        && check_float_rt(a)
        && check_bytes_rt(br_bs(br))
        && check_ts_rt(mk_ts_sec(U32.is_zero(U32.and(c, 1)), a), U32.mod(b, 1000000000))
        && check_dur_rt(mk_dur_sec(dneg, a), mk_dur_nanos(dneg, b))
      fuzz_json_scalars_go(p, br_seed(br), next_ok)

def fuzz_json_scalars(n: Nat, seed: U32) -> Result<&2, &2, String, Unit>:
  fuzz_json_scalars_go(n, seed, True{})

def check_json_bnd_ints() -> Bool:
  check_int32_rt(0)
    && check_int32_rt(2147483647)
    && check_int32_rt(2147483648)
    && check_int32_rt(4294967295)
    && check_uint32_rt(0)
    && check_uint32_rt(4294967295)
    && check_int64_rt(R.Word64{0, 0})
    && check_int64_rt(R.Word64{2147483647, 4294967295})
    && check_int64_rt(R.Word64{2147483648, 0})
    && check_int64_rt(R.Word64{4294967295, 4294967295})
    && check_uint64_rt(R.Word64{0, 0})
    && check_uint64_rt(R.Word64{4294967295, 4294967295})

def check_json_bnd_floats() -> Bool:
  check_double_rt(R.Word64{0, 0})
    && check_double_rt(R.Word64{2147483648, 0})
    && check_double_rt(R.Word64{0, 1})
    && check_double_rt(R.Word64{2146435071, 4294967295})
    && check_double_rt(R.Word64{2146435072, 0})
    && check_double_rt(R.Word64{4293918720, 0})
    && check_double_rt(R.Word64{2146959360, 0})
    && check_float_rt(0)
    && check_float_rt(2147483648)
    && check_float_rt(1)
    && check_float_rt(2139095039)
    && check_float_rt(2139095040)
    && check_float_rt(4286578688)
    && check_float_rt(2143289344)

def check_json_bnd_wkts() -> Bool:
  check_ts_rt(R.Word64{0, 0}, 0)
    && check_ts_rt(R.Word64{4294967281, 2288912640}, 0)
    && check_ts_rt(R.Word64{58, 4294197631}, 999999999)
    && check_dur_rt(R.Word64{0, 0}, 0)
    && check_dur_rt(R.Word64{73, 2043387392}, 999999999)
    && check_mask_rt(["foo_bar.baz_qux", "a_b_c", "x"])

def check_json_boundaries() -> Result<&2, &2, String, Unit>:
  do Result<&2, &2, String, Unit>:
    _ : Unit <- require(check_json_bnd_ints(), "ProtoJSON boundary ints failed")
    _ : Unit <- require(check_json_bnd_floats(), "ProtoJSON boundary floats failed")
    _ : Unit <- require(check_json_bnd_wkts(), "ProtoJSON boundary WKTs failed")
    return Unit{}

# ---------------------------------------------------------------------------
# 3. HPACK fuzzing & round-trip property tests (hpack.bend)
# ---------------------------------------------------------------------------

def hp_touch(r: Result<&2, &2, String, Hp.HBlock>) -> U32:
  match r:
    case Fail{_}: 0
    case Done{Hp.HBlock{_, Nil{}}}: 1
    case Done{Hp.HBlock{_, Con{_, _}}}: 2

def fuzz_hpack_random(n: Nat, seed: U32, acc: U32) -> U32:
  match n:
    case 0n: acc
    case 1n+p:
      +s1 = rng(seed)
      +br = rand_bytes(U32.to_nat(U32.mod(s1, 64)), s1)
      fuzz_hpack_random(p, br_seed(br), U32.xor(acc, hp_touch(Hp.Hp.decode(Hp.Hp.dec_new(4096, 65536), br_bs(br)))))

def check_hpack_adversarial() -> Result<&2, &2, String, Unit>:
  +d = Hp.Hp.dec_new(4096, 65536)
  require(
    check_fail_hp(Hp.Hp.decode(d, [128]))
    && check_fail_hp(Hp.Hp.decode(d, [255, 128, 128, 128, 128, 128, 1]))
    && check_fail_hp(Hp.Hp.decode(d, [255, 129]))
    && check_fail_hp(Hp.Hp.decode(d, [64, 5, 97, 98]))
    && check_fail_hp(Hp.Hp.decode(d, [63, 255, 127]))
    && check_fail_hp(Hp.Hp.decode(d, [130, 32]))
    && check_fail_hp(Hp.Hp.decode(d, [64, 1, 97, 130, 255, 255]))
    && check_fail_hp(Hp.Hp.decode(Hp.Hp.dec_new(4096, 40), [130, 130])),
    "HPACK adversarial corpus failed")

def hdr_list_eq(a: List<&2, Hp.Header>, b: List<&2, Hp.Header>) -> Bool:
  match a b:
    case Nil{} Nil{}: True{}
    case Con{Hp.Header{an, av}, at} Con{Hp.Header{bn, bv}, bt}:
      String.eq(an, bn) && String.eq(av, bv) && hdr_list_eq(at, bt)
    case _ _: False{}

def rand_hdr_name(idx: U32) -> String:
  match idx:
    case 0: ":method"
    case 1: ":path"
    case 2: ":authority"
    case 3: "content-type"
    case 4: "x-client-id"
    case 5: "x-trace-bin"
    case 6: "grpc-encoding"
    case _: "x-custom-" ++ U32.show(idx)

def rand_hdr_val(idx: U32) -> String:
  match idx:
    case 0: "POST"
    case 1: "/demo.Echo/Say"
    case 2: "application/grpc"
    case 3: "gzip"
    case 4: ""
    case 5: "AQID/w=="
    case _: "val-" ++ U32.show(idx)

type HdrsRng is Data:
  HdrsRng{hs: List<&2, Hp.Header>, seed: U32}

def hr_hs(r: HdrsRng) -> List<&2, Hp.Header>:
  match r:
    case HdrsRng{hs, _}: hs

def hr_seed(r: HdrsRng) -> U32:
  match r:
    case HdrsRng{_, s}: s

def rand_hdrs_go(cnt: Nat, seed: U32, acc: List<&2, Hp.Header>) -> HdrsRng:
  match cnt:
    case 0n: HdrsRng{List.reverse(&2, Hp.Header, acc), seed}
    case 1n+p:
      +s1 = rng(seed)
      +s2 = rng(s1)
      +h : Hp.Header = Hp.Header{rand_hdr_name(U32.mod(s1, 16)), rand_hdr_val(U32.mod(s2, 24))}
      rand_hdrs_go(p, s2, Con{h, acc})

type HpStepRes is Data:
  HpStepOk{enc: Hp.HEnc, dec: Hp.HDec}
  HpStepBad{msg: String}

def hp_step_cmp(ok: Bool, enc2: Hp.HEnc, dec2: Hp.HDec) -> HpStepRes:
  match ok:
    case True{}: HpStepOk{enc2, dec2}
    case False{}: HpStepBad{"HPACK round-trip header mismatch"}

def hp_step_dec(enc2: Hp.HEnc, hs: List<&2, Hp.Header>, r: Result<&2, &2, String, Hp.HBlock>) -> HpStepRes:
  match r:
    case Fail{e}: HpStepBad{"HPACK round-trip decode failed: " ++ e}
    case Done{Hp.HBlock{dec2, hs2}}: hp_step_cmp(hdr_list_eq(hs, hs2), enc2, dec2)

def hp_step_enc(dec: Hp.HDec, hs: List<&2, Hp.Header>, eb: Hp.HEBlock) -> HpStepRes:
  match eb:
    case Hp.HEBlock{enc2, bs}: hp_step_dec(enc2, hs, Hp.Hp.decode(dec, bs))

def hp_step_one(enc: Hp.HEnc, dec: Hp.HDec, +hs: List<&2, Hp.Header>) -> HpStepRes:
  hp_step_enc(dec, hs, Hp.Hp.encode(enc, hs))

def fuzz_hpack_rt_state(n: Nat, seed: U32, st: HpStepRes) -> Result<&2, &2, String, Unit>:
  match n st:
    case _ HpStepBad{msg}: Fail{msg}
    case 0n HpStepOk{_, _}: Done{Unit{}}
    case 1n+p HpStepOk{enc, dec}:
      +s1 = rng(seed)
      +hr = rand_hdrs_go(U32.to_nat(U32.add(U32.mod(s1, 10), 1)), s1, Nil{})
      fuzz_hpack_rt_state(p, hr_seed(hr), hp_step_one(enc, dec, hr_hs(hr)))

def fuzz_hpack_rt(n: Nat, seed: U32, enc: Hp.HEnc, dec: Hp.HDec) -> Result<&2, &2, String, Unit>:
  fuzz_hpack_rt_state(n, seed, HpStepOk{enc, dec})

# ---------------------------------------------------------------------------
# 4. HTTP/2 frame & state machine fuzzing & round-trips (h2_wire.bend)
# ---------------------------------------------------------------------------

def ffed_touch(f: Wire.FFed) -> U32:
  match f:
    case Wire.FFed{Wire.FBad{code, _}, _}: U32.add(code, 100)
    case Wire.FFed{_, Nil{}}: 1
    case Wire.FFed{_, Con{Wire.Frame{ty, _, _, _}, _}}: U32.add(ty, 2)

def h2_touch_parts(over: Bool, evs: List<&2, Wire.H2Ev>) -> U32:
  match over evs:
    case True{} Nil{}: 10
    case True{} Con{_, _}: 11
    case False{} Nil{}: 1
    case False{} Con{_, _}: 2

def h2_touch_take(t: Wire.H2Take) -> U32:
  match t:
    case Wire.H2Take{c2, _, evs}: h2_touch_parts(Wire.H2.over(c2), evs)

def h2_touch(c: Wire.H2) -> U32:
  h2_touch_take(Wire.H2.take(c))

def fuzz_h2_random(n: Nat, seed: U32, acc: U32) -> U32:
  match n:
    case 0n: acc
    case 1n+p:
      +s1 = rng(seed)
      +br = rand_bytes(U32.to_nat(U32.mod(s1, 96)), s1)
      +bs = br_bs(br)
      t1 = ffed_touch(Wire.H2.read(Wire.H2.rd_new(False{}), bs, 16384))
      t2 = h2_touch(Wire.H2.feed(Wire.H2.new(Wire.H2.cfg(True{})), Wire.H2.append_bytes(Wire.H2.preface(), bs)))
      t3 = h2_touch(Wire.H2.feed(Wire.H2.new(Wire.H2.cfg(False{})), bs))
      fuzz_h2_random(p, br_seed(br), U32.xor(acc, U32.xor(t1, U32.xor(t2, t3))))

def is_fbad(f: Wire.FFed) -> Bool:
  match f:
    case Wire.FFed{Wire.FBad{_, _}, _}: True{}
    case _: False{}

def h2_srv_dies(bs: List<&2, U32>) -> Bool:
  Wire.H2.over(Wire.H2.feed(Wire.H2.new(Wire.H2.cfg(True{})), bs))

def h2_srv_pre_dies(frame_bs: List<&2, U32>) -> Bool:
  h2_srv_dies(Wire.H2.append_bytes(Wire.H2.preface(), frame_bs))

def h2_cli_dies(bs: List<&2, U32>) -> Bool:
  Wire.H2.over(Wire.H2.feed(Wire.H2.new(Wire.H2.cfg(False{})), bs))

def check_h2_adv_rd() -> Bool:
  is_fbad(Wire.H2.read(Wire.H2.rd_new(True{}), [1, 2, 3, 4], 16384))
    && is_fbad(Wire.H2.read(Wire.H2.rd_new(False{}), [0, 64, 1, 0, 0, 0, 0, 0, 1], 16384))

def check_h2_adv_srv() -> Bool:
  h2_srv_dies([0, 0, 0, 0])
    && h2_srv_pre_dies(Wire.H2.frame(0, 0, 0, [1]))
    && h2_srv_pre_dies(Wire.H2.frame(1, 4, 0, [130]))

def check_h2_adv_cli() -> Bool:
  h2_cli_dies(Wire.H2.frame(6, 0, 0, [1, 2, 3]))
    && h2_cli_dies(Wire.H2.frame(7, 0, 0, [1, 2, 3]))
    && h2_cli_dies(Wire.H2.frame(8, 0, 0, [0, 0, 0, 0]))
    && h2_cli_dies(Wire.H2.frame(5, 0, 1, [0, 0, 0, 2]))
    && h2_cli_dies(Wire.H2.frame(9, 4, 1, [130]))

def check_h2_adversarial() -> Result<&2, &2, String, Unit>:
  require(
    check_h2_adv_rd() && check_h2_adv_srv() && check_h2_adv_cli(),
    "HTTP/2 adversarial corpus failed")

def ff_rd(f: Wire.FFed) -> Wire.FRd:
  match f:
    case Wire.FFed{r, _}: r

def ff_frames(f: Wire.FFed) -> List<&2, Wire.Frame>:
  match f:
    case Wire.FFed{_, fs}: fs

def read_byte_by_byte(bs: List<&2, U32>, rd: Wire.FRd, +max: U32, acc: List<&2, Wire.Frame>) -> Wire.FFed:
  match bs:
    case Nil{}: Wire.FFed{rd, List.reverse(&2, Wire.Frame, acc)}
    case Con{b, t}:
      +fed = Wire.H2.read(rd, [b], max)
      read_byte_by_byte(t, ff_rd(fed), max, List.reverse.go(&2, Wire.Frame, ff_frames(fed), acc))

def check_frame_eq(f: Wire.Frame, ty: U32, flags: U32, sid: U32, payload: List<&2, U32>) -> Bool:
  match f:
    case Wire.Frame{t2, fl2, s2, p2}:
      U32.is_eq(ty, t2) && U32.is_eq(flags, fl2) && U32.is_eq(sid, s2) && u32_list_eq(payload, p2)

def check_h2_rt_fed(ty: U32, flags: U32, sid: U32, payload: List<&2, U32>, fed: Wire.FFed) -> Bool:
  match fed:
    case Wire.FFed{_, [f]}: check_frame_eq(f, ty, flags, sid, payload)
    case _: False{}

def check_h2_rt_one(+ty: U32, +flags: U32, +sid: U32, +payload: List<&2, U32>) -> Bool:
  raw = Wire.H2.frame(ty, flags, sid, payload)
  check_h2_rt_fed(ty, flags, sid, payload, read_byte_by_byte(raw, Wire.H2.rd_new(False{}), 16384, Nil{}))

def fuzz_h2_frames_rt_go(n: Nat, seed: U32, ok: Bool) -> Result<&2, &2, String, Unit>:
  match n ok:
    case _ False{}: Fail{"HTTP/2 frame round-trip mismatch"}
    case 0n True{}: Done{Unit{}}
    case 1n+p True{}:
      +s1 = rng(seed)
      +s2 = rng(s1)
      +s3 = rng(s2)
      +s4 = rng(s3)
      +br = rand_bytes(U32.to_nat(U32.mod(s4, 64)), s4)
      next_ok = check_h2_rt_one(U32.mod(s1, 10), U32.and(s2, 255), U32.and(s3, 2147483647), br_bs(br))
      fuzz_h2_frames_rt_go(p, br_seed(br), next_ok)

def fuzz_h2_frames_rt(n: Nat, seed: U32) -> Result<&2, &2, String, Unit>:
  fuzz_h2_frames_rt_go(n, seed, True{})

# ---------------------------------------------------------------------------
# Runner
# ---------------------------------------------------------------------------

def run_all() -> Result<&2, &2, String, U32>:
  s1 = fuzz_wire_random(U32.to_nat(400), 314159265, 0)
  s2 = fuzz_json_random(U32.to_nat(400), 271828182, s1)
  s3 = fuzz_hpack_random(U32.to_nat(400), 161803398, s2)
  s4 = fuzz_h2_random(U32.to_nat(400), 141421356, s3)
  do Result<&2, &2, String, U32>:
    _ : Unit <- check_wire_adversarial()
    _ : Unit <- fuzz_wire_roundtrip(U32.to_nat(200), 101010101)
    _ : Unit <- check_json_adversarial()
    _ : Unit <- check_json_boundaries()
    _ : Unit <- fuzz_json_trees(U32.to_nat(150), 202020202)
    _ : Unit <- fuzz_json_scalars(U32.to_nat(200), 303030303)
    _ : Unit <- check_hpack_adversarial()
    _ : Unit <- fuzz_hpack_rt(U32.to_nat(120), 404040404, Hp.Hp.enc_new(4096, True{}), Hp.Hp.dec_new(4096, 65536))
    _ : Unit <- fuzz_hpack_rt(U32.to_nat(80), 505050505, Hp.Hp.enc_new(256, False{}), Hp.Hp.dec_new(256, 65536))
    _ : Unit <- check_h2_adversarial()
    _ : Unit <- fuzz_h2_frames_rt(U32.to_nat(150), 606060606)
    return s4

def report(r: Result<&2, &2, String, U32>) -> IO(Unit):
  match r:
    case Done{sink}:
      do IO<Unit>:
        IO.print("Wirequill fuzz & property suite passed (checksum=" ++ U32.show(sink) ++ ").")
        IO.exit(0)
    case Fail{msg}:
      do IO<Unit>:
        IO.print("FUZZ FAILED: " ++ msg)
        IO.exit(1)

def main() -> IO(Unit):
  report(run_all())
