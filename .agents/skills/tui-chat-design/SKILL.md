---
name: tui-chat-design
description: "MASC TUI(lib/masc_tui)의 채팅 화면을 고치기 전에 본다. 대화 줄과 표시 방식, 초안과 전송 상태, 작은 화면, 중단, 질문(Ask) 답변, 서버 조회와 저장을 바꿀 때 여러 모듈을 함께 고쳐야 하는 규칙과 볼 파일을 알려 준다. lib/masc_tui 의 screens_ops·store·keymap·ui·app 을 고칠 때 쓴다."
---

# MASC TUI 채팅 화면을 고칠 때

이 문서에는 여러 모듈에 걸친 규칙만 둔다. 나머지는 아래 두 곳이 정본이다.

- 키와 화면 동작: [docs/TUI-GUIDE.md](../../../docs/TUI-GUIDE.md)
- 기능 하나의 설계: 그 모듈의 `.mli`

아래 경로는 모두 `lib/masc_tui/` 기준이다. 코드와 다르면 이 문서도 함께 고친다.

## 볼 파일

| 바꾸는 것 | 파일 |
|---|---|
| 대화 줄 그리기 | `screens_ops/keeper_chat_view`, `keeper_history_rows`, `keeper_live_turn_rows`, `keeper_transcript_rows` |
| 대화 순서, 줄 수, 스크롤 끝 | `store/chat_transcript` |
| 진행 상태와 중단 대상 | `store/chat_live_phase`, `store/fleet_chat_stream` |
| 표시 방식(`Ctrl+F`, `Ctrl+O`, `Alt+T`) | `store/fleet_state`, `store/fleet_transcript_view`, `keymap/slash` |
| 초안과 전송 상태 | `store/drafts`, `ui/composer` |
| 키와 붙여넣기 | `keymap/keymap`, `store/update_key`, `store/update_paste`, `store/typing_guard` |
| 큐·컨텍스트·예약 서랍 | `store/update_key_queue_context`, `screens_core/overlay_queue_context` |
| 질문 답변 창 | `store/update_key_ask_answer`, `screens_core/overlay_ask_answer`, `store/update_action_requests` |
| 서버 조회 | `store/view_fetches`, `app/cmd_reads`, `store/update_http*`, `core/observed` |
| 서버에 쓰기 | `app/cmd_writes`, `store/update_action_ack`, `store/update_reply_*` |
| 기호와 색 | `core/glyph`, `core/theme` |

## 대화 줄

- 줄을 세는 코드와 그리는 코드가 따로 있다. 줄이 늘거나 줄면 `Chat_transcript.count_transcript_rows` 와
  `screens_ops` 의 그리는 코드를 함께 고친다. 한쪽만 고치면 스크롤 끝이 어긋난다.
- 표시 방식은 `Display_origin_bare`(기본), `Display_origin_inline`, `Display_origin_row` 셋이다.
  너비가 56칸보다 좁으면 inline 은 row 로 그린다. 이 판단도 위의 두 곳에 있다.
- 운영자가 아닌 사람의 글은 어느 표시 방식에서도 이름 줄을 남긴다. 강조색 세로줄은 운영자 글에만 쓴다.
- 본문은 보낸 글 그대로 둔다. 요청 ID, 턴 번호, 처리 안내를 본문에 덧붙이지 않는다.
- 너비는 글자 수가 아니라 `Grapheme` 으로 잰 칸 수다.
- 기호는 `Glyph` 에서 꺼낸다. 그래야 ASCII 터미널에서도 보인다.
- 글자색은 `Theme` 에서 고른다. `Theme` 이 배경과의 대비 4.5:1 을 지킨다.

## 초안과 전송

- 초안은 Keeper 마다 따로 있다. Keeper 목록에서 커서를 옮기면 보낼 대상도 그 Keeper 로 바뀐다.
- 전송 상태 문구는 `Composer.pending_tx_label` 에서 만든다. `Drafts.tx_state_label` 도 이것을 부른다.
  `전송 대기`, `전송 중`, `응답 대기`, `전송 확인 중`, `중단 요청 중`, `전송 실패` 가 여기서 나온다.
  서버에 기록이 없을 때의 `상태 기록 없음` 만 `Drafts` 에 있다.
