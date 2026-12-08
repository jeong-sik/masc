---
rfc: "patchbay-stages-first-class-modules-across-bays"
title: "패치베이가 1급 모듈을 개별 페이스플레이트로 세우고 신호 단(Bay)을 따라 직렬·병렬로 잇는다"
status: Draft
created: 2026-12-08
updated: 2026-12-08
author: jeong-sik
related: ["a-patch-cable-connects-named-jacks-across-modules", "keeper-group-is-a-config-file-that-names-its-goals", "lane-patch-feedback", "keeper-reaction-and-queue", "lane-declaration-operator-authority", "a-connector-reply-is-the-turns-answer", "the-server-names-no-keeper-for-its-own-work", "0482"]
---

# RFC patchbay-stages-first-class-modules-across-bays: 패치베이가 1급 모듈을 개별 페이스플레이트로 세우고 신호 단(Bay)을 따라 직렬·병렬로 잇는다

- 상태: **초안.** [RFC-a-patch-cable-connects-named-jacks-across-modules.md](RFC-a-patch-cable-connects-named-jacks-across-modules.md) 의 후속 확장 계약이다.
- 기준 코드 좌표: `origin/main` `97525d0aa29`.
- 독립 구현 코어: `lib/patchbay_stage/` (`masc.patchbay_stage`: `Patchbay_first_class`, `Patchbay_bay_layout`) — 아직 `main` 에 병합되지 않은 열린 형제 Native Stack `#57829` (`lib/patchbay/`, `dashboard/src/workspaces/lanes/patchbay-*` 의 6종 패치베이 계획/구현)와 파일 충돌 없이 병행 착지할 수 있는 순수 OCaml 코어다.

## 0. 요약

1. **14-생성자 1급 모듈 우주 (`Patchbay_first_class.module_addr`)**: [RFC-a-patch-cable-connects-named-jacks-across-modules.md](RFC-a-patch-cable-connects-named-jacks-across-modules.md) 와 열린 형제 스택 `#57829` 의 6종 패치베이 모듈 계획(아직 `main` 미병합)에 더해 MASC 헌법(`docs/constitution.xml` `<domain>` · `<feature_surface>`)이 정의한 핵심 도메인·심의·자율·입출력 객체를 개별 주소가 있는 1급 모듈로 확장한다 — 개별 `Goal` (`goal:<goal_id>`), `Task` 세부 전이 포트(`domain:tasks`), `Verifier` (`domain:verifier`), `Fusion` 패널+심판 심의(`fusion:<profile_id>`), 개별 `Board` 서브보드(`board:<sub_board>`), `Schedule` 시계/LFO(`schedule:<schedule_id>`), `Connector` 외부 입출력(`connector:discord | slack | broadcast`), `Artifact` (`domain:artifacts`), `Candle` 보상 원장(`domain:candle`).
   - 각 새 출력 포트가 가리키는 불변 포인터(`11`-생성자 `payload_ref_kind`, `produced_ref_kinds`, `id`·`revision_digest`)는 §2.3 에서, `fusion:<slug>.in.deliberate` 의 실행 주체·수신 싱크·프롬프트 해소·결정적 `request_id`/호출 전 영속 영수증·`unknown outcome` 비재시도·Sample & Hold 규칙은 §2.4 에서 확정한다.
2. **개별 1급 페이스플레이트 법칙 (Un-Bucketing Law)**: `[[cables]]` 또는 `[[bays]]` 에서 참조되거나 명시적으로 마운트된 모든 모듈은 자기만의 독립 카드(1 vertex = 1 `module_addr`)로 랙에 선다. `All Keepers` / `All Domains` / `All Tools` 같은 묶음(bucket) 카드로 합치지 않으며, 미연결 카탈로그 항목은 검색 가능한 `+ 모듈 꽂기` 서랍에 둔다.
3. **N-Bay 신호 단(Stage Bay) 레이아웃 대수 (`Patchbay_bay_layout`)**: 모듈 종류가 아니라 **신호 흐름 위상(topology)** 과 선택적 **`[[bays]]` 고정 핀**으로 가로 단(`Bay 0 .. Bay K-1`)과 세로 슬롯(`Slot 0 .. Slot M-1`)을 계산한다.
   - **직렬 N-단 체인** (`- a - b - c - d - e -`)은 가로 5단(`Bay 0..4`)으로 펼쳐진다.
   - **다이아몬드 팬아웃 + 단 내부 수직 스파인 + 팬인** (`가 -> {a, b, c, d} -> 나` 와 `a - b - c - d` 수직 연결)은 단순 최장 경로 계단화가 아니라 **병렬 코호트 축약(Parallel Cohort Contraction)** 으로 `Bay 0 = [가]`, `Bay 1 = [a, b, c, d]`(수직 슬롯 `0..3`), `Bay 2 = [나]` 로 배치된다.
4. **닫힌 3분기 케이블 기하**: 모든 케이블은 `Forward_span | Intra_bay_vertical | Feedback_return` 세 변형 중 하나로 결정적 분류된다.
5. **무턴 순환 차단 일관성**: `Mod_fusion` 은 `Mod_addon` 과 마찬가지로 `evaluate_turn_feedback` 이 도는 LLM 턴 경계가 아니므로, `Mod_keeper` 나 `Mod_group` 을 거치지 않고 `Mod_utility` · `Mod_addon` · `Mod_fusion` 만으로 닫히는 단일/다중 패치 순환은 결정적 Tarjan SCC 가 정적으로 거절한다(`Combinational_utility_cycle` / `Turnless_async_cycle`). `fusion:*.in.deliberate` 역시 `addon:*.in.act:*` 와 동일하게 `[patch].operator_authority = true` 를 요구한다.
6. **드래깅 · 마그네틱 스티키 도킹 · 스티키 시점 인테이크 질문 상태 머신 (`Patchbay_sticky_dock`)**: 모듈 레일/인라인 케이블 스플라이스 드래그와 케이블 플러그/카드 전체 드래그 모두 명시적 슈미트 트리거 히스테리시스(`acquire_radius <= release_radius`)와 사전 호환성·순환·권한 검증으로 자석 흡착하며, 식별자·포트·권한 승격·피드백 안전 옵션이 비어 있을 때만 흡착을 고정한 채(`Session_awaiting_intake`) 타입드 질문/추가 입력을 받는다(확정된 연결은 0-질문 즉시 커밋).

## 1. 문제 정의: 고정 섀시와 묶음 카드의 두 가지 한계

### 1.1 종류 기반 고정 열/선반 배치는 토폴로지를 무너뜨린다

고정 3열(`Sources | Utilities | Voices`) 또는 고정 2선반(`top: 원천·조건 | bot: 담당 팀·실행`) 섀시는 모듈의 **신호 순서**가 아니라 **모듈 종류**로 물리 위치를 고정한다.

- `- a - b - c - d - e -` 처럼 `Keeper` 5명이나 `Group` 5개를 직렬 파이프라인으로 이으면 다섯 카드가 한 열(또는 한 선반)에 뭉쳐 U자 헤어핀 케이블만 쌓인다.
- `가 -- {a | b | c | d} -- 나` 처럼 팬아웃·팬인 사이에 `a - b - c - d` 수직 상호배선이 있는 다이아몬드 메시에서도 단순 DAG 최장 경로(`rank(v) = 1 + max pred`)를 그대로 쓰면 `가(0) -> a(1) -> b(2) -> c(3) -> d(4) -> 나(5)` 대각 계단으로 흩어져 병렬 심의단 구조가 보이지 않는다.

