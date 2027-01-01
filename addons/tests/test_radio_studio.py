"""Disposable stations exercise console access, frame ownership and playout isolation."""
from __future__ import annotations

import asyncio
import hashlib
import runpy
import shutil
import signal
import socket
import struct
import sys
import unittest
from io import BytesIO
from pathlib import Path
from unittest.mock import AsyncMock, MagicMock, Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))

import test_radio_receiver_version as receiver
from aiohttp import ClientWebSocketResponse, WSMsgType, WSServerHandshakeError
from media_vault import MediaVault
from models import AskState, SegmentKind, SegmentStatus, TrackSource
from radio_link_receivers import listener_ports
from station_breaks import Rotation, StationBreaks, StationClip
from studio_hls import CUT_WAIT, Simulcast, State
from studio_output import Output, Permit
from studio_sound import Cue, PanelReply, Recording, Sound, Speech, _approved, master
from studio_stream import (
    IN_USE,
    NOT_LIVE,
    PICTURE_TIMEOUT,
    Frame,
    Programme,
    Transmission,
)

SEND = "/studio/publish?ch="
WATCH = "/studio/watch?ch="
STATUS = "/studio/status?ch=main"
SIGNAL = "/studio/signal?ch=main"
CHECK_INPUT = {"X-Studio-Check": "input"}
PROGRAM = "/studio/program?ch=main"
PICTURE = "/studio/program/now?ch=main"
LAYERS = "/studio/layers.mjs"
WAVE = "/studio/wave.mjs"
OUTPUT_FILES = ("/studio/return.mjs", "/studio/fragments.mjs", "/studio/encoder.mjs", "/studio/jpeg.js")
# Opaque frame boundaries for the wire tests. radio_studio_browser uses
# real canvas JPEGs, decoded on a second browser context.
FIRST = b"\xff\xd8\xffone\xff\xd9"
SECOND = b"\xff\xd8\xffsecond\xff\xd9"


