---
rfc: "a-keeper-app-links-its-owners-slack-account"
title: "로그인 앱이 없는 워크스페이스의 Slack 계정은 Keeper 앱이 받은 DM 과 대시보드 확인으로 연결한다"
status: Draft
created: 2026-12-17
updated: 2026-12-17
author: claude
supersedes: []
superseded_by: null
related: ["a-keeper-has-its-own-slack-app", "a-keeper-answers-its-slack-guests", "sign-in-after-rbac"]
---

# 로그인 앱이 없는 워크스페이스의 Slack 계정은 Keeper 앱이 받은 DM 과 대시보드 확인으로 연결한다

- 코드 기준: main `45c23eca394`. 이슈 #60427.
- **정한 것**: 계정을 무엇으로 확인하나(D1), 코드가 어느 쪽으로 가나(D2), 코드의 수명과 묶임(D3), 확인 화면(D4), 연결 기록(D5), 하지 않는 것(§4).
- **바뀌는 동작**: 연결되지 않은 Slack 계정이 Keeper 앱에 DM 을 보내면, 돌려보내는 안내에 그 계정만 쓸 수 있는 연결 주소가 붙는다. 그 주소를 로그인한 브라우저에서 열고 확인하면 계정이 연결된다.

## 0. 요약

워크스페이스 W1 에 Keeper 전용 앱을 설치했다. 서버 로그인 앱(Sign in with Slack)은 W0 의 앱이다.
주인이 W1 에서 Keeper 앱에 DM 을 보내면 masc 는 돌려보낸다. 그 W1 계정이 아무 masc 사람에게도 연결되지 않았기 때문이다.
안내대로 `/auth/slack/link` 에서 연결하면 Slack 은 W0 앱으로 로그인시킨다. 돌아오는 것은 W0 계정이다. W1 계정은 연결할 길이 없다.

Keeper 앱은 워크스페이스마다 둘 수 있는데, 계정을 확인하는 길은 서버 로그인 앱 하나뿐이라서 생긴 일이다.

이 RFC 는 확인하는 길을 하나 더 둔다. Keeper 앱이 Socket Mode 로 받은 DM 의 보낸 사람은 Slack 이 정한 값이다. masc 는 그 계정에 한 번 쓰는 코드를 주고, 그 사람이 로그인한 대시보드에서 코드를 확인하면 연결한다.

## 1. 지금 코드

| 무엇 | 어디 | 지금 하는 일 |
|---|---|---|
| 연결 쓰기 | `lib/auth/authz_slack_link.mli` `link` | `Oidc_slack.verified_identity` 만 받는다. 요청이 적은 team id·user id 로는 만들 수 없다 |
| 확인된 계정 | `lib/auth/oidc_slack.mli` `verified_identity` | 추상 타입. ID 토큰 검증을 통과해야만 생긴다 |
| 로그인 클라이언트 | `auth/config.json` 의 slack 항목, `Slack_link_routes.t.slack` | 서버에 하나. 그 앱의 워크스페이스 계정만 로그인된다 |
| 보낸 사람 판정 | `lib/slack_sender_access.mli` `decide` | `(sender_team_id, sender_user_id)` 로 연결·손님을 찾는다 |
| 돌려보내는 안내 | `lib/server/server_slack_sender_gate.ml` `not_linked_notice`, `link_page_url` | 턴 길에서만, 보낸 사람에게만 보이는 ephemeral 로 연결 화면 주소를 준다 |
| 보낸 사람의 워크스페이스 | `Slack_gateway_state.sender_team_id` | 이벤트의 `user_team`(없으면 `team`). Slack Connect 에서는 앱 워크스페이스와 다르다 |
| 연결 규칙 | `lib/auth/authz_slack_link_state.mli` | 활성 사람이 자기 자신에게만 연결한다. Slack 계정 하나에 살아 있는 연결은 하나다 |

## 2. 결정

### D1. Keeper 앱이 받은 이벤트를 두 번째 확인 근거로 쓴다

- masc 는 앱 토큰으로 `apps.connections.open` 을 불러 Socket Mode 연결을 연다. 그 연결로 오는 이벤트는 그 앱이 설치된 워크스페이스에서 Slack 이 보낸 것이다.
- 그래서 그 이벤트의 `(sender_team_id, user)` 는 요청이 적은 값이 아니다. 보낸 사람 판정(`Slack_sender_access.decide`)도 이미 이 값을 믿는다.
- 공유 앱과 Keeper 전용 앱 모두 같다. 어느 앱으로 왔든 연결은 `(sender_team_id, user)` 에 붙는다.
- `sender_team_id` 가 없으면 코드를 주지 않는다. 연결의 짝이 모자라기 때문이다.

