---
rfc: "a-slack-guest-speaks-in-the-keepers-chat-queue"
title: "Slack 손님의 말도 Keeper 채팅 큐로 들어간다"
status: Draft
created: 2026-12-21
updated: 2026-12-21
author: claude
related: ["a-keeper-answers-its-slack-guests", "a-keeper-uses-slack-to-the-full", "a-turn-that-read-others-text-asks-before-acting-outward", "a-patch-cable-runs-a-named-keeper-walk"]
---

# RFC: Slack 손님의 말도 Keeper 채팅 큐로 들어간다

2026-12-21, 한 사람이 손님 코드로 어느 운영 Keeper 의 손님이 됐다.
손님이 DM 으로 「안녕」이라고 쓰자 Keeper 는 손님을 Keeper 주인의 이름으로 불렀다.
그 메시지에는 받았다는 👀 도, 끝났다는 ✅ 도 달리지 않았다.
손님의 두 번째 말에는 답이 만들어졌지만 Slack 연결 시간 초과로 나가지 못했다. 손님은 그것을 알 길이 없었다.
같은 한 시간 동안 다른 손님 둘이 채널에 멘션 없이 쓴 글 다섯 개는 아무 흔적 없이 버려졌다.

사용자 결정(12-21):
- 「손님으로 추가 됐으면 멘션 채팅 또는 설정에 따라 응대를 채팅큐로 들어가야제」
- 「손님 등록했을 때 손님 정보는 있어야함」
- 「버그가 없어야함」

이 RFC 는 RFC `a-keeper-answers-its-slack-guests` 의 중심 결정 「손님 말은 Keeper 턴이 되지 않는다」(그 RFC §2.5, §4)를 바꾼다.
손님 말은 주인 말과 같은 길로 Keeper 채팅 큐에 들어가 Keeper 턴이 된다.
손님만 가던 길은 지운다. 옛 RFC 는 그 길을 지우는 층(§5 L2b)에서 같이 지운다(`docs/rfc/README.md` 수명 규칙).

근거 기준: main `ac1f7d4052a` 의 코드, 12-21 운영 서버 로그와 그 Keeper 의 손님 받은편지함(`<base>/.masc/keepers/<keeper>/slack-guests/inbox.jsonl`).

## 0. 요약

- 게이트는 손님 말을 주인 말과 같은 `admit ()` 로 보낸다. 멘션, DM, Keeper 가 들어간 스레드, `trigger_policy` 를 통과한 글은 채팅 큐에 들어가 턴이 된다.
- `trigger_policy` 를 통과하지 못한 손님 글과 손님의 이모지 반응은 지금처럼 받지 않는다. 주변 메시지(ambient) 길은 바꾸지 않는다.
- 말한 사람에 새 종류 `Guest` 를 둔다. 턴 입력 머리줄은 `speaker=guest{channel="slack",user_id="U…",user_name="…"}` 다. Keeper 는 말한 사람이 주인이 아니라 손님이라는 것과 그 이름을 안다.
- 손님 턴의 주인공(principal)은 `Nobody` 다. 주인공은 Rocq suite `outside_text` 의 `principal_of` 가 정한다. 그 suite 는 바꾸지 않는다.
- 턴을 열지는 Rocq 로 증명한 판정이 정한다. 함수는 Keeper 종류마다 하나다(§3.4). 서버가 턴을 준비할 때 한 번 판정하고, 말한 사람·주인공·계정 요청이 그 값을 같이 쓴다. 기다리는 사이 손님의 허락이 취소되고 다른 허락도 그 채널을 덮지 않으면, 그 말은 어느 Keeper 에서도 턴이 되지 않는다. 개인 Keeper 의 손님 턴은 주인 자신의 런타임에서만 돈다(12-14 결정을 턴으로 옮긴다).
- 게이트는 채널 자리의 팀을 턴 시작과 같은 게이트웨이 팀으로 쓴다. 그래서 게이트가 받은 손님은 허락이 바뀌지 않는 한 턴 시작에서도 손님이다(§3.1).
- 손님 말이 지나는 길은 하나다. 케이블로 손님 말의 길을 고르지 않는다(사용자 12-21 「분명하게 동작하면 됨」). 손님 턴도 Keeper 턴이라 턴 끝남·승인 요청 같은 기존 Keeper 잭이 그대로 울린다.
- 손님 턴을 어떻게 대할지는 Patchbay 에서 정한다(사용자 12-21). 이 RFC 는 길을 하나로 만들고, 규칙이 맞춰 볼 사실(말한 사람 `guest`, 주인공 `Nobody`, 세션 글쓴이)을 턴에 싣는다.
  - 첫 규칙은 RFC `a-turn-that-read-others-text-asks-before-acting-outward` 의 패치 `[[outside_text]]` 줄이다. 손님 글이 든 세션이 밖으로 나가는 일 전에 묻는다. 그 줄은 아직 main 에 없다.
  - 손님 턴에 줄 masc 도구를 거르는 규칙은 다음 RFC 로 Patchbay 에 둔다(§4).
- 손님을 등록할 때 Slack 이름을 읽어 이미 있는 Slack 이름 기록에 적는다. 대시보드 손님 목록이 이름을 보인다.
- 손님 말은 지금 다른 Slack·Discord 사람의 말처럼 Keeper 대화와 일반 기억에 들어간다. Slack 사람별 기억(개인 기억)은 다음 RFC 다(§4).
- 👀⏳✅❌ 는 채팅 operation 의 반응 표시(RFC `a-keeper-uses-slack-to-the-full` E1)가 그대로 단다.
- 지우는 것: 손님 받은편지함, 손님 대화, 손님 walk, runner, 손님 프롬프트, `[slack_guests]` 설정, 패치베이 손님 잭.
- 막는 장치는 기본으로 두지 않는다(헌장 `<gates>`). 손님 턴은 주인 턴과 같은 도구를 쓴다. 이 값은 §3.8 에 적는다.

## 1. 지금 모양

### 1.1 손님은 다른 길로 간다

- 게이트의 손님 판정은 턴 길에서만 받는다. 주변 메시지와 홈 탭에서는 손님을 돌려보낸다(`lib/server/server_slack_sender_gate.ml:139-145`). 로그에는 `a guest is answered on the turn path only` 가 남는다(:327). 12-21 운영 로그 한 시간에 주변 메시지 길의 이 줄이 손님 둘로 다섯 번 있다.
- 턴 길의 손님은 `receive_guest` 가 손님 받은편지함에만 적는다(`lib/server/server_slack_in_process_gateway.ml:1473-1542`). 주인 말이 거치는 `admit ()`(:1828-1878)를 건너뛴다. 그래서 다음 넷이 빠진다.
  - Slack 이름 찾기(`named`, :1824)
  - Keeper 주의 기록
  - 들어간 스레드 기록(`remember_joined_thread`, :1843)
  - 받았다는 👀(`mark_receipt`, :1865-1875)
- 반응 표시는 채팅 operation 의 `source` 에서만 대상 메시지를 찾는다(`lib/server/server_slack_turn_reactions.ml:72`). 손님 받은편지함 줄은 operation 이 아니라 반응이 달리지 않는다.
- 손님 walk 와 패치 walk 는 손님 글만 넘긴다. 쓴 사람을 넘기지 않는다(`lib/keeper/keeper_slack_guest_walk_parts.ml:26-40`, `lib/server/server_slack_guest_patch_walk.ml:31`).
  - 12-21 그 손님에게 답한 것은 운영 패치가 손님 잭에 이은 `answer` walk 다. 그 walk 는 Keeper 기억 요약을 읽는다(`memory = "digest"`). 예시 `docs/examples/slack-guest-answer-patch.toml` 은 `memory = "none"` 이다.
  - 페르소나와 기억 요약이 주인 이야기뿐이라, 쓴 사람 없는 「안녕」을 받은 모델이 상대를 주인으로 짐작했다.
