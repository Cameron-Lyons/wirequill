import Base
import ../tools/host.bend as Host
import ./fixtures.bend as Fixtures

def require(ok: Bool, why: String) -> IO(Unit):
  match ok:
    case True{}: IO.pure(Unit, Unit{})
    case False{}: IO.die(Unit, 1, why)

def equal_files(a: String, +b: String) -> IO(Unit):
  do IO<Unit>:
    src : String <- Host.read_text(a)
    dst : String <- Host.read_text(b)
    require(String.eq(src, dst), "Generated support module differs: " ++ b)

def absent_result(path: String, r: Result<&1, &1, U32 & String, File>) -> IO(Unit):
  match r:
    case Fail{(2, _)}: IO.pure(Unit, Unit{})
    case Fail{(code, err)}: IO.die(Unit, code, "Checking " ++ path ++ ": " ++ err)
    case Done{f}:
      do IO<Unit>:
        File.close(f)
        IO.die(Unit, 1, "Unexpected generated file: " ++ path)

def absent(+path: String) -> IO(Unit):
  do IO<Unit>:
    r : Result<&1, &1, U32 & String, File> <- File.open(path, "r")
    absent_result(path, r)

def copy_text(from: String, to: String) -> IO(Unit):
  do IO<Unit>:
    s : String <- Host.read_text(from)
    Host.write_text(to, s)

def generated_test_with(+bend: String, src: String, +dst_name: String, +generated: String, +executable: String,
  args: List<String>, timeout_ms: U32) -> IO(Unit):
  do IO<Unit>:
    copy_text(src, generated ++ "/" ++ dst_name)
    Host.command(bend, [generated ++ "/" ++ dst_name, "-o", executable])
    result : U32 & (String & String) <- Host.run(executable, args, "", timeout_ms)
    Host.checked(executable, result)

def generated_test(+bend: String, src: String, +generated: String, +executable: String, args: List<String>) -> IO(Unit):
  generated_test_with(bend, src, "roundtrip.bend", generated, executable, args, 30000)

def generate(protoc: String, +alias: String, fixtures: String, dest: String, files: List<String>) -> IO(Unit):
  do IO<Unit>:
    path : String <- IO.try(String, IO.get_env("PATH"))
    Host.command("test", ["-x", "build/protoc-gen-" ++ alias])
    args : List<String> = ["PATH=build:" ++ path, protoc, "-I" ++ fixtures, "--" ++ alias ++ "_out=" ++ dest]
    Host.command("env", List.append(&1, String, args, files))

def check_listing(dir: String, result: U32 & (String & String)) -> IO(Unit):
  (code, outputs) = result
  (+names, err) = outputs
  expected = String.join([
    "effs",
    "grpc_runtime.bend",
    "h2_conn.bend",
    "h2_wire.bend",
    "hpack.bend",
    "json_runtime.bend",
    "message_values.bend",
    "runtime.bend",
    "schema.bend",
    "transport.bend"
  ], "\n") ++ "\n"
  do IO<Unit>:
    Host.checked("ls", (code, ("", err)))
    require(String.eq(names, expected),
      "Unexpected generated file list in " ++ dir ++ ":\n" ++ names)

def service_outputs(+first: String, again: String) -> IO(Unit):
  do IO<Unit>:
    listing : U32 & (String & String) <- Host.run("env", ["LC_ALL=C", "ls", "-1A", first], "", 10000)
    check_listing(first, listing)
    equal_files("hpack.bend", first ++ "/hpack.bend")
    equal_files("h2_wire.bend", first ++ "/h2_wire.bend")
    equal_files("transport.bend", first ++ "/transport.bend")
    equal_files("h2_conn.bend", first ++ "/h2_conn.bend")
    equal_files("grpc_runtime.bend", first ++ "/grpc_runtime.bend")
    equal_files("effs/transport.c", first ++ "/effs/transport.c")
    equal_files("effs/transport.js", first ++ "/effs/transport.js")
    Host.command("diff", ["-qr", first, again])

def check_failure(+expected: String, status: U32 & (String & String)) -> IO(Unit):
  (raw_code, outputs) = status
  (out, raw_err) = outputs
  +code : U32 = raw_code
  +err : String = raw_err
  failed = Bool.not(U32.is_zero(code))
  reason = "Expected diagnostic " ++ String.quote(expected) ++ ", got exit " ++ U32.show(code) ++ "\n" ++ err
  require(failed && String.is_empty(out) && String.contains(err, expected), reason)

