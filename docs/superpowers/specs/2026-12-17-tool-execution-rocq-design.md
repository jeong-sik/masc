# Tool Calling 실행 결정의 Rocq 정제와 실제 실행 개선

- 날짜: 2026-12-17
- 상태: 설계 검토용
- 대상 worktree: `.worktrees/rocq-tool-execution`
- 기준 HEAD: `54c88c07b29` (작성 시 `origin/main`보다 11 commits behind)

## 1. 의도와 배경

MASC의 Tool Calling은 이미 typed descriptor, pre-execution approval, resource-scoped DAG, durable invocation, exact replay, owned-job journal을 갖추고 있다. 부족한 것은 별도의 실행 프레임워크가 아니라 **실제 제품이 사용하는 순수 결정기를 Rocq으로 증명하고 추출된 OCaml을 그 자리에 연결하는 것**이다.

이번 작업은 다음 네 가지를 하나의 짧은 Native Stack으로 개선한다.

1. 실행하지 않을 응답의 ToolUse가 canonical transcript에 남는 경로를 닫는다.
2. 병렬 계획기를 Rocq에서 추출한 결정기로 대체하고, 자원 소유자가 선언한 동시 실행 한계를 적용한다.
3. owned-job의 결과 readiness와 재시작 금지 판정을 추출된 상태 결정기로 대체한다.
4. owned-job descriptor가 closed action에서 async kind를 얻게 하고, receipt-wait 증명과 실제 cross-suite 정리로 연결한다.

별도 모형만 추가하고 제품 코드가 계속 손으로 작성한 다른 결정기를 쓰는 방식은 실패로 간주한다.

## 2. 코드로 확인한 현재 상태

### 2.1 실제 결함

`packages/agent_core/lib/pipeline/pipeline.ml:382-420`은 raw trace 뒤 이름 admission과 replay 보존을 수행하지만 stop reason은 확인하지 않는다. 실행 분기는 `StopToolUse`만 수행하므로, 다른 stop reason의 readable ToolUse는 실행되지 않은 채 history/checkpoint에 남고 다음 provider 요청에 `tool_calls`로 다시 직렬화될 수 있다.

비동기 OpenAI parser는 `finish_reason="length"`에서 readable ToolUse를 유지한다. 스트리밍은 MaxTokens의 Tool block을 미리 버리지만, 공통 `stage_collect` 경계에서는 두 입력 모두 같은 규칙이 필요하다. 문제는 MaxTokens만이 아니라 `Refusal`, `ContentFilter`, `RepetitionTruncation`, `ContextWindowExceeded`, `Unknown` 등 실제 실행으로 이어지지 않는 모든 사유에 적용한다.

이것은 정적 경로에서 확인한 결함이다. 구현 전에는 아직 end-to-end 실패 재현을 완료한 것으로 기록하지 않는다. 첫 테스트가 그 재현을 담당한다.

다만 `test_pipeline.ml:test_terminal_stop_reason_owns_tool_content`는 현재 terminal ToolUse 보존을 명시적으로 기대한다. 따라서 이번 작업은 기존에 우연히 깨진 동작을 복원하는 것이 아니라, 결과 없는 `tool_calls`를 replay하지 않는 새 canonical transcript 계약으로의 의도적 migration이다. 해당 테스트의 기대값·이름·주석과 provider response/checkpoint/replay fixture를 같은 변경에서 갱신하며, 기존 검사가 요구하는 raw response identity와 no-effect/recovery 보장은 유지한다.

### 2.2 병렬 실행 한계 부재

`packages/agent_core/lib/agent/agent_tools.ml:1537-1650`의 scoped DAG와 plain concurrent batch는 모두 `Eio.Fiber.List.map`을 사용한다. 설치된 Eio interface와 구현은 `?max_fibers:int`를 지원하며, 입력 순서대로 fiber를 할당한다. 현재는 이 인자를 쓰지 않으므로 호출 수가 곧 최대 fiber 수다.

`provider.max_concurrent_requests`는 LLM 요청용이므로 Tool 실행 한계로 재사용하지 않는다. 전역 상수도 도입하지 않는다.

### 2.3 증명되지 않은 결정

