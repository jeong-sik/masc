---
rfc: "health-wire-words-are-one-closed-set"
title: "건강 낱말은 서버가 닫힌 집합으로 정하고 TUI·Dashboard 는 그 낱말만 받는다"
status: Draft
created: 2026-12-03
updated: 2026-12-03
author: claude
supersedes: []
superseded_by: null
related: []
implementation_prs: [56833, 56872]
---

# RFC health-wire-words-are-one-closed-set: 건강 낱말은 서버가 닫힌 집합으로 정하고 TUI·Dashboard 는 그 낱말만 받는다

- 상태: **Draft**. 운영자가 2026-12-03 에 「degraded 표시가 SSOT 가 아니다」를 짚었고 고치기로 했다. 첫 조각은 #56833(서버 시작 단계 타입을 하나로, Draft)이다. 이 RFC 는 그 나머지다.
- 코드 좌표는 `origin/main` `524dc3ded76` 에서 읽었다. 운영 서버의 값은 읽지도 쓰지도 않았다.
- 이 RFC 는 코드를 바꾸지 않는다. 구현은 승인 뒤 §5 의 PR 로 올린다.

## 0. 요약

- `degraded` 같은 건강 낱말을 서버, TUI, Dashboard 가 따로 정의하고 따로 읽는다. 같은 낱말이 읽는 쪽마다 다른 뜻이 된다.
- 확인한 어긋남은 세 가지다(§1).
  1. 서버가 키퍼 건강으로 내보내는 낱말은 4개인데 TUI 가 받는 낱말은 25개다.
  2. `"warning"` 이 서버 `Health_status` 에서는 `Warning`, TUI 에서는 `Keeper_degraded` 다.
  3. 서버가 자기가 만든 건강 문자열을 `Health_status.of_string` 으로 되읽는다.
- 이 RFC 는 세 가지를 정한다.
  1. 서버가 내보내는 건강 낱말을 센 표를 만든다. 표 없이는 어느 낱말이 죽었는지 모른다(D1).
  2. 서버가 안 내보내는 낱말을 TUI·Dashboard 가 받으면 지운다. 서버가 새 낱말을 내보내면 읽는 쪽 시험이 깨진다(D2).
  3. 서버 안의 문자열 되읽기는 비용을 따져서 한다(D3).
- 끝 조건은 §2 에 있다.

## 1. 지금

### 1.1 서버가 내보내는 낱말 집합

| 집합 | 정의 | 낱말 |
|---|---|---|
| 키퍼 건강 | `Keeper_status_runtime.keeper_health` (`keeper_status_runtime.ml:108`) | `healthy` `idle` `failing` `offline` — 4개 |
| 구성 요소 상태 | `Health_status.t` (`lib/types/health_status.ml`) | 변형 12개. `of_string_opt` 가 별칭을 받는다 |
| 서버 시작 단계 | `Server_state_product.phase` | `blocking` `lazy` `ready` `degraded` — #56833(Draft)이 하나로 합친다 |

키퍼 건강에는 엄격한 역변환 `keeper_health_of_string_opt` 가 있다. 정의한 4개 밖의 낱말은 `None` 이다.

TUI 와 Dashboard 가 키퍼 `health` 를 읽는 요청은 둘 다 `/api/v1/gate/keepers` 다(`wire_fleet.ml:8`, `keepers-api.ts:550`). 서버는 그 행을 `Keeper_tool_surface.observer_list` 로 만들고, `health` 는 `keeper_health_to_string (keeper_diagnostic_health …)` 라서(`keeper_tool_surface_ops.ml:413`) 4개 중 하나다. 진단에 `health_state` 가 없거나 모르는 낱말이면 경고 로그를 남기고 `offline` 이 된다(`keeper_status_runtime.ml:125`·`:366`).

### 1.2 읽는 쪽

