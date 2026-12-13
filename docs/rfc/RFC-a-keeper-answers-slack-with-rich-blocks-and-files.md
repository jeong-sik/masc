---
rfc: "a-keeper-answers-slack-with-rich-blocks-and-files"
title: "Keeper 가 Slack 에 표·차트·카드와 파일로 답하고, 받은 파일을 읽는다"
status: Draft
created: 2026-12-14
updated: 2026-12-14
author: claude
related: ["a-slack-app-is-one-keepers-agent", "a-keeper-has-its-own-slack-app", "workspace-documents-arrive-as-pages-and-text"]
---

# RFC: Keeper 가 Slack 에 표·차트·카드와 파일로 답하고, 받은 파일을 읽는다

12-14 시험 워크스페이스에서 봇 하나로 Block Kit 블록을 종류마다 한 번씩 보냈다.
`data_table` 은 쪽 넘김·정렬·검색이 붙은 표로, `data_visualization` 은 원·막대 차트로 그려졌다.
같은 블록을 답 스트림 중간에 끼우자 글과 블록이 보낸 순서대로 한 메시지에 섞였다(§6).

masc Keeper 는 이것을 거의 못 쓴다.
블록을 보내는 길은 턴을 끝내는 `keeper_surface_post` 하나다.
Slack 이 블록을 거절하면 Keeper 는 `invalid_blocks` 한 낱말만 받는다.
블록과 파일은 한 메시지로 못 보낸다. 받은 파일은 이미지만 내려받는다.

이 RFC 는 Keeper 가 Slack 에서 블록과 파일을 마음껏 주고받게 한다.

- 근거 기준: 코드는 main `d4e8422ab27` 에서 읽었다.
- Slack 문서는 2026-12-14 에 docs.slack.dev 에서 읽었다. 출처는 §1 표에 있다.
- 실측은 2026-12-14 시험 워크스페이스(시험 앱 두 개)에서 했다(§6).

## 0. 요약

- **[사실]** Keeper 블록은 종류를 가리지 않는다. 객체이고 `type` 이 있으면 보낸다(`lib/keeper/keeper_surface_post.ml:343-385`). 막는 것은 Slack 이다.
- **[사실]** Slack 이 거절한 이유(`response_metadata.messages`)를 버린다(`lib/keeper/keeper_chat_slack.ml:501-504`). 어느 블록이 왜 틀렸는지 Keeper 가 모른다.
- **[사실]** 답 스트림에 Keeper 가 만든 블록이 들어갈 길이 없다(`lib/gate/slack_chat_stream.ml:25-28`).
- **[사실]** 받은 파일 중 이미지가 아닌 것은 `[file] 이름 · 크기 · 종류 링크` 한 줄이다(`lib/server/server_slack_in_process_gateway.ml:583-589`).
- **[사실]** Keeper 블록의 버튼을 누르면 ack 만 하고 버린다(`lib/gate/slack_gateway_state.ml:828`).
- **[결정]** 템플릿은 Slack 공식 Block Kit 템플릿의 분류를 본뜬다(사용자, 12-14).
- **[결정]** 공유 앱·Discord 토큰을 TOML 로 옮기는 일은 #59126 이 한다. 이 RFC 에 넣지 않는다.
- **[제안]** 여섯 가지를 한다.
  1. Slack 이 거절한 이유를 Keeper 에게 그대로 돌려준다(§3.1).
  2. 블록과 파일을 한 메시지로 보낸다(§3.2).
  3. Keeper 가 템플릿 이름과 값만 주면 masc 가 블록을 만든다(§3.3).
  4. 답 스트림 중간에 블록을 끼운다(§3.4).
  5. 받은 파일을 턴 시작 때 모두 내려받는다(§3.5).
  6. 템플릿 버튼을 누르면 그 Keeper 에게 메시지로 간다(§3.6).

## 1. Slack 쪽 약속