### D2. 코드는 Slack 에서 대시보드로 간다

- 연결되지 않은 계정이 턴 길(DM, 멘션)로 말하면 지금처럼 돌려보낸다. 안내 속 연결 주소에 코드를 붙인다: `/auth/slack/link?code=<code>`.
- 그 사람은 주소를 연다. 로그인하지 않았으면 지금처럼 로그인 화면을 거쳐 돌아온다.
- 확인 화면(D4)에서 「연결」을 누르면 연결된다.

반대쪽(대시보드가 코드를 보여 주고 사람이 그 코드를 Slack 에 보내기)은 고르지 않는다.

| | Slack → 대시보드(고름) | 대시보드 → Slack |
|---|---|---|
| 코드가 지나는 곳 | 보낸 사람에게만 보이는 ephemeral | 사람이 손으로 쓰는 Slack 메시지. 채널에 잘못 붙이면 남이 먼저 보낼 수 있다 |
| 확정하는 곳 | 로그인한 브라우저(세션, CSRF) | Slack 메시지. 확정 화면이 따로 필요하다 |
| 새로 만드는 길 | 화면 하나와 POST 하나 | 메시지마다 코드인지 보는 판정이 게이트 앞에 들어간다 |

RFC 8628(기기 인증)과 같은 모양이다. 믿기 어려운 쪽(Slack 계정)이 코드를 받고, 믿는 쪽(로그인한 브라우저)이 확정한다.

### D3. 코드의 수명과 묶임

- 코드는 처음 주는 순간 `(앱, sender_team_id, user)` 에 묶인다. 바꿀 수 없다.
- 10분 동안 쓸 수 있다. 한 번 쓰면 사라진다.
- Slack 계정 하나에 살아 있는 코드는 하나다. 다시 DM 을 보내 새 코드를 받으면 앞의 코드는 못 쓴다.
- 코드는 서버 메모리에만 둔다. 서버가 다시 켜지면 모두 사라지고, 그 사람은 DM 을 한 번 더 보낸다. 디스크에 두지 않으니 새 상태 파일이 없다.
- 코드는 추측할 수 없는 길이로 뽑는다(`Random_id.hex`, 32바이트). 주소에 들어가는 값이고 사람이 칠 일이 없다.
- 이미 연결된 계정, 손님으로 판정된 계정에는 코드를 주지 않는다. 손님 판정이 앞서므로 손님은 안내 자체를 받지 않는다.
- 주소를 여는 것(GET)은 코드를 쓰지 않는다. 코드는 D4 의 POST 로만 쓰인다. Slack 링크 미리보기나 다른 봇이 주소를 먼저 열어도 코드는 그대로다.
- 로그인을 거쳐 돌아오는 주소(`return_to`)에도 코드가 남아야 한다. 서버 요청 로그와 실패 로그에는 코드를 적지 않는다.

### D4. 확인 화면은 연결될 Slack 계정을 보여 준다

남이 받은 주소를 열어 「연결」을 누르면, 그 남의 Slack 계정이 누른 사람으로 행세한다. 코드는 「이 코드를 받은 Slack 계정」만 증명하고, 「주소를 연 사람이 그 계정의 주인」은 증명하지 않는다. 확인 화면이 그 틈을 사람에게 보인다.

- 화면은 코드를 준 앱의 Keeper 이름, 워크스페이스 id, Slack 사용자 id 를 보여 준다.
- 표시 이름은 보여 주지 않는다. masc 는 돌려보낸 사람을 `users.info` 로 조회하지 않는다(게이트 시험 `nothing_kept_of`). 이 규칙을 깨면서까지 받을 값이 아니다.
- 워크스페이스 이름도 보여 주지 않는다. `team.info` 에는 `team:read` 가 있어야 하는데, 최소 권한 앱에는 그 권한이 없다.
- 문장: 「이 Slack 계정이 Slack 앱에서 당신으로 Keeper 에게 말하게 됩니다. 본인 계정이 아니면 연결하지 마세요.」
- 화면은 `POST /auth/slack/link/code` 로 코드가 가리키는 계정을 읽는다. 코드는 쓰지 않는다.
- 「연결」은 `POST /auth/slack/link/redeem` 이다. 세션과 CSRF 토큰이 있어야 한다(`Login_routes.acting`). 몸에는 코드만 있다.
- 코드가 없거나 지났거나 이미 쓰였으면 화면은 「이 연결 주소는 쓸 수 없어요. Slack 에서 Keeper 앱에 다시 말을 걸어 새 주소를 받아 주세요.」를 보인다.

