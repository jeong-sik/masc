---
rfc: "a-patch-cable-connects-named-jacks-across-modules"
title: "패치 케이블이 모듈의 이름 있는 잭을 잇고 그룹 사이를 깨운다"
status: Draft
created: 2026-12-07
updated: 2026-12-07
author: jeong-sik
related: ["keeper-group-is-a-config-file-that-names-its-goals", "lane-patch-feedback", "keeper-reaction-and-queue", "lane-declaration-operator-authority", "a-client-asks-by-name-and-the-shape-is-written-once", "0482"]
---

# RFC a-patch-cable-connects-named-jacks-across-modules: 패치 케이블이 모듈의 이름 있는 잭을 잇고 그룹 사이를 깨운다

- 상태: **초안.** 2026-12-07 설계 인터뷰(`/grill-me`)에서 8개 핵심 결정과 6단계 롤아웃 순서를 운영자와 확정했다.
- 코드 좌표는 `origin/main` `0383298e759` 에서 읽었다.
- 이 RFC 는 `RFC-keeper-group-is-a-config-file-that-names-its-goals.md` 의 D1~D5(단일 그룹 소속, `<config_root>/groups/<id>.toml`, Goal 무소유, 프롬프트 블록)와 D6 의 권한·삭제 가드(`CanAdmin`, 구성원 존재 시 409 거절)를 유지하면서, D6 의 API 전송 경로를 GraphQL 로 정렬하고 D7 의 「실행 순서·대기 없음」 및 §7 의 「그룹 사이의 메시지 경로」를 **모듈러 패치베이의 Group In/Out 잭과 폴리포닉 분배 계약**으로 개정한다. (Stage 1 에서는 기존 모듈과 충돌을 피하기 위해 `lib/types/keeper_group.ml(i)` 대신 독립 라이브러리 `lib/patchbay/keeper_group_config.ml(i)` 로 시작한다.)

## 0. 요약

- 지금 MASC 의 훅(hook)·구독·그룹은 **흩어진 정적 배선**이다. 네 층(부팅 시 고정되는 `Atomic.t` Workspace 콜백, 관찰 전용 Agent Core 훅, Add-on 도구 스키마 검사 훅, Keeper 내부 하드코딩 도구 훅)이 따로 놀고, Add-on 간 배선(`Lane_addon_runtime.depends_on`)은 단일 `run_id` 안에 갇혀 있으며, `lane-subscriptions.toml` 은 Add-on 출력과 단일 named `keeper_name` 을 `wake : bool` 로만 잇는다. 그룹은 아직 이름표일 뿐 입력·출력 잭이 없다.
- 이 RFC 는 모듈러 신스(Eurorack)의 패치베이 모델을 MASC 의 도메인 계약과 헌법(`docs/constitution.xml`)에 맞춰 통합한다.
  1. **통합 모듈 우주(Module Universe)**: `Keeper`, `Group`, `Addon`, `Domain(Tasks/Goals/Verifier/Artifacts/Board)`, `Utility(Join/Gate/Switch)` 다섯 종류가 모두 이름 있는 `Out`/`In` 잭을 가진 1급 모듈이다. Keeper 로 들어가는 자극은 별도 큐를 만들지 않고 기존 `Keeper_event_queue` 와 `Keeper_reaction_ledger` 위에 실린다.
  2. **3종 닫힌 신호 규격**: `Trigger`(펄스 사건), `Gate`(지속 불리언 조건), `Payload_ref`(원문 산문이 아닌 불변 ID + `revision_digest` 포인터). 모든 `Trigger Out` 은 모든 `Trigger In` 에 꽂을 수 있으며, 저장·부팅 시점에 필수 `payload_ref_kind` 호환성과 0-delay 조합 루프를 정적 검사한다.
  3. **중간 Hooks 의 이분화 (`Tap Out` vs `Insert / Send-Return`)**: 비동기 1:N 팬아웃(`Tap Out`)과 턴 중간 동기 개입(`Insert`: `Before_turn`, `Before_tool`, `After_tool`, `Before_transition`)을 분리한다. 동기 `Insert` 는 **결정적 `Gate` 규칙과 유계 Add-on MCP 워커만** 허용하고, 다른 LLM Keeper 턴을 기다리며 파이버를 멈추는 배선은 금지한다.
  4. **Group 1급 모듈과 폴리포닉 4종 In 잭**: 한 Keeper 는 최대 한 그룹에 속한다(`keeper.group` -> `<config_root>/groups/<id>.toml`). 여러 팀에 걸치는 흐름은 Y-분배 케이블로 짠다. 그룹 입력은 `in.dispatch_one`(영속 Group Work-stealing Inbox + `exclude_actor` 자기리뷰 방지), `in.route_owner`, `in.broadcast`, `in.quorum:<k>` 네 가지다.
  5. **피드백 루프와 Sample & Hold 리비전 전진 법칙**: `Trigger` 케이블의 순환(`A -> B -> A`)은 **숫자 홉 상한 없이 허용**한다(`docs/constitution.xml:373-396` `magic_number` / `budget_gate` 준수). 다운스트림 턴이 **새 `revision_digest` 를 커밋한 경우에만** 루프가 전진하며, 리비전이 늘지 않으면 재발화를 억제하고 `out.stalled` 로 자동 탈출한다.
  6. **내장 유틸 모듈 + 2단계 권한 TOML**: 짧은 속성(`wake`, `when`, `exclude_actor`)은 `[[cables]]` 에 두고, 상태가 있는 다중 배선(`Join`, `Gate`, `Switch`)은 `[[utilities]]` 모듈로 올려 관측 가능한 진행률(`Join [k/n]`)을 제공한다. 패치 파일 `<config_root>/patches/<id>.toml` 은 서버만 쓴다(`RFC-0482`). Keeper 는 일반 Trigger/Group/Utility 패치를 동적으로 저장할 수 있고, `[[inserts]]` 배선과 `operator_authority = true` 패치 변경·삭제는 Operator(`CanAdmin`)만 가능하다.
  7. **레거시 흡수 및 GraphQL·UI 통합**: `lane-subscriptions.toml` 과 `Lane_addon_subscription` 을 패치베이로 흡수·삭제하고(`docs/constitution.xml:417-424` `legacy_residue`), GraphQL(`Query.patchbay`, `Mutation.savePatch`, `Mutation.deletePatch`)과 대시보드 `Lanes` 의 인터랙티브 패치베이 UI 로 노출한다.

