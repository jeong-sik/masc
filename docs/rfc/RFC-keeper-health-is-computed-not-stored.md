---
rfc: "keeper-health-is-computed-not-stored"
title: "Keeper Health Is Computed, Not Stored"
status: Draft
created: 2026-12-03
updated: 2026-12-03
author: vincent
related: ["#56555", "#56556", "#56560", "#56570", "#56571"]
---

# RFC keeper-health-is-computed-not-stored: Keeper 건강은 저장하지 않고 계산한다

## 0. 요약

2026-12-03 00:27 KST 에 code-reviewer 의 자율 turn 하나가 Mistral 502 로 끝났어요.
그 뒤 02:05 까지 1시간 38분 동안 `masc_keeper_list` 는 한 행에 서로 어긋난 값을 냈어요.

| 값 | 내용 |
|---|---|
| `phase`, `health` | `failing` |
| `next_action` | `probe` |
| `last_failure` | `null` |
| `runtime_blocker_summary` | `null` |
| `operator_disposition` | `pass` (`healthy`) |

그동안 Keeper 는 채팅 turn 하나를 성공했어요.
자율 turn 하나는 1시간 28분 동안 돌며 PR 을 하나 냈어요.
고장 난 건 Keeper 가 아니라 표시였어요.

원인은 둘이에요.

- 「최근 turn 이 실패했나」를 생명주기 상태 머신이 따로 저장해요. 그 값은 자율 cycle 만 바꿔요(2.1).
- 실패 원인 칸 `last_failure_reason` 하나를 turn 과 heartbeat 가 같이 써요. 한쪽이 다른 쪽 원인을 지우거나 덮어써요(2.2).

제안은 넷이에요.

1. 상태 머신에서 `Failing` phase 와 건강 조건을 뺀다. phase 는 운영자 의도와 fiber 수명만 담는다.
2. 실패를 turn 실패와 heartbeat 실패, 두 관측으로 나눠 적는다. 모든 lane 의 turn 이 같은 규칙으로 적는다.
3. 건강은 phase 와 두 관측에서 계산한다. 저장하지 않는다.
4. 생명주기 법칙은 Rocq 로 증명하고, 추출한 OCaml 을 쓴다. `KeeperStateMachine.tla` 는 지운다.

## 1. 관측

### 1.1 turn 순서

code-reviewer 의 `turns.jsonl` 과 `chat-operations.sqlite3` 를 맞춰 읽었어요. 시각은 KST 예요.

| turn | 줄 | 시작 | 끝 | 결과 |
|---|---|---|---|---|
| 25101 | 채팅 | 23:59 | 00:22 | completed |
| 25102 | 자율 | 00:23 | 00:27 | errored: `Response validation failed ... raw_status_code: 502` |
| 25103 | 채팅 | 00:28 | 00:36 | completed |
| 25104 | 자율 | 00:37 | 02:05 | completed. 01:53 에 PR 을 열었다 |

- 25102 의 오류는 도구를 이미 실행한 뒤에 났어요(`provider_attempt_effect_fenced`, `effect_attempted`). 그래서 다음 runtime 으로 넘기지 않았어요. 설계대로예요.
- 25103 이 성공하자 `last_failure` 는 `null` 이 됐어요. `phase` 는 `failing` 으로 남았어요.
- 25104 가 끝난 02:05 에야 `phase` 가 `running` 으로 돌아왔어요.

### 1.2 지난 6.7일

2026-11-26~12-02 의 `system_log` 를 Keeper 마다 `chat-operations.sqlite3` 와 맞춰 셌어요.

- `system_log` 에서는 `registry: phase transition` 줄과 `turn failure observed` 줄을 읽었어요.
- `chat-operations.sqlite3` 에서는 `state='succeeded'` 인 채팅 작업의 `completed_at` 을 읽었어요.

