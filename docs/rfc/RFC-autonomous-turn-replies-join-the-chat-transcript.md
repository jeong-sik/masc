---
rfc: "autonomous-turn-replies-join-the-chat-transcript"
title: "자율 턴의 답도 대화 기록에 한 줄로 이어 쓴다"
status: Draft
created: 2026-12-01
updated: 2026-12-01
author: claude
related: ["native-keeper-chat-clients"]
---

# 자율 턴의 답도 대화 기록에 한 줄로 이어 쓴다

## 읽기 전에 — 말의 뜻

- **직접 대화**: 사람이나 다른 Keeper 가 보낸 메시지에 Keeper 가 답하는 턴. 답은 대화 저장소(`~/.masc/keeper_chat/<keeper>.jsonl`)에 `terminal_result` 행으로 남는다.
- **자율 턴**: 예약·백로그로 Keeper 가 스스로 깨어 도는 턴(`Turn_record.Autonomous`). 답은 모델 대화 기록(`history.internal.jsonl`)과 raw trace 에 남는다.
- **페이지 API**: `GET /api/v1/keepers/:k/chat/history/page`. 대화 저장소의 행을 파일 순서대로 잘라 준다.
- **전체 기록 API**: `GET /api/v1/keepers/:k/chat/history`. 직접 대화 최근 창에 자율 턴을 읽을 때 붙여 준다.
- **대화 창**: `Keeper_chat_store.load` 가 돌려주는 최근 직접 대화 100행(`keeper_chat_store_history_window.ml`). 모델 프롬프트와 여러 도구가 읽는다.

## 0. 요약

- 자율 턴의 답은 게시 도구를 쓰지 않으면 어느 화면에도 나오지 않는다. 대시보드·TUI·네이티브 앱 RFC 가 모두 페이지 API 만 읽는데, 페이지 API 는 자율 턴을 싣지 않는다.
- 자율 턴이 끝나면 대화 저장소에 답 행 하나를 쓴다. 배달 키는 이미 있는 `Autonomous_turn turn_ref`, 자리는 `Terminal_result` 다. 그러면 저장소 하나가 직접 대화와 자율 턴을 일어난 순서대로 담고, 페이지 API·커서·캐시·신호는 그대로 둔 채 자율 턴을 싣는다.
- 대화 저장소는 모델 입력이기도 하다. 새 답 행은 대화 창과 Librarian 수집에서 뺀다. 모델이 보는 내용은 바뀌지 않는다.
- 읽을 때 두 저장소를 섞던 길(전체 기록 API, `Keeper_autonomous_turn_source`)은 부르는 곳이 없으므로 지운다.

## 1. 운영자 결정 (2026-12-01)

- 대화 기록은 직접 대화와 자율 턴을 따로 보지 않고 한 줄로 잇는다. 자율 턴이 빠지면 기록이 군데군데 비어 보인다.
- 자율 턴을 가리는 별도 보기는 이 RFC 에 넣지 않는다.

### 1.1 다른 RFC 와의 관계

- `native-keeper-chat-clients`: 앱은 페이지 API 로 기록을 읽는다(그 RFC 의 1.1 표). 앱이 ATD 로 정의할 기록 행에 배달 키 `autonomous_turn` 과 자리 `terminal_result` 의 조합이 들어가야 한다.
- `a-keeper-takes-every-waiting-message-in-one-turn`: 큐가 메시지를 어느 턴에 넣는지는 바꾸지 않는다. 이 RFC 는 턴이 끝난 뒤의 기록만 다룬다.

## 2. 지금 동작

### 2.1 사건

2026-11-30 17:57:07~17:57:43 KST 에 code-reviewer 의 자율 턴 24242 가 36초 동안 돌았다.
`tool_execute` 한 번과 `masc_keeper_delegate` 두 번을 부르고, "08:57Z 순회 결과입니다." 로 시작하는 답을 냈다.
대시보드 대화 탭에는 내용 없는 「자율 턴」 진행 카드만 잠깐 떴다. 턴이 끝나자 카드는 사라졌고, 답은 대화 목록에 나오지 않았다.

### 2.2 자율 턴의 답이 사는 곳

