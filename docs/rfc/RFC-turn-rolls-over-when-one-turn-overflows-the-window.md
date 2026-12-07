---
rfc: "turn-rolls-over-when-one-turn-overflows-the-window"
title: "턴 하나가 선언 창을 넘으면 도구 왕복 경계에서 다음 턴으로 넘긴다"
status: Draft
created: 2026-12-08
updated: 2026-12-08
author: claude
supersedes: []
superseded_by: null
related: ["tool-results-age-out-of-context", "keeper-context-window-in-tokens", "librarian-lifecycle", "0521", "a-turn-closes-at-a-typed-end"]
---

# RFC: 턴 하나가 선언 창을 넘으면 도구 왕복 경계에서 다음 턴으로 넘긴다

이슈 #52357 의 남은 부분을 고치는 설계다. 코드 위치는 main `c3146d0e23f` 기준이다. 이 문서는 코드를 바꾸지 않는다.

이 RFC 는 2026-11-24 결정의 I(턴 넘기기, task-4041)를 Agent Core 레인에 넣는 구체 설계다. 그 결정은 RFC-tool-results-age-out-of-context 의 「긴 턴은 선언 한도에서 넘긴다」 절에 있다. 그 절이 적은 「넣기 전에 막을 것」 넷을 여기서 규칙으로 바꾼다.

## 0. 요약

- 바인딩의 `max-context` 는 Agent Core 요청의 입력 한도가 된다. 선언 창에서 예약 출력을 뺀 값이다.
- #57685 뒤에도 이 한도를 넘는 길이 셋 남았다(이슈 「남은 것 (12-07 갱신)」).
  1. 턴 하나가 혼자 한도를 넘는다. 창이 이미 턴 경계에서 열려 있으면 옮길 자리가 없다.
  2. 한도를 처음 넘는 요청은 provider 로 나간다. 넘은 것은 그 요청의 응답에서야 안다.
  3. 재시작했거나 후보가 바뀌면 장부(ledger)가 없다. 그 턴의 첫 요청은 신호 없이 나간다.
- #57685 배포 뒤 5시간 동안 GLM 바인딩 A 의 한도 초과 요청은 38건이다. 그중 35건이 1번 길이다. 한 턴이 400,192 에서 558,216 토큰까지 자랐다(§1.3).
- 제안한다.
  - **넘김.** 도구 왕복이 끝난 경계에서, 방금 응답한 요청을 provider 가 센 입력이 한도를 넘었으면 턴을 닫는다(R3).
  - **이어 가기 턴.** 다음 cycle 이 곧바로 돈다. 새 턴은 지금 있는 턴 시작 규칙으로 줄어든다(R4).
  - 넘긴 사실은 턴 로그 `Closed` 의 끝 이유 `Rolled_over` 로 남는다. 재시작 뒤에도 이어 가기 턴이 그 표지를 읽는다(D4).
  - 모델이 아직 읽지 않은 마지막 왕복은 이어 가기 턴의 것이다. 원문으로 실리고 창 이동이 건드리지 않는다(R5, D3).
  - 닫힌 턴이 받은 입력은 이어 가기 턴이 다시 받는다(R6).
  - #57685 의 턴 중간 창 옮기기는 지운다. 한도를 넘는 일은 넘김 하나가 맡는다(D5).
- 2번과 3번 길은 막지 않고 잰다(D6, D7).
  - 둘 다 한 번에 넘는 요청이 하나다. #52357 의 닫는 조건이 그 하나를 뺀다.
  - 막으려면 로컬 추정이나 틀릴 수 있는 예측이 필요하다.
- 새 저장소·설정 키·숫자는 없다. durable 한 새 값은 턴 로그 끝 이유 하나다(§3.1). 넘긴 턴의 끝 쓰기 순서와 그 사이에서 죽었을 때는 §3.2 에 있다.
- D1~D8 은 운영자가 12-08 에 정했다(§4).

## 1. 일어난 일

### 1.1 측정 방법

- cost 원장 `<base-path>/.masc/costs/2026-12/{01..07}.jsonl` 을 읽었다. 원장은 고치지 않았다.
- `usage_scope = per_request` 줄만 셌다. `input_tokens` 는 캐시를 포함한 프롬프트 전체다.
- 턴은 `(agent, keeper_turn_id, routing_run_id)` 로 묶었다. 턴 안은 `agent_core_turn_ordinal` 순서다.
- 한도는 400,000 이다.
  - 두 바인딩 모두 Keeper 로그의 창 옮김 줄이 `input_limit=400000` 을 적는다(A 는 12-07, B 는 12-06).