| 센 것 | 횟수 | 시간 합 |
|---|---|---|
| `Failing` 에 들어갔다 나온 구간 | 862 | 624시간 |
| 그중 마지막 자율 실패 뒤 채팅 turn 이 성공했는데도 `Failing` 이 남은 구간 | 11 | 3.5시간 |

- 862번은 대부분 실제 실패예요.
- 11번이 1.1 과 같은 모양이에요. 그중 code-reviewer 가 1.5시간, code-reviewer-father 가 0.7시간이에요.
- 이 셈에서 빠진 경우가 둘 있어요.
  - `masc_keeper_clear` 로 실패 기록을 지운 경우(1.3)
  - 채팅 turn 이 실패했는데 `last_failure` 에 아무것도 남지 않은 경우(1.3)

### 1.3 「최근 turn 이 실패했나」를 적는 곳

| 일 | `turn_healthy` (`phase`) | `last_failure_reason` 과 연속 횟수 (`last_failure`) |
|---|---|---|
| 자율 turn 성공 | true | 지운다 |
| 자율 turn 실패 | false | 적는다 |
| 채팅 turn 성공 | 그대로 | 지운다 |
| 채팅 turn 실패 | 그대로 | 그대로 |
| 운영자 interrupt (두 lane) | 그대로 | `Operator_interrupt` 를 적는다 |
| `masc_keeper_clear` | 그대로 | 지운다 |
| fiber 시작 | true | 그대로 |
| heartbeat 실패 | (`heartbeat_healthy` 가 false) | `Heartbeat_consecutive_failures` 로 덮어쓴다 |

- `Turn_succeeded`·`Turn_failed` 를 만드는 곳은 `keeper_heartbeat_loop.ml:913-915` 하나예요. 보내는 곳은 `:2109` 예요.
- 채팅 turn 이 성공하는 경로는 `keeper_turn.ml:1087` 에서 시작해요. `Keeper_unified_turn_success.handle` 을 거쳐 `keeper_unified_turn_success.ml:456`, `keeper_turn_failure_streak.ml:33` 에 닿아요.
- 채팅 turn 이 실패하는 경로(`keeper_turn.ml:1051-1074`)는 연속 횟수도 원인도 건드리지 않아요.
  - 12-02 21:30 KST 의 채팅 turn 실패(`kmsg-ba07…`) 뒤에는 `turn failure observed` 로그가 없어요.
  - 12-02(UTC) 하루 동안 자율 cycle 실패는 7건이었어요. 7건 모두 이 로그가 있어요.
- 운영자 interrupt 는 `keeper_agent_run.ml:2780-2788` 에서 적어요.
- `masc_keeper_clear` 는 `keeper_tool_surface.ml:424` 에서 지워요.
- fiber 시작은 `keeper_state_machine.ml:107-115` 에서 다뤄요.
- heartbeat 는 `keeper_heartbeat_chores_clock.ml:26-31` 에서 적어요. 회복은 `keeper_heartbeat_loop_presence.ml:105-118` 에서 다뤄요.
- `operator_disposition` 은 이와 별개로 모든 turn 의 receipt 를 따라가요.

### 1.4 `Failing` 이 동작을 가르는 곳

표시만 바뀌는 게 아니에요. 다섯 곳은 `Failing` 일 때 `Running` 과 다르게 움직여요.

| 곳 | 지금 |
|---|---|
| TOML 재적용 `keeper_runtime.ml:880-894` | Running 만 재적용해요. `Failing` 은 건너뛰어요. |
| 끝난 항목 회수 `keeper_keepalive.ml:908-920` | `Failing` 이고 lane 이 끝났으면 회수해요. Running 은 회수하지 않아요. |
| metric producer `keeper_status_runtime.ml:85-98` | `Failing` 이고 cadence 가 쉬는 중이면 active 로 봐요. |
| fleet scan `server_routes_http_runtime_fleet_scan.ml:430-470` | `is_configuration_blocked`·`requires_session_recovery`·`is_recovering` 이 모두 `Failing` 을 요구해요. fleet 등급(`:1318-1326`)이 이 값을 읽어요. |
| running 수 `keeper_registry.ml:860-868` | `Failing` 으로 가면 running 수에서 빠져요. 이 수는 `count_running`(`:259`)을 거쳐 world observation 의 `running_keeper_fiber_count`(`keeper_world_observation.ml:1692`)가 돼요. |

