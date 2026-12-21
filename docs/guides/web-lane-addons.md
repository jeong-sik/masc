# Lane Add-on 사용 안내

[Manual](#manual) · [Install](#install) · [Management](#management)

## Manual

**Lanes → Add-ons**에서 쓸 플러그인을 고른다. **현재**에는 지금 쓸 수 있는 기능과
연결이 필요한 항목이 나온다. 같은 이름이 여럿이면 설치 ID와 실행 그룹을 확인한다.
좁은 화면에서는 목록에서 하나를 누르면 상세가 열린다.

| 하고 싶은 일 | 여는 곳 |
| --- | --- |
| 기존 문서를 보거나 새 질문 맡기기 | 질문 작업실의 **찾아보기** 또는 **새로 만들기** |
| 맡긴 일이 어디까지 왔는지 확인하기 | 질문 작업실의 **진행 상황 → 다시 읽기** |
| 작업이 다음 담당자에게 가는 경로 보기 | **연결과 설정**에서 담당자를 확인한 뒤 Patchbay 열기 |
| 설치된 플러그인끼리 주고받는 입력 보기 | 목록에서 **연결도** 선택 |
| 이전 실행의 오류 확인하기 | **과거 분리·실패 이력**에서 해당 기록 선택 |

### 질문을 맡길 때

질문을 받는 플러그인에만 질문 작업실이 나온다. 문서 목록을 제공하면 먼저
**찾아보기**로 이미 있는 문서를 찾을 수 있다. 목록이 오래됐다는 안내가 보이면
최근 문서가 빠졌을 수 있다.

1. **새로 만들기**에서 궁금한 내용을 쓴다. 예시 질문을 넣어도 바로 의뢰하지 않는다.
2. **의뢰 내용 확인**에서 질문, 외부 모델 비용, 제출과 공개 범위를 읽는다.
   검수만 맡기는 설치와 결과를 자동 제출하는 설치는 확인 버튼 문구가 다르다.
3. 표시된 범위에 동의하면 의뢰한다. 확인하는 사이 설정이 바뀌었다면 범위를 다시 읽는다.
4. **내 질문**에서 해당 작업을, **진행 상황**에서 최근 작업을 확인한다.
   접수 후 대기는 담당자가 아직 작업을 가져가지 않은 상태다.
   접수 여부를 확인할 수 없으면 같은 질문을 다시 보내기 전에 기존 작업을 확인한다.
   실제 게시가 확인된 결과에만 공개 링크가 나온다.

### 플러그인과 실행의 관계

패키지의 `lane.toml`은 실행할 worker와 제공할 기능을 선언한다.
예를 들어 MSX 패키지는 `[world.tools]`로 Keeper가 호출할 화면 도구를,
`[world.skills]`로 찾아 읽을 Skill을, `[world.outputs.screen]`으로 구독할 수 있는
화면 관측 출력을 제공한다. 호스트가 Keeper에게 어떤 도구를 노출할지 결정한다.

연결(Attach)은 패키지를 특정 Workspace의 Run에 연결하고 worker를 시작하는 것이다. Workspace의 설치 선언은
`id`로 설치를 식별하고, `run_id`로 관측을 묶고, `binding.sources`로 읽을 입력을 지정한다.
`run_id`는 관측과 출력 연결의 범위다. 접근 권한은 호스트가 확인한다.

서버가 선언을 적용하면 실행마다 별도의 `instance_id`와 incarnation이 생긴다. 설치 ID는
worker를 교체한 뒤에도 설정과 저장 상태의 소유자를 찾는 데 쓰인다.
예를 들어 `msx-machine`은 자체 MSX 머신을 띄운다. `[world]`는 패키지가 제공할 연결을 정의하는 manifest 섹션이다.

| 패키지 | 연결 뒤 생기는 것 | 어디서 확인하나 |
| --- | --- | --- |
| [Candle Appraiser](../../addons/candle-appraiser/README.md) | 서버가 사용하는 평가 worker와 `grade`, `relation`, `weights` Exact 출력 | **Lanes → Add-ons**에서 연결 상태, **Work → Candle**에서 호스트의 지급 결과와 잔액 |
| [MSX Machine](../../addons/msx-machine/README.md) | MSX 머신, `masc_msx_*` 도구, `msx-observe` 등 Skill과 `screen` 출력 | **상태 자세히 보기**에서 출력, Keeper의 `masc_msx_screen` 호출 결과에서 PNG |
| [DOS Machine](../../addons/dos-machine/README.md) | DOS 머신, `masc_dos_*` 도구, `dos-play` 등 Skill과 `screen` 출력 | **상태 자세히 보기**에서 출력, Keeper의 `masc_dos_screen` 호출 결과에서 PNG |
| [DOS World](../../addons/dos-world/README.md) | 예제용 카운터 머신, `guest` 출력과 선택적 행동 포트 | **상태 자세히 보기**에서 카운터 관측, 해당 worker의 **작업 실행**에서 요청과 결과 |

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

파일로 직접 설치하려면 [설치 위치와 예제](lane-addon-toml.md#설치-위치와-예제)를 따른다.
[MSX](../examples/lane-addons/msx-machine.toml)와 [DOS 머신](../examples/lane-addons/dos-machine.toml)의 예제도 참고할 수 있다.

### Dashboard에서 선언 작성

관리자는 **+ 등록**에서 **서버 내장 패키지**를 고르거나 **파일 경로로 찾기**로
`lane.toml`을 지정한다. 패키지를 모르면 **패키지 탐색 → 미리보기**에서 설명과 버전을 확인한다.
이미 등록된 설치 ID가 보이면 기존 플러그인을 먼저 확인한다. 중복 등록하면 같은 이름의
도구가 겹칠 수 있다.

| 선택 | 어떤 일이 생기나 |
| --- | --- |
| **등록 설정** | 설치 ID와 파일 이름이 채워진 등록 화면을 연다. **설정 저장 및 등록**을 누르면 서버가 설정 파일을 쓴다. |
| **등록 없이 실행** | 미리 본 패키지로 새 worker를 시작한다. 이 실행을 유지할 설정 파일은 만들지 않는다. |

**등록 없이 실행**은 미리보기의 `execution_revision`을 `expected_execution_revision`으로
`POST /api/v1/lane-addons/attach`에 보낸다. 패키지 ID, 버전이나 실행 명령 등 설정이
바뀌면 서버가 실행을 거절한다. 목록을 새로 읽고 다시 미리 본다. 이 값은 매니페스트의
실행 설정만 식별한다. 이 필드를 생략하는 클라이언트는 현재 파일의 설정으로 실행한다.

등록할 때 다른 플러그인의 출력을 받으려면 같은 **실행 그룹**을 지정한다.
직접 편집하려면 **고급 설정**을 펼친다. TOML을 직접 고치면 위의 입력을 바꿔도
수정한 원문을 덮어쓰지 않는다. 저장 전에 설치 ID, 파일 이름, 실행 그룹과 입력을 대조한다.
저장 뒤에는 **현재**에서 해당 설치가 실제로 실행되는지 확인한다.
[설정 파일 편집](lane-declaration-editor.md) · [입출력 연결](lane-output-composition.md)

## Management

플러그인을 선택하면 무엇을 할 수 있는지와 현재 상태가 먼저 나온다.
**연결과 설정**에서 사용 여부와 다음 담당자를 확인한다. **고급 연결**에는
실행 그룹과 입력 편집이 있다. 패키지와 권한에 따라 사용할 수 있는 항목이 달라진다.

**고급 설정과 실행 기록**에서 기술적인 세부 사항을 확인한다.

- **상태 자세히 보기**에서 마지막으로 보고한 값과 시각을 확인한다.
- **연결 상세와 구독**에서 다른 플러그인으로 보내는 출력과 Keeper에게 전달되는 정보를 확인한다.
- 작업실의 **제작 관리 명령**은 기존 작업의 배정과 검수를 다룬다.
  일반적인 새 질문은 작업실에서 확인을 거쳐 보낸다.

TUI에서는 **Runtime → Addons & Browser**에서 인스턴스를 고르고
`/addon observe <instance_id>`로 새 관측을 요청한다.

### 패키지 업데이트

1. 대상 revision의 manifest와 실행 환경을 준비한다. Exact worker는 서버가 지원하는
   `world.exact_protocol`과 패키지의 선언을 확인한다. 패키지 revision과 저장 레코드 버전은
   별도 항목이다. 저장 형식이 바뀌면 해당 패키지의 업그레이드 절차를 먼저 확인한다.
   [Exact worker 상태 변경 절차](EXACT-WORKER-STATE-HARD-CUT.md)
2. 지속 상태를 이어 쓸 설치는 Workspace, 설치 ID, 패키지 ID와 실행기를 유지한다.
   DOS·MSX에서 이어서 플레이하려면 worker 교체 전에 체크포인트를 저장하고 교체 후 복원한다.
   실행기를 바꿀 때는 새 설치를 사용한다. [머신 저장 상태와 이전 절차](machine-addon-state.md)
3. **연결과 설정**에서 TOML을 열어 새 manifest 경로를 지정하고 저장한다.
   서버 내장 패키지는 서버 빌드에 포함된 버전을 사용한다. 변경 뒤에는 새 인스턴스가 보고하는
   값과 시각을 확인한다. 기존 연결을 새 manifest의 schema와 output ID에 대조한다.
   [패키지 인터페이스](lane-addon-interface.md) · [출력 연결](lane-output-composition.md)

### 상태와 인스턴스 확인

저장한 설정을 서버가 읽고 worker를 시작하기까지 시차가 있다. 상세에서 연결 상태를 확인한다.
더 자세한 진단이 필요하면 `GET /api/v1/lane-addons`에서 설치 ID에 해당하는 선언과
요청한 revision, 적용한 revision, 실제 인스턴스를 대조한다.

상태는 서버의 `application` 판정이다. `cleaning`은 정리 대기, `inactive`는 정리 확인,
`starting`은 시작 대기, `applied`는 실행 중인 worker를 뜻한다. 실패·확인 불가와 불완전한
목록은 완료로 표시하지 않는다. worker ID가 없거나 revision이 같다는 사실만으로
정리·시작 성공을 추측하지 않는다.

같은 설치 ID라도 다시 켜거나 업데이트하면 실행을 식별하는 `instance_id`와 incarnation이 달라진다.
현재 실행의 관측 시각을 확인한다. 예전 실행의 기록은 **과거 분리·실패 이력**에서 찾는다.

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

설정을 유지하고 잠시 중지하려면 **연결과 설정 → 끄기**를 선택한다.
다시 쓰려면 같은 곳에서 **켜기**를 선택한다. 저장한 설정과 서버가 마지막으로 확인한
실행 상태는 다를 수 있다. 새로고침한 뒤 대상과 상태를 확인한다.

| 하려는 일 | 선택 | 설정 파일 |
| --- | --- | --- |
| 나중에 그대로 다시 쓰기 | **끄기** | 유지 |
| 등록된 플러그인의 현재 실행 교체 | **다시 시작과 등록 해제**에서 다시 시작 | 유지 |
| 설치 자체를 제거하기 | **등록 해제**에서 대상 확인 후 삭제 | 삭제 |
| 등록 없이 실행한 worker 중지 | **워커 종료 → 지금 종료** | 없음 |

다시 시작하거나 종료하기 전에는 진행 중인 작업과 결과 전송을 확인한다.
최신 연결을 확인하지 못했거나 같은 이름의 worker가 여럿이면 대상이 맞는지 먼저 확인한다.
