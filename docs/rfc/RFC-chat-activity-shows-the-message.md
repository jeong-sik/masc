---
rfc: "chat-activity-shows-the-message"
title: "커넥터 타임라인의 Discord·Slack 줄은 무슨 말이 오갔는지 보여 준다"
status: Draft
created: 2026-12-16
updated: 2026-12-16
author: claude
supersedes: []
superseded_by: null
related: []
---

# RFC: 수발신 줄은 무슨 말이 오갔는지 보여 준다 (chat-activity-shows-the-message)

## 0. 요약

커넥터 타임라인에서 Discord 메시지 한 건은 이렇게 보인다.

```
23:44:39  Discord ↙ 메시지 수신   수신됨  sangsu  1064370068303126588  #sangsu  대화 열기
```

누가 무슨 말을 했는지는 없다. 운영자는 「대화 열기」를 눌러 Keeper 대화를 뒤져야 한다.
같은 화면의 Gmail·Drive·Jira 줄은 받은 결과를 카드로 보여 준다. 메신저만 비어 있다.

이 RFC 는 수발신 줄에 보낸 사람과 본문 앞부분을 붙인다.
본문 사본을 새로 저장하지 않는다. 본문은 이미 Keeper 쪽 기록에 있다.
수발신 페이지를 읽을 때 그 기록을 찾아 붙여 보낸다.

## 1. 지금

### 1.1 수발신 기록은 경로와 결과만 담는다

`lib/external_activity.mli` 첫 주석이 계약이다.
「The projection contains routing labels and outcomes only.」
한 줄에는 서비스, 서버·워크스페이스 id, 채널 이름, 방향, 결과, 시각만 있다.
대시보드 `Receipt` 타입(`dashboard/src/workspaces/keepers/external-activity.ts`)도 같다.

### 1.2 본문은 다른 기록에 이미 있다

수발신 기록의 `key` 는 원본 기록을 가리킨다. 다만 저장할 때 해시로 바뀐다.

| 줄 | `key` 를 넣는 곳 | `key` 가 가리키는 원본 | 원본에 있는 것 |
|---|---|---|---|
| 메시지 수신·채널 관찰 | `keeper_external_attention.ml` `record` | external-attention `item.event_id` | `content_preview`, `actor.display_name`, `conversation.surface`(채널 이름) |
| 답장 | `server_routes_http_keeper_stream.ml` `observe_reply` | `reply_key ~operation_id ~first_seq` | 그 operation 의 대화 기록 |
| 운영자 답장(Discord) | `server_discord_operator_reply.ml` `dispatch` | `operation_id` | 그 operation 의 대화 기록 |
| 도구로 보낸 글 | `keeper_tool_in_process_runtime.ml` `post` | 없음. `Random_id.uuid_v7 ()` | — |

도구로 보낸 글만 원본을 가리키지 않는다. 그 글의 본문은 도구 호출 기록의 인자에 있다.

### 1.3 서버 이름은 어디에도 없다

external-attention 의 Discord surface 는 `guild_id` 만 가진다. `source_label` 은 `"discord"` 다.
그래서 타임라인은 서버를 숫자 id 로 보여 준다. 이 RFC 는 서버 이름을 다루지 않는다(§6).

## 2. 목표

- 받은 줄에 보낸 사람 이름과 본문 앞부분이 보인다.
- 보낸 줄(답장·운영자 답장·도구로 보낸 글)에 보낸 본문 앞부분이 보인다.
- 본문을 볼 권한은 지금 그 Keeper 의 비공개 기록을 읽는 권한과 같다.
- 원본 기록이 지워지면 타임라인에서도 본문이 사라진다.

## 3. 방법

### A. 수발신 기록에 본문 사본을 싣는다

`External_activity.observe` 에 본문 앞부분을 넘겨 activity DB 에 같이 저장한다.

- 장점: 페이지를 읽을 때 다른 저장소를 열지 않는다.
- 단점: 비공개 메시지의 사본이 두 번째 저장소에 생긴다.
- 단점: 원본 대화나 attention 기록을 지워도 사본이 남는다. 지우는 길을 따로 만들어야 한다.
- 단점: activity DB 에 본문 칸이 생겨 형식 번호가 오른다(§3.1).

### B. 대시보드가 줄마다 원본을 읽는다

수발신 페이지는 원본 참조만 내보내고, 대시보드가 줄마다 원본을 따로 읽는다.

- 장점: 사본이 없다.
- 단점: 한 페이지(최대 100줄, `External_activity.page_size`)에 요청이 100번 더 간다.
  2026-12-15 운영 실측에서 터널 너머 요청 하나가 약 1초였다.

### C. 서버가 페이지를 만들 때 원본을 붙인다 (정함)

