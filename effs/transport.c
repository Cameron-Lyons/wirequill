// Wirequill native transport effects: TCP/Unix sockets, OpenSSL TLS (h2s + mTLS via dlopen),
// and zlib gzip compression/decompression (via dlopen).
//
// Builds with Bend's standard C compilation command (no extra -lssl/-lcrypto/-lz link flags).
// Portability notes:
//   - OpenSSL loaded in version-matched (libssl, libcrypto) pairs: 3.x, 4.x, 1.1.1, macOS dylibs.
//     Override paths with WIREQUILL_LIBSSL / WIREQUILL_LIBCRYPTO (or BEND_LIBSSL / BEND_LIBCRYPTO).
//   - zlib loaded via libz.so.1 / libz.so / libz.1.dylib / /usr/lib/libz.1.dylib.
//     Override path with WIREQUILL_LIBZ.
//
// Portions of socket and OpenSSL dlopen plumbing adapted from bend-kube-runtime (MIT License,
// Copyright (c) 2026 Hung-Han (Henry) Chen) and bend-kit-wire.

#ifndef WIREQUILL_TRANSPORT_C
#define WIREQUILL_TRANSPORT_C

#include <dlfcn.h>
#include <netdb.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <strings.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>

static void wq_ignore_sigpipe(void) {
  signal(SIGPIPE, SIG_IGN);
}

static void wq_tune_socket(int fd) {
  int one = 1;
  setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
  setsockopt(fd, SOL_SOCKET, SO_KEEPALIVE, &one, sizeof one);
#ifdef SO_NOSIGPIPE
  setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one);
#endif
}

static u64 wq_deadline(u32 ms) {
  return ms == 0 ? 0 : io_until(ms);
}

static int wq_past_deadline(u64 at) {
  return at != 0 && io_tick() >= at;
}

#ifdef CID(Con)
static unsigned char* wq_bytes_from_list(Env e, Term t, u64* n, bool* bad) {
  *bad = false;
  for (Term x = t; term_aux(x) == CID(Con);) {
    u64 l = term_peek(e.mem, x);
    if (e.mem[l] > 255) {
      *bad = true;
      *n = 0;
      term_drop(e, t);
      return NULL;
    }
    x = e.mem[l + 1];
  }
  return (unsigned char*)io_cbuf(e, t, n, CID(Con));
}
#endif

// ============================================================================
// Socket effects: Unix domain sockets, TCP listen/connect, dup, shutdown
// ============================================================================

static int wq_unix_addr(const char* path, size_t n, struct sockaddr_un* at) {
  memset(at, 0, sizeof *at);
  at->sun_family = AF_UNIX;
  if (n == 0 || n >= sizeof at->sun_path || memchr(path, 0, n) != NULL) {
    errno = (n == 0 || memchr(path, 0, n) != NULL) ? EINVAL : ENAMETOOLONG;
    return -1;
  }
  memcpy(at->sun_path, path, n);
  return 0;
}

static int wq_unix_socket(void) {
  int fd = socket(AF_UNIX, SOCK_STREAM, 0);
  if (fd >= 0 && (fcntl(fd, F_SETFD, FD_CLOEXEC) < 0 ||
      fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) < 0)) {
    int code = errno;
    close(fd);
    errno = code;
    return -1;
  }
#ifdef SO_NOSIGPIPE
  if (fd >= 0) {
    int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one);
  }
#endif
  return fd;
}

static int wq_unix_clear(struct sockaddr_un* at) {
  struct stat st;
  if (lstat(at->sun_path, &st) != 0) {
    return errno == ENOENT ? 0 : -1;
  }
  if (!S_ISSOCK(st.st_mode)) {
    errno = EEXIST;
    return -1;
  }
  int probe = socket(AF_UNIX, SOCK_STREAM, 0);
  if (probe < 0) {
    return -1;
  }
  int live = connect(probe, (struct sockaddr*)at, sizeof *at) == 0;
  int code = errno;
  close(probe);
  if (live || (code != ECONNREFUSED && code != ENOENT)) {
    errno = live ? EADDRINUSE : code;
    return -1;
  }
  return (unlink(at->sun_path) == 0 || errno == ENOENT) ? 0 : -1;
}

#ifdef CID(Transport.unix_listen)
Term wq_unix_listen_run(Env e, Term* f, IoWork* w) {
  (void)w;
  wq_ignore_sigpipe();
  u64 n = 0;
  char* path = io_cstr(e, f[0], &n);
  u32 mode = (u32)f[1];
  struct sockaddr_un at;
  int fd = -1;
  if (wq_unix_addr(path, (size_t)n, &at) == 0 && wq_unix_clear(&at) == 0) {
    fd = wq_unix_socket();
  }
  if (fd >= 0 && (bind(fd, (struct sockaddr*)&at, sizeof at) != 0 ||
      (mode != 0 && chmod(at.sun_path, (mode_t)mode) != 0) || listen(fd, 512) != 0)) {
    int code = errno;
    close(fd);
    fd = -1;
    errno = code;
  }
  uint32_t code = (uint32_t)errno;
  free(path);
  return fd < 0 ? io_fail(e, code, NULL) : io_done(e, io_hand(fd));
}

static void __attribute__((constructor)) wq_unix_listen_use(void) {
  io_eff(CID(Transport.unix_listen), wq_unix_listen_run);
}
#endif

#ifdef CID(Transport.unix_connect)
static Term wq_unix_connect_more(Env e, IoWork* w) {
  int fd = (int)w->made;
  int err = (int)w->code;
  socklen_t len = sizeof err;
  if (err == EINPROGRESS && getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len) != 0) {
    err = errno;
  }
  if (err != 0 && fd >= 0) {
    close(fd);
  }
  return err != 0 ? io_fail(e, (u32)err, NULL) : io_done(e, io_hand(fd));
}

Term wq_unix_connect_run(Env e, Term* f, IoWork* w) {
  wq_ignore_sigpipe();
  u64 n = 0;
  char* path = io_cstr(e, f[0], &n);
  struct sockaddr_un at;
  int fd = -1;
  if (wq_unix_addr(path, (size_t)n, &at) == 0) {
    fd = wq_unix_socket();
  }
  free(path);
  w->made = fd;
  if (fd < 0) {
    w->code = (u32)errno;
    return wq_unix_connect_more(e, w);
  }
  int r = connect(fd, (struct sockaddr*)&at, sizeof at);
  w->code = r == 0 ? 0 : (u32)errno;
  if (w->code == EINTR) {
    w->code = EINPROGRESS;
  }
  return w->code == EINPROGRESS
    ? io_wait_on(w, fd, POLLOUT, 0, wq_unix_connect_more)
    : wq_unix_connect_more(e, w);
}

static void __attribute__((constructor)) wq_unix_connect_use(void) {
  io_eff(CID(Transport.unix_connect), wq_unix_connect_run);
}
#endif