### 1.2 묶음 카드와 전역 도메인 싱글턴은 MASC 1급 객체를 가린다

- 개별 `Keeper`(`keeper:a`, `keeper:b`), 개별 `Tool`(`tool:masc_transition`), 개별 도메인을 하나의 "기본 이벤트" / "개인 키퍼" / "도구 실행" 카드로 접어 넣으면 `a` 와 `b` 를 서로 다른 단(Bay)에 세울 수 없다.
- 열린 형제 스택 `#57829` (`lib/patchbay/` — 아직 `main` 미병합)의 `domain:goals`, `domain:board` 는 `out.all` 외 전용 출력 포트가 없었고, 특정 `goal:<goal_id>` 나 특정 서브보드 `board:<sub_board>` 를 독립 모듈로 꽂을 수 없었다.
- 모듈러 신스의 **시계/LFO** 역할을 하는 `Schedule`(`lib/schedule/schedule_domain.mli`), **외부 입력** 역할을 하는 `Connector`(`lib/connector_trigger_policy.mli`), **병렬 패널+심판 심의** 역할을 하는 `Fusion`(`lib/fusion_core/fusion_types.mli`), **보상 원장** `Candle`(`lib/candle/`)이 패치베이 1급 주소 타입에 빠져 있었다.

## 2. MASC 1급 모듈 우주 (14-Constructor Closed Sum `module_addr`)

`docs/constitution.xml:195-199`(`closed_sum_over_string`) 및 `201-205`(`strict_parse_no_default`)에 따라 모든 1급 모듈은 catch-all 문자열 비교 없이 14개 명시 생성자로 표현한다.

| # | 생성자 | 정규 주소 형식 | MASC SSOT 좌표 (`origin/main` `97525d0aa29`) | 순환 경계 | `Out` 잭 | `In` 잭 | 운영자 권한 필수 `In` |
|---|---|---|---|---|---|---|---|
| 1 | `Mod_keeper of string` | `keeper:<name>` | `lib/keeper/` | `Turn_bearing` | `turn_closed`, `task_submitted`, `verdict_approved`, `verdict_rejected`, `artifact_published`, `stalled`, `all` | `inbox` | 없음 |
| 2 | `Mod_group of slug` | `group:<slug>` | `<config_root>/groups/<id>.toml` | `Turn_bearing` | `task_submitted`, `verdict_approved`, `verdict_rejected`, `artifact_published`, `turn_closed`, `all_idle`, `stalled`, `all` | `dispatch_one`, `route_owner`, `broadcast`, `quorum:<k>` (`k >= 1`) | 없음 |
| 3 | `Mod_goal of goal_scope` | `goal:<goal_id>` \| `domain:goals` | `lib/goal/goal_phase.mli` | 출력 전용 (`Combinational_zero_delay`) | `phase_changed`, `verifying`, `awaiting_confirmation`, `completed`, `blocked`, `paused`, `dropped`, `criterion_reviewed`, `all` | 없음 | — |
| 4 | `Mod_tasks` | `domain:tasks` | `lib/types/types_core.mli` | 출력 전용 (`Combinational_zero_delay`) | `task_submitted`, `task_claimed`, `task_started`, `task_done`, `task_cancelled`, `all` | 없음 | — |
| 5 | `Mod_verifier` | `domain:verifier` | `lib/completion_authority_agent.mli` | 출력 전용 (`Combinational_zero_delay`) | `verdict_approved`, `verdict_rejected`, `all` | 없음 | — |
| 6 | `Mod_fusion of slug` | `fusion:<slug>` | `lib/fusion_core/fusion_types.mli` | `Turnless_async` | `settled`, `degraded`, `all` | `deliberate` | **`in.deliberate`** |
| 7 | `Mod_board of board_scope` | `board:<slug>` \| `domain:board` | `lib/board_types/board_types.mli` | 출력 전용 (`Combinational_zero_delay`) | `post_published`, `comment_published`, `upvoted`, `all` | 없음 | — |
| 8 | `Mod_schedule of string` | `schedule:<id>` | `lib/schedule/schedule_domain.mli` | 출력 전용 (`Combinational_zero_delay`) | `tick`, `completed`, `failed`, `all` | 없음 | — |
| 9 | `Mod_connector of connector_kind` | `connector:discord` \| `slack` \| `broadcast` | `lib/connector_trigger_policy.mli` | 출력 전용 (`Combinational_zero_delay`) | `message_received`, `mention_received`, `all` | 없음 | — |
| 10 | `Mod_addon of { run_id; installation_id }` | `addon:<run_id>/<installation_id>` | `lib/lane_addon/` | `Turnless_async` | `<output_id>`, `action_completed:<action_id>`, `all` (`all`·`action_completed:` 예약) | `refresh`, `act:<action_id>` | **`in.act:<action_id>`** |
| 11 | `Mod_tool of string` | `tool:<tool_name>` | MCP `Tap Out` (동기 개입은 `[[inserts]]`) | 출력 전용 (`Combinational_zero_delay`) | `called`, `succeeded`, `failed`, `all` | 없음 | — |
| 12 | `Mod_artifacts` | `domain:artifacts` | 산출물 발행 스트림 | 출력 전용 (`Combinational_zero_delay`) | `artifact_published`, `all` | 없음 | — |
| 13 | `Mod_candle` | `domain:candle` | `lib/candle/` | 출력 전용 (`Combinational_zero_delay`) | `payout_recorded`, `all` | 없음 | — |
| 14 | `Mod_utility of slug` | `utility:<slug>` | 내장 `Join` / `Gate` / `Switch` | `Combinational_zero_delay` | `fire` (`Join`/`Gate`), `branch:<name>` (`Switch`) | `slot:<name>` (`Join`), `trigger` (`Gate`/`Switch`) | 없음 |

```ocaml
type slug = private string

type goal_scope =
  | All_goals
  | Specific_goal of string

type board_scope =
  | All_boards
  | Sub_board of slug

type connector_kind =
  | Connector_discord
  | Connector_slack
  | Connector_broadcast

type module_addr =
  | Mod_keeper of string
  | Mod_group of slug
  | Mod_goal of goal_scope
  | Mod_tasks
  | Mod_verifier
  | Mod_fusion of slug
  | Mod_board of board_scope
  | Mod_schedule of string
  | Mod_connector of connector_kind
  | Mod_addon of { run_id : string; installation_id : string }
  | Mod_tool of string
  | Mod_artifacts
  | Mod_candle
  | Mod_utility of slug
```

### 2.1 식별자 및 엄격 파싱 규칙

- `slug` 는 `[a-z0-9]+(-[a-z0-9]+)*`, 길이 `1..64` 만 허용한다(`RFC-keeper-group-is-a-config-file-that-names-its-goals` D1과 동일).
- 비-slug 식별자(`keeper:<name>`, `goal:<goal_id>`, `schedule:<id>`, `tool:<name>`, `addon:<run_id>/<installation_id>`)는 공백·`.` 을 포함하지 않는 비어 있지 않은 문자열이어야 하며, 알 수 없는 접두사·빈 값·중복 `.out.` / `.in.` 구분자는 기본값으로 누르지 않고 `Error` 로 거절한다.
- 출력 전용 모듈(`Mod_goal`, `Mod_tasks`, `Mod_verifier`, `Mod_board`, `Mod_schedule`, `Mod_connector`, `Mod_tool`, `Mod_artifacts`, `Mod_candle`)을 `in_jack` 수신 대상으로 지정하면 `Incompatible_module_port` 로 정적 거절한다.
  - `Connector` 역시 트리거 케이블에서는 인바운드 입력 전용(`Tap Out`)으로 유지해 외부 채널 발신(`Discord`/`Slack`/`Broadcast`)의 작성자·승인·컨텍스트 책임이 인증된 Keeper 턴(`RFC-a-connector-reply-is-the-turns-answer`) 또는 선언된 Add-on 액션에 남도록 한다.
