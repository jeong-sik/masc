# 주파수 24 생방송 운영

**지금 네 얘기가 다음 곡이 된다.** 한국 시각으로 두 시간마다 다른 프로그램을 엽니다. 청취자가 한 명도 없어도 방송은 진행됩니다. 중간에 접속하면 현재 시각부터 듣습니다.

- [편성표](formats.toml)는 시간대별 청취자, 목표, 주제, 음악 성향과 토론 관점을 정합니다. 실제 곡 순서와 원고는 두지 않습니다.
- [제작팀](team.toml)은 MASC의 기존 Keeper를 섭외합니다. `fm-chief`가 국장, `fm-calendar`가 편성·일정·섭외, `fm-editor`가 주제와 구성 담당입니다. 제작진은 필요할 때만 호출합니다.
- [진행자 명단](presenters.toml)의 초기 후보는 `radio-dj` 한 명입니다. 수락한 시간만 배정합니다. 개인 DJ의 로컬 재생 도구와 생방송 마이크는 분리되어 있습니다.
- [진행 지침](skills/radio-live/SKILL.md)에 따라 DJ가 지금 받은 신청과 직전 대화를 읽고 선곡 이유, 가수와 곡명, 소리의 감상 포인트를 말합니다. 패널의 답변은 본인이 작성하고 공개에 동의한 문장만 사용합니다.

진행자는 마이크를 받을 때 이번 회차에서 끝까지 말한 두 차례와 그보다 앞선 도입부를 확인합니다. 세 곡마다 긴 이야기를 할 수 있습니다. 청취자가 이야기를 더 원하면 두 곡마다, 음악을 더 원하면 짧은 소개 중심으로 진행합니다. 신청곡과 패널 대화가 우선입니다. DJ가 곡을 붙이지 않고 발언만 했다면 다음 차례에는 다시 곡을 고릅니다. 다음 곡을 미리 고정하지 않습니다.

## 청취와 신청곡

주소를 열어 **지금 듣기**를 누릅니다. 다른 창에서 일할 때는 **항상 위 미니 플레이어**를 열고 작은 창에서 다시 **지금 듣기**를 누릅니다. 지원하지 않는 브라우저는 일반 팝업을 사용합니다. YouTube 화면을 완전히 가리면 영상이 멈출 수 있습니다. 복귀 시 유효한 방송 시각을 다시 받아 해당 지점에 맞춥니다. 직접 일시정지한 영상은 재생 버튼으로 돌아옵니다.

듣는 중에 평소 빠르던 시각 조회가 지연되면, 재생 가능한 시간이 남아 있을 때 한 번 더 조회합니다. 두 요청 가운데 먼저 돌아온 정상 응답으로 방송 시각을 확인합니다. 어느 쪽도 제때 확인되지 않으면 음악을 멈춥니다. 듣고 있던 외부 곡이 아직 끝나지 않았다면 정지된 플레이어를 잠시 보관합니다. 복구 후 회차·진행자·방송 모드·곡·시작과 종료 시각이 모두 일치하고 영상이 화면에 보일 때만 현재 지점으로 이동합니다. 다른 곡이나 마이크로 넘어가면 이전 플레이어를 폐기합니다.

방송국 전환곡은 재생 시각을 확인한 뒤 한 번만 요청합니다. 처음부터 듣는 경우 약 192 KiB가 도착하면 연주를 시작할 수 있습니다. 브라우저가 부분 파일을 읽지 못하면 같은 응답을 끝까지 받습니다. DJ와 패널의 발언, 방송국 안내는 한 문단 전체를 받은 뒤 재생합니다.

