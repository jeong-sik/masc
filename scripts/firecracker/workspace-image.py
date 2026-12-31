"""Build the offline Keeper image as the Linux worker, using only Debian program files."""

import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

# Every program of coreutils goes in as well, so that a script written for any
# Linux finds uname, cksum or base64.
PROGRAMS = """
awk bash cmp curl diff find flock git grep gzip ip mount python3 rg sed sh tar xargs
""".split()
# What https needs once the operator opens the internet: git's transport and
# the certificate authorities, under the two names that OpenSSL and GnuTLS read.
GIT_HTTPS = Path("/usr/lib/git-core/git-remote-https")
CERTIFICATES = Path("/etc/ssl/certs/ca-certificates.crt")
# Programs published for any Linux, Node among them, bring everything but these.
RUNTIMES = ("libstdc++6", "libgcc-s1", "libatomic1")


def package_files(*names):
    return map(Path, subprocess.check_output(["dpkg-query", "-L", *names], text=True).splitlines())


def copy_program(source, target):
    original = source.resolve(strict=True)
    info = original.stat()
    if (not original.is_file() or info.st_uid != 0 or info.st_mode & 0o022
            or not (original.is_relative_to("/usr/bin") or original.is_relative_to("/usr/lib")
                    or original == CERTIFICATES)):
        raise ValueError("untrusted image input")
    target.parent.mkdir(parents=True, exist_ok=True)
    if target.exists():
        if target.read_bytes() != original.read_bytes():
            raise ValueError("image program collision")
        return
    shutil.copyfile(original, target)
    target.chmod(0o755 if os.access(original, os.X_OK) else 0o644)


def populate(tree):
    (tree / "usr/bin").mkdir(parents=True)
    (tree / "bin").symlink_to("usr/bin")
    binaries = [Path("/usr/bin") / name for name in PROGRAMS]
    binaries += [path for path in package_files("coreutils") if path.parent == Path("/usr/bin")]
    binaries.append(GIT_HTTPS)
    binaries += [path for path in package_files(*RUNTIMES) if re.search(r"\.so\.\d+$", path.name)]
    for source in binaries:
        copy_program(source, tree / source.relative_to("/"))
    copy_program(CERTIFICATES, tree / CERTIFICATES.relative_to("/"))
    (tree / "usr/lib/ssl").mkdir()
    (tree / "usr/lib/ssl/cert.pem").symlink_to(CERTIFICATES)
    # Do not import host configuration, homes, credentials, or installed site packages.
    for source in package_files("libpython3.13-minimal", "libpython3.13-stdlib"):
        if (source.is_relative_to("/usr/lib/python3.13") and source.suffix in (".py", ".so")
                and not source.is_symlink() and source.is_file()):
            copy_program(source, tree / source.relative_to("/"))
            if source.suffix == ".so":
                binaries.append(source)
    for source in binaries:
        libraries = subprocess.check_output(["ldd", source.resolve()], text=True)
        if "not found" in libraries:
            raise ValueError("a guest program is missing a dependency")
        for library in re.findall(r"(?:=>\s+|^\s*)(/(?:usr/)?lib/\S+)\s+\(", libraries, re.M):
            copy_program(Path(library), tree / library[1:])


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
    with tempfile.TemporaryDirectory() as directory:
        tree = Path(directory) / "root"
        disk = Path(directory) / "rootfs.ext4"
        populate(tree)
        subprocess.run(["/bin/sh", files / "build-rootfs.sh", "--tree", tree, disk], check=True)
        subprocess.run([*command, "image", "import", reference,
                        "--kernel", files / "kernel", "--rootfs", disk], check=True)


def main():
    if os.geteuid() == 0:
        raise ValueError("the worker image must be built without root")
    os.umask(0o077)
    files = Path(__file__).resolve().parent
    command = ["/usr/bin/python3", "-I", files / "worker.pyz"]
    match sys.argv[1:]:
        case ["--image-only", reference]:
            build(files, command, reference)
        case [reference]:
            install_shim(files, command)
            build(files, command, reference)
        case _:
            raise ValueError("unknown image operation")


if __name__ == "__main__":
    main()
