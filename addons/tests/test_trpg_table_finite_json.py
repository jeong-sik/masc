"""Non-finite JSON encode/decode rejection across addons/trpg-table."""
from __future__ import annotations

import io
from pathlib import Path
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest import mock

PACKAGE = Path(__file__).resolve().parents[1] / "trpg-table"
sys.path.insert(0, str(PACKAGE))
sys.path.insert(0, str(PACKAGE.parent))

import draws  # noqa: E402
import narrate  # noqa: E402
import pictures  # noqa: E402
import projection  # noqa: E402
from records import LogError  # noqa: E402
import rulesets  # noqa: E402
import scenes  # noqa: E402
import themes  # noqa: E402
import watch  # noqa: E402

NON_FINITE_FLOATS = (float("nan"), float("inf"), float("-inf"))
NON_FINITE_TOKENS = ("NaN", "Infinity", "-Infinity")


class TrpgTableFiniteJsonTests(unittest.TestCase):
    def test_watch_rejects_non_finite_json_encodings(self):
        for bad in NON_FINITE_FLOATS:
            with self.assertRaises(ValueError):
                watch.read_site(limit=bad)  # type: ignore[arg-type]

        for bad in NON_FINITE_FLOATS:
            with mock.patch.object(watch, "sentence", return_value=bad):
                with self.assertRaises(ValueError):
                    watch._widest()

        handler = object.__new__(watch._Handler)
        handler.wfile = io.BytesIO()
        for bad in NON_FINITE_FLOATS:
            with self.assertRaises(ValueError):
                handler.answer(200, {"bad": bad})
            with self.assertRaises(ValueError):
                handler.event("frame", 1, {"bad": bad})
        self.assertEqual(handler.wfile.getvalue(), b"")

    def test_draws_and_narrate_reject_non_finite_payloads(self):
        for bad in NON_FINITE_FLOATS:
            told = SimpleNamespace(round_no=1, narration="n", epilogue="e")
            table = SimpleNamespace(premise=bad, theme="default", told=told)
            ask = SimpleNamespace(round_no=1, request_id="draw-1")
            with self.assertRaises(ValueError):
                draws.request(table, ask, "draw prompt")  # type: ignore[arg-type]

        template = "".join(narrate.TOKENS)
        for bad in NON_FINITE_FLOATS:
            table = SimpleNamespace(
                pending=SimpleNamespace(round_no=1, request_id="narrate-1"),
                ruleset=rulesets.DEFAULT,
                decided=None,
            )
            with mock.patch.object(narrate, "payload", return_value={"bad": bad}):
                with self.assertRaises(ValueError):
                    narrate.request(table, template, lambda _body: True)  # type: ignore[arg-type]

    def test_pictures_and_projection_reject_non_finite_values(self):
        for bad in NON_FINITE_FLOATS:
            with self.assertRaises(ValueError):
                pictures.written({"bad": bad})
            with self.assertRaises(ValueError):
                projection.row("trpg/scene", bad, "Title", 0.0, {})  # type: ignore[arg-type]

    def test_rulesets_scenes_and_themes_reject_non_finite_constants(self):
        for token in NON_FINITE_TOKENS:
            with tempfile.TemporaryDirectory() as tmp:
                folder = Path(tmp)
                (folder / rulesets.INDEX).write_text('{"default": "basic"}', encoding="utf-8")
                raw = (rulesets.FOLDER / "basic.json").read_text(encoding="utf-8")
                mutated = raw.replace('"low": 3', f'"low": {token}', 1)
                self.assertNotEqual(mutated, raw)
                (folder / "basic.json").write_text(mutated, encoding="utf-8")
                with self.assertRaises(LogError) as ctx:
                    rulesets.read(folder)
                self.assertIn("basic.json", str(ctx.exception))
                self.assertIn("non-finite JSON constant", str(ctx.exception))

            with self.assertRaises(LogError):
                scenes._loads(f'{{"value": {token}}}')
            with self.assertRaises(LogError):
                themes._loads(f'{{"value": {token}}}')

        for bad in NON_FINITE_FLOATS:
            bad_branches = {scenes.SCENE: {"bad": bad}, scenes.EPILOGUE: {"bad": bad}}
            with mock.patch.object(scenes, "_branches", return_value=bad_branches):
                with self.assertRaises(ValueError):
                    scenes.schema_of(rulesets.DEFAULT, False)


if __name__ == "__main__":
    unittest.main()
