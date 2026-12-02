---
rfc: "letters-after-the-system-closes-a-text-field-reach-no-hotkey"
title: "시스템이 닫은 입력 칸 뒤에 이어 친 글자는 단축키가 되지 않는다"
status: Draft
created: 2026-12-02
updated: 2026-12-02
author: claude
supersedes: []
superseded_by: null
related: []
---

# 시스템이 닫은 입력 칸 뒤에 이어 친 글자는 단축키가 되지 않는다

- 글을 치던 TUI 입력 칸이 사용자 키 없이 닫히면, 이어서 치는 글자가 단축키로 가요. 이 문서는 그 길을 한 곳에서 막는 설계를 정해요.
- 계기는 #56124 의 리뷰 P3 예요. 개인 기억 화면에서 찾았지만, 같은 구조가 입력 칸 전부에 있어요.
- 코드 근거는 `main` `a4d3919da2d0d` 예요. 코드를 읽어 판단했고, 실제 터미널과 서버에서는 재현하지 않았어요.

## 읽기 전에 — 말의 뜻

| 말 | 뜻 |
|---|---|
| 입력 칸 | 글자를 텍스트로 받는 TUI 상태. 아래 2.1 의 10갈래 |
| 시스템이 닫음 | 키·붙여넣기·마우스가 아닌 메시지(`Msg.t` 24개 중 21개)가 입력 칸을 없앤 일 |
| hold | 이 RFC 가 더하는 상태. 입력 칸이 닫힌 뒤 글자와 붙여넣기를 버려요 |

## 1. 일어나는 일

입력 칸이 닫히면 `Update.step` 은 다음 키를 닫힌 뒤의 화면에 그대로 보내요. 입력 칸이 있을 때는 글자였던 키가 이제는 단축키예요.

| 이어 친 키 | 단축키 | 근거 | 일어나는 일 |
|---|---|---|---|
| `i` | `Focus_composer` | `keymap.ml:695` | 이어진 글자가 채팅 composer 로 들어가요. Enter 는 Keeper 채팅에 보내요 |
| `W` | `Keeper_wake_or_online` | `keymap.ml:982` | 확인 없이 wake, boot, resume 중 하나를 보내요. 대상은 지금 선택된 Keeper 예요 |
| `D` 두 번 | `Keeper_stop_armed` | `keymap.ml:990`, `update_actions.ml:10199` | 2.5초 안에 두 번이면 shutdown 을 보내요 |
| `Y`, `N` | `Fast_approve_top`, `Fast_deny_top` | `keymap.ml:659-666` | 대기 중인 승인이 있으면 한 번으로 승인하거나 거절해요 |
| 한글 자모 | 영문 키로 바꿔서 위와 같이 | `Keymap.replay_ime_event` | 자모 하나가 단축키가 돼요 |
| 한글 완성형 | 단축키 아님 | — | Keepers > Chat 에서는 composer 를 열고 글자를 넣어요(`update_input.ml:3597`) |

한 곳의 모양도 같아요. `update_input.ml:2733-2756` 은 `Inline_action` 오버레이가 남았는데 `inline_modal` 이 없으면 오버레이를 지우고 **그 키를 단축키로** 다시 돌려요.

## 2. 지금 사실 — 전수 조사

`main` `a4d3919da2d0d` 에서 `lib/masc_tui` 를 `rg -c` 로 파일마다 세었어요. `head` 로 자르지 않았어요.

### 2.1 글자를 텍스트로 받는 상태 10갈래

`Model.is_text_capture_active`(`model.ml:2736`)의 `true` 갈래가 전부예요. 상태 필드는 8개예요.

