#!/usr/bin/env python3
"""Keep one explicitly installed TTS model warm for one private Radio station."""

from __future__ import annotations

import argparse
from dataclasses import dataclass
import importlib
import importlib.util
import json
import logging
import os
from pathlib import Path
import tomllib

from local_voice import MAX_AUDIO_SECONDS, listener, reserve_model, serve
from models import LocalVoiceEngine, StationConfig, handle, read_private_file, slug, spoken

# These names belong to the separately launched inference environment.
# The station and dashboard select only registered model and preset IDs.
QWEN_LANGUAGES = {
    "ko": "korean", "en": "english", "ja": "japanese", "zh": "chinese", "de": "german",
    "it": "italian", "pt": "portuguese", "es": "spanish", "fr": "french", "ru": "russian",
}

PRESET_KEYS = {
    "qwen3": {"speaker", "style"},
    "zonos": {"speaker"},
    "voxcpm2": {"style"},
    "libra": {"speaker", "style"},
    "supertonic": {"speaker"},
    "raon": {"reference"},
    "voxtream3": {"reference"},
    "meari": {"reference"},
    "drama3": {"reference", "transcript", "style"},
}


def local_path(root: Path, value: str, *, directory: bool) -> Path:
    if not isinstance(value, str) or not value:
        raise ValueError("Supply a local path in the engine settings")
    path = (root / value).resolve(strict=True)
    if not (path.is_dir() if directory else path.is_file()):
        raise ValueError("Invalid local engine path")
    return path


@dataclass(frozen=True)
class Preset:
    speaker: str
    style: str | None = None
    reference: Path | None = None
    transcript: str | None = None


@dataclass(frozen=True)
class Driver:
    backend: str
    weights: Path
    presets: dict[str, Preset]
    device: str | None = None
    auxiliary: Path | None = None
    idle_seconds: int | None = None
    room_gb: int | None = None

    @classmethod
    def load(cls, path: Path, model: str, registration: LocalVoiceEngine) -> "Driver":
        entry = tomllib.loads(read_private_file(path).decode("utf-8")).get(model)
        if not isinstance(entry, dict) or entry.get("version") != registration.version:
            raise ValueError("Match the station's local model ID and version in the engine settings")
        backend = entry.get("backend")
        if not isinstance(backend, str) or backend not in PRESET_KEYS:
            raise ValueError("Unknown local voice backend")
        extra = {"raon": {"device"}, "voxtream3": {"config_dir"}, "meari": {"vocoder_dir"},
                 "drama3": {"idle_seconds", "room_gb"}}
        if set(entry) - {"backend", "version", "weights", "presets"} - extra.get(backend, set()):
            raise ValueError("Unsupported settings for this backend")
        root = path.parent
        weights = local_path(root, entry.get("weights"), directory=True)
        device = entry.get("device")
        if backend == "raon" and device not in ("cpu", "mps", "cuda"):
            raise ValueError("Select the Raon device explicitly")
        aux = {"voxtream3": "config_dir", "meari": "vocoder_dir"}.get(backend)
        auxiliary = local_path(root, entry.get(aux), directory=True) if aux else None
        idle_seconds, room_gb = entry.get("idle_seconds"), entry.get("room_gb")
        if backend == "drama3" and not all(type(v) is int and v > 0 for v in (idle_seconds, room_gb)):
            raise ValueError("Say how long Drama 3 stays in memory unused and how much memory it needs")
        overrides = entry.get("presets", {})
        if not isinstance(overrides, dict) or not overrides.keys() <= registration.voices.keys():
            raise ValueError("Register the engine's presets in station.toml")
        presets = {}
        for key in registration.voices:
            options = overrides.get(key, {})
            if not isinstance(options, dict) or options.keys() - PRESET_KEYS[backend]:
                raise ValueError("Unsupported preset settings for this backend")
            speaker = handle(options.get("speaker", key))
            style = spoken(options["style"], 480) if "style" in options else None
            reference = local_path(root, options["reference"], directory=False) if "reference" in options else None
            transcript = spoken(options["transcript"], 480) if "transcript" in options else None
            if backend == "voxcpm2" and not style:
                raise ValueError("Describe each VoxCPM2 voice with style")
            if backend in ("voxtream3", "meari") and not reference:
                raise ValueError("A permitted reference is required for this voice")
            if backend == "raon" and key != "default" and not reference:
                raise ValueError("Provide reference audio for a named Raon voice")
            if backend == "drama3" and not (reference and transcript):
                raise ValueError("Drama 3 needs a permitted reference and the words spoken in it")
            presets[key] = Preset(speaker, style, reference, transcript)
        return cls(backend, weights, presets, device, auxiliary, idle_seconds, room_gb)


