#!/bin/sh
# Install the official-engine terminal viewer separately from the OCaml build.
set -eu
repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
prefix=${HOME}/.local/bin
python=python3
print_revision=no
while [ "$#" -gt 0 ]; do
  case "$1" in
    --prefix) [ "$#" -ge 2 ] || exit 2; prefix=$2; shift 2 ;;
    --python) [ "$#" -ge 2 ] || exit 2; python=$2; shift 2 ;;
    # Print this checkout's revision and install nothing. masc builds the
    # same value in (lib/server/dune), and the terminal opens a song only
    # with the music programs of the server's revision.
    --revision) print_revision=yes; shift ;;
    *) printf '%s\n' 'usage: scripts/install-alphatex.sh [--prefix /path/to/bin] [--python python3] [--revision]' >&2; exit 2 ;;
  esac
done
# Every module at the top of tools/alphatex ships, with every Swift source in
# native/ except the test-* harnesses that alphatex-native.yml runs. A
# hand-kept list leaves a new module behind, as install-pele.sh did with
# chart.mjs (#55344, #55516).
runtime_files='package.json pnpm-lock.yaml pnpm-workspace.yaml alphatab-studio.patch native/Info.plist native/ICU-LICENSE.txt native/alsa/alsa.h native/alsa/module.modulemap'
# The files are taken in byte order, whatever the locale, so the build and
# every install list them alike. The case patterns open with a parenthesis:
# bash 3.2, the sh of macOS, otherwise ends the command substitution at the
# first closing one.
runtime_files="$runtime_files$(LC_ALL=C; export LC_ALL
  for path in "$repo_root"/tools/alphatex/*.mjs "$repo_root"/tools/alphatex/*.py "$repo_root"/tools/alphatex/native/*.swift "$repo_root"/tools/alphatex/native/linux/*.swift "$repo_root"/tools/alphatex/studio-web/*.mjs; do
    name=${path#"$repo_root/tools/alphatex/"}
    case $name in
      (native/test-*) ;;
      (*) printf ' %s' "$name" ;;
    esac
  done)"
# The VST host is part of this runtime, so its source and lock enter the revision.
vst_files='../vst/host.py ../vst/requirements.lock'
# masc carries the Studio page and its commands (addons/music-studio), made from
# the modules above, the page styles and the event reader. One revision names both.
page_files="$(cd "$repo_root/tools/alphatex" && export LC_ALL=C && printf '%s\n' studio-web/*.css) ../../dashboard/src/lib/sse-wire.mjs"
# The revision names the installed bundle: the SHA-256 of each file's name, a
# NUL, its bytes and a NUL, in the order above. It needs no Node.js, so a
# build computes it with this script too.
sha256_hex() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum | cut -d ' ' -f 1
  elif command -v shasum >/dev/null 2>&1; then shasum -a 256 | cut -d ' ' -f 1
  else printf '%s\n' 'sha256sum or shasum is required to compute the revision' >&2; return 1
  fi
}
revision=$(
  cd "$repo_root/tools/alphatex"
  for name in $runtime_files $vst_files $page_files; do
    [ -f "$name" ] || { printf '%s\n' "tools/alphatex/$name is missing" >&2; exit 1; }
  done
  for name in $runtime_files $vst_files $page_files; do
    printf '%s\000' "$name"
    cat -- "$name"
    printf '\000'
  done | sha256_hex
)
case $revision in
  *[!0-9a-f]*|'') printf '%s\n' "the revision is not a SHA-256: $revision" >&2; exit 1 ;;
esac
[ "${#revision}" -eq 64 ] || { printf '%s\n' "the revision is not a SHA-256: $revision" >&2; exit 1; }
if [ "$print_revision" = yes ]; then
  printf '%s\n' "$revision"
  exit 0
fi
command -v node >/dev/null 2>&1 || { printf '%s\n' 'Node.js 22 or newer is required' >&2; exit 1; }
command -v pnpm >/dev/null 2>&1 || { printf '%s\n' 'pnpm is required to install the locked viewer dependencies' >&2; exit 1; }
node -e 'if (Number(process.versions.node.split(".")[0]) < 22) process.exit(1)' \
  || { printf 'Node.js 22 or newer is required; this is %s\n' "$(node --version)" >&2; exit 1; }
mkdir -p "$prefix"
prefix=$(CDPATH= cd -- "$prefix" && pwd)
support_dir="$prefix/../share/masc/alphatex/$revision"
if [ ! -f "$support_dir/.installed" ]; then
  mkdir -p "$support_dir"
  mkdir -p "$support_dir/native/alsa" "$support_dir/native/linux" "$support_dir/studio-web"
  for file in $runtime_files; do
    install -m 644 "$repo_root/tools/alphatex/$file" "$support_dir/$file"
  done
  pnpm --dir "$support_dir" install --prod --frozen-lockfile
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
# The audio and MIDI programs use the drivers of the system: CoreAudio and
# CoreMIDI, or ALSA. Keep them in the immutable runtime so updating a launcher
# cannot replace a running recorder. native-programs.mjs lists each program and
# its sources. A release carries them compiled for Linux, where few machines
# have a Swift toolchain; one compiles a checkout that differs from its release.
case $(uname -s) in
  Darwin)
    if xcrun --find swiftc >/dev/null 2>&1; then
      # The link still names the bundle installed before this one. A program
      # whose sources did not change is copied from there.
      previous=
      if [ -L "$prefix/masc-alphatex" ]; then
        previous=$(cd "$prefix" && cd "$(dirname "$(readlink masc-alphatex)")" 2>/dev/null && pwd) || previous=
      fi
      node "$support_dir/native-programs.mjs" install "$support_dir" ${previous:+"$previous"}
    else
      printf '%s\n' 'Recording, native playback and MIDI devices require the Xcode command-line tools; score viewing remains available.' >&2
    fi ;;
  Linux)
    version=$(sed -n 's/^(version \(.*\))$/\1/p' "$repo_root/dune-project")
    if ! node "$support_dir/native-release.mjs" install "$support_dir" "$version"; then
      if command -v swiftc >/dev/null 2>&1; then
        node "$support_dir/native-programs.mjs" install "$support_dir"
      else
        printf '%s\n' 'Recording, native playback and MIDI devices were not installed. Use the checkout of a release, or install Swift and libasound2-dev to compile them; score viewing remains available.' >&2
      fi
    fi ;;
esac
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