- **`Fusion` 헌법 정합성 (`docs/constitution.xml:167-177`)**: `fusion:<profile_id>` 의 `in.deliberate` 는 다중 모델 패널+심판 실행을 유발하므로 수치 패널 cap 이나 합성 fan-out timeout 을 두지 않으며, free-text 패널 답변 계약을 유지한다. 토폴로지는 `lib/fusion_core/fusion_types.mli` 의 닫힌 합을 그대로 따른다.

### 2.2 `Schedule` 과 `no_wall_clock_death`

- `schedule:<schedule_id>` 는 상태 만료 타이머가 아니라 영속 스케줄(`lib/schedule/schedule_domain.mli`)의 발생 펄스(`out.tick`, `out.completed`, `out.failed`)를 방출하는 모듈러 신스 **Clock / LFO** 다. Task 나 Board attention 후보에 wall-clock 만료를 도입하지 않는다(`docs/constitution.xml:187-193`).

### 2.3 11종 `payload_ref_kind` 확장 및 포트별 `Payload_ref` 계약

[RFC-a-patch-cable-connects-named-jacks-across-modules.md](RFC-a-patch-cable-connects-named-jacks-across-modules.md) §3 의 「원문 금지, 불변 포인터 전용」 규칙을 새 모듈 출력 잭에서도 깨뜨리지 않기 위해 닫힌 합 `payload_ref_kind` 를 기존 7종에서 **11종**으로 확장한다(`Fusion_run_ref`, `Schedule_occurrence_ref`, `Connector_message_ref`, `Candle_event_ref` 추가).

```ocaml
type payload_ref_kind =
  | Task_ref
  | Goal_ref
  | Verification_ref
  | Artifact_ref
  | Addon_output_ref
  | Board_post_ref
  | Turn_receipt_ref
  | Fusion_run_ref
  | Schedule_occurrence_ref
  | Connector_message_ref
  | Candle_event_ref
```

| 생성자 | wire 태그 | `id` 형식 | 권위 있는 저장소 좌표 | `revision_digest` 정의 |
|---|---|---|---|---|
| `Task_ref` | `"task"` | `task_id` | `lib/types/types_core.mli` (backlog) | `sha256(task_id, status, transition_payload)` |
| `Goal_ref` | `"goal"` | `goal_id` | `lib/goal/goal_phase.mli` / `goal_store.mli` | `sha256(goal_id, Goal_phase, criterion_revision)` |
| `Verification_ref` | `"verification"` | `verification_id` | `lib/completion_authority_agent.mli` | `verdict_tag ^ ":" ^ verification_id` (`approved` \| `rejected`) |
| `Artifact_ref` | `"artifact"` | `artifact_id` | 산출물 저장소 | `content_sha256` |
| `Addon_output_ref` | `"addon_output"` | `run_id ^ "/" ^ installation_id ^ ":" ^ (output_id \| "act:" ^ action_id)` | `lib/lane_addon/` | 관측 fingerprint 또는 액션 영수증 `sha256` |
| `Board_post_ref` | `"board_post"` | `post_id` (댓글 `post_id ^ "#c:" ^ comment_id`, 추천 `post_id ^ "#v:" ^ voter`) | `lib/board/` | 원장 행 내용 `sha256` |
| `Turn_receipt_ref` | `"turn_receipt"` | `keeper_name ^ ":" ^ turn_id` | `lib/keeper/` | 턴 종단 영수증 digest |
| `Fusion_run_ref` | `"fusion_run"` | `run_id` (`fusion_request.run_id`) | **`Fusion_evidence_store` (신규 추가, 통합 단계)**: `<base-path>/.masc/fusion/evidence/<run_id>.json` (현행 `Fusion_run_registry.run` `lib/fusion_core/fusion_run_registry.mli:54-73` 는 수명주기 메타데이터와 요약 `outcome` 만 저장하고 `Keeper_msg_async` 증거 전달은 `keeper_name` continuation channel 에 묶여 있으므로, Keeper 비의존 증거 저장소를 별도 추가한다) | 정규 `Fusion_types.deliberation_evidence` JSON (`lib/fusion_core/fusion_types.mli:445`) 또는 종단 degrade 봉투 `{ run_id; degraded_reason }` 파일의 `sha256` |
| `Schedule_occurrence_ref` | `"schedule_occurrence"` | `schedule_id ^ ":" ^ occurrence_id` | `lib/schedule/schedule_occurrence_id.mli` | `sha256(schedule_id, occurrence_id, outcome_tag)` (`tick` \| `completed` \| `failed`) |
| `Connector_message_ref` | `"connector_message"` | `connector_kind ^ ":" ^ channel_id ^ ":" ^ external_message_id` | 트리거 방출 전 영속 저장된 인바운드 봉투(`persist_before_model_call`) | 정규 인바운드 메시지 봉투 `sha256` |
| `Candle_event_ref` | `"candle_event"` | 단사 길이 접두 `len_prefixed [goal_id; request_id; verification_run_id]` (`"<len>:<goal_id>/<len>:<request_id>/<len>:<verification_run_id>"` — `Candle_event.Paid of Candle_payment.t` 의 `payment.identity : Candle_appraisal.identity`, `candle-ledger.jsonl` 스키마 변경 없음) | `lib/candle/candle_event.mli:142` · `lib/candle/candle_payment.mli:8` · `lib/candle/candle_appraisal.mli:3` (`candle-ledger.jsonl`) | 해당 `Paid` 행의 정규 `Candle_event.to_line` JSON `sha256` |

- **포트별 `produced_ref_kinds`** (38개 `out_port` 생성자 망라 매칭 — 형제 스택 `#57826` `22a706398c99` `Patchbay_signal.produced_ref_kinds` 의 **엄격한 상위집합**을 유지해 기존 `goal:<id>` · `has_ref:*` 필터와 `out.stalled` 승격 배선을 좁히지 않는다):
  - **순수 상태 펄스 (`[]`)**: `Out_group_all_idle` (문서/사건 포인터가 없는 유일한 순수 신호).
  - **와일드카드 · 통과 · 원 봉투 포워딩 포트 (`all_payload_ref_kinds`)**: `Out_all`, `Out_stalled` (`Patch_stalled` 가 원 사건의 `env.refs` 를 그대로 전달하므로 `has_ref:task` · `goal:<id>` · `in.route_owner` · `in.deliberate` 유지), `Out_turn_closed`, `Out_addon_action_completed _`, `Out_tool_called`, `Out_tool_succeeded`, `Out_tool_failed`, `Out_utility_fire`, `Out_switch_branch _`.
  - **전용 도메인·모듈 출력**:
    - `Out_task_submitted | Out_task_claimed | Out_task_started | Out_task_done | Out_task_cancelled` → `[Task_ref; Goal_ref]` (`#57826` 의 `goal:<id>` 필터 보존)
    - `Out_verdict_approved | Out_verdict_rejected` → `[Verification_ref; Task_ref; Goal_ref; Artifact_ref]` (`#57826` 의 `Artifact_ref` 보존)
    - `Out_artifact_published` → `[Artifact_ref; Task_ref; Goal_ref]` (`#57826` 의 `Task_ref` · `Goal_ref` 보존)
    - `Out_goal_phase_changed | Out_goal_verifying | Out_goal_awaiting_confirmation | Out_goal_completed | Out_goal_blocked | Out_goal_paused | Out_goal_dropped | Out_goal_criterion_reviewed` → `[Goal_ref]`
    - `Out_fusion_settled | Out_fusion_degraded` → `[Fusion_run_ref]`
    - `Out_board_post_published | Out_board_comment_published | Out_board_upvoted` → `[Board_post_ref]`
    - `Out_schedule_tick | Out_schedule_completed | Out_schedule_failed` → `[Schedule_occurrence_ref]`
    - `Out_connector_message_received | Out_connector_mention_received` → `[Connector_message_ref]`
    - `Out_addon_output _` → `[Addon_output_ref]`
    - `Out_candle_payout_recorded` → `[Candle_event_ref; Goal_ref]`
