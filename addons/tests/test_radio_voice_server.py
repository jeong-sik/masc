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
        (self.root / "speech_tokenizer").mkdir()
        (self.root / "speech_tokenizer/model.safetensors").touch()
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
        self.checkpoint = {"model_type": "qwen3_tts", "tts_model_type": "custom_voice", "tts_model_size": "1b7",
                           "talker_config": {"spk_id": {"sohee": 1},
                                             "codec_language_id": {"korean": 1, "japanese": 2}}}
        (self.root / "config.json").write_text(json.dumps(self.checkpoint))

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
            render(driver.presets["day"], "こんにちは", "ja")
            self.assertEqual(model.generate.call_args.kwargs["lang_code"], "japanese")
            with self.assertRaises(ValueError):
                render(driver.presets["day"], "Hi", "en")
            load.assert_called_once_with(self.root.resolve())

    def test_unsupported_qwen_style_and_type_fail_before_model_load(self):
        load = Mock()
        with patch.dict(sys.modules, {"mlx_audio.tts.utils": SimpleNamespace(load=load)}):
            for change in ({"tts_model_type": "base"}, {"tts_model_size": "0b6"}, {"model_type": "zonos3"}):
                (self.root / "config.json").write_text(json.dumps(self.checkpoint | change))
                with self.assertRaises(ValueError):
                    load_driver(self.driver())
        load.assert_not_called()

    def test_incomplete_qwen_bundles_cannot_advertise_a_voice(self):
        load = Mock(return_value=SimpleNamespace(tokenizer=object(), speech_tokenizer=None))
        with patch.dict(sys.modules, {"mlx_audio.tts.utils": SimpleNamespace(load=load)}):
            with self.assertRaisesRegex(ValueError, "tokenizers"):
                load_driver(self.driver())
            (self.root / "speech_tokenizer/model.safetensors").unlink()
            with self.assertRaisesRegex(ValueError, "weights"):
                load_driver(self.driver())
        load.assert_called_once()

    def test_the_zonos_voice_must_actually_be_installed(self):
        self.settings.write_text('[local]\nversion="v2"\nbackend="zonos"\nweights="."\n')
        (self.root / "config.json").write_text('{"model_type":"zonos3"}')
        (self.root / "voices.json").write_text('{"night":"a.npz","day":"b.npz"}')
        load = Mock()
        with patch.dict(sys.modules, {"mlx_audio.tts.utils": SimpleNamespace(load=load)}):
            with self.assertRaisesRegex(ValueError, "embedding"):
                load_driver(self.driver())
        load.assert_not_called()

    def test_korean_quotes_do_not_discard_the_words(self):
        from voice_meari import normalize_punctuation
        self.assertEqual(normalize_punctuation("“밥 먹을까?” 하더니…"), "밥 먹을까? 하더니.")

    def test_missing_language_resources_are_rejected_before_frontend_import(self):
        from voice_server import require_language_data
        nltk = Mock()
        with (
            patch.dict(sys.modules, {"nltk": nltk}),
            patch("voice_server.importlib.util.find_spec", return_value=None),
        ):
            with self.assertRaisesRegex(ValueError, "python-mecab-ko"):
                require_language_data("meari")
            nltk.data.find.side_effect = [None, LookupError()]
            with self.assertRaisesRegex(ValueError, "NLTK_DATA"):
                require_language_data("voxtream3")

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