- `Agent_tool_batch_plan`은 terminal-mix admission, batch 분할, resource conflict predecessor, `batch_offset`/`batch_size`를 직접 OCaml로 계산한다.
- `Keeper_owned_job_store.result_ready`는 phase와 outputs 조합을 직접 판정한다.
- `Keeper_owned_job_runtime`의 기존 invocation 재시작 분기는 `Prepared && not cancel_requested`일 때만 launch하고 나머지는 reconcile한다.
- `Keeper_owned_job_store.phase_transition`은 허용 phase 전이와 backend handle 보존을 직접 검사한다.
- 기존 `tool_dispatch`와 `receipt_wait_state` suite는 위 세 결정을 다루지 않는다.

### 2.4 결함이 아니거나 이번에 바꾸지 않는 동작

- 최신 scoped DAG는 정적 wave 장벽이 아니다. successor는 실제 conflicting predecessor의 observer 완료까지 기다리고 disjoint node는 진행한다.
- `Resource_scoped.prepare`는 scope 발견과 directory capability 고정을 함께 수행하며, denied call도 prepare하는 기존 테스트와 문서가 있다. 이를 곧바로 권한 우회 취약점이라고 부르지 않는다.
- prepare를 `run_one` 안으로 단순 이동하면 scope를 모르는 채 effect가 시작되어 충돌 순서가 깨질 수 있다. 비획득 planner로의 전면 재작성은 이번 범위가 아니다.
- `deferred_tools` schema 지연 로딩, deferred observer/hook failure, owned-job deferred result는 서로 다른 축이다. 전면 rename 없이 기존 typed `deferred_kind`를 유지한다.
- `Status`는 backend reconciliation evidence를 저장할 수 있으므로 read-only가 아니다. `Read_result`만 Concurrent다.

## 3. 목표, 비목표, 반목표

### 목표

- `StopToolUse`가 아닌 응답은 ToolUse와 unreadable call을 executable admission inventory에 남기지 않는다.
- raw provider trace는 원형대로 보존하고, canonical response/history/checkpoint/replay만 좁힌다.
- 병렬 계획의 원래 입력 순서, terminal-mix 규칙, resource conflict 순서, acyclicity, durable schedule 좌표를 증명한다.
- Tool 생산자가 양수 동시 실행 한계를 선언할 수 있게 하고 실제 Eio 실행에 적용한다.
- owned-job의 결과 readiness, phase transition, launch-vs-reconcile 판정을 추출 코드로 대체한다.
- 모든 새 정리가 `Closed under the global context`이고, 추출 코드가 byte parity와 warning-free OCaml 컴파일을 통과한다.

### 비목표

- Eio scheduler, OS filesystem, Docker/backend, network, filesystem journal 구현 자체의 형식 검증.
- 범용 async framework나 새 job system 도입.
- `Resource_scoped` 준비 시점과 Keeper Gate 권한 모델의 전면 재설계.
- 기존 durable journal schema, invocation schedule wire format, provider raw trace 형식 변경.
- 모든 기존 Tool에 임의 한계를 강제 부여.
- CI watch/wait 또는 로컬 전체 Dune build.

### 반목표

- 증명 전용 모형만 있고 실행 코드가 추출 결정기를 호출하지 않는 상태.
- 잘린 호출을 실행하거나 누락된 ToolUse에 fake ToolResult를 만드는 상태.
- 한계를 활성 queue 크기로 삼아 `batch_size`/`batch_offset`을 재계산해 replay를 깨는 상태.
- 모든 병렬 실행이 bounded라고 과장하는 상태.
- generic `Tool_masc_keeper_dispatch` 전체를 async로 표시하거나 이름 문자열로 async를 추정하는 상태.

## 4. 공통 설계: 순수 결정은 Rocq, 효과와 증거는 OCaml

```text
provider response / tool descriptors / durable job record
                         |
                    OCaml adapters
                         |
             Rocq-extracted pure decisions
             |            |               |
      response admit   batch plan     job decision
             |            |               |
       retain indices  Eio fibers    journal CAS/backend
             |            |               |
       history/replay  observers      deferred result/wake
```

Rocq은 총함수인 판정과 그 불변식을 소유한다. OCaml은 다음을 책임진다.

