---
rfc: "a-keeper-has-its-own-slack-app"
title: "Keeper 마다 자기 Slack 앱을 둔다"
status: Draft
created: 2026-12-12
updated: 2026-12-12
author: claude
related: ["a-slack-app-is-one-keepers-agent"]
---

# RFC: Keeper 마다 자기 Slack 앱을 둔다

지금 masc 서버 하나에는 Slack 앱 하나만 붙는다.
토큰은 서버 환경의 `SLACK_APP_TOKEN`·`SLACK_BOT_TOKEN` 한 쌍이다.
여러 Keeper 는 채널 연결 행과 DM 연결 행으로 그 앱 하나를 나눠 쓴다.
그래서 Slack 화면에는 앱 이름과 아바타가 하나뿐이다.
사람은 지금 어느 Keeper 와 말하는지 답의 내용으로만 안다.
DM 연결 행은 워크스페이스마다 하나라서, 한 워크스페이스에서 DM 을 받는 Keeper 도 하나뿐이다.

이 RFC 는 Keeper 마다 자기 Slack 앱을 붙이는 길을 정한다.
지금의 공유 앱과 연결 행은 그대로 둔다.

- 사용자 결정(12-12): 앱 하나가 Keeper 하나다. 공유 앱은 남긴다. Keeper 앱 토큰은 서버만 읽는 파일에 둔다.
- 근거 기준: 코드는 main `4516df987ac` 에서 읽었다.
- Slack 문서는 2026-12-12 에 docs.slack.dev 에서 읽었다. 출처는 §1 표에 있다.
- 층 0 실측(2026-12-12): 시험 워크스페이스에 시험 앱 둘을 깔고, scratch probe 한 프로세스로 두 앱의 이벤트를 349초 동안 받았다. 결과는 §1 과 §6 에 있다.
- 앞선 RFC: [Slack 앱 하나가 Keeper 하나의 에이전트가 된다](RFC-a-slack-app-is-one-keepers-agent.md). 스트리밍, 작업 카드, 피드백 버튼, DM 행은 그 RFC 를 따르고 모두 main 에 있다.

## 0. 요약

- Keeper 앱 토큰은 서버만 읽는 파일 `<base>/.masc/connectors/slack/apps/<keeper>.toml` 에 둔다.
- 서버는 시작할 때 Keeper 마다 `keeper_route` 를 정한다. 공유 앱 연결 행으로 닿거나, 자기 앱으로 닿는다. 앱 파일이 있어도 띄우기 전에 걸리면(행이 남았다, 파일이 틀렸다, 같은 토큰이 또 있다) 공유 앱 연결 행으로 닿는다. 띄운 뒤 Slack 이 거절하면 그 Keeper 는 Slack 에 닿지 않는다. 이벤트를 받는 게이트웨이, 쓰는 토큰, 닿는 곳이 모두 이 값 하나를 본다.
- 공유 앱 하나와 Keeper 앱마다 Socket Mode 연결을 하나씩 연다.
- Keeper 앱이 받은 이벤트는 연결 행을 보지 않고 그 Keeper 에게 간다.
- 자기 앱이 있는 Keeper 는 그 앱이 멤버인 곳에 닿는다. 멤버인지는 Slack 이 가린다.
- 채널의 스레드 답은 그 Keeper 가 이미 들어간 스레드일 때만 턴이 된다. 들어갔는지는 Keeper 의 주의 기록에서 다시 만든다. 공유 앱도 같다. 턴이 아닌 답도 주변 메시지로 Keeper 를 깨운다.
- continuation 과 연결 행의 저장 모양은 바뀌지 않는다. fresh state 가 필요 없다.

## 1. Slack 쪽 약속

