---
rfc: "a-slack-app-is-one-keepers-agent"
title: "Slack 앱 하나가 Keeper 하나의 에이전트가 된다"
status: Draft
created: 2026-12-11
updated: 2026-12-11
author: claude
related: ["a-connector-reply-is-the-turns-answer", "a-keeper-takes-every-waiting-message-in-one-turn"]
---

# RFC: Slack 앱 하나가 Keeper 하나의 에이전트가 된다

12-11 운영자가 Slack 에이전트 앱(`agent_view`)을 새로 만들었다.
그 앱에 DM 을 보내면 masc 는 메시지를 받고도 Keeper 에게 넘기지 않는다.
연결이 채널 ID 단위라서, 사람마다 다른 DM 채널(`D…`)은 연결되지 않은 채널로 버려진다.

이 RFC 는 Slack 앱 하나를 Keeper 하나의 에이전트로 쓰는 데 필요한 것을 정한다.
기준은 2026-06-30 에 나온 Slack `agent_view` 다. 옛 `assistant_view` 는 지원하지 않는다.

- 근거 기준: 코드는 main `c6acd3f89b5` 에서 읽었다.
- Slack 문서는 2026-12-11 에 docs.slack.dev 에서 읽었다. 출처는 §1 표에 있다.

## 0. 요약

- **[사실]** masc 는 Socket Mode 로 `message`·`app_mention`·`reaction_added` 만 해석한다. 나머지 이벤트는 `Ignored_event` 다(`lib/gate/slack_gateway_state.ml:437`). `message` 의 `subtype` 과 `channel_type` 은 읽지 않는다.
- **[사실]** Keeper 를 찾는 길은 채널 ID 하나로 찾는 것뿐이다(`lib/gate/channel_gate_slack_state.ml:296`). 기본 정책에서 스레드 밖 DM 은 ambient 쪽으로 가고, 연결이 없어 버려진다(`lib/server/server_slack_in_process_gateway.ml:717-719`).
- **[사실]** 답은 `chat.postMessage` 로 만든 초안을 3초마다 `chat.update` 로 고쳐 보여 준다(`lib/keeper/keeper_chat_slack.ml:35`). 초안 아래에 도구 호출 목록(tool trail)이 코드 블록으로 붙는다(`keeper_chat_slack.ml:619-621`). 진행 표시는 2027년 2월에 없어지는 `assistant.threads.setStatus` 다(`keeper_chat_slack.ml:370`).
- **[결정]** `agent_view` 만 지원한다. `assistant.threads.*` 호출은 지운다(운영자, 12-11).
- **[결정]** 채널 연결은 그대로 둔다. DM 전체를 받는 Keeper 를 정하는 행을 하나 더한다(운영자, 12-11).
- **[결정]** 도구 호출로 이어진 글(혼잣말)은 Slack 에 보내지 않는다. 작업 카드에도 넣지 않는다(운영자, 12-11).
- **[결정]** Slack 에이전트도 그냥 Keeper 다. 여러 사람의 DM 을 받아도 기억과 기록을 나누지 않는다(운영자, 12-11).
- **[제안]** DM 연결 행을 Slack 전용 파일에 따로 둔다. 에이전트 이벤트를 해석한다. 답을 Slack 공식 스트리밍으로 보내고, 도구 호출마다 작업 카드를 띄운다.

## 1. Slack 쪽 약속

