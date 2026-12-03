---
rfc: "one-snapshot-build-per-source-revision"
title: "operator snapshot 은 입력이 바뀔 때 한 번만 짓고, execution 과 mission 루프는 그 결과를 받아 쓴다"
status: Draft
created: 2026-12-03
updated: 2026-12-03
author: vincent + claude
related: ["keeper-row-facts-are-kept-in-memory-by-their-writers"]
---

# RFC: operator snapshot 은 입력이 바뀔 때 한 번만 짓고, execution 과 mission 루프는 그 결과를 받아 쓴다

- 상태: Draft. §1 은 정할 것, §2 는 실측, §3 은 지금 코드, §4 는 제안, §5 는 고르지 않은 길, §6 은 판정 기준, §7 은 이 RFC 가 다루지 않는 가장 큰 몫이다.
- 코드 기준: origin/main `58ee59ca74cad`. 실측: 2026-12-01·12-02(UTC) 운영(`~/me`)의 시스템 로그와 도구 호출 원장. 측정 스크립트는 PR 본문에 있다.
- 관련: `RFC-keeper-row-facts-are-kept-in-memory-by-their-writers.md`(이하 행 사실 RFC).

## 1. 정할 것 (운영자)

1. execution 루프와 mission 루프가 snapshot 을 따로 짓지 않고, operator 루프가 깔아 둔 것을 받아 쓰게 할 것인가. 제안은 예다.
2. actor 가 있거나 `full=true` 인 execution 요청도 같은 결과를 받아 쓰게 할 것인가. 제안은 예이고, 루프 둘을 묶은 뒤에 한다(2단계, §4.5). mission 의 actor 있는 요청과 operator digest 는 이 RFC 에서 바꾸지 않는다(§2.5).

## 2. 무슨 일이 있었나

세 루프와 요청 경로가 같은 snapshot 을 따로 짓는다(§3). 아래 실측은 그 빌드가 얼마나 크고, 서로 얼마나 겹치고, 다른 일을 얼마나 늦추는지를 본다.

### 2.1 빌드 규모

시스템 로그의 `[snapshot_json] total` 줄은 1초를 넘은 빌드만 찍는다.

| 날짜 (UTC) | 1초 넘은 빌드 | 시간 합 | p50 | 최대 |
|---|---|---|---|---|
| 12-01 | 851 | 2,304 s | 2.1 s | 25.0 s |
| 12-02 | 1,291 | 4,132 s | 2.4 s | 36.2 s |

12-02 는 08~12시에 몰렸다. 이 4시간에 776번(하루의 60%), 시간 합 2,538 s, p50 2.7 s, p95 6.6 s 였다. 첫 빌드가 시작해서 마지막 빌드가 끝날 때까지 3.99시간이고, 그동안 동시에 도는 빌드는 평균 0.18개다(2,538 s ÷ 14,373 s).

0.5초를 넘은 단계 시간 2,055 s 중 2,010 s(98%)가 `keepers_json` 단계다. 이 단계가 0.5초를 넘은 빌드는 806번, p50 2.1 s, p95 5.1 s 였다.

### 2.2 빌드 하나 안에서

`keepers_json` 은 Keeper 31행을 세마포어 16칸으로 묶어 읽는다(`operator_control_snapshot.ml:32-41`). 로그에는 느린 행만 남는다. 대기와 작업 중 하나가 500 ms 를 넘으면 `wait`·`work` 줄이, 행 작업이 300 ms 를 넘으면 `sub-op` 줄이 나온다. 12-02 08~12시의 값이다.

| 줄 | 행 수 | 값 |
|---|---|---|
| `wait`·`work` | 15,199 | 세마포어 대기 p50 366 ms, p90 1,512 ms. 작업 p50 679 ms, p90 1,300 ms. 대기가 대기와 작업 합의 43%. 대기 1초 초과 20.7% |
| `sub-op` | 15,954 | 행 작업 p50 646 ms. `trust` p50 607 ms(p90 1,196 ms). `audit` p50 1 ms(p90 131 ms). `meta`·`phase`·`activity` 0 ms. `trust` 합 11,710 s 가 행 작업 합 12,496 s 의 94% |

