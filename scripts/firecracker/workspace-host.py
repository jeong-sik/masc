"""Inspect, prepare and prove one MASC-owned Lima worker. The caller publishes runtime.toml."""

import argparse
import base64
from contextlib import contextmanager
import ctypes
import fcntl
import hashlib
import io
import json
import math
import os
from pathlib import Path
import platform
import re
import secrets
import shutil
import socket
import stat
import struct
import subprocess
import sys
import tarfile
import tempfile
import threading
import time
from typing import NamedTuple
import uuid
from zipfile import ZipFile

DEBIAN = {
    "location": "https://cloud.debian.org/images/cloud/trixie/20261217-2695/debian-13-genericcloud-arm64-20261217-2695.qcow2",
    "arch": "aarch64",
    "digest": "sha512:d9edec26f04bb196caa6d49e351be5b2b1e34db01cfb954b4a70da605b4c64e2128b7520c8ca25e226da2c504ca56c35df186c3ee62368aa62b5a615c283135c",
}
DEBIAN_SIZE = 339_214_336
FIRECRACKER = (
    "https://github.com/firecracker-microvm/firecracker/releases/download/v1.19.0/firecracker-v1.19.0-aarch64.tgz",
    "73ff6d342a3a318c8c233325dbcbc422ee40713ea174d53c190bf76cd2f6d19d",
    7_749_828,
)
KERNEL = (
    "https://s3.amazonaws.com/spec.ccfc.min/firecracker-ci/20261223-b7cee793f541-0/aarch64/vmlinux-6.18.65",
    "9eb3a710ba2a82a51049c0fd0493b0178fb4073c3d8996fb01cbf1efc193a6dc",
    19_597_824,
)
HOST = "127.0.0.1"
events = False
# How long a worker that is on may leave a question without an answer. The
# server gives its [sandbox] answer_timeout_sec.
answer_seconds = None
# The exit code of every worker for a request that its build does not know.
UNKNOWN_REQUEST = 2


def report(step, **fields):
    # Never forward terminal output, command arguments or account paths to a web client.
    if events:
        print(json.dumps(dict(step=step, **fields)), flush=True)


def download(url, received, total):
    if url == FIRECRACKER[0]:
        report("firecracker", received=received, total=total)
    elif url == KERNEL[0]:
        report("kernel", received=received, total=total)
    elif url == DEBIAN["location"]:
        report("debian", received=received, total=total)


class Refused(ValueError):
    pass


def require(ok, message):
    if not ok:
        raise Refused(message)


def supports_nested():
    if sys.platform != "darwin" or platform.machine() != "arm64" or int(platform.mac_ver()[0].split(".")[0]) < 15:
        return False
    # Ask Virtualization.framework. A processor brand string is not a capability test.
    ctypes.CDLL("/System/Library/Frameworks/Virtualization.framework/Virtualization")
    objc = ctypes.CDLL("/usr/lib/libobjc.A.dylib")
    objc.objc_getClass.restype = objc.sel_registerName.restype = ctypes.c_void_p
    objc.objc_msgSend.argtypes = (ctypes.c_void_p, ctypes.c_void_p)
    objc.objc_msgSend.restype = ctypes.c_bool
    return objc.objc_msgSend(objc.objc_getClass(b"VZGenericPlatformConfiguration"),
                             objc.sel_registerName(b"isNestedVirtualizationSupported"))


def capture(*argv, data=None, timeout=None, quiet=False, worker=None):
    """Run a command to its end. One that works inside [worker] may take as long as
    that worker still answers, so that a worker that hangs does not hold it forever."""
    # Lima prints "READY" and an interactive SSH command before the guest is
    # usable. Keep that chatter out of the installer, retaining failure details.
    try:
        with tempfile.TemporaryFile() as source:
            source.write(data or b"")
            source.seek(0)
            with subprocess.Popen(argv, stdin=source, stdout=subprocess.PIPE,
                                  stderr=subprocess.PIPE if quiet else None) as child:
                try:
                    while True:
                        try:
                            output, errors = child.communicate(timeout=timeout if worker is None else answer_seconds)
                            break
                        except subprocess.TimeoutExpired:
                            if worker is None:
                                raise
                            ask("limactl", "shell", worker, "--", "true", quiet=True)
                finally:
                    if child.poll() is None:
                        child.kill()
        if child.returncode:
            raise subprocess.CalledProcessError(child.returncode, argv, output, errors)
        return output
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as error:
        if error.stderr:
            print(error.stderr[-2048:].decode(errors="replace").strip(), file=sys.stderr)
        raise


def ask(*argv, data=None, quiet=False):
    return capture(*argv, data=data, quiet=quiet, timeout=answer_seconds)


def progress(message):
    print(f"  Firecracker  {message}", file=sys.stderr, flush=True)


@contextmanager
def phase(label, *, silent=False, interval=15):
    if silent:
        yield
        return
    started = time.monotonic()
    finished = threading.Event()

    def report():
        while not finished.wait(interval):
            progress(f"{label} ... {int(time.monotonic() - started)}s elapsed")

    progress(label)
    timer = threading.Thread(target=report, daemon=True)
    timer.start()
    try:
        yield
    finally:
        finished.set()
        timer.join()


