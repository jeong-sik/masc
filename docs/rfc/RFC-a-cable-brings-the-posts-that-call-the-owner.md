---
rfc: "a-cable-brings-the-posts-that-call-the-owner"
title: "채널에서 주인을 부른 글을 케이블로 Keeper 에게 보낸다"
status: Draft
created: 2026-12-23
updated: 2026-12-23
author: claude
related: ["connector-requests-and-human-approval", "a-turn-that-read-others-text-asks-before-acting-outward", "a-patch-cable-runs-a-named-keeper-walk"]
---

# 채널에서 주인을 부른 글을 케이블로 Keeper 에게 보낸다

- 코드 기준: main `6c38b746e35`.
- **바뀌는 동작**: 운영자가 고른 Slack 채널에서 누가 Keeper 앱의 주인을 `@` 로 부르면, 그 글이 Keeper 를 깨운다. 케이블이 없으면 지금과 같다.

## 0. 요약

주인은 채널에서 자기를 부르는 글에 Keeper 가 대신 답해 주기를 바란다.
지금은 앱이 그 글을 받아도 버린다. 쓴 사람이 주인도 손님도 아니기 때문이다.
지시문으로 「이 채널에서만 답하라」고 쓰면 모델이 따를 때만 지켜진다.

이 RFC 는 채널과 부른 사람을 케이블 조건으로 옮긴다. 서버가 글을 고르고, 모델은 어떻게 답할지만 정한다.

```toml
[[cables]]
id = "owner-called"
from = "keeper:desk.out.owner_mention"
to = "keeper:desk.in.inbox"
wake = "now"
channels = ["C0123456789"]

[[outside_text]]
keeper = "desk"
writers = ["stranger", "linked_person"]
ask = ["answers_here"]
```

케이블은 어느 글이 Keeper 를 깨우는지 정한다. 아래 규칙은 답하기 전에 주인에게 묻게 한다. 규칙은 지금 있는 것이고, `answers_here` 만 새로 고를 수 있게 한다.

## 1. 지금 코드

| 무엇 | 어디 |
|---|---|
| 봇을 부르지 않은 사람 글은 관찰 길로 간다 | `slack_gateway_state.ml` 의 `Emit_ambient` |
| 관찰 길은 주인만 받는다. 다른 사람의 글은 기록 없이 버린다 | `Server_slack_sender_gate.Ambient : takes_no_guests path` |
| 받은 글은 기록한 뒤 운영 Keeper 를 깨운다 | `finish_ambient_original` → `Server_connector_attention_delivery.deliver` |
| 글이 부른 사람 목록은 이미 있다 | `Slack_gateway_state.Message_create.mentioned_user_ids` |
| 앱의 주인 계정은 이미 기록돼 있다 | 권한 원장의 `slack_link` 가운데 `keeper_owner` |
| 케이블의 `when` 은 글쓴이만 고른다. 채널은 못 고른다 | `Patchbay_signal.Filter_writers` |
| 관찰한 글은 세션 기록에 `unknown` 으로 오른다. 누가 썼는지는 오르지 않는다 | `Keeper_request_writers.section_writers` 의 사건 칸 |
| 승인 규칙의 `ask` 에 `answers_here` 를 적으면 저장할 때 거절한다 | `Outside_text_laws.row_shape_ok` |

`unknown` 은 Goal, Task, 기억에서 온 줄에도 붙는다. 그래서 지금 기록으로는 규칙이 동료의 글만 고르지 못한다. 관찰 길에 주인 글만 오는 동안은 문제가 되지 않는다.

## 2. 결정

### D1. 새 출력 잭 `out.owner_mention`

- 다음이 모두 참이면 사건 하나가 난다.
  - 사람이 채널에 쓴 글이다. 봇과 앱의 글, DM 은 아니다.
  - 그 글이 앱에 등록된 주인을 부른다. `mentioned_user_ids` 에 주인의 Slack 사용자 ID 가 있는지 본다. 이름이나 글 내용은 보지 않는다.
  - 봇을 같이 부르지 않았다. 같이 불렀으면 지금처럼 턴 길로 간다.
  - 주인이 쓴 글이 아니다. 주인의 글은 이미 관찰 길로 온다.
