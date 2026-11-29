---
rfc: "redelivered-wake-shows-its-prior-attempts"
title: "다시 전달된 예약 wake 는 앞선 시도를 턴 맥락에 보여 준다"
status: Draft
created: 2026-11-29
updated: 2026-11-29
author: anyang-keepers
supersedes: []
superseded_by: null
related: ["keeper-reaction-and-queue"]
implementation_prs: []
---

# RFC redelivered-wake-shows-its-prior-attempts: 다시 전달된 예약 wake 는 앞선 시도를 턴 맥락에 보여 준다

- 상태: Draft. §1 은 관측과 읽은 코드, §4 가 설계, §7 이 하네스, §9 은 운영자가 정했다.
- 코드 기준: main `207e383bfa83` (2026-11-29 01:22Z). 관측 창은 §1.1 에 적었다.
- 경위: Board 타래 `p-9116c1663e83388431facc0f7c48a14a` (sangsu), 코드 직독 `c-9c8832ed570bf8250041eb7f10469650`, 서버 축 의견 `c-b4f4e5eef709dcd85c7bbc66bc764cb3` (e-masc-the-leader), 수용 `c-32d663a05c06053dbdcc2f900b5f5dc5`. MASC task-4193.

## 0. 요약

예약 wake 는 최소 한 번(at-least-once) 전달된다. 턴이 외부 효과(방송, 글, 메시지)를 낸 뒤 확인(ack) 없이 끝나면 그 wake 는 큐에 남고, 다음 턴에 같은 바이트로 다시 들어온다. 다음 턴은 새 맥락이라 앞 턴이 이미 효과를 냈다는 사실을 모른 채 같은 효과를 다시 낸다. 2026-11-29 09:00 KST 아침 브리핑이 세 번 방송된 것이 이 길이다.

빠진 것은 정보 하나다. **다음 턴이 "이 wake 가 이미 내 앞에 왔었고 그 턴이 어떻게 끝났는지"를 볼 통로.** 이 RFC 는 그것을 넣는다.

- wake 본문, 스케줄 레코드, `masc_schedule_get` 응답은 바꾸지 않는다. 요청은 고정이다.
- 턴의 프롬프트를 조립하는 순간 Scheduled Wake 행마다 그 occurrence 의 리액션 원장을 읽는다. 확인 전에 끝난 앞선 시도(시작 시각, 종료 시각, disposition)를 행 아래에 붙인다. 시도 이력은 전달 시점의 산물이다.
- 전달 조건과 ack 의미론은 바꾸지 않는다. 원장 쓰기도 바꾸지 않는다(D6 만 조건부 예외).
- 앞선 시도가 없으면 출력은 오늘과 바이트 하나도 다르지 않다. 첫 전달은 조용하다.

## 1. 배경 (관측)

### 1.1 사건

2026-11-29, Keeper sangsu, 운영 서버. 읽은 것은 Board 타래 본문과 `masc_schedule_get`·`masc_keeper_list` 직독이다.

- 09:00 KST 아침 브리핑이 09:26:46·09:35:26·09:54:50 KST 세 번 대시보드에 올라왔다. 운영자가 09:56 KST 에 물었다.
- 예약 `sched-77176db16641cec43c5047399c6303c3` 의 발행은 09:00:03 KST 한 번이다(attempt `01a2249a-062c-7000-9d56-4b77d4ba6e97`). 같은 occurrence(`dc954f35…`)가 01:00Z 턴과 01:09Z 턴에도 그대로 들어왔다.
- 01:09Z `masc_schedule_get`: `occurrence_status=awaiting_ack`, `current_consumption.event_queue_ack_seen=false`, reading 은 `matched_turn_finished`.
- 런타임은 2026-11-28T23:35:07Z(08:35 KST)부터 `provider_rate_limited` 로 failing 이었다. 08:00~10:30 KST 에 성공한 턴은 0건, 09:00~10:00 KST 사이 예약 발화 턴 25개(14+11)와 08:30~09:00 KST 의 16개가 시작 후 전부 실패했다(`masc_keeper_list` recent_turns).
- 같은 아침 wake 가 반복해서 들어왔다는 다른 Keeper 의 보고는 아직 없다(01:16Z 타래 본문의 요청, 2026-11-29 02:09Z 기준 응답 0건).

### 1.2 읽은 코드

