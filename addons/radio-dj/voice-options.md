# Radio DJ의 목소리와 청취자 전사

DJ가 방송을 읽는 음성(TTS)과 청취자가 사연을 말할 때 쓰는 전사(STT)를 각각 선택합니다.
방송 원고는 DJ와 각 패널이 쓰고 목소리는 Keeper 이름으로 고릅니다. 전사는 마이크 녹음이나
오디오 파일을 글로 변환합니다. 결과를 편집하고 전송할 때까지 사연함에 들어가지 않습니다.

## 어떤 연결을 쓸까

| 하고 싶은 일 | 선택 | MASC에 연결하는 방법 |
| --- | --- | --- |
| 기존 ElevenLabs 목소리로 계속 방송 | [Multilingual v2](https://elevenlabs.io/docs/overview/models) | 애드온의 ElevenLabs 직접 연결을 유지합니다. 이 경로의 합성 모델은 `eleven_multilingual_v2`입니다. |
| 화자별로 목소리 변경, 짧은 멘트의 지연 비교 | [ElevenLabs Flash v2.5](https://elevenlabs.io/docs/overview/models) | 런타임 `elevenlabs_direct`에 `eleven_flash_v2_5`를 설정합니다. DJ와 패널에 각자의 Voice ID를 지정합니다. |
| Apple Silicon에서 한국어 원고와 사연을 로컬 처리 | [Qwen3-TTS](https://github.com/QwenLM/Qwen3-TTS)와 [Qwen3-ASR](https://github.com/QwenLM/Qwen3-ASR) | [MLX Audio 서버](https://github.com/Neywa-Labs/mlx-audio/blob/main/docs/guides/web-ui-api-server.md)를 로컬에서 실행하고 런타임의 `openai_compat`에 연결합니다. |
| 로컬 파일로 전사만 실행 | [whisper.cpp](https://github.com/ggml-org/whisper.cpp) | `whisper_cli`와 ggml 모델 파일을 [Voice Runbook](../../docs/VOICE-RUNBOOK.md)에 따라 지정합니다. |
| 한국어 감정·속도 조절을 별도 서비스로 이용 | [Typecast SSFM 3.1](https://typecast.ai/docs/api-reference/text-to-speech/text-to-speech), [CLOVA Voice](https://api.ncloud-docs.com/docs/ai-naver-clovavoice-ttspremium) | 각 API의 인증과 요청 본문에 맞춘 어댑터가 필요합니다. |
| 두 사람의 대본을 한 번에 합성 | [Gemini Flash TTS](https://ai.google.dev/gemini-api/docs/speech-generation) | 별도 요청 형식과 WAV 또는 PCM 응답을 처리해야 합니다. 현재 방송은 화자별로 나누어 합성합니다. |

`openai_compat`는 요청 형식을 뜻합니다. OpenAI의 호스팅 모델 이름에는
[제공 종료 일정](https://developers.openai.com/api/docs/deprecations)이 있습니다.
Realtime 전용 모델에는 별도 전송 방식이 필요합니다.

## Apple Silicon의 로컬 예시

Python 3.12 환경에서 아래와 같이 [MLX Audio](https://github.com/Neywa-Labs/mlx-audio)를 실행합니다.
처음에는 모델을 내려받으므로 네트워크와 디스크 공간이 필요합니다. 서비스는 이 Mac에서만 열어 둡니다.
MASC는 TTS를 MP3로 요청하고, MLX Audio는 MP3를 `ffmpeg`로 만듭니다.
서버를 띄우는 셸의 `PATH`에 `ffmpeg`가 없으면 음성이 나오지 않습니다.

```sh
brew install ffmpeg
command -v ffmpeg
python3.12 -m venv "$HOME/.venvs/masc-radio"
"$HOME/.venvs/masc-radio/bin/python" -m pip install 'mlx-audio[server]==0.6.10'
"$HOME/.venvs/masc-radio/bin/python" - <<'PY'
from huggingface_hub import snapshot_download
for model in ["mlx-community/Qwen3-TTS-12Hz-0.6B-CustomVoice-4bit", "mlx-community/Qwen3-ASR-0.6B-4bit"]:
    snapshot_download(model)
PY
"$HOME/.venvs/masc-radio/bin/python" scripts/radio-mlx-server.py --port 8051
```

저장소 루트에서 실행하는 [로컬 서버](../../scripts/radio-mlx-server.py)는
`127.0.0.1`에서만 요청을 받습니다. MLX Audio가 MP3를 만들 때 긴 멘트의 입력과
FFmpeg의 출력이 서로 기다리는 상황을 피하려고, 인코딩 전에 한 멘트의 음성을 임시 파일에
받습니다. 이 파일은 인코더가 끝나면 사라집니다. 다른 프로그램의 FFmpeg 설정은 바뀌지 않습니다.

첫 요청에 모델을 내려받는 시간이 겹치지 않도록 위 명령은 서버를 시작하기 전에 모델을 받습니다.
MASC의 [HTTP 음성 전송](../../lib/voice_bridge_core/voice_bridge_transport.ml)은 합성과 전사 요청에
각각 최대 30초를 줍니다. 전역 프로세스 제한이 더 짧으면 그 전에 끝날 수 있습니다.
엔드포인트의 `timeout_seconds`를 높여도 이 HTTP 제한은 늘어나지 않습니다.

다운로드가 끝나도 처음에는 모델을 메모리에 올리는 시간이 필요합니다. 위 서버가 실행 중인 동안
다른 터미널에서 짧은 문장을 합성하고 그 결과를 전사해 보세요. 이 단계는 로컬 MLX 서버에 직접
요청하므로 MASC의 30초 제한을 받지 않습니다. 출력의 `text`가 원래 문장과 비슷한지 확인하세요.

```sh
(
  set -e
  sample="$(mktemp -d)"
  url="http://127.0.0.1:8051/v1/audio"
  curl --noproxy '*' -fsS "$url/speech" -H 'Content-Type: application/json' \
    -d '{"model":"mlx-community/Qwen3-TTS-12Hz-0.6B-CustomVoice-4bit","voice":"sohee","input":"오늘 하루는 어떠셨나요?","response_format":"mp3"}' \
    -o "$sample/voice.mp3"
  ffmpeg -v error -i "$sample/voice.mp3" -ac 1 -ar 16000 "$sample/voice.wav"
  curl --noproxy '*' -fsS "$url/transcriptions" \
    -F model=mlx-community/Qwen3-ASR-0.6B-4bit -F "file=@$sample/voice.wav;type=audio/wav"
  printf '\n테스트 파일 위치는 %s입니다.\n' "$sample"
)
```

다음은 로컬 음성만 쓰는 워크스페이스의 `.masc/config/runtime.toml` 예시입니다.
`MASC_CONFIG_DIR`를 쓰는 경우에는 해당 설정 디렉터리의 `runtime.toml`을 확인하세요.
서버와 명령을 실행하는 셸이 같은 워크스페이스와 설정을 읽어야 합니다.
HTTP 프록시를 쓰는 환경에서는 MASC 서버와 검증 셸 모두 `no_proxy` 또는 `NO_PROXY`의
기존 목록에 `127.0.0.1`이 있는지 확인하세요. 위 예열 명령에서 지정한 프록시 제외는 해당 요청에만 적용됩니다.
이미 `[voice.tts]`나 `[voice.stt]`가 있다면 같은 표를 중복으로 붙이지 마세요.
사용 중인 공급자를 유지하려면 엔드포인트를 추가하고 해당 공급자용 목소리와 모델을 지정합니다.
활성 엔드포인트는 순서대로 시도하므로 음성 데이터를 외부로 보내고 싶지 않다면
클라우드 엔드포인트를 비활성화하세요. 기존 Keeper 이름에 맞게 `radio-dj`와 `guest`를 바꿉니다.

```toml
[voice.tts]
default_model = "mlx-community/Qwen3-TTS-12Hz-0.6B-CustomVoice-4bit"
default_voice = "sohee"

[[voice.tts.endpoints]]
id = "mlx-local"
enabled = true
kind = "openai_compat"
base_url = "http://127.0.0.1:8051/v1"
model = "mlx-community/Qwen3-TTS-12Hz-0.6B-CustomVoice-4bit"
default_voice = "sohee"

[voice.tts.endpoints.agent_voices]
radio-dj = "sohee"
guest = "vivian"

[voice.stt]
default_model = "mlx-community/Qwen3-ASR-0.6B-4bit"

[[voice.stt.endpoints]]
id = "asr-local"
enabled = true
kind = "openai_compat"
base_url = "http://127.0.0.1:8051/v1"
model = "mlx-community/Qwen3-ASR-0.6B-4bit"
```

이미 모델을 받아 두었다면 모델 ID 대신 해당 모델 폴더의 절대 경로를 쓸 수 있습니다.
[CustomVoice](https://huggingface.co/mlx-community/Qwen3-TTS-12Hz-0.6B-CustomVoice-4bit)는
기본 화자를 제공합니다. [음성 인식 모델](https://huggingface.co/mlx-community/Qwen3-ASR-0.6B-4bit)은
녹음에서 문장을 추출합니다. 고유명사와 장르명은 사연 전송 전에 확인하세요.

## 방송 전 확인

`base`와 패널 이름을 설치 환경에 맞게 변경합니다. `voice-verify`는 구성한 공급자들을
각각 호출합니다. 유료 공급자가 켜져 있으면 비용이 발생할 수 있습니다.
첫 합성은 모델을 메모리에 올리느라 늦어질 수 있습니다. 방송 전에 짧은 문장으로 먼저 확인하세요.
한 곳만 응답해도 명령이 성공할 수 있으므로 합성은 `mlx-local` 행의 음성 크기와 목소리를,
전사는 `asr-local` 행의 문장을 각각 확인하세요.

```sh
base="$HOME/work"
masc voice-verify --base-path "$base" --agent radio-dj --message "퇴근길 라디오입니다. 오늘 하루는 어떠셨나요?"
masc voice-verify --base-path "$base" --agent guest --message "함께 음악을 들어요."
```

전사도 확인하려면 위 명령에 `--audio /path/to/sample.wav`를 추가합니다.
실행 중인 MASC 서버가 새 설정을 읽었고, 같은 워크스페이스에 로그인한 상태에서
실제 방송 렌더러가 MP3를 반환하는지 확인합니다. 아래 명령은 애드온과 같은 `--status-fd`로
오류 코드를 오디오와 분리합니다. 스피커를 켜지 않으며 선택한 공급자에서 한 번 더 합성합니다.

```sh
(
  out="$(mktemp -d)" || exit 1
  if printf '%s' '오늘의 첫 곡을 들을게요.' | masc voice-render --base-path "$base" --agent radio-dj \
      --status-fd 3 3>"$out/status" >"$out/dj.mp3"
  then
    file "$out/dj.mp3"
  else
    rc=$?
    cat "$out/status" >&2
    exit "$rc"
  fi
)
```

기존 애드온을 런타임 음성으로 전환하려면 아래 명령을 실행합니다.

```sh
scripts/install-radio-dj-lane.py --base-path "$base" --reuse-installed --runtime-tts "$(command -v masc)"
```

**Lanes → Add-ons → Keeper Radio DJ**에서 출력한 선언을 적용합니다.
기존 ElevenLabs 직접 연결에서 전환하면 이전 패널의 이름만 승계합니다.
새 패널은 `keepers = ["guest"]`를 적은 TOML 파일을 `--panel-voices`로 넘깁니다.
각 이름이 실제 수신 가능한 Keeper인지 확인하세요. 매핑이 없으면 같은 기본 목소리로 들릴 수 있습니다.

DJ에게 “등록된 패널 한 명에게 오늘의 첫 곡을 추천받고, 그 이유를 패널 목소리로 들려줘”라고 요청합니다.
`radio_panel`은 초대할 수 있는 이름을 보여줍니다. `radio_panel_plan`에 기록한 초대와 실제
위임 응답이 일치해야 패널의 답을 방송합니다. 확인되지 않은 패널은 [진행 절차](README.md)에 따라
처리합니다. 청취자 사연은 `radio_inbox`, 답변은 `radio_reply`로 확인합니다.
