---
status: reference
---

# Keeper Agent System

| 항목 | 값 |
|------|-----|
| Status | Draft |
| Team | Keeper |
| Maps to | `lib/keeper/` |
| Dependencies | 13-agent-core |
| Modules | `lib/keeper/` source tree is the inventory SSOT |
| LOC | Derived from the source tree, not duplicated here |
| MCP Tools | `masc_keeper_*` (`config/tools/`) |
| External Deps | `Agent_core` (agent core), `Llm_provider`, `Workspace`, `Runtime_inference` |

---

## 1. Purpose

Keeper는 MASC의 자율 에이전트 하네스(harness)다. agent core `Agent.run` 위에서 동작하며, 장기 실행 루프, 컨텍스트 관리, 메모리 계층을 담당한다. Task verification verdict는 Keeper lifecycle 밖의 application-owned system LLM agent 또는 authenticated HITL authority가 typed completion-authority 경계에서 결정한다. Keeper는 evidence를 제출할 수 있지만 verifier가 되지 않는다.

Keeper 하나는 다음을 소유한다:
- **identity**: `keeper_meta` 레코드 (이름, keeper, instructions, typed goal/task links)
- **context**: `working_context` (`Agent_core.Checkpoint.t` 래퍼 — 세션 대화, 메시지, 체크포인트 상태를 보관)
- **memory**: Memory OS fact store
- **lifecycle**: heartbeat fiber + supervisor + checkpoint store

Keeper는 외부 세계를 관찰(`world_observation`)하고, 프롬프트를 구성하고, agent core `Agent.run`에 위임하고, 결과로부터 메트릭을 갱신하는 루프를 반복한다.

---

## 2. Architecture

```mermaid
graph LR
  subgraph Types
    KT[keeper_types] --> KC[keeper_config]
  end
  subgraph Context
    KCC[context_core] --> KCR[context_runtime] --> KCS[checkpoint_store]
  end
  subgraph Memory
    KMO[memory_os_current] --> KMD[keeper_memory_digest] --> KMR[keeper_memory_os_recall]
    KMO --> KMS[keeper_memory_search]
    KML[keeper_memory_recall] --> KMS
    KWM[workspace_memory_ledger] --> KTS[keeper_turn_shared_inputs]
  end
  subgraph Turn
    KUT[unified_turn] --> KAR[agent_run] --> KTO[keeper_tools_agent_core]
    KAR --> KHO[keeper_hooks_agent_core]
  end
  subgraph Completion Authority
    CA[system LLM agent] --> CV[typed verdict]
    HO[authenticated HITL] --> CV
  end
  subgraph Supervision
    KRS[supervisor] --> KKA[keepalive]
  end
  KUT --> KWO[world_observation]
  KAR -.-> agent core["agent core Agent.run()"]
```

### 2.1 모듈 분류

| 범주 | 대표 파일 |
|------|----------|
| Types | `lib/keeper_types/keeper_types.ml`, `keeper_types_profile.ml`, `keeper_types_support.ml` |
| Config | `keeper_config.ml`, `lib/keeper_toml/keeper_toml_loader.ml` |
| Context | `keeper_context_core.ml`, `keeper_context_runtime.ml`, `keeper_checkpoint_store.ml` |
| Memory | `keeper_memory*.ml` (Memory OS current, librarian, recall) |
| Prompt | `keeper_prompt.ml`, `keeper_unified_prompt.ml`, `keeper_run_context.ml` |
| Turn Execution | `keeper_agent_run.ml`, `keeper_unified_turn.ml`, `keeper_tools_agent_core.ml`, `keeper_hooks_agent_core.ml` |
| Supervision | `keeper_supervisor.ml`, `keeper_keepalive.ml`, `keeper_world_observation.ml` |
| MCP Surface | `keeper_turn.ml`, `keeper_schema.ml` |
| Alerting / Metrics | `keeper_alerting*.ml`, `keeper_status_runtime*.ml`, `keeper_status_detail.ml` |

---

## 3. Types

### 3.1 keeper_meta

Keeper의 전체 상태를 담는 레코드. `lib/keeper/keeper_meta_contract.ml`에 정의된다.

주요 필드 군:

