"""No model packages or downloads are needed by the station or these checks."""

import json
from pathlib import Path
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))

from models import LocalVoiceEngine
from voice_server import Driver, load_driver


class DriverTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.settings = self.root / "models.toml"
        self.registration = LocalVoiceEngine("라디오", {"night": "심야", "day": "주간"}, "v2", 30)
        self.toml = """
[local]
version = "v2"
backend = "qwen3"
weights = "."
[local.presets.night]
speaker = "sohee"
style = "차분하게"
[local.presets.day]
speaker = "sohee"
style = "경쾌하게"
"""
        self.settings.write_text(self.toml)
        (self.root / "config.json").write_text(json.dumps({"talker_config": {"spk_id": {"sohee": 1}}}))

    def driver(self):
        return Driver.load(self.settings, "local", self.registration)

    def test_only_registered_voices_and_matching_models_load(self):
        for before, after in (
            ('"v2"', '"v1"'), ('"qwen3"', '"uninstalled"'), ("presets.night", "presets.extra"),
            ("weights", "command"), ("style", "url"), ('"qwen3"', '"zonos"'), ('"qwen3"', '"voxtream3"'),
        ):
            self.settings.write_text(self.toml.replace(before, after))
            with self.subTest(after=after), self.assertRaises(ValueError):
                self.driver()

    def test_two_styles_reuse_one_model_and_keep_spoken_text_separate(self):
        model = Mock()
        model.generate.return_value = [SimpleNamespace(audio=b"pcm", sample_rate=24000)]
        load = Mock(return_value=model)
        with (
            patch.dict(sys.modules, {"mlx_audio.tts.utils": SimpleNamespace(load=load)}),
            patch("voice_server.collect", side_effect=list),
        ):
            driver = self.driver()
            render = load_driver(driver)
            for voice, style in (("day", "경쾌하게"), ("night", "차분하게")):
                self.assertEqual(render(driver.presets[voice], "안녕", "ko"), [(b"pcm", 24000)])
                request = model.generate.call_args.kwargs
                self.assertEqual(request["text"], "안녕")
                self.assertEqual(request["instruct"], style)
                self.assertEqual(request["voice"], "sohee")
                self.assertEqual(request["lang_code"], "korean")
            load.assert_called_once_with(self.root.resolve())

    def test_an_unknown_speaker_cannot_silently_use_a_default_voice(self):
        self.settings.write_text(self.toml.replace("sohee", "missing"))
        load = Mock()
        with patch.dict(sys.modules, {"mlx_audio.tts.utils": SimpleNamespace(load=load)}):
            with self.assertRaises(ValueError):
                load_driver(self.driver())
        load.assert_not_called()

    def test_raon_requires_a_launch_time_pipeline_and_explicit_references_for_named_presets(self):
        self.settings.write_text('[local]\nversion="v2"\nbackend="raon"\nweights="."\ndevice="mps"\n')
        with self.assertRaises(ValueError):
            self.driver()
        self.registration = LocalVoiceEngine("라온", {"default": "기본"}, "v2", 30)
        with self.assertRaises(ValueError):
            load_driver(self.driver())
        self.settings.write_text(self.settings.read_text() + 'pipeline = "some:factory"\n')
        with self.assertRaises(ValueError):
            self.driver()
