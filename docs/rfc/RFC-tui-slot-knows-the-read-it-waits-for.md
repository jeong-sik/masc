---
rfc: "tui-slot-knows-the-read-it-waits-for"
title: "A TUI Slot Knows the Read It Waits For"
status: Draft (2·3단계 보류)
created: 2026-11-30
updated: 2026-12-05
author: vincent
related: []
---

# RFC tui-slot-knows-the-read-it-waits-for: TUI 칸은 자기가 기다리는 읽기를 안다

## 0. 요약

**2026-12-01: 1단계만 들어갔고 2·3단계는 보류했어요.** 이유와 다시 여는 조건은 5.1절에 있어요.

TUI 에 고장이 두 가지 있어요.

- 워크스페이스 불일치가 두 번 잇달아 오면 위키 문서 칸과 provider 계정 칸이 「불러오는 중」으로 남아요. 나가 있는 요청은 없어요(#55532).
- 같은 GET 이 쓸데없이 다시 나가요(#55562).
  - 새로고침(r) 한 번에 위키 문서와 아티팩트 목록을 두 번씩 읽어요.
  - 값이 있는 칸을 다시 읽다 decode 오류가 나면, j/k 를 누를 때마다 다시 읽어요.

둘 다 원인이 같아요.
TUI 의 칸(`Observed.t`)이 「지금 읽기가 나가 있는지」를 담지 못해요.

- `Loading` 에는 어느 epoch 의 읽기인지가 없어요. 요청 없이 「곧 읽을 것」을 뜻하는 `Loading` 도 있어요.
- `Value` 는 「다시 읽는 중」과 「다시 읽다 실패함」을 `stale = true` 하나로 뭉개요.

이 빈자리를 지금은 여러 장치가 메우고, 서로 맞지 않아요.

1. planner 는 `Loading` 칸을 다시 요청하고, executor 가 그 요청을 뒤에 GET 한 번으로 보내요.
2. epoch 가 바뀌면 `leave_old_epoch` 가 손으로 고른 칸만 되돌려요. 새 예약 둘이 이틀 사이에 이 목록을 빠뜨렸어요.
3. 칸 몇 개는 자기 읽기 상태를 따로 기록해요(1.2).

이 RFC 는 읽기를 `Observed.t` 에 넣어요.
칸은 기다리는 읽기의 epoch 와 기한, 읽는 동안 데이터가 바뀌었는지, 마지막 다시 읽기가 실패했는지를 담아요.
GET 을 보낼 때 그 칸을 예약하는 일은 GET 종류마다 빠짐없이 정해요.
planner 는 칸에 담긴 읽기를 보고 다시 요청할지 정해요.

## 1. 지금 (`a8faab256eb4f`)

| 무엇 | 지금 동작 | 근거 |
|---|---|---|
| 칸 타입 | `Loading { since_ns }` · `Value { data; observed_at; stale }` · `Absent` · `Unreported` · `Failed { reason; retryable; at }` | `lib/masc_tui/core/observed.ml:1-7` |
| 다시 읽기 실패 | `Value` 칸이면 `reason` 과 `retryable` 을 버리고 `stale = true` 만 남겨요 | `observed.ml:14-16` |
| 바뀌었다는 알림 | `Loading` 칸은 그대로 둬요. 읽는 동안 온 알림은 칸에 흔적이 없어요 | `observed.ml:54-58` |
| 다시 요청할지 | `needs_fetch` 는 `Loading`·stale 값·`Absent`·`Unreported`·다시 해 볼 실패에 참이에요. 부르는 곳은 `view_fetches.ml` 안의 160곳이에요 | `lib/masc_tui/store/view_fetches.ml:12-23` |
| planner 의 다른 규칙 | `needs_fetch` 말고 `Observed.Loading` 을 직접 보는 줄이 `view_fetches.ml` 에 30줄 있어요. 네 곳은 `not (Observed.is_loading read)` 로 `Loading` 을 다시 요청하지 않아요 | `view_fetches.ml:323,510,676,819` |
| 읽기 예약 | `step` 이 내보내는 GET 을 보고 일곱 함수가 칸을 바꿔요. 빈 칸은 `Loading`, 값이 있는 칸은 stale 값이 돼요. RBAC 필터를 지난 명령만 봐요 | `update.ml:814-975`, 호출은 `update.ml:1066-1085` |
| 예약하지 않는 GET | GET 종류는 136가지예요. 일곱 함수가 보는 것은 그중 일부예요. 아티팩트 목록(`Get_artifacts`)도 예약하지 않아요 | `lib/masc_tui/store/cmd.ml`, `update.ml:932-953` |
| 지난 epoch 의 답 | 버려요 | `update.ml:467-469` |
| epoch 가 바뀔 때 | `leave_old_epoch` 가 손으로 고른 칸만 되돌려요 | `update.ml:705-809`, 호출은 `update.ml:982` |
| 겹친 GET | executor 는 나가 있는 GET 과 같은 요청을 버리지 않아요. 앞의 GET 이 성공하면 한 번 더 보내요. 앞의 GET 이 예외로 끝나면 그 한 번도 버려요 | `lib/masc_tui/app/cmd_executor.ml:1327-1340,1362-1369` |
| 겹치지 않는 GET | `Get_chat_queue`·`Get_chat_status`·저장 뒤가 아닌 `Get_keeper_operator_note` 는 겹침 처리를 받지 않고 매번 나가요 | `cmd_executor.ml:1160-1166,1177-1180` |
| 답이 오지 않는 GET | executor 가 닫혔으면 답 없이 끝나요. 실행 중 예외는 칸이 아니라 토스트(`Reply_action_ack`)로만 알려요 | `cmd_executor.ml:1081-1104,1357-1360` |
| timeout | GET 마다 timeout 이 있고, 넘기면 `Transport` 오류 답이 와요 | `cmd_executor.ml:109` |
| 쉬는 동안 | tick 은 planner 를 돌리지 않아요. 쉬는 동안 HTTP 요청은 없어요 | `update.ml:367-370` |
| 불일치 답 | `err_reply` 는 칸을 실패로 바꾸지 않아요 | `update_http.ml:1035-1041` |
| 계속되는 불일치 | epoch 를 올리고 명령 없이 끝나요. 자동 재시도를 막는 장치예요 | `update_http.ml:51-77` |

### 1.1 일곱 예약과 `leave_old_epoch`

| 예약 함수 | 칸 | epoch 가 바뀔 때 되돌리나 | 근거 |
|---|---|---|---|
| `reserve_board_view_read` | Board 격리 목록 | 예. `Board_recovery.invalidate` | `update.ml:769` |
| `reserve_sandbox_view_reads` | Keeper sandbox | 예. `detach_keeper_sandbox_reads` | `update.ml:785` |
| `reserve_work_reads` | ask·tool 승인·gate·planning | 예. `clear_work_reads` 가 `Loading` 을 `Unreported` 로 | `update.ml:793` |
| `reserve_workspace_file_read` | 코드 탭에서 연 파일 | 예. `Loading` 을 `Unreported` 로 | `update.ml:775-780` |
| `reserve_file_peek_read` | File inspector | 예. `drop_file_peek_content` | `update.ml:786` |
| `reserve_account_reads` | provider 계정·integration | **아니요** | 11-27 `fa8ac58`(#55063) 에 예약만 더함 |
| `reserve_wiki_page_reads` | 위키 문서 | **아니요** | 11-28 #55521 에 예약만 더함 |

새 예약을 더할 때 이 목록도 같이 고쳐야 해요. 이틀 사이에 두 번 빠뜨렸어요.

### 1.2 칸마다 따로 만든 읽기 기록

| 칸 | 기록 | 근거 |
|---|---|---|
| Keeper sandbox | `requested_at`(읽기가 나감), `retained`(실패 뒤 남긴 값), `invalidated_during_read`(읽는 중 알림) | `lib/masc_tui/store/infra_store.mli:91-99` |
| 아티팩트 목록 | `artifact_list_generation`. 알림마다 올리고, 옛 generation 의 답은 stale 로 넣거나 버려요 | `knowledge_store.ml:1959-1962`, `update_http.ml:3786-3793` |
| 운영자 메모 | `operator_note_read_after`. 저장보다 먼저 나간 읽기의 답은 버려요 | `keeper_context_store.ml:1682`, `update_http.ml:921-926` |
| 도구 결과 | `tool_result_inflight` 집합 | `keeper_context_store.mli:115` |
| Board 격리 목록 | Keeper 마다 generation | `board_recovery.ml:23-37` |
| 검증 목록 | `verification_generation`. 지금 것이 아닌 답은 버려요 | `update.ml:851-857`, `update_http.ml:2747-2766` |

### 1.3 `Loading` 을 만드는 29곳

`Observed.loading` 을 부르는 코드는 29곳이에요(`rg -n 'Observed\.loading' lib`, 주석 한 줄 뺌). 뜻이 셋으로 갈려요.

| 뜻 | 곳 |
|---|---|
| 요청을 보내며 예약 | GET: `update.ml:834,906,940,963`, `board_recovery.ml:26`, `infra_store.ml:1824`, `knowledge_store.ml:1878`, `work_store.ml:914,1542`, `keeper_context_store.ml:1680`, `model.ml:318,361`, `update_input.ml:1297`, `update_http.ml:2231,5004`. 답이 칸을 채우는 POST: MCP 호출 결과 `update_actions.ml:2909`, `update_nav.ml:6683`, 브라우저 탭 `runtime_store.ml:1092`, 대기열 run-next `update_input.ml:804` |
| 요청 없이 「곧 읽을 것」 | 시작 값 `fleet_store.ml:190,192`, 대화 탭에 들어갈 때 `fleet_store.ml:3329`, 설정 대상을 바꿀 때 `config_store.ml:945`, 저장소 활동 상수 `infra_store.ml:934`, 도구 결과 집합에서 만든 값 `keeper_context_store.ml:483`, 도구 목록 준비 `runtime_store.ml:786` |
| HTTP 가 아닌 일을 기다림 | memory diagram 렌더 `update_nav.ml:3551` |
| 화면이 그리려고 만듦 | `screen_knowledge.ml:150`, `overlays.ml:2958` |

두 번째 줄의 칸들은 지금 `needs_fetch` 가 `Loading` 에 참이라서 planner 가 요청해요.
`runtime_store.ml:786` 은 `Reply_tools_catalog` 를 처리하는데, #54483 뒤로 이 답을 보내는 곳이 없어요. `Get_tools_catalog` 의 답은 `Reply_tools_dashboard` 예요.

## 2. 고장

### 2.1 불일치 뒤 남은 「불러오는 중」(#55532)

1. epoch 5 에서 위키 문서 읽기가 나가요. 예약이 칸을 `Loading` 으로 바꿔요.
2. 답이 `Workspace_mismatch` 예요. `err_reply` 는 칸을 실패로 바꾸지 않아요. epoch 를 6 으로 올리고 다시 핸드셰이크해요.
3. 핸드셰이크도 불일치예요. epoch 를 7 로 올리고 명령 없이 끝나요(`update_http.ml:51-77`). `Probing_health` 상태라 공개 GET 말고는 나가지 않아요.
4. `leave_old_epoch` 는 위키 문서 칸을 모르므로, 그 칸은 `Loading` 그대로예요.
5. 화면은 「불러오는 중」인데 기다릴 답이 없어요. r 을 누르면 다시 요청해서 풀려요.

provider 계정·integration 칸도 같은 경로를 타요.

### 2.2 같은 GET 을 두 번 보냄(#55562 첫째)

1. 위키 탭에 라벨 없는 `![[artifact:…]]` 가 있는 문서가 열려 있고, 목록은 읽은 상태예요.
2. r 을 누르면 모든 칸이 stale 이 되고, 색인·문서·목록을 한 번에 요청해요.
3. 목록 답보다 색인 답이 먼저 와요. 그 답이 `selected_wiki_page_fetch` 를 불러요(`update_http.ml:3651-3654`).
4. 문서 칸과 목록 칸이 stale 값이라 `needs_fetch` 가 참이에요. 둘을 다시 요청해요.
5. executor 는 그 둘을 뒤에 한 번씩 더 보내요. 문서도 목록도 두 번 읽어요.

문서 칸은 예약이 있어도 `Value` 를 stale 로만 바꿔서 「다시 읽는 중」을 담지 못해요. 목록 칸은 예약이 아예 없어요.

### 2.3 실패한 다시 읽기를 계속 요청함(#55562 둘째)

1. 목록 칸이 값을 가진 뒤 SSE 알림으로 stale 이 돼요.
2. 다시 읽은 답이 decode 오류예요. `fetch_failed` 는 값을 지키고 `stale = true` 만 남겨요.
3. `needs_fetch` 는 stale 값에 참이에요. 위키 커서를 옮길 때마다 목록을 다시 읽고, incident 가 하나씩 쌓여요.

403·404·decode 오류처럼 다시 해도 안 될 실패도 같아요. `retryable` 이 버려졌기 때문이에요.

### 2.4 장치들이 서로 맞지 않음

- `needs_fetch` 가 `Loading` 을 다시 요청하는 데는 이유가 있어요.
  - 읽는 동안 데이터가 바뀌어도 칸에 흔적이 남지 않아요(`observed.ml:54-58`).
  - 요청 없이 `Loading` 으로 둔 칸(1.3 둘째 줄)은 planner 가 요청해야 읽혀요.
- 그런데 네 planner 는 `Loading` 을 다시 요청하지 않아요. 그 칸들은 읽는 동안 온 알림을 잃어요.
- 칸 몇 개는 generation 이나 따로 만든 기록으로 이 문제를 풀었어요(1.2). 칸마다 규칙이 달라서, 같은 상황에서 칸에 따라 결과가 달라요.

## 3. 제안

### 3.1 타입

`Observed.t` 가 읽기를 담아요. 타입은 `private` 로 둬요.
밖에서 패턴 매치는 할 수 있고, 값은 아래 함수로만 만들어요.

```ocaml
(* lib/masc_tui/core/observed.mli *)

type read = {
  epoch : Epoch.t;            (* 지금 나가 있는 호출을 보낸 epoch *)
  since_ns : Clock.Mono.t;    (* 이 읽기의 첫 호출을 보낸 시각 *)
  deadline_ns : Clock.Mono.t; (* 지금 나가 있는 호출을 보낸 시각 + 그 호출의 timeout *)
  invalidated : bool;         (* 읽기가 나간 뒤 데이터가 바뀌었다는 알림이 왔다 *)
}

type failure = { reason : string; retryable : bool; at : Clock.Mono.t }

type freshness =
  | Fresh                     (* 답이 지금도 맞다 *)
  | Stale                     (* 답 뒤에 바뀌었다는 알림이 왔거나, 다시 읽기가 실패했다 *)

type reading =
  | Idle                      (* 나가 있는 읽기가 없고, 마지막 읽기도 실패하지 않았다 *)
  | Reading of read           (* 값을 둔 채 다시 읽는 중 *)
  | Read_failed of failure    (* 값을 둔 채 마지막 다시 읽기가 실패했다 *)

type +'a t = private
  | Unreported
  | Loading of read           (* 가진 값 없이 읽는 중. 늘 읽기가 있다 *)
  | Value of { data : 'a; observed_at : Clock.Mono.t; freshness : freshness; reading : reading }
  | Absent
  | Failed of failure

type 'a answer                (* 답 하나. [settle] 로만 칸에 넣는다 *)

val reserve : read -> 'a t -> 'a t
val extend : read -> 'a t -> 'a t     (* 같은 읽기의 다음 호출이 나감 *)
val supersede : read -> 'a t -> 'a t  (* 새 읽기가 나가 있는 읽기를 앞지름 *)
val settle : 'a answer -> 'a t -> 'a t
val invalidate : 'a t -> 'a t

val answer : observed_at:Clock.Mono.t -> 'a -> 'a answer
val answer_absent : 'a answer
val answer_failed : failure -> 'a answer
val answer_not_ready : 'a answer
(** 서버가 아직 준비되지 않았다는 답이에요. 읽기는 끝났고 다시 읽어야 해요. *)

val unreported : 'a t
val known : observed_at:Clock.Mono.t -> 'a -> 'a t
(** 어느 칸의 답도 아닌 값이에요. decoder 가 응답에서 읽은 필드, store·화면이 다른 값으로 계산한 수, 시험이 넣는 값이에요. *)
```

- `Value` 는 두 가지를 따로 들어요. `freshness` 는 답이 지금도 맞는지, `reading` 은 그 칸의 읽기가 무엇을 하고 있는지예요. 1·2단계의 화면과 검증 판정은 지금처럼 `freshness` 만 읽고, 2단계의 `needs_fetch` 가 `reading` 을 읽어요. 3단계의 `shown` 은 둘 다 읽어요(3.6).
- 처음 안은 다시 읽기를 `freshness` 의 생성자로 뒀어요(4절 F). 그러면 다시 읽기 전 값이 `Fresh` 였는지 잊어요. 알림 없이 force 로 다시 읽는 최신 값(인증 뒤의 `fetches_for_current_view ~force:true`)이 「마지막 조회」로 보이고 판정이 막혀요.
- `Epoch` 를 `lib/masc_tui/store` 에서 `lib/masc_tui/core` 로 옮겨요. 15줄이고 `Int` 만 써요. `core` 의 dune 은 `mtime.clock.os` 만 보고, `Epoch` 를 쓰는 21개 파일은 모두 `Masc_tui_core` 를 열거나 이름을 붙여 써요.
- 지금의 `Observed.loading ~since_ns` 는 지워요. 1.3 의 29곳이 모두 컴파일에서 걸리고, 곳마다 셋 중 하나를 골라요.
  - 요청을 보내는 곳은 그 요청의 `read` 로 `reserve` 해요. 답이 칸을 채우는 POST 도 POST timeout 으로 `read` 를 만들어요.
  - 여러 번 답하는 읽기의 다음 호출은 `extend`, 나가 있는 읽기를 일부러 앞지르는 요청은 `supersede` 예요. 어느 자리가 어느 것을 쓰는지는 3.2 아래 표에 있어요.
  - 요청 없이 「곧 읽을 것」은 `unreported` 로 둬요. 그 GET 이 나가는 `step` 에서 예약돼요. planner·SSE·답 처리 중 어느 경로가 보내도 같은 `step` 을 지나요. 그래서 화면은 지금처럼 읽는 동안 「불러오는 중」을 그려요. 첫 GET 이 나가기 전에는 미보고 문구를 그려요(예: health 답 전의 shell). 지금은 이때도 「불러오는 중」이에요. 예약 없이 남는 칸은 1.3 의 도구 결과(`tool_result_inflight` 로 그림), 실행되지 않는 `Reply_tools_catalog` 갈래, 화면이 만든 board 미리보기예요.
  - HTTP 가 아닌 일을 기다리는 칸은 `Observed.t` 에서 빼서 그 일의 타입을 둬요. memory diagram 렌더예요.
- 임시 상태 생성자는 두지 않아요. 「읽을 의도」는 `Unreported` 와 `needs_fetch` 가 지금처럼 맡아요.
- 지금의 `Observed.value` 는 지워요. 부르는 곳(#55779 뒤 lib 225곳, 시험 215곳)이 모두 컴파일에서 걸려요. 곳마다 셋 중 하나를 골라요.
  - store 가 읽기의 답을 넣는 164곳은 `settle (answer …)` 이에요. 바꾸는 칸을 둘째 인자로 넘겨요. key 로 찾는 칸은 그 key 의 칸을, 없으면 `unreported` 를 넘겨요.
  - 칸의 답이 아닌 값은 `known` 이에요. protocol decoder 15곳, store 가 다른 값으로 계산한 14곳, 화면·ui 가 그래프에 넘기는 31곳, 시험 215곳이에요.
  - 화면 1곳(overlays 의 context 게이지)은 roster 칸을 `Observed.map` 으로 바꿔요. 관측 시각과 freshness 가 그대로 남아요.
- `private` 로 막히는 곳은 store 다섯 곳의 직접 생성(`config_store.ml:402,1028,1086`, `keeper_context_store.ml:488,520`)이에요. `Observed.map` 으로 바꿔요. 시험은 `Observed.Absent`·`Observed.Unreported` 를 값으로 쓴 11곳을 `absent`·`unreported` 로 바꿔요.
- `private` 타입은 공변(`+'a`)으로 적어요. 적지 않으면 `let x = Observed.failed …` 가 다형이 아니게 돼요.

### 3.2 전이

`Value` 열의 결과는 바뀌는 필드만 적어요. 적지 않은 필드는 그대로예요. `settle` 행만은 data 와 관측 시각도 답의 것으로 바뀌어요.

| 일 | `Unreported`·`Absent`·`Failed` | `Loading r` | `Value`, `reading` 이 `Idle`·`Read_failed` | `Value`, `reading = Reading r` |
|---|---|---|---|---|
| `reserve r'` (GET 을 보냄) | `Loading r'` | `r` 가 살아 있으면 그대로, 아니면 `Loading r'` | `reading = Reading r'` | `r` 가 살아 있으면 그대로, 아니면 `reading = Reading r'` |
| `settle (answer data)` | `Value Fresh Idle` | `r.invalidated` 면 `Value Stale Idle`, 아니면 `Value Fresh Idle` | `Value Fresh Idle` | `r.invalidated` 면 `Value Stale Idle`, 아니면 `Value Fresh Idle` |
| `settle answer_absent` | `Absent` | `r.invalidated` 면 `Unreported`, 아니면 `Absent` | `Absent` | `r.invalidated` 면 `Unreported`, 아니면 `Absent` |
| `settle (answer_failed f)` | `Failed f` | `Failed f`. `r.invalidated` 면 `retryable = true` | `freshness = Stale`, `reading = Read_failed f` | `freshness = Stale`, `reading = Read_failed f`. `r.invalidated` 면 `retryable = true` |
| `settle answer_not_ready` | `invalidate` 와 같아요 | `Unreported` | `freshness = Stale`, `reading = Idle` | `freshness = Stale`, `reading = Idle` |
| `extend r'` (쪽 답이 가드를 지남) | `supersede r'` 와 같아요 | `Loading { r' with invalidated = r.invalidated }` | `supersede r'` 와 같아요 | `reading = Reading { r' with invalidated = r.invalidated }` |
| `supersede r'` (앞지르는 요청) | `Loading r'` | `Loading r'` | `reading = Reading r'` | `reading = Reading r'` |
| `invalidate` (바뀌었다는 알림) | `Failed` 는 `retryable = true` 로, 나머지는 그대로 | `Loading { r with invalidated = true }` | `freshness = Stale`. `Read_failed f` 는 `retryable = true` 로 | `freshness = Stale`, `reading = Reading { r with invalidated = true }` |

- `Value Fresh Idle` 은 `freshness = Fresh`, `reading = Idle` 인 값이에요.
- 다시 읽기는 `freshness` 를 바꾸지 않아요. 알림 없이 다시 읽는 최신 값은 답이 올 때까지 최신으로, 알림 뒤 다시 읽는 값은 stale 로 보여요. 알림이나 쓰기를 받은 자리는 GET 을 보내기 전에 `invalidate` 해요.
- r 키는 다시 읽기 전에 모든 칸을 `invalidate` 해요(`Model.mark_all_domains_stale`). 그래서 r 키로 다시 읽는 값은 지금처럼 stale 로 보여요.
- 다시 읽기의 실패는 지금 `fetch_failed` 처럼 값을 stale 로 두고, 실패를 `reading` 에 남겨요.

- 「살아 있음」은 3.3 이 정해요. `reserve` 는 새 읽기 `r'` 의 epoch 와 `since_ns` 로 옛 읽기 `r` 가 살아 있는지 봐요.
- `extend` 는 같은 읽기가 이어질 때 epoch 와 기한만 다음 호출의 것으로 옮겨요. 같은 읽기인지는 `since_ns` 로 봐요. 그래서 부르는 쪽은 첫 호출을 보낸 시각을 `r'.since_ns` 로 넣어요(지금 `Reply_chat_queue` 의 `requested_at`). `invalidated` 는 읽기 전체에 대한 사실이라 그대로 둬요. 시각이 다른 쪽도 store 의 가드를 지난 새 읽기라서 칸을 가져가요. 칸에 적힌 알림은 남겨요. 알림이 새 읽기를 보내기 전에 왔는지 뒤에 왔는지 store 는 몰라요. run-next 의 다시 읽기처럼 store 가 적은 시각과 executor 가 찍은 시각이 다른 읽기도 있어요. 한 번 더 읽는 편이 알림을 잃는 것보다 나아요.
- `supersede` 는 나가 있는 읽기를 버려요. 버린 읽기의 답은 store 의 가드가 `since_ns` 로 버려요. `Reply_chat_queue` 는 칸에 적힌 시각(읽기의 `since_ns`, 값의 관측 시각, 실패 시각)보다 먼저 보낸 요청의 답을 버려요(`update_http.ml` 의 `Reply_chat_queue` 첫 가드). 새 읽기는 알림 뒤에 나갔으니 `invalidated` 가 거짓이에요.

| 보내는 자리 | 전이 |
|---|---|
| planner·SSE·답 처리가 보내는 GET(`step` 의 예약) | `reserve` |
| 알림·쓰기 뒤의 다시 읽기(아래 목록) | `invalidate` 뒤 `reserve` |
| 검증 목록의 다음 generation(`step` 의 `Get_verifications` 예약) | `supersede`. 지난 generation 의 답은 store 가 버려요 |
| chat queue 의 다음 쪽(`Reply_chat_queue`, `result = None`) | `extend` |
| planning 의 Goals 답 뒤 Tasks(`Work_store.await_planning_tasks`) | `extend` |
| run-next POST(`update_input.ml`)와 그 답 뒤의 다시 읽기(`Reply_keeper_run_next`) | `supersede` |
| 운영자 메모를 쓴 뒤의 다시 읽기(`Keeper_context_store.settle_operator_note_write`) | `invalidate` 뒤 `supersede`. `operator_note_read_after` 가 앞 읽기의 답을 버려요 |
| board 복구 목록의 다음 generation(`Board_recovery.read`) | `supersede`. 지난 generation 의 답은 store 가 버려요 |

- 알림·쓰기 뒤의 다시 읽기는 이래요. asks 는 `Agent_input_required`·`Keeper_asks_changed`, gate 는 승인 대기열·규칙·gate 모드 알림과 gate 결정·gate 변경 결과(`Work_store.invalidate_gate`), tool approvals 는 `Tool_approval_waits_changed`, planning 은 `Pending_confirms_changed`·`Goal_projection_changed`·검증 결정(`Work_store.invalidate_planning`)이에요. 쓰기의 ack 가 화면을 force 로 다시 읽을 때(`Reply_action_ack`)는 그 읽기가 다시 읽는 Work 칸(asks·tool approvals·gate·planning·검증 목록)을 먼저 `invalidate` 해요. ack 는 쓰기가 어느 답을 바꿨는지 모르거든요. 1e-2a 까지는 `Update.start` 가 이 칸의 GET 을 예약할 때 값을 stale 로 둬서, 이 자리들은 `invalidate` 를 부르지 않았어요.
- 알림 없는 다시 읽기는 최신으로 남아요. 이미 연 파일을 다시 여는 운영자, gate 재시도(`Slash.Gate_retry`), 권한이 바뀐 뒤의 force 읽기, Keeper 수명 작업 뒤 Keeper 탭의 force 읽기예요.
- key 를 data 에 두는 칸은 key 가 같을 때만 그 칸을 넘기고, 다르면 `unreported` 를 넘겨요. 열린 파일(`Infra_store.open_file_for_current`)과 저장소 변경(`repo_id`)이 지금 이렇게 읽기를 예약해요. 실패를 받는 칸을 바꿀 때는 5.1의 조건을 따라요.
- 아래 자리는 지금처럼 값을 버리고 「불러오는 중」으로 읽어요. 칸 대신 `unreported` 를 넘겨서 `Loading r` 가 돼요.
  - 대기열 읽기(`Fleet_store.queue_read_slot`), board 복구 목록, harness 읽기(`harness_read`): data 가 없거나, `view_fetches.ml` 의 `is_loading` 가드(대기열·board 복구·harness)가 `Loading` 만 읽기로 봐요. 값을 두면 읽는 동안 planner 가 다시 요청해요.
  - 브라우저 탭 목록, 이미지 inspector 의 r 키: 화면이 `Loading` 에만 spinner 를 그려요.
  - MCP 도구 호출 결과, 다른 이미지, 다른 board 글이나 강제로 다시 읽는 글: 앞 값은 이 요청의 답이 아니에요.
  - 앞의 둘은 2단계가 가드를 `needs_fetch` 로 바꾸고 3단계 `shown` 이 다시 읽는 중을 그린 뒤 칸을 넘겨요.
- `harness_health` 는 지금처럼 읽기 전에 `invalidate` 하고, 읽기는 `harness_read` 가 들어요.

- run-next 를 `reserve` 로 두면 순서를 바꾸기 전에 나간 대기열 답이 가드를 지나 옛 순서를 화면에 넣어요. 지금 `cmd_executor.ml` 이 `Get_chat_queue` 를 합치지 않는 이유(새 요청이 멈춘 옛 요청을 앞지르기)와 같은 규칙이에요.
- 읽는 동안 알림이 오면 답은 `Stale` 이나 `Unreported` 로 들어가요. 실패해도 다시 해 볼 실패로 남아요. 알림이 답에 덮여 사라지지 않아요.
- 서버의 준비 중 답은 `answer_not_ready` 로 끝내요. 지금 그런 답은 `Reply_tools_dashboard` 의 `is_warming` 하나이고, `tools_dashboard` 를 stale 로 둬요(`update_http.ml:6070-6081`). 표의 결과가 지금 동작과 같아요. 값은 두고, 읽기는 끝내고, `needs_fetch` 가 다시 요청해요.
- `invalidate` 가 `Failed` 를 `retryable = true` 로 바꾸는 지금 동작(`observed.ml:57`)은 그대로예요.
- `Absent` 답이 알림 뒤에 오면 `Unreported` 로 두는 것은 Keeper sandbox 가 지금 하는 일과 같아요(`infra_store.ml:450-454,470-478`).

### 3.3 읽기가 살아 있음

읽기 `r` 는 두 조건을 모두 만족할 때 살아 있어요.

- `r.epoch` 가 지금 epoch 예요. 지난 epoch 의 답은 버려지니까요(`update.ml:467-469`).
- 지금 시각이 `r.deadline_ns` 보다 앞이에요.

`deadline_ns` 는 지금 나가 있는 호출을 보낸 시각에 그 호출의 timeout 을 더한 값이에요.
여러 번 답하는 읽기는 중간 답마다 `extend` 로 다음 호출의 기한을 받아요. `since_ns` 는 첫 호출을 보낸 시각으로 남아요.
그래서 쪽이 여러 개인 대기열 읽기는 쪽마다 timeout 하나를 받아요. 읽기 전체가 한 호출 timeout 을 넘어도 죽은 읽기가 되지 않아요.
timeout 표(`timeout_sec_for_get`)는 1c(#55772)에서 `store` 의 `Cmd` 로 옮겼어요. executor 와 예약이 같은 표를 읽어요.

기한을 두는 이유예요.

- 답이 오지 않고 끝나는 GET 이 있어요. executor 가 닫혔을 때와 실행 중 예외가 났을 때예요(1절).
- store 의 가드가 지금 epoch 의 답을 버리는 곳도 있어요(1.2 의 generation, 운영자 메모).
- 기한이 없으면 이런 칸은 영영 「읽는 중」이에요. 지금은 planner 가 `Loading` 을 다시 요청해서 이것을 가려요.

장점과 단점이에요.

- 장점: 답을 잃는 길을 하나씩 찾아 막지 않아도 칸이 스스로 풀려요. 기한을 너무 짧게 잡아도 손해는 GET 한 번이에요. 나가 있는 GET 과 겹치면 executor 가 뒤에 한 번으로 보내요.
- 단점: planner 가 지금 시각(`m.freshness.last_mono`)을 봐야 해요. 답이 timeout 보다 늦게 오면 GET 이 한 번 더 나가요.
- 횟수 상한이나 cooldown 이 아니에요. 요청을 누르는 장치가 아니라, 나간 읽기를 얼마나 믿을지를 그 GET 의 timeout 으로 정해요.

### 3.4 예약은 GET 종류마다 정한다

일곱 예약 함수와 1.3 의 예약 자리를 함수 하나로 모아요.

```ocaml
(* lib/masc_tui/store/read_slot.mli *)
type t =
  | Wiki_page of string
  | Artifact_list
  | Provider_accounts
  | (* … 칸마다 하나 *)
  | Untracked

val of_get : Cmd.get_request -> t      (* 136가지 GET 종류를 빠짐없이 match *)
val reserve : t -> Observed.read -> Model.t -> Model.t   (* 칸마다 빠짐없이 match *)
```

- `step` 은 RBAC 필터를 지난 GET 마다 `of_get` 으로 칸을 찾아 `reserve` 해요. 지금 일곱 함수가 하는 자리예요(`update.ml:1066-1085`).
- `Untracked` 는 GET 종류마다 이름을 적어서 골라요. `_ ->` 로 묶지 않아요. 새 GET 종류를 더하면 컴파일러가 칸을 정하라고 해요.
- SSE 처리가 직접 내보내는 GET 도 `step` 을 지나므로 같이 예약돼요.
- 2단계는 지금 예약하는 칸, 1단계가 첫 읽기를 예약하는 칸(shell·Keeper 목록·설정 schema·대화 기록·저장소 변경), 아티팩트 목록을 칸으로 두고, 나머지는 `Untracked` 로 시작해요.

### 3.5 다시 요청할지

```ocaml
val needs_fetch : force:bool -> epoch:Epoch.t -> now:Clock.Mono.t -> 'a Observed.t -> bool
```

| 칸 | `force = false` |
|---|---|
| `Loading r`, `Value { reading = Reading r }` | `r` 가 살아 있지 않을 때만 참 |
| `Value { freshness = Fresh; reading = Idle }` | 거짓 |
| `Value { freshness = Stale; reading = Idle }` | 참 |
| `Value { reading = Read_failed f }`, `Failed f` | `f.retryable` |
| `Absent`, `Unreported` | 참 (지금과 같음) |

`force = true`(r 키 등)는 지금처럼 늘 참이에요.
executor 가 겹친 GET 을 뒤에 한 번 더 보내는 동작도 그대로 둬요.
`view_fetches.ml:510` 과 `keeper_sandbox_needed`(`infra_store.ml:503-511`)는 지금 force 여도 나가 있는 읽기를 다시 요청하지 않아요. 2단계에서 이 규칙을 따르게 해요.

이 규칙으로 바뀌는 것이에요.

- 2.2: 문서 칸과 목록 칸이 `reading = Reading r` 이라 색인 답의 planner 가 다시 요청하지 않아요. 한 번씩만 읽어요.
- 2.3: 다시 해도 안 될 실패는 `reading = Read_failed { retryable = false }` 라 j/k 가 다시 요청하지 않아요. 다음 알림이 `retryable = true` 로 바꾸면 다시 읽어요.
- 2.1 의 planner 쪽: 지난 epoch 의 읽기는 살아 있지 않으니 다음 계획에서 다시 요청해요.
- 1.3 둘째 줄의 칸은 `Unreported` 라서 지금처럼 planner 가 요청하고, GET 이 나가는 `step` 에서 `Loading` 이 돼요.

달라지는 것도 있어요.

- 지금은 읽는 동안 planner 가 돌면 `Loading` 을 다시 요청하고, executor 가 뒤에 한 번 더 읽어요. 그래서 읽는 동안 온 알림이 곧바로 반영돼요.
- 제안대로면 읽는 동안 다시 요청하지 않아요. 답은 `Stale` 로 들어가고, 다음 계획(이동·키 입력·SSE)에서 다시 읽어요. tick 은 planner 를 돌리지 않으므로 그 사이는 stale 값이 보여요.
- 지금 `Loading` 칸에 온 알림은 아예 사라져요(`observed.ml:58`). 제안은 그것을 `Stale` 로 남기므로, 놓치는 경우는 줄어요.

### 3.6 화면 쪽

죽은 읽기를 「불러오는 중」으로 그리면 2.1 이 화면에 남아요.
화면은 칸을 `shown` 으로 바꿔서 그려요.

```ocaml
type 'a shown =
  | Shown_reading
  | Shown_value of { data : 'a; observed_at : Clock.Mono.t; stale : bool; rereading : bool;
                     last_failure : failure option }
  | Shown_absent
  | Shown_unreported
  | Shown_failed of failure

val shown : epoch:Epoch.t -> now:Clock.Mono.t -> 'a Observed.t -> 'a shown
```

- 살아 있는 읽기만 `Shown_reading` 이에요. 죽은 `Loading` 은 `Shown_unreported` 예요.
- `Shown_value` 의 `stale` 은 `freshness` 그대로예요. `rereading` 은 `reading` 의 읽기가 살아 있을 때만 참이고, `last_failure` 는 `Read_failed` 의 실패예요.
- 컴파일러는 화면 자리를 찾아 주지 못해요. `Loading _` 패턴은 바뀐 타입에서도 컴파일돼요.
- 그 자리는 화면 모듈의 `Observed.Loading` 123줄(`screens_core` 36, `screens_domain` 56, `screens_ops` 31), `is_loading` 11곳, `Format_val.format_observed`(`lib/masc_tui/core/format_val.ml:77-79`)예요.

### 3.7 바뀌지 않는 것

- 서버, wire 형식, ledger 는 그대로예요. TUI 안의 상태만 바뀌어요.
- RBAC 필터와 executor 의 겹침 처리는 그대로예요.
- `leave_old_epoch` 에서 읽기와 상관없는 정리(로그 cursor, 채팅 stream, File inspector 본문)는 그대로예요. 다른 서버 프로세스를 가리킬 수 있어서 지우는 것이에요.
- 1.2 의 generation 은 「옛 답을 버린다」는 다른 일도 해요. 이 RFC 는 generation 을 지우지 않아요.

## 4. 대안

| 대안 | 장점 | 단점 | 판단 |
|---|---|---|---|
| A. `leave_old_epoch` 에 빠진 두 칸을 더함 | 두 줄이에요 | 다음 예약이 또 빠뜨려요. 2.2·2.3 은 그대로예요 | 하지 않아요 |
| B. 예약 칸만 닫힌 합타입으로 | 새 GET 을 컴파일러가 잡아요 | 2.2·2.3 은 그대로예요. 예약과 칸 상태가 따로 놀아요 | 3.4 에 넣어 같이 해요 |
| C. `Observed.t` 를 `{ held; read : read option }` 레코드로 | 「아는 것」과 「하는 일」이 갈라져요. 화면 자리도 컴파일러가 찾아요 | 생성자를 쓰는 lib 1,091줄과 test 145줄을 한 번에 고쳐야 해요. 나눠 넣을 수 없어요 | 3단계에서 다시 봐요 |
| D. planner 가 답마다 돈다 | 답 뒤의 계획을 처리기마다 적지 않아도 돼요 | `Absent`·다시 해 볼 실패에 참이라 답→요청→답이 쉬지 않고 돌아요 | 하지 않아요 |
| F. 다시 읽기를 `freshness` 의 생성자(`Rereading`·`Reread_failed`)로 | 생성자 하나라 `freshness` match 를 컴파일러가 다 찾아요 | 다시 읽기 전 값이 `Fresh` 였는지 잊어요. 1단계는 다시 읽는 최신 값을 stale 로 그리고 판정을 막아요. 3단계 `shown` 은 알림 뒤 다시 읽는 값을 최신처럼 그려요 | 하지 않아요. 1e-1(#55819)에서 `reading` 으로 바꿨어요 |
| G. `Value` 에 `state = Settled of freshness \| Rereading of freshness * read \| Reread_failed of failure` | 일어나는 다섯 상태만 표현해요. `freshness` 필드가 없어져서 2단계 자리(`view_fetches.ml` 의 `freshness` 갈래 54곳)를 컴파일러가 찾아요 | `freshness` 갈래 lib 117곳을 한 번에 고쳐야 해요. 화면처럼 `freshness` 만 보면 되는 자리까지 바뀌어요. 다시 읽기의 실패를 stale 로 두는 것은 지금 동작을 지키는 정책이라, 타입에 박으면 바꾸기 어려워져요 | 하지 않아요. 2단계에서 세는 시험으로 막아요 |
| **E. 3절 제안** | 1·2단계 자리는 컴파일러가 대부분 찾아요. 단계로 나눠 넣을 수 있어요 | 화면 자리는 컴파일러가 못 찾아서 시험으로 막아요. planner 가 시각을 봐야 해요 | **권해요** |

## 5. 단계와 확인

| 단계 | 바꾸는 것 | 컴파일러가 찾는 곳 | 확인 |
|---|---|---|---|
| 1 | `Epoch` 를 `core` 로(1a). `stale` 을 `freshness` 로(1b). `Loading` 이 `read` 를 담고, timeout 표를 `Cmd` 로, 첫 읽기를 `step` 에서 예약(1c). `value` 를 `settle`·`answer`·`known` 으로, `Observed.t` 를 `private` 로(1d). `Value` 에 `reading`(`Idle`·`Reading`·`Read_failed`), `Failed of failure`(1e-1). `mark_stale` 을 3.2 의 이름 `invalidate` 로(1e-2a). 3.2 전이와 `invalidated`, `loading` 을 지우고 보내는 자리를 `reserve`·`extend`·`supersede` 로, `fetch_failed` 가 값 칸에 `Read_failed` 를 남김(1e-2b). `answer_absent`·`answer_failed`·`answer_not_ready`, `without_value`, `update_http` 답 갈래의 `absent`·`failed` 쓰기를 `settle` 로(1e-3a). `keeper_context_store` 의 `mark_*`(1e-3b). 나머지 store 와 대체 값(1e-3c) | `Observed.loading` 29곳, `Observed.value` lib 225곳·시험 215곳, `stale` 필드(패턴 107곳, `stale = _` 5곳, 이름만 쓴 `stale` 9곳, `~stale` 6곳) | 1c: GET 이 나간 `step` 뒤 칸이 그 GET 의 epoch·시각·기한을 담는지. 1d: 다섯 칸 상태 모두에서 `settle (answer d)` 가 `Value Fresh d` 인지. 1e-1: `settle`·`known` 이 `reading = Idle` 을 만드는지. `reading` 을 다른 값으로 만드는 함수가 없어서, `map` 이 `reading` 을 두는지는 1e-2b 에서 봐요. 1e-2a: 정의 두 줄 말고는 바뀐 줄이 이름뿐인지. 1e-2b: 전이 표의 `reserve`·`extend`·`supersede`·`settle (answer d)`·`invalidate`·`answer_failed`(`fetch_failed`) 행의 모든 (칸, 일) 쌍과 `map` 을 `Observed` 단위 시험으로, 3.2 아래 표의 보내는 자리를 store 시험으로. 1e-3: `answer_absent`·`answer_failed`·`answer_not_ready` 행 |
| 2 | **보류(5.1).** 3.4 의 `Read_slot`. 3.5 의 `needs_fetch`. `view_fetches.ml` 의 `Observed.Loading` 30줄과 `is_loading` 예외, `freshness` 갈래 54곳을 `needs_fetch` 로 | `needs_fetch` 160곳, `of_get` 의 136가지. `freshness` 갈래는 컴파일러가 못 찾아서, `view_fetches.ml` 에 `freshness` 패턴이 남지 않았는지 세는 시험을 둬요 | 아래 store 시험 1~5 |
| 3 | **보류(5.1).** 화면이 `shown` 을 그림. 그 뒤 `leave_old_epoch` 의 `Loading` 되돌림(`update.ml:688-702,775-780`)과 예약 함수들을 지움. 영역별로 `Untracked` 를 칸으로 | 없음 | 화면 모듈과 `Format_val` 에 `Observed.t` 생성자 패턴과 `is_loading` 이 없는지 세는 시험 |

되돌림은 3단계에서 화면이 `shown` 을 그린 뒤에 지워요. 먼저 지우면 불일치 상태에서 work 칸과 연 파일이 「서버 미보고」에서 「불러오는 중」으로 나빠져요.

2단계 store 시험이에요. 보낸 요청과 칸 상태만 봐요(헌장 337행).

1. 불일치가 두 번 잇달아 오면 위키 문서 칸과 provider 계정 칸의 읽기는 살아 있지 않고, `needs_fetch` 가 참이에요. r 을 누르면 칸마다 GET 이 하나씩 나가요.
2. 아티팩트 임베드가 있는 문서를 연 채 r 을 누르면, 색인·문서·목록 답이 도착하는 동안 `Get_artifacts` 와 `Get_wiki_page` 는 한 번씩만 나가요.
3. 값이 있는 목록 칸을 다시 읽다 decode 오류가 나면 j/k 는 `Get_artifacts` 를 보내지 않아요. SSE `Published_artifacts` 알림 뒤에는 한 번 보내요. 다시 해 볼 오류(503)면 j/k 가 보내요.
4. 읽기가 나간 뒤 알림이 오고 답이 도착하면 칸은 `Stale` 이고, 다음 계획에서 한 번 더 읽어요. 실패 답이면 다시 해 볼 실패로 남아요.
5. 기한이 지난 읽기는 살아 있지 않아요. 같은 epoch 라도 `now` 가 기한을 넘으면 `needs_fetch` 가 참이에요.
6. 대기열 읽기의 첫 호출 기한은 지났지만 다음 쪽 호출의 기한 안이면 `needs_fetch` 가 거짓이에요.
7. 대기열 읽기가 나가 있는 동안 run-next 를 보내면, 그 뒤에 도착한 옛 대기열 답은 칸을 바꾸지 않아요.

시험 1~3 은 지금 main 에서 실패해야 해요. 먼저 실패하는 것을 확인하고 넣어요.
1a #55695·1b #55702·1c #55772·1d #55803 은 병합됐어요. 1e 는 네 PR 로 나눠요. 1e-2 는 이름 바꾸기(1e-2a)와 전이(1e-2b)로 나눠서, 뜻이 바뀌는 diff 를 따로 봐요. 1e-3 은 고치는 곳에 따라 세 PR(1e-3a·1e-3b·1e-3c)로 쌓아요.
1a~1d 와 1e-1 은 planner 가 보내는 요청을 바꾸지 않아요. 층마다 따로 병합해도 돼요.
1e-2b·1e-3 은 조금 바꿔요.

- 읽는 동안 알림이 온 답은 지금처럼 `Fresh` 가 아니라 `Stale` 로 들어가서, 다음 계획에서 한 번 더 읽어요. 그 사이 실패한 답은 다시 해 볼 실패가 돼요.
- 알림 없이 예약한 최신 값은 stale 이 되지 않아요. 1e-2a 까지의 `Update.start` 는 예약한 값을 stale 로 둬서, 읽는 동안 planner 가 같은 GET 을 다시 보냈어요. 1e-2b 부터는 보내지 않아요. 알림이나 쓰기 뒤의 다시 읽기는 그 자리가 먼저 `invalidate` 해서 지금처럼 stale 로 보여요.
- 실패·없음 칸을 다시 읽는 동안 실패 문구 대신 「불러오는 중」을 그려요. 1c 의 다섯 칸, 저장소 변경, 파일 미리보기예요.
- 그 다시 읽기는 GET 이 하나 늘어요. 지금의 `needs_fetch` 는 `Loading` 을 다시 요청할 칸으로 보고, 다시 해 볼 수 없는 실패(`retryable = false`)는 보지 않아요. 그래서 읽는 동안 계획마다 같은 GET 이 들어가고, executor 가 이것을 하나로 합쳐 앞 읽기 뒤에 한 번 더 보내요.
- `fetch_failed` 는 값 칸에 실패를 `Read_failed` 로 남겨요. 값은 지금처럼 stale 이고, 지금의 `needs_fetch` 는 `freshness` 만 봐서 요청은 같아요.
- 1e-3a: `update_http` 의 404 답(그 항목이 없음, `skills` 는 401·403 도 같은 갈래) 7곳은 `settle answer_absent` 예요. 읽는 동안 알림이 왔으면 `Unreported` 가 되고 planner 가 다시 물어요.
- 1e-3a: 실패를 칸에 바로 쓰던 갈래 13곳(401·403·404, 늦은 승인의 503, board 격리 목록과 MCP 호출 결과의 모든 실패)은 `Observed.without_value` 칸에 `settle (answer_failed f)` 를 해요. 값은 지금처럼 실패로 바뀌고, 나가 있는 읽기에 온 알림은 그 실패를 다시 해 볼 실패로 만들어요. 값을 stale `Read_failed` 로 남기면 지금의 `needs_fetch` 가 계획마다 다시 물어요.
- 1e-3a: 오늘 요청이 바뀌는 곳은 대기열뿐이에요. 쪽을 나눠 읽거나 run-next 뒤 다시 읽는 동안 알림이 오고 그 읽기가 실패하면, 그 실패가 다시 해 볼 실패가 돼요. board 격리 목록과 MCP 호출 결과는 예약되지만 읽는 동안 변경 알림을 받지 않아요. board 격리 목록은 epoch 가 바뀔 때만 목록을 비워요(`leave_old_epoch`). 나머지 칸은 예약되지 않아 알림을 담지 못하고, 2단계 예약이 들어오면 알림을 봐요.
- 1e-3a: 3.5 의 `Read_failed` 행을 이 층에 당겨 넣었다가 되돌렸어요. key 칸의 실패가 다른 key 의 값에 `Read_failed { retryable = false }` 로 남아, 다른 key 로 옮겨도 읽지 않았어요(6절). 이 행은 2단계에서 key 칸과 예약 없는 읽기를 다룬 뒤 넣어요.
- 1e-3a: `tools_dashboard` 의 준비 중 답은 `settle answer_not_ready` 예요. 이 칸은 예약되지 않아 `Loading` 이 없으니 요청은 같아요.
- 1e-3b: `keeper_context_store` 에서 flag 를 세우지 않는 실패 8곳(provider input 조각, turn records, 도구 결과 첫 실패, turn flow, checkpoints, metrics, sandbox logs)을 `without_value` 칸에 `settle` 해요. 이 칸들은 예약되지 않아 요청은 같아요. flag 를 세우는 `mark_*_denied` 판정과 없음 표시는 `*_auth_denied`·`*_absent`·`absent_*_ref` 가 planner 를 막으니 바로 쓰기로 둬요. provider input 조각의 거절은 flag 를 세우지 않아 `settle` 해요. 1e-3a 가 바꾼 `preset_detail` 401·403 도 `presets_auth_denied` 를 세우는 판정이라 바로 쓰기로 되돌려요.
- 1e-3c: 예약되는 칸의 실패 다섯 곳(harness, 대화 기록, board 글, 브라우저 탭, inspector 이미지)이 `settle (answer_failed f)` 를 해요. 읽는 동안 알림(재연결, 대화 기록의 stale 표시)이 오면 실패가 다시 해 볼 실패가 되고, planner 가 다시 물어요. inspector 이미지의 실패는 원래 다시 해 볼 실패라 요청이 같아요.
- 1e-3c: 알림은 store 가 예약한 읽기에만 닿아요. board 글은 글을 열 때의 읽기만 예약해요. 같은 글의 값이 있으면 그 읽기도 예약하지 않아요. 브라우저 탭은 `t`(탭 새로고침)만 예약해요. `r` 은 예약 없이 탭 목록을 보내요. planner 와 화면 이동이 보내는 나머지 읽기는 2단계가 예약해요.
- 1e-3c: board 글의 댓글 커서는 실패 뒤 다시 읽을 때 남아요. 알림이 다시 해 볼 실패로 만든 경우도 같아요.
- 1e-3c: 값이 있는 대화 기록은 실패에도 값과 읽기를 그대로 둬요. 실패를 `settle` 하면 값이 stale 이 되고, 지금의 `needs_fetch` 가 계획마다 다시 물어요. 이 갈래는 2단계에서 `Read_failed` 행과 같이 바꿔요.
- 1e-3c: `knowledge_store` 에서 flag 를 세우지 않는 실패 7곳(artifact 상세, memory health 두 칸, workspace memory ledger·context, keeper memory facts·journal)도 `settle` 해요. 이 칸들은 예약되지 않아 요청은 같아요. `auth_denied` 가 참인 실패는 flag 를 세우니 바로 써요. keeper memory health 는 전처럼 값을 stale 로 두고, 실패를 `Read_failed` 로 더해요.
- 1e-3c: `update_http`·`keeper_context_store` 밖의 store 에 남은 `Observed.failed` 는 모두 planner 를 막는 flag(`*_auth_denied`·`*_forbidden`·`candle_fallback_404`)를 세우는 판정이에요.
- 1e-3a: 바로 쓰기로 남긴 자리가 있어요.
  - `*_absent`·`*_auth_denied` flag 를 세우는 404·401·403 갈래 16곳: 경로가 없거나 권한이 없다는 판정이에요. 알림이 와도 flag 가 planner 를 막으니 `Unreported` 는 화면만 바꿔요.
  - 끊긴 답장의 실패: 일부러 부분 읽기를 버려요(주석에 이유).
  - keeper sandbox 의 없음: 자기 `invalidated_during_read` 로 읽기를 따로 세요.
  - board 삭제·skill 편집·preset 복원과 바꾸기 뒤의 리셋: 답이 아니라 쓰기의 결과예요.

2단계 전까지 지금의 `needs_fetch` 는 `reading` 을 보지 않고 `freshness` 만 봐요. 그래서 다시 읽기를 예약해도 요청은 지금과 같아요. 실패한 다시 읽기를 계속 요청하는 2.3 은 열려 있어요(5.1). 1c 의 화면 차이는 #55772 본문에, 1e-2b 의 것은 위 목록과 그 PR 본문에 적었어요. 1d·1e-1·1e-2a 는 화면을 바꾸지 않아요.

### 5.1 2·3단계 보류 (2026-12-01)

1단계(1a~1e-3c, #55695~#55955)만 들어갔어요. 2·3단계는 보류해요.

- 고칠 고장이 드물어요.
  - 2.1(#55532)은 불일치가 두 번 잇달아 올 때만 생기고, r 로 풀려요.
  - 2.3(#55562 둘째)은 값이 있는 칸을 다시 읽다 4xx 나 decode 오류가 났을 때만 생겨요.
  - 2.2(#55562 첫째)는 r 을 누를 때마다 GET 이 한 번 더 나가요. 되풀이되는 비용은 이것뿐인데, 얼마나 자주 생기는지는 재지 않았어요.
- 남은 비용은 PR 여럿과 리뷰 왕복이에요. 같은 TUI 파일을 고치는 다른 PR 과 충돌할 위험도 있어요.
- 2.1·2.2·2.3 은 지금도 그대로예요. 1단계가 바꾼 동작은 5절 목록에 있어요.

다시 여는 조건이에요.

- 2.2 의 중복 GET 이 실제로 잦다는 측정값이 나와요.
- 또는 2.1·2.3 이 운영 중에 보고돼요.

다시 열 때 먼저 볼 것이에요. 12-01 에 코드를 읽고, Codex 검토로 한 번 더 확인했어요.

- 3.5 의 「살아 있는 읽기는 다시 묻지 않는다」는 key 를 data 에 두는 칸을 깨요. 읽기에는 key 가 없어서, A 를 읽는 동안 B 로 옮겨도 B 를 읽지 않아요. 예약하는 key 칸(`open_file` 등)은 key 를 칸 밖에 둔 뒤에 이 규칙을 따라야 해요.
- key 칸 planner 는 Fresh 값일 때만 key 를 비교해요. `Read_failed` 행을 넣기 전에 모든 `Value` 에서 key 를 비교해야 해요.
- 다른 key 의 실패를 `unreported` 칸으로 받으면 안 돼요. 값이 있던 칸이 다시 해도 안 될 `Failed` 가 되어, 세 번째 key 까지 막아요(`observed.ml:98-104`).
- key 를 data 에 두는 칸은 34개예요. 값이 없는 칸의 최종 실패에는 key 가 없어서 다른 key 를 막아요.
  - runtime trace 에서 시험으로 확인했어요(run 46599986511). alpha 의 404 뒤에 beta 로 옮겨도 beta 를 읽지 않았어요.
  - 서버는 유효하지 않은 Keeper 이름에 404를 줘요. `trace_id`를 넘기지 않은 경우에는 Keeper 메타가 없거나 메타 읽기에 실패해도 404를 줘요.
  - 고치려면 key 를 칸 밖으로 꺼내요. 새 core 타입 없이 `wiki_pages` 같은 key map 이나 `(key * 'a Observed.t)` 로 할 수 있어요.
- `view_fetches.ml` 의 `freshness` 갈래는 한꺼번에 바꾸지 않아요. `skills_fresh` 처럼 다시 읽을지가 아니라 요청의 전제를 보는 자리가 있어요.
- `view_fetches.ml` 에서 `needs_fetch` 와 별도로 `is_loading` 을 보는 네 곳을 함께 확인해요. Keeper 대기열(395행), board 복구(582행), 파일 인스펙터(740행), harness(883행)예요. 대기열·파일 인스펙터·harness 는 수동 갱신이 가드를 넘지만 board 복구는 수동 갱신에도 읽는 중이면 기다려요. 읽기 정책을 바꿀 때 이 차이를 보존할지 먼저 확인해요.
- epoch 를 떠날 때의 정리는 예약하는 모든 칸에 해야 해요. 두 칸만 더하면 다음 예약이 또 빠뜨려요(4절 A).

## 6. 열린 질문

2단계 항목은 5.1 의 보류와 같이 멈춰 있어요.

- 2단계: 다른 칸의 답에서 만든 값이나 로컬 편집을 칸에 쓰는 곳도 지금은 `settle` 이에요. sandboxes 대체 값(`Infra_store.apply_sandboxes_fallback`, roster·tool series 답마다 다시 계산), candle 대체 값(`Work_store.apply_candle_ledger_fallback`), 설정 편집(`Config_store.apply_tui_pref_op`), POST 결과 덧붙이기(`Knowledge_store` 의 artifact check·공유 결과)예요. 1e-2b 의 `settle` 은 칸의 읽기를 끝내요. 알림 뒤 이런 쓰기가 먼저 오면 쓴 값이 stale 로 들어가고, 뒤에 온 진짜 답은 읽기가 끝난 칸에 fresh 로 들어가요. 알림을 잃는 것은 지금과 같아요. 1e-3c 에서 세어 보니 이 칸들(`sandboxes`·`candle_ledger`·`preferences`·`artifact_checks`·`active_artifact_detail`)은 예약되지 않아 끝낼 읽기가 없어요. 2단계가 이 칸들을 예약할 때 읽기를 끝내지 않는 전이를 같이 둬요.
- 2단계: 값이 있는 대화 기록의 실패는 값과 `Reading` 을 그대로 둬요(1e-3c). 3.5 의 `Read_failed` 행이 들어올 때 `settle (answer_failed f)` 로 바꿔요. 실패를 바로 쓰던 다른 자리는 1e-3a·1e-3b·1e-3c 가 바꿨어요.
- 2단계: key 를 data 에 두는 칸의 실패에는 key 가 없어요. `runtime_trace`·`fusion_detail`·`fusion_board_evidence`·`keeper_waiting_inventory` 의 실패는 `failed_slot` 이 다른 key 의 값에 `Read_failed` 를 남기고, 값이 없던 칸이면 key 없는 `Failed` 가 돼요. key 로 고르는 planner 14곳은 `Failed` 를 `needs_fetch` 에 넘겨요. 그래서 다시 해도 안 될 실패 뒤에는 다른 key 도 알림이나 r 전까지 읽지 않아요. 지금 main 도 값이 없던 칸에서는 같아요. 3.5 의 `Read_failed` 행을 넣기 전에 칸이 실패한 읽기의 key 를 알아야 해요. `keeper_context_store` 의 `tool_result`·`part_content`·`turn_flow` 와 `knowledge_store` 의 `memory_health_keeper`·`keeper_memory_journal` 도 key 를 data 에 둬요. 이 칸들의 실패는 칸이 든 읽기에 `settle` 해요. 2단계를 다시 열면 5.1의 조건대로 먼저 key를 칸 밖에 둬요. 어느 key의 읽기가 실패했는지 구분한 뒤 예약을 적용하고, 그 읽기에 온 알림으로 같은 key의 실패를 다시 읽을 수 있게 해요.
- 2단계: 예약하지 않는 읽기는 알림을 담지 못해요. `invalidate` 는 `Idle` 을 그대로 두므로, 그 읽기의 최종 실패는 알림 뒤에도 최종이에요. `Read_failed` 행은 이 읽기들을 예약한 뒤에 넣어요.
- 2단계: 쓰기 뒤의 다시 읽기 가운데 1e-2a 까지도 stale 로 두지 않던 자리는 그대로예요. provider 계정·integration, tool approval mode, 늦은 승인 시도예요. `Read_slot` 과 같이 쓰기 뒤 읽기를 봐요.
- 2단계: executor 는 나가 있는 GET 과 같은 GET 을 뒤에 한 번 더 보내요(1절). 칸은 그 뒤 호출을 몰라요. `reserve` 는 살아 있는 앞 읽기를 두고, 그 답이 `settle` 로 읽기를 끝낸 뒤 뒤 호출이 나가요. 그 사이 온 알림은 값을 stale 로만 두고, 뒤 호출의 답이 fresh 로 덮어요. 뒤 호출을 칸에 적을지(앞 읽기의 답이 그 칸을 뒤 읽기로 넘김), executor 의 다시 보내기도 `step` 의 예약을 지나게 할지 `Read_slot` 과 같이 정해요.
  - 화면에서 어떻게 보이는지 #57225 의 리뷰에서 확인했어요(2026-12-04). 읽는 도중 알림이 한 번 더 오면 앞 읽기의 답이 칸을 `Stale`·`Idle` 로 둬요. 뒤 호출의 답이 올 때까지 화면은 그 칸을 「오래됐고 나간 읽기가 없다」로 읽어요.
  - 이 TUI 에서 Channel Gate 를 승인하거나 거절하면 매번 이 경우예요. SSE 의 `Approval_queue_changed` 처리(`update_sse.ml`)와 POST 응답 처리(`update_http.ml`)가 둘 다 `Work_store.invalidate_gate` 를 부르고 `Get_gate_pending` 을 보내요.
  - Pulse 주의 카드(#57225)는 그 한 번의 왕복 동안 "일부 갱신 지연"을 말해요.
- 2단계: `reserve` 는 `Read_failed` 를 `Reading` 으로 바꿔요(3.2 표, `observed.ml` 의 `reserve`). 재시도가 나가 있는 동안 칸에는 앞의 실패가 없어요.
  - 화면은 「알림 뒤 다시 읽기」와 「실패 뒤 재시도」를 가를 수 없어요. 다시 읽는 중인 값에 말을 붙이지 않는 화면은 재시도 동안 실패 표시를 잃고, 재시도가 또 실패하면 다시 그려요. #57225 의 카드가 그래요.
  - 3.6 의 `last_failure` 도 같은 동안 비어요.
  - `read` 가 앞의 실패를 싣게 할지 `Read_slot` 과 같이 정해요.
- 2단계: 위 두 항목이 정해지기 전에는 Work Inbox 배너를 「다시 읽는 중에는 그리지 않기」로 바꾸지 않아요. 지금은 Task·Goal 알림마다 배너 한 줄이 생겼다 사라지면서 행이 한 줄씩 밀려요. 배너를 다시 읽는 동안 숨기는 변경을 만들어 리뷰를 받았는데, 올리지 않았어요.
  - 다른 에이전트가 바꿔서 온 알림 하나에는 행이 안 밀려요.
  - 실패가 이어지면 재시도마다 배너가 사라졌다 나타나요. main 은 그동안 배너를 계속 그려요.
  - 이 TUI 에서 한 승인·거절 뒤에는 행이 밀리는 횟수가 main 과 같아요.

- 3단계를 E 의 `shown` 으로 갈지, C 의 레코드로 바꿀지. 2단계가 들어간 뒤 화면 자리를 다시 세고 정해요.
- 기한에 여유를 둘지. 지금 제안은 timeout 그대로예요. 늦은 답 때문에 GET 이 한 번 더 나가는 일이 잦으면 그때 재요.
- `Get_chat_queue`·`Get_chat_status`·`Get_keeper_operator_note` 는 겹침 처리 없이 매번 나가요. 이들이 칸을 예약하면 살아 있는 읽기 동안 planner 가 다시 보내지 않게 돼요. 이 GET 들이 겹침 처리를 일부러 피한 이유(`cmd_executor.ml:1160-1163`)와 맞는지 2단계에서 봐요.
- `reading = Read_failed { retryable = true }`(503·연결 끊김)는 지금처럼 다음 계획마다 다시 읽어요. 이 RFC 는 횟수 상한이나 cooldown 을 두지 않아요.