- **Identity**: `id`, `name`, `keeper_id`, and `runtime.trace_id`, which is set once when the Keeper is created
- **Goal/Task links**: `current_task_id`, typed goal/task transitions
- **Capability boundary**: the flat Tool catalog plus the sandbox path
  boundary; external effects pass through the Gate.
- **Direct address**: `mention_targets`
- **Targetless Board discovery**: `board_interests`; empty disables semantic
  candidate admission without disabling exact addresses, broadcast, or
  structurally matched thread delivery. The judge sees only the current typed
  signal and `{name, board_interests}`, not thread history or Keeper
  instructions.
- **Activation**: `activation_mode` (`manual` | `on_demand` | `autonomous`)
- **Metrics**: `total_turns`, `total_tokens`, `total_cost_usd`, `last_turn_ts` 등

직렬화: `meta_to_json` / `meta_of_json`로 JSON 왕복. `meta_of_json`은 역직렬화 시점에 이름과 trace_id를 검증한다. `.masc/keepers/<name>.json`에 현재 schema 밖의 필드가 있으면 조용히 무시하지 않고 역직렬화를 거부한다(`Keeper_meta_json_current_schema.validate_current_object`).

### 3.2 working_context
 
**소스**: `lib/keeper_types/keeper_types.ml`
 
```ocaml
type working_context = {
  checkpoint : Agent_core.Checkpoint.t;
}
```
 
Keeper의 실행 중 컨텍스트는 `Agent_core.Checkpoint.t`로 native화되어 관리된다.
 
### 3.3 session_context / checkpoint history
 
**소스**: `lib/keeper_types/keeper_types.ml`, `lib/keeper/keeper_checkpoint_store.ml`
 
```ocaml
type session_context = {
  session_id : string;
  session_dir : string;
}
```
 
세션 디렉토리 내에 `Agent_core.Checkpoint.t` 스냅샷이 유지된다. 몇 개까지 남길지는 `runtime.toml` 의 `maintenance.checkpoint_history_retained`(기본 3, 범위 0~12)가 정하고, 초과분은 `prune_agent_core_history`가 저장할 때마다 지운다.

### 3.4 Workspace Boundary

JSON/MCP 경계에는 `mention_targets` 같은 workspace collaboration 값이 오간다.

### 3.5 fiber_health

```ocaml
type fiber_health =
  | Fiber_alive     (* fiber 실행 중, promise 미해소 *)
  | Fiber_zombie    (* registry 존재하나 fiber 종료 *)
  | Fiber_unknown   (* supervised registry에 없음 *)
```

Supervisor가 keeper fiber의 건강 상태를 추적하는 데 사용.

---

## 4. State Machines

### 4.1 Unified Turn Lifecycle

```mermaid
stateDiagram-v2
  [*] --> Observe
  Observe --> BuildPrompt : world_observation 수집
  BuildPrompt --> AgentRun : unified prompt + tools + hooks
  AgentRun --> ToolExecution : Agent.run 내부 tool loop
  ToolExecution --> AgentRun : tool 결과 반환
  AgentRun --> UpdateMetrics : Agent.run 완료
  UpdateMetrics --> PostTurnLifecycle : 메트릭 갱신
  PostTurnLifecycle --> Checkpoint : checkpoint 보존
  Checkpoint --> MemoryWrite : librarian extraction (Memory OS)
  MemoryWrite --> [*]
```

단계 설명:

