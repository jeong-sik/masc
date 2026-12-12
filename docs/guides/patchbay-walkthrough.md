# MASC 패치베이(Patchbay) 따라해보기 및 예제 가이드

패치베이는 **작업(Task), 목표(Goal), 추가 상태(Additional State) 각각에 훅(Hook)을 연결하는 기능**입니다. 작업이 제출되거나, 작업 판정이 반려되거나, 도구 실행이 실패하는 등 상태가 바뀌면 연결해 둔 훅이 실행됩니다. 훅은 Keeper 나 그룹을 깨우고, 필요하면 `JOIN` · `GATE` · `SWITCH` 논리를 거쳐 다음 신호를 보냅니다.

연결은 대시보드의 **Lanes → 패치베이**에서 하고, 그 내용은 패치 TOML 파일 하나에 적힙니다.

아래 표에서 케이블을 꽂을 수 있는 사건과 그 생산자를 확인할 수 있습니다. 입력 사건은 `Patchbay_producer.t`에, 엔진이 만드는 신호는 `Patchbay_engine`에 정의돼 있습니다.

| 상태 | 훅을 부르는 일 | 지금 울립니까 |
|---|---|---|
| 작업(Task) | 생성, 제출, 찾아감(claim), 시작, 완료, 취소 | 모두 울립니다 |
| 작업 판정 | 승인, 반려 | 모두 울립니다 |
| 목표(Goal) | 단계 변경, 검증 시작, 사람 확인 대기, 완료, 막힘, 일시정지, 기준 검토, Drop | Goal 원장 생산자가 해당 행을 읽을 때 울립니다 |
| 추가 상태(Additional State) | 도구 실행 성공·실패, 턴 종료, Add-on 출력·완료, 그룹 유휴, 진전 없음(정체) | 모두 울립니다 |
| 일정(Schedule) | `delivery = "patchbay"` 일정의 회차 도래 | `schedule:<id>.out.tick` 또는 `.out.all`을 그 일정의 Keeper 받은함에 연결하면 울립니다 |
| Fusion | 심의 확정(`settled`) 및 저하(`degraded`) | 패치로 시작한 심의의 결과와 근거 참조가 해당 잭을 울립니다 |
| 추가 상태(Additional State) | 도구 호출, 보드(글·댓글·추천) | 아직 울리지 않습니다 |

"아직 울리지 않습니다"는 잭이 있어서 케이블을 꽂을 수는 있지만, 그 상태가 바뀌어도 신호를 보내는 곳이 아직 없다는 뜻입니다. 꽂은 케이블은 대기합니다. 작업 판정은 `domain:verifier`와 작업을 제출한 Keeper 및 소속 그룹의 판정 잭에서 들립니다. 분석팀의 일만 처리하려면 제출자가 속한 그룹에 연결하세요. 커넥터·Candle·산출물 게시 주소를 사용한 저장 파일은 거절된 패치 목록에서 확인할 수 있습니다.

예를 들어 `schedule:radio-clock.out.tick → keeper:radio-dj.in.inbox`는 라디오 편성 회차를 진행 Keeper에게 전달합니다. 패치베이는 회차와 전달 대기 상태를 기록하므로 Keeper가 당장 받을 수 없으면 같은 회차를 다시 전달합니다.

일정 ID에 점이나 공백이 있으면 예약 모듈에서 일정을 선택하세요. 화면에는 원래 이름이 보이고 TOML에는 변환된 주소가 저장됩니다. 예를 들어 `radio.am`은 `schedule:.radio%2Eam.out.tick`으로 연결합니다.

원래 대화에 답할 수 있도록 만든 일정은 `now` 또는 `at_tick`으로 연결하세요. 연결이 없거나 `carry`만 있으면 실행기가 같은 회차를 다시 시도합니다. 답장 주소는 지정한 Keeper의 예약에만 전달됩니다. 외부 대화에 답장을 게시하려면 해당 Keeper가 전송 도구를 사용해야 합니다.

훅을 받는 쪽은 Keeper, 키퍼 그룹(`group:*`), Add-on, 논리 유틸리티, Fusion 입니다. 아래 장들은 이 연결을 종류별로 따라 해 보는 예입니다.

