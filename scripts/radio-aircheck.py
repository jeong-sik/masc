"""Record local HLS, check an existing recording or feed a local SRT or RTMP receiver."""

from __future__ import annotations

import argparse
import asyncio
import fcntl
import hashlib
import json
import math
import os
import re
import shutil
import socket
import struct
import subprocess
import time
from contextlib import AsyncExitStack, suppress
from datetime import UTC, datetime
from fractions import Fraction
from http.client import HTTPConnection, HTTPException
from pathlib import Path
from tempfile import TemporaryDirectory
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from lib.radio_input_silence import Journal
    from lib.radio_programme_limits import Limits
    from lib.radio_recording_window import Input


def channel_id(name: str) -> bool:
    return len(name) <= 64 and re.fullmatch("[a-z0-9]+(?:-[a-z0-9]+)*", name) is not None


def current(port: int, channel: str) -> tuple[str, dict]:
    if not 0 < port < 65536 or not channel_id(channel):
        raise ValueError("Supply a local port and channel ID")
    connection = HTTPConnection("127.0.0.1", port, timeout=5)
    try:
        connection.request("GET", f"/studio/status?ch={channel}")
        response = connection.getresponse()
        if response.status != 200:
            raise ValueError(f"Studio status returned HTTP {response.status}")
        data = json.load(response)
    finally:
        connection.close()
    transmission = data.get("transmission") or {}
    output = transmission.get("output") or {}
    links = output.get("playlists")
    if (data.get("simulcast") != "available" or not links or output["state"] != "live"
            or data["programme"]["channel"] != channel):
        raise ValueError("This channel has no active HLS output")
    match = re.fullmatch(rf"(/studio/output/{re.escape(channel)}/[0-9a-f]{{32}}/)tv\.m3u8", links["tv"])
    if not match or links["radio"] != match[1] + "radio.m3u8":
        raise ValueError("Unexpected studio playlist address")
    return f"http://127.0.0.1:{port}" + match[1], output


async def stop(process: asyncio.subprocess.Process) -> None:
    if process.returncode is None:
        try:
            process.kill()
        except ProcessLookupError:
            pass
        await process.wait()


def rtmp_complete(tail: bytes, channel: str) -> bool:
    """Verify the two final AMF0 calls from FFmpeg's native RTMP writer."""
    # deleteStream(string), transaction(number), null, stream ID(number).
    # Its transaction follows FCUnpublish's and ends the byte stream.
    delete = struct.Struct(">16sd2sd")
    if len(tail) < delete.size:
        return False
    name, call, types, stream = delete.unpack(tail[-delete.size:])
    if (name != b"\x02\x00\x0cdeleteStream\x00" or types != b"\x05\x00"
            or not call.is_integer() or call < 2 or not stream.is_integer() or stream < 0):
        return False
    # Both commands fit one native chunk even for a 64-byte channel.
    # The intervening RTMP chunk header takes between 1 and 18 bytes.
    unpublish = (b"\x02\x00\x0bFCUnpublish\x00" + struct.pack(">d", call - 1)
                 + b"\x05\x02" + struct.pack(">H", len(channel)) + channel.encode("ascii"))
    prior = tail[:-delete.size]
    at = prior.rfind(unpublish)
    return at >= 0 and 1 <= len(prior) - at - len(unpublish) <= 18


async def finish_rtmp(listener: socket.socket, target: int, channel: str) -> tuple[float, int]:
    """Let a local reader finish acknowledging a bounded RTMP stream after FFmpeg exits."""
    loop = asyncio.get_running_loop()
    incoming, _ = await loop.sock_accept(listener)
    listener.close()
    with incoming, socket.socket() as receiver:
        receiver.setblocking(False)
        receiver.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        await loop.sock_connect(receiver, ("127.0.0.1", target))

        async def publish() -> tuple[bool, int]:
            reset = False
            tail = b""
            forwarded = 0
            while True:
                try:
                    chunk = await loop.sock_recv(incoming, 65536)
                except ConnectionResetError:
                    # FFmpeg may still report success after abandoning the
                    # final packet. Drain what arrived and fail the relay.
                    reset = True
                    break
                if not chunk:
                    break
                await loop.sock_sendall(receiver, chunk)
                forwarded += len(chunk)
                tail = (tail + chunk[-256:])[-256:]
            # Send FIN only in the programme direction. A receiver still
            # reading its queue can send RTMP acknowledgements until EOF.
            receiver.shutdown(socket.SHUT_WR)
            return not reset and rtmp_complete(tail, channel), forwarded

        async def replies() -> None:
            forwarding = True
            while chunk := await loop.sock_recv(receiver, 65536):
                if forwarding:
                    try:
                        await loop.sock_sendall(incoming, chunk)
                    except (BrokenPipeError, ConnectionResetError):
                        # The publisher has closed. Keep draining replies.
                        forwarding = False

        packets = asyncio.create_task(publish())
        feedback = asyncio.create_task(replies())
        try:
            await asyncio.wait((packets, feedback), return_when=asyncio.FIRST_COMPLETED)
            if not packets.done():
                await feedback
                raise RuntimeError("RTMP receiver closed before the publisher")
            clean, forwarded = await packets
            started = time.monotonic()
            await feedback
            if not clean:
                raise RuntimeError("RTMP publisher did not complete its closing commands")
            return time.monotonic() - started, forwarded
        finally:
            packets.cancel()
            feedback.cancel()
            await asyncio.gather(packets, feedback, return_exceptions=True)


