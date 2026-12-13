#!/usr/bin/env python3
"""Prepare an immutable native Radio DJ package for one MASC workspace."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import tomllib

SOURCE = Path(__file__).resolve().parents[1] / "addons"
PACKAGE = SOURCE / "radio-dj"
PANEL_VOICES_NAME = "panel-voices.toml"
LISTENER_WEBHOOK = """
[[webhooks]]
id = "listener"
direction = "inbound"
protocol = "masc_v1"
identity = { kind = "installation" }
output_id = "mail"
secret_name = "signing"
"""


def declaration_path(base_path):
    config_value = os.environ.get("MASC_CONFIG_DIR", "").strip()
    config = base_path / Path(config_value).expanduser() if config_value else base_path / ".masc" / "config"
    if not config.is_dir():
        raise ValueError("Initialize the target MASC workspace before installation")
    return config / "lane-addons" / "radio-dj.toml"


def installed_options(base_path, declaration):
    """Read the installer's data options. Never invoke an executable from the old manifest."""
    workspace = base_path / ".masc"
    if declaration.get("id") != "radio-dj" or not isinstance(declaration.get("manifest_path"), str):
        raise ValueError("Expected the Radio DJ installation")
    manifest = Path(declaration["manifest_path"])
    package = manifest.parent
    packages = workspace / "packages" / "radio-dj"
    if (manifest.name != "lane.toml" or package.parent != packages
            or not re.fullmatch("[a-f0-9]{64}", package.name) or manifest.resolve() != manifest):
        raise ValueError("Use --catalog for a custom Radio DJ installation")
    data = tomllib.loads(manifest.read_text(encoding="utf-8"))
    command = data.get("command")
    prefix = tomllib.loads((PACKAGE / "lane.toml").read_text(encoding="utf-8"))["command"]
    if (data.get("id") != "radio-dj" or data.get("revision") != package.name
            or not isinstance(command, list) or not all(isinstance(x, str) for x in command)
            or command[1:len(prefix)] != prefix[1:]):
        raise ValueError("Expected a generated Radio DJ package")
    paths = {"--catalog", "--elevenlabs-key-file", "--spotify-soloist-dir", "--apple-music-token-file"}
    ports = {"--listener-port", "--listener-wake-port"}
    strings = {"--keeper", "--voice", "--elevenlabs-voice-id", "--runtime-tts", "--runtime-base-path",
               "--listener-workspace", "--panel-voices"}
    flags = {"--patchbay", "--prefetch-speech"}
    options = {}
    args = iter(command[len(prefix):])
    for name in args:
        if name in options or name not in paths | ports | strings | flags:
            raise ValueError("The installed Radio DJ has custom arguments. Use --catalog with explicit options.")
        if name in flags:
            options[name] = True
            continue
        value = next(args, None)
        if not value or value.startswith("--"):
            raise ValueError("Incomplete Radio DJ installation options")
        if name in paths:
            value = Path(value)
            if not value.is_absolute():
                raise ValueError("Expected absolute media and credential file paths")
        elif name in ports:
            if not value.isdecimal() or len(value) > 5:
                raise ValueError("Invalid installed port")
            value = int(value)
        options[name] = value
    if not {"--catalog", "--keeper"} <= options.keys():
        raise ValueError("The installed Radio DJ has no catalog or Keeper")
    if "--panel-voices" in options:
        panel = package / PANEL_VOICES_NAME
        if options["--panel-voices"] != PANEL_VOICES_NAME or panel.is_symlink():
            raise ValueError("Expected the installed panel voices file")
        options["--panel-voices"] = panel
    if ("--runtime-tts" in options) != ("--runtime-base-path" in options) or (
            "--runtime-base-path" in options and options["--runtime-base-path"] != str(base_path)):
        raise ValueError("The old runtime belongs to a different workspace")
    if ("--listener-wake-port" in options) != ("--listener-workspace" in options) or (
            "--listener-workspace" in options and options["--listener-workspace"] != str(workspace)):
        raise ValueError("The old listener belongs to a different workspace")
    return options, data


