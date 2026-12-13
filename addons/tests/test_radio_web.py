"""Tests for the embedded multi-channel web receiver, installer, and operator CLI.

HTTP tests use aiohttp when installed and skip cleanly on stdlib-only Python CI
environments while always running installer, operator CLI, and static UI checks.
"""

from __future__ import annotations

from datetime import datetime
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import tomllib
import unittest
from unittest.mock import patch
from zoneinfo import ZoneInfo

TESTS_DIR = Path(__file__).resolve().parent
ADDONS_DIR = TESTS_DIR.parent
REPO_ROOT = ADDONS_DIR.parent
RADIO_DIR = ADDONS_DIR / "radio"
for p in (TESTS_DIR, ADDONS_DIR, RADIO_DIR):
    if str(p) not in sys.path:
        sys.path.insert(0, str(p))

from air import AirEngine, LocalPlayback
from models import LiveConfig, PlaybackMode, SegmentKind, TrackSource
from search import TrackSearcher
from store import RadioStore
from voice import VoiceSynthesizer

try:
    from aiohttp.test_utils import TestClient, TestServer, unused_port
    import web as radio_web
except ModuleNotFoundError as exc:
    if exc.name != "aiohttp":
        raise
    TestClient = None
    TestServer = None
    unused_port = None
    radio_web = None


def _load_script(name: str):
    path = REPO_ROOT / "scripts" / name
    spec = importlib.util.spec_from_file_location(name.replace("-", "_").removesuffix(".py"), path)
    mod = importlib.util.module_from_spec(spec)
    assert spec and spec.loader
    spec.loader.exec_module(mod)
    return mod


SAMPLE_STATION_TOML = """
[station]
name = "Receiver Test FM"
motto = "Multi-channel receiver tests"
timezone = "Asia/Seoul"
language = "ko"
country = "KR"

[participants]
hosts = ["host-a", "host-b"]
panelists = ["host-b", "guest-c"]

[participants.credits]
host-a = "DJ Alpha"
host-b = "DJ Beta"
guest-c = "Guest Charlie"

[[channels]]
id = "main"
name = "Main Stream"
frequency = "FM 91.9"
default_host = "host-a"

  [[channels.shows]]
  start_hour = 0
  end_hour = 24
  title = "Main All Day"
  host = "host-a"
  panelists = ["host-b", "guest-c"]

[[channels]]
id = "cinema"
name = "Cinema Wave"
frequency = "FM 98.5"

  [[channels.shows]]
  start_hour = 16
  end_hour = 18
  title = "Cinema Scores"
  host = "host-b"
  panelists = ["guest-c"]
"""


class FakeVoice(VoiceSynthesizer):
    async def synthesize(self, speaker: str, words: str, *, key: str = "", language: str = "ko"):
        fname = f"voice_{speaker.replace('-', '_')}_test1234.mp3"
        p = self.audio_dir / fname
        p.write_bytes(b"ID30123456789ABCDEF")
        os.chmod(p, 0o600)
        return fname, 8.0