#ifdef CID(Transport.tcp_listen)
Term wq_tcp_listen_run(Env e, Term* f, IoWork* w) {
  (void)w;
  wq_ignore_sigpipe();
  u64 n = 0;
  char* host = io_cstr(e, f[0], &n);
  u32 port_arg = (u32)f[1];
  if (port_arg > 65535) {
    free(host);
    return io_fail(e, EINVAL, "invalid TCP port");
  }
  int one = 1, zero = 0, fd = -1;
  struct sockaddr_storage ss;
  socklen_t slen = 0;
  memset(&ss, 0, sizeof ss);
  if (n == 0) {
    // Dual-stack IPv6 + IPv4, falling back to IPv4 if IPv6 is unavailable.
    fd = socket(AF_INET6, SOCK_STREAM, 0);
    if (fd >= 0) {
      struct sockaddr_in6* a6 = (struct sockaddr_in6*)&ss;
      a6->sin6_family = AF_INET6;
      a6->sin6_port = htons((uint16_t)port_arg);
      a6->sin6_addr = in6addr_any;
      slen = sizeof *a6;
      setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
      setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &zero, sizeof zero);
      if (bind(fd, (struct sockaddr*)&ss, slen) != 0) {
        close(fd);
        fd = -1;
      }
    }
    if (fd < 0) {
      fd = socket(AF_INET, SOCK_STREAM, 0);
      if (fd >= 0) {
        struct sockaddr_in* a4 = (struct sockaddr_in*)&ss;
        memset(a4, 0, sizeof *a4);
        a4->sin_family = AF_INET;
        a4->sin_port = htons((uint16_t)port_arg);
        a4->sin_addr.s_addr = htonl(INADDR_ANY);
        slen = sizeof *a4;
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
        if (bind(fd, (struct sockaddr*)&ss, slen) != 0) {
          int code = errno;
          close(fd);
          free(host);
          return io_fail(e, (u32)code, NULL);
        }
      }
    }
  } else {
    struct in_addr v4;
    struct in6_addr v6;
    if (inet_pton(AF_INET, host, &v4) == 1) {
      struct sockaddr_in* a4 = (struct sockaddr_in*)&ss;
      a4->sin_family = AF_INET;
      a4->sin_port = htons((uint16_t)port_arg);
      a4->sin_addr = v4;
      slen = sizeof *a4;
      fd = socket(AF_INET, SOCK_STREAM, 0);
    } else if (inet_pton(AF_INET6, host, &v6) == 1) {
      struct sockaddr_in6* a6 = (struct sockaddr_in6*)&ss;
      a6->sin6_family = AF_INET6;
      a6->sin6_port = htons((uint16_t)port_arg);
      a6->sin6_addr = v6;
      slen = sizeof *a6;
      fd = socket(AF_INET6, SOCK_STREAM, 0);
    } else {
      free(host);
      return io_fail(e, EINVAL, "tcp_listen requires numeric IPv4/IPv6 address or empty host");
    }
    if (fd >= 0) {
      setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
      if (bind(fd, (struct sockaddr*)&ss, slen) != 0) {
        int code = errno;
        close(fd);
        free(host);
        return io_fail(e, (u32)code, NULL);
      }
    }
  }
  free(host);
  if (fd < 0) {
    return io_fail(e, (u32)errno, NULL);
  }
  if (fcntl(fd, F_SETFD, FD_CLOEXEC) < 0 ||
      fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) < 0 ||
      listen(fd, 512) < 0) {
    int code = errno;
    close(fd);
    return io_fail(e, (u32)code, NULL);
  }
  struct sockaddr_storage bound;
  socklen_t blen = sizeof bound;
  uint16_t bound_port = (uint16_t)port_arg;
  if (getsockname(fd, (struct sockaddr*)&bound, &blen) == 0) {
    if (bound.ss_family == AF_INET) {
      bound_port = ntohs(((struct sockaddr_in*)&bound)->sin_port);
    } else if (bound.ss_family == AF_INET6) {
      bound_port = ntohs(((struct sockaddr_in6*)&bound)->sin6_port);
    }
  }
  return io_done(e, io_tup(e, io_hand(fd), (Term)(u32)bound_port));
}

static void __attribute__((constructor)) wq_tcp_listen_use(void) {
  io_eff(CID(Transport.tcp_listen), wq_tcp_listen_run);
}
#endif

#ifdef CID(Transport.tcp_connect)
typedef struct {
  char* host;
  u32   port;
  u32   ms;
  int   fd;
  u32   code;
  char  text[256];
} WqDial;

static void wq_tcp_connect_call(IoWork* w) {
  WqDial* d = (WqDial*)w->data;
  struct addrinfo hint;
  memset(&hint, 0, sizeof hint);
  hint.ai_family = AF_UNSPEC;
  hint.ai_socktype = SOCK_STREAM;
  struct addrinfo* res = NULL;
  char pstr[16];
  snprintf(pstr, sizeof pstr, "%u", d->port);
  int g = getaddrinfo(d->host, pstr, &hint, &res);
  if (g != 0) {
    d->fd = -1;
    d->code = EHOSTUNREACH;
    snprintf(d->text, sizeof d->text, "resolve %s: %s", d->host, gai_strerror(g));
    return;
  }
  u64 end_ns = d->ms == 0 ? 0 : (io_tick() + (u64)d->ms * 1000000ull);
  int fd = -1;
  int err = ECONNREFUSED;
  for (struct addrinfo* a = res; a != NULL && fd < 0; a = a->ai_next) {
    fd = socket(a->ai_family, a->ai_socktype, a->ai_protocol);
    if (fd < 0) {
      err = errno;
      continue;
    }
    fcntl(fd, F_SETFD, FD_CLOEXEC);
    fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK);
    wq_tune_socket(fd);
    int r = connect(fd, a->ai_addr, a->ai_addrlen);
    if (r == 0) {
      break;
    }
    if (errno == EINPROGRESS || errno == EINTR) {
      for (;;) {
        int wait_ms = -1;
        if (end_ns != 0) {
          u64 now = io_tick();
          if (now >= end_ns) {
            err = ETIMEDOUT;
            close(fd);
            fd = -1;
            break;
          }
          u64 rem = (end_ns - now) / 1000000ull;
          wait_ms = rem == 0 ? 1 : (rem > 60000 ? 60000 : (int)rem);
        }
        struct pollfd pfd = { .fd = fd, .events = POLLOUT, .revents = 0 };
        int pr = poll(&pfd, 1, wait_ms);
        if (pr < 0 && errno == EINTR) {
          continue;
        }
        if (pr == 0) {
          err = ETIMEDOUT;
          close(fd);
          fd = -1;
          break;
        }
        if (pr < 0) {
          err = errno;
          close(fd);
          fd = -1;
          break;
        }
        int so_err = 0;
        socklen_t slen = sizeof so_err;
        if (getsockopt(fd, SOL_SOCKET, SO_ERROR, &so_err, &slen) != 0) {
          so_err = errno;
        }
        if (so_err != 0) {
          err = so_err;
          close(fd);
          fd = -1;
        }
        break;
      }
      if (fd >= 0) {
        break;
      }
    } else {
      err = errno;
      close(fd);
      fd = -1;
    }
  }
  freeaddrinfo(res);
  d->fd = fd;
  if (fd < 0) {
    d->code = (u32)err;
    snprintf(d->text, sizeof d->text, "connect %s:%u: %s", d->host, d->port, strerror(err));
  }
}

static Term wq_tcp_connect_pack(Env e, IoWork* w) {
  WqDial* d = (WqDial*)w->data;
  Term r = d->fd >= 0 ? io_done(e, io_hand(d->fd)) : io_fail(e, d->code, d->text);
  free(d->host);
  free(d);
  return r;
}

Term wq_tcp_connect_run(Env e, Term* f, IoWork* w) {
  wq_ignore_sigpipe();
  WqDial* d = io_mem(calloc(1, sizeof *d));
  u64 n = 0;
  d->host = io_cstr(e, f[0], &n);
  d->port = (u32)f[1];
  d->ms   = (u32)f[2];
  d->fd   = -1;
  if (d->port == 0 || d->port > 65535 || n == 0) {
    free(d->host);
    free(d);
    return io_fail(e, EINVAL, "invalid TCP host or port");
  }
  w->data = (char*)d;
  return io_work(w, wq_tcp_connect_call, wq_tcp_connect_pack);
}

static void __attribute__((constructor)) wq_tcp_connect_use(void) {
  io_eff(CID(Transport.tcp_connect), wq_tcp_connect_run);
}
#endif

#ifdef CID(Transport.dup)
Term wq_dup_run(Env e, Term* f, IoWork* w) {
  (void)w;
  int fd = (int)io_hand_v(f[0]);
  int got = fcntl(fd, F_DUPFD_CLOEXEC, 0);
  uint32_t code = (uint32_t)errno;
  return io_tup(e, io_hand(fd), got < 0 ? io_fail(e, code, NULL) : io_done(e, io_hand(got)));
}

