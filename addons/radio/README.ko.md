# MASC 라디오 듣는 법

방송국에서 받은 링크를 열고 **방송 듣기**를 한 번 누르세요. 멘트와 음악이 차례로 이어집니다.
**원곡 보기 · Apple Music**은 곡 정보를 따로 열 때만 씁니다.

| 하고 싶은 일 | 누를 곳 |
| --- | --- |
| 지금 방송 듣기 또는 멈추기 | **방송 듣기** 또는 **듣기 중지** |
| Apple Music 없이 듣기 | **재생기 → 방송국 음원** |
| 좋아하는 서비스로 시작하기 | **재생기 → 원하는 서비스** |
| 설명 읽기 | **듣는 법** |
| 설명을 소리로 듣기 | 청취를 시작하기 전에 **듣는 법 → 안내 듣기** |
| 다른 채널로 이동하기 | 듣는 중에 위쪽의 **채널 이름** |

재생기를 고르면 바로 듣기를 시작합니다. 멘트 도중에 바꾸면 다음 곡부터 적용됩니다.
다음 방문에도 이 브라우저에서 선택을 기억합니다. 저장 기능을 끄면 페이지를 닫을 때까지 유지됩니다.
영어 화면에서는 **Tune In**, **Player → Station audio**, **How to listen → Read aloud**를 찾으세요.

## 곡 신청하기

**신청곡과 사연**에 곡명이나 가수 이름을 입력하세요. ‘밤’처럼 한 글자로도 찾을 수 있습니다.
**검색**이나 Enter를 누르면 바로 검색합니다. 원하는 버전을 고른 뒤 **선택한 곡**을 확인하세요.
목록에 없어도 곡명을 직접 쓰거나 Spotify, Apple Music, YouTube, SoundCloud의 곡 링크를 붙여 넣을 수 있습니다.

원하면 사연을 덧붙이고 **신청하기**를 누르세요. 이때 현재 채널의 제작진에게 신청이 전달됩니다.
접수한 곡은 DJ가 방송 흐름에 맞춰 선곡할 때 참고합니다.

## 원하는 곡과 다른 음악이 들릴 때

**자동 선택**은 편성한 곡을 재생할 수 있는지 먼저 확인합니다. 방송국이 같은 녹음을 다른 서비스나
파일로 연결해 두었다면 그 음원으로도 들을 수 있습니다.

**방송국 음원**은 방송국이 제공하는 음원을 먼저 찾습니다. 다른 연주곡을 대신 틀 때는 지금 들리는
제목과 원래 곡을 함께 표시합니다. 이 선택은 내 재생기에만 적용됩니다.
**Recently Played**에는 방송국이 재생을 시작한 선곡이 원래 제목으로 남습니다. 단독 무대 연출은 이 목록에 들어가지 않습니다.
방송국이 대체 음원을 준비하지 않았다면 외부 서비스에서 로그인이나 재생 허용을 요청할 수 있습니다.

## 소리가 안 나거나 중간부터 들릴 때

- **STANDBY**는 다음 순서를 기다리는 중입니다. **OFF SCHEDULE**이면 다음 방송 시간을 확인하세요.
- **ON AIR**인데 조용하면 음소거와 볼륨을 확인하세요.
  **듣기 중지**와 **재생기** 아래에 **소리 켜기**(Unmute Audio)가 보이면 한 번 눌러 재생을 다시 시도하세요.
  서비스 로그인 화면에서 멈췄다면 **재생기 → 방송국 음원**을 시도하세요.
- 듣는 도중에는 멘트의 첫마디부터 재생합니다. 방송에 뒤늦게 들어오거나 멈췄다가 다시 듣는 경우에는
  현재 방송 위치로 합류합니다. 지난 멘트는 **Script History**에서 읽을 수 있습니다.