| 무엇 | 내용 | 출처 |
|---|---|---|
| 앱 종류 | 새 앱은 `features.agent_view` 만 쓴다. `assistant_view` 는 2027년 2월에 없어진다. 한번 바꾸면 되돌릴 수 없다 | [migrating-to-agent-messaging](https://docs.slack.dev/ai/migrating-to-agent-messaging) |
| 대화 자리 | DM 하나가 에이전트 대화다. 메시지에 따로 표시가 없다. `channel_type == "im"` 과 `thread_ts` 로 가른다 | 같은 문서, [message.im](https://docs.slack.dev/reference/events/message.im) |
| DM 열림 | `app_home_opened` 의 `tab == "messages"` | [app_home_opened](https://docs.slack.dev/reference/events/app_home_opened) |
| 보고 있는 화면 | `app_context_changed` 의 `context.entities[]`. 구독하면 `message.im` 에도 같은 정보가 실린다 | [app_context_changed](https://docs.slack.dev/reference/events/app_context_changed) |
| 정지 버튼 | `agent_session_stopped` 에 `channel`, `thread_ts`, `streaming_message_ts[]` 가 온다. 상태는 앱이 직접 바꿔야 한다. 정지 뒤에도 Slack 은 그 스트림의 `appendStream`·`stopStream` 을 받는다(실측 2회). 멈춘 메시지에는 `ai_context.result_status: "stopped_by_user"` 가 붙는다 | [agent-sessions](https://docs.slack.dev/ai/agent-sessions) |
| 세션 상태 | `agents.sessions.setStatus` 의 `status` 는 `active`·`processing`·`suspended`·`closed` 다. 답을 보내도 저절로 풀리지 않는다. `processing` 은 1시간 뒤 `active` 가 된다. `chat.stopStream` 이 `session_status`(기본 `active`)로 함께 바꾼다(실측) | [agents.sessions.setStatus](https://docs.slack.dev/reference/methods/agents.sessions.setStatus) |
| 스트리밍 | `chat.startStream`·`appendStream`·`stopStream`. 채널로 보낼 때는 `recipient_user_id`·`recipient_team_id` 가 필요하다. 스트림 하나는 최대 10분이고 글은 모두 합쳐 12,000자다. 한 스트림에서 `markdown_text` 와 `chunks` 를 섞으면 `streaming_mode_mismatch` 다. DM 과 채널 모두 `thread_ts` 를 빼면 `invalid_thread_ts` 다(실측) | [chat.startStream](https://docs.slack.dev/reference/methods/chat.startStream) |
| 작업 카드 | `chunks` 에 `{type:"task_update", id, title, status}` 를 넣는다. `status` 는 `pending`·`in_progress`·`complete`·`error` 다. 한 메시지에 작업 50개까지다 | 같은 문서 |
| 피드백 | `context_actions` 블록의 `feedback_buttons`. 누르면 Socket Mode `interactive` envelope 의 `block_actions` 로 온다. 누르면 `actions[0].type` 이 `"feedback_buttons"` 이고 고른 버튼의 `value` 가 `actions[0].value` 다. 답 메시지는 `container.message_ts` 다(실측) | [feedback-buttons](https://docs.slack.dev/reference/block-kit/block-elements/feedback-buttons-element) |
| 사용자 범위 검색 | `assistant.search.context` 는 봇 토큰과 그 메시지의 `action_token` 으로, 묻는 사람이 볼 수 있는 것만 찾는다 | [assistant.search.context](https://docs.slack.dev/reference/methods/assistant.search.context) |

문서로 정해지지 않던 네 곳은 12-11 에 시험 앱으로 쟀다(§6).

- 화면 정보: 재지 못했다. 안내 문서는 `app_context`, 이벤트 문서는 `context` 라고 부른다. 시험 앱에는 `app_context_changed` 가 한 번도 오지 않았고, `message.im` 에도 둘 다 없었다.
- `action_token`: 검색 scope 가 없는 앱의 `message.im`·`app_mention` 에는 실리지 않았다.
- 피드백 버튼을 누르면 `actions[].type` 은 `feedback_buttons` 다.
- 채널 스레드에도 세션이 생긴다. 멘션 메시지의 `ts` 를 `thread_ts` 로 준 `setStatus` 와 채널 스트림이 통과했고, 그 스트림에도 정지 버튼이 있었다.

## 2. 지금 모양

| Slack 에이전트 기능 | masc |
|---|---|
| DM 을 Keeper 하나가 받기 | 없다. 채널 ID 연결뿐이다 |
| `channel_type`·`subtype` 읽기 | 없다. 수정·삭제 이벤트(`message_changed` 등)도 사용자 ID 가 빈 `Message_create` 가 된다 |
| DM 메시지로 턴 시작 | 트리거 정책을 따른다. 연결된 DM 채널이어도 스레드 밖 메시지는 ambient 로 기록만 된다 |
| DM 에 글 올리기·DM 기록 읽기 | `keeper_surface_post`·`keeper_surface_read` 가 연결된 채널 목록만 본다 |
| 에이전트 이벤트, 정지 버튼 | 없다 |
| 세션 상태 | 옛 `assistant.threads.setStatus` 를 스레드에서만 부른다 |
| 스트리밍과 도구 표시 | `chat.update` 초안과 코드 블록 tool trail |
| 피드백 | `interactive` envelope 를 ack 만 한다(`slack_gateway_state.ml:474`) |

## 3. 설계

### 3.1 DM 연결 행을 따로 둔다

- 채널 연결은 지금 파일과 형식 그대로다. `<base-path>/.masc/connectors/slack/bindings.json` 의 `{"channel_id","keeper_name"}` 행을 바이트 하나 바꾸지 않는다.
  - Slack·Discord·iMessage 가 같이 쓰는 `Channel_gate_binding_store` 와 `Channel_gate_connector.S` 도 바뀌지 않는다.
  - 그래서 Fresh state 가 없다. 업그레이드해도 기존 채널 연결이 그대로 동작한다(§0 결정).
- DM 행은 Slack 전용 파일 `<base-path>/.masc/connectors/slack/direct_messages.json` 에 둔다.
  - 행 형식은 `{"team_id":"T…","keeper_name":"…"}` 다. 빈 문자열 `team_id` 는 없다.
  - 워크스페이스마다 한 행이다. Slack 앱 하나가 Keeper 하나의 에이전트다.
  - 새 파일이라 옛 데이터가 없다. 바꾸는 코드도, 옛 형식 reader 도 만들지 않는다.
- Keeper 를 찾는 순서: 채널 행 → `channel_type` 이 `Im` 이고 Events API 감싸개(`payload.team_id`)의 팀이 같으면 DM 행.
  - `auth.test` 가 돌려준 팀으로 찾지 않는다. 서버는 시작할 때 그 호출이 실패해도 계속 돈다. 그때는 다음 재시작까지 팀 값이 없어서, 그 값으로 찾으면 모든 DM 이 알림 없이 버려진다.
  - 감싸개에 팀이 없으면 DM 은 자기 채널 행으로만 찾는다.
- 바뀌는 곳:
  - Slack 커넥터에 DM 행 전용 bind·unbind·조회를 따로 둔다. 공용 인터페이스에는 넣지 않는다.
  - 연결은 지금처럼 REST `POST /api/v1/gate/connector/bind` 로 한다. 어느 커넥터도 GraphQL 로 연결하지 않는다. Slack 몸체에 `target_kind: "direct_messages"` 와 `target_id`(팀 ID)를 더하고, 연결 대상 종류에 `DIRECT_MESSAGES` 를 더한다. 대시보드 연결 화면에 「DM 전체」 선택지를 더한다.
  - poll lane(`server_slack_poll_lane.ml:300-307`)은 채널 행만 읽는다. DM 은 모으지 않는다.
  - `keeper_surface_post`: DM 행이 있는 Keeper 는 지금 턴이 온 DM 에 글을 올릴 수 있다. 다른 사람의 DM 을 이름으로 고르는 길은 없다.
    - DM 행이 메시지를 Keeper 에게 주면, 게이트웨이가 그 워크스페이스를 continuation 의 `direct_messages_team_id` 에 적는다. 채널 행이 준 메시지에는 적지 않는다.
    - 글을 올릴 때 그 워크스페이스의 DM 행이 아직 그 Keeper 를 가리키면 continuation 의 채널에 올린다. 채널 ID 모양(`D…`)으로 DM 을 가리지 않는다.
    - 그래서 DM 행은 채널을 열지 못한다. 연결이 풀린 채널의 continuation 이 DM 행으로 다시 열리는 일도 없다.
    - 자율 턴에는 DM continuation 이 없다. 그래서 DM 행만 가진 Keeper 는 그 턴에서 Slack 에 글을 올리지 못한다.
    - 예약은 만든 턴의 continuation 을 이어받는다. DM 턴에서 만든 예약이 울리면, 그 워크스페이스의 DM 행이 아직 그 Keeper 를 가리키는 동안 그 DM 에 글을 올린다. DM 에서 「내일 알려줘」라고 하면 그 DM 으로 알려 주는 것이다.
    - DM 파일은 DM 행이 준 턴에서만 읽는다. 파일이 고장 나도 채널 행으로 받은 턴의 글은 막히지 않는다.
  - `keeper_surface_read`, `gate_surface`(Connected Surfaces): DM 행도 그 Keeper 의 Slack 연결로 센다. 읽을 수 있는 범위는 §3.6 이 정한다.

### 3.2 어떤 메시지가 턴을 시작하는가

- `subtype` 을 해석 경계에서 닫힌 합으로 읽는다.
  - 사람이 쓴 메시지: `subtype` 이 없거나 `file_share`·`thread_broadcast`·`me_message` 다. Socket Mode 해석과 history poll 이 같은 분류 함수를 쓴다.
  - 나머지(`message_changed`, `message_deleted`, `bot_message`, 입퇴장 등)는 `Ignored_event` 로 ack 하고 끝낸다.
- `channel_type` 을 닫힌 합으로 읽는다: `Channel | Group | Im | Mpim | App_home`. 필드가 없으면 `None` 이고 채널 행으로만 찾는다.
- `Im` 메시지는 트리거 정책 `user_only:<id>` 일 때만 그 사람으로 거른다. 다른 정책(`mention_only`, `mention_or_thread`, `all`)에서는 언제나 턴을 시작한다. 그 앱에게 직접 보낸 말이기 때문이다.
- 주의 등급(urgency)은 `Direct_message` 다(`keeper_external_attention.mli:53`).
- 자기 메시지를 거르는 지금 검사(`server_slack_in_process_gateway.ml:493-497` 의 `bot_id`)는 이 `Im` 규칙보다 앞에 그대로 둔다. Keeper 가 DM 에 쓴 답이 사람 메시지로 돌아와 턴을 다시 여는 일이 없다.
- 다시 넣는 길(`recover_triggered`)은 원래 이벤트를 되살릴 때 대화 종류와 감싸개의 팀을 다시 온 이벤트에서 읽는다. 같은 Slack 메시지라 값이 같다. 그래서 저장된 `Surface_ref.Slack` 에 대화 종류를 더하지 않는다.

### 3.3 에이전트 이벤트를 읽는다

| 이벤트 | masc 가 하는 일 |
|---|---|
| `app_home_opened` (`tab = messages`) | 관측 기록만 남긴다. 추천 질문은 manifest 의 고정 값으로 둔다 |
| `app_context_changed` | 관측 기록만 남긴다. 화면 정보는 다음 `message.im` 에 실려 오므로 따로 저장하지 않는다 |
| `message.im` 의 화면 정보 | Keeper 입력의 `[External channel context]` 블록(`lib/gate_keeper_backend.ml:94`)에 「사용자가 보고 있는 채널·메시지」로 넣는다. 필드는 payload 를 받은 뒤 정한다(§6) |
| `agent_session_stopped` | 아래 「정지」 |
| `agent_session_title_changed` | 관측 기록만 남긴다 |

**정지.** 멈출 작업은 Owner 의 저장된 상태에서 찾는다. 새 표를 만들지 않는다.

1. 정지 이벤트의 `channel` 로 Keeper 를 찾는다. 채널 행이 없으면 DM 행이다. DM 인지 채널 ID 모양으로 가르지 않는다.
2. 그 Keeper 의 실행 중 작업과 대기 작업의 `source` 를 continuation 코덱으로 읽는다. `Slack { channel_id; thread_ts }` 가 정지 이벤트와 같고, 그 작업을 만든 메시지의 `ts`(`external_message_id`)가 정지 이벤트의 `event_ts` 보다 늦지 않은 작업을 고른다. 다시 연결하는 동안 보낸 이벤트는 1~6분 늦게 왔다(§6). 늦게 온 정지가 그 뒤에 같은 스레드에 쓴 새 메시지의 턴을 멈추지 않게 한다. 두 값 모두 Slack 의 시계다.
3. 실행 중이면 `Keeper_owner.interrupt_turn (Direct_operation id)`, 대기 중이면 `cancel_queued_operation` 이다. Keeper 는 멈추지 않는다. 저장소가 답하지 못하면 ACK 를 보내지 않아 Slack 이 정지를 다시 보낸다.
4. 끊긴 턴을 전하던 쪽이 자기 스트림을 `chat.stopStream` 으로 닫는다. 열린 카드는 `error` 로 닫는다. 세션은 그 호출의 `session_status` 기본값으로 `active` 가 된다. 스트림이 없던 턴이면 `setStatus active` 를 부른다. 이 호출들은 끊김에 취소되지 않는다. 요청 제한(429)을 기다리지 않아서, 호출마다 요청 제한 시간(10초) 안에서 끝난다. 정지 처리기는 이벤트의 `streaming_message_ts[]` 를 따로 닫지 않는다. 그 스트림을 연 턴이 닫는다.
5. 그 스트림은 사용자가 멈춘 것으로 적어 두고, 더 덧붙이지도 다시 열지도 않는다(§3.4). Slack 은 정지 뒤의 덧붙이기를 막지 않는다(실측). 그래서 막는 쪽은 masc 다.
6. 끊긴 턴은 자기가 마지막으로 저장한 기록을 닫는다. 답이 오지 않은 도구 호출을 닫고, 끝에 「이 일은 끝나기 전에 멈췄다」는 사실과 시각을 사용자 메시지 하나로 남긴다. 누가 멈췄는지는 적지 않는다. Keeper 가 다른 Keeper 를 멈춰도 같은 끊음이 오기 때문이다(`Keeper_transcript_unit.close_after_operator_stop`). 다음 턴은 대화 줄이든 자율 줄이든 이 기록을 이어받는다. 2026-12-18 운영에서 정지와 같은 초에 자율 턴이 자리를 받았다. 그 턴은 결과까지 받은 채 끊긴 기록을 하던 일로 읽고 22분 동안 다시 했다. 이 사실은 다음 행동을 막지 않는다. 무엇을 할지는 Keeper 가 고른다. 대시보드의 끊음도 같은 길이다. 마지막으로 확인된 저장이 아직 기록의 머리일 때만 다시 쓴다. 저장이 디스크에 닿은 뒤 돌아오기 전에 끊기면 머리에 실제 도구 결과가 더 있을 수 있다. 그때는 예전처럼 턴 끝에서 열린 메시지만 닫는다.

### 3.4 답은 공식 스트리밍으로 보낸다

`chat.update` 초안과 Slack 의 tool trail 을 지우고 스트림으로 바꾼다. DM 과 채널 스레드가 같은 길이다.

| Keeper 이벤트 | Slack 호출 |
|---|---|
| 턴 시작 | `agents.sessions.setStatus processing`. `thread_ts` 는 사용자 메시지가 스레드 안이면 그 `thread_ts`, 아니면 그 메시지의 `ts` 다. 메시지는 아직 만들지 않는다 |
| 첫 도구 카드나 답이 생길 때 | `chat.startStream` |
| `Tool_call_start`, `Native_tool_start` | `task_update{id, title = 도구 이름, status = in_progress}` |
| 인자가 들어온 뒤 | 같은 `id` 의 `title` 을 「도구 이름 · 대상」으로 고친다. 대상은 `Keeper_chat_tool_trail.tool_subject` 를 지나 비밀값을 가린 것이다 |
| `Tool_result_ready` | `is_error = Some true` 면 `error`, `Some false` 나 `None` 이면 `complete` 다. `None` 은 호출이 끝났고 실패로 보고되지 않았다는 뜻이다 |
| 런타임 시도가 다시 시작됨 | 앞 시도의 열린 카드를 `error` 로 닫는다 |
| 도구 호출로 이어진 글 | 보내지 않는다 |
| `Reply_details.reply` | `stopStream` 의 `chunks` 에 `{type: "markdown_text", text}` 로 넣는다. 카드를 `chunks` 로 연 스트림이라 `markdown_text` 인자는 `streaming_mode_mismatch` 로 거절된다(실측). 세션은 `active` 가 된다 |
| 답 없이 끝남, 도구가 답을 이미 보냄 | 스트림을 열었으면 `chat.stopStream` 으로 멈춘 뒤 `chat.delete` 로 지운다. 스트리밍 중인 메시지는 지워지지 않는다(§6). 세션을 `active` 로 둔다 |

- 스트림은 덧붙이기만 된다. 한번 보낸 글은 뺄 수 없다. 그래서 provider 응답의 글은 그 응답이 도구 호출 없이 끝났을 때만 보낸다.
- RFC a-connector-reply-is-the-turns-answer 는 「글이 차오르는 화면은 유지한다」고 정했다. Slack 에서는 작업 카드가 이 자리를 맡는다. Discord 는 그대로다.
- 카드에는 도구 결과(`output`)를 넣지 않는다. `Tool_result_ready` 에는 결과 글이 없고, 결과 요약(`tool_result_digest`)은 비밀값을 가리지 않는다.
- 카드 `id` 는 `occurrence` 의 `stream_scope`·`block_index` 로 만든다. 한 run 안에서 `stream_scope` 는 늘어나기만 한다(`Keeper_stream_tool_accum`, worker 하나에 하나). 그래서 다시 시도한 응답도 앞 호출의 `id` 를 다시 쓰지 않는다.
- 채널 스트림의 `recipient_team_id` 는 Events API 감싸개의 `team_id` 에서 읽는다. `auth.test` 에 기대지 않는다.
- 답이 12,000자를 넘으면 앞 조각을 `stopStream` 의 `markdown_text` 조각에, 나머지 조각을 같은 스레드에 `chat.postMessage` 로 보낸다. 글자 수는 코드포인트로 센다. Slack 문서는 「characters」라고만 쓴다.
  - 조각은 맨 위 블록(문단, 목록, 코드 블록) 사이에서 자른다. 자르는 자리에 걸친 블록이 한 조각에 들어가면 다음 조각으로 통째로 넘긴다.
  - 한 조각보다 긴 블록은 줄 끝에서, 줄이 없으면 글자 사이에서 자른다. 코드 블록 안에서 자르면 앞 조각 끝에서 펜스를 닫고, 다음 조각 첫 줄에서 같은 info string 으로 다시 연다. 조각마다 따로 보여도 코드가 코드로 보이게 하려는 것이다.
  - 목록 안의 코드 블록처럼 맨 위가 아닌 블록은 들여다보지 않는다. 그런 목록이 한 조각보다 길면 코드 블록 안이 잘릴 수 있다.
- 스트림 하나마다 `message_changed` 가 온다. 사용자 메시지의 `agent_session` 이 바뀔 때와 봇 메시지가 `streaming_state: completed` 로 끝날 때다. 스트림을 열면 봇 메시지가 subtype 없는 `message`(`streaming_state: in_progress`)로도 온다. 둘 다 층 1a 규칙대로 ack 만 하고 턴을 만들지 않는다(실측).
- Slack 오류 코드는 클라이언트 경계에서 닫힌 합으로 읽는다. 문서의 `stopped_by_user` 는 실측에서 나오지 않았지만 합에는 둔다. 10분이 지나 `message_not_in_streaming_state` 가 오면:
  - 사용자가 멈춘 스트림(§3.3)이면 다시 열지 않는다.
  - `appendStream` 이 거절되면 새 스트림을 열고 열린 카드를 다시 쓴다.
  - `stopStream` 이 거절되면 답을 같은 스레드에 `chat.postMessage` 로 보낸다.
- 마지막 `stopStream` 이 `stopped_by_user` 로 거절되면(사람이 누른 정지가 masc 에 닿기 전에 턴이 끝난 경우) 답은 다른 거절처럼 같은 스레드에 새 메시지로 간다. 턴은 이미 끝났고, 정지가 늦게 닿았다고 답을 버리지 않는다.
- 「거절」은 Slack 이 아무것도 적용하지 않았다고 답한 경우다(`ok: false` 의 오류 코드, 요청 제한). 서버 오류(`internal_error` 등)와 전송 실패는 일부가 적용됐을 수 있어서 다시 보내지 않고 실패로 남긴다. 같은 답이 두 번 보이지 않게 하려는 것이다.
- 마지막 `stopStream` 이 거절되면 카드만 실은 `stopStream` 으로 스트림을 한 번 더 닫는다. 그대로 두면 Slack 이 끝낼 때까지 스트리밍 중으로 보인다.
- 덧붙이기가 실패한 카드는 그 메시지의 마지막 호출에 다시 싣는다. 사용자가 멈춘 스트림에는 싣지 않는다(§3.3).
- 답 없이 끝난 턴은 자기가 만든 스트림 메시지를 모두 지운다. 50개나 10분으로 넘긴 앞 메시지도 지운다. 지금 쓰는 스트림은 먼저 `chat.stopStream` 으로 멈춘다. 앞 메시지는 넘길 때 이미 멈췄다.
- 턴이 끝날 때 `in_progress` 로 남은 카드는 Slack 이 `error`(⚠)로 바꾼다. 승인을 기다리며 끝난 턴(`Awaiting_gate_approval`)의 그 호출 카드가 이렇게 보인다. masc 는 따로 닫지 않는다.
- 한 메시지에 카드가 50개를 넘으면 그 메시지를 `session_status = processing` 으로 멈추고 새 스트림을 연다. 새 스트림은 열린 카드를 이어 받는다. 50 은 Slack 의 한도라서 상수로 둔다.
- 도구 없이 답만 하는 턴은 답으로 스트림을 열고 바로 멈춘다. 끝날 때까지 세션의 「처리 중」 표시만 보인다.

### 3.5 피드백 버튼

- 답에만 `context_actions{feedback_buttons}` 를 붙인다. 상태, 안내, 답 없는 턴에는 붙이지 않는다. 답의 마지막 조각 아래에 붙는다. 답이 한 조각이고 스트림으로 가면 마지막 `stopStream` 의 `blocks` 에, 보통 메시지로 가면 그 메시지에 붙는다.
- Slack 이 스트림 호출을 거절해 보통 메시지로 다시 보낼 때는 버튼을 빼고 보낸다. 거절된 까닭이 버튼일 수 있어서, 같은 블록을 다시 보내면 답까지 잃는다.
- 버튼마다 `value` 에 Keeper 이름, 턴(`trace_id#번호`), 좋아요·아쉬워요를 JSON 으로 넣는다. 누른 값만으로 무엇을 평가했는지 알 수 있어서, 바인딩을 다시 찾지 않는다. `value` 가 Slack 한도(2,000자)를 넘으면 버튼을 붙이지 않는다. 넘으면 Slack 이 메시지 전체를 거절한다.
- `interactive` envelope 의 `block_actions` 를 읽는다. 피드백은 `actions[]` 중 `type = "feedback_buttons"` 이고 `action_id` 가 masc 의 것인 action 이다. `value` 는 그 action 의 `value`, 답 메시지는 `container.message_ts` 다(실측).
- 봇은 아무 값으로나 버튼을 올릴 수 있다(`keeper_surface_post` 의 blocks). 그래서 클릭한 채널이 버튼이 말하는 Keeper 의 것일 때만 센다. Keeper 는 세션 정지처럼 찾는다(채널 행, 없으면 워크스페이스의 DM 행).
- 피드백은 `masc_slack_feedback_total{keeper, rating}` 과 로그 한 줄(Keeper, 턴, 좋아요·아쉬워요)로 남긴다. 저장소에는 쓰지 않는다. 읽는 쪽이 운영자 지표뿐이기 때문이다. 누를 때마다 센다. 한 사람이 두 번 누르면 두 번이다.
- masc 가 쓰지 않은 값이나 피드백이 아닌 interactive payload 는 ACK 하고 로그만 남긴다. ACK 하지 않으면 Slack 이 같은 클릭을 다시 보내고 사람에게 오류를 보인다.
- 앱 설정에서 Interactivity 를 켜야 한다. 시험 앱은 켜 둔 채로 클릭을 받았다. 꺼 둔 Socket Mode 앱이 클릭을 받는지는 재지 않았다.

### 3.6 한 Keeper 가 여러 사람의 DM 을 받을 때

Keeper 하나는 기억 하나를 가진다.
A 가 DM 으로 한 말은 Keeper 의 기억과 대화 기록에 남고, B 와 하는 턴에서 다시 나올 수 있다.
`keeper_surface_read` 는 `"slack"` 라벨로만 거르므로(`keeper_surface_read.ml:177-190`), B 의 턴에서 A 의 DM 기록을 그대로 읽을 수도 있다.

운영자는 이것을 나누지 않기로 정했다(12-11). Slack 에이전트도 그냥 Keeper 다.

- DM 기록을 사람마다 나누는 코드는 만들지 않는다. 나눠도 Keeper 기억(Memory)은 하나라서 반쪽짜리 분리가 된다.
- 한 사람만 쓰게 하려면 트리거 정책 `user_only:<Slack 사용자 ID>` 를 쓴다(§3.2).

### 3.7 사용자 범위 검색 도구는 따로 정한다

`assistant.search.context` 는 Slack 이 에이전트에게 권하는 읽기 도구다. 이 RFC 에서는 만들지 않는다.

- `action_token` 의 경로와 쓸 수 있는 시간을 문서에서 찾지 못했다. 검색 scope 가 없는 시험 앱의 `message.im`·`app_mention` 에는 실리지 않았다(§6).
- 대기했다가 나중에 도는 턴, 여러 메시지를 한 번에 받는 턴(RFC a-keeper-takes-every-waiting-message-in-one-turn)에서 어느 메시지의 토큰을 쓸지 정해야 한다.

실제 payload 를 받은 뒤 별도 RFC 로 쓴다.

### 3.8 Keeper 가 Slack 메시지에 반응을 단다

`keeper_surface_react` 가 `surface` 로 커넥터를 고른다(`discord`, `slack`). Slack 은 `reactions.add` 를 부른다.

- 본문은 JSON `{channel, timestamp, name}` 이다. `timestamp` 는 메시지의 `ts` 다.
- Keeper 는 그 `ts` 를 두 곳에서 본다. Slack 턴의 채널 맥락은 Discord 처럼 `channel_id`·`thread_ts`·`message_id` 를 보여 준다. `keeper_surface_read` 에서는 `external_message_id` 다. 그 결과의 `ts` 필드는 masc 가 행을 저장한 시각이라 쓰면 안 된다.
- `name` 은 `thumbsup` 같은 이름이다. 피부색은 `thumbsup::skin-tone-2` 처럼 붙인다. 메시지 글에 보이는 `:thumbsup:` 은 콜론을 떼고 보낸다. 이름이 있는지는 Slack 이 판정한다(`invalid_name`).
- 바인딩은 글쓰기와 같다. 연결된 채널, 그리고 이 턴이 온 DM 에만 단다(§3.1). 승인을 기다린 뒤에는 바인딩을 다시 읽는다.
- `already_reacted` 는 성공으로 본다. 반응이 이미 달려 있다는 뜻이기 때문이다.
- 속도 제한은 HTTP 429 와 `Retry-After`(초)로 온다. 기다림이 요청 제한 시간 안이면 한 번 기다렸다가 남은 시간으로 다시 보낸다. Discord 반응과 같다. Slack 은 429 로 거절한 호출을 적용하지 않으므로, masc 의 모든 Slack Web API 호출이 `Slack_rest_client.send` 에서 이 규칙을 쓴다. 다시 붙는 일을 상태 기계가 맡는 `apps.connections.open` 과, 서둘러 끝내야 해서 `Return_at_once` 를 고른 스트림 호출은 기다리지 않는다.
- `fatal_error`·`internal_error` 는 Slack 이 일부 적용했을 수 있다고 적은 코드다. 이 둘과 전송 실패만 「적용 여부 모름」으로 남기고, 나머지 `ok=false` 는 적용 전 실패로 본다.

## 4. 하지 않는 것

- `assistant_view`, `assistant.threads.*`, `assistant_thread_started` 는 다루지 않는다.
- 추천 질문을 API 로 바꾸는 기능(`setSuggestedPrompts`)은 넣지 않는다. manifest 의 고정 질문 4개로 시작한다.
- 대화 제목을 masc 가 바꾸는 기능(`agents.sessions.rename`)은 넣지 않는다.
- 봇 토큰으로 채널 기록을 마음대로 읽는 도구는 만들지 않는다. 묻는 사람이 못 보는 채널을 Keeper 를 통해 읽게 되기 때문이다.

## 5. 순서

PR 하나는 출력 20k 토큰 안이다. native stack 으로 쌓는다.

| 층 | 내용 | 확인 |
|---|---|---|
| 0 | 이 RFC | 리뷰 |
| 1 | `subtype`·`channel_type` 해석과 DM 턴 시작(1a), DM 연결 행 파일과 Keeper 찾기(1b), 문서 | DM 한 통이 DM 행의 Keeper 턴이 된다. 수정·삭제 이벤트는 ack 되고 턴이 없다 |
| 2 | 연결 route·GraphQL·TUI 의 DM 행(2a-1), 대시보드 「DM 전체」(2a-2), surface post(2b-1), surface read·Connected Surfaces(2b-2) | 대시보드에서 연결하고, Keeper 가 그 DM 에 `keeper_surface_post` 로 글을 올린다 |
| 2c | Slack 반응 도구(§3.8) | Keeper 가 DM 메시지에 반응을 단다 |
| 3 | 세션 상태(`assistant.threads.setStatus` 를 `agents.sessions.setStatus` 로), 정지. 정지 버튼은 세션이 `processing` 일 때만 보여서 세션 상태가 이 층에 온다. 화면 정보는 payload 를 받은 뒤 | 정지 버튼을 누르면 그 턴이 멈추고 세션이 `active` 가 된다 |
| 4 | 스트리밍과 작업 카드, Slack tool trail 삭제 | 도구 3개를 부르는 턴에서 카드 3개가 완료로 바뀌고, 혼잣말이 보이지 않는다 |
| 5 | 피드백 버튼 | 누른 피드백이 지표에 잡힌다 |

## 6. 측정한 것

12-11 에 시험 워크스페이스에 새 `agent_view` 앱을 만들어 쟀다. Socket Mode 로 받은 envelope 와 Web API 응답을 모두 기록했다. 토큰·사용자 ID·팀·채널·앱 ID 를 가린 payload 는 이 절을 더한 PR 본문에 있다.

| 질문 | 결과 |
|---|---|
| DM 에서 `setStatus` 에 `thread_ts` 가 필요한가 | 필요하다. 빼면 `thread_ts_required`, `startStream` 은 `invalid_thread_ts` 다. 채널도 같다 |
| 채널 스레드에도 세션이 생기는가 | 생긴다. `setStatus` 와 채널 스트림이 통과했고, 정지 버튼과 피드백 버튼도 동작했다 |
| 스트리밍한 메시지에 `message_changed` 가 오는가 | 온다. 스트림 하나에 네 번이다. 사용자 메시지의 `agent_session` 변경이 세 번, 봇 메시지 완료가 한 번이다 |
| `chunks` 와 `markdown_text` 를 섞을 수 있는가 | 없다. `streaming_mode_mismatch` 다 |
| 정지 뒤에 덧붙일 수 있는가 | 있다(2회 모두). 메시지에 `ai_context.result_status: "stopped_by_user"` 가 붙는다 |
| 끝난 스트림에 덧붙이면 | `message_not_in_streaming_state` 다 |
| 피드백 클릭의 `actions[].type` | `feedback_buttons` 다 |
| 화면 정보 필드 | 재지 못했다. Messages 탭과 채널 옆 패널 모두에서 `app_context_changed` 가 오지 않았다 |
| `action_token` | 검색 scope 가 없는 앱에는 없었다 |
| 10분이 지난 스트림 | 재지 않았다. 문서대로 `message_not_in_streaming_state` 로 본다 |
| 스트리밍 중인 메시지를 `chat.delete` 로 지우면 | `cant_delete_message` 다. `chat.stopStream` 바로 뒤에 지우면 지워진다(2회 모두, 멈춤과 지움 사이 대기 없음) |
| `in_progress` 카드를 남긴 채 `chat.stopStream` 하면 | 그 카드가 `error` 가 된다. 화면에 ⚠ 로 보이고, 메시지 블록의 `task_card.status` 도 `error` 다 |
| Socket Mode 를 다시 연결하는 동안 보낸 이벤트 | 1~6분 늦게 왔다. DM 두 통이 다시 붙은 뒤에 왔다 |

## 7. 운영자가 할 일

코드가 들어간 뒤 앱 설정에서 한다. masc 는 앱 설정을 바꾸지 않는다.

- 봇 scope 더하기: `reactions:write`(§3.8). 이미 설치한 앱은 다시 설치해야 새 scope 가 토큰에 붙는다
- 봇 이벤트 더하기: `app_context_changed`, `agent_session_stopped`, `agent_session_title_changed`
- Interactivity 켜기(§3.5). Socket Mode 라 요청 URL 은 필요 없다
- `agent_view.suggested_prompts` 에 고정 질문 넣기
- 서버 환경에 그 앱의 `SLACK_APP_TOKEN`·`SLACK_BOT_TOKEN` 넣기

## 8. 열린 질문

- 화면 정보(`app_context_changed`, `context`)는 어떤 화면에서 오는가. 시험 앱에서는 한 번도 오지 않았다.
