---
rfc: "patchbay-stages-first-class-modules-across-bays"
title: "패치베이가 1급 모듈을 개별 페이스플레이트로 세우고 신호 단(Bay)을 따라 직렬·병렬로 잇는다"
status: Draft
created: 2026-12-08
updated: 2026-12-12
author: jeong-sik
related: ["a-patch-cable-connects-named-jacks-across-modules", "keeper-group-is-a-config-file-that-names-its-goals", "lane-patch-feedback", "keeper-reaction-and-queue", "lane-declaration-operator-authority", "a-connector-reply-is-the-turns-answer", "the-server-names-no-keeper-for-its-own-work", "0482"]
---

# RFC patchbay-stages-first-class-modules-across-bays: 패치베이가 1급 모듈을 개별 페이스플레이트로 세우고 신호 단(Bay)을 따라 직렬·병렬로 잇는다

- 상태: **초안.** [RFC-a-patch-cable-connects-named-jacks-across-modules.md](RFC-a-patch-cable-connects-named-jacks-across-modules.md) 의 후속 확장 계약이다.
- 기준 코드 좌표: 처음 초안은 `origin/main` `97525d0aa29` 에서 읽었다.
- **2026-12-08 개정(§2.2, §7)**: 생산자가 없는 `Connector`·`Artifact`·`Candle` 모듈과 ref kind 를 지우고, 사건이 들리는 주소 집합, Goal `out.executing`, 서버가 내는 패치 템플릿, Goal 판정 알림과 측정 사건을 정한다. 기준 좌표는 `origin/main` `b75b585eff3` 다.
- **2026-12-09 개정(§7.7)**: 모든 케이블은 Keeper 큐 하나로 간다. 케이블은 깨우는 때(`now`·`at_tick`·`carry`)만 고른다. 패치베이의 예약 깨움과 carry 영수증을 지운다. 기준 좌표는 `origin/main` `e6c0891024e` 다.
- **2026-12-12 개정(§2, §2.4, §7.2, §7.4, §7.7.5)**: 예약 회차를 알리는 `schedule:<id>.out.tick` 과 `Schedule_occurrence_ref`, 패치 안에서 사건을 넘기는 `utility:<slug>`(Gate·Switch·Fusion 좌석), 그룹의 `in.quorum:<k>` 를 계약에 둔다. 엔진은 사건 사이에 기억하는 것이 없다. Task 의 생성과 판정도 이동처럼 backlog 의 outbox 행으로 남는다. 심의는 Add-on 출력과 동작 결과를 읽는다.
- 독립 구현 코어: `lib/patchbay_stage/` (`masc.patchbay_stage`: `Patchbay_first_class`, `Patchbay_bay_layout`) 는 순수 OCaml 코어다. 형제 Native Stack `#57829` (`lib/patchbay/`, `dashboard/src/workspaces/lanes/patchbay-*`)와 파일이 겹치지 않는다. 두 쪽 모두 2026-12-08 에 `main` 에 병합됐다(`#57825`~`#57828`, `#57868`).

## 0. 요약

1. **11-생성자 1급 모듈 우주 (`Patchbay_first_class.module_addr`)**: [RFC-a-patch-cable-connects-named-jacks-across-modules.md](RFC-a-patch-cable-connects-named-jacks-across-modules.md) 와 형제 스택 `#57829`(2026-12-08 병합)의 7종 패치베이 모듈에 더해 MASC 헌법(`docs/constitution.xml` `<domain>` · `<feature_surface>`)이 정의한 핵심 도메인·심의·자율·입출력 객체를 개별 주소가 있는 1급 모듈로 확장한다 — 개별 `Goal` (`goal:<goal_id>`), `Task` 세부 전이 포트(`domain:tasks`), `Verifier` (`domain:verifier`), `Fusion` 패널+심판 심의(`fusion:<profile_id>`), 개별 `Board` 서브보드(`board:<sub_board>`). 예약(`schedule:<id>`)과 유틸리티(`utility:<slug>`)도 같은 닫힌 합에 있다.
   - 각 새 출력 포트가 가리키는 불변 포인터(`9`-생성자 `payload_ref_kind`, `produced_ref_kinds`, `id`·`revision_digest`)는 §2.3 에서, `fusion:<slug>.in.deliberate` 의 실행 주체·수신 싱크·프롬프트 해소·결정적 `request_id`/호출 전 영속 영수증·`unknown outcome` 비재시도 규칙은 §2.4 에서 확정한다.
2. **개별 1급 페이스플레이트 법칙 (Un-Bucketing Law)**: `[[cables]]` 또는 `[[bays]]` 에서 참조되거나 명시적으로 마운트된 모든 모듈은 자기만의 독립 카드(1 vertex = 1 `module_addr`)로 랙에 선다. `All Keepers` / `All Domains` / `All Tools` 같은 묶음(bucket) 카드로 합치지 않으며, 미연결 카탈로그 항목은 검색 가능한 `+ 모듈 꽂기` 서랍에 둔다.
3. **N-Bay 신호 단(Stage Bay) 레이아웃 대수 (`Patchbay_bay_layout`)**: 모듈 종류가 아니라 **신호 흐름 위상(topology)** 과 선택적 **`[[bays]]` 고정 핀**으로 가로 단(`Bay 0 .. Bay K-1`)과 세로 슬롯(`Slot 0 .. Slot M-1`)을 계산한다.
   - **직렬 N-단 체인** (`- a - b - c - d - e -`)은 가로 5단(`Bay 0..4`)으로 펼쳐진다.
   - **다이아몬드 팬아웃 + 단 내부 수직 스파인 + 팬인** (`가 -> {a, b, c, d} -> 나` 와 `a - b - c - d` 수직 연결)은 단순 최장 경로 계단화가 아니라 **병렬 코호트 축약(Parallel Cohort Contraction)** 으로 `Bay 0 = [가]`, `Bay 1 = [a, b, c, d]`(수직 슬롯 `0..3`), `Bay 2 = [나]` 로 배치된다.
4. **닫힌 3분기 케이블 기하**: 모든 케이블은 `Forward_span | Intra_bay_vertical | Feedback_return` 세 변형 중 하나로 결정적 분류된다.
5. **무턴 순환 차단 일관성**: `Mod_fusion` 은 `Mod_addon` 과 마찬가지로 LLM 턴 경계가 아니므로, `Mod_keeper` 나 `Mod_group` 을 거치지 않고 `Mod_utility` · `Mod_addon` · `Mod_fusion` 만으로 닫히는 단일/다중 패치 순환은 결정적 Tarjan SCC 가 정적으로 거절한다. 유틸리티만으로 닫히면 `Combinational_utility_cycle`, Add-on·Fusion 이 끼면 `Turnless_async_cycle` 이다. `fusion:*.in.deliberate` 역시 `addon:*.in.act:*` 와 동일하게 `[patch].operator_authority = true` 를 요구한다. Keeper 턴을 지나더라도 아무도 고르지 않는 사건만으로 닫히는 순환은 §5.2 의 고리 규칙이 저장 때 거절한다.
6. **드래깅 · 마그네틱 스티키 도킹 · 스티키 시점 인테이크 질문 상태 머신 (`Patchbay_sticky_dock`)**: 모듈 레일/인라인 케이블 스플라이스 드래그와 케이블 플러그/카드 전체 드래그 모두 명시적 슈미트 트리거 히스테리시스(`acquire_radius <= release_radius`)와 사전 호환성·순환·권한 검증으로 자석 흡착하며, 식별자·포트·권한 승격·피드백 안전 옵션이 비어 있을 때만 흡착을 고정한 채(`Session_awaiting_intake`) 타입드 질문/추가 입력을 받는다(확정된 연결은 0-질문 즉시 커밋).

## 1. 문제 정의: 고정 섀시와 묶음 카드의 두 가지 한계

### 1.1 종류 기반 고정 열/선반 배치는 토폴로지를 무너뜨린다

고정 3열(`Sources | Utilities | Voices`) 또는 고정 2선반(`top: 원천·조건 | bot: 담당 그룹·실행`) 섀시는 모듈의 **신호 순서**가 아니라 **모듈 종류**로 물리 위치를 고정한다.

- `- a - b - c - d - e -` 처럼 `Keeper` 5명이나 `Group` 5개를 직렬 파이프라인으로 이으면 다섯 카드가 한 열(또는 한 선반)에 뭉쳐 U자 헤어핀 케이블만 쌓인다.
- `가 -- {a | b | c | d} -- 나` 처럼 팬아웃·팬인 사이에 `a - b - c - d` 수직 상호배선이 있는 다이아몬드 메시에서도 단순 DAG 최장 경로(`rank(v) = 1 + max pred`)를 그대로 쓰면 `가(0) -> a(1) -> b(2) -> c(3) -> d(4) -> 나(5)` 대각 계단으로 흩어져 병렬 심의단 구조가 보이지 않는다.

### 1.2 묶음 카드와 전역 도메인 싱글턴은 MASC 1급 객체를 가린다

- 개별 `Keeper`(`keeper:a`, `keeper:b`), 개별 `Tool`(`tool:masc_transition`), 개별 도메인을 하나의 "기본 이벤트" / "개인 키퍼" / "도구 실행" 카드로 접어 넣으면 `a` 와 `b` 를 서로 다른 단(Bay)에 세울 수 없다.
- 형제 스택 `#57829` (`lib/patchbay/`, 2026-12-08 병합)의 `domain:goals`, `domain:board` 는 `out.all` 외 전용 출력 포트가 없었고, 특정 `goal:<goal_id>` 나 특정 서브보드 `board:<sub_board>` 를 독립 모듈로 꽂을 수 없었다.
- 모듈러 신스의 **시계/LFO** 역할을 하는 `Schedule`(`lib/schedule/schedule_domain.mli`), **외부 입력** 역할을 하는 `Connector`(`lib/connector_trigger_policy.mli`), **병렬 패널+심판 심의** 역할을 하는 `Fusion`(`lib/fusion_core/fusion_types.mli`), **보상 원장** `Candle`(`lib/candle/`)이 패치베이 1급 주소 타입에 빠져 있었다. 2026-12-08 개정은 이 가운데 `Fusion` 만 남긴다(§7.4).

## 2. MASC 1급 모듈 우주 (11-Constructor Closed Sum `module_addr`)

`docs/constitution.xml:195-199`(`closed_sum_over_string`) 및 `201-205`(`strict_parse_no_default`)에 따라 모든 1급 모듈은 catch-all 문자열 비교 없이 11개 명시 생성자로 표현한다.

| # | 생성자 | 정규 주소 형식 | MASC SSOT 좌표 (`origin/main` `97525d0aa29`) | 무턴 고리 검사 | `Out` 잭 | `In` 잭 | 운영자 권한 필수 `In` |
|---|---|---|---|---|---|---|---|
| 1 | `Mod_keeper of string` | `keeper:<name>` | `lib/keeper/` | 고리를 닫지 않음 | `turn_closed`, `approval_requested`, `approval_approved`, `approval_rejected`, `task_submitted`, `task_created`, `verdict_approved`, `verdict_rejected`, `check_passed`, `check_failed`, `check_stopped`, `check_invalid`, `all` | `inbox` | 없음 |
| 2 | `Mod_group of slug` | `group:<slug>` | `<config_root>/groups/<id>.toml` | 고리를 닫지 않음 | `task_submitted`, `task_created`, `verdict_approved`, `verdict_rejected`, `turn_closed`, `approval_requested`, `approval_approved`, `approval_rejected`, `check_passed`, `check_failed`, `check_stopped`, `check_invalid`, `all_idle`, `all` | `dispatch_one`, `route_owner`, `broadcast`, `quorum:<k>` (`k >= 1`) | 없음 |
| 3 | `Mod_goal of goal_scope` | `goal:<goal_id>` \| `domain:goals` | `lib/goal/goal_phase.mli` | 출력 전용 | `phase_changed`, `executing`, `verifying`, `awaiting_confirmation`, `completed`, `blocked`, `paused`, `dropped`, `criterion_reviewed`, `all` | 없음 | — |
| 4 | `Mod_tasks` | `domain:tasks` | `lib/types/types_core.mli` | 출력 전용 | `task_submitted`, `task_created`, `task_claimed`, `task_started`, `task_done`, `task_cancelled`, `all` | 없음 | — |
| 5 | `Mod_verifier` | `domain:verifier` | `lib/completion_authority_agent.mli` | 출력 전용 | `verdict_approved`, `verdict_rejected`, `all` | 없음 | — |
| 6 | `Mod_fusion of slug` | `fusion:<slug>` | `lib/fusion_core/fusion_types.mli` | 정점 | `settled`, `degraded`, `all` | `deliberate` | **`in.deliberate`** |
| 7 | `Mod_board of board_scope` | `board:<slug>` \| `domain:board` | `lib/board_types/board_types.mli` | 출력 전용 | `post_published`, `comment_published`, `upvoted`, `all` | 없음 | — |
| 8 | `Mod_schedule of string` | `schedule:<id>` | `lib/schedule/` | 출력 전용 | `tick`, `all` | 없음 | — |
| 9 | `Mod_addon of { run_id; installation_id }` | `addon:<run_id>/<installation_id>` | `lib/lane_addon/` | 정점 | `<output_id>`, `action_completed:<action_id>`, `all` (`all`·`action_completed:` 예약) | `refresh`, `act:<action_id>` | **`in.act:<action_id>`** |
| 10 | `Mod_tool of string` | `tool:<tool_name>` | MCP `Tap Out` | 출력 전용 | `called`, `succeeded`, `failed`, `all` | 없음 | — |
| 11 | `Mod_utility of slug` | `utility:<slug>` | 패치의 `[[utilities]]` (`Patchbay_signal.utility_spec`) | 정점 (패치마다 따로) | `fire` (Gate·Fusion 좌석), `branch:<name>` (Switch) | `trigger` | 없음 |

```ocaml
type slug = private string

type goal_scope =
  | All_goals
  | Specific_goal of string

type board_scope =
  | All_boards
  | Sub_board of slug

type module_addr =
  | Mod_keeper of string
  | Mod_group of slug
  | Mod_goal of goal_scope
  | Mod_tasks
  | Mod_verifier
  | Mod_fusion of slug
  | Mod_board of board_scope
  | Mod_schedule of string
  | Mod_addon of { run_id : string; installation_id : string }
  | Mod_tool of string
  | Mod_utility of slug
```

### 2.1 식별자 및 엄격 파싱 규칙

- `slug` 는 `[a-z0-9]+(-[a-z0-9]+)*`, 길이 `1..64` 만 허용한다(`RFC-keeper-group-is-a-config-file-that-names-its-goals` D1과 동일).
- 비-slug 식별자(`keeper:<name>`, `goal:<goal_id>`, `schedule:<id>`, `tool:<name>`, `addon:<run_id>/<installation_id>`)는 공백·`.` 을 포함하지 않는 비어 있지 않은 문자열이어야 하며, 알 수 없는 접두사·빈 값·중복 `.out.` / `.in.` 구분자는 기본값으로 누르지 않고 `Error` 로 거절한다.
- 출력 전용 모듈(`Mod_goal`, `Mod_tasks`, `Mod_verifier`, `Mod_board`, `Mod_schedule`, `Mod_tool`)을 `in_jack` 수신 대상으로 지정하면 `Incompatible_module_port` 로 정적 거절한다.
- **`Fusion` 헌법 정합성 (`docs/constitution.xml:167-177`)**: `fusion:<profile_id>` 의 `in.deliberate` 는 다중 모델 패널+심판 실행을 유발하므로 수치 패널 cap 이나 합성 fan-out timeout 을 두지 않으며, free-text 패널 답변 계약을 유지한다. 토폴로지는 `lib/fusion_core/fusion_types.mli` 의 닫힌 합을 그대로 따른다.

### 2.2 사건이 들리는 주소

- 사건 하나는 출처 모듈 하나(`envelope.source`)를 가진다. 엔진은 출처와 사실에서 그 사건이 들리는 주소 집합을 만든다(`Patchbay_engine.heard_at`). 케이블의 출발 모듈이 이 집합에 있으면 케이블이 울린다.
- 사건을 다시 내지 않는다. 그래서 사건 id 는 하나이고, 한 케이블은 사건 하나에 한 번만 울린다.

| 출처와 사실 | 들리는 주소 |
|---|---|
| `goal:<id>` 의 모든 사실 | `goal:<id>`, `domain:goals` |
| `board:<slug>` 의 모든 사실 | `board:<slug>`, `domain:board` |
| `domain:tasks` 의 `task_submitted`·`task_created` (actor `K`) | `domain:tasks`, `keeper:K`, `group:G(K)` |
| `domain:tasks` 의 나머지 전이 | `domain:tasks` |
| `domain:verifier` 의 판정 (작업을 제출한 Keeper `P`) | `domain:verifier`, `keeper:P`, `group:G(P)` |
| `keeper:K` 의 `turn_closed` | `keeper:K`, `group:G(K)` |
| `keeper:K` 의 승인 사건(`approval_requested`·`approval_approved`·`approval_rejected`) | `keeper:K`, `group:G(K)` |
| `group:G` 의 검사 끝(`check_passed`·`check_failed`·`check_stopped`·`check_invalid`) (검사를 시작한 Keeper `K`) | `group:G`, `keeper:K` |
| 그 밖의 사실 | 출처 하나 |