- 실제 `Types.stop_reason`, `Tool_contract`, `Resource_scope`, `phase`, `outputs`와 추출 타입 사이의 total adapter.
- raw trace, admission evidence, schedule durable codec, replay witness.
- approval/hooks/observers, Eio fiber와 switch, cancellation, resource 해제.
- backend reconciliation, journal lock/CAS/append, artifact와 wake 전달.

경계 adapter가 다른 값을 만들면 증명이 제품을 보장하지 못하므로, adapter에는 유효한 생성자만 만드는 total mapping과 exhaustive OCaml test를 둔다.

## 5. 응답 실행 admission 수정

### 5.1 하나의 stop 판정

기존 `proofs/tool_dispatch`에 response stop class와 `tool_execution_admitted`를 추가한다. stop class는 `Types.stop_reason`의 모든 constructor를 total하게 대응시키며, `Unknown _`의 문자열 payload는 실행 판정에 필요 없으므로 하나의 unknown class로 투영한다.

증명:

- `tool_execution_admitted s = true <-> s = Stop_tool_use`.
- 다른 모든 stop class에서는 false.
- mapping 후 `StopToolUse`만 실행 가능하다는 exhaustive partition.

`Stop_reason_wire.tool_execution_admitted`는 추출된 `Tool_dispatch_laws` 함수에 위임한다. `llm_provider`는 기존 독립 `masc.tool_dispatch_laws`에만 의존을 추가하므로 순환 의존을 만들지 않는다.

### 5.2 기존 stage_collect 경계에 연결

`Agent_tools.admit_tool_use_names`는 `~stop_reason`을 필수 인자로 받는다.

- `StopToolUse`: 현재 이름/인자 admission을 그대로 수행한다.
- 그 외: readable ToolUse를 모두 제외하고 unreadable inventory도 비운다. non-Tool content는 원래 index와 함께 유지하며, 이름 거부나 synthetic refusal을 만들지 않는다.

`pipeline.stage_collect`는 response의 최종 stop reason을 넘긴다. 기존 흐름을 재사용한다.

1. `trace_assistant_blocks`가 원래 ToolUse를 raw trace에 기록한다.
2. stop-aware admission이 canonical content와 source map을 결정한다.
3. `Types.retain_response_content`가 `Response_replay`와 `Inline_content_replay`의 exact source indices를 remap한다.
4. 좁혀진 response만 provider snapshot, history, checkpoint, after_turn hook에 전달한다.

따라서 동기/스트리밍 parser 각각에 서로 다른 필터를 추가하지 않는다. 주입 transport의 `EndTurn + ToolUse`도 실제 driver가 실행하지 않으므로 canonical history에는 남기지 않는다. parser의 `EndTurn -> StopToolUse` reconcile은 기존처럼 실행 가능한 응답을 보존한다.

### 5.3 필수 회귀 시나리오

- 동기 OpenAI `finish_reason=length` + 완전한 JSON ToolUse가 현재 admission에서 제외되는지.
- 같은 ToolUse를 가진 streaming response와 동기 response가 같은 canonical content를 만드는지.
- 모든 non-executable stop class에서 ToolUse와 unreadable이 남지 않는지.
- `StopToolUse`와 parser가 승격한 `EndTurn`의 실행 가능 호출은 보존하는지.
- 후속 OpenAI request에 결과 없는 `tool_calls`가 직렬화되지 않는지.
- ToolUse 앞뒤 text/reasoning과 두 replay witness의 source index가 정확한지.
- raw trace에는 원래 ToolUse가 있고 durable provider response에는 없는지.

## 6. `tool_batch` suite와 실제 병렬 계획기

### 6.1 추출 대상

새 `proofs/tool_batch/ToolBatchLaws.v`는 현재 `Agent_tool_batch_plan`의 의미를 generic call type `A`와 resource type `R`로 모델링한다.

- `execution_mode = Concurrent | Serial`.
- terminal 여부는 payload가 필요 없는 `terminal : A -> bool`로 받는다.
- resource scopes는 `A -> option (list R)`로 받는다.
- conflict는 `R -> R -> bool`로 받는다.
- `scoped_node`, `scoped_group`, `execution_batch`, `t`를 추출한다.
- `create`, `scoped_group`, `execution_batches`, `effective_limit`을 추출한다.

