#!/usr/bin/env python3
"""Prepare an immutable native Radio DJ package for one MASC workspace."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import tomllib

SOURCE = Path(__file__).resolve().parents[1] / "addons"
PACKAGE = SOURCE / "radio-dj"
PANEL_VOICES_NAME = "panel-voices.toml"


def prepare(base_path, catalog, keeper, voice, listener_port=0, apple_music_token_file=None,
            spotify_soloist_dir=None, *, elevenlabs_key_file=None, elevenlabs_voice_id=None,
            panel_voices_file=None, runtime_tts=None, patchbay=False, listener_wake_port=None):
    if sys.version_info < (3, 11) or sys.platform != "darwin":
        raise ValueError("Radio DJ requires macOS and Python 3.11 or later")
    sys.dont_write_bytecode = True
    sys.path[:0] = [str(PACKAGE), str(SOURCE)]
    from radio import Catalog, MacPlayer, Soloist, panel_voices, speech_voice
    from inputs import text
    from mail_signal import listener_key
    from elevenlabs_player import ElevenLabsVoice
    from runtime_voice_player import RuntimeVoice
    from media import ProviderTrack

    text(keeper, "keeper")
    if keeper != keeper.strip():
        raise ValueError("Use the exact Keeper name")
    if voice is not None:
        text(voice, "voice")
    runtime_voice = RuntimeVoice(runtime_tts, base_path, keeper) if runtime_tts is not None else None
    selected = speech_voice(voice, elevenlabs_key_file, elevenlabs_voice_id, runtime_voice)
    if runtime_voice is not None:
        supported = subprocess.run([str(runtime_tts), "voice-render", "--help=plain"],
                                   stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        if supported.returncode != 0:
            raise ValueError("Runtime TTS requires a MASC executable with the voice-render command")
    panel_config = panel_voices_file.read_bytes() if panel_voices_file is not None else None
    MacPlayer(selected, panel_voices(panel_config, selected))
    library = Catalog(catalog)
    for track in library.read().values():
        if not isinstance(track.source, ProviderTrack):
            library.audio_path(track)
    if not 0 <= listener_port <= 65535:
        raise ValueError("Listener port must be between 0 and 65535")
    if apple_music_token_file is not None and not apple_music_token_file.is_file():
        raise ValueError("The MusicKit developer token file must exist")
    if spotify_soloist_dir is not None:
        Soloist(spotify_soloist_dir)

    workspace = base_path / ".masc"
    config_value = os.environ.get("MASC_CONFIG_DIR", "").strip()
    config = base_path / Path(config_value).expanduser() if config_value else workspace / "config"
    if not config.is_dir():
        raise ValueError("Initialize the target MASC workspace before installation")

    manifest = (PACKAGE / "lane.toml").read_text()
    command = tomllib.loads(manifest)["command"]
    command[0] = str(Path(sys.executable).resolve())
    command += ["--catalog", str(catalog), "--keeper", keeper]
    if patchbay:
        command.append("--patchbay")
        manifest = manifest.replace('contributions = ["observe"]', 'contributions = ["observe", "act"]', 1)
        manifest += '\n\n[world.actions]\ntool = "lane_act"\n'
    if listener_wake_port is not None:
        if not 1 <= listener_wake_port <= 65535:
            raise ValueError("Use the local MASC HTTP port for listener notifications")
        if listener_wake_port == listener_port:
            raise ValueError("The listening page and MASC must use different ports")
        listener_key(workspace, create=True)
        command += ["--listener-wake-port", str(listener_wake_port), "--listener-workspace", str(workspace)]
        manifest += '\n\n[world.outputs.mail]\nlanes = ["radio/mail"]\n'
    if voice is not None:
        command += ["--voice", voice]
    if isinstance(selected, ElevenLabsVoice):
        command += ["--elevenlabs-key-file", str(selected.key_file), "--elevenlabs-voice-id", selected.voice_id]
    if runtime_voice is not None:
        command += ["--runtime-tts", str(runtime_tts), "--runtime-base-path", str(base_path)]
    if panel_config is not None:
        command += ["--panel-voices", PANEL_VOICES_NAME]
    if listener_port:
        command += ["--listener-port", str(listener_port)]
    if apple_music_token_file is not None:
        command += ["--apple-music-token-file", str(apple_music_token_file)]
    if spotify_soloist_dir is not None:
        command += ["--spotify-soloist-dir", str(spotify_soloist_dir)]
    manifest = "\n".join("command = " + json.dumps(command, ensure_ascii=False)
                         if line.startswith("command = ") else line for line in manifest.splitlines()) + "\n"
    package_files = ("radio.py", "server.py", "listener.py", "media.py", "audience.py", "inputs.py", "mail_signal.py",
                     "playbar.py", "elevenlabs_player.py", "runtime_voice_player.py",
                     "skills/radio-dj/SKILL.md",
                     "player/index.html", "player/player.js", "player/playbar.js", "player/player.css")
    files = {name: (PACKAGE / name).read_bytes() for name in package_files}
    files.update({"lane.toml": manifest.encode(), "protocol.py": (SOURCE / "protocol.py").read_bytes()})
    if panel_config is not None:
        files[PANEL_VOICES_NAME] = panel_config
    digest = hashlib.sha256()
    for name, value in sorted(files.items()):
        digest.update(name.encode() + b"\x00" + value + b"\x00")
    revision = digest.hexdigest()
    manifest = manifest.replace('revision = "' + tomllib.loads(manifest)["revision"] + '"', f'revision = "{revision}"', 1)
    files["lane.toml"] = manifest.encode()

    packages = workspace / "packages" / "radio-dj"
    packages.mkdir(parents=True, exist_ok=True)
    target = packages / revision
    with tempfile.TemporaryDirectory(dir=packages, prefix=".prepare-") as scratch:
        stage = Path(scratch) / "package"
        for name, value in files.items():
            path = stage / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(value)
        try:
            stage.rename(target)
        except OSError:
            if not target.is_dir():
                raise
    if target.is_symlink() or any((target / name).is_symlink() or (target / name).read_bytes() != value
                                  for name, value in files.items()):
        raise ValueError("The installed Radio DJ package differs from its revision")

    declaration = ('id = "radio-dj"\nrun_id = "radio-dj"\noperator_authority = true\n'
                   + "manifest_path = " + json.dumps(str(target / "lane.toml"), ensure_ascii=False)
                   + "\n\n[binding]\nsources = []\n")
    if listener_wake_port is not None:
        declaration += """
