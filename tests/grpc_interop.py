#!/usr/bin/env python3
"""External gRPC over HTTP/2 (h2c) interoperability test between Wirequill (Bend) and Python grpcio."""

from __future__ import annotations

import os
import queue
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

REPO_ROOT = Path(__file__).resolve().parent.parent


def find_free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return int(s.getsockname()[1])


def md_dict(md) -> dict[str, list[str]]:
    out: dict[str, list[str]] = {}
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


def compile_echo_stubs(work: Path) -> tuple[Path, object, object]:
    fixtures_dir = work / "fixtures"
    py_out = work / "py_out"
    bend_out = work / "bend_out"
    fixtures_dir.mkdir()
    py_out.mkdir()
    bend_out.mkdir()

    bend = os.environ.get("BEND", "bend")
    protoc = os.environ.get("PROTOC", "protoc")

    subprocess.run([bend, "tests/fixtures.bend", str(fixtures_dir)], cwd=REPO_ROOT, check=True)
    echo_proto = fixtures_dir / "echo.proto"

    # Generate Python protobuf & gRPC stubs with grpc_tools.protoc.
    subprocess.run(
        [
            sys.executable,
            "-m",
            "grpc_tools.protoc",
            f"-I{fixtures_dir}",
            f"--python_out={py_out}",
            f"--grpc_python_out={py_out}",
            str(echo_proto),
        ],
        check=True,
    )

    # Build Wirequill if needed and generate Bend gRPC stubs.
    plugin = REPO_ROOT / "build" / "protoc-gen-wirequill"
    if not plugin.exists():
        subprocess.run([bend, "build.bend"], cwd=REPO_ROOT, check=True)

    subprocess.run(
        [
            protoc,
            f"--plugin={plugin}",
            f"-I{fixtures_dir}",
            f"--wirequill_out={bend_out}",
            "echo.proto",
        ],
        cwd=REPO_ROOT,
        check=True,
    )

    shutil.copy(REPO_ROOT / "tests" / "grpc" / "external_interop.bend", bend_out / "external_interop.bend")
    binary = work / "external-interop"
    subprocess.run([bend, str(bend_out / "external_interop.bend"), "-o", str(binary)], cwd=REPO_ROOT, check=True)

    sys.path.insert(0, str(py_out))
    import echo_pb2  # type: ignore[import-not-found]
    import echo_pb2_grpc  # type: ignore[import-not-found]

    return binary, echo_pb2, echo_pb2_grpc


def test_bend_client_to_python_server(binary: Path, echo_pb2, echo_pb2_grpc) -> None:
    slow_cancelled = threading.Event()

    class EchoServicer(echo_pb2_grpc.EchoServicer):
        def Say(self, request, context):
            inv = md_dict(context.invocation_metadata())
            auth = context_authority(context)
            cid = inv.get("x-client-id", [""])[0]
            multi = ",".join(inv.get("x-multi", []))

            if request.value == 13:
                context.send_initial_metadata((("x-err-init", "before-abort"),))
                context.set_trailing_metadata((("x-err-trail", "after-abort"),))
                context.abort(grpc.StatusCode.PERMISSION_DENIED, "denied: café 100%\nnext")
            if request.value == 14:
                context.set_trailing_metadata((("x-err-trail", "trailers-only"),))
                context.abort(grpc.StatusCode.NOT_FOUND, "missing item 50%")
            if request.value == 99:
                context.add_callback(slow_cancelled.set)
                for _ in range(100):
                    if not context.is_active():
                        slow_cancelled.set()
                        break
                    time.sleep(0.01)
                return echo_pb2.Value(value=99)

            context.send_initial_metadata(
                (
                    ("x-seen-authority", auth),
                    ("x-echo-client-id", cid),
                )
            )
            context.set_trailing_metadata(
                (
                    ("x-echo-multi", multi),
                    ("x-server-trail", "unary-ok"),
                )
            )
            return echo_pb2.Value(value=request.value)

        def List(self, request, context):
            inv = md_dict(context.invocation_metadata())
            auth = context_authority(context)
            cid = inv.get("x-client-id", [""])[0]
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
            cid = inv.get("x-client-id", [""])[0]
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
            cid = inv.get("x-client-id", [""])[0]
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

    servicer = EchoServicer()
    rpc_method_handlers = {
        "Say": grpc.unary_unary_rpc_method_handler(
            servicer.Say,
            request_deserializer=echo_pb2.Value.FromString,
            response_serializer=echo_pb2.Value.SerializeToString,
        ),
        "List": grpc.unary_stream_rpc_method_handler(
            servicer.List,
            request_deserializer=echo_pb2.Value.FromString,
            response_serializer=echo_pb2.Value.SerializeToString,
        ),
        "Collect": grpc.stream_unary_rpc_method_handler(
            servicer.Collect,
            request_deserializer=echo_pb2.Value.FromString,
            response_serializer=echo_pb2.Value.SerializeToString,
        ),
        "Chat": grpc.stream_stream_rpc_method_handler(
            servicer.Chat,
            request_deserializer=echo_pb2.Value.FromString,
            response_serializer=echo_pb2.Value.SerializeToString,
        ),
    }
    server = grpc.server(futures.ThreadPoolExecutor(max_workers=8))
    # Register via generic handler so C-core populates call_details.host (:authority).
    server.add_generic_rpc_handlers((grpc.method_handlers_generic_handler("demo.Echo", rpc_method_handlers),))
    port = server.add_insecure_port("127.0.0.1:0")
    server.start()
    try:
        res = subprocess.run(
            [str(binary), "client", str(port)],
            capture_output=True,
            text=True,
            timeout=30,
        )
        if res.returncode != 0:
            raise AssertionError(
                f"Bend client failed (exit {res.returncode}):\nstdout:\n{res.stdout}\nstderr:\n{res.stderr}"
            )
        if "Bend client -> Python grpcio server passed" not in res.stdout:
            raise AssertionError(f"Unexpected Bend client stdout: {res.stdout!r}")
        if not slow_cancelled.wait(timeout=3.0):
            raise AssertionError("Python grpcio server did not observe cancellation after Bend unary timeout")
        print(res.stdout.strip())
    finally:
        server.stop(grace=1)