| # | 입력 칸 | 상태 | 사용자가 닫는 길 | 시스템이 닫는 길(읽어서 확인한 것) | 둘을 구분하나 |
|---|---|---|---|---|---|
| 1 | 필터 칸 | `nav.filter_focused` | Esc, Enter, Tab(`update_input.ml:2650`) | `apply_resize`(`update.ml:107`), 서버 끊김(`update.ml:258`), 로그인 게이트(`update_http.ml:592`), 삭제한 Keeper 를 보던 중(`update_http.ml:6836`) | 아니요 |
| 2 | composer | `Drafts.is_focused` | Esc, 전송, 클릭 | `apply_resize` 가 Micro 에서 끔(`update.ml:104`), Keeper 삭제 답(`update_http.ml:6841`), Wiki 편집 modal 이 열릴 때(`update_http.ml:11286`) | 아니요 |
| 3 | 팔레트 | 오버레이 `Palette` | Esc, Enter | 서버 끊김·로그인 게이트가 오버레이를 갈아 끼움(`update.ml:258`, `update_http.ml:597`) | 아니요 |
| 4 | 인라인 modal 60종 | 오버레이 `Inline_action` + `inline_modal` | Esc, 제출 | reply 처리 20개와 도우미 4개가 닫음(2.3). 제출한 modal 을 닫는 건 정상 경로예요. 제출하지 않은 modal 까지 닫는 건 워크스페이스 불일치(`update_http.ml:64`, `:94`), 로그인 게이트(`update_http.ml:597`), 서버 끊김(`update.ml:264`)이에요 | 아니요 |
| 5 | Ask 자유 서술 | `ask_modal.editing_free_text` | Esc, 제출 | `update.ml:264`, `update_http.ml` 워크스페이스 불일치·로그인 전환, `Reply_lane_addon_ask_answer`(`update_http.ml:6697`) | 아니요 |
| 6 | 설정 필드 | 오버레이 `Settings` + `Config_store.is_editing_field` | Esc, Enter | `apply_resize` 가 `cancel_edit_field`(`update.ml:113`), 게이트가 오버레이를 갈아 끼움 | 아니요 |
| 7 | 계정 토큰 | `account.token_editor.active`, 오버레이 `Account` | Esc, Enter | `apply_resize`(`update.ml:122`), `purge_session_scoped_state`(`update_http.ml:465`), 워크스페이스 불일치(`update_http.ml:67`, `:97`) | 아니요 |
| 8 | 로그인 게이트 토큰 | 같은 필드, 오버레이 `System_gate Auth_gate` | Esc, Enter | 7과 같아요 | 아니요 |
| 9 | Keeper 설정 필드 | `Model.is_keeper_config_active` + `Config_store.is_editing_field` | Esc, Enter | `apply_resize`(`update.ml:113`) | 아니요 |
| 10 | 개인 기억 철회 사유 | `Personal_memory_store.Confirming` | Esc, Enter(`update_input.ml:2420`) | `settle_personal_memory`(`update.ml:862`): epoch·워크스페이스 바뀜, 권한 상실, Memory 그림 열림, 화면이 앞이 아님 | `Withdrawn` 이 있지만 화면 문구용이고 키는 막지 않아요 |

- 10갈래 모두 "사용자가 닫음"과 "시스템이 닫음"을 입력 처리에서 구분하지 않아요. 닫으면 `is_text_capture_active` 가 `false` 가 되고, 다음 키는 단축키로 가요.
- 구분하는 곳은 하나예요. `Personal_memory_store.Withdrawn`(`personal_memory_store.ml:19`)이에요. 시스템이 거둔 확인을 화면에 알리는 값이고, `Model.personal_memory_confirming`(`model.ml:2321`)은 `Withdrawn` 에서 `false` 예요. 키를 막는 일은 하지 않아요.

### 2.2 이 RFC 의 대상이 아닌 확인 상태 7개

글자를 받지 않고, 잃어도 안전한 쪽으로 실패해요. 시스템이 지우면 다음 키는 확인이 아니라 새로 거는 키가 돼요.

`quit_armed_at`, `keeper_stop_armed`, `unbind_armed`, `account.clear_token_armed`, `personal_keepers.delete_armed_conv_id`, `config.discard_confirm_armed`, `incidents.clear_confirm_armed`

입력 칸은 반대예요. 잃으면 글자가 명령이 되는 쪽으로 실패해요.

### 2.3 닫는 곳을 하나씩 고칠 수 없는 이유

