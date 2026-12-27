#!/usr/bin/env bash
# Only the opt-in job on a disposable hosted runner may change its KVM ACL.
set -euo pipefail
if [[ "${RUNNER_ENVIRONMENT:-}" != github-hosted || "${GITHUB_EVENT_NAME:-}" != workflow_dispatch ||
      "$(uname -sm)" != 'Linux x86_64' ]]; then
    echo 'expected a manual dispatch on a GitHub-hosted x86_64 Linux runner' >&2
    exit 2
fi
if [[ ! -c /dev/kvm ]]; then
    echo '::error::This runner has no /dev/kvm. No Firecracker boot was tested.'
    exit 1
fi
if [[ ! -r /dev/kvm || ! -w /dev/kvm ]]; then
    sudo setfacl -m "u:$(id -un):rw" /dev/kvm
fi
umask 022
temp=$(mktemp -d "$RUNNER_TEMP/firecracker.XXXXXXXX")
trap 'rm -rf -- "$temp"' EXIT
mkdir "$temp/bin"
export PATH="$temp/bin:$PATH"

# Use a release asset and the Firecracker CI kernel for the same architecture.
# Verify both downloads before extracting or executing either one.
download() {
    curl --fail --silent --show-error --location --proto '=https' --retry 3 "$1" -o "$temp/$2"
    printf '%s  %s\n' "$3" "$temp/$2" | sha256sum --check -
}
version=v1.19.0
binary=firecracker-$version-x86_64
download "https://github.com/firecracker-microvm/firecracker/releases/download/$version/$binary.tgz" \
    release.tgz 400ed33374acad0ab938d0462bfcc4b86a972ea0ae36c8caaab2cf9dc9df5d4a
download https://s3.amazonaws.com/spec.ccfc.min/firecracker-ci/20261223-b7cee793f541-0/x86_64/vmlinux-6.18.65 \
    vmlinux bb7efee17a28f5b360fc7e60f25e5cc74b0cf12106e6aee05e9b6193b9028569
tar -C "$temp" -xzf "$temp/release.tgz" --strip-components=1 "release-$version-x86_64/$binary"
install -m 0755 "$temp/$binary" "$temp/bin/firecracker"
firecracker --version

opam exec -- dune build -j 4 bin/main_eio.exe bin/masc_exec_shim.exe test/firecracker/test_firecracker_smoke.exe
# A minimal root of trusted runner programs, including the dependencies of
# this checkout's native shim. Do not copy any host configuration or HOME.
root="$temp/root"
mkdir -p "$root"/{etc,sbin,opt,usr/bin,usr/local/bin}
ln -s usr/bin "$root/bin"
for program in sh bash cat cmp mount ip stat mkdir id test readlink df git rg head tail env \
    mktemp flock chmod mv rm sha256sum; do
    install -m 0755 "$(type -P "$program")" "$root/usr/bin/$program"
done
# Inspect one ELF at a time. Batched ldd output also contains absolute
# program names as headers. Static executables need no interpreter.
for executable in "$root"/usr/bin/* _build/default/bin/masc_exec_shim.exe; do
    readelf -l "$executable" > "$temp/headers"
    if awk '$1 == "INTERP" {found=1} END {exit !found}' "$temp/headers"; then
        ldd "$executable"
    fi
done | awk '$2 == "=>" && $3 ~ /^\// {print $3} $1 ~ /^\// {print $1}' |
    sort -u > "$temp/libraries"
while IFS= read -r path; do
    cp -L --parents -- "$path" "$root"
done < "$temp/libraries"
sh scripts/firecracker/build-rootfs.sh --tree "$root" "$temp/rootfs.ext4"
bash scripts/firecracker/smoke.sh "$temp/vmlinux" "$temp/rootfs.ext4"
