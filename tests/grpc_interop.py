#!/usr/bin/env python3
"""External bidirectional gRPC (h2c, h2s TLS/mTLS, gzip, *-bin/status-details,
>4 MiB message limits, multiplexed deadlines, GOAWAY, PING) and ProtoJSON
interoperability test between Wirequill (Bend) and Python grpcio / protobuf."""

from __future__ import annotations

import base64
import json
import math
import os
import queue
import select
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
from concurrent import futures
from pathlib import Path

import grpc
from google.protobuf import json_format

REPO_ROOT = Path(__file__).resolve().parent.parent
MAX_MSG_BYTES = 8 * 1024 * 1024
LARGE_PAYLOAD_LEN = 4608 * 1024  # 4.5 MiB (> 4 MiB default limit)


def find_free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return int(s.getsockname()[1])


def md_dict(md) -> dict[str, list[object]]:
    out: dict[str, list[object]] = {}
    for k, v in md:
        out.setdefault(k, []).append(v)
    return out


def context_authority(context: grpc.ServicerContext) -> str:
    ev = getattr(context, "_rpc_event", None)
    if ev is not None and getattr(ev, "call_details", None) is not None:
        host = ev.call_details.host
        if isinstance(host, bytes):
            return host.decode("utf-8", errors="replace")
        if isinstance(host, str):
            return host
    return ""


def generate_tls_certs(certs: Path) -> None:
    certs.mkdir(parents=True, exist_ok=True)
    (certs / "server.ext").write_text(
        "basicConstraints=CA:FALSE\n"
        "keyUsage=digitalSignature,keyEncipherment\n"
        "extendedKeyUsage=serverAuth\n"
        "subjectAltName=DNS:localhost,IP:127.0.0.1\n"
    )
    (certs / "client.ext").write_text(
        "basicConstraints=CA:FALSE\n"
        "keyUsage=digitalSignature\n"
        "extendedKeyUsage=clientAuth\n"
    )

    def ossl(*args: str) -> None:
        subprocess.run(
            ["openssl", *args],
            check=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=30,
        )

    ossl("req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1",
         "-nodes", "-days", "2", "-subj", "/CN=Wirequill Interop CA",
         "-keyout", str(certs / "ca.key"), "-out", str(certs / "ca.pem"))
    ossl("req", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1",
         "-nodes", "-subj", "/CN=localhost",
         "-keyout", str(certs / "server.key"), "-out", str(certs / "server.csr"))
    ossl("x509", "-req", "-in", str(certs / "server.csr"),
         "-CA", str(certs / "ca.pem"), "-CAkey", str(certs / "ca.key"), "-CAcreateserial",
         "-days", "2", "-extfile", str(certs / "server.ext"), "-out", str(certs / "server.pem"))
    ossl("req", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1",
         "-nodes", "-subj", "/CN=wirequill-client",
         "-keyout", str(certs / "client.key"), "-out", str(certs / "client.csr"))
    ossl("x509", "-req", "-in", str(certs / "client.csr"),
         "-CA", str(certs / "ca.pem"), "-CAkey", str(certs / "ca.key"), "-CAcreateserial",
         "-days", "2", "-extfile", str(certs / "client.ext"), "-out", str(certs / "client.pem"))
    ossl("req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1",
         "-nodes", "-days", "2", "-subj", "/CN=Untrusted CA",
         "-keyout", str(certs / "other_ca.key"), "-out", str(certs / "other_ca.pem"))
    ossl("req", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1",
         "-nodes", "-subj", "/CN=untrusted-client",
         "-keyout", str(certs / "other_client.key"), "-out", str(certs / "other_client.csr"))
    ossl("x509", "-req", "-in", str(certs / "other_client.csr"),
         "-CA", str(certs / "other_ca.pem"), "-CAkey", str(certs / "other_ca.key"), "-CAcreateserial",
         "-days", "2", "-extfile", str(certs / "client.ext"), "-out", str(certs / "other_client.pem"))


