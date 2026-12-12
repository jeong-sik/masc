"""The optional local server changes only in-memory PCM-to-MP3 invocations."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


SERVER = Path(__file__).resolve().parents[2] / "scripts" / "radio-mlx-server.py"

MODEL = """
import json, shutil, subprocess, sys
from pathlib import Path

def main():
    print(json.dumps(sys.argv[1:]), flush=True)
    ffmpeg = shutil.which("ffmpeg")
    print(ffmpeg, flush=True)
    for arguments in (
        ["-y", "-f", "s16le", "-ar", "24000", "-ac", "1", "-i", "pipe:0", "-b:a", "128k", "-f", "mp3", "pipe:1"],
        ["-i", "pipe:0", "-f", "wav", "pipe:1"],
        ["-f", "s16le", "-i", "pipe:0", "-f", "mp3", "output with spaces.mp3"],
    ):
        result = subprocess.run([ffmpeg, *arguments], input=b"bytes"*65000, capture_output=True)
        print(json.dumps([result.returncode, json.loads(result.stdout)]), flush=True)
"""

ENCODER = """
import json, os, stat, sys
print(json.dumps([stat.S_ISREG(os.fstat(0).st_mode), sys.stdin.buffer.read()==b"bytes"*65000, sys.argv[1:]]))
sys.exit(7)
"""


class LocalSpeech(unittest.TestCase):
    def test_encoder_receives_the_full_clip_without_a_live_input_pipe(self):
        with tempfile.TemporaryDirectory(prefix="radio 'host ") as tmp:
            base = Path(tmp)
            (base / "mlx_audio").mkdir()
            (base / "mlx_audio" / "__init__.py").touch()
            (base / "mlx_audio" / "server.py").write_text(MODEL)
            binary = base / "ffmpeg"
            binary.write_text("#!" + sys.executable + "\n" + ENCODER)
            binary.chmod(0o700)
            env = {"PATH": str(base) + os.pathsep + os.defpath, "TMPDIR": str(base), "PYTHONPATH": str(base),
                   "PYTHONDONTWRITEBYTECODE": "1"}
            run = subprocess.run([sys.executable, SERVER, "--port", "8140"], env=env, cwd=base,
                                 check=True, text=True, capture_output=True, timeout=30)
            options, wrapper, encoded, decoded, stored = run.stdout.splitlines()
            options = json.loads(options)
            self.assertEqual("127.0.0.1", options[options.index("--host") + 1])
            self.assertEqual("8140", options[options.index("--port") + 1])
            self.assertEqual("http://127.0.0.1:8140", options[options.index("--allowed-origins") + 1])
            self.assertNotIn("*", options)
            self.assertEqual(Path(wrapper).parent.parent / "logs", Path(options[options.index("--log-dir") + 1]))
            self.assertFalse(Path(wrapper).exists())
            self.assertTrue(binary.is_file())
            exit_code, (regular, same, arguments) = json.loads(encoded)
            self.assertEqual(7, exit_code)
            self.assertTrue(regular and same)
            self.assertEqual(["-y", "-f", "s16le", "-ar", "24000", "-ac", "1", "-i", "pipe:0",
                              "-b:a", "128k", "-f", "mp3", "pipe:1"], arguments)
            for result in (decoded, stored):
                code, (regular, same, arguments) = json.loads(result)
                self.assertEqual(7, code)
                self.assertFalse(regular)
                self.assertTrue(same)
            self.assertEqual("output with spaces.mp3", arguments[-1])


if __name__ == "__main__":
    unittest.main()
