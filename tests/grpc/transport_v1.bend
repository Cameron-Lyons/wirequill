# Wave 1 transport TLS & mTLS integration suite (Echo service):
# - Native OpenSSL TLS (h2s ALPN "h2") + IP SAN + wrong SNI + untrusted CA
# - Mutual TLS (mTLS): valid client cert, missing client cert, untrusted client cert
# (Metadata/GOAWAY/PING/reconnect live in transport_v1_lifecycle.bend and gzip/limits
# live in transport_v1_codec.bend so each binary stays well within 7 GiB CI compile RAM.)
import Base
import ./schema.bend as S
import ./grpc_runtime.bend as GR
import ./h2_conn.bend as H2
import ./transport.bend as Tr

def expect_ok(ok: Bool, why: String) -> IO(Unit):
  match ok:
    case True{}: IO.pure(Unit, Unit{})
    case False{}: IO.die(Unit, 1, why)

def unwrap_conn(label: String, r: Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)>) -> IO(Chan(H2.H2Msg)):
  match r:
    case Done{c}: IO.pure(Chan(H2.H2Msg), c)
    case Fail{GR.GStatus{code, msg}}:
      IO.die(Chan(H2.H2Msg), 1, label ++ ": connect failed (" ++ U32.show(code) ++ "): " ++ msg)

def expect_conn_fail(label: String, r: Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)>) -> IO(Unit):
  match r:
    case Fail{_}: IO.pure(Unit, Unit{})
    case Done{c}:
      do IO<Unit>:
        GR.close(c)
        IO.die(Unit, 1, label ++ ": expected connection failure")

def expect_outcome_val(label: String, r: GR.Outcome(S.PB_demo_Value), +want: U32) -> IO(Unit):
  match r:
    case Done{S.PB_demo_Value{+got}}:
      expect_ok(U32.is_eq(got, want), label ++ ": expected " ++ U32.show(want) ++ ", got " ++ U32.show(got))
    case Fail{GR.GStatus{code, msg}}:
      IO.die(Unit, 1, label ++ ": RPC failed (" ++ U32.show(code) ++ "): " ++ msg)

def expect_outcome_list(label: String, r: GR.Outcome(List<&2, S.PB_demo_Value>), +want: U32) -> IO(Unit):
  match r:
    case Done{[S.PB_demo_Value{1}, S.PB_demo_Value{+got}]}:
      expect_ok(U32.is_eq(got, want), label ++ ": expected second value " ++ U32.show(want) ++ ", got " ++ U32.show(got))
    case Fail{GR.GStatus{code, msg}}:
      IO.die(Unit, 1, label ++ ": stream RPC failed (" ++ U32.show(code) ++ "): " ++ msg)
    case _: IO.die(Unit, 1, label ++ ": unexpected stream items")

def expect_any_fail(-A: Data, label: String, r: GR.Outcome(A)) -> IO(Unit):
  match r:
    case Fail{_}: IO.pure(Unit, Unit{})
    case Done{_}: IO.die(Unit, 1, label ++ ": expected RPC failure")

def expect_ping_ok(label: String, r: Result<&2, &2, GR.GStatus, U32>) -> IO(Unit):
  match r:
    case Done{_}: IO.pure(Unit, Unit{})
    case Fail{GR.GStatus{code, msg}}:
      IO.die(Unit, 1, label ++ ": PING failed (" ++ U32.show(code) ++ "): " ++ msg)

def echo_say(ctx: GR.Context, value: S.PB_demo_Value) -> IO(GR.Outcome(S.PB_demo_Value)):
  IO.pure(GR.Outcome(S.PB_demo_Value), Done{value})

def echo_list(ctx: GR.Context, value: S.PB_demo_Value) -> IO(GR.Outcome(List<&2, S.PB_demo_Value>)):
  IO.pure(GR.Outcome(List<&2, S.PB_demo_Value>), Done{[S.PB_demo_Value{1}, value]})

def sum_vals(vs: List<&2, S.PB_demo_Value>, acc: U32) -> U32:
  match vs:
    case Nil{}: acc
    case Con{S.PB_demo_Value{v}, t}: sum_vals(t, U32.add(v, acc))

def echo_collect_done(r: GR.Outcome(List<&2, S.PB_demo_Value>)) -> GR.Outcome(S.PB_demo_Value):
  match r:
    case Fail{st}: Fail{st}
    case Done{vs}: Done{S.PB_demo_Value{sum_vals(vs, 0)}}

