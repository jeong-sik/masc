#!/usr/bin/env bash
# Only a disposable hosted runner prepares KVM and a test TAP (firecracker.yml).
set -euo pipefail
if [[ "${RUNNER_ENVIRONMENT:-}" != github-hosted || "$(uname -sm)" != 'Linux x86_64' ]]; then
    echo 'expected a GitHub-hosted x86_64 Linux runner' >&2
    exit 2
fi
if [[ ! -c /dev/kvm ]]; then
    echo '::error::This runner has no /dev/kvm. No Firecracker boot was tested.'
    exit 1
fi
umask 022
temp=$(mktemp -d "$RUNNER_TEMP/firecracker.XXXXXXXX")
tap="mfc$$"
created=false
finish() {
    local result=$?
    if [[ "$created" == true ]]; then
        if sudo -n ip tuntap del dev "$tap" mode tap && [[ ! -e "/sys/class/net/$tap" ]]; then
            echo 'Firecracker PASS disposable TAP removed'
        else
            echo '::error::Failed to remove the test TAP' >&2
            result=1
        fi
    fi
    if [[ -f "$temp/kvm-acl.log" ]]; then
        cat "$temp/kvm-acl.log"
    fi
    rm -rf -- "$temp"
    exit "$result"
}
trap finish EXIT
trap 'exit 1' HUP INT TERM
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
install -m 0755 "$temp/$binary" "$temp/bin/firecracker.real"
python3 -m zipapp tools/firecracker -p '/usr/bin/env -S python3 -I' -o "$temp/bin/masc-firecracker.real"
# KVM emits device changes on VM creation and removal. The hosted runner
# can lose its ACL between the host check and a replacement VMM's open.
# Prepare each open here. Neither shipped executable invokes sudo.
cat > "$temp/with-kvm" <<'RUNNER'
#!/bin/bash
set -euo pipefail
case "${0##*/}:${1-}" in
    masc-firecracker:check|masc-firecracker:ensure|masc-firecracker:compute-serve|firecracker:--id)
        /usr/bin/udevadm settle --timeout=5
        if [[ ! -r /dev/kvm || ! -w /dev/kvm ]]; then
            printf 'KVM ACL needed before %s %s (mode %s)\n' "${0##*/}" "$1" \
                "$(/usr/bin/stat -c %a /dev/kvm)" >> "${0%/*}/../kvm-acl.log"
            /usr/bin/sudo -n /usr/bin/setfacl -m "u:$(/usr/bin/id -u):rw" /dev/kvm </dev/null
        fi
        ;;
esac
exec "$0.real" "$@"
RUNNER
for tool in masc-firecracker firecracker; do
    install -m 0755 "$temp/with-kvm" "$temp/bin/$tool"
done
firecracker --version

opam exec -- dune build -j 4 bin/main_eio.exe bin/masc_exec_shim.exe test/firecracker/test_firecracker_smoke.exe
# A minimal root of trusted runner programs, including the dependencies of
# this checkout's native shim. Do not copy any host configuration or HOME.
root="$temp/root"
mkdir -p "$root"/{etc,sbin,opt,usr/bin,usr/local/bin}
ln -s usr/bin "$root/bin"
for program in sh bash cat cmp mount ip stat mkdir id test readlink df git rg head tail env sleep \
    mktemp flock chmod mv rm sha256sum curl sync; do
    install -m 0755 "$(type -P "$program")" "$root/usr/bin/$program"
done
# Give the disposable guest the same system Python interfaces as the
# managed Debian image. Never copy site packages or the runner's home.
install -m 0755 /usr/bin/python3 "$root/usr/bin/python3"
pyver=$(/usr/bin/python3 -I -S -c 'import sys; print("python%d.%d" % sys.version_info[:2])')
dpkg-query -L "lib$pyver-minimal" "lib$pyver-stdlib" |
    grep -E "^/usr/lib/$pyver/.*\.py$" | xargs cp --parents -t "$root"
for module in select termios _struct; do
    file=$(/usr/bin/python3 -I -S -c "import $module; print(getattr($module, '__file__', ''))")
    if [[ -n "$file" ]]; then cp --parents "$file" "$root"; fi
done
# The authorities curl checks a public site against, as in the managed image.
cp -L --parents /etc/ssl/certs/ca-certificates.crt "$root"
cc -Wall -Wextra -Werror scripts/firecracker/ci-workspace-map.c -o "$root/usr/bin/workspace-map"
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
# One point-to-point /30 from TEST-NET-1. No bridge, forwarding,
# masquerade or firewall changes. All fixture traffic ends on the runner.
gateway=192.0.2.1
guest=192.0.2.2
if [[ -e "/sys/class/net/$tap" || ! -c /dev/net/tun ]]; then
    echo '::error::A fresh TAP cannot be created on this runner' >&2
    exit 1
fi
runner_uid=$(id -u)
sudo -n ip tuntap add dev "$tap" mode tap user "$runner_uid"
created=true
# Verify the assigned and unassigned forms on the same TAP the guests use.
read -r owner < "/sys/class/net/$tap/owner"
read -r group < "/sys/class/net/$tap/group"
if [[ "$owner" != "$runner_uid" || "$group" != -1 ]]; then
    echo '::error::Unexpected TAP owner or group on the disposable runner' >&2
    exit 1
fi
echo 'Firecracker PASS TAP owned by the runner with unassigned group -1'
sudo -n ip address add "$gateway/30" dev "$tap"
sudo -n ip link set dev "$tap" up
bash scripts/firecracker/smoke.sh "$temp/vmlinux" "$temp/rootfs.ext4" "$tap" "$gateway" "$guest"
# Independent launchers can open KVM while udev is updating its ACL.
# Keep the runner's UID and groups, adding the device group to this process.
runner=$(id -un)
kvm_group=$(getent group kvm | cut -d: -f3)
groups="$(id -G | tr ' ' ','),$kvm_group"
sudo -n /usr/bin/setpriv --reuid "$(id -u)" --regid "$(id -g)" --groups "$groups" \
    /usr/bin/env "PATH=$PATH" "HOME=$HOME" "USER=$runner" "LOGNAME=$runner" \
    "$(type -P python3)" scripts/firecracker/compute-smoke.py \
    "$temp/vmlinux" "$temp/rootfs.ext4" _build/default/bin/masc_exec_shim.exe
