"""Make a private, captioned viewing copy from a verified MASC radio aircheck."""

from __future__ import annotations

import argparse
import hashlib
import html
import json
import os
import re
import shutil
import subprocess
from fractions import Fraction
from pathlib import Path
from tempfile import TemporaryDirectory
from typing import NamedTuple


class Cue(NamedTuple):
    begin: int
    end: int
    text: str


def timestamp(stamp: str) -> int:
    found = re.fullmatch(r"(?:([0-9]{2,}):)?([0-5][0-9]):([0-5][0-9])\.([0-9]{3})", stamp)
    if not found:
        raise ValueError(f"Invalid WebVTT timestamp {stamp[:32]!r}")
    hours, minutes, seconds, ms = map(int, found.groups("0"))
    return ((hours * 60 + minutes) * 60 + seconds) * 1000 + ms


def clock(ms: int) -> str:
    return f"{ms // 3600000:02}:{ms // 60000 % 60:02}:{ms // 1000 % 60:02}.{ms % 1000:03}"


def parse(source: str) -> list[Cue]:
    """Plain WebVTT only. Never drop an unsupported cue or flatten overlapping dialogue."""
    blocks = re.split(r"\n{2,}", source.replace("\r\n", "\n").replace("\r", "\n").rstrip("\n"))
    if len(blocks) < 2 or blocks[0] != "WEBVTT":
        raise ValueError("Expected WEBVTT, a blank line and at least one cue")
    cues: list[Cue] = []
    for index, block in enumerate(blocks[1:], 1):
        lines = block.split("\n")
        if lines[0].isascii() and lines[0].isdigit():
            lines.pop(0)
        at = lines.pop(0) if lines else ""
        times = re.split(r"[ \t]+-->[ \t]+", at)
        text = "\n".join(lines)
        if (len(times) != 2 or not text.strip() or any(not line.strip() for line in lines)
                or re.search(r"[\x00-\x08\x0b-\x1f<>]|&(?!(?:amp|lt|gt);)", text)):
            raise ValueError(f"Expected plain text and a timing line without settings in cue {index}")
        begin, end = map(timestamp, times)
        if end <= begin or (cues and begin < cues[-1].end):
            raise ValueError(f"Empty, overlapping or out-of-order cue {index}")
        cues.append(Cue(begin, end, html.unescape(text)))
    return cues


def vtt(cues: list[Cue]) -> str:
    return "WEBVTT\n\n" + "".join(
        f"{clock(c.begin)} --> {clock(c.end)}\n{html.escape(c.text, quote=False)}\n\n" for c in cues)


def align(measurement: dict, cues: list[Cue]) -> tuple[int, list[Cue]]:
    check = measurement["audio_comparison"]
    if (measurement["capture_verified"] is not True or measurement["publisher_check"] != "confirmed"
            or check["match"] is not True or measurement["audio_match"] is not True):
        raise ValueError("An aircheck with confirmed publisher and matching audio is required")
    if "programme_check" in measurement and type(measurement["programme_check"].get("within_limits")) is not bool:
        raise ValueError("Missing programme check result")
    streams = [[s for s in measurement[k]["streams"] if s["codec_type"] == "audio"] for k in ("tv", "radio")]
    [tv], [radio] = streams
    if any(track["sample_rate"] != "48000" for track in (tv, radio)):
        raise ValueError("Expected 48 kHz radio recordings")
    advance = check["tv_minus_radio_samples"]
    if (check["method"], advance) not in (("pcm", 0), ("aac_overlap", 1024)):
        raise ValueError("Unknown aircheck alignment")
    # Both cues must lie inside the shared sound. Never assume that
    # the first picture, the first AAC packet and 00:00 coincide.
    start = Fraction(tv["start_time"])
    other = Fraction(radio["start_time"]) + Fraction(advance, 48000)
    extent = min(Fraction(tv["duration"]), Fraction(radio["duration"]) - Fraction(advance, 48000))
    if advance:
        extent = min(extent, Fraction(check["common_packets"] * 1024, 48000))
    shift = round((other - start) * 1000)
    for cue in cues:
        if (cue.begin < round(start * 1000) or cue.end > round((start + extent) * 1000)
                or cue.begin + shift < 0 or cue.end + shift > round((other + extent) * 1000)):
            raise ValueError(f"Cue {clock(cue.begin)} is outside the common audio interval")
    return shift, [Cue(c.begin + shift, c.end + shift, c.text) for c in cues]


def regular(file: Path) -> Path:
    if file.is_symlink() or not file.is_file():
        raise ValueError(f"Expected a regular file for {file.name}")
    return file


def digest(file: Path) -> str:
    with regular(file).open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


# Force local MP4 input. A file labelled tv.mp4 is never a playlist.
LOCAL = ("-protocol_whitelist", "file", "-f", "mov")
FFMPEG = ("ffmpeg", "-nostdin", "-v", "error", "-xerror", "-threads", "1")