| 무엇 | 내용 | 출처 |
|---|---|---|
| 블록 종류 | 22종이다. 이 RFC 가 쓰는 것은 `table`·`data_table`·`data_visualization`·`carousel`+`card`·`task_card`·`image`·`actions`·`markdown` 이다 | [Block Kit reference](https://docs.slack.dev/reference/block-kit/) |
| `table` | 100줄, 한 줄에 20칸까지. 칸은 `raw_text`·`raw_number`·`rich_text` 다 | [table block](https://docs.slack.dev/reference/block-kit/blocks/table-block) |
| `data_table` | `caption` 이 필수다. `page_size` 는 1~100, 기본 5 다. 쪽 넘김·정렬·검색이 붙는다(실측) | [data table block](https://docs.slack.dev/reference/block-kit/blocks/data-table-block) |
| `data_visualization` | `title` 50자까지. `chart` 는 `pie`·`bar`·`area`·`line` 이다. 원 차트 조각은 1~12개, 이름 1~20자, 값은 0보다 크다. Slack 이 서버에서 그린다 | [data visualization block](https://docs.slack.dev/reference/block-kit/blocks/data-visualization-block), [returning rich responses](https://docs.slack.dev/ai/slackbot-mcp-client/returning-rich-responses) |
| `carousel` | `card` 1~10개를 옆으로 넘긴다 | [carousel block](https://docs.slack.dev/reference/block-kit/blocks/carousel-block) |
| `alert` | 메시지에서는 거절된다. `invalid_blocks`, 「Block type is not supported in this container」(실측) | §6 |
| 버튼 | 글자 75자, `action_id` 255자, `value` 2,000자까지. `action_id` 는 그 블록 안에서 겹치지 않아야 한다 | [button element](https://docs.slack.dev/reference/block-kit/block-elements/button-element) |
| 이미지 블록 | `image_url` 이나 `slack_file {id 또는 url}`. 형식은 png·jpg·jpeg·gif 다 | [image block](https://docs.slack.dev/reference/block-kit/blocks/image-block) |
| 스트림 `blocks` 청크 | `chat.appendStream`·`chat.stopStream` 의 `chunks` 에 `{type:"blocks", blocks:[…]}` 를 넣는다. 한 청크에 50개, 넘치면 경고와 함께 버린다. 글 청크와 섞여 순서대로 그려진다(실측) | [chat.appendStream](https://docs.slack.dev/reference/methods/chat.appendStream) |
| `stopStream` 의 `blocks` | 50개까지. 메시지 맨 끝에 붙는다 | [chat.stopStream](https://docs.slack.dev/reference/methods/chat.stopStream) |
| 파일과 블록 | `files.completeUploadExternal` 의 `blocks` 는 JSON 문자열이다. `initial_comment` 가 있으면 무시된다. 어떤 블록을 받는지는 재지 못했다 | [files.completeUploadExternal](https://docs.slack.dev/reference/methods/files.completeUploadExternal) |
| 공식 템플릿 | Block Kit Builder 에 분류 13개(Alerts, Approval, Calendar, Expense App, Lists of Information, Notification, Onboarding, Poll, Project Tracker, Rich Markdown, Search Results, Settings, Todo App)와 템플릿 11개가 있다. 로그인해야 보이고, JSON 은 화면 코드 안에 있다 | Block Kit Builder, 12-14 확인 |

## 2. 지금 모양

| 할 일 | masc |
|---|---|
| 블록 보내기 | `keeper_surface_post` 의 `blocks`(50개까지, Slack 만). 턴을 끝내는 도구라 답과 다른 메시지가 된다 |
| 거절 이유 | `Slack_api { error }` 만 남는다. `response_metadata.messages` 는 버린다(`keeper_chat_slack.ml:501-504`) |
| 블록 + 파일 | 거절한다. 도구 입구(`keeper_tool_in_process_runtime.ml:2810-2817`)와 승인 뒤 다시 보낼 때(`keeper_connector_post_replay.ml:244-248`) 두 곳이다. 파일 올리기 요청에 `blocks` 칸이 없다(`lib/gate/slack_rest_client.ml:941-977`) |
| 답 스트림의 블록 | 청크는 `markdown_text`·`task_update`·`plan_update` 셋이다. 끝에 붙는 블록은 링크·이미지·오디오·피드백 버튼뿐이다(`keeper_chat_slack.ml:2430-2463`) |
| 답에 쓴 마크다운 표 | 표로 그려진다(§6) |
| 턴이 만든 이미지 | 스트림이 끝난 뒤 파일로 따로 올린다(`keeper_chat_slack.ml:1346-1378`) |
| 받은 이미지 | Socket Mode ack 3초 안에 2초 예산으로 내려받는다(`server_slack_in_process_gateway.ml:597-600`). 멘션 길에서만 받는다 |
| 받은 그 밖의 파일 | 한 줄 메타데이터다. 첨부 저장소는 txt·csv·json 같은 형식을 모르는 형식으로 거절한다(`lib/attachment_store/attachment_store.ml:1472-1476`) |
| 버튼 클릭 | 피드백 버튼과 도구 승인 버튼만 읽는다. 나머지는 `Ignored_event "block_actions"` 다(`slack_gateway_state.ml:828`) |
| 템플릿 | 없다 |

Discord 는 이미 받은 이미지를 턴을 시작할 때 내려받는다(`lib/server/server_discord_inbound_media.ml:103-106`).
Slack 도 이 자리로 옮긴다(§3.5).

## 3. 설계

### 3.1 Slack 이 거절한 이유를 돌려준다

`ok:false` 면 `error` 와 `response_metadata.messages` 를 도구 결과에 그대로 싣는다.

```
Slack refused the message: invalid_blocks
[ERROR] Block type is not supported in this container [json-pointer:/blocks/0]
```

Keeper 는 어느 블록을 고칠지 알고 다시 보낼 수 있다.
masc 는 블록 종류 허용 목록을 만들지 않는다. 판정은 Slack 이 한다.
결과의 분류는 `Proven_pre_effect` 다. Slack 이 거절하면 메시지는 생기지 않는다.

`keeper_surface_post`, §3.4 의 도구, 승인 뒤 다시 보내기가 모두 이 규칙을 쓴다.

### 3.2 블록과 파일을 한 메시지로 보낸다

`keeper_surface_post` 에서 `blocks`(또는 `template`)와 `attachment_ids` 를 같이 받는다. 두 곳의 거절을 지운다.

- **이미지**: 채널에 공유하지 않고 올린다(`channel_id` 없이 `completeUploadExternal`). 받은 file id 로 `image` 블록(`slack_file {id}`)을 만들어 블록 뒤에 붙인다. 보내는 것은 `chat.postMessage` 한 번이다.
- **그 밖의 파일**: `completeUploadExternal` 에 `blocks` 를 실어 파일과 블록을 한 메시지로 공유한다. `initial_comment` 는 보내지 않는다. 보내면 `blocks` 가 무시된다.

두 방법 모두 층 0 에서 잰다(§5).
공유하지 않은 파일의 `slack_file` 이 채널 사람에게 보이는지, `completeUploadExternal` 의 `blocks` 가 `data_table` 을 받는지를 잰다.
안 되면 파일은 블록 메시지 바로 뒤 같은 스레드의 답으로 올린다.

### 3.3 템플릿

템플릿은 블록 뼈대와, 뼈대의 빈칸(slot)과, 빈칸에 들어갈 값의 종류로 이루어진다.
Keeper 는 템플릿 이름과 값만 준다. masc 가 값을 검사해 블록을 만든다.
값을 잘못 주면 보내기 전에 어느 빈칸이 왜 틀렸는지 돌려준다.

**어디에 두는가.** `config/slack-templates/<id>.toml` 이다.
패치 템플릿처럼 바이너리 안의 `config/` 에서 그 자리 그대로 읽고, 워크스페이스로 복사하지 않는다(`lib/patchbay_templates.mli`).
깨진 파일은 목록에서 빼지 않고 거절 이유와 함께 보여 준다.

**파일 모양.**

```toml
category = "Approval"
summary = "한 사람에게 승인이나 거절을 받는다. 누른 결과는 Keeper 에게 메시지로 온다."

[slots]
title   = { type = "text", max_chars = 150 }
detail  = { type = "text", max_chars = 3000, optional = true }
fields  = { type = "fields", max_items = 10, optional = true }
buttons = { type = "buttons", max_items = 5, once = true }

[example]
title = "팀 저녁 식사비 284,500원"
detail = "4월 2분기 계획 회의 뒤 거래처와 함께 한 저녁이에요."
fields = [{ label = "올린 사람", value = "지수" }, { label = "날짜", value = "4월 8일" }]
buttons = [{ label = "승인", value = "approve", style = "primary" }, { label = "거절", value = "deny" }]
```

뼈대는 같은 파일의 `blocks` 문자열(JSON 배열)이다.
빈칸은 `{"$slot": "title"}` 노드로 적는다.

```json
[
  {"type": "header", "text": {"type": "plain_text", "text": {"$slot": "title"}}},
  {"type": "section", "text": {"type": "mrkdwn", "text": {"$slot": "detail"}}},
  {"type": "section", "fields": {"$slot": "fields"}},
  {"type": "actions", "elements": {"$slot": "buttons"}}
]
```

**채우는 규칙은 둘이다.**

1. `{"$slot": x}` 노드를 x 값으로 만든 JSON 으로 바꾼다. 글자를 이어 붙이지 않고 노드를 통째로 바꾼다. 값 안의 따옴표나 중괄호가 뼈대를 깨지 않는다.
2. optional 빈칸에 값이 없으면 그 빈칸을 품은 최상위 블록을 뺀다.

**값의 종류.** 닫힌 목록이다. OCaml variant 하나로 두고 `match` 로 다 다룬다.

| 종류 | Keeper 가 주는 값 | 만들어지는 것 |
|---|---|---|
| `text` | 문자열 | 문자열. `max_chars` 를 넘으면 거절한다 |
| `number` | 숫자 | 숫자 |
| `url` | `https://` 문자열 | 문자열 |
| `image` | `{attachment_id 또는 url, alt}` | `{type:"image", slack_file 또는 image_url, alt_text}`. 이 모양은 이미지 블록, 이미지 요소, 카드 그림 자리에 다 맞는다 |
| `rows` | `[["품목","가격"],["사과",1200]]` | 표 줄. 문자열은 `raw_text`, 숫자는 `raw_number` 칸이 된다. 100줄 × 20칸을 넘으면 거절한다 |
| `fields` | `[{label, value}]` | `{type:"mrkdwn", text:"*label*\nvalue"}` 목록 |
| `buttons` | `[{label, value 또는 url, style?}]` | 버튼 목록. `action_id` 는 masc 가 정한다(§3.6) |
| `chart` | `{kind, series 또는 segments, x_label?, y_label?}` | `data_visualization` 의 `chart`. 조각 수·이름 길이를 문서 한도로 검사한다 |
| `cards` | `[{title, subtitle?, body?, image?, buttons?}]` | `card` 목록. 1~10개다 |

`rows` 가 있는 까닭은 토큰이다. 칸마다 `{"type":"raw_text","text":…}` 를 쓰면 50줄 표가 세 배 길어진다.

**읽을 때 검사한다.** 템플릿 파일을 읽을 때 셋을 확인한다.
뼈대의 모든 `$slot` 이 `[slots]` 에 있는지, 모든 slot 이 뼈대에 쓰였는지, `[example]` 로 채운 결과가 JSON 배열인지다.
시험은 seed 템플릿마다 예시를 채운 결과를 고정값과 비교한다.
Slack 이 실제로 받는지는 층 3 실측 스크립트가 템플릿마다 한 번 보내 본다.

**처음 넣을 템플릿.** Block Kit Builder 의 분류를 본뜨되 문구와 뼈대는 masc 가 새로 쓴다.
Builder 안의 JSON 을 그대로 옮기지 않는다. 사용 조건을 확인하지 못했다.

| id | Builder 분류 | 뼈대 |
|---|---|---|
| `approval` | Approval | 제목, 설명, 항목, 버튼(한 번만) |
| `notification` | Notification | 한 줄 알림, 설명, 링크 버튼, 꼬리말 |
| `research_result` | Rich Markdown | 제목, `markdown` 본문, 출처 줄 |
| `catalog` | Search Results | `cards` 캐러셀 |
| `poll` | Poll | 질문, 선택지 버튼(여러 번), 꼬리말 |
| `onboarding` | Onboarding | 제목, 단계 `markdown`, 그림, 버튼 |
| `data_table` | Lists of Information | 제목, `data_table`(`rows`, `page_size`) |
| `chart` | (Builder 분류 없음) | 제목, `data_visualization` |

**Keeper 가 고르는 법.** 읽기 도구 `keeper_surface_slack_templates` 를 더한다.
인자가 없으면 id·분류·한 줄 설명 목록을 준다. `id` 를 주면 빈칸 종류와 예시 값을 준다.
보낼 때는 `keeper_surface_post(template=…, values=…)` 다. `template` 과 `blocks` 는 함께 줄 수 없다.
템플릿은 Slack 에서만 쓴다. 다른 surface 에 `template` 을 주면 거절한다.

### 3.4 답 스트림 중간에 블록을 끼운다

새 도구 `keeper_surface_slack_reply_blocks` 를 더한다.
`blocks` 나 `template`+`values` 를 받고, `attachment_ids` 로 이미지를 받는다.

- 지금 열린 답 스트림에 `blocks` 청크를 보낸다. 그 앞까지 쌓인 글을 먼저 보낸다. 그래서 글·블록·글 순서가 지켜진다(§6).
- 이미지는 §3.2 처럼 공유하지 않고 올려 `slack_file` 블록으로 넣는다.
- 턴을 끝내지 않는다. 답의 일부라서 Gate 를 거치지 않는다. 답 글이 Gate 를 거치지 않는 것과 같다.
- 블록은 `keeper_surface_post` 와 같이 비밀값 가리기(`Keeper_secret_redaction.redact_json`)를 거친다.
- 열린 스트림이 없으면 거절한다. 이유와 함께 `keeper_surface_post` 를 쓰라고 알린다. 몰래 버리지 않는다.
- 스트림이 이미 끝났거나(`message_not_in_streaming_state`) Slack 이 거절하면 §3.1 대로 돌려준다.

`slack_chat_stream.ml` 의 `chunk` 에 `Blocks of Yojson.Safe.t list` 를 더한다.
스트림은 이미 `chunks` 방식이라 `streaming_mode_mismatch` 가 나지 않는다.

### 3.5 받은 파일을 턴 시작 때 모두 내려받는다

- ack 할 때는 파일의 id·이름·크기·종류·`url_private_download` 만 operation 에 싣는다. 3초 창 안의 2초 예산을 지운다.
- 턴을 시작할 때 그 앱의 봇 토큰으로 내려받는다. Discord 와 같은 자리다.
- 한 파일 상한은 첨부 저장소 상한(동영상 아닌 파일 20 MiB, 동영상 50 MiB)이다. 새 상한을 만들지 않는다.
- 이미지는 지금처럼 이미지 입력이 된다.
- 문서(PDF, DOCX, XLSX, PPTX, HWP 등)는 대시보드 업로드 문서와 같은 길로 간다. 글로 읽는 일은 `Keeper_media_reading` 이 맡는다. 형식별 reader 는 [workspace-documents-arrive-as-pages-and-text](RFC-workspace-documents-arrive-as-pages-and-text.md) 가 정한다.
- 글 파일(txt, csv, tsv, json, md, 소스 코드)을 위해 첨부 저장소에 `Text` 형식을 더한다. 바이트가 UTF-8 이어야 받는다. reader 는 내용을 그대로 돌려준다. 대시보드 업로드도 같이 받게 된다.
- 그 밖(zip, 실행 파일 등)은 내려받지 않는다. 지금처럼 한 줄 메타데이터에 「읽을 수 없는 형식」을 붙인다.
- `files:read` scope 가 없으면 한 줄 메타데이터에 그 이유를 붙인다.

주변(ambient) 메시지와 기록 읽기(poll) 길은 바꾸지 않는다(§4).

### 3.6 템플릿 버튼을 누르면 그 Keeper 에게 간다

- masc 가 정한 버튼의 `action_id` 는 `masc.keeper:<keeper>:<n>` 이다. `n` 은 그 메시지 안의 버튼 번호다.
- Keeper 가 직접 쓴 `blocks` 도 이 모양을 쓸 수 있다. 다만 `<keeper>` 는 보내는 Keeper 자신이어야 한다. 다르면 보내기 전에 거절한다.
- `decode_interactive` 가 이 버튼을 새 사건으로 읽는다. 누른 사람, 채널, 메시지 ts, 스레드, 버튼 글자, `value` 를 싣는다.
- 받는 Keeper 를 확인한다. Keeper 앱이면 그 앱의 Keeper 여야 한다. 공유 앱이면 그 채널에 연결된 Keeper 여야 한다. 도구 승인 버튼이 연결을 확인하는 방법과 같다(`server_slack_in_process_gateway.ml:1234`).
- 누른 사람은 그 채널에서 멘션으로 그 Keeper 를 부를 수 있는 사람이어야 한다.
- Keeper 에게는 멘션과 같은 길로 간다. 본문은 「<사람>이 <메시지 링크>의 「승인」 버튼을 눌렀어요 (value=approve)」 다. 스레드는 그 메시지의 스레드다.
- `buttons` 빈칸이 `once = true` 면 masc 가 그 `actions` 블록을 「<사람>이 「승인」을 눌렀어요」 한 줄로 바꾼다(`chat.update`). 두 번 눌리지 않는다. 투표처럼 여러 사람이 누르는 템플릿은 `once = false` 다.

도구 승인 버튼(`masc_tool_approval_*`)은 지금 규칙 그대로다.
승인 클릭은 masc 가 올린 메시지의 ts 와 맞아야 통과한다(`server_slack_in_process_gateway.ml:1269-1284`).
Keeper 가 같은 `action_id` 로 버튼을 만들어도 승인이 되지 않는다.

## 4. 하지 않는 것

- 블록 종류 허용 목록을 만들지 않는다. Slack 이 판정하고, 그 이유를 Keeper 가 받는다(§3.1).
- 모달(`views.*`)과 `input` 블록 제출은 다루지 않는다.
- 버튼을 누른 뒤 Keeper 가 원래 메시지를 고치는 도구는 만들지 않는다. `once` 처리만 masc 가 한다.
- Discord·Telegram 템플릿은 다음 일이다.
- 주변 메시지와 기록 읽기 길의 파일은 다음 일이다. 둘 다 지금도 한 줄 메타데이터만 싣는다.
- 워크스페이스가 자기 템플릿을 더하는 폴더는 만들지 않는다(§8).
- 공유 앱·Discord 토큰을 TOML 로 옮기는 일은 #59126 이 한다.

## 5. 순서

PR 하나는 출력 20k 토큰 안이다. native stack 으로 쌓는다.

| 층 | 내용 | 확인 |
|---|---|---|
| 0 | 이 RFC. 시험 앱에 `files:read`·`files:write` 를 더해 남은 실측을 한다(§8 앞 세 줄) | §6 표의 「재지 못함」 줄이 채워진다 |
| 1 | 거절 이유 돌려주기(§3.1) | 일부러 `alert` 블록을 보낸 Keeper 결과에 json-pointer 문장이 있다 |
| 2 | 블록 + 파일(§3.2) | `data_table` 과 PNG 한 장이 한 메시지에 보인다 |
| 3 | 템플릿 읽기·검사·채우기, 읽기 도구, seed 8개(§3.3) | seed 8개를 예시로 채워 보낸 결과가 모두 `ok` 다 |
| 4 | 답 스트림 블록 도구(§3.4) | 글·표·글 순서로 한 답 메시지가 그려진다 |
| 5 | 받은 파일(§3.5). 저장소 `Text` 형식은 5a, Slack 내려받기 자리 옮기기는 5b 다 | PDF·CSV·PNG 를 보낸 턴에서 Keeper 가 셋의 내용을 말한다 |
| 6 | 템플릿 버튼(§3.6) | `approval` 버튼을 누르면 Keeper 턴이 생기고 버튼이 한 줄로 바뀐다 |

층 1 은 혼자 쓸모가 있고 작다. 먼저 낸다.

## 6. 측정한 것

12-14 에 시험 워크스페이스에서 시험 앱 봇 토큰으로 Web API 를 직접 불렀다.

| 질문 | 결과 |
|---|---|
| 봇 `chat.postMessage` 가 새 블록을 받는가 | `table`·`data_table`·`data_visualization`(막대·원)·`carousel`+`card`·`task_card` 모두 `ok` 이고 그려졌다 |
| `alert` 는 | 거절된다. `invalid_blocks`, 「Block type is not supported in this container [json-pointer:/blocks/0]」 |
| `data_table` 은 어떻게 보이는가 | 4줄을 `page_size: 2` 로 보내자 2쪽 표가 됐다. 검색·확대·열 정렬 메뉴가 붙었다 |
| 답 스트림 `blocks` 청크 | `data_table`·`table`·`data_visualization`·`carousel`·`actions` 모두 `ok` 다. 글 청크와 번갈아 보내자 보낸 순서대로 한 메시지에 그려졌다. `stopStream` 의 `blocks` 는 맨 끝에 붙었다 |
| Keeper 답의 마크다운 표 | Keeper 앱 DM 에서 표로 그려졌다(`<table>` 요소) |
| 시험 앱 scope | 두 앱 모두 `files:read`·`files:write` 가 없다. 그래서 받은 이미지 내려받기, 파일 올리기를 재지 못했다 |
| `completeUploadExternal` 의 `blocks` | 재지 못함(층 0) |
| 공유하지 않은 파일의 `slack_file` | 재지 못함(층 0) |
| `data_table` 의 최대 줄 수 | 재지 못함(층 0). 문서에 없다 |

## 7. 운영자가 할 일

- 앱 봇 scope 에 `files:read`·`files:write` 가 있는지 본다. `docs/CONNECTOR-CONFIG-SCHEMA.md` 의 manifest 에는 있다. 더했으면 앱을 다시 설치한다.
- 층 6 을 쓰려면 앱의 Interactivity 를 켠다. Socket Mode 라 요청 URL 은 필요 없다.

## 8. 열린 질문

- `completeUploadExternal` 의 `blocks` 가 `data_table`·`data_visualization` 을 받는가.
- `channel_id` 없이 올린 파일의 `slack_file` 이미지 블록이 채널 사람에게 보이는가.
- `data_table` 은 몇 줄까지 받는가.
- 메시지 하나의 `data_visualization` 2개 제한은 Slackbot MCP 응답 문서에 있다. 일반 메시지에도 있는가.
- 큰 데이터 파일(수 MB CSV, zip)은 Keeper sandbox 에 놓아 도구로 읽게 할 것인가.
- 워크스페이스가 자기 템플릿을 더하게 할 것인가. 더한다면 같은 id 는 어느 쪽이 이기는가.
