#!/usr/bin/env bash
# Runs a command on a kernel that has ALSA. GitHub builds the kernel of its
# runners without CONFIG_SOUND, so no module can add a sound device there.
# This starts Ubuntu's generic kernel in a virtual machine over the runner's
# own files, which the command can read but not change; it has an empty /tmp of
# its own. The exit status is the command's, or 255 when the machine stopped
# without one.
set -euo pipefail
(( $# > 0 )) || { echo "usage: run-with-alsa.sh COMMAND [ARGUMENT...]" >&2; exit 2; }

# The machine hides the host's /tmp, so the kernel cannot be kept there.
root="${RUNNER_TEMP:?the folder for the kernel}/alsa-kernel"
if [ ! -d "$root" ]; then
  # Unpacked aside: installing the packages would also rebuild the boot files
  # of the runner.
  mkdir "$root"
  kernel="$(apt-cache depends linux-image-generic | sed -n 's/^ *Depends: linux-image-\([0-9].*-generic\)$/\1/p')"
  [ -n "$kernel" ] || { echo "linux-image-generic names no kernel" >&2; exit 1; }
  (cd "$root" && apt-get download "linux-image-$kernel" "linux-modules-$kernel" "linux-modules-extra-$kernel")
  for package in "$root"/*.deb; do dpkg-deb -x "$package" "$root"; rm "$package"; done
  chmod u+r "$root/boot/vmlinuz-$kernel"
  depmod -b "$root" "$kernel"
  sudo chmod a+rw /dev/kvm
fi
kernels=("$root"/boot/vmlinuz-*)

{
  echo 'set -euo pipefail'
  # Two loopback MIDI ports.
  echo 'modprobe snd-seq'
  echo 'modprobe snd-seq-dummy ports=2'
  # A MIDI port of a card that /sys, hidden below, does not describe.
  echo 'modprobe snd-virmidi enable=1 index=2 id=Unknown midi_devs=1'
  # Two sound cards whose device 1 records what is played on device 0.
  echo 'modprobe snd-aloop enable=1,1 index=0,1 id=Loopback,Second'
  # udev sets the permissions of a new device, so it has to finish first.
  echo 'udevadm settle'
  echo 'chmod a+rw /dev/snd/*'
  echo 'mount -t tmpfs none "$(realpath /sys/class/sound/card2/device)"'
  # The audio check unplugs the card to see what the programs do.
  echo 'chmod a+w /sys/bus/platform/drivers/snd_aloop/unbind'
  printf 'cd %q\n' "$PWD"
  printf 'exec runuser -u %q -- env HOME=/tmp PATH=%q' "$(id -un)" "$PATH"
  printf ' %q' "$@"
  echo
} > "$root/run.sh"

exec virtme-run --kimg "${kernels[0]}" --force-9p --cpus 4 --memory 4G \
  --script-sh "bash $(printf %q "$root/run.sh")" </dev/null
