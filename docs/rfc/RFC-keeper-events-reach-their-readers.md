---
rfc: "keeper-events-reach-their-readers"
title: "Keeper 사건은 그 Keeper 를 읽을 수 있는 사람에게만 간다"
status: Draft
created: 2026-12-04
updated: 2026-12-05
author: claude
supersedes: []
superseded_by: null
related: ["a-persons-keeper-runs-on-the-engine"]
---

# RFC keeper-events-reach-their-readers: Keeper 사건은 그 Keeper 를 읽을 수 있는 사람에게만 간다

- 상태: **초안.** 층 1~5 는 병합됐다. 운영자가 정할 것은 모두 정했다(§6, D5, D6, D7).
- 운영자가 12-04 대시보드에서 겪은 일에서 나왔다. Admin 으로 사람 Keeper 채팅을 열자 화면이 계속 깜빡였다. 실시간 줄에는 다른 Keeper 의 스트리밍이 흘렀다. 운영자는 이것을 「RBAC 구현 미비」로 봤다.
- 화면 쪽 고침은 따로 냈다(#57117~#57119). 대시보드가 남의 Keeper 사건을 걸러 내고, 사람 Keeper 미리보기 턴이 진행 사건을 주인에게만 보낸다. 이 RFC 는 서버가 Keeper 사건을 누구에게 보내는지를 다룬다.
- 코드 좌표는 `origin/main` `e6fbe171ded` 에서 읽었다. D6 과 그 고침은 `ed300e50322`, D7 은 `0cf7efaaa87` 에서 읽었다. §1 은 코드로만 읽었다. 결론을 모르는 검토자 둘이 차례로 §1 을 반박해 봤고, 틀린 곳은 고쳤다. 실측은 §8 에서 한다.

## 읽기 전에 — 말의 뜻

| 말 | 뜻 |
|---|---|
| 허브 | 서버 안에서 사건을 모아 나눠 주는 곳. `lib/sse.ml` |
| Observer 세션 | 허브에 Observer 로 붙은 SSE 세션. `GET /mcp?sse_kind=observer` 와 `GET /ag-ui/events` 가 연다. TUI 는 앞의 길을 쓴다 |
| Presence 세션 | `GET /events/presence` 로 붙은 SSE 세션 |
| 외부 구독자 | `Sse.subscribe_external` 로 사건을 받는 서버 안 길. 네 곳이다 |
| publication input | `Sse.subscribe_publication_inputs` 로 사건을 받는 서버 안 소비자. 브리지와 관측 입력이다 |
| 브리지 | 대시보드가 쓰는 사건 길 `GET /api/v1/auth/events`. `Server_account_dashboard_bridge` |
| 사람 Keeper | 계정의 사람이 만든 Keeper. 엔진 이름이 `kp-` 로 시작한다(`lib/auth_preview_keeper.ml:150`) |
| 운영자 Keeper | 운영자가 권한 상태에 등록한 Keeper |
| Member | 역할이 `Worker` 인 계정의 사람. Admin 도 Player 도 아니다 |
| 운영 보기 | 여러 Keeper 를 한꺼번에 싣는 운영자용 사건. `operator_snapshot`, `operator_digest` 같은 것 |
| 대상 | 사건을 보낼 때 고르는 세션 종류. `Sse.broadcast_target` |
| 주제 | 사건이 작업 공간 전체, Keeper 하나, 운영 보기 중 무엇에 대한 것인지. 이 RFC 가 더한다(D1) |
| 읽는 사람 | 한 Keeper 의 채팅·턴·도구 사건을 볼 수 있는 사람. 규칙은 §1.7 |
| 권한표 | 역할마다 가진 권한과 PAT 가 가질 수 있는 권한. `Masc_domain.has_permission` 이 역할을 보고, `Auth_gate.decide` 가 PAT 범위까지 본다 |
| 실행 화면 | 대시보드가 읽는 실행 현황. `/api/v1/dashboard/execution` 과 그 publication. Keeper 행은 운영 보기 행으로 만든다 |

## 0. 요약

- Keeper 사건은 허브의 `All`·`Observers`·presence 로 간다. 허브는 Keeper 의 주인을 보지 않는다.
- 이 사건을 받는 길은 계정의 누구나 연다(§1.1). 서버는 늘 다계정 RBAC 로 뜬다.
  - Observer 세션 두 길과 Presence 세션은 `CanReadState` 만 있으면 된다. Member 도 이 권한이 있다.
  - play 사건 길은 `CanPlayMachine` 토큰이면 된다. Player 손님도 가진다. 이 길은 Keeper 이름만 넘긴다.
- 그래서 Member 는 남의 Keeper 에 대한 이런 사건을 받는다.
  - 채팅, 턴 미리보기, 도구 호출, 승인을 기다리는 도구 입력(§1.3).
  - fusion 답의 앞부분(§1.3).
  - 운영 보기에 실린 모든 Keeper 의 자율 턴 답 앞부분과 최근 도구 이름. 사람 Keeper 도 들어 있다(§1.5).
- Member 는 같은 칸을 실행 화면 HTTP 로도 읽는다(§1.5).
- 운영자 TUI 는 사람 Keeper 사건을 받는다.
- 서버는 Keeper 사건을 받아 `workspace_dataset_changed` 로 다시 낸다(§1.4). 이 사건은 Keeper 이름과 채팅 operation id 를 싣고 모두에게 간다.
- 브리지는 사람마다 거르지만 문자열로 거른다(§1.6). 허브에는 lane_addons 만 보는 둘째 규칙도 있다(§1.7).
- 이 RFC 는 일곱 가지를 정한다.
  1. 허브로 보내는 사건은 모두 주제를 단다(D1). 주제는 `Workspace`, `Keeper k`, `Operators` 중 하나다. 보내기 함수와 훅 모두 필수 인자로 받는다. 주제는 다시 보내기 버퍼에도 남는다.
  2. 사건을 받는 길은 등록할 때 읽는 사람 함수를 낸다(D2). 함수는 권한표와 Keeper 읽기 규칙으로 판정한다. 실시간 전달과 다시 보내기 모두 이 함수로 거른다. 전달 잠금 안에서는 부르지 않는다.
  3. 서버가 다시 내는 데이터셋 사건은 데이터셋 값에서 주제를 고른다(D3).
  4. 브리지는 주제로 거른다(D4). 사건 이름 목록과 필드 이름 찾기를 지운다.
  5. 운영 보기는 운영자 Keeper 행에만 사적인 칸을 싣는다. 실행 화면은 어느 행에도 싣지 않는다(D5).
  6. 공유 풀은 하나다. 풀에 든 Keeper 는 `CanReadState` 를 가진 자격 모두가 원문까지 읽는다. 운영자 Keeper 는 설치 설정으로, 사람 Keeper 는 주인이 풀에 넣는다(D6).
  7. MCP 로 Keeper 를 읽거나 움직이는 도구와 resource 도 같은 판정 함수를 쓴다(D7). 도구 목록의 행마다 Keeper 칸을 적어서, 칸이 없는 새 도구는 컴파일되지 않는다. 사람 Keeper 가 자기 턴에서 다른 Keeper 를 고르면 주인의 범위로 판정한다. 운영자 Keeper 를 다루는 PAT 효과를 하나 더한다.
- Member 를 처음 들이기 전에 끝낸다.

## 1. 지금 서버가 하는 일

### 1.1 Keeper 사건을 받는 길은 계정의 누구나 연다

서버는 늘 다계정 RBAC 로 뜬다. 부팅은 처음 만들기, 다계정, 멈춤 중 하나로 정해진다(`lib/auth/authz_boot_mode_read.ml:204`). 그래서 아래 길은 모든 설치에 있다.

| 길 | 허브에 붙는 방식 | 들어가는 권한 | 좌표 |
|---|---|---|---|
| `GET /mcp?sse_kind=observer` | Observer 세션. MCP 세션 id 가 없으면 독립 세션, 있으면 그 MCP 세션에 붙는다 | `Read_auth` | `lib/server/server_mcp_transport_http.ml:860`, `:866` |
| `GET /ag-ui/events` | Observer 세션. payload 를 그대로 넘긴다 | `Read_auth`. MCP 세션 id 가 있어야 한다 | `lib/server/server_routes_http_common.ml:401`, `lib/server/server_mcp_transport_http_agui.ml:53` |
| `GET /events/presence` | Presence 세션 | `Read_auth` | `lib/server/server_routes_http_common.ml:410`, `lib/server/server_mcp_transport_http_agui.ml:150` |
| `GET /api/v1/play/events` | 외부 구독자. Keeper 이름만 넘긴다 | `CanPlayMachine` 토큰 | `lib/server/server_routes_http_routes_play_events.ml:165`, `:234` |

`GET /mcp/operator` 도 같은 등록을 쓴다. 이 길은 `CanAdmin` 이라 Admin 만 연다(`lib/server/server_routes_http_routes_frontend.ml:126`, `lib/server/server_routes_http_common.ml:75`).

`Read_auth` 길은 이렇게 통과한다.

1. `GET /mcp` 는 `Route_access.Mcp_transport` 로 등록돼 있다(`lib/server/server_routes_http_routes_frontend.ml:120`). 처리는 `Server_routes_http_common.handle_get_mcp`(`:254`)가 한다.
2. 이 함수는 `with_multi_account_mcp_gate`(`:232`)로 `Auth_gate.decide` 를 부른다. `Full` 프로필의 접근 종류는 `Read_auth` 다(`mcp_profile_access`, `:72`).
   - `/ag-ui/events` 와 `/events/presence` 도 같은 gate 를 `Read_auth` 로 지난다(`:401`, `:410`).
   - MCP 세션을 만드는 `POST /mcp` 도 같은 판정을 쓴다(`:291`). 그래서 Member 도 `/ag-ui/events` 에 쓸 세션 id 를 얻는다.
3. `Read_auth` 는 `Holds CanReadState` 다(`lib/auth_gate.ml:133`). `Worker` 도 `CanReadState` 를 가진다(`lib/types/types_auth.ml:503`).
4. 자격은 넷을 읽는다(`lib/auth_gate.ml:201`). 브라우저 세션 쿠키, PAT, 서비스 자격, Player 자격이다. Player 자격은 `CanReadState` 가 없어 여기서 막힌다.
   - GET 은 같은 출처이거나 Origin 이 없으면 쿠키가 통한다(`lib/auth/authz_browser_request.ml:151`).
   - PAT 는 범위에 읽기 권한이 있어야 한다(`lib/auth_gate.ml:260`).
   - 쿼리의 `token` 은 받지 않는다. `token` 이 없으면 `sse_kind=observer` 만으로는 쿼리 자격이 아니다(`lib/server/server_auth.ml:82`, `:126`).
5. 통과하면 `Request_principal.of_caller`(`lib/request_principal.ml`)가 그 호출자로 허브 신원을 만든다.
6. 허브는 검증된 자격을 그대로 받는다(`lib/sse.ml:496`). 역할은 다시 보지 않고 연결 속도 제한만 본다.

TUI 는 `/mcp` Observer 세션을 연다. 자격은 `--token`, `MASC_TOKEN`, 디스크의 로컬 운영자 세션 쿠키, 로컬 운영자 PAT 순서로 고른다(`lib/masc_tui/app/cmd_executor.ml:133`, `:154`). PAT 파일(`local-operator.pat`)은 `masc login` 이 쓴다(`bin/masc_cli_login.ml:392`).

### 1.2 허브는 Keeper 사건을 세션마다 거르지 않는다

- 허브는 세션마다 두 가지를 본다. 대상과 세션 종류가 맞는지(`session_kind_matches_target`, `lib/sse.ml:310`)와 `event_visibility`(`:329`)다.
- `event_visibility` 는 `workspace_dataset_changed` 중 `lane_addons` 만 가른다. 다른 사건은 모두 `Unrestricted` 다.
- 실시간 전달(`client_matches_target`, `:765`)과 다시 보내기(`event_matches_session`, `:359`)가 같은 두 검사를 쓴다.
- 실시간 전달은 잠금 하나(`delivery_fanout_mutex`)를 잡고 세션마다 사건을 넣는다(`:1104`). 세션 판정도 이 잠금 안에서 돈다.
- publication input 과 외부 구독자에게 알리는 일은 잠금을 푼 뒤에 한다(`:1187`, `:1197`). 외부 구독자 알림은 보내는 쪽 맥락에서 돌고, Eio 밖일 수도 있다(`:977`).
- 세션은 실시간 사건을 `Sse.take_delivery` 로 꺼낸다(`lib/server/server_mcp_transport_http_conn.ml:294`, `:300`).
- 다시 보내기는 다른 길이다. 연결할 때 `replay_after_for_session` 으로 읽어, 첫 사건 앞에 `Replayed` 로 끼운다(`lib/server/server_mcp_transport_http_conn.ml:282`, `lib/server/server_mcp_transport_http.ml:916`, `lib/server/server_mcp_transport_http_agui.ml:111`).
- 그래서 `All`·`Observers` 로 나간 Keeper 사건은 모든 Observer 세션에 간다. presence 로 나간 사건은 모든 Presence 세션에 간다.

### 1.3 Keeper 사건을 내는 곳

`lib/` 에서 `Sse.broadcast*` 를 부르는 `.ml` 은 41개다. 하나씩 읽어 Keeper 하나에 대한 사건을 내는 20곳을 골랐다. 사건 이름이 다른 모듈의 상수이면 그 상수를 따라갔다. 마지막 열은 payload 에 실리는 이름이다. 지표 라벨의 `keeper` 는 세지 않았다.

| 모듈 | 사건 | 대상 | Keeper 이름 필드 |
|---|---|---|---|
| `keeper/keeper_ask_broadcast.ml` | `keeper_asks_changed` | `All` | `name` |
| `keeper/keeper_chat_broadcast.ml` | `keeper_chat_appended`, `keeper_chat_operation_event` | `All`, `Observers` | `name` |
| `keeper/keeper_heartbeat_loop_in_turn_pulse.ml` | `keeper_heartbeat` | `All`, presence | `name` |
| `keeper/keeper_heartbeat_snapshot.ml` | `keeper_heartbeat` | `All`, presence | `name` |
| `keeper/keeper_hooks_agent_core.ml` | `keeper_turn_complete`, `keeper_turn_observation` | `All` | `name` |
| `keeper/keeper_msg_async_broadcast.ml` | `keeper_async_requests_changed` | `All` | `name` |
| `keeper/keeper_registry.ml` | `keeper_phase_changed` | `All` | `name` |
| `keeper/keeper_registry_broadcast.ml` | `keeper_composite_changed` | `Observers`, presence | `name` |
| `keeper/keeper_row_broadcast.ml` | `keeper_row_changed` | `Observers` | `name` |
| `keeper/keeper_runtime_journal_broadcast.ml` | `keeper_child_content_appended`, `keeper_native_tasks_appended` | `All` | `name` |
| `keeper/keeper_tool_approval_broadcast.ml` | `keeper_tool_approval_mode_changed`, `keeper_tool_approval_waits_changed` | `All` | `name` |
| `keeper/keeper_tools_agent_core_handler_telemetry.ml` | `keeper_tool_call` | `All` | `name` |
| `keeper/keeper_turn_broadcast.ml` | `keeper_turn_changed`, `keeper_turn_succeeded` | `Observers` | `name` |
| `keeper/keeper_waiting_inventory_broadcast.ml` | `keeper_waiting_inventory_changed` | `Observers` | `keeper_name` |
| `mcp_server_eio_call_tool.ml` | `keeper_tool_call` | `All` | `name` |
| `server/server_keeper_event_queue_broadcast.ml` | `keeper_event_queue_changed` | `Observers` | `keeper`(`lib/keeper_event_queue_changed_event.ml:4`) |
| `server/server_turn_preview_broadcast.ml` | `keeper_turn_preview_changed` | `Observers` | `name` |
| `keeper/keeper_approval_queue_projection.ml` | `approval:pending`, `approval:resolved`, `approval:summary_updated` | `All` | `payload.keeper_name` |
| `fusion/fusion_sink.ml` | `fusion_run_status` | `All` | `keeper`(`lib/fusion_core/fusion_run_registry.ml:352`) |
| `keeper/keeper_event_bridge.ml` | `agent_core:*` | `All`(구독 손실 알림은 `Observers`) | `agent_name` |

- `keeper_*` 사건은 17개 모듈에서 20종이 나온다.
- 같은 모듈의 `keeper_roster_changed` 는 Keeper 를 싣지 않는다(`lib/keeper/keeper_row_broadcast.ml:13`). 그래서 표에서 뺐다.
- `approval:pending` 은 도구 입력 전체를 싣는다(`lib/keeper/keeper_approval_queue_projection.ml:73`, `~include_input:true`).
- `fusion_run_status` 는 fusion 답의 앞 240바이트를 `summary` 로 싣는다(`lib/fusion/fusion_sink.ml:793`, `lib/fusion_core/fusion_run_registry.ml:366`).
- `Keeper_event_bridge` 는 에이전트 사건 버스 둘을 허브로 옮긴다(`lib/server/server_bootstrap_loops.ml:1691`).
  - 버스 사건 14종은 `"agent_core:" ^ event_type` 이 된다(`lib/keeper/keeper_event_bridge.ml:195`).
  - Custom 사건도 옮긴다. 이름이 `masc.` 로 시작하면 점을 쌍점으로 바꾼다(`lib/keeper/keeper_event_bridge.ml:234`). Keeper 가 내는 Custom 은 `masc.keeper.lifecycle` 과 `masc.keeper.native_posture_degraded` 다(`lib/keeper/keeper_event_publisher.ml:70`, `:102`).
  - 사건의 `agent_name` 은 Keeper 의 엔진 이름이 아닐 수 있다. Keeper 의 native 턴은 에이전트를 `agent_core-<runtime>` 으로 부른다(`lib/keeper/keeper_turn_driver.ml:3612`). 그 턴의 사건이 어느 Keeper 의 것인지는 사건의 caller scope(`Keeper_turn_scope`)가 말한다.
- Gate 사건(`approval_rules_changed`, `gate_mode_changed`)과 `agent_core:relay_dropped` 는 Keeper 하나에 대한 사건이 아니다.

세 모듈은 `Sse.broadcast` 를 함수 값으로 받아 둔다. 그래서 위 41개 파일 밖에서도 허브로 사건이 나간다.

- `Progress.set_sse_callback Sse.broadcast`(`lib/server/server_bootstrap_loops.ml:1647`): `notifications/progress` 를 보낸다. Keeper 턴의 task id 는 `keeper_turn_<이름>_<ms>` 다(`lib/keeper/keeper_turn.ml:609`). JSON-RPC 사건이라 에이전트 스트림에도 간다.
- `Mcp_server.set_sse_callback state Sse.broadcast`(`lib/server/server_runtime_bootstrap.ml:570`): `masc/broadcast` 와 `masc/board_post` 를 보낸다. 작업 공간 사건이다.
- `Dashboard_agent_core_bridge.set_broadcast_hook`(`lib/sse.ml:1406`): 에이전트 사건을 `Observers` 로 보낸다(`lib/runtime/dashboard_agent_core_bridge.ml:96`).

### 1.4 서버는 Keeper 사건을 받아 다시 낸다

- 관측 입력(`Server_observation_input`)은 publication input 이다(`lib/server/server_observation_input.ml:257`). presence 전용 사건과 운영자·Keeper 전용 lane_addons 사건 말고는 허브의 사건을 모두 받는다(`lib/sse.ml:925`).
- `Server_dashboard_observation_broadcast` 가 Keeper 사건을 관측으로 바꾼다(`lib/server/server_dashboard_observation_broadcast.ml:9`).
  - 채팅 operation 사건은 범위 `Operation { keeper_name; operation_id }` 가 된다.
  - 행·단계·턴·도구 호출 사건은 범위 `Keeper name` 이 된다.
- 관측은 `workspace_dataset_changed` 로 `Observers` 에 간다(`lib/workspace_dataset_event.ml:335`). payload 에 범위가 실린다. 곧 Keeper 이름과 operation id 다.
- Keeper 하나를 싣는 데이터셋도 셋 있다. `Keeper_metrics`, `Keeper_oauth_attempts`, `Memory_health` 다(`lib/workspace_dataset_event.ml:261`). `Keeper_metrics` 는 heartbeat 마다 나간다(`lib/keeper/keeper_types_support.ml:57`).
- 같은 관측 처리가 서버 캐시도 지운다(`lib/server/server_dashboard_observation_broadcast.ml:108`, `:111`). 그래서 관측 입력은 Keeper 사건을 계속 받아야 한다.

### 1.5 운영 보기는 모든 Keeper 의 답 앞부분을 싣는다

- `operator_snapshot` 은 그 작업 공간의 Observer 세션 모두에게 간다(`lib/server/server_dashboard_http_core_snapshot_refresh.ml:16`, `:35`). Keeper 를 넣어 만든다(`~include_keepers:true`, `:67`).
- Keeper 목록은 Keeper 폴더의 meta 파일 전부다. 권한으로 거르지 않는다(`lib/keeper/keeper_meta_store.ml:332`). 사람 Keeper 도 meta 파일이 있어서 들어간다. 엔진은 그 파일을 읽어 사람 Keeper 를 부팅한다(`lib/keeper/keeper_runtime.ml:182`).
- 행마다 `last_proactive_preview` 가 있다(`lib/operator/operator_control_snapshot.ml:473`). Keeper 가 예약 주기로 스스로 돈 마지막 턴의 답 앞부분이다(`lib/keeper/keeper_unified_metrics_result.ml:176`, `lib/keeper/keeper_unified_metrics_support.ml:272`).
- 행마다 최근 도구 이름(`latest_tool_names`, `recent_tool_names`)도 싣는다(`lib/operator/operator_control_snapshot_tool_audit.ml:66`).
- 행마다 자율 턴의 까닭(`last_proactive_reason`, `lib/operator/operator_control_snapshot.ml:467`)과 최근 지표 줄 원문(`recent_activity`, `:418`)도 싣는다. 까닭은 `unified:tools=[...]` 꼴로 도구 이름을 싣는다(`lib/keeper/keeper_unified_metrics_result.ml:153`).
- Keeper 의 단계·행·턴·채팅이 바뀌면 다시 만들어 보낸다(`lib/server/server_observation_refresh.ml:87`).
- `operator_digest` 도 같은 목록으로 Keeper 마다 주의 항목을 싣는다(`lib/operator/operator_digest.ml:293`). 답 앞부분과 도구 이름은 싣지 않는다.
- 브리지는 `operator_*` 를 Admin 에게만 보낸다. 허브는 거르지 않는다.
- 운영 보기는 HTTP 로도 나간다. `/api/v1/operator` 는 `CanAdmin` 을 본다(`lib/server/server_routes_http_routes_dashboard.ml:773`). 판정은 `Auth_gate.decide` 가 하고, 안에서 `holds` 를 부른다(`lib/auth_gate.ml:313`, `:326`).
  - 이 요청은 부를 때마다 새로 만드는 갈래로 간다(`lib/server/server_dashboard_http_core_operator_snapshot_http.ml:64`~`:78`). 따로 묻지 않으면 Keeper 행을 넣는다(`:67`~`:68`).
  - 새로 만들어도 Keeper 행은 부른 사람에 따라 달라지지 않는다.
- 실행 화면도 같은 칸을 싣는다.
  - `/api/v1/dashboard/execution` 과 `/api/v1/dashboard/execution/publication` 은 `Public_read` 라서 `CanReadState` 만 본다(`lib/server/server_routes_http_routes_dashboard.ml:615`, `:648`). Member 도 읽는다.
  - Keeper 행은 운영 보기 행으로 만든다(`lib/dashboard/dashboard_execution.ml:763`, `continuity_row_of_keeper` `lib/dashboard/dashboard_execution_builders.ml:225`). 도구 이름 두 칸과 `last_proactive_preview` 를 옮긴다(`:357`~`:358`, `:365`). `recent_output_preview` 에도 `last_proactive_preview` 를 넣는다(`:320`).
  - 이 칸을 그리는 화면은 없다. 대시보드에서 이 칸 이름을 읽는 `normalizeKeepers`·`keeperWorkPreview` 는 부르는 곳이 없다. TUI(`lib/masc_tui`)와 `apps/` 에는 읽는 곳이 없다.
- 운영 보기를 만드는 곳은 Keeper 종류를 가르지 않는다. 그래서 사람 Keeper 행에도 답 앞부분과 도구 이름 칸이 있다. Admin 은 지금도 그 칸을 읽는다. 사람 Keeper 의 사적인 내용은 주인만 읽는다는 규칙(§1.7)과 다르다(D5).
- Member 는 실행 화면으로 운영자 Keeper 의 칸도 읽는다. 운영자 Keeper 의 사적인 내용은 Admin 세션만 읽는다는 규칙(§1.7)과도 다르다(D5).

### 1.6 브리지는 거르지만 문자열로 거른다

- 브리지도 publication input 이다. 사건마다 `observer_event_visible_to` 로 거른다(`lib/server/server_account_dashboard_bridge.ml:155`). 목록에 없는 이름은 버린다.
- Keeper 사건 9종은 주인을 따진다. Keeper 이름은 `name`, `keeper`, `keeper_name` 순서로 찾는다(`event_keeper_name_of`, `:82`).
- 9종 중 4종(`keeper_lifecycle`, `keeper_compaction`, `keeper_handoff`, `keeper_guardrail`)은 그 이름으로 허브에 보내는 곳이 `lib/` 에 없다.
- `keeper_*` 21종(§1.3 의 20종과 명단 사건) 중 목록에 있는 것은 5종이다. 나머지 16종과 `agent_core:*` 는 주인에게도 가지 않는다.
- 승인 사건과 `operator_*` 는 Admin 에게만 보낸다(`:177`).
- `fusion_run_status` 와 `workspace_dataset_changed`(`lane_addons` 말고)는 모두에게 보낸다(`:186`, `:194`). 그래서 fusion 답 앞부분과 §1.4 의 Keeper 이름은 브리지로도 모두에게 간다.
- 모두에게 보내는 목록의 `verification_run_status`, `goal_verification_run_status`, `broadcast` 는 `lib/` 에 그 이름으로 보내는 곳이 없다. 에이전트 알림은 `masc/broadcast` 로 나가고, 목록에 없어 브리지가 버린다.
- 다시 연결하면 `replay_after_for_session` 으로 지난 사건을 읽고 같은 판정으로 거른다(`:316`).

### 1.7 읽는 사람 규칙은 두 곳에 있다

`Server_auth_context.check_keeper_access`(`lib/server/server_auth_context.ml:107`)가 정한다. 브리지는 `Private_read` 범위(`can_read_keeper_private`, `:118`)로 부른다.

- 운영자 Keeper 는 Admin 세션만 읽는다(`is_admin_session`, `:19`). Admin 이 PAT 로 오면 Admin 세션이 아니다.
  - 이 판정은 권한표의 `CanAdmin` 판정(`Auth_gate.holds`, `lib/auth_gate.ml:260`)과 같다. `CanAdmin` 은 Admin 역할만 가진다(`lib/types/types_auth.ml:499`). PAT 는 `CanAdmin` 을 가질 수 없다(`pat_effect`, `lib/auth_gate.ml:247`).
- 사람 Keeper 는 주인만 읽는다(`caller_owns_person_keeper`, `:95`). Admin 도 서비스 자격도 못 읽는다.
  - 다만 Librarian 같은 MASC 내부 작업의 실행 기록은 `CanAdmin` 만 본다. 사람 Keeper 를 위해 돈 실행도 Admin 모두가 목록(`Query.laneRuns`, `Query.laneRunsPage`)에서 그 Keeper 이름(`actor`)과 상태를 보고, `Query.laneRun` 으로 입력과 출력 원문을 읽는다. 운영자가 그대로 두기로 정했다(2026-12-31).
- 권한 상태에 없는 이름은 아무도 못 읽는다.
- 멈추기 범위(`Sandbox_or_stop`)에서는 사람 Keeper 도 Admin 이 다룬다.
- 브리지는 프레임마다 zone 을 다시 읽고 요청을 다시 판정한다(`lib/server/server_account_dashboard_bridge.ml:285`). 이 일은 연결마다 따로 도는 fiber 에서 한다.

허브에는 둘째 규칙이 있다.

- lane_addons 사건의 `Keeper_only` 다(`lib/sse.ml:353`). Admin 은 늘 읽고, Worker 는 세션 이름이 owner 와 같을 때 읽는다. Admin 이 사람 Keeper 를 못 읽는 위 규칙과 다르다.
- publication input 은 신원 없이 판정한다(`visibility_permitted None`, `lib/sse.ml:932`). 그래서 운영자·Keeper 전용 lane_addons 사건은 브리지에 닿지 않는다. 브리지의 lane_addons 판정(`lane_addons_visibility_permitted`, `lib/server/server_account_dashboard_bridge.ml:91`)은 그 사건을 실시간으로 받지 못한다.

### 1.8 사람 Keeper 는 엔진에서 돈다

- 부팅 정리는 `Active_person_keeper` 를 건너뛰지 않는다(`lib/server/server_bootstrap_loops.ml:2084`).
- 엔진도 사람 Keeper 를 부팅한다(`lib/keeper/keeper_runtime.ml:182`, `:556`).
- 그래서 §1.3 의 사건은 `kp-` 이름으로도 나온다.

### 1.9 의존 방향

- 허브와 Keeper 모듈은 루트 라이브러리 `masc` 에 있다(`lib/dune`, `include_subdirs unqualified`).
- 권한 상태 타입(`Authz_*`)은 아래 라이브러리 `masc.auth` 에 있다. 허브는 `Authz_types.Engine_name.t` 를 쓸 수 있다.
- 읽는 사람 규칙은 위 라이브러리 `masc.server` 에 있다. 허브는 이 규칙을 부를 수 없다. 그래서 길을 여는 서버가 규칙을 함수로 넘긴다(D2).
- `Progress`, `Mcp_server`, `Dashboard_agent_core_bridge` 는 허브를 부르지 않는다. 허브에 보내는 함수를 훅으로 받는다(`lib/progress.ml:142`, `lib/mcp_server.ml:1380`, `lib/runtime/dashboard_agent_core_bridge.ml:4`). 그래서 이 모듈들이 쓸 주제 타입은 허브 밖에 있어야 한다(D1).

## 2. 결정

### D1. 허브로 보내는 사건은 모두 주제를 단다

```ocaml
module About : sig
  type t =
    | Workspace
    | Keeper of Authz_types.Engine_name.t
    | Operators
end

val broadcast : about:About.t -> Yojson.Safe.t -> unit
val broadcast_to : about:About.t -> broadcast_target -> Yojson.Safe.t -> unit
val broadcast_presence : about:About.t -> Yojson.Safe.t -> unit
```

- `~about` 은 기본값이 없다. 새 사건을 보내려면 셋 중 하나를 골라야 컴파일된다. 보내기 함수 여섯이 모두 받는다(`lib/sse.mli:241`~`:267`).
- 훅도 같다. `Progress.set_sse_callback`, `Mcp_server.set_sse_callback`, `Dashboard_agent_core_bridge.set_broadcast_hook` 이 받는 함수는 `about:About.t -> Yojson.Safe.t -> unit` 이 된다. 훅 뒤의 생산자도 사건마다 주제를 고른다.
- `About` 은 허브 아래의 작은 모듈에 두고 허브가 다시 내보낸다. 훅을 가진 모듈이 허브를 부르지 않고 주제를 만들 수 있다(§1.9).
- `Sse.delivery` 에 주제를 싣는다. 다시 보내기 버퍼에도 같이 남는다.
- 대상은 그대로 둔다. 대상은 세션 종류를 고르고, 주제는 그 안에서 읽는 사람을 고른다. Keeper 사건은 Observer 와 Presence 둘로 가기 때문에 둘을 나눈다.
- 고르는 법:
  - §1.3 의 20곳과 Keeper 턴 진행 알림은 `Keeper k` 다.
  - 운영 보기와 `operator_*` 사건은 `Operators` 다.
  - 명단·Gate·작업·보드 사건과 `masc/broadcast` 는 `Workspace` 다.
- 이름을 `Engine_name.t` 로 읽지 못하면 보내지 않고 오류 로그를 남긴다. 그런 이름은 지금도 아무도 못 읽는다(§1.7).
- `Keeper_event_bridge` 는 Keeper 를 사건의 caller scope 에서 읽는다. `Keeper_turn_scope` 는 그 턴의 Keeper 를 엔진 이름으로 싣고, 범위가 있는 사건은 그 Keeper 의 `Keeper k` 다. `Workspace` 로 보내지 않는다. Keeper 가 턴 밖에서 일으킨 사건(감사 기록)은 Keeper 만 싣는 범위를 단다. 범위가 없는 사건만 에이전트 이름이 엔진이 돌리는 Keeper 인지로 고른다. 사건 이름 문자열로 가르지 않는다.
- 사건 JSON 꼴은 바꾸지 않는다. TUI 와 대시보드는 지금처럼 읽는다.
- 화면 쪽 고침의 `Account_observers` 대상(#57118)은 지운다. 사람 Keeper 미리보기 턴 사건은 `Keeper k` 를 단다.

### D2. 사건을 받는 길은 등록할 때 읽는 사람 함수를 낸다

```ocaml
~may_read:(About.t -> bool)
```

- 필수 인자다. 받는 곳은 여덟이다.
  - 세션 등록 네 곳: `/mcp` 독립 Observer(`lib/server/server_mcp_transport_http.ml:860`), `/mcp` 의 MCP 세션 스트림(`:866`, Observer 이거나 에이전트 스트림), `/ag-ui/events` Observer, `/events/presence`(§1.1 표).
  - 외부 구독자 네 곳: play 사건, 기계 스트림(`lib/server/server_routes_http_routes_machine_stream.ml:69`), tool 지표(`lib/server/server_tool_metrics_series_stream.ml:55`), model 지표(`lib/server/server_model_metrics_stream.ml:319`).
- 세션 길은 서버가 함수를 만든다.
  - 연결할 때 판정한 요청(`Auth_gate.request`)을 잡아 둔다. 부를 때마다 zone 을 다시 읽고 그 요청을 다시 판정해 지금의 자격을 얻는다. 브리지의 `active_auth` 와 같다(`lib/server/server_account_dashboard_bridge.ml:285`).
  - 연결할 때 받은 `Auth_gate.authenticated` 는 쓰지 않는다. 그 안의 역할은 연결한 때의 것이다. 그것으로 판정하면 Admin 에서 내려온 사람이 다시 붙을 때까지 운영 보기를 받는다.
  - `Keeper k` 는 다시 얻은 자격으로 `can_read_keeper_private` 를 불러 판정한다. 공유 풀(D6)도 이 판정 안에서 본다.
  - `Operators` 는 권한표로 판정한다. `Auth_gate.decide` 에 `Permission CanAdmin` 을 넘겨 `Ok` 면 참이다(`lib/auth_gate.ml:313`). 운영 보기를 HTTP 로 주는 `/api/v1/operator` 와 같은 판정이다(§1.5). Member 는 `CanAdmin` 이 없어서 받지 못하고, 권한표가 바뀌면 그대로 따라간다.
  - 세션 길은 연결할 때의 요청을 쥐고 있어서 요청을 받는 `decide` 를 쓴다. `authenticated` 만 받는 곳은 D6 이 내보내는 `Auth_gate.holds`(`lib/auth_gate.ml:260`)를 쓴다.
  - zone 을 믿을 수 없거나 요청이 판정을 통과하지 못하면 거짓이다.
- 허브는 `Workspace` 사건에는 이 함수를 부르지 않는다. 연결한 요청이 더는 받아들여지지 않으면 응답이 스스로 닫히고, 그래서 `Workspace` 사건도 멈춘다. 응답은 프레임을 쓰기 전과 keepalive 때 그 요청을 다시 판정한다(`Server_keeper_event_readers.still_admitted`).
- play 길은 그 토큰이 놀 수 있는 기계의 자리를 쥔 Keeper 만 참으로 한다(§6-4). `Operators` 는 거짓이다.
- 지표 스트림 둘은 사건을 깨우는 신호로만 쓴다(`is_invalidation`). 그래도 같은 함수를 받는다. 나중에 payload 를 넘겨도 새지 않는다.
- publication input 은 구독할 때 함수를 내지 않는다. 서버 안 소비자라서 사건을 지금처럼 모두 받는다. 바깥으로 다시 낼 때 주제를 달거나(D3), 사람마다 거른다(D4).
- 거르는 자리:
  - 실시간 사건은 세션이 꺼낼 때 `Sse.take_delivery` 가 거른다. 세션마다 따로 도는 fiber 에서 돈다.
  - 다시 보내기 함수(`replay_after_for_session`)도 읽는 사람 함수를 필수 인자로 받아 거른다. 함수 없이 읽는 다시 보내기는 없다.
  - 전달 잠금 안에서는 부르지 않는다. 부르면 사건 하나마다 세션 수만큼 zone 을 읽는 동안 모든 사건 전달이 멈춘다.
  - 걸러질 사건도 세션 스트림 자리를 쓴다. 지금도 모든 세션이 모든 사건을 받으니 스트림이 차는 정도는 같다.
  - 외부 구독자는 콜백을 부르기 전에 거른다. 이 알림은 Eio 밖에서 돌 수 있으니 함수는 멈추지 않아야 한다. zone 읽기는 파일을 읽지 않고 원자 값만 읽는다(`lib/auth/authz_zone.ml:207`, `lib/auth/authz_jsonl_file.ml:186`).

### D3. 서버가 다시 내는 데이터셋 사건은 데이터셋 값에서 주제를 고른다

- `Workspace_dataset_event` 가 `match` 로 주제를 고른다. 문자열로 가르지 않는다.
  - `Dashboard_observation` 의 범위가 `Keeper name` 이거나 `Operation { keeper_name; _ }` 이면 `Keeper k`.
  - `Keeper_metrics`, `Keeper_oauth_attempts`, `Memory_health` 는 `Keeper k`.
  - 나머지는 `Workspace`.
- 관측 입력은 Keeper 사건을 지금처럼 받는다. 서버 캐시 지우기(§1.4)는 그대로 돈다.

### D4. 브리지는 주제로 거른다

- 브리지는 연결한 사람마다 세션 길과 같은 `may_read` 를 만든다(D2). `Keeper k` 는 `can_read_keeper_private ~keeper:k` 로, `Operators` 는 `Auth_gate.decide` 에 `Permission CanAdmin` 을 넘겨 판정한다. 브리지는 지금도 프레임마다 zone 을 다시 읽고 요청을 다시 판정한다(§1.7).
- 실시간 사건은 publication input 이 받는 `external_event`(`lib/sse.ml:778`)의 주제로 거른다. 그래서 `external_event` 에도 주제를 싣는다.
- 다시 보내기는 그 `may_read` 를 `replay_after_for_session` 에 넘긴다(`lib/server/server_account_dashboard_bridge.ml:316`).
- Keeper 사건 이름 9개 목록과 `event_keeper_name_of` 를 지운다. `operator_*` 이름 목록도 주제로 바뀐다.
- `Workspace` 사건은 지금 목록을 그대로 쓴다. 목록에 없는 이름은 계속 버린다. 보내는 곳이 없는 세 이름(§1.6)은 목록에서 지운다.
- 주인은 지금 못 받던 16종과 `agent_core:*` 를 받는다(§6-2). 승인 사건은 §6-3 을 따른다.
- 대시보드는 사건 `type` 으로 topic 을 나눠, 그 topic 을 구독한 곳에만 넘긴다(`dashboard/src/core/observer.ts:285`). 모든 사건을 받는 구독자가 새 이름을 어떻게 다루는지는 층 3 에서 확인한다.

### D5. 운영 보기는 운영자 Keeper 행에만 사적인 칸을 싣고, 실행 화면은 싣지 않는다

- 운영자가 정했다(2026-12-04). 운영 보기의 사람 Keeper 행에서 사적인 칸만 뺀다. `CanAdmin` 은 사람 Keeper 의 사적인 내용을 읽는 권한이 아니다(§1.7).
- 뒤에 운영 보기에서도 이 다섯 칸을 모두 지웠다. 그리는 화면이 없었다. 그래서 아래의 종류를 가르는 판정(`operator_view_private_fields`)도 지금 코드에 없고, 어떤 Admin 도 운영 보기로 사적인 칸을 읽지 않는다.
- 사적인 칸은 Keeper 가 스스로 한 일과 말이다. 다섯이다(§1.5).
  - `latest_tool_names`, `recent_tool_names`: 최근 턴의 도구 이름.
  - `last_proactive_reason`: 마지막 자율 턴의 까닭. 도구 이름을 싣는다.
  - `last_proactive_preview`: 마지막 자율 턴의 답 앞부분.
  - `recent_activity`: 최근 지표 줄 원문.
- 나머지 칸은 둔다. 찾아서 멈추는 데 쓰는 칸(이름, 상태, 단계, 멈춤, 시간)과 런타임 측정값(턴 수, 문맥, `blocker`, 주의, `runtime_trust`, 도구 호출 수, 도구 기록의 출처와 시각)이다. `Sandbox_or_stop` 범위에서는 Admin 이 사람 Keeper 도 다룬다(§1.7).
  - `masc_operator_snapshot` 을 부른 사람이 읽지 못하는(`Private_read`) Keeper 의 행에서 `blocker`, 주의, `runtime_trust` 는 어떤 고장인지, 몇 번 이어졌는지, 누가 움직여야 하는지만 말한다. 턴·도구·제공자가 한 말은 그 Keeper 를 읽는 사람에게만 싣는다.
- SSE 는 작업 공간마다 운영 보기 하나를 만들어 받는 사람 모두에게 보낸다(§3.5). HTTP `/api/v1/operator` 는 요청마다 만들지만 Keeper 행은 부른 사람에 따라 달라지지 않는다(§1.5). 그래서 Keeper 행에는 받는 Admin 모두가 읽을 수 있는 칸만 싣는다. 운영자 Keeper 의 사적인 내용은 Admin 세션 모두가 읽는다. 사람 Keeper 의 것은 주인만 읽는다.
- 운영 보기를 만드는 곳에서 Keeper 마다 `Runtime_account_access.engine_keeper_admission` 으로 종류를 가른다. 엔진이 부팅을 판정할 때 쓰는 것과 같은 판정이다(`lib/keeper/keeper_runtime.ml:176`).
- 사적인 칸은 `Registered_operator_keeper` 만 싣는다. 나머지 네 갈래는 모두 뺀다. 사람 Keeper(`Active_person_keeper`, `Owner_disabled`), 등록되지 않은 이름(`Unregistered_keeper`), 권한 상태를 믿을 수 없을 때(`Authz_uncertain`)다. 다섯 갈래를 모두 적는 `match` 로 쓴다.
  - 권한 상태를 아직 싣지 않았거나 호스트 도구로 실었으면 모든 이름이 `Unregistered_keeper` 다(`lib/runtime/runtime_account_access.ml:502`). 호스트 도구로 싣는 것은 CLI 명령뿐이고, 운영 보기는 계정 권한 상태를 싣는 서버가 만든다.
- 뺀 칸은 빈 값으로 두지 않고 행에서 없앤다. 빈 도구 목록은 「도구를 부르지 않았다」로 읽힌다.
- 만드는 곳 한 곳에서 빼므로 HTTP `/api/v1/operator` 와 SSE `operator_snapshot` 이 같이 맞는다.
- 실행 화면의 Keeper 행은 사적인 칸을 하나도 싣지 않는다.
  - Member 가 읽는 길이라서 운영자 Keeper 의 칸도 실을 수 없다(§1.7).
  - `last_proactive_preview` 만 옮기던 `recent_output_preview` 와, 원천이 없는 `recent_input_preview` 도 뺀다.
  - 이 칸을 그리는 화면이 없어서(§1.5) 화면은 바뀌지 않는다.
- `operator_digest` 에는 사적인 칸이 없다. 고장은 운영 보기의 행과 같은 규칙으로 말한다.

### D6. 공유 풀은 하나이고, 풀에 든 Keeper 는 원문까지 읽힌다

- 운영자가 정했다(2026-12-04). 설정으로 전체 공유를 켤 수 있다. 공유 풀은 하나만 쓴다. 운영자 Keeper 는 설치 설정으로, 사람 Keeper 는 주인이 Keeper 마다 풀에 넣는다. 풀은 원문까지 읽는다.

#### 공유 풀과 판정

- 공유 풀은 `CanReadState` 를 가진 자격 전부다.
  - Admin, Member, 서비스 자격이 든다. 역할은 `Auth_gate.role_of` 가 정한다(`lib/auth_gate.ml:156`). 서비스 자격은 `Worker` 다. 권한은 `lib/types/types_auth.ml:499` 의 표를 따른다.
  - Player 는 `CanReadState` 가 없어서 빠진다.
  - PAT 는 `Read_state` 범위가 있어야 든다(`pat_effect`, `lib/auth_gate.ml:248`).
  - 판정은 `Auth_gate.holds caller CanReadState` 가 `Ok` 인지 본다(`lib/auth_gate.ml:260`). `holds` 는 `authenticated` 의 역할을 권한표로 보고, PAT 이면 범위에 그 권한의 effect 가 있는지도 본다.
  - `holds` 는 지금 `.mli` 에 없어서 내보낸다. `check_keeper_access` 는 요청이 아니라 `authenticated` 를 받으므로 요청을 받는 `decide` 는 쓸 수 없다.
- 풀에 드는 Keeper:
  - 운영자 Keeper: 설치 설정 `operator_keepers` 가 `everyone` 일 때.
  - 사람 Keeper: 주인이 그 Keeper 를 풀에 넣었고, 주인이 움직일 수 있을 때. 지금 판정은 주인의 상태를 보지 않는다(`lib/server/server_auth_context.ml:107`). 그래서 주인이 켜져 있고(`Authz_principal_state.is_active`, `lib/auth/authz_principal_state.mli:73`), store 가 포기한 해지로 붙잡혀 있지 않은지(`Authz_state.revocation`) 본다. 붙잡힌 주인은 자기 세션도 쓰지 못하고 풀에서 빼는 사건도 쓰지 못하기 때문이다.
- 판정(`check_keeper_access`):
  - `Private_read`: 지금 읽는 사람은 그대로 참이다. 운영자 Keeper 는 Admin 세션, 사람 Keeper 는 주인이다. Keeper 가 풀에 들었으면 풀의 자격도 참이다.
  - `Private_mutate`, `Sandbox_or_stop`, `Operator_admin`: 바뀌지 않는다. 풀의 사람은 턴을 보내거나 멈추지 못한다.
  - 범위와 Keeper 종류를 모두 적는 `match` 로 쓴다. 지금은 운영자 Keeper 에서 범위를 보지 않는다(`lib/server/server_auth_context.ml:109`). 그래서 범위마다 새로 적는다.
- 판정 함수의 꼴은 그대로다. 설정 값은 실린 runtime 설정에서 읽는다. 그래서 `Private_read` 를 쓰는 25곳(부록 A)과 사건 길(D2, D4)은 고치지 않아도 풀을 따른다.
- 사건 길은 부를 때마다 지금 zone 과 실린 설정 값으로 판정한다. 설정을 끄거나 주인이 빼면 다음 사건부터 풀의 사람에게 가지 않는다.
- Keeper 의 사적인 기록을 보내는 오래 열린 스트림도 frame 마다 다시 판정한다. 셸 출력(`/api/v1/dashboard/execute-output/:keeper`)과 ask 후속 스트림이다. 게이트가 판정한 요청과 그 Keeper 를 응답이 쥐고, 지금 zone 에서 다시 판정한다(`Server_keeper_event_readers.still_admitted`). 읽을 사람이 아니게 되면 스트림을 닫는다.

#### 풀이 읽는 것

- 풀에 든 Keeper 는 `Private_read` 로 판정하는 것을 모두 풀이 읽는다. 원문도 든다.
  - 채팅 기록. 턴마다 도구 인자와 결과를 담은 Trace 블록이 붙는다(`lib/server/server_dashboard_http_keeper_api_trace.ml:48`, `lib/server/server_dashboard_http_keeper_chat_history.ml:101`).
  - 실시간 채팅 사건. 추론과 도구 인자를 frame 마다 싣는다(`lib/server/server_keeper_chat_agui_projection.ml:406`, `:503`).
  - Keeper GET 길. 이 길은 `Private_read` 로만 판정한다(`lib/server/server_routes_http_routes_keepers.ml`). 그래서 raw trace, 프롬프트 캡처, 도구 호출과 결과, 기억 기록도 풀에 열린다.
  - 셸 출력(`/api/v1/dashboard/execute-output/:keeper`, `lib/server/server_routes_http_routes_dashboard.ml:146`).
- 도구 결과에 비밀값이 섞이면 풀 전체가 본다. 설정 주석, 사람 Keeper 스위치 설명, changelog 에 이것을 적는다.
- Keeper composite 의 `secret_projection` 도 같은 판정을 따른다. 이 칸은 비밀값 없이 env 이름과 비밀 폴더·파일 mount 경로를 싣는다(`lib/keeper/keeper_secret_projection.ml:420`). 운영자가 정했다(2026-12-04).

#### 운영자 Keeper — 설치 설정

- `runtime.toml` 의 새 절이다. 운영 값은 코드가 아니라 TOML 에 둔다.

  ```toml
  [keeper_readers]
  # everyone: 계정의 모두가 운영자 Keeper 를 원문까지 읽는다. 도구 결과에 섞인 비밀값도 보인다.
  operator_keepers = "admins"   # 또는 "everyone"
  ```

- 저장소 `config/runtime.toml` 은 바이너리에 든다(`lib/embedded_config/dune:30`). 여기에 `"admins"` 를 적는다.
  - 설치의 runtime.toml 에 절이 없으면 바이너리에 든 값을 읽는다.
  - 코드에는 기본값이 없다.
- runtime 설정을 실을 때 같이 싣는다. `system_one`, `admission_allowances`, `official_client_seats` 를 싣는 자리다(`set_loaded`, `lib/runtime/runtime.ml:1104`).
  - 편집기로 저장하면 저장 함수가 검사한 설정을 `set_loaded` 로 다시 싣는다(`commit_config_text_locked_attempt`, `lib/runtime/runtime.ml:3129`). 다시 띄우지 않아도 판정이 바뀐다.
  - 손으로 쓴 값은 다시 띄울 때 실린다. 편집기, setup 같은 곳이 다음에 runtime.toml 을 저장할 때도 실린다. 서버는 손으로 고친 것을 알아채지 못한다(`lib/server/server_runtime_config_broadcast.mli:17`).
  - 판정은 실린 값을 읽는다. 파일을 읽지 않는다(D2).
- 모르는 값은 싣지 않는다.
  - runtime.toml 을 읽을 때마다 이 절도 읽는다. 설정 파서가 이 절을 `Runtime_keeper_readers.parse` 에 맡긴다(`lib/runtime/runtime_toml.ml`).
  - 모르는 값이 있으면 `Runtime_toml`로 파일을 읽는 모든 곳에서 오류가 난다.
  - 편집기 저장도 같은 읽기로 검사한다(`validate_save_text`). 모르는 값이면 저장이 실패하고 실린 값은 그대로다.

#### 사람 Keeper — 주인이 넣는다

- 권한 상태의 Keeper 기록(`Authz_keeper_state.keeper`)에 `readers` 칸을 더한다. `Owner_only` 와 `Shared_pool` 둘이다. 만들 때는 `Owner_only` 다.
- 주인이 바꾸면 권한 로그에 Keeper 사건 `Readers_set { keeper_id; readers }` 가 남는다.
  - Runtime 을 주는 `Assigned` 와 같은 꼴이다(`lib/auth/authz_keeper_event.mli:49`).
  - `Assigned` 는 쓴 사람과 Keeper id 로 Keeper 를 찾는다(`lib/auth/authz_keeper_state.ml:158`). 그래서 주인이 아닌 사람이 쓰면 「만들지 않은 Keeper」로 거절된다. 꺼진 주인도 쓰지 못한다. `Readers_set` 도 같게 한다.
  - Admin 은 남의 사람 Keeper 를 넣지도 빼지도 못한다. `CanAdmin` 은 사람 Keeper 의 사적인 내용을 읽는 권한이 아니다(D5).
  - `apply` 는 쓴 사람과 사건의 모든 짝을 적는다(`lib/auth/authz_keeper_state.ml:184`). 새 사건에도 서비스 자격, 로컬 운영자, cron 이 쓴 갈래를 하나씩 적는다.
- 주인이 쓰는 길은 `Assigned` 를 쓰는 길 옆에 둔다.
  - HTTP `POST /api/v1/auth/keepers/readers`. `/api/v1/auth/keepers/assign` 옆이다(`lib/auth_preview_keeper.ml:7`).
  - MCP 도구 `masc_my_keeper_readers`. `masc_my_keeper_assign` 옆이다(`lib/server/server_person_mcp.ml:70`).
  - 대시보드 개인 Keeper 화면의 스위치. 원문까지 열린다는 것을 스위치 옆에 적는다.
- `Readers_set` 은 외부 store 에 intent 를 남기지 않는다. 그래서 base path 를 백업에서 되돌릴 때, 백업 뒤에 intent 를 남기는 기록이 하나도 없었으면 백업 뒤에 주인이 뺀 Keeper 가 풀에 다시 들어간다.
  - 그런 기록(해지, 끄기 같은 줄이는 사건)이 하나라도 있었으면 store 의 마지막 `Committed` 가 되돌린 log 에 없다(`Commit_not_in_log`). 그러면 boot 가 `Multi_account_uncertain` 으로 시작하고, 운영자가 풀 때까지 아무것도 읽지 않는다.
  - 다시 들어간 뒤의 턴은 주인이 다시 뺄 때까지 풀이 읽는다. 대시보드의 「공유 풀」 표시로 주인이 알아챈다(6b).
  - 그 Keeper 의 기록과 base path 의 나머지도 백업 때로 돌아간다. 운영자 Keeper 의 `operator_keepers` 설정은 설정 폴더가 base path 아래일 때만 같이 돌아간다. `MASC_CONFIG_DIR` 은 runtime.toml 을 다른 곳에 둘 수 있다.
  - 막으려면 외부 store 에 Keeper subject 를 더하고, 풀에서 빼는 사건을 줄이는 사건(design 8.3)으로 적어야 한다. store 의 줄, 취소 사건, 붙잡기 규칙이 같이 바뀐다. 이 RFC 는 하지 않고, Member 가 공유 풀을 쓰기 시작하면 한다(§6-9).
- 옛 빌드는 이 사건을 읽지 못해 적용을 거절한다(`Unknown_event`, `lib/auth/authz_keeper_event.mli:65`, `lib/auth/authz_state.ml:808`). 그래서 이 사건을 쓴 뒤에는 옛 빌드로 내려가지 않는다. changelog 의 Upgrade notes 에 적는다.

#### D6 이 바꾸지 않는 것

- 실행 화면과 운영 보기의 칸. 풀에 든 Keeper 라도 D5 대로다(§3.12).
- `Operators` 주제와 `/api/v1/operator`. 그대로 `CanAdmin` 이다.
- Keeper 읽기 규칙을 부르지 않는 읽기 다섯.
  - 보드 독자(`lib/server/server_auth.ml:811`), 직접 요청 상대(`lib/server/server_account_dashboard_bridge.ml:233`), 첨부(HTTP 는 `lib/server/server_routes_http_routes_attachments.ml:649`, MCP 는 `masc://attachments/{id}`)는 `visible_keeper_names` 로 가른다. Admin 은 자기 Keeper 와 운영자 Keeper 를, Member 는 자기 Keeper 만 갖는다(`lib/keeper_access.ml`).
  - MCP resource `masc://world-memory/log` 와 게시 artifact 의 호스트 정보(`lib/server/server_routes_http_routes_published_artifacts.ml:102`)는 Admin 인지로 가른다.
    - Keeper memory 와, world memory resource 가 싣는 Keeper 의 비공개 사실·출처·변경은 `Private_read` 로 판정한다(D7).
  - 그래서 풀의 사람은 공유된 Keeper 의 채팅은 읽어도 그 첨부는 열지 못한다. 필요해지면 첨부도 같은 판정으로 옮긴다.
- 주인인지로만 가르는 읽기 하나.
  - 주인이 미리보기에서 나눈 대화 기록(`/api/v1/auth/keepers/conversation`, `masc_my_keeper_conversation`)은 주인의 namespace 에 있고 주인만 읽는다. 풀의 사람은 `Keeper k` 주제로 두 가지만 받는다. 대화가 늘었다는 알림(`keeper_chat_appended`, 내용 없음)과 답의 끝 240바이트까지 담은 진행 frame 이다. 주인의 메시지와 답 전체는 받지 않는다.

### D7. MCP 로 Keeper 를 읽거나 움직이는 길도 같은 판정을 쓴다

- 운영자가 정했다(2026-12-05). MCP 도구와 resource 도 HTTP 와 같은 함수로 부른 쪽을 판정한다. 사람 Keeper 가 자기 턴에서 다른 Keeper 를 고르면 주인을 부른 쪽으로 본다. 운영자 Keeper 를 다루는 PAT 효과를 하나 더한다.

#### 부른 쪽 값

- 판정은 HTTP 와 같은 함수로 한다. 층 8a 에서 이 함수는 `Keeper_access.check`(`lib/keeper_access.ml`)가 됐다. HTTP 길은 gate 가 인증한 caller 를 `Caller` 로 감싸 묻는다(`Server_auth_context.check_keeper_access`).
  - 이 함수는 `Auth_gate`, 권한 상태, 실린 runtime 설정만 쓴다. `lib/server` 의 다른 것은 쓰지 않는다.
  - 그래서 이 함수와 부른 쪽 값 타입은 `Auth_gate` 와 같은 `masc` 라이브러리로 내린다.
  - 범위 타입과 Keeper 칸 타입은 더 아래에 둔다. 도구 목록(`masc.masc_tool_dispatch`)이 이 타입으로 칸을 적는데, `masc` 가 도구 목록을 쓰기 때문이다(`lib/auth_gate.ml:127`). 층 1 의 `masc.sse_about` 처럼 작은 라이브러리로 둔다.
  - 범위 타입은 `masc.keeper_access_scope`(`lib/keeper_access_scope/`)다. `masc.auth` 도 도구 목록 라이브러리에 기대므로, 이 라이브러리는 권한 타입을 쓰지 못하고 아무 라이브러리에도 기대지 않는다. `masc` 가 다시 내보낸다.
- 이 함수는 `Auth_gate.authenticated` 대신 「부른 쪽 값」을 받는다. Keeper 를 고르는 handler 는 이 값을 필수 인자로 받는다. 넘기지 않는 곳은 컴파일되지 않는다.

| 갈래 | 만드는 곳 | 판정 |
|---|---|---|
| `Caller` | HTTP 길, MCP executor, stdio. 부를 때마다 받아들인 자격(`Auth_gate.authenticated`)으로 만든다 | 지금 HTTP 규칙 그대로 |
| `Person_keeper_turn` | 사람 Keeper 의 턴. 턴을 시작할 때 `Runtime_account_access.engine_keeper_admission` 이 `Active_person_keeper` 로 답한 턴이다(`lib/runtime/runtime_account_access.mli:373`). 값에는 턴을 도는 Keeper 이름을 싣는다 | 아래 「사람 Keeper 의 턴」 |
| `Operator_keeper_turn` | 운영자 Keeper 의 턴 | Admin 세션 규칙으로 판정한다. 운영자 Keeper 는 모두 다루고, 사람 Keeper 는 멈추기와 풀에 든 Keeper 읽기만 한다(§6-7) |
| `Unresolved_turn` | `engine_keeper_admission` 이 `Owner_disabled`, `Unregistered_keeper`, `Authz_uncertain` 으로 답한 턴 | 늘 거짓이다 |

- MCP executor 는 `Request_principal.t` 를 받는다. 그 안의 `caller` 가 서버가 들인 `Auth_gate.authenticated` 다.
- stdio 는 붙을 때가 아니라 부를 때마다 자격을 판정한다. 붙을 때 한 번 읽은 역할을 계속 쓰지 않는다(D2 와 같다).
- handler 를 부르는 callback 도 이 값을 넘긴다. lane evidence 의 전달 callback(`Lane_addon_runtime.register_delivery_handler`, `lib/lane_addon/lane_addon_runtime.mli:13`)처럼 지금 `~caller:string` 만 받는 것은 타입을 바꾼다.
- Keeper 의 턴은 HTTP 문을 지나지 않는다. 지금은 턴을 도는 Keeper 이름으로 부른다(`Own_turn`, `lib/keeper/keeper_tool_surface.ml:806`).

#### 사람 Keeper 의 턴

- 주인을 부른 쪽으로 보되, 세션도 PAT 도 아닌 사람으로 본다.
- 주인의 사람 Keeper 는 주인이 지금 가진 범위가 참이다. `Private_read`, `Private_mutate`, `Sandbox_or_stop` 이다(`Keeper_access.check_person_turn`, `lib/keeper_access.ml`). 그래서 주인의 다른 Keeper 에는 지금처럼 위임한다.
- 풀에 든 Keeper(D6)는 주인이 `CanReadState` 를 가지면 `Private_read` 가 참이다. 주인의 역할은 권한 상태에서 읽는다. 그래서 `Auth_gate.role_of` 를 내보낸다.
- 주인은 판정할 때 같은 `state` 에서 찾는다(`Authz_keeper_state.engine_owner`). `engine_keeper_admission` 은 따로 실린 사본을 읽으므로 주인을 거기서 가져오지 않는다. 그때 그 Keeper 의 주인이 사람이 아니면 거짓이다.
- 주인이 움직일 수 있어야 한다. 켜져 있고, store 가 포기한 해지로 붙잡혀 있지 않아야 한다. 그런 주인은 자기 세션도 PAT 도 쓰지 못하기 때문이다(D6 의 풀과 같다).
- 그 밖은 거짓이다. 주인이 Admin 이어도 Admin 세션처럼 보지 않는다.
  - Admin 의 PAT 를 Admin 세션처럼 보지 않는 것과 같은 까닭이다(§3.15). 사람 Keeper 가 운영자 Keeper 를 움직이려면 따로 켜는 길이 있어야 한다. 이 RFC 는 그 길을 만들지 않는다.
- 운영자 Keeper 사이 위임은 지금처럼 된다.

#### 이름

- 부른 쪽의 이름을 자격에 묶는다.
  - 이름은 `Auth_gate.actor_of_principal` 하나로 짓는다. 사람은 user id, 서비스는 service id 다. 그래서 한 자격은 HTTP 와 stdio 에서 같은 이름을 갖는다.
  - Bearer, 쿠키 세션, stdio 모두 `tools/call` 인자의 `_agent_name` 을 자격의 이름으로 바꾼다(`Mcp_actor_injection`). 인자가 없는 부름에도 넣는다. 클라이언트가 보낸 `_agent_name` 은 판정에도 기록에도 쓰지 않는다.
  - 도구가 대상으로 받는 `agent_name` 은 그대로 둔다. 부른 사람의 이름이 아니다.
  - Managed_agent profile 은 projection 의 선언 schema 를 이름 표식 없이 검사한다. 그 이름으로 `Agent_name` 인자를 채우고, 다시 만든 인자에 표식을 돌려 넣는다.
- Keeper 를 고르는 인자는 판정 전에 한 번 `Keeper_id.Keeper_name.of_string` 으로 바꾼다(`lib/keeper_registry/keeper_id.mli:17`, `type t = private string`).
  - 지금 handler 는 이름을 네 가지로 다룬다. 그대로 쓰기, 앞뒤 공백 지우기, 공백을 지우고 경로로 잇기, 빈 이름과 `/` 만 막기다.
  - handler 는 `Keeper_name.t` 를 받고 자기 trim 을 버린다. resource URI 조각과 `masc_schedule_update` 의 새 `keeper_name` 에도 같은 함수를 쓴다.
  - 판정한 이름을 handler 에 넘긴다. handler 는 원래 문자열을 다시 읽지 않는다.
  - Keeper 이름으로 바꿀 수 없는 인자는 Keeper 를 고르는 도구에서 거절한다. 앞뒤 공백이나 대소문자가 다른 이름도 그렇다.
- `masc_agent_timeline` 처럼 Keeper 와 Keeper 가 아닌 agent 를 다 받는 도구는, executor 가 대상을 Keeper 와 agent 로 갈라 넘긴다.
  - Keeper 인지는 Keeper meta 저장소가 정한다.
  - handler 는 Keeper 갈래에서만 Keeper 의 채팅을 읽는다.

#### 도구마다 적는 Keeper 칸

- 도구 목록(`lib/tool/tool_catalog_entries.ml`)의 행마다 Keeper 칸을 적는다.
  - 행을 만드는 함수가 이 칸을 필수 인자로 받는다. 칸을 적지 않은 새 도구는 컴파일되지 않는다. MSX 도구처럼 목록을 만들어 붙이는 행도 같다.
  - resource 는 resource 를 고르는 `match` 가 같은 칸을 돌려준다.
- 칸은 일곱 중 하나다.

| 칸 | 뜻 | 판정 |
|---|---|---|
| `No_keeper` | Keeper 의 원문을 싣지 않고 Keeper 를 움직이지 않는다. 상태 칸은 실어도 된다 | 하지 않는다 |
| `Names_keeper` | 인자 하나가 Keeper 이름이다. 칸에 인자 이름과 범위를 적는다 | executor 가 이름을 바꿔 판정하고, 판정한 이름을 handler 에 넘긴다. 거짓이면 부르지 않고 거절한다 |
| `Names_keeper_or_agent` | `Names_keeper` 와 같고, 그 인자에 Keeper 가 아닌 agent 의 이름도 온다 | Keeper 이름이면 `Names_keeper` 처럼 판정한다. agent 는 원문이 없으니 판정하지 않는다 |
| `Names_keeper_maybe_unregistered` | `Names_keeper` 와 같고, 아직 없는 Keeper 의 이름도 온다. 그것을 허락하는 인자의 이름도 칸에 적는다 | 그 인자가 `true` 이고 부른 쪽에 `CanAdmin` 이 있으면 없는 Keeper 도 지나간다. 그 밖에는 `Names_keeper` 와 같다 |
| `Resolves_keeper` | 목록, schedule id, 확인 토큰처럼 다른 인자가 Keeper 를 가리킨다 | handler 가 Keeper 를 찾은 뒤 부른 쪽 값으로 판정한다 |
| `Carries_keepers` | 여러 Keeper 의 행이나 Keeper 의 원문 칸을 싣는다 | handler 가 부른 쪽 값으로 못 읽는 Keeper 의 행이나 원문 칸을 뺀다. 무엇을 빼는지는 아래 표에 도구마다 적는다 |
| `Own_keepers` | 부른 사람 자신의 Keeper 만 고른다. Keeper 가 자기 턴에서 부르는 도구는 그 턴의 Keeper 다 | 하지 않는다. handler 가 부른 사람이나 턴의 Keeper 로 찾는다 |

- 선택 인자가 없으면 Keeper 를 고르지 않은 것이다. 인자가 없을 때 다른 Keeper 를 고르는 도구는 `Resolves_keeper` 로 적는다.
- 아직 없는 Keeper 를 고르는 부름은 `CanAdmin` 을 요구한다. `masc_keeper_up` 으로 새로 만드는 것과 `masc_schedule_create`·`masc_schedule_update` 의 `allow_unregistered_keeper` 다. HTTP 의 Keeper 만들기와 같다.
  - 그렇게 만든 예약은 `CanAdmin` 을 가진 부름만 읽는다. 아직 주인이 없는 Keeper 라서, 만든 사람도 못 읽으면 아무도 그 예약을 찾지 못한다.
- HTTP 경로의 권한 키(`channel_gate` 같은 `Server_route.Tool` 의 이름)는 MCP 도구가 아니다. 도구 목록에서 따로 두고 칸을 적지 않는다. 그 경로가 Keeper 를 다루면 경로가 판정한다(D4).
- PAT 로 Keeper 를 바꾸는 도구는 HTTP 처럼 PAT 범위에 `Manage_own_keeper` 도 있어야 한다.
  - 바꾸는 도구는 Keeper 칸이 `Names_keeper`·`Names_keeper_maybe_unregistered`·`Resolves_keeper` 이고 범위가 `Private_read` 가 아닌 도구다. `Carries_keepers` 는 읽는 도구다.
  - 도구 목록의 `readonly` 값은 보지 않는다. 그 값은 비어 있을 수 있고, runtime 이 덮어쓴다(`lib/tool/tool_dispatch.ml`의 `publish_spec`).
  - HTTP 의 Keeper 하위 경로도 안전하지 않은 method 에만 이 효과를 본다(`Keeper_access.pat_allows_keeper_mutation`, `lib/keeper_access.ml`).
  - 턴을 보내는 HTTP 길(chat/stream, AG-UI 실행)은 method 를 보지 않는다. 운영자 Keeper 에서는 판정이 이 효과를 본다(아래 PAT 효과). 사람 Keeper 에서는 지금 `Use_tool` 만 본다. 사람 Keeper 에서도 MCP 의 `masc_keeper_delegate` 처럼 PAT 범위에 `Manage_own_keeper` 가 있어야 한다(§6-8).
- 행을 통째로 빼는 본보기는 `Query.keeperTurns` 다(`lib/graphql_keepers.ml` 의 `read_keeper_turns`).

#### 도구와 범위

- 표에 없는 도구는 `No_keeper` 나 `Own_keepers` 다.
- 구현 층에서 행마다 칸을 적다가 이 표와 다르면 이 표를 고친다.

| 칸 | 범위와 하는 일 | 도구·resource |
|---|---|---|
| `Names_keeper_or_agent` | `Private_read` | `masc_agent_timeline` |
| `Names_keeper_maybe_unregistered` | `Private_mutate` | `masc_schedule_create` |
| `Names_keeper` | `Private_read` | `masc_keeper_delegate_status`, `masc_keeper_delegate_list`, `masc://keepers/{keeper}/memory`, `masc://keepers/{keeper}/memory/health` |
| `Names_keeper` | `Private_mutate` | `masc_keeper_msg`, `masc_keeper_delegate`, `masc_keeper_delegate_cancel`, `keeper_name` 을 준 `masc_lane_evidence` |
| `Names_keeper` | `Sandbox_or_stop` | `masc_keeper_sandbox_start`, `masc_keeper_down` |
| `Names_keeper` | `Operator_admin` | 있는 Keeper 를 켜는 `masc_keeper_up`, `masc_keeper_clear`, `masc_keeper_reset`, `masc_operator_board_attention_quarantine_requeue` |
| `Resolves_keeper` | 원소마다 `Private_read`. 거짓인 원소는 지금 있는 원소별 오류로 답한다 | `masc_keeper_delegate_status_many` |
| `Resolves_keeper` | wake 대상에 `Private_read`. `masc_schedule_notes_list` 는 schedule 행이 지워져 wake 대상을 모르면 거절한다. note 는 행보다 오래 남고 wake 대상을 적지 않는다 | `masc_schedule_get`, `masc_schedule_notes_list` |
| `Resolves_keeper` | 지금 wake 대상과 새 wake 대상 모두에 `Private_mutate` | `masc_schedule_update` |
| `Resolves_keeper` | wake 대상에 `Private_mutate` | `masc_schedule_cancel`, `masc_schedule_note_add` |
| `Resolves_keeper` | 멈출 Keeper 마다 `Sandbox_or_stop`. 이름 없이 모두를 멈추는 꼴도 Keeper 마다 판정하고, 하나라도 거짓이면 거절한다 | `masc_keeper_sandbox_stop` |
| `Resolves_keeper` | 실행할 행동마다. 메시지는 `Private_mutate`, 진단은 `Private_read` 다. 복구는 Keeper 를 내렸다 다시 켜므로 `masc_keeper_up` 처럼 `Operator_admin` 이다 | `masc_operator_confirm` |
| `Resolves_keeper` | 사람 Keeper 한 명만 읽는 인스턴스면 그 Keeper 에 판정한다(D6). 읽는 도구는 `Private_read`, 움직이는 도구는 `Private_mutate` 다 | 읽기: `masc_lane_observe`, `masc_lane_action_status`, `masc_lane_updates`. 움직이기: `masc_lane_attach`, `masc_lane_detach`, `masc_lane_act`, `masc_schedule_lane_act_create`, `masc_schedule_lane_act_update` |
| `Carries_keepers` | 못 읽는 Keeper 의 행을 뺀다(`Private_read`) | `masc_keeper_waiting_inventory`, `masc_schedule_list`, `masc_lane_inspect`·`masc_lane_slice` 의 인스턴스 행, world memory 의 claims·facts·digest·log resource 와 `keeper_workspace_memory_read` |
| `Carries_keepers` | 행은 남기고 원문 칸을 뺀다(`Private_read`) | `masc_keeper_status`: 도는지, 언제 돌았는지, 어떻게 맞췄는지만 답하고 뺀 칸의 이름을 `withheld` 로 알린다. 원문이 실리는 칸이 여럿이고 늘어나서, 뺄 칸이 아니라 남길 칸을 적는다. `/api/v1/gate/keeper-status`·`/api/v1/gate/keeper-sandbox-status` 도 같은 답이다 |
| `Carries_keepers` | 행은 남기고, 고장은 종류와 횟수와 움직일 사람만 말한다(`Private_read`) | `masc_keeper_list`, `masc_operator_snapshot`, `masc_operator_digest` |
| `Carries_keepers` | 행은 남기고 설정·호스트 경로 칸을 뺀다(`Sandbox_or_stop`) | `masc_keeper_audit`: 뺀 칸의 이름을 `withheld` 로 알린다. 작업 공간의 경로(`roots`)는 어느 Keeper 의 것도 아니어서 `CanAdmin` 을 가진 자격에만 싣는다. `masc_keeper_status` 의 `sandbox_live`·`execution_context`·`history_internal`·`evidence_dir` |
| `Carries_keepers` | 선물은 막지 않는다. 받는 Keeper 를 못 읽으면 답에서 그 잔액(`to_balance_milli`)을 뺀다(`Private_read`) | `keeper_candle_gift` |

- `masc_keeper_waiting_inventory` 와 `masc_operator_snapshot` 의 운영자 확인 행은 `CanAdmin` 을 가진 자격에만 싣는다. 확인 도구가 `CanAdmin` 이라서다. 그 자격이 없으면 행도 없고, `masc_operator_digest` 를 포함해 어느 수에도 세지 않는다. 확인 기록을 읽지 못했다는 말도 하지 않는다.
- 예약은 깨어날 Keeper 를 읽는 사람이 읽는다. lane 동작 예약은 그 설치를 읽는 사람이 읽는다. 모두의 설치면 누구나, Keeper 하나의 설치면 그 Keeper 를 읽는 사람, 운영자 전용 설치면 관리자다. 취소와 메모에는 그 설치를 쓸 권한이 든다. 예약을 싣는 길은 모두 이 판정 하나(`Tool_schedule.schedule_readable_by`)를 부른다.
  - 대기 목록을 Keeper 마다 읽는 길(`/api/v1/keepers/{keeper}/waiting-inventory`, `Query.keeperWaitingInventory`, `Query.keeperTurns`, `Keeper.activeTurn`)도 그렇다. 만든 Keeper 는 읽고 깨어날 Keeper 는 못 읽는 사람에게는 그 예약의 행이 없고, 개수와 상태와 시각에도 나타나지 않는다. 운영자 확인 행도 위와 같이 가른다. 저장소는 여러 사람이 함께 한 번 읽고, 예약과 운영자 확인은 읽는 사람마다 놓는다.
  - 읽는 판정은 lane 을 붙이거나 떼는 일이 끝나기를 기다리지 않는다. 예약을 만들고 바꾸는 판정은 기다린다.
- `masc_keeper_list`·`masc_keeper_status`·`masc_keeper_audit` 의 `name`(·`names`)은 고르는 인자가 아니라 거르는 인자다. executor 는 이 이름으로 부름 전체를 거절하지 않는다.
- `masc_keeper_delegate_*` 는 지금도 맡긴 사람만 자기 일을 본다. D7 의 판정은 그 위에 더한다.

#### 운영자 Keeper 를 다루는 PAT 효과

- 운영자가 정했다(2026-12-05).
- `masc mcp-config` 가 운영자 자신의 MCP 클라이언트에 주는 PAT 는 Admin 이 아니다(`Authz_local_operator.mcp_pat_scope`). 이 효과가 없으면 그 클라이언트는 D7 뒤에 MCP 로 운영자 Keeper 를 다루지 못한다.
- 새 효과 `Manage_operator_keeper` 를 `Authz_types.Effect` 에 더한다. 라벨은 `manage_operator_keeper` 다. `is_management` 갈래에 둔다.
- 판정은 PAT 범위가 이 효과를 이름으로 적었을 때만 센다(`Effect_scope.Only`). `All` 은 세지 않는다.
  - `Effect_scope.mem` 은 `All` 에 모든 효과가 든다고 답한다(`lib/auth/authz_scope.ml:49`). 그래서 이 판정에는 `mem` 을 쓰지 않는다.
  - 이미 있는 `all` PAT 는 이 효과를 갖지 않는다. 운영자가 PAT 마다 고른다(§3.15).
- PAT 를 만드는 길(`POST /api/v1/auth/pats`)은 Admin 세션이 아니면 이 효과를 거절한다.
- `check_keeper_access` 는 운영자 Keeper 에서 이 효과를 든 PAT 를 Admin 세션처럼 본다.
  - 판정할 때마다 PAT 주인이 지금 Admin 인지 본다. 주인을 Member 로 내리면 다음 판정부터 거짓이다.
  - 운영자 Keeper 를 바꾸는 도구는 위 규칙대로 `Manage_own_keeper` 도 요구한다. `masc mcp-config` 의 PAT 는 둘 다 든다(`Authz_local_operator.mcp_pat_scope`).
  - 판정도 운영자 Keeper 에서 `Private_read` 가 아닌 범위마다 PAT 범위에 `Manage_own_keeper` 가 있는지 본다. 턴을 보내는 HTTP 길이 method 를 보지 않기 때문이다.
  - `Sandbox_or_stop` 은 샌드박스를 읽을 때도 쓴다. 그래서 이 효과만 든 PAT 는 운영자 Keeper 의 샌드박스도 읽지 못한다.
  - 사람 Keeper 판정은 바뀌지 않는다.
  - 이 효과는 HTTP, MCP, 사건 길의 `Keeper k` 주제에서 똑같이 통한다. 모두 이 함수를 쓰기 때문이다.
  - `Operators` 주제와 `/api/v1/operator` 는 그대로 `CanAdmin` 이다(D2). PAT 는 `CanAdmin` 을 가질 수 없다.
- `masc mcp-config` 가 만드는 운영자 PAT 에 이 효과를 넣는다.
- 이미 받은 PAT 는 고치지 않는다(hard cut). 운영자는 `masc mcp-config` 로 새로 받는다.
  - 클라이언트 설정은 토큰 원문을 들고 있다(`lib/auth/authz_local_operator.ml:415`). 그래서 새로 받은 뒤 클라이언트 설정도 바꾼다.
  - 운영자가 여러 버전을 한 번에 올리면 층 7 과 층 9 가 같이 들어온다. 그래서 층 7 과 층 9 의 changelog 는 이 단계를 Upgrade notes 에 적는다.
- 옛 빌드는 이 라벨을 몰라 그 PAT 기록을 읽지 못한다(`Unknown_effect`, `lib/auth/authz_scope_body.ml:145`; `Pat_unreadable`, `lib/auth/authz_state.ml:678`). 그래서 이 효과를 든 PAT 를 만든 뒤에는 옛 빌드로 내려가지 않는다. 층 7 의 changelog 의 Upgrade notes 에 적는다.
- 대시보드 계정 화면의 토큰 목록도 새 라벨을 읽게 한다(`dashboard/src/accounts/tokens-wire.ts`). 지금은 모르는 라벨이 하나라도 있으면 목록을 그리지 못한다.

#### D7 이 바꾸지 않는 것

- 운영자 Keeper 사이 위임. 운영자 Keeper 의 턴은 Admin 세션 규칙으로 판정해서, 운영자 Keeper 끼리는 지금처럼 위임한다(§6-7).
- 사람 도구(`masc_my_keeper_*`). 이미 부른 사람과 `keeper_id` 로 Keeper 를 찾는다.
- MCP 의 사건 스트림. 층 1~3 뒤로 D2 의 읽는 사람 함수로 거른다.
- 간접 깨우기. @mention, 보드 신호, task 취소, `masc_dos_pass` 다. HTTP 에서도 작업 공간 행동이다.
- 주인 기록이 없는 것. Durable 첨부와 브라우저 탭·Space 다. 범위를 걸려면 주인을 먼저 적어야 한다.
- Shared lane 의 행동 영수증.

## 3. 고르지 않은 길

### 3.1 허브가 payload 문자열로 주인을 찾는다

- 브리지 방식을 허브로 옮기는 길이다. 고칠 곳은 허브 하나다.
- 하지만 문자열 분류기를 하나 더 만든다. 사건 이름 목록과 필드 이름 셋을 두 곳이 같이 따라가야 한다.
- 허브는 모르는 이름을 버릴 수 없다. 작업·보드·운영자 사건도 그 목록 밖이다. 그래서 새 Keeper 사건은 목록에 들기 전까지 모두에게 간다.

### 3.2 사건을 받는 길을 Admin 만 열게 한다

- `mcp_profile_access` 와 presence·play 입장을 바꾸면 된다.
- 하지만 PAT 로 TUI 를 쓰는 Member 가 끊긴다. play 손님도 끊긴다.
- Admin 은 여전히 사람 Keeper 사건을 받는다. §1.7 규칙과 다르다.

### 3.3 대상에 `Keeper_readers` 갈래를 더한다

- 이 RFC 첫 초안의 길이다. 고칠 곳이 적다.
- 하지만 대상은 세션 종류를 고른다. Keeper 사건은 Observer 와 Presence 둘로 가서, 갈래 하나로는 두 길을 다 덮지 못한다.
- `broadcast` 의 기본 대상 `All` 도 남는다. 새 Keeper 사건이 그리로 가도 컴파일러가 모른다.
- 첫 초안은 이것을 소스 문자열 시험으로 막으려 했다. 그 시험은 사건 이름이 상수인 두 곳을 놓쳤다. `keeper_*` 필드를 싣는 다른 사건 일곱 곳은 잘못 잡았다.

### 3.4 읽는 사람 함수를 전달 잠금 안에서 부른다

- 허브의 세션 판정(`client_matches_target`) 한 곳에 붙이면 된다.
- 하지만 Keeper 사건 하나마다 세션 수만큼 zone 을 읽는 동안 모든 사건 전달이 멈춘다(§1.2).

### 3.5 운영 보기를 사람마다 다시 만든다

- Member 도 자기 Keeper 만 담긴 운영 보기를 받는다.
- 하지만 지금 운영 보기는 작업 공간마다 하나를 만든다(`Owner.owner_for_scope`, `lib/server/server_dashboard_http_core_snapshot_refresh.ml:15`). 사람마다 만들려면 만드는 쪽을 다시 설계해야 한다.
- Member 에게 필요해지면 따로 RFC 를 쓴다. 그때까지 운영 보기는 `CanAdmin` 을 가진 자격만 받는다(D2).

### 3.6 Keeper 사건 전체를 닫힌 합타입으로 바꾼다

- 사건마다 꼴을 타입으로 정하고 JSON 은 한 곳에서 쓴다. 가장 단단하다.
- 이번 고장은 주제만 타입이면 닫힌다. 20종의 JSON 만들기를 다 옮기는 일은 이 고장과 상관없다.
- 필요해지면 따로 RFC 를 쓴다.

### 3.7 허브는 운영자용이라고 문서에만 적는다

- 코드는 바꾸지 않는 길이다.
- 하지만 코드는 Member 를 막지 않는다(§1.1). 적힌 약속과 동작이 달라진다.

### 3.8 운영 보기에서 사람 Keeper 행을 통째로 빼거나 그대로 둔다

- 통째로 빼면 운영 보기에서 사람 Keeper 를 찾을 수 없다. `Sandbox_or_stop` 범위의 일(§1.7)에 쓸 화면이 없어진다.
- 그대로 두면 Admin 이 남의 사람 Keeper 가 한 일을 계속 읽는다. §1.7 규칙과 어긋난다.
- 운영자는 사적인 칸만 빼기로 정했다(D5).

### 3.9 실행 화면이 부른 사람에 따라 운영자 Keeper 의 칸을 싣는다

- Admin 이 부르면 운영자 Keeper 의 사적인 칸을 싣고, Member 가 부르면 빼는 길이다.
- 하지만 그 칸을 그리는 화면이 없다(§1.5). 얻는 것 없이 부른 사람을 실행 화면 만드는 곳까지 넘겨야 한다.
- 그 칸이 필요한 화면이 생기면 Admin 만 받는 운영 보기에서 읽는다.
- D6 의 공유 풀도 이 칸을 바꾸지 않는다(§3.12).

### 3.10 Keeper 마다 읽는 사람을 고른다

- Keeper 마다 「이 사람들이 읽는다」를 권한 상태에 적는 길이다.
- 운영자는 공유 풀 하나를 골랐다(D6). 넣을지는 Keeper 마다 정하지만, 넣으면 읽는 사람은 늘 같다.
- 사람 목록을 두면 Keeper 마다 목록을 관리해야 하고, 판정마다 그 목록을 읽어야 한다.

### 3.11 설정 하나로 사람 Keeper 까지 연다

- 사람 Keeper 도 설치 설정 하나로 여는 길이다. 고칠 곳이 가장 적다.
- 하지만 주인이 동의하지 않아도 Admin 이 남의 사람 Keeper 를 열게 된다. `CanAdmin` 은 사람 Keeper 의 사적인 내용을 읽는 권한이 아니다(D5).
- 운영자는 주인이 넣는 길을 골랐다(D6).

### 3.12 풀에 든 Keeper 의 실행 화면 행에 사적인 칸을 다시 싣는다

- D6 첫 초안의 길이다.
- 하지만 그 칸을 그리는 화면이 없다(§1.5).
- 설정을 끄거나 주인이 빼도 지난 본문이 남는다.
  - publication 길은 마지막으로 알린 본문을 그대로 준다(`lib/server/server_dashboard_http_execution_surfaces.ml:1698`).
  - 바뀜으로 다시 만드는 간격은 60초다(`:1644`). 설정을 실은 뒤에 다시 만들도록 차례도 맞춰야 한다.
- 그래서 실행 화면은 D5 대로 둔다.

### 3.13 읽기를 나눠 원문은 Admin 과 주인만 둔다

- 대화와 상태만 나누고, 원문은 지금 읽는 사람만 두는 길이다. D6 둘째 초안의 길이다.
- 하지만 원문이 대화 길에도 실린다.
  - 채팅 기록은 도구 인자와 결과를 싣고, 실시간 채팅 사건은 추론과 도구 인자를 싣는다(D6).
  - 턴 기록은 기억 사실의 내용을 싣는다(`lib/server/server_dashboard_http_keeper_turn_reads.ml:167`, `lib/server/server_dashboard_http_keeper_memory_reads.ml:10`).
- 그래서 채팅 기록과 실시간 채팅 사건을 풀용으로 따로 만들어야 한다. 턴 기록과 composite 에서도 원문을 빼야 한다.
- 운영자는 원문까지 나누기로 정했다(D6).

### 3.14 판정 함수를 값으로 넘긴다

- D7 첫 판의 길이다. 서버가 판정 함수를 만들어 executor 와 handler 에 넘긴다.
- 하지만 사람 Keeper 의 턴은 이 함수를 만들 수 없다. 판정 함수는 `lib/server` 에 있고 `Auth_gate.authenticated` 를 받는데, 턴에는 둘 다 없다.
- 부른 쪽을 데이터로 넘기면 HTTP, MCP, Keeper 의 턴이 같은 꼴로 넘긴다. 갈래가 타입에 남아서, 시험이 갈래마다 값을 만들 수 있다.

### 3.15 PAT 주인이 Admin 이면 Admin 세션으로 본다

- 효과를 따로 두지 않는 길이다. 더 단순하다.
- 지금 판정은 PAT 를 Admin 세션으로 보지 않는다(`Keeper_access.is_admin_session`, `lib/keeper_access.ml`). 이 길은 Admin 의 PAT 를 모두 Admin 세션으로 바꾼다.
- 그러면 Admin 이 다른 도구에 준 PAT 도 운영자 Keeper 를 읽고 턴을 보낸다. 운영자가 PAT 마다 고를 수 없다.

### 3.16 MCP 도 Admin 브라우저 세션만 운영자 Keeper 를 다룬다

- HTTP 규칙을 그대로 옮기는 길이다.
- 하지만 `masc mcp-config` 의 PAT 는 Admin 이 아니다. 운영자 자신의 MCP 클라이언트가 운영자 Keeper 에 위임하지 못하고, 그 답도 읽지 못한다.
- 운영자는 PAT 효과를 하나 더하기로 정했다(D7).

### 3.17 사람 Keeper 의 턴에서는 다른 Keeper 를 고르지 못하게 한다

- 가장 단순한 길이다.
- 하지만 주인이 자기 다른 Keeper 에 맡기는 일도 막힌다.
- 운영자는 주인의 범위로 판정하기로 정했다(D7).

## 4. 층

층 1~3 을 한 native stack 으로 낸다. 맨 위 PR 을 병합해 세 층이 함께 들어간다. 층 1 만으로는 동작이 바뀌지 않는다. 층 4 는 따로 낸다. 다른 층과 상관없고, HTTP 길은 층 4 만으로 맞는다. 층 5 는 공유 풀 판정과 운영자 Keeper 설정을 더한다. 층 6 은 층 5 위에 사람 Keeper 스위치를 더한다. 층 5·6 은 층 1~3 과 상관없다. 사건 길은 `can_read_keeper_private` 로 판정하므로, 층 1~3 이 들어가면 공유 풀도 그대로 따른다.

층 7~10 은 D7 이다. 층 7 을 먼저 낸다. 판정을 켜는 층 9 가 들어가기 전에 운영자의 MCP 클라이언트가 새 PAT 를 받아 두어야 한다. 한 번에 올리는 운영자를 위해 층 7 과 층 9 의 changelog 는 Upgrade notes 에 이 단계를 적는다. 층 8~10 은 한 native stack 으로 낸다. 층 8 은 쿠키 세션과 stdio 의 이름만 바꾸고, Keeper 판정은 층 9 부터다.

| 층 | 하는 일 | 파일 | 시험 |
|---|---|---|---|
| 1 | `About.t`, 주제를 받는 보내기 함수와 훅 타입, `Sse.delivery` 의 주제를 더한다. 세션 등록·외부 구독·다시 보내기가 `may_read` 를 받는다 | `lib/sse.{ml,mli}`, 세션 등록 두 파일, 외부 구독자 네 파일, 브리지, `lib/server/server_routes_http_common.ml` | 허브 단위 시험(새 파일) |
| 2 | 보내는 곳이 모두 주제를 단다. 옛 보내기 함수와 옛 훅 타입을 지운다. 데이터셋 사건이 주제를 고른다 | `Sse.broadcast*` 를 부르는 41개 파일과 훅을 부르는 곳 | `test/test_server_login_http.ml` 의 Observer·Presence 세션 시험 |
| 3 | 브리지가 주제로 거른다. 이름 목록, `event_keeper_name_of`, `Account_observers` 를 지운다 | `lib/sse.{ml,mli}`, 브리지, 사람 Keeper 미리보기 턴 | `check_sse` 표 |
| 4 | 운영 보기는 운영자 Keeper 행에만 사적인 칸을 싣는다. 실행 화면 행은 싣지 않는다(D5) | `lib/operator/operator_view_private_fields.{ml,mli}`(새 파일), `lib/operator/operator_control_snapshot.ml`, `lib/operator/operator_control_snapshot_tool_audit.{ml,mli}`, `lib/dashboard/dashboard_execution_builders.ml` | `test/test_server_dashboard_operator_snapshot_flow.ml`(Admin 의 `/api/v1/operator` 와 SSE 로 내는 요약), `test/test_dashboard_continuity_briefs.ml`(실행 화면 행) |
| 5 | 공유 풀 판정과 운영자 Keeper 설정. `check_keeper_access` 가 범위마다 풀을 본다. `[keeper_readers] operator_keepers` 를 runtime 설정과 같이 싣고 저장할 때 검사한다(D6) | `lib/server/server_auth_context.{ml,mli}`, `lib/auth_gate.mli`(`holds` 내보내기), `config/runtime.toml`, 설정 모듈 `lib/runtime/runtime_keeper_readers.{ml,mli}`, `lib/runtime/runtime_toml.ml`(읽기와 저장 검사), `lib/runtime/runtime.ml`(실린 값) | — |
| 6 | 사람 Keeper 스위치. Keeper 기록의 `readers`, `Readers_set` 사건, 주인이 쓰는 HTTP·MCP·대시보드 길, 주인 상태 판정(D6) | `lib/auth/authz_keeper_event.{ml,mli}`, `lib/auth/authz_keeper_state.{ml,mli}`, `lib/auth/authz_keeper.{ml,mli}`, `lib/server/server_auth_context.ml`, `lib/auth_preview_keeper.ml`, `lib/server/server_person_mcp.ml`, 대시보드 개인 Keeper 화면 | `test/test_authz_state.ml`(주인만 쓴다), `test/test_server_login_http.ml`(MCP 도구와 HTTP 길), `test/test_dashboard_execute_output.ml`(주인이 빼면 셸 출력 스트림이 닫힌다) |
| 7 | PAT 효과 `Manage_operator_keeper`. 판정은 범위가 이 효과를 이름으로 적었을 때만 센다. PAT 를 만드는 길은 Admin 세션에만 이 효과를 준다. `check_keeper_access` 가 운영자 Keeper 에서 이 효과를 Admin 세션처럼 본다. `masc mcp-config` 가 이 효과를 넣는다. 대시보드 토큰 목록이 새 라벨을 읽는다(D7) | `lib/auth/authz_types.{ml,mli}`, `lib/auth/authz_scope_body.ml`, `lib/auth/login_pat_routes.ml`, `lib/auth/authz_local_operator.{ml,mli}`, `lib/server/server_auth_context.ml`, `dashboard/src/accounts/tokens-wire.ts` | PAT 발급(Admin 세션만 이 효과), `all` PAT 에는 효과가 없다, 효과를 든 PAT 와 효과 없는 PAT 의 판정, 주인을 Member 로 내린 뒤의 판정, `Manage_own_keeper` 가 없는 PAT 의 턴을 chat/stream 과 AG-UI 가 거절한다 |
| 8a | 범위 타입은 도구 목록 아래의 작은 라이브러리 `masc.keeper_access_scope` 에, 부른 쪽 값 넷과 판정은 `masc` 의 `Keeper_access` 에 둔다. `Auth_gate.role_of` 를 내보낸다. HTTP 길은 그대로 `Server_auth_context` 로 묻는다(D7) | `lib/keeper_access_scope/`, `lib/keeper_access.{ml,mli}`, `lib/auth_gate.mli`, `lib/dune`, `lib/server/server_auth_context.{ml,mli}`, `lib/server/server_auth_gate_wrappers.ml` | 없음 |
| 8b | 층 9 와 합친다. executor 가 부른 쪽 값을 처음 쓰는 곳은 층 9 의 Keeper 칸 판정이다. 받기만 하는 인자는 쓰지 않는 변수라 저장소 경고 규칙(`-warn-error +a`)에서 빌드가 깨지고, 버려 두는 인자는 자리만 채운다 | 층 9 | 층 9 |
| 8c | 쿠키 세션과 stdio 의 이름을 자격에 묶는다. 이름은 `Auth_gate.actor_of_principal` 하나로 지어 HTTP 와 stdio 가 같은 이름을 준다. 이름을 넣는 모듈을 `masc` 로 내려(`Mcp_actor_injection`) HTTP 와 stdio 가 같이 쓴다. 인자에 온 `_agent_name` 은 늘 바꾸고, 인자가 없는 부름에도 넣는다. 도구의 대상 인자 `agent_name` 은 그대로다. stdio 는 요청마다 자격을 판정하고 이름을 넣는다. Managed_agent profile 은 projection 을 표식 없이 검사하고 다시 만든 인자에 이름을 돌려 넣는다(D7) | `lib/auth_gate.{ml,mli}`, `lib/mcp_actor_injection.{ml,mli}`, `lib/server/server_mcp_transport_http.{ml,mli}`, `lib/server/server_auth_context.{ml,mli}`, `lib/mcp_server_eio.{ml,mli}`, `lib/mcp_server_eio_caller_identity.ml`, `lib/mcp_server_eio_call_tool.ml`, `lib/client_identity.ml` | `test/test_mcp_post_sse_stream.ml`(Bearer 없는 부름이 executor 에 자격 이름으로 닿는다), `test/test_mcp_server_eio.ml`(stdio 로 올린 게시글의 작성자가 계정 id 다. Managed_agent 의 projection 이 문이 쓴 이름으로 돈다) |
| 9a | 도구 목록의 행마다 Keeper 칸을 적는다. 칸 타입은 `masc.keeper_access_scope` 의 `Keeper_access_scope.column` 이다. 행 목록은 `(이름, 칸, metadata)` 세 쌍이라 칸이 없는 행은 컴파일되지 않는다. 동작은 바뀌지 않는다(D7) | `lib/keeper_access_scope/`, `lib/tool/tool_catalog.{ml,mli}`, `lib/tool/dune` | `test/test_tool_registry_consistency.ml`(`Names_keeper` 칸의 인자가 그 도구의 입력이다) |
| 9b | executor 가 부른 쪽 값을 받는다. `Names_keeper` 칸의 이름을 `Keeper_name.of_string` 으로 바꿔 판정하고, 판정한 이름을 handler 에 넘긴다. 거짓이면 handler 를 부르지 않는다. PAT 로 Keeper 를 바꾸는 도구와 사람 Keeper 에 턴을 보내는 HTTP 길은 `Manage_own_keeper` 도 본다. `masc://keepers/{keeper}/memory` resource 도 같은 칸을 받는다(D7, §6-8) | `lib/mcp_server_eio_execute.ml`, `lib/mcp_server_eio.ml`, `lib/mcp_server_eio_resource.ml`, `lib/server/server_mcp_transport_http.ml`, `Names_keeper` handler, HTTP 턴 길 | `test/test_mcp_server_eio.ml`(Keeper memory 자원을 Admin 세션은 읽고 Worker 는 -32007 로 거절된다), `test/test_mcp_tool_matrix_cases.ml`(Keeper 를 고르는 도구가 handler 전에 부른 쪽으로 판정된다) |
| 9c | Keeper 의 턴이 부른 쪽 값(`Person_keeper_turn`, `Operator_keeper_turn`, `Unresolved_turn`)을 넘긴다. 운영자 Keeper 의 턴은 Admin 세션 규칙으로 판정한다. lane evidence callback 이 부른 쪽 값을 받는다(D7, §6-7) | `lib/keeper/keeper_tool_surface.ml`, `lib/keeper_access.{ml,mli}`, `lib/lane_addon/lane_addon_runtime.{ml,mli}` | 없음 |
| 9d | `Resolves_keeper` handler 가 찾은 Keeper 를 부른 쪽 값으로 판정한다. 같은 handler 를 쓰는 HTTP 길도 부른 쪽 값을 넘긴다(D7) | schedule·sandbox 멈추기·운영자 확인·`masc_keeper_delegate_status_many` handler, `/api/v1/operator/confirm` 길 | `test/test_schedule_tool_wiring.ml`(행이 사라진 예약의 `masc_schedule_notes_list` 는 거절된다) |
| 10 | `masc_keeper_status`, `masc_keeper_list`, `masc_keeper_audit`, waiting inventory, 운영 보기 도구(`masc_operator_snapshot`, `masc_operator_digest`), schedule 목록(`masc_schedule_list` 와 GraphQL `Query.scheduledAutomation`), world memory(`masc://world-memory/*` resource, GraphQL `Query.worldMemory`·`Query.workspaceMemoryLedger`·world 범위 `memoryDiff`, `GET /api/v1/memory/diff`, `keeper_workspace_memory_read`)는 했다. 나머지 `Carries_keepers` handler 가 부른 쪽 값으로 못 읽는 Keeper 의 행이나 원문 칸을 뺀다(D7) | `masc://events` 의 handler | §8 의 MCP 시험(여러 Keeper 를 싣는 도구) |

- 층 2 의 세션 시험은 고치기 전 코드에서 먼저 돌린다. 실패한 hosted run 을 PR 본문에 적고 나서 고친다.
- 층 2 는 41개 파일과 훅을 부르는 곳을 바꾼다. 대부분 `~about:Workspace` 한 줄이다. 훅 타입을 바꾸면 컴파일러가 훅을 부르는 곳을 모두 짚는다.
- 주제를 잘못 고른 곳(Keeper 사건에 `Workspace`)은 컴파일러가 못 잡는다. 층 2 의 세션 시험이 대표 사건 넷을 본다. 채팅 행, 승인 대기, 데이터셋 사건, `operator_snapshot` 이다. 나머지는 리뷰가 본다.

## 5. 운영자에게 보이는 변화

- TUI 는 운영 보기를 그리지 않는다. 그래서 아래 TUI 변화는 Keeper 사건뿐이다.
- 로컬 운영자 세션 쿠키로 띄운 TUI: 사람 Keeper 사건이 오지 않는다. 운영자 Keeper 사건은 그대로 온다.
- 세션 쿠키 파일이 없어 `local-operator.pat` 로 띄운 TUI: 운영자 Keeper 사건이 끊긴다. PAT 는 `CanAdmin` 을 가질 수 없어서다(D2). HTTP 의 `/api/v1/operator` 도 같은 까닭으로 PAT 를 받지 않는다. D7 의 PAT 효과를 든 PAT 로 띄우면 운영자 Keeper 사건은 다시 온다. 운영 보기는 오지 않는다.
- Member 가 PAT 로 띄운 TUI: 자기 사람 Keeper 사건만 온다.
- 대시보드: 자기 Keeper 의 행·단계·heartbeat 사건이 새로 온다(§6-2).
- play 화면: 기계의 자리를 쥔 Keeper 의 변화만 온다(§6-4). 화면은 이 알림으로 기계 자리를 다시 읽는다(`lib/server/server_routes_http_routes_play_page.ml` 의 `observed`).
- 운영 보기(SSE `operator_snapshot` 과 `/api/v1/operator`): 사람 Keeper 와 등록되지 않은 이름의 행에서 D5 의 다섯 칸이 빠진다.
- 실행 화면: 모든 Keeper 행에서 도구 이름 두 칸, `last_proactive_preview`, 미리보기 두 칸이 빠진다. 이 칸을 그리는 화면이 없어서 대시보드는 그대로다(D5).
- 공유 풀(D6): 기본값에서는 바뀌는 것이 없다.
  - 설정을 `everyone` 으로 켜면 Member 가 운영자 Keeper 를 Admin 처럼 읽는다. 채팅, 추론, 프롬프트, 도구 인자와 결과, 기억, 셸 출력이다. 실시간 사건도 받는다. 턴 보내기와 멈추기는 못 한다.
  - 사람 Keeper 주인은 개인 Keeper 화면에서 자기 Keeper 를 풀에 넣는다. 넣으면 풀의 모두가 그 Keeper 를 주인처럼 읽는다. 턴은 여전히 주인만 보낸다.
  - 풀의 사람은 공유된 Keeper 의 첨부를 열지 못한다.
- MCP(D7):
  - 층 9 가 들어가기 전에 운영자는 `masc mcp-config` 로 PAT 를 새로 받고 클라이언트 설정을 바꾼다. 그래야 운영자의 MCP 클라이언트가 운영자 Keeper 에 위임하고 그 답을 읽는다.
  - Member 의 MCP 세션은 남의 Keeper 의 원문을 읽지 못하고, 그 Keeper 에 턴을 보내거나 멈추지 못한다. Member 의 사람 Keeper 도 자기 턴에서 그렇다. `masc_keeper_status` 처럼 행을 남기는 도구에서는 상태 칸을 그대로 본다.
  - Admin 의 사람 Keeper 도 자기 턴에서 운영자 Keeper 를 움직이지 못한다.
  - 주인은 MCP 로 자기 사람 Keeper 의 memory resource 를 읽는다.
  - 쿠키 세션과 stdio 의 MCP 부름은 인자로 준 이름 대신 자격 이름으로 기록된다. 이름은 HTTP 와 같은 user id 나 service id 다.
  - 한 계정의 PAT 는 모두 그 계정의 user id 로 불린다. agent 를 나누려면 계정이나 Service 자격(`masc auth service-credential issue --service <이름>`)을 따로 쓴다.
  - service id 가 Keeper 이름과 같은 Service 자격은 stdio 에서도 그 Keeper 로 불린다. HTTP 에서는 이미 그렇다.
- 사건 JSON 꼴은 그대로다.

## 6. 운영자가 정한 것

누가 받는지는 권한표와 Keeper 읽기 규칙이 정한다(D2). 운영 보기를 누가 받는지는 권한표가 답한다. `Operators` 는 `CanAdmin` 을 가진 자격만 받고, PAT 는 `CanAdmin` 을 가질 수 없다. Admin PAT 가 운영자 Keeper 를 읽는지는 D7 의 PAT 효과가 답한다. 권한표가 답하지 않는 여섯은 운영자가 2026-12-04 에 정했다. 운영 보기의 사람 Keeper 행은 D5, 공유 풀은 D6 이고, 나머지 넷은 아래 1~4 다. 2026-12-05 에는 MCP 길에 대해 셋을 더 정했다(5~7).

1. **사람 Keeper 의 상태 사건은 주인만 받는다(`Private_read`).** 주인이 풀에 넣으면 풀의 사람도 받는다(D6). 상태 사건은 행·단계·composite·heartbeat·턴 시간·대기열 7종이다(`keeper_row_changed`, `keeper_composite_changed`, `keeper_phase_changed`, `keeper_heartbeat`, `keeper_turn_changed`, `keeper_turn_succeeded`, `keeper_waiting_inventory_changed`).
   - 지금 규칙(§1.7)과 같다.
   - 운영자가 사람 Keeper 를 찾아 멈춰야 할 때가 오면 상태 사건만 `Sandbox_or_stop` 범위로 옮긴다. 그러면 주인과 Admin 이 받는다.
2. **브리지는 지금 버리는 16종과 `agent_core:*` 도 주인에게 보낸다.**
   - 거르는 규칙이 주제 하나가 된다. 대시보드가 새 이름을 받아도 괜찮은지는 층 3 에서 확인한다(D4).
3. **승인 사건은 그 Keeper 를 읽는 사람에게 보낸다(`Private_read`).** 풀에 든 Keeper 이면 풀의 사람도 받는다(D6). 지금 허브는 모두에게, 브리지는 Admin 에게만 보낸다.
   - 운영자 Keeper 의 승인은 Admin 세션이, 사람 Keeper 의 승인은 주인이 받는다.
   - Admin 이 사람 Keeper 의 승인도 봐야 하면 `Sandbox_or_stop` 범위를 쓴다.
4. **play 사건 길은 그 토큰이 놀 수 있는 기계의 자리를 쥔 Keeper 의 변화만 넘긴다.** 지금은 모든 Keeper 의 단계·composite 변화를 이름과 함께 넘긴다.
5. **MCP 로 Keeper 를 읽거나 움직이는 길도 같은 판정을 쓴다(D7).** RFC, 고치기 전에 실패하는 시험, 구현 순서로 한다.
6. **운영자 Keeper 를 다루는 PAT 효과를 더한다(D7).** Admin 계정만 이 효과를 PAT 에 넣는다. `masc mcp-config` 가 운영자 PAT 에 넣는다. 이미 받은 PAT 는 새로 받는다.
7. **사람 Keeper 가 자기 턴에서 다른 Keeper 를 고르면 주인의 범위로 판정한다(D7).** 주인이 못 하는 일은 그 Keeper 도 못 한다.
   - 운영자 Keeper 의 턴은 Admin 세션 규칙으로 판정한다(2026-12-06). 운영자 Keeper 는 모두 다루고, 사람 Keeper 는 멈추기와 풀에 든 Keeper 읽기만 한다.
   - 그래서 Admin 세션이 운영자 Keeper 의 턴을 거쳐, 자기 세션으로는 못 읽는 사람 Keeper 에 닿지 않는다(D5, D6).
8. **사람 Keeper 에 턴을 보내는 HTTP 길(chat/stream, AG-UI 실행)도 PAT 범위에 `Manage_own_keeper` 를 본다(D7, 2026-12-06).** MCP 의 `masc_keeper_delegate` 와 같다.
9. **백업 복원이 풀에서 뺀 사람 Keeper 를 다시 넣는 것은 지금 받아들인다(D6, 2026-12-06).** 세 일이 겹쳐야 일어난다. Member 가 풀을 쓰고, 주인이 Keeper 를 풀에서 빼고, 그 전 백업으로 되돌린다. Member 가 공유 풀을 쓰기 시작하면 풀에서 빼는 사건을 줄이는 사건으로 적는다.

## 7. 하지 않는 것

- 사건 JSON 꼴 바꾸기.
- Keeper 사건 합타입(§3.6).
- 보드 사건 거르기. 주제가 `Workspace` 라서 이 RFC 로는 바뀌지 않는다. 브리지는 보드 알림 원문을 불투명한 `board_changed` 로 바꾸지만, 허브는 원문을 그대로 보낸다.
- 허브의 lane_addons 규칙(§1.7) 합치기. 운영자·Keeper 전용 lane_addons 사건이 브리지에 닿지 않는 문제도 같이 따로 고친다.
- 사건을 받는 길의 입장 권한 바꾸기(§3.2).
- 지표 스트림이 돌려주는 지표 내용의 권한.
- Keeper 마다 읽는 사람 고르기(§3.10).
- 첨부, 보드 독자, 직접 요청 상대, 게시 artifact 의 호스트 정보를 공유 풀로 옮기기(D6). Keeper memory 와 world memory resource 는 D7 이 `Private_read` 로 옮긴다.
- D7 이 바꾸지 않는 것. 운영자 Keeper 사이 위임, 간접 깨우기, 주인 기록이 없는 첨부와 브라우저 탭·Space, Shared lane 영수증이다.
- 풀의 사람이 공유된 사람 Keeper 를 찾는 화면. Member 가 공유 풀을 쓰기 시작하면 만든다(2026-12-06).
- 운영자 Keeper 를 다루는 PAT 효과를 첨부, 보드 독자, 직접 요청 상대, Keeper 기억 그림(scene·postcard)의 운영자 그리기로 넓히기. 이 길들은 판정이 아니라 Admin 세션인지 본다. 공유 풀도 이 길들에는 닿지 않는다(D6).

## 8. 검증

- 시험 실행 파일은 `masc_test_deps` 를 링크해 모든 이름을 운영자 Keeper 로 보는 권한 상태를 싣고 시작한다(`Runtime_account_access.For_testing.publish_test_operator_access`). 읽는 사람을 가르는 시험은 `Masc_test_rbac_fixture.with_fixture` 로 계정이 있는 권한 상태를 싣는다(`Runtime_account_access.For_testing.with_published`).
- 허브 단위:
  - 가짜 `may_read` 를 준 Observer 세션 둘과 Presence 세션 하나를 등록한다. `Keeper k` 와 `Operators` 사건이 읽는 세션에만 가는지 본다. 실시간 전달과 다시 보내기를 둘 다 본다.
  - 외부 구독자 둘에 다른 함수를 준다. 콜백이 읽는 쪽에만 불리는지 본다.
  - 한 세션의 함수가 멈춰 있어도 다른 세션이 사건을 받는지 본다. 함수가 잠금 밖에서 불린다는 시험이다.
  - 훅으로 보낸 사건도 주제대로 가는지 본다.
- HTTP: Admin, 주인, Member 를 만든다. 각자 `/mcp?sse_kind=observer`(MCP 세션 id 없이, 그리고 붙여서), `/ag-ui/events`, `/events/presence` 를 연다.
  - 주인 `kp-` Keeper 의 채팅 행, 승인 대기, 그 Keeper 범위의 데이터셋 사건을 보낸다. 주인만 받아야 한다.
  - 운영자 Keeper 사건과 `operator_snapshot` 은 Admin 쿠키 세션만 받아야 한다.
  - 끊었다가 Last-Event-ID 로 다시 붙은 세션도 같은 결과여야 한다.
  - 연결한 채로 Admin 을 Worker 로 내린다. 그 세션은 다음 운영자 Keeper 사건과 `operator_snapshot` 을 받지 않아야 한다(D2).
- play: Player 토큰이 자리를 쥐지 않은 Keeper 의 변화를 받지 않는다.
- 운영 보기: Admin 으로 `/api/v1/operator` 를 읽고, SSE 로 내는 요약을 읽는다. 운영자 Keeper 행에는 다섯 칸이 있고, 사람 Keeper 와 등록되지 않은 이름의 행에는 없어야 한다. 사람 Keeper 행에는 이름·상태·단계·멈춤이 남아야 한다.
  - `Authz_uncertain` 갈래는 시험하지 않는다. zone 을 그 상태로 만들려면 권한 로그 파일을 직접 망가뜨려야 한다. 다섯 갈래를 모두 적는 `match` 라서 갈래를 지우면 컴파일이 실패한다.
- 실행 화면: Keeper 행을 만드는 함수에 사적인 칸과 미리보기 두 칸을 넣어도 행에 없어야 한다.
- 공유 풀(D6):
  - 설정: 절이 없으면 바이너리에 든 값을 읽는다. 모르는 값이면 편집기 저장이 실패한다. 편집기로 바꾸면 다시 띄우지 않아도 판정이 바뀐다.
  - 운영자 Keeper 와 `everyone`: Member 가 채팅과 raw trace 를 읽는다. 턴을 보내거나 멈추면 거절된다.
  - 운영자 Keeper 와 `admins`: Member 는 채팅도 읽지 못한다.
  - `Read_state` 범위가 없는 PAT 는 `everyone` 이어도 풀 밖이다.
  - 사람 Keeper: 넣기 전에는 Member 가 못 읽는다. 주인이 넣으면 읽고, 빼면 다시 못 읽는다. 넣어도 Member 는 턴을 보내지 못한다.
  - Admin 이 남의 사람 Keeper 의 `Readers_set` 을 쓰면 거절된다. 꺼진 주인이 쓴 것도 거절된다.
  - 주인 계정이 꺼지면 넣어 둔 Keeper 도 풀에서 빠진다.
  - 사건 길(층 1~3 뒤): 연결한 채로 설정을 끄거나 주인이 빼면, 풀의 세션은 그 Keeper 의 다음 사건을 받지 않는다.
- 브리지: `check_sse` 표에 `keeper_row_changed`, Keeper 범위 데이터셋 줄을 더한다. 실시간과 다시 연결 모두 주인만 받는지 본다.
- 실측(골라서 한다): 계정 둘인 scratch 서버에서 Member PAT 로 세 길을 연다. 다른 사람 Keeper 가 턴을 도는 동안 받은 Keeper 사건 수를 센다. 고치기 전과 뒤를 둘 다 적는다.

- MCP(D7). 시험은 고침과 같은 PR 로 낸다. 시험만 담은 커밋에서 먼저 돌려 실패한 run 을 남기고, PR 본문에는 그 run 링크를 적는다.
  - Member 세션과 Member PAT 로 `/mcp` 를 부른다. 설정은 `admins` 기본값이다.
    - 운영자 Keeper 를 고른 `masc_keeper_msg`, `masc_keeper_delegate`, `masc_keeper_sandbox_stop` 은 거절돼야 한다.
    - 운영자 Keeper 의 `masc_keeper_status` 에는 원문 칸이 없고 상태 칸은 있어야 한다.
    - `masc_keeper_waiting_inventory` 와 `masc_schedule_list` 에 남의 Keeper 행이 없어야 한다.
    - `masc_schedule_update` 는 지금 wake 대상과 새 wake 대상을 둘 다 판정해야 한다.
    - `masc_keeper_delegate_status_many` 에 남의 Keeper 원소를 섞으면 그 원소만 오류로 답해야 한다.
    - Keeper 가 아닌 agent 이름의 `masc_agent_timeline` 은 그대로 읽는다.
  - 주인은 자기 사람 Keeper 의 `masc://keepers/{keeper}/memory` 를 읽는다.
  - `everyone` 이면 Member 가 운영자 Keeper 의 원문을 읽는다. 턴은 여전히 못 보낸다.
  - Member 의 사람 Keeper 가 자기 턴에서 운영자 Keeper 에 위임하면 거절된다. 주인의 다른 사람 Keeper 에는 위임한다. 운영자 Keeper 사이 위임은 지금처럼 돈다.
  - Admin 의 사람 Keeper 도 자기 턴에서 운영자 Keeper 에 위임하면 거절된다.
  - 운영자 Keeper 의 턴은 주인만 읽는 사람 Keeper 를 읽지 못하고 그 Keeper 에 턴을 보내지 못한다. 그 Keeper 를 멈추고, 풀에 든 사람 Keeper 를 읽는다.
  - 턴 도중 주인을 찾지 못하면(`Unresolved_turn`) Keeper 를 고르는 도구가 모두 거절된다.
  - 판정한 Keeper 이름과 handler 가 쓰는 이름이 같다. 앞뒤 공백이나 대소문자가 다른 이름은 Keeper 를 고르는 도구에서 거절되고, `masc_agent_timeline` 에서는 Keeper 의 채팅을 싣지 않는다.
  - `Manage_operator_keeper` 와 `Manage_own_keeper` 를 이름으로 적은 운영자 PAT 는 운영자 Keeper 를 읽고 턴을 보낸다. `Manage_operator_keeper` 만 적은 PAT 는 읽기만 한다. chat/stream 과 AG-UI 실행도 그 PAT 의 턴을 거절한다. 효과 없는 PAT 와 `all` PAT 는 못 한다. 주인을 Member 로 내리면 효과가 있어도 못 한다.
  - `Manage_own_keeper` 가 없는 PAT 는 Keeper 를 바꾸는 도구를 부르지 못한다. 읽기만 하는 도구는 부른다. 사람 Keeper 에 chat/stream·AG-UI 턴도 보내지 못한다.
  - Member 세션이 `Manage_operator_keeper` 를 든 PAT 를 만들려 하면 거절된다.
  - 같은 handler 를 쓰는 HTTP 길(`/api/v1/gate/keeper-status`, `/api/v1/operator/confirm`)과 GraphQL `Query.scheduledAutomation` 도 같은 판정을 따른다.
  - Bearer 없는 부름(쿠키 세션)이 인자에 다른 `_agent_name` 을 넣어도 executor 는 계정 이름을 받는다. 대상 `agent_name` 만 넣은 부름과 인자가 없는 부름도 같다.
  - stdio 로 다른 `_agent_name` 을 넣어 올린 게시글도, 이름 없이 올린 게시글도 작성자는 계정 id 다. 기록에는 계정 이름이 남는다.
  - Managed_agent profile 에서 인자 없는 heartbeat 와 빈 인자 heartbeat 가 돈다. 다른 자격이 연 MCP 세션에서 보낸 broadcast 는 보낸 자격의 이름으로 남는다.
  - 도구 목록의 모든 행이 Keeper 칸을 가진다는 것은 타입이 지킨다. 시험은 `Names_keeper` 행의 인자 이름이 그 도구의 입력 schema 에 있는지 본다.

## 부록 A. 다시 세는 명령

```sh
# Sse.broadcast* 를 부르는 파일 수 (e6fbe171ded 에서 41)
rg -l 'Sse\.broadcast' lib --glob '*.ml' | wc -l

# 훅에 Sse.broadcast 를 넘기는 곳 (셋)
rg -n 'set_sse_callback( state)? Sse\.broadcast|set_broadcast_hook \(' lib --glob '*.ml'

# presence 로 Keeper 사건을 보내는 곳 (셋)
rg -n 'Sse\.broadcast_presence' lib --glob '*.ml'

# 허브 세션을 등록하는 곳 (넷)
rg -n 'Sse\.register' lib --glob '*.ml'

# 외부 구독자 (넷)
rg -n 'Sse\.subscribe_external' lib --glob '*.ml'

# 다시 보내기를 읽는 곳 (셋)
rg -n 'Sse\.replay_after_for_session' lib --glob '*.ml'

# 허브가 세션마다 가르는 사건 (lane_addons 하나)
rg -n 'event_visibility' lib/sse.ml

# 브리지가 주인을 따지는 Keeper 사건 이름과 모두에게 보내는 사건
sed -n '155,198p' lib/server/server_account_dashboard_bridge.ml

# 브리지 목록에만 있고 보내는 곳이 없는 이름 (0)
rg -n '"(goal_)?verification_run_status"|"type", `String "broadcast"' lib --glob '*.ml' \
  | rg -v server_account_dashboard_bridge.ml | wc -l

# 데이터셋 사건이 Keeper 이름을 싣는 곳
sed -n '255,265p' lib/workspace_dataset_event.ml

# Keeper 의 사적인 읽기를 쓰는 곳 (ed300e50322 에서 lib/server 여덟 파일, 25곳)
rg -c 'can_read_keeper_private|Private_read\b' lib bin --glob '*.ml' | rg -v 'server_auth_context.ml:' | rg -v 'keeper_access(_scope)?\.ml:'

# MCP 도구 목록에서 문자열로 적은 행 수 (0cf7efaaa87 에서 208). MSX 14 행은 `msx_metadata` 가 따로 만든다. 행마다 Keeper 칸을 적는다(D7)
rg -c '^\s*\(\s*"' lib/tool/tool_catalog_entries.ml
```
