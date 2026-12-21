---
rfc: "a-keeper-asks-in-slack-and-a-button-answers"
title: "Slack 에서 시작한 질문은 Slack 에 보이고, 버튼으로 답한다"
status: Draft
created: 2026-12-17
updated: 2026-12-17
author: claude
supersedes: []
superseded_by: null
related: ["a-keeper-uses-slack-to-the-full", "a-keeper-answers-slack-with-rich-blocks-and-files", "ask-answer-is-queued-before-it-is-recorded"]
---

# Slack 에서 시작한 질문은 Slack 에 보이고, 버튼으로 답한다

> 2026-12-22 현재 [Slack 질문과 승인](../guides/slack-keeper-app.ko.md)은 Keeper에 등록된 주인이 처리한다.
> 단일 선택 버튼, 드롭다운, 여러 항목을 모아 보내는 선택이 가능하다. 메시지와 현재 권한을 다시 확인한다.

- 코드 기준: main `719a9c4ce42`.
- **정한 것**: 질문이 돌아갈 곳(D1), Slack 에 질문을 올리는 주체와 모양(D2), 누가 누를 수 있나(D3), 누른 뒤 순서(D4), 하지 않는 것(§4).
- **바뀌는 동작**: Slack 대화 턴에서 `masc_ask` 를 부르면 그 스레드에 질문 메시지가 올라간다. 대시보드에서 답해도 Keeper 는 Slack 스레드로 이어 말한다.

## 0. 요약

운영자가 Slack DM 에서 Keeper 와 이야기하다가 Keeper 가 「A 로 할까요, B 로 할까요?」를 `masc_ask` 로 묻는다.
지금은 그 질문이 대시보드와 TUI 에만 보인다.
운영자는 Slack 을 떠나 대시보드를 열어 답해야 한다.
답을 받은 Keeper 는 대시보드 쪽으로 말하고, Slack 스레드는 거기서 끊긴다.

이 RFC 는 두 가지를 고친다.

1. 질문이 어디서 왔는지 기록한다. 질문 기록에는 이미 `continuation`(답을 돌려보낼 곳) 칸이 있다. 지금은 늘 `Keeper` 로 채운다. Slack 턴에서 온 질문은 그 Slack 스레드로 채운다.
2. masc 가 질문 기록을 읽어 그 스레드에 질문 메시지를 올린다. 선택지는 버튼이다. 운영자가 버튼을 누르면 대시보드 답과 같은 길(`Keeper_ask_answer_wake.answer`)로 답이 기록된다.

질문 기록(ask store)이 권위다. Slack 메시지는 그 기록을 보여 주는 projection 이다.
새 저장소, 새 상태, 새 필드는 만들지 않는다.

## 1. 지금 동작