- **입력 포트별 `required_refs_of_in_port`** (`type ref_requirement = Req_any | Req_all_of of payload_ref_kind list | Req_at_least_one_of of payload_ref_kind list`):
  - `In_group_route_owner` → `Req_all_of [Task_ref]` (`produced_ref_kinds` 에 `Task_ref` 필수; 예: `schedule:*.out.tick` · `board:*.out.post_published` → `group:*.in.route_owner` 는 `Disjoint_payload_refs` 로 정적 거절, 반면 `out.stalled` · `out.task_submitted` · `out.verdict_*` · `out.artifact_published` · `out.turn_closed` 는 허용).
  - `In_fusion_deliberate` → `Req_at_least_one_of all_payload_ref_kinds` (읽을 수 있는 참조를 최소 1종 생산하는 출력만 허용; `Out_group_all_idle` 연결은 저장/스냅 시점에 `Disjoint_payload_refs` 로 정적 거절).
  - 그 외 모든 `in_port` → `Req_any`.

### 2.4 `fusion:<slug>.in.deliberate` 실행 · 영수증 · 복구 · Sample & Hold 계약

`addon:*.in.act:<action_id>` (`RFC-a-patch-cable-connects-named-jacks-across-modules.md` §2)와 대칭이 되도록, 패치 케이블이 `fusion:<slug>.in.deliberate` 를 직접 깨울 때의 입력·권한·중복 방지·복구 규칙을 다음 6항으로 확정한다(`lib/fusion_core/fusion_types.mli:445,503-514`, [RFC-the-server-names-no-keeper-for-its-own-work.md](RFC-the-server-names-no-keeper-for-its-own-work.md) 준수). 아래에서 현재 `main` 에 없는 저장소·타입 변경은 모두 통합 단계 **신규 추가/변경**으로 명시한다.

1. **권한 및 실행 주체 (`actor` / authority)**: `in.deliberate` 케이블을 하나 이상 선언한 패치는 `[patch].operator_authority = true` 가 필수다(TOML 파서, `authorize_write`, GraphQL `savePatch`, UI/스티키 도킹 일관 강제). 런타임은 설정에서 가짜 Keeper 이름을 빌리지 않고 `Operator_configuration` 권한으로 실행하며 `preset = <slug>` (`runtime.toml` `[fusion.presets.<slug>]`, 미존재 시 `Preset_unknown <slug>` fail-closed), `web_tools = false` (`Fusion_policy.judge_web_tools_of ~req_web_tools:false` 로 `[fusion.presets.<slug>]` 각 seat 이 선언한 `web_tools` 설정만 따르며 비활성 seat 에 웹 도구를 강제 주입하지 않음), `trigger = Fusion_types.Operator_requested`, `depth = Fusion_depth.Top` (`Nested` 는 `Depth_exceeded` 로 재귀 차단), `roster = Fusion_types.preset_roster` 를 채운다.
2. **수신 대상 및 증거 저장소 (`fusion_delivery_target` · `Fusion_evidence_store` — 신규 변경/추가)**: 현행 `fusion_request.keeper` 와 `Fusion_run_registry.run.keeper` (`lib/fusion_core/fusion_run_registry.mli:56`)는 통합 단계에서 기존 모듈 `lib/fusion/fusion_sink.ml` 과 이름이 겹치지 않는 닫힌 합으로 **신규 변경**한다:
   ```ocaml
   type fusion_delivery_target =
     | Keeper_chat_lane of string
     | Patchbay_signal_target of { patch_id : string; cable_id : string }
   ```
   현행 `Fusion_run_registry.run` 은 수명주기 메타데이터와 요약 `outcome` 만 저장하고 `deliberation_evidence` 는 `Keeper_msg_async` (Keeper continuation channel 결합)에만 있으므로, 통합 단계에서 Keeper 비의존 원자적 증거 저장소 **`Fusion_evidence_store` (`<base-path>/.masc/fusion/evidence/<run_id>.json`, 임시 파일 작성 + `rename`)를 신규 추가**한다. 패치베이 경로는 특정 Keeper 의 chat lane 이나 `Keeper_msg_async` 에 쓰지 않고, 종단 `deliberation_evidence` (또는 `Computed` 이전 실패 시 `{ run_id; degraded_reason }` 종단 degrade 봉투)를 `Fusion_evidence_store` 에 영속 기록한 뒤 `Fusion_run_registry` 수명주기를 갱신하고 `Fusion_run_ref { id = run_id; revision_digest }` 포인터만 `fusion:<slug>.out.settled` (심판 성공) 또는 `fusion:<slug>.out.degraded` (`Deny _`, `skip_reason`, 심판 실패, 또는 복구 중단) 케이블로 방출한다.
3. **`prompt` 구성 (원문 산문 없는 `Payload_ref` 해소)**: 케이블 위에는 원문 산문을 싣지 않고 `refs : payload_ref list` 만 전달한다. 호스트는 런타임에서 `refs = []` 이면 모델 호출 없이 fail-closed 거절하고, 각 `(kind, id, revision_digest)` 를 `Operator_configuration` 읽기 권한으로 권위 있는 저장소(`authoritative_read_only`)에서 **정확히 지목된 리비전**으로 읽어 `[fusion.presets.<slug>]` 지시문과 정규 리비전 번들로 결정적 `prompt` 를 합성한다(어느 한 참조라도 조회·리비전 대조에 실패하면 모델 호출 없이 `out.degraded` 로 fail-closed 거절).
4. **결정적 `request_id` (`run_id`)**:
   `request_id = "patchbay-fusion:" ^ sha256_hex(len_prefixed [patch_id; cable_id; preset_slug; subject_key; revision_digest])`
   로 발급하며 이를 `fusion_request.run_id` 로 그대로 사용한다. 서버 재시작·복구 뒤에도 같은 리비전 발화에 새 `run_id` 를 만들지 않는다.