---

## 1. 먼저 알아둘 핵심 멘탈 모델

### Tools(`tool:*`) 패치는 도구 선택을 강제하지 않습니다

패치베이의 **「도구 실행」(`tool:*`) 스트립은 출력 전용(`↑`) 이벤트 탭아웃(tap-out)**입니다.

- **키퍼가 어떤 도구를 고를지는 전적으로 키퍼 자율**입니다. 패치 케이블은 `tool:*`을 **대상(`to`)으로 꽂을 수 없습니다**. 화면은 연결할 때 「출력 전용 모듈」이라며 막고, 서버는 저장할 때 `tool:<이름> is output-only and has no In jacks` 로 거절합니다.
- 즉, `tool:masc_lane_act.out.failed → group:incident-group.in.dispatch_one`은 “키퍼에게 `masc_lane_act`를 쓰라”는 지시가 아니라, **“키퍼가 자율적으로 실행하다 실패했을 때만 장애 구조 그룹을 깨운다”**는 선택적 감지선입니다.
- 도구 이벤트를 감지할 필요가 없다면 **「도구 실행」카드는 한 줄도 연결하지 않고 비워 두면 됩니다.**

### 일반 패치 vs 운영자 전용 패치(`operator_authority`)

| 구분 | `operator_authority` | 허용되는 구성 | 저장 권한 |
| :--- | :--- | :--- | :--- |
| **일반 패치** | `false` | `domain:*`, `tool:*`, `addon:*.out.*`, `addon:*.in.refresh`, `utility:*`, `group:*`, `keeper:*` 케이블 | 쓰기 권한(`canWrite`) |
| **운영자 전용 패치** | `true` | `[[inserts]]` 중간 훅(`before_turn`, `before_transition`, `before_tool`, `after_tool`, RFC Stage 3 전까지 저장되지 않음), `addon:*.in.act:<action>` 실행 케이블 또는 `fusion:*.in.deliberate` 케이블 | 운영자(`CanAdmin`) |

- `[[inserts]]`를 1개 이상 선언하거나 `in.act:<action>` 또는 `in.deliberate` 케이블을 두면 `[patch].operator_authority = true`가 필수입니다.
- 지금은 도구 실행이나 턴 앞뒤에서 `[[inserts]]` 훅을 실행하지 않습니다. 그래서 서버는 `[[inserts]]`를 적은 패치를 저장하지 않습니다. 훅을 실행하는 단계(RFC Stage 3)가 생기면 저장을 다시 엽니다.
  - 운영자가 저장하면 `PatchValidationFailure`를 받습니다.
  - 운영자가 아니면 그 전에 권한 검사에서 막혀 `PatchAuthorityDenied`를 받습니다. 단, `operator_authority = true`가 없으면 TOML 해석에서 먼저 막혀 `PatchValidationFailure`를 받습니다.
- 이미 파일에 `[[inserts]]`가 있는 패치는 읽혀서 화면에 보이지만, 훅은 실행되지 않습니다. 그 패치를 고쳐 저장하거나 끄려면(`enabled = false`) `[[inserts]]`를 지워야 합니다. 랙은 훅이 있는 동안 저장 단추를 끄고, 훅을 골라 「훅 제거」를 누르면 다시 켭니다. 운영자는 그 패치를 통째로 지울 수 있습니다.
- 랙에는 중간 훅을 새로 만드는 메뉴가 없습니다. 서버가 저장하지 않는 훅만 만들던 화면이라 지웠고, Stage 3 에서 훅 실행과 함께 다시 만듭니다.

### 전달 시점(`wake`) 3가지