- `G(K)` 는 그 사건을 라우팅할 때 읽은 그룹 명단에서 정한다. 그룹에 속하지 않은 Keeper 는 그룹 주소가 없다.
- 명단이 빈 그룹으로 가는 케이블은 전하지 않는다(`Withheld_no_member`). 통과 기록에 「구성원 없음」(`no_group_member`)을 적는다. 그룹 파일이나 Keeper 선언을 읽지 못해 명단을 모르면 「구성원을 읽지 못함」(`group_members_unread`)을 적는다. 그룹은 사건을 쌓아 두지 않는다. 나중에 구성원이 생겨도 지나간 사건을 다시 보내지 않는다.
- `task_created` 의 `K` 는 Task 를 만든 이(`created_by`)다. 만든 이가 없는 Task 는 `domain:tasks` 에서만 들린다. Task 를 만드는 커밋이 사건 행을 backlog 의 outbox 에 같이 쓴다(§7.7.5). 라우팅은 만들 때 잡은 잠금이 모두 풀린 뒤에 한다. backlog 잠금과, Goal 아래에서 만들면 Goal 저장소 잠금까지다. 라우팅이 실패해도 Task 는 만들어져 있고 행은 outbox 에 남는다. Goal 아래에서 만든 Task 의 사건은 그 Goal 을 가리키는 `goal` 포인터를 함께 싣는다. 그 뒤의 Task 사건과 판정도 Task 가 연결된 Goal 을 가리킨다(§2.3).
- 판정의 `P` 는 판정 hook 이 받는 `producer` 다. 판정을 내린 주체(검증 실행, 운영자)는 지금처럼 `actor` 로 남는다.
- 승인 사건의 `K` 는 도구 호출이 승인을 기다리는 Keeper 다. 결정한 사람이나 Auto Judge 가 아니다(§7.5).
- 검사 끝의 `G` 는 그 검사를 정의한 그룹이다. 실행 기록에 적힌 값이라서, `K` 가 그사이 다른 그룹으로 옮겨도 바뀌지 않는다. `K` 가 지금 속한 그룹에서는 들리지 않는다.
- 거절된 작업의 producer Keeper 는 케이블 없이도 깨어난다. 내장 durable 전달이 거절을 그 Keeper 큐에 먼저 넣는다(`lib/completion_authority_wakeup.mli:1-8`). 이 길은 그대로 둔다. `keeper:P.out.verdict_*` 는 그 밖의 반응에 쓴다. 예: 그룹이나 다른 Keeper 를 깨운다.
- 한 번의 라우팅에서 사건 하나는 한 Keeper 를 많아야 한 번 깨운다. 깨우기는 `(keeper, event_id)` 로 합친다. 그래서 한 패치에 `keeper:K.out.all` 과 `group:G.out.all` 케이블이 같이 있어도 같은 대상을 두 번 깨우지 않는다.
- 주소 집합은 엔진 한 곳에서 만든다. 생산자는 출처 하나만 정한다.

### 2.3 9종 `payload_ref_kind` 와 포트별 `Payload_ref` 계약

[RFC-a-patch-cable-connects-named-jacks-across-modules.md](RFC-a-patch-cable-connects-named-jacks-across-modules.md) §3 의 「원문 금지, 불변 포인터 전용」 규칙을 새 모듈 출력 잭에서도 깨뜨리지 않기 위해 닫힌 합 `payload_ref_kind` 는 생산자가 싣는 **9종**이다(§7.4).

```ocaml
type payload_ref_kind =
  | Task_ref
  | Goal_ref
  | Verification_ref
  | Addon_output_ref
  | Board_post_ref
  | Fusion_run_ref
  | Schedule_occurrence_ref
  | Walk_result_ref
  | Check_ref
```

| 생성자 | wire 태그 | `id` 형식 | 권위 있는 저장소 좌표 | `revision_digest` 정의 |
|---|---|---|---|---|
| `Task_ref` | `"task"` | `task_id` | `lib/types/types_core.mli` (backlog) | `전이 ^ ":" ^ sha256(task_id, 전이, 전이 내용)`. 전이 내용은 앞뒤 상태, 그 상태가 적은 사람(맡은·제출한·끝낸 사람), 메모, 이유, 이 전이가 쓴 `handoff_context`(결과·증거)의 digest 다. 판정이 낸 완료는 판정한 주체도 묶는다. 시각과 verification id 는 넣지 않는다 |
| `Goal_ref` | `"goal"` | `goal_id` | `lib/goal/goal_phase.mli` / `goal_store.mli` | `sha256(goal_id, Goal_phase, criterion_revision, 고리 밖 주체가 낸 마지막 단계 행의 event_id, 그 criterion_revision 의 마지막 검토 결과)` (§7.3) |
| `Verification_ref` | `"verification"` | `verification_id` | `lib/completion_authority_agent.mli` | `verdict_tag ^ ":" ^ verification_id` (`approved` \| `rejected`) |
| `Addon_output_ref` | `"addon_output"` | `run_id ^ "/" ^ installation_id ^ ":" ^ (output_id \| "act:" ^ action_id)` | `lib/lane_addon/` | 관측은 `sha256(instance_id, commit 순번)`, 동작은 확정된 결과의 `sha256` |
| `Board_post_ref` | `"board_post"` | `post_id` (댓글 `post_id ^ "#c:" ^ comment_id`, 추천 `post_id ^ "#v:" ^ voter`) | `lib/board/` | 사건 id. 글의 내용은 넣지 않는다(§7.2) |
| `Fusion_run_ref` | `"fusion_run"` | `run_id` (`fusion_request.run_id`) | **`Fusion_evidence_store` (신규 추가, 통합 단계)**: `<base-path>/.masc/fusion/evidence/<run_id>.json` (현행 `Fusion_run_registry.run` `lib/fusion_core/fusion_run_registry.mli:54-73` 는 수명주기 메타데이터와 요약 `outcome` 만 저장하고 `Keeper_msg_async` 증거 전달은 `keeper_name` continuation channel 에 묶여 있으므로, Keeper 비의존 증거 저장소를 별도 추가한다) | 정규 `Fusion_types.deliberation_evidence` JSON (`lib/fusion_core/fusion_types.mli:445`) 또는 종단 degrade 봉투 `{ run_id; degraded_reason }` 파일의 `sha256` |
| `Schedule_occurrence_ref` | `"schedule_occurrence"` | `occurrence_id` | `lib/schedule/` (예약 회차) | `occurrence_id` 그대로 |
| `Walk_result_ref` | `"walk_result"` | `"patch-walk:" ^ sha256(패치, walk, 들어온 사건)` (영수증 id) | `lib/patch_walk_store/` (walk 영수증과 답 파일) | 답 파일의 `sha256` ([walk RFC](RFC-a-patch-cable-runs-a-named-keeper-walk.md) §3.5) |
| `Check_ref` | `"check"` | 검사 실행 id | `<base-path>/.masc/keeper-check-runs.jsonl` (`Keeper_check_run_record`) | `sha256(실행 id, 시작할 때 적은 값, 끝난 시각, 결과)` ([검사 RFC](RFC-a-production-template-brings-qualified-desks-and-typed-checks.md) §4 D3) |

- **포트별 `produced_ref_kinds`** (43개 `out_port` 생성자 망라 매칭 — 형제 스택 `#57826` `22a706398c99` `Patchbay_signal.produced_ref_kinds` 의 **엄격한 상위집합**을 유지해 기존 `goal:<id>` · `has_ref:*` 필터를 좁히지 않는다):
  - **순수 상태 펄스 (`[]`)**: `Out_group_all_idle`, `Out_walk_blocked`, `Out_walk_failed` (가리킬 문서가 없는 신호. 막힌 walk 와 실패한 walk 는 까닭 코드만 싣는다).
  - **와일드카드 · 통과 · 원 봉투 포워딩 포트 (`all_payload_ref_kinds`)**: `Out_all`, `Out_turn_closed`, `Out_addon_action_completed _`, `Out_tool_called`, `Out_tool_succeeded`, `Out_tool_failed`, `Out_utility_fire`, `Out_switch_branch _`. 유틸리티는 받은 봉투를 그대로 넘긴다.
  - **전용 도메인·모듈 출력**:
    - `Out_task_submitted | Out_task_created | Out_task_claimed | Out_task_started | Out_task_done | Out_task_cancelled` → `[Task_ref; Goal_ref]` (`#57826` 의 `goal:<id>` 필터 보존)
      - Task 사건은 Task 가 연결된 Goal 마다 `goal` 포인터를 하나씩 싣는다. 연결된 Goal 이 없으면 싣지 않는다.
      - `task_created` 는 Task 를 만든 Goal 을 쓴다. 그 뒤의 전이와 판정은 커밋할 때 Goal–Task 연결 기록(`goal_task_links.json`)을 읽어 사건 행에 적는다.
      - 그때 연결 기록을 읽지 못하면 행에 「아직 못 읽음」으로 적는다. 그 Task 의 연결을 바꾸는 다음 커밋이 행에 연결을 적는다. 그 전에 라우팅되면 라우팅할 때 읽는다. 그때도 못 읽으면 사건은 Goal 포인터 없이 나가고, Goal 을 요구하는 케이블은 통과 기록에 그렇게 남긴다.
      - 연결 기록을 읽지 못하면 Task 와 까닭을 경고로 남기고, `goal` 포인터 없이 사건을 보낸다. 그 사건이 울린 케이블 가운데 `when` 이 `goal:<id>` 나 `has_ref:goal` 인 케이블은 전하지 않고, 통과 기록에 「전하지 않음」 줄을 적는다(§7.7.8).
      - 이 `goal` 포인터의 revision 은 Goal 의 것이 아니다. 그 사건의 Task revision 을 그대로 쓴다.
    - `Out_approval_requested | Out_approval_approved | Out_approval_rejected` → `[Task_ref; Goal_ref]`
      - 승인 사건은 요청이 적은 Task 와, 그 Task 에 연결된 Goal 을 가리킨다. Task 를 적지 않은 요청의 사건은 포인터가 없다(§7.5).
    - `Out_verdict_approved | Out_verdict_rejected` → `[Verification_ref; Task_ref; Goal_ref]`
      - 판정도 같은 연결 기록을 읽어 Goal 마다 `goal` 포인터를 싣는다. revision 은 판정의 `task` 포인터와 같은 verification id 다.
    - `Out_check_passed | Out_check_failed | Out_check_stopped | Out_check_invalid` → `[Check_ref; Task_ref; Goal_ref]`
      - Goal 연결은 끝을 사건으로 낼 때 읽는다. 판정처럼 Goal 마다 `goal` 포인터를 하나씩 싣고, 세 포인터 모두 revision 은 그 끝의 digest 다.
    - `Out_goal_phase_changed | Out_goal_executing | Out_goal_verifying | Out_goal_awaiting_confirmation | Out_goal_completed | Out_goal_blocked | Out_goal_paused | Out_goal_dropped | Out_goal_criterion_reviewed` → `[Goal_ref]`
    - `Out_fusion_settled | Out_fusion_degraded` → `[Fusion_run_ref]`
    - `Out_board_post_published | Out_board_comment_published | Out_board_upvoted` → `[Board_post_ref]`
    - `Out_addon_output _` → `[Addon_output_ref]`
    - `Out_schedule_tick` → `[Schedule_occurrence_ref]`
    - `Out_walk_answered` → `[Walk_result_ref]`
- **입력 포트별 `required_refs_of_in_port`** (`type ref_requirement = Req_any | Req_all_of of payload_ref_kind list | Req_at_least_one_of of payload_ref_kind list`):
  - `In_group_route_owner` → `Req_all_of [Task_ref]` (`produced_ref_kinds` 에 `Task_ref` 필수; 예: `board:*.out.post_published` → `group:*.in.route_owner` 는 `Disjoint_payload_refs` 로 정적 거절, 반면 `out.task_submitted` · `out.verdict_*` · `out.turn_closed` 는 허용).
  - `In_fusion_deliberate` → `Req_at_least_one_of all_payload_ref_kinds` (읽을 수 있는 참조를 최소 1종 생산하는 출력만 허용; `Out_group_all_idle` 연결은 저장/스냅 시점에 `Disjoint_payload_refs` 로 정적 거절).
  - 그 외 모든 `in_port` → `Req_any`.

### 2.4 `fusion:<slug>.in.deliberate` 실행 · 영수증 · 복구 계약

`addon:*.in.act:<action_id>` (`RFC-a-patch-cable-connects-named-jacks-across-modules.md` §2)와 대칭이 되도록, 패치 케이블이 `fusion:<slug>.in.deliberate` 를 직접 깨울 때의 입력·권한·중복 방지·복구 규칙을 다음 항으로 적는다(`lib/fusion_core/fusion_types.mli`, [RFC-the-server-names-no-keeper-for-its-own-work.md](RFC-the-server-names-no-keeper-for-its-own-work.md) 준수). 실행은 `lib/patchbay_fusion_host.ml` 이 한다.

1. **권한 및 실행 주체 (`actor` / authority)**: `in.deliberate` 케이블을 하나 이상 선언한 패치는 `[patch].operator_authority = true` 가 필수다(TOML 파서, `authorize_write`, GraphQL `savePatch`, UI/스티키 도킹 일관 강제). 런타임은 가짜 Keeper 이름을 빌리지 않고 Keeper 없이 실행하며 `preset = <slug>` (`runtime.toml` `[fusion.presets.<slug>]`, 미존재 시 `Preset_unknown <slug>` fail-closed), `web_tools = false` (`Fusion_policy.judge_web_tools_of ~req_web_tools:false` 로 `[fusion.presets.<slug>]` 각 seat 이 선언한 `web_tools` 설정만 따르며 비활성 seat 에 웹 도구를 강제 주입하지 않음), `trigger = Fusion_types.Operator_requested`, `depth = Fusion_depth.Top` (`Nested` 는 `Depth_exceeded` 로 재귀 차단), `roster = Fusion_types.preset_roster` 를 채운다.
2. **받는 쪽과 증거 저장소 (`Fusion_evidence_store`)**: 심의 요청(`fusion_request`)은 결과를 누가 받는지 싣지 않는다. 계산(`Fusion_orchestrator.compute`)은 그 값을 쓰지 않는다. Keeper 가 부른 심의는 결과를 전하는 쪽(`Fusion_delivery_projector`)이 Keeper 이름을 따로 안다. 패치 케이블이 부른 심의는 Keeper 의 Board 글도, chat lane 도, `Keeper_msg_async` 도 쓰지 않는다. `Fusion_run_registry` 에도 올리지 않는다. 그 등록부의 `run.keeper` 는 「내 실행」을 가르는 키라서, Keeper 없는 실행을 올리면 가짜 이름이 필요해진다.
   끝난 심의는 `Fusion_evidence_store` (`<base-path>/.masc/fusion/evidence/<run_id>.json`, 임시 파일 작성 + `rename`)에 한 번 적힌다. 기록은 심판이 답을 낸 `deliberation_evidence` 이거나, 답 없이 끝난 까닭(`degrade_reason`)이다. 기록의 `target` 은 `Patchbay_signal_target { patch_id; cable_id }` 다. 그 뒤 `Fusion_run_ref { id = run_id; revision_digest = <증거 파일 digest> }` 포인터 하나만 `fusion:<slug>.out.settled` (심판이 답을 냄) 또는 `fusion:<slug>.out.degraded` (정책 거절, 패널 정족수 미달, 심판 실패, 포인터를 못 읽음, 재시작이나 예외로 끊김)로 낸다. 낸 주체(`actor`)는 없다.
3. **`prompt` 구성 (포인터가 가리키는 기록을 읽는다)**: 케이블은 글을 싣지 않고 `refs : payload_ref list` 만 전한다. 포인터가 하나도 없는 사건은 심의를 시작하지 않는다. 통과 기록에 「포인터 없음」(`No_pointer`)으로 남고 영수증·증거·사건은 생기지 않는다. 포인터가 있으면 `Patchbay_fusion_brief` 가 기록을 읽는다. Task, Goal, Board 글과 그 댓글은 **지금 값**으로 읽는다. 앞선 심의의 증거, Add-on 사건의 기록, walk 의 답은 포인터의 리비전이 가리키는 것을 읽는다. 서명된 웹훅의 사건은 받은 본문을 읽는다. 그 밖의 종류(판정, 예약 회차)는 종류·id·리비전 이름만 적는다. 글로 읽을 포인터가 하나도 없거나 읽기에 실패하면 모델을 부르지 않고 `Ref_resolution_failed` 로 `out.degraded` 를 낸다. Task·Goal·Board 포인터의 리비전은 내용 digest 가 아니라 사건·줄 id 라서 대조할 값이 없다.
   - Add-on 사건의 기록은 둘이다(`Patchbay_addon_evidence`). 출력 사건은 그 commit 의 관찰에서 출력 포트가 고른 행이다. 동작 완료 사건은 워커가 확정한 결과다.
   - 출력 포인터의 리비전은 instance 와 commit 순번에서 만든 digest 다. 그 Add-on 의 Lane binding 이 commit 했다고 적은 순번 가운데 리비전이 같은 것을 찾아 그 순번의 관찰을 읽는다. 뒤에 새 관찰이 생겨도 그 순번을 읽는다. 관찰의 `sources` 는 워커의 비공개 인자를 담을 수 있어 읽지 않는다.
   - 동작 완료는 사건 id 에서 요청 id 를 되짚어 영수증을 찾는다. 영수증이 확정이고 리비전이 포인터와 같을 때만, 그 instance 가 보관한 동작 기록에서 결과를 읽는다.
   - 읽는 권한은 운영자 설정이다(`Lane_addon_sources.Operator_configuration`). 심의를 부르는 케이블은 운영자 전용 패치에만 있다. Board 글은 Board 가 이름을 모르는 독자로 읽으므로 Direct 글은 읽히지 않는다. `prompt` 는 사건을 말하는 한 문장과 읽은 기록이다. 패널과 심판이 무엇을 할지는 `[fusion.presets.<slug>]` 의 지시문이 정한다.