activity DB 에는 원본 참조를 평문으로 남긴다. 해시 대신 원본을 다시 찾을 수 있는 값이다.
`page`·`page_with_visibility`·`from_receipt` 가 페이지를 만들 때 참조로 원본을 찾아 붙인다.

- 받은 줄: external-attention 에서 `event_id` 로 찾아 `content_preview` 와 `actor.display_name` 을 붙인다.
- 답장·운영자 답장: 대화 기록에서 operation 으로 찾아 Keeper 가 보낸 본문을 붙인다.
- 도구로 보낸 글: `post` 가 도구 호출 id 를 `key` 로 넘긴다. 페이지는 도구 호출 기록의 본문 인자를 붙인다.

원본을 못 찾으면 본문 칸을 비워 둔다. 그 사실을 줄에 적는다(「원본 기록 없음」).
원본을 못 찾았다고 줄을 빼거나 다른 값으로 채우지 않는다.

- 장점: 사본이 없다. 원본이 지워지면 같이 사라진다.
- 장점: 대시보드는 한 번 읽는다.
- 단점: 페이지를 만들 때 원본 저장소를 줄 수만큼 조회한다. 같은 Keeper 의 기록은 한 번 열어 모아 찾는다.
- 단점: activity DB 에 참조 칸이 생겨 형식 번호가 3 에서 4 로 오른다(§3.1).

### 3.1 activity DB 형식

activity DB 는 지금까지 제자리에서 올려 왔다(`ensure_schema`, v0→v3, v1 은 `ALTER TABLE`).
masc 규칙은 옛 데이터를 위한 변환 코드를 만들지 않는 hard cut 이다. 둘을 비교한다.

- hard cut: 형식 4 만 읽는다. 업그레이드할 때 activity DB 를 지운다(Fresh state required).
  타임라인의 지난 수발신 기록이 사라진다. 원본(대화·attention·webhook 접수함)은 남는다.
- 칸 추가: `ALTER TABLE ... ADD COLUMN` 한 줄. 옛 줄은 참조가 비어 본문 없이 보인다.

이 DB 는 원본이 아니라 보기용 사본이다. 지워도 잃는 것은 타임라인의 지난 줄뿐이다.
그래서 hard cut 을 고른다.

## 4. 권한

본문을 붙이는 줄은 `owner = Keeper` 인 줄뿐이다.
`page` 는 이미 호출자가 읽을 수 있는 owner 만 받는다(`readers`).
Webhook 줄(`owner = Installation`)은 지금처럼 수신 내용 보기로 본다.

## 5. 표시

- 서버는 원본의 본문을 자르지 않고 보낸다. external-attention 의 `content_preview` 가 이미 미리보기다.
- 대시보드는 두 줄까지 보여 주고 나머지는 펼쳐 본다. 길이 기준은 CSS 줄 수다. 글자 수 상수를 두지 않는다.
- 본문에 비밀값이 섞일 수 있다. 원본을 기록할 때 이미 가리는지는 확인하지 않았다(§8).

## 6. 하지 않는 것

- 서버 이름 표시. 게이트웨이가 관찰 시점에 이름을 기록해야 한다. 별도 RFC 로 낸다.
- 첨부 파일 미리보기.
- Telegram·iMessage. 두 채널의 받은 줄은 `gate_keeper_backend.ml` 이 operation id 로 기록한다.
  답장 줄과 같은 경로로 붙일 수 있다. Discord·Slack 이 끝난 뒤 같은 층 3 으로 더한다.

## 7. 층

1. activity DB 가 원본 참조를 평문으로 남긴다. 도구로 보낸 글이 도구 호출 id 를 `key` 로 넘긴다. 형식 번호를 4 로 올리고 changelog 에 Fresh state required 를 적는다.
2. `page` 가 받은 줄에 external-attention 본문과 보낸 사람을 붙인다.
3. `page` 가 보낸 줄에 대화 기록·도구 호출 기록의 본문을 붙인다.
4. 대시보드 수발신 줄이 보낸 사람과 본문을 두 줄로 보여 준다.

각 층은 운영 타임라인에서 Discord 한 건을 주고받아 화면으로 확인한다.

## 8. 정한 것과 열린 질문

정한 것(2026-12-16):

- 방법은 C 다. 화면은 본문 앞부분을 보여 주고, activity DB 는 사본을 저장하지 않는다.
- activity DB 는 형식 4 로 hard cut 한다(§3.1). 옛 형식을 옮기는 코드는 쓰지 않는다.

열린 질문:

- 대화 기록에서 operation 의 본문을 찾는 비용. 답장 줄 100개가 오래된 operation 을 가리키면 대화 기록을 멀리까지 읽는다. 층 3 전에 운영 기록으로 잰다.
- external-attention 의 `content_preview` 와 대화 기록 본문이 비밀값을 가린 채 저장되는지. 층 2 전에 기록 코드를 읽어 확인한다.
