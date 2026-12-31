"""Build the Keeper guest's image. A dedicated Linux worker keeps it, and CI boots the same one."""

import os
from pathlib import Path
import subprocess
import sys
import tempfile

# A whole minimal Debian, not a choice of its files: a choice has to foresee
# every name that a script or a downloaded program looks up. Debian adds what
# these packages need. Published builds of Node.js need the two libraries.
DEBIAN = "trixie"
PACKAGES = ("ca-certificates", "curl", "git", "iproute2", "libatomic1", "libstdc++6", "python3", "ripgrep")
# What Debian's own installer adds: the machine's name for itself, and its user.
HOSTS = "printf '127.0.0.1 localhost\\n::1 localhost\\n' > \"$1/etc/hosts\""
ACCOUNT = ('chroot "$1" groupadd --gid {gid} keeper && '
           'chroot "$1" useradd --uid {uid} --gid {gid} --no-create-home --home-dir /tmp --shell /bin/bash keeper')


def rootfs(files, disk):
    # /tmp can be in memory, and a whole system is unpacked here.
    scratch = "/var/tmp"
    with tempfile.TemporaryDirectory(dir=scratch) as directory:
        archive, tree = Path(directory) / "root.tar", Path(directory) / "root"
        # The guest's kernel provides /dev.
        subprocess.run(["mmdebstrap", "--quiet", "--mode=unshare", "--variant=minbase",
                        "--skip=output/dev", "--include=" + ",".join(PACKAGES), "--customize-hook=" + HOSTS,
                        "--customize-hook=" + ACCOUNT.format(uid=os.getuid(), gid=os.getgid()),
                        DEBIAN, archive],
                       env={**os.environ, "TMPDIR": scratch}, umask=0o022, check=True)
        tree.mkdir()
        subprocess.run(["tar", "--extract", "--preserve-permissions", "--no-same-owner",
                        "--file", archive, "--directory", tree], check=True)
        # The files belong to the Keeper's account here, so a set-user-ID mount
        # would give up root while the guest starts.
        subprocess.run(["chmod", "--recursive", "ug-s", tree], check=True)
        subprocess.run(["/bin/sh", files / "build-rootfs.sh", "--tree", tree, disk], check=True)


def install_shim(files, command):
    subprocess.run([*command, "check"], check=True)
    shim = Path.home() / "masc-exec-shim"
    # Only a worker whose installation has yet to pass the guest check runs this.
    if shim.is_symlink() or (shim.exists() and (
            not shim.is_file() or shim.stat().st_uid != os.geteuid() or shim.stat().st_nlink != 1)):
        raise ValueError("unexpected existing guest shim")
    with tempfile.TemporaryDirectory(dir=shim.parent) as directory:
        candidate = Path(directory) / shim.name
        candidate.write_bytes((files / "shim").read_bytes())
        candidate.chmod(0o700)
        candidate.replace(shim)


def build(files, command, reference):
    if subprocess.run([*command, "image", "inspect", reference]).returncode == 0:
        return
    with tempfile.TemporaryDirectory(dir="/var/tmp") as directory:
        disk = Path(directory) / "rootfs.ext4"
        rootfs(files, disk)
        subprocess.run([*command, "image", "import", reference,
                        "--kernel", files / "kernel", "--rootfs", disk], check=True)


def main():
    if os.geteuid() == 0:
        raise ValueError("the worker image must be built without root")
    os.umask(0o077)
    files = Path(__file__).resolve().parent
    command = ["/usr/bin/python3", "-I", files / "worker.pyz"]
    match sys.argv[1:]:
        case ["--rootfs", disk]:
            rootfs(files, Path(disk))
        case ["--image-only", reference]:
            build(files, command, reference)
        case [reference]:
            install_shim(files, command)
            build(files, command, reference)
        case _:
            raise ValueError("unknown image operation")


if __name__ == "__main__":
    main()