1. **Observe**: `keeper_world_observation.observe`로 workspace 상태, 멘션, board 이벤트, idle 시간, 경제 압력 등을 수집
2. **BuildPrompt**: `Keeper_run_context.prepare_run_context`와 `keeper_unified_prompt.build_prompt`가 keeper identity (`config/prompts/keeper.md` + `<base-path>/.masc/config/keepers/<name>.toml` `keeper.instructions`), world observation, dynamic context layers를 조립
3. **AgentRun**: `keeper_agent_run.run_turn`이 agent core `Agent.run`에 위임. tools + hooks를 전달하며 memory object는 전달하지 않는다
4. **ToolExecution**: Agent가 tool을 호출하면 `keeper_tools_agent_core`가 `keeper_tool_dispatch_runtime.execute_keeper_tool_call_for_capability_surface_with_outcome`로 디스패치
5. **UpdateMetrics**: `keeper_unified_metrics_result.update_metrics_from_result`가 turn count, token 사용량, cost 등을 keeper_meta에 반영하고 `observation.idle_seconds`를 `masc_keeper_idle_seconds{keeper_name}` OTel metric-store gauge로 노출
6. **PostTurnLifecycle / Checkpoint**: `keeper_post_turn.apply_post_turn_lifecycle`이 checkpoint를 보존하고 그 결과를 keeper meta와 대시보드 표면에 반영한다. keeper 자율성은 heartbeat/turn lane이 계속 쥔다
7. **MemoryWrite**: `keeper_turn_log_recorder`가 turn log에 턴을 닫는 줄을 쓰면 그 Keeper의 Memory writer에 알린다(`Librarian_writers.turn_closed`). writer가 turn log를 읽고 Librarian에게 묻는다

### 4.1.1 Post-turn Persistence

turn 끝에서 쓰는 것은 typed checkpoint metadata 하나다. `keeper_post_turn.ml`이
keeper meta에 쓰며, 계약은 keeper post-turn contract가 정한다.

### 4.2 Keeper Supervisor Lifecycle

```mermaid
stateDiagram-v2
  [*] --> Init : supervise_keepalive 호출
  Init --> Alive : fiber 시작 + Promise 등록
  Alive --> Alive : heartbeat loop 반복
  Alive --> Crashed : fiber 종료 (Promise 해소)
  Crashed --> Restarting : 다음 lane-local supervisor sweep
  Restarting --> Alive : sweep_and_recover
```

- `supervise_keepalive`: keeper heartbeat loop을 supervised fiber로 실행
- `sweep_and_recover`: crash가 관측된 정확한 Keeper lane만 재시작
- 재시작에는 fleet-wide 정지나 exponential backoff admission을 두지 않는다.
- 최근 5건의 crash log 유지

### 4.3 Turn Action Authority

모든 턴은 `keeper_world_observation`이 수집한 typed observation과 큐에 적재된 자극을 바탕으로 configured LLM이 `keeper_unified_turn`에서 직접 다음 행동을 결정한다.

---

## 5. Protocol / Data Flow

### 5.1 keeper_msg (메시지 턴)

1. `handle_keeper_msg` -> `run_turn` 호출
2. `load_context_from_checkpoint`로 세션/컨텍스트 복원
3. `build_keeper_system_prompt` + `build_turn_prompt` callback으로 프롬프트 구성
4. `make_tools` (keeper tool bridge) + `make_hooks` (passive timing/usage/tool-result observation) 생성
5. `Keeper_turn_driver.run_named` -> agent core `Agent.run` loop. agent core Guardrails는 permissive이며 실제 외부 효과 adapter가 실행 직전에 Keeper Gate를 호출
6. `persist_message` (assistant 응답 영속화)
7. 결과 반환: `run_result { response_text, model_used, turn_count, tool_calls, usage, stop_reason, ... }` (`lib/keeper/keeper_agent_result.ml`)

### 5.2 Unified Keeper Turn (heartbeat 경로)

1. `keeper_keepalive` heartbeat tick
2. `world_observation.observe` -> 세계 상태 수집
3. `unified_turn.run_keeper_cycle` -> `build_prompt` + `run_turn`
4. `update_metrics_from_result` -> keeper_meta 갱신
5. `Keeper_unified_turn_success.persist_terminal_turn_meta` -> Keeper Owner를 거쳐 메타데이터 영속화

### 5.3 agent core 통합 구성

`run_turn`은 agent core에 `runtime_id`, model-visible `tools`, passive observation
`hooks`, `initial_messages`를 전달한다. agent core
Guardrails는 permissive이고 hooks는 timing, usage, trajectory, tool outcome을
기록할 뿐 실행 권한을 만들지 않는다. 외부 효과는 MASC adapter가 실제
effect sink 직전에 opaque operation + normalized input으로 Keeper Gate를
호출한다. MASC-owned memory object는 agent core에 투영하지 않는다.

---

## 6. Memory Subsystem

