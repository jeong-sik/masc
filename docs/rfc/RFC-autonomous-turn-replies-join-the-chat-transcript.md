---
rfc: "autonomous-turn-replies-join-the-chat-transcript"
title: "자율 턴의 답도 대화 기록에 한 줄로 이어 쓴다"
status: Draft
created: 2026-12-01
updated: 2026-12-01
author: claude
related: ["native-keeper-chat-clients", "discord-server-binding-and-passive-reading"]
---

# 자율 턴의 답도 대화 기록에 한 줄로 이어 쓴다

## 읽기 전에 — 말의 뜻

- **직접 대화**: 사람이나 다른 Keeper 가 보낸 메시지에 Keeper 가 답하는 턴. 답은 대화 저장소(`<base_path>/.masc/keeper_chat/<keeper>.jsonl`)에 `terminal_result` 행으로 남는다.
- **자율 턴**: 예약·백로그로 Keeper 가 스스로 깨어 도는 턴(`Turn_record.Autonomous`). 답은 모델 대화 기록(`history.internal.jsonl`)과 raw trace 에 남는다.
- **페이지 API**: `GET /api/v1/keepers/:k/chat/history/page`. 대화 저장소의 행을 파일 순서대로 잘라 준다.
- **전체 기록 API**: `GET /api/v1/keepers/:k/chat/history`. 직접 대화 최근 창에 자율 턴을 읽을 때 붙여 준다.
- **대화 창**: `Keeper_chat_store.load` 가 대화 파일 끝 4 MiB 에서 고른 최근 user·assistant·request_failure 100행(`keeper_chat_store_history_window.ml`). 사람·다른 Keeper·연결 채널의 행이 모두 들어간다. 모델 프롬프트와 여러 도구가 읽는다.

## 0. 요약

- 자율 턴의 답은 게시 도구를 쓰지 않으면 어느 화면에도 나오지 않는다. 대시보드·TUI·네이티브 앱 RFC 가 모두 페이지 API 만 읽는데, 페이지 API 는 자율 턴을 싣지 않는다.
- 자율 턴의 최종 판정이 나면 대화 저장소에 답 행이나 실패 행 하나를 쓴다. 쓰는 자리는 판정 한 곳이고, 갈래마다 쓸지 말지를 표로 정한다(D1, D2). 배달 키는 이미 있는 `Autonomous_turn turn_ref`, 자리는 `Terminal_result`·`Settled_failure` 다. 그러면 저장소 하나가 직접 대화와 자율 턴을 일어난 순서대로 담고, 페이지 API·커서·캐시·신호는 그대로 둔 채 자율 턴을 싣는다.
- 대화 저장소는 모델 입력이기도 하다. 새 행은 대화 창과 Librarian 수집에서 뺀다. 모델이 보는 행의 종류는 바뀌지 않는다. 새 행이 4 MiB 창의 바이트를 차지하므로 창이 덮는 기간은 줄어든다(D4).
- 읽을 때 두 저장소를 섞던 길(전체 기록 API, `Keeper_autonomous_turn_source`)은 부르는 곳이 없으므로 지운다.

## 1. 운영자 결정 (2026-12-01)

- 대화 기록은 직접 대화와 자율 턴을 따로 보지 않고 한 줄로 잇는다. 자율 턴이 빠지면 기록이 군데군데 비어 보인다.
- 자율 턴을 가리는 별도 보기는 이 RFC 에 넣지 않는다.

### 1.1 다른 RFC 와의 관계

