---
rfc: "a-keeper-app-links-its-owners-slack-account"
title: "로그인 앱이 없는 워크스페이스의 Slack 계정은 대시보드가 준 코드를 Keeper 앱 DM 으로 보내 연결한다"
status: Superseded
created: 2026-12-17
updated: 2026-12-22
author: claude
supersedes: []
superseded_by: "connector-requests-and-human-approval"
related: ["a-keeper-has-its-own-slack-app", "connector-requests-and-human-approval", "sign-in-after-rbac"]
---

# 로그인 앱이 없는 워크스페이스의 Slack 계정은 대시보드가 준 코드를 Keeper 앱 DM 으로 보내 연결한다

> 2026-12-22. 이 문서는 기존 Slack 계정 연결 절차의 기록이다. Keeper 앱 주인 등록은 [채널 요청과 사람 승인](RFC-connector-requests-and-human-approval.md) §2의 첫 OAuth 연결로 정한다. DM 코드로 주인을 정하지 않는다. 초대 코드는 주인이 발급한 대화 초대에만 쓴다.

- 코드 기준: main `45c23eca394`. 이슈 #60427.
- **정한 것**: 계정을 무엇으로 확인하나(D1), 코드가 어느 쪽으로 가나(D2), 코드의 수명과 묶임(D3), 속는 경우(D4), 연결 기록(D5), 하지 않는 것(§4).
- **바뀌는 동작**: 로그인한 사람이 대시보드 계정 → Slack 에서 한 번 쓰는 코드를 받는다. 그 코드를 Keeper 앱에 DM 으로 보내면, 그 DM 을 보낸 Slack 계정이 코드를 만든 사람에게 연결된다.
- **운영자 결정(2026-12-17, ask `askf620812d4ed5cfd7` c1)**: 처음 안(Slack 이 코드를 받고 웹에서 확정)은 연결 주소를 받은 사람이 누른 사람의 권한을 얻는다. 방향을 뒤집는다.

## 0. 요약

워크스페이스 W1 에 Keeper 전용 앱을 설치했다. 서버 로그인 앱(Sign in with Slack)은 W0 의 앱이다.
주인이 W1 에서 Keeper 앱에 DM 을 보내면 masc 는 돌려보낸다. 그 W1 계정이 아무 masc 사람에게도 연결되지 않았기 때문이다.
안내대로 `/auth/slack/link` 에서 연결하면 Slack 은 W0 앱으로 로그인시킨다. 돌아오는 것은 W0 계정이다. W1 계정은 연결할 길이 없다.

Keeper 앱은 워크스페이스마다 둘 수 있는데, 계정을 확인하는 길은 서버 로그인 앱 하나뿐이라서 생긴 일이다.

이 RFC 는 확인하는 길을 하나 더 둔다. masc 사람은 로그인한 브라우저에서 코드를 받는다. Keeper 앱이 Socket Mode 로 받은 DM 의 보낸 사람은 Slack 이 정한 값이다. 그 DM 이 코드면, 보낸 Slack 계정을 코드를 만든 사람에게 연결한다.

## 1. 지금 코드

| 무엇 | 어디 | 지금 하는 일 |
|---|---|---|
| 연결 쓰기 | `lib/auth/authz_slack_link.mli` `link` | `Oidc_slack.verified_identity` 만 받는다. 요청이 적은 team id·user id 로는 만들 수 없다 |
| 확인된 계정 | `lib/auth/oidc_slack.mli` `verified_identity` | 추상 타입. ID 토큰 검증을 통과해야만 생긴다 |
| 로그인 클라이언트 | `auth/config.json` 의 slack 항목, `Slack_link_routes.t.slack` | 서버에 하나. 그 앱의 워크스페이스 계정만 로그인된다 |
| 보낸 사람 판정 | `lib/slack_sender_access.mli` `decide` | `(sender_team_id, sender_user_id)` 로 연결·손님을 찾는다 |
| 돌려보내는 안내 | `lib/server/server_slack_sender_gate.ml` `not_linked_notice`, `link_page_url` | 턴 길에서만, 보낸 사람에게만 보이는 ephemeral 로 연결 화면 주소를 준다 |
| 보낸 사람의 워크스페이스 | `Slack_writer_team.of_message` | 이벤트의 `user_team`(없으면 `team`). Slack Connect 에서는 앱 워크스페이스와 다르다 |
| 연결 규칙 | `lib/auth/authz_slack_link_state.mli` | 활성 사람이 자기 자신에게만 연결한다. Slack 계정 하나에 살아 있는 연결은 하나다 |

## 2. 결정

### D1. Keeper 앱이 받은 DM 의 보낸 사람을 두 번째 확인 근거로 쓴다

