import Base
import ./model.bend as M

def imports(has_services: Bool) -> String:
  match has_services:
    case False{}: ""
    case True{}:
      +hub = {"import 0xc8d18670ba37041507e7f53cc7972ec6/src/" : String}
      M.cat(["import ./grpc_runtime.bend as GR\n",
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

def stream_client(+req: String, +resp: String, +service: String, +method: String, upload: Bool, streamed: Bool) -> String:
  match upload streamed:
    case False{} False{}: ""
    case False{} True{}:
      M.cat(["def ", service, ".stream.", method, "(~A: Data, conn: Chan(H2.H2Msg), request: ", req, ",\n",
        "  consume: IO(GR.Read<", resp, ">) -> IO(GR.Outcome(A)), timeout_ms: U32) -> IO(GR.Outcome(A)):\n",
        "  GR.exchange(~", req, ", ~", resp, ", ~A, ~", req, ".encode_checked, ~", resp, ".decode, conn, ",
        service, ".path.", method, "(), out => input => GR.response_stream(~", req, ", ~A, request, out, consume(input)), timeout_ms)\n\n"])
    case True{} _:
      M.cat(["def ", service, ".exchange.", method, "(~A: Data, conn: Chan(H2.H2Msg),\n",
        "  interact: GR.Write<", req, "> -> IO(GR.Read<", resp, ">) -> IO(GR.Outcome(A)), timeout_ms: U32) -> IO(GR.Outcome(A)):\n",
        "  GR.exchange(~", req, ", ~", resp, ", ~A, ~", req, ".encode_checked, ~", resp, ".decode, conn, ",
        service, ".path.", method, "(), interact, timeout_ms)\n\n"])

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
        "  IO(GR.Outcome(", payload(resp, streamed), ")):\n", client_body(req, resp, stem, rpc, upload, streamed)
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

def member(style: MemberStyle, label: String, input: String, output: String, upload: Bool, streamed: Bool) -> String:
  match style upload streamed:
    case Label{} _ _: label
    case Adapter{} False{} True{}:
      M.cat(["ctx => value => out => GR.list_handler(~", M.name(output), ", ", label, "(ctx, value), out)"])
    case Adapter{} _ _: label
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

def dispatch_cases_go(methods: List<&2, M.Method>, +service: String, acc: String) -> String:
  match methods:
    case Nil{}:
      String.reverse(String.reverse.go("        case _: Rpc.Grpc.finish(sink, G.GStatus{G.Grpc.unimplemented(), \"unknown RPC method\"})\n\n", acc))
    case Con{M.Method{+method, input, output, upload, streamed}, rest}:
      +req = M.name(input)
      case_text = M.cat([
        "        case ", wire_path(service, method), ":\n",
        "          incoming = GR.read(~", req, ", ~", req, ".decode, cursor, G.GStatus{3, \"invalid protobuf request\"})\n          ",
        invoke(req, M.name(output), "handle_" ++ M.ident(method), upload, streamed), "\n"
      ])
      dispatch_cases_go(rest, service, String.reverse.go(case_text, acc))

def handler_type(+name: String, methods: List<&2, M.Method>, style: MemberStyle) -> String:
  M.cat(["type ", name, " is Type:\n  ", name, "{", String.join(members_go(methods, style, Nil{}), ", "), "}\n\n"])

def route_source(+route: String, +handlers: String, labels: String, methods: List<&2, M.Method>, service: String) -> String:
  M.cat([
    "def ", route, "(handlers: ", handlers, ", path: String, cursor: GR.Cursor, ctx: GR.Context, +sink: Rpc.GSink) -> IO(Unit):\n",
    "  match handlers:\n    case ", handlers, "{", labels, "}:\n",
    "      match path:\n", dispatch_cases_go(methods, service, "")
  ])

def accept_source(entry: String, handlers: String, route: String) -> String:
  M.cat([
    "def ", entry, "(handlers: ", handlers, ", call: GR.Call) -> IO(Unit):\n",
    "  match call:\n    case GR.Call{path, ctx, input, sink}: ", route, "(handlers, path, input, ctx, sink)\n\n"
  ])

def server_routes(+name: String, +methods: List<&2, M.Method>, +labels: String, service: String, has_stream: Bool) -> String:
  match has_stream:
    case False{}: route_source(name ++ ".route_stream", name ++ ".Handlers", labels, methods, service)
    case True{}:
      +live = name ++ ".StreamingHandlers"
      +route = name ++ ".route_streaming"
      M.cat([
        handler_type(live, methods, Streaming{}),
        route_source(route, live, labels, methods, service),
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
      labels = String.join(members_go(methods, Label{}, Nil{}), ", ")
      M.cat([
        clients_go(methods, raw, name, ""),
        handler_type(handlers, methods, Buffered{}),
        server_routes(name, methods, labels, raw, has_server_stream(methods)),
        accept_source(name ++ ".accept", handlers, name ++ ".route_stream"),
        "def ", name, ".route(handlers: ", handlers, ", path: String, bytes: List<&2, U32>, ctx: GR.Context, sink: Rpc.GSink) -> IO(Unit):\n",
        "  ", name, ".route_stream(handlers, path, GR.single_cursor(bytes), ctx, sink)\n\n",
        "def ", name, ".dispatch(handlers: ", handlers, ", call: Rpc.GCall) -> IO(Unit):\n",
        "  match call:\n    case Rpc.GCall{path, md, bytes, ms, sink}: ", name, ".route(handlers, path, bytes, GR.Context{md, ms}, sink)\n\n"
      ])

def emit_chunks_go(services: List<&2, M.Service>, acc: List<(Unit -> String)>) -> List<(Unit -> String)>:
  match services:
    case Nil{}: List.reverse(&1, Unit -> String, acc)
    case Con{s, rest}: emit_chunks_go(rest, Con{u => service_code(s), acc})

def emit_chunks(services: List<&2, M.Service>) -> List<(Unit -> String)>:
  emit_chunks_go(services, Nil{})