### D5. 연결 기록은 지금과 같다

- `Authz_slack_link.link` 가 받는 값을 추상 타입 `Slack_account.t` 로 바꾼다. 만드는 길은 둘이다.
  - `Slack_account.of_id_token : Oidc_slack.verified_identity -> t` (지금 길)
  - `Slack_account.Link_codes.redeem` 이 돌려주는 값.
- 코드 보관소는 `Slack_account` 안에 둔다. 타입을 만드는 함수를 모듈 밖에 열지 않으려면 두 길이 같은 모듈에 있어야 한다.
- 기록 몸(`team_id`, `slack_user_id`)과 상태 규칙(`Authz_slack_link_state`)은 바꾸지 않는다. 어느 길로 확인했는지는 기록에 남기지 않는다. 연결이 무엇인지는 같고, 그 칸이 없어도 진실이 상하지 않는다.
- 이미 연결된 계정이면 지금처럼 `Already_linked` 다.
- `Authz_slack_link.owner` 의 이름과 타입은 바꾸지 않는다. 보낸 사람 판정과 다른 RFC 가 이 함수를 읽는다.

## 3. 시험

| 시험 | 기대 |
|---|---|
| 코드를 주고 같은 세션으로 확정 | 연결이 생기고, 같은 앱 DM 이 다음부터 턴이 된다 |
| 같은 코드 두 번 | 두 번째는 쓸 수 없음 |
| 10분 지난 코드 | 쓸 수 없음 |
| 새 코드를 받은 뒤 앞 코드 | 쓸 수 없음 |
| `sender_team_id` 가 없는 이벤트 | 안내에 코드가 없음 |
| 손님으로 판정된 계정 | 코드를 주지 않음 |
| CSRF 없는 redeem, 세션 없는 redeem | 403·401, 코드는 그대로 |
| 이미 연결된 계정의 코드 | 409, 코드는 쓰인 것으로 끝남 |
| 확인 화면을 GET 으로 두 번 열기 | 코드는 그대로이고 POST 로 한 번 쓸 수 있음 |
| 로그인을 거쳐 돌아온 확인 화면 | 코드가 남아 있음 |
| 서버 로그 | 코드 문자열이 없음 |
| ID 토큰 길 | 지금 시험이 그대로 통과 |

## 4. 하지 않는 것

- 워크스페이스마다 로그인 클라이언트를 두는 일. Keeper 앱마다 client id·secret 을 더 관리해야 하고, 앱 승인을 받는 워크스페이스는 로그인 권한을 다시 승인받아야 할 수 있다. D1 으로 같은 일이 되니 지금은 하지 않는다.
- 채널 글로 코드를 주는 일. 턴 길의 ephemeral 만 쓴다.
- 코드를 디스크나 로그에 남기는 일. 로그에는 앱, 워크스페이스, user id 만 남긴다.
- 다른 사람 대신 연결하는 일. Admin 도 남의 Slack 계정을 이 길로 연결하지 않는다.
- 연결을 끊는 길. 지금 연결 화면의 「연결 끊기」를 그대로 쓴다.

## 5. 순서

각 PR 은 시험과 함께 들어간다.

1. `Slack_account.t` 와 `Slack_account.Link_codes`(주기, 보기, 쓰기, 수명, 하나만 살아 있기). `Authz_slack_link.link` 가 새 타입을 받는다. 동작은 아직 같다.
2. 돌려보내는 안내가 코드를 붙인 주소를 준다.
3. 연결 화면의 확인 단계와 `POST /auth/slack/link/redeem`.
4. `docs/guides/slack-keeper-app.ko.md` 에 「로그인 앱이 없는 워크스페이스에서 연결하기」.

1이 들어가도 사용자에게 보이는 것은 없다. 2·3·4는 한 묶음으로 올린다. 코드를 주는데 확정할 곳이 없는 상태가 main 에 혼자 남지 않게 하기 위해서다.