def check_cli_ok(+expected: String, exact: Bool, status: U32 & (String & String)) -> IO(Unit):
  (raw_code, outputs) = status
  (raw_out, raw_err) = outputs
  +code : U32 = raw_code
  +out : String = raw_out
  +err : String = raw_err
  matched = Bool.pick(Bool, exact, String.eq(out, expected), String.contains(out, expected))
  reason = "Unexpected CLI output (exit " ++ U32.show(code) ++ ")\nstdout: " ++ out ++ "\nstderr: " ++ err
  require(U32.is_zero(code) && String.is_empty(err) && matched, reason)

def check_cli() -> IO(Unit):
  do IO<Unit>:
    v1 : U32 & (String & String) <- Host.run("build/wirequill", ["--version"], "", 10000)
    check_cli_ok("wirequill 1.0.0\n", True{}, v1)
    v2 : U32 & (String & String) <- Host.run("build/wirequill", ["-V"], "", 10000)
    check_cli_ok("wirequill 1.0.0\n", True{}, v2)
    h1 : U32 & (String & String) <- Host.run("build/wirequill", ["--help"], "", 10000)
    check_cli_ok("protoc", False{}, h1)
    h2 : U32 & (String & String) <- Host.run("build/wirequill", ["-h"], "", 10000)
    check_cli_ok("runtime_package=PKG", False{}, h2)
    bad1 : U32 & (String & String) <- Host.run("build/wirequill", ["--unknown"], "", 10000)
    check_failure("Unknown argument: --unknown", bad1)
    bad2 : U32 & (String & String) <- Host.run("build/wirequill", ["--version", "extra"], "", 10000)
    check_failure("Unexpected arguments", bad2)

def messages(+bend: String, +protoc: String, +work: String, +fixtures: String) -> IO(Unit):
  +dir = work ++ "/messages"
  +types_dir = work ++ "/types"
  +struct_dir = work ++ "/struct"
  +plugin : String = "--plugin=build/protoc-gen-wirequill"
  +include = "-I" ++ fixtures
  do IO<Unit>:
    generate(protoc, "wirequill", fixtures, dir, ["fixture.proto"])
    absent(dir ++ "/grpc_runtime.bend")
    absent(dir ++ "/hpack.bend")
    absent(dir ++ "/h2_wire.bend")
    absent(dir ++ "/h2_conn.bend")
    absent(dir ++ "/transport.bend")
    absent(dir ++ "/effs/transport.c")
    equal_files("runtime.bend", dir ++ "/runtime.bend")
    equal_files("message_values.bend", dir ++ "/message_values.bend")
    equal_files("json_runtime.bend", dir ++ "/json_runtime.bend")
    Host.command(bend, [dir ++ "/schema.bend", "--check-only"])
    Host.command(protoc, [plugin, include, "--wirequill_out=" ++ types_dir, "--wirequill_opt=module=types", "types.proto"])
    Host.command(protoc, [plugin, include, "--wirequill_out=" ++ types_dir, "--wirequill_opt=module=types_keep,preserve_unknown", "types.proto"])
    Host.command(bend, [types_dir ++ "/types.bend", "--check-only"])
    Host.command(bend, [types_dir ++ "/types_keep.bend", "--check-only"])
    Host.command(protoc, [plugin, "--wirequill_out=" ++ struct_dir, "google/protobuf/struct.proto"])
    Host.command(protoc, [plugin, "--wirequill_out=" ++ struct_dir, "--wirequill_opt=module=struct_keep,preserve_unknown", "google/protobuf/struct.proto"])
    Host.command(bend, ["tests/interop.bend", bend, protoc, work, fixtures, dir, types_dir, struct_dir])

def rejects(+protoc: String, args: List<String>, diagnostic: String) -> IO(Unit):
  do IO<Unit>:
    status : U32 & (String & String) <- Host.run(protoc, args, "", 20000)
    check_failure(diagnostic, status)

def reject_option(protoc: String, include: String, dest: String, option: String, diagnostic: String) -> IO(Unit):
  rejects(protoc, ["--plugin=build/protoc-gen-proto", include, "--proto_opt=" ++ option, dest, "fixture.proto"], diagnostic)