def echo_collect(ctx: GR.Context, input: IO(GR.Read<S.PB_demo_Value>)) -> IO(GR.Outcome(S.PB_demo_Value)):
  do IO<GR.Outcome(S.PB_demo_Value)>:
    r : GR.Outcome(List<&2, S.PB_demo_Value>) <- GR.all(~S.PB_demo_Value, input)
    return echo_collect_done(r)

def echo_chat_go(fuel: Nat, item: GR.Read<S.PB_demo_Value>, out: GR.Write<S.PB_demo_Value>) -> IO(Unit):
  match fuel item out:
    case _ _ GR.FailedWrite{_}: IO.pure(Unit, Unit{})
    case _ GR.End{} GR.Write{_, finish}: finish(GR.GStatus{0, ""})
    case _ GR.Refused{st} GR.Write{_, finish}: finish(st)
    case 0n _ GR.Write{_, finish}: finish(GR.GStatus{8, "limit"})
    case 1n+f GR.Item{v, next} GR.Write{send, _}:
      do IO<Unit>:
        w : GR.Write<S.PB_demo_Value> <- send(v)
        ev : GR.Read<S.PB_demo_Value> <- next(Unit{})
        echo_chat_go(f, ev, w)

def echo_chat(ctx: GR.Context, input: IO(GR.Read<S.PB_demo_Value>), out: GR.Write<S.PB_demo_Value>) -> IO(Unit):
  IO.bind(GR.Read<S.PB_demo_Value>, Unit, input, e => echo_chat_go(H2.H2io.fuel(), e, out))

def handle_echo(call: GR.Call) -> IO(Unit):
  S.PB_demo_Echo.accept(S.PB_demo_Echo.Handlers{echo_say, echo_list, echo_collect, echo_chat}, call)

def with_h2s_pair(pair: Listener & U32, tls: GR.TlsServerConfig, opts: GR.ServeOptions,
  body: U32 -> GR.ServerHandle -> IO(Unit)) -> IO(Unit):
  (l, port) = pair
  do IO<Unit>:
    h : GR.ServerHandle <- GR.serve_tls(~handle_echo, l, tls, opts)
    body(port, h)

def with_h2s(tls: GR.TlsServerConfig, opts: GR.ServeOptions,
  body: U32 -> GR.ServerHandle -> IO(Unit)) -> IO(Unit):
  do IO<Unit>:
    pair : Listener & U32 <- IO.try(Listener & U32, Tr.Transport.tcp_listen("127.0.0.1", 0))
    with_h2s_pair(pair, tls, opts, body)

# In TLS 1.3 a server rejects a missing/untrusted client cert after the client's
# Finished message, so either connect_h2s fails directly OR the first RPC fails.
def expect_mtls_rejected(label: String, conn_res: Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)>) -> IO(Unit):
  match conn_res:
    case Fail{_}: IO.pure(Unit, Unit{})
    case Done{+c}:
      do IO<Unit>:
        rpc : GR.Outcome(S.PB_demo_Value) <- S.PB_demo_Echo.call.Say(c, S.PB_demo_Value{1}, 2000)
        GR.close(c)
        expect_any_fail(S.PB_demo_Value, label, rpc)

