---
rfc: "a-keeper-asks-in-discord-and-edits-its-own-post"
title: "Discord 에서 시작한 질문은 Discord 에 보이고 버튼으로 답하며, Keeper 는 자기가 올린 글을 고친다"
status: Draft
created: 2026-12-19
updated: 2026-12-19
author: claude
supersedes: []
superseded_by: null
related: ["a-keeper-asks-in-slack-and-a-button-answers", "discord-member-roster-and-person-link", "ask-answer-is-queued-before-it-is-recorded", "a-turn-that-read-others-text-asks-before-acting-outward", "every-keeper-input-lands-in-one-inbox"]
---

# Discord 에서 시작한 질문은 Discord 에 보이고 버튼으로 답하며, Keeper 는 자기가 올린 글을 고친다

- 코드 기준: main `166d1fca871`. 빌드와 실행은 하지 않았다.
- **정한 것**: 질문이 돌아갈 곳과 intake 규칙(D1), 질문을 올리는 주체와 모양(D2), 누가 누를 수 있나(D3), 누른 뒤 순서(D4), Keeper 가 자기 글을 고치는 도구(D5), 하지 않는 것(§4).
- **바뀌는 동작**: Discord 대화 턴에서 `masc_ask` 를 부르면 그 채널에 질문 메시지가 올라간다. trigger 를 거쳐 그 턴을 연 사람이 버튼으로 답한다. Keeper 는 자기가 올린 Discord 글 하나를 여러 턴에 걸쳐 고친다.
- **[확인 필요]**: 코드나 Discord 문서가 결정과 어긋나거나, 문서로 확인하지 못한 곳이다. §1 표, §3, §6 에 있다.

## 0. 요약

운영자가 Discord 채널에서 Keeper 에게 페이지 하나를 만들어 달라고 한다.
일은 여러 desk 를 거친다.
중간에 Keeper 가 「A 로 할까요, B 로 할까요?」를 `masc_ask` 로 묻는다.
지금 그 질문은 대시보드와 TUI 에만 보인다. 운영자는 Discord 를 떠나 답해야 한다.
진행 알림도 문제다. Keeper 가 단계마다 새 글을 올리면 채널이 진행 글로 덮인다.
이미 올린 글을 고치는 도구는 Keeper 에게 없다.

이 RFC 는 세 가지를 바꾼다.

1. Discord 턴에서 온 질문은 그 대화를 `continuation`(답을 돌려보낼 곳)으로 기록한다. 지금은 Slack 만 그렇게 한다.
2. masc 가 질문 기록을 읽어 그 채널에 질문 메시지를 올린다. 선택지는 버튼·셀렉트·모달이다. 누르면 대시보드 답과 같은 길(`Keeper_ask_answer_wake.answer`)로 기록된다.
3. Keeper 는 `keeper_surface_edit` 로 자기가 올린 Discord 글의 내용을 고친다.

질문 기록(ask store)이 권위다. Discord 메시지는 그 기록을 보여 주는 projection 이다.
꼴은 Slack RFC(`a-keeper-asks-in-slack-and-a-button-answers`)를 따른다.
다른 점은 둘이다. 누를 수 있는 사람(D3)과 3초 안의 첫 응답(D4)이다.

## 1. 지금 동작

질문과 답

- **[사실]** `continuation_of_ask` 는 턴의 채널이 Slack 일 때만 그 채널을 질문의 `continuation` 으로 남긴다. Discord 턴의 질문은 물은 Keeper 자신(`Keeper`)으로 남는다(`lib/mcp_tool_runtime_ask.ml:127-141`).
- **[사실]** 그 함수 위 주석이 이유를 적는다. Slack 답은 intake 가 그 대화만의 턴으로 깨운다. 다른 채널의 답은 채널 없는 일과 한 턴에 묶일 수 있고, 그 턴은 돌아갈 대화를 잃는다(`lib/mcp_tool_runtime_ask.ml:119-126`).
- **[사실]** intake 는 Slack 채널 줄만 따로 묶는다(`Slack_attention`, `Slack_approval`). Discord 채널 줄은 `Routed_attention` 이고, 채널 없는 일(`General_sources`)과 한 턴에 들어간다(`lib/keeper/keeper_heartbeat_stimulus_intake.ml:917-955`, `:957-986`).
- **[사실]** Slack 의 두 갈래는 턴을 혼자 쓴다(`exclusive`). 이 값이 `Keeper_fork_laws.intake_order` 에 들어간다(`lib/keeper/keeper_heartbeat_stimulus_intake.ml:1098-1109`).
- **[사실]** 승인 대체 조회도 Slack 만 따로 본다. 묶음에 Slack 줄이 있으면 다른 스레드의 승인을 대체 조회로 넣지 않는다(`lib/keeper/keeper_heartbeat_loop.ml:970-984`).
- **[사실]** 한 턴에 채널 없는 줄이 하나라도 있으면 그 턴은 돌아갈 대화가 없다(`lib/keeper/keeper_unified_turn.ml:94-126`).
- **[사실]** `Keeper_continuation_channel` 은 이미 Discord 좌표를 담는다. guild, channel, parent, thread, 답할 메시지, 글쓴이다(`lib/keeper_runtime/keeper_continuation_channel.mli:19-26`).
- **[사실]** trigger 를 통과한 Discord 메시지가 그 값을 만든다. `user_id` 는 그 메시지를 쓴 사람이다(`lib/server/server_discord_in_process_gateway.ml:140-186`).
- **[사실]** Wake 줄도 같은 꼴의 값을 만든다. 그 `user_id` 는 trigger 를 거치지 않은 메시지의 글쓴이다(`lib/server/server_discord_in_process_gateway.ml:1116-1137`).
- **[사실]** Discord 채팅 턴은 메시지 하나에서 온다. 채팅 작업은 route 가 같을 때만 묶이고, Discord route 는 답할 메시지 id 와 글쓴이까지 비교한다(`lib/keeper/keeper_chat_operation_batch.ml:12-17`, `lib/keeper_runtime/keeper_continuation_channel.ml:281-300`).
- **[사실]** 답으로 깬 턴의 `[Reply delivery]` 는 Discord origin 이면 `keeper_surface_post` 의 `discord` 로 답하라고 말한다(`lib/keeper/keeper_wake_reply_delivery.ml:10-22`).
- **[사실]** 질문 글을 올리는 길은 Slack 에만 있다. `post_args` 는 Slack 이 아니면 `None` 이다(`lib/keeper/keeper_ask_slack_message.ml:26-45`).
- **[사실]** 그 길은 `keeper_surface_post` 와 같은 보내기 함수와 같은 Gate 를 거친다(`lib/keeper/keeper_tool_in_process_runtime.ml:3654-3669`). 그래서 승인 입력도 Keeper 글과 같은 꼴이다(`lib/keeper/keeper_connector_post_replay.ml:216-262`).
- **[사실]** 질문 하나는 `Single` 또는 `Multi` 다. 모든 질문은 글 답(`Wrote`)도 받는다(`lib/keeper/keeper_ask.mli:43-51`).
- **[사실]** 답은 묶음의 질문 전부에 하나씩 있어야 기록된다(`lib/keeper/keeper_ask.mli:149-157`). 누름 하나로는 질문 둘 이상인 묶음에 답할 수 없다.
- **[사실]** 먼저 기록된 답이 이긴다(`lib/keeper/keeper_ask.mli:205-209`). 늦은 쪽은 `Already_answered` 로 먼저 온 답을 받는다(`lib/keeper/keeper_ask_store.mli:16-33`).
- **[사실]** 답을 기록하는 곳은 대시보드 HTTP 길 하나다. `Private_mutate` 권한을 보고, 답한 사람을 `Surface_ref.Dashboard` 로 적는다(`lib/server/server_routes_http_keeper_asks.ml:120-136`).
- **[사실]** `Keeper_ask_answer_wake.answer` 문서는 「운영자의 답」을 기록한다고 적는다(`lib/keeper/keeper_ask_answer_wake.mli:21`). 답한 사람은 `responder` 인자가 정한다.
- **[사실]** 답한 사람의 `surface` 칸은 이미 Discord 좌표를 담을 수 있다(`lib/keeper/surface_ref.mli:19-25`).
- **[사실]** Person Keeper 는 답으로 깬 자율 턴을 열지 못한다(`lib/keeper/keeper_agent_run.ml:450-472`).

Discord 받기와 보내기