`Agent_tool_batch_plan`은 public/private 소비자가 쓰는 기존 OCaml 타입과 함수 시그니처를 유지하는 얇은 adapter가 된다. `Tool_contract.Concurrent/Serial`과 `Terminal_after_success _`를 변환하고, resource conflict에는 `Tool_contract.Resource_scope.conflicts`를 그대로 전달한다. 실행부는 새 library의 추출 타입을 adapter가 다시 기존 타입으로 변환하거나, 타입 동등성을 안전하게 유지하는 최소 wrapper를 사용한다. `Obj.magic`은 사용하지 않는다.

### 6.2 증명할 불변식

- terminal이 없으면 계획이 admitted이고, 단독 terminal만 serial plan이며, 다른 terminal 조합은 rejected다.
- admitted plan의 value를 원래 순서로 모으면 입력과 같고, rejected plan도 원래 호출 순서를 잃지 않는다.
- 모든 predecessor는 현재 node보다 작은 `local_index`를 가진다. 따라서 edge cycle이 없다.
- 실제 conflict하는 앞 node는 뒤 node의 predecessor에 포함된다.
- `batch_offset`은 predecessor의 최대 offset + 1이고 root는 0이다.
- `batch_sizes`는 offset별 node 수다. 빈 scoped group에서는 빈 목록이며, synthetic zero-sized wave를 만들지 않는다. 이는 durable metadata이지 실행 한계가 아니다.
- `effective_limit`은 선언된 양수 한계의 최소값이고, 선언이 없으면 legacy unbounded다.

### 6.3 자원 소유자 선언 한계

`Tool.descriptor`에 optional `max_concurrency`를 추가한다. 기존 descriptor 생성 함수에는 optional 인자를 추가해 호출부를 깨지 않고, 0 이하를 거부한다. 기존 `ordinary_descriptor_scoped ~call_effect ~prepare` 호출 계약은 그대로 유지하고, 한계가 필요한 생산자는 `ordinary_descriptor_scoped_with_limit ?max_concurrency ~call_effect ~prepare ()`를 사용한다. `map_handler`와 `with_defaults`는 이 값을 보존한다. `Tool.max_concurrency`로 읽는다.

한 batch에 서로 다른 한계가 섞이면 가장 작은 선언값을 보수적으로 적용한다. 선언 없는 호출은 그 batch의 한계를 늘리지 않으며, 모든 호출이 미선언이면 기존 `Fiber.List.map` 호출을 유지한다. 미선언 호출도 선언된 최소값 아래로 함께 제한되는 것은 안전한 보수적 동작이다.

실제 실행은 `Eio.Fiber.List.map ?max_fibers`를 사용한다.

- plain concurrent batch: 선언된 최소 한계를 전달한다.
- scoped group: 같은 규칙을 `run_node`에 적용한다.
- predecessor는 항상 입력보다 앞에 있고 Eio가 입력 순서로 fiber를 할당하므로 뒤 node가 먼저 자리를 점유해 앞 node를 굶기는 cycle은 없다.
- 한계는 fiber와 실제 effect 시작 수를 보수적으로 제한하지만, 미리 만든 promise 수나 durable 계획 좌표를 바꾸지 않는다.
- root cohort와 이미 시작한 호출의 failure/cancellation 의미를 강화하지 않는다. scoped successor의 기존 known-failure gate만 유지한다.

한계를 선언하지 않는 기존 생산자는 legacy unbounded다. 이번 변경만으로 전역 boundedness를 주장하지 않는다. 실제 endpoint/sandbox 소유자가 값을 제공할 수 있는 API와 실행 연결을 먼저 확정하고, 검증된 생산자 한계는 후속 작업에서 추가한다.

## 7. `tool_async` suite와 owned-job 결정기

### 7.1 추출 타입과 실제 매핑

새 `proofs/tool_async/ToolAsyncLaws.v`는 backend handle을 polymorphic `H`, exit code를 polymorphic `E`로 둔다.