- **`now` (즉시)**: 신호가 도착하자마자 대상 그룹/키퍼 턴을 즉시 깨웁니다. (장애 대응, 긴급 리뷰 바통 터치)
- **`at_tick` (다음 틱)**: 대상 키퍼의 다음 틱 경계에 대상 그룹/키퍼 턴을 예약합니다. 틱 길이는 `runtime.toml` 의 `heartbeat.turn_tick_sec` 가 정합니다. 출하값은 300초이고 키퍼마다 경계 초가 다릅니다. 값을 `"off"` 로 두면 기다리지 않고 바로 예약합니다. (게시판 순찰)
- **`carry` (다음 턴에 동봉)**: 대상 키퍼를 깨우지 않습니다. 그 키퍼의 다음 턴 문맥에 일에 무슨 일이 있었는지 한 줄씩 들어갑니다. 누가 했는지 모르면 `by …` 가 빠집니다. 출발 잭이나 케이블 id 같은 패치베이 구조는 싣지 않습니다. 그 줄을 실은 턴이 일을 하고 끝나면 다시 싣지 않고, 쉬거나 미루거나 실패한 턴 뒤에는 다음 턴에 다시 싣습니다. 턴이 늘지 않습니다.

  ```text
  --- Since your last turn ---
  - Task task-12 was submitted for verification by dev-minji.
  - A masc_transition call by writer succeeded. Check whether there is work for you.
  ```
- Add-on `in.refresh` 로 가는 케이블은 `wake` 값을 읽지 않습니다. 신호가 오면 바로 갱신하므로 `now` 로 두세요.

### 판정은 케이블 없이 어디로 가나요

- 반려는 masc 가 그 Task 를 맡아 제출한 키퍼에게 이유와 함께 돌려보냅니다. 사람이 반려하면 바로, LLM 검증기가 반려하면 다음 틱에 깨웁니다. 그 키퍼로 다시 가는 반려 케이블은 깨움을 앞당기거나 겹치게 할 뿐입니다.
- 승인은 그 키퍼를 깨우지 않고, 다음 턴에 함께 읽힙니다.
- 승인을 다른 키퍼나 그룹에게 알리려면 그쪽으로 케이블을 꽂습니다. 서버 템플릿 `make-and-review` 가 이 모양입니다(일꾼 그룹의 승인 → 조정자 키퍼의 받은함).

### Sample & Hold 및 `stalled` 루프 보호

- 인계를 **받는** Keeper나 그룹의 깨어남이 보류되면 그 대상의 `out.stalled`가 같은 값에 한 번 울립니다. 예를 들어 개발팀에서 리뷰팀으로 보낸 제출이 그대로 반복되면 `group:code-review.out.stalled`를 통해 배포 담당에게 알릴 수 있습니다. `carry`는 깨움과 정체 알림을 만들지 않습니다.
- 출판 프리셋은 반복된 원고의 교열 경로에서만 편집장에게 알립니다. 조판 경로가 같은 원고를 받아도 편집장을 두 번 깨우지 않습니다. 음악 프리셋에서는 마스터링 검수가 보류되면 별도 제작 책임자(`studio-leads`)가 알림을 받습니다. 프리셋을 열어 이 역할에 담당자를 연결하세요.
- 기존에 저장한 패치는 자동으로 다시 배선되지 않습니다. 역할을 확인한 뒤 정체 케이블의 발신 잭을 인계받는 그룹으로 옮기세요. Add-on이나 Fusion 실행 자체가 차단된 경우에는 원래 발신 모듈에서 정체가 발생합니다.
- 같은 그룹 또는 교차 리뷰로 넘길 때는 `exclude_actor = true`(UI: **작성자 본인 제외**)를 켜서 작업 작성자가 자기 결과를 다시 집는 루프를 막습니다.

### 패치 종류 4종

`[patch].archetype`은 사람이 고르는 패치 종류입니다. `goal`(목표 캠페인 · 목표 달성을 중심으로 그룹·작업을 묶는 흐름), `pipeline`(그룹 파이프라인 · 여러 그룹·모듈을 거쳐 전달·검수하는 흐름), `watch`(신호 반응 · Add-on·도구 신호를 받아 움직이는 흐름), `solo`(단독 작업 · 단일 담당자가 자율적으로 처리하는 흐름) 네 값만 허용하고 그 외는 서버가 거절합니다. 아키타입은 신호 발화 조건을 바꾸지 않는 표시·분류용 값입니다.

대시보드는 사람이 고른 값만 보여 줍니다. 패치베이는 패치 TOML 에 적힌 값을, 목록 카드는 그 브라우저에서 고른 값을 보여 줍니다. 고른 값이 없으면 종류를 표시하지 않습니다. 케이블·그룹·목표 연결을 보고 종류를 짐작하지 않습니다.

