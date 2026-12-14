---
rfc: "a-keeper-connects-several-accounts-of-one-service"
title: "Keeper 하나가 같은 서비스의 계정 여러 개를 연결한다"
status: Draft
created: 2026-12-14
updated: 2026-12-14
author: claude
related: []
---

# RFC: Keeper 하나가 같은 서비스의 계정 여러 개를 연결한다

운영자는 Google 계정이 여럿이다. 회사 계정, 개인 계정, 가족 계정에 메일·일정·문서가 흩어져 있다.
운영자는 이것을 Keeper 하나에서 함께 보고 처리하려 한다(사용자, 12-14).

지금 masc 는 그렇게 못 한다.
Keeper 하나는 서비스마다 계정을 하나만 가진다.
같은 Keeper 의 Google Calendar 에 두 번째 계정으로 로그인하면 첫 계정의 토큰을 덮어쓴다.
지금 할 수 있는 일은 계정마다 Keeper 를 따로 두고 그룹과 케이블로 결과를 모으는 것뿐이다.

이 RFC 는 연결의 열쇠에 「계정」을 더한다. 그러면 Keeper 하나가 같은 서비스에 계정을 여러 개 붙인다.

- 근거 기준: 코드는 main `89185894e63` 에서 읽었다. §1.5·§3.5 는 main `051df0ed6db` 에서 읽었다.
- Google OAuth 동작은 2026-12-14 에 [Using OAuth 2.0 for Web Server Applications](https://developers.google.com/identity/protocols/oauth2/web-server) 에서 읽었다.
- Google 앱이 받는 계정은 2026-12-14 에 [Manage App Audience](https://support.google.com/cloud/answer/15549945) 와 [Configure the Google Workspace MCP servers](https://developers.google.com/workspace/guides/configure-mcp-servers) 에서 읽었다.

## 0. 요약

- **[사실]** 연결 상태는 모두 (Keeper, 서비스) 한 쌍을 열쇠로 쓴다. 토큰을 넣는 환경 변수 이름과 refresh token 파일 경로는 서비스 선언에 하나로 박혀 있다(§1).
- **[사실]** 모델이 받는 도구 이름은 `<서비스>_<원격 도구>` 다(`lib/keeper/keeper_identity_tools.ml:582`). 계정이 둘이면 이름이 겹친다.
- **[사실]** 승인 기록은 계정을 모른다. 한 계정에서 「늘 허용」을 받은 호출이 다른 계정의 같은 호출에도 맞는다(§1.3).
- **[제안]** 연결의 열쇠를 (Keeper, 서비스, 계정 이름) 으로 바꾼다. 첫 계정의 이름은 `default` 이고 지금 쓰는 경로를 그대로 쓴다. 그래서 옮기는 코드도 Fresh state 도 없다(§3.1).
- **[제안]** 계정이 둘 이상인 서비스의 도구에는 `account` 인자를 하나 더한다. 도구 수는 계정 수와 상관없이 그대로다(§3.2).
- **[제안]** `default` 가 아닌 계정으로 부른 호출은 승인 입력에 계정을 적는다. 그래서 한 계정의 「늘 허용」이 다른 계정에 맞지 않는다(§3.3).
- **[사실]** masc 가 안내하는 Google Personal 모드 앱은 앱을 만든 Google 계정 하나만 로그인시킨다. 지금 masc 는 서비스 그룹마다 운영자 앱을 하나만 저장한다. 그래서 Google 계정 둘째부터는 로그인이 거절된다(§1.5).
- **[제안]** 운영자 앱도 계정별로 둔다. 계정에 자기 앱이 없으면 `default` 의 앱을 쓴다. 로그인은 쓴 앱의 계정을 기록하고, 갱신과 폐기는 그 앱만 쓴다(§3.5).
- **[결정]** 계정 이름은 영문 소문자·숫자·하이픈으로 받는다. 이미 연결된 계정은 `default` 가 되고 다시 로그인하지 않는다(사용자, 12-14).
- **[결정]** Google 계정 여러 개는 계정마다 Personal 앱을 하나씩 만든다. External 앱 하나에 Test users 를 넣는 길은 쓰지 않는다(사용자, 12-14, §7).

## 1. 지금 구조

### 1.1 연결 상태가 놓이는 곳

| 상태 | 위치 | 열쇠 |
|---|---|---|
| 로그인 대기 | `lib/keeper_identity/keeper_oauth_pending.ml:56` `scope` | `{base_path; keeper; provider_id}` |
| access token, 만료 시각 | `lib/server/server_keeper_oauth.ml:463` `write_finished_credential` | 선언의 `access_token_env`, `expires_at_env` |
| refresh token | 같은 함수 | 선언의 `refresh_token_file` |
| 도구 목록(catalog) | `lib/keeper/keeper_identity_tools.ml:78` | `identity/catalogs/<keeper>/<provider_id>.json` |
| 로그인에 쓴 client | `lib/keeper/keeper_identity_tools.ml:82` | `identity/clients/<keeper>/<provider_id>.json` |
| 켜고 끄기 | `lib/keeper/keeper_identity_switch.ml:4-5` | `{keeper_name; provider_id}` |
| 연결 끊기 | `lib/keeper/keeper_identity_tools.ml:261` `detach_local` | Keeper, 서비스 |
| 운영자 앱 | `lib/keeper_identity/keeper_oauth_client_store.ml` | `identity/apps/<client_group>.json` |

운영자 앱만 계정과 상관없다. 로그인을 시작할 때(`lib/server/server_keeper_oauth.ml:349`)와 토큰을 갱신할 때(`lib/keeper_identity/keeper_oauth_client_store.ml:272` `redeeming_client`) 모두 서비스 그룹의 앱 하나를 읽는다.
갱신은 로그인 때 기록한 `client_id` 와 지금 앱의 `client_id` 가 다르면 거절한다(`App_replaced`).

### 1.2 호출이 토큰을 찾는 길

모델이 도구를 부르면 masc 는 도구 이름을 해석하지 않는다.
`agent_tools`(`keeper_identity_tools.ml:1305`)가 만든 `offered_tool` 기록에 서비스와 원격 도구 이름이 들어 있다.
호출은 이 기록을 따라 `presented_for`(`:352`)로 가서 선언의 `access_token_env` 를 읽고 Bearer 로 보낸다.

토큰을 쓰는 곳은 서버뿐이다.
승인 뒤 다시 실행할 때는 저장된 `provider_id` 로 선언을 다시 찾는다(`lib/keeper/keeper_identity_gate.ml:481`).

### 1.3 승인

신원 도구 호출은 모두 같은 작업 이름 `identity_call` 로 승인을 받는다(`lib/keeper/keeper_gate_types.ml:40`).
「늘 허용」 규칙은 Keeper, 작업 이름, 그리고 승인 입력의 지문이 같을 때 맞는다.
승인 입력(`keeper_identity_gate.ml:41`)에는 서비스, 선언 지문, 원격 도구 이름, 인자, 입력 스키마, 읽기 전용 여부가 들어간다.
계정은 없다. `keeper_identity_gate.ml:10-13` 주석이 이 점을 밝히고 있다.

### 1.4 Google 로그인 화면

masc 는 `prompt=consent` 만 보낸다(`lib/keeper_identity/keeper_oauth_flow.ml:99`). 동의만 묻고 계정은 묻지 않는다.
Google 문서에 따르면 계정 고르는 화면은 `select_account` 를 보낼 때 뜬다.
그래서 두 번째 계정으로 로그인하려 해도 브라우저의 지금 계정으로 넘어갈 수 있다. 실제 화면으로는 확인하지 않았다.
이 부분은 Google 선언 8개에 `prompt = "select_account consent"` 를 넣는 변경이 따로 한다(stack `fix/google-login-asks-which-account`).
이 RFC 는 그 변경을 전제로 한다.

### 1.5 Google 앱이 받는 계정

Google 서비스 8개는 `client_group = "google"` 으로 운영자 앱 하나를 같이 쓴다.
masc 의 앱 만들기 안내는 Google 의 Personal 모드 페이지를 연다(`config/identity/googledrive.toml` `[client_setup] url`).
그런데 같은 안내의 `notes` 는 계정을 Test users 에 넣고 운영 상태로 바꾸라고 한다. 이것은 External 앱의 화면이고, Personal 앱에는 없다.
#59461 이 이 안내를 단계 목록과 `limits` 로 바꾸고, 「앱을 만든 계정 하나만 로그인한다」를 `limits` 에 적는다.
Google 문서가 밝히는 두 모드의 차이는 이렇다.

| | Personal | External |
|---|---|---|
| 로그인하는 계정 | 앱을 만든 계정 하나. 다른 계정은 `client_user_mismatch` | 테스트 상태: Test users 에 넣은 계정, 100개까지 |
| 로그인 만료 | 7일 규칙이 없다. Google 문서는 이 규칙을 테스트 상태 External 앱에만 적는다 | 테스트 상태: 동의한 때부터 7일 |
| Google 검증 | 없다 | 운영 상태로 바꾸면 Drive·Gmail 범위는 검증을 받아야 한다 |
| 모드 바꾸기 | Personal 프로젝트는 External 로 바꿀 수 없다 | — |

그래서 지금 구조에서 Personal 앱을 쓰면 Google 계정은 하나만 연결된다.
External 앱을 쓰면 계정은 여럿 연결되지만, 계정·서비스마다 7일마다 다시 로그인해야 한다.
계정 셋에 서비스 셋이면 매주 아홉 번이다.

## 2. 하지 않는 것

- 계정마다 Keeper 를 하나씩 두는 방법은 지금도 된다. 이 RFC 는 그 길을 막지 않는다.
- Google 서비스 8개를 한 번 로그인으로 모두 붙이는 일은 하지 않는다. 지금처럼 서비스마다 로그인한다. §6 에 따로 적었다.
- Apps Script 와 iPhone 단축어로 들어오는 이벤트는 계정 이름(`account`)을 싣는다(stack `feat/webhook-apps-script-choice`). 이 RFC 는 Keeper 가 부르는 도구 쪽만 다룬다.
- External 앱과 Test users 로 계정 여러 개를 받는 안내는 쓰지 않는다(§7).

## 3. 제안

### 3.1 연결의 열쇠에 계정 이름을 더한다

연결 하나는 (Keeper, 서비스, 계정 이름) 이다.

- 계정 이름은 운영자가 정한다. 영문 소문자·숫자·하이픈으로 1~24자다. 예: `work`, `home`, `kidsnote`.
- 파일 이름에는 이름을 그대로 쓴다. 환경 변수 이름에는 `-` 를 쓸 수 없으므로(`lib/keeper/keeper_secret_projection.ml:153`) 대문자로 바꾸고 `-` 를 `_` 로 바꾼다. 이름에 `_` 가 없으므로 두 이름이 같은 변수가 되지 않는다.
- 계정의 이름 셋(환경 변수 둘, 파일 하나)은 선언 이름이 유효하면 늘 유효하다. 환경 변수는 `[A-Za-z0-9_]`, 파일은 `/`·`.`·`..` 만 막고, 계정 이름은 `[a-z0-9-]` 다. 그래서 쓰기 전에 따로 검사하지 않는다. 배포 선언 전부에 가장 긴 이름(24자)을 넣어 실제로 써 보는 시험이 이를 확인한다(`test/test_keeper_oauth_accounts.ml`).
- 첫 계정의 이름은 `default` 다. `default` 의 저장 위치는 지금과 같다.
- 다른 이름은 위치에 이름을 붙인다.

| 상태 | `default` | `work` |
|---|---|---|
| access token | `GOOGLE_CALENDAR_ACCESS_TOKEN` | `GOOGLE_CALENDAR_ACCESS_TOKEN__WORK` (`work-mail` 이면 `__WORK_MAIL`) |
| refresh token | `/home/keeper/.google/googlecalendar_refresh_token` | `/home/keeper/.google/googlecalendar_refresh_token.work` |
| catalog, client, 끊기 영수증 | `<keeper>/<provider_id>.json` | `<keeper>/work/<provider_id>.json` |

이름에서 위치를 만드는 함수는 하나이고 전체 함수다(`Keeper_oauth_provider.places`, `Keeper_oauth_account.within`). `default` 를 따로 읽는 reader 가 아니다.
catalog 와 client 는 파일 이름 대신 하위 폴더로 나눈다. 서비스 id 에 `@` 가 들어갈 수 있어서 `<provider_id>@work.json` 은 두 뜻으로 읽힌다. 하위 폴더는 `.json` 으로 끝나지 않으므로 서비스 목록을 세는 함수가 계정 폴더를 서비스로 읽지 않는다.
그래서 이미 연결된 Keeper 는 아무것도 다시 하지 않는다. 기존 연결이 그대로 `default` 계정이 된다.

열쇠가 바뀌는 곳:

- 로그인 대기 `scope` 에 `account` 를 더한다. 「같은 Keeper·서비스의 새 로그인이 옛 로그인을 밀어낸다」는 규칙은 같은 계정 안에서만 적용한다.
- `write_finished_credential`, 갱신, `detach_local`, 끊기 영수증은 계정별 위치를 쓴다.
- 켜고 끄기는 서비스 단위로 둔다. 계정 하나만 끄고 싶으면 그 계정을 끊는다.
- HTTP 경로 `oauth-login`, `identity-refresh`, `oauth/disconnect` 는 본문에, `oauth/attempt-status`(GET)는 query 에 `account` 를 받는다. 빠지면 `default` 다. 있는데 형식이 틀리면 아무것도 쓰거나 지우기 전에 400 으로 거절한다. 그래서 층 1 은 대시보드와 TUI 를 고치지 않아도 된다.
- `attached-tools` JSON 은 서비스마다 `accounts`(카탈로그가 있는 계정, `default` 먼저)를 싣는다. 그 줄의 도구와 상태는 `default` 계정 것이다. GraphQL 연결 목록은 층 4 에서 싣는다.
- catalog 를 세는 두 함수: `keepers_with` 는 계정 폴더까지 보므로 `work` 로만 연결한 Keeper 도 「다른 Keeper 에도 연결됨」(`also_on`)에 나온다. `attached_provider_ids` 는 `default` 계정만 센다. 그래서 GraphQL `connections_of`(`lib/graphql_keeper_identity_connections.ml`)는 층 4 전까지 `work` 로만 연결한 서비스를 보이지 않는다. 계정 목록은 `attached_accounts` 가 준다.
- 원격 webhook 등록은 Linear 토큰을 `LINEAR_ACCESS_TOKEN` 이름으로 읽는다(`lib/server/server_webhook_remote_register.ml:101`). 계속 `default` 계정 토큰을 쓴다. 다른 계정으로 등록하는 길은 이 RFC 에 넣지 않는다.
- 저장소 클라우드 연결 화면도 서비스만으로 로그인을 연다(`dashboard/src/workspaces/settings/storage-cloud-oauth.ts:347`). 층 4 에서 `account` 를 보낸다.
- `credential_source` 가 `github_cli` 인 서비스(GitHub)는 토큰을 masc 가 쓰지 않고 `gh` 로그인에서 읽는다(`keeper_identity_tools.ml:358`). 이 서비스는 계정을 하나만 받는다. `default` 가 아닌 계정으로 로그인을 열면 거절한다.

### 3.2 도구는 서비스마다 한 벌, 계정은 인자로 고른다

`default` 계정 하나만 연결된 서비스는 지금과 똑같다. 도구 이름도, 스키마도, 승인 지문도 바뀌지 않는다.
계정이 하나뿐이면 이름이 무엇이든 `account` 인자는 없고, 호출은 그 계정으로 간다.
앞 턴에서 계정 여럿을 본 모델이 `account` 를 적어 보낼 수 있다. 그 하나뿐인 계정 이름이면 인자를 빼고 보내고, 다른 이름이면 거절한다.

계정이 둘 이상인 서비스는 도구마다 `account` 인자를 필수로 더한다.
하나인지 여럿인지는 붙은 계정 수로 가린다. 읽힌 도구 목록 수로 가리지 않는다. 두 계정 중 한 계정의 목록이 안 읽혀도 `account` 인자는 남는다. 그래야 그 계정으로 보낼 호출이 다른 계정으로 가지 않는다.

```json
{ "account": { "type": "string", "enum": ["default", "work"],
               "description": "어느 계정으로 부를지: default, work" } }
```

- masc 는 승인 문을 지나기 전에 인자에서 `account` 를 뺀다. 승인 입력의 `arguments` 에는 `account` 가 없고, 계정은 따로 적는다(§3.3).
- 승인 입력의 `input_schema` 와 원격 호출은 원격 스키마(`remote_input_schema`)를 그대로 쓴다. `account` 를 더한 스키마를 넘기면 `mcp_client` 가 바인딩한 스키마와 원격 스키마가 달라 호출을 거절한다(`lib/mcp_client/mcp_client.ml:730` `call_tool_internal`).
- 도구 목록은 턴마다 한 번 만든다(`keeper_identity_tools.ml:1332` `for_turn`). 턴 중간에 계정이 바뀌어도 호출은 턴 시작 때 본 계정 이름으로 간다. `account` 없는 도구는 그때 하나뿐이던 계정의 이름을 기억한다. 그 계정이 사라졌으면 다른 계정으로 바꿔 보내지 않고 오류를 돌려준다.
- 원격 도구 스키마의 `properties` 나 `required` 에 이미 `account` 가 있으면, 계정이 여럿일 때 그 도구는 모델에 내지 않는다. 대신 `unusable` 목록에 이유를 적는다. 이름을 몰래 바꾸지 않는다.
- catalog 는 계정마다 따로 받는다. 어떤 도구가 일부 계정에만 있으면 `enum` 에는 그 계정만 넣는다.
- 같은 이름의 도구가 계정마다 스키마가 다르면 가장 최근에 받은 목록(`discovered_at`)의 스키마로 낸다. 서비스가 도구를 바꾸면 그 변화를 먼저 만난 계정의 목록이 새로 받아진다. 다른 계정의 호출은 보내기 전에 서비스가 지금 알려 주는 스키마와 맞춰 본다. 다르면 보내지 않고 그 계정 목록을 새로 받는다. `unusable` 로 보내면 아무 호출도 옛 목록 계정에 닿지 않아, 운영자가 손으로 새로 받기 전까지 도구가 사라진다.

계정마다 도구를 한 벌씩 내는 방법(`googlecalendar_work_list_events`)도 따져 봤다.

| | `account` 인자 (제안) | 계정마다 도구 한 벌 |
|---|---|---|
| 모델이 받는 도구 수 | 계정 수와 상관없음 | 계정 수만큼 곱해진다 |
| 스키마 | masc 가 인자 하나를 더한다 | 원격 스키마 그대로 |
| 원격 스키마와 이름 충돌 | `account` 가 이미 있으면 못 쓴다 | 없다 |
| 계정마다 다른 승인 | 승인 입력에 계정을 적어야 한다(§3.3) | 도구 이름이 달라 저절로 갈린다 |

도구 수가 결정적인 이유다.
계정 셋에 Google 서비스 여덟을 붙이면 도구 한 벌이 스물네 벌이 된다. 스키마는 매 턴 모델에 들어간다.

### 3.3 승인에 계정을 적는다

`default` 가 아닌 계정으로 가는 호출은 승인 입력에 `"account": "<이름>"` 을 더한다. 계정 수와 상관없이 그렇다.
`default` 로 가는 호출은 이 필드를 넣지 않는다.

- 그러면 「`work` 계정 메일 보내기 늘 허용」이 `default` 계정 메일에 맞지 않고, 그 반대도 맞지 않는다.
- 계정 수에 따라 필드를 넣고 빼면 안 된다. `default` 를 끊어 `work` 만 남았을 때 필드가 빠지면, `default` 시절의 승인이 `work` 호출에 다시 맞는다. 승인 대기 중이던 `default` 호출도 `work` 토큰으로 다시 실행된다.
- 지금 있는 승인 규칙은 모두 `default` 의 것이고 지문이 바뀌지 않는다.
- 승인 입력을 읽는 `reject_unknown`(`lib/keeper/keeper_identity_gate.ml:129`)의 허용 목록에 `account` 를 더한다.
- 승인 뒤 다시 실행하는 길(`replay_call`)은 승인 입력의 계정(없으면 `default`)으로 토큰을 고른다. 그 계정이 끊겼으면 다른 계정으로 바꾸지 않고 실패한다.
- 승인 화면의 호출 요약(`keeper_identity_gate.ml:154` `call_summary`)에 계정 이름을 보인다.
- `default` 를 끊고 다른 Google 계정으로 다시 `default` 를 연결하면 옛 승인이 새 계정에 맞는다. 지금도 같은 동작이다. masc 가 실제 계정을 모르기 때문이다(§5).

### 3.4 대시보드와 TUI

- Keeper 설정의 서비스 줄에 연결된 계정을 칩으로 보인다. 예: `Google Calendar · default · work`.
- 「계정 추가」를 누르면 계정 이름을 묻고 로그인 창을 연다. Google 은 계정 고르는 화면을 띄운다(§1.4).
- 끊기는 계정 칩마다 있다.
- 앱을 넣을 때 계정을 고른다. 계정 칩마다 「자기 앱」인지 「default 앱을 씀」인지 보인다. Google 처럼 앱 만드는 순서를 선언한 서비스는 계정마다 같은 순서를 보인다.
- 「계정 추가」는 이미 앱이 있는 계정 이름을 먼저 보인다(§3.5 앱은 설치 전체의 것).
- TUI 의 Identity 탭도 같은 경로를 쓴다(`lib/masc_tui/protocol/wire_keeper_context.ml`).

### 3.5 운영자 앱을 계정별로 둔다

운영자 앱의 열쇠에도 계정을 더한다. 위치는 §3.1 과 같은 규칙이다.

| 상태 | `default` | `work` |
|---|---|---|
| 운영자 앱 | `identity/apps/google.json` | `identity/apps/work/google.json` |
| 로그인이 쓴 앱의 기록(client 기록) | `{"kind":"operator_app","client_id":…}` | `{"kind":"operator_app","client_id":…,"app_account":"work"}` |

**로그인을 시작할 때** 그 계정의 앱을 읽는다.

- 앱 파일이 없으면 `default` 의 앱을 쓴다. `default` 에도 없으면 지금처럼 로그인마다 앱을 등록한다(`lib/keeper_identity/keeper_oauth_session.ml` `start`).
- 앱 파일이 있는데 읽히지 않으면 로그인을 멈춘다. `default` 로 넘어가지 않는다. 읽히지 않는 앱은 없는 앱과 다르다(`lib/server/server_keeper_oauth.ml:216-218` 의 규칙과 같다).
- Google Personal 앱은 계정마다 자기 앱을 넣는다. `work` 에 앱이 없으면 `default` 앱으로 로그인이 열리고, Google 이 `client_user_mismatch` 로 거절한다. masc 는 앱이 Personal 인지 모르므로 이 거절을 미리 막지 못한다. 화면이 계정마다 어떤 앱을 쓰는지 보여 준다(§3.4).
- 선언에 「계정마다 앱이 있어야 한다」는 칸을 두면 이 거절을 로그인 전에 막을 수 있다. 칸 하나가 Google 여덟 선언과 파서에 더해진다. 화면 안내로 모자라다고 확인되면 그때 더한다.

**로그인이 끝나면** client 기록(`Bound_to_app`, `keeper_oauth_client_store.ml:34`)에 쓴 앱의 계정을 적는다.
`default` 앱이면 `app_account` 를 적지 않는다. 그래서 지금 있는 client 기록은 모두 그대로 `default` 앱의 기록이다.

**갱신과 폐기는 기록된 앱만 쓴다.** 로그인 시작의 「없으면 `default`」 규칙을 다시 따르지 않는다.

- `redeeming_client`(`keeper_oauth_client_store.ml:272`)는 기록의 `app_account` 로 앱 파일을 고른다. 그 앱의 `client_id` 가 기록과 다르면 지금처럼 `App_replaced`, 파일이 없으면 `App_gone` 이다.
- 이 함수를 부르는 곳은 둘이다. 토큰 갱신(`lib/keeper/keeper_identity_tools.ml:1075` `force_refresh_once`)과 연결 끊기의 토큰 폐기(`lib/server/server_keeper_oauth.ml:802-808`)다.
- 그래서 `default` 앱으로 로그인한 `work` 는 나중에 `work` 앱을 넣어도 끊기지 않는다. 다음 로그인 전까지 `default` 앱으로 갱신한다. `work` 앱으로 바꾸려면 `work` 로 다시 로그인한다.
- `default` 앱을 바꾸면 `default` 앱으로 로그인한 계정만 `App_replaced` 를 받는다. 자기 앱으로 로그인한 `work` 는 상관없다.

**앱은 설치 전체의 것이고, 계정 이름은 Keeper 마다 정한다.**
두 Keeper 가 모두 `work` 계정을 두면 둘 다 `identity/apps/work/google.json` 을 쓴다.
Google Personal 앱이면 두 Keeper 의 `work` 가 같은 Google 계정이어야 한다.
Keeper 마다 앱을 따로 두면 같은 Google 계정에 앱을 Keeper 수만큼 만들어야 한다. 그래서 설치 전체에 둔다.

**HTTP 와 화면**

- 앱 저장 경로 `POST /api/v1/keepers/oauth/client`(`lib/server/server_keeper_oauth_http.ml:263` `handle_set_client`)는 본문의 `account` 를 `account_in_body`(`server_keeper_oauth.ml:206`)로 읽는다. 빠지면 `default` 다. 형식이 틀리면 400 이다.
- 지금 이 경로는 모르는 키를 무시한다. 그래서 이 층이 없는 서버에 화면이 `account:"work"` 를 보내면 `default` 앱을 덮는다. 이 층이 화면 층보다 먼저 병합돼야 하는 이유다(§4).
- 서비스 목록 `/api/v1/keepers/oauth/providers`(`server_keeper_oauth.ml:246`)는 앱처럼 설치 전체의 것이다. 서비스 줄에 `apps: [{account, app_state}]` 를 더한다. 앱 파일이 있는 계정과 `default` 를 싣는다. 줄의 `app_state` 는 지금처럼 `default` 의 것이다.
- 이 목록을 읽는 곳: `dashboard/src/workspaces/settings/storage-cloud-oauth.ts:116,146`, `lib/masc_tui/protocol/wire_keeper_context.ml:1532`. 층 3 은 `apps` 를 더하기만 하므로 이들은 그대로 돈다.
- 지금 앱을 지우는 경로는 없다(`set_client` 는 빈 id 를 거절한다, `server_keeper_oauth.ml:262`). 이 RFC 도 만들지 않는다. 앱을 바꾸려면 그 계정 이름으로 다시 저장한다.
- `credential_source = "github_cli"` 인 서비스는 앱을 쓰지 않으므로 바뀌지 않는다.

## 4. 순서

네 층으로 낸다. 층 1 은 병합됐다(#59448). 넷이 모두 병합돼야 운영자에게 쓸모가 있다.

1. **저장과 경로**: 열쇠에 계정을 더한다. 첫 층만 병합되면 계정 둘을 저장할 수는 있지만 모델은 `default` 만 본다.
   → 확인: 같은 Keeper·서비스에 두 계정으로 로그인해도 서로의 토큰을 덮지 않는다. 한 계정을 끊어도 다른 계정은 남는다.
2. **도구와 승인**: `account` 인자, 토큰 고르기, 인자 빼기, 승인 입력.
   → 확인: 가짜 MCP 전송이 받은 `Authorization` 머리가 고른 계정의 토큰이다. 원격 서버가 받은 인자에 `account` 가 없다. 한 계정의 「늘 허용」이 다른 계정 호출에 맞지 않는다.
   `default` 를 끊어 `work` 만 남아도 `default` 의 승인이 `work` 호출에 맞지 않는다. 승인 대기 중인 `default` 호출은 `work` 토큰으로 실행되지 않는다.
3. **운영자 앱을 계정별로**(§3.5): 서버의 앱 저장, 로그인 시작, client 기록, 갱신, 폐기, 서비스 목록의 `apps`. 층 2 와 고치는 곳이 겹치지 않아 main 위에 따로 낸다. 층 4 보다 먼저 병합한다.
   → 확인: `work` 앱이 있으면 `work` 로그인의 authorize URL 에 `work` 앱의 `client_id` 가 실린다. 없으면 `default` 앱의 것이 실린다. `work` 앱 파일이 읽히지 않으면 로그인이 멈춘다.
   `default` 앱으로 로그인한 `work` 는 `work` 앱을 넣은 뒤에도 갱신된다. 자기 앱으로 로그인한 `work` 는 `default` 앱을 바꿔도 갱신된다. 폐기도 기록된 앱의 `client_id` 로 보낸다.
4. **대시보드와 TUI**: 계정 칩, 계정 추가, 계정별 끊기, 계정별 앱 넣기.
   → 확인: vitest 와 브라우저에서 계정 둘 연결, 하나 끊기, `work` 에 앱 넣기.

바뀌는 파일은 OCaml 20여 개, 대시보드 TS 7~9개, 시험 4~6개로 어림한다.

## 5. 위험

- **계정 이름과 실제 계정이 어긋난다.** 운영자가 `work` 라고 이름 짓고 Google 화면에서 개인 계정을 고를 수 있다. masc 는 실제 계정(email)을 모른다. 이를 막으려면 `openid email` 범위를 더 받아 로그인한 계정을 읽어야 한다. 동의 화면이 하나 늘어서 이 RFC 에서는 하지 않는다. 운영자가 칩에서 이름을 보고 확인한다.
- **샌드박스에 토큰이 늘어난다.** Keeper 의 비밀 환경 변수와 파일은 모두 샌드박스 컨테이너에 들어간다(`lib/keeper/keeper_secret_projection.ml:930`, `--env-file` 과 `-v …:ro`). 신원 토큰은 서버만 쓰는데도 그렇다. 계정이 늘면 컨테이너 안 토큰도 늘어난다. 이 RFC 와 따로 다룰 일이다.
- **로그인 횟수.** Google 계정 셋에 서비스 셋(Gmail, Calendar, Drive)이면 로그인이 아홉 번이다. Personal 앱이면 앱 만들기도 계정마다 한 번씩, 세 번이다. 7일 만료가 없으므로 로그인과 앱 만들기 모두 처음 한 번뿐이다.

## 6. 나중에 볼 것

- Google 계정 하나를 한 번 로그인해서 서비스 여러 개에 붙이기. 토큰 하나가 여러 MCP 서버에 통하는지 Google 에서 확인해야 한다. RFC 8707 `resource` 인자가 토큰을 서버 하나에 묶기 때문이다.
- 로그인한 계정의 email 을 칩에 보이기(§5 첫 항목).

## 7. 정한 것

사용자가 12-14 에 권한 안대로 정했다.

1. 계정 이름은 영문 소문자·숫자·하이픈으로 받는다. 한글 표시 이름은 두지 않는다. 표시 이름을 두면 이름과 저장 위치를 잇는 기록이 하나 더 생긴다.
2. 첫 계정은 `default` 이고 지금 위치를 그대로 쓴다. 기존 연결은 다시 로그인하지 않는다.
3. Google 계정 여러 개는 계정마다 Personal 앱을 하나씩 만든다(사용자, 12-14). External 앱 하나에 Test users 를 넣으면 masc 코드는 덜 바뀐다. 하지만 계정·서비스마다 7일마다 다시 로그인해야 하고, 운영 상태로 바꾸면 Drive·Gmail 은 Google 검증을 받아야 한다(§1.5). Personal 앱은 계정마다 한 번 만들면 끝이다. Personal 프로젝트는 나중에 External 로 바꿀 수 없어서, 운영자가 앱을 만들기 전에 정했다.
