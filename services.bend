import Base
import ./model.bend as M

def grpc_runtime_import(runtime_pkg: Maybe<&2, String>) -> String:
  match runtime_pkg:
    case None{}: "import ./grpc_runtime.bend as GR\n"
    case Some{pkg}: "import " ++ pkg ++ "/grpc_runtime.bend as GR\n"

def imports(has_services: Bool, runtime_pkg: Maybe<&2, String>) -> String:
  match has_services:
    case False{}: ""
    case True{}:
      +hub = {"import 0xc8d18670ba37041507e7f53cc7972ec6/src/" : String}
      M.cat([grpc_runtime_import(runtime_pkg),
        hub, "grpc.bend as G\n", hub, "grpcio.bend as Rpc\n", hub, "h2io.bend as H2\n"])

def payload(name: String, streamed: Bool) -> String:
  match streamed:
    case False{}: name
    case True{}: "List<&2, " ++ name ++ ">"

def wire_path(service: String, method: String) -> String:
  String.quote("/" ++ String.drop(service, 1n) ++ "/" ++ method)

def batch(streamed: Bool) -> String:
  match streamed:
    case False{}: "one"
    case True{}: "many"

def client_body(+req: String, +resp: String, +service: String, +method: String, upload: Bool, +streamed: Bool) -> String:
  match upload streamed:
    case False{} False{}:
      M.cat(["  GR.client_unary(~", resp, ", ~", resp, ".decode, conn, ", service,
        ".path.", method, "(), ", req, ".encode_checked(request), timeout_ms)\n\n"])
    case False{} True{}:
      M.cat(["  ", service, ".stream.", method, "(~List<&2, ", resp, ">, conn, request, ",
        "input => GR.all(~", resp, ", input), timeout_ms)\n\n"])
    case True{} many:
      M.cat(["  ", service, ".exchange.", method, "(~", payload(resp, many), ", conn, ",
        "out => input => GR.client_", batch(many), "(~", req, ", ~", resp, ", request, out, input), timeout_ms)\n\n"])

def client_options_body(+req: String, +resp: String, +service: String, +method: String, upload: Bool, +streamed: Bool) -> String:
  match upload streamed:
    case False{} False{}:
      M.cat(["  GR.client_unary_with_options(~", resp, ", ~", resp, ".decode, conn, ", service,
        ".path.", method, "(), ", req, ".encode_checked(request), options)\n\n"])
    case False{} True{}:
      M.cat(["  ", service, ".stream_with_options.", method, "(~List<&2, ", resp, ">, conn, request, ",
        "input => GR.all_meta(~", resp, ", input), options)\n\n"])
    case True{} many:
      M.cat(["  ", service, ".exchange_with_options.", method, "(~", payload(resp, many), ", conn, ",
        "out => input => GR.client_", batch(many), "_meta(~", req, ", ~", resp, ", request, out, input), options)\n\n"])

def stream_client(+req: String, +resp: String, +service: String, +method: String, upload: Bool, streamed: Bool) -> String:
  match upload streamed:
    case False{} False{}: ""
    case False{} True{}:
      M.cat([
        "def ", service, ".stream.", method, "(~A: Data, conn: Chan(H2.H2Msg), request: ", req, ",\n",
        "  consume: IO(GR.Read<", resp, ">) -> IO(GR.Outcome(A)), timeout_ms: U32) -> IO(GR.Outcome(A)):\n",
        "  GR.exchange(~", req, ", ~", resp, ", ~A, ~", req, ".encode_checked, ~", resp, ".decode, conn, ",
        service, ".path.", method, "(), out => input => GR.response_stream(~", req, ", ~A, request, out, consume(input)), timeout_ms)\n\n",
        "def ", service, ".stream_with_options.", method, "(~A: Data, conn: Chan(H2.H2Msg), request: ", req, ",\n",
        "  consume: IO(GR.MetaRead<", resp, ">) -> IO(GR.ResponseOutcome(A)), options: GR.CallOptions) -> IO(GR.ResponseOutcome(A)):\n",
        "  GR.exchange_with_options(~", req, ", ~", resp, ", ~A, ~", req, ".encode_checked, ~", resp, ".decode, conn, ",
        service, ".path.", method, "(), out => input => GR.response_stream_meta(~", req, ", ~A, request, out, consume(input)), options)\n\n"
      ])
    case True{} _:
      M.cat([
        "def ", service, ".exchange.", method, "(~A: Data, conn: Chan(H2.H2Msg),\n",
        "  interact: GR.Write<", req, "> -> IO(GR.Read<", resp, ">) -> IO(GR.Outcome(A)), timeout_ms: U32) -> IO(GR.Outcome(A)):\n",
        "  GR.exchange(~", req, ", ~", resp, ", ~A, ~", req, ".encode_checked, ~", resp, ".decode, conn, ",
        service, ".path.", method, "(), interact, timeout_ms)\n\n",
        "def ", service, ".exchange_with_options.", method, "(~A: Data, conn: Chan(H2.H2Msg),\n",
        "  interact: GR.Write<", req, "> -> IO(GR.MetaRead<", resp, ">) -> IO(GR.ResponseOutcome(A)), options: GR.CallOptions) -> IO(GR.ResponseOutcome(A)):\n",
        "  GR.exchange_with_options(~", req, ", ~", resp, ", ~A, ~", req, ".encode_checked, ~", resp, ".decode, conn, ",
        service, ".path.", method, "(), interact, options)\n\n"
      ])

