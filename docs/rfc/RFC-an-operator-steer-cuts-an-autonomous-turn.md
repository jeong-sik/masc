---
rfc: "an-operator-steer-cuts-an-autonomous-turn"
title: "운영자의 Steer 는 돌고 있는 자율 턴도 끊는다"
status: Draft
created: 2026-12-11
updated: 2026-12-11
author: claude
related: ["backlog-never-preempts-a-running-turn"]
---

# RFC: 운영자의 Steer 는 돌고 있는 자율 턴도 끊는다

운영자가 Steer 로 보낸 메시지가 돌고 있는 자율 턴을 끊고 다음 차례를 받게 한다.
서버는 바꾸지 않는다. 대시보드와 TUI 가 Steer 대상을 고르는 규칙만 바꾼다.

- 근거 기준: `origin/main` = `5209ee04ddc` (2026-12-11).
- 표시: **[사실]** 은 코드나 기록에서 확인한 것, **[추정]** 은 근거는 있지만 직접 보지 못한 것, **[제안]** 은 이 RFC 가 정하려는 것, **[확인 필요]** 는 아직 모르는 것이다.

## 1. 일어난 일

**[사실]** 2026-12-11 에 한 Keeper 의 자율 턴이 80분 넘게 돌았다.
task 증거 스크린샷을 찍는 턴이었다.
그 task 의 PR 은 턴이 도는 동안 이미 병합됐다.
턴의 계획에는 그 PR 을 Ready 로 바꾸고 리뷰를 요청하는 단계가 남아 있었다.

운영자는 "이미 병합됐으니 그 단계는 빼라"고 말하려 했다. 말을 끼울 길이 없었다.

- 대시보드 `⌘↵` 와 TUI `Alt+Enter`·`Ctrl+Enter` Steer 는 그 화면이 보낸 요청만 끊는다.
  대시보드는 자기 operation id 만 싣는다(`dashboard/src/workspaces/keepers/keeper-chat-tab.ts:2794`).
  `interrupt_token` 은 늘 `null` 이다(`keepers-api.ts:2008`).
  TUI 는 자기 스트림이 없으면 `Steer_turn_not_own` 으로 거절한다(`lib/masc_tui/store/update_nav.ml:2543-2555`).
- 거절된 Steer 와 Enter 는 채팅 대기열에 들어간다. 대기열의 채팅은 자율 턴이 끝날 때까지 기다린다.
  자율 턴이 기다리는 채팅에 양보하던 길(`keeper_chat_yield_request.ml`)은 지금 코드에 없다.
- 도는 턴에 새 입력을 알리는 「Arrived While This Turn Ran」은 Keeper 이벤트 대기열만 읽는다(`lib/keeper/keeper_arrived_stimuli_reader.mli`).
  채팅 대기열은 읽지 않는다. 보이는 줄도 `workspace_message request_id=… from=…` 처럼 번호뿐이다(`keeper_reaction_ledger.ml` `stimulus_payload_preview`).
- 남은 길은 「턴 끊기」를 누른 뒤 Enter 로 보내는 것이다. 동작이 둘이고, 서버가 한 번에 하는 길(2절)을 쓰지 않는다.

## 2. 이미 있는 것

**[사실]** 서버는 자율 턴을 끊고 채팅을 다음에 돌리는 일을 한 번에 한다.

- 채팅 입력 `POST /api/v1/keepers/chat/stream` 은 `admission_intent.interrupt_token` 을 `Observed_turn_token` 으로 받는다(`lib/server/server_routes_http_keeper_stream.ml:403-428`).
- Owner 는 메시지를 대기열에 넣은 같은 명령 안에서 그 토큰의 턴을 끊는다.
  끊었으면 다음 슬롯을 채팅에 준다(`Cs_operator_chose_chat`, `lib/keeper/keeper_owner.ml:3158-3186`).
  토큰이 이미 끝난 턴의 것이면 아무것도 끊지 않는다. 메시지는 대기열 순서대로 돈다.
