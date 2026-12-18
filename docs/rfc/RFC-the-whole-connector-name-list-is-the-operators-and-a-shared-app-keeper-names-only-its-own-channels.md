---
rfc: "the-whole-connector-name-list-is-the-operators-and-a-shared-app-keeper-names-only-its-own-channels"
title: "커넥터 이름 목록 전체는 운영자만 읽는다"
status: Draft
created: 2026-12-18
updated: 2026-12-18
author: claude
supersedes: []
superseded_by: null
related: ["a-slack-app-shows-the-scopes-it-lacks-and-learns-its-channel-names", "a-keeper-has-its-own-slack-app"]
---

# 커넥터 이름 목록 전체는 운영자만 읽는다

- 코드 기준: main `f1842abf3fd` 위에 RFC a-slack-app-shows-the-scopes-it-lacks-and-learns-its-channel-names 의 층 1~3(#60546, #60547, #60550 머리 `10d4a470e29`).
- **정한 것**: 이름 목록을 누가 읽나(D1), 대시보드가 누구에게 목록을 보이나(D2), 하지 않는 것(§4).
- **바뀌는 동작**: 초대한 구성원은 커넥터 이름 목록을 읽지 못한다. 대시보드 설정 > 커넥터에서 구성원에게는 묶인 채널이 ID 로 보인다.

## 0. 요약

앞 RFC 는 Slack 앱이 열릴 때 들어가 있는 채널 이름을 읽게 했다. 그 이름은 Keeper 앱마다 따로 메모리에 둔다. 한 Keeper 의 앱이 배운 비공개 채널 이름을 다른 Keeper 가 읽지 못하게 하려는 것이다(그 RFC D5).

그 RFC 는 이름 저장소를 밖에 두었다. 이름 저장소 전체가 구성원에게 열려 있다. 이름 저장소에는 Keeper 가 메시지를 받은 채널의 이름이 쌓인다. 비공개 채널도 들어간다. Slack 사람 이름, Discord 길드 디렉터리(채널·사람·역할), Telegram 대화 제목도 같은 곳에 쌓인다. 이 저장소를 통째로 주는 읽기가 둘 있고, 둘 다 `CanReadState` 만 요구한다. 초대한 구성원은 Worker 역할이라 `CanReadState` 를 가진다. 그래서 구성원 누구나 모든 Keeper 가 본 이름을 읽는다.

이 RFC 는 이 저장소를 운영자 전용으로 막는다(D1·D2).

저장소를 Keeper 마다 거르는 길도 따져 보았다. 저장소 줄마다 「어느 Keeper 가 봤나」를 적어야 한다. 그러려면 저장소를 hard cut 하고, Slack·Discord·Telegram 의 쓰는 곳 열 군데쯤과 읽는 곳을 모두 바꿔야 한다. 구성원 화면 중 그 목록이 꼭 필요한 곳은 없다. 채널 묶기에서 고르는 목록은 이미 운영자 전용이다. 사용자가 12-18 에 운영자 전용을 골랐다.

## 1. 지금 코드

| 무엇 | 어디 | 지금 하는 일 |
|---|---|---|
| 이름 저장소 | `lib/keeper/keeper_connector_names.ml` | `<masc>/connector_names/<connector>-<scope>.jsonl`. 줄은 `{id, name, ts}` 다. 누가 봤는지는 없다 |
| 저장소에 쓰는 곳 | Slack 게이트웨이 `resolve_channel_name`·`remembered_user_name`·워크스페이스 이름, Discord 게이트웨이(채널 이름, 글쓴이, 길드 디렉터리 `refresh_discord_directory_once`), Telegram 게이트웨이 | 메시지·디렉터리에서 본 이름을 덧붙인다 |
| 목록 읽기 (GraphQL) | `lib/graphql_api.ml` `gateConnectorNames` | `("Query", "gateConnectorNames", Holds CanReadState)`. 한 커넥터·한 범위의 이름을 쪽마다 준다 |
| 목록 읽기 (REST) | `lib/server/server_routes_http_routes_channel_gate.ml` `handle_gate_connector_names` | `GET /api/v1/gate/connector/names`, `Server_route.Read_auth`. `Auth_gate.need_of` 는 `Read_auth` 를 `CanReadState` 로 본다 |
| 역할과 권한 | `lib/types/types_auth.ml` `has_permission` | `CanReadState` 는 Admin 과 Worker 가 가진다. Player 는 없다 |
| 초대한 구성원의 역할 | `lib/auth/login_member_routes.ml` | `Authz_invite_event.Member -> Worker` |
| 대시보드 설정 > 커넥터 | `dashboard/src/workspaces/settings/connectors-shared.ts` `useConnectorNameDirectory` | `canAccessMemberWorkspace` 면 읽는다. 커넥터 절은 채널 ID 를 이 목록으로 이름 붙인다. Discord 절은 채널·서버 목록을 읽는다 |
| 대시보드 채널 묶기 | `dashboard/src/workspaces/runtime/connector-bindings.ts` | `canAccessAdmin` 일 때만 목록을 읽는다. 묶기 요청(`POST /api/v1/gate/connector/bind`)은 `Permission CanAdmin` 이다 |
| TUI 이름 고르기 | `lib/masc_tui/store/view_fetches.ml` `Get_connector_names` | GraphQL 로 읽는다. Runtime > 커넥터 화면이 열리면 스스로 읽는다. TUI 자격증명은 `MASC_TOKEN`, local operator session, local operator PAT 순이다(`cmd_executor.ml` `load_local_credential`). PAT 는 `CanAdmin` 을 받지 못한다(`Auth.pat_effect_of_permission`) |
| 커넥터 상태 | `Query.gateConnectors` | 묶음은 `kind`, `id`, `keeperName`, `stance` 만 준다. 이름은 없다 |
| Keeper 앱마다 배운 채널 이름 | `lib/keeper/keeper_slack_channel_names.ml` | Keeper 이름마다 지도 하나. 메모리에만 둔다. 그 Keeper 만 읽는다. 이름 저장소에는 쓰지 않는다 |

## 2. 결정

### D1. 이름 목록을 주는 두 읽기는 `CanAdmin` 을 요구한다

- GraphQL 권한 표의 `gateConnectorNames` 를 `Holds Masc_domain.CanAdmin` 으로 바꾼다.
- REST `GET /api/v1/gate/connector/names` 를 `Server_route.Permission Masc_domain.CanAdmin` 으로 바꾼다. 핸들러 형태는 `Read_auth` 와 같다.
- `CanAdmin` 을 고른 까닭: 목록을 쓰는 일은 채널 묶기다. 묶기 요청이 이미 `CanAdmin` 이다. 목록을 읽는 사람과 묶는 사람이 같아진다.
- TUI 는 local operator session 으로 지금처럼 읽는다. PAT 로 도는 TUI(`--token`·`MASC_TOKEN`, 또는 session 없이 local operator PAT 만 있을 때)는 목록도 못 읽는다. 그 TUI 는 지금도 묶기를 못 한다.
- 저장소, 쓰는 곳, Keeper 런타임이 이름을 찾는 길은 바꾸지 않는다.

### D2. 대시보드와 TUI 는 운영자에게만 목록을 읽고 보인다

- `useConnectorNameDirectory` 는 `canAccessAdmin` 일 때만 요청한다. 운영자가 아니면 요청을 보내지 않는다. 보내면 거절만 받는다.
- 운영자가 아니면 커넥터 절의 채널은 채널 ID 로 보인다. Discord 절의 채널·서버 목록은 비어 보인다. 실패 안내는 띄우지 않는다. 운영자가 아닌 사람에게는 실패가 아니라 원래 없는 기능이다.
- TUI 명령 권한표(`lib/masc_tui/store/rbac_policy.ml`)도 `Get_connector_names` 를 운영자 전용 읽기로 둔다. Worker 의 TUI 는 Runtime > 커넥터 화면에서 요청을 보내지 않고 채널을 ID 로 보인다.
- 운영자 화면은 그대로다.

## 3. 층

| 층 | 바뀌는 것 | 확인 |
|---|---|---|
| 0 | 이 RFC | 리뷰 |
| 1 | D1 + D2: 두 읽기의 권한, 대시보드 요청 조건, TUI 명령 권한 | OCaml: Worker 역할은 `gateConnectorNames` 에서 거절, Admin 은 읽음. TUI 권한표: Worker 거절. vitest: 운영자가 아니면 목록 요청을 보내지 않음. `test.yml` 대상 실행 |

## 4. 하지 않는 것

- **Keeper 별 이름 목록을 만들지 않는다.** 저장소 줄에 본 Keeper 를 적는 hard cut 이 필요하다. 구성원 화면에서 그 목록이 필요해지면 그때 다시 정한다.
- **Keeper 런타임이 저장소에서 이름을 찾는 길은 바꾸지 않는다.**
  - Slack `resolve_channel_name` 은 메시지가 온 채널의 이름을 저장소에서 먼저 찾는다. 그 채널에는 받는 앱의 봇이 있다. 앞 RFC D5 가 같은 판단을 적었다.
  - Discord 는 봇이 하나다. 길드 디렉터리(`refresh_discord_directory_once`)가 그 봇이 들어간 길드마다 채널 이름을 저장소에 쓴다. 같은 길드에 묶인 Keeper 는 멘션으로 그 이름을 읽는다. 비공개 채널도 그렇다. Discord 에서 Keeper 주인이 갈라지는 운영이 생기면 따로 정한다.
- **`gateConnectors` 는 바꾸지 않는다.** 묶음은 ID 와 Keeper 이름만 주고 이름은 주지 않는다.
- **구성원 화면에 「운영자만 볼 수 있다」는 안내를 넣지 않는다.** 구성원에게는 원래 없는 기능이다(D2).
