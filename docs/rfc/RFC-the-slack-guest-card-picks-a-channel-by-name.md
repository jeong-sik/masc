---
rfc: "the-slack-guest-card-picks-a-channel-by-name"
title: "Slack 손님 카드는 Keeper 앱이 들어간 채널을 이름으로 고르게 한다"
status: Draft
created: 2026-12-18
updated: 2026-12-18
author: claude
supersedes: []
superseded_by: null
related: ["a-keeper-answers-its-slack-guests", "the-whole-connector-name-list-is-the-operators-and-a-shared-app-keeper-names-only-its-own-channels", "a-slack-app-shows-the-scopes-it-lacks-and-learns-its-channel-names"]
---

# Slack 손님 카드는 Keeper 앱이 들어간 채널을 이름으로 고르게 한다

- 코드 기준: main `970380fcdd5`.
- **바뀌는 동작**: 「Slack 손님」 카드에서 채널을 이름으로 골라 허락한다. ID 로 허락하는 칸에는 Keeper 앱의 워크스페이스 ID 가 미리 들어간다. 허락한 채널은 ID 옆에 이름이 보인다.

## 0. 요약

지금 카드에서 채널을 허락하려면 워크스페이스 ID(`T…`)와 채널 ID(`C…`)를 넣어야 한다.
주인은 Slack 에서 채널 정보를 열어 ID 를 복사해 온다. 허락한 목록도 ID 로만 보인다.

masc 는 Keeper 앱의 봇이 들어간 채널 이름을 이미 안다.
앱이 열릴 때 `users.conversations` 로 읽고, 메시지가 온 채널도 기억한다(`Keeper_slack_channel_names`).
이 RFC 는 그 이름을 카드에 보낸다. 새로 저장하는 것은 없다.

## 1. 지금 코드

- `GET /api/v1/auth/keepers/slack-guests?keeper=` 는 `{"grants": [...]}` 만 준다(`lib/auth/slack_guest_routes.ml`).
- `Keeper_slack_channel_names` 에는 읽는 쪽(`Own_app`, `Shared_app_keeper`)마다 이름을 하나씩 찾는 `recall` 만 있다.
- 서버 전체 이름 저장소(`Keeper_connector_names`)는 운영자만 읽는다(RFC the-whole-connector-name-list-is-the-operators-and-a-shared-app-keeper-names-only-its-own-channels D1).
- 카드는 Keeper 를 바꿀 수 있는 사람에게만 보인다. 개인 Keeper 는 주인, 운영 Keeper 는 Admin 이다.

## 2. 결정

### D1. 목록 답에 `reach` 를 더한다