def negative(+protoc: String, +fixtures: String, +dir: String) -> IO(Unit):
  +include = "-I" ++ fixtures
  +dest = "--proto_out=" ++ dir
  do IO<Unit>:
    rejects(protoc, ["--plugin=build/protoc-gen-proto", include, dest, "old.proto"], "Only proto3")
    reject_option(protoc, include, dest, "bogus", "Unknown generator parameter")
    reject_option(protoc, include, dest, "module=../escape", "single identifier")
    reject_option(protoc, include, dest, "module=Runtime", "support file")
    reject_option(protoc, include, dest, "module=a,module=b", "Duplicate generator parameter")
    reject_option(protoc, include, dest, "runtime_package=", "runtime_package must be")
    reject_option(protoc, include, dest, "runtime_package=bad@0.2.0", "runtime_package must be")
    reject_option(protoc, include, dest, "runtime_package=0xZZZ", "runtime_package must be")
    reject_option(protoc, include, dest, "runtime_package=a@0.1.0.0,runtime_package=b@0.1.0.0", "Duplicate generator parameter: runtime_package")
    absent(dir ++ "/schema.bend")

def check_runtime_package(+protoc: String, +fixtures: String, +msg_dir: String, +rpc_dir: String) -> IO(Unit):
  +plugin : String = "--plugin=build/protoc-gen-wirequill"
  +include = "-I" ++ fixtures
  +pkg : String = "cameron-lyons-wirequill@1.0.0.0"
  +hash_pkg : String = "0x0123456789abcdef0123456789abcdef"
  do IO<Unit>:
    Host.command(protoc, [plugin, include, "--wirequill_out=" ++ msg_dir, "--wirequill_opt=runtime_package=" ++ pkg, "fixture.proto"])
    absent(msg_dir ++ "/runtime.bend")
    absent(msg_dir ++ "/message_values.bend")
    absent(msg_dir ++ "/json_runtime.bend")
    absent(msg_dir ++ "/grpc_runtime.bend")
    absent(msg_dir ++ "/h2_conn.bend")
    absent(msg_dir ++ "/effs/transport.c")
    +msg_src : String <- Host.read_text(msg_dir ++ "/schema.bend")
    require(String.contains(msg_src, "import " ++ pkg ++ "/runtime.bend as R\n"), "Missing package runtime import")
    require(String.contains(msg_src, "import " ++ pkg ++ "/message_values.bend as V\n"), "Missing package message_values import")
    require(String.contains(msg_src, "import " ++ pkg ++ "/json_runtime.bend as J\n"), "Missing package json_runtime import")
    require(Bool.not(String.contains(msg_src, "import ./runtime.bend")), "Unexpected relative runtime import")
    require(Bool.not(String.contains(msg_src, "import ./json_runtime.bend")), "Unexpected relative json_runtime import")
    require(Bool.not(String.contains(msg_src, "grpc_runtime.bend")), "Unexpected grpc_runtime import in message-only schema")
    Host.command(protoc, [plugin, include, "--wirequill_out=" ++ rpc_dir,
      "--wirequill_opt=module=rpc_pkg,runtime_package=" ++ hash_pkg, "echo.proto"])
    absent(rpc_dir ++ "/runtime.bend")
    absent(rpc_dir ++ "/message_values.bend")
    absent(rpc_dir ++ "/json_runtime.bend")
    absent(rpc_dir ++ "/grpc_runtime.bend")
    absent(rpc_dir ++ "/hpack.bend")
    absent(rpc_dir ++ "/h2_wire.bend")
    absent(rpc_dir ++ "/h2_conn.bend")
    absent(rpc_dir ++ "/transport.bend")
    absent(rpc_dir ++ "/effs/transport.c")
    +rpc_src : String <- Host.read_text(rpc_dir ++ "/rpc_pkg.bend")
    require(String.contains(rpc_src, "import " ++ hash_pkg ++ "/runtime.bend as R\n"), "Missing hash package runtime import")
    require(String.contains(rpc_src, "import " ++ hash_pkg ++ "/message_values.bend as V\n"), "Missing hash package message_values import")
    require(String.contains(rpc_src, "import " ++ hash_pkg ++ "/json_runtime.bend as J\n"), "Missing hash package json_runtime import")
    require(String.contains(rpc_src, "import " ++ hash_pkg ++ "/grpc_runtime.bend as GR\n"), "Missing hash package grpc_runtime import")
    require(String.contains(rpc_src, "import " ++ hash_pkg ++ "/h2_conn.bend as H2\n"), "Missing hash package h2_conn import")
    require(Bool.not(String.contains(rpc_src, "import ./grpc_runtime.bend")), "Unexpected relative grpc_runtime import")
    require(Bool.not(String.contains(rpc_src, "import ./h2_conn.bend")), "Unexpected relative h2_conn import")
    require(Bool.not(String.contains(rpc_src, "0xc8d18670ba37041507e7f53cc7972ec6")), "Unexpected legacy bend-kube-runtime import")

