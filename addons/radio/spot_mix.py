"""Commercial CM & station spot audio production (jingle chimes + auto-ducked BGM bed).

Turns dry TTS spot utterances into broadcast-ready radio commercials:
- Exaggerated ElevenLabs delivery profiles per spot kind (`ad`, `promo`, `bumper`)
- Crisp intro chime / jingle inside the 1.0s lead-in window + 2-note outro button
- Auto-ducked (`sidechaincompress`) background music bed from verified station-owned
  instrumentals or a built-in pure-FFmpeg chord groove fallback
- Punchy FM commercial vocal EQ, dynamics compression, and loudness mastering
"""

from __future__ import annotations

from dataclasses import dataclass
import json
import math
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import tomllib
from typing import assert_never


def _profiles():
    with Path(__file__).with_name("spot-mix.toml").open("rb") as file:
        rows = tomllib.load(file)
    default = rows.pop("default_kind", None)
    warm, bright = rows.pop("warm_moods", None), rows.pop("bright_moods", None)
    fallback = rows.pop("fallback_genres", None)
    plan = rows.pop("break_plan", None)
    if not isinstance(default, str) or set(rows) != {"ad", "promo", "bumper"} or default not in rows:
        raise ValueError("Invalid spot mix profiles")
    if not isinstance(warm, list) or not isinstance(bright, list) or not all(
            isinstance(word, str) and word and word == word.strip().lower() for word in warm + bright):
        raise ValueError("Invalid spot moods")
    moods = frozenset(warm + bright)
    if len(moods) != len(warm) + len(bright):
        raise ValueError("A spot mood must belong to one mix")
    if (not isinstance(fallback, list) or not all(isinstance(genre, str) and genre in moods for genre in fallback)
            or len(fallback) != len(set(fallback))):
        raise ValueError("Invalid spot background genres")
    kinds = {name: name for name in rows}
    for name, row in rows.items():
        if (not isinstance(row, dict) or row.keys() != {"aliases", "mood", "voice", "fallback_voices"}
                or not isinstance(row["mood"], str) or row["mood"] not in moods or not isinstance(row["aliases"], list)):
            raise ValueError(f"Invalid {name} spot profile")
        choices = row["fallback_voices"]
        if (not isinstance(choices, list) or not all(isinstance(key, str) and key and key == key.strip() for key in choices)
                or len(choices) != len(set(choices))):
            raise ValueError(f"Invalid {name} fallback voices")
        for alias in row["aliases"]:
            if not isinstance(alias, str) or not alias or alias != alias.strip().lower() or alias in kinds:
                raise ValueError(f"Invalid or repeated alias in {name} spot profile")
            kinds[alias] = name
        voice = row["voice"]
        scales = {"stability", "similarity_boost", "style"}
        if (not isinstance(voice, dict) or voice.keys() != scales | {"use_speaker_boost"}
                or type(voice["use_speaker_boost"]) is not bool
                or any(type(voice[key]) not in (int, float) or not 0 <= voice[key] <= 1 for key in scales)):
            raise ValueError(f"Invalid {name} spot voice")
    return default, rows, kinds, moods, frozenset(warm), frozenset(fallback), plan


DEFAULT_KIND, _PROFILES, _KINDS, _MOODS, WARM_MOODS, FALLBACK_GENRES, _BREAK_PLAN = _profiles()


class SpotFieldError(ValueError):
    def __init__(self, origin: str, field: str, value: object, choices):
        self.origin = origin
        self.field = field
        self.allowed = tuple(sorted(choices))
        # Do not print other fields or a whole object supplied as a value.
        if isinstance(value, str):
            shown = repr(value[:40])
        elif value is None or type(value) in (int, float, bool):
            shown = json.dumps(value)[:40]
        else:
            shown = type(value).__name__
        super().__init__(f"{origin} {field}={shown}. Choose one of {', '.join(self.allowed)}.")