| 상태를 닫는 코드 | 곳 수 | 파일 |
|---|---|---|
| `filter_focused = false` | 64 | `update_nav` 29, `update_actions` 24, `update_input` 5, `update_http` 3, `model` 2, `update` 1 |
| `Drafts.set_focus false` | 38 | `update_nav` 19, `update_actions` 14, `update_http` 2, `model` 1, `update_input` 1, `update` 1 |
| `overlay = None` | 86 | `update_actions` 33, `update_http` 24, `update_nav` 20, `update_input` 5, `model` 4 |
| `overlay = …return_overlay` | 10 | `update_http` 6, `update_actions` 3, `update_nav` 1 |
| `inline_modal = None` | 34 | `update_nav` 16, `update_actions` 9, `update_http` 7, `model` 1, `update` 1 |
| `ask_modal = None` | 8 | `update_http` 3, `update_actions` 2, `model` 1, `update_nav` 1, `update` 1 |
| `Config_store.cancel_edit_field`·`commit_edit_field` | 41 | `update_actions` 18, `update_nav` 19, `update_input` 3, `update` 1 |
| `close_token_editor` 호출 | 10 | `update_http` 4, `update_actions` 3, `update_input` 1, `update_nav` 1, `update` 1(정의 1곳 제외) |
| `Personal_memory_store.close`·`withdraw_confirmation`·`cancel_confirmation` | 7 | `update_actions` 4, `update` 2, `update_input` 1 |

그중 키가 아닌 메시지를 처리하는 곳은 이래요.

- `update_http.ml`: overlay·modal 을 닫는 곳이 24개 처리기예요. `Msg.Reply_*` 20개(`keeper_control`, `keeper_lifecycle`, `keeper_purge`, `board_comment`, `action_ack`, `lane_addon_ask_answer` 등)와 도우미 4개(`apply_auth_session_transition`, `handle_workspace_mismatch`, `close_setup_login_input`, `apply_operator_note_save`)예요.
- `update.ml`: `apply_resize`, `apply_server_health`, `leave_old_epoch`, `settle_personal_memory` 4개예요.

`Msg.t` 는 24개예요. 키·붙여넣기·마우스 3개만 사용자 손이고, 나머지 21개는 시스템이에요.

## 3. 설계

**제안:** `Update.step` 이 메시지를 처리하기 전과 뒤에 한 번씩 입력 상태를 비교해요. 시스템 메시지가 "글자를 받던 상태"를 없앴으면 hold 를 시작해요. hold 가 켜진 동안은 글자와 붙여넣기를 `step_raw` 에 넘기지 않아요. 입력 칸 코드는 하나도 고치지 않아요.

```mermaid
stateDiagram-v2
    [*] --> Released
    Released --> Holding: 시스템 메시지가 글자 받던 상태를 없앰
    Holding --> Holding: 글자·Enter·방향키·붙여넣기를 버림, 시각 갱신
    Holding --> Released: Esc(키는 소비), 클릭, 2.5초 쉼, 입력 칸이 다시 열림
```

### 3.1 타입

```ocaml
(* lib/masc_tui/store/typing_guard.mli *)
type t =
  | Released
  | Holding of { quiet_since : Clock.Mono.t }

type arrival =
  | Escape_key      (* Esc 만 *)
  | Command_key     (* Ctrl·Alt 조합, 함수 키 *)
  | Typed           (* 그 밖의 키, 붙여넣기 *)
  | Pointer_press   (* 마우스 누름 *)
  | Pointer_move    (* 휠, 드래그, 뗌 *)
  | Machine         (* 시스템 메시지 *)

type verdict = Pass | Hold

val admit : now:Clock.Mono.t -> typing:bool -> t -> arrival -> verdict * t
val settle : now:Clock.Mono.t -> was_typing:bool -> is_typing:bool -> t -> arrival -> t
```

`Model.t` 에 필드 하나(`typing_guard : Typing_guard.t`)를 더해요. 필드를 더하지 않으면 "닫힌 뒤"를 다음 키가 알 길이 없어서, 이 필드는 문제가 남지 않는 최소예요.

### 3.2 "시스템이 닫았다"의 판정

`Update.step` 에서 두 값을 비교해요.

```ocaml
let step ~now m msg =
  let arrival = arrival_of_msg msg in              (* 24개를 빠짐없이 나열, _ 없음 *)
  let was_typing = Model.is_typing_text m in
  match Typing_guard.admit ~now ~typing:was_typing m.typing_guard arrival with
  | Hold, guard -> ({ m with typing_guard = guard }, [])
  | Pass, guard ->
      let next, cmds = step_unguarded ~now { m with typing_guard = guard } msg in
      let is_typing = Model.is_typing_text next in
      ({ next with typing_guard = Typing_guard.settle ~now ~was_typing ~is_typing guard arrival }, cmds)
```

