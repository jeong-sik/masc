---
rfc: "a-failed-turn-writes-its-cause-where-the-pulse-counts-it"
title: "A Failed Turn Writes Its Cause Where the Pulse Counts It"
status: Draft
created: 2026-12-19
updated: 2026-12-19
author: vincent
related: []
---

# RFC a-failed-turn-writes-its-cause-where-the-pulse-counts-it: 실패한 턴은 Pulse 가 세는 자리에 원인을 적는다

## 0. 요약

2026-12-19 13시(KST) 운영 대시보드 Pulse 에서 reviewer 묶음은 24시간 동안 성공 527, 실패 696 이었다.
실패 수는 `✕ 696 fail` 칩 하나로만 보인다. 칩은 누를 수 없고, 어떤 턴이 왜 실패했는지 화면에서 갈 길이 없다.
그날 원인은 서버 로그를 훑어서 찾았다.

이 RFC 는 두 가지를 한다.

- 실패한 턴의 decision row 에 닫힌 원인(`failure_cause`)을 쓸 때 적는다.
- Pulse 칩을 누르면 그 묶음의 24시간 실패 턴 목록이 열린다. 원인별 개수, 그리고 Keeper · 시각 · 원인 줄이다.

새 Gate·상태·행동 유도 장치는 없다. 저장하는 사실은 쓰는 순간 이미 아는 원인 하나다. 나머지는 그 사실의 projection 이다.

## 1. 지금 (main `ab68092ca80`)

### 1.1 칩이 세는 것