static void __attribute__((constructor)) wq_dup_use(void) {
  io_eff(CID(Transport.dup), wq_dup_run);
}
#endif

#ifdef CID(Transport.shutdown)
Term wq_shutdown_run(Env e, Term* f, IoWork* w) {
  (void)w;
  int fd = (int)io_hand_v(f[0]);
  shutdown(fd, SHUT_RDWR);
  return io_hand(fd);
}

static void __attribute__((constructor)) wq_shutdown_use(void) {
  io_eff(CID(Transport.shutdown), wq_shutdown_run);
}
#endif

// ============================================================================
// OpenSSL TLS (h2s ALPN "h2" + mTLS) via dlopen
// ============================================================================

#if defined(CID(Transport.tls_connect)) || defined(CID(Transport.tls_accept)) || \
    defined(CID(Transport.tls_dup))     || defined(CID(Transport.tls_recv))   || \
    defined(CID(Transport.tls_send))    || defined(CID(Transport.tls_shutdown)) || \
    defined(CID(Transport.tls_release))

typedef int (*WqAlpnSelectFn)(void*, const unsigned char**, unsigned char*,
                              const unsigned char*, unsigned int, void*);

typedef struct {
  int           (*init_ssl)(uint64_t, const void*);
  const void*   (*client_method)(void);
  const void*   (*server_method)(void);
  void*         (*ctx_new)(const void*);
  void          (*ctx_free)(void*);
  long          (*ctx_ctrl)(void*, int, long, void*);
  void          (*ctx_set_verify)(void*, int, void*);
  int           (*ctx_default_paths)(void*);
  void*         (*ctx_cert_store)(void*);
  int           (*ctx_use_cert)(void*, void*);
  int           (*ctx_use_key)(void*, void*);
  int           (*ctx_check_key)(void*);
  int           (*ctx_set_alpn_protos)(void*, const unsigned char*, unsigned int);
  void          (*ctx_set_alpn_select_cb)(void*, WqAlpnSelectFn, void*);
  uint64_t      (*ctx_set_options)(void*, uint64_t);
  int           (*ctx_add_client_ca)(void*, void*);
  int           (*select_next_proto)(unsigned char**, unsigned char*,
                                     const unsigned char*, unsigned int,
                                     const unsigned char*, unsigned int);
  void          (*get0_alpn_selected)(const void*, const unsigned char**, unsigned int*);
  void*         (*ssl_new)(void*);
  void          (*ssl_free)(void*);
  int           (*ssl_set_fd)(void*, int);
  int           (*ssl_set_rfd)(void*, int);
  int           (*ssl_set_wfd)(void*, int);
  long          (*ssl_ctrl)(void*, int, long, void*);
  int           (*ssl_set1_host)(void*, const char*);
  void*         (*ssl_get0_param)(void*);
  int           (*ssl_connect)(void*);
  int           (*ssl_accept)(void*);
  int           (*ssl_read)(void*, void*, int);
  int           (*ssl_write)(void*, const void*, int);
  int           (*ssl_get_error)(const void*, int);
  int           (*ssl_shutdown)(void*);
  long          (*ssl_verify_result)(const void*);
  int           (*param_set_ip)(void*, const char*);
  void          (*param_set_hostflags)(void*, unsigned int);
  const char*   (*verify_text)(long);
  int           (*store_add_cert)(void*, void*);
  void*         (*bio_new_mem)(const void*, int);
  int           (*bio_free)(void*);
  void*         (*pem_read_x509)(void*, void**, void*, void*);
  void          (*x509_free)(void*);
  void*         (*pem_read_key)(void*, void**, void*, void*);
  void          (*pkey_free)(void*);
  unsigned long (*err_get)(void);
  void          (*err_text)(unsigned long, char*, size_t);
  void          (*err_clear)(void);
} WqTlsLib;

typedef struct {
  int           rfd;
  int           wfd;
  void*         ssl;
  void*         ctx;
  unsigned char alpn_protos[256];
  unsigned int  alpn_len;
  int           refs;
  int           closed;
} WqTlsSlot;

#define WQ_TLS_SLOTS                  4096
#define WQ_SSL_CTRL_EXTRA_CHAIN       14
#define WQ_SSL_CTRL_MODE              33
#define WQ_SSL_CTRL_SNI               55
#define WQ_SSL_CTRL_MIN_PROTO         123
#define WQ_TLS1_2_VERSION             0x0303
#define WQ_SSL_VERIFY_PEER            0x01
#define WQ_SSL_VERIFY_FAIL_NO_CERT    0x02
#define WQ_SSL_MODE_PARTIAL_WRITE     0x01L
#define WQ_SSL_MODE_MOVING_WRITE      0x02L
#define WQ_SSL_MODE_AUTO_RETRY        0x04L
#define WQ_SSL_OP_NO_RENEGOTIATION    0x40000000ULL
#define WQ_X509_NEVER_CHECK_SUBJECT   0x20U
#define WQ_SSL_ERROR_WANT_READ        2
#define WQ_SSL_ERROR_WANT_WRITE       3
#define WQ_SSL_ERROR_ZERO_RETURN      6
#define WQ_SSL_TLSEXT_ERR_OK          0
#define WQ_SSL_TLSEXT_ERR_ALERT_FATAL 2
#define WQ_OPENSSL_NPN_NEGOTIATED     1

static WqTlsLib        wq_tls;
static int             wq_tls_state; // 0 untried, 1 loaded, -1 failed
static char            wq_tls_why[256];
static pthread_mutex_t wq_tls_lock = PTHREAD_MUTEX_INITIALIZER;
static WqTlsSlot*      wq_tls_slots[WQ_TLS_SLOTS];

static WqTlsSlot* wq_tls_get(u32 id) {
  return id < WQ_TLS_SLOTS ? wq_tls_slots[id] : NULL;
}

static int wq_tls_alloc_slot(WqTlsSlot* slot) {
  for (u32 i = 0; i < WQ_TLS_SLOTS; i += 1) {
    if (wq_tls_slots[i] == NULL) {
      wq_tls_slots[i] = slot;
      return (int)i;
    }
  }
  return -1;
}

static void wq_tls_free_slot_obj(WqTlsSlot* slot) {
  if (slot == NULL) {
    return;
  }
  if (slot->ssl != NULL) {
    wq_tls.ssl_free(slot->ssl);
  }
  if (slot->ctx != NULL) {
    wq_tls.ctx_free(slot->ctx);
  }
  if (slot->wfd >= 0) {
    close(slot->wfd);
  }
  if (slot->rfd >= 0) {
    close(slot->rfd);
  }
  free(slot);
}

static int wq_tls_open_pair(const char* ssl_name, const char* crypto_name, void** out_s, void** out_c) {
  if (ssl_name == NULL || *ssl_name == 0 || crypto_name == NULL || *crypto_name == 0) {
    return 0;
  }
  void* c = dlopen(crypto_name, RTLD_NOW | RTLD_LOCAL);
  if (c == NULL) {
    return 0;
  }
  void* s = dlopen(ssl_name, RTLD_NOW | RTLD_LOCAL);
  if (s == NULL) {
    dlclose(c);
    return 0;
  }
  *out_s = s;
  *out_c = c;
  return 1;
}

#define WQ_TLS_SYM(h, field, sym) \
  if ((*(void**)&wq_tls.field = dlsym(h, sym)) == NULL) { \
    snprintf(wq_tls_why, sizeof wq_tls_why, "TLS: OpenSSL symbol %s not found", sym); \
    return -1; \
  }

