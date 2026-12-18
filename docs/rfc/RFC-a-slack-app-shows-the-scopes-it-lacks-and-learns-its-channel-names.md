---
rfc: "a-slack-app-shows-the-scopes-it-lacks-and-learns-its-channel-names"
title: "Slack 앱은 Slack 이 준 권한을 화면에 보이고, 열릴 때 들어가 있는 채널의 이름을 한 번에 기억한다"
status: Draft
created: 2026-12-18
updated: 2026-12-18
author: claude
supersedes: []
superseded_by: null
related: ["a-keeper-has-its-own-slack-app"]
---

# Slack 앱은 Slack 이 준 권한을 화면에 보이고, 열릴 때 들어가 있는 채널의 이름을 한 번에 기억한다

- 코드 기준: main `8d8b66f0d4e`.
- **정한 것**: 권한을 어디서 읽나(D1), 모자란 권한을 누가 계산하나(D2), 채널 이름을 언제 한꺼번에 읽나(D3), 채널 멘션을 이름으로 쓰나(D4), 배운 이름을 어느 앱이 읽나(D5), 하지 않는 것(§4).
- **바뀌는 동작**: 대시보드의 Slack 앱 카드가 「이 앱에 없는 권한」을 보여 준다. Keeper 는 앱이 들어가 있는 채널을 첫 메시지 전부터 이름으로 안다. 메시지 안의 채널 멘션도 이름으로 읽는다. 단, 봇이 들어가 있지 않은 채널의 멘션은 지금처럼 ID 로 남는다.

## 0. 요약

Keeper 전용 Slack 앱 하나가 비공개 채널에서 멘션을 받았다. Keeper 는 그 채널을 이름 대신 `C0…` ID 로 불렀다.

masc 는 채널 이름을 이미 기억한다. 메시지가 들어오면 `resolve_channel_name` 이 이름 저장소를 먼저 보고, 없으면 봇 토큰으로 `conversations.info` 를 부른다. 이번에는 Slack 이 `missing_scope`, `needed=groups:read` 로 거절했다. 그 앱의 봇 토큰에 비공개 채널을 읽는 권한(`groups:read`)이 없었다. 대시보드가 복사해 주는 매니페스트에는 그 권한이 있다.

거절의 이유는 어디에도 남지 않았다. 이름은 `None` 이 되고, 메시지는 ID 를 단 채 Keeper 에게 갔다. 운영자는 무엇을 고쳐야 하는지 볼 곳이 없었다.

이 RFC 는 두 가지를 한다.

1. 앱이 열릴 때 Slack 이 알려 준 권한 목록을 상태에 적는다. 대시보드는 그것을 매니페스트와 견줘 모자란 권한을 보여 준다.
2. 앱이 열릴 때 그 앱이 들어가 있는 채널의 ID 와 이름을 한 번에 읽어 그 앱의 메모리에 둔다. 그 앱으로 읽는 메시지 안의 `<#C…>` 멘션은 그 이름을 쓴다.

권한을 더하는 일은 Slack 앱 설정에서 운영자가 한다. masc 가 대신할 수 없다. 1 은 그 일을 할 사람에게 무엇이 빠졌는지 알려 주는 길이다.

## 1. 지금 코드

| 무엇 | 어디 | 지금 하는 일 |
|---|---|---|
| 들어온 메시지의 채널 이름 | `lib/server/server_slack_in_process_gateway.ml` `resolve_channel_name` | 저장소 → `conversations.info`. 실패하면 이유를 버리고 `None` |
| 이름 저장소 | `lib/keeper/keeper_connector_names.ml` | `<masc>/connector_names/slack-channels.jsonl`. 새 이름·바뀐 이름만 덧붙인다 |
| Keeper 가 먼저 쓰는 글의 채널 이름 | `lib/keeper/keeper_tool_in_process_runtime.ml` `slack_post_chat_route` | 저장소만 본다. 메시지를 받은 적 없는 채널은 이름이 없다 |
| 봇 확인 | `lib/gate/slack_rest_client.ml` `auth_test` | `post_sync` 로 부르고 응답 몸만 읽는다. 헤더는 버린다 |
| Keeper 앱 시작 | `server_slack_in_process_gateway.ml` `run_keeper_gateway_on_switch` | `auth.test` + `bots.info` 로 봇을 확인한 뒤 소켓을 연다 |
| 공유 앱 시작 | 같은 파일, `resolve_shared_identity` | `auth.test` 로 봇 사용자와 워크스페이스를 적는다. 열 때 `State.clear_workspace_id` 로 지난 값을 지운다 |
| 앱 상태 | `lib/gate/slack_apps.ml` entry, `Channel_gate_connector.slack_app_row` | 연결 단계, 봇 이름, 워크스페이스, 오류. 권한은 없다 |
| 매니페스트 | `dashboard/src/workspaces/runtime/slack-agent-manifest.ts` | 운영자가 복사해 붙이는 봇 권한 17개, 이벤트 10개 |
| 채널 멘션 | `lib/gate/slack_wire_text.ml` `render` | Slack 이 라벨을 적었으면 `#이름`, 아니면 `<#C…>` 그대로. 부르는 곳은 셋이다: 게이트웨이 `render_text`, `lib/gate/slack_user_directory.ml` `render_text`, `lib/keeper/keeper_slack_thread_read.ml` |

