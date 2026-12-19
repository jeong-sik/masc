---
rfc: "slack-reaches-a-keeper-only-through-its-own-app"
title: "Slack 은 Keeper 자기 앱으로만 Keeper 에 닿는다"
status: Draft
created: 2026-12-18
updated: 2026-12-18
author: claude
supersedes: []
superseded_by: null
related: ["a-keeper-has-its-own-slack-app", "a-slack-app-is-one-keepers-agent", "the-whole-connector-name-list-is-the-operators-and-a-shared-app-keeper-names-only-its-own-channels", "a-slack-app-shows-the-scopes-it-lacks-and-learns-its-channel-names"]
---

# Slack 은 Keeper 자기 앱으로만 Keeper 에 닿는다

- 코드 기준: main `76dd99c6101`.
- **바뀌는 동작**: masc 는 Slack 공용 앱을 열지 않는다. Slack 은 Keeper 마다 깐 자기 앱으로만 Keeper 에 닿는다. 공용 앱 토큰, Slack 연결 행, Slack poll lane 은 코드와 문서에서 사라진다.
- 사용자 결정(2026-12-18): 공용 앱을 지운다. 2026-12-12 의 「공유 앱은 남긴다」(RFC a-keeper-has-its-own-slack-app §0)를 뒤집는다.

## 0. 요약

지금 masc 가 Slack 에 닿는 길은 둘이다.

1. **공용 앱**: 서버에 하나다. 「이 채널은 어느 Keeper 담당」이라는 연결 행을 보고 메시지를 Keeper 에게 나눈다.
2. **Keeper 앱**: Keeper 마다 하나다. 그 앱이 받은 메시지는 모두 그 Keeper 것이다.

이 서버의 Slack Keeper 둘은 모두 Keeper 앱으로 닿는다. 공용 앱 토큰은 파일에도 환경 변수에도 없다.
그런데도 두 길이 코드 곳곳에서 갈라진다.

