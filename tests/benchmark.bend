# Lightweight throughput benchmark for Wirequill's pure codecs and framing:
# protobuf wire (runtime.bend), ProtoJSON (json_runtime.bend), HPACK (hpack.bend),
# and HTTP/2 framing (h2_wire.bend).
import Base
import ../runtime.bend as R
import ../json_runtime.bend as J
import ../hpack.bend as Hp
import ../h2_wire.bend as Wire

# ---------------------------------------------------------------------------
# Sample payloads
# ---------------------------------------------------------------------------

def sample_wire_fields() -> List<&2, R.Field>:
  [ R.Field{1, R.Var{0, 42}},
    R.Field{2, R.Var{2095475712, 0}},
    R.Field{3, R.Blob{[119, 105, 114, 101, 113, 117, 105, 108, 108, 45, 118, 49, 46, 48, 46, 48]}},
    R.Field{4, R.W32{3735928559}},
    R.Field{5, R.W64{1074340347, 1413754136}},
    R.Field{6, R.Blob{[0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15]}} ]

def sample_json_obj() -> J.Json:
  J.JObj{[
    J.JEntry{"id", J.JStr{"9000000000000000000"}},
    J.JEntry{"name", J.JStr{"wirequill-v1.0.0 \"canonical\""}},
    J.JEntry{"active", J.JBool{True{}}},
    J.JEntry{"score", J.JNum{"3.141592653589793"}},
    J.JEntry{"tags", J.JArr{[J.JStr{"proto3"}, J.JStr{"grpc"}, J.JStr{"h2s"}, J.JStr{"json"}]}},
    J.JEntry{"meta", J.JObj{[
      J.JEntry{"ts", J.JStr{"2023-11-14T22:13:20.123456Z"}},
      J.JEntry{"dur", J.JStr{"1.500s"}},
      J.JEntry{"empty", J.JNull{}}
    ]}}
  ]}

def sample_bytes() -> List<&2, U32>:
  [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
   16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31]

def sample_headers() -> List<&2, Hp.Header>:
  [ Hp.Header{":method", "POST"},
    Hp.Header{":scheme", "https"},
    Hp.Header{":path", "/demo.Echo/Say"},
    Hp.Header{":authority", "api.example.com:443"},
    Hp.Header{"content-type", "application/grpc"},
    Hp.Header{"te", "trailers"},
    Hp.Header{"grpc-encoding", "gzip"},
    Hp.Header{"grpc-accept-encoding", "identity,gzip"},
    Hp.Header{"x-client-id", "bench-client-1"} ]

def repeat_bytes(n: Nat, +bs: List<&2, U32>, acc: List<&2, U32>) -> List<&2, U32>:
  match n:
    case 0n: acc
    case 1n+p: repeat_bytes(p, bs, Wire.H2.append_bytes(bs, acc))

# ---------------------------------------------------------------------------
# Benchmark loops
# ---------------------------------------------------------------------------

def wire_len_opt(m: Maybe<&2, List<&2, R.Field>>) -> U32:
  match m:
    case None{}: 0
    case Some{Nil{}}: 1
    case Some{Con{R.Field{n, _}, _}}: n

def wire_dec_opt(m: Maybe<&2, List<&2, U32>>) -> U32:
  match m:
    case None{}: 0
    case Some{bs}: wire_len_opt(R.parse(bs))

def bench_wire_go(n: Nat, +fs: List<&2, R.Field>, acc: U32) -> U32:
  match n:
    case 0n: acc
    case 1n+p: bench_wire_go(p, fs, U32.add(acc, wire_dec_opt(R.render_checked(fs))))

def json_tag(r: Result<&2, &2, String, J.Json>) -> U32:
  match r:
    case Fail{_}: 0
    case Done{J.JObj{Con{_, _}}}: 1
    case Done{_}: 2

def bench_json_tree_go(n: Nat, +v: J.Json, acc: U32) -> U32:
  match n:
    case 0n: acc
    case 1n+p: bench_json_tree_go(p, v, U32.add(acc, json_tag(J.parse(J.stringify(v)))))

def w64_tag(r: Result<&2, &2, String, R.Word64>) -> U32:
  match r:
    case Fail{_}: 0
    case Done{R.Word64{h, l}}: U32.xor(h, l)

def sn_tag(r: Result<&2, &2, String, J.SecNanos>) -> U32:
  match r:
    case Fail{_}: 0
    case Done{J.SecNanos{_, n}}: n

def bytes_tag(r: Result<&2, &2, String, List<&2, U32>>) -> U32:
  match r:
    case Fail{_}: 0
    case Done{Nil{}}: 1
    case Done{Con{b, _}}: U32.add(b, 2)

def bench_json_scalars_go(n: Nat, +dbl: R.Word64, +ts_sec: R.Word64, +bs: List<&2, U32>, acc: U32) -> U32:
  match n:
    case 0n: acc
    case 1n+p:
      t1 = w64_tag(J.json_to_double(J.double_to_json(dbl)))
      t2 = sn_tag(J.parse_timestamp(J.format_timestamp(ts_sec, 123456000)))
      t3 = bytes_tag(J.json_to_bytes(J.bytes_to_json(bs)))
      bench_json_scalars_go(p, dbl, ts_sec, bs, U32.xor(acc, U32.xor(t1, U32.xor(t2, t3))))