- `phase H E = Prepared | Create_requested | Created H | Start_requested H | Running H | Exited H E | Cancelled_before_start (option H) | Cancelled_unconfirmed_launch`.
- `outputs = No_outputs | Complete_outputs | Unavailable_outputs`.
- `phase_equal : (H -> H -> bool) -> (E -> E -> bool) -> phase H E -> phase H E -> bool`.
- `phase_transition : (H -> H -> bool) -> (E -> E -> bool) -> phase H E -> phase H E -> bool`.
- `result_ready : phase H E -> outputs -> bool`.
- `start_decision = Launch | Reconcile`.
- `decide_start : phase H E -> bool -> start_decision` (`cancel_requested`가 두 번째 인자).

`Keeper_owned_job_store` 한 곳이 실제 record의 phase/outputs를 추출 타입으로 total 변환한다. outputs/artifact payload는 readiness에 필요 없으므로 외부 OCaml record에 그대로 유지한다. handle 비교에는 `String.equal`, exit code 비교에는 `Int.equal`을 사용한다. `Exited`의 exit code를 모형에서 제거하지 않는다. 현재 `before = after`는 같은 container의 같은 exit code만 허용하므로, 추출 `phase_equal`도 두 payload를 모두 비교해야 한다.

`phase_transition`은 먼저 `phase_equal`로 exact self-transition을 허용하고, 다른 허용 edge만 별도 match한다. `append_next`의 `follows`에서 현재 OCaml 함수 대신 호출한다. `result_ready`도 추출 함수로 대체한다. `Keeper_owned_job_store`가 domain용 `start_action = Launch_prepared | Reconcile_existing`을 노출하고, `Keeper_owned_job_runtime`은 raw phase 분기 대신 그 결정을 사용한다. 이렇게 phase adapter를 Store 외부에 복제하지 않는다.

### 7.2 증명할 불변식

- `Launch_prepared <-> phase = Prepared /\ cancel_requested = false`.
- `Exited`, `Cancelled_before_start`, `Cancelled_unconfirmed_launch`는 재실행되지 않고 reconcile된다.
- cancel이 이미 요청된 Prepared도 launch되지 않는다.
- `result_ready`는 정확히 다음 조합에서만 true다.
  - `Exited` + complete 또는 unavailable outputs.
  - `Running` + unavailable outputs.
  - 두 cancellation phase + no outputs.
- `Running` + complete outputs, `Exited` + no outputs, launch 전 단계는 ready가 아니다.
- 허용 transition만 true이며 terminal phase는 exact self-transition 외의 phase로 전이하지 않는다. 특히 `Exited(id, 0) -> Exited(id, 1)`은 거부한다.
- handle/exit-code equality가 equality와 일치한다는 명시적 조건 아래 Created/Start_requested/Running/Exited 전이는 handle을 보존하고, Exited self-transition은 exit code도 보존한다.
- readiness는 성공과 동의어가 아니다. orphan 후 unavailable result나 confirmed cancellation도 readable result다.

저장소 CAS, exact previous record 비교, sequence/cancel/completion-delivered monotonicity, cleanup gate, durable append와 backend reconciliation은 OCaml 소유로 남긴다. 기존 증명되지 않은 모든 영속성을 새 Rocq 모형이 보장한다고 표현하지 않는다.

### 7.3 Deferred 및 receipt-wait composition

`Read_result`의 동작은 유지한다.

- `result_ready = true`: 기존 record를 완료 결과로 반환한다.
- `false`: `Keeper_tool_execution.deferred_owned_job_result ~job_id`를 반환한다.
- Start/Status/Cancel은 이 deferred result constructor를 만들지 않는다.

새 `proofs/tool_async/Composition.v`는 `ToolAsyncLaws`의 `result_ready`와 `ReceiptWaitStateLaws.step`을 함께 사용한다.

- readiness가 false인 job은 guarded resolve에서 대기 상태를 ready로 만들지 않는다.
- readiness가 true인 job의 `Tk_waiting`은 `Ev_resolve`로 정확히 `Tk_ready`가 된다.
- 이미 ready인 대기에 같은 resolve를 반복해 새 claim/execution이 생기지 않는다.
- receipt-wait terminal 상태는 job readiness와 무관하게 restart를 다시 claim하지 않는다.