def read_installed(path, base_path):
    if path.is_symlink():
        raise ValueError("Use --catalog to prepare a custom declaration")
    source = path.read_text(encoding="utf-8")
    declaration = tomllib.loads(source)
    hooks = declaration.get("webhooks", [])
    if not isinstance(hooks, list) or not all(isinstance(hook, dict) for hook in hooks):
        raise ValueError("Check the installed webhook declarations")
    if any(hook.get("identity") != hooks[0].get("identity") for hook in hooks[1:]):
        raise ValueError("All webhooks on this installation must share one identity")
    options, manifest = installed_options(base_path, declaration)
    return source, declaration, options, manifest


def reuse_installed(args):
    source, declaration, previous, _ = read_installed(declaration_path(args.base_path), args.base_path)
    args.catalog = previous["--catalog"]
    args.patchbay = args.patchbay or previous.get("--patchbay", False)
    if args.prefetch_speech is None:
        args.prefetch_speech = previous.get("--prefetch-speech", False)
    hooks = declaration.get("webhooks", [])
    listener = [hook for hook in hooks if hook.get("id") == "listener"]
    standard = tomllib.loads(LISTENER_WEBHOOK)["webhooks"]
    # A removed hook is an operator decision. The old command by itself
    # cannot turn notifications back on or issue a replacement signing key.
    if args.listener_wake_port is None and listener == standard:
        args.listener_wake_port = previous.get("--listener-wake-port")
    if args.listener_wake_port is not None:
        if listener and listener != standard:
            raise ValueError("An existing webhook already uses the listener ID")
        if any(hook.get("identity") != {"kind": "installation"} for hook in hooks):
            raise ValueError("Listener notifications require installation identity on all webhooks")
    args.keep_mail_output = any(hook.get("output_id") == "mail" for hook in hooks)
    for name in ("keeper", "listener_port", "apple_music_token_file", "spotify_soloist_dir"):
        if getattr(args, name) is None:
            setattr(args, name, previous.get("--" + name.replace("_", "-")))
    if all(value is None for value in (args.voice, args.runtime_tts, args.elevenlabs_key_file, args.elevenlabs_voice_id)):
        if "--runtime-tts" in previous:
            raise ValueError('Confirm the runtime executable with --runtime-tts "$(command -v masc)"')
        args.voice = previous.get("--voice")
        args.elevenlabs_key_file = previous.get("--elevenlabs-key-file")
        args.elevenlabs_voice_id = previous.get("--elevenlabs-voice-id")
    if args.panel_voices is None:
        args.panel_voices = previous.get("--panel-voices")
        if args.panel_voices is not None and args.runtime_tts is not None and "--elevenlabs-key-file" in previous:
            # Runtime TTS looks up a Keeper, not a provider-specific voice ID.
            config = tomllib.loads(args.panel_voices.read_text(encoding="utf-8"))
            if set(config) != {"voices"} or not isinstance(config["voices"], dict):
                raise ValueError("Expected an installed ElevenLabs panel")
            args.panel_voices = None
            args.runtime_guests = list(config["voices"])
    return source


def update_declaration(source, prepared):
    """Keep operator edits, including disabled installations and unrelated webhooks."""
    expected = tomllib.loads(source)
    fresh = tomllib.loads(prepared)
    expected["manifest_path"] = fresh["manifest_path"]
    replacement = "manifest_path = " + json.dumps(fresh["manifest_path"], ensure_ascii=False)
    updated = re.sub(r"(?m)^[ \t]*manifest_path[ \t]*=.*$", lambda _: replacement, source, count=1)
    if "webhooks" in fresh:
        hooks = expected.setdefault("webhooks", [])
        if not any(hook.get("id") == "listener" for hook in hooks):
            hooks.extend(fresh["webhooks"])
            updated = updated.rstrip() + "\n" + LISTENER_WEBHOOK
    if tomllib.loads(updated) != expected:
        raise ValueError("Could not preserve the current declaration. Use --catalog and the operator editor.")
    return updated


def validate_ports(listener_port, wake_port):
    if not 0 <= listener_port <= 65535:
        raise ValueError("Listener port must be between 0 and 65535")
    if wake_port is not None:
        if not 1 <= wake_port <= 65535:
            raise ValueError("Use the local MASC HTTP port for listener notifications")
        if wake_port == listener_port:
            raise ValueError("The listening page and MASC must use different ports")