- 자율 턴이 이렇게 끊기면 턴 실패로 적지 않는다. 그 턴이 받은 자극은 소비하지 않는다
  (`interrupted_cycle_outcome`, `lib/keeper/keeper_heartbeat_loop.ml`: `stimuli_acked = false`).
- `GET /api/v1/keepers/turns` 는 Keeper 마다 `chat_control_token` 과 도는 턴의 `lane`, `interrupt_token` 을 준다.
  `lane` 은 `autonomous`, `chat_operation`, `maintenance` 셋이다(`lib/server/server_routes_http_keeper_control.ml:262-299`, `keeper_owner.ml` `turn_lane_to_string`).
- 권한은 새로 생기지 않는다. 채팅 입력과 「턴 끊기」(`/api/v1/keepers/turn/interrupt`)가 같은 검사 `with_keeper_access ~scope:Private_mutate` 를 쓴다.

## 3. 왜 좁혔었나

**[사실]** #54475(2026-11-23)가 TUI Steer 를 자기 요청으로 좁혔다.
그때 TUI 는 바쁜 Keeper 에 보낸 메시지를 모두 Steer 로 보냈고, 턴 목록 행의 토큰을 실었다.
11-23 12:30:07 에 `e-masc-the-leader` 가 `wkbl-web-leader` 에게 맡긴 요청이 `operator interrupted the turn` 으로 끊겼다.

원인은 둘이다.

1. 끊을 뜻 없이 보낸 메시지가 턴을 끊었다. #54481 이 Enter 는 대기열, `Alt+Enter`·`Ctrl+Enter` 만 Steer 로 나눠 이 원인을 없앴다.
2. 다른 사람이 답을 기다리는 대화 요청을 끊었다. 이 RFC 도 이 경우는 계속 끊지 않는다.

자율 턴은 답을 기다리는 사람이 없다. 끊겨도 받은 자극이 남아 다음 자율 턴이 다시 받는다.

## 4. 제안

**[제안]** Steer 를 누르면 화면이 대상을 이렇게 고른다.

| 돌고 있는 턴 | 싣는 대상 | 결과 |
|---|---|---|
| 자율 턴 (`lane = autonomous`) | 턴 목록 행의 `interrupt_token` | 끊고 채팅 대기열이 다음 차례를 받는다 |
| 이 화면이 보낸 요청 | 그 요청의 `operation_id` (지금과 같다) | 끊고 채팅 대기열이 다음 차례를 받는다 |
| 남이 보낸 대화 요청 (`chat_operation`) | 없음 | 대기열 (지금과 같다) |
| `maintenance` | 없음 | 대기열 (서버도 끊지 않는다) |
| 턴 목록을 못 읽음, 토큰 없음 | 없음 | 대기열 |

- 자율 턴이 먼저다. 자율 턴이 Keeper 를 잡고 있으면 이 화면이 앞서 보낸 요청은 대기열에 있을 뿐 돌고 있지 않다.
  그 요청의 `operation_id` 를 실으면 아무것도 끊지 못한다. 서버 주석도 이 경우를 적어 두었다(`keeper_owner.ml` `Submit_interactive_operation`).
- 끊은 뒤 다음 슬롯은 채팅 대기열이 받는다. Steer 는 메시지를 대기열 맨 앞으로 옮기지 않는다.
  보통은 이 메시지 하나만 기다리므로 바로 돈다. 앞에 다른 메시지가 있으면 그 뒤에 돈다.
  맨 앞으로 옮기는 「다음에 실행」(`Run_next_operation`)은 관리자 권한이라 Steer 에 섞지 않는다.

- 대상은 `/api/v1/keepers/turns` 행에서만 읽는다. 다른 목록의 `active_turn` 은 Owner 토큰의 출처가 아니다.
- 모르는 `lane` 값은 자율 턴으로 치지 않는다. 대기열로 보낸다.
- TUI 는 대기열로 보냈을 때 이유를 알린다. 남의 요청이나 정리 작업이 돌 때와, 턴 목록에 도는 턴이 아직 없을 때를 나눠 말한다.