# Force the schema across multiple CodeGeneratorResponse.File records, then
# import definitions from opposite ends of the reconstructed module.
def declarations(+n: Nat) -> String:
  match n:
    case 0n: ""
    case 1n+p: "message Row" ++ Nat.show(p) ++ " { uint32 x = 1; }\n" ++ declarations(p)

def check_chunks(+bend: String, protoc: String, +fixtures: String, +dir: String) -> IO(Unit):
  do IO<Unit>:
    Host.write_text(fixtures ++ "/wide.proto", "syntax = \"proto3\";\n" ++ declarations(64n))
    generate(protoc, "wirequill", fixtures, dir, ["wide.proto"])
    +test_file : String = dir ++ "/chunk_check.bend"
    Host.write_text(test_file, "import Base\nimport ./schema.bend as S\ndef main() -> Maybe<&2, S.PB_Row0>:\n  do Maybe<&2, S.PB_Row0>:\n    bytes : List<&2, U32> <- S.PB_Row63.encode(S.PB_Row63{42})\n    S.PB_Row0.decode(bytes)\n")
    Host.command(bend, [test_file, "--check-only"])

def comment_lines(n: Nat, acc: String) -> String:
  match n:
    case 0n: String.reverse(acc)
    case 1n+p:
      comment_lines(p, String.reverse.go("// xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\n", acc))

def check_file_gt(pair: File & Result<&1, &1, U32 & String, U32>, min_bytes: U32, why: String) -> IO(Unit):
  (f, res) = pair
  do IO<Unit>:
    File.close(f)
    size : U32 <- IO.pass(U32, res)
    require(U32.is_gt(size, min_bytes), why)

def check_large_request(+bend: String, +protoc: String, +work: String, +fixtures: String, +dir: String) -> IO(Unit):
  +desc = work ++ "/large.desc"
  +test_file = dir ++ "/large_check.bend"
  +app = work ++ "/large-test"
  do IO<Unit>:
    Host.write_text(fixtures ++ "/big_base.proto",
      "syntax = \"proto3\";\npackage big;\n" ++ comment_lines(900n, "") ++ "message Before { uint32 v = 1; }\n")
    Host.write_text(fixtures ++ "/big_root.proto",
      "syntax = \"proto3\";\npackage big;\nimport \"big_base.proto\";\nmessage After { Before item = 1; uint32 id = 2; }\n")
    Host.command(protoc, ["-I" ++ fixtures, "--include_source_info", "-o", desc, "big_base.proto", "big_root.proto"])
    f : File <- IO.try(File, File.open(desc, "r"))
    sz : File & Result<&1, &1, U32 & String, U32> <- File.size(f)
    check_file_gt(sz, 65536, "Expected large descriptor test input to exceed 64 KiB")
    generate(protoc, "wirequill", fixtures, dir, ["big_root.proto"])
    Host.command(bend, [dir ++ "/schema.bend", "--check-only"])
    Host.write_text(test_file, String.join([
      "import Base",
      "import ./schema.bend as S",
      "def check_roundtrip(m: Maybe<&2, S.PB_big_After>) -> IO(Unit):",
      "  match m:",
      "    case Some{S.PB_big_After{Some{S.PB_big_Before{7}}, 42}}: IO.pure(Unit, Unit{})",
      "    case _: IO.die(Unit, 1, \"large-request schema roundtrip failed\")",
      "def roundtrip() -> Maybe<&2, S.PB_big_After>:",
      "  do Maybe<&2, S.PB_big_After>:",
      "    bytes : List<&2, U32> <- S.PB_big_After.encode(S.PB_big_After{Some{S.PB_big_Before{7}}, 42})",
      "    S.PB_big_After.decode(bytes)",
      "def main() -> IO(Unit):",
      "  check_roundtrip(roundtrip())"
    ], "\n") ++ "\n")
    Host.command(bend, [test_file, "-o", app])
    Host.command(app, Nil{})