def compile_stubs(work: Path):
    fixtures_dir = work / "fixtures"
    py_out = work / "py_out"
    bend_out = work / "bend_out"
    fixtures_dir.mkdir()
    py_out.mkdir()
    bend_out.mkdir()

    bend = os.environ.get("BEND", "bend")
    protoc = os.environ.get("PROTOC", "protoc")

    subprocess.run([bend, "tests/fixtures.bend", str(fixtures_dir)], cwd=REPO_ROOT, check=True, timeout=60)

    # Generate Python protobuf & gRPC stubs with grpc_tools.protoc.
    for proto in ("echo.proto", "blob.proto"):
        subprocess.run(
            [
                sys.executable,
                "-m",
                "grpc_tools.protoc",
                f"-I{fixtures_dir}",
                f"--python_out={py_out}",
                f"--grpc_python_out={py_out}",
                str(fixtures_dir / proto),
            ],
            check=True,
            timeout=30,
        )
    for proto in ("common.proto", "field_options.proto", "fixture.proto", "types.proto", "wkt.proto"):
        subprocess.run(
            [
                sys.executable,
                "-m",
                "grpc_tools.protoc",
                f"-I{fixtures_dir}",
                f"--python_out={py_out}",
                str(fixtures_dir / proto),
            ],
            check=True,
            timeout=30,
        )

    # Build Wirequill if needed and generate Bend stubs.
    plugin = REPO_ROOT / "build" / "protoc-gen-wirequill"
    if not plugin.exists():
        subprocess.run([bend, "build.bend"], cwd=REPO_ROOT, check=True, timeout=180)

    subprocess.run(
        [
            protoc,
            f"--plugin={plugin}",
            f"-I{fixtures_dir}",
            f"--wirequill_out={bend_out}",
            "echo.proto",
            "blob.proto",
        ],
        cwd=REPO_ROOT,
        check=True,
        timeout=30,
    )
    for mod, proto in (("wkt", "wkt.proto"), ("types", "types.proto"), ("item", "fixture.proto")):
        subprocess.run(
            [
                protoc,
                f"--plugin={plugin}",
                f"-I{fixtures_dir}",
                f"--wirequill_out={bend_out}",
                f"--wirequill_opt=module={mod}",
                proto,
            ],
            cwd=REPO_ROOT,
            check=True,
            timeout=30,
        )

    shutil.copy(REPO_ROOT / "tests" / "grpc" / "external_interop.bend", bend_out / "external_interop.bend")
    shutil.copy(REPO_ROOT / "tests" / "proto" / "json_interop_cli.bend", bend_out / "json_interop_cli.bend")
    binary = work / "external-interop"
    json_binary = work / "json-interop"
    subprocess.run([bend, str(bend_out / "external_interop.bend"), "-o", str(binary)], cwd=REPO_ROOT, check=True, timeout=180)
    subprocess.run([bend, str(bend_out / "json_interop_cli.bend"), "-o", str(json_binary)], cwd=REPO_ROOT, check=True, timeout=180)

    sys.path.insert(0, str(py_out))
    import blob_pb2  # type: ignore[import-not-found]
    import blob_pb2_grpc  # type: ignore[import-not-found]
    import common_pb2  # type: ignore[import-not-found]
    import echo_pb2  # type: ignore[import-not-found]
    import echo_pb2_grpc  # type: ignore[import-not-found]
    import fixture_pb2  # type: ignore[import-not-found]
    import types_pb2  # type: ignore[import-not-found]
    import wkt_pb2  # type: ignore[import-not-found]

    return {
        "binary": binary,
        "json_binary": json_binary,
        "echo_pb2": echo_pb2,
        "echo_pb2_grpc": echo_pb2_grpc,
        "blob_pb2": blob_pb2,
        "blob_pb2_grpc": blob_pb2_grpc,
        "wkt_pb2": wkt_pb2,
        "types_pb2": types_pb2,
        "fixture_pb2": fixture_pb2,
        "common_pb2": common_pb2,
    }