- 답은 `Internal_assistant` 로 `history.internal.jsonl` 에 간다(`keeper_unified_turn_execution.ml:279`, 11-05 #48559).
- 대화 저장소에 `Autonomous_turn` 키로 쓰는 행은 승인으로 이어진 턴의 입력 연결 행과 도구 호출 행뿐이다(11-10 #50759). 행의 주인 규칙도 이것만 허락한다. "autonomous turn owns only its input binding and tool rows"(`keeper_chat_store_delivery_rules.ml:96`).
- 예외는 Keeper 가 `keeper_surface_post` 로 직접 게시한 답이다. 대시보드 대상 게시는 그 턴의 `turn_ref` 를 단 assistant 행을 쓴다(`keeper_tool_in_process_runtime.ml:2538`). 이 답은 지금도 보인다.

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

- 직접 턴 프롬프트의 "최근 대화"는 대화 창의 assistant 행을 배달 키와 상관없이 담는다(`keeper_world_observation_message_scope.ml:122`).
- 대화 창은 user·assistant·request_failure 100행이다(`keeper_chat_store_history_window.ml:19`). 5분마다 도는 Keeper 의 답 행이 들어가면 약 8시간 만에 사람과의 대화가 창 밖으로 밀린다.
- `Keeper_chat_store.load` 를 부르는 제품 코드는 6곳이다. `keeper_world_observation_message_scope.ml`, `keeper_tool_in_process_runtime.ml`(3곳), `keeper_tool_surface_ops.ml`, `keeper_chat_timeline_source.ml` 다. 7번째인 `server_keeper_chat_history_read.ml` 은 D7 에서 지운다.
- Librarian 은 `Autonomous_turn` 키 행을 대화 거울로 보지 않고 모두 받는다(`librarian_unit_content.ml` `is_chat_only_provenance`). 자율 턴 답은 이미 내부 기록 조각으로 Librarian 에 들어간다.

## 3. 측정 (code-reviewer, 2026-11-30~12-01)

| 항목 | 값 | 출처 |
|---|---|---|
| 11-30(KST) 자율 턴 수 | 258 | `code-reviewer.decisions.jsonl`, `channel=scheduled_autonomous` |
| 11-30 `history.jsonl` 행 | 18 (모두 직접 대화) | 같은 날 `history.internal.jsonl` 의 `internal_assistant` 는 572 |
| 11-30 `internal_assistant` 본문 | 평균 756자, 합계 422 KB | 턴 중간 메시지 포함, 최종 답의 상한 |
| 첫 페이지(직접 대화 40행)의 시간 폭 | 11-30 09:40 ~ 12-01 09:06 (약 23시간) | 대화 저장소 끝 400줄 |
| 보관 중인 raw trace | 200개, 11.9 MB, 평균 61.1 KB | `keepers/code-reviewer/raw-traces/` |
| 대화 저장소 끝 400줄의 user 행 | 129, 그중 `turn_ref` 있는 행 0, `request_id` 키 98 | 같은 파일 |

## 4. 제안

### D1. 자율 턴은 끝날 때 결과에 따라 답 행을 쓰거나 쓰지 않는다

턴 결과(`Keeper_turn_outcome`)마다 행을 정한다. 모든 갈래를 적고 `_` 로 묶지 않는다.

| 턴 결과 | 대화 저장소 | 이유 |
|---|---|---|
| `Visible_reply` | assistant 행 하나. 본문은 최종 답 | 지금 어디에도 보이지 않는 경우다 |
| `Terminal_effect_settled` | 쓰지 않는다 | 게시 도구가 이미 그 턴의 `turn_ref` 를 단 행을 썼다. 1층에서 Discord·Slack·native 대상 게시도 같은 행을 남기는지 확인한다 |
| `No_visible_reply`, 도구 호출 있음 | assistant 행 하나. 본문은 빈 문자열이고 도구 기록을 `blocks` 로 담는다 | 빈 본문 행은 `blocks` 가 있어야 읽힌다(`keeper_chat_store_line_decode.ml:346`) |
| `No_visible_reply`, 도구 호출 없음 | 쓰지 않는다 | 보일 말도 일도 없다. 본문과 구조 데이터가 모두 빈 행은 그 행이 든 페이지 전체를 `Invalid_row` 로 깨뜨린다 |
| `Continuation_checkpoint`, `Awaiting_gate_approval` | 쓰지 않는다 | 턴이 이어진다. 이어진 턴이 끝날 때 이 표대로 쓴다 |
| 예외로 끝난 턴 | `request_failure` 행 하나 | 직접 대화의 실패 행과 모양이 같다 |

- 배달 출처는 `{ delivery_key = Autonomous_turn turn_ref; transcript_slot = Terminal_result }` 다. 출처 색인은 같은 출처의 행을 둘 받지 않으므로 같은 턴의 답을 다시 쓰면 `Already_present` 다.
- 행의 `ts` 는 턴이 끝난 시각이다. 그래야 파일 순서와 `ts` 순서가 같다.

### D2. 입력 연결·도구 행과 한 묶음으로, 턴이 끝난 뒤에 쓴다

- 지금 도구 행은 `run_turn` 이 돌아온 뒤 묶음 쓰기로 붙는다(`keeper_unified_turn_execution.ml`, `append_autonomous_tool_calls_once`). 답 행도 같은 묶음(`append_lines_once_with_added_slots`)에 넣는다. 그래서 도구 행 → 답 행 순서가 한 번에 들어간다.
- 쓰기에 실패하면 기존 결과 타입 `Projection_dropped (Append_failed _)` 로 돌려준다. 로그로만 끝내지 않는다.
- 예외로 끝난 턴은 지금 묶음 쓰기 전에 예외를 다시 던진다. 1층에서 실패 행을 쓰는 자리를 그 앞에 둔다.
- 묶음 쓰기가 성공하면 `announce_if_appended` 가 `keeper_chat_appended` 를 낸다. TurnRecord 를 쓸 때 내던 자율 턴용 신호(`keeper_turn_record_writer.ml:76`)는 지운다. 남겨 두면 행이 생기기 전에 신호가 먼저 가고, 신호가 두 번 간다.
- TurnRecord 를 쓴 뒤 묶음을 쓰기 전에 서버가 죽으면 그 턴의 답 행은 영영 없다. 되살리는 읽기 경로는 D7 에서 지운다. 이 빈칸은 서버가 죽은 시점에만 생기므로 받아들인다.

### D3. 행의 주인 규칙을 바꾼다

"자율 턴은 입력 연결과 도구 행만 가진다"를 "자율 턴은 입력 연결, 도구 행, 그리고 `Terminal_result` 행 하나를 가진다"로 바꾼다. 규칙을 지키는 곳은 셋이고 모두 같은 변경에서 고친다.

- 쓰기 전 검사 `validate_delivery_slot_owner`(`keeper_chat_store_delivery_rules.ml:96`)
- 읽을 때 검사 `validate_delivery_fields`(같은 파일 `:126`). 이 검사에 걸린 행은 출처 색인이 그 키를 오염(poison)으로 표시한다.
- 대시보드 `decodeKeeperChatDeliveryProvenance`(`keeper-delivery-provenance.ts:259`)

TUI 디코더는 주인 규칙을 따로 보지 않는다(`wire_fleet.ml`). 손대지 않는다.

되돌리면 이 행이 든 페이지를 옛 서버가 읽지 못한다(`Invalid_row`). 2층(쓰기)을 배포한 뒤에는 1층만 남기고 되돌릴 수 없다.

### D4. 모델이 보는 내용은 바꾸지 않는다

- 대화 창은 직접 대화만 담는다. `(Autonomous_turn _, Terminal_result)` 행은 창에 넣지 않는다. 한 곳(`keeper_chat_store_history_window.ml`)에서 배달 키와 자리로 가른다. 기존 자율 턴 입력 연결·도구 행의 처리는 그대로 둔다.
- 그러면 `load` 를 부르는 6곳이 모두 새 행을 보지 않는다. 1층에서 6곳 각각이 새 행 없이도 맞게 도는지 확인한다. 특히 `keeper_chat_timeline_source.ml` 이 사람에게 보이는 목록이면 그 자리는 페이지 읽기로 옮길지 따로 정한다.
- Librarian 은 `(Autonomous_turn _, Terminal_result)` 행을 받지 않는다. 같은 답이 내부 기록 조각으로 이미 들어온다.
- 이 셋은 답 행을 쓰기 전에 들어가야 한다. 그래서 1층에 둔다.

### D5. 도구 기록

- 본문이 있는 답 행에는 페이지 렌더가 `turn_ref` 로 도구 기록을 붙인다(`keeper_chat_store_turn_transcript.ml:9`). 출처는 trace id 마다 최근 500줄의 trajectory 다(`Server_dashboard_http_keeper_read_limits`). 그보다 오래된 턴은 답 본문만 보인다.
- 도구만 쓴 턴의 행은 D1 대로 도구 기록을 `blocks` 로 들고 있다.

### D6. 화면은 자율 턴 답을 직접 대화의 답과 같은 자리, 같은 모양으로 그린다

- 대시보드는 배달 키가 `autonomous_turn` 인 `terminal_result` 행을 assistant 답으로 그리고 「자율 턴」 표시를 단다. 턴 도중에 받은 메시지가 바로 위에 놓여 그 메시지에 대한 답처럼 읽히므로 이 표시는 빼지 않는다.
- 「Memory & Internal」 보기 설정은 자율 턴 답을 가리지 않는다. 지금은 도구를 안 쓴 자율 턴이 기본 설정에서 숨는다(`chat-blocks.ts` `isInternalOnly`).
- 따로 접히는 자율 턴 카드(`chat-autonomous-card`)와 JSON 모양으로 자율 턴을 알아내던 분기는 지운다. 행의 배달 키가 종류를 정한다.
- TUI 는 `chat_transcript.ml` 이 `Autonomous_turn` 키를 도구 묶음에만 쓴다. 답 행이 assistant 답으로 들어가게 한다.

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
  - 주인 규칙을 지키는 세 곳을 고친다(D3).
  - 모델 입력에서 새 행을 빼는 자리 둘을 더한다(D4).
  - 답 본문이 모델 대화 기록과 대화 저장소 두 곳에 있게 된다. 직접 대화의 답도 이미 두 곳에 있다.
  - 대화 저장소가 커진다. code-reviewer 는 11-30 기준 하루 258행 이하, 본문 422 KB 이하다.
- #27014(08-05)의 "자율 턴 교환은 대화 저장소에 중복해 쓰지 않는다"는 모델 대화의 연속성에 대한 결정이다. D4 가 모델 입력을 지키므로 그 결정과 부딪히지 않는다.

## 6. 하지 않는 것

- 이미 지난 자율 턴은 대화 저장소에 채워 넣지 않는다. 옛 데이터를 옮기는 코드는 만들지 않는다. 배포 시점부터의 자율 턴만 기록에 나온다.
- 자율 턴을 가리는 보기 설정은 만들지 않는다(1장).
- 진행 중 카드가 비어 있던 일(11-30 17:57, 미리보기 없이 「자율 턴」 표시만 남음)은 다루지 않는다. 원인을 아직 모른다. 1층 PR 본문의 "남은 것"에 적는다.
- 대시보드 `mergeLatestHistoryPage` 는 새로 읽은 첫 페이지와 가진 행이 겹치지 않으면 그 사이를 비워 둔다. 지금도 있는 동작이다. 행이 자주 붙는 Keeper 에서 더 자주 생길 수 있으므로 3층 PR 본문의 "남은 것"에 적는다.
- 직접 대화의 행 모양은 바꾸지 않는다.

## 7. 단계

native stack 다섯 층이다. 층마다 자기 changelog 조각을 둔다.

1. **규칙과 모델 입력**: D3, D4. 아직 답 행을 쓰지 않으므로 동작은 바뀌지 않는다.
   → 확인: 시험 저장소에 `(Autonomous_turn, Terminal_result)` 행을 넣으면 페이지에는 나오고, `load`·직접 턴 최근 대화·Librarian 수집에는 나오지 않는다.
2. **쓰기**: D1, D2.
   → 확인: 결과 갈래마다 행이 표대로 생기거나 생기지 않는다. 같은 답을 두 번 쓰면 `Already_present` 다. 행 하나 쓰기에 `keeper_chat_appended` 가 한 번 간다.
3. **대시보드**: D6 의 대시보드 부분.
   → 확인(vitest): 도구 없는 자율 턴 답이 기본 보기 설정에서 보이고, 페이지의 행 순서가 그대로 그려진다.
4. **TUI**: D6 의 TUI 부분.
   → 확인: 답 행을 받은 저장 상태가 assistant 답을 담는다. 화면 문구는 시험하지 않는다(헌장 `build_and_ci`).
5. **지우기**: D7.
   → 확인: 지운 이름이 `lib/ test/ dashboard/src` 에서 `rg` 로 0건이고, `dune build @check` 와 대시보드 type-check 가 통과한다.

## 8. 열린 질문

- 운영자가 멈춰 취소된 자율 턴(`Cancelled`)도 행을 남길까. 지금 직접 대화에서 취소가 남기는 행과 맞춘다. 2층에서 직접 대화의 동작을 읽고 정한다.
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