- 손님 walk 는 도구가 없다. 손님이 부탁한 일을 Keeper 가 하지 못한다.

### 1.2 주인 말이 턴이 되기까지

- `admit ()` 는 operation 을 Keeper 채팅 큐에 넣는다. `source` 에 Slack 사용자 id 와 이름(`channel_user_id`, `channel_user_name`)이 들어간다. masc 사람은 넣지 않는다(`person_caller = None`, `lib/keeper/keeper_chat_operation_payload.ml:492-497`).
- 턴을 준비할 때 `source` 로 말한 사람 `Keeper_input_speaker.External { channel; user_id; user_name }` 를 만든다(`input_person_of_parts`, `lib/server/server_routes_http_keeper_stream.ml:265-280`).
  - 모델이 읽는 입력 표시는 payload 를 풀 때 만든다(`operation_payload_of_json`, :943-958 → `Keeper_input_entry`). 맨 앞 operation 은 :3317, 묶음의 나머지는 :3106 에서 푼다. 표시 글은 `speaker=external{channel="slack",user_id="U…",user_name="…"}` 다(`keeper_input_entry.ml:136-141`, `keeper_input_speaker.ml:240-250`).
  - 같은 값이 바깥 글 글쓴이(`Keeper_input_entry.speaker_writer`, `keeper_input_entry.ml:33-54`)와 모델이 JSON 으로 읽는 직접 입력 출처(`Keeper_direct_input_source`, `keeper_direct_input_source.ml:1-40`)가 된다.
- 말한 사람은 저장된다. 체크포인트 메타데이터(`keeper_agent_run.ml:779`)와 `canonical_turns.input_speaker_json`(`keeper_canonical_turn_store.ml:974`)에 들어간다. 읽을 때는 종류마다 칸이 정확히 맞아야 한다(`keeper_input_speaker.ml:148-172`). 칸을 더하면 옛 줄 하나에서 그 Keeper 의 턴 목록 읽기가 멈춘다(`keeper_canonical_turn_store.ml:562-570`, :998-1006).
- 채널 첫 멘션(`App_mention`)은 이름 없이 들어간다(`server_slack_in_process_gateway.ml:926`, `~user_name:None`). 이름 찾기(`resolve_event_identity`, :953-957)는 `Message_create` 만 본다. 주인도 같은 문제를 겪는다.
- 턴을 열 때 Slack 말한 사람을 다시 판정한다.
  - 개인 Keeper: `person_of_slack_route`(`lib/keeper/keeper_agent_run.ml:490-506`)가 `Linked_and_allowed` 만 받는다. 손님은 `Invocation_not_allowed` 로 거절된다.
  - 운영 Keeper: 판정하지 않는다. 큐에 들어간 말은 연결이 풀려도 턴이 된다.
- 주인공(`lib/keeper/keeper_turn_principal.ml`)
  - 개인 Keeper: Slack 말한 사람은 누구든 주인이다(:39-40). 게이트가 주인만 받았기 때문에 맞던 판정이다.
  - 운영 Keeper: 연결된 Admin 이면 그 사람, 아니면 `Unverified_channel_person` 이고 주인공은 `Nobody` 다(:55-58).
- `trigger_policy` 는 `Mention_only | Mention_or_thread | User_only | All` 이다(`lib/gate/slack_gateway_state.ml:211-215`). DM 은 `User_only` 가 아니면 늘 턴이다.
  - 정책을 통과한 글은 턴 길(`submit_event`)로, 통과하지 못한 글은 주변 메시지 길(`on_ambient` → `handle_ambient`, `server_slack_in_process_gateway.ml:2050-2100`)로 간다. 주변 메시지 길은 게이트를 `Ambient` 로 부르고, 받은 글은 `Connector_attention` 으로 Keeper 를 깨운다.
  - 이모지 반응도 게이트를 `Ambient` 로 부르고(:1624), 받으면 턴을 연다.
- 게이트와 턴 시작이 판정하는 자리(`Slack_sender_access.place`)가 다를 수 있다. 자리는 손님 허락을 찾는 데만 쓰인다(`slack_sender_access.ml:156-176` 의 연결 판정은 자리를 보지 않는다). 사람 허락은 자리와 상관없이 맞고, 채널 허락만 자리의 팀과 채널을 본다(`Authz_slack_guest.admits`).
  - 앱의 Messages 탭: 게이트는 DM 으로 본다(`guest_place`, :1386-1391). continuation 은 채널로 적는다(`slack_continuation`, :163-171). 턴 시작 판정은 continuation 으로 자리를 만든다(`keeper_turn_principal.ml:5-26`).
  - 팀: 게이트는 이벤트의 팀을 먼저 쓴다(`effective_team_id`, :476-482). continuation 은 게이트웨이 팀을 적는다(`stored_team`, :748-771). 대시보드 채널 허락도 게이트웨이 팀으로 적힌다(`server_slack_guest_reach.ml:41`, `bot.team_id`). Slack Connect 채널에서는 이벤트 팀이 다를 수 있다.
  - 지금은 손님이 턴을 열지 않아 드러나지 않는다. 손님 말이 턴이 되면 게이트가 받은 손님을 턴 시작이 거절한다.

### 1.3 손님 기록에는 이름이 없다

- 손님 허락 기록의 몸은 `granted` 의 허락 id, Keeper, 대상뿐이다. 대상은 사람(`Person`: 팀과 Slack 사용자 id)이거나 채널(`Channel`: 팀과 채널 id)이다(`lib/auth/authz_slack_guest_event.mli:29-40`). 이름 칸은 없다.
- 대시보드 손님 목록은 사람 허락을 워크스페이스 id 와 `U…` id 로만 보인다(`lib/auth/slack_guest_routes.ml:251-268`, `dashboard/src/workspaces/keepers/slack-guests-card.ts`).
- Slack 이름 기록은 따로 있다. `<base>/.masc/connector_names/slack-people.jsonl` 에 덧붙인다(`Keeper_connector_names`, `remembered_user_name` `server_slack_in_process_gateway.ml:1013-1022`). 게이트가 받은 글쓴이만 적는다. 손님 길은 적지 않는다.

## 2. 용어

| 말 | 뜻 |
|---|---|
| 손님 | 주인이 허락한 Slack 사람, 또는 허락한 채널에 글을 쓰는 사람. masc 계정이 없어도 된다. 판정은 지금과 같다(`Authz_slack_guest.admits`) |
| 손님 턴 | 턴 시작 판정(§3.4)이 `Run_guest_turn` 인 Keeper 턴 |
| 주인공 | 턴의 principal. 개인 Keeper 는 주인, 운영 Keeper 는 연결된 Admin, 그 밖은 `Nobody`(`Outside_text_laws.principal_of`) |
| 자리 | 판정하는 곳. DM 이거나, 어느 팀의 어느 채널(`Slack_sender_access.place`) |

## 3. 설계

### 3.1 게이트는 손님 말을 주인 말과 같이 큐에 넣는다