def test_python_client_to_bend_server(binary: Path, echo_pb2, echo_pb2_grpc) -> None:
    port = find_free_port()
    proc = subprocess.Popen(
        [str(binary), "server", str(port)],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    try:
        assert proc.stdout is not None
        ready_line = proc.stdout.readline().strip()
        if ready_line != "READY":
            stderr_out = proc.stderr.read() if proc.stderr else ""
            raise AssertionError(f"Bend server failed to start (got {ready_line!r}): {stderr_out}")

        authority = "py-client.interop.test:9443"
        channel = grpc.insecure_channel(
            f"127.0.0.1:{port}",
            options=[("grpc.default_authority", authority)],
        )
        stub = echo_pb2_grpc.EchoStub(channel)
        try:
            # 1. Unary + custom metadata + custom :authority + grpc-timeout observation
            resp, call = stub.Say.with_call(
                echo_pb2.Value(value=42),
                timeout=5.0,
                metadata=(
                    ("x-client-id", "py-1"),
                    ("x-multi", "alpha"),
                    ("x-multi", "beta"),
                ),
            )
            assert resp.value == 42, f"unexpected unary value: {resp.value}"
            init_md = md_dict(call.initial_metadata())
            trail_md = md_dict(call.trailing_metadata())
            assert init_md.get("x-seen-authority") == [authority], f"authority mismatch: {init_md}"
            assert init_md.get("x-echo-client-id") == ["py-1"], f"client-id mismatch: {init_md}"
            seen_timeout = int(init_md["x-seen-timeout-ms"][0])
            assert 1000 <= seen_timeout <= 6000, f"unexpected seen timeout_ms: {seen_timeout}"
            assert trail_md.get("x-echo-multi") == ["alpha,beta"], f"multi trailer mismatch: {trail_md}"
            assert trail_md.get("x-server-trail") == ["unary-ok"], f"trailer mismatch: {trail_md}"

            # 2. Server streaming + custom response initial headers & trailers
            stream_call = stub.List(
                echo_pb2.Value(value=42),
                timeout=5.0,
                metadata=(("x-client-id", "py-list"),),
            )
            items = [item.value for item in stream_call]
            assert items == [1, 42], f"unexpected server stream items: {items}"
            s_init = md_dict(stream_call.initial_metadata())
            s_trail = md_dict(stream_call.trailing_metadata())
            assert s_init.get("x-stream-init") == ["list-start"], f"stream init mismatch: {s_init}"
            assert s_init.get("x-seen-authority") == [authority], f"stream auth mismatch: {s_init}"
            assert s_init.get("x-echo-client-id") == ["py-list"], f"stream cid mismatch: {s_init}"
            assert s_trail.get("x-stream-trail") == ["list-end"], f"stream trail mismatch: {s_trail}"

            # 3. Client streaming + custom response initial headers & trailers
            col_resp, col_call = stub.Collect.with_call(
                iter([echo_pb2.Value(value=12), echo_pb2.Value(value=30)]),
                timeout=5.0,
                metadata=(("x-client-id", "py-collect"),),
            )
            assert col_resp.value == 42, f"unexpected collect value: {col_resp.value}"
            c_init = md_dict(col_call.initial_metadata())
            c_trail = md_dict(col_call.trailing_metadata())
            assert c_init.get("x-collect-init") == ["collect-start"], f"collect init mismatch: {c_init}"
            assert c_init.get("x-seen-authority") == [authority], f"collect auth mismatch: {c_init}"
            assert c_trail.get("x-collect-trail") == ["collect-end"], f"collect trail mismatch: {c_trail}"
            assert c_trail.get("x-echo-client-id") == ["py-collect"], f"collect cid mismatch: {c_trail}"

            # 4. Bidirectional streaming (true interactive duplex: wait for reply 1 before sending req 2)
            req_q: queue.Queue = queue.Queue()
            req_q.put(echo_pb2.Value(value=1))

            def req_gen():
                while True:
                    msg = req_q.get()
                    if msg is None:
                        return
                    yield msg

            chat_call = stub.Chat(
                req_gen(),
                timeout=5.0,
                metadata=(("x-client-id", "py-chat"),),
            )
            first = next(chat_call)
            assert first.value == 1, f"unexpected first chat reply: {first.value}"
            req_q.put(echo_pb2.Value(value=42))
            req_q.put(None)
            rest = [m.value for m in chat_call]
            assert rest == [42], f"unexpected remaining chat replies: {rest}"
            b_init = md_dict(chat_call.initial_metadata())
            b_trail = md_dict(chat_call.trailing_metadata())
            assert b_init.get("x-chat-init") == ["chat-start"], f"chat init mismatch: {b_init}"
            assert b_init.get("x-seen-authority") == [authority], f"chat auth mismatch: {b_init}"
            assert b_trail.get("x-chat-trail") == ["chat-end"], f"chat trail mismatch: {b_trail}"
            assert b_trail.get("x-echo-client-id") == ["py-chat"], f"chat cid mismatch: {b_trail}"

            # 5. Non-OK status + percent-encoded UTF-8 & newline + initial headers & trailers
            try:
                stub.Say(echo_pb2.Value(value=13), timeout=5.0)
                raise AssertionError("expected PERMISSION_DENIED")
            except grpc.RpcError as err:
                assert err.code() == grpc.StatusCode.PERMISSION_DENIED, f"wrong code: {err.code()}"
                assert err.details() == "denied: café 100%\nnext", f"wrong details: {err.details()!r}"
                e_init = md_dict(err.initial_metadata())
                e_trail = md_dict(err.trailing_metadata())
                assert e_init.get("x-err-init") == ["before-abort"], f"err init mismatch: {e_init}"
                assert e_trail.get("x-err-trail") == ["after-abort"], f"err trail mismatch: {e_trail}"

            # 6. Trailers-Only non-OK status + custom trailing metadata
            try:
                stub.Say(echo_pb2.Value(value=14), timeout=5.0)
                raise AssertionError("expected NOT_FOUND")
            except grpc.RpcError as err:
                assert err.code() == grpc.StatusCode.NOT_FOUND, f"wrong code: {err.code()}"
                assert err.details() == "missing item 50%", f"wrong details: {err.details()!r}"
                assert list(err.initial_metadata()) == [], f"expected empty initial metadata: {err.initial_metadata()}"
                e_trail = md_dict(err.trailing_metadata())
                assert e_trail.get("x-err-trail") == ["trailers-only"], f"trailers-only mismatch: {e_trail}"

            # 7. grpc-timeout deadline exceeded against slow Bend server handler
            try:
                stub.Say(echo_pb2.Value(value=99), timeout=0.05)
                raise AssertionError("expected DEADLINE_EXCEEDED")
            except grpc.RpcError as err:
                assert err.code() == grpc.StatusCode.DEADLINE_EXCEEDED, f"expected DEADLINE_EXCEEDED, got {err.code()} ({err.details()})"

            # Confirm connection remains healthy after timeout
            ok_resp = stub.Say(echo_pb2.Value(value=7), timeout=5.0)
            assert ok_resp.value == 7, f"post-timeout call failed: {ok_resp.value}"
            print("Python grpcio client -> Bend server passed")
        finally:
            channel.close()
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait(timeout=5)


def main() -> None:
    with tempfile.TemporaryDirectory(prefix="wirequill-grpc-interop-") as tmp:
        work = Path(tmp)
        binary, echo_pb2, echo_pb2_grpc = compile_echo_stubs(work)
        test_bend_client_to_python_server(binary, echo_pb2, echo_pb2_grpc)
        test_python_client_to_bend_server(binary, echo_pb2, echo_pb2_grpc)
        print("External gRPC interop passed in both directions.")


if __name__ == "__main__":
    main()
