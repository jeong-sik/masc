#!/bin/sh
# Install the official-engine terminal viewer separately from the OCaml build.
set -eu
repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
prefix=${HOME}/.local/bin
python=python3
base_paths=''
while [ "$#" -gt 0 ]; do
  case "$1" in
    --prefix) [ "$#" -ge 2 ] || exit 2; prefix=$2; shift 2 ;;
    --python) [ "$#" -ge 2 ] || exit 2; python=$2; shift 2 ;;
    --base-path)
      [ "$#" -ge 2 ] || exit 2
      base_paths=${base_paths:+"$base_paths
"}$2
      shift 2
      ;;
    *) printf '%s\n' 'usage: scripts/install-alphatex.sh [--prefix /path/to/bin] [--python python3] [--base-path /path/to/workspace]' >&2; exit 2 ;;
  esac
done
command -v node >/dev/null 2>&1 || { printf '%s\n' 'Node.js 22 or newer is required' >&2; exit 1; }
command -v pnpm >/dev/null 2>&1 || { printf '%s\n' 'pnpm is required to install the locked viewer dependencies' >&2; exit 1; }
node -e 'if (Number(process.versions.node.split(".")[0]) < 22) process.exit(1)'
mkdir -p "$prefix"
prefix=$(CDPATH= cd -- "$prefix" && pwd)
# Every module at the top of tools/alphatex ships, with every Swift source in
# native/ except the test-* harnesses that alphatex-native.yml runs. A
# hand-kept list leaves a new module behind, as install-pele.sh did with
# chart.mjs (#55344, #55516).
runtime_files='package.json pnpm-lock.yaml native/Info.plist studio-web/studio.css'
for path in "$repo_root"/tools/alphatex/*.mjs "$repo_root"/tools/alphatex/*.py "$repo_root"/tools/alphatex/native/*.swift "$repo_root"/tools/alphatex/studio-web/*.mjs; do
  name=${path#"$repo_root/tools/alphatex/"}
  case $name in
    native/test-*) ;;
    *) runtime_files="$runtime_files $name" ;;
  esac
done
# The VST host is part of this runtime, so its source and lock enter the revision.
vst_files='../vst/host.py ../vst/requirements.lock'
revision=$(node --input-type=module - "$repo_root/tools/alphatex" $runtime_files $vst_files ../../dashboard/src/lib/sse-wire.mjs <<'FINGERPRINT'
import { createHash } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
const hash = createHash('sha256')
for (const name of process.argv.slice(3)) {
  hash.update(name).update('\0').update(readFileSync(join(process.argv[2], name))).update('\0')
}
console.log(hash.digest('hex'))
FINGERPRINT
)
support_dir="$prefix/../share/masc/alphatex/$revision"
if [ ! -f "$support_dir/.installed" ]; then
  mkdir -p "$support_dir"
  mkdir -p "$support_dir/native" "$support_dir/studio-web"
  for file in $runtime_files; do
    [ "$file" != studio-web/studio.mjs ] || continue # published atomically by the bundler below
    install -m 644 "$repo_root/tools/alphatex/$file" "$support_dir/$file"
  done
  pnpm --dir "$support_dir" install --prod --frozen-lockfile
  node "$support_dir/bundle-studio.mjs" "$repo_root/tools/alphatex/studio-web/studio.mjs"
  # Load the copied music entry points as well as the native score backend.
  # A renderer-only probe cannot detect a missing music module in this bundle.
  node --input-type=module -e '
    import { pathToFileURL } from "node:url";
    import { resolve } from "node:path";
    for (const name of ["sequencer-tui.mjs", "arrangement-tui.mjs", "music-workbench.mjs"])
      await import(pathToFileURL(resolve(process.argv[1], name)));
    const engine = await import(pathToFileURL(resolve(process.argv[1], "engine.mjs")));
    engine.renderScore(":4 0.6", {page: 0});
  ' "$support_dir"
  chmod 755 "$support_dir/viewer.mjs"
  touch "$support_dir/.installed"
fi
# Capture uses the system CoreAudio/CoreMIDI drivers. Keep its binary in the
# immutable runtime so updating a launcher cannot replace a running recorder.
if [ "$(uname -s)" = Darwin ] && [ ! -x "$support_dir/music-native" ]; then
  if xcrun --find swiftc >/dev/null 2>&1; then
    native_binary=$(mktemp "$support_dir/.music-native.XXXXXX")
    trap 'rm -f "$native_binary"' EXIT HUP INT TERM
    xcrun swiftc -parse-as-library -O "$support_dir/native/MusicSession.swift" -o "$native_binary" \
      -framework AVFoundation -framework CoreAudio -framework CoreMIDI -framework AudioToolbox \
      -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$support_dir/native/Info.plist"
    chmod 755 "$native_binary"
    mv -f "$native_binary" "$support_dir/music-native"
    trap - EXIT HUP INT TERM
  else
    printf '%s\n' 'Audio/MIDI capture requires the Xcode command-line tools; score viewing remains available.' >&2
  fi
fi
if [ "$(uname -s)" = Darwin ] && [ ! -x "$support_dir/music-cubase" ] && xcrun --find swiftc >/dev/null 2>&1; then
  cubase_binary=$(mktemp "$support_dir/.music-cubase.XXXXXX")
  trap 'rm -f "$cubase_binary"' EXIT HUP INT TERM
  xcrun swiftc -O "$support_dir/native/CubaseProject.swift" -o "$cubase_binary" -framework AppKit
  chmod 755 "$cubase_binary"
  mv -f "$cubase_binary" "$support_dir/music-cubase"
  trap - EXIT HUP INT TERM
fi
if [ "$(uname -s)" = Darwin ] && [ ! -x "$support_dir/music-transport" ]; then
  if xcrun --find swiftc >/dev/null 2>&1; then
    transport_binary=$(mktemp "$support_dir/.music-transport.XXXXXX")
    trap 'rm -f "$transport_binary"' EXIT HUP INT TERM
    xcrun swiftc -O "$support_dir/native/MusicTransport.swift" -o "$transport_binary" \
      -framework AVFoundation -framework CoreAudio
    chmod 755 "$transport_binary"
    mv -f "$transport_binary" "$support_dir/music-transport"
    trap - EXIT HUP INT TERM
  else
    printf '%s\n' 'Native sequencer playback requires the Xcode command-line tools.' >&2
  fi
fi
if [ "$(uname -s)" = Darwin ] && [ ! -x "$support_dir/music-pcm-output" ]; then
  if xcrun --find swiftc >/dev/null 2>&1; then
    pcm_output_binary=$(mktemp "$support_dir/.music-pcm-output.XXXXXX")
    trap 'rm -f "$pcm_output_binary"' EXIT HUP INT TERM
    xcrun swiftc -parse-as-library -O "$support_dir/native/PcmRing.swift" "$support_dir/native/PcmOutput.swift" -o "$pcm_output_binary" \
      -framework AVFoundation -framework CoreAudio
    chmod 755 "$pcm_output_binary"
    mv -f "$pcm_output_binary" "$support_dir/music-pcm-output"
    trap - EXIT HUP INT TERM
  fi
fi
if [ "$(uname -s)" = Darwin ] && [ ! -x "$support_dir/music-midi" ]; then
  if xcrun --find swiftc >/dev/null 2>&1; then
    midi_binary=$(mktemp "$support_dir/.music-midi.XXXXXX")
    trap 'rm -f "$midi_binary"' EXIT HUP INT TERM
    xcrun swiftc -parse-as-library -O "$support_dir/native/MidiTransport.swift" "$support_dir/native/MidiRenderProjection.swift" -o "$midi_binary" -framework CoreMIDI
    chmod 755 "$midi_binary"
    mv -f "$midi_binary" "$support_dir/music-midi"
    trap - EXIT HUP INT TERM
  else
    printf '%s\n' 'MIDI output requires the Xcode command-line tools.' >&2
  fi
fi
if [ "$(uname -s)" = Darwin ] && [ ! -x "$support_dir/music-midi-clip" ]; then
  if xcrun --find swiftc >/dev/null 2>&1; then
    clip_binary=$(mktemp "$support_dir/.music-midi-clip.XXXXXX")
    trap 'rm -f "$clip_binary"' EXIT HUP INT TERM
    xcrun swiftc -parse-as-library -D MIDI_LIBRARY -O "$support_dir/native/MidiTransport.swift" "$support_dir/native/UmpTransport.swift" "$support_dir/native/UmpOutput.swift" "$support_dir/native/UmpState.swift" "$support_dir/native/MidiClipTransport.swift" -o "$clip_binary" -framework CoreMIDI
    chmod 755 "$clip_binary"
    mv -f "$clip_binary" "$support_dir/music-midi-clip"
    trap - EXIT HUP INT TERM
  else
    printf '%s\n' 'Native MIDI2 Clip output requires the Xcode command-line tools.' >&2
  fi
fi
if [ "$(uname -s)" = Darwin ] && [ ! -x "$support_dir/music-arrangement" ]; then
  if xcrun --find swiftc >/dev/null 2>&1; then
    arrangement_binary=$(mktemp "$support_dir/.music-arrangement.XXXXXX")
    trap 'rm -f "$arrangement_binary"' EXIT HUP INT TERM
    xcrun swiftc -parse-as-library -D MIDI_LIBRARY -O "$support_dir/native/WaveArrangement.swift" "$support_dir/native/WaveLoopClock.swift" "$support_dir/native/SourceAudioClock.swift" "$support_dir/native/CaptureAudioClock.swift" "$support_dir/native/PulseAudioClock.swift" "$support_dir/native/PulseLoopClock.swift" "$support_dir/native/MidiTransport.swift" "$support_dir/native/UmpTransport.swift" "$support_dir/native/UmpOutput.swift" "$support_dir/native/UmpRegions.swift" "$support_dir/native/HybridMidiTransport.swift" "$support_dir/native/UmpLoopTransport.swift" "$support_dir/native/UmpState.swift" -o "$arrangement_binary" \
      -framework AVFoundation -framework CoreAudio -framework CoreMIDI
    chmod 755 "$arrangement_binary"
    mv -f "$arrangement_binary" "$support_dir/music-arrangement"
    trap - EXIT HUP INT TERM
  else
    printf '%s\n' 'WAV arrangement playback requires the Xcode command-line tools.' >&2
  fi
fi
if [ "$(uname -s)" = Darwin ] && [ ! -x "$support_dir/music-midi-input" ]; then
  if xcrun --find swiftc >/dev/null 2>&1; then
    input_binary=$(mktemp "$support_dir/.music-midi-input.XXXXXX")
    trap 'rm -f "$input_binary"' EXIT HUP INT TERM
    xcrun swiftc -parse-as-library -O "$support_dir/native/MidiInput.swift" -o "$input_binary" -framework CoreMIDI
    chmod 755 "$input_binary"
    mv -f "$input_binary" "$support_dir/music-midi-input"
    trap - EXIT HUP INT TERM
  fi
fi

if [ "$(uname -s)" = Darwin ] && [ ! -x "$support_dir/music-midi-live" ]; then
  if xcrun --find swiftc >/dev/null 2>&1; then
    live_binary=$(mktemp "$support_dir/.music-midi-live.XXXXXX")
    trap 'rm -f "$live_binary"' EXIT HUP INT TERM
    xcrun swiftc -parse-as-library -D MIDI_LIBRARY -O "$support_dir/native/MidiTransport.swift" "$support_dir/native/UmpTransport.swift" "$support_dir/native/UmpOutput.swift" "$support_dir/native/UmpState.swift" "$support_dir/native/UmpLiveInput.swift" "$support_dir/native/UmpRegions.swift" "$support_dir/native/HybridMidiTransport.swift" "$support_dir/native/UmpLoopTransport.swift" "$support_dir/native/CaptureAudioClock.swift" "$support_dir/native/WaveLoopClock.swift" "$support_dir/native/SourceAudioClock.swift" "$support_dir/native/PulseAudioClock.swift" "$support_dir/native/PulseLoopClock.swift" "$support_dir/native/LiveMidiReservations.swift" "$support_dir/native/LiveMidiMain.swift" -o "$live_binary" -framework CoreMIDI
    chmod 755 "$live_binary"
    mv -f "$live_binary" "$support_dir/music-midi-live"
    trap - EXIT HUP INT TERM
  else
    printf '%s\n' 'Live MIDI input requires the Xcode command-line tools.' >&2
  fi
fi
# The VST host lives inside this runtime: viewers start vst/host beside their
# own modules, so a viewer never speaks to a host from another revision. The
# Python environment depends only on the lock and is shared between runtimes.
# A failure here leaves the viewer installed with SoundFont playback, and the
# next run retries. Each step is checked: set -e does not apply inside the
# || list below.
vst_discovers() {
  # Discovery does not load every installed plug-in or open its editor.
  printf '%s\n' '{"operation":"candidates"}' | "$1" > /dev/null
}
install_vst_host() {
  if ! "$python" -c 'import sys; sys.exit(sys.version_info < (3, 12))' 2>/dev/null; then
    printf '%s\n' "VST instruments require Python 3.12 or newer ($python); SoundFont playback remains available." >&2
    return 0
  fi
  lock_digest=$(node -e 'process.stdout.write(require("node:crypto").createHash("sha256").update(require("node:fs").readFileSync(process.argv[1])).digest("hex"))' "$repo_root/tools/vst/requirements.lock") || return 1
  environment="$prefix/../share/masc/vst-env/$lock_digest"
  # A finished environment is reused only while its interpreter still imports
  # the locked packages; an interpreter upgrade or removal rebuilds it.
  if [ ! -f "$environment/.installed" ] || ! "$environment/bin/python" -c 'import mido, numpy, pedalboard' 2>/dev/null; then
    rm -f "$environment/.installed"
    "$python" -m venv --clear "$environment" || return 1
    if command -v uv >/dev/null 2>&1; then
      uv pip install --python "$environment/bin/python" --require-hashes -r "$repo_root/tools/vst/requirements.lock" || return 1
    else
      "$environment/bin/python" -m pip install --require-hashes -r "$repo_root/tools/vst/requirements.lock" || return 1
    fi
    touch "$environment/.installed" || return 1
  fi
  mkdir -p "$support_dir/vst" || return 1
  install -m 644 "$repo_root/tools/vst/host.py" "$support_dir/vst/host.py" || return 1
  vst_launcher=$(mktemp "$support_dir/vst/.host.XXXXXX") || return 1
  # An interrupted discovery or install removes the unfinished launcher.
  trap 'rm -f "$vst_launcher"' EXIT HUP INT TERM
  if {
    printf '%s\n' '#!/bin/sh' 'set -eu' 'vst_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)'
    printf 'exec "$vst_dir/../../../vst-env/%s/bin/python" "$vst_dir/host.py" "$@"\n' "$lock_digest"
  } > "$vst_launcher" && chmod 755 "$vst_launcher" && vst_discovers "$vst_launcher" \
      && mv -f "$vst_launcher" "$support_dir/vst/host"; then
    trap - EXIT HUP INT TERM
    return 0
  fi
  rm -f "$vst_launcher"
  trap - EXIT HUP INT TERM
  return 1
}
if ! { [ -x "$support_dir/vst/host" ] && vst_discovers "$support_dir/vst/host" 2>/dev/null; }; then
  install_vst_host || printf '%s\n' 'The VST host was not installed; SoundFont playback remains available. Rerun this script to retry.' >&2
fi
# Both the terminal and server resolve this one pointer to the same bundle.
# A relative symlink also keeps installations relocatable with their prefix.
launcher_dir=$(mktemp -d "$prefix/.masc-alphatex.XXXXXX")
trap 'rm -rf "$launcher_dir"' EXIT HUP INT TERM
ln -s "../share/masc/alphatex/$revision/viewer.mjs" "$launcher_dir/masc-alphatex"
mv -f "$launcher_dir/masc-alphatex" "$prefix/masc-alphatex"
rmdir "$launcher_dir"
trap - EXIT HUP INT TERM
"$prefix/masc-alphatex" --help
sync_workspace_lane() {
  ws=$1
  strict=$2
  case "$ws" in
    "~") ws=$HOME ;;
    "~/"*) ws="$HOME/${ws#"~/"}" ;;
  esac
  if [ "$strict" = yes ]; then
    "$python" "$repo_root/scripts/install-music-studio-lane.py" \
      --base-path "$ws" --companion "$prefix/masc-alphatex" --update-existing
  elif [ -d "$ws/.masc" ] && "$python" -c 'import sys; sys.exit(sys.version_info < (3, 11))' 2>/dev/null; then
    "$python" "$repo_root/scripts/install-music-studio-lane.py" \
      --base-path "$ws" --companion "$prefix/masc-alphatex" --update-existing \
      || printf '%s\n' "Warning: could not refresh Music Studio declaration in $ws; run scripts/install-music-studio-lane.py --base-path \"$ws\" --update-existing" >&2
  fi
}
if [ -n "$base_paths" ]; then
  printf '%s\n' "$base_paths" | while IFS= read -r ws; do
    [ -n "$ws" ] || continue
    sync_workspace_lane "$ws" yes
  done
elif [ -n "${MASC_BASE_PATH:-}" ]; then
  sync_workspace_lane "$MASC_BASE_PATH" no
fi