- 게이트웨이는 `Guest_admitted` 를 `Admitted` 와 같이 `admit ()` 로 보낸다. 그래서 손님 말도 이름 찾기, 주의 기록, 들어간 스레드 기록, 👀 를 거쳐 채팅 operation 이 된다.
- 게이트의 길 타입은 바꾸지 않는다. 주변 메시지(`Ambient`)와 홈 탭(`Home`)은 지금처럼 손님을 받지 않는다(`takes_no_guests`).
  - 그래서 `trigger_policy` 를 통과하지 못한 손님 글은 지금처럼 남지 않는다. 주인 글은 주변 메시지로 남아 Keeper 를 깨운다. 손님은 부를 때만 Keeper 와 말한다.
  - 손님의 이모지 반응은 지금처럼 턴을 열지 않는다. 반응 길(:1624)은 그대로다.
- 스레드 답글(`submit_thread_message`)의 손님 전용 갈래 `guest_or_ambient`(:2203-2231)를 지운다. 들어가지 않은 스레드의 답글은 모두 주변 메시지 길이다.
  - 손님이 Keeper 를 부른 스레드는 `admit ()` 이 「들어간 스레드」로 적는다. 그 스레드의 다음 답글은 누가 쓰든 턴 길의 게이트로 간다. 허락받지 않은 사람은 지금 주인이 연 스레드에서처럼 거절 안내를 받는다. 지금은 손님이 연 스레드의 그런 답글이 주변 메시지로 조용히 끝난다.
- 손님 말은 Fork 후보가 아니다. 바쁜 Keeper 에게 온 손님 말은 큐에서 기다린다.
  - Fork walk 는 페르소나와 메시지만 받는다(`keeper_fork_admission.ml:15-22`). 말한 사람이 없어 12-21 처럼 손님을 주인으로 부른다.
  - `slack_delivery` 의 후보 판정(:186-226)이 게이트 판정을 받는다. `Guest_admitted` 면 `fork_candidate = None` 이다. 판정은 `submit`(:1884-1893)에서 `admit` → `accept_event` → `accept_inbound` → `slack_delivery` 로 넘긴다. Slack 의 Fork 받기는 이 한 곳이다(`gate_keeper_backend.ml:333-339`).
- 게이트의 채널 자리는 continuation 에 적을 팀(게이트웨이 팀)으로 만든다. `guest_place` 가 `effective_team_id` 대신 그 팀을 쓴다. continuation 은 바꾸지 않는다.
  - 그러면 게이트가 손님으로 받은 말은 허락이 바뀌지 않는 한 턴 시작에서도 손님이다.
    - 사람 허락: 자리를 보지 않으니 두 곳이 같다.
    - 채널 허락: 두 곳 모두 (게이트웨이 팀, 채널) 로 찾는다.
    - Messages 탭: 게이트는 DM 자리라 사람 허락만 찾는다. 턴 시작은 채널 자리라 사람 허락과 그 채널 id 의 허락을 찾는다. 게이트가 손님으로 받은 말은 턴 시작에서도 손님으로 판정된다.
  - Slack Connect 채널에서 이벤트 팀이 게이트웨이 팀과 다르면, 지금은 대시보드 채널 허락이 게이트에서 맞지 않는다. 바꾼 뒤에는 맞는다.
  - 주인 판정은 바뀌지 않는다. 연결 판정은 자리를 보지 않고, 연결 코드 DM 과 안내는 팀을 보지 않는다(`server_slack_sender_gate.ml:52-58`, :216-220).
- 거절 안내는 지금 그대로다. 손님 코드 받기(`guest_by_code`)와 연결 코드 DM(`has_no_live_link`)도 그대로다.

### 3.2 말한 사람에 `Guest` 종류를 둔다

```ocaml
(* Keeper_input_speaker *)
type person =
  | Owner
  | Keeper of Keeper_identity.Keeper_id.t
  | External of external_speaker   (* 손님 턴이 아닌 채널 말한 사람 *)
  | Guest of external_speaker      (* 손님 턴의 말한 사람 *)
  | Agent_session of string
```

- 칸을 더하지 않고 종류를 더한다. JSON 은 `{"kind":"guest","channel":…,"user_id":…,"user_name":…}` 다. 옛 줄의 `external` 은 지금처럼 읽힌다. 호환 reader 가 없다.
  - 읽는 쪽은 종류 이름을 문자열로 두 번 거른다(`keeper_input_speaker.ml:161`, :202). 컴파일러가 잡지 못하는 자리라, 두 곳에 `guest` 를 넣고 `to_json` → `of_json` 왕복 시험으로 막는다.
- 머리줄은 `speaker=guest{channel="slack",user_id="U…",user_name="…"}` 다.
- 서버가 턴을 준비할 때 한 번 판정한다(§3.4). 판정한 writer 가 `Guest` 면 `Guest`, 아니면 지금처럼 `External` 이다. 말한 사람을 만들 때는 Keeper 종류를 읽지 않는다. 정리 2 로 writer 가 `Guest` 인 것과 손님 턴인 것이 같다.
  - 판정은 operation 묶음의 맨 앞 operation 으로 한다. 묶음은 같은 Slack 사람의 말만 모은다(`keeper_chat_operation_batch.ml:12-18`, `channel_user_id` 가 같아야 한다). 그래서 묶음 안의 말은 모두 같은 종류다. 나머지 말의 말한 사람도 맨 앞 operation 의 판정으로 만들고, 영역을 다시 읽지 않는다.
  - 판정은 payload 를 풀기 전에 맨 앞 operation 의 `source` 로 한다. `operation_payload_of_json`(:943-958, 부르는 곳 :3106·:3317)과 `input_speaker_of_request`(:282, :2292)가 그 값을 받는다. 그래서 모델이 읽는 입력 표시, 바깥 글 글쓴이, 직접 입력 출처, 저장되는 말한 사람이 같은 종류다.
  - 판정 사실은 `Authz_types.User_id.t Slack_turn_admission_laws.writer` 하나다(§3.4). continuation 에서 만든다. Slack continuation 이 아니면 영역을 읽지 않고 `Not_slack` 이다. 그래서 Slack 턴에 「Slack 이 아님」이 붙는 일이 없다.
  - 서버가 이 값을 한 번 읽어 `run_turn` 까지 넘긴다. `run_turn` 은 이 값을 반드시 받는다. 서버가 준비하지 않은 턴(자율 턴)은 continuation 을 많아야 한 번 읽는 lazy 값을 넘긴다. 말한 사람 종류(`Guest` 면 `guest`), 턴 주인(§3.4), 주인공의 `channel_person`(`Allowed p` 면 `p`)이 모두 이 값에서 나온다. `person_of_slack_route`(`keeper_agent_run.ml:490`)와 `channel_person`(`keeper_turn_principal.ml:101`)은 영역을 다시 읽지 않는다. 턴 주인과 주인공이 서로 다른 읽기를 보지 않는다.
  - 「한 번」은 Slack 판정이 한 번이라는 뜻이다. Keeper 등록 판정(`engine_keeper_admission`, `keeper_agent_run.ml:518`)은 지금처럼 따로 읽는다.
