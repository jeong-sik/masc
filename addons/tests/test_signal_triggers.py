"""End-to-end tests for addons/signal-triggers: stdio worker boundary + real UDP,
OSC, Wake-on-LAN, TCP, Unix Domain Socket, Goertzel audio Hz/DTMF/peak,
Bluetooth, Thunderbolt/USB, filesystem watcher, and HTTP Call/Poke listeners."""
from __future__ import annotations

from datetime import datetime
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
    MidiUdpTriggerListener,
    PortKnockListener,
    TcpTriggerListener,
    TokenBucketRateLimiter,
    UdpTriggerListener,
    UnixSocketTriggerListener,
    WebSocketTriggerListener,
    _parse_host_port,
    run_audio_frequency_watcher,
    run_cron_pulse_watcher,
    run_device_watcher,
    run_mqtt_subscriber,
    run_net_presence_watcher,
    run_serial_uart_watcher,
    run_sse_subscriber,
    send_midi_udp,
    send_mqtt,
    send_tcp,
    send_udp,
    send_unix,
    send_ws,
)
from detectors import (  # noqa: E402
    GoertzelFrequencyDetector,
    MQTT_CONNECT,
    MQTT_CONNACK,
    MQTT_PUBLISH,
    MQTT_PUBACK,
    MQTT_SUBSCRIBE,
    MQTT_SUBACK,
    build_wol_magic_packet,
    decode_midi_bytes,
    decode_osc_packet,
    detect_wol_magic_packet,
    diff_device_sets,
    diff_fs_snapshots,
    encode_midi_message,
    encode_osc_packet,
    midi_note_name,
    mqtt_decode_publish,
    mqtt_decode_remaining_length,
    mqtt_encode_publish,
    mqtt_encode_subscribe,
    mqtt_topic_matches,
    parse_call_webhook_payload,
    parse_cron_expression,
    parse_linux_bluetoothctl,
    parse_linux_lsusb,
    parse_linux_wifi_ssid,
    parse_macos_bluetooth_json,
    parse_macos_thunderbolt_usb_json,
    parse_macos_wifi_ssid,
    scan_directory_snapshot,
    ws_encode_frame,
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

    def test_real_port_knock_sequence_and_single_port_tcp_udp(self):
        # Non-loopback refused without allow_remote_bind.
        with self.assertRaises(ValueError):
            PortKnockListener("0.0.0.0", [0], lambda _p: None)

        secret = "test-knock-secret"
        ingress = _MockMascIngress(secret)
        sender = MascWebhookSender(url=ingress.url, secret=secret, protocol="masc_v1")
        stop = threading.Event()
        knock = PortKnockListener("127.0.0.1", [0, 0, 0], lambda p: sender.emit(p), protocol="tcp", window_sec=5.0)
        p1, p2, p3 = knock.bound_ports
        t_knock = threading.Thread(target=knock.serve, args=(stop,), daemon=True)
        t_knock.start()
        try:
            # Wrong sequence does not fire.
            for port in (p2, p1, p3):
                with socket.create_connection(("127.0.0.1", port), timeout=2.0):
                    pass
            time.sleep(0.15)
            self.assertEqual(len(ingress.received), 0)

            # Exact sequence p1 -> p2 -> p3 with zero bytes sent triggers immediately.
            for port in (p1, p2, p3):
                with socket.create_connection(("127.0.0.1", port), timeout=2.0):
                    pass
            self.assertTrue(ingress.event.wait(timeout=3.0))
            payload = ingress.received[0]["payload"]
            self.assertEqual(payload["trigger_kind"], "port_knock")
            self.assertEqual(payload["protocol"], "tcp")
            self.assertEqual(payload["sequence"], [p1, p2, p3])
        finally:
            stop.set()
            t_knock.join(timeout=2)
            ingress.close()

        # Single-port UDP knock fires on first probe.
        udp_events: list[dict] = []
        stop2 = threading.Event()
        udp_knock = PortKnockListener("127.0.0.1", [0], udp_events.append, protocol="udp")
        t_uk = threading.Thread(target=udp_knock.serve, args=(stop2,), daemon=True)
        t_uk.start()
        try:
            send_udp(f"127.0.0.1:{udp_knock.bound_ports[0]}", b"knock")
            deadline = time.time() + 2.0
            while not udp_events and time.time() < deadline:
                time.sleep(0.02)
            self.assertEqual(len(udp_events), 1)
            self.assertEqual(udp_events[0]["protocol"], "udp")
        finally:
            stop2.set()
            t_uk.join(timeout=2)

    def test_real_websocket_rfc6455_server_client_and_security(self):
        with self.assertRaises(ValueError):
            WebSocketTriggerListener(("127.0.0.1", 0), lambda _p: None)

        secret = "test-ws-secret"
        ingress = _MockMascIngress(secret)
        sender = MascWebhookSender(url=ingress.url, secret=secret, protocol="masc_v1")
        stop = threading.Event()
        ws = WebSocketTriggerListener(("127.0.0.1", 0), lambda p: sender.emit(p), auth_token="ws-tok-123")
        t_ws = threading.Thread(target=ws.serve, args=(stop,), daemon=True)
        t_ws.start()
        host, port = ws.bound_addr
        try:
            # 1. Cross-origin handshake rejected with 403.
            with socket.create_connection((host, port), timeout=2.0) as s:
                s.sendall(
                    b"GET / HTTP/1.1\r\nHost: localhost\r\nOrigin: https://evil.example\r\n"
                    b"Upgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n"
                    b"Authorization: Bearer ws-tok-123\r\n\r\n"
                )
                self.assertIn("403", s.recv(256).decode("ascii", "replace"))

            # 2. Missing token rejected with 401.
            with self.assertRaises(RuntimeError):
                send_ws(f"ws://{host}:{port}/", b'{"denied":true}')

            # 3. Valid RFC 6455 client handshake + masked JSON frame forwarded signed to MASC.
            send_ws(f"ws://{host}:{port}/", b'{"wake":"websocket","scene":"live"}', token="ws-tok-123")
            self.assertTrue(ingress.event.wait(timeout=3.0))
            payload = ingress.received[0]["payload"]
            self.assertEqual(payload["trigger_kind"], "websocket")
            self.assertEqual(payload["format"], "json")
            self.assertEqual(payload["data"]["scene"], "live")

            # 4. Unmasked client frame rejected (never emitted).
            before_count = len(ingress.received)
            with socket.create_connection((host, port), timeout=2.0) as s:
                s.sendall(
                    b"GET / HTTP/1.1\r\nHost: localhost\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                    b"Sec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nAuthorization: Bearer ws-tok-123\r\n\r\n"
                )
                self.assertIn("101", s.recv(512).decode("ascii", "replace"))
                s.sendall(ws_encode_frame(b'{"unmasked":true}', mask=False))
                time.sleep(0.15)
            self.assertEqual(len(ingress.received), before_count)
        finally:
            stop.set()
            t_ws.join(timeout=2)
            ingress.close()

    def test_real_mqtt_311_subscriber_and_one_shot_publisher(self):
        self.assertTrue(mqtt_topic_matches("home/+/motion", "home/kitchen/motion"))
        self.assertTrue(mqtt_topic_matches("home/#", "home/a/b/c"))
        self.assertFalse(mqtt_topic_matches("home/+/motion", "home/a/b/motion"))
        # MQTT 3.1.1 §4.7.2: leading '#' / '+' must not match '$'-prefixed topics.
        self.assertFalse(mqtt_topic_matches("#", "$SYS/broker/uptime"))
        self.assertFalse(mqtt_topic_matches("+/broker/uptime", "$SYS/broker/uptime"))
        self.assertTrue(mqtt_topic_matches("$SYS/#", "$SYS/broker/uptime"))
        # MQTT 3.1.1 §4.7.3-1: empty or malformed topic filters are rejected.
        with self.assertRaises(ValueError):
            mqtt_encode_subscribe(1, [""])
        with self.assertRaises(ValueError):
            mqtt_encode_subscribe(1, ["home/#/door"])
        with self.assertRaises(ValueError):
            mqtt_encode_subscribe(1, ["home/a+/door"])

        pubacks: list[int] = []
        published_to_broker: list[dict] = []
        broker_stop = threading.Event()
        broker_sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        broker_sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        broker_sock.bind(("127.0.0.1", 0))
        broker_sock.listen(8)
        broker_sock.settimeout(0.25)
        broker_port = broker_sock.getsockname()[1]

        def read_pkt(conn: socket.socket) -> tuple[int, int, bytes]:
            first = conn.recv(1)
            if not first:
                raise EOFError
            pkt_type = first[0] >> 4
            flags = first[0] & 0x0F
            def read_exact(n: int) -> bytes:
                out = bytearray()
                while len(out) < n:
                    ch = conn.recv(n - len(out))
                    if not ch:
                        raise EOFError
                    out.extend(ch)
                return bytes(out)
            rem = mqtt_decode_remaining_length(read_exact)
            body = read_exact(rem) if rem > 0 else b""
            return pkt_type, flags, body

        def handle_broker_client(conn: socket.socket) -> None:
            with conn:
                conn.settimeout(3.0)
                try:
                    pkt_type, _, _ = read_pkt(conn)
                    if pkt_type != MQTT_CONNECT:
                        return
                    conn.sendall(bytes([MQTT_CONNACK << 4, 2, 0, 0]))
                    while not broker_stop.is_set():
                        pkt_type, flags, body = read_pkt(conn)
                        if pkt_type == MQTT_SUBSCRIBE:
                            pid = struct.unpack("!H", body[:2])[0]
                            conn.sendall(bytes([MQTT_SUBACK << 4, 3]) + struct.pack("!H", pid) + b"\x00")
                            # Unsubscribed topic must be filtered out by run_mqtt_subscriber.
                            conn.sendall(mqtt_encode_publish("other/secret", b'{"leak":true}', qos=0))
                            conn.sendall(mqtt_encode_publish("home/door/open", b'{"opened":true}', qos=1, packet_id=7))
                        elif pkt_type == MQTT_PUBACK:
                            pubacks.append(struct.unpack("!H", body[:2])[0])
                        elif pkt_type == MQTT_PUBLISH:
                            published_to_broker.append(mqtt_decode_publish(flags, body))
                        else:
                            break
                except (EOFError, OSError):
                    return

        def run_broker() -> None:
            try:
                while not broker_stop.is_set():
                    try:
                        conn, _ = broker_sock.accept()
                    except socket.timeout:
                        continue
                    threading.Thread(target=handle_broker_client, args=(conn,), daemon=True).start()
            finally:
                broker_sock.close()

        t_broker = threading.Thread(target=run_broker, daemon=True)
        t_broker.start()

        secret = "test-mqtt-secret"
        ingress = _MockMascIngress(secret)
        sender = MascWebhookSender(url=ingress.url, secret=secret, protocol="masc_v1")
        sub_stop = threading.Event()
        t_sub = threading.Thread(
            target=run_mqtt_subscriber,
            kwargs={
                "broker": f"127.0.0.1:{broker_port}",
                "topics": ["home/#"],
                "emit": lambda p: sender.emit(p),
                "stop": sub_stop,
            },
            daemon=True,
        )
        t_sub.start()
        try:
            self.assertTrue(ingress.event.wait(timeout=3.0))
            payload = ingress.received[0]["payload"]
            self.assertEqual(payload["trigger_kind"], "mqtt")
            self.assertEqual(payload["topic"], "home/door/open")
            self.assertEqual(payload["data"]["opened"], True)
            deadline = time.time() + 2.0
            while 7 not in pubacks and time.time() < deadline:
                time.sleep(0.02)
            self.assertIn(7, pubacks)

            send_mqtt(f"127.0.0.1:{broker_port}", "masc/cmd", b'{"led":1}')
            deadline = time.time() + 2.0
            while not published_to_broker and time.time() < deadline:
                time.sleep(0.02)
            self.assertEqual(published_to_broker[0]["topic"], "masc/cmd")
            self.assertEqual(published_to_broker[0]["data"]["led"], 1)
        finally:
            sub_stop.set()
            broker_stop.set()
            t_sub.join(timeout=2)
            t_broker.join(timeout=2)
            ingress.close()

    def test_real_sse_stream_subscriber(self):
        with self.assertRaises(ValueError):
            run_sse_subscriber(url="file:///etc/passwd", emit=lambda _p: None, stop=threading.Event())

        class SseHandler(BaseHTTPRequestHandler):
            def do_GET(self_h):
                if self_h.headers.get("Authorization") != "Bearer sse-tok":
                    self_h.send_response(401)
                    self_h.end_headers()
                    return
                stream = (
                    b": keepalive comment\n"
                    b"event: noise\ndata: ignored\n\n"
                    b"id: 42\nevent: deploy\ndata: {\"env\":\"prod\",\"ok\":true}\n\n"
                )
                self_h.send_response(200)
                self_h.send_header("Content-Type", "text/event-stream")
                self_h.send_header("Content-Length", str(len(stream)))
                self_h.end_headers()
                self_h.wfile.write(stream)

            def log_message(self_h, _fmt, *_args):
                return

        sse_srv = ThreadingHTTPServer(("127.0.0.1", 0), SseHandler)
        t_srv = threading.Thread(target=sse_srv.serve_forever, daemon=True)
        t_srv.start()

        secret = "test-sse-secret"
        ingress = _MockMascIngress(secret)
        sender = MascWebhookSender(url=ingress.url, secret=secret, protocol="masc_v1")
        stop = threading.Event()
        def on_sse(payload: dict) -> None:
            sender.emit(payload)
            stop.set()

        t_sse = threading.Thread(
            target=run_sse_subscriber,
            kwargs={
                "url": f"http://127.0.0.1:{sse_srv.server_address[1]}/events",
                "emit": on_sse,
                "stop": stop,
                "event_filter": "deploy",
                "auth_token": "sse-tok",
            },
            daemon=True,
        )
        t_sse.start()
        try:
            self.assertTrue(ingress.event.wait(timeout=3.0))
            payload = ingress.received[0]["payload"]
            self.assertEqual(payload["trigger_kind"], "sse")
            self.assertEqual(payload["event"], "deploy")
            self.assertEqual(payload["id"], "42")
            self.assertEqual(payload["data"]["env"], "prod")
        finally:
            stop.set()
            t_sse.join(timeout=2)
            sse_srv.shutdown()
            sse_srv.server_close()
            ingress.close()

    def test_real_midi_udp_rtp_midi_and_serial_pty(self):
        self.assertEqual(midi_note_name(60), "C4")
        self.assertEqual(midi_note_name(69), "A4")

        # RTP-MIDI (RFC 6295): V=2 (0x80), PT=97 (0x61), 10-byte RTP tail, cmd header len=3 (0x03), Note On ch2 note 64 vel 99.
        rtp_pkt = bytes([0x80, 0x61]) + b"\x00" * 10 + bytes([0x03]) + encode_midi_message("note_on", 2, 64, 99)
        rtp_msgs = decode_midi_bytes(rtp_pkt)
        self.assertEqual(len(rtp_msgs), 1)
        self.assertEqual(rtp_msgs[0]["note_name"], "E4")
        self.assertEqual(rtp_msgs[0]["channel"], 2)

        # Real UDP MIDI listener + one-shot emitter.
        midi_events: list[dict] = []
        stop = threading.Event()
        midi_l = MidiUdpTriggerListener(("127.0.0.1", 0), midi_events.append, channel_filter=1)
        t_m = threading.Thread(target=midi_l.serve, args=(stop,), daemon=True)
        t_m.start()
        try:
            send_midi_udp(f"127.0.0.1:{midi_l.bound_addr[1]}", "note_on", 2, 60, 127)  # filtered out
            send_midi_udp(f"127.0.0.1:{midi_l.bound_addr[1]}", "note_on", 1, 60, 127)  # matches ch 1
            deadline = time.time() + 2.0
            while not midi_events and time.time() < deadline:
                time.sleep(0.02)
            self.assertEqual(len(midi_events), 1)
            self.assertEqual(midi_events[0]["messages"][0]["note_name"], "C4")
        finally:
            stop.set()
            t_m.join(timeout=2)

        # Real POSIX PTY serial/UART test (zero pyserial needed).
        master_fd, slave_fd = os.openpty()
        serial_events: list[dict] = []
        ser_stop = threading.Event()
        t_ser = threading.Thread(
            target=run_serial_uart_watcher,
            kwargs={
                "device": "/dev/pty-test",
                "emit": serial_events.append,
                "stop": ser_stop,
                "baudrate": 115200,
                "fd": slave_fd,
                "configure_termios": False,
            },
            daemon=True,
        )
        t_ser.start()
        try:
            os.write(master_fd, b'{"sensor":"nfc","uid":"04A1B2"}\n')
            deadline = time.time() + 2.0
            while not serial_events and time.time() < deadline:
                time.sleep(0.02)
            self.assertEqual(len(serial_events), 1)
            self.assertEqual(serial_events[0]["trigger_kind"], "serial_uart")
            self.assertEqual(serial_events[0]["data"]["uid"], "04A1B2")
        finally:
            ser_stop.set()
            t_ser.join(timeout=2)
            os.close(master_fd)
            os.close(slave_fd)

    def test_net_presence_wifi_and_cron_pulse(self):
        self.assertEqual(parse_macos_wifi_ssid("Current Wi-Fi Network: Office-5G\n"), "Office-5G")
        self.assertIsNone(parse_macos_wifi_ssid("You are not associated with an AirPort network.\n"))
        self.assertEqual(parse_linux_wifi_ssid("no:Cafe\nyes:Home-Fiber\n"), "Home-Fiber")

        # Wi-Fi SSID transition + TCP host reachability transition (no startup flood).
        ssids = iter(["Home", "Office", "Office"])
        ups = iter([True, False, True])
        net_events: list[dict] = []
        net_stop = threading.Event()

        def probe_wifi() -> str | None:
            try:
                return next(ssids)
            except StopIteration:
                net_stop.set()
                return "Office"

        def probe_tcp(_target: tuple[str, int]) -> bool:
            try:
                return next(ups)
            except StopIteration:
                net_stop.set()
                return True

        run_net_presence_watcher(
            emit=net_events.append,
            stop=net_stop,
            tcp_target=("127.0.0.1", 9999),
            watch_wifi=True,
            poll_interval=0.01,
            wifi_probe=probe_wifi,
            tcp_probe=probe_tcp,
        )
        kinds = [e["event"] for e in net_events]
        self.assertIn("ssid_changed", kinds)
        self.assertIn("offline", kinds)
        self.assertIn("online", kinds)

        # 5-field cron expression matching (incl. step, Sunday=7, and range step).
        sched = parse_cron_expression("5/15 9 * * 1-5")
        self.assertTrue(sched.matches(datetime(2026, 12, 14, 9, 5)))   # Mon 09:05
        self.assertTrue(sched.matches(datetime(2026, 12, 14, 9, 20)))  # Mon 09:20
        self.assertFalse(sched.matches(datetime(2026, 12, 13, 9, 5)))  # Sun 09:05
        sun_sched = parse_cron_expression("0 10 * * 7")
        self.assertTrue(sun_sched.matches(datetime(2026, 12, 13, 10, 0)))  # Sunday
        with self.assertRaises(ValueError):
            parse_cron_expression("99 * * * *")

        # Cron + interval pulse watcher emits both cleanly.
        pulse_events: list[dict] = []
        p_stop = threading.Event()
        def on_pulse(ev: dict) -> None:
            pulse_events.append(ev)
            if len(pulse_events) >= 2:
                p_stop.set()

        run_cron_pulse_watcher(
            emit=on_pulse,
            stop=p_stop,
            cron_schedule=parse_cron_expression("* * * * *"),
            interval_sec=0.05,
            now_fn=lambda: datetime(2026, 12, 14, 9, 0),
        )
        modes = {e["mode"] for e in pulse_events}
        self.assertEqual(modes, {"cron", "interval"})

    def test_phase4_security_and_protocol_edge_cases(self):
        from detectors import PortKnockTracker, SseEventParser, mqtt_encode_connect, ws_accept_key

        # P0-1: --serial-device refuses regular files (prevents local file exfiltration).
        with tempfile.TemporaryDirectory() as tmp:
            secret_file = Path(tmp) / "secret.txt"
            secret_file.write_text("do-not-read\n", encoding="utf-8")
            with self.assertRaises(PermissionError):
                run_serial_uart_watcher(
                    device=str(secret_file),
                    emit=lambda _p: None,
                    stop=threading.Event(),
                    configure_termios=False,
                )

        # P0-3 & P1-1: SSE parser rejects CRLF/non-ASCII Last-Event-ID and Unicode superscript retry.
        sse_p = SseEventParser()
        sse_p.feed_line("id: bad\rX-Evil: 1")
        self.assertIsNone(sse_p.last_event_id)
        sse_p.feed_line("id: 한글-1")
        self.assertIsNone(sse_p.last_event_id)
        sse_p.feed_line("retry: ²")
        self.assertIsNone(sse_p.retry_ms)
        sse_p.feed_line("id: ok-123")
        self.assertEqual(sse_p.last_event_id, "ok-123")
        sse_p.feed_line("data: part1")
        sse_p.mark_oversized()
        self.assertIsNone(sse_p.feed_line(""))

        # P1-2 & P1-3: WebSocket key validation & send_ws CRLF rejection.
        with self.assertRaises(ValueError):
            ws_accept_key("not-16-bytes")
        with self.assertRaises(ValueError):
            send_ws("ws://127.0.0.1:9103/", b"hi", token="abc\r\nX-Injected: 1")

        # P1-5: Duplicate-port knock [7001, 7001, 7002] matches on 7001,7001,7001,7002; NaN rejected.
        with self.assertRaises(ValueError):
            PortKnockTracker([7001, 7002], window_sec=float("nan"))
        tracker = PortKnockTracker([7001, 7001, 7002], window_sec=10.0)
        self.assertFalse(tracker.record_knock("127.0.0.1", 7001, 1.0))
        self.assertFalse(tracker.record_knock("127.0.0.1", 7001, 2.0))
        self.assertFalse(tracker.record_knock("127.0.0.1", 7001, 3.0))
        self.assertTrue(tracker.record_knock("127.0.0.1", 7002, 4.0))

        # P1-6: MQTT 3.1.1 rejects password without username.
        with self.assertRaises(ValueError):
            mqtt_encode_connect("cid", username=None, password="pw")

        # P1-8 & P2-3: NaN interval rejected; */1 day-of-month stays wildcard for Monday-only cron.
        with self.assertRaises(ValueError):
            run_cron_pulse_watcher(emit=lambda _p: None, stop=threading.Event(), interval_sec=float("nan"))
        mon_only = parse_cron_expression("0 9 */1 * 1")
        self.assertTrue(mon_only.matches(datetime(2026, 12, 14, 9, 0)))   # Monday
        self.assertFalse(mon_only.matches(datetime(2026, 12, 15, 9, 0)))  # Tuesday

        # P1-9 & Round-2 P0: Raw 15-byte MIDI 1.0 starting with Note On note 97 (0x61) is NOT misclassified
        # as RTP-MIDI, and truncated MIDI bytes never infinite-loop.
        raw_midi_97 = encode_midi_message("note_on", 1, 97, 100) * 5
        decoded_97 = decode_midi_bytes(raw_midi_97)
        self.assertEqual(len(decoded_97), 5)
        self.assertEqual(decoded_97[0]["note"], 97)
        self.assertEqual(decode_midi_bytes(b"\x90\x3c"), [])
        resynced = decode_midi_bytes(b"\x90\x3c\x80\x3c\x00")
        self.assertEqual(len(resynced), 1)
        self.assertEqual(resynced[0]["type"], "note_off")
        self.assertEqual(resynced[0]["note"], 60)

        # P1-7: Linux Wi-Fi SSID with colon preserved; macOS <redacted> filtered.
        self.assertEqual(parse_linux_wifi_ssid("Cafe:Guest\n"), "Cafe:Guest")
        self.assertEqual(parse_linux_wifi_ssid("yes:Cafe\\:Guest\n", nmcli=True), "Cafe:Guest")
        self.assertIsNone(parse_macos_wifi_ssid("Current Wi-Fi Network: <redacted>\n"))

        # P0-2 & P1-2: WebSocket fragmented frame reassembly & duplicate Sec-Fetch-Site rejection.
        ws_events: list[dict] = []
        stop = threading.Event()
        ws = WebSocketTriggerListener(("127.0.0.1", 0), ws_events.append, auth_token="frag-tok")
        t_ws = threading.Thread(target=ws.serve, args=(stop,), daemon=True)
        t_ws.start()
        host, port = ws.bound_addr
        try:
            # Duplicate Sec-Fetch-Site smuggling rejected with 403.
            with socket.create_connection((host, port), timeout=2.0) as s:
                s.sendall(
                    b"GET / HTTP/1.1\r\nHost: localhost\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                    b"Sec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n"
                    b"Sec-Fetch-Site: cross-site\r\nSec-Fetch-Site: same-origin\r\n"
                    b"Authorization: Bearer frag-tok\r\n\r\n"
                )
                self.assertIn("403", s.recv(256).decode("ascii", "replace"))

            # Fragmented TEXT frame (FIN=0, TEXT) + continuation (FIN=1, CONT) reassembled cleanly.
            with socket.create_connection((host, port), timeout=2.0) as s:
                s.sendall(
                    b"GET / HTTP/1.1\r\nHost: localhost\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                    b"Sec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n"
                    b"Authorization: Bearer frag-tok\r\n\r\n"
                )
                self.assertIn("101", s.recv(512).decode("ascii", "replace"))
                # Frame 1: FIN=0, opcode=TEXT, masked
                f1 = bytearray(ws_encode_frame(b'{"frag":', opcode=0x1, mask=True))
                f1[0] &= 0x7F  # clear FIN
                # Frame 2: FIN=1, opcode=CONT (0x0), masked
                f2 = ws_encode_frame(b'"reassembled"}', opcode=0x0, mask=True)
                s.sendall(bytes(f1))
                time.sleep(0.05)
                s.sendall(f2)
                s.sendall(ws_encode_frame(b"", opcode=0x8, mask=True))
            deadline = time.time() + 2.0
            while not ws_events and time.time() < deadline:
                time.sleep(0.02)
            self.assertEqual(len(ws_events), 1)
            self.assertEqual(ws_events[0]["data"]["frag"], "reassembled")
        finally:
            stop.set()
            t_ws.join(timeout=2)

    def test_sse_idle_stream_and_chunked_disconnect_reconnect(self):
        # 1. Idle SSE stream stays on one TCP connection past connect_timeout
        #    without SocketIO timeout poisoning.
        idle_requests = 0

        class IdleSseHandler(BaseHTTPRequestHandler):
            def do_GET(self_h):
                nonlocal idle_requests
                idle_requests += 1
                self_h.send_response(200)
                self_h.send_header("Content-Type", "text/event-stream")
                self_h.end_headers()
                self_h.wfile.write(b"id: 1\ndata: first\n\n")
                self_h.wfile.flush()
                time.sleep(0.35)
                try:
                    self_h.wfile.write(b"id: 2\ndata: second\n\n")
                    self_h.wfile.flush()
                except OSError:
                    pass

            def log_message(self_h, _fmt, *_args):
                return

        idle_srv = ThreadingHTTPServer(("127.0.0.1", 0), IdleSseHandler)
        t_idle_srv = threading.Thread(target=idle_srv.serve_forever, daemon=True)
        t_idle_srv.start()
        idle_events: list[dict] = []
        idle_stop = threading.Event()

        def on_idle(ev: dict) -> None:
            idle_events.append(ev)
            if len(idle_events) >= 2:
                idle_stop.set()

        t_idle = threading.Thread(
            target=run_sse_subscriber,
            kwargs={
                "url": f"http://127.0.0.1:{idle_srv.server_address[1]}/idle",
                "emit": on_idle,
                "stop": idle_stop,
                "connect_timeout": 0.15,
            },
            daemon=True,
        )
        t_idle.start()
        try:
            deadline = time.time() + 3.0
            while len(idle_events) < 2 and time.time() < deadline:
                time.sleep(0.02)
            self.assertEqual([e["id"] for e in idle_events[:2]], ["1", "2"])
            self.assertEqual(idle_requests, 1)
        finally:
            idle_stop.set()
            t_idle.join(timeout=2)
            idle_srv.shutdown()
            idle_srv.server_close()

        # 2. Chunked SSE abrupt disconnect raises http.client.IncompleteRead
        #    and reconnects cleanly with Last-Event-ID.
        seen_last_ids: list[str | None] = []
        srv_sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        srv_sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        srv_sock.bind(("127.0.0.1", 0))
        srv_sock.listen(4)
        srv_sock.settimeout(0.25)
        srv_port = srv_sock.getsockname()[1]
        chunk_stop = threading.Event()

        def chunked_server() -> None:
            attempt = 0
            try:
                while not chunk_stop.is_set() and attempt < 2:
                    try:
                        conn, _ = srv_sock.accept()
                    except socket.timeout:
                        continue
                    attempt += 1
                    with conn:
                        req_raw = conn.recv(4096).decode("iso-8859-1", "replace")
                        last_id: str | None = None
                        for line in req_raw.split("\r\n"):
                            if line.lower().startswith("last-event-id:"):
                                last_id = line.split(":", 1)[1].strip()
                        seen_last_ids.append(last_id)
                        headers = (
                            b"HTTP/1.1 200 OK\r\n"
                            b"Content-Type: text/event-stream\r\n"
                            b"Transfer-Encoding: chunked\r\n\r\n"
                        )
                        if attempt == 1:
                            body = b"retry: 200\nid: c1\ndata: before-drop\n\n"
                            # Send a chunk followed by a truncated chunk header (no 0\r\n\r\n)
                            # to trigger http.client.IncompleteRead on disconnect.
                            conn.sendall(
                                headers
                                + f"{len(body):x}\r\n".encode("ascii")
                                + body
                                + b"\r\n10\r\npartial"
                            )
                        else:
                            body = b"id: c2\ndata: after-reconnect\n\n"
                            conn.sendall(
                                headers
                                + f"{len(body):x}\r\n".encode("ascii")
                                + body
                                + b"\r\n0\r\n\r\n"
                            )
            finally:
                srv_sock.close()

        t_csrv = threading.Thread(target=chunked_server, daemon=True)
        t_csrv.start()
        chunk_events: list[dict] = []
        sub_stop = threading.Event()

        def on_chunk(ev: dict) -> None:
            chunk_events.append(ev)
            if len(chunk_events) >= 2:
                sub_stop.set()

        t_csub = threading.Thread(
            target=run_sse_subscriber,
            kwargs={
                "url": f"http://127.0.0.1:{srv_port}/chunked",
                "emit": on_chunk,
                "stop": sub_stop,
            },
            daemon=True,
        )
        t_csub.start()
        try:
            deadline = time.time() + 4.0
            while len(chunk_events) < 2 and time.time() < deadline:
                time.sleep(0.02)
            self.assertEqual([e["id"] for e in chunk_events[:2]], ["c1", "c2"])
            self.assertEqual(seen_last_ids[:2], [None, "c1"])
        finally:
            sub_stop.set()
            chunk_stop.set()
            t_csub.join(timeout=2)
            t_csrv.join(timeout=2)

        # 3. Graceful stop while blocked on an idle SSE stream exits cleanly
        #    without AttributeError or cross-thread resp.close() races.
        hang_release = threading.Event()
        hang_connected = threading.Event()

        class HangSseHandler(BaseHTTPRequestHandler):
            def do_GET(self_h):
                self_h.send_response(200)
                self_h.send_header("Content-Type", "text/event-stream")
                self_h.end_headers()
                self_h.wfile.write(b": ready\n\n")
                self_h.wfile.flush()
                hang_connected.set()
                hang_release.wait(timeout=3.0)

            def log_message(self_h, _fmt, *_args):
                return

        hang_srv = ThreadingHTTPServer(("127.0.0.1", 0), HangSseHandler)
        t_hsrv = threading.Thread(target=hang_srv.serve_forever, daemon=True)
        t_hsrv.start()
        hang_stop = threading.Event()
        uncaught: list[BaseException] = []

        def run_guarded_sse() -> None:
            try:
                run_sse_subscriber(
                    url=f"http://127.0.0.1:{hang_srv.server_address[1]}/hang",
                    emit=lambda _e: None,
                    stop=hang_stop,
                    connect_timeout=0.5,
                )
            except BaseException as err:  # noqa: BLE001
                uncaught.append(err)

        t_hsub = threading.Thread(target=run_guarded_sse, daemon=True)
        t_hsub.start()
        try:
            self.assertTrue(hang_connected.wait(timeout=2.0))
            time.sleep(0.05)
            hang_stop.set()
            t_hsub.join(timeout=2.0)
            self.assertFalse(t_hsub.is_alive())
            self.assertEqual(uncaught, [])
        finally:
            hang_stop.set()
            hang_release.set()
            t_hsub.join(timeout=2)
            hang_srv.shutdown()
            hang_srv.server_close()

    def test_ipv6_loopback_listeners_and_emitters(self):
        if not socket.has_ipv6:
            self.skipTest("IPv6 not supported in this environment")
        # Verify ::1 bind capability before running assertions.
        try:
            probe = socket.socket(socket.AF_INET6, socket.SOCK_STREAM)
            try:
                probe.bind(("::1", 0))
            finally:
                probe.close()
        except OSError:
            self.skipTest("IPv6 loopback ::1 unavailable")

        # 1. PortKnockListener on ::1 (UDP)
        knock_events: list[dict] = []
        stop = threading.Event()
        knock = PortKnockListener("::1", [0], knock_events.append, protocol="udp")
        t_k = threading.Thread(target=knock.serve, args=(stop,), daemon=True)
        t_k.start()
        try:
            send_udp(f"[::1]:{knock.bound_ports[0]}", b"knock6")
            deadline = time.time() + 2.0
            while not knock_events and time.time() < deadline:
                time.sleep(0.02)
            self.assertEqual(len(knock_events), 1)
            self.assertEqual(knock_events[0]["peer"], "::1")
        finally:
            stop.set()
            t_k.join(timeout=2)

        # 2. WebSocketTriggerListener + send_ws on ::1
        ws_events: list[dict] = []
        ws_stop = threading.Event()
        ws = WebSocketTriggerListener(("::1", 0), ws_events.append, auth_token="v6-tok")
        t_ws = threading.Thread(target=ws.serve, args=(ws_stop,), daemon=True)
        t_ws.start()
        try:
            send_ws(f"ws://[::1]:{ws.bound_addr[1]}/", b'{"v6":true}', token="v6-tok")
            deadline = time.time() + 2.0
            while not ws_events and time.time() < deadline:
                time.sleep(0.02)
            self.assertEqual(len(ws_events), 1)
            self.assertEqual(ws_events[0]["data"]["v6"], True)
            self.assertTrue(ws_events[0]["peer"].startswith("[::1]:"))
        finally:
            ws_stop.set()
            t_ws.join(timeout=2)

        # 3. MidiUdpTriggerListener + send_midi_udp on ::1
        midi_events: list[dict] = []
        midi_stop = threading.Event()
        midi_l = MidiUdpTriggerListener(("::1", 0), midi_events.append, channel_filter=1)
        t_m = threading.Thread(target=midi_l.serve, args=(midi_stop,), daemon=True)
        t_m.start()
        try:
            send_midi_udp(f"[::1]:{midi_l.bound_addr[1]}", "note_on", 1, 60, 100)
            deadline = time.time() + 2.0
            while not midi_events and time.time() < deadline:
                time.sleep(0.02)
            self.assertEqual(len(midi_events), 1)
            self.assertTrue(midi_events[0]["peer"].startswith("[::1]:"))
        finally:
            midi_stop.set()
            t_m.join(timeout=2)

        # 4. HttpCallPokeListener on ::1 (IPv6 loopback)
        call_events: list[dict] = []
        call_stop = threading.Event()
        call_l = HttpCallPokeListener(("::1", 0), call_events.append, auth_token="v6-call-tok")
        t_c = threading.Thread(target=call_l.serve, args=(call_stop,), daemon=True)
        t_c.start()
        try:
            req = Request(
                f"http://[::1]:{call_l.bound_addr[1]}/poke",
                data=b'{"caller":"v6"}',
                headers={
                    "Content-Type": "application/json",
                    "Authorization": "Bearer v6-call-tok",
                },
                method="POST",
            )
            with urlopen(req, timeout=2) as resp:
                self.assertEqual(resp.status, 202)
            deadline = time.time() + 2.0
            while not call_events and time.time() < deadline:
                time.sleep(0.02)
            self.assertEqual(len(call_events), 1)
            self.assertEqual(call_events[0]["trigger_kind"], "call_poke")
            self.assertEqual(call_events[0]["data"]["caller"], "v6")
        finally:
            call_stop.set()
            t_c.join(timeout=2)

    def test_cli_mqtt_topic_prevalidation_nul_rejection_and_ipv6_net_presence_format(self):
        import bridge
        from detectors import mqtt_decode_publish, mqtt_encode_publish, mqtt_encode_subscribe

        # 1. Invalid --mqtt-topic fails CLI parsing upfront via SystemExit (never silent daemon crash)
        for bad_topic in ("bad/#/topic", "bad/+extra", "", "bad/\x00/topic"):
            with self.assertRaises(SystemExit) as cm:
                bridge.main([
                    "--url", "http://127.0.0.1:8935/webhooks/sig",
                    "--secret", "test-secret",
                    "--mqtt-broker", "127.0.0.1:1883",
                    "--mqtt-topic", bad_topic,
                ])
            self.assertEqual(cm.exception.code, 2)

        # 2. MQTT NUL byte rejected in subscribe, publish encode, and publish decode (MQTT 3.1.1 §1.5.3 / §4.7.3-2)
        with self.assertRaises(ValueError):
            mqtt_encode_subscribe(1, ["sensors/\x00/temp"], qos=0)
        with self.assertRaises(ValueError):
            mqtt_encode_publish("sensors/\x00/temp", b"1")
        bad_topic_bytes = b"a\x00b"
        raw_pub_body = len(bad_topic_bytes).to_bytes(2, "big") + bad_topic_bytes + b"ok"
        with self.assertRaises(ValueError):
            mqtt_decode_publish(0x00, raw_pub_body)

        # 3. IPv6 tcp_target in run_net_presence_watcher formats bracketed host:port via _format_peer_addr
        ups = iter([True, False])
        net_events: list[dict] = []
        net_stop = threading.Event()

        def probe_v6(_target: tuple[str, int]) -> bool:
            try:
                return next(ups)
            except StopIteration:
                net_stop.set()
                return False

        run_net_presence_watcher(
            emit=net_events.append,
            stop=net_stop,
            tcp_target=("::1", 9999),
            watch_wifi=False,
            poll_interval=0.01,
            tcp_probe=probe_v6,
        )
        self.assertEqual(len(net_events), 1)
        self.assertEqual(net_events[0]["target"], "[::1]:9999")


if __name__ == "__main__":
    unittest.main()
