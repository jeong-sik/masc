# Keeper Radio DJ

Keeper가 주제를 고르고 직접 쓴 멘트와 곡을 번갈아 재생합니다. 멘트, 보유 음원과 Spotify Soloist는 MASC 서버가 실행되는 Mac에서 재생합니다. YouTube와 Apple Music은 같은 Mac에서 연 브라우저의 공식 플레이어로 듣습니다.

여러 Keeper가 두 시간씩 교대하며 하루 편성표를 운영하려면 [Keeper Radio Station](../radio-station/README.md)을 설치하세요. 제작진이 미리 원고를 쓰고, 정시에는 본방 또는 예비 음악이 시작됩니다.

## 설치

macOS, Python 3.11 이상, `masc-native-addon-launcher`가 있는 MASC 호스트에서 실행합니다. 먼저 MASC에서 `radio-dj` Keeper를 만들고 본인이 사용하는 모델을 연결합니다. [Keeper 진행 지침](keeper-instructions.md)을 붙여 넣고, 예약 방송을 위해 활성화 방식을 `on_demand`로 둡니다. Keeper의 샌드박스 설정은 워크스페이스의 기존 모델과 실행 환경에 맞춥니다.

재생할 파일과 `tracks.toml`을 한 디렉터리에 둡니다. 직접 보유한 파일은 `file`, YouTube 영상이나 Apple Music·Spotify 개별 곡은 `url`로 등록합니다. 각 곡의 ID는 고유해야 하며, `released_on`을 적어 두면 Keeper가 최근 발매곡부터 살펴볼 수 있습니다. 링크를 채팅에 직접 보내 방송에 넣을 수도 있습니다. 링크만으로 사용할 때는 `tracks = []`로 시작하세요.

```toml
[[tracks]]
id = "evening-walk"
title = "저녁 산책"
artist = "My Library"
genre = "ambient"
file = "albums/evening-walk.wav"
released_on = 2026-12-11

[[tracks]]
id = "afterglow"
title = "잔광"
artist = "My Library"
genre = "jazz"
file = "albums/afterglow.m4a"

[[tracks]]
id = "video"
title = "선택한 영상"
artist = "YouTube"
genre = "video"
url = "https://www.youtube.com/watch?v=M7lc1UVf-VE"
```

```sh
scripts/install-radio-dj-lane.py --base-path ~/work --catalog ~/Music/radio/tracks.toml --keeper radio-dj --write
```

`--voice`에 `say -v '?'`가 표시하는 이름을 주면 방송에서도 그 목소리를 씁니다. 생략하면 Mac의 기본 음성입니다. 파일은 카탈로그 디렉터리 안의 WAV, AIFF, CAF, FLAC, M4A, MP3을 지원합니다. 카탈로그를 수정하면 다음 방송을 준비할 때 새 목록을 읽습니다. 설치 스크립트에서 `--write`를 생략하면 준비한 패키지의 선언을 출력합니다. 기존 선언을 업데이트할 때는 **Lanes → Add-ons**의 운영자 편집기에 이 선언을 적용합니다.

**Lanes → Add-ons → Keeper Radio DJ**에서 설치 상태를 확인합니다. 방송 시작·제어는 MASC가 인증한 `--keeper`와 비공개 운영자에게 열립니다. 브라우저 플레이어가 필요한 방송은 MASC 서버가 실행되는 Mac에서 청취 주소를 엽니다. 주소는 해당 방송 세션에만 유효합니다.

### 쓰던 설정으로 업데이트

이 설치기로 만든 패키지라면 새 소스에서 아래 명령을 실행합니다. `base`에는 기존 워크스페이스의 루트 경로를 지정합니다.

```sh
base="$HOME/work"
scripts/install-radio-dj-lane.py --base-path "$base" --reuse-installed
```

설치기는 새 패키지를 준비하고 변경할 선언을 출력합니다. 기존 선언은 그대로 둡니다. 방송이 끝나면
**Lanes → Add-ons → Keeper Radio DJ**의 선언 편집기에서 현재 값과 비교해 적용합니다.
기존 선언을 따로 보관하면 이전 패키지로 돌아갈 수 있습니다. `--write`는 새 선언이나
케이블을 설치할 때만 씁니다. `--reuse-installed`와 함께 쓸 수 없습니다.

- 선곡 목록, DJ, Spotify Soloist 연결 폴더, MusicKit 토큰 경로, ElevenLabs 키 파일 경로와 패널을 이어 씁니다.
  실행 중인 워커와 사용자 지정 선언의 설정을 바꾸지 않고 새 버전을 준비할 수 있습니다.