- 세마포어는 프로세스에 하나다(`_keeper_sem`). 31행에 16칸이라 빌드 하나만 돌아도 둘째 묶음은 첫 묶음을 기다린다. 그래서 `wait` 이 있다는 것만으로 빌드끼리 겹쳤다고 읽지 않는다.
- 행 사실 RFC 는 11월 34분 동안 느린 행 867개의 중앙값을 `trust` 186 ms, `audit` 164 ms, `meta` 23 ms 로 쟀고, L1~L3 뒤 세 값이 0 ms 근처가 되는 것을 목표로 잡았다. 창과 부하가 달라 직접 견줄 수 없다. 같은 로그 줄로 12-02 를 보면 `audit` 1 ms 와 `meta` 0 ms 는 목표대로이고 `trust` 는 607 ms 다. `audit` 가 줄었으니 이 서버는 L4(#53378, 11-19 병합)를 포함한다. main 이 한 줄이라 그보다 먼저 병합된 L2d(#53222, #53225, #53245)와 L3a(#53267)도 포함한다.

### 2.3 빌드끼리의 겹침과 주기

12-02 08~12시 빌드 776번을 시작 시점의 이웃으로 나눴다. 묶음은 자기 길이로 정하지 않는다.

| 묶음 | 빌드 | p50 | p90 |
|---|---|---|---|
| 혼자 시작(도는 빌드 없음, 5초 안에 시작하는 빌드 없음) | 521 | 2.68 s | 5.16 s |
| 2초 안에 다른 빌드와 같이 시작한 것 중 먼저 시작한 빌드 | 69 | 2.41 s | 5.32 s |
| 다른 빌드가 이미 도는 중에 시작 | 106 | 3.61 s | 6.52 s |
| 나머지(2~5초 뒤에 다른 빌드가 시작) | 80 | - | - |

12-01 하루도 방향이 같다. 혼자 시작 601번 p50 1.95 s, 다른 빌드가 도는 중에 시작 110번 p50 2.98 s.

- 혼자 시작한 빌드가 가장 많고(67%), 이것도 p50 2.7 s 가 걸린다. 빌드 하나의 비용이 이미 크다.
- 다른 빌드가 도는 중에 시작하면 p50 이 35% 길다(3.61 s 대 2.68 s). 이 차이가 모두 겹침 때문이라 해도, 더한 시간은 106번 × 약 0.9 s, 시간 합의 4% 쯤이다.

시작 시각 사이 간격을 2초 칸으로 세면 60 s 와 120 s 에서 뚜렷한 봉우리가 보인다. 배경(앞뒤 8~16 s 떨어진 칸의 평균) 대비 30 s 4.3배, 60 s 5.8배, 120 s 4.6배다. 56~70 s 구간의 초과 쌍이 498개라서, 776번 중 약 500번이 60초 주기 줄기에 걸려 있다. 60 s 간격 루프가 둘(operator, execution)이라는 코드(§3)와 맞는다.

시간별로 세면 12-02 는 10시 203번, 11시 197번, 09시 193번, 08시 183번이고 12-01 은 10시 188번, 11시 148번이다(UTC, 1초 넘은 빌드가 끝난 시각 기준). 루프 셋이 간격 상한으로 짓는 빌드는 시간당 60 + 60 + 30 = 150번이다(§3). 08~12시 4시간으로는 상한 합이 240 + 240 + 120 = 600번인데 관측은 776번이다. 상한을 다 채워도 설명되지 않는 빌드가 4시간에 최소 176번(시간당 44번)이다. 요청 경로 둘이 빌드를 짓는다는 코드 읽기(§3)와 같은 쪽을 가리키지만, 어느 요청이 지었는지는 로그에 없다(§2.5).

### 2.4 다른 일에 미치는 영향

도구 호출 원장에서 `masc_board_post_get`, `keeper_artifact_read`, `masc_board_list` 의 `duration_ms` 를 읽었다. 빌드 구간은 로그 시각에서 `total` 값을 뺀 값이다. 12-02 는 UTC 하루가 끝난 뒤 다시 읽었다.

| 구간 | 12-02 호출 | p50 | p90 | 1초 넘음 | 12-01 호출 | p50 | p90 | 1초 넘음 |
|---|---|---|---|---|---|---|---|---|
| 빌드가 하나도 없는 분 | 1,064 | 8 ms | 100 ms | 0.3% | 3,104 | 3 ms | 68 ms | 0.5% |
| 빌드가 있는 분, 호출은 빌드와 안 겹침 | 348 | 394 ms | 2,191 ms | 27.9% | 590 | 105 ms | 779 ms | 7.3% |
| 호출이 진행 중인 빌드와 겹침 | 27 | 1,135 ms | 6,964 ms | 55.6% | 45 | 450 ms | 3,594 ms | 22.2% |

호출 전체로 보면 12-02 는 1,439건에 p50 13 ms, p90 805 ms, p99 2,998 ms 이고 8.0%가 1초를 넘었다. 12-01 은 3,739건에 p50 5 ms, p90 202 ms, p99 1,731 ms 이고 1.8%가 1초를 넘었다. 빌드가 있는 분에 든 호출은 12-02 26.1%, 12-01 17.0%이고, 진행 중인 빌드와 겹친 호출은 1.9%와 1.2%다.

5초를 넘은 호출은 12-02 에 9건, 12-01 에 10건이고, 20초를 넘은 호출은 하루에 1건씩이다.

실행 화면 렌더는 10초를 넘을 때만 단계별 시간을 로그에 남긴다. snapshot 단계는 snapshot 읽기와 그 뒤의 `with_current_keeper_observations`(Candle 관측을 읽고 행에 투영한다)를 합친 시간이다(`dashboard_execution.ml:762-768`).

| 날짜 (UTC) | 10초 넘은 렌더 | snapshot 단계가 총 시간에서 차지한 몫 | 총 시간 | enrich 최대 |
|---|---|---|---|---|
| 12-01 | 2 | 100% | 11~12 s | 9 ms |
| 12-02 | 17 | 55~100%, 중앙값 92% | 10~36 s | 860 ms |

같은 경합이 다른 갱신 루프에서는 시간 초과로 나온다. 12-02 의 `refresh_timeout` 실패 줄이다(12-01 은 괄호).

| 갱신 루프 | 실패 줄 |
|---|---|
| Shell sources | 129 (71) |
| full_health_snapshot | 76 (8) |
| Tools sources | 26 (10) |
| operator_digest | 19 (13) |
| operator_snapshot | 9 (0) |
| telemetry sources, execution_trust | 각 5 (0) |
| mission, execution | 각 3 (0) |
| 24h cost sources | 2 (0) |

### 2.5 읽는 법과 한계

- 관찰이다. 빌드와 느린 도구가 같이 움직인다는 것만 보였다. 빌드가 지연의 원인이라는 증명은 아니다.
- 빌드가 있는 분인데 겹치지 않은 호출도 빌드 없는 분보다 35~49배 느리다(p50 비). 겹침만으로 설명되지 않는다. 호출이 몰리는 시간과 빌드가 몰리는 시간이 겹쳤을 수 있다.
- 1초를 넘은 빌드만 로그에 있다. 짧은 빌드는 세지 않았다.
- 겹친 호출 표본이 작다(27건과 45건).
- 빌드를 호출자별로 나누는 표시가 로그에 없다. 60 s 주기에 걸린 빌드가 약 500번이라는 것은 주기로 어림한 값이다.
- 요청이 짓는 빌드도 로그에 따로 없다. 시스템 로그에 대시보드 요청 줄이 없고(12-02 08~12시에 대시보드 경로가 나온 줄은 인증 거절 6줄뿐이다), 도구 호출 원장에는 HTTP 요청이 없다. 요청 경로가 빌드를 짓는다는 것은 코드 읽기(§3)이고, 몇 번인지는 모른다.
- 시간당 150번 상한은 변경 입력으로 깨는 읽기의 간격으로 센 값이다. 마감 시각으로 깨는 읽기의 간격 제한은 코드에서 찾지 못했다(`proactive_refresh.ml`). 상한을 넘은 빌드가 있었다면 §2.3 의 176번은 줄어든다.
- mission 의 actor 있는 요청은 snapshot 말고 operator digest 도 읽는다(`dashboard_briefing.ml:246`). digest 빌드는 이 RFC 의 측정에 없다.
- 12-02 서버의 시작 줄에는 빌드 식별자가 없다. L2d~L4 를 포함한다는 판단(§2.2)은 `audit`·`meta` 값이 줄어든 것을 근거로 한다.

## 3. 지금 코드

**snapshot 을 짓는 곳은 루프 셋과 요청 경로 둘이다.** 루프부터 본다.

| 루프 | 간격·시간 제한 | snapshot 을 짓는 곳 |
|---|---|---|
| operator snapshot | `MASC_OPERATOR_REFRESH_INTERVAL_S`(기본 60 s, 최소 10 s). 시간 제한은 간격의 0.8배 | `server_dashboard_http_core_snapshot_refresh.ml:53-72` 가 `Server_dashboard_operator_snapshot_compute.observe_current` 를 부른다. `~actor:"dashboard"`, `~include_messages:true` |
| execution | 60 s. 시간 제한 `MASC_DASHBOARD_EXECUTION_REFRESH_TIMEOUT_S`(기본 48 s, 30~300 s) | `server_dashboard_http_execution_surfaces.ml` 의 `start_execution_refresh_loop` → `Dashboard_execution.observe_current` → `dashboard_execution.ml:762`. actor 를 넘기지 않는다. `include_messages:false` |
| mission | 120 s. 시간 제한 60 s | `server_dashboard_http_core_mission.ml:78-81` → `Dashboard_briefing.observe_current` → `dashboard_briefing.ml:235`. actor 를 넘기지 않는다. `include_messages:false` |

- 셋 다 `view = summary`, `include_keepers = true`, `include_summary_fields = false`, `lightweight_summary = true` 로 `Dashboard_projection_cache.operator_snapshot_observation` 을 부른다. 이 함수는 `Current` 정책으로 읽으므로 캐시 없이 매번 `compute_snapshot` 을 돈다(`operator_control_snapshot.ml:823`). 캐시는 `Reuse` 정책에만 있다.
- actor 가 비면 `normalize_actor_name` 이 `dashboard` 로 둔다(`dashboard_projection_cache.ml`). 세 루프의 actor 는 모두 `dashboard` 다. 인자가 다른 것은 `include_messages` 뿐이다.
- `lightweight_summary = true` 이면 `recent_messages` 는 빈 목록이다(`operator_control_snapshot.ml:782-785`). `include_messages` 는 결과를 바꾸지 않는다.
- actor 로 결과가 달라지는 칸은 `pending_confirm_envelope` 하나다(`operator_control_snapshot.ml:792`). `lib/` 에서 이 이름을 읽는 곳은 만드는 곳뿐이다(`rg -w` 결과 1건).
- 세 루프는 읽기 사이에 간격을 둔다(`change_read_spacing_s` = 각 루프의 간격). 루프 하나 안에서는 겹치지 않는다. 루프 사이에는 겹침을 막는 곳이 없다.

**깨우는 입력.** `server_observation_refresh.ml` 에서 `affects_snapshot` 은 `affects_execution` 이 참인 입력에서 `Keeper` 의 `Turn_preview`, `Board`, `Transport_state` 를 뺀 것이다. execution 만 깨우는 입력은 `Turn_preview` 와 `Board` 이고, mission 은 snapshot 입력에 `Operator_judgment Command_namespace` 와 `Tool_host_attention` 을 더한 것이다.

**Owner 는 이미 revision 을 센다.** `Server_dashboard_operator_snapshot_observation` 은 `source_revision`, `admitted_revision`, 시도 순번, 완료 알림(`Installed`, `Failed`, `Source_changed`, `Invalidated`)을 가진다. 관측을 설치하면 JSON 본문과 다음 마감 시각, 완료 상태를 든다. 설치된 관측을 다른 화면이 `Dashboard_projection_read.observation` 으로 꺼내는 읽기 함수는 없다.

**요청 경로.**

- operator 기본 요청(`server_dashboard_http_core_operator_snapshot_http.ml:49-56`)은 `Owner.observation_is_usable` 이 false 일 때만 그 자리에서 짓는다. 진행 중인 빌드에 합류하지 않는다.
- execution 기본 요청(actor 없음, `full` 아님)은 발행된 관측이 있으면 그것을 돌려주고, 없을 때만 한 번 짓는다(`cached_execution_or_first_observation`, `server_dashboard_http_execution_surfaces.ml:1080`). `force=true` 요청은 짓고 그 결과를 발행한다.
- actor 가 있거나 `full=true` 인 execution 요청은 `match actor, full_mode` 의 마지막 갈래로 간다(`server_dashboard_http_execution_surfaces.ml:1952`, 주석 `Authenticated dashboards use this path too` 는 2042). 응답 캐시 키에 execution 발행 번호(`generation`, `publication_ticket`)가 들어 있다. 루프가 발행할 때마다 키가 바뀌고, 그 뒤 첫 요청이 `Dashboard_execution.observe_current` 를 불러 snapshot 을 `Current` 로 짓는다. actor 는 auth gate 가 요청에 붙인 principal(`Server_auth_context.current`)이나 bearer 토큰, 익명 actor 힌트에서 나온다(`server_auth.ml:483-497`). 이 URL(`GET /api/v1/dashboard/execution?light=true`)을 부르는 곳은 TUI(`lib/masc_tui/protocol/wire_work.ml:8`)와 대시보드(`tasks-tab.ts:155`, `keepers-api.ts:3393`)다. 브라우저는 세션 쿠키로 인증한다(`dashboard/src/core/auth.ts:13`). 몇 곳이 몇 초마다 부르는지는 모른다.
- mission 요청 중 actor 가 있는 것은 actor 마다 120 s TTL 캐시로 짓는다(`server_dashboard_http_core_mission.ml` 의 `raw_json` 156, `deep_surface_cache_ttl_s = 120.0`). actor 가 없는 요청은 Owner 가 가진 답을 돌려준다(`default_json` 112).
- briefing 의 `Reuse` 읽기(30 s 캐시, `dashboard_briefing.ml:222-233`)는 `Dashboard_briefing.json` 이 쓴다. 이 함수를 `lib/` 에서 부르는 곳은 `Dashboard_briefing_sections` 하나이고, 그 모듈을 부르는 곳은 `lib/` 에 없다(`rg -w` 결과, 시험과 `bin/main_eio.ml` 의 별칭 한 줄 제외). 운영 경로는 `Current` 만 쓴다.

## 4. 제안

**4.1 짓는 곳은 operator Owner 하나다.** `Dashboard_execution.observe_current` 와 `Dashboard_briefing.observe_current` 를 각각 둘로 나눈다.

- snapshot 관측을 받아 화면을 조립하는 함수.
- snapshot 을 짓고 위 함수를 부르는 지금 함수. 요청 경로가 계속 쓴다.

두 루프는 앞의 함수만 부른다. 앞의 함수는 지금처럼 `with_current_keeper_observations ~config` 를 자기가 적용한다(`dashboard_execution.ml:766-768`, `dashboard_briefing.ml:238-240`). 그 처리는 Owner 의 관측에 들어 있지 않다. Owner 는 설치한 관측을 `Dashboard_projection_read.observation` 으로 꺼내는 읽기 함수를 하나 더 낸다. 선택 인자는 늘리지 않는다.

2단계에서는 actor 가 있거나 `full=true` 인 execution 요청도 앞의 함수를 부른다. Owner 에 쓸 만한 관측(`observation_is_usable`)이 없을 때만 지금 함수로 짓는다. operator 기본 요청이 이미 이 규칙이다(§3). 조립 함수는 `~light` 를 그대로 받아서 `full=true` 응답이 읽는 나머지 자료는 그대로 읽는다. 읽지 않게 되는 것은 snapshot 빌드뿐이다. snapshot 읽기는 `light` 와 상관없이 같은 인자(`lightweight_summary:true`)로 부른다(`dashboard_execution.ml:762-764`).

**4.2 깨우는 것.**
- execution 루프는 Owner 의 `Installed Source_read` 와 execution 만 깨우는 입력(`Turn_preview`, `Board`)으로 깬다.
- mission 루프는 `Installed Source_read` 와 mission 만 깨우는 입력(`Operator_judgment Command_namespace`, `Tool_host_attention`)으로 깬다.
- snapshot 과 겹치는 입력은 두 루프가 직접 구독하지 않는다. 직접 구독하면 새 snapshot 이 깔리기 전에 옛 snapshot 으로 한 번 조립하고 또 한 번 조립한다.
- execution 만 깨우는 입력이 오면 이미 깔린 snapshot 으로 자기 몫만 다시 조립한다.

**4.3 실패.** operator 빌드가 실패하거나 일부만 읽으면 execution 과 mission 은 새로 짓지 않고 그 실패를 같이 낸다. 다시 읽는 것은 operator 루프가 자기 간격에 맞춰 한다.

**4.4 바뀌는 약속.**
- snapshot 과 겹치는 입력으로 깨는 execution 과 mission 은 operator 빌드 시간(p50 2.7 s)만큼 늦게 나온다. execution 의 읽기 간격은 지금도 60 s 라서 최대 지연은 같다. mission 은 120 s 에서 60 s 로 짧아진다.
- operator 빌드가 실패하면 세 화면이 같이 실패한다. 지금은 셋이 따로 실패한다.
- `affects_snapshot` 이 snapshot 이 읽는 입력의 유일한 정의가 된다.
- 2단계: actor 가 있는 execution 요청이 돌려주는 keepers 칸은 Owner 가 마지막에 깐 관측이다. 최대 operator 간격(60 s)만큼 묵은 값이다. 지금은 루프가 발행한 뒤 첫 요청이 그 순간 짓는다. actor 없는 기본 요청은 이미 깔린 것을 돌려준다(§3).

**4.5 요청 경로(2단계).** 요청이 짓는 빌드 수는 로그로 못 잰다. 1단계 구현 PR 이 Owner 가 짓는 빌드를 로그에 한 줄로 남긴다(1초를 넘은 것만, 시작 출처 `Source_read`·`Default_request` 와 걸린 시간). 1단계가 깔린 뒤 `[snapshot_json] total` 줄 수에서 이 줄 수를 빼면 Owner 밖 빌드가 남는다. 그 값이 가장 바쁜 시간에 시간당 30번을 넘으면 2단계를 한다. 30번은 평균 동시 빌드 0.02개(30 × 2.7 s ÷ 3,600 s)이고, 지금은 0.18개다(§2.1). 30번 아래면 이득이 작아 2단계를 접는다.

**4.6 시험.**
1. 입력 하나에 operator 빌드가 정확히 한 번 일어나고, 세 화면이 그 revision 의 결과를 낸다.
2. 빌드 중 들어온 입력은 빌드를 한 번 더 일으킨다. 입력 전에 시작한 읽기가 설치한 관측은 현재 revision 으로 깔리지 않는다.
3. 실패와 일부 읽기는 세 화면에 같이 가고, 다시 읽기는 한 번이다.
4. 같은 fixture 에서 새 조립 함수가 낸 execution·briefing 결과가 지금 함수(자기 snapshot 을 짓는 쪽)의 결과와 같다. `with_current_keeper_observations` 를 거친 값이 같은지도 본다. 시각과 `trace_id` 처럼 호출마다 달라지는 값은 뺀다.
5. (2단계) actor 가 있는 execution 요청은 Owner 의 관측으로 조립되고 snapshot 빌드를 일으키지 않는다. Owner 에 쓸 만한 관측이 없으면 한 번만 짓는다.

새 설정 키는 없다.

**4.7 기대 효과(어림).** 1단계: execution 루프는 60 s 간격 상한이라 4시간에 최대 240번, mission 루프는 120 s 간격이라 최대 120번 짓는다. §2.3 의 초과 쌍 498개는 60 s 간격 루프 둘이 상한 가까이 돈다는 뜻이다. 이 구간 776번 중 execution 몫 240번(31%)이 사라지고, mission 의 1초 넘는 빌드가 있으면 최대 360번(46%)까지 사라진다. 2단계: 상한으로 설명되지 않는 빌드가 최소 176번(23%)이고 요청 경로가 그 출처 후보다(§2.3). 요청 경로가 출처 전부라면 두 단계 뒤에 Owner 의 최대 240번(31%)만 남는다.

- 빌드 하나는 지금보다 빠르지 않다. 혼자 시작한 빌드가 p50 2.7 s 인 것은 그대로다.
- 겹침이 더하던 시간은 시간 합의 4% 쯤이라, 시간 합은 빌드 수가 주는 만큼 준다.
- 실행 화면의 10초 넘는 렌더(12-02 17건)에서 execution 이 snapshot 을 짓는 시간이 빠진다. snapshot 단계에는 `with_current_keeper_observations` 가 남는다. 그 시간이 얼마인지는 따로 잰 적이 없다.

## 5. 고르지 않은 길

- **빌드를 다른 스레드로 옮긴다.** 이미 `Pool_work.Cpu` 로 넘겨 돈다(`server_dashboard_operator_snapshot_compute.ml:10-12`).
- **대시보드 계산 전체를 폭 1~2 줄로 세운다.** 빌드가 겹치는 일이 적다. 시작할 때 다른 빌드가 도는 경우는 14%이고 평균 동시 빌드는 0.18개다. 겹침이 병목이라는 증거가 약하다. `run_dashboard_compute` 를 부르는 곳이 `lib/server/` 의 다섯 파일 여덟 곳에 흩어져 있어서(`rg -w`, 정의와 래퍼 제외) 일부만 줄 세우면 몇 곳만 고친 꼴이 된다. 폭은 새 운영 값이 된다. §2.4 의 다른 갱신 루프 시간 초과는 이 판단 밖이다.
- **행 하나를 캐시하고 무효화 표를 둔다.** 행 사실 RFC 가 가는 방향이 다르다. 행이 남의 쓰기에 기대고 무효화 표가 새 파생 저장소가 된다.
- **요청이 진행 중인 빌드에 합류한다.** 합류할 빌드가 없는 순간에는 요청이 직접 짓는다. 이미 깔린 관측을 받아 쓰는 쪽(§4.1)이 짓는 곳을 하나로 둔다.

## 6. 켜기 전과 켠 뒤의 판정 기준

켜기 전: §4.6 의 시험이 CI 에서 통과한다. `Dashboard_execution`·`Dashboard_briefing` 의 조립 함수가 `pending_confirm_envelope` 를 읽지 않는다는 `rg -w` 결과를 PR 에 붙인다.

켠 뒤: 배포 24시간 이상 지난 날의 §2 표를 같은 방법(PR 본문의 스크립트)으로 다시 만든다. 값싼 도구 호출이 1,000건 이상인 날끼리만 견준다. 기준일 둘의 값이 크게 다르므로(아래 둘째 줄) 하루 값 하나로 정하지 않고 이틀 이상 본다.

| 보는 값 | 배포 전 | 판정 |
|---|---|---|
| 가장 바쁜 시간의 1초 넘은 빌드 수 | 12-01 188, 12-02 203 | 1단계 뒤 120 이하, 2단계 뒤 70 이하 |
| 값싼 도구 호출 중 1초 넘은 비율 | 12-01 1.8%, 12-02 8.0% | 내려간다 |
| `refresh_timeout` 실패 줄(하루) | 12-01 102, 12-02 277 | 줄어든다 |

판정선 120 과 70 은 계산에서 나왔다. 1단계는 최대 90번(60 + 30)을 지우므로 203번에서 113번 안팎이 남고, 2단계는 최소 44번을 더 지우므로 69번 안팎이 남는다. 둘에 여유를 두었다. 가장 바쁜 시간이 100번 아래인 날은 부하가 달라 견주지 않는다. 실행 화면 10초 넘은 렌더는 판정에 넣지 않는다. 조립 함수가 빌드를 빼면 렌더 시간이 기계적으로 줄어서 판정이 되지 못한다.

첫 줄이 판정선을 채웠는데 나머지가 그대로면 빌드 수가 지연을 만든다는 가설이 틀린 것이다. 그 경우 이 층은 중복 제거로만 남고 다음 일은 §7 이다.

## 7. 이 RFC 가 다루지 않는 가장 큰 몫: 빌드 하나의 비용

혼자 시작한 빌드가 p50 2.7 s 이고, 행 일의 94%가 `trust` 단계다(§2.2). 이 RFC 의 제안은 빌드 수를 줄일 뿐 빌드 하나를 싸게 하지 못한다.

- `trust` 가 행마다 읽는 것은 결정 기록, 최근 도구 호출, receipt, 승인 audit, 승인 대기, runtime blocker, attention 이다(`keeper_runtime_trust_snapshot.ml:698-740`). 이 중 앞의 셋은 행 사실 RFC 가 메모리 값으로 옮겼다.
- 승인 대기 저장소는 12-03 에 비어 있다(`~/me/.masc/gate/` 에 `pending.json` 이 없다). 승인 대기 읽기는 `trust` 607 ms 의 원인이 아니다.
- `trust` 안의 단계별 시간은 로그에 없다. 어느 읽기가 607 ms 의 대부분인지는 모른다. 행 하나를 혼자 읽을 때 걸리는 시간도 못 쟀다(MCP 완료 줄에 소요 시간이 없다). 31행이 16칸을 나눠 쓰므로 607 ms 에 같은 도메인에서 도는 다른 행의 시간이 섞였을 수 있다.
- 다음 단계는 `trust` 의 하위 읽기 시간을 `sub-op` 줄에 더해 어느 읽기가 큰지 재는 것이다. 이 RFC 의 구현과 따로 한다.