async def relay(
    port: int, channel: str, seconds: int | None, protocol: str, target: int, reference: Path | None = None,
) -> None:
    """One local downstream per process so a stopped destination cannot block its peers."""
    if not 0 < target < 65536 or port == target:
        raise ValueError("Choose a separate receiver port between 1 and 65535")
    if reference:
        if not seconds:
            raise ValueError("A reference requires a timed relay")
        reference = reference.absolute()
    started = time.monotonic()
    started_at = datetime.now(UTC)
    drain = forwarded = None
    if protocol == "rtmp" and seconds is not None:
        # Only a timed relay can end cleanly. Own the final TCP shutdown
        # for that connection. Accept one local FFmpeg, then close the port.
        with socket.socket() as listener:
            listener.bind(("127.0.0.1", 0))
            listener.listen(1)
            listener.setblocking(False)
            inlet = listener.getsockname()[1]
            finishing = asyncio.create_task(finish_rtmp(listener, target, channel))
            try:
                out_us = await transmit(port, channel, seconds, protocol, inlet, reference)
                try:
                    waited, forwarded = await asyncio.wait_for(finishing, 8)
                    drain = round(waited, 3)
                except TimeoutError as exc:
                    raise TimeoutError("RTMP receiver did not finish") from exc
            finally:
                finishing.cancel()
                await asyncio.gather(finishing, return_exceptions=True)
    else:
        out_us = await transmit(port, channel, seconds, protocol, target, reference)
    # Sender timestamps and orderly shutdown cannot confirm remote decoding.
    reply = {"protocol": protocol, "out_time_us": out_us, "reply_drain_s": drain,
             "forwarded_bytes": forwarded, "elapsed": round(time.monotonic() - started, 3)}
    if reference:
        # A stopped or interrupted relay must never leave a completion receipt.
        sent = {"version": 1, "channel": channel, "started": started_at.isoformat(), "seconds": seconds,
                "protocol": protocol, "sha256": digest(reference / "reference.mp4")}
        receipt = {"sent": sent, "sha256": receipt_hash(sent)}
        publish(reference, {"sent.json": json.dumps(receipt, indent=2) + "\n"})
        reply["reference_sha256"] = sent["sha256"]
    print(json.dumps(reply))


async def transmit(
    port: int, channel: str, seconds: int | None, protocol: str, target: int, reference: Path | None,
) -> int:
    base, source = current(port, channel)
    if reference:
        reference.mkdir(mode=0o700, parents=True)
    match protocol:
        case "srt":
            # Live SRT normally drops any queued tail at close. Flush
            # packets as they arrive and allow an orderly bounded stop.
            url = f"srt://127.0.0.1:{target}?mode=caller&transtype=live&pkt_size=1316&latency=200000&linger=1"
            mux = ("-f", "mpegts", "-muxdelay", "0", "-flush_packets", "1", url)
        case "rtmp":
            url = f"rtmp://127.0.0.1:{target}/live/{channel}"
            # FFmpeg 6.1 checks for RTMP replies at this packet interval.
            # Read them promptly. Closing with unread replies can reset
            # the socket before the receiver gets the last picture.
            mux = ("-f", "flv", "-flvflags", "no_duration_filesize",
                   "-flush_packets", "1", "-tcp_nodelay", "1", "-rtmp_flush_interval", "1", url)
        case _:
            raise ValueError("Unknown relay")
    # Never accept arbitrary URLs or keys. Copy existing H.264 and AAC with
    # input pacing. Start at the newest complete segment, not the archive.
    duration = ["-t", str(seconds)] if seconds else []
    streams = ["-map", "0:v:0", "-map", "0:a:0", "-c", "copy"]
    # A second read of a rolling playlist can start at a different segment.
    # Remux the very same input packets to disk only on explicit request.
    # Two independent MPEG-TS readers with identical FFmpeg settings can
    # produce byte-identical MP4s. Label only the local file, never the wire.
    archive = [
        *duration, *streams, "-metadata", "comment=MASC Radio sender reference",
        "-f", "mp4", str(reference / "reference.mp4"),
    ] if reference else []
    source_args = ["-protocol_whitelist", "http,tcp", "-f", "hls", "-live_start_index", "-1",
                   "-i", base + "tv.m3u8"]
    async with AsyncExitStack() as cleanup:
        interleaver = reader = None
        if protocol == "srt":
            # A fragmented MP4 can deliver one track in a group. Pacing
            # that input still lets the TS muxer burst a whole segment.
            # Interleave first, then pace the ordered packets. Only the
            # two FFmpeg children keep this bounded pipe open.
            read_fd, write_fd = os.pipe()
            reader = cleanup.enter_context(os.fdopen(read_fd, "rb"))
            with os.fdopen(write_fd, "wb") as writer:
                interleaver = await asyncio.create_subprocess_exec(
                    "ffmpeg", "-nostdin", "-nostats", "-loglevel", "error", "-xerror",
                    *source_args, *duration, *streams, "-f", "mpegts", "-muxdelay", "0",
                    "-flush_packets", "1", "pipe:1", stdout=writer,
                )
                cleanup.push_async_callback(stop, interleaver)
            source_args = ["-protocol_whitelist", "pipe", "-probesize", "512000", "-analyzeduration", "120000",
                           "-f", "mpegts", "-i", "pipe:0"]
        process = await asyncio.create_subprocess_exec(
            "ffmpeg", "-nostdin", "-nostats", "-progress", "pipe:1", "-loglevel", "error", "-xerror", "-n",
            "-readrate", "1", *source_args, *duration, *streams, *mux, *archive,
            stdin=reader, stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.PIPE if archive else None,
        )
        errors = asyncio.create_task(stop_on_output_error(process))
        try:
            if reader is not None:
                reader.close()
            out_us = await monitor_relay(process, port, channel, base)
        finally:
            await stop(process)
            error = await errors
        if error:
            raise RuntimeError(f"{protocol.upper()} output error. {error}")
        if process.returncode or not seconds or out_us / 1e6 < seconds - 1 / source["fps"]:
            raise RuntimeError(f"{protocol.upper()} ended at output timestamp {out_us / 1e6:.3f} s")
        if interleaver is not None:
            async with asyncio.timeout(5):
                if await interleaver.wait():
                    raise RuntimeError("The SRT interleaver did not finish")
        return out_us