- 닫는 곳 수십 군데를 보지 않아요. 처리 전후 상태가 "글자를 받음 → 안 받음"으로 바뀌었는지만 봐요.
- 사용자 손(`Typed`, `Escape_key`, `Command_key`, `Pointer_*`)이 닫은 경우는 hold 를 시작하지 않아요. Esc 로 닫았든, Enter 로 제출했든, 다른 칸을 클릭했든 마찬가지예요.
- `arrival_of_msg` 는 `Msg.t` 를 `_` 없이 나열해서, 새 메시지가 생기면 컴파일러가 사용자 손인지 시스템인지 묻게 해요.

### 3.3 "글자를 받는 중"의 정의

`Model.is_typing_text` 는 `is_text_capture_active` 에서 두 가지를 빼요.

- **제출하고 답을 기다리는 modal.** `inline_modal.submitting`, `ask_modal.submitting` 이 `true` 이면 글자를 받지 않아요(`update_input.ml:2758` 의 `editable`). 사용자가 Enter 를 눌러 끝낸 modal 이 reply 로 닫히는 일은 흔한 정상 경로예요(2.3 의 `Reply_*` 20개). 여기에 hold 를 걸면 제출마다 다음 단축키가 버려져요.
- **`inline_modal` 이 없는 `Inline_action` 오버레이.** 글자를 받을 칸이 없어요. 시스템이 칸만 없앤 이 상태(`update_input.ml:2733`)도 hold 를 시작시켜요.

`Btw_query` 는 답이 보이는 동안(`Btw_answered` 등)에도 "글자를 받는 중"으로 세요. 그 구분은 `update_input.ml` 에 70줄짜리 `match` 로 두 번 복제돼 있어서 세 번째로 베끼지 않았어요. 이 경우 hold 가 불필요하게 걸릴 수 있어요(5절).

### 3.4 hold 동안 어떤 키를 버리나

| 키 | hold 동안 | 이유 |
|---|---|---|
| 글자(영문, 한글, 자모, 숫자, 기호), 붙여넣기 | 버려요 | 치던 글이에요. 단축키가 되는 쪽이 사고예요 |
| Enter, Tab, Backspace, Delete, Insert, 방향키, Home, End, PageUp, PageDown | 버려요 | 글을 치다가 쓰는 키예요. 칸이 없어진 뒤에는 선택 항목을 열거나(Enter) 선택을 옮겨요 |
| Esc | 통과하지 않고 hold 를 끝내요 | 사용자가 "그만"이라고 말하는 키예요. 그 Esc 가 화면을 한 단계 닫기까지 하면 안 돼요. 확인 상태 Esc(`update_input.ml:2565`)와 같아요 |
| Ctrl·Alt 조합, F1~F12 | 통과해요 | 글자로 치지 않는 키예요. Ctrl+Q 종료 같은 탈출구가 막히면 안 돼요 |
| 마우스 누름 | hold 를 끝내고 통과해요 | 화면을 보고 가리킨 거예요 |
| 휠, 드래그, 뗌 | 통과해요. hold 는 그대로예요 | 읽는 동작이에요 |

붙여넣기도 버려요. 입력 칸이 없을 때의 붙여넣기는 composer 로 들어가요(`update_input.ml:4475`). 글을 칸 밖으로 옮기는 길이에요.

### 3.5 hold 가 끝나는 때

1. Esc 를 눌러요.
2. 마우스를 눌러요.
3. 글자를 마지막으로 버린 때(없으면 닫힌 때)부터 `quiet_window_s` 가 지나요. 다음 키가 올 때 계산해요. 타이머와 `Tick` 은 쓰지 않아요.
4. 글자를 받는 상태가 다시 열려요(Ctrl+K 로 팔레트를 여는 경우 등).

`quiet_window_s` 는 2.5초로 해요. `Model.quit_arm_window_s` 와 같은 크기예요. 고른 값이고 측정하지 않았어요. 문장 중간의 쉼을 넘기고, 닫힌 것을 보고 일부러 누른 단축키는 살리려는 값이에요.

