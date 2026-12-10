---
rfc: "tui-rereads-what-the-notice-names"
title: "A TUI Re-reads Only What a Notice Names"
status: Draft
created: 2026-12-01
updated: 2026-12-05
author: vincent
related: ["tui-slot-knows-the-read-it-waits-for", "#56039", "#56018", "#55562", "#55532", "#57231", "#57232", "#57233"]
---

# RFC tui-rereads-what-the-notice-names: TUI 는 알림이 말한 것만 다시 읽는다

## 0. 요약

가만히 둔 TUI 하나가 Pulse 화면에서 1분에 GET 853건을 보내고 90.6 MB 를 받아요(#56039). 그동안 키는 하나도 누르지 않았어요.

세 경로가 바이트의 93% 예요.

| 경로 | 1분 GET | 받은 본문 | 다시 읽게 만든 알림 |
|---|---:|---:|---|
| `/api/v1/gate/keepers` (Keeper 목록) | 257 | 45.11 MB | Keeper 한 명의 변화 |
| `/api/v1/models/metrics` (모델 지표) | 250 | 28.69 MB | agent-core 사건마다 나가는 `telemetry` |
| `/api/v1/runtime/resolved` | 49 | 10.25 MB | provider 상태·사용량 |

셋 다 알림이 말한 것보다 넓게 읽어요.

- 알림은 「Keeper alpha 가 바뀌었다」고 말해요. TUI 는 31명 목록 전체를 읽어요.
- 측정 당시 TUI 는 모델 지표를 `model_metrics` 외에 그보다 다섯 배 잦은 `telemetry` 에도 다시 읽었어요.
- Pulse 화면은 runtime/resolved 에서 runtime 개수 하나만 써요. 그 숫자도 24시간 턴 수가 없을 때만 보여요.

제안은 세 층이고, 층마다 PR 하나예요.

1. Pulse 는 runtime/resolved 를 다시 읽지 않아요. 시작 때 한 번만 읽어요.
2. 모델 지표는 `model_metrics` 알림에만 다시 읽어요.
3. Keeper 범위 알림은 그 Keeper 한 줄만 읽어 목록에 덧대요.

같은 1분에 대 보면 세 경로의 84.05 MB 가 약 10.7 MB 로 줄어요. 셈은 3.5절에 있어요.

#55562·#55532 는 이 RFC 에서 고치지 않아요. r 한 번에 더 나가는 GET 이 0.5건이에요(5.3절). #55998 의 5.1절 보류를 그대로 둬요.

## 1. 측정 (`919a8874`, 2026-12-01 17:2x~17:3x KST)

### 1.1 방법

- 설치본 TUI(0.83.19, 919a8874)를 localhost 중계기 뒤에 띄웠어요. 중계기는 `127.0.0.1:18935 → 127.0.0.1:8935` 예요.
- 중계기는 요청마다 시각·경로·상태·본문 바이트만 적어요. 헤더와 본문은 적지 않아요.
- observer frame 은 `type`·`topic`·`dataset` 이름만 적었어요.
- TUI 를 띄우고 20초 뒤부터 60초를 셌어요. Pulse 화면에 두었고, Keeper 는 31명이었어요.

### 1.2 알림과 읽기의 짝

| 같은 1분의 알림 | TUI 가 다시 읽는 것 | 코드 | 1분 읽기 |
|---|---|---|---:|
| `keeper_runtime_trace` 231, `keeper_composite` 126 | Keeper 목록 전체 | `update_sse.ml:525-527` | 257 |
| `telemetry` 398, `model_metrics` 76 | 모델 지표 | `update_sse.ml:492-523` | 250 |
| `provider_standing` 44, `provider_usage` 5 | runtime/resolved | `update_sse.ml:329-349` | 49 |

- 실행기는 나가 있는 같은 GET 을 「끝난 뒤 한 번 더」로 합쳐요(`cmd_executor.ml:1058-1100`). 그래서 같은 경로의 읽기는 겹치지 않아요.
- 그 대신 알림이 잦으면 읽기가 쉬지 않고 이어져요. Keeper 목록은 앞 읽기가 끝나고 중앙값 46ms 뒤에 다음 읽기가 나갔어요.
- 같은 화면을 다른 때 30초 재면 GET 221건·18.9 MB 였어요. 읽기 수는 Keeper 활동량을 따라가요.

## 2. 고장

### 2.1 Pulse 의 runtime/resolved

- Pulse 화면은 runtime/resolved 에서 runtime 선택지 개수(`List.length rr.runtimes`) 하나만 써요(`screen_pulse.ml:338`).
- 그 숫자는 턴 수를 모를 때만 턴 칸에 보여요. 24시간 지표와 Keeper 목록 합계를 둘 다 모를 때예요.
- 그다음 대체값은 shell 의 `counts.total_runtimes` 예요(`screen_pulse.ml:338-343`). 두 값은 같은 「슬롯 N」 문구로 그려요.
- 두 값은 다른 것을 세요. `total_runtimes` 는 일반 에이전트 수와 활동 중 Keeper 수의 합이에요(`server_dashboard_http_core.ml:596`).
- provider 상태·사용량 알림이 오면 Pulse 는 209 KB 를 다시 읽어요(`update_sse.ml:346`). Pulse 계획도 이 칸이 stale 이면 다시 읽어요(`view_fetches.ml:829-830`).

### 2.2 모델 지표와 `telemetry`

- 서버는 agent-core 사건(시작·도구 호출·도구 끝·턴 끝 등)마다 `telemetry` 를 보내요(`server_dashboard_observation_broadcast.ml:48-60`).
- 모델 지표 자료를 바꾸는 입력은 `model_metrics` 도 같이 보내요. `Telemetry_sample`, `Keeper_metrics`, `Runtime_metrics`, `Keeper_costs` 예요(같은 파일 53, 61-63, 75행).
- 서버의 모델 지표 stream 은 `model_metrics` 알림과 조회 창의 만료 시각에 다시 읽어요(`server_model_metrics_stream.ml` 의 `wait`).
- 측정 당시 TUI 는 `telemetry`·`attribution`·`runtime_observables` 에도 모델 지표를 stale 로 만들고 다시 읽었어요. 새 쓰기 없이 행이 24시간 창을 벗어나는 경우에는 별도 `model_metrics` 알림이 없었어요.

### 2.3 Keeper 목록

- `keeper_composite`·`keeper_runtime_trace` 알림은 대부분 `Keeper <이름>` 범위로 와요(`server_dashboard_observation_broadcast.ml:12-31, 48-60`). workspace 범위로 오는 것도 있어요(예: `Every_keeper_row`, 34행).
- 서버는 Keeper 범위 알림을 받으면 그 Keeper 의 composite 캐시만 버려요(같은 파일 106-116행).
- TUI 는 범위를 보지 않고 목록 전체를 읽어요(`update_sse.ml:525-527`). 한 번에 평균 175.5 KB 예요.
- TUI 는 `fresh=true` 로 읽어요. 이 읽기는 서버의 2초 캐시를 건너뛰고 `masc_keeper_list` 도구를 매번 돌려요(`server_routes_http_routes_channel_gate.ml:581, 671-674`). 1분 257번이 모두 도구 실행이었어요.
- 서버 `/api/v1/gate/keepers` 는 `name=` 으로 한 Keeper 만 읽을 수 있어요(`server_routes_http_routes_channel_gate.ml:636-645`). 도구 주석도 이 쓰임을 적어 두었어요. 한 Keeper 가 바뀌었다는 알림을 받은 쪽이 그 줄만 다시 읽어요(`keeper_tool_surface.ml:25-28`).

## 3. 제안

### 3.1 1층: Pulse 는 runtime/resolved 를 다시 읽지 않는다

- provider 알림 갈래(`update_sse.ml:346`)에서 `Nav.Pulse` 를 뺀다. Keepers 는 그대로 둔다(3.4).
- Pulse 계획(`view_fetches.ml:829-830`)에서 runtime/resolved 를 뺀다.
- `screen_pulse.ml` 의 턴 칸은 턴 수를 모르면 「슬롯 N」 대신 턴 읽기의 상태(읽는 중·없음·미보고·오류)를 보인다. 옆 Keeper 수 칸과 같은 표시다.
- 「슬롯 N」의 두 값은 턴 수가 아니었고 서로 다른 것을 셌다(2.1). shell 의 수는 shell 을 모를 때 0 이었다.
- Runtime 화면은 지금처럼 읽는다.

Pulse 계획은 다른 화면의 시작 읽기도 맡았다. TUI 는 Pulse 에서 시작하고, 시작 읽기(`bootstrap_fetches`)는 첫 화면의 계획을 돌린다. runtime 선택지를 그리는 곳은 Pulse 밖에 있다.

- Keepers: dive 머리줄의 runtime 이름(`ops_common.ml:557`), 채팅(`keeper_dive.ml:452`), 이미지 pill(`keeper_dive.ml:4147`).
- composer 의 `/model` 자동완성: 모든 화면(`update_nav.ml:350`).

그래서 읽기 두 개를 더한다.

- 시작 읽기의 공통 목록에 runtime/resolved 를 넣는다. 어느 화면에서 시작해도 `/model` 자동완성이 runtime 선택지를 안다.
- Keepers 계획이 값이 없거나 낡았을 때 직접 읽는다. 같은 갈래가 Runtime 의 setup inventory 를 읽는 것과 같은 모양이다.

### 3.2 2층: 모델 지표는 `model_metrics` 알림에만 다시 읽는다

- `telemetry`·`attribution`·`runtime_observables` 는 모델 지표 칸을 stale 로 만들지 않고, 다시 읽지도 않는다.
- `model_metrics` 는 지금처럼 칸을 stale 로 만들고, Pulse·Runtime 화면이면 다시 읽는다.
- 서버의 24시간 갱신 작업은 직전 읽기에서 확인한 만료 시각을 지난 값을 읽으면 workspace 범위의 `model_metrics` 알림을 보낸다. 비용 합계가 같거나 없더라도 알린다. 캐시를 유지하기 위해 만료 시각 전에 한 읽기는 알림을 만들지 않는다.
- `efficiency`·`runtime_metrics` 칸의 규칙은 바꾸지 않는다. 이 둘이 어느 알림으로 바뀌는지는 이 RFC 에서 재지 않았다.

### 3.3 3층: Keeper 범위 알림은 그 Keeper 한 줄만 읽는다

새 읽기:

- `Cmd.Get_keeper_row { name }` 는 `/api/v1/gate/keepers?name=<name>&detailed=true&fresh=true` 를 읽는다.
- 목록과 같은 wire decoder를 쓰되, 요청한 이름·읽기 시작 순서·줄·extras를 하나의 줄 조회 응답으로 전달한다. 이름 조회는 읽을 수 있는 줄 하나, 그 이름의 unreadable 항목 하나, 또는 둘 다 없는 빈 결과를 돌려줄 수 있다.

알림:

- `keeper_composite`·`keeper_runtime_trace` 의 범위가 `Keeper name` 이면 `Get_keeper_row { name }` 만 보낸다.
- 이때 목록 칸은 stale 로 만들지 않는다. 그 Keeper 의 `turn_records` 만 stale 로 만든다. 지금은 모든 Keeper 의 `turn_records` 를 stale 로 만든다(#55983, `fleet_store.ml` `mark_keeper_details_stale`).
- 범위가 workspace 이면 지금처럼 목록 전체를 읽는다.
- `keepers` dataset 알림(`update_sse.ml:450-452`)도 지금처럼 목록 전체를 읽는다.

**줄 응답을 반영하는 범위**

현재 전체 목록의 `apply_roster`는 줄과 선택을 다시 정하고, `apply_roster_extras`는 모든 Keeper의 pulse·진단 맵을 교체한다. 한 줄 응답은 전용 메시지에서 요청한 이름에만 적용한다. 줄과 extras의 적용 여부도 함께 결정한다.

| 이름 조회 결과 | 해당 Keeper에 반영할 내용 |
|---|---|
| 읽을 수 있는 줄 | 기존 줄을 교체하거나 새로 넣고, 이 이름의 unreadable 항목을 지운다. turn pulse와 diagnostics는 답이 준 값으로 교체하고 빠진 값은 지운다. sandbox profile과 candle 잔액은 기존 목록의 병합 규칙을 따라 값이 있을 때만 갱신한다. |
| unreadable | 읽을 수 있는 줄과 그 줄에서 온 extras를 지우고, 이 이름의 unreadable 항목을 응답값으로 교체한다. |
| 이름이 없는 정상 응답 | 줄, unreadable 항목, 그 이름의 roster 유래 pulse·진단·sandbox profile·candle 잔액을 지운다. 이름이 사라진 관측도 읽기 순서를 기록한다. |
| HTTP·디코드 실패 또는 요청 이름과 맞지 않는 응답 | 마지막 관측을 유지한다. 현재 읽기의 실패를 표시하고 목록 칸을 stale로 바꾼 뒤 전체 목록 조회를 요청한다. 이미 나간 복구 조회와는 합친다. 전체 조회까지 실패하면 기존 실패·재시도 흐름으로 돌아간다. |

다른 Keeper의 줄·extras는 보존한다. `roster_total`, `roster_truncated`, `candle_summary`는 전체 목록 응답에서만 갱신한다. 목록 칸에 값이 아직 없으면 전체 조회를 요청하고, 줄 하나를 전체 목록처럼 게시하지 않는다. 줄 조회의 성공으로 전체 목록의 freshness나 진행 중인 읽기를 정산하지 않는다.

반영한 뒤에는 합쳐진 전체 줄을 기준으로 선택을 유지하고, 선택한 Keeper가 빠졌으면 기존 선택 복구 규칙을 적용한다. 같은 줄 집합으로 `Runtime_store.sync_keeper_companies`와 scorecard·404 대체 표시를 갱신한다. 현재 화면이나 열린 상세창이 stale인 해당 Keeper의 `turn_records`를 쓰면 기존 후속 읽기를 실행한다.

**줄과 전체 목록이 엇갈릴 때**

같은 workspace·세션에서 읽기를 시작할 때 순번을 매긴다. 이름별로 마지막으로 반영한 순번과 전체 목록의 순번을 비교한다. 더 늦게 시작한 읽기의 관측을 이미 반영했으면 이전 읽기의 줄·extras·부재·실패를 버린다. 전체 목록 응답을 받을 때도 이름별로 이 규칙을 적용하므로 한 Keeper의 새 관측을 지키면서 다른 Keeper는 갱신할 수 있다. 전체 목록이 이름의 부재를 확정하면 그 뒤에 도착한 오래된 줄도 되살리지 않는다. 잘린 목록에 이름이 없다는 사실만으로 삭제를 확정하지 않는다.

나중에 시작한 줄 읽기가 **아직 진행 중**이면 먼저 끝난 전체 목록을 반영할 수 있다. 줄 읽기는 계속 유지하고 도착하면 그 이름을 다시 갱신한다. 같은 Keeper의 진행 중인 줄 조회는 합치고, 다른 이름은 각자의 경로에서 읽는다.

### 3.4 바꾸지 않는 것

- 서버 알림 형식과 서버 경로. 새 서버 경로를 만들지 않는다.
- `Observed.t` 와 `needs_fetch`.
- Keepers 화면에서 provider 알림 때 runtime/resolved 를 다시 읽는 것.
- #55562·#55532.

### 3.5 기대 값 셈

1.2절의 1분 측정에 대 본 값이에요.

| 층 | 지금 | 뒤 | 셈 |
|---|---:|---:|---|
| 1 | 10.25 MB | 0 | Pulse 에서 읽지 않음 |
| 2 | 28.69 MB | 약 8.7 MB | `model_metrics` 76개가 모두 읽기가 된다고 보고 76 × 114.7 KB |
| 3 | 45.11 MB | 약 2.0 MB | 알림 357개가 모두 줄 읽기가 된다고 보고 357 × 5.7 KB |
| 합 | 84.05 MB | 약 10.7 MB | |

- 줄 크기 5.7 KB 는 175.5 KB ÷ 31 로 어림한 값이에요. 3층을 만들 때 잰다.
- 3층에서는 요청 수가 257 → 최대 357 로 늘 수 있어요. 대신 요청 하나가 작아져요(6절).

### 3.6 dataset 알림: 이름 하나에 읽기 하나 (2026-12-05 덧붙임)

세 층은 알림이 말한 것보다 넓게 읽던 것을 좁혔다. 이 절은 반대쪽이다. 서버가 `workspace_dataset_changed` 프레임으로 이름을 알려도 TUI 가 다시 읽지 않던 데이터가 있었다. 그 화면을 열어 둔 채 기다리면 옛 값이 남았다. #57231 이 TUI 가 그 이름을 `sse_event` 타입으로 읽게 했고, #57232 가 빠져 있던 일곱 이름을 이었다.

규칙:

- 알림이 오면 그 이름의 칸을 stale 로 만든다.
- 그 칸을 그리는 화면이 떠 있으면 GET 하나를 보낸다. 떠 있지 않으면 stale 표시만 하고, 그 화면을 열 때 읽는다.
- 알림 하나에 GET 은 많아야 하나다. 같은 GET 이 이미 나가 있으면 실행기가 끝난 뒤 한 번만 더 보낸다(1.2절).
- `Update_sse.apply_dataset_notice` 가 `Sse_event.Types.workspace_dataset_named` 의 이름을 하나씩 모두 적는다. 이름을 더하면 빌드가 그 자리에서 멈춘다.

#57232 가 이은 일곱 이름:

| 알림 이름 | stale 로 만드는 것 | 읽기 | 알림 때 읽는 화면 |
|---|---|---|---|
| `repositories` | 저장소 목록과 저장소별 상세 | `Cmd.Get_repositories` | Infra 의 Repos 탭. 목록만 읽고, 답이 오면 고른 저장소의 상세를 읽는다 |
| `harness_verdicts` | harness 판정 | `Cmd.Get_harness_health` | Work 의 Harness 탭 |
| `clients` | MCP 클라이언트 목록 | `Cmd.Get_mcp_clients` | Runtime 의 Connectors 탭 |
| `account_emails` | setup inventory | `Cmd.Get_setup_inventory` | Account 창, Keepers 목록, Runtime 의 Quotas·Failover lanes 탭 |
| `lanes` | Lane 목록 | `Cmd.Get_lanes_inventory` | Runtime 의 Failover lanes 탭 |
| `keeper_costs` | Keeper 비용 | `Cmd.Get_keeper_costs` | Pulse, Keepers 목록, Runtime 의 Quotas·Efficiency 탭, 대상 Keeper 가 있는 context drawer |
| `keeper_metrics` | 알림이 이름을 준 Keeper 의 지표. 이름이 없으면 모든 Keeper 의 지표 | `Cmd.Get_keeper_metrics` | 그 Keeper 를 골랐고 Trace 의 지표 구역이 보일 때 |

- Keepers 목록은 개인 모드가 아닐 때만 해당한다.
- Lane 목록은 서버가 404 로 답했거나 세션을 거절한 뒤에는 알림이 와도 다시 묻지 않는다.

읽기를 시작하지 않는 다섯 이름:

- `runtime_metrics`: 서버가 이 알림마다 `model_metrics` 와 `telemetry` 관찰 알림을 같이 보낸다. TUI 는 그 관찰 알림으로 runtime 지표 칸을 stale 로 만든다. 3.2절이 그대로 둔 규칙이다.
- `machine_live`: machine 화면은 frame 을 자기 stream 으로 받는다.
- `play_seats`·`play_room`: TUI 에 그 화면이 없다.
- `patchbay`: TUI 에 패치베이 랙 화면이 없다. 대시보드 랙이 이 알림으로 다시 읽는다.

알림 뒤의 읽기가 쓰기 전의 답을 받지 않게 하는 짝:

- 일곱 GET 가운데 서버의 응답 캐시(`Dashboard_cache`)를 거치는 것은 harness 판정과 Keeper 비용 둘이다.
- 둘 다 쓰는 쪽이 캐시를 먼저 비우고 그다음 알린다. harness 판정은 `Eval_calibration.install_written_observer`, Keeper 비용은 `Keeper_types_support.install_cost_row_written_observer` 로 잇는다(#57233).

3.3절을 쓴 뒤 바뀐 이름:

- 3.3절이 말한 `keepers` dataset 알림은 지금 없다. Keeper 목록 전체를 다시 읽게 하는 것은 이름 없이 오는 `keeper_roster_changed` 프레임과 workspace 범위의 `keeper_composite`·`keeper_runtime_trace` 알림이다. `keeper_row_changed` 프레임은 그 Keeper 한 줄을 읽는다.

## 4. 대안

알림 뒤 N ms 기다렸다 한 번 읽기(debounce):

- 장점: 코드 한 곳만 바꿔요.
- 단점: 읽기 수만 줄여요. 알림이 말한 것보다 넓게 읽는 원인은 남아요.
- 단점: N 을 고를 근거가 없고, 화면이 N ms 늦어져요.

서버가 알림에 바뀐 줄을 실어 보내기(delta push):

- 장점: 다시 읽기가 아예 없어요.
- 단점: 알림 형식과 서버를 바꾸고, 대시보드도 같이 바꿔야 해요.
- 3층 뒤에 남은 비용이 크면 다시 봐요.

Pulse 에서 모델 지표 stream(`/api/v1/models/metrics/stream`)을 열기:

- 장점: 서버가 `model_metrics` 알림과 조회 창의 만료 시각에 새 값을 보내요.
- 단점: 연결이 하나 늘고, 한 번에 114 KB 는 그대로예요. 읽는 양은 2층과 비슷해요.

알림 뒤 Keeper 목록 읽기에서 `fresh=true` 를 빼고 서버의 2초 캐시를 쓰기:

- 장점: TUI 한 줄만 바꿔요.
- 단점: 캐시는 stamp 가 같으면 2초 안에 만든 목록을 다시 줘요(`server_routes_http_routes_channel_gate.ml:684-686`). stamp 는 Keeper 설정·runtime 폴더와 candle 파일의 stat, 대시보드 투영 캐시의 무효화 세대, registry 수예요(같은 파일 536-569행).
- 단점: Keeper 범위 알림은 그 무효화 세대를 올리지 않아요. broadcast 는 그 Keeper 의 composite·trace 캐시만 버려요(`server_dashboard_observation_broadcast.ml:106-116`). 세대는 operator 조작과 Keeper API POST 만 올려요(`invalidate_snapshot_json` 호출처 여섯 곳).
- 그래서 알림을 만든 변화가 stamp 의 파일을 쓰지 않았으면, 알림 바로 뒤 읽기가 바뀌기 전 목록을 받아요. TUI 는 다음 알림까지 그 목록을 Fresh 로 둬요.
- 단점: stamp 가 모든 변화를 본다 해도 아낄 것이 적어요. 1분 알림 357개 사이의 읽기는 대부분 stamp 가 바뀐 뒤라 캐시를 못 써요.
- 도구 설명도 알림 뒤에는 `fresh` 를 쓰라고 해요(`config/tools/masc_keeper_list.toml:31-34`). 그래서 `fresh=true` 는 그대로 두고 3층으로 가요.

## 5. 단계와 확인

### 5.1 층마다

| 층 | store 시험 | 실측 |
|---|---|---|
| 1 | Pulse 에서 provider 알림이 GET 을 만들지 않는다. Pulse 계획에 runtime/resolved 가 없다. Runtime·Keepers 화면은 알림 때 지금처럼 읽는다. Pulse 에서 Keepers 로 가면 읽는다. 시작 읽기는 어느 화면에서든 읽는다 | 1분 runtime/resolved 0번 |
| 2 | `telemetry` 알림 뒤 모델 지표 칸이 stale 이 아니고 GET 이 없다. `model_metrics` 알림 뒤에는 GET 이 하나다 | 1분 모델 지표 읽기 ≤ `model_metrics` 알림 수 |
| 3 | `Keeper alpha` 알림은 `Get_keeper_row alpha` 하나만 만든다. workspace 알림은 목록 전체를 읽는다. 줄 답은 목록의 같은 줄을 바꾼다. 늦게 시작한 줄 답을 오래된 목록 답이 덮지 않는다. unreadable 로 옮긴다 | 1분 Keeper 목록 바이트 |

3층의 store 시험은 시작 순번과 응답 도착 순서를 따로 지정한다.

| 입력과 도착 순서 | 확인할 결과 |
|---|---|
| alpha와 beta가 있는 목록에 alpha 줄 하나 도착 | beta의 pulse·진단·줄과 목록 전체 집계가 보존된다. 선택한 alpha의 열린 상세창은 stale인 turn 기록을 다시 읽는다. |
| alpha가 있던 목록에 이름 조회의 빈 답 또는 unreadable 답 도착 | 빈 답이면 alpha의 줄·unreadable·줄 유래 extras가 사라진다. unreadable이면 해당 항목만 남는다. 다른 이름의 선택·자료는 보존된다. |
| 전체 1 → 줄 2 시작, 줄 2 → 전체 1 도착 | 2의 정상 줄·부재·unreadable 각각을 1이 덮지 않는다. beta는 전체 1에서 갱신된다. |
| 줄 1 → 전체 2 시작, 전체 2 → 줄 1 도착 | 2가 관측한 줄이나 확정한 부재가 남는다. 늦게 도착한 줄 1의 extras도 적용되지 않는다. |
| 전체 1 → 줄 2 시작, 전체 1 → 줄 2 도착 | 1이 먼저 표시되고 2의 응답이 해당 이름을 갱신한다. |
| 최신 줄 조회 실패 후 새 알림 없음 | 마지막 줄과 실패 사실이 남고 전체 조회가 한 번 나간다. 성공하면 최신 목록이 표시되고, 실패하면 기존 실패 상태에서 다시 읽을 수 있다. |

- 시험은 main 에서 먼저 실패하는 것을 hosted Test 로 본다.

### 5.2 실측 비교

- 알림 수는 Keeper 활동량을 따라가요. 그래서 옛 빌드와 새 빌드를 같은 60초에 나란히 띄워요. 둘 다 중계기 뒤에 두면 같은 알림을 받아요.
- 옛 빌드는 `919a8874` 바이너리를 복사해 둬요.
- 비교 값은 경로별 GET 수, 바이트, 알림 하나당 바이트예요.

### 5.3 #55562·#55532 실측 (참고)

- r 뒤 중복(#55562 첫째): 아티팩트를 제목으로 부르는 문서에서 r 을 8번 눌렀어요.
  - 문서 GET 이 1번, 아티팩트 목록(158 KB) GET 이 3번 더 나갔어요.
  - r 한 번에 0.5건·약 60 KB 예요. 그런 문서는 위키 31개 중 1개예요.
- 같은 때 Pulse 의 알림 읽기는 초당 7~14건이었어요. 그래서 보류를 그대로 둬요.
- #55532 의 「불러오는 중」 칸은 `Probing_health` 잠금 뒤에 가려져요(`update_http.ml:51-77`). 화면에 보이는 문제는 따로 있어요. 잠긴 화면은 「Try again shortly」라고 쓰지만, r 을 누르기 전에는 다시 시도하지 않아요. 이 RFC 밖이에요.

## 6. 열린 질문

- `name=` 한 줄 읽기의 실제 크기와 도구 실행 비용은 3층을 만들 때 재요.
- 요청 수가 늘 때 읽기 quota(`check_agent_rate_limit`)에 걸리는지. 측정 동안 429 는 0건이었어요.
- 대시보드도 알림마다 목록 전체를 읽는지. #56018 의 HITL 다섯 경로도 frame 마다 다시 읽어요.
- `keeper_chat_operation_event` 와 `chat_operation` 알림이 1분에 6,594·6,561건이에요. TUI 는 이 둘로 GET 을 만들지 않지만, frame 처리 비용은 재지 않았어요.