4. **결정적 `request_id` (`run_id`)**:
   `request_id = "patchbay-fusion:" ^ sha256_hex(len_prefixed [patch_id; cable_id; preset_slug; subject_key; event_id])`
   로 만들고 `fusion_request.run_id`, 증거 파일 이름, `Fusion_run_ref.id` 로 그대로 쓴다. 같은 사건이 다시 오면 같은 요청이라 아무것도 시작하지 않는다. 같은 주제의 다음 사건은 새 요청이다. 심의가 낸 사건의 id 는 `"pb-fusion-" ^ <request_id 의 hex>` 라서, 재시작 뒤 다시 내도 Keeper 큐의 같은 행이다.
5. **3단계 크래시 안전 영수증 (`persist_before_model_call` + `unknown outcome` 비재시도 + 미방출 신호 재방출 — 신규 추가)**: `<base-path>/.masc/patchbay/fusion-receipts/` 에 다음 3단계 상태 영수증을 원자적으로 영속 저장한다(`docs/constitution.xml:207-210`):
   - **`Dispatched`** (패널/심판 모델 호출 직전 저장): `(request_id, patch_id, cable_id, preset_slug, subject_key, event_id)`.
   - **`Terminal_pending_emit of { port : [ `Settled | `Degraded ]; run_id : string; revision_digest : string }`** (`Fusion_evidence_store` 에 종단 증거/degrade 봉투를 원자 기록한 직후, 하류 케이블 방출 직전 저장).
   - **`Emitted`** (하류 `out.settled` / `out.degraded` 트리거 방출 커밋 후 저장).
   - **재시작·크래시 복구 규칙**:
     - `Emitted`: 완료됨 — 무시(모델 재호출·신호 재방출 모두 없음).
     - `Dispatched` (`unknown outcome`): **다중 모델 심의를 절대 재실행하지 않고**, `Fusion_evidence_store` 에 `Interrupted_unknown_outcome` degrade 봉투를 기록한 뒤 `Terminal_pending_emit { port = `Degraded; ... }` 로 전이하고 아래 재방출 규칙을 따른다.
     - `Terminal_pending_emit` (종단 영수증 저장 후 케이블 방출 전 크래시): 모델 호출 없이 저장된 `Fusion_run_ref { id = run_id; revision_digest }` 를 해당 포트(`out.settled` \| `out.degraded`)로 **재방출**한 뒤 `Emitted` 로 전이해 신호 유실을 막는다.
   - 이전 서버가 남긴 영수증은 이 프로세스가 그 워크스페이스에서 첫 영수증을 쓰기 전에 닫는다(`Patchbay_fusion_host.recover`, 부팅 때 한 번 부르고 첫 심의도 스스로 부른다). `Dispatched` 영수증이 끊긴 실행인지 지금 도는 실행인지는 그 순서로만 가른다.
6. **Keeper 가 결과를 읽는 길**: 호스트가 끝 신호를 낼 때 저장된 기록에서 공개 결과만 한 번 읽어 신호와 함께 넘긴다(`Fusion_evidence_store.read_delivery_text`, 영수증이 가리키는 digest 로 확인). Keeper 큐 행은 그 결과를 문장과 따로 `pe_outcome` 칸에 담는다. 대기 목록은 문장만 보인다. 공개 결과는 최종 답과 심판의 결정, 또는 답 없이 끝난 까닭이다. 웹훅으로 나가는 `fusion_result` 와 같은 값에서 쓴다. 심의가 받은 글과 패널 답은 행에 싣지 않고, run id 로 그 기록을 읽는 Keeper 도구도 없다: 케이블이 그 Keeper 에게 준 것은 결과이지 기록 전체가 아니다. 결과를 읽지 못하면 신호를 내지 않는다. 영수증이 그 신호를 빚진 채 남고, 다음 서버 시작 때 다시 읽어 낸다. 기록이 망가졌으면 다시 읽어도 실패하므로 그 심의의 끝 신호는 어느 케이블로도 나가지 않는다.
7. **이 단계에 없는 것**: 패치 케이블이 부른 심의는 Fusion 탭에 보이지 않는다(등록부에 없다). 케이블에는 위상을 고를 자리가 없다. 패치가 그 프리셋의 좌석(`[[utilities]]` 의 `fusion_input`·`fusion_panel`·`fusion_judge`·`fusion_final`·`fusion_output`)을 선언하면 좌석 사이의 케이블이 심의 배치를 정한다(`Patchbay_fusion_wiring.of_patch`). 선언하지 않으면 위상은 `Simple` 하나다. 시간 제한은 프리셋의 `timeout_s`·`judge_timeout_s` 를 따르고, 없으면 제한이 없다. Add-on 출력만 가리키는 사건은 글로 읽을 포인터가 없어 늘 `out.degraded` 다.

## 3. 개별 1급 페이스플레이트 법칙 (Un-Bucketing Law)

1. **1 주소 = 1 정점 = 1 카드**: `[[bays]]` 에 핀되었거나 `[patch].mounted` 목록에 올랐거나 `[[cables]]` 의 `from` / `to` 끝점으로 등장하는 모든 `module_addr` 는 랙 그래프의 **독립 정점**이 된다.
   - `keeper:a` 와 `keeper:b` 는 서로 다른 카드다(`Bay 0` 과 `Bay 1` 에 떨어져 설 수 있다).
   - `goal:g-1` 과 `goal:g-2`, `board:rfc` 와 `board:incidents`, `tool:masc_transition` 과 `tool:masc_lane_act` 역시 각각 독립 카드다.
   - 케이블이 아직 없는 카드도 `[patch].mounted` (자동 단 배치) 또는 `[[bays]]` (고정 단 배치)에 저장되어 재로드 시 사라지지 않는다(§5.1).
2. **미연결 카탈로그 분리**: 현재 패치에 연결·마운트되지 않은 모듈을 묶음 카드로 활성 랙에 쌓지 않고, UI 에서는 10종 카테고리별 검색이 되는 **`+ 모듈 꽂기` 서랍(Module Palette)** 으로 분리한다. 케이블이 0개인 빈 패치에서도 1클릭 마운트나 프리셋 스키프(직렬 5단 / 다이아몬드 심의단 등)로 즉시 시작할 수 있다.

## 4. N-Bay 신호 단(Stage Bay) 레이아웃 대수

랙은 좌→우 **신호 단(`Bay 0 .. Bay K-1`)** 과 각 단 안의 상→하 **수직 슬롯(`Slot 0 .. Slot M_b - 1`)** 의 2차원 이산 격자로 투영된다.

### 4.1 두 핵심 토폴로지

#### (1) 직렬 N-단 체인 (`- a - b - c - d - e -`)

```text
Bay 0       Bay 1       Bay 2       Bay 3       Bay 4
[ a ] ───▶  [ b ] ───▶  [ c ] ───▶  [ d ] ───▶  [ e ]
```

- 모든 케이블은 `Forward_span { span = 1 }`.
- `a..e` 가 전부 `Keeper` 이든, `tool -> addon -> group -> fusion -> keeper` 혼합 체인이든 동일하게 5단으로 펼쳐진다.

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

- `가 -> {a, b, c, d}` 및 `{a, b, c, d} -> 나` 는 `Forward_span { span = 1 }`.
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
mounted = ["board:announcements"]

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
- **엄격 파서와의 순서**: `#57826` 의 `Patchbay_toml.parse_toml` 은 알 수 없는 최상위 키와 `[patch]` 키를 거절한다. `#57951` 부터 `Patchbay_toml.patch_doc` 이 `mounted`·`bays` 를 읽고 다시 쓴다(`lib/patchbay/patchbay_toml.mli:22-27`). 그래서 `savePatch` 왕복에서 두 키가 남는다.

### 5.2 다중 패치 무턴 순환 및 권한 불변식

- `validate_turnless_cycles` 는 `Mod_utility` (패치마다 `(patch_id, slug)` 로 따로), `Mod_addon` (패치 간 `(run_id, installation_id)` 공유), `Mod_fusion` (패치 간 `slug` 공유)만 정점으로 삼아 결정적 Tarjan SCC 를 실행한다. 다른 모듈로 들어가거나 거기서 나오는 케이블은 고리를 닫지 않는다. Keeper 와 그룹도 그렇다.
  - 유틸리티만 있는 SCC -> `Combinational_utility_cycle of { patch_ids : string list; path : string list }`
  - Add-on·Fusion 이 하나라도 있는 SCC -> `Turnless_async_cycle of { patch_ids : string list; path : string list }`
- **저절로 도는 고리(`Patchbay_loop`)**: Keeper 턴을 지나는 순환도 아무도 고르지 않는 사건만으로 닫히면 혼자 돈다. 예: `keeper:a.out.turn_closed -> keeper:b.in.inbox` 와 `keeper:b.out.turn_closed -> keeper:a.in.inbox`.
  - 아무도 고르지 않는 사건은 다섯이다. 턴 끝(`out.turn_closed`), 그룹 유휴(`out.all_idle`), Add-on 동작 완료(`out.action_completed:<동작>`)와 그 동작이 낸 출력, `in.refresh` 로 바뀐 Add-on 출력, Fusion 종료(`out.settled`·`out.degraded`). `out.all` 은 이 사건도 싣는다.
  - 그 사건을 듣는 케이블이 일을 새로 시작하면 고리의 한 걸음이다. Keeper 와 그룹으로 가는 케이블은 `wake` 가 `now`·`at_tick` 일 때 턴을 연다. `in.act:<동작>` 은 그 동작을, `in.deliberate` 는 Fusion 을 부른다. `in.refresh` 는 Add-on 이 다시 읽게 한다.
    - `in.refresh` 뒤에는 바뀐 출력만 따른다. 동작 완료 사건은 따르지 않는다.
    - 다시 읽는 값이 앞선 턴이 바꾼 값이거나 읽을 때마다 다른 값이면 출력은 매번 바뀐다. 그래서 `keeper:a.out.turn_closed -> addon:…in.refresh` 와 `addon:….out.<출력> -> keeper:a.in.inbox` 는 고리다.
  - 걸음이 아닌 것:
    - `wake = "carry"` 줄은 도착해도 턴을 열지 않는다. 받는 Keeper 의 다음 턴에 실리고, 다른 일이 없으면 주기 경계의 턴이 그것이다(§7.7.5). carry 케이블로 닫힌 순환은 주기 점검마다 한 걸음씩 가고, 이 규칙은 그 순환을 막지 않는다.
      - 주기 경계는 자율 턴이 꺼진 Keeper 에게도 carry 줄 때문에 턴을 연다(`Keeper_stimulus_wake_policy.Carry`). 그래서 그 걸음마다 턴 하나가 든다.
    - `when` 이 있는 케이블은 턴 끝과 그룹 유휴를 통과시키지 않는다. 두 사건은 포인터를 싣지 않는다. Add-on 의 사건은 `has_ref:addon_output` 만, Fusion 의 사건은 `has_ref:fusion_run` 만 통과한다. walk 의 사건은 `has_ref:walk_result` 만 통과한다. 이 포인터는 `answered` 만 싣지만, 고리를 셀 때는 walk 의 세 끝을 하나로 보아 셋 다 싣는다고 센다.
    - Gate·Switch 는 일을 시작하지 않는다. 받은 사건을 떠나는 케이블로 넘길 뿐이라, 사건을 듣는 케이블과 일을 시작하는 케이블이 다를 수 있다. 조건(케이블 `gate`, Gate)은 상수만으로 닫히지 않는 한(`gate_never_opens`) 열린 것으로 센다. Goal 단계나 비어 있는 승인 대기열은 Keeper 가 고른 걸음이 아니다.
    - 턴 끝과 그룹 유휴는 포인터가 없어 Fusion 을 부르지 못한다.
    - `exclude_actor = true` 는 `turn_closed` 를 낸 Keeper 를 받는 쪽에서 뺀다. 그룹 유휴에는 낸 Keeper 가 없다.
  - Keeper 가 고른 사건(Task, 판정, Goal 이동, 도구 호출, 승인)은 따라가지 않는다. 그 걸음은 Keeper 가 멈출 수 있다.
  - 저장: `Patchbay_toml.save_atomic` 은 켜진 후보 패치의 케이블이 고리 위에 있으면 거절한다. 오류는 고리의 케이블과 받는 쪽을 차례로 적는다. 켜진 다른 패치의 케이블도 같이 본다. 그룹으로 가는 케이블은 저장할 때의 구성원마다 따로 본다. 다른 패치끼리만 닫는 고리는 이 저장을 막지 않는다.
  - 라우팅: 저장한 뒤 명단이 바뀌거나 파일을 직접 고쳐서 고리가 닫힐 수 있다. `Patchbay_engine.step_trigger` 는 턴 끝과 그룹 유휴 사건에서 그 턴으로 되돌아오는 전달만 내지 않는다(`Withheld_loop`). 나머지 전달은 그대로 간다. 통과 기록에 `self_running_loop` 줄이 남는다.
  - 읽기: 패치를 내는 GraphQL 답(`Query.patchbay`, `patchbayDraft`, `patchbayReseat`, `patchbayDock`, `savePatch`)은 패치마다 `selfRunningLoop` 로 그 고리의 걸음을 낸다. 저장할 때와 같은 함수(`Patchbay_loop.loop_through`)를 답할 때의 명단으로 돌린 값이고 저장하지 않는다. 꺼진 패치와 템플릿은 `null` 이다. 랙이 그 걸음을 차례로 적어 보인다.
  - 판정 함수(`hears`, `starts`, `continues`, `reached_from`)는 Rocq 증명 `proofs/patchbay_loop` 에서 뽑아 `lib/patchbay_loop_laws` 에 둔다. 케이블을 그 꼴로 읽는 일과 명단은 증명 밖이다(`lib/patchbay/patchbay_loop.ml`).
- `requires_operator_authority_in_port` 는 `In_addon_act _` 와 `In_fusion_deliberate` 에 대해 `true` 를 반환한다(2단계 권한 `operator_authority = true` 필수).

### 5.3 롤아웃 연결

| 단계 | 범위 | 비고 |
|---|---|---|
| **L1 (본 RFC)** | 1급 모듈 주소·포트 규격, Un-Bucketing 법칙, N-Bay 4단계 레이아웃 대수, `[[bays]]` TOML 문법 | `docs/rfc/RFC-patchbay-stages-first-class-modules-across-bays.md` |
| **L2 (`masc.patchbay_stage`)** | 순수 OCaml 라이브러리 `Patchbay_first_class` + `Patchbay_bay_layout` + `test/patchbay_stage/test_patchbay_stage.ml` | `#57829` 와 파일 중복 0건 |
| **L3 (`Patchbay_sticky_dock`)** | 드래깅 · 슈미트 트리거 마그네틱 스티키 스냅 · 스티키 시점 인테이크 질문 상태 머신 + `test/patchbay_stage/test_patchbay_sticky_dock.ml` | `#57829` 와 파일 중복 0건 |
| **L4 (`masc.patchbay_fusion`, `#57900`)** | 독립 라이브러리 `lib/patchbay_fusion/` (`Fusion_evidence_store`, `Patchbay_fusion_receipt` — 3단계 `Terminal_pending_emit` 영수증·`recover_all`, 영수증 파일명 `<64-hex>.json`) + `test/patchbay_fusion/test_patchbay_fusion.ml` | 순수 `lib/fusion_core/` 에 `fs_compat`/Eio 의존을 끌어들이지 않기 위한 **영구 배치**. 후속 통합 때 이동·복제 없이 `lib/fusion/` 과 `lib/patchbay/` 가 직접 링크한다. `#57829` 와 파일 중복 0건. |
| **후속 통합 (`#57829` 병합 뒤)** | `lib/patchbay/` · `lib/graphql_patchbay.ml` (`Query.patchbay.bays`, `savePatch` `mounted`/`[[bays]]` 왕복 보존) · `lib/fusion_core/` (`fusion_request`/`Fusion_run_registry.run` 의 순수 `fusion_delivery_target` 일반화) · `lib/fusion/` 및 `lib/patchbay/` 에 `masc.patchbay_fusion` (`Fusion_evidence_store` · 3단계 영수증 · `recover_all`) 직접 링크 · 대시보드 N-Bay 가로 레일 + `+ 모듈 꽂기` 서랍 + 스티키 인테이크 팝오버 연결 | `#57829` 넉 층은 2026-12-08 에 병합됐다. 엔진은 `Patchbay_first_class` 로 라우팅하고(`#57938`), `mounted`·`[[bays]]` 는 `savePatch` 와 GraphQL 에 있다(`#57951`). **단일 정본 교체 (`legacy_residue`)**: `#57829` 의 6-생성자 `Patchbay_signal.module_addr`(`Mod_domain`), 7-생성자 `payload_ref_kind`, `Turnless_addon_cycle`/`validate_patch_union`, 고정 3열/2선반 UI 배치를 `Patchbay_first_class` 의 `module_addr` · `payload_ref_kind` · `Turnless_async_cycle`/`validate_turnless_cycles` · N-Bay 배치로 **직접 대체·삭제**하며 이중 대수나 호환 어댑터를 남기지 않는다. |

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
  - 비호환 `Payload_ref` 거절(`Refuse_incompatible_payload_refs` — `Patchbay_first_class.validate_cable_payload_refs` / `Disjoint_payload_refs`, 예: `out.all_idle` → `fusion:*.in.deliberate`, `board:*.out.post_published` → `group:*.in.route_owner`)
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

