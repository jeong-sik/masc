# Keeper Radio Station

**주파수 24**는 MASC 안에서 제작진이 두 시간마다 진행자를 바꾸는 개인 청취용 방송국입니다. 설치한 Mac에서 여러 브라우저가 같은 시점의 방송을 듣습니다. 청취를 중지해도 편성 시계는 계속 갑니다. 인터넷 공개 송출은 기본 구성에 없습니다.

[방송국 설정](station.toml)에서 이름, 시간대, 청취자, 편집 관점, 음악 취향, 진행자와 패널, 독촉 시각을 바꿀 수 있습니다. [기존 개인 DJ](../radio-dj/README.md)의 설정과 재생 기록은 그대로 둡니다. 개인 DJ의 곡 목록을 같이 쓸 수 있습니다.

## 제작과 송출

```mermaid
flowchart LR
  clock["편성 시계"] --> calendar["일정 담당"] --> grid["편성 담당"]
  grid --> topic["주제 선정"] --> booking["패널 섭외"] --> writer["대본 작가"]
  writer --> dj["DJ 도입·선곡"] --> a["패널 A 입장"] --> b["패널 B 반론"]
  b --> cross["DJ 반문"] --> ra["A 재반론"] --> rb["B 답변"]
  rb --> close["DJ 정리"] --> chief{"국장 검토"}
  chief -->|승인| studio["음성 합성·길이 확인"] --> take{"정시 선택"}
  chief -->|재섭외| booking
  clock --> take
  take -->|준비 완료| air["본방"]
  take -->|미완성·고장| backup["예비 음악"]
  air --> log["송출 기록"]
  backup --> log
```

편성표는 기준일 자정부터 7,200초마다 다음 칸이 시작합니다. 12칸마다 프로그램 순서를 반복하고 DJ와 패널 순번은 자정에도 이어집니다. 서울에서는 매일 짝수 시각에 교대합니다. 일광 절약 시간이 있는 지역은 실제 경과 시간을 지키므로 시계에 표시되는 시각이 달라집니다. 기본 예시는 가상의 방송국이며 정치적 관점은 역할 지시입니다.

| 한국 시간 | 프로그램 | 청취자 | 주제의 출발점 |
|---|---|---|---|
| 00–02시 | 새벽의 불빛 | 야간 근무자 | 심야 교통 |
| 02–04시 | 잠들지 않는 방 | 창작자 | 소음과 공연장 |
| 04–06시 | 첫차를 기다리며 | 새벽 노동자 | 아침 시장과 물류 |
| 06–08시 | 아침의 선택 | 이른 출근길 | 교통 요금과 배차 |
| 08–10시 | 출근길 광장 | 통근·통학 중인 청취자 | 원격 근무와 지역 상권 |
| 10–12시 | 동네의 발견 | 상인과 단골 | 시장과 온라인 주문 |
| 12–14시 | 점심의 원탁 | 점심시간의 직장인 | 급식과 먹거리 가격 |
| 14–16시 | 오후의 실험실 | 연구자와 학습자 | 학교에서의 AI 사용 |
| 16–18시 | 하교 종소리 | 학생과 가족 | 방과 후 돌봄 |
| 18–20시 | 퇴근선 | 직장인과 교대 근무자 | 근무시간과 임금 |
| 20–22시 | 저녁의 논쟁 | 저녁 식탁의 가족 | 빈집과 공공 주택 |
| 22–24시 | 마지막 전철 | 혼자 사는 청취자 | 고립과 공동체 공간 |

예를 들어 밤 열 시에는 “주민들이 늦은 밤에도 도서관을 쓰려면 누가 운영비를 내야 할까?”를 네 코너로 풉니다. 첫 30분은 이용자의 필요, 다음은 야간 노동자의 조건, 세 번째는 비용과 반례, 마지막은 시범 운영 조건입니다. 각 코너는 DJ 도입 → 음악 → 두 입장 → 음악 → DJ 반문과 두 답변 → 음악 → DJ 정리 순입니다. 작가가 질문을 만들고 각 화자가 앞선 발언을 읽고 자기 몫을 녹음용 원고로 제출합니다. 원고를 내는 화자는 자기 차례에 네 코너를 한 번에 준비합니다.