- **[사실]** gateway 는 READY, MESSAGE_CREATE, MESSAGE_REACTION_ADD, THREAD_*, GUILD_CREATE 만 읽는다. 나머지는 `Ignored` 다(`lib/gate/discord_gateway_state.ml:887-896`). `lib/`·`bin/` 에 INTERACTION_CREATE 를 읽는 곳이 없다.
- **[사실]** gateway 가 요청하는 intent 는 여섯이다. `GUILD_MEMBERS` 는 없다(`lib/server/server_discord_in_process_gateway.ml:7-14`).
- **[사실]** 메시지가 턴을 여는지는 trigger 정책이 정한다. `Mention_only`, `Mention_or_thread`, `User_only of string`, `All` 이다(`lib/gate/discord_gateway_state.mli:339-344`, `lib/gate/discord_gateway_state.ml:926-937`).
- **[사실]** trigger 를 통과한 메시지만 채팅 작업이 된다. 통과하지 못한 메시지는 binding 에 따라 버리거나(Ignore), 기록만 하거나(Passive), Wake 줄로 깨운다(`lib/server/server_discord_in_process_gateway.ml:1289-1337`).
- **[사실]** 받은 이벤트는 Keeper 마다 있는 FIFO 줄(`Connector_ingress_lane`)에 넣고, 들어온 차례로 돌린다(`lib/server/server_discord_in_process_gateway.ml:1227-1236`, `:1624-1640`).
- **[사실]** REST 보내기는 글·답할 메시지·멘션만 싣는다. components 칸이 없다(`lib/gate/discord_rest_client.mli:96-125`). interaction 응답(callback)과 followup 함수도 없다.
- **[사실]** REST 고치기는 `content` 하나만 보낸다(`lib/gate/discord_rest_client.ml:543-556`). 2000자를 넘으면 말없이 자른다(`lib/gate/discord_rest_client.mli:127-143`).
- **[사실]** REST 실패는 408 을 뺀 4xx 만 효과 전 거절이다. 408 과 그 밖은 결과를 모른다(`lib/gate/discord_rest_client.ml:32-36`).
- **[사실]** Discord 턴의 답 글은 도구 승인 요청을 버린다. 채널에는 승인할 사람이 없다고 본다(`lib/keeper/keeper_chat_discord.ml:646-658`). Slack 은 승인 버튼을 올리고 누른 사람을 판정한다(`lib/gate/slack_tool_approval.mli:127`, `lib/server/server_slack_in_process_gateway.ml:1316`).
- **[사실]** Keeper 도구에는 Discord 에 버튼을 보내는 길이 없다. `keeper_surface_post` 의 `blocks` 는 Slack 전용이다(`lib/keeper/keeper_surface_post.mli:155-162`). Discord 보내기 함수에는 components 가 없다(위).
- **[사실]** 승인 뒤 다시 보내는 parser 는 Discord 글에서 정해진 칸만 받는다. components 칸은 없다(`lib/keeper/keeper_connector_post_replay.ml:188-215`).
- **[사실]** Slack 은 Keeper 가 쓴 블록에서 질문 버튼 `action_id` 를 찾으면 글 전체를 거절한다(`lib/keeper/keeper_surface_post.ml:380-391`, `lib/gate/slack_ask_choice.mli:1-26`).

Keeper 가 올린 글

- **[사실]** `keeper_surface_post` 의 Discord 길은 Discord 가 돌려준 message id 를 도구 결과에 싣는다(`lib/keeper/keeper_tool_in_process_runtime.ml:1875-1892`, `lib/keeper/keeper_surface_post.ml:808-815`).
- **[사실]** 같은 길이 대화 기록에 적는 줄에는 그 id 가 없다. `append_assistant_message_result` 에 id 칸이 없다(`lib/keeper/keeper_tool_in_process_runtime.ml:1790-1808`, `lib/keeper/keeper_chat_store.mli:448-460`).
- **[사실]** 대화 기록 줄에는 `external_message_id` 칸이 있다. 문서는 받은 user 줄에만 쓴다고 적는다(`lib/keeper/keeper_chat_store.mli:235`, `:391-392`). `keeper_surface_read` 는 그 칸을 줄마다 결과에 싣는다(`lib/keeper/keeper_surface_read.ml:87`).
- **[사실]** 도구 결과는 tool-call 기록에도 남는다. 그 기록은 디버깅용이고, 길면 자른다(`lib/keeper_tool_call_log.mli:1-13`).
- **[사실]** 외부 활동 기록의 `Posted_message` 는 대화 기록 줄 id 를 가리킨다. 그 기록은 일의 근거가 아니라고 적는다(`lib/external_activity.mli:1-5`, `:55-65`).
- **[사실]** RFC `a-turn-that-read-others-text-asks-before-acting-outward` 가 「보낸 글 기록」을 계획한다. Keeper 가 Slack·Discord 로 보낸 글을 그 기록으로 가린다(그 RFC §3.5, 층 3). 코드에는 아직 없다.
- **[사실]** 긴 글은 여러 메시지로 나뉜다. 돌려주는 id 는 마지막 조각이다(`lib/gate/channel_gate_discord_state.ml:711-735`).
- **[사실]** 모든 Keeper 는 봇 토큰 하나를 같이 쓴다(`lib/config/env_config_discord.ml:59-63`). Discord 가 보기에 모든 Keeper 글의 글쓴이는 같은 봇이다.

글 승인

- **[사실]** 지금 Keeper 의 연결 서비스 글을 막는 것은 Gate 의 `connector_post` 연산이다(`lib/keeper/keeper_tool_in_process_runtime.ml:1221-1241`, `lib/keeper/keeper_gate_types.ml:32`).
- **[사실]** 밖으로 나가는 일 판정은 글이 턴이 온 대화로 가면 `Answers_here`, 아니면 `Posts_elsewhere` 로 나눈다(`lib/keeper/keeper_tool_effect.ml:102-128`). `Answers_here` 는 묻지 않는다(`lib/outside_text_laws/outside_text_laws.ml:336-344`, `:598-617`).
- **[사실]** 이 판정은 아직 런타임에 붙지 않았다. `Keeper_tool_effect` 를 부르는 곳은 `test/test_keeper_tool_effect.ml` 뿐이다. 위 RFC 층 5 에서 붙는다.
- **[사실]** `ask_effect` 문서는 Discord 턴의 질문이 Keeper 자신의 질문 줄로 간다고 적는다(`lib/keeper/keeper_tool_effect.mli:58-65`).

Discord 문서(2026-12-19 읽음):