- **무질문 즉시 커밋 Fast Path**: 식별자·포트·권한이 이미 확정된 드롭(`keeper:e` 를 5단 끝에 도킹, `keeper:d` 를 `Bay 1` 에 수직 추가, 비순환 `keeper:a.out.turn_closed -> keeper:b.in.inbox` 배선 등)은 질문 없이 `Drop_committed of dock_commit` 을 즉시 반환한다.
- **질문 · 추가 입력이 열리는 5가지 조건 (`Drop_awaiting_intake`)**:
  1. **미바인딩 템플릿 모듈 도킹** (`Tpl_keeper`, `Tpl_group`, `Tpl_goal`, `Tpl_fusion`, `Tpl_board`, `Tpl_schedule`, `Tpl_addon`, `Tpl_tool`, `Tpl_utility_gate`, `Tpl_utility_switch`).
  2. **다중 포트 카드 드롭** (`Group` 4종 폴리포닉 `In` 잭과 `quorum:<k>` 의 인원 `k >= 1`, `Addon` `refresh` vs `act:<action>`, `Drag_cable_from_card` 다중 `Out` 포트 선택).
  3. **관리자 운영자 보호 승격 확인 (`Q_confirm_operator_authority`)**: `operator_authority = false` 패치에 관리자(`is_admin = true`)가 `in.act:*` 또는 `fusion:*.in.deliberate` 를 연결할 때 `operator_authority = true` 승격 동의(비관리자는 `operator_authority` 값과 무관하게 보호 포트 및 이미 승격된 패치 변경 모두 스냅·커밋 시 fail-closed 거절).
  4. **피드백 루프 폐쇄 시 안전 질문 및 포트별 기본값**: 직접 배선과 인라인 케이블 스플라이스(`Snap_cable_splice` 의 분할 케이블 `c_in`, `c_out` 각각) 모두 추가 간선이 `dst ->* src` 순환(자기 루프 포함)을 만들면 `exclude_actor` (기본 `true`)와 `wake_mode` (`now | at_tick | carry`)를 확인한다(템플릿 스플라이스가 입력된 이름으로 순환을 닫는 경우에도 커밋 직전 피드백 질문을 덧붙여 확인). 비순환 케이블을 포함한 모든 케이블은 포트별 기본값(`dispatch_one` → `exclude_actor = true`, `broadcast` → `Wake_at_tick`, 그 외 `Wake_now`)을 동일하게 적용한다.
  5. **다중 분기 인라인 스플라이스**: 기존 바인딩 모듈(`Group`, 다중 출력 `Addon`)뿐 아니라 템플릿 스플라이스(`Tpl_group`, `Tpl_addon`)에서도 하류로 이어질 `out_port` 를 필수 질문(`required = true`)으로 선택한다.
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
- **이름 목록**: 질문의 추천 값은 설치된 Add-on, 설정된 Keeper, 그룹, 도구, Goal, Fusion preset 에서 온다. 예약 템플릿을 끌면 `delivery = "patchbay"` 인 예약 가운데 읽을 수 있는 것도 온다. sub-board 추천은 아직 없어서 그 질문은 id 를 직접 받는다. connector 템플릿 질문은 §7.4 의 삭제와 같이 사라진다. `Tpl_connector` 는 P 스택의 잭 삭제 층에서 지운다.
- **새 케이블의 `when`**: 드롭이 더한 케이블은 `when = "any"` 로 시작한다. 케이블을 둘로 자르면 원래 잭에서 나가는 쪽이 옛 `when` 을 물려받는다. 그래서 자른다고 더 자주 발화하지 않는다.

## 7. 2026-12-08 개정: 저장된 잭이 실제 사건에서 울린다

### 7.1 무엇이 보였나

- `origin/main` `b75b585eff3` 에서 패치베이로 사건을 내는 곳은 다섯이다. Task 전이, 판정, 도구 `succeeded`·`failed`, Keeper `turn_closed`, Add-on `action_completed` 다.
  - 앞의 넷은 `lib/patchbay_runtime.ml` 이 봉투를 만든다(`observe_task_transition`, `observe_verification_verdict`, `observe_tool_dispatch`, `on_keeper_turn_finished`).
  - Add-on 봉투는 `lib/patchbay_addon_host.ml:51` 이 만든다.
- 엔진은 케이블 출발 모듈과 사건 출처가 정확히 같을 때만 이었다(`lib/patchbay/patchbay_engine.ml` `route_envelope`).
- 그래서 `goal:<id>`·`domain:goals`·`group:<id>`·Board·Schedule·Connector·Candle·Artifacts 잭과 Keeper 의 `task_submitted`·`verdict_*` 잭은 저장만 되고 울리지 않았다.
- 사건 id 가 프로세스 카운터(`pb-<prefix>-<n>`)라서 재시작하면 같은 id 가 다시 나온다.
- `wake = "carry"` 영수증은 파일에 쌓이기만 하고 읽는 곳이 없다.

### 7.2 생산자 목록

- 봉투는 닫힌 variant `Patchbay_producer.t` 의 생성자로만 만든다. 관찰자(Task 전이, 판정, 도구, 도구 승인, Keeper 턴, 예약, 그룹, Goal 원장, Board, Add-on, Fusion)는 모두 이 모듈을 거친다.
- `Patchbay_producer.produces : out_jack -> bool` 은 생성자마다 내는 사실에서 끌어낸다. 손으로 쓴 두 번째 목록은 두지 않는다.
- Board 생산자는 Board 가 쓰기를 저장한 뒤 내는 신호를 듣는다(`Board_dispatch.set_board_signal_hook`).
  - 새 글은 `out.post_published`, 새 댓글은 `out.comment_published`, 글 추천은 `out.upvoted` 를 울린다.
  - 글 수정, 반응, 비추천, 댓글 추천은 사건을 내지 않는다. 그 일을 듣는 잭이 없다.
  - 출처는 글이 든 서브보드 `board:<slug>` 다. 서브보드가 없는 글은 `domain:board` 에서만 들린다. 서브보드 이름이 패치베이 slug 문법에 맞지 않아도 같다.
  - 사건은 글 id 와 한 사람(쓴 사람, 추천한 사람)만 싣는다. 제목과 본문은 싣지 않는다. 줄을 받은 Keeper 가 자기 권한으로 글을 읽는다.
  - 포인터의 revision 은 사건 id 다. 글의 내용으로 digest 를 만들지 않는다. 짧은 글은 digest 로 내용을 짐작할 수 있다.
  - Direct 글에 생긴 일은 사건을 내지 않는다. 그 글은 쓴 사람과 지목된 Keeper 만 읽는다(`Board_access.can_read`). 사건을 내면 케이블을 건 다른 Keeper 가 그 글이 있다는 것과 쓴 사람을 알게 된다. 지목된 Keeper 에게는 Board 가 직접 알린다.
    - 생산자는 글을 이름 없는 독자(`Board_access.Anonymous`)로 읽어 본다. 그 독자는 Direct 글만 못 읽는다. 읽히지 않으면 사건을 내지 않는다.
  - Board 는 쓰기 하나를 한 번만 알린다. 같은 방향으로 다시 누른 추천은 알리지 않는다.
- Fusion 생산자는 케이블이 부른 심의가 끝날 때 낸다(`Patchbay_fusion_host`, §2.4).
  - 심판이 답을 내면 `out.settled`, 답 없이 끝나면 `out.degraded` 를 울린다.
  - 출처는 `fusion:<slug>`, 주제는 심의를 부른 사건의 주제다. 포인터는 `Fusion_run_ref` 하나이고 낸 주체는 없다.
  - Keeper 가 `masc_fusion` 으로 부른 심의는 사건을 내지 않는다. 그 결과는 Board 글과 깨움으로 간다.
- 예약 생산자는 `masc.keeper_wake` 예약 가운데 `delivery = "patchbay"` 인 회차가 도래할 때 낸다(`Patchbay_runtime.schedule_tick`).
  - 출처는 `schedule:<id>`, 사실은 `Schedule_tick { keeper_name; message }` 다. `out.tick` 과 `out.all` 이 울린다.
  - 사건 id 는 `schedule-tick-<occurrence_id>`, 주제는 회차 id 다. 포인터는 `Schedule_occurrence_ref` 하나다.
  - 회차는 예약이 정한 Keeper 의 것이다. 그 Keeper 의 `keeper:<name>.in.inbox` 로 가는 케이블만 받는다.
  - 패치베이는 회차를 어떻게 넘길지만 답한다. 행을 누가 넣는지는 케이블의 `wake` 가 가른다.
    - `now`·`at_tick` 케이블이 있으면 스케줄러가 예약 행(`Schedule_due`)을 직접 넣는다(`Scheduler_wakes`). 패치를 거치지 않는 예약의 행과 같아서 답장 목적지를 싣는다. 간격 예약은 Keeper 가 앞 회차를 쥐고 있는 동안 다음 회차를 넣지 않는다. 패치베이는 행을 더하지 않고, 스케줄러가 넣은 결과를 그 케이블의 통과 기록 줄로 적는다.
    - `at_tick` 이면 그 Keeper 의 다음 틱 경계가 올 때까지 스케줄러가 회차를 쥔다.
    - 깨우는 케이블이 없으면 회차를 다른 사건처럼 라우팅한다(`Tick_only`). `carry` 케이블은 Keeper 가 다음 턴에 읽을 행을 넣는다.
    - 답장 목적지가 있는 예약인데 깨우는 케이블이 없으면 오류로 답한다. 답장 목적지는 스케줄러의 행에만 실린다. 스케줄러는 회차를 쥔 채 다시 묻는다.
  - 스케줄러는 회차가 받아들여질 때까지 회차를 쥐고 있다. 라우팅이 실패하거나 Keeper 의 큐가 줄을 거절하면 같은 회차를 다시 넘긴다. 회차는 Keeper 한 명의 것이라 그 뒤에서 기다리는 사건이 없다. Keeper 큐는 사건 id 하나를 한 번만 받는다.
  - 통과 기록의 대기 행 표시는 스케줄러가 넣은 행을 회차의 사건 id 로 찾는다(`Patchbay_producer.schedule_tick_event_id`).
- 시험은 두 방향을 본다. 관찰자가 내는 봉투의 잭은 모두 `produces` 이다. `produces` 인 잭은 모두 어떤 생성자가 낸다.
- `Query.patchbay` 의 잭 목록은 `produced` 를 함께 내린다. 케이블은 출발 잭의 같은 값을 `fromJackProduced` 로 내린다. 화면과 연결 검사는 이 값을 읽는다.
  - 두 값은 `Patchbay_jack_rings.can_ring` 하나가 정한다. 값은 「울릴 수도 있음」을 알리는 힌트다.
    - 진행 중이던 동작의 완료는 빼고, 실제로 울리는 잭을 「안 울림」이라고 하지 않는다.
      - 동작을 보낸 뒤 그 `in.act` 케이블을 지우거나 동작을 부른 패치를 꺼도, 완료는 한 번 울린다. 재시작 뒤 `Reemit_action_completed` 로 다시 나오는 완료도 같다.
      - 답은 지금의 케이블만 읽는다. 그래서 이 완료를 「안 울림」이라고 한다.
    - 안 울리는 잭을 「울림」이라고 할 때는 있다. 케이블의 `when` 필터는 따지지 않는다.
    - 꺼진 패치는 켰을 때의 답을 낸다.
  - 잭이 울리는 길은 셋이다.
    - 관찰자가 그 잭이 듣는 사건을 낸다(`produces`).
    - Gate·Switch 가 같은 패치의 울리는 케이블이 `in.trigger` 로 가져온 사건을 `out.fire`·`out.branch:<name>` 로 넘긴다. 상수만으로 닫힌 조건의 Gate 는 울리지 않는다. 상수만으로 닫힌 `gate` 를 단 케이블은 아무것도 나르지 않는다.
    - 서버가 돌리는 Add-on 이 그 출력의 커밋을 알리거나 동작을 받는다. 선언이 있고 켜져 있어야 하고, 읽는 사람이 그 Add-on 을 볼 수 있어야 한다. 설치 정보는 부르는 쪽이 인자로 넘긴다.
      - 런타임은 패키지의 출력(`outputs`)만 알리고 exact output 은 알리지 않는다.
      - 동작 완료의 id 는 `in.act` 케이블이 보낸 값이다. 동작 도구(`action_tool`)가 없는 Add-on 은 동작을 모두 거절한다.
      - 패치 안의 `out.action_completed:<id>` 는 그 Add-on 의 `in.act:<id>` 로 가는 케이블이 있어야 울린다. 그 케이블의 출발이 울리는지, 케이블 조건이 닫혔는지는 따지지 않는다.
        - 그 케이블은 이 패치의 것이거나 켜진 다른 패치의 것이다. 어느 쪽이든 그 패치에 `operator_authority` 가 있어야 한다.
        - 엔진은 `operator_authority` 가 있는 패치에서만 동작을 시키고, 완료는 켜진 패치 모두가 듣는다.
      - 패치 밖에 내놓은 잭은 동작 도구만 있으면 울린다.
- 케이블의 두 끝(`from`·`to`)과 잭 목록의 잭(`parts`)은 서버 문법이 파싱한 부품으로도 내린다.
  - 모듈은 종류·주소·이름이다. Add-on 은 이름 대신 `runId`·`installationId` 를 쓴다.
  - 포트는 닫힌 enum(`PatchbayOutPort`·`PatchbayInPort`)이다. 출력 id·동작 id·Switch 갈래는 `argument` 에, 정족수는 `quorum` 에 담는다.
  - Goal 의 `out.completed` 는 `GOAL_COMPLETED`, 예약의 `out.tick` 은 `SCHEDULE_TICK` 이다. 화면은 `fromJack`·`toJack` 을 다시 가르지 않는다.
  - 모듈 이름 필드는 `id` 가 아니라 `name` 이다. Node 가 아닌 타입에 `id` 를 두지 않는다(§7.9 의 id 권고).
  - 문자열 `fromJack`·`toJack` 은 대시보드가 부품으로 옮긴 뒤 지운다.

### 7.3 Goal 잭과 Goal 원장 생산자

- Goal 출력 포트에 `executing`(`Out_goal_executing`)을 더한다. 지금은 `executing` 으로 돌아오는 전이(검증 거절, 재개, 기준 수정)가 `phase_changed` 로만 울린다.
- Goal 사건은 `goal_events.jsonl` 원장 행에서 만든다(`Patchbay_goal_source`). 원장 행 하나가 봉투 하나다. 봉투의 `event_id` 는 원장 행의 `event_id` 다.
- 생산자가 라우팅하는 행은 단계 행과 `goal_criterion_reviewed` 행이다. `measured` 행은 라우팅하지 않는다.
  - `superseded` 로 끝난 검토 행은 울리지 않는다. Goal 이 더는 갖지 않은 기준을 판정한 행이라 그 Goal 의 revision 을 밝히지 못한다. 새 기준의 검토가 끝나면 그 행이 울린다. 그 검토도 `superseded` 면 울리지 않는다.
- 단계 행은 스스로 읽힌다. 행마다 `phase`, `previous_phase`, `criterion_revision`, `actor`, `cause` 가 있다. `actor` 에는 주체의 종류(사람, Keeper, 서비스, 검증 실행)도 적는다. 기준 검토가 끝나면 `goal_criterion_reviewed` 행이 붙는다.
- 서버는 주체의 종류를 이름이 아니라 자격 증명으로 정한다.
  - Keeper 의 자기 턴은 Keeper 다. Worker 자격 증명은 그 주인을 Keeper meta 파일이 가리키면 Keeper 다.
  - 그래서 사람 멤버의 Worker 자격 증명도 주인 이름과 같은 Keeper meta 파일이 있으면 그 Keeper 로 적힌다. MCP 호출의 Lane 접근(`lane_access_for_caller`)과 같은 규칙이다.
  - 그 밖의 자격 증명은 주체를 따른다. 사람이면 사람, 서비스 주체면 서비스(`service`)다.
  - 검증 판정은 검증 실행이다. Keeper 등록부를 읽지 못하면 Goal 쓰기를 거절한다.
- `goal_criterion_reviewed` 행은 남은 판정(`Judged`)을 게시해 검토가 끝날 때 붙는다. 끝 상태는 `Reviewed`(`viable`·`needs_revision`), `Deferred`, `Superseded` 다.
  - 이미 끝난 검토를 다시 게시하거나 `Execution_unknown` 으로 끝난 검토에는 붙지 않는다.
  - 이 행의 주체 종류는 `criterion_review` 이고, id 는 검토 요청이다.
  - 이 행에는 검토가 끝난 때의 Goal 단계(`phase`)와 판정한 기준 리비전도 적는다. 생산자는 이 행과, 그 Goal 에 대해 기억한 바깥 주체 행과 검토 결과(아래)로 `Goal_ref.revision_digest` 를 만든다. goals.json 은 읽지 않는다.
- 기준 검토는 검토 장부를 먼저 쓰고 goals.json 을 쓴다.
  - 두 쓰기 사이에 서버가 죽거나 goals.json 쓰기가 실패하면, 검토는 끝난 채로 남고 그 행만 빠진다.
  - 빠진 행을 같은 `event_id` 로 다시 내지 않는다. 다시 낸 행은 시각과 store revision 이 달라서, outbox 가 같은 id·다른 내용으로 거절한다.
