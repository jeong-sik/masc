---
rfc: "a-patch-cable-connects-named-jacks-across-modules"
title: "패치 케이블이 모듈의 이름 있는 잭을 잇고 그룹 사이를 깨운다"
status: Draft
created: 2026-12-07
updated: 2026-12-09
author: jeong-sik
related: ["keeper-group-is-a-config-file-that-names-its-goals", "lane-patch-feedback", "keeper-reaction-and-queue", "lane-declaration-operator-authority", "a-client-asks-by-name-and-the-shape-is-written-once", "0482", "patchbay-stages-first-class-modules-across-bays"]
---

# RFC a-patch-cable-connects-named-jacks-across-modules: 패치 케이블이 모듈의 이름 있는 잭을 잇고 그룹 사이를 깨운다

- 상태: **초안.** 2026-12-07 설계 인터뷰(`/grill-me`)에서 8개 핵심 결정과 6단계 롤아웃 순서를 운영자와 확정했고(#57807), 같은 날 후속 개정으로 **6종 모듈 우주(`Tool` 1급 `Tap Out` + 양방향 `Addon` 잭)** 와 **Signal-Flow Eurorack 패치베이 UI(Zero-Bloat Task/Goal 원칙)** 를 반영했다.
- **2026-12-08 개정**: §6.2 Sample & Hold 를 깨울 때 한 번 보는 검사로 바꾸고 턴 끝 검사를 지운다. ref 가 없는 봉투는 사건 id 가 아니라 진척으로 견준다. 구성원 사건은 다시 내지 않고 주소 집합으로 그룹 잭에서 들린다(§5.3). 생산자가 없는 Artifacts 모듈과 `artifact_published` 포트를 지운다. 자세한 결정은 [RFC-patchbay-stages-first-class-modules-across-bays.md](RFC-patchbay-stages-first-class-modules-across-bays.md) §7 에 있다.
- **2026-12-09 개정**: §6.2-2 의 carry 규칙을 턴 있는 대상으로 좁힌다. 앞 깨우기 표시를 저장 칸마다 두고, 지우는 때를 정한다. 저장 칸은 `(patch_id, cable_id, subject_key, actor)` 다. 진척이 없으면 케이블과 보낸 쪽마다 한 번 전한 뒤 멈춘다(사용자 결정, §6.2-1). §6.2-5 의 Join 예시를 실제로 만나는 모양으로 고친다. §6.2 의 깨움 판정은 Rocq 로 증명했다. 판정표와 증명한 것은 [RFC-patchbay-stages-first-class-modules-across-bays.md](RFC-patchbay-stages-first-class-modules-across-bays.md) §7.14 에 있다.
- **2026-12-09 개정(깨움 길)**: 깨우기를 예약(schedule)과 carry 영수증으로 나누지 않는다. 모든 케이블은 Keeper 큐 하나로 가고 깨우는 때만 고른다(§5.4, §7.1). 길을 고른 근거와 지우는 것은 [RFC-patchbay-stages-first-class-modules-across-bays.md](RFC-patchbay-stages-first-class-modules-across-bays.md) §7.7 에 있다.
- 코드 좌표는 최초 초안 `origin/main` `0383298e759` 에서 읽었으며, 후속 개정 좌표(`config/tools/masc_lane_act.toml`, `schema.graphql`)는 `origin/main` `9c9361e79c6` 에서 확인했다.
- 이 RFC 는 `RFC-keeper-group-is-a-config-file-that-names-its-goals.md` 의 D1~D5(단일 그룹 소속, `<config_root>/groups/<id>.toml`, Goal 무소유, 프롬프트 블록)와 D6 의 권한·삭제 가드(`CanAdmin`, 구성원 존재 시 409 거절)를 유지하면서, D6 의 API 전송 경로를 GraphQL 로 정렬하고 D7 의 「실행 순서·대기 없음」 및 §7 의 「그룹 사이의 메시지 경로」를 **모듈러 패치베이의 Group In/Out 잭과 폴리포닉 분배 계약**으로 개정한다. (Stage 1 에서는 기존 모듈과 충돌을 피하기 위해 `lib/types/keeper_group.ml(i)` 대신 독립 라이브러리 `lib/patchbay/keeper_group_config.ml(i)` 로 시작한다.)

## 0. 요약

- **정의(2026-12-09 운영자 결정)**: 패치베이는 작업(Task), 목표(Goal), 추가 상태(Additional State) 각각에 훅(Hook)을 연결하는 기능이다. 상태가 바뀌면 연결한 훅이 실행된다. 아래의 모듈·잭·케이블은 이 기능을 파일과 화면으로 나타낸 방식이다. 이 가운데 지금 신호를 만드는 곳(`Patchbay_producer.t`)이 있는 것은 작업(제출·찾아감·시작·완료·취소), 작업 판정(승인·반려), 도구 실행 성공·실패, 턴 종료, Add-on 출력·완료, 그룹 유휴다. 목표의 잭(여덟)과 도구 호출·산출물 게시·정기 일정·보드·커넥터·Fusion·지급 기록은 꽂을 수 있지만 아직 울리지 않는다.
- 지금 MASC 의 훅(hook)·구독·그룹은 **흩어진 정적 배선**이다. 네 층(부팅 시 고정되는 `Atomic.t` Workspace 콜백, 관찰 전용 Agent Core 훅, Add-on 도구 스키마 검사 훅, Keeper 내부 하드코딩 도구 훅)이 따로 놀고, Add-on 간 배선(`Lane_addon_runtime.depends_on`)은 단일 `run_id` 안에 갇혀 있으며, `lane-subscriptions.toml` 은 Add-on 출력과 단일 named `keeper_name` 을 `wake : bool` 로만 잇는다. 그룹은 아직 이름표일 뿐 입력·출력 잭이 없다.
- 이 RFC 는 모듈러 신스(Eurorack)의 패치베이 모델을 MASC 의 도메인 계약과 헌법(`docs/constitution.xml`)에 맞춰 통합한다.
  1. **6종 통합 모듈 우주(6-Module Universe)**: `Keeper`, `Group`, `Addon`(Lane Plugin), `Tool`(MCP 도구), `Domain(Tasks/Goals/Verifier/Board)`, `Utility(Join/Gate/Switch)` 여섯 종류가 모두 이름 있는 잭을 가진 1급 모듈이다. `Tool`(`tool:<tool_name>`)은 권한 경계를 명시적으로 유지하기 위해 출력 전용 `Tap Out` 잭(`out.called`, `out.succeeded`, `out.failed`, `out.all`)만 노출하며, `Addon`(`addon:<run_id>/<installation_id>`)은 `Out`(`out.<output_id>`, `out.action_completed:<action_id>`, `out.all`)과 `In`(`in.refresh`, `in.act:<action_id>`)을 모두 갖는 양방향 비동기 모듈이다. Keeper 로 들어가는 자극은 별도 큐를 만들지 않고 기존 `Keeper_event_queue` 와 `Keeper_reaction_ledger` 위에 실린다.
  2. **3종 닫힌 신호 규격**: `Trigger`(펄스 사건), `Gate`(지속 불리언 조건), `Payload_ref`(원문 산문이 아닌 불변 ID + `revision_digest` 포인터). 모든 `Trigger Out` 은 모든 `Trigger In` 에 꽂을 수 있으며, 저장·부팅 시점에 필수 `payload_ref_kind` 호환성과 0-delay 조합 루프를 정적 검사한다.
  3. **중간 Hooks 의 이분화 (`Tap Out` vs `Insert / Send-Return`)**: MCP 도구 사건(`tool:<tool_name>.out.called | succeeded | failed | all`)과 Add-on 액션 완료(`out.action_completed:<action_id>`)를 포함한 비동기 1:N 팬아웃(`Tap Out`)과 턴 중간 동기 개입(`Insert`: `Before_turn`, `Before_tool`, `After_tool`, `Before_transition`)을 분리한다. 동기 `Insert` 는 **결정적 `Gate` 규칙과 유계 Add-on MCP 워커만** 허용하고, 다른 LLM Keeper 턴을 기다리며 파이버를 멈추는 배선은 금지한다.
  4. **Group 1급 모듈과 폴리포닉 4종 In 잭**: 한 Keeper 는 최대 한 그룹에 속한다(`keeper.group` -> `<config_root>/groups/<id>.toml`). 여러 그룹에 걸치는 흐름은 Y-분배 케이블로 짠다. 그룹 입력은 `in.dispatch_one`(영속 Group Work-stealing Inbox + `exclude_actor` 자기리뷰 방지), `in.route_owner`, `in.broadcast`, `in.quorum:<k>` 네 가지다.
  5. **피드백 루프와 Sample & Hold 리비전 전진 법칙**: `Mod_keeper` 또는 `Mod_group` 턴 경계를 하나 이상 지나는 `Trigger` 케이블의 순환(`A -> B -> A`)은 **숫자 홉 상한 없이 허용**한다(`docs/constitution.xml:373-396` `magic_number` / `budget_gate` 준수). 반면 턴 보유 주체 없이 `Mod_utility`·`Mod_addon` 만으로 닫히는 순환은 `validate_graph` 가 저장 시 정적으로 거절한다(`Combinational_utility_cycle` / `Turnless_async_cycle`). 케이블이 Keeper·그룹을 깨울 때 출발 쪽 내용이나 깨울 대상의 진척이 바뀌었을 때만 전한다. 둘 다 그대로면 막고 대상에서 `out.stalled` (`out.all` 제외)를 낸다(§6.2).
  6. **내장 유틸 모듈 + 2단계 권한 TOML**: 짧은 속성(`wake`, `when`, `exclude_actor`)은 `[[cables]]` 에 두고, 상태가 있는 다중 배선(`Join`, `Gate`, `Switch`)은 `[[utilities]]` 모듈로 올려 관측 가능한 진행률(`Join [k/n]`)을 제공한다. 패치 파일 `<config_root>/patches/<id>.toml` 은 서버만 쓴다(`RFC-0482`). Keeper 는 일반 Trigger/Group/Utility 패치를 동적으로 저장할 수 있고, `in.act:<action_id>` (`In_addon_act`) 케이블, `operator_authority = true` 패치의 작성·변경·삭제는 Operator(`CanAdmin`)만 가능하다. `[[inserts]]` 배선은 Stage 3 실행기 전까지 Operator 도 저장하지 못한다(§7.3, #58026).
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

- Add-on 랙 모델(`dashboard/src/workspaces/runtime/addon-rack.ts:1-8,22,43`)은 `run_id` 하나 안에서만 `lane_output` 입력을 연결한다(`Lane_addon_runtime.depends_on`). Add-on 간 배선도 비순환 관측 갱신에 한정된다.
- Keeper 구독(`lib/lane_addon/lane_addon_subscription.mli:13-19`, 저장 파일 `<config_root>/lane-subscriptions.toml` — `lib/lane_addon/lane_addon_subscription.ml:86`)은 `(keeper_name, run_id, installation_id, output_id, wake : bool)` 5-튜플이다.
  - `wake` 가 `bool` 뿐이라 `Now` / `At_tick` / `Carry` 깨우기 정책을 표현하지 못한다.
  - 대상이 항상 **특정 Keeper 1명**(`keeper_name`)이라 그룹 풀 분배나 idle 워커 work-stealing 이 불가능하다.
  - 생산자가 항상 Add-on `output_id` 라 Task 제출, 검증 거절, Goal 단계 전이, Keeper 턴 종료, MCP 도구 호출/성공/실패(`masc_transition`, `masc_lane_act` 등) 같은 사건을 같은 패치 문법으로 꽂을 수 없다.
  - 반대로 다른 사건이 Lane Plugin 의 관측 갱신(`refresh`)이나 선언된 `masc_lane_act` 액션을 직접 트리거하는 양방향 배선도 없다.

### 1.3 무분별한 깨우기 비용과 그룹 간 트리거 부재

- `RFC-keeper-reaction-and-queue.md:14,19-20,67` 의 운영 실측(2026-11-21 11:00~24:00 KST, 13시간)에서 Keeper 17개가 **3,419번의 턴**을 열었고 Claude Code 문맥 토큰 **20.7억**을 소비했다(예약 43%, Board 31%, Keeper 채팅 15%, 주기 9%).
- Board 브로드캐스트나 주기 폴링에 의존해 「빌더가 끝내면 리뷰어 중 한 명만 깨고, 거절되면 작성자에게만 되돌린다」 같은 그룹 간 협업을 흉내 내면 관련 없는 Keeper 까지 깨어나거나(토큰 낭비), 다음 주기까지 방치된다(지연 증가).
- 한편 `RFC-keeper-group-is-a-config-file-that-names-its-goals.md` 는 그룹을 `.masc/config/groups/<id>.toml` 로 올리는 D1~D6 을 정했지만 개정 전 D7(`:154-158`)과 §7(`:188-192`)에서 실행 순서·대기와 그룹 간 메시지 경로를 범위 밖으로 두었다(개정 후 D7 `:154-160`). 그 결과 그룹을 1급 모듈로 꽂아 쓰는 표준 경로가 비어 있다.

## 2. 6종 모듈 우주 (6-Module Universe)

패치베이에 올라가는 모든 대상은 닫힌 합타입 `module_addr` 로 식별된다(`docs/constitution.xml:195-199` `closed_sum_over_string`).

| 모듈 종류 | 주소 형식 | 대표 `Out` 잭 | 대표 `In` 잭 |
|---|---|---|---|
| `Keeper` | `keeper:<name>` | `out.turn_closed`, `out.task_submitted`, `out.verdict_approved`, `out.verdict_rejected`, `out.stalled`, `out.all` | `in.inbox` |
| `Group` | `group:<id>` | 구성원 사건(`out.task_submitted`, `out.verdict_approved`, `out.verdict_rejected`, `out.turn_closed`, `out.all`) + 그룹 자체 사건(`out.all_idle`, `out.stalled`) | `in.dispatch_one`, `in.route_owner`, `in.broadcast`, `in.quorum:<k>` |
| `Addon` (Lane Plugin) | `addon:<run_id>/<installation_id>` | `out.<output_id>`, `out.action_completed:<action_id>`, `out.all` (`all` 은 와일드카드 예약 포트, `action_completed:` 는 예약 접두사) | `in.refresh`, `in.act:<action_id>` |
| `Tool` (MCP 도구) | `tool:<tool_name>` | `out.called`, `out.succeeded`, `out.failed`, `out.all` (예: `tool:masc_transition.out.succeeded`, `tool:masc_lane_act.out.failed`) | 없음 (**출력 전용**; 동기 개입은 `[[inserts]]` 사용) |
| `Domain` | `domain:tasks \| goals \| verifier \| board` | `out.task_submitted`, `out.verdict_approved`, `out.verdict_rejected`, `out.all` | 없음 (도메인 상태 변경은 기존 소유 경로와 권한으로만 수행) |
| `Utility` | `utility:<id>` | `out.fire`, `out.branch:<name>` | `in.slot:<name>`, `in.trigger` |

- **후속 10-생성자 1급 모듈 확장**: 개별 `goal:<goal_id>`, `board:<sub_board>`, `fusion:<profile_id>`, `domain:tasks` 세부 전이 포트 및 개별 페이스플레이트(Un-Bucketing) 법칙은 [RFC-patchbay-stages-first-class-modules-across-bays.md](RFC-patchbay-stages-first-class-modules-across-bays.md) §2–§3 에서 정의한다.

### `Tool` (`tool:<tool_name>`) 의 출력 전용 원칙

- `tool:<tool_name>` 은 `Trigger` 케이블에서 **1급 `Tap Out` 생산자 전용**이다. 어떤 MCP 도구든 `out.called`, `out.succeeded`, `out.failed`, `out.all` 잭으로 비동기 팬아웃할 수 있다(예: `tool:masc_transition.out.succeeded`, `tool:masc_lane_act.out.failed`).
- **`Trigger` 케이블의 수신 대상(`to`)으로는 금지한다.** `tool:<tool_name>.in.*` 잭 문자열은 `Patchbay_first_class.parse_in_jack` 이 거절하고, 값으로 만든 `Mod_tool _` 대상 잭은 `validate_in_jack` 이 `Incompatible_module_port` 로 거절한다. 엔진 전달 경로에서도 no-op 이다.
- **이유(명시적 권한 경계)**: 케이블이 Keeper 나 Add-on 소유자 없이 임의의 원시 MCP 도구를 직접 실행하면 실행 주체(`actor`), capability, 승인 책임이 사라진다. 도구를 실행하려면 `keeper:<name>.in.inbox` / `group:<id>.in.*` 로 소유 Keeper 를 깨우거나, 선언된 스키마·권한이 있는 Lane Plugin 의 `addon:<run_id>/<installation_id>.in.act:<action_id>` 로 연결한다.
- 도구 실행 직전·직후에 동기적으로 검사·컨텍스트 주입·거절·승인 요구를 걸려면 `Tap Out` 이 아니라 인라인 `[[inserts]]` (`before_tool:<name>`, `after_tool:<name>`)를 사용한다(§4.2).

### `Addon` (Lane Plugin) 양방향 잭과 비동기 런타임 경계

- Stage 1 에서 기존 출력 전용 제약을 해제해(계획 / planned), Lane Plugin (`addon:<run_id>/<installation_id>`)을 **`Out` + `In` 양방향 1급 모듈**로 정의한다.
  - `Out` 잭: 기존 `out.<output_id>`, `out.all` 에 더해 선언된 액션 완료를 알리는 **`out.action_completed:<action_id>`** 를 노출한다.
  - `In` 잭: 플러그인 관측 갱신을 트리거하는 **`in.refresh`** (`Trigger_addon_refresh`)와, 선언된 `lane_act` 액션을 트리거하는 **`in.act:<action_id>`** (`Trigger_addon_act`)를 노출한다.
- **`in.act:<action_id>` 실행 계약 (계획 / planned, 기존 `masc_lane_act` 검증·권한 재사용)**: `in.act:<action_id>` 케이블 역시 원문 산문 없이 `Payload_ref` 포인터 목록(`trigger_envelope.refs`)만 실어 보내며, Stage 2+ 런타임은 기존 `masc_lane_act`(`config/tools/masc_lane_act.toml:1-30`)의 계약을 다음 네 가지 확정 규칙으로 충족한다.
  1. **실행 권한 — Option (a) (`operator_authority = true` 필수)**: `In_addon_act` (`addon:<run_id>/<installation_id>.in.act:<action_id>`) 케이블을 하나 이상 선언하는 패치는 `[[inserts]]` 와 동일한 2단계 권한 규칙을 따라 반드시 `[patch] operator_authority = true` 를 설정해야 한다. 이는 `Patchbay_toml.parse_toml`, `Patchbay_toml.authorize_write`, GraphQL `Mutation.savePatch`, 그리고 UI `isLocked` / `canConnectJacks` 에서 일관되게 강제한다. `Trigger_addon_act` 는 `patch_id`, 닫힌 권한 표식 `authority : act_authority` (`Operator_declared`), `subject_key`, `revision_digest`, 그리고 결정적 `request_id` 를 함께 실으며, Stage 2 는 `Operator_configuration` 권한으로 `masc_lane_act` 를 디스패치한다.
  2. **결정적 `request_id`**: `request_id = "patchbay:" ^ sha256_hex(len_prefixed [patch_id; cable_id; subject_key; revision_digest])` 로 생성한다. 서버 재시작·복구 뒤에도 같은 리비전 발화에 대해 두 번째 `request_id` 가 발급되지 않는다.
  3. **`expected_incarnation` 고정 영수증**: 특정 `request_id` 를 처음 디스패치할 때(기존 영속 디스패치 영수증이 없을 때) Stage 2 는 `(run_id, installation_id)` 에 연결된 단일 live attached 워커의 incarnation 을 읽어 `(request_id, target_incarnation)` 을 `masc_lane_act` 호출 전에 영속 저장한다. `(run_id, installation_id)` 에 연결된 live attached 워커가 **0개이거나 2개 이상(모호)** 이면 Stage 2 는 `(request_id, target_incarnation)` 영수증을 **저장하지 않고** `masc_lane_act` 도 호출하지 않은 채 fail-closed 로 거절하며 다음 리비전 전진을 기다린다. 호출 결과가 불명(unknown outcome)이거나 워커가 새 incarnation 으로 재시작되더라도 Stage 2 는 해당 `request_id` 에 새 incarnation 을 **절대 치환·재시도하지 않는다**.
  4. **표준 `action` 본문**: `{"action_id", "refs": [{"kind", "id", "revision_digest"}, ...], "subject_key", "source_event_id", "patch_id", "cable_id"}` 형식의 표준 JSON 을 구성해 `masc_lane_act` 를 통해 대상 액션의 `action_schema` 로 검증한다(스키마가 맞지 않는 액션은 부작용 없이 fail-closed 거절). `action_id` 는 잭 `in.act:<action_id>` 의 그 값이다. Add-on 패키지는 액션 도구를 하나만 내놓으므로(`action_tool`), 본문에 `action_id` 가 없으면 한 Add-on 의 `in.act:a` 와 `in.act:b` 가 같은 본문을 보내 워커가 둘을 가르지 못한다.
- **비동기 런타임 경계와 턴 경계의 구분**: `Mod_addon` 은 `Mod_utility`(`Join`/`Gate`/`Switch`) 같은 0-delay 조합 노드가 아닌 비동기 워커 경계이지만, LLM 턴 경계는 아니다. 따라서 `Mod_keeper` 또는 `Mod_group` 없이 `Mod_addon`·`Mod_utility` 만으로 닫히는 순환은 `Patchbay_signal.validate_graph` 가 `Turnless_async_cycle` 로 정적 거절한다(§6.1). 또한 Stage 2 의 `Trigger_addon_act` 호스트 디스패치는 Keeper 의 `tool:masc_lane_act.out.*` 사건을 합성 발행하지 않는다(`Mod_tool` 은 `In` 잭이 없으며, 완료 신호는 `addon:<run_id>/<installation_id>.out.action_completed:<action_id>` 로만 방출된다).

### 기존 큐·원장 재사용 원칙

- 패치베이는 **두 번째 per-Keeper 큐를 만들지 않는다.**
- Keeper 에게 최종 전달되는 `Wake_keeper` 효과는 기존 `Keeper_event_queue`(`lib/keeper_runtime/keeper_event_queue.mli:1-16`, `lib/keeper/keeper_registry_event_queue.mli:1-8`)에 적재되고, 자극·반응 인과는 `Keeper_reaction_ledger`(`lib/keeper/keeper_reaction_ledger.mli:1-40`)에 기록된다.
  - `origin/main` `0383298e759` 기준 `Keeper_event_queue.stimulus` 는 `{ post_id; urgency; arrived_at; payload }` 만 가지며 `Now | At_tick | Carry` 는 `Keeper_stimulus_wake_policy` (`lib/keeper/keeper_stimulus_wake_policy.mli:30-33`)에서 평가한다. 따라서 패치베이 전용 `stimulus_payload` variant (`lib/keeper_runtime/keeper_event_queue.mli:107`) 하나를 기존 큐에 더한다.
  - 깨우는 때는 큐 행의 `urgency` 가 이미 저장한다(`Now` 는 `Immediate`, `At_tick` 은 `Normal`, `Carry` 는 `Low`, `lib/keeper/keeper_stimulus_wake_policy.ml:119-123`). 따로 `wake_mode` 필드를 두지 않는다(2026-12-09 개정, stages RFC §7.7).
- Stage 1 `Patchbay_engine.state` (`patchbay-state.json`)가 자체 영속 상태로 관리하는 것은 **단일 Keeper 에 귀속되지 않는 네 가지 테이블**뿐이며, Stage 2 호스트 디스패치 계층은 여기에 더해 `(request_id, target_incarnation)` 영수증 테이블을 별도로 영속 관리한다(§2 3항).
  1. `join_arrivals`: `(utility_id, subject_key)` 별 도착한 슬롯과 봉투
  2. `sample_hold_digests`: `(patch_id, cable_id, subject_key, actor)` 별 마지막 전달 값(§6.2-1)
  3. `group_rr_cursor`: 그룹별 round-robin 커서
  4. `group_inboxes`: 모든 적격 구성원이 `Member_busy` 일 때 보관하는 그룹 단위 work-stealing 대기열

## 3. 3종 표준 신호 규격 (Trigger / Gate / Payload_ref)

모듈러 신스가 1V/Oct·Gate·Trigger 세 가지 전압 약속만으로 서로 다른 제조사의 모듈을 잇듯, MASC 패치베이는 **세 가지 닫힌 신호 타입**만 정의한다.

모듈 주소(`module_addr`), 출력·입력 포트(`out_port`, `in_port`), 잭(`out_jack`, `in_jack`), `payload_ref_kind`·`payload_ref`, `wake_mode` 는 `Patchbay_first_class`(`masc.patchbay_stage`)가 정의한다. 목록과 문자열 문법은 [RFC-patchbay-stages-first-class-modules-across-bays.md](RFC-patchbay-stages-first-class-modules-across-bays.md) §2 에 있다. `Patchbay_signal`(`masc.patchbay`)은 그 위에 케이블이 실행 중에 나르는 것만 더한다.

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

type trigger_fact =
  | Tool_called of { tool_name : string }
  | Tool_succeeded of { tool_name : string }
  | Tool_failed of { tool_name : string }
  | Turn_closed
  | Task_submitted
  | Task_transitioned of task_transition
  | Goal_phase_changed of goal_phase
  | Goal_criterion_reviewed
  | Verification_verdict of verdict
  | Board_post_published
  | Board_comment_published
  | Board_upvoted
  | Addon_output_committed of { output_id : string }
  | Addon_action_completed of { action_id : string }
  | Group_all_idle
  | Patch_stalled
  | Barrier_released
```

- `goal_phase` 는 `Goal_phase.Kind.t` 와 생성자가 하나씩 맞는다. `masc.patchbay` 는 Goal 라이브러리 아래에 있으므로 런타임(`Patchbay_runtime`)이 둘을 잇는다.
- Board 사건(`Board_post_ref`)은 Board 생산자가 `Board_post_published`·`Board_comment_published`·`Board_upvoted` 로 낸다. `in.quorum:<k>` 는 `k` 명의 `Wake_keeper` 발행 또는 `Quorum_understaffed` 보고까지 담당한다.
- 생산자가 없는 사실(`Turn_opened`, `Artifact_published`, `Quorum_settled`)은 두지 않는다(2026-12-08 개정).

```ocaml
type trigger_envelope = {
  event_id : string;
  source : module_addr;
  subject_key : string;
  fact : trigger_fact;
  refs : payload_ref list;
  actor : string option;
}

type gate_condition =
  | Gate_const of bool
  | Gate_goal_phase_is of { goal_id : string; phase : goal_phase }
  | Gate_group_has_idle of Patchbay_first_class.slug
  | Gate_approval_clear
  | Gate_all of gate_condition list
  | Gate_not of gate_condition

type act_authority =
  | Operator_declared

(* Patchbay_engine.dispatched_effect — Add-on 양방향 실행 효과 포함 *)
type dispatched_effect =
  | Wake_keeper of {
      keeper_name : string;
      wake : Patchbay_first_class.wake_mode;
      envelope : Patchbay_signal.trigger_envelope;
      cable_id : string;
    }
  | Enqueued_group_inbox of group_inbox_item
  | Trigger_addon_refresh of {
      run_id : string;
      installation_id : string;
      envelope : Patchbay_signal.trigger_envelope;
      cable_id : string;
    }
  | Trigger_addon_act of {
      patch_id : string;
      authority : act_authority;
      run_id : string;
      installation_id : string;
      action_id : string;
      subject_key : string;
      revision_digest : string;
      request_id : string;
      envelope : Patchbay_signal.trigger_envelope;
      cable_id : string;
    }
  | Trigger_fusion_deliberate of {
      patch_id : string;
      authority : act_authority;
      preset : Patchbay_first_class.slug;
      subject_key : string;
      revision_digest : string;
      envelope : Patchbay_signal.trigger_envelope;
      cable_id : string;
    }
  | Emit_derived_trigger of Patchbay_signal.trigger_envelope
  | Quorum_understaffed of {
      group_id : Patchbay_first_class.slug;
      required : int;
      eligible : int;
      cable_id : string;
    }
```

### 신호 불변식

1. **원문 금지, 불변 포인터 전용(`Payload_ref`)**: 케이블 위에는 자유 산문이나 원본 문서 본문을 싣지 않는다. `kind`, `id`, `revision_digest` 세 값만 흘린다. 수신 Keeper 또는 Add-on 핸들러는 자신의 읽기 권한으로 최신이 아닌 **정확히 지목된 리비전**을 읽는다(`RFC-lane-patch-feedback` §3 계승).
2. **범용 `Trigger` 호환 + 정적 `payload_ref_kind` 검증**: 어떤 `Trigger Out` 이든 어떤 `Trigger In` 에 꽂을 수 있다. 단, 저장·부팅 시 `Patchbay_signal.validate_graph` 가 다음을 검사하고 위반 시 거절한다.
   - `produced_ref_kinds from_jack.port` 가 `required_refs_of_in_port to_jack.port` 를 채울 수 없으면 `Patchbay_first_class.validate_cable_payload_refs` 가 거절하고(`Invalid_jack`), `Filter_has_ref`·`Filter_goal_id` 가 요구하는 kind 를 그 출력 포트가 내지 않으면 `Filter_ref_never_produced` 로 거절한다. `Out_tool_called | Out_tool_succeeded | Out_tool_failed` 와 `Out_addon_action_completed _` 는 `all_payload_ref_kinds` 를 생산하고, `In_addon_refresh | In_addon_act _` 의 `required_refs_of_in_port` 는 `Req_any` 이므로 모든 `Trigger Out` 을 받을 수 있다.
   - `out_port_matches_fact` 는 `Out_tool_called -> Tool_called _`, `Out_tool_succeeded -> Tool_succeeded _`, `Out_tool_failed -> Tool_failed _`, `Out_addon_action_completed id -> Addon_action_completed { action_id }` (`action_id = id`) 를 정확히 1:1 매칭한다. `Out_all` (`out.all`) 은 `trigger_fact` 생성자 가운데 `Patch_stalled` 에만 **`false`** 를 반환한다(`Patch_stalled` 는 오직 `Out_stalled` 에만 매칭). `Filter_tool_name expected` (`when = "tool:<name>"`) 는 `Tool_called`, `Tool_succeeded`, `Tool_failed` 세 variant 모두에서 `tool_name = expected` 를 매칭하며, `from_jack.owner = Mod_tool actual` 인 케이블에서 `expected <> actual` 이면 `validate_graph` 가 `Conflicting_tool_filter` 로 정적 거절한다.
   - 다중 패치 합 그래프 순환 검증(`Patchbay_signal.patch_edges` 로 만든 간선에 `Patchbay_first_class.validate_turnless_cycles`): 활성(`enabled = true`) 패치 집합 전체에 대해 결정적 **Tarjan SCC** 를 실행한다. `Utility` 정점은 `(patch_id, utility_id)` 로 패치별 격리하고 `Addon`·`Fusion` 정점은 패치 간 공유하며, `Mod_keeper`/`Mod_group` 턴 경계에서 간선을 끊는다(숫자 상한 없음; §6.1). 비자명 SCC(크기 ≥ 2 또는 자기 간선)마다 참여 `patch_ids` 와 결정적 증인 경로 `path` 를 보고한다.
   - 모듈-포트 호환성은 `Patchbay_first_class.validate_out_jack`·`validate_in_jack` 이 본다. `Mod_tool _` 는 `Out_all | Out_tool_called | Out_tool_succeeded | Out_tool_failed` 만 노출하고 입력 포트가 없다. `Mod_tasks`·`Mod_verifier`·`Mod_goal _`·`Mod_board _` 도 출력 전용이다. `Mod_addon _` 는 `Out_all | Out_addon_output _ | Out_addon_action_completed _` 와 `In_addon_refresh | In_addon_act _` 를 허용한다. 입력 포트가 없는 모듈로 가는 잭 문자열은 `Patchbay_first_class.parse_in_jack` 이 파싱 단계에서 거절한다.
   - `In_group_quorum k` 는 `k >= 1` 이어야 한다.
   - `Mod_tool ""`, `Out_addon_output ""`, `Out_addon_action_completed ""`, `In_addon_act ""`, `In_utility_slot ""`, `Out_switch_branch ""` 등 빈(공백 포함) 식별자를 거절한다.
   - 선언되지 않은 `utility:<id>`, 없는 `Join` 슬롯, 없는 `Switch` 분기를 거절한다.
3. **모르는 문자열 거절(`strict_parse_no_default`)**: `docs/constitution.xml:201-205` 에 따라 패치·그룹 TOML 과 JSON 상태(`module_addr` 의 `"tool"`, `trigger_fact` 의 `"tool_succeeded"` / `"tool_failed"` / `"addon_action_completed"`)의 알 수 없는 키, 잘못된 잭 접두사, 알 수 없는 포트 이름은 기본값으로 누르지 않고 파싱 오류로 거절한다.

## 4. 중간 Hooks: `Tap Out` vs `Insert (Send/Return)`

사용자가 「중간중간 훅처럼 연결할 수 있는가」라고 물을 때 실제로는 **서로 다른 두 실행 모델**이 섞여 있다. 신스 믹서의 **Aux/Tap Out** 과 **Insert(Send/Return)** 로 명확히 가른다.

### 4.1 `Tap Out` (비동기 1:N 팬아웃)

- 턴 시작/종료, MCP 도구 호출·성공·실패(`tool:<tool_name>.out.called | succeeded | failed | all`, 예: `tool:masc_transition.out.succeeded`, `tool:masc_lane_act.out.failed`), Task 제출, 검증 판정, Add-on 출력 커밋(`out.<output_id>`) 및 액션 완료(`out.action_completed:<action_id>`) 등 **이미 커밋된 사건**을 복제해 0개, 1개, N개의 케이블로 보낸다.
- 원래 실행 중인 Keeper 턴, 도구 호출, 또는 도메인 전이를 **절대 기다리지 않으며**, 수신 쪽 실패가 생산자 커밋을 되돌리지 않는다.
- LLM Keeper <-> LLM Keeper, Group <-> Group 협업과 `tool:<name>` -> `addon:...in.refresh`/`in.act` 반응은 **항상 `Tap Out` 케이블**로만 잇는다. `tool:<name>` 은 `Tap Out` 생산자 전용이며 케이블로 원시 도구를 역호출하지 않는다(§2).

### 4.2 `Insert / Send-Return` (동기 인라인 개입)

```ocaml
type insert_point =
  | Before_turn
  | Before_tool of { tool_filter : string option }
  | After_tool of { tool_filter : string option }
  | Before_transition

type insert_decision =
  | Insert_continue
  | Insert_inject_context of payload_ref list
  | Insert_refuse of { reason : string }
  | Insert_require_approval of { reason : string }
```

- `Insert` 는 실행 경계 직전/직후에 동기적으로 평가되어 진행·근거 주입·거절·승인 요구 중 하나를 돌려준다. 비동기 관찰·후속 트리거인 `tool:<name>.out.*` `Tap Out` 과 달리, `before_tool:<name>` / `after_tool:<name>` `[[inserts]]` 는 현재 실행 중인 도구 호출 자체를 인라인으로 가로채거나 보강할 때 쓴다.
- **교착 방지 불변식**: 동기 `Insert` 핸들러로는 **결정적 `Gate` 조건** 및/또는 **유계 Add-on MCP 워커(`handler_addon`)** 만 허용한다(최소 하나 필수). 실행 중인 Keeper 턴의 Eio 파이버를 멈춘 채 **다른 LLM Keeper 의 턴 완료를 기다리는 배선은 타입 수준에서 불가능**하다.
  - 조합 의미: `gate` 만 있으면 `true -> Insert_continue`, `false -> Insert_refuse`. `addon` 만 있으면 워커가 네 `insert_decision` 중 하나를 돌려준다. **둘 다 지정하면** `gate` 가 빠른 선행 조건(precondition)으로 먼저 평가되어 `false` 면 워커를 부르지 않고 즉시 `Insert_refuse` 하고, `true` 일 때만 `addon` 워커를 호출한다.
  - 이유: `Keeper A (Before_tool) -> Keeper B -> Keeper A` 상호 대기 교착과 provider 호출 중 파일 락/턴 점유 장기화를 원천 차단한다.
  - 기존 `Lane_addon_tool_hooks`(`Validate_input | Validate_output`)는 `Before_tool` / `After_tool` 의 특수 사례로 공존·연동한다.
- **`Insert` 권한**: `[[inserts]]` 는 실행 경로를 거절하거나 컨텍스트를 주입할 수 있으므로 **`[[inserts]]` 를 포함한 모든 패치는 반드시 `operator_authority = true` 를 선언해야 하며**, 저장·로드 시점 모두에서 이를 강제한다. Stage 3 실행기가 생긴 뒤 Operator(`CanAdmin`)만 작성·수정할 수 있다. 그 전에는 `save_atomic` 이 `[[inserts]]` 를 적은 패치를 Operator 의 것도 거절하고, Operator 는 그런 패치를 지우거나 `[[inserts]]` 를 뺀 채 저장할 수만 있다(§7.3, #58026). 기본 상태에서는 어떤 `[[inserts]]` 도 켜지지 않으며(opt-in off by default), 이는 헌법 `<gates>`(`docs/constitution.xml:428-429`, 「하드 게이팅을 기본으로 고려하지 않는다」)에 따라 운영자가 명시적으로 선언한 안전·정책 경계에서만 예외적으로 인라인 게이트를 활성화하기 위한 것이다.

## 5. Group 1급 모듈과 폴리포닉 4종 In 잭

### 5.1 단일 그룹 소속 유지 (D1~D5 + D6 가드 보존, D6 전송·D7 개정)

- 그룹 설정 파일은 `<config_root>/groups/<id>.toml` 이다(`id` 는 `[a-z0-9]+(-[a-z0-9]+)*`, 최대 64자, 파일 안에 `id` 키 금지).
- **1 Keeper = 최대 1 Group** 원칙을 유지한다(`keeper.group` 단일 참조). 한 Keeper 가 여러 그룹 일을 함께 받아야 할 때는 다중 소속을 만들지 않고 **Y-분배 패치 케이블(`Mult` / `Switch`)** 로 필요한 사건만 복제한다.
- 소속 판정은 `No_group | Member of t | Missing_group of id | Invalid_group_reference of string | Unreadable_group of id * read_error` 닫힌 5-분기로 읽는다. 구성원이 참조 중인 그룹은 `Group_has_members` 오류로 삭제를 거절한다.
- **그룹이 여전히 하지 않는 것**: 그룹 자체는 RBAC 실행 권한이나 도구 접근 권한을 부여하지 않는다. 권한은 Keeper·Operator·Lane 선언의 기존 경계를 따른다.

### 5.2 폴리포닉 4종 `In` 잭 (Voice Allocation)

폴리포닉 신스가 들어오는 음을 놀고 있는 보이스에 배분하듯, `group:<id>` 는 네 가지 `In` 잭을 제공한다.

| `In` 잭 | 동작 | `exclude_actor = true` 시 | 전원 `Member_busy` 일 때 |
|---|---|---|---|
| `in.dispatch_one` | `Member_idle` 적격 구성원 중 round-robin 커서 순으로 **정확히 1명**에게 `Wake_keeper` 를 발행한다. | `envelope.actor` 와 이름이 같은 구성원은 후보에서 제외한다(자기 PR/Task 자기 리뷰 방지). | 영속 **`group_inboxes[group_id]`** 에 `group_inbox_item` 을 적재한다(`Enqueued_group_inbox`). 이후 적격 구성원 중 **가장 먼저 턴을 마치고 `Member_idle` 이 된 Keeper** 가 `drain_group_on_member_idle` 로 가장 오래된 항목을 가져간다(work-stealing). |
| `in.route_owner` | `owner_of_subject ~subject_key` 가 돌려준 소유 Keeper 가 해당 그룹 적격 구성원이면 그 Keeper 에게 sticky 라우팅한다. | 소유자가 `exclude_actor` 에 걸리거나 그룹 밖이면 `dispatch_one` 으로 폴백한다. | 소유자가 `Member_busy` 이면 소유자의 `Keeper_event_queue` 에 `wake` 모드로 적재한다(소유자가 없으면 `dispatch_one` 의 `group_inboxes` 폴백). |
| `in.broadcast` | 그룹의 **모든 적격 구성원**에게 `Wake_keeper` 를 발행한다(권장 기본값 `wake = "at_tick"`). | `envelope.actor` 제외. | 각 적격 구성원의 `Keeper_event_queue` 에 `wake` 모드로 적재한다. |
| `in.quorum:<k>` | 적격 구성원 `k` 명을 **중복 없이** 선택해 `Wake_keeper` 를 발행한다(`Member_idle` 우선, 부족분은 `Member_busy` 에서 round-robin 보충). | `envelope.actor` 제외. | 적격 구성원 총수가 `k` 미만이면 부분 발행 대신 **`Quorum_understaffed { group_id; required; eligible; cable_id }`** 를 명시적으로 방출한다. |

### 5.3 Group `Out` 잭

- **구성원 사건**: 구성원이 낸 `task_submitted`, `task_created`, `turn_closed` 와 구성원이 만든 작업의 판정(`verdict_approved`, `verdict_rejected`)이 `group:<id>.out.*` 에서 들린다. 엔진이 사건을 다시 내지 않고 주소 집합으로 듣는다([RFC-patchbay-stages-first-class-modules-across-bays.md](RFC-patchbay-stages-first-class-modules-across-bays.md) §2.2). `out.all` 은 이 사건들과 그룹 고유 사건을 모두 듣는다.
- **그룹 고유 출력**:
  - `out.all_idle`: 그룹의 모든 구성원이 `Member_idle` 이 되고 `group_inboxes[group_id]` 도 비었을 때 `Group_all_idle` 을 낸다.
  - `out.stalled`: 그룹이나 구성원을 깨우려던 케이블이 §6.2 에서 막혔을 때 `Patch_stalled` 를 낸다. 저장 값마다 한 번이고, carry 케이블은 내지 않는다.

### 5.4 결정론 지도

엔진은 순수 함수다. 상태·사건·명단·gate 평가를 받아 상태와 효과를 돌려주고 난수와 시계를 쓰지 않는다. 결과가 달라지는 것은 입력이 달라서다. 비결정론은 인자로만 들어온다. 사건 도착 순서, 명단의 idle/busy, gate 가 읽은 값, 누가 먼저 비는지, 깨우기 시각이다.

| 지점 | 무엇을 보고 정하나 | 같은 입력이면 같은 결과 | 비고 |
|---|---|---|---|
| 사건 순서 | 상태 단계는 잠금을 얻은 순서로 하나씩 돈다. 명단·Goal·승인·과제 소유자는 잠금 밖에서 먼저 읽는다 | 순서와 읽은 값이 같으면 같다 | |
| 패치·케이블 순서 | 패치는 id 순, 케이블은 TOML 순 | 같다 | |
| `when`, 케이블 `gate` | `when` 은 봉투만 본다. `gate` 는 그 순간의 Goal 단계·승인·명단을 본다 | 읽은 값이 같으면 같다 | §7 |
| Sample & Hold | `(patch, cable, subject)` 별 마지막 전달 값과 봉투를 견준다 | 같다 | §6.2 |
| Join 슬롯 | 슬롯마다 마지막 도착. 다 차면 해제하고 비운다 | 같다 | §7 |
| Switch | 선언순 분기. 조건이 맞는 분기마다 내보낸다 | 같다 | §7 |
| `in.dispatch_one` | 비어 있는 적격 구성원(이름순)과 그룹 커서. `커서 mod 인원` 번째를 고른다 | 같다 | 커서를 `quorum` 과 같이 쓴다 |
| 그룹 inbox | 아무도 비어 있지 않으면 쌓는다. 먼저 비는 사람이 자기가 받을 수 있는 가장 오래된 항목을 가져간다 | 누가 먼저 비느냐에 달렸다 | 경합 |
| `in.route_owner` | 과제 소유자. 적격 구성원이 아니면 `dispatch_one` 으로 간다 | 같다 | §5.2 |
| `in.broadcast`, `in.quorum:<k>` | 모든 적격 구성원. `quorum` 은 비어 있는 사람부터 커서로 돌려 k 명 | 같다 | §5.2 |
| `wake = "now"` | 대상 Keeper 큐에 넣고 바로 깨운다 | 같다 | §7 |
| `wake = "at_tick"` | 대상 Keeper 큐에 넣고 그 Keeper 의 다음 틱 경계에 깨운다. 틱 길이는 `heartbeat.turn_tick_sec` 다. `off` 면 바로 깨운다 | 같다 | §7 |
| `wake = "carry"` | 대상 Keeper 큐에 넣고 깨우지 않는다. 큐를 읽는 다음 턴이 읽는다 | 같다 | §7 |

- `exclude_actor` 를 적지 않은 케이블은 `false` 다.
- `dispatch_one` 의 선택 규칙은 잭의 규격이다. 케이블에 다른 규칙을 적는 키는 없다. 순환 케이스 하나가 라운드 로빈으로 풀리지 않으면 그때 닫힌 합타입 필드로 더한다. 적지 않으면 라운드 로빈이고, 선언이 없다고 기동을 거부하지 않는다(헌법 `<gates>`).

## 6. 피드백 루프와 Sample & Hold 리비전 전진 법칙

`builders -> reviewers -> builders` 같은 검수-수정 루프는 그룹 협업의 핵심이다. 동시에 무한 진동을 막겠다고 `max_hops = 5` 같은 숫자 상한을 넣으면 헌법의 `magic_number`(`docs/constitution.xml:373-381`)와 `budget_gate`(`:389-396`)를 정면으로 어긴다.

### 6.1 허용 순환 vs 금지 순환

- **금지 (저장 시 정적 거절, 숫자 상한 없음)**:
  - **0-delay 조합 순환 (`Combinational_utility_cycle`)**: `Mod_utility` 만으로 닫히는 순환(`Utility -> Utility -> Utility`, `Gate` 순환, `Insert` 순환).
  - **턴 없는 Add-on·Fusion 순환 (`Turnless_async_cycle`, 단일 패치 + 다중 패치 합 그래프)**: `Mod_keeper` 또는 `Mod_group` 턴 보유 주체를 하나도 거치지 않고 `Mod_utility` 및/또는 `Mod_addon` 만으로 닫히는 `Trigger` 순환(예: `addon -> gate -> addon`, `addon -> addon`, 또는 `P1: addon:r/a.out.x -> addon:r/b.in.refresh` 와 `P2: addon:r/b.out.y -> addon:r/a.in.refresh` 의 합). `Mod_addon` 은 비동기 경계이지만 턴 경계가 없으므로, 단일 패치는 `Patchbay_signal.validate_graph` 가, 다중 패치는 **`Patchbay_first_class.validate_turnless_cycles`** 가 결정적 **Tarjan SCC** 로 정적 거절한다(유틸리티 정점은 `(patch_id, utility_id)` 로 스코핑해 패치 간 동명 충돌을 방지하고, `Addon`·`Fusion` 정점은 패치 간 공유).
    - **저장 시 규칙 (`Patchbay_toml.save_atomic` · `Mutation.savePatch`)**: `candidate.enabled = true` 로 저장하거나 `enabled = false -> true` 로 켤 때는 `candidate` 와 기존 활성(`enabled = true`) 동료 패치 전체의 합 그래프에 `Patchbay_first_class.validate_turnless_cycles` 를 실행한다. 순환이 검출되면 충돌하는 동료 `patch_id` 목록과 순환 경로를 담은 `validation_failure` 로 원자적으로 거절한다. 반대로 **`candidate.enabled = false` 로 저장·비활성화하거나 `Mutation.deletePatch` 로 삭제할 때는** 간선이 줄어들기만 하므로 합 그래프 순환 검사를 건너뛴다(오프라인 편집으로 생긴 순환을 운영자·Keeper 가 비활성화/삭제로 풀 수 있게 보장).
    - **부팅·디렉터리 스캔 규칙 (`Patchbay_toml.scan_dir` · `Query.patchbay`) 및 엔진 심층 방어 (`Patchbay_engine.step_trigger`)**: `<config_root>/patches/*.toml` 스캔 시 `enabled = true` 패치들의 합 그래프에 `Patchbay_first_class.validate_turnless_cycles` 를 실행해, 순환 SCC 에 속한 모든 `enabled` 패치를 `refusedPatches`(`reason = "invalid_graph"`, `detail` 에 충돌 동료 `patch_id` 와 순환 경로 명시)로 격리하고 무관한 정상 패치만 활성 목록에 남긴다. 추가로 `Patchbay_engine.step_trigger` 도 실행 전 `enabled` 패치 집합에서 `Patchbay_first_class.validate_turnless_cycles` 오류에 포함된 패치를 제외하는 심층 방어(defense-in-depth)를 적용한다.
  - **Stage 2 호스트 디스패치 비합성**: Stage 2 의 `Trigger_addon_act` 호스트 디스패치는 Keeper 의 `tool:masc_lane_act.out.*` 사건을 합성 발행하지 않는다(`Mod_tool` 은 `In` 잭이 없음). 따라서 `tool:masc_lane_act.out.called -> addon:X.in.act:y` 는 자기 순환을 만들지 않는다.
- **허용 (런타임 Sample & Hold 규율)**: **`Mod_keeper` 또는 `Mod_group` 턴 보유 주체를 하나 이상 지나** 커밋된 사건으로 이어지는 `Trigger` 케이블 순환(예: `group:reviewers -> addon:run1/pub.in.act:publish_card -> addon:run1/pub.out.action_completed:publish_card -> group:reviewers`, `addon -> group -> gate -> addon`). 숫자 홉 상한 없이 §6.2 의 Sample & Hold 리비전 전진 검사로 규율한다.

### 6.2 Sample & Hold 전진 조건 (깨울 때 한 번 검사)

케이블이 봉투를 전하려 할 때 한 번 검사한다. 턴 끝 검사는 두지 않는다(2026-12-08 개정, [RFC-patchbay-stages-first-class-modules-across-bays.md](RFC-patchbay-stages-first-class-modules-across-bays.md) §7.5).

1. **턴 있는 대상(`Mod_keeper`, `Mod_group`)**: 비교 값은 `sha256(출발 digest, 대상 진척 digest)` 다.
   - 출발 digest 는 봉투에 따라 정한다.
     - ref 를 싣는 봉투: `envelope_revision_digest` 다. ref 를 정렬·중복 제거해 묶은 값이다.
     - ref 가 없는 봉투는 사건 id 로 견주지 않는다. 봉투의 actor Keeper 의 진척 digest 를 쓴다. 도구 `called`·`succeeded`·`failed` 와 Keeper `turn_closed` 가 여기에 든다. actor 가 없거나 진척을 남긴 적 없는 actor 는 빈 진척이다.
     - 그룹 `all_idle`: 그 그룹의 진척 digest 다.
     - Join 해제: 슬롯마다 도착한 봉투의 출발 digest 를 슬롯 이름순으로 묶은 digest 다. Gate·Switch 는 받은 봉투의 출발 digest 를 그대로 쓴다.
   - 대상 진척 digest: 깨울 Keeper 의 진척이다. 대상이 그룹이면 그룹 진척이다.
   - 비교 값이 저장 칸 `(patch_id, cable_id, subject_key, actor)` 의 값과 같으면 전하지 않는다. 출발 쪽에 새 내용이 없고, 대상도 지난번 뒤로 남긴 것이 없다는 뜻이다. 대상 모듈(`keeper:K` 또는 `group:G`)에서 `Patch_stalled` 를 낸다(2 참고).
   - 저장 칸은 보낸 쪽마다 따로다. 보낸 쪽은 봉투의 `actor`, 곧 그 사건을 만든 Keeper 다. Add-on 출력이나 그룹 `all_idle` 처럼 Keeper 가 만들지 않은 봉투는 보낸 쪽이 없다. 진척이 없으면 케이블과 보낸 쪽마다 한 번 전한 뒤 멈춘다(사용자 결정 2026-12-09).
     - 예: `a` 와 `b` 가 `exclude_actor = true` 인 도구 케이블 하나로 서로를 깨운다. 진척이 없으면 `a`→`b`, `b`→`a` 로 두 번 전하고, `a` 의 다음 호출에서 막혀 `Patch_stalled` 가 한 번 울린다.
     - 칸을 보낸 쪽마다 나누지 않으면 `a` 와 `b` 의 출발 digest 가 한 칸에 번갈아 들어온다. 둘의 진척이 다르면 늘 「다름」이라서 멈추지 않는다.
   - 다르면 전하고 저장 값을 바꾼다.
   - 진척은 [RFC-patchbay-stages-first-class-modules-across-bays.md](RFC-patchbay-stages-first-class-modules-across-bays.md) §7.5 의 넷이다. 내용이 같으면 두 번 세지 않는다.
2. **막힘 알림은 저장 값마다 한 번이다.** 막혀서 `Patch_stalled` 를 내면 그 저장 값에 「알렸다」 표시를 한다.
   - 같은 저장 값에서 다시 막히면 `Patch_stalled` 를 또 내지 않는다. 그 케이블로 다음에 전하면 표시를 지운다.
   - 턴 있는 대상으로 가는 `wake = "carry"` 케이블은 막혀도 `Patch_stalled` 를 내지 않는다. carry 는 깨우지 않아서 고리를 돌리지 않는다. 턴 없는 대상은 `wake` 를 보지 않고 3을 따른다.
   - 같은 저장 칸으로 보낸 앞 깨우기가 아직 턴으로 돌지 않았으면 새 깨우기는 보내지 않는다. 예: `at_tick` 대기, 그룹 `dispatch_one` 대기열. 앞 깨우기가 돌 때 지금 상태를 읽기 때문이다. 이것은 막힘이 아니라서 `Patch_stalled` 를 내지 않고 저장 값도 그대로 둔다.
     - 이 표시(`pending`)의 열쇠는 Sample & Hold 와 같다. 다른 Task 나 다른 보낸 쪽의 도착이 합쳐져 묻히지 않게 한다. 예: Task 제출 → 리뷰 그룹 `dispatch_one`. `a` 를 깨우려는 `b` 의 호출이, `a` 가 `b` 에게 보낸 깨우기 뒤에 합쳐지지 않는다.
     - 앞 깨우기가 아직 기다리는지는 저장하지 않고 서버에서 읽는다. 그 깨우기를 batch 에 실은 턴이 가져가거나, 턴 없이 사라지면(실패·취소·만료) 기다림이 끝난다. 다른 턴이나 재시작은 기다림을 끝내지 않는다. 자세한 규칙은 [RFC-patchbay-stages-first-class-modules-across-bays.md](RFC-patchbay-stages-first-class-modules-across-bays.md) §7.14 에 있다.
     - 일찍 끝난 것으로 읽어도 깨우기를 잃지 않는다. 시작한 턴도 앞 깨우기도 지금 상태를 읽는다. 손해는 많아야 깨우기 하나가 더 가는 것이다.
3. **턴 없는 대상(`Mod_addon`, `Mod_fusion`)**: 비교 값은 `envelope_revision_digest` 다. 같은 값이 이미 그 케이블로 전해졌으면 막고 봉투 출처에서 `Patch_stalled` 를 낸다. 같은 리비전으로 Add-on 갱신·액션이나 심의를 두 번 돌리지 않는다.
4. **`Patch_stalled` 격리 (`out.all` 제외)**: `Patch_stalled` 는 `out.stalled` 에만 매칭되고 `out.all` 에는 매칭되지 않는다. 다시 들어온 `Patch_stalled` 봉투는 `stalled_only = true`, `allow_stall_route = false` 로 라우팅한다. 그래서 stall 봉투가 재발화 순환의 동력이 되지 않는다.
5. 예:
   - 5까지 세기: `keeper:c.out.turn_closed -> utility:still-counting.in.trigger`, `utility:still-counting.out.fire -> keeper:c.in.inbox`. 바퀴마다 새 측정값을 남기면 진척이 바뀌어 다시 깨운다. 측정을 못 남긴 턴 뒤에는 비교 값이 같아서 막히고 `keeper:c.out.stalled` 가 한 번 울린다.
   - 거절 뒤 다시 하기: `goal:g.out.executing -> keeper:c.in.inbox`. 같은 증거로 다시 요청해 또 거절되면 단계 digest 도 진척도 그대로라서 막힌다. 새 측정을 남긴 뒤 거절되면 다시 깨운다. 운영자가 Pause 뒤 Resume 하면 단계 digest 가 바뀌어 진척 없이도 다시 깨운다.
   - 도구 사건 고리: `tool:masc_tasks.out.succeeded -> keeper:k.in.inbox` 에서 `k` 가 턴마다 그 도구만 부른다. 출발 digest 는 `k` 의 진척이고 대상도 `k` 라서, 진척이 없으면 두 번째 깨우기에서 막힌다. 도구 사건은 부른 때의 진척으로 견준다. 같은 턴에서 도구를 부른 뒤에 남긴 진척은 그다음 사건부터 보인다.
   - Join 고리: `keeper:c.out.turn_closed -> utility:pair.in.slot:a`, `keeper:c.out.turn_closed -> utility:check.in.trigger`, `utility:check.out.fire -> utility:pair.in.slot:b`, `utility:pair.out.fire -> keeper:c.in.inbox`. `check` 는 Gate 다.
     - Join 은 도착을 `(patch, utility, subject)` 로 묶는다. 두 슬롯 모두 `c` 의 `turn_closed`(subject `c`)라서 한 Join 에서 만난다.
     - 다른 Keeper 의 `turn_closed` 나 도구 사건은 subject 가 달라서 만나지 않는다. 도구 사건의 subject 는 도구 이름이다.
     - 여럿이 만나는 Join 은 subject 가 같은 사건으로 짠다. 예: 같은 Task 의 `task_submitted` 와 `verdict_approved`.
     - `c` 가 턴에서 아무것도 남기지 않으면 두 슬롯의 출발 digest 가 지난번과 같다. 그래서 Join 해제가 막히고 `keeper:c.out.stalled` 가 한 번 울린다. `c` 가 새로 남겼으면 다시 깨운다.
   - 한 방향 흐름: `keeper:a.out.turn_closed -> keeper:b.in.inbox`. `a` 가 새로 남겼으면 `b` 가 아무것도 남기지 않았어도 `b` 를 깨운다.
6. 숫자 홉 상한은 두지 않는다. 몇 번을 돌든 진척이 있으면 멈추지 않는다.
7. 운영자나 상위 패치는 `group:builders.out.stalled -> group:architects.in.dispatch_one` 처럼 `out.stalled` 를 에스컬레이션 그룹이나 운영자 알림에 꽂아 정체된 루프를 인계할 수 있다.

## 7. 내장 유틸 모듈, TOML 형식, 2단계 권한, GraphQL·UI

### 7.1 케이블 속성 vs 내장 유틸 모듈 (`[[utilities]]`)

- **케이블 속성** (단일 와이어 위, 간결함 유지):
  - `wake = "now" | "at_tick" | "carry"` (`RFC-keeper-reaction-and-queue` §4.2 의 세 때를 그대로 쓴다. 셋 다 대상 Keeper 큐로 같은 길을 가고 깨우는 때만 다르다. `now` 는 바로 깨운다. `at_tick` 은 대상 Keeper 의 다음 틱 경계에 깨우고 틱 길이는 `heartbeat.turn_tick_sec` 가 정한다. 출하값은 300초고 `off` 면 바로 깨운다. `carry` 는 깨우지 않고 큐를 읽는 다음 턴이 읽는다. stages RFC §7.7)
  - `when = "..."` (닫힌 `cable_filter`: `any`, `verdict:approved`, `verdict:rejected`, `tool:<name>` [`Tool_called | Tool_succeeded | Tool_failed` 모두 매칭], `goal:<id>`, `has_ref:<kind>`)
  - `exclude_actor = true | false`
- **내장 유틸 모듈** (상태·다중 와이어, 대시보드 랙에서 LED 와 진행률 표시):
  - `join` (Barrier): 선언된 `slots = ["a", "b", "c"]` 에 같은 `subject_key` 로 모든 슬롯이 도착할 때까지 `join_arrivals` 에 누적한다. `join_progress` 로 `[k/n]` 을 관측할 수 있으며, 마지막 슬롯이 채워지면 모든 슬롯의 `refs` 를 합친 `Barrier_released` 봉투 1개를 `out.fire` 로 내보내고 해당 `(utility_id, subject_key)` 장벽을 비운다.
  - `gate` (VCA): 선언된 `gate_condition` 이 참일 때만 `in.trigger` 를 `out.fire` 로 통과시킨다.
  - `switch` (Router): `in.trigger` 로 들어온 봉투를 선언된 `branches` 필터에 따라 `out.branch:<name>` 으로 분기한다(일치하는 분기마다 라우팅).

### 7.2 `<config_root>/patches/<id>.toml` 표준 형식

```toml
# <config_root>/patches/build-review-loop.toml
[patch]
name = "빌드-리뷰-에스컬레이션 루프"
description = "빌더가 제출하면 리뷰어 풀에 work-stealing 분배, 거절 시 작성자 복귀, 정체 시 아키텍트 호출"
enabled = true
operator_authority = true

[[utilities]]
id = "release-join"
kind = "join"
slots = ["build", "qa", "docs"]

[[utilities]]
id = "review-gate"
kind = "gate"
gate = "approval_clear"

[[utilities]]
id = "verdict-switch"
kind = "switch"
branches = ["ok=verdict:approved", "fix=verdict:rejected"]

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
id = "stalled-to-architects"
from = "group:builders.out.stalled"
to = "group:architects.in.dispatch_one"
wake = "now"
when = "any"
exclude_actor = false

[[cables]]
id = "join-to-planners"
from = "utility:release-join.out.fire"
to = "group:planners.in.quorum:3"
wake = "at_tick"
when = "any"
exclude_actor = false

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

[[inserts]]
id = "schema-guard"
scope = "group:builders"
point = "before_tool:masc_transition"
addon = "run1/policy-worker:check_transition"
gate = "approval_clear"
```

- 잭 주소 문법은 정확히 1:1 로 닫힌 타입 `out_jack` / `in_jack` 에 대응한다.
  - `group:<id>.out.<port>`, `group:<id>.in.dispatch_one | route_owner | broadcast | quorum:<k>`
  - `keeper:<name>.out.<port>`, `keeper:<name>.in.inbox`
  - `addon:<run_id>/<installation_id>.out.<output_id> | out.action_completed:<action_id> | out.all` (`all` 은 `Out_all` 예약어, `action_completed:` 는 `Out_addon_action_completed` 예약 접두사; Add-on 출력 이름 `all` 및 빈 `<output_id>`/`<action_id>` 금지)
  - `addon:<run_id>/<installation_id>.in.refresh | in.act:<action_id>` (빈 `<action_id>` 금지)
  - `tool:<tool_name>.out.called | out.succeeded | out.failed | out.all` (출력 전용, `in.*` 금지; 빈 `<tool_name>` 금지)
  - `domain:tasks|goals|verifier|board.out.<port>` (출력 전용, `in.*` 금지)
  - `utility:<id>.in.slot:<slot> | in.trigger`, `utility:<id>.out.fire | out.branch:<branch>`
- `gate` 문자열 문법 (6종 닫힌 `gate_condition` 1:1 대응):
  - `true` (`Gate_const true`), `false` (`Gate_const false`), `approval_clear` (`Gate_approval_clear`), `group_has_idle:<group_id>` (`Gate_group_has_idle`), `goal_phase:<goal_id>=<phase>` (`Gate_goal_phase_is`), `not(<gate>)` (`Gate_not`), `all(<g1>,<g2>,...)` (`Gate_all`).
- `[[inserts]]` 필드 문법:
  - `scope`: `"all"` | `"group:<id>"` | `"keeper:<name>"`
  - `point`: `"before_turn"` | `"before_transition"` | `"before_tool"` | `"before_tool:<tool_name>"` | `"after_tool"` | `"after_tool:<tool_name>"`
  - `addon` (선택, bare 형식): `"<run_id>/<installation_id>:<tool_name>"` (`gate` 와 `addon` 중 최소 하나 필수)
  - `gate` (선택): 위 `gate` 문자열 문법. **`[[inserts]]` 가 비어 있지 않거나 `In_addon_act` (`addon:<run_id>/<installation_id>.in.act:<action_id>`) 케이블을 포함하면 `[patch].operator_authority = true` 가 필수다.**
- 모든 파일 쓰기는 서버만 수행하며(`RFC-0482`), Stage 1 은 `Fs_compat.save_file_atomic`(`lib/fs_compat/fs_compat.mli:602`)으로 원자 교체하고 Stage 2 운영 저장소는 기존 `lib/lane_addon/` 과 동일하게 strict 부모 디렉터리 fsync(`Fs_compat.save_file_atomic_strict`)를 사용한다.

### 7.3 2단계 권한 (`RFC-lane-declaration-operator-authority` 대칭)

| 호출자 | 일반 `Trigger` / `Group` / `Utility` / `in.refresh` 패치 생성·수정·삭제 | `[[inserts]]` 또는 `in.act:<action_id>` 포함 패치 저장 | `operator_authority = true` 지정 / 기존 보호 패치 수정·삭제 |
|---|---|---|---|
| `Keeper of string` | 허용 (`enabled`, `[[utilities]]`, `in.act` 없는 `[[cables]]`) | 거절 (`Operator_authority_required`) | 거절 (`Operator_authority_required` / `Protected_patch_immutable_by_keeper`) |
| `Operator` (`CanAdmin`) | 허용 | `in.act` 포함 패치는 허용 (**단 `operator_authority = true` 필수**, 미지정 시 `Invalid_schema` 로 거절). `[[inserts]]` 포함 패치는 Stage 3 실행기 전까지 `save_atomic` 이 거절한다(#58026) | 허용 |

- **우회 방지 (Option (a))**: `[[inserts]]` 가 비어 있지 않거나 `In_addon_act` (`in.act:<action_id>`) 케이블을 선언한 파일에 `operator_authority = false` 를 두면 `Patchbay_toml.parse_toml` (`Invalid_schema`), `Patchbay_toml.authorize_write`, GraphQL `Mutation.savePatch` 모두에서 거절하고 UI `isLocked` / `canConnectJacks` 도 잠근다. 또한 `is_protected` (`operator_authority = true || inserts <> [] || has_operator_authority_cable`) 가 참인 기존 패치에 대해 `authorize_write` / `authorize_delete` 는 `Keeper` 의 비활성화(`enabled = false`)·덮어쓰기·삭제를 모두 `Protected_patch_immutable_by_keeper` 로 차단한다.

### 7.4 GraphQL 계약과 Signal-Flow Eurorack 패치베이 UI (Zero-Bloat Task/Goal 원칙)

- **GraphQL 전용 API**: `RFC-a-client-asks-by-name-and-the-shape-is-written-once.md` 에 따라 새 API 는 REST 가 아니라 GraphQL 로만 노출한다(`RFC-keeper-group` D6 의 `/api/v1/groups` REST 경로를 대체; 기존 `schema.graphql:279-286,306` 의 `Query.keeperGroups` 를 파일 기반 그룹 모델로 확장).
  - `Query.patchbay`: `Patchbay_toml.scan_dir` 를 통해 등록된 `groups`, 활성 `patches`, 거부/미해소 오류(`refusedGroups`, `refusedPatches` — 오프라인 다중 패치 턴 없는 순환에 연루된 `enabled` 패치 격리 `reason = "invalid_graph"` 및 충돌 동료 `patch_id` 포함, `unresolvedKeepers`, `stateError`), 실시간 `joinProgress` (`[k/n]`), `groupInboxes` 대기 항목, `sampleHoldDigests`(케이블별 `lastDigest`), 최근 `Patch_stalled` 사건, 등록된 MCP 도구 포트(`availableTools`), 읽기 권한(`Lane_addon_runtime.filter_visible_declarations`)으로 걸러진 Lane Plugin 입출력·선언 액션 포트(`availableAddons`), Goal/Task 처리량 집계(`goalThroughput`)를 한 번에 반환한다.
  - `Mutation.savePatch(id, toml)` / `Mutation.deletePatch(id)`: 닫힌 결과 union(성공 / 유효성 오류 / 권한 거절 / 미존재)을 반환하며 2단계 권한 검사 + 단일 패치 `validate_graph` + (`enabled = true` 저장 및 `false -> true` 전환 시) 활성 동료 패치 전체와의 합 그래프 `Patchbay_first_class.validate_turnless_cycles` 통과 시 `<config_root>/patches/<id>.toml` 을 원자 저장한다. `enabled = false` 저장 및 `deletePatch` 는 간선만 줄이므로 합 그래프 순환 검사를 건너뛴다.
  - `Mutation.saveKeeperGroup(...)` / `Mutation.deleteKeeperGroup(id)`: `CanAdmin` 전용이며, 참조 중인 Keeper 가 남아 있으면 `GroupHasMembers` 로 삭제를 거절한다.
- **Signal-Flow Eurorack 패치베이 UI (`dashboard/src/workspaces/lanes/workflows-tab.ts` 및 패치베이 랙 뷰)**:
  - **3열 Eurorack 섀시 배치**: `Sources`(`Domain`, `Tools`, `Lane Plugins` `Out`) -> `Conditioning`(`Join`, `Gate`, `Switch`) -> `Voices & Actuators`(`Groups` 폴리포닉 4종 `In` + 구성원 idle/busy 마이크로 LED + `STEAL Q` + 피드백 `Out`, `Keepers` `in.inbox`, `Lane Plugins` `in.refresh`/`in.act:<action_id>`). 기존 대시보드 CSS 디자인 토큰을 사용해 **다크·라이트 테마** 모두에서 선명한 대비를 유지한다.
  - **후속 N-Bay 신호 단(Stage Bay) 확장**: 직렬 체인(`-a-b-c-d-e-`)과 다이아몬드 팬아웃·수직 스파인·팬인(`가 -- {a|b|c|d} -- 나`)을 개별 1급 모듈 카드로 배치하는 4단계 레이아웃 대수와 선택적 `[[bays]]` TOML 핀 문법은 [RFC-patchbay-stages-first-class-modules-across-bays.md](RFC-patchbay-stages-first-class-modules-across-bays.md) §4–§5 를 따른다.
  - **SVG Catenary Bezier 패치 케이블과 전기/오디오 신호 흐름** (`prefers-reduced-motion` 존중):
    - DOM 실측 잭 좌표 사이에 스팬 비례 처짐(slack/sag)을 갖는 SVG catenary Bezier 케이블, 양단 플러그 칼라, 호버/선택 시 장력 리프트(tension lift)와 비선택 케이블 디밍, 클릭-투-패치(arming 시 호환 `In` 잭 점등 + 비호환 잭 디밍 + 고스트 러버밴드 와이어)를 렌더링한다.
    - **`Trigger` 케이블**: 활성 리비전 전파 또는 `Out` 잭 `PULSE` 테스트 발화 시 `Out -> In` 으로 이동하는 **발광 전압 펄스(traveling voltage pulse) + 양단 잭 링 플래시**. `Switch`/`Gate`/`Join` 을 거쳐 순환 보호 하에 다중 홉 파동으로 전파된다.
    - **`Gate` 케이블**: 조건이 열린(`true`) 동안 **일정한 정상 상태 캐리어 글로우(steady carrier glow)**, 닫힌(`false`) 동안 **감쇠된 점선 와이어(muted dashed wire)**.
    - **`Join [k/n]` 유틸리티**: 슬롯 도착 현황을 표시하는 **단계형 하드웨어 LED 미터(stepped hardware LED meter)**(예: `[■■□] 2/3`)와 마지막 슬롯 충족 시 `out.fire` 펄스 방출.
    - **`Stalled` (`out.stalled`) 케이블**: Sample & Hold 억제 시 **호박색(amber) 장애 펄스(fault pulse)**.
  - **최소 텍스트 하드웨어 페이스플레이트 원칙 (Zero-Bloat UI)**:
    - 장황한 설명 문단, 중복 도움말 문구, 과도한 온보딩·경고 배너를 제거한다.
    - 모듈·잭·인라인 케이블 편집 스트립에는 간결한 하드웨어 페이스플레이트 라벨(`OUT`, `IN`, `TAP`, `INS`, `NOW`, `TICK`, `CARRY`, `Q:k`, `2/3`, `IDLE`, `STEAL Q`, `STALL`, `PULSE`, `LOCK`)만 사용하고, 상세 맥락과 접근성 텍스트는 네이티브 `title` / `aria-label` 툴팁으로 제공한다.
    - 케이블이 0개여도 안내문 벽 대신 즉시 꽂을 수 있는 6종 모듈 페이스플레이트를 그대로 표시하며, 비-관리자의 보호 패치(`operator_authority = true`)는 `LOCK` 배지 기반 읽기 전용으로 조용히 노출한다.
  - **상단 Goal/Task 효율 스트립 (Task/Goal Throughput Principle)**:
    - 모든 패치는 시각적 장식이 아니라 **활성 Goal 완수와 idle Keeper 보이스 활용**에 엄격히 종속된다.
    - 랙 최상단에 컴팩트한 **Goal/Task 효율 스트립**을 고정해 Goal 필터 칩과 수치 계기판(`GOALS`, `CABLES`, `IDLE/BUSY`, `STEAL Q`, `STALLED`, 패치 선택·토글·저장)을 배치하고, 모든 배선을 활성 Goal 진행률·idle 보이스 배분·work-stealing 큐 깊이·정체 건수와 직접 연결한다.

### 7.5 `lane-subscriptions.toml` 흡수 및 삭제

- Stage 6 에서 `lib/lane_addon/lane_addon_subscription.{ml,mli}`, `lib/server/server_lane_subscription_wake.{ml,mli}`, `<config_root>/lane-subscriptions.toml`, `dashboard/src/workspaces/runtime/addon-subscriptions.ts` 를 삭제한다.
- 삭제 전, 기존 구독이 제공하던 **깨우기 배선**은 패치베이 케이블(`addon:<run>/<inst>.out.<output> -> keeper:<name>.in.inbox`)로 대체하고, **영속 per-Keeper `Read`/`Acknowledge` 커서 영수증**(`masc_lane_updates`, `lane_addon_subscription.mli:6-12,26`)과 프롬프트 계층(`Keeper_context_layers.Lane_updates`, `lib/keeper/keeper_unified_prompt.ml:1918`)은 패치베이 `Payload_ref` 전달 영수증으로 이관한다.
- 미출시 제품이므로 이중 경로·마이그레이션 레이어·deprecated 표기를 남기지 않는다(`docs/constitution.xml:417-424` `legacy_residue`).

## 8. 단계와 확인 (Stages 1–6 Native Stacks)

| 단계 | 범위 (Native Stack) | 추가 | 삭제 / 대체 | 확인 방법 |
|---|---|---|---|---|
| **Stage 1** | 순수 코어 라이브러리 (`masc.patchbay`, 6종 모듈 우주) | `lib/patchbay/` (`Keeper_group_config`, `Patchbay_signal` [`Mod_tool`, `Out_tool_called/succeeded/failed`, `Out_addon_action_completed`, `In_addon_refresh`, `In_addon_act`, `Tool_succeeded/failed`, `Addon_action_completed`, `Turnless_async_cycle`, `Conflicting_tool_filter`, Tarjan SCC `Patchbay_first_class.validate_turnless_cycles` 포함], `Patchbay_toml` [`has_operator_authority_cable`, `scan_dir` 포함], `Patchbay_engine` [`act_authority = Operator_declared`, `Trigger_addon_refresh`, `Trigger_addon_act` + 결정적 `request_id` + `step_trigger` 합 그래프 심층 방어 + Add-on Sample & Hold 포함]), `test/test_patchbay_core.ml` | 없음 (기존 OCaml 모듈 수정 0건) | `test_patchbay_core` 단위/종단 시험: slug·strict TOML 왕복(`tool:`, `addon:...in.refresh`/`in.act:`/`out.action_completed:` 포함), `Mod_tool` 출력 전용 거절, `Conflicting_tool_filter` (`tool:<a>` + `when = "tool:<b>"` 불일치 거절), 정적 순환 검증(단일 패치 `Utility` 0-delay `Combinational_utility_cycle` 및 턴 없는 `addon -> gate -> addon` `Turnless_async_cycle` 거절 vs `addon -> group -> gate -> addon` 허용, 다중 패치 합 그래프 `Patchbay_first_class.validate_turnless_cycles` 의 `P1: a -> b` + `P2: b -> a` 및 3-패치 순환 거절 vs 동명 `utility` 격리·`group` 경유 허용), `save_atomic` 의 `enabled = true` 저장/`false -> true` 전환 시 충돌 동료 `patch_id` 명시 거절 및 `enabled = false` 우회, `scan_dir` 부팅 격리(무관 패치 활성 유지), `step_trigger` 순환 패치 심층 방어 제외, 2단계 권한(`parse_toml` 의 `[[inserts]]` 및 `in.act` 미선언 `operator_authority = false` 거절, `authorize_write` / `save_atomic` 의 `Keeper` `in.act` 저장·수정·삭제 거절), `Trigger_addon_act` 메타데이터(`authority = Operator_declared`)·결정적 `request_id` 왕복, `Patch_stalled` 의 `out.all` 제외(`out_port_matches_fact Out_all Patch_stalled = false`, `Out_stalled` 전용) 및 `step_trigger` `stalled_only = true` / `allow_stall_route = false` 재진입 격리, `Filter_tool_name` 3종 tool fact 매칭, 4종 폴리포닉 Group In 잭 + work-stealing drain, Sample & Hold 케이블 발화(Add-on 실행 포함)·턴 종료 이중 검사(`rev1->rev2` 전진 vs `rev2->rev2` `out.stalled`), 3-슬롯 `Join` 장벽, JSON 상태 왕복 |
| **Stage 2** | 런타임 영속 저장 + `Tap Out` / Add-on 실행 배선 | `<config_root>/groups/`, `<config_root>/patches/` 부팅 로더, `patchbay-state.json` 영속화(`save_file_atomic_strict`, 리비전 이력 집합 및 `(request_id, target_incarnation)` 디스패치 영수증 포함), `Keeper_event_queue` 패치베이 `stimulus_payload` 및 `Masc_domain.task_status`/`Goal_phase.t`/`Board_post_published`/`Quorum_settled` 연결, `Workspace_hooks` / `Keeper_reaction_ledger` / MCP 도구(`Tool_called/succeeded/failed`) / Add-on 출력 커밋·액션 완료(`Addon_action_completed`) -> `step_trigger` 연결, `Trigger_addon_refresh` / `Trigger_addon_act` 의 `Operator_configuration` 권한 `masc_lane_act` 디스패치(표준 JSON `action` 본문 `action_schema` 검증, live attached 워커 0개/2개 이상 시 영수증 미저장 fail-closed, 기존 `request_id` 에 새 incarnation 치환 금지, `tool:masc_lane_act.out.*` 합성 발행 안 함), `Member_idle` 시 `drain_group_on_member_idle` | 정적 단일콜백 `Atomic.t` 팬아웃 한계 및 Stage 1 임시 문자열 상태 필드 해소 | 통합 시험: `builders` 제출 -> `reviewers` idle 1명만 wake -> 거절 -> 작성자 sticky wake -> 무변경 재제출/종료 시 `architects` 에 `Patch_stalled` 도착; `tool:masc_transition.out.succeeded` -> `addon.in.refresh` 및 `verdict_approved` -> `addon.in.act:<action>` -> `out.action_completed:<action>` 왕복; `request_id` 영수증 재시작 멱등성 및 0/≥2 워커·unknown outcome 시 fail-closed/incarnation 비치환 |
| **Stage 3** | 동기 `Insert (Send/Return)` 훅 + MCP 도구 | `Before_turn` / `Before_tool` / `After_tool` / `Before_transition` 경계에 결정적 `Gate` + Add-on MCP 핸들러 삽입, Keeper/Operator 용 `masc_patch_*` MCP 도구(2단계 권한 적용) | 없음 | `save_atomic` 의 `[[inserts]]` 저장 거절(#58026)을 풀고 랙의 「중간 훅」 메뉴를 다시 켠다. 권한·교착 시험: Keeper 의 `[[inserts]]` 저장·보호 패치 비활성화/삭제 거절, `gate`+`addon` 선행 조건, `Insert_refuse` / `Insert_inject_context` / `Insert_require_approval` 결정적 동작 |
| **Stage 4** | GraphQL `Query.patchbay` / `Mutation.savePatch` / `deletePatch` + Group CRUD | `Query.keeperGroups` 파일 기반 확장 + `Query.patchbay`(`availableTools`, 읽기 권한 필터링된 `availableAddons`, `scan_dir` 격리 `refusedPatches`, `goalThroughput` 포함) / 닫힌 union `Mutation` 리졸버(`savePatch`, `deletePatch`, `saveKeeperGroup`, `deleteKeeperGroup`), `Keeper` 프롬프트 `Group_instructions` 블록(`RFC-keeper-group` D4~D5 포함) | `keeper.group` 임시 문자열 태그 경로 정리 | `test_graphql_api` 스키마·권한(`Mutation.savePatch` 의 `Keeper` `in.act` 거절, `availableAddons` 가시성 필터)·다중 패치 순환(`P1: a -> b`, `P2: b -> a` `savePatch` 거절/`enabled = false` 저장/`false -> true` 전환 거절/`refusedPatches` 오프라인 격리)·에러 코드·GET mutation 거부 시험, 프롬프트 digest 시험 |
| **Stage 5** | 대시보드 `Lanes` Signal-Flow Eurorack 패치베이 UI + TUI 관측 뷰 | Relay fragment 기반 6종 모듈 3열 랙, SVG catenary Bezier 케이블(`Trigger` 전압 펄스/`PULSE`, `Gate` 캐리어 글로우/점선, `Join [k/n]` 단계형 LED 미터, `Stalled` 호박색 장애 펄스), 최소 텍스트 하드웨어 페이스플레이트 라벨, 상단 Goal/Task 효율 스트립, Group 관리 UI | `lib/masc_tui/` 에 남은 `"Other"` / `"ungrouped"` 임시 그룹 표시 제거(대시보드 `'General'` 은 `dashboard/src/lib/keeper-group.ts:8-11` 에서 이미 제거됨) 및 `Lanes` 중복 설명 텍스트 정리 | `relay:check`, `typecheck`, `check:unreached`, `lint`, `build`, `vitest`, Playwright 다크/라이트 시각 검증 및 케이블 연결 E2E |
| **Stage 6** | 레거시 구독 삭제 | 패치베이 `Payload_ref` `Read`/`Acknowledge` 영수증 + 프롬프트 계층 | `lane-subscriptions.toml`, `lib/lane_addon/lane_addon_subscription.{ml,mli}`, `lib/server/server_lane_subscription_wake.{ml,mli}`, `dashboard/src/workspaces/runtime/addon-subscriptions.ts` 전면 제거 | `rg "lane-subscriptions\|Lane_addon_subscription"` 0건 + 전체 CI 통과 |
