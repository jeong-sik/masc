#!/usr/bin/env bash
# Use a disposable Linux account. Image import deliberately persists.
set -euo pipefail
if [[ $# != 2 && $# != 5 ]]; then
    echo "usage: bash $0 <guest-kernel> <rootfs.ext4> [dedicated-tap host-ipv4 guest-ipv4]" >&2
    exit 2
fi
cd "$(git rev-parse --show-toplevel)"
umask 077
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
mkdir "$scratch/bin"
export PATH="$scratch/bin:$PATH"
command -v masc-firecracker
masc-firecracker check
ref="masc-fc-test:$(cat /proc/sys/kernel/random/uuid)"
masc-firecracker image import "$ref" --kernel "$1" --rootfs "$2"

base=$(realpath "$scratch")/workspace
shim_dir="$base/.masc/microvm/shim"
ln -s "$PWD/_build/default/bin/main_eio.exe" "$scratch/bin/masc"
export EIO_BACKEND=posix DUNE_SOURCEROOT="$PWD" MASC_KEEPER_MICROVM_WORK_VOLUME_SIZE=2g
masc sandbox-catalog --backend firecracker |
    jq -e '.candidates | length == 1 and .[0].id == "firecracker" and .[0].state == "service_ready"'
masc init --base-path "$base" --config-only > "$scratch/init.log"
install -D -m 0600 scripts/firecracker/keeper.toml "$base/.masc/config/keepers/firecracker-proof.toml"
# Config-only init does not create the trace root the server normally
# prepares before registering and unregistering Keepers.
mkdir -p "$shim_dir" "$base/.masc/traces"
install -m 0700 _build/default/bin/masc_exec_shim.exe "$shim_dir/masc-exec-shim"
(cd "$shim_dir" && sha256sum masc-exec-shim > masc-exec-shim.sha256)
masc sandbox-image promote --base-path "$base" base "$ref" --runtime firecracker
workspace=$(printf %s "$base" | md5sum | cut -d' ' -f1)
scope=(--workspace "$workspace" --keeper firecracker-proof)
store="$(getent passwd "$(id -u)" | cut -d: -f6)/.local/share/masc/firecracker"
network_dir="$store/networks/$workspace"
network_file="$network_dir/firecracker-proof.toml"
peer_file="$network_dir/firecracker-peer.toml"
created_network_dir=false
printf 'Disposable Keeper workspace %s\n' "$workspace"
# Also recover on a signal or an early OCaml failure. Restrict cleanup to
# our freshly created workspace, unique image and observed generation.
reclaim() {
    local row generation name
    local -a selection=(--workspace "$workspace" --keeper "$1")
    row=$(masc-firecracker list "${selection[@]}") || return 1
    if [[ "$row" != '[]' ]]; then
        generation=$(jq -er --arg ref "$ref" \
            'select(length == 1) | .[0] | select(.configuration.image.reference == $ref) | .generation' <<< "$row") || return 1
        name=$(jq -er '.[0].id' <<< "$row") || return 1
        masc-firecracker delete "${selection[@]}" --force --generation "$generation" "$name" || return 1
    fi
    masc-firecracker volume delete "${selection[@]}"
}
finish() {
    local result=$?
    local failed=false
    if ((result != 0)); then
        reclaim firecracker-proof || failed=true
        if [[ "$created_network_dir" == true ]]; then
            reclaim firecracker-peer || failed=true
        fi
    fi
    if [[ "$failed" == true ]]; then
        printf 'Check the disposable workspace before removing it: %s (%s)\n' "$workspace" "$scratch" >&2
        exit "$result"
    fi
    if [[ "$created_network_dir" == true ]]; then
        rm -f -- "$network_file" "$peer_file"
        rmdir -- "$network_dir"
    fi
    rm -rf -- "$scratch"
    exit "$result"
}
trap finish EXIT
trap 'exit 1' HUP INT TERM
driver="$PWD/_build/default/test/firecracker/test_firecracker_smoke.exe"
for stage in leave-guest recover network; do
    args=()
    # The earlier negative test must run before this workspace has a TAP.
    if [[ "$stage" == network && $# == 5 ]]; then
        mkdir -p "$store/networks"
        mkdir "$network_dir"
        created_network_dir=true
        printf 'tap = "%s"\naddress = "%s/30"\ngateway = "%s"\n' "$3" "$5" "$4" > "$network_file"
        cp -- "$network_file" "$peer_file"
        install -m 0600 scripts/firecracker/keeper.toml "$base/.masc/config/keepers/firecracker-peer.toml"
        args=("$4" "$5")
    fi
    printf '%s\n' "$base" > "$base/.firecracker-smoke"
    (cd "$base" && "$driver" "$base" "$stage" "${args[@]}")
    if [[ "$stage" == leave-guest ]]; then
        guest=$(masc-firecracker list "${scope[@]}" | jq -er --arg ref "$ref" \
            'select(length == 1) | .[0] | select(.configuration.image.reference == $ref) | .id')
        masc-firecracker inspect "${scope[@]}" "$guest" |
            jq -e '.[0] | .status.state == "running" and .owner_alive == false'
        latest=$(masc-firecracker logs "${scope[@]}" --tail 1 "$guest")
        test -n "$latest"
        printf '%s\n' 'Firecracker PASS detached guest inspection and lifecycle log'
    fi
done
masc-firecracker list --workspace "$workspace" | jq -e 'length == 0'
for keeper in firecracker-proof firecracker-peer; do
    test ! -e "$store/volumes/$workspace/$keeper.ext4"
done