- `Goal_ref.revision_digest` 는 `sha256(goal_id, Goal_phase, criterion_revision, 고리 밖 주체가 낸 마지막 단계 행의 event_id, 그 criterion_revision 의 마지막 검토 결과)` 다(§2.3).
  - 고리 밖 주체는 사람과 서비스다. Keeper, 검증 실행, 기준 검토는 고리 안이다.
  - 고리 안 주체만 오간 전이는 같은 단계로 돌아오면 같은 값이다.
  - 사람이나 서비스가 Resume·Unblock 하면 값이 바뀐다.
  - 검토 결과는 `viable`·`needs_revision`·`deferred`·아직 없음 넷 중 하나다. `superseded` 는 울리지 않으므로(위) 넣지 않는다. 생산자는 Goal 마다 마지막 검토의 기준 리비전과 결과를 기억한다. 그 리비전이 행의 `criterion_revision` 과 다르면 아직 없음이다.
  - 같은 기준을 다시 검토해 결과가 달라지면(`deferred` 뒤 `viable`) 값이 바뀐다. 같은 결과가 다시 나오면 값이 같다.
  - 기준 수정 행과 그 기준의 검토 행을 한 케이블(`out.all`)이 들어도 둘 다 울린다. 수정 행은 아직 없음, 검토 행은 그 결과를 넣는다.
- 봉투의 `actor` 는 Keeper 가 낸 행에만 그 Keeper 이름을 넣는다. `exclude_actor` 는 `actor` 를 Keeper 이름과 견주므로, 이름이 같은 사람 때문에 Keeper 가 빠지지 않게 한다.

원장에 붙는 때:

- Goal 전이는 커밋한 호출 안에서 바로 `pending_events` 를 원장에 옮긴다(`lib/workspace_goals.ml:692-698` `deliver_goal_effects`). 60초 정비 단계는 실패한 옮기기만 다시 한다.
- 그래서 `goal:<id>` 잭은 정비 주기를 기다리지 않는다. 바로 옮기기가 실패했을 때만 다음 정비까지 늦는다.

cursor:

- cursor 는 마지막으로 다 읽은 줄 바로 뒤의 byte 위치와 그 줄의 `sha256` 이다. 원장에 다 쓴 줄이 없으면 파일 처음이다.
- cursor 와 Goal 마다 기억하는 것(고리 밖 주체가 낸 마지막 단계 행, 마지막 검토의 기준 리비전과 결과)은 Goal 생산자가 자기 파일에 둔다. 엔진은 Goal 을 몰라도 된다.
  - `completed`·`dropped` 로 간 Goal 은 파일에서 지운다. 다시 열리면 사람이 연 행이 새 바깥 행이 되고, Keeper 가 연 Goal 은 기억 없이 시작한다. 그래서 파일은 끝난 Goal 로 자라지 않는다.
  - 생산자는 그 행의 사건을 라우팅한 뒤에 cursor 를 쓴다.
  - 라우팅과 cursor 쓰기 사이에 서버가 죽으면 그 행을 다시 읽는다. 그 행은 같은 사건 id 로 다시 라우팅된다. Keeper 큐는 사건 id 하나를 한 번만 받는다.
    - `dispatch_one` 케이블은 그 사건을 이미 받은 구성원(큐에 줄이 있거나 턴이 이미 가져간 구성원)이 있으면 상태가 바뀌었어도 그 구성원을 먼저 고른다(`chosen_member`, `took_event`). 그 구성원의 큐가 두 번째를 받지 않는다.
    - 다만 그 구성원의 큐나 턴 기록을 읽지 못해 받았는지 알 수 없을 때에만 다른 구성원이 한 번 더 받을 수 있다.
- 읽을 때 그 위치 바로 앞 줄의 `sha256` 을 맞춰 본다. 다르거나 cursor 가 파일 끝을 넘으면, 같은 잠금 아래 다 쓴 줄에서 마지막으로 소비한 줄을 찾는다.
  - 정확히 한 줄이 일치하면 새 위치의 다음 줄부터 읽는다. 일치하는 줄이 없거나 여러 줄이면 기존 cursor 와 실패 이유를 보존한다. 원장을 복원한 뒤 다음 읽기에서 이어 간다.
- 줄바꿈 없이 덜 쓰인 마지막 행은 읽지 않는다. cursor 는 다 쓴 줄 뒤에만 선다.
- 다 쓴 줄을 원장 행으로 읽을 수 없으면 생산자가 줄의 위치와 원인을 기록한다. 해당 행을 고치면 다음 읽기에서 그 행부터 처리한다.
  - 그 줄을 고치기 전에는 뒤의 행도 전달하지 않는다. 건너뛰면 그 줄이 담은 사건은 영영 울리지 않는다.
  - 같은 원장을 읽는 `Goal_store` 는 이런 줄을 건너뛴다. 그쪽은 행으로 사건 id 가 이미 쓰였는지만 확인하므로, 건너뛰어도 잃는 깨움이 없다.
- cursor 가 가리키는 원장 파일이 없으면 생산자는 cursor 를 그대로 두고 멈춘 이유를 기록한다. 원장이 돌아오면 다음 읽기에서 이어 간다.
  - 원장을 일부러 새로 시작하려면 생산자 파일도 함께 지운다. 그러면 생산자는 새 원장의 마지막 줄 뒤에서 시작한다.
- 정상적인 읽기는 cursor 가 가리키는 줄에서 시작해 파일 끝 쪽으로 간다. 마지막으로 소비한 줄의 위치가 바뀐 경우에만 앞선 줄을 검색한다.
- cursor 가 없으면 마지막으로 다 쓴 줄 뒤에서 시작한다. 처음 켤 때 지난 사건을 다시 울리지 않는다.
- `main` 에는 원장을 돌려 쓰는(rotate) 코드가 없다.

깨어나기와 잠금:

- 생산자는 원장에 행이 붙을 때(`Goal_event_observation`), 부팅 때, 감사 기록 옮기기가 끝난 뒤에 깨어난다.
- `Goal_event_observation` callback 은 멈추면 안 된다(`lib/goal/goal_event_observation.mli:3-4`). 그래서 생산자 fiber 를 깨우기만 한다.
- 생산자는 어느 workspace 의 원장 쓰기에도 깨어난다. 새 행이 없는 깨어남은 생산자 잠금을 잡지 않고, 아무것도 쓰지 않는다. 앞선 읽기가 멈춘 이유가 파일에 남아 있을 때만 그것을 지우려고 한 번 쓴다.
- 원장은 생산자 파일의 잠금 밖에서 읽는다. 울리지 않는 행은 메모리에서만 cursor 를 옮긴다. 울리는 행은 잠금을 잡고, 파일이 이 읽기가 마지막으로 본 것 그대로인지 본 뒤, 그 행을 라우팅하고 그 앞의 행까지 담아 파일을 쓴다. 잠금 한 번에 울리는 행 하나를 라우팅한다. 원장 끝에서는 그 사이 읽은 행이 있을 때만 한 번 쓴다.
- 다른 읽기가 파일을 옮겼으면 그 파일에서 다시 읽는다.
- 받는 Keeper 의 큐가 사건을 받지 않아도 생산자는 멈추지 않는다. 거절은 통과 기록에 줄로 남고 cursor 는 그 행을 지난다.
- 서버가 내려가는 동안에는 행을 지나지 않는다. cursor 는 그 자리에 남고 다음 시작 때 이어 간다(`Patchbay_runtime.emit_kept`).
  - 큐는 Keeper 한 명의 것이다. 한 Keeper 의 큐가 닫혀 있다고 모든 Goal 의 사건을 세우지 않는다. 종료가 끝나지 않은 Keeper 의 큐는 계속 닫혀 있을 수 있다(`lib/keeper/keeper_shutdown_intake_fence.mli`).
- 원장을 읽지 못하거나 읽기 한 번이 예외를 던지면 생산자는 그 행 앞에서 멈춘다. 그 이유와 처음 멈춘 시각을 파일에 쓴다. 파일이 아직 없으면 쓰지 않는다. 원장 끝까지 읽은 읽기는 남은 이유를 지운다.
- 멈춘 이유는 `Query.patchbay.goalProducerHold` 로 보인다. 생산자 파일을 읽을 수 없을 때도 같은 자리에 보인다. 이 값은 보여 주기만 한다. 생산자는 이 값으로 행을 건너뛰지 않는다.
- 구현은 `lib/patchbay_goal_producer.ml` 이고, 파일은 `<config_root>/patchbay-goal-producer.json` 이다(`Patchbay_runtime.goal_producer_file_path`).

### 7.4 지우는 모듈·포트·ref kind

