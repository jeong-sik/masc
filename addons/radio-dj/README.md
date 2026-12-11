# Keeper Radio DJ

Keeper가 주제를 고르고 직접 쓴 멘트와 곡을 번갈아 재생합니다. 플레이어는 MASC 서버가 실행되는 Mac의 기본 오디오 출력으로 소리를 내고, 앞 순서가 끝나면 다음 순서를 시작합니다. 방송 길이는 선택한 곡과 멘트로 정해집니다.

## 설치

macOS, Python 3.11 이상, `masc-native-addon-launcher`가 있는 MASC 호스트에서 실행합니다. 먼저 MASC에서 `radio-dj` Keeper를 만들고 본인이 사용하는 모델을 연결합니다. [Keeper 진행 지침](keeper-instructions.md)을 붙여 넣고, 예약 방송을 위해 활성화 방식을 `on_demand`로 둡니다. Keeper의 샌드박스 설정은 워크스페이스의 기존 모델과 실행 환경에 맞춥니다.

재생할 파일을 한 디렉터리에 모으고 같은 디렉터리에 `tracks.toml`을 작성합니다. 파일로 보유한 음원만 카탈로그에 넣습니다. 각 곡의 ID는 고유해야 하며, `released_on`을 적어 두면 Keeper가 최근 발매곡부터 살펴볼 수 있습니다.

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
```

```sh
scripts/install-radio-dj-lane.py --base-path ~/work --catalog ~/Music/radio/tracks.toml --keeper radio-dj --write
```

`--voice`에 `say -v '?'`가 표시하는 이름을 주면 방송에서도 그 목소리를 씁니다. 생략하면 Mac의 기본 음성입니다. 파일은 카탈로그 디렉터리 안의 WAV, AIFF, CAF, FLAC, M4A, MP3을 지원합니다. 카탈로그를 수정하면 다음 방송을 준비할 때 새 목록을 읽습니다. 설치 스크립트에서 `--write`를 생략하면 준비한 패키지의 선언을 출력합니다. 기존 선언을 업데이트할 때는 **Lanes → Add-ons**의 운영자 편집기에 이 선언을 적용합니다.

**Lanes → Add-ons → Keeper Radio DJ**에서 설치 상태를 확인합니다. 플레이어는 MASC가 인증한 `--keeper`의 호출과 비공개 운영자 호출을 받습니다. 다른 Keeper에는 카탈로그와 방영 기록을 공개하지 않습니다. 음악 계정 대신 운영자가 등록한 파일을 사용합니다.

## 방송과 대화

- “오늘 하루 어땠는지 먼저 물어봐 줘. 대답을 들으면 그 분위기에 맞는 곡 두 개를 틀어 줘.”
- “오늘은 저녁 산책을 주제로 멘트하고 앰비언트 두 곡 틀어 줘.”
- “다음 곡 틀어 줘.” 또는 “방송 끝내 줘.”

Keeper 채팅에서 **마이크**를 누르고 브라우저의 마이크 권한을 허용하세요. 말한 뒤 **녹음 완료**를 누르면 전사된 텍스트가 채팅 입력란에 들어갑니다. 내용을 확인한 뒤 전송하세요. 이미 녹음한 파일은 **음성 파일 전사**로 열 수 있습니다. Keeper의 대화 답변은 `keeper_voice_speak`를 사용합니다. 라디오 방송 멘트는 로컬 TTS로 음악과 같은 출력에서 차례대로 재생됩니다. [Voice Runbook](../../docs/VOICE-RUNBOOK.md)의 STT/TTS 설정을 따릅니다. 채팅에 도구 승인 카드가 나타나면 승인 후 대화가 이어집니다.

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

일정은 Keeper를 깨우고, Keeper가 그날의 방송표를 제출합니다. 예약 시각에 호스트와 Keeper가 실행 중이어야 합니다. Keeper가 다른 턴을 처리하고 있으면 그 턴이 끝나고 예약 메시지를 읽습니다. 방송 중인 플레이어에 새 방송을 요청하면 `player_busy`가 돌아옵니다.

### 재생 상태

`radio_status`에서 최근 방송이나 특정 `request_id`를 읽습니다. `accepted`는 방송표를 받았다는 뜻입니다. `playing`에는 현재 순서와 진행 수가 나옵니다. `completed`는 재생하거나 명시적으로 건너뛴 순서까지 처리했다는 뜻입니다. 실패와 중단은 `failed`, `stopped`, `interrupted`로 남습니다. 재시작에서 중단된 방송은 그 기록을 보존합니다. 새로 방송하려면 새 요청 ID로 명시적으로 시작합니다.

운영자는 애드온의 관측 화면에서 진행 수를 보거나, 비공개 운영자 MCP 포트로 방송을 조회하고 직접 제어할 수 있습니다. 기존 TUI 명령의 `<instance_id>`는 활성 설치의 인스턴스 ID입니다.

```text
/addon operator <instance_id> {"tool":"radio_status","arguments":{}}
```
