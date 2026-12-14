---
rfc: "a-keeper-answers-its-slack-guests"
title: "Keeper 가 Slack 손님에게 답한다"
status: Draft
created: 2026-12-14
updated: 2026-12-14
author: claude
related: ["a-keeper-has-its-own-slack-app", "a-slack-app-is-one-keepers-agent", "a-persons-keeper-runs-on-the-engine"]
---

# RFC: Keeper 가 Slack 손님에게 답한다

Keeper 주인은 masc 계정이 없는 Slack 사람이나 채널을 손님으로 허락할 수 있다(#59472, #59480).
대시보드 Keeper 설정 탭에서 허락하고 취소한다(#59481).
그런데 허락만 기록될 뿐이다. 손님이 Keeper 에게 말을 걸면 지금은 「연결되지 않은 계정」 안내를 받고 끝난다.

이 RFC 는 Keeper 가 손님에게 답하는 길을 정한다.
손님의 말은 Keeper 의 턴이 되지 않는다. 손님 walk 가 따로 돈다.
손님 walk 는 Keeper 의 페르소나와 런타임만 빌린다. Keeper 의 대화, 큐, 기억, 작업 맥락은 건드리지 않는다.

- 사용자 결정(12-14)
  - 허락 단위는 사람과 채널이다.
  - 손님은 주인이 고른 도구만 쓴다. 고른 것이 없으면 대화만 한다. 위험한 도구도 고를 수 있고, 고를 때 경고를 보여 준다.
  - 기억은 기본으로 꺼져 있고 주인이 켤 수 있다.
  - 개인 Keeper 의 손님에게는 Keeper 가 주인 자신의 런타임으로 돌 때만 답한다.
  - 손님 대화는 masc 가 Slack 스레드마다 저장해 이어 간다. 턴마다 Slack 을 다시 읽지 않는다.
  - 도구·기억 설정은 권한 기록(authz)에 둔다.
  - 개인 Keeper 와 운영 Keeper 를 이 RFC 하나에서 다루고, 여러 PR 로 나눠 만든다.
  - 손님 말은 Keeper 턴이 아니라 따로 도는 손님 walk 로 답한다. 첫 RFC 초안(Keeper 턴의 대화 폴더만 바꾸기)은 독립 리뷰에서 주인 대화가 새는 길이 여럿 나와 버렸다(§2.5).
- 근거 기준: 코드는 main `1bac6fbecec` 에서 읽었다.

## 0. 요약

- Slack 게이트는 연결이 없는 계정, 또는 연결된 사람이 이 Keeper 와 대화할 수 없는 계정이면 손님 허락을 본다(`Authz_slack_guest.admits`).
- 손님 말은 손님 받은편지함(inbox)에 기록한다. Slack 에는 기록한 뒤에 받았다고 답한다. Keeper 의 채팅 작업 큐와 주의(attention) 기록에는 넣지 않는다.
- 손님 walk 는 `Keeper_turn_driver.run_named` 를 새 walk owner `Guest_walk` 와 새 입력 종류 `Slack_guest` 로 부른다.
  - 일회용 폴더를 `base_path` 로 쓴다. Keeper 의 세션, 공식 CLI 세션, 턴 로그, request start, 체크포인트를 쓰지 않는다.
  - 시스템 프롬프트는 손님 안내 프롬프트와 Keeper 페르소나(`effective_instructions`)뿐이다. 작업, 목표, 워크스페이스 기억, 위키, lane 소식, Patchbay carry 는 넣지 않는다.
  - CLI 내장 도구는 `Native_none` 이다. 내장 도구를 끌 수 없는 런타임(Codex)이면 손님 walk 를 돌리지 않는다.
- 손님 대화는 스레드마다 masc 가 저장한다. 다음 walk 는 그 대화를 `initial_messages` 로 받는다.
- 개인 Keeper 의 손님 walk 는 새 권한 요청 `Guest_walk` 로 판정한다. 개인 Keeper 턴과 같은 판정에, 런타임 주인이 Keeper 주인인지를 더한다.
- 답은 Keeper 앱(또는 공유 앱) 토큰으로 그 스레드에 한 번 보낸다. 스트리밍과 작업 카드는 없다.
- 처음 켜는 손님 walk 는 대화만 한다. 도구와 기억은 손님 설정이 들어온 뒤 운영 Keeper 부터 켠다.

## 1. 용어

| 말 | 뜻 |
|---|---|
| 손님 | 주인이 허락한 Slack 사람, 또는 허락한 채널에 글을 쓰는 사람. masc 계정이 없어도 된다. |
| 손님 walk | 손님 말 하나에 답하는 한 번짜리 walk. Keeper 의 턴이 아니다. |
| 손님 대화 | 손님 walk 들이 이어 가는 대화 기록. Slack 스레드(DM 은 DM 채널) 하나에 하나다. |
| 손님 설정 | Keeper 마다 하나. 손님이 쓸 도구 이름 목록과 기억 켜기. |

## 2. 지금 모양

### 2.1 Slack 메시지가 턴이 되기까지

- 게이트웨이 `submit_event` 는 이 순서로 간다(`lib/server/server_slack_in_process_gateway.ml:1511-1597`).
  1. 보낸 사람 게이트(`Server_slack_sender_gate.gate`, :1587).
  2. Keeper 주의 기록 `<base>/.masc/external_attention/<keeper>.jsonl` 에 append, 사건 id 로 중복 거름(`keeper_external_attention.ml:614-650`).
  3. Keeper 채팅 작업 큐에 operation `slack-msg-<ts>` 로 넣음(`gate_keeper_backend.ml:292-353`, SQLite `<base>/.masc/keepers/<keeper>/chat-operations.sqlite3`).
  4. 받은 영수증을 확인한 뒤에야 Slack 에 ack 한다(`slack_socket_client.mli:83-88`).
- 게이트의 결정 나눔(`server_slack_sender_gate.ml:46-65`):
  - `Linked_and_allowed`, `Links_not_in_force` → 받는다.
  - `Not_linked`, `Linked_not_allowed` → 돌려보낸다. 턴 길이면 보낸 사람에게만 보이는 안내를 보낸다(:30-44).
  - `Zone_uncertain` → Slack 이 다시 보내게 한다. `No_access_environment` → 판정하지 못한 채 돌려보낸다(:63).
- `Slack_sender_access.judge` 는 연결 주인을 찾고 턴 권한과 `Keeper_access.check ~scope:Private_mutate` 를 본다(`lib/slack_sender_access.ml:63-92`). 개인 Keeper 는 주인만, 운영 Keeper 는 연결된 Admin 만 통과한다(`lib/keeper_access.ml:133-149`).

### 2.2 완료 검토는 Keeper 저장소를 쓰지 않는 walk 다

- 완료 검토는 `run_named_with_masc_tools ~walk_owner:One_shot_walk ~input_source:Completion_review ~base_path:<임시 폴더> ~keeper_name:<일회용> ~required_native_posture:Native_none` 로 돈다(`lib/workspace_metric_hooks.ml:359-418`).
- `Completion_review` 입력이면 턴 로그 읽기, 이어 읽기, request start, compaction 기준점, outbox 깨우기가 없다(`keeper_turn_driver.ml:2463-2501, 2562`; `keeper_turn_driver_try_provider.ml:1381, 1402, 3439-3448, 4183`).
- 공식 CLI 세션 저장소는 `<base_path>/.masc/keepers/<keeper_name>/official-client-runtime/` 다(`lib/core/keeper_official_client_paths.ml:5-14`). 임시 폴더라 walk 가 끝나면 지워지고, 매번 새 세션(Start)이다.
- 새 세션이면 `initial_messages` 가 모든 런타임에 들어간다. Agent Core 는 메시지 기록으로, Claude Code 는 첫 프롬프트의 `history` 로, Codex 는 thread 기록으로 받는다(`claude_code_runtime.ml:37-49`; codex 1341-1358). 다만 `run_named_with_masc_tools` 는 `initial_messages` 를 넘기지 않는다(`keeper_turn_driver_wrappers.ml:12-40`).
- 내장 도구 자세를 호출하는 쪽이 정하면(`required_native_posture = Some p`) `Program_defined` 가 되어 Keeper TOML 을 읽지 않는다(`runtime_native_tools.mli:14-25`).
- Codex 는 `Native_none` 을 거절한다(`keeper_official_client_host.ml:2509-2516`).

### 2.3 페르소나

- `Keeper_unified_prompt.effective_instructions` 는 페르소나만 준다. 프로필 TOML 의 instructions, 없으면 `meta.instructions` 다(`keeper_unified_prompt.ml:1317-1325`).
- Keeper 턴의 시스템 프롬프트는 여기에 `config/prompts/keeper.md`(대부분 masc 도구 쓰는 법), 세계관, 헌법, 정체, 워크스페이스, 그룹을 더한다(`keeper_prompt.ml:61-154`).
- 작업, 목표, 워크스페이스 기억, 위키, lane 소식은 턴마다 `dynamic_context` 로 붙는다(`keeper_unified_prompt.mli:260-343`). Patchbay carry 는 `keeper_unified_turn.ml:638-666` 에서 붙는다.

### 2.4 권한 요청

- `Runtime_account_access.request` 를 가르는 `match` 는 이 모듈에 열 곳이다(`multi_account`, `judge`, `admit`, `authorize_person`, `request_is_person`, `host_access_for`, `authorize_host_for`, `authorize_person_api_multi`, `authorize_person_api`, `authorize_native_for`). 밖에는 `keeper_turn_driver.ml` 의 `account_request`·`reading_account_request` 와 `keeper_generate_image.ml:1033-1046` 이 있다.
- `Operator_call` 은 프로세스를 돌리는 사람의 권한이다. 호스트 계정만 쓰고 사람 계정은 거절한다(`runtime_account_access.mli:240-251`).
- `Keeper_turn` 은 `decided_turn` → `Authz_keeper_turn.decide` 로 시도마다 판정한다(:474-493). 결과의 `turn.runtime_owner` 는 자기 런타임이면 `owner` 와 같고, 빌린 런타임이면 다르다(`authz_keeper_turn.mli:74-80`).

### 2.5 첫 초안이 버려진 까닭

첫 초안은 손님 말을 Keeper 턴으로 돌리고 대화 폴더만 손님 것으로 바꾸려 했다. 독립 리뷰가 찾은 것:

- 공식 CLI 세션 저장소가 `keeper_name` 으로 묶여, 손님 턴이 주인의 CLI 세션을 이어받는다(`keeper_official_client_session_store.mli:250-275`).
- 턴 로그와 request start 가 Keeper 마다 하나다(`keeper_turn_driver_try_provider.ml:98-107`).
- 손님 말이 Keeper 채팅 작업 큐에 들어가면 Librarian 작업 맥락이 그것을 읽는다(`keeper_librarian_context_io.ml:48-56`). 기억을 꺼도 손님 말이 기억에 들어간다.
- 모든 직접 턴에 작업, 목표, 워크스페이스 기억, 위키, Patchbay carry 가 붙고, 주인 몫의 Wake_carry 영수증도 손님 턴이 먹는다(`keeper_turn.ml:716-760, 809-835`).
- `session_dir` 은 walk owner 보다 먼저 정해진다(`keeper_turn.ml:501` 대 `keeper_agent_run.ml:679`).

이 저장소들을 대화마다 나누는 대신, 손님 말을 Keeper 턴 밖에서 답한다.

## 3. 설계

### 3.1 게이트가 손님을 가른다

`Slack_sender_access` 의 결정에 둘을 더한다.

```ocaml
type decision =
  | Linked_and_allowed of User_id.t
  | Guest of Slack_guest_grant_id.t                 (* 새로 *)
  | Not_linked
  | Linked_not_allowed of refusal
  | Guest_refused of { linked : bool; refusal : Authz_slack_guest.refusal }   (* 새로 *)
  | Links_not_in_force
  | Zone_uncertain of Authz_zone.uncertain
  | No_access_environment
```

- 손님 판정으로 넘어가는 경우는 둘뿐이다.
  - 연결이 없다.
  - 연결된 사람이 활성이고 연결·사람 취소 보류도 없지만, 이 Keeper 와 대화할 권한이 없다.
- 연결된 사람이 꺼졌거나 지워졌거나 취소가 보류 중이면 손님 판정으로 넘어가지 않는다. 채널 허락으로 그 사람의 취소 보류를 건너뛰지 못하게 하려는 것이다.
- `Links_not_in_force`(계정 기능 꺼짐)와 시험용 운영자 접근은 지금처럼 Keeper 턴으로 받는다. 손님 판정을 보지 않는다.
- 판정에 넘기는 값:
  - 사람: 쓴 사람의 워크스페이스(`sender_team_id`)와 Slack 사용자 id.
  - 채널: 채널의 워크스페이스와 채널 id. 워크스페이스는 이벤트의 `team_id`, 없으면 받은 앱의 워크스페이스(`Keeper_gateway.team_id`)다. 이 값을 `effective_team_id` 로 한 곳에서 정한다. `App_mention` 에는 `team_id` 가 없기 때문이다(`slack_gateway_state.ml:89-97`).
  - DM 이면 채널 허락을 보지 않는다. DM 채널 id 는 사람 짝마다 생기는 값이다. DM 인지는 `direct_messages_team_id` 가 있는지로 안다. `thread_ts` 는 늘 값이 있어서 쓸 수 없다(:274).
- `Guest_refused` 면 지금 거절과 같은 안내를 보낸다. `linked` 가 참이면 「이 Keeper 와 대화할 수 없습니다」, 거짓이면 「연결되어 있지 않습니다」다. 손님 판정의 이유는 로그에만 남긴다.
- 승인 버튼(`presser_of_decision`)은 `Guest _` 와 `Guest_refused _` 를 `Not_allowed` 로 본다.
- 홈 탭과 주변 메시지 길은 손님을 받지 않는다. 주변 메시지 길을 먼저 지나는 `recover_triggered` 로도 손님 말은 되살아나지 않는다.

### 3.2 손님 받은편지함

- `Guest _` 면 게이트웨이는 Keeper 주의 기록과 채팅 작업 큐 대신 손님 받은편지함에 적는다. 적은 뒤에 Slack 에 ack 한다.
- 자리: `<base>/.masc/keepers/<keeper>/slack-guests/inbox.jsonl`. `Fs_compat.append_private_jsonl_durable_locked_result` 로 append 한다.
- 한 줄은 `received`(사건 id, grant id, 대화 키, 보낸 사람, 글, ts), `answered`(답 ts), `failed`(이유) 중 하나다. 사건 id 로 중복을 거른다.
- 서버가 켜지면 `received` 뒤에 `answered`·`failed` 가 없는 줄을 다시 돌린다.
- 답을 보낸 뒤 `answered` 를 적기 전에 서버가 죽으면 같은 답이 두 번 갈 수 있다. 답을 보내는 바로 앞에 `answering` 을 적고, 다시 켤 때 `answering` 만 남은 줄은 다시 돌리지 않고 `failed` 로 닫는다.

### 3.3 손님 walk

```ocaml
type guest_walk =
  { host : guest_host
  ; grant_id : Slack_guest_grant_id.t
  ; conversation : Guest_conversation.key
  }

and guest_host =
  | Person_host of { owner : User_id.t; keeper_id : Keeper_id.t; engine_name : string }
  | Operator_host of { keeper_name : string }

type walk_owner =
  | Fleet_keeper_turn of fleet_turn
  | Person_keeper_turn of person_turn
  | Guest_walk of guest_walk          (* 새로 *)
  | One_shot_walk
```

- `walk_owner` 의 `match` 는 `keeper_turn_driver.ml` 에 일곱 곳(275, 287, 292, 306, 1181, 2403, 2486), `keeper_agent_run.ml` 에 두 곳(691, 967) 있다. 모두 `_` 없이 쓰여 있어 새 생성자를 넣으면 컴파일러가 빠진 자리를 알려 준다.
- 입력 종류 `Keeper_request_source` 에 `Slack_guest` 를 더한다. `Completion_review` 처럼 턴 로그, 이어 읽기, request start, compaction 기준점, outbox 를 쓰지 않는다. 완료 검토의 미디어 검사는 하지 않는다.
- 부르는 모양:
  - `run_named` 를 직접 부른다. `initial_messages` 를 넘기기 위해서다.
  - `~base_path`: walk 마다 만드는 임시 폴더. walk 의 switch 가 끝나면 지운다.
  - `~keeper_name`: `slack-guest-<대화 키 sha256 앞 16자>`. 이름이 Keeper 와 겹치지 않아 Keeper 의 공식 CLI 세션과 ACP pool 을 쓰지 않는다.
  - `~runtime_id`: 호스트 Keeper 에 배정된 런타임.
  - `~required_native_posture:Native_none`.
  - `~system_prompt`: 손님 안내 프롬프트(`config/prompts/keeper.slack_guest.md`)와 `effective_instructions` 를 잇는다.
  - `~agent_core_tools:[]`, `~masc_tools` 없음. 도구는 §3.7 에서 연다.
  - `~initial_messages`: 손님 대화(§3.5)의 최근 기록.
  - `~goal`: 이번 손님 말.
- Codex 런타임이면 `Native_none` 이 거절된다. 손님 walk 는 그 거절을 `failed` 로 닫고, 손님에게 「지금은 답할 수 없습니다」를 보낸다. 이유는 주인이 보는 기록에만 남긴다.
- 실패 기록(failed-attempt mark)은 `One_shot_walk` 처럼 남기지 않는다. 429·402 증거는 다른 walk 처럼 남는다.

### 3.4 권한: 개인 Keeper 는 자기 런타임에서만

`Runtime_account_access.request` 에 하나를 더한다.

```ocaml
| Guest_walk of { owner : User_id.t; keeper_id : Keeper_id.t; runtime_id : Runtime_id.t }
```

- `Person_host` 손님 walk 가 이 요청을 낸다. `Operator_host` 는 운영 Keeper 턴과 같은 요청 `Operator_keeper_turn { keeper_name; runtime_id }` 을 낸다(`keeper_turn_driver.ml:292-301`).
- 판정은 `Keeper_turn` 과 같은 `decided_turn` 에, `turn.runtime_owner = owner` 를 더한다. 다르면 새 거절 `Runtime_lent` 다. 시도마다 다시 판정한다.
- 사람 계정은 `Keeper_turn` 처럼 쓸 수 있다. 호스트 계정은 거절한다. 내장 도구 읽기·쓰기 자세는 거절한다(`authorize_native_for`).
- 열 곳의 `match` 와 `account_request`·`reading_account_request`·`keeper_generate_image.ml` 에 손님 갈래를 더한다.
- 주인의 계정 슬롯은 하나다(`keeper_turn_account.ml:89-119`). 손님 walk 는 주인의 턴 뒤에 줄을 선다. `turn.lane_admission_wait_budget_sec` 를 넘기면 `Account_busy` 로 실패하고, 손님에게 「지금은 답할 수 없습니다」를 보낸다.

### 3.5 손님 대화

```ocaml
module Guest_conversation : sig
  type key = private
    { engine_name : string
    ; team_id : string          (* effective_team_id *)
    ; channel_id : string
    ; thread : thread }
  and thread =
    | Thread of string          (* 스레드 루트 ts *)
    | Direct_message
end
```

- 채널에서 처음 부른 메시지에는 Keeper 가 그 메시지에 스레드로 답한다(`reply_to_thread_ts = Option.value thread_ts ~default:ts`, 게이트웨이 :779). 그 ts 가 스레드 루트다.
- 자리: `<base>/.masc/keepers/<keeper>/slack-guests/conversations/<key 의 sha256 앞 16자>.jsonl`. 한 줄은 `{role, text, ts}` 다. walk 가 끝나면 손님 말과 답을 append 한다.
- 같은 대화의 walk 는 한 번에 하나만 돈다. 같은 대화의 다음 말은 앞 walk 가 끝난 뒤에 돈다.
- 다음 walk 의 `initial_messages` 는 최근 `[slack_guests] history_messages` 개다. 값은 `runtime.toml` 에 둔다.
- 같은 스레드에 주인과 손님이 함께 쓰면 주인 말은 Keeper 턴으로, 손님 말은 손님 walk 로 간다. 손님 대화는 주인 말을 모른다. §8 에서 다시 본다.
- 오래된 손님 대화는 마지막 줄에서 `[slack_guests] conversation_idle_days` 일이 지나면 지운다. 값이 없으면 지우지 않는다.
- 허락을 취소해도 손님 대화는 지우지 않는다. 채널 허락 하나로 여러 손님이 한 스레드를 쓰기 때문이다.

### 3.6 답 보내기

- walk 의 마지막 답을 그 스레드에 한 번 보낸다. 게이트웨이의 `send_reply ~app ~clock ~channel_id ~thread_ts ~text`(:909-915)를 내보내서 쓴다. Keeper 앱이면 그 앱의 봇 토큰, 공유 앱이면 공유 봇 토큰이다.
- 실패하면 답 대신 「지금은 답할 수 없습니다」를 보낸다.
- 동시에 도는 손님 walk 수는 `[slack_guests] max_concurrent_walks` 다. `Eio.Semaphore` 로 묶는다. 완료 검토의 `shared_review_slots` 와 같은 모양이다.

### 3.7 손님 설정: 도구와 기억

손님 설정은 `slack_guest` 권한 기록에 사건 하나로 더한다.

```json
{"event":"settings_set","engine_name":"sangsu","tools":["masc_board_list"],"memory":false}
```

- 지금 `slack_guest` 본문은 문자열 칸만 받는다. 이 사건을 위해 배열과 bool 칸을 읽도록 본문 해석을 넓힌다. 칸 순서는 고정이고 다른 모양은 거절한다.
- 쓰는 사람은 허락과 같다. 개인 Keeper 는 주인, 운영 Keeper 는 Admin 이다.
- Keeper 마다 마지막 사건이 설정이다. 사건이 없으면 도구 없음, 기억 꺼짐이다.
- 설정을 좁히는 사건(도구를 빼거나 기억을 끄는 것)은 줄이는 기록이다. 다른 줄이는 기록처럼 revoke intent 를 쓴다(design 8.3, `Authz_external_store.is_reduction`). 대상은 새 `Subject.Slack_guest_settings of engine_name` 이다. 넓히는 사건은 intent 를 쓰지 않는다.
- 경로: `POST /api/v1/auth/keepers/slack-guests/settings` 에 `{"keeper":"...","tools":[...],"memory":false}`. 로그인 경로 모음은 GET·POST·prefix DELETE 만 쓴다. 목록(GET)의 답에 `settings` 를 더한다.
- 기억 켜기: 손님 walk 의 시스템 프롬프트에 Keeper 기억을 읽기만 해서 붙인다(`Keeper_memory_os_recall.render_context ~keepers_dir ~keeper_id`, 읽기 전용). 손님 대화를 Keeper 기억에 쓰지는 않는다. 켜면 손님이 Keeper 기억의 내용을 답으로 볼 수 있다. 대시보드는 켤 때 이것을 알려 준다. 개인 Keeper 도 같다. 기억이 비어 있으면 붙는 것이 없다.
- 도구: 운영 Keeper 손님 walk 에만 연다. 개인 Keeper 는 Keeper 턴부터 도구를 쓰지 않으므로(`keeper_turn_driver.ml:2400-2408`) 손님도 쓰지 않는다.
  - Keeper 의 도구 묶음(`Keeper_tools_agent_core_bundle.make_tool_bundle_for_capability_surface`)에서 손님 설정의 이름과 겹치는 것만 `agent_core_tools` 로 넘긴다. 붙인 계정 도구는 `Keeper_identity_tool_allow.apply` 로 같은 이름 목록에 좁힌다.
  - 승인이 필요한 도구는 손님에게 주지 않는다. 손님 walk 에는 승인을 기다릴 주인이 없다.
  - 묶음의 handler 는 Keeper 의 도구 호출 기록에 쓴다. 손님이 부른 도구도 주인이 보는 기록에 남는다. 이 기록이 Keeper 턴의 맥락으로 다시 들어가는지는 그 PR 에서 확인하고, 들어가면 손님 walk 용 기록을 따로 둔다.
  - 위험 표시는 도구 이름 문자열로 가르지 않는다. 도구 묶음이 주는 출처 값(Add-on 은 `Tool_lane_addon`, 붙인 계정 도구는 identity `offered_tool`, Keeper 를 일하게 하는 도구는 `Keeper_tool_name`)을 닫힌 합 하나로 모아 대시보드에 보낸다. 지금은 이런 합이 없어서 그 PR 에서 만든다.

### 3.8 대시보드

- 손님 카드에 「손님 설정」 칸을 더한다. 도구 고르기는 운영 Keeper 에만 보인다. 기억 켜기는 둘 다 보인다.
- 도구 고르기는 Keeper 도구 목록을 출처 값과 함께 보여 준다. 위험 출처에는 경고를 붙인다.
- 「지금은 허락만 기록합니다」 안내는 손님 walk 가 켜진 릴리스에서 지운다.
- 주인이 손님 대화를 보는 화면은 이 RFC 에 넣지 않는다(§4).

## 4. 하지 않는 것

- 손님 말을 Keeper 턴으로 돌리는 일(§2.5).
- 개인 Keeper 손님에게 도구를 주는 일. 개인 Keeper 턴에 도구가 들어올 때 함께 본다.
- 손님 대화를 Keeper 기억에 쓰는 일.
- 턴마다 Slack 스레드 글을 읽어 넣는 일(사용자 결정).
- 스트리밍과 작업 카드.
- 손님이 Slack 승인 버튼을 누르는 일. 승인이 필요한 도구도 손님에게 주지 않는다.
- 남이 빌려준 런타임에서 손님에게 답하는 일(사용자 결정).
- Codex 런타임에서 손님에게 답하는 일. 내장 도구를 끌 수 없다.
- 홈 탭과 주변 메시지로 손님이 Keeper 를 깨우는 일.
- 주인이 대시보드에서 손님 대화를 읽는 화면.

## 5. 순서

각 PR 은 시험과 함께 들어간다. 게이트가 손님을 받기 시작하는 PR 3 전에는 손님 길이 켜지지 않는다.

1. **손님 walk 의 뼈대** — `Guest_walk` walk owner, `Slack_guest` 입력 종류, `Guest_walk` 권한 요청과 `Runtime_lent`(§3.3, §3.4). 부르는 곳은 아직 없다. 시험은 가짜 런타임으로 Keeper 저장소 파일이 그대로인지, 빌린 런타임이 거절되는지, Codex 가 거절되는지 본다.
2. **손님 대화와 walk 실행기** — `Guest_conversation`, 대화 append·읽기·지우기, 손님 안내 프롬프트, walk 실행기(§3.5, §3.3). 실행기는 받은편지함 한 줄을 받아 walk 를 돌리고 답 글을 돌려준다.
3. **게이트와 받은편지함, 답 보내기** — 게이트 결정(§3.1), 받은편지함(§3.2), `send_reply` 내보내기와 동시 실행 수(§3.6). 여기서 손님 길이 켜진다. 개인 Keeper 와 운영 Keeper 손님 모두 대화만 한다.
4. **손님 설정 기록** — `settings_set` 사건, 본문 해석 넓히기, `Slack_guest_settings` revoke intent, facade, 경로(§3.7).
5. **기억 켜기** — 손님 walk 가 설정을 읽어 Keeper 기억을 읽기 전용으로 붙인다(§3.7).
6. **운영 Keeper 손님 도구** — 도구 출처 합, 이름으로 좁힌 도구 묶음, 승인 필요 도구 빼기(§3.7).
7. **대시보드 설정 칸** — 도구 고르기, 위험 표시, 기억 켜기(§3.8).
8. **안내서** — `docs/guides/slack-keeper-app.ko.md` 에 손님 절을 더한다.

## 6. 잴 것

시험 워크스페이스에서 새 릴리스로 잰다.

- 손님 DM 한 번 → 답이 온다. 그 전후로 Keeper 의 세션 폴더, 공식 CLI 세션 폴더, 턴 로그, 채팅 작업 SQLite, 주의 기록, Librarian 작업 맥락 파일이 바이트까지 같다.
- 같은 스레드에서 손님이 세 번 → 셋째 답이 첫째 질문을 안다. 다른 스레드 → 모른다.
- 허락 취소 뒤 받은편지함에 남은 손님 말 → walk 가 시작할 때 다시 판정해 거절한다.
- 빌린 런타임으로 도는 개인 Keeper, Codex 런타임 → 손님은 「지금은 답할 수 없습니다」를 받는다.
- 서버를 손님 walk 도중 다시 켬 → 답이 한 번만 가거나, 「지금은 답할 수 없습니다」로 닫힌다. 두 번 가지 않는다.
- 운영 Keeper 에 도구 하나만 고름 → walk 기록의 도구 목록이 그 하나다.

## 7. 운영자가 할 일

- `runtime.toml` 의 `[slack_guests]` 에 `history_messages`, `max_concurrent_walks` 를 적는다. 손님 대화를 지우려면 `conversation_idle_days` 도 적는다.
- 새 저장 자리와 새 사건이라 fresh state 는 필요 없다.

## 8. 열린 질문

- **스레드의 주인 말**: 손님이 주인이 시작한 스레드에 끼어들면 손님 대화는 앞 내용을 모른다. 손님 대화의 첫 walk 에만 스레드 글을 한 번 읽어 넣는 길을 나중에 더할 수 있다. 앱에 `channels:history`·`im:history` 권한이 있어야 한다.
- **주인이 손님 대화 보기**: 받은편지함과 손님 대화 파일은 있지만 보는 화면이 없다.
- **Keeper 기록 지우기**: 주인이 Keeper 대화를 지울 때 손님 대화도 같이 지울지.
- **손님 안내 프롬프트**: 손님에게 Keeper 가 무엇을 밝히지 않아야 하는지(주인 이름, 다른 손님, 내부 작업). 첫 문안은 PR 2 에서 쓰고 리뷰에서 다듬는다.