async def stop_on_output_error(process: asyncio.subprocess.Process) -> str:
    # With two outputs, FFmpeg 6.1 can keep writing the reference to the
    # requested duration after losing the receiver, even with -xerror.
    # Only errors go to stderr. Do not parse localized diagnostic text.
    if process.stderr is None:
        return ""
    first = await process.stderr.read(4096)
    if first:
        with suppress(ProcessLookupError):
            process.kill()
        while await process.stderr.read(65536):
            pass
    return first.decode(errors="replace").strip()


async def monitor_relay(process: asyncio.subprocess.Process, port: int, channel: str, base: str) -> int:
    last = time.monotonic()
    out_us = 0
    assert process.stdout is not None
    while True:
        # Stream copy has no encoded-frame counter on some FFmpeg
        # builds. Require advancing mux timestamps, not the arrival
        # of another progress message. Also check the owning session
        # when the demuxer already buffered several HLS segments.
        try:
            async with asyncio.timeout(1):
                line = await process.stdout.readline()
        except TimeoutError:
            line = None
        if line == b"":
            break
        if line is not None and line.startswith(b"out_time_us="):
            value = line.partition(b"=")[2].strip()
            if value.isdigit() and int(value) > out_us:
                last = time.monotonic()
                out_us = int(value)
        if line is None or (line and line.startswith(b"progress=")):
            if time.monotonic() - last > 12:
                raise TimeoutError("The relay has stopped advancing")
            session, _ = await asyncio.to_thread(current, port, channel)
            if session != base:
                raise RuntimeError("The studio changed publishers")
    async with asyncio.timeout(5):
        await process.wait()
    return out_us


async def receive(process: asyncio.subprocess.Process, feed: Input, base: str, name: str, seconds: int) -> bytes:
    """Either end can fail while its peer is waiting for the next fragment."""
    assert process.stdin is not None and process.stdout is not None
    sink = process.stdin
    writer = asyncio.create_task(feed.send(base, name, sink, seconds))
    reader = asyncio.create_task(process.stdout.read())
    exited = asyncio.create_task(process.wait())
    try:
        done, _ = await asyncio.wait((writer, exited), return_when=asyncio.FIRST_COMPLETED)
        if writer in done:
            # FFmpeg can close the input once -t is satisfied. An HTTP
            # error is a separate capture error, never an early pipe close.
            with suppress(BrokenPipeError, ConnectionResetError):
                await writer
        sink.close()
        await exited
        return await reader
    finally:
        writer.cancel()
        reader.cancel()
        exited.cancel()
        sink.close()
        await asyncio.gather(writer, reader, exited, return_exceptions=True)


async def record(base: str, name: str, file: Path, seconds: int, feed: Input | None) -> tuple[float, str]:
    started = time.monotonic()
    if feed is not None:
        options = ["-protocol_whitelist", "pipe", "-f", "mov"]
        url = "pipe:0"
    else:
        options = ["-protocol_whitelist", "http,tcp", "-f", "hls", "-live_start_index", "0"]
        url = base + name + ".m3u8"
    # Limit the input by duration. Preserve the first audio PTS for the
    # framehash output only. The player's copy must still start at zero.
    process = await asyncio.create_subprocess_exec(
        "ffmpeg", "-nostdin", "-loglevel", "error", "-xerror", "-n", "-copyts",
        *options, "-t", str(seconds), "-i", url, "-map", "0", "-c", "copy",
        "-avoid_negative_ts", "make_zero", "-movflags", "+faststart", str(file),
        "-map", "0:a:0", "-c:a", "copy", "-frames:a", "1", "-f", "framehash", "-hash", "sha256", "pipe:1",
        stdin=asyncio.subprocess.PIPE if feed else None, stdout=asyncio.subprocess.PIPE,
    )
    try:
        # A missing segment must not leave a recorder blocked indefinitely.
        async with asyncio.timeout(seconds + 30):
            if feed is None:
                first, _ = await process.communicate()
            else:
                first = await receive(process, feed, base, name, seconds)
            if process.returncode:
                raise RuntimeError(f"Could not record {name}")
    except TimeoutError as exc:
        raise TimeoutError(f"Timed out recording {name}") from exc
    finally:
        await stop(process)
    return round(time.monotonic() - started, 3), first.decode("ascii", errors="replace")


# The CLI and detectors use the same minimum durations.
WINDOW = {"silence": .5, "black": 1., "freeze": 2.}