static int wq_tls_load_now(void) {
  void* s = NULL;
  void* c = NULL;
  const char* env_s = getenv("WIREQUILL_LIBSSL");
  if (env_s == NULL || *env_s == 0) {
    env_s = getenv("BEND_LIBSSL");
  }
  const char* env_c = getenv("WIREQUILL_LIBCRYPTO");
  if (env_c == NULL || *env_c == 0) {
    env_c = getenv("BEND_LIBCRYPTO");
  }
  if (env_s != NULL && *env_s != 0 && env_c != NULL && *env_c != 0) {
    wq_tls_open_pair(env_s, env_c, &s, &c);
  } else if (env_s != NULL && *env_s != 0) {
    s = dlopen(env_s, RTLD_NOW | RTLD_LOCAL);
    c = s;
  }
  static const char* const pairs[][2] = {
    { "libssl.so.3", "libcrypto.so.3" },
    { "libssl.so.4", "libcrypto.so.4" },
    { "libssl.so.1.1", "libcrypto.so.1.1" },
    { "libssl.so", "libcrypto.so" },
    { "/opt/homebrew/opt/openssl@3/lib/libssl.3.dylib", "/opt/homebrew/opt/openssl@3/lib/libcrypto.3.dylib" },
    { "/usr/local/opt/openssl@3/lib/libssl.3.dylib", "/usr/local/opt/openssl@3/lib/libcrypto.3.dylib" },
    { "libssl.3.dylib", "libcrypto.3.dylib" },
    { "libssl.4.dylib", "libcrypto.4.dylib" },
    { "libssl.1.1.dylib", "libcrypto.1.1.dylib" },
    { "libssl.dylib", "libcrypto.dylib" },
    { NULL, NULL }
  };
  for (u32 i = 0; s == NULL && pairs[i][0] != NULL; i += 1) {
    wq_tls_open_pair(pairs[i][0], pairs[i][1], &s, &c);
  }
  if (s == NULL || c == NULL) {
    snprintf(wq_tls_why, sizeof wq_tls_why,
      "TLS: OpenSSL not found (set WIREQUILL_LIBSSL and WIREQUILL_LIBCRYPTO)");
    return -1;
  }
  WQ_TLS_SYM(s, init_ssl, "OPENSSL_init_ssl");
  WQ_TLS_SYM(s, client_method, "TLS_client_method");
  WQ_TLS_SYM(s, server_method, "TLS_server_method");
  WQ_TLS_SYM(s, ctx_new, "SSL_CTX_new");
  WQ_TLS_SYM(s, ctx_free, "SSL_CTX_free");
  WQ_TLS_SYM(s, ctx_ctrl, "SSL_CTX_ctrl");
  WQ_TLS_SYM(s, ctx_set_verify, "SSL_CTX_set_verify");
  WQ_TLS_SYM(s, ctx_default_paths, "SSL_CTX_set_default_verify_paths");
  WQ_TLS_SYM(s, ctx_cert_store, "SSL_CTX_get_cert_store");
  WQ_TLS_SYM(s, ctx_use_cert, "SSL_CTX_use_certificate");
  WQ_TLS_SYM(s, ctx_use_key, "SSL_CTX_use_PrivateKey");
  WQ_TLS_SYM(s, ctx_check_key, "SSL_CTX_check_private_key");
  WQ_TLS_SYM(s, ctx_set_alpn_protos, "SSL_CTX_set_alpn_protos");
  WQ_TLS_SYM(s, ctx_set_alpn_select_cb, "SSL_CTX_set_alpn_select_cb");
  WQ_TLS_SYM(s, ctx_set_options, "SSL_CTX_set_options");
  *(void**)&wq_tls.ctx_add_client_ca = dlsym(s, "SSL_CTX_add_client_CA");
  WQ_TLS_SYM(s, select_next_proto, "SSL_select_next_proto");
  WQ_TLS_SYM(s, get0_alpn_selected, "SSL_get0_alpn_selected");
  WQ_TLS_SYM(s, ssl_new, "SSL_new");
  WQ_TLS_SYM(s, ssl_free, "SSL_free");
  WQ_TLS_SYM(s, ssl_set_fd, "SSL_set_fd");
  WQ_TLS_SYM(s, ssl_set_rfd, "SSL_set_rfd");
  WQ_TLS_SYM(s, ssl_set_wfd, "SSL_set_wfd");
  WQ_TLS_SYM(s, ssl_ctrl, "SSL_ctrl");
  WQ_TLS_SYM(s, ssl_set1_host, "SSL_set1_host");
  WQ_TLS_SYM(s, ssl_get0_param, "SSL_get0_param");
  WQ_TLS_SYM(s, ssl_connect, "SSL_connect");
  WQ_TLS_SYM(s, ssl_accept, "SSL_accept");
  WQ_TLS_SYM(s, ssl_read, "SSL_read");
  WQ_TLS_SYM(s, ssl_write, "SSL_write");
  WQ_TLS_SYM(s, ssl_get_error, "SSL_get_error");
  WQ_TLS_SYM(s, ssl_shutdown, "SSL_shutdown");
  WQ_TLS_SYM(s, ssl_verify_result, "SSL_get_verify_result");
  WQ_TLS_SYM(c, param_set_ip, "X509_VERIFY_PARAM_set1_ip_asc");
  WQ_TLS_SYM(c, param_set_hostflags, "X509_VERIFY_PARAM_set_hostflags");
  WQ_TLS_SYM(c, verify_text, "X509_verify_cert_error_string");
  WQ_TLS_SYM(c, store_add_cert, "X509_STORE_add_cert");
  WQ_TLS_SYM(c, bio_new_mem, "BIO_new_mem_buf");
  WQ_TLS_SYM(c, bio_free, "BIO_free");
  WQ_TLS_SYM(c, pem_read_x509, "PEM_read_bio_X509");
  WQ_TLS_SYM(c, x509_free, "X509_free");
  WQ_TLS_SYM(c, pem_read_key, "PEM_read_bio_PrivateKey");
  WQ_TLS_SYM(c, pkey_free, "EVP_PKEY_free");
  WQ_TLS_SYM(c, err_get, "ERR_get_error");
  WQ_TLS_SYM(c, err_text, "ERR_error_string_n");
  WQ_TLS_SYM(c, err_clear, "ERR_clear_error");
  wq_tls.init_ssl(0, NULL);
  return 1;
}

static int wq_tls_load(void) {
  pthread_mutex_lock(&wq_tls_lock);
  if (wq_tls_state == 0) {
    wq_tls_state = wq_tls_load_now();
  }
  int r = wq_tls_state;
  pthread_mutex_unlock(&wq_tls_lock);
  return r;
}

static void wq_tls_err_msg(char* dst, size_t cap, const char* prefix) {
  char detail[200] = "";
  if (wq_tls_state == 1) {
    unsigned long err = wq_tls.err_get();
    if (err != 0) {
      wq_tls.err_text(err, detail, sizeof detail);
    }
    wq_tls.err_clear();
  }
  snprintf(dst, cap, "%s%s%s", prefix, *detail ? ": " : "", detail);
}

static int wq_alpn_pack(const char* list, u64 len, unsigned char* out, unsigned int* out_len, unsigned int max) {
  *out_len = 0;
  if (len == 0) {
    return 1;
  }
  u64 start = 0;
  for (u64 i = 0; i <= len; i += 1) {
    if (i < len && list[i] != ',') {
      continue;
    }
    u64 plen = i - start;
    if (plen == 0 || plen > 255 || *out_len + 1 + plen > max) {
      return 0;
    }
    out[(*out_len)++] = (unsigned char)plen;
    memcpy(out + *out_len, list + start, plen);
    *out_len += (unsigned int)plen;
    start = i + 1;
  }
  return 1;
}

static int wq_tls_add_ca_pem(void* ctx, const char* pem, int add_client_ca) {
  void* bio = wq_tls.bio_new_mem(pem, -1);
  if (bio == NULL) {
    return 0;
  }
  void* store = wq_tls.ctx_cert_store(ctx);
  int count = 0;
  for (void* x; (x = wq_tls.pem_read_x509(bio, NULL, NULL, NULL)) != NULL; count += 1) {
    wq_tls.store_add_cert(store, x);
    if (add_client_ca && wq_tls.ctx_add_client_ca != NULL) {
      wq_tls.ctx_add_client_ca(ctx, x);
    }
    wq_tls.x509_free(x);
  }
  wq_tls.err_clear();
  wq_tls.bio_free(bio);
  return count;
}

