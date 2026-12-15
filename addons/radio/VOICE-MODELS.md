# Local Radio voices

Radio can use one long-running Python process per local model. The station
worker needs FFmpeg. Its Python environment stays independent of the
inference libraries. Both processes run under the same OS user on the
same host. The companion accepts a registered preset, the approved text
and the station language, returning mono PCM16. The station handles
mastering, the per-speaker fallback order and playout.

## One model with two voices

Create a private station data directory. Merge these entries into its
`station.toml`. Keep a single speech table per handle. A local model can be
named with lowercase letters, digits and hyphens. The keys in `voices`
are the preset IDs and the values are their display labels.

```toml
[local_voices.qwen]
label = "Qwen3 CustomVoice"
version = "v1"
voices = { sohee = "소희", night = "소희 · 심야", ryan = "라이언" }
timeout_seconds = 45

[participants.speech.radio-dj]
models = [{ model = "qwen", voice = "night" }]
backchannel_models = [{ model = "supertonic", voice = "F2" }]
```

Keep model paths and voice design in an operator-owned file, for example
`engines.toml`. Relative paths resolve from this file. Neither its path nor
the inference environment is selected remotely. A preset uses its own ID
as speaker name unless overridden. Style guides synthesis. The separate
`direction` and `dialect` in the station's speech profile guide the Keeper
writing the words.

```toml
[qwen]
version = "v1"
backend = "qwen3"
weights = "models/qwen3-customvoice"

[qwen.presets.night]
speaker = "sohee"
style = "심야 라디오 진행자처럼 편안하게, 나지막하게 말을 건네세요."
```

Run the following from the installed package directory or `addons/radio`,
with the virtual environment for that model activated. Set `RADIO_DATA`
to the station data directory. The script uses Python 3.11 or later.
Provision weights and dependencies first. It sets Hugging Face offline
mode and requires local files. Use a dedicated offline environment for
third-party model code.

```sh
python3 -B voice_server.py --model qwen --data-dir "$RADIO_DATA" \
  --settings "$RADIO_DATA/engines.toml"
```

Wait for the local model's ready message. Restart this process after
editing its preset list, drivers or weights. Bump the matching `version`
in both files before replacing sounds so that cached lines and old
processes cannot stand in for the new version. Changes to a speaker's
selection and the station's timeout apply without restarting the model.
Stopping this process makes the model unavailable. Each process holds a
private socket and serves one utterance at a time. A timed-out call can
continue inside the model. Late audio is discarded. For slow models,
prepare exchanges early and choose a faster backchannel plan.

## Model environments

Use a separate settings table and launch command for each model ID.
Only provision the drivers you plan to run. The companion converts
floating point samples with NumPy. It does not install packages, fetch
checkpoints, start a broadcaster or publish previews.

| `backend` | Environment and local assets | Presets |
|---|---|---|
| `qwen3` | MLX Audio, Qwen3-TTS CustomVoice checkpoint with `talker_config.spk_id` | `speaker` such as `sohee`, optional `style` on instruct-capable checkpoints |
| `zonos` | MLX Audio, ZONOS3 Mini with `voices.json` | `speaker` such as `seoyeon` or `minjun`. Install each selected embedding. ZONOS reads the raw line without language-specific normalization. |
| `voxcpm2` | MLX Audio, VoxCPM2 | Required `style` describes the voice |
| `libra` | MLX, installed `libra_tts` and Libra-TTS weights | `speaker` and optional `style` |
| `supertonic` | Supertonic Python package and local ONNX directory | `speaker` such as `F2` or `M2`. Give the warm model a distinct ID like `fast`. The built-in `supertonic` uses the worker's existing per-call helper. |
| `raon` | PyTorch and an explicitly selected Raon pipeline, `device` set to `mps`, `cuda` or `cpu` | `default` or a named preset with a permitted `reference` WAV |
| `voxtream3` | CPU GGUF bundle, `mimi.safetensors`, `redim.pt`, installed `voxtream`, `redimnet2` and llama-cpp-python. Set `config_dir` to the directory with `generator.json` and `speaking_rate.json`. | Required `reference` WAV. The process pre-encodes prompts at startup. |
| `meari` | Korean Meari regional `t2s_encoder`, `t2s_prefill` and `t2s_step` ONNX files, `onnxruntime`, `jamo`, `g2pk2` with local language data. Set `vocoder_dir` to the base directory containing `vits.onnx`. | Required `reference` NPZ containing `phones`, `prompt`, `spec` and `sv`. Use distinct model IDs for each regional checkpoint. |

Before starting Meari or VoXtream3, set `NLTK_DATA` to a provisioned
directory containing `corpora/cmudict.zip`. Meari also needs
`python-mecab-ko`. VoXtream3 needs `taggers/averaged_perceptron_tagger.zip`.
For Qwen3, use the 1.7B CustomVoice checkpoint for style instructions.
The 0.6B checkpoint supports named speakers only.

For Raon, review and install the model's Python package in its inference
environment. The launcher additionally requires an explicit
`--raon-pipeline MODULE:FUNCTION` such as
`--raon-pipeline raon.modeling_raon:RaonPipeline` when the reviewed package
is importable as `raon`. The factory takes the local weights path and
`device=`, and returns a pipeline with `tts(text, speaker_audio=...)`
returning a PyTorch waveform and sample rate. A custom MLX loader can
implement the same interface. The add-on ships no model weights, Python
model code or quantization patches.

```toml
# station.toml
[local_voices.raon]
label = "Raon Speech"
version = "v1"
voices = { default = "기본" }
timeout_seconds = 600

[local_voices.gyeongsang]
label = "메아리 · 부산 경상"
version = "v1"
voices = { M2 = "남성 프롬프트" }
```

```toml
# engines.toml
[raon]
version = "v1"
backend = "raon"
weights = "models/raon"
device = "mps"

[gyeongsang]
version = "v1"
backend = "meari"
weights = "models/gyeongsang"
vocoder_dir = "models/base"

[gyeongsang.presets.M2]
reference = "models/base/voices/supertonic-m2.npz"
```

Use only reference recordings you have permission to use. Check the
terms for each intended use, including the [Raon model card](https://huggingface.co/KRAFTON/A.X-K2-Raon-Speech-21B-A3B)
and [VoXtream3 model card](https://huggingface.co/herimor/voxtream3).
Audition pronunciation and the whole line before choosing an on-air voice.
