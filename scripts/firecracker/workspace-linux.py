"""Provision the MASC-owned Lima guest. This program never runs on the Mac."""

from io import BytesIO
import os
from pathlib import Path
import platform
import pwd
import re
import subprocess
import sys
import tempfile
import time
from zipfile import ZipFile

ROOT = Path("/opt/masc-pool")
USER = "masc-pool"
HOME = Path("/home") / USER
SERVICE = Path("/etc/systemd/system/masc-pool.service")
STATE = HOME / "state"
PATH = f"{ROOT}:/usr/sbin:/usr/bin:/sbin:/bin"
ASSETS = ("kernel", "firecracker", "worker.pyz", "shim", "workspace-image.py", "masc-init", "build-rootfs.sh")


def run(*argv):
    subprocess.run(argv, check=True, stdin=subprocess.DEVNULL)


def progress(message):
    print(f"    Linux  {message}", file=sys.stderr, flush=True)


def write_new(path, data, mode, *, refresh=False):
    if path.is_symlink() or (path.exists() and (
            not path.is_file() or path.stat().st_uid != 0 or path.stat().st_nlink != 1
            or path.stat().st_mode & 0o022)):
        raise ValueError(f"unsafe {path.name}")
    if path.exists():
        if path.read_bytes() == data:
            return
        if not refresh:
            raise ValueError(f"refusing to replace {path.name}")
    with tempfile.TemporaryDirectory(dir=path.parent) as directory:
        staged = Path(directory) / path.name
        with staged.open("xb") as output:
            output.write(data)
            os.fchmod(output.fileno(), mode)
            output.flush()
            os.fsync(output.fileno())
        staged.replace(path)


def prepare(bundle):
    key = bundle.read("key").decode("ascii")
    if not re.fullmatch(r"ssh-ed25519 [A-Za-z0-9+/=]+", key):
        raise ValueError("invalid server public key")
    source = bundle.read("source").decode("ascii")
    if not re.fullmatch(r"(?:[a-f0-9]{40}|[a-f0-9]{64})/clean", source):
        raise ValueError("missing clean guest source identity")
    if not ROOT.exists():
        if SERVICE.exists() or HOME.exists():
            raise ValueError("another worker already exists")
        try:
            pwd.getpwnam(USER)
        except KeyError:
            pass
        else:
            raise ValueError("worker account already exists")
        ROOT.mkdir(mode=0o755)
        write_new(ROOT / "owner", key.encode(), 0o644)
    if ROOT.is_symlink() or ROOT.stat().st_uid or (ROOT / "owner").read_text() != key:
        raise ValueError("the worker belongs to a different installation")
    # Older Lima releases recreate the cloud-init instance ID at each boot.
    # Keep this VM's own first-boot keys. Never put keys in a shared image.
    write_new(Path("/etc/cloud/cloud.cfg.d/99_masc_keep_host_keys.cfg"), b"ssh_deletekeys: false\n", 0o644)
    for name in ASSETS:
        write_new(ROOT / name, bundle.read(name), 0o755 if name == "firecracker" else 0o644,
                  refresh=True)
    # Only this dedicated Debian VM is modified. Use signed Debian packages.
    os.environ["DEBIAN_FRONTEND"] = "noninteractive"
    packages = ["git", "ripgrep", "iproute2", "e2fsprogs", "curl", "python3", "kmod"]
    progress("Getting signed Debian package lists")
    # The guest needs only binary packages. Do not fetch source indexes or
    # translated descriptions on the operator's first installation.
    apt = ("apt-get", "-q", "-o", "Acquire::Retries=3", "-o", "Acquire::Languages=none",
           "-o", "Acquire::IndexTargets::deb-src::Sources::DefaultEnabled=false")
    run(*apt, "update", "-o", "APT::Update::Error-Mode=any")
    progress("Installing guest tools including Git, ripgrep and Python")
    run(*apt, "-y", "install", "--no-install-recommends", *packages)
    try:
        pwd.getpwnam(USER)
    except KeyError:
        run("useradd", "--create-home", "--user-group", "--home-dir", HOME,
            "--shell", "/bin/sh", "--groups", "kvm", USER)
    account = pwd.getpwnam(USER)
    if (account.pw_uid == 0 or account.pw_gid == 0 or Path(account.pw_dir) != HOME
            or account.pw_shell != "/bin/sh" or HOME.lstat().st_uid != account.pw_uid):
        raise ValueError("unexpected worker account")
    reference = f"masc-workspace:arm64-{source.split('/')[0]}"
    progress("Building the offline guest image")
    run("runuser", "-u", USER, "--", "env", f"PATH={PATH}", "/usr/bin/python3", "-I",
        ROOT / "workspace-image.py", reference)
    write_new(ROOT / "compute.toml", f"""worker_id = "masc-workspace"
keepers = []
state_dir = "{STATE}"
shim_path = "{HOME}/masc-exec-shim"
shim_source = "{source}"
max_cpus = 2
max_memory_mib = 1024
max_queued = 4
[profiles.offline]
image = "{reference}"
cpus = 1
memory_mib = 512
work_size = "2g"
timeout_sec = 120
[workspace_pool]
profile = "offline"
work_size = "2g"
idle_sec = 30
""".encode(), 0o644, refresh=True)
    write_new(SERVICE, f"""[Unit]
Description=MASC Keeper workspace pool
After=local-fs.target

[Service]
User={USER}
Group={USER}
SupplementaryGroups=kvm
Environment=PATH={PATH}
ExecStart=/usr/bin/python3 -I {ROOT}/worker.pyz compute-serve {ROOT}/compute.toml
UMask=0077
NoNewPrivileges=true
ProtectSystem=strict
ReadWritePaths={HOME}
PrivateTmp=true
Restart=on-failure

[Install]
WantedBy=multi-user.target
""".encode(), 0o644)
    # Install the fixed role with the service account's permissions. Root
    # never follows a path or writes a file in the worker's writable home.
    command = f"/usr/bin/python3 -I {ROOT}/worker.pyz workspace-pool-request {STATE}"
    authorized = f'restrict,command="{command}" {key}\n'
    run("runuser", "-u", USER, "--", "/usr/bin/python3", "-I", "-c", """
import os, sys
from pathlib import Path
os.umask(0o077)
ssh = Path.home() / '.ssh'
ssh.mkdir(exist_ok=True)
keys = ssh / 'authorized_keys'
if keys.exists():
    if keys.is_symlink() or keys.read_text() != sys.argv[1]:
        raise ValueError("unexpected existing workspace keys")
else:
    with keys.open("x") as out:
        out.write(sys.argv[1])
""", authorized)
    progress("Starting the workspace service")
    run("systemctl", "daemon-reload")
    run("systemctl", "enable", SERVICE.name)
    run("systemctl", "restart", SERVICE.name)


def main():
    if os.getuid() != 0 or platform.system() != "Linux" or platform.machine() != "aarch64":
        raise ValueError("requires a dedicated ARM Linux worker")
    if not Path("/dev/kvm").is_char_device():
        raise ValueError("nested KVM unavailable")
    os.environ["PATH"] = "/usr/sbin:/usr/bin:/sbin:/bin"
    os.umask(0o022)
    with ZipFile(BytesIO(sys.stdin.buffer.read())) as bundle:
        prepare(bundle)
    deadline = time.monotonic() + 30
    while not (STATE / "pool.sock").is_socket():
        if time.monotonic() >= deadline:
            raise TimeoutError("workspace pool did not start")
        time.sleep(0.2)
    run("systemctl", "is-active", "--quiet", SERVICE.name)


if __name__ == "__main__":
    main()
