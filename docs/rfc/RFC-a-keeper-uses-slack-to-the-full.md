---
rfc: "a-keeper-uses-slack-to-the-full"
title: "Keeper 가 Slack 을 끝까지 쓴다 — 첨부·검색·리치 입출력·이모지"
status: Draft
created: 2026-12-17
updated: 2026-12-19
author: claude
related: ["a-slack-app-is-one-keepers-agent", "a-keeper-answers-slack-with-rich-blocks-and-files", "a-keeper-reads-a-slack-thread-from-slack", "keeper-reaction-and-queue"]
---

# RFC: Keeper 가 Slack 을 끝까지 쓴다 — 첨부·검색·리치 입출력·이모지

Slack 에서 Keeper 에게 PDF 를 보내면 Keeper 는 `[file] report.pdf · 812345 bytes · application/pdf <링크>` 한 줄만 본다.
Keeper 가 답을 끝내도 받은 메시지에는 👀 만 남는다. 끝났는지, 실패했는지 보이지 않는다.
사람이 Keeper 의 답에 👍 를 달면 masc 는 숫자 하나를 올리고 끝낸다. Keeper 는 모른다.

사용자가 12-17 에 「Slack 이 지원하는 문서를 다 읽고 Fully 지원」을 요청했다.
첨부 읽기·보내기, 웹 검색, 리치 입력·출력, 스킬·도구, 이모지로 확인·진행 처리가 들어 있다.

이 RFC 는 Slack 공식 문서 전체와 masc 코드를 나란히 놓고 빠진 것을 센다(§2).
그리고 빠진 것을 층으로 나눠 채운다(§3, §5).
「Fully」의 판정은 §2 표의 각 줄이다. 줄마다 확인 방법을 붙인다.

- 근거 기준: 코드는 main `5bb50e69e5c` 에서 읽었다. 「PR #n」은 열려 있지만 main 에 없는 가지다.
- Slack 문서는 2026-12-17 04:56~05:10 UTC 에 읽었다. 원본은 Slack 이 내는 전체 문서 묶음 `docs.slack.dev/llms-full-platform.txt`(2026-12-16 23:50 GMT 수정, 1,384쪽)이고, 네 쪽은 따로 열어 같은지 확인했다.
- 이 RFC 는 `RFC-a-keeper-answers-slack-with-rich-blocks-and-files.md`(이하 리치 RFC)를 대체하지 않는다. 리치 RFC 의 층 1~6 은 그대로 이 RFC 의 층 표에 들어간다.
- 사실 문장은 코드와 문서 묶음에 대조하는 독립 리뷰를 한 번 거쳤다(12-17). 그때 나온 P1 둘(§3.2, §3.6)과 P2 여덟을 이 판에 반영했다.

## 0. 요약