def client(method: M.Method, service: String, +stem: String) -> String:
  match method:
    case M.Method{+method, input, output, +upload, +streamed}:
      +req = M.name(input)
      +resp = M.name(output)
      +rpc = M.ident(method)
      M.cat([
        "def ", stem, ".path.", rpc, "() -> String:\n  ", wire_path(service, method), "\n\n",
        stream_client(req, resp, stem, rpc, upload, streamed),
        "def ", stem, ".call.", rpc, "(conn: Chan(H2.H2Msg), request: ", payload(req, upload), ", timeout_ms: U32) ->\n",
        "  IO(GR.Outcome(", payload(resp, streamed), ")):\n", client_body(req, resp, stem, rpc, upload, streamed),
        "def ", stem, ".call_with_options.", rpc, "(conn: Chan(H2.H2Msg), request: ", payload(req, upload), ", options: GR.CallOptions) ->\n",
        "  IO(GR.ResponseOutcome(", payload(resp, streamed), ")):\n", client_options_body(req, resp, stem, rpc, upload, streamed)
      ])

def clients_go(methods: List<&2, M.Method>, +service: String, +stem: String, acc: String) -> String:
  match methods:
    case Nil{}: String.reverse(acc)
    case Con{m, rest}: clients_go(rest, service, stem, String.reverse.go(client(m, service, stem), acc))

type MemberStyle is Data:
  Label{}
  Buffered{}
  Streaming{}
  Adapter{}
  Meta{}

def member(style: MemberStyle, label: String, input: String, output: String, upload: Bool, streamed: Bool) -> String:
  match style upload streamed:
    case Label{} _ _: label
    case Adapter{} False{} True{}:
      M.cat(["ctx => value => out => GR.list_handler(~", M.name(output), ", ", label, "(ctx, value), out)"])
    case Adapter{} _ _: label
    case Meta{} False{} False{}:
      M.cat([label, ": GR.Context -> ", M.name(input), " -> IO(GR.ServerReply<", M.name(output), ">)"])
    case Meta{} False{} True{}:
      M.cat([label, ": GR.Context -> ", M.name(input), " -> GR.MetaWrite<", M.name(output), "> -> IO(Unit)"])
    case Meta{} True{} False{}:
      M.cat([label, ": GR.Context -> IO(GR.Read<", M.name(input), ">) -> IO(GR.ServerReply<", M.name(output), ">)"])
    case Meta{} True{} True{}:
      M.cat([label, ": GR.Context -> IO(GR.Read<", M.name(input), ">) -> GR.MetaWrite<", M.name(output), "> -> IO(Unit)"])
    case Streaming{} False{} True{}:
      M.cat([label, ": GR.Context -> ", M.name(input), " -> GR.Write<", M.name(output), "> -> IO(Unit)"])
    case _ False{} many: M.cat([label, ": GR.Context -> ", M.name(input), " -> IO(GR.Outcome(", payload(M.name(output), many), "))"])
    case _ True{} False{}: M.cat([label, ": GR.Context -> IO(GR.Read<", M.name(input), ">) -> IO(GR.Outcome(", M.name(output), "))"])
    case _ True{} True{}: M.cat([label, ": GR.Context -> IO(GR.Read<", M.name(input), ">) -> GR.Write<", M.name(output), "> -> IO(Unit)"])