- **[사실]** `masc_ask` 는 질문을 기록할 때 `continuation` 을 늘 `Keeper_continuation_channel.keeper ~keeper_name` 으로 채운다(`lib/mcp_tool_runtime_ask.ml:156-163`).
- **[사실]** `continuation` 의 문서 뜻은 「답을 돌려보낼 곳」이다. 정할 수 없으면 기본값을 고르지 말고 `Unrouted` 로 남긴다(`lib/keeper/keeper_ask.mli:100-102`).
- **[사실]** 답이 오면 Keeper 큐에 넣는 포인터가 `channel = ask.continuation` 을 싣는다(`lib/keeper/keeper_ask_answer_wake.ml:18`). 그래서 답으로 깬 턴의 `[Reply delivery]` 는 「최종 글은 운영자 화면에 남는다」고 말한다.
- **[사실]** 답을 기록하는 곳은 대시보드 HTTP 길 하나다. `Private_mutate` 권한으로 Keeper 접근을 확인하고, 답한 사람을 `Surface_ref.Dashboard` 로 적는다(`lib/server/server_routes_http_keeper_asks.ml:120-134`).
- **[사실]** 답한 사람의 `surface` 칸은 이미 `Slack { team_id; channel_id; channel_name; thread_ts }` 를 담을 수 있다(`lib/keeper/surface_ref.mli:26-34`).
- **[사실]** Slack 버튼 클릭은 피드백 버튼과 도구 승인 버튼만 읽는다. 나머지는 `Ignored_event "block_actions"` 로 ack 만 하고 버린다(`lib/gate/slack_gateway_state.ml:808-846`).
- **[사실]** 도구 승인은 이미 Slack 버튼으로 된다. Slack 턴이 그 스레드에 승인 메시지를 올리고(`lib/keeper/keeper_chat_slack.ml:2602-2640`), 누른 사람을 `Slack_tool_approval.authorize_actor` 로 판정한다.
- **[사실]** `authorize_actor` 는 누른 사람보다 Keeper 를 먼저 본다. Operator Keeper 가 아니면 누가 눌러도 거절한다(`lib/gate/slack_tool_approval.ml:363-364`). Slack 턴도 Operator Keeper 일 때만 승인 버튼을 올린다(`lib/keeper/keeper_chat_slack.ml:2597-2600`).
- **[사실]** Person Keeper 는 답으로 깬 자율 턴을 열지 못한다. `Ask_answered` 가 허용 목록에 없다(`lib/keeper/keeper_agent_run.ml:450-472`).
- **[사실]** 질문 하나의 선택지 수와 라벨 길이에 masc 상한은 없다. 중복 검사는 `choice_id` 만 본다(`config/tools/masc_ask.toml`, `lib/keeper/keeper_ask.ml`).
- **[사실]** `Choices_only` 질문도 글 답을 받는다(`lib/keeper/keeper_ask.ml:172-179`).
- **[사실]** `keeper_surface_post` 는 `blocks` 의 `type` 만 확인한다. Keeper 는 어떤 `action_id` 든 쓸 수 있다(`lib/keeper/keeper_surface_post.ml:343-385`).

Slack 문서(2026-12-17 읽음):