Slack 의 답을 직접 확인했다(2026-12-18, `groups:read` 가 없는 Keeper 앱 봇 토큰, 읽기만).

- `auth.test` 응답에 `x-oauth-scopes` 헤더가 온다. 값은 쉼표로 나눈 권한 이름이다.
- `conversations.info` 는 공개 채널이면 이름을 준다. 비공개 채널이면 `missing_scope`, `needed=groups:read` 다.
- `users.conversations` 는 `types=public_channel` 이면 목록을 준다. `types=private_channel` 이나 `public_channel,private_channel` 이면 통째로 `missing_scope` 다. 두 종류를 한 번에 물으면 공개 채널 목록까지 잃는다.

## 2. 결정

### D1. 권한은 앱이 열릴 때 `auth.test` 응답 헤더에서 읽어 앱 상태에 적는다

- `Slack_rest_client.auth_test` 는 `Masc_http_client.post_response_sync` 로 부른다. `x-oauth-scopes` 헤더(대소문자 무시)를 쉼표로 나누고 앞뒤 공백을 뗀다.
- 결과는 `granted_scopes : string list option` 이다. 헤더가 없으면 `None`(모름)이다. 헤더가 비어 있으면 `Some []` 이다. 둘을 섞지 않는다.
- 공유 앱과 Keeper 앱 모두 `auth.test` 가 성공한 바로 그 자리에서 `Slack_apps.set_granted_scopes app scopes` 를 부른다. Keeper 앱은 `bots.info` 보다 먼저 적는다. `bots.info` 는 `users:read` 가 없으면 실패하고 앱이 닫힌다. 그때도 무슨 권한이 있는지는 보여야 한다. 값이 바뀌면 알린다(`set_workspace_id` 와 같은 규칙).
- 앱을 열 때 지난 목록이 남지 않는다. 공유 앱은 `start_supervised_shared_gateway` 가 `State.clear_workspace_id` 옆에서 지운다. Keeper 앱은 열리기 전에 항목이 이미 새것이다. `upsert_keeper_app` 이 그 앱의 항목을 지우고, 서버가 시작할 때는 `begin_keeper_app_load` 가 공유 앱 말고 모두 비운다. 그래서 토큰을 바꾼 앱에 옛 토큰의 권한이 남지 않는다.
- `slack_app_row` 에 `granted_scopes` 를 더한다. 닫힌 앱, 남은 행이 있는 앱을 포함해 `keeper_app_row` 의 모든 갈래가 채운다. REST JSON(`slack_app_row_json`)과 GraphQL `grantedScopes: [String!]`(null 가능)에 같이 낸다. 두 보기가 어긋나지 않게 둔다.
- 서버는 권한 이름으로 갈래를 나누지 않는다. Slack 이 말한 것을 그대로 옮길 뿐이다. 그래서 닫힌 variant 로 만들지 않는다. masc 가 모르는 권한도 Slack 은 준다.
- Keeper 앱은 토큰을 다시 저장하면 `reload_keeper_app_locked` 가 앱을 다시 열고 `auth.test` 를 다시 부른다. 운영자가 Slack 에서 권한을 더한 뒤 앱을 다시 저장하면 목록이 새로 적힌다. 공유 앱도 토큰을 저장하면 연결을 새로 연다.

### D2. 모자란 권한은 대시보드가 매니페스트와 견줘 계산한다