## 1. 지금 코드의 세 가지 단절

### 1.1 훅이 네 층에 흩어져 있고 런타임에 꽂고 뺄 수 없다

| 층 | 현재 위치 | 형태와 한계 |
|---|---|---|
| Workspace 라이프사이클 훅 | `lib/workspace/workspace_hooks.mli:1-106` | `observe_task_transition_fn`, `on_goal_projection_mutation_fn`, `on_workspace_message_mutation_fn` 등이 `Atomic.t` 단일 함수 참조다. 부팅 시 정적 배선으로 한 개만 덮어쓰며, 1:N 팬아웃·필터·저장 가능한 배선표가 없다. |
| Agent Core / Keeper 훅 | `lib/keeper/keeper_hooks_agent_core.mli:1-10` | `Agent_core.Hooks` 콜백을 MASC 비용·메트릭·도구 타이밍 기록에 연결한다. 문서에 명시된 대로 **실행 결정을 내리지 않는 관찰 전용** 브리지다(`without making an execution decision`). |
| Add-on 도구 미들웨어 훅 | `lib/lane_addon/lane_addon_tool_hooks.mli:1-19` | `Validate_input \| Validate_output` 두 가지 불변 스키마 검사만 제공한다. 도구 인자/결과 기반 컨텍스트 주입·승인 요구·다른 모듈 트리거로 확장되지 않는다. |
| Keeper 도구 실행 훅 | `lib/keeper/keeper_run_tools_hooks.ml` | Keeper 런타임 내부 코드에 하드코딩된 연결로, 운영자나 Keeper 가 선언 파일로 조회·재배선할 수 없다. |

### 1.2 Add-on 랙과 구독이 `run_id` 와 1:1 Keeper 단위에 갇혀 있다

- Add-on 랙 모델(`dashboard/src/workspaces/runtime/addon-rack.ts:1-8,22,43`)은 `run_id` 하나 안에서만 `lane_output` 입력을 연결한다(`Lane_addon_runtime.depends_on`). Add-on 간 배선도 비순환 관측 갱신에 한정된다.
- Keeper 구독(`lib/lane_addon/lane_addon_subscription.mli:13-19`, 저장 파일 `<config_root>/lane-subscriptions.toml` — `lib/lane_addon/lane_addon_subscription.ml:86`)은 `(keeper_name, run_id, installation_id, output_id, wake : bool)` 5-튜플이다.
  - `wake` 가 `bool` 뿐이라 `Now` / `At_tick` / `Carry` 깨우기 정책을 표현하지 못한다.
  - 대상이 항상 **특정 Keeper 1명**(`keeper_name`)이라 그룹 풀 분배나 idle 워커 work-stealing 이 불가능하다.
  - 생산자가 항상 Add-on `output_id` 라 Task 제출, 검증 거절, Goal 단계 전이, Keeper 턴 종료 같은 도메인 사건을 같은 패치 문법으로 꽂을 수 없다.

### 1.3 무분별한 깨우기 비용과 그룹 간 트리거 부재