**2026-12-12 구현 대조.** 아래 목록과 생성자 수는 12월 8일에 생산자가 없던 시점의 결정이다. 이후 [#58478](https://github.com/jeong-sik/masc/pull/58478)과 [#58519](https://github.com/jeong-sik/masc/pull/58519)에서 일정 회차 생산자가 생겼다. `Patchbay_producer.Schedule_due`는 `Schedule_occurrence_ref`를 실어 `schedule:<id>.out.tick`을 울린다. 현재 일정 모듈은 `out.tick`과 `out.all`을 지원하며 받는 쪽은 Keeper의 `in.inbox`여야 한다. `out.failed`는 거절한다. 현행 배선은 [패치베이 안내](../guides/patchbay-walkthrough.md), 저장 파일 검사는 [설치본 인수 절차](../guides/PATCHBAY-INSTALLED-ACCEPTANCE.md)를 따른다.

운영자 결정(2026-12-08): 만들 계획이 없는 잭은 문법에서 지운다. 패치베이 세션(Fusion·Add-on·Lanes 화면 담당)과 이 작업 모두 Schedule·Connector·Candle·Artifacts 생산자를 만들 계획이 없다.

- 모듈: `connector:*`, `domain:candle`, `domain:artifacts`. `module_addr` 는 11개 생성자다(§2).
- 포트: `keeper:*.out.artifact_published`, `group:*.out.artifact_published`.
- `payload_ref_kind`: `Artifact_ref`, `Turn_receipt_ref`, `Connector_message_ref`, `Candle_event_ref`. 어느 생산자도 싣지 않는다.
- 사실(`trigger_fact`): `Turn_opened`, `Artifact_published`. 포트도 생산자도 없다.
- `Patchbay_sticky_dock` 템플릿: `Tpl_connector`.
- GraphQL enum 값도 빠진다. `PatchbayModuleKind` 에서 `CONNECTOR`·`ARTIFACTS`·`CANDLE` 이, `PatchbayModuleTemplate` 에서 `CONNECTOR` 가 빠진다(`schema.graphql`). 대시보드도 같은 층에서 바꾼다.
- 지운 잭을 쓰는 저장된 패치는 부팅·스캔 때 `refusedPatches` 로 간다. 이유는 지금 모르는 잭을 만났을 때와 같은 파싱 오류다. 옛 패치를 고쳐 읽는 코드는 만들지 않는다.
- 대시보드 프리셋과 따라해보기도 지울 잭을 쓴다. 잭을 지우면 이것들이 만드는 패치를 서버가 거절한다. 그래서 이 정리는 잭 삭제와 같은 층이나 그 앞에 둔다(§7.12).
  - `group:*.out.artifact_published`: `dashboard/src/workspaces/lanes/patchbay-presets.ts` 498·847·857·887·1029행, `patchbay-walkthrough.ts` 228·461·594·628·767행.
  - 그룹 기본 출력 포트 목록(`patchbay-rack.ts:152`)과 산출물 원천(`patchbay-model.ts:290`).
- Fusion(`fusion:<slug>`), 예약(`schedule:<id>`), Add-on 출력은 남는다. 세 생산자는 §7.2 에 있다.

지우는 순서:

- `connector:*`·`domain:candle`·`domain:artifacts`·`Tpl_connector` 는 P 스택의 잭 삭제 층에서 지운다.
- 생성자 삭제는 `main` 의 `Patchbay_first_class.module_addr`(`lib/patchbay_stage/patchbay_first_class.ml:136-149`, 13개 생성자)를 hard cut 한다. task-4486 1층이 이 타입을 그대로 쓴다. 그래서 생성자 삭제는 그 층이 병합된 뒤 그 위로 rebase 해서 넣는다.

### 7.5 도구 승인 사건

Keeper 의 도구 호출이 승인을 기다리면 승인 큐가 대기 행을 만든다. 사람이나 Auto Judge 가 그 요청을 허용하거나 거절한다. 패치베이는 이 두 순간을 사건으로 낸다. 결정하는 쪽은 바꾸지 않는다.

- 포트는 셋이다. `approval_requested`, `approval_approved`, `approval_rejected`. Keeper 와 그룹에만 있다.
- 출처는 호출이 기다리는 Keeper(`keeper:K`)다. actor 도 `K` 다. 사건은 `keeper:K` 와 `group:G(K)` 에서 들린다(§2.2).
- 사실은 `Approval { moment; tool_name }` 이다. 도구 입력 원문은 싣지 않는다.
  - `tool_name` 은 승인 요청이 가진 이름이다. 승인 목록에 보이는 그 이름이다.
  - Gate 가 종류로 가르는 호출은 그 종류 이름이다(`tool_execute`, `filesystem_write`, `network_read` 등, `lib/keeper/keeper_gate_types.ml`). 모델이 부른 도구 이름(`Execute`, `Write`)이 아니다. Gate 에 도구 이름으로 물은 호출은 그 도구 이름이다.
  - `when = "tool:<name>"` 은 이 이름과 견준다. 파일 쓰기 승인만 들으려면 `tool:filesystem_write` 다.
- 요청이 Task 를 적었으면 사건은 그 Task 의 `task` 포인터를 싣는다. 그 Task 에 연결된 Goal 마다 `goal` 포인터도 싣는다. Goal 은 Task 사건과 같은 길로 읽는다(§2.3).
  - 포인터의 revision 은 사건 id 다. 요청과 결정은 같은 Task 를 가리키는 서로 다른 revision 이다.
  - Task 를 적지 않은 요청의 사건은 포인터가 없다.
  - 연결 등록부를 읽지 못하면 `goal` 포인터 없이 나간다. `when` 이 Goal 을 묻는 케이블은 Task 사건에서처럼 전하지 않는다(§2.3).
- 승인 큐가 순간을 알리는 자리는 둘이다(`Keeper_approval_queue_entry_update.tell_approval_moment`).
  - 요청: 새 대기 행을 저장하고 감사 기록을 쓴 뒤다(`lib/keeper/keeper_approval_queue_submit.ml`). 이미 기다리는 같은 요청에 합쳐진 제출과, 아직 쓰지 않은 허용에 접힌 제출은 새 요청이 아니라서 알리지 않는다.
  - 결정: 결정을 저널에 처음 쓰고, 그 Keeper 에게 전한 뒤다(`lib/keeper/keeper_approval_queue_resolve.ml` `resolve_with_policy`). 전달이 무엇으로 답했든 알린다. 전달이나 규칙 저장이 실패해도 결정은 저널에 있기 때문이다.
    - 요청한 Keeper 를 먼저 깨운다. 패치베이 라우팅이 느리거나 취소돼도 그 깨움은 이미 끝나 있다.
- 순간마다 많아야 한 번 알린다.
  - 결정을 다시 전할 때는 알리지 않는다. 부팅 때 다시 전하는 것(`Boot_replay`)과 같은 결정 요청이 다시 온 것(`Same_request_resubmitted`)이 그렇다.
  - 까닭: 엔진은 사건 id 로 중복을 거르지 않는다. 다시 알리면 Add-on 갱신이 한 번 더 간다. 그룹의 `dispatch_one` 도 받은 구성원의 큐나 턴 기록을 읽지 못하거나 그 기록이 UTC 날짜 경계 밖으로 밀려 받았는지 알 수 없을 때 다른 구성원을 고를 수 있다.
    - Keeper 큐는 같은 UTC 날에 턴이 이미 가져간 사건을 다시 넣지 않는다(§7.7.2). 날이 바뀐 뒤 다시 전하는 것은 거르지 못한다.
  - 알리지 못한 순간은 다시 알리지 않는다. 대기와 결정은 승인 큐에 남아 화면에 보인다. 알리지 못하는 경우는 넷이다.
    - 순간을 저장한 뒤 알리기 전에 그 호출이 취소된다(Keeper 턴 정지, 턴 기한, 서버 종료).
    - 순간을 저장한 뒤 알리기 전에 그 호출이 예외를 낸다. 결정을 요청한 Keeper 에게 전하는 단계가 낸 예외가 그렇다.
    - 그 사이에 서버가 죽는다.
    - 라우팅이 예외를 낸다. warn 로그가 남는다.
- 승인 큐는 패치베이를 모른다. 패치베이가 부팅 때 관찰자 하나를 건다(`Patchbay_runtime.install`). 관찰자는 순간을 알린 fiber 에서, 승인 큐 잠금과 결정 claim 밖에서 돈다. 관찰자가 예외를 내도 승인 흐름의 결과는 바뀌지 않는다.
  - 관찰자가 도는 동안 그 호출의 응답은 늦어진다. Add-on 갱신으로 가는 케이블이 있으면 그 갱신이 끝날 때까지다.
- 그 이름으로 선언된 Keeper 가 없으면 들릴 주소가 없다. 사건을 내지 않고 로그에 남긴다.
- 승인 사건은 주인을 적지 않는다. 그룹의 `route_owner` 잭으로 가는 케이블은 `dispatch_one` 처럼 구성원 하나에게 나눈다. 요청한 Keeper 는 결정을 승인 큐에서 직접 받는다.
- Keeper 가 읽는 문장(§7.7.3)은 요청이 가진 이름, 누구의 호출인지, 어느 Task 인지 말한다. 예: `A filesystem_write call by builder-a for Task task-42 is waiting for approval. Check whether there is work for you.`
- 사건을 받은 Keeper 에게 승인 권한이 생기지는 않는다. 결정하는 곳은 대시보드와 Auto Judge 둘이다.
- 도구 사건 생산자는 승인을 기다리는 호출(`Deferred`)에 아무것도 내지 않는다. 승인 사건이 그 순간을 말한다.

### 7.6 사건 id

- 사건에 원래 id 가 있으면 그 id 를 쓴다.
  - Goal 원장 봉투는 원장의 `event_id` 를 쓴다.
  - 검증 판정은 검증 id(`verification_id`)다. 판정은 그 검증을 기다리는 task 에만 받아서, 검증 하나에 판정이 하나다.
  - 턴이 끝난 사건은 그 턴의 ref(`<trace>#<n>`)다. 턴 기록이 같은 ref 로 이어진다.
  - 턴이 끝날 때 부르는 쪽이 그 턴의 ref 를 넘긴다. 첫 요청을 만들기 전에 끝난 턴은 ref 가 없어 새로 뽑은 id 를 쓴다(§7.7.6).
- Add-on 사건은 id 를 자기 내용에서 만든다.
  - Add-on 동작 완료는 `pb-addon-act-<요청 id 의 digest>` 다. 같은 요청은 재시작 뒤에도 같은 id 다.
  - Add-on 출력 확정은 `pb-addon-out-<instance·sequence·output id 의 digest>` 다.
    - 그 출력이 고른 행이 앞 관찰과 달라진 관찰만 사건을 낸다. 견주는 곳은 Add-on 런타임이다(`Lane_addon_types.changed_outputs`). 패치베이는 견주지 않는다.
    - 행의 `observed_at` 은 견주지 않는다. 본 시각이라서, 세상이 그대로여도 관찰마다 달라진다.
    - instance 의 첫 관찰은 행이 없는 관찰과 견준다. 설치가 다시 붙으면(재시작 포함) 행이 있는 출력은 한 번 난다.
- 승인 사건은 `approval:<승인 id>:<순간>` 이다. 순간은 `requested`·`approved`·`rejected` 다. 승인 id 는 승인 큐가 요청에 붙인 id 라서 재시작 뒤에도 같다.
- 예약 회차 사건은 `schedule-tick-<occurrence_id>` 다. 스케줄러가 같은 회차를 다시 넘겨도 같은 id 다.
- 나머지 사건은 패치베이가 `pb-<부팅 nonce>-<prefix>-<n>` 을 뽑는다. nonce 는 부팅마다 새로 뽑는 16자리 hex 다. 재시작해도 같은 id 가 다시 나오지 않는다.

### 7.7 깨움 길 하나 — carry 는 깨우는 때다

사용자 결정(2026-12-09): 「carry 하고 wake 하고 뭐가 다른건지 이해가 잘 안됨 … wake 하나로 추상화되어야할듯」.

- 모든 케이블은 같은 길로 Keeper 에게 간다. 그 길은 Keeper 의 사건 큐(`Keeper_event_queue`)다.
- 케이블이 고르는 것은 깨우는 때 하나다. 바로(`now`), 다음 틱(`at_tick`), 깨우지 않고 다음 턴에 실림(`carry`)이다.
  - Add-on 의 이름 붙은 출력을 Keeper 한 명에게 바로 잇는 케이블은 `steer` 도 고른다(#59167). `now` 처럼 깨우고, 돌고 있는 턴에 그 행을 보인다.
- 패치베이의 carry 영수증 파일, 턴 첫 요청의 `--- Since your last turn ---` 칸, 영수증 소비 표시는 지운다.
- 코드 좌표는 `origin/main` `e6c0891024e`(#58137 병합 뒤)에서 읽었다.

#### 7.7.1 지금은 두 길이다

- `now`·`at_tick`: 패치베이가 한 번 도는 예약(`masc.keeper_wake` schedule)을 만든다(`lib/patchbay_runtime.ml:598-663`, `:993-999`).
  - 예약 실행기가 때가 된 예약을 Keeper 큐에 `Schedule_due` 행으로 넣는다(`lib/server/server_schedule_consumers.ml:644-701`).
  - 그리고 Keeper 를 깨운다(`server_schedule_consumers.ml:188-247`, 깨우는 호출은 `:235`).
- `carry`: 패치베이가 Keeper 마다 영수증 파일 `<config_root>/patchbay-carry/<Keeper>.json` 에 적는다(`lib/patchbay_runtime.ml:709-747`).
  - 턴이 첫 요청을 만들 때 대기 영수증을 한 줄씩 싣는다(`:840-887`).
  - 일을 하고 끝난 턴이 소비 표시를 한다(`:889-932`, `:1591-1608`).
- Keeper 쪽에는 같은 세 때가 이미 있다. `Now | At_tick | Carry` 다(`lib/keeper/keeper_stimulus_wake_policy.mli:24-33`).
  - 큐 행의 `urgency` 가 그 때를 저장한다. `Now` 는 `Immediate`, `At_tick` 은 `Normal`, `Carry` 는 `Low` 다(`lib/keeper/keeper_stimulus_wake_policy.ml:119-123`).
  - 승인 판정은 이미 큐의 `Carry` 로 다음 턴에 실린다(`lib/keeper/keeper_task_outcome_wake.ml:30-35`, `:71-88`).
- 그래서 패치베이 carry 는 큐의 `Carry` 와 같은 일을 파일 하나로 따로 한다.

#### 7.7.2 길 고르기

세 기준으로 견줬다. 재시작을 견디는가. 한 사건이 한 Keeper 에게 한 번 가는가. 새 저장소가 없는가.

**(가) 한 번 도는 예약에 때를 싣는다.**

- 예약 payload 는 `urgency`(`immediate`·`normal`·`low`)를 싣는다(`lib/schedule/schedule_supported_kinds.ml:35-58`, `server_schedule_consumers.ml:55-62`, `:682-687`).
- 그러나 `low` 는 「깨우지 않음」이 아니다.
  - 실행기는 `urgency` 와 상관없이 Keeper 를 깨운다(`server_schedule_consumers.ml:235`).
  - 큐의 `Schedule_due` 행은 `urgency` 와 상관없이 예약 작업으로 턴을 연다(`lib/keeper/keeper_heartbeat_stimulus_intake.ml:223-224`, `lib/keeper/keeper_world_observation.ml:1892-1912`).
  - 자발 활동이 꺼진 Keeper 도 그 턴은 연다(`keeper_world_observation.ml:1965-1966`, `:1983-1986`).
- 예약 payload 의 `delivery`(`queue`·`receipt`, `schedule_supported_kinds.ml:60-91`)에 세 번째 값을 두는 길도 있다. 그래도 큐의 `Schedule_due` 행은 늘 턴을 연다. 결론은 같다.
- carry 를 이 길로 보내려면 `masc.keeper_wake` 의 뜻을 바꿔야 한다. 사람과 Keeper 가 `masc_schedule_create` 로 만드는 예약도 같은 종류다.
- 재시작은 견딘다(예약 원장). 새 저장소는 없다.
- 한 번: 예약 id 충돌을 성공으로 읽는다(`lib/patchbay_runtime.ml:632`). 다만 main 의 예약 id 는 케이블 id 와 `due_at` 도 묶는다(`:590-596`). 다시 보낸 `now` 는 id 가 달라 충돌하지 않는다.
- 고르지 않는다. carry 를 담지 못한다.

**(나) 패치베이가 Keeper 큐에 바로 넣고 때를 고른다.** 이 길을 고른다.

- 다른 생산자가 이미 이렇게 한다. 위임 답(`lib/keeper/keeper_delegate_completion_wake.ml:11-88`)과 승인 판정(`keeper_task_outcome_wake.ml:54-88`)이다.
  - 큐에 먼저 적는다. 적기가 끝나야 성공이다(`keeper_delegate_completion_wake.ml:1-10`).
  - 그다음 때에 따라 깨운다. `Now` 는 바로 깨운다. `At_tick` 은 그 Keeper 의 다음 틱 경계를 건다(`lib/keeper/keeper_keepalive_signal.ml:269-279`). `Carry` 는 아무것도 하지 않는다.
  - 큐에 적기만 해서는 Keeper 를 깨우지 않는다. 화면 칸, 대기 목록, working-context 신호만 낸다(`lib/keeper/keeper_registry_event_queue.ml:17-25`).
- 재시작: 큐 행은 파일에 남는다.
  - `At_tick` 의 틱 경계는 메모리에만 있다. 재시작 뒤에는 남은 `Normal` 행이 다음 틱 경계에 깨운다(`lib/keeper/keeper_heartbeat_loop.ml:1040-1055`, `keeper_keepalive_signal.ml:245-253`).
- 한 번:
  - 행 id(`post_id`)는 봉투의 사건 id 에서 만든다. 큐는 Keeper 마다 따로라서, 한 Keeper 에게 간 같은 사건은 같은 id 다.
  - 같은 id 의 대기 행이 있으면 큐가 다시 넣지 않는다(`lib/keeper_runtime/keeper_event_queue_state_core.ml:505-533`).
  - 큐는 처리한 행을 기억하지 않는다. 그래서 `enqueue_stimulus_once_durable_result` 로 넣는다(`keeper_registry_event_queue.ml:562-581`). 반응 원장(reaction ledger)에 턴이 그 행을 받은 기록이 있으면 넣지 않는다. 운영자가 취소하거나 옮긴 행도 받은 것으로 센다(`lib/keeper/keeper_reaction_ledger.ml:1113-1122`).
  - 원장을 읽는 범위는 `not_before` 로 줄인다. 패치베이는 라우팅 시각을 넘긴다. 넘기지 않으면 원장 전체를 읽고, 읽을 수 없는 줄 하나가 새 행을 모두 막는다(`lib/keeper/keeper_reaction_ledger.mli:352-372`).
- 패스 안과 패스 사이:
  - 한 번의 라우팅에서 같은 Keeper·같은 봉투로 가는 깨움은 하나로 합치고 가장 급한 때를 쓴다(`lib/patchbay/patchbay_engine.ml` 의 `merge_wake_effects`).
  - 패스를 건너면 같은 행이 다시 올 수 있다. 예: 생산자가 같은 사건을 다시 낼 때다(Goal 생산자가 라우팅과 cursor 쓰기 사이에 죽은 뒤). 그 Keeper 에게 같은 사건의 carry 행이 이미 있을 수 있다.
  - 지금 큐는 같은 id 에 때가 다른 행을 거절한다(`keeper_event_queue_state_core.ml:527-532`). 거절은 타입 없는 오류 글이라(`keeper_registry_event_queue.ml:576-578`) 디스크 실패와 가를 수 없다.
  - 그래서 새 종류는 Board 행처럼 사건으로 같음을 본다. 앞 행이 이기고, 때도 앞 행의 것이다(`lib/keeper_runtime/keeper_event_queue.mli:460-463` 의 `admission_identity_equal`). 큐는 「이미 있음」으로 답한다. 패치베이는 통과 기록에 「이미 있음」 줄을 적는다(§7.7.8).
- 전달에는 새 저장소가 없다. 큐 payload 에 종류 하나를 더한다. 패치베이가 한 일은 통과 기록에 따로 적는다(§7.7.8). 케이블 RFC §2 「기존 큐·원장 재사용 원칙」이 처음부터 이 길을 적었다.
- 더 나아지는 것:
  - `now` 가 예약 실행기의 다음 회전을 기다리지 않는다. 실행기는 기본 15초마다 돈다(`lib/config/env_config_runtime_services.ml:108`, `lib/server/server_bootstrap_maintenance.ml:648-662`).
  - 예약 원장에 패치베이 행이 쌓이지 않는다. 지금 그 행의 actor id 는 케이블 id 를 담는다(`lib/patchbay_runtime.ml:608`).
  - Keeper 가 예약 틀을 읽지 않는다(§7.7.3).
- 치르는 값:
  - 큐 payload 를 빠짐없이 가르는 match 가 lib 에 약 30 파일 있다(`rg -l "Task_outcome\b" lib` 가 31개). 새 종류는 그 자리마다 정한다. 빠진 자리는 컴파일러가 잡는다.
  - Librarian 이 켜진 설치에서 운영자 Keeper 의 큐에 행이 들어가면 working-context pass 가 돈다(`lib/keeper/keeper_registry_event_queue.ml:17-20`, `lib/keeper/keeper_working_context_pass.ml:116-119`, `:240-247`). 입력이 바뀐 pass 는 Librarian 모델을 한 번 부른다(같은 파일 `:3-12`). carry 영수증 파일은 이 pass 를 부르지 않았다. 자주 울리는 carry 케이블은 그만큼 부른다. 구현 전에 하루 carry 수를 잰다.

#### 7.7.3 Keeper 가 읽는 글

- 새 행은 일 문장 하나를 싣는다. `keeper_note_sentence (envelope_note envelope)` 다(`lib/patchbay_runtime.ml:576-582`). 예약 깨움의 `message` 와 같다.
  - 까닭: 큐와 Keeper 쪽 코드가 패치베이 사건 종류(`Patchbay_signal.trigger_fact`)를 따라 적지 않게 한다. 사건 종류는 아직 늘고 있다(§7.2). Board 행은 반대로 큐에 거울 타입을 둔다(`lib/keeper_runtime/keeper_event_queue.mli:37`, `:45`, `:80`).
  - 대가: 문구를 고친 빌드에서도 이미 쌓인 행은 옛 문구로 보인다.
- 문장은 일만 말한다. 어느 Task·Goal 에 무엇이 바뀌었는지, 누가 했는지다.
  - Task·Goal 참조가 있으면 그 이름을 쓴다. 예: `Task task-42 was submitted for verification by builder-a.`
  - Task·Goal 이 바뀐 사건이 아니면 무슨 일이 있었는지 말하고, 할 일이 있는지 보라고 덧붙인다. 예: `Add-on action lint finished for task-42. Check whether there is work for you.`
- 케이블 id, 잭, 출발 모듈 주소, 패치, 사건 id, digest, 행 id 는 Keeper 글에 넣지 않는다. Keeper 가 일하려고 패치베이 구조를 해석하지 않게 한다. 원문도 넣지 않는다(§3 의 「원문 금지」).
- 세 때 모두 같은 문장을 읽는다.
- 행이 같은지는 사건으로만 본다(§7.7.2). 문장과 때는 견주지 않는다. 문구를 고친 빌드가 같은 사건을 다시 넣어도 충돌하지 않는다.
- 새 종류의 때는 케이블이 고른다. 입력 종류와 보낸 사람으로 고르는 표(`Keeper_heartbeat_laws.stimulus_wake_policy_of`)를 거치지 않는다.
- 지금 `now`·`at_tick` 깨움은 예약 행으로 보인다.
  - Keeper 는 `schedule_id`, `occurrence_id`, `payload_digest` 를 읽는다(`lib/keeper/keeper_unified_prompt_event_fields.ml:250-262`).
  - `schedule_id` 를 `masc_schedule_get` 에 넘기라는 안내도 읽는다(`config/prompts/keeper.md:478-479`).
  - 새 길에서는 문장만 읽는다.
- 새 행은 턴마다 새로 오는 칸에 싣는다. 그 칸은 resume 마다 다시 보낸다(`Sent_every_resume`, `lib/keeper/keeper_context_layers.ml:280-284`).

#### 7.7.4 세 턴 길

- 자율 턴: 큐의 대기 행을 모두 후보로 읽는다(`keeper_event_queue_state_core.ml:139-147`).
  - 한 턴은 `turn.admission_max_events` 개까지 받는다. 넘는 행은 버리지 않고 다음 턴으로 남긴다(`lib/config/env_config_keeper.ml:586-596`).
  - `Normal` 과 `Low` 를 번갈아 먼저 받는다. `Low` 가 밀려 굶지 않는다(`lib/keeper_runtime/keeper_event_queue.ml:65-82`).
- 공식 클라이언트: 자율 턴과 같은 칸을 보낸다.
  - `Sent_every_resume` 칸은 세션이 가졌다고 치지 않는다. resume 마다 다시 보낸다(`lib/keeper/keeper_official_client_context_projection.ml:530-545`, `:712-722`).
  - #58137 이 고친 틈은 둘이다. 공식 클라이언트 자율 턴이 영수증을 보내지 않고 소비하던 일, 그리고 resume 때 세션이 같은 글을 가졌다며 빼던 일이다.
  - 큐 행은 그 턴의 칸으로 보낸다(시험 `test/test_keeper_official_client_host.ml:3338-3473`). 칸은 resume 마다 다시 보낸다. 큐 쪽에는 두 틈이 없다.
- 대화 턴: 큐 행을 가져가지 않는다. 대화 턴의 관찰은 대기 사건을 비워 둔다(`keeper_world_observation.ml:1793-1813`).
  - 도구를 부른 뒤의 라운드는 턴 도중 도착한 행을 미리 보여 준다(`lib/keeper/keeper_run_tools_hooks.ml:335-361`, `:820-821`; 공식 클라이언트는 `lib/keeper/keeper_official_client_host.ml:1778` 부터). 처리 표시는 하지 않는다.
  - 그래서 대화 턴은 carry 행을 처리하지 않는다. 행은 다음 자율 턴을 기다린다. 승인 판정이 지금 그렇다.
  - #58137 은 대화 턴에도 carry 줄을 싣고 소비한다. 이 RFC 뒤로는 그러지 않는다. 신호는 남지만, 사람과 대화하는 턴의 Keeper 는 그 줄을 보지 않는다.
  - RFC-keeper-reaction-and-queue §4.2 의 「어느 까닭으로 열린 턴이든」은 큐를 읽는 턴을 뜻한다.
- 도착 미리보기의 모드(`inbound_mode_of_stimulus`, `lib/keeper/keeper_arrived_stimuli.ml:18-55`):
  - `now` 행은 `FollowUp` 이다. 지금 `Schedule_due` 와 같다.
  - `at_tick`·`carry` 행은 `Coalesce` 다.
  - `steer` 행은 `Steer` 다. 행에 실린 Add-on 출력(`pe_cue`)으로 가른다. 대화 턴에도 「이 턴을 빨리 끝내라」가 붙는 것을 알고 고른 값이다(#59167).
  - `now` 를 `Steer` 로 두면 대화 턴에도 「이 턴을 빨리 끝내라」가 붙는다(`keeper_arrived_stimuli.ml:184`).
  - `carry` 를 `FollowUp` 으로 두면 턴이 끝나자마자 다음 사이클이 열린다(`lib/keeper/keeper_heartbeat_loop.ml:975-994`). RFC-keeper-reaction-and-queue §5.5-4 를 어긴다.

#### 7.7.5 처리와 남김

큐의 규칙을 그대로 쓴다. 패치베이가 따로 정하지 않는다.

- 끝난 턴(`Completed`)은 받은 행을 모두 처리 표시한다. Keeper 가 일을 했는지는 큐가 묻지 않는다(`keeper_heartbeat_loop.ml:773-783`).
- 체크포인트(`Checkpointed`)는 일거리 행을 남긴다. 새 종류는 승인 판정처럼 `Preserve_and_rotate` 다(`keeper_heartbeat_loop.ml:724-735`, `:784-804`). 세션을 바꾸면 요청에만 있던 문맥을 잃을 수 있어서다.
- 실패, 쉼, 넘김(rolled over), 입력 대기, 취소, 건너뜀은 아무것도 처리하지 않는다(`keeper_heartbeat_loop.ml:805-815`).
- carry 행만으로는 턴을 열지 않는다. 주기 경계의 사이클은 carry 가 기다리면 턴을 연다(RFC-keeper-reaction-and-queue §4.2, §5.5-3·5).
  - 기다림의 상한은 주기 하나와 턴 하나다. 주기 하나는 기본 최대 2시간이다(같은 RFC §4.2).
  - 지금 코드는 이 예외를 승인 판정에만 둔다(`keeper_world_observation.ml:1914-1928`, `:1986`). 새 종류도 같은 판정에 넣는다.
- 그룹은 구성원이 곧 턴을 여는지를 물을 때마다 등록부와 큐에서 읽는다(`Patchbay_runtime.keeper_status`). 패치베이가 따로 적어 두는 상태는 없다.
  - 바쁜 구성원은 턴 중이거나 곧 턴을 여는 Keeper 다.
  - 턴이 끝나자마자 이어서 처리하는 행(`Keeper_arrived_stimuli.follows_up_at_once`)이나 다음 틱에 깨어나는 행(`wakes_at_tick`)이 큐에 있으면 곧 턴이 열린다. heartbeat 가 쓰는 판정을 그대로 쓴다. 이런 행은 줄을 정리한 턴 바로 뒤나 틱 기한에 턴을 얻고, 늦어도 다음 주기 경계에 얻는다.
  - 주기가 곧 돌거나 돌고 있고 큐에 실려 가는 행 말고 다른 행이 있어도 곧 턴이 열린다. 깨움 신호가 걸려 있거나(`fiber_wakeup`), 주기가 시작했고 아직 턴을 열지 않았을 때다(`cycle_before_turn`). 커넥터의 채널 메시지는 `Low` 로 넣고 바로 깨우므로 이 경우다. 대화 턴 뒤에서 기다리는 주기는 기다리는 내내 턴을 열기 전이다.
  - `cycle_before_turn` 은 heartbeat 와 그 주기가 연 턴이 쓰는 메모리 표시다. 잠에서 깨거나 주기를 시작할 때 켜고, 턴이 시작하거나 주기가 턴 없이 끝나면 끈다. 깨움 신호는 잠에서 깰 때 꺼지므로, 이 표시가 없으면 대화 턴 뒤에서 기다리는 Keeper 가 대화 턴이 끝나는 순간 쉬는 구성원으로 읽힌다.
  - 깨우지 않고 넣은 행은 주기 경계까지 기다린다. carry 행과 보드 반응·추천 행이 그렇다. 그런 행만 기다리는 Keeper 는 쉬는 구성원이다.
  - 턴을 연 주기는 Owner 가 턴을 돌려준 뒤 그룹을 한 번 본다. 턴이 끝났든 실패했든 운영자가 끊었든 같다. Owner 가 멈추느라 끊은 턴과 밖에서 취소된 주기(Keeper 정지, 서버 종료)는 보지 않는다.
- 지금 패치베이 carry 와 다른 곳은 대화 턴뿐이다. 자율 턴의 `Turn_substantive` 는 끝난 턴(`Turn_completed`)이다(`lib/keeper/keeper_unified_turn.ml:1360-1362`). 체크포인트·넘김·입력 대기는 둘 다 남긴다.

신호가 사라지는 곳(큐 쪽):

- 대기 행이 4096 개면 큐가 넣기를 거절한다(`keeper_event_queue_state_core.ml:177`, `:466-467`). 패치베이는 거절을 warn 로그와 통과 기록의 「거절」 줄로 남긴다(`lib/patchbay_runtime.ml` `deliver_to_keeper`, §7.7.8).
- 받는 이름의 Keeper 가 없으면 큐에 넣지 않는다. Keeper 선언 파일(`keepers/<이름>.toml`)이 없을 때만 그렇게 본다. 통과 기록에 「전하지 않음」 줄을 적는다(§7.7.8).
  - 선언은 있고 아직 띄운 적이 없는 Keeper 는 받는다. 행은 그 큐에서 기다린다. 그룹 명단도 선언에서 읽으므로, 명단에 든 Keeper 는 「없음」이 되지 않는다.
- Keeper 가 내려가는 중이면 그 큐가 넣기를 거절한다(`Stimulus_shutdown_reserved`, `keeper_registry_event_queue.ml:477-482`, `:571-580`).
  - 이 거절은 확정 거절(`Settled`)이라 통과 기록에 「거절」 줄을 남기고 그 Keeper 에게는 다시 보내지 않는다. Task 사건(이동·생성·판정)과 웹훅은 저장소가 행을 순서대로 넘긴다. 끝나지 않는 종료는 큐를 계속 닫아 둔다(`keeper_shutdown_intake_fence.mli`). 그 Keeper 를 기다리면 다른 받는 쪽의 사건이 모두 그 행 뒤에 선다. Add-on 갱신·Add-on 동작·Fusion 심의 거절도 통과 기록에 남기고 넘겨 뒤의 무관한 행을 막지 않는다. 반대로 Keeper 전달의 큐 저장 실패·반응 원장 읽기 실패(`Stimulus_storage_error`), 웹훅 본문 권한 쓰기·신원 읽기 실패(`` `Uncertain ``) 같은 재시도 가능 거절(`Keeper_retryable`)은 행을 저장소에 남겨 다음 회차에 다시 라우팅한다.
  - 예약 회차는 Keeper 한 명의 것이라 기다린다. 큐가 거절하면 스케줄러가 회차를 쥐고 다시 넘긴다.
  - 서버가 내려가는 동안에는 Task 사건, 웹훅, Goal 원장 줄을 라우팅하지 않는다. 행은 저장소에 남고 다음 시작 때 라우팅된다. 내려가기 시작한 뒤 받는 쪽이 거절한 행도 남는다(`route_kept_row`).
  - 라우팅이 끝나지 않아 저장소에 남은 Task 사건과 웹훅은 다음 Task 사건, 다음 웹훅, 유지보수 주기(60초)에 다시 라우팅된다(`recover_sources`).
  - 검사의 끝은 실행 기록이 행을 쥔다. 끝 줄을 「아직 안 냄」(`signal = Unrouted`)으로 먼저 적고, 라우팅이 끝나면 「냄」(`Routed`)으로 다시 적는다. 그 사이에 서버가 멈추거나 라우팅이 실패하면 유지보수 주기마다 다시 낸다(`Keeper_check_run_service.settle_owed`).
  - Task 사건의 행은 그 사실을 만드는 커밋이 backlog 의 outbox 에 같이 쓴다. 이동, 생성, 판정이 모두 같다. 행은 사건 id, 리비전, 한 사람, Goal 연결을 커밋 때 값으로 싣는다. backlog 를 읽을 때 행의 값이 사실과 맞는지 다시 검사한다(`Patchbay_task_input.evidence`).
- 도구 사건은 메모리 큐를 거쳐 호출이 끝난 순서대로 라우팅된다. 도구 호출은 패치베이를 기다리지 않는다. 큐에는 상한이 없다. 서버가 멈추면 아직 라우팅하지 않은 도구 사건은 사라진다. 승인, Board 사건처럼 원천이 행을 보관하지 않는 사건은 모두 같다.
- 웹훅 사건은 Keeper 에게 줄을 넣기 전에 본문을 읽을 권한을 준다(`Lane_webhook_ingress_store.grant_keeper`). 등록되지 않은 Keeper, 신원을 읽지 못한 Keeper, 권한을 적지 못한 경우에는 줄을 넣지 않고 「거절」 줄을 남긴다.
- 반응 원장에 읽을 수 없는 줄이 있고 그 행을 받은 기록도 없으면 넣기가 실패한다(`keeper_reaction_ledger.mli:352-372`). 한 번만 넣으려는 확인이 답을 못 내서다.
- 큐 파일을 읽을 수 없으면 격리한다(`lib/keeper_runtime/keeper_event_queue_quarantine.mli:1-3`). 그 파일의 대기 행은 Keeper 에게 가지 않는다. 모든 입력 종류가 같다.
- 운영자는 행을 취소하거나 다른 Keeper 로 옮길 수 있다(`keeper_registry_event_queue.ml:27-41`). 잃는 것이 아니라 운영자의 결정이다.

#### 7.7.6 지우는 것

`lib/patchbay_runtime.ml`:

- 영수증: `carry_dir_path`·`carry_file_path`(`:57-66`), `carry_entry_matches`(`:665-674`), `read_carry_items`(`:678-696`), `save_carry_items`(`:698-707`), `persist_carry_receipt`(`:709-747`), `carry_field_string`·`carry_field_present`·`carry_assoc_set`(`:749-771`), `carry_ref`·`carry_refs`(`:773-794`), `carry_key`·`equal_carry_key`(`:796-802`), `carry_entry_key`(`:806-815`), `carry_line`(`:819-837`), `pending_carry`(`:840-866`), `carry_block_heading`(`:868`), `carry_consumed_by`(`:889-899`), `settle_carry`(`:901-932`).
- 영수증만 쓰던 도우미: `json_assoc_opt`·`json_string_opt`·`json_list_opt`(`:72-85`), `payload_ref_to_yojson`(`:91-96`). 남겨 두면 쓰지 않는 값이라 빌드가 깨진다.
- 턴 시작: `started_turn`(`:804`)과 `on_keeper_turn_started`(`:870-887`).
  - `on_keeper_turn_finished` 의 소비 부분(`:1591-1608`)과 `~outcome` 인자도 지운다.
  - `Turn_closed` 사건 id 로 쓰는 턴 ref(`:1572-1579`)는 부르는 쪽이 넘긴다.
- 예약 깨움: `build_wake_payload_parts`(`:438-462`), `keeper_note_title`(`:572-574`, 예약 제목에만 쓰임), `build_wake_payload`(`:584-588`), `schedule_id_for_wake`(`:590-596`), `enqueue_keeper_wake`(`:598-663`).
- `execute_effect` 의 `Wake_keeper` 세 갈래(`:993-1009`)는 큐에 넣는 함수 하나를 부르고 때만 넘긴다.
- `lib/patchbay_runtime.mli` 의 설명과 선언: `:11-19`, `:46-50`, `:113-160`.

부르는 곳(`git grep` 으로 센 것):

- `on_keeper_turn_started`: `lib/keeper/keeper_turn.ml:771`, `lib/keeper/keeper_unified_turn.ml:635`.
- `on_keeper_turn_finished`: `keeper_turn.ml:1341`, `keeper_unified_turn.ml:311`. 대화 턴의 배관(`keeper_turn.ml:389`, `:1329-1347`, `on_patchbay_turn_started`)도 지운다.
- `Patchbay_carry` 칸: `lib/keeper/keeper_context_layers.ml:125`, `:169`, `:243`, `:251`, `:270-272`, `:284`, `keeper_context_layers.mli:78`, `lib/keeper/keeper_official_client_context_projection.ml:967`, `keeper_unified_turn.ml:650`.
- 대화 턴 문맥의 carry 칸: `Keeper_direct_turn_context.prepare ~carry_text` 와 `carry` 칸(`lib/keeper/keeper_direct_turn_context.ml:8`, `:32`, `:47`, `:73-79`, `.mli:19`, `:25`, `:46`). 부르는 곳은 `keeper_turn.ml:778`, `:794` 다.
- `Patchbay_signal.trigger_fact_of_string`(`lib/patchbay/patchbay_signal.ml:126`, `.mli:73`): lib·bin·test 에서 부르는 곳은 `carry_line`(`lib/patchbay_runtime.ml:824`) 하나다. 같이 지운다.
- 시험:
  - carry 영수증 시험: `test/test_patchbay_runtime.ml:121`, `:208`, `:276`, `:347`, `:711`, `:771`, `:937`, `:1005`, `:1037`, `:1073`, `:1181`, `:1223`, `test/test_patchbay_addon_act.ml:193`.
  - carry 칸 시험: `test/test_keeper_context_layers.ml:129`, `:235-236`, `test/test_keeper_claude_code_runtime.ml:1320`, `:1517`, `test/test_keeper_wake_turn_context.ml:882`, `:905`, `:912`.
  - `~carry_text` 를 넘기는 시험: `test/test_keeper_direct_goal_provider_wire.ml:57`, `:262`, `:340`, `:461`, `test/test_keeper_wake_turn_context.ml:805`, `:866`, `:897`, `:1730`.
  - 예약 수로 깨움을 보는 시험은 컴파일되지만 돌면 깨진다(`test/test_patchbay_runtime.ml:181`, `:581`, `:837`, `:1174`). 「carry 는 예약을 만들지 않는다」 확인(`:408`, `:501`, `:712`, `:738`)은 늘 통과해 뜻을 잃는다. 둘 다 큐 행과 그 `urgency` 를 보게 고친다.

#### 7.7.7 hard cut

- 남은 `<config_root>/patchbay-carry/*.json` 은 읽지 않는다. 읽는 코드를 지우고, 옮기는 코드는 만들지 않는다.
- 업그레이드 때 대기 중이던 영수증은 Keeper 에게 가지 않는다. changelog 에 Fresh state required 로 적는다. 운영자는 그 폴더를 지워도 된다.
- 업그레이드 전에 만든 `patchbay-wake-*` 예약은 보통 예약이다. 때가 되면 예약 실행기가 한 번 전한다. 그 한 번은 예약 행으로 보인다. 지우는 코드는 만들지 않는다.

#### 7.7.8 영향

- 패치베이가 한 일을 적는 기록(통과 기록, passage record. `<base>/.masc/patchbay-passages/YYYY-MM/DD.jsonl`):
  - 케이블이 사건을 Keeper 에게 전할 때마다 줄 하나를 붙인다. 깨우는 때(`now`·`at_tick`·`carry`)와 상관없이 같다.
  - 줄은 행을 큐에 넣은 뒤, Keeper 를 깨우기 전에 붙인다. 라우팅이 취소되는 중이어도 붙인다. 넣은 행의 줄이 깨우는 도중의 취소로 빠지지 않는다.
  - 그룹으로 가는 케이블은 받을 구성원을 정한 그때 줄을 붙인다. 그룹에 구성원이 없으면 「전하지 않음」 줄을 붙이고, 받는 쪽 대신 케이블이 끝나는 잭을 적는다. Fusion deliberate 로 가는 케이블은 심의를 시작하면 「전함」, 같은 사건이 다시 오면 「이미 있음」, 사건에 포인터가 없으면 「전하지 않음」(포인터 없음) 줄을 붙인다.
  - 줄은 시각, 패치 id 와 케이블 id, 그때 케이블의 `from` 잭과 `to` 잭, 사건, 받는 Keeper 와 깨우는 때, 결과를 적는다.
    - 케이블 id 만으로는 어느 케이블의 줄인지 알 수 없다. 끝을 옮겨도 id 는 남고, 지운 케이블의 id 는 새 케이블이 다시 받는다. 그래서 두 잭을 같이 적는다.
  - 결과는 넷 가운데 하나다. 넣음(큐 행 id), 이미 있음(큐 행 id), 거절(까닭), 전하지 않음(까닭).
  - Gate 나 Switch 로 들어가는 케이블은 사건을 넘겼을 때 「넣음」 줄을 붙인다. 큐에 넣은 행이 없어 행 id 는 비고, 받는 쪽 대신 케이블이 끝나는 잭을 적는다. Switch 는 분기가 몇이든 한 줄이다. 어느 분기도 사건을 읽지 않으면 줄이 없다.
  - 케이블의 `gate` 나 케이블이 들어가는 Gate 가 닫혀 있으면 「전하지 않음」(조건 닫힘) 줄을 붙인다. 케이블은 `when` 을 먼저 읽고, `when` 이 거른 사건에는 줄을 붙이지 않는다. 사건을 붙들었다가 조건이 열릴 때 다시 보내지 않는다.
  - Keeper 로 가는 줄에서 「전하지 않음」의 까닭은 넷이다. 그 이름의 Keeper 가 없다. 개인 Keeper 인데 패치가 운영자 전용이 아니다. 누구의 Keeper 인지 읽지 못했는데 패치가 운영자 전용이 아니다. 턴 끝이나 그룹 유휴가 낸 전달이 그 턴으로 되돌아오는 고리를 닫는다(§5.2).
    - 권한 기록을 읽지 못하면 개인 Keeper 와 운영자 Keeper 를 가를 수 없다. 그동안은 모든 Keeper 를 개인 Keeper 처럼 다루고, 까닭은 「개인 Keeper」가 아니라 「읽지 못함」으로 적는다.
  - 그룹으로 가는 줄에서 구성원을 찾지 못한 까닭은 둘로 가른다. 읽을 것을 다 읽었으면 「구성원 없음」이다. 그룹 폴더, 그 그룹 파일, 엔진이 돌리는 Keeper 의 선언 가운데 읽지 못한 것이 있으면 「구성원을 읽지 못함」이다.
    - 선언을 읽지 못한 Keeper 는 파일이 있는 어느 그룹이든 가리킬 수 있다. 그래서 선언 하나가 깨지면 파일이 있는 빈 그룹은 모두 「읽지 못함」이 된다.
    - 파일이 없는 그룹은 선언이 가리켜도 구성원이 생기지 않는다. 그래서 선언이 깨져 있어도 「구성원 없음」이다.
    - 구성원을 한 명이라도 찾은 그룹은 읽힌 구성원에게 전하고, 읽지 못한 구성원 몫의 줄은 남기지 않는다.
  - 케이블의 `when` 이 Goal 포인터를 묻는데 그 Task 의 Goal 연결을 읽지 못했으면 「전하지 않음」 줄을 적는다. 받는 쪽을 고르기 전이라, 이 줄은 받는 쪽 대신 케이블이 끝나는 잭을 적는다.
  - 한 번의 라우팅에서 여러 케이블이 같은 사건을 같은 Keeper 에게 전하면 전달은 한 번이고 줄은 케이블마다 하나다.
  - Add-on 갱신과 Add-on 동작으로 가는 케이블도 전달마다 줄 하나를 붙인다. 살아 있는 Add-on 인스턴스가 없으면 「전하지 않음」이다. 동작은 인스턴스가 여럿이어도 「전하지 않음」이다. 턴 끝이나 그룹 유휴가 부른 동작이 고리를 닫아도 「전하지 않음」이다(§5.2).
  - 라우팅은 이 기록을 읽지 않는다. 줄을 붙이지 못하면 warn 로그만 남기고 전달은 그대로다.
  - 그 행을 받은 턴은 이 기록에 적지 않는다. 케이블이 넣은 행이 아직 큐에 있는지는 큐를 읽어 센다.
  - `Query.patchbay` 는 케이블마다 `passage` 를 낸다. 넣은 수, 이미 있던 수, 전하지 못한 줄의 까닭별 수, 아직 큐에서 기다리는 행 수다.
    - 그 케이블 id 의 줄 가운데 두 잭이 지금 케이블과 같은 줄만 센다. 「통과 기록」 목록(`Query.patchbayCablePassages`)도 `fromJack`·`toJack` 으로 두 잭이 같은 줄과 그 줄의 큐 대기 수만 낸다.
    - 두 잭이 같으면 같은 케이블로 본다. 끝을 되돌리거나, 지운 케이블과 두 잭이 같은 케이블을 그 id 로 다시 만들면 앞의 줄을 다시 센다.
  - 케이블의 `lastSubjectKey`·`lastFiredAt` 은 그 케이블의 마지막 「넣음」 줄에서 읽는다.
  - 랙은 케이블의 가장 늦은 「전하지 않음」·「거절」 줄을 본다. 그보다 늦은 「넣음」 줄이 없고 까닭이 조건 닫힘이 아니면 그 케이블을 「전하지 않음」으로 그리고 까닭을 적는다. 한 사건의 줄은 시각이 같다. 그래서 같은 시각의 「넣음」 줄은 같은 사건의 다른 전달로 보고 표시를 남긴다. 그 뒤에 「넣음」 줄이 생기면 표시는 사라진다.
    - 조건 닫힘은 패치가 시킨 대로 멈춘 것이라 고장으로 세지 않는다. 케이블을 눌렀을 때 나오는 문장과 통과 기록 목록에만 나온다.
    - 서버가 통과 기록을 읽지 못하면 케이블을 「통과 기록 모름」으로 그린다. 「첫 신호 대기」로 그리지 않는다.
- 랙의 깨움 고르기: 값 셋(`NOW`·`AT_TICK`·`CARRY`)과 TOML 값(`now`·`at_tick`·`carry`)은 그대로다. #59167 이 `STEER`(`steer`)를 더했다(`dashboard/src/workspaces/lanes/patchbay-model.ts:17`, `:350-354`). 저장한 패치는 그대로 읽힌다.
- 따라해보기 가이드(`docs/guides/patchbay-walkthrough.md`): main 은 carry 가 「아직 서버에 없다」고 적는다(`:35`). #58148 이 #58137 의 동작으로 고친다. 이 RFC 의 구현 PR 이 다시 고친다.
  - `--- Since your last turn ---` 칸 대신 큐 행으로 실린다.
  - 대화 턴에는 실리지 않는다.
  - 처리 표시는 큐 규칙을 따른다.
- 템플릿: `config/patch-templates/make-and-review.toml` 의 케이블은 `wake` 를 적지 않아 `now` 다. 바뀌지 않는다.
- 전역 반응 스위치(`reactive.enabled`, `lib/config/env_config_keeper.ml:56-63`): 지금 예약 깨움은 예약 작업이라 이 스위치를 보지 않는다. 새 길의 `now`·`at_tick` 행은 반응 입력이라 스위치가 꺼지면 턴을 열지 않는다(`keeper_world_observation.ml:2023`). Keeper 마다의 반응 플래그는 늘 켜져 있다(`lib/keeper/keeper_lifecycle_gate_env.ml:25-29`).

#### 7.7.9 지키는 것

- Keeper 는 패치베이 구조를 몰라도 된다(§7.7.3).
- 패치베이 없이도 masc 는 돈다. 큐에 종류가 하나 늘 뿐이다. 패치베이를 쓰지 않는 workspace 에는 그 행이 생기지 않는다.
- 처음부터 허용 목록이나 필수 키를 두지 않는다.
- 옛 데이터를 읽는 코드를 만들지 않는다(§7.7.7).

#### 7.7.10 구현 체크리스트

1. 큐 payload 에 패치베이 종류 하나를 더한다. 사건 id 와 일 문장을 싣는다. 같음은 사건으로 보고 앞 행이 이긴다(§7.7.2, §7.7.3).
2. `enqueue_stimulus_once_durable_result` 로 넣고 `not_before` 에 사건이 일어난 시각을 넘긴다. 저장소가 쥐고 있던 행은 일어난 날과 다른 날에 라우팅될 수 있어서다(Task 사건과 웹훅은 `observed_at`, 예약 회차는 `due_at`). 그 밖의 사건은 라우팅 시각을 넘긴다. 넣음·이미 있음·거절을 타입으로 돌려준다(§7.7.2, §7.7.5).
3. 넣은 뒤 때에 따라 깨운다. `now`·`steer` 는 바로, `at_tick` 은 틱 경계, `carry` 는 깨우지 않는다(§7.7.2).
4. 판정과 모드를 정한다(§7.7.4, §7.7.5).
   - `now`·`at_tick` 행은 반응 입력이다. `carry` 행은 주기 경계에서만 턴을 연다. 승인 판정과 같은 자리에 넣는다.
   - 도착 모드는 `now` 가 `FollowUp`, `steer` 가 `Steer`, `at_tick`·`carry` 가 `Coalesce` 다.
   - 체크포인트 정책은 `Preserve_and_rotate` 다.
5. 턴마다 새로 오는 칸에 문장만 싣는다. 그 칸은 `Sent_every_resume` 다(§7.7.3).
6. §7.7.6 의 목록을 지운다. 예약 수로 깨움을 보던 시험은 큐 행과 그 `urgency` 를 보게 고친다.
7. 전달마다 통과 기록에 줄 하나를 적는다. 줄은 깨우는 때와 큐 행 id 를 적는다(§7.7.8).
8. 랙은 통과 기록이 센 횟수를 그린다(§7.7.8).
9. 따라해보기 가이드의 carry 항목을 고친다(§7.7.8).
10. changelog 에 Fresh state required 를 적는다. 남은 carry 영수증은 가지 않는다(§7.7.7).
11. 구현 전에 하루 carry 수를 잰다. working-context pass 가 그만큼 돈다(§7.7.2 「치르는 값」).

#### 7.7.11 확인하지 못한 것과 남는 것

- 반응 원장이 턴이 받은 기록을 얼마나 오래 두는지 확인하지 못했다. 기록이 없어진 뒤 같은 사건이 다시 오면 한 번 더 간다.
- 공식 클라이언트 자율 턴에 큐 행이 실리는 것은 코드와 시험(`test/test_keeper_official_client_host.ml:3338-3473`)으로 읽었다. 실제 턴으로 보지는 않았다.
- 도착 미리보기 글은 모든 행이 「이 턴이 끝나면 자기 턴을 연다」고 말한다(`keeper_arrived_stimuli.ml:193-196`). `Coalesce` 행에는 맞지 않는다. 승인·Board 행도 지금 같다. 이 RFC 범위 밖이다.
- 새 payload 종류와 칸의 이름은 구현 PR 에서 정한다.

### 7.9 서버가 내는 패치 템플릿

- 템플릿 파일은 `config/patch-templates/<id>.toml` 이고 바이너리에 같이 들어간다.
- 템플릿은 패치와 같은 파서(`Patchbay_toml`)로 읽는다. 시험이 모든 템플릿을 그 파서와 그래프 검사에 통과시킨다.
- 템플릿에는 통과 이력(마지막 대상, 마지막 시각)이 없다. 그 값은 통과 기록에만 있다.
- `Query.patchbay.templates` 가 템플릿을 내린다. 대시보드는 템플릿 목록을 따로 들지 않는다.
- 폴더 템플릿은 템플릿 메뉴의 카드를 `<id>/card.toml` 에 둔다(`lib/patchbay_template_card.mli`).
  - 카드는 순서(`order`), 분류(`category`), 짧은 이름(`short_label`), 요약(`summary`)을 적는다.
  - 출력 연결(`output_binding`)은 적지 않아도 된다. 값은 `chosen_installation` 하나다. 템플릿이 적은 Add-on 설치는 예시다. 적용할 때 운영자가 고른 실행 중인 설치가 패치 안에서 그 자리를 모두 대신한다.
    - 고른 설치의 출력은 템플릿 출력 하나의 자리를 맡고, 거기서 나가는 템플릿 케이블을 모두 받는다. 여러 출력이 한 자리를 같이 맡아도 된다.
    - 맡은 출력이 없는 자리의 케이블은 저장하지 않는다. 패치의 다른 곳에서 부르지 않는 그룹도 만들지 않는다. 화면은 빈 자리를 이름으로 알린다.
  - 카드의 분류와 출력 연결은 적힌 그대로 비교한다. 앞뒤 공백이 있으면 거절한다. 짧은 이름과 요약만 앞뒤 공백을 지운다.
  - 카드가 없거나 서버가 읽지 못하는 폴더 템플릿은 거절한다. 메뉴는 카드가 있는 템플릿만 그룹과 같이 적용한다. 카드 없이 실린 그룹은 쓸 길이 없다.
  - `<id>.toml` 하나로 된 템플릿에는 카드도 그룹도 없다. 메뉴의 「서버 템플릿 · 꺼진 초안」에 보인다.
  - 카드를 패치 파일에 넣지 않는다. 같은 파서가 저장한 패치를 읽고, 저장한 패치에는 메뉴 자리가 없다.
- 이 개정이 더하는 GraphQL 표면(§7.2 `produced`, §7.9 `templates`, §7.11 `Goal.measurements`)은 task-4486 의 id 권고를 따른다. `Node` 가 아닌 새 타입에 `id: String` 을 두지 않는다. 실체면 `Node` 를 구현하고, 아니면 `templateId` 처럼 이름 붙인 id 를 쓴다([RFC-a-client-asks-by-name-and-the-shape-is-written-once.md](RFC-a-client-asks-by-name-and-the-shape-is-written-once.md) §3.7).

### 7.10 Goal 판정과 Keeper 깨움

1. Keeper가 매 턴 읽는 Goal 블록은 검증 저장소의 판정을 현재 `criterion_revision`과 대조한다. `summary_verdict`에는 입증 여부와 검증자의 실제 반박 이유가 들어간다. 일반 전환 메모는 `summary_review_note`로 따로 읽는다. Pause에 붙인 메모와 Resume를 거쳐도 같은 기준의 반박 이유가 보인다. 기준이 바뀌면 새 기준의 판정을 기다린다. 검증 저장소를 읽을 수 없으면 Goal을 계속 표시하고 판정 확인 실패를 알린다.
2. `Executing`·`Verifying`은 진행 중인 Goal로 보인다. 증명이 통과한 `Awaiting_confirmation`은 사람의 확인을 기다리는 관측 행으로 보인다. 그 행에는 판정 근거를 싣고 측정이나 완료를 요구하는 지시는 싣지 않는다. Pause 또는 Block 상태의 Goal은 재개할 때 해당 단계에 따라 다시 보인다. 이 계약은 `Keeper_unified_prompt.active_goal_summaries`와 실제 provider 요청을 읽는 `test_keeper_goal_verdict_lifecycle`에서 확인한다.
3. 자동으로 깨어나는 Keeper는 저장한 케이블이 정한다. 예를 들어 `goal:<id>.out.executing`을 담당자의 inbox에 연결하면 반박 뒤 다시 실행 단계로 돌아왔을 때 그 담당자가 입력을 받는다. `goal:<id>.out.awaiting_confirmation`에도 별도 수신자를 연결할 수 있다. Goal 생명주기의 기준 검토·검증·사람 확인은 각 도메인이 계속 수행한다.

전역 대화 줄 `[goal_verdict]`와 `pending_notifications` 전달기는 제거됐다. 옛 Goal 문서의 알림 키는 다음 정상 저장에서 빠진다. 남아 있는 `goal-notification-delivery.lock` 파일을 복구나 blob 정리가 사용하는 경로도 없다. 감사 원장의 `pending_events`는 `Goal_store.flush_pending_events`와 유지보수의 `Goal_effects`가 Goal 저장소 잠금 아래에서 전달한다. 이 경로는 측정과 단계 이력을 재시작 후에도 복구한다.

### 7.11 Goal 측정 사건

- 측정을 기록하면 원장에 `measured` 행이 붙는다. 행에는 `measurement_id`, `goal_id`, `criterion_revision`, `observed_value`, `evidence`, `actor`, `recorded_at` 가 있다.
- `Goal_measurement.record`는 현재 기준 리비전을 확인한 뒤 `transact_goal`에서 측정 전체를 담은 `measured` 행을 `goals.json`의 `pending_events`에 커밋한다.
- 대기열을 하나만 두므로 원장의 행 순서가 커밋 순서와 같다.
- `goal_measurements.json` 에는 새 칸이 없다. 스키마는 version 1 그대로이고, 지우는 것도 없다.
- `transact_goal` 은 Goal 행이 그대로이고 넣을 사건도 없으면 아무것도 쓰지 않는다. `measured` 사건이 있으면 Goal 행이 그대로여도 `goals.json` 을 쓴다.
- 최신값 조회는 대기 중인 행까지 커밋 순서로 읽는다. 전달기는 최신값 파일과 원장을 모두 반영한 뒤 대기 행을 지운다. 중단 후에는 같은 사건 ID와 측정 ID로 전달을 재개한다.
- 기록한 호출이 바로 원장에 옮긴다. 60초 정비 단계는 실패한 옮기기만 다시 한다(§7.3).
- 측정 저장소는 지금처럼 Goal 마다 최신 한 행이다. 이력은 원장에서 읽는다(GraphQL `Goal.measurements`).
- 행의 `actor` 는 §7.3 처럼 자격 증명이 대신하는 쪽을 `{kind, id}` 로 적는다. 측정 저장소의 `actor` 문자열은 그 `id` 다. 누구인지 모르면 측정을 받지 않는다.

### 7.12 단계

| 스택 | 내용 |
|---|---|
| G | 판정 알림 삭제(§7.10-2) → `pending_notifications` 삭제 → 단계 행 정리와 `goal_criterion_reviewed` → `measured` 행(§7.11) |
| A | Goals 탭: 측정·증거 링크·확인한 사람 → 측정 이력 → 검증 실행 Node 와 목록 |
| P | 생산자 목록(§7.2) → 주소 집합(§2.2) → 사건 id·그룹 `all_idle`(§7.6) → Goal 원장 생산자(§7.3) → Board·도구 `called` 생산자 → 깨움 길 하나(§7.7) → 대시보드 프리셋·따라해보기 정리와 잭 삭제(§7.4) |
| B·C | 템플릿을 서버로(§7.9), 대시보드 프리셋의 가짜 통과 이력 삭제 |

- 잭 삭제 층은 task-4486 1층 위로 rebase 해서 넣는다(§7.4).

### 7.13 남는 것

- 포트별 `produced_ref_kinds` 가 실제보다 넓다. 도구 사건과 `turn_closed` 는 ref 를 싣지 않는데 모든 kind 를 낸다고 적혀 있다.
- Pause·Resume·Block·Unblock 에 적은 메모는 `last_review_note` 를 덮는다(`lib/workspace_goals.ml:1214-1217`). 거절 → 메모 있는 Pause → Resume 이면 Goal 블록은 메모를 보이고 거절 이유는 사라진다. 판정은 검증 원장에 남는다.
- Goal 블록의 그 줄에는 판정 결과 낱말, 시각, 기준 리비전이 없다(`config/prompts/keeper.md:157-158`). Drop 이유와 Pause·Reopen 메모도 같은 줄을 쓴다.