def prepare(base_path, catalog, keeper, voice, listener_port=0, apple_music_token_file=None,
            spotify_soloist_dir=None, *, elevenlabs_key_file=None, elevenlabs_voice_id=None,
            panel_voices_file=None, runtime_tts=None, patchbay=False, listener_wake_port=None, runtime_guests=None,
            create_listener_key=True, keep_mail_output=False, prefetch_speech=False):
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
        # Probe the command the worker will use without contacting a voice provider.
        supported = subprocess.run([str(runtime_tts), "voice-render", "--help=plain"],
                                   stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        if supported.returncode != 0 or not any(
                line.lstrip().startswith(b"--status-fd=") for line in supported.stdout.splitlines()):
            raise ValueError("Runtime TTS requires a MASC executable with voice-render --status-fd support")
    panel_config = panel_voices_file.read_bytes() if panel_voices_file is not None else None
    if runtime_guests is not None:
        panel_config = ("keepers = " + json.dumps(runtime_guests, ensure_ascii=False) + "\n").encode("utf-8")
    MacPlayer(selected, panel_voices(panel_config, selected))
    if prefetch_speech and runtime_voice is None and not isinstance(selected, ElevenLabsVoice):
        raise ValueError("--prefetch-speech requires runtime TTS or ElevenLabs")
    library = Catalog(catalog)
    for track in library.read().values():
        if not isinstance(track.source, ProviderTrack):
            library.audio_path(track)
    validate_ports(listener_port, listener_wake_port)
    if apple_music_token_file is not None and not apple_music_token_file.is_file():
        raise ValueError("The MusicKit developer token file must exist")
    if spotify_soloist_dir is not None:
        Soloist(spotify_soloist_dir)

    workspace = base_path / ".masc"
    declaration_file = declaration_path(base_path)

    manifest = (PACKAGE / "lane.toml").read_text()
    command = tomllib.loads(manifest)["command"]
    command[0] = str(Path(sys.executable).resolve())
    command += ["--catalog", str(catalog), "--keeper", keeper]
    if prefetch_speech:
        command.append("--prefetch-speech")
    if patchbay:
        command.append("--patchbay")
        manifest = manifest.replace('contributions = ["observe"]', 'contributions = ["observe", "act"]', 1)
        manifest += '\n\n[world.actions]\ntool = "lane_act"\n'
    if listener_wake_port is not None:
        if create_listener_key:
            # An external MASC_CONFIG_DIR can exist before the state directory.
            workspace.mkdir(mode=0o700, exist_ok=True)
        try:
            listener_key(workspace, create=create_listener_key)
        except FileNotFoundError:
            raise ValueError("The listener signing key is missing. Supply --listener-wake-port to create it.") from None
        command += ["--listener-wake-port", str(listener_wake_port), "--listener-workspace", str(workspace)]
    if listener_wake_port is not None or keep_mail_output:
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
    package_files = ("radio.py", "radio_catalog.py", "radio_mcp.py", "server.py", "listener.py", "media.py", "audience.py", "inputs.py", "mail_signal.py", "patchbay_signal.py",
                     "playbar.py", "dialogue.py", "elevenlabs_player.py", "runtime_voice_player.py", "speech_queue.py",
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
        declaration += LISTENER_WEBHOOK
    return declaration_file, declaration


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


def connect(args):
    """Connect the saved installation without preparing or running a new worker."""
    path = declaration_path(args.base_path)
    source, declaration, options, manifest = read_installed(path, args.base_path)
    if declaration.get("operator_authority") is not True:
        raise ValueError("Connecting Radio DJ requires an operator-authorized declaration")
    validate_ports(options.get("--listener-port", 0), options.get("--listener-wake-port"))
    sys.path[:0] = [str(PACKAGE), str(SOURCE)]
    from install_patch import check_conflicts, listener_patch, playback_patch

    target = path.parent.parent / "patches" / f"radio-dj-{args.connect}.toml"
    if args.connect == "playback":
        patch = playback_patch(declaration, options, manifest)
    else:
        patch = listener_patch(args.base_path, declaration, options, manifest, tomllib.loads(LISTENER_WEBHOOK))
    check_conflicts(target, patch)
    if args.write:
        if path.is_symlink() or path.read_text(encoding="utf-8") != source:
            raise ValueError("The Radio DJ declaration changed. Check it and try again.")
        install(target, patch)
        print(f"Saved {target}", file=sys.stderr)
    print(patch, end="")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base-path", required=True, type=Path)
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--catalog", type=Path)
    source.add_argument("--reuse-installed", action="store_true",
                        help="Prepare an update using the current installation. Leaves the declaration untouched.")
    source.add_argument("--connect", choices=("listener", "playback"),
                        help="Preview a cable for the saved installation. --write installs it. "
                             "Playback grants operator authority for radio_start.")
    parser.add_argument("--keeper", help="DJ Keeper. Defaults to radio-dj for new installations.")
    parser.add_argument("--patchbay", action="store_true", help="Let Patchbay start the show after the Keeper prepares it.")
    parser.add_argument("--prefetch-speech", action=argparse.BooleanOptionalAction,
                        help="Render the next announcement during playback. Unplayed speech can incur charges.")
    parser.add_argument("--voice", help="Installed macOS voice. Defaults to the system voice.")
    parser.add_argument("--elevenlabs-key-file", type=Path, help="Private file containing a local ElevenLabs API key.")
    parser.add_argument("--elevenlabs-voice-id", help="Voice ID for ElevenLabs broadcast announcements.")
    parser.add_argument("--runtime-tts", type=Path, help="MASC executable used to render speech with runtime TTS.")
    parser.add_argument("--panel-voices", type=Path, help="TOML file with runtime guest Keeper names or ElevenLabs voice IDs.")
    parser.add_argument("--listener-port", type=int, help="Loopback player port. Defaults to an available port.")
    parser.add_argument("--listener-wake-port", type=int, metavar="MASC_HTTP_PORT",
                        help="Send signed listener notifications to Patchbay on this Mac. Creates a private signing key.")
    parser.add_argument("--apple-music-token-file", type=Path, help="Local file containing a signed MusicKit developer token.")
    parser.add_argument("--spotify-soloist-dir", type=Path, help="Local directory containing Soloist and paired data.")
    parser.add_argument("--write", action="store_true", help="Install a new declaration or cable. Otherwise print it.")
    args = parser.parse_args()
    if args.connect and (args.prefetch_speech is not None or any(
            value is not None and value is not False
            for key, value in vars(args).items() if key not in {"base_path", "connect", "write"})):
        parser.error("Use --connect with --base-path and optional --write only. Apply installation changes first.")
    if args.write and args.reuse_installed:
        parser.error("Apply the prepared update in the MASC operator editor. --write is for new declarations.")
    os.umask(0o077)
    try:
        args.base_path = args.base_path.expanduser().resolve()
        if args.connect:
            return connect(args)
        args.runtime_guests = None
        args.keep_mail_output = False
        explicit_listener = args.listener_wake_port is not None
        original = reuse_installed(args) if args.reuse_installed else None
        if args.keeper is None:
            args.keeper = "radio-dj"
        token_file = args.apple_music_token_file.expanduser().resolve() if args.apple_music_token_file else None
        soloist_dir = args.spotify_soloist_dir.expanduser().resolve() if args.spotify_soloist_dir else None
        elevenlabs_key = args.elevenlabs_key_file.expanduser().resolve() if args.elevenlabs_key_file else None
        voices_file = args.panel_voices.expanduser().resolve() if args.panel_voices else None
        runtime_tts = args.runtime_tts.expanduser().resolve() if args.runtime_tts else None
        path, declaration = prepare(args.base_path,
                                    args.catalog.expanduser().resolve(strict=True), args.keeper, args.voice,
                                    args.listener_port or 0, token_file, soloist_dir,
                                    elevenlabs_key_file=elevenlabs_key, elevenlabs_voice_id=args.elevenlabs_voice_id,
                                    panel_voices_file=voices_file, runtime_tts=runtime_tts, patchbay=args.patchbay,
                                    listener_wake_port=args.listener_wake_port, runtime_guests=args.runtime_guests,
                                    create_listener_key=explicit_listener, keep_mail_output=args.keep_mail_output,
                                    prefetch_speech=args.prefetch_speech)
        if original is not None:
            declaration = update_declaration(original, declaration)
        if args.write:
            install(path, declaration)
            print(f"Saved {path}", file=sys.stderr)
    except (OSError, ValueError) as error:
        parser.exit(1, f"{error}\n")
    print(declaration, end="")


if __name__ == "__main__":
    main()