- masc 는 앱 토큰으로 `apps.connections.open` 을 불러 Socket Mode 연결을 연다. 그 연결로 오는 이벤트는 그 앱이 설치된 워크스페이스에서 Slack 이 보낸 것이다.
- 그래서 그 이벤트의 `(sender_team_id, user)` 는 요청이 적은 값이 아니다. 보낸 사람 판정(`Slack_sender_access.decide`)도 이미 이 값을 믿는다.
- 어느 Keeper 앱으로 왔든 연결은 `(sender_team_id, user)` 에 붙는다.
- 코드는 DM(`Slack_sender_access.Direct_message`: 앱과의 DM, 앱의 Messages 탭)으로 온 것만 읽는다. 채널 글은 코드로 읽지 않는다. 채널에 붙인 코드는 이미 남에게 보였기 때문이다.
- `sender_team_id` 가 없는 DM 은 코드로 읽지 않는다. 연결의 짝이 모자라기 때문이다.

### D2. 코드는 대시보드에서 Slack 으로 간다

1. 로그인한 사람이 대시보드 계정 → Slack(`#/account/slack`) 이나 `/auth/slack/link` 에서 「연결 코드 받기」를 누른다.
2. `POST /auth/slack/link/code` 가 세션과 CSRF 토큰을 확인하고, 그 세션의 사람에게 코드를 준다. 몸은 없다.
3. 화면은 코드와 남은 시간, 「이 코드를 남에게 주지 마세요」를 보여 준다.
4. 사람은 연결할 Slack 계정으로 Keeper 앱에 DM 을 보낸다. 내용은 코드 하나다(앞뒤 공백은 뗀다).
5. 게이트웨이는 그 DM 의 보낸 사람이 살아 있는 연결이 없는 계정이면, 글이 살아 있는 코드와 같은지 본다. 같으면 코드를 쓰고, 그 계정을 코드의 사람에게 연결한다.
6. 보낸 사람에게만 보이는 답을 단다: 「연결했어요. 이 Slack 계정은 이제 masc 사용자 `<id>` 로 Keeper 에게 말해요. 직접 만든 코드가 아니면 바로 운영자에게 알려 주세요.」

| | 대시보드 → Slack(고름) | Slack → 대시보드(처음 안) |
|---|---|---|
| 연결되는 사람을 정하는 곳 | 코드를 만든 로그인 세션 | 주소를 열고 누른 로그인 세션 |
| 연결되는 Slack 계정을 정하는 곳 | 코드를 DM 으로 보낸 계정 | 코드를 받은 계정 |
| 남의 것을 쓰게 속이면 | 속은 사람의 Slack 이 속인 사람의 masc 계정으로 말한다(D4) | 속인 사람의 Slack 이 속은 사람의 masc 계정으로 말한다. 속인 사람이 권한을 얻는다 |
| 새로 만드는 길 | 라우트 하나, DM 한 갈래 | 화면 하나, 라우트 둘 |

RFC 8628(기기 인증)과 같은 모양이고, 같은 계열의 속임(코드를 넘기게 하기)이 남는다. D4 가 그 경우를 정한다.

### D3. 코드의 수명과 묶임

- 코드는 만드는 순간 그 세션의 사람에게 묶인다. 바꿀 수 없다.
- 10분 동안 쓸 수 있다. 한 번 쓰면 사라진다.
- 사람 하나에 살아 있는 코드는 하나다. 다시 받으면 앞의 코드는 못 쓴다.
- 코드는 Keeper 앱에 묶이지 않는다. 이 서버의 어느 Keeper 앱 DM 으로 보내도 된다. 연결은 앱이 아니라 `(team, user)` 에 붙기 때문이다.
- 코드는 서버 메모리에만 둔다. 서버가 다시 켜지면 모두 사라지고, 사람은 코드를 다시 받는다. 새 상태 파일이 없다.
- 코드는 추측할 수 없는 길이로 뽑는다(`Random_id.hex`, 16바이트, 32자). 맞힌 코드는 그 사람으로 행세하는 열쇠이기 때문이다. 사람은 붙여 넣기만 한다.
- 코드는 로그에 적지 않는다. 로그에는 사람 id, 워크스페이스, Slack user id, 결과만 남긴다.

### D4. 속는 경우

- **코드가 새면**: 코드를 채널에 붙이거나 남에게 주면, 그 코드를 먼저 DM 으로 보낸 계정이 그 사람으로 행세한다. 막는 것은 DM 만 읽기(D1), 10분, 한 번, 화면의 경고다. 연결된 계정은 대시보드 목록에 바로 보이고, 그 자리에서 끊는다.
- **남이 만든 코드를 보내게 속이면**: B 가 만든 코드를 A 가 자기 Slack 계정으로 보내면, A 의 Slack 계정이 B 의 masc 계정으로 Keeper 에게 말한다. B 는 A 의 masc 권한을 얻지 않는다. 대신 A 가 Keeper 에게 하는 말은 B 의 이름으로 남는다. 6번 답장이 이 경우를 A 에게 알린다. A 에게는 masc 화면이 없으므로 끊기는 운영자가 한다.
- **처음 안의 경우는 생기지 않는다**: 연결되는 사람은 코드를 만든 세션에서만 나오므로, 주소나 코드를 받은 사람이 누른 사람의 권한을 얻는 길이 없다.

### D5. 연결 기록은 지금과 같다