def spot_profile(fields: dict, *, origin: str) -> tuple[str, str]:
    """Only an omitted field requests a packaged default."""
    kind = fields.get("kind", DEFAULT_KIND)
    if not isinstance(kind, str) or (name := _KINDS.get(kind.strip().lower())) is None:
        raise SpotFieldError(origin, "kind", kind, _KINDS)
    mood = fields.get("mood", _PROFILES[name]["mood"])
    if not isinstance(mood, str) or (chosen := mood.strip().lower()) not in _MOODS:
        raise SpotFieldError(origin, "mood", mood, _MOODS)
    return name, chosen


def planned_spot(fields: dict, *, origin: str) -> tuple[str, str]:
    """Use a plan's explicit scheduling kind, preserving it in the published calendar."""
    # Only offline preparation needs these settings. The station can
    # play existing recordings independently of the next plan.
    if not isinstance(_BREAK_PLAN, dict) or _BREAK_PLAN.keys() != {"kinds", "default_mood"}:
        raise ValueError("Expected [break_plan] in spot-mix.toml with kinds and default_mood")
    mixes, default = _BREAK_PLAN["kinds"], _BREAK_PLAN["default_mood"]
    if (not isinstance(mixes, dict) or not mixes
            or not all(key and isinstance(value, str) and value in _PROFILES for key, value in mixes.items())
            or not isinstance(default, str) or default not in _MOODS):
        raise ValueError("Invalid [break_plan] in spot-mix.toml")
    kind = fields.get("kind")
    if not isinstance(kind, str) or kind not in mixes:
        raise SpotFieldError(origin, "kind", kind, mixes)
    return spot_profile({"kind": mixes[kind], "mood": fields.get("mood", default)}, origin=origin)


def spot_settings(kind: str, mood: str | None = None) -> tuple[str, str]:
    fields = {"kind": kind}
    if mood is not None:
        fields["mood"] = mood
    return spot_profile(fields, origin="Spot mix")


def elevenlabs_spot_voice_settings(kind: str) -> dict[str, float | bool]:
    return dict(_PROFILES[kind]["voice"])


def fallback_voice(kind: str, voices: dict[str, str]) -> str | None:
    return next((voices[key] for key in _PROFILES[kind]["fallback_voices"] if key in voices), None)


def _resolve_ffprobe(ffmpeg: str | Path, ffprobe: str | Path | None = None) -> str | None:
    if ffprobe:
        p = Path(ffprobe)
        if p.is_file() and os.access(p, os.X_OK):
            return str(p)
    sibling = Path(ffmpeg).resolve().with_name("ffprobe")
    if sibling.is_file() and os.access(sibling, os.X_OK):
        return str(sibling)
    return shutil.which("ffprobe")


@dataclass(frozen=True, slots=True)
class Measured:
    seconds: float


@dataclass(frozen=True, slots=True)
class Unreadable:
    """ffprobe ran and gave no positive length. The same file gives the same answer."""


@dataclass(frozen=True, slots=True)
class ProbeUnavailable:
    """ffprobe is missing, could not start, or timed out. Asking again may succeed."""


type AudioProbe = Measured | Unreadable | ProbeUnavailable