- 꺼 둔 poll lane 이 시작할 때마다 `SLACK_BOT_TOKEN` 을 찾고 없다고 경고한다.
- 대시보드와 안내서는 「서버 환경에 `SLACK_BOT_TOKEN` 을 넣으라」고 한다. 공용 앱 토큰은 대시보드에서 저장한 파일(`shared_credentials.toml`)이 먼저다. 환경 변수는 그 파일이 없을 때 읽는 예비 길이다(#59126 이 남겼다).
- 채널 이름 규칙, 토큰 고르기, 손님 카드의 도달 판정이 모두 「공용 앱이면」 갈래를 따로 둔다.

이 RFC 는 공용 앱 길을 지운다. 남는 길은 Keeper 앱 하나다.

## 1. 지금 코드

| 무엇 | 어디 |
|---|---|
| 앱 종류 | `Slack_app.t = Shared \| Keeper_app` (`lib/gate/slack_app.mli:8`) |
| Keeper 가 닿는 길 | `Slack_app.keeper_route = Shared_rows \| Own_app` (`slack_app.mli:124`) |
| 공용 앱 토큰 | `Env_config_slack.app_token_opt`·`bot_token_opt`: 저장 파일, 없으면 `SLACK_APP_TOKEN`·`SLACK_BOT_TOKEN` (`lib/config/env_config_slack.ml:73-102`) |
| 공용 앱 토큰 저장 | `Server_connector_credentials` 의 Slack 몫, `<base>/.masc/connectors/slack/shared_credentials.toml` |
| gateway 갈래 | `gateway_app = Shared_gateway \| Keeper_gateway` (`lib/server/server_slack_in_process_gateway.ml:164`) |
| 연결 행으로 Keeper 고르기 | `Channel_gate_slack_state.resolve_keeper_result`, `resolve_session_keeper_result`, `chosen_keeper.Row_names_own_app_keeper` (`gateway:196-228`) |
| DM 연결 행 | `Channel_gate_slack_dm_binding` (`direct_messages.json`), `bind_direct_messages` 등 |
| 도달 판정 | `Channel_gate_slack_state.reach = Through_rows \| Through_own_app \| Unreachable` |
| 토큰 고르기 | `Slack_apps.route_token`, `token_for_chosen_route`(`Route_changed`), `await_delivery_token ~shared_target` |
| 앱 파일이 시작하지 않은 까닭 | `Slack_app.not_started.Rows_remain`, `refusal.Rows_unreadable` |
| poll lane | `lib/server/server_slack_poll_lane.ml`, `lib/slack_lane/`, runtime.toml `slack.poll_enabled`·`slack.poll_interval_sec` |
| 채널 이름 읽는 쪽 | `Keeper_slack_channel_names.reader = Own_app \| Shared_app_keeper` |
| 연결기 공통 틀 | `Channel_gate_connector.S` 는 상태와 연결 행(`bind`, `unbind`, `unbind_if_keeper`, `bound_channels`)을 한 묶음으로 요구한다. `snapshot` 에도 행 칸(`binding_read`, `target_rows`, `binding_store_path`, `audit_path`, `recent_audit`)이 있다 |
| 연결기 전체 시작 오류 | 공용 앱 자리에 저장된다(`channel_gate_slack_state.ml:135`). Keeper 앱 길이 다섯 곳에서 읽는다(`slack_apps.ml:97`, `:483-485`, `:524`, `server_routes_http_routes_channel_gate.ml:1361`, `channel_gate_slack_state.ml:391`) |
| 연결기 상태 값 | `gateway_state`, `workspace_id`, `last_ready`, 토큰 두 개의 있음 여부를 공용 앱 자리에서 읽는다(`channel_gate_slack_state.ml:329-334`). `available` 은 `shared_ready` 다(`:398`) |
| 연결 확인 | `server_connector_check.ml:14` 가 `slack` 을 공용 앱으로 보고 공용 토큰을 읽는다(`:124-133`) |
| Keeper 에게 주는 글 | `config/tools/keeper_surface_post.toml:57-58` 의 「shared-app Slack bindings」, `keeper_unified_prompt.ml:690-694` 가 그리는 `Gate_surface.Slack`(연결 행 채널과 DM) |

공용 앱 개념을 이름으로 부르는 파일은 CHANGELOG 를 빼고 110개 남짓이다. 서버 54, 시험 24, 대시보드 22, 문서 11, 스크립트 2 다(이름 스무 개 남짓으로 센 값).

## 2. 결정

### D1. Slack 앱은 Keeper 앱 하나뿐이다

- `Slack_app.t` 와 `keeper_route` 를 지운다. 앱을 가리킬 때는 Keeper 이름을 쓴다.
- 앱 파일이 없거나 시작하지 않은 Keeper 는 Slack 에 닿지 않는다. 도달 판정은 `Through_own_app { team_id } | Unreachable of unreachable` 이다. `unreachable` 에 「앱 파일이 없다」, 「앱 파일이 시작하지 않았다(까닭)」 를 더한다.
- `Rows_remain`, `Rows_unreadable` 은 지운다. 앱 파일을 막을 연결 행이 없다.
- 연결기 전체 시작 오류는 앱 자리가 아니라 연결기 자리에 둔다. 지금 공용 앱 자리에서 읽는 다섯 곳(§1)은 그 자리를 읽는다. 시작이 실패하면 Keeper 앱 저장과 토큰 읽기가 지금처럼 거절된다.
- 「같은 앱 id 가 공용 앱에도 있다」(`Same_app_as Shared`) 판정과 `claim_shared_hello`, `reset_shared_app` 을 지운다. Keeper 앱끼리의 같은 앱 id 판정은 남는다.

### D2. 공용 앱 토큰을 읽는 곳이 없다

- `Env_config_slack` 의 `app_token_opt`, `bot_token_opt`, `shared_credential_source`, `configure_shared_file_tokens` 를 지운다. 연결기의 켜짐·꺼짐(`[slack] enabled`)과 `ping_interval_sec` 은 남는다. runtime.toml 의 `slack.trigger_policy` 도 남는다. 모두 Keeper 앱에 쓰이기 때문이다.
- `Server_connector_credentials` 의 Slack 몫과 그 HTTP 경로, 대시보드 입력 칸을 지운다.
- `Channel_gate_slack_state.credentials`, `credential_error` 를 지운다.
- 남기는 것: Keeper 가 띄우는 프로그램의 환경에서 Slack 토큰을 지우는 장치. `runtime_codex_environment_projection.ml:48` 의 `SLACK_` 접두어 검사, `test_person_child_environment`, `scripts/harness/lib/server_bootstrap.sh`, 비밀값 시험 재료로 쓰는 `scripts/tests/test_coding_eval_boundary.py` 가 그것이다. 운영자 셸에 남은 토큰이 Keeper 로 새지 않게 막는 장치라서, masc 가 그 값을 읽는지와 상관이 없다.
- 남기는 것: Keeper 비밀값 가리기 목록의 `slack/shared_credentials.toml`. masc 는 이 파일을 읽지 않지만, 공용 앱을 쓰던 서버에는 실제 토큰이 든 채로 남는다. 셸을 쓰는 Keeper 가 그 토큰을 보지 못하게 계속 가린다.
- 「Keeper 앱은 환경 변수 토큰으로 넘어가지 않는다」를 변수 이름으로 시험하던 곳(`test_keeper_surface_post.ml`)은 지운다. 토큰을 고르는 타입에 환경 칸이 없어서 컴파일러가 막는다. `MASC_BASE_PATH` 를 지울 때(#60190)와 같은 판단이다.
- `Server_connector_check` 의 Slack 공용 앱 대상과 대시보드의 「공용 앱」 확인 칸을 지운다.

### D3. Slack 에는 연결 행이 없다

- Slack 의 채널 행, DM 행(`direct_messages.json`), 그 HTTP 경로와 대시보드 화면을 지운다.
- `Gate_connector_binding_request` 에서 `Slack_direct_messages` 갈래를 지운다. Slack 을 가리키는 bind 요청은 해석 단계에서 거절된다.
- `Channel_gate_connector.S` 를 둘로 나눈다.
  - 상태 틀(`STATUS`): `connector_id`, `display_name`, `channel`, 상태 `snapshot`, `status_json`, `connector_json`, `connected`. 상태 `snapshot` 에는 행 칸이 없다.
  - 행 틀(`ROWS`): 상태 틀을 포함하고, 행 읽기(`binding_read`, `target_rows`, 저장 경로, 감사 기록)와 `bind`, `unbind`, `unbind_if_keeper`, `bound_channels` 를 더한다.
  - 등록표는 둘이다. 모든 연결기는 상태 표(`register`, `find`, `all`)에 있다. 행이 있는 연결기만 행 표(`register_rows`, `find_rows`, `all_rows`)에도 있다. Discord·Telegram·iMessage 는 둘 다, Slack 은 상태 표에만 있다.
  - 상태만 읽는 곳(GraphQL, 연결 확인, 상태 경로 등 여덟 곳)은 그대로 상태 표를 읽는다. bind·unbind 경로와 `gate_surface` 의 행 순회만 행 표를 읽는다. 행 표에 없는 연결기의 bind 요청은 경로에서 거절된다. 요청을 해석할 때 연결기 이름 문자열로 따로 거르지 않는다.
  - GraphQL 의 `bindings` 는 행 표에 있는 연결기만 값이 있다. 행이 없는 연결기는 `null` 이다. 빈 행 목록으로 대신하지 않는다.
  - `gate_surface.ml:188` 의 Slack 이름 비교는 행 표가 대신하므로 지운다. `Gate_surface.Slack` 갈래와 그것을 그리는 `keeper_unified_prompt.ml:690-694` 도 지운다.
- 연결 행 저장소(`Channel_gate_binding_store`)는 남는다. 다른 연결기가 쓴다.
- Keeper 앱을 깔 때 그 Keeper 를 가리키던 공용 앱 행을 풀던 일(`unbind_shared_rows_for_keeper`)을 지운다.
- 남기는 것: Keeper 앱 DM 이 쓰는 `direct_messages_team_id`. 이름은 DM 행에서 왔지만 Keeper 앱 DM 도 채우고(`server_slack_in_process_gateway.ml:264-268`), 대기 중인 이어받기 JSON(`keeper_continuation_channel.ml:248`, `:577`)과 대기열 식별자(`keeper_event_queue_identity.ml:314`)에 저장된다. 지우면 이미 쌓인 대기열을 읽지 못한다.
- `Gate_connector_observability.Dropped_keeper_has_own_app` 과 `Slack_gateway_state.Keeper_has_own_app` 은 연결 행이 Keeper 앱 Keeper 를 가리킬 때만 쓰였다. 함께 지운다.

### D4. Slack poll lane 을 지운다

- `server_slack_poll_lane.ml(i)`, `lib/slack_lane/`, 시험, runtime.toml 의 `slack.poll_enabled`·`slack.poll_interval_sec` 와 그 스키마·대시보드·TUI 칸을 지운다.
- poll lane 은 공용 앱 토큰으로 연결 행의 채널을 모았다. 둘 다 없으면 할 일이 없다.

### D5. 토큰은 Keeper 앱 것 하나다

- `Slack_apps.bot_token_for ~keeper_name` 은 열린 Keeper 앱의 토큰만 준다.
- `route_token`, `token_for_chosen_route`, `chosen_route_error`, `await_delivery_token` 의 `~shared_target` 을 지운다. 고른 길과 토큰 사이에 다른 앱으로 넘어갈 길이 없다.
- `token_error` 의 `Shared_token_unset`, `Shared_route_missing`, `Shared_route_unreadable` 을 지운다.

### D6. 이름과 도달 판정은 Keeper 앱 기준이다

- `Keeper_slack_channel_names.reader` 는 Keeper 이름 하나가 된다. 「받은 채널」 기억과 연결 행 확인을 지운다.
- `Slack_apps.workspace_id_for`, `connected_for_keeper`, `bot_of_another_app`, `open_workspace_ids` 에서 공용 앱 몫을 지운다.
- 운영자 이름 저장소(`Keeper_connector_names`)는 남는다. 공용 앱이 `Server` 범위로 쓰던 이름만 사라진다.
- 연결기 상태 값은 Keeper 앱에서 모은다. 연결됨은 「열린 Keeper 앱 가운데 소켓이 붙은 것이 있다」, 워크스페이스는 열린 Keeper 앱들의 워크스페이스 목록이다. 공용 앱 하나에서 읽던 `last_ready` 와 토큰 있음 칸(`app_token_present`, `bot_token_present`)은 지운다. Keeper 앱마다의 값은 이미 앱 목록에 있다.
- 손님 카드(`reach`)는 Keeper 앱 하나만 본다. 이 RFC 보다 먼저 병합되면, 공용 앱 갈래는 이 RFC 의 서버 층이 같이 지운다.

### D7. 화면과 문서

- 대시보드: 공용 앱 토큰 칸, Slack 연결 행 화면, 연결기 상태의 공용 앱 줄, 「서버 환경에 넣으라」 안내를 지운다.
- GraphQL `schema.graphql` 과 생성 파일, TUI 런타임 화면에서 공용 앱 칸을 지운다.
- 안내서와 매뉴얼(`docs/CONNECTOR-CONFIG-SCHEMA.md`, `docs/guides/slack-keeper-app.ko.md`, `docs/KEEPER-IDENTITY-MANUAL(.ko).md`, `docs/KEEPER-USER-MANUAL.md`)은 Keeper 앱만 설명한다.
- RFC 문서:
  - RFC the-whole-connector-name-list-is-the-operators-and-a-shared-app-keeper-names-only-its-own-channels 는 남긴다. 그 D1(이름 목록은 운영자만 읽는다)은 공용 앱과 상관없고 코드 다섯 곳이 인용한다. 공용 앱 Keeper 를 다루는 절만 지운다.
  - RFC a-keeper-has-its-own-slack-app 은 공용 앱 절을 지우고 Keeper 앱 절만 남긴다.
  - 공용 앱을 한두 줄 언급한 RFC 는 그 줄을 고친다.
- 이 RFC 도 구현과 운영 확인이 끝나면 지운다. masc 가 구현을 마친 RFC 를 지우는 방식(#58451, #60190)을 따른다.

## 3. 운영자에게 생기는 일

- 공용 앱으로 Slack 을 쓰던 서버는 이 변경 뒤 Slack 에 닿지 않는다. Keeper 마다 Slack 앱을 깔고 앱 파일을 저장해야 한다(`docs/guides/slack-keeper-app.ko.md`).
- `<base>/.masc/connectors/slack/` 아래의 `shared_credentials.toml`, Slack 연결 행 파일, `direct_messages.json` 은 읽지 않는다. masc 는 지우지 않는다. 운영자가 지운다.
- `binding_audit.jsonl` 도 같은 폴더에 남는다.
- 공용 앱으로 받은 손님 대기열 줄(`slack-guests/inbox.jsonl`)이 있는 Keeper 는 그 대기열을 열지 못한다. 공용 앱으로 시작한 fork 기록(`keeper-forks.sqlite3`)도 그 Keeper 에서 읽지 못한다. 옛 형식을 읽는 코드는 만들지 않으므로, 업그레이드 전에 운영자가 손님 대기열 파일을 비우고, fork 는 그 행만 지운다(안내서 「공용 앱을 쓰던 서버」).
- 이미 대기열에 있는, 공용 앱 연결 행으로 온 대화의 답은 보낼 길이 없어 「닿지 않음」으로 끝난다. Keeper 앱 토큰으로 대신 보내지 않는다.
- runtime.toml 에 남은 `slack.poll_enabled`·`slack.poll_interval_sec` 줄은 읽지 않는다. 대시보드 설정 화면은 이 줄을 모르는 키로 보여 준다.
- `GET /api/v1/gate/connector/status?name=slack` 의 `status`·`connected` 는 공용 앱이 아니라 Keeper 앱들을 말한다.
- 옛 파일을 찾아 알리는 코드나 옮기는 코드는 만들지 않는다. CHANGELOG 와 changelog 조각에 적는다.

## 4. 하지 않는 것

- Discord·Telegram·iMessage 의 환경 변수 예비 길. 같은 모양이지만 그 연결기들은 연결 행을 쓰고, 공용 봇이 유일한 길이다. 따로 정한다.
- Keeper 앱 쪽의 다른 지적(손님 코드 취소, 긴 답 나누기 등). 이 RFC 는 지우기만 한다.

## 5. 층

| 층 | 내용 | 확인 |
|---|---|---|
| 0 | 이 RFC | `rfc-generate-index --check` |
| 1 | 서버: D1~D6, 시험 | 바뀐 시험 파일마다 `dune runtest --root . test/<파일>.ml`, CI `type-check` |
| 2 | GraphQL·대시보드·TUI: D7 의 화면 몫 | `tsc`, `oxlint`, 바뀐 vitest, CI `dashboard` |
| 3 | 문서와 RFC 정리: D7 의 문서 몫 | `rfc-generate-index --check`, 남은 이름 검사 |

층 1 이 GraphQL 필드를 지워야 컴파일되면 그 필드와 생성 파일은 층 1 에 넣는다.

## 6. 끝났다고 보는 기준

- 저장소에서 아래 이름이 CHANGELOG, changelog 조각, D2 의 환경 지우기 목록에만 남는다.
  - `SLACK_APP_TOKEN`, `SLACK_BOT_TOKEN`, `shared_credentials`, `Shared_rows`, `Through_rows`, `Shared_app_keeper`, `Slack_app.Shared`, `Server_slack_poll_lane`, `Slack_lane`, `poll_enabled`(Slack), `Channel_gate_slack_dm_binding`, `Route_changed`.
  - `Slack_app_shared`, `Slack_app_rows_remain`, `remaining_channels`, `remaining_direct_messages`, `Direct_messages_target`, `Channel_and_direct_messages_rows`, `Dropped_keeper_has_own_app`, `Keeper_has_own_app`, `app_token_present`, GraphQL `CHANNEL_AND_DIRECT_MESSAGES`·`directMessages`, Slack 의 `credential_source`.
- 시험:
  - 앱 파일이 없는 Keeper 의 도달 판정은 「앱 파일이 없다」 다.
  - Slack 을 가리키는 bind 요청은 해석 단계에서 거절된다.
  - Slack 연결기 상태 JSON 에 공용 앱 칸이 없다.
  - 연결기 시작이 실패하면 Keeper 앱 저장과 토큰 읽기가 거절된다(공용 앱 자리 없이).
  - 저장된 Keeper 앱 DM 이어받기(`direct_messages_team_id` 가 있는 것)를 그대로 읽는다.
  - Keeper 앱이 받은 메시지는 그 Keeper 에게 간다(기존 시험 유지).
- 운영 서버에서 재시작 뒤 Slack Keeper 둘이 열리고, 시작 기록에 poll lane 과 공용 앱 줄이 없다.