이 정리는 owned-job readiness가 continuation을 release하는 조건을 연결할 뿐, job이 성공했거나 backend가 종료했다는 뜻으로 해석하지 않는다. registry와 `Assumptions.v`를 갱신해 `composition_report.py`의 `uncovered`에 두 suite가 남지 않게 한다.

### 7.4 descriptor kind

`keeper_owned_job_descriptor`는 `Tool_schemas_owned_job.definition.action`을 exhaustive match해 Start/Status/Cancel/Read_result 모두 `Async_composition_tool`로 선언한다. 이는 generic dispatch 이름 검사가 아니다. `Async_composition_tool` 문서에는 durable owned-job submission/control/result read도 포함한다고 명시한다.

실행 모드는 독립 축으로 유지한다.

- Start/Status/Cancel: Serial.
- Read_result: Concurrent + read-only.

다른 모든 descriptor는 Atomic임을 유지하고, route evidence와 discovery fields가 같은 kind를 갖는지 갱신된 테스트로 확인한다.

## 8. 실패, 취소, 복구 계약

- **승인 거부**: 기존 outcome을 유지한다. 새 stop gate는 non-executable 응답에 승인 요청이나 거부 결과를 새로 만들지 않는다.
- **동시 실행 실패**: 이미 시작한 호출과 observers는 settle한다. scoped successor만 기존 known-failure 규칙으로 skip한다. 한계 적용을 취소 기능으로 포장하지 않는다.
- **Eio 취소**: `Fiber.List.map`의 switch와 기존 observer/resource 정리에 맡긴다. 한계 release는 Eio가 담당하고 별도 semaphore를 추가하지 않는다.
- **prepare 예외**: 현재 `preparation_exception` 경로와 resource release 시점을 바꾸지 않는다.
- **replay**: `planned_index`, `batch_index`, `batch_size`, execution mode와 response replay source indices를 보존한다. 동시 한계는 timing만 바꾸며 durable field가 아니다.
- **job crash/recovery**: unconfirmed launch는 replacement launch가 아니라 reconcile한다. terminal/result-ready record는 다시 launch하지 않는다.
- **unknown backend state**: `Backend_unconfirmed`/`Backend_error`를 success나 ready로 추정하지 않는다. 기존 hold와 unknown-effect semantics를 유지한다.

## 9. 예상 변경 경계

주요 파일만 나열하며, 정확한 theorem 수와 테스트 등록은 구현 중 확정한다.

- `proofs/tool_dispatch/*`, `lib/tool_dispatch_laws/*`: response stop 판정과 extraction 갱신.
- `proofs/tool_batch/*`, `lib/tool_batch_laws/*`, `test/tool_batch_laws/*`: 새 병렬 계획 suite, extraction, adapter tests.
- `proofs/tool_async/*`, `lib/tool_async_laws/*`, `test/tool_async_laws/*`: 새 owned-job suite, extraction, composition tests.
- `proofs/suites.tsv`: 정확한 `Print Assumptions` 수와 target 등록.
- `packages/agent_core/lib/agent/agent_tool_batch_plan.ml`: 추출 계획기 adapter.
- `packages/agent_core/lib/agent/agent_tools.ml{,i}`: stop-aware admission과 bounded Eio map.
- `packages/agent_core/lib/base/tool.ml{,i}`: optional 생산자 한계.
- `packages/agent_core/lib/pipeline/pipeline.ml`: 최종 stop reason 전달.
- `packages/agent_core/lib/llm_provider/stop_reason_wire.ml{,i}` 및 `dune`: 추출 stop 판정 연결.
- `lib/keeper/keeper_owned_job_store.ml{,i}`: phase/outputs adapter와 추출 판정 연결.
- `lib/keeper/keeper_owned_job_runtime.ml`: 추출 start decision 사용.
- `lib/keeper/keeper_tool_descriptor.ml{,i}`: closed action에서 async kind 결정.
- `test_resource_scoped_execution`, `test_agent_tools_index`, `test_pipeline`, `test_execution_projection`, `test_keeper_owned_jobs`, `test_keeper_tool_kind`: 행위 회귀.

## 10. 검증 전략