5. **3단계 크래시 안전 영수증 (`persist_before_model_call` + `unknown outcome` 비재시도 + 미방출 신호 재방출 — 신규 추가)**: `<base-path>/.masc/patchbay/fusion-receipts/` 에 다음 3단계 상태 영수증을 원자적으로 영속 저장한다(`docs/constitution.xml:207-210`):
   - **`Dispatched`** (패널/심판 모델 호출 직전 저장): `(request_id, preset_slug, subject_key, revision_digest)`.
   - **`Terminal_pending_emit of { port : [ `Settled | `Degraded ]; run_id : string; revision_digest : string }`** (`Fusion_evidence_store` 에 종단 증거/degrade 봉투를 원자 기록한 직후, 하류 케이블 방출 직전 저장).
   - **`Emitted`** (하류 `out.settled` / `out.degraded` 트리거 방출 커밋 후 저장).
   - **재시작·크래시 복구 규칙**:
     - `Emitted`: 완료됨 — 무시(모델 재호출·신호 재방출 모두 없음).
     - `Dispatched` (`unknown outcome`): **다중 모델 심의를 절대 재실행하지 않고**, `Fusion_evidence_store` 에 `Interrupted_unknown_outcome` degrade 봉투를 기록한 뒤 `Terminal_pending_emit { port = `Degraded; ... }` 로 전이하고 아래 재방출 규칙을 따른다.
     - `Terminal_pending_emit` (종단 영수증 저장 후 케이블 방출 전 크래시): 모델 호출 없이 저장된 `Fusion_run_ref { id = run_id; revision_digest }` 를 해당 포트(`out.settled` \| `out.degraded`)로 **재방출**한 뒤 `Emitted` 로 전이해 신호 유실을 막는다.
6. **케이블 발화 시점 Sample & Hold 대상에 `Mod_fusion` 포함**: `RFC-a-patch-cable-connects-named-jacks-across-modules.md` §6.2 1항의 per-cable Sample & Hold (`sample_hold_digests[(patch_id, cable_id, subject_key)]`) 적용 대상을 `Mod_keeper`, `Mod_group`, `Mod_addon`, **`Mod_fusion`** 네 종류로 명시한다. 이미 전달한 `revision_digest` 가 같은 케이블로 다시 도착하면 중복 심의를 즉시 억제하고 `Patch_stalled` 관측 봉투만 발행한다(`Mod_fusion` 은 `out.stalled` 포트가 없고 `out.all` 은 `Patch_stalled` 를 매칭하지 않으므로 재발화 순환이 생기지 않는다).

## 3. 개별 1급 페이스플레이트 법칙 (Un-Bucketing Law)

1. **1 주소 = 1 정점 = 1 카드**: `[[bays]]` 에 핀되었거나 `[patch].mounted` 목록에 올랐거나 `[[cables]]` 의 `from` / `to` 끝점으로 등장하는 모든 `module_addr` 는 랙 그래프의 **독립 정점**이 된다.
   - `keeper:a` 와 `keeper:b` 는 서로 다른 카드다(`Bay 0` 과 `Bay 1` 에 떨어져 설 수 있다).
   - `goal:g-1` 과 `goal:g-2`, `board:rfc` 와 `board:incidents`, `tool:masc_transition` 과 `tool:masc_lane_act` 역시 각각 독립 카드다.
   - 케이블이 아직 없는 카드도 `[patch].mounted` (자동 단 배치) 또는 `[[bays]]` (고정 단 배치)에 저장되어 재로드 시 사라지지 않는다(§5.1).
2. **미연결 카탈로그 분리**: 현재 패치에 연결·마운트되지 않은 모듈을 묶음 카드로 활성 랙에 쌓지 않고, UI 에서는 14종 카테고리별 검색이 되는 **`+ 모듈 꽂기` 서랍(Module Palette)** 으로 분리한다. 케이블이 0개인 빈 패치에서도 1클릭 마운트나 프리셋 스키프(직렬 5단 / 다이아몬드 심의단 등)로 즉시 시작할 수 있다.

## 4. N-Bay 신호 단(Stage Bay) 레이아웃 대수

랙은 좌→우 **신호 단(`Bay 0 .. Bay K-1`)** 과 각 단 안의 상→하 **수직 슬롯(`Slot 0 .. Slot M_b - 1`)** 의 2차원 이산 격자로 투영된다.

### 4.1 두 핵심 토폴로지

#### (1) 직렬 N-단 체인 (`- a - b - c - d - e -`)

```text
Bay 0       Bay 1       Bay 2       Bay 3       Bay 4
[ a ] ───▶  [ b ] ───▶  [ c ] ───▶  [ d ] ───▶  [ e ]
```

- 모든 케이블은 `Forward_span { span = 1 }`.
- `a..e` 가 전부 `Keeper` 이든, `schedule -> addon -> group -> fusion -> keeper` 혼합 체인이든 동일하게 5단으로 펼쳐진다.

#### (2) 다이아몬드 팬아웃 + 단 내부 수직 스파인 + 팬인 (`가 -- {a|b|c|d} -- 나`)

```text
Bay 0          Bay 1          Bay 2
              ┌─ [ a ] ─┐
              │    │    │
              ├─ [ b ] ─┤
[ 가 ] ───────┤    │    ├───────▶ [ 나 ]
              ├─ [ c ] ─┤
              │    │    │
              └─ [ d ] ─┘