| 항목 | 값 | 출처 |
|---|---|---|
| interaction 받는 길 | 기본은 Gateway. Interactions Endpoint URL 을 넣으면 HTTP 로 받는다. 두 길은 서로 배타다 | [Interactions Overview](https://docs.discord.com/developers/interactions/overview) |
| `INTERACTION_CREATE` | 사용자가 Application Command 나 Message Component 를 쓰면 온다. 안쪽은 Interaction 객체 | [Gateway Events](https://docs.discord.com/developers/events/gateway-events) |
| intent | `INTERACTION_CREATE` 는 어느 intent 에도 없다. 목록에 없는 이벤트는 늘 온다 | [Gateway](https://docs.discord.com/developers/events/gateway) |
| interaction 종류 | `MESSAGE_COMPONENT` = 3, `MODAL_SUBMIT` = 5 | [Receiving and Responding](https://docs.discord.com/developers/interactions/receiving-and-responding) |
| 응답 종류 | `CHANNEL_MESSAGE_WITH_SOURCE` = 4. `DEFERRED_UPDATE_MESSAGE` = 6, 컴포넌트·모달 제출에만, 로딩 표시 없음. `UPDATE_MESSAGE` = 7. `MODAL` = 9, `MODAL_SUBMIT`·`PING` 에는 못 씀 | 같은 곳 |
| 기한 | 첫 응답은 받은 뒤 3초 안. token 은 15분 동안 쓴다 | 같은 곳 |
| 나만 보이는 글 | flag `1 << 6`(64). followup 에도 쓴다 | 같은 곳 |
| 주소 | 응답 `POST /interactions/{id}/{token}/callback`. 원래 응답 고치기 `PATCH /webhooks/{application.id}/{token}/messages/@original`. followup `POST /webhooks/{application.id}/{token}` | 같은 곳 |
| 응답 인증 | 보통 HTTP API 와 같은 헤더라고만 쓴다. 예시 요청에는 Authorization 이 없다. **[확인 필요]** | 같은 곳 |
| interaction 칸 | `application_id`, `channel_id`, `guild_id`, `member`(서버), `user`(DM), `message`(컴포넌트가 붙은 메시지), `data.custom_id`, `data.component_type`, `data.values`(셀렉트), `token` | 같은 곳 |
| Action Row | 버튼 5개까지, 또는 셀렉트 하나 | [Component Reference](https://docs.discord.com/developers/components/reference) |
| 메시지당 Action Row | 공식 문서에서 수를 찾지 못했다. discord.js 같은 라이브러리는 5줄로 둔다. **[확인 필요]** | 같은 곳 |
| `IS_COMPONENTS_V2` | 컴포넌트 40개까지. 대신 `content` 와 embed 를 못 쓴다. 옛 방식은 없애지 않는다 | [Components Overview](https://docs.discord.com/developers/components/overview), [Using Message Components](https://docs.discord.com/developers/components/using-message-components) |
| `custom_id` | 1~100자. 한 메시지 안에서 겹치면 안 된다 | Component Reference |
| 버튼 | 글자 80자. link 가 아닌 버튼은 `custom_id` 가 있어야 한다 | 같은 곳 |
| String Select | 선택지 25개. `min_values`·`max_values` 는 25까지. 선택지 label·value 는 100자 | 같은 곳 |
| 모달 | 제목 45자, `custom_id` 100자, 컴포넌트 1~5개. Text Input 은 모달의 Label 안에만 둔다. Label 45자, 입력 4000자 | Component Reference, Receiving and Responding |
| 메시지 고치기 | `PATCH /channels/{channel.id}/messages/{message.id}`. `content`·`embeds`·`flags`·`components` 는 글쓴이만 고친다. 글은 2000자. `allowed_mentions` 를 받는다 | [Message](https://docs.discord.com/developers/resources/message) |
| 버튼 지우기 | 빈 `components` 로 지운다는 문장은 없다. **[확인 필요]** | 같은 곳 |

확신: 표의 값은 원문 문장으로 확인했다(High). **[확인 필요]** 세 줄은 L2 에서 실제 Discord 로 잰다(§5).

## 2. 무엇이 안 되나

- Discord 에서 받은 질문에 Discord 에서 답할 수 없다. 질문 자체가 Discord 에 보이지 않는다.
- 대시보드에서 답해도 Keeper 는 Discord 로 돌아오지 않는다. 깬 턴은 물은 Keeper 의 일로 돈다(§1).
- 여러 desk 를 거치는 일에서 진행을 알리려면 단계마다 새 글을 올려야 한다. 올린 글을 고칠 수 없다.

## 3. 결정

### D1. Discord 턴의 질문은 그 Discord 대화로 돌아간다

- `masc_ask` 를 Discord 턴에서 부르면, 그 턴의 `continuation` 을 질문 기록에 그대로 적는다.
  - guild, channel, parent, thread, 답할 메시지(`reply_to_message_id`), 글쓴이(`user_id`)다.
  - 지금은 그 자리에 `Keeper` 를 적는다(§1). `continuation_of_ask` 에 Discord 갈래를 더하고, 위 주석도 고친다.
- 답으로 깬 턴의 `[Reply delivery]` 가 그 채널을 가리킨다. Keeper 는 `keeper_surface_post` 의 `discord` 로 이어 말한다. 대시보드에서 답해도 같다.
- `ask_effect` 문서의 Discord 문장을 고친다. Discord 턴의 질문은 그 대화로 가므로 `Answers_here` 다.
- `continuation` 은 문서 뜻 그대로 쓴다. 답을 돌려보낼 곳만 말한다. 누가 답할 수 있는지는 D3 의 `discord_origin` 이 말한다.

intake 규칙

D1 만으로는 답이 Discord 로 돌아오지 않는다.
intake 는 Discord 줄을 채널 없는 일과 한 턴에 묶는다. 그 턴은 돌아갈 대화가 없다(§1).
`continuation_of_ask` 위 주석이 바로 이 이유로 Discord 를 뺐다.

- **[결정]** Discord 줄은 같은 종류의 Slack 줄이 지금 받는 갈래를 그대로 받는다. 종류마다 같다.
- 두 번째 목록을 두지 않는다. Slack 갈래를 「연결 서비스 대화」 갈래 하나로 바꾸고 Discord 를 같이 넣는다.
  - `place_of` 가 `Slack _` 와 `Discord _` 를 한 갈래로 받는다(`lib/keeper/keeper_heartbeat_stimulus_intake.ml`).
  - `Slack_attention`·`Slack_approval` 은 `Conversation_attention`·`Conversation_approval` 이 된다. 이름만 바뀌고 묶는 규칙은 그대로다.
  - 대화 줄은 `same_conversation`, 승인 줄은 `same_route` 로 묶는다(`:957-986`).
  - Discord 의 `same_conversation` 은 채널 id 를 비교한다(`lib/keeper_runtime/keeper_continuation_channel.ml:363-365`). Discord 스레드는 그 자체가 채널이라 스레드마다 따로 묶인다.

| 줄 종류 | 지금 Discord | 바뀐 뒤 Discord(= 지금 Slack) |
|---|---|---|
| `Connector_attention`(Wake 줄) | `Routed_attention`. 채널 없는 일과 한 턴 | `Conversation_attention` |
| `Ask_answered` | Discord 질문이 없다(§1) | `Conversation_attention` |
| `Check_run_finished` | `Routed_attention` | `Conversation_attention` |
| `Tool_result_ready`(채널이 있는 것) | `Routed_attention` | `Conversation_attention` |
| `Hitl_resolved`(승인 결과) | `Routed_attention` | `Conversation_approval`. `same_route` 로 묶는다 |
| `Schedule_due`(결과 보낼 곳 있음), `Fork_completed` | `Scheduled_delivery`, `Fork_delivery` | 그대로. Slack 도 이 갈래다 |

- 다른 대화(대시보드 스레드 등)에서 물은 승인 결과도 `Conversation_approval` 이다. Gate 는 검토받은 호출을 물은 경로에서만 통과시킨다(`Keeper_gate.decide_review`). 채널 없는 일과 한 턴에 묶이면 그 턴은 물은 경로에서 돌지 않는다. 그 밖의 줄은 그대로다. 규칙은 `proofs/keeper_scheduling` 의 `Turn_rows` 에 있다.
- 승인 결과는 Slack 의 `same_route` 를 그대로 따른다.
  - 승인 뒤 다시 도는 턴은 처음 보낸 사람의 대화를 잇는다.
  - 보낸 사람이 다른 승인 둘을 한 턴에 넣으면, 한 사람에게 갈 답이 다른 사람 스레드로 간다.
  - Discord 의 `same_route` 는 답할 메시지와 글쓴이까지 비교한다(§1). Slack 이 보낸 사람과 배달 binding 을 보는 것과 같은 깊이다.
- 승인 대체 조회도 Slack 과 같게 한다.
  - 지금은 묶음에 Slack 줄이 있으면 다른 스레드의 승인을 넣지 않는다(§1). 판정 함수 `slack` 이 Slack 과 Discord 를 함께 본다.
  - 법 `allow_peek` 는 그대로다(`proofs/keeper_fork/KeeperForkLaws.v:792-793`). 증명은 그 판정을 변수로 받는다(`proofs/keeper_fork/Composition.v:614`). 넣는 판정만 넓어진다.
  - 증명과 뽑은 코드의 `slack_batch`·`in_slack` 이름은 뜻에 맞게 바꾼다.
- `exclusive` 가 새 두 갈래를 덮는다(`lib/keeper/keeper_heartbeat_stimulus_intake.ml:1098-1100`).
  - 그래서 `intake_order` 의 `exclusive` 가 Discord 대화 묶음에서도 참이다(`lib/keeper_scheduling_laws/keeper_fork_laws.ml:358-368`).
  - 결과: Reactive 가 꺼진 Keeper 에서, 재개도 주기 경계의 자발 턴도 아니면 예약 줄과 이월 줄이 앞에 선다(`blocked`, `duty_first`).
  - Slack 대화 묶음은 지금 그렇게 돈다. 바뀐 뒤에는 Discord 대화 묶음도 Reactive 가 꺼진 Keeper 의 예약 일을 막지 않는다.
- 입력함 RFC(`every-keeper-input-lands-in-one-inbox`)를 기다리지 않는다. 그 RFC 는 들어올 때가 정해지지 않았다.
  - 입력함 층 4·5 뒤에는 건마다 제 `reply_to` 로 답한다.
  - 그때 `masc_ask` 는 턴의 `continuation` 대신 그 질문이 묶인 건의 `reply_to` 를 읽는다. 묶는 방법은 입력함 층 4 가 정한다.
  - 그러면 이 갈래 바꾸기는 입력함 규칙에 흡수된다.

### D2. masc 가 질문 기록을 읽어 Discord 에 올린다

- 질문을 기록한 직후, `continuation` 이 Discord 면 masc 가 그 채널(스레드)에 질문 메시지를 올린다.
  - 질문을 낳은 메시지에 답글로 단다(`continuation.reply_to_message_id`).
  - 올리는 주체는 masc 다. 메시지는 기록에서 만든다. Keeper 가 쓴 글이나 버튼을 쓰지 않는다.
  - 질문 글은 Keeper 글이 아니다. Keeper 는 이 글을 고치지 못한다(D5).
- 올리는 길은 Slack 질문과 같다. `keeper_surface_post` 의 보내기 함수와 Gate 를 거친다.
  - 대상이 질문의 `continuation` 이므로 판정은 `Answers_here` 다(`post_effect`). 판정 훅이 붙어도 묻지 않는다.
  - Gate 를 건너뛰지 않는다. 건너뛰면 wake 턴의 Keeper 가 승인 없이 Discord 에 말하는 길이 생긴다.
  - Gate 가 모든 글을 승인으로 돌리는 설정이면 질문 글도 승인 뒤에 나간다. 버튼까지 승인 입력에 담는다. 승인 뒤에 다시 만들지 않는다.
- 승인 입력은 Keeper 글과 다른 「질문 글」 꼴이다. L1 부터 이 꼴로 낸다.
  - L1 은 `ask_id` 와 글을 싣는다. L2 가 components 를 더한다.
  - Slack 질문 글은 Keeper 글과 같은 꼴로 승인된다(§1). Discord 는 출처를 가려야 해서 꼴을 나눈다(D5).
  - 이 꼴의 꼬리표는 masc 질문 길만 붙인다. Keeper 도구 인자에 그 칸이 오면 거절한다.
  - 승인 뒤 다시 보내는 parser 가 L1 부터 이 꼴을 따로 읽는다(§1 의 `keeper_connector_post_replay.ml:188-215` 옆). 그래서 승인 뒤 나간 질문 글은 처음부터 출처가 `Ask_projection` 이다. L3 의 보낸 글 기록은 그 출처를 그대로 적는다.
  - L2 부터 components 는 D4 의 `press` 함수와 같은 `custom_id` 규칙으로 다시 읽고, 모르는 꼴은 거절한다.
- 올리기에 실패해도 질문은 기록된 채로 남는다.
  - 도구 결과의 `discord_post` 에 `posted`, `waiting_for_approval`, `not_posted`, `unconfirmed` 중 하나를 싣는다.
  - Slack 의 `slack_post` 와 같은 넷이다(`lib/keeper/keeper_ask_slack_message.mli:15-18`).
- 버튼은 Keeper 도구 인자로 들어가지 않는다.
  - masc 가 기록에서 만든 typed 값으로만 보내기 함수에 넘긴다.
  - `keeper_surface_post` 가 Discord 에 components 를 받지 않는 지금 상태를 지킨다.
- 메시지 모양은 아래 표다. 닫힌 합타입이고, 위에서부터 처음 맞는 줄을 쓴다.
- 첫 세 줄은 두 조건을 함께 채울 때만 쓴다.
  - 기록의 `discord_origin` 이 `Triggered_by` 다(D3).
  - 물은 Keeper 가 Person Keeper 가 아니다.

| 조건 | Discord 메시지 | 층 |
|---|---|---|
| 질문 1개, `Single`, 선택지 1~25개(`Free_text_allowed` 면 1~20개), 모든 라벨이 80자 이하이고 서로 다르다, 정리 뒤 글이 2000자 이하 | 질문 글과 선택지마다 버튼 하나. 한 줄에 5개. `Free_text_allowed` 면 「글로 답하기」 버튼 한 줄을 더한다 | L2 |
| 질문 1개, `Multi`, 선택지 1~25개, 모든 라벨이 100자 이하이고 서로 다르다, 정리 뒤 글이 2000자 이하 | 질문 글과 String Select 하나. `min_values` 1, `max_values` 선택지 수. `Free_text_allowed` 면 「글로 답하기」 버튼 한 줄 | L2 |
| 질문 1개, 선택지 없음(글만 받는다), 정리 뒤 글이 2000자 이하 | 질문 글과 「글로 답하기」 버튼 | L2 |
| 그 밖. `Not_triggered`, Person Keeper, 질문 여러 개, 줄이 모자람, 긴 라벨, 같은 라벨, 긴 글. L1 에서는 모든 질문 | 질문 글과 「대시보드에서 답해 주세요」 한 줄. 버튼 없음 | L1 |

- 25개, 80자, 100자, 한 줄 5개는 Discord 상한이다. masc 가 정한 수가 아니다.
- **[확인 필요]** 메시지당 5줄은 공식 문서 문장을 찾지 못했다. 첫째 줄의 20·25개가 이 수에 기댄다. L2 에서 6줄 메시지를 보내 응답을 잰다.
- 「정리 뒤 글」은 D4 가 고친 뒤의 가장 긴 글이다.
  - 질문 글에 가장 긴 정리 줄을 더한 길이다. 가장 긴 정리 줄은 누를 사람 멘션과, 한 번에 고를 수 있는 라벨 전부를 담는다.
  - 둘 다 올릴 때 안다. 그래서 정리할 때 2000자를 넘지 않는다. 넘을 질문은 넷째 줄로 보낸다.
- 긴 라벨은 자르지 않는다. 자르면 사람이 본 글자와 기록이 달라진다. 넷째 줄로 보낸다.
- 같은 라벨 둘은 사람이 가려 누를 수 없다. 넷째 줄로 보낸다.
- 질문 여러 개는 넷째 줄이다. 답은 묶음의 질문 전부에 한꺼번에 있어야 기록된다(§1).
- Person Keeper 질문은 넷째 줄이다.
  - Person Keeper 는 답으로 깬 턴을 열지 못한다(§1). 버튼으로 답해도 Keeper 가 Discord 에서 이어 말하지 않는다.
  - Slack RFC 도 같게 정했다(그 RFC D2).
- 일정으로 깬 턴의 origin 이 Discord 면 질문은 그 채널에 글로만 올라간다(넷째 줄, `Not_triggered`).
  - 사람이 그 대화를 이미 떠났을 수 있다. 그래도 D1·D2 를 그대로 따른다. Slack RFC 와 같다(그 RFC §6).
  - 쓰임을 본 뒤 다시 본다.
- 「글로 답하기」 버튼은 Keeper 가 글을 청했을 때(`Free_text_allowed`)만 단다.
  - `Choices_only` 질문도 글 답을 받는다(§1). 그 질문에는 「글로 답하려면 대시보드에서 답해 주세요」 한 줄을 붙인다.
- 질문 본문은 Slack 질문 글과 같은 꼴이다(`lib/keeper/keeper_ask_slack_message.ml:1-24`). 버튼이 있으면 첫 줄 안내만 다르다.
- 멘션은 보내기처럼 모두 막는다.
- `custom_id` 는 masc 가 쓴다. 꼬리표는 넷이고 서로 다르다. D4 의 `press` 함수 하나가 (interaction 종류, `custom_id`) 쌍으로 읽는다.
  - 선택 버튼: `masc_ask_choice:<ask_id>:<n>`. n 은 기록된 선택지의 자리다. 1부터 센다.
  - 셀렉트: `masc_ask_select:<ask_id>`. 각 선택지의 `value` 는 그 자리 n 이다.
  - 글 버튼: `masc_ask_write:<ask_id>:<user_id>`. `user_id` 는 `Triggered_by` 의 값이다. 쓰는 이유는 D4 2번이다.
  - 모달: `masc_ask_modal:<ask_id>`.
  - 가장 긴 것은 글 버튼이다. 꼬리표 14자, `:` 둘, `ask_id` 19자, 사용자 id 20자 이하다.
  - `ask_id` 는 `ask` 와 hex 16자다(`lib/mcp_tool_runtime_ask.ml:186`). Discord 사용자 id 는 64비트 정수라 20자리를 넘지 않는다. 합해 55자 이하로 100자 안에 든다.
- 질문 글의 message id 는 L3 부터 보낸 글 기록에 남는다. 출처는 `Ask_projection` 이다(D5).
  - 누를 때 확인(D4)은 이 기록에 기대지 않는다. 그래서 L2 가 L3 보다 먼저 서도 된다.

### D3. 누를 수 있는 사람은 trigger 를 거쳐 그 턴을 연 Discord 사용자 하나다

- 누를 수 있는 사람은 턴의 origin 으로 정한다. `continuation.user_id` 만으로 정하지 않는다.
  - Wake 줄도 `continuation` 에 글쓴이를 적는다(§1). 그 사람은 Keeper 를 부르지 않았다.
  - `user_id` 만 보면 Keeper 를 부르지 않은 사람이 답하게 된다.
- origin 은 닫힌 합이다. 이름은 `Discord_ask_origin.t` 로 둔다.

| 값 | 뜻 | 질문 글 |
|---|---|---|
| `Triggered_by of string` | 턴을 연 Discord 채팅 작업이 trigger 를 통과했다. 값은 그 글쓴이의 Discord 사용자 id | D2 표의 첫 세 줄을 쓸 수 있다 |
| `Not_triggered` | 이벤트 큐로 깬 턴이다. Wake 줄, 예약, 도구 결과, 승인 결과, 답, fork 결과다 | 넷째 줄 |

- 값은 턴을 만들 때 typed 사실로 정한다.
  - Discord 채팅 작업 턴은 `Triggered_by` 다. 값은 그 묶음 route 의 글쓴이다.
  - Discord 채팅 작업은 trigger 를 통과한 메시지만 만든다(§1). 통과하지 못한 메시지는 Ignore·Passive·Wake 갈래로 간다.
  - 채팅 묶음은 route 가 같아야 묶이고, Discord route 는 글쓴이까지 비교한다(§1). 그래서 묶음의 글쓴이는 늘 하나다.
  - 이벤트 큐로 깬 턴은 모두 `Not_triggered` 다.
  - 입력함 층 5 가 글쓴이가 다른 건을 한 턴에 묶게 되면, 그 층이 갈래를 더할 수 있다. 지금은 그런 턴이 없어 갈래를 두지 않는다.
- trigger 는 binding 이나 연결 서비스의 정책이다. `Mention_only`, `Mention_or_thread`, `User_only of string`, `All` 이다(§1).
  - 통과했다는 것은 그 사람이 Keeper 를 불렀다는 뜻이다.
  - 부르는 길은 멘션, 봇 글에 핑 답장, 스레드 안 글, 운영자가 정한 사람(`User_only`)이다. `All` 이면 봇이 아닌 누구나 부른다.
- `masc_ask` 는 `continuation` 이 Discord 면 origin 을 질문 기록의 새 칸 `discord_origin` 에 적는다.
  - `Keeper_ask.ask` 가 둘을 함께 받는다. Discord `continuation` 에 칸이 없거나, 다른 `continuation` 에 칸이 있으면 기록하지 않고 거절한다.
  - 새 칸이 필요한 이유: 누가 답할 수 있는지는 답의 권위다. 그 권위는 질문 기록이 지닌다. Discord 메시지는 projection 이라 권위를 지니지 않는다.
  - 글 버튼 `custom_id` 에 옮긴 `user_id` 는 모달을 열지 정하는 데만 쓴다. 답을 기록할지는 늘 기록의 칸으로 정한다(D4 2·3번).
- 누른 사람의 Discord 사용자 id 가 `Triggered_by` 의 값과 같아야 한다.
  - 서버에서는 `member.user.id`, DM 에서는 `user.id` 를 본다.
- 다른 사람이 누르면 그 사람에게만 거절을 보인다. 메시지와 질문은 그대로 둔다.
- 이유는 셋이다.
  - 그 사람이 Keeper 를 불렀고, Keeper 는 그 사람에게 되묻는다. 답은 그 사람이 채널에 한 번 더 쓴 글과 같은 무게다. 그 사람은 지금도 trigger 를 거쳐 Keeper 에게 말할 수 있다. 버튼이 새 권한을 주지 않는다.
  - 여럿이 보는 채널에서 다른 사람이 답하면 남의 대화를 가로챈다.
  - Discord 에서 masc 가 아는 사람 사실은 둘이다. 메시지를 쓴 사용자 id 와, 그 메시지가 trigger 를 통과했는지다.
  - `User_only` 정책이면 운영자가 정한 한 사람만 통과한다. 다른 정책은 그 사람이 누구인지 말하지 않는다.
  - Slack 은 계정 연결로 운영자를 판정한다(`authorize_actor`). Discord 에는 그 연결이 없다.
- 사람 연결(인물), `GUILD_MEMBERS` intent, 역할 확인은 쓰지 않는다.
  - 구성원 명부 RFC 가 인물 연결을 미뤘다(`docs/rfc/RFC-discord-member-roster-and-person-link.md` §3.1, 2026-12-02 결정). 명부 저장과 `GUILD_MEMBERS` 도 하지 않기로 했다(같은 문서 §2, §4). 이 RFC 는 그 미룸을 지킨다.
- 답은 운영자의 결정으로 적지 않는다.
  - 답한 사람은 `{ surface = Discord {...}; actor_id = Some <Discord user id>; display_name = None }` 이다.
  - Keeper 는 누가 답했는지 본다.
- 대시보드는 언제나 답하는 길이다. 운영자는 origin 과 상관없이 대시보드에서 답한다. 넷째 줄 질문도 대시보드에서 답한다.
- `masc_ask` 설명(`config/tools/masc_ask.toml`)을 L1 에서 고친다. 지금은 Slack 문장만 있다. 그 문장 뒤에 아래를 더한다.

  L1:

  ```text
  Asked in a Discord conversation, masc posts the question in that channel, where everyone in it can read it: do not post it again. `discord_post` in the result says whether it was. The operator answers on the dashboard, and the woken turn continues in that channel.
  ```

  이 문장은 Person Keeper 가 아닌 Keeper 의 질문을 말한다. Person Keeper 의 질문은 넷째 줄(글만)이고, 답으로 깬 턴이 열리지 않는다(§1, D2).

  L2 는 마지막 문장을 아래로 바꾼다.

  ```text
  The answer comes from the person whose message opened this turn, through buttons on that post when it has them, or from the operator on the dashboard. The woken turn continues in that channel.
  ```

### D4. 누른 뒤 순서

1. **받는다.** gateway 가 `INTERACTION_CREATE` 를 읽는다. intent 를 더하지 않는다(§1 표).
   - (interaction 종류, `custom_id`) 쌍을 닫힌 함수 `press` 하나로 읽는다.

   | 종류 | `custom_id` | `press` 값 |
   |---|---|---|
   | `MESSAGE_COMPONENT`, 버튼 | `masc_ask_choice:<ask_id>:<n>` | `Choose { ask_id; n }` |
   | `MESSAGE_COMPONENT`, String Select | `masc_ask_select:<ask_id>` | `Select { ask_id; ns }`. `ns` 는 `data.values` |
   | `MESSAGE_COMPONENT`, 버튼 | `masc_ask_write:<ask_id>:<user_id>` | `Open_text { ask_id; user_id }` |
   | `MODAL_SUBMIT` | `masc_ask_modal:<ask_id>` | `Submit_text { ask_id; text }`. `text` 는 Text Input 값 |

   - 그 밖의 쌍은 모두 거절한다. 모달 꼬리표가 버튼으로 오거나, 버튼 꼬리표가 모달 제출로 오면 거절이다.
   - 다른 interaction 종류는 지금처럼 `Ignored` 다.
2. **3초 안에 첫 응답을 보낸다.**
   - 첫 응답은 gateway 읽기 fiber 밖에서 보낸다. 읽기 fiber 는 interaction 을 새 fiber 에 넘기고 다음 이벤트를 읽는다. 응답 HTTP 요청을 기다리지 않는다. 기다리면 그 사이 다른 이벤트가 밀린다.
   - 첫 응답 앞에서 저장소를 읽지 않는다. Keeper 줄(`Connector_ingress_lane`) 뒤에 세우지 않는다. 그 줄의 일은 앞선 메시지가 끝나야 돈다.
   - `Choose`, `Select`, `Submit_text` 는 `DEFERRED_UPDATE_MESSAGE`(6)다.
   - `Open_text` 는 다르다. 누른 사람이 `user_id` 와 같으면 `MODAL`(9), 다르면 나만 보이는 거절(4, flag 64)이다. 문구는 `Not_the_opener` 의 것이다.
   - 모달은 첫 응답(callback)으로만 연다. 6 을 먼저 보내면 모달을 열 수 없다. 그래서 이 판정만 기록 대신 `custom_id` 에 옮긴 값을 본다. `Submit_text` 때 기록으로 다시 본다.
   - 3번부터는 같은 fiber 에서 이어 돈다.
   - interaction token 은 로그, 저장소, 오류 글에 남기지 않는다. 응답 주소에 token 이 들어가므로 주소도 남기지 않는다. token 은 15분 동안 그 interaction 에 이 앱으로 글을 쓰는 값이다.
3. **해석하고 확인한다.** 하나라도 다르면 거절한다.
   - interaction 의 `message` 를 이 봇이 썼다(`message.author.id` = 봇 사용자 id).
   - interaction 채널의 binding 이 가리키는 Keeper 의 기록에 그 `ask_id` 가 있다. binding 해석은 MESSAGE_CREATE 와 같은 것을 쓴다.
   - interaction 채널이 기록 `continuation` 의 채널과 같다. 스레드면 스레드 채널이다.
   - 기록의 `discord_origin` 이 `Triggered_by u` 이고, 누른 사람이 u 다(D3).
   - 질문이 하나이고, n 이 선택지 안에 있다.
   - `message.components` 에서 눌린 버튼(셀렉트면 고른 선택지)의 글자가 기록된 라벨과 같다. 사람이 본 글자와 기록이 같음을 본다.
   - 봇 하나를 모든 Keeper 가 쓴다(§1). 봇 글이라는 것만으로는 어느 Keeper 의 질문인지 모른다. binding 과 기록이 그 일을 한다.
4. **기록한다.** `Keeper_ask_answer_wake.answer` 를 부른다. 답한 사람은 D3 의 값이다.
   - 포인터를 먼저 넣고 답을 기록하는 순서는 그 함수가 지킨다. 이미 답함, 거둠, 틀린 선택지 거절도 그 함수가 한다(RFC `ask-answer-is-queued-before-it-is-recorded`).
   - 그 함수 문서의 「Record an operator's answer」를 「Record an answer」로 고친다. 답한 사람은 `responder` 가 말한다. 대시보드의 운영자일 수도, Discord 에서 누른 사람일 수도 있다.
5. **메시지를 고친다.** 결과에 따라 아래 표대로 고친다.
   - 봇 토큰으로 `PATCH /channels/{channel_id}/messages/{message_id}` 를 부른다. 글을 바꾸고 components 를 비운다.
   - 지금 REST 고치기는 글만 보낸다(§1). components 를 싣는 고치기를 더한다.
   - interaction token 은 15분 뒤에 못 쓴다. 기록은 Keeper 줄을 기다리다 늦을 수 있다. 메시지 고치기는 봇 토큰으로 해서 이 기한에 묶이지 않는다.
   - 누른 사람에게만 보이는 말은 followup(flag 64)으로 보낸다. 이것만 token 을 쓴다.

| 결과 | 메시지 | 누른 사람에게 |
|---|---|---|
| `Ok` | 버튼을 지우고 정리 줄 하나를 더한다 | 없음 |
| `Already_answered`(대시보드 등에서 먼저 답함) | 기록의 답으로 정리 줄을 만든다. 이 누름은 아무것도 기록하지 않는다 | 「이미 답한 질문입니다」 |
| `Already_withdrawn` | 버튼을 지우고 「Keeper 가 질문을 거뒀습니다」 | 같은 말 |
| `Answer_recorded_unconfirmed` | 그대로 | 「답이 저장됐을 수 있습니다. 대시보드에서 확인해 주세요」. 거절이라고 말하지 않는다 |
| `Keeper_intake_held`, `Keeper_queue_unavailable` | 그대로 | 「아직 기록되지 않았습니다. 잠시 뒤 다시 눌러 주세요」 |
| 거절(1번 해석, 3번 확인, `answer` 의 그 밖의 거절) | 그대로 | 아래 거절 표의 고정 문구 |
| 메시지 고치기 실패 | 그대로 | 「답은 기록됐습니다」. 실패는 로그 |

- 누름 거절은 닫힌 합이다. 종류마다 문구가 하나로 정해져 있다.
- 누른 사람에게는 날것의 거절 내용을 보이지 않는다. 내용은 로그에만 남긴다. 로그에도 token 은 없다(2번).

| 거절 종류 | 언제 | 누른 사람에게 |
|---|---|---|
| `Unknown_press` | `press` 함수가 읽지 못했다 | 「이 버튼은 쓸 수 없습니다」 |
| `Ask_not_found` | 봇 글이 아니다, binding 이 없다, 그 Keeper 기록에 `ask_id` 가 없다, 채널이 다르다 | 「이 질문을 찾을 수 없습니다」 |
| `No_discord_answerer` | 기록의 `discord_origin` 이 `Not_triggered` 다 | 「이 질문은 대시보드에서 답해 주세요」 |
| `Not_the_opener` | 누른 사람이 `Triggered_by` 의 값이 아니다(D3) | 「이 질문은 <@id> 님만 답할 수 있습니다」 |
| `Choice_mismatch` | 질문이 둘 이상이다, n 이 선택지 밖이다, 눌린 글자가 기록된 라벨과 다르다 | 「질문과 버튼이 맞지 않습니다. 대시보드에서 답해 주세요」 |
| `Answer_refused` | `answer` 가 위 결과 표에 없는 이유로 거절했다 | 「답을 기록하지 못했습니다. 대시보드에서 답해 주세요」 |

- 정리 줄은 「누가」와 「무엇을」로 만든다. 기록의 답 하나에서 만든다.
  - 누가: 답한 사람의 `surface` 가 Discord 면 `<@id> 님이`, Dashboard 면 `대시보드에서` 다. 다른 surface 는 `masc 에서` 다. 지금은 그 길로 답하는 곳이 없다.
  - 대시보드 답한 사람의 `actor_id` 는 싣지 않는다.
  - 무엇을: `Chose` 면 고른 라벨이다. 「<@id> 님이 「A」로 답했습니다」, 여럿이면 「「A」, 「B」로」다.
  - `Wrote` 면 「글로 답했습니다」다. 글은 싣지 않는다. 대시보드에서 쓴 글이 채널로 새지 않게 한다.
  - `Skipped` 면 「넘겼습니다」다. 예: 「대시보드에서 넘겼습니다」.
- 메시지의 `<@id>` 는 멘션을 울리지 않는다. 보내기처럼 `allowed_mentions` 를 비운다.
- 같은 누름이 다시 와도 두 번째는 「이미 답함」으로 끝난다. 답은 하나만 기록된다.
- 대시보드에서 먼저 답하면 Discord 버튼은 남는다. 누가 누를 때 위 표의 둘째 줄로 정리된다. 대시보드 답이 Discord 메시지를 고치는 연결은 만들지 않는다.
- 이 고치기는 masc 가 한다. Keeper 의 고치기가 아니라서 Gate 를 거치지 않는다.
  - 질문 기록의 끝 상태(답함, 거둠)를 그린 것이다. 권위는 질문 기록이다.
  - 대화 기록 줄을 더하지 않는다. 보낸 글 기록(D5)에도 판을 더하지 않는다. 정리한 글은 질문 기록에서 언제든 다시 그린다.

### D5. Keeper 는 자기가 올린 Discord 글을 고친다

- 새 Keeper 도구 `keeper_surface_edit` 를 둔다. 인자는 `surface`(지금은 `discord` 만), `channel_id`, `message_id`, `text` 다.
- 쓰임: 맡은 Keeper 가 진행 글을 한 번 올린다. desk 가 끝날 때마다 그 글을 고친다. 채널에는 글 하나가 남는다.
- 「자기 글」은 이 Keeper 가 `keeper_surface_post` 로 올린 글뿐이다. masc 가 올린 질문 글(D2)은 Keeper 글이 아니다.
- 근거는 보낸 글 기록이다. RFC `a-turn-that-read-others-text-asks-before-acting-outward` 가 계획한 바로 그 기록이다(§1).
  - 그 RFC 의 층 3 은 아직 없다. 그래서 L3 가 그 기록을 만든다. 칸은 아래뿐이다.
  - 그 RFC 의 층 3 이 나중에 세션 기록과 주인공 칸을 같은 기록에 더한다.
  - Discord 에 물어도 답이 없다. 모든 Keeper 가 봇 하나를 쓰므로 글쓴이는 늘 같은 봇이다. masc 기록만 어느 Keeper 글인지 안다.

| 칸 | 값 |
|---|---|
| 대화 기록 줄 id | 이 글을 적은 대화 기록 줄의 id. `append_assistant_message_result` 가 돌려준다(`lib/keeper/keeper_chat_store.mli:443-460`). 줄과 기록을 잇는 열쇠다 |
| message id | 나간 조각 id 전부, 나간 차례대로. 나뉘지 않은 글은 하나 |
| 채널 | guild, channel, thread |
| Keeper | 올린 Keeper |
| 출처 | 닫힌 합. `Keeper_post of { versions }` 또는 `Ask_projection of ask_id` |

- `versions` 는 `Keeper_post` 에만 있다. 판마다 글과 시각이다. 처음 올린 글이 첫 판이다.
- `Ask_projection` 에는 글 판이 없다. 질문 글은 질문 기록에서 그린다. 정리 고치기도 판을 더하지 않는다(D4).
- 적는 곳은 둘이다. 보내기 함수가 출처를 typed 인자로 받는다.
  - `keeper_surface_post` 의 Discord 길은 `Keeper_post` 로 적는다.
  - D2 의 질문 글은 `Ask_projection` 으로 적는다. 승인 뒤 다시 보낸 질문 글도 승인 입력의 질문 글 꼴(D2)에서 같은 출처를 읽는다.
  - 두 길 모두 Discord 에 보낸 뒤 대화 기록 줄을 적고, 그 줄 id 를 받아 이 기록을 적는다.
  - 줄 쓰기나 기록 쓰기가 실패하면 그 글은 기록에 없다. 도구 결과에 그 사실을 싣는다. 그 글은 고칠 수 없다.
  - 지금 보내기는 마지막 조각 id 만 돌려준다(§1). L3 는 모든 조각 id 를 돌려주게 한다.
- 대화 기록 줄의 `external_message_id` 는 쓰지 않는다. 그 칸은 받은 줄의 칸으로 남는다.
- 고치기는 보내기 전에 이 기록에서 글 하나를 찾는다. 이 Keeper, 같은 채널, 그 message id, 출처 `Keeper_post`, 조각 하나인 글이다.
  - 없으면 거절한다. 사람 글, 다른 Keeper 글, 기록에 없는 글, L3 전에 올린 글이다.
  - 출처가 `Ask_projection` 이면 거절한다. 질문 글은 질문 기록의 projection 이고, masc 만 고친다(D4).
  - 조각이 둘 이상인 글이면 어느 조각을 가리켜도 거절한다. 한 조각만 바꾸면 Keeper 가 쓴 글과 채널 글이 달라진다.
- Discord 가 고침을 받았다고 확인하면 그 기록에 판 하나를 덧붙인다. 기록은 덧붙이기만 한다.
  - 마지막 판은 마지막으로 확인된 글이다. 결과를 모르는 고치기(408, 5xx 등)는 판이 아니다. 그 뒤에는 채널 글이 마지막 판과 다를 수 있다.
  - 같은 글의 고치기 둘은 그 기록 하나에서 차례로 돈다. 보내기부터 판 덧붙이기까지 한 차례다. 승인을 기다리는 동안은 차례를 쥐지 않는다.
  - 대화 기록 줄은 더하지 않는다. 고침은 새 대화가 아니다.
- 고친 뒤 보이는 것:
  - 대시보드 대화 화면은 처음 올린 글을 그대로 보인다. 대화 기록 줄이 바뀌지 않기 때문이다.
  - 고친 턴의 모델은 자기 도구 호출에서 새 글을 본다.
  - 다음 턴의 모델은 대화 기록에서 처음 글을 본다.
- `keeper_surface_read` 는 결과에 실은 대화 기록 줄마다, 그 줄 id 로 보낸 글 기록을 찾는다.
  - 글이나 시각으로 잇지 않는다. 기록의 글을 모두 늘어놓지 않는다. 결과에 실린 줄만 잇는다.
  - `Keeper_post` 줄에는 message id 와 마지막 판을 싣는다. 받은 줄이 `external_message_id` 를 싣는 자리(`lib/keeper/keeper_surface_read.ml:87`) 옆이다.
  - `Ask_projection` 줄에는 `ask_id` 와 질문의 지금 상태(열림, 답함, 거둠)를 싣는다. 상태는 질문 기록에서 읽는다. 글 판은 싣지 않는다.
  - 그래서 Keeper 는 요약된 뒤에도 그 줄을 읽어 고칠 id 와 지금 글을 찾는다.
- 승인 법은 보내기와 같다.
  - Gate 는 `connector_post` 연산을 그대로 쓴다. 글을 승인으로 돌리는 설정이면 고치기도 승인 뒤에 나간다.
  - 판정은 `post_effect` 로 한다. 고칠 글이 이 턴이 온 대화에 있으면 `Answers_here`, 아니면 `Posts_elsewhere` 다.
  - desk 가 끝나서 깬 턴은 대화가 없다. 그 턴의 고치기는 `Posts_elsewhere` 다. 그런 턴에서 새 글을 올릴 때와 같다.
  - 고칠 채널도 보내기처럼 이 Keeper 에 묶인 채널이어야 한다(`resolve_target`).
- 승인 뒤 다시 보내는 parser 에 고치기 꼴을 더한다(§1 의 `keeper_connector_post_replay.ml:188-215` 옆).
  - `channel_id`, `message_id`, `content` 만 받는다. 다시 보내기 전에 위 기록 확인을 다시 한다.
- 글만 바꾼다. embed, 파일, 버튼은 그대로 둔다. 지금 REST 고치기도 글만 보낸다(§1).
- 2000자를 넘으면 보내기 전에 거절한다. 지금 REST 고치기는 말없이 자른다. 자르면 Keeper 가 쓴 글과 채널 글이 달라진다.
- 고치는 요청에도 `allowed_mentions` 를 비워 싣는다. 고친 글로 멘션을 새로 울리지 않는다.
- 실패 분류는 보내기와 같다(§1).
  - 408 을 뺀 4xx 는 효과 전 거절이다. 판을 더하지 않는다.
  - 408 과 그 밖은 결과를 모른다. 판을 더하지 않고 결과를 `unconfirmed` 로 돌려준다. 같은 글로 다시 고치면 결과가 같고, 확인되면 그때 판이 된다.

## 4. 하지 않는 것

- 사람 연결과 `GUILD_MEMBERS` intent. 누른 사람은 Discord 사용자 id 와 trigger 사실로만 판정한다. 명부 RFC 의 미룸을 지킨다.
- slash command. application command 를 등록하지 않는다. masc 가 받는 interaction 은 자기가 올린 질문 메시지의 컴포넌트와 그 모달뿐이다.
- HTTP interactions endpoint. Gateway 로만 받는다. endpoint URL 을 넣으면 Gateway 로 오지 않는다(두 길은 서로 배타). 공개 HTTP 주소와 서명 검사를 새로 떠안지 않는다.
- interaction token 저장. 첫 응답과 followup 에만 쓰고 버린다.
- 고치기의 embed, 파일, 버튼. 글만 바꾼다.
- 나뉜 글 고치기. 조각 하나만 바꾸지 않는다.
- 고침을 대화 기록 줄로 남기기. Keeper 글 줄에 `external_message_id` 쓰기. 고침은 보낸 글 기록의 판으로만 남는다.
- 글이나 시각으로 대화 기록 줄과 보낸 글 기록 잇기. 잇는 열쇠는 줄 id 하나다. `keeper_surface_read` 가 보낸 글을 모두 늘어놓기.
- Keeper 가 쓴 버튼. Keeper 도구에는 Discord 에 components 를 보내는 길이 없다(§1). 그래서 Slack 의 질문 버튼 거절 검사(`Slack_ask_choice.first_action_id`) 같은 장치는 필요 없다. 나중에 그런 길이 생기면, 그 길은 D4 의 `press` 함수로 질문 버튼을 거절한다.
- `IS_COMPONENTS_V2`. 쓰면 `content` 를 못 쓴다. 옛 방식의 글과 Action Row 로 충분하다.
- 대시보드 답으로 Discord 메시지 고치기. 누를 때 정리한다(D4).
- 질문을 다른 채널이나 DM 에 퍼뜨리기. 질문은 그 질문을 낳은 대화에만 보인다.
- 질문이 열려 있다고 Keeper 를 멈추거나 재촉하기. 답은 지금처럼 다음 wake 로 간다.
- 남의 글 고치기와 글 지우기. `keeper_surface_edit` 는 출처가 `Keeper_post` 인 자기 글의 글만 바꾼다.
- 질문을 기록한 뒤 올리기 전에 서버가 꺼지면 다시 올리지 않는다. Discord 에는 질문이 없고, 대시보드와 TUI 에는 남는다. 받아들이는 한계다.

## 5. 순서

| 층 | 바뀌는 것 | 시험 | 사람이 보는 것 |
|---|---|---|---|
| L1 | D1: `continuation_of_ask` 의 Discord 갈래와 위 주석, `ask_effect` 문서, intake 의 연결 서비스 대화 갈래(`place_of`, `exclusive`, 승인 대체 조회 판정, 증명 이름). D3: `Discord_ask_origin.t` 와 질문 기록 칸 `discord_origin`, `masc_ask` 설명의 L1 문장. D2 표의 넷째 줄로 모든 질문을 글로만 올린다. 승인 입력의 질문 글 꼴(`ask_id`, 글)과 그 parser. 도구 결과 `discord_post` | CI 시험. trigger 를 통과한 Discord 채팅 턴의 `masc_ask` 는 기록 `continuation` 이 그 대화이고 `discord_origin` 이 그 사람의 `Triggered_by` 다. Wake 줄로 깬 턴의 질문은 `Not_triggered` 다. 대시보드에서 답하면 깬 턴의 continuation 이 그 채널이다. Discord 대화 줄과 채널 없는 줄은 다른 턴이 된다. 보낸 사람이 다른 Discord 승인 둘은 다른 턴이 된다. Reactive 가 꺼진 Keeper 에서 Discord 대화 줄이 있으면 예약 줄이 먼저 온다. Discord 묶음이면 다른 스레드 승인을 대체 조회로 넣지 않는다. 가짜 Discord 보내기로 질문 글이 그 채널에 한 번 나간다. Gate 가 글을 승인으로 돌리면 `waiting_for_approval` 이고 아직 나가지 않는다. 그 승인 입력은 질문 글 꼴이고 `ask_id` 가 있다. 승인 뒤 parser 가 질문 글로 읽어 같은 글을 보낸다. Keeper 도구 인자에 질문 글 꼴 칸이 오면 거절된다. 보내기가 실패하면 `not_posted` 이고 질문은 남는다. `proofs/verify.sh` | Discord 채널에 질문과 「대시보드에서 답해 주세요」가 뜬다. 대시보드에서 답하면 Keeper 가 같은 채널에 이어 말한다 |
| L2 | D2 표의 첫 세 줄, D3 의 누른 사람 확인, D4. `INTERACTION_CREATE` 해석과 `press` 함수, 읽기 fiber 밖의 첫 응답, interaction 응답과 followup REST, components 를 싣는 보내기와 고치기, 질문 글 꼴의 components 와 parser 의 components 읽기, 정리 줄, `Keeper_ask_answer_wake.answer` 문서 문장, `masc_ask` 설명의 L2 문장 | CI 시험(기록한 payload). 선택 버튼 누름에 첫 응답(6)이 저장소 읽기보다 먼저 나간다. Keeper 줄이 앞 메시지로 바빠도 첫 응답이 나간다. 답이 기록되고 버튼이 빠지고 「<@id> 님이 「A」로 답했습니다」가 남는다. 글 답은 「글로 답했습니다」만 남고 글은 없다. 대시보드가 먼저 답했으면 「대시보드에서 …」로 정리되고, actor id 가 없고, 기록 줄은 늘지 않는다. 다른 사람이 누르면 그 사람에게만 거절이 가고 질문은 열려 있다. 거절은 종류마다 고정 문구이고 날것의 거절 내용이 없다. Wake 줄로 깬 턴과 Person Keeper 의 질문에는 버튼이 없다. 글 버튼은 맞는 사람에게 모달(9), 다른 사람에게 거절(4)을 준다. 모달 제출은 `Wrote` 로 기록된다. 꼬리표와 interaction 종류가 맞지 않으면 거절된다. 다른 채널, 남이 쓴 메시지, 라벨이 다른 버튼, 모르는 `custom_id` 는 거절된다. 응답이 실패해도 로그와 오류 글에 token 과 응답 주소가 없다. 승인으로 돌린 질문 글이 승인 뒤 같은 버튼으로 나간다. 승인 입력의 components 에 모르는 `custom_id` 가 있으면 다시 보내지 않고 거절된다. 실측(PR 본문): 실제 Discord 에 6줄 메시지를 보낸 응답, 빈 components 고치기 뒤 버튼이 사라지는지, callback 에 Authorization 이 필요한지 | 질문 밑에 버튼, 셀렉트, 「글로 답하기」 중 맞는 것이 있다. 누르면 버튼이 사라지고 「OO 님이 「A」로 답했습니다」가 남는다. 다른 사람이 누르면 그 사람에게만 거절이 보인다 |
| L3 | D5. 보낸 글 기록(위 RFC 층 3 이 아직 없을 때. 칸은 D5 표뿐), 모든 조각 id 를 돌려주는 보내기, 두 길의 출처와 줄 id 적기, `keeper_surface_edit` 도구(설정 파일, descriptor, 판정 어휘), `allowed_mentions` 를 싣는 고치기, 기록마다 차례로 도는 고치기, 승인 뒤 다시 보내는 고치기 꼴, `keeper_surface_read` 의 줄 id 잇기 | CI 시험. 자기 글 id 로 고치면 성공하고, 보낸 글 기록에 판이 하나 늘고, 대화 기록 줄은 늘지 않는다. 질문 글(`Ask_projection`), 나뉜 글의 어느 조각, 다른 Keeper 글, 사람 글, 모르는 id 는 보내기 전에 거절된다. 승인 뒤 나간 질문 글도 `Ask_projection` 으로 적힌다. 2001자는 거절된다. 408 은 `unconfirmed` 이고 판을 더하지 않는다. 같은 글을 동시에 두 번 고치면 차례로 돌고 판 둘이 순서대로 남는다. Gate 가 글을 승인으로 돌리면 고치기도 승인을 기다린다. 이 턴이 온 대화의 글이면 `Answers_here`, desk 완료로 깬 턴이면 `Posts_elsewhere` 다. `keeper_surface_read` 는 실린 줄에만 기록을 잇는다. 고친 글 줄에는 id 와 마지막 판이, 질문 글 줄에는 `ask_id` 와 질문 상태가 있고 글 판은 없다. 같은 글을 가진 다른 줄에는 잇지 않는다 | Discord 채널에 진행 글 하나가 있고, desk 가 끝날 때마다 그 글의 내용이 바뀐다 |

- L1 이 먼저다. L1 만으로도 대시보드 답이 Discord 로 돌아온다.
- L3 는 L1 뒤에, L2 와는 따로 선다.
  - 질문 글의 출처는 L1 의 질문 글 꼴이 이미 싣는다. 그래서 L3 를 배포할 때 승인을 기다리는 질문 글도 `Ask_projection` 으로 적힌다.

## 6. 열린 질문

1. 메시지당 Action Row 5줄. 공식 문서 문장이 없다. L2 실측으로 정한다. 다르면 D2 표의 줄 수만 바꾼다.
2. 버튼 답으로 깬 턴의 다음 질문. 그 턴은 이벤트 큐로 깨서 `Not_triggered` 다. 그래서 이어 묻는 질문은 글로만 간다.
   - 앞 질문 기록이 `Triggered_by u` 이고, Discord 에서 u 가 답했다면 그 값을 이어받게 할 수 있다. 두 사실 모두 기록에 있다.
   - 이어받을지 정해야 한다. 이어받지 않으면 한 대화에서 두 번째 질문부터 대시보드로 가야 한다.
3. 대시보드에 고친 판을 보일지. 지금 결정으로는 대시보드 대화 화면이 처음 글을 보인다(D5). L3 를 써 보고 정한다.
