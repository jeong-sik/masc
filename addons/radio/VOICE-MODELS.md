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

Activate the model's virtual environment and set `RADIO_DATA` to the
station data directory. The script uses Python 3.11 or later.
Provision weights and dependencies first. It sets Hugging Face offline
mode and requires local files. Use a dedicated offline environment for
third-party model code.

Run this command from the installed package directory. The voice server
uses the packaged `masc-addon-worker` to read `station.toml`.

```sh
python3 -B voice_server.py --model qwen --data-dir "$RADIO_DATA" \
  --station-reader ./masc-addon-worker \
  --settings "$RADIO_DATA/engines.toml"
```

When running from `addons/radio`, pass the path to the matching
`masc-addon-worker` with `--station-reader`. You can omit this option
when that executable is first on `PATH`.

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
| `drama3` | MLX Audio with `fish_drama3`, Drama 3 MLX checkpoint. Set `idle_seconds` and `room_gb`. | Required `reference` WAV and `transcript`, the words spoken in it. Optional `style` is the acting direction for every line. |
| `raon` | PyTorch and an explicitly selected Raon pipeline, `device` set to `mps`, `cuda` or `cpu` | `default` or a named preset with a permitted `reference` WAV |
| `voxtream3` | CPU GGUF bundle, `mimi.safetensors`, `redim.pt`, installed `voxtream`, `redimnet2` and llama-cpp-python. Set `config_dir` to the directory with `generator.json` and `speaking_rate.json`. | Required `reference` WAV. The process pre-encodes prompts at startup. |
| `meari` | Korean Meari regional `t2s_encoder`, `t2s_prefill` and `t2s_step` ONNX files, `onnxruntime`, `jamo`, `g2pk2` with local language data. Set `vocoder_dir` to the base directory containing `vits.onnx`. | Required `reference` NPZ containing `phones`, `prompt`, `spec` and `sv`. Use distinct model IDs for each regional checkpoint. |

Before starting Meari or VoXtream3, set `NLTK_DATA` to a provisioned
directory containing `corpora/cmudict.zip`. Meari also needs
`python-mecab-ko`. VoXtream3 needs `taggers/averaged_perceptron_tagger.zip`.
For Qwen3, use the 1.7B CustomVoice checkpoint for style instructions.
The 0.6B checkpoint supports named speakers only.

Drama 3 acts a line instead of reading it, and needs about 28 GB of memory
while it speaks. The process starts without the model. It loads the model for
the first line, which took 32 to 84 seconds on an M3 Max, and lets it go after
`idle_seconds` without a line. Before loading, the driver estimates memory
from the free and file-backed page counts in one macOS `vm_stat` report.
Speculative reads are already included in the file-backed count. Some file
pages may stay in use, so passing this check cannot guarantee a successful load.
When the estimate is unavailable or below `room_gb` (decimal GB), the driver
refuses the line and the station goes on to the speaker's next voice.
Set `timeout_seconds` in `station.toml` long enough for the load and the line
together.

```toml
[drama]
version = "v1"
backend = "drama3"
weights = "models/drama3"
idle_seconds = 600
room_gb = 24

[drama.presets.critic]
reference = "voices/critic.wav"
transcript = "숫자가 지난달과 다르게 적혀 있습니다."
style = "반쯤 빈정거리며"
```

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

## Operator commands

Use the same `--base-path`, `--masc-port` and optional `--installation`
arguments as other `scripts/radio-ctl.py` commands. The authenticated
operator can inspect and edit the station's speech profiles. None of these
operations is a Keeper tool or a public receiver endpoint.

```sh
radio_voice_control() {
  python3 -B scripts/radio-ctl.py --base-path "$MASC_BASE" --masc-port "$MASC_PORT" "$@"
}

radio_voice_control voices
# Set REV to the revision returned by voices.
printf '%s\n' '밤 열한 시, 오늘은 무슨 곡이 듣고 싶으세요?' |
  radio_voice_control voice-preview --revision "$REV" --speaker radio-dj \
    --model qwen --voice night --output night.mp3

radio_voice_control voice-save --speaker radio-dj --revision "$REV" <<'TOML'
dialect = "표준어"
direction = "자연스럽게 한 가지씩 물어보세요."
models = [{ model = "qwen", voice = "night" }]
backchannel_models = [{ model = "supertonic", voice = "F2" }]
TOML
```

Use a short line of up to 80 characters. Preview renders only the selected
route. Pass `--backchannel` to hear its mix level. ElevenLabs and workspace
runtime previews require `--allow-paid`. The provider can charge even if
you leave early. Each worker accepts one preview at a time. Its result
expires after five minutes or upon the next preview. Clips exceeding the
operator response limit require a shorter line. No preview is queued for
air. The CLI writes only to a new output file. To recover the same clip
after a disconnect, use `voice-result --preview-id ID --output FILE` with
the ID printed by the first command. Each operator request requires the
current installation and incarnation. With a separate persistent station,
unexpired previews can survive a controller reconnect.

Save replaces a single speaker's speech table. Use the latest revision
and `voice-save --reset` to restore the installed defaults for that speaker.
Use a dedicated `[participants.speech."name"]` table for editable existing
profiles. Inline `speech = { ... }` layouts are read-only. The editor
reformats the selected table, retaining standalone comments. Keep inline
notes on their own lines. Changes to other tables are rejected. Coordinate
external editors with dashboard writes. An external tool can bypass the
advisory writer lock. A saved choice affects future synthesis, including
any billable fallbacks you explicitly list. Already queued speech keeps
its recording.