def picture_filters(fps: int) -> str:
    # A freeze ending at EOF has no following picture. Let the detector
    # mark it on the last matching frame. The half-frame margin keeps the
    # threshold between two ticks after FFmpeg converts it to microseconds.
    frames = int(WINDOW["freeze"] * fps)
    return ",".join((
        "metadata=mode=delete",
        f"blackdetect=d={WINDOW['black']}:pic_th=0.98:pix_th=0.1",
        f"freezedetect=n=-60dB:d={(frames - 1.5) / fps:.9f}",
        "metadata=mode=print",
    ))


def intervals(log: str, tracks: dict) -> dict[str, list[list[float]]]:
    # Silence markers use the sound clock, including a final marker at EOF.
    quiet: list[list[float]] = []
    windows = {"silence": quiet}
    start = None
    for edge, value in re.findall(r"\bsilence_(start|end):\s*([-+.0-9eE]+)", log):
        timestamp = max(0.0, float(value))
        if edge == "start":
            start = timestamp
        elif start is not None:
            quiet.append([start, timestamp])
            start = None
    if start is not None:
        sound = tracks["audio"]
        quiet.append([start, float(sound["duration"]) + float(sound["start_time"])])
    if "video" not in tracks:
        return windows

    # The constant-rate station input has one decoded picture per frame.
    # Use the frame bearing the metadata, not FFmpeg's rounded timestamps
    # or the blackdetect EOF message (which omits the final picture).
    track = tracks["video"]
    fps = Fraction(track["avg_frame_rate"])
    origin = Fraction(track["start_time"])
    total = int(track["nb_read_frames"])
    windows.update(black=[], freeze=[])
    open_at: dict[str, int] = {}

    def close(kind: str, end: int) -> None:
        begin = open_at.pop(kind)
        if end - begin >= WINDOW[kind] * fps:
            windows[kind].append([float(origin + i / fps) for i in (begin, end)])

    frame = -1
    markers = re.finditer(r"\bframe:\s*(\d+)\s+pts:|\blavfi\.(?:freezedetect\.)?(black|freeze)_(start|end)=", log)
    for marker in markers:
        number, kind, edge = marker.groups()
        if number is not None:
            frame = int(number)
            continue
        if not 0 <= frame < total:
            raise ValueError("Missing video frame for detector event")
        if edge == "start":
            # Black begins immediately. The freeze marker is emitted after
            # comparing the other pictures against the reference picture.
            delay = int(WINDOW["freeze"] * fps) - 1 if kind == "freeze" else 0
            if frame < delay or kind in open_at:
                raise ValueError("Invalid start of a video interval")
            open_at[kind] = frame - delay
        elif kind in open_at:
            close(kind, frame)
    for kind in list(open_at):
        close(kind, total)
    return windows


# Measurements can overlap live HLS production on the same host.
# Keep remux and relay time-sensitive, give offline decoders lower priority.
_ANALYSIS = ("nice", "-n", "10") if shutil.which("nice") else ()


# Offline analysis opens only the fixed local MP4 files. Do not auto-detect
# another demuxer or follow playlist URLs in a supplied recording.
_LOCAL_MP4 = ("-protocol_whitelist", "file", "-f", "mov")


def probe(file: Path, *options: str) -> list[dict]:
    return json.loads(subprocess.check_output([
        *_ANALYSIS, "ffprobe", "-loglevel", "error", "-threads", "1", *options, "-show_entries",
        ("stream=codec_type,codec_name,width,height,sample_rate,channels,time_base,start_time,duration,"
         "avg_frame_rate,nb_read_frames"),
        "-of", "json", *_LOCAL_MP4, str(file),
    ]))["streams"]