- `native-keeper-chat-clients`: 앱은 페이지 API 로 기록을 읽는다(그 RFC 의 1.1 표). 앱이 ATD 로 정의할 기록 행에 배달 키 `autonomous_turn` 과 자리 `terminal_result` 의 조합이 들어가야 한다.
- `a-keeper-takes-every-waiting-message-in-one-turn`: 큐가 메시지를 어느 턴에 넣는지는 바꾸지 않는다. 이 RFC 는 턴이 끝난 뒤의 기록만 다룬다.
- `discord-server-binding-and-passive-reading`: 그 RFC 도 대화 저장소에 "화면과 기록에는 남지만 모델 입력의 일부에서는 빠지는 행"을 더한다. 4층 1(#55944, 병합)이 행에 `disposition = Passive_row` 를 남기기 시작했다. 그 RFC 2.2 는 owner-direct 최근 대화 미리보기에서 한도를 적용하기 전에 passive 행을 거르고, `keeper_surface_read` 로는 읽게 둔다. 이 RFC 의 답 행은 대화 창 전체에서 빠지고 `keeper_surface_read` 로도 읽히지 않는다(D4). 거르는 자리와 대상이 다르므로 두 필터를 합치지 않는다. 두 번째로 구현하는 쪽이 다른 쪽의 자리를 PR 본문에 적는다.

## 2. 지금 동작

### 2.1 사건

2026-11-30 17:57:07~17:57:43 KST 에 code-reviewer 의 자율 턴 24242 가 36초 동안 돌았다.
`tool_execute` 한 번과 `masc_keeper_delegate` 두 번을 부르고, "08:57Z 순회 결과입니다." 로 시작하는 답을 냈다.
대시보드 대화 탭에는 내용 없는 「자율 턴」 진행 카드만 잠깐 떴다. 턴이 끝나자 카드는 사라졌고, 답은 대화 목록에 나오지 않았다.

### 2.2 자율 턴의 답이 사는 곳

- 답은 `Internal_assistant` 로 `history.internal.jsonl` 에 간다(`keeper_unified_turn_execution.ml:279`, 11-05 #48559).
- 대화 저장소에 `Autonomous_turn` 키로 쓰는 행은 승인으로 이어진 턴의 입력 연결 행과 도구 호출 행뿐이다(11-10 #50759). 행의 주인 규칙도 이것만 허락한다. "autonomous turn owns only its input binding and tool rows"(`keeper_chat_store_delivery_rules.ml:96`).
- 예외는 Keeper 가 `keeper_surface_post` 로 직접 게시한 답이다. 게시 대상 넷(native `:1839`, Discord `:1894`, Slack `:2003`, 대시보드 `:2539`, 모두 `keeper_tool_in_process_runtime.ml`)이 모두 `append_assistant_message_result` 로 그 턴의 `turn_ref` 와 대상 surface 를 단 assistant 행을 쓴다. `delivery_provenance` 는 달지 않는다. 이 답은 지금도 보인다.

### 2.3 화면이 읽는 곳

| 읽는 쪽 | 부르는 API | 자율 턴 답 |
|---|---|---|
| 대시보드 Keepers 대화 탭 (11-24 #54576) | 페이지 API (`keepers-api.ts`) | 게시한 답만 |
| TUI v2.5 (11-22 #54401) | 페이지 API (`store/cmd.ml` `Get_chat_history`) | 게시한 답만 |
| 네이티브 앱 (RFC Draft) | 페이지 API | 게시한 답만 |
| 전체 기록 API | 제품 코드 호출처 0 | 읽을 때 붙임 |

페이지 API 는 처음부터 자율 턴을 뺐다(08-13 #28551).
그때 약속은 "처음에 전체 기록 API 로 자율 턴까지 받고, 그보다 오래된 직접 대화만 페이지로 받는다" 였다.
이 짝 약속은 PR 본문에만 있었다. 새 클라이언트 둘이 페이지 쪽만 가져가면서 게시하지 않은 자율 턴 답이 모든 화면에서 빠졌다.

### 2.4 대화 저장소는 모델 입력이기도 하다

- 직접 턴 프롬프트의 "최근 대화"는 #55966 이후 `load_all` 로 파일 전체를 읽는다. `recent_direct_conversation_of_messages` 가 passive 행을 제외한 뒤 본문이 있는 assistant 행을 배달 키와 상관없이 담고 최근 8줄을 고른다. `keeper_turn.ml` 의 `direct_owner_conversation_context` 가 채널 없는 직접 답 턴에 이 결과를 넣는다.
- 대화 창은 user·assistant·request_failure 100행이다(`keeper_chat_store_history_window.ml:18`). code-reviewer 처럼 하루 572번 답하는 Keeper 의 답 행이 그대로 들어가면 약 4시간 만에 사람과의 대화가 창 밖으로 밀린다.
- `Keeper_chat_store.load` 의 창은 `keeper_tool_in_process_runtime.ml` 과 `keeper_chat_timeline_source.ml` 에서 읽는다. 위임 답 조회(`keeper_tool_surface_ops.ml`)는 `load_result` 로 창을 먼저 읽고 필요한 경우 `load_all_result` 로 넘어간다. 이 조회의 답 행은 작업의 배달 키로 한정된다. 전체 기록 API 의 읽기 경로는 D7 에서 지운다.
- Librarian 은 `Autonomous_turn` 키 행을 대화 거울로 보지 않고 모두 받는다(`librarian_unit_content.ml` `is_chat_only_provenance`). 자율 턴 답은 이미 내부 기록 조각으로 Librarian 에 들어간다.

## 3. 측정 (code-reviewer, 2026-11-30~12-01)

| 항목 | 값 | 출처 |
|---|---|---|
| 11-30(KST) 예약 채널 자율 턴 수 | 258 | `code-reviewer.decisions.jsonl`, `channel=scheduled_autonomous` |
| 11-30 글을 남긴 자율 턴 수 | 572 | `history.internal.jsonl` 의 `internal_assistant`, `turn_ref` 마다 정확히 하나 |
| 11-30 `history.jsonl` 행 | 18 (모두 직접 대화) | 같은 파일 묶음 |
| 11-30 `internal_assistant` 본문 | 평균 756자, 합계 약 43만 자. JSON 문자열로 적으면 710 KB | 답 행 본문의 상한 |
| 대화 저장소 `terminal_result` 행의 본문 밖 바이트 | 중앙값 351 B (203행) | 끝 4 MiB, `blocks` 를 뺀 값 |
| 답 행 바이트 상한(하루) | 약 0.93 MB | 710 KB + 572행 × 351 B. 게시로 끝난 턴(행 없음)까지 센 상한 |
| 첫 페이지(직접 대화 40행)의 시간 폭 | 11-30 09:40 ~ 12-01 09:06 (약 23시간) | 대화 저장소 끝 400줄 |
| 보관 중인 raw trace | 200개, 11.9 MB, 평균 61.1 KB | `keepers/code-reviewer/raw-traces/` |
| 대화 저장소 끝 400줄의 user 행 | 129, 그중 `turn_ref` 있는 행 0, `request_id` 키 98 | 같은 파일 |

대화 창이 읽는 파일 끝 4 MiB 의 내용이다(12-01 측정, 두 측정 스크립트는 PR 본문). "대화 행"은 본문이 있는 user·assistant 행이다.

| Keeper | 파일 크기 | 끝 4 MiB 가 덮는 기간 | 그 안의 대화 행 | 최근 대화 100행의 바이트·기간 |
|---|---|---|---|---|
| code-reviewer | 49.7 MB | 8.3일 | 771 | 175 KB, 2.4일 |
| context-reviewer | 42.8 MB | 3.0일 | 488 | 402 KB, 0.6일 |
| code-reviewer-brother | 55.2 MB | 3.1일 | 505 | 410 KB, 0.9일 |
| e-masc-the-leader | 16.7 MB | 20.1일 | 1,226 | 145 KB, 2.6일 |

## 4. 제안

### D1. 자율 턴은 최종 판정에 따라 답 행을 쓰거나 쓰지 않는다

행은 receipt 를 쓴 턴만 쓴다. receipt 를 썼다는 것은 `Keeper_agent_run_receipt.finalize`(`keeper_agent_run.ml:2351`)를 지났다는 뜻이다. TurnRecord(`:2665`)도 그 뒤에 쓰이므로, 행은 "기록에 남은 턴"을 따라간다.

- 이 경계는 "provider 에 요청이 나갔다"와 다르다. `run_named` 안에서 요청 전에 거절된 시도(공식 client 의 pre-turn 인증 확인 실패, guidance 준비 실패, 요청 전 `InvalidConfig`·`Media` 거절, `Keeper_attempt_dispatch.Rejected_before_dispatch`)도 `finalize` 를 지나 receipt 를 남긴다. Agent Core 는 요청 전 거절도 실패 관측으로 남길 수 있다(`keeper_turn_driver_try_provider.ml` 의 `observe_uncaptured_failure`). 공식 client 는 prompt 를 보내기 전 거절에 관측을 만들지 않는다(`keeper_turn_driver.ml` 의 `official_client_observation`). 두 경우 모두 receipt 생성 여부로 행을 결정한다.
- 이런 턴은 D1 표의 다른 `Error` 갈래와 똑같이 다룬다. rest 나 deferred lane 이 아니면 실패 행을 쓴다. 인증·설정 문제는 운영자가 고칠 실패이므로 대화에 보인다.
- 같은 원인이 깨어날 때마다 반복되면 실패 행도 턴마다 붙는다. 출처가 `turn_ref` 라서 행 수는 턴 수를 넘지 않는다. 묶거나 줄이는 장치(dedup·cap)는 두지 않는다. 반복은 원인을 고쳐 멈춘다.
- "요청이 나갔다"를 경계로 삼는 안(시도 단위 `Keeper_attempt_dispatch` 를 settlement 까지 올림)은 고르지 않았다. 새 연결 코드가 들고, 운영자가 고칠 인증·설정 실패가 대화에서 빠진다.

- 지금 `turn_state.degraded_retry_settled` 는 이 판별에 쓸 수 없다. receipt 전에 끝나는 여섯 출구(context 준비, tool 설정, checkpoint admission, gate evidence, 권한 gate, 소비하지 못한 continuation)도 `not_dispatched` settlement 를 만들고, 그 값도 `Some` 으로 올라간다(`keeper_unified_turn_execution.ml:328-339`, `keeper_agent_result.ml:141`). 이 출구들은 `keeper_agent_run.ml:1229` 까지에 있다.
- 그래서 `Keeper_agent_result.turn_settlement` 를 닫힌 합타입으로 바꾼다. `not_dispatched` 의 lane·spend 칸은 늘 빈 값이므로 생성자에서 뺀다.

  ```ocaml
  type turn_settlement =
    | Before_receipt of Agent_core.Error.t
    | Receipted of
        { result : (run_result, Agent_core.Error.t) result
        ; degraded_retry_applied : Keeper_error_classify.degraded_retry option
        ; degraded_retry_deferred : Keeper_error_classify.degraded_retry option
        ; spend : Keeper_turn_spend.attempt list
        ; settled_start : Keeper_unsettled_spend.settled_start option
        }
  ```

- `Before_receipt` 는 행을 쓰지 않는다. 이 턴은 receipt 도 TurnRecord 도 남기지 않는, 기록상 돌지 않은 턴이다. 그 실패는 지금처럼 Keeper 상태와 결정 기록에 남는다. 권한 gate 처럼 흐름을 막는 출구가 섞여 있어, 대화에 실패로 보이면 실패가 아닌 것까지 실패로 읽힌다. phase gate 에서 끝난 턴(`Turn_cancelled`·`Turn_skipped`, `keeper_unified_turn.ml:1397`)은 settlement 가 없으므로 쓰지 않는다.
- 이 타입을 쓰는 곳은 정의(`keeper_agent_result.ml`·`.mli`) 밖에 `lib/keeper/` 의 `keeper_agent_run`(`.ml`·`.mli`)·`keeper_agent_run_receipt`·`keeper_turn`·`keeper_unified_turn`·`keeper_unified_turn_execution`·`keeper_unified_turn_success.mli`·`keeper_unified_turn_types`(`.ml`·`.mli`)와, 레코드를 직접 만드는 시험 `test/test_keeper_terminal_reason_typed.ml:1599` 다. `keeper_memory_os_recall` 의 `turn_settlement_status` 는 이름만 비슷한 다른 타입이다. 모두 2층에서 같이 고친다.

`Receipted` 턴은 `run_turn` 의 최종 판정마다 행을 정한다. 모든 갈래를 적고 `_` 로 묶지 않는다.

| 최종 판정 | 대화 저장소 | 이유 |
|---|---|---|
| `Ok`, `Visible_reply` | 답 행. 본문은 최종 답, 저장하는 `blocks` 는 없다 | 지금 어디에도 보이지 않는 경우다. stop reason 이 `InputRequired` 인 턴도 여기로 온다(`keeper_turn_outcome.ml:46`) |
| `Ok`, `Terminal_effect_settled` | 쓰지 않는다 | 게시 대상 넷이 모두 그 턴의 `turn_ref` 를 단 행을 이미 썼다(2.2) |
| `Ok`, `No_visible_reply`, 도구 호출 있음 | 상태 행. 본문은 빈 문자열이고 `blocks` 는 `[Status { kind = No_visible_reply }]` 하나다 | 일은 했지만 말은 없던 턴이다. 빈 본문 행은 `blocks` 가 있어야 읽힌다(`keeper_chat_store_line_decode.ml:346`). 도구 기록은 저장하지 않는다(D5). 승인으로 이어진 턴도 같다. 도구 투사가 버려져도 이 행은 남는다 |
| `Ok`, `No_visible_reply`, 도구 호출 없음 | 쓰지 않는다 | 보일 말도 일도 없다. 본문과 구조 데이터가 모두 빈 행은 그 행이 든 페이지 전체를 `Invalid_row` 로 깨뜨린다 |
| `Ok`, `Continuation_checkpoint`·`Awaiting_gate_approval` | 쓰지 않는다 | 턴이 이어진다. 이어진 턴이 끝날 때 이 표대로 쓴다 |
| `Error`, input_required(`EC.is_input_required_error`, `keeper_unified_turn.ml:916`) | 답 행. 본문은 그 질문 | 운영자가 답해야 할 질문이다. 이벤트 버스의 `agent_input_required`(`keeper_event_bridge.ml:314`)는 실시간 신호뿐이고 저장되지 않는다 |
| `Error` → `Turn_rested`(`provider_rest_of_failure`·`seat_contention_rest_of_failure`) | 쓰지 않는다 | 실패가 아니다. 날짜가 정해진 할당량 거절이나 좌석 경합으로 쉬는 것이다. 쉬는 상태는 Keeper 상태에 나온다 |
| `Error` → `Failed`, `deferred_runtime_lane = Some _` | 쓰지 않는다 | 다른 lane 재시도가 새 턴 번호, 곧 다른 `turn_ref` 로 돈다. 그 턴이 이 표대로 자기 행을 쓴다 |
| `Error` → `Failed`, `deferred_runtime_lane = None` | `request_failure` 행 | 직접 대화의 실패 행과 모양이 같다 |
| `Eio.Cancel.Cancelled`(운영자 중단, 서버 종료) | 쓰지 않는다 | 취소된 fiber 의 I/O 는 다시 `Cancelled` 를 던진다. `Eio.Cancel.protect` 로 감싸면 서버 종료가 쓰기를 기다린다. 진행 중 카드는 지금처럼 취소로 끝난다(`Keeper_autonomous_stream.Cancelled`) |
| 그 밖의 예외가 `run_once` 밖으로 나감 | 쓰지 않는다 | 판정에 닿지 못한 턴이다. 서버 중단 빈칸(D2)과 같은 종류로 받아들인다 |

- 답 행의 출처는 `{ delivery_key = Autonomous_turn turn_ref; transcript_slot = Terminal_result }`, 실패 행은 `transcript_slot = Settled_failure` 다. 출처 색인은 같은 출처의 행을 둘 받지 않으므로 같은 턴을 다시 쓰면 `Already_present` 다.
- 행의 `ts` 는 판정 시각이다. 그래야 파일 순서와 `ts` 순서가 같다.
- 행의 `surface` 는 비운다. 어느 채널에도 게시한 말이 아니다.
- "도구 호출 있음"은 `run_result.tool_calls` 가 비어 있지 않다는 뜻이다(`Keeper_agent_result.tool_call_count`).

### D2. 쓰는 자리는 최종 판정 한 곳이고, 도구 투사와 따로 쓴다

- 쓰는 자리는 `Keeper_unified_turn` 의 최종 판정(`keeper_unified_turn.ml:915` `match run_result with`) 하나다. 모든 자율 턴의 판정이 여기서 정해진다. 답 본문, `turn_outcome`, 도구 호출 목록은 이미 `turn_state.degraded_retry_settled` 의 settlement 로 올라온다(`keeper_unified_turn_execution.ml:339`). D1 의 합타입으로 바꾼 뒤에는 `Receipted` 일 때만 쓴다.
- 판정을 행으로 바꾸는 함수는 D1 표를 그대로 옮긴 전체 함수다. 결과는 닫힌 합타입이다.

  ```ocaml
  type autonomous_reply =
    | Reply of { text : string }  (* Terminal_result, assistant, blocks 없음 *)
    | No_reply_after_tools         (* Terminal_result, assistant, 본문 "",
                                      blocks = [Status { kind = No_visible_reply }] *)
    | Failure of { summary : string } (* Settled_failure, request_failure *)

  (* verdict 는 D1 표의 왼쪽 열을 담는 1층의 닫힌 타입이다 *)
  val reply_of_verdict : verdict -> autonomous_reply option
  ```

- 쓰기는 한 줄 쓰기 `append_line_once` 로 한다(D3). 새로 붙은 행(`Appended`)이면 `announce_if_appended` 가 `keeper_chat_appended` 를 한 번 낸다. 이미 있던 행(`Already_present`)이면 내지 않는다. TurnRecord 를 쓸 때 내던 자율 턴용 신호(`keeper_turn_record_writer.ml:76`)는 지운다. 남겨 두면 행이 생기기 전에 신호가 가고, 답 행이 있는 턴은 신호가 두 번 간다.
- 도구 투사는 지금처럼 승인으로 이어진 턴에서만 돈다(`Hitl_approved` 가 있을 때만 `tool_projection = Some _`, `keeper_unified_turn_execution.ml:171-178`). 답 행 쓰기는 투사 결과와 상관없다. 투사가 `Mapping_rejected`·`Input_binding_unavailable`·`Append_failed` 로 버려져도 잃는 것은 도구 행뿐이다. 그 경고 로그(`:578`)는 지금 그대로다.
- 승인 없이 도는 보통 턴은 도구 행을 따로 쓰지 않는다. 입력 연결 행은 gate 가 준비한 입력이 있어야 만들 수 있는데, 보통 턴에는 그 입력이 없다. 도구 기록은 D5 대로 페이지 렌더가 붙인다. 턴 하나에 행 하나면 대화 창 계산(D4)도 단순하다.
- 쓰기가 실패하면 저장소가 `report_store_failure` 로 실패를 남긴다(이미 있는 경로). 턴의 판정은 바꾸지 않는다. 턴은 이미 일어났고 TurnRecord 와 내부 기록에 남아 있다. 화면에서는 그 턴이 빠진다.
- TurnRecord 를 쓴 뒤 판정에 닿기 전에 서버가 죽으면 그 턴의 답 행은 영영 없다. 되살리는 읽기 경로는 D7 에서 지운다. 이 빈칸은 서버가 죽은 시점에만 생기므로 받아들인다.

### D3. 행의 주인 규칙을 바꾼다

"자율 턴은 입력 연결과 도구 행만 가진다"를 "자율 턴은 입력 연결, 도구 행, 그리고 `Terminal_result` 나 `Settled_failure` 행 하나를 가진다"로 바꾼다. 고치는 곳은 넷이고 모두 같은 변경에서 고친다.

- 쓰기 전 검사 `validate_delivery_slot_owner`(`keeper_chat_store_delivery_rules.ml:96`)
- 읽을 때 검사 `validate_delivery_fields`(같은 파일 `:126`). 이 검사에 걸린 행은 출처 색인이 그 키를 오염(poison)으로 표시한다.
- 한 줄 쓰기 `append_line_once`(`keeper_chat_store_append_primitives.ml:7`). 지금은 `Autonomous_turn` 행을 모두 거절한다. `(Autonomous_turn _, Terminal_result | Settled_failure)` 만 받고, 입력 연결·도구 자리는 지금처럼 "binding-aware batch writer" 로 거절한다.
- 대시보드 `decodeKeeperChatDeliveryProvenance`(`keeper-delivery-provenance.ts:259`)

고치지 않는 곳과 이유다.

- 묶음 쓰기 검사 `validate_autonomous_candidates`(`keeper_chat_store_append_once.ml:114`)는 지금처럼 입력 연결 행을 정확히 하나 요구한다. 답 행은 묶음으로 쓰지 않는다. 묶음 안의 답 자리는 지금처럼 거절한다.
- 출처 색인 `register_autonomous_inputs`(`keeper_chat_store_provenance_index.ml:152`)는 `Terminal_result`·`Settled_failure` 를 이미 건너뛴다. 입력 연결 없는 답 행이 키를 오염시키지 않는다.
- TUI 디코더는 주인 규칙을 따로 보지 않는다(`wire_fleet.ml`).

되돌리기: 2층(쓰기)을 배포한 뒤 되돌릴 수 있는 가장 낮은 층은 2층이다. 2층만 되돌리면 새 답 행이 더 생기지 않고, 이미 쓴 행은 1층 규칙으로 계속 읽힌다. 2층이 쓴 행이 파일에 남아 있는 동안 1층은 되돌리지 않는다. 1층 없이 그 행을 읽으면 그 행이 든 페이지가 `Invalid_row` 로 깨진다.

### D4. 모델이 보는 내용은 바꾸지 않는다

**대화 창.** 대화 창에서 자율 턴 답 행과 실패 행만 뺀다. 사람·다른 Keeper·연결 채널의 행, passive 행, 기존 자율 턴 입력 연결·도구 행은 지금처럼 다룬다.

- `history_window` 의 `push` 에서 행을 제외한 뒤 100행 한도를 센다. 판정은 배달 출처 `(Autonomous_turn _, Terminal_result | Settled_failure)` 두 조합에 한정하고, 모델 입력으로 가는 아래 경로도 같은 판정을 쓴다.
- `keeper_chat_timeline_source.ml` 은 `load` 를 읽어 agent timeline 을 만든다. 대시보드 agent API(`server_dashboard_http_agent_api.ml:390`)와 MCP 가 이 목록을 보여 준다. 이 목록에는 지금도 자율 턴 답이 없고, 이 RFC 뒤에도 없다. 자율 턴 답은 대화 탭에서 본다.

**직접 턴 최근 대화.** `load_all` 의 전체 기록은 페이지 등에도 쓰인다. 직접 턴용 `recent_direct_conversation_of_messages` 에서만 위 판정을 적용해 새 행을 거르고, 그 뒤 기존 passive 제외와 최근 8줄 선택을 한다.

**4 MiB 창.** 대화 창은 파일 끝 4 MiB 안의 행에서 고른다(`tail_read_bytes`, `keeper_chat_store_history_window.ml:59`). 모델 입력에서 빠지는 답 행과 실패 행도 이 4 MiB 를 차지한다. 바이트 한도는 그대로 둔다.

- 3장 표 기준으로 최근 대화 100행이 4 MiB 안에 남는 한계를 셌다. "지금 하루 바이트 × 100행 기간"을 4 MiB 에서 뺀 여유를 100행 기간으로 나눴다.

  | Keeper | 견디는 자율 답 양(하루) |
  |---|---|
  | code-reviewer | 약 1.24 MB |
  | e-masc-the-leader | 약 1.40 MB |
  | code-reviewer-brother | 약 3.3 MB |
  | context-reviewer | 약 5.6 MB |

- code-reviewer 의 답 행은 11-30 기준 하루 약 0.93 MB 이하다(3장, 본문과 행 메타데이터를 합친 행 바이트). 답 행만 비교하면 한계 1.24 MB 까지 약 1.3배 여유다. 실패 행의 빈도와 크기, 다른 세 Keeper 의 자율 답 양은 재지 않았다.
- 한계를 넘으면 최근 대화 100행 가운데 오래된 쪽이 창 밖으로 밀려 모델 입력에서 빠진다. 지금 도구 행이 창을 차지해 생기는 일과 같은 종류다. 여유가 얇으므로 8장에 열린 질문으로 둔다.
- 4 MiB 를 넘어 직접 대화 행이 빠지면 `has_more` 가 이미 `true` 다(`from > 0 || evicted`). 지금도 파일이 17~55 MB 라 이 표시는 늘 켜져 있다.
- 행 수를 셀 때까지 파일을 거슬러 읽는 방식은 고르지 않는다. 턴마다 최대 55 MB 를 읽게 된다.

**`keeper_surface_read`.** 이 도구는 대화 저장소 페이지를 행 수 한도(최대 100, `Keeper_surface_read.max_limit`)로 자른 뒤 lane 으로 거른다(`keeper_surface_read.ml:166`). 답 행은 `surface` 가 비어 있으므로 어느 lane 으로 읽어도 나오지 않는다(`:171`). 일부러 빼는 것이고, 코드는 바꾸지 않는다.

- 대가: 답 행과 실패 행도 도구 행처럼 페이지 자리를 차지한다. code-reviewer 의 끝 4 MiB 는 하루 약 356행이다. 답 행이 하루 최대 572행 붙으면 100행 페이지가 덮는 기간은 약 6.7시간에서 약 2.6시간으로 준다. 이 계산에는 실패 행이 빠져 있다. 모델은 `has_more`·`next_cursor` 로 더 읽는다.
- lane 으로 먼저 거른 뒤 한도를 적용하는 변경은 도구 행에도 걸린 지금 동작이라 이 RFC 에 넣지 않는다(6장).

**대기 메시지.** `load_observation` 색인은 말이 있는 assistant 행의 `turn_ref` 와 배달 키를 "답함"으로 센다(`keeper_chat_observation_index.ml:75-122`). 대기 목록은 user 행만 보고, 같은 `turn_ref` 나 같은 배달 키의 user 행이 있을 때만 지워진다. 자율 턴 답 행은 `Autonomous_turn` 키이고 그 `turn_ref` 를 가진 user 행이 없으므로 사람의 대기 메시지를 지우지 않는다. 1층 시험으로 고정한다.

**Librarian.** `librarian_unit_content.ml` 의 `keep_chat_row` 에서 같은 판정을 역할 분기 앞에 적용한다. 그래야 assistant 답과 `Request_failure` 가 모두 빠진다. `is_chat_only_provenance` 로 들어오는 기존 자율 도구 행은 계속 읽는다. 같은 답은 내부 기록 조각으로 이미 들어온다.

대화 창, 직접 턴 최근 대화, Librarian 의 제외는 1층에서 적용한다. 새 행은 2층부터 쓴다.

### D5. 도구 기록의 출처는 페이지 렌더 하나다

- 자율 턴 행은 도구 기록(`Trace` 블록)을 저장하지 않는다. 페이지 렌더가 `turn_ref` 로 trajectory 에서 `Trace` 블록을 붙인다(`keeper_chat_store_turn_transcript.ml:9`, `keeper_chat_projection.ml:81-90`). 렌더는 본문을 보지 않고 모든 `Assistant`·`Request_failure` 행에 붙이므로, 저장까지 하면 같은 도구가 두 번 실린다.
- 직접 대화의 답 행도 같다. 저장하는 `blocks` 는 본문 블록·미디어·`Status` 뿐이고(`server_routes_http_keeper_stream.ml:1277` `persisted_reply_blocks`), 도구 기록은 렌더가 붙인다.
- trajectory 출처는 trace id 마다 최근 500줄이다(`Server_dashboard_http_keeper_read_limits`). 그보다 오래된 턴은 답 행이면 본문만, 상태 행이면 "답 없이 끝남" 상태만 보인다.
- 상태 행의 `Status` 블록에 쓸 `Keeper_chat_blocks.status_kind` 생성자 `No_visible_reply` 를 더한다. 지금은 `Continuation_checkpoint`·`Awaiting_gate_approval` 둘뿐이다. 이 값은 대화 저장소와 이벤트 기록이 같이 쓰는 저장 이름(`status_kind_to_label`)이므로, 읽는 쪽(디코드)은 1층에서 먼저 더한다. 그래야 2층 행을 1층 서버가 읽는다.
- 승인으로 이어진 턴은 도구 행(투사)과 상태 행의 `Trace` 를 같이 갖는다. 직접 대화의 operation 답도 도구 행과 답 행을 같이 쓴다(`server_keeper_operation_transcript.ml` `persist`). 대시보드가 이 조합을 한 번만 그리는지는 3층에서 확인한다.

### D6. 화면은 자율 턴 답을 직접 대화의 답과 같은 자리, 같은 모양으로 그린다

- 대시보드는 배달 키가 `autonomous_turn` 인 `terminal_result` 행을 assistant 답으로, `settled_failure` 행을 실패 행으로 그리고 「자율 턴」 표시를 단다. 턴 도중에 받은 메시지가 바로 위에 놓여 그 메시지에 대한 답처럼 읽히므로 이 표시는 빼지 않는다.
- 표시는 배달 출처로만 정한다. 게시 도구로 올린 행(2.2)은 출처가 없으므로 「자율 턴」 표시가 붙지 않는다. 그 행은 지금처럼 게시한 대상(Discord·Slack·대시보드·native)의 lane 표시를 단다. 어느 턴이 게시했는지는 이 RFC 에서 화면에 드러내지 않는다.
- 「Memory & Internal」 보기 설정은 자율 턴 답을 가리지 않는다. 지금은 도구를 안 쓴 자율 턴이 기본 설정에서 숨는다(`chat-blocks.ts` `isInternalOnly`).
- 따로 접히는 자율 턴 카드(`chat-autonomous-card`)와 JSON 모양으로 자율 턴을 알아내던 분기는 지운다. 행의 배달 키가 종류를 정한다.
- 상태 행(`Status { kind = No_visible_reply }`)은 "답 없이 끝남" 표시와 붙은 `Trace` 의 도구로 그린다. 대시보드에서 고칠 곳은 셋이다.
  - 대화 탭의 행 디코더 `decodeHistoryRow`(`keepers-api.ts:750`)는 지금 `status` 블록을 옮기지 않는다.
  - `normalizeBlocks`(`keeper-state.ts:575`)와 `ChatStatusBlock`(`types/core.ts:957`)은 `continuation_checkpoint`·`external_effect_pending` 두 값만 받는다. `no_visible_reply` 를 더한다.
  - `api/schemas/keeper-chat-history.ts:225` 의 status 값 목록도 같이 고친다. 이 schema 는 모르는 값의 행을 거절한다.
  - 3층 전에는 상태 행이 본문 없이 붙은 `Trace` 의 도구만 가진 행으로 보인다. 페이지는 깨지지 않는다.
- 실패 행은 직접 대화의 실패 행과 같은 모양으로 그리고 「자율 턴」 표시를 단다.
- TUI 는 `chat_transcript.ml` 이 `Autonomous_turn` 키를 도구 묶음에만 쓴다. 답 행이 assistant 답으로 들어가게 한다.
- TUI 의 `Wire_fleet.chat_message`(`wire_fleet.mli`)는 `trace_tools` 는 읽지만 `Status` 블록은 읽지 않는다. 상태 종류만 담는 선택 필드를 더해 상태 행을 "답 없이 끝남" 으로 그린다. 실패 행은 이미 `Role_request_failure` 로 읽는다(`chat_transcript.ml:1568`).

### D7. 읽을 때 두 저장소를 섞던 길을 지운다

제품 코드 호출처가 없고, D1 뒤에는 대화 저장소가 같은 사실을 담는다.

- 서버: 경로 `Chat_history`·`Chat_initial_reply`, `Server_keeper_chat_history_read`, `autonomous_turn_json`, `keeper_chat_initial_reply_json`
- `Keeper_autonomous_turn_source`, `test/test_keeper_autonomous_turn_source.ml`, `test/stanzas/test_keeper_autonomous_turn_source.inc`
- `keeper_turn_record_writer.ml` 의 자율 턴 `chat_appended` (D2)
- 대시보드: `api/keeper.ts` 의 `fetchKeeperChatHistory`·`fetchKeeperChatHistoryPage`(시험에서만 부른다), `keeper-state.ts` 의 `autonomousTurnEntry`·`isAutonomousTurnEntry`·`chatHistoryEntriesFromRest`·`mergeServerHistoryEntries`, `types/core.ts` 의 `'autonomous_turn'` 출처. `api/schemas/keeper-chat-history.ts` 는 `keeper-state.ts` 가 `KeeperChatHistoryAttachment` 를 아직 쓰므로 쓰지 않게 된 부분만 지운다.
- TUI: `Wire_fleet.keeper_chat_history_path`, `Wire_fleet.decode_chat_history`(시험에서만 부른다)

## 5. 고른 이유와 버린 대안

### 5.1 클라이언트가 전체 기록 API 도 부른다 — 버림

- 열 때마다 직접 대화 100행과 자율 턴 최대 200개를 도구 기록과 함께 받는다. 직접 대화 행은 페이지와 겹쳐서 버린다.
- 대시보드·TUI·앱 세 곳이 같은 순서 규칙을 따로 구현한다.
- 자율 턴은 TurnRecord 보관 범위(200턴) 안에서만 보인다.

### 5.2 페이지 API 가 읽을 때 자율 턴을 끼운다 — 버림

- 페이지 크기를 약속할 수 없다. code-reviewer 의 첫 페이지는 23시간에 걸치고, 그 사이 자율 턴은 보관된 200턴을 거의 다 덮는다. 크기를 묶으려면 커서에 대화 파일 위치와 자율 턴 경계를 같이 담아야 한다.
- 순서의 근거가 없다. user 행 129개 중 `turn_ref` 를 가진 행이 없고, 98행은 답 행과 이어지지 않는 `request_id` 메시지다. 이 메시지와 자율 턴의 앞뒤는 두 저장소의 시각을 비교해야 정해진다.
- 5.1 처럼 200턴보다 오래된 자율 턴은 사라진다.

### 5.3 TurnRecord 에 "끝날 때의 대화 파일 위치"를 적고 읽을 때 끼운다 — 버림

- 순서는 정확해진다. 그러나 TurnRecord 모양이 바뀌어 기존 행을 엄격 디코드가 거절한다.
- 커서는 여전히 두 부분이어야 한다.
- 200턴 보관 한도 때문에 오래된 자율 턴은 여전히 사라진다. 운영자 결정(1장)의 "한 줄로 잇는다"를 지키지 못한다.

### 5.4 쓸 때 대화 저장소 하나에 모은다 — 고름

- 순서는 파일에 붙는 순서 하나로 정해진다. 시각 비교가 없다.
- 페이지 API·커서·캐시 열쇠·신호가 그대로다. 페이지 크기는 지금처럼 행 수로 묶인다.
- 대화 저장소는 보관 한도가 없으므로 자율 턴 답이 오래 남는다.
- 대가:
  - 주인 규칙을 지키는 네 곳을 고친다(D3).
  - `turn_settlement` 를 합타입으로 바꾸고 쓰는 곳(lib 9개 파일, 시험 하나)을 고친다(D1).
  - `status_kind` 에 생성자 하나를 더한다(D5).
  - 모델 입력에서 공통 판정을 대화 창, 직접 턴 최근 대화, Librarian 의 세 곳에 적용한다(D4).
  - 답 행도 4 MiB 창과 `keeper_surface_read` 페이지의 자리를 차지한다. 여유와 줄어드는 폭은 D4 에 셌다.
  - 답 본문이 모델 대화 기록과 대화 저장소 두 곳에 있게 된다. 직접 대화의 답도 이미 두 곳에 있다.
  - 대화 저장소가 커진다. code-reviewer 의 답 행 추정치는 11-30 기준 하루 572행, 약 0.93 MB 이하다. 실패 행은 별도로 잰다.
- #27014(08-05)의 "자율 턴 교환은 대화 저장소에 중복해 쓰지 않는다"는 모델 대화의 연속성에 대한 결정이다. D4 가 모델 입력을 지키므로 그 결정과 부딪히지 않는다.

## 6. 하지 않는 것

- 이미 지난 자율 턴은 대화 저장소에 채워 넣지 않는다. 옛 데이터를 옮기는 코드는 만들지 않는다. 배포 시점부터의 자율 턴만 기록에 나온다.
- 자율 턴을 가리는 보기 설정은 만들지 않는다(1장).
- 진행 중 카드가 비어 있던 일(11-30 17:57, 미리보기 없이 「자율 턴」 표시만 남음)은 다루지 않는다. 원인을 아직 모른다. 1층 PR 본문의 "남은 것"에 적는다.
- 대시보드 `mergeLatestHistoryPage` 는 새로 읽은 첫 페이지와 가진 행이 겹치지 않으면 그 사이를 비워 둔다. 지금도 있는 동작이다. 행이 자주 붙는 Keeper 에서 더 자주 생길 수 있으므로 3층 PR 본문의 "남은 것"에 적는다.
- 직접 대화의 행 모양은 바꾸지 않는다.
- 취소된 자율 턴, receipt 전에 끝난 자율 턴(`Before_receipt`), 판정에 닿지 못한 자율 턴은 행을 남기지 않는다(D1). 앞의 둘은 결정 기록과 Keeper 상태에, 마지막은 TurnRecord 에 남는다.
- 말도 도구도 없이 끝난 자율 턴은 행을 남기지 않는다(D1).
- `keeper_surface_read` 가 lane 으로 먼저 거른 뒤 한도를 적용하게 바꾸지 않는다. 도구 행에도 걸린 지금 동작이고, 바꾸려면 페이지 읽기가 행을 해석하며 세어야 한다.
- 대화 창이 행 수를 채울 때까지 파일을 거슬러 읽게 바꾸지 않는다(D4).

## 7. 단계

native stack 다섯 층이다. 층마다 자기 changelog 조각을 둔다.

1. **규칙과 모델 입력**: D3, D4. 아직 답 행을 쓰지 않으므로 동작은 바뀌지 않는다.
   → 확인:
   - 시험 저장소에 `(Autonomous_turn, Terminal_result)`·`(Autonomous_turn, Settled_failure)` 행을 넣으면 페이지에는 나오고, `load`·직접 턴 최근 대화·Librarian 수집에는 나오지 않는다.
   - 직접 대화 100행 뒤에 답 행 N개를 붙여도 그 바이트가 4 MiB 안에 있으면 `load` 가 직접 대화 100행을 모두 돌려준다.
   - 사람의 직접 대화 뒤에 본문이 있는 자율 답 8행 이상을 붙이고, `load_all` 을 사용하는 직접 턴 최근 대화 경로가 사람의 줄을 그대로 보존하는지 확인한다.
   - 답 행이 섞인 페이지를 `keeper_surface_read` 로 읽으면 어느 lane 이든 답 행이 0개이고 `next_cursor` 는 그대로 나온다.
   - `append_line_once` 가 `(Autonomous_turn, Terminal_result)` 를 받고, `(Autonomous_turn, Tool_call _)` 는 지금처럼 거절한다.
   - `Status { kind = No_visible_reply }` 블록을 가진 행이 엄격 디코드를 지난다.
   - 사람의 대기 메시지가 있을 때 같은 Keeper 의 자율 답 행을 붙여도 대기 목록이 그대로다.
2. **쓰기**: D1, D2.
   → 확인:
   - 승인 없이 도구도 안 쓴 `Visible_reply` 턴 하나가 답 행 하나를 쓰고, `keeper_chat_appended` 를 한 번 내고, 페이지에 나온다.
   - D1 표의 갈래마다 행이 표대로 생기거나 생기지 않는다. input_required·rest·deferred lane·lane 없는 실패를 각각 하나씩 시험한다.
   - receipt 전에 끝난 턴(`Before_receipt`)은 행을 쓰지 않는다. 권한 gate 거절과 context 준비 실패를 하나씩 시험한다.
   - `run_named` 안에서 요청 전에 거절된 턴(예: 요청 전 `InvalidConfig`)은 `Receipted` 로 분류되고 rest 나 deferred lane 이 없으면 실패 행 하나를 쓴다. 같은 거절이 이어진 두 턴은 행 둘을 쓴다.
   - 승인으로 이어진 턴에서 도구 투사가 `Projection_dropped` 여도 답 행이나 상태 행은 생긴다.
   - 도구를 쓴 `Reply` 행과 상태 행의 페이지 응답에 `Trace` 블록이 정확히 하나다.
   - 같은 턴을 두 번 쓰면 `Already_present` 이고 신호는 더 가지 않는다.
3. **대시보드**: D6 의 대시보드 부분.
   → 확인(vitest): 도구 없는 자율 턴 답이 기본 보기 설정에서 보이고, 페이지의 행 순서가 그대로 그려진다. 상태 행이 "답 없이 끝남"으로 그려진다. 도구 행과 `Trace` 를 같이 가진 승인 턴이 도구를 한 번만 그린다.
4. **TUI**: D6 의 TUI 부분.
   → 확인: 답 행을 받은 저장 상태가 assistant 답을 담는다. 상태 행을 받은 저장 상태가 상태 종류 `no_visible_reply` 를 담는다. 자율 턴 실패 행이 실패 행으로 담긴다. 화면 문구는 시험하지 않는다(헌장 `build_and_ci`).
5. **지우기**: D7.
   → 확인: 지운 이름이 `lib/ test/ dashboard/src` 에서 `rg` 로 0건이고, `dune build @check` 와 대시보드 type-check 가 통과한다.

## 8. 열린 질문

- code-reviewer 의 4 MiB 창 여유는 답 행만으로 계산하면 약 1.3배다(D4). 창을 넓히면 턴마다 읽는 양이 는다. 2층을 배포하고 한 주 뒤 답 행과 실패 행의 개수와 바이트를 각각 재고 합산한다. 여유가 1배 밑이면 창을 넓힐지 다시 묻는다.
- 5분마다 도는 Keeper 는 첫 페이지 40행이 거의 자율 턴으로 찬다. 운영자 결정(1장)대로 그대로 둔다. 배포 뒤 한 주 동안 화면을 보고 다시 묻는다.

## 부록 A. 독립 검토 (2026-12-01)

첫 초안을 코드와 대조한 검토에서 나온 지적과 반영한 자리다.

| 지적 | 반영 |
|---|---|
| 본문과 구조 데이터가 모두 빈 행은 페이지 전체를 `Invalid_row` 로 깨뜨린다 | D1 표 |
| 주인 규칙이 쓰기·읽기·대시보드 세 곳에도 있다 | D3 |
| 대화 저장소는 직접 턴 프롬프트·대화 창·Librarian 의 입력이다 | 2.4, D4 |
| 게시 도구를 쓴 턴은 이미 답 행이 있어 두 번 쓰인다 | 2.2, D1 의 `Terminal_effect_settled` |
| 쓰는 자리·예외·서버 중단 때의 빈칸이 정해지지 않았다 | D2 |
| 지우기 목록이 빠지거나 아직 쓰는 파일을 지운다 | D7 |
| 도구 기록의 출처는 raw trace 가 아니라 trajectory 500줄이다 | D5 |

## 부록 B. PR 리뷰 (context-reviewer, 2026-12-01)

head `29bd4f2` 리뷰의 지적과 반영한 자리다. 지적마다 코드를 다시 읽어 맞는지 확인했다.

| 등급 | 지적 | 확인 | 반영 |
|---|---|---|---|
| P1 | 묶음 쓰기는 승인으로 이어진 턴에서만 돈다. 묶음 검사는 입력 연결 행을 정확히 하나 요구한다. 도구가 없으면 신호도 없다 | 맞다(`keeper_unified_turn_execution.ml:171-178`, `keeper_chat_store_append_once.ml:114`, `:335`) | D2 쓰는 자리를 최종 판정 한 곳으로 옮기고 투사와 떼었다. D3 에 한 줄 쓰기 `append_line_once` 를 넣었다. §7 2층 확인 |
| P2 | `run_turn` 의 `Error` 갈래와 취소가 정해지지 않았다 | 맞다(`keeper_unified_turn.ml:916`, rest 판정, `deferred_runtime_lane`) | D1 표 |
| P2 | `keeper_surface_read` 는 한도 뒤에 거른다. 4 MiB 창은 거르기 전에 바이트를 쓴다 | 맞다(`keeper_surface_read.ml:166`, `keeper_chat_store_history_window.ml:59`) | D4 에 측정과 결정, §3 표, §7 1층 확인 |
| P3 | 게시한 답은 출처가 없어 「자율 턴」 표시가 없다. Slack 을 읽지 않았다 | 맞다. 게시 대상 넷이 모두 출처 없이 쓴다 | 2.2, D6 |
| P3 | 되돌리기 문장이 두 뜻으로 읽힌다 | 맞다 | D3 끝 문단 |
| 메모 | #55944 passive 행과의 관계, "대화 창은 직접 대화만 담는다"가 틀렸다 | 맞다. 창에는 연결 채널 user 행과 passive 행도 들어간다 | 1.1, 말의 뜻, D4 |

## 부록 C. PR 리뷰 2회차 (context-reviewer, 2026-12-01)

head `5bd8a06` 리뷰의 지적과 반영한 자리다. 지적마다 코드를 다시 읽어 확인했다.

| 등급 | 지적 | 확인 | 반영 |
|---|---|---|---|
| P2 | `degraded_retry_settled = Some _` 는 provider 까지 갔다는 뜻이 아니다. provider 전 출구도 `not_dispatched` 로 `Some` 이 된다 | 맞다(`keeper_unified_turn_execution.ml:328-339`, `keeper_agent_result.ml:141`) | D1 에 `turn_settlement` 합타입(`Not_dispatched` · `Dispatched`), §7 2층 확인 |
| P2 | `blocks` 규칙이 D1·D2·D5 에서 어긋나고, 렌더가 `Trace` 를 무조건 붙여 저장한 도구가 두 번 실린다 | 맞다(`keeper_chat_projection.ml:81-90`) | D5 에서 도구 기록의 출처를 렌더 하나로 정했다. 도구만 쓴 턴은 `Status { kind = No_visible_reply }` 상태 행이 된다. D1·D2 타입을 맞췄다. §7 2·3층 확인 |
| P3 | 4 MiB 여유의 단위가 다르다. 422 KB 는 본문 값이다 | 맞다. 422 KB 는 글자 수였고, JSON 문자열 바이트는 710 KB 다. 하루 글을 남긴 자율 턴도 258 이 아니라 572 였다(258 은 예약 채널만) | §3 표에 행 바이트(약 0.93 MB/일)를 더하고 D4 여유를 약 1.3배로 고쳤다. §8 열린 질문 |
| P3 | 승인으로 이어진 `No_visible_reply` 턴은 투사가 버려지면 흔적이 없다 | 맞다 | 그 턴도 상태 행을 쓰도록 D1 표를 합쳤다 |
| 권고 | 자율 답 행이 사람의 대기 메시지를 지우지 않는다는 읽기를 남긴다 | 맞다(`keeper_chat_observation_index.ml:75-122`) | D4 「대기 메시지」, §7 1층 확인 |

## 부록 D. PR 리뷰 3회차 (context-reviewer, 2026-12-01)

head `c7654e4` 리뷰의 지적과 반영한 자리다. 부록 C 의 `Not_dispatched`·`Dispatched` 는 이 회차에서 `Before_receipt`·`Receipted` 로 이름을 바꿨다.

| 등급 | 지적 | 확인 | 반영 |
|---|---|---|---|
| P2 | "`finalize` 를 지났다"는 "provider 까지 갔다"가 아니다. 요청 전 거절도 receipt 를 남기고 실패 행을 쓴다 | 맞다(`keeper_agent_run.ml:1229`·`:2351`, `keeper_agent_run_receipt.ml:25-32`, `Keeper_attempt_dispatch.Rejected_before_dispatch`) | 리뷰가 낸 두 안 가운데 "receipt 가 있다"를 경계로 골랐다. D1 의 이름·문장·반복 처리, 6장, §7 2층 확인 |
| P3 | 상태 행의 화면 규칙이 D6 과 4층에 없다 | 맞다(`keepers-api.ts:750`, `keeper-state.ts:575`, `types/core.ts:957`, `wire_fleet.mli` 의 `chat_message`) | D6, §7 4층 확인 |
| P3 | 타입을 쓰는 파일 목록이 틀렸다 | 맞다. `keeper_memory_os_recall` 은 다른 타입이고, 시험 `test_keeper_terminal_reason_typed.ml:1599` 가 빠졌다 | D1 목록, 5.4 |
