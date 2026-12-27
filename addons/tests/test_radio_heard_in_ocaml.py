"""masc-addon-worker radio-heard answers a radio station one line at a time."""

from __future__ import annotations

import json
import shutil
import subprocess
import tempfile
import unittest

PROGRAM = "masc-addon-worker"
ANSWER_SECONDS = 60


@unittest.skipUnless(shutil.which(PROGRAM), f"{PROGRAM} is not installed")
class HeardProgramTests(unittest.TestCase):
    def test_a_station_that_chose_nothing_is_answered_until_it_ends(self) -> None:
        questions = [
            {"id": 1, "op": "episodes", "since": 0},
            {"id": 2, "op": "words", "programme": "morning-news", "episode": "guid-1"},
        ]
        with tempfile.TemporaryDirectory() as folder:
            ended = subprocess.run(
                [PROGRAM, "radio-heard", "--settings", folder, "--state", folder, "--base-path", folder],
                input="".join(json.dumps(question) + "\n" for question in questions),
                capture_output=True, text=True, timeout=ANSWER_SECONDS, check=False,
            )
        self.assertEqual((ended.returncode, ended.stderr), (0, ""))
        self.assertEqual([json.loads(line) for line in ended.stdout.splitlines()],
                         [{"id": 1, "episodes": []}, {"id": 2, "words": None}])


if __name__ == "__main__":
    unittest.main()