def compatibility(+bend: String, +protoc: String, +fixtures: String, +dir: String, executable: String) -> IO(Unit):
  +plugin : String = "--plugin=build/protoc-gen-wirequill"
  +include = "-I" ++ fixtures
  +dest = "--wirequill_out=" ++ dir
  do IO<Unit>:
    Host.command(protoc, [plugin, include, dest, "--wirequill_opt=module=archive,preserve_unknown", "tree.proto"])
    Host.command(protoc, [plugin, include, dest, "--wirequill_opt=module=catalog,preserve_unknown", "fixture.proto"])
    absent(dir ++ "/schema.bend")
    generated_test(bend, "tests/compat/roundtrip.bend", dir, executable, Nil{})

def generate_tls_certs(+certs: String) -> IO(Unit):
  do IO<Unit>:
    Host.write_text(certs ++ "/server.ext", String.join([
      "basicConstraints=CA:FALSE",
      "keyUsage=digitalSignature,keyEncipherment",
      "extendedKeyUsage=serverAuth",
      "subjectAltName=DNS:localhost,IP:127.0.0.1"
    ], "\n") ++ "\n")
    Host.write_text(certs ++ "/client.ext", String.join([
      "basicConstraints=CA:FALSE",
      "keyUsage=digitalSignature",
      "extendedKeyUsage=clientAuth"
    ], "\n") ++ "\n")
    Host.command("openssl", ["req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1",
      "-nodes", "-days", "2", "-subj", "/CN=Wirequill Test CA",
      "-keyout", certs ++ "/ca.key", "-out", certs ++ "/ca.pem"])
    Host.command("openssl", ["req", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1",
      "-nodes", "-subj", "/CN=localhost",
      "-keyout", certs ++ "/server.key", "-out", certs ++ "/server.csr"])
    Host.command("openssl", ["x509", "-req", "-in", certs ++ "/server.csr",
      "-CA", certs ++ "/ca.pem", "-CAkey", certs ++ "/ca.key", "-CAcreateserial",
      "-days", "2", "-extfile", certs ++ "/server.ext", "-out", certs ++ "/server.pem"])
    Host.command("openssl", ["req", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1",
      "-nodes", "-subj", "/CN=wirequill-client",
      "-keyout", certs ++ "/client.key", "-out", certs ++ "/client.csr"])
    Host.command("openssl", ["x509", "-req", "-in", certs ++ "/client.csr",
      "-CA", certs ++ "/ca.pem", "-CAkey", certs ++ "/ca.key", "-CAcreateserial",
      "-days", "2", "-extfile", certs ++ "/client.ext", "-out", certs ++ "/client.pem"])
    Host.command("openssl", ["req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1",
      "-nodes", "-days", "2", "-subj", "/CN=Untrusted CA",
      "-keyout", certs ++ "/other_ca.key", "-out", certs ++ "/other_ca.pem"])
    Host.command("openssl", ["req", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1",
      "-nodes", "-subj", "/CN=untrusted-client",
      "-keyout", certs ++ "/other_client.key", "-out", certs ++ "/other_client.csr"])
    Host.command("openssl", ["x509", "-req", "-in", certs ++ "/other_client.csr",
      "-CA", certs ++ "/other_ca.pem", "-CAkey", certs ++ "/other_ca.key", "-CAcreateserial",
      "-days", "2", "-extfile", certs ++ "/client.ext", "-out", certs ++ "/other_client.pem"])

def run_json_tests(+bend: String, +protoc: String, +work: String, +fixtures: String) -> IO(Unit):
  +json_dir = work ++ "/json"
  +plugin : String = "--plugin=build/protoc-gen-wirequill"
  +include = "-I" ++ fixtures
  do IO<Unit>:
    Host.command(protoc, [plugin, include, "--wirequill_out=" ++ json_dir, "--wirequill_opt=module=wkt", "wkt.proto"])
    Host.command(protoc, [plugin, include, "--wirequill_out=" ++ json_dir, "--wirequill_opt=module=types", "types.proto"])
    generated_test_with(bend, "tests/proto/json_roundtrip.bend", "json_roundtrip.bend", json_dir, work ++ "/json-test", Nil{}, 60000)

