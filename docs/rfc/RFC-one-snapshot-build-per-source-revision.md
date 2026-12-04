---
rfc: "one-snapshot-build-per-source-revision"
title: "operator snapshot 은 입력이 바뀔 때 한 번만 짓고, execution 루프는 그 결과를 받아 쓴다"
status: Draft
created: 2026-12-03
updated: 2026-12-04
author: vincent + claude
related: ["keeper-row-facts-are-kept-in-memory-by-their-writers"]
---

# RFC: operator snapshot 은 입력이 바뀔 때 한 번만 짓고, execution 루프는 그 결과를 받아 쓴다

- 상태: Draft. §1 은 정할 것, §2 는 실측, §3 은 지금 코드, §4 는 제안, §5 는 고르지 않은 길, §6 은 판정 기준, §7 은 이 RFC 가 다루지 않는 가장 큰 몫이다.
- 코드 기준: origin/main `98f162bddc188`. 실측: 2026-12-01·12-02(UTC) 운영(`~/me`)의 시스템 로그와 도구 호출 원장. 측정 스크립트는 이 RFC 를 올리고 고친 PR(#56634, #56637) 본문에 있다. 표의 p50·p90 은 순위 값이다(보간하지 않는다).
- 실측한 날의 서버는 지금 코드와 다르다. snapshot 을 짓는 루프가 하나 더 있었다(mission, 120 s 간격. #56838 뒤로 서버가 이 루프를 시작하지 않는다). 빌드 하나가 읽는 것을 줄인 PR(#56819, #56910, #56948, #56970, #57063)도 아직 없었다. §2 의 빌드 수와 빌드 시간은 그날의 값이다.
- 관련: `RFC-keeper-row-facts-are-kept-in-memory-by-their-writers.md`(이하 행 사실 RFC).

## 1. 정할 것 (운영자)

1. **간격 설정(코드 없음).** `MASC_OPERATOR_REFRESH_INTERVAL_S` 를 운영값 30 s 에서 코드 기본값 60 s 로 돌릴 것인가. 이 RFC 의 구현보다 먼저 정한다. 제안은 기준선을 먼저 재고 그 값으로 가르는 것이다(§6). 간격을 그대로 두고 지금 코드로 도는 날의 값을 이틀 이상 잰다. 가장 바쁜 시간에 1초 넘은 빌드가 쓴 시간 합이 60 s 아래이고 기준선 날들에 갱신 시간 초과가 없으면 간격을 바꾸지 않는다. 줄일 시간이 로그에 보이지 않아서다. 그 밖에는 운영자가 얻는 것과 내는 것을 놓고 정한다. 얻는 것은 빌드 시간이다. operator 빌드가 간격대로면 시간당 60번 준다. 지금 상한 180번(§2.3)의 33%다. 같은 설정이 operator digest 루프의 간격도 정해서(§3) digest 읽기도 간격대로면 절반이 된다. 그 시간은 위 합에 없다. 그래서 시간 초과는 digest 루프의 것도 같이 본다. 내는 것은 신선도다. operator 화면과 digest 가 바뀐 것을 최대 30 s 늦게 싣는다. 값싼 도구 호출이 빨라지는지는 간격을 바꾼 앞뒤 며칠을 견줘서는 가를 수 없다(§6). 그래서 그 비교를 판정으로 두지 않는다.
2. **1단계.** execution 루프가 snapshot 을 따로 짓지 않고, operator 루프가 깔아 둔 것을 받아 쓰게 할 것인가(§4). 제안은 1 과 같은 기준선으로 가르는 것이다. 1단계가 없애는 것은 execution 루프의 빌드다. 간격대로면 시간당 60번이다. 기준선의 가장 바쁜 시간에 1초 넘은 빌드가 쓴 시간 합이 60 s 아래이고 기준선 날들에 snapshot 을 짓는 두 루프의 갱신 시간 초과가 없으면 접는다. 그때 1단계가 아끼는 시간은 많아야 120 s 쯤이고, 한 시간의 3.3% 다(§6). 그 밖에는 그 합을 놓고 운영자가 정한다. 어림은 §6 에 있다. 빌드 하나를 싸게 하는 일(§7)이 더 들어가면 1단계가 아끼는 시간도 같이 준다.
3. **2단계.** actor 가 있거나 `full=true` 인 execution 요청도 같은 결과를 받아 쓰게 할 것인가(§4.5). 1단계 뒤 Owner 밖 빌드가 많을 때만 한다.

## 2. 무슨 일이 있었나

루프 둘과 요청 경로가 같은 snapshot 을 따로 짓는다(§3). 실측한 날에는 루프가 셋이었다. 아래 실측은 그날의 빌드가 얼마나 되고, 서로 얼마나 겹치고, 다른 일과 같이 움직이는지를 본다.

### 2.1 빌드 규모

시스템 로그의 `[snapshot_json] total` 줄은 1초를 넘은 빌드만 찍는다.

| 날짜 (UTC) | 1초 넘은 빌드 | 시간 합 | p50 | 최대 |
|---|---|---|---|---|
| 12-01 | 851 | 2,304 s | 2.1 s | 25.0 s |
| 12-02 | 1,291 | 4,132 s | 2.4 s | 36.2 s |

12-02 는 08~12시에 몰렸다. 이 4시간(이하 창)에 776번(하루의 60%), 시간 합 2,538 s, p50 2.7 s, p95 6.6 s 였다. 첫 빌드가 시작해서 마지막 빌드가 끝날 때까지 3.99시간이고, 그동안 동시에 도는 빌드는 평균 0.18개다(2,538 s ÷ 14,373 s).

0.5초를 넘은 단계 시간 2,055 s 중 2,010 s(98%)가 `keepers_json` 단계다. 이 단계가 0.5초를 넘은 빌드는 806번, p50 2.1 s, p95 5.1 s 였다.

### 2.2 빌드 하나 안에서

`keepers_json` 은 Keeper 31행을 슬롯 16개짜리 세마포어로 읽는다(`operator_control_snapshot.ml:32-41`). 로그에는 느린 행만 남는다. 대기와 작업 중 하나가 500 ms 를 넘으면 `wait`·`work` 줄이, 행 작업이 300 ms 를 넘으면 `sub-op` 줄이 나온다. 12-02 창의 값이다.

| 줄 | 행 수 | 값 |
|---|---|---|
| `wait`·`work` | 15,199 | 세마포어 대기 p50 366 ms, p90 1,512 ms. 작업 p50 679 ms, p90 1,300 ms. 대기가 대기와 작업 합의 43%. 대기 1초 초과 20.7% |
| `sub-op` | 15,954 | 행 작업 p50 646 ms. `trust` p50 607 ms(p90 1,196 ms). `audit` p50 1 ms(p90 131 ms). `meta`·`phase`·`activity` 0 ms. `trust` 합 11,710 s 가 행 작업 합 12,496 s 의 94%, `audit` 합 666 s 가 5% |

- `sub-op` 줄의 `audit` 는 승인 audit 가 아니다. 행의 metrics 끝줄과 tool audit 를 읽는 시간이다(`operator_control_snapshot.ml:349-363`). 승인 audit 읽기는 `trust` 안에 있다(`keeper_runtime_trust_snapshot.ml:719-722`).
- 세마포어는 프로세스에 하나다(`_keeper_sem`). 31행에 슬롯이 16개라 빌드 하나만 돌아도 뒤쪽 15행은 앞 슬롯이 비기를 기다린다. 그래서 `wait` 이 있다는 것만으로 빌드끼리 겹쳤다고 읽지 않는다.
- 행마다 잰 시간의 합은 행이 겹쳐 돈 만큼 부풀어 있다. `trust` 합 11,710 s 는 빌드 시간 합 2,538 s 의 4.6배이다. `trust` 607 ms 는 행 16개가 같이 도는 동안 잰 값이고, 행 하나를 혼자 읽는 시간이 아니다(§7).
- 행 사실 RFC 는 11월 34분 동안 느린 행 867개의 중앙값을 `trust` 186 ms, `audit` 164 ms, `meta` 23 ms 로 쟀고, L1~L3 뒤 세 값이 0 ms 근처가 되는 것을 목표로 잡았다. 12-02 의 `audit` 1 ms 와 `meta` 0 ms 는 목표 근처이고 `trust` 는 607 ms 다. 두 측정은 창과 부하가 달라 직접 견주지 않는다. 12-02 서버의 시작 줄에는 빌드 식별자가 없어서 어느 층까지 들어갔는지는 값으로 가르지 않는다.

### 2.3 빌드 수는 수요가 아니라 간격이 정한다

12-02 창의 빌드 776번을 시작 시점의 이웃으로 나눴다. 빌드 자기 길이로는 나누지 않는다.

| 시작 때 | 빌드 | p50 | p90 |
|---|---|---|---|
| 혼자(도는 빌드 없음, 5초 안에 시작하는 빌드 없음) | 521 | 2.68 s | 5.16 s |
| 2초 안에 다른 빌드와 같이 시작한 것 중 먼저 시작한 빌드 | 69 | 2.41 s | 5.32 s |
| 다른 빌드가 이미 도는 중에 시작 | 106 | 3.61 s | 6.52 s |
| 그중 도는 빌드가 2초 안에 시작한 것(같이 시작한 쌍의 둘째) | 70 | 2.65 s | 6.18 s |
| 그중 도는 빌드가 2초 넘게 전에 시작한 것(끼어든 것) | 36 | 4.59 s | 8.19 s |
| 나머지(2~5초 뒤에 다른 빌드가 시작) | 80 | - | - |

12-01 하루도 방향이 같다. 혼자 시작 601번 p50 1.95 s, 다른 빌드가 도는 중에 시작 110번 p50 2.98 s.

- 혼자 시작한 빌드가 가장 많고(67%), 이것도 p50 2.7 s 가 걸린다. 빌드 하나의 비용이 이미 크다.
- 겹침 때문에 느려진 것은 끼어든 36번(5%)이다. p50 이 혼자 시작한 빌드의 1.7배다. 같이 시작한 쌍의 둘째 70번은 혼자 시작한 빌드와 같다. 겹침이 더한 시간은 시간 합의 3~4% 쯤이다(끼어든 36번의 평균 차 1.9 s 합 67 s, 위 표 106번의 p50 차 0.9 s 합 99 s 를 2,538 s 로 나눈 값).
- 다른 빌드의 시작과 2초 안에 시작한 빌드가 146번(19%)이다. 서로 다른 루프가 같은 입력에 같이 깨서 각자 짓는 흔적이다. 위 표의 69번과 70번을 더한 139번과는 수가 다르다. 두 수가 왜 다른지는 다시 재지 않아 모른다.

시작 시각 사이 간격을 2초 구간으로 세면 30 s 의 배수(30·60·90·120·150·180 s)에서만 봉우리가 보인다. 배경(앞뒤 8~16 s 떨어진 구간의 평균) 대비 4.30, 5.80, 3.18, 4.61, 2.32, 2.72배다. 15 s 의 홀수 배(15·45·75·105·135·165 s)는 0.41~0.59배로 배경 아래다. 간격이 P 인 루프는 2P 와 3P 에도 쌍을 만든다. 그래서 봉우리 높이로 루프별 빌드 수를 나누지 않고, 30 s 간격 루프가 있다는 코드(§3)와 맞는다는 것까지만 읽는다.

시간별로 세면 12-02 는 10시 203번, 11시 197번, 09시 193번, 08시 183번이고 12-01 은 10시 188번, 11시 148번이다(UTC, 1초 넘은 빌드가 끝난 시각 기준). 그날의 루프 셋이 간격 상한으로 짓는 빌드는 운영값(operator 30 s, execution 60 s, mission 120 s)으로 시간당 120 + 60 + 30 = 210번이고, 창 4시간이면 480 + 240 + 120 = 840번이다. 관측 776번은 그 상한의 92%이고, 시간당 값은 상한의 87~97%다. 지금은 루프가 둘이라 같은 식의 상한이 시간당 120 + 60 = 180번이다.

- 그날의 루프 셋만으로 설명되는 수다. 요청 경로가 지은 빌드는 이 로그로 가려내지 못한다(§2.5).
- 변경으로 깬 읽기는 앞 읽기가 시작하고 간격이 지난 뒤에 시작한다(`proactive_refresh.ml:168-184`). 상한에 이만큼 가까우면 이 창에서는 읽을 입력이 간격마다 있었다는 뜻이다. 빌드 수를 정한 것은 수요가 아니라 간격이다.

### 2.4 다른 일과 같이 움직이는가

도구 호출 원장에서 `masc_board_post_get`, `keeper_artifact_read`, `masc_board_list` 의 `duration_ms` 를 읽었다. 빌드 구간은 로그 시각에서 `total` 값을 뺀 값이다. 12-02 는 UTC 하루가 끝난 뒤 다시 읽었다. 창은 12-02 08~12시(240분 중 237분에 빌드가 있다)와 12-01 10~12시(120분 중 111분)다.

| 구간 | 12-02 호출 | p50 | p90 | 1초 넘음 | 12-01 호출 | p50 | p90 | 1초 넘음 |
|---|---|---|---|---|---|---|---|---|
| 창 안, 빌드 없는 분 | 21 | 143 ms | 619 ms | 4.8% | 0 | - | - | - |
| 창 안, 빌드 있는 분(안 겹침) | 199 | 840 ms | 2,455 ms | 43.7% | 58 | 294 ms | 2,132 ms | 20.7% |
| 창 안, 도는 빌드와 겹침 | 25 | 1,024 ms | 6,244 ms | 52.0% | 16 | 629 ms | 3,594 ms | 25.0% |
| 창 밖, 빌드 없는 분 | 1,043 | 7 ms | 89 ms | 0.2% | 3,104 | 3 ms | 68 ms | 0.5% |
| 창 밖, 빌드 있는 분(안 겹침) | 149 | 23 ms | 619 ms | 6.7% | 532 | 85 ms | 626 ms | 5.8% |
| 창 밖, 도는 빌드와 겹침 | 2 | - | - | - | 29 | 218 ms | 7,829 ms | 20.7% |

창 안 전체로는 12-02 가 245건에 p50 784 ms, p90 2,371 ms, 41.2%가 1초를 넘었다. 12-01 은 74건에 p50 404 ms, 21.6%다. 창 밖은 12-02 1,194건 p50 8 ms(1.2%), 12-01 3,665건 p50 4 ms(1.4%)다. 5초를 넘은 호출은 12-02 에 9건, 12-01 에 10건이고, 20초를 넘은 호출은 하루에 1건씩이다.

실행 화면 렌더는 10초를 넘을 때만 단계별 시간을 로그에 남긴다. snapshot 단계는 snapshot 읽기와 그 뒤의 `with_current_keeper_observations`(Candle 관측을 읽고 행에 투영한다)를 합친 시간이다(`dashboard_execution.ml:763-769`).

| 날짜 (UTC) | 10초 넘은 렌더 | snapshot 단계가 총 시간에서 차지한 몫 | 총 시간 | enrich 최대 |
|---|---|---|---|---|
| 12-01 | 2 | 100% | 11~12 s | 9 ms |
| 12-02 | 17 | 55~100%, 중앙값 92% | 10~36 s | 860 ms |

같은 시간대에 다른 갱신 루프의 시간 초과도 나온다. 같은 원인인지는 가르지 못했다. 12-02 의 `refresh_timeout` 실패 줄이다(12-01 은 괄호). 연속 실패의 첫 번째, 임계값에 닿을 때, 그 뒤 2의 거듭제곱 번째에만 WARN 이 남아서(`proactive_refresh.ml:88-93`) 줄 수는 실패 수가 아니다.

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

- 관찰이다. 빌드와 느린 도구가 같이 움직인다는 것만 보였고, 빌드가 지연의 원인이라는 증명은 아니다.
- 느림은 창 안에서만 크다. 창 밖에서는 빌드가 있는 분의 호출도 p50 23 ms(12-01 85 ms)다. 창 안은 거의 모든 분에 빌드가 있어서 '빌드 있는 분'과 '창'을 가를 수 없다.
- 창 안의 빌드 없는 분(21건)도 143 ms 로 창 밖(8 ms)의 약 18배다. 서버나 장비가 통째로 느려져서 빌드와 값싼 도구가 같이 느려졌을 가능성이 남는다.
- 호출이 몰려서 느려졌다는 설명은 자료와 반대다. 12-02 창의 호출은 245건으로 하루 1,439건의 17%다.
- 빌드는 `Pool_work.Cpu` 로 넘겨 돈다(`server_dashboard_operator_snapshot_compute.ml:10-12`). 그런데도 값싼 도구가 왜 느려지는지, pool 자리를 같이 쓰는지는 확인하지 못했다.
- 1초를 넘은 빌드만 로그에 있다. 그래서 '1초 넘은 빌드 수'는 빌드 빈도가 아니라 느려진 빌드의 수이기도 하다. 짧은 빌드는 세지 않았다.
- 겹친 호출 표본이 작다.
- 빌드를 호출자별로 나누는 표시가 로그에 없다. 루프가 지은 빌드와 요청이 지은 빌드를 가를 수 없다. 요청이 짓는 빌드도 로그에 따로 없다. 시스템 로그에 대시보드 요청 줄이 없고(12-02 창에 대시보드 경로가 나온 줄은 인증 거절 6줄뿐이다), 도구 호출 원장에는 HTTP 요청이 없다.
- operator digest 를 짓는 루프는 따로 있고(§3), 그 빌드는 `[snapshot_json] total` 줄을 남기지 않는다. 이 RFC 의 빌드 수에 digest 빌드는 없다. 실측한 날에는 mission 빌드도 digest 를 읽었다.
- §2.3 의 시간당 210번 상한은 변경으로 깬 읽기의 간격으로 센 값이다. 마감 시각으로 깬 읽기는 간격을 열지 않는다(`proactive_refresh.ml:168-173`). 마감으로 깬 읽기가 상한 위에 더해질 수 있다. 관측 776번이 상한 840번 아래라서 이 창에서는 더해진 것이 보이지 않는다.

## 3. 지금 코드

**snapshot 을 짓는 곳은 루프 둘과 요청 경로다.** 루프부터 본다.

| 루프 | 간격·시간 제한 | snapshot 을 짓는 곳 |
|---|---|---|
| operator snapshot | `MASC_OPERATOR_REFRESH_INTERVAL_S`. 코드 기본 60 s, 최소 10 s(`server_dashboard_http_core_operator.ml:5-11`). 운영 프로세스는 30 s 다. 12-02 `operator_snapshot` 실패 9줄이 모두 `timeout_s=24.0` 이고 시간 제한은 간격의 0.8배(`server_dashboard_http_core_snapshot_refresh.ml:56`)라서 24 ÷ 0.8 = 30 이다. 12-03 에 운영 프로세스의 환경값도 30 으로 읽었다 | `server_dashboard_http_core_snapshot_refresh.ml:61-73` 가 `Server_dashboard_operator_snapshot_compute.observe_current` 를 부른다. `~actor:"dashboard"`, `~include_messages:true` |
| execution | 60 s(`server_dashboard_http_execution_surfaces.ml:1644`). 시간 제한 `MASC_DASHBOARD_EXECUTION_REFRESH_TIMEOUT_S`(기본 48 s, 30~300 s) | `start_execution_refresh_loop` → `Dashboard_execution.observe_current` → `dashboard_execution.ml:763`. actor 를 넘기지 않는다. `include_messages:false` |

- 둘 다 `view = summary`, `include_keepers = true`, `include_summary_fields = false`, `lightweight_summary = true` 로 `Dashboard_projection_cache.operator_snapshot_observation` 을 부른다. 이 함수는 `Current` 정책으로 읽으므로 캐시 없이 매번 `compute_snapshot` 을 돈다(`operator_control_snapshot.ml:827`). 캐시는 `Reuse` 정책에만 있다.
- actor 가 비면 `normalize_actor_name` 이 `dashboard` 로 둔다(`dashboard_projection_cache.ml`). 두 루프의 actor 는 모두 `dashboard` 다. 인자가 다른 것은 `include_messages` 뿐이다.
- `lightweight_summary = true` 이면 `recent_messages` 는 빈 목록이다(`operator_control_snapshot.ml:786-789`). `include_messages` 는 결과를 바꾸지 않는다.
- actor 로 결과가 달라지는 필드는 `pending_confirm_envelope` 하나다(`operator_control_snapshot.ml:796`). `lib/` 에서 이 이름을 읽는 곳은 만드는 곳뿐이다(`rg -w` 결과 1건).
- 변경으로 깬 읽기 사이에 간격이 있다(`change_read_spacing_s` = 각 루프의 간격, `proactive_refresh.ml:168-184`). 처음 읽기와 마감·재시도로 깬 읽기는 간격을 열지 않는다. 루프 하나 안에서는 겹치지 않는다. 루프 사이에는 겹침을 막는 곳이 없다.
- 행의 `last_turn_ago_s` 같은 값은 짓는 시각에 계산한다(`operator_control_snapshot.ml:321`).
- `MASC_OPERATOR_REFRESH_INTERVAL_S` 는 operator digest 루프의 간격과 시간 제한도 정한다(`server_dashboard_http_core_digest_refresh.ml:49-52`). digest 는 snapshot 을 짓지 않는다. Keeper 마다 meta 파일과 attention 을 읽고(`operator_digest.ml:292-319`), snapshot 빌드처럼 `Pool_work.Cpu` 로 넘겨 돈다(`server_dashboard_operator_digest_compute.ml:5-7`).

**깨우는 입력.** `server_observation_refresh.ml` 에서 `affects_snapshot` 은 `affects_execution` 이 참인 입력에서 `Keeper` 의 `Turn_preview` 와 `Board` 를 뺀 것이다(코드는 `Transport_state` 도 거짓 갈래에 적지만 `affects_execution` 에서 이미 거짓이다). execution 만 깨우는 입력은 `Turn_preview` 와 `Board` 다.

**Owner.** `Server_dashboard_operator_snapshot_observation`(이하 Owner)은 `source_revision`, `admitted_revision`, 시도(`attempt`), 완료 알림(`Installed`, `Failed`, `Source_changed`, `Invalidated`)을 가진다. 입력이 오면 `source_revision` 이 하나 오른다. 관측을 설치하면 JSON 본문과 다음 마감 시각, 완료 상태를 들고, 그때 `admitted_revision` 을 현재 `source_revision` 으로 맞춘다(`…_observation.ml:160-167`). `attempt` 는 시작할 때의 revision 을 들지 않는다(`begin_attempt`, `:151-154`). 입력 전에 시작한 읽기가 입력 뒤에 설치되면 현재 revision 으로 깔린다. 설치된 관측을 `Dashboard_projection_read.observation` 으로 꺼내는 읽기 함수는 없다.

**요청 경로.**

- operator 요청(`GET /api/v1/operator`) 중 actor 도 인자도 없는 기본 요청(`server_dashboard_http_core_operator_snapshot_http.ml:49-56`)은 `Owner.observation_is_usable` 이 false 일 때만 그 자리에서 짓는다. 도는 빌드에 합류하지 않는다.
- 인증된 요청(actor 있음)과 인자 있는 요청은 호출마다 짓는다. 캐시도 Owner 도 거치지 않는다(같은 파일 `:64-87`, 라우트 `server_routes_http_routes_dashboard.ml:773-788`). `dashboard/src` 의 시험이 아닌 코드와 TUI 에는 이 경로를 부르는 코드가 없다(`rg -F '/api/v1/operator' dashboard/src -g '!*.test.ts'` 로 찾으면 `/action`, `/confirm`, `/digest` 뿐이고 `lib/masc_tui` 는 0건이다).
- MCP operator snapshot 도구는 캐시를 무효로 하고 직접 읽는다. operator CAS 명령의 관측 절반이라 묵은 값을 주면 안 된다고 주석에 적혀 있다(`operator_tool.ml:248-260`). 이 RFC 가 바꾸지 않는다.
- execution 기본 요청(actor 없음, `full` 아님)은 발행된 관측이 있으면 그것을 돌려주고, 없을 때만 한 번 짓는다(`cached_execution_or_first_observation`, `server_dashboard_http_execution_surfaces.ml:1083`). 그 설치가 `Cache_installed Request_read` 로 execution 루프를 깨운다(`:1637`). `force=true` 요청은 짓고 그 결과를 발행한다.
- actor 가 있거나 `full=true` 인 execution 요청은 `match actor, full_mode` 의 마지막 갈래로 간다(`server_dashboard_http_execution_surfaces.ml:1974`, 주석 `Authenticated dashboards use this path too` 는 2065). 응답 캐시 키에 execution 발행 번호(`generation`, `publication_ticket`)가 들어 있다. 루프가 발행할 때마다 키가 바뀌고, 그 뒤 첫 요청이 `Dashboard_execution.observe_current` 를 불러 snapshot 을 `Current` 로 짓는다. actor 는 auth gate 가 요청에 붙인 principal(`Server_auth_context.current`)이나 bearer 토큰, 익명 actor 힌트에서 나온다(`server_auth.ml:284-298`). 이 URL(`GET /api/v1/dashboard/execution?light=true` 에 `view` 인자를 붙인 것)을 부르는 곳은 TUI(`lib/masc_tui/protocol/wire_work.ml:8`)와 대시보드(`task-sources.ts:85`, `keepers-api.ts:3403`)다. `view` 인자가 붙은 요청도 이 갈래에서 같은 캐시 값을 쓴다(`Task_projection`). 브라우저는 세션 쿠키로 인증한다(`dashboard/src/core/auth.ts:12`). 몇 곳이 몇 초마다 부르는지는 모른다.

## 4. 제안

**4.1 짓는 곳은 operator Owner 하나다.** `Dashboard_execution.observe_current` 를 둘로 나눈다.

- snapshot 관측을 받아 화면을 조립하는 함수.
- snapshot 을 짓고 위 함수를 부르는 지금 함수. 요청 경로가 계속 쓴다.

execution 루프는 앞의 함수만 부른다. 앞의 함수는 지금처럼 `with_current_keeper_observations ~config` 를 자기가 적용한다(`dashboard_execution.ml:767-769`). 이 적용은 Owner 의 관측에 들어 있지 않다. 선택 인자는 늘리지 않는다. Owner 는 세 가지를 바꾼다.

- 설치한 관측과 그 revision 을 `Dashboard_projection_read.observation` 으로 꺼내는 읽기 함수, 그리고 지금 `source_revision` 을 읽는 함수를 낸다.
- `attempt` 가 시작할 때의 `source_revision` 을 든다. 설치할 때 현재 revision 이 아니라 이 값을 관측에 찍는다. 입력 전에 시작한 읽기가 현재 revision 으로 깔리지 않는다.
- 1초를 넘은 빌드마다 시작 출처와 걸린 시간을 로그 한 줄로 남긴다(§4.5).

execution 관측은 쓴 snapshot 의 revision(`snapshot_revision`)을 든다. 설치는 이 값에 대해 단조다. 더 낮은 `snapshot_revision` 의 관측은 이미 깔린 더 높은 것을 덮지 못한다. 1단계에서도 요청 경로는 자기 snapshot 을 짓는데, 짓기 전에 Owner 의 `source_revision` 을 읽어 같은 방식으로 찍는다. 이 규칙이 없으면 요청이 깐 새 값을 루프가 Owner 의 더 오래된 snapshot 으로 덮는다. 지금은 `Cache_installed Request_read` 가 루프를 깨우고(`server_dashboard_http_execution_surfaces.ml:1637`), 루프가 새로 지어서 덮는다.

2단계에서는 actor 가 있거나 `full=true` 인 execution 요청도 앞의 함수를 부른다. Owner 에 쓸 만한 관측(`observation_is_usable`)이 없을 때만 지금 함수로 짓는다. operator 기본 요청이 이미 이 규칙이다(§3). 조립 함수는 `~light` 를 그대로 받아서 `full=true` 응답이 읽는 나머지 자료는 그대로 읽는다. 읽지 않게 되는 것은 snapshot 빌드뿐이다. snapshot 읽기는 `light` 와 상관없이 같은 인자(`lightweight_summary:true`)로 부른다(`dashboard_execution.ml:763-765`).

**4.2 깨우는 것.** Owner 알림에 execution 루프가 이렇게 답한다.

| Owner 알림 | execution 루프 |
|---|---|
| `Installed Source_read`, `Installed Default_request` | 새 관측으로 조립한다 |
| `Failed Source_read`, `Failed Default_request` | 실패한 관측(`unavailable` 자리표시나 일부 읽기)으로 조립해 같이 낸다. 스스로 다시 읽지 않는다 |
| `Source_changed` | 아무것도 안 한다. operator 루프가 읽고 `Installed` 로 알린다 |
| `Invalidated` | 아무것도 안 한다. 쓸 만한 관측이 `Installed` 로 다시 깔릴 때까지 조립하지 않는다 |

- 자기 입력(`Turn_preview`·`Board`)으로 깨면, Owner 에 쓸 만한 관측이 있을 때 그것으로 자기 몫만 다시 조립한다. 쓸 만한 관측이 없으면 조립하지 않고 다음 `Installed` 를 기다린다. 처음 읽기도 같다.
- snapshot 과 겹치는 입력은 execution 루프가 직접 구독하지 않는다. 직접 구독하면 새 snapshot 이 깔리기 전에 옛 snapshot 으로 한 번 조립하고 또 한 번 조립한다.
- 읽기 사이 간격은 지금 그대로다. `Installed` 도 execution 루프에는 변경 입력이라서 60 s 간격을 같이 쓴다. 조립 비용을 아직 못 쟀다(§2.5). 간격을 열면 조립과 발행 횟수가 operator 간격(운영 30 s)까지 늘 수 있다. 비용을 잰 뒤 따로 정한다.
- snapshot 에서 온 마감은 Owner 가 가진다. 조립 함수의 다음 마감은 자기 몫만 쓴다. 정책 마감(`dashboard_execution.ml:836`)과 최근 완료 태스크가 하루 뒤 사라지는 시각(`:904-908`)이고, snapshot 마감(`snapshot_observation.next_deadline_unix`, `:909`)은 뺀다. 빼지 않으면 마감이 지날 때 옛 snapshot 으로 한 번 조립하고 Owner 의 `Installed` 뒤 또 한 번 조립한다.

**4.3 실패와 시간 제한.** operator 빌드가 실패하거나 일부만 읽으면 Owner 본문이 `unavailable` 자리표시로 바뀌거나 일부 읽기로 남고(`…_observation.ml:193-207`), 두 화면이 같이 그 상태를 낸다. 다시 읽는 것은 operator 루프가 자기 간격과 실패 재시도 간격에 맞춰 한다.

execution 갱신 루프의 `on_result` 는 일부 읽기(`Partial`)에서 `Incomplete_read` 를 내서 자기 재시도를 돌린다(`server_dashboard_http_execution_surfaces.ml:1666-1667`). Owner 의 일부 읽기를 그대로 받으면 재시도마다 같은 관측으로 다시 조립한다. snapshot 빌드는 아니지만 조립과 실패 줄이 되풀이된다. 이 재시도를 Owner 의 다음 읽기에 맞출지는 구현 PR 이 정한다.

시간 제한도 operator 것 하나가 두 화면에 적용된다. 운영값은 24 s(= 0.8 × 30 s)이고, 지금 execution 은 48 s 를 쓴다. 24~48 s 걸리는 빌드는 execution 에서도 실패로 바뀐다. 12-02 에 24 s 를 넘은 빌드는 4번이고(12-01 은 1번) 48 s 를 넘은 것은 없다(최대 36.2 s).

**4.4 바뀌는 약속.**
- 신선도. 입력이 쉬지 않고 들어올 때 execution 발행까지 걸리는 최악 시간이 늘 수 있다. 아래 값은 빌드 하나를 실측한 날의 p50 2.7 s 로 잡은 것이다. 지금은 execution 간격 60 s 와 빌드를 더한 약 63 s 다. 바뀐 뒤에는 operator 읽기를 기다리는 시간(운영 30 s)과 빌드, execution 간격(60 s)을 더한 약 93 s 다. §1.1 의 60 s 를 고르면 약 123 s 다. 평균도 지금 약 33 s 에서 약 48 s 로 는다(operator 대기 평균 15 s + 빌드 2.7 s + execution 대기 평균 30 s). 간격을 열면 줄지만 조립 비용을 모른다(§4.2).
- 나이 값. 행의 `last_turn_ago_s` 같은 값은 짓는 시각에 계산된다(§3). `Turn_preview`·`Board` 로 깬 execution 읽기는 지금 snapshot 을 새로 지어 이 값이 새로 계산된다. 바뀐 뒤에는 Owner 의 snapshot 을 쓰므로 최대 operator 간격과 빌드 시간(운영 30 s 에 위 빌드 시간을 더한 약 33 s)만큼 묵은 값이 나온다.
- 실패와 시간 제한. operator 빌드가 실패하면 두 화면이 같이 실패한다. 지금은 따로 실패한다. 시간 제한은 24 s 하나다(§4.3).
- `affects_snapshot` 이 snapshot 이 읽는 입력의 유일한 정의가 된다.
- 2단계. actor 가 있는 execution 요청이 돌려주는 keepers 필드는 Owner 가 마지막에 깐 관측이다. 최대 operator 간격만큼 묵은 값이다. 지금은 루프가 발행한 뒤 첫 요청이 그 순간 짓는다. actor 없는 기본 요청은 이미 깔린 것을 돌려준다(§3).

**4.5 요청 경로(2단계).** 요청이 짓는 빌드 수는 로그로 못 잰다. §2.3 의 상한 계산이 루프만으로 맞아서 요청 경로가 지은 빌드가 있다는 증거도 없다. 1단계 구현 PR 이 Owner 가 짓는 빌드를 로그에 한 줄로 남긴다(1초를 넘은 것만, 시작 출처 `Source_read`·`Default_request` 와 걸린 시간). 1단계가 깔린 뒤 `[snapshot_json] total` 줄 수에서 이 줄 수를 빼면 Owner 밖 빌드가 남는다. 그 값이 가장 바쁜 시간에 시간당 30번을 넘으면 2단계를 한다. 30번은 빌드 하나를 실측한 날의 p50 2.7 s 로 잡으면 평균 동시 빌드 0.02개다(30 × 2.7 s ÷ 3,600 s). 실측한 날에는 0.18개였다(§2.1). 30번 아래면 이득이 작아 2단계를 접는다. 인증된 `GET /api/v1/operator`(§3)는 안에서 부르는 곳이 없어서 2단계 대상에 넣지 않는다.

**4.6 시험.**
1. 입력 하나에 operator 빌드가 정확히 한 번 일어나고, execution 이 그 revision(`snapshot_revision` 이 같다)의 결과를 낸다.
2. 빌드 중 들어온 입력은 빌드를 한 번 더 일으킨다. 입력 전에 시작한 읽기가 설치한 관측은 시작할 때의 revision 으로 깔리고 현재 revision 이 되지 않는다.
3. 실패와 일부 읽기는 두 화면에 같이 가고, snapshot 빌드는 한 번이다. execution 의 재시도가 같은 관측으로 다시 조립해도 빌드는 늘지 않는다.
4. 같은 fixture 에서 새 조립 함수가 낸 execution 결과가 지금 함수(자기 snapshot 을 짓는 쪽)의 결과와 같다. `with_current_keeper_observations` 를 거친 값이 같은지도 본다. 시각과 `trace_id` 처럼 호출마다 달라지는 값은 뺀다.
5. Owner 에 쓸 만한 관측이 없을 때 execution 루프는 조립하지 않고, 첫 `Installed` 뒤 한 번 조립한다.
6. 요청 읽기가 깐 관측을 더 낮은 `snapshot_revision` 의 조립이 덮지 못한다.
7. snapshot 마감이 지났을 때 조립은 Owner 의 `Installed` 뒤 한 번만 일어난다.
8. (2단계) actor 가 있는 execution 요청은 Owner 의 관측으로 조립되고 snapshot 빌드를 일으키지 않는다. Owner 에 쓸 만한 관측이 없으면 한 번만 짓는다.

새 설정 키는 없다.

**4.7 기대 효과(어림).** 시간당 상한 기준이다(§2.3).

| operator 간격 | 지금(루프 둘) | 1단계 뒤 | 1단계 뒤 줄어든 몫 |
|---|---|---|---|
| 30 s(운영) | 180 | 120 | 33% |
| 60 s(§1.1) | 120 | 60 | 50% |

- §1.1 만 하면 시간당 180번이 120번이 된다(33% 감소). 1단계만 해도 120번이 된다. 둘 다 하면 60번이다.
- 창 776번은 루프가 셋이던 날의 값이다(§2.3). 그 창에서 execution 몫은 최대 240번(31%)이고, 세 루프가 모두 상한의 92%로 돌았다면 약 220번이다. 1단계로 사라지는 것은 이 몫이다. mission 몫(최대 120번)은 그 루프가 없어져서 이미 빠졌다.
- 2단계: 요청 경로가 짓는 빌드가 있으면 그만큼 더 준다. 지금은 그 수를 모른다(§4.5).
- 1단계는 빌드 하나를 빠르게 하지 않는다. 혼자 시작한 빌드가 걸리는 시간(실측한 날 p50 2.7 s)은 그대로다.
- 겹침이 더하던 시간은 시간 합의 3~4% 쯤이라, 시간 합은 빌드 수가 주는 만큼 준다.
- 실행 화면의 10초 넘는 렌더(12-02 17건)에서 execution 이 snapshot 을 짓는 시간이 빠진다. snapshot 단계에는 `with_current_keeper_observations` 가 남는다. 그 시간은 렌더 줄의 snapshot 단계에서 맞는 빌드의 `total` 을 빼면 구할 수 있지만, 이 RFC 에서는 하지 않았다.

## 5. 고르지 않은 길

- **설정만으로 끝낸다(operator 간격 60 s).** 따로 정하는 설정이다(§1.1). 이것만으로는 끝나지 않는다. 60 s 로 둬도 execution 루프가 같은 snapshot 을 따로 짓는다. 시간당 120번 중 60번이 중복이다. 간격을 더 늘리면(120 s 등) 화면이 묵는다.
- **빌드를 다른 스레드로 옮긴다.** 이미 `Pool_work.Cpu` 로 넘겨 돈다(`server_dashboard_operator_snapshot_compute.ml:10-12`).
- **대시보드 계산 전체를 폭 1~2 줄로 세운다.** 실측한 날에는 빌드가 겹치는 일이 적었다. 시작할 때 다른 빌드가 도는 경우가 14%였고 평균 동시 빌드는 0.18개였다. 겹침이 병목이라는 증거가 약하다. `run_dashboard_compute` 를 부르는 곳이 `lib/server/` 의 네 파일 일곱 곳에 흩어져 있어서(`rg -w`, 정의와 래퍼 제외) 일부만 줄 세우면 몇 곳만 고친 꼴이 된다. 폭은 새 운영 값이 된다. §2.4 의 다른 갱신 루프 시간 초과는 이 판단 밖이다.
- **행 하나를 캐시하고 무효화 표를 둔다.** 행 사실 RFC 가 가는 방향이 다르다. 행이 남의 쓰기에 기대고 무효화 표가 새 파생 저장소가 된다.
- **요청이 도는 빌드에 합류한다.** 합류할 빌드가 없는 순간에는 요청이 직접 짓는다. 이미 깔린 관측을 받아 쓰는 쪽(§4.1)이 짓는 곳을 하나로 둔다.

## 6. 켜기 전과 켠 뒤의 판정 기준

**기준선(§1.1, §1.2).** 두 결정이 같은 기준선을 쓴다. 간격을 그대로 두고, 지금 코드로 도는 서버에서 아래 표의 값을 이틀 이상 잰다. 조용한 날은 빌드 시간 합이 작게 나온다. 그래서 판정에는 기준선 날들 가운데 가장 큰 값을 쓴다. §2 의 실측값은 기준선으로 쓰지 않는다. 그날은 루프가 셋이었고 빌드 하나가 읽는 것을 줄인 PR 들(§7)이 없었다.

| 값 | 잡는 법 |
|---|---|
| 가장 바쁜 시간의 빌드 시간 합 | 날마다 정시부터 한 시간씩 나눠 1초 넘은 빌드(`[snapshot_json] total` 줄)의 시간을 더하고, 가장 큰 한 시간을 잡는다. 실측한 날에는 창 평균으로 시간당 634 s 였다(2,538 s ÷ 4시간, §2.1) |
| 기준선 날들의 시간 초과 | 루프별로 `refresh_timeout` 줄이 있는지 본다. `operator_snapshot` 과 `execution` 은 snapshot 을 짓는 루프다. `total` 줄은 끝까지 돈 빌드만 남겨서(`operator_control_snapshot.ml:811-817`) 시간 제한에 걸린 빌드가 합에서 빠졌을 수 있다. `operator_digest` 는 간격 설정이 같이 바꾸는 루프다(§3). digest 빌드는 `total` 줄을 남기지 않아서(§2.5) 합에 없다. 하루 전체를 본다. 가장 바쁜 시간만 보면 시간 초과로 합이 작게 나온 시간을 놓친다. 루프가 새로 시작한 뒤 첫 읽기의 시간 초과(`phase=warm_cache`)도 센다 |

이 두 값이 두 결정의 경계를 정한다. 줄을 찾을 때 두 가지를 지킨다.

- label 은 값의 끝까지 맞춘다. `execution_trust` 는 다른 루프다(`server_dashboard_http_execution_surfaces.ml:1886-1887`).
- 같은 루프의 다른 실패 줄이 있는 날은 시간 초과가 없었다고 보지 않는다. 연속 실패는 종류를 가리지 않고 같이 세고(`proactive_refresh.ml:246-258`) WARN 은 그 일부에만 남아서(§2.4), 다른 실패 뒤에 온 시간 초과는 debug 로만 남을 수 있다. 기준선 첫날을 볼 때는 그 앞날의 실패 줄도 같이 본다. 첫날보다 먼저 시작한 연속 실패는 WARN 이 앞날에만 남을 수 있다.

실측한 12-02 의 값이면 두 결정 모두 운영자에게 간다. 합이 시간당 634 s 였다. digest 루프의 시간 초과 줄은 이틀 다 있었다(§2.4).

**간격(§1.1).**

- 기준선의 빌드 시간 합이 60 s 아래이고 기준선 날들에 `operator_snapshot`, `execution`, `operator_digest` 의 시간 초과 줄이 없으면 간격을 바꾸지 않는다.
- 그 밖에는 운영자가 정한다. 얻는 것은 operator 루프의 빌드다. 간격대로면 시간당 120번이 60번이 된다. operator digest 루프도 간격대로면 절반만 돈다(§3). digest 는 `total` 줄을 남기지 않아서(§2.5) 그 시간은 합에 없다. digest 한 번이 걸린 시간은 digest 응답의 `projection_diagnostics.build_ms` 에 있다(`server_dashboard_operator_digest_compute.ml:15-18`). 마지막 읽기 하나의 값이고 pool 에서 기다린 시간이 들어 있다(`server_dashboard_operator_digest_compute.ml:4-7`). `total` 줄과 재는 구간이 달라서 합에 더하지 않는다. 내는 것은 operator 화면과 digest 가 바뀐 것을 최대 30 s 늦게 싣는 것이다. 바뀐 입력을 아직 읽지 않은 구간도 그만큼 길어진다. 그 구간에 actor 없는 operator 기본 요청이 오면 첫 요청이 그 자리에서 빌드를 하나 더 짓는다. dashboard 와 TUI 는 이 요청을 부르지 않는다(§3). 같이 바뀌는 것이 하나 더 있다. operator 루프와 digest 루프의 시간 제한이 간격의 0.8배라서(§3) 24 s 에서 48 s 가 된다. 시간 초과로 버리는 읽기는 줄고, 막힌 읽기는 그만큼 늦게 드러난다.
- 간격을 바꾼 뒤 값싼 도구 호출이 빨라졌는지는 판정으로 두지 않는다. 앞뒤 며칠을 견줘서는 가를 수 없다. 실측한 이틀의 p50 이 이미 약 2배 다르고(784 ms 대 404 ms), 간격이 줄이는 빌드는 상한의 33%이고, digest 읽기도 같이 바뀐다.

**1단계를 접는 기준(§1.2).**

- 기준선의 빌드 시간 합이 60 s 아래이고 기준선 날들에 `operator_snapshot` 과 `execution` 의 시간 초과 줄이 없으면 접는다.
- 1단계가 없애는 것은 execution 루프의 빌드다. 간격대로면 시간당 60번이다. 마감과 재시도로 깬 읽기가 여기에 더해질 수 있다(§2.5). 그 가운데 1초를 넘은 빌드는 이 합에 들어 있다. 1초 안에 끝난 빌드는 60번을 다 더해도 60 s 아래다. 그래서 1단계가 아끼는 시간은 많아야 이 합에 60 s 를 더한 값쯤이다. 합이 60 s 아래면 많아야 120 s 쯤이고, 한 시간의 3.3% 다.
- 그 줄이 있으면 합에서 빠진 빌드가 있을 수 있다. 그때는 합이 60 s 아래여도 운영자가 정한다.
- 합이 60 s 를 넘으면 그 값을 놓고 운영자가 정한다. 기준선은 두 루프의 간격이 30 s 와 60 s 일 때 재므로, 간격대로면 빌드 셋 중 하나가 execution 루프의 것이다(60/180). 빌드들이 서로 비슷하면 1단계가 아끼는 시간은 합의 3분의 1 에 로그에 없는 빌드 몫(많아야 60 s 쯤)을 더한 값쯤이다. 이 값은 가운데 어림이고 상한이 아니다. 마감·재시도 읽기가 많거나 execution 빌드가 다른 빌드와 겹쳐 길어지면 더 크다. `total` 줄은 누가 불렀든 남아서(`operator_control_snapshot.ml:811-829`) 합에는 요청 경로와 MCP 도구가 지은 빌드도 들어 있다. 그만큼은 더 작다. 상한은 위의 「합에 60 s 를 더한 값쯤」이다.

**1단계를 켜기 전.** §4.6 의 시험이 CI 에서 통과한다.

**1단계를 켠 뒤.** 배포 24시간 이상 지난 날의 §2 표를 같은 방법(PR 본문의 스크립트)으로 다시 만든다. 이틀 이상 본다. 창은 날마다 1초 넘은 빌드가 가장 많은 연속 4시간으로 잡는다.

| 보는 값 | 실측한 날 | 판정 |
|---|---|---|
| 가장 바쁜 시간의 1초 넘은 빌드 수 | 12-01 188, 12-02 203(루프 셋) | 운영 간격의 상한 이하(30 s 는 120, 60 s 는 60). 넘으면 Owner 밖 빌드가 있다 |
| 다른 빌드의 시작과 2초 안에 시작한 빌드(창 안) | 146 / 776(19%, 루프 셋) | 0 에 가깝다. 남으면 루프 말고 요청이 지은 것이다 |
| Owner 밖 빌드(`total` 줄 수에서 Owner 로그 줄 수를 뺀 값, 가장 바쁜 시간) | 모름 | 시간당 30 이하면 2단계를 접는다 |

둘째 줄은 하루 부하에 기대지 않는다. 두 루프가 같은 입력에 같이 깨는 일이 없어지면 값이 줄고, 안 줄면 구조가 안 바뀐 것이다. 실행 화면 10초 넘은 렌더는 판정에 넣지 않는다. 조립 함수가 빌드를 빼면 렌더 시간이 기계적으로 줄어서 판정이 되지 못한다.

이 표는 빌드 수만 본다. 값싼 도구 호출이 빨라졌는지는 판정으로 두지 않는다. 간격과 같은 이유다. 실측한 이틀의 p50 이 이미 약 2배 다르고, 1단계가 줄이는 빌드도 간격대로면 시간당 60번이다. 빌드 하나의 비용은 §7 이 다룬다.

**2단계를 켜기 전.** 조립 함수가 `pending_confirm_envelope` 를 읽지 않는다는 `rg -w` 결과를 PR 에 붙인다. 요청의 actor 는 `dashboard` 가 아닌 값이기 때문이다. 지금 1건은 만드는 곳이다.

## 7. 이 RFC 가 다루지 않는 가장 큰 몫: 빌드 하나의 비용

실측한 날에 혼자 시작한 빌드가 p50 2.7 s 였고, 행 일의 94%가 `trust` 단계였다(§2.2). 이 RFC 의 제안은 빌드 수를 줄일 뿐 빌드 하나를 싸게 하지 못한다.

- 실측 뒤에 빌드 하나가 읽는 것을 줄인 PR 이 병합됐다. 승인 대기를 빌드당 한 번 읽고(#56819), 같은 metrics 창을 다시 읽을 때 최근 도구 이름(#56910)과 최근 활동(#56970)을 다시 쓰고, persistent agent 훑기가 profile 읽기를 같이 쓰고(#56948), Keeper meta 경로를 한 번만 푼다(#57063). 아래의 실측값은 모두 그 전의 것이다. 이 PR 들이 들어간 뒤의 값은 이 RFC 에 없다.
- `trust` 가 행마다 모으는 것은 결정 기록, 최근 도구 호출, receipt, 승인 audit, 승인 대기, runtime blocker, attention 이다(`keeper_runtime_trust_snapshot.ml:714-750`). 이 중 앞의 셋은 행 사실 RFC 가 메모리 값으로 옮겼다. 승인 audit 와 승인 대기는 행마다 묻는다. 두 루프의 빌드에서는 둘 다 빌드당 한 번 읽는다(아래).
- 승인 audit 는 `Current` 로 읽는 빌드에서 빌드당 한 번 읽는다(`fleet_readers` 의 `Current` 갈래에 있는 `Eio.Lazy`, `keeper_runtime_trust_snapshot.ml:859-865`). 두 루프의 빌드가 `Current` 다(`Dashboard_projection_cache.operator_snapshot_observation`). `Reuse` 갈래는 행마다 `read_approval_audit` 를 부른다(`:864`). 그 시간은 `trust` 에 들어 있다. `sub-op` 줄의 `audit` 합 666 s 는 승인 audit 가 아니라 tool audit 쪽 읽기의 시간이다(§2.2).
- 승인 대기 저장소는 12-03 에 비어 있다(`~/me/.masc/gate/` 에 `pending.json` 이 없다). 12-02 창에서도 비어 있었는지는 모른다.
- `trust` 안의 단계별 시간은 로그에 없다. 어느 읽기가 607 ms 의 대부분인지, 607 ms 가 일한 시간인지 기다린 시간인지 모른다. `trust` 합이 빌드 시간 합의 4.6배라서 행들이 겹쳐 돈다는 것만 확실하다. 행 하나를 혼자 읽을 때 걸리는 시간은 못 쟀다(MCP 완료 줄에 소요 시간이 없다).
- 승인 대기는 빌드당 한 번 읽는다(`fleet_pending_reader`, `keeper_runtime_trust_snapshot.ml:219-245`, #56819). 실측한 날에는 행마다 읽었다. 읽는 것은 프로세스 안의 맵이고 `pending_store_mutex` 아래에서 읽는다. 파일을 읽지 않는다(`keeper_approval_queue_query.ml` 의 `pending_entries_snapshot_for_workspace`). runtime blocker 는 registry 항목을 읽는다(`keeper_status_bridge.ml` 의 `runtime_blocker_observation_opt`).
- 결정 기록 읽기(`latest_decision_json`)는 `Keeper_row_facts.newest_decision` 이 메모리 값(`Held`)이나 파일 끝부분 읽기(`Read_and_kept`·`Read_not_kept`)로 답한다(`keeper_runtime_trust_snapshot.ml:391-400`). 사실을 보관하지 않는 프로세스나 저장소는 호출마다 파일을 읽는다(`dated_jsonl.ml` 의 `read_fact`). 서버는 writer lease 를 쥐면 보관을 선언하고 못 쥐면 「store facts are read from the files each time」 경고를 남기는데(`bin/main_eio.ml:479-484`), 11·12월 시스템 로그 8개에 그 경고가 없다. 저장소별로 어느 쪽으로 답했는지는 OTel 카운터 `masc_dated_jsonl_fact_reads_total` 의 `store`·`fact`·`outcome`(`held`, `read_and_kept`, `read_not_kept`, `read_failed`) 라벨이 센다. 12-02 의 값은 못 봤다. `read_not_kept` 나 `read_failed` 가 많으면 `trust` 607 ms 의 후보다.
- 다음 단계는 위 카운터를 먼저 본다(코드 없음). 그다음 `trust` 의 하위 읽기 시간을 `sub-op` 줄에 더해 어느 읽기가 큰지 재는 것이다. 둘 다 이 RFC 의 구현과 따로 한다.
- 1단계를 정하는 기준선(§6)은 위 PR 들이 들어간 코드로 잰다. 빌드 하나가 싸진 만큼은 접는 기준에 이미 들어 있다. 그 뒤에 `trust` 가 더 싸지면 기준선을 다시 잰다. 1단계는 비용을 그대로 치른다. 두 화면이 같이 실패하고(§4.3), execution 최악 신선도가 약 63 s 에서 약 93 s 로 늘며(§4.4), Owner 읽기 함수와 `attempt` 변경이 든다(§4.1). 빌드 하나가 싸지면 1단계가 아끼는 시간이 줄어 이 비용을 치를 값이 안 될 수 있다. `trust` 가 안 풀려도 1단계는 중복 빌드를 줄이는 값만 남는다.
- 행을 하나씩 읽는 다른 경로(gate/keepers 요청)는 이 RFC 가 바꾸지 않는다. 행 사실 RFC 가 다루는 몫이다.