```

- `가 -> {a, b, c, d}` 및 `{a, b, c, d} -> 나` (또는 `utility:join` 경유 후 `나`)는 `Forward_span { span = 1 }`.
- `Bay 1` 내부의 `a -> b -> c -> d` (및 `Keeper`/`Group` 간 양방향 협의 `d -> c -> b -> a`)는 **`Intra_bay_vertical { bay_index = 1; ... }`** 로 분류된다.

### 4.2 결정적 4단계 레이아웃 알고리즘 (`Patchbay_bay_layout.compute`)

입력: `mounted : module_addr list`, `bays : bay_pin list` (선택 `[[bays]]`), `cables : cable_edge list`. 숫자 홉 상한은 없다.

1. **Phase 1 — 결정적 피드백 간선 분리 (Feedback-Arc Separation)**
   - 자기 간선(`u = v`)을 제외한 중복 제거 방향 간선 집합 $E_0$ 를 만든다.
   - `in_degree = 0` 인 모든 순수 원천 정점에서 다중 시작 BFS 로 `dist[v]` 를 계산한다. `in_degree = 0` 정점이 없는 순수 순환 컴포넌트는 미방문 정점 중 `first_seen_idx` 가 가장 작은 정점을 `dist = 0` 시드로 잡아 BFS 한다.
   - $(V, E_0)$ 에 Tarjan SCC 를 실행한다. 각 간선 $(u \to v) \in E_0$ 에 대해 `scc_id[u] <> scc_id[v]` 이거나 `(dist[u], first_seen_idx[u]) < (dist[v], first_seen_idx[v])` 인 간선만 전방 그래프 $E_{\text{fwd}}$ 에 남긴다.
   - *정당성*: `(dist[x], first_seen_idx[x])` 는 $V$ 위의 엄격 전순서(strict total order)이므로 각 SCC 내부 간선은 비순환이며, SCC 간 간선은 축약 DAG 이므로 $E_{\text{fwd}}$ 는 항상 **엄격한 DAG** 다.
2. **Phase 2 — 다이아몬드 / 병렬 코호트 축약 (Parallel Cohort Contraction)**
   - $E_{\text{fwd}}$ 의 모든 서로 다른 정점 쌍 $(u, w)$ 에 대해 공통 분기·합류 후보 집합 $S_{u,w} = \{ x \in V \setminus \{u, w\} \mid (u \to x) \in E_{\text{fwd}} \land (x \to w) \in E_{\text{fwd}} \}$ (`|S_{u,w}| >= 2`)를 수집한다.
   - 크기 내림차순(동률 시 최소 `first_seen_idx` 오름차순)으로 후보를 검토하며, 아직 배정되지 않은 정점만으로 이루어진 후보 $S$ 를 하나의 슈퍼노드 $[S]$ 로 축약했을 때 몫 그래프 $G_{\text{fwd}} / S$ 가 **여전히 엄격한 DAG** (Kahn 위상 정렬 검증)이면 코호트로 채택한다.
   - *비오탐 성질*: `가 -> b -> 나` 에 우회 케이블 `가 -> 나` 만 더한 스킵 엣지 그래프는 `{b, 나}` 가 공통 하류 합류점 $w$ 를 공유하지 않으므로 축약되지 않고 `[가] -> [b] -> [나]` 3단을 유지한다. `domain:tasks -> builders -> reviewers -> builders` 피드백 루프 역시 공통 `(u, w)` 가 없으므로 `[domain:tasks] -> [builders] -> [reviewers]` 3단과 `Feedback_return` 호를 유지한다.
   - 각 코호트 $[S]$ 내부 정점은 내부 전방 간선 $E_{\text{fwd}} \cap (S \times S)$ 의 위상 순서(동률 시 `first_seen_idx`)로 상→하 `slot_index` (`0 .. |S|-1`)를 부여한다.
3. **Phase 3 — Sugiyama 최장 경로 단 배정 + 원천 슬랙 당김**
   - 몫 DAG $Q$ 위에서 `base_rank(C) = 0` (`pred_Q(C) = []`) 또는 `1 + max_{P in pred_Q(C)} base_rank(P)` 를 계산한다.
   - 선행자가 없고 후행자가 있는 원천 슈퍼노드 `C` 는 `auto_rank(C) = (min_{D in succ_Q(C)} base_rank(D)) - 1` 로 당겨 불필요하게 긴 팬인 케이블 스팬을 줄인 뒤, 최소 랭크가 `0` 이 되도록 정규화한다.
4. **Phase 4 — 선택적 `[[bays]]` 고정 핀과 홀/짝 좌표 인터리빙**
   - `bays = []` 이면 `auto_rank` (`0 .. K-1`) 별로 자동 단 `stage-1`, `stage-2`, ... (`1단`, `2단`, ...)을 생성한다.
   - `bays <> []` 이면 선언된 각 고정 단 $i \in \{0 .. P-1\}$ 에 홀수 주좌표 `2 * i + 1` (`origin = Bay_pinned bay.id`)을 부여해 좌→우 순서와 단 내부 수직 순서를 그대로 보존한다.
   - 미고정 모듈 $m$ 은 $E_{\text{fwd}}$ 에서 $m$ 에 도달하는 고정 단의 최대 인덱스 $i_{\max}$ 와 $m$ 에서 도달하는 고정 단의 최소 인덱스 $j_{\min}$ 에 따라 짝수 간극 좌표에 배치한다:
     - `(Some i, Some j)` (`i < j`) 또는 `(Some i, _)` -> `2 * i + 2`
     - `(None, Some j)` -> `2 * j`
     - `(None, None)` -> `2 * P`
   - 같은 짝수 간극 안에서는 `auto_rank(supernode(m))` 을 보조 키로 묶어 `origin = Bay_auto` 단을 생성하고, 모든 점유 단을 정렬해 `bay_index = 0 .. K-1` 로 연속 재번호하며 자동 `stage-N` 슬러그가 고정 단 `id` 와 충돌하지 않도록 건너뛴다.

### 4.3 닫힌 3분기 케이블 기하 (`cable_geometry`)

```ocaml
type cable_geometry =
  | Forward_span of { from_bay : int; to_bay : int; span : int }
  | Intra_bay_vertical of {
      bay_index : int;
      from_slot : int;
      to_slot : int;
      slot_delta : int;
    }
  | Feedback_return of { from_bay : int; to_bay : int; span : int }
```

- `from_bay < to_bay` -> `Forward_span { span = to_bay - from_bay }`
- `from_bay = to_bay` -> `Intra_bay_vertical { slot_delta = to_slot - from_slot }` (자기 간선 포함 `slot_delta = 0`)
- `from_bay > to_bay` -> `Feedback_return { span = from_bay - to_bay }`

## 5. `[[bays]]` TOML 문법, 순환·권한 불변식, 롤아웃

### 5.1 선택적 `[patch].mounted` 및 `[[bays]]` TOML 확장 (하위 호환)

`<config_root>/patches/<id>.toml` 에 선택적으로 `[patch].mounted` 배열(케이블·고정 단 없이 마운트해 둔 카드 영속화)과 `[[bays]]` 테이블 배열(고정 단·수직 슬롯 핀)을 덧붙인다. 둘 다 생략하면 100% 케이블 기반 자동 레이아웃으로 동작한다.

```toml
[patch]
name = "다이아몬드 심의단"
mounted = ["schedule:hourly"]

[[bays]]
id = "intake"
title = "입구"
modules = ["group:ga"]

[[bays]]
id = "parallel-council"
title = "병렬 심의단"
modules = ["keeper:a", "keeper:b", "keeper:c", "keeper:d"]

[[bays]]
id = "synthesis"
title = "종합"
modules = ["keeper:na"]
```

- `[patch].mounted` (선택): 문자열 배열이며 각 원소는 `parse_module_addr` 를 통과해야 하고 중복을 금지한다(`[[bays]]` 에 적힌 모듈은 암묵적으로 마운트되므로 중복 나열하지 않아도 유지된다).
- `[[bays]]` 허용 키는 `id` (필수, `slug`), `title` (선택, 문자열, 생략·공백 시 `id` 로 정규화), `modules` (필수, 비어 있지 않은 문자열 배열 — 각 원소는 `parse_module_addr` 통과 필수) 세 가지뿐이다. 알 수 없는 키는 즉시 거절한다(`strict_parse_no_default`).
- 중복 `bay.id`, 빈 `modules`, 서로 다른 단(또는 같은 단 안)에 동일 `module_addr` 중복 핀은 각각 `Duplicate_bay_id`, `Empty_bay_modules`, `Duplicate_module_pin` 으로 거절한다.
- **통합 전 엄격 파서 순서 주의**: 열린 형제 스택 `#57829` (`#57826` `Patchbay_toml.parse_toml`)는 알 수 없는 최상위 키와 `[patch]` 키를 거절한다. 따라서 **후속 통합 단계에서 `Patchbay_toml.patch_doc` 에 `mounted` · `bays` 를 연결하고 `Mutation.savePatch` 왕복에서 두 필드를 보존하기 전까지는** 운영 `<config_root>/patches/*.toml` 에 `mounted` / `[[bays]]` 를 기록하지 않는다.

### 5.2 다중 패치 무턴 순환 및 권한 불변식

- `validate_turnless_cycles` 는 `Mod_keeper` / `Mod_group` (`Turn_bearing`)에서 간선을 끊고, `Mod_utility` (패치별 `(patch_id, slug)` 격리), `Mod_addon` (패치 간 `(run_id, installation_id)` 공유), `Mod_fusion` (패치 간 `slug` 공유) 유도 부분 그래프에 결정적 Tarjan SCC 를 실행한다.
  - 순수 `Mod_utility` SCC -> `Combinational_utility_cycle of string list`
  - `Mod_addon` 또는 `Mod_fusion` 이 포함된 SCC -> `Turnless_async_cycle of { patch_ids : string list; path : string list }`
- `requires_operator_authority_in_port` 는 `In_addon_act _` 와 `In_fusion_deliberate` 에 대해 `true` 를 반환한다(2단계 권한 `operator_authority = true` 필수).

### 5.3 롤아웃 연결