class CaptionExport(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.script = runpy.run_path(str(Path(__file__).resolve().parents[2] / "scripts" / "radio-caption.py"))

    def test_two_vtt_clocks_keep_the_same_utterance_and_pause(self) -> None:
        parse = self.script["parse"]
        align = self.script["align"]
        rows = parse("WEBVTT\n\n1\n00:01.250 --> 00:02.000\n하루 · 지금은\n쉬어 가요.\n\n"
                     "00:00:02.000 --> 00:00:03.025\n[잠시 쉼]\n")
        self.assertEqual(parse(self.script["vtt"](rows)), rows)
        track = {"codec_type": "audio", "sample_rate": "48000", "duration": "4"}
        report = {
            "capture_verified": True, "publisher_check": "confirmed", "audio_match": True,
            "audio_comparison": {"match": True, "method": "aac_overlap", "tv_minus_radio_samples": 1024,
                                 "common_packets": 187},
            "tv": {"streams": [{**track, "start_time": ".005"}]},
            "radio": {"streams": [{**track, "start_time": "0"}]},
        }
        shift, audio = align(report, rows)
        self.assertEqual(shift, 16)
        self.assertEqual([(c.begin, c.end, c.text) for c in audio],
                         [(1266, 2016, "하루 · 지금은\n쉬어 가요."), (2016, 3041, "[잠시 쉼]")])
        with self.assertRaises(ValueError):
            align({**report, "publisher_check": "changed"}, rows)
        with self.assertRaises(ValueError):
            align({**report, "capture_verified": False}, rows)
        with self.assertRaises(ValueError):
            align({**report, "programme_check": {}}, rows)
        for bad in ("00:00.000 --> 00:00.500", "00:03.750 --> 00:04.000"):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                align(report, parse(f"WEBVTT\n\n{bad}\n소리\n"))

    def test_a_caption_cannot_silently_disappear_or_change_the_previous_cue(self) -> None:
        for bad in ("00:59.999 --> 00:60.000\n글", "00:00.500 --> 00:01.200\n겹침",
                    "00:02.000 --> 00:02.000\n빈 구간", "00:02.000 --> 00:03.000\n<b>글</b>",
                    "NOTE skip", "00:02.000 --> 00:03.000 align:left\n위치", "00:02.000 --> 00:03.000\n"):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                self.script["parse"](f"WEBVTT\n\n00:00.100 --> 00:01.000\n처음\n\n{bad}\n")


class RecordedInput(unittest.TestCase):
    def test_old_station_cannot_describe_an_ongoing_silent_run(self) -> None:
        module = Path(__file__).resolve().parents[2] / "scripts" / "lib" / "radio_input_silence.py"
        journal = runpy.run_path(str(module))["Journal"]()
        output = {"frames": 30, "silence_history": {"completed": 0, "recent": []}}
        self.assertIsNone(journal.finish({**output, "silent_ms": 100}))
        self.assertEqual(journal.finish({**output, "silent_ms": 0}),
                         {"completed": 0, "intervals": [], "ongoing": None})

    def test_rolling_history_keeps_old_events_and_maps_only_verifiable_intersections(self) -> None:
        module = Path(__file__).resolve().parents[2] / "scripts" / "lib" / "radio_input_silence.py"
        api = runpy.run_path(str(module))
        journal = api["Journal"]()
        first = {"state": "unapproved", "start_frame": 90, "end_frame": 120, "path": "never store"}
        second = {"state": "unreadable", "start_frame": 120, "end_frame": 150}
        status = {"frames": 151, "silence_history": {"completed": 2, "recent": [second, first]}}
        journal.observe(status)
        journal.observe(status)
        # Leave one completed interval unobserved. Do not backfill it
        # using the state seen after the rolling history changed.
        later = {"state": "air", "start_frame": 180, "end_frame": 192}
        active = {"state": "ended", "start_frame": 192, "end_frame": 210}
        saved = journal.finish({"frames": 210, "silence_history": {"completed": 4, "recent": [later]},
                                "silent_input": active})
        self.assertEqual([item["number"] for item in saved["intervals"]], [1, 2, 4])
        self.assertNotIn("path", saved["intervals"][0])
        self.assertEqual(saved["ongoing"], active)

        # The TV starts about two seconds into the PCM on the station.
        # Both starts are packet-aligned, and the radio starts one packet earlier.
        # Check exact sample boundaries (including encoder priming), skip the missing
        # history, and clip both ends of an input spanning two windows.
        align = api["intersections"]
        windows = [[0, .5], [1.25, 2.5], [2.51, 3.5], [3.5, 4.5], [4.7, 5.5]]
        tv = align(saved, 30, 97280, 0, windows)
        self.assertEqual(tv[0], [])
        self.assertEqual(tv[1], [
            {"number": 1, "state": "unapproved", "from_sample": 60000, "to_sample": 95744},
            {"number": 2, "state": "unreadable", "from_sample": 95744, "to_sample": 120000},
        ])
        self.assertEqual(tv[2], [{"number": 2, "state": "unreadable", "from_sample": 120480, "to_sample": 143744}])
        self.assertEqual([row["number"] for row in tv[3]], [4, None])
        self.assertEqual(tv[4], [{"number": None, "state": "ended", "from_sample": 225600, "to_sample": 239744}])
        radio = align(saved, 30, 96256, .01, windows)
        self.assertEqual(radio[1][1]["from_sample"] - tv[1][1]["from_sample"], 1024 + 480)
        with self.assertRaises(ValueError):
            align(saved, 30, 96001, 0, windows)

        for invalid in ({"frames": 0}, status, {**status, "frames": 240,
                                                "silence_history": {"completed": 5, "recent": [later]}}):
            other = api["Journal"]()
            other.observe({"frames": 210, "silence_history": {"completed": 4, "recent": [later]}})
            self.assertIsNone(other.finish(invalid))
        for change in ({"state": "secret"}, {"end_frame": True}, {"start_frame": 149}, {"number": 1}):
            bad = {**saved, "intervals": [*saved["intervals"][:2], {**saved["intervals"][2], **change}]}
            with self.assertRaises(ValueError):
                api["validate"](bad, 210)


class ProgrammeLimits(unittest.TestCase):
    def test_decoded_sides_have_independent_boundaries_and_a_mono_check(self) -> None:
        folder = Path(__file__).resolve().parents[2] / "scripts" / "lib"
        scan = runpy.run_path(str(folder / "radio_channel_levels.py"))["scan"]
        policy = runpy.run_path(str(folder / "radio_programme_limits.py"))
        limits, check = policy["Limits"], policy["check"]
        # Cross a block boundary. +32 and -32 are below -60 dBFS, 33 is above it.
        raw = (struct.pack("<hh", 33, 33) * 10 + struct.pack("<hh", -32, 500) * 24001
               + struct.pack("<hh", 700, 32) * 24000 + struct.pack("<hh", 400, 400) * 23989)
        levels = scan(BytesIO(raw), 2)
        self.assertEqual(levels["pcm_s16le_sha256"], hashlib.sha256(raw).hexdigest())
        self.assertEqual(levels["quiet_frames"], [(10, 24011), (24011, 48011)])
        self.assertEqual(levels["frames"], 72000)
        self.assertEqual(levels["mono"]["windows"], 3)
        track = {"channel_levels": levels,
                 "streams": [{"codec_type": "audio", "channels": 2, "start_time": "0.125"}]}
        pair = {"tv": track, "radio": track}
        verdict = check(limits(None, None, {}, .5), pair)
        self.assertFalse(verdict["within_limits"])
        for left, right in (verdict["measurements"][:2], verdict["measurements"][2:]):
            self.assertEqual((left["metric"], left["outcome"]), ("left_silence", "outside"))
            self.assertEqual((right["metric"], right["outcome"]), ("right_silence", "within"))
            self.assertEqual(left["interval_s"][1], right["interval_s"][0])
            self.assertAlmostEqual(left["interval_s"][0], .125 + 10 / 48000)
        self.assertTrue(check(limits(None, None, {}, 24001 / 48000), pair)["within_limits"])

        for right, expected, result in ((1024, 0., "within"), (0, 3.01029995664, "within"),
                                        (-512, 10., "outside"), (-1024, None, "outside")):
            samples = struct.pack("<hh", 1024, right) * 24000
            track["channel_levels"] = scan(BytesIO(samples), 2)
            row = check(limits(None, None, {}, mono_loss=6), pair)["measurements"][0]
            self.assertEqual(row["outcome"], result)
            self.assertEqual(row["interval_s"], [.125, .625])
            if expected is None:
                self.assertIsNone(row["value"])
                self.assertEqual(row["reason"], "cancelled")
            else:
                self.assertAlmostEqual(row["value"], expected)

    def test_mono_meter_covers_the_tail_and_cannot_pass_an_absent_reference(self) -> None:
        folder = Path(__file__).resolve().parents[2] / "scripts" / "lib"
        scan = runpy.run_path(str(folder / "radio_channel_levels.py"))["scan"]
        api = runpy.run_path(str(folder / "radio_programme_limits.py"))
        raw = struct.pack("<hh", 250, 250) * 101 + struct.pack("<hh", 250, -250) * 24000
        class Pieces(BytesIO):
            def read(self, size: int | None = -1, /) -> bytes:
                return super().read(103 if size is None or size < 0 else min(size, 103))

        levels = scan(Pieces(raw), 2)
        self.assertEqual(levels["mono"]["windows"], 2)
        self.assertEqual(levels["mono"]["interval"], [101, 24101])
        self.assertEqual(levels["mono"]["cancelled"], 1)
        self.assertEqual(levels["frames"], 24101)
        self.assertEqual(levels["pcm_s16le_sha256"], hashlib.sha256(raw).hexdigest())
        for n, samples, reason in ((1, bytes(48000), "mono"), (2, bytes(96000), "quiet"), (2, raw[:400], "short")):
            track = {"channel_levels": scan(BytesIO(samples), n),
                     "streams": [{"codec_type": "audio", "channels": n, "start_time": "0"}]}
            result = api["check"](api["Limits"](None, None, {}, mono_loss=6), {"tv": track, "radio": track})
            self.assertFalse(result["within_limits"])
            self.assertEqual([(r["outcome"], r["reason"]) for r in result["measurements"]],
                             [("unavailable", reason)] * 2)
        for n, samples in ((2, b""), (1, b"\x00"), (2, raw + b"\x01"), (3, raw)):
            with self.assertRaises(ValueError):
                scan(BytesIO(samples), n)

    def test_last_picture_and_reported_frame_numbers_set_the_edges(self) -> None:
        folder = Path(__file__).resolve().parents[2] / "scripts"
        intervals = runpy.run_path(str(folder / "radio-aircheck.py"))["intervals"]
        tracks = {"video": {"avg_frame_rate": "30/1", "nb_read_frames": "120", "start_time": "0.021029"}}
        log = """
        frame:0 pts:323 pts_time:0.0210286
        lavfi.black_start=0.0210286
        frame:30 pts:15683 pts_time:1.02103
        lavfi.black_end=1.02103
        frame:89 pts:45891 pts_time:2.9877
        lavfi.freezedetect.freeze_start=1.02103
        frame:90 pts:46403 pts_time:3.02103
        lavfi.freezedetect.freeze_end=3.02103
        lavfi.black_start=3.02103
        """
        result = intervals(log, tracks)
        self.assertEqual(result["black"], [[.021029, 1.021029], [3.021029, 4.021029]])
        self.assertEqual(result["freeze"], [[1.021029, 3.021029]])

    def test_programme_results_are_separate_from_the_delivery_verdict(self) -> None:
        folder = Path(__file__).resolve().parents[2] / "scripts"
        api = runpy.run_path(str(folder / "lib" / "radio_programme_limits.py"))
        limits, check = api["Limits"], api["check"]
        quiet = [[2.8, 3.1], [7.1, 7.7], [8.2, 8.7]]
        track = {"integrated_lufs": -24., "true_peak_dbtp": -2., "intervals_s": {"silence": quiet}}
        report: dict = {
            "radio": track, "capture_verified": False,
            "tv": {**track, "integrated_lufs": -22., "streams": [{"codec_type": "video", "avg_frame_rate": "30/1"}],
                   "intervals_s": {"silence": quiet, "black": [], "freeze": [[1.5, 3.5]]}},
        }
        chosen = limits((-24., -22.), -2., {"silence": .6, "black": 1., "freeze": 2.})
        verdict = check(chosen, report)
        self.assertTrue(verdict["within_limits"])
        self.assertFalse(report["capture_verified"])
        self.assertEqual(len(verdict["measurements"]), 8)
        for row in verdict["measurements"]:
            if row["metric"] == "silence":
                self.assertEqual(row["interval_s"], [7.1, 7.7])
                self.assertEqual(row["value"], .6)

        report["radio"] = {**track, "integrated_lufs": None, "true_peak_dbtp": -1.99}
        failed = check(chosen, report)
        self.assertFalse(failed["within_limits"])
        self.assertEqual({(row["stream"], row["metric"], row["outcome"]) for row in failed["measurements"]
                          if row["outcome"] != "within"},
                         {("radio", "true_peak_dbtp", "outside"), ("radio", "integrated_lufs", "unavailable")})
        self.assertTrue(check(limits(None, None, {"black": 1.}), report)["within_limits"])
        report["radio"]["true_peak_dbtp"] = float("nan")
        peak = check(limits(None, -2., {}), report)
        self.assertFalse(peak["within_limits"])
        self.assertIsNone(peak["measurements"][1]["value"])


class RecordingWindows(unittest.IsolatedAsyncioTestCase):
    async def test_early_child_exit_releases_a_stalled_feed_and_its_sibling(self) -> None:
        script = Path(__file__).resolve().parents[2] / "scripts" / "radio-aircheck.py"
        record = runpy.run_path(str(script))["record"]
        spawn = asyncio.create_subprocess_exec
        children: list[asyncio.subprocess.Process] = []
        waiting = asyncio.Event()
        released: set[str] = set()

        async def child(*args: str, **options) -> asyncio.subprocess.Process:
            stop = "sys.exit(23)" if "tv.mp4" in args else "sys.stdin.buffer.read()"
            process = await spawn(sys.executable, "-c", f"import sys; sys.stdin.buffer.read(4); {stop}", **options)
            children.append(process)
            return process

        class Feed:
            async def send(self, _base, name, sink, _seconds):
                try:
                    if name == "tv":
                        await waiting.wait()
                    else:
                        waiting.set()
                    sink.write(b"init")
                    await sink.drain()
                    # No update will ever arrive after the initialization.
                    await asyncio.Event().wait()
                finally:
                    released.add(name)

        async with asyncio.timeout(5):
            with patch.object(asyncio, "create_subprocess_exec", new=child), self.assertRaises(ExceptionGroup) as group:
                async with asyncio.TaskGroup() as tasks:
                    for key in ("radio", "tv"):
                        tasks.create_task(record("station", key, Path(key + ".mp4"), 120, Feed()))
        self.assertEqual(len(group.exception.exceptions), 1)
        self.assertIsInstance(group.exception.exceptions[0], RuntimeError)
        self.assertEqual(released, {"tv", "radio"})
        self.assertEqual(len(children), 2)
        self.assertIn(23, [p.returncode for p in children])
        self.assertTrue(all(p.returncode is not None for p in children))

    async def test_rollover_can_change_either_start_but_not_the_next_fragment(self) -> None:
        code = Path(__file__).resolve().parents[2] / "scripts" / "lib" / "radio_recording_window.py"
        api = runpy.run_path(str(code))
        pair, playlist = api["pair"], api["playlist"]

        def manifest(key, start, count):
            header = f'#EXTM3U\n#EXT-X-TARGETDURATION:2\n#EXT-X-MEDIA-SEQUENCE:{start}\n#EXT-X-MAP:URI="init_{key}.mp4"\n'
            return (header + "".join(f"#EXTINF:2,\n{key}-{i:09d}.m4s\n" for i in range(start, start + count))).encode()

        for a, b in ((0, 0), (15, 16), (16, 15)):
            lists = {"tv.m3u8": manifest("tv", a, 6), "radio.m3u8": manifest("radio", b, 6)}
            read = Mock(side_effect=lambda _, name, lists=lists: lists[name])
            with patch.dict(pair.__globals__, read=read):
                result = await pair("station")
            self.assertEqual({item.start for item in result.values()}, {max(a, b)})
        with (
            patch.dict(pair.__globals__, read=lambda _, name: manifest(name.split(".")[0], int(name == "tv.m3u8"), 1)),
            self.assertRaises(RuntimeError),
        ):
            await pair("station")
        body = manifest("tv", 0, 2)
        for invalid in (b"radio-000000001.m4s", b"tv-000000003.m4s", b"sub/tv-000000001.m4s",
                        b"#EXT-X-DISCONTINUITY\ntv-000000001.m4s"):
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                playlist(body.replace(b"tv-000000001.m4s", invalid), "tv")
        tag = b"#EXTINF:2,"
        for invalid in (
            b"#EXT-X-MEDIA-SEQUENCE:0", b"#EXT-X-MEDIA-SEQUENCE:1", b"#EXT-X-TARGETDURATION:2",
            b'#EXT-X-MAP:URI="init_tv.mp4"', b'#EXT-X-MAP:URI="init_radio.mp4"',
            b"#EXT-X-ENDLIST", b"#EXT-X-GAP", b"#EXT-X-BYTERANGE:16", b"#EXT-X-KEY:METHOD=NONE", tag,
        ):
            with self.subTest(extra=invalid), self.assertRaises(ValueError):
                playlist(body.replace(tag, invalid + b"\n" + tag, 1), "tv")
        for invalid in (
            body.replace(tag, b"", 1), body.replace(tag, b"#EXTINF:0,", 1),
            body.replace(tag, b"#EXTINF:2.5,", 1), body + tag,
            body.replace(b"SEQUENCE:0", b"SEQUENCE:+0"),
            body.replace(b"#EXT-X-TARGETDURATION:2\n", b"") + b"#EXT-X-TARGETDURATION:2\n",
            manifest("tv", 2**53 - 1, 1),
        ):
            with self.subTest(body=invalid), self.assertRaises(ValueError):
                playlist(invalid, "tv")
        self.assertIsNone(playlist(body + b"#EXT-X-ENDLIST\n", "tv"))

    async def test_live_input_follows_published_durations_through_the_cut_across_rollover(self) -> None:
        code = Path(__file__).resolve().parents[2] / "scripts" / "lib" / "radio_recording_window.py"
        api = runpy.run_path(str(code))

        def manifest(first, lengths):
            header = (f'#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:2\n#EXT-X-MEDIA-SEQUENCE:{first}\n'
                      '#EXT-X-INDEPENDENT-SEGMENTS\n#EXT-X-MAP:URI="init_radio.mp4"\n')
            return (header + "".join(
                f"#EXTINF:{length},\n#EXT-X-PROGRAM-DATE-TIME:2026-12-31T00:00:0{i}.000Z\nradio-{i:09d}.m4s\n"
                for i, length in enumerate(lengths, first)
            )).replace("\n", "\r\n").encode()

        for lengths, count in [(("0.75", "1.25"), 3), (("0.75", "1"), 3), (("2.005333", "1.984"), 1)]:
            with self.subTest(durations=lengths):
                initial = api["playlist"](manifest(3, ("2", *lengths)), "radio")
                source = api["Input"](4, initial)

                def read(_, name):
                    return manifest(6, ("1.984",)) if name == "radio.m3u8" else name.encode()

                sink = Mock(drain=AsyncMock())
                with patch.dict(source.send.__globals__, read=read):
                    async with asyncio.timeout(5):
                        await source.send("station", "radio", sink, 2)
                self.assertEqual([call.args[0] for call in sink.write.call_args_list],
                                 [b"init_radio.mp4", *(f"radio-{i:09d}.m4s".encode() for i in range(4, 4 + count))])


class RelayEnd(unittest.IsolatedAsyncioTestCase):
    def test_the_srt_receiver_never_reuses_the_station_port(self) -> None:
        # Force the OS choice that stopped a live comparison before SRT
        # could start. The TCP station and UDP receiver can share a number.
        ports = iter([60851, 60991, 60992])
        active: set[int] = set()

        def opened(**options: object) -> MagicMock:
            self.assertEqual(options["type"], socket.SOCK_DGRAM)
            port = next(ports)
            if port != 60851:
                self.assertIn(60851, active)
            sock = MagicMock()
            sock.__enter__.return_value = sock
            sock.__exit__.side_effect = lambda *_: active.remove(port)
            sock.getsockname.return_value = ("127.0.0.1", port)
            active.add(port)
            return sock

        with patch("radio_link_receivers.socket.socket", new=opened):
            result = listener_ports(60851, ("srt", "srt-interrupted"))
        self.assertEqual(result, {"srt": 60991, "srt-interrupted": 60992})
        self.assertFalse(active)

    async def test_forwarding_bytes_requires_an_ordered_close_for_this_channel(self) -> None:
        script = Path(__file__).resolve().parents[2] / "scripts" / "radio-aircheck.py"
        finish = runpy.run_path(str(script))["finish_rtmp"]
        received: list[bytes] = []
        loop = asyncio.get_running_loop()

        async def send(body: bytes) -> int:
            with socket.socket() as inlet, socket.socket() as destination:
                for port in (inlet, destination):
                    port.bind(("127.0.0.1", 0))
                    port.listen(1)
                    port.setblocking(False)
                pending = asyncio.create_task(finish(inlet, destination.getsockname()[1], "main"))
                try:
                    reader, client = await asyncio.open_connection(*inlet.getsockname())
                    target, _ = await loop.sock_accept(destination)
                    with target:
                        try:
                            client.write(body[:19])
                            await client.drain()
                            client.write(body[19:])
                            client.write_eof()
                            data = bytearray()
                            while block := await loop.sock_recv(target, 128):
                                data.extend(block)
                            received.append(bytes(data))
                            await loop.sock_sendall(target, b"last reply")
                            self.assertEqual(await reader.readexactly(10), b"last reply")
                        finally:
                            client.close()
                            await client.wait_closed()
                    return (await pending)[1]
                finally:
                    pending.cancel()
                    await asyncio.gather(pending, return_exceptions=True)

        # Two AMF0 calls with consecutive transaction IDs. The receipt of
        # payload bytes alone must not credit a truncated or foreign close.
        first = b"\x02\x00\x0bFCUnpublish\x00" + struct.pack(">d", 6) + b"\x05\x02\x00\x04main"
        last = b"\x02\x00\x0cdeleteStream\x00" + struct.pack(">d", 7) + b"\x05\x00" + struct.pack(">d", 1)
        end = first + b"\x43\x00\x00\x00\x00\x00\x22\x14" + last
        async with asyncio.timeout(5):
            whole = b"payload" * 100 + end
            self.assertEqual(await send(whole), len(whole))
            self.assertEqual(received[-1], whole)
            out_of_order = end.replace(struct.pack(">d", 7), struct.pack(">d", 8))
            for broken in (end[:-1], end.replace(b"main", b"news"), out_of_order):
                with self.assertRaises(RuntimeError):
                    await send(broken)
                self.assertEqual(received[-1], broken)


class LocalStudio(receiver.StationCase):
    async def asyncSetUp(self) -> None:
        await super().asyncSetUp()
        self.port = receiver.unused_port()
        self.origin = f"http://127.0.0.1:{self.port}"
        self.at = receiver.NOW
        self.air.clock = lambda: self.at
        self.app = receiver.build_app(
            self.store, self.config, receiver.TrackSearcher(self.store, allow_youtube=False), self.air,
            allowed_origin=self.origin, local_only=True,
        )
        self.local = receiver.TestClient(receiver.TestServer(self.app, port=self.port))
        await self.local.start_server()
        self.addAsyncCleanup(self.local.close)

    async def connect(self, path: str) -> ClientWebSocketResponse:
        sock = await self.local.ws_connect(path, origin=self.origin)
        self.addAsyncCleanup(sock.close)
        return sock

    async def test_console_never_crosses_a_proxy_even_when_its_authority_is_local(self) -> None:
        self.assertEqual((await self.local.get("/studio")).status, 200)
        for path in (LAYERS, WAVE, *OUTPUT_FILES):
            response = await self.local.get(path)
            self.assertEqual(response.status, 200)
            self.assertEqual(response.content_type, "application/javascript")
        for header in ("Forwarded", "X-Forwarded-Host", "X-Forwarded-For", "CF-Connecting-IP"):
            for path in ("/studio", "/studio/art.js", STATUS, SIGNAL, SEND + "main", WATCH + "main",
                         PROGRAM, PICTURE, "/studio/auto/director.mjs", LAYERS, WAVE, *OUTPUT_FILES):
                self.assertEqual((await self.local.get(path, headers={header: "localhost"})).status, 404)
        relay = await self.start(receiver.build_receiver(
            origin=self.origin, port=self.port, data=self.home, serve_site=True,
        ))
        headers = {"Host": self.origin.split("//")[1]}
        info = await (await relay.get("/station", headers=headers)).json()
        self.assertNotIn("studio", info["capabilities"])
        self.assertNotIn("live_voice", info["capabilities"])
        for path in ("/studio", PROGRAM, PICTURE, "/studio/auto/booth.mjs", LAYERS, WAVE, SIGNAL, *OUTPUT_FILES):
            self.assertEqual((await relay.get(path, headers=headers)).status, 404)
        await self.publish(receiver.RADIO)
        public = receiver.TestClient(self.station)
        self.addAsyncCleanup(public.close)
        for path in (STATUS, SIGNAL, PROGRAM, PICTURE, LAYERS, WAVE, *OUTPUT_FILES):
            self.assertEqual((await public.get(path, headers={"Host": "radio.example"})).status, 404)

    async def test_program_is_current_channel_only_and_cannot_claim_the_sender(self) -> None:
        for route in ("/studio/program", "/studio/program/now"):
            for query in ("", "?ch=", "?ch=missing", "?ch=main&ch=cinema"):
                self.assertEqual((await self.local.get(route + query)).status, 400)
        self.assertEqual((await self.local.post(PICTURE)).status, 405)
        current = self.store.enqueue_segment(
            kind=SegmentKind.TRACK, duration=45, speaker="host-a", title="Open window",
            text="Do not display this script", now=self.at,
        )
        self.store.start_segment(current["id"], self.at)
        upcoming = self.store.enqueue_segment(
            kind=SegmentKind.TRACK, duration=60, speaker="host-a", title="Next song", now=self.at,
        )
        self.assertEqual((await self.local.get(PROGRAM)).status, 200)
        picture = await (await self.local.get(PICTURE)).json()
        self.assertEqual(picture["title"], current["title"])
        self.assertEqual(picture["kind"], SegmentKind.TRACK)
        self.assertEqual(picture["until"], self.at + 45)
        for key in ("next", "next_show", "segment", "text", "audio_url", "viewers", "occupied"):
            self.assertNotIn(key, picture)
        other = await (await self.local.get("/studio/program/now?ch=cinema")).json()
        self.assertEqual(other["channel"], "cinema")
        self.assertIsNone(other["title"])
        status = await (await self.local.get(STATUS)).json()
        self.assertTrue(status["auto_scenes"])
        self.assertFalse(status["occupied"])
        publisher = await self.connect(SEND + "main")
        first = await publisher.receive_json()
        self.assertEqual(first["viewers"], 0)
        self.assertEqual(first["programme"]["segment"], current["id"])
        self.at += 45
        self.assertIsNone((await (await self.local.get(PICTURE)).json())["title"])
        self.assertEqual([s["id"] for s in self.store.queued_segments("main")], [upcoming["id"]])

    async def test_video_reads_leave_a_missing_audio_copy_for_playout_to_restore(self) -> None:
        master = b"ID3" + bytes(512)
        digest = hashlib.sha256(master).hexdigest()
        (self.home / f"{digest}.mp3").write_bytes(master)
        notice = StationClip("Notice", "Station ID", f"station-{digest}.mp3", 9, None)
        theme = StationClip("Theme", "Intro", "station-theme.mp3", 37, 6, Rotation("original"))
        self.air.breaks = StationBreaks(self.store.audio_dir, [notice, theme], masters=self.home)
        slot = self.store.enqueue_segment(
            kind=SegmentKind.SPOT, speaker="station", title=notice.title, duration=notice.duration,
            audio_file=notice.filename, now=self.at,
        )
        self.store.start_segment(slot["id"], self.at)
        cached = self.store.audio_dir / notice.filename
        self.assertFalse(cached.exists())
        self.assertEqual((await (await self.local.get(PICTURE)).json())["title"], notice.title)
        directory = await (await self.local.get("/station")).json()
        self.assertEqual(next(c for c in directory["channels"] if c["id"] == "main")["playing_id"], slot["id"])
        self.assertEqual((await (await self.local.get(STATUS)).json())["programme"]["title"], notice.title)
        publisher = await self.connect(SEND + "main")
        self.assertEqual((await publisher.receive_json())["programme"]["title"], notice.title)
        self.assertFalse(cached.exists())
        self.assertEqual(self.air.public_on_air("main")["playing"]["id"], slot["id"])
        self.assertEqual(cached.read_bytes(), master)

    async def test_a_picture_does_not_cut_an_intro_when_the_song_is_no_longer_eligible(self) -> None:
        config = self.config.station_path
        assert config is not None
        config.write_text(config.read_text().replace("[station]", "[station]\nsong_cooldown_hours = 1"))
        self.config.reload_strict()
        notice = StationClip("Notice", "Station ID", "station-notice.mp3", 9, None)
        theme = StationClip("Theme", "Intro", "station-theme.mp3", 37, 6, Rotation("original"))
        (self.store.audio_dir / theme.filename).write_bytes(b"ID3" + bytes(512))
        self.air.breaks = StationBreaks(self.store.audio_dir, [notice, theme])

        def introduce(at: float) -> str:
            slot = self.store.enqueue_segment(
                kind=SegmentKind.SPOT, speaker="station", title=theme.title, duration=theme.duration,
                audio_file=theme.filename, now=at,
            )
            started = self.store.start_segment(slot["id"], at)
            assert started is not None and theme.music_after is not None
            self.store.record_station_play(started, theme.rotation.kind, None, None)
            self.store.record_interlude(slot["id"], at + theme.music_after)
            return slot["id"]

        previous_start = self.at - 60
        first = introduce(previous_start)
        self.store.finish_segment(first, now=previous_start + theme.duration)
        repeated = introduce(self.at)
        self.at += 1
        self.air.reconcile_on_boot()
        # A recovered intro needs a rotation check. Video can see the refusal,
        # but only the audio path can commit its cutoff to the playing row.
        changes = self.store.db.total_changes
        self.assertIsNone((await (await self.local.get(PICTURE)).json())["title"])
        directory = await (await self.local.get("/station")).json()
        self.assertIsNone(next(c for c in directory["channels"] if c["id"] == "main")["playing_id"])
        self.assertIsNone((await (await self.local.get(STATUS)).json())["programme"]["title"])
        self.assertEqual(self.store.db.total_changes, changes)
        self.assertFalse(self.store.interlude_cut_before_music(repeated))
        self.assertIsNone(self.air.public_on_air("main")["playing"])
        self.assertTrue(self.store.interlude_cut_before_music(repeated))

    async def test_missing_optional_painters_leave_unrelated_video_controls_available(self) -> None:
        for omitted in ("auto_scenes", "booth.mjs", "studio_wave.mjs"):
            root = self.root / omitted
            shutil.copytree(receiver.RADIO / "site", root, ignore=shutil.ignore_patterns(omitted))
            port = receiver.unused_port()
            origin = f"http://127.0.0.1:{port}"
            with patch.object(receiver.web_module, "SITE_DIR", root):
                app = receiver.build_app(
                    self.store, self.config, receiver.TrackSearcher(self.store, allow_youtube=False),
                    self.air, allowed_origin=origin, local_only=True,
                )
                async with receiver.TestClient(receiver.TestServer(app, port=port)) as client:
                    has_director = omitted == "studio_wave.mjs"
                    self.assertEqual((await (await client.get(STATUS)).json())["auto_scenes"], has_director)
                    for path in (PROGRAM, PICTURE, "/studio/auto/director.mjs"):
                        self.assertEqual((await client.get(path)).status, 200 if has_director else 404)
                    self.assertEqual((await client.get(WAVE)).status, 404 if has_director else 200)
                    for path in ("/studio", "/studio/sources.mjs", "/studio/frame.mjs", LAYERS):
                        self.assertEqual((await client.get(path)).status, 200)
                    async with client.ws_connect(SEND + "main", origin=origin) as sender:
                        await sender.receive_json()
                        await sender.send_bytes(FIRST)
                        self.assertEqual((await sender.receive_json())["accepted"], 1)

    async def test_only_same_origin_sockets_on_a_declared_channel(self) -> None:
        for role in (SEND, WATCH):
            for origin in (None, "null", "https://radio.example", self.origin + ".example"):
                with self.assertRaises(WSServerHandshakeError) as result:
                    await self.local.ws_connect(role + "main", origin=origin)
                self.assertEqual(result.exception.status, 403)
            with self.assertRaises(WSServerHandshakeError) as result:
                await self.local.ws_connect(role + "missing", origin=self.origin)
            self.assertEqual(result.exception.status, 400)

    async def test_a_viewer_confirms_after_painting_and_another_channel_stays_independent(self) -> None:
        async with asyncio.timeout(8):
            empty = await self.connect(WATCH + "main")
            self.assertEqual((await empty.receive()).data, NOT_LIVE)
            main = await self.connect(SEND + "main")
            self.assertEqual((await main.receive_json())["programme"]["channel"], "main")
            rival = await self.connect(SEND + "main")
            self.assertEqual((await rival.receive()).data, IN_USE)
            other = await self.connect(SEND + "cinema")
            self.assertEqual((await other.receive_json())["programme"]["channel"], "cinema")
            viewer = await self.connect(WATCH + "main")
            await other.send_bytes(SECOND)
            await main.send_bytes(FIRST)
            self.assertEqual(await viewer.receive_bytes(), FIRST)
            self.assertEqual((await main.receive_json())["viewers"], 0)
            # Hold the viewer while two more frames arrive.
            await main.send_bytes(FIRST)
            await main.receive_json()
            await main.send_bytes(SECOND)
            self.assertEqual((await main.receive_json())["accepted"], 3)
            await viewer.send_str("shown")
            self.assertEqual(await viewer.receive_bytes(), SECOND)
            await viewer.send_str("shown")
            await main.send_bytes(FIRST)
            receipt = await main.receive_json()
            self.assertEqual(receipt["viewers"], 1)
            self.assertEqual(receipt["painted"], 2)
            self.assertEqual(receipt["skipped"], 1)
            self.assertEqual(receipt["bytes"], 3 * len(FIRST) + len(SECOND))
            self.assertEqual(receipt["largest_jpeg_bytes"], max(len(FIRST), len(SECOND)))
            self.assertIsNotNone(receipt["last_paint_ms"])
            self.assertIsNotNone(receipt["paint_delay_ms"])
            self.assertEqual(await viewer.receive_bytes(), FIRST)
            await viewer.send_str("shown")
            await main.close()
            self.assertEqual((await viewer.receive()).type, WSMsgType.CLOSE)
            status = await (await self.local.get(STATUS)).json()
            self.assertFalse(status["occupied"])
            self.assertEqual(status["viewers"], 0)
            new = await self.connect(SEND + "main")
            self.assertEqual((await new.receive_json())["accepted"], 0)
            self.assertEqual((await other.receive_json())["accepted"], 1)

    async def test_rejoining_a_picture_cannot_follow_the_next_owner(self) -> None:
        async with asyncio.timeout(8):
            sender = await self.connect(SEND + "main")
            opened = await sender.receive_json()
            self.assertIsNone(opened["last_paint_ms"])
            screen = await self.connect(WATCH + "main&follow=current")
            session = (await screen.receive_json())["transmission"]
            self.assertEqual(opened["publisher"], session)
            self.assertEqual((await (await self.local.get(STATUS)).json())["publisher"], session)
            await sender.send_bytes(FIRST)
            self.assertEqual(await screen.receive_bytes(), FIRST)
            await screen.close()
            await sender.receive_json()
            await sender.send_bytes(SECOND)
            await sender.receive_json()
            returned = await self.connect(WATCH + "main&follow=" + session)
            self.assertEqual((await returned.receive_json())["transmission"], session)
            self.assertEqual(await returned.receive_bytes(), SECOND)
            await returned.send_str("shown")
            await sender.close()
            self.assertEqual((await returned.receive()).type, WSMsgType.CLOSE)
            replacement = await self.connect(SEND + "main")
            new = await replacement.receive_json()
            self.assertEqual(new["painted"], 0)
            self.assertNotEqual(new["publisher"], session)
            self.assertEqual((await (await self.local.get(STATUS)).json())["publisher"], new["publisher"])
            old = await self.connect(WATCH + "main&follow=" + session)
            self.assertEqual((await old.receive()).data, NOT_LIVE)
            other = await self.connect(WATCH + "main&follow=current")
            self.assertNotEqual((await other.receive_json())["transmission"], session)
            await replacement.close()
            self.assertEqual((await other.receive()).type, WSMsgType.CLOSE)

    async def test_output_permission_is_private_channel_specific_and_separate_from_video(self) -> None:
        directory = self.config.data_dir
        assert directory is not None
        profile = directory / "studio-output.toml"
        allowed = '[channels.cinema]\napproved_sha256 = ["' + hashlib.sha256(b"local").hexdigest() + '"]\n'

        async def refused(path: str, status: int) -> None:
            with self.assertRaises(WSServerHandshakeError) as result:
                await self.local.ws_connect(path, origin=self.origin)
            self.assertEqual(result.exception.status, status)
            self.assertFalse((await (await self.local.get(STATUS)).json())["occupied"])

        await refused(SEND + "main&output=hls", 403)
        profile.write_text(allowed)
        profile.chmod(0o600)
        await refused(SEND + "main&output=hls", 403)
        await refused(SEND + "main&ch=cinema&output=hls", 400)
        await refused(SEND + "main&output=hls&output=hls", 400)
        await refused(SEND + "main&output=other", 400)
        await refused(WATCH + "cinema&output=hls", 400)
        profile.write_text(allowed.replace("cinema", "main"))
        profile.chmod(0o644)
        await refused(SEND + "main&output=hls", 403)
        profile.chmod(0o600)
        profile.write_text('[channels.main]\napproved_sha256 = ["*"]\n')
        await refused(SEND + "main&output=hls", 403)
        for invalid in (
            'profile = "4K"', "profile = false", 'audio = "auto"', 'forward_to = "public"',
            'approved_panel_replies = true', 'approved_panel_replies = ["*"]',
            'approved_panel_replies = {"*" = "' + 'a' * 64 + '"}',
            'approved_panel_replies = {"' + 'c' * 64 + '" = "' + 'A' * 64 + '"}',
            'approved_panel_replies = {"' + 'a' * 64 + '" = false}',
        ):
            profile.write_text(allowed.replace("cinema", "main") + invalid + "\n")
            await refused(SEND + "main&output=hls", 403)
            self.assertEqual((await (await self.local.get(STATUS)).json())["simulcast"], "invalid")
        profile.write_text(allowed.replace("cinema", "main"))
        # A normal studio session never starts an encoder by virtue of a
        # permission being present. This remains true without installed FFmpeg.
        sender = await self.connect(SEND + "main")
        await sender.receive_json()
        await sender.send_bytes(FIRST)
        self.assertIsNone((await sender.receive_json())["output"])
        self.assertEqual((await self.local.get("/studio/output/main/unknown/tv.m3u8")).status, 404)

    def grant(self, audio: bytes, profile_name: str = "studio", *, stereo: bool = False) -> tuple[Output, Permit]:
        directory = self.config.data_dir
        assert directory is not None
        profile = directory / "studio-output.toml"
        digest = hashlib.sha256(audio).hexdigest()
        layout = 'audio = "stereo"\n' if stereo else ""
        profile.write_text(f'[channels.main]\nprofile = "{profile_name}"\n{layout}approved_sha256 = ["{digest}"]\n')
        profile.chmod(0o600)
        output = Output(directory, self.store.audio_dir, "ffmpeg")
        permission = output.permission("main")
        assert isinstance(permission, Permit)
        return output, permission

    def answered_panel(self, file: Path) -> tuple[dict, dict, dict]:
        channel = self.config.station.channel("main")
        key = self.air._programme_key(channel, self.at)
        question = self.store.enqueue_segment(
            kind=SegmentKind.VOICE, duration=2, speaker="host-a", text="Host script", thread_id="a" * 64,
            audio_file=file.name, programme_key=key, now=self.at,
        )
        ask = self.store.create_panel_ask(ask_segment_id=question["id"], guest="guest-c",
                                          prompt="Private prompt", now=self.at)
        reply = self.store.enqueue_segment(
            kind=SegmentKind.VOICE, duration=45, speaker="guest-c", text="Guest script", is_panel=True,
            thread_id=ask["thread_id"], audio_file=file.name, programme_key=key, now=self.at,
        )
        self.assertTrue(self.store.resolve_panel_ask(
            ask["id"], AskState.ANSWERED, reply_segment_id=reply["id"], now=self.at,
        ))
        return question, ask, reply

    async def test_panel_permission_follows_the_aired_invitation_reply_and_exact_recording(self) -> None:
        data = b"ID3" + bytes(512)
        digest = hashlib.sha256(data).hexdigest()
        file = self.store.audio_dir / "test_guest.mp3"
        file.write_bytes(data)
        output, _ = self.grant(data)
        directory = output.directory
        assert directory is not None
        profile = directory / "studio-output.toml"
        original = profile.read_text()
        question, _, reply = self.answered_panel(file)

        def allow(segment: str, pin: str, *, alone: bool = False) -> None:
            base = '[channels.main]\napproved_sha256 = []\n' if alone else original
            profile.write_text(base + f'approved_panel_replies = {{"{segment}" = "{pin}"}}\n')

        recordings = []

        async def source(permit: Permit, cue: Cue | None, at: float) -> dict:
            # Use the real file checks and capture what would reach FFmpeg.
            if cue is None:
                return {"sound": Sound.NONE}
            result = _approved(permit, cue)
            if isinstance(result, Sound):
                return {"sound": result}
            recordings.append(result)
            return {"sound": Sound.AIR}

        async def observe(expected: Sound) -> str:
            status = await (await self.local.get(STATUS)).json()
            check = await self.local.get(SIGNAL, headers=CHECK_INPUT)
            self.assertEqual(check.status, 200)
            item = await check.json()
            self.assertEqual(item["input_revision"], status["input_revision"])
            self.assertEqual(item["sound"], expected)
            for private in (digest, file.name, "Private prompt", "Guest script", "Host script"):
                self.assertNotIn(private, str((status, item)))
            return item["input_revision"]

        with patch.object(Output, "permission", side_effect=output.permission), patch("studio.check_input", source):
            allow(reply["id"], digest, alone=True)
            self.store.start_segment(question["id"], self.at)
            await observe(Sound.UNAPPROVED)  # Identical bytes, different role.
            self.at += 2
            self.store.finish_segment(question["id"], now=self.at)
            self.store.start_segment(reply["id"], self.at)
            profile.write_text(original)
            base = await observe(Sound.UNAPPROVED)
            other = ('[channels.cinema]\napproved_sha256 = []\n'
                     + f'approved_panel_replies = {{"{reply["id"]}" = "{digest}"}}\n')
            profile.write_text(original + other)
            self.assertIsInstance(output.permission("cinema"), Permit)
            self.assertEqual(await observe(Sound.UNAPPROVED), base)
            profile.write_text(original + other.replace(digest, "wrong"))
            self.assertEqual((await self.local.get(SIGNAL, headers=CHECK_INPUT)).status, 403)
            self.assertEqual((await (await self.local.get(STATUS)).json())["simulcast"], "invalid")
            allow(question["id"], digest)
            wrong = await observe(Sound.UNAPPROVED)
            allow(reply["id"], "0" * 64)
            changed = await observe(Sound.UNAPPROVED)
            self.assertFalse(recordings)
            allow(reply["id"], digest)
            accepted = await observe(Sound.AIR)
            self.assertEqual(len({base, wrong, changed, accepted}), 4)
            allow(reply["id"], digest, alone=True)
            await observe(Sound.AIR)
            self.assertEqual([r.audio for r in recordings], [data, data])
            self.assertTrue(recordings[-1].current())
            file.write_bytes(data + b"changed")
            self.assertFalse(recordings[-1].current())
            await observe(Sound.UNAPPROVED)
            file.write_bytes(data)
            profile.write_text(original)
            self.assertEqual(await observe(Sound.UNAPPROVED), base)
            allow(reply["id"], digest)
            self.store.finish_segment(question["id"], SegmentStatus.SKIPPED, now=self.at)
            await observe(Sound.NONE)
            self.assertEqual(len(recordings), 2)

    async def test_withdrawal_during_first_decode_survives_cancelled_monitor_cleanup(self) -> None:
        data = b"ID3" + bytes(512)
        file = self.store.audio_dir / "test_guest.mp3"
        file.write_bytes(data)
        output, _ = self.grant(data)
        question, ask, reply = self.answered_panel(file)
        assert output.directory is not None
        profile = output.directory / "studio-output.toml"
        digest = hashlib.sha256(data).hexdigest()
        profile.write_text(profile.read_text() + f'approved_panel_replies = {{"{reply["id"]}" = "{digest}"}}\n')
        self.store.start_segment(question["id"], self.at)
        self.at += 2
        self.store.finish_segment(question["id"], now=self.at)
        self.store.start_segment(reply["id"], self.at)

        # Keep the real studio subscriber, publisher and store. Drive one
        # encoder sample ourselves so the first decode straddles withdrawal.
        with patch.object(Output, "permission", side_effect=output.permission), \
                patch.object(Simulcast, "start", autospec=True) as start:
            sender = await self.connect(SEND + "main&output=hls")
            await sender.receive_json()
            await sender.send_bytes(FIRST)
            await sender.receive_json()
            start.assert_called_once()
            stream: Simulcast = start.call_args.args[0]
            frame = stream.latest()
            assert frame is not None and frame.programme.cue is not None
            self.assertIsInstance(frame.programme.cue.source, PanelReply)

            async def decode(cue: Cue | None, at: float) -> bytes:
                if cue is None:
                    return stream.sound.silence
                self.assertEqual(cue.segment, reply["id"])
                with self.assertRaises(asyncio.CancelledError):
                    await self.air.panel_withdraw(actor="guest-c", ask_id=ask["id"])
                return b"already decoded"

            with patch.object(self.air.panel_mix, "retire", side_effect=asyncio.CancelledError) as retire, \
                    patch.object(stream.sound, "block", side_effect=decode):
                picture, block = await stream._sample(asyncio.get_running_loop().time(), None, True)
            retire.assert_awaited_once_with(question["id"])
            self.assertFalse(self.store.reply_origin_current(reply["id"], self.at, starting=True))
            self.assertIsNone(picture)
            self.assertEqual(block, stream.sound.silence)
            self.assertTrue(stream.check_replies(lambda _: False))

    async def test_a_withdrawn_guest_stops_only_the_output_that_carried_the_answer(self) -> None:
        output, permit = self.grant(b"test")
        cue = Cue("one", PanelReply("test_guest.mp3"), self.at - 1, self.at + 1)
        room = Transmission(lambda: Programme({}, cue.end, cue), self.air.clock)
        room.programme = room.read()
        room.picture = Frame(room.programme, FIRST, 1, 0)
        stream = Simulcast(output, permit, "main", room.identity, room.latest, room.next_frame,
                           room.clock, PICTURE_TIMEOUT)
        stream.state = State.LIVE
        loop = asyncio.get_running_loop()
        with patch.object(stream.sound, "block", new=AsyncMock(return_value=stream.sound.silence)):
            _, block = await stream._sample(loop.time(), None, False)
        self.assertEqual(block, stream.sound.silence)
        self.assertTrue(stream.check_replies(lambda _: False))
        # The guest changes their mind after the first JPEG has reached
        # the pipe, while the pending audio is still in the sender.
        async def withdraw() -> None:
            room.invalidate()
            self.assertTrue(stream.check_replies(lambda seg: seg != "other"))
            self.assertFalse(stream.check_replies(lambda seg: seg != cue.segment))

        process = Mock()
        process.stdin.drain = AsyncMock(side_effect=withdraw)
        sender, reader = socket.socketpair()
        with sender, reader, patch.object(stream.sound, "block", new=AsyncMock(return_value=b"guest")):
            sender.setblocking(False)
            reader.setblocking(False)
            async with asyncio.timeout(2):
                await stream._encode(process, sender, b"bars", self.root)
            process.stdin.write.assert_called_once_with(FIRST)
            with self.assertRaises(BlockingIOError):
                reader.recv(1)
        self.assertEqual(stream.frames, 0)
        self.assertEqual(stream.state, State.REVOKED)
        self.assertFalse(stream.check_replies(lambda _: True))
        self.assertIsNone(await stream.read("tv.m3u8"))
        self.assertFalse(room.ended)

    def test_panel_cue_needs_a_current_server_selected_voice_and_a_distinct_grant(self) -> None:
        import studio

        row = {"kind": SegmentKind.VOICE, "id": "b" * 64, "is_panel": True,
               "started_at": self.at, "ends_at": self.at + 4, "audio_url": "/voice/test_answer.mp3"}
        air = {"channel": {}, "now": self.at, "mode": "live", "playing": row}
        self.assertIsNone(studio.programme("station", "main", air, None).cue)
        self.assertIsNone(studio.programme("station", "main", air, None, panel_reply_id="other").cue)
        cue = studio.programme("station", "main", air, None, panel_reply_id=str(row["id"])).cue
        assert cue is not None
        self.assertIsInstance(cue.source, PanelReply)
        for change in ({"is_panel": None}, {"kind": SegmentKind.SPOT}, {"kind": SegmentKind.TRACK},
                       {"track": {"id": "other"}}, {"audio_url": "https://example.org/test_answer.mp3"}):
            invalid = {**air, "playing": {**row, **change}}
            self.assertIsNone(studio.programme("station", "main", invalid, None, panel_reply_id=str(row["id"])).cue)

    async def test_input_check_accepts_only_the_current_station_source_without_claiming_the_sender(self) -> None:
        self.assertEqual((await self.local.get(SIGNAL, headers=CHECK_INPUT)).status, 403)
        self.assertEqual((await self.local.head(SIGNAL, headers=CHECK_INPUT)).status, 405)
        for query in ("&ch=cinema", "&file=other.mp3", "&offset=10"):
            self.assertEqual((await self.local.get(SIGNAL + query, headers=CHECK_INPUT)).status, 400)
        _, permit = self.grant(b"another recording")
        file = self.store.audio_dir / "test_approved.mp3"
        file.write_bytes(b"ID3" + bytes(512))
        item = self.store.enqueue_segment(kind=SegmentKind.VOICE, speaker="host-a", duration=45,
                                          audio_file=file.name, text="Private script", now=self.at)
        self.store.start_segment(item["id"], self.at)
        with (patch.object(Output, "permission", return_value=permit),
              patch("studio_sound.asyncio.create_subprocess_exec") as start):
            for headers in ({}, {**CHECK_INPUT, "Sec-Fetch-Site": "cross-site"},
                            {**CHECK_INPUT, "Origin": "https://radio.example"}):
                self.assertEqual((await self.local.get(SIGNAL, headers=headers)).status, 403)
            result = await (await self.local.get(SIGNAL, headers=CHECK_INPUT)).json()
            start.assert_not_called()
            status = await (await self.local.get(STATUS)).json()
            self.assertTrue(status["input_revision"])
            self.assertEqual(result.pop("input_revision"), status["input_revision"])
            self.assertEqual(result, {"channel": "main", "segment": item["id"], "at": self.at,
                                      "sound": "unapproved"})
            self.assertFalse(status["occupied"])
            sender = await self.connect(SEND + "main")
            await sender.receive_json()
            self.assertEqual((await self.local.get(SIGNAL, headers=CHECK_INPUT)).status, 409)
            start.assert_not_called()

    async def test_input_check_discards_a_late_read_after_a_cut_or_a_revocation(self) -> None:
        output, _ = self.grant(b"one")
        segment = self.store.enqueue_segment(kind=SegmentKind.TRACK, duration=30, speaker="host-a",
                                             title="First song", now=self.at)
        self.store.start_segment(segment["id"], self.at)
        entered, resume = asyncio.Event(), asyncio.Event()

        async def delayed(*_args: object) -> dict:
            entered.set()
            await resume.wait()
            return {"sound": "air", "peak_dbfs": [-12.5]}

        with patch.object(Output, "permission", side_effect=output.permission), patch("studio.check_input", delayed):
            async with asyncio.timeout(5):
                initial = await (await self.local.get(STATUS)).json()
                for code in (403, 409):
                    entered.clear()
                    resume.clear()
                    waiting = asyncio.ensure_future(self.local.get(SIGNAL, headers=CHECK_INPUT))
                    await entered.wait()
                    self.assertEqual((await self.local.get(SIGNAL, headers=CHECK_INPUT)).status, 409)
                    self.assertFalse((await (await self.local.get(STATUS)).json())["occupied"])
                    if code == 403:
                        self.grant(b"two")
                        changed = await (await self.local.get(STATUS)).json()
                        self.assertEqual(initial["profile"], changed["profile"])
                        self.assertNotEqual(initial["input_revision"], changed["input_revision"])
                    else:
                        self.at += 31
                    resume.set()
                    self.assertEqual((await waiting).status, code)
            self.assertFalse((await (await self.local.get(STATUS)).json())["occupied"])

    async def test_input_check_reaps_a_stalled_decoder_and_can_measure_again(self) -> None:
        audio = b"ID3" + bytes(512)
        _, permit = self.grant(audio)
        file = self.store.audio_dir / "test_approved.mp3"
        file.write_bytes(audio)
        part = self.store.enqueue_segment(kind=SegmentKind.VOICE, speaker="host-a", duration=45,
                                          audio_file=file.name, text="Test", now=self.at)
        self.store.start_segment(part["id"], self.at)
        # Use real pipes and the endpoint's deadline, without requiring FFmpeg.
        launch = asyncio.create_subprocess_exec
        replies = iter((
            "raise SystemExit(17)",
            "import time; time.sleep(60)",
            # A longer recording keeps producing samples when the check
            # closes the pipe. Avoid racing normal exit at exactly one second.
            "import sys; sys.stdout.buffer.write(bytes([0, 64]) * 480000)",
        ))
        children: list[asyncio.subprocess.Process] = []

        async def decoder(*_args: object, **_kwargs: object) -> asyncio.subprocess.Process:
            child = await launch(sys.executable, "-c", next(replies), stdin=asyncio.subprocess.PIPE,
                                 stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.DEVNULL)
            children.append(child)
            return child

        try:
            with (patch.object(Output, "permission", return_value=permit),
                  patch("studio_sound.asyncio.create_subprocess_exec", decoder)):
                async with asyncio.timeout(15):
                    failed = await (await self.local.get(SIGNAL, headers=CHECK_INPUT)).json()
                    self.assertEqual(failed["sound"], "unreadable")
                    self.assertNotIn("peak_dbfs", failed)
                    self.assertEqual(children[0].returncode, 17)
                    self.assertEqual((await self.local.get(SIGNAL, headers=CHECK_INPUT)).status, 503)
                    self.assertEqual(children[1].returncode, -signal.SIGKILL)
                    recovered = await (await self.local.get(SIGNAL, headers=CHECK_INPUT)).json()
                    self.assertEqual(recovered["segment"], part["id"])
                    self.assertEqual(recovered["peak_dbfs"], [-6.0])
                    self.assertEqual(children[2].returncode, -signal.SIGKILL)
                    self.assertFalse((await (await self.local.get(STATUS)).json())["occupied"])
        finally:
            for child in children:
                if child.returncode is None:
                    child.kill()
                    await child.communicate()

    async def test_cut_while_reading_audio_waits_for_the_picture_and_uses_its_cue(self) -> None:
        output, permit = self.grant(b"local")
        first = Cue("first", Speech("first.mp3"), self.at, self.at + 10)
        second = Cue("second", Speech("second.mp3"), self.at, self.at + 10)

        async def exercise(following: Cue, delay: float) -> None:
            # Both cues already cover the delayed slot. This test changes
            # the picture during the read, independently of the cut time.
            self.at = first.start + delay + 0.5
            initial = Programme({}, first.end, first)
            room = Transmission(lambda: initial, self.air.clock)
            room.programme = initial
            room.picture = Frame(initial, FIRST, 1, 0)
            waiting = asyncio.Event()
            reads = []

            async def decode(cue: Cue | None, at: float) -> bytes:
                reads.append(cue)
                if len(reads) == 1:
                    room.invalidate()
                return b"one" if cue == first else b"two"

            async def next_frame(previous: int | None) -> None:
                waiting.set()
                await room.next_frame(previous)

            stream = Simulcast(output, permit, "main", room.identity, room.latest, next_frame,
                               room.clock, PICTURE_TIMEOUT)
            with patch.object(stream.sound, "block", new=decode):
                async with asyncio.timeout(2), asyncio.TaskGroup() as group:
                    due = asyncio.get_running_loop().time() - delay
                    sample = group.create_task(stream._sample(due, None, False))
                    await waiting.wait()
                    self.assertFalse(sample.done())
                    room.programme = Programme({}, following.end, following)
                    room.picture = Frame(room.programme, SECOND, 2, 0)
                    room.advanced.set()
            frame, audio = sample.result()
            self.assertIs(frame, room.picture)
            self.assertEqual(audio, b"one" if following == first else b"two")
            self.assertEqual(reads, [first] if following == first else [first, second])

        for following, delay in ((second, 0), (first, 0), (second, CUT_WAIT + 0.25)):
            with self.subTest(following=following.segment, delay=delay):
                await exercise(following, delay)

    async def test_delayed_slots_do_not_reveal_the_next_title_before_its_sound(self) -> None:
        output, permit = self.grant(b"other", "full-hd")
        file = self.store.audio_dir / "test_delayed.mp3"
        file.write_bytes(b"ID3" + bytes(512))
        cue = Cue("new", Speech(file.name), self.at - 2, self.at + 10)
        clock = asyncio.get_running_loop().time
        for programme in (Programme({}, cue.end, cue), Programme({"start": cue.start}, cue.end)):
            with self.subTest(audio=programme.cue is not None):
                room = Transmission(lambda show=programme: show, self.air.clock)
                room.programme = programme
                room.picture = Frame(programme, SECOND, 2, clock())
                stream = Simulcast(output, permit, "main", room.identity, room.latest, room.next_frame,
                                   room.clock, PICTURE_TIMEOUT)
                with patch("studio_sound.asyncio.create_subprocess_exec") as decoder:
                    for lag in (4.017, 2.1):
                        frame, block = await stream._sample(clock() - lag, 1, False)
                        self.assertIsNone(frame)
                        self.assertEqual(block, stream.sound.silence)
                        self.assertIsNone(stream.sound.cue)
                        stream._delivered(None, 1, block, lag)
                    self.assertEqual(stream.report()["slate_frames"], 2)
                    frame, block = await stream._sample(clock() - 1.9, None, True)
                    self.assertIs(frame, room.picture)
                    self.assertEqual(block, stream.sound.silence)
                    self.assertEqual(stream.sound.state, Sound.UNAPPROVED if programme.cue else Sound.NONE)
                    decoder.assert_not_called()

    async def test_picture_changed_at_the_write_deadline_waits_for_a_checked_slot(self) -> None:
        output, permit = self.grant(b"local")
        old = Frame(Programme({}, None), FIRST, 1, 0)
        cue = Cue("late", Speech("late.mp3"), self.at - 1, self.at + 2)
        new = Frame(Programme({}, cue.end, cue), SECOND, 2, 0)
        latest = Mock(side_effect=[old, new])
        stream = Simulcast(output, permit, "main", "cut", latest, AsyncMock(), self.air.clock, PICTURE_TIMEOUT)
        due = asyncio.get_running_loop().time() - PICTURE_TIMEOUT
        self.assertEqual(await stream._sample(due, None, False), (None, stream.sound.silence))
        self.assertEqual(latest.call_count, 2)

    async def test_cut_keeps_aligned_samples_when_a_recording_ends_early(self) -> None:
        audio = b"ID3" + bytes(512)
        file = self.store.audio_dir / "test_cut.mp3"
        file.write_bytes(audio)
        output, permit = self.grant(audio, "full-hd")
        cue = Cue("take", Speech(file.name), self.at, self.at + 0.5)
        shortened = Cue(cue.segment, cue.source, cue.start, cue.start + 0.08)
        room = Transmission(lambda: Programme({}, cue.end, cue), self.air.clock)
        room.programme = room.read()
        room.picture = Frame(room.programme, FIRST, 1, 0)
        stream = Simulcast(output, permit, "main", room.identity, room.latest, room.next_frame,
                           room.clock, PICTURE_TIMEOUT)
        samples = 48_000 // stream.picture.fps
        pcm = b"".join(struct.pack("<h", i + 1) for i in range(3 * samples))
        # Supply known decoder output. The real file grant, sample cursor,
        # and remaining duration are all in use.
        def decode(*args, **_kwargs):
            offset = round(float(args[args.index("-ss") + 1]) * 48_000) * 2
            decoded = asyncio.StreamReader()
            decoded.feed_data(pcm[offset:])
            decoded.feed_eof()
            return Mock(stdin=BytesIO(), stdout=decoded, returncode=0, wait=AsyncMock(return_value=0))

        try:
            with patch("studio_sound.asyncio.create_subprocess_exec", side_effect=decode) as start:
                # A cut 47 ms into a delayed sample originally muted the
                # entire first block and part of the second at 30 fps.
                ahead = 0.047
                first = cue.start - ahead
                blocks = [
                    await stream._audio(cue, first),
                    await stream._audio(shortened, first + 1 / 30),
                    await stream._audio(shortened, first + 2 / 30),
                ]
                received = b"".join(blocks)
                end = round(.08 * 48_000) * 2
                self.assertEqual(received[:end], pcm[:end])
                self.assertFalse(any(received[end:]))
                self.assertEqual(stream.report()["cue_advance_ms"], 47)
                start.assert_awaited_once()
                self.assertEqual(await stream._audio(shortened, first + 3 / 30), stream.sound.silence)
                self.assertEqual(await stream._audio(None, shortened.end), stream.sound.silence)
                self.assertEqual(stream.report()["cue_advance_ms"], 0)
                future = Cue("future", cue.source, self.at + .005, self.at + 2)
                self.assertEqual(await stream._audio(future, self.at), stream.sound.silence)
                self.assertEqual(await stream._audio(cue, self.at - .25), stream.sound.silence)
                start.assert_awaited_once()

                # A picture update can discard a block and retry that same slot.
                await stream._audio(None, first)
                await stream._audio(cue, first)
                at = first + 1 / 30
                discarded = await stream._audio(cue, at)
                self.assertEqual(discarded, pcm[2 * samples:4 * samples])
                self.assertEqual(await stream._audio(shortened, at), discarded)
                self.assertEqual(start.await_count, 3)

                for late_samples, seek in enumerate(("0.000021", "0.000042", "0.000063", "0.000083"), 1):
                    with self.subTest(late_samples=late_samples):
                        await stream._audio(None, first)
                        block = await stream._audio(cue, cue.start + late_samples / 48_000)
                        call = start.await_args
                        assert call is not None, "No decoder started for the requested sample"
                        args = call.args
                        self.assertEqual(args[args.index("-ss") + 1], seek)
                        self.assertEqual(block, pcm[2 * late_samples:2 * (late_samples + samples)])
        finally:
            await stream.sound.close()

    async def test_cut_keeps_the_station_offset_for_late_joins_and_refuses_unapproved_audio(self) -> None:
        output, permit = self.grant(b"different")
        file = self.store.audio_dir / "test_refused.mp3"
        file.write_bytes(b"ID3" + bytes(512))
        cue = Cue("cut", Speech(file.name), self.at, self.at + 12)
        room = Transmission(lambda: Programme({}, cue.end, cue), self.air.clock)
        room.programme = room.read()
        room.picture = Frame(room.programme, FIRST, 1, 0)
        stream = Simulcast(output, permit, "main", room.identity, room.latest, room.next_frame,
                           room.clock, PICTURE_TIMEOUT)
        with patch("studio_sound.asyncio.create_subprocess_exec") as start:
            with patch.object(Output, "permission", return_value=permit):
                frame, block = await stream._sample(asyncio.get_running_loop().time() - .047, None, False)
                self.assertIs(frame, room.picture)
                self.assertEqual(block, stream.sound.silence)
                self.assertEqual(stream.sound.state, Sound.UNAPPROVED)
            start.assert_not_called()
        self.at += 3
        joined = Cue("joined", cue.source, cue.start, cue.end)
        with patch.object(stream.sound, "block", return_value=stream.sound.silence) as decoded:
            await stream._audio(joined, self.at)
            decoded.assert_awaited_once_with(joined, self.at)
        with patch.object(Output, "permission", return_value=None):
            picture, block = await stream._sample(asyncio.get_running_loop().time(), None, False)
        self.assertIsNone(picture)
        self.assertEqual(block, stream.sound.silence)
        self.assertEqual(stream.state, State.REVOKED)

    async def test_completed_input_intervals_keep_silence_separate_from_picture_loss(self) -> None:
        output, permit = self.grant(b"local")
        room = Transmission(lambda: Programme({}, None), self.air.clock)
        stream = Simulcast(output, permit, "main", room.identity, room.latest, room.next_frame,
                           room.clock, PICTURE_TIMEOUT)
        quiet = stream.sound.silence
        sound = b"\x00\x40" * (len(quiet) // 2)
        self.assertIsNone(stream.report()["last_interval"])
        previous = None
        for n, number in enumerate([*range(1, 13), *([12] * 8), *([None] * 4)]):
            stream._delivered(number, previous, sound if n < 18 else quiet, 0)
            previous = number
        first = {"seconds": 2, "end_frame": 24, "fresh": 12, "held": 8, "slate": 4, "silent": 6}
        self.assertEqual(stream.report()["last_interval"], first)
        for number in range(13, 37):
            self.assertEqual(stream.report()["last_interval"], first)
            stream._delivered(number, previous, sound, 0)
            previous = number
        report = stream.report()
        self.assertEqual(report["last_interval"],
                         {"seconds": 2, "end_frame": 48, "fresh": 24, "held": 0, "slate": 0, "silent": 0})
        self.assertEqual((report["held_frames"], report["slate_frames"], report["silent_blocks"]), (8, 4, 6))
        self.assertEqual((report["pcm_peak_dbfs"], report["silent_ms"], report["max_silent_ms"]), (-6.0, 0, 500))

    async def test_stereo_peaks_only_cover_complete_delivered_half_seconds(self) -> None:
        def exercise(name: str) -> None:
            output, permit = self.grant(b"local", name, stereo=True)
            room = Transmission(lambda: Programme({}, None), self.air.clock)
            stream = Simulcast(output, permit, "main", room.identity, room.latest, room.next_frame,
                               room.clock, PICTURE_TIMEOUT)
            stream.state = State.LIVE
            window = stream.picture.fps // 2

            def feed(left: int, right: int, blocks: int = window) -> None:
                block = struct.pack("<hh", left, right) * (len(stream.sound.silence) // 4)
                for _ in range(blocks):
                    stream._delivered(1, 1, block, 0)

            def reading() -> dict[str, object]:
                current = stream.report()["stereo_input"]
                assert isinstance(current, dict)
                return current

            feed(-32768, 0, 1)
            feed(0, 0, window - 2)
            self.assertNotIn("stereo_input", stream.report())
            feed(0, 0, 1)
            first = {"end_frame": window, "peak_dbfs": [0.0, None, -6.0], "low": "right",
                     "low_windows": 1, "last_low": {"input": "right", "end_frame": window}}
            self.assertEqual(stream.report()["stereo_input"], first)
            self.assertIsNone(stream.report()["pcm_peak_dbfs"])
            feed(0, 16384)
            self.assertEqual(reading()["low"], "left")
            self.assertEqual(reading()["peak_dbfs"], [None, -6.0, -12.0])
            feed(-8192, 8192)
            anti = reading()
            self.assertEqual(anti["peak_dbfs"], [-12.0, -12.0, None])
            self.assertEqual(anti["low"], "mono")
            self.assertEqual(stream.report()["pcm_peak_dbfs"], -12.0)
            # Near cancellation can leave a half-integer sample. 32.5
            # is below the floor while 33 is above it.
            feed(8192, -8127)
            self.assertEqual(reading()["low"], "mono")
            feed(8192, -8126)
            self.assertIsNone(reading()["low"])
            feed(-32, 33)
            self.assertEqual(reading()["low"], "left")
            feed(32, -32)
            self.assertIsNone(reading()["low"])
            feed(0, 0)
            self.assertEqual(reading()["peak_dbfs"], [None, None, None])
            feed(-32768, -32768)
            self.assertEqual(stream.report(seen_silences=stream.silence_count)["stereo_input"], {
                "end_frame": 9 * window, "peak_dbfs": [0.0, 0.0, 0.0], "low": None,
                "low_windows": 5, "last_low": {"input": "left", "end_frame": 6 * window},
            })
            self.assertEqual(anti["low_windows"], 3)

            # A second console can miss several complete windows. It
            # should learn whether a recovery happened between its reads.
            stream.sound.state = Sound.AIR
            stream.sound.cue = Cue("one", Speech("first.mp3"), self.at, self.at + 60)
            feed(1000, 0)
            warning = reading()
            feed(0, 0, 2 * window)
            # The presenter shortens the same recording during a pause.
            stream.sound.cue = Cue("one", Speech("first.mp3"), self.at, self.at + 45)
            feed(32, -32)
            pause = reading()
            self.assertEqual(pause["low_before_pause"], "right")
            self.assertIsNone(pause["low"])
            self.assertEqual((pause["low_windows"], pause["last_low"]), (6, warning["last_low"]))
            feed(1000, 1000)
            feed(0, 0)
            self.assertNotIn("low_before_pause", reading())
            feed(-8192, 8192)
            feed(0, 0)
            self.assertEqual(reading()["low_before_pause"], "mono")
            stream.sound.state = Sound.UNAPPROVED
            feed(0, 0, 1)
            stream.sound.state = Sound.AIR
            feed(0, 0, window - 1)
            self.assertNotIn("low_before_pause", reading())
            feed(0, 1000, window - 1)
            stream.sound.cue = Cue("two", Speech("second.mp3"), self.at, self.at + 60)
            feed(0, 0, 1)
            self.assertEqual(reading()["low"], "left")
            feed(0, 0)
            self.assertNotIn("low_before_pause", reading())
            feed(0, 1000)
            feed(0, 0, 3 * window)
            self.assertEqual(reading()["low_before_pause"], "left")
            stream.sound.cue = Cue("two", Speech("replacement.mp3"), self.at, self.at + 60)
            feed(0, 0)
            self.assertNotIn("low_before_pause", reading())
            feed(0, 1000)
            stream._delivered(None, 1, stream.sound.silence, 0)
            feed(0, 0, window - 1)
            self.assertNotIn("low_before_pause", reading())
            stream.state = State.REVOKED
            self.assertNotIn("stereo_input", stream.report())

        for name in ("studio", "hd", "full-hd"):
            with self.subTest(name=name):
                exercise(name)

    async def test_silence_history_counts_delivered_zero_blocks_and_splits_input_changes(self) -> None:
        output, permit = self.grant(b"local", "full-hd")
        room = Transmission(lambda: Programme({}, None), self.air.clock)
        stream = Simulcast(output, permit, "main", room.identity, room.latest, room.next_frame,
                           room.clock, PICTURE_TIMEOUT)
        room.output = stream
        zero = stream.sound.silence
        signal = zero[:-2] + bytes((1, 0))

        def record(samples: bytes, state: Sound, number: int | None = 1, *, same: bool = True) -> None:
            stream.sound.state = state
            stream._delivered(number, 1, samples, 0, same_cue=same)

        record(signal, Sound.AIR)
        record(zero, Sound.UNAPPROVED)
        record(zero, Sound.UNAPPROVED)
        self.assertEqual(stream.report()["silent_ms"], 67)
        self.assertEqual(stream.report()["silent_input"], {"state": "unapproved", "start_frame": 1, "end_frame": 3})
        self.assertNotIn("silent_input", stream.report(seen_silences=0))
        self.assertNotIn("silence_history", stream.report(seen_silences=0))
        record(zero, Sound.UNREADABLE)
        prior = stream.report(seen_silences=0)["silence_history"]
        self.assertEqual(prior, {"completed": 1, "recent": (
            {"start_frame": 1, "end_frame": 3, "state": "unapproved"},
        )})
        record(zero, Sound.UNREADABLE, same=False)
        record(zero, Sound.NONE, None)
        record(zero, Sound.AIR)
        record(signal, Sound.AIR)
        status = room.readings()["output"]
        assert isinstance(status, dict)
        self.assertEqual(status["silent_blocks"], 6)
        self.assertEqual(status["max_silent_ms"], 200)
        self.assertNotIn("silent_input", status)
        self.assertEqual([r["state"] for r in status["silence_history"]["recent"]],
                         ["air", "slate", "cut", "unreadable", "unapproved"])
        self.assertEqual(status["silence_history"]["recent"][0]["end_frame"], 7)
        self.assertNotIn("silence_history", stream.report(seen_silences=5))

        for _ in range(20):
            record(zero, Sound.ENDED)
            record(signal, Sound.AIR)
        current = stream.report()["silence_history"]
        assert isinstance(current, dict)
        self.assertEqual((current["completed"], len(current["recent"])), (25, 12))
        self.assertEqual(current["recent"][0], {"start_frame": 46, "end_frame": 47, "state": "ended"})
        self.assertEqual(current["recent"][-1]["start_frame"], 24)
        self.assertEqual(status["silence_history"]["completed"], 5)
        another = Simulcast(output, permit, "main", room.identity, room.latest, room.next_frame,
                            room.clock, PICTURE_TIMEOUT)
        self.assertEqual(another.report()["silence_history"], {"completed": 0, "recent": ()})

    async def test_input_relief_does_not_retime_the_output_and_releases_a_failed_encoder(self) -> None:
        output, permit = self.grant(b"local", "full-hd")
        room = Transmission(lambda: Programme({}, None), self.air.clock)
        stream = Simulcast(output, permit, "main", room.identity, room.latest, room.next_frame,
                           room.clock, PICTURE_TIMEOUT)
        stream.state = State.LIVE
        limits = []
        for n, delay in enumerate((0, 1.2, .9, .6, .4, .9, 1.1)):
            stream._delivered(n, n - 1, stream.sound.silence, delay)
            limits.append(stream.input_fps)
        self.assertEqual(limits, [30, 12, 12, 12, 30, 30, 12])
        self.assertEqual(stream.report()["input_reductions"], 2)
        self.assertEqual(stream.report()["fps"], 30)
        self.assertEqual(stream.report()["silent_ms"], round(7000 / 30))
        stream.state = State.FAILED
        self.assertEqual(stream.input_fps, 30)

    async def test_overdue_cut_without_a_picture_can_still_send_silence_and_resume(self) -> None:
        output, permit = self.grant(b"local")
        next_show = Programme({}, None)
        room = Transmission(lambda: next_show, self.air.clock)
        stream = Simulcast(output, permit, "main", room.identity, room.latest, room.next_frame,
                           room.clock, PICTURE_TIMEOUT)
        # Five seconds of upstream delay leave one second to wait, check
        # the grant and deliver a slate before the encoder would be lost.
        clock = asyncio.get_running_loop().time
        due = clock() - 5
        async with asyncio.timeout_at(due + PICTURE_TIMEOUT):
            frame, audio = await stream._sample(due, 1, False)
        self.assertIsNone(frame)
        self.assertEqual(audio, stream.sound.silence)
        self.assertGreater(stream.max_cut_wait, 0)
        room.programme = next_show
        room.picture = Frame(next_show, SECOND, 2, clock())
        following, _ = await stream._sample(clock(), None, True)
        self.assertIs(following, room.picture)

    async def test_unapproved_local_copy_can_only_fall_back_to_a_declared_approved_master(self) -> None:
        approved = b"ID3 approved"
        refused = b"ID3 replaced"
        _, permit = self.grant(approved)
        vault = MediaVault(self.store.db, self.root / "vault")
        path = self.root / "master.mp3"
        path.write_bytes(approved)
        asset = vault.register_existing("operator", {"file_path": str(path), "title": "Test"}, allow_any_path=True)
        digest = asset["asset_id"]
        path.write_bytes(refused)
        first = {"id": "local:" + "1" * 64, "source": TrackSource.LOCAL, "local_path": str(path)}
        alternate = {"id": "vault:" + digest, "source": TrackSource.VAULT}
        only = master([(first, None)], permit, self.root, vault)
        assert only
        self.assertEqual(_approved(permit, Cue("only", only, 0, 1)), Sound.UNAPPROVED)
        both = master([(first, None), (alternate, None)], permit, self.root, vault)
        assert both
        cue = Cue("both", both, 0, 1)
        recording = _approved(permit, cue)
        assert isinstance(recording, Recording)
        self.assertEqual(recording.audio, approved)
        self.assertTrue(recording.current())
        stored = vault.file_path(digest)
        assert stored is not None
        stored.write_bytes(refused)
        self.assertFalse(recording.current())
        self.assertIsInstance(_approved(permit, cue), Sound)

    async def test_stopping_does_not_wait_for_the_last_screen_to_acknowledge(self) -> None:
        async with asyncio.timeout(PICTURE_TIMEOUT / 2):
            sender = await self.connect(SEND + "main")
            await sender.receive_json()
            paused = await self.connect(WATCH + "main")
            await sender.send_bytes(FIRST)
            self.assertEqual(await paused.receive_bytes(), FIRST)
            await paused.send_str("shown")
            await sender.receive_json()
            await sender.send_bytes(SECOND)
            self.assertEqual(await paused.receive_bytes(), SECOND)
            # The last frame is still being drawn. No final "shown" is coming.
            await sender.close()
            closed = await paused.receive()
            self.assertEqual((closed.type, closed.data), (WSMsgType.CLOSE, 1000))
            next_sender = await self.connect(SEND + "main")
            self.assertEqual((await next_sender.receive_json())["viewers"], 0)

    async def test_a_late_frame_is_dropped_and_video_does_not_change_the_station(self) -> None:
        async with asyncio.timeout(8):
            producer = await self.connect(SEND + "main")
            initial = (await producer.receive_json())["programme"]
            self.assertIsNone(initial["segment"])
            viewer = await self.connect(WATCH + "main")
            segment = self.store.enqueue_segment(
                kind=SegmentKind.TRACK, channel="main", duration=60.0, speaker="station",
                title="Window seat", now=self.at,
            )
            self.store.start_segment(segment["id"], self.at)
            self.air.notify_change("main", "playback")
            await producer.send_bytes(FIRST)
            after = await producer.receive_json()
            self.assertEqual(after["accepted"], 0)
            self.assertEqual(after["programme"]["segment"], segment["id"])
            self.assertEqual(after["programme"]["title"], "Window seat")
            self.assertNotIn("audio_url", after["programme"])
            self.assertNotIn("text", after["programme"])
            self.air.notify_change("main", "reaction", category="reaction", data={"reactions": {}})
            await producer.send_bytes(SECOND)
            self.assertEqual(await viewer.receive_bytes(), SECOND)
            await viewer.send_str("shown")
            self.assertEqual((await producer.receive_json())["accepted"], 1)
            self.at += 60
            await producer.send_bytes(FIRST)
            rotated = await producer.receive_json()
            self.assertEqual(rotated["accepted"], 1)
            self.assertIsNone(rotated["programme"]["segment"])
            await producer.close()
            playing = self.store.current_segment("main")
            assert playing is not None, "Disconnecting the console stopped the radio"
            self.assertEqual(playing["id"], segment["id"])
            self.assertEqual(self.store.queued_segments("main"), [])

    async def test_bad_publisher_releases_the_channel_and_stops_the_monitor(self) -> None:
        async with asyncio.timeout(8):
            sender = await self.connect(SEND + "main")
            await sender.receive_json()
            viewer = await self.connect(WATCH + "main")
            await sender.send_bytes(b"not an image")
            self.assertEqual((await sender.receive()).data, 1003)
            self.assertEqual((await viewer.receive()).type, WSMsgType.CLOSE)
            replacement = await self.connect(SEND + "main")
            self.assertEqual((await replacement.receive_json())["accepted"], 0)