나머지는 표시를 바꾸는 곳이에요.

- run_state: `keeper_composite_observer.ml:219-230`
- agent status: `server_bootstrap_loops.ml:40-48`
- wake: `keeper_registry.ml:418`
- 대시보드 boot: `server_dashboard_http_keeper_api_lifecycle_post.ml:474`
- fleet scan 의 `(Failing, None)`: `:437`. 따로 다루지 않아요. `false` 갈래 하나에 같이 들어가 recovering 으로 세져요.

### 1.5 전이 규칙끼리 어긋나는 곳

- **fiber 시작**
  - TLA+ 는 `stop_requested` 를 남겨요. 그래서 Draining 으로 가요(`KeeperStateMachine.tla:58-66`).
  - OCaml 은 `stop_requested` 를 지워요(`keeper_state_machine.ml:114`).
  - OCaml 주석(`:95-103`)은 「남기면 liveness 가 깨진다는 걸 TLA+ 로 찾았다」고 적어요. 지금 spec 과 주석이 반대 근거를 적고 있어요.
- **운영자 resume**
  - TLA+ 는 언제나 Running 으로 가요.
  - OCaml 은 조건에 따라 `Failing`·Offline·Restarting·Crashed 로도 가요.
- **Crashed 에서 운영자 stop**
  - `Stop_requested` 와 `Drain_complete` 를 받으면 `derive_phase` 는 Stopped 를 내요.
  - 그런데 `can_transition (Crashed, Stopped)` 는 false 예요(`keeper_state_machine_types.ml:214-222`). 그래서 dispatch 가 거절돼요.
  - `keeper_keepalive.ml:693-694` 주석은 이 거절을 이미 알고 있어요.
  - 런타임 검사의 `TransitionMatrixAgreement`(`keeper_invariant_check.mli:25`)는 두 함수가 맞는다고 가정해요.

### 1.6 쓰는 곳이 없는 것

- `Context_measured` 를 보내는 곳은 test/ 밖에 없어요. 그래서 `context_handoff_needed` 는 늘 false 예요.
- `pending_turn_measurement` 도 `Context_measured` 를 받을 때만 채워져요(`keeper_registry_types.ml:249-259`). 그래서 `mark_turn_measurement`(`keeper_unified_turn.ml:754` 에서 부름)는 붙일 값이 늘 없어요.
- 세 건강 조건을 읽는 곳은 JSON 출력 하나예요(`keeper_state_machine_json.ml:18-23`). 대시보드 zod schema 는 세 값을 필수로 받아요.
  - `dashboard/src/api/schemas/keeper-composite.ts:84-86`
  - `dashboard/src/types/core.ts:1530-1532`

## 2. 원인

### 2.1 관측을 생명주기 권위에 저장했다

「최근 turn 이 실패했다」는 관측이에요.
이 관측을 레지스트리 phase 의 조건으로 저장했어요.
그러면 turn 을 끝내는 코드는 두 곳을 같이 고쳐야 해요. 지금은 자율 cycle 만 두 곳을 다 고쳐요.

phase 를 바꾸는 근거는 둘이면 충분해요.

- 운영자 의도: pause, resume, stop, clear
- fiber 수명: started, terminated, restart

TLA+ 머리말도 「Failing remains work-capable; it does not grant or deny effects」라고 적어요.

### 2.2 원인 칸 하나를 둘이 쓴다