| 단계 | 범위 | 비고 |
|---|---|---|
| **L1 (본 RFC)** | 14종 1급 모듈 주소·포트 규격, Un-Bucketing 법칙, N-Bay 4단계 레이아웃 대수, `[[bays]]` TOML 문법 | `docs/rfc/RFC-patchbay-stages-first-class-modules-across-bays.md` |
| **L2 (`masc.patchbay_stage`)** | 순수 OCaml 라이브러리 `Patchbay_first_class` + `Patchbay_bay_layout` + `test/patchbay_stage/test_patchbay_stage.ml` | `#57829` 와 파일 중복 0건 |
| **L3 (`Patchbay_sticky_dock`)** | 드래깅 · 슈미트 트리거 마그네틱 스티키 스냅 · 스티키 시점 인테이크 질문 상태 머신 + `test/patchbay_stage/test_patchbay_sticky_dock.ml` | `#57829` 와 파일 중복 0건 |
| **L4 (`masc.patchbay_fusion`, `#57900`)** | 독립 라이브러리 `lib/patchbay_fusion/` (`Fusion_evidence_store`, `Patchbay_fusion_receipt` — 3단계 `Terminal_pending_emit` 영수증·`recover_all`·Sample & Hold, 영수증 파일명 `<64-hex>.json`) + `test/patchbay_fusion/test_patchbay_fusion.ml` | 순수 `lib/fusion_core/` 에 `fs_compat`/Eio 의존을 끌어들이지 않기 위한 **영구 배치**. 후속 통합 때 이동·복제 없이 `lib/fusion/` 과 `lib/patchbay/` 가 직접 링크한다. `#57829` 와 파일 중복 0건. |
| **후속 통합 (`#57829` 착지 후)** | `lib/patchbay/` · `lib/graphql_patchbay.ml` (`Query.patchbay.bays`, `savePatch` `mounted`/`[[bays]]` 왕복 보존) · `lib/fusion_core/` (`fusion_request`/`Fusion_run_registry.run` 의 순수 `fusion_delivery_target` 일반화) · `lib/fusion/` 및 `lib/patchbay/` 에 `masc.patchbay_fusion` (`Fusion_evidence_store` · 3단계 영수증 · `recover_all` · Sample & Hold) 직접 링크 · 대시보드 N-Bay 가로 레일 + `+ 모듈 꽂기` 서랍 + 스티키 인테이크 팝오버 연결 | **단일 정본 교체 (`legacy_residue`)**: `#57829` 의 6-생성자 `Patchbay_signal.module_addr`(`Mod_domain`), 7-생성자 `payload_ref_kind`, `Turnless_addon_cycle`/`validate_patch_union`, 고정 3열/2선반 UI 배치를 `Patchbay_first_class` 의 14-생성자 `module_addr` · 11-생성자 `payload_ref_kind` · `Turnless_async_cycle`/`validate_turnless_cycles` · N-Bay 배치로 **직접 대체·삭제**하며 이중 대수나 호환 어댑터를 남기지 않는다. |

## 6. 드래깅 · 마그네틱 스티키 스냅 · 스티키 인테이크 질문 계약 (`Patchbay_sticky_dock`)

유로랙/모듈러 신스 감각을 대시보드에서 완성하려면 카드를 **드래그해 단(Bay)이나 케이블 위에 자석처럼 붙이고(sticky)**, 붙는 순간 추가로 결정이 필요한 항목이 있으면 **흡착된 상태 그대로 짧은 질문이나 입력을 받아** 즉시 유효한 패치로 커밋해야 한다.

### 6.1 두 가지 드래그 표면

1. **모듈 레일 · 인라인 케이블 스플라이스 드래그** (`Drag_module_bound of module_addr` | `Drag_module_template of module_template`)
   - `Snap_bay_gap { insert_index }` (`0 .. K`): 기존 단의 앞·사이·뒤에 새 직렬 신호 단을 열어 직렬 체인(`-a-b-c-d-e-`)을 확장한다.
   - `Snap_bay_slot { bay_index; slot_index }` (`0 .. M_b`): 기존 단의 수직 슬롯에 도킹해 병렬 심의단(`가 -- {a|b|c|d} -- 나`)을 쌓거나 수직 순서를 재정렬한다.
   - `Snap_cable_splice { cable_id }`: 기존 케이블 `u.out.p -> w.in.q` 위에 양방향 모듈 `M` 을 얹어 `u -> M -> w` 로 인라인 분할한다(출력 전용 모듈은 `Refuse_output_only_target` 으로 거절).
2. **케이블 플러그 · 카드 전체 드래그** (`Drag_cable_from_jack of out_jack` | `Drag_cable_from_card of module_addr`)
   - `Snap_in_jack of in_jack`: 특정 수신 잭 소켓에 직접 흡착한다.
   - `Snap_in_card of module_addr`: 모듈 카드 전체에 흡착한다(호환 `In` 포트가 1개뿐이면 즉시 연결, 2개 이상이면 스티키 인테이크에서 선택).

### 6.2 슈미트 트리거 히스테리시스 스티키 스냅 (`resolve_pointer_snap`)

- 흡착·해제·전환 반경은 호출자가 `validate_thresholds` 로만 생성할 수 있는 private 레코드 `snap_thresholds = private { acquire_radius : float; release_radius : float; switch_margin : float }` (`0.0 < acquire_radius <= release_radius`, `0.0 < switch_margin <= release_radius`, 모두 유한 실수)로 검증한다. 미검증 값은 `resolve_pointer_snap`·`move_drag` 에 전달할 수 없다.
- 모든 후보는 흡착 전 `evaluate_target_compatibility` 로 사전 검사한다:
  - `operator_authority = true` 패치의 모든 변경(모듈 이동·스플라이스·배선) 및 `in.act:*`·`fusion:*.in.deliberate` 배선은 `is_admin = true`(`CanAdmin`)일 때만 허용하며, 비관리자는 이미 승격된 패치에서도 `Refuse_operator_authority_required` 로 fail-closed 거절한다(`RFC-a-patch-cable-connects-named-jacks-across-modules.md` §0.6).
  - 출력 전용 수신 거절(`Refuse_output_only_target`)
  - 호환 포트 부재(`Refuse_no_compatible_ports`)
  - 비호환 `Payload_ref` 거절(`Refuse_incompatible_payload_refs` — `Patchbay_first_class.validate_cable_payload_refs` / `Disjoint_payload_refs`, 예: `out.all_idle` → `fusion:*.in.deliberate`, `schedule:*.out.tick` · `board:*.out.post_published` → `group:*.in.route_owner`)
  - 단일/다중 패치 Tarjan SCC 무턴 순환(`Refuse_turnless_cycle`)
  - 기준 패치 레이아웃 오류(`Refuse_invalid_patch_layout of Patchbay_bay_layout.layout_error` — 중복 `bay.id`·`cable.id` 등)
  - 범위 밖 도킹(`Refuse_out_of_bounds_dock`)
  - 대상 케이블 미존재(`Refuse_cable_not_found`)
  - 동일 `(from_jack, to_jack)` 중복 케이블(`Refuse_duplicate_cable` — 잭 드래그뿐 아니라 `Drag_cable_from_card`·`Snap_in_card`·`Snap_cable_splice` 에서도 모든 호환 포트 쌍이 이미 연결돼 있으면 흡착 전 거절)
  - 드래그 주체-타깃 불일치(`Refuse_invalid_subject_target_pair`)