- `RFC-keeper-reaction-and-queue.md:14,19-20,67` 의 운영 실측(2026-11-21 11:00~24:00 KST, 13시간)에서 Keeper 17개가 **3,419번의 턴**을 열었고 Claude Code 문맥 토큰 **20.7억**을 소비했다(예약 43%, Board 31%, Keeper 채팅 15%, 주기 9%).
- Board 브로드캐스트나 주기 폴링에 의존해 「빌더가 끝내면 리뷰어 중 한 명만 깨고, 거절되면 작성자에게만 되돌린다」 같은 팀 간 협업을 흉내 내면 관련 없는 Keeper 까지 깨어나거나(토큰 낭비), 다음 주기까지 방치된다(지연 증가).
- 한편 `RFC-keeper-group-is-a-config-file-that-names-its-goals.md` 는 그룹을 `.masc/config/groups/<id>.toml` 로 올리는 D1~D6 을 정했지만 개정 전 D7(`:154-158`)과 §7(`:188-192`)에서 실행 순서·대기와 그룹 간 메시지 경로를 범위 밖으로 두었다(개정 후 D7 `:154-160`). 그 결과 팀(그룹)을 1급 모듈로 꽂아 쓰는 표준 경로가 비어 있다.

## 2. 모듈 우주 (Module Universe)

패치베이에 올라가는 모든 대상은 닫힌 합타입 `module_addr` 로 식별된다(`docs/constitution.xml:195-199` `closed_sum_over_string`).

| 모듈 종류 | 주소 형식 | 대표 `Out` 잭 | 대표 `In` 잭 |
|---|---|---|---|
| `Keeper` | `keeper:<name>` | `out.turn_closed`, `out.task_submitted`, `out.verdict_approved`, `out.verdict_rejected`, `out.artifact_published`, `out.stalled`, `out.all` | `in.inbox` |
| `Group` | `group:<id>` | 구성원 사건 집계(`out.task_submitted`, `out.verdict_approved`, `out.verdict_rejected`, `out.artifact_published`, `out.turn_closed`, `out.all`) + 그룹 자체 사건(`out.all_idle`, `out.stalled`) | `in.dispatch_one`, `in.route_owner`, `in.broadcast`, `in.quorum:<k>` |
| `Addon` | `addon:<run_id>/<installation_id>` | `out.<output_id>`, `out.all` (`all` 은 와일드카드 예약 포트) | (Stage 2+ 에서 Add-on refresh/action 입력 잭 확장; Stage 1 에서는 생산자 + `Insert` 핸들러로 참여) |
| `Domain` | `domain:tasks \| goals \| verifier \| artifacts \| board` | `out.task_submitted`, `out.verdict_approved`, `out.verdict_rejected`, `out.artifact_published`, `out.all` | 없음 (도메인 상태 변경은 기존 소유 경로와 권한으로만 수행) |
| `Utility` | `utility:<id>` | `out.fire`, `out.branch:<name>` | `in.slot:<name>`, `in.trigger` |

### 기존 큐·원장 재사용 원칙

- 패치베이는 **두 번째 per-Keeper 큐를 만들지 않는다.**
- Keeper 에게 최종 전달되는 `Wake_keeper` 효과는 기존 `Keeper_event_queue`(`lib/keeper_runtime/keeper_event_queue.mli:1-16`, `lib/keeper/keeper_registry_event_queue.mli:1-8`)에 적재되고, 자극·반응 인과는 `Keeper_reaction_ledger`(`lib/keeper/keeper_reaction_ledger.mli:1-40`)에 기록된다.
  - `origin/main` `0383298e759` 기준 `Keeper_event_queue.stimulus` 는 `{ post_id; urgency; arrived_at; payload }` 만 가지며 `Now | At_tick | Carry` 는 `Keeper_stimulus_wake_policy` (`lib/keeper/keeper_stimulus_wake_policy.mli:30-33`)에서 평가한다. 따라서 **Stage 2** 에서 패치베이 전용 `stimulus_payload`/`stimulus_kind` variant 와 영속 `wake_mode` 필드를 기존 큐에 추가한다.
- 패치베이가 자체 영속 상태로 관리하는 것은 **단일 Keeper 에 귀속되지 않는 네 가지 상태**뿐이다.
  1. `join_arrivals`: `(utility_id, subject_key)` 별 도착한 슬롯과 봉투
  2. `sample_hold_digests`: `(cable_id, subject_key)` 별 마지막 전달 리비전 다이제스트
  3. `group_rr_cursor`: 그룹별 round-robin 커서
  4. `group_inboxes`: 모든 적격 구성원이 `Member_busy` 일 때 보관하는 그룹 단위 work-stealing 대기열

## 3. 3종 표준 신호 규격 (Trigger / Gate / Payload_ref)

모듈러 신스가 1V/Oct·Gate·Trigger 세 가지 전압 약속만으로 서로 다른 제조사의 모듈을 잇듯, MASC 패치베이는 **세 가지 닫힌 신호 타입**만 정의한다.