- 받는 잭은 같은 Keeper 의 `in.inbox` 다. 다른 Keeper 의 잭으로 이으면 저장할 때 거절한다. 답할 앱이 그 Keeper 의 것이기 때문이다.

### D2. 케이블 칸 `channels`

- 채널 ID 목록이거나 `"any"` 다. `out.owner_mention` 케이블에는 꼭 적는다. 앱이 들어간 채널 모두에서 답하는 일이 빠뜨린 칸 하나로 시작되지 않게 한다.
- 다른 잭의 케이블에 적으면 거절한다.
- Rack 은 `Keeper_slack_channel_names.channels` 의 이름으로 고르게 하고 ID 로 저장한다.

### D3. 케이블은 권한을 주지 않는다

- 쓴 사람은 손님이 되지 않는다. DM, 봇 멘션, 승인에서 받는 대우는 그대로다.
- Keeper 의 턴은 관찰로 깬 자율 턴이다. 쓴 사람이 연 턴이 아니다. 주인공은 자율 턴의 규칙을 그대로 쓴다.
- [채널 요청과 사람 승인](RFC-connector-requests-and-human-approval.md) §1 의 「채널에 참여했다는 사실만으로 권한이 생기지 않는다」를 지킨다. 그 RFC 의 `out.connector_message` 는 권한이 있는 사람의 요청이고, 이 잭은 주인에게 온 글의 관찰이다. 그래서 잭을 나눈다.
- 깨우는 것은 운영 Keeper 뿐이다. 개인 Keeper 를 다른 사람의 글이 깨우는 일은 이 RFC 에 없다.

### D4. 글쓴이를 신원으로 기록한다

- 이 케이블이 가져온 글로 깬 턴은 돌기 전에 그 글쓴이의 신원을 세션 기록에 올린다. 채팅 턴이 말한 사람을 올리는 것과 같다. 올리지 못하면 돌지 않는다.
- 그러면 `[[outside_text]]` 규칙이 그 사람을 `stranger`, `linked_person`, `guest` 로 가려 본다.

### D5. 답하기 전에 묻는 것은 지금 규칙으로 한다

- `[[outside_text]]` 의 `ask` 에 `answers_here` 를 고를 수 있게 한다. 같은 대화에 도구로 글을 올리는 일이다. 새 장치, 새 칸, 새 대기열을 만들지 않는다.
- 규칙이 `answers_here` 를 적지 않으면 지금처럼 묻지 않는다.
- 자율 턴의 질문은 지금처럼 Keeper Gate 의 대기열로 간다. 승인하면 Keeper 가 깨어 이어 간다.
- 예시처럼 `answers_here` 만 적은 줄은 다른 채널에 올리는 예약 보고를 묻지 않는다. 그 일은 `posts_elsewhere` 다.
- 세션 기록은 줄지 않는다. 동료 글을 한 번 읽은 세션은 그 뒤에도 같은 대화에 올리는 글마다 묻는다. 턴의 마지막 답은 도구로 올리는 글이 아니라서 주인과의 DM 은 그대로다.

### D6. 다시 읽을 때

- 글을 기록할 때 어느 케이블이 골랐는지 같이 적는다. 턴을 열기 전에 케이블을 다시 본다. 그사이 꺼졌거나 채널이 빠졌으면 깨우지 않는다.
- 패치를 읽지 못하면 Slack 에 받았다고 답하지 않는다. Slack 이 다시 보낸다.

## 3. 증명하는 것

1 과 2 는 `proofs/connector` 에 판정 하나로 더하고, 추출한 OCaml 을 관문이 쓴다.