- 진행자 5명은 지역 공동체·시장 자유주의·생태·시민 자유·전통과 재정 책임을 서로 다른 비중으로 다루며 두 장르씩 선호합니다. 섭외 담당은 노동·상업·지역 자치·실증 연구 관점의 패널 4명 중 2명을 배정합니다. DJ가 직접 고른 곡을 순환하며 음악 구간이 끝나면 긴 곡을 페이드아웃합니다.
- 방송 4시간 전 일정 담당을 깨웁니다. 다음 단계가 열리면 그 담당자에게 바로 신호를 보냅니다. 기본 독촉은 방송 120·60·30·15·5분 전입니다. 해당 단계가 열려 있는 동안에만 담당자와 일정 담당, 국장에게 보냅니다. 같은 사람에게 같은 시점의 자동 독촉과 상급자 알림을 겹쳐 보내지 않습니다.
- 호출은 설치별 비밀키로 서명한 로컬 웹훅 → 전용 Patchbay 출력 → 지정한 Keeper의 `in.inbox` 순입니다. 한 회차의 실제 호출 예는 `addon:radio-station/radio-station.out.page-fm-calendar` → `keeper:fm-calendar.in.inbox`입니다. `wake = "now"`도 이미 수행 중인 턴이나 모델 대기를 건너뛸 수 없습니다. 정시 송출은 워커의 독립 시계가 결정합니다.
- 편성·승인·현장 송출은 서로 다른 기록입니다. 국장이 승인한 후 네 코너의 음성을 미리 합성하고 길이를 실측합니다. 정시에는 완성된 한 회차 또는 예비 음악을 선택합니다. 늦은 승인이 이미 시작된 회차를 가로채지 않습니다.