def transfer(url, stream, size, offset):
    # Keep the same descriptor open when curl continues a partial download.
    # Never combine retry responses on a pipe. Only a verified file can reach Linux.
    name = url.rsplit("/", 1)[-1]
    # A slow line may take as long as it needs. Only one that brings nothing ends.
    silence = str(math.ceil(answer_seconds))
    args = ["/usr/bin/curl", "--disable", "-fsSL", "--proto", "=https", "--proto-redir", "=https",
            "--connect-timeout", silence, "--speed-time", silence, "--speed-limit", "1",
            "--max-filesize", str(size),
            "--write-out", "%{stderr}\n%{http_code}"]
    if offset:
        args.extend(["--continue-at", str(offset)])
    with tempfile.TemporaryFile() as errors, subprocess.Popen(
            [*args, url], stdin=subprocess.DEVNULL, stdout=stream, stderr=errors) as child:
        try:
            started = time.monotonic()
            while True:
                try:
                    code = child.wait(timeout=10)
                    errors.seek(0)
                    message, _, status = errors.read().rpartition(b"\n")
                    # curl can exit 0 on 416 when it assumes our partial file
                    # is complete. Only the pinned length and digest decide.
                    if offset and status == b"416":
                        return 33
                    if code not in (0, 18, 28, 33, 36):
                        progress(message[:512].decode(errors="replace").strip() or f"curl exit {code}")
                    return code
                except subprocess.TimeoutExpired:
                    received = os.fstat(stream.fileno()).st_size
                    download(url, received, size)
                    progress(f"{name}  {received / size:.0%}  {received:,}/{size:,} bytes  "
                             f"{int(time.monotonic() - started)}s")
        finally:
            if child.poll() is None:
                child.kill()


def matches(stream, size, digest):
    if os.fstat(stream.fileno()).st_size != size:
        return False
    stream.seek(0)
    hasher = hashlib.sha512() if len(digest) == 128 else hashlib.sha256()
    left = size
    while left:
        block = stream.read(min(left, 1024 * 1024))
        if not block:
            return False
        hasher.update(block)
        left -= len(block)
    return not stream.read(1) and hasher.hexdigest() == digest


def cached(path, size, digest):
    with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb") as stream:
        info = os.fstat(stream.fileno())
        require(stat.S_ISREG(info.st_mode) and info.st_uid == os.getuid() and info.st_nlink == 1
                and not info.st_mode & 0o022, f"unsafe cache entry {path}")
        return matches(stream, size, digest)