def measure(file: Path, seconds: int, source: dict, *, video: bool, channel_meter: bool = False) -> dict:
    streams = probe(file) if video else probe(file, "-count_frames")
    expected = {"audio": "aac", **({"video": "h264"} if video else {})}
    tracks = {row["codec_type"]: row for row in streams}
    if len(streams) != len(expected) or {k: row["codec_name"] for k, row in tracks.items()} != expected:
        raise ValueError(f"Unexpected tracks in {file.name}")
    if video:
        # Decode AAC for its packet count. Count pictures during the visual
        # pass below instead of decoding the full HD stream twice.
        sound, = probe(file, "-select_streams", "a:0", "-count_frames")
        tracks["audio"].update(sound)
    # Decode once for both the meter and the audio comparison. Hash a
    # separate, unfiltered output. Loudness processing changes the samples.
    visual = ["-map", "0:v:0", "-vf", picture_filters(source["fps"]), "-fps_mode:v", "passthrough"] if video else []
    command = [*_ANALYSIS, "ffmpeg", "-nostdin", "-nostats", "-xerror"]
    outputs = [
        "-threads", "1", "-filter_threads", "1", *_LOCAL_MP4, "-i", str(file), *visual,
        "-map", "0:a:0", "-af", f"silencedetect=n=-60dB:d={WINDOW['silence']},loudnorm=print_format=json",
        "-f", "null", "-",
        "-map", "0:a:0", "-c:a", "pcm_s16le", "-threads:a", "1",
    ]
    levels = None
    if channel_meter:
        from lib.radio_channel_levels import meter

        levels, progress, diagnostics = meter(command, outputs, tracks["audio"]["channels"])
        pcm_digest = levels.pop("pcm_s16le_sha256")
    else:
        measured = subprocess.run([
            *command, "-progress", "pipe:1", *outputs, "-f", "hash", "-hash", "sha256", "pipe:1",
        ], check=True, capture_output=True, text=True)
        progress, diagnostics = measured.stdout, measured.stderr
        digests = re.findall(r"^SHA256=([0-9a-f]{64})$", progress, re.MULTILINE)
        if len(digests) != 1:
            raise ValueError(f"Missing decoded audio digest in {file.name}")
        pcm_digest = digests[0]
    if "progress=end" not in progress.splitlines():
        raise ValueError(f"Missing final decoded audio measurement in {file.name}")
    if video:
        counts = re.findall(r"^frame=[ \t]*(\d+)$", progress, re.MULTILINE)
        if not counts:
            raise ValueError("Missing final decoded video count")
        picture = tracks["video"]
        picture["nb_read_frames"] = counts[-1]
        if ((picture["width"], picture["height"]) != (source["width"], source["height"])
                or Fraction(picture["avg_frame_rate"]) != source["fps"]
                or int(picture["nb_read_frames"]) != seconds * source["fps"]
                or float(picture["duration"]) < seconds - 1 / source["fps"]):
            raise ValueError(f"Unexpected or incomplete video in {file.name}")
    audio = tracks["audio"]
    # The last AAC block may straddle the requested stop time.
    if (int(audio["sample_rate"]) != 48000 or audio["channels"] != source["channels"]
            or not str(audio.get("nb_read_frames", "")).isdigit()
            or abs(int(audio["nb_read_frames"]) * 1024 - seconds * 48000) > 1024
            or float(audio["duration"]) < seconds - 1024 / 48000):
        raise ValueError(f"Unexpected or incomplete audio in {file.name}")
    stats, _ = json.JSONDecoder().raw_decode(diagnostics[diagnostics.rindex("{"):])
    result = {"bytes": file.stat().st_size, "streams": streams, "intervals_s": intervals(diagnostics, tracks),
              "pcm_s16le_sha256": pcm_digest}
    if levels is not None:
        if abs(levels["frames"] - seconds * 48000) > 1024:
            raise ValueError(f"Incomplete decoded samples in {file.name}")
        result["channel_levels"] = levels
    result["sha256"] = digest(file)
    for field, unit in (("input_i", "integrated_lufs"), ("input_tp", "true_peak_dbtp")):
        value = float(stats[field])
        result[unit] = value if math.isfinite(value) else None
    if video:
        picture = tracks["video"]
        start = float(picture["start_time"]) - float(audio["start_time"])
        result["video_minus_audio_ms"] = {
            "start": round(start * 1000, 3),
            "end": round((start + float(picture["duration"]) - float(audio["duration"])) * 1000, 3),
        }
    return result


def first_audio(log: str) -> tuple[int, str, str]:
    """Read the PTS, payload and decoder configuration of the first source packet."""
    lines = log.splitlines()
    if "#tb 0: 1/48000" not in lines or "#codec_id 0: aac" not in lines:
        raise ValueError("Missing source AAC timestamps")
    config, = (row.split(",")[-1].strip() for row in lines if row.startswith("#extradata 0,"))
    first, = (row for row in lines if row and not row.startswith("#"))
    _, _, pts, _, _, digest = (item.strip() for item in first.split(","))
    if not all(re.fullmatch("[0-9a-f]{64}", value) for value in (digest, config)):
        raise ValueError("Missing source AAC hashes")
    return int(pts), digest, config


def overlap_hash(
    file: Path, audio: dict, first_hash: str, *, skip: int, length: int,
) -> str:
    """Hash a fixed number of consecutive AAC packet hashes in order, with bounded memory."""
    if audio["time_base"] != "1/48000":
        raise ValueError("Unexpected AAC time base")
    digest = hashlib.sha256()
    count = start = 0
    with subprocess.Popen([
        *_ANALYSIS, "ffprobe", "-v", "error", "-select_streams", "a:0", "-show_data_hash", "sha256",
        "-show_entries", "packet=pts,data_hash", "-of", "compact=p=0:nk=1", *_LOCAL_MP4, str(file),
    ], stdout=subprocess.PIPE, text=True) as reader:
        assert reader.stdout is not None
        for line in reader.stdout:
            pts, packet = line.strip().split("|SHA256:")
            if not re.fullmatch("[0-9a-f]{64}", packet):
                raise ValueError("Invalid AAC packet hash")
            if count == 0:
                start = int(pts)
                if first_hash != packet:
                    raise ValueError("First AAC packet differs from the source")
            if int(pts) != start + count * 1024:
                raise ValueError("Discontinuous AAC timestamps")
            if skip <= count < skip + length:
                digest.update(bytes.fromhex(packet))
            count += 1
        if reader.wait() or count != int(audio["nb_read_frames"]) or count < skip + length:
            raise ValueError("Incomplete AAC packet measurement")
    return digest.hexdigest()


def source_clock(origins: dict[str, str]) -> tuple[dict, dict[str, str]]:
    """Check the original starts while there is still time to record again."""
    try:
        first = {key: first_audio(log) for key, log in origins.items()}
    except ValueError as exc:
        return {"error": str(exc)}, {}
    starts = {key: row[0] for key, row in first.items()}
    offset = starts["tv"] - starts["radio"]
    timing: dict = {"start_samples": starts, "tv_minus_radio_samples": offset}
    # A rolling playlist may have an additional leading audio block.
    # Never search for a better offset in the recorded content.
    if offset not in (0, 1024):
        timing["error"] = "The HLS windows are out of step. Retry the recording in a new directory."
    elif offset and first["tv"][2] != first["radio"][2]:
        timing["error"] = "Different AAC decoder configurations"
    return timing, {key: row[1] for key, row in first.items()}


