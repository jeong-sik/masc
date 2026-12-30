---
rfc: "a-failed-turn-writes-its-cause-where-the-pulse-counts-it"
title: "A Failed Turn Writes Its Cause Where the Pulse Counts It"
status: Draft
created: 2026-12-19
updated: 2026-12-30
author: vincent
related: []
---

# RFC a-failed-turn-writes-its-cause-where-the-pulse-counts-it: 실패한 턴은 Pulse 가 세는 자리에 원인을 적는다

## 0. 요약

2026-12-19 13시(KST) 운영 대시보드 Pulse 에서 reviewer 묶음은 24시간 동안 성공 527, 실패 696 이었다.
실패 수는 `✕ 696 fail` 칩 하나로만 보인다. 칩은 누를 수 없고, 어떤 턴이 왜 실패했는지 화면에서 갈 길이 없다.
그날 원인은 서버 로그를 훑어서 찾았다.

이 RFC 는 세 가지를 한다.

- 쉰 턴을 decision row 에 `rested` 로 적는다. 지금은 `error` 로 적혀 재시작 뒤 실패로 다시 세인다.
- 실패하거나 쉰 턴의 decision row 에 닫힌 원인(`failure_cause`)을 쓸 때 적는다.
- Pulse 칩을 누르면 그 묶음의 실패 턴 목록이 열린다. 원인별 개수, 그리고 Keeper · 시각 · 원인 줄이다.

새 Gate·상태·행동 유도 장치는 없다. 저장하는 사실은 쓰는 순간 이미 아는 두 가지(쉼인지 실패인지, 원인)다. 나머지는 그 사실의 projection 이다.

## 1. 지금 (main `ab68092ca80`)

### 1.1 칩이 세는 것