- 서버가 접수한 글은 아직 턴에 들어간 글이 아니다. 턴이 시작되기 전에는 `응답 대기` 로 보여 준다.
- 보이지 않는 초안은 바뀌지 않는다. 40x12 보다 작으면 종료 키만 받는다. 80x24 보다 작으면,
  열린 오버레이가 있을 때는 그 오버레이가 키를 받고, 없을 때는 `Update_key` 의 `micro_allowed` 에
  있는 키만 받는다. 붙여넣기는 `Update_paste` 에서 같은 조건으로 따로 막는다.
- 음성으로 받아 적은 글은 녹음을 시작할 때의 Keeper 초안에 넣는다. 지금 보는 Keeper 가 아니다.
- `Esc` 는 대화 턴만, 같은 턴에 한 번만 중단한다. 그다음 `Esc` 는 화면을 나간다.
  점검 턴은 `Ctrl+X` 로도 멈추지 않는다.

## 질문(Ask) 답변

- 선택지 키 하나로 답이 바로 나가는 경우는, 질문이 하나이고 하나만 고르는 질문일 때뿐이다.
  나머지는 그 선택지를 골라 둔 채 답변 창을 연다.
- 승인 줄에서 질문에 `N` 을 누르면 닫히기만 하는 것이 아니다. 모든 질문을 「건너뜀」으로 서버에 보낸다.
- 답을 보내지 못하면 답변 창, 고른 답, 쓴 글을 그대로 두고 이유를 보여 준다.
  작업 공간이 달라졌거나 서버에 연결되지 않으면 창을 닫는다.
- 답변 창의 크기는 `Overlay_ask_answer` 와 `Update_key_ask_answer.ask_modal_prompt_max_scroll` 이
  따로 계산한다. 크기를 바꾸면 둘 다 고친다.

## 서버 조회와 저장

- TUI 는 Keeper 상태, Task, 대화 기록을 디스크에서 읽지 않는다. HTTP 와 SSE 로만 받는다.
  이 셋은 일정한 간격으로 다시 조회하지 않는다. 화면에 들어갈 때, SSE 알림이 올 때, 저장한 뒤,
  `r` 을 누를 때 읽는다. 메모리 장면, OAuth 로그인 확인, 켜지는 중인 서버 확인은 정해진 시각에
  다시 읽는다.
- `Epoch` 는 세션이나 작업 공간이 바뀐 뒤에 온 답을 버린다. 같은 세션에서 대상, 정렬, 필터를 바꾼
  경우는 거르지 못한다. 그런 조회는 답에 대상 이름이나 generation 을 싣고, 지금 것과 같을 때만 넣는다.
  예: `Update_http_work.verifications`
- 칸을 채우는 GET 을 새로 만들면 보낼 때 `Observed.reserve` 로 표시한다. 한데 모은 곳은 `Update` 의
  `reserve_first_reads` 다. 빠뜨려도 컴파일은 되고, 조회 중인데 「불러오는 중」이 나오지 않는다.
- 답을 기다린다는 표시(`submitting` 등)를 새로 만들면 `Update.leave_old_epoch` 에서도 푼다.
  세션이 바뀌면 답을 버리므로, 풀지 않으면 계속 기다리는 화면으로 남는다.
- runtime.toml 편집 초안은 디스크 저장이 확인되거나 초안이 서버 원문과 같아졌을 때만 지운다.
  충돌, 거절, 결과를 모르는 경우에는 남긴다. 저절로 다시 보내지 않는다.

## 확인

- 시험은 `test/masc_tui_v2/` 에 있다. 키, 상태, 답변 창은 `store/`, 채팅 줄은 `screens_ops/` 다.
- 빌드와 시험을 어디서 돌릴지는 `docs/constitution.xml` 의 `execution_protocol` 을 따른다.