static int wq_tls_use_cert_key(void* ctx, const char* cert_pem, const char* key_pem) {
  void* bio = wq_tls.bio_new_mem(cert_pem, -1);
  if (bio == NULL) {
    return 0;
  }
  void* leaf = wq_tls.pem_read_x509(bio, NULL, NULL, NULL);
  int ok = leaf != NULL && wq_tls.ctx_use_cert(ctx, leaf) == 1;
  if (leaf != NULL) {
    wq_tls.x509_free(leaf);
  }
  for (void* chain; ok && (chain = wq_tls.pem_read_x509(bio, NULL, NULL, NULL)) != NULL;) {
    if (wq_tls.ctx_ctrl(ctx, WQ_SSL_CTRL_EXTRA_CHAIN, 0, chain) != 1) {
      wq_tls.x509_free(chain);
      ok = 0;
    }
  }
  wq_tls.err_clear();
  wq_tls.bio_free(bio);
  if (!ok) {
    return 0;
  }
  bio = wq_tls.bio_new_mem(key_pem, -1);
  if (bio == NULL) {
    return 0;
  }
  void* pkey = wq_tls.pem_read_key(bio, NULL, NULL, NULL);
  ok = pkey != NULL && wq_tls.ctx_use_key(ctx, pkey) == 1 && wq_tls.ctx_check_key(ctx) == 1;
  if (pkey != NULL) {
    wq_tls.pkey_free(pkey);
  }
  wq_tls.bio_free(bio);
  return ok;
}

static int wq_tls_is_ip(const char* host) {
  unsigned char buf[16];
  return inet_pton(AF_INET, host, buf) == 1 || inet_pton(AF_INET6, host, buf) == 1;
}

static int wq_tls_alpn_select_cb(void* ssl, const unsigned char** out, unsigned char* outlen,
                                 const unsigned char* in, unsigned int inlen, void* arg) {
  (void)ssl;
  const WqTlsSlot* slot = (const WqTlsSlot*)arg;
  unsigned char* chosen = NULL;
  unsigned char chosen_len = 0;
  if (wq_tls.select_next_proto(&chosen, &chosen_len, slot->alpn_protos, slot->alpn_len, in, inlen) == WQ_OPENSSL_NPN_NEGOTIATED) {
    *out = chosen;
    *outlen = chosen_len;
    return WQ_SSL_TLSEXT_ERR_OK;
  }
  return WQ_SSL_TLSEXT_ERR_ALERT_FATAL;
}

typedef struct {
  WqTlsSlot* slot;
  int        is_server;
  int        verify_peer;
} WqHandshake;

static Term wq_tls_hs_fail(Env e, IoWork* w, u32 code, const char* msg) {
  WqHandshake* hs = (WqHandshake*)w->data;
  wq_tls_free_slot_obj(hs->slot);
  free(hs);
  return io_fail(e, code, msg);
}

static Term wq_tls_hs_more(Env e, IoWork* w) {
  WqHandshake* hs = (WqHandshake*)w->data;
  WqTlsSlot* slot = hs->slot;
  int ret = hs->is_server ? wq_tls.ssl_accept(slot->ssl) : wq_tls.ssl_connect(slot->ssl);
  if (ret == 1) {
    if (hs->verify_peer) {
      long vr = wq_tls.ssl_verify_result(slot->ssl);
      if (vr != 0) {
        char msg[256];
        snprintf(msg, sizeof msg, "TLS certificate verification failed: %s", wq_tls.verify_text(vr));
        return wq_tls_hs_fail(e, w, EPERM, msg);
      }
    }
    const unsigned char* ad = NULL;
    unsigned int an = 0;
    wq_tls.get0_alpn_selected(slot->ssl, &ad, &an);
    slot->refs = 1;
    int id = wq_tls_alloc_slot(slot);
    if (id < 0) {
      return wq_tls_hs_fail(e, w, EMFILE, "TLS: too many active TLS connections");
    }
    Term alpn_str = (ad != NULL && an > 0) ? io_str(e, (const char*)ad, (u64)an) : io_str(e, "", 0);
    free(hs);
    return io_done(e, io_tup(e, (Term)(u32)id, alpn_str));
  }
  int k = wq_tls.ssl_get_error(slot->ssl, ret);
  if (k == WQ_SSL_ERROR_WANT_READ || k == WQ_SSL_ERROR_WANT_WRITE) {
    if (!wq_past_deadline(w->time)) {
      return io_wait_on(w, slot->rfd, k == WQ_SSL_ERROR_WANT_READ ? POLLIN : POLLOUT, w->time, wq_tls_hs_more);
    }
    wq_tls.err_clear();
    return wq_tls_hs_fail(e, w, ETIMEDOUT, "TLS: handshake timed out");
  }
  long vr = wq_tls.ssl_verify_result(slot->ssl);
  char msg[320];
  if (hs->verify_peer && vr != 0) {
    snprintf(msg, sizeof msg, "TLS certificate verification failed: %s", wq_tls.verify_text(vr));
    wq_tls.err_clear();
    return wq_tls_hs_fail(e, w, EPERM, msg);
  }
  wq_tls_err_msg(msg, sizeof msg, "TLS: handshake failed");
  return wq_tls_hs_fail(e, w, EPROTO, msg);
}

#endif // TLS shared block

