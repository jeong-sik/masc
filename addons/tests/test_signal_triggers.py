"""End-to-end tests for addons/signal-triggers: stdio worker boundary + real UDP,
OSC, Wake-on-LAN, TCP, Unix Domain Socket, Goertzel audio Hz/DTMF/peak,
Bluetooth, Thunderbolt/USB, filesystem watcher, and HTTP Call/Poke listeners."""
from __future__ import annotations

import errno
import hashlib
import hmac
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import io
import json
import os
from pathlib import Path
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from urllib.error import HTTPError
from urllib.request import Request, urlopen

from stdio_fixture import run_stdio

ADDONS = Path(__file__).resolve().parents[1]
PACKAGE = ADDONS / "signal-triggers"
sys.path.insert(0, str(PACKAGE))

from bridge import (  # noqa: E402
    HttpCallPokeListener,
    INBOUND_BRIDGE_PROTOCOLS,
    MascWebhookSender,
    TcpTriggerListener,
    TokenBucketRateLimiter,
    UdpTriggerListener,
    UnixSocketTriggerListener,
    _parse_host_port,
    run_audio_frequency_watcher,
    run_device_watcher,
    send_tcp,
    send_udp,
    send_unix,
)
from detectors import (  # noqa: E402
    GoertzelFrequencyDetector,
    build_wol_magic_packet,
    decode_osc_packet,
    detect_wol_magic_packet,
    diff_device_sets,
    diff_fs_snapshots,
    encode_osc_packet,
    parse_call_webhook_payload,
    parse_linux_bluetoothctl,
    parse_linux_lsusb,
    parse_macos_bluetooth_json,
    parse_macos_thunderbolt_usb_json,
    scan_directory_snapshot,
    synthesize_dtmf_pcm16,
    synthesize_pcm16_sine,
)

CONTEXT = {"instance_id": "fixture", "incarnation": "fixture"}


class _MockMascIngress:
    """Verifies real X-MASC-Signature HMAC-SHA256 on every forwarded trigger."""

    def __init__(self, secret: str) -> None:
        self.secret = secret
        self.received: list[dict] = []
        self.event = threading.Event()
        outer = self

        class Handler(BaseHTTPRequestHandler):
            def do_POST(self_h) -> None:
                length = int(self_h.headers.get("Content-Length", "0"))
                body = self_h.rfile.read(length)
                sig = self_h.headers.get("X-MASC-Signature", "")
                expected = "sha256=" + hmac.new(outer.secret.encode("utf-8"), body, hashlib.sha256).hexdigest()
                if not hmac.compare_digest(sig, expected):
                    self_h.send_response(401)
                    self_h.end_headers()
                    return
                outer.received.append(json.loads(body.decode("utf-8")))
                outer.event.set()
                reply = b'{"event_id":"webhook:ok","state":"retained"}'
                self_h.send_response(202)
                self_h.send_header("Content-Type", "application/json")
                self_h.send_header("Content-Length", str(len(reply)))
                self_h.end_headers()
                self_h.wfile.write(reply)

            def log_message(self_h, _fmt: str, *_args) -> None:
                return

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.url = f"http://127.0.0.1:{self.server.server_address[1]}/api/v1/lane-webhooks/signal-triggers/in"
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def close(self) -> None:
        self.server.shutdown()
        self.server.server_close()