- 구간은 둘이다.
  - 병합 전: 12-01 00:00Z ~ 12-07 06:48Z (#57685 병합 시각).
  - 배포 뒤: 12-07 10:00Z ~ 15:12Z.
  - 배포 시각은 모른다. 새 로그 문구 `opens_turn=false` 가 처음 보인 09:57Z 뒤만 셌다.
- 바인딩 이름과 Keeper 이름은 적지 않는다. 바인딩은 GLM A, GLM B 로 부른다.
- 스크립트는 부록에 있다.

### 1.2 넘은 요청의 갈래

| 구간 | 바인딩 | 요청 | 한도 초과 | 넘은 채 연 턴의 첫 요청 | 그 턴의 뒤 요청 | 턴 안에서 처음 넘은 요청 | 처음 넘은 뒤 요청 |
|---|---|---|---|---|---|---|---|
| 병합 전 | A | 21,358 | 1,361 | 65 | 487 | 57 | 752 |
| 병합 전 | B | 8,101 | 842 | 26 | 643 | 22 | 151 |
| 배포 뒤 | A | 1,665 | 38 | 2 | 0 | 1 | 35 |
| 배포 뒤 | B | 579 | 0 | 0 | 0 | 0 | 0 |

- 오른쪽 네 칸의 합이 「한도 초과」와 같다.
- 「턴 안에서 처음 넘은 요청」이 2번 길이다. 넘은 양은 이렇다.
  - A: p50 1,413, p90 5,442, 최대 146,647 토큰.
  - B: p50 1,878, p90 3,572, 최대 3,800 토큰.
- 「넘은 채 연 턴의 첫 요청」에 3번 길이 들어 있다. 재시작·후보 바뀜과 다른 까닭은 원장으로 가르지 못했다(§9).
- 「처음 넘은 뒤 요청」과 「그 턴의 뒤 요청」은 턴이 넘은 채 계속 자란 요청이다. #57685 는 옮길 자리가 있는 경우를 고쳤다. 남은 35건은 1번 길이다.
- 12-01 ~ 12-07 의 한도 초과 2,242줄은 모두 `source = auto_trajectory` 다. 채팅 요청에 답하는 직접 턴은 없었다(D8).

### 1.3 #57685 뒤에도 남은 턴

배포 뒤 A 의 35건은 한 턴에서 나왔다. 요청 151개이고 10:00Z ~ 11:29Z 에 돌았다.

- 129,901 토큰에서 시작해 도구 왕복마다 자랐다.
- 400,192 에서 한도를 192 넘었다.
- 11:07:40Z 에 턴 중간 창 옮기기가 돌았다(`opens_turn=false peak_tokens=400192`).
  - 창은 atom 11317 에서 11352 로 35 atom 옮겼다. 턴 경계까지가 그만큼이었다.
  - 같은 초에 압축 anchor 가 커밋됐다(`anchored compaction committed`).
- 다음 요청은 483,099 였다. 82,907 토큰 커졌다.
- 그 뒤로는 옮길 자리가 없었다. 턴은 558,216 까지 자랐다. 한도의 1.40배다.
- 요청이 커진 까닭이 anchor 인지는 확인하지 못했다(§9).

같은 날 다른 두 번은 옮길 자리가 있었다.

| 시각 | 옮기기 전 count | 옮긴 atom | 다음 요청 |
|---|---|---|---|
| 11:35:15Z | 494,539 | 146 | 194,831 |
| 13:42:45Z | 479,691 | 137 | 211,920 |

### 1.4 먼저 있는 결정

- 2026-11-24 결정: J(끝난 턴 결과를 마커로)를 먼저, I(턴 넘기기)를 직접 HTTP 부터 넣는다. I 는 task-4041, 공식 클라이언트·ACP 는 task-4042 다.
- 그 결정은 11-17 절의 「입력량을 기준으로 턴을 중단하지 않는다」를 바꿨다. 기준은 선언 한도 하나다.
- 2026-12-07 사용자 결정(이슈 #52357 댓글): TOML 의 선언 창이 Agent Core 요청을 묶지 않는 것은 고장이다.
- #57685 는 「I 가 들어오면 턴 중간 길을 지운다」고 두 RFC 에 적었다.
  - RFC-keeper-context-window-in-tokens §10.5.
  - RFC-librarian-lifecycle §7 (나).
- RFC-a-turn-closes-at-a-typed-end 의 결정(운영자, 11-16)은 「턴은 모델이 typed 로 알린 끝에서 닫힌다. 시간이나 라운드 수로 끊지 않는다」다.
  - 넘김은 시간이나 라운드 수로 끊지 않는다. 선언 한도 하나로 닫는다. 11-24 결정 I 가 이 기준을 허용했다.
  - 넘김은 모델의 끝을 대신하지 않는다. 일은 다음 턴에서 이어진다.
  - 같은 경계에서 끝 행동(`keeper_turn_end`)과 만나면 끝 행동이 이긴다(R3). 그 RFC 의 §4.1 표에도 같은 행을 적었다.

## 2. 지금 동작

### 2.1 한도와 크기 신호

1. **한도.** `input_limit_of_runtime`(`lib/keeper/keeper_turn_driver_try_provider.ml:1355`)이 바인딩 선언에서 `Llm_provider.Input_budget` 을 만든다. 선언이 없으면 `None` 이고 신호도 없다.
2. **장부.** `Keeper_model_input_ledger` 는 요청마다 실은 atom 범위와 provider count 를 적는다.
   - AfterTurn hook 에서 갱신한다(`keeper_turn_driver_try_provider.ml:3503`, `:3563`). 도구 실행보다 앞이다.
   - 프로세스 메모리이고 (keeper, runtime) 마다 따로다(`keeper_model_input_ledger.mli:58`).
3. **신호.** 요청마다 `opens_turn` 으로 갈린다(`:2616`).
   - 턴 첫 요청은 `past_max_context`(`:1425`)를 읽는다. 다음 턴이 앞 턴에서 이어받을 count 에 가장 큰 턴 성장을 더한 값(`next_turn_peak`)이 한도를 넘으면 창을 옮긴다. 그 값을 모르면 마지막 count 만 본다.
   - 턴 중간 요청은 `past_max_context_in_turn`(`:1459`, #57685)을 읽는다. 앞 요청의 count 가 한도를 넘으면 창을 옮긴다.
   - 둘 다 `window_past_input_limit`(`:1389`)를 부른다. 옮기는 자리는 창보다 뒤의 Librarian 지점, 없으면 턴 경계다.
   - 창이 턴 경계나 그 뒤에서 열려 있으면 `None` 이다. 턴 안으로는 옮기지 않는다(RFC-librarian-lifecycle §4.10 규칙 7).
4. 옮기면 `Explicit_hard_limit` 압축 anchor 를 커밋한다. anchor 가 실리는 조건은 `anchor_rides`(`:1639`)가 정한다.
5. 다음 요청 예측(`keeper_next_request_forecast.ml:506` `first_request`)이 같은 두 함수를 부른다.

### 2.2 턴이 도구 경계에서 멈추는 길

- Agent Core `Advanced.run_blocks_detailed` 는 도구 실행과 checkpoint 저장이 끝난 뒤 `on_tool_boundary` 를 부른다(`packages/agent_core/lib/agent/agent.mli:468-532`).
  - 답이 `Yield` 면 provider 루프를 멈추고 `Yielded` 를 돌려준다.
  - 문서는 이것이 turn·time·cost 예산을 쓰거나 강제하지 않는다고 적는다.
- Keeper 는 이 자리에 `cooperative_yield_probe` 를 넘긴다(`lib/keeper/keeper_agent_run.ml:1564`).
  - 지금 Yield 사유는 둘이다(`lib/runtime/runtime_agent.ml:48`). `Durable_stimulus_waiting` 과 `Terminal_tool_completed` 다.
  - 사유는 `lib/keeper/keeper_tool_terminal_boundary.ml` 이 고른다. 미룬 도구 결과와 영수증 대기가 `Durable_stimulus_waiting` 이다.
- `Durable_stimulus_waiting` 은 `stop_reason = Yielded_to_durable_stimulus` 가 된다(`runtime_agent.ml:1317`). 이 생성자는 `lib/` 의 20개 파일, 35줄에 나온다(정의 포함).
- 턴 도중의 저장은 메시지를 열어 둔다(`Turn_continues`). 턴의 끝 저장은 열린 메시지를 모두 닫는다(`Turn_closes`).
  - `Keeper_turn_checkpoint.save_closing`(`lib/keeper/keeper_turn_checkpoint.ml:79`)을 `keeper_agent_run_finalize_response.ml:277` 이 부른다.
  - 두 값은 `Checkpoint_objects.boundary`(`packages/agent_core/lib/checkpoint_objects.mli:112`)다.
  - 그래서 다음 턴의 경계는 이 턴 뒤에 선다. 경계는 턴 로그 꼬리에서 읽는다(`turn_starts`, `keeper_turn_driver_try_provider.ml:96`).
- 하트비트는 checkpoint 로 끝난 cycle 의 입력을 둘로 나눈다(`lib/keeper/keeper_heartbeat_loop.ml:714`, `:774`).
  - `Attention_delivered`: Board_attention, Board_signal, Board_routing_pending, Hitl_resolved, Bootstrap. ack 한다.
  - `Preserve_and_rotate`: 나머지. 다음 턴을 위해 남긴다.
- checkpoint 로 끝난 cycle 은 cadence 만큼 쉰다(`keeper_heartbeat_loop.ml:2133` 주석). 진전 없는 턴을 바로 되풀이하지 않으려는 것이다.

### 2.3 끝난 턴이 다음 턴에 실리는 모양

- 끝난 턴의 도구 결과는 다음 턴 첫 요청부터 마커로 간다(J).
  - `keeper_model_input_demotion.mli` 머리 주석과 `finished_turn_for_ledger`(`keeper_turn_driver_try_provider.ml:774`)다.
  - reader 도구가 없는 Keeper 는 원문 그대로 보낸다.
- 규칙 7: 시작점은 이번 턴의 경계보다 뒤로 가지 않는다. 그래서 이번 턴의 atom 은 늘 실린다.
- 채팅 작업의 턴은 저장한 메시지를 열어 둔다(`note_resumable_operation`, `keeper_turn_log_turn.mli:62`, #55350).
  - 이어 가는 턴의 경계가 그 입력 앞에 서게 하려는 것이다.
  - 턴 로그의 mark 는 닫힌 메시지만 센다(`keeper_turn_log.mli` 의 `mark.closed_messages`).
  - D3 이 같은 모양을 쓴다.

### 2.4 왜 셋이 남았나

1. 창이 턴 경계에서 열려 있으면 `window_past_input_limit` 이 옮길 자리가 없다. 턴은 provider 가 받는 데까지 자란다. §1.3 의 턴이다.
2. 두 신호 모두 이미 응답한 요청의 count 를 읽는다. 넘은 요청은 이미 나갔다.
3. 장부는 프로세스 메모리다.
   - 재시작하면 빈다. 후보가 바뀌면 그 후보의 장부가 없다.
   - `past_max_context` 는 장부가 없으면 `None` 이다.
   - 첫 요청의 시작점은 가장 새 턴 기록이 응답과 묶은 범위다(`Keeper_carried_front.read_seed`, `keeper_carried_front.mli:254`). 그 범위가 한도를 넘는지는 보지 않는다.

## 3. 규칙

- **R1. 한도는 하나다.** 바인딩 `max-context` 에서 예약 출력을 뺀 입력 한도(`Input_budget`)다.
  - 새 숫자·비율·설정 키를 두지 않는다.
  - 선언이 없으면 넘김도 없다.
- **R2. 판정 값은 provider 가 센 `input_tokens` 하나다.**
  - 로컬에서 토큰을 짐작하지 않는다.
  - count 가 없으면 넘기지 않는다.
- **R3. 넘김.** Agent Core 도구 경계(`on_tool_boundary`)에서 둘이 다 참이면 턴을 닫는다.
  - 기존 판단(`tool_boundary_state`)이 `Continue` 다.
  - 방금 응답한 요청의 count 가 입력 한도를 넘었다.
  - 도구 결과와 checkpoint 가 저장된 뒤다. 효과가 끝나지 않은 호출 중간에서는 닫지 않는다(11-24 막을 것 4).
  - 미룬 결과·종단 도구·영수증 대기가 먼저다. 그 턴은 지금처럼 끝나고, 다음 턴 첫 요청의 크기 신호가 줄인다.
  - 도구 없는 마지막 응답이 한도를 넘었으면 턴은 그냥 끝난다. 다음 턴의 크기 신호가 줄인다.
  - 끝 행동(`keeper_turn_end`, RFC-a-turn-closes-at-a-typed-end §4.1)이 성공한 batch 면 넘기지 않는다. 그 턴은 무도구 정상 끝과 같게 닫힌다. 다음 턴 첫 요청의 크기 신호가 줄인다. 끝 행동은 아직 구현 전이고, 어느 쪽이 먼저 들어와도 이 규칙은 같다.
  - 넘기는 턴은 하트비트 cycle 이 연 Keeper 턴이다(D8). 검증 run(`Completion_review`)은 넘기지 않는다.
- **R4. 이어 가기 턴.** 닫은 뒤 다음 cycle 이 곧바로 돈다(D4).
  - 재시작했으면 곧바로 돌지는 않는다. 남긴 입력이 다음 cycle 을 깨우고, 남긴 입력이 없으면 cadence 가 깨운다. 그 턴도 D4 표지를 읽는다.
  - 그 턴은 새 턴이다. 턴 문맥 메시지(recall·briefing·clock)를 다시 싣는다.
  - 첫 요청은 지금 턴 시작 규칙을 그대로 쓴다. 끝난 턴 결과 마커(J), 크기 신호(`past_max_context`), Librarian 지점, 턴 경계다.
- **R5. 읽지 않은 왕복은 이어 가기 턴의 것이다.** 닫는 경계는 모델이 아직 읽지 않은 마지막 도구 왕복 앞이다(D3).
  - 그 왕복의 결과는 이번 턴 결과라서 원문으로 간다.
  - 규칙 7 이 창 이동을 그 앞에서 멈춘다.
- **R6. 입력은 넘기지 않고 남긴다.** 닫힌 턴이 받은 입력 묶음은 하나도 ack 하지 않는다(11-24 막을 것 2).
  - 이어 가기 턴이 같은 묶음을 다시 받는다.
  - 이어 가기 턴이 끝나면 지금처럼 ack 한다.
- **R7. 되풀이하지 않는다.** 넘김을 잇는 턴(D4 표지)이 첫 요청부터 한도를 넘고, 그 첫 요청이 장부를 읽고 열렸으면 다시 넘기지 않는다(11-24 막을 것 3).
  - 턴 시작 규칙이 줄일 만큼 줄였는데도 넘는다는 뜻이다. 다시 넘겨도 같은 크기로 열린다.
  - 첫 요청에 장부가 없었으면(재시작, 후보 바뀜) 크기 신호가 돌지 않았다. 그 턴은 첫 도구 경계에서 한 번 더 넘긴다(D7). 다음 이어 가기 턴은 장부가 있다. 그래서 재시작이나 후보 바뀜 한 번에 더 넘기는 일은 많아야 한 번이다.
  - 횟수나 시간은 세지 않는다. 표지 하나, 첫 요청에 장부가 있었는가 하나, count 하나만 본다.
  - 두 사실은 그 턴의 첫 요청을 조립할 때 한 번 읽어 attempt 상태에 둔다. probe 는 그 값을 본다.
- **R8. 넘김 하나가 맡는다.** 턴 중간 창 옮기기(#57685)는 지운다(D5).
- **R9. 운영자는 로그 한 줄, 턴 지표 라벨, 턴 로그 끝 이유로 본다.**
  - 로그: `turn rolled over at input limit runtime=… peak_tokens=… input_limit=…`.
  - 턴 지표(`Keeper_metrics.Turns`)의 `outcome` 라벨에 `rolled_over` 를 더한다.
  - 턴 로그 `Closed` 의 `outcome` 이 `rolled_over` 다(D4).
  - 새 저장소는 두지 않는다.

constitution 과 맞춰 본다.

- `budget_gate` 는 누적 turn·time·token·cost 숫자로 행동을 막는 게이트를 금지한다.
  - 넘김은 누적 값이 아니라 요청 하나의 크기를 본다.
  - 넘김은 일을 막지 않는다. 일은 다음 턴에서 이어진다.
  - 한도는 운영자가 TOML 에 적은 자원 경계다. 이 항목이 금지 대상에서 뺀 것이다.
- `magic_number`: 비교 대상은 선언값 하나다. 지어낸 숫자가 없다.
- `<gates>`: 넘김은 상태를 막는 Gate 가 아니다. 턴을 나눌 뿐이다.
- `success_bar` 의 「TOML 이 올바르게 반영된다」와 「Runtime Failover 가 자연스럽다」가 이 RFC 의 목표다.

### 3.1 무엇이 durable truth 인가

| 사실 | 저장소 | 이 RFC 가 바꾸는 것 |
|---|---|---|
| 대화 이력과 열린·닫힌 메시지 | Agent Core checkpoint head | 넘긴 턴의 끝 저장이 마지막 왕복 앞까지만 닫는다(D3). 저장 형식은 그대로다. |
| 턴 단위와 경계 | 턴 로그 `Opened`·`Closed` 의 mark | `Closed` 의 mark 가 마지막 왕복 앞에 선다. 넘긴 턴의 `Closed.outcome` 은 `Rolled_over` 다(D4). |
| 받은 입력 | Keeper event queue | 넘김에서 ack 하지 않는다(R6). |
| 응답과 묶은 범위와 count | 턴 기록(`Turn_record`) | 없다. |
| 요청마다 count | cost 원장 | 없다. 측정에만 쓴다. |
| 장부 | 프로세스 메모리 | 판정에 읽는다. durable 이 아니다. |

새 값과 꼭 필요한 까닭은 이렇다.

- **`cooperative_yield_reason.Input_limit_passed`, `stop_reason.Rolled_over`**(메모리, D2).
  - `Yielded_to_durable_stimulus` 로 부르면 하트비트가 Board attention 을 ack 한다(§2.2). 막을 것 2가 깨진다.
  - 그 cycle 은 cadence 만큼 쉰다. 「바로 이어 간다」가 깨진다.
  - 그 생성자는 20개 파일에 나온다. 새 생성자면 컴파일러가 match 를 모두 짚는다.
- **`Checkpoint_objects.boundary` 의 새 값 하나**(D3). 앞부분만 닫는 save 다.
  - 저장된 head 의 모양은 지금과 같다. 앞에 닫힌 묶음, 뒤에 열린 메시지다.
  - checkpoint 파일 형식은 그대로다.
- **턴 로그 `Closed.outcome` 의 `Rolled_over`**(durable, D4). 「이어 가는 턴」 표지다.
  - 재시작해도 남는다. 재시작 뒤 이어 가기 턴도 typed 한 줄을 싣고 R7 을 지킨다.
  - 새 store 도, 새 쓰기도 없다. 넘긴 턴이 원래 쓰는 `Closed` 줄 하나에 실린다. 그래서 표지와 `Closed` 사이에 죽는 틈이 없다(§3.2).
  - `outcome` 은 이미 끝 저장이 정하는 값을 적는다(`Save_failed`, `Stale_save`). 마지막 왕복을 열어 둔 끝 저장도 같은 종류라 `Completed` 와 가른다.
  - 저장 모양이 바뀐다. hard cut 과 되돌릴 때 지울 경로는 §5 에 있다.
- **하트비트 cycle 결과의 `Rolled_over`**(메모리, D4).
  - 같은 프로세스에서 cadence 를 쉬지 않게 하는 신호일 뿐이다. 표지가 아니다.
  - 재시작하면 사라진다. 잃는 것은 「곧바로」 하나다.

### 3.2 넘긴 턴의 끝 쓰기 순서

넘긴 턴의 끝은 durable 쓰기 셋이다. 지금 코드가 이 순서를 이미 지킨다. 이 RFC 는 쓰기를 더하지 않고 값만 바꾼다.

1. **W1. 끝 저장.** 마지막 왕복 앞까지만 닫는다(D3).
   - `keeper_agent_run_finalize_response.ml:191` 이 `Keeper_turn_checkpoint.save_closing`(`keeper_turn_checkpoint.ml:79`)을 부른다.
   - 결과는 `Keeper_turn_log_turn.note_closing_save`(`keeper_agent_run_finalize_response.ml:277`)로 턴에 알린다. 이것은 메모리다.
2. **W2. 턴 로그 `Closed { outcome = Rolled_over }`.** 표지와 같은 줄이다.
   - `Keeper_turn_log_turn.around`(`keeper_turn_log_turn.ml:301`)가 몸체가 돌아온 뒤 `finish`(`:284`) → `write_end`(`:253`)로 쓴다.
   - 끝 이유는 `ending`(`:41`)이 W1 의 결과와 몸체의 끝으로 정한다.
3. **W3. 하트비트 cycle 끝.**
   - 입력은 ack 하지 않는다. `Batch_no_action` 이다(`keeper_heartbeat_loop.ml:1633-1692`).
   - HITL continuation 도 정산하지 않는다(`Continuation_unsettled`, `:827`).
   - 쓰는 것은 증거뿐이다. 턴 pulse(`keeper_heartbeat_loop_cycle.ml:138`)와 끝난 턴 reaction(`keeper_heartbeat_loop.ml:1598`)이다. 이어 가기와 상관없다.

W1 보다 앞에는 Agent Core 의 도구 경계 저장이 있다(`Turn_continues`, `keeper_turn_checkpoint.ml:82`). 이 턴의 메시지를 모두 열어 둔다.

| 멈춘 자리 | 그 뒤 턴 로그를 맞추는 쪽 | 다음 턴의 `turn_starts` 경계 | 열린 왕복을 닫는 쪽 | 표지 |
|---|---|---|---|---|
| 죽음: W1 전 | 프로세스 시작. 열린 `Opened` 가 있어 head 의 열린 메시지를 모두 닫고 `Closed { Process_exited }` 를 쓴다. | head 의 마지막 메시지 뒤 | 프로세스 시작 | 없다 |
| 죽음: W1 뒤, W2 전 | 위와 같다. 앞부분은 W1 이 닫았고 마지막 왕복만 프로세스 시작이 닫는다. | 마지막 왕복 뒤 | 프로세스 시작 | 없다 |
| W2 append 실패(프로세스는 산다) | 다음 admission. `Closed { Close_missing }` 를 먼저 쓰고, 열린 메시지는 두고 간다. | 마지막 왕복 앞 | 다음 턴의 끝 저장 | 없다 |
| 죽음: W2 뒤, W3 끝까지 | 프로세스 시작. 열린 `Opened` 가 없어 head 를 두고 간다. | 마지막 왕복 앞 | 이어 가기 턴의 끝 저장 | 있다 |
| 죽음: W3 뒤, 이어 가기 턴의 `Opened` 전 | 위와 같다. | 마지막 왕복 앞 | 이어 가기 턴의 끝 저장 | 있다 |
| 죽음: 이어 가기 턴 도중 | 프로세스 시작. 첫 줄과 같다. | 이어 가기 턴의 마지막 메시지 뒤 | 프로세스 시작 | 없다 |

- 근거.
  - 프로세스 시작: `keeper_turn_log_process_start.mli:8-16`, `keeper_turn_log_writer.ml:131`. 열린 메시지를 닫는 save 는 `Keeper_turn_log_closing.close_open`(`keeper_turn_log_closing.mli:33`)이다.
  - admission 이 닫지 못한 턴을 닫는다: `keeper_turn_log_writer.ml:121`. 「An admission leaves the head's open messages to its turn」(`keeper_turn_log_writer.mli:67`).
  - 경계는 마지막 단위를 끝낸 줄의 mark 다(`turn_starts`, `keeper_turn_driver_try_provider.ml:96`). `Opened` 는 경계를 옮기지 않는다.
- 표지와 `Closed` 는 한 줄이다. 「`Closed` 는 있는데 표지가 없다」나 그 반대는 생기지 않는다.
- 첫 두 줄은 지금 턴 도중에 죽을 때와 같다. 이 RFC 가 새로 여는 틈이 아니다.
  - 마지막 왕복은 끝난 턴의 것이 되어 다음 턴에 마커로 간다(J). 모델은 reader 도구로 다시 읽는다.
  - 입력은 ack 되지 않았다. 다음 턴이 표지 없이 다시 받는다.
  - W1 과 W2 사이에는 모델 호출도 도구 실행도 없다. save 가 돌아오고 줄 하나를 붙이는 사이다.
- W2 append 실패는 지금도 세는 실패다(`TurnLogAppendFailures`, `keeper_turn_log_turn.ml:168`). 표지만 잃는다. 마지막 왕복은 다음 턴이 원문으로 받는다.
- 순서를 바꾸지 않는다. W2 를 W1 보다 먼저 쓰면 그 줄은 앞부분을 그 턴의 것으로 부르지 못한다.
  - 앞부분이 아직 열려 있기 때문이다(`keeper_turn_log_turn.ml:277` 주석).
  - 그러면 다음 턴의 경계가 넘긴 턴 앞에 선다. 규칙 7 이 넘긴 턴을 모두 싣는다. 넘김이 줄일 것이 없다.
- 넘김과 이어 가기 턴 사이에 직접 턴이 먼저 열릴 수 있다. 직접 채팅이 하트비트 턴보다 앞선다(`docs/spec/04-turn-lifecycle.md` §1).
  - 그 턴의 경계도 마지막 왕복 앞이다. 그 턴이 마지막 왕복을 원문으로 읽고 자기 끝 저장으로 닫는다.
  - 직접 턴은 표지를 읽지 않는다(D8). 그 턴의 `Closed` 가 뒤에 붙으므로 다음 하트비트 턴은 표지 없이 남긴 입력을 받는다.
  - 지금 checkpoint 턴 뒤에 입력을 다시 받는 모양과 같다. 넘긴 턴의 도구 호출은 이력에 남는다. 배포 뒤 그 횟수를 센다(§5).

## 4. 정한 것

D1~D8 은 운영자가 2026-12-08 에 정했다. 고른 답 아래에 고르지 않은 안과 그 까닭을 짧게 둔다.

- D4 는 처음 권한 메모리 표지 대신 durable 표지로 바꿔 정했다. 처음 적은 대안 (나)의 길이다.
- 그 표지의 자리는 새 event queue 종류 대신 이미 있는 typed 칸(턴 로그 끝 이유)으로 골랐다.

### D1. 넘김을 어디서 판정하나

**정함(운영자, 12-08): `keeper_turn_driver_try_provider.ml` 이 `ctx.cooperative_yield_probe` 를 감싼다.**

- 감싸는 자리는 probe 를 Runtime_agent 로 넘기는 두 곳이다(`:4119`, `:4132`).
- 감싼 probe 는 기존 probe 를 먼저 묻는다. `Continue` 일 때만 크기를 본다.
- 크기는 attempt 의 장부(`state.ledger`)의 `last_input_tokens` 와 입력 한도로 본다.
- 장부는 AfterTurn hook 이 갱신한다. 도구 경계는 그 뒤다. 그래서 장부의 마지막 count 가 방금 응답한 요청의 것이다.
- 입력 한도와 장부가 둘 다 이 파일 안에 있다. 다른 모듈로 넘길 값이 없다.
- Agent Core 는 이 판정 때문에 바뀌지 않는다. `Yield` 길은 이미 있다.

고르지 않은 까닭:

- Agent Core 에 크기 hook 을 두기: Agent Core 는 MASC 의 입력 한도와 장부를 모른다. 바인딩 선언을 Agent Core 로 옮겨야 한다.
- 다음 요청을 조립할 때(projection) 판정하기: projection 은 `Error` 로만 멈출 수 있다. 그러면 턴이 실패로 끝난다. 넘김은 실패가 아니다.

### D2. 넘긴 턴의 끝을 무엇으로 부르나

**정함(운영자, 12-08): 새 생성자를 둔다.**

```ocaml
(* lib/runtime/runtime_agent.mli *)
type cooperative_yield_reason =
  | Durable_stimulus_waiting
  | Terminal_tool_completed
  | Input_limit_passed of { peak_tokens : int; input_limit : int }

(* lib/runtime/runtime_agent_context.mli *)
type stop_reason =
  | Completed of { provider_turn_ordinal : int }
  | Yielded_to_durable_stimulus of { turns_used : int; provider_turn_ordinal : int }
  | Rolled_over of
      { turns_used : int
      ; provider_turn_ordinal : int
      ; peak_tokens : int
      ; input_limit : int
      }
  | InputRequired of { turns_used : int; request : Agent_core.Error.input_required }
```

- `Keeper_turn_outcome` 은 `Continuation_checkpoint` 로 둔다. 답은 아직 없다.
- checkpoint 저장(`checkpoint_for_replay_persistence`)은 `Yielded_to_durable_stimulus` 와 같은 길이다. 이번 턴의 도구 결과를 지킨다.
- 그 20개 파일의 match 가 새 생성자를 만난다. 곳마다 무엇을 할지 적는다. `_ ->` 로 덮지 않는다.

고르지 않은 까닭:

- `Yielded_to_durable_stimulus` 를 다시 쓰기: 기다릴 입력이 없는데 이름이 기다린다고 말한다. 하트비트가 Board attention 을 ack 하고 cadence 를 쉰다(§3.1).

### D3. 모델이 읽지 않은 마지막 왕복을 어느 턴에 두나

**정함(운영자, 12-08): 넘긴 턴의 끝 저장은 마지막 assistant 메시지 앞까지만 닫는다.**

- 그 assistant 메시지(도구 호출)와 결과는 열린 채 head 에 남는다.
- 턴 로그 `Closed` 의 mark 는 닫힌 메시지만 센다. 그래서 다음 턴의 경계가 그 왕복 앞에 선다(`turn_starts`).
- 이어 가기 턴에게 그 왕복은 이번 턴이다.
  - 결과는 원문으로 간다. J 의 대상이 아니다.
  - 규칙 7 이 창 이동을 그 앞에서 멈춘다.
- 이어 가기 턴의 끝 저장이 그 왕복을 같이 닫는다.
- 채팅 작업이 입력을 열어 두는 것과 같은 모양이다(§2.3).
- 대가는 둘이다.
  - `packages/agent_core/lib/checkpoint_objects.mli` 의 `boundary` 에 「이 메시지부터 열어 둔다」 값 하나.
  - Keeper 의 끝 저장(`Keeper_turn_checkpoint.save_closing`)이 `Rolled_over` 에서 그 값을 고른다.
- 그 save 가 설치되면 턴 로그의 끝 이유가 `Rolled_over` 가 된다(D4).

고르지 않은 까닭:

- 다 닫고, 뒤에 assistant 메시지가 없는 도구 결과를 강등과 창 이동 두 곳에서 따로 지키기: 같은 사실을 두 곳에서 지켜야 한다. 하나를 놓치면 모델이 결과를 못 본다.
- 다 닫고 그대로 두기: 마지막 결과가 마커가 되거나 창 밖으로 빠진다. 넘김이 일어나는 왕복은 대개 큰 결과를 받은 왕복이다. §1.2 에서 넘은 양의 최대는 146,647 토큰이다.

### D4. 이어 가기 턴을 어떻게 여나

**정함(운영자, 12-08): 「이어 가는 턴」 표지는 durable 로 남긴다. 자리는 턴 로그 `Closed` 의 끝 이유다. 하트비트는 같은 프로세스에서 다음 cycle 을 cadence 없이 바로 돈다.**

- **둘 곳.** 턴 로그 `Closed.outcome`(`Keeper_turn_log.outcome`, `keeper_turn_log.mli:57`)에 `Rolled_over` 를 더한다.
  - 이미 있는 store 의 typed 칸이다. 새 store 를 두지 않는다.
  - 끝 이유는 끝 저장이 정한다. `Keeper_turn_log_turn.closing_save`(`keeper_turn_log_turn.mli:28`)에 「마지막 왕복을 열어 둔 save」 값을 하나 더한다.
  - `ending`(`keeper_turn_log_turn.ml:41`)은 그 값과 `Returned_ok` 를 `Rolled_over` 로 적는다. 몸체가 실패하거나 취소되면 지금처럼 `Errored`·`Cancelled` 다.
  - `Keeper_turn_log_writer.ending`(`keeper_turn_log_writer.mli:25`)과 codec 토큰(`keeper_turn_log_codec.ml:40`)에도 같은 값을 더한다.
- **쓰는 때.** 넘긴 턴의 `Closed` 를 쓸 때 한 번이다. 그 줄은 지금도 쓴다(§3.2 의 W2). 따로 쓰는 일은 없다.
- **지우는 때.** 지우지 않는다. 턴 로그는 append-only 다.
  - 표지는 「마지막 단위를 끝낸 줄이 `Closed { outcome = Rolled_over }` 다」로 읽는다.
  - 이어 가기 턴의 `Closed` 나 `Reset` 이 그 뒤에 붙으면 표지는 더 읽히지 않는다.
- **읽는 곳.** 턴 시작은 이미 턴 로그 꼬리를 읽는다(`turn_starts`, `keeper_turn_driver_try_provider.ml:96`).
  - `Keeper_turn_log_store.read_tail` 은 마지막 단위를 끝낸 줄까지 읽는다(`keeper_turn_log_store.mli:62-65`). 그 줄의 끝 이유를 tail 에 typed 값으로 같이 싣는다.
  - `Opened` 는 단위를 끝내지 않는다. 그래서 턴 문맥을 만들 때(`Opened` 앞)와 첫 요청을 조립할 때(`Opened` 뒤) 같은 답이 나온다.
  - 하트비트 cycle 이 연 턴만 읽는다(D8). 직접 턴은 읽지 않는다.
- **표지로 하는 일.**
  - R7 이 읽는다. 첫 요청을 조립할 때 attempt 상태에 둔다.
  - 턴 문맥 메시지에 typed 한 줄을 싣는다.
    - 뜻: 앞 턴이 입력 한도에서 닫혔고, 이 턴이 그 일을 잇는다. 아래 입력은 앞 턴이 받은 것이다.
    - 다시 받은 입력을 새 일로 읽어 같은 답을 두 번 하는 일을 줄인다. constitution 실패 조건 「비슷한 이야기를 반복한다」가 근거다.
- **재시작 뒤.** 프로세스 시작은 열린 `Opened` 가 없으면 head 를 건드리지 않는다(`keeper_turn_log_process_start.mli:14-16`).
  - 남긴 입력이 다음 cycle 을 깨운다. 남긴 입력이 없으면 cadence 가 깨운다.
  - 그 턴이 표지를 읽어 typed 한 줄을 싣고 R7 을 지킨다.
  - 잃는 것은 「곧바로」 하나다. 재시작 때문에 같은 크기로 한 번 더 넘기는 일은 장부가 없을 때 한 번뿐이다(R7).
- **하트비트.** `Keeper_heartbeat_loop_cycle.cycle_outcome`(`keeper_heartbeat_loop_cycle.mli:3`)에 `Rolled_over of { meta }` 를 더한다.
  - 같은 프로세스에서 cadence 를 쉬지 않게 하는 메모리 값이다. 표지가 아니다.
  - 입력 묶음은 하나도 ack 하지 않는다(R6). 이어 가기 턴의 admission 이 같은 묶음과 그 사이 새로 온 입력을 같이 받는다.
- 쓰기 순서와 그 사이에서 죽었을 때는 §3.2 에 있다.

고르지 않은 까닭:

- 메모리 표지(처음 권한 답): 재시작하면 사라진다. 그러면 typed 한 줄과 R7 이 함께 사라진다. 넘긴 턴이 이미 Board 댓글을 썼다면 다시 받은 입력에 같은 답을 할 수 있다.
- event queue 에 넘김 입력(stimulus)을 새로 넣기: 새 durable 종류다. wire·codec·턴 로그 stimulus codec·깨우기 laws 를 고친다. 그 입력을 언제 ack 할지 규칙도 새로 든다. 같은 사실이 턴 로그 끝 이유 한 칸에 들어간다.
- Keeper 상태(meta)에 칸을 두기: 넘길 때 쓰고 이어 가기 턴이 끝날 때 지운다. 쓰기가 둘 늘어난다. 두 쓰기 사이에서 죽으면 지워야 할 표지가 남는다. meta 는 여러 길이 쓴다.
- 같은 cycle 안에서 Agent Core run 을 하나 더 열기: 한 cycle 에 턴 로그 `Opened`·`Closed` 가 둘이다. lane slot·후보 선택·입력 admission 을 cycle 밖에서 다시 짜야 한다.
- 표지 없이 묶음만 남기기: R7 을 쓸 수 없다. 모델은 다시 받은 입력이 새 일인지 모른다.

### D5. #57685 의 턴 중간 창 옮기기를 어떻게 하나

**정함(운영자, 12-08): 지운다.**

- 지울 것: `past_max_context_in_turn`, `bounded_model_input_projection` 의 `else` 가지(`:2632`), 예측의 같은 가지(`keeper_next_request_forecast.ml:543`), 그 시험.
- 고칠 문장: RFC-keeper-context-window-in-tokens §10.5, RFC-librarian-lifecycle §7 (나). 두 문장이 이미 「I 가 들어오면 지운다」고 적었다.
- 넘김 뒤 이어 가기 턴의 첫 요청이 같은 일을 한다. 끝난 결과가 마커가 되고, 그래도 크면 창이 옮겨진다.
- §1.3 처럼 옮길 자리가 거의 없으면 턴 중간 옮기기는 요청을 키울 수도 있다.

고르지 않은 까닭:

- 둘 다 두고, 옮길 자리가 없을 때만 넘기기: 한도를 넘는 길이 둘이다. 판정·시험·예측이 두 벌이다. 옮긴 앞자리를 턴 끝까지 들고 있는 상태(`held_window`)도 남는다. §1.3 의 다른 두 번처럼 턴 중간 옮기기가 크게 줄인 경우는 이어 가기 턴의 첫 요청이 같은 만큼 줄인다.

### D6. 처음 넘는 요청 (남은 것 2)

**정함(운영자, 12-08): 막지 않고 잰다.**

- #52357 의 닫는 조건이 「넘는 것을 처음 안 요청 한 번」을 뺀다.
- 넘는 양은 한 왕복만큼이다. 병합 전 A 의 57번은 p50 1,413, p90 5,442 토큰이었다. 한도의 0.4%, 1.4% 다.
- R3 이 들어오면 넘는 요청은 넘을 때마다 하나다.

고르지 않은 까닭:

- 앞 count 에 가장 큰 왕복 성장을 더해 미리 넘기기: 큰 결과 하나가 기준을 오래 키운다. 성장 최대가 146,647 이면 count 253,353 부터 왕복마다 넘긴다. 이어 가기 턴도 그 아래로 내려가기 어렵다. 그보다 큰 왕복은 여전히 넘는다.
- 보내기 전에 셀 수 있는 wire 에서만 세기: OpenAI 호환 wire 는 셀 길이 없다. 이 이슈의 바인딩이 그 wire 다. 정확히 맞춰야 하는 모델(`requires_exact_fit`)은 이미 따로 잰다.
- 바이트로 토큰 짐작하기: 이슈 본문과 11-24 결정의 조건 4가 금지한다.

### D7. 장부 없는 첫 요청 (남은 것 3)

**정함(운영자, 12-08): 막지 않고 잰다.**

- 장부가 없는 첫 요청이 「넘는 것을 처음 안 요청」이다. 그 응답의 count 가 장부를 만든다.
- 그 턴이 도구를 부르면 첫 도구 경계에서 넘긴다(R3).
  - 첫 요청에 장부가 없었으니 R7 에 걸리지 않는다. 넘김을 잇는 턴이라도 같다.
  - 이어 가기 턴의 첫 요청은 장부가 있어서 줄어든다. 성장을 몰라도 마지막 count 로 본다(`past_max_context`).
- 도구 없이 끝나면 다음 턴 첫 요청이 줄인다.
- 그래서 넘는 요청은 재시작이나 후보 바뀜 한 번에, 한도를 넘는 대화를 가진 Keeper 마다 하나다.
- 배포 뒤 「넘은 채 연 턴의 첫 요청」이 줄지 않으면 아래 첫 안(턴 기록 읽기)을 다시 본다.

고르지 않은 까닭:

- 장부가 없으면 같은 runtime 의 가장 새 턴 기록을 읽기: 신호의 근거가 장부와 턴 기록 둘이 된다. #54222 가 닫은 「계산이 두 벌」과 같은 모양이다. 그 기록의 `usage` 와 범위가 같은 요청인지도 확인하지 못했다(§9). 후보 바뀜은 덮지 못한다.
- 장부를 파일에 쓰기: 새 durable 저장소, 형식, hard cut, digest 검사가 다 든다. 후보 바뀜은 여전히 못 덮는다.

### D8. 직접 턴도 넘기나

**정함(운영자, 12-08): 이 RFC 는 하트비트 cycle 이 연 Keeper 턴만 넘긴다.**

- 12-01 ~ 12-07 한도 초과 2,242줄은 모두 `source = auto_trajectory` 다(§1.2).
- 채팅·connector 요청에 답하는 직접 턴이 넘기면, 그 요청의 stream 은 답 없이 `Continuation_checkpoint` 로 끝난다(`lib/server/server_routes_http_keeper_stream.ml:2836`). 답을 이어 줄 길을 따로 짜야 한다.
- D5 로 턴 중간 옮기기를 지우면 직접 턴은 #57685 전과 같다. 크기 거절 길(RFC-librarian-lifecycle §4.10 의 1·6·8)은 그대로다.
- 직접 턴은 D4 표지도 읽지 않는다. 넘김과 이어 가기 턴 사이에 직접 턴이 끼면 §3.2 의 마지막 항목대로 된다.

고르지 않은 까닭:

- 채팅 작업이 같은 작업 안에서 이어 가기 턴을 돌기: 채팅 작업 재개와 stream 계약을 같이 고쳐야 한다. 지금 잰 고장이 없다.

## 5. 단계

- stack 으로 올린다. 맨 위 PR 하나로 같이 병합한다.
- 턴 중간 옮기기를 지우는 층(4층)은 넘김이 들어온 층들 뒤다.
- 저장 모양은 하나 바뀐다. 턴 로그 `Closed` 줄의 `outcome` 에 토큰 `rolled_over` 가 더해진다(D4).
  - 파일: `<base-path>/.masc/keepers/<keeper>/turns.jsonl`(`keeper_turn_log_store.ml:4`).
  - hard cut 이다. 새 빌드는 지금 있는 줄을 모두 읽는다. 그래서 `### Fresh state required` 는 없다.
  - 옛 빌드를 위한 reader·converter 는 만들지 않는다.
  - 옛 빌드로 되돌리면 그 빌드는 `rolled_over` 줄을 읽지 못한다(`Unknown_token`, `keeper_turn_log_wire.ml:13`). 꼬리에 그 줄이 있으면 그 Keeper 의 턴 로그에 쓰지 않는다(`Row_undecodable`).
  - 되돌릴 때 지울 경로는 그 Keeper 의 `turns.jsonl` 이다. 다음 프로세스 시작이 `Log_started` 부터 새로 쓴다(`keeper_turn_log_process_start.mli:7`). Librarian 이 아직 읽지 않은 단위는 잃는다.
  - checkpoint head 의 모양은 그대로다(D3).

1. **1층. 넘김 값과 probe (D1, D2, R3, R9).**
   - `lib/runtime/runtime_agent.ml(i)`, `runtime_agent_context.ml(i)`, `lib/keeper/keeper_turn_driver_try_provider.ml(i)`, 새 생성자를 만나는 20개 파일.
   - turn_fsm 은 바뀌지 않는다. 넘긴 턴도 다른 성공 턴처럼 `Streaming → Completing → Done` 으로 간다(`keeper_unified_turn_success.ml:774` 의 `emit_terminal_fsm`). 새 상태·action 이 없으니 `docs/spec/04-turn-lifecycle.md` 와 `proofs/turn_fsm/TurnFsmLaws.v` 도 그대로다.
   - 이 층에서 넘긴 턴은 지금 checkpoint 턴처럼 끝난다.
   - → 확인: `type-check` 통과. `test_runtime_agent_advanced_outcome`, `test_keeper_tool_dispatch_runtime`, `test_keeper_turn_driver_failover`.
2. **2층. 마지막 왕복을 열어 두고 표지를 쓴다 (D3, D4 쓰기, R5).**
   - `packages/agent_core/lib/checkpoint_objects.ml(i)`, `lib/keeper/keeper_turn_checkpoint.ml`, `keeper_agent_run_finalize_response.ml`, `keeper_turn_log_turn.ml(i)`.
   - 끝 이유 `Rolled_over`: `keeper_turn_log.ml(i)`, `keeper_turn_log_codec.ml`, `keeper_turn_log_writer.ml(i)`, `lib/librarian/librarian_question.ml`(끝 이유 토큰과 그 턴의 몫).
   - → 확인: agent_core `test_checkpoint_objects`, `test_keeper_turn_log`, `test_keeper_turn_log_turn`, `test_keeper_turn_log_process_start`, `test_keeper_turn_start_from_turn_log`, `test_keeper_carried_front_turn_log`.
3. **3층. 이어 가기 턴 (D4 읽기, D8, R4, R6, R7).**
   - `lib/keeper/keeper_turn_log_store.ml(i)`(tail 이 마지막 단위의 끝 이유를 싣는다), `keeper_turn_driver_try_provider.ml`(R7 이 읽는 attempt 상태), `lib/keeper/keeper_heartbeat_loop.ml`, `keeper_heartbeat_loop_cycle.ml(i)`, 턴 문맥 메시지를 만드는 곳.
   - → 확인: `test_keeper_turn_log_store`, `test_keeper_failed_selection_disposition`, `test_keeper_connector_attention_batch`, `test_keeper_carried_range_eviction`.
4. **4층. 턴 중간 옮기기를 지운다 (D5).**
   - `keeper_turn_driver_try_provider.ml(i)`, `keeper_next_request_forecast.ml(i)`, `keeper_carried_front.mli` 의 `Turn_start_at_max_context` 주석, 두 RFC 문장, `test/test_keeper_carried_range_eviction.ml`.
   - → 확인: `rg -w past_max_context_in_turn lib test docs` 가 0건이다. `test_keeper_carried_range_eviction`, `test_keeper_next_request_forecast`.
5. **5층. changelog 와 RFC 정리.**
   - `changelog.d/<PR>.md` 의 `### Changed`.
   - RFC-tool-results-age-out-of-context 11-24 절의 task-4041 줄이 이 RFC 를 가리키게 고친다.
   - 구현이 끝나면 이 RFC 는 지운다(`docs/rfc/README.md` 의 수명 규칙).

배포 뒤 확인한다.

- 하루치 cost 원장에서 「그 턴의 뒤 요청」과 「처음 넘은 뒤 요청」이 0 이다. R7 로 넘기지 않은 턴의 요청은 따로 센다. #52357 의 닫는 조건이다.
- Keeper 로그의 넘김 줄 수와 이어 가기 턴 첫 요청의 count.
- R7 로 넘기지 않은 턴 수. 0 이 아니면 그 턴의 첫 요청에 무엇이 실렸는지 본다.
- 이어 가기 턴 첫 요청이 어디서 열렸는지(`origin=` 로그). Librarian 지점인지 턴 경계인지 센다(§8 의 3).
- 연속 넘김 길이. 턴 로그에서 `rolled_over` 로 닫힌 `Closed` 가 연달아 나온 수와 그동안 걸린 시간이다.
  - 넘김이 이어지는 동안 입력은 ack 되지 않고 cadence 도 쉬지 않는다. 의도한 동작이다.
  - 길이가 길면 이어 가기 턴의 첫 요청이 왜 줄지 않았는지 본다.
- 넘김 뒤 다른 턴이 먼저 연 횟수(§3.2 의 마지막 항목). 턴 로그에서 `rolled_over` 로 닫힌 턴의 다음 `Opened` 가 그 턴의 입력(`stimuli`)을 하나도 싣지 않은 경우다. 넘긴 턴의 입력이 비어 있던 경우는 뺀다.

## 6. 시험

- `test_runtime_agent_advanced_outcome`
  - probe 가 `Yield (Input_limit_passed _)` 를 내면 run 결과는 `Rolled_over` 다. ordinal 은 Yield 한 provider turn 이다. checkpoint 가 있다.
- `test_keeper_turn_driver_failover` 또는 `test_keeper_tool_dispatch_runtime`(가짜 provider)
  - count 가 380,000 → 401,000 으로 자라고 응답에 도구 호출이 있다. 한도는 400,000 이다. 두 번째 응답 뒤 도구 경계에서 `Rolled_over` 로 끝난다.
  - count 가 한도와 같으면 넘기지 않는다.
  - usage 가 없으면 넘기지 않는다.
  - 선언 창이 없으면 넘기지 않는다.
  - 같은 경계에서 미룬 결과(`Deferred_tool_result`)면 `Yielded_to_durable_stimulus` 다.
  - 턴 로그 꼬리가 `rolled_over` 로 끝나고, 첫 요청이 장부를 읽고 열렸는데 한도를 넘었으면 넘기지 않는다(R7).
  - 같은 꼬리라도 첫 요청에 장부가 없었으면(재시작) 첫 도구 경계에서 넘긴다(R7, D7).
  - 표지가 없고 첫 요청이 한도를 넘었으면 첫 도구 경계에서 넘긴다(D7).
  - `Completion_review` run 은 넘기지 않는다.
  - 끝 행동이 들어온 뒤: 같은 경계에서 `keeper_turn_end` 가 성공했으면 넘기지 않는다(R3).
- agent_core `test_checkpoint_objects`
  - 앞부분만 닫는 save 는 앞을 닫힌 묶음으로, 뒤를 열린 메시지로 쓴다.
  - 다음 `Turn_closes` save 가 열린 메시지를 닫는다.
- `test_keeper_turn_log_turn`, `test_keeper_turn_start_from_turn_log`
  - 넘긴 턴의 `Closed` mark 는 마지막 assistant 메시지 앞이다.
  - 앞부분만 닫은 끝 저장과 `Returned_ok` 는 `Closed.outcome = Rolled_over` 다. 같은 저장 뒤 몸체가 실패하거나 취소되면 `Errored`·`Cancelled` 다.
  - 다음 턴의 `turn_starts` 경계는 마지막 왕복의 atom 이다.
  - 이어 가기 턴이 끝나면 그 왕복이 닫히고 경계가 그 뒤로 간다.
- `test_keeper_turn_log`, `test_keeper_turn_log_store`
  - `rolled_over` 끝 이유가 codec 을 왕복한다.
  - 꼬리가 마지막 단위를 끝낸 줄의 끝 이유를 싣는다. 그 뒤에 `Opened` 가 붙어도 같고, `Reset` 이나 다른 `Closed` 가 붙으면 바뀐다.
- `test_keeper_turn_log_process_start`
  - §3.2 표의 자리마다 head 와 턴 로그를 만들고 프로세스 시작과 다음 admission 을 돈다. 다음 턴의 `turn_starts` 경계, 열린 왕복을 닫은 쪽, 표지가 표와 같다.
- `test_keeper_carried_range_eviction`
  - 이어 가기 턴의 첫 요청에서 넘긴 턴의 앞 결과는 마커, 마지막 왕복 결과는 원문이다.
  - 크기 신호가 창을 옮겨도 마지막 왕복은 남는다.
  - Librarian 지점이 없으면 압축 anchor 가 실린다. 낡은 working state 가 있을 때도 본다(11-24 막을 것 1).
  - #57685 가 더한 턴 중간 시험은 지운다.
- `test_keeper_next_request_forecast`
  - 넘긴 뒤 예측이 이어 가기 턴 첫 요청과 같은 자리를 낸다.
  - 턴 중간 가지 시험은 지운다.
- `test_keeper_failed_selection_disposition`, `test_keeper_connector_attention_batch`
  - `Rolled_over` cycle 은 Board_attention·Board_signal·Hitl_resolved 를 포함해 모든 입력을 남긴다.
  - 다음 cycle 은 cadence 를 쉬지 않고 `Woken` 으로 돈다.
  - 이어 가기 턴이 `Completed` 로 끝나면 묶음을 ack 한다.
- 프롬프트 문구를 비교하는 시험은 만들지 않는다(constitution `build_and_ci`). 턴 문맥의 표지는 typed 값만 본다.

## 7. 하지 않는 것

- 로컬에서 토큰을 짐작하지 않는다.
- 넘김 문턱 비율 같은 새 설정 키·숫자를 두지 않는다.
- 턴 안 강등(11-24 표의 G)과 턴 안으로 자르기를 하지 않는다.
- 넘김 횟수 상한·cooldown·시간 상한을 두지 않는다.
- 장부를 파일에 쓰지 않는다(D7).
- 공식 클라이언트·ACP 넘김(task-4042)은 다루지 않는다.
- 지어낸 숫자 지우기(task-4043)는 다루지 않는다. ACP 넘김 비율 0.80(`keeper_acp_runtime.ml:13`)과 anchor 의 창 1/4 상한이 거기 있다.
- Librarian 을 기다리지 않는다(RFC-librarian-lifecycle I7).
- 직접 턴은 넘기지 않는다(D8).

## 8. 열린 질문

1. **공식 클라이언트·ACP 는 언제 넘기나.**
   - ACP 는 이미 세션을 넘긴다. 기준이 비율 0.80 이다(`keeper_acp_runtime.ml:13`).
   - 그 기준을 R1 의 한도로 바꿀지는 task-4042·4043 에서 정한다.
2. **넘김을 대시보드에 보일까.**
   - 지금은 로그 한 줄과 지표 라벨뿐이다.
   - 운영자가 Keeper 화면에서 넘김을 찾아야 하는 일이 생기면 그때 더한다.
3. **Librarian 이 넘김을 따라오나.**
   - 이어 가기 턴은 곧바로 연다. Librarian 이 넘긴 턴을 다 읽기 전일 수 있다.
   - 그때 크기 신호가 창을 옮기면 창은 턴 경계로 간다. 앞 턴은 압축 anchor 와 마지막 왕복으로만 보인다.
   - 배포 뒤 이어 가기 턴 첫 요청의 `origin` 을 센다. 턴 경계가 많으면 따로 다룬다.

## 9. 확인 못 한 것

- §1.3 에서 요청이 82,907 토큰 커진 까닭. 저장된 요청을 열어 보지 않았다.
- 배포 시각. 12-07 10:00Z 뒤 5시간만 셌다. 표본이 작다.
- 「넘은 채 연 턴의 첫 요청」 중 재시작·후보 바뀜의 몫.
  - cost 원장에는 재시작 표시가 없다.
  - 묶음 키(`routing_run_id`)가 driver 의 턴과 다를 수 있다. §1.3 의 두 번은 원장에서 턴 첫 요청이지만 driver 로그는 `opens_turn=false` 다.
- D7 에서 고르지 않은 턴 기록 읽기의 전제. 턴 기록의 `usage` 와 `response_observed_model_input` 이 같은 요청인지.
  - `usage` 는 run 결과의 usage 다(`keeper_agent_run.ml:2287`).
  - 범위는 응답마다 덮어쓴다(`keeper_agent_run.ml:1758`).
  - 보통은 같은 마지막 응답이다. failover·재시도 뒤에는 확인하지 않았다.
- `source = auto_trajectory` 가 하트비트 턴만 뜻하는지.
- 넘김 뒤 요청이 얼마나 줄어드는지는 재생하지 않았다. 11-24 재생 추정만 있다(턴 하나 190M → 131 ~ 137M 토큰).

## 부록. 재현

§1.2 의 표는 아래 스크립트로 셌다. 인자는 한도, runtime id, 구간 시작·끝(ISO), 원장 파일이다.

```python
import collections, json, sys
LIMIT, RUNTIME, START, END = int(sys.argv[1]), sys.argv[2], sys.argv[3], sys.argv[4]
turns = collections.defaultdict(list)
for path in sys.argv[5:]:
    for line in open(path):
        try: d = json.loads(line)
        except ValueError: continue
        if d.get("usage_scope") != "per_request" or d.get("runtime_id") != RUNTIME: continue
        ts, i, o = d.get("timestamp"), d.get("input_tokens"), d.get("agent_core_turn_ordinal")
        if not (isinstance(ts, str) and START <= ts < END and isinstance(i, int) and isinstance(o, int)): continue
        turns[(d.get("agent"), d.get("keeper_turn_id"), d.get("routing_run_id"))].append((o, i))
opened = later = crossed = after = 0; overshoot = []
for reqs in turns.values():
    reqs.sort()
    if reqs[0][1] > LIMIT:
        opened += 1; later += sum(1 for _, i in reqs[1:] if i > LIMIT); continue
    for k, (_, i) in enumerate(reqs):
        if i > LIMIT:
            crossed += 1; overshoot.append(i - LIMIT)
            after += sum(1 for _, j in reqs[k + 1:] if j > LIMIT); break
overshoot.sort()
print(opened, later, crossed, after, overshoot[len(overshoot) // 2] if overshoot else None)
```