- operation 의 저장 모양(wire)은 바꾸지 않는다. 손님인지는 저장하지 않고 턴을 열 때 판정한다. 큐 줄의 키를 바꾸면 옛 줄 하나로 그 Keeper 큐 전체가 격리된다.
- `Guest` 를 다루는 곳. 새 갈래는 `_ ->` 로 덮지 않는다.
  - 주인공(§3.3): `Unverified_channel_person`.
  - 바깥 글 글쓴이(`speaker_writer`): `External` 과 같이 `Spoken (slack_writer …)` 다. `Unknown_writer` 로 보내면 `writers = ["guest", …]` 줄이 맞지 않는다.
  - 직접 입력 출처(`Keeper_direct_input_source.source`): `Guest` 갈래를 더한다. JSON 은 `kind="guest"` 다.
  - 입력 표시(`speaker_value`, `keeper_input_entry.ml:136-141`): `header_value` 그대로 `guest{…}` 다.
  - 요약의 「지금 하던 일」(`keeper_compaction.ml:339-353`): `External` 처럼 사람 요청으로 센다. 손님 부탁도 Keeper 가 하던 일이다. 이 자리는 `Person _` 로 맞추어 컴파일러가 알려 주지 않는다(:343). 시험으로 지킨다.
  - Librarian(`librarian_question.ml:198-200`): `to_json` 그대로 `kind="guest"` 를 읽는다.
  - Ask 답한 사람(`of_ask_responder`)은 판정 없이 만든다. 지금처럼 `External` 이다.
- 채팅 저장소의 말한 사람(`Keeper_chat_store.speaker_authority`)은 바꾸지 않는다. 대시보드 대화는 손님 말도 이름과 함께 보인다.
- 이름
  - 채널 첫 멘션(`App_mention`)도 `Message_create` 처럼 이름을 찾고 기억한다(`resolve_event_identity`, `remember_resolved_names`). 주인 멘션도 이름이 생긴다. 지금 `App_mention` 에는 이름 칸이 없어(`slack_gateway_state.mli:137-151`) 타입에 칸을 더한다.
  - 디렉터리가 이름을 못 찾으면 이름 기록에서 읽는다(지금 `remembered_user_name` 과 같다). §3.5 가 등록할 때 적어 두므로 손님은 첫 말부터 이름이 있다.
  - Slack 이름은 그 사람이 직접 정한다. 손님이 이름을 주인 이름으로 바꿀 수 있다. 그래서 Keeper 는 이름이 아니라 종류(`guest`)로 주인이 아님을 안다. 이름은 escape 해서 싣는다(지금과 같다).
- Keeper 런타임 프롬프트(`config/prompts/keeper.md`)에 손님 덩어리를 더하지 않는다(사용자 12-21: 프롬프트로 억지로 막지 말고 Patchbay 게이팅으로). 손님 턴이 할 수 있는 일은 Patchbay 가 정한다(§4).

### 3.3 손님 턴의 주인공은 Nobody 다

- `Keeper_turn_principal.speaker`(`keeper_turn_principal.ml:28-58`)에서 `Guest _` 는 Keeper 종류와 상관없이 `Laws.Unverified_channel_person` 이다. 주인공은 `Nobody` 다.
- 개인 Keeper 의 `External _` 은 지금처럼 `Linked_channel_person owner` 다(:39-40). 개인 Keeper 에서 `External` 턴은 판정이 `Allowed p` 일 때만 열린다(§3.4 정리 3). `p` 가 주인인지는 정리가 아니라 지금 코드가 본다. 영역 한 번 읽기 안에서는 `Private_mutate` 가 주인만 받고(`keeper_access.ml:149`), 두 읽기 사이에서는 턴 주인 판정이 `p` 를 주인과 다시 비교한다(`keeper_agent_run.ml:579`). 배선은 이 비교를 지우지 않는다. 그래서 이 갈래는 지금도 맞고 앞으로도 맞다.
- Rocq `outside_text` suite 는 바꾸지 않는다. 바뀌는 것은 OCaml 에서 `speaker` 를 고르는 곳뿐이다.
- 이 RFC 는 손님 턴을 막지 않는다. 막거나 묻는 규칙은 Patchbay 에 둔다. 지금 설계된 것은 바깥 글 RFC 의 패치 `[[outside_text]]` 줄이다. 쓰기 전에 알 것:
  - 그 줄은 아직 main 에 없다.
  - 손님 글의 글쓴이 처지는 계정 사실로 정한다(그 RFC §3.2). 연결된 masc 사람이 손님이면 처지가 `guest` 가 아니라 `linked_person` 이다. 손님 모두를 잡으려면 `writers = ["guest", "linked_person"]` 이다.
  - 내장 도구를 다 여는 Keeper(`Native_full`)에는 그 줄이 저장되지 않는다(그 RFC §3.6). 내장 도구의 일은 masc 가 보지 못한다(`runtime_claude_code.mli:62-66`).

### 3.4 턴 열기: Rocq 로 증명한 판정

- 판정하는 턴: masc 사람(`person_caller`)이 없는 `Direct` 턴. 개인 Keeper 는 지금 이 턴을 `person_of_slack_route` 로 판정한다(`keeper_agent_run.ml:490-506`, :544-553). 운영 Keeper 는 지금 판정 없이 돈다(:518-523).
- 판정하지 않는 턴: 대시보드 사람이 있는 턴(지금처럼 `person_caller` 로 판정), 자율 턴(`Autonomous`). Ask 답을 받은 자율 턴은 물은 대화의 continuation 을 가지지만(`lib/mcp_tool_runtime_ask.ml:119-137`) 지금처럼 돈다.
- 재개와 승인 뒤 이어 가기, 재시도는 모두 같은 실행기로 다시 들어온다(`server_routes_http_keeper_stream.ml:2238-2240`, :3646). 말한 사람은 operation `source` 에서 다시 만들어지고(`server_routes_http_keeper_stream.ml:2292`, :943-958) 판정도 다시 한다. 그 사이 허락이 취소되면 재개도 거절된다.
- 판정은 Keeper 종류마다 Rocq 함수 하나다. 새 suite `proofs/slack_turn_admission/` 에 쓰고 `lib/keeper/slack_turn_admission_laws.{ml,mli}` 로 뽑는다. `proofs/suites.tsv` 에 등록해 `rocq-proofs` 검사가 증명과 추출 일치를 본다.
  - 입력은 판정의 모양 `'p writer` 하나다: `Allowed of 'p | Guest | Refused | Zone_unreadable | Links_off | No_environment | Not_slack`. `Allowed p` 는 링크 기록이 허락한 사람 `p` 다. 개인 Keeper 에서는 주인뿐이다(`Private_mutate` 는 주인만 받는다, `keeper_access.ml:149`).
  - Keeper 종류마다 함수가 따로다. `judge_person : 'p writer -> 'p verdict`, `judge_operator : 'p writer -> unit verdict`.
  - 결과: `'r verdict = Run of 'r | Run_guest_turn | Refuse of reason`. 개인 Keeper 의 `Run p` 는 `p` 로 돈다. 운영 Keeper 는 `Run ()` 이다. `reason` 은 `Invocation_not_allowed | Authorization_uncertain` 의 닫힌 합이다.
  - 함수가 종류마다 달라서, OCaml 에 「사람 없이 도는 개인 Keeper 턴」 같은 갈래가 생기지 않는다.
  - 손님이 빌린 런타임이 주인 것인지는 여기서 보지 않는다. 턴의 계정 요청마다 `Runtime_account_access` 가 판정한다(아래 턴 주인). 같은 사실을 두 곳에서 판정하지 않는다.
  - 함수는 모든 입력에 값을 준다. OCaml 은 continuation 과 `Slack_sender_access.decision` 을 `writer` 로 바꾸는 일과, 결과를 턴 주인(`walk_owner`)이나 지금의 거절 값으로 바꾸는 일만 한다. 둘 다 `_ ->` 없는 `match` 다.