### 6.1 계층 구조

| 경로 | 읽는 것 |
|---|---|
| `keeper_memory_os_recall.ml` | Keeper의 현재 일반 기억 요약과 파일 기억의 상태 |
| `keeper_tool_memory_runtime.ml` | `keeper_memory_search`가 요청한 범위의 기억과 대화 기록 |
| `keeper_memory_recall.ml` | 기록 파일의 뒷부분 |
| `keeper_turn_shared_inputs.ml` | 현재 Keeper가 읽을 수 있는 공유 기억의 현황 |
| `keeper_workspace_memory_read.ml` | 요청한 검색 결과, 원문, 충돌 관계, 요약 또는 색인 |

### 6.2 Memory Recall

전체 MASC 도구를 사용하는 Keeper는 `[memory_os] recall`이 켜져 있으면
첫 요청을 만들 때 일반 기억을 자동으로 받는다. 직접 검색하거나 검색 도구를
불러올 수 있는 경우 최근에 관측한 기억부터 요약을 채운다. 파일에 연결된
내용은 검색 시점에 검증한다. 아티팩트만 읽을 수 있는 경우에는 검증 후
페이지 단위로 읽을 참조를 준다. 공유 기억은 직접 대화와 자율 턴 모두에서
읽을 수 있는 범위와 조회 방법을 안내한다.