시간 경계와 부족분 처리에는 [LibreTime의 편성 방식](https://libretime.org/docs/stable-3.x/user-manual/scheduling-shows/)을, 상위 음원이 끊겼을 때의 대체 순서에는 [Liquidsoap의 소스 전환](https://www.liquidsoap.info/doc-dev/composition)을 참고했습니다.

## 설치 준비

Python 3.11 이상, FFmpeg, `masc-native-addon-launcher`를 포함한 MASC 설치가 필요합니다. 다음 예시는 이 방송국 전용으로 초기화한 워크스페이스에서 실행합니다. `base`와 `port`는 자신의 경로와 **MASC HTTP 포트**로 바꾸세요.

```sh
base="$HOME/work/radio"
port=8936
mkdir -p "$base"
masc init --base-path "$base"
masc workspace-connection --base-path "$base" --port "$port" --save
```

1. [설치 안내](../../docs/INSTALL.ko.md)대로 모델과 샌드박스를 준비합니다. 예시의 Docker `base` 이미지를 해당 워크스페이스의 이미지 카탈로그에 등록하세요. Apple Container를 쓴다면 아래 `--new-crew docker`를 `--new-crew apple_container`로 바꿉니다. `--sandbox-image`로 등록된 다른 이미지 이름도 지정할 수 있습니다.
2. `runtime.toml`의 기본 모델 또는 각 Keeper의 `[runtime.assignments]`에 **도구 호출이 되는 모델**을 지정합니다. `[autonomous]`의 `enabled`가 켜져 있어야 `on_demand` 제작진도 기동합니다. 이 설정은 같은 워크스페이스의 다른 Keeper에게도 적용됩니다. 설치기는 런타임·공통 프롬프트를 수정하지 않습니다. `[skills]`가 없는 최소 구성에서는 방송국 Skill이 등록되지 않습니다. 필요한 경우 [기본 설정의 Skill 부분](../../config/runtime.toml)을 참조해 기존 소스와 검색 순서를 보존한 채 설정하세요. 생성되는 제작진은 샌드박스 네트워크와 네이티브 도구, 외부 서비스 연결 도구를 사용하지 않으며 방송국 Skill을 선택합니다. 시사 자료를 확보할 수 없으면 가상 논제로 진행합니다.
3. Mac에서는 `say -v '?'`에 표시되는 한국어 음성 이름을 확인합니다. 각 화자의 `voice`를 설치한 음성으로 바꿉니다. MASC TTS로 합성하려면 `--runtime-tts "$(command -v masc)"`를 지정하고 [화자별 음성](../radio-dj/voice-options.md)을 설정하세요. 이때 Keeper 이름으로 음성을 고르며 설정한 공급자에 방송 원고가 전송될 수 있습니다.
4. [곡 목록 형식](../radio-dj/README.md#설치)에 맞는 보유 음원을 준비하세요. `reserve`에 있는 모든 곡과 각 DJ가 선호하는 장르의 곡이 적어도 하나씩 필요합니다. 브라우저 승인이나 계정 연결이 필요한 URL은 무인 송출 목록에서 제외합니다. 설정한 장르와 예비곡에 해당하는 로컬 파일을 설치할 때 44.1kHz 스테레오 PCM으로 변환합니다.

음원이 없으면 예제의 다섯 곡을 로컬에서 만들 수 있습니다. NumPy로 직접 합성하며 새 디렉터리를 사용합니다. 긴 방송의 선곡이 반복되지 않도록 실운영에는 곡을 충분히 추가하세요.

```sh
uv run --no-project --with numpy python scripts/radio-station-music.py "$base/music"
```

## 방송국 열기

아래 명령은 방송국 패키지를 준비하고 설정을 출력합니다. 디스크에는 준비된 패키지가 남습니다. `--write`를 붙여 실행하면 신규 Keeper 설정, Patchbay 케이블, 서명 키와 Add-on 선언을 만듭니다. 기존 제작진 이름을 연결한다면 `--new-crew`를 빼고 [역할별 지침](skills/radio-station/SKILL.md)을 적용하세요.

```sh
python3 scripts/install-radio-station.py --base-path "$base" --masc-port "$port" \
  --catalog "$base/music/tracks.toml" --new-crew docker
```

```sh
python3 scripts/install-radio-station.py --base-path "$base" --masc-port "$port" \
  --catalog "$base/music/tracks.toml" --new-crew docker --write
masc start --base-path "$base" --host 127.0.0.1 --port "$port"
```

기본 `--station` 파일은 [station.toml](station.toml)입니다. 편성표의 제목·관점·청취자, 역할별 Keeper 이름, 장르, 준비 시각과 예비곡을 바꾼 복사본을 지정할 수 있습니다. 기존 파일과 값이 다르면 설치기가 덮어쓰지 않습니다. 업데이트는 방송 사이에 준비한 선언과 케이블을 운영자 편집기에서 확인해 적용하세요. 이름을 바꾼 경우 새 수신자의 키가 필요합니다. 같은 상태 저장소의 두 시간 경계가 달라지는 시간대 변경은 새 워크스페이스에서 전환하세요. 명단이나 곡 목록을 바꾸면 대기 회차는 이전 원고를 이력에 남기고 다시 제작합니다.

새 터미널에서 로그인한 후 방송 상태를 읽습니다.

```sh
masc login --base-path "$base" --port "$port"
station=(python3 scripts/radio-station.py --base-path "$base" --port "$port")
"${station[@]}" check
"${station[@]}" grid
"${station[@]}" status
"${station[@]}" listen
```

- `check`는 적용된 패키지 리비전, Skill 출처, 지정된 수신자와 즉시 호출 설정을 검사합니다. `problems`가 비어 있지 않으면 종료 코드 1을 반환합니다. `recent_wakes`는 케이블별 마지막 기동 이력으로, 이전 회차의 호출일 수 있습니다. **Lanes → Workflows → Patchbay**에서 각 선의 받는 사람이 맞는지 확인합니다. **Keepers**에서 전원이 기동했고 방송국 도구를 읽는지 봅니다. 예제에는 15명이 있습니다. 케이블이 보이더라도 원고가 도착했는지는 따로 확인합니다.
- `listen`이 출력한 비공개 주소를 **서버와 같은 컴퓨터**에서 열고 재생 버튼을 누릅니다. 주소를 공유하지 마세요. 다시 기동하면 새 주소를 받습니다. `--listen-port`로 청취 전용 포트를 고정할 수 있습니다. TUI의 운영자 포트에서도 `/addon operator <instance_id> {"tool":"station_listen","arguments":{}}`을 사용할 수 있습니다.
- `grid`에서 회차의 `start` 숫자를 골라 `"${station[@]}" log "$start"`로 조회합니다. `grid --at "$start"`는 그 회차부터 하루를 읽습니다. 제작진은 같은 값을 `station_log`와 `station_grid`로 확인합니다. 긴 제출 이력은 CLI가 `next_cursor`를 따라 다음 페이지까지 읽습니다.

## 결방 대응과 기록 읽기

| 보이는 상태 | 확인하고 할 일 |
|---|---|
| `writing` | `step`과 `waiting_for`가 현재 담당입니다. `pages[].event`는 MASC 웹훅 접수증입니다. 제출 이력의 `actor`와 `action`에서 실제 기고를 확인하세요. |
| 알림은 있지만 무응답 | 프로필의 `activation_mode`, 모델의 실제 도구 호출, Patchbay 수신 대기를 확인합니다. 담당자에게 `keeper_tool_search`로 `station_desk`와 배정에 나온 `tool`을 불러와 역할별 작업을 제출하도록 요청하세요. 복구 뒤 국장과 일정 담당은 `station_remind`로 미제출자를 다시 부를 수 있습니다. |
| DJ·패널 결원 | 국장이 `station_return`으로 이미 제출된 `grid` 또는 `book`부터 다시 요청합니다. 편성 담당은 원래 DJ와 결원 근거를, 섭외 담당은 변경 사유를 남깁니다. 이후의 발언과 승인은 다시 받습니다. |
| `approved` → `render_failed` | `error`에서 합성·디코딩·코너 초과를 확인합니다. 목소리를 복구하면 국장이 `review`로 반려해 다시 승인하고, 긴 원고라면 해당 발언 단계부터 다시 제작합니다. |
| `ready` | 다음 정시를 기다리는 완성본입니다. `feed`는 정시에 고른 방송입니다. 실제로 보낸 소리는 `coverage.spans`에서 확인합니다. |
| `reserve` → `memory` | 예비 목록에서 디스크를 읽을 수 없으면 메모리에 미리 올린 온전한 곡을 순환합니다. 매체를 복구하고 다음 방송의 준비를 확인하세요. |
| `unobserved_seconds` | 서버 중단, 중간 기동, 시간 도약, 저장 실패로 송출을 확인할 수 없는 구간입니다. 재시작하면 현재 시점부터 이어지며 빠진 구간을 재방송했다고 표시하지 않습니다. |

`draft`에는 주제와 출처, 선곡, 질문, 두 입장과 반론이 남습니다. `draft.close`에서 합의·이견·후속 조사거리를 읽습니다. 반려되기 전 제출과 반려 사유는 `history`에 남습니다. `coverage.full_show_emitted`는 본방 오디오 7,200초 전부가 로컬 송출 버퍼에 전달됐을 때 참입니다. 승인된 대화의 질과 청취자가 실제로 들었는지는 별도로 검토하세요.

이 방송국의 연속성은 살아 있는 단일 MASC 호스트와 정상적인 초기 예비 음원에 의존합니다. 시스템 절전, 워커 교체, 저장 장치 고장, 네트워크 장애 중에도 청취자가 무조건 듣는다는 보장은 없습니다. 방송 원고·발언과 송출 이력은 Add-on 전용 SQLite에, 합성 음성과 방송표는 워커의 영속 상태에 보관합니다. 디스크 사용량을 관찰하세요. 자동 삭제하지 않습니다. 중단하려면 방송국 패치를 끄고 **Lanes → Add-ons**에서 방송국 선언을 비활성화하세요. 패치만 끄면 새 독촉 전달은 멈추지만 워커가 내보내는 방송은 계속됩니다.