| 지금 값 | 입력 모양 | 개인 Keeper | 운영 Keeper |
|---|---|---|---|
| `Linked_and_allowed p` | `Allowed p` | `Run p`, 지금과 같다 | `Run ()`, 지금과 같다 |
| `Guest _` | `Guest` | `Run_guest_turn` | `Run_guest_turn` |
| `Not_linked`, `Linked_not_allowed _`, `Guest_refused _` | `Refused` | `Refuse Invocation_not_allowed`, 지금과 같다 | **새로** `Refuse Invocation_not_allowed` |
| `Zone_uncertain _` | `Zone_unreadable` | `Refuse Authorization_uncertain`, 지금과 같다 | **새로** `Refuse Authorization_uncertain` |
| `Links_not_in_force` | `Links_off` | `Refuse Invocation_not_allowed`, 지금과 같다 | `Run ()`, 지금과 같다 |
| `No_access_environment` | `No_environment` | `Refuse Authorization_uncertain`, 지금과 같다 | `Run ()`, 지금과 같다 |
| continuation 이 Slack 이 아니거나 없음 | `Not_slack` | `Refuse Invocation_not_allowed`, 지금과 같다 | `Run ()`, 지금과 같다 |

- 운영 Keeper 의 새 거절 둘
  - `Refused`: 기다리는 사이 허락이나 연결이 풀린 사람.
  - `Zone_unreadable`: 계정 영역을 읽지 못해 말한 사람이 손님인지 모른다. 돌리면 손님 말이 `external` 로 표시되어, Patchbay 규칙이 맞춰 볼 말한 사람 `guest` 가 빠진다. 그래서 거절한다. 계정이 있는 설치에서 영역 읽기가 실패하는 동안에는 Admin 의 말도 ❌ 로 끝난다.
- `No_environment` 는 권한 영역이 없는 프로세스다(`runtime_account_access.mli:184-185`, 게시 전이거나 호스트 도구). 거기에는 손님 허락이 없어 손님이 이 값에 닿지 않는다.
- 증명할 정리. suite 는 지금 표(`person_keeper_before`, `operator_keeper_before`)도 함께 적고 바뀐 칸을 정리로 못 박는다.
  1. 입력이 `Refused` 나 `Zone_unreadable` 이면 Keeper 종류와 상관없이 `Refuse` 다. 기다리는 사이 허락이 취소된 손님은, 다른 허락이 그 채널을 덮지 않으면 턴을 열지 못한다.
  2. `Run_guest_turn` 은 입력이 `Guest` 일 때뿐이고, `Guest` 는 언제나 `Run_guest_turn` 이다. 손님이 아닌 사람이 손님 턴으로 돌지 않는다.
  3. 개인 Keeper 에서 `Run p` 는 입력이 `Allowed p` 일 때뿐이다. 손님, 거절된 사람, Slack 밖 채널의 말이 주인으로 돌지 않는다.
  4. 개인 Keeper 의 판정이 지금 표와 다른 칸은 `Guest` 뿐이다.
  5. 운영 Keeper 의 판정이 지금 표(모두 `Run ()`)와 다른 칸은 `Guest`, `Refused`, `Zone_unreadable` 뿐이다. 판정하는 턴은 `Direct` 뿐이라, 배선은 운영 Keeper 갈래에서도 턴 종류를 본다(지금 :518-523 은 보지 않는다).
  6. `Refuse Authorization_uncertain` 은 판정을 읽지 못했을 때뿐이다: `Zone_unreadable`, 그리고 개인 Keeper 의 `No_environment`.
- 결과가 정하는 턴 주인(`Keeper_turn_driver.walk_owner`)
  - 개인 Keeper `Run p`: 지금처럼 `Person_keeper_turn`, 계정 판정의 부른 사람은 `p` 다.
  - 개인 Keeper `Run_guest_turn`: 새 갈래 `Person_keeper_guest_turn { owner; keeper_id; engine_name }`. `Guest_walk of guest_host` 를 지우고 이 갈래를 둔다.
    - 다른 것은 셋뿐이다. 계정 요청(`account_request`, `keeper_turn_driver.ml:330-346`), 도구 계정 읽기(`reading_account_request`, :388-398), 주인공(§3.3).
    - 계정 요청과 도구 계정 읽기는 `Runtime_account_access.Guest_turn { owner; keeper_id; runtime_id }` 다. 지금 `Guest_walk` 요청과 판정 `decided_guest_walk`(`lib/runtime/runtime_account_access.ml:516-534`)의 이름만 바꾼다. 그래서 도구 계정 읽기도 `Runtime_lent` 규칙을 지킨다.
    - 나머지 `match` 는 모두 `Person_keeper_turn` 과 같은 무리에 둔다. `Guest_walk` 자리를 이름만 바꾸면 틀린다: 턴 주인 판정(`keeper_agent_run.ml:697-706`)이 거절하고, 입력 짝(`walk_input_pairing`, `keeper_turn_driver.ml:2526-2545`)이 Slack 손님 출처만 받는다. 실패 기록(:1372-1383), 이어짐(:2761-2767), `fresh_walk_of`(:307-315), masc 도구, 내장 도구 등급, 예비 lane, 좌석도 `Person_keeper_turn` 을 따른다.
  - 운영 Keeper `Run ()`·`Run_guest_turn`: 지금처럼 `Fleet_keeper_turn`. 둘의 차이는 말한 사람 종류(§3.2)뿐이다.
- 거절된 말은 operation 실패라 ❌ 만 달린다. 안내는 없다. 기다리는 사이 연결이 풀린 주인의 말이 지금 받는 대우와 같다.
- 승인 버튼은 지금처럼 손님이 누르지 못한다(`presser_of_decision`, `server_slack_sender_gate.ml:417-427`). 손님 DM 에 뜬 승인과 `masc_ask` 질문은 주인이 대시보드에서 푼다.
- Rocq 가 덮는 것은 이 판정뿐이다. 판정 입력을 만드는 배관(게이트웨이, 자리, 이름, 반응)은 §6 의 시험과 운영 실측이 덮는다.

### 3.5 손님을 등록할 때 이름을 적는다

- 이름은 손님 허락 기록에 넣지 않는다.
  - 허락 기록 몸은 칸이 정확히 맞아야 읽힌다(`Authz_slack_guest_event.of_body`). 칸을 더하면 옛 기록 한 줄에서 `Authz_state.slack_guest` 가 `Slack_guest_unreadable` 을 낸다(`lib/auth/authz_state.ml:911-914`). 그러면 권한 로그 전체가 `Fold_refused` 로 거절되고 계정 서버가 뜨지 않는다.
  - 로그는 해시 사슬이라 옛 줄을 고쳐 쓸 수 없다.
  - 이름은 권한 사실이 아니다. 사람이 Slack 에서 바꾸는 값이다.
- 이름은 이미 있는 Slack 이름 기록(`Keeper_connector_names`, `slack-people.jsonl`)에 적는다. 메시지마다 같은 기록이 새 이름으로 덮는다.
- 적는 때
  - 손님 코드로 등록할 때(`guest_by_code`): 게이트웨이가 그 앱의 사용자 디렉터리로 `users.info` 를 읽어 적는다.
  - 대시보드에서 id 로 허락할 때: 허락을 기록한 뒤 그 Keeper 의 Slack 앱으로 `users.info` 를 읽어 적는다. 앱이 없거나 Slack 이 거절하면 허락은 그대로 두고 이름은 비워 둔다. 그 사람의 첫 말이 이름을 적는다.
- `lib/auth` 는 서버·Keeper 모듈을 모른다(`lib/auth/dune`). 서버가 함수 둘을 허락 경로에 넘긴다(callback).
  - 이름 읽기: 목록 경로(`Slack_guest_routes.list`)가 사람 허락에 `display_name` 을 더한다. 값이 없으면 칸을 빼고 보낸다.
  - 이름 적기: 허락을 기록한 뒤 부른다. 실패는 허락 응답을 바꾸지 않고 서버 로그에 남는다.