def members_go(methods: List<&2, M.Method>, +style: MemberStyle, acc: List<&2, String>) -> List<&2, String>:
  match methods:
    case Nil{}: List.reverse(&2, String, acc)
    case Con{M.Method{method, input, output, upload, streamed}, rest}:
      value = member(style, "handle_" ++ M.ident(method), input, output, upload, streamed)
      members_go(rest, style, Con{value, acc})

def has_server_stream(methods: List<&2, M.Method>) -> Bool:
  match methods:
    case Nil{}: False{}
    case Con{M.Method{_, _, _, False{}, True{}}, _}: True{}
    case Con{_, rest}: has_server_stream(rest)

def invoke(+req: String, +resp: String, +handle: String, upload: Bool, streamed: Bool) -> String:
  match upload streamed:
    case False{} False{}:
      M.cat(["GR.one_request(~", req, ", incoming, value => GR.serve_unary(~", req, ", ~", resp,
        ", ~", resp, ".encode_checked, ", handle, ", ctx, Some{value}, sink), sink)"])
    case False{} True{}:
      M.cat(["GR.one_request(~", req, ", incoming, value => ", handle, "(ctx, value, GR.writer(~", resp,
        ", ~", resp, ".encode_checked, GR.Reply{sink})), sink)"])
    case True{} False{}:
      M.cat(["IO.bind(GR.Outcome(", resp, "), Unit, ", handle, "(ctx, incoming),\n",
        "            r => GR.unary_result(~", resp, ", ~", resp, ".encode_checked, r, sink))"])
    case True{} True{}:
      M.cat([handle, "(ctx, incoming, GR.writer(~", resp, ", ~", resp, ".encode_checked, GR.Reply{sink}))"])

def invoke_meta(+req: String, +resp: String, +handle: String, upload: Bool, streamed: Bool) -> String:
  match upload streamed:
    case False{} False{}:
      M.cat(["GR.one_request(~", req, ", incoming, value => GR.serve_unary_meta(~", req, ", ~", resp,
        ", ~", resp, ".encode_checked, ", handle, ", ctx, Some{value}, sink), sink)"])
    case False{} True{}:
      M.cat(["GR.one_request(~", req, ", incoming, value => ", handle, "(ctx, value, GR.meta_writer(~", resp,
        ", ~", resp, ".encode_checked, sink)), sink)"])
    case True{} False{}:
      M.cat(["IO.bind(GR.ServerReply<", resp, ">, Unit, ", handle, "(ctx, incoming),\n",
        "            r => GR.unary_result_meta(~", resp, ", ~", resp, ".encode_checked, r, sink))"])
    case True{} True{}:
      M.cat([handle, "(ctx, incoming, GR.meta_writer(~", resp, ", ~", resp, ".encode_checked, sink))"])

def dispatch_case(meta: Bool, req: String, resp: String, handle: String, upload: Bool, streamed: Bool) -> String:
  match meta:
    case False{}: invoke(req, resp, handle, upload, streamed)
    case True{}: invoke_meta(req, resp, handle, upload, streamed)

def dispatch_cases_go(methods: List<&2, M.Method>, +service: String, +meta: Bool, acc: String) -> String:
  match methods:
    case Nil{}:
      String.reverse(String.reverse.go("        case _: Rpc.Grpc.finish(sink, G.GStatus{G.Grpc.unimplemented(), \"unknown RPC method\"})\n\n", acc))
    case Con{M.Method{+method, input, output, upload, streamed}, rest}:
      +req = M.name(input)
      case_text = M.cat([
        "        case ", wire_path(service, method), ":\n",
        "          incoming = GR.read(~", req, ", ~", req, ".decode, cursor, G.GStatus{3, \"invalid protobuf request\"})\n          ",
        dispatch_case(meta, req, M.name(output), "handle_" ++ M.ident(method), upload, streamed), "\n"
      ])
      dispatch_cases_go(rest, service, meta, String.reverse.go(case_text, acc))

