#!/bin/sh
# Accept a trusted local OCI image or a prepared Linux root tree.
# All changes go to a disposable layer or copy. No guest runs here.
set -eu
case "$#:${1-}" in
    3:--tree) tree_source=$(realpath -- "$2"); shift ;;
    2:-*|2:) printf 'expected a local image name\n' >&2; exit 2 ;;
    2:*) tree_source=
         if test "$(id -u)" -ne 0
         then
             exec podman unshare sh "$0" "$@"
         fi ;;
    *) printf 'usage: sh %s <local-podman-image> | --tree <root-directory>  <new-rootfs.ext4>\n' "$0" >&2
       exit 2 ;;
esac
rootfs=$(realpath -m -- "$2")
if test -e "$rootfs" || test -L "$2"
then
    printf 'choose an unused rootfs path\n' >&2
    exit 1
fi
umask 077
scratch=$(mktemp -d -- "$(dirname -- "$rootfs")/.masc-rootfs.XXXXXXXX")
cleanup() {
    if test -n "$container"
    then
        podman container rm --force -- "$container" >/dev/null
    fi
    rm -rf -- "$scratch"
}
container=
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
if test -n "$tree_source"
then
    tree="$scratch/tree"
    cp -a --reflink=auto -- "$tree_source" "$tree"
else
    container=$(podman create --pull=never --network=none -- "$1" /bin/true)
    tree=$(podman mount "$container")
fi
# Resolve merged /usr layouts, rejecting links out of the guest tree.
for path in sbin etc bin usr/bin usr/sbin masc-work masc-build etc/masc-github run proc dev sys tmp
do
    resolved=$(realpath -m -- "$tree/$path")
    case "$resolved" in
        "$tree"/*) ;;
        *) printf 'rootfs path escapes the guest: /%s\n' "$path" >&2; exit 1 ;;
    esac
done
for path in bin/sh usr/bin/cmp usr/bin/mount usr/bin/stat
do
    if test ! -x "$tree/$path"
    then
        printf 'image is missing /%s\n' "$path" >&2
        exit 1
    fi
done
if test ! -x "$tree/usr/sbin/ip" && test ! -x "$tree/usr/bin/ip"
then
    printf 'image needs iproute2\n' >&2
    exit 1
fi
install -d -m 0755 "$tree/masc-work" "$tree/masc-build" "$tree/etc/masc-github" "$tree/run" "$tree/proc" \
    "$tree/dev" "$tree/sys" "$tree/tmp" "$tree/sbin"
# Remove links in the disposable layer before writing any mount point.
rm -f -- "$tree/sbin/masc-init" "$tree/etc/resolv.conf"
install -m 0755 "$(dirname -- "$0")/masc-init" "$tree/sbin/masc-init"
install -m 0644 /dev/null "$tree/etc/resolv.conf"
# Leave space for ext4 journalling, allocation groups and inodes.
content_mib=$(du --apparent-size --block-size=1M -s "$tree" | cut -f1)
disk="$scratch/rootfs.ext4"
truncate -s "$((content_mib * 2 + 64))M" "$disk"
mke2fs -q -t ext4 -F -m 0 -E root_owner=0:0 -d "$tree" "$disk"
ln -- "$disk" "$rootfs"