---

## 2. 대시보드에서 바로 따라해보기 (3개 실습 코스)

대시보드 **Lanes → 패치베이** 상단 바에서 **`따라해보기 ▾`** 버튼을 누르면 **미저장 · 비활성(`enabled = false`) 샌드박스**가 열립니다. 기존 서버 패치나 그룹 설정을 전혀 건드리지 않고, 빈 워크스페이스에서도 가상 그룹/도구 슬롯으로 즉시 실습할 수 있습니다. 각 단계의 **`이 단계 자동 실행`** 버튼으로 동작을 확인하거나, 완료 후 **`연습 패치 남기기`**(초안 유지) / **`연습 종료`**(이전 상태 완전 복원)를 선택할 수 있습니다.

`연습 패치 남기기`는 연습에 쓴 그룹이 이 작업공간에 **이미 있을 때만** 눌립니다. 서버는 저장할 때 그룹이 있는지 확인하지 않아서, 그룹 없이 남기면 아무에게도 닿지 않는 패치가 저장되고 화면에서도 그 케이블이 그려지지 않기 때문입니다. 그룹이 없으면 `연습 종료` 뒤 관리자가 **새 그룹**으로 그룹을 만들고 다시 연습하세요. 연습 중에는 AI 커버도 만들 수 없습니다.

### 전달이 끝나지 않은 케이블 찾기

운영자로 **Lanes → 패치베이**를 엽니다. 케이블의 마지막 통과 시각은 신호가 배선을 지났다는 뜻입니다. 수신자가 아직 접수하지 않았거나 결과를 확인할 수 없으면 **전체 전달 대기**에 별도로 남습니다. 엔진이 빈 목록을 확인한 경우에만 **전달 대기 없음**이 표시됩니다.

1. **전체 전달 대기**를 열고 **확인 필요** 또는 **이 패치**를 고릅니다. 각 행의 기준 시각은 엔진이 전달을 계획할 때 사용한 시각입니다. 앞에서 보류된 신호는 처음 관측한 시각이 나올 수 있습니다.
2. **연결 보기**를 누르면 당시 송신·수신 잭과 일치하는 저장된 연결이 열립니다. 그룹이 수신자를 골랐다면 원래 그룹 연결과 실제 수신 Keeper를 함께 확인할 수 있습니다. 편집하던 다른 패치가 있으면 저장, 버리기, 취소 중에서 고릅니다.
3. 설정 아래 표시된 전달 번호와 수신 상태를 확인합니다. **결과 미확인**은 이미 실행됐을 수 있으므로 원래 수신 기록부터 확인합니다. 화면에서 연결을 여는 동작은 재전송을 일으키지 않습니다.

이름·설명, 새 패치 ID 또는 그룹 정보를 입력하다가 **연결 보기**를 누르면 입력란으로 돌아옵니다. 입력을 반영하거나 취소한 뒤 연결을 다시 여세요. 프리셋이나 연습을 열기 전 편집하던 패치의 전달을 선택하면 그 초안으로 돌아옵니다.

그룹 입력 중 보기 모드로 돌아가거나 패치를 삭제해도 그룹 초안은 열린 대시보드에 남습니다. 편집 모드의 **추가 → 그룹 초안 계속**에서 이어서 작성하세요. 그룹 폼에서 **취소**를 누르거나 관리자 권한이 사라지면 입력을 지웁니다. 그룹 저장을 요청한 뒤 추가로 작성한 내용은 응답이 와도 남습니다.

**저장하고 계속**을 누른 뒤에는 **이동 취소**로 현재 패치에 남을 수 있습니다. 이미 보낸 저장 요청은 계속됩니다. 응답을 기다리는 동안 배선을 더 바꿨다면 추가한 변경은 초안에 남고 화면도 이동하지 않습니다. 그 변경까지 반영하려면 한 번 더 저장하세요.

웹훅을 보내는 Add-on의 **워커 준비 중**은 아직 워커가 인수하지 않은 요청입니다. **연결 변경 보류**는 원래 권한이 돌아와야 진행됩니다. **권한 기록 없음**과 **요청 충돌**은 자동으로 재전송하지 않습니다. [웹훅 가이드](lane-webhooks.md)에서 원래 요청과 연결을 확인하는 방법을 볼 수 있습니다.