def compare_audio(paths: dict[str, Path], report: dict, origins: dict[str, str]) -> dict:
    pcm_equal = report["tv"]["pcm_s16le_sha256"] == report["radio"]["pcm_s16le_sha256"]
    timing, first = source_clock(origins)
    result: dict = {"match": False, "method": "pcm", "pcm_equal": pcm_equal, **timing}
    if "error" in timing:
        return {**result, "method": "unverified"}
    try:
        if timing["tv_minus_radio_samples"] == 0:
            result["match"] = pcm_equal
            return result
        audio = {key: next(s for s in report[key]["streams"] if s["codec_type"] == "audio") for key in paths}
        common = int(audio["radio"]["nb_read_frames"]) - 1
        tail = int(audio["tv"]["nb_read_frames"]) - common
        if common <= 0 or tail not in (0, 1):
            raise ValueError("Unexpected number of unpaired AAC blocks")
        result.update(method="aac_overlap", common_packets=common, radio_prefix_packets=1, tv_tail_packets=tail)
        hashes = {key: overlap_hash(path, audio[key], first[key], skip=int(key == "radio"), length=common)
                  for key, path in paths.items()}
        result.update(packet_sequence_sha256=hashes, match=hashes["tv"] == hashes["radio"])
    except (OSError, ValueError) as exc:
        result.update(method="unverified", error=str(exc))
    return result


_RECORDINGS = {"tv": "tv.mp4", "radio": "radio.m4a"}
_RECEIPT = "capture.json"
_COUNTERS = ("frames", "held_frames", "slate_frames", "silent_blocks")


def digest(file: Path) -> str:
    if file.is_symlink() or not file.is_file():
        raise ValueError(f"Expected a regular file for {file.name}")
    with file.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def receipt_hash(recording: dict) -> str:
    data = json.dumps(recording, sort_keys=True, separators=(",", ":"), allow_nan=False)
    return hashlib.sha256(data.encode()).hexdigest()


def publish(directory: Path, files: dict[str, str]) -> None:
    # Publish complete files without replacing an earlier report or following
    # a link at the destination.
    with TemporaryDirectory(dir=directory) as tmp:
        for name, content in files.items():
            (Path(tmp) / name).write_text(content, encoding="utf-8")
        for name in files:
            os.link(Path(tmp) / name, directory / name)


async def follow_inputs(port: int, channel: str, base: str, journal: Journal) -> None:
    # Sample at the station's two-second HLS cadence. A missed status
    # fetch can be recovered from the next rolling window.
    while journal.valid:
        await asyncio.sleep(2)
        try:
            session, output = await asyncio.to_thread(current, port, channel)
        except (OSError, HTTPException, ValueError, AttributeError, TypeError, KeyError):
            continue
        if session != base:
            journal.publisher_changed = True
            return
        journal.observe(output)


def final_status(port: int, channel: str, base: str, before: dict, journal: Journal) -> dict:
    # The station may already be offline when both transfers return.
    # Keep the two files measurable, but never join counters across publishers.
    result: dict = {"publisher_check": "unavailable", "output_frames": [before["frames"], None],
                    "while_recording": None}
    if journal.publisher_changed:
        return {**result, "publisher_check": "changed"}
    try:
        session, after = current(port, channel)
        if session != base:
            return {**result, "publisher_check": "changed"}
        if any(type(after[k]) is not int or after[k] < before[k] for k in _COUNTERS):
            return result
    except (OSError, ValueError, HTTPException, KeyError, TypeError, AttributeError):
        return result
    result = {"publisher_check": "confirmed", "output_frames": [before["frames"], after["frames"]],
              "while_recording": {key: after[key] - before[key] for key in _COUNTERS}}
    if after.get("fps") == before["fps"] and (log := journal.finish(after)) is not None:
        result["input_silence"] = log
    return result


async def capture(port: int, channel: str, seconds: int, directory: Path) -> dict:
    from lib.radio_input_silence import Journal
    from lib.radio_recording_window import pair

    if seconds < 1:
        raise ValueError("Choose a positive recording duration")
    base, before = current(port, channel)
    directory.mkdir(mode=0o700, parents=True, exist_ok=False)
    paths = {k: directory / filename for k, filename in _RECORDINGS.items()}
    start = datetime.now(UTC)
    journal = Journal()
    journal.observe(before)
    feeds = await pair(base)
    try:
        async with asyncio.TaskGroup() as group:
            jobs = {k: group.create_task(record(base, k, path, seconds, feeds[k])) for k, path in paths.items()}
            if journal.valid:
                observer = group.create_task(follow_inputs(port, channel, base, journal))
                await asyncio.wait(jobs.values())
                observer.cancel()
    except* (RuntimeError, OSError) as failures:
        # Report failed renditions together. A cancelled peer is not
        # another failed capture and partial files are never measured.
        raise RuntimeError(". ".join(dict.fromkeys(map(str, failures.exceptions)))) from None
    final = final_status(port, channel, base, before, journal)
    # Preserve the source clock before any potentially lengthy analysis.
    # Never store the studio URLs, port, output grants or publisher token.
    recording = {
        "version": 1,
        "profile": {key: before[key] for key in ("width", "height", "fps", "channels")},
        "files": {
            k: {"sha256": digest(path), "first_aac": jobs[k].result()[1]} for k, path in paths.items()
        },
        "observed": {
            "started": start.isoformat(), "channel": channel, "seconds_requested": seconds,
            **({"first_segment": first.start} if (first := feeds["tv"]) else {}),
            # Wall observations can start later than the first live segment in the files.
            **final,
            "capture_seconds": {name: job.result()[0] for name, job in jobs.items()},
        },
    }
    receipt = {"recording": recording, "sha256": receipt_hash(recording)}
    publish(directory, {_RECEIPT: json.dumps(receipt, indent=2, allow_nan=False) + "\n"})
    return receipt


