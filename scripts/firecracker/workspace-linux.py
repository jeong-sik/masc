"""Provision the MASC-owned Lima guest. This program never runs on the Mac."""

from io import BytesIO
from hashlib import md5, sha256
import json
import math
import os
from pathlib import Path
import platform
import pwd
import re
import select
import stat
import subprocess
import sys
import tempfile
import time
import tomllib
from zipfile import ZipFile

ROOT = Path("/opt/masc-pool")
USER = "masc-pool"
HOME = Path("/home") / USER
SERVICE = Path("/etc/systemd/system/masc-pool.service")
STATE = HOME / "state"
# How long the service or a guest may leave a question without an answer. The
# Mac says it. What this program does itself has no limit.
answer_seconds = None
# What Linux and the workspace service keep for themselves. Guests split the rest.
LINUX_MIB = 1024
PATH = f"{ROOT}:/usr/sbin:/usr/bin:/sbin:/bin"
IMAGE_FILES = ("workspace-image.py", "masc-init", "build-rootfs.sh")
ASSETS = ("kernel", "firecracker", "worker.pyz", "shim", *IMAGE_FILES)
# What the worker itself runs. workspace-image.py names what a guest has.
PACKAGES = ("e2fsprogs", "kmod", "mmdebstrap", "python3", "uidmap")


def run(*argv):
    subprocess.run(argv, check=True, stdin=subprocess.DEVNULL)


def progress(message):
    print(f"    Linux  {message}", file=sys.stderr, flush=True)


def write_new(path, data, mode, *, refresh=False):
    if os.path.lexists(path):
        if protected(path) == data:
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
    parent = os.open(path.parent, os.O_DIRECTORY | os.O_RDONLY)
    try:
        os.fsync(parent)
    finally:
        os.close(parent)


def service_definition():
    return f"""[Unit]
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
""".encode()


def identities(bundle):
    key = bundle.read("key").decode("ascii")
    if not re.fullmatch(r"ssh-ed25519 [A-Za-z0-9+/=]+", key):
        raise ValueError("invalid server public key")
    source = bundle.read("source").decode("ascii")
    if not re.fullmatch(r"(?:[a-f0-9]{40}|[a-f0-9]{64})/clean", source):
        raise ValueError("missing clean guest source identity")
    return key, source


def image_reference(bundle):
    # Named after the files that make the image. The same files keep their
    # image, and an update that is tried again finds the one it built.
    # The kernel comes with the first setup. An update does not send it, so a
    # change to it has to add that here first: a worker already set up would
    # keep its kernel.
    digests = b"".join(sha256(bundle.read(name)).digest() for name in IMAGE_FILES)
    return f"masc-workspace:arm64-{sha256(digests).hexdigest()}"