패치나 연결을 삭제했거나, 같은 ID를 다른 잭에 연결했거나, 당시 잭 기록이 없으면 연결을 자동으로 선택하지 않습니다. 편집 중 **전달 시점**과 **작성자 본인 제외**는 Keeper나 그룹을 받는 쪽으로 선택했을 때만 나옵니다.

### 코스 1 · 첫 그룹 바통 터치 꽂기 (`약 2분 · 4단계`)

1. **내보냄 잭 집기**: 상단 **「기본 이벤트」** 카드에서 `작업 제출`(`domain:tasks.out.task_submitted`) 내보냄(`↑`) 잭을 누른 채 끌기 시작합니다. 눌렀다 떼면 잭이 집힙니다.
2. **구현 그룹에 연결**: 하단 **「구현 그룹」** 카드의 `쉬는 Keeper 1명`(`group:builders.in.dispatch_one`) 받음(`↓`) 잭에 놓습니다. 잭을 집어 두었으면 받음 잭을 눌러도 됩니다.
3. **리뷰 그룹 교차 검토 + 본인 제외**: `구현 그룹`의 `작업 제출`(`↑`) 잭을 `리뷰 그룹`의 `쉬는 Keeper 1명`(`↓`) 잭으로 끌어 잇고, 상단 두 번째 바의 **`작성자 본인 제외`**(`exclude_actor = true`)가 켜져 있는지 확인합니다.
4. **통과 미리보기**: **`통과 미리보기`** 버튼(또는 내보냄 잭 `Shift+클릭`)을 눌러 실제 키퍼를 깨우지 않고 전파 경로를 확인합니다.

### 코스 2 · Tools 이벤트 감지 패치 (`약 2분 · 4단계`)

1. **도구 잭 펼치기**: 상단 **「도구 실행」** 카드 머리에서 숨은 잭 수가 적힌 버튼(예: `+3 잭`)을 누릅니다. (`tool:*`은 내보냄 잭만 있으므로 도구 선택을 강제하지 않습니다. 실행이 끝난 결과인 `성공`·`실패`만 울립니다.)
2. **실패 신호 → 장애 구조 그룹**: `masc_lane_act`의 `실패`(`tool:masc_lane_act.out.failed`) 잭을 `장애 구조 그룹`의 `쉬는 Keeper 1명`(`group:incident-group.in.dispatch_one`) 잭으로 끌어 `now`로 잇습니다.
3. **성공 신호 → 운영 기록 그룹 (`CARRY`)**: `masc_transition`의 `성공`(`tool:masc_transition.out.succeeded`) 잭을 `운영 기록 그룹`의 `그룹 전체`(`group:ops-chronicle.in.broadcast`) 잭으로 끌어 잇고, 전달 시점을 **`다음 턴에 동봉`(`carry`)**으로 전환합니다. 그룹의 키퍼는 깨어나지 않고, 각자 다음 턴 문맥에서 `A masc_transition call by <키퍼 이름> succeeded. Check whether there is work for you.` 라는 줄로 이 성공을 봅니다.
4. **통과 미리보기**: **`통과 미리보기`**로 실패(즉시 대응) / 성공(다음 턴에 동봉) 분기를 확인합니다.

### 코스 3 · 합류 대기(`JOIN`) 조립 (`약 2분 · 3단계`)

1. **`JOIN` 유틸리티 추가**: 상단 **`+ 추가 ▾`** 메뉴에서 **`합류 대기`**를 선택합니다.
2. **받음 잭 둘 연결**: `구현 그룹` `작업 제출`(`group:builders.out.task_submitted`) → 첫째 슬롯, `구현 그룹` `검증 승인`(`group:builders.out.verdict_approved`) → 둘째 슬롯으로 각각 끌어 꽂습니다. 두 슬롯 모두 구현 그룹이 낸 같은 Task 를 듣습니다. 판정은 그 Task 를 낸 키퍼의 그룹에서 들립니다.
3. **배포 그룹 연결 + 통과 미리보기**: `JOIN`의 `통과`(`utility:<id>.out.fire`) 잭을 `배포 그룹` `쉬는 Keeper 1명`(`group:release-group.in.dispatch_one`) 잭으로 끌어 이은 뒤 **`통과 미리보기`**로 확인합니다.