- 새 사연으로 DJ를 깨우려면 `--listener-wake-port`에 이 Mac의 MASC HTTP 포트를 지정하고
  [메일 케이블](#질문이-오면-자동으로-dj-깨우기)을 연결합니다. `masc workspace-connection --base-path "$base"`로 설정한 포트를 확인할 수 있습니다.
  방송 시작도 케이블로 제어하려면 재생용 케이블과 `--patchbay`가 별도로 필요합니다.
  기존 선언에서 `listener` 웹훅을 지웠다면 업데이트만으로 다시 켜지지 않습니다.
  기존 알림의 키를 새로 만들 때도 포트를 명시합니다.
- 선언의 `run_id`가 `evening`이라면 메일과 재생 케이블 모두 아래 예시의
  `addon:radio-dj/radio-dj`를 `addon:evening/radio-dj`로 바꾸세요.
- MASC 런타임으로 바꿀 때와 기존 런타임 패키지를 업데이트할 때는 실행 파일을 직접 지정합니다.
  `--reuse-installed --runtime-tts "$(command -v masc)"`로 전환하면 기존 ElevenLabs 패널에서
  Keeper 이름만 가져옵니다. DJ와 패널의 목소리는 런타임에서 각각 설정하세요.
- 선곡 목록을 새 파일로 교체하거나 옵션을 제거하려면 `--catalog`와 유지할 옵션을 명시해 새 선언을 준비합니다.

### 다음 멘트 미리 합성하기

곡이 끝난 뒤 합성을 기다리는 시간이 길다면 ElevenLabs 또는 MASC 런타임 음성 설치에
`--prefetch-speech`를 추가하세요. 기본값은 꺼짐입니다. 현재 설치에서 켜는 예시입니다.

```sh
# ElevenLabs
scripts/install-radio-dj-lane.py --base-path "$base" --reuse-installed --prefetch-speech
# MASC 런타임
scripts/install-radio-dj-lane.py --base-path "$base" --reuse-installed --runtime-tts "$(command -v masc)" --prefetch-speech
```

내 음성 설정에 맞는 명령 하나를 골라 출력된 선언을 방송 종료 후 저장합니다.
이후 업데이트에도 선택이 유지됩니다. 끄려면 같은 명령에서 `--no-prefetch-speech`로 바꾸세요.
macOS 시스템 음성은 이 옵션을 지원하지 않습니다.

첫 멘트는 방송을 시작할 때 합성합니다. 재생 중에 바로 다음 차례가 멘트라면 해당 화자의
목소리로 미리 합성합니다. 브라우저에서 듣는 곡은 실제 재생 신호가 들어와야 준비를 시작합니다.
합성은 한 번에 한 건씩 진행하며, 재생 순서가 올 때까지 임시 음성 파일은 열어 둡니다.
청취자 답변이 곡과 다음 소개 사이에 들어오면 준비해 둔 소개는 보관하고 답변부터 읽습니다.
화면 전용 답변은 합성하지 않습니다. 중지하거나 방송이 끝나면 남은 파일을 닫습니다.

유료 서비스에서는 방송을 중간에 꺼도 이미 요청한 음성에 요금이 붙을 수 있습니다.
음성 준비가 늦으면 다음 순서에서 기다립니다. 합성에 실패하면 해당 순서에서 방송을 멈추고
`radio_status`에 원인을 남깁니다. 재생 중인 곡은 끝까지 들을 수 있습니다.

### ElevenLabs 방송 음성

ElevenLabs에서 목소리의 **Voice ID**를 복사하고 TTS 권한이 있는 API 키를 Mac의 비공개 파일에 저장합니다. `chmod 600 "$key_file"`로 권한을 맞춥니다. 기존 설치 옵션에 `--elevenlabs-key-file "$key_file" --elevenlabs-voice-id "$voice_id"`를 넣고 `--voice` 옵션은 빼세요. 기존 설치라면 `--write` 없이 준비한 선언을 운영자 편집기에 적용합니다.

방송 멘트는 `eleven_multilingual_v2`로 합성하고, Mac에서 음성이 끝나면 다음 곡을 시작합니다. 합성할 때 ElevenLabs에 멘트 텍스트를 전송합니다. 목소리를 바꾸려면 새 Voice ID로 선언을 다시 준비합니다. [ElevenLabs TTS API](https://elevenlabs.io/docs/api-reference/text-to-speech/convert)

### MASC 런타임 방송 음성

[Radio DJ 목소리와 청취자 전사 설정](voice-options.md)에서 공급자 선택, 로컬 MLX Audio 예시,
화자별 합성과 방송 전 확인 방법을 볼 수 있습니다.

`voice-render`를 지원하는 MASC 서버를 실행하고, 같은 버전의 실행 파일을 설치 옵션 `--runtime-tts "$(command -v masc)"`로 지정합니다. 서버가 워크스페이스의 `[voice.tts]`에 연결된 HTTP TTS로 합성하고 애드온에 오디오를 보냅니다. OpenAI 호환 TTS와 ElevenLabs에서 Keeper별 목소리 설정을 사용합니다.

런타임 HTTP TTS를 직접 운영한다면 합성 결과를 **MP3**로 인코딩하세요. 성공 응답은 HTTP 2xx이고 본문은 100바이트를 넘어야 합니다. `Content-Type`은 `audio/mpeg` 등 `audio/*` 또는 `application/octet-stream`으로 보내세요.

[음성 브리지](../../docs/VOICE-RUNBOOK.md#http-speech-responses)는 파일 앞부분도 검사합니다. WAV나 Opus를 보내면서 `Content-Type`만 `audio/mpeg`로 바꾸면 해당 응답은 거절됩니다. 이 조건은 카탈로그에 등록한 로컬 음원에는 적용되지 않습니다.

이 방식의 패널 설정 파일에는 Keeper 이름을 `keepers = ["guest-keeper"]`로 적습니다. 패널마다 해당 Keeper에 지정된 런타임 음성으로 답변을 읽습니다.

`radio_status.error`와 애드온 상태 디렉터리의 `speech.log`에서 합성 실패 원인을 확인합니다. `runtime_tts_server_not_running`이면 워크스페이스 서버를 시작하고, `runtime_tts_no_tts_configured`이면 활성 HTTP TTS 엔드포인트와 모델을 확인하세요. `runtime_tts_session_unavailable`이면 로컬 운영자 세션을 확인합니다. `runtime_tts_http_403`은 워크스페이스의 권한 거절이고 `runtime_tts_provider_http_429`는 음성 공급자의 요청 제한입니다. 합성이 끝난 뒤 로컬 재생기가 실패하면 `audio_exit_숫자`로 기록됩니다.

`runtime_tts_invalid_audio`이면 공급자가 올바른 오디오 헤더와 MP3 데이터를 함께 반환하는지 확인하세요. `runtime_tts_clip_unavailable`이면 서버의 임시 파일 저장 공간과 읽기·쓰기 권한을 확인하세요. 로컬에서 합성 결과를 저장하거나 읽을 수 없을 때는 다른 공급자에게 같은 음성을 다시 요청하지 않습니다.

`masc voice-render`는 성공 시 표준 출력에 오디오를 씁니다. 실패 시 `--status-fd`로 지정한 별도 파일 디스크립터에 원인 코드만 씁니다. Radio DJ는 렌더러의 오류 출력과 응답 본문을 로그에 복사하지 않습니다.

### 음악 서비스

- **YouTube**. 영상 링크를 보내고 Keeper가 돌려준 청취 페이지를 엽니다. 연결 버튼을 누른 뒤 화면에 나타난 공식 플레이어 안에서 재생을 시작합니다. 영상이 끝나면 다음 멘트가 시작됩니다. 탭을 옮기거나 영상의 절반 넘게 화면 밖으로 나가면 일시정지합니다. 청취 페이지로 돌아와 재생을 다시 누르면 이어집니다. [YouTube IFrame Player API](https://developers.google.com/youtube/iframe_api_reference)
- **Apple Music**. [MusicKit 개발자 토큰](https://developer.apple.com/documentation/applemusicapi/generating-developer-tokens)이 든 로컬 파일을 설치 시 `--apple-music-token-file`로 지정합니다. 토큰의 허용 origin을 설정했다면 `--listener-port`로 고정한 `http://127.0.0.1:<포트>`를 사용합니다. Apple Music 송 링크를 보내고 청취 페이지에서 계정을 승인한 뒤 재생을 누릅니다. 재생은 구독 계정의 MusicKit이 처리합니다. 개발자 토큰은 청취 페이지에만 전달되며 Keeper 도구 응답에는 들어가지 않습니다. [Apple MusicKit](https://developer.apple.com/musickit/)
- **Spotify**. 페어링한 Soloist가 있으면 개별 곡 링크의 재생을 Mac에서 시작하고, Soloist가 정상 종료한 뒤 다음 멘트를 읽습니다. Spotify와 브라우저 플레이어는 서로 다른 개인 청취 방송에서 사용합니다. Soloist 설정 없이 Spotify 링크를 받으면 `radio_link`로 공식 앱에서 엽니다. [Spotify Soloist 단일 곡 모드](https://developer.spotify.com/personal/documentation/soloist/reference/command-line)

#### Spotify Soloist 연결

[Spotify의 Apple Silicon용 Soloist](https://developer.spotify.com/personal/documentation/soloist/reference/downloads-and-updates)를 내려받아 비공개 디렉터리에 풉니다. Spotify Premium 계정으로 Soloist 키를 발급받아 로컬 파일에 둡니다. `setup-api-key`를 지원하는 공식 CLI로 키를 저장한 뒤 같은 `data` 디렉터리에서 페어링합니다. 이 절차는 Soloist 2.0.0.23에서 확인했습니다. [Spotify Soloist 인증](https://developer.spotify.com/personal/documentation/soloist/concepts/authentication)

```sh
umask 077
mkdir -p "$soloist_dir/data"
"$soloist_dir/soloist" setup-api-key --data-dir "$soloist_dir/data" < "$key_file"
"$soloist_dir/soloist" --device-name "Keeper Radio DJ" \
  --data-dir "$soloist_dir/data" --cache-dir "$soloist_dir/cache" --pair
```

같은 네트워크의 Spotify 앱에서 **기기에 연결하기 → Keeper Radio DJ**를 선택합니다. 페어링이 끝나면 Radio DJ 설치 명령에 `--spotify-soloist-dir "$soloist_dir"`을 추가하고 운영자 편집기에 출력된 선언을 적용합니다. 키와 계정 정보는 Soloist에 저장됩니다. Spotify 곡 링크를 채팅에 붙이고 라디오로 재생해 달라고 요청하세요.

`radio_status`의 `spotify_exit_10`은 Soloist 빌드가 만료됐다는 뜻입니다. `spotify_exit_1`의 원인은 운영자가 애드온 상태 디렉터리의 최근 `soloist.log`에서 확인할 수 있습니다. Soloist 단일 곡 프로세스가 정상 종료하면 다음 순서로 넘어갑니다. [Soloist 종료 코드](https://developer.spotify.com/personal/documentation/soloist/reference/command-line#exit-codes)

## 방송과 대화

- “오늘 하루 어땠는지 먼저 물어봐 줘. 대답을 들으면 그 분위기에 맞는 곡 두 개를 틀어 줘.”
- “오늘 서울 날씨 이야기하고, 저녁에 듣기 좋은 곡 두 개 골라 라디오로 틀어 줘.”
- “오늘은 저녁 산책을 주제로 멘트하고 앰비언트 두 곡 틀어 줘.”
- “다음 곡 틀어 줘.” 또는 “방송 끝내 줘.”

Keeper 채팅에서 **마이크**를 누르고 브라우저의 마이크 권한을 허용하세요. 말한 뒤 **녹음 완료**를 누르면 전사된 텍스트가 채팅 입력란에 들어갑니다. 내용을 확인한 뒤 전송하세요. 이미 녹음한 파일은 **음성 파일 전사**로 열 수 있습니다. Keeper의 대화 답변은 `keeper_voice_speak`를 사용합니다. 채팅에 도구 승인 카드가 나타나면 승인 후 대화가 이어집니다. [Voice Runbook](../../docs/VOICE-RUNBOOK.md)

### 방송이 중단됐을 때

`radio_status`에 해당 방송의 `request_id`를 넣어 멈춘 순서와 오류 코드를 확인합니다. 런타임 TTS와 ElevenLabs의 `speech.log`는 멘트마다, `soloist.log`는 Spotify 곡마다 교체됩니다. 로컬 `say`는 `speech.log`를 쓰지 않습니다. 진단에 필요한 정보는 다음 시도 전에 확인하세요.

편성이 거절되면 `radio_start`의 응답을 확인하세요. 방송 기록을 만들기 전에 돌려주는 `mixed_streaming_providers`의 두 번호는 선곡표의 첫 곡을 1로 센 위치입니다. Spotify와 브라우저로 듣는 곡을 두 방송으로 나누세요.

### PlayBar 열기

방송 중 `radio-dj`에게 “지금 방송의 청취 링크 열어 줘”라고 요청하세요. DJ가 `radio_status`에서 회차를 확인하고 `radio_listen`으로 전용 링크를 받습니다. MASC 서버가 실행되는 Mac에서 링크를 열어 **플레이어 연결**을 누르세요. 주소를 아는 사람은 이 Mac에서 방송을 제어하고 이 회차의 사연을 읽을 수 있으니 공유하지 마세요. 한 번에 한 탭만 연결할 수 있습니다.

현재 DJ·패널·곡과 다음 순서를 표시합니다. 진행 막대는 끝났거나 건너뛴 순서의 수를 나타냅니다. 답변이 낭독 대기열에 들어가면 전체 순서 수도 늘어납니다. 곡은 건너뛸 수 있고 진행 중인 방송은 중지할 수 있습니다. YouTube와 Apple Music은 공식 플레이어의 재생·일시정지를 사용합니다. Spotify와 보유 음원은 Mac에서 계속 재생되므로 페이지를 열 필요가 없습니다.

### 청취자 질문과 의견

**DJ에게 보내기**에서 **질문**이나 **의견**을 선택하고 내용을 적어 **보내기**를 누릅니다. **내 사연**의 화살표로 이전·다음 사연과 답변을 볼 수 있습니다. 곡이 모두 끝난 뒤에는 **새로고침**으로 늦은 답변을 확인하세요. 새 방송이 시작되거나 워커가 재시작되면 이전 링크는 끝납니다.

방송 중 도착한 질문과 의견은 회차별로 이 Mac의 애드온 저장소에 남습니다. DJ에게 “청취자 사연을 보고 곡이 끝나면 답해 줘”라고 하면 `radio_inbox`에서 미답변 사연을 꺼냅니다. 질문을 보낸 사람의 원문은 자동으로 읽지 않습니다. DJ가 `radio_reply`로 쓴 답변만 화면에 표시하고, `on_air`를 선택하면 현재 곡 또는 다음 곡이 끝난 뒤 DJ 목소리로도 읽습니다. 방송을 멈추거나 마지막 곡이 끝난 뒤에는 `screen`으로 답합니다.

`radio_inbox`에 `request_id`와 `message_id`를 함께 넣으면 답변 하나의 상태를 다시 볼 수 있습니다. `pending`은 접수, `answered`는 화면 답변, `queued`는 낭독 대기, `spoken`은 낭독 완료입니다. 중단으로 재생 여부를 확인할 수 없으면 `unconfirmed`가 남고, 재시작해도 자동으로 다시 읽지 않습니다. 원문과 답변은 공개 재생 관측에 싣지 않습니다.

DJ를 교체해도 이전 DJ의 사연과 답변은 새 Keeper에게 전달되지 않습니다. 사연 저장에 실패하면 해당 메시지 ID로 다시 확인하세요. 방송 기록을 읽을 수 없더라도 현재 방송의 정확한 `request_id`로 정지를 요청할 수 있습니다. 이때 `stop_requested`는 정지를 요청한 상태이며 종료 확인은 별도입니다.

### 질문이 오면 자동으로 DJ 깨우기

설치 명령에 `--listener-wake-port`와 **이 Mac에서 구동 중인 MASC HTTP 포트 번호**를 넣으세요.
청취 페이지 포트(`--listener-port`)와 다릅니다. 선언을 준비하면 설치기가 워크스페이스의
`.masc/secrets/lane-webhooks/radio-dj/listener/signing`에 전용 키가 없을 때만 만듭니다.
키 내용은 선언에 들어가지 않습니다.

기존 설치에서 MASC HTTP 포트가 8935라면 다음과 같이 진행합니다. `base`와 포트는 실제 환경에 맞추세요.
런타임 음성을 쓰고 있다면 아래 업데이트 명령에 `--runtime-tts "$(command -v masc)"`도 추가합니다.

```sh
base="$HOME/work"
scripts/install-radio-dj-lane.py --base-path "$base" --reuse-installed --listener-wake-port 8935
```

방송이 끝나면 **Lanes → Add-ons → Keeper Radio DJ → 선언 파일 → 열기**에서 새 선언을 저장합니다.
웹훅을 받으려면 운영자가 승인한 설치 선언이 필요합니다. 사연 케이블 자체에는 재생 권한이 없습니다.
이어서 다음 명령으로 **저장한** 묶음과 DJ 이름을 확인하고 케이블을 추가하세요.

```sh
scripts/install-radio-dj-lane.py --base-path "$base" --connect listener
scripts/install-radio-dj-lane.py --base-path "$base" --connect listener --write
```

첫 명령은 연결할 패치를 보여 줍니다. 두 번째 명령은 설정 폴더에 `patches/radio-dj-listener.toml`을
만듭니다. 같은 파일이 있으면 그대로 둡니다. 다른 패치에 사연 출력이 이미 연결돼 있거나 대상 파일을
수정하거나 꺼 둔 경우 **Lanes → Workflows → 패치베이**에서 검토하세요. 이 명령은 알림 키를 다시
만들거나 재생 권한을 부여하지 않습니다. 자동 호출을 멈추려면 이 패치를 끕니다.

직접 연결할 때는 다음 예시에서 묶음 이름과 받는 Keeper를 설치 환경에 맞추세요.

```toml
[patch]
name = "Radio DJ listener mail"
enabled = true
operator_authority = false

[[cables]]
id = "mail-to-host"
from = "addon:radio-dj/radio-dj.out.mail"
to = "keeper:radio-dj.in.inbox"
wake = "now"
when = "any"
```

새 사연을 저장한 뒤 [서명한 알림](../../docs/guides/lane-webhooks.md)만 같은 Mac의 MASC로 보냅니다. `notification`이 `retained`이면 호스트에 알림이 기록된 상태입니다. 케이블 연결, Keeper의 실제 응답과 낭독은 따로 확인하세요. 전송을 확인하지 못하면 `unconfirmed`가 남고, 워커가 다시 시작될 때 미답변 사연의 같은 알림을 보냅니다. 케이블을 뒤늦게 연결했다면 DJ에게 받은함 확인을 요청하세요. 이 옵션을 생략하면 수동 확인(`manual`)을 사용합니다. 방송 시작용 `--patchbay`와 독립적으로 선택할 수 있습니다.

### 패널 초대

ElevenLabs를 설정한 뒤, 패널로 부를 Keeper와 해당 Voice ID를 TOML 파일에 지정합니다. 설치 스크립트에 `--panel-voices "$voices_file"`을 추가하고 준비된 선언을 적용합니다.

```toml
[voices]
guest-keeper = "your-elevenlabs-voice-id"
```

“`guest-keeper`도 패널로 불러서 오늘의 시사 주제를 한 문장으로 짚고 두 곡 틀어 줘”라고 요청할 수 있습니다. DJ가 해당 Keeper에 의견을 요청하고, 답변을 받은 뒤 지정한 목소리로 방송에 넣습니다. `radio_panel`은 설정된 이름을 보여 줍니다. 초대와 방송표는 재시작 뒤에도 이어지며, 기다리는 중에 “이번 방송 취소해 줘”라고 요청할 수 있습니다.

### 목소리로 대담하기

DJ에게 “첫 곡 전에 `guest-keeper`랑 베이스가 곡의 분위기를 얼마나 바꾸는지 얘기해 줘. 답을 듣고 한 번 더 파고들어 봐”라고 해 보세요. `guest-keeper`는 `radio_panel`에 나오는 이름으로 바꿉니다. 패널의 말투는 해당 Keeper의 개별 지시문에서 정합니다. DJ와 패널은 각자 설정한 음성으로 말합니다.

DJ가 곡을 소개하고 질문하면 실제 패널 Keeper가 답합니다. DJ는 그 답에서 한 대목을 받아 같은 패널에게 되묻거나 다른 패널을 부를 수 있습니다. 마지막에 DJ가 이야기를 정리하고 곡을 틉니다. 첫 대담은 곡을 틀기 전에 준비하므로 패널이 답하는 동안 재생이 늦어질 수 있습니다.

방송 중에는 **DJ에게 보내기**로 들어온 질문에서도 대담을 이어갈 수 있습니다. 개인 정보를 뺀 음악 주제만 DJ의 말로 새로 묻습니다. 곡이 남아 있으면 한 곡이 끝난 뒤 질문부터 DJ의 마무리까지 이어서 읽습니다. **내 사연**에는 DJ가 쓴 답변이 표시됩니다. 개인적인 사연과 늦은 답은 화면으로만 보냅니다.

| 진행 단계 | 도구와 확인할 내용 |
| --- | --- |
| 자리 정하기 | 방송 전에는 `radio_panel_plan`으로 저장한 `request_id`와 0부터 세는 `track_index`를 씁니다. 방송 중 사연에는 해당 회차의 `request_id`와 `message_id`를 씁니다. |
| 질문과 답변 | `radio_dialogue`에 위 두 값을 넣어 최근 차례를 확인합니다. `ask`에 `speaker`, 실제 위임의 `operation_id`, DJ의 `question`을 기록합니다. 후속 질문에는 직전 `after_operation_id`도 넣습니다. |
| 위임 확인 | DJ가 `masc_keeper_delegate_status`에서 대상과 완료 결과를 확인합니다. `radio_dialogue`에 `operation_id`와 `reply`의 원본 `message_id`, `text`를 보냅니다. 답변 없이 끝났으면 `unavailable: true`로 닫습니다. |
| 곡 앞에 편성 | `radio_start`의 해당 트랙에 `"dialogue": {"last_operation_id": "마지막 위임 ID", "host_reply": "DJ의 마무리 멘트"}`를 넣습니다. |
| 사연에 답하기 | `radio_reply`에 사연의 두 ID, `delivery: "on_air"`, `last_operation_id`, DJ의 `answer`를 보냅니다. 마지막 멘트가 끝나야 `spoken`이 됩니다. |

패널이 답변에 제작 메모를 덧붙일 수 있습니다. 대담 도구 `radio_dialogue`는 빈 줄로 나뉜 여러 문단을 받으면 `speech_review_required`로 확인을 요청합니다. 이때 DJ는 위임 결과와 대조한 발언 한 문단을 고쳐 쓰지 않고 `reply.spoken`에 넣습니다. 모든 문단이 방송용이면 원문 전체를 지정할 수 있습니다. 따로 고른 발언만 애드온에 `reply.text`로 저장하고 읽습니다. 말과 메모를 분리하기 어렵다면 그 답은 쓰지 않고 다시 요청합니다.

단독 코멘트인 `panel`과 `closing_panel`은 원문 전체를 읽습니다. 메모가 섞인 단독 답변은 제외합니다. 한 회차에 같은 게스트의 단독 초대는 한 번만 등록할 수 있어, 다시 물을 때는 해당 곡의 `radio_dialogue`에 새 위임을 연결합니다. 이 게스트의 쓸 수 있는 답변이 끝내 없을 때만 `unavailable_guests`에 넣습니다.

곡 앞 대담을 시작한 초안은 처음 질문한 DJ로 이어서 준비합니다. 설치를 재사용하며 DJ를 바꾼 뒤 이 초안에 게스트를 초대하거나 회차를 확정하려 하면 `dialogue_changed`가 반환됩니다. 원래 DJ로 돌아가 진행하거나 새 `request_id`로 회차를 시작합니다. 이전 버전에서 여러 DJ가 이미 한 초안에 대담을 저장했다면 새 `request_id`를 사용합니다. 이미 재생한 방송에 같은 `program_id` 신호가 다시 오면 DJ가 바뀌었어도 재생을 반복하지 않고 기존 결과를 돌려줍니다.

한 번의 위임은 대담이나 단독 패널 코멘트 중 한 곳에만 등록합니다. 중단 뒤 `radio_dialogue`에 `operation_id`만 넣으면 해당 차례와 다음 위임 ID를 다시 읽습니다. 워커는 DJ가 제출한 질문과 답변의 연결을 저장하고 일치 여부를 검사합니다. 게스트 원문 대조는 DJ가 맡습니다. 질문과 답변은 이 Mac의 애드온 저장소에 남고 공개 재생 상태에는 실리지 않습니다. 개인 DJ 대담은 인터넷으로 송출하지 않습니다.

### 요일별 편성

“매주 월·수·금 밤 9시(한국 시간)에 하루를 마무리하는 주제로 가장 최근에 나온 곡을 골라 방송해 줘”라고 요청하거나 **Work → Tasks → Schedules**에서 `radio-dj`를 깨우는 일정을 만듭니다. 다음은 `masc_schedule_create`에 넣는 예입니다.

```json
{
  "keeper_name": "radio-dj",
  "title": "밤 9시 라디오",
  "recurrence_kind": "cron",
  "recurrence_cron": "0 21 * * 1,3,5",
  "recurrence_timezone": "Asia/Seoul",
  "message": "radio-dj Skill을 읽고 오늘 날짜에 맞춰 최근 발매곡 특집을 진행해. 카탈로그에서 두 곡을 고르고 기분을 묻는 오프닝을 써 줘. 이번 wake의 occurrence_id로 방송을 시작해."
}
```

일정은 Keeper를 깨우고, Keeper가 그날의 방송표를 제출합니다. 예약 시각에 호스트와 Keeper가 실행 중이어야 합니다. Keeper가 다른 턴을 처리하고 있으면 그 턴이 끝나고 예약 메시지를 읽습니다. YouTube와 Apple Music 순서는 브라우저에서 사용자가 재생을 시작할 때까지 기다립니다. 방송 중인 플레이어에 새 방송을 요청하면 `player_busy`가 돌아옵니다.

예약 메시지에 패널 이름을 넣으면 Keeper가 그 회차의 주제로 답변을 요청합니다. 예약 시각에 준비가 시작되고, 패널 답변이 도착한 뒤 방송을 재생합니다.

### Patchbay에서 편성과 재생 연결

Keeper가 준비한 방송표를 Patchbay가 재생하게 하려면 설치 명령에 `--patchbay`를 추가합니다.
[사연 자동 알림](#질문이-오면-자동으로-dj-깨우기)도 쓴다면 두 옵션을 한 번에 지정할 수 있습니다.
아래 예시는 기존 설치에서 MASC HTTP 포트가 8935인 경우입니다. 재생만 연결하려면
`--listener-wake-port 8935`를 생략하세요. 기존 런타임 음성을 유지할 때는
업데이트 명령에 `--runtime-tts "$(command -v masc)"`도 추가합니다.

```sh
scripts/install-radio-dj-lane.py --base-path "$base" --reuse-installed --patchbay --listener-wake-port 8935
```

기존 선언을 보관하고 위에서 출력한 선언을 **Lanes → Add-ons → Keeper Radio DJ**에서 저장합니다.
진행 중인 방송이 끝난 뒤 저장하세요. 새 워커로 바뀌면 다음 명령으로 재생 케이블을 확인하고 설치합니다.

```sh
scripts/install-radio-dj-lane.py --base-path "$base" --connect playback
scripts/install-radio-dj-lane.py --base-path "$base" --connect playback --write
```

`patches/radio-dj-playback.toml`에 `radio_start` 동작을 실행할 운영자 권한이 설정됩니다.
설치 선언에서 발신 웹훅이 `radio_start`를 이미 담당하면 로컬 플레이어로 연결할 수 없어
설치기가 멈춥니다. 해당 웹훅의 용도를 먼저 확인하세요.
웹훅이 있으면 모두 `identity = { kind = "installation" }`이어야 합니다.
DJ 본인 소유의 웹훅도 설치를 그 Keeper에게만 공개합니다. Patchbay가 방송표를 재생하는 시점에는
DJ의 턴 권한을 사용할 수 없습니다. 기존 웹훅을 비공개로 유지하려면 직접 재생을 사용하세요.
사연 케이블은 별도로 `--connect listener --write`를 실행해야 합니다. 두 명령 모두 저장된 파일을
읽습니다. **Lanes → Workflows → 패치베이**에서 케이블과 마지막 전달 시각을 확인하세요.
이미 같은 출력이나 모듈의 `.out.all`을 연결했다면 기존 패치를 검토하세요.

재생 패치를 끄면 새 방송표는 `prepared` 상태로 기다립니다. 직접 재생으로 돌아가려면
`--patchbay`를 켜기 전의 선언을 복원하세요. 사연 연결도 함께 추가했다면 복원한 선언의 알림
설정도 확인합니다. 비공개 운영자 포트로 방송을 직접 시작하는 경우에는 플레이어가 바로 재생합니다.

아래는 기본 묶음에 수동으로 연결하는 예시입니다.

```toml
[patch]
name = "Radio DJ"
enabled = true
operator_authority = true

[[cables]]
id = "play-prepared-show"
from = "tool:radio_start.out.succeeded"
to = "addon:radio-dj/radio-dj.in.act:radio_start"
wake = "now"
when = "any"
```

예약을 Patchbay로 보내려면 **Work → Tasks → Schedules**에서 Keeper를 `radio-dj`로 지정하고 전달 방식으로 **Patchbay 예약 신호**를 선택합니다. `masc_schedule_create`를 쓰면 `"delivery": "patchbay"`를 넣습니다. 같은 패치에 **예약** 모듈을 추가하고 일정 ID를 고릅니다. 일정에 지정한 Keeper의 받은함으로 케이블을 연결하면 해당 Keeper가 주제와 회차 ID를 받아 편성을 시작합니다.

일정 ID에 점이나 공백이 있으면 화면에서 일정을 고를 때 주소를 자동으로 변환합니다. 예를 들어 `radio.am`의 TOML 주소는 `schedule:.radio%2Eam.out.tick`입니다. 원래 대화에 답할 수 있도록 만든 예약은 `wake = "now"` 또는 `wake = "at_tick"`으로 연결하세요. 연결이 없거나 `carry`만 있으면 실행기가 같은 회차를 다시 시도합니다.

반복 예약을 취소하면 `now`나 `at_tick`으로 Keeper의 대기열에 들어가 아직 처리되지 않은 예약 메시지도 회수됩니다. 이미 전달한 `carry` 메모는 남습니다. 재생 중인 방송은 `radio_control`의 `stop`으로 중지하세요.

```toml
[[cables]]
id = "prepare-scheduled-show"
from = "schedule:<schedule-id>.out.tick"
to = "keeper:radio-dj.in.inbox"
wake = "now"
when = "any"
```

첫 회차 전에 두 케이블을 모두 연결하고 패치를 켜서 저장하세요. 영수증에 `masc.patchbay.tick_emitted`가 남아도 편성 케이블이 그때 없었다면 그 회차는 Keeper에게 전달되지 않습니다. 나중에 연결해도 지난 회차는 다시 울리지 않습니다. 다음 회차를 기다리거나 DJ에게 별도 방송을 요청하세요.

`radio_start`는 선곡과 멘트, 패널 답변을 저장하고 정확한 방송표 ID를 신호로 보냅니다. 재생 케이블은 그 방송표를 열고 멘트가 끝날 때마다 곡을 재생합니다. 패치가 저장되지 않았거나 케이블이 꺼져 있으면 방송표는 `prepared` 상태로 남습니다. 재생을 연결한 뒤 DJ에게 `radio_start`에 기존 `request_id`만 넣어 다시 신호를 보내도록 요청하세요. 이미 저장된 방송에 패널을 추가하려면 새 요청 ID로 편성하세요.

재생 액션이 `program_changed`를 반환하면 준비할 때 기록한 곡 ID·제목·아티스트·파일 경로 또는 URL이 현재 카탈로그와 달라 재생을 시작하지 않은 것입니다. 같은 경로에 있는 파일의 바이트는 비교하지 않습니다. `radio_status`에는 `prepared`로 남습니다. 기존 `request_id`만 다시 보내면 같은 방송표가 선택됩니다. 새 음원을 확인한 뒤 기존 방송표를 `radio_control`의 `stop`으로 취소하고 새 `request_id`로 다시 편성하세요.

`out.action_completed:radio_start`는 재생을 인수했다는 신호입니다. 특정 회차가 끝났는지는 그 회차의 `request_id`로 `radio_status`를 조회하고, 현재 재생 상태는 `out.playback`에서 봅니다. `--runtime-tts`로 설치하면 DJ와 패널 각각의 런타임 목소리를 사용합니다.

### 재생 상태

`radio_status`에서 최근 방송이나 특정 `request_id`를 읽습니다. `prepared`는 Patchbay 재생 액션을 기다리는 방송표입니다. `accepted`는 플레이어가 재생 요청을 받았다는 뜻입니다. `awaiting_listener`는 브라우저에서 재생을 시작하기를 기다립니다. `playing`에는 현재 순서와 진행 수가 나옵니다. `completed`는 재생하거나 명시적으로 건너뛴 순서까지 처리했다는 뜻입니다. 실패와 중단은 `failed`, `stopped`, `interrupted`로 남습니다. 재시작에서 중단된 방송은 그 기록을 보존합니다. 새로 방송하려면 새 요청 ID로 명시적으로 시작합니다.

운영자는 애드온의 관측 화면에서 진행 수를 보거나, 비공개 운영자 MCP 포트로 방송을 조회하고 직접 제어할 수 있습니다. 기존 TUI 명령의 `<instance_id>`는 활성 설치의 인스턴스 ID입니다.

```text
/addon operator <instance_id> {"tool":"radio_status","arguments":{}}
```