- turn 이 성공하면 칸을 비워요. heartbeat 가 아직 실패 중이어도 비워요(`keeper_turn_failure_streak.ml:33`).
- 다음 heartbeat 가 칸을 다시 채워요(`keeper_heartbeat_chores_clock.ml:26-31`). 그래서 표시가 깜빡여요.
- heartbeat 가 실패하면 `Turn_configuration_error` 같은 typed 원인을 덮어써요.
- heartbeat 가 회복하면 `Turn_consecutive_failures n` 만 돌려놓아요(`keeper_heartbeat_loop_presence.ml:105-118`). 원래 원인은 사라져요.
- 깜빡인 횟수는 세지 않았어요.

### 2.3 전이 규칙이 세 벌이다

- OCaml 에 `derive_phase` 와 `can_transition` 이 따로 있어요. 둘은 Crashed 에서 stop 을 받을 때 어긋나요.
- TLA+ 가 세 번째 벌이에요. OCaml 과 두 곳에서 달라요(1.5).

## 3. 제안

### 3.1 생명주기 상태 머신

- phase 는 `Offline | Running | Draining | Paused | Stopped | Crashed | Restarting` 이에요. `Failing` 을 지워요.
- 조건에서 `heartbeat_healthy`, `turn_healthy`, `context_handoff_needed` 를 지워요.
- event 에서 `Heartbeat_ok`, `Heartbeat_failed`, `Turn_succeeded`, `Turn_failed`, `Context_measured` 를 지워요.
- 레지스트리의 `failing_since` 를 지워요. 1.6 에 적은 죽은 코드도 지워요.
- dispatch 가 부르는 함수는 `step` 하나로 해요. `step` 은 조건에 event 를 적용하고 phase 를 계산해요. 전이가 허용되지 않으면 `None` 을 내요. `derive_phase` 와 `can_transition` 은 `step` 안에서만 써요.

### 3.2 실패 관측 두 개

| 관측 | 담는 것 | 적는 곳 | 지우는 곳 |
|---|---|---|---|
| turn 실패 | 연속 횟수, 첫 실패 시각, typed 원인 | 모든 lane 의 turn 실패 | 모든 lane 의 turn 성공, `masc_keeper_clear` |
| heartbeat 실패 | 연속 횟수, 첫 실패 시각 | heartbeat chore 실패 | heartbeat chore 성공 |

- 두 관측은 서로를 지우지도 덮어쓰지도 않아요. 그래서 2.2 의 덮어쓰기와 깜빡임이 없어져요.
- 운영자 interrupt 는 실패가 아니에요. turn 실패 횟수를 바꾸지 않아요.
- `Fiber_unresolved` 는 fiber 가 끝난 이유예요. turn 실패도 heartbeat 실패도 아니에요. 생명주기 쪽 `Fiber_terminated` outcome 이 이 사실을 담아요.
- 연속 횟수는 지금처럼 `keeper.turn_failure_streak.v1` 에 남아요.
- 첫 실패 시각은 메모리에만 둬요. 재시작하면 `None` 이에요.
  - 지금도 재시작하면 `failing_since` 는 사라져요.
  - 그래서 store schema 를 바꾸지 않아요.

### 3.3 건강 계산

phase 와 두 관측을 받는 전체 함수(total function) 하나로 계산해요.

```ocaml
let health phase ~turn ~heartbeat =
  match phase with
  | Running ->
    if turn.count > 0 || heartbeat.count > 0 then Failing else Healthy
  | Offline -> Offline
  | Draining -> Draining
  | Paused -> Paused
  | Stopped -> Stopped
  | Crashed -> Crashed
  | Restarting -> Restarting
```