def pcm(samples, rate: int) -> tuple[int, bytes]:
    import numpy as np

    audio = np.asarray(samples, dtype=np.float32).reshape(-1)
    if not audio.size or audio.size > rate * MAX_AUDIO_SECONDS or not np.isfinite(audio).all():
        raise ValueError("Invalid or oversized local audio")
    peak = float(np.max(np.abs(audio)))
    if peak < 0.0001:
        raise ValueError("No audible local speech")
    return int(rate), (audio / max(1.0, peak) * 32766).astype("<i2").tobytes()


def collect(chunks):
    import numpy as np

    parts, size, rate = [], 0, None
    for audio, hz in chunks:
        if audio is None:
            continue
        if rate is not None and rate != hz:
            raise ValueError("Local model changed sample rate")
        rate = int(hz)
        part = np.asarray(audio, dtype=np.float32).reshape(-1).copy()
        size += part.size
        if size > rate * MAX_AUDIO_SECONDS:
            raise ValueError("Local speech exceeded the recording limit")
        parts.append(part)
    if not parts:
        raise ValueError("No local audio")
    return pcm(np.concatenate(parts), rate)


def load_mlx(driver: Driver):
    from mlx_audio.tts.utils import load

    config = json.loads((driver.weights / "config.json").read_text())
    expected = {"qwen3": {"qwen3_tts"}, "zonos": {"zonos3", "zonos3_mini"}, "voxcpm2": {"voxcpm2"}}
    if (config.get("model_type") or config.get("architecture")) not in expected[driver.backend]:
        raise ValueError("Local MLX weights do not match the selected backend")
    if driver.backend == "qwen3":
        if config.get("tts_model_type") != "custom_voice":
            raise ValueError("Qwen3 requires a CustomVoice checkpoint")
        if config.get("tts_model_size") != "1b7" and any(p.style for p in driver.presets.values()):
            raise ValueError("Use Qwen3 1.7B CustomVoice for style instructions")
        if not any(p.is_file() for p in (driver.weights / "speech_tokenizer").glob("*.safetensors")):
            raise ValueError("Install the Qwen3 speech tokenizer weights")
        vocab = config["talker_config"]["spk_id"]
        languages = config["talker_config"]["codec_language_id"]
        if not isinstance(languages, dict) or not languages or not isinstance(vocab, dict) or not vocab:
            raise ValueError("Qwen3 requires named speakers and language tokens")
    elif driver.backend == "zonos":
        vocab = json.loads((driver.weights / "voices.json").read_text())
        for preset in driver.presets.values():
            filename = vocab.get(preset.speaker)
            if (preset.speaker.lower() == "none" or not isinstance(filename, str)
                    or Path(filename).name != filename or not (driver.weights / "voices" / filename).is_file()):
                raise ValueError("Missing installed ZONOS3 voice embedding")
    else:
        vocab = None
    if vocab is not None and any(p.speaker not in vocab for p in driver.presets.values()):
        raise ValueError("A selected speaker is absent from the local checkpoint")
    model = load(driver.weights)
    if driver.backend == "qwen3" and (model.tokenizer is None or model.speech_tokenizer is None):
        raise ValueError("The Qwen3 text and speech tokenizers must both load")

    def render(preset, text, lang):
        if driver.backend == "qwen3":
            language = QWEN_LANGUAGES.get(lang, lang)
            if language not in languages:
                raise ValueError("Unsupported language for Qwen3")
            options = dict(voice=preset.speaker, instruct=preset.style, lang_code=language,
                           stream=True, streaming_interval=0.32)
        elif driver.backend == "zonos":
            options = dict(voice=preset.speaker, lang_code=lang, stream=True, streaming_interval=0.27,
                           text_normalization=False)
        else:
            options = dict(instruct=preset.style, inference_timesteps=10)
        return collect((chunk.audio, chunk.sample_rate) for chunk in model.generate(text=text, **options))

    return render


