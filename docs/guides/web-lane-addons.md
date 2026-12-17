# Lane Add-on 사용 안내

[Manual](#manual) · [Install](#install) · [Management](#management)

## Manual

**Lane Add-on은 MASC에 기능을 추가하는 플러그인 패키지다.** 패키지의 `lane.toml`은 실행할
worker와 제공할 기능을 선언한다. 예를 들어 MSX 패키지는 `[world.tools]`로 Keeper가 호출할
화면 도구를, `[world.skills]`로 찾아 읽을 Skill을, `[world.outputs.screen]`으로 구독할 수 있는
화면 관측 출력을 제공한다. 호스트가 Keeper에게 어떤 도구를 노출할지 결정한다.

연결(Attach)은 패키지를 특정 Workspace의 Run에 연결하고 worker를 시작하는 것이다. Workspace의 설치 선언은
`id`로 설치를 식별하고, `run_id`로 관측을 묶고, `binding.sources`로 읽을 입력을 지정한다.
`run_id`는 관측과 출력 연결의 범위다. 접근 권한은 호스트가 확인한다.

서버가 선언을 적용하면 실행마다 별도의 `instance_id`와 incarnation이 생긴다. 설치 ID는
worker를 교체한 뒤에도 설정과 저장 상태의 소유자를 찾는 데 쓰인다.
예를 들어 `msx-machine`은 자체 MSX 머신을 띄우고, `msx-observer`는 이미 연결된 머신의
캡처를 읽는다. `[world]`는 패키지가 제공할 연결을 정의하는 manifest 섹션이다.

| 패키지 | 연결 뒤 생기는 것 | 어디서 확인하나 |
| --- | --- | --- |
| [Candle Appraiser](../../addons/candle-appraiser/README.md) | 서버가 사용하는 평가 worker와 `grade`, `relation`, `weights` Exact 출력 | **Lane Add-ons**에서 연결 상태, **Work → Candle**에서 호스트의 지급 결과와 잔액 |
| [MSX Machine](../../addons/msx-machine/README.md) | MSX 머신, `masc_msx_*` 도구, `msx-observe` 등 Skill과 `screen` 출력 | **Check observation**에서 출력, Keeper의 `masc_msx_screen` 호출 결과에서 PNG |
| [DOS Machine](../../addons/dos-machine/README.md) | DOS 머신, `masc_dos_*` 도구, `dos-play` 등 Skill과 `screen` 출력 | **Check observation**에서 출력, Keeper의 `masc_dos_screen` 호출 결과에서 PNG |
| [DOS World](../../addons/dos-world/README.md) | 예제용 카운터 머신, `guest` 출력과 선택적 행동 포트 | **Check observation**에서 카운터 관측, 해당 worker의 **Actions**에서 요청과 결과 |

### Keeper 컨텍스트는 어떻게 달라지나

[MSX Machine 설치 예제](../examples/lane-addons/msx-machine.toml)를 기준으로,
Keeper에게 “지금 MSX 화면을 읽어줘”라고 요청한다.

1. **설치 전.** 이 설치가 제공하는 화면 도구와 Skill은 아직 카탈로그에 없다.
2. **worker 적용 후.** 해당 Keeper에게 허용된 `masc_msx_screen`이 사용 가능한 도구에 들어온다.
   `msx-observe`는 기존 Skill 카탈로그에 읽기 전용으로 등록된다. Keeper가 선택한 Skill의
   본문은 기존 Skill 로딩을 통해 턴에 들어온다.
3. **Keeper가 화면을 읽은 턴.** `masc_msx_screen`이 성공하면 도구 응답에 PNG와 `frame` 번호가
   포함된다. 예를 들어 프레임 128의 PNG에 게임 메뉴가 보이면 Keeper는 “프레임 128에 게임 메뉴가
   보입니다”라고 답할 수 있다. 화면 조회는 현재 프레임을 읽고, 키 입력은 `masc_msx_press`로 요청한다.
   이미지 해석은 해당 턴의 모델이 이미지 입력을 지원해야 한다.
4. **관측을 구독한 경우.** 예제의 `shared-msx` Run, `msx-machine` 설치, `screen` 출력을
   Keeper에게 구독시키면 읽지 않은 관측의 참조가 다음에 실행되는 턴에 들어온다. Keeper는
   `masc_lane_updates`의 `read`로 관측 행과 coverage를 받고, 반환된 영수증을
   `acknowledge`하면 읽은 위치가 전진한다.
   [구독 설정과 응답 형식](lane-subscriptions.md)

Candle에서는 서버가 운영자 권한으로 평가를 요청하고, 응답을 검증한 뒤 원장에 정산한다.
평가 요청과 모델 응답은 서버의 Exact 처리 흐름에 속한다. Keeper는 본인의
`keeper_candle_balance`를 호출하면 그 결과를 해당 턴에서 읽을 수 있다.
[지급 정책](candle-payout-policy.md)

실제 모델 요청을 확인하려면 Keeper 턴의 **Prompt and actual input**에서 보낸 메시지와 도구 스키마를,
**Tool results**에서 실행 결과를 본다.
[Keeper 턴 확인](../KEEPER-USER-MANUAL.md#follow-an-input-through-a-turn)

## Install

### 패키지와 실행기 준비

- **서버가 제공하는 Candle Appraiser, HITL Auto Judge, DOS·MSX host 판**은 선언에서 `package`로 선택한다.
  `masc carried-addon-setup --declared --base-path <base-path>`는 선언에 쓰인 패키지 파일과
  Docker 이미지를 준비한다. DOS·MSX host 판은 worker를 masc 옆에 깐 설치가
  `--host-packages`로 쓴다. [서버 내장 패키지 설치](lane-addon-toml.md#서버가-가진-패키지)
- **직접 준비한 패키지**는 `manifest_path`로 선택한다. `lane.toml`의 `runtime`에 맞는
  실행 환경을 먼저 준비한다. 기본값은 Docker다. Docker 없이 설치하려면 `apple_container`에 맞는
  이미지 또는 `host_process`를 지원하는 MCP stdio 실행 파일이 필요하다.
  `host_process` 패키지가 persistent 상태를 쓰면 호스트가 정한 디렉터리를 `{state_dir}` 인자로 받는다.
  Candle Appraiser와 MSX·DOS Machine은 persistent 패키지 상태를 사용한다. [실행기별 요구사항](lane-addon-toml.md#실행기-선택)

TOML로 바로 설치하려면 [설치 위치와 예제](lane-addon-toml.md#설치-위치와-예제)를 따른다.
[MSX](../examples/lane-addons/msx-machine.toml)·[DOS 머신](../examples/lane-addons/dos-machine.toml)처럼
binding schema가 없는 패키지는 Dashboard의 **New TOML**을 쓴다. 선언을 저장하면 서버가
준비된 실행기로 worker 연결을 시작한다.

### Dashboard에서 선언 작성

Dashboard의 **Monitoring → Lane Add-ons**에서 **Install package**를 연다. Workspace 폴더의
패키지 제목·revision·설명을 보고 Choose를 누르면 manifest와 image 상태를 다시 읽는다.
폴더를 열어 더 깊은 위치로 이동하거나 manifest 경로를 직접 입력할 수 있다.
잘못된 manifest와 읽기 실패는 빈 목록 대신 오류로 표시한다.

설치 ID와 Run ID를 입력하고 패키지가 선언한 필드를 채운다. 배열은 Add/Remove로
편집하며, 중첩 객체도 개별 필드로 입력한다. 선택형 입력과 oneOf 대안은 schema에서
읽는다. 선택하지 않은 optional 필드는 생략하고 false·0·빈 배열과 구별한다.
대안을 바꿔도 각 대안에 입력한 값은 현재 페이지 프로세스 안에서 보존한다.

`binding.sources`가 Lane output을 받으면 같은 Run의 관측된 설치와 output port를
목록에서 고를 수 있다. 현재 적용된 revision과 instance가 일치하는 생산자만 제안하며,
선택은 다음 관측의 성공을 보장하지 않는다. source_id는 새 입력에 붙일 이름이다.
다른 source kind와 snapshot 파일 경로·Fusion/Browser 식별자는 패키지가 선언한
필드로 입력한다. 이 화면이 해당 환경을 만들거나 모든 외부 자원을 검색하지는 않는다.

**Prepare TOML draft**는 로컬 원문 초안만 만든다. 기존 원문 초안을 덮어쓰지 않으며,
Open drafts에서 열린 초안을 전환할 수 있다. 같은 파일 이름의 초안이 있으면 새 이름을
선택하거나 기존 초안을 연다. **Save TOML**을 눌러야 기존 선언 저장 API로 전송한다.
서버의 최종 validation과 충돌 검사 결과가 적용되며 저장 성공과 worker 적용 완료는
별개다. 현재 적용 revision과 정리 상태는 선언 표에서 확인한다.

입력은 화면 이동·컴포넌트 재진입·작업공간 왕복 중 보존되지만 브라우저 재시작 후
복구되는 저장소는 아니다. 작업공간 연결이 바뀌거나 재확인이 실패하면 새 preview를
받기 전에는 초안을 만들 수 없다. schema가 바뀌면 새 입력 세트를 열고 기존 값은
**Retained package inputs**에 보존한다.

로컬 파일 탐색은 서버의 선언 디렉터리 경계를 사용한다.
조회 시 경로 검사는 동시 filesystem writer를 격리하는 원자적 sandbox가 아니다.

## Management

**Installed packages**에서 설치 ID·패키지·Run·파일 경로를 검색하고, 전체·주의 필요·변경 대기·
꺼짐·worker 사용 가능 목록을 고른다. TUI에서는 **Runtime → Addons & Browser**에서 인스턴스를
볼 수 있고, `/addon observe <instance_id>`로 worker를 관측할 수 있다.

**Requested activity**는 파일이 요청한 On/Off다. **Application / worker status**는
서버의 적용·정리 판정이며 두 값은 다를 수 있다. Off를 요청해도 정리 실패는
Needs attention이고, 정리가 확인된 `inactive`만 Configured off로 표시한다.
적용 판정이 없거나 목록이 불완전하면 미확인으로 남긴다. File and revisions에서는
원문 revision과 worker 입력의 desired/applied revision을 따로 확인한다.

각 설치의 **Edit TOML**과 **On / off**는 해당 파일의 기존 편집 흐름을 연다.
**Check observation**은 선언 ID·파일·적용 revision·instance·서버 적용 판정이
모두 일치하는 live worker에만 연결한다. 이전 worker나 retained 이력으로 대신
연결하지 않는다. 목록을 새로 읽는 중이거나 실패하면 이전 값은 남지만 이 설치 목록의
Check observation은 Refresh가 성공할 때까지 사용할 수 없다. 아래 worker 상세 표의
수동 Observe 진단은 별개다. Worker attached는 관측 결과의 성공이나
실시간 건강 상태를 뜻하지 않는다.

### 패키지 업데이트

1. 대상 revision의 manifest와 실행 환경을 준비한다. Exact worker는 서버가 지원하는
   `world.exact_protocol`과 패키지의 선언을 확인한다. 패키지 revision과 저장 레코드 버전은
   별도 항목이다. 저장 형식이 바뀌면 해당 패키지의 업그레이드 절차를 먼저 확인한다.
   [Exact worker 상태 변경 절차](EXACT-WORKER-STATE-HARD-CUT.md)
2. 지속 상태를 이어 쓸 설치는 Workspace, 설치 ID, 패키지 ID와 실행기를 유지한다.
   DOS·MSX에서 이어서 플레이하려면 worker 교체 전에 체크포인트를 저장하고 교체 후 복원한다.
   실행기를 바꿀 때는 새 설치를 사용한다. [머신 저장 상태와 이전 절차](machine-addon-state.md)
3. **Edit TOML**에서 새 manifest 경로를 선택하고 저장한다. 서버가 제공하는 `package` 선언은
   선택한 서버 빌드의 revision을 따르므로 해당 빌드의 패키지를 준비한다. **File and revisions**에서
   desired와 applied revision을 확인하고, **Check observation**으로 새 instance의 결과를 확인한다.
   기존 입출력 연결은 새 manifest의 schema와 output ID를 기준으로 확인한다.
   [패키지 인터페이스](lane-addon-interface.md) · [출력 연결](lane-output-composition.md)

### 상태와 인스턴스 확인

**Read current activity**로 현재 파일과 서버 관측을 다시 읽는다. 저장 직후 서버가
이전 파일 revision을 관측하고 있으면 적용 미확인으로 표시한다.

상태는 서버의 `application` 판정이다. `cleaning`은 정리 대기, `inactive`는 정리 확인,
`starting`은 시작 대기, `applied`는 실행 중인 worker를 뜻한다. 실패·확인 불가와 불완전한
목록은 완료로 표시하지 않는다. worker ID가 없거나 revision이 같다는 사실만으로
정리·시작 성공을 추측하지 않는다.

**Workers with this installation ID**를 펼치면 같은 설치 ID의 worker마다 실제 경로,
instance, incarnation, 설치 revision, 완료된 관측 sequence와 보존된 행 수를 볼 수 있다.
경로를 바꾼 같은 ID의 기록도 포함하지만, 같은 파일에서 ID를 바꾼 이전 소유자의 전체
정리 목록은 아니다. On으로 다시 연결하면 새 incarnation의 관측을 확인한다.
이전 worker의 성공 결과를 새 worker의 결과로 세지 않는다.

`live`와 `retained`는 Runtime의 현재 연결 기록과 보존된 binding을 구분한다.
`live` 자체가 worker 프로세스의 생존을 증명하지는 않는다. retained worker에는 새 Action·Observe를
열지 않으며, 이미 요청한 action의 상태 조회는 원래 identity로 계속 제공한다.
실행 중이라는 상태와 완료된 관측, action receipt의 성공은 각각 별도 근거다.

### 비공개 운영자 조회와 새 관측

한 `lane_operator` 포트에서 상태 조회와 제어를 함께 처리할 수 있다. 호스트는 보통 호출이 끝나면
다시 관측한다. 관측을 Patchbay에 연결했다면 같은 상태를 다시 읽어도 케이블이 울릴 수 있다.
실행 상태를 바꾸지 않는 조회는 **워커가 반환하는** `structuredContent` 최상위에 다음과 같이 표시한다.

```json
{"status":"confirmed","result":{"active":false},"io.github.jeong-sik/masc.observation-effect":"reads_only"}
```

호스트가 `POST /api/v1/lane-addons/operator`의 `mode = "describe"`에
`operator_observation_effects = true`를 반환할 때 이 표시를 인식한다. `reads_only`인 호출만
후속 관측을 생략한다. 이미 요청한 다른 관측은 유지된다. 제어 명령은 표시를 생략하거나
`may_change`를 쓴다. HTTP 호출자의 인수, 중복된 표시, 알 수 없는 값으로는 관측을 생략할 수 없다.
호스트는 응답에서 중복 표시를 모두 제거한다. 조회 중 잠시 막힌 기기 화면 캡처는
마지막 호출이 끝나고 해당 기기가 준비되면 다시 시도한다.
운영자 권한과 현재 인스턴스 확인은 두 경우 모두 적용된다.

### 음성·미디어 PlayBar

운영자는 해당 워크스페이스의 Dashboard에서 **Lanes → Add-ons**를 열고 실행 중인 음성·미디어 애드온을 선택한다.
PlayBar의 **플레이어 열기**를 누르면 현재 곡·화자, 다음 순서와 전체 진행 상황을 볼 수 있다. 재생 중인 곡만 건너뛰고,
방송 중지를 누르면 해당 회차에 중지 요청을 보낸다. 별도 플레이어가 필요한 곡은 방송을 진행하는
Mac에서 **청취 링크 받기 → 청취 페이지 열기**를 사용한다. 이 주소는 개인에게만 보여야 한다.

패키지는 `ui_category = "voice_media"`와 `world.outputs.playback`을 선언하고 `lane_operator`의
`properties.tool.enum`에 `media_playbar`, `media_control`, `media_open`을 제공한다. 조회는
`protocol = "media_playbar_v1"`인 비공개 상태를 반환한다. Dashboard는 선택한 인스턴스와 실행 세대에만
요청한다. 처음에는 직접 조회한다. 호스트와 워커의 응답에서 읽기 전용 관측 지원을 확인한 뒤 화면을 보는 동안 진행 중인 방송의
상태를 갱신한다. 수동 모드이거나 새 방송을 시작했다면 **새로고침**으로 상태를 읽는다.

운영자 요청이 인증 또는 권한 문제로 거절되면 개인 청취 링크와 사연, 작성 중인 초안을 화면에서 지우고
녹음과 전사 요청을 중단한다. 접근 권한을 다시 얻은 뒤 **새로고침**을 누르면 사용할 수 있는 명령을
다시 확인한다. **플레이어 열기**를 눌러 방송 상태를 읽는다.

#### 청취자 질문과 의견

운영자가 같은 작업공간에서 여는 개인용 입력창이다. 패키지가 `media_message`까지 제공할 때만
표시한다. **질문** 또는 **의견**을 고르고 글을 쓰거나 **마이크 → 녹음 완료**를 누른다.
마이크는 HTTPS 또는 localhost가 필요하며 **음성 파일 전사**로 저장한 파일을 따로 선택할 수 있다.
음성은 작업공간의 전사 설정을 이용한다. 결과를 고친 뒤 **질문 보내기**나 **의견 보내기**를
눌러야 애드온에 글이 전달된다. 자동 갱신 중에도 초안은 남고 회차나 작업공간이 바뀌면 지워진다.

`media_message`는 현재 회차의 `request_id`와 `message`를 받는다. `message`에는 한 번의 전송에
붙인 `message_id`, `kind`(`question` 또는 `opinion`), `text`(UTF-8 최대 1,500바이트)가 들어간다.
전송 결과를 확인하지 못한 경우 창을 유지한 채 내용을 바꾸지 않고 다시 보내면 같은 ID를 쓴다.
`media_playbar`의 `mail`에는 최근 사연과 답변이 담긴다. 이전 사연을 볼 때는 회차와 사연 ID를
함께 보내며, **답변 확인**으로 선택한 사연을 다시 읽을 수 있다.

사연 저장, DJ 알림 접수, 답변은 각각 별개다. 자동 알림이 없는 애드온은 DJ에게 직접 받은함
확인을 요청한다. 화면 답변은 바로 읽을 수 있고, 방송용 답변은 낭독 대기와 재생 완료가 구분된다.
방송을 멈추면 낭독이 끝나지 않았을 수 있다. 사연을 읽지 못해도 방송 중지는 사용할 수 있다.

### 설정을 보존하며 켜고 끄기

선언 표의 **On / off**를 열면 현재 파일을 읽고 활동 초안을 보여준다.
스위치를 바꾼 뒤 **Save activity**를 눌러야 저장한다. Off는 선언 파일과 관측 기록을
보존하며 worker 정리를 요청한다. On은 같은 선언을 다시 reconcile 대상으로 만든다.

활동 초안은 원문 편집기의 초안과 독립적이다. 저장은 현재 파일의 root `enabled`
값만 바꾸며 binding·manifest·주석을 보존한다. 다른 저장과 충돌하면 **Reapply activity
only**로 활동 값만 최신 파일에 다시 적용한 뒤 저장한다. 파일이 다른 설치 ID를
가리키거나 잘못된 선언이면 원문부터 고친다.

화면 이동·작업공간 왕복 중 초안은 보존된다. 저장 응답이 유실되거나 durability가
미확정이면 **Read current activity**로 파일과 목록을 다시 읽고, 다시 적용하거나
초안을 버린다. 같은 값이 이미 파일에 있으면 재저장하지 않는다. 브라우저 재시작 후
초안 복구는 제공하지 않는다.

파일 설정과 마지막 inventory 관측, 저장 응답을 구분해 표시한다. Off 저장 성공은
worker 정리 완료가 아니다. 현재 설정 읽기는 한 번의 재조회이며, 제출 revision을
완료까지 지속 추적하는 기능은 별도 후속 작업이다.

활동 저장이 끝날 때는 현재 마운트된 목록에 갱신을 알린다. 저장 중 화면을 나갔다
돌아와도 새 화면이 저장 완료를 받아 목록을 다시 읽으며, 이 갱신이 선택·폼을 초기화하지 않는다.

### 목록 새로고침과 Slice 조회

**Refresh**는 설치 상태와 최신 관측 목록을 다시 읽는다. **Slice**는 입력한 범위의
관측을 고정해서 보여준다. 두 요청은 동시에 진행할 수 있으며, 활동 저장 뒤 자동
새로고침도 진행 중인 Slice를 취소하지 않는다. **Clear slice**는 Slice 조회와 고정된
결과만 지우고 최신 목록으로 돌아간다. 진행 중인 목록 조회는 계속된다.

각 조회의 진행 상태와 오류는 별도로 표시한다. Slice 성공으로 목록 조회 실패가
사라지지 않으며 그 반대도 같다. 실패한 조회는 해당 버튼으로 다시 시도한다.
이전 데이터가 있으면 유지하고, 첫 조회부터 실패한 경우에는 데이터가 없음을 표시한다.
작업공간 전환이나 화면 이탈은 두 조회를 취소하며 이전 작업공간의 늦은 결과를 표시하지 않는다.