#ifdef CID(Transport.tls_connect)
// Transport.tls_connect(sock, host, ca_pem, cert_pem, key_pem, alpn, timeout_ms)
Term wq_tls_connect_run(Env e, Term* f, IoWork* w) {
  wq_ignore_sigpipe();
  int fd = (int)io_hand_v(f[0]);
  u64 hn = 0, cn = 0, certn = 0, keyn = 0, an = 0;
  char* host = io_cstr(e, f[1], &hn);
  char* ca   = io_cstr(e, f[2], &cn);
  char* cert = io_cstr(e, f[3], &certn);
  char* key  = io_cstr(e, f[4], &keyn);
  char* alpn = io_cstr(e, f[5], &an);
  u32   ms   = (u32)f[6];

  if (fd < 0) {
    free(host); free(ca); free(cert); free(key); free(alpn);
    return io_fail(e, EBADF, "TLS: invalid socket");
  }
  fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK);
  wq_tune_socket(fd);

  if (wq_tls_load() != 1) {
    close(fd);
    free(host); free(ca); free(cert); free(key); free(alpn);
    return io_fail(e, ENOTSUP, wq_tls_why);
  }

  WqTlsSlot* slot = io_mem(calloc(1, sizeof *slot));
  slot->rfd = fd;
  slot->wfd = -1;

  const char* fail_why = NULL;
  u32 fail_code = EINVAL;
  char msg[320] = "";

  if (hn == 0 || memchr(host, 0, (size_t)hn) != NULL) {
    fail_why = "TLS: server hostname required";
  } else if (!wq_alpn_pack(alpn, an, slot->alpn_protos, &slot->alpn_len, sizeof slot->alpn_protos)) {
    fail_why = "TLS: invalid ALPN protocol list";
  } else {
    int wfd = fcntl(fd, F_DUPFD_CLOEXEC, 0);
    if (wfd < 0) {
      fail_code = (u32)errno;
      fail_why = "TLS: dup socket failed";
    } else {
      slot->wfd = wfd;
    }
  }
  if (fail_why == NULL) {
    void* ctx = wq_tls.ctx_new(wq_tls.client_method());
    if (ctx == NULL) {
      fail_code = ENOMEM;
      wq_tls_err_msg(msg, sizeof msg, "TLS: SSL_CTX_new");
      fail_why = msg;
    } else {
      slot->ctx = ctx;
      wq_tls.ctx_ctrl(ctx, WQ_SSL_CTRL_MIN_PROTO, WQ_TLS1_2_VERSION, NULL);
      wq_tls.ctx_ctrl(ctx, WQ_SSL_CTRL_MODE,
        WQ_SSL_MODE_PARTIAL_WRITE | WQ_SSL_MODE_MOVING_WRITE | WQ_SSL_MODE_AUTO_RETRY, NULL);
      wq_tls.ctx_set_options(ctx, WQ_SSL_OP_NO_RENEGOTIATION);
      wq_tls.ctx_set_verify(ctx, WQ_SSL_VERIFY_PEER, NULL);
      if (slot->alpn_len > 0) {
        if (wq_tls.ctx_set_alpn_protos(ctx, slot->alpn_protos, slot->alpn_len) != 0) {
          fail_code = EPROTO;
          fail_why = "TLS: SSL_CTX_set_alpn_protos failed";
        }
      }
      if (fail_why == NULL) {
        if (cn == 0) {
          wq_tls.ctx_default_paths(ctx);
        } else if (wq_tls_add_ca_pem(ctx, ca, 0) == 0) {
          fail_why = "TLS: no valid CA certificate in PEM bundle";
        }
      }
      if (fail_why == NULL && (certn > 0 || keyn > 0)) {
        if (certn == 0 || keyn == 0 || !wq_tls_use_cert_key(ctx, cert, key)) {
          wq_tls_err_msg(msg, sizeof msg, "TLS: invalid client certificate or key");
          fail_why = msg;
        }
      }
      if (fail_why == NULL) {
        slot->ssl = wq_tls.ssl_new(ctx);
        if (slot->ssl == NULL) {
          fail_code = ENOMEM;
          wq_tls_err_msg(msg, sizeof msg, "TLS: SSL_new");
          fail_why = msg;
        } else {
          wq_tls.ssl_set_rfd(slot->ssl, slot->rfd);
          wq_tls.ssl_set_wfd(slot->ssl, slot->wfd);
          void* param = wq_tls.ssl_get0_param(slot->ssl);
          wq_tls.param_set_hostflags(param, WQ_X509_NEVER_CHECK_SUBJECT);
          int host_ok = 0;
          if (wq_tls_is_ip(host)) {
            host_ok = wq_tls.param_set_ip(param, host) == 1;
          } else {
            wq_tls.ssl_ctrl(slot->ssl, WQ_SSL_CTRL_SNI, 0, host);
            host_ok = wq_tls.ssl_set1_host(slot->ssl, host) == 1;
          }
          if (!host_ok) {
            fail_why = "TLS: failed to configure hostname verification";
          }
        }
      }
    }
  }

  free(host); free(ca); free(cert); free(key); free(alpn);
  if (fail_why != NULL) {
    wq_tls_free_slot_obj(slot);
    return io_fail(e, fail_code, fail_why);
  }
  WqHandshake* hs = io_mem(calloc(1, sizeof *hs));
  hs->slot = slot;
  hs->is_server = 0;
  hs->verify_peer = 1;
  w->data = (char*)hs;
  w->time = wq_deadline(ms == 0 ? 30000 : ms);
  return wq_tls_hs_more(e, w);
}

static void __attribute__((constructor)) wq_tls_connect_use(void) {
  io_eff(CID(Transport.tls_connect), wq_tls_connect_run);
}
#endif

#ifdef CID(Transport.tls_accept)
// Transport.tls_accept(sock, cert_pem, key_pem, client_ca_pem, require_client_cert, alpn, timeout_ms)
Term wq_tls_accept_run(Env e, Term* f, IoWork* w) {
  wq_ignore_sigpipe();
  int fd = (int)io_hand_v(f[0]);
  u64 certn = 0, keyn = 0, can = 0, an = 0;
  char* cert = io_cstr(e, f[1], &certn);
  char* key  = io_cstr(e, f[2], &keyn);
  char* ca   = io_cstr(e, f[3], &can);
  u32   req_client = (u32)f[4];
  char* alpn = io_cstr(e, f[5], &an);
  u32   ms   = (u32)f[6];

  if (fd < 0) {
    free(cert); free(key); free(ca); free(alpn);
    return io_fail(e, EBADF, "TLS: invalid socket");
  }
  fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK);
  wq_tune_socket(fd);

  if (wq_tls_load() != 1) {
    close(fd);
    free(cert); free(key); free(ca); free(alpn);
    return io_fail(e, ENOTSUP, wq_tls_why);
  }

  WqTlsSlot* slot = io_mem(calloc(1, sizeof *slot));
  slot->rfd = fd;
  slot->wfd = -1;

  const char* fail_why = NULL;
  u32 fail_code = EINVAL;
  char msg[320] = "";

  if (certn == 0 || keyn == 0) {
    fail_why = "TLS: server certificate and key required";
  } else if (!wq_alpn_pack(alpn, an, slot->alpn_protos, &slot->alpn_len, sizeof slot->alpn_protos)) {
    fail_why = "TLS: invalid server ALPN protocol list";
  } else {
    int wfd = fcntl(fd, F_DUPFD_CLOEXEC, 0);
    if (wfd < 0) {
      fail_code = (u32)errno;
      fail_why = "TLS: dup socket failed";
    } else {
      slot->wfd = wfd;
    }
  }
  if (fail_why == NULL) {
    void* ctx = wq_tls.ctx_new(wq_tls.server_method());
    if (ctx == NULL) {
      fail_code = ENOMEM;
      wq_tls_err_msg(msg, sizeof msg, "TLS: SSL_CTX_new");
      fail_why = msg;
    } else {
      slot->ctx = ctx;
      wq_tls.ctx_ctrl(ctx, WQ_SSL_CTRL_MIN_PROTO, WQ_TLS1_2_VERSION, NULL);
      wq_tls.ctx_ctrl(ctx, WQ_SSL_CTRL_MODE,
        WQ_SSL_MODE_PARTIAL_WRITE | WQ_SSL_MODE_MOVING_WRITE | WQ_SSL_MODE_AUTO_RETRY, NULL);
      wq_tls.ctx_set_options(ctx, WQ_SSL_OP_NO_RENEGOTIATION);
      if (!wq_tls_use_cert_key(ctx, cert, key)) {
        wq_tls_err_msg(msg, sizeof msg, "TLS: invalid server certificate or key");
        fail_why = msg;
      } else if (req_client != 0) {
        if (can == 0 || wq_tls_add_ca_pem(ctx, ca, 1) == 0) {
          fail_why = "TLS: mTLS enabled but client CA PEM bundle has no valid certificates";
        } else {
          wq_tls.ctx_set_verify(ctx, WQ_SSL_VERIFY_PEER | WQ_SSL_VERIFY_FAIL_NO_CERT, NULL);
        }
      }
      if (fail_why == NULL && slot->alpn_len > 0) {
        wq_tls.ctx_set_alpn_select_cb(ctx, wq_tls_alpn_select_cb, slot);
      }
      if (fail_why == NULL) {
        slot->ssl = wq_tls.ssl_new(ctx);
        if (slot->ssl == NULL) {
          fail_code = ENOMEM;
          wq_tls_err_msg(msg, sizeof msg, "TLS: SSL_new");
          fail_why = msg;
        } else {
          wq_tls.ssl_set_rfd(slot->ssl, slot->rfd);
          wq_tls.ssl_set_wfd(slot->ssl, slot->wfd);
        }
      }
    }
  }

  free(cert); free(key); free(ca); free(alpn);
  if (fail_why != NULL) {
    wq_tls_free_slot_obj(slot);
    return io_fail(e, fail_code, fail_why);
  }
  WqHandshake* hs = io_mem(calloc(1, sizeof *hs));
  hs->slot = slot;
  hs->is_server = 1;
  hs->verify_peer = req_client != 0 ? 1 : 0;
  w->data = (char*)hs;
  w->time = wq_deadline(ms == 0 ? 30000 : ms);
  return wq_tls_hs_more(e, w);
}

static void __attribute__((constructor)) wq_tls_accept_use(void) {
  io_eff(CID(Transport.tls_accept), wq_tls_accept_run);
}
#endif