def load_raon(driver: Driver, factory: str | None):
    # Raon ships Python model code. Only the person starting this process
    # can choose the reviewed, installed pipeline, never an incoming request.
    if not factory or ":" not in factory:
        raise ValueError("Choose an installed Raon pipeline with --raon-pipeline MODULE:FUNCTION")
    import torch

    module, name = factory.split(":", 1)
    pipeline = getattr(importlib.import_module(module), name)(str(driver.weights), device=driver.device)

    def render(preset, text, lang):
        with torch.inference_mode():
            audio, rate = pipeline.tts(text, speaker_audio=str(preset.reference) if preset.reference else None)
            return pcm(audio.float().cpu().numpy(), rate)

    return render


def require_language_data(backend: str):
    # These frontends would otherwise attempt downloads or even run pip on import.
    import nltk

    resources = ["corpora/cmudict.zip"]
    if backend == "voxtream3":
        resources.append("taggers/averaged_perceptron_tagger.zip")
    elif importlib.util.find_spec("mecab") is None:
        raise ValueError("Install python-mecab-ko before loading Meari")
    for resource in resources:
        try:
            nltk.data.find(resource)
        except LookupError as exc:
            raise ValueError(f"Provision {resource} in NLTK_DATA before loading {backend}") from exc


def load_driver(driver: Driver, factory: str | None = None):
    if driver.backend in ("meari", "voxtream3"):
        require_language_data(driver.backend)
    if driver.backend in ("qwen3", "zonos", "voxcpm2"):
        return load_mlx(driver)
    if driver.backend == "raon":
        return load_raon(driver, factory)
    if driver.backend == "libra":
        from libra_tts import LibraTTS

        model = LibraTTS(str(driver.weights), backend="mlx", batch_size=2)
        for preset in driver.presets.values():
            model.cfg.voice_id(preset.speaker)
            model.cfg.style_text(preset.style)

        def libra(preset, text, lang):
            options = {"style": preset.style} if preset.style else {}
            return pcm(model.synthesize(text, voice=preset.speaker, lang=lang, **options), model.sample_rate)
        return libra
    if driver.backend == "supertonic":
        from supertonic import TTS

        model = TTS(model_dir=str(driver.weights), auto_download=False,
                    intra_op_num_threads=2, inter_op_num_threads=1)
        styles = {p.speaker: model.get_voice_style(p.speaker) for p in driver.presets.values()}

        def supertonic(preset, text, lang):
            audio, _ = model.synthesize(text, styles[preset.speaker], lang=lang, speed=1.05, total_steps=6)
            return pcm(audio[0], model.sample_rate)
        return supertonic
    if driver.backend == "meari":
        from voice_meari import load_meari
        return load_meari(driver, pcm)
    if driver.backend == "voxtream3":
        from voice_voxtream import load_voxtream
        return load_voxtream(driver, collect)
    if driver.backend == "drama3":
        from voice_drama import load_drama
        return load_drama(driver, collect)
    raise ValueError("Unknown local backend")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--data-dir", required=True, type=Path)
    parser.add_argument("--model", required=True, type=slug)
    parser.add_argument("--settings", required=True, type=Path)
    parser.add_argument("--station-reader", default="masc-addon-worker",
                        help="The station's published masc-addon-worker executable")
    parser.add_argument("--raon-pipeline", help="Explicitly trusted, installed MODULE:FUNCTION for Raon")
    args = parser.parse_args()
    os.environ.update(HF_HUB_OFFLINE="1", HF_HUB_DISABLE_TELEMETRY="1", TRANSFORMERS_OFFLINE="1")
    station = StationConfig.load(args.data_dir / "station.toml", program=args.station_reader)
    engine = station.local_voices.get(args.model)
    if engine is None:
        parser.error("Register this local model in station.toml")
    driver = Driver.load(args.settings, args.model, engine)
    if driver.backend == "voxtream3":
        os.environ["CUDA_VISIBLE_DEVICES"] = ""  # VoXtream loads its GGUF files only on CPU.
    with reserve_model(args.data_dir, args.model) as slot:
        render = load_driver(driver, args.raon_pipeline)

        def synthesize(voice, text, language):
            lang = language.lower().replace("_", "-").split("-", 1)[0]
            return render(driver.presets[voice], text, lang)

        with listener(slot, engine) as server:
            logging.warning("Local radio model %s ready (%s)", args.model, engine.version)
            serve(server, args.model, engine, synthesize)


if __name__ == "__main__":
    main()