바뀌는 곳:

- TUI: `Update_nav.resolve_steer` 가 `Steer_autonomous_turn { control_token; interrupt_token }` 을 더 낸다.
  토큰은 `Fleet_store.owner_turn_for` 로 턴 목록 행에서만 읽는다.
  `Wire_fleet.submit_mode` 에 같은 이름의 생성자가 생기고, `interrupt_token` 을 싣고 `operation_id` 는 `null` 로 보낸다.
- 대시보드: 턴 목록을 읽을 때 `lane` 이 `autonomous` 인 행만 `interrupt_token` 을 남긴다.
  Steer 는 누를 때마다 턴 목록을 새로 읽는다. 읽는 동안에는 같은 초안을 다시 보내지 않는다.
  읽기가 실패해도 워크스페이스가 바뀐 흔적이 없으면, 이미 받은 control token 으로 전처럼 보낸다.
  이때 대상은 이 탭의 요청이고, 없으면 대상 없이 대기열로 간다.
  읽기가 워크스페이스가 바뀐 것을 보여 주면 보내지 않는다.
  대상은 `SteerTarget = operation | autonomous_turn` 합타입이다.

## 5. 끊긴 자율 턴에서 남는 것

- **[사실]** 도구가 이미 낸 효과는 남는다. 파일, PR, Board 글 같은 것이다.
- **[사실]** 받은 자극은 소비되지 않는다. 다음 자율 턴이 다시 받는다.
  끊긴 주기 뒤에는 바로 다시 돌지 않는다(`next_cycle_starts_now`). 자극은 다음 주기나 다음 깨움까지 기다린다.
- **[추정]** 대화 맥락도 대부분 이어진다.
  12-11 에 서버 재시작으로 끊긴 자율 턴 하나를 보았다.
  다음 턴의 입력은 끊긴 턴 마지막 요청 입력의 약 80% 크기로 시작했다.
  재시작과 운영자 interrupt 가 같은 길로 저장되는지는 보지 않았다.
- **[확인 필요]** 구현 뒤 scratch 서버에서 자율 턴을 Steer 로 끊는다.
  다음 턴 입력에 끊긴 턴의 도구 결과가 있는지 본다.

## 6. 하지 않는 것

- 도는 턴을 끊지 않고 본문을 끼워 넣는 Steer. Codex 의 `turn/steer` 나 Claude Code 처럼 다음 도구 결과 뒤에 사람 메시지를 싣는 방식이다.
  긴 자율 턴에는 이쪽이 낫다. 다만 그 채팅 작업을 누가 언제 끝낸 것으로 볼지 정해야 한다. 따로 RFC 로 낸다.
- 남이 보낸 대화 요청을 끊는 Steer. 꼭 끊어야 하면 「턴 끊기」가 이미 있다.
- 서버 변경. 2절의 길을 그대로 쓴다.
- Steer 가 아무것도 끊지 못했다는 알림. 서버는 `signalled = false` 를 돌려주지만 두 화면 모두 아직 보여 주지 않는다.
  턴 목록을 읽은 뒤 그 턴이 끝났으면 메시지는 대기열에서 차례대로 돈다. 따로 고친다.

## 7. 확인 방법

- TUI: 서버 왕복 시험(`test_server_wire_roundtrip`)이 자율 턴 대상 Steer 를 서버 파서로 읽는다.
  결과가 `Interactive { target = Some (Observed_turn_token _) }` 인지 본다.
- 대시보드: Steer 가 자율 턴 행일 때만 `interrupt_token` 을 싣고, `chat_operation` 행이면 싣지 않는지 vitest 로 본다.
- 실측: scratch 서버에서 자율 턴 도중 Steer 를 보낸다.
  그 턴이 interrupted 로 끝나고, 다음 턴이 보낸 메시지로 시작하는지 로그와 화면으로 본다.