#ifdef CID(Transport.tls_dup)
Term wq_tls_dup_run(Env e, Term* f, IoWork* w) {
  (void)w;
  u32 id = (u32)f[0];
  WqTlsSlot* slot = wq_tls_get(id);
  if (slot == NULL) {
    return io_fail(e, EBADF, "TLS: invalid connection handle");
  }
  slot->refs += 1;
  return io_done(e, (Term)id);
}

static void __attribute__((constructor)) wq_tls_dup_use(void) {
  io_eff(CID(Transport.tls_dup), wq_tls_dup_run);
}
#endif

#if defined(CID(Transport.tls_recv)) && defined(CID(Con))
static Term wq_tls_recv_more(Env e, IoWork* w) {
  u32 id = (u32)w->hand;
  WqTlsSlot* slot = wq_tls_get(id);
  if (slot == NULL || slot->ssl == NULL) {
    free(w->data);
    return io_fail(e, EBADF, "TLS: connection closed");
  }
  errno = 0;
  int n = wq_tls.ssl_read(slot->ssl, w->data, (int)w->size);
  if (n > 0) {
    Term out = io_done(e, io_box(e, CID(Some), io_list(e, w->data, (u64)n)));
    free(w->data);
    return out;
  }
  int err = wq_tls.ssl_get_error(slot->ssl, n);
  if (err == WQ_SSL_ERROR_WANT_READ || err == WQ_SSL_ERROR_WANT_WRITE) {
    if (slot->closed) {
      free(w->data);
      return io_done(e, term_pak(CID(None), 0));
    }
    return io_wait_on(w, slot->rfd, err == WQ_SSL_ERROR_WANT_READ ? POLLIN : POLLOUT, 0, wq_tls_recv_more);
  }
  wq_tls.err_clear();
  free(w->data);
  if (err == WQ_SSL_ERROR_ZERO_RETURN || slot->closed || (err == 5 && errno == 0)) {
    return io_done(e, term_pak(CID(None), 0));
  }
  return io_fail(e, errno != 0 && errno != EAGAIN ? (u32)errno : ECONNRESET, "TLS read failed");
}

Term wq_tls_recv_run(Env e, Term* f, IoWork* w) {
  u32 id = (u32)f[0];
  u32 max = (u32)f[1];
  WqTlsSlot* slot = wq_tls_get(id);
  if (slot == NULL) {
    return io_fail(e, EBADF, "TLS: invalid connection handle");
  }
  w->hand = (intptr_t)id;
  w->size = max == 0 ? 16384 : (max > (1u << 20) ? (1u << 20) : max);
  w->data = io_mem(malloc((size_t)w->size));
  return wq_tls_recv_more(e, w);
}

static void __attribute__((constructor)) wq_tls_recv_use(void) {
  io_eff(CID(Transport.tls_recv), wq_tls_recv_run);
}
#endif

#if defined(CID(Transport.tls_send)) && defined(CID(Con))
static Term wq_tls_send_more(Env e, IoWork* w) {
  u32 id = (u32)w->hand;
  WqTlsSlot* slot = wq_tls_get(id);
  u32 code = 0;
  while ((u64)w->made < w->size) {
    if (slot == NULL || slot->ssl == NULL || slot->closed) {
      code = EPIPE;
      break;
    }
    u64 left = w->size - (u64)w->made;
    int cap = left > INT32_MAX ? INT32_MAX : (int)left;
    errno = 0;
    int n = wq_tls.ssl_write(slot->ssl, w->data + w->made, cap);
    if (n > 0) {
      w->made += n;
      continue;
    }
    int err = wq_tls.ssl_get_error(slot->ssl, n);
    if (err == WQ_SSL_ERROR_WANT_READ || err == WQ_SSL_ERROR_WANT_WRITE) {
      return io_wait_on(w, slot->wfd, err == WQ_SSL_ERROR_WANT_READ ? POLLIN : POLLOUT, 0, wq_tls_send_more);
    }
    wq_tls.err_clear();
    code = errno != 0 && errno != EAGAIN ? (u32)errno : EPIPE;
    break;
  }
  free(w->data);
  return code == 0 ? io_done(e, term_pak(CID(Unit), 0)) : io_fail(e, code, "TLS write failed");
}

Term wq_tls_send_run(Env e, Term* f, IoWork* w) {
  u32 id = (u32)f[0];
  WqTlsSlot* slot = wq_tls_get(id);
  bool bad = false;
  u64 n = 0;
  unsigned char* buf = wq_bytes_from_list(e, f[1], &n, &bad);
  if (bad) {
    return io_fail(e, EINVAL, "TLS: byte value exceeds 255");
  }
  if (slot == NULL) {
    free(buf);
    return io_fail(e, EBADF, "TLS: invalid connection handle");
  }
  w->hand = (intptr_t)id;
  w->data = (char*)buf;
  w->size = n;
  w->made = 0;
  return wq_tls_send_more(e, w);
}

static void __attribute__((constructor)) wq_tls_send_use(void) {
  io_eff(CID(Transport.tls_send), wq_tls_send_run);
}
#endif

#ifdef CID(Transport.tls_shutdown)
Term wq_tls_shutdown_run(Env e, Term* f, IoWork* w) {
  (void)w;
  u32 id = (u32)f[0];
  WqTlsSlot* slot = wq_tls_get(id);
  if (slot != NULL) {
    slot->closed = 1;
    if (slot->ssl != NULL) {
      wq_tls.ssl_shutdown(slot->ssl);
      wq_tls.err_clear();
    }
    if (slot->wfd >= 0) {
      shutdown(slot->wfd, SHUT_RDWR);
    }
  }
  return term_pak(CID(Unit), 0);
}

static void __attribute__((constructor)) wq_tls_shutdown_use(void) {
  io_eff(CID(Transport.tls_shutdown), wq_tls_shutdown_run);
}
#endif

#ifdef CID(Transport.tls_release)
Term wq_tls_release_run(Env e, Term* f, IoWork* w) {
  (void)w;
  u32 id = (u32)f[0];
  WqTlsSlot* slot = wq_tls_get(id);
  if (slot != NULL) {
    slot->refs -= 1;
    if (slot->refs <= 0) {
      wq_tls_slots[id] = NULL;
      wq_tls_free_slot_obj(slot);
    }
  }
  return term_pak(CID(Unit), 0);
}

static void __attribute__((constructor)) wq_tls_release_use(void) {
  io_eff(CID(Transport.tls_release), wq_tls_release_run);
}
#endif

// ============================================================================
// Gzip compression & decompression (RFC 1952) via dlopen libz
// ============================================================================

#if (defined(CID(Transport.gzip_compress)) || defined(CID(Transport.gzip_decompress))) && defined(CID(Con))

typedef struct {
  const unsigned char* next_in;
  unsigned int         avail_in;
  unsigned long        total_in;
  unsigned char*       next_out;
  unsigned int         avail_out;
  unsigned long        total_out;
  const char*          msg;
  void*                state;
  void*                zalloc;
  void*                zfree;
  void*                opaque;
  int                  data_type;
  unsigned long        adler;
  unsigned long        reserved;
} WqZStream;

typedef struct {
  int   state; // 0 untried, 1 loaded, -1 missing
  void* handle;
  const char* (*zlibVersion)(void);
  int (*deflateInit2_)(WqZStream*, int, int, int, int, int, const char*, int);
  int (*deflate)(WqZStream*, int);
  int (*deflateEnd)(WqZStream*);
  int (*inflateInit2_)(WqZStream*, int, const char*, int);
  int (*inflate)(WqZStream*, int);
  int (*inflateEnd)(WqZStream*);
} WqZLib;

static WqZLib          wq_zlib;
static pthread_mutex_t wq_zlib_lock = PTHREAD_MUTEX_INITIALIZER;

#define WQ_Z_SYM(h, name) ((*(void**)&wq_zlib.name = dlsym(h, #name)) != NULL)