- **[사실]** 받은 파일 중 이미지(png·jpeg·gif·webp)만 Keeper 에게 간다. 그것도 Socket Mode 의 3초 ack 안에서 2초 예산으로 내려받는다(`lib/server/server_slack_in_process_gateway.ml:676`).
- **[사실]** Keeper 는 Slack 이 쓴 `text` 칸을 사람 멘션만 바꿔서 읽는다(`lib/gate/slack_gateway_state.ml:651`). `&lt;`, `<url|label>`, `<#C…|name>`, `<!here>` 는 Slack 표기 그대로 간다.
- **[사실]** 👀 는 큐가 받으면 달고 다시 바꾸지 않는다. `reactions.remove` 를 부르는 코드가 없다.
- **[사실]** 사람의 `reaction_added` 는 지표 하나만 올린다(`server_slack_in_process_gateway.ml:2067-2070`).
- **[사실]** 답 글은 통째로 Slack `markdown` 블록 하나로 간다(`Keeper_chat_slack_blocks.content_blocks_of_text`). 마크다운 표·제목·목록은 그려진다. ` ```chart ` 울타리 차트는 JSON 코드로 보였다(`keeper_chat_blocks.ml` 의 `fenced_chat_block`). R2a 부터는 Slack 차트로 그린다(§3.6).
- **[사실]** Keeper 가 블록에 넣은 버튼을 누르면 ack 하고 버린다(`slack_gateway_state.ml:846`).
- **[사실]** Slack 은 다른 앱에 웹 검색 API 를 주지 않는다. masc 의 `WebSearch`·`WebFetch` 는 Slack 턴에서도 쓸 수 있지만 도구 검색을 거쳐야 보인다(`defer_loading = true`).
- **[사실]** Slack 은 앱 메시지의 링크를 기본으로 모두 가져가 펼친다. LLM 이 쓴 메시지는 펼침을 끄라고 권한다(security 문서, prompt injection 절). masc 는 어디서도 끄지 않는다.
- **[결정]** 이모지는 둘 다 한다. masc 가 턴 상태를 반응으로 보이고, 사람이 단 반응은 Keeper 입력이 된다(사용자, 12-17).
- **[결정]** 검색도 둘 다 한다. 웹 검색을 Slack 턴에서 바로 쓰고 출처를 보인다. Slack 안 검색 도구(Real-time Search)를 새로 만든다(사용자, 12-17).
- **[결정]** §7 의 여섯 질문에 사용자가 답했다(12-17). W2 는 미룬다. E1 이모지는 기본 다섯에 설정으로 더한다. 손님 파일은 손님 대화에서 읽고, 주인 턴에는 한 줄만 넘긴다.
- **[제안]** 다이어그램 울타리(` ```mermaid ` 등)는 서버가 그림으로 그려 답 끝에 붙인다(R3, §3.11). 스레드에 앞서 올라온 파일은 Keeper 가 골라 읽는다. 내용은 이 턴의 주인이 올린 파일만 준다(F2, §3.12).
- **[제안]** 층으로 나눠 채운다(§5). 작은 안전 고침과 체감이 큰 것을 앞에 둔다. L1·5a·S1·R1a 는 Draft PR 이 열려 있다(#60315~#60318).

## 1. 무엇을 읽었나

Slack 문서에서 에이전트 앱이 받고, 보내고, 그리고, 올리고, 찾고, 반응하는 기능을 모두 뽑았다.
영역 여덟에 186줄이다. 원본 표와 내려받은 문서 묶음은 PR 본문에 붙인다.

| 영역 | 줄 | 이 RFC 와 닿는 것 |
|---|---|---|
| 에이전트 앱 표면 | 23 | `agent_view`, `agents.sessions.*`, 제안 프롬프트, `app_context_changed` |
| 받는 이벤트·상호작용 | 28 | `rich_text`, `reaction_added`/`removed`, `message_changed`, `block_actions`, `view_submission` |
| 보내기 | 68 | 스트림 3종, 블록 23종, 요소 46종, `chat.unfurl`, `chat.scheduleMessage` |
| 파일 | 14 | `files.getUploadURLExternal`/`completeUploadExternal`, `url_private`, `files.info` |
| 반응·이모지 | 9 | `reactions.add`/`remove`/`get`, `emoji.list` |
| 검색·데이터 접근 | 14 | `assistant.search.context`, 데이터 보관 규칙 |
| 리치 표면 | 21 | 모달, Home 탭, 캔버스, 리스트, Work Objects, 워크플로 단계, Slack MCP 서버 |
| 한도·권한 | 9 | 메서드별 tier, 선택 권한, 2027-02-17 GET 본문 거절 |

에이전트 설계에 닿는 문서 규칙은 넷이다.

- `assistant_view` 는 2027년 2월에 폐기된다. masc 는 이미 `agent_view` 만 쓴다.
- 세션 상태는 앱이 직접 `active` 로 돌려야 한다. masc 는 이미 그렇게 한다.
- Real-time Search 결과는 저장도 복사도 하면 안 된다(Real-time Search API, privacy 절).
- 에이전트 설계 문서는 「Slack 데이터를 저장하지 말고 메타데이터만 두고 필요할 때 다시 읽으라」고 쓴다(concepts/agent-design, data retention 절).

## 2. 간극표

사용자가 말한 여섯 갈래로 묶었다. 「지금」은 main 기준이다.

### 2.1 첨부

| 기능 | Slack 이 주는 것 | 지금 | 층 |
|---|---|---|---|
| 받은 이미지 읽기 | `url_private` + 봇 토큰 | 됨. 턴 시작 때 내려받는다 | F1 |
| 받은 PDF·문서 읽기 | 같음 | 됨. 턴 시작 때 내려받는다 | F1 |
| 받은 텍스트·CSV 읽기 | 같음 | 됨. 턴 시작 때 내려받는다 | 5a(#60316), F1 |
| Slack Connect 가린 파일 | `files.info` | 됨. 주소가 없는 파일만 턴 시작 때 묻는다 | F1 |
| 파일 보내기 | 3단계 업로드 | 됨. `keeper_surface_post attachment_ids` | — |
| 블록과 파일을 한 메시지로 | `completeUploadExternal blocks` | 안 됨. 둘을 같이 주면 거절한다 | L2 |
| 턴을 끝내지 않고 보내기 | — | 안 됨. 보내는 도구가 턴을 끝낸다 | L4 |

### 2.2 검색

| 기능 | Slack 이 주는 것 | 지금 | 층 |
|---|---|---|---|
| 웹 검색 | 없음. 앱이 가져온다 | 됨. 도구 검색을 거쳐야 보인다 | W1 |
| 출처 표시 | `citation` 요소(`web`), `context` 블록 | 안 됨. 링크는 본문 글로만 간다 | W1 |
| 워크스페이스 검색 | `assistant.search.context` | 안 됨 | W2 |
| 스레드 하나 읽기 | `conversations.replies` | 됨. 글·파일 목록·반응을 준다. 파일 내용은 없다 | F2 |

### 2.3 리치 입력

| 기능 | Slack 이 주는 것 | 지금 | 층 |
|---|---|---|---|
| 사람 멘션 | `<@U…>` 표기, `rich_text` `user` 요소 | 됨. `@이름` 으로 바꾼다 | — |
| 채널·그룹 멘션, `@here` | `<#C…>`, `<!subteam^…>`, `<!here>` | 안 됨. 표기 글자 그대로 | R1a(#60318) |
| 링크와 이름 | `<url\|label>` | 안 됨. 표기 글자 그대로 | R1a(#60318) |
| HTML 개체 `&lt;` | Slack 이 `& < >` 셋만 바꾼다 | 안 됨. 그대로 간다 | R1a(#60318) |
| 코드·인용·목록·서식 | `text` 의 mrkdwn, `rich_text` 블록 | mrkdwn 으로 간다. 코드 언어는 빠진다 | R1b(잰 뒤) |
| 메시지 고침·지움 | `message_changed`·`message_deleted` | 안 됨. ack 하고 버린다 | R1c |
| 버튼 누름 | `block_actions` | 피드백·도구 승인 버튼만 됨 | L6 |
| 양식 입력 | 모달 `view_submission` | 안 됨 | §4 |
| 그룹 DM | `message.mpim` | 안 됨. 권한과 이벤트를 받지 않는다 | G1 |

### 2.4 리치 출력

| 기능 | Slack 이 주는 것 | 지금 | 층 |
|---|---|---|---|
| 마크다운 답 | `markdown` 블록, 스트림 | 됨. 표·제목·목록도 그려진다 | — |
| 정렬·검색 되는 표 | `data_table`(201줄) | Keeper 가 JSON 을 손으로 쓸 때만 | L3 |
| 차트 | `data_visualization`(메시지당 2개) | ` ```chart ` 울타리가 JSON 코드로 보인다 | R2 |
| 카드·캐러셀 | `card`, `carousel` | 스킬이 링크 카드로 쓰는 법을 준다. Slack 이 예시를 받는 것을 쟀다(12-17) | K1 |
| 스트림 안 블록 | `appendStream` 의 `chunks` 중 `type: "blocks"` 항목 | 글 조각만 보낸다. 끝낼 때(`stopStream`)는 블록을 붙인다(`lib/gate/slack_chat_stream.ml:195`) | R2 |
| 템플릿 | Block Kit 템플릿 분류 | 안 됨 | L3 |
| 거절 이유 | `response_metadata.messages` | #60315(층 1) | L1 |
| 답 글의 사람 멘션 | `<@U…>` 표기. 문서는 mrkdwn 글에서만 보여 준다 | 최근 기록에서 그 스레드에 글을 쓴 사람과 턴을 연 사람만 멘션된다. 다른 사람과 `@here`·`@channel` 은 글자로 나간다 | M1 |

### 2.5 이모지

| 기능 | Slack 이 주는 것 | 지금 | 층 |
|---|---|---|---|
| 받았다 표시 | `reactions.add` | 됨. 👀 | — |
| 하는 중·끝남·실패 표시 | `reactions.add`/`remove` | 됨. ⏳·✅·❌·⏹️ | E1 |
| Keeper 가 반응 달기 | `reactions.add` | 됨. `keeper_surface_react` | — |
| Keeper 가 반응 떼기 | `reactions.remove` | 안 됨 | E1 |
| 사람 반응을 Keeper 에게 | `reaction_added`/`removed` | Keeper 글에 단 반응은 턴을 연다. 뗀 반응과 다른 글의 반응은 스레드를 읽을 때 본다 | E2a |
| 워크스페이스 이모지 목록 | `emoji.list` | `keeper_surface_read mode=emojis` | E2b |

### 2.6 스킬·도구·보안

| 기능 | 지금 | 층 |
|---|---|---|
| Slack 쓰는 법을 담은 스킬 | `slack-keeper`(#60348). Slack 턴은 스킬 이름을 듣는다 | K1 |
| Slack 도구의 늦은 실림 | `keeper_surface_react` 빼고 모두 도구 검색을 거친다 | K1 |
| LLM 이 쓴 메시지의 링크 펼침 | 끄지 않는다 | S1(#60317) |
| masc 손님(계정 없는 Slack 사람)의 도구 | 손님 턴은 Keeper 도구를 쓴다 | 범위 밖(RFC `connector-requests-and-human-approval`) |

## 3. 설계

### 3.1 S1 — LLM 이 쓴 메시지는 링크를 펼치지 않는다

PR #60317(가지 `feat/slack-llm-posts-do-not-unfurl`).

`chat.postMessage` 본문을 만드는 두 곳에 `unfurl_links=false`, `unfurl_media=false` 를 싣는다.
`unfurl_app_links` 는 빼면 `unfurl_links` 를 따른다(chat.postMessage 문서).

| 만드는 곳 | 거쳐 가는 길 |
|---|---|
| `Slack_rest_client.build_post_message_request` | Fork 채널 글(`server_keeper_fork_channel.ml`) |
| `Keeper_chat_slack_post.build_message_body` | 스트림이 안 될 때의 답, `keeper_surface_post` 블록 글, 도구 승인 글 |

까닭: 프롬프트 주입으로 Keeper 가 비밀을 URL 에 넣으면, Slack 이 그 URL 을 가져가는 순간 밖으로 샌다.
스트림 메시지는 Slack 이 이미 펼침을 끈다(chat.startStream 문서).

잃는 것: Keeper 가 준 링크에 미리보기 카드가 붙지 않는다. masc 가 올린 파일과 이미지 블록은 펼침이 아니라서 그대로 보인다.

남는 것:

- 파일을 올릴 때 Keeper 글은 `files.completeUploadExternal` 의 `initial_comment` 로 간다. 이 메서드에는 펼침을 끄는 인자가 없다. 리치 RFC 층 2 가 글을 블록으로 옮기면 함께 닫힌다.
- 손님에게 가는 답(`Slack_rest_client.build_post_message_request`)은 `<@`·`<!` 를 `&lt;` 로 바꿔 아무도 부르지 않는다(`Slack_wire_text.without_mentions`). Slack 은 `markdown` 블록의 `<@U…>` 를 멘션으로 그린다(2026-12-17, Keeper 앱 DM 실측). 손님은 Keeper 에게 멘션을 쓰라고 시킬 수 있다. `markdown_text` 가 `<!channel>` 을 방송으로 읽는지는 재지 않았다.

### 3.2 E1 — 턴 상태를 반응으로 보인다

사람 메시지 하나는 chat operation 하나가 된다.
operation 의 `source` 는 Slack 채널과 메시지 ts(`external_message_id`)를 담는다.
멈춤 버튼이 이미 이것으로 메시지와 operation 을 잇는다(`lib/server/server_slack_session_stop.ml:28-50`).
E1 은 operation 상태를 그 메시지의 반응으로 보인다.

| operation 상태(`keeper_chat_operation.mli`) | 반응 |
|---|---|
| `Queued` | 👀 `eyes`(지금과 같다) |
| `Running` | ⏳ `hourglass_flowing_sand` |
| `Succeeded` | ✅ `white_check_mark` |
| `Failed` | ❌ `x` |
| `Cancelled` | ⏹️ `black_square_for_stop`(이름은 시험 워크스페이스에서 확인 필요) |

- 상태는 닫힌 합이다. 짝은 빠짐없이 `match` 로 적는다.
- **더하는 이모지**(사용자, 12-17): 운영자는 `runtime.toml` 의 `[slack.status_reactions]` 에 상태마다 이모지 이름 목록을 적어 더한다. 키는 `queued`·`running`·`succeeded`·`failed`·`cancelled` 다섯뿐이다. 다른 키가 있으면 설정을 읽을 때 거절한다. 적은 이모지는 기본 이모지 뒤에 같이 달린다. 기본 이모지는 빠지지 않는다.
- 이름이 워크스페이스에 없는 이모지는 Slack 이 `invalid_name` 으로 거절한다. 반응 실패와 같이 로그와 지표만 남긴다.
- 한 턴이 기다리던 메시지 여럿을 같이 가져가도 메시지마다 operation 이 따로 있다(`batch_membership`). 메시지마다 자기 상태를 받는다.
- 사람 답을 기다리는 턴은 따로 상태가 없어 ⏳ 로 보인다. 승인 대기는 세션 상태 `suspended` 가 이미 보인다.
- 바꿀 때는 새 반응을 먼저 달고 옛 반응을 뗀다. 끝 상태에 닿으면 `Queued`·`Running` 의 이모지를 기본과 더한 것 모두 뗀다.
- 반응은 보이기만 한다(projection). 달기·떼기가 실패하면 로그와 지표만 남기고 operation 상태는 그대로 둔다.
- 떼기가 실패하면 ⏳ 가 ✅ 옆에 남는다. 다시 시도하지 않는다.
- 같은 봇이 단 반응은 이름으로만 구별된다. Keeper 가 `keeper_surface_react` 로 단 ⏳ 도 끝날 때 떨어진다. 받아들이는 비용이다.
- 한도: `reactions.add` 는 Tier 3, `reactions.remove` 는 Tier 2 다. 메시지 하나에 많아야 달기 셋(👀·⏳·끝 표시)·떼기 둘이다.
- 붙일 자리는 operation 상태가 바뀌는 곳이다. 정확한 함수는 층을 시작할 때 코드에서 찾는다.
- 이 층의 PR 은 K1 Slack 스킬에 「언제 반응으로 답하는가」 줄을 더한다. 스킬이 아직 main 에 없으면 PR 본문에 남은 일로 적는다.
- Discord 도 👀 를 단다(`server_discord_in_process_gateway.ml:757`). 같은 표를 Discord 에 쓰는 일은 Slack 층이 선 뒤 따로 한다.

### 3.3 E2 — 사람이 단 반응이 Keeper 입력이 된다

PR 둘로 나눈다. 먼저 Keeper 글에 단 반응이 턴을 연다(E2a). 그다음 Keeper 가 워크스페이스 이모지 이름을 찾는다(E2b).

| 반응 | 하는 일 | 층 |
|---|---|---|
| Keeper 가 쓴 메시지에 사람이 달았다 | 멘션 메시지처럼 턴을 연다(사용자 확인, 12-17). `trigger_policy` 가 `mention_only` 이면 세기만 한다(사용자 결정, 12-18) | E2a |
| Keeper 가 쓴 메시지에서 사람이 뗐다 | 받지 않는다 | - |
| 다른 메시지에 사람이 달거나 뗐다 | 단 것은 세기만 하고, 뗀 것은 받지 않는다 | - |
| 봇이 달거나 뗐다 | 버린다 | E2a |

masc 는 이모지 이름을 그대로 넘기고 「✅ 면 승인」 같은 분기를 만들지 않는다. 뜻은 Keeper 가 정한다.

**E2a — Keeper 글에 단 반응이 턴을 연다**

- **누구 메시지인가**: 반응 이벤트의 `item_user` 가 이 앱의 봇이면 Keeper 가 쓴 메시지다. 이 칸은 webhook 으로 올린 메시지에는 없다. 없으면 Keeper 글이 아니다.
- **무엇으로 구별하나**: 반응 하나는 채널, 메시지 ts, 단 사람, 이모지, `event_ts` 로 구별한다.
  - 메시지 ts 를 그대로 쓰면 두 번째 사람의 반응이 첫 사람의 줄과 부딪혀 거절되고, 같은 사람의 두 번째 이모지는 조용히 사라진다.
  - 이모지 이름에는 `+1`, `::skin-tone-2` 처럼 operation id 에 못 쓰는 글자가 있어 해시로 바꾼다.
- **봇 거르기**: 반응 이벤트에는 `bot_id` 가 없다.
  - 다른 Keeper 앱의 봇은 `Slack_apps.bot_of_another_app` 으로 거른다. E1 의 👀⏳✅ 가 다른 Keeper 의 입력이 되면 안 된다. 이 앱의 봇은 상태 기계가 먼저 거른다.
  - 그 밖의 봇은 `users.info` 의 `is_bot` 으로 거른다.
- **보낸 사람 판정**: 반응 이벤트에는 단 사람의 워크스페이스가 없다. `users.info` 의 `team_id` 로 채워 메시지와 같은 문(`Server_slack_sender_gate`)을 지난다.
  - 팀을 모르면 받지 않는다.
  - 거절해도 단 사람에게 알리지 않는다. 이모지 하나에 안내 글이 붙으면 시끄럽다.
  - 손님의 반응은 받지 않는다. 손님 길은 글만 다룬다.
- **답이 갈 곳**: 반응 이벤트에는 스레드가 없고, masc 는 자기가 올린 글의 스레드를 적어 두지 않는다. `conversations.replies` 에 그 메시지 ts 를 주면 스레드 안 어느 메시지든 찾아 준다. 돌아온 메시지의 `thread_ts` 로 답하고, 없으면 그 메시지에 스레드를 단다.
  - 턴을 연 스레드에는 Keeper 가 들어간 것으로 친다. 메시지로 연 턴과 같다. 그 뒤로는 멘션 없이 답해도 턴이 열린다.
- **DM 인지 알기**: DM 에서 연 턴은 continuation 에 DM 칸을 적어야 답이 DM 스트림으로 열린다. `item.channel_type` 은 Slack 문서의 예시에만 있고 설명이 없다. 이 칸이 없으면 `conversations.info` 의 `is_im` 으로 안다.
- **Slack 에 묻는 일**은 Keeper 글에 단 반응일 때만 한다. 3초 ack 안에 끝나야 해서 모두 합쳐 2초까지 기다린다. 실패하거나 늦으면 ack 하지 않는다. Slack 이 다시 보낸다.
  - 묻는 동안 다음 이벤트를 막지 않게 반응은 이벤트마다 따로 돈다(fiber). ack 는 그대로 큐가 받은 뒤에 보낸다. 대신 순서가 바뀔 수 있다. 반응을 달고 곧바로 멘션 없이 답하면, 그 답은 아직 들어가지 않은 스레드의 글로 읽힐 수 있다.
  - Slack 이 그 글이 없다고 빈 목록을 주면 답할 곳이 없으니 ack 하고 버린다.
- **턴 상태 표시는 하지 않는다**: 👀⏳✅ 를 달 사람 메시지가 없다. Keeper 자기 글에 달리지 않게 `external_message_id` 를 비운다(`Server_slack_turn_reactions` 는 비면 아무것도 달지 않는다).
  - 비용: Slack 의 멈춤 버튼이 이 턴을 찾지 못한다. 대시보드에서는 멈출 수 있다.
- **Keeper 가 읽는 글**: 누가 어떤 이모지를 어느 메시지에 달았는지 한 문장만 준다. 메시지 글은 싣지 않는다. 턴의 말한 사람은 반응을 단 사람이라, 글을 그 입력에 실으면 그 글이 그 사람 글로 기록된다(RFC a-turn-that-read-others-text-asks-before-acting-outward §3.5). 글이 필요하면 Keeper 가 스레드를 읽는다. 스레드 읽기는 메시지마다 글쓴이를 적는다.
- **여러 개를 달면**: operation 은 이모지마다 하나다. Keeper 가 바쁘면 큐가 같은 사람·같은 스레드의 것을 한 턴으로 묶는다(`Keeper_chat_operation_batch`). 한가하면 첫 이모지가 먼저 턴을 열고 나머지가 다음 턴이 된다. 새 시간 창은 만들지 않는다.

**E2b — 워크스페이스 이모지 이름을 읽는다**

- `keeper_surface_read mode=emojis` 를 Slack 에도 연다. `emoji.list` 를 읽어 이름과 별칭을 준다. `query` 로 이름 일부를 찾는다. 그림 주소는 빼고 준다. Keeper 는 이모지를 이름으로 쓴다.
- 채널은 고르지 않는다. 이모지는 워크스페이스의 것이다. Slack 채널이나 DM 이 이어진 Keeper, 자기 앱이 있는 Keeper 가 읽는다.
- **앱 설정**: `emoji:read` 권한을 더한다. 이미 설치한 앱은 권한을 더하고 다시 설치해야 한다. 그 전에는 이 목록만 `missing_scope` 로 거절된다.

**기록하지 않기로 한 것**(사용자 확인, 12-17): 뗀 반응과 다른 글에 단 반응.

- `keeper_surface_read mode=thread` 가 지금 달린 반응과 단 사람을 보여 준다(§3.4). 기록이 더해 주는 것은 언제 달고 뗐는지뿐이다.
- 기록하려면 대화 기록 형식을 바꾸고 앱에 `reaction_removed` 이벤트를 더해야 한다.

### 3.4 F1 — 받은 파일을 턴 시작 때 모두 읽는다

리치 RFC §3.5 의 층 5a·5b 다. 설계는 그 RFC 를 따른다.

- 5a(PR #60316, 가지 `feat/attachment-text-contract`): 저장소가 UTF-8 텍스트를 받고, Keeper 는 256 KiB 까지 읽는다. 12-17 리뷰 P1(텍스트 첨부가 비밀 가림을 건너뜀)과 P2(`text/html` 문서가 provider 로 감)를 고쳤다.
- 5b: 내려받기를 3초 ack 밖, 턴 시작으로 옮긴다. hard cut 으로 `connector_attachments` 를 `{kind:"slack_file"}` 로 바꾼다(사용자 결정 12-14).
- 더하는 것: Slack Connect 가 가린 파일은 `files.info` 로 다시 읽는다.
- 더하는 것: `keeper_surface_read mode=thread` 가 메시지마다 파일 id·이름·크기와 반응을 같이 준다. Keeper 는 그중 하나를 골라 읽을 수 있다. 내용은 이 턴의 주인이 올린 파일만 준다(§3.12 F2).
- **손님 파일**(사용자, 12-17 「읽을 수 있으면 읽어야지」): 두 가지를 같이 한다.
  - 손님 말은 Keeper 턴이 되고(RFC `connector-requests-and-human-approval`), 손님이 올린 파일도 도구가 있는 그 턴에 들어간다. 그 RFC §3.8 이 받아들인 값이다.
  - 도구가 있는 주인 턴에는 손님 파일 내용을 넣지 않는다. 이름·종류·크기 한 줄만 넘긴다. 주인 턴이 스레드를 읽을 때 손님 파일이 프롬프트 주입 통로가 되지 않는다.
  - 이것은 누가 올린 파일인지 알아야 한다. 지금 `Attachment_store.can_keeper_read`(`lib/attachment_store/attachment_store.mli:354`)는 Keeper 단위로만 가린다. 첨부 참조에 올린 사람이 손님인지를 담는다.

### 3.5 R1 — 사람이 쓴 그대로 Keeper 가 읽는다

**R1a**(PR #60318, 가지 `feat/slack-reads-rich-text`): Slack 표기를 사람이 보는 글로 바꾼다.

- `Slack_wire_text`(옛 `Slack_mention`)가 표기를 모두 닫힌 합으로 읽는다. 사람·채널·그룹 멘션, `@here`·`@channel`·`@everyone`, 날짜, 링크, 모르는 특수 표기다.
- 보이는 글: `#general`, `@here`, `[label](url)`, 날짜의 대체글. 글 조각의 `&amp; &lt; &gt;` 를 푼다.
- 이름을 모르는 멘션, 이름 없는 채널, 모르는 특수 표기는 표기 그대로 둔다. 짐작해서 채우지 않는다.
- 보낸 사람이 글자로 친 `<@U…>` 는 `&lt;@U…&gt;` 로 온다. 멘션을 다 읽은 뒤에 풀기 때문에 멘션이 되지 않는다.
- Slack 글이 Keeper 에게 닿는 길 넷을 모두 바꾼다. 게이트웨이의 멘션 메시지·주변 메시지·손님 길과 `keeper_surface_read mode=thread` 다.
- 주변 기록에서 멘션 턴으로 되살리는 길은 이미 그린 글을 다시 그리지 않는다(`Slack_wire_text.escape`, 커밋 `72a336d82f4`).
- 바뀌는 뜻: `<!subteam^S1|@sol>` 이 `@sol` 이 되어, Keeper 이름과 같은 그룹 이름은 그 Keeper 를 부르는 글로 읽힌다(`Board_addressing`). 사람이 `@sol` 을 직접 쳐도 지금 그렇게 된다.
- 링크 하나에 1바이트가 는다(`<u|l>` → `[l](u)`). 주변 기록 길이 한도는 그린 뒤에 잰다.

**R1b**(잰 뒤 정함): `rich_text` 블록을 읽는다.

- Slack 은 사람 메시지의 `text` 칸을 mrkdwn 으로 채운다. 목록·코드·인용은 이미 거기 있다. `rich_text` 로 더 얻는 것은 코드 언어와 CommonMark 모양이다.
- 시험 워크스페이스에서 목록·코드(언어)·인용·링크가 섞인 메시지를 보내고, 받은 `text` 와 `blocks` 를 나란히 둔다.
- Keeper 가 `text` 로 놓치는 것이 있을 때만 만든다. 만들면 담는 틀 넷(문단·목록·인용·코드)과 글 요소 열(글, 링크, 사람, 채널, 그룹, 방송, 이모지, 날짜, 팀, 색)을 닫힌 합으로 읽는다. 이름 없는 요소가 하나라도 있으면 그 메시지는 통째로 `text` 를 쓴다.

**R1c**: 메시지 고침과 지움을 주변 기록으로 남긴다.

- 「이 메시지가 이렇게 고쳐졌다」를 원문 ts 와 같이 남긴다. 다시 실행하지 않는다.
- masc 는 자기 메시지를 `chat.update` 로 고친다(`keeper_chat_slack.ml:583`, 게이트웨이 `:1238`). Slack 은 이것도 `message_changed` 로 보낸다. 봇이 고친 것은 거른다.

### 3.6 R2 — 차트를 차트로 그린다

- ` ```chart ` 울타리는 이미 `Chart` 대화 블록이 된다(`keeper_chat_blocks.ml` 의 `fenced_chat_block`). Slack 에서는 이것을 `data_visualization` 블록으로 바꿔 답 끝에 붙인다.
- 붙이는 길은 둘이다. `chat.stopStream` 이 이미 블록을 받는다. `chat.appendStream` 은 최상위 `blocks` 인자가 아니라 `chunks` 배열의 `type: "blocks"` 항목으로 블록을 받는다. 12-14 실측에서 이 항목은 글 조각과 섞여 보낸 순서대로 그려졌다(리치 RFC §6).
- 한도: 메시지당 2개. 계열 12개, 계열당 점 20개, 이름표 20자, 축 제목 50자다.
- 한도를 넘으면 masc 가 자르지 않는다. 그 차트는 지금처럼 코드로 두고 이유를 한 줄 붙인다. 글은 다른 Slack 안내와 같이 영어다(`_Slack did not draw this chart: <이유>._`).
- **R2a(답 차트)**: `Keeper_chat_slack_chart.split` 이 답 글에서 그릴 차트 울타리를 빼고 블록을 돌려준다. 끝나지 않은 ` ```chart ` 울타리는 스트림에 싣지 않는다. 닫히면 글에서 빠지고, 블록은 `chat.stopStream` 의 `blocks` 로 답 끝에 붙는다. 스트림은 글 조각마다 같은 함수를 부르므로 이미 보낸 글이 마지막 글의 앞부분으로 남는다. 그래서 스트림을 지우고 다시 보내지 않는다.
- 울타리는 서버의 차트 parser(`keeper_chat_blocks.ml` 의 `parse_chart_fence_json`, 저장되는 `Chart` 블록을 만드는 것)로 읽는다. `chart_type` 이 없으면 꺾은선이고, 점 이름표가 없으면 `#n` 이다. 원 차트는 한 계열의 값들 또는 계열마다 합한 값이다. `color`·`y_max` 는 Slack 에 칸이 없어 Slack 이 정한다.
- 서버 parser 처럼 최상위 울타리만 그린다. 목록·인용 안의 울타리는 코드로 둔다.
- Slack 은 블록 하나를 거절하면 메시지 전체를 거절한다. 그래서 문서에 적힌 규칙을 어기는 차트는 보내지 않는다. 제목과 모든 이름은 한 글자 이상이어야 한다. 글자 수는 UTF-16 단위로 센다. Slack 이 단위를 적지 않았고, UTF-16 단위로 맞으면 코드 포인트로도 맞는다. 빈 축 제목은 빼고 보낸다.
- 스트림은 맨 끝의 닫는 울타리 줄을 줄바꿈이 올 때까지 닫힌 것으로 보지 않는다. ` ``` x ` 처럼 줄이 이어지면 울타리를 닫지 않기 때문이다.
- Slack 이 알림에 보여 주는 `text` 에는 차트 JSON 을 넣지 않는다. 차트를 뺀 글이고, 차트만 있는 답은 차트 제목이다.
- 답 끝에 있는 표는 정렬·검색이 되는 `data_table` 로 그린다. 뒤에 글이 이어지는 표는 마크다운으로 제자리에 둔다. 블록은 글이 다 끝난 뒤에 붙으므로, 옮기면 어느 문단의 표인지 알 수 없다.
- 표를 포함한 답이 한 메시지에 들어가지 않으면 앞 문단, 표, 뒷 문단 순으로 나눠 보낸다. `data_table` 한 화면에는 머리글을 제외하고 최대 100행을 보여 준다. 멘션이 있는 표는 이름이 보이도록 마크다운으로 둔다.
- 리치 RFC 층 2(블록+파일 한 메시지)가 이 층에 붙는다.

### 3.7 W1 — 웹 검색과 출처

- 답 끝에 출처를 붙인다. 그 턴의 `WebSearch`·`WebFetch` 결과에 있는 URL 을 도구 결과의 typed 칸에서 모은다. 답 글을 정규식으로 훑지 않는다.
- 출처는 `rich_text` 의 `citation` 요소(`web`)로 그린다. 요소 모양은 층을 시작할 때 문서와 시험 앱으로 다시 확인한다.
- 도구를 늘 실을지는 지금 규칙대로 잰 호출 수로 정한다. Slack 턴의 `WebSearch` 호출을 일주일 세고, 도구 검색을 거친 뒤에야 부른 비율을 PR 에 적는다.

### 3.8 W2 — Slack 안 검색

`assistant.search.context` 를 부르는 도구 `keeper_slack_search` 를 더한다.

- 봇 권한은 `search:read.public`·`search:read.files`·`search:read.users` 다. 비공개 채널·DM 검색은 사용자 토큰이 필요해 이 층에 넣지 않는다.
- 한 번에 20개까지다.
- Marketplace 앱과 internal 앱만 쓴다. Slack 은 앱을 만든 워크스페이스에 설치된 앱을 internal 로 본다. 운영자가 자기 워크스페이스에 manifest 로 만드는 Keeper 앱이 여기에 든다. 남의 워크스페이스에 배포하면 그곳에서는 unlisted 라 못 쓴다.
- Slack 워크스페이스의 게스트 계정은 AI 기능 앱을 아예 못 쓴다(Slack 문서). masc 의 손님(계정 없는 사람)과 다른 말이다.
- **`action_token`**: 봇 토큰으로 부르려면 매번 필요하다.
  - `app_mention`, `message.im`, `message.mpim`, `message.groups`, 앱을 멘션한 `message.channels` 이벤트에 실려 온다.
  - 토큰 하나는 메시지 하나에 묶이고 만료될 수 있다.
  - masc 는 지금 이 칸을 읽지 않는다. 큐에서 기다리는 동안 만료되는 경우와, 여러 메시지를 묶은 턴에서 어느 토큰을 쓸지를 층을 시작할 때 정한다.
- **막는 규칙**: Slack 은 이 API 의 결과를 저장하거나 복사하지 말라고 한다.
  - masc 는 도구 결과를 대화 기록·도구 blob·기억에 남긴다.
  - 그래서 이 도구의 결과는 「그 provider 호출에만 보이고, 기록에는 채널·ts·permalink 만 남는」 새 결과 종류가 필요하다.
  - 턴 기록 파이프라인을 바꾸는 일이다. 사용자는 파이프라인을 바꾸지 않기로 했다(12-17). `keeper_fork` 로 우회할 수도 없다. fork 는 도구가 없고, 결과가 durable 턴으로 돌아온다.
  - 도구 결과만 막아서는 부족하다. Keeper 가 검색 결과 문장을 답에 그대로 옮기면, 답 글은 대화 기록에 따로 쓰인다(`lib/keeper/keeper_chat_store_turn_append.ml`). 그 답이 Slack 에 게시되고 후속 턴에 다시 읽히는 길도 있다.
  - **그래서 W2 는 미룬다.** 다시 열려면 두 가지가 먼저 정해져야 한다. 하나는 저장하지 않는 도구 결과이고, 다른 하나는 그 결과를 옮겨 쓴 답 글을 어디까지 남기고 누구에게 보이는가이다.

### 3.9 K1 — Slack 스킬과 도구 실림

- 내장 스킬 `skills/slack-keeper/SKILL.md` 를 더한다. 담을 것:
  - Slack 마크다운 규칙과 블록 한도
  - 언제 반응으로 답하고 언제 글로 답하는지
  - 스레드 읽기, 파일 보내기, 출처 다는 법
  - Slack 이 거절하면 거절 문장을 읽고 고쳐 다시 보내는 법
- Slack 턴은 `[Reply delivery]` 뒤에 `[Slack drawing]` 문단을 듣는다(`config/prompts/keeper.md` 의 `context.slack_drawing`).
  - 문단은 Slack 이 그리는 블록과 링크를 펼치지 않는다는 사실, 이 스킬 이름을 적는다(653 B). 스킬은 쓸 수 있을 때만 읽으라고 적는다.
  - Slack 에서 온 일을 이어받는 wake 턴은 `context.wake_slack_drawing` 을 듣는다(595 B, `Keeper_wake_reply_delivery`). wake 턴의 최종 글은 Slack 에 가지 않으므로 최종 글 이야기를 뺀 문단이다.
  - 다른 surface 는 듣지 않는다. 연결 이름은 `Keeper_continuation_channel.kind_of_channel_word` 로 읽고 빠짐없이 가른다.
- 처음에는 다른 내장 스킬처럼 `keeper_capability_search` 로 찾게만 두려 했다. 쟀더니 찾지 않았다(12-17, 연습 앱 DM).
  - 스킬이 없을 때 리더 Keeper 는 Jira 요약에 `section` 목록, `rich_text` 목록을 보냈고, 세 번째 요청에서야 표를 썼다.
  - 같은 리더에게 스킬 전문을 붙여 준 15건 정리는 첫 시도에 `data_table` 과 `raw_number` 칸으로 갔다.
- 스킬 전문을 턴마다 넣지 않는다. 이어 쓰는 세션에서는 턴마다 넣은 글이 기록에 쌓인다. 7.3 KB 를 20턴이면 146 KB 다. 문단만 넣고 스킬은 필요할 때 한 번 읽는다.
- 확인: 스킬을 붙이지 않은 새 세션에서 「15건 정리」 요청이 블록 표로 간다. 안 가면 Slack 앱이 붙은 Keeper 의 시스템 프롬프트에 스킬을 한 번 싣는 안을 RFC 로 쓴다.
- Slack 도구의 `defer_loading` 은 지금 규칙(잰 호출 수)으로만 바꾼다.

### 3.10 G1 — 그룹 DM

앱 설정 템플릿에 `mpim:history`·`mpim:read` 권한과 `message.mpim` 이벤트를 더한다.
그룹 DM 은 채널과 같은 규칙을 따른다. 앱을 부른 글과, Keeper 가 들어간 스레드의 글이 턴을 연다.
Slack 이 그룹 DM 의 멘션을 `app_mention` 으로도 보내는지는 문서에 없다. 둘 다 와도 같은 메시지는 한 번만 받는다(`slack_attention_key`).
코드는 이미 `mpim` 을 읽는다(`slack_gateway_state.ml` 의 `Group_direct_message`). 운영자는 앱을 다시 설치해야 한다.

### 3.11 R3 — 다이어그램 울타리를 그림으로 보낸다

- 대시보드는 다이어그램 울타리를 그림으로 그린다. ` ```mermaid ` 를 비롯해 `dashboard/src/lib/diagram-fence-tags.json` 에 있는 이름(`pie`·`gantt`·`flowchart` 등 32개)은 저장될 때 `Mermaid` 블록이 된다. Slack 에서는 모두 코드로 보인다.
- 그리는 프로그램은 이미 있다. `masc-pele`(`tools/pele`, Pele 1.13.0 + resvg)은 JSON 요청 하나를 stdin 으로 받아 PNG 를 stdout 으로 낸다. 브라우저를 띄우지 않고 링크·외부 이미지를 열지 않는다.
- 12-19 개발 호스트 실측: 노드 4개 flowchart(한국어 이름표)를 같은 요청으로 세 번 그렸다. 9.0초(첫 번째)·4.5초·3.8초가 걸렸다. 357×152 PNG 이고 한국어가 그려졌다. 요청과 명령은 이 절을 더한 PR 본문에 있다.

**길**

1. 울타리 이름은 `Diagram_fence.is_diagram` 이 고른다. 목록은 `dashboard/src/lib/diagram-fence-tags.json` 하나이고, 서버의 채팅 블록·TUI·대시보드가 같은 파일을 읽는다. 이름은 앞뒤 공백을 떼고 소문자로 바꿔 비교한다.
2. 스트림이 닫힌 다이어그램 울타리를 만나면 그 자리에서 글에서 뺀다. R2a 의 `Keeper_chat_slack_chart.split` 이 차트 울타리를 빼는 것과 같은 규칙이다. 끝나지 않은 울타리는 스트림에 싣지 않는다.
3. 뺀 울타리는 비밀을 가린 본문(`keeper_chat_slack.ml` 의 `redact`)으로 바로 그리기 시작한다. 턴이 이어지는 동안 그리므로 답 끝에서 기다리는 시간이 줄어든다. 다 그린 그림은 가린 본문을 열쇠로 둔다. 마지막 글을 짤 때 같은 울타리를 그 열쇠로 찾는다.
   - 열쇠에 없는 울타리는 그때 그린다. 마지막 글은 전체를 가린 뒤 조각으로 나누므로(`reply_pieces`), 긴 울타리가 조각 경계에서 잘리면 열쇠가 달라질 수 있다.
4. 다 그린 PNG 는 채널에 공유하지 않고 올린다(리치 RFC §3.2 층 2 의 `channel_id` 없는 `completeUploadExternal`). 받은 file id 로 `image` 블록(`slack_file {id}`)을 만든다. `alt_text` 는 가린 본문의 첫 줄이다.
5. 그림 블록은 울타리가 나온 조각의 메시지 끝에 붙는다. 스트림한 첫 조각이면 `chat.stopStream` 의 `blocks` 다. 뒤 조각과 스트림 없는 답이면 그 메시지의 `content_blocks_of_text` 다. R2a 의 차트와 같고, 차트와 섞이면 답에 나온 순서를 따른다.
6. 그리지 못한 울타리는 그 메시지 끝에 코드 블록으로 붙이고 이유를 한 줄 단다(`_Slack did not draw this diagram: <이유>._`). 글 가운데로 되돌리지 않는다. 그래야 이미 스트림한 글이 마지막 글의 앞부분으로 남는다.

**그리는 곳과 수명**

- 서버가 `masc-pele` 을 PATH 에서 찾아 Eio 프로세스로 띄운다. `keeper_music_render.ml` 이 `masc-alphatex` 를 띄우는 방식과 같다.
- 그리기는 그 턴의 switch 아래서 돈다. `keeper_chat_slack.ml` 은 지금 switch 를 받지 않으므로 인자로 더한다.
- 턴이 중단되면(세션 멈춤 버튼, 대시보드 멈춤, Steer) 그 switch 가 실패하고 그리던 프로세스도 끝난다.
- 사람이 Slack 스트림만 멈춘 경우(`Stopped_by_user`)는 답이 그대로 나가므로 그림도 붙는다.
- 스트림을 지우고 다시 보내도(`discard_stream_for_replacement`) 다 그린 그림과 그리기를 버리지 않는다. 같은 울타리가 새 스트림이나 마지막 글에 다시 나오면 열쇠로 찾아 쓴다.
- 턴이 끝나면 마지막 글에 없는 열쇠의 그림과 그리기를 버린다.
- 요청·응답 규약(`masc-pele-protocol:2` 영수증, `scene`)은 지금 TUI 의 `lib/masc_tui/app/pele.ml` 안에 있다. 서버는 TUI 라이브러리에 기대지 않는다. 그래서 규약의 순수한 부분을 공용 모듈로 옮긴다. 울타리 이름에서 요청 만들기, scene 을 JSON 으로 쓰기, 영수증 확인이 여기에 든다. 프로세스를 띄우는 쪽만 TUI(Unix)와 서버(Eio)가 따로 갖는다.
- `masc-pele` 이 없으면 울타리는 코드로 남고 이유 줄은 「`masc-pele` is not installed」다. 설치는 `scripts/install-pele.sh` 이고 Node.js 22 이상이 필요하다.

**한도**

- runtime.toml 에 `[slack_diagrams]` 를 새로 둔다. 울타리 본문 크기, 그리는 시간, PNG 크기, 서버 전체에서 동시에 그리는 수, 이 네 값이다.
- 한 턴은 그림을 하나씩 차례로 그린다. 동시 수 상한은 턴이 여럿일 때 CPU 를 지킨다.
- 시간 상한은 동시 수 자리를 기다린 시간까지 센다. 그래서 답 끝에서 그림을 기다리는 시간은 시간 상한을 넘지 않는다.
- 메모리는 따로 재지 않는다. 본문 크기 상한이 큰 그림을 먼저 막는다.
- 메시지 하나의 블록은 50개까지다(`keeper_chat_slack.ml` 의 `slack_max_blocks`). 글·차트·그림·이벤트·피드백 블록을 모두 세어 넘으면, 넘는 그림은 그 메시지 끝에 코드로 남는다. `limit_blocks_for_slack` 은 끝을 잘라 내므로 그보다 먼저 센다.

**보안**

- 울타리 본문은 모델이 쓴 글이라 비밀과 프롬프트 주입이 실릴 수 있다. 그래서 가린 본문으로 그린다(길 3). 글로 가는 Slack 길이 모두 `redact` 를 거치는 것과 같다.
- `masc-pele` 은 오프라인이고 링크·외부 이미지를 열지 않는다. 그리는 동안 밖으로 나가는 요청이 없다.
- 크기·시간·동시 수 상한이 큰 다이어그램으로 CPU 를 오래 잡는 것을 막는다.

**순서와 남은 확인**

- R3 은 R2b(리치 RFC 층 2, 공유하지 않고 올리기 + `image` 블록)가 main 에 들어간 뒤에 한다.
- `slack_file` `image` 블록을 `chat.stopStream` 의 `blocks` 로 보내 본 적이 없다. 리치 RFC §6 은 스트림 블록으로 `data_table`·`table`·`data_visualization`·`carousel`·`actions` 만 쟀다. Slack 은 블록 하나를 거절하면 모두 거절하므로 차트까지 같이 사라진다. R3 전에 잰다.
- 리치 RFC §8 의 열린 질문이 R3 에도 걸린다. 워크스페이스 주인이 아닌 사람에게 공유하지 않은 파일의 그림이 보이는지 아직 재지 않았다. 안 보이면 그림을 스레드에 파일로 공유하는 길로 바꾼다. 그러면 그림은 답 아래 별도 메시지가 된다.

**고르지 않은 길**

- Keeper 가 그림 도구를 불러 PNG 첨부를 만들게 하는 길. 이미 있는 첨부 → Slack 파일 길을 그대로 쓴다는 장점이 있다. 그러나 Keeper 가 Slack 에 맞춰 답을 달리 써야 한다. 대시보드에서는 같은 울타리가 이미 그림이라, 같은 답이 화면마다 다르게 보이는 일을 Keeper 에게 떠넘긴다.

### 3.12 F2 — 스레드에 앞서 올라온 파일을 골라 읽는다

어제 스레드에 올라온 PDF 를 오늘 Keeper 에게 물으면, Keeper 는 파일 이름만 안다.
§3.4 F1 은 「Keeper 가 그중 하나를 골라 읽을 수 있다」고 적었지만 그 길이 없다.

- **[사실]** 스레드 읽기(`keeper_surface_read` `mode=thread`)는 글마다 `ts` 와 파일의 `id`·`name`·`mimetype`·`size` 를 준다(`keeper_slack_thread_read.ml` 의 `file_json`). 비공개 주소는 앱 토큰이 있어야 열려서 일부러 뺐다.
- **[사실]** 턴을 연 메시지의 파일은 `Server_slack_inbound_files.load` 가 내려받아 첨부 저장소에 둔다. 종류별 상한(그림 `vision.max_image_bytes`, 문서·소리 `Attachment_store.max_bytes`, 영상 `Attachment_store.max_video_bytes`)과 `[slack_files] download_deadline_sec` 을 쓴다.
- **[사실]** 도구 결과는 글만이 아니다. `Keeper_tool_execution.t` 의 `content_blocks` 가 모델에 간다. `keeper_image_read` 가 이미 그림 블록을 돌려준다.
- **[사실]** 모델이 문서·소리 블록을 받지 못하면 `Keeper_media_reading` 이 그 블록을 글로 읽어 넘긴다. 도구 결과 안의 블록도 읽는다(`keeper_media_reading.ml` 의 `ToolResult` 갈래).
- **[사실]** 스레드 읽기는 글마다 쓴 사람의 자리를 단다(`Outside_text_writer.writer` 가 `Principal` 또는 `Standing`). 이 자리는 `proofs/outside_text` 가 증명한 `Outside_text_laws.standing_of` 에서 나온다.

**길**

1. `keeper_surface_read` 에 `mode=file` 을 더한다. 인자는 `mode=thread` 와 같은 `surface`·`channel_id`·`thread_ts` 에 파일이 달린 글의 `ts`, 그리고 `file_id` 를 더한 다섯이다.
2. masc 는 그 글 하나를 Slack 에서 다시 읽는다(`Slack_rest_client.thread_message_at`, `conversations.replies` 에 `oldest`·`latest` 를 그 `ts` 로 둔 창). `mode=thread` 와 같은 앱 토큰과 같은 채널 확인(`slack_reaction_channel_with_route`)을 거친다.
   - 그 글이 없거나, 그 글의 스레드가 `thread_ts` 가 아니거나, 그 글에 `file_id` 가 없으면 거절한다.
   - 그래서 id 만 알아서는 봇이 볼 수 있는 다른 파일을 읽지 못한다. 긴 스레드도 Slack 을 한 번 부른다.
3. 내려받기 전에 그 글을 쓴 사람의 자리를 본다(`Outside_text_writer.writer`). `Principal`(이 턴의 주인)이 아니면 내려받지 않는다. 이름·종류·크기·쓴 사람 자리 한 줄을 성공 결과로 돌려준다. 그래서 남이 올린 바이트는 저장소에 들어오지 않는다. §3.4 의 사용자 결정(손님 파일은 주인 턴에 한 줄)을 남이 올린 파일 전체로 넓힌 것이다.
4. 파일 하나를 읽는 일은 턴 시작 읽기와 같은 함수가 한다. 지금 `Server_slack_inbound_files` 안에 있는 파일 하나 읽기를 `lib/keeper` 로 옮기고 두 길이 함께 부른다. 종류 고르기, 상한, HEIC 미리보기, `files.info` 다시 읽기가 여기에 든다. `lib/server` 는 이미 `lib/keeper` 를 부르므로 방향이 맞다.
5. 내려받은 바이트는 턴 시작 읽기처럼 `Attachment_store.put ~origin:Connector_inbound` 로 둔다. 같은 바이트는 같은 id(sha256)라 두 번 읽어도 한 벌이다.
6. 모델에게 줄 블록은 `keeper_image_read` 처럼 `Llm_provider.Types.content_block` 을 Base64 로 직접 만든다. 종류는 F1 과 같이 `Attachment_store` 가 고른다. 그림은 `Image`, PDF·Office 문서(HWP·DOCX·XLSX·PPTX 등 `Document_format`)·글 파일은 `Document`, 소리는 `Audio` 블록이다. 이 블록을 받지 못하는 모델에는 `Keeper_media_reading` 이 글로 읽어 넘긴다.
7. 읽지 못하면 이유를 Keeper 에게 돌려준다. 그 글이 스레드에 없음, 그 글에 그 파일이 없음, 상한을 넘는 크기, 기한 초과, 내려받기 실패, 영상(도구 결과에 실을 블록이 없음)이 각각 다른 갈래다.

**한도**

- 한 번에 파일 하나를 읽는다. 상한은 턴 시작 읽기와 같은 값이다. 기한은 같은 `[slack_files] download_deadline_sec` 을 파일 하나마다 새로 잰다.

**계정이 꺼진 설치**

- 계정이 꺼진 설치에서는 `Outside_text_writer.read_facts` 가 모든 사실을 `Not_read` 로 둔다. 그러면 어떤 글도 `Principal` 이 아니어서 `mode=file` 은 늘 한 줄만 준다.
- F1 은 같은 설치에서도 턴을 연 글의 파일을 읽는다. 그 글은 턴을 연 사람이 썼기 때문이다. F2 는 남의 파일을 가를 근거가 없는 설치에서 내용을 주지 않는다. 두 길이 다른 것은 이 차이 때문이다.

**보안**

- 비공개 주소는 여전히 Keeper 에게 주지 않는다. masc 가 토큰으로 받는다. `Slack_rest_client.download_private_file` 은 slack.com 밖으로 토큰을 보내지 않는다.
- 남이 올린 파일은 내려받지도 않는다(길 3). 손님 파일은 손님의 턴이 턴 시작 때 읽는다(§3.4).
- 쓴 사람은 파일이 달린 글을 쓴 사람이다. `Slack_file_object` 에는 올린 사람 칸이 없다. 주인이 남의 파일을 자기 글로 다시 공유하면 주인 파일로 본다. 그 파일을 고른 사람이 주인이기 때문이다.

**고르지 않은 길**

- 내려받기만 하고 첨부 id 를 돌려주는 길. 그림은 `keeper_image_read` 로 이어 읽을 수 있다. 그러나 PDF·글 파일을 읽는 Keeper 도구가 없어서 그 둘은 다시 막힌다. 도구를 두 번 부르는 일도 Keeper 에게 떠넘긴다.

**열린 질문**

- 링크된 동료(`Linked_person`)가 올린 파일도 한 줄만 줄 것인가. 아니면 남의 글처럼 읽게 하고, 밖으로 나가는 행동 전에 묻게 할 것인가(`RFC-a-turn-that-read-others-text-asks-before-acting-outward`).
- 계정이 꺼진 설치에서 F2 로 내용을 줄 근거를 무엇으로 삼을 것인가. 지금 설계로는 한 줄만 준다.

## 4. 하지 않는 것

지금 층에 넣지 않는다. §5 층이 끝나고 잰 뒤 다시 본다.

| 기능 | 까닭 |
|---|---|
| `assistant_view`, `assistant.threads.setStatus`·`setTitle` | `assistant_view` 는 2027년 2월에 폐기된다. 두 메서드는 `agents.sessions.*` 로 바뀌었다 |
| `assistant.threads.setSuggestedPrompts` | 서버가 문구를 지어 보내지 않는다. 추천 질문은 manifest 의 고정 값이다(`RFC-a-slack-app-is-one-keepers-agent` §4) |
| 옛 검색 `search.messages` | 사용자 토큰만 된다. Slack 이 Real-time Search 앱에서 쓰지 말라고 한다 |
| 봇 토큰으로 채널 기록 읽는 도구 | 사람이 못 보는 채널을 Keeper 가 읽게 된다(`RFC-a-slack-app-is-one-keepers-agent` §4) |
| 모달·Home 탭 | 양식 입력이 필요한 사용 사례가 아직 없다 |
| 캔버스·리스트·북마크·핀·할 일 | 같은 일을 masc Board·Task 가 한다. 쓰는 곳이 생기면 그때 한다 |
| Work Objects·`chat.unfurl` | masc 링크를 Slack 에 펼칠 공개 주소 정책이 없다 |
| `chat.scheduleMessage` | masc 일정(`masc_schedule_*`)이 같은 일을 한다 |
| 워크플로 단계·Slackbot 스킬·Slack MCP 서버 | Slack 이 masc 를 부르는 쪽이다. Keeper 가 Slack 을 쓰는 이 RFC 와 방향이 반대다 |

## 5. 순서

| 층 | 내용 | 확인 |
|---|---|---|
| L1 | Slack 거절 이유를 Keeper 에게(리치 RFC 층 1). #60315, 리뷰 P2 둘 고침 | `alert` 블록을 보낸 Keeper 결과에 json-pointer 문장이 있다 |
| 5a | 텍스트 첨부(리치 RFC 층 5a). #60316, 리뷰 P1·P2 고침 | 256 KiB 텍스트를 읽고, 1바이트 넘으면 거절 이유를 말한다. 비밀은 가려 저장된다 |
| S1 | 링크 펼침 끄기. #60317 | 보낸 본문 두 곳 모두 두 칸이 `false` 다. URL 이 든 Keeper 답에 미리보기가 없다 |
| R1a | Slack 표기 읽기. #60318 | `a &lt; b <#C1\|general> <!here> <https://x\|x 문서>` 가 `a < b #general @here [x 문서](https://x)` 로 Keeper 에게 간다. 스레드 읽기도 같다 |
| E1 | 턴 상태 반응 | 채널 멘션 하나에 👀→⏳→✅ 가 차례로 보이고 끝나면 ✅ 만 남는다. 실패는 ❌, 멈춤은 ⏹️ 다. `[slack.status_reactions]` 에 더한 이모지도 같이 달리고 떨어진다. 반응 실패는 operation 상태를 바꾸지 않는다 |
| F1 | 받은 파일 모두 읽기(리치 RFC 층 5b) | PDF·CSV·PNG 를 보낸 턴에서 Keeper 가 셋의 내용을 말한다. 손님이 올린 CSV 는 손님의 턴이 읽고, 주인 턴의 스레드 읽기에는 이름·종류·크기 한 줄만 있다 |
| E2 | 사람 반응을 입력으로 | Keeper 답에 👍 를 달면 Keeper 턴이 열리고 입력에 그 반응이 있다. 다른 메시지 반응과 다른 Keeper 앱의 E1 반응으로는 턴이 안 열린다. 워크스페이스가 만든 이모지를 Keeper 가 이름으로 찾아 단다 |
| R2a | 답 차트 | ` ```chart ` 가 든 답이 한 메시지에 `data_visualization` 으로 그려진다 |
| R2b | 블록과 파일을 한 메시지로(리치 RFC 층 2) | 리치 RFC §5 층 2 의 확인 줄 |
| R1c | 고침·지움 기록 | 사람이 고친 메시지가 주변 기록에 새 글로 남는다. masc 가 고친 승인 글은 남지 않는다 |
| W1 | 출처와 웹 검색 실림 | 웹 검색을 쓴 답 끝에 출처 링크가 있다. 일주일 호출 수가 PR 에 있다 |
| K1 | Slack 스킬 | `keeper_capability_search` 가 「Slack 표」로 이 스킬을 찾는다 |
| L3·L4·L6 | 템플릿, 턴을 끝내지 않는 블록 도구, 템플릿 버튼(리치 RFC 층 3·4·6) | 리치 RFC §5 의 확인 줄 |
| R1b | `rich_text` 읽기 | 잰 결과가 PR 에 있다. 만들면 코드 언어가 Keeper 입력에 있다 |
| W2 | Slack 안 검색 — 미룸(§3.8) | 저장하지 않는 도구 결과와 답 글 보관 범위가 정해진 뒤. 검색 결과 문장을 Keeper 가 답에 그대로 옮겨도 대화 기록·blob 어디에도 남지 않는다 |
| G1 | 그룹 DM | 그룹 DM 의 멘션에 Keeper 가 답한다 |
| F2 | 스레드에 앞서 올라온 파일 읽기(§3.12) | 계정을 쓰는 설치에서, 주인이 PDF 를 올린 스레드에서 다음 턴의 Keeper 가 `mode=file` 로 그 PDF 내용을 말한다. 손님이 올린 CSV 는 한 줄만 받는다. 스레드에 없는 file id 는 거절된다 |
| R3 | 다이어그램 그림(§3.11), R2b 뒤 | ` ```mermaid ` 가 든 답 끝에 그림이 붙고 글에는 울타리가 없다. 그림 안에 비밀이 있으면 가려져 그려진다. `masc-pele` 이 없는 호스트에서는 코드와 이유 한 줄이 붙는다 |

순서의 까닭:

- L1·5a·S1·R1a 는 코드와 리뷰가 끝났다. Draft PR 이 열려 있다.
- E1·F1 은 사용자가 Slack 에서 바로 느끼는 것이다.
- R1b 는 잴 것이 남아 있어 뒤에 둔다. W2 는 미뤘다.
- R2a(답 차트)는 L4 보다 먼저 했다. L4 를 맡은 가지가 없었고, 답에 쓴 차트가 JSON 으로 보이는 것이 더 자주 겪는 일이다. L4 는 `content_blocks_of_text` 를 고칠 때 차트 블록을 그대로 이어받는다. 리치 RFC 층 2(블록+파일)는 R2b 로 뒤에 한다.

각 층은 main 위의 짧은 stack 하나다. 빌드와 시험은 CI `test.yml` 대상 실행으로 한다.

## 6. 운영자가 할 일

- 시험 앱에 권한을 더하고 다시 설치한다: `emoji:read`(E2), `mpim:history`·`mpim:read`(G1), `search:read.public`·`search:read.files`·`search:read.users`(W2).
- 이벤트를 더한다: `message.mpim`(G1).
- 권한과 이벤트를 적은 곳 셋을 같은 층에서 고친다. 설정 화면의 안내 문구는 매니페스트에서 수를 센다.
  - `dashboard/src/workspaces/runtime/slack-agent-manifest.ts`: 「앱 설정 템플릿 복사」가 이것을 복사한다.
  - `docs/guides/slack-keeper-app.ko.md`, `docs/CONNECTOR-CONFIG-SCHEMA.md`.

## 7. 사용자 답 (12-17)

| 질문 | 답 | 반영한 곳 |
|---|---|---|
| 1. W2 결과 보관 | 턴 기록 파이프라인은 바꾸지 않는다. W2 는 미룬다 | §3.8, §5 |
| 2. E2 깨우기 | 이대로. Keeper 가 쓴 메시지의 반응은 턴을 연다. 다른 메시지의 반응은 기록하지 않는다(12-17 에 바꿈) | §3.3 |
| 3. Slack 데이터 보관 | masc 기본(durable 저장)을 따른다 | 아래 |
| 4. E1 이모지 | 기본 다섯(👀⏳✅❌⏹️)에 설정으로 더한다 | §3.2 |
| 5. §4 목록 | 넣을 것 없다 | §4 그대로 |
| 6. F1 손님 파일 | 읽을 수 있으면 읽는다. 후보 (a)·(b) 를 같이 한다 | §3.4 |

질문 3 의 전제를 고친다. 이 RFC 초안은 「개인 워크스페이스에서 self-host 로 쓰는 지금」이라고 적었다. 실제로는 여러 사람이 함께 쓰는 워크스페이스에서도 쓴다. 그래도 답은 durable 저장이다.

- 기간으로 지우는 보관 한도는 없다(코드 읽기, 12-17).
- Slack 에서 온 글은 Keeper 의 대화 기록(`.masc/keeper_chat/<keeper>.jsonl`)에 쌓인다. 이 기록은 그 Keeper 를 지울 때 지워진다(`lib/server/server_dashboard_http_delete_actions.ml`). Slack 주변 기록(attention, `.masc/external_attention/<keeper>.jsonl`)도 그때 같이 지워진다. 사람이 자기 대화를 지우는 길(`lib/server/server_keeper_conversation_purge.ml`)은 두 기록을 건드리지 않는다.
- Keeper 를 지워도 남는 것이 있다. fork 에게 넘긴 글의 사본은 `.masc/keeper-forks.sqlite3` 에 남는다. 받은 첨부 파일도 남는다. 참조가 끊긴 첨부를 지우는 함수(`Attachment_store.delete_unreferenced`)는 있지만, 서버도 운영 명령도 부르지 않는다.
- 보관 한도가 필요해지면 별도 RFC 로 다룬다.