| 단계 | 위치 | 하는 일 |
|---|---|---|
| 센다 (자율 턴) | `lib/keeper/keeper_heartbeat_loop_cycle.ml:206` | 턴이 `Error` 로 끝나면 `Turn_failed`. 쉼(`Turn_rested`)은 따로 센다 |
| 센다 (예외) | `lib/keeper/keeper_heartbeat_loop.ml:661-691` | 삼킨 cycle 예외를 `Turn_failed` 로 센다. decision row 는 쓰지 않는다 |
| 센다 (대화 턴) | `lib/keeper/keeper_unified_turn_success.ml:685-697` | 당시에는 성공만 셌다(#49984). 이후 직접 실행 오류와 휴식을 추가했다(#65264, §5). |
| 보관 | `lib/keeper/keeper_turn_pulse.ml:1-46` | 30분 칸마다 `ok`·`rested`·`failed` 개수만 메모리에 둔다. 턴 id 는 없다 |
| 재시작 뒤 | `keeper_turn_pulse.ml:263-269`, `:407-430` | decisions.jsonl 과 회전된 `.1` 의 꼬리(파일마다 4 MiB·10,000줄, `:281-282`)에서 `outcome` 이 `error` 인 `event=turn` 줄을 실패로 다시 센다. 읽지 못한 줄은 세지 않고 버린다(`:272-274`) |
| 화면 | `dashboard/src/workspaces/pulse/index.ts:618-645` | 실패가 1 이상일 때 `group.failedTurnsInWindow` 를 `<span>` 으로 그린다. title 은 「성공 · 휴식 · 실패」 숫자뿐이다 |
| 창 | `dashboard/src/workspaces/pulse/pulse-model.ts:476-484` | 30분 칸 48개다. 지금 칸의 시작부터 47칸 앞까지라 23.5~24시간이다 |

### 1.2 실패 턴 기록이 아는 원인

실패한 자율 턴의 decision row 는 `lib/keeper/keeper_unified_turn.ml:1183` 에서 쓴다.
그 자리에는 `err : Agent_core.Error.t` 가 타입 그대로 있다.
그런데 row 에 남는 것은 두 가지 문자열이다.

- `terminal_reason` 의 `Agent_core_error { wire : string }` (`lib/keeper/keeper_turn_terminal_code.mli:32-40`). `Keeper_terminal_reason.code_of_core_error`(`lib/keeper_runtime/keeper_terminal_reason.ml:173`)가 만든 `api_error_server:502` 꼴이다.
- `error`: `Agent_core.Error.to_string` 문장(`keeper_unified_metrics_decision.ml:245`).

쉰 턴도 같은 자리에서 `outcome = Failed` 로 쓴다(`keeper_unified_turn.ml:1190`). `Keeper_decision_outcome.t` 에 쉼이 없기 때문이다(`lib/types/keeper_decision_outcome.mli:5-9`).
살아 있는 칩은 쉼을 빼고 세지만(`keeper_unified_turn.ml:1224-1234` 가 `Turn_rested` 를 돌려준다), 재시작 뒤 다시 셀 때는 쉼을 실패로 센다.

같은 함수에서 decision row 없이 `Error` 로 끝나는 곳이 둘 더 있다.
`on_turn_started`(`:691`) 뒤에 `require_last_execution_for_finalize`(`keeper_unified_turn_types.ml:37-46`)가 실패하면 `:923`, `:1286` 에서 그대로 돌아간다. 칩은 이것을 실패로 센다.

이미 있는 닫힌 분류 `failure_class`(타입 `keeper_terminal_reason.ml:219-232`, 함수 `:245-360`)는 너무 거칠다.
`PaymentRequired`, `InvalidRequest`, `ContextOverflow`, `ParseError`, `ProviderWireError` 가 모두 `Provider_runtime_failure Persistent` 한 칸이다.

### 1.3 12-18·12-19 에 실제로 본 원인

12-18 운영 로그(`system_log_2026-12-18.jsonl`)의 줄 수다. 턴 수가 아니다.

| 원인 | 로그 줄 | 지금 `Agent_core.Error.t` |
|---|---|---|
| 구독 만료 403 「plan has ended or a payment is past due」 | 9,494 | `Provider (AuthorizationError _)` (`lib/keeper/keeper_claude_code_runtime.ml:568-573`) |
| API 크레딧 부족 「credit balance is too low」 | 7,991 | `Api (InvalidRequest { reason = Unknown_invalid_request })` (`packages/agent_core/test/test_retry.ml:755-766`) |
| 추론 필드 이름 오류 `undeclared_reasoning_member` | 1,323 | 스트림 해석 실패. reason 문자열에만 이름이 있다 (`packages/agent_core/lib/llm_provider/complete_stream_state.ml:1028-1037`) |
| 컨텍스트 초과 485k > 400k | 확인 필요 | `Api (ContextOverflow _)` |

구독 만료와 다른 403, 크레딧 부족과 다른 400 은 타입으로 나뉘지 않는다.
둘을 가르는 것은 공급자 문장뿐이다. 이 RFC 는 그 문장을 화면에 그대로 보여 주기만 한다. 문장으로 분류하지 않는다.

## 2. 결과

- Pulse 의 `✕ N fail` 칩은 버튼이다. 누르면 그 묶음의 실패 턴 목록이 열린다. 창은 칩과 같은 48칸이다.
- 목록 위에는 원인별 개수가 있다. 예: 「권한 거절 412 · 잘못된 요청 201 · 응답 해석 실패 83」.
- 줄마다 Keeper, 시각, 원인, 실행한 런타임이 나온다. 줄을 누르면 그 턴의 runtime trace(`keeper-runtime-trace.ts`)가 열린다.
- 공급자 문장은 줄을 펼쳤을 때 원문으로 보인다. 구독 만료와 크레딧 부족은 여기서 읽는다.
- 칩 숫자와 목록 줄 수가 다르면 그 차이를 「기록 없는 실패 K」로 적는다. 0 으로 메우지 않는다. 창 앞쪽을 다 읽지 못한 Keeper 는 「N시부터」로 적는다.
- 재시작한 뒤에도 쉰 턴은 실패 칸에 들어가지 않는다.

## 3. 설계

### 3.1 쓸 때 원인을 정한다

새 모듈 `lib/keeper_runtime/keeper_turn_failure_cause.ml(i)` 에 닫힌 타입을 둔다.

```ocaml
type t =
  | Authorization_refused    (* AuthError, AuthorizationError, Key_refused, 계정 거절 중 권한 쪽 *)
  | Payment_required         (* PaymentRequired *)
  | Quota_exhausted          (* HardQuota *)
  | Rate_limited             (* RateLimited, RateLimit *)
  | Account_busy             (* Provider_refused Account_busy: 공유 계정 자리가 참. 보통 쉼으로 끝난다 *)
  | Runtime_exhausted        (* Masc Provider_paths_waiting: lane 의 후보가 모두 제공사가 밝힌 대기 안에 있다 *)
  | Provider_unavailable     (* Overloaded, CapacityExhausted, ProviderUnavailable, ServerError, Spawn_refused *)
  | Context_overflow         (* ContextOverflow, InputCapacity, StructuredOutputStateError (Truncated_response Context_limit) *)
  | Invalid_request          (* InvalidRequest, NotFound *)
  | Response_unreadable      (* ParseError, ProviderWireError, UnknownVariant, EmptyCompletion, 그 밖의 Serialization *)
  | Provider_reported        (* ProviderReportedError, ProviderTerminal, StructuredOutputStateError (Refused_response _) *)
  | Network                  (* NetworkError, Connect_failed *)
  | Timed_out                (* 공급자까지 간 Timeout *)
  | Local_admission_timeout  (* phase 가 Queue·Capacity_backpressure 인 Timeout: masc 자기 대기열에서 끝났다 *)
  | Config_invalid           (* Config _, Provider InvalidConfig, 계정 거절 중 설정 쪽 *)
  | Tool_or_agent            (* Agent _, Mcp _, Carried_agent *)
  | Session_refused          (* Session_refused: 공식 클라이언트 세션을 이어 갈 수 없다 *)
  | Internal                 (* Io, Orchestration, Media, 그 밖의 Masc 내부 오류 *)
  | Opaque_internal          (* internal_cause 가 Opaque_internal 일 때 *)

val of_core_error : Agent_core.Error.t -> t
val to_wire : t -> string
val of_wire : string -> t option
```

닫힌 길은 이렇다.

- `Agent_core.Error.t` 는 생성자가 열한 개다. `Internal`·`Internal_carried` 를 뺀 아홉과 그 안의 `api_error`·`provider_error`·`serialization_error`·`structured_response_state` 는 모두 닫힌 타입이다. `of_core_error` 는 이것을 `_ ->` 없이 고른다.
- `Internal _ | Internal_carried _` 는 직접 고르지 않는다. `Internal_carried` 의 `carrier` 는 열린 타입이다(`packages/agent_core/lib/base/error.mli:163`). masc 가 더한 carrier 는 여덟이다(`keeper_account_refusal.ml:27`, `keeper_provider_refusal.ml:15`, `keeper_official_client_session_refusal.ml:11`, `keeper_internal_error.ml:903`, `:905`, `:1272`, `keeper_required_tools.ml:6`).
- 그래서 이미 있는 닫힌 `Keeper_terminal_reason.internal_cause`(`keeper_terminal_reason.ml:37-63`)를 거친다. 그 결과를 `_ ->` 없이 고르고, `Account_refused` 와 `Masc` 안쪽도 생성자마다 적는다. 열린 carrier 중 거기서 알아보지 못한 것만 `Opaque_internal` 이다. fallback 은 이 하나다.
- Timeout 의 두 갈래는 `Llm_provider.Error.timeout_phase_is_local_admission`(`packages/agent_core/lib/llm_provider/error.mli:129-132`)으로 가른다. 이미 있는 타입 판정이다.
- 위 묶음은 시작안이다. 구현 PR 에서 생성자마다 12-18 운영 원인과 맞춰 본다. 묶음을 바꿔도 이 RFC 의 구조는 같다.
- `of_wire` 는 `to_wire` 결과와 정확히 같을 때만 `Some` 이다.
- 문자열 `wire` 를 다시 읽어 나누지 않는다. 헌법 `closed_sum_over_string` 과 문자열 분류기 금지 때문이다. 원인은 타입이 손에 있는 쓰는 자리에서 정한다.

### 3.2 decision row 에 쓰는 것

- `Keeper_decision_outcome.t` 에 `Rested` 를 더한다. 글자는 `"rested"` 다.
- `keeper_unified_turn.ml:1190` 은 `provider_rest` 가 있으면 `Rested`, 없으면 `Failed` 를 쓴다. 같은 값으로 `:1224-1234` 가 `Turn_rested`·`Error` 를 고른다.
- 새 필드 `"failure_cause": "<to_wire>"` 를 쓴다. `outcome` 이 `error`·`rested` 일 때만 있고, 그때는 반드시 있다. 성공·checkpoint·input_required 줄에는 없다.
- 이 짝은 writer 의 타입으로 강제한다. writer 는 `outcome` 과 원인을 따로 받지 않고, `Ended_ok | Ended_failed of cause | Ended_rested of cause` 같은 하나의 값을 받는다.
- `:923`, `:1286` 에서도 row 를 쓰지 않는다. 이 RFC 는 그 길을 바꾸지 않고 §4 에 차이로 적는다.

컴파일러가 새 생성자를 알리는 reader 는 다음이다. 모두 `Rested` 갈래를 받는다.

| 곳 | 지금 | 바뀐 뒤 |
|---|---|---|
| `keeper_turn_pulse.ml:266-268` | `Failed → Turn_failed` | `Rested → Turn_rested` 더함 |
| `model_inference_metrics_parser.ml:164`, `:325` | 실패 여부 | 쉼은 실패가 아니다 |
| `model_inference_metrics_reader.ml:425`, `:444`, `:461`, `:488` | `Failed → "error_turn"` | 쉼은 `error_turn` 으로 세지 않는다 |
| `model_inference_metrics_json.ml:262` | `Failed → samples` | 쉼도 표본에서 뺀다 |
| `keeper_unified_metrics_support.ml:235` | `Failed → "error_turn"` | 쉼은 따로 적는다 |
| `keeper_unified_metrics_decision.ml:130` | terminal_reason 기본값 | `Rested` 갈래 |

모델 추론 지표에서 쉼이 `error_turn` 에 더는 들어가지 않는다. 이것은 바뀌는 숫자다. 구현 PR 본문에 적는다.

### 3.3 store

decisions.jsonl 그대로다. 새 파일이나 저장소는 없다.
hard cut 이다. 바뀌기 전에 쓴 row 에는 `rested` 도 `failure_cause` 도 없다. 그 row 를 위한 변환기·기본값·「원인이 없으면 outcome 만 읽기」 같은 길은 만들지 않는다.
24시간 창이므로 배포 뒤 하루가 지나면 창 안의 row 는 모두 새 형식이다. 그 하루 동안 옛 쉼 row 는 지금처럼 실패로 세인다.

### 3.4 읽는 쪽

- `Keeper_turn_pulse` seed: `outcome` 만 읽는다. `Rested` 는 쉼이다. 새 필드를 보고 판단을 바꾸는 갈래는 없다.
- seed 가 읽지 못한 줄(`:272-274`)은 지금처럼 칩에서 빠진다. 목록 reader 는 같은 줄을 `unreadableRows` 로 센다. 그래서 그 차이는 패널에 보인다.
- 새 reader `Keeper_failed_turns.read ~config ~keeper_name ~now`:
  - seed 와 같은 꼬리 읽기(`read_tail`, 현재 파일과 `.1`, 파일마다 4 MiB·10,000줄)를 같이 쓴다.
  - 창은 서버가 `Keeper_turn_pulse.slot_start` 로 정한다. 지금 칸의 시작에서 47칸 앞까지다. 대시보드가 `since` 를 넘기지 않는다.
  - `outcome = error` 이고 `failure_cause` 를 읽은 줄만 고른다.
  - 돌려주는 줄: Keeper, `ts_unix`, `trace_id`·`turn_id`, cause, `provider_context` 의 실행 런타임 id, `error` 문장(표시용).
  - 돌려주는 개수:
    - `unreadableRows`: JSON 이나 `outcome`·`failure_cause` 를 읽지 못한 줄.
    - `failedRowsWithoutCause`: `outcome = error` 인데 `failure_cause` 가 없는 줄. 배포 전 줄이 여기 온다. 원인을 짐작해 채우지 않는다.
  - Keeper 마다 `knownSince` 를 돌려준다. 꼬리 한도에서 멈춰 창 앞쪽을 읽지 못했으면 그 시각이다. seed 의 `known_since` 와 같은 뜻이다.
- 쓰이지 않는 decisions feed 를 지운다. 부르는 곳이 `test/test_dashboard_k2_feeds.ml` 하나다.
  - `lib/dashboard/dashboard_http_keeper_feeds.ml:1060-1288` (`decision_log_read_error`, `decisions_observation`, `keeper_decisions_observation`, `keeper_decisions_json`)
  - `lib/dashboard/dashboard_http_keeper_feeds.mli:40-71`
  - `lib/dashboard/dashboard_http_keeper_snapshot.ml:549`, `.mli:43`
  - `lib/dashboard/dashboard_http_keeper.mli:46`
  - `lib/dashboard/dashboard_http_keeper_types.ml:80`, `:86-91` 와 `.mli:51`, `:62` (`keeper_decisions_dashboard_surface`, `keeper_decisions_retention_json`)
  - `test/test_dashboard_k2_feeds.ml`, `test/dune:1960`, `:2095`
  - `k2_feed_limit`·`decision_tail_max_bytes` 는 다른 feed 가 쓰면 남기고, 아니면 함께 지운다.

### 3.5 GraphQL 과 화면

- `Query.keeperFailedTurns(keepers: [String!]!)`: 창 시작, 줄 목록, `unreadableRows`, `failedRowsWithoutCause`, Keeper 별 `knownSince`, `hiddenKeepers` 를 돌려준다.
  - `cause` 는 enum `KeeperTurnFailureCause` 다. `KeeperToolFailureClass`(`lib/graphql_api.ml:14848`)와 같은 모양이다.
  - `hiddenKeepers` 는 요청했지만 호출자가 읽을 수 없는 Keeper 수다. 조용히 빼지 않는다.
- 권한 표에 `("Query", "keeperFailedTurns", Holds Masc_domain.CanReadState)` 를 더한다(`graphql_api.ml:127` 옆). `keeperToolCalls` 처럼 resolver 의 Keeper 별 read 판정이 보이는 Keeper 를 고른다.
- 대시보드:
  - `pulse/index.ts:641-645` 의 칩을 `<button>` 으로 바꾼다. 실패가 0 이면 지금처럼 칩이 없다.
  - 새 `pulse/pulse-failed-turns.ts` 가 패널을 그린다. 원인 개수 한 줄, 그 아래 줄 목록. 줄은 runtime trace 로 간다.
  - 칩 숫자와 목록 줄 수의 차이는 「기록 없는 실패 K」 한 줄로 적는다. `knownSince` 가 창 시작보다 늦은 Keeper 는 「N시부터」로 적는다.
  - 질의는 패널을 열 때만 보낸다. Pulse 첫 화면 질의는 그대로다.

## 4. 칩과 목록이 다를 수 있는 곳

숨기지 않고 적는다.

| 경우 | 칩 | 목록 | 이유 |
|---|---|---|---|
| 삼킨 cycle 예외 | 센다 | 없다 | `keeper_heartbeat_loop.ml:661-691` 이 row 를 쓰지 않는다 |
| finalize 전에 `last_execution` 이 없다 | 센다 | 없다 | `keeper_unified_turn.ml:923`, `:1286` 이 row 없이 돌아간다 |
| 배포 전 row | 재시작 뒤 센다 | `failedRowsWithoutCause` | hard cut |
| 해석 못 한 줄 | 세지 않는다 | `unreadableRows` | 엄격 해석 |
| 꼬리 한도에서 멈춤 | 거기까지만 센다 | 거기까지만, `knownSince` 로 | 파일마다 4 MiB·10,000줄 |
| 읽을 권한이 없는 Keeper | 칩은 묶음 전체 | `hiddenKeepers` | Keeper 별 read 판정 |
| 결정 기록을 쓰지 못한 직접 실행 실패 | 실시간 집계에만 남는다 | 없다 | 재시작하면 저장된 행만 복원한다 |

## 5. 범위 밖

- 구독 만료와 크레딧 부족을 타입으로 나누기. agent_core 가 공급자 문장 말고는 둘을 가르지 못한다. 필요하면 agent_core 분류(`Retry.classify_error`)를 따로 고친다.
- 삼킨 cycle 예외와 `last_execution` 이 없는 두 길에 decision row 쓰기.
- 직접 대화 실행 실패는 후속 변경 #65264에서 포함했다. `keeper_direct_turn_end.ml`에서 실행 오류로 끝난 경우에만 실패 또는 휴식을 기록한다. 같은 결정 기록을 읽는 모델 지표도 실패를 오류율에 반영한다. 승인 대기, 이관, 입력 재시작과 답변 전달 보류는 실행 실패에 더하지 않는다.
- 분류기 합치기. 원본은 쓰는 자리의 `Agent_core.Error.t` 하나다. 세 분류는 모두 그것에서 따로 나온 값이다.
  - terminal-code `wire`(`code_of_core_error`): 기록·로그 글자.
  - `failure_class`(`failure_class_of_core_error`): 재시도·운영 처리 판단.
  - `failure_cause`(이 RFC): 보이기. 다른 둘을 읽지 않고, 둘도 이것을 읽지 않는다. `internal_cause` 만 같이 쓴다.
- 알림·재시도·쉼 같은 행동 변화. 없다.

## 6. PR 나누기

gh stack 으로 쌓는다. 맨 아래만 main 이 base 다.

1. 서버 1a: `Keeper_decision_outcome.Rested`, `Keeper_turn_failure_cause`, decision row `failure_cause` 쓰기, §3.2 표의 reader 들.
2. 서버 1b: `Keeper_failed_turns` reader, `keeperFailedTurns` GraphQL·권한 행·`schema.graphql`, 쓰이지 않는 decisions feed 지우기.
3. 대시보드 2: Relay 산출물, 칩 버튼, `pulse-failed-turns.ts`.

## 7. 확인

새 기능마다 시험 하나다.

- 1a: 실패 턴이 `outcome = error` 와 원인을 쓰고, 쉰 턴이 `outcome = rested` 와 원인을 쓴다. seed 가 `rested` 줄을 쉼으로 센다. 알 수 없는 `failure_cause` 는 거절한다. `test_keeper_turn_pulse`, `test_keeper_terminal_reason_typed`.
- 1b: `keeperFailedTurns` 가 창 안의 `error` 줄만 돌려준다. 원인 없는 줄, 해석 못 한 줄, 읽을 수 없는 Keeper 를 각각 센다. `.1` 에 있는 줄도 읽는다. `test_graphql_api`.
- 대상 실행: `gh workflow run test.yml -R jeong-sik/masc --ref <branch> -f suite=test_keeper_turn_pulse,test_keeper_terminal_reason_typed,test_graphql_api`. 1a 는 모델 추론 지표 묶음의 기존 시험도 대상에 넣는다.
- 2: PR 의 `dashboard` 검사(relay:check, typecheck, check:unreached, oxlint, vitest related). 화면 문구·배치 시험은 만들지 않는다.
- 운영 확인: 배포 하루 뒤 reviewer 칩을 눌러, 원인 개수 합과 「기록 없는 실패」를 더한 값이 칩 숫자와 같은지 본다.

## 8. 위험

- 패널을 열면 묶음의 Keeper 마다 decisions.jsonl 과 `.1` 의 꼬리를 최대 4 MiB 씩 읽는다. 묶음이 크면 느리다. 첫 화면에서는 읽지 않고, 패널을 열 때만 읽는다.
- 원인 묶음이 운영 원인과 안 맞으면 한 칸이 너무 커진다. 1a 에서 12-18 로그의 원인과 맞춰 본다.
- 되돌리기가 비싸다. 옛 바이너리는 `"rested"` 를 모르는 `outcome` 으로 읽는다(`model_inference_metrics_entry.ml:247` `Invalid_outcome`).
  - 이 줄은 schema 위반으로 센다. 창 안에 한 줄만 있어도 모델 지표 읽기 전체가 `Decision_rows_invalid` 로 실패한다(`model_inference_metrics_reader.ml:189-193`).
  - 그래서 `modelsMetrics`·`runtimeMetrics` 와 Keeper 프롬프트의 lane 줄이 그동안 비어 있다.
  - 옛 seed 는 그 줄을 세지 않으므로 칩에서도 빠진다.
  - 쉼 줄이 창에서 나가면(최대 24시간) 돌아온다.
- 모델 추론 지표의 `error_turn` 수가 쉼만큼 줄어든다. 이전 날짜와 비교할 때 이 차이를 감안한다.