- 답은 `{"grants": [...], "reach": ...}` 이다. `reach` 는 셋 중 하나다.
  - `{"state": "reached", "team_id", "channels": [{"channel_id", "name"}]}`
  - `{"state": "not_reached"}`: 지금 이 Keeper 에 닿는 앱이 없다. 전용 앱이 아직 열리는 중이거나 닫혔다. 공용 앱으로 닿는 Keeper 인데 채널 묶음도 DM 묶음도 없다. 또는 공용 앱이 워크스페이스를 아직 모른다.
  - `{"state": "unreadable"}`: 묶음 저장소를 못 읽었다. 또는 Slack 이 준 ID 가 해석되지 않았다. 까닭에는 서버 경로가 들어 있다(이슈 #50018). 그래서 서버 기록에만 남기고 답에는 싣지 않는다.
- 권한 확인(`may_change`)을 통과한 뒤에만 읽는다. 403 이면 묻지 않는다.
- `reach` 는 기록이 아니다. 목록을 읽을 때 서버 프로세스가 보는 값이다. 허락은 지금처럼 ID 로 남는다. 허락할 때 서버가 ID 를 다시 해석한다.
- `lib/auth` 는 Slack 앱 상태를 모른다. 서버가 `Slack_guest_routes.t` 의 `reach` 로 넘긴다(`Server_slack_guest_reach.of_keeper`).
- 대시보드는 `reach` 가 없는 답을 거절한다. hard cut 이다. 서버와 대시보드는 같이 배포된다.

### D2. 이름은 Keeper 의 읽는 쪽으로 읽는다

- 전용 앱 Keeper 는 그 앱의 워크스페이스와 그 앱 봇이 들어간 모든 채널을 받는다(`Own_app`).
- 공용 앱 Keeper 는 공용 앱의 워크스페이스를 받는다. 채널은 그 Keeper 에 묶인 것, 그리고 묶음 줄이 없고 공용 앱이 그 Keeper 에게 메시지를 보낸 것만 받는다(`Shared_app_keeper`). `recall` 과 같은 규칙이다.
- 「메시지를 보낸 채널」 기억은 묶음 줄이 없는 채널에만 쓴다. 묶음 줄이 있으면 줄이 정한다. 예전 규칙은 둘 중 하나만 맞아도 이름을 줬다. 그래서 묶음이 다른 Keeper 로 옮겨 가도, 공용 앱이 다시 열릴 때까지 옛 Keeper 목록에 남았다. 사람이 이 목록에서 골라 허락하므로 `recall` 과 함께 고친다. 공용 앱 이름 RFC 의 D3 에도 적었다.
- 공용 앱의 워크스페이스는 공용 앱 자리(`Slack_apps.find Shared`)에서 읽는다. Keeper 의 경로를 다시 따지지 않는다. 그사이 전용 앱 파일이 생기면 전용 앱의 워크스페이스와 공용 앱의 채널이 섞이기 때문이다.
- `Keeper_slack_channel_names.channels ~reader` 를 더한다. 이름순, 같으면 ID 순이다. 묶음 줄은 목록 하나에 한 번 읽는다. 묶음 저장소를 못 읽으면 `recall` 처럼 「묶이지 않음」으로 보지 않고 오류로 돌려준다. 사람이 이 목록에서 고르기 때문이다.
- 서버 전체 이름 저장소는 읽지 않는다. 그 저장소는 운영자의 것이다.

### D3. 카드

- 손님 코드 다음에 채널 고르기를 둔다.
- 이미 허락한 채널은 고를 수 없다. 취소 보류인 허락도 살아 있으니 같다. 서버가 409 로 답하기 때문이다.
- ID 로 허락하는 칸의 워크스페이스 ID 는 `reach` 의 워크스페이스로 채운다. 주인이 바꾸면 그 값을 쓴다. Slack Connect 로 들어온 사람은 워크스페이스 ID 가 다르기 때문이다.
- 허락한 채널이 `reach` 의 워크스페이스·채널에 있으면 ID 옆에 `#이름` 을 보인다.
- `not_reached` 는 안내 한 줄, `unreadable` 은 오류 줄을 보인다. 두 경우 모두 ID 칸은 그대로 쓴다.

## 3. 하지 않는 것

- **사람 이름과 사람 고르기**: 허락한 사람은 지금처럼 ID 로 보인다.
  - 사람 이름은 서버 전체 이름 저장소에 있고, 그 저장소는 운영자의 것이다.
  - Keeper 앱의 `users.info` 로 찾으려면, 게이트웨이 안에서만 만드는 사용자 디렉터리를 Keeper 별로 꺼내야 한다. 따로 정한다.
  - 사람은 손님 코드로 받으면 ID 를 몰라도 된다.
- **앱이 열린 뒤 초대된 채널**: 그 채널에서 앱이 메시지를 받기 전까지 목록에 없다. `member_joined_channel` 을 받지 않기 때문이다. ID 칸으로 허락한다.

## 4. 확인

| 층 | 확인 |
|---|---|
| 서버 | `test_slack_guest_routes`: `reach` 세 모양(`unreadable` 에는 까닭이 없다), 403 이면 묻지 않음, Slack 앱이 없는 Keeper 는 실제 연결로 `not_reached`. `test_channel_gate_slack_state`: 전용 앱(열리는 중이면 `not_reached`, 열린 뒤 이름순 채널), 묶음 없는 공용 앱 Keeper 는 워크스페이스를 알아도 `not_reached`, 공용 앱(묶인 채널만, 다른 Keeper 의 채널은 빠짐), 해석되지 않는 ID 는 `unreadable`, 운영자 이름 저장소의 이름은 나오지 않음. `test_keeper_slack_channel_names`: `channels` 가 `recall` 과 같은 답(묶음, 받은 채널, 묶음 이동), 메시지로 알게 된 채널도 다른 Keeper 에 묶이면 이름을 잃고 묶음을 풀면 다시 얻음. |
| 대시보드 | `slack-guests-card.test.ts`: 이름으로 골라 허락(본문 순서), 이미 허락한 채널은 빠짐, 워크스페이스 채움, 목록을 다시 읽는 동안에도 워크스페이스와 고르기가 남음, `not_reached`·`unreadable` 안내, 디코더 거절. |