def read_capture(directory: Path) -> dict:
    file = directory / _RECEIPT
    if file.is_symlink() or not file.is_file():
        raise ValueError("Missing capture.json from a completed recording")
    try:
        receipt = json.loads(file.read_text(encoding="utf-8"))
        rec = receipt["recording"]
        if type(rec["version"]) is not int or rec["version"] != 1 or receipt["sha256"] != receipt_hash(rec):
            raise ValueError("Unknown or changed recording")
        meta, profile = rec["observed"], rec["profile"]
        datetime.fromisoformat(meta["started"])
        if not channel_id(meta["channel"]) or set(rec["files"]) != set(_RECORDINGS):
            raise ValueError("Unexpected channel or recordings")
        sizes = [meta["seconds_requested"], *(profile[k] for k in ("width", "height", "fps", "channels"))]
        if any(type(v) is not int or v <= 0 for v in sizes):
            raise ValueError("Invalid recording dimensions")
        start, end = meta["output_frames"]
        counts = meta["while_recording"]
        if type(start) is not int or start < 0:
            raise ValueError("Invalid initial frame count")
        if meta["publisher_check"] == "confirmed":
            values = [end, *(counts[key] for key in _COUNTERS)]
            if any(type(v) is not int or v < 0 for v in values) or end - start != counts["frames"]:
                raise ValueError("Inconsistent station counters")
        elif meta["publisher_check"] not in ("changed", "unavailable") or end is not None or counts is not None:
            raise ValueError("Cannot attribute the final counters to this publisher")
        if "first_segment" in meta and (type(meta["first_segment"]) is not int or meta["first_segment"] < 0):
            raise ValueError("Invalid start segment")
        if "input_silence" in meta:
            from lib.radio_input_silence import validate

            if end is None:
                raise ValueError("Unknown input publisher")
            validate(meta["input_silence"], end)
        for key in _RECORDINGS:
            elapsed = meta["capture_seconds"][key]
            if type(elapsed) not in (float, int) or not math.isfinite(elapsed) or elapsed < 0:
                raise ValueError("Invalid capture duration")
            if not isinstance(rec["files"][key]["first_aac"], str):
                raise TypeError("Missing source packet information")
    except (KeyError, ValueError, TypeError, OverflowError, RecursionError) as exc:
        raise ValueError("Invalid or changed capture.json") from exc
    for key, name in _RECORDINGS.items():
        if digest(directory / name) != rec["files"][key]["sha256"]:
            raise ValueError(f"Recording has changed: {name}")
    return receipt


def require_publisher(status: str) -> None:
    if status != "confirmed":
        raise RuntimeError(f"Publisher {status} at the final status check. Kept files for inspection only.")


def describe(receipt: dict) -> None:
    record = receipt["recording"]
    clock, _ = source_clock({k: value["first_aac"] for k, value in record["files"].items()})
    check = record["observed"]["publisher_check"]
    print(json.dumps({"status": "captured", "capture_sha256": receipt["sha256"], "analyzed": False,
                      "publisher_check": check, "source_clock": clock}))
    require_publisher(check)
    if "error" in clock:
        raise RuntimeError(clock["error"])