- Running 이 아니면 phase 가 이겨요. Crashed 인데 실패 원인이 남아 있으면 `crashed` 로 보여요.
- `(Failing, None)` 같은 조합은 만들 수 없어요.
- `failing_since` 는 두 관측의 첫 실패 시각 중 이른 쪽이에요. 둘 다 모르면 `None` 이에요.
- `last_failure` 는 두 관측을 같이 보여 줘요.
- `masc_keeper_list` 의 `phase` 값에서 `failing` 이 사라져요. `health` 값에는 `failing` 이 남아요.
- TUI 의 `Wire_fleet.Keeper_failing` 은 phase 가 아니라 `keeper_health` 값이에요(`wire_fleet.ml:167-176`). 그래서 그대로 남아요.

### 3.4 동작을 가르던 다섯 곳

네 곳은 `Failing` 을 「Running 이고 실패 관측이 있다」로 바꿔요.
동작은 그대로 옮겨요. 이 구분이 정말 필요한지는 열린 질문 5 로 남겨요.

running 수 하나는 동작이 바뀌어요.

- 이 수는 phase 전이 때 더하고 빼요. 실패 관측이 바뀔 때는 움직이지 않아요.
- 동작을 그대로 두려면 관측이 바뀔 때도 수를 고치는 경로를 새로 만들어야 해요.
- 대신 phase 가 Running 인 Keeper 를 다 세요. 실패 중이어도 fiber 는 돌고 있어요. 그래서 이름 `running_keeper_fiber_count` 와도 맞아요.

| 곳 | 바꾼 뒤 |
|---|---|
| TOML 재적용 | Running 이고 실패 관측이 없을 때만 재적용 |
| 끝난 항목 회수 | Running 이고 실패 관측이 있고 lane 이 끝났으면 회수 |
| metric producer | Running 이고 실패 관측이 있고 cadence 가 쉬는 중이면 active |
| fleet scan | Running 이고 turn 실패 원인이 해당 원인이면 그 등급 |
| running 수 | phase 가 Running 인 Keeper 를 다 센다 (동작이 바뀜) |

### 3.5 생명주기 법칙을 Rocq 로 증명한다