- **안내 듣기**는 방송국의 언어 설정을 불러온 뒤, 브라우저에 해당 언어의 기기 음성이 있을 때 보입니다.
  듣기를 멈추고 음소거를 푼 뒤 볼륨을 올려 보세요. 청취 중에도 글로 읽을 수 있습니다. 안내 도중 **방송 듣기**를 누르면 안내가 멈춥니다.
- **듣는 법**과 **재생기**가 모두 없다면 새로고침하세요. 이후에도 없으면 운영자에게 수신기 버전을 확인해 달라고 요청하세요.

## 방송 제작자를 위한 원고 검수

진행자가 준비한 멘트와 곡을 함께 보내면 검수 Keeper가 읽고, 필요한 수정만 작성자에게 돌려보냅니다.
즉석 대화는 그대로 진행할 수 있습니다.

| 순서 | 맡은 사람 | 할 일 |
| --- | --- | --- |
| 초안 | 진행자 | `radio_speak` 또는 소개가 있는 `radio_play`에 `delivery="scripted"`, `consent=true`와 곡 ID를 함께 보냅니다. |
| 검수 | 검수 신호를 받은 Keeper | 영수증의 `webhook_event_id`로 `radio_scripts`를 열고 한국어 말맛, 발음, 실제 선곡과 순서를 확인합니다. |
| 수정 요청 | 검수자 | `radio_script_review`에서 `decision="revise"`와 구체적인 이유를 남깁니다. 필요하면 대안도 적습니다. |
| 재검수 | 작성자 | `radio_script_revise`로 같은 원고의 현재 버전과 수정한 문장 전체를 보내고 낭독에 다시 동의합니다. 검수 요청은 다시 패치베이로 갑니다. |
| 승인 | 검수자 | `decision="approve"`로 승인하면 해당 버전으로 녹음하고 예약합니다. 같은 곡을 다시 등록할 필요가 없습니다. |

예를 들어 “다음 트랙으로 전환하겠습니다”가 딱딱하다면, 검수자는 “청취자가 떠올릴 수 있는 풍경으로 열어 주세요”라고
제안할 수 있습니다. 진행자가 “밤바다에 가면 파도 소리가 더 크게 들리죠. 저희가 만든 연주곡, 먼 방파제입니다”로 고쳐
보내면 그 문장을 다시 검수합니다.