---

## 3. 바로 복사해 쓰는 TOML 예제 6종

아래 6개 파일은 모두 서버 `Patchbay_toml.parse_toml`과 클라이언트 `renderPatchToml`의 정규(canonical) 형식과 정확히 일치합니다. `[patch]` 테이블 안에는 `id` 키를 넣지 않으며, 패치 ID는 파일명(`<id>.toml`) 또는 GraphQL `savePatch` 인자로 결정됩니다.

예제는 모두 `enabled = false` 로 시작합니다. 예제가 부르는 그룹(`group:*`)을 먼저 만든 뒤 `enabled = true` 로 바꾸세요. 그룹이 없으면 신호를 받을 사람이 없습니다. 예제 03 은 빼고 따라 하세요.

예제 03 은 `[[inserts]]`를 적어서 RFC Stage 3 전까지 `savePatch`로 저장되지 않습니다. 화면에서는 `enabled = true` 로 바꿔 저장할 수 없습니다. 파일을 손으로 고쳐 `enabled = true` 로 두면, 훅은 실행되지 않고 `c-fail-audit` 케이블만 신호를 보냅니다.

| # | 파일 | 종류 | 권한 | 핵심 패턴 |
| :--- | :--- | :--- | :--- | :--- |
| 01 | [`01-starter-group-handoff.toml`](../examples/patches/01-starter-group-handoff.toml) | `pipeline` | 일반 (`false`) | Task 생성 → 구현 그룹, 구현 그룹의 제출 → 리뷰 그룹. 두 케이블 모두 작성자를 제외합니다. |
| 02 | [`02-tool-failure-tapout-and-carry.toml`](../examples/patches/02-tool-failure-tapout-and-carry.toml) | `watch` | 일반 (`false`) | `tool:*` 실패 → `GATE(group_has_idle)` → 구조 그룹(그룹이 모두 바쁘면 게이트가 닫혀 신호를 버림) + 성공은 `carry` 로 다음 턴에 동봉 |
| 03 | [`03-operator-before-tool-hook.toml`](../examples/patches/03-operator-before-tool-hook.toml) | `watch` | 운영자 (`true`) | `[[inserts]]` 전역 `scope = "all"` · `point = "before_tool"` 및 그룹별 `before_tool:<tool>` 훅 선언 (읽어서 보여 주기만 함, 서버는 저장하지 않음) |
| 04 | [`04-addon-bidirectional-loop.toml`](../examples/patches/04-addon-bidirectional-loop.toml) | `watch` | 일반 (`false`) | Add-on 이상 감지 → 분석 그룹 → 해당 그룹이 제출한 작업의 `SWITCH` 판정 분기 → `in.refresh` / `route_owner` |
| 05 | [`05-goal-campaign-join-and-gate.toml`](../examples/patches/05-goal-campaign-join-and-gate.toml) | `pipeline` | 일반 (`false`) | `group:builders.out.task_submitted`(impl)와 `domain:verifier.out.verdict_approved`(verify)를 `JOIN(["impl", "verify"])` 으로 기다린 뒤 `GATE("approval_clear")` 배포 관문. verify 슬롯은 모든 Task 의 승인을 들어서, 구현 그룹이 내지 않은 Task 의 승인은 짝 없이 남습니다 |
| 06 | [`06-watch-radar-idle-and-stall.toml`](../examples/patches/06-watch-radar-idle-and-stall.toml) | `pipeline` | 일반 (`false`) | 작업 제출(`domain:tasks.out.task_submitted`)을 `at_tick` 으로 순찰 그룹에 전달(작성자 본인 제외) + 그룹이 모두 쉬면(`all_idle`) Add-on 갱신 + `stalled` 즉시 에스컬레이션 |

### 훅(`[[inserts]]`) 작성 시 자주 실수하는 4가지