static int wq_zlib_load(void) {
  pthread_mutex_lock(&wq_zlib_lock);
  if (wq_zlib.state == 0) {
    static const char* const names[] = {
      "libz.so.1", "libz.so", "libz.1.dylib", "/usr/lib/libz.1.dylib", NULL
    };
    void* h = NULL;
    const char* env = getenv("WIREQUILL_LIBZ");
    if (env != NULL && *env != 0) {
      h = dlopen(env, RTLD_NOW | RTLD_LOCAL);
    }
    for (u32 i = 0; h == NULL && names[i] != NULL; i += 1) {
      h = dlopen(names[i], RTLD_NOW | RTLD_LOCAL);
    }
    if (h != NULL && WQ_Z_SYM(h, zlibVersion) && WQ_Z_SYM(h, deflateInit2_) &&
        WQ_Z_SYM(h, deflate) && WQ_Z_SYM(h, deflateEnd) &&
        WQ_Z_SYM(h, inflateInit2_) && WQ_Z_SYM(h, inflate) && WQ_Z_SYM(h, inflateEnd)) {
      wq_zlib.handle = h;
      wq_zlib.state = 1;
    } else {
      wq_zlib.state = -1;
    }
  }
  int ok = wq_zlib.state == 1;
  pthread_mutex_unlock(&wq_zlib_lock);
  return ok;
}

#endif // gzip shared

#if defined(CID(Transport.gzip_compress)) && defined(CID(Con))
Term wq_gzip_compress_run(Env e, Term* f, IoWork* w) {
  (void)w;
  bool bad = false;
  u64 in_len = 0;
  unsigned char* in_buf = wq_bytes_from_list(e, f[0], &in_len, &bad);
  if (bad) {
    return io_fail(e, EINVAL, "gzip: byte value exceeds 255");
  }
  if (!wq_zlib_load()) {
    free(in_buf);
    return io_fail(e, ENOTSUP, "gzip: zlib (libz) not found");
  }
  WqZStream zs;
  memset(&zs, 0, sizeof zs);
  // windowBits = 15 + 16 => RFC 1952 gzip header & CRC-32 trailer.
  if (wq_zlib.deflateInit2_(&zs, -1, 8, 15 + 16, 8, 0, wq_zlib.zlibVersion(), (int)sizeof zs) != 0) {
    free(in_buf);
    return io_fail(e, ENOMEM, "gzip: deflateInit2 failed");
  }
  size_t cap = (size_t)in_len + (size_t)(in_len / 100) + 64;
  if (cap < 256) {
    cap = 256;
  }
  unsigned char* out = malloc(cap);
  if (out == NULL) {
    wq_zlib.deflateEnd(&zs);
    free(in_buf);
    return io_fail(e, ENOMEM, NULL);
  }
  zs.next_in = in_buf;
  zs.avail_in = (unsigned int)in_len;
  size_t used = 0;
  int rc = 0;
  for (;;) {
    if (used == cap) {
      size_t ncap = cap * 2;
      unsigned char* p = realloc(out, ncap);
      if (p == NULL) {
        rc = -4;
        break;
      }
      out = p;
      cap = ncap;
    }
    zs.next_out = out + used;
    size_t avail = cap - used;
    zs.avail_out = avail > 0x40000000u ? 0x40000000u : (unsigned int)avail;
    unsigned int before = zs.avail_out;
    rc = wq_zlib.deflate(&zs, 4); // Z_FINISH
    used += (size_t)(before - zs.avail_out);
    if (rc == 1) { // Z_STREAM_END
      break;
    }
    if (rc != 0 && rc != -5) {
      break;
    }
  }
  wq_zlib.deflateEnd(&zs);
  free(in_buf);
  Term res = rc == 1
    ? io_done(e, io_list(e, (const char*)out, (u64)used))
    : io_fail(e, rc == -4 ? ENOMEM : EIO, "gzip: compression failed");
  free(out);
  return res;
}

static void __attribute__((constructor)) wq_gzip_compress_use(void) {
  io_eff(CID(Transport.gzip_compress), wq_gzip_compress_run);
}
#endif

#if defined(CID(Transport.gzip_decompress)) && defined(CID(Con))
Term wq_gzip_decompress_run(Env e, Term* f, IoWork* w) {
  (void)w;
  bool bad = false;
  u64 in_len = 0;
  unsigned char* in_buf = wq_bytes_from_list(e, f[0], &in_len, &bad);
  u32 max_bytes = (u32)f[1];
  if (bad) {
    return io_fail(e, EINVAL, "gzip: byte value exceeds 255");
  }
  if (!wq_zlib_load()) {
    free(in_buf);
    return io_fail(e, ENOTSUP, "gzip: zlib (libz) not found");
  }
  if (in_len == 0) {
    free(in_buf);
    return io_fail(e, EILSEQ, "gzip: empty compressed payload");
  }
  WqZStream zs;
  memset(&zs, 0, sizeof zs);
  // windowBits = 15 + 16 => strictly RFC 1952 gzip decoding.
  if (wq_zlib.inflateInit2_(&zs, 15 + 16, wq_zlib.zlibVersion(), (int)sizeof zs) != 0) {
    free(in_buf);
    return io_fail(e, ENOMEM, "gzip: inflateInit2 failed");
  }
  u64 limit = (u64)max_bytes;
  size_t cap = (size_t)in_len * 4 + 256;
  if (cap > (size_t)limit + 1) {
    cap = (size_t)limit + 1;
  }
  if (cap < 256) {
    cap = 256;
  }
  unsigned char* out = malloc(cap);
  if (out == NULL) {
    wq_zlib.inflateEnd(&zs);
    free(in_buf);
    return io_fail(e, ENOMEM, NULL);
  }
  zs.next_in = in_buf;
  zs.avail_in = (unsigned int)in_len;
  size_t used = 0;
  int rc = 0;
  u32 err_code = 0;
  const char* err_why = NULL;
  for (;;) {
    if ((u64)used > limit) {
      err_code = EFBIG;
      err_why = "gzip: decompressed message exceeds max receive size";
      break;
    }
    if (used == cap) {
      u64 want = (u64)cap * 2;
      if (want > limit + 1) {
        want = limit + 1;
      }
      if (want <= (u64)cap) {
        err_code = EFBIG;
        err_why = "gzip: decompressed message exceeds max receive size";
        break;
      }
      unsigned char* p = realloc(out, (size_t)want);
      if (p == NULL) {
        err_code = ENOMEM;
        err_why = NULL;
        break;
      }
      out = p;
      cap = (size_t)want;
    }
    zs.next_out = out + used;
    size_t avail = cap - used;
    zs.avail_out = avail > 0x40000000u ? 0x40000000u : (unsigned int)avail;
    unsigned int before = zs.avail_out;
    rc = wq_zlib.inflate(&zs, 0); // Z_NO_FLUSH
    used += (size_t)(before - zs.avail_out);
    if ((u64)used > limit) {
      err_code = EFBIG;
      err_why = "gzip: decompressed message exceeds max receive size";
      break;
    }
    if (rc == 1) { // Z_STREAM_END
      if (zs.avail_in > 0) {
        err_code = EILSEQ;
        err_why = "gzip: unexpected trailing data after gzip stream";
      }
      break;
    }
    if (rc == -5 && zs.avail_in == 0) {
      err_code = EILSEQ;
      err_why = "gzip: truncated gzip stream";
      break;
    }
    if (rc != 0) {
      err_code = EILSEQ;
      err_why = zs.msg != NULL ? zs.msg : "gzip: corrupt gzip stream";
      break;
    }
  }
  wq_zlib.inflateEnd(&zs);
  free(in_buf);
  Term res = err_code != 0
    ? io_fail(e, err_code, err_why)
    : io_done(e, io_list(e, (const char*)out, (u64)used));
  free(out);
  return res;
}

static void __attribute__((constructor)) wq_gzip_decompress_use(void) {
  io_eff(CID(Transport.gzip_decompress), wq_gzip_decompress_run);
}
#endif

#endif // WIREQUILL_TRANSPORT_C
