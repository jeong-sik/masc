---
rfc: "a-connector-reply-is-the-turns-answer"
title: "커넥터 답장에는 그 턴의 답만 남는다"
status: Draft
created: 2026-12-04
updated: 2026-12-25
author: claude
related: ["a-turn-closes-at-a-typed-end", "a-keeper-takes-every-waiting-message-in-one-turn"]
---

# RFC: 커넥터 답장에는 그 턴의 답만 남는다

12-04 한 Keeper 가 Discord 메시지에 답하는 턴에서 도구를 10번 불렀다.
그 사이사이 쓴 혼잣말 6개와, 운영자에게 하듯 쓴 마지막 보고(970B)가 한 메시지로 채널에 나갔다.
같은 Keeper 의 다른 턴에서는 `keeper_surface_post` 로 답을 보냈는데, 그 앞에 쓴 서문도 따로 채널에 남았다.

이 RFC 는 Discord·Slack 채널에 무엇이 남는지 정한다.
남는 것은 서버가 이미 정해 두는 그 턴의 답(`Reply_details.reply`) 하나다.
진행 중에는 글이 차오르는 화면을 유지하고, 도구 호출로 이어진 글은 화면에서 뺀다.

- 이슈: #57193. 같은 증상의 앞선 이슈는 #29494 다.
- 근거 기준: 코드는 main `410e0c79dc1` 에서 읽었다.

## 0. 요약