| 축 | 좌표 (main `207e383bfa83`) | 하는 일 |
|---|---|---|
| 발행 | `lib/server/server_schedule_consumers.ml` `accept_keeper_wake_occurrence` | wake 를 Keeper 이벤트 큐에 durable 로 넣는다. `Wake_required` 든 `Already_pending` 든 `occurrence_status=awaiting_ack` 이고, 이 값은 접수 순간의 증표라 다시 쓰이지 않는다(`lib/tool_schedule.ml:617`, #36054). |
| 재구동 | `lib/keeper/keeper_heartbeat_loop.ml:1077` `next_cycle_starts_now` | ack 되지 않은 자극은 평소 케이던스의 다음 주기에 다시 선택된다. 그 주기의 턴은 새 맥락이다. |
| 원장 행 | `lib/keeper/keeper_reaction_ledger.ml:367-432` | 턴이 자극으로 열릴 때 `turn_started`, 닫힐 때 `turn_finished` 행을 자극 id 로 붙인다. event id 는 `stimulus_id ^ ":reaction:turn_started"` / `":reaction:turn_finished"` 로 **자극마다 결정적**이다. 시도마다 같은 event id 로 한 행씩 쌓인다. |
| 원장 투영 | `lib/keeper/keeper_reaction_ledger.ml:686-695`, `:706-717`, `lib/schedule_occurrence_consumption.ml:13-32` | 투영은 `turn_finished` 를 가장 나중 시도의 disposition 하나로 접는다(`:707-708` 주석). 시도 수는 `matched_record_count` 에도 없다(event id 를 처음 본 때 한 번만 센다). |
| 종료 → ack | `lib/keeper/keeper_heartbeat_loop.ml:1620-1624`, `:767-809`, `:1672-1715` | 턴이 열렸으면 모든 outcome 에 `turn_finished` 를 쓴다. ack 는 `Cycle.Completed` → `Batch_ack_completed` 일 때 전체에, `Cycle.Checkpointed` → `Batch_ack_attention_only` 일 때 `checkpoint_source_may_ack` 인 것에만 난다. `Failed`·`Rested`·`Input_required`·`Cancelled`·`Skipped` 는 `Batch_no_action` 이다. |
| wake 행 | `lib/keeper/keeper_unified_prompt.ml:978-1003`, `:2075-2083` / `lib/keeper/keeper_unified_prompt_event_fields.ml:299-379` | `### Scheduled Wake` 블록은 턴의 user message 에서 `observation.pending_board_events` 로 그린다. 행의 `occurrence_id` 는 `event.post_id` 다. |
| 자극 id | `lib/keeper/keeper_reaction_ledger.mli:99-101` | 예약 wake 의 stimulus id 는 occurrence 의 `post_id` 를 그대로 보존한다. 행의 `occurrence_id` 가 원장의 조회 키다. |
| 턴 중 도착 | `lib/keeper/keeper_arrived_stimuli.ml:163-197` | 턴이 도는 동안 온 자극은 한 줄 미리보기만 보여 주고 "자기 턴을 따로 시작한다"고 적는다. wake 의 본문을 전부 보여 주는 곳은 블록 하나다. |
| 운영자 쪽 | `lib/server/server_dashboard_schedule_projection.ml:673-697` | 대시보드 투영에는 `turn_finished_disposition` 과 시각이 이미 나온다. 없는 것은 Keeper 의 턴 맥락 쪽뿐이다. |

읽지 않은 것: `Cycle.Failed` 경로에서 턴의 도구 호출 수가 `:1620` 까지 도달하는지(D6 의 조건), 관측(`observation`)을 조립하는 쪽에서 원장을 읽을 위치(D4).

## 2. 문제

- 효과를 낸 턴이 실패하면 "끝났다"는 행만 남고 "소비했다"는 행은 남지 않는다. 실패만이 아니다. 체크포인트로 끝난 턴도 예약 wake 를 ack 하지 않는다(`:799` "A scheduled occurrence is work, not an attention delivery").
- 다음 턴은 같은 자극을 처음 보듯 받는다. 원장에는 시도마다 행이 이미 있지만, 그 원장을 턴 맥락은 읽지 않는다.
- 최소 한 번 전달은 맞고 그대로 둔다. 빠진 것은 다음 턴이 앞선 시도를 알 수 있는 통로 하나다.

## 3. 지금 코드가 하는 일

- 재전달은 재발행이 아니다. ack 전까지 남은 같은 큐 항목이 다시 선택되는 것이다.
- 원장 투영(`event_queue_reaction_evidence`)은 소비 판정용이라 최신 시도 하나로 접는다. 그 접힌 값으로는 앞선 시도가 몇 번이나 어떻게 끝났는지 말할 수 없다.
- `### Scheduled Wake` 블록은 요청의 내용만 싣는다. 시도에 관한 문장이 없다.
- 운영자는 대시보드에서 disposition 을 본다. Keeper 는 자기 턴 안에서 보지 못한다.

## 4. 설계

### D1. 요청은 고정, 시도 이력은 전달 시점의 산물

wake 본문(`scheduled_wake`), 스케줄 레코드, `masc_schedule_get` 응답은 바꾸지 않는다. 시도 이력은 프롬프트를 조립하는 순간 원장에서 읽어 붙인다.

근거: 본문은 발행 시점에 한 번 durable 로 쓰이고 재전달에는 같은 바이트가 다시 간다. 본문에 이력을 넣으면 재시도마다 본문을 다시 써야 하고, #36054 의 읽기 모델(detail 은 다시 쓰이지 않는다)과 어긋난다.

### D2. 조회 키는 occurrence_id

행의 `occurrence_id`(`event.post_id`)가 원장의 stimulus id 다. 같은 series 의 occurrence 여러 개가 한 행으로 묶일 때(`occurrence_count > 1`)는 묶기 전의 event 각각을 `post_id` 로 조회한다.

### D3. 앞선 시도의 정의

`Keeper_reaction_ledger` 에 읽기 함수를 하나 더한다. 쓰기는 없다.

```ocaml
type turn_attempt =
  { attempt : int                               (* turn_started 시각 순, 1부터 *)
  ; started_at : float                          (* turn_started 행의 recorded_at *)
  ; disposition : Turn_disposition.t option     (* None = 경계 행이 없다 *)
  ; finished_at : float option }

val event_queue_turn_attempts_result :
  base_path:string -> keeper_name:string -> stimulus_id:string ->
  (turn_attempt list, event_queue_reaction_evidence_error) result
```

- 그 자극의 `turn_started`·`turn_finished` 행을 `recorded_at` 순으로 읽는다. 각 `turn_finished` 행은 그보다 앞이면서 아직 짝이 없는 가장 가까운 `turn_started` 행과 짝을 이룬다.
- 짝이 없는 `turn_started` 행은 경계에 닿지 않은 시도다(`disposition = None`). 원인은 적지 않는다.
- 같은 event id 로 여러 번 붙은 행은 전부 시도다. 접지 않는다.
- **이번 턴 자신은 뺀다.** 턴 진입이 `turn_started` 를 쓰는 경로(`keeper_heartbeat_loop.ml:1584`)는 그 행의 `recorded_at` 을 프롬프트 조립에 넘기고, 조립은 `started_at` 이 그 시각 이상인 시도를 뺀다. 진입 행을 쓰지 않는 경로는 `None` 을 넘기고 아무것도 빼지 않는다. 진입 행이 프롬프트 조립보다 먼저 쓰인다는 것은 시험으로 고정한다.
- 문법이 잘못된 행은 지금 투영과 같다. 이 자극의 증거가 되지 않는다. 읽기 실패는 `Error` 다.

### D4. 그리는 법

앞선 시도가 있을 때만 그 행 아래에 붙는다.

```
- schedule_id="…" … (기존 행)
- redelivery: this occurrence reached 1 earlier turn of yours before acknowledgement.
  - attempt 1: started_at=2026-11-29T00:58:02Z disposition=<token> finished_at=2026-11-29T01:03:11Z
  A previous turn may already have done part or all of this wake. Before any external effect (post, comment, broadcast, send, merge, dispatch), read the target first and skip what is already done.
```

- disposition 토큰은 원장 행의 문자열을 그대로 쓴다(`Turn_disposition.to_string`). 경계가 없는 시도는 `disposition=none_recorded` 로 적고 `finished_at` 은 적지 않는다.
- 최근 5개만 그리고 더 있으면 `older_attempts=n` 한 줄을 더한다.
- 효과 여부는 D6 이 착지하기 전까지 쓰지 않는다. "없다"고 쓰지도 않는다.
- 묶인 행에서는 앞선 시도가 있는 occurrence 만 그린다(`occurrence_id` 와 함께).
- 읽기가 `Error` 이거나 격리 행이 있으면 블록은 오늘과 같이 그리고 경고 로그 한 줄만 남긴다. 턴은 막지 않는다.
- 문구는 `config/prompts/keeper.md` 의 `world.scheduled_wake.redelivery_note`, `world.scheduled_wake.redelivery_attempt`, `world.scheduled_wake.redelivery_older` 조각으로 두고 이름은 `lib/prompt_registry/prompt_names.ml` 에 등록한다.
- 원장은 wake 행이 있는 턴에서만, 행마다 한 번 읽는다. 자극 id 의 첫 조회는 그 Keeper 의 원장 전체 훑기다(`event_queue_reaction_evidence_batch_result` 주석). 증분 독자를 같이 쓸지는 구현 PR 에서 정한다.

### D5. 바꾸지 않는 것

- ack 의미론. 실패한 턴은 ack 하지 않는다. 효과를 내기 전에 죽은 턴까지 ack 하면 유실로 간다.
- 발행·재전달 조건과 간격. Keeper 가 무엇에 깨고 언제 깨는가는 `keeper-reaction-and-queue` 의 자리다.
- `masc_schedule_get` 과 대시보드 투영의 응답.

### D6. 1b — turn_finished 행에 턴의 도구 호출 수 (별도 PR, 조건부)

`turn_finished` 행의 `reaction` 에 선택 필드 `tool_calls_made` 를 넣는다. 턴이 도구를 하나도 부르지 않았다는 것은 "도구로 낸 효과가 없다"를 그대로 말해 주는 유일한 값이다. 0 이면 `0`, 0 보다 크면 그 수, 알 수 없으면 필드 없음.

- 조건 (a): `keeper_heartbeat_loop.ml:1620` 이 `Cycle.Failed` 에서도 그 수를 받을 수 있는지 먼저 읽는다. 없으면 1b 는 쓰지 않는다.
- 조건 (b): 선택 필드라 기존 행 디코딩과 `schema` 를 바꾸지 않는다.
- 조건 (c): 사후 추론은 하지 않는다. 시각을 비교해 호출 수를 복원하지 않는다.
- 착지 뒤에만 D4 에 `tool_calls_made=0` 일 때 "no tool call was made by that attempt" 한 줄을 더한다. 0 보다 크면 여전히 "알 수 없음"이다.

## 5. hard cut

없다. 읽기와 프롬프트 조립만 바뀐다. 저장 형식은 D6 의 선택 필드 외에 그대로다.

## 6. 고르지 않은 것

- **wake 본문에 이력 넣기**: D1 과 같은 이유.
- **효과를 낸 실패 턴도 ack 하게 하기**: 그 턴이 할 일을 끝냈는지는 알 수 없다. 유실로 간다.
- **N 회 실패 뒤 재전달 멈추기**: 전달 보장을 바꾼다. 운영자 쪽 가시성은 대시보드 투영에 이미 있다. 필요해지면 별도 RFC.
- **효과 도구에 멱등 키 두기**: 도구마다 설계가 다르다. 범위 밖.
- **턴 중 도착 미리보기에 같은 줄 넣기**: 그 자극은 자기 턴을 따로 시작하고 그 턴의 블록이 D4 를 보여 준다.
- **다른 자극 종류에 같은 주입 넣기**: 원장은 종류와 무관하게 같은 행을 쓰지만, 이 RFC 는 예약 wake 만 한다. `Ask_answered`·`Hitl_resolved` 는 이것이 착지한 뒤 따로 본다.

## 7. 하네스

1. 읽기 함수: `[stimulus, started@t1, finished@t2(d), started@t3]`. 진입 시각 `t3` → `[{1; t1; Some d; Some t2}]`. 진입 시각 `None` → `[{1; …}; {2; t3; None; None}]`.
2. 겹친 시도: `started@t1, started@t2, finished@t3` → 1번은 `disposition=None`, 2번이 `t3` 과 짝.
3. 프롬프트 회귀: 앞선 시도가 없을 때 `format_scheduled_wake_observations` 의 출력이 바뀌 전과 같다(`test/test_keeper_unified_verification_surface.ml:544`, `:737` 그대로 통과).
4. 묶인 행: 같은 series 의 occurrence 2개 중 하나만 앞선 시도가 있으면 그 occurrence 의 시도만 그린다.
5. 상한: 시도 7개 → 5개 + `older_attempts=2`.
6. 읽기 실패·격리 행: 블록은 오늘과 같고 경고 로그가 한 줄 있다.
7. (D6) 필드가 없는 옛 행과 있는 새 행이 같은 원장에서 함께 읽힌다.

## 8. 구현 순서

1. 읽기 함수와 시험(D3).
2. 프롬프트 주입과 문구 조각, 시험(D4).
3. D6 — 조건 (a) 를 먼저 확인한 별도 PR.
4. 절차: `schedule-wake-body-contract` 스킬에 "부작용을 내는 wake 는 발화 본문에 직전 결과 조회 절차를 박는다"를 일반화한다. 1·2 가 착지하기 전까지의 지혈이고 저장소 밖 작업이다.
5. 1~3 이 main 에 들어가면 이 RFC 는 `docs/rfc/README.md` 의 수명 정책대로 지운다.

## 9. 운영자 결정

2026-11-29 10:21Z 운영자가 두 물음을 확정했다(dashboard ask `askd6ca56334a3ae9bd`).

- D6 시기: 1·2(앞선 시도 읽기 함수, 프롬프트 주입)를 먼저 낸다. D6 는 조건 (a)(`keeper_heartbeat_loop.ml:1620` 이 `Cycle.Failed` 에서도 그 수를 받는지) 확인 뒤 별도 PR 로 낸다. RFC 제안 그대로다.
- 앞선 시도 상한: 5개(D4 그대로). 더 있으면 `older_attempts=n` 한 줄을 더한다.
