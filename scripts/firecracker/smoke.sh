#!/usr/bin/env bash
# Use a disposable Linux account. Image import deliberately persists.
set -euo pipefail
if [[ $# != 2 ]]; then
    echo "usage: bash $0 <guest-kernel> <rootfs.ext4>" >&2
    exit 2
fi
cd "$(git rev-parse --show-toplevel)"
umask 077
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
mkdir "$scratch/bin"
export PATH="$scratch/bin:$PATH"
python3 -m zipapp tools/firecracker -p '/usr/bin/env -S python3 -I' -o "$scratch/bin/masc-firecracker"
masc-firecracker check
ref="masc-fc-test:$(cat /proc/sys/kernel/random/uuid)"
masc-firecracker image import "$ref" --kernel "$1" --rootfs "$2"

base=$(realpath "$scratch")/workspace
shim_dir="$base/.masc/microvm/shim"
mkdir -p "$base/.masc/config" "$shim_dir"
printf '%s\n' "$base" > "$base/.firecracker-smoke"
ln -s "$PWD/_build/default/bin/main_eio.exe" "$scratch/bin/masc"
install -m 0700 _build/default/bin/masc_exec_shim.exe "$shim_dir/masc-exec-shim"
(cd "$shim_dir" && sha256sum masc-exec-shim > masc-exec-shim.sha256)
export EIO_BACKEND=posix DUNE_SOURCEROOT="$PWD" MASC_KEEPER_MICROVM_WORK_VOLUME_SIZE=2g
masc sandbox-image promote --base-path "$base" base "$ref" --runtime firecracker
_build/default/test/firecracker/firecracker_smoke.exe "$base"