- 카드는 이름이 있으면 이름을, 없으면 지금처럼 `U…` id 를 보인다.

### 3.6 반응

- 손님 말도 operation 이라 E1 반응 표시가 그대로 단다. 👀(받음) → ⏳(도는 중) → ✅(답함)·❌(실패)·⏹️(멈춤).
- 보내기 실패(12-21 의 연결 시간 초과 같은 경우)가 ❌ 가 되는지는 시험 8 로 확인한다. 반응은 operation 상태에서 나온다(`server_slack_turn_reactions.ml:10-24`).
- 손님 DM 의 멈춤 버튼은 그 손님이 누를 수 있다. 멈춤 이벤트에는 누른 사람이 없다(`server_slack_session_stop.ml`). 손님 DM 에는 손님 턴만 있으니 남의 턴을 멈추지 못한다.

### 3.7 지우는 것

손님만 쓰던 것은 남기지 않는다(헌장 `legacy_residue`). 호환 reader 나 옮기기 코드는 만들지 않는다.

| 지운다 | 자리 |
|---|---|
| 손님 받은편지함 | `lib/keeper/keeper_slack_guest_inbox{,_line,_table,_wire}.ml(i)` |
| 손님 대화 | `lib/keeper/keeper_slack_guest_conversation.ml(i)` |
| 손님 walk | `lib/keeper/keeper_slack_guest_walk{,_parts}.ml(i)`, `Keeper_turn_driver` 의 `Guest_walk`·`guest_host`(§3.4 의 새 갈래로 바뀐다), `Keeper_request_source` 의 `Sessionless Slack_guest`, `Keeper_isolated_walk` 의 `Slack_guests` 뿌리와 `Guest` 종류 |
| runner 와 처리 | `lib/server/server_slack_guest_{runner,message,host,patch_walk,notice}.ml(i)`, 기동 단계 `Slack_guest_runner`, 게이트웨이의 `guest_runner`·`guest_received`·`guest_joined_thread`·`receive_guest`·`guest_or_ambient`·`send_reply`·`send_ephemeral` |
| 프롬프트 | `config/prompts/keeper.slack_guest.md`, `Prompt_names.keeper_slack_guest` |
| 설정 | `runtime.toml` `[slack_guests]`, `Env_config_keeper.KeeperSlackGuests`, `Runtime_toml_namespace.Slack_guests` |
| 패치베이 손님 잭 | `Out_guest_message`·`In_guest_reply`, `Patch_walk_laws` 의 손님 법칙과 Rocq 정리(`proofs/patch_walk/PatchWalkLaws.v`, `proofs/patch_walk/Assumptions.v`, `proofs/suites.tsv` 의 patch_walk 정리 수), GraphQL `GUEST_MESSAGE`·`GUEST_REPLY` 와 손님 법칙 8개(`graphql_patchbay.ml:558-565`, :578-585, :597-604: `GUEST_MESSAGE_*`, `GUEST_WALK_*`, `GUEST_ANSWER_*`, `REPLY_NOT_FROM_GUEST_WALK`), `schema.graphql` 의 같은 enum 값, 대시보드 랙과 `patchbay-walk-law.ts`, `Patchbay_walks.guest_walk`(`lib/patchbay/patchbay_walks.ml:521`)와 `Patchbay_runtime.guest_walk`(`lib/patchbay_runtime.ml:2002`), 예시 `docs/examples/slack-guest-answer-patch.toml` 과 그것을 읽는 시험 갈래(`test_patchbay_example_patches` 의 `test_the_slack_guest_example_answers_once_turned_on`, `test/dune` 의 deps 줄) |
| 문서 | 옛 RFC, `docs/guides/slack-keeper-app.ko.md` §7 의 walk 설명, `docs/guides/patchbay-walkthrough.md` 의 손님 잭, 용어집과 `RUNTIME-TOML-REFERENCE.md` 의 손님 walk 줄 |
| 시험 | 위 모듈의 시험과 rig. 게이트 시험은 새 길로 고쳐 쓴다 |

고쳐 쓰는 것(지운 RFC 나 모듈을 가리키거나 반대를 말한다):

| 자리 | 고칠 것 |
|---|---|
| RFC `every-keeper-input-lands-in-one-inbox` (:68, :357) | 「Keeper 턴은 손님 입력을 받지 않는다」 |
| RFC `a-keeper-reads-a-slack-thread-from-slack` (:76) | 스레드 읽기 도구를 손님에게 주지 않는다는 줄. 손님 턴은 Keeper 도구를 쓴다 |
| RFC `a-walk-runs-on-a-runtime-that-asks-first` (:399-400, :549) | 손님이 `Native_none` 으로 돈다는 가정 |
| RFC `a-patch-cable-runs-a-named-keeper-walk` | 손님 잭 절(§3.9) |
| RFC `a-turn-that-read-others-text-asks-before-acting-outward` (:54, :290, :347) | 손님이 Keeper 턴에 오지 않는다는 안전 논증. §3.3 이 이 RFC 에 기댄다 |
| RFC `a-keeper-uses-slack-to-the-full` (:138, :250, :429, :465) | 손님 글은 손님 walk 로 간다는 줄 |
| RFC `a-stuck-keeper-spills-to-a-spare-lane-and-the-operator-is-told` (:166, :312, :333) | 손님 walk 는 예비 lane 으로 넘치지 않는다는 줄. 운영 Keeper 손님 턴은 넘친다 |
| RFC `a-keeper-asks-in-slack-…` (:149), `a-keeper-reads-the-operator-situation-…` (:80, :446), `the-operator-quiz-…` (:440) | 손님 walk 를 전제한 줄 |
| 코드 주석 | `slack_sender_access.ml:139`·`.mli`, `server_slack_sender_gate.mli`, `keeper_agent_run.ml:482-489`, `keeper_patch_walk_run.ml:34`(`Server_slack_guest_host`), `keeper_claude_code_runtime.ml:1278`, `runtime.mli:909`, `server_preview_keeper_turn.ml:172`, `patchbay_walk_host.mli:120`, `keeper_official_client_session_refusal.mli:47` |
| 설정 표 | `lib/config/keeper_runtime_setting_registry.ml` 의 `KeeperSlackGuests` 줄 셋(:762-797) |

남기는 것: 손님 허락 기록(`Authz_slack_guest*`), 허락 경로(`Slack_guest_routes`), 손님 코드(`Server_slack_guest_codes`), 대시보드 채널 고르기(`Server_slack_guest_reach`), 게이트의 손님 판정과 거절 안내, `Keeper_isolated_walk`(fork·패치 walk·완료 검토가 쓴다), `Guest_sessions_in_server_home`(fork·패치 walk 도 낸다).

### 3.8 받아들이는 값

옛 RFC §2.5 가 손님을 턴 밖에 둔 까닭이 그대로 값이 된다. 사용자 결정(12-21)으로 받아들인다.