def make_python_server(mods, tls_creds=None):
    echo_pb2 = mods["echo_pb2"]
    echo_pb2_grpc = mods["echo_pb2_grpc"]
    blob_pb2 = mods["blob_pb2"]
    blob_pb2_grpc = mods["blob_pb2_grpc"]

    slow_cancelled_count = 0
    cancel_lock = threading.Lock()
    cancel_event = threading.Event()

    def mark_cancelled():
        nonlocal slow_cancelled_count
        with cancel_lock:
            slow_cancelled_count += 1
            if slow_cancelled_count >= 3:
                cancel_event.set()

    class EchoServicer(echo_pb2_grpc.EchoServicer):
        def Say(self, request, context):
            inv = md_dict(context.invocation_metadata())
            auth = context_authority(context)
            cid = str(inv.get("x-client-id", [""])[0])
            multi = ",".join(str(x) for x in inv.get("x-multi", []))

            if request.value == 13:
                context.send_initial_metadata((("x-err-init", "before-abort"),))
                context.set_trailing_metadata((("x-err-trail", "after-abort"),))
                context.abort(grpc.StatusCode.PERMISSION_DENIED, "denied: café 100%\nnext")
            if request.value == 14:
                context.set_trailing_metadata((("x-err-trail", "trailers-only"),))
                context.abort(grpc.StatusCode.NOT_FOUND, "missing item 50%")
            if request.value == 911:
                detail_bytes = echo_pb2.Value(value=777).SerializeToString()
                context.send_initial_metadata((("x-err-init-bin", bytes([255, 0, 170, 85])),))
                context.set_trailing_metadata(
                    (
                        ("x-err-kind", "validation"),
                        ("grpc-status-details-bin", detail_bytes),
                    )
                )
                context.abort(grpc.StatusCode.INVALID_ARGUMENT, "structured invalid argument")
            if request.value == 99:
                context.add_callback(mark_cancelled)
                for _ in range(100):
                    if not context.is_active():
                        mark_cancelled()
                        break
                    time.sleep(0.01)
                return echo_pb2.Value(value=99)

            init_md = [
                ("x-seen-authority", auth),
                ("x-echo-client-id", cid),
            ]
            if "x-req-bin" in inv:
                init_md.append(("x-echo-req-bin", inv["x-req-bin"][0]))
            context.send_initial_metadata(tuple(init_md))

            trail_md = [
                ("x-echo-multi", multi),
                ("x-server-trail", "unary-ok"),
            ]
            if "x-multi-bin" in inv:
                joined = b"".join(inv["x-multi-bin"])
                trail_md.append(("x-echo-multi-bin", joined))
            context.set_trailing_metadata(tuple(trail_md))
            return echo_pb2.Value(value=request.value)

        def List(self, request, context):
            inv = md_dict(context.invocation_metadata())
            auth = context_authority(context)
            cid = str(inv.get("x-client-id", [""])[0])
            context.send_initial_metadata(
                (
                    ("x-stream-init", "list-start"),
                    ("x-seen-authority", auth),
                    ("x-echo-client-id", cid),
                )
            )
            context.set_trailing_metadata((("x-stream-trail", "list-end"),))
            yield echo_pb2.Value(value=1)
            yield echo_pb2.Value(value=request.value)

        def Collect(self, request_iterator, context):
            inv = md_dict(context.invocation_metadata())
            auth = context_authority(context)
            cid = str(inv.get("x-client-id", [""])[0])
            context.send_initial_metadata(
                (
                    ("x-collect-init", "collect-start"),
                    ("x-seen-authority", auth),
                )
            )
            total = sum(req.value for req in request_iterator)
            context.set_trailing_metadata(
                (
                    ("x-collect-trail", "collect-end"),
                    ("x-echo-client-id", cid),
                )
            )
            return echo_pb2.Value(value=total)

        def Chat(self, request_iterator, context):
            inv = md_dict(context.invocation_metadata())
            auth = context_authority(context)
            cid = str(inv.get("x-client-id", [""])[0])
            context.send_initial_metadata(
                (
                    ("x-chat-init", "chat-start"),
                    ("x-seen-authority", auth),
                )
            )
            context.set_trailing_metadata(
                (
                    ("x-chat-trail", "chat-end"),
                    ("x-echo-client-id", cid),
                )
            )
            for req in request_iterator:
                yield echo_pb2.Value(value=req.value)

    class TransferServicer(blob_pb2_grpc.TransferServicer):
        def Echo(self, request, context):
            return blob_pb2.Blob(data=request.data)

        def Stream(self, request, context):
            yield blob_pb2.Blob(data=request.data)
            yield blob_pb2.Blob(data=request.data)

    echo_svc = EchoServicer()
    echo_handlers = {
        "Say": grpc.unary_unary_rpc_method_handler(
            echo_svc.Say,
            request_deserializer=echo_pb2.Value.FromString,
            response_serializer=echo_pb2.Value.SerializeToString,
        ),
        "List": grpc.unary_stream_rpc_method_handler(
            echo_svc.List,
            request_deserializer=echo_pb2.Value.FromString,
            response_serializer=echo_pb2.Value.SerializeToString,
        ),
        "Collect": grpc.stream_unary_rpc_method_handler(
            echo_svc.Collect,
            request_deserializer=echo_pb2.Value.FromString,
            response_serializer=echo_pb2.Value.SerializeToString,
        ),
        "Chat": grpc.stream_stream_rpc_method_handler(
            echo_svc.Chat,
            request_deserializer=echo_pb2.Value.FromString,
            response_serializer=echo_pb2.Value.SerializeToString,
        ),
    }
    transfer_svc = TransferServicer()
    transfer_handlers = {
        "Echo": grpc.unary_unary_rpc_method_handler(
            transfer_svc.Echo,
            request_deserializer=blob_pb2.Blob.FromString,
            response_serializer=blob_pb2.Blob.SerializeToString,
        ),
        "Stream": grpc.unary_stream_rpc_method_handler(
            transfer_svc.Stream,
            request_deserializer=blob_pb2.Blob.FromString,
            response_serializer=blob_pb2.Blob.SerializeToString,
        ),
    }

    server = grpc.server(
        futures.ThreadPoolExecutor(max_workers=16),
        compression=grpc.Compression.Gzip,
        options=[
            ("grpc.max_send_message_length", MAX_MSG_BYTES),
            ("grpc.max_receive_message_length", MAX_MSG_BYTES),
        ],
    )
    server.add_generic_rpc_handlers(
        (
            grpc.method_handlers_generic_handler("demo.Echo", echo_handlers),
            grpc.method_handlers_generic_handler("demo.Transfer", transfer_handlers),
        )
    )
    if tls_creds is None:
        port = server.add_insecure_port("127.0.0.1:0")
    else:
        port = server.add_secure_port("127.0.0.1:0", tls_creds)
    server.start()
    return server, port, cancel_event