def analyze(directory: Path, receipt: dict | None = None, *, limits: Limits | None = None) -> None:
    # A killed analyst must not leave a lock file or make another analyst
    # decode the same inputs just to find that the result already exists.
    folder = os.open(directory, os.O_DIRECTORY | os.O_RDONLY | os.O_NOFOLLOW)
    try:
        try:
            fcntl.flock(folder, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as exc:
            raise ValueError("An analysis is already running for this recording") from exc
        for name in ("measurement.json", "index.html"):
            if os.path.lexists(directory / name):
                raise ValueError(f"Already contains {name}. Copy capture.json and both recordings to a new folder.")
        evaluate(directory, receipt or read_capture(directory), offline=receipt is None, limits=limits)
    finally:
        os.close(folder)


def align_inputs(paths: dict[str, Path], report: dict, recording: dict) -> None:
    """Only annotate quiet when the sender and the entire audio timeline are verified."""
    if not report["capture_verified"] or "input_silence" not in report:
        return
    from lib.radio_input_silence import intersections

    result = {}
    check = report["audio_comparison"]
    try:
        for key, path in paths.items():
            info = report[key]
            audio = next(s for s in info["streams"] if s["codec_type"] == "audio")
            quiet = info["intervals_s"]["silence"]
            # The AAC-overlap comparison already walked every packet.
            # A matching PCM digest alone cannot locate a quiet interval.
            if quiet and check["method"] == "pcm":
                _, first, _ = first_audio(recording["files"][key]["first_aac"])
                overlap_hash(path, audio, first, skip=0, length=int(audio["nb_read_frames"]))
            result[key] = intersections(report["input_silence"], recording["profile"]["fps"],
                                        check["start_samples"][key], float(audio["start_time"]), quiet)
    except (OSError, ValueError):
        # The two-file comparison is independent of input timing.
        return
    report["input_overlaps"] = result


def evaluate(directory: Path, receipt: dict, *, offline: bool, limits: Limits | None = None) -> None:
    measured_at = time.monotonic()
    recording = receipt["recording"]
    observations, files = recording["observed"], recording["files"]
    paths = {k: directory / filename for k, filename in _RECORDINGS.items()}
    report: dict = {
        **observations, "capture_sha256": receipt["sha256"], "offline_analysis": offline,
        "analysis_started": datetime.now(UTC).isoformat(),
    }

    def versions() -> list[tuple[int, int, int, int]]:
        stats = [path.lstat() for path in (*paths.values(), directory / _RECEIPT)]
        return [(s.st_ino, s.st_size, s.st_mtime_ns, s.st_ctime_ns) for s in stats]

    initial = versions()
    for key, path in paths.items():
        report[key] = measure(path, observations["seconds_requested"], recording["profile"], video=key == "tv",
                              channel_meter=limits is not None and limits.channel_meter)
        if report[key]["sha256"] != files[key]["sha256"]:
            raise ValueError(f"Recording changed during analysis: {path.name}")
    comparison = compare_audio(paths, report, {k: files[k]["first_aac"] for k in paths})
    report["audio_comparison"] = comparison
    report["audio_match"] = comparison["match"]
    report["capture_verified"] = report["publisher_check"] == "confirmed" and comparison["match"]
    align_inputs(paths, report, recording)
    if initial != versions():
        raise ValueError("The recording or its receipt changed during analysis")
    if limits is not None:
        from lib.radio_programme_limits import check

        report["programme_check"] = check(limits, report)
    report["measurement_seconds"] = round(time.monotonic() - measured_at, 3)
    summary = json.dumps(report, indent=2, allow_nan=False)
    page = Path(__file__).with_suffix(".html").read_text(encoding="utf-8")
    page = page.replace("/*MEASUREMENT*/", summary.replace("<", "\\u003c"))
    publish(directory, {"index.html": page, "measurement.json": summary + "\n"})
    print(summary)
    require_publisher(report["publisher_check"])
    if not report["audio_match"]:
        raise RuntimeError(comparison.get("error", "TV and radio audio differs. Check both recordings."))
    if limits is not None and not report["programme_check"]["within_limits"]:
        raise RuntimeError("Programme outside the requested limits or measurement unavailable. See measurement.json.")


if __name__ == "__main__":
    from lib.radio_programme_limits import add_options, requested

    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--port", type=int, help="The station's private loopback port")
    cli.add_argument("--channel")
    cli.add_argument("--seconds", type=int, help="Recording duration or optional relay duration")
    cli.add_argument("--save-reference", type=Path, help="New private folder for a timed relay's reference MP4")
    mode = cli.add_mutually_exclusive_group(required=True)
    mode.add_argument("--out", type=Path, help="Record and check both outputs in a new directory")
    mode.add_argument("--capture-only", type=Path, help="Save both files and capture.json without running analysis")
    mode.add_argument("--analyze", type=Path, help="Check an existing capture directory without the station")
    mode.add_argument("--srt-port", type=int, help="Local SRT listener for MPEG-TS video and audio")
    mode.add_argument("--rtmp-port", type=int, help="Local RTMP server accepting /live/<channel>")
    add_options(cli, WINDOW)
    args = cli.parse_args()
    try:
        selected = requested(args, WINDOW)
    except ValueError as exc:
        cli.error(str(exc))
    if args.analyze:
        if any(v is not None for v in (args.port, args.channel, args.seconds)):
            cli.error("--analyze cannot use a station connection or --seconds")
    elif args.port is None or args.channel is None:
        cli.error("Recording and relay modes require --port and --channel")
    if args.seconds is not None and args.seconds <= 0:
        cli.error("--seconds must be positive")
    if args.save_reference and (not args.seconds or (args.srt_port is None and args.rtmp_port is None)):
        cli.error("--save-reference requires --seconds and an SRT or RTMP receiver")
    os.umask(0o077)
    try:
        if args.analyze:
            analyze(args.analyze, limits=selected)
        elif args.out or args.capture_only:
            if args.seconds is None:
                cli.error("Recording requires --seconds")
            receipt = asyncio.run(capture(args.port, args.channel, args.seconds, args.out or args.capture_only))
            if args.out:
                analyze(args.out, receipt, limits=selected)
            else:
                describe(receipt)
        else:
            kind, receiver = ("srt", args.srt_port) if args.srt_port is not None else ("rtmp", args.rtmp_port)
            asyncio.run(relay(args.port, args.channel, args.seconds, kind, receiver, args.save_reference))
    except (OSError, ValueError, RuntimeError, HTTPException, subprocess.SubprocessError) as exc:
        relay_mode = args.srt_port is not None or args.rtmp_port is not None
        action = "Radio output stopped" if relay_mode else "Recording check failed"
        cli.exit(1, f"{action}. {exc}\n")
