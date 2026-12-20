"""Non-finite JSON encode/decode rejection across addons/signal-triggers."""
from __future__ import annotations

import io
from pathlib import Path
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest import mock

PACKAGE = Path(__file__).resolve().parents[1] / "signal-triggers"
sys.path.insert(0, str(PACKAGE))

import bridge  # noqa: E402
import detectors  # noqa: E402
import hub  # noqa: E402

NON_FINITE_FLOATS = (float("nan"), float("inf"), float("-inf"))
NON_FINITE_TOKENS = ("NaN", "Infinity", "-Infinity")


class SignalTriggersFiniteJsonTests(unittest.TestCase):
    def test_bluetooth_parser_rejects_non_finite_and_deep_json(self):
        for token in NON_FINITE_TOKENS:
            raw = f'{{"SPBluetoothDataType": [{{"device_connected": [{{"dev": {{"device_rssi": {token}}}}}]}}]}}'
            with self.assertRaises(ValueError):
                detectors.parse_macos_bluetooth_json(raw)
        nested = "[" * (detectors.MAX_JSON_DEPTH + 1) + "]" * (detectors.MAX_JSON_DEPTH + 1)
        with self.assertRaises(ValueError):
            detectors.parse_macos_bluetooth_json(nested)

    def test_thunderbolt_usb_parser_rejects_non_finite_and_deep_json(self):
        for token in NON_FINITE_TOKENS:
            raw = f'{{"SPThunderboltDataType": [{{"_name": "dock", "speed": {token}}}], "SPUSBDataType": []}}'
            with self.assertRaises(ValueError):
                detectors.parse_macos_thunderbolt_usb_json(raw)
        nested = "{" * (detectors.MAX_JSON_DEPTH + 1) + "}" * (detectors.MAX_JSON_DEPTH + 1)
        with self.assertRaises(ValueError):
            detectors.parse_macos_thunderbolt_usb_json(nested)

    def test_http_listener_send_json_rejects_non_finite(self):
        listener = bridge.HttpCallPokeListener(
            ("127.0.0.1", 0),
            emit=lambda _ev: None,
            allow_unauthenticated_local=True,
        )
        self.addCleanup(listener.server.server_close)
        handler = object.__new__(listener.server.RequestHandlerClass)
        handler.wfile = io.BytesIO()
        for bad in NON_FINITE_FLOATS:
            with self.assertRaises(ValueError):
                handler._send_json(200, {"ok": True, "bad": bad})
        self.assertEqual(handler.wfile.getvalue(), b"")

    def test_hub_dry_run_rejects_non_finite_route_id(self):
        with tempfile.NamedTemporaryFile("w", suffix=".json", encoding="utf-8") as cfg:
            cfg.write("{}")
            cfg.flush()
            for bad in NON_FINITE_FLOATS:
                fake_routes = [SimpleNamespace(id=bad)]
                with mock.patch.object(hub, "parse_hub_config_text", return_value=fake_routes), \
                     mock.patch.object(hub, "validate_route_spec", return_value=None), \
                     mock.patch.object(hub, "resolve_route_secrets", return_value=None):
                    with self.assertRaises(ValueError):
                        hub.main(["--config", cfg.name, "--dry-run"])


if __name__ == "__main__":
    unittest.main()