def run_proto_tests(+bend: String, +protoc: String, +work: String, +fixtures: String) -> IO(Unit):
  +tree = work ++ "/recursive"
  +compat = work ++ "/compat"
  +large = work ++ "/large"
  +errors = work ++ "/errors"
  +pkg_msg = work ++ "/pkg-msg"
  +pkg_rpc = work ++ "/pkg-rpc"
  do IO<Unit>:
    messages(bend, protoc, work, fixtures)
    run_json_tests(bend, protoc, work, fixtures)
    generate(protoc, "proto", fixtures, tree, ["tree.proto"])
    generated_test(bend, "tests/recursive/roundtrip.bend", tree, work ++ "/tree-test", Nil{})
    compatibility(bend, protoc, fixtures, compat, work ++ "/compat-test")
    check_chunks(bend, protoc, fixtures, compat)
    check_large_request(bend, protoc, work, fixtures, large)
    check_runtime_package(protoc, fixtures, pkg_msg, pkg_rpc)
    negative(protoc, fixtures, errors)

def run_grpc_roundtrip(+bend: String, +protoc: String, +work: String, +fixtures: String) -> IO(Unit):
  +grpc = work ++ "/grpc"
  +again = work ++ "/rpc-repeat"
  do IO<Unit>:
    generate(protoc, "grpc", fixtures, grpc, ["echo.proto", "fixture.proto"])
    generate(protoc, "wirequill", fixtures, again, ["echo.proto", "fixture.proto"])
    service_outputs(grpc, again)
    generated_test(bend, "tests/grpc/roundtrip.bend", grpc, work ++ "/grpc-test", [work ++ "/echo.sock"])

def run_grpc_v1(+bend: String, +protoc: String, +work: String, +fixtures: String) -> IO(Unit):
  +grpc_v1 = work ++ "/grpc-v1"
  +grpc_v1_codec = work ++ "/grpc-v1-codec"
  +certs = work ++ "/certs"
  do IO<Unit>:
    generate(protoc, "wirequill", fixtures, grpc_v1, ["echo.proto"])
    generate_tls_certs(certs)
    generated_test_with(bend, "tests/grpc/transport_v1.bend", "transport_v1.bend", grpc_v1, work ++ "/transport-v1-test", [certs], 90000)
    generated_test_with(bend, "tests/grpc/transport_v1_lifecycle.bend", "transport_v1_lifecycle.bend", grpc_v1, work ++ "/transport-v1-lifecycle-test", [work], 90000)
    generate(protoc, "wirequill", fixtures, grpc_v1_codec, ["blob.proto"])
    generated_test_with(bend, "tests/grpc/transport_v1_codec.bend", "transport_v1_codec.bend", grpc_v1_codec, work ++ "/transport-v1-codec-test", Nil{}, 90000)

def suite(+work: String) -> IO(Unit):
  +fixtures = work ++ "/fixtures"
  do IO<Unit>:
    +bend : String <- Host.tool("BEND", "bend")
    +protoc : String <- Host.tool("PROTOC", "protoc")
    Host.command("mkdir", [
      fixtures, work ++ "/messages", work ++ "/types", work ++ "/struct", work ++ "/json",
      work ++ "/recursive", work ++ "/grpc", work ++ "/grpc-v1", work ++ "/grpc-v1-codec", work ++ "/certs",
      work ++ "/rpc-repeat", work ++ "/errors", work ++ "/compat", work ++ "/large",
      work ++ "/pkg-msg", work ++ "/pkg-rpc"
    ])
    Fixtures.write(fixtures)
    check_cli()
    Host.command(bend, ["tests/options.bend"])
    Host.command(bend, ["tests/descriptors.bend"])
    Host.command(bend, ["tests/runtime.bend", "-o", work ++ "/runtime-test"])
    Host.command(work ++ "/runtime-test", Nil{})
    # Run integration groups sequentially so concurrent Bend + C compiles do not
    # exhaust RAM or thrash CPU on smaller CI runners (e.g., 7 GiB macOS).
    run_proto_tests(bend, protoc, work, fixtures)
    run_grpc_roundtrip(bend, protoc, work, fixtures)
    run_grpc_v1(bend, protoc, work, fixtures)
    IO.print("Protobuf interoperability, gRPC transport, and plugin error tests passed.")

def launch(args: List<String>) -> IO(Unit):
  match args:
    case [_, work]: suite(work)
    case _: IO.die(Unit, 1, "Run bend test.bend from the project root")

def main() -> IO(Unit):
  IO.bind(List<String>, Unit, IO.args(), launch)
