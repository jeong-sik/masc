"""No model packages or downloads are needed by the station or these checks."""

import json
from pathlib import Path
import sys
import tempfile
import threading
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))

from models import LocalVoiceEngine
from voice_drama import InsufficientVoiceMemory, MemoryEstimateUnavailable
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


class DramaTests(unittest.TestCase):
    """Drama 3 fills most of a Mac's memory, so these follow when it is in memory and when it is not."""

    def setUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        (root / "config.json").write_text('{"model_type":"fish_drama3"}')
        (root / "choi.wav").touch()
        self.settings = root / "models.toml"
        self.toml = """
[local]
version = "v1"
backend = "drama3"
weights = "."
idle_seconds = 600
room_gb = 24
[local.presets.choi]
reference = "choi.wav"
transcript = "숫자가 지난달과 다릅니다."
style = "반쯤 빈정거리며"
"""
        self.model = Mock()
        self.model.generate.return_value = [SimpleNamespace(audio=b"pcm", sample_rate=44100)]
        self.load_model = self.enterContext(patch("voice_drama.load_model", return_value=self.model))
        self.vm_stat = self.enterContext(patch("voice_drama.subprocess.run"))
        self.vm_stat.return_value = self.memory_report(500_000, 2_000_000)
        self.freed = self.enterContext(patch("voice_drama.free_cache"))
        self.timers = []

        class Timer(threading.Thread):
            def __init__(timer, seconds, work):
                super().__init__(target=work)
                timer.seconds, timer.cancelled = seconds, False
                self.timers.append(timer)

            def start(timer):
                """The test decides when the idle time is over."""

            def cancel(timer):
                timer.cancelled = True

            def expire(timer):
                threading.Thread.start(timer)
                timer.join()

        self.enterContext(patch("voice_drama.threading.Timer", Timer))

    @staticmethod
    def memory_report(free, files, speculative=0, size=16384):
        return SimpleNamespace(stdout=(
            f"Mach Virtual Memory Statistics: (page size of {size} bytes)\n"
            f"Pages free:                     {free}.\n"
            f"Pages speculative:              {speculative}.\n"
            f"File-backed pages:              {files}.\n"
        ))

    def driver(self, text=None):
        self.settings.write_text(text or self.toml)
        return Driver.load(self.settings, "local", LocalVoiceEngine("드라마", {"choi": "최교수"}, "v1", 180))

    def line(self, render, driver):
        with patch("voice_server.collect", side_effect=list):
            return render(driver.presets["choi"], "알 길이 없어요.", "ko")

    def test_a_voice_needs_its_recording_and_the_words_in_it(self):
        for gone in ('reference = "choi.wav"\n', 'transcript = "숫자가 지난달과 다릅니다."\n',
                     "idle_seconds = 600\n", "room_gb = 24\n"):
            with self.subTest(gone=gone), self.assertRaises(ValueError):
                self.driver(self.toml.replace(gone, ""))

    def test_one_loaded_model_speaks_every_line_until_it_is_left_unused(self):
        driver = self.driver()
        with patch("voice_server.collect", side_effect=list):
            render = load_driver(driver)
        self.load_model.assert_not_called()
        self.assertEqual(self.line(render, driver), [(b"pcm", 44100)])
        request = self.model.generate.call_args.kwargs
        self.assertEqual(request["text"], "[반쯤 빈정거리며] 알 길이 없어요.")
        self.assertEqual(request["ref_text"], "숫자가 지난달과 다릅니다.")
        self.line(render, driver)
        self.load_model.assert_called_once()
        first, second = self.timers
        self.assertTrue(first.cancelled)
        self.assertEqual(second.seconds, 600)
        # The first line's timer had already fired and was waiting for the second line to end.
        first.expire()
        self.freed.assert_not_called()
        second.expire()
        self.freed.assert_called_once()
        self.line(render, driver)
        self.assertEqual(self.load_model.call_count, 2)

    def test_missing_or_ambiguous_memory_never_starts_a_load(self):
        driver = self.driver()
        render = load_driver(driver)
        report = self.memory_report(500_000, 2_000_000).stdout
        for bad in ("", report.replace("16384", "0"), report.replace("Pages free:", "Other:"),
                    report.replace("File-backed pages:", "Other:"), report + "Pages free: 100000.\n"):
            with self.subTest(report=bad), self.assertRaises(MemoryEstimateUnavailable):
                self.vm_stat.return_value = SimpleNamespace(stdout=bad)
                self.line(render, driver)
        self.vm_stat.side_effect = OSError("vm_stat unavailable")
        with self.assertRaises(MemoryEstimateUnavailable):
            self.line(render, driver)
        self.load_model.assert_not_called()
        self.assertEqual(self.timers, [])

    def test_refusal_after_a_partial_load_leaves_cache_cleanup_in_place(self):
        driver = self.driver()
        with patch("voice_server.collect", side_effect=list):
            render = load_driver(driver)
        self.load_model.side_effect = [RuntimeError("load interrupted"), self.model]
        with self.assertRaises(RuntimeError):
            self.line(render, driver)
        cleanup, = self.timers
        self.vm_stat.return_value = self.memory_report(0, 0)
        with self.assertRaises(InsufficientVoiceMemory):
            self.line(render, driver)
        self.vm_stat.return_value = SimpleNamespace(stdout="")
        with self.assertRaises(MemoryEstimateUnavailable):
            self.line(render, driver)
        self.load_model.assert_called_once()
        self.assertFalse(cleanup.cancelled)
        self.assertEqual(self.timers, [cleanup])
        cleanup.expire()
        self.freed.assert_called_once()
        self.vm_stat.return_value = self.memory_report(500_000, 2_000_000)
        self.assertEqual(self.line(render, driver), [(b"pcm", 44100)])
        self.assertEqual(self.load_model.call_count, 2)

    def test_without_room_the_line_is_refused_and_the_next_one_tries_again(self):
        driver = self.driver()
        with patch("voice_server.collect", side_effect=list):
            render = load_driver(driver)
        # 24 decimal GB at 4096 bytes per page. A single page is missing.
        minimum = driver.room_gb * 1_000_000_000 // 4096
        free = 100_000
        self.vm_stat.return_value = self.memory_report(free, minimum - free - 1, speculative=500_000, size=4096)
        with self.assertRaises(InsufficientVoiceMemory):
            self.line(render, driver)
        self.load_model.assert_not_called()
        self.assertEqual(self.timers, [])
        self.vm_stat.return_value = self.memory_report(free, minimum - free, size=4096)
        self.assertEqual(self.line(render, driver), [(b"pcm", 44100)])
        # A model that is already in memory needs no more room.
        self.vm_stat.side_effect = AssertionError("a warm model must not ask for another allocation")
        self.assertEqual(self.line(render, driver), [(b"pcm", 44100)])
        self.assertEqual(self.vm_stat.call_count, 2)