- `Authz_slack_link.link` 가 받는 값을 추상 타입 `Slack_account.t` 로 바꾼다. 만드는 길은 둘이다.
  - `Slack_account.of_id_token : Oidc_slack.verified_identity -> t` (지금 길)
  - `Slack_account.Link_codes.redeem`: 코드와 DM 의 보낸 사람을 받아 `(사람, 계정)` 을 돌려준다. 게이트웨이만 부른다. HTTP 라우트에는 이 함수로 가는 길이 없다.
- 코드 보관소는 `Slack_account` 안에 둔다. 타입을 만드는 함수를 모듈 밖에 열지 않으려면 두 길이 같은 모듈에 있어야 한다.
- 기록 몸(`team_id`, `slack_user_id`)과 상태 규칙(`Authz_slack_link_state`)은 바꾸지 않는다. 어느 길로 확인했는지는 기록에 남기지 않는다. 이 길로 만든 연결만 골라 끊는 일은 하지 않는다(§4).
- 연결을 쓰지 못하면(이미 연결된 계정이 아닌데 커밋이 실패하면) 코드는 이미 쓰인 것이다. 답장은 「연결하지 못했어요. 대시보드에서 새 코드를 받아 다시 보내 주세요.」다.
- `Authz_slack_link.owner` 의 이름과 타입은 바꾸지 않는다.

### D6. 코드를 읽는 DM 과 안내

- 코드인지 보는 것은 살아 있는 연결이 없는 보낸 사람의 DM 뿐이다: `Not_linked`, `Guest_refused { linked = false }`, `Guest { linked = false }`.
- 손님으로 허락받은 계정도 코드를 보내면 연결된다. 손님 판정보다 코드 확인이 먼저다.
- 글이 살아 있는 코드가 아니면 지금처럼 판정한다. 손님은 손님 답을 받고, 그 밖은 돌려보낸다.
- 연결된 계정의 DM 은 코드로 읽지 않는다. 지금처럼 턴이 된다.
- 돌려보내는 안내는 「대시보드 계정 → Slack 에서 연결 코드를 받아 이 앱에 DM 으로 보내 주세요」로 바꾼다. 공개 주소(`transport.http_base_url`)가 있으면 화면 주소를 붙인다.

## 3. 시험

| 시험 | 기대 |
|---|---|
| 세션으로 코드를 받고, 연결 안 된 계정이 DM 으로 보낸다 | 그 계정이 그 사람에게 연결되고, 답장이 사람 id 를 말한다. 다음 DM 은 턴이 된다 |
| 같은 코드를 두 번 | 두 번째는 코드로 읽지 않고 지금처럼 판정한다 |
| 10분 지난 코드 | 위와 같다 |
| 새 코드를 받은 뒤 앞 코드 | 위와 같다 |
| 채널 멘션에 코드 | 코드로 읽지 않는다. 코드는 그대로 살아 있다 |
| `sender_team_id` 가 없는 DM | 코드로 읽지 않는다 |
| 손님 계정이 코드를 DM 으로 | 연결된다 |
| 이미 연결된 계정의 DM 에 코드 | 턴이 된다. 코드는 그대로 살아 있다 |
| 세션 없는·CSRF 없는 `POST /auth/slack/link/code` | 401·403, 코드는 생기지 않는다 |
| 연결 커밋 실패 | 코드는 쓰였고, 답장이 다시 받으라고 말한다 |
| 로그 | 코드 문자열이 없다 |
| ID 토큰 길 | 지금 시험이 그대로 통과 |

## 4. 하지 않는 것

- 워크스페이스마다 로그인 클라이언트를 두는 일. Keeper 앱마다 client id·secret 을 더 관리해야 하고, 앱 승인을 받는 워크스페이스는 로그인 권한을 다시 승인받아야 할 수 있다.
- 채널 글로 코드를 받는 일.
- 코드를 디스크나 로그에 남기는 일.
- 다른 사람 대신 코드를 만드는 일. Admin 도 남의 코드를 만들지 않는다.
- 이 길로 만든 연결을 기록에 따로 표시하는 일. 연결이 무엇인지는 같고, 그 칸이 없어도 진실이 상하지 않는다.
- 연결을 끊는 새 길. 지금 연결 화면의 「연결 끊기」를 그대로 쓴다.

## 5. 순서

각 PR 은 시험과 함께 들어간다.

1. `Slack_account.t` 와 `Slack_account.Link_codes`(사람에게 주기, DM 보낸 사람으로 쓰기, 수명, 사람당 하나). `Authz_slack_link.link` 가 새 타입을 받는다. 동작은 아직 같다.
2. `POST /auth/slack/link/code`, 대시보드 Slack 탭과 `/auth/slack/link` 의 「연결 코드 받기」.
3. 게이트웨이가 DM 의 코드를 읽어 연결하고 답한다. 돌려보내는 안내 문구를 바꾼다.
4. `docs/guides/slack-keeper-app.ko.md` 에 「로그인 앱이 없는 워크스페이스에서 잇기」.

1이 들어가도 사용자에게 보이는 것은 없다. 2·3·4는 한 묶음으로 올린다. 코드를 주는데 쓸 곳이 없는 상태가 main 에 혼자 남지 않게 하기 위해서다.