공식 클라이언트가 같은 세션을 이어갈 때는 이미 보낸 행을 생략할 수 있다.
프롬프트 조립 기록과 모델에 보낸 입력의 차이는
[Memory Systems](12-memory-systems.md#recall-contract)에 정리했다.

### 6.3 MASC-Owned Memory

`run_turn`은 agent core memory object를 만들거나 memory hook을 설치하지 않는다. 기억 기록은 명시적 `keeper_memory_write` 도구와 librarian 추출 경로에서만 수행하고, ordinary-current 사실 철회는 정확한 `memory_id`와 이유를 받는 `keeper_memory_retract` 도구가 담당한다.

---

## 7. Evaluation and Verification

### 7.1 Task verification and product judgments

Task completion evidence is assembled by
`lib/workspace/workspace_task_verification.ml` and persisted through the
typed verification-request protocol. Evidence strings are observations; local
substring classifiers do not decide completion.

Task verification is not Keeper work. After a producer Keeper submits the
typed evidence snapshot, the application-owned system LLM agent receives the
persisted request and evidence and may emit the typed verdict. An authenticated
HITL operator is the separate authority path. Neither authority enters Keeper
registration, claims a Keeper lane, or becomes a Keeper; a rejection wakes only
the producer Keeper.

Model judgment belongs to the product operation that consumes it. Patchbay panel
deliberation (`fusion`), Keeper failure judgment, board attention, and Task
completion review each own their prompt, structured schema, and result type. There is no generic
Pass/Warn/Fail action-verifier gate shared across these domains. Cost, token,
turn, and latency values remain observations.

### 7.2 Eval Harness (`lib/eval_harness.ml`)

코딩 평가의 실행 기록 타입과 pass@k 요약(`summarize_runs`), 글 보고서(`report_to_string`)를 정의한다. 점수(`weighted_score`)와 `passed` 는 호출자가 만든 run 에 담겨 오고, `summarize_runs` 는 그 평균과 pass@k 를 낸다. 호출자는 `test/coding_eval_report.ml` 하나다.

### 7.3 Trajectory (`lib/trajectory/trajectory.ml`)

Tool call을 `.masc/trajectories/{name}/{trace_id}.jsonl`에 JSONL 기록. 대화의 도구 호출 표시와 Keeper별 도구 통계가 읽는다.

---

## 8. Hooks (agent core Integration)

**소스**: `lib/keeper/keeper_hooks_agent_core.ml`

agent core Agent.run의 hook lifecycle에 keeper 동작을 주입:

### 8.1 pre_tool_use

| 검사 | 동작 |
|------|------|
| Tool timing | 호출 시작 시각을 기록하고 항상 `Continue`한다. |
| Tool observation | 호출, 결과, latency, cost를 trajectory/ledger/dashboard에 기록한다. |
| External effect | hook에서 명령 의미를 분류하지 않는다. normalized Gate 경계가 판정한다. |

`pre_tool_use` hook은 tool 이름과 input 의미를 검사하거나
`Block`/`ElicitToolApproval`을 반환하지 않는다.

### 8.2 Tool surface projection

`Keeper_tool_descriptor.model_visible_descriptors`가 선언한 모델 이름과 schema는
매 turn 실제 agent core `Tool.t`로 materialize된다. 기본 카탈로그 외에도 다음 도구
계층이 함께 투영된다:

- **Deferred tool loading (`keeper_tool_search`)**: 지연 로드 대상 도구를 검색해
  현재 턴/세션의 모델 가시 도구 표면에 추가.
- **Group check tools (`keeper_check_start`, `keeper_check_status`,
  `keeper_check_cancel`)**: 그룹 구성원이 그룹이 정한 검사를 그 검사의 검사 상자에서
  돌리고, 시작한 Keeper 가 실행을 읽거나 끊는다. 같은 Task·정의·경로의 실행은 한 번에
  하나만 돈다. 마지막 통과 뒤에 실패로 적힌 지난 실행보다 실패 단계가 줄지 않으면 그
  실행은 멈춤으로 적힌다. 판정을 냈거나, 판정이 아닌 글로 끝났거나, 시간 한도를 넘긴 실행은
  그룹과 그 Keeper의 Patchbay 잭 하나에서 신호가 발생한다
  (`out.check_passed`·`check_failed`·`check_stopped`·`check_invalid`). 취소한 실행, 검사
  상자가 실패한 실행, 서버 재시작으로 끊긴 실행은 잭에서 출력이 발생하지 않는다.
  끝난 실행은 Task 제출에 `check:<run-id>` 증거로 낸다.

Keeper, runtime, provider, credential 상태는 기본 카탈로그를 임의로 줄이지 않으며
per-turn ranking, Top-K, allow/deny list, affinity, discovery overlay를 적용하지
않는다.

비노출은 동일 capability를 이미 가리키는 exact transport alias와 유효한 canonical
schema가 없는 descriptor에만 허용된다. transport alias는 자신을 대신해 노출되는
정확한 model name을 descriptor evidence에 기록한다.

이 경계가 하는 일은 descriptor/registered handler의 존재와 schema join을 exact
검증하는 것뿐이다. 외부 효과는 tool을 숨겨 예방하지 않고 호출 시 normalized
Gate가 Always Allowed, LLM Auto Judge, 비차단 HITL 중 하나로 결정한다. 외부
dependency가 unavailable이면 해당 handler가 명시적 typed failure를 반환한다.

#### 8.3 HITL 판정 맥락에서 thinking 을 뺀다

Auto Judge 와 HITL 이 읽는 맥락 묶음(`Hitl_summary_request.capture_context_bundle`)
에서 Keeper 의 `thinking` 블록을 제거한다. `text`·`tool_use`·`tool_result` 는
그대로 남는다 — 판정자는 Keeper 가 **무엇을 했는지**를 보고, 그렇게 하기로
스스로를 설득한 과정은 보지 않는다.

두 가지 이유가 있다.

크기: 2026-08-27 라이브 큐 실측에서 `thinking` 이 메시지 블록의 51%(rondo 기준
85.6 kB 중 23.2 kB)였고, 정작 판정 대상인 호출은 2.5 kB였다. 승인마다 자기
사본을 들고 있어 같은 Keeper 의 5건이 같은 이력을 5번 보냈다.

독립성: `thinking` 은 Keeper 가 하려는 일을 스스로에게 변호하는 자리다. 같은
샘플에 `"I MUST STOP this immediately"` 같은 자기 지시가 그대로 들어 있었고, 그걸
읽은 판정자는 요청이 아니라 Keeper 의 자기 서사를 저울에 올리게 된다.

durable 항목은 턴이 실어온 것을 그대로 보존하고 프롬프트만 좁힌다. 제거 개수는
`thinking_blocks_omitted` 로 묶음에 함께 실어, 판정자가 얇은 맥락을 보고 "잘라낸
것"과 "원래 사고가 없던 턴"을 구분할 수 있게 한다.

**반대 방향의 증거도 있다.** 같은 날 판정 80건 중 거부 6건의 근거를 읽으면,
판정자가 Keeper 의 자기 진술을 인용해 거부한다 — "the agent's own memory notes
... explicitly state 'Do NOT retry task-366'". Keeper 가 스스로 세운 제약이
`thinking` 안에 있고, 그것이 거부의 근거가 된다. 전부 빼면 그 근거도 사라진다.

그래서 개수를 `runtime.toml` 의 `approval.judge_thinking_blocks` 로 조절한다. 기본값 `0` 은 전부 제거이며,
올리면 **가장 최근** 블록부터 남는다 — 자기 제약은 방금 쓴 것이고, 용량의
대부분은 이미 지나간 사고다. 두 설정을 같은 durable 큐에 대고 비교할 수 있으므로,
어느 값이 맞는지는 측정으로 정한다.

`approval.judge_reads_instructions_and_results` 의 기본값은 `false` 다.
켰을 때만 도구 결과와 Skill 읽기, 도구 찾기, 연결한 서비스 호출의 입력도 심판에게 보낸다.
첨부파일을 읽을지 물을 때는 읽기 도구를 준비한 뒤 끝난 호출도 보낸다.
자동 판정에는 Keeper 와 그룹의 지시문, 효과를 모르는 도구의 설명도 보낸다.
심판 모델의 제공자는 Keeper 의 제공자와 다를 수 있다.
켜기 전부터 승인을 기다리던 호출은 도구 결과 없이 묻고, 심판에게 결과가 없다고 알린다.
승인을 기다리던 도중에 끄면 판정과 실행 기록에는 기존 범위의 입력만 남는다
([남의 글 RFC](../rfc/RFC-a-turn-that-read-others-text-asks-before-acting-outward.md) §3.7.1).

#### 8.4 Auto Judge 는 Keeper 별로 bounded parallel 이다

durable approval queue의 owner는 `(base_path, keeper_name)`이다. Auto Judge는
owner 하나당 기본 4개의 worker를 durable sequence 순서로 동시에 시작한다. 한
Keeper의 `ls`나 `gh auth status` 판정이 끝날 때까지 같은 Keeper의 서로 독립적인
다음 판정을 직렬로 기다리게 하지 않는다. 다른 Keeper는 별도 owner이므로 서로의
slot을 점유하지 않는다.

한도는 `runtime.toml` 의 `approval.judge_max_concurrent`(범위 1..16)로
조절한다. 이 값은
owner별 fan-out 한도이고, runtime/provider의 전역 concurrency 제한은 그대로 최종
backpressure다. 이미 provider 응답이 끝났지만 durable completion이 확정되지 않은
exact-output 행은 예외다. 이 persistence finalization barrier 뒤의 작업은 서버를 켤
때 시작하지 않는다. barrier 앞에 시작할 승인이 없으면 barrier의 판정만 fsync-confirm해
적용한다. 뒤 작업은 그 owner의 다음 drain이 시작한다. 새 승인 요청과 다른 판정의 정상
완료가 drain을 부른다.

worker가 계정 자리를 기다리는 동안 사람이 그 승인에 답하면 worker는 바로 끝난다. 그
Keeper의 다음 승인이 빈 worker 자리를 받는다.

판정 worker는 서버 switch에서 띄운 fiber다. worker의 실패는 그 승인에서 끝나고 서버
switch로 올라가지 않는다. 취소나 메모리 부족처럼 예약된 예외만 올라간다. fsync가
확정되지 않은 판정의 승인은 `persistence_uncertain`으로 남아 사람이 정할 수 있고,
그 worker는 drain을 부르지 않는다.

승인 저장소가 쓰기를 거절하면 저장소가 닫힌다. 서버를 다시 켤 때까지 모든 Keeper의
새 승인 요청과 사람의 결정이 거절된다.

## 9. Configuration

### 9.1 핵심 파라미터

설정은 `runtime.toml` 의 키다. 전체 목록과, 환경변수도 함께 읽는 줄은 `lib/config/keeper_runtime_setting_registry.ml` 에 있다. 지금 값과 그 출처는 `masc_config` 도구가 답한다.


**Unified Turn**: runtime/provider capabilities determine temperature and output
token intent. MASC observes turn/token/cost usage but does not impose a
Keeper work budget.

**Context capacity**: handoff decisions are typed capacity signals. They do not classify model text or infer goals; semantic decisions remain at the model boundary.

### 9.2 TOML Configuration & Sandbox Profiles

`<basepath>/.masc/config/keepers/*.toml`로 keeper를 선언적으로 정의. 파일명이 keeper 이름. 지원 타입: string, int, float, bool, string array. 테이블은 dotted key로 평탄화.

- **Sandbox profile (`sandbox_profile`)**: `docker`, `microvm`, `remote_ssh` 세 가지만 허용한다. `docker`와 `microvm` 프로필은 비어 있지 않은 `sandbox_image` 선언을 필수로 요구하며, microVM DNS 설정은 `[sandbox] microvm_dns` 키로 지정한다.

### 9.3 Keeper Runtime Spec

Canonical file model:

```text
<basepath>/.masc/config/keepers/{name}.toml
<basepath>/.masc/keepers/{name}.json
<basepath>/.masc/keepers/{name}/...
```

- `keeper.instructions`: complete Keeper prompt
- `keepers/{name}.toml`: deployment declaration for this basepath
- `.masc/keepers/{name}.json`: durable runtime state
- `.masc/keepers/{name}/...`: metrics, decisions, trajectories, checkpoints, and other high-cardinality runtime artifacts

keeper는 durable always-on으로 취급되며, `keeper_up`은 inline args, TOML, Keeper prompt를 합쳐 초기 `keeper_meta`를 생성한다. runtime 중지는 keeper meta의 `paused`와 `latched_reason`(`Operator_paused`)으로 표현한다.

---

## 10. Proactive Behavior

Keeper는 idle 상태에서 주기적으로 자발적 행동을 생성한다.

---

## 11. Invariants

### INV-KEEPER-001: keeper_meta.name 유효성

이름 규칙은 `Keeper_id.Keeper_name.of_string` 하나다. 이름은 소문자·숫자·`.`·`_`·`-`로 쓴다. Task와 Board가 받는 id여야 하므로 64바이트를 넘거나 `.`으로 시작하면 거절한다. `docker`·`base`처럼 Keeper 폴더 옆에 있는 다른 폴더의 이름과 다른 Keeper의 파일로 읽히는 이름도 거절한다. 거절된 이름이면 `meta_of_json`이 `Error`를 반환한다.

### INV-KEEPER-002: trace_id 유일성

`generate_trace_id`는 `trace-{ms_timestamp}-{5hex}` 형식으로 생성된다. 뒤 5자리는 프로세스 안에서 하나씩 늘어나는 atomic counter 값이라 같은 밀리초에 만든 ID도 서로 다르다.

### INV-KEEPER-003: checkpoint history 보존

남기는 개수는 `runtime.toml` 의 `maintenance.checkpoint_history_retained`가 정한다. 저장할 때마다 `prune_agent_core_history`가 그 값을 다시 읽어 초과분을 삭제하므로, 설정을 줄이면 다음 저장에서 바로 줄어든다.

### INV-KEEPER-006: proactive judgment boundary

proactive 행동의 의미와 품질은 configured LLM이 판단한다. 문장 종결어미, 단어 목록, 유사도, 재시도 횟수 같은 로컬 휴리스틱은 최종 판정이나 의미 있는 fallback을 만들 수 없다. 빈 출력과 모델 실패는 관측 가능한 오류로 남으며 Keeper의 다른 활동을 중단시키지 않는다.

### INV-KEEPER-007: cost observation

cost, token, turn은 집계와 관측 대상이다. MASC의 임의 임계값이 Keeper 행동을 차단하거나 pause/stop으로 전이시키지 않는다.

Provider가 보고한 token/cache/cost 값은 원값 그대로 ledger, runtime aggregate,
최근 inference entry에 남긴다. `0`과 큰 값은 정상적인 관측이며 로컬 상한으로
누락시키지 않는다. 음수 counter는 원값과 `negative_*` anomaly를 함께 노출한다.
`usage_trust`는 provenance일 뿐 수치를 `0`/`null`로 바꾸거나 cost/token 집계를
건너뛰는 권한이 없다. Provider가 usage 자체를 보내지 않은 경우만 명시적
`usage_missing`/`null`로 표현한다.

### INV-KEEPER-008: non-hierarchical effect Gate

외부 효과는 exact Always Allowed, configured LLM Auto Judge, non-blocking HITL 중 하나로 판정하며, 한 요청의 대기는 다른 Keeper나 작업을 차단하지 않는다.

Gate 입력은 제품·도구·명령·위험 등급을 해석하지 않는 opaque operation과 완전히 정규화된 입력이다. 판정은 exact rule/profile, configured LLM, durable HITL 응답, exact one-shot grant만으로 이루어지고, HITL 완료는 해당 Keeper lane만 깨운다. Executor가 Gate 판정을 뒤집거나 추가로 거부할 수 있는 근거는 typed input, capability identity, path jail, sandbox confinement처럼 실행 시점에 직접 증명되는 불변식뿐이다.

한 번 admit한 User 입력 뒤 `ToolCompleted`가 관측된 같은 턴을 다시 실행하려면, 최신 ToolResult checkpoint를 보존하면서 User 입력을 다시 append하지 않는 typed continuation이 있어야 한다. continuation이 없는 runtime 후보 교체는 현재 턴의 명시적 실패로 끝내고 Keeper lane과 다음 cycle은 계속 사용할 수 있게 한다. 이 조건은 tool 이름, read/write 분류, 명령 의미로 추론하지 않는다.

Filesystem capability는 같은 부모에 동등한 쓰기 권한을 이미 가진 독립 same-UID hostile writer와의 MAC 격리를 제공한다고 주장하지 않는다. 그런 격리가 필요하면 Gate 분류를 추가하지 않고 UID, mount namespace, 또는 exclusive writer 경계에서 제공한다.

### INV-KEEPER-009: fiber_health 정합성

`Keeper_registry.fiber_health_of`는 registry entry의 phase와 Promise 해소 여부로 fiber 건강을 계산한다. Crashed·Restarting phase는 `Fiber_zombie`이고 supervisor sweep이 그 lane을 다시 시작한다. registry에 없으면 `Fiber_unknown`이다.

### INV-KEEPER-010: UTF-8 안전성

`String_util.utf8_prefix`가 max_bytes에서 UTF-8 코드포인트 경계를 지키며 절단한다. `utf8_repair_string`이 잘못된 바이트를 U+FFFD로 치환한다. Checkpoint 직렬화 시 `sanitize_text_utf8`이 적용된다.

### INV-KEEPER-012: structural execution invariants

실행 경계는 typed argv/input, path jail, sandbox confinement와 같이 객관적으로 검증 가능한 불변식만 강제한다. 명령 문자열이나 도구 이름을 destructive pattern으로 분류하지 않으며, 주관적 실행 판정은 Gate의 LLM 또는 HITL 경계가 담당한다.

---

## 12. Known Issues / Technical Debt

### 12.1 Memory Boundary

경계 이슈는 keeper context/checkpoint nativeization과 raw marker leakage이며, memory storage 자체는 Memory OS fact store가 소유한다.

---

## 13. References

| 문서 | 경로 |
|------|------|
| Keeper Meta Contract | `lib/keeper/keeper_meta_contract.ml` |
| Keeper Types | `lib/keeper_types/keeper_types.ml` |
| Context Core | `lib/keeper/keeper_context_core.ml` |
| Execution Context | `lib/keeper/keeper_context_runtime.ml` |
| Agent Run | `lib/keeper/keeper_agent_run.ml` |
| Unified Turn | `lib/keeper/keeper_unified_turn.ml` |
| Task verification evidence | `lib/workspace/workspace_task_verification.ml` |
| Agent Core hook observations | `lib/keeper/keeper_hooks_agent_core.ml` |
| Eval Harness | `lib/eval_harness.ml` |
| Trajectory | `lib/trajectory/trajectory.ml` |
| Supervisor | `lib/keeper/keeper_supervisor.ml` |
| Config | `lib/keeper/keeper_config.ml` |