### 3.6 알림

hold 를 시작할 때 토스트를 한 번 띄워요. 지금 토스트가 있으면 띄우지 않아요. 워크스페이스 불일치처럼 시스템이 닫은 이유를 알리는 토스트를 덮으면 안 돼요. 이후 버린 글자마다 알리지는 않아요.

### 3.7 `app.ml` 의 두 곳

`app.ml` 은 `Update.step` 에 닿기 전에 키를 두 번 가로채요. 둘 다 `is_text_capture_active` 로 입력 칸을 피하니, 입력 칸이 시스템에 닫힌 뒤에는 그대로 통과해요.

- `m` 으로 마우스 캡처 토글(`app.ml:638`, 호출 `:1425`). `Update.holds_input` 이 `true` 이면 토글하지 않고 `step` 으로 넘겨서 같은 판정으로 버려요.
- 대기 중인 Wiki 편집기 실행(`app.ml:1072`, 호출 `:1670`). 이어 치는 글자가 `$EDITOR` 로 들어가면 안 되니, hold 중에는 실행을 미뤄요.

## 4. 대안

| 대안 | 판정 | 이유 |
|---|---|---|
| 입력 칸마다 따로 막기 | 거절 | 2.3 의 곳 수가 말해 줘요. 닫는 곳 수십 개 중 일부만 고치면 나머지가 남아요. 새 modal 도 같은 실수를 해요. N-of-M 패치예요 |
| 시스템이 못 닫게 하기 | 거절 | 닫는 이유가 권한 상실, 신원 변경, 워크스페이스 불일치예요. 로그아웃된 뒤에도 입력 칸이 열려 있는 상태가 생겨요. 개인 기억 PR 이 피한 "보이는데 입력은 다른 곳으로 가는 상태"의 반대편이에요 |
| Esc 까지 영원히 버리기 | 거절 | Esc 를 모르는 사용자는 키가 전부 죽은 화면을 봐요. 풀리는 조건이 눈에 안 보여요 |
| 새 오버레이 `Orphaned` | 거절 | `Nav.overlay` 의 새 갈래는 렌더, 키맵, footer, 시험 매트릭스에 갈래를 하나씩 더해요. 막으려는 것은 키 하나인데 화면까지 바꿔요 |
| 모든 단축키에 확인 요구 | 거절 | 평소 사용성을 해치면서 드문 경우를 막아요(헌법 `gates.deny`) |

## 5. 장점과 단점

장점:

- 입력 칸 코드와 닫는 코드를 하나도 고치지 않아요. 새 입력 칸이 생겨도 `is_text_capture_active` 만 맞으면 따라와요.
- 사용자가 닫은 경우는 달라지지 않아요. 제출한 modal 이 reply 로 닫히는 정상 경로도 달라지지 않아요.
- 판정 함수가 순수해요. 시험은 보낸 요청과 저장한 상태만 봐요.

단점:

- hold 동안 일부러 누른 단축키가 최대 2.5초(마지막 글자 기준) 버려져요. Esc 한 번으로 풀 수 있어요.
- 2.5초는 측정하지 않은 값이에요.
- 치던 글은 여전히 사라져요. 이 RFC 는 글이 단축키가 되는 것만 막아요(6절).
- `Btw_query` 처럼 칸은 열려 있는데 글을 못 받는 상태가 닫히면 hold 가 불필요하게 걸려요.
- 시스템이 modal 을 **여는** 쪽은 막지 않아요. `update_http.ml:11265-11295` 는 reply 로 Wiki 편집 modal 을 열면서 composer 포커스를 꺼요. 그때 치던 글자는 새 modal 의 칸으로 들어가요. 반대 방향이라 이 설계 밖이에요.
- 선택지를 고르는 modal(Ask 선택지, Incidents 등)은 글이 아니라 명령 키를 받아요. 이 설계는 글자를 받는 칸만 다뤄요.

## 6. 개인 기억 화면의 P3 두 건

둘 다 이 설계로 풀리지 않아요. 확인한 사실만 적어요.