1. **`scope`에 `"workspace"`를 쓰지 마세요.** 서버는 `"all"`, `"group:<id>"`, `"keeper:<name>"`만 허용합니다.
2. **`point`에 `:*`를 붙이지 마세요.** 모든 도구 대상은 `"before_tool"` / `"after_tool"`이며, 특정 도구만 걸 때 `"before_tool:<tool>"` / `"after_tool:<tool>"`을 씁니다. (`"after_turn"`은 서버에서 거부됩니다.)
3. **`addon` 참조는 `<run_id>/<installation_id>:<tool_name>` 형식**이어야 합니다. `:<tool_name>`이 빠지면 거부됩니다.
4. **`addon`과 `gate` 중 최소 하나는 필수**입니다. 둘 다 비어 있으면 서버가 스키마 오류를 반환합니다.

---

## 4. 파일 배치 및 적용 방법

런타임 설정은 서버가 원자적(atomic)으로 관리합니다. 운영 중에는 대시보드 UI 또는 GraphQL `savePatch` / `saveKeeperGroup` 뮤테이션으로 반영하는 것을 권장합니다.

```text
<base-path>/.masc/config/
├── groups/
│   ├── builders.toml          # group:builders 정의
│   └── reviewers.toml         # group:reviewers 정의
└── patches/
    ├── group-handoff.toml      # 패치 ID = "group-handoff" ([patch] 안에 id 없음)
    └── tool-rescue.toml       # 패치 ID = "tool-rescue"
```

- **UI에서 적용**: `프리셋 ▾`에서 서버가 제공하는 프리셋을 미리 본 뒤, 키퍼 역할 배정 시트에서 저장하거나 `TOML` 미리보기로 정규 TOML을 확인합니다.
- **기존 패치와 ID가 겹칠 때**: 프리셋 적용 시트는 기본적으로 `enabled = false` 비활성 사본 저장을 제안해 중복 신호 발화를 방지합니다.

### 저장한 패치가 잘못된 잭이나 필터로 거절될 때

**Lanes → 패치베이 → 설정 점검**에서 오류에 포인터를 올리면 문제가 생긴 필드를 볼 수 있습니다. GraphQL로는 `{ patchbay { refusedPatches { idOrFile reason detail } } }`을 조회하세요. 잭이나 필터 하나가 잘못돼도 해당 패치의 모든 케이블이 멈춥니다. 다른 유효한 패치는 계속 동작합니다.

1. 설정 루트의 `patches/<id>.toml`을 패치 디렉터리 밖에 백업합니다. 사본에서 `[patch]`의 `enabled = false`를 설정하고 오류가 가리키는 `[[cables]]`의 `from`, `to`, `when`을 확인합니다.
2. 아래 표에서 의도한 사건을 골라 다시 연결합니다. 같은 사건을 보낼 수 있는 잭이 없으면 해당 케이블을 빼고, 연결된 Join의 슬롯을 채울 수 있는지 확인하세요.
3. 아래 요청에 원래 ID와 수정한 TOML을 넣어 운영자 계정으로 실행합니다. `createOnly: false`이므로 저장에 성공하면 기존 파일이 교체됩니다. 해석할 수 없는 패치를 Keeper가 덮어쓰려고 하면 `PatchAuthorityDenied`를 받습니다.
4. `SavePatchSuccess` 응답을 받으면 새로고침한 뒤 패치가 `refusedPatches`에서 빠지고 `patches`에 나타나는지 확인합니다. 수신자와 케이블을 점검한 뒤 패치를 켜고 저장합니다.

```graphql
mutation RepairPatch($id: String!, $toml: String!) {
  savePatch(id: $id, toml: $toml, createOnly: false) {
    __typename
    ... on SavePatchSuccess { patch { id enabled } }
    ... on PatchValidationFailure { reason }
    ... on PatchAuthorityDenied { reason }
    ... on PatchStorageFailure { reason }
  }
}
```