[[webhooks]]
id = "listener"
direction = "inbound"
protocol = "masc_v1"
identity = { kind = "installation" }
output_id = "mail"
secret_name = "signing"
"""
    return config / "lane-addons" / "radio-dj.toml", declaration


def install(path, declaration):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=path.parent, prefix=".radio-") as scratch:
        staged = Path(scratch) / path.name
        staged.write_text(declaration, encoding="utf-8")
        try:
            os.link(staged, path)
        except FileExistsError:
            if path.is_symlink() or path.read_text(encoding="utf-8") != declaration:
                raise ValueError(f"{path} already exists. Apply the prepared declaration through the MASC operator editor.") from None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base-path", required=True, type=Path)
    parser.add_argument("--catalog", required=True, type=Path)
    parser.add_argument("--keeper", default="radio-dj")
    parser.add_argument("--patchbay", action="store_true", help="Let Patchbay start the show after the Keeper prepares it.")
    parser.add_argument("--voice", help="Installed macOS voice. Defaults to the system voice.")
    parser.add_argument("--elevenlabs-key-file", type=Path, help="Private file containing a local ElevenLabs API key.")
    parser.add_argument("--elevenlabs-voice-id", help="Voice ID for ElevenLabs broadcast announcements.")
    parser.add_argument("--runtime-tts", type=Path, help="MASC executable used to render speech with runtime TTS.")
    parser.add_argument("--panel-voices", type=Path, help="TOML file with runtime guest Keeper names or ElevenLabs voice IDs.")
    parser.add_argument("--listener-port", type=int, default=0, help="Loopback player port. Defaults to an available port.")
    parser.add_argument("--listener-wake-port", type=int, metavar="MASC_HTTP_PORT",
                        help="Send signed listener notifications to Patchbay on this Mac. Creates a private signing key.")
    parser.add_argument("--apple-music-token-file", type=Path, help="Local file containing a signed MusicKit developer token.")
    parser.add_argument("--spotify-soloist-dir", type=Path, help="Local directory containing Soloist and paired data.")
    parser.add_argument("--write", action="store_true", help="Install a new declaration. Otherwise print it.")
    args = parser.parse_args()
    os.umask(0o077)
    try:
        token_file = args.apple_music_token_file.expanduser().resolve() if args.apple_music_token_file else None
        soloist_dir = args.spotify_soloist_dir.expanduser().resolve() if args.spotify_soloist_dir else None
        elevenlabs_key = args.elevenlabs_key_file.expanduser().resolve() if args.elevenlabs_key_file else None
        voices_file = args.panel_voices.expanduser().resolve() if args.panel_voices else None
        runtime_tts = args.runtime_tts.expanduser().resolve() if args.runtime_tts else None
        path, declaration = prepare(args.base_path.expanduser().resolve(),
                                    args.catalog.expanduser().resolve(strict=True), args.keeper, args.voice,
                                    args.listener_port, token_file, soloist_dir,
                                    elevenlabs_key_file=elevenlabs_key, elevenlabs_voice_id=args.elevenlabs_voice_id,
                                    panel_voices_file=voices_file, runtime_tts=runtime_tts, patchbay=args.patchbay,
                                    listener_wake_port=args.listener_wake_port)
        if args.write:
            install(path, declaration)
            print(f"Saved {path}", file=sys.stderr)
    except (OSError, ValueError) as error:
        parser.exit(1, f"{error}\n")
    print(declaration, end="")


if __name__ == "__main__":
    main()