1. 케이블이 없거나 채널이 목록에 없으면 다른 사람의 글은 지금처럼 버려진다.
2. 이 판정은 어떤 입력에도 「턴을 연다」를 돌려주지 않는다.
3. `answers_here` 를 적은 줄이 맞으면 그 호출은 묻는다. 적은 줄이 없으면 `answers_here` 의 판정은 지금과 같다. 이것은 `proofs/outside_text` 에 더한다.

Slack 전달, 원장 읽기, 모델이 쓴 답의 내용은 증명 밖이다.

## 4. 견준 길

| 길 | 고르지 않은 까닭 |
|---|---|
| 다른 Keeper 가 채널을 브라우저로 돌며 찾아 넘긴다 | 앱이 이미 받는 글을 늦게 다시 찾는다. 채널 제한이 지시문에만 있다 |
| 채널을 통째로 손님으로 허락한다 | 채널에 있는 모두가 Keeper 에게 일을 시킬 수 있게 된다 |
| `out.connector_message` 의 `when` 에 채널을 더한다 | 그 잭은 턴을 연다. 부르기만 한 글과 요청이 섞인다 |
| 케이블에 `reply = "ask"` 칸을 둔다 | 도구를 실행하기 전에 정하는 장치가 이미 셋이다(채팅 도구 승인, `[[outside_text]]`, Keeper Gate). 네 번째가 되면 왜 멈췄는지 찾을 곳이 는다 |
| walk 가 답한다 | 본 대화와 갈라져서 새어 나갈 기억이 적다. 하지만 walk 의 도구는 웹 검색 하나라 이슈와 PR 을 못 본다. 도구가 늘면 받는 잭으로 `walk:<id>.in.run` 을 연다 |

## 5. 하지 않는 것

- 답한 스레드에 이어지는 답글. 다시 부르면 다시 온다.
- 답의 내용 검사. 공개 채널에서 물은 사람에게 Keeper 가 기억하는 다른 대화가 새는 일은 D5 의 규칙을 켜서 사람이 본다. 서버는 내용을 판단하지 않는다.
- 일의 종류를 나누는 규칙. 어떤 글에 답하고 어떤 글을 주인에게 물을지는 뜻을 읽는 일이라 모델이 한다.
- 배포나 병합 막기. 명령 실행은 케이블이 구별하지 못한다. 그 저장소의 보호 규칙과 계정 권한으로 막는다.

## 6. 순서

1. 판정과 증명, 잭, `channels`, 저장할 때의 검사. 관문은 아직 쓰지 않는다.
2. 관문이 판정을 쓴다. 글쓴이 기록(D4)을 같은 PR 에 넣는다. 나누면 규칙이 동료의 글을 가려 보지 못하는 기간이 생긴다.
3. `[[outside_text]]` 의 `answers_here`(D5).
4. Rack 에서 채널을 이름으로 고르고, 통과 기록을 본다.

운영에서 켜는 것은 3 이 들어간 뒤다.

## 7. 확인

- 고른 채널에서 다른 사람이 주인을 부르면 턴이 하나 열린다. 고르지 않은 채널, 봇의 글, 주인을 부르지 않은 글은 열지 않는다.
- 같은 글이 두 번 전달돼도 턴은 하나다.
- 깬 턴의 세션 기록에 글쓴이의 신원이 있다.
- 0 의 규칙을 켜면 승인하기 전에는 스레드에 글이 없다. 다른 채널의 예약 보고는 승인을 기다리지 않는다.

## 8. 열린 질문

1. D5 의 승인을 주인의 Slack DM 버튼으로 받을까. 지금 운영 Keeper 의 승인 버튼은 주인이 직접 부탁한 DM 에서만 보인다. 이 턴은 관찰로 깨므로 대시보드에서 승인한다. 권함: 3 을 써 보고 정한다.
2. 주인이 곧 직접 답할 글에도 바로 끼어들까. 권함: 먼저 바로 깨우고, 겹친 횟수를 세어 본 뒤 정한다.