- TUI `Wire_fleet.keeper_health_of_string` (`wire_fleet.ml:657`)는 25개 낱말을 9개 변형으로 접는다. 서버의 4개와 겹치는 것은 `healthy` `idle` `failing` `offline` 이다. `working` `in_turn` `busy` `degraded` `warning` `recovering` `paused` `booting` `starting` 같은 21개는 서버의 `keeper_health` 에 없다. 변형 9개 중 `Keeper_working` `Keeper_degraded` `Keeper_recovering` `Keeper_paused` `Keeper_booting` 5개는 `keeper_health_of_string` 말고는 `lib/masc_tui` 에서 값으로 만드는 곳이 없다. 이 경로에서는 서버 낱말로 만들 수 없는 변형이다(D1 표, #56872).
- Dashboard 는 낱말을 문자열 비교로 읽는다.
  - `keeper-group-bar.ts` 의 `isKeeperFaulted`: `unhealthy` `fault` `error` `degraded`.
  - `keeper-diagnostics.ts`: `failing` `failed` `degraded` `error` `crashed`.
  - `pulse-model.ts:589`: `degraded` 면 `warn`, 그 밖의 장애는 전부 `critical`.
  - `store-normalizers.ts:596`: `ok` `degraded` `blocked`.
  - `shell-state.ts:367`: `critical` `degraded` `error`.
- 서버 안에서도 문자열로 되읽는다. `Health_status.of_string`·`of_string_opt` 호출이 5곳이다(`server_health_rollup.ml:103`·`:169`, `server_routes_http_runtime.ml:1092`·`:1095`, `dashboard_utils.ml:56`).

### 1.3 같은 낱말이 갈리는 곳

- `"warning"`: 서버 `Health_status` 는 `Warning`(별도 단계)으로 읽는다. TUI 는 `Keeper_degraded` 로 읽는다. Dashboard 의 장애 판정 두 곳은 `warning` 을 읽지 않는다.
- `degraded`: 코드는 같은 키퍼를 Pulse 에서 `warn`, 키퍼 그룹 바에서는 `unhealthy`·`error` 와 같은 장애로 센다. 그런데 `degraded` 는 서버가 이 경로로 보내지 않고 Dashboard 가 채우는 낱말(`failing` `unknown`)도 아니다. 그룹 바가 비교하는 4개와 Pulse 가 비교하는 1개는 모두 서버 낱말에도 Dashboard 채움에도 없다. 그룹 바의 목록에는 서버가 보내는 `failing` 도 없다.

### 1.4 낱말 하나가 빠졌을 때의 기록

`health_status.ml` 의 주석이 같은 원인의 사고를 6건 적었다. `failing` `empty` `reachable` `idle` `initializing` `unreachable` 이 목록에 없어서 `Unknown` 으로 떨어졌다. `Unknown` 의 단계가 `Degraded` 와 같아서 조용한 채널과 멀쩡한 fleet 이 문제로 읽혔다. 이 중 5건에 #27560 이 달려 있다. 낱말을 하나씩 더해서 고쳤다. 고친 방식이 곧 문자열 분류기를 키우는 방식이다.

### 1.5 모르는 것

- Pulse 의 `k` 가 `KeeperRosterItem` 과 같은 출처인지는 따라가지 않았다. 표의 「서버·Dashboard 채움에 없는 것」은 낱말 목록의 비교이고, 그 값이 화면에 닿는지는 아니다.
- 이 표는 키퍼 `health` 한 필드만 센다. `Health_status`(구성 요소 상태), 저장소·런타임 probe 의 `degraded` 는 세지 않았다.
- 운영자가 화면에서 본 `degraded` 가 어느 화면의 어느 값인지.

## 2. 끝 조건

시험 하나가 세 집합을 센다. (a) 서버가 내보내는 건강 낱말, (b) TUI 가 받는 낱말, (c) Dashboard 가 비교하는 낱말. 다음이 모두 참이면 끝이다.

- 서버가 안 내보내는데 읽는 쪽이 받는 낱말이 0개다.
- 서버가 내보내는데 TUI 가 모르는 낱말이 0개다. TUI 의 `decode_enum` 은 모르는 낱말을 `Error` 로 돌려주고(`wire_common.ml:84`), `decode_list` 는 첫 오류에서 멈춘다(`json_decode_fields.ml:215`). 키퍼 한 행의 낱말 하나가 `decode_keepers_roster` 전체를 `Error` 로 만든다. 화면이 그 `Error` 를 어떻게 보여 주는지는 읽지 않았다.

## 3. 설계

### D1. 센다

서버가 내보내는 낱말은 닫힌 타입의 `to_string` 전체다. 읽는 쪽이 받는 낱말은 TUI 의 `match` 갈래와 Dashboard 의 비교 리터럴에서 뽑는다. 뽑는 일은 스크립트가 한다(`scripts/health-words-table.py`, #56872). 읽는 자리가 옮겨지면 빈 칸 대신 오류로 끝난다. 시험은 아직 걸지 않는다. 처음 표(`origin/main` `977570c04b2`)는 서버 4개, TUI 25개(서버가 안 내보내는 것 21개), TUI 변형 9개 중 서버 낱말로 만들 수 있는 것 4개, 서버가 내보내는데 TUI 가 모르는 낱말 0개다.

### D2. 죽은 낱말을 지운다

D1 의 표가 「서버가 안 내보냄」으로 가린 낱말은 TUI 의 `keeper_health_of_string` 과 Dashboard 의 비교에서 지운다. 그 낱말에서만 오던 TUI 변형이 있으면 변형도 지운다. 호환용 별칭은 남기지 않는다. 지운 뒤 §2 의 시험을 건다.

### D3. 서버 안의 되읽기

`Server_health_rollup` 은 구성 요소가 문자열로 낸 상태를 `Health_status.of_string_opt` 로 분류한다. 구성 요소가 `Health_status.t` 값을 넘기면 §1.4 의 사고가 구조적으로 끝난다. 다만 5곳 모두 JSON 을 거쳐 들어오는 값이라 고치려면 JSON 경계를 다시 그려야 한다. 그래서 D1·D2 를 먼저 하고, 그 뒤에도 같은 사고(낱말 누락)가 한 번이라도 더 나오면 한다. 나오지 않으면 하지 않는다.

## 4. 하지 않는 것

- 키퍼 건강과 `Health_status` 를 한 집합으로 합치지 않는다(§6 의 1).
- `flat_phase` 와이어 키를 바꾸지 않는다. 서버 밖에 읽는 곳이 없다는 것은 확인했지만, 이름을 바꿔서 얻는 것이 없다.
- 새 낱말, 새 변형, 새 심각도 단계를 더하지 않는다.
- 코드 생성기를 들이지 않는다. 세 집합이 모두 크기가 한 자릿수에서 열 몇 개이고, 시험 하나로 맞는지 볼 수 있다.

## 5. 단계

1. (Draft) #56833: 서버 시작 단계 타입을 하나로 합친다.
2. (Draft) #56872: D1 의 표와 스크립트. 확인: 표에서 한쪽에만 있는 낱말이 몇 개인지 센다.
3. D2: 표가 가린 죽은 낱말을 TUI·Dashboard 에서 지우고 §2 의 시험을 건다. 확인: 시험이 통과하고, 낱말을 하나 더하면 깨진다.
4. D3: 2·3 뒤에 같은 사고가 나오면 한다.

## 6. 운영자가 정할 것

1. 키퍼 건강(4개)과 `Health_status`(12개)를 한 집합으로 합칠까. 권고는 **합치지 않는다**. 합치면 키퍼 행의 낱말이 늘어서 TUI 변형 9개와 또 어긋난다.
2. TUI 변형 `Keeper_working` `Keeper_degraded` `Keeper_recovering` `Keeper_paused` `Keeper_booting` 은 이 경로에서 서버 낱말로 만들 수 없다고 D1 표가 가렸다(#56872). 변형째 지울까. 권고는 **지운다**. 만들 수 없는 변형은 화면에 영영 안 나오는 개념이다. 이 변형을 읽는 `fleet_store.ml`·`model.ml` 의 갈래도 같이 지워야 한다.
3. 시험이 읽는 Dashboard 의 비교 낱말은 지금처럼 코드 리터럴로 두고 스크립트가 뽑을까, 아니면 한 곳의 목록을 Dashboard 가 import 할까. 권고는 **리터럴 그대로**. 목록 파일을 먼저 만들면 §4 의 생성기 없음과 어긋난다.
