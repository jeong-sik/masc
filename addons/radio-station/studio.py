"""Offline music preparation and cancellable pre-air voice production."""

import asyncio
from dataclasses import asdict
import json
from pathlib import Path
import shutil
import tempfile

from editorial import Step, script
from media import ProviderTrack
from protocol import InvalidInput
from radio_catalog import Catalog
from reel import AudioError, Bank, CHANNELS, Clip, FRAME_BYTES, RATE, Reel, digest_file


async def run(command, failure, *, message=None, output=None):
    try:
        child = await asyncio.create_subprocess_exec(
            *command, stdin=asyncio.subprocess.PIPE if message is not None else asyncio.subprocess.DEVNULL,
            stdout=asyncio.subprocess.DEVNULL if output is None else output, stderr=asyncio.subprocess.DEVNULL)
        try:
            await child.communicate(message.encode() if message is not None else None)
        finally:
            if child.returncode is None:
                try:
                    child.kill()
                except ProcessLookupError:
                    pass
                await child.wait()
        if child.returncode:
            raise AudioError(failure)
    except OSError as error:
        raise AudioError(failure) from error


def seal_pcm(temporary, directory, title, speaker, step):
    size = temporary.stat().st_size
    with temporary.open("rb") as stream:
        if size % FRAME_BYTES or not any(block.strip(b"\0") for block in iter(lambda: stream.read(65536), b"")):
            raise AudioError("empty_pcm")
    digest = digest_file(temporary)
    target = directory / (digest + ".pcm")
    if not target.is_file() or digest_file(target) != digest:
        temporary.replace(target)
    return Clip(digest, size // FRAME_BYTES, title, speaker, step)


async def decode(ffmpeg, source, directory, title, *, speaker=None, step=None):
    with tempfile.TemporaryDirectory(dir=directory) as temp:
        out = Path(temp) / "decoded.pcm"
        await run([ffmpeg, "-v", "error", "-nostdin", "-xerror", "-protocol_whitelist", "file",
                   "-format_whitelist", "wav,mp3,aiff,caf,flac,mov", "-i", str(source),
                   "-map", "0:a:0", "-vn", "-af", "loudnorm=I=-18:TP=-2:LRA=10",
                   "-ac", str(CHANNELS), "-ar", str(RATE), "-f", "s16le", str(out)], "decode_failed")
        return await asyncio.to_thread(seal_pcm, out, directory, title, speaker, step)


async def prepare_music(ffmpeg, lineup, catalog_path, directory):
    """Decode operator files into an immutable station library during installation."""
    directory.mkdir(parents=True, exist_ok=True)
    catalog = Catalog(catalog_path)
    tracks = catalog.read()
    library = []
    genres = {genre for p in lineup.hosts for genre in p.genres}
    for track in tracks.values():
        if isinstance(track.source, ProviderTrack) or (track.genre not in genres and track.id not in lineup.reserve):
            continue
        clip = await decode(ffmpeg, catalog.audio_path(track), directory, f"{track.artist} · {track.title}")
        library.append({**track.metadata(), "clip": asdict(clip)})
    if set(lineup.reserve) - {t["track_id"] for t in library}:
        raise InvalidInput("Every reserve ID must name a playable local file")
    for host in lineup.hosts:
        if not any(t["genre"] in host.genres for t in library):
            raise InvalidInput(f"Supply at least one local track for {host.name}")
    (directory / "index.json").write_text(json.dumps(library, ensure_ascii=False), encoding="utf-8")
    return library


class Studio:
    def __init__(self, lineup, music, state, ffmpeg, *, runtime=None):
        self.lineup = lineup
        self.library = json.loads((music / "index.json").read_bytes())
        self.tracks = {t["track_id"]: Clip(**t["clip"]) for t in self.library}
        self.speakers = {p.name: p.voice for p in (*lineup.hosts, *lineup.guests)}
        self.runtime = runtime
        self.ffmpeg = ffmpeg
        self.bank = Bank(music, state)
        self.reserve = Reel.reserve([self.tracks[name] for name in lineup.reserve])
        self.state = state

    def warm(self, reels=()):
        # Keep one complete, verified reserve song in memory, independent of
        # the filesystem and speech provider once the transmitter is running.
        backup = None
        for clip in self.reserve.cues[0].clips:
            try:
                self.bank.verify(clip)
                if backup is None:
                    backup = clip, self.bank.read(clip, 0, clip.frames)
            except AudioError:
                continue
        if backup is None:
            raise AudioError("no_reserve_audio")
        for digest in reels:
            try:
                for cue in Reel.load(self.state, digest).cues:
                    for clip in cue.clips:
                        self.bank.verify(clip)
            except AudioError:
                # Leave it unavailable. The transmitter will record the handover.
                continue
        return backup

    async def speak(self, step, keeper, message):
        with tempfile.TemporaryDirectory(dir=self.state) as temp:
            if self.runtime is not None:
                binary, base = self.runtime
                audio = Path(temp) / "take.mp3"
                with audio.open("wb") as output:
                    await run([binary, "voice-render", "--base-path", str(base), "--agent", keeper],
                              "runtime_voice_failed", message=message, output=output)
            else:
                say = shutil.which("say")
                if not say:
                    raise AudioError("say_unavailable")
                audio = Path(temp) / "take.aiff"
                await run([say, "-v", self.speakers[keeper], "-o", str(audio)],
                          "say_failed", message=message)
            return await decode(self.ffmpeg, audio, self.state, keeper, speaker=keeper, step=step)

    async def produce(self, draft):
        rounds = []
        for group in script(self.lineup, draft):
            rounds.append([await self.speak(*line) for line in group])
        songs = [self.tracks[name] for name in draft[Step.OPEN]["tracks"]]
        reel = Reel.episode(rounds, songs)
        for clip in (*songs, *(c for group in rounds for c in group)):
            await asyncio.to_thread(self.bank.verify, clip)
        return reel.save(self.state)