def packets(file: Path, track: str) -> dict:
    """Hash presentation times and packet payloads in order, independently for each track."""
    chain = hashlib.sha256()
    count = 0
    with subprocess.Popen([
        "ffprobe", "-v", "error", "-threads", "1", "-select_streams", track, "-show_data_hash", "sha256",
        "-show_entries", "packet=pts_time,data_hash", "-of", "compact=p=0:nk=1", *LOCAL, str(file),
    ], stdout=subprocess.PIPE) as reader:
        assert reader.stdout
        for line in reader.stdout:
            if not re.fullmatch(rb"-?[0-9]+\.[0-9]+\|SHA256:[0-9a-f]{64}\r?\n", line):
                raise ValueError(f"Cannot verify {track} timestamps and packet hashes")
            chain.update(line)
            count += 1
        if reader.wait() or not count:
            raise ValueError(f"Missing {track} packets in {file.name}")
    return {"count": count, "timestamped_sha256": chain.hexdigest()}


def attach(source: Path, movie: Path, cues: list[Cue], language: str) -> dict:
    subprocess.run([
        *FFMPEG, "-copyts", *LOCAL, "-i", str(source), "-protocol_whitelist", "pipe", "-f", "webvtt",
        "-i", "pipe:0", "-map", "0:v:0", "-map", "0:a:0", "-map", "1:s:0", "-map_metadata", "-1",
        "-map_chapters", "-1", "-c", "copy", "-c:s", "mov_text", "-metadata:s:s:0", f"language={language}",
        "-disposition:s:0", "default", "-movflags", "+faststart", "-n", str(movie),
    ], input=vtt(cues).encode(), check=True)
    readback = subprocess.check_output([
        *FFMPEG, *LOCAL, "-i", str(movie), "-map", "0:s:0", "-f", "webvtt", "pipe:1",
    ]).decode("utf-8-sig")
    if parse(readback) != cues:
        raise ValueError("Subtitle text or timings changed on readback")
    streams = {}
    for kind in ("v:0", "a:0"):
        values = packets(movie, kind)
        if values != packets(source, kind):
            raise ValueError(f"{kind} packets or timestamps changed")
        streams[kind] = values
    return streams


def prepare(directory: Path, subtitles: Path, folder: Path, title: str, language: str) -> dict:
    raw = regular(directory / "measurement.json").read_bytes()
    report = json.loads(raw)
    original = regular(subtitles).read_bytes()
    cues = parse(original.decode("utf-8-sig"))
    shift, radio = align(report, cues)
    tv_source = directory / "tv.mp4"
    if digest(tv_source) != report["tv"]["sha256"]:
        raise ValueError("TV recording differs from the aircheck")
    shutil.copyfile(regular(directory / "radio.m4a"), folder / "radio.m4a")
    if digest(folder / "radio.m4a") != report["radio"]["sha256"]:
        raise ValueError("Radio recording differs from the aircheck")
    streams = attach(tv_source, folder / "tv.mp4", cues, language)
    if digest(tv_source) != report["tv"]["sha256"]:
        raise ValueError("TV recording changed during export")

    (folder / "tv.vtt").write_text(vtt(cues), encoding="utf-8")
    (folder / "radio.vtt").write_text(vtt(radio), encoding="utf-8")
    files = {f.name: digest(f) for f in folder.iterdir()}
    result = {
        "title": title, "language": language, "radio_offset_ms": shift, "cues": [c._asdict() for c in cues],
        "sources_sha256": {"measurement": hashlib.sha256(raw).hexdigest(), "tv": report["tv"]["sha256"],
                           "radio": report["radio"]["sha256"], "captions": hashlib.sha256(original).hexdigest()},
        "files_sha256": files, "matched_packets": streams,
        "within_limits": report.get("programme_check", {}).get("within_limits"),
    }
    data = json.dumps(result, ensure_ascii=False, allow_nan=False, indent=2)
    template = Path(__file__).with_suffix(".html").read_text(encoding="utf-8")
    (folder / "captions.json").write_text(data + "\n", encoding="utf-8")
    (folder / "index.html").write_text(template.replace("/*CAPTIONS*/", data.replace("<", "\\u003c")),
                                       encoding="utf-8")
    return result


def export(args: argparse.Namespace) -> None:
    if not re.fullmatch("[a-z]{3}", args.language):
        raise ValueError("Expected a three-letter MP4 language code")
    if os.path.lexists(args.out):
        raise ValueError("Choose a new output directory")
    with TemporaryDirectory(dir=args.out.parent) as tmp:
        stage = Path(tmp).resolve()
        result = prepare(args.recording.resolve(), args.captions, stage, args.title, args.language)
        # Exclusively claim the requested directory after all media checks.
        # Never replace an earlier export. Make the player available last.
        args.out.mkdir(mode=0o700)
        for name in (*result["files_sha256"], "captions.json", "index.html"):
            (stage / name).rename(args.out / name)
        print(json.dumps({"captions": len(result["cues"]), "matched_packets": result["matched_packets"],
                          "radio_offset_ms": result["radio_offset_ms"], "within_limits": result["within_limits"]}))


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--recording", type=Path, required=True, help="Completed aircheck with measurement.json")
    cli.add_argument("--captions", type=Path, required=True, help="Plain UTF-8 WebVTT timed against tv.mp4")
    cli.add_argument("--title", default="MASC Radio", help="Public title for the viewing copy")
    cli.add_argument("--language", default="kor", help="Three-letter MP4 language code (default kor)")
    cli.add_argument("--out", type=Path, required=True, help="New directory for the viewing copy")
    os.umask(0o077)
    try:
        export(cli.parse_args())
    except (OSError, ValueError, TypeError, KeyError, ArithmeticError, AttributeError,
            RecursionError, subprocess.SubprocessError) as exc:
        cli.exit(1, f"Caption export failed. {exc}\n")
