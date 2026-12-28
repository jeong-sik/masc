"""Exercise the release asset identity check without native release binaries."""

from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest


VERIFIER = Path(__file__).resolve().parents[1] / "verify-release-shim-source.py"
COMMIT = "a" * 40
CLEAN = f"{COMMIT}/clean"
DIRTY = f"{COMMIT}/modified:{'b' * 40}"
OLD = f"{'c' * 40}/clean"
ASSETS = (
    "masc-macos-arm64",
    "masc-linux-x64",
    "masc-linux-arm64",
    "masc-exec-shim-linux-amd64",
    "masc-exec-shim-linux-arm64",
)


def declaration(identity: str) -> bytes:
    return f"\x00MASC_SOURCE_IDENTITY={identity};\x00".encode("ascii")


class ReleaseShimSourceTest(unittest.TestCase):
    def setUp(self):
        dist = self.enterContext(TemporaryDirectory())
        self.dist = Path(dist)
        for asset in ASSETS:
            (self.dist / asset).write_bytes(declaration(CLEAN) * 2)

    def verify(self):
        return subprocess.run(
            [sys.executable, str(VERIFIER), "--dist", str(self.dist), "--source-commit", COMMIT],
            capture_output=True,
            text=True,
            check=False,
        )

    def test_accepts_matching_assets_and_repeated_identical_declarations(self):
        result = self.verify()
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_rejects_a_dirty_arm_shim_from_the_release_commit(self):
        asset = "masc-exec-shim-linux-arm64"
        (self.dist / asset).write_bytes(declaration(DIRTY))
        result = self.verify()
        self.assertEqual(result.returncode, 1)
        self.assertIn(f"{asset}: expected {CLEAN}; found {DIRTY}", result.stderr)

    def test_rejects_a_server_from_a_different_commit(self):
        asset = "masc-macos-arm64"
        (self.dist / asset).write_bytes(declaration(OLD))
        result = self.verify()
        self.assertEqual(result.returncode, 1)
        self.assertIn(f"{asset}: expected {CLEAN}; found {OLD}", result.stderr)

    def test_rejects_conflicting_declarations_even_with_the_expected_identity(self):
        asset = "masc-exec-shim-linux-amd64"
        (self.dist / asset).write_bytes(declaration(CLEAN) + declaration(OLD))
        result = self.verify()
        self.assertEqual(result.returncode, 1)
        self.assertIn(f"{asset}: expected {CLEAN}; found {CLEAN}, {OLD}", result.stderr)

    def test_rejects_a_missing_identity(self):
        asset = "masc-linux-x64"
        for binary in (b"", b"binary with no declaration"):
            with self.subTest(binary=binary):
                (self.dist / asset).write_bytes(binary)
                result = self.verify()
                self.assertEqual(result.returncode, 1)
                self.assertIn(f"{asset}: expected {CLEAN}; found no source identity", result.stderr)


if __name__ == "__main__":
    unittest.main()