def fetch_file(cache, url, digest, size):
    # The workspace's existing exclusive installer lock protects these files.
    # Names are build-pinned digests, independent of redirect URLs and secrets.
    disk = (url == DEBIAN["location"] and size == DEBIAN_SIZE
            and re.fullmatch("[0-9a-f]{128}", digest) is not None and "sha512:" + digest == DEBIAN["digest"])
    require(disk or (re.fullmatch("[0-9a-f]{64}", digest) and 0 < size <= 40_000_000),
            "invalid worker asset pin")
    name = url.rsplit("/", 1)[-1]
    path = cache / (digest + ".qcow2" if disk else digest)
    partial = path.with_name(path.name + ".partial")
    if path.is_symlink():
        raise Refused(f"unsafe cache entry {path}")
    if path.exists():
        if cached(path, size, digest):
            progress(f"{name}  verified cache hit")
            return path
        progress(f"Ignoring damaged cache entry for {name}")
    fd = os.open(partial, os.O_CREAT | os.O_RDWR | os.O_APPEND | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
    with os.fdopen(fd, "a+b", buffering=0) as stream:
        initial = os.fstat(fd)
        require(stat.S_ISREG(initial.st_mode) and initial.st_uid == os.getuid()
                and initial.st_nlink == 1 and not initial.st_mode & 0o077, "unsafe partial worker asset")
        if initial.st_size > size:
            stream.truncate(0)
        for attempt in range(1, 4):
            offset = os.fstat(fd).st_size
            if offset < size:
                action = f"Resuming at {offset / size:.0%}" if offset else "Downloading"
                download(url, offset, size)
                progress(f"{action}  {name}  {size:,} bytes  (attempt {attempt}/3)")
                code = transfer(url, stream, size, offset)
                received = os.fstat(fd).st_size
                if received > size:
                    stream.truncate(0)
                    raise Refused(f"{name} exceeded its pinned size")
                if received < size:
                    if offset and code in (33, 36):
                        progress(f"{name} server cannot resume. Starting over.")
                        stream.truncate(0)
                    elif code not in (0, 5, 6, 7, 16, 18, 22, 28, 35, 52, 55, 56, 92):
                        raise Refused(f"download of {name} failed (curl {code})")
                    else:
                        reason = "Timed out" if code == 28 else f"Incomplete transfer (curl {code})"
                        progress(f"{reason}  {name}  {received:,}/{size:,} bytes saved")
                    if attempt < 3:
                        time.sleep(attempt)
                    continue
            if matches(stream, size, digest):
                require(os.path.samestat(initial, partial.lstat()), "partial asset changed during transfer")
                os.fsync(fd)
                os.replace(partial, path)
                progress(f"{name}  100%  checksum verified")
                return path
            stream.truncate(0)
            if not offset or attempt == 3:
                raise Refused(f"worker asset checksum mismatch for {name}")
            progress(f"Stale partial file for {name}. Restarting from byte zero.")
    raise Refused(f"{name} download incomplete. Saved progress in {cache} for the next setup.")


def verified(cache, url, digest, size):
    require(0 < size <= 40_000_000, "not an in-memory worker asset")
    data = owned(fetch_file(cache, url, digest, size), expected_bytes=size)
    require(len(data) == size and hashlib.sha256(data).hexdigest() == digest, "worker asset changed before bundling")
    return data


def debian_image(cache):
    # Lima 2 on macOS may already have these bytes. Treat that layout as a
    # read-only optimization. Check the image itself, never its sidecar.
    url = DEBIAN["location"]
    digest = DEBIAN["digest"].removeprefix("sha512:")
    candidate = (Path.home().resolve() / "Library/Caches/lima/download/by-url-sha256"
                 / hashlib.sha256(url.encode()).hexdigest() / "data")
    if os.path.lexists(candidate):
        try:
            if candidate.is_file() and candidate.resolve() == candidate and cached(candidate, DEBIAN_SIZE, digest):
                progress("Using the verified Debian image from Lima's cache")
                return candidate
        except (OSError, Refused, RuntimeError):
            pass
        progress("Could not verify Lima's cached Debian image. Checking the MASC cache.")
    return fetch_file(cache, url, digest, DEBIAN_SIZE)


def owned(path, private=False, expected_bytes=None):
    info = path.lstat()
    require(stat.S_ISREG(info.st_mode) and info.st_uid == os.getuid() and info.st_nlink == 1
            and not info.st_mode & (0o077 if private else 0o022), f"unsafe {path.name}")
    if expected_bytes is not None:
        if info.st_size != expected_bytes:
            return b""
        with path.open("rb") as stream:
            return stream.read(expected_bytes + 1)
    return path.read_bytes()


def guest_shim(base, source):
    path = base / ".masc/microvm/shim/masc-exec-shim"
    data = owned(path)
    require(data[:6] == b"\x7fELF\x02\x01" and data[18:20] == b"\xb7\x00", "expected a Linux arm64 guest shim")
    ids = set(re.findall(rb"MASC_SOURCE_IDENTITY=([^;]{1,160});", data))
    require(re.fullmatch(r"(?:[0-9a-f]{40}|[0-9a-f]{64})/clean", source) and ids == {source.encode()},
            "install the Linux arm64 guest shim from the same clean build")
    sidecar = path.with_suffix(".sha256")
    if sidecar.exists():
        require(owned(sidecar).split()[:1] == [hashlib.sha256(data).hexdigest().encode()],
                "guest shim checksum mismatch")
    return data


def public_key(key):
    return b" ".join(capture("/usr/bin/ssh-keygen", "-y", "-f", key).split()[:2])


def bundle(resources, shim, source, key, cache):
    release = verified(cache, *FIRECRACKER)
    with tarfile.open(fileobj=io.BytesIO(release), mode="r:gz") as tar:
        entry = tar.getmember("release-v1.19.0-aarch64/firecracker-v1.19.0-aarch64")
        require(entry.isfile(), "missing Firecracker executable")
        binary = tar.extractfile(entry).read()
    buf = io.BytesIO()
    with ZipFile(buf, "w") as out:
        for name in ("worker.pyz", "workspace-image.py", "build-rootfs.sh", "masc-init"):
            out.writestr(name, resources.read(name))
        for name, data in (("kernel", verified(cache, *KERNEL)), ("firecracker", binary), ("shim", shim),
                           ("source", source), ("key", key)):
            out.writestr(name, data)
    return buf.getvalue()


def directory(path, *, create=True):
    if create:
        path.mkdir(exist_ok=True, mode=0o700)
    info = path.lstat()
    require(stat.S_ISDIR(info.st_mode) and info.st_uid == os.getuid() and not info.st_mode & 0o022,
            f"{path} must be an owned directory without group or public write access or symlinks")
    return path


class WorkerFiles(NamedTuple):
    state: Path
    identity: Path
    pin: Path

    @property
    def root(self):
        return self.state.parent


def worker_files(base, paths):
    """Use the same base-relative locations as runtime.toml and host resume."""
    require(all(not p.is_absolute() and ".." not in p.parts and len(p.parts) >= 2 for p in paths),
            "worker files must be inside the workspace")
    files = WorkerFiles(*(base / p for p in paths))
    require(len(set(files)) == 3 and all(p.parent == files.root for p in files)
            and Path(str(files.identity) + ".pub") not in files, "invalid worker file layout")
    return files


def worker_directory(base, files, *, create, optional=False):
    # Check each component before inspecting a child. Inspection creates nothing.
    first, *children = files.root.relative_to(base).parts
    root = directory(base / first, create=False)
    for name in children:
        if optional and not os.path.lexists(root / name):
            return None
        root = directory(root / name, create=create)
    return root


def record(path, data):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as out:
        out.write(data)
        out.flush()
        os.fsync(out.fileno())
    os.replace(out.name, path)


def instances():
    return [json.loads(line) for line in ask("limactl", "list", "--format", "json").splitlines()]


def instance(name):
    return next((row for row in instances() if row["name"] == name), None)


def worker_port():
    # Stopped instances have no listener but will need the same port again.
    # Pick below the Mac's usual ephemeral range, never move a recorded port.
    used = {(row.get("config") or {}).get("ssh", {}).get("localPort") for row in instances()}
    for _ in range(64):
        port = 20000 + secrets.randbelow(10000)
        if port not in used:
            with socket.socket() as listener:
                try:
                    listener.bind((HOST, port))
                except OSError:
                    continue
                return port
    raise ValueError("no available local port for a Linux worker")


def ensure_key(key, *, new):
    if not key.exists() and not key.is_symlink() and new:
        with tempfile.TemporaryDirectory(dir=key.parent) as tmp:
            staged = Path(tmp) / key.name
            capture("/usr/bin/ssh-keygen", "-q", "-t", "ed25519", "-f", staged, "-N", "", "-C", "masc-pool")
            staged.replace(key)
            Path(str(staged) + ".pub").replace(Path(str(key) + ".pub"))
    owned(key, private=True)


def plan(port, memory_mib, *, image=None):
    source = DEBIAN if image is None else {**DEBIAN, "location": str(image)}
    return dict(minimumLimaVersion="2.0.0", vmType="vz", arch="aarch64", nestedVirtualization=True,
                cpus=2, memory=f"{memory_mib}MiB", disk="16GiB", images=[source], mounts=[], plain=True,
                ssh=dict(localPort=port, forwardAgent=False, loadDotSSHPubKeys=False))


def check_instance(row, port):
    cfg = row["config"]
    ssh = cfg["ssh"]
    require(row["vmType"] == "vz" and row["arch"] == "aarch64" and cfg["nestedVirtualization"]
            and cfg["plain"] and not cfg.get("mounts") and not cfg.get("provision")
            and not ssh["loadDotSSHPubKeys"] and not ssh["forwardAgent"] and ssh["localPort"] == port
            and cfg["images"][0]["digest"] == DEBIAN["digest"],
            "unexpected Lima worker configuration")


def has_lima_disk(folder):
    # Lima 2.1 renamed the downloaded image and disk for new instances.
    return any(os.path.lexists(folder / name) for name in ("image", "disk", "basedisk", "diffdisk"))


def prepare_disk(row, cache, name, port, memory_mib):
    if row is None:
        image = debian_image(cache)
        with phase(f"[2/4] Creating the Linux worker {name} (Lima)"):
            capture("limactl", "create", "--tty=false", "--name=" + name, "-",
                    data=json.dumps(plan(port, memory_mib, image=image)).encode(), quiet=True)
        return instance(name)
    # An older Lima create can leave only lima.yaml after a download error.
    # Repair just the image source on a stopped, diskless, uninstalled worker.
    if row["status"] != "Stopped" or not row.get("dir"):
        return row
    folder = Path(row["dir"])
    require(folder.is_absolute() and folder.name == name, "unexpected Lima instance directory")
    directory(folder, create=False)
    if has_lima_disk(folder):
        return row
    images = row["config"]["images"]
    require(len(images) == 1 and images[0].get("arch") == DEBIAN["arch"], "unexpected worker disk source")
    image = debian_image(cache)
    # The worker can change during a download, even when a previous edit
    # already points to the right file and we would go straight to start.
    current = instance(name)
    require(current is not None and current["status"] == "Stopped"
            and current["dir"] == row["dir"] and current["config"] == row["config"]
            and not has_lima_disk(folder),
            "the incomplete worker changed during download, left it alone")
    if images[0]["location"] != str(image):
        progress(f"[2/4] Resuming the interrupted Debian image setup for {name}")
        capture("limactl", "edit", "--tty=false", "--set",
                ".images[0].location = " + json.dumps(str(image), ensure_ascii=False), name, quiet=True)
        row = instance(name)
        check_instance(row, port)
        require(row["config"]["images"][0]["location"] == str(image), "worker image edit did not take effect")
    return row


def host_key(name, port, pin, installed):
    raw = ask("limactl", "shell", name, "--", "cat", "/etc/ssh/ssh_host_ed25519_key.pub")
    public = b" ".join(raw.split()[:2])
    require(re.fullmatch(rb"ssh-ed25519 [A-Za-z0-9+/=]+", public), "invalid worker host key")
    expected = f"[{HOST}]:{port} ".encode() + public + b"\n"
    if installed or pin.exists():
        require(owned(pin, private=True) == expected, "worker host key changed")
    else:
        record(pin, expected)


def ssh_command(files, port, request, *, interactive=False):
    args = ["/usr/bin/ssh", "-T", "-F", "none", "-i", str(files.identity), "-p", str(port)]
    for option in ("IdentitiesOnly=yes", "IdentityAgent=none", "BatchMode=yes", "ForwardAgent=no",
                   "EscapeChar=none", "UpdateHostKeys=no",
                   "ClearAllForwardings=yes", "StrictHostKeyChecking=yes",
                   "GlobalKnownHostsFile=none", "UserKnownHostsFile=" + str(files.pin)):
        args.extend(["-o", option])
    if interactive:
        # The browser heartbeat covers the other half of this connection.
        # Do not let a silent Linux worker hold a dead terminal indefinitely.
        args.extend(["-o", f"ConnectTimeout={math.ceil(answer_seconds)}",
                     "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3"])
    return [*args, "masc-pool@" + HOST, request]


def check_guest(files, port):
    # The leading dot makes this an installation-only disk, outside Keeper names.
    args = ssh_command(files, port, "masc-workspace .install run")

    def encoded(s):
        return base64.b64encode(s.encode()).decode()

    cwd = encoded("/masc-work/.install")
    command = 'git --version >/dev/null && rg --version >/dev/null && python3 -I -B -c "print(6*7)"'
    frame = json.dumps(dict(v=3, mode="guest_local", argv=list(map(encoded, ["/bin/sh", "-ec", command])),
                            env=[], cwd=cwd, remote_root=cwd, stdin_len=0, timeout_sec=answer_seconds)).encode()
    with tempfile.TemporaryFile() as output, tempfile.TemporaryFile() as err:
        # Keep stdin open until the shim settles. Never replay an uncertain command.
        with subprocess.Popen(args, stdin=subprocess.PIPE, stdout=output, stderr=err) as proc:
            try:
                proc.stdin.write(struct.pack(">Q", len(frame)) + frame)
                proc.stdin.flush()
                proc.wait(timeout=answer_seconds)
            finally:
                if proc.poll() is None:
                    proc.kill()
            output.seek(0)
            err.seek(0)
            require(proc.returncode == 0 and output.read() == b"ready\n42\n", "worker guest command did not answer")
            parts = err.read().rsplit(b"\x1e", 2)
            require(len(parts) == 3 and not parts[-1], "missing guest receipt")
            result = json.loads(parts[1])["masc_exec_result"]
            require(result["v"] == 3 and result["exit"] == 0 and not result["timed_out"]
                    and result["shim_error"] is None and result["signal"] is None, "failed guest receipt")


def worker_record(state, base, expected_port):
    saved = json.loads(owned(state, private=True))
    name, port = saved["name"], saved["port"]
    require(saved["base"] == str(base) and re.fullmatch("masc-fc-[0-9a-f]{12}", name)
            and type(port) is int and 1024 <= port <= 65535, "invalid workspace worker record")
    require(type(saved["installed"]) is bool, "invalid installation state")
    require(not expected_port or port == expected_port, "configured worker port changed")
    return saved


def change_linux(name, data, *operation):
    # A fixed transient unit serializes changes in Linux and can finish the
    # service handoff even if the Mac loses SSH after sending the payload.
    with ZipFile(sys.argv[0]) as resources:
        program = resources.read("workspace-linux.py").decode()
    capture("limactl", "shell", name, "--", "sudo", "-n", "systemd-run", "--quiet", "--pipe",
            "--wait", "--collect", "--expand-environment=no", "--unit=masc-pool-shim-update",
            "/usr/bin/python3", "-I", "-B", "-c", program, str(answer_seconds), *operation,
            data=data, quiet=True, worker=name)


def manage(name, files, operation, memory_mib):
    data = io.BytesIO()
    with ZipFile(data, "w") as payload:
        payload.writestr("key", public_key(files.identity))
    change_linux(name, data.getvalue(), operation, str(memory_mib))


def set_memory(name, port, memory_mib):
    capture("limactl", "edit", "--tty=false", "--set", f'.memory = "{memory_mib}MiB"', name, quiet=True)
    row = instance(name)
    check_instance(row, port)
    require(row["memory"] == memory_mib << 20, "worker memory edit did not take effect")
    return row


def resize(row, files, port, memory_mib, installed):
    """Lima gives a worker its memory at boot, so a running one is turned off first."""
    name = row["name"]
    if row["status"] == "Running":
        if installed:
            # The service closes before the power does. A guest is never cut
            # off, and a request that comes at the next boot finds the new split.
            report("idle")
            manage(name, files, "--close", memory_mib)
        capture("limactl", "stop", name, quiet=True)
    return set_memory(name, port, memory_mib)


def power_on(name, port, previous_mib):
    try:
        # Lima gives up on a boot by itself.
        capture("limactl", "start", "--tty=false", name, quiet=True)
    except (OSError, subprocess.SubprocessError):
        # This Mac may be unable to give the new size. The worker does not keep it.
        row = instance(name)
        if row and row["status"] == "Stopped" and row["memory"] != previous_mib << 20:
            set_memory(name, port, previous_mib)
            progress(f"Worker {name} did not start with the new size and is off. "
                     f"It is back at {previous_mib} MiB for the next start.")
        raise


def prepare(base, files, source, expected_port, resume, *, memory_mib, declared, internet=None):
    """[memory_mib] sizes a new worker. An existing one follows only a [declared] size.
    [internet] is the saved switch, told to the worker once its guest has answered."""
    root, state = files.root, files.state
    shim = None
    if state.exists():
        saved = worker_record(state, base, expected_port)
        name, port = saved["name"], saved["port"]
    else:
        require(not expected_port and not any(root.iterdir()), "missing managed worker record, preserved endpoint")
        shim = guest_shim(base, source)
        name = "masc-fc-" + uuid.uuid4().hex[:12]
        require(instance(name) is None, "another instance owns this name")
        port = worker_port()
        saved = dict(base=str(base), name=name, port=port, installed=False)
        record(state, json.dumps(saved).encode())
    row = instance(name)
    installed = saved["installed"]
    if resume or expected_port:
        require(installed and row is not None, "managed worker missing, preserved configuration")
    ensure_key(files.identity, new=not installed and row is None)
    if not installed and shim is None:
        shim = guest_shim(base, source)
    if row:
        check_instance(row, port)
    payload = None
    if shim is not None:
        report("assets")
        progress("[1/4] Preparing the Firecracker release and Linux kernel")
        progress(f"The Linux worker stays on (2 CPUs, {memory_mib} MiB RAM, 16 GiB disk). "
                 "Guests stop when idle. Use --workspace-pool off to skip automatic setup.")
        cache = directory(directory(base / ".masc/cache") / "firecracker")
        public = public_key(files.identity)
        with ZipFile(sys.argv[0]) as resources:
            payload = bundle(resources, shim, source, public, cache)
            provision = resources.read("workspace-linux.py").decode()
        progress("[2/4] Checking the Debian disk image for the Linux worker")
        report("disk")
        row = prepare_disk(row, cache, name, port, memory_mib)
    elif not resume:
        progress("[1/4] Reusing the installed worker and its guest image")
    require(row is not None, "worker missing, preserved disks and endpoint")
    check_instance(row, port)
    require(row["status"] in ("Stopped", "Running"),
            f"Lima worker {name} is not ready to start. Check its state with limactl list.")
    # A server that starts beside a running worker leaves its guests alone.
    follows = declared and (not resume or row["status"] == "Stopped")
    previous_mib = row["memory"] >> 20
    if follows and row["memory"] != memory_mib << 20:
        with phase(f"[2/4] Giving the Linux worker {name} {memory_mib} MiB", silent=resume):
            row = resize(row, files, port, memory_mib, installed)
    was_stopped = row["status"] == "Stopped"
    try:
        action = "Starting" if was_stopped else "Connecting to"
        report("worker")
        with phase(f"[2/4] {action} Linux worker {name}", silent=resume):
            if was_stopped:
                power_on(name, port, previous_mib)
            live = instance(name)
            require(live["sshLocalPort"] == port and live["sshAddress"] == HOST, "unexpected Lima SSH address")
        if payload is not None:
            report("image")
            with phase("[3/4] Preparing the guest image in Linux"):
                capture("limactl", "shell", name, "--", "sudo", "-n", "/usr/bin/python3", "-I", "-c",
                        provision, str(answer_seconds), "--provision", str(live["memory"] >> 20),
                        data=payload, worker=name)
        report("identity")
        with phase("[3/4] Checking the worker identity and service", silent=resume):
            host_key(name, port, files.pin, installed)
            if installed and (follows or not resume or was_stopped):
                manage(name, files, "--fit" if follows else "--keep", live["memory"] >> 20)
            ask("limactl", "shell", name, "--", "systemctl", "is-active", "--quiet", "masc-pool.service")
        if not resume:
            report("guest")
            with phase("[4/4] Running a command inside a guest"):
                check_guest(files, port)
            if not installed:
                record(state, json.dumps({**saved, "installed": True}).encode())
            if internet is not None:
                tell_internet(files, port, internet)
        return dict(name=name, port=port)
    except BaseException:
        if was_stopped and not installed:
            try:
                current = instance(name)
                if current and current["status"] == "Running":
                    check_instance(current, port)
                    progress(f"Stopping the incomplete worker {name}. Setup will reuse it.")
                    capture("limactl", "stop", name, quiet=True)
                elif current and current["status"] == "Stopped":
                    progress(f"Worker {name} is already stopped. Setup will reuse it.")
                else:
                    progress(f"Could not confirm whether {name} stopped. Check its state with limactl list.")
            except (OSError, subprocess.SubprocessError, ValueError, KeyError, TypeError) as error:
                # Surface cleanup trouble without hiding the failed step.
                progress(f"Could not stop {name} ({error}). Check its state with limactl list.")
        raise


def monitor_bundle():
    with ZipFile(sys.argv[0]) as files:
        return files.read("monitor.pyz")


def sample_worker(name):
    from workspace_monitor import command, project
    raw = ask("limactl", "shell", name, "--", "sudo", "-n", "-H", "-u", "masc-pool",
              *command("managed", "masc-pool", answer_seconds), data=monitor_bundle(), quiet=True)
    usage = project(raw, managed=True)
    if "worker_hash" in usage:
        with ZipFile(sys.argv[0]) as files:
            usage["worker_current"] = usage["worker_hash"] == hashlib.sha256(files.read("worker.pyz")).hexdigest()
    return usage


def inspect_worker(base, files, source, expected_port, *, listing=None):
    """Inspect only. No key enrollment, setup, service start or guest connection here."""
    if not supports_nested():
        return dict(state="linux" if sys.platform == "linux" else "unsupported")
    if not shutil.which("limactl"):
        return dict(state="lima_missing")
    version = ask("limactl", "--version", quiet=True).decode()
    match = re.fullmatch(r"limactl version v?(\d+)\.\d+\.\d+[\w.+-]*\s*", version)
    if not match or int(match[1]) < 2:
        return dict(state="lima_version")
    root = worker_directory(base, files, create=False, optional=True)
    try:
        guest_shim(base, source)
        local_shim = True
    except (OSError, Refused):
        local_shim = False
    result = dict(local_shim=local_shim)
    if root is None:
        return dict(result, state="missing" if expected_port else "empty")
    path = files.state
    if not os.path.lexists(path):
        return dict(result, state="missing" if expected_port or any(root.iterdir()) else "empty")
    saved = worker_record(path, base, expected_port)
    name, port = saved["name"], saved["port"]
    result.update(name=name)
    if not saved["installed"]:
        return dict(result, state="missing" if expected_port else "incomplete")
    row = instance(name) if listing is None else next((v for v in listing if v["name"] == name), None)
    if row is None:
        return dict(result, state="missing")
    check_instance(row, port)
    for key in ("cpus", "memory", "disk"):
        require(type(row[key]) is int and 0 < row[key] < 2**53, "invalid Linux worker size")
        result[key] = row[key]
    if row["status"] == "Stopped":
        return dict(result, state="stopped")
    if row["status"] != "Running":
        return dict(result, state="transition")
    require(row["sshLocalPort"] == port and row["sshAddress"] == HOST, "unexpected Lima SSH address")
    host_key(name, port, files.pin, installed=True)
    service = ask("limactl", "shell", name, "--", "systemctl", "show",
                  "--property=LoadState", "--property=ActiveState", "masc-pool.service", quiet=True).splitlines()
    if b"LoadState=loaded" in service:
        if b"ActiveState=active" in service:
            return dict(result, state="running", usage=sample_worker(name))
        if b"ActiveState=inactive" in service or b"ActiveState=failed" in service:
            return dict(result, state="unavailable", reason="service")
    return dict(result, state="unavailable", reason="sample")


def inspect_fleet(base, files, source, expected_port, request):
    # Only --inspect receives this server-owned catalog. Mutations still
    # require an independent reading of the single managed service.
    from workspace_monitor import linked
    managed = request.get("managed", True)
    endpoints = [ep for ep in request.get("local", []) if ep["port"] != expected_port]
    listing = None
    if endpoints and supports_nested() and shutil.which("limactl"):
        try:
            listing = [json.loads(line) for line in ask("limactl", "list", "--format", "json", quiet=True).splitlines()]
        except (OSError, ValueError, subprocess.SubprocessError):
            return dict(state="unavailable" if managed else "operator", reason="catalog", linked=None)
    try:
        view = (inspect_worker(base, files, source, expected_port, listing=listing)
                if managed else dict(state="operator"))
    except (subprocess.TimeoutExpired, TimeoutError):
        view = dict(state="unavailable", reason="timeout")
    except (OSError, subprocess.SubprocessError):
        view = dict(state="unavailable", reason="ssh")
    except (ValueError, KeyError, TypeError):
        view = dict(state="unavailable", reason="sample")
    if listing is not None:
        # A managed worker that hangs has not used up the time of the others.
        view["linked"] = linked(base, endpoints, listing, view.get("name"), monitor_bundle(), within=answer_seconds)
    return view


def attach_terminal(base, files, source, port, worker, keeper, generation):
    """Recheck the managed record under the setup lock. Never prepare or start a worker."""
    require(1024 <= port <= 65535 and re.fullmatch(r"[A-Za-z0-9_.-]{1,128}", keeper)
            and keeper not in (".", "..", ".install") and re.fullmatch("[a-f0-9]{32}", generation),
            "invalid terminal target")
    view = inspect_worker(base, files, source, port)
    require(view["state"] == "running" and view["name"] == worker, "worker changed")
    usage = view["usage"]
    require(usage.get("worker_current") is True and usage["shim_source"] == source,
            "the managed service and guest must match this build")
    require(any(g["keeper"] == keeper and g["state"] == "running" and g.get("generation") == generation
                and "users" in g and not g.get("terminal") for g in (usage["guests"] or [])),
            "the selected workspace is no longer available")
    ensure_key(files.identity, new=False)
    args = ssh_command(files, port, f"masc-workspace {keeper} terminal {generation}", interactive=True)
    # No subprocess shell, stdin inspection or reconnection. The lock is
    # close-on-exec. The worker pins the boot under its own scheduler lock.
    os.execv(args[0], args)


def tell_internet(files, port, wanted):
    """The worker applies the change before it answers."""
    report("worker")
    try:
        ask(*ssh_command(files, port, "masc-internet " + wanted), quiet=True)
    except subprocess.CalledProcessError as error:
        # A worker from before the switch gives its guests no way out.
        if wanted != "off" or error.returncode != UNKNOWN_REQUEST:
            raise


def turn_internet(base, files, port, wanted):
    require(1024 <= port <= 65535, "select a managed worker first")
    name = worker_record(files.state, base, port)["name"]
    ensure_key(files.identity, new=False)
    tell_internet(files, port, wanted)
    return dict(name=name, port=port)


def update_shim(base, files, source, expected_port, *, worker=False):
    """Only an existing, pinned and idle worker may change its configured guest binary."""
    require(1024 <= expected_port <= 65535, "select a managed worker before updating")
    report("identity")
    snapshot = inspect_worker(base, files, source, expected_port)
    require(snapshot["state"] == "running" and snapshot["local_shim"], "worker or matching local shim unavailable")
    name, usage = snapshot["name"], snapshot["usage"]
    previous = usage["shim_source"]
    if worker:
        require(usage.get("worker_current") is False, "service change unavailable, refresh and try again")
    else:
        require(previous != source, "worker already uses this source")
    report("idle")
    require(usage["guests"] == [], "wait for all workspace guests to finish")
    ensure_key(files.identity, new=False)
    data = io.BytesIO()
    with ZipFile(sys.argv[0]) as resources, ZipFile(data, "w") as payload:
        payload.writestr("key", public_key(files.identity))
        payload.writestr("previous", previous)
        payload.writestr("source", source)
        payload.writestr("shim", guest_shim(base, source))
        for part in ("workspace-image.py", "build-rootfs.sh", "masc-init"):
            payload.writestr(part, resources.read(part))
        if worker:
            payload.writestr("worker.pyz", resources.read("worker.pyz"))
            payload.writestr("previous_worker", usage["worker_hash"])
    report("updating")
    try:
        change_linux(name, data.getvalue(), "--update-worker" if worker else "--update-shim")
    except subprocess.CalledProcessError as failure:
        # A lost connection can leave the unit running. A fresh sample by itself
        # cannot distinguish that case from a completed restoration.
        if failure.stdout == b"masc-pool-previous-service-ready-v1\n" and usage.get("worker_hash"):
            restored = inspect_worker(base, files, source, expected_port)
            if (restored["state"] == "running" and restored["name"] == name
                    and restored["usage"]["shim_source"] == previous
                    and (usage.get("scheduler") is None or restored["usage"].get("scheduler") is not None)
                    and restored["usage"].get("worker_hash") == usage["worker_hash"]):
                report("restored")
        raise
    verified = inspect_worker(base, files, source, expected_port)
    require(verified["state"] == "running" and verified["name"] == name
            and verified["usage"]["shim_source"] == source, "worker update unconfirmed")
    if worker:
        require(verified["usage"].get("worker_current") is True and verified["usage"].get("scheduler") is not None,
                "updated workspace service did not report its scheduler")
    report("guest")
    check_guest(files, expected_port)
    return dict(name=name, port=expected_port)


def main():
    global events, answer_seconds
    parser = argparse.ArgumentParser()
    parser.add_argument("--base-path", type=Path, required=True)
    parser.add_argument("--worker-files", type=Path, nargs=3, required=True, metavar=("RECORD", "KEY", "PIN"))
    parser.add_argument("--source", required=True)
    parser.add_argument("--answer-timeout-sec", type=float, required=True)
    parser.add_argument("--expected-port", type=int, default=0)
    parser.add_argument("--expected-record")
    parser.add_argument("--memory-mib", type=int)
    parser.add_argument("--declared-memory", action="store_true")
    parser.add_argument("--saved-internet", choices=("on", "off"))
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--resume", action="store_true")
    mode.add_argument("--inspect", action="store_true")
    mode.add_argument("--events", action="store_true")
    mode.add_argument("--update-shim", action="store_true")
    mode.add_argument("--update-worker", action="store_true")
    mode.add_argument("--internet", choices=("on", "off"))
    mode.add_argument("--terminal", nargs=3, metavar=("WORKER", "KEEPER", "GENERATION"))
    args = parser.parse_args()
    answer_seconds = args.answer_timeout_sec
    os.umask(0o077)
    base = args.base_path.resolve(strict=True)
    files = worker_files(base, args.worker_files)
    if args.inspect:
        raw = "" if sys.stdin.isatty() else sys.stdin.read()
        print(json.dumps(inspect_fleet(base, files, args.source, args.expected_port, json.loads(raw or "{}"))))
        return
    events = args.events or args.update_shim or args.update_worker or args.internet is not None
    report("preflight")
    require(supports_nested(), "this Mac does not support nested Apple virtualization")
    require(shutil.which("limactl"), "install Lima 2 or later to prepare a Linux worker")
    require(not args.resume or 1024 <= args.expected_port <= 65535, "resume requires an installed port")
    root = worker_directory(base, files, create=not (args.resume or args.update_shim or args.update_worker
                                                     or args.internet or args.terminal))
    fd = os.open(root, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        try:
            lock = fcntl.LOCK_SH if args.terminal else fcntl.LOCK_EX
            fcntl.flock(fd, lock | fcntl.LOCK_NB)
        except BlockingIOError as error:
            report("busy")
            raise Refused("worker setup or resume is already running") from error
        if args.expected_record is not None:
            # Check again under the same lock as setup. Even a replacement
            # on the same port must not inherit the previous confirmation.
            current = (hashlib.sha256(owned(files.state, private=True)).hexdigest()
                       if os.path.lexists(files.state) else "absent")
            if args.expected_record != current:
                report("replaced")
                raise Refused("managed worker changed since review, refresh and try again")
        if args.terminal:
            require(args.expected_record is not None, "missing worker precondition")
            return attach_terminal(base, files, args.source, args.expected_port, *args.terminal)
        if args.internet:
            result = turn_internet(base, files, args.expected_port, args.internet)
        elif args.update_shim or args.update_worker:
            result = update_shim(base, files, args.source, args.expected_port, worker=args.update_worker)
        else:
            require(args.memory_mib, "missing worker memory")
            result = prepare(base, files, args.source, args.expected_port, args.resume,
                             memory_mib=args.memory_mib, declared=args.declared_memory, internet=args.saved_internet)
        print(json.dumps(result))
    finally:
        os.close(fd)


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        sys.exit(f"worker setup failed at {Path(error.cmd[0]).name} (exit {error.returncode})")
    except subprocess.TimeoutExpired as error:
        sys.exit(f"worker setup timed out at {Path(error.cmd[0]).name}")
    except (OSError, ValueError, KeyError, TypeError, tarfile.TarError) as error:
        sys.exit(f"worker setup failed: {error}")