1. **한 칸 layout 이나 28줄 미만에서 사유가 지워져요.** 맞아요. `Standard` 는 `cols >= 100 && rows >= 28` 이에요(`model.ml:740`). 그보다 작으면 pane 이 하나라서 `pane_index >= 1` 이 거짓이고(zoom 하지 않았다면) `personal_memory_takes_keys` 가 `None` 이에요. `settle_personal_memory`(`update.ml:904`)가 확인을 거두고, `withdraw_confirmation` 이 `Confirming` 을 `Withdrawn` 으로 바꾸면서 `reason_input` 을 버려요(`personal_memory_store.ml:173`). hold 는 그 뒤 글자가 단축키가 되는 것만 막아요. 글을 살리려면 거둔 확인이 사유를 들고 있다가 화면이 돌아오면 되살려야 해요. 개인 기억 PR 이 일부러 피한 "보이는데 입력은 다른 곳으로 가는 상태"와 부딪히는 별도 설계라서 이 stack 에서 하지 않아요.
2. **앞선 철회의 답을 기다리는 동안 Enter 가 반응이 없어요.** 맞아요. `Personal_memory_store.begin_confirmation`(`personal_memory_store.ml:148`)이 `has_unanswered` 이면 `t` 를 그대로 돌려줘요. 알림이 없어요. 키가 단축키로 새는 일이 아니라서 hold 와 관계없어요. 이 stack 에서 하지 않아요.

## 7. 시험

화면 문구나 배치는 시험하지 않아요. 보낸 요청, 저장한 상태, 판정만 봐요. 새 시험 파일은 `test/masc_tui_v2/store/test_typing_guard.ml` 이에요.

- `Typing_guard` 의 판정표(순수 함수):
  - `Released` 면 모든 도착을 통과시켜요.
  - 시스템 메시지가 글자 받던 상태를 없앴을 때만 hold 가 시작돼요. 사용자 키·클릭이 닫으면 시작하지 않아요.
  - hold 에서 글자는 버리고 시각을 갱신해요. Esc 는 소비하고 끝내요. 클릭은 끝내고 통과해요. Ctrl·Alt·함수 키와 시스템 메시지는 통과해요.
  - `quiet_window_s` 가 지나면 끝나요. 중간에 버린 글자가 창을 뒤로 밀어요.
  - 글자를 받는 칸이 열려 있으면 끝나요.
- `Update.step`(Keepers 화면의 필터 칸):
  - 통제군: 사용자가 Esc 로 닫은 뒤 `W` 는 resume 요청 하나를 내요. 이게 깨지면 아래 시험이 의미 없어요.
  - 화면을 작게 줄였다가 되돌려서 시스템이 칸을 닫은 뒤 `W` 는 요청을 내지 않아요.
  - 거기서 Esc 한 번 뒤 `W` 는 요청 하나를 내요.
  - 같은 상태에서 붙여넣기는 composer 로 가지 않고, Esc 뒤에는 가요.
  - `Update.holds_input` 은 글자에 `true`, Ctrl 키와 시스템 메시지에 `false` 를 줘요. `app.ml` 의 `m` 토글은 이 값을 따라요.
- 제출하고 답을 기다리는 modal 은 글자를 받지 않는 상태로 세요. 그 modal 이 서버 끊김으로 닫혀도 hold 는 걸리지 않고, 제출하지 않은 modal 이 같은 일로 닫히면 걸려요. 사용자가 Esc 로 닫으면 걸리지 않아요.
- 기존 시험 한 곳을 고쳤어요. `test_ux_batch1_focus_resize_micro_zoom_and_cli_prefs` 의 UX-02 는 Micro 로 줄어든 화면에서 `z`, Enter, `?` 를 이어 쳐요. 줄어든 화면이 필터와 composer 를 닫은 직후라서 `?` 가 hold 에 걸려요. 시험이 보려는 것은 Micro 가 막는 키라서, 키를 치기 전에 Esc 를 한 번 눌러 hold 를 풀어요.

## 8. 열어 둔 결정

- `quiet_window_s` 2.5초. 더 짧으면 글을 치다 멈춘 사람이 새고, 더 길면 단축키를 더 오래 버려요.
- hold 동안 Enter 를 버릴지. 버리면 "칸이 사라진 줄 모르고 Enter 로 제출"이 막혀요. 대신 칸이 닫힌 것을 아는 사용자도 Enter 를 한 번 더 눌러야 해요.
- 토스트를 띄울지.