def handler_type(+name: String, methods: List<&2, M.Method>, style: MemberStyle) -> String:
  M.cat(["type ", name, " is Type:\n  ", name, "{", String.join(members_go(methods, style, Nil{}), ", "), "}\n\n"])

def route_source(+route: String, +handlers: String, labels: String, methods: List<&2, M.Method>, service: String, meta: Bool) -> String:
  M.cat([
    "def ", route, "(handlers: ", handlers, ", path: String, cursor: GR.Cursor, ctx: GR.Context, +sink: Rpc.GSink) -> IO(Unit):\n",
    "  match handlers:\n    case ", handlers, "{", labels, "}:\n",
    "      match path:\n", dispatch_cases_go(methods, service, meta, "")
  ])

def accept_source(entry: String, handlers: String, route: String) -> String:
  M.cat([
    "def ", entry, "(handlers: ", handlers, ", call: GR.Call) -> IO(Unit):\n",
    "  match call:\n    case GR.Call{path, ctx, input, sink}: ", route, "(handlers, path, input, ctx, sink)\n\n"
  ])

def server_routes(+name: String, +methods: List<&2, M.Method>, +labels: String, service: String, has_stream: Bool) -> String:
  match has_stream:
    case False{}: route_source(name ++ ".route_stream", name ++ ".Handlers", labels, methods, service, False{})
    case True{}:
      +live = name ++ ".StreamingHandlers"
      +route = name ++ ".route_streaming"
      M.cat([
        handler_type(live, methods, Streaming{}),
        route_source(route, live, labels, methods, service, False{}),
        accept_source(name ++ ".accept_streaming", live, route),
        "def ", name, ".route_stream(handlers: ", name, ".Handlers, path: String, cursor: GR.Cursor, ctx: GR.Context, sink: Rpc.GSink) -> IO(Unit):\n",
        "  match handlers:\n    case ", name, ".Handlers{", labels, "}:\n",
        "      ", route, "(", live, "{", String.join(members_go(methods, Adapter{}, Nil{}), ", "), "}, path, cursor, ctx, sink)\n\n"
      ])

def service_code(service: M.Service) -> String:
  match service:
    case M.Service{+raw, +methods}:
      +name = M.name(raw)
      +handlers = name ++ ".Handlers"
      +meta_handlers = name ++ ".MetaHandlers"
      +labels = String.join(members_go(methods, Label{}, Nil{}), ", ")
      M.cat([
        clients_go(methods, raw, name, ""),
        handler_type(handlers, methods, Buffered{}),
        server_routes(name, methods, labels, raw, has_server_stream(methods)),
        accept_source(name ++ ".accept", handlers, name ++ ".route_stream"),
        "def ", name, ".route(handlers: ", handlers, ", path: String, bytes: List<&2, U32>, ctx: GR.Context, sink: Rpc.GSink) -> IO(Unit):\n",
        "  ", name, ".route_stream(handlers, path, GR.single_cursor(bytes), ctx, sink)\n\n",
        "def ", name, ".dispatch(handlers: ", handlers, ", call: Rpc.GCall) -> IO(Unit):\n",
        "  match call:\n    case Rpc.GCall{path, md, bytes, ms, sink}: ", name, ".route(handlers, path, bytes, GR.Context{md, ms}, sink)\n\n",
        handler_type(meta_handlers, methods, Meta{}),
        route_source(name ++ ".route_meta", meta_handlers, labels, methods, raw, True{}),
        accept_source(name ++ ".accept_meta", meta_handlers, name ++ ".route_meta"),
        "def ", name, ".dispatch_meta(handlers: ", meta_handlers, ", call: Rpc.GCall) -> IO(Unit):\n",
        "  match call:\n    case Rpc.GCall{path, md, bytes, ms, sink}: ", name, ".route_meta(handlers, path, GR.single_cursor(bytes), GR.Context{md, ms}, sink)\n\n"
      ])

def emit_chunks_go(services: List<&2, M.Service>, acc: List<(Unit -> String)>) -> List<(Unit -> String)>:
  match services:
    case Nil{}: List.reverse(&1, Unit -> String, acc)
    case Con{s, rest}: emit_chunks_go(rest, Con{u => service_code(s), acc})

def emit_chunks(services: List<&2, M.Service>) -> List<(Unit -> String)>:
  emit_chunks_go(services, Nil{})