- 필요한 권한 목록은 이미 `slack-agent-manifest.ts` 한 곳에 있다. 서버에 같은 목록을 또 두지 않는다.
- Slack 앱 카드(공유 앱, Keeper 앱 모두)는 `매니페스트 봇 권한 − grantedScopes` 를 보인다. 비어 있으면 아무것도 보이지 않는다. `grantedScopes` 가 null 이면 빠진 권한도 「모름」이다. 빈 목록으로 바꾸지 않고, 역시 아무것도 보이지 않는다.
- 문구: 「Slack 이 이 앱에 주지 않은 권한이 있어요: `groups:read`, …. api.slack.com 의 앱 설정에서 권한을 더하고 워크스페이스에 다시 설치하세요. 그다음 여기서 앱 토큰과 봇 토큰을 다시 넣어 저장하세요.」 매니페스트는 이미 있는 설정 안내와 전용 봇 등록 칸의 복사 버튼으로 얻는다. 안내 옆에 버튼을 또 두지 않는다.
- 화면의 목록은 앱이 열릴 때 본 것이다. 카드에 그렇게 적는다.

### D3. 앱이 열리면 들어가 있는 채널의 이름을 종류마다 한 번에 읽는다

- 공유 앱은 `resolve_shared_identity` 뒤, Keeper 앱은 `run_keeper_gateway_on_switch` 의 봇 확인 뒤에 읽는다. 소켓을 여는 것과 따로 도는 fiber 에서 읽어, 이름을 읽느라 소켓이 늦게 열리지 않는다. fiber 는 그 앱의 switch 에 단다. 앱을 다시 열면 옛 토큰으로 읽던 일도 같이 멈춘다.
- 재연결은 `Slack_socket_client.run` 안에서만 돈다. 위 두 자리는 앱이 열릴 때만 지나간다.
- `users.conversations` 를 `types=public_channel` 과 `types=private_channel` 로 따로 부른다. `exclude_archived=true`, `limit=200`, `next_cursor` 가 빌 때까지 넘긴다. 한 종류가 `missing_scope` 여도 다른 종류는 읽힌다.
- 읽은 `(id, name)` 은 페이지마다 그 앱의 이름 지도에 넣는다. 읽기 전에 그 앱의 지도를 비운다. 새 토큰이 옛 토큰의 채널을 보여 주지 않는다. 읽기와 쓰기는 `Keeper_slack_channel_names` 한 곳에 둔다. 게이트웨이는 Slack 을 부르는 함수만 넘긴다.
- 이름 저장소(`slack-channels.jsonl`)에는 쓰지 않는다. 앱이 열릴 때마다 다시 읽으므로 디스크에 둘 까닭이 없다(D5).
- 429 는 반응 요청이 이미 쓰는 방식대로 `Retry-After` 만큼 한 번 기다린다(`slack_rest_client.ml` `send_reaction_request`). 그 밖의 실패는 종류마다 경고 한 줄로 남기고 그친다. 다음에 앱이 열릴 때 다시 읽는다. 앱이 열린 뒤 새로 들어간 채널은 지금처럼 첫 메시지 때 `conversations.info` 가 채운다. `resolve_channel_name` 이 이름을 찾으면 그 앱의 지도에도 넣는다. 그 채널에서 그 앱의 봇에 메시지가 왔으니, 봇이 그 채널에 있다.
- 선례는 Discord 디렉터리 동기화다(`server_discord_in_process_gateway.ml` `remember_directory_entries`).
- `users.conversations` 는 봇이 들어가 있는 채널만 준다. 봇이 없는 채널은 이름을 모른다.
- 소켓이 다시 붙을 때는 읽지 않는다. Slack 은 몇 시간마다 소켓을 바꾼다. 앱이 열릴 때 한 번이면 충분하다.

### D4. 채널 멘션은 Slack 이 라벨을 비웠으면 읽는 앱이 배운 이름을 쓴다

- `Slack_wire_text.render` 에 `~channel:(channel_id:string -> string option)` 을 더한다. 사용자 멘션과 달리 Slack 이 적은 라벨을 덮을 일이 없으므로, 라벨을 먼저 쓰는 규칙은 `render` 한 곳에 두고 콜백은 라벨이 없을 때만 부른다.
- 세 곳 모두 콜백으로 `Keeper_slack_channel_names.recall ~app` 을 넘긴다. `app` 은 그 글을 읽는 앱이다. 게이트웨이는 이벤트를 받은 앱이다. 스레드 읽기는 `Slack_apps.route_token` 이 토큰과 함께 고른 앱이다. 그 앱의 지도에 없으면 지금처럼 `<#C…>` 그대로 둔다.
- 렌더는 메모리만 본다. 네트워크를 부르지 않는다. `masc_gate` 라이브러리는 `masc` 라이브러리를 의존하지 않으므로 이름 찾기는 콜백으로 넘긴다.
- `render` 를 부르는 세 곳이 모두 콜백을 넘긴다. 스레드 읽기(`keeper_slack_thread_read.ml`)도 바꾼다. 안 바꾸면 Keeper 가 스레드를 읽을 때 멘션이 ID 로 남는다.