TDD로 기존 손 작성 결정기를 대체하기 전에 실패하는 행위 테스트를 만든다. 특히 다음 순서를 지킨다.

1. non-executable ToolUse가 다음 request에 남는 실패 테스트를 재현한다.
2. `tool_dispatch` stop 판정과 `stage_collect` 수정으로 통과시킨다.
3. 기존 planner 결과를 고정하는 exhaustive small-input equivalence test와 한계 초과 실패 테스트를 만든다.
4. 추출 planner와 `max_fibers`를 연결한다.
5. owned-job readiness/transition/restart의 전이표 테스트를 먼저 만들고 추출 결정기로 대체한다. 이때 `Exited(id, 0) -> Exited(id, 0)`만 허용하고 같은 container의 다른 exit code는 거부하는 회귀를 포함한다.
6. descriptor와 receipt-wait composition을 연결한다.

검증 명령:

```sh
bash proofs/verify.sh --with-tests
bash proofs/verify.sh --bless
bash proofs/verify.sh --with-tests
bash proofs/verify.sh --composition

# 변경 범위에 해당하는 짧은 Dune 실행 파일만 선택한다.
dune exec packages/agent_core/test/test_resource_scoped_execution.exe
dune exec packages/agent_core/test/test_agent_tools_index.exe
dune exec packages/agent_core/test/test_pipeline.exe
dune exec packages/agent_core/test/test_execution_projection.exe
dune exec test/test_keeper_owned_jobs.exe
dune exec test/test_keeper_tool_kind.exe
```

로컬 full Dune build와 CI watch/poll은 실행하지 않는다. Rocq verifier는 저장소 pinned Docker image `masc-rocq-verifier:debian-trixie-coq-8.20`을 사용한다. 기본 shell의 `coqc` 부재와 OCaml 5.5.2를 성공 근거로 사용하지 않는다.

최종 보고는 다음을 구분한다.

- 실행한 명령과 통과한 실제 행위.
- 새 정리 수와 `Print Assumptions` 결과.
- 실제 제품 코드가 호출하는 extraction 지점.
- 실행하지 못한 검사와 남은 OCaml/외부 효과 책임.
- 기존 미선언 Tool이 여전히 unbounded라는 제한.

## 11. 짧은 Native Stack 단위

1. **응답 admission**: `tool_dispatch` stop 판정, `stage_collect` 연결, parser/pipeline/history/replay 회귀.
2. **병렬 계획**: `tool_batch` 추출 planner, 기존 계획 동등성, 생산자 한계와 Eio 연결.
3. **비동기 결정**: `tool_async` 추출 readiness/transition/start decision, descriptor kind, receipt-wait composition.

각 층은 이전 층 위에 쌓되 독립적으로 설명 가능한 작은 PR로 유지한다. 사용자의 `go pr` 요청에 따라 Task별 commit과 `gh stack` PR 생성까지 수행하며, merge는 별도 승인 절차를 따른다.

## 12. 구현자에게 맡기는 결정과 이미 정한 기본값

구현자는 기존 코드 관용구에 맞는 보조 함수 이름, 정리의 세부 분해, 추출 wrapper의 최소 형태, 테스트 fixture 위치를 정할 수 있다. theorem 수는 증명을 억지로 늘리거나 줄이지 않고 실제 등록 정리로 확정한다.

다음은 설계에서 이미 정한 값이다.

- stop-aware gate는 parser가 아니라 `stage_collect`의 기존 response admission 경계에 둔다.
- non-executable 응답의 ToolUse/unreadable은 raw trace에만 남기고 canonical replay에는 남기지 않는다.
- `Resource_scoped.prepare`의 eager 의미는 이번 스택에서 바꾸지 않는다.
- 한계는 Tool 생산자 선언의 최소값이고, 미선언은 legacy unbounded다.
- `batch_offset`/`batch_size`는 실행 한계와 무관하게 유지한다.
- owned-job domain adapter는 Store에 모아 중복 mapping을 피한다.
- receipt-wait composition은 readiness와 resolve의 관계만 증명하며 backend 성공을 뜻하지 않는다.
- 현재 브랜치가 뒤처진 사실은 기록하되, 사용자의 별도 요청 없이 rebase하거나 main을 merge하지 않는다.