- **비호환 후보는 절대 자석 흡착하지 않으며**, `acquire_radius` 안에 들어온 가장 가까운 비호환 후보는 `Snap_near_refused` 로 사유만 보고한다.
- 이미 흡착된 호환 타깃(`current_latch`)은 포인터가 `release_radius` 안에 있는 동안 유지되며, `acquire_radius` 안에 들어온 다른 호환 후보가 최소 거리 차 **`challenger.distance +. switch_margin <= kept.distance`** 를 만족할 때만 전환된다(빈 공간 해제뿐 아니라 인접 두 대상 중간점 왕복 손떨림 깜빡임까지 방지).

### 6.3 스티키 시점 인테이크 질문 상태 머신 (`Session_awaiting_intake`)

`docs/constitution.xml:428-433`(`<gates>`)과 `217-220`(`failure_keeps_evidence`)을 동시에 지킨다.

- **무질문 즉시 커밋 Fast Path**: 식별자·포트·권한이 이미 확정된 드롭(`keeper:e` 를 5단 끝에 도킹, `keeper:d` 를 `Bay 1` 에 수직 추가, 비순환 `keeper:a.out.turn_closed -> keeper:b.in.inbox` 배선, 단일 입출력 `Util_gate` 케이블 스플라이스 등)은 질문 없이 `Drop_committed of dock_commit` 을 즉시 반환한다.
- **질문 · 추가 입력이 열리는 5가지 조건 (`Drop_awaiting_intake`)**:
  1. **미바인딩 템플릿 모듈 도킹** (`Tpl_keeper`, `Tpl_group`, `Tpl_goal`, `Tpl_fusion`, `Tpl_board`, `Tpl_schedule`, `Tpl_connector`, `Tpl_addon`, `Tpl_tool`, `Tpl_utility_join` [`slots >= 2`], `Tpl_utility_gate` [`gate_expr`], `Tpl_utility_switch` [`branches >= 1`]).
  2. **다중 포트 카드 드롭** (`Group` 4종 폴리포닉 `In` 잭 + `quorum:<k>` 인원수 `k >= 1`, `Addon` `refresh` vs `act:<action>`, `Join` 슬롯 선택 — 미연결 첫 슬롯을 기본값으로 제안, `Drag_cable_from_card` 다중 `Out` 포트 선택).
  3. **관리자 운영자 보호 승격 확인 (`Q_confirm_operator_authority`)**: `operator_authority = false` 패치에 관리자(`is_admin = true`)가 `in.act:*` 또는 `fusion:*.in.deliberate` 를 연결할 때 `operator_authority = true` 승격 동의(비관리자는 `operator_authority` 값과 무관하게 보호 포트 및 이미 승격된 패치 변경 모두 스냅·커밋 시 fail-closed 거절).
  4. **피드백 루프 폐쇄 시 안전 질문 및 포트별 기본값**: 직접 배선과 인라인 케이블 스플라이스(`Snap_cable_splice` 의 분할 케이블 `c_in`, `c_out` 각각) 모두 추가 간선이 `dst ->* src` 순환(자기 루프 포함)을 만들면 `exclude_actor` (기본 `true`)와 `wake_mode` (`now | at_tick | carry`)를 확인한다(템플릿 스플라이스가 입력된 이름으로 순환을 닫는 경우에도 커밋 직전 피드백 질문을 덧붙여 확인). 비순환 케이블을 포함한 모든 케이블은 포트별 기본값(`dispatch_one` → `exclude_actor = true`, `broadcast` → `Wake_at_tick`, 그 외 `Wake_now`)을 동일하게 적용한다.
  5. **다중 분기 인라인 스플라이스**: 기존 바인딩 모듈(`Util_switch`, `Group`, 다중 출력 `Addon`)뿐 아니라 템플릿 스플라이스(`Tpl_group`, `Tpl_utility_switch`, `Tpl_addon`)에서도 하류로 이어질 `out_port`(`branch:<name>` 또는 분기 이름)를 필수 질문(`required = true`)으로 선택한다.
- **스티키 고정 및 실패 증거 보존**: `Session_awaiting_intake` 상태에서는 포인터 이동(`move_drag`)이 흡착된 `latch` 를 풀지 않는다. `submit_intake` 가 잘못된 답변을 받으면 `Error (preserved_session, intake_error)` 를 반환하며 `latch` 와 누적 `draft_answers` 를 그대로 보존한다. 유효한 답변이면 `[[bays]]` 고정 핀 갱신(자동 단 승격 포함) · `validate_turnless_cycles` · `Patchbay_bay_layout.compute` 를 통과한 `dock_commit` 을 돌려주고 `Session_idle` 로 복귀한다. `cancel_session` 은 부분 변경 없이 `Session_idle` 로 취소한다.

### 6.4 GraphQL 로 여는 방법 (`Query.patchbayDock`, `Query.patchbayDockTargets`)

대시보드 편집기는 초안을 고치다가 「저장」에서 한 번 쓴다. 도킹도 그 초안 위에서 일어난다. 그래서 서버는 드래그 세션을 들고 있지 않고, 두 필드 모두 아무것도 저장하지 않는다.

- **`patchbayDock`**: 호출 한 번이 드롭 한 번이다. 화면은 저장 전 TOML, 놓는 것(`subject`), 놓는 곳(`target`), 지금까지의 답(`answers`)을 보낸다. 서버는 `Patchbay_sticky_dock` 을 그대로 돌려 넷 중 하나로 답한다.
  - `PatchbayDocked`: 드롭 뒤의 문서와 그 레이아웃. 화면은 이것을 새 초안으로 삼는다.
  - `PatchbayDockNeedsAnswers`: 질문 목록과, 방금 보낸 답이 왜 모자랐는지(`rejected`).
  - `PatchbayDockRefused`: 그 자리에 못 놓는 이유(§6.2 의 거절 종류).
  - `PatchValidationFailure`: 초안이 패치가 아니거나, 드롭 결과를 파서가 거절한다.
- **`patchbayDockTargets`**: 드래그를 시작할 때 후보 자리를 한 번에 보내 어디에 붙을 수 있는지 받는다. 화면은 붙을 수 있는 자리에만 자석을 건다.
- **답 규칙**: 화면은 보여 준 질문 모두에 답을 넣어 같은 드롭을 다시 보낸다. 손대지 않은 질문은 기본값을 넣는다. 답이 고리를 닫으면(§6.3 의 4) 질문이 늘어서 돌아온다.
- **화면에 남는 것**: 포인터 좌표와 히스테리시스(§6.2 의 반경 셋). 좌표는 화면만 안다.
- **입력 모양**: GraphQL 에는 입력 union 이 없다. `subject`·`target`·답은 종류마다 필드를 하나씩 두고 정확히 하나만 채운다. 둘 이상 채우거나 하나도 안 채우면 GraphQL 오류다.
- **권한**: 두 필드는 `savePatch` 와 같은 권한(`CanBroadcast`)을 요구한다. `in.act:*`·`in.deliberate` 배선과 승격된 패치 변경은 §6.2 대로 `CanAdmin` 일 때만 붙는다.
- **이름 목록**: 질문의 추천 값은 설치된 Add-on, 설정된 Keeper, 그룹, 도구, Goal 에서 온다. Fusion preset·sub-board·schedule 추천은 아직 없어서 그 질문은 id 를 직접 받는다.
- **새 케이블의 `when`·gate**: 드롭이 더한 케이블은 `when = "any"`, gate 없음으로 시작한다. 케이블을 둘로 자르면 원래 잭에서 나가는 쪽이 옛 `when` 과 gate 를 물려받는다. 그래서 자른다고 더 자주 발화하지 않는다.