- **[사실]** Discord·Slack 어댑터는 run 의 `Text_delta` 를 전부 이어 채널 답으로 보낸다(`lib/keeper/keeper_chat_reply_text.mli`, #54989).
- **[사실]** 서버는 그 턴의 답을 `Reply_details.reply` 로 정해 보낸다. 이 값은 마지막 provider 응답의 글이다(`keeper_agent_run.ml` 의 `text_of_content result.response.content`). Telegram·iMessage 는 이 값만 보낸다(`keeper_chat_run_signal.ml:63-70`).
- **[사실]** Keeper 입력의 `[External channel context]` 블록(`lib/gate_keeper_backend.ml:66`)과 프롬프트에는 답이 어떻게 전달되는지가 없다.
- **[결정]** 채널에 남는 답은 `Reply_details.reply` 하나다. 글 내용으로 거르지 않고 이벤트 구조로만 정한다(운영자, 12-04).
- **[결정]** 글이 차오르는 화면은 유지한다. 도구 호출로 이어진 글은 잠깐 보였다가 빠진다(운영자, 12-04).
- **[제안]** 공용 상태 모듈 하나, Discord·Slack 어댑터 고침, Keeper 입력 블록에 전달 규칙 한 단락.

## 1. 사건

한 run 의 event log(`<base-path>/.masc/keeper_chat_events/<keeper>/discord-msg-<id>.jsonl`)를 시간순으로 풀었다.

| provider 응답(scope) | text | 그 뒤 |
|---|---|---|
| 1, 2, 4, 8, 9, 10 | 46~152B 서술("바로 답할게", "여섯 번째는 없어") | `keeper_surface_read` |
| 3, 5, 6, 7 | 없음 | `keeper_surface_read` |
| 11 | 970B 운영자용 보고 | 끝, `turn_outcome = visible_reply` |

채널 글은 scope 1·2·4·8·9·10·11 의 text 를 빈 줄로 이은 것에 도구 목록을 붙인 것과 같았다.
thinking 블록(최대 8KB)은 하나도 나가지 않았다.
2000자를 넘어서 두 번째 메시지는 도구 목록 코드 블록 한가운데에서 시작했다.

마지막 보고에는 "보내려던 답 (다음 턴 첫 호출로 채널에 보낼 게)" 같은 문장이 있었다.
Keeper 는 「답은 `keeper_surface_post` 로 보내고, 글은 운영자에게 가는 보고」라고 믿었다.
그 Keeper 의 최근 Discord 턴 10개는 글로 답한 턴 6개, `keeper_surface_post` 로 답한 턴 3개, 재시작으로 끊긴 턴 1개였다.
같은 Keeper 가 두 방식을 섞어 썼다.

## 2. 지금 모양

| 어댑터 | 진행 중 | 끝에 보내는 것 | 도구로 답한 턴 |
|---|---|---|---|
| Discord (`keeper_chat_discord.ml`) | 모든 `Text_delta` 를 이어 한 메시지에 POST·PATCH | 이어 붙인 글 + 도구 목록(:424) | 서문을 이미 올렸으면 서문 + 도구 목록으로 PATCH(:434, :476) |
| Slack (`keeper_chat_slack.ml`) | Discord 와 같음 | 이어 붙인 글 + 도구 목록 + blocks(:677) | 초안을 지운다(:724) |
| Telegram | 없음 | `Reply_details.reply` | 아무것도 안 보낸다 |
| iMessage | 없음 | `Reply_details.reply` | 아무것도 안 보낸다 |

대시보드는 #24267 부터 「도구 호출이 뒤따르는 글은 중간 진행」으로 보고, 각 provider 응답을 따로 보여 준다.
#34916 은 저장 기록과 대시보드에서 종단 도구의 곁말을 뺐지만, "이미 흘려보낸 글은 되돌리지 않는다" 고 적고 커넥터는 남겨 두었다.
#29494 는 「어디까지가 계약인지 먼저 정하자」고 했다. #54989 는 응답 사이에 빈 줄만 넣었다.

## 3. 계약

1. 채널에 남는 답은 그 턴의 `Reply_details` 가 정한다. 판정은 `Keeper_chat_blocks.connector_projection` 을 그대로 쓴다. direct reply 경로(`Keeper_tool_surface_ops.direct_reply_projection`)도 같은 함수를 쓴다.
   - `Visible_reply` 이고 글이 있으면 그 `reply` 가 남는다.
   - `No_visible_reply`·`Terminal_effect_settled` 이면 답이 남지 않는다.
   - `Continuation_checkpoint` 는 상태 글이 남는다. Discord 는 지금까지 checkpoint 에서 쌓인 글을 보냈는데, 이제 상태 글을 보낸다.
   - `Awaiting_gate_approval` 은 승인을 기다리며 멈춘 run 이다. Keeper 가 쓴 `reply` 가 있으면 그 글이 남고, 없으면 상태 글이 남는다. 그 글은 답이 아니다. 답은 승인 뒤에 이어지는 run 이 쓴다. 그래서 평가 버튼을 붙이지 않고, 손님 답 검토가 필요한 채널에는 보내지 않는다(12-25).
     그 run 이 만든 파일도 같이 나간다. 이어지는 run 은 앞 run 의 파일을 다시 알리지 않으므로, 지금 보내지 않으면 채널에 가지 않는다. 승인 대기로 멈춘 run 은 지금까지 `Continuation_checkpoint` 로 끝나 파일을 보내 왔고, 그 동작을 그대로 둔다.
   - `Handed_to_next_turn` 은 승인은 결정됐지만 그 대화를 이어 갈 수 없어서, 결정을 Keeper 의 다음 턴에 넘기고 끝난 요청이다(12-25). 답은 다음 턴이 쓴다. 그래서 채널에는 아무것도 보내지 않고 실패로도 적지 않는다. 요청이 끝나는 대로 Keeper 를 깨운다.
   - `Reply_details` 없이 run 이 끝나면 서버가 직접 쓴 글(`Server_text`)만 남는다. 이런 글은 재조정이 필요한 끝의 안내뿐이다(`server_routes_http_keeper_stream.ml` 의 `Stream_reconciliation_required`). 그 밖에(취소) 답이 남지 않는다.
2. 진행 중 미리보기는 지금 열린 provider 응답의 글이다.
   - 새 provider 응답의 글이 오면 미리보기를 그 글로 바꾼다.
   - `Tool_call_start`·`Native_tool_start` 가 오면 미리보기 글을 비운다. 그 응답은 도구 호출로 이어졌다.
   - 판정은 이벤트 종류와 `response` 꼬리표로만 한다. 글 내용, 반복 횟수, 시간은 보지 않는다(헌법 `string_matching`·`magic_number`, #45313).
3. 도구 목록은 지금처럼 답 뒤에 붙는다. 답이 없는 턴에는 붙지 않는다(#54933).
4. Keeper 는 입력 블록에서 이 규칙을 듣는다.

미리보기 글이 언제 서술인지는 그 응답이 도구 호출로 이어지는 순간에야 알 수 있다.
Agent Core 는 provider 가 정상 끝을 알려도 도구 블록이 있으면 도구 요청으로 바꾼다(`RFC-a-turn-closes-at-a-typed-end` §2.1).
그래서 서술은 도구 호출이 시작될 때까지 잠깐 보인다. 첫 POST 알림에 서술 앞부분이 찍힐 수도 있다.
운영자는 차오르는 화면을 위해 이 비용을 받아들였다.

## 4. 설계

### 4.1 `Keeper_chat_reply_draft`

`lib/keeper/keeper_chat_reply_draft.ml(i)` 를 새로 두고, Discord 와 Slack 이 같이 쓴다.
`Keeper_chat_reply_text` 는 쓰는 곳이 없어지므로 지운다.

```ocaml
type preview =
  | Nothing_open
  | Writing of { response : Keeper_chat_events.text_response; text : string }

type t = { preview : preview; settled : Keeper_chat_blocks.connector_projection option }

val final : t -> Keeper_chat_blocks.connector_projection option
```

- `Text_delta`(response ownership 을 통과한 것): 같은 `response` 면 글을 덧붙이고, 다르면 새 `Writing` 으로 바꾼다.
- `Tool_call_start`·`Native_tool_start`: `Nothing_open`.
- `Agent_core_runtime_attempt_started`: `Nothing_open`. 정해진 답은 그대로 둔다. `Run_started` 는 처음 상태다.
- `Reply_details`: `settled` 에 `connector_projection` 결과를 둔다.
- `final`: `settled` 가 있으면 그것이다. 없으면 열린 `Server_text` 글만 답이고, 나머지는 `None` 이다.

### 4.2 Discord

- 초안 메시지는 미리보기 글이 처음 보일 때 만든다. 글 없이 도구만 쓴 턴은 지금처럼 아무것도 안 보낸다.
- 초안 내용은 미리보기 글과 지금까지의 도구 목록이다. 서술이 빠져도 메시지가 비지 않는다.
- `Run_finished`:
  - `Connector_text r`·`Connector_status`: 그 글 + 도구 목록으로 초안을 고치거나 새로 보낸다. 지금의 nonce 재시도 규칙은 그대로 둔다.
  - `Connector_no_visible_reply`, 또는 `final` 이 `None`: 초안이 있으면 지운다. POST 가 id 없이 실패한 초안은 그대로 둔다. nonce 창이 지난 뒤 다시 물으면 지우려고 새 메시지를 만들게 된다.
- `Tool_call_start`·`Native_tool_start` 로 서술이 빠질 때, Discord 가 서술을 보여 주고 있으면 그 편집은 건너뛰지 않는다. 편집 간격의 남은 시간을 기다린 뒤 고친다. 도구가 도는 동안 서술이 남지 않게 하고, 편집 한도(5초에 5번)도 넘지 않는다. 화면에 안 올라간 서술은 고칠 것이 없어 다른 편집처럼 간격을 따른다.
- `Agent_core_runtime_attempt_started` 로 미리보기가 비면 화면도 같은 규칙으로 바로 고친다. 끊긴 시도의 서술이 다음 시도의 첫 글까지 남지 않는다.
- 끝 편집, 초안 지우기, 오류 글은 429 를 한 번 기다린다(`Discord_rest_client.with_rate_limit_wait`). 마지막 기회라 실패하면 미리보기가 채널에 남는다.
- 종료 이벤트(`Run_finished`·`Event_error`) 없이 버스가 닫히면 초안을 지운다. 그 턴에는 답이 없다. 정산은 종료 이벤트가 없었다는 오류다.
- `Event_error`: 초안이 있으면 초안을 오류 글로 바꾸고, 없으면 지금처럼 새로 보낸다.
- 나누기: 답 글만 2000자 한도로 자른다. 도구 목록은 자르지 않고, 마지막 조각에 안 들어가면 따로 한 메시지로 보낸다. 도구 목록은 최대 8행이라 한 메시지에 들어간다.
- `Discord_rest_client.delete_message` 를 더한다(`DELETE /channels/{channel.id}/messages/{message.id}`).

### 4.3 Slack

같은 모듈을 쓴다. 끝 규칙과 서술 빼기는 Discord 와 같다. 편집 간격은 3초이고, 간격 안의 편집은 남은 시간을 기다린다.

- 결과는 `Reply_details` 로만 정한다. 게시 영수증(`External_effect_completed`)을 보고 먼저 지우지 않는다. 영수증은 checkpoint 턴에도 붙어서, 그것만 보면 상태가 사라진다.
- 답 없이 끝난 턴의 링크·이미지·오디오 blocks 는 따로 나간다. Discord 가 도착할 때 보내는 것과 맞춘다. `Terminal_effect_settled` 턴은 효과가 답을 냈으므로 blocks 도 내지 않는다.
- 상태는 block 하나로 나가고, 글 자리에 도구 목록이 온다.

### 4.4 Keeper 가 듣는 규칙

`Gate_keeper_backend.contextualize_message` 가 커넥터 턴의 블록에 `[Reply delivery]` 단락을 붙인다.
문장은 `config/prompts/keeper.md` 에 둔다. 금지문 없이 사실만 쓴다.

> Your reply to this message is the text of your final response, the one written after your last tool call. Text written before or between tool calls may show while it streams, then leaves the channel. When keeper_surface_post succeeds, that post ends the turn and no reply text follows. A turn that stops for an approval sends the text of its final response, and the turn that resumes with the decision sends its own. A turn that pauses to wait for another later event leaves at most a status line, not reply text. A final response with neither text nor media is recorded as a failed reply.

마지막 문장은 직접 답 경로의 `Server_keeper_chat_rows.shows_nothing` 이다. 글도 미디어도 없으면 서버가 실패로 기록하고 채널에는 오류 글이 간다.

Telegram·iMessage 는 이미 이렇게 동작하므로 네 커넥터 모두에 붙인다.

### 4.5 나중 차례에 오는 결과 (#57328)

12-05 Discord 에서 Keeper 에게 "백그라운드로 명령을 돌리고 끝나면 알려 달라"고 했다.
Keeper 는 `Execute`(`run_in_background: true`)를 부르고 "끝나면 알려줄게"로 턴을 끝냈다.
명령이 끝나자 Keeper 는 `tool_result_ready` 로 깨어 결과를 맞게 읽었다.
그런데 깬 턴의 마지막 글은 운영자 화면에만 남았고, 채널에는 아무것도 오지 않았다.

- **[사실]** 깨우는 값 `Tool_result_ready` 는 결과 기록(receipt) id 만 든다. `continuation_channel_of_payload` 가 `None` 을 돌려주므로 깬 턴에는 `continuation_channel` 이 없다(`keeper_event_stimulus.ml`).
- **[사실]** 깬 턴은 커넥터 메시지에서 시작한 턴이 아니라 어댑터가 붙지 않는다. 마지막 글은 채널로 가지 않는다. 채널에 닿는 길은 `keeper_surface_post` 뿐이다.
- **[사실]** 깬 턴의 입력에는 "reactive turn (external stimulus)" 와 깬 이유만 있다. 맥락 안의 전달 규칙은 앞 커넥터 턴의 `[Reply delivery]` 하나라서, Keeper 는 이번 마지막 글도 채널로 간다고 믿었다. 최근 대화에는 그 요청과 약속이 들어 있었다.
- **[결정]** 깬 턴의 글을 서버가 채널에 자동으로 올리지 않는다. 어디에 알릴지는 Keeper 가 맥락을 보고 정한다(운영자, 12-05).
- **[결정]** 휴리스틱과 하드코딩을 쓰지 않는다(운영자, 12-05). 경로는 타입이 정한 값으로만 나른다.

설계는 다음과 같다.

1. 결과 기록은 그 결과를 만든 턴의 `Keeper_continuation_channel.t` 를 `origin` 으로 적는다. 채널이 없으면 이유를 단 `unrouted` 로 적는다. 필드가 필수라 결과를 쓰는 곳(백그라운드 `Execute`, Codex·official-client 가 받지 못한 결과, 예약 결과)이 모두 값을 정해야 컴파일된다.
2. `Tool_result_ready` 는 receipt id 와 그 `origin` 을 같이 든다. 깬 턴은 `origin` 에서 `continuation_channel` 을 얻는다.
3. 깬 턴의 입력 메시지 끝에 `[Reply delivery]` 를 붙인다. 이 턴의 마지막 글이 운영자 화면에만 남는다는 사실과 일이 시작된 채널을 적는다. 커넥터 턴이 같은 이름의 안내를 메시지 옆에 두는 것과 같은 자리다. 채널이 있는지, 그 채널에 `keeper_surface_post` 가 닿는지를 빠짐없이 나눠 문장을 고르고, 문장은 `config/prompts/keeper.md` 에 둔다.

12-06 실측으로 3번의 자리를 옮겼다. 첫 구현은 이 사실을 World State 의 `### Autonomous Trigger` 아래에 두었다. Discord 에서 같은 요청을 다시 하자 1·2번은 맞게 동작했다. 결과 기록의 `origin` 과 깬 턴의 채널이 그 Discord 채널이었다. 그런데 Keeper 는 도구를 부르지 않고 "끝났어 …" 라는 마지막 글만 썼다.

- **[사실]** 그 문장은 약 31KB 인 World State 블록의 앞쪽 13% 지점에 있었다. 모델이 바로 이어 답하는 입력 메시지(자율 턴 안내문)에는 없었다.
- **[사실]** 그 세션에는 커넥터 턴이 여러 번 쌓여 있었다. 그 턴마다 메시지 옆의 `[Reply delivery]` 가 "마지막 글이 답장이다"라고 적었다.
- **[결정]** 문장을 깬 턴의 입력 메시지 끝으로 옮기고 World State 에서는 뺀다(운영자, 12-06). 판단은 그대로 Keeper 가 한다.

입력 메시지는 대화 기록에 남는다. 그래서 기록 안에서도 자율 턴마다 마지막 글이 어디로 갔는지가 보인다. 다음 요청 크기 예측(`Keeper_next_request_forecast`)도 같은 문장을 센다.

버린 대안:

| 대안 | 버린 이유 |
|---|---|
| 깬 턴의 마지막 글을 서버가 그 채널에 올린다 | 어디에 알릴지를 서버가 정한다. Keeper 가 맥락을 보고 고르는 규칙과 어긋난다. |
| 끝날 때쯤으로 예약(schedule)을 걸게 한다 | 예약은 그때의 채널을 저장하지만, 끝나는 때를 짐작해야 한다. 안 끝났으면 다시 걸어야 하는 폴링이다. |
| 최근 대화에서 마지막 커넥터 메시지로 채널을 짐작한다 | 휴리스틱이다. 작업이 오래 걸리면 그 사이 대화가 밀려 틀린 채널을 고른다. |
| 깬 턴에 안내 문장만 더한다 | 채널을 맥락에서 찾아내야 한다. 위와 같은 짐작이 모델 안으로 옮겨 갈 뿐이다. |

결과 기록과 event queue 의 저장 모양이 바뀐다. masc 는 옛 모양을 읽는 코드를 두지 않으므로 둘 다 새로 시작한다(`Fresh state required`).

## 5. 버린 대안

| 대안 | 버린 이유 |
|---|---|
| 답은 도구로만 보낸다 | `keeper_surface_post` 는 매번 Gate 를 지난다. 기본 Auto Judge 모드에서 `connector_post` 는 Judge 로 간다(`keeper_gate_readonly.ml:688`). 인자는 Gate 판정 전에 흘러나오므로 인자를 흘려 차오르게 할 수 없다. 지금 글로 답하는 턴은 모두 침묵이 된다. |
| 끝에 한 번에 보낸다 | 서술은 한 글자도 안 보이지만 차오르는 화면이 없어진다. 운영자가 차오름을 골랐다. |
| 글 내용으로 서술을 거른다 | 헌법 `string_matching` 금지. |
| 빈 줄로만 나눈다(지금) | 서술과 보고가 그대로 나간다. #29494 가 다시 났다. |

## 6. 선행 사례

OpenClaw 는 블록 스트리밍이 꺼진 채널에서 "마지막 도구 호출 뒤의 assistant 글" 을 최종 답으로 고른다.
미리보기 초안은 최종 답으로 고쳐 쓰거나, 진행 표시 모드에서는 최종 답을 보낸 뒤 지운다.
답 없이 끝난 턴도 초안을 지운다.
(https://docs.openclaw.ai/concepts/streaming, https://docs.openclaw.ai/concepts/progress-drafts)

## 7. 스택

| 층 | 내용 |
|---|---|
| 1 | 이 RFC |
| 2 | `Keeper_chat_reply_draft`, Discord 어댑터, `delete_message`, Discord 시험 |
| 3 | Slack 어댑터와 시험, `Keeper_chat_reply_text` 삭제, `cut_reply.mli` 주석 |
| 4 | `[Reply delivery]` 단락, `keeper.md` section, 시험 |

## 8. 검증

어댑터 수준 시험(가짜 transport)으로 본다.

1. 서술 → 도구 호출 → 마지막 답: 도구 호출 뒤의 모든 편집과 최종 글에 서술이 없다. 최종 글은 `Reply_details.reply` + 도구 목록이다.
2. 서문 → `keeper_surface_post` 성공: Discord 초안이 지워지고 서문 PATCH 가 없다.
3. 서술 → `No_visible_reply`: 초안이 지워진다.
4. 긴 답 + 도구 목록: 어떤 메시지도 도구 목록 가운데에서 시작하지 않는다.
5. 글 없는 도구 턴: 커넥터 호출이 없다.

병합과 재시작 뒤에는 도구를 부르게 하는 Discord 메시지 하나로 채널 최종 글과 그 run 의 `Reply_details.reply` 를 견준다.

## 9. 남은 것

- 모델이 같은 조회를 되풀이하는 일은 이 RFC 밖이다(`RFC-a-turn-closes-at-a-typed-end`).
- TUI 의 끊긴 답 행(`lib/masc_tui/store/cut_reply.mli`)은 운영자 화면이라 지금처럼 글을 모두 보인다. 주석만 고친다.
- `Native_tool_start` 는 도구 목록에 행을 더하지 않는다. 목록이 비어 있으면 Discord 는 빈 본문을 받지 않으므로, 서술은 다음 응답이나 `Run_finished` 까지 초안에 남는다. native 도구도 목록에 보이게 할지는 따로 정한다.