**송출 확인**은 작성자나 운영자가 맡습니다. 예약되었거나 끝난 원고의 ID는 `radio_scripts(include_closed=true)`에서 찾습니다.
`radio_scripts(script_id=...)`의 `history`로 수정 이유와 버전을 보고,
`voice_status`와 `track_status`로 멘트와 곡의 재생 상태를 확인하세요. `queued`는 대기 중, `playing`은 재생 중입니다.
검수 영수증은 해당 버전을 검수하는 동안만 유효합니다.
검수 중에는 청취자용 **Script History**에 초안이 나오지 않습니다.
[진행자와 검수자용 도구 사용법](skills/radio/SKILL.md#원고를-보내고-다시-읽는-방법)

## 운영자가 처음 한 번 설정할 것

### 방송 주소 준비

[설치 명령](README.md#installation--patchbay-wiring)에 `--web-port`를 지정합니다. 설치기가 패키지와 설정을 저장하면
MASC 서버가 적용합니다. **Lanes → Add-ons → 모듈**에서 라디오가 켜져 있는지 확인하세요.
설치할 때 쓴 경로와 포트로 다음 명령을 실행하면 요청한 버전과 실제 실행 중인 버전이 일치하는지도 확인합니다.

```bash
python3 scripts/radio-ctl.py --base-path /path/to/masc-workspace --masc-port 8935 status
```

설치 이름을 바꿨다면 `status` 앞에 `--installation 설치이름`도 추가하세요.
[적용 상태 읽는 법](../../docs/guides/web-lane-addons.md#management)

- 방송국 컴퓨터에서 확인하려면 설치 예시처럼 `--web-port 19424 --local-port 19425`를 함께 지정합니다.
  `http://127.0.0.1:19425/station`에 방송국 이름이 나오면 `http://127.0.0.1:19425/`에서 들어 보세요.
  실제 포트는 설치 값에 맞춥니다. 주소 뒤에 `?ch=채널ID`를 붙이면 해당 채널이 열립니다.
- 두 포트는 방송국 컴퓨터에서만 열립니다. `--origin`은 공개 주소를 지정합니다. 다른 기기에 공유하려면
  그 주소에서 기본 수신 포트(예시의 `19424`)로 연결되도록 프록시를 별도로 설정하고 접속을 확인하세요.
- [같은 녹음과 방송국 연주곡 등록 방법](README.md#listen-without-opening-a-provider-for-each-song)을 보고
  송출할 수 있는 음원을 준비하세요. 같은 녹음의 로컬 파일을 쓰려면 `--music-dir`를 지정합니다.
  방송국 연주곡은 별도의 `intervals/catalog.json`에서 읽습니다. 새로 설치하면 이 목록은 비어 있습니다.

### 월별 편성과 새 기사 확인하기

운영자 세션에서 다음과 같이 채널을 지정합니다. 설치할 때 쓴 경로와 포트를 사용하세요.

```bash
radio=(python3 scripts/radio-ctl.py --base-path /path/to/masc-workspace --masc-port 8935)
"${radio[@]}" editorial --channel main
"${radio[@]}" calendar --channel main --month 2027-01
"${radio[@]}" news-source --channel main --item-id "$ITEM_ID"
```

- `editorial`은 한 번 조회한 채널 상태에서 편성표와 뉴스만 추립니다.
  `channel.enabled`가 `false`이면 다음 동기화 전까지 기사 제목이 남아 있어도 새 출처를 읽을 수 없습니다.
  진행자가 없는 활성 채널도 있으므로 `active_host`만으로 채널 상태를 판단하지 마세요.
  `channel.station_calendar.eligible`은 지금 쓸 수 있는 소재입니다.
  `months`가 있으면 이번 달부터 세 달의 재고와 새 소재를 비교하세요.
  `first_day_without_material`은 소재가 없는 첫날, `timed_shortages`는 같은 녹음을
  다시 쓸 수 있는 시간까지 고려했을 때 부족한 편수입니다. 워커에 없는 항목은 확인할 수 없습니다.
- `calendar`에는 `months`에 있는 달을 지정하세요. `next_offset`이 숫자이면 다음 조회에
  `--offset`과 같은 달의 `--edition`을 함께 넣습니다. 편성이 바뀌면 첫 페이지부터 다시 읽습니다.
  목록의 `total`에는 승인 기간이 그 달과 겹쳐도 방송 시간에 맞지 않는 녹음이 포함됩니다.
  `first_playable_on`과 `last_playable_on`이 모두 `null`인 녹음은 월별 재고(`inventory`)에서 빠집니다.
  회차가 끝나면 `shift-report`에서 실제 곡과 광고의 송출 횟수를 확인하세요.
- `channel.news.refresh`가 `null`이면 아직 조회 기록이 없습니다. `unavailable`과 조회 시각도 확인하세요.
  피드 설정을 읽지 못하면 저장된 제목이 보여도 새 출처 확인은 보류됩니다. 설정 복구 후 다시 조회하세요.
  `leads`에서 고른 기사의 `id`를 `ITEM_ID`에 넣습니다. `news-source`가 `checking`을 반환하면
  몇 초 뒤 다시 조회하세요. 요약은 발행처가 제공한 참고 자료입니다. 원문에서 발행일과 행사일을
  확인하고, 기사 만료 시각(`expires_at`)이 지나기 전에 진행자가 보도 여부를 결정합니다.

세 명령 모두 신청, 승인, 송출을 요청하지 않습니다. 연결한 워커가 지원하는 조회만 사용할 수 있습니다.

### 계절 전환곡과 캠페인 추가하기

이미 승인한 버전 2 편성표가 있다면 [기간 설정 예시](README.md#monthly-rotation-and-campaign-windows)를
참고해 추가할 항목만 JSON 배열로 저장하세요. 캠페인과 광고에는 시작과 끝에 시간대를 넣고,
매시 몇 분에 내보낼지도 적습니다. 자작곡은 방송국 소유를 확인하고 제목과 출처를 먼저 알립니다.

```sh
python3 scripts/prepare-radio-breaks.py --data-dir "$RADIO_HOME" \
  --stage-additions --plan "$RADIO_HOME/new-campaigns.json" \
  --elevenlabs-key-file "$RADIO_HOME/elevenlabs.key"
```

기존 음원을 확인한 뒤 새 항목만 제작합니다. `station-breaks.next.json`에는 기존 목록과 새 항목이
함께 들어갑니다. 실제 송출은 승인된 `station-breaks.json`을 계속 사용합니다.
다른 편집자가 먼저 후보를 저장했다면 해당 후보를 검토하고 다시 준비하세요.
녹음과 기간을 검토하고 게시 직전에 기존 목록의 SHA-256이 명령이 출력한 값과 같은지 확인하세요.
달라졌다면 새 목록을 기준으로 다시 준비하세요. 기존 항목을 내리거나 기간을 고칠 때는 전체 계획에
`--stage-only`를 사용하세요.

### 검수자 연결

수신자 확인을 지원하는 호스트에서 **Lanes → Workflows → 패치베이**를 엽니다.
**11 · 방송국 운영** 프리셋은 처음에는 꺼져 있습니다. **방송 원고 검수** 그룹(`broadcast-editors`)에
원작성자와 낭독자가 아닌 Keeper를 배정하세요. 프리셋을 적용한 뒤 **패치 활성화**를 켜고 다시 저장하세요.

직접 연결해도 됩니다. 아래 주소의 `radio`, `editor`, `editors`, `host`는 예시입니다.

| 연결 | 출력 | 입력 |
| --- | --- | --- |
| 전담 검수자 한 명 | `addon:radio/radio.out.script_review` | `keeper:editor.in.inbox` |
| 교대 그룹에서 한 명 | `addon:radio/radio.out.script_review` | `group:editors.in.dispatch_one` |
| 수정 요청과 예약 결과 | `addon:radio/radio.out.script-host` | `keeper:host.in.inbox` |

검수는 첫 두 행 중 하나를 고르세요. 마지막 행은 작성자마다 필요합니다. 새 설치에서는 설치기가
회신선을 만듭니다. 이 패치도 켜 두세요. 실제 단자 이름은 설치 결과의 `webhooks`에서 찾을 수 있습니다.
검수선까지 함께 만들려면 설치 명령에 `--review-to group:editors.in.dispatch_one`처럼
이미 만든 그룹의 입력이나 전담 검수자의 수신함을 지정하세요. 기존 패치를 다시 설치하면 수동으로 편집한 연결이 유지되므로 새 단자는 패치베이에서 연결하세요.

검수선과 회신선이 모두 연결된 뒤 원고 검수를 기본으로 쓰려면
외부 `station.toml`의 기존 `[station]` 아래에 `script_delivery = "scripted"`를 넣으세요.
기본값은 `ad_lib`이며 즉흥 멘트에는 `delivery="ad_lib"`을 지정할 수 있습니다.

검수 요청이 멈췄다면 `radio_scripts(script_id=...)`의 `delivery`와 패치베이의 **전체 전달 대기**를 확인하세요.
`retained`는 호스트가 요청을 받았다는 뜻입니다. 연결을 고친 뒤에도 담당자가 받지 못한 원고는
작성자가 현재 버전을 철회하고 다시 보내면 새 검수 요청이 발행됩니다.
[검수 설정과 이력 조회](README.md#route-broadcast-copy-through-patchbay) · [패치베이 실습](../../docs/guides/patchbay-walkthrough.md)