- 손님 턴은 Keeper 의 대화를 이어받는다. 손님은 주인이 Keeper 와 나눈 일을 물을 수 있다. 손님 턴에서 무엇을 막을지는 Patchbay 규칙이 정한다(§4). 그 규칙이 생기기 전에는 막는 것이 없다.
- 손님 말은 Keeper 대화에 남고 Librarian 이 읽는다. 손님 말에서 나온 사실은 Keeper 의 일반 기억이 될 수 있고, 다른 사람의 턴에서도 회상된다. 지금 다른 Slack·Discord 사람의 말과 같다. 사람별로 나누는 일은 다음 RFC 다(§4).
- 손님 턴은 Keeper 의 도구를 다 쓴다. 손님 walk 는 도구가 없었다.
  - 운영 Keeper 는 masc 도구와 선언한 내장 도구 등급을 쓴다. `Native_full`(Yolo) Keeper 의 내장 도구는 승인 게이트를 거치지 않는다(`runtime_claude_code.mli:62-66`). 그런 Keeper 의 손님은 호스트에서 내장 도구로 일을 시킬 수 있다.
  - 채널 허락은 그 채널에 글을 쓰는 사람 모두를 손님으로 만든다. 사람 허락보다 넓다.
  - 개인 Keeper 의 손님 턴은 주인 Slack 턴과 같은 도구를 쓴다.
  - 운영 Keeper 의 위임·배포 승인처럼 안내문으로만 지키던 규칙도 손님 턴에서는 Patchbay 규칙이 막는다(§4). 프롬프트에 손님 규칙을 더하지 않는다.
- 운영 Keeper 의 손님 턴은 운영 턴이라 Keeper 기억을 읽고(`keeper_agent_run.ml:991-992`), 막히면 예비 lane 으로 넘친다(`keeper_turn_driver.ml:364-368`).
- 손님이 올린 파일도 도구가 있는 턴에 들어간다.
- 손님 턴의 `masc_ask` 질문과 승인은 손님 DM 에 뜨지만 누를 사람이 없다. 주인이 대시보드에서 푼다(§3.4).
- 운영 Keeper 의 손님 턴이 `masc_ask` 로 묻고 주인이 대시보드에서 답하면, 자율 턴이 손님 대화의 continuation 으로 깬다(`lib/mcp_tool_runtime_ask.ml:119-137`). 그 턴은 판정하지 않는다(§3.4). 말한 사람은 `Host_prompt`(`Autonomous_wake`, `keeper_unified_prompt.ml:867-875`)라 `guest` 가 아니다. 도구를 다 쓰고, 답은 손님 DM 으로 간다. 답을 고른 사람이 주인이라 받아들인다.
  - 손님 거르기 RFC(§4)는 이 턴을 `speaker=guest` 로 찾지 못한다. 세션 글쓴이(그 대화에 손님 글이 들었다는 사실)로 맞춰야 한다.
- 손님 턴은 Keeper 큐에 쌓인 사건 줄을 읽는다. 패치의 `Wake_carry` 줄은 다음에 열리는 턴을 기다리고(`patchbay_runtime.mli:248-254`), 그 턴이 손님 턴일 수 있다. 대화를 이어받는 것과 같은 값이다.
- 요약의 「지금 하던 일」은 가장 최근 사람 요청이다. 주인 일 중간에 손님이 말하면 손님 부탁이 그 자리에 온다. 주인이 짧게 말할 때와 같다.
- 옛 사용자 결정 넷이 바뀐다. 손님 도구는 패치가 정한다(12-15), 개인 Keeper 손님은 대화만 한다(12-17), 손님 대화는 스레드마다 따로 저장한다(12-14), 손님 기억은 기본으로 꺼져 있다(12-14).
- 계정 자리: 손님 턴은 Keeper 의 턴이라 주인 턴과 같은 큐를 쓴다. 손님 말이 많으면 주인 말이 그만큼 기다린다.
- 되돌리기: `kind="guest"` 줄이 한 번 저장되면 옛 바이너리는 그 줄을 읽지 못한다(`keeper_input_speaker.ml:202`). 그 Keeper 의 턴 목록 읽기가 멈춘다(`keeper_canonical_turn_store.ml:563-570`). 이 스택 배포 뒤 앞 버전으로 되돌리려면 그 줄을 가진 Keeper 의 대화를 새로 시작해야 한다.

## 4. 하지 않는 것

- 패치베이 케이블로 손님 말의 길(Keeper 턴, 검토 walk)을 고르는 일. 길이 둘이면 이름, 반응, 멘션 없는 글, 보내기 실패를 길마다 따로 맞춰야 한다. 사용자 결정(12-21): 「분명하게 동작하면 됨」.
- 손님 턴의 게이팅(도구 거르기, 손님 글 씻기). 이 RFC 밖, 다음 RFC 로 Patchbay 에 둔다(사용자 12-21: Patchbay 의 거르기 같은 여러 방법으로 다룬다. 프롬프트로 억지로 막지 않고 Patchbay 게이팅으로 한다). 그 RFC 가 지킬 것:
  - 거르는 대상은 masc 도구다. 맞춰 볼 사실은 이 RFC 가 싣는다(말한 사람 `guest`, 주인공 `Nobody`, 세션 글쓴이).
  - 내장 도구 등급은 턴마다 바꾸지 않는다. 바꾸면 ACP Keeper 는 작업 폴더가 바뀌어(`keeper_acp_runtime.mli:145-153`) 대화가 이어지지 않는다.
  - `Native_full` Keeper 의 내장 도구 일은 masc 가 보지 못해 거를 수 없다. 그런 Keeper 는 Keeper 선언의 등급으로 정한다.
- `trigger_policy` 를 통과하지 못한 손님 글을 주변 메시지로 남기는 일과, 손님 이모지 반응으로 턴을 여는 일.
- 홈 탭에서 손님에게 추천 질문을 보이는 일.
- 배포 전에 손님이 연 스레드를 들어간 스레드 기록으로 옮기는 일. 그 스레드는 손님 받은편지함에만 적혀 있다(`guest_joined_thread`, `server_slack_in_process_gateway.ml:1451-1464`). 들어간 스레드 기록(`Server_slack_joined_threads`)에는 없다. 그래서 배포 뒤 그 스레드의 멘션 없는 손님 답글은 주변 메시지 길로 가고, 손님이라 남지 않는다. 손님이 Keeper 를 다시 부르면 그 스레드가 들어간 스레드가 된다.
- 남아 있는 `slack-guests/` 폴더를 읽는 일. 배포 때 닫히지 않은 손님 말은 답하지 않는다(§6).
- 대시보드에서 Slack 사람을 이름으로 찾아 허락하는 화면. 지금은 손님 코드와 id 로 허락한다.
- Slack 사람별 기억(개인 기억). 지금 개인 기억은 Discord 에만 있고, Slack 주인에게도 없다. 다음 RFC 로 둔다. 이 RFC 의 3차 리뷰가 찾은 것이 그 RFC 의 입력이다.
  - 개인 기억은 Discord 메시지 id 만 받는다(`keeper_memory_os_types.ml:425-429`, :702). 스냅숏은 사실 하나를 못 읽으면 그 Keeper 기억 전체를 못 읽는다(`keeper_memory_os_snapshot_codec.ml:73`). 되돌리기도 같은 이유로 막힌다.
  - 손님 근거를 개인 기억 예약에 미리 넣으면 예약 집합이 켜진다(`guarded`). 그러면 그 답의 Drop·Molt·Promote 와 working state 갱신까지 거절된다(`librarian_question_laws.ml:215-242`). 손님 근거는 따로 두고 정리를 새로 증명해야 한다.
  - 예약 단위는 턴 하나다. 주인 턴 중에 온 손님 attention 줄은 주인 단위에 들어간다. 단위가 말한 사람을 알아야 한다.
  - 근거를 비운 일반 쓰기(`from_units = []`)는 예약 검사를 지나간다(`librarian_answer.ml:293-305`).
  - Slack continuation 에는 메시지 ts 가 없다. 회상은 operation 의 `external_message_id` 같은 다른 출처를 써야 한다.

## 5. 순서

