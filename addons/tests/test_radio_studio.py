"""Checks for command-line capture, relay, sound measurements and captions."""
from __future__ import annotations

import asyncio
import hashlib
import runpy
import socket
import struct
import sys
import unittest
from io import BytesIO
from pathlib import Path
from unittest.mock import AsyncMock, MagicMock, Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from radio_link_receivers import listener_ports


# Keep literal paths at the call sites so CI can follow the same inputs
# as the other radio tests without evaluating test code.
def _load_script(name: str):
    return runpy.run_path(str(Path(__file__).resolve().parents[2] / "scripts" / name))


class CaptionExport(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.script = _load_script("radio-caption.py")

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
        journal = _load_script("lib/radio_input_silence.py")["Journal"]()
        output = {"frames": 30, "silence_history": {"completed": 0, "recent": []}}
        self.assertIsNone(journal.finish({**output, "silent_ms": 100}))
        self.assertEqual(journal.finish({**output, "silent_ms": 0}),
                         {"completed": 0, "intervals": [], "ongoing": None})

    def test_rolling_history_keeps_old_events_and_maps_only_verifiable_intersections(self) -> None:
        api = _load_script("lib/radio_input_silence.py")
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
        scan = _load_script("lib/radio_channel_levels.py")["scan"]
        policy = _load_script("lib/radio_programme_limits.py")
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
        scan = _load_script("lib/radio_channel_levels.py")["scan"]
        api = _load_script("lib/radio_programme_limits.py")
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
        intervals = _load_script("radio-aircheck.py")["intervals"]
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
        api = _load_script("lib/radio_programme_limits.py")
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
        record = _load_script("radio-aircheck.py")["record"]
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
        api = _load_script("lib/radio_recording_window.py")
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
        finish = _load_script("radio-aircheck.py")["finish_rtmp"]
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