### D5. 배운 이름은 그 이름을 배운 앱만 읽는다

- 비공개 채널 이름은 Slack 에서 그 채널 사람만 본다. 그 채널에 있는 봇의 앱도 볼 수 있다. Keeper 는 주인이 따로일 수 있다. 그래서 한 앱이 배운 이름을 다른 앱의 Keeper 가 읽으면 안 된다.
  - 예: Keeper A 의 채널에서 누가 비공개 채널 링크를 붙인다. 이름이 한 곳에 모여 있으면, A 는 Keeper B 의 봇만 들어간 채널의 이름으로 답한다. Slack 은 그 채널에 없는 사람에게 「비공개 채널」로만 보여 준다.
- 그래서 D3 이 배운 이름은 앱마다 따로 메모리에 둔다. 이름 저장소에 쓰지 않는다. 이름 저장소는 GraphQL `gateConnectorNames`(`CanReadState`)로 읽히기 때문이다.
- 이름 저장소는 바꾸지 않는다. 지금처럼 메시지가 온 채널의 이름만 들어간다. 그 저장소가 비공개 채널 이름을 누구에게 보여 주는지는 이 RFC 밖이다.
- Slack Connect 로 공유한 채널은 조직마다 이름이 다를 수 있다(확인 필요). 열릴 때 배운 이름은 앱마다 따로라 서로 덮지 않는다. 메시지가 온 채널은 `resolve_channel_name` 이 이름 저장소를 먼저 보므로, 다른 앱이 저장한 다른 조직의 이름이 그 앱의 지도에 들어갈 수 있다. 그 앱의 봇도 그 채널에 있으니 비밀은 새지 않는다.
- 공용 앱은 봇이 하나다. 공용 앱으로 닿는 Keeper 들은 그 봇이 든 채널의 이름을 같이 읽는다. 묶이지 않은 비공개 채널도 그렇다. 공용 앱의 Keeper 들이 주인이 다르고 그 사이도 갈라야 하면, 공용 앱의 이름을 Keeper 마다 그 Keeper 에 묶인 채널과 그 Keeper 에 온 메시지로만 채운다. 이 RFC 는 앱 사이만 가른다.

## 3. 층

| 층 | 바뀌는 것 | 확인 |
|---|---|---|
| 0 | 이 RFC | 리뷰 |
| 1 | D1: `auth_test` 헤더 읽기, `Slack_apps.set_granted_scopes`, `slack_app_row.granted_scopes`, REST·GraphQL 필드 | 기능 시험 하나: 가짜 `auth.test` 응답의 헤더가 앱 상태의 권한 목록으로 보인다. `test.yml` 대상 실행 |
| 2 | D2: 대시보드 카드 | vitest: 모자람 없음·있음·null 세 경우 |
| 3 | D3 + D4 + D5: 열릴 때 채널 이름, 멘션 이름, 앱마다 따로 | 가짜 Slack 응답으로 종류별 실패·페이지 넘김, 다른 앱은 못 읽음, 이름 저장소에 안 씀 |

층은 차례로 병합한다. 층 2 는 층 1 의 필드를 읽는다. 층 1 만 들어가도 GraphQL 로 권한이 보인다.

## 4. 하지 않는 것

- **권한을 masc 가 더하지 않는다.** Slack 앱 권한은 앱 설정과 재설치로만 바뀐다.
- **모자란 권한으로 기능을 막지 않는다.** 권한 목록은 화면에 보이는 사실이다. 서버는 그것으로 무엇도 거절하지 않는다.
- **지난 기록의 빈 채널 이름은 채우지 않는다.** 이미 적힌 transcript 행은 그대로 둔다. 새 메시지부터 이름이 붙는다.
- **`resolve_channel_name` 의 실패 이유를 메시지마다 적지 않는다.** 같은 이유가 메시지마다 반복될 뿐이다. 이유는 D1·D2 가 앱 단위로 한 번 보인다.
- **앱이 들어가 있는 채널 목록을 Keeper 도구로 내지 않는다.** 필요하면 따로 정한다.

## 5. 운영자가 지금 할 일

D1~D4 와 상관없이, `groups:read` 가 없는 앱은 Slack 앱 설정에서 매니페스트의 봇 권한을 모두 더하고 워크스페이스에 다시 설치하면 된다. 지금 코드로도 그다음 메시지부터 비공개 채널 이름이 붙는다.