def test_bend_client_to_python_server(mods, certs: Path) -> None:
    binary = mods["binary"]

    # 1a. h2c
    server, port, cancel_ev = make_python_server(mods, tls_creds=None)
    try:
        res = subprocess.run([str(binary), "client", str(port)], capture_output=True, text=True, timeout=60)
        if res.returncode != 0:
            raise AssertionError(f"Bend h2c client failed (exit {res.returncode}):\nstdout:\n{res.stdout}\nstderr:\n{res.stderr}")
        if "Bend client (h2c) -> Python grpcio server passed" not in res.stdout:
            raise AssertionError(f"Unexpected stdout: {res.stdout!r}")
        if not cancel_ev.wait(timeout=3.0):
            raise AssertionError("Python grpcio h2c server did not observe multiplexed Bend deadline cancellations")
        print(res.stdout.strip())
    finally:
        server.stop(grace=1)

    # 1b. h2s TLS (server authentication)
    srv_key = (certs / "server.key").read_bytes()
    srv_cert = (certs / "server.pem").read_bytes()
    ca_cert = (certs / "ca.pem").read_bytes()

    tls_creds = grpc.ssl_server_credentials(((srv_key, srv_cert),))
    server, port, cancel_ev = make_python_server(mods, tls_creds=tls_creds)
    try:
        res = subprocess.run(
            [str(binary), "client-h2s", str(port), str(certs / "ca.pem")],
            capture_output=True,
            text=True,
            timeout=60,
        )
        if res.returncode != 0:
            raise AssertionError(f"Bend h2s TLS client failed (exit {res.returncode}):\nstdout:\n{res.stdout}\nstderr:\n{res.stderr}")
        if not cancel_ev.wait(timeout=3.0):
            raise AssertionError("Python grpcio h2s server did not observe multiplexed cancellations")
        print("Bend client (h2s TLS) -> Python grpcio server passed")
    finally:
        server.stop(grace=1)

    # 1c. h2s mTLS (mutual authentication)
    mtls_creds = grpc.ssl_server_credentials(
        ((srv_key, srv_cert),),
        root_certificates=ca_cert,
        require_client_auth=True,
    )
    server, port, cancel_ev = make_python_server(mods, tls_creds=mtls_creds)
    try:
        res = subprocess.run(
            [
                str(binary),
                "client-mtls",
                str(port),
                str(certs / "ca.pem"),
                str(certs / "client.pem"),
                str(certs / "client.key"),
            ],
            capture_output=True,
            text=True,
            timeout=60,
        )
        if res.returncode != 0:
            raise AssertionError(f"Bend mTLS client failed (exit {res.returncode}):\nstdout:\n{res.stdout}\nstderr:\n{res.stderr}")
        if not cancel_ev.wait(timeout=3.0):
            raise AssertionError("Python grpcio mTLS server did not observe multiplexed cancellations")
        print("Bend client (h2s mTLS) -> Python grpcio server passed")
    finally:
        server.stop(grace=1)