```ocaml
type payload_ref_kind =
  | Task_ref
  | Goal_ref
  | Verification_ref
  | Artifact_ref
  | Addon_output_ref
  | Board_post_ref
  | Turn_receipt_ref

type payload_ref = {
  kind : payload_ref_kind;
  id : string;
  revision_digest : string;
}

type verdict =
  | Verdict_approved
  | Verdict_rejected

type domain_source =
  | Domain_tasks
  | Domain_goals
  | Domain_verifier
  | Domain_artifacts
  | Domain_board

type module_addr =
  | Mod_keeper of string
  | Mod_group of Keeper_group_config.id
  | Mod_addon of { run_id : string; installation_id : string }
  | Mod_domain of domain_source
  | Mod_utility of string

type trigger_fact =
  | Turn_opened
  | Tool_called of { tool_name : string }
  | Turn_closed
  | Task_submitted
  | Task_transitioned of { to_status : string }
  | Goal_phase_changed of { to_phase : string }
  | Verification_verdict of verdict
  | Artifact_published
  | Addon_output_committed of { output_id : string }
  | Group_all_idle
  | Patch_stalled
  | Barrier_released
  | Quorum_settled
```

- **Stage 1 코어 분리 메모**: `Task_transitioned.to_status`, `Goal_phase_changed.to_phase`, `Gate_goal_phase_is.phase` 는 Stage 1 독립 라이브러리(`masc.patchbay`, 기존 모듈 의존 0건) 단계에서 임시 문자열 필드로 두고, **Stage 2** 런타임 연결 시 기존 닫힌 타입(`Masc_domain.task_status`, `Goal_phase.t`)으로 교체해 `closed_sum_over_string` (`docs/constitution.xml:195-199`)을 종단까지 맞춘다.
- `domain:board` 사건(`Board_post_ref`)은 Stage 2 에서 `Keeper_reaction_ledger.Board_signal` 어댑터와 함께 전용 `Board_post_published` variant 로 연결하며, `Quorum_settled` 역시 Stage 2 의 `k` 명 응답 집계기에서 발행한다(Stage 1 의 `in.quorum:<k>` 는 `k` 명의 `Wake_keeper` 발행 또는 `Quorum_understaffed` 보고까지 담당).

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
  | Gate_goal_phase_is of { goal_id : string; phase : string }
  | Gate_group_has_idle of Keeper_group_config.id
  | Gate_approval_clear
  | Gate_all of gate_condition list
  | Gate_not of gate_condition