def test_tls_and_mtls(+certs: String) -> IO(Unit):
  do IO<Unit>:
    +ca_pem : String <- IO.try(String, Tr.Transport.read_pem(certs ++ "/ca.pem"))
    +srv_cert : String <- IO.try(String, Tr.Transport.read_pem(certs ++ "/server.pem"))
    +srv_key : String <- IO.try(String, Tr.Transport.read_pem(certs ++ "/server.key"))
    +cli_cert : String <- IO.try(String, Tr.Transport.read_pem(certs ++ "/client.pem"))
    +cli_key : String <- IO.try(String, Tr.Transport.read_pem(certs ++ "/client.key"))
    +other_ca : String <- IO.try(String, Tr.Transport.read_pem(certs ++ "/other_ca.pem"))
    +other_cert : String <- IO.try(String, Tr.Transport.read_pem(certs ++ "/other_client.pem"))
    +other_key : String <- IO.try(String, Tr.Transport.read_pem(certs ++ "/other_client.key"))

    # 1a. Server TLS (h2s) with ALPN "h2"
    with_h2s(GR.TlsServerConfig.with_pem(srv_cert, srv_key), GR.ServeOptions.default(),
      +port => handle => do IO<Unit>:
        c_res : Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)> <-
          GR.connect_h2s("127.0.0.1", port, GR.TlsClientConfig.with_ca_pem("localhost", ca_pem), 5000)
        +conn : Chan(H2.H2Msg) <- unwrap_conn("h2s localhost", c_res)
        u_res : GR.Outcome(S.PB_demo_Value) <- S.PB_demo_Echo.call.Say(conn, S.PB_demo_Value{42}, 3000)
        expect_outcome_val("h2s unary", u_res, 42)
        s_res : GR.Outcome(List<&2, S.PB_demo_Value>) <- S.PB_demo_Echo.call.List(conn, S.PB_demo_Value{42}, 3000)
        expect_outcome_list("h2s stream", s_res, 42)
        p_res : Result<&2, &2, GR.GStatus, U32> <- GR.ping(conn, 2000)
        expect_ping_ok("h2s ping", p_res)
        GR.close(conn)

        # IP SAN verification ("127.0.0.1")
        ip_res : Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)> <-
          GR.connect_h2s("127.0.0.1", port, GR.TlsClientConfig.with_ca_pem("127.0.0.1", ca_pem), 5000)
        +ip_conn : Chan(H2.H2Msg) <- unwrap_conn("h2s IP SAN", ip_res)
        ip_u : GR.Outcome(S.PB_demo_Value) <- S.PB_demo_Echo.call.Say(ip_conn, S.PB_demo_Value{7}, 3000)
        expect_outcome_val("h2s IP SAN unary", ip_u, 7)
        GR.close(ip_conn)

        # Wrong SNI hostname must be rejected
        bad_sni : Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)> <-
          GR.connect_h2s("127.0.0.1", port, GR.TlsClientConfig.with_ca_pem("wrong.example.test", ca_pem), 5000)
        expect_conn_fail("h2s wrong SNI", bad_sni)

        # Untrusted CA must be rejected
        bad_ca : Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)> <-
          GR.connect_h2s("127.0.0.1", port, GR.TlsClientConfig.with_ca_pem("localhost", other_ca), 5000)
        expect_conn_fail("h2s wrong CA", bad_ca)

        GR.ServerHandle.shutdown(handle, 3000))

    # 1b. Mutual TLS (mTLS)
    with_h2s(GR.TlsServerConfig.with_mtls_pem(srv_cert, srv_key, ca_pem), GR.ServeOptions.default(),
      +mport => mhandle => do IO<Unit>:
        # Valid client cert succeeds
        m_res : Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)> <-
          GR.connect_h2s("127.0.0.1", mport, GR.TlsClientConfig.with_mtls_pem("localhost", ca_pem, cli_cert, cli_key), 5000)
        +mconn : Chan(H2.H2Msg) <- unwrap_conn("mTLS valid client", m_res)
        mu : GR.Outcome(S.PB_demo_Value) <- S.PB_demo_Echo.call.Say(mconn, S.PB_demo_Value{42}, 3000)
        expect_outcome_val("mTLS unary", mu, 42)
        mc : GR.Outcome(List<&2, S.PB_demo_Value>) <- S.PB_demo_Echo.call.Chat(mconn, [S.PB_demo_Value{1}, S.PB_demo_Value{42}], 3000)
        expect_outcome_list("mTLS bidi chat", mc, 42)
        GR.close(mconn)

        # Missing client cert rejected
        no_cli : Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)> <-
          GR.connect_h2s("127.0.0.1", mport, GR.TlsClientConfig.with_ca_pem("localhost", ca_pem), 5000)
        expect_mtls_rejected("mTLS missing client cert", no_cli)

        # Untrusted client cert rejected
        bad_cli : Result<&2, &2, GR.GStatus, Chan(H2.H2Msg)> <-
          GR.connect_h2s("127.0.0.1", mport, GR.TlsClientConfig.with_mtls_pem("localhost", ca_pem, other_cert, other_key), 5000)
        expect_mtls_rejected("mTLS untrusted client cert", bad_cli)

        GR.ServerHandle.shutdown(mhandle, 3000))

def run(args: List<String>) -> IO(Unit):
  match args:
    case [_, certs]:
      do IO<Unit>:
        test_tls_and_mtls(certs)
        IO.print("Wave 1 transport TLS & mTLS tests passed")
        IO.exit(0)
    case _: IO.die(Unit, 1, "usage: transport_v1 <certs_dir>")

def main() -> IO(Unit):
  IO.bind(List<String>, Unit, IO.args(), run)