goal_phase(#56555·#56556)와 task_lifecycle(#56570·#56571)이 이미 같은 방식을 써요.

- 증명은 `proofs/keeper_lifecycle/{KeeperLifecycleLaws.v, Assumptions.v, Extract.v}` 에 둬요.
- 추출 결과는 `lib/keeper_registry/keeper_lifecycle_laws.{ml,mli}` 에 둬요.
- `Keeper_state_machine` 은 타입과 `step` 을 추출 코드에 맡겨요. 방식은 `lib/goal/goal_phase.ml:12` 와 같은 alias 예요.
- `proofs/verify.sh` 의 `SUITES` 에 줄을 하나 더하고 정리 개수를 적어요(`:62-63`).
- 증명은 지금 OCaml 동작을 모델로 삼아요. TLA+ 와 다른 곳(1.5)은 OCaml 쪽을 옮겨요.

증명할 정리는 지금 `keeper_invariant_check` 가 snapshot 마다 보는 법칙과 TLA+ 불변식에서 옮겨요.

1. Running 이면 fiber 가 살아 있다.
2. Paused 이면 운영자 pause 가 있다.
3. Stopped 이면 stop 요청과 drain 완료가 있다.
4. Stopped 에서 `step` 이 다른 phase 를 내는 event 는 없다.
5. Restarting 이면 restart 요청이 있다.
6. fiber 가 새로 시작해도 운영자 pause 는 남는다.
7. `step` 이 `Some` 을 내면 그 전이는 `can_transition` 안에 있다.

정리마다 그 정리를 어기는 버그 `step` 을 하나씩 둬요. 그리고 실제로 어긴다는 것도 증명해요.
지금 TLA+ 의 `-buggy.cfg` 가 하던 일이에요. 정리가 아무것도 막지 않는 빈 말이 아니라는 증거예요.

### 3.6 지우는 것

- `specs/keeper-state-machine/KeeperStateMachine.tla`, `KeeperStateMachine.cfg`, `KeeperStateMachine-buggy.cfg`
- `specs/keeper-state-machine/KeeperStateMachine_TTrace_1789776758.{tla,bin}`
- `test/test_keeper_state_machine_tla_correspondence.ml`
- `test/test_keeper_phase_drift_contract.ml` 이 TLA+ 를 가리키는 곳(`:8`, `:26`, `:40`)
- `specs/keeper-state-machine/KeeperDwellMonotone.tla` 의 phase 집합에 있는 `"Failing"`(`:84`)
- 1.6 의 죽은 코드
- `keeper_invariant_check` 는 열린 질문 4 로 정해요.

### 3.7 바꾸지 않는 것

- turn 길이와 turn 안에서 할 일. Keeper 가 정해요.
- 채팅 turn 과 자율 turn 을 번갈아 돌리는 규칙(`keeper_owner.mli:130-143`)
- 도구를 실행한 뒤 난 provider 오류를 다음 runtime 으로 넘기지 않는 규칙
- 실패 연속 횟수는 관측이에요. 행동을 막는 데 쓰지 않아요(constitution `budget_gate`).

## 4. 대안

### 4.1 채팅 turn 도 `Turn_succeeded`·`Turn_failed` 를 보낸다

- 고칠 곳이 적어요.
- 같은 사실을 세 곳에 적는 구조는 그대로예요.
- `masc_keeper_clear` 와 운영자 interrupt 는 여전히 한쪽만 바꿔요.
- turn 을 끝내는 코드가 하나 더 생기면 또 어긋나요.

### 4.2 표시에서 `(Failing, None)` 을 running 으로 그린다

- 증상만 가려요. 잘못된 조합은 여전히 저장돼요. 고르지 않아요.

### 4.3 원인 칸 하나를 두고 쓰는 순서만 맞춘다

- 2.2 의 덮어쓰기가 남아요. 고르지 않아요.

### 4.4 첫 실패 시각을 store 에 저장한다

- 재시작 뒤에도 `failing_since` 가 남아요.
- 대신 `keeper.turn_failure_streak` schema 를 hard cut 해야 해요. changelog 에 Fresh state 항목도 필요해요.
- 지금보다 나빠지는 게 없어서 고르지 않아요(3.2).

## 5. 단계와 확인

Native Stack 하나로 만들어요. 맨 위 PR 하나로 같이 병합해요.
아래층은 type-check 가 SKIPPED 예요. 그래서 시험 파일 수정도 코드를 바꾸는 층에 같이 둬요.

| 층 | 내용 | 확인 |
|---|---|---|
| 1 | Rocq suite 와 추출 파일을 더하고 `verify.sh` 에 suite 줄을 더한다. 아직 부르는 곳은 없다. | `bash proofs/verify.sh` |
| 2 | 실패 관측을 둘로 나눈다. 채팅 turn 실패를 적는다. interrupt 는 실패 횟수에서 뺀다. 건강 계산 함수를 만들고 `health`·`failing_since`·`last_failure` 를 계산값으로 바꾼다. | 아래 시험 세 개 |
| 3 | `Keeper_state_machine` 을 추출한 `step` 에 맡긴다. `Failing`·건강 조건·event·`failing_since`·죽은 코드를 지운다. 다섯 곳을 3.4 대로 바꾼다. 관련 시험을 고치고 TLA+ 대응 시험을 지운다. | 맨 위 head 의 type-check. 컴파일러가 남은 갈래를 모두 찾는다. |
| 4 | 대시보드에서 phase `failing` 과 세 조건을 지운다(`'failing'` 이 나오는 파일 22개). TUI 의 phase decode 를 고친다. | `dashboard` 검사, TUI 시험 |
| 5 | TLA+ 파일을 지우고 `specs/INDEX.md` 와 `KeeperDwellMonotone.tla` 를 고친다. | `rg KeeperStateMachine` 결과가 비어 있다 |

2층 시험은 셋이에요.

- 채팅 turn 이 실패하면 turn 실패 횟수가 1 이 된다.
- turn 이 성공해도 heartbeat 실패 관측은 남는다.
- 1.1 순서(자율 실패 → 채팅 성공)를 돌리면 `health` 가 `healthy` 다.

그 밖에 할 일이 셋 있어요.

- 바꿀 OCaml 파일은 41개예요(lib 29, test 12). `Failing` phase, 세 조건, 다섯 event 이름으로 찾아 센 수예요.
- 옛 schedule receipt 에는 `not_running` 사유와 함께 phase `"failing"` 이 저장돼 있을 수 있어요. 이런 receipt 는 `Unrecognized_receipt` 로 읽혀요(`schedule_dispatch_receipt.ml:177-181`, `schedule_occurrence_consumption.ml:79`). 이 값을 읽는 곳은 projection 뿐이에요. changelog 에 wire 값이 바뀐다고 적어요.
- 운영 서버에 올린 뒤 1.1 과 같은 순서가 다시 생기면 `masc_keeper_list` 를 읽어요. `health` 는 `healthy` 여야 해요.

## 6. 비용과 이득

- 이 RFC 가 닫는 고장은 6.7일에 11번이에요. 그동안 3.5시간 잘못된 `failing` 이 보였어요. 그중 한 번은 운영자가 Keeper 가 고장 났다고 보고 세션 하나를 진단에 썼어요.
- 같이 없어지는 것도 있어요.
  - 원인 칸 덮어쓰기와 깜빡임(빈도는 세지 않음)
  - 전이 규칙 두 벌이 Crashed 에서 어긋나는 문제
  - TLA+ 와 OCaml 이 다른 두 곳
- 비용은 OCaml 41개와 대시보드 22개 파일, 그리고 5층 stack 이에요.
- 표시가 틀린 시간만 보면 비용이 커요. 이 RFC 를 정당화하는 건 2.2 와 2.3 의 구조 문제예요.
- 범위는 둘 중에서 고를 수 있어요.
  - 고장을 닫는 최소 범위는 2·3·4층이에요. 이때도 `KeeperStateMachine.tla` 는 고쳐야 해요. `Failing` 을 담고 있어서예요.
  - 1·5층은 TLA+ 를 고치는 대신 Rocq 로 옮기고 지워요. 2.3 의 세 벌을 한 벌로 줄이는 건 이 두 층이에요.

## 7. 열린 질문

1. Crashed 에서 운영자 stop 을 받으면 어떻게 할까요? 지금은 거절돼요(1.5). 정리 7 을 세우려면 둘 중 하나를 골라야 해요.
   - 전이 규칙에 Crashed → Stopped 를 더한다.
   - 거절을 `step` 정의에 그대로 넣는다.
   - 1층 전에 운영 로그에서 이 거절이 몇 번 났는지 세요.
2. fiber 시작이 stop 요청을 지우는 지금 동작(1.5)을 그대로 증명할까요? OCaml 주석과 TLA+ 가 서로 반대 근거를 적고 있어요.
3. 운영자 interrupt 를 어디에 보여 줄까요? 지금은 `last_failure` 에 `Operator_interrupt` 로 나와요. 이 RFC 뒤에는 실패로 세지 않아요.
4. `keeper_invariant_check` 를 지울까요? 모든 phase 쓰기가 추출한 `step` 을 거치면 같은 법칙을 두 번 검사하게 돼요.
5. 다섯 곳(3.4)의 구분이 정말 필요한가요? 이 RFC 는 동작을 그대로 옮기기만 해요.
   - TOML 재적용을 예로 들어요. 설정 오류로 실패하는 Keeper 는 고친 TOML 을 받아야 회복할 수 있어요.
   - 그런데 지금은 실패 중이라는 이유로 재적용을 건너뛰어요.
