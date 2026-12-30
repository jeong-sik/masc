---
rfc: "a-patch-cable-connects-named-jacks-across-modules"
title: "패치 케이블이 모듈의 이름 있는 잭을 잇고 그룹 사이를 깨운다"
status: Draft
created: 2026-12-07
updated: 2026-12-09
author: jeong-sik
related: ["lane-patch-feedback", "keeper-reaction-and-queue", "a-client-asks-by-name-and-the-shape-is-written-once"]
---

# RFC a-patch-cable-connects-named-jacks-across-modules: 패치 케이블이 모듈의 이름 있는 잭을 잇고 그룹 사이를 깨운다

- 상태: **초안.** 2026-12-07 설계 인터뷰(`/grill-me`)에서 8개 핵심 결정과 6단계 롤아웃 순서를 운영자와 확정했고(#57807), 같은 날 후속 개정으로 **모듈 우주 확장(`Tool` 1급 `Tap Out` + 양방향 `Addon` 잭)** 와 **Signal-Flow Eurorack 패치베이 UI(Zero-Bloat Task/Goal 원칙)** 를 반영했다.
- **2026-12-08 개정**: 구성원 사건은 다시 내지 않고 주소 집합으로 그룹 잭에서 들린다(§5.3). 생산자가 없는 Artifacts 모듈과 `artifact_published` 포트를 지운다. 자세한 결정은 `RFC-patchbay-stages-first-class-modules-across-bays.md` §7 에 있다.
- **2026-12-09 개정(깨움 길)**: 깨우기를 예약(schedule)과 carry 영수증으로 나누지 않는다. 모든 케이블은 Keeper 큐 하나로 가고 깨우는 때만 고른다(§5.4, §7.1). 길을 고른 근거와 지우는 것은 `RFC-patchbay-stages-first-class-modules-across-bays.md` §7.7 에 있다.
- 코드 좌표는 최초 초안 `origin/main` `0383298e759` 에서 읽었으며, 후속 개정 좌표(`config/tools/masc_lane_act.toml`, `schema.graphql`)는 `origin/main` `9c9361e79c6` 에서 확인했다.
- 이 RFC 는 `RFC-keeper-group-is-a-config-file-that-names-its-goals.md` 의 D1~D5(단일 그룹 소속, `<config_root>/groups/<id>.toml`, Goal 무소유, 프롬프트 블록)와 D6 의 권한·삭제 가드(`CanAdmin`, 구성원 존재 시 409 거절)를 유지하면서, D6 의 API 전송 경로를 GraphQL 로 정렬하고 D7 의 「실행 순서·대기 없음」 및 §7 의 「그룹 사이의 메시지 경로」를 **모듈러 패치베이의 Group In/Out 잭과 폴리포닉 분배 계약**으로 개정한다. (Stage 1 에서는 기존 모듈과 충돌을 피하기 위해 `lib/types/keeper_group.ml(i)` 대신 독립 라이브러리 `lib/patchbay/keeper_group_config.ml(i)` 로 시작한다.)

## 0. 요약

- **정의(2026-12-09 운영자 결정)**: 패치베이는 작업(Task), 목표(Goal), 추가 상태(Additional State) 각각에 훅(Hook)을 연결하는 기능이다. 상태가 바뀌면 연결한 훅이 실행된다. 아래의 모듈·잭·케이블은 이 기능을 파일과 화면으로 나타낸 방식이다. 신호를 만드는 곳(`Patchbay_producer.t`)이 있는 것은 다음과 같다. 작업(만듦·제출·찾아감·시작·완료·취소), 작업 판정(승인·반려), 승인 요청(요청·승인·반려), 도구 실행 성공·실패, 턴 종료, 예약 회차, Add-on 출력·완료, 그룹 유휴, 목표 기록, 보드, 패널 심의 종료다. 도구 호출(`out.called`)은 꽂을 수 있지만 울리지 않는다.
- 지금 MASC 의 훅(hook)·구독·그룹은 **흩어진 정적 배선**이다. 네 층(부팅 시 고정되는 `Atomic.t` Workspace 콜백, 관찰 전용 Agent Core 훅, Add-on 도구 스키마 검사 훅, Keeper 내부 하드코딩 도구 훅)이 따로 놀고, Add-on 간 배선(`Lane_addon_instance_inputs.depends_on`)은 단일 `run_id` 안에 갇혀 있으며, `lane-subscriptions.toml` 은 Add-on 출력과 단일 named `keeper_name` 을 `wake : bool` 로만 잇는다. 그룹은 아직 이름표일 뿐 입력·출력 잭이 없다.
- 이 RFC 는 모듈러 신스(Eurorack)의 패치베이 모델을 MASC 의 도메인 계약과 헌법(`docs/constitution.xml`)에 맞춰 통합한다.
  1. **7종 통합 모듈 우주(7-Module Universe)**: `Keeper`, `Group`, `Addon`(Lane Plugin), `Tool`(MCP 도구), `Domain(Tasks/Goals/Verifier/Board)`, `Schedule`(예약), `Utility`(Gate/Switch/모델 흐름 모듈) 일곱 종류가 모두 이름 있는 잭을 가진 1급 모듈이다. `Utility`(`utility:<id>`)는 패치 안에서 사건을 조건이나 분기에 따라 넘긴다. `Tool`(`tool:<tool_name>`)은 권한 경계를 명시적으로 유지하기 위해 출력 전용 `Tap Out` 잭(`out.called`, `out.succeeded`, `out.failed`, `out.all`)만 노출하며, `Addon`(`addon:<run_id>/<installation_id>`)은 `Out`(`out.<output_id>`, `out.action_completed:<action_id>`, `out.all`)과 `In`(`in.refresh`, `in.act:<action_id>`)을 모두 갖는 양방향 비동기 모듈이다. Keeper 로 들어가는 자극은 별도 큐를 만들지 않고 기존 `Keeper_event_queue` 와 `Keeper_reaction_ledger` 위에 실린다.
  2. **2종 닫힌 신호 규격**: `Trigger`(펄스 사건), `Payload_ref`(원문 산문이 아닌 불변 ID + `revision_digest` 포인터). 모든 `Trigger Out` 은 모든 `Trigger In` 에 꽂을 수 있으며, 저장·부팅 시점에 필수 `payload_ref_kind` 호환성과 턴 없는 순환을 정적 검사한다. 케이블과 Gate 유틸리티는 조건(`gate_condition`)을 달 수 있다. 조건은 신호가 아니다. 사건이 닿을 때 엔진이 그 자리에서 읽는다(§3).
  3. **중간 Hooks 는 `Tap Out` 하나다**: MCP 도구 사건(`tool:<tool_name>.out.called | succeeded | failed | all`)과 Add-on 액션 완료(`out.action_completed:<action_id>`)를 포함한 이미 커밋된 사건을 비동기 1:N 으로 팬아웃한다. 턴이나 도구 호출을 동기로 가로채는 배선은 없다.
  4. **Group 1급 모듈과 폴리포닉 4종 In 잭**: 한 Keeper 는 최대 한 그룹에 속한다(`keeper.group` -> `<config_root>/groups/<id>.toml`). 여러 그룹에 걸치는 흐름은 Y-분배 케이블로 짠다. 그룹 입력은 `in.dispatch_one`(구성원 한 명에게 전달 + `exclude_actor` 자기리뷰 방지), `in.route_owner`, `in.broadcast`, `in.quorum:<k>`(구성원 k 명에게 전달) 네 가지다.
  5. **피드백 루프**: Keeper 가 고른 사건(Task, 판정, Goal 이동, 도구 호출)을 하나 이상 지나는 `Trigger` 케이블의 순환(`A -> B -> A`)은 **숫자 홉 상한 없이 허용**한다(`docs/constitution.xml:373-396` `magic_number` / `budget_gate` 준수). 반면 `Mod_addon`·`Mod_panel` 만으로 닫히는 순환은 `validate_graph` 가 저장 시 정적으로 거절한다(`Turnless_async_cycle`). `Mod_utility` 만으로 닫히는 순환도 거절한다(`Combinational_utility_cycle`). 턴 끝처럼 아무도 고르지 않는 사건만으로 닫히는 순환은 `Patchbay_loop` 가 저장 시 거절한다(§6.1).
  6. **유틸리티와 2단계 권한 TOML**: 케이블 속성(`wake`, `when`, `exclude_actor`, `members`, `gate`)은 `[[cables]]` 에 둔다. Gate·Switch·모델 흐름 모듈은 `[[utilities]]` 에 선언한다. 패치 파일 `<config_root>/patches/<id>.toml` 은 서버만 쓴다(`RFC-0482`). Keeper 는 일반 Trigger/Group/Utility 패치를 동적으로 저장할 수 있고, `in.act:<action_id>` (`In_addon_act`) 케이블, `operator_authority = true` 패치의 작성·변경·삭제는 Operator(`CanAdmin`)만 가능하다(§7.3).
  7. **레거시 구독 흡수 및 삭제**: `lane-subscriptions.toml` 과 `Lane_addon_subscription` 을 패치베이 케이블과 `Payload_ref` 전달 영수증으로 흡수·삭제해 이중 경로를 남기지 않는다(`docs/constitution.xml:417-424` `legacy_residue`).
  8. **GraphQL 전용 계약과 Signal-Flow UI 통합**: 새 API 는 REST 대신 GraphQL(`Query.patchbay`, `Mutation.savePatch`, `Mutation.deletePatch`, `Mutation.saveKeeperGroup`, `Mutation.deleteKeeperGroup`)로만 노출하고, 대시보드 `Lanes` 의 **Signal-Flow Eurorack 패치베이 UI**(상단 Goal/Task 효율 스트립 + 최소 텍스트 하드웨어 페이스플레이트)로 통합한다.

## 1. 지금 코드의 세 가지 단절

### 1.1 훅이 네 층에 흩어져 있고 런타임에 꽂고 뺄 수 없다

| 층 | 현재 위치 | 형태와 한계 |
|---|---|---|
| Workspace 라이프사이클 훅 | `lib/workspace/workspace_hooks.mli:1-106` | `observe_task_fn`, `on_goal_projection_mutation_fn`, `on_workspace_message_mutation_fn` 등이 `Atomic.t` 단일 함수 참조다. 부팅 시 정적 배선으로 한 개만 덮어쓰며, 1:N 팬아웃·필터·저장 가능한 배선표가 없다. |
| Agent Core / Keeper 훅 | `lib/keeper/keeper_hooks_agent_core.mli:1-10` | `Agent_core.Hooks` 콜백을 MASC 비용·메트릭·도구 타이밍 기록에 연결한다. 문서에 명시된 대로 **실행 결정을 내리지 않는 관찰 전용** 브리지다(`without making an execution decision`). |
| Add-on 도구 미들웨어 훅 | `lib/lane_addon/lane_addon_tool_hooks.mli:1-19` | `Validate_input \| Validate_output` 두 가지 불변 스키마 검사만 제공한다. 도구 인자/결과 기반 컨텍스트 주입·승인 요구·다른 모듈 트리거로 확장되지 않는다. |
| Keeper 도구 실행 훅 | `lib/keeper/keeper_run_tools_hooks.ml` | Keeper 런타임 내부 코드에 하드코딩된 연결로, 운영자나 Keeper 가 선언 파일로 조회·재배선할 수 없다. |

### 1.2 Add-on 랙과 구독이 `run_id` 와 1:1 Keeper 단위에 갇혀 있다

- Add-on 랙 모델(`dashboard/src/workspaces/runtime/addon-rack.ts:1-8,22,43`)은 `run_id` 하나 안에서만 `lane_output` 입력을 연결한다(`Lane_addon_instance_inputs.depends_on`). Add-on 간 배선도 비순환 관측 갱신에 한정된다.
- Keeper 구독(`lib/lane_addon/lane_addon_subscription.mli:13-19`, 저장 파일 `<config_root>/lane-subscriptions.toml` — `lib/lane_addon/lane_addon_subscription.ml:86`)은 `(keeper_name, run_id, installation_id, output_id, wake : bool)` 5-튜플이다.
  - `wake` 가 `bool` 뿐이라 `Now` / `At_tick` / `Carry` 깨우기 정책을 표현하지 못한다.
  - 대상이 항상 **특정 Keeper 1명**(`keeper_name`)이라 그룹에 나눠 줄 수 없다.
  - 생산자가 항상 Add-on `output_id` 라 Task 제출, 검증 거절, Goal 단계 전이, Keeper 턴 종료, MCP 도구 호출/성공/실패(`masc_transition`, `masc_lane_act` 등) 같은 사건을 같은 패치 문법으로 꽂을 수 없다.
  - 반대로 다른 사건이 Lane Plugin 의 관측 갱신(`refresh`)이나 선언된 `masc_lane_act` 액션을 직접 트리거하는 양방향 배선도 없다.

### 1.3 무분별한 깨우기 비용과 그룹 간 트리거 부재

- `RFC-keeper-reaction-and-queue.md:14,19-20,67` 의 운영 실측(2026-11-21 11:00~24:00 KST, 13시간)에서 Keeper 17개가 **3,419번의 턴**을 열었고 Claude Code 문맥 토큰 **20.7억**을 소비했다(예약 43%, Board 31%, Keeper 채팅 15%, 주기 9%).
- Board 브로드캐스트나 주기 폴링에 의존해 「빌더가 끝내면 리뷰어 중 한 명만 깨고, 거절되면 작성자에게만 되돌린다」 같은 그룹 간 협업을 흉내 내면 관련 없는 Keeper 까지 깨어나거나(토큰 낭비), 다음 주기까지 방치된다(지연 증가).
- 한편 `RFC-keeper-group-is-a-config-file-that-names-its-goals.md` 는 그룹을 `.masc/config/groups/<id>.toml` 로 올리는 D1~D6 을 정했지만 개정 전 D7(`:154-158`)과 §7(`:188-192`)에서 실행 순서·대기와 그룹 간 메시지 경로를 범위 밖으로 두었다(개정 후 D7 `:154-160`). 그 결과 그룹을 1급 모듈로 꽂아 쓰는 표준 경로가 비어 있다.

## 2. 7종 모듈 우주 (7-Module Universe)

패치베이에 올라가는 모든 대상은 닫힌 합타입 `module_addr` 로 식별된다(`docs/constitution.xml:195-199` `closed_sum_over_string`).

| 모듈 종류 | 주소 형식 | 대표 `Out` 잭 | 대표 `In` 잭 |
|---|---|---|---|
| `Keeper` | `keeper:<name>` | `out.turn_closed`, `out.task_submitted`, `out.verdict_approved`, `out.verdict_rejected`, `out.all` | `in.inbox` |
| `Group` | `group:<id>` | 구성원 사건(`out.task_submitted`, `out.verdict_approved`, `out.verdict_rejected`, `out.turn_closed`, `out.all`) + 그룹 자체 사건(`out.all_idle`) | `in.dispatch_one`, `in.route_owner`, `in.broadcast`, `in.quorum:<k>` |
| `Addon` (Lane Plugin) | `addon:<run_id>/<installation_id>` | `out.<output_id>`, `out.action_completed:<action_id>`, `out.all` (`all` 은 와일드카드 예약 포트, `action_completed:` 는 예약 접두사) | `in.refresh`, `in.act:<action_id>` |
| `Tool` (MCP 도구) | `tool:<tool_name>` | `out.called`, `out.succeeded`, `out.failed`, `out.all` (예: `tool:masc_transition.out.succeeded`, `tool:masc_lane_act.out.failed`) | 없음 (**출력 전용**) |
| `Domain` | `domain:tasks \| goals \| verifier \| board` | `out.task_submitted`, `out.verdict_approved`, `out.verdict_rejected`, `out.all` | 없음 (도메인 상태 변경은 기존 소유 경로와 권한으로만 수행) |
| `Schedule` (예약) | `schedule:<id>` | `out.tick`, `out.all` | 없음 (**출력 전용**) |
| `Utility` | `utility:<id>` | `out.fire`(Gate·모델 흐름 모듈), `out.branch:<name>`(Switch) | `in.trigger` |

- **11-생성자 1급 모듈 확장**: 개별 `goal:<goal_id>`, `board:<sub_board>`, `panel:<preset>`, `domain:tasks` 세부 전이 포트 및 개별 페이스플레이트(Un-Bucketing) 법칙은 `RFC-patchbay-stages-first-class-modules-across-bays.md` §2–§3 에서 정의한다.

### `Tool` (`tool:<tool_name>`) 의 출력 전용 원칙

- `tool:<tool_name>` 은 `Trigger` 케이블에서 **1급 `Tap Out` 생산자 전용**이다. 어떤 MCP 도구든 `out.called`, `out.succeeded`, `out.failed`, `out.all` 잭으로 비동기 팬아웃할 수 있다(예: `tool:masc_transition.out.succeeded`, `tool:masc_lane_act.out.failed`).
- **`Trigger` 케이블의 수신 대상(`to`)으로는 금지한다.** `tool:<tool_name>.in.*` 잭 문자열은 `Patchbay_first_class.parse_in_jack` 이 거절하고, 값으로 만든 `Mod_tool _` 대상 잭은 `validate_in_jack` 이 `Incompatible_module_port` 로 거절한다. 엔진 전달 경로에서도 no-op 이다.
- **이유(명시적 권한 경계)**: 케이블이 Keeper 나 Add-on 소유자 없이 임의의 원시 MCP 도구를 직접 실행하면 실행 주체(`actor`), capability, 승인 책임이 사라진다. 도구를 실행하려면 `keeper:<name>.in.inbox` / `group:<id>.in.*` 로 소유 Keeper 를 깨우거나, 선언된 스키마·권한이 있는 Lane Plugin 의 `addon:<run_id>/<installation_id>.in.act:<action_id>` 로 연결한다.

### `Utility` (`utility:<id>`) 는 패치 안에서 사건을 넘긴다

- 유틸리티는 그 패치의 `[[utilities]]` 에 선언한다(§7.2). 선언하지 않은 유틸리티로 가는 잭은 `Undeclared_utility` 로 거절한다. Switch 에 없는 분기는 `Undeclared_switch_branch` 로 거절한다.
- 유틸리티는 스스로 아무것도 전하지 않는다. `in.trigger` 로 들어온 사건을 같은 패치에서 그 유틸리티를 떠나는 케이블로 넘긴다. 넘겨받은 케이블은 자기 `when` 과 `gate` 를 다시 본다.
  - **Gate**: 조건(`gate_condition`, §3)을 읽는다. 열리면 `out.fire` 로 넘기고, 들어온 케이블에 `Passed_on` 을 남긴다. 닫히면 넘기지 않고 `Withheld_gate_shut` 을 남긴다. 조건이 묻는 기록을 읽지 못하면 넘기지 않고 `Withheld_gate_unread` 를 남긴다.
  - **Switch**: 분기마다 필터(`cable_filter`)를 하나 가진다. 사건이 지나는 분기마다 `out.branch:<name>` 로 넘긴다. 여러 분기가 맞으면 모두 넘긴다. 한 분기라도 사건을 읽으면 들어온 케이블에 `Passed_on` 을 한 번 남긴다. 어느 분기도 읽지 않으면 아무것도 남기지 않는다.
  - **패널 심의**는 패치에 원문 입력과 출력, 그 사이에 연결할 호출·수집·비교를 선언한다. `panel:<preset>.in.deliberate`가 울리면 그 패치의 지시문과 배선을 함께 읽는다. 심의 결과도 같은 패치의 케이블로 전달한다.
- 한 사건은 한 길에서 같은 유틸리티를 한 번만 지난다.
- 유틸리티는 앞 사건을 기억하지 않는다. 사건마다 그 자리에서 답한다.
- 유틸리티 id 는 패치마다 따로다. 다른 패치의 같은 id 와 섞이지 않는다.

### `Schedule` (`schedule:<id>`) 은 예약 회차를 알린다

- `masc.keeper_wake` 예약의 `delivery` 가 `"patchbay"` 면 회차가 도래할 때 `schedule:<id>.out.tick` 이 울린다. 사건 id 는 회차에서 나온다(`schedule-tick-<occurrence_id>`). 봉투는 `schedule_occurrence` 포인터를 싣는다.
- 회차는 그 예약에 지정한 Keeper 에게 온 것이다. 그래서 그 Keeper 의 `keeper:<name>.in.inbox` 로 가는 케이블만 받는다. 다른 받는 쪽으로 가는 케이블은 아무것도 전하지 않는다.
- `now`·`at_tick` 케이블이면 스케줄러가 예약 행을 직접 넣는다. 패치를 거치지 않는 예약의 행과 같아서 답장 목적지를 싣는다. 패치베이는 행을 더하지 않고 통과 기록 줄만 적는다. `carry` 케이블만 있으면 회차를 다른 사건처럼 전한다. 답장 목적지가 있는 예약은 `now`·`at_tick` 케이블이 있어야 넘어간다.
- 받는 Keeper 의 주인이 사람이면 `wake` 가 무엇이든 케이블이 줄을 넣는다. 그 Keeper 는 패치가 권한을 가졌다고 적힌 줄에만 턴을 여는데, 예약 행에는 그 칸이 없다. 케이블의 줄에는 답장 목적지가 없어서, 답장 목적지가 있는 예약의 회차는 까닭을 남기고 끝난다.
- 스케줄러는 회차가 받아들여질 때까지 회차를 쥐고 있다. 라우팅이 실패하거나 Keeper 의 큐가 줄을 거절하면 같은 회차를 다시 넘긴다. Keeper 큐는 사건 id 하나를 한 번만 받으므로 두 번째 넘김은 늘어나는 것이 없다.

### `Addon` (Lane Plugin) 양방향 잭과 비동기 런타임 경계

- Stage 1 에서 기존 출력 전용 제약을 해제해(계획 / planned), Lane Plugin (`addon:<run_id>/<installation_id>`)을 **`Out` + `In` 양방향 1급 모듈**로 정의한다.
  - `Out` 잭: 기존 `out.<output_id>`, `out.all` 에 더해 선언된 액션 완료를 알리는 **`out.action_completed:<action_id>`** 를 노출한다.
  - `In` 잭: 플러그인 관측 갱신을 트리거하는 **`in.refresh`** (`Trigger_addon_refresh`)와, 선언된 `lane_act` 액션을 트리거하는 **`in.act:<action_id>`** (`Trigger_addon_act`)를 노출한다.
- **`in.act:<action_id>` 실행 계약 (계획 / planned, 기존 `masc_lane_act` 검증·권한 재사용)**: `in.act:<action_id>` 케이블 역시 원문 산문 없이 `Payload_ref` 포인터 목록(`trigger_envelope.refs`)만 실어 보내며, Stage 2+ 런타임은 기존 `masc_lane_act`(`config/tools/masc_lane_act.toml:1-30`)의 계약을 다음 네 가지 확정 규칙으로 충족한다.
  1. **실행 권한 — Option (a) (`operator_authority = true` 필수)**: `In_addon_act` (`addon:<run_id>/<installation_id>.in.act:<action_id>`) 케이블을 하나 이상 선언하는 패치는 2단계 권한 규칙을 따라 반드시 `[patch] operator_authority = true` 를 설정해야 한다. 이는 `Patchbay_toml.parse_toml`, `Patchbay_toml.authorize_write`, GraphQL `Mutation.savePatch`, 그리고 UI `isLocked` / `canConnectJacks` 에서 일관되게 강제한다. `Trigger_addon_act` 는 `patch_id`, 닫힌 권한 표식 `authority : act_authority` (`Operator_declared`), `subject_key`, `revision_digest`, 그리고 결정적 `request_id` 를 함께 실으며, Stage 2 는 `Operator_configuration` 권한으로 `masc_lane_act` 를 디스패치한다.
  2. **결정적 `request_id`**: `request_id = "patchbay:" ^ sha256_hex(len_prefixed [patch_id; cable_id; subject_key; event_id])` 로 생성한다. 같은 사건은 같은 `request_id` 를 얻는다. 원장을 읽는 생산자가 재시작 뒤 같은 줄을 다시 내도 동작은 한 번만 돈다. 같은 상태에 다시 닿은 일은 새 사건이라 새 `request_id` 를 얻고, 동작이 다시 돈다. 예: 반려된 Task 를 다시 제출하면 제출 사건에 건 동작이 다시 돈다.
  3. **`expected_incarnation` 고정 영수증**: 특정 `request_id` 를 처음 디스패치할 때(기존 영속 디스패치 영수증이 없을 때) Stage 2 는 `(run_id, installation_id)` 에 연결된 단일 live attached 워커의 incarnation 을 읽어 `(request_id, target_incarnation)` 을 `masc_lane_act` 호출 전에 영속 저장한다. `(run_id, installation_id)` 에 연결된 live attached 워커가 **0개이거나 2개 이상(모호)** 이면 Stage 2 는 `(request_id, target_incarnation)` 영수증을 **저장하지 않고** `masc_lane_act` 도 호출하지 않은 채 fail-closed 로 거절한다. 호출 결과가 불명(unknown outcome)이거나 워커가 새 incarnation 으로 재시작되더라도 Stage 2 는 해당 `request_id` 에 새 incarnation 을 **절대 치환·재시도하지 않는다**.
  4. **표준 `action` 본문**: `{"action_id", "refs": [{"kind", "id", "revision_digest"}, ...], "subject_key", "source_event_id", "patch_id", "cable_id"}` 형식의 표준 JSON 을 구성해 `masc_lane_act` 를 통해 대상 액션의 `action_schema` 로 검증한다(스키마가 맞지 않는 액션은 부작용 없이 fail-closed 거절). `action_id` 는 잭 `in.act:<action_id>` 의 그 값이다. Add-on 패키지는 액션 도구를 하나만 내놓으므로(`action_tool`), 본문에 `action_id` 가 없으면 한 Add-on 의 `in.act:a` 와 `in.act:b` 가 같은 본문을 보내 워커가 둘을 가르지 못한다.
- **비동기 런타임 경계와 턴 경계의 구분**: `Mod_addon` 은 비동기 워커 경계이지만, LLM 턴 경계는 아니다. 따라서 `Mod_addon`·`Mod_panel` 만으로 닫히는 순환은 `Patchbay_signal.validate_graph` 가 `Turnless_async_cycle` 로 정적 거절한다(§6.1). 또한 Stage 2 의 `Trigger_addon_act` 호스트 디스패치는 Keeper 의 `tool:masc_lane_act.out.*` 사건을 합성 발행하지 않는다(`Mod_tool` 은 `In` 잭이 없으며, 완료 신호는 `addon:<run_id>/<installation_id>.out.action_completed:<action_id>` 로만 방출된다).

### 기존 큐·원장 재사용 원칙

- 패치베이는 **두 번째 per-Keeper 큐를 만들지 않는다.**
- Keeper 에게 최종 전달되는 `Wake_keeper` 효과는 기존 `Keeper_event_queue`(`lib/keeper_runtime/keeper_event_queue.mli:1-16`, `lib/keeper/keeper_registry_event_queue.mli:1-8`)에 적재되고, 자극·반응 인과는 `Keeper_reaction_ledger`(`lib/keeper/keeper_reaction_ledger.mli:1-40`)에 기록된다.
  - `origin/main` `0383298e759` 기준 `Keeper_event_queue.stimulus` 는 `{ post_id; urgency; arrived_at; payload }` 만 가지며 `Now | At_tick | Carry` 는 `Keeper_stimulus_wake_policy` (`lib/keeper/keeper_stimulus_wake_policy.mli:30-33`)에서 평가한다. 따라서 패치베이 전용 `stimulus_payload` variant (`lib/keeper_runtime/keeper_event_queue.mli:107`) 하나를 기존 큐에 더한다.
  - 깨우는 때는 큐 행의 `urgency` 가 이미 저장한다(`Now` 는 `Immediate`, `At_tick` 은 `Normal`, `Carry` 는 `Low`, `lib/keeper/keeper_stimulus_wake_policy.ml:119-123`). 따로 `wake_mode` 필드를 두지 않는다(2026-12-09 개정, stages RFC §7.7).
- 엔진(`Patchbay_engine`)은 사건 사이에 기억하는 것이 없다. 패치·명단·사건만으로 답하고, 상태 파일을 두지 않는다. Add-on 동작의 `(request_id, target_incarnation)` 영수증은 Stage 2 호스트 디스패치 계층이 따로 영속 관리한다(§2 3항).

## 3. 2종 표준 신호 규격 (Trigger / Payload_ref)

모듈러 신스가 몇 가지 전압 약속만으로 서로 다른 제조사의 모듈을 잇듯, MASC 패치베이는 **두 가지 닫힌 신호 타입**만 정의한다.

모듈 주소(`module_addr`), 출력·입력 포트(`out_port`, `in_port`), 잭(`out_jack`, `in_jack`), `payload_ref_kind`·`payload_ref`, `wake_mode` 는 `Patchbay_first_class`(`masc.patchbay_stage`)가 정의한다. 목록과 문자열 문법은 `RFC-patchbay-stages-first-class-modules-across-bays.md` §2 에 있다. `Patchbay_signal`(`masc.patchbay`)은 그 위에 케이블이 실행 중에 나르는 것만 더한다.

```ocaml
type verdict =
  | Verdict_approved
  | Verdict_rejected

type task_transition =
  | Task_claimed
  | Task_started
  | Task_done
  | Task_cancelled
  | Task_released

type goal_phase =
  | Goal_executing
  | Goal_verifying
  | Goal_awaiting_confirmation
  | Goal_completed
  | Goal_dropped
  | Goal_paused
  | Goal_blocked

type approval_moment =
  | Approval_requested
  | Approval_approved
  | Approval_rejected

type trigger_fact =
  | Tool_called of { tool_name : string }
  | Tool_succeeded of { tool_name : string }
  | Tool_failed of { tool_name : string }
  | Turn_closed
  | Approval of { moment : approval_moment; tool_name : string }
  | Task_submitted
  | Task_created
  | Task_transitioned of task_transition
  | Goal_phase_changed of goal_phase
  | Goal_criterion_reviewed
  | Verification_verdict of { verdict : verdict; producer : string option }
  | Addon_output_committed of { output_id : string }
  | Addon_action_completed of { action_id : string }
  | Schedule_tick of { keeper_name : string; message : string }
  | Group_all_idle
  | Board_post_published
  | Board_comment_published
  | Board_upvoted
  | Panel_settled
  | Panel_degraded
```

- `goal_phase` 는 `Goal_phase.Kind.t` 와 생성자가 하나씩 맞는다. `masc.patchbay` 는 Goal 라이브러리 아래에 있으므로 런타임(`Patchbay_runtime`)이 둘을 잇는다.
- Board 사건(`Board_post_ref`)은 Board 생산자가 `Board_post_published`·`Board_comment_published`·`Board_upvoted` 로 낸다.
- `Schedule_tick` 은 예약 회차가 `keeper_name` 에게 도래했다는 사실이다. 그 Keeper 의 `in.inbox` 로 가는 케이블만 받는다(§2).
- `Panel_settled`·`Panel_degraded` 는 케이블이 시작한 심의가 끝났다는 사실이다. 출력에 연결한 값이 도착하면 전자, 도착하지 못하면 후자다. 비교 실행 여부와 별개다.
- 생산자가 없는 사실(`Turn_opened`, `Artifact_published`)은 두지 않는다(2026-12-08 개정).

```ocaml
type trigger_envelope = {
  event_id : string;
  source : module_addr;
  subject_key : string;
  fact : trigger_fact;
  refs : payload_ref list;
  actor : string option;
}

(* 케이블의 gate 와 Gate 유틸리티가 읽는 조건 *)
type gate_condition =
  | Gate_const of bool
  | Gate_goal_phase_is of { goal_id : string; phase : goal_phase }
  | Gate_group_has_idle of slug
  | Gate_approval_clear
  | Gate_all of gate_condition list
  | Gate_not of gate_condition

type act_authority =
  | Operator_declared

(* Patchbay_engine.dispatched_effect. 모든 효과는 patch_id, cable_id 와
   케이블의 두 끝(ends)을 싣는다. 아래에서는 그 셋과 envelope 를 줄였다. *)
type dispatched_effect =
  | Wake_keeper of {
      keeper_name : string;
      wake : Patchbay_first_class.wake_mode;
      also_via : cable_ref list;   (* 같은 사건을 같은 Keeper 에게 나른 다른 케이블 *)
      operator_authority : bool;
    }
  | Withheld_from_keeper of { keeper_name : string; wake : wake_mode }
  | Withheld_goal_links_unread
  | Withheld_no_member
  | Withheld_loop of { held : loop_delivery }
  | Withheld_quorum_short of { required : int; available : int }
  | Withheld_gate_unread
  | Withheld_gate_shut
  | Passed_on
  | Trigger_addon_refresh of { run_id : string; installation_id : string }
  | Trigger_addon_act of {
      authority : act_authority;
      run_id : string;
      installation_id : string;
      action_id : string;
      subject_key : string;
      revision_digest : string;
      request_id : string;
    }
  | Trigger_panel_deliberate of {
      authority : act_authority;
      wiring : Patchbay_panel_wiring.t;   (* 질문을 받았을 때 패치에 선언한 모듈과 연결 *)
      subject_key : string;
    }
```

- `Withheld_*` 는 전하지 않은 까닭이다. 통과 기록에 한 줄로 남는다.
- `Passed_on` 은 사건이 Gate 나 Switch 를 지나갔다는 줄이다. 그 유틸리티로 들어온 케이블에 남는다.

### 조건 (`gate_condition`)

- 조건은 신호가 아니다. 케이블에 실리지 않는다. 사건이 케이블이나 Gate 에 닿을 때 엔진이 `eval_gate` 로 그 자리에서 읽는다.
- 답은 셋이다. 열림(`Gate_opens`), 닫힘(`Gate_shuts`), 못 읽음(`Gate_unread`)이다.
  - 닫히면 아무것도 전하지 않고 `Withheld_gate_shut` 을 남긴다. 사건을 붙들어 두지 않는다. 나중에 조건이 열려도 다시 보내지 않는다.
  - 못 읽으면 아무것도 전하지 않고 `Withheld_gate_unread` 를 남긴다.
- 케이블은 `when` 필터를 먼저 읽는다. 필터가 거른 사건에는 조건을 읽지 않고 아무것도 남기지 않는다.
- 조건마다 읽는 것:

| 조건 | 열리는 때 | 닫히는 때 | 못 읽는 때 |
|---|---|---|---|
| `Gate_const b` | `b = true` | `b = false` | 없다 |
| `Gate_goal_phase_is` | 그 Goal 의 지금 단계가 `phase` 다 | 단계가 다르거나 그 Goal 이 없다 | Goal 저장소를 읽지 못했다 |
| `Gate_group_has_idle` | 그 그룹에 쉬는 구성원이 있다 | 쉬는 구성원이 없다 | 그룹 구성원을 읽지 못했다 |
| `Gate_approval_clear` | 작업 공간의 승인 대기열이 비었다 | 기다리는 승인이 있다 | 승인 대기열을 읽지 못했다 |
| `Gate_all` | 모두 열린다 | 하나라도 닫힌다 | 닫힌 것이 없고 못 읽은 것이 있다 |
| `Gate_not` | 안의 조건이 닫힌다 | 안의 조건이 열린다 | 안의 조건을 못 읽었다 |

- 엔진은 조건을 기억하지 않는다. 조건이 나중에 열려도 지나간 사건을 다시 보내지 않는다.

### 신호 불변식

1. **원문 금지, 불변 포인터 전용(`Payload_ref`)**: 케이블 위에는 자유 산문이나 원본 문서 본문을 싣지 않는다. `kind`, `id`, `revision_digest` 세 값만 흘린다. 수신 Keeper 또는 Add-on 핸들러는 자신의 읽기 권한으로 최신이 아닌 **정확히 지목된 리비전**을 읽는다(`RFC-lane-patch-feedback` §3 계승).
2. **범용 `Trigger` 호환 + 정적 `payload_ref_kind` 검증**: 어떤 `Trigger Out` 이든 어떤 `Trigger In` 에 꽂을 수 있다. 단, 저장·부팅 시 `Patchbay_signal.validate_graph` 가 다음을 검사하고 위반 시 거절한다.
   - `produced_ref_kinds from_jack.port` 가 `required_refs_of_in_port to_jack.port` 를 채울 수 없으면 `Patchbay_first_class.validate_cable_payload_refs` 가 거절하고(`Invalid_jack`), `Filter_has_ref`·`Filter_goal_id` 가 요구하는 kind 를 그 출력 포트가 내지 않으면 `Filter_ref_never_produced` 로 거절한다. `Out_tool_called | Out_tool_succeeded | Out_tool_failed` 와 `Out_addon_action_completed _` 는 `all_payload_ref_kinds` 를 생산하고, `In_addon_refresh | In_addon_act _` 의 `required_refs_of_in_port` 는 `Req_any` 이므로 모든 `Trigger Out` 을 받을 수 있다.
   - `out_port_matches_fact` 는 `Out_tool_called -> Tool_called _`, `Out_tool_succeeded -> Tool_succeeded _`, `Out_tool_failed -> Tool_failed _`, `Out_addon_action_completed id -> Addon_action_completed { action_id }` (`action_id = id`) 를 정확히 1:1 매칭한다. `Out_all` (`out.all`) 은 모든 `trigger_fact` 에 매칭된다. `Filter_tool_name expected` (`when = "tool:<name>"`) 는 `Tool_called`, `Tool_succeeded`, `Tool_failed` 세 variant 모두에서 `tool_name = expected` 를 매칭하며, `from_jack.owner = Mod_tool actual` 인 케이블에서 `expected <> actual` 이면 `validate_graph` 가 `Conflicting_tool_filter` 로 정적 거절한다.
   - 다중 패치 합 그래프 순환 검증(`Patchbay_signal.patch_edges` 로 만든 간선에 `Patchbay_first_class.validate_turnless_cycles`): 활성(`enabled = true`) 패치 집합 전체에 대해 결정적 **Tarjan SCC** 를 실행한다. `Utility`, `panel`, `Walk`는 패치마다 따로 센다. `Addon`은 여러 패치가 같은 설치를 쓸 수 있다. 다른 모듈로 들어가거나 거기서 나오는 케이블은 고리를 닫지 않는다(숫자 상한 없음; §6.1). 비자명 SCC(크기 ≥ 2 또는 자기 간선)마다 참여 `patch_ids` 와 결정적 증인 경로 `path` 를 보고한다.
   - 모듈-포트 호환성은 `Patchbay_first_class.validate_out_jack`·`validate_in_jack` 이 본다. `Mod_tool _` 는 `Out_all | Out_tool_called | Out_tool_succeeded | Out_tool_failed` 만 노출하고 입력 포트가 없다. `Mod_tasks`·`Mod_verifier`·`Mod_goal _`·`Mod_board _` 도 출력 전용이다. `Mod_schedule _` 는 `Out_schedule_tick | Out_all` 만 노출하는 출력 전용이다. `Mod_addon _` 는 `Out_all | Out_addon_output _ | Out_addon_action_completed _` 와 `In_addon_refresh | In_addon_act _` 를 허용한다. 입력 포트가 없는 모듈로 가는 잭 문자열은 `Patchbay_first_class.parse_in_jack` 이 파싱 단계에서 거절한다.
   - `Mod_utility _` 는 `In_utility_trigger` 를 받는다. Gate·모델 흐름 모듈은 `Out_utility_fire` 를, Switch 는 선언한 분기의 `Out_switch_branch _` 를 낸다. `out.all` 은 없다. 패치가 선언하지 않은 유틸리티는 `Undeclared_utility`, 선언하지 않은 분기는 `Undeclared_switch_branch` 로 거절한다.
   - `In_group_quorum k` 는 `k >= 1` 이어야 한다. 아니면 `Invalid_quorum` 으로 거절한다.
   - `Mod_tool ""`, `Out_addon_output ""`, `Out_addon_action_completed ""`, `In_addon_act ""` 등 빈(공백 포함) 식별자를 거절한다. Switch 분기 이름이 비었거나 겹치면 `Invalid_switch_branches` 로 거절한다.
3. **모르는 문자열 거절(`strict_parse_no_default`)**: `docs/constitution.xml:201-205` 에 따라 패치·그룹 TOML 과 JSON 상태(`module_addr` 의 `"tool"`, `trigger_fact` 의 `"tool_succeeded"` / `"tool_failed"` / `"addon_action_completed"`)의 알 수 없는 키, 잘못된 잭 접두사, 알 수 없는 포트 이름은 기본값으로 누르지 않고 파싱 오류로 거절한다.

## 4. 중간 Hooks: `Tap Out`

중간 훅은 신스 믹서의 **Aux/Tap Out** 이다. 이미 커밋된 사건을 복제해 보낼 뿐이고, 실행 중인 턴이나 도구 호출을 가로채지 않는다.

### 4.1 `Tap Out` (비동기 1:N 팬아웃)

- 턴 시작/종료, MCP 도구 호출·성공·실패(`tool:<tool_name>.out.called | succeeded | failed | all`, 예: `tool:masc_transition.out.succeeded`, `tool:masc_lane_act.out.failed`), Task 제출, 검증 판정, Add-on 출력 커밋(`out.<output_id>`) 및 액션 완료(`out.action_completed:<action_id>`) 등 **이미 커밋된 사건**을 복제해 0개, 1개, N개의 케이블로 보낸다.
- 원래 실행 중인 Keeper 턴, 도구 호출, 또는 도메인 전이를 **절대 기다리지 않으며**, 수신 쪽 실패가 생산자 커밋을 되돌리지 않는다.
- LLM Keeper <-> LLM Keeper, Group <-> Group 협업과 `tool:<name>` -> `addon:...in.refresh`/`in.act` 반응은 **항상 `Tap Out` 케이블**로만 잇는다. `tool:<name>` 은 `Tap Out` 생산자 전용이며 케이블로 원시 도구를 역호출하지 않는다(§2).

## 5. Group 1급 모듈과 폴리포닉 4종 In 잭

### 5.1 단일 그룹 소속 유지 (D1~D5 + D6 가드 보존, D6 전송·D7 개정)

- 그룹 설정 파일은 `<config_root>/groups/<id>.toml` 이다(`id` 는 `[a-z0-9]+(-[a-z0-9]+)*`, 최대 64자, 파일 안에 `id` 키 금지).
- **1 Keeper = 최대 1 Group** 원칙을 유지한다(`keeper.group` 단일 참조). 한 Keeper 가 여러 그룹 일을 함께 받아야 할 때는 다중 소속을 만들지 않고 **Y-분배 패치 케이블(`Mult`)** 로 필요한 사건만 복제한다.
- 소속 판정은 `No_group | Member of t | Missing_group of id | Invalid_group_reference of string | Unreadable_group of id * read_error` 닫힌 5-분기로 읽는다. 구성원이 참조 중인 그룹은 `Group_has_members` 오류로 삭제를 거절한다.
- **그룹이 여전히 하지 않는 것**: 그룹 자체는 RBAC 실행 권한이나 도구 접근 권한을 부여하지 않는다. 권한은 Keeper·Operator·Lane 선언의 기존 경계를 따른다.

### 5.2 폴리포닉 4종 `In` 잭 (Voice Allocation)

폴리포닉 신스가 들어오는 음을 놀고 있는 보이스에 배분하듯, `group:<id>` 는 네 가지 `In` 잭을 제공한다.

| `In` 잭 | 동작 | `exclude_actor = true` 시 | 쉬는 구성원이 없을 때 |
|---|---|---|---|
| `in.dispatch_one` | 적격 구성원 **정확히 1명**에게 `Wake_keeper` 를 발행한다. 쉬는 구성원(`Member_idle`)이 먼저다. 그 무리를 이름순으로 세우고 `sha256(event_id) mod 인원` 번째를 고른다. | `envelope.actor` 와 이름이 같은 구성원은 후보에서 제외한다(자기 PR/Task 자기 리뷰 방지). | 바쁜 구성원(`Member_busy`) 가운데 같은 규칙으로 1명을 고른다. 그것도 없으면 멈춘 구성원(`Member_stopped`) 가운데 고른다. 줄은 그 Keeper 의 `Keeper_event_queue` 에서 기다린다. 구성원이 없는 그룹이면 전하지 않고 통과 기록에 적는다. |
| `in.route_owner` | `owner_of_subject ~subject_key` 가 돌려준 소유 Keeper 가 해당 그룹 적격 구성원이면 그 Keeper 에게 sticky 라우팅한다. | 소유자가 `exclude_actor` 에 걸리거나 그룹 밖이면 `dispatch_one` 으로 폴백한다. | 소유자는 상태와 상관없이 받는다. 소유자가 없으면 `dispatch_one` 과 같다. |
| `in.broadcast` | 그룹의 **모든 적격 구성원**에게 `Wake_keeper` 를 발행한다(권장 기본값 `wake = "at_tick"`). | `envelope.actor` 제외. | 각 적격 구성원의 `Keeper_event_queue` 에 `wake` 모드로 적재한다. |
| `in.quorum:<k>` | 적격 구성원 **k 명**에게 한 번씩 `Wake_keeper` 를 발행한다. 쉬는 → 바쁜 → 멈춘 순으로 줄을 세운다. 같은 무리 안에서는 이름순 줄을 `sha256(event_id)` 로 정한 자리에서 돌려 세운다. 앞에서 k 명을 고른다. | `envelope.actor` 제외. | 바쁜·멈춘 구성원도 센다. 적격 구성원이 k 명보다 적으면 아무에게도 전하지 않고 통과 기록에 `Withheld_quorum_short { required; available }` 를 남긴다. 구성원이 없는 그룹이면 `Withheld_no_member` 다. |

- 케이블이 `members = ["이름", ...]` 를 적으면 네 잭 모두 구성원과 적힌 이름의 교집합을 그룹으로 읽는다. 위 표의 「구성원」이 그 교집합이다. 적지 않으면 구성원 전체다. 순환 검사(§6.1)도 그 교집합을 따른다.
- 그룹은 사건을 쌓아 두지 않는다. 받을 구성원을 그 자리에서 정해 그 Keeper 의 큐에 넣는다.
- 구성원 상태는 셋이다. `Member_idle` 은 돌고 있고 열린 턴도 큐에서 기다리는 행도 없다. `Member_busy` 는 턴 중이거나 큐에 행이 있다. `Member_stopped` 는 선언만 있고 돌지 않는다.

### 5.3 Group `Out` 잭

- **구성원 사건**: 구성원이 낸 `task_submitted`, `task_created`, `turn_closed` 와 구성원이 만든 작업의 판정(`verdict_approved`, `verdict_rejected`)이 `group:<id>.out.*` 에서 들린다. 엔진이 사건을 다시 내지 않고 주소 집합으로 듣는다(`RFC-patchbay-stages-first-class-modules-across-bays.md` §2.2). `out.all` 은 이 사건들과 그룹 고유 사건을 모두 듣는다.
- **그룹 고유 출력**:
  - `out.all_idle`: 구성원의 턴이 끝났을 때 그룹에 쉬는 구성원이 있고 바쁜 구성원이 없으면 `Group_all_idle` 을 낸다(`Roles.all_idle`). 멈춘 구성원은 세지 않는다. 선언을 읽지 못한 Keeper 는 어느 그룹에든 있을 수 있다. 그중 하나가 턴 중이면 신호를 내지 않는다. 물었는데 내지 못한 신호는 미뤄 둔다. 어느 Keeper 의 턴이든 끝날 때마다(`Roles.end_asks`), 그리고 턴을 열지 않은 주기가 끝날 때마다 다시 묻는다. 바쁘던 구성원의 일이 턴 없이 없어질 수도 있기 때문이다. 메모리에만 두어서 서버가 다시 시작하면 없어진다. 그룹을 지워도 없어진다. 그룹 파일이나 권한 기록을 읽지 못하면 묻지 못한다. 선언을 읽지 못한 Keeper 의 턴이 끝날 때는 미룬 신호만 묻는다. 그 Keeper 가 그룹에서 마지막으로 일했고 미룬 신호가 없으면, 아는 구성원의 턴이 다음에 끝날 때 묻는다.

### 5.4 결정론 지도

엔진은 순수 함수다. 패치·사건·명단을 받아 효과를 돌려주고 난수와 시계를 쓰지 않는다. 사건 사이에 기억하는 것이 없다. 결과가 달라지는 것은 입력이 달라서다. 비결정론은 인자로만 들어온다. 명단의 구성원 상태, 조건이 읽는 기록(`eval_gate`), 깨우기 시각이다.

| 지점 | 무엇을 보고 정하나 | 같은 입력이면 같은 결과 | 비고 |
|---|---|---|---|
| 사건 순서 | 엔진은 사건마다 따로 답한다. 앞 사건의 결과를 읽지 않는다. 명단·과제 소유자는 라우팅할 때 읽는다 | 읽은 값이 같으면 같다 | |
| 패치·케이블 순서 | 패치는 id 순, 케이블은 TOML 순 | 같다 | |
| `when` | 봉투만 본다 | 같다 | §7 |
| 케이블 `gate` | 라우팅할 때 읽은 Goal 단계, 그룹 명단, 승인 대기열 | 읽은 값이 같으면 같다 | §3 |
| Gate 유틸리티 | 케이블 `gate` 와 같다. 열리면 같은 패치의 `out.fire` 케이블로 넘긴다 | 읽은 값이 같으면 같다 | §2 |
| Switch 유틸리티 | 봉투만 본다. 분기 필터가 맞는 `out.branch:<name>` 케이블로 모두 넘긴다 | 같다 | §2 |
| `in.dispatch_one` | 적격 구성원의 상태와 사건 id. 쉬는 → 바쁜 → 멈춘 순으로 비어 있지 않은 첫 무리를 이름순으로 세우고 `sha256(event_id) mod 인원` 번째를 고른다 | 같다 | §5.2 |
| `in.route_owner` | 과제 소유자. 적격 구성원이 아니면 `dispatch_one` 으로 간다 | 같다 | §5.2 |
| `in.broadcast` | 모든 적격 구성원 | 같다 | §5.2 |
| `in.quorum:<k>` | 적격 구성원의 상태와 사건 id. 쉬는 → 바쁜 → 멈춘 순으로, 무리마다 이름순 줄을 `sha256(event_id)` 자리에서 돌려 세우고 앞에서 k 명을 고른다. k 명이 안 되면 아무도 고르지 않는다 | 같다 | §5.2 |
| `wake = "now"` | 대상 Keeper 큐에 넣고 바로 깨운다 | 같다 | §7 |
| `wake = "steer"` | `now` 와 같고, 돌고 있는 그 Keeper 의 턴에는 다음 도구 경계에서 그 행을 보인다 | 같다 | §7 |
| `wake = "at_tick"` | 대상 Keeper 큐에 넣고 그 Keeper 의 다음 틱 경계에 깨운다. 틱 길이는 `heartbeat.turn_tick_sec` 다. `off` 면 바로 깨운다 | 같다 | §7 |
| `wake = "carry"` | 대상 Keeper 큐에 넣고 깨우지 않는다. 큐를 읽는 다음 턴이 읽는다 | 같다 | §7 |

- `exclude_actor` 를 적지 않은 케이블은 `false` 다.
- `dispatch_one` 의 선택 규칙은 잭의 규격이다. `members` 는 후보를 좁힐 뿐 규칙을 바꾸지 않는다. 케이블에 다른 규칙을 적는 키는 없다. 다른 규칙이 필요한 경우가 나오면 그때 닫힌 합타입 필드로 더한다.

## 6. 피드백 루프

`builders -> reviewers -> builders` 같은 검수-수정 루프는 그룹 협업의 핵심이다. 동시에 무한 진동을 막겠다고 `max_hops = 5` 같은 숫자 상한을 넣으면 헌법의 `magic_number`(`docs/constitution.xml:373-381`)와 `budget_gate`(`:389-396`)를 정면으로 어긴다.

### 6.1 허용 순환 vs 금지 순환

- **금지 (저장 시 정적 거절, 숫자 상한 없음)**:
  - **유틸리티만으로 닫히는 순환 (`Combinational_utility_cycle`)**: Gate·Switch 는 지연 없이 사건을 넘긴다. 그래서 `utility:a.out.fire -> utility:b.in.trigger` 와 `utility:b.out.fire -> utility:a.in.trigger` 처럼 유틸리티만 지나는 순환은 저장 시 거절한다. 유틸리티 정점은 패치마다 따로라, 두 패치에 같은 id 가 있어도 한 정점이 되지 않는다.
  - **턴 없는 Add-on·패널 심의 순환 (`Turnless_async_cycle`, 단일 패치 + 다중 패치 합 그래프)**: `Mod_addon`·`Mod_panel` 만으로 닫히는 `Trigger` 순환(예: `addon -> addon`, 또는 `P1: addon:r/a.out.x -> addon:r/b.in.refresh` 와 `P2: addon:r/b.out.y -> addon:r/a.in.refresh` 의 합). 유틸리티가 섞인 순환도 Add-on·패널 심의가 하나라도 끼면 이 오류다. `Mod_addon` 은 비동기 경계이지만 턴 경계가 없으므로, 단일 패치는 `Patchbay_signal.validate_graph` 가, 다중 패치는 **`Patchbay_first_class.validate_turnless_cycles`** 가 결정적 **Tarjan SCC** 로 정적 거절한다(`Addon` 정점만 패치 간 공유).
    - **저장 시 규칙 (`Patchbay_toml.save_atomic` · `Mutation.savePatch`)**: `candidate.enabled = true` 로 저장하거나 `enabled = false -> true` 로 켤 때는 `candidate` 와 기존 활성(`enabled = true`) 동료 패치 전체의 합 그래프에 `Patchbay_first_class.validate_turnless_cycles` 를 실행한다. 순환이 검출되면 충돌하는 동료 `patch_id` 목록과 순환 경로를 담은 `validation_failure` 로 원자적으로 거절한다. 반대로 **`candidate.enabled = false` 로 저장·비활성화하거나 `Mutation.deletePatch` 로 삭제할 때는** 간선이 줄어들기만 하므로 합 그래프 순환 검사를 건너뛴다(오프라인 편집으로 생긴 순환을 운영자·Keeper 가 비활성화/삭제로 풀 수 있게 보장).
    - **부팅·디렉터리 스캔 규칙 (`Patchbay_toml.scan_dir` · `Query.patchbay`) 및 엔진 심층 방어 (`Patchbay_engine.step_trigger`)**: `<config_root>/patches/*.toml` 스캔 시 `enabled = true` 패치들의 합 그래프에 `Patchbay_first_class.validate_turnless_cycles` 를 실행해, 순환 SCC 에 속한 모든 `enabled` 패치를 `refusedPatches`(`reason = "invalid_graph"`, `detail` 에 충돌 동료 `patch_id` 와 순환 경로 명시)로 격리하고 무관한 정상 패치만 활성 목록에 남긴다. 추가로 `Patchbay_engine.step_trigger` 도 실행 전 `enabled` 패치 집합에서 `Patchbay_first_class.validate_turnless_cycles` 오류에 포함된 패치를 제외하는 심층 방어(defense-in-depth)를 적용한다.
  - **Stage 2 호스트 디스패치 비합성**: Stage 2 의 `Trigger_addon_act` 호스트 디스패치는 Keeper 의 `tool:masc_lane_act.out.*` 사건을 합성 발행하지 않는다(`Mod_tool` 은 `In` 잭이 없음). 따라서 `tool:masc_lane_act.out.called -> addon:X.in.act:y` 는 자기 순환을 만들지 않는다.
  - **저절로 도는 고리 (`Patchbay_loop`, 켜진 패치 전체)**: 턴 끝, 그룹 유휴, Add-on 동작 완료와 그 출력, `in.refresh` 로 바뀐 Add-on 출력, 패널 심의 종료는 아무도 고르지 않는 사건이다. 이 사건만으로 닫히고 걸음마다 턴·동작·Add-on 다시 읽기·패널 심의를 새로 시작하는 순환은 저장 시 거절한다(예: `keeper:a.out.turn_closed -> keeper:b.in.inbox` 와 `keeper:b.out.turn_closed -> keeper:a.in.inbox`). Gate·Switch 는 일을 시작하지 않고 사건을 넘길 뿐이라, 그 너머의 케이블까지 따라간다. 조건은 상수만으로 닫히지 않는 한 열린 것으로 센다. Goal 단계나 비어 있는 승인 대기열은 Keeper 가 고른 걸음이 아니기 때문이다. 저장한 뒤 그룹 명단이 바뀌어 닫히는 고리는 `Patchbay_engine.step_trigger` 가 고리를 닫는 전달만 내지 않고 통과 기록에 남긴다. 규칙 전문은 `RFC-patchbay-stages-first-class-modules-across-bays.md` §5.2 에 있다.
- **허용**: **Keeper 가 고른 사건을 하나 이상 지나는** `Trigger` 케이블 순환(예: `group:reviewers.out.verdict_approved -> addon:run1/pub.in.act:publish_card` 와 `addon:run1/pub.out.action_completed:publish_card -> group:reviewers.in.broadcast`). 판정은 리뷰어가 고른 사건이라 리뷰어가 멈출 수 있다. 숫자 홉 상한을 두지 않는다.

## 7. TOML 형식, 2단계 권한, GraphQL·UI

### 7.1 케이블 속성

- **케이블 속성** (단일 와이어 위, 간결함 유지):
  - `wake = "now" | "steer" | "at_tick" | "carry"`. 넷 다 대상 Keeper 큐에 행 하나를 넣고 깨우는 때만 다르다. 기본값인 `now` 는 바로 깨운다. `at_tick` 은 대상 Keeper 의 다음 틱 경계에 깨우고 틱이 꺼져 있으면 바로 깨운다. `carry` 는 깨우지 않고 큐를 읽는 다음 턴이 읽는다. stages RFC §7.7
  - `steer` 는 Add-on 의 이름 붙은 출력을 Keeper 한 명의 수신함에 바로 이을 때만 쓴다. `now` 처럼 바로 깨우고, 돌고 있는 턴에는 다음 도구 경계에서 그 행을 보인다. 보였다고 행이 처리된 것은 아니다. [Keeper에게 전달하는 시점](../guides/patchbay-walkthrough.md#keeper에게-전달하는-시점)
  - `when = "..."` (닫힌 `cable_filter`: `any`, `verdict:approved`, `verdict:rejected`, `tool:<name>` [`Tool_called | Tool_succeeded | Tool_failed` 모두 매칭], `goal:<id>`, `has_ref:<kind>`)
  - `exclude_actor = true | false`
  - `members = ["<keeper>", ...]` (선택, `to` 가 그룹일 때만). 이름은 하나 이상, 각각 한 번씩 적는다. 순서는 뜻이 없다. `quorum:<k>` 에는 k 명 이상 적는다. 지금 그룹에 없는 이름은 저장을 막지 않고 건너뛴다. 적힌 이름이 그룹에 하나도 없으면 `Withheld_no_member` 다
  - `gate = "..."` (선택, 닫힌 `gate_condition`). 적지 않으면 조건 없이 늘 열린다. 문법은 §7.2 에 있다.
- **유틸리티 속성**은 `[[utilities]]`에서 `id`와 `kind`에 맞춰 적는다.
  - `kind = "gate"` 는 `gate = "..."` 가 반드시 있고 `branches` 는 둘 수 없다.
  - `kind = "switch"` 는 `branches = ["<name>=<filter>", ...]` 가 반드시 있고 `gate` 는 둘 수 없다. `<filter>` 는 `when` 과 같은 문법이다.
  - 각 흐름의 `preset`은 패치 안의 범위다. `panel_input`과 `panel_output`이 하나씩 있어야 실행한다. 외부 신호는 `panel:<preset>`으로 받으며 내부 배선은 같은 흐름의 `utility:<id>.out.fire`에서 `utility:<id>.in.trigger`로 잇는다. 내부 선에는 필터·조건·예약을 두지 않는다.
  - `model`은 원문·모델 답·수집·비교 중 하나를 입력받아 글을 쓴다. 같은 종류의 모듈을 후속 호출에도 쓴다. `compare`는 수집 하나를 입력받아 출처를 검증할 수 있는 구조화된 비교 결과를 낸다. 두 종류 모두 `instructions`가 필요하다. `order`를 생략하면 작업 공간의 기본 순서를 쓴다. `timeout_s`는 호출마다 정한다. `web_tools`와 `max_output_tokens`는 Agent_core로 직접 호출할 때만 쓴다.
  - `collect`는 직접 연결한 호출과 비교가 모두 끝나면 성공한 답을 케이블 순서로 묶는다. `min_answered`는 필요한 성공 응답 수를 나타내는 양의 정수이며 필수다. 추가로 연결한 원문은 집계에서 제외한다. 부족하면 이 결과에 의존하는 호출을 건너뛴다. 다른 수집에는 그 호출의 ID만 누락으로 전달한다.
  - 출력에는 모델 답·수집·비교 중 하나를 잇는다. 활성화할 때 중복·순환·허용하지 않는 연결, 필수 입력 누락과 충족할 수 없는 수집 조건을 거절한다. 출력에 이르는 호출만 실행하며 하나의 입력 사건에서 공통 선행 호출은 한 번만 실행한다. 준비된 독립 호출은 함께 실행할 수 있다. 실행 중 바뀐 설정은 다음 입력부터 적용한다.
  - 성공과 실행 중 실패 모두 실제 호출의 ID·순서·비용을 기록한다. 출력은 해당 실행의 성공 ID, 수집한 ID 목록, 실패한 호출 ID 또는 수집 부족을 가리킨다. 다른 흐름·Keeper·웹훅에는 선택한 답 또는 공개 실패 사유만 보낸다. [모델 흐름 배선하기](../guides/patchbay-walkthrough.md#모델-흐름-배선하기)에 실제 예제와 출처가 있다.

### 7.2 `<config_root>/patches/<id>.toml` 표준 형식

```toml
# <config_root>/patches/build-review-loop.toml
[patch]
name = "빌드-리뷰-에스컬레이션 루프"
description = "빌더가 제출하면 리뷰어 한 명에게 전달, 거절 시 작성자 복귀"
enabled = true
operator_authority = true

[[cables]]
id = "submit-to-review"
from = "group:builders.out.task_submitted"
to = "group:reviewers.in.dispatch_one"
wake = "now"
when = "has_ref:task"
exclude_actor = true

[[cables]]
id = "reject-to-owner"
from = "group:reviewers.out.verdict_rejected"
to = "group:builders.in.route_owner"
wake = "now"
when = "verdict:rejected"
exclude_actor = true

[[cables]]
id = "transition-refresh-plugin"
from = "tool:masc_transition.out.succeeded"
to = "addon:run1/wkbl.in.refresh"
wake = "now"
when = "tool:masc_transition"
exclude_actor = false

[[cables]]
id = "approved-publish-card"
from = "group:reviewers.out.verdict_approved"
to = "addon:run1/pub.in.act:publish_card"
wake = "now"
when = "verdict:approved"
exclude_actor = false

[[cables]]
id = "publish-done-to-reviewers"
from = "addon:run1/pub.out.action_completed:publish_card"
to = "group:reviewers.in.dispatch_one"
wake = "at_tick"
when = "any"
exclude_actor = false

[[cables]]
id = "lane-act-failed-to-architects"
from = "tool:masc_lane_act.out.failed"
to = "group:architects.in.dispatch_one"
wake = "now"
when = "tool:masc_lane_act"
exclude_actor = false
```

유틸리티와 케이블 `gate` 를 쓰는 패치는 이렇게 쓴다.

```toml
# <config_root>/patches/verdict-release.toml
[patch]
name = "판정에 따라 배포·수정으로 가르기"
enabled = true

[[utilities]]
id = "verdict-mux"
kind = "switch"
branches = ["ok=verdict:approved", "fix=verdict:rejected"]

[[utilities]]
id = "deploy-vca"
kind = "gate"
gate = "group_has_idle:sre-release"

[[cables]]
id = "verdict-to-mux"
from = "domain:verifier.out.all"
to = "utility:verdict-mux.in.trigger"

[[cables]]
id = "mux-ok-vca"
from = "utility:verdict-mux.out.branch:ok"
to = "utility:deploy-vca.in.trigger"

[[cables]]
id = "vca-to-sre"
from = "utility:deploy-vca.out.fire"
to = "group:sre-release.in.dispatch_one"

[[cables]]
id = "mux-fix-builders"
from = "utility:verdict-mux.out.branch:fix"
to = "group:builders.in.route_owner"
gate = "not(goal_phase:release=paused)"

[[cables]]
id = "approved-to-qc"
from = "group:builders.out.verdict_approved"
to = "group:master-qc.in.quorum:2"
```

- 잭 주소 문법은 정확히 1:1 로 닫힌 타입 `out_jack` / `in_jack` 에 대응한다.
  - `group:<id>.out.<port>`, `group:<id>.in.dispatch_one | route_owner | broadcast | quorum:<k>` (`<k>` 는 1 이상의 정수)
  - `keeper:<name>.out.<port>`, `keeper:<name>.in.inbox`
  - `schedule:<id>.out.tick | out.all` (출력 전용)
  - `utility:<id>.in.trigger`, `utility:<id>.out.fire`(Gate·모델 흐름 모듈), `utility:<id>.out.branch:<name>`(Switch 가 선언한 분기)
  - `addon:<run_id>/<installation_id>.out.<output_id> | out.action_completed:<action_id> | out.all` (`all` 은 `Out_all` 예약어, `action_completed:` 는 `Out_addon_action_completed` 예약 접두사; Add-on 출력 이름 `all` 및 빈 `<output_id>`/`<action_id>` 금지)
  - `addon:<run_id>/<installation_id>.in.refresh | in.act:<action_id>` (빈 `<action_id>` 금지)
  - `tool:<tool_name>.out.called | out.succeeded | out.failed | out.all` (출력 전용, `in.*` 금지; 빈 `<tool_name>` 금지)
  - `domain:tasks|goals|verifier|board.out.<port>` (출력 전용, `in.*` 금지)
- `gate` 문자열 문법은 `gate_condition` 생성자와 하나씩 맞는다(`Patchbay_toml.parse_gate`).
  - `true`, `false` → `Gate_const`
  - `goal_phase:<goal_id>=<phase>` → `Gate_goal_phase_is`. `<phase>` 는 `executing | verifying | awaiting_confirmation | completed | dropped | paused | blocked` 다. `<goal_id>` 에는 `,` `(` `)` 를 쓸 수 없다.
  - `group_has_idle:<group_id>` → `Gate_group_has_idle`
  - `approval_clear` → `Gate_approval_clear`
  - `all(<g1>, <g2>, ...)` → `Gate_all`. 빈 `all()` 은 거절한다.
  - `not(<g>)` → `Gate_not`
  - 모르는 낱말은 거절한다.
- 모든 파일 쓰기는 서버만 수행하며(`RFC-0482`), Stage 1 은 `Fs_compat.save_file_atomic`(`lib/fs_compat/fs_compat.mli:602`)으로 원자 교체하고 Stage 2 운영 저장소는 기존 `lib/lane_addon/` 과 동일하게 strict 부모 디렉터리 fsync(`Fs_compat.save_file_atomic_strict`)를 사용한다.

### 7.3 2단계 권한 (`RFC-lane-declaration-operator-authority` 대칭)

| 호출자 | 일반 `Trigger` / `Group` / `Utility` / `in.refresh` 패치 생성·수정·삭제 | `in.act:<action_id>`·`in.deliberate` 포함 패치 저장 | `operator_authority = true` 지정 / 기존 보호 패치 수정·삭제 |
|---|---|---|---|
| `Keeper of string` | 허용 (`enabled`, `in.act` 없는 `[[cables]]`) | 거절 (`Operator_authority_required`) | 거절 (`Operator_authority_required` / `Protected_patch_immutable_by_keeper`) |
| `Operator` (`CanAdmin`) | 허용 | 허용 (**단 `operator_authority = true` 필수**, 미지정 시 `Invalid_schema` 로 거절) | 허용 |

- **우회 방지 (Option (a))**: `In_addon_act` (`in.act:<action_id>`) 케이블을 선언한 파일에 `operator_authority = false` 를 두면 `Patchbay_toml.parse_toml` (`Invalid_schema`), `Patchbay_toml.authorize_write`, GraphQL `Mutation.savePatch` 모두에서 거절하고 UI `isLocked` / `canConnectJacks` 도 잠근다. 또한 `is_protected` (`operator_authority = true || has_operator_authority_cable`) 가 참인 기존 패치에 대해 `authorize_write` / `authorize_delete` 는 `Keeper` 의 비활성화(`enabled = false`)·덮어쓰기·삭제를 모두 `Protected_patch_immutable_by_keeper` 로 차단한다.

### 7.4 GraphQL 계약과 Signal-Flow Eurorack 패치베이 UI (Zero-Bloat Task/Goal 원칙)

- **GraphQL 전용 API**: `RFC-a-client-asks-by-name-and-the-shape-is-written-once.md` 에 따라 새 API 는 REST 가 아니라 GraphQL 로만 노출한다(`RFC-keeper-group` D6 의 `/api/v1/groups` REST 경로를 대체; 기존 `schema.graphql:279-286,306` 의 `Query.keeperGroups` 를 파일 기반 그룹 모델로 확장).
  - `Query.patchbay`: `Patchbay_toml.scan_dir` 를 통해 등록된 `groups`, 활성 `patches`, 거부/미해소 오류(`refusedGroups`, `refusedPatches` — 오프라인 다중 패치 턴 없는 순환에 연루된 `enabled` 패치 격리 `reason = "invalid_graph"` 및 충돌 동료 `patch_id` 포함, `unresolvedKeepers`), 등록된 MCP 도구 포트(`availableTools`), 읽기 권한(`Lane_addon_binding_visibility.filter_visible_declarations`)으로 걸러진 Lane Plugin 입출력·선언 액션 포트(`availableAddons`), 켜진 패치와 그룹이 이름을 댄 Goal 의 id(`goalThroughput`)를 한 번에 반환한다.
  - `Mutation.savePatch(id, toml)` / `Mutation.deletePatch(id)`: 닫힌 결과 union(성공 / 유효성 오류 / 권한 거절 / 미존재)을 반환하며 2단계 권한 검사 + 단일 패치 `validate_graph` + (`enabled = true` 저장 및 `false -> true` 전환 시) 활성 동료 패치 전체와의 합 그래프 `Patchbay_first_class.validate_turnless_cycles` 통과 시 `<config_root>/patches/<id>.toml` 을 원자 저장한다. `enabled = false` 저장 및 `deletePatch` 는 간선만 줄이므로 합 그래프 순환 검사를 건너뛴다.
  - `Mutation.saveKeeperGroup(...)` / `Mutation.deleteKeeperGroup(id)`: `CanAdmin` 전용이며, 참조 중인 Keeper 가 남아 있으면 `GroupHasMembers` 로 삭제를 거절한다.
- **Signal-Flow Eurorack 패치베이 UI (`dashboard/src/workspaces/lanes/workflows-tab.ts` 및 패치베이 랙 뷰)**:
  - **3열 Eurorack 섀시 배치**: `Sources`(`Domain`, `Tools`, `Lane Plugins` `Out`) -> `논리 제어`(`Gate`, `Switch`) -> `Voices & Actuators`(`Groups` 폴리포닉 4종 `In` + 구성원 idle/busy 마이크로 LED + 피드백 `Out`, `Keepers` `in.inbox`, `Lane Plugins` `in.refresh`/`in.act:<action_id>`). 기존 대시보드 CSS 디자인 토큰을 사용해 **다크·라이트 테마** 모두에서 선명한 대비를 유지한다.
  - **후속 N-Bay 신호 단(Stage Bay) 확장**: 직렬 체인(`-a-b-c-d-e-`)과 다이아몬드 팬아웃·수직 스파인·팬인(`가 -- {a|b|c|d} -- 나`)을 개별 1급 모듈 카드로 배치하는 4단계 레이아웃 대수와 선택적 `[[bays]]` TOML 핀 문법은 `RFC-patchbay-stages-first-class-modules-across-bays.md` §4–§5 를 따른다.
  - **SVG Catenary Bezier 패치 케이블과 전기/오디오 신호 흐름** (`prefers-reduced-motion` 존중):
    - DOM 실측 잭 좌표 사이에 스팬 비례 처짐(slack/sag)을 갖는 SVG catenary Bezier 케이블, 양단 플러그 칼라, 호버/선택 시 장력 리프트(tension lift)와 비선택 케이블 디밍, 클릭-투-패치(arming 시 호환 `In` 잭 점등 + 비호환 잭 디밍 + 고스트 러버밴드 와이어)를 렌더링한다.
    - **`Trigger` 케이블**: 활성 리비전 전파 또는 `Out` 잭 `PULSE` 테스트 발화 시 `Out -> In` 으로 이동하는 **발광 전압 펄스(traveling voltage pulse) + 양단 잭 링 플래시**.
  - **최소 텍스트 하드웨어 페이스플레이트 원칙 (Zero-Bloat UI)**:
    - 장황한 설명 문단, 중복 도움말 문구, 과도한 온보딩·경고 배너를 제거한다.
    - 모듈·잭·인라인 케이블 편집 스트립에는 간결한 하드웨어 페이스플레이트 라벨(`OUT`, `IN`, `TAP`, `NOW`, `TICK`, `CARRY`, `IDLE`, `PULSE`, `LOCK`)만 사용하고, 상세 맥락과 접근성 텍스트는 네이티브 `title` / `aria-label` 툴팁으로 제공한다.
    - 케이블이 0개여도 안내문 벽 대신 즉시 꽂을 수 있는 7종 모듈 페이스플레이트를 그대로 표시하며, 비-관리자의 보호 패치(`operator_authority = true`)는 `LOCK` 배지 기반 읽기 전용으로 조용히 노출한다.
  - **상단 Goal/Task 효율 스트립 (Task/Goal Throughput Principle)**:
    - 모든 패치는 시각적 장식이 아니라 **활성 Goal 완수와 idle Keeper 보이스 활용**에 엄격히 종속된다.
    - 랙 최상단에 컴팩트한 **Goal/Task 효율 스트립**을 고정해 Goal 필터 칩과 수치 계기판(`GOALS`, `CABLES`, `IDLE/BUSY`, 패치 선택·토글·저장)을 배치하고, 모든 배선을 활성 Goal 진행률·idle 보이스 배분과 직접 연결한다.

### 7.5 `lane-subscriptions.toml` 흡수 및 삭제

- Stage 6 에서 `lib/lane_addon/lane_addon_subscription.{ml,mli}`, `lib/lane_registry/lane_subscription_wake.{ml,mli}`, `<config_root>/lane-subscriptions.toml`, `dashboard/src/workspaces/runtime/addon-subscriptions.ts` 를 삭제한다.
- 삭제 전, 기존 구독이 제공하던 **깨우기 배선**은 패치베이 케이블(`addon:<run>/<inst>.out.<output> -> keeper:<name>.in.inbox`)로 대체하고, **영속 per-Keeper `Read`/`Acknowledge` 커서 영수증**(`masc_lane_updates`, `lane_addon_subscription.mli:6-12,26`)과 프롬프트 계층(`Keeper_context_layers.Lane_updates`, `lib/keeper/keeper_unified_prompt.ml:1918`)은 패치베이 `Payload_ref` 전달 영수증으로 이관한다.
- 미출시 제품이므로 이중 경로·마이그레이션 레이어·deprecated 표기를 남기지 않는다(`docs/constitution.xml:417-424` `legacy_residue`).

## 8. 단계와 확인 (Stages 1–6 Native Stacks)

| 단계 | 범위 (Native Stack) | 추가 | 삭제 / 대체 | 확인 방법 |
|---|---|---|---|---|
| **Stage 1** | 순수 코어 라이브러리 (`masc.patchbay`, 5종 모듈 우주) | `lib/patchbay/` (`Keeper_group_config`, `Patchbay_signal` [`Mod_tool`, `Out_tool_called/succeeded/failed`, `Out_addon_action_completed`, `In_addon_refresh`, `In_addon_act`, `Tool_succeeded/failed`, `Addon_action_completed`, `Turnless_async_cycle`, `Conflicting_tool_filter`, Tarjan SCC `Patchbay_first_class.validate_turnless_cycles` 포함], `Patchbay_toml` [`has_operator_authority_cable`, `scan_dir` 포함], `Patchbay_engine` [`act_authority = Operator_declared`, `Trigger_addon_refresh`, `Trigger_addon_act` + 결정적 `request_id` + `step_trigger` 합 그래프 심층 방어 포함]), `test/test_patchbay_core.ml` | 없음 (기존 OCaml 모듈 수정 0건) | `test_patchbay_core` 단위/종단 시험: slug·strict TOML 왕복(`tool:`, `addon:...in.refresh`/`in.act:`/`out.action_completed:` 포함), `Mod_tool` 출력 전용 거절, `Conflicting_tool_filter` (`tool:<a>` + `when = "tool:<b>"` 불일치 거절), 정적 순환 검증(턴 없는 `addon -> addon` `Turnless_async_cycle` 거절 vs `addon -> group -> addon` 허용, 다중 패치 합 그래프 `Patchbay_first_class.validate_turnless_cycles` 의 `P1: a -> b` + `P2: b -> a` 및 3-패치 순환 거절 vs `group` 경유 허용), `save_atomic` 의 `enabled = true` 저장/`false -> true` 전환 시 충돌 동료 `patch_id` 명시 거절 및 `enabled = false` 우회, `scan_dir` 부팅 격리(무관 패치 활성 유지), `step_trigger` 순환 패치 심층 방어 제외, 2단계 권한(`parse_toml` 의 `in.act` 미선언 `operator_authority = false` 거절, `authorize_write` / `save_atomic` 의 `Keeper` `in.act` 저장·수정·삭제 거절), `Trigger_addon_act` 메타데이터(`authority = Operator_declared`)·결정적 `request_id` 왕복, `Filter_tool_name` 3종 tool fact 매칭, 3종 폴리포닉 Group In 잭 |
| **Stage 2** | 런타임 영속 저장 + `Tap Out` / Add-on 실행 배선 | `<config_root>/groups/`, `<config_root>/patches/` 부팅 로더, `(request_id, target_incarnation)` 디스패치 영수증 영속화, `Keeper_event_queue` 패치베이 `stimulus_payload` 및 `Masc_domain.task_status`/`Goal_phase.t`/`Board_post_published` 연결, `Workspace_hooks` / `Keeper_reaction_ledger` / MCP 도구(`Tool_called/succeeded/failed`) / Add-on 출력 커밋·액션 완료(`Addon_action_completed`) -> `step_trigger` 연결, `Trigger_addon_refresh` / `Trigger_addon_act` 의 `Operator_configuration` 권한 `masc_lane_act` 디스패치(표준 JSON `action` 본문 `action_schema` 검증, live attached 워커 0개/2개 이상 시 영수증 미저장 fail-closed, 기존 `request_id` 에 새 incarnation 치환 금지, `tool:masc_lane_act.out.*` 합성 발행 안 함) | 정적 단일콜백 `Atomic.t` 팬아웃 한계 및 Stage 1 임시 문자열 상태 필드 해소 | 통합 시험: `builders` 제출 -> `reviewers` idle 1명만 wake -> 거절 -> 작성자 sticky wake; `tool:masc_transition.out.succeeded` -> `addon.in.refresh` 및 `verdict_approved` -> `addon.in.act:<action>` -> `out.action_completed:<action>` 왕복; `request_id` 영수증 재시작 멱등성 및 0/≥2 워커·unknown outcome 시 fail-closed/incarnation 비치환 |
| **Stage 3** | MCP 도구 | Keeper/Operator 용 `masc_patch_*` MCP 도구(2단계 권한 적용) | 없음 | 권한 시험: Keeper 의 보호 패치 비활성화/삭제 거절 |
| **Stage 4** | GraphQL `Query.patchbay` / `Mutation.savePatch` / `deletePatch` + Group CRUD | `Query.keeperGroups` 파일 기반 확장 + `Query.patchbay`(`availableTools`, 읽기 권한 필터링된 `availableAddons`, `scan_dir` 격리 `refusedPatches`, `goalThroughput` 포함) / 닫힌 union `Mutation` 리졸버(`savePatch`, `deletePatch`, `saveKeeperGroup`, `deleteKeeperGroup`), `Keeper` 프롬프트 `Group_instructions` 블록(`RFC-keeper-group` D4~D5 포함) | `keeper.group` 임시 문자열 태그 경로 정리 | `test_graphql_api` 스키마·권한(`Mutation.savePatch` 의 `Keeper` `in.act` 거절, `availableAddons` 가시성 필터)·다중 패치 순환(`P1: a -> b`, `P2: b -> a` `savePatch` 거절/`enabled = false` 저장/`false -> true` 전환 거절/`refusedPatches` 오프라인 격리)·에러 코드·GET mutation 거부 시험, 프롬프트 digest 시험 |
| **Stage 5** | 대시보드 `Lanes` Signal-Flow Eurorack 패치베이 UI + TUI 관측 뷰 | Relay fragment 기반 5종 모듈 랙, SVG catenary Bezier 케이블(`Trigger` 전압 펄스/`PULSE`), 최소 텍스트 하드웨어 페이스플레이트 라벨, 상단 Goal/Task 효율 스트립, Group 관리 UI | `lib/masc_tui/` 에 남은 `"Other"` / `"ungrouped"` 임시 그룹 표시 제거(대시보드 `'General'` 은 `dashboard/src/lib/keeper-group.ts:8-11` 에서 이미 제거됨) 및 `Lanes` 중복 설명 텍스트 정리 | `relay:check`, `typecheck`, `check:unreached`, `lint`, `build`, `vitest`, Playwright 다크/라이트 시각 검증 및 케이블 연결 E2E |
| **Stage 6** | 레거시 구독 삭제 | 패치베이 `Payload_ref` `Read`/`Acknowledge` 영수증 + 프롬프트 계층 | `lane-subscriptions.toml`, `lib/lane_addon/lane_addon_subscription.{ml,mli}`, `lib/lane_registry/lane_subscription_wake.{ml,mli}`, `dashboard/src/workspaces/runtime/addon-subscriptions.ts` 전면 제거 | `rg "lane-subscriptions\|Lane_addon_subscription"` 0건 + 전체 CI 통과 |
