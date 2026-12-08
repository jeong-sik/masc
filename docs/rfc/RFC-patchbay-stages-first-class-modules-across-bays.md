---
rfc: "patchbay-stages-first-class-modules-across-bays"
title: "패치베이가 1급 모듈을 개별 페이스플레이트로 세우고 신호 단(Bay)을 따라 직렬·병렬로 잇는다"
status: Draft
created: 2026-12-08
updated: 2026-12-08
author: jeong-sik
related: ["a-patch-cable-connects-named-jacks-across-modules", "keeper-group-is-a-config-file-that-names-its-goals", "lane-patch-feedback", "keeper-reaction-and-queue", "lane-declaration-operator-authority", "a-connector-reply-is-the-turns-answer", "0482"]
---

# RFC patchbay-stages-first-class-modules-across-bays: 패치베이가 1급 모듈을 개별 페이스플레이트로 세우고 신호 단(Bay)을 따라 직렬·병렬로 잇는다

- 상태: **초안.** [RFC-a-patch-cable-connects-named-jacks-across-modules.md](RFC-a-patch-cable-connects-named-jacks-across-modules.md) 의 후속 확장 계약이다.
- 기준 코드 좌표: `origin/main` `97525d0aa29`.
- 독립 구현 코어: `lib/patchbay_stage/` (`masc.patchbay_stage`: `Patchbay_first_class`, `Patchbay_bay_layout`) — 진행 중인 Native Stack `#57829` (`lib/patchbay/`, `dashboard/src/workspaces/lanes/patchbay-*`)와 파일 충돌 없이 병행 착지할 수 있는 순수 OCaml 코어다.

## 0. 요약

1. **14-생성자 1급 모듈 우주 (`Patchbay_first_class.module_addr`)**: 기존 6종 패치베이 모듈에 더해 MASC 헌법(`docs/constitution.xml` `<domain>` · `<feature_surface>`)이 정의한 핵심 도메인·심의·자율·입출력 객체를 개별 주소가 있는 1급 모듈로 확장한다 — 개별 `Goal` (`goal:<goal_id>`), `Task` 세부 전이 포트(`domain:tasks`), `Verifier` (`domain:verifier`), `Fusion` 패널+심판 심의(`fusion:<profile_id>`), 개별 `Board` 서브보드(`board:<sub_board>`), `Schedule` 시계/LFO(`schedule:<schedule_id>`), `Connector` 외부 입출력(`connector:discord | slack | broadcast`), `Artifact` (`domain:artifacts`), `Candle` 보상 원장(`domain:candle`).
2. **개별 1급 페이스플레이트 법칙 (Un-Bucketing Law)**: `[[cables]]` 또는 `[[bays]]` 에서 참조되거나 명시적으로 마운트된 모든 모듈은 자기만의 독립 카드(1 vertex = 1 `module_addr`)로 랙에 선다. `All Keepers` / `All Domains` / `All Tools` 같은 묶음(bucket) 카드로 합치지 않으며, 미연결 카탈로그 항목은 검색 가능한 `+ 모듈 꽂기` 서랍에 둔다.
3. **N-Bay 신호 단(Stage Bay) 레이아웃 대수 (`Patchbay_bay_layout`)**: 모듈 종류가 아니라 **신호 흐름 위상(topology)** 과 선택적 **`[[bays]]` 고정 핀**으로 가로 단(`Bay 0 .. Bay K-1`)과 세로 슬롯(`Slot 0 .. Slot M-1`)을 계산한다.
   - **직렬 N-단 체인** (`- a - b - c - d - e -`)은 가로 5단(`Bay 0..4`)으로 펼쳐진다.
   - **다이아몬드 팬아웃 + 단 내부 수직 스파인 + 팬인** (`가 -> {a, b, c, d} -> 나` 와 `a - b - c - d` 수직 연결)은 단순 최장 경로 계단화가 아니라 **병렬 코호트 축약(Parallel Cohort Contraction)** 으로 `Bay 0 = [가]`, `Bay 1 = [a, b, c, d]`(수직 슬롯 `0..3`), `Bay 2 = [나]` 로 배치된다.
