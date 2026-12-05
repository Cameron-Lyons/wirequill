// Wirequill transport effects: JavaScript lane fallback.
// Native HTTP/2 + TLS + Unix socket transport runs on the native C lane (effs/transport.c).

const wq_native_only = (what) => io_fail(4000, `${what} requires the native Bend lane`);

io_eff(CID(Transport.unix_listen), (_path, _mode) => wq_native_only("Unix sockets"));
io_eff(CID(Transport.unix_connect), (_path) => wq_native_only("Unix sockets"));
io_eff(CID(Transport.tcp_listen), (_host, _port) => wq_native_only("Transport.tcp_listen"));
io_eff(CID(Transport.tcp_connect), (_host, _port, _ms) => wq_native_only("Transport.tcp_connect"));
io_eff(CID(Transport.dup), (fd) => io_tup(fd, wq_native_only("Transport.dup")));
io_eff(CID(Transport.shutdown), (fd) => fd);

io_eff(CID(Transport.tls_connect), () => wq_native_only("TLS (h2s)"));
io_eff(CID(Transport.tls_accept), () => wq_native_only("TLS (h2s)"));
io_eff(CID(Transport.tls_dup), () => wq_native_only("TLS (h2s)"));
io_eff(CID(Transport.tls_recv), () => wq_native_only("TLS (h2s)"));
io_eff(CID(Transport.tls_send), () => wq_native_only("TLS (h2s)"));
io_eff(CID(Transport.tls_shutdown), () => ({ $: CID(Unit) }));
io_eff(CID(Transport.tls_release), () => ({ $: CID(Unit) }));

io_eff(CID(Transport.gzip_compress), () => wq_native_only("gzip compression"));
io_eff(CID(Transport.gzip_decompress), () => wq_native_only("gzip decompression"));