```

### 신호 불변식

1. **원문 금지, 불변 포인터 전용(`Payload_ref`)**: 케이블 위에는 자유 산문이나 원본 문서 본문을 싣지 않는다. `kind`, `id`, `revision_digest` 세 값만 흘린다. 수신 Keeper 는 자신의 읽기 권한으로 최신이 아닌 **정확히 지목된 리비전**을 읽는다(`RFC-lane-patch-feedback` §3 계승).
2. **범용 `Trigger` 호환 + 정적 `payload_ref_kind` 검증**: 어떤 `Trigger Out` 이든 어떤 `Trigger In` 에 꽂을 수 있다. 단, 저장·부팅 시 `Patchbay_signal.validate_graph` 가 다음을 검사하고 위반 시 거절한다.
   - `produced_ref_kinds from_jack.port` 와 `required_ref_kinds to_jack.port` 및 `Filter_has_ref` 가 보장상 서로소(incompatible disjoint)이면 거절한다.
   - `In_group_quorum k` 는 `k >= 1` 이어야 한다.
   - `Out_addon_output ""`, `In_utility_slot ""`, `Out_switch_branch ""` 등 빈 식별자를 거절한다.
   - 선언되지 않은 `utility:<id>`, 없는 `Join` 슬롯, 없는 `Switch` 분기를 거절한다.
3. **모르는 문자열 거절(`strict_parse_no_default`)**: `docs/constitution.xml:201-205` 에 따라 패치·그룹 TOML 의 알 수 없는 키, 잘못된 잭 접두사, 알 수 없는 포트 이름은 기본값으로 누르지 않고 파싱 오류로 거절한다.

## 4. 중간 Hooks: `Tap Out` vs `Insert (Send/Return)`

사용자가 「중간중간 훅처럼 연결할 수 있는가」라고 물을 때 실제로는 **서로 다른 두 실행 모델**이 섞여 있다. 신스 믹서의 **Aux/Tap Out** 과 **Insert(Send/Return)** 로 명확히 가른다.

### 4.1 `Tap Out` (비동기 1:N 팬아웃)

- 턴 시작/종료, 도구 호출 완료, Task 제출, 검증 판정, Add-on 출력 커밋 등 **이미 커밋된 사건**을 복제해 0개, 1개, N개의 케이블로 보낸다.
- 원래 실행 중인 Keeper 턴이나 도메인 전이를 **절대 기다리지 않으며**, 수신 쪽 실패가 생산자 커밋을 되돌리지 않는다.
- LLM Keeper <-> LLM Keeper, Group <-> Group 협업은 **항상 `Tap Out` 케이블**로만 잇는다.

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

- `Insert` 는 실행 경계 직전/직후에 동기적으로 평가되어 진행·근거 주입·거절·승인 요구 중 하나를 돌려준다.
- **교착 방지 불변식**: 동기 `Insert` 핸들러로는 **결정적 `Gate` 조건** 및/또는 **유계 Add-on MCP 워커(`handler_addon`)** 만 허용한다(최소 하나 필수). 실행 중인 Keeper 턴의 Eio 파이버를 멈춘 채 **다른 LLM Keeper 의 턴 완료를 기다리는 배선은 타입 수준에서 불가능**하다.
  - 조합 의미: `gate` 만 있으면 `true -> Insert_continue`, `false -> Insert_refuse`. `addon` 만 있으면 워커가 네 `insert_decision` 중 하나를 돌려준다. **둘 다 지정하면** `gate` 가 빠른 선행 조건(precondition)으로 먼저 평가되어 `false` 면 워커를 부르지 않고 즉시 `Insert_refuse` 하고, `true` 일 때만 `addon` 워커를 호출한다.
  - 이유: `Keeper A (Before_tool) -> Keeper B -> Keeper A` 상호 대기 교착과 provider 호출 중 파일 락/턴 점유 장기화를 원천 차단한다.
  - 기존 `Lane_addon_tool_hooks`(`Validate_input | Validate_output`)는 `Before_tool` / `After_tool` 의 특수 사례로 공존·연동한다.
- **`Insert` 권한**: `[[inserts]]` 는 실행 경로를 거절하거나 컨텍스트를 주입할 수 있으므로 **`[[inserts]]` 를 포함한 모든 패치는 반드시 `operator_authority = true` 를 선언해야 하며**, 저장·로드 시점 모두에서 이를 강제한다. Operator(`CanAdmin`)만 작성·수정·삭제할 수 있다(§7.3).

## 5. Group 1급 모듈과 폴리포닉 4종 In 잭

### 5.1 단일 그룹 소속 유지 (D1~D5 + D6 가드 보존, D6 전송·D7 개정)

- 그룹 설정 파일은 `<config_root>/groups/<id>.toml` 이다(`id` 는 `[a-z0-9]+(-[a-z0-9]+)*`, 최대 64자, 파일 안에 `id` 키 금지).
- **1 Keeper = 최대 1 Group** 원칙을 유지한다(`keeper.group` 단일 참조). 한 Keeper 가 여러 팀 일을 함께 받아야 할 때는 다중 소속을 만들지 않고 **Y-분배 패치 케이블(`Mult` / `Switch`)** 로 필요한 사건만 복제한다.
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

- **구성원 집계 출력**: 그룹 구성원이 발생시킨 `out.task_submitted`, `out.verdict_approved`, `out.verdict_rejected`, `out.artifact_published`, `out.turn_closed`, `out.all` 을 그룹 잭 `group:<id>.out.*` 로 내보낸다.
- **그룹 고유 출력**:
  - `out.all_idle`: 그룹의 모든 구성원이 `Member_idle` 이 되고 `group_inboxes[group_id]` 도 비었을 때 `Group_all_idle` 발행.
  - `out.stalled`: Sample & Hold 리비전 전진 검사(§6)에서 그룹 내 턴이 새 리비전 없이 끝났을 때 `Patch_stalled` 발행.

## 6. 피드백 루프와 Sample & Hold 리비전 전진 법칙

`builders -> reviewers -> builders` 같은 검수-수정 루프는 팀 협업의 핵심이다. 동시에 무한 진동을 막겠다고 `max_hops = 5` 같은 숫자 상한을 넣으면 헌법의 `magic_number`(`docs/constitution.xml:373-381`)와 `budget_gate`(`:389-396`)를 정면으로 어긴다.

### 6.1 허용 순환 vs 금지 순환

- **금지 (저장 시 거절)**: `Keeper` 나 `Group` 의 커밋된 턴 경계를 거치지 않는 **0-delay 조합 순환**(`Utility -> Utility -> Utility`, `Gate` 순환, `Insert` 순환). 아날로그/디지털 신스의 0-샘플 피드백 루프와 동일하게 `Patchbay_signal.validate_graph` 가 DFS 3-색 검사로 정적 거절한다.
- **허용 (런타임 Sample & Hold 규율)**: `Mod_keeper` 또는 `Mod_group` 을 하나 이상 지나 커밋된 사건으로 이어지는 `Trigger` 케이블 순환.

### 6.2 Sample & Hold 전진 조건 (이중 지점 검사)

`builders -> reviewers -> builders` 루프에서 `builders` 가 `Task_ref(d1)` 을 제출하고 `reviewers` 가 `Verification_ref(dv1)` 로 거절한 뒤 `builders` 가 **수정 없이 같은 `Task_ref(d1)` 을 재제출**하면, 직전 턴 입력(`dv1`)과 출력(`d1`)만 단순 비교해서는 `d1 <> dv1` 이 되어 루프가 멈추지 않는다. 또한 `Tap Out` 은 턴 도중 커밋 시점에 즉시 발화한다. 이를 막기 위해 Sample & Hold 는 **케이블 발화 시점**과 **턴 종료 시점** 두 곳에서 검사한다.

1. **케이블 발화 시점(`step_trigger`, per-cable Sample & Hold)**:
   - 비-`Patch_stalled` 사건이 케이블 `cable_id` 로 `subject_key` 에 전달되려 할 때, 봉투의 대표 `revision_digest`(첨부된 `refs` 의 `kind:id@revision_digest` 정렬·중복제거 결합; `refs` 가 비면 `event:<event_id>`)를 `sample_hold_digests[(cable_id, subject_key)]` 와 대조한다. (여러 패치를 함께 로드할 때 케이블 충돌을 막기 위해 `cable_id` 는 패치 집합 내 고유 ID 또는 `<patch_id>/<cable_id>` 로 식별한다.)
   - **동일한 `revision_digest` 가 이미 그 케이블로 전달된 적 있으면** 중복 전달을 즉시 억제하고 생산자(`envelope.source`)의 **`out.stalled`** 잭으로 `Patch_stalled` 파생 봉투를 발행한다. 새 리비전이면 `sample_hold_digests[(cable_id, subject_key)]` 를 갱신하고 전달한다. (Stage 2 영속 저장소에서는 `rev1 -> rev2 -> rev1` 2-주기 진동까지 막도록 per-`(cable_id, subject_key)` 관측 리비전 이력 집합으로 확장한다.)
2. **턴 종료 시점(`evaluate_turn_feedback`)**:
   - 다운스트림 턴이 종료되면 소비한 `consumed_digest` 및 `sample_hold_digests[(cable_id, subject_key)]` 와 턴이 커밋한 `produced_digest_opt` 를 대조한다.
   - `produced_digest_opt = Some next_digest` 이고 **`next_digest` 가 공백이 아니며 `consumed_digest` 및 직전 저장 다이제스트와 모두 다를 때**: 실질적인 새 커밋이 생겼으므로 루프 전진을 **허용**한다(몇 번을 돌든 실제로 진전하면 멈추지 않는다).
   - `produced_digest_opt = None` 이거나 **`next_digest` 가 `consumed_digest` 또는 직전 저장 다이제스트와 같을 때**: 새 리비전 없이 끝났으므로(동일 상태 반복, 차단, 빈 응답) 루프 재발화를 **억제**하고, `Mod_group group_id` (그룹 미소속이면 `Mod_keeper actor`)의 **`out.stalled`** 잭에서 `Patch_stalled` 봉투를 발행한다.
3. 운영자나 상위 패치는 `group:builders.out.stalled -> group:architects.in.dispatch_one` 처럼 **`out.stalled` 를 에스컬레이션 그룹이나 운영자 알림에 꽂아** 정체된 루프를 명시적으로 인계할 수 있다.

## 7. 내장 유틸 모듈, TOML 형식, 2단계 권한, GraphQL·UI

### 7.1 케이블 속성 vs 내장 유틸 모듈 (`[[utilities]]`)

- **케이블 속성** (단일 와이어 위, 간결함 유지):
  - `wake = "now" | "at_tick" | "carry"` (`RFC-keeper-reaction-and-queue` §4.2 의 3단 깨우기 그대로 사용)
  - `when = "..."` (닫힌 `cable_filter`: `any`, `verdict:approved`, `verdict:rejected`, `tool:<name>`, `goal:<id>`, `has_ref:<kind>`)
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
  - `addon:<run_id>/<installation_id>.out.<output_id>` (`all` 은 `Out_trigger_all` 예약어; Add-on 출력 이름은 `all` 금지)
  - `domain:tasks|goals|verifier|artifacts|board.out.<port>`
  - `utility:<id>.in.slot:<slot> | in.trigger`, `utility:<id>.out.fire | out.branch:<branch>`
- `gate` 문자열 문법 (6종 닫힌 `gate_condition` 1:1 대응):
  - `true` (`Gate_const true`), `false` (`Gate_const false`), `approval_clear` (`Gate_approval_clear`), `group_has_idle:<group_id>` (`Gate_group_has_idle`), `goal_phase:<goal_id>=<phase>` (`Gate_goal_phase_is`), `not(<gate>)` (`Gate_not`), `all(<g1>,<g2>,...)` (`Gate_all`).
- `[[inserts]]` 필드 문법:
  - `scope`: `"all"` | `"group:<id>"` | `"keeper:<name>"`
  - `point`: `"before_turn"` | `"before_transition"` | `"before_tool"` | `"before_tool:<tool_name>"` | `"after_tool"` | `"after_tool:<tool_name>"`
  - `addon` (선택, bare 형식): `"<run_id>/<installation_id>:<tool_name>"` (`gate` 와 `addon` 중 최소 하나 필수)
  - `gate` (선택): 위 `gate` 문자열 문법. **`[[inserts]]` 가 비어 있지 않으면 `[patch].operator_authority = true` 가 필수다.**
- 모든 파일 쓰기는 서버만 수행하며(`RFC-0482`), Stage 1 은 `Fs_compat.save_file_atomic`(`lib/fs_compat/fs_compat.mli:602`)으로 원자 교체하고 Stage 2 운영 저장소는 기존 `lib/lane_addon/` 과 동일하게 strict 부모 디렉터리 fsync(`Fs_compat.save_file_atomic_strict`)를 사용한다.

### 7.3 2단계 권한 (`RFC-lane-declaration-operator-authority` 대칭)

| 호출자 | 일반 `Trigger` / `Group` / `Utility` 패치 생성·수정·삭제 | `[[inserts]]` 포함 패치 저장 | `operator_authority = true` 지정 / 기존 보호 패치 수정·삭제 |
|---|---|---|---|
| `Keeper of string` | 허용 (`enabled`, `[[utilities]]`, `[[cables]]`) | 거절 (`Operator_authority_required`) | 거절 (`Operator_authority_required` / `Protected_patch_immutable_by_keeper`) |
| `Operator` (`CanAdmin`) | 허용 | 허용 (**단 `operator_authority = true` 필수**, 미지정 시 스키마 오류로 거절) | 허용 |

- **우회 방지**: `[[inserts]]` 가 비어 있지 않은 파일에 `operator_authority = false` 를 두면 파싱·저장 모두 거절한다. 또한 `authorize_write` / `authorize_delete` 는 기존 패치가 `operator_authority = true` **이거나** `inserts <> []` 이면 `Keeper` 의 비활성화(`enabled = false`)·덮어쓰기·삭제를 모두 `Protected_patch_immutable_by_keeper` 로 차단한다.

### 7.4 GraphQL 계약과 대시보드 `Lanes` 인터랙티브 패치베이 UI

- `RFC-a-client-asks-by-name-and-the-shape-is-written-once.md` 에 따라 새 API 는 REST 가 아니라 GraphQL 로만 노출한다(`RFC-keeper-group` D6 의 `/api/v1/groups` REST 경로를 대체; 기존 `schema.graphql:279-286,306` 의 `Query.keeperGroups` 를 파일 기반 그룹 모델로 확장).
  - `Query.patchbay`: 등록된 `groups`, `patches`, 유효성/권한 오류, 실시간 `joinProgress` (`[k/n]`), `groupInboxes` 대기 항목, `sampleHoldDigests`, 최근 `Patch_stalled` 사건을 한 번에 반환한다.
  - `Mutation.savePatch(id, input)`: 2단계 권한 검사 + `validate_graph` 통과 시 `<config_root>/patches/<id>.toml` 원자 저장.
  - `Mutation.deletePatch(id)`: 2단계 권한 검사 후 삭제.
- 대시보드 `Lanes` (`dashboard/src/workspaces/lanes/workflows-tab.ts` 및 Add-on 랙 뷰)는 `Keeper` / `Group` / `Addon` / `Domain` / `Utility` 모듈 카드의 `Out`·`In` 잭을 베지어 패치 케이블로 잇고 끊으며, `Join [k/n]` LED·`group_inboxes` 깊이·`out.stalled` 경보를 실시간 표시한다.

### 7.5 `lane-subscriptions.toml` 흡수 및 삭제

- Stage 6 에서 `lib/lane_addon/lane_addon_subscription.{ml,mli}`, `lib/server/server_lane_subscription_wake.{ml,mli}`, `<config_root>/lane-subscriptions.toml`, `dashboard/src/workspaces/runtime/addon-subscriptions.ts` 를 삭제한다.
- 삭제 전, 기존 구독이 제공하던 **깨우기 배선**은 패치베이 케이블(`addon:<run>/<inst>.out.<output> -> keeper:<name>.in.inbox`)로 대체하고, **영속 per-Keeper `Read`/`Acknowledge` 커서 영수증**(`masc_lane_updates`, `lane_addon_subscription.mli:6-12,26`)과 프롬프트 계층(`Keeper_context_layers.Lane_updates`, `lib/keeper/keeper_unified_prompt.ml:1918`)은 패치베이 `Payload_ref` 전달 영수증으로 이관한다.
- 미출시 제품이므로 이중 경로·마이그레이션 레이어·deprecated 표기를 남기지 않는다(`docs/constitution.xml:417-424` `legacy_residue`).

## 8. 단계와 확인 (Stages 1–6 Native Stacks)

| 단계 | 범위 (Native Stack) | 추가 | 삭제 / 대체 | 확인 방법 |
|---|---|---|---|---|
| **Stage 1** | 순수 코어 라이브러리 (`masc.patchbay`) | `lib/patchbay/` (`Keeper_group_config`, `Patchbay_signal`, `Patchbay_toml`, `Patchbay_engine`), `test/test_patchbay_core.ml` | 없음 (기존 OCaml 모듈 수정 0건) | `test_patchbay_core` 단위/종단 시험: slug·strict TOML 왕복, Group->Group 순환 허용 vs Utility 0-delay 순환 거절, 2단계 권한(`[[inserts]] => operator_authority = true`), 4종 폴리포닉 Group In 잭 + work-stealing drain, Sample & Hold 케이블 발화·턴 종료 이중 검사(`rev1->rev2` 전진 vs `rev2->rev2` `out.stalled`), 3-슬롯 `Join` 장벽, JSON 상태 왕복 |
| **Stage 2** | 런타임 영속 저장 + `Tap Out` 배선 | `<config_root>/groups/`, `<config_root>/patches/` 부팅 로더, `patchbay-state.json` 영속화(`save_file_atomic_strict`, 리비전 이력 집합 포함), `Keeper_event_queue` 패치베이 `stimulus_payload`/영속 `wake_mode` 및 `Masc_domain.task_status`/`Goal_phase.t`/`Board_post_published`/`Quorum_settled` 연결, `Workspace_hooks` / `Keeper_reaction_ledger` / Add-on 출력 커밋 -> `step_trigger` 연결, `Member_idle` 시 `drain_group_on_member_idle` | 정적 단일콜백 `Atomic.t` 팬아웃 한계 및 Stage 1 임시 문자열 상태 필드 해소 | 통합 시험: `builders` 제출 -> `reviewers` idle 1명만 wake -> 거절 -> 작성자 sticky wake -> 무변경 재제출/종료 시 `architects` 에 `Patch_stalled` 도착 |
| **Stage 3** | 동기 `Insert (Send/Return)` 훅 + MCP 도구 | `Before_turn` / `Before_tool` / `After_tool` / `Before_transition` 경계에 결정적 `Gate` + Add-on MCP 핸들러 삽입, Keeper/Operator 용 `masc_patch_*` MCP 도구(2단계 권한 적용) | 없음 | 권한·교착 시험: Keeper 의 `[[inserts]]` 저장·보호 패치 비활성화/삭제 거절, `gate`+`addon` 선행 조건, `Insert_refuse` / `Insert_inject_context` / `Insert_require_approval` 결정적 동작 |
| **Stage 4** | GraphQL `Query.patchbay` / `Mutation.savePatch` / `deletePatch` + Group CRUD | `Query.keeperGroups` 파일 기반 확장 + `Query.patchbay` / `Mutation` 리졸버, `Keeper` 프롬프트 `Group_instructions` 블록(`RFC-keeper-group` D4~D5 포함) | `keeper.group` 임시 문자열 태그 경로 정리 | `test_graphql_api` 스키마·권한·에러 코드 시험, 프롬프트 digest 시험 |
| **Stage 5** | 대시보드 `Lanes` 인터랙티브 패치베이 UI + TUI 관측 뷰 | Relay fragment 기반 랙/잭/케이블 편집기, `Join [k/n]`·`group_inboxes`·`out.stalled` 상태 LED, Group 관리 UI | `lib/masc_tui/` 에 남은 `"Other"` / `"ungrouped"` 임시 그룹 표시 제거(대시보드 `'General'` 은 `dashboard/src/lib/keeper-group.ts:8-11` 에서 이미 제거됨) | `relay:check`, `typecheck`, `check:unreached`, `lint`, `build`, `vitest`, Playwright 케이블 연결 E2E |
| **Stage 6** | 레거시 구독 삭제 | 패치베이 `Payload_ref` `Read`/`Acknowledge` 영수증 + 프롬프트 계층 | `lane-subscriptions.toml`, `lib/lane_addon/lane_addon_subscription.{ml,mli}`, `lib/server/server_lane_subscription_wake.{ml,mli}`, `dashboard/src/workspaces/runtime/addon-subscriptions.ts` 전면 제거 | `rg "lane-subscriptions\|Lane_addon_subscription"` 0건 + 전체 CI 통과 |