class InstallerAndCliTests(unittest.TestCase):
    def setUp(self):
        self.installer = _load_script("install-radio.py")
        self.ctl = _load_script("radio-ctl.py")

    def _base_args(self, root: Path, data_dir: Path, **overrides):
        ns = self.installer.build_parser().parse_args([
            "--base-path", str(root),
            "--masc-port", "8935",
            "--data-dir", str(data_dir),
            "--web-port", "19424",
            "--local-port", "19425",
            "--origin", "https://radio.example.org",
            "--local-channel", "main",
        ])
        for k, v in overrides.items():
            setattr(ns, k, v)
        return ns

    def test_installer_stages_multichannel_package_and_patchbay_cables(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "ws"
            root.mkdir(mode=0o700)
            (root / ".masc").mkdir(mode=0o700)
            data_dir = Path(tmp) / "radio-data"
            data_dir.mkdir(mode=0o700)
            cfg = data_dir / "station.toml"
            cfg.write_text(SAMPLE_STATION_TOML, encoding="utf-8")
            os.chmod(cfg, 0o600)

            res = self.installer.install_radio(self._base_args(root, data_dir))
            self.assertEqual(res["channels"], ["main", "cinema"])
            self.assertIn("mic-host-a", res["webhooks"])
            self.assertIn("mic-host-b", res["webhooks"])
            self.assertIn("panel-guest-c", res["webhooks"])
            self.assertIn("cue", res["webhooks"])
            self.assertIn("requests", res["webhooks"])

            # Generated TOML files must parse cleanly and be owner-only (0600)
            decl_path = Path(res["declaration_path"])
            patch_path = Path(res["patch_path"])
            manifest_path = Path(res["manifest_path"])
            for p in (decl_path, patch_path, manifest_path):
                self.assertEqual(p.stat().st_mode & 0o077, 0)
            decl = tomllib.loads(decl_path.read_text(encoding="utf-8"))
            patch = tomllib.loads(patch_path.read_text(encoding="utf-8"))
            manifest = tomllib.loads(manifest_path.read_text(encoding="utf-8"))
            self.assertTrue(decl["operator_authority"])
            self.assertIn("mic-host-a", manifest["world"]["outputs"])
            self.assertIn("panel-guest-c", manifest["world"]["outputs"])
            self.assertIn("--local-channel", manifest["command"])
            cable_ids = {c["id"] for c in patch["cables"]}
            self.assertIn("mic-host-a", cable_ids)
            self.assertIn("mic-host-b", cable_ids)
            self.assertIn("panel-guest-c", cable_ids)
            self.assertIn("requests-host-a", cable_ids)

            # Idempotent reinstall succeeds on same digest
            res2 = self.installer.install_radio(self._base_args(root, data_dir))
            self.assertEqual(res2["digest"], res["digest"])

            # Tampering with staged package fails closed on next install
            (manifest_path.parent / "stray.txt").write_text("tamper", encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "digest"):
                self.installer.install_radio(self._base_args(root, data_dir))

    def test_installer_preserves_venv_symlink_handles_dotted_names_and_clean_dry_run(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "ws"
            root.mkdir(mode=0o700)
            (root / ".masc").mkdir(mode=0o700)
            data_dir = Path(tmp) / "radio-data"
            data_dir.mkdir(mode=0o700)
            dotted_toml = SAMPLE_STATION_TOML.replace('"host-a"', '"dj.alpha"').replace('"guest-c"', '"Guest.Upper"')
            cfg = data_dir / "station.toml"
            cfg.write_text(dotted_toml, encoding="utf-8")
            os.chmod(cfg, 0o600)

            # Simulate venv/bin/python symlink pointing to real sys.executable
            venv_bin = Path(tmp) / "fake-venv" / "bin"
            venv_bin.mkdir(parents=True, mode=0o700)
            venv_py = venv_bin / "python"
            venv_py.symlink_to(Path(sys.executable).resolve())

            # Dry run creates NO packages, secrets, or config files
            dry = self.installer.install_radio(self._base_args(root, data_dir, python=str(venv_py), dry_run=True))
            self.assertFalse((root / ".masc" / "packages").exists())
            self.assertFalse((root / ".masc" / "secrets").exists())
            self.assertFalse((root / ".masc" / "config").exists())

            # Real install preserves venv symlink path AND produces valid dot-free lowercase bindings
            res = self.installer.install_radio(self._base_args(root, data_dir, python=str(venv_py)))
            manifest = tomllib.loads(Path(res["manifest_path"]).read_text(encoding="utf-8"))
            self.assertEqual(manifest["command"][0], str(venv_bin.resolve() / "python"))
            for wh in res["webhooks"]:
                self.assertNotIn(".", wh)
                self.assertEqual(wh, wh.lower())
                self.assertLessEqual(len(wh), 63)

    def test_installer_rejects_injection_symlinks_and_bad_permissions(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "ws"
            root.mkdir(mode=0o700)
            (root / ".masc").mkdir(mode=0o700)
            data_dir = Path(tmp) / "radio-data"
            data_dir.mkdir(mode=0o700)
            cfg = data_dir / "station.toml"
            cfg.write_text(SAMPLE_STATION_TOML, encoding="utf-8")
            os.chmod(cfg, 0o600)

            for bad_slug in ("../escape", 'radio"\n[evil]', "RadioCaps", "a" * 65):
                with self.assertRaises(ValueError):
                    self.installer.install_radio(self._base_args(root, data_dir, installation=bad_slug))

            for bad_origin in ("http://public.example.org", "javascript:alert(1)", "https://user:pw@example.org"):
                with self.assertRaises(ValueError):
                    self.installer.install_radio(self._base_args(root, data_dir, origin=bad_origin))

            for bad_port in (0, 70000):
                with self.assertRaises(ValueError):
                    self.installer.install_radio(self._base_args(root, data_dir, masc_port=bad_port))

            # Symlinked data_dir rejected
            link_data = Path(tmp) / "link-data"
            link_data.symlink_to(data_dir)
            with self.assertRaises(ValueError):
                self.installer.install_radio(self._base_args(root, link_data))

            # Missing station.toml and dangling symlink inside --data-dir fail closed
            empty_data = Path(tmp) / "empty-data"
            empty_data.mkdir(mode=0o700)
            with self.assertRaises(OSError):
                self.installer.install_radio(self._base_args(root, empty_data, dry_run=True))
            (empty_data / "station.toml").symlink_to(Path(tmp) / "does-not-exist.toml")
            with self.assertRaises(OSError):
                self.installer.install_radio(self._base_args(root, empty_data, dry_run=True))

            # Relative MASC_CONFIG_DIR resolves against base_path (not CWD) and --dry-run validates existing config_dir
            with patch.dict(os.environ, {"MASC_CONFIG_DIR": "rel-cfg"}):
                dry_rel = self.installer.install_radio(self._base_args(root, data_dir, dry_run=True))
                self.assertEqual(
                    Path(dry_rel["declaration_path"]),
                    root.resolve() / "rel-cfg" / "lane-addons" / "radio.toml",
                )
                # Group/world-writable permissions on existing config_dir fail even under --dry-run
                bad_cfg = root / "rel-cfg"
                bad_cfg.mkdir(mode=0o700)
                os.chmod(bad_cfg, 0o775)
                with self.assertRaisesRegex(ValueError, "owner-controlled"):
                    self.installer.install_radio(self._base_args(root, data_dir, dry_run=True))
                bad_cfg.rmdir()
                bad_cfg.symlink_to(Path(tmp))
                with self.assertRaisesRegex(ValueError, "symlink"):
                    self.installer.install_radio(self._base_args(root, data_dir, dry_run=True))
                bad_cfg.unlink()

            # World-readable key file rejected
            key_file = data_dir / "el.key"
            key_file.write_text("sk_test_1234567890", encoding="utf-8")
            os.chmod(key_file, 0o644)
            with self.assertRaises(ValueError):
                self.installer.install_radio(self._base_args(root, data_dir, elevenlabs_key_file=key_file))

            # Symlinked packages dir rejected
            (root / ".masc" / "packages").symlink_to(Path(tmp))
            with self.assertRaises(OSError):
                self.installer.install_radio(self._base_args(root, data_dir))

    def test_radio_ctl_session_and_input_hardening(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp) / "ws"
            auth = base / ".masc" / "auth"
            auth.mkdir(parents=True, mode=0o700)
            os.chmod(base / ".masc", 0o700)
            sess = auth / "local-operator.session"
            sess.write_text("op." + "a" * 64 + "\n", encoding="utf-8")
            os.chmod(sess, 0o600)
            self.assertEqual(self.ctl.read_session_cookie(base), "op." + "a" * 64)

            # RadioOperatorClient MUST verify workspace identity BEFORE loading or sending cookie
            wrong_owner = json.dumps({"server_answers": True, "status": "other_workspace"}).encode("utf-8")
            with patch.object(self.ctl.subprocess, "check_output", return_value=wrong_owner), \
                 patch.object(self.ctl, "read_session_cookie") as mock_cookie, \
                 patch.object(self.ctl, "HTTPConnection") as mock_http:
                with self.assertRaisesRegex(self.ctl.RadioCtlError, "different workspace"):
                    self.ctl.RadioOperatorClient(base, 8935)
                mock_cookie.assert_not_called()
                mock_http.assert_not_called()

            # Loose permission rejected
            os.chmod(sess, 0o644)
            with self.assertRaises(self.ctl.RadioCtlError):
                self.ctl.read_session_cookie(base)

            # Symlink session file rejected
            sess.unlink()
            real = auth / "real.sess"
            real.write_text("op." + "a" * 64, encoding="utf-8")
            os.chmod(real, 0o600)
            sess.symlink_to(real)
            with self.assertRaises(OSError):
                self.ctl.read_session_cookie(base)

            with self.assertRaises(self.ctl.RadioCtlError):
                self.ctl._slug("../bad", "installation")
            with self.assertRaises(self.ctl.RadioCtlError):
                self.ctl._port(0)

    def test_site_assets_and_js_player_behavior(self):
        css = (RADIO_DIR / "site" / "dial.css").read_text(encoding="utf-8")
        html = (RADIO_DIR / "site" / "index.html").read_text(encoding="utf-8")
        js = (RADIO_DIR / "site" / "player.js").read_text(encoding="utf-8")
        self.assertIn("[hidden]", css)
        self.assertIn("display: none !important", css)
        self.assertIn('id="vu-meter"', html)
        self.assertIn('id="channels"', html)
        self.assertIn("createAnalyser", js)
        self.assertIn("decodeAudioData", js)
        self.assertIn("origin: window.location.origin", js)

        node = shutil.which("node")
        if node is None:
            return
        # Syntax check both JS bundles
        subprocess.run(
            [node, "--check", str(RADIO_DIR / "site" / "player.js"), str(RADIO_DIR / "site" / "app.js")],
            check=True, capture_output=True, text=True,
        )
        # Executable state-machine verification for P1 #3, P2 #3, P2 #4, P2 #5
        harness = r"""
const fs = require("fs");
const vm = require("vm");
const assert = require("assert");

function runPlayerTest() {
  const els = new Map();
  const makeEl = (id) => {
    const el = {
      id,
      hidden: false,
      textContent: "",
      width: 240,
      height: 20,
      children: [],
      classList: { toggle() {}, remove() {}, add() {} },
      getContext: () => ({ clearRect() {}, fillRect() {}, fillStyle: "" }),
      appendChild(c) { this.children.push(c); els.set(c.id, c); return c; },
    };
    els.set(id, el);
    return el;
  };
  ["vu-meter", "vu-mode", "vu-db", "yt-stage", "yt-player", "hear", "tune"].forEach(makeEl);

  let audioState = "suspended";
  let startedCount = 0;
  let resumePromise = new Promise(() => {}); // Never resolves without gesture!
  let resumeCalls = 0;
  let abortedSignals = [];
  let ytStopCalls = 0;
  let ytDestroyCalls = 0;
  let ytInstances = [];

  class FakeAudioContext {
    get state() { return audioState; }
    get currentTime() { return 0; }
    createGain() { return { gain: { value: 1, setValueAtTime() {} }, connect() {} }; }
    createAnalyser() { return { fftSize: 256, smoothingTimeConstant: 0.65, connect() {}, getByteTimeDomainData() {} }; }
    createBufferSource() {
      return {
        buffer: null,
        connect() {},
        start() { startedCount += 1; },
        stop() {},
        disconnect() {},
      };
    }
    decodeAudioData(buf, ok) { ok({ duration: 10 }); }
    resume() { resumeCalls += 1; return resumePromise; }
  }

  class FakeYTPlayer {
    constructor(target, opts) {
      this.target = target;
      this.opts = opts;
      ytInstances.push(this);
      els.delete("yt-player"); // Simulate YT replacing #yt-player with iframe
    }
    loadVideoById(arg) { this.lastLoad = arg; }
    setVolume() {}
    mute() {}
    unMute() {}
    isMuted() { return false; }
    playVideo() {}
    stopVideo() { ytStopCalls += 1; }
    destroy() { ytDestroyCalls += 1; }
  }

  const timers = new Map();
  let nextTimerId = 1;
  const ctx = {
    window: null,
    document: {
      getElementById: (id) => els.get(id) || null,
      createElement: (tag) => ({ id: "", tagName: tag, src: "", async: false }),
      head: { appendChild() {} },
    },
    performance: { now: () => 1000 },
    AbortController,
    Uint8Array,
    Math,
    Number,
    Promise,
    Error,
    fetch: async (url, init) => {
      if (init && init.signal) {
        init.signal.addEventListener("abort", () => abortedSignals.push(url));
      }
      return { ok: true, status: 200, arrayBuffer: async () => new ArrayBuffer(16) };
    },
    AudioContext: FakeAudioContext,
    YT: { Player: FakeYTPlayer, PlayerState: { PLAYING: 1, ENDED: 0 } },
    setTimeout: (fn, ms) => { const id = nextTimerId++; timers.set(id, { fn, ms }); return id; },
    clearTimeout: (id) => { timers.delete(id); },
    requestAnimationFrame: () => 0,
    addEventListener() {},
    location: { origin: "https://radio.example.org" },
  };
  ctx.window = ctx;
  vm.runInNewContext(fs.readFileSync(process.argv[1], "utf8"), ctx);

  return (async () => {
    const P = ctx.window.RadioPlayer;
    assert.strictEqual(P.toggleTune(), true);
    const voiceOnAir = {
      state: "live",
      playing: { id: "seg-v1", kind: "voice", elapsed: 1.0, audio_url: "/voice/voice_a_12345678.mp3" },
    };
    P.sync(voiceOnAir, 0);
    await new Promise((r) => setTimeout(r, 20));
    // P1 #3: suspended AudioContext must NOT hang playVoice, must show #hear, must NOT call src.start
    assert.strictEqual(startedCount, 0, "must not start BufferSource while suspended");
    assert.strictEqual(els.get("hear").hidden, false, "hearBtn must be visible while suspended");

    // User clicks #hear -> resume resolves -> unmuteNow re-syncs and starts voice!
    audioState = "running";
    resumePromise = Promise.resolve();
    P.unmuteNow();
    await new Promise((r) => setTimeout(r, 20));
    assert.strictEqual(startedCount, 1, "unmuteNow must resync and start voice");
    assert.strictEqual(els.get("hear").hidden, true);

    // P2 #5: YT init timeout destroys p and restores #yt-player mount
    const trackOnAir = {
      state: "live",
      playing: { id: "seg-t1", kind: "track", elapsed: 5.0, track: { video: "dQw4w9WgXcQ" } },
    };
    P.sync(trackOnAir, 0);
    await new Promise((r) => setTimeout(r, 10));
    assert.strictEqual(ytInstances.length, 1);
    assert.strictEqual(ytInstances[0].opts.playerVars.origin, "https://radio.example.org");
    // Fire the 10000ms init timeout
    for (const [id, t] of [...timers.entries()]) {
      if (t.ms === 10000) { timers.delete(id); t.fn(); }
    }
    await new Promise((r) => setTimeout(r, 10));
    assert.strictEqual(ytDestroyCalls, 1, "timed-out YT player must be destroyed");
    assert.ok(els.get("yt-player"), "#yt-player mount must be restored after init timeout");

    // Retry succeeds on restored mount; verify post-init onError bounded 1 retry + fallback button
    P.sync(trackOnAir, 0);
    await new Promise((r) => setTimeout(r, 10));
    assert.strictEqual(ytInstances.length, 2);
    const p2 = ytInstances[1];
    p2.opts.events.onReady();
    await new Promise((r) => setTimeout(r, 10));
    assert.strictEqual(p2.lastLoad.videoId, "dQw4w9WgXcQ");

    // First post-init error clears activeSegId for 1 retry and hides ytBlockTimer
    p2.opts.events.onError();
    assert.strictEqual(els.get("hear").hidden, true, "first retry should not yet show fallback");
    P.sync(trackOnAir, 1.0); // Retry triggers!
    await new Promise((r) => setTimeout(r, 10));
    // Second post-init error for same segment exhausts retry and unhides fallback button
    p2.opts.events.onError();
    assert.strictEqual(els.get("hear").hidden, false, "exhausted retry must unhide #hear");

    // Late onStateChange(PLAYING) after stopAll must stop YouTube instead of playing over Stop!
    P.stop();
    const stopsBefore = ytStopCalls;
    p2.opts.events.onStateChange({ data: 1 });
    assert.strictEqual(ytStopCalls, stopsBefore + 1, "late PLAYING after stop must call stopVideo");
  })();
}

runPlayerTest().then(() => console.log("PLAYER_JS_OK")).catch((e) => { console.error(e); process.exit(1); });
"""
        proc = subprocess.run(
            [node, "-e", harness, str(RADIO_DIR / "site" / "player.js")],
            check=True, capture_output=True, text=True, timeout=15,
        )
        self.assertIn("PLAYER_JS_OK", proc.stdout)

        # Executable app.js verification: out-of-order /on-air polls never rewind & network failure stops + resyncs
        app_harness = r"""
const fs = require("fs");
const vm = require("vm");
const assert = require("assert");

async function runAppTest() {
  const els = new Map();
  const makeEl = (id) => {
    const el = {
      id,
      hidden: false,
      disabled: false,
      value: "",
      textContent: "",
      href: "",
      dataset: {},
      style: {},
      classList: { toggle() {}, remove() {}, add() {} },
      setAttribute() {},
      getAttribute() { return null; },
      appendChild() {},
      addEventListener() {},
    };
    els.set(id, el);
    return el;
  };
  [
    "channels", "shows", "playlist", "more", "progress-fill", "time-elapsed", "time-total",
    "live-pill", "live-state", "channel-freq", "show-title", "show-meta",
    "rc-enjoy", "rc-music", "rc-talk", "ext-link", "np-text", "np-kind", "np-speaker", "np-title",
    "up-next-wrap", "up-next", "station-name", "station-motto", "tune", "hear", "volume", "volume-pct",
    "mute", "req-query", "req-track-id", "req-video", "discover-results", "request-form",
    "request-submit", "req-feedback", "req-listener", "req-note",
  ].forEach(makeEl);

  const syncCalls = [];
  let stopCalls = 0;
  let onAirIntervalFn = null;
  let onAirCallCount = 0;
  let resolvePoll1 = null;

  const makeOnAir = (segId, title) => ({
    channel: { id: "main", name: "Main", frequency: "FM 91.9" },
    state: "live",
    show: { title: "Show", start: 100 },
    playing: { id: segId, kind: "voice", title, duration: 10, elapsed: 1 },
    up_next: [],
    reactions: {},
  });

  const ctx = {
    window: null,
    document: {
      title: "",
      getElementById: (id) => els.get(id) || makeEl(id),
      querySelectorAll: () => [],
      createElement: () => makeEl("_dyn_" + Math.random()),
    },
    location: { search: "", href: "http://127.0.0.1:19425/" },
    history: { replaceState() {} },
    URL,
    URLSearchParams,
    AbortController,
    Date,
    Math,
    Number,
    String,
    Array,
    Set,
    JSON,
    Promise,
    Error,
    encodeURIComponent,
    setTimeout,
    clearTimeout,
    setInterval: (fn, ms) => { if (ms === 3000) onAirIntervalFn = fn; return 1; },
    RadioPlayer: {
      sync: (data, drift, opts) => syncCalls.push({ segId: data.playing && data.playing.id, opts }),
      stop: () => { stopCalls += 1; },
    },
    fetch: (path, init) => {
      if (path.startsWith("/station")) {
        return Promise.resolve({
          ok: true, status: 200,
          json: async () => ({ station: { name: "Test FM", motto: "" }, selected_channel: "main", channels: [], schedule: [] }),
        });
      }
      if (path.startsWith("/playlist")) {
        return Promise.resolve({ ok: true, status: 200, json: async () => ({ items: [], next_before: null }) });
      }
      if (path.startsWith("/on-air")) {
        onAirCallCount += 1;
        if (onAirCallCount === 1) {
          // Slow poll #1 (seg A) — resolves AFTER poll #2 (seg B)!
          return new Promise((resolve) => {
            resolvePoll1 = () => resolve({ ok: true, status: 200, json: async () => makeOnAir("seg-A", "Old A") });
          });
        }
        if (onAirCallCount === 2) {
          return Promise.resolve({ ok: true, status: 200, json: async () => makeOnAir("seg-B", "New B") });
        }
        if (onAirCallCount === 3 || onAirCallCount === 4) {
          return Promise.reject(new Error("network down"));
        }
        return Promise.resolve({ ok: true, status: 200, json: async () => makeOnAir("seg-B", "Recovered B") });
      }
      return Promise.resolve({ ok: true, status: 200, json: async () => ({}) });
    },
  };
  ctx.window = ctx;
  vm.runInNewContext(fs.readFileSync(process.argv[1], "utf8"), ctx);
  await new Promise((r) => setTimeout(r, 20));
  assert.ok(onAirIntervalFn, "3s on-air interval must be registered");
  assert.ok(resolvePoll1, "initial poll #1 must be in flight");

  // Trigger poll #2 (fast seg-B), then resolve stale poll #1 (seg-A) late!
  await onAirIntervalFn();
  resolvePoll1();
  await new Promise((r) => setTimeout(r, 20));
  assert.strictEqual(els.get("np-title").textContent, "New B", "stale poll #1 must NOT overwrite seg-B");
  assert.deepStrictEqual(syncCalls.map((c) => c.segId), ["seg-B"], "stale poll #1 must NOT rewind RadioPlayer");

  // Two consecutive /on-air network failures must stop stale playback and show RECONNECTING
  const stopsBefore = stopCalls;
  await onAirIntervalFn();
  await onAirIntervalFn();
  assert.strictEqual(stopCalls, stopsBefore + 1, "consecutive /on-air failures must stop playback");
  assert.strictEqual(els.get("live-state").textContent, "RECONNECTING");

  // Recovery forces live resync
  await onAirIntervalFn();
  assert.strictEqual(syncCalls[syncCalls.length - 1].opts && syncCalls[syncCalls.length - 1].opts.force, true);
}

runAppTest().then(() => console.log("APP_JS_OK")).catch((e) => { console.error(e); process.exit(1); });
"""
        proc2 = subprocess.run(
            [node, "-e", app_harness, str(RADIO_DIR / "site" / "app.js")],
            check=True, capture_output=True, text=True, timeout=15,
        )
        self.assertIn("APP_JS_OK", proc2.stdout)


@unittest.skipIf(TestClient is None, "aiohttp is not installed")
class MultiChannelWebReceiverTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.data_dir = self.root / "data"
        self.data_dir.mkdir(mode=0o700)
        cfg = self.data_dir / "station.toml"
        cfg.write_text(SAMPLE_STATION_TOML, encoding="utf-8")
        os.chmod(cfg, 0o600)
        self.now = datetime(2026, 6, 15, 16, 20, 0, tzinfo=ZoneInfo("Asia/Seoul")).timestamp()

        self.store = RadioStore(self.root / "state")
        self.config = LiveConfig(self.data_dir, dynamic_provider=self.store.list_dynamic_channels)
        self.voice = FakeVoice(self.store.audio_dir)
        self.search = TrackSearcher(self.store, allow_youtube=False)
        self.air = AirEngine(
            self.store, self.config, self.voice,
            local_playback=LocalPlayback(enabled=False),
            clock=lambda: self.now,
        )
        self.track = self.store.upsert_track(
            track_id="dQw4w9WgXcQ",
            source=TrackSource.YOUTUBE,
            artist="Ryuichi Sakamoto",
            title="Merry Christmas Mr. Lawrence",
            seconds=240,
            channel="Official - Topic",
            added_by="host-b",
        )
        self.port = unused_port()
        self.origin = f"http://127.0.0.1:{self.port}"
        self.app = radio_web.build_app(
            self.store, self.config, self.search, self.air,
            allowed_origin=self.origin, local_only=True,
        )
        self.server = TestServer(self.app, port=self.port)
        await self.server.start_server(auto_decompress=False)
        self.client = TestClient(self.server)

    async def asyncTearDown(self):
        await self.client.close()
        await self.air.shutdown()
        self.store.close()
        self.tmp.cleanup()

    def _assert_security_headers(self, resp):
        self.assertEqual(resp.headers.get("X-Content-Type-Options"), "nosniff")
        self.assertEqual(resp.headers.get("X-Frame-Options"), "DENY")
        self.assertEqual(resp.headers.get("Referrer-Policy"), "strict-origin-when-cross-origin")
        self.assertIn("default-src 'self'", resp.headers.get("Content-Security-Policy", ""))

    async def test_multichannel_station_on_air_and_voice_range(self):
        # Broadcast simultaneously on main and cinema
        await self.air.speak(actor="host-a", channel="main", text="Live on channel one", consent=True)
        await self.air.speak(
            actor="host-b", channel="cinema", text="Cinema theme now", consent=True, track_id=self.track["id"],
        )

        # /station lists both channels and zero private fields
        r_st = await self.client.get("/station?ch=cinema")
        self.assertEqual(r_st.status, 200)
        self._assert_security_headers(r_st)
        st_body = await r_st.json()
        self.assertEqual(st_body["selected_channel"], "cinema")
        self.assertEqual([c["id"] for c in st_body["channels"]], ["main", "cinema"])
        self.assertNotIn("local_path", json.dumps(st_body))

        # /on-air differs per channel
        r_m = await self.client.get("/on-air?ch=main")
        r_c = await self.client.get("/on-air?ch=cinema")
        m_data = await r_m.json()
        c_data = await r_c.json()
        self.assertEqual(m_data["playing"]["text"], "Live on channel one")
        self.assertEqual(c_data["playing"]["text"], "Cinema theme now")
        self.assertNotIn("audio_file", json.dumps(c_data))

        # /voice/<file>.mp3 supports 200, 206 Range, 416 bad Range, and rejects symlink/traversal
        voice_url = m_data["playing"]["audio_url"]
        r_full = await self.client.get(voice_url)
        self.assertEqual(r_full.status, 200)
        self.assertEqual(r_full.headers.get("Accept-Ranges"), "bytes")
        full_bytes = await r_full.read()
        self.assertEqual(full_bytes, b"ID30123456789ABCDEF")

        r_part = await self.client.get(voice_url, headers={"Range": "bytes=0-3"})
        self.assertEqual(r_part.status, 206)
        self.assertEqual(r_part.headers.get("Content-Range"), f"bytes 0-3/{len(full_bytes)}")
        self.assertEqual(await r_part.read(), b"ID30")

        r_bad_range = await self.client.get(voice_url, headers={"Range": "bytes=9999-99999"})
        self.assertEqual(r_bad_range.status, 416)
        self._assert_security_headers(r_bad_range)

        # Retracted voice file deleted from disk immediately returns 404 even after cached 200
        voice_name = voice_url.rsplit("/", 1)[-1]
        (self.store.audio_dir / voice_name).unlink()
        r_gone = await self.client.get(voice_url)
        self.assertEqual(r_gone.status, 404)
        self._assert_security_headers(r_gone)

        # Symlink inside audio_dir is never served
        evil_target = self.root / "secret.txt"
        evil_target.write_text("SECRET", encoding="utf-8")
        sym = self.store.audio_dir / "symlinked_secret1234.mp3"
        sym.symlink_to(evil_target)
        r_sym = await self.client.get("/voice/symlinked_secret1234.mp3")
        self.assertEqual(r_sym.status, 404)
        self._assert_security_headers(r_sym)

        # Non-finite before timestamp rejected cleanly with security headers
        r_nan = await self.client.get("/playlist?ch=main&before=nan")
        self.assertEqual(r_nan.status, 400)
        self._assert_security_headers(r_nan)

        # Voice endpoint MUST return 404 when broadcast is paused (mode != LIVE),
        # and /station must hide playing_kind / playing_title while mode != live!
        cin_voice = c_data["playing"]["audio_url"]
        self.assertEqual((await self.client.get(cin_voice)).status, 200)
        self.store.set_mode(PlaybackMode.OFF)
        self.assertEqual((await self.client.get(cin_voice)).status, 404)
        st_off = await (await self.client.get("/station?ch=cinema")).json()
        for ch_row in st_off["channels"]:
            self.assertEqual(ch_row["state"], "off")
            self.assertIsNone(ch_row["playing_kind"])
            self.assertIsNone(ch_row["playing_title"])
        self.store.set_mode(PlaybackMode.LIVE)

        # Queued (not yet PLAYING) voice file must NOT be downloadable via /voice/<name>
        queued_mp3 = "voice_queued_only1234.mp3"
        (self.store.audio_dir / queued_mp3).write_bytes(b"ID3QUEUED")
        os.chmod(self.store.audio_dir / queued_mp3, 0o600)
        self.store.enqueue_segment(
            channel="cinema", kind=SegmentKind.VOICE, duration=5.0, audio_file=queued_mp3, now=self.now,
        )
        self.assertEqual((await self.client.get(f"/voice/{queued_mp3}")).status, 404)

        # Disabled channel returns 400 on /station and /on-air so app.js recovers cleanly
        disabled_cin = SAMPLE_STATION_TOML.replace(
            'id = "cinema"\nname = "Cinema Wave"',
            'id = "cinema"\nname = "Cinema Wave"\nenabled = false',
        )
        cfg = self.data_dir / "station.toml"
        cfg.write_text(disabled_cin, encoding="utf-8")
        os.chmod(cfg, 0o600)
        st_stat = cfg.stat()
        os.utime(cfg, ns=(st_stat.st_atime_ns, st_stat.st_mtime_ns + 2_000_000_000))
        self.assertEqual((await self.client.get("/station?ch=cinema")).status, 400)
        self.assertEqual((await self.client.get("/on-air?ch=cinema")).status, 400)
        self.assertEqual((await self.client.get(cin_voice)).status, 404)

        # Spoofed Host header rejected (DNS rebinding guard)
        r_bad_host = await self.client.get("/station", headers={"Host": "evil.example.com"})
        self.assertEqual(r_bad_host.status, 403)
        self._assert_security_headers(r_bad_host)

    async def test_request_and_react_security_and_catalog_integrity(self):
        # Missing origin rejected (403)
        r_no_orig = await self.client.post("/request", json={"query": "hello"})
        self.assertEqual(r_no_orig.status, 403)
        self._assert_security_headers(r_no_orig)

        headers = {"Origin": self.origin, "Content-Type": "application/json"}

        # Content-Encoding rejected with HTTP 415 before reading body
        r_ce = await self.client.post(
            "/request",
            headers={**headers, "Content-Encoding": "gzip"},
            data=b"not-actually-gzip",
        )
        self.assertEqual(r_ce.status, 415)
        self._assert_security_headers(r_ce)

        # Multi-line textarea note normalized cleanly (201), while NUL control char stays rejected (400)
        r_multiline = await self.client.post("/request", headers=headers, json={
            "channel": "cinema",
            "listener": "Kim",
            "query": "Joe Hisaishi - One Summer's Day",
            "note": "Line one\nLine two\r\n\tLine three",
        })
        self.assertEqual(r_multiline.status, 201)
        r_nul = await self.client.post("/request", headers=headers, json={
            "channel": "cinema",
            "query": "Song",
            "note": "bad\x00note",
        })
        self.assertEqual(r_nul.status, 400)

        # Verified catalog track_id overrides untrusted client query text
        r_cat = await self.client.post("/request", headers=headers, json={
            "channel": "cinema",
            "listener": "Kim",
            "track_id": self.track["id"],
            "query": "SPOOFED PROMPT INJECTION",
        })
        self.assertEqual(r_cat.status, 201)
        cat_body = await r_cat.json()
        self.assertEqual(cat_body["query"], "Ryuichi Sakamoto - Merry Christmas Mr. Lawrence")

        # Uncached YouTube video ID preserved in query_text
        r_vid = await self.client.post("/request", headers=headers, json={
            "channel": "cinema",
            "query": "Joe Hisaishi - Summer",
            "video": "abcdefghijk",
        })
        self.assertEqual(r_vid.status, 201)
        self.assertIn("abcdefghijk", (await r_vid.json())["query"])

        # Long verified catalog artist - title (>160 chars) truncates cleanly with exact 201 (BEFORE rate-limit loop!)
        long_track = self.store.upsert_track(
            track_id="longVid1234", source=TrackSource.YOUTUBE,
            artist="A" * 100, title="B" * 120, seconds=180,
        )
        r_long = await self.client.post(
            "/request",
            headers=headers,
            json={"channel": "cinema", "track_id": long_track["id"]},
        )
        self.assertEqual(r_long.status, 201)
        long_body = await r_long.json()
        self.assertLessEqual(len(long_body["query"]), 160)

        # Oversized body returns exact JSON 413 with security headers (BEFORE rate-limit loop!)
        r_big = await self.client.post("/request", headers=headers, data=("x" * 5000))
        self.assertEqual(r_big.status, 413)
        self._assert_security_headers(r_big)
        self.assertIsInstance(await r_big.json(), dict)

        # Non-string track_id rejected (400)
        r_bad_tid = await self.client.post("/request", headers=headers, json={"track_id": 12345})
        self.assertEqual(r_bad_tid.status, 400)

        # Spoofed CF-Connecting-IP on local_only must NOT bypass rate limit!
        statuses = []
        for i in range(12):
            rr = await self.client.post(
                "/request",
                headers={**headers, "CF-Connecting-IP": f"203.0.113.{i + 1}"},
                json={"channel": "main", "query": f"Song {i}"},
            )
            statuses.append(rr.status)
        self.assertIn(429, statuses)

        # Reaction increment + strict integer start check
        r_react = await self.client.post("/react", headers=headers, json={"channel": "cinema", "kind": "music"})
        self.assertEqual(r_react.status, 200)
        self.assertEqual((await r_react.json())["reactions"]["music"], 1)

        r_bad_start = await self.client.post("/react", headers=headers, json={
            "channel": "cinema", "kind": "music", "start": "not-an-int",
        })
        self.assertEqual(r_bad_start.status, 400)

        # /discover is rate-limited (20/min -> 21st returns 429)
        disc_statuses = []
        for _ in range(22):
            rd = await self.client.get("/discover?q=")
            disc_statuses.append(rd.status)
        self.assertIn(429, disc_statuses)


if __name__ == "__main__":
    unittest.main()
