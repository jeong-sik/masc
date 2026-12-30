"""Package the host installer and Linux worker into the CLI, without a source checkout at install time."""

from io import BytesIO
from pathlib import Path
import sys
from zipfile import ZIP_DEFLATED, ZIP_STORED, ZipFile, ZipInfo


def archive(files, *, compression=ZIP_STORED):
    buffer = BytesIO()
    with ZipFile(buffer, "w") as output:
        for name, data in sorted(files.items()):
            output.writestr(ZipInfo(name), data, compress_type=compression)
    return buffer.getvalue()


def package():
    root = Path(__file__).resolve().parents[2]
    scripts = root / "scripts/firecracker"
    worker = {path.name: path.read_bytes() for path in (root / "tools/firecracker").glob("*.py")}
    if "__main__.py" not in worker:
        raise ValueError("missing Firecracker worker sources")
    monitor = {name: worker[name] for name in (
        "boot_plan.py", "fc_policy.py", "fc_store.py", "fc_guest.py", "fc_process.py", "fc_monitor.py", "provision.py",
    )}
    monitor["__main__.py"] = (scripts / "workspace-usage.py").read_bytes()
    return archive({
        "__main__.py": (scripts / "workspace-host.py").read_bytes(),
        "worker.pyz": archive(worker),
        "monitor.pyz": archive(monitor, compression=ZIP_DEFLATED),
        **{name: (scripts / name).read_bytes() for name in (
            "workspace-linux.py", "workspace-image.py", "workspace_monitor.py", "build-rootfs.sh", "masc-init",
        )},
    })


if __name__ == "__main__":
    Path(sys.argv[1]).write_bytes(package())