class SignalTriggersTests(unittest.TestCase):
    def test_stdio_worker_boundary(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for source in (PACKAGE / "server.py", ADDONS / "protocol.py"):
                shutil.copyfile(source, root / source.name)
            requests = [
                {"jsonrpc": "2.0", "id": 1, "method": "tools/list"},
                {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {
                    "name": "lane_observe", "arguments": {"context": CONTEXT, "binding": {"sources": []}, "sources": []}}},
                {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {
                    "name": "send", "arguments": {"context": CONTEXT, "request_id": "r1", "action": {}}}},
            ]
            reply = run_stdio([sys.executable, str(root / "server.py")], cwd=root,
                              input="\n".join(json.dumps(r) for r in requests) + "\n")
        replies = [json.loads(line) for line in reply.stdout.splitlines()]
        self.assertEqual([t["name"] for t in replies[0]["result"]["tools"]], ["lane_observe", "send"])
        self.assertEqual(replies[1]["result"]["structuredContent"]["rows"], [])
        self.assertEqual(replies[2]["result"]["structuredContent"]["status"], "failed_before_effect")

    def test_real_udp_wol_and_osc_sockets_forward_signed_to_masc(self):
        secret = "test-udp-secret-key"
        ingress = _MockMascIngress(secret)
        stop = threading.Event()
        sender = MascWebhookSender(url=ingress.url, secret=secret, protocol="masc_v1")
        udp = UdpTriggerListener(("127.0.0.1", 0), lambda p: sender.emit(p))
        osc = UdpTriggerListener(("127.0.0.1", 0), lambda p: sender.emit(p), osc_only=True, osc_address_prefix="/masc/")
        t_udp = threading.Thread(target=udp.serve, args=(stop,), daemon=True)
        t_osc = threading.Thread(target=osc.serve, args=(stop,), daemon=True)
        t_udp.start()
        t_osc.start()
        try:
            # 1. JSON over UDP
            send_udp(f"127.0.0.1:{udp.bound_addr[1]}", b'{"sensor":"door","open":true}')
            # 2. Wake-on-LAN magic packet over UDP
            wol = build_wol_magic_packet("AA:BB:CC:11:22:33")
            self.assertEqual(detect_wol_magic_packet(wol), "aa:bb:cc:11:22:33")
            send_udp(f"127.0.0.1:{udp.bound_addr[1]}", wol)
            # 3. OSC binary packet over UDP
            pkt = encode_osc_packet("/masc/wake", 440, 0.75, "go", True)
            self.assertEqual(decode_osc_packet(pkt)[0]["address"], "/masc/wake")
            send_udp(f"127.0.0.1:{osc.bound_addr[1]}", pkt)

            deadline = time.time() + 3.0
            while len(ingress.received) < 3 and time.time() < deadline:
                time.sleep(0.05)
            self.assertEqual(len(ingress.received), 3)
            payloads = [item["payload"] for item in ingress.received]
            formats = {p.get("format") or p.get("trigger_kind") for p in payloads}
            self.assertIn("json", formats)
            self.assertIn("wol", formats)
            self.assertIn("osc", formats)
        finally:
            stop.set()
            t_udp.join(timeout=2)
            t_osc.join(timeout=2)
            ingress.close()

    def test_real_tcp_and_unix_sockets_forward_signed_to_masc(self):
        secret = "test-socket-secret"
        ingress = _MockMascIngress(secret)
        stop = threading.Event()
        sender = MascWebhookSender(url=ingress.url, secret=secret, protocol="masc_v1")
        with tempfile.TemporaryDirectory() as tmp:
            sock_path = Path(tmp) / "trigger.sock"
            tcp = TcpTriggerListener(("127.0.0.1", 0), lambda p: sender.emit(p))
            unix_l = UnixSocketTriggerListener(sock_path, lambda p: sender.emit(p))
            t_tcp = threading.Thread(target=tcp.serve, args=(stop,), daemon=True)
            t_unix = threading.Thread(target=unix_l.serve, args=(stop,), daemon=True)
            t_tcp.start()
            t_unix.start()
            try:
                send_tcp(f"127.0.0.1:{tcp.bound_addr[1]}", b'{"from":"tcp-client"}')
                send_unix(str(sock_path), b'{"from":"unix-socket"}')
                deadline = time.time() + 3.0
                while len(ingress.received) < 2 and time.time() < deadline:
                    time.sleep(0.05)
                self.assertEqual(len(ingress.received), 2)
                kinds = {item["payload"]["trigger_kind"] for item in ingress.received}
                self.assertEqual(kinds, {"tcp", "unix"})
            finally:
                stop.set()
                t_tcp.join(timeout=2)
                t_unix.join(timeout=2)
                ingress.close()

    def test_audio_frequency_goertzel_dtmf_and_peak_detection(self):
        # Single-frequency 1000Hz detector hits 1000Hz and rejects 440Hz.
        det_1k = GoertzelFrequencyDetector(sample_rate=16000, target_hz=1000.0)
        pcm_1k = synthesize_pcm16_sine(1000.0, sample_rate=16000, duration_sec=0.1)
        pcm_440 = synthesize_pcm16_sine(440.0, sample_rate=16000, duration_sec=0.1)
        hit = det_1k.analyze_pcm16(pcm_1k)
        self.assertIsNotNone(hit)
        self.assertEqual(hit.mode, "frequency")
        self.assertEqual(hit.target_hz, 1000.0)
        self.assertIsNone(det_1k.analyze_pcm16(pcm_440))

        # DTMF dual-tone decoder decodes '5' and '#'.
        det_dtmf = GoertzelFrequencyDetector(sample_rate=16000, dtmf=True)
        hit_5 = det_dtmf.analyze_pcm16(synthesize_dtmf_pcm16("5"))
        hit_hash = det_dtmf.analyze_pcm16(synthesize_dtmf_pcm16("#"))
        self.assertIsNotNone(hit_5)
        self.assertEqual(hit_5.dtmf_digit, "5")
        self.assertIsNotNone(hit_hash)
        self.assertEqual(hit_hash.dtmf_digit, "#")

        # Streaming audio watcher emits on target tone.
        emitted: list[dict] = []
        run_audio_frequency_watcher(
            detector=det_1k,
            emit=emitted.append,
            stop=threading.Event(),
            cooldown_sec=0.0,
            pcm_stream=io.BytesIO(pcm_440 + pcm_1k),
        )
        self.assertEqual(len(emitted), 1)
        self.assertEqual(emitted[0]["frequency_hz"], 1000.0)

    def test_bluetooth_thunderbolt_usb_and_fs_watch_detectors(self):
        bt_before = parse_macos_bluetooth_json(json.dumps({"SPBluetoothDataType": [{"device_connected": []}]}))
        bt_after = parse_macos_bluetooth_json(json.dumps({
            "SPBluetoothDataType": [{
                "device_connected": [{"AirPods Pro": {"device_address": "11:22:33:44:55:66", "device_rssi": -42}}]
            }]
        }))
        bt_events = diff_device_sets(bt_before, bt_after, name_filter="airpods")
        self.assertEqual(len(bt_events), 1)
        self.assertEqual(bt_events[0]["event"], "connected")
        self.assertEqual(bt_events[0]["device"]["name"], "AirPods Pro")

        linux_bt = parse_linux_bluetoothctl("Device AA:BB:CC:DD:EE:FF Keychron K2\n")
        self.assertIn("AA:BB:CC:DD:EE:FF", linux_bt)

        hw_before = parse_macos_thunderbolt_usb_json(json.dumps({"SPThunderboltDataType": [], "SPUSBDataType": []}))
        hw_after = parse_macos_thunderbolt_usb_json(json.dumps({
            "SPThunderboltDataType": [{"_name": "CalDigit TS4 Dock", "vendor_name": "CalDigit", "domain_uuid": "tb-1"}],
            "SPUSBDataType": [{"_name": "USB Bus", "_items": [{"_name": "YubiKey 5", "vendor_id": "0x1050", "product_id": "0x0407"}]}],
        }))
        hw_events = diff_device_sets(hw_before, hw_after)
        self.assertEqual(len(hw_events), 2)
        self.assertEqual({e["device"]["transport"] for e in hw_events}, {"thunderbolt", "usb"})

        linux_usb = parse_linux_lsusb("Bus 001 Device 004: ID 1050:0407 Yubico YubiKey\n")
        self.assertEqual(len(linux_usb), 1)

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            snap0 = scan_directory_snapshot(root, "*.txt")
            target = root / "hello.txt"
            target.write_text("v1", encoding="utf-8")
            snap1 = scan_directory_snapshot(root, "*.txt")
            self.assertEqual(diff_fs_snapshots(snap0, snap1)[0]["event"], "created")
            target.write_text("version-2", encoding="utf-8")
            snap2 = scan_directory_snapshot(root, "*.txt")
            self.assertEqual(diff_fs_snapshots(snap1, snap2)[0]["event"], "modified")
            target.unlink()
            snap3 = scan_directory_snapshot(root, "*.txt")
            self.assertEqual(diff_fs_snapshots(snap2, snap3)[0]["event"], "deleted")

    def test_http_call_and_twilio_poke_listener(self):
        parsed = parse_call_webhook_payload(
            "application/x-www-form-urlencoded",
            b"CallSid=CA123&From=%2B821012345678&CallStatus=ringing&Digits=1",
        )
        self.assertEqual(parsed["format"], "twilio_call")
        self.assertEqual(parsed["fields"]["CallSid"], "CA123")

        secret = "test-call-secret"
        call_token = "local-call-token"
        ingress = _MockMascIngress(secret)
        stop = threading.Event()
        sender = MascWebhookSender(url=ingress.url, secret=secret, protocol="masc_v1")
        call_l = HttpCallPokeListener(("127.0.0.1", 0), lambda p: sender.emit(p), auth_token=call_token)
        t_call = threading.Thread(target=call_l.serve, args=(stop,), daemon=True)
        t_call.start()
        try:
            req = Request(
                f"http://127.0.0.1:{call_l.bound_addr[1]}/call",
                data=b"CallSid=CA999&From=%2B15551234567&CallStatus=ringing",
                headers={
                    "Content-Type": "application/x-www-form-urlencoded",
                    "Authorization": f"Bearer {call_token}",
                },
                method="POST",
            )
            with urlopen(req, timeout=3.0) as resp:
                self.assertEqual(resp.status, 202)
            self.assertTrue(ingress.event.wait(timeout=3.0))
            self.assertEqual(ingress.received[0]["payload"]["trigger_kind"], "call_poke")
            self.assertEqual(ingress.received[0]["payload"]["format"], "twilio_call")
        finally:
            stop.set()
            t_call.join(timeout=2)
            ingress.close()


    def test_sender_supports_all_inbound_protocols_and_rejects_bad_urls(self):
        import base64
        with self.assertRaises(ValueError):
            MascWebhookSender(url="file:///etc/passwd", secret="k")
        std_key = "whsec_" + base64.b64encode(b"0123456789abcdef0123456789abcdef").decode("ascii")
        for proto in INBOUND_BRIDGE_PROTOCOLS:
            sec = std_key if proto == "standard_v1" else "test-secret-key"
            sender = MascWebhookSender(url="http://127.0.0.1:8935/api/v1/lane-webhooks/s/b", secret=sec, protocol=proto)
            body, headers = sender.build_request({"trigger_kind": "udp", "ok": True}, delivery_id="deliv-1")
            self.assertGreater(len(body), 0)
            self.assertEqual(headers["Content-Type"], "application/json")
            if proto == "standard_v1":
                self.assertEqual(headers["webhook-id"], "deliv-1")
                self.assertTrue(headers["webhook-signature"].startswith("v1,"))
            elif proto == "github_v1":
                self.assertTrue(headers["X-Hub-Signature-256"].startswith("sha256="))
            elif proto == "stripe_v1":
                self.assertIn("v1=", headers["Stripe-Signature"])
            elif proto == "slack_v1":
                self.assertTrue(headers["X-Slack-Signature"].startswith("v0="))
            elif proto == "linear_v1":
                self.assertEqual(headers["Linear-Delivery"], "deliv-1")
                self.assertIn("webhookTimestamp", json.loads(body.decode("utf-8")))
            elif proto == "bearer_v1":
                self.assertEqual(headers["Authorization"], "Bearer test-secret-key")
            elif proto == "hmac_sha256_v1":
                self.assertTrue(headers["X-Signature-256"].startswith("sha256="))
            elif proto == "masc_v1":
                self.assertTrue(headers["X-MASC-Signature"].startswith("sha256="))

    def test_security_and_edge_case_hardening(self):
        # 1. Nested OSC bundle recursion cap raises ValueError (not RecursionError).
        leaf = encode_osc_packet("/ok", 1)
        nested = leaf
        for _ in range(30):
            nested = b"#bundle\x00" + b"\x00" * 8 + struct.pack(">i", len(nested)) + nested
        with self.assertRaises(ValueError):
            decode_osc_packet(nested)

        # 2. NaN / Infinity JSON falls back to text instead of crashing allow_nan=False sender.
        from detectors import decode_udp_payload
        nan_udp = decode_udp_payload(b'{"v": NaN}')
        self.assertEqual(nan_udp["format"], "text")
        nan_call = parse_call_webhook_payload("application/json", b'{"v": Infinity}')
        self.assertEqual(nan_call["format"], "text")

        # 3. Null / non-object system_profiler output never crashes hardware watchers.
        self.assertEqual(parse_macos_bluetooth_json('{"SPBluetoothDataType": null}'), {})
        self.assertEqual(parse_macos_thunderbolt_usb_json("null"), {})

        # 4. Ultrasonic 18.5kHz works at 48kHz sample rate, and peak_db works alongside target_hz.
        ultra_pcm = synthesize_pcm16_sine(18500.0, sample_rate=48000, duration_sec=0.1, amplitude=0.6)
        ultra_det = GoertzelFrequencyDetector(sample_rate=48000, target_hz=18500.0, peak_db=-10.0)
        ultra_hit = ultra_det.analyze_pcm16(ultra_pcm)
        self.assertIsNotNone(ultra_hit)
        self.assertEqual(ultra_hit.mode, "frequency")
        loud_other = synthesize_pcm16_sine(500.0, sample_rate=48000, duration_sec=0.1, amplitude=0.8)
        peak_fallback = ultra_det.analyze_pcm16(loud_other)
        self.assertIsNotNone(peak_fallback)
        self.assertEqual(peak_fallback.mode, "peak")

        # 5. UnixSocketTriggerListener refuses to unlink a regular file.
        with tempfile.TemporaryDirectory() as tmp:
            victim = Path(tmp) / "regular.txt"
            victim.write_text("keep-me", encoding="utf-8")
            with self.assertRaises(PermissionError):
                UnixSocketTriggerListener(victim, lambda _p: None)
            self.assertEqual(victim.read_text(encoding="utf-8"), "keep-me")

        # 6. HttpCallPokeListener rejects bad Content-Length (400) and surfaces upstream failure (502).
        stop = threading.Event()
        def failing_emit(_payload):
            raise RuntimeError("upstream down")
        call_l = HttpCallPokeListener(("127.0.0.1", 0), failing_emit, auth_token="edge-tok")
        t_call = threading.Thread(target=call_l.serve, args=(stop,), daemon=True)
        t_call.start()
        try:
            with socket.create_connection(call_l.bound_addr, timeout=2.0) as raw_s:
                raw_s.sendall(
                    b"POST /call HTTP/1.1\r\n"
                    b"Host: localhost\r\n"
                    b"Authorization: Bearer edge-tok\r\n"
                    b"Content-Length: -5\r\n\r\n"
                )
                resp_head = raw_s.recv(256).decode("ascii", "replace")
                self.assertIn("400", resp_head)
            req = Request(
                f"http://127.0.0.1:{call_l.bound_addr[1]}/call",
                data=b"{}",
                headers={"Authorization": "Bearer edge-tok"},
                method="POST",
            )
            with self.assertRaises(HTTPError) as ctx:
                urlopen(req, timeout=3.0)
            self.assertEqual(ctx.exception.code, 502)
            ctx.exception.close()
        finally:
            stop.set()
            t_call.join(timeout=2)

    def test_http_call_listener_auth_method_csrf_transfer_encoding_and_concurrency(self):
        # Requires auth_token by default, and forbids unauthenticated remote bind.
        with self.assertRaises(ValueError):
            HttpCallPokeListener(("127.0.0.1", 0), lambda _p: None)
        with self.assertRaises(ValueError):
            HttpCallPokeListener(
                ("0.0.0.0", 0),
                lambda _p: None,
                allow_unauthenticated_local=True,
                allow_remote_bind=True,
            )

        emitted: list[dict] = []
        stop = threading.Event()
        token = "valid-http-signal-token"
        call_l = HttpCallPokeListener(("127.0.0.1", 0), emitted.append, auth_token=token)
        t_call = threading.Thread(target=call_l.serve, args=(stop,), daemon=True)
        t_call.start()
        base_url = f"http://127.0.0.1:{call_l.bound_addr[1]}/call"
        try:
            # 1. GET rejected with 405 + Allow: POST.
            with self.assertRaises(HTTPError) as ctx:
                urlopen(Request(base_url, headers={"Authorization": f"Bearer {token}"}, method="GET"), timeout=3.0)
            self.assertEqual(ctx.exception.code, 405)
            self.assertEqual(ctx.exception.headers.get("Allow"), "POST")
            ctx.exception.close()

            # 2. Cross-origin Origin header rejected with 403.
            with self.assertRaises(HTTPError) as ctx:
                urlopen(
                    Request(
                        base_url,
                        data=b"{}",
                        headers={"Authorization": f"Bearer {token}", "Origin": "https://evil.example"},
                        method="POST",
                    ),
                    timeout=3.0,
                )
            self.assertEqual(ctx.exception.code, 403)
            ctx.exception.close()

            # 3. Sec-Fetch-Site: cross-site rejected with 403.
            with self.assertRaises(HTTPError) as ctx:
                urlopen(
                    Request(
                        base_url,
                        data=b"{}",
                        headers={"Authorization": f"Bearer {token}", "Sec-Fetch-Site": "cross-site"},
                        method="POST",
                    ),
                    timeout=3.0,
                )
            self.assertEqual(ctx.exception.code, 403)
            ctx.exception.close()

            # 4. Missing or wrong auth token rejected with 401.
            for hdrs in [{}, {"Authorization": "Bearer wrong-token"}, {"X-Signal-Token": "wrong-token"}]:
                with self.assertRaises(HTTPError) as ctx:
                    urlopen(Request(base_url, data=b"{}", headers=hdrs, method="POST"), timeout=3.0)
                self.assertEqual(ctx.exception.code, 401)
                ctx.exception.close()

            # 5. Transfer-Encoding: chunked rejected with 411.
            with socket.create_connection(call_l.bound_addr, timeout=2.0) as raw_s:
                raw_s.sendall(
                    b"POST /call HTTP/1.1\r\n"
                    b"Host: 127.0.0.1\r\n"
                    + f"Authorization: Bearer {token}\r\n".encode("ascii")
                    + b"Transfer-Encoding: chunked\r\n\r\n0\r\n\r\n"
                )
                resp_head = raw_s.recv(512).decode("ascii", "replace")
                self.assertIn("411", resp_head)

            self.assertEqual(len(emitted), 0)

            # 6. Authenticated POST succeeds via Bearer and via X-Signal-Token.
            for hdrs in [{"Authorization": f"Bearer {token}"}, {"X-Signal-Token": token}]:
                with urlopen(
                    Request(base_url, data=b'{"ok":true}', headers=hdrs, method="POST"),
                    timeout=3.0,
                ) as resp:
                    self.assertEqual(resp.status, 202)
            self.assertEqual(len(emitted), 2)
        finally:
            stop.set()
            t_call.join(timeout=2)

        # 7. Concurrency gate rejects excess connection with 503 BEFORE spawning a thread.
        entered = threading.Event()
        release = threading.Event()

        def slow_emit(_payload: dict) -> None:
            entered.set()
            release.wait(timeout=3.0)

        stop2 = threading.Event()
        limited = HttpCallPokeListener(("127.0.0.1", 0), slow_emit, auth_token=token, max_concurrent=1)
        t_lim = threading.Thread(target=limited.serve, args=(stop2,), daemon=True)
        t_lim.start()
        try:
            url2 = f"http://127.0.0.1:{limited.bound_addr[1]}/call"
            first_status: list[int] = []

            def run_first() -> None:
                with urlopen(
                    Request(url2, data=b"{}", headers={"Authorization": f"Bearer {token}"}, method="POST"),
                    timeout=5.0,
                ) as resp:
                    first_status.append(resp.status)

            t_req1 = threading.Thread(target=run_first, daemon=True)
            t_req1.start()
            self.assertTrue(entered.wait(timeout=2.0))

            with self.assertRaises(HTTPError) as ctx:
                urlopen(
                    Request(url2, data=b"{}", headers={"Authorization": f"Bearer {token}"}, method="POST"),
                    timeout=2.0,
                )
            self.assertEqual(ctx.exception.code, 503)
            ctx.exception.close()

            release.set()
            t_req1.join(timeout=3.0)
            self.assertEqual(first_status, [202])
        finally:
            release.set()
            stop2.set()
            t_lim.join(timeout=2)

    def test_tcp_listener_blocks_http_csrf_caps_lines_and_guards_remote_bind(self):
        # 1. Non-loopback binds rejected unless allow_remote_bind=True.
        for bad_host in ("0.0.0.0", "::", "192.168.1.50", ""):
            with self.assertRaises(ValueError):
                TcpTriggerListener((bad_host, 0), lambda _p: None)
            with self.assertRaises(ValueError):
                UdpTriggerListener((bad_host, 0), lambda _p: None)
            with self.assertRaises(ValueError):
                HttpCallPokeListener((bad_host, 0), lambda _p: None, auth_token="tok")
        with self.assertRaises(ValueError):
            _parse_host_port("0.0.0.0:9101", allow_remote=False)
        self.assertEqual(_parse_host_port("127.0.0.1:9101", allow_remote=False), ("127.0.0.1", 9101))
        self.assertEqual(_parse_host_port("localhost:9101", allow_remote=False), ("localhost", 9101))

        # 2. Cross-protocol HTTP CSRF payloads abort immediately with 0 emitted triggers.
        emitted: list[dict] = []
        stop = threading.Event()
        tcp = TcpTriggerListener(
            ("127.0.0.1", 0),
            emitted.append,
            max_lines_per_connection=5,
            rate_limiter=TokenBucketRateLimiter(rate_per_sec=100.0, burst=100.0),
        )
        t_tcp = threading.Thread(target=tcp.serve, args=(stop,), daemon=True)
        t_tcp.start()
        try:
            for csrf_payload in (
                b'POST / HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 14\r\n\r\n{"evil":true}\n',
                b"GET /poke HTTP/1.1\r\nHost: localhost\r\n\r\n",
                b'Host: 127.0.0.1:9101\r\n{"evil":2}\n',
            ):
                with socket.create_connection(tcp.bound_addr, timeout=2.0) as s:
                    s.sendall(csrf_payload)
                    s.shutdown(socket.SHUT_WR)
                    s.recv(64)
            time.sleep(0.15)
            self.assertEqual(len(emitted), 0)

            # 3. Per-connection line cap bounds single connection flood.
            flood = "".join(f'{{"n":{i}}}\n' for i in range(25)).encode("utf-8")
            with socket.create_connection(tcp.bound_addr, timeout=2.0) as s:
                s.sendall(flood)
                s.shutdown(socket.SHUT_WR)
                s.recv(64)
            deadline = time.time() + 2.0
            while len(emitted) < 5 and time.time() < deadline:
                time.sleep(0.02)
            time.sleep(0.1)
            self.assertEqual(len(emitted), 5)
        finally:
            stop.set()
            t_tcp.join(timeout=2)

    def test_osc_decode_caps_args_bundle_elements_and_depth(self):
        # 256 args allowed; 257 args rejected.
        ok_pkt = encode_osc_packet("/ok", *range(256))
        decoded = decode_osc_packet(ok_pkt)
        self.assertEqual(len(decoded[0]["args"]), 256)

        too_many_args = encode_osc_packet("/too-many", *range(257))
        with self.assertRaises(ValueError):
            decode_osc_packet(too_many_args)

        # 128 bundle elements allowed; 129 rejected.
        leaf = encode_osc_packet("/m", 1)
        elem = struct.pack(">i", len(leaf)) + leaf
        bundle_128 = b"#bundle\x00" + b"\x00" * 8 + (elem * 128)
        self.assertEqual(len(decode_osc_packet(bundle_128)), 128)
        bundle_129 = b"#bundle\x00" + b"\x00" * 8 + (elem * 129)
        with self.assertRaises(ValueError):
            decode_osc_packet(bundle_129)

        # Nested bundle tree exceeding 128 total elements rejected (shared budget).
        sub_bundle = b"#bundle\x00" + b"\x00" * 8 + (elem * 20)
        sub_elem = struct.pack(">i", len(sub_bundle)) + sub_bundle
        nested_many = b"#bundle\x00" + b"\x00" * 8 + (sub_elem * 7)  # 7 + 140 > 128
        with self.assertRaises(ValueError):
            decode_osc_packet(nested_many)

        # Depth > 8 rejected.
        deep = leaf
        for _ in range(9):
            deep = b"#bundle\x00" + b"\x00" * 8 + struct.pack(">i", len(deep)) + deep
        with self.assertRaises(ValueError):
            decode_osc_packet(deep)

    def test_scan_directory_snapshot_blocks_traversal_and_symlink_escapes(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            root = base / "inbox"
            outside = base / "outside"
            root.mkdir()
            outside.mkdir()
            (outside / "secret.txt").write_text("top-secret", encoding="utf-8")
            (root / "real_sub").mkdir()
            (root / "real_sub" / "ok.txt").write_text("hello", encoding="utf-8")
            # Symlink parent escaping root & direct file symlink escaping root.
            os.symlink(outside, root / "escape_dir")
            os.symlink(outside / "secret.txt", root / "escape_file.txt")

            with self.assertRaises(ValueError):
                scan_directory_snapshot(root, "/tmp/*")
            with self.assertRaises(ValueError):
                scan_directory_snapshot(root, "../outside/*")
            with self.assertRaises(ValueError):
                scan_directory_snapshot(root, "real_sub/../../outside/*")

            snap = scan_directory_snapshot(root, "**/*")
            self.assertEqual(set(snap.keys()), {str(Path("real_sub") / "ok.txt")})
            snap_shallow = scan_directory_snapshot(root, "*/*")
            self.assertEqual(set(snap_shallow.keys()), {str(Path("real_sub") / "ok.txt")})

    def test_unix_socket_listener_preserves_rival_socket_on_eaddrinuse(self):
        emitted: list[dict] = []
        stop = threading.Event()
        with tempfile.TemporaryDirectory() as tmp:
            sock_path = Path(tmp) / "rival.sock"
            first = UnixSocketTriggerListener(sock_path, emitted.append, max_lines_per_connection=3)
            orig_st = os.lstat(sock_path)
            t_first = threading.Thread(target=first.serve, args=(stop,), daemon=True)
            t_first.start()
            try:
                with self.assertRaises(OSError) as ctx:
                    UnixSocketTriggerListener(sock_path, lambda _p: None)
                self.assertEqual(ctx.exception.errno, errno.EADDRINUSE)

                # Rival socket must remain untouched with identical (dev, ino).
                after_st = os.lstat(sock_path)
                self.assertEqual((after_st.st_dev, after_st.st_ino), (orig_st.st_dev, orig_st.st_ino))

                # First listener still accepts and enforces per-connection line cap.
                send_unix(str(sock_path), b'{"i":1}\n{"i":2}\n{"i":3}\n{"i":4}\n{"i":5}\n')
                deadline = time.time() + 2.0
                while len(emitted) < 3 and time.time() < deadline:
                    time.sleep(0.02)
                time.sleep(0.1)
                self.assertEqual(len(emitted), 3)
            finally:
                stop.set()
                t_first.join(timeout=2)
            # Shutdown unlinks our own bound socket cleanly.
            self.assertFalse(sock_path.exists())

            # Shutdown does NOT unlink a path whose inode changed after bind.
            other_path = Path(tmp) / "replaced.sock"
            listener = UnixSocketTriggerListener(other_path, lambda _p: None)
            try:
                other_path.unlink()
                replacement = Path(tmp) / "replaced.sock"
                replacement.write_text("do-not-delete", encoding="utf-8")
                listener.close()
                self.assertEqual(replacement.read_text(encoding="utf-8"), "do-not-delete")
            finally:
                listener.close()

    def test_rate_limiter_throttles_http_and_tcp_bursts(self):
        limiter = TokenBucketRateLimiter(rate_per_sec=0.1, burst=2.0)
        emitted: list[dict] = []
        stop = threading.Event()
        call_l = HttpCallPokeListener(
            ("127.0.0.1", 0),
            emitted.append,
            auth_token="rl-tok",
            rate_limiter=limiter,
        )
        t_call = threading.Thread(target=call_l.serve, args=(stop,), daemon=True)
        t_call.start()
        url = f"http://127.0.0.1:{call_l.bound_addr[1]}/call"
        try:
            for _ in range(2):
                with urlopen(
                    Request(url, data=b"{}", headers={"Authorization": "Bearer rl-tok"}, method="POST"),
                    timeout=3.0,
                ) as resp:
                    self.assertEqual(resp.status, 202)
            with self.assertRaises(HTTPError) as ctx:
                urlopen(
                    Request(url, data=b"{}", headers={"Authorization": "Bearer rl-tok"}, method="POST"),
                    timeout=3.0,
                )
            self.assertEqual(ctx.exception.code, 429)
            ctx.exception.close()
            self.assertEqual(len(emitted), 2)
        finally:
            stop.set()
            t_call.join(timeout=2)

    def test_device_watcher_establishes_baseline_after_initial_probe_failure(self):
        stop = threading.Event()
        emitted: list[dict] = []
        calls = 0
        dev_a = {"id": "usb-a", "name": "Dock A", "transport": "usb"}
        dev_b = {"id": "usb-b", "name": "YubiKey B", "transport": "usb"}

        def flaky_probe() -> dict[str, dict]:
            nonlocal calls
            calls += 1
            if calls == 1:
                raise subprocess.TimeoutExpired(cmd=["system_profiler"], timeout=10)
            if calls == 2:
                return {"usb-a": dev_a}
            if calls == 3:
                return {"usb-a": dev_a, "usb-b": dev_b}
            stop.set()
            return {"usb-b": dev_b}

        run_device_watcher(
            kind="thunderbolt_usb",
            probe=flaky_probe,
            emit=emitted.append,
            stop=stop,
            poll_interval=0.01,
        )
        # Call 1 failed, Call 2 established baseline (0 events), Call 3 added usb-b, Call 4 removed usb-a.
        self.assertEqual([(e["event"], e["device"]["id"]) for e in emitted], [
            ("connected", "usb-b"),
            ("disconnected", "usb-a"),
        ])


if __name__ == "__main__":
    unittest.main()
