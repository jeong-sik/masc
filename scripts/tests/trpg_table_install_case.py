"""A MASC workspace and a copy of the repository's trpg-table package, for the installer tests."""

import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import tomllib
import unittest

REPO = Path(__file__).resolve().parents[2]
SCRIPTS = REPO / "scripts"
SCRIPT = SCRIPTS / "install-trpg-table.py"


sys.path.insert(0, str(SCRIPTS / "lib"))
from trpg_table_package import PLAYER_SKILL, digest_of, imported_modules, package_files  # noqa: E402

__all__ = ["ADDONS", "InstallCase", "PLAYER_SKILL", "digest_of", "imported_modules", "package_files"]

ADDONS = REPO / "addons"


class InstallCase(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name).resolve()
        # A copy of the repository's package, script and their modules, so a test can change the package.
        self.repo = self.root / "repo"
        shutil.copytree(ADDONS / "trpg-table", self.repo / "addons" / "trpg-table",
                        ignore=shutil.ignore_patterns("__pycache__"))
        # Mirror the source directory. The installer's import walk decides
        # which of the shared modules reach the published package.
        for shared in ADDONS.glob("*.py"):
            shutil.copyfile(shared, self.repo / "addons" / shared.name)
        (self.repo / "scripts" / "lib").mkdir(parents=True)
        shutil.copyfile(SCRIPT, self.repo / "scripts" / SCRIPT.name)
        for module in ("trpg_table_package.py", "trpg_table_patch.py"):
            shutil.copyfile(SCRIPTS / "lib" / module, self.repo / "scripts" / "lib" / module)
        self.base = self.root / "workspace"
        self.workspace = self.base / ".masc"
        self.config = self.workspace / "config"
        self.config.mkdir(parents=True)
        self.env = dict(os.environ)

    def keeper(self, name: str) -> None:
        (self.config / "keepers").mkdir(exist_ok=True)
        (self.config / "keepers" / f"{name}.toml").write_text('[keeper]\nactivation_mode = "manual"\n',
                                                             encoding="utf-8")

    def run_script(self, *arguments: str, base: Path | None = None) -> subprocess.CompletedProcess[str]:
        return subprocess.run([sys.executable, "-B", str(self.repo / "scripts" / SCRIPT.name), "--base-path",
                               str(self.base if base is None else base), *arguments],
                              capture_output=True, text=True, env=self.env, timeout=60)

    def declaration(self) -> tuple[Path, dict[str, object]]:
        path = self.config / "lane-addons" / "trpg-table.toml"
        return path, tomllib.loads(path.read_text(encoding="utf-8"))

    def written(self) -> list[str]:
        return sorted(path.relative_to(self.base / ".masc").as_posix() for path in (self.base / ".masc").rglob("*")
                      if path.is_file() and "keepers" not in path.parts)