native stack 하나로 간다. 맨 위 PR 로 한 번에 병합한다.

| 층 | 내용 | 확인 |
|---|---|---|
| L0 | 이 RFC | 독립 리뷰 P0~P2 없음 |
| L1 | Rocq suite `slack_turn_admission`(§3.4)과 추출. 아직 부르는 곳은 없다 | `rocq-proofs` 통과, 정리 여섯 |
| L1b | 말한 사람 `Guest`(§3.2)와 주인공(§3.3), 턴 열기를 L1 함수로 바꾸기, `App_mention` 이름. 손님은 아직 큐에 오지 않는다. 개인 Keeper 의 `Run_guest_turn` 은 받을 턴 주인 갈래가 아직 없어 지금처럼 `Invocation_not_allowed` 로 거절한다 | 시험 2·9·13·14, 시험 3 의 운영 Keeper 쪽. 운영 Keeper 의 새 거절 둘(`Refused`, `Zone_unreadable`) 밖의 주인 턴은 지금과 같다 |
| L2a | 게이트웨이가 손님을 `admit ()` 로, 게이트웨이의 손님 갈래(`receive_guest`, `guest_received`, `guest_joined_thread`, `guest_or_ambient`) 지우기, 게이트 채널 자리의 팀, Fork 후보 빼기(§3.1), 새 턴 주인 갈래와 `Guest_turn` 요청(§3.4) | 시험 1·3(개인 Keeper 쪽)·4·5·6·8·10·11·12 |
| L2b | 손님 길 지우기(§3.7, 패치베이 손님 잭 줄 제외)와 옛 RFC·안내서·주석 고치기 | `type-check` 통과, 지운 모듈을 부르는 곳 0 |
| L3 | 패치베이 손님 잭 지우기(§3.7 의 패치베이 손님 잭 줄): Rocq 정리, 추출, GraphQL, 대시보드, `guest_walk` 둘, 예시 패치와 그 시험 갈래 | `rocq-proofs`·`dashboard` 검사 통과 |
| L4 | 등록할 때 이름 적기와 대시보드 목록(§3.5) | 시험 7, 대시보드 스크린샷 |

L2a 와 L2b 는 같은 스택에서 같이 병합한다. L2a 만 들어가면 손님 길이 닿지 않는 코드로 남는다.

게이트 채널 자리의 팀은 L2a 에서 바꾼다. L1b 에서 바꾸면 아직 남은 손님 runner 가 받은편지함 줄의 이벤트 팀으로 다시 판정한다. 그러면 Slack Connect 채널에서 게이트는 받고 runner 는 거절한다. L2a 에서는 손님 말이 큐로 가므로 두 번째 판정은 턴 시작 하나뿐이다.

## 6. 잴 것

시험(층마다 먼저 실패하는 것을 보고 고친다):
1. 손님 DM 한 줄이 채팅 operation 이 되고, 그 operation 에 👀 → ⏳ → ✅ 가 차례로 달린다.
2. 손님 턴 입력 머리줄이 `speaker=guest{…}` 이고 이름이 있다. 채널 첫 멘션(`App_mention`)에도 이름이 있다.
3. 개인 Keeper 와 운영 Keeper 에서 손님 턴의 주인공이 `Nobody`, 주인 턴의 주인공은 지금과 같다. 손님 턴을 실행기에 다시 넣기(재개·재시도) 전에 허락을 취소하면 거절된다.
4. 개인 Keeper 손님 턴이 남이 빌려준 런타임이면 `Runtime_lent` 로 거절되고, 도구 계정 읽기도 같은 규칙을 지킨다.
5. 큐에서 기다리는 사이 허락을 취소하면 운영 Keeper 와 개인 Keeper 모두 그 말로 턴을 열지 않고 ❌ 가 달린다. 계정 없는 설치의 운영 Keeper 턴과 Slack continuation 이 있는 자율 턴은 지금처럼 돈다.
6. `Mention_or_thread` 에서 손님이 Keeper 를 부른 스레드의 다음 답글(손님·주인)은 턴이 된다. 멘션 없는 채널 손님 글과 손님 이모지 반응은 턴도 주의 기록도 만들지 않는다.
7. 손님 코드로 등록하면 이름 기록에 그 사람 이름이 생기고, 목록 경로가 `display_name` 을 보낸다.
8. 답을 Slack 에 보내지 못한 손님 operation 에 ❌ 가 달린다.
9. 옛 `external` 줄과 새 `guest` 줄이 섞인 `canonical_turns` 를 읽는다. `Guest` 의 `to_json` → `of_json` 이 왕복한다.
10. 게이트가 손님으로 받은 말은 허락이 그대로면 턴 시작에서도 `Guest` 다. DM, 앱 Messages 탭, 채널 허락, 이벤트 팀이 게이트웨이 팀과 다른 채널을 모두 잰다.
11. 바쁜 Keeper 에게 온 손님 채널 말은 Fork 로 가지 않고 큐에서 기다린다.
12. 같은 손님의 말 둘은 한 턴으로 묶이고 둘 다 `guest` 다. 주인 말과 손님 말은 한 턴으로 묶이지 않는다.
13. 개인 Keeper 에 masc 사람 없이 온 Slack 밖 채널(Discord 등) 턴은 지금처럼 거절된다. 운영 Keeper 에서 계정 영역을 읽지 못하면 Slack 턴이 거절된다.
14. 손님 턴에서 입력 표시, 바깥 글 글쓴이(`slack_writer`), 직접 입력 출처 JSON, 저장되는 말한 사람이 모두 `guest` 이다. 요약의 「지금 하던 일」이 손님 요청을 사람 요청으로 센다.

운영 실측(배포 뒤, PR 본문에 남긴다):
- 손님 DM 에서 「안녕」: Keeper 가 손님 이름으로 답하고 👀⏳✅ 가 달린다.
- 채널 스레드에서 Keeper 를 부른 뒤 멘션 없는 손님 답글에 Keeper 가 답한다.
- 대시보드 손님 목록에 이름이 보인다.

운영자가 할 일:
- L2b 를 배포하기 전에 손님 잭(`out.guest_message`, `in.guest_reply`)을 쓰는 패치를 지운다. 손님 길이 사라지면 그 케이블은 울리지 않고, L3 뒤에는 읽히지 않는 패치가 된다.
- L2b 를 배포하기 전에 설치한 `runtime.toml` 의 `[slack_guests]` 표를 지운다. 지운 설정 줄의 키는 부팅 검사에서 모르는 키가 되어(`keeper_runtime_setting_registry.ml:257-259`) 남아 있으면 서버가 뜨지 않는다. L2b 는 changelog 의 Fresh-state 항목에 이 일을 적는다.
- 배포 전에 `<base>/.masc/keepers/*/slack-guests/inbox.jsonl` 에서 닫히지 않은 줄(`received` 뒤에 `answered`·`failed` 가 없는 줄)을 본다. 있으면 그 손님에게 다시 보내 달라고 알린다.
- 배포 뒤 `<base>/.masc/keepers/*/slack-guests/` 폴더를 지운다. 서버는 더 읽지 않는다.
- 손님 walk 는 임시 Keeper 이름 `slack-guest-<hex>`(`keeper_isolated_walk.ml:47`)로 공식 클라이언트를 돌렸다. 그 클라이언트가 서버 계정 홈에 남긴 세션 기록도 서버가 더 읽지 않으니 지운다.
- 손님을 받는 Keeper 의 내장 도구 등급을 본다(§3.8). 채널 허락은 그 채널 사람 모두가 그 도구를 쓰게 한다.