| 단계 | 위치 | 하는 일 |
|---|---|---|
| 센다 (자율 턴) | `lib/keeper/keeper_heartbeat_loop_cycle.ml:206` | 턴이 `Error` 로 끝나면 `Turn_failed`. 쉼(`Turn_rested`)은 따로 센다 |
| 센다 (예외) | `lib/keeper/keeper_heartbeat_loop.ml:662-691` | 삼킨 cycle 예외를 `Turn_failed` 로 센다. decision row 는 쓰지 않는다 |
| 센다 (대화 턴) | `lib/keeper/keeper_unified_turn_success.ml:685-697` | 성공만 센다. 실패한 대화 요청은 decision row 를 쓰지 않는다(#49984) |
| 보관 | `lib/keeper/keeper_turn_pulse.ml:1-46` | 30분 칸마다 `ok`·`rested`·`failed` 개수만 메모리에 둔다. 턴 id 는 없다 |
| 재시작 뒤 | `keeper_turn_pulse.ml:263-269` | decisions.jsonl 의 `outcome` 이 `error` 인 `event=turn` 줄을 실패로 다시 센다 |
| 화면 | `dashboard/src/workspaces/pulse/index.ts:618-645` | 실패가 1 이상일 때 `group.failedTurnsInWindow` 를 `<span>` 으로 그린다. title 은 「성공 · 휴식 · 실패」 숫자뿐이다 |

### 1.2 실패 턴 기록이 아는 원인

실패한 자율 턴의 decision row 는 `lib/keeper/keeper_unified_turn.ml:1183` 에서 쓴다.
그 자리에는 `err : Agent_core.Error.t` 가 타입 그대로 있다.
그런데 row 에 남는 것은 두 가지 문자열이다.

- `terminal_reason` 의 `Agent_core_error { wire : string }` (`lib/keeper/keeper_turn_terminal_code.mli:32-40`). `Keeper_terminal_reason.code_of_core_error`(`lib/keeper_runtime/keeper_terminal_reason.ml:173`)가 만든 `api_error_server:502` 꼴이다.
- `error`: `Agent_core.Error.to_string` 문장(`keeper_unified_metrics_decision.ml:245`).

이미 있는 닫힌 분류 `failure_class`(`keeper_terminal_reason.ml:245-295`)는 너무 거칠다.
`PaymentRequired`, `InvalidRequest`, `ContextOverflow`, `ParseError`, `ProviderWireError` 가 모두 `Provider_runtime_failure Persistent` 한 칸이다.

### 1.3 12-18·12-19 에 실제로 본 원인

12-18 운영 로그(`system_log_2026-12-18.jsonl`)의 줄 수다. 턴 수가 아니다.

| 원인 | 로그 줄 | 지금 `Agent_core.Error.t` |
|---|---|---|
| 구독 만료 403 「plan has ended or a payment is past due」 | 9,494 | `Provider (AuthorizationError _)` (`lib/keeper/keeper_claude_code_runtime.ml:568-573`) |
| API 크레딧 부족 「credit balance is too low」 | 7,991 | `Api (InvalidRequest { reason = Unknown_invalid_request })` (`packages/agent_core/test/test_retry.ml:755-766`) |
| 추론 필드 이름 오류 `undeclared_reasoning_member` | 1,323 | 스트림 해석 실패. reason 문자열에만 이름이 있다 (`complete_stream_state.ml:1030-1036`) |
| 컨텍스트 초과 485k > 400k | 확인 필요 | `Api (ContextOverflow _)` |

구독 만료와 다른 403, 크레딧 부족과 다른 400 은 타입으로 나뉘지 않는다.
둘을 가르는 것은 공급자 문장뿐이다. 이 RFC 는 그 문장을 화면에 그대로 보여 주기만 한다. 문장으로 분류하지 않는다.

## 2. 결과

- Pulse 의 `✕ N fail` 칩은 버튼이다. 누르면 그 묶음의 24시간 실패 턴 목록이 열린다.
- 목록 위에는 원인별 개수가 있다. 예: 「권한 거절 412 · 잘못된 요청 201 · 응답 해석 실패 83」.
- 줄마다 Keeper, 시각, 원인, 실행한 런타임이 나온다. 줄을 누르면 그 턴의 runtime trace(`keeper-runtime-trace.ts`)가 열린다.
- 공급자 문장은 줄을 펼쳤을 때 원문으로 보인다. 구독 만료와 크레딧 부족은 여기서 읽는다.
- 칩 숫자와 목록 줄 수가 다르면 그 차이를 「기록 없는 실패 K」로 적는다. 0 으로 메우지 않는다.

## 3. 설계

### 3.1 producer: 쓸 때 원인을 정한다

새 모듈 `lib/keeper_runtime/keeper_turn_failure_cause.ml(i)` 에 닫힌 타입을 둔다.

```ocaml
type t =
  | Authorization_refused   (* AuthError, AuthorizationError, 계정·키 거절 *)
  | Payment_required        (* PaymentRequired, HardQuota *)
  | Rate_limited            (* RateLimited, RateLimit *)
  | Provider_unavailable    (* Overloaded, CapacityExhausted, ProviderUnavailable, ServerError *)
  | Context_overflow        (* ContextOverflow, InputCapacity *)
  | Invalid_request         (* InvalidRequest, NotFound *)
  | Response_unreadable     (* ParseError, ProviderWireError, UnknownVariant, EmptyCompletion *)
  | Provider_reported       (* ProviderReportedError, ProviderTerminal *)
  | Network                 (* NetworkError, Connect_failed, Timeout *)
  | Config_invalid          (* Config _, Provider InvalidConfig *)
  | Tool_or_agent           (* Agent _, Mcp _ *)
  | Internal                (* Serialization, Io, Orchestration, Media, Internal, Internal_carried *)

val of_core_error : Agent_core.Error.t -> t
val to_wire : t -> string
val of_wire : string -> t option
```

- `of_core_error` 는 `Agent_core.Error.t` 의 모든 생성자를 `_ ->` 없이 고른다. 안쪽 `api_error`·`provider_error` match 도 같다. agent_core 에 생성자가 늘면 컴파일이 멈춘다.
- 위 묶음은 시작안이다. 구현 PR 에서 생성자마다 실제 운영 원인과 맞춰 본다. 묶음을 바꿔도 이 RFC 의 구조는 같다.
- `of_wire` 는 `to_wire` 결과와 정확히 같을 때만 `Some` 이다.
- 문자열 `wire` 를 다시 읽어 나누지 않는다. 헌법 `closed_sum_over_string` 과 문자열 분류기 금지 때문이다. 원인은 타입이 손에 있는 쓰는 자리에서 정한다.

decision row 에 새 필드 하나를 쓴다.

```json
"failure": { "settled": "failed" | "rested", "cause": "<to_wire>" }
```

- 쓰는 곳은 `keeper_unified_turn.ml:1183` 하나다. `provider_rest` 가 있으면 `settled = rested`, 없으면 `failed` 다(`keeper_unified_turn.ml:1224-1234` 이 같은 값으로 `Turn_rested`·`Error` 를 고른다).
- 성공 row 에는 쓰지 않는다.

`settled` 를 두는 이유가 있다. 지금 쉰 턴도 `outcome = "error"` 로 기록된다(`keeper_unified_turn.ml:1190`, `Keeper_decision_outcome` 에 쉼이 없다).
그래서 칩은 쉼을 빼고 세는데, 재시작 뒤 다시 셀 때는 쉼을 실패로 센다. `settled` 가 그 차이를 row 에 남긴다.
`outcome` 의 어휘는 바꾸지 않는다. `model_inference_metrics_*` 등 여러 reader 가 그 값을 읽기 때문이다.

### 3.2 store

decisions.jsonl 그대로다. 새 파일이나 저장소는 없다.
hard cut 이다. 바뀌기 전에 쓴 row 는 `failure` 가 없고, 목록에 오르지 않는다. 그 row 를 위한 변환기·기본값은 만들지 않는다.
24시간 창이므로 배포 뒤 하루가 지나면 창 안의 row 는 모두 새 형식이다.

### 3.3 consumer: 읽는 쪽

- `Keeper_turn_pulse` seed(`keeper_turn_pulse.ml:263-269`): `failure.settled = rested` 인 row 를 `Turn_rested` 로 센다. `failure` 가 없는 row 는 지금처럼 `outcome` 만 읽는다. `failure` 가 있는데 해석이 안 되면 그 row 는 세지 않고, 읽지 못한 row 수에 더한다.
- 새 reader `Keeper_failed_turns.read ~base_path ~keeper_name ~since`: decisions.jsonl 꼬리에서 `event = turn` 이고 `failure.settled = failed` 인 row 만 고른다. 꼬리 읽기는 `Keeper_turn_pulse` 의 것(`seed_tail_max_bytes`, `seed_tail_max_lines`)을 같이 쓴다.
  - 돌려주는 줄: Keeper, `ts_unix`, `trace_id`·`turn_id`, cause, `provider_context` 의 실행 런타임 id, `error` 문장(표시용).
  - 돌려주는 개수: 해석 못 한 row 수.
- 쓰이지 않는 `Dashboard_http_keeper_feeds.keeper_decisions_observation`·`keeper_decisions_json`(`lib/dashboard/dashboard_http_keeper_feeds.ml:1070-1288`)은 지운다. 부르는 곳이 `test/test_dashboard_k2_feeds.ml` 하나다. 그 시험도 함께 지운다.

### 3.4 caller: GraphQL 과 화면

- `Query.keeperFailedTurns(keepers: [String!]!, since: Float!)`: 줄 목록과 `unreadableRows` 를 돌려준다. `cause` 는 enum `KeeperTurnFailureCause` 다. `KeeperToolFailureClass`(`lib/graphql_api.ml:14848`)와 같은 모양이다.
- 권한 표에 `("Query", "keeperFailedTurns", Holds Masc_domain.CanReadState)` 를 더한다(`graphql_api.ml:127` 옆). `keeperToolCalls` 처럼 resolver 의 Keeper 별 read 판정이 보이는 Keeper 를 고른다.
- 대시보드:
  - `pulse/index.ts:641-645` 의 칩을 `<button>` 으로 바꾼다. 실패가 0 이면 지금처럼 칩이 없다.
  - 새 `pulse/pulse-failed-turns.ts` 가 패널을 그린다. 원인 개수 한 줄, 그 아래 줄 목록. 줄은 runtime trace 로 간다.
  - 칩 숫자와 목록 줄 수의 차이는 「기록 없는 실패 K」 한 줄로 적는다.
  - 질의는 패널을 열 때만 보낸다. Pulse 첫 화면 질의는 그대로다.

## 4. 칩과 목록이 다를 수 있는 곳

숨기지 않고 적는다.

| 경우 | 칩 | 목록 | 이유 |
|---|---|---|---|
| 삼킨 cycle 예외 | 센다 | 없다 | `keeper_heartbeat_loop.ml:662-691` 이 row 를 쓰지 않는다 |
| 배포 전 row | 재시작 뒤 센다 | 없다 | hard cut |
| 해석 못 한 `failure` | 세지 않는다 | `unreadableRows` 로만 | 엄격 해석 |
| 실패한 대화 요청 | 세지 않는다 | 없다 | #49984, 바뀌지 않는다 |

## 5. 범위 밖

- 구독 만료와 크레딧 부족을 타입으로 나누기. agent_core 가 공급자 문장 말고는 둘을 가르지 못한다. 필요하면 agent_core 분류(`Retry.classify_error`)를 따로 고친다.
- 삼킨 cycle 예외에 decision row 쓰기.
- 실패한 대화 요청을 칩에 세기.
- `failure_class` 와 `failure_cause` 합치기. `failure_class` 는 재시도·운영 처리 판단용이고, 이 RFC 는 보이기만 한다.
- 알림·재시도·쉼 같은 행동 변화. 없다.

## 6. PR 나누기

gh stack 으로 쌓는다. 맨 아래만 main 이 base 다.

1. 서버 1a: `Keeper_turn_failure_cause`, decision row `failure` 쓰기, pulse seed 의 `rested` 읽기.
2. 서버 1b: `Keeper_failed_turns` reader, `keeperFailedTurns` GraphQL·권한 행·`schema.graphql`, 쓰이지 않는 decisions feed 지우기.
3. 대시보드 2: Relay 산출물, 칩 버튼, `pulse-failed-turns.ts`.

## 7. 확인

새 기능마다 시험 하나다.

- 1a: 실패 턴 하나가 `failure.settled = failed` 와 원인을 쓰고, 쉰 턴이 `rested` 를 쓴다. seed 가 쉰 row 를 쉼으로 센다. 알 수 없는 `cause` 는 거절한다. `test_keeper_turn_pulse`, `test_keeper_terminal_reason_typed`.
- 1b: `keeperFailedTurns` 가 `failed` 줄만 돌려주고, 해석 못 한 row 를 `unreadableRows` 로 센다. 읽을 수 없는 Keeper 는 빠진다. `test_graphql_api`.
- 대상 실행: `gh workflow run test.yml -R jeong-sik/masc --ref <branch> -f suite=test_keeper_turn_pulse,test_keeper_terminal_reason_typed,test_graphql_api -f minimal=true`.
- 2: PR 의 `dashboard` 검사(relay:check, typecheck, check:unreached, oxlint, vitest related). 화면 문구·배치 시험은 만들지 않는다.
- 운영 확인: 배포 하루 뒤 reviewer 칩을 눌러 원인 개수 합 + 「기록 없는 실패」가 칩 숫자와 같은지 본다.

## 8. 위험

- 패널을 열면 묶음의 Keeper 마다 decisions.jsonl 꼬리를 최대 4 MiB 읽는다. 묶음이 크면 느리다. 첫 화면에서는 읽지 않고, 패널을 열 때만 읽는다.
- 원인 묶음이 운영 원인과 안 맞으면 한 칸이 너무 커진다. 1a 에서 12-18 로그의 원인과 맞춰 본다.
- 옛 바이너리로 되돌리면 옛 reader 는 `failure` 를 모르는 필드로 지나친다. seed 는 쉰 row 를 다시 실패로 센다(지금과 같다).