type HpBench is Data:
  HpBench{enc: Hp.HEnc, dec: Hp.HDec, acc: U32}

def hp_bench_dec(enc2: Hp.HEnc, dec_old: Hp.HDec, acc: U32, r: Result<&2, &2, String, Hp.HBlock>) -> HpBench:
  match r:
    case Fail{_}: HpBench{enc2, dec_old, acc}
    case Done{Hp.HBlock{dec2, Nil{}}}: HpBench{enc2, dec2, U32.add(acc, 1)}
    case Done{Hp.HBlock{dec2, Con{_, _}}}: HpBench{enc2, dec2, U32.add(acc, 2)}

def hp_bench_enc(+dec: Hp.HDec, acc: U32, eb: Hp.HEBlock) -> HpBench:
  match eb:
    case Hp.HEBlock{enc2, bs}: hp_bench_dec(enc2, dec, acc, Hp.Hp.decode(dec, bs))

def hp_bench_step(st: HpBench, hs: List<&2, Hp.Header>) -> HpBench:
  match st:
    case HpBench{enc, +dec, acc}: hp_bench_enc(dec, acc, Hp.Hp.encode(enc, hs))

def bench_hpack_go(n: Nat, +hs: List<&2, Hp.Header>, st: HpBench) -> U32:
  match n:
    case 0n:
      match st:
        case HpBench{_, _, acc}: acc
    case 1n+p: bench_hpack_go(p, hs, hp_bench_step(st, hs))

def h2_fed_tag(fed: Wire.FFed) -> U32:
  match fed:
    case Wire.FFed{_, Con{Wire.Frame{ty, _, sid, _}, _}}: U32.add(ty, sid)
    case _: 0

def bench_h2_go(n: Nat, +payload: List<&2, U32>, acc: U32) -> U32:
  match n:
    case 0n: acc
    case 1n+p:
      raw = Wire.H2.frame(0, 1, 3, payload)
      t = h2_fed_tag(Wire.H2.read(Wire.H2.rd_new(False{}), raw, 16384))
      bench_h2_go(p, payload, U32.add(acc, t))

# ---------------------------------------------------------------------------
# Timing & reporting
# ---------------------------------------------------------------------------

def nonzero_ms_go(z: Bool, ms: U32) -> U32:
  match z:
    case True{}: 1
    case False{}: ms

def nonzero_ms(+ms: U32) -> U32:
  nonzero_ms_go(U32.is_zero(ms), ms)

def show_rate(+iters: U32, +ms: U32) -> String:
  +d = nonzero_ms(ms)
  ops = U32.div(U32.mul(iters, 1000), d)
  U32.show(iters) ++ " ops in " ++ U32.show(ms) ++ " ms (~" ++ U32.show(ops) ++ " ops/s)"

def finish_bench(label: String, +iters: U32, t0: Nat, sink: U32, forced: Bool) -> IO(Unit):
  match forced:
    case _:
      do IO<Unit>:
        t1 : Nat <- IO.now()
        elapsed : U32 = U32.from_nat(Nat.sub(t1, t0))
        IO.print(label ++ ": " ++ show_rate(iters, elapsed) ++ " [sink=" ++ U32.show(sink) ++ "]")

def run_bench_after(label: String, +iters: U32, t0: Nat, +sink: U32) -> IO(Unit):
  finish_bench(label, iters, t0, sink, U32.is_zero(sink))

def run_bench(label: String, +iters: U32, run: Unit -> U32) -> IO(Unit):
  do IO<Unit>:
    t0 : Nat <- IO.now()
    run_bench_after(label, iters, t0, run(Unit{}))

def main() -> IO(Unit):
  +wire_fs = sample_wire_fields()
  +jobj = sample_json_obj()
  +dbl : R.Word64 = R.Word64{1074340347, 1413754136}
  +ts_sec : R.Word64 = R.Word64{0, 1700000000}
  +bs = sample_bytes()
  +hdrs = sample_headers()
  +h2_pay = repeat_bytes(8n, bs, Nil{})
  do IO<Unit>:
    IO.print("Wirequill v1.0.0 pure codec & framing benchmark")
    IO.print("-----------------------------------------------")
    run_bench("protobuf wire encode+decode (6 fields)   ", 5000,
      u => bench_wire_go(U32.to_nat(5000), wire_fs, 0))
    run_bench("ProtoJSON stringify+parse (nested obj)   ", 5000,
      u => bench_json_tree_go(U32.to_nat(5000), jobj, 0))
    run_bench("ProtoJSON double+Timestamp+Base64 rt     ", 5000,
      u => bench_json_scalars_go(U32.to_nat(5000), dbl, ts_sec, bs, 0))
    run_bench("HPACK stateful encode+decode (9 headers) ", 5000,
      u => bench_hpack_go(U32.to_nat(5000), hdrs, HpBench{Hp.Hp.enc_new(4096, True{}), Hp.Hp.dec_new(4096, 65536), 0}))
    run_bench("HTTP/2 frame encode+decode (256B DATA)   ", 5000,
      u => bench_h2_go(U32.to_nat(5000), h2_pay, 0))
    IO.exit(0)