def run_python_client_checks(channel, mods, authority: str, proc: subprocess.Popen, label: str) -> None:
    echo_pb2 = mods["echo_pb2"]
    echo_pb2_grpc = mods["echo_pb2_grpc"]
    blob_pb2 = mods["blob_pb2"]
    blob_pb2_grpc = mods["blob_pb2_grpc"]

    stub = echo_pb2_grpc.EchoStub(channel)
    transfer = blob_pb2_grpc.TransferStub(channel)

    # 1. Unary + custom ASCII & *-bin metadata + :authority + grpc-timeout observation
    req_bin = bytes([0, 1, 2, 127, 128, 254, 255])
    m1_bin = bytes([10, 0, 20])
    m2_bin = bytes([250, 255])
    resp, call = stub.Say.with_call(
        echo_pb2.Value(value=42),
        timeout=5.0,
        metadata=(
            ("x-client-id", "py-1"),
            ("x-multi", "alpha"),
            ("x-multi", "beta"),
            ("x-req-bin", req_bin),
            ("x-multi-bin", m1_bin),
            ("x-multi-bin", m2_bin),
        ),
    )
    assert resp.value == 42, f"{label}: unexpected unary value: {resp.value}"
    init_md = md_dict(call.initial_metadata())
    trail_md = md_dict(call.trailing_metadata())
    assert init_md.get("x-seen-authority") == [authority], f"{label}: authority mismatch: {init_md}"
    assert init_md.get("x-echo-client-id") == ["py-1"], f"{label}: client-id mismatch: {init_md}"
    assert init_md.get("x-echo-req-bin") == [req_bin], f"{label}: x-echo-req-bin mismatch: {init_md}"
    seen_timeout = int(init_md["x-seen-timeout-ms"][0])
    assert 1000 <= seen_timeout <= 6000, f"{label}: unexpected seen timeout_ms: {seen_timeout}"
    assert trail_md.get("x-echo-multi") == ["alpha,beta"], f"{label}: multi trailer mismatch: {trail_md}"
    assert trail_md.get("x-echo-multi-bin") == [m1_bin + m2_bin], f"{label}: multi-bin mismatch: {trail_md}"
    assert trail_md.get("x-server-trail") == ["unary-ok"], f"{label}: trailer mismatch: {trail_md}"

    # 2. Server streaming
    stream_call = stub.List(echo_pb2.Value(value=42), timeout=5.0, metadata=(("x-client-id", "py-list"),))
    assert [item.value for item in stream_call] == [1, 42]
    assert md_dict(stream_call.initial_metadata()).get("x-stream-init") == ["list-start"]
    assert md_dict(stream_call.trailing_metadata()).get("x-stream-trail") == ["list-end"]

    # 3. Client streaming
    col_resp, col_call = stub.Collect.with_call(
        iter([echo_pb2.Value(value=12), echo_pb2.Value(value=30)]),
        timeout=5.0,
        metadata=(("x-client-id", "py-collect"),),
    )
    assert col_resp.value == 42
    assert md_dict(col_call.initial_metadata()).get("x-collect-init") == ["collect-start"]
    assert md_dict(col_call.trailing_metadata()).get("x-collect-trail") == ["collect-end"]

    # 4. Interactive duplex bidirectional streaming
    req_q: queue.Queue = queue.Queue()
    req_q.put(echo_pb2.Value(value=1))

    def req_gen():
        while True:
            msg = req_q.get(timeout=5.0)
            if msg is None:
                return
            yield msg

    chat_call = stub.Chat(req_gen(), timeout=5.0, metadata=(("x-client-id", "py-chat"),))
    assert next(chat_call).value == 1
    req_q.put(echo_pb2.Value(value=42))
    req_q.put(None)
    assert [m.value for m in chat_call] == [42]
    assert md_dict(chat_call.initial_metadata()).get("x-chat-init") == ["chat-start"]
    assert md_dict(chat_call.trailing_metadata()).get("x-chat-trail") == ["chat-end"]

    # 5. Non-OK status + UTF-8/newline percent-encoding + initial & trailing metadata
    try:
        stub.Say(echo_pb2.Value(value=13), timeout=5.0)
        raise AssertionError("expected PERMISSION_DENIED")
    except grpc.RpcError as err:
        assert err.code() == grpc.StatusCode.PERMISSION_DENIED
        assert err.details() == "denied: café 100%\nnext"
        assert md_dict(err.initial_metadata()).get("x-err-init") == ["before-abort"]
        assert md_dict(err.trailing_metadata()).get("x-err-trail") == ["after-abort"]

    # 6. Trailers-Only non-OK status
    try:
        stub.Say(echo_pb2.Value(value=14), timeout=5.0)
        raise AssertionError("expected NOT_FOUND")
    except grpc.RpcError as err:
        assert err.code() == grpc.StatusCode.NOT_FOUND
        assert err.details() == "missing item 50%"
        assert list(err.initial_metadata()) == []
        assert md_dict(err.trailing_metadata()).get("x-err-trail") == ["trailers-only"]

    # 7. grpc-status-details-bin + *-bin error metadata
    try:
        stub.Say(echo_pb2.Value(value=911), timeout=5.0)
        raise AssertionError("expected INVALID_ARGUMENT")
    except grpc.RpcError as err:
        assert err.code() == grpc.StatusCode.INVALID_ARGUMENT
        assert err.details() == "structured invalid argument"
        assert md_dict(err.initial_metadata()).get("x-err-init-bin") == [bytes([255, 0, 170, 85])]
        e_trail = md_dict(err.trailing_metadata())
        assert e_trail.get("x-err-kind") == ["validation"]
        det_raw = e_trail["grpc-status-details-bin"][0]
        decoded_det = echo_pb2.Value()
        decoded_det.ParseFromString(det_raw)
        assert decoded_det.value == 777, f"{label}: status-details mismatch: {decoded_det.value}"

    # 8. gzip compression in BOTH directions
    gz_payload = (b"Wirequill gzip interoperability payload! " * 512)
    gz_resp = transfer.Echo(blob_pb2.Blob(data=gz_payload), timeout=10.0, compression=grpc.Compression.Gzip)
    assert gz_resp.data == gz_payload, f"{label}: gzip round-trip mismatch"

    # 9. Configurable >4 MiB payload (4.5 MiB)
    big_payload = bytes((i % 251) for i in range(4096)) * (LARGE_PAYLOAD_LEN // 4096)
    assert len(big_payload) == LARGE_PAYLOAD_LEN
    big_resp = transfer.Echo(blob_pb2.Blob(data=big_payload), timeout=30.0)
    assert len(big_resp.data) == LARGE_PAYLOAD_LEN and big_resp.data == big_payload, f"{label}: 4.5 MiB mismatch"

    # 10. Multiplexed concurrent deadline cancellations on ONE shared HTTP/2 connection
    with futures.ThreadPoolExecutor(max_workers=8) as pool:
        slow_futs = [pool.submit(stub.Say, echo_pb2.Value(value=99), 0.05) for _ in range(4)]
        fast_futs = [pool.submit(stub.Say, echo_pb2.Value(value=7), 5.0) for _ in range(4)]
        for sf in slow_futs:
            try:
                sf.result(timeout=5.0)
                raise AssertionError(f"{label}: expected DEADLINE_EXCEEDED")
            except grpc.RpcError as err:
                assert err.code() == grpc.StatusCode.DEADLINE_EXCEEDED, f"{label}: got {err.code()}"
        for ff in fast_futs:
            assert ff.result(timeout=10.0).value == 7

    # Post-cancellation health check
    assert stub.Say(echo_pb2.Value(value=7), timeout=5.0).value == 7

    # 11. Graceful GOAWAY shutdown draining an active in-flight slow RPC (Say(88), 250ms)
    inflight_fut = stub.Say.future(echo_pb2.Value(value=88), timeout=5.0)
    time.sleep(0.05)
    assert proc.stdin is not None
    proc.stdin.write("SHUTDOWN\n")
    proc.stdin.flush()
    proc.stdin.close()
    inflight_resp = inflight_fut.result(timeout=5.0)
    assert inflight_resp.value == 88, f"{label}: in-flight GOAWAY RPC failed: {inflight_resp.value}"
    shut_line = readline_with_timeout(proc, 10.0, f"SHUTDOWN_OK ({label})")
    assert shut_line == "SHUTDOWN_OK", f"{label}: expected SHUTDOWN_OK, got {shut_line!r}"
    rc = proc.wait(timeout=5)
    assert rc == 0, f"{label}: Bend server exited with {rc}"
    print(f"Python grpcio client -> Bend server ({label}) passed", flush=True)


def readline_with_timeout(proc: subprocess.Popen, timeout_s: float, what: str) -> str:
    assert proc.stdout is not None
    fd = proc.stdout.fileno()
    buf = bytearray()
    deadline = time.monotonic() + timeout_s
    while True:
        rem = deadline - time.monotonic()
        if rem <= 0:
            proc.kill()
            stderr_out = ""
            if proc.stderr is not None:
                try:
                    stderr_out = proc.stderr.read()
                except Exception:
                    pass
            raise AssertionError(f"Timed out after {timeout_s}s waiting for {what}; stderr={stderr_out!r}")
        ready, _, _ = select.select([fd], [], [], rem)
        if not ready:
            continue
        chunk = os.read(fd, 1)
        if not chunk:
            break
        if chunk == b"\n":
            break
        buf.extend(chunk)
    return buf.decode("utf-8", errors="replace").strip()


def start_bend_server(cmd: list[str]) -> subprocess.Popen:
    proc = subprocess.Popen(
        cmd,
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    ready = readline_with_timeout(proc, 15.0, f"READY from {cmd}")
    if ready != "READY":
        stderr_out = proc.stderr.read() if proc.stderr else ""
        proc.kill()
        raise AssertionError(f"Bend server failed to start ({cmd}): got {ready!r}, stderr={stderr_out}")
    return proc


def stop_proc(proc: subprocess.Popen) -> None:
    if proc.poll() is None:
        proc.terminate()
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait(timeout=5)


def test_python_client_to_bend_server(mods, certs: Path) -> None:
    binary = mods["binary"]
    echo_pb2 = mods["echo_pb2"]
    echo_pb2_grpc = mods["echo_pb2_grpc"]

    ca_pem = (certs / "ca.pem").read_bytes()
    cli_cert = (certs / "client.pem").read_bytes()
    cli_key = (certs / "client.key").read_bytes()
    other_cert = (certs / "other_client.pem").read_bytes()
    other_key = (certs / "other_client.key").read_bytes()

    base_opts = [
        ("grpc.max_send_message_length", MAX_MSG_BYTES),
        ("grpc.max_receive_message_length", MAX_MSG_BYTES),
    ]

    # 2a. h2c
    port = find_free_port()
    proc = start_bend_server([str(binary), "server", str(port)])
    try:
        authority = "py-client.interop.test:9443"
        channel = grpc.insecure_channel(
            f"127.0.0.1:{port}",
            options=base_opts + [("grpc.default_authority", authority)],
        )
        try:
            run_python_client_checks(channel, mods, authority, proc, "h2c")
        finally:
            channel.close()
    finally:
        stop_proc(proc)

    # 2b. h2s TLS
    port = find_free_port()
    proc = start_bend_server(
        [str(binary), "server-h2s", str(port), str(certs / "server.pem"), str(certs / "server.key")]
    )
    try:
        creds = grpc.ssl_channel_credentials(root_certificates=ca_pem)
        channel = grpc.secure_channel(
            f"127.0.0.1:{port}",
            creds,
            options=base_opts + [("grpc.ssl_target_name_override", "localhost")],
        )
        try:
            run_python_client_checks(channel, mods, "localhost", proc, "h2s TLS")
        finally:
            channel.close()
    finally:
        stop_proc(proc)

    # 2c. h2s mTLS (verify untrusted/missing client cert rejected, valid client cert succeeds!)
    port = find_free_port()
    proc = start_bend_server(
        [
            str(binary),
            "server-mtls",
            str(port),
            str(certs / "server.pem"),
            str(certs / "server.key"),
            str(certs / "ca.pem"),
        ]
    )
    try:
        # Missing client cert must fail
        no_cli_ch = grpc.secure_channel(
            f"127.0.0.1:{port}",
            grpc.ssl_channel_credentials(root_certificates=ca_pem),
            options=[("grpc.ssl_target_name_override", "localhost")],
        )
        try:
            try:
                echo_pb2_grpc.EchoStub(no_cli_ch).Say(echo_pb2.Value(value=1), timeout=2.0)
                raise AssertionError("mTLS server accepted missing client cert")
            except grpc.RpcError:
                pass
        finally:
            no_cli_ch.close()

        # Untrusted client cert must fail
        bad_cli_ch = grpc.secure_channel(
            f"127.0.0.1:{port}",
            grpc.ssl_channel_credentials(
                root_certificates=ca_pem,
                private_key=other_key,
                certificate_chain=other_cert,
            ),
            options=[("grpc.ssl_target_name_override", "localhost")],
        )
        try:
            try:
                echo_pb2_grpc.EchoStub(bad_cli_ch).Say(echo_pb2.Value(value=1), timeout=2.0)
                raise AssertionError("mTLS server accepted untrusted client cert")
            except grpc.RpcError:
                pass
        finally:
            bad_cli_ch.close()

        # Valid client cert succeeds across the full suite + GOAWAY drain
        mtls_ch = grpc.secure_channel(
            f"127.0.0.1:{port}",
            grpc.ssl_channel_credentials(
                root_certificates=ca_pem,
                private_key=cli_key,
                certificate_chain=cli_cert,
            ),
            options=base_opts + [("grpc.ssl_target_name_override", "localhost")],
        )
        try:
            run_python_client_checks(mtls_ch, mods, "localhost", proc, "h2s mTLS")
        finally:
            mtls_ch.close()
    finally:
        stop_proc(proc)


def run_protojson_bin(binary: Path, kind: str, op: str, data: bytes) -> bytes:
    res = subprocess.run(
        [str(binary), kind, op],
        input=data,
        capture_output=True,
        timeout=30,
    )
    if res.returncode != 0:
        raise AssertionError(f"protojson {kind} {op} failed (exit {res.returncode}): {res.stderr.decode('utf-8', 'replace')}")
    return res.stdout


def test_protojson_interop(mods) -> None:
    binary = mods["json_binary"]
    wkt_pb2 = mods["wkt_pb2"]
    types_pb2 = mods["types_pb2"]
    fixture_pb2 = mods["fixture_pb2"]
    common_pb2 = mods["common_pb2"]

    # 1. Rich WKT Bundle cross-check
    bundle = wkt_pb2.Bundle()
    bundle.ts.seconds = 1700000000
    bundle.ts.nanos = 123456000
    bundle.dur.seconds = -3600
    bundle.dur.nanos = -500000000
    bundle.st["num"] = -12.5
    bundle.st["flag"] = True
    bundle.st["nil"] = None
    bundle.st["nested"] = {"msg": "café"}
    bundle.st["arr"] = [1.25, "ok", False, None]
    bundle.val.null_value = 0  # explicit JSON null Value!
    bundle.lv.values.add(number_value=42.25)
    bundle.lv.values.add(string_value="hello")
    bundle.lv.values.add(null_value=0)
    bundle.mask.paths.extend(["foo_bar.baz_qux", "alpha"])
    bundle.emp.SetInParent()
    bundle.w_double.value = 3.141592653589793
    bundle.w_float.value = -3.25
    bundle.w_int64.value = -9223372036854775808
    bundle.w_uint64.value = 18446744073709551615
    bundle.w_int32.value = 0  # present zero wrapper!
    bundle.w_uint32.value = 4294967295
    bundle.w_bool.value = False  # present false wrapper!
    bundle.w_string.value = ""  # present empty wrapper!
    bundle.w_bytes.value = b"\x00\xff\x78\xab"
    bundle.custom_field = "emoji 😀 & \"quotes\" \\ \n\t"
    bundle.color = wkt_pb2.RED
    bundle.colors.extend([wkt_pb2.GREEN, 99])
    bundle.opt_int = 0  # proto3 optional present zero!
    bundle.text_pick = ""  # active oneof with empty string!
    bundle.counts["big"] = -9000000000000000000
    bundle.counts["small"] = 7
    bundle.flags[True] = "yes"
    bundle.flags[False] = "no"
    bundle.by_code[-5] = wkt_pb2.GREEN

    # Direction A: Python MessageToJson -> Bend from_json -> wire -> Python FromString
    py_json = json_format.MessageToJson(bundle)
    bend_wire = run_protojson_bin(binary, "bundle", "json2wire", py_json.encode("utf-8"))
    parsed_a = wkt_pb2.Bundle()
    parsed_a.ParseFromString(bend_wire)
    assert parsed_a == bundle, f"Bundle MessageToJson -> Bend mismatch:\nexpected:\n{bundle}\ngot:\n{parsed_a}"

    # Direction B: Python wire -> Bend to_json -> Python json_format.Parse
    bend_json = run_protojson_bin(binary, "bundle", "wire2json", bundle.SerializeToString()).decode("utf-8")
    obj = json.loads(bend_json)
    assert obj["ts"] == "2023-11-14T22:13:20.123456Z", f"bad Timestamp JSON: {obj['ts']}"
    assert obj["dur"] == "-3600.500s", f"bad Duration JSON: {obj['dur']}"
    assert obj["mask"] == "fooBar.bazQux,alpha", f"bad FieldMask JSON: {obj['mask']}"
    assert obj["emp"] == {}, f"bad Empty JSON: {obj['emp']}"
    assert obj["wInt64"] == "-9223372036854775808" and isinstance(obj["wInt64"], str)
    assert obj["wUint64"] == "18446744073709551615" and isinstance(obj["wUint64"], str)
    assert obj["wInt32"] == 0 and obj["wBool"] is False and obj["wString"] == ""
    assert base64.b64decode(obj["wBytes"]) == b"\x00\xff\x78\xab"
    assert obj["val"] is None and "val" in obj
    assert obj["myCustomName"] == "emoji 😀 & \"quotes\" \\ \n\t"
    assert obj["color"] == "RED" and obj["colors"] == ["GREEN", 99]
    assert obj["optInt"] == 0 and obj["textPick"] == ""
    assert obj["counts"]["big"] == "-9000000000000000000"
    assert obj["flags"] == {"true": "yes", "false": "no"}
    assert obj["byCode"] == {"-5": "GREEN"}

    parsed_b = wkt_pb2.Bundle()
    json_format.Parse(bend_json, parsed_b)
    assert parsed_b == bundle, f"Bundle Bend to_json -> Parse mismatch:\njson={bend_json}\nexpected:\n{bundle}\ngot:\n{parsed_b}"

    # Special float/double values (NaN, Infinity, -Infinity) via wrappers
    special = wkt_pb2.Bundle()
    special.w_double.value = float("inf")
    special.w_float.value = float("-inf")
    sp_json = run_protojson_bin(binary, "bundle", "wire2json", special.SerializeToString()).decode("utf-8")
    sp_obj = json.loads(sp_json)
    assert sp_obj["wDouble"] == "Infinity" and sp_obj["wFloat"] == "-Infinity"
    sp_parsed = wkt_pb2.Bundle()
    json_format.Parse(sp_json, sp_parsed)
    assert math.isinf(sp_parsed.w_double.value) and sp_parsed.w_double.value > 0
    assert math.isinf(sp_parsed.w_float.value) and sp_parsed.w_float.value < 0

    nan_wire = run_protojson_bin(binary, "bundle", "json2wire", b'{"wDouble":"NaN","wFloat":"NaN"}')
    nan_msg = wkt_pb2.Bundle()
    nan_msg.ParseFromString(nan_wire)
    assert math.isnan(nan_msg.w_double.value) and math.isnan(nan_msg.w_float.value)

    # 2. AllScalars cross-check
    sc = types_pb2.AllScalars(
        ratio=-12.5,
        scale=-3.25,
        signed32=-42,
        signed64=-9000000000000000000,
        unsigned64=12345678901234567890,
        zigzag64=-1000000000000,
        fixed_s32=-123456,
        fixed_s64=-987654321098765432,
        by_int32={-5: "neg", 7: "pos"},
        by_bool={False: 10, True: 20},
        by_int64={-77: "minus", 900: "plus"},
    )
    sc.by_name["alpha"].title = "first"
    sc.by_name["alpha"].rank = 1
    sc.by_name["empty"].SetInParent()
    sc.by_id[-5].title = "neg-entry"
    sc.by_id[-5].rank = 9

    sc_py_json = json_format.MessageToJson(sc)
    sc_bend_wire = run_protojson_bin(binary, "scalars", "json2wire", sc_py_json.encode("utf-8"))
    sc_a = types_pb2.AllScalars()
    sc_a.ParseFromString(sc_bend_wire)
    assert sc_a == sc

    sc_bend_json = run_protojson_bin(binary, "scalars", "wire2json", sc.SerializeToString()).decode("utf-8")
    sc_b = types_pb2.AllScalars()
    json_format.Parse(sc_bend_json, sc_b)
    assert sc_b == sc

    # 3. sample.Item cross-check
    item = fixture_pb2.Item(
        count=0,
        deltas=[-1, 300],
        label=common_pb2.Label(text="café"),
        payload=b"\x00\xffx",
        state=common_pb2.NEGATIVE,
        totals={"total": 18446744073709551615},
        meta=fixture_pb2.Item.Metadata(checksum=4294967295),
        ids=[9223372036854775808],
        enabled=False,
    )
    it_py_json = json_format.MessageToJson(item)
    it_bend_wire = run_protojson_bin(binary, "item", "json2wire", it_py_json.encode("utf-8"))
    it_a = fixture_pb2.Item()
    it_a.ParseFromString(it_bend_wire)
    assert it_a == item

    it_bend_json = run_protojson_bin(binary, "item", "wire2json", item.SerializeToString()).decode("utf-8")
    it_b = fixture_pb2.Item()
    json_format.Parse(it_bend_json, it_b)
    assert it_b == item

    # 4. ignore_unknown parity & strict rejection parity
    unk_json = b'{"unknownField":{"nested":[1,2,3]},"color":"UNKNOWN_FUTURE_ENUM","colors":["RED","BOGUS","GREEN"],"custom_field":"ok"}'
    py_ign = wkt_pb2.Bundle()
    json_format.Parse(unk_json.decode("utf-8"), py_ign, ignore_unknown_fields=True)
    bend_ign_wire = run_protojson_bin(binary, "bundle", "json2wire_ign", unk_json)
    bend_ign = wkt_pb2.Bundle()
    bend_ign.ParseFromString(bend_ign_wire)
    assert bend_ign == py_ign, f"ignore_unknown parity mismatch:\npy={py_ign}\nbend={bend_ign}"

    # Strict mode rejects unknown field, duplicate oneof, invalid FieldMask, bad int64
    for bad in (
        b'{"unknownField":1}',
        b'{"textPick":"a","numPick":2}',
        b'{"mask":"foo_bar"}',
        b'{"wInt64":"99999999999999999999999"}',
        b'{"wFloat":1e39}',
    ):
        r = subprocess.run([str(binary), "bundle", "json2wire"], input=bad, capture_output=True, timeout=15)
        assert r.returncode != 0, f"Bend unexpectedly accepted invalid ProtoJSON: {bad!r}"

    print("ProtoJSON <-> google.protobuf.json_format bidirectional cross-check passed", flush=True)


def main() -> None:
    with tempfile.TemporaryDirectory(prefix="wirequill-grpc-interop-") as tmp:
        work = Path(tmp)
        certs = work / "certs"
        generate_tls_certs(certs)
        mods = compile_stubs(work)
        test_bend_client_to_python_server(mods, certs)
        test_python_client_to_bend_server(mods, certs)
        test_protojson_interop(mods)
        print("External gRPC (h2c/h2s/mTLS/gzip/bin/limits/GOAWAY/PING) and ProtoJSON interop passed in both directions.")


if __name__ == "__main__":
    main()