| 오류가 난 주소 | 다시 연결할 때 확인할 점 |
|---|---|
| `domain:artifacts` 또는 `out.artifact_published` | 원고나 믹스를 **검증에 제출할 때** 알리려면 `group:writers-desk.out.task_submitted`처럼 실제 제출 그룹을 연결합니다. 작업 **완료**를 기다리면 `domain:tasks.out.task_done`을 씁니다. 두 잭 모두 산출물 게시 자체를 알리지는 않습니다. `when = "has_ref:artifact"`도 작업 참조를 받는 `when = "has_ref:task"`로 바꿉니다. |
| `connector:*` | 외부 서비스가 서명한 웹훅을 보낸다면 [웹훅 Add-on](lane-webhooks.md)을 설치하고 해당 설치의 출력 잭을 씁니다. 가이드의 예시는 `addon:webhook-demo/webhook.out.received`입니다. 이 출력의 참조 필터는 `has_ref:addon_output`입니다. |
| 서버가 거절한 `schedule:*` | 회차가 돌아올 때 알리려면 `delivery = "patchbay"`인 일정의 `schedule:<id>.out.tick`을 그 일정에 지정된 Keeper의 받은함에 연결합니다. 참조 필터는 `has_ref:schedule_occurrence`입니다. 회차의 실행 실패를 기다리던 케이블에 이 잭을 연결하면 실패 전에 발화합니다. |
| `domain:candle` | 작업 완료와 지급은 별개입니다. 지급 사건을 직접 제공하는 출력이 없으면 그 케이블은 연결하지 마세요. |

목표 완료를 기다리는 케이블은 `goal:<id>.out.completed`에 연결합니다. [Goal 원장 생산자(#58184)](https://github.com/jeong-sik/masc/pull/58184)가 완료 행을 읽을 때 이 잭이 울립니다.

### Fusion 패널과 심판 배선하기

1. 운영자 계정으로 **Lanes → 패치베이 → 프리셋**에서 **Fusion · trio** 등 실행할 프로필을 선택합니다. 서버는 현재 워크스페이스의 활성 Fusion 설정에서 목록을 만듭니다. 선택하면 꺼진 상태의 미저장 편집 사본이 열리며, Task 제출 케이블, 각 패널과 심판, 최종 결과를 받는 자리가 표시됩니다.
2. 패널의 출력을 받을 심판의 입력에 연결합니다. 예를 들어 패널 A와 B가 모두 최종 심판에 연결된 패치에서 B의 케이블을 빼면 다음 심의에서 그 심판은 A의 답을 받습니다. 1차 심판이 있는 프로필에서는 그 심판의 종합을 다음 심판의 입력으로 연결할 수 있습니다. 각 자리의 모델과 지시문은 Fusion 설정에서 읽습니다.
3. 실제로 처리할 Task 또는 Goal의 출력이 Fusion의 `in.deliberate`로 연결돼 있는지 확인합니다. `out.settled`와 `out.degraded`에서 각각 결과를 읽을 Keeper의 `in.inbox` 또는 설치한 웹훅의 `in.act:send`로 선을 이은 뒤 **저장**을 누릅니다. 실행할 준비가 되면 필요에 따라 패치를 활성화하고 저장합니다. [웹훅 설치 및 수신자 설정](lane-webhooks.md)
4. Task를 제출하고, 선택한 수신자의 영수증에서 `fusion_run` 참조의 요청 ID와 근거 리비전을 확인합니다. 배선을 수정하기 전에 이미 접수된 심의는 당시의 배선으로 끝납니다. HTTPS로 보낸 결과는 수신자의 HTTP 응답을 포함한 Lane 영수증에서 확인합니다.
5. 연결한 Keeper는 자기 수신 영수증에서 최종 답과 심판의 결정을 읽습니다. 웹훅 수신자는 같은 결정을 서명된 요청의 `fusion_result`에서 읽습니다. 심의가 저하된 경우 두 경로 모두 원인을 전달합니다. 결과를 같은 Keeper에게 되돌려 보낸 패치에서 그 Keeper가 새 일을 남기지 않으면, 이미 같은 케이블로 받은 원인은 추가로 깨우지 않습니다. 새 Task나 변경된 Goal 측정은 그 케이블을 다시 울릴 수 있습니다.

## 5. 관련 설계 문서

- [`RFC-a-patch-cable-connects-named-jacks-across-modules.md`](../rfc/RFC-a-patch-cable-connects-named-jacks-across-modules.md)
- [`RFC-patchbay-stages-first-class-modules-across-bays.md`](../rfc/RFC-patchbay-stages-first-class-modules-across-bays.md)
