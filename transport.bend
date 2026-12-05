import Base

# Listen on a Unix domain socket. Mode 0 keeps the umask default; for example, 384 sets 0o600.
def Transport.unix_listen(path: String, mode: U32) -> IO(Result<&1, &1, U32 & String, Listener>):
  import "./effs/transport.c"
  import "./effs/transport.js"

# Connect to a Unix domain socket.
def Transport.unix_connect(path: String) -> IO(Result<&1, &1, U32 & String, Socket>):
  import "./effs/transport.c"
  import "./effs/transport.js"

# Listen on a numeric IPv4 or IPv6 host and port. An empty host binds dual-stack, and port 0 picks an ephemeral port.
# Returns (listener, bound_port).
def Transport.tcp_listen(host: String, port: U32) -> IO(Result<&1, &1, U32 & String, Listener & U32>):
  import "./effs/transport.c"
  import "./effs/transport.js"

# Resolve host by DNS, IPv4, or IPv6 and connect over TCP within timeout_ms. A timeout_ms of 0 leaves the wait unbounded.
def Transport.tcp_connect(host: String, port: U32, timeout_ms: U32) -> IO(Result<&1, &1, U32 & String, Socket>):
  import "./effs/transport.c"
  import "./effs/transport.js"

# Duplicate a socket descriptor for separate reader and writer ownership.
def Transport.dup(sock: Socket) -> IO(Socket & Result<&1, &1, U32 & String, Socket>):
  import "./effs/transport.c"
  import "./effs/transport.js"

# Shut down both halves of a socket to wake a parked reader without closing the descriptor.
def Transport.shutdown(sock: Socket) -> IO(Socket):
  import "./effs/transport.c"
  import "./effs/transport.js"

# Upgrade a connected client TCP socket to TLS and consume sock.
# Returns (tls_handle_id, negotiated_alpn_protocol).
# An empty ca_pem uses the system trust store. Non-empty cert_pem and key_pem enable mTLS.
def Transport.tls_connect(sock: Socket, host: String, ca_pem: String, cert_pem: String,
  key_pem: String, alpn: String, timeout_ms: U32) -> IO(Result<&1, &1, U32 & String, U32 & String>):
  import "./effs/transport.c"
  import "./effs/transport.js"

# Upgrade an accepted server TCP socket to TLS and consume sock.
# Returns (tls_handle_id, negotiated_alpn_protocol).
# Setting require_client_cert to 1 requires a client certificate signed by client_ca_pem.
def Transport.tls_accept(sock: Socket, cert_pem: String, key_pem: String, client_ca_pem: String,
  require_client_cert: U32, alpn: String, timeout_ms: U32) -> IO(Result<&1, &1, U32 & String, U32 & String>):
  import "./effs/transport.c"
  import "./effs/transport.js"

# Increment the reference count on a TLS connection handle for separate reader and writer tasks.
def Transport.tls_dup(id: U32) -> IO(Result<&1, &1, U32 & String, U32>):
  import "./effs/transport.c"
  import "./effs/transport.js"

# Receive up to max plaintext bytes from a TLS connection. None{} indicates EOF.
def Transport.tls_recv(id: U32, max: U32) -> IO(Result<&1, &1, U32 & String, Maybe<&1, List<&2, U32>>>):
  import "./effs/transport.c"
  import "./effs/transport.js"

# Send plaintext bytes over a TLS connection.
def Transport.tls_send(id: U32, bytes: List<&2, U32>) -> IO(Result<&1, &1, U32 & String, Unit>):
  import "./effs/transport.c"
  import "./effs/transport.js"

# Send a best-effort TLS close_notify alert and shut down the socket to wake a parked reader.
def Transport.tls_shutdown(id: U32) -> IO(Unit):
  import "./effs/transport.c"
  import "./effs/transport.js"

# Decrement the reference count on a TLS connection handle. Free SSL state and close descriptors at zero.
def Transport.tls_release(id: U32) -> IO(Unit):
  import "./effs/transport.c"
  import "./effs/transport.js"

# Compress bytes into RFC 1952 gzip format.
def Transport.gzip_compress(bytes: List<&2, U32>) -> IO(Result<&1, &1, U32 & String, List<&2, U32>>):
  import "./effs/transport.c"
  import "./effs/transport.js"

# Decompress RFC 1952 gzip bytes. Fails with EFBIG (errno 27 on Linux and macOS) when output exceeds max_bytes.
def Transport.gzip_decompress(bytes: List<&2, U32>, max_bytes: U32) -> IO(Result<&1, &1, U32 & String, List<&2, U32>>):
  import "./effs/transport.c"
  import "./effs/transport.js"

def Transport.read_pem_finish(got: File & Result<&1, &1, U32 & String, String>) -> IO(Result<&1, &1, U32 & String, String>):
  (f, raw) = got
  do IO<Result<&1, &1, U32 & String, String>>:
    File.close(f)
    return raw

def Transport.read_pem_sized(pair: File & Result<&1, &1, U32 & String, U32>) -> IO(Result<&1, &1, U32 & String, String>):
  (f, size) = pair
  match size:
    case Fail{err}:
      do IO<Result<&1, &1, U32 & String, String>>:
        File.close(f)
        return Fail{err}
    case Done{n}:
      do IO<Result<&1, &1, U32 & String, String>>:
        got : File & Result<&1, &1, U32 & String, String> <- File.read(f, n)
        Transport.read_pem_finish(got)

def Transport.read_pem_opened(res: Result<&1, &1, U32 & String, File>) -> IO(Result<&1, &1, U32 & String, String>):
  match res:
    case Fail{err}: IO.pure(Result<&1, &1, U32 & String, String>, Fail{err})
    case Done{f}:
      do IO<Result<&1, &1, U32 & String, String>>:
        sz : File & Result<&1, &1, U32 & String, U32> <- File.size(f)
        Transport.read_pem_sized(sz)

def Transport.read_pem(path: String) -> IO(Result<&1, &1, U32 & String, String>):
  do IO<Result<&1, &1, U32 & String, String>>:
    opened : Result<&1, &1, U32 & String, File> <- File.open(path, "r")
    Transport.read_pem_opened(opened)
