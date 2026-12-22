---
rfc: "a-keeper-answers-its-slack-guests"
title: "Keeper 가 Slack 손님에게 답한다"
status: Draft
created: 2026-12-14
updated: 2026-12-21
author: claude
related: ["a-keeper-has-its-own-slack-app", "a-slack-app-is-one-keepers-agent", "a-persons-keeper-runs-on-the-engine", "a-patch-cable-runs-a-named-keeper-walk"]
---

# RFC: Keeper 가 Slack 손님에게 답한다

Keeper 주인은 masc 계정이 없는 Slack 사람이나 채널을 손님으로 허락할 수 있다(#59472, #59480).
대시보드 Keeper 설정 탭에서 허락하고 취소한다(#59481).
그런데 지금은 허락만 기록된다. 손님이 Keeper 에게 말을 걸면 「연결되지 않은 계정」 안내를 받고 끝난다.

이 RFC 는 Keeper 가 손님에게 답하는 길을 정한다.
손님의 말은 Keeper 의 턴이 되지 않는다. 손님 walk 가 따로 돈다.
손님 walk 는 Keeper 의 페르소나와 런타임만 빌린다. Keeper 의 대화, 큐, 기억, 작업 맥락은 건드리지 않는다.

- 사용자 결정(12-14)
  - 허락 단위는 사람과 채널이다.
  - 손님은 정해 준 도구만 쓴다. 정한 것이 없으면 대화만 한다.
  - 기억은 기본으로 꺼져 있고 켤 수 있다.
  - 개인 Keeper 의 손님에게는 Keeper 가 주인 자신의 런타임으로 돌 때만 답한다.
  - 손님 대화는 masc 가 Slack 스레드마다 저장해 이어 간다. 턴마다 Slack 을 다시 읽지 않는다.
  - 도구와 기억은 패치가 정한다(12-15, §3.7). 개인 Keeper 의 손님은 대화만 한다(12-17).
  - 개인 Keeper 와 운영 Keeper 를 이 RFC 하나에서 다루고, 여러 PR 로 나눠 만든다.
  - 손님 말은 Keeper 턴이 아니라 따로 도는 손님 walk 로 답한다. 첫 초안(Keeper 턴의 대화 폴더만 바꾸기)은 독립 리뷰에서 주인 대화가 새는 길이 여럿 나와 버렸다(§2.5).
- 사용자 결정(12-21)
  - 손님에게 줄 말(답과 안내)은 보내기가 실패해도 사라지지 않는다. 닿은 것을 알 때까지 받은편지함에 남긴다(§3.8).
  - 전달 규칙은 Rocq 로 증명하고, 받은편지함 코드는 증명에서 뽑은 OCaml 을 쓴다(`proofs/slack_guest_delivery`).
  - 받은 손님 말에 👀 표시를 단다(§3.6). 손님 walk 는 말한 사람이 손님이라는 것을 안다(§3.3).
- 12-21 운영에서 생긴 일
  - 손님이 손님 코드로 허락받은 뒤 DM 에 말을 둘 보냈다.
  - 첫째 답은 갔다. 그런데 Keeper 가 손님을 주인 이름으로 불렀다. walk 입력에 말한 사람이 없고, 페르소나에는 주인 이름이 있었다.
  - 둘째 답은 walk 가 6분쯤 걸린 뒤 Slack 연결 시간 초과(connect timeout)로 나가지 않았다. 받은편지함은 이 RFC 대로 `failed`(send_failed)로 닫았고, 손님은 답도 안내도 받지 못했다.
  - 두 말 모두 답이 나가기 전까지 Slack 에는 아무 표시가 없었다.
  - 연결 시간 초과는 요청이 Slack 에 닿지 않은 것이 확실한 실패다. 그런데도 「닿았을 수 있다」로 보고 닫았다. 헌법 `failure_keeps_evidence`(전달 실패는 대상을 소비하지 않는다)와 어긋난다.
  - 이 RFC 의 규칙을 Rocq 로 옮겨 경우를 모두 셌다. 손님 말 하나가 끝나는 길은 36 가지다. 그중 24 가지는 손님에게 답이나 안내를 줘야 하는데, 12 가지가 아무 말 없이 끝난다. 그 12 가지 중 6 가지는 안 나간 것이 확실한 경우다. 센 모델은 이 고침의 RFC PR 본문에 붙였다.
- 근거 기준: 코드는 main `5d75a2937dc` 에서 읽었다. §3.8 과 12-21 에 고친 곳은 main `ac1f7d4052a` 에서 읽었다.

## 0. 요약

- Slack 게이트는 연결이 없는 계정, 또는 연결된 사람이 이 Keeper 와 대화할 수 없는 계정이면 손님 허락을 본다(`Authz_slack_guest.admits`).
- 손님 말은 손님 받은편지함(inbox)에 기록한다. Slack 에는 기록한 뒤에 받았다고 답한다. Keeper 의 채팅 작업 큐와 주의(attention) 기록에는 넣지 않는다.
- 손님 walk 는 `Keeper_turn_driver.run_named` 를 새 walk owner `Guest_walk` 와 새 입력 종류 `Slack_guest` 로 부른다.
  - 일회용 폴더를 `base_path` 로, 일회용 이름을 `keeper_name` 으로 쓴다. Keeper 의 세션, 공식 CLI 세션, 턴 로그, request start, 체크포인트를 쓰지 않는다.
  - 시스템 프롬프트는 손님 안내 프롬프트와 Keeper 페르소나(`effective_instructions`)뿐이다. 작업, 목표, 워크스페이스 기억, 위키, lane 소식, Patchbay carry 는 넣지 않는다.
  - CLI 내장 도구는 `Native_none` 이다. 내장 도구를 끌 수 없는 런타임(Codex)이면 손님 walk 를 돌리지 않는다.
  - 세션을 서버 HOME 에 저장하는 ACP 클라이언트(Kimi Code, Mistral Vibe)도 손님 walk 를 돌리지 않는다. 손님 말이 walk 뒤에도 그 HOME 에 남는다. 클라이언트를 띄우기 전에 런타임의 ACP driver 로 거절한다.
- 손님 대화는 손님마다, 스레드마다 masc 가 저장한다. 다음 walk 는 그 대화를 `initial_messages` 로 받는다.
- 개인 Keeper 의 손님 walk 는 새 권한 요청 `Guest_walk` 로 판정한다. 개인 Keeper 턴과 같은 판정에, 런타임 주인이 Keeper 주인인지를 더한다.
- 답은 받은 Keeper 앱의 토큰으로 그 스레드에 보낸다. 스트리밍과 작업 카드는 없다.
- 답과 안내는 손님에게 줄 말이다. 닿은 것을 알 때까지 받은편지함에 남는다(§3.8).
  - 보내지 않은 것이 확실하면 다음 maintenance pulse 에 다시 보낸다.
  - 닿았는지 모르면 그 스레드를 읽어 masc 가 단 메시지 메타데이터로 찾는다. 있으면 닿은 것이고, 없으면 다시 보낸다.
- 받은 손님 말에는 주인 메시지처럼 표시(👀·⏳·✅·❌)를 달고 받은편지함 상태에 따라 바꾼다(§3.6).
- 손님 walk 는 말한 사람이 손님이고 Keeper 주인이 아니라는 것을 입력으로 받는다(§3.3).
- 손님 walk 는 대화만 한다. 운영 Keeper 의 손님에게 도구나 기억을 주려면 패치가 검토 있는 walk 를 정한다(§3.7).

## 1. 용어

| 말 | 뜻 |
|---|---|
| 손님 | 주인이 허락한 Slack 사람, 또는 허락한 채널에 글을 쓰는 사람. masc 계정이 없어도 된다. |
| 손님 walk | 손님 말 하나에 답하는 한 번짜리 walk. Keeper 의 턴이 아니다. |
| 손님 대화 | 손님 walk 들이 이어 가는 대화 기록. 채널에서는 손님 한 명의 Slack 스레드 하나, DM 에서는 DM 채널 하나에 하나다. |

## 2. 지금 모양

### 2.1 Slack 메시지가 턴이 되기까지

- 게이트웨이 `submit_event` 는 이 순서로 간다(`lib/server/server_slack_in_process_gateway.ml:1511-1597`).
  1. 보낸 사람 게이트(`Server_slack_sender_gate.gate`, :1587).
  2. Keeper 주의 기록 `<base>/.masc/external_attention/<keeper>.jsonl` 에 사건 id 로 중복을 거르며 append 한다. 확인과 append 가 잠금 하나 안에서 일어난다(`keeper_external_attention.ml:614-650`, `update_private_file_tail_durable_locked_result`).
  3. Keeper 채팅 작업 큐에 operation `slack-msg-<ts>` 로 넣는다(`gate_keeper_backend.ml:292-353`, SQLite `<base>/.masc/keepers/<keeper>/chat-operations.sqlite3`).
  4. 받은 영수증을 확인한 뒤에야 Slack 에 ack 한다(`slack_socket_client.mli:83-88`).
- 게이트의 결정 나눔(`server_slack_sender_gate.ml:46-65`):
  - `Linked_and_allowed`, `Links_not_in_force` → 받는다.
  - `Not_linked`, `Linked_not_allowed` → 돌려보낸다. 턴 길이면 보낸 사람에게만 보이는 안내를 보낸다(:30-44).
  - `Zone_uncertain` → Slack 이 다시 보내게 한다. `No_access_environment` → 판정하지 못한 채 돌려보낸다(:63).
- `Slack_sender_access.judge` 는 연결 주인을 찾고 턴 권한과 `Keeper_access.check ~scope:Private_mutate` 를 본다(`lib/slack_sender_access.ml:63-92`). 개인 Keeper 는 주인만, 운영 Keeper 는 연결된 Admin 만 통과한다(`lib/keeper_access.ml:133-149`).
- `Slack_sender_access.decide` 를 부르는 곳은 둘이다. 게이트와, 턴 시작에 말한 사람을 다시 찾는 `person_of_slack_route`(`keeper_agent_run.ml:489`)다.
- Keeper 가 언급 없이 이어지는 스레드 답글(`Thread_reply`, `slack_gateway_state.ml:292-294`)을 받는 것은 Keeper 가 그 스레드에 들어가 있을 때뿐이다(게이트웨이 :1905-1928). 들어간 스레드는 주의 기록에서 나온다(`server_slack_joined_threads.mli`).

### 2.2 완료 검토는 Keeper 저장소를 쓰지 않는 walk 다

- 완료 검토는 `run_named_with_masc_tools ~walk_owner:One_shot_walk ~input_source:Completion_review ~base_path:<임시 폴더> ~keeper_name:<일회용> ~required_native_posture:Native_none` 로 돈다(`lib/workspace_metric_hooks.ml:359-418`).
- `Completion_review` 입력이면 턴 로그 읽기, 이어 읽기, request start, compaction 기준점, outbox 깨우기가 없다(`keeper_turn_driver.ml:2459-2501, 2562-2568`; `keeper_turn_driver_try_provider.ml:1381, 1402, 3439-3448, 4183`).
- 공식 CLI 세션 저장소는 `<base_path>/.masc/keepers/<keeper_name>/official-client-runtime/` 다(`lib/core/keeper_official_client_paths.ml:5-14`). 임시 폴더라 walk 가 끝나면 지워지고, 매번 새 세션(Start)이다.
- 사람의 런타임과 사람 계정 폴더는 게시된 base path 로 찾는다. 임시 `base_path` 로 바뀌지 않는다(`runtime.ml:1822-1835, 1871-1886`; `runtime_account_access.ml:625-671`).
- 설정 폴더는 `base_path` 를 따르지 않을 수 있다. 환경의 설정 폴더가 있으면 그것을 쓴다(`config_dir_resolver.ml:408-414`). 그 아래에서는 일회용 이름이 Keeper 와 겹치지 않는 것으로 격리된다.
- 새 세션이면 `initial_messages` 가 모든 런타임에 들어간다. Agent Core 는 메시지 기록으로, Claude Code 는 첫 프롬프트의 `history` 로, Codex 는 thread 기록으로 받는다(`keeper_claude_code_runtime.ml:37-49`; codex 1341-1358). `run_named_with_masc_tools` 는 `initial_messages` 를 넘기지 않는다(`keeper_turn_driver_wrappers.ml:12-40`).
- 내장 도구 자세를 호출하는 쪽이 정하면(`required_native_posture = Some p`) `Program_defined` 가 되어 Keeper TOML 을 읽지 않는다(`runtime_native_tools.mli:14-25`). Codex 는 `Native_none` 을 거절한다(`keeper_official_client_host.ml:2509-2516`).

### 2.3 페르소나와 기억

- `Keeper_unified_prompt.effective_instructions` 는 페르소나만 준다. 프로필 TOML 의 instructions, 없으면 `meta.instructions` 다(`keeper_unified_prompt.ml:1317-1325`). 개인 Keeper 와 운영 Keeper 가 같다.
- Keeper 턴의 시스템 프롬프트는 여기에 `config/prompts/keeper.md`(대부분 masc 도구 쓰는 법), 세계관, 헌법, 정체, 워크스페이스, 그룹을 더한다(`keeper_prompt.ml:61-154`).
- 작업, 목표, 워크스페이스 기억, 위키, lane 소식은 턴마다 `dynamic_context` 로 붙는다(`keeper_unified_prompt.mli:260-343`). Patchbay carry 는 `keeper_unified_turn.ml:638-666` 에서 붙는다.
- Keeper 기억(Librarian 기억 처리)은 운영 Keeper 에만 있다(`keeper_working_context_pass.ml:129-142`).

### 2.4 권한 요청

- `Runtime_account_access.request` 를 가르는 `match` 는 이 모듈에 열 곳이다(`multi_account`, `judge`, `admit`, `authorize_person`, `request_is_person`, `host_access_for`, `authorize_host_for`, `authorize_person_api_multi`, `authorize_person_api`, `authorize_native_for`). 밖에는 `keeper_turn_driver.ml` 의 `account_request`·`reading_account_request`(:292-310)와 `keeper_generate_image.ml:1034-1045` 가 있다.
- 운영 Keeper 턴은 `Operator_keeper_turn { keeper_name; runtime_id }`, 개인 Keeper 턴은 `Keeper_turn { owner; keeper_id; channel; stored_scope; pat; runtime_id }` 를 낸다. `One_shot_walk` 는 `Operator_call` 이다(호스트 계정만, `runtime_account_access.mli:240-251`).
- `Keeper_turn` 은 `decided_turn` → `Authz_keeper_turn.decide` 로 시도마다 판정한다(:474-493). Slack 에서 온 개인 Keeper 턴은 `Channel.Direct` 와 토큰 없는 scope 를 낸다(`keeper_agent_run.ml:542-553`). 결과의 `turn.runtime_owner` 는 자기 런타임이면 `owner` 와 같고, 빌린 런타임이면 다르다(`authz_keeper_turn.mli:74-80`).
- 계정마다 호출 자리는 하나다(`keeper_turn_account.ml:89-119`). 기다리는 순서는 먼저 온 순서다.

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
  - `Not_linked`: 연결이 없다. 지워진 사람은 연결도 같이 잊히므로(`authz_state.ml` `principal_event` 의 `Deleted`) 여기에 든다. 그 사람은 이제 masc 계정이 없는 Slack 사람이다.
  - `Linked_not_allowed (Keeper_refuses _)`: 연결된 사람이 활성이고 턴 권한도 있지만, 이 Keeper 와 대화할 수 없다.
- 그 밖의 거절은 손님 판정으로 넘어가지 않는다.
  - `Link_revocation_pending`, `Principal_inactive`, `Principal_revocation_pending`: 채널 허락으로 꺼진 사람이나 보류 중인 취소를 건너뛰지 못하게 한다.
  - `Lacks_turn_permission`: Admin 이 그 사람의 권한에서 턴을 뺐다. Keeper 주인의 채널 허락이 Admin 의 좁히기를 넘어서지 않게 한다.
- `Links_not_in_force`(계정 기능 꺼짐)와 시험용 운영자 접근은 지금처럼 Keeper 턴으로 받는다. 손님 판정을 보지 않는다.
- 판정에 넘기는 값:
  - 사람 허락: 쓴 사람의 워크스페이스(`sender_team_id`)와 Slack 사용자 id.
  - 채널 허락: 게이트웨이의 `effective_team_id`(:459)와 채널 id.
  - 워크스페이스 값이 없으면(`None`) 맞는 허락이 없으므로 `Guest_refused { refusal = Not_a_guest }` 다.
  - DM 이면 채널 허락을 보지 않는다. DM 채널 id 는 사람 짝마다 생기는 값이다. DM 인지는 이벤트의 `conversation` 이 `Some Direct_message` 나 `Some App_home_messages`(앱 홈의 메시지 탭)인지로 안다.
- `Guest_refused` 면 지금 거절과 같은 안내를 보낸다. `linked` 가 참이면 「이 Keeper 와 대화할 수 없습니다」, 거짓이면 「연결되어 있지 않습니다」다. 손님 판정의 이유는 로그에만 남긴다.
- `person_of_slack_route`(`keeper_agent_run.ml:489`)는 `Guest _` 와 `Guest_refused _` 를 받으면 턴을 거절한다. 큐에서 기다리던 주인 말이 손님 walk 로 바뀌지는 않는다.
- 승인 버튼(`presser_of_decision`)은 `Guest _` 와 `Guest_refused _` 를 `Not_allowed` 로 본다.
- 홈 탭과 주변 메시지 길은 손님을 받지 않는다.
- 손님은 현재 허락으로 한 번 Keeper를 부른 스레드에서 멘션 없이 답글을 보낼 수 있다.
  - 다른 손님이나 새로 초대받은 손님은 같은 스레드에서도 직접 Keeper를 불러야 한다.
  - Keeper 가 들어가지 않은 스레드의 `Thread_reply` 는 먼저 쓴 사람을 판정한다. 안내를 보내지 않고 아무것도 남기지 않는 판정이다.
  - 판정이 `Guest _` 이고 받은편지함(§3.2)에 같은 `grant_id`로 해당 스레드의 `received`가 있을 때만 손님 받은편지함에 적는다. 받은편지함은 이때만 읽는다. 읽지 못하면 그 손님의 말만 Slack 이 다시 보낸다.
  - 그 밖의 사람(주인, 연결 안 된 사람, 손님 판정에서 거절된 사람, 손님이 부르지 않은 스레드의 손님)의 답글은 지금처럼 주변 메시지 길로 간다. 주인 답글이 손님 스레드에서 Keeper 턴이 되거나, 지나가는 사람이 답글마다 연결 안내를 받는 일이 없다.
  - 첫 답이 나가기 전, 계정이 바빠 기다리는 중, 첫 말이 실패한 뒤에 온 손님의 후속 말도 같은 길로 간다. 손님 대화 파일을 근거로 삼으면 그 사이의 후속 말이 주변 메시지 길로 가서 안내 없이 버려진다.

### 3.2 손님 받은편지함

- `Guest _` 면 게이트웨이는 Keeper 주의 기록과 채팅 작업 큐 대신 손님 받은편지함에 적는다. 적은 뒤에 Slack 에 ack 한다.
- ack 한 뒤 게이트웨이는 실행기를 깨운다.
  - 실행기가 돌지 않으면(시작하다 실패했거나 멈췄으면) 그래도 적고 ack 한다. 손님에게는 그 줄을 처음 적을 때 한 번 「지금은 답할 수 없습니다」를 보낸다. 줄은 다음에 실행기가 켜질 때 가져간다.
  - 거절해서 Slack 이 다시 보내게 두지 않는다. Slack 은 몇 번만 다시 보내고, 시작하다 실패한 실행기는 서버를 다시 켤 때까지 돌지 않는다.
- 손님이 읽는 글은 모두 손님 안내 모듈(`server_slack_guest_notice`)에서 나온다. 게이트의 거절 안내도 게이트 판정에서만 받아 쓴다.
- 자리: `<base>/.masc/keepers/<keeper>/slack-guests/inbox.jsonl`.
- 한 손님 말의 기록은 사건 id 로 묶인 줄들이다.
  - `received`: 사건 id, 받은 앱(그 대화의 Keeper 앱), 대화 키, 보낸 사람, 글, ts.
  - `claimed`: 사건 id, 서버 실행 id. 실행기 하나가 이 말을 가져갔다.
    - 실행 id 는 서버가 켜질 때마다 새로 만든다. 시작 시각과 무작위 값으로 만든 UUIDv7 이다.
    - `claimed` 줄에 이미 있는 실행 id 로 켜면 거절한다. 같은 id 를 다시 쓰면 지난 실행의 줄이 이번 실행이 하던 일로 보여 그 대화가 멈춘다.
  - `released`: 사건 id, 이유. 가져갔던 말을 돌려놓았다(계정이 바쁨, 판정 불능).
  - `acting`: 사건 id. 도구가 처음으로 효과를 내기 직전이다. 손님 walk 와 패치 walk 는 효과를 내는 도구를 받지 않아 지금은 적히지 않는다.
  - `answering`: 사건 id, 보낼 답. 답을 처음 보내기 직전이다.
  - `answered`: 사건 id, 닿은 답의 ts.
  - `failed`: 사건 id, 이유, 손님에게 줄 안내. 안내는 없을 수 있다. 안내가 있으면 그 말은 안내가 닿을 때까지 끝나지 않는다.
  - `sending`: 사건 id, 서버 실행 id. 그 실행이 손님에게 줄 말을 보내기 직전이다. 안내를 처음 보낼 때와, 답이나 안내를 다시 보낼 때마다 적는다.
  - `noticed`: 사건 id. 안내가 닿았다.
  - `unsent`: 사건 id, Slack 오류. 보낸 것이 Slack 에 닿지 않은 것이 확실하다.
  - `unsure`: 사건 id. 보낸 것이 Slack 에 닿았는지 모른다.
  - `refused`: 사건 id, Slack 오류 코드, 손님에게 줄 안내. Slack 이 그 말을 받지 않았고, 같은 말은 다시 보내도 받지 않는다. 답이 거절되면 안내 「지금은 답할 수 없습니다」를 적는다. 안내가 거절되면 안내 없이 끝난다.
- 쓰는 곳과 읽는 곳:
  - 쓰기는 모두 durable append 다.
  - 서버 안에서 받은편지함 하나에 표 하나만 있다. 게이트웨이와 실행기가 받은편지함을 따로 열어도 같은 표를 받는다. 그래서 쉬던 실행기도 게이트웨이가 방금 적은 `received` 를 바로 본다.
  - 표는 받은편지함을 처음 열 때 파일 전체를 한 번 읽어 만든다. 사건 id 마다 상태, 대화 키마다 기다리는 말의 줄, `claimed` 줄에 나온 실행 id, 손님이 부른 스레드 집합이다. 그 뒤 모든 줄은 파일에 append 한 다음 표에 반영한다. `server_slack_joined_threads` 가 주의 기록으로 들어간 스레드를 다루는 것과 같은 모양이다.
  - 게이트웨이의 `received` 는 표 전체에서 사건 id 중복을 본다. 가져가기, 순서, 다시 켤 때 고르기, 스레드 판정도 표를 본다. 파일 꼬리만 읽는 일은 없다.
  - append 는 표가 아는 파일 끝 바이트를 같이 넘긴다. 파일 끝이 다르면 표가 모르는 줄이 있다는 뜻이라 아무것도 쓰지 않는다. 같은 잠금 안에서 파일 전체를 다시 읽고 한 번 더 정한다.
  - 다른 이유로 append 가 실패하면 다음 쓰기 전에 파일 전체를 다시 읽는다. 실패한 `claimed` 줄이 그래도 파일에 남았으면 그 말을 잡은 실행기가 없다. 그래서 `released`(exit_without_state)를 적는다.
  - 줄은 적기 전에 한 번 다시 읽어 본다. 다시 읽히지 않는 줄은 쓰지 않는다. 그런 줄이 파일에 들어가면 다음 읽기가 그 줄에서 멈춘다.
  - 받은편지함은 계속 자란다. 다 끝난 말(`answered`·`noticed`·안내 없는 `failed`·안내 없는 `refused`)을 접는 일은 §8 에 남긴다.
- 가져가기: 실행기는 표의 잠금 안에서 `claimed` 를 적는다. 가져갈 수 있는 말은 둘 다 맞아야 한다.
  - 그 사건 id 에 `acting` 줄이 하나도 없다. 도구 효과를 낸 적이 있는 말은 다시 돌리지 않는다.
  - 상태가 `received` 이거나, 지난 서버 실행의 `claimed` 이거나, 다시 가져갈 수 있는 `released` 다.
- `released` 는 그 Keeper 의 다음 손님 말이 들어오거나(더 새 `received` 줄) 서버가 다시 켜질 때(다른 실행 id) 다시 가져간다. 돌려놓은 실행이 곧바로 다시 가져가면 가져가기와 돌려놓기만 되풀이하기 때문이다.
- `claimed` 를 적은 실행기는 가져간 증표(claim)를 받는다.
  - 증표는 사건 id, 실행 id, 그 `claimed` 줄의 순번이다.
  - 그 뒤의 쓰기(`acting`·`answering`·`answered`·`failed`·`released`)는 모두 증표를 내고 적는다. 그 말을 지금 잡고 있는 증표가 아니면 아무것도 쓰지 않는다.
  - `sending` 도 증표를 만든다. 그 실행 id 와 그 `sending` 줄의 순번이다. 보낸 결과 줄(`answered`·`noticed`·`unsent`·`unsure`·`refused`)은 그 증표를 내고 적는다.
  - 줄에는 증표를 따로 적지 않는다. 표가 `claimed` 줄의 순번으로 같은 증표를 다시 만든다.
- 같은 대화의 말은 받은 순서대로 하나씩 가져간다. 앞 말이 끝나기 전에는 다음 말을 가져가지 않는다. 손님에게 줄 말이 아직 닿지 않은 말은 끝나지 않은 말이다. 그래서 둘째 답이 첫째 답을 앞지르지 않는다.
- 한 말의 처리 순서:
  1. `claimed` 를 적는다.
  2. `Authz_slack_guest.admits` 로 다시 판정한다. `received` 의 grant id 를 믿지 않는다.
     - 거절이면 `failed` 를 적고, 손님에게 게이트의 거절 안내를 보낸다.
     - 판정 불능(`Authz_zone` 이 불확실)이면 `released` 를 적는다. 잠깐의 판정 불능으로 ack 한 말을 닫지 않는다.
  3. walk 를 돌린다.
  4. 답을 보내기 직전에 2번 판정을 한 번 더 한다.
     - 거절이면 답을 보내지 않고 `failed` 를 적는다. 손님에게 게이트의 거절 안내를 보낸다.
     - 판정 불능이면 `acting` 이 없을 때만 `released` 를 적는다. `acting` 이 있으면 `failed` 를 적고 「지금은 답할 수 없습니다」를 보낸다.
  5. `answering` 을 적는다.
  6. 답을 보낸다. 닿지 않았으면 결과 줄을 적고 여기서 멈춘다(§3.8). 닿았으면 6단계에서는 줄을 적지 않는다.
  7. 닿았으면 손님 대화에 손님 말과 답을 append 한다. 그 손님 말의 ts 가 이미 있으면 다시 적지 않는다.
  8. `answered` 를 적는다.
- 실패:
  - 안내는 모두 `failed` 줄에 적고 나서 보낸다. 보내는 길은 답과 같다(§3.8).
  - walk 가 답을 내기 전에 실패하면 「지금은 답할 수 없습니다」를 안내로 적은 `failed` 를 적는다.
  - 크기 거절(세션 기록이 없는 입력이라 줄이지 않는다, §3.3)이면 `failed` 를 적고 손님에게 「이 스레드는 대화가 길어 더 이어 답할 수 없습니다. 새 스레드에서 다시 불러 주세요」를 보낸다. 같은 기록으로 다시 돌려도 같은 거절이 나기 때문이다.
    - DM 이면 「대화가 길어 더 이어 답할 수 없습니다」만 보낸다. DM 은 채널 하나가 대화 하나라, 새 스레드를 열어도 같은 대화로 이어진다.
  - 답 보내기가 실패하면 닫지 않는다. 안 나간 것이 확실하면 `unsent`, 닿았는지 모르면 `unsure` 를 적는다. 둘 다 §3.8 이 다시 보내거나 찾는다. Slack 이 같은 말을 다시 받지 않는다고 답했을 때만 `refused` 로 그 답을 닫는다.
  - 계정 자리가 차 있으면(`Account_busy`, §3.4) `acting` 이 없을 때 `released` 를 적는다. 그 Keeper 의 다음 손님 말이 들어오거나 서버가 켜질 때 다시 가져간다. 시간이 지났다는 이유로 손님 말을 버리지 않는다.
- 실행기가 어떤 길로 빠지든(예외, 취소, 7·8단계 쓰기 실패) 그 말의 상태 줄을 남기고 나간다. 그렇지 않으면 그 대화는 재시작까지 멈춘다.
  - `answering` 전에 취소되거나 줄 없이 빠지면: `acting` 이 없으면 `released`, 있으면 `failed`. 둘 중 무엇을 적을지는 받은편지함이 잠금 안에서 표를 보고 고른다(`close_before_answer`). 실행기는 까닭만 넘긴다.
    - 취소된 실행기가 낸 예외도 취소로 다룬다. Eio 는 취소 대신 fiber 가 낸 예외를 남기므로, 서버가 멈출 때 walk 가 다른 예외를 낼 수 있다. 그 말을 `failed`(executor_raised)로 닫으면 다시 돌지 못한다.
    - 취소된 실행기는 손님에게 아무것도 보내지 않는다.
  - `answering` 전에 예외가 나면: `failed`(executor_raised)를 적고 「지금은 답할 수 없습니다」를 보낸다. `released` 로 두면 늘 예외를 내는 말이 그 Keeper 의 새 손님 말마다 먼저 다시 돌아 또 예외를 낸다.
  - `answering` 이나 `sending` 뒤: `unsure`. 답이 이미 나갔을 수 있다. 취소된 실행기도 이 줄은 적는다.
  - `answering` 쓰기가 실패를 알렸는데 줄은 파일에 들어갔으면, `close_before_answer` 가 아무것도 쓰지 않고 `answering` 중이라고 알린다. 실행기는 보내기 전이었으니 답이 나가지 않은 것이 확실하다. 그래서 `unsent` 를 적는다. 답은 §3.8 이 다시 보낸다.
  - `sending` 쓰기가 실패를 알렸는데 줄은 파일에 들어갔으면 같은 까닭으로 `unsent` 를 적는다.
  - 한 말이 예외를 내도 실행기는 다음 말을 계속 가져간다. 같은 대화의 다음 말은 앞 말이 닫힌 뒤에야 가져갈 수 있어서, 실행기가 여기서 멈추면 그 말은 다음 깨우기까지 기다린다.
- 서버가 켜지면 지난 실행의 `claimed`·`sending` 증표는 모두 끊긴 것이다. 무엇을 할지는 줄 하나가 아니라 표의 상태가 정한다. 상태는 말마다 하나라 규칙이 겹치지 않는다.
  - 상태가 `received`·`released`·`claimed` 인 말은 다시 가져간다. 묶음 A 의 walk 는 답 말고 효과가 없어서 다시 돌려도 된다.
  - 상태가 `acting` 인 말(마지막 줄이 `acting`)은 다시 돌리지 않는다. 「지금은 답할 수 없습니다」를 안내로 적은 `failed` 를 적는다.
  - 상태가 보내는 중인 말(마지막 줄이 `answering`·`sending`)은 `unsure` 를 적는다. 지난 실행이 보내는 도중에 끝났으니 닿았는지 모른다. §3.8 이 스레드를 읽어 정한다. 닫지 않으니 답이 사라지지 않고, 읽어서 정하니 두 번 가지 않는다. 앞에 `acting` 줄이 있어도 같다.
  - 줄 말이 남은 말(마지막 줄이 `unsent`·`unsure`, 또는 안내가 있는 `failed`·`refused`)은 그대로 둔다. §3.8 이 보낸다.
  - 이 줄들은 한 번의 append 로 모두 적거나 하나도 적지 않는다. 받은편지함의 `on_start` 가 증명에서 뽑은 함수 `on_restart` 에게 상태마다 할 일을 묻는다.

### 3.3 손님 walk

```ocaml
type guest_host =
  | Person_host of { owner : User_id.t; keeper_id : Keeper_id.t; engine_name : string }
  | Operator_host of { keeper_name : string }

type walk_owner =
  | Fleet_keeper_turn of fleet_turn
  | Person_keeper_turn of person_turn
  | Guest_walk of guest_host          (* 새로 *)
  | One_shot_walk
```

- driver 는 손님 walk 의 주인만 알면 된다. grant id 와 대화 키는 walk 를 부르는 실행기(§3.2)가 들고 있다.
- `walk_owner` 의 `match` 는 `keeper_turn_driver.ml` 에 일곱 곳(275, 287, 292, 306, 1181, 2403, 2486), `keeper_agent_run.ml` 에 두 곳(689-691, 966-967) 있다. 모두 `_` 없이 쓰여 있어 새 생성자를 넣으면 컴파일러가 빠진 자리를 알려 준다.
- `account_request` 와 `reading_account_request` 는 둘 다 `guest_host` 로 요청을 낸다. driver 에 넘긴 `~keeper_name` 은 일회용 이름이라, 그것으로 요청을 내면 `No_operator_keeper` 로 거절된다.
- 입력 종류 `Keeper_request_source` 를 「세션 기록이 있는 입력」과 「세션 기록이 없는 일회용 입력」 둘로 나누고, 일회용 안에 완료 검토와 Slack 손님을 둔다.

  ```ocaml
  type t =
    | Keeper_history of { trace_id : string }
    | Sessionless of sessionless
  and sessionless =
    | Completion_review
    | Slack_guest
  ```

  - 턴 로그, 이어 읽기, request start, compaction 기준점, outbox 를 쓰지 않는 갈래는 `Sessionless _` 하나로 본다. `try_provider` 의 같은 모양 variant 도 같이 바꾼다. 다음 일회용 입력을 더할 때 고칠 곳이 `sessionless` 하나로 준다. 이름을 `One_shot` 으로 하지 않는 것은 walk owner `One_shot_walk` 와 헷갈리기 때문이다(`One_shot_walk` 아래에서 `Keeper_history` 입력도 돈다).
  - 완료 검토의 미디어 검사는 `Sessionless Completion_review` 에만 남는다.
  - 세션 기록이 없는 입력은 줄이기 재시도가 없다. 한도를 넘으면 크기 거절로 끝난다. 그래서 넣는 양은 부르는 쪽이 묶는다(§3.5).
  - 입력 종류가 walk 를 격리하지는 않는다. 격리는 임시 `base_path` 와 일회용 이름이 한다. 그래서 `Sessionless Slack_guest` 를 만드는 곳은 손님 walk 실행기 하나다.
- 부르는 모양:
  - `run_named` 를 직접 부른다. `initial_messages` 를 넘기기 위해서다.
  - `~base_path`: walk 마다 만드는 임시 폴더. walk 의 switch 가 끝나면 지운다.
  - `~keeper_name`: `slack-guest-<walk base 경로 sha256 앞 16자>`. Keeper 이름과 겹치지 않아 Keeper 의 공식 CLI 세션과 ACP pool 자리를 쓰지 않는다. walk 가 끝나면 ACP pool 에서 이 이름을 내보낸다(`evict_keeper`). walk 마다 base 를 새로 만드니 같이 도는 두 walk 는 이름도 다르다. 그래서 한 walk 를 정리할 때 다른 walk 의 host 를 닫지 않는다.
  - `~runtime_id`: 호스트 Keeper 에 배정된 런타임.
  - `~required_native_posture:Native_none`.
  - `~system_prompt`: `effective_instructions` 를 `<persona>` 로 감싸 앞에 두고, 손님 안내 프롬프트(`config/prompts/keeper.slack_guest.md`)를 맨 뒤에 둔다. 둘이 어긋나면 안내를 따른다고 안내에 적는다.
  - `~agent_core_tools:[]`. 손님 walk 는 도구를 받지 않는다(§3.7).
  - `~initial_messages`: 손님 대화(§3.5)의 최근 기록.
  - `~goal`: 이번 손님 말과 말한 사람.
- 말한 사람:
  - 손님 walk 의 입력은 이번 말을 쓴 사람이 손님이고 Keeper 주인이 아니라고 적는다. 페르소나에는 주인 이름이 있을 수 있다. 말한 사람이 없으면 모델이 손님을 주인 이름으로 부른다(12-21).
  - 손님의 Slack 표시 이름은 받은 앱의 사용자 이름 캐시(`Slack_user_directory`, `users.info`)로 읽는다. 읽지 못하면 이름 없이 손님이라고만 적는다. 이름은 손님이 정한 글이라 손님 말처럼 escape 한다.
  - 지난 말(`earlier_messages`)의 손님도 같은 손님이다. 손님 대화는 손님마다 따로다(§3.5).
  - 손님 안내 프롬프트에 「`<guest_message>` 를 쓴 사람은 손님이다. 페르소나의 주인으로 부르지 않는다」를 적는다.
  - 패치 walk(§3.7)도 같은 말한 사람을 받는다.
- 설정 폴더의 작업 폴더도 walk 가 끝나면 지운다.
  - 공식 CLI 의 작업 폴더와 Muse Code 의 HOME 은 `<설정 폴더>/official-clients/<base 경로 sha256>/<폴더>/<이름 sha256>` 에 생긴다(`keeper_native_cwd.ml:84-88, 141-176`). 손님 walk 는 base 가 walk 마다 새로라, 지우지 않으면 walk 마다 폴더가 하나씩 쌓인다.
  - walk 의 switch 가 끝날 때, 호스트를 내보내고 자식 프로세스가 끝난 뒤 `<설정 폴더>/official-clients/<임시 base sha256>/` 를 통째로 지운다. base 가 walk 마다 달라 그 안은 모두 그 walk 의 것이라 일회용 이름은 필요 없다.
  - 이 폴더를 먼저 지우고 임시 base 를 나중에 지운다. 폴더 이름이 임시 base 의 실제 경로에서 나오기 때문이다.
  - ACP 호스트가 TMPDIR 에 만든 폴더는 그 호스트의 자식 프로세스를 거둔 뒤 지운다. 작업 폴더, Antigravity 의 `--gemini-dir`, Grok Build·Muse Code 의 HOME 이다.
  - `evict_keeper` 는 일회용 이름으로 띄운 호스트가 모두 어떻게 끝났는지 돌려준다. 턴이 오류로 먼저 닫은 호스트도 들어간다.
  - 끝나지 않은 호스트가 있거나 호스트 폴더가 남으면, 설정 폴더와 임시 base 를 지우지 않는다. 남은 base 는 서버가 켜질 때 지운다.
  - Muse Code 는 시작할 때마다 운영자 로그인 링크를 HOME 에 새로 놓는다(:33-38). 그래서 새 HOME 이어도 로그인은 이어진다.
  - 지울 때 링크를 따라가지 않는다. 링크는 링크 자체만 지우고, 링크가 가리키는 폴더 안으로 들어가지 않는다. 운영자 로그인이 지워지지 않는다. `<설정 폴더>/official-clients/` 밖의 경로는 지우지 않고 거절한다.
- 임시 base 는 `<base>/.masc/keepers/<keeper>/slack-guests/walks/<walk id>/` 에 만든다. 자리를 하나로 정해 두어야 남은 것을 찾을 수 있다.
  - 서버가 walk 도중 죽으면 임시 base 와 설정 폴더의 작업 폴더가 남는다.
  - 서버가 켜질 때 받은편지함을 다시 보기 전에 `walks/` 아래 남은 임시 base 를 모두 지운다. 지우기 전에 그 경로로 설정 폴더의 작업 폴더를 같이 지운다. 이때 그 walk 는 끝나 있으므로 지워도 되는 것이다.
- Claude Code 는 도구가 비어 있어도 `--mcp-config '{"mcpServers":{}}' --strict-mcp-config` 를 받는다.
  - 지금은 도구가 `[]` 이면 MCP 설정을 넘기지 않아 `--strict-mcp-config` 도 붙지 않는다(`runtime_claude_code.ml:3256-3262, 3356-3358`).
  - 그러면 계정에 등록된 MCP 서버나 커넥터가 walk 에 실릴 수 있다. 호출은 `dontAsk` 로 거절되더라도, 도구 이름과 서버 안내문이 모델 맥락에 들어가 손님이 물어 알아낼 수 있다.
  - Keeper 턴은 masc 도구가 늘 있어서 드러나지 않던 자리다. 시험은 손님 walk 의 argv 에 두 인자가 있는지 본다.
- Codex 런타임이면 `Native_none` 이 거절된다. 손님 walk 는 그 거절을 `failed` 로 닫고, 손님에게 「지금은 답할 수 없습니다」를 보낸다. 이유는 주인이 보는 기록에만 남긴다.
- 실패 기록(failed-attempt mark)은 `One_shot_walk` 처럼 남기지 않는다. 429·402 증거는 다른 walk 처럼 남는다. 그 계정이 정말 한도에 걸린 것이므로 주인의 턴에도 맞는 증거다.

### 3.4 권한: 개인 Keeper 는 자기 런타임에서만

`Runtime_account_access.request` 에 하나를 더한다.

```ocaml
| Guest_walk of { owner : User_id.t; keeper_id : Keeper_id.t; runtime_id : Runtime_id.t }
```

- `Person_host` 손님 walk 가 이 요청을 낸다. `Operator_host` 는 운영 Keeper 턴과 같은 `Operator_keeper_turn { keeper_name = <호스트 Keeper>; runtime_id }` 를 낸다.
- 판정은 `decided_turn` 에 Slack 개인 Keeper 턴과 같은 값을 넘긴다. channel 은 `Channel.Direct`, scope 는 토큰 없는 scope, pat 은 없음이다(`keeper_agent_run.ml:542-553`). 그 결과에 `turn.runtime_owner = owner` 를 더한다. 다르면 새 거절 `Runtime_lent` 다. 시도마다 다시 판정한다.
- 사람 계정은 `Keeper_turn` 처럼 쓸 수 있다. 호스트 계정은 거절한다(`host_access_for`, `authorize_host_for`). 내장 도구 읽기·쓰기 자세는 거절한다(`authorize_native_for`).
- 열 곳의 `match` 와 `account_request`·`reading_account_request`·`keeper_generate_image.ml` 에 손님 갈래를 더한다.
- 계정 자리: 손님 walk 는 주인의 턴과 같은 자리를 먼저 온 순서로 기다린다. 손님 walk 가 많으면 주인의 턴도 그만큼 기다린다. 이것을 받아들이고, 한 번에 도는 손님 walk 수(§3.6)로 묶는다. `turn.lane_admission_wait_budget_sec` 를 넘기면 `Account_busy` 이고, 받은편지함 줄은 §3.2 대로 남는다.

### 3.5 손님 대화

```ocaml
module Guest_conversation : sig
  type key = private
    { engine_name : string
    ; team_id : string
    ; channel_id : string
    ; thread : thread
    ; sender : sender           (* 말한 손님 *)
    ; grant_id : Slack_guest_grant_id.t option }
  and thread =
    | Thread of string          (* 스레드 루트 ts *)
    | Direct_message
  and sender =
    { team : Slack_team_id.t    (* 손님의 워크스페이스. Slack Connect 에서는 채널의 것과 다르다 *)
    ; user : Slack_user_id.t }
end
```

- 손님 대화는 손님마다 따로다. 같은 스레드에 손님 둘이 말하면 대화가 둘이고, 각 walk 는 자기 손님이 주고받은 말만 읽는다. 다른 손님의 말이 walk 맥락에 들어가면 그 손님이 남의 대화를 되물어 볼 수 있기 때문이다.
- 답은 지금처럼 그 스레드에 보낸다. 손님마다 나뉘는 것은 모델이 읽는 맥락이다.

- 채널에서 처음 부른 메시지에는 Keeper 가 그 메시지에 스레드로 답한다(`reply_to_thread_ts = Option.value thread_ts ~default:ts`, 게이트웨이 :779). 그 ts 가 스레드 루트다.
- DM 은 DM 채널 하나를 대화 하나로 본다. DM 은 손님과 Keeper 둘만의 대화라, 메시지마다 새 대화를 만들면 앞 말을 잊는다. 앱 홈의 메시지 탭도 앱과 둘만의 대화라 DM 과 같다.
- 자리: `<base>/.masc/keepers/<keeper>/slack-guests/conversations/<key 의 sha256 앞 16자>.jsonl`. 한 줄은 주고받은 말 하나 `{"guest":{text, ts}, "keeper":{text, ts}}` 다. 손님 말과 답을 한 줄에 적어, 쓰다가 서버가 죽어도 질문만 남지 않는다. 끊긴 줄은 다음 append 가 통째로 잘라 낸다.
- 읽다가 해석할 수 없는 줄을 만나면 거기서 멈추고, 그보다 새 줄만 쓴다. 멈춘 자리는 결과에 함께 돌려준다. 그 줄 하나 때문에 대화가 영영 멈추지 않는다. DM 은 대화가 하나뿐이라 더 중요하다.
- 같은 대화의 walk 는 한 번에 하나만 돈다. 같은 대화의 다음 말은 앞 walk 가 끝난 뒤에 돈다. 같은 스레드라도 손님이 다르면 대화가 달라 함께 돌 수 있다.
- 다음 walk 의 `initial_messages` 는 최근 `[slack_guests] history_exchanges` 번 주고받은 말 안에서, 바이트 합이 `[slack_guests] history_bytes` 를 넘지 않는 만큼이다. 값은 `runtime.toml` 에 둔다.
  - 세션 기록이 없는 입력은 한도를 넘으면 줄이지 않고 크기 거절로 끝난다(§3.3). 개수만 묶으면 긴 줄 몇 개가 그 손님 대화의 다음 말을 모두 실패시킨다.
  - `history_bytes` 는 전역 값 하나인데 런타임마다 창이 다르다. 개인 Keeper 는 주인 런타임으로 돈다. 그래서 값보다 창이 작은 런타임에서는 크기 거절이 날 수 있다. 그때 손님에게 가는 안내와 남는 줄은 §3.2 의 「실패」를 따른다.
- 같은 스레드에 주인과 손님이 함께 쓰면 주인 말은 Keeper 턴으로, 손님 말은 손님 walk 로 간다. 손님 대화는 주인 말을 모른다. §8 에서 다시 본다.
- 손님 대화는 시간이 지났다고 지우지 않는다. 지우는 일은 §8 에 남긴다.
- 허락을 취소해도 기존 파일은 보존한다. 새 허락에는 별도 대화 파일을 사용한다. 손님의 DM과 채널 스레드 모두 현재 허락의 기록만 읽는다.

### 3.6 답 보내기

- walk 의 마지막 답을 그 스레드에 보낸다. 게이트웨이의 `send_reply ~app ~clock ~channel_id ~thread_ts ~text`(:909-915)를 내보내서 쓴다. `app` 은 받은편지함 `received` 줄에 적힌 받은 앱이다.
- 보낸 결과, 다시 보내기, 닿았는지 찾기는 §3.8 이다. `chat.postMessage` 로 보내는 답과 안내에는 메시지 메타데이터를 단다.
- 한 번에 도는 손님 walk 수는 `[slack_guests] max_concurrent_walks` 다. `Eio.Semaphore` 로 묶는다. 완료 검토의 `shared_review_slots` 와 같은 모양이다.
- 안내(거절, 「지금은 답할 수 없습니다」, 크기 거절)는 그 손님에게만 하는 말이다.
  - 채널 스레드에서는 게이트처럼 그 사람에게만 보이게(ephemeral) 보낸다. 거절 안내에는 연결 페이지 주소가 들어 있다.
  - 게이트웨이의 `send_ephemeral` 을 내보내서 쓴다. 토큰은 `send_reply` 처럼 받은 앱의 것만 쓴다.
  - 스레드를 연 말이면 채널에, 아니면 그 스레드에 보낸다. Slack 은 답글이 있는 스레드에서만 ephemeral 을 보여 주기 때문이다.
  - DM 은 손님과 Keeper 둘만의 대화라 답처럼 보낸다.
- 받음 표시: 받은 손님 말에 주인 메시지와 같은 반응을 단다(`Server_slack_turn_reactions`).
  - 표시는 받은편지함 상태의 투영이다. 줄을 적을 때마다 그 말의 표시를 새 상태로 바꾼다. 표시가 실패해도 상태는 바뀌지 않는다. 다시 달지 않고 기록에 남긴다.

    | 받은편지함 상태 | 표시 |
    |---|---|
    | `received`·`released` | 👀 받음 |
    | `claimed`·`acting`·보내는 중·`unsent`·`unsure`·안내를 줄 차례 | ⏳ 하는 중 |
    | `answered` | ✅ 답함 |
    | `noticed`·안내 없는 `failed`·안내 없는 `refused` | ❌ 답하지 못함 |

  - 이 표도 증명에서 뽑은 함수가 정한다(§3.8).
  - 12-21 에는 답이 나가기 전까지 몇 분 동안 손님에게 아무 표시가 없었다. 손님은 Keeper 가 말을 받았는지 알 수 없었다.

### 3.7 도구와 기억은 패치가 정한다

운영 Keeper 의 손님에게 도구나 기억을 주는 일은 RFC `a-patch-cable-runs-a-named-keeper-walk` §3.9 가 정한다.

- 패치가 `keeper:<k>.out.guest_message` 를 walk 에 이으면, 그 Keeper 의 손님 말에는 §3.3 의 손님 walk 대신 그 walk 가 답한다. 그 walk 의 답은 검토를 통과해야 나간다.
- 패치가 없으면 §3.3 의 손님 walk 가 도구와 기억 없이 답한다.
- 패치 폴더나 파일을 열지 못하면 답하지 않고 「지금은 답할 수 없습니다」를 보낸다.
- 받은편지함(§3.2), 손님 대화(§3.5), 답 보내기(§3.6)와 보내기 직전의 허락 판정은 어느 walk 가 답하든 같다.
- 개인 Keeper 의 손님은 늘 §3.3 의 손님 walk 가 답한다. 패치를 읽지 않는다.
- 패치 walk 는 실패한 까닭을 닫힌 코드로만 돌려준다. 그래서 대화가 길어 거절되거나, 계정이 바쁘거나, walk 안에서 권한을 판정하지 못한 말은 모두 `failed` 로 닫고 「지금은 답할 수 없습니다」를 보낸다. 손님 walk 처럼 새 스레드를 권하거나 나중에 다시 돌리지 않는다.

### 3.8 손님에게 줄 말 보내기

답과 안내는 손님에게 줄 말이다. 줄 말이 생기면 Slack 에 닿거나 Slack 이 거절할 때까지 받은편지함에 남는다.
보내기가 실패했다는 이유로 줄 말을 닫지 않는다.

- 줄 말이 생기는 줄: `answering`(답), 안내가 있는 `failed`·`refused`(안내).
- 한 번 보내기:
  1. 보내기 전에 줄을 적는다. 답을 처음 보낼 때는 `answering`, 그 밖에는 `sending` 이다.
  2. Slack 에 보낸다.
  3. 결과 줄을 적는다.

  | Slack 결과 | 줄 | 다음 |
  |---|---|---|
  | 닿았다(Slack 이 ts 를 줬다) | 답은 손님 대화에 적은 뒤 `answered`, 안내는 `noticed` | 끝난다 |
  | 안 나간 것이 확실하다 | `unsent` | 다음 pulse 에 다시 보낸다 |
  | 닿았는지 모른다 | `unsure` | 다음 pulse 에 스레드를 읽어 찾는다 |
  | Slack 이 같은 말은 다시 받지 않는다 | `refused` | 답이면 「지금은 답할 수 없습니다」를 보낸다. 안내면 끝난다 |

- 안내가 생기면 실행기는 곧바로 한 번 보낸다. 다시 보내기와 찾기는 pulse 에 한다.
- 보낸 결과 줄은 보내기 전 줄이 만든 증표로 적는다. 첫 답은 walk 의 `claimed` 증표, 그 밖은 `sending` 증표다. 읽어서 찾은 `answered`·`noticed` 는 증표 없이 pulse 가 적고, 위의 「pulse 가 본 상태 그대로」 규칙을 따른다.
- Slack 결과는 Slack 클라이언트(`Slack_rest_client`)가 닫힌 타입으로 돌려준다. 오류 글을 읽어 가르지 않는다.
  - 지금은 연결 실패가 `Network of string` 으로 뭉개진다. 그래서 실행기가 연결 시간 초과와 응답 시간 초과를 가르지 못했다(12-21). HTTP pool 의 타입(`Masc_http_client.failure`)을 그대로 넘긴다.
  - 안 나간 것이 확실하다:
    - 연결을 맺지 못했다(`Connect_failed`: 이름 풀기, TCP, 연결 시간 초과, TLS). 이 단계에서는 HTTP 요청을 쓰지 않는다. 이 사실은 지금 `pool.ml` 주석에만 있어서 8번 PR 이 `pool.mli` 계약으로 옮긴다.
    - pool 이 앞선 연결 실패로 그 주소를 막고 있어 소켓을 열지 않았다(`Connect_held_back`).
    - 요청을 보내기 전에 거절됐다(`Invalid_request`, pool 없음).
    - 앱 토큰을 읽지 못해 보내지 않았다(`send_reply` 의 `Reply_app_unreachable`).
    - Slack 이 HTTP 429 로 답했다.
    - Slack 이 `ok=false` 로 답했고 그 코드가 메시지 내용 탓이 아니다. Slack 은 `fatal_error`·`internal_error` 밖의 `ok=false` 를 아무것도 적용하지 않은 답으로 정한다. 한도(`ratelimited`·`rate_limited`), Slack 사정(`service_unavailable`), 앱 자격(`invalid_auth`·`token_revoked`·`account_inactive`), 권한(`missing_scope`), 채널(`not_in_channel`·`channel_not_found`·`is_archived`)이 여기에 든다. 운영자가 토큰·권한·채널을 고치면 같은 말이 받아진다. 그동안 그 대화가 멈추는 것은 맞는 결과다. 앱이 말을 못 하는 동안 안내도 갈 수 없다.
    - 모르는 코드도 여기에 넣는다. 닫으면 손님에게 줄 말을 버린다(`failure_keeps_evidence`). 남기면 pulse 마다 한 번 다시 보내고 까닭을 기록에 남긴다.
  - 닿았는지 모른다: 요청 시간 초과(`Timed_out`, 연결 중에 나도 같다), 연결을 맺은 뒤의 실패(`Exchange_failed`), 응답을 받은 뒤의 실패(`Body_limit_exceeded`·`Idle_timed_out`), 429 밖의 HTTP 오류, `fatal_error`·`internal_error`, 해석할 수 없는 응답.
  - 같은 말은 다시 받지 않는다: Slack 이 메시지 내용을 받지 않는다고 답한 코드다. `msg_too_long`·`no_text`·`invalid_blocks` 같은 것이고, 목록은 Slack 클라이언트 한 곳에 둔다. Slack 문서의 `chat.postMessage` 오류 표에서 고른다.
    - 코드는 `refused` 줄에 남는다.
  - 주인 턴의 Slack 답(`keeper_chat_slack.ml` 의 `effect_disposition`)도 같은 판정 함수를 쓴다. 판정이 두 곳에서 따로 자라지 않게 한다.
- pulse:
  - 줄 말이 남은 받은편지함은 `[maintenance] pulse_interval_sec` 뒤에 실행기가 다시 깨운다. 지수 backoff 가 아니라 고정 간격이다. Board 주의 후보를 다시 깨우는 간격과 같다.
  - 서버가 켜질 때도 한 번 본다.
  - 한 받은편지함의 pulse 는 한 번에 하나만 돈다. 겹친 pulse 가 낡은 읽기 결과로 다시 보내지 않게 한다.
  - pulse 는 줄 말을 다 본 뒤 drain 을 돌린다. pulse 가 대화의 앞 말을 끝내면 뒤에서 기다리던 말을 그 자리에서 가져간다.
  - pulse 한 번에 한 말은 많아야 한 번 보내고, 읽기는 많아야 한 번 한다. 읽어서 없으면 같은 pulse 에서 보낸다. 연결이 오래 끊겨도 pulse 마다 한 번이다.
  - 줄 말이 아닌 말이 pulse 의 결과 줄을 받지 않는다. pulse 가 적는 `sending`·`answered`·`noticed` 는 그 말이 pulse 가 본 줄 말 상태 그대로일 때만 받는다. 전이 표는 보내는 중인 말에 `sending` 을 받지 않는다.
  - `unsure` 가 된 말은 그 뒤 처음 오는 pulse 를 건너뛰고 둘째 pulse 에서 읽는다. pulse 는 고정 간격이라, 첫 pulse 는 `unsure` 를 적고 바로 올 수도 있다. 둘째 pulse 는 `unsure` 를 적은 지 적어도 한 간격 뒤다. 서버가 켜진 뒤 처음 보는 `unsure` 도 같다. 이 표시는 실행 안의 기억이라 줄에 적지 않는다.
  - Slack 의 Retry-After 는 Slack 클라이언트가 한 번 기다린다(`resend_after_rate_limit`). 그래도 429 면 `unsent` 이고 다음 pulse 에 보낸다.
  - 시간이 지났다는 이유로 줄 말을 버리지 않는다(`no_wall_clock_death`).
- `unsure` 인 말 찾기:
  - `chat.postMessage` 로 보내는 줄 말마다 메시지 메타데이터를 단다. `event_type` 은 `masc_slack_guest_word`, `event_payload` 는 받은편지함 사건 id 와 말의 종류(`answer`·`notice`)다.
  - 찾을 때는 그 말을 보낸 스레드를 `conversations.replies` 에 `include_all_metadata=true` 로 끝까지 읽는다.
  - 받은 Keeper 앱이 쓴 메시지 중 메타데이터의 사건 id 와 종류가 같은 것이 있으면 닿은 것이다. 그 ts 로 `answered`·`noticed` 를 적는다. 답이면 손님 대화에도 적는다(§3.2 7번).
  - 없으면 `sending` 을 적고 다시 보낸다.
  - 읽기 결과도 닫힌 타입이다.
    - 지금 읽지 못했다(연결 실패, 시간 초과, 429, Slack 사정, 해석 불가): 아무 줄도 적지 않고 다음 pulse 에 다시 읽는다. 까닭은 주인이 보는 기록에 남긴다.
    - Slack 이 이 스레드 읽기를 거절했다(`missing_scope`·`not_in_channel`·`channel_not_found`·`thread_not_found` 처럼 다음 pulse 에도 같을 거절): `sending` 을 적고 다시 보낸다. 찾을 길이 없는 말은 ephemeral 안내처럼 다룬다. 두 번 보일 수는 있어도 대화가 영영 멈추지는 않는다.
  - 곧바로 읽지 않고 pulse 에 읽는다. 시간 초과 직후에는 Slack 이 그 요청을 아직 처리하고 있을 수 있다. 그때 「없음」을 보고 다시 보내면 두 번 간다. 위의 건너뛰기로 적어도 한 pulse 간격(기본 60초)을 기다린다. 그보다 늦게 처리된 요청은 그래도 두 번 갈 수 있다. 증명은 이것을 가정으로 둔다.
  - 채널 스레드의 안내는 ephemeral 이다. `chat.postEphemeral` 은 메타데이터를 받지 않고 Slack 이 저장하지 않는다. 그래서 읽어서 찾을 수 없다. 닿았는지 모르는 ephemeral 안내는 다음 pulse 에 다시 보낸다. 두 번 보일 수는 있어도 사라지지는 않는다. 그 손님에게만 보이고 다시 열면 사라지는 글이라 이쪽을 고른다.
- 메타데이터 확인: Slack 의 메타데이터 문서는 bot 토큰(`xoxb`)으로 붙이는 예를 든다. 그런데 `chat.postMessage` 오류 표의 `metadata_must_be_sent_from_app` 는 「app-level token」으로만 붙일 수 있다고 적는다.
  - 이 묶음에서 메타데이터를 처음 다는 PR 은 실제 Keeper 앱으로 잰다. bot 토큰 게시에 메타데이터가 붙는지, `conversations.replies` 가 그것을 돌려주는지 PR 본문에 적는다.
  - 붙지 않으면 이 절을 먼저 고친다. 메타데이터를 단 게시가 거절되면 답이 `refused` 로 끝나기 때문이다.
- 증명: `proofs/slack_guest_delivery`
  - Rocq 함수로 쓰고 OCaml 로 뽑아(`lib/keeper/keeper_slack_guest_delivery_laws.{ml,mli}`) 받은편지함과 실행기가 부르는 것:
    - 받은편지함 상태와 줄의 전이 표 전부(`step`). 상태가 들고 다니는 증표와 글은 타입 인자라, 표는 `step` 이 돌려준 상태를 그대로 저장한다. 가져갈 수 있는지(`claimable`), 끝났는지, 누가 잡고 있는지도 여기서 정한다.
    - 서버가 켜질 때 상태마다 할 일(`on_restart`).
    - Slack 결과에서 적을 줄(`after_send`).
    - pulse 에 줄 말마다 할 일(`due`: 보내기·읽기·건너뛰기)과 읽은 결과에서 할 일(`after_read`).
    - 받음 표시(§3.6, `mark_of`).
  - 증명하는 것:
    - 끝난 말은 어떤 줄도 받지 않는다.
    - 줄 말이 있는 말은 닿았다는 줄(`answered`·`noticed`)이나 Slack 의 거절(`refused`)로만 끝난다. 아무 말 없이 끝나는 길이 없다.
    - 답이 거절되면 안내를 줄 차례가 된다. 안내가 거절되면 끝난다. 안내 다음에 또 안내가 생기지 않는다.
    - `unsent` 인 말은 닿았다는 줄로 바로 가지 않는다. 다시 보내야 닿는다.
    - 실행기가 Slack 결과·서버 시작·읽은 결과에서 고른 줄은 모두 전이 표가 받는다.
    - 읽을 수 있는 스레드에서 읽기가 사실대로이고 Slack 이 읽기를 거절하지 않으면, 말은 많아야 한 번 닿는다.
    - 어느 채널에서든 끝난 말은 닿았거나(답·안내), Slack 이 안내를 거절한 것이다.
    - 연결과 읽기가 되는 pulse 에서 줄 말이 닿는다. `unsure` 는 건너뛴 pulse 다음의 pulse 다.
    - 12-21 의 일(연결 시간 초과)이면 답이 다음 pulse 에 닿는다.
  - 증명 밖의 가정:
    - Slack 이 ts 를 준 게시는 닿은 것이다.
    - 읽은 뒤에 닿는 게시는 없다(위 pulse 간격).
    - `Connect_failed`·`Connect_held_back` 는 요청 바이트를 보내지 않았다. 8번 PR 이 `pool.mli` 계약으로 적는다.
    - 실행 안의 건너뛰기 표시와 pulse 하나씩 돌기는 OCaml 이 지킨다.

## 4. 하지 않는 것

- 손님 말을 Keeper 턴으로 돌리는 일(§2.5).
- 개인 Keeper 손님에게 도구나 기억을 주는 일. 개인 Keeper 턴에 들어올 때 함께 본다.
- 손님 대화를 Keeper 기억에 쓰는 일.
- 턴마다 Slack 스레드 글을 읽어 넣는 일(사용자 결정).
- 스트리밍과 작업 카드.
- 손님이 Slack 승인 버튼을 누르는 일.
- 남이 빌려준 런타임에서 손님에게 답하는 일(사용자 결정).
- Codex 런타임에서 손님에게 답하는 일. 내장 도구를 끌 수 없다.
- Kimi Code, Mistral Vibe 런타임에서 손님에게 답하는 일. 세션이 서버 HOME 에 남는다.
- 홈 탭과 주변 메시지로 손님이 Keeper 를 깨우는 일.
- 시간이 지났다고 손님 말이나 손님 대화를 지우는 일.
- 주인이 대시보드에서 손님 대화를 읽는 화면.
- 보내기가 실패한 자리에서 곧바로 다시 보내는 일. 다시 보내기와 찾기는 pulse 에만 한다(§3.8).
- 횟수나 시간으로 손님에게 줄 말을 포기하는 일.

## 5. 순서

각 PR 은 시험과 함께 들어간다. 묶음 A 는 native stack 하나로 올려, 반쯤 만든 길이 main 에 혼자 남지 않게 한다.

**묶음 A — 대화만 하는 손님**

1. **손님 walk 의 뼈대**: `Guest_walk` walk owner, `Sessionless` 입력 종류 묶기와 `Slack_guest`, 도구 없는 Claude Code 의 strict MCP 인자(개인 Keeper 턴에도 있는 문제라 단독 PR 로 먼저 낸다), 설정 폴더의 작업 폴더 지우기, `Guest_walk` 권한 요청과 `Runtime_lent`(§3.3, §3.4). 시험은 가짜 런타임으로 Keeper 저장소 파일이 그대로인지, 빌린 런타임과 Codex 가 거절되는지 본다.
2. **손님 대화와 walk 하나**: `Guest_conversation`, 대화 append·읽기, `[slack_guests]` 설정, 손님 안내 프롬프트, 임시 base 자리와 남은 것 지우기, walk 하나를 돌리고 치우기(§3.3, §3.5).
3. **받은편지함과 게이트**: 받은편지함 줄과 표, 다시 켜기(§3.2), 게이트 결정과 `person_of_slack_route`(§3.1), 받은편지함 쓰기, 손님 스레드 답글, `send_reply` 내보내기(§3.6).
4. **받은편지함 실행기**: 가져가기부터 `answered` 까지와 출구 줄(§3.2), 동시 실행 수와 `send_ephemeral` 내보내기(§3.6), 서버가 켜질 때 남은 walk 지우기와 다시 켜기. 여기서 손님 길이 켜진다. 모든 손님이 대화만 한다.

**그다음**

5. **운영 Keeper 손님의 도구와 기억**: 패치 walk RFC §6 의 3층(§3.7).
6. **안내서**: `docs/guides/slack-keeper-app.ko.md` 7번 「Slack 손님 받기」.

**묶음 B — 손님에게 줄 말이 사라지지 않게(12-21)**

native stack 하나로 올린다. 각 PR 은 시험과 함께 들어간다.

7. **이 RFC 고침**: §3.2, §3.3, §3.6, §3.8.
8. **Slack 보내기 결과 타입**: `Network of Masc_http_client.failure`, 보낸 결과 판정 함수, 주인 턴의 `effect_disposition` 이 같은 함수를 쓰기.
9. **증명**: `proofs/slack_guest_delivery` 와 뽑은 OCaml 라이브러리.
10. **받은편지함 줄과 실행기**: 새 줄과 표(전이 표는 뽑은 함수), `on_start`, 실행기가 Slack 결과대로 줄을 적기, 안내를 `failed` 줄에 적고 곧바로 보내기. hard cut 이다(§7).
11. **메타데이터와 찾기**: `chat.postMessage` 의 메타데이터, `conversations.replies` 의 `include_all_metadata` 와 메타데이터 해석, 실제 Keeper 앱으로 잰 결과.
12. **pulse 로 다시 보내기와 찾기**: 줄 말이 남은 받은편지함을 pulse 에 깨우기, `unsent` 다시 보내기, `unsure` 찾기, 닿은 답을 손님 대화에 한 번만 적기.
13. **받음 표시**(§3.6).
14. **말한 사람**(§3.3): walk 입력, 손님 안내 프롬프트, 패치 walk.

## 6. 잴 것

시험 워크스페이스에서 새 릴리스로 잰다.

- 손님 DM 한 번 → 답이 온다. 그 전후로 이것들이 바이트까지 같다.
  - Keeper 의 세션 폴더, 공식 CLI 세션 폴더, 턴 로그, 채팅 작업 SQLite, 주의 기록, Librarian 작업 맥락 파일, 도구 호출 기록.
  - 설정 폴더의 `keepers/` 아래. 새 이름이 생기지 않는다.
- 채널에서 손님이 Keeper 를 한 번 부르고, 같은 스레드에 언급 없이 두 번 더 씀 → 셋 다 답이 오고, 셋째 답이 첫째 질문을 안다. 다른 스레드 → 모른다.
- 허락 취소 뒤 받은편지함에 남은 손님 말 → walk 가 시작할 때 다시 판정해 거절한다.
- 빌린 런타임으로 도는 개인 Keeper, Codex 런타임, Kimi Code·Mistral Vibe 런타임 → 손님은 「지금은 답할 수 없습니다」를 받는다.
- 서버를 손님 walk 도중 다시 켬 → 답이 한 번 간다.
- 답을 보내는 도중에 서버를 다시 켬 → `unsure` 를 적고, 다음 pulse 에 스레드를 읽어 `answered` 를 적는다. 답은 한 번 보인다.
- Slack 으로 가는 연결을 막은 채 손님 말 → `unsent`. 연결을 되살리면 다음 pulse 에 답이 한 번 온다(12-21 의 일).
- 메타데이터가 붙은 답을 `conversations.replies` 로 읽으면 그 사건 id 가 나온다.
- 받은 손님 말에 몇 초 안에 👀 가 붙고, walk 가 돌면 ⏳, 답이 닿으면 ✅ 로 바뀐다.
- 주인 이름이 든 페르소나의 Keeper 가 손님을 주인 이름으로 부르지 않는다.
- 손님 말 셋을 빠르게 이어 보냄 → 받은 순서대로 하나씩 답한다. 한 말에 답이 두 번 가지 않는다.
- 첫 답이 나가기 전에 같은 스레드에 언급 없이 한 번 더 씀 → 그 말도 받은편지함에 들어가 답을 받는다.
- Claude Code 손님 walk 의 argv 에 `--strict-mcp-config` 가 있다. 계정에 등록된 MCP 서버의 도구 이름이 walk 의 요청에 없다.
- 손님 walk 열 번 뒤 설정 폴더의 `official-clients/` 아래 폴더 수가 그 전과 같다.

## 7. 운영자가 할 일

- `runtime.toml` 의 `[slack_guests]` 에 `history_exchanges`, `history_bytes`, `max_concurrent_walks` 를 적는다.
- 묶음 A 는 새 저장 자리와 새 사건이라 fresh state 는 필요 없다.
- 묶음 B 의 받은편지함 줄은 hard cut 이다. 옛 이유(`send_failed`, `exit_after_answering`, `restart_while_answering`)와 안내 칸이 없는 `failed` 줄은 읽지 않는다.
  - 새 릴리스를 켜기 전에 서버를 멈추고 `<base>/.masc/keepers/*/slack-guests/inbox.jsonl` 을 다른 이름으로 옮겨 둔다. 옮기지 않으면 그 Keeper 의 받은편지함이 열리지 않고 손님 말에 답하지 못한다.
  - 옮기기 전에 끝나지 않은 손님 말이 있는지 본다. 옮긴 파일의 말은 다시 돌지 않는다.
  - 손님이 부른 스레드 목록도 비워진다. 옛 스레드에서는 손님이 Keeper 를 다시 불러야 한다.
  - 손님 대화 파일(`conversations/`)은 그대로 둔다.

## 8. 열린 질문

- **스레드의 주인 말**: 손님이 주인이 시작한 스레드에 끼어들면 손님 대화는 앞 내용을 모른다. 손님 대화의 첫 walk 에만 스레드 글을 한 번 읽어 넣는 길을 나중에 더할 수 있다. 앱에 `channels:history`·`im:history` 권한이 있어야 한다.
- **손님 대화 지우기**: 주인이 대시보드에서 지우는 일, Keeper 기록을 지울 때 함께 지우는 일. 둘 다 사건으로 지운다.
- **계정이 바쁠 때 깨우기**: 지금은 다음 손님 말이나 서버 시작이 `Account_busy` 로 남은 줄을 다시 돌린다. 계정 자리가 빌 때 깨우는 길이 있으면 손님이 덜 기다린다. §3.8 의 pulse 로 돌려놓은 말도 다시 가져갈 수 있다. 그러려면 같은 실행이 같은 말을 곧바로 다시 가져가며 되풀이하지 않게 할 표시가 필요하다.
- **받은편지함 밖의 안내**: 게이트웨이가 받은편지함에 적지 않는 말은 아직 보내고 잊는다. 너무 긴 손님 말은 적지 않고 손님에게 알리지도 않는다. 실행기가 돌지 않을 때의 안내도 한 번 보내고 끝난다.
- **Slack Connect 채널**: 채널 허락의 워크스페이스 값이 채널을 연 워크스페이스인지 받은 워크스페이스인지 대시보드와 게이트가 같게 정해야 한다. 지금 대시보드는 주인이 값을 직접 넣는다.
- **받은편지함 접기**: 받은편지함은 계속 자란다. 시작 때 전체를 읽으므로 언젠가 다 끝난 말을 접어야 한다. 시간이 아니라 끝난 상태로 접는다.
- **주인이 손님 대화 보기**: 받은편지함과 손님 대화 파일은 있지만 보는 화면이 없다.
- **손님 안내 프롬프트**: 손님에게 Keeper 가 무엇을 밝히지 않아야 하는지(주인 이름, 다른 손님, 내부 작업). 첫 문안은 PR 2 에서 쓰고 리뷰에서 다듬는다.