| 약속 | 출처 |
|---|---|
| 앱 하나는 Socket Mode 연결을 10개까지 연다. 연결이 여럿이면 이벤트는 아무 연결로나 온다 | [using-socket-mode](https://docs.slack.dev/apis/events-api/using-socket-mode) |
| 연결은 몇 시간마다 새로 고쳐진다. `disconnect` 의 이유는 `warning`, `refresh_requested`, `link_disabled` 다 | 같은 문서 |
| `apps.connections.open` 은 앱 수준 토큰(`xapp-`)을 헤더로 받는다. 한도는 Tier 3(분당 50번 넘게)이다 | [apps.connections.open](https://docs.slack.dev/reference/methods/apps.connections.open) |
| 앱 수준 토큰은 기본으로 만료되지 않는다. 회전을 켜면 12시간마다 바뀐다 | [tokens](https://docs.slack.dev/authentication/tokens) |
| `apps.manifest.create` 는 앱을 만들고, `generate_app_token` 이면 `xapp-` 토큰도 준다. 응답에 봇 토큰(`xoxb-`)은 없고 설치 주소(`oauth_authorize_url`)만 있다 | [apps.manifest.create](https://docs.slack.dev/reference/methods/apps.manifest.create) |
| `bots.info` 응답에는 `app_id` 가 있다. `bot` 인자는 bot id 다. scope 는 `users:read` 다 | [bots.info](https://docs.slack.dev/reference/methods/bots.info) |
| 새 앱은 멤버가 아닌 공개 채널에 글을 쓸 수 없다. `chat:write.public` 을 받으면 쓸 수 있다 | [chat.postMessage](https://docs.slack.dev/reference/methods/chat.postMessage), [chat:write.public](https://docs.slack.dev/reference/scopes/chat.write.public) |
| 들어가지 않은 채널에 쓰면 `not_in_channel`, 그 사람과 DM 할 권한이 없으면 `channel_not_found` 로 거절된다 | [chat.postMessage](https://docs.slack.dev/reference/methods/chat.postMessage) |
| `im:write` 는 사람과 DM 을 새로 연다(`conversations.open`) | [im:write](https://docs.slack.dev/reference/scopes/im.write) |
| 한 워크스페이스에 에이전트 앱이 여럿일 때 사람이 고르는 법과 개수 한도는 문서에 없다 | [developing-agents](https://docs.slack.dev/ai/developing-agents) |
| `auth.test` 응답에는 앱 id 가 없다. 키는 `bot_id`, `is_enterprise_install`, `ok`, `team`, `team_id`, `url`, `user`, `user_id` 다 | 층 0 실측 |
| 앱 수준 토큰의 앱 id 는 Socket Mode `hello` 의 `connection_info.app_id` 에 온다. 첫 연결에서 `hello` 는 첫 봉투였다 | 층 0 실측 |
| 앱 멘션(`app_mention`)은 멘션된 앱에만 온다. 앱의 DM 은 그 앱에만 온다 | 층 0 실측 |
| 채널 메시지(`message.channels`)는 그 채널의 앱 모두에게 온다. 다른 앱의 봇이 쓴 글도 온다 | 층 0 실측 |
| 스레드 답 이벤트에는 `parent_user_id` 가 온다. 스레드 첫 글을 쓴 사람이나 봇의 user id 다 | 층 0 실측 |
| 봇이 스레드에 쓴 답은 `thread_ts`·`parent_user_id` 를 단 `message` 로 돌아온다. 스트림 갱신은 `message_changed` 로 온다. 에이전트가 답한 스레드의 첫 글도 `agent_session` 이 붙은 `message_changed` 로 다시 온다 | 층 0 실측 |

화면(층 0 실측)

- 「Agents & tools」의 「All agents」에 설치한 에이전트 앱이 한 줄씩 보인다. 줄마다 설명과 "Active in N channels and DMs" 가 있다.
- 입력창에서 `@` 를 치면 두 앱이 `AGENT` 표시와 함께 뜬다.
- 사람은 앱의 DM 을 열거나 채널에서 앱을 멘션해서 에이전트를 고른다.
- 최근 에이전트 대화 목록에는 두 앱의 대화가 앱 아바타와 함께 섞여 보인다.

§1 표의 첫 줄이 이 설계의 제약 하나를 만든다.
같은 앱을 두 게이트웨이가 열면 Slack 은 이벤트를 두 연결에 아무렇게나 나눠 보낸다.
두 게이트웨이가 다른 Keeper 로 보낸다면 메시지 일부가 엉뚱한 Keeper 에게 간다(§3.3).

## 2. 지금 모양

토큰과 게이트웨이

- 토큰은 `Env_config_slack` 이 고정 이름의 환경 변수 둘에서 읽는다(`lib/config/env_config_slack.ml:29-41`).
- 게이트웨이는 프로세스에 하나다. 주석이 "One gateway per process (single app token)" 라고 적는다(`lib/gate/slack_socket_client.ml:53-57`).
- 서버는 시작할 때 게이트웨이와 폴링(`slack.poll_enabled`)을 한 번씩 연다(`lib/server/server_runtime_bootstrap.ml:1879`, `:1883`).
- 게이트웨이의 `start` 가 전역 값을 고친다. 시작 오류, `Connector_trigger_params.set_slack_configured`, workspace id 비우기, `auth.test` 뒤의 준비 기록이다(`lib/server/server_slack_in_process_gateway.ml:911-990`). `auth.test` 가 실패하면 봇 user id 없이 연다(`:985-990`).
- 앱마다 달라야 할 값이 전역에 있다.
  - 연결 상태: `lib/gate/slack_socket_client.ml:58`
  - 준비 시각, workspace id, 시작 오류: `lib/gate/channel_gate_slack_state.ml:131-133`
  - workspace id 는 시작할 때(`server_slack_in_process_gateway.ml:975`)와 이벤트마다(`:326`, `:853`) 쓴다.
  - 전역 workspace id 를 읽는 곳: `keeper_surface_post` 가 team id 를 모를 때 대신 쓰는 값(`lib/keeper/keeper_tool_in_process_runtime.ml:1610`), 커넥터 이름 목록(`lib/server/server_routes_http_routes_channel_gate.ml:340`)
- 상태 기계의 `hello` 봉투에는 내용이 없었다. `hello` 를 받으면 `Connected` 로 간다. `Failed` 상태는 있었지만 그리로 가는 입력이 없었다. 층 3a 의 둘째 조각이 `hello` 에 앱 id 를 싣고, `Failed` 로 가는 두 입력(거절된 `apps.connections.open`, `Identity_rejected`)을 더했다.
- 소켓은 봉투를 미리 읽어 64칸 우편함에 쌓는다(`lib/gate/slack_socket_client.ml:179`). 정책은 step 마다 지금 값을 읽지만(`step_with_current_policy`, `:145`), 봇 user id 는 `run` 이 시작할 때 한 번 잡는다.

토큰을 Keeper 와 상관없이 고르는 곳

- 답 스트림과 세션 상태: `lib/server/server_routes_http_keeper_stream.ml:3255`
- `keeper_surface_post`: `lib/keeper/keeper_tool_in_process_runtime.ml:1854`. 오류 문구 `:1861` 이 `SLACK_BOT_TOKEN` 을 적는다.
- `Channel_gate_slack_state` 의 `send_message`, `edit_message`, `add_reaction` 은 토큰을 스스로 읽는다(`lib/gate/channel_gate_slack_state.ml:443-482`). 반응 도구(`keeper_tool_in_process_runtime.ml:2085`), 게이트웨이의 알림(`server_slack_in_process_gateway.ml:459`)과 답 보내기(`:494`)가 이 길을 쓴다.
- 게이트웨이 안의 `conversations.info`(`:397`, `:838`)와 `auth.test`·`users.info`(`:952`)
- 폴링: `lib/server/server_slack_poll_lane.ml:358`

받는 쪽에서 Keeper 를 고르는 곳(모두 연결 행을 본다)

- 메시지와 멘션: `submit_event`(`server_slack_in_process_gateway.ml:697`, 행 읽기 `:706`)
- 주변 메시지: `handle_ambient`(`:811`, 행 읽기 `:815`), 주변으로 먼저 받은 메시지를 턴으로 되살리는 `recover_triggered`(`:881`)
- 에이전트 패널의 멈춤: `stop_agent_session`(`:674`)
- 피드백 버튼: `:781`

Keeper 가 닿는 곳을 정하는 곳(모두 연결 행을 본다)

- 도구가 읽는 연결 목록: 읽기 도구(`keeper_tool_in_process_runtime.ml:1251-1256`), 글 쓰기 도구(`handle_surface_post_with_outcome`, `:2412-2420`), 반응 도구(`slack_reaction_channel`, `:1961-1965`)
- 글 쓰기: 연결 행이 없으면 거절한다(`lib/keeper/keeper_surface_post.ml:627-638`). DM 은 이 턴의 DM 이고 DM 행이 아직 그 Keeper 를 가리킬 때만 쓴다(`:35-40`).
- 읽기: 그 Keeper 의 chat store 에서 Slack 줄을 읽는다. 연결 행이 없으면 `Unbound_connector` 다(`lib/keeper/keeper_surface_read.ml:170-178`).
- 프롬프트의 Connected Surfaces: 연결 행으로 만들고, `alive` 는 공유 연결 하나에서 읽는다(`lib/gate/gate_surface.ml:135-150`, `:142`).
- 답 스트림은 continuation 의 `direct_messages_team_id` 가 있으면 DM 스트림, 없으면 채널 스트림을 연다(`lib/keeper/keeper_chat_slack.ml:1364-1369`, 부르는 곳 `server_routes_http_keeper_stream.ml:3264`).

그 밖

- 봇이 쓴 메시지는 두 곳에서 버린다. 정책을 못 넘은 봇 글은 상태 기계가 버린다(`slack_gateway_state.ml:268-280`). 정책을 넘은 봇 글은 게이트웨이가 버린다(`server_slack_in_process_gateway.ml:518-525`).
- 멘션은 원문에서 문자열 `<@봇 user id>` 를 찾아 가린다(`slack_gateway_state.ml:428-431`). 그 앱 자기 봇만 보고, 이름을 단 꼴 `<@U…|label>` 은 놓친다. 그 꼴은 이름 바꾸기 쪽만 안다(`lib/gate/slack_user_directory.mli:74`).
- 연결 행이 지운 Keeper 를 가리키면 받기 거절이 된다(`server_slack_in_process_gateway.ml:649-652`).
- 글 쓰기 도구는 채널 이름을 연결된 채널 안에서만 id 로 바꾼다(`keeper_surface_post.ml:54-62`).
- `Mention_or_thread`(기본값)는 채널의 모든 스레드 답을 턴으로 친다(`slack_gateway_state.ml:209-211`). 지금까지는 채널마다 Keeper 가 하나라서 문제가 없었다.
- 채널 메시지는 앱이 `message.channels` 를 구독할 때만 온다. 문서의 설정 순서에는 이 구독이 없다(`docs/CONNECTOR-CONFIG-SCHEMA.md:322-323`). 그 설정으로는 스레드 답도 주변 메시지도 오지 않는다.
- 주변 메시지도 Keeper 를 깨운다. 주의 기록과 chat store 에 적고, 급하지 않은(`Low`) 자극으로 Keeper 큐에 넣는다(`server_slack_in_process_gateway.ml:287-308`, `lib/server/server_connector_attention_delivery.ml:1-8`). 턴과 다른 점은 답을 스레드로 바로 흘려보내지 않는다는 것이다. Keeper 가 보고 답할지 고른다.
- `keeper_surface_post` 로 쓴 글은 chat store 에 남지 않는다.
- 답 스트림은 작업 카드부터 열고 답 글은 `stopStream` 에서 붙인다(`lib/keeper/keeper_chat_slack.ml:831-836`, `:1043-1048`). 그래서 끝난 답 글은 다른 앱에 `message_changed` 로만 간다(§1). 상태 기계는 `message_changed` 를 버린다(`slack_gateway_state.ml:464`).
- 같은 메시지가 주변 메시지로 먼저 들어오면, 나중에 온 멘션도 주변 메시지로 끝난다(`server_slack_in_process_gateway.ml:730-735`). 주의 기록의 키가 채널과 ts 뿐이다(`:197`).
- 주의 기록은 Keeper 마다 append-only 파일이다. 줄마다 Slack 채널, `thread_ts`, 받은 길(`metadata.route`)이 있다(`server_slack_in_process_gateway.ml:200-237`). 받은 길은 `original_route` 가 `Triggered_route`·`Ambient_route` 둘로 읽고, 다른 값은 거절한다(`:25-29`).
- REST 를 부르는 쪽(`Slack_rest_client`, `Keeper_chat_slack`)은 이미 토큰을 인자로 받는다.
- REST 오류는 `Network | Http_status | Slack_api | Other` 다(`lib/gate/slack_rest_client.mli:12-16`). Slack 이 HTTP 200 에 `ok:false` 로 돌려준 일시 오류도 `Slack_api` 에 든다. `apps.connections.open` 은 문자열 오류를 돌려준다(`lib/gate/slack_socket_client.ml:101-133`).
- 연결 행을 쓰는 함수는 채널 `bind`(`lib/gate/channel_gate_slack_state.ml:316`)와 DM `bind`(`lib/gate/channel_gate_slack_dm_binding.ml:114`, 부르는 곳 `channel_gate_slack_state.ml:402`)다.
- 트리거 정책 설명 하나를 Discord 와 Slack 이 같이 쓴다(`lib/gate/connector_trigger_params.ml:74-77`, 쓰는 곳 `:87`, `:98`).
- 서버만 읽는 Keeper 별 자격 파일의 앞선 예가 있다. `ssh/redaction/<keeper>.token` 이다(`lib/keeper/keeper_secret_redaction.ml:54-60`).

## 3. 설계

### 3.1 토큰은 서버만 읽는 파일에 둔다

```toml
# <base>/.masc/connectors/slack/apps/sangsu.toml  (권한 600)
app_token = "xapp-…"
bot_token = "xoxb-…"
```

- 서버는 Keeper 선언을 하나씩 돌며 `<safe_filename keeper>.toml` 을 찾는다. `ssh/redaction` 과 같은 이름 규칙이다(`keeper_secret_redaction.ml:59`).
  - 어느 Keeper 와도 맞지 않는 파일은 시작 오류에 이름을 적는다.
- 두 키는 함께 있어야 한다.
- 서버는 시작할 때 한 번 읽는다. 앱을 붙이거나 떼거나 토큰을 바꾸려면 서버를 다시 켠다. 공유 봇 토큰은 부를 때마다 다시 읽는다(`docs/CONNECTOR-CONFIG-SCHEMA.md:283`).
- 파일은 운영자가 손으로 쓴다. 이 RFC 는 쓰는 도구, REST, 대시보드 화면을 만들지 않는다.
- 권한이 600 이 아니어도 거절하지 않는다. 기능은 그대로 돌고, 같은 OS 사용자의 Keeper 가 읽는 위험(아래)은 권한으로 막히지 않는다.
- 환경 변수에 두지 않는 이유
  - ACP 런타임(Antigravity, Kimi, Vibe, Muse, Grok)은 서버 환경 전체를 Keeper 프로세스에 넘긴다. 빼는 목록에 든 이름만 뺀다(`lib/runtime/runtime_acp_client.ml:2078-2099`, `:3557`).
  - 그래서 환경에 둔 봇 토큰은 ACP Keeper 가 읽고, 다른 Keeper 이름으로 Slack 에 쓸 수 있다.
- Keeper 비밀 폴더(`secrets/<keeper>/env`)에 두지 않는 이유: 그 값은 Keeper 프로세스 환경에 들어간다(`lib/keeper/keeper_secret_projection.mli:28-49`).
- 남는 위험: 서버와 같은 OS 사용자로 셸을 쓰는 Keeper 는 이 파일을 읽을 수 있다. masc 의 다른 비밀 파일(`credentials.toml`, `secrets/`)과 같은 수준이다.
  - 모든 Keeper 의 비밀 가림 목록에 이 폴더의 파일을 더한다. 가림 목록은 이미 추가 파일을 받는다(`additional_secret_files`, `lib/keeper/keeper_secret_redaction.ml:192-205`).
- runtime.toml 의 `[slack] enabled = false` 이거나 `[slack]` 설정이 틀리면(`Invalid_configuration`, `server_slack_connector_config.ml:35-38`) 공유 앱도 Keeper 앱도 열지 않는다. 앱 파일을 읽지 않고 앱 표도 만들지 않는다. 모든 Keeper 는 `Shared_rows` 로 남고, 지금처럼 Slack 이 꺼진 상태로 보인다.

### 3.2 앱과 Keeper 를 값으로 부른다

- 둘 곳: 모두 `masc_gate` 라이브러리(`lib/gate`)다.
  - 아래 타입은 `lib/gate/slack_app.ml` 에 둔다. 상태 기계(`slack_gateway_state`), REST 오류(`slack_rest_client`), 연결 행 저장소(`channel_gate_binding_store`)와 같은 층이다. 그래서 상태 기계의 `Failed` 가 `close_reason` 을 실을 수 있다. `lib/gate/dune` 의 `modules` 목록에 더한다.
  - 앱 표, `bot_token_for`(§3.8), 앱 파일 폴더 경로 함수는 `lib/gate/slack_apps.ml` 에 둔다. 앱 표는 상태 기계의 연결 상태를 담는다. 그래서 `slack_app.ml` 에 두면 `slack_gateway_state` → `slack_app` 과 고리가 생긴다. `slack_apps` 는 `slack_gateway_state` 위, `slack_socket_client` 아래 층이다.
  - `reach`·`of_keeper`(§3.6)는 `channel_gate_slack_state` 에 둔다. 연결 행 저장소가 거기 있다(`channel_gate_slack_state.ml:43`, `:59`). `slack_app.ml` 에 두면 `channel_gate_slack_state` → `slack_socket_client` → `slack_gateway_state` → `slack_app` 과 고리가 생긴다.
  - 부르는 쪽은 `masc`(`lib/keeper` 의 도구)와 `masc_gate`(`Gate_surface`, `channel_gate_slack_state`, `slack_socket_client`)다. 그 위의 `masc_server` 에 두면 부를 수 없다(`lib/dune:303`, `lib/server/dune:198`).
  - 앱 파일 읽기(§3.1)는 `lib/server` 가 한다. `masc_gate` 에는 TOML 라이브러리(otoml)가 없다. 서버는 Keeper 선언(`masc.keeper_registry`, `lib/server/dune:144`)을 이미 보고 있어 앱 파일 이름을 Keeper 와 맞출 수 있다. 읽은 값으로 앱 표를 채운다.
  - 앱마다의 fiber(`lib/server`)가 앱 상태를 쓴다. `Verifying` 에서 `Open` 이나 `Closed` 로 바꾼다. 가림 목록(`lib/keeper`)과 서버는 같은 폴더 경로 함수를 쓴다.

```ocaml
type slack_app =
  | Shared
      (** 서버 환경의 SLACK_APP_TOKEN·SLACK_BOT_TOKEN. 연결 행으로 Keeper 를 고른다. *)
  | Keeper_app of { keeper_name : string }
      (** connectors/slack/apps/<keeper>.toml. 그 Keeper 만 받는다. *)

(** Keeper 이름마다 서버를 켤 때 정하고, 서버가 도는 동안 그 이름에 붙어 있다.
    정한 값이 없는 이름은 [Shared_rows] 다. 앱 파일이 없는 Keeper 와 실행 중에
    새 이름으로 만든 Keeper 가 그렇다. 지웠다가 같은 이름으로 다시 만든 Keeper 는
    서버를 켤 때 그 이름에 정한 값을 그대로 받는다. *)
type keeper_route =
  | Shared_rows  (** 공유 앱 연결 행으로 닿는다 *)
  | Own_app      (** 자기 앱 게이트웨이가 돈다 *)

(** 앱 파일마다 서버를 켤 때 정한다. *)
type keeper_app_entry =
  | Not_started of not_started  (** Keeper 는 [Shared_rows] *)
  | Started of keeper_app_state  (** Keeper 는 [Own_app] *)

and not_started =
  | Rows_remain of { channels : string list; direct_messages : string list }
      (** 공유 앱 행이 그 Keeper 를 가리켜 띄우지 않았다(§3.7) *)
  | Refused of refusal

and refusal =
  | Invalid_file of string  (** 읽지 못했거나 TOML 이 아니다. 값은 읽기 오류 *)
  | Missing_token of token_kind
  | Same_token_as of slack_app
  | Rows_unreadable of Channel_gate_binding_store.binding_store_error
      (** 연결 행 파일을 읽지 못해 행이 그 Keeper 를 가리키는지 모른다(§3.7) *)

and token_kind = App_token | Bot_token

and keeper_app_state =
  | Verifying
      (** auth.test, bots.info, hello 를 기다린다. 일시 실패면 다시 시도하는 중이다 *)
  | Open of { bot : bot_identity; connected : bool }
  | Closed of close_reason

and close_reason =
  | Rejected of slack_call_error  (** 다시 시도하지 않는 Slack 오류(§3.3) *)
  | Identity of identity_rejection

(** 앱을 여는 길(auth.test, bots.info, apps.connections.open)의 오류.
    Slack_rest_client.error 와 따로 둔다. 그 타입의 다른 호출처는 바꾸지 않는다. *)
and slack_call_error =
  | Network of string  (** 다시 시도 *)
  | Rate_limited  (** HTTP 429. 연결과 같은 backoff 로 다시 시도 *)
  | Server_error of int  (** HTTP 5xx. 다시 시도 *)
  | Http_status of { code : int; body : string }  (** 그 밖의 HTTP 상태. 닫기. 본문은 로그에 싣는다 *)
  | Slack_api of slack_api_error  (** ok=false *)
  | Malformed_response of string  (** JSON 이 아니거나 필요한 칸(url 등)이 없다. 닫기 *)

and slack_api_error = private  (* 갈래와 이름은 늘 slack_api_error_of_string 이 만든다 *)
  | Auth_rejected of string  (** 닫기. 값은 Slack 이 보낸 오류 이름 *)
  | Missing_scope  (** 닫기 *)
  | Transient of string  (** 다시 시도. 값은 Slack 이 보낸 오류 이름 *)
  | Unknown of string  (** 목록에 없는 오류 이름. 닫기 *)

(** hello 의 앱 id 로 걸린 것만 담는다. 상태 기계 입력 [Identity_rejected] 가 싣는다. *)
and identity_rejection =
  | App_id_mismatch  (** 앱 수준 토큰과 봇 토큰이 다른 앱이다 *)
  | Same_app_as of slack_app
  | Hello_without_app_id  (** Keeper 앱의 hello 에 connection_info.app_id 가 없다 *)

and bot_identity = {
  bot_user_id : string;
  team_id : string;
  bot_app_id : string;
  bot_name : string option;  (** bots.info 의 bot.name. 화면에 보일 이름 *)
  team_name : string option;  (** auth.test 의 team. 화면에 보일 이름 *)
}

(** 공유 앱은 bots.info 를 부르지 않는다. 공유 앱 설정 문서의 scope 에 users:read 가 없다. *)
type shared_state = {
  bot_user_id : string option;  (** auth.test *)
  team_id : string option;  (** auth.test *)
  socket_app_id : string option;  (** hello 의 connection_info.app_id *)
  connected : bool;
}
```

- 게이트웨이, 상태, 토큰 고르기, Keeper 고르기는 이 값을 받는다. 문자열로 앱을 가리지 않는다.
- 이벤트를 받는 쪽과 쓰는 쪽은 같은 값을 본다. 그래서 Keeper 가 받은 앱과 답하는 앱이 어긋나지 않는다.
- 공유 앱 설정 문서의 scope(`docs/CONNECTOR-CONFIG-SCHEMA.md:322`)에는 `users:read` 가 없다. 공유 앱이 지금 부르는 `users.info`(`server_slack_in_process_gateway.ml:966`)도 이 scope 가 필요하니 문서의 빈칸이다. 층 1 에서 문서에 더한다. 이미 깐 공유 앱에는 없을 수 있으므로 공유 앱은 `bots.info` 에 기대지 않는다.
- "다른 열린 앱" 은 `Open` 인 Keeper 앱과, 봇 user id 를 아는 공유 앱이다.
- 띄우기 전에 걸린 Keeper 는 공유 앱 연결 행으로 닿는다. 행이 있으면 지금처럼 일하고, 행이 없으면 Slack 에 닿지 않는다. 띄우지 못한 이유는 상태 줄(§3.9)과 Slack 도구 오류에 함께 보인다.

| Keeper | 이벤트를 받는 게이트웨이 | 쓰는 토큰(§3.8) | 닿는 곳(§3.6) |
|---|---|---|---|
| `Shared_rows`: 앱 파일이 없다, `Not_started _` | 공유 앱(연결 행) | 공유 봇 토큰 | `Through_rows` |
| `Own_app`, 앱이 `Open` | 자기 앱 | 자기 봇 토큰 | `Through_own_app` |
| `Own_app`, 앱이 `Verifying` | 아직 없다 | 오류: 앱 확인 중 | `Unreachable App_verifying` |
| `Own_app`, 앱이 `Closed` | 없다 | 오류: 닫힌 이유 | `Unreachable (App_closed _)` |

### 3.3 게이트웨이는 앱마다 하나다

- 공유 앱 토큰이 있으면 공유 앱 하나, 그리고 `Started` 인 앱마다 하나씩 `Server_slack_in_process_gateway.start ~app` 를 부른다. 앱마다 fiber 하나와 Socket Mode 연결 하나를 갖는다.
- `start` 의 전역 준비(§2)를 나눈다. `set_slack_configured`(트리거 정책, `connector_trigger_params.ml:65`)는 앱마다 부르지 않고 서버가 한 번 부른다. 정책은 앱마다 다르지 않다(§4).
- 시작 오류, 준비 시각, workspace id, 연결 상태는 `slack_app` 을 키로 하는 앱 표로 옮긴다.
- §2 의 받는 쪽 다섯 자리는 Keeper 를 고르는 함수를 게이트웨이 인자로 받는다.
  - `Shared` 는 지금처럼 연결 행을 본다.
  - `Keeper_app` 은 늘 그 Keeper 를 돌려준다.
- 앱마다 따로 갖는 값: §3.2 의 앱 상태, 사용자 이름 캐시(`Slack_user_directory`, 지금도 `start` 마다 하나다)
- 앱 하나가 실패해도 다른 앱은 돈다.

Keeper 앱을 여는 순서

1. 네트워크를 부르기 전에 토큰 값을 견준다. 같은 앱 수준 토큰이나 같은 봇 토큰이 두 앱에 있으면 띄우지 않는다.
   - Keeper 앱끼리면 둘 다 `Not_started (Refused (Same_token_as _))` 다.
   - 공유 앱과 Keeper 앱이면 Keeper 앱만 띄우지 않는다. 공유 앱은 지금처럼 돈다.
2. `auth.test` 로 봇 user id, team id, bot id 를 읽는다. `bots.info` 로 봇 토큰의 앱 id 를 읽는다.
3. `apps.connections.open` 을 부르고 `hello` 를 받는다. 상태 기계의 `hello` 봉투에 `connection_info.app_id` 를 싣는다(§2).
4. I/O 층이 `hello` 의 앱 id 를 앱 표와 견준다. 상태 기계는 다른 앱을 모르므로 견주지 않는다. 견주는 것은 셋이고, 순서대로 한다. 앞에서 걸리면 뒤는 하지 않는다.
   - 첫째: Keeper 앱의 `hello` 에 앱 id 가 없으면 `Hello_without_app_id` 로 닫는다. 확인하지 못한 앱으로 받지 않는다. 공유 앱의 `hello` 에 앱 id 가 없으면 `socket_app_id` 가 `None` 이고, 셋째에서 공유 앱과는 견주지 않는다. 층 0 에서는 늘 있었다.
   - 둘째: 2의 앱 id 와 다르면 `App_id_mismatch` 다. 그 Keeper 앱만 닫는다. 공유 앱 토큰을 적은 실수는 1에서 걸린다. 여기서 걸리는 것은 두 Keeper 앱의 토큰을 엇갈려 적었거나, 다른 앱에서 새로 발급한 토큰을 적은 경우다.
   - 셋째: 다른 앱의 앱 id 와 같으면 `Same_app_as _` 다.
5. 셋째에서 걸렸을 때 닫는 앱
   | 겹친 두 앱 | 닫는 앱 |
   |---|---|
   | Keeper 앱과 Keeper 앱 | 둘 다 |
   | Keeper 앱과 공유 앱 | Keeper 앱만 |
   - 공유 앱은 닫지 않는다. 공유 앱의 `hello` 가 늦게 와서 겹침이 걸려도 닫는 쪽은 그 Keeper 앱이다.
6. 닫는 법
   - 상태 기계에 새 입력 `Identity_rejected of identity_rejection` 을 넣는다. `Awaiting_hello`, `Connected`, `Reconnect_pending` 에서 받는다. 상태 기계는 `Failed` 로 가고 `Close_wss` 를 낸다. 앱 상태는 `Closed (Identity _)` 다.
   - `hello` 를 받은 그 앱이면 `hello` 를 처리하는 자리에서 넣는다. 우편함에 이미 쌓인 봉투(§2)는 `Failed` 에서 버려진다. Keeper 에게 가지 않고 ACK 도 하지 않는다(`slack_gateway_state.ml:369-375`).
   - 상대 앱이면 앱 표의 그 앱 상태를 `Closed` 로 바꾼다. `run` 은 "다른 앱이 닫았는가" 를 묻는 함수(`unit -> identity_rejection option`)를 인자로 받고, 우편함에서 입력을 하나 꺼낼 때마다(`slack_socket_client.ml:337-341`) 묻는다. `Some reason` 이면 그 입력 대신 그 이유로 `Identity_rejected` 를 스스로 넣는다. 다른 앱이 닫는 까닭은 늘 `Identity _` 라서 이 함수는 그것만 돌려준다. `Rejected _` 는 그 앱이 제 상태 기계 안에서 닫힌 것이라 이미 `Failed` 다.
     - 우편함에 넣지 않으므로 앞에 쌓인 봉투 뒤로 밀리지 않고, 우편함이 차서 막히지도 않는다.
     - 그 뒤에 꺼낸 봉투는 Keeper 에게 가지 않고 ACK 도 하지 않는다. ACK 받지 못한 이벤트는 Slack 이 남은 연결로 다시 보낸다.
     - 이미 Keeper 에게 넘긴 봉투는 그대로 둔다.
     - 입력이 없는 동안은 소켓이 열린 채로 남는다. 받은 이벤트가 없으니 잃는 것도 없다. 상태 줄은 `Closed` 를 보인다.
   - 앱 표는 바꾸지 않는 map 하나를 `Atomic` 에 담는다. 상태 JSON 은 `Executor_pool` 에서 읽을 수 있어서다(`http_server_eio.ml:340`).
   - 앱 표에서 `Closed` 는 끝 상태다. 앱이 제 상태를 쓸 때(연결 끊김 등) `Closed` 를 덮지 않는다.
   - `hello` 의 앱 id 비교와 `Open` 으로 바꾸기는 한 번의 갱신으로 하고, 그 사이에 fiber 를 넘기지 않는다. 게이트웨이 fiber 는 모두 주 domain 에서 돈다. 그래서 두 앱이 거의 같이 `hello` 를 받아도 둘 다 상대를 못 본 채 `Open` 이 되지 않는다.
7. 걸리지 않으면 `Open` 이다. 이벤트는 `Open` 뒤에만 Keeper 에게 넘긴다.

- 공유 앱도 `hello` 의 앱 id 를 `socket_app_id` 에 적는다. 어느 앱이든 `hello` 를 받을 때마다 셋째 비교를 한다. 그래서 공유 앱의 `hello` 가 Keeper 앱보다 늦게 와도 겹침이 걸린다.
- 다시 연결할 때도 `hello` 가 첫 봉투라고 기댄다. 층 0 은 첫 연결만 봤다. 층 5 에서 다시 연결도 본다.

실패와 다시 시도

- 2(`auth.test`, `bots.info`)와 그 다시 시도는 앱마다의 fiber 안에서 `run` 전에 한다. 3 은 `run` 안의 상태 기계가 한다(`slack_socket_client.ml:246-265`). `start` 는 서버 시작 순서 안에서 차례로 돈다(`lib/server/server_auxiliary_startup.ml:124-145`). 다시 시도가 fiber 밖에 있으면 뒤의 시작이 모두 멈춘다. 층 3a 의 첫 조각이 공유 앱 게이트웨이와 폴링 lane 의 `auth.test` 를 각자의 fiber 안으로 옮겼다.
- 2·3 의 Slack 호출은 같은 오류 타입 `slack_call_error` 를 돌려준다. 새 타입이다. `Slack_rest_client.error` 는 바꾸지 않고, 여는 길에서만 그 값을 이 타입으로 바꾼다. 다른 호출처(`keeper_chat_slack.ml:425` 등)는 그대로다. `apps.connections.open` 을 부르는 `fetch_wss_url`(`slack_socket_client.ml:113-122`, 부르는 곳은 `:254` 하나, 답 읽기는 `wss_url_of_response` `:88`)은 문자열 대신 이 타입을 바로 돌려준다. 만든 문자열을 다시 풀지 않는다.
- Slack 의 `error` 값은 REST 경계에서 `slack_api_error`(§3.2)로 푼다. 문서의 오류 이름과 똑같을 때만 그 갈래다. 세 메서드의 Errors 표(2026-12-12 읽음)는 같은 이름 목록을 쓴다. 이름 목록은 `lib/gate/slack_app.mli` 에 적었다.
- 다시 시도: `Network`, `Rate_limited`, `Server_error`, `Slack_api (Transient _)`. 연결과 같은 backoff 를 쓴다. 처음 열 때는 그동안 `Verifying` 이다. 한 번 `Open` 이 된 앱은 다시 연결하는 동안 `Open { connected = false }` 로 남는다. 그래서 Slack 이 연결을 새로 바꿀 때마다 `bot_token_for` 가 실패하지 않는다. 서버를 켤 때 네트워크나 Slack 이 잠깐 끊겨도 앱이 닫힌 채로 남지 않는다.
- 닫기: 그 밖의 모든 갈래. `Closed (Rejected _)` 로 두고 다시 시도하지 않는다. 상태 줄에 오류 이름이 보인다.
- `apps.connections.open` 의 거절: 상태 기계 입력 `Apps_connections_open_failed` 는 문자열을 싣고 늘 `Reconnect_pending` 으로 갔다. 이 입력은 `Awaiting_hello` 에서 온다. 처음 열 때도, 다시 연결할 때도 같다. 층 3a 의 둘째 조각이 아래처럼 바꿨다.
  - 이 입력이 `slack_call_error` 를 싣게 바꾼다.
  - 상태 기계 설정에 다시 시도 규칙(`Always_retry` | `Close_on_rejection`)을 더한다. 상태 기계는 순수해서 어느 앱인지 모르므로, 게이트웨이가 앱 종류로 정해 넘긴다.
  - `Close_on_rejection`(Keeper 앱)이면 다시 시도하지 않는 오류에서 `Failed` 로 간다. `Failed of string` 은 `Failed of close_reason` 으로 바꾼다. 단계를 견주는 `same_phase` 는 `close_reason` 의 같음 함수(`Slack_app.close_reason_equal`)를 쓴다. 규칙은 `Slack_socket_client` 가 앱 종류로 고른다. 앱 상태는 `Closed (Rejected _)` 다. 처음 열 때 틀린 `xapp-` 도, 실행 중에 취소된 앱 수준 토큰도 끝없이 다시 시도하지 않는다.
  - `Always_retry`(공유 앱)는 지금처럼 늘 다시 시도한다.
- 공유 앱은 `auth.test` 가 일시 실패면 연결을 열기 전에 그 fiber 안에서 같은 규칙으로 다시 시도한다. 그 밖의 실패면 지금처럼 봇 user id 없이 연다(§2). 공유 앱의 폴링 lane 도 자기 `auth.test` 를 같은 규칙으로 다시 시도하고, 그 밖의 실패면 지금처럼 lane 을 띄우지 않는다. 다시 시도하는 함수는 `lib/server/server_slack_open_call.ml` 하나다.
  - 그래서 공유 앱의 봇 user id 는 연결을 열 때 정해지고, `run` 이 한 번 잡는 지금 모양(§2)을 바꾸지 않아도 된다.
  - 봇 user id 없이 열린 공유 앱은 멘션과 스레드 규칙의 1번(§3.5)을 가리지 못한다. 지금과 같다.

### 3.4 Keeper 앱이 받은 이벤트는 그 Keeper 에게 간다

- 그 앱의 DM, 그 앱 멘션, 그 앱이 들어간 채널의 메시지가 모두 그 Keeper 몫이다.
- 멘션인지는 그 앱의 봇 user id 로 가린다. 상태 기계 설정의 `bot_user_id`(`lib/gate/slack_gateway_state.ml:170`)가 앱마다 다르다.
- 에이전트 패널의 멈춤(`agent_session_stopped`)과 피드백 버튼(`block_actions`)도 그 Keeper 몫이다.
- 트리거 정책(`slack.trigger_policy`)은 모든 앱이 같이 쓴다. DM 은 지금처럼 늘 턴을 시작한다.
- 봇이 쓴 메시지로는 턴도 주변 메시지도 만들지 않는다. 지금과 같다(§2). 그래서 한 채널의 Keeper 앱끼리 Slack 에서 서로 답하며 끝없이 이어가지 않는다. Keeper 끼리 할 말은 masc 큐로 보낸다.
- 메시지에 든 자기 봇 멘션은 Keeper 이름으로 바꿔 넣는다(`rewrite_mentions`, `server_slack_in_process_gateway.ml:588`). 다른 Keeper 앱의 멘션도 앱 표에 있으면 그 Keeper 이름으로 바꾼다.
- 폴링은 공유 앱의 연결 행만 돈다. Keeper 앱은 Socket Mode 로만 받는다.
- 운영 중에 Keeper 를 지우면 그 앱은 서버를 다시 켤 때까지 열려 있다. 그 사이 이벤트는 연결 행이 지운 Keeper 를 가리킬 때와 같이 받기 거절이 된다(§2).
- 공유 앱 게이트웨이가 연결 행으로 고른 Keeper 가 `Own_app` 이면 그 이벤트는 ACK 하고 버린다. 운영자가 행 파일을 손으로 고친 경우다(§3.7).
  - 버릴 때마다 서버 로그에 그 행(채널 id 나 team id)과 Keeper 를 적고, `Slack_observability` 의 무시 이유로 센다.
  - 그 채널에 그 Keeper 의 앱이 있으면 같은 메시지를 그 앱으로 받는다.
  - 손으로 넣은 DM 행이면 그 워크스페이스에서 공유 앱으로 오는 DM 이 모두 버려진다. 상태 줄과 로그가 그 행을 가리킨다.

### 3.5 스레드 답은 Keeper 가 들어간 스레드일 때만 턴이 된다

- 지금 `Mention_or_thread` 는 채널의 모든 스레드 답을 턴으로 친다(§2). 한 채널에 Keeper 가 여럿이면 스레드 답 하나에 모든 Keeper 가 스트림 답을 연다. 층 0 에서 멘션 없는 스레드 답 하나가 두 앱 모두에게 갔다.
- 바꾼다: `Mention_or_thread` 에서 채널의 스레드 답은 그 Keeper 가 그 스레드에 들어가 있을 때만 턴이다. 들어간 경우는 둘이다.
  1. 그 앱의 봇이 스레드를 열었다. 이벤트의 `parent_user_id` 가 그 앱의 봇 user id 다.
  2. 그 Keeper 가 그 스레드에서 턴을 받은 적이 있다. 그 Keeper 의 주의 기록에 `Triggered_route` 줄이 있고, 그 줄의 채널과 스레드 뿌리가 이 답과 같다. 스레드 뿌리는 그 줄의 `reply_to_message_id`, 없으면 `message_id` 다.
- 들어가 있어도, 답이 다른 열린 앱의 봇만 멘션하면 이 Keeper 에게는 주변 메시지다. 한 Keeper 만 멘션하면 그 Keeper 만 턴을 받는다.
- 나머지 스레드 답은 주변 메시지다. 주변 메시지도 Keeper 를 깨운다(§2). 규칙은 메시지를 막거나 미루지 않는다. 답을 스레드로 바로 흘려보내는 턴으로 받을지, Keeper 가 보고 고르는 깨움으로 받을지만 정한다.
- 1만으로는 모자란다. 사람이 연 스레드에서는 봇이 답한 뒤에도 `parent_user_id` 가 사람이다(층 0).

정책마다 바뀌는 것

"채널" 은 상태 기계의 `admission` 이 채널 갈래로 보는 대화 모두다. 공개·비공개 채널, 그룹 DM, App Home 메시지다(`slack_gateway_state.ml:217-231`).

| 정책 | 사람이 쓴 채널 스레드 글, 이 앱 멘션 없음 | 봇이 쓴 글 |
|---|---|---|
| `Mention_or_thread` | 새 갈래 `Emit_thread_message`. 게이트웨이가 턴인지 주변인지 정한다 | 지금처럼 버린다 |
| `Mention_only` | 주변 메시지. 지금과 같다 | 지금처럼 버린다 |
| `All` | 턴. 지금과 같다 | 지금처럼 버린다 |
| `User_only` | 지금과 같다 | 지금처럼 버린다 |

정하는 자리

- 상태 기계는 기록을 읽지 않는다. 위 표대로 `Emit_thread_message` 를 낼 뿐이다.
- 멘션은 이벤트를 풀 때 원문의 멘션 꼴(`<@id>`, `<@id|label>`. id 는 `U` 나 `W` 로 시작한다)을 user id 목록 `mentioned_user_ids` 로 푼다. 이 앱 멘션과 다른 앱 멘션은 그 목록에 봇 user id 가 있는지로 가린다. 지금의 문자열 찾기(§2)를 이것으로 바꾼다.
- `Message_create` 에 `parent_user_id` 와 `mentioned_user_ids` 를 더한다.
- 게이트웨이는 연결 행으로 Keeper 를 고른 다음(`:706`, `:815` 자리) 들어갔는지 본다. 그래서 Keeper 를 한 번만 고른다.
- 주의 기록을 읽지 못하면 지금의 받기 거절과 같다. ACK 하지 않는다.

2는 이미 있는 기록에서 다시 만든다. 새 저장소나 칸을 더하지 않는다.

- 게이트웨이는 Keeper 마다 들어간 스레드(채널, 스레드 뿌리)를 메모리에 든다(`lib/server/server_slack_joined_threads.ml`). 한 Keeper 를 처음 물을 때 그 Keeper 의 주의 기록을 한 번 다 읽어 채운다. 그 뒤로는 `triggered` 줄을 쓸 때마다 그 자리에서 더한다. 그 턴이 너무 긴 글이라 버려져도 줄은 남으니 표에도 넣는다. 들어가지 않은 스레드의 답마다 기록을 다시 읽지 않는다. Slack `triggered` 줄을 쓰는 곳은 게이트웨이의 받기 하나뿐이라 표가 기록에서 어긋나지 않는다.
- 서버를 다시 켜도 기록에서 다시 만드니 스레드가 이어진다.
- 이 표는 파생 상태다. authority 는 주의 기록이다.
- 실행 중에 공유 앱 채널을 다른 Keeper 에게 다시 연결하면
  - 2는 키에 Keeper 가 있어서 앞 Keeper 의 스레드가 새 Keeper 에게 넘어가지 않는다.
  - 1은 Keeper 를 가리지 않는다. 공유 앱 봇이 연 스레드는 지금 그 채널에 연결된 Keeper 의 것이다. 채널을 다시 연결하면 모든 것이 새 Keeper 로 가는 지금 동작과 같다.

그 밖의 경우

- Keeper 가 주변 메시지로 깨어 `keeper_surface_post` 로 사람의 스레드에 답해도 들어간 것이 아니다. 그 글은 기록이 남지 않는다(§2).
  - 사람이 그 Keeper 를 한 번 멘션하면 그때부터 들어간다.
  - 그 전의 답도 주변 메시지로 그 Keeper 를 깨우니, Keeper 는 계속 보고 답할 수 있다.
  - 지금은 이런 답도 턴이다. 바뀌는 동작이다.
- 봇 user id 를 모르면(공유 앱의 `auth.test` 가 토큰 거절로 끝났을 때, §3.3) 1은 늘 거짓이다. 2만 쓴다. 이 앱 멘션도 가리지 못해 `app_mention` 과 주변 메시지 가운데 먼저 온 쪽이 길을 정한다(§2). 지금도 봇 user id 를 모르면 그렇다.
- 한 스레드에 두 Keeper 가 들어가 있으면 멘션 없는 답은 둘 다 받는다. 사람 둘이 있는 스레드와 같다. 두 Keeper 는 서로의 Slack 답을 받지 않는다(§4).
- 공유 앱도 같은 규칙을 쓴다. 공유 앱의 Keeper 는 자기가 턴을 받은 스레드와 공유 앱 봇이 연 스레드에서만 멘션 없는 답을 턴으로 받는다. 지금 공유 앱만 쓰는 채널에서 사람끼리의 스레드는 턴 대신 주변 메시지가 된다.
- 정책 설명을 고친다. Slack 설명을 Discord 설명과 나눈다(§2). 고칠 곳: `slack_gateway_state.mli:248`, `connector_trigger_params.ml:74-77`, `docs/CONNECTOR-CONFIG-SCHEMA.md:287-292`
- `All` 정책은 이름 그대로 모든 사람 글을 모든 앱의 Keeper 에게 턴으로 보낸다. Keeper 가 여럿인 채널에는 쓰지 않는다.
- 비용: 처음 보는 스레드마다 그 Keeper 의 주의 기록을 한 번 읽는다. 지금도 받아들인 메시지마다 기록 전체를 읽는다(`recorded_items_by_event_ids`, `server_slack_in_process_gateway.ml:250`). 층 5 에서 잰다.

### 3.6 자기 앱이 있는 Keeper 가 닿는 곳

연결 행 대신 앱이 경계다. 그 앱이 멤버인 곳에만 쓸 수 있고, 멤버인지는 Slack 이 가린다.

- 채널: 그 앱이 들어간 채널. 들어가지 않은 채널에 쓰면 Slack 이 거절하고(§1) 도구 오류가 된다.
  - 워크스페이스의 누구든 그 앱을 채널에 초대하면 그 채널이 Keeper 에게 열린다. Slack 앱이 원래 그렇다.
  - `chat:write.public` 을 주면 들어가지 않은 공개 채널에도 쓴다. 그 scope 는 주지 않는다(§7).
- DM: 그 앱의 DM 이면 이 턴의 DM 이 아니어도 쓴다.
  - 그 앱의 DM 은 모두 그 Keeper 와 사람의 대화다. 앞선 RFC 가 이 턴의 DM 으로 좁힌 까닭은 공유 앱의 DM 행이 다른 Keeper 로 옮겨 갈 수 있어서다. Keeper 앱에는 그런 행이 없다.
  - 그래서 Keeper 는 한참 뒤의 턴에서도 그 사람의 DM 에 결과를 알릴 수 있다.
  - `im:write` 를 주면 Keeper 가 아무에게나 DM 을 새로 연다. 운영자가 그 범위를 원할 때만 준다(§7).
- 반응: 그 앱이 멤버인 곳의 메시지. Slack 이 가린다.
- 읽기: 그 Keeper 의 chat store 에서 Slack 줄을 읽는다(§2). 앱을 옮기기 전에 공유 앱으로 받은 줄도 그 Keeper 의 기록이라 함께 보인다. `Own_app` 이면 연결 행이 없어도 `Unbound_connector` 가 아니다.
- 채널 이름: 글 쓰기 도구는 이름을 연결된 채널 안에서만 id 로 바꾼다(§2). `Own_app` Keeper 는 채널 id 로 쓴다. 이름을 주면 도구가 거절하고 id 를 쓰라고 알린다. id 는 이 턴의 continuation 과 받은 메시지에 있다.
- 프롬프트의 Connected Surfaces: Keeper 앱 한 줄(워크스페이스 이름)을 보인다. `alive` 는 그 Keeper 가 닿는 앱의 연결이다. `Shared_rows` 면 공유 앱, `Own_app` 이면 자기 앱이다. 커넥터 전체의 `connected`(§3.9)는 쓰지 않는다.
- 이것들을 한 함수가 답한다. §2 의 "닿는 곳을 정하는 곳" 은 모두 이 값을 받는다.

```ocaml
type reach =
  | Through_rows of {
      channels : string list;
      direct_messages : string list;
      app_not_started : not_started option;  (** 앱 파일이 있는데 띄우지 않았으면 그 까닭 *)
    }
  | Through_own_app of { team_id : string }
  | Unreachable of unreachable

and unreachable =
  | App_verifying
  | App_closed of close_reason

val of_keeper :
  keeper_name:string -> (reach, Channel_gate_binding_store.binding_store_error) result
(** 연결 행 파일은 [Shared_rows] Keeper 일 때만 읽는다. 행이 없어 Slack 도구가
    거절할 때 [app_not_started] 가 있으면 도구 오류에 그 이유를 붙인다. *)
```

### 3.7 Keeper 하나는 앱 하나로만 닿는다

- 서버를 켤 때 앱 파일마다 `keeper_app_entry` 를 이 순서로 정한다.
  1. 연결 행 파일을 읽지 못하면 `Not_started (Refused (Rows_unreadable _))` 다. 행이 그 Keeper 를 가리키는지 모르면 앱을 띄우지 않는다. 공유 앱 게이트웨이도 행을 못 읽는 동안은 지금처럼 이벤트를 ACK 하지 않는다. 행 파일을 다시 읽을 수 있게 되면 그 Keeper 는 `Shared_rows` 로 지금처럼 일한다.
  2. 공유 앱 연결 행(채널, DM)이 그 Keeper 를 가리키면 `Not_started (Rows_remain _)` 이다. 앱을 띄우지 않고 그 행들(채널 id, team id)을 담는다.
  3. 그 밖에는 앱 파일을 읽는다. `Started` 나 `Not_started (Refused _)` 다.
- `Started` 가 아닌 Keeper 는 모두 `Shared_rows` 다(§3.2). 이벤트, 토큰, 닿는 곳이 모두 공유 앱이다. 공유 앱으로 오는 메시지는 지금처럼 받는다.
  - 띄우지 않은 Keeper 앱으로 온 DM 과 멘션은 어느 연결에도 닿지 않는다. Slack 에서 그 앱은 답하지 않는다. 상태 줄(§3.9)이 그 까닭을 보인다.
  - 운영자가 행을 지우거나 파일을 고치고 서버를 다시 켜면 앱이 열린다.
- 실행 중에 `Own_app` 인 Keeper 를 공유 앱 행(채널, DM)에 넣으면 409 와 이유로 거절한다.
  - 행을 쓰는 길은 HTTP 라우트 하나다(`server_routes_http_routes_channel_gate.ml:949`, `:954`). 라우트는 Keeper 가 있는지 보는 자리(`:990-1001`)에서 `keeper_route` 도 보고, `Own_app` 이면 행 함수를 부르기 전에 409 로 답한다. 이 확인은 Slack 커넥터에만 한다. `:949` 의 `C.bind` 는 모든 커넥터가 같이 쓴다.
  - 행 함수와 커넥터 공통 시그니처(`channel_gate_connector.mli:199-203`)는 바꾸지 않는다. 행 함수가 돌려주는 문자열을 가려 409 를 만들지 않는다.
  - `keeper_route` 는 서버를 켤 때 정해지고 바뀌지 않으니, 보고 나서 쓰기까지 사이에 바뀌지 않는다.
- 행 파일을 손으로 고쳐 넣은 행이 `Own_app` Keeper 를 가리키면, 공유 앱 게이트웨이는 그 행으로 온 이벤트를 버린다(§3.4).
- 이유: 두 봇이 같은 채널에 있으면 같은 메시지가 두 길로 온다(§1). 공유 앱의 주변 메시지가 먼저 닿으면 Keeper 앱의 멘션은 주변 메시지로 끝나고 턴이 생기지 않는다(§2).

### 3.8 Keeper 는 자기 토큰으로 쓴다

- 토큰을 고르는 함수는 하나다. 답은 §3.2 의 표를 따른다.

```ocaml
type token_error =
  | Slack_disabled  (** runtime.toml [slack] enabled = false *)
  | Shared_token_unset  (** Shared_rows Keeper 인데 SLACK_BOT_TOKEN 이 없다 *)
  | Slack_config_invalid of string
      (** runtime.toml 의 [slack] 설정이 틀려 Slack 을 열지 않았다. 지금은 토큰이 없는 것처럼 보인다(env_config_slack.ml:13, :29-32) *)
  | App_unreachable of unreachable

val bot_token_for : keeper_name:string -> (string, token_error) result
```

  - `App_verifying` 이면 오류다. 봇 토큰의 앱은 `bots.info` 로 알지만, 앱 수준 토큰이 같은 앱인지와 다른 앱과 겹치지 않는지는 `hello` 뒤에 안다. 그 전에는 그 이름으로 쓰지 않는다.
  - 토큰이 없는 경우는 `token_error` 가 맡는다. 토큰을 스스로 읽던 감싸개와 그 오류 갈래(`Missing_token`, `Reaction_missing_token`)는 층 1 에서 지운다(아래).
  - 커넥터 상태의 `credential_error`(`Missing_app_token`·`Missing_bot_token`, `.mli:98-100`)는 공유 앱 토큰의 판정이다. 공유 앱 줄로 옮긴다(§3.9).
  - `Shared_token_unset` 은 지금 `SLACK_BOT_TOKEN` 이 없을 때의 오류(`keeper_tool_in_process_runtime.ml:1861`)와 같은 자리다. Keeper 앱만 있는 서버(§3.9)에서 공유 앱 Keeper 가 쓰려 할 때 나온다.
- §2 의 "Keeper 와 상관없이 고르는 곳" 은 모두 이 함수를 쓰거나 토큰을 인자로 받는다.
  - `Channel_gate_slack_state` 의 세 함수(`send_message`, `edit_message`, `add_reaction`)는 토큰을 받으면 `Slack_rest_client` 를 그대로 감쌀 뿐이라 지운다. 부르는 곳이 토큰을 골라 `Slack_rest_client` 를 바로 부른다. `edit_message` 는 지금 부르는 곳이 없다.
  - 게이트웨이 안의 호출은 그 게이트웨이 앱의 토큰을 쓴다.
- 전역 workspace id 를 읽던 두 곳(§2)은 앱 표에서 읽는다.
  - `keeper_surface_post` 가 대신 쓰는 team id 는 그 Keeper 가 닿는 앱의 team id 다.
  - 커넥터 이름 목록은 `current_workspace_id` 하나 대신 열린 앱들의 team id 를 보인다.
- `binding_match` 에 갈래 `Keeper_app_binding of { team_id : string }` 을 더한다(`lib/gate/channel_gate_slack_state.mli:16-20`). team id 는 그 앱의 것이다.
  - `slack_continuation`(`server_slack_in_process_gateway.ml:128-134`)은 대화가 DM 이면 `slack_direct_message ~direct_messages_team_id:team_id` 로, 아니면 `slack` 으로 바꾼다. 그러려면 `slack_continuation` 과 그것을 부르는 두 곳이 대화 종류(`conversation`)를 인자로 받아야 한다. 턴의 길 `slack_delivery`(정의 `:136`, 그 안에서 `slack_continuation` 을 부르는 곳 `:155`, `slack_delivery` 를 부르는 곳 `:432`)와 주변 메시지의 길 `finish_ambient_original`(정의 `:287`, `slack_continuation` 을 부르는 곳 `:301`)이다. `finish_ambient_original` 을 부르는 `:733`, `:847` 도 `conversation` 을 넘긴다.
  - 인자는 `Gw.conversation_kind option`(`slack_gateway_state.mli:63`)이다. `App_mention` 은 대화 종류 없이 넘긴다(`:769-772`). 코드 주석대로 Slack 은 DM 에서 `app_mention` 대신 `message.im` 을 보내니, `None` 이면 지금처럼 채널 continuation(`slack`)이다.
  - `binding_metadata`(`:113`)에도 새 갈래를 더한다.
  - DM 칸을 적어야 답 스트림이 DM 스트림으로 열린다(§2).
  - 칸의 뜻은 "이 턴은 그 워크스페이스의 DM 에서 왔다" 로 넓어진다. 공유 앱의 DM 행이든 Keeper 앱이든 같다. 설명을 고칠 곳: `lib/keeper_runtime/keeper_continuation_channel.mli:100-101`, `lib/keeper/keeper_chat_slack.mli:63-66`, `lib/keeper/keeper_surface_post.mli:197`
  - DM 행이 아직 그 Keeper 를 가리키는지 보는 쓰기 규칙(`keeper_surface_post.ml:35-40`)은 `Shared_rows` Keeper 에만 쓴다.
- continuation 과 `Surface_ref.Slack` 의 저장 모양은 바꾸지 않는다. Keeper 하나가 앱 하나로만 닿으니 Keeper 이름으로 앱이 정해진다.
- 앱을 옮기는 사이에 남은 답이 있을 수 있다.
  - 서버를 다시 켜면 그 답은 새 앱 토큰으로 간다.
  - 새 앱이 그 채널에 없으면 Slack 이 `not_in_channel` 로 거절한다. 옛 앱의 DM 은 새 봇이 쓸 수 없어 `channel_not_found` 로 거절된다(§1). 둘 다 답 실패로 적힌다.

### 3.9 상태는 앱마다 한 줄이다

- REST 커넥터 상태 JSON 과 GraphQL `GateConnector` 의 Slack 게이트웨이에 앱 목록을 더한다.
  - 한 줄에 앱(공유 또는 Keeper 이름), 앱 상태(`shared_state` 나 `keeper_app_entry`), 봇 user id, team id 를 담는다.
  - `Rows_remain` 줄에는 그 행들을, `Refused` 와 `Closed` 줄에는 그 이유를 담는다(§3.7).
  - 어느 Keeper 와도 맞지 않는 앱 파일 이름도 담는다(§3.1).
- 커넥터 단위의 값은 앱 목록에서 낸다.
  - `available`: 열린 앱이 하나라도 있다. 지금은 공유 토큰 둘이 다 있어야 참이다(`channel_gate_slack_state.ml:225`). 공유 토큰이 둘 다 없으면 공유 앱을 쓰지 않는 상태(`Shared_app_unused`)라 오류가 아니다. 하나만 있으면 그 판정(`credential_error`)을 공유 앱 줄의 오류로 보이고, 커넥터 전체를 `false` 로 만들지 않는다
  - `connected`: 연결된 앱이 하나라도 있다. 프롬프트의 `alive` 는 이 값을 쓰지 않고 Keeper 가 닿는 앱의 연결을 쓴다(§3.6).
  - `error`: 앱마다의 시작 오류를 모은다
- Keeper 앱만 있고 공유 토큰이 없는 서버도 Slack 을 쓸 수 있는 상태로 보인다.
- 대시보드 Keeper 화면의 연결 서비스에 그 Keeper 앱의 상태 줄을 보인다.

## 4. 하지 않는 것

- masc 가 앱을 만들거나 설치하지 않는다. `apps.manifest.create` 로 만들 수는 있지만 봇 토큰은 설치를 거쳐야 받는다(§1).
- 서버를 켠 채로 앱을 붙이거나 떼거나 토큰을 바꾸지 않는다.
- 토큰 파일을 쓰는 도구와 화면은 만들지 않는다.
- 한 앱을 여러 워크스페이스에 까는 배포(OAuth 설치, 워크스페이스마다 토큰)는 하지 않는다.
- 앱마다 다른 트리거 정책은 두지 않는다.
- 앱 수준 토큰 회전(`xoxe.xapp-`)은 다루지 않는다. 지금 공유 앱도 다루지 않는다.
- 주변 메시지가 깨우는 Keeper 수를 줄이는 장치는 두지 않는다. 한 채널에 Keeper 앱이 N 개면 사람 글 하나가 Keeper N 명을 깨운다(§1, §2). 어느 채널에 어느 앱을 초대할지와 `message.channels` 를 구독할지는 운영자가 고른다. 층 5 에서 깨움 수를 잰다.
- `keeper_surface_post` 로 쓴 글을 기록하지 않는다(§3.5).
- 한 스레드의 두 Keeper 가 서로의 Slack 답을 받게 하지 않는다. 답은 스트림이라 끝난 답 글이 다른 앱에 `message_changed` 로만 가고, 상태 기계는 그것을 버린다(§2). 받으려면 그 갈래를 새로 풀거나, 답을 쓰는 쪽에서 다른 Keeper 의 chat store 에 넣어야 한다. Keeper 끼리는 masc 큐로 말한다. 필요해지면 따로 정한다.
- Discord, Telegram, TUI 는 바꾸지 않는다. 공유하던 정책 설명은 Slack 쪽만 새로 쓴다.
- ACP Keeper 가 서버 환경 전체를 받는 문제(§3.1)는 이 RFC 에서 고치지 않는다. 지금 공유 Slack 토큰과 다른 비밀 값도 같은 길로 나간다. 따로 고친다.

## 5. 순서

| 층 | 하는 것 | 확인 |
|---|---|---|
| 0 | scratch probe 로 잰다: 한 프로세스에서 앱 둘의 연결, 앱 id 를 읽는 곳, 이벤트가 어느 앱에 가는지, 스레드 이벤트, Slack 화면 | 끝났다. §1 과 §6 의 층 0 줄 |
| 1 | `slack_app` 값과 앱 표를 들이고 `Shared` 만 쓴다. 전역 앱 값을 표로 옮기고, 토큰을 스스로 읽던 세 감싸개(§3.8)를 지워 부르는 곳이 토큰을 넘기게 한다. 공유 앱 설정 문서에 `users:read` 를 더한다. 동작은 그대로다 | 바뀐 시험만 돌린다. 공유 앱 동작이 같다 |
| 2 | 스레드 규칙(§3.5)을 공유 앱에 넣는다. `parent_user_id`, `mentioned_user_ids`, `Emit_thread_message`, 주의 기록에서 다시 만드는 표, Slack 정책 설명 | 상태 기계 시험: `Mention_or_thread` 에서 멘션 없는 사람의 스레드 글은 `Emit_thread_message` 고 다른 정책은 지금과 같다, `<@U…|label>` 꼴도 멘션이다. 게이트웨이 시험: 들어가지 않은 스레드의 답은 주변 메시지다, 서버를 다시 켠 뒤에도 턴을 받은 스레드의 답은 턴이다, 기록을 못 읽으면 ACK 하지 않는다 |
| 3a | Keeper 앱 열기, 받기, 답하기: `start` 의 전역 준비 나누기와 게이트웨이가 Keeper 고르는 함수를 인자로 받기(§3.3), 토큰 파일과 가림 목록(§3.1), `keeper_route`·`keeper_app_entry`(§3.2), 앱마다 게이트웨이, 여는 순서, `hello` 앱 id 와 `Identity_rejected`, Slack 오류 풀기, 다시 연결의 거절, 공유 앱 `auth.test` 다시 시도(§3.3), Keeper 앱 이벤트 받기(§3.4), `bot_token_for` 와 토큰을 고르는 모든 자리(답 스트림 포함), `binding_match` 의 `Keeper_app_binding` 과 DM continuation(§3.8), 다른 앱 봇 멘션으로 좁히기(§3.5). Slack 도구의 닿는 곳은 아직 연결 행이라 `Own_app` Keeper 의 도구 쓰기는 거절된다. 시작 오류는 서버 로그와 커넥터 `error` 에 적는다 | 게이트웨이 시험: Keeper 앱 이벤트가 연결 행 없이 그 Keeper 로 간다, Keeper 앱 DM 의 continuation 에 DM 칸이 있다, 그 턴의 답 스트림이 그 앱 토큰을 쓴다, 다시 연결이 토큰 거절이면 `Failed` 로 간다, 같은 토큰을 적은 Keeper 앱 둘은 모두 띄우지 않는다, `hello` 의 앱 id 가 겹치면 Keeper 앱만 닫히고 우편함의 봉투는 ACK 하지 않는다, `App_id_mismatch` 면 그 앱만 닫힌다, 앱 표로 닫힌 상대는 다음 입력에서 닫히고 그 봉투를 ACK 하지 않는다, 다른 앱만 멘션한 스레드 답은 주변 메시지다, 행이 남은 Keeper 는 `Rows_remain` 이다 |
| 3b | Keeper 앱의 Slack 도구: 닿는 곳(§3.6), 행 거절(§3.7), 다른 Keeper 앱 멘션의 이름 바꾸기(§3.4) | 도구 시험: Keeper 앱의 Keeper 가 지난 턴의 DM 에 쓴다, 행 쓰기가 409 를 돌려준다 |
| 4 | 앱마다 상태 줄: REST, GraphQL, 대시보드(§3.9) | GraphQL 시험, 대시보드 화면 확인 |
| 5 | 시험 워크스페이스에서 앱 둘로 끝까지 잰다 | §6 의 층 5 줄 |

`start` 나누기와 Keeper 고르는 함수는 층 1 이 아니라 3a 에서 한다.
게이트웨이는 이벤트마다 공유 앱의 workspace id 를 쓰고 공유 앱 토큰을 읽는다(§2).
앱이 하나일 때 `start` 만 나누면 이 길은 그대로라, 앱마다인 척하는 함수가 된다.
Keeper 고르는 함수도 구현이 공유 앱 하나뿐이라 반환 모양을 3a 의 쓰임 없이 정해야 한다.

스레드 규칙을 Keeper 앱보다 먼저 넣는다.
Keeper 앱이 먼저 들어가면, 한 채널의 Keeper 들이 서로의 스레드에 끼어들어 답한다.

## 6. 잴 것

| 잴 것 | 층 | 결과 |
|---|---|---|
| 한 프로세스에서 앱 둘의 연결이 함께 살아 있는가 | 0 | 349초 동안 두 앱이 한 번씩 연결해 끊김 없이 받았다. 그 사이 새로 고침(`disconnect`)은 오지 않아 보지 못했다 |
| 앱 id 를 어디서 읽는가 | 0 | 앱 수준 토큰은 `hello` 의 `connection_info.app_id`, 봇 토큰은 `bots.info` 의 `app_id` 다. 두 값은 앱마다 같았고 두 앱끼리는 달랐다. `auth.test` 에는 없다 |
| 에이전트 앱이 둘인 워크스페이스에서 사람이 에이전트를 어떻게 고르는가 | 0 | DM 이나 멘션으로 고른다. 화면은 §1 |
| 이벤트가 어느 앱에 가는가 | 0 | 앱 멘션은 멘션된 앱에만, DM 은 그 앱에만 갔다. 채널의 사람 글 4개와 봇 글 3개는 두 앱 모두 받았다 |
| 스레드 답에 `parent_user_id` 가 오는가. 봇 답이 그 앱에 돌아오는가 | 0 | 사람의 스레드 답 3개를 두 앱이 모두 받았고, 6번 모두 `parent_user_id` 가 있었다. 봇이 연 스레드의 답에서는 그 값이 그 봇이었다. 사람이 연 스레드는 봇이 답한 뒤에도 사람이었다. 봇이 스레드에 쓴 답은 `thread_ts` 를 단 `message` 로 돌아왔다 |
| 앱 둘을 한 채널에 넣고 둘 다 멘션하면 Keeper 마다 턴을 하나씩만 받는가. 들어가지 않은 스레드의 답은 턴을 만들지 않는가. 한쪽만 멘션하면 그쪽만 턴인가. 서버를 다시 켠 뒤에도 스레드가 이어지는가 | 5 | 아직 |
| Keeper 앱의 DM 답이 DM 스트림으로 열리는가 | 5 | 아직 |
| 한 채널에 Keeper 앱이 N 개일 때 사람 글 하나가 깨우는 Keeper 수와 생기는 턴 수 | 5 | 아직 |
| 처음 보는 스레드에서 주의 기록을 읽는 시간 | 5 | 아직 |
| 몇 시간 동안 연결 새로 고침이 오는가. 다시 연결해도 `hello` 가 첫 봉투인가. 한 앱의 새로 고침이 다른 앱을 끊지 않는가 | 5 | 아직 |

## 7. 운영자가 할 일

- Keeper 마다 앱을 만든다. `agent_view`, 스트리밍, 피드백 설정은 앞선 RFC §7 을 따른다.
- Bot Token Scopes 에 앞선 RFC 의 scope 와 함께 다음을 넣는다.
  - `users:read`: `bots.info`(§3.3)와 사용자 이름(`users.info`)
  - `channels:history`, `groups:history`: 공개·비공개 채널의 메시지
- 이벤트에 앞선 RFC 의 이벤트와 함께 `message.channels`, `message.groups` 를 구독한다. 이 둘이 없으면 스레드 답과 주변 메시지가 오지 않는다(§2).
- `chat:write.public` 은 주지 않는다. `im:write` 는 Keeper 가 사람에게 먼저 DM 을 열어야 할 때만 준다(§3.6).
- Socket Mode 를 켜고 `connections:write` 앱 수준 토큰을 만든다.
- 워크스페이스에 설치해 봇 토큰을 받는다.
- `<base>/.masc/connectors/slack/apps/<keeper>.toml` 에 두 토큰을 적고 권한을 600 으로 둔다.
- 그 Keeper 를 가리키는 공유 앱 연결 행을 지운다. 안 지우면 앱이 열리지 않고 상태에 그 행이 보인다(§3.7).
- 서버를 다시 켠다.

## 8. 열린 질문

- 한 앱의 연결 새로 고침이 같은 프로세스의 다른 앱 연결에 닿는가. 층 0 의 349초 안에는 새로 고침이 없었다. 층 5 에서 몇 시간 돌려 본다.
- 주의 기록이 큰 Keeper 에서 처음 보는 스레드마다 기록을 읽는 시간. 층 5 에서 잰다.