방송국의 음성·전환곡은 현재 구간에만 재생할 수 있습니다. 외부 곡은 각 기기에서 [YouTube 공식 플레이어](https://developers.google.com/youtube/iframe_api_reference)로 엽니다. 광고, 지역 제한, 기기 설정이나 자동 재생 차단으로 지연될 수 있습니다. YouTube HTML5 재생 오류(코드 5)로 시작하지 못한 곡은 활성 화면에서 방송 시각을 확인한 뒤 한 번 다시 연결합니다. 사용자가 멈췄거나 자동 재생이 차단되면 직접 재생합니다. 이 창에서 소리가 시작되지 않으면 **YouTube로 듣기**로 현재 지점을 엽니다. 다른 창에서 듣는 동안에도 방송 시계는 계속 진행되며, 외부 창의 재생은 직접 관리해야 합니다. 원본 음원은 방송 서버가 내려받거나 중계하지 않습니다. 배포할 때 [YouTube 개발자 정책](https://developers.google.com/youtube/terms/developer-policies)을 확인하세요.

**신청곡**에서 원하는 방송을 고릅니다. 한글·영문 가수와 제목, YouTube 영상 주소로 등록곡을 찾을 수 있습니다. 외부 검색 버튼을 누르면 일반 검색어는 [Apple 음악 검색](https://performance-partners.apple.com/search-api)으로, 미등록 YouTube 주소의 영상 번호는 YouTube로 보냅니다. Apple은 검색과 곡 정보 링크에 사용합니다. 별도 Apple·Spotify 계정 재생은 제공하지 않습니다.

**신청**은 DJ의 다음 후보에 반영됩니다. 이번 회차에 나온 곡은 다시 틀지 않습니다. 직전 회차의 곡은 다른 후보가 없거나 실제 신청이 있을 때 다시 후보로 올라옵니다. **확인 요청**은 편집자가 해당 영상을 검토할 때까지 보류됩니다. 미확인 영상을 제목이 같은 다른 영상으로 자동 교체하지 않습니다. 반영되지 않은 신청은 다음 날 같은 프로그램으로 이월할 수 있습니다.

**선곡표**에서 DJ 선곡과 방송 사이 자작곡을 구분합니다. 재생 응답은 시각이 맞고 음소거가 풀린 플레이어에서 도착한 신호입니다. 누가 끝까지 들었는지는 알 수 없습니다.

## 실행 구성

| 실행 주체 | 맡은 일 | 보관 위치 |
| --- | --- | --- |
| MASC `radio-live` | 섭외·동의·철회와 질문 이력, Patchbay 알림 | 설치별 영구 상태의 `office.db` |
| `studio.py` | 현시점의 마이크 한 개, 동의 확인, 실시간 음성 합성, 곡 시각 결정 | `$home/records/live` |
| `intervals.py` | 공백 안내, 방송국 소유의 연주곡, 녹음 보관 기간 관리 | `$home/intervals`와 같은 방송 장부 |
| `station.py` | 편성표·신청·지금 듣기·선곡표 | 루프백 HTTP 한 주소 |

MASC와 송출기는 같은 기기의 비공개 `$home/exchange`를 통해서만 편성, 마이크, 동의, 실제 송출 결과를 교환합니다. 교환 파일은 버전과 마감이 있는 메시지입니다. 개인 대화, 모델 설정, 외부 서비스 키를 웹에 복사하지 않습니다. 웹에서 Keeper를 실행하는 경로도 없습니다. 도메인을 바꿀 때는 공개 원점, 라우팅과 패널이 동의한 공개 범위를 함께 확인합니다.

### 준비

저장소 루트에서 시작합니다. Python 3.11 이상, FFmpeg와 실행 중인 MASC 워크스페이스가 필요합니다. 예시 경로와 포트는 현장에 맞춰 바꿉니다. 웹과 음성 환경은 이 저장소의 설치 패키지 밖에 둡니다.

```sh
umask 077
base="$HOME/me"
port=8935
home="$HOME/Library/Application Support/Radio24"
mkdir -p "$home/exchange" "$home/intervals"
python3 -m venv "$home/web-venv"
python3 -m venv "$home/voice-venv"
"$home/web-venv/bin/python" -m pip install 'aiohttp==3.14.5'
"$home/voice-venv/bin/python" -m pip install 'supertonic==1.3.1'
web="$home/web-venv/bin/python"
ffmpeg=$(command -v ffmpeg)
entry=$(python3 -B scripts/stage-live-listener.py --home "$home")
release=$(dirname "$entry")
```

로컬 음성은 `$home/model`에 미리 설치한 Supertonic 3 한국어 지원 모델과 F2·M1 스타일을 사용합니다. 실행 중 모델을 자동으로 다운로드하지 않습니다. 라이브에서 ElevenLabs를 쓰려면 각 진행자·패널과 `station`에 사용할 음성 ID를 `$home/voices.json`의 JSON 객체로 지정합니다. `ELEVENLABS_API_KEY`는 두 음성 프로세스의 실행 환경에만 전달합니다. 외부 합성이 실패하면 같은 발언을 로컬에서 합성하고, 해당 프로세스는 10분간 외부 합성을 쉽니다. 리허설은 로컬에서만 합성합니다.

전환곡은 직접 만든 연주곡 중 공개를 허용한 마스터만 준비합니다. `$home/intervals/catalog.json`은 객체의 배열입니다. 각 항목에는 `key`, `title`, `genre`, `digest`, `seconds`가 들어갑니다. 음원은 44.1 kHz 스테레오 128 kbit/s 고정 비트레이트 MP3로 준비합니다. 태그와 Xing 헤더를 빼고 파일 전체의 SHA-256을 소문자 64자리로 계산합니다. `digest`는 그 값, 파일명은 `<digest>.mp3`, `seconds`는 바이트 수를 16000으로 나눈 값입니다. 디렉터리는 소유자 전용, 음원은 0600으로 저장합니다. 마스터를 먼저 배치하고 목록을 원자적으로 교체합니다. 이 목록에 외부 발표곡이나 협찬을 넣지 않습니다.

### 섭외 창구 설치

`presenters.toml`에는 실제로 연락할 수 있는 Keeper만 등록합니다. 패널 파일을 생략하면 [기본 명단](peers.toml)은 비어 있습니다. 패널이 출연 제안 수신에 동의한 뒤에만 별도 파일에 추가합니다. 명단이 없으면 설치 명령의 `--peers`와 그 경로를 빼세요. 다음 예시에서 0, 1, 7, 10은 각각 자정, 새벽 2시, 오후 2시, 저녁 8시에 시작하는 회차입니다.

```toml
outlet = "https://radio.example.org"
[peers.sangsu]
credit = "상수"
indexes = [0, 1, 7, 10]
```

```sh
python3 -B scripts/install-live-radio.py --base-path "$base" --masc-port "$port" \
  --exchange "$home/exchange" --peers "$home/peers.toml"
```

첫 실행은 소스별 패키지를 만들고 적용할 선언과 배선을 출력합니다. 신규 설치라면 같은 명령에 `--write`를 추가해 서명 키와 선언을 준비합니다. 기존 선언이 다르면 덮어쓰지 않습니다. 변경 시에는 운영자 편집기에서 표시된 선언과 배선을 검토해 같은 설치를 갱신합니다. 패널을 추가하면 먼저 같은 명령에 `--provision-only`를 주어 누락된 서명 키를 준비합니다. 기존 배선과 선언은 유지됩니다. MASC가 선언을 적용하고 `radio-live` 패치가 켜졌는지 확인합니다. 설치 자체가 Keeper를 생성·기동하거나 기존 제작진의 자동 호출을 켜지는 않습니다.

### 편성, 현장 질문, 출연 기록

```sh
desk() {
  python3 -B scripts/live-radio.py --base-path "$base" --masc-port "$port" "$@"
}
desk grid
desk invite --host radio-dj --request opening-day-1
desk lookup opening-day-1
```

모든 시간대를 맡길 때는 `--slots`를 생략합니다. 일부만 제안하려면 `--slots 0 1`처럼 지정합니다. `--since`는 `grid`의 시작 시각을 유닉스 초로 받습니다. 연결이 끊겼으면 같은 `--request`로 조회합니다. 접수 번호를 바꾸며 재전송하지 않습니다. 진행자가 `live_radio_desk`로 공개 조건을 읽고 `live_radio_rsvp`로 결정합니다. `desk booking "$ticket"`의 `status`가 `accept`이고 `grid`에 본인이 있어야 편성됩니다.

```sh
desk focus "$start" '우리 동네의 첫차를 한 시간 앞당기면 누구의 아침이 바뀔까?'
desk panels --start "$start"
desk agreement "$question_id"
```

`focus`는 진행자가 이미 열어 본 차례의 질문을 바꾸지 않습니다. `start`는 `grid`의 해당 회차 시작 시각입니다. `question_id`는 `panels`에 표시된 `id`입니다. 다음의 기록은 서로 다른 질문에 답합니다.

| 기록 | 알 수 있는 것 |
| --- | --- |
| 편성 | 어느 요일 공통 시간대에 누가 진행을 수락했는가 |
| 질문 | DJ가 공개 방송에서 어떤 질문을 했고 대상 Keeper가 열어 봤는가 |
| 출연 합의 | 이번 질문에 대해 누가 어떤 문장의 공개에 동의했는가 |
| 장부 | 수락 이후 철회, 만료, 송출 시작 확인과 실제 출연이 어떻게 끝났는가 |
| Patchbay | 어떤 통지가 언제 발급되고 전송을 시도했으며 인수 확인이 돌아왔는가 |

1. `live-desk-<진행자>`는 초대와 현재 마이크를 전달합니다. `now`로 깨워도 답변·출연 이력은 따로 확인합니다.
2. DJ가 `live_radio_speak`에 실제로 읽을 질문과 대상을 넣습니다. `keeper_peer_ask`로 같은 마이크에 질문을 연결할 수도 있습니다. 소개가 끝나고 곡이 시작돼야 `peer-<패널>`이 질문함을 알립니다. 웹훅에는 대본과 개인 대화를 넣지 않습니다.
3. 패널은 `keeper_peer_inbox`로 질문을 확인하고 `keeper_peer_answer`로 거절하거나 동의한 한 문단을 직접 보냅니다. 미열람 상태에서 한 번만 다시 알립니다. 열람하지 않은 채 만료된 제안은 거절 수에 넣지 않습니다.
4. DJ는 해당 답변을 읽고 직접 반응합니다. 패널의 음성을 내보내기 직전에 현재 마이크와 동의를 재확인합니다. `keeper_peer_withdraw`로 철회할 수 있습니다. `keeper_peer_status`로 당사자가 진행을 봅니다.
5. `agreements-<진행자>`는 결과를 `carry`로 보냅니다. 새 턴을 깨우지 않아도 `notifications`에 인수 확인이 남습니다. `accepted`는 공개 동의, `performed`는 패널 발언의 송출 완료입니다. 누군가 실제로 끝까지 들었다는 뜻은 아닙니다.

이 질문 도구의 권한은 `radio-live`에 등록된 당사자에게 한정됩니다. 사람의 판단을 묻는 MASC 도구와 독립적입니다. 제작진의 `panels`와 `agreement`는 동의·전달·출연 상태를 보여 주며 비공개 답안을 보여 주지 않습니다.

### 송출 시작과 교체

MASC와 같은 OS 사용자로 다음 명령을 각각 별도 프로세스에서 실행합니다. 교환 디렉터리와 음원은 동일한 소유자만 읽을 수 있습니다. 운영 환경에서는 같은 인자를 서비스 관리자에 등록하고 종료 신호는 SIGTERM을 사용합니다. 방송용 주소는 프록시에서 `station.py`로만 연결합니다. 원래의 Host와 Origin이 유지되어야 합니다.

```sh
origin=http://127.0.0.1:19424
"$web" -I -B "$release/station.py" --home "$home" --port 19424 --origin "$origin" --mode live
"$web" -I -B "$release/studio.py" --home "$home" --ffmpeg "$ffmpeg" --mode live
"$web" -I -B "$release/intervals.py" --home "$home" --ffmpeg "$ffmpeg" --mode live
```

공개 도메인을 쓰려면 `origin`을 해당 HTTPS 원점으로 바꿉니다. 주소 끝에 슬래시를 붙이지 않습니다. 별도 연습 환경에서는 첫 두 프로세스에만 `--mode rehearsal`을 주고 로컬 원점과 분리된 교환 폴더를 씁니다. 공개 청취기와 마이크를 동시에 공유하지 않습니다.

- 송출 중에는 DJ 멘트와 동의한 패널 발언이 우선입니다. 곡이 끝날 때까지 답이 없으면 마지막 몇 초 동안 전환 안내를 준비할 수 있습니다. 실제로 마이크가 비어야 안내를 재생합니다. 자작곡은 원본을 검증하고 방송국 제작 사실과 곡명을 안내한 뒤에만 시작합니다. 안내와 연주 도입부를 넣을 시간까지 확보합니다. DJ가 돌아오면 보통 연주 시작 5초 뒤부터 마이크를 넘깁니다. 철회, 마이크 기한과 회차 종료 시각이 우선입니다. 다음 편성이 취소되면 진행 중이던 예고도 무효가 됩니다.
- 응답을 기다리는 도중에 다음 곡이 더는 시간 안에 들어가지 않으면 마무리 발언으로 넘어갑니다. 마감까지 안내 자체가 들어가지 않거나 진행 동의·송출 시계가 확인되지 않으면 청취기는 대기합니다. 지난 녹음으로 메우지 않습니다.
- 일시 중지하려면 송출기와 전환곡 프로세스를 서비스 관리자에서 멈추고, 청취기는 `--mode off`로 실행합니다. 이 모드에서도 편성과 신청곡은 남습니다. `desk revoke "$ticket"`은 해당 제안에 포함된 모든 진행 시간대를 철회하므로 단순한 재시작에는 사용하지 않습니다.
- 배포 전에 `stage-live-listener.py`로 새 릴리스를 준비합니다. `formats.toml`과 진행자 공개명 등 수락 조건이 바뀌면 영향받는 초대를 다시 받아야 합니다. 기존에 진행 중인 외부 곡은 새 목록에도 같은 정보가 있어야 합니다. 목소리·패널·마이크는 새 프로세스에 인계하지 않습니다.
- 처음 이 버전으로 교체할 때는 청취기(`station.py`)를 먼저 갱신합니다. 새 청취기는 정규 곡의 송출 파일과 장부의 재생 행이 일치해야 곡을 내보냅니다. 기존 청취기는 장부에 아직 반영되지 않은 파일도 재생할 수 있습니다.
- 외부 곡이 진행 중이고 마이크가 닫혔을 때 새 릴리스에서 `"$web" -B "$release/handover.py" --home "$home"`를 실행한 뒤 즉시 기존 `studio.py`를 정상 종료하고 새 버전을 시작합니다. 인계 직후 장부의 해당 곡 최종 상태가 `studio_transferred`이고, `/on-air`의 `id`, `started`, `until`이 교체 전과 같은지 확인합니다. 장부에 인계가 기록된 뒤에도 게시가 늦으면 `transfer_expired`가 남을 수 있습니다. 이때는 새 마이크를 기다립니다.

### 청취 확인과 기록

```sh
curl -fsS "$origin/station"
curl -fsS "$origin/on-air"
curl -fsS "$origin/playlist"
curl -fsS "$origin/playlist?kind=intervals"
python3 -B scripts/live-radio-records.py --home "$home" --start "$start"
python3 -B scripts/live-radio-records.py --home "$home" --pending
```

공개 선곡표는 최근 곡부터 보여 줍니다. `before`가 있으면 같은 목록의 다음 페이지에 사용합니다. `cued`는 곡 전환, `reported_error`는 재생 실패 신고, `observed`는 재생 시작 응답을 뜻합니다. 사내 회차 조회의 `closing_words`는 송출을 끝낸 마무리 발언만 보여 줍니다. 대화는 `breaks`와 `panels`, 원래 접수는 `requests`, 이번 방송에 반영된 신청은 `fulfilled_requests`, 차례별 중단 사유는 `ticket_decisions`에서 확인합니다.

`/on-air`에서 전환 구간은 `kind=voice`이며 `interval=notice`는 음성 안내, `interval=music`은 자작곡입니다. 사내 기록 `intervals`의 `played`는 실제 연주 송출을 시작한 시각입니다. 안내만 나가면 공개 전환곡 목록에 포함되지 않습니다. `music_seconds`는 종료까지 기록된 연주 구간의 길이이며, 시작 또는 종료 기록이 없으면 `null`입니다. 청취자별 재생 시간은 측정하지 않습니다.

첫 송출 파일의 게시나 장부 반영에 실패하면 곡 신청은 미처리로 남습니다. 기록을 확인할 때는 신청 처리와 개별 청취기의 재생 시작을 구별합니다. 이전 버전에서 이미 사용 처리한 신청은 자동으로 복원되지 않습니다.

미확인 신청은 `--pending`에서 확인합니다. 공식 게시자, 영상 ID, 재생 가능 여부와 전체 길이를 확인한 후 [등록 목록](library.json)에 추가하고 청취기와 송출기를 갱신합니다. YouTube 링크를 신청한 경우 영상 ID가 일치해야 풀립니다. DJ 선곡은 계속 현장에서 결정합니다.

녹음은 해당 구간의 종료 시각부터 7일 뒤 정리 대상이 됩니다. 전환곡 프로세스가 약 10분마다 확인합니다. 소유권·크기·해시가 확인된 녹음만 지웁니다. 방송국의 원본 연주곡과 원고, 토론 결과, 선곡표는 유지합니다. `--mode rehearsal`은 연습 장부만 읽습니다.

정리 도중 멈췄다면 `.retiring` 파일과 장부를 그대로 두고 같은 모드로 다시 실행합니다. 삭제 직전의 확인 기록을 바탕으로 정리를 이어 갑니다. 기존 이름으로 다른 녹음이 생겼거나 확인 기록 없이 파일이 사라졌다면 해당 항목을 수동으로 확인합니다.

### 이전 방송국 녹음 이관

송출이 끝난 이전 방송국의 디렉터리 하나와 목록 파일 하나를 준비합니다. 현재 방송국과 같은 파일 시스템에 있는 본인 소유의 디렉터리여야 합니다. 목록에는 옮길 녹음만 기재합니다. 아래 값은 형식 예시입니다. 각 파일의 실제 이름, SHA-256, 바이트 수와 방송 종료 시각(유닉스 초)을 입력합니다. 파일은 소유자만 접근 가능한 일반 파일로, 확장자는 `.wav`, `.mp3`, `.pcm` 중 하나여야 합니다.

```json
{
  "archive": "previous-studio",
  "files": [
    {
      "name": "show-01.mp3",
      "sha256": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
      "size": 160000,
      "ended": 1797094800
    }
  ]
}
```

```sh
python3 -B scripts/archive-radio-recordings.py --home "$home" \
  --source "$HOME/previous-studio/audio" --inventory "$HOME/previous-studio/inventory.json"
```

기본 실행은 파일을 옮기지 않고 검증합니다. `mode`가 `verified`이고 파일 수와 용량이 맞으면 같은 명령 끝에 `--move`를 붙여 이관합니다. 원래 방송 종료 시각을 기준으로 보관하므로 이미 7일이 지난 녹음은 다음 정리 때 삭제 대상입니다.

### 소리가 없을 때

1. `/station`에서 모드와 수락된 진행자를 확인하고 `/on-air`에서 `kind`, `now`, `until`, `valid_until`을 비교합니다. `voice`라면 유효한 동안만 `/voice/<id>.mp3`를 받을 수 있습니다. `song`이면 영상 재생 상태와 기기 음소거를 봅니다.
2. `waiting`이 길면 `desk grid`와 `desk panels`, 해당 회차의 마이크 제출·취소 기록, 모델 한도, 음성 서비스와 장부 저장 공간을 차례로 확인합니다. Patchbay 수신 확인만으로 마이크가 처리됐다고 판단할 수 없습니다.
3. MASC 교체 후 `microvm_shim_other_source`가 보이면 서버와 설치된 shim의 소스 버전, 해당 Keeper의 이전 실행 결과와 현재 턴을 확인합니다. 작업 중인 게스트의 볼륨을 지우지 마세요. 버전이 일치하는 설치에서 해당 Keeper의 유휴 게스트만 갱신한 뒤 실제 읽기 전용 Execute와 다음 생방송 발언을 각각 확인합니다.
4. 설치 과정의 검색·합성 테스트에서는 개인 사연을 보내지 않습니다. 공개 청취기 테스트를 위해 가짜 신청이나 재생 투표를 넣지 않습니다.

```sh
"$web" -B -m unittest discover -s addons/tests -p 'test_live_*.py'
node --test addons/tests/live_player.mjs
```