4. **닫힌 3분기 케이블 기하**: 모든 케이블은 `Forward_span | Intra_bay_vertical | Feedback_return` 세 변형 중 하나로 결정적 분류된다.
5. **무턴 순환 차단 일관성**: `Mod_fusion` 은 `Mod_addon` 과 마찬가지로 `evaluate_turn_feedback` 이 도는 LLM 턴 경계가 아니므로, `Mod_keeper` 나 `Mod_group` 을 거치지 않고 `Mod_utility` · `Mod_addon` · `Mod_fusion` 만으로 닫히는 단일/다중 패치 순환은 결정적 Tarjan SCC 가 정적으로 거절한다(`Combinational_utility_cycle` / `Turnless_async_cycle`). `fusion:*.in.deliberate` 역시 `addon:*.in.act:*` 와 동일하게 `[patch].operator_authority = true` 를 요구한다.

## 1. 문제 정의: 고정 섀시와 묶음 카드의 두 가지 한계

### 1.1 종류 기반 고정 열/선반 배치는 토폴로지를 무너뜨린다

고정 3열(`Sources | Utilities | Voices`) 또는 고정 2선반(`top: 원천·조건 | bot: 담당 팀·실행`) 섀시는 모듈의 **신호 순서**가 아니라 **모듈 종류**로 물리 위치를 고정한다.

- `- a - b - c - d - e -` 처럼 `Keeper` 5명이나 `Group` 5개를 직렬 파이프라인으로 이으면 다섯 카드가 한 열(또는 한 선반)에 뭉쳐 U자 헤어핀 케이블만 쌓인다.
- `가 -- {a | b | c | d} -- 나` 처럼 팬아웃·팬인 사이에 `a - b - c - d` 수직 상호배선이 있는 다이아몬드 메시에서도 단순 DAG 최장 경로(`rank(v) = 1 + max pred`)를 그대로 쓰면 `가(0) -> a(1) -> b(2) -> c(3) -> d(4) -> 나(5)` 대각 계단으로 흩어져 병렬 심의단 구조가 보이지 않는다.

### 1.2 묶음 카드와 전역 도메인 싱글턴은 MASC 1급 객체를 가린다

- 개별 `Keeper`(`keeper:a`, `keeper:b`), 개별 `Tool`(`tool:masc_transition`), 개별 도메인을 하나의 "기본 이벤트" / "개인 키퍼" / "도구 실행" 카드로 접어 넣으면 `a` 와 `b` 를 서로 다른 단(Bay)에 세울 수 없다.
- 기존 `domain:goals`, `domain:board` 는 `out.all` 외 전용 출력 포트가 없었고, 특정 `goal:<goal_id>` 나 특정 서브보드 `board:<sub_board>` 를 독립 모듈로 꽂을 수 없었다.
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

## 3. 개별 1급 페이스플레이트 법칙 (Un-Bucketing Law)

1. **1 주소 = 1 정점 = 1 카드**: `[[bays]]` 에 핀되었거나 `mounted` 목록에 올랐거나 `[[cables]]` 의 `from` / `to` 끝점으로 등장하는 모든 `module_addr` 는 랙 그래프의 **독립 정점**이 된다.
   - `keeper:a` 와 `keeper:b` 는 서로 다른 카드다(`Bay 0` 과 `Bay 1` 에 떨어져 설 수 있다).
   - `goal:g-1` 과 `goal:g-2`, `board:rfc` 와 `board:incidents`, `tool:masc_transition` 과 `tool:masc_lane_act` 역시 각각 독립 카드다.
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

### 5.1 선택적 `[[bays]]` TOML 확장 (하위 호환)

기존 `<config_root>/patches/<id>.toml` 에 선택적으로 `[[bays]]` 테이블 배열을 덧붙인다. 생략하면 100% 자동 레이아웃으로 동작한다.

```toml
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

- 허용 키는 `id` (필수, `slug`), `title` (선택, 문자열, 생략 시 `id`), `modules` (필수, 비어 있지 않은 문자열 배열 — 각 원소는 `parse_module_addr` 통과 필수) 세 가지뿐이다. 알 수 없는 키는 즉시 거절한다(`strict_parse_no_default`).
- 중복 `bay.id`, 빈 `modules`, 서로 다른 단(또는 같은 단 안)에 동일 `module_addr` 중복 핀은 각각 `Duplicate_bay_id`, `Empty_bay_modules`, `Duplicate_module_pin` 으로 거절한다.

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
| **후속 통합 (`#57829` 착지 후)** | `lib/patchbay/` · `lib/graphql_patchbay.ml` (`Query.patchbay.bays`) · 대시보드 N-Bay 가로 레일 + `+ 모듈 꽂기` 서랍 연결 | 기존 3열/2선반 고정 배치 대체(`legacy_residue` 준수) |