| 항목 | 값 | 출처 |
|---|---|---|
| `actions` 블록 | 요소 25개까지. 버튼·라디오·체크박스·셀렉트 등 | [actions block](https://docs.slack.dev/reference/block-kit/blocks/actions-block) |
| 버튼 | 글자 75자(약 30자에서 잘려 보임), `value` 2,000자, `action_id` 255자 | [button](https://docs.slack.dev/reference/block-kit/block-elements/button-element) |
| 라디오·체크박스 | 메시지에 쓸 수 있다. 선택지 10개까지 | [radio](https://docs.slack.dev/reference/block-kit/block-elements/radio-button-group-element), [checkboxes](https://docs.slack.dev/reference/block-kit/block-elements/checkboxes-element) |
| 글 입력 | `input` 블록 안에만 둔다. `dispatch_action` 을 켜면 Enter 마다 `block_actions` 가 온다 | [plain_text_input](https://docs.slack.dev/reference/block-kit/block-elements/plain-text-input-element) |
| 클릭 payload | `user`, `channel`, `container.message_ts`, `actions[]`(눌린 버튼의 `text`·`value`), `state` | [block_actions](https://docs.slack.dev/reference/interaction-payloads/block_actions-payload) |
| `state.values` | 「모든 stateful 요소를 담는다」고만 쓴다. 키 모양은 문서에 없다 | 같은 곳 |
| 메시지 고치기 | `chat.update` 로 봇이 올린 메시지의 블록을 바꾼다. `chat:write` 로 된다 | [chat.update](https://docs.slack.dev/reference/methods/chat.update) |
| ack | 3초 안에 | [handling user interaction](https://docs.slack.dev/interactivity/handling-user-interaction) |

## 2. 무엇이 안 되나

- 운영자가 Slack 에서 받은 질문에 Slack 에서 답할 수 없다.
- 대시보드에서 답해도 Keeper 는 Slack 으로 돌아오지 않는다. 운영자는 Slack 에서 「그래서?」를 다시 물어야 한다.
- Keeper 가 직접 `blocks` 로 버튼을 그려도 클릭은 버려진다(§1). 화면의 질문·라벨과 기록되는 값이 다를 수 있어 그대로 받아도 안 된다.

## 3. 결정

### D1. 질문은 그 질문을 낳은 턴의 대화로 돌아간다

- `masc_ask` 는 도구를 부른 턴의 `continuation` 을 질문 기록의 `continuation` 에 적는다.
  - Slack 대화 턴이면 그 Slack 스레드다.
  - 일정·답으로 깬 턴이면 그 턴의 origin 이다(`Keeper_wake_reply_delivery` 가 쓰는 값).
  - 그 origin 이 Slack 대화일 때만 적는다. 다른 커넥터의 답은 채널 없는 일과 한 턴에 묶일 수 있고, 그러면 깬 턴이 돌아갈 대화를 잃는다.
  - 대시보드 턴, Slack 이 아닌 커넥터 턴, 다른 Keeper 가 맡긴 턴, origin 이 없는 턴은 지금처럼 물은 `Keeper` 다.
- 턴의 `continuation` 은 이미 넘기는 `source_turn_ref` 와 같은 길로 `masc_ask` 에 넘긴다.
- 그러면 답으로 깬 턴의 `[Reply delivery]` 가 Slack 스레드를 가리킨다. Keeper 는 `keeper_surface_post` 로 그 스레드에 이어 말한다. 대시보드에서 답해도 같다.

`continuation` 은 문서 뜻 그대로 쓴다. 새 칸이 아니다.

### D2. masc 가 질문 기록을 읽어 Slack 에 올린다

- 질문을 기록한 직후, `continuation` 이 Slack 이면 masc 가 그 스레드에 질문 메시지를 올린다.
  - 올리는 길은 `keeper_surface_post` 가 쓰는 배달 함수다. 채널 턴과 wake 턴이 같은 길을 쓴다.
  - 그 함수의 승인 절차도 그대로 거친다. 질문만 건너뛰게 하면 wake 턴의 Keeper 가 승인 없이 Slack 에 말하는 길이 생긴다. 모든 글을 사람이 승인하는 설정이면 Slack 글은 승인 뒤에 올라가고, 그동안 질문은 대시보드에 있다. 승인 전에 답이 오거나 Keeper 가 질문을 거둬도 대기 중인 글은 거두지 않는다. 그 뒤에 승인하면 이미 닫힌 질문이 Slack 에 올라간다.
  - 메시지는 기록에서 만든다. Keeper 가 쓴 블록을 쓰지 않는다.
- 올리기에 실패해도 질문은 기록된 채로 남는다. 도구 결과의 `slack_post` 에 `posted`, `waiting_for_approval`, `not_posted`, `unconfirmed` 중 하나와 이유를 싣는다. Keeper 는 그 사실을 안다.
- 메시지 모양은 아래 표로 정한다. 닫힌 합타입이고, 위에서부터 처음 맞는 줄을 쓴다.

| 조건 | Slack 메시지 | 층 |
|---|---|---|
| 누를 수 있는 사람이 없다(아래) | 질문 글과 「대시보드에서 답해 주세요」 한 줄. 버튼 없음 | A2a |
| 질문 1개, `Single`, 선택지 1~25개, 모든 라벨이 75자 이하이고 서로 다르다 | `header`(질문 header), 본문(`context` 와 prompt), 선택지마다 버튼 하나인 `actions` 블록, 「글로 답하려면 대시보드에서 답해 주세요」 한 줄. 버튼은 한 번 누르면 답이다 | A2b |
| 그 밖(`Multi`, 질문 여러 개, 선택지 26개 이상, 글만 받는 질문, 긴 라벨, 같은 라벨) | 질문 글과 「대시보드에서 답해 주세요」 한 줄. 버튼 없음 | A2a |
| 셋째 줄 가운데 라디오·체크박스·글 입력으로 그릴 수 있는 것 | 그 입력과 「답 보내기」 버튼 | B2(M1 뒤) |

- **누를 수 있는 사람이 있다**는 것은 둘을 모두 채운다는 뜻이다. 도구 승인과 같은 조건이다.
  - Operator Keeper 다.
  - Slack 계정 연결을 쓰는 설치이거나, 그 연결의 `trigger_policy` 에 `user_only` 운영자가 있다.
- Person Keeper 는 이 RFC 범위 밖이다. 질문 글과 대시보드 안내만 올린다. 소유자가 Slack 에서 답하게 하려면 `Ask_answered` 로 깬 턴부터 열려야 하므로 따로 정한다.
- 25개와 75자는 Slack 상한이다. masc 가 따로 정한 수가 아니다. 긴 라벨은 자르지 않는다. 자르면 사람이 본 글자와 기록이 달라진다.
- 글 답 안내는 `free_text` 값과 상관없이 붙인다. 글 답은 어느 질문이나 받는다(§1).
- 질문과 `context` 는 승인 메시지와 같은 길로 다룬다. 비밀을 가리고, mrkdwn 을 이스케이프하고, 블록 글자 상한을 지킨다.
- 버튼 글자는 `plain_text` 라 이스케이프하지 않고 기록된 라벨 그대로 보낸다. `&` 를 `&amp;` 로 바꿔 보내면 D4 의 라벨 확인에서 정상 버튼이 거절될 수 있다. 비밀을 가려 라벨이 달라지면 버튼을 만들지 않고 셋째 줄로 보낸다.
- 버튼 `action_id` 는 `masc_ask_choice:<n>`, `value` 는 `{keeper, ask_id, question_id, choice_id}` 를 담은 짧은 JSON 이다. 해석은 `Slack_tool_approval.of_value` 처럼 엄격하게 한다. 모르는 모양은 거절한다.
- **Keeper 는 질문 버튼을 그릴 수 없다.** Keeper 가 쓴 `blocks` 를 보내기 전에, 안쪽 요소까지 모든 `action_id` 를 클릭 해석에 쓰는 바로 그 함수로 읽는다. 질문 버튼으로 읽히는 것이 하나라도 있으면 메시지 전체를 거절하고 이유를 Keeper 에게 돌려준다.
  - Keeper 가 쓴 블록을 masc 가 봇 토큰으로 보내는 길은 `keeper_surface_post` 의 `blocks` 인자 하나다(`Keeper_surface_post.blocks_of_args`). 답 글에서 나온 블록은 masc 가 만들어 `action_id` 를 Keeper 가 적을 수 없다(`lib/keeper/keeper_chat_slack.ml`). 템플릿으로 채운 블록을 보내는 길이 생기면 같은 검사를 거친다.
  - 이것이 없으면 「회의를 3시로 할까요?」 밑에 「운영 DB 를 지울까요?」의 「네」 버튼을 붙일 수 있다. 라벨이 같아 D4 의 라벨 확인을 통과한다.
  - 이 거절은 masc 를 거치는 글에만 통한다. Slack 계정을 연결한 Keeper 는 사용자 토큰으로 `chat.postMessage` 를 직접 부를 수 있다(`config/identity/slack.toml`). 그렇게 올린 버튼은 D4 의 3번이 클릭 때 거절한다.

### D3. 누를 수 있는 사람은 도구 승인과 같다

- 질문 답은 운영자의 결정이고, 대시보드 길도 `Private_mutate` 권한을 요구한다(§1).
- 그래서 클릭한 사람은 `Slack_tool_approval.authorize_actor` 로 판정한다. 같은 `presser` 규칙(Slack 계정 연결, `user_only` 운영자)을 쓴다.
- 권한이 없으면 누른 사람에게만 이유를 보인다(ephemeral). 메시지와 질문은 그대로 둔다.
- 워크스페이스·DM 경계는 리치 RFC §3.6 의 확인을 그대로 쓴다(앱의 Keeper 와 value 의 `keeper` 가 같아야 한다, `team_id` 가 같아야 한다).

### D4. 누른 뒤 순서

1. 3초 안에 ack 한다.
2. `value` 를 해석하고 D3 로 사람을 판정한다.
3. 클릭이 기록과 맞는지 본다. 하나라도 다르면 거절한다.
   - payload 의 워크스페이스·채널·스레드가 질문 기록의 `continuation` 과 같다. 다른 대화로 옮겨진 버튼을 막는다.
   - 눌린 버튼의 글자(`actions[].text`)가 기록된 선택지 `label` 과 같다. 사람이 본 글자와 기록이 같음을 확인한다.
   - 버튼이 든 메시지를 masc 의 봇이 올렸다. payload 의 `message.user` 를 그 앱의 봇 사용자 id 와 맞춰 본다. 사용자 토큰으로 올린 메시지에서 이 값이 어떻게 오는지는 Slack 문서에 없다. 봇 토큰 글과 사용자 토큰 글의 클릭 payload 를 재서 두 값이 갈리는 것을 확인한 뒤에만 A2b 를 병합한다. 갈리지 않으면 올린 메시지의 ts 를 질문 기록에 남기는 안으로 바꾼다.
   - 올린 메시지를 따로 기억하지 않는다. 확인에 필요한 값은 질문 기록과 payload, 봇 정보에 있다. 서버를 다시 시작해도 버튼은 그대로 쓸 수 있다.
4. `Keeper_ask_answer_wake.answer` 를 부른다. 답한 사람은 `{ surface = Slack { team_id; channel_id; channel_name = None; thread_ts }; actor_id = Some <Slack user id>; display_name = None }` 이다.
   - 포인터를 먼저 넣고 답을 기록하는 순서, 이미 답한 질문·거둔 질문·틀린 선택지 거절은 모두 그 함수가 한다(RFC ask-answer-is-queued-before-it-is-recorded).
5. 결과에 따라 Slack 메시지를 고친다(`chat.update`, 메시지 위치는 payload 의 `channel.id`·`container.message_ts`).

| 결과 | 메시지 | 누른 사람에게 |
|---|---|---|
| `Ok` | 버튼 줄을 「<@U…> 님이 「라벨」로 답했어요」 한 줄로 바꾼다 | 없음 |
| 이미 답함(대시보드 등) | 기록의 답으로 같은 한 줄을 만든다 | 「이미 답한 질문이에요」 |
| 거둠 | 「Keeper 가 질문을 거뒀어요」 한 줄 | 같은 말 |
| `Answer_recorded_unconfirmed` | 그대로 | 「답이 저장됐을 수 있어요. 대시보드에서 확인해 주세요」. 거절이라고 말하지 않는다 |
| `Keeper_intake_held`, `Keeper_queue_unavailable` | 그대로 | 「아직 기록되지 않았어요. 잠시 뒤 다시 눌러 주세요」 |
| 그 밖의 거절 | 그대로 | 거절 이유 |
| `chat.update` 실패 | 그대로 | 답은 기록됐다는 말. 실패는 로그 |

- 같은 클릭이 다시 와도 두 번째는 「이미 답함」으로 끝난다. 답은 하나만 기록된다.
- 대시보드에서 먼저 답하면 Slack 버튼은 남는다. 누군가 누를 때 위 표의 둘째 줄로 정리된다. 대시보드 답이 Slack 메시지를 고치는 연결은 만들지 않는다.

## 4. 하지 않는 것

- Keeper 가 질문 메시지를 직접 그리게 하지 않는다. 기록과 화면이 어긋날 길을 만들지 않는다.
- Slack 에서 올린 질문을 다른 채널·DM 에 퍼뜨리지 않는다. 질문은 그 질문을 낳은 대화에만 보인다.
- 손님은 답할 수 없다. 누른 사람 판정은 손님 허가를 보지 않고 계정 연결만 본다. 손님 walk 는 도구 없이 돌아서 `masc_ask` 도 부르지 못한다(`lib/keeper/keeper_slack_guest_walk.mli`).
- 질문이 열려 있다고 Keeper 를 멈추거나 재촉하지 않는다. 지금처럼 답은 다음 wake 로 간다.
- 올린 Slack 메시지 ts 를 저장하지 않는다. D2 의 발송 거절과 D4 의 3번이 그 일을 대신한다.
- 계정 연결을 켰지만 그 Keeper 를 바꿀 수 있는 사람이 아무도 연결하지 않은 설치에서는 누를 수 없는 버튼이 올라간다. 누르면 이유가 보이고 대시보드에서는 답할 수 있다. 받아들이는 한계다.
- 질문을 기록한 뒤 Slack 에 올리기 전에 서버가 꺼지면 다시 올리지 않는다. Slack 에는 질문이 없고 대시보드와 TUI 에는 남는다. 받아들이는 한계다.

## 5. 순서

| 층 | 내용 | 확인 |
|---|---|---|
| A1 | D1. 질문의 `continuation` 을 턴에서 받는다 | Operator Keeper 의 Slack DM 턴에서 부른 `masc_ask` 를 `masc_ask_status` 로 보면 `continuation` 이 그 DM 스레드다. 대시보드에서 답하면 깬 턴이 그 스레드에 `keeper_surface_post` 로 말한다 |
| A2a | D2. 모든 질문을 글로만 올린다(D2 표의 셋째 줄) | Slack DM 턴에서 부른 `masc_ask` 의 질문 글이 그 스레드에 보인다. 모든 글을 사람이 승인하는 설정이면 승인 대기에 그 글이 있고 Slack 에는 아직 없다. Slack 연결이 없으면 결과가 `not_posted` 이고 질문은 남아 있다 |
| A2b | D2 표의 둘째 줄, D3, D4 | 선택지 3개 질문이 DM 에 버튼으로 뜬다. 운영자가 누르면 `masc_ask_status` 에 Slack 답한 사람이 있고, Keeper 가 같은 스레드에 이어 말한다. 운영자 아닌 사람이 누르면 그 사람에게만 거절이 보이고 질문은 열려 있다. Person Keeper 질문과 76자 라벨 질문에는 버튼이 없다. Keeper 가 `blocks` 안쪽에 질문 버튼을 넣으면 메시지가 나가지 않는다. 다른 스레드에서 온 클릭과 봇이 올리지 않은 메시지의 클릭은 거절된다. 이모지와 `&` 가 든 라벨이 payload 에 어떤 글자로 돌아오는지 잰 값이 PR 에 있다 |
| M1 | 메시지 안 라디오·체크박스·글 입력의 `state.values` 실측 | 「답 보내기」 클릭 payload 에 세 요소 값이 `block_id`·`action_id` 별로 있는지 연습 앱 DM 에서 잰다 |
| B2 | D2 표의 마지막 줄 | M1 결과가 PR 에 있고, 질문 2개(하나는 `Multi`, 하나는 글) 질문에 Slack 안에서 답한다 |

A1 이 먼저다. A1 만으로도 대시보드 답이 Slack 으로 돌아온다.

## 6. 열린 질문

- 일정으로 깬 턴의 origin 이 Slack 일 때 질문을 그 스레드에 올리는 것이 맞나. 사람이 그 대화를 이미 떠났을 수 있다. A1 은 그대로 따르고, 쓰임을 본 뒤 다시 본다.
- 버튼 글자가 30자 넘게 잘려 보이면 사람은 뒤를 못 본다. 선택지 `description` 을 본문에 같이 적을지는 A2b 화면을 보고 정한다.