def probe_audio(ffmpeg: str | Path, audio_path: Path, *, ffprobe: str | Path | None = None) -> AudioProbe:
    probe_bin = _resolve_ffprobe(ffmpeg, ffprobe)
    if not probe_bin:
        return ProbeUnavailable()
    try:
        proc = subprocess.run(
            [
                probe_bin, "-v", "error", "-show_entries", "format=duration",
                "-of", "default=noprint_wrappers=1:nokey=1", "--", str(audio_path),
            ],
            capture_output=True, text=True, timeout=6, check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return ProbeUnavailable()
    except ValueError:
        # Output that is not text, or a path ffprobe cannot be given: the same file gives the same answer.
        return Unreadable()
    if proc.returncode < 0:
        # Killed by a signal (memory, shutdown): the file may be fine.
        return ProbeUnavailable()
    try:
        seconds = float(proc.stdout.strip()) if proc.returncode == 0 else math.nan
    except ValueError:
        return Unreadable()
    return Measured(seconds) if math.isfinite(seconds) and seconds > 0 else Unreadable()


def probe_audio_duration(ffmpeg: str | Path, audio_path: Path, *, ffprobe: str | Path | None = None) -> float | None:
    match probe_audio(ffmpeg, audio_path, ffprobe=ffprobe):
        case Measured(seconds) if 0.2 <= seconds <= 600.0:
            return seconds
        case Measured() | Unreadable() | ProbeUnavailable():
            return None
        case _ as unreachable:
            assert_never(unreachable)


def _chime_note(t0: float, freq: float, amp: float = 0.22, decay: float = 7.0) -> str:
    dt = f"(t-{t0:.3f})"
    return (
        f"if(gte(t,{t0:.3f}),"
        f"{amp:.3f}*exp(-{decay:.2f}*{dt})*"
        f"(sin(2*PI*{freq:.2f}*{dt})+0.28*sin(4*PI*{freq:.2f}*{dt})+0.08*sin(6*PI*{freq:.2f}*{dt})),0)"
    )


def station_chime_expression(*, stretch: float = 1.0) -> str:
    """Three station ID notes (G4, B4, D5) with a shared time scale."""
    return "+".join(
        _chime_note(start * stretch, hz, level, decay / stretch)
        for start, hz, level, decay in (
            (0.18, 392.00, 0.18, 7.0),
            (0.36, 493.88, 0.19, 6.5),
            (0.54, 587.33, 0.22, 4.5),
        )
    )


def handover_expression() -> str:
    """Wordless variation on the station's G, B, D ident for a short handover."""
    return "+".join(
        f"if(between(t,{t},{t + 5 / decay:.3f}),{_chime_note(t, pitch, level, decay)},0)"
        for t, pitch, level, decay in (
            (0.02, 392.00, 0.17, 3.0), (0.20, 493.88, 0.16, 3.0), (0.38, 587.33, 0.15, 2.2),
            (0.86, 196.00, 0.10, 1.4), (1.25, 440.00, 0.11, 1.6), (1.72, 392.00, 0.12, 1.7),
            (2.52, 246.94, 0.10, 1.0), (3.02, 369.99, 0.09, 1.4), (3.44, 440.00, 0.09, 1.4),
            (4.20, 493.88, 0.11, 1.2), (5.04, 220.00, 0.08, 1.2), (5.44, 392.00, 0.10, 1.2),
            (6.24, 293.66, 0.11, 1.2), (7.10, 369.99, 0.09, 1.3), (7.52, 440.00, 0.10, 1.5),
            (8.34, 587.33, 0.09, 1.3), (9.18, 493.88, 0.09, 1.3), (9.60, 196.00, 0.08, 1.2),
            (10.0, 392.00, 0.12, 1.5),
        )
    )


def _jingle_expression(kind: str, mood: str, outro_t: float) -> str:
    if kind == "ad" and mood in WARM_MOODS:
        # Warm cinema/cafe jazz maj9 intro chime + smooth 2-note outro button
        notes = [
            _chime_note(0.14, 349.23, 0.18, 6.5),  # F4
            _chime_note(0.28, 440.00, 0.20, 6.5),  # A4
            _chime_note(0.42, 523.25, 0.22, 6.0),  # C5
            _chime_note(0.56, 659.25, 0.24, 4.5),  # E5
            _chime_note(0.56, 783.99, 0.16, 4.5),  # G5
            _chime_note(outro_t, 523.25, 0.18, 7.0),
            _chime_note(outro_t + 0.16, 698.46, 0.22, 4.5),
        ]
    elif kind == "ad":
        # Upbeat bright pop CM arpeggio (C5-E5-G5-C6) + punchy outro button (G5-C6)
        notes = [
            _chime_note(0.14, 523.25, 0.22, 8.0),
            _chime_note(0.28, 659.25, 0.22, 8.0),
            _chime_note(0.42, 783.99, 0.24, 7.5),
            _chime_note(0.56, 1046.50, 0.26, 4.5),
            _chime_note(0.56, 523.25, 0.14, 4.5),
            _chime_note(outro_t, 783.99, 0.20, 8.0),
            _chime_note(outro_t + 0.14, 1046.50, 0.24, 4.5),
        ]
    elif kind == "promo":
        # Dramatic FM programme trailer chord hit (D major add9 shimmer) + outro button
        notes = [
            _chime_note(0.15, 293.66, 0.18, 4.0),  # D4
            _chime_note(0.22, 440.00, 0.20, 4.2),  # A4
            _chime_note(0.32, 587.33, 0.22, 4.2),  # D5
            _chime_note(0.44, 739.99, 0.22, 3.8),  # F#5
            _chime_note(outro_t, 440.00, 0.18, 7.0),
            _chime_note(outro_t + 0.16, 587.33, 0.22, 4.5),
        ]
    else:
        return station_chime_expression()
    return "+".join(notes)


def _synth_bed_expression(mood: str) -> str:
    if mood in WARM_MOODS:
        # Warm 108 BPM lounge jazz chord vamp: Fmaj7 -> Dm7 -> Gm7 -> C7 + pulsing bass
        return (
            "0.11*("
            "if(lt(mod(t,8),2),"
            "sin(2*PI*349.23*t)+0.75*sin(2*PI*440.00*t)+0.65*sin(2*PI*523.25*t)+0.45*sin(2*PI*659.25*t)+1.05*exp(-5.5*mod(t,0.55))*sin(2*PI*174.61*t),"
            "if(lt(mod(t,8),4),"
            "sin(2*PI*293.66*t)+0.75*sin(2*PI*349.23*t)+0.65*sin(2*PI*440.00*t)+0.45*sin(2*PI*523.25*t)+1.05*exp(-5.5*mod(t,0.55))*sin(2*PI*146.83*t),"
            "if(lt(mod(t,8),6),"
            "sin(2*PI*392.00*t)+0.75*sin(2*PI*466.16*t)+0.65*sin(2*PI*587.33*t)+0.45*sin(2*PI*698.46*t)+1.05*exp(-5.5*mod(t,0.55))*sin(2*PI*196.00*t),"
            "sin(2*PI*261.63*t)+0.75*sin(2*PI*329.63*t)+0.65*sin(2*PI*392.00*t)+0.45*sin(2*PI*466.16*t)+1.05*exp(-5.5*mod(t,0.55))*sin(2*PI*130.81*t))))"
            ")*(0.58+0.42*exp(-4.5*mod(t,0.55)))"
        )
    # Upbeat 120 BPM pop-funk chord groove: Cmaj7 -> Am7 -> Dm7 -> G7 + bouncy bass
    return (
        "0.12*("
        "if(lt(mod(t,8),2),"
        "sin(2*PI*261.63*t)+0.80*sin(2*PI*329.63*t)+0.70*sin(2*PI*392.00*t)+0.50*sin(2*PI*493.88*t)+1.15*exp(-6*mod(t,0.5))*sin(2*PI*130.81*t),"
        "if(lt(mod(t,8),4),"
        "sin(2*PI*220.00*t)+0.80*sin(2*PI*261.63*t)+0.70*sin(2*PI*329.63*t)+0.50*sin(2*PI*392.00*t)+1.15*exp(-6*mod(t,0.5))*sin(2*PI*110.00*t),"
        "if(lt(mod(t,8),6),"
        "sin(2*PI*293.66*t)+0.80*sin(2*PI*349.23*t)+0.70*sin(2*PI*440.00*t)+0.50*sin(2*PI*523.25*t)+1.15*exp(-6*mod(t,0.5))*sin(2*PI*146.83*t),"
        "sin(2*PI*246.94*t)+0.80*sin(2*PI*293.66*t)+0.70*sin(2*PI*349.23*t)+0.50*sin(2*PI*392.00*t)+1.15*exp(-6*mod(t,0.5))*sin(2*PI*98.00*t))))"
        ")*(0.52+0.48*exp(-5.5*mod(t,0.5)))"
    )


def build_spot_filter_complex(
    *,
    raw_duration: float,
    kind: str,
    mood: str,
    has_bgm: bool,
    sample_rate: int,
    channels: int,
    lead_s: float = 1.0,
    outro_s: float = 1.25,
) -> str:
    resolved_kind, resolved_mood = spot_settings(kind, mood)
    layout = "mono" if channels == 1 else "stereo"

    if resolved_kind == "ad":
        atempo = 1.04 if resolved_mood in WARM_MOODS else 1.06
        vox_fx = (
            f"atempo={atempo:.2f},highpass=f=95,"
            "equalizer=f=2800:t=q:w=1.2:g=3.5,equalizer=f=6500:t=q:w=1.0:g=2.5,"
            "acompressor=threshold=-20dB:ratio=4:attack=5:release=60:makeup=2.5,"
            "loudnorm=I=-15:TP=-1.5:LRA=7"
        )
        bgm_lufs = -20.5
        synth_vol = 0.50
        jingle_vol = 0.78
    elif resolved_kind == "promo":
        atempo = 1.03
        vox_fx = (
            f"atempo={atempo:.2f},highpass=f=90,"
            "equalizer=f=2600:t=q:w=1.2:g=2.5,"
            "acompressor=threshold=-20dB:ratio=3.5:attack=6:release=70:makeup=2.0,"
            "loudnorm=I=-16:TP=-1.5:LRA=8"
        )
        bgm_lufs = -22.0
        synth_vol = 0.42
        jingle_vol = 0.72
    else:
        atempo = 1.0
        vox_fx = "highpass=f=85,loudnorm=I=-16.5:TP=-1.8:LRA=8"
        bgm_lufs = -24.5
        synth_vol = 0.30
        jingle_vol = 0.65

    safe_raw = max(1.0, min(180.0, float(raw_duration)))
    vox_dur = safe_raw / atempo
    total_dur = round(lead_s + vox_dur + outro_s, 3)
    outro_t = round(lead_s + vox_dur + 0.22, 3)
    fade_st = round(max(0.5, total_dur - 0.85), 3)

    jingle_expr = _jingle_expression(resolved_kind, resolved_mood, outro_t)

    voice_chain = (
        f"[0:a]aformat=sample_rates={sample_rate}:channel_layouts={layout},"
        f"{vox_fx},adelay={int(round(lead_s * 1000))}:all=1,"
        f"apad=whole_dur={total_dur},asplit=2[vox][vox_sc];"
    )
    if has_bgm:
        bgm_chain = (
            f"[1:a]aformat=sample_rates={sample_rate}:channel_layouts={layout},"
            f"atrim=0:{total_dur},asetpts=PTS-STARTPTS,"
            f"highpass=f=65,lowpass=f=8500,loudnorm=I={bgm_lufs}:TP=-3:LRA=8,"
            f"afade=t=in:st=0:d=0.45,afade=t=out:st={fade_st}:d=0.80[bgm_pre];"
        )
    else:
        synth_expr = _synth_bed_expression(resolved_mood)
        # Render synthetic bed at 24kHz mono for fast CPU (<0.7s) then format to target output layout.
        bgm_chain = (
            f"aevalsrc='{synth_expr}':s=24000:d={total_dur},"
            f"lowpass=f=2800,aformat=sample_rates={sample_rate}:channel_layouts={layout},"
            f"volume={synth_vol:.2f},afade=t=in:st=0:d=0.45,afade=t=out:st={fade_st}:d=0.80[bgm_pre];"
        )

    duck_and_mix = (
        "[bgm_pre][vox_sc]sidechaincompress=threshold=0.025:ratio=6:attack=20:release=260:makeup=1[bgm];"
        f"aevalsrc='{jingle_expr}':s=24000:d={total_dur},lowpass=f=7000,"
        f"aformat=sample_rates={sample_rate}:channel_layouts={layout},volume={jingle_vol:.2f}[jingle];"
        "[vox][bgm][jingle]amix=inputs=3:duration=first:dropout_transition=0:normalize=0,"
        "alimiter=limit=0.89:attack=3:release=50,asetpts=N/SR/TB[out]"
    )
    return voice_chain + bgm_chain + duck_and_mix


def mix_spot_sync(
    ffmpeg: str | Path,
    raw_voice_bytes: bytes,
    *,
    input_suffix: str = ".mp3",
    kind: str,
    mood: str,
    bgm_path: Path | None = None,
    cbr_live: bool = False,
    work_dir: Path | None = None,
    ffprobe: str | Path | None = None,
    timeout: float = 25.0,
) -> bytes:
    """Mix raw speech audio with intro/outro CM jingle and auto-ducked music bed."""
    if not raw_voice_bytes or len(raw_voice_bytes) < 64:
        raise ValueError("Empty voice input for spot mix")
    suffix = input_suffix if input_suffix.startswith(".") else f".{input_suffix}"
    parent_dir = None
    if work_dir is not None:
        Path(work_dir).mkdir(parents=True, exist_ok=True, mode=0o700)
        parent_dir = str(work_dir)

    with tempfile.TemporaryDirectory(prefix="radio-cm-", dir=parent_dir) as tmpdir:
        tmp = Path(tmpdir)
        os.chmod(tmp, 0o700)
        voice_file = (tmp / f"voice{suffix}").resolve()
        out_file = (tmp / "spot.mp3").resolve()
        voice_file.write_bytes(raw_voice_bytes)

        raw_dur = probe_audio_duration(ffmpeg, voice_file, ffprobe=ffprobe)
        if raw_dur is None:
            raw_dur = max(3.0, min(60.0, len(raw_voice_bytes) / 16000.0))

        use_bgm: Path | None = None
        bgm_seek = 0.0
        if bgm_path is not None:
            cand = Path(bgm_path)
            if cand.is_file() and not cand.is_symlink():
                use_bgm = cand.resolve()
                bgm_dur = probe_audio_duration(ffmpeg, use_bgm, ffprobe=ffprobe)
                if bgm_dur is not None and bgm_dur > 45.0:
                    bgm_seek = 20.0
                elif bgm_dur is not None and bgm_dur > 20.0:
                    bgm_seek = 8.0

        sample_rate = 24000 if cbr_live else 44100
        channels = 1 if cbr_live else 2
        fc = build_spot_filter_complex(
            raw_duration=raw_dur,
            kind=kind,
            mood=mood,
            has_bgm=use_bgm is not None,
            sample_rate=sample_rate,
            channels=channels,
        )

        cmd = [str(ffmpeg), "-y", "-v", "error", "-nostdin", "-i", str(voice_file)]
        if use_bgm is not None:
            cmd.extend(["-stream_loop", "-1", "-ss", f"{bgm_seek:.1f}", "-i", str(use_bgm)])
        cmd.extend(["-filter_complex", fc, "-map", "[out]", "-vn", "-ar", str(sample_rate), "-ac", str(channels)])
        if cbr_live:
            cmd.extend([
                "-c:a", "libmp3lame", "-b:a", "64k",
                "-id3v2_version", "0", "-write_xing", "0", "-f", "mp3", str(out_file),
            ])
        else:
            cmd.extend(["-c:a", "libmp3lame", "-b:a", "128k", "-f", "mp3", str(out_file)])

        proc = subprocess.run(cmd, capture_output=True, timeout=timeout, check=False)
        if proc.returncode != 0 or not out_file.is_file() or out_file.stat().st_size < 192:
            err = (proc.stderr or b"").decode("utf-8", errors="replace").strip()
            raise ValueError(f"FFmpeg spot mix failed: {err[:200]}")
        return out_file.read_bytes()