def install_packages():
    """Bring the worker to PACKAGES, on its first setup and when a later release adds one."""
    known = subprocess.run(["dpkg-query", "--show", "--showformat=${db:Status-Status}\\n", *PACKAGES],
                           stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    if known.returncode == 0 and set(known.stdout.split()) == {"installed"}:
        return
    # Only this dedicated Debian VM is modified. Use signed Debian packages.
    os.environ["DEBIAN_FRONTEND"] = "noninteractive"
    progress("Getting signed Debian package lists")
    # Do not fetch source indexes or translated descriptions on the operator's
    # first installation.
    apt = ("apt-get", "-q", "-o", "Acquire::Retries=3", "-o", "Acquire::Languages=none",
           "-o", "Acquire::IndexTargets::deb-src::Sources::DefaultEnabled=false")
    # stdout belongs to the receipt that the Mac reads. Errors go to stderr.
    quiet = dict(check=True, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL)
    subprocess.run([*apt, "update", "-o", "APT::Update::Error-Mode=any"], **quiet)
    progress("Installing the tools that build a guest image")
    subprocess.run([*apt, "-y", "install", "--no-install-recommends", *PACKAGES], **quiet)


def shares(memory_mib, guests):
    """All guests together and one of them, in a worker of [memory_mib]."""
    guest = (memory_mib - LINUX_MIB) // guests
    if guest < 1:
        raise ValueError("the worker has no memory left for guests")
    return guest * guests, guest


def prepare(bundle, memory_mib):
    key, source = identities(bundle)
    cpus, guest_cpus = 2, 1
    guests_mib, guest_mib = shares(memory_mib, cpus // guest_cpus)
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
    install_packages()
    try:
        pwd.getpwnam(USER)
    except KeyError:
        run("useradd", "--create-home", "--user-group", "--home-dir", HOME,
            "--shell", "/bin/sh", "--groups", "kvm", USER)
    account = pwd.getpwnam(USER)
    if (account.pw_uid == 0 or account.pw_gid == 0 or Path(account.pw_dir) != HOME
            or account.pw_shell != "/bin/sh" or HOME.lstat().st_uid != account.pw_uid):
        raise ValueError("unexpected worker account")
    reference = image_reference(bundle)
    progress("Building the guest image")
    run("runuser", "-u", USER, "--", "env", f"PATH={PATH}", "/usr/bin/python3", "-I",
        ROOT / "workspace-image.py", reference)
    write_new(ROOT / "compute.toml", f"""worker_id = "masc-workspace"
keepers = []
state_dir = "{STATE}"
shim_path = "{HOME}/masc-exec-shim"
shim_source = "{source}"
max_cpus = {cpus}
max_memory_mib = {guests_mib}
max_queued = 4
answer_timeout_sec = {math.ceil(answer_seconds)}
[profiles.offline]
image = "{reference}"
cpus = {guest_cpus}
memory_mib = {guest_mib}
work_size = "2g"
timeout_sec = 120
[workspace_pool]
profile = "offline"
work_size = "2g"
idle_sec = 30
""".encode(), 0o644, refresh=True)
    write_new(SERVICE, service_definition(), 0o644)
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


def protected(path):
    info = path.lstat()
    if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid()
            or info.st_nlink != 1 or info.st_mode & 0o022):
        raise ValueError(f"unexpected ownership of {path.name}")
    return path.read_bytes()


def replacement(before, previous, source, image, *, worker=False):
    # Only the guest binary, the image it runs in and how long a guest may
    # take to answer may change, even on later upgrades.
    cfg = tomllib.loads(before.decode())
    first, second = ROOT / "shim-a", ROOT / "shim-b"
    old_path = cfg["shim_path"]
    if (cfg["worker_id"] != "masc-workspace" or cfg["keepers"] != [] or cfg["state_dir"] != str(STATE)
            or cfg["workspace_pool"]["profile"] != "offline" or "workspaces" in cfg
            or old_path not in (str(HOME / "masc-exec-shim"), str(first), str(second))
            or not re.fullmatch(r"(?:[a-f0-9]{40}|[a-f0-9]{64})/clean", previous)
            or cfg["shim_source"] != previous or (not worker and previous == source)):
        raise ValueError("workspace service settings changed")
    # An image that MASC made follows the build. One that the operator named stays.
    if not re.fullmatch(r"masc-workspace:arm64-(?:[a-f0-9]{40}|[a-f0-9]{64})", cfg["profiles"]["offline"]["image"]):
        image = cfg["profiles"]["offline"]["image"]
    target = second if old_path == str(first) else first
    text = before.decode()
    for table, field, value in ((cfg, "shim_path", str(target)), (cfg, "shim_source", source),
                                (cfg["profiles"]["offline"], "image", image)):
        text, matches = re.subn(rf'^{field} = "{re.escape(table[field])}"$', f'{field} = "{value}"', text, flags=re.M)
        if matches != 1:
            raise ValueError("unexpected managed service layout")
        table[field] = value
    if worker:
        # It comes with the service that reads it. Older ones refuse it.
        cfg["answer_timeout_sec"] = math.ceil(answer_seconds)
        text = re.sub(r"^answer_timeout_sec = \d+\n", "", text, flags=re.M)
        text = re.sub(r"^(shim_source = .*\n)", rf"\1answer_timeout_sec = {cfg['answer_timeout_sec']}\n",
                      text, flags=re.M)
    if tomllib.loads(text) != cfg:
        raise ValueError("refusing unrelated service changes")
    return target, text.encode()


def sized(before, memory_mib):
    # An operator's split into CPUs stays. Only the two memory fields follow
    # the size of the worker.
    cfg = tomllib.loads(before.decode())
    profile = cfg["profiles"]["offline"]
    if cfg["worker_id"] != "masc-workspace" or cfg["workspace_pool"]["profile"] != "offline":
        raise ValueError("workspace service settings changed")
    guests_mib, guest_mib = shares(memory_mib, cfg["max_cpus"] // profile["cpus"])
    text = before.decode()
    for table, field, value in ((cfg, "max_memory_mib", guests_mib), (profile, "memory_mib", guest_mib)):
        text, matches = re.subn(rf"^{field} = {table[field]}$", f"{field} = {value}", text, flags=re.M)
        if matches != 1:
            raise ValueError("unexpected managed service layout")
        table[field] = value
    if tomllib.loads(text) != cfg:
        raise ValueError("refusing unrelated service changes")
    return text.encode()


def stage(path, shim, account):
    # The launcher reads as the service user. Never open a writable file
    # from that user's home as root or overwrite the configured slot.
    with path.open("xb") as out:
        out.write(shim)
        out.flush()
        os.fchown(out.fileno(), account.pw_uid, account.pw_gid)
        os.fchmod(out.fileno(), 0o500)
        os.fsync(out.fileno())


def service_state():
    raw = subprocess.check_output(["systemctl", "show", "--all", SERVICE.name,
                                   "--property=FragmentPath,DropInPaths,NeedDaemonReload,ActiveState,MainPID"],
                                  stdin=subprocess.DEVNULL, text=True)
    state = dict(line.split("=", 1) for line in raw.splitlines())
    if (state["FragmentPath"] != str(SERVICE) or state["DropInPaths"] or state["NeedDaemonReload"] != "no"):
        raise ValueError("unexpected workspace service unit")
    return state["ActiveState"], int(state["MainPID"])


def drain():
    # compute-serve closes admission and waits for outstanding channels and
    # syncfs. Never signal its VMMs, not even if a channel raced the idle check.
    state, pid = service_state()
    if state != "active" or pid <= 1:
        raise ValueError("workspace service is not running")
    fd = os.pidfd_open(pid)
    try:
        if service_state() != (state, pid):
            raise ValueError("workspace service changed")
        run("systemctl", "kill", "--kill-whom=main", "--signal=TERM", SERVICE.name)
        select.select([fd], [], [])
    finally:
        os.close(fd)
    # systemd may not have reaped its child yet. An early start request
    # could otherwise be mistaken for a no-op on the draining unit.
    while True:
        phase, current = service_state()
        if phase in ("inactive", "failed"):
            return
        if current not in (0, pid) or phase not in ("active", "deactivating"):
            raise ValueError("workspace service restarted externally")
        time.sleep(0.1)


def wait_ready(*, deadline=None):
    if deadline is None:
        deadline = time.monotonic() + answer_seconds
    while not (STATE / "pool.sock").is_socket():
        # systemd starts it again after a failure, and then neither is its state.
        if service_state()[0] in ("inactive", "failed"):
            raise ValueError("workspace service stopped")
        if time.monotonic() >= deadline:
            raise TimeoutError("workspace pool did not start")
        time.sleep(0.2)
    run("systemctl", "is-active", "--quiet", SERVICE.name)


def worker_output(account, *args, timeout, original=None, request=None):
    # Own the client holding the workspace socket directly. On timeout
    # check_output kills and reaps that client before rollback drains the
    # service. Killing a runuser parent alone could leave its child connected.
    env = {"PATH": PATH, "HOME": str(HOME), "USER": USER, "LOGNAME": USER}
    if original is not None:
        env["SSH_ORIGINAL_COMMAND"] = original
    return subprocess.check_output(
        ["/usr/bin/python3", "-I", "-B", ROOT / "worker.pyz", *args],
        user=account.pw_uid, group=account.pw_gid, extra_groups=(), env=env,
        timeout=timeout, **({"input": request} if request is not None else {"stdin": subprocess.DEVNULL}),
    )


def operator_reply(account, operation, *, timeout, **arguments):
    request = dict(worker="masc-workspace", operation=operation, arguments=arguments)
    report = json.loads(worker_output(account, "compute-operator", STATE, timeout=timeout,
                                      request=json.dumps(request).encode() + b"\n"))
    if report.get("ok") is not True or not isinstance(report.get("result"), dict):
        raise ValueError("workspace service did not answer the operator request")
    return report["result"]


def confirm_previous_service(account, deadline):
    # A failed daemon can leave pool.sock behind. Retry only the read from
    # the operator socket, within the deadline that its start had.
    pause = 0.2
    while (remaining := deadline - time.monotonic()) > 0:
        try:
            operator_reply(account, "workspace_activity", timeout=remaining)
        except subprocess.SubprocessError:
            time.sleep(min(pause, max(0, deadline - time.monotonic())))
            pause = min(pause * 2, 2)
        else:
            if time.monotonic() < deadline:
                return
            break
    raise TimeoutError("previous service did not confirm readiness")


def prove_guest(account, source, *, worker=False):
    # A running service alone cannot prove compatibility with an older
    # worker and rootfs. Use the same fixed probe channel as a Keeper.
    response = worker_output(account, "workspace-pool-request", STATE,
                             original="masc-workspace .install probe", timeout=answer_seconds)
    ready, _, body = response.partition(b"\n")
    answer = json.loads(body)
    if ready != b"ready" or answer["source_identity"] != source:
        raise ValueError("the guest did not confirm the new executable")
    if worker:
        if "masc-workspace-ticket-v1" not in answer.get("capabilities", []):
            raise ValueError("updated workspace transport did not confirm correlation")
        report = operator_reply(account, "workspace_overview", timeout=answer_seconds, profile="offline")
        if not isinstance(report.get("capacity"), dict):
            raise ValueError("updated workspace service did not report capacity")


def activate(config, before, after, account, source, *, service=None):
    # Prepare a durable rollback file while the old service is still up.
    # Restoring it by rename does not require allocating a replacement.
    backup = ROOT / "compute.previous.toml"
    write_new(backup, before, 0o644, refresh=True)
    package = ROOT / "worker.pyz"
    saved = ROOT / "worker.previous.pyz"
    if service is not None:
        write_new(saved, service[0], 0o644, refresh=True)
    drain()
    try:
        if protected(config) != before or (service is not None and protected(package) != service[0]):
            raise ValueError("workspace settings changed during handoff")
        if service is not None:
            write_new(package, service[1], 0o644, refresh=True)
        write_new(config, after, 0o644, refresh=True)
        run("systemctl", "start", SERVICE.name)
        wait_ready()
        prove_guest(account, source, worker=service is not None)
    except Exception:
        restored = False
        try:
            restore_config = protected(config) == after and protected(backup) == before
            restore_worker = (service is not None and protected(package) == service[1]
                              and protected(saved) == service[0])
            if restore_config or restore_worker:
                if service_state()[0] == "active":
                    drain()
                # Recheck both files after waiting for any active channels.
                if (restore_worker and service is not None and protected(package) == service[1]
                        and protected(saved) == service[0]):
                    saved.replace(package)
                    restored = True
                if restore_config and protected(config) == after and protected(backup) == before:
                    backup.replace(config)
                    restored = True
        finally:
            # Make a start attempt even after an I/O failure during
            # recovery. Never overwrite an intervening operator edit.
            try:
                run("systemctl", "reset-failed", SERVICE.name)
            finally:
                run("systemctl", "start", SERVICE.name)
                deadline = time.monotonic() + answer_seconds
                wait_ready(deadline=deadline)
        # Only our own completed rollback can emit the receipt. Preserve
        # the non-zero exit, including when the old service came back.
        def previous_files():
            return protected(config) == before and (service is None or protected(package) == service[0])

        if restored and previous_files():
            confirm_previous_service(account, deadline)
            if previous_files():
                print("masc-pool-previous-service-ready-v1", flush=True)
        raise


def owned_account(key):
    account = pwd.getpwnam(USER)
    root = ROOT.lstat()
    if (not stat.S_ISDIR(root.st_mode) or root.st_uid != os.geteuid() or root.st_mode & 0o022
            or not account.pw_uid or not account.pw_gid or Path(account.pw_dir) != HOME
            or protected(ROOT / "owner") != key.encode() or protected(SERVICE) != service_definition()):
        raise ValueError("unexpected worker owner or service")
    return account


def running_guests(account):
    scope = md5(os.fsencode(STATE / "workspaces"), usedforsecurity=False).hexdigest()
    return json.loads(worker_output(account, "list", "--workspace", scope, timeout=answer_seconds))


def open_service():
    """Start the service unless it runs. An earlier change can have stopped after closing it."""
    run("systemctl", "reset-failed", SERVICE.name)
    run("systemctl", "start", SERVICE.name)
    wait_ready()


def close_resized(account, memory_mib):
    """Give the next guests their part of [memory_mib] and leave the service closed.

    The service must be open: only then has it settled what an interrupted
    run left behind, so that an empty list means that no guest runs.
    """
    config = ROOT / "compute.toml"
    before = protected(config)
    after = sized(before, memory_mib)
    if running_guests(account) != []:
        raise ValueError("workspace busy")
    drain()
    if protected(config) != before:
        raise ValueError("workspace settings changed during resize")
    write_new(config, after, 0o644, refresh=True)


def fit(account, memory_mib, *, keep):
    """Split a worker of [memory_mib]. [keep] leaves any split the worker can hold."""
    before = protected(ROOT / "compute.toml")
    if keep:
        fits = tomllib.loads(before.decode())["max_memory_mib"] <= memory_mib - LINUX_MIB
    else:
        fits = sized(before, memory_mib) == before
    if not fits:
        close_resized(account, memory_mib)
        open_service()


def add_image(bundle, reference):
    """Build the image beside the one in use. The service takes it up when it starts again."""
    for name in IMAGE_FILES:
        write_new(ROOT / name, bundle.read(name), 0o644, refresh=True)
    install_packages()
    # The Mac reads stdout for the receipt of a restored service, nothing else.
    subprocess.run(["runuser", "-u", USER, "--", "env", f"PATH={PATH}", "/usr/bin/python3", "-I",
                    ROOT / "workspace-image.py", "--image-only", reference],
                   check=True, stdin=subprocess.DEVNULL, stdout=sys.stderr)


def update_shim(bundle, *, worker=False):
    key, source = identities(bundle)
    previous = bundle.read("previous").decode("ascii")
    shim = bundle.read("shim")
    account = owned_account(key)
    if (shim[:6] != b"\x7fELF\x02\x01" or shim[18:20] != b"\xb7\x00"
            or set(re.findall(rb"MASC_SOURCE_IDENTITY=([^;]{1,160});", shim)) != {source.encode()}):
        raise ValueError("unexpected guest executable")
    config = ROOT / "compute.toml"
    before = protected(config)
    reference = image_reference(bundle)
    target, after = replacement(before, previous, source, reference, worker=worker)
    service = None
    if worker:
        old_package = protected(ROOT / "worker.pyz")
        candidate_package = bundle.read("worker.pyz")
        if (sha256(old_package).hexdigest() != bundle.read("previous_worker").decode("ascii")
                or candidate_package == old_package):
            raise ValueError("workspace service changed before update")
        service = old_package, candidate_package
    if tomllib.loads(after.decode())["profiles"]["offline"]["image"] == reference:
        add_image(bundle, reference)
    with tempfile.TemporaryDirectory(dir=ROOT) as directory:
        candidate = Path(directory) / "shim"
        stage(candidate, shim, account)
        if running_guests(account) != [] or protected(config) != before:
            raise ValueError("workspace busy or settings changed")
        candidate.replace(target)
        activate(config, before, after, account, source, service=service)


def main():
    global answer_seconds
    if os.getuid() != 0 or os.geteuid() != 0 or platform.system() != "Linux" or platform.machine() != "aarch64":
        raise ValueError("requires a dedicated ARM Linux worker")
    if not Path("/dev/kvm").is_char_device():
        raise ValueError("nested KVM unavailable")
    os.environ["PATH"] = "/usr/sbin:/usr/bin:/sbin:/bin"
    os.umask(0o022)
    seconds, *operation = sys.argv[1:]
    answer_seconds = float(seconds)
    with ZipFile(BytesIO(sys.stdin.buffer.read())) as bundle:
        match operation:
            case ["--provision", memory_mib]:
                prepare(bundle, int(memory_mib))
                wait_ready()
            case ["--update-shim" | "--update-worker" as change]:
                update_shim(bundle, worker=change == "--update-worker")
            case ["--close" | "--fit" | "--keep" as change, memory_mib]:
                account = owned_account(bundle.read("key").decode("ascii"))
                open_service()
                if change == "--close":
                    close_resized(account, int(memory_mib))
                else:
                    fit(account, int(memory_mib), keep=change == "--keep")
            case _:
                raise ValueError("unknown worker operation")


if __name__ == "__main__":
    main()
