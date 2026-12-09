---
rfc: "quotas-says-who-works-what-is-usable-and-when-limits-free"
title: "Quotas 는 누가 일하는지, 무엇을 쓸 수 있는지, 한도가 언제 풀리는지를 탭 셋으로 나눠 보인다"
status: Draft
created: 2026-12-09
updated: 2026-12-09
author: claude
related: ["runtime-and-infra-screens-lead-with-counts-and-spend", "operator-quota-under-accounts", "provider-path-rest"]
---

# RFC quotas-says-who-works-what-is-usable-and-when-limits-free: Quotas 는 누가 일하는지, 무엇을 쓸 수 있는지, 한도가 언제 풀리는지를 탭 셋으로 나눠 보인다

- 상태: **초안.** 구현은 이 RFC 위에 쌓는 층에서 한다(§7). 운영자는 12-09 에 질문 세 번으로 뼈대를 정했다(§6).
- 출발점은 운영자가 12-09 에 Observability → Quotas 화면을 보고 한 말이다.
  - 화면의 「가동」과 실제로 스트리밍하거나 도구를 돌리는 것이 너무 다르다.
  - Keeper 가 일하는 것과 Provider Runtime 이 일하는 것을 나눠서 보고 싶다.
  - 계산식이 판단 기준에 맞는지 다시 확인하고 고치고 싶다.
  - Rate Limit 이 부정확하고, 지금 쓸 수 있는 것이 무엇인지 알기 어렵다.
  - RunPod 런타임은 보이지 않고, 잔액도 알 수 없다.
  - 다 늘어놓으면 혼돈이다. 간결하게 보고 싶다.
- 이 RFC 는 runtime-and-infra-screens-lead-with-counts-and-spend 의 D4(Quotas 화면)를 대체한다. 그 RFC 의 D1~D3 는 구현을 마쳤다.
- 코드 좌표는 `origin/main` `32a6a32aeba` 에서 읽었다.
- 실측은 운영 설치본 하나의 HTTP 응답, `.masc` 7일치 기록(12-02~12-08), 브라우저 화면으로 했다. 이 저장소는 공개라서 운영 수치와 계정 이름은 싣지 않는다. 방법과 결론만 적는다.

## 읽기 전에 — 말의 뜻

| 말 | 뜻 |
|---|---|
| 턴 열림 | Keeper 의 턴이 시작했고 아직 끝나지 않았다. `GET /api/v1/keepers/turns` 의 `turn` 이 null 이 아니다 |
| 받는 중 | 턴 미리보기의 활동이 `Receiving_response` 다. 제공사가 토큰(생각이나 답)을 보내고 있다 |
| 도구 | 턴 미리보기의 활동이 `Tool_observed` 다. 도구 호출이 열려 있다 |
| 응답 대기 | 턴 미리보기의 활동이 `Awaiting_response` 다. 요청을 보냈고 첫 토큰이 아직 없다 |
| 계정 | 한도를 같이 쓰는 묶음. `GET /api/v1/runtime/accounts` 의 `provider_usage_windows[]` 한 줄이고 `runtime_ids` 를 가진다 |
| 쓸 수 있음 4상태 | 계정과 런타임의 지금 상태. 쉬는 중·막힘·확인됨·미확인(D4) |
| 한도 갈래 | 한도가 막는 방식. 동시성·분당, 사용 창, 결제(D5) |
| 관측 시각 | 그 값을 서버가 마지막으로 받은 시각 |

## 0. 요약

- 사람이 이 화면에서 묻는 것은 셋이다.
  - 지금 누가 일하고 있나. Keeper 쪽과 런타임 쪽 둘 다.
  - 지금 무엇을 쓸 수 있나. 못 쓰면 왜 못 쓰고, 언제 풀리나.
  - 얼마나 쓰고 있나.
- 지금 화면은 이 셋에 틀리게 답한다(§1).
  - 「Keeper N/M 가동」은 배정 lane 에 쓸 수 있는 런타임이 하나라도 있는 Keeper 수다. 턴이 도는 수가 아니다.
  - 「지금 도는 요청」은 공식 클라이언트(Claude Code·Codex·ACP)를 빼고 센다.
  - 「쓸 수 있음」은 「서버가 쉬라고 표시한 적 없음」이다. 실제로 호출이 되는지와 상관없다.
  - 「7일 최소 동시 가동 Keeper」는 동시 실행 수가 아니다. 사용량 이력 차트는 서로 다른 창의 % 를 평균 낸다.
- 이 RFC 는 열한 가지를 정한다.
  1. **D1** Quotas 를 지금·한도·사용량 탭 셋으로 나눈다. 자격 증명 조치는 Account(개인)와 Settings(호스트)로 옮긴다.
  2. **D2** Keeper 줄은 턴 열린 Keeper 수를 세고 받는 중·도구·응답 대기로 쪼갠다.
  3. **D3** 런타임이 일하는 것은 계정 단위로 센다. 전송 방식(HTTP·CLI·ACP)으로 나누지 않는다.
  4. **D4** 쓸 수 있음은 쉬는 중·막힘·확인됨·미확인 4상태다. 마지막 실제 호출 결과와 서버의 쉼을 합친다.
  5. **D5** 한도는 동시성·분당, 사용 창, 결제 세 갈래로 나누고, 정확도를 떨어뜨리는 네 원인을 고친다.
  6. **D6** 한도 탭 계정 줄은 가장 빠듯한 한 가지를 보이고, 펼치면 전부 보인다.
  7. **D7** 사용량 탭은 실측만 보인다. 추정 카드와 평균 이력 차트를 지우고 계정·창별 사용률 선으로 바꾼다.
  8. **D8** 지금 탭은 확인됨·일하는 중·막힘만 펼쳐 둔다.
  9. **D9** RunPod Serverless 는 그대로 두고, 잔액·시간당 지출·worker 수·lane 미배정을 보인다.
  10. **D10** Pulse 의 런타임 카드는 지금 탭과 같은 정의의 요약 한 줄과 링크로 바꾼다.
  11. **D11** 시각은 모두 브라우저 시간대와 상대 시간으로 적고, 탭 머리에 읽은 시각을 둔다.

## 1. 지금 무엇이 틀리나

### 1.1 「가동」은 턴이 아니다

- 「Keeper N/M 가동」의 N 은 배정 lane 에 standing 이 `usable` 인 런타임이 하나라도 있는 assignment 수다. M 은 assignment 전체다(`dashboard/src/workspaces/runtime/quotas-overview.ts:288`, `quotas-overview-model.ts:188-212`).
- 멈춘 Keeper 와 일시정지한 Keeper 도 M 에 든다. assignment 키와 Keeper 등록부를 합친 이름 전부다(`lib/server/server_dashboard_runtime_resolved_json.ml:364-366`).
- 운영 설치본에서 같은 순간을 세어 보았다. 화면은 모두 가동이라고 했다. 실제로 턴이 열린 Keeper 는 그 3할쯤이었고, 그중 토큰을 받거나 도구를 돌리는 Keeper 는 절반을 조금 넘었다. 나머지는 첫 토큰을 기다렸다.
- 턴의 활동은 서버에 이미 있다. 턴 미리보기는 `Preparing | Awaiting_response | Receiving_response | Tool_observed | Failed` 를 갖는다(`lib/keeper/keeper_turn_preview.mli:6`). turns 응답과 SSE `keeper_turn_preview_changed` 로 나간다. Quotas 는 이것을 읽지 않는다.
- Pulse 의 「Active Keepers · 실행 중」은 또 다른 기준이다. keepalive 가 돌거나 health 가 idle 인 Keeper 도 센다(`dashboard/src/workspaces/pulse/pulse-model.ts:136-153`).

### 1.2 「지금 도는 요청」은 일부만 센다

- `max-concurrent` 를 선언한 Agent Core HTTP 런타임의 admission 슬롯만 센다. Claude Code·Codex·ACP 는 0으로도 나오지 않고 빠진다(`lib/server/server_dashboard_admission_pools.ml:19-36`).
- 슬롯 수가 바뀌어도 push 가 없다. standing 계산에서 일부러 뺐다(`server_dashboard_runtime_resolved_json.ml:628-630`). 숫자는 다른 이벤트가 올 때까지 남는다.
- 그래서 공식 클라이언트 턴이 스트리밍 중이어도 「도는 요청 없음」이 나올 수 있다.

### 1.3 「쓸 수 있음」에 근거가 없다

- 화면의 standing 은 `credential_state`, `credential_refused_at`, `quota_rest.until > now`, `rate_limited` 만 본다(`dashboard/src/workspaces/runtime/quotas-overview-model.ts:54-73`). 이 넷이 모두 비면 「쓸 수 있음」이다.
- `credential_state` 가 없으면 쓸 수 있다고 본다(`:63`). 모르는 값이 「가용」이 된다.
- 한 번도 부르지 않은 런타임도 「쓸 수 있음」이다. 운영 설치본에서 24시간 호출이 없던 계정도 그렇게 나왔다.
- 같은 거절이 수천 번 되풀이됐다(7일 기록).
  - 사용자가 정한 spend limit 에 닿은 Claude API 런타임이 며칠 동안 계속 불렸다. 응답은 언제 풀리는지 말했다.
  - 402 를 받은 다른 런타임도 엿새 동안 계속 불렸다. 날짜를 말하지 않은 hard quota 는 관측 시각에 cap(기본 900s)을 더한 때까지만 쉬기 때문이다(`config/runtime.toml:54`, `lib/keeper/keeper_runtime_failure_route.ml:548-566`).
  - 실패의 절반가량이 시작 5초 안에 끝났다. admission 은 거절한 적이 없다.
- spend limit 400 이 되풀이된 원인은 이렇다.
  - Anthropic 은 등급 상한(tier cap)에 닿으면 429 와 `error_code: enforced_spend_limit_reached` 를 준다.
  - 사용자가 정한 spend limit 에 닿으면 400 `invalid_request_error` 를 주고 `error_code` 가 없다. 메시지만 「You have reached your specified API usage limits」로 시작한다(§2 출처 1).
  - #56581 은 `error_code` 만 읽는다. 그래서 400 쪽은 일반 요청 오류로 남았다.

### 1.4 한도 값이 부정확하다

- Anthropic 응답 헤더 `anthropic-ratelimit-*` 는 분당 요청·입력 토큰·출력 토큰의 남은 양과 회복 시각을 준다(§2 출처 1).
  - Agent Core 는 이 헤더를 파싱한다(`packages/agent_core/lib/llm_provider/http_client.ml:763-794`).
  - 그 값을 쓰는 곳은 동기 응답과 exact-output 측정 경로뿐이다(`exact_output_measurement_transport.ml:435`). masc `lib/` 에는 읽는 곳이 없다.
  - 그래서 Claude API 계정은 화면에서 「한도를 알려 주지 않은 계정」에 접힌다.
- Claude Code 사용률은 그 계정으로 턴이 돌 때 오는 `rate_limit_event` 로만 바뀐다(`lib/runtime/runtime_provider_usage_read.mli:131-133`). Codex 도 턴 밖에서는 서버 시작·카탈로그 변경·거절 뒤에만 읽는다.
- 메모리 창 표에는 TTL 이 없다. 리셋이 지난 창도 새 보고가 올 때까지 옛 사용률을 보인다(`lib/runtime/runtime_provider_usage_window.mli:24-26`).
- Retry-After 가 없는 429 를 두 쪽이 다르게 본다.
  - 디스패처는 60s floor 뒤에 다시 부른다(`lib/config/env_config_keeper.mli:337-342`).
  - 화면은 그 런타임이 성공할 때까지 「속도 제한」으로 가용에서 뺀다(`dashboard/src/workspaces/runtime/runtime-liveness.ts:26-35`).
- 429 의 종류가 섞인다.
  - 화면은 계정 런타임이 모두 429 이면 「한도 소진 · 휴식 중」이라 적는다(`quota-scope-view.ts:558`).
  - ramp limit 429 는 `error_code: ramp_limit_exceeded` 로 따로 온다(§2 출처 1).
  - Z.AI 의 동시성 429 도 창 소진과 다르다.

### 1.5 계산식이 라벨과 맞지 않다

- 「7일 최소 동시 가동 Keeper」는 `floor(safeDailyTurns × activeKeepers24h ÷ currentDailyTurns)` 다(`quotas-capacity-model.ts:932-935`).
  - 동시 실행 수가 아니라 「지금 Keeper 1기의 하루 턴 수로 7일 예산을 몇 기가 나눠 쓰나」다.
  - 분모(전체 턴)와 Keeper 수(keeper-costs)가 서로 다른 집단에서 나온다.
  - 모든 풀을 어느 Keeper 나 쓸 수 있다고 보고 더한다. lane 구성을 보지 않는다.
  - 지금 소진된 풀을 7일 내내 0턴으로 센다.
  - 실데이터로 검증한 적이 없다(#57696 본문).
- 사용량 이력 차트의 「평균 사용률」은 모든 계정·모든 창(5시간, 7일, 크레딧 %, 막지 않는 창)을 한 시간 버킷에서 평균 낸다(`quotas-tab.ts:134-189`).
  - 서버는 UTC 하루마다 창별 마지막 보고 한 점만 준다(`lib/server/server_provider_usage_history.mli:54`).
  - 1일 창에서는 점이 한 버킷에 모여 x 축이 몇 해에 걸쳐 그려진다.
- 「창 경과 X · 현재 페이스 기준 약 Y 지속 예상」의 Y 는 창 시작부터 소진까지의 길이다. 남은 시간이 아니고, 창 길이와 견주지도 않는다(`quota-scope-view.ts:423-430`).
- 「가용」의 정의가 넷이다. 런타임 standing, 계정 `computeScopeUsability`, 풀 pill, 카드 부제가 서로 다르게 센다.
- 모르는 값을 아는 값처럼 그린다. % 를 모르는 가용 계정은 셀을 가득 채우고(`quotas-overview.ts:746-750`), 시간당 차트는 모르는 토큰을 0으로 그린다(`quotas-tokens-model.ts:25,102`).
- UTC 시각과 로컬 시각이 한 화면에 섞인다. `formatUnixTime` 은 UTC 를 표시 없이 적는다(`dashboard/src/workspaces/runtime/types.ts:1130-1141`).

### 1.6 RunPod 가 보이지 않는다

- 운영 `runtime.toml` 에는 RunPod Serverless provider 한 줄과 모델 binding 이 있다. 어느 lane 에도 붙어 있지 않다.
  - 그래서 7일 동안 호출이 0건이다. 서버 로그에는 binding 이 없다는 경고만 되풀이된다.
  - 화면에서는 「한도를 알려 주지 않은 계정」 안에 접혀 있다.
- 잔액을 읽는 길이 없다.
  - `usage-read` 모양은 다섯 가지뿐이고 RunPod 가 없다(`lib/runtime/runtime_schema.ml:131-137`).
  - `usage-read` url 은 provider endpoint 와 호스트가 같아야 한다(`runtime_toml_providers.ml:365-399`). RunPod 잔액 호스트는 endpoint 호스트와 다르다.
- 12-03 에 운영자가 정한 것: masc 에 켜기·끄기 코드를 넣지 않고 Serverless 를 OpenAI 호환 provider 한 줄로 쓴다. 이 결정은 유지한다(D9).

### 1.7 조치와 관측이 섞여 있다

- 키 등록·Re-auth 진입점이 네 곳이다. 헤더 버튼, 계정 드로어, 일시 중지 그룹, 인벤토리.
- Account 화면은 제공사 계정을 Quotas 에서 다루라고 안내만 한다(`dashboard/src/workspaces/account/index.ts:41-54`).
- 화면을 모두 펼치면 블록 13개, 1만 px 이 훌쩍 넘는다. 런타임 표 하나가 런타임 전체를 한 줄씩 나열한다.

## 2. 근거

- 운영자는 6주 동안 같은 불만을 말했다. Working 표시와 실제 스트리밍이 다르다, 지난 실패와 지금 실패가 구분되지 않는다, 한도와 잔고가 선명하지 않다. 11-13 에는 「휴리스틱은 아니도록」이라고 정했다.
- 「쓸 수 있음」을 실제 결과로 정하는 것은 헌법의 `failure_keeps_evidence`·`strict_parse_no_default` 와 같은 뿌리다. 모르는 것은 「미확인」이고, 거절은 증거로 남는다.
- 한도를 세 갈래로 나누는 이유는 사람이 할 일이 다르기 때문이다. 동시성·분당은 기다리면 풀린다. 사용 창은 리셋을 기다린다. 결제는 사람이 충전하거나 한도를 올려야 풀린다.

### 출처

1. Anthropic, Rate limits — 응답 헤더, spend cap 429(`enforced_spend_limit_reached`), 사용자 spend limit 400, ramp limit 429. https://platform.claude.com/docs/en/api/rate-limits (2026-12-09 확인, 신뢰도 High)
2. RunPod, Get the account balance — `GET https://api.runpod.io/v2/billing/balance`, Bearer, scope `billing:read`, 응답 `balanceAmount`·`billingMode`. https://docs.runpod.io/api-reference-v2/billing/get-the-account-balance (2026-12-09 확인, High)
3. RunPod, Get account limits — `GET https://api.runpod.io/v2/account/limits`, scope `account:read`, `spendRate.current`·`spendRate.limit`. 조직 계정은 403. https://docs.runpod.io/api-reference-v2/account/get-account-limits (2026-12-09 확인, High)
4. RunPod, Serverless operation reference — `GET https://api.runpod.ai/v2/<id>/health` 의 `workers{idle,running}`. https://docs.runpod.io/serverless/endpoints/operation-reference (2026-12-09 확인, High). 12-03 실측으로 load-balancing endpoint 에도 200 을 주고 worker 를 깨우지 않았다.
5. RunPod, GraphQL — 2027년 초 폐지 예정, REST v2 를 권한다. https://docs.runpod.io/sdks/graphql/configurations (2026-12-09 확인, High)

## 3. 결정

### D1 탭 셋과 조치 옮기기

- 경로는 `observability/quotas/now`, `observability/quotas/limits`, `observability/quotas/usage` 다. `observability/quotas` 는 `now` 를 연다.
- 탭이 답하는 질문:
  - **지금**: 누가 일하고, 무엇을 쓸 수 있나(D2·D3·D4·D8).
  - **한도**: 계정마다 무엇이 얼마나 남았고 언제 풀리나(D5·D6·D9).
  - **사용량**: 토큰·비용·창별 사용률이 어떻게 흘렀나(D7).
- 자격 증명 조치는 Quotas 에서 지운다.
  - 개인 구독 잇기·끊기 → Account 의 새 탭 「제공자 계정」.
  - 호스트 키·CLI OAuth·제공사 인벤토리(Admin) → Settings 의 새 섹션 「제공자」.
  - 막힘(인증) 줄에는 그 계정 설정으로 가는 링크 하나만 둔다.
- 비-Admin 세션은 operator-quota-under-accounts 를 따른다. 운영자 계정 줄은 Admin 만 본다. 구성원은 Keeper 줄과 자기 계정만 본다.

### D2 Keeper 줄

- 지금 탭 맨 위 한 줄이다.

```
Keeper  턴 열림 a   받는 중 b · 도구 c · 응답 대기 d      (쓸 계정 없음 e)
```

- 출처는 `GET /api/v1/keepers/turns` 와 SSE `keeper_turn_preview_changed` 다. 대시보드의 `fleet-turn-previews.ts` 가 이미 Keeper 마다 최신 미리보기를 쥔다. 이것을 다시 쓴다.
- 활동별 수는 열린 턴의 최신 미리보기 활동으로 센다. `Preparing` 은 「준비」로 따로 세고, 0 이면 적지 않는다.
- 「쓸 계정 없음」은 배정 lane 의 모든 계정이 쉬는 중·막힘인 Keeper 수다. 1 이상일 때만 적고, 누르면 그 Keeper 들이 나온다.
- 「가동」이라는 말은 지운다.

### D3 런타임이 일하는 것은 계정 단위로 센다

- 열린 턴의 최신 미리보기에는 `runtime_id` 가 있다(시도마다 바뀐다). 계정 응답의 `runtime_ids` 로 그 런타임의 계정을 찾는다.
- 계정 줄마다 「받는 중 n · 도구 n · 대기 n」을 적는다. HTTP·CLI·ACP 를 나누지 않는다.
- 계정을 찾지 못한 runtime_id 는 「계정 모름」 한 줄에 모은다. 버리지 않는다.
- admission 슬롯 표시(「지금 도는 요청」)는 지운다. 서버의 `provider_admission_pools` 투영은 소비처가 대시보드뿐이면 같은 층에서 지운다(`rg provider_admission_pools lib bin dashboard/src` 로 확인).
- 이 집계는 대시보드가 만든다. 미리보기와 계정 응답에서 바로 나오는 파생 값이라 서버에 새 저장소를 두지 않는다.

### D4 쓸 수 있음 4상태

- 런타임 하나는 아래에서 먼저 맞는 상태 하나에 든다.

| 상태 | 조건 | 화면 |
|---|---|---|
| 쉬는 중 | 서버가 지금 부르지 않는다. `quota_rest.until > now`, Retry-After 안의 429, 제공사가 밝힌 리셋 전 | 원인 갈래와 다시 부르는 시각 |
| 막힘 | 마지막 실제 호출이 실패했다 | 원인 갈래(동시성·창·결제·인증·연결·기타)와 그 시각 |
| 확인됨 | 마지막 실제 호출이 성공했다 | 그 시각 |
| 미확인 | 이 서버 프로세스가 그 런타임 호출을 본 적이 없다 | 「호출 기록 없음」 |

- 계정 상태는 그 계정 런타임 가운데 가장 쓸 만한 상태다. 순서는 확인됨 > 미확인 > 막힘 > 쉬는 중이다. 줄을 펼치면 런타임별 상태가 나온다.
- 경과 시간으로 상태를 바꾸지 않는다. 「확인됨 3시간 전」은 확인됨이고, 시각을 보고 판단하는 것은 사람이다.
- 서버는 런타임마다 마지막 실제 호출 결과를 내보낸다.
  - `/api/v1/runtime/resolved` 의 런타임에 `last_outcome` 을 더한다. 값은 `null`, `{ "kind": "succeeded", "at": … }`, `{ "kind": "failed", "cause": …, "at": … }` 셋이다.
  - `cause` 는 닫힌 합이다. `concurrency | window | payment | credential | transport | other`.
  - 분류는 이미 있는 typed 판정에서 가져온다(`Llm_provider.Retry.classify_status`, `Runtime_candidate_standing.observe`). 문자열 비교를 새로 만들지 않는다.
  - 프로세스 메모리에 둔다. 재시작 뒤에는 `null` 이고 화면은 「미확인」이다. 지난 프로세스의 결과를 지금 결과로 보이지 않는다.
  - 공식 클라이언트(Claude Code·Codex·ACP) 턴도 같은 곳에 결과를 남기는지 구현 층에서 확인하고, 빠졌으면 같은 층에서 잇는다.
- 지우는 것: `failed_attempt` 를 가용으로 세는 규칙, `credential_state` 가 없으면 가용으로 보는 규칙, 「가용」의 네 정의. 남는 정의는 이 표 하나다.

### D5 한도 세 갈래와 정확도

- 갈래와 사람이 할 일:

| 갈래 | 무엇 | 사람이 할 일 |
|---|---|---|
| 동시성·분당 | 429(Retry-After), ramp limit, Z.AI 동시성 429, Anthropic 분당 헤더 | 기다린다 |
| 사용 창 | 5시간·7일 같은 창, 창 소진 hard quota | 리셋을 기다린다 |
| 결제 | 402, spend cap 429, 사용자 spend limit 400, 크레딧·잔액 | 충전하거나 한도를 올린다 |

- 고치는 것 넷(운영자가 모두 골랐다):
  1. **Anthropic 응답 헤더를 읽는다.** Agent Core 가 파싱한 `rate_limit_headers` 를 Keeper 경로에서 받아 `Runtime_provider_usage_window` 에 분당 창(요청·입력 토큰·출력 토큰의 남은 양과 회복 시각)으로 적는다. 스트리밍 응답이 헤더를 넘기지 않으면 그 길부터 잇는다.
  2. **사용자 spend limit 400 을 결제 쉼으로 다룬다.** 이 응답에는 `error_code` 가 없어서 §4 Q1 의 설계 판단이 먼저다. 판단이 나기 전에는 이 층을 시작하지 않는다. 이슈를 따로 연다.
  3. **멈춘 사용률에 관측 시각을 붙인다.** 창 값 옆에 관측 시각을 적는다. `resets_at < now` 인 창은 옛 % 대신 「리셋 뒤 관측 없음」을 적는다. 화면이 하는 일이고 서버는 바꾸지 않는다.
  4. **429 판정을 디스패처와 맞춘다.** Retry-After 없는 429 에 서버가 디스패처의 다음 시도 시각을 `rate_limit_retry_at` 으로 내보낸다. 화면은 성공을 기다리지 않고 그 시각까지만 쉬는 중으로 둔다. ramp limit 은 `error_code` 로, Z.AI 동시성 429 는 이미 있는 typed 코드로 「동시성·분당」 갈래에 넣는다.
- 결제 갈래의 날짜 없는 쉼(관측 시각 + cap)은 「결제 거절 · 다시 확인 HH:MM」으로 적는다. 다시 확인하는 시각이 풀리는 시각이 아님을 말로 밝힌다.

### D6 한도 탭 계정 줄

```
<제공사 (계정)>      확인됨 HH:MM   사용 창 5시간  p% 남음    리셋 HH:MM (n시간 뒤)    관측 HH:MM
<제공사 (계정)>      막힘 HH:MM     결제 spend limit         다시 확인 HH:MM          관측 HH:MM
RunPod Serverless   미확인         결제 잔액 $x              worker 대기 i · 실행 r   lane 미배정
```

- 줄에는 지금 일을 막거나 가장 먼저 막을 한도 하나, 풀리는 시각, 관측 시각을 둔다.
- 「가장 빠듯함」은 순서로 정한다. 지금 막는 한도가 먼저고, 그다음은 남은 몫이 가장 작은 한도다. 남은 몫을 모르는 한도는 이 비교에 넣지 않고 펼친 곳에만 둔다.
- 펼치면 그 계정의 한도가 갈래별로 모두 나온다. 창마다 관측 시각과 리셋 시각을 적는다.
- lane 에 붙지 않은 계정에는 「lane 미배정」 칩을 단다.
- 다계정 공식 클라이언트(Claude Code·Codex)는 제공사 한 줄로 접고 펼치면 계정별 줄이 나온다. 지금 화면의 묶음 규칙(`parseOfficialClient`)을 다시 쓴다.

### D7 사용량 탭은 실측만 보인다

- 남기는 것:
  - 토큰·비용 머리줄과 시간당 토큰 막대(옛 RFC D2). 「1턴 평균 토큰」 카드는 이 머리줄에 합친다. 같은 장부의 값이 두 곳에 있던 중복을 없앤다.
  - 런타임별 토큰 목록(상위만, 나머지 접힘).
- 새로 넣는 것: 계정·창별 사용률 선.
  - 계정마다 창 하나에 선 하나를 그린다. 서로 다른 창을 평균 내지 않는다.
  - 서버의 사용량 기록 조회는 하루 마지막 한 점 대신 관측한 점을 모두 준다. 조회 창이 길면 시간 단위로 묶되 묶은 구간의 마지막 값과 최고값을 같이 준다.
  - 창마다 한 줄 예측을 붙인다. 창 시작부터 마지막 관측까지 쓴 속도로 계산해 「리셋 전에 소진(예상 HH:MM)」 또는 「리셋이 먼저」로 적는다. 관측이 하나뿐이면 적지 않는다.
- 지우는 것:
  - 「7일 최소 동시 가동 Keeper」 카드와 `quotas-capacity-model.ts`.
  - 사용량 이력 「평균 사용률·최고 사용률·일시 중지 수」 차트와 `buildUsageHistoryChartData`.
  - 서버의 UTC 하루 마지막 보고 투영.
- 상단 시간 창 선택(24h·7d·30d)은 사용량 탭에만 쓴다. 지금 탭과 한도 탭은 「지금」이다.

### D8 지금 탭 펼침 기본값

```
Keeper  턴 열림 a   받는 중 b · 도구 c · 응답 대기 d

계정
  확인됨·일하는 중
    <제공사 (계정)>        받는 중 b1 · 도구 c1 · 대기 d1   확인됨 HH:MM   5시간 p% 남음
    <제공사 (계정)>        대기 d2                          확인됨 HH:MM   분당 입력 q% 남음
  막힘
    <제공사 (계정)>        인증 · HH:MM                     [계정 설정]
▸ 쉬는 중 n · 가장 빠른 해제 HH:MM (m분 뒤)
▸ 미확인 u · lane 미배정 v
```

- 펼침: 확인됨인 계정, 지금 일하는 계정(받는 중·도구·대기가 하나라도 있는 계정), 막힘인 계정.
- 접힘: 쉬는 중(한 줄 요약과 가장 빠른 해제 시각), 미확인과 lane 미배정(맨 아래 한 줄).
- 일하는 계정이 쉬는 중이 되면(턴 중 거절) 펼친 쪽에 남긴다. 일이 있는 줄은 숨기지 않는다.

### D9 RunPod

- 12-03 결정대로 켜기·끄기는 RunPod autoscale 에 맡긴다. masc 에 Pod 수명 코드를 넣지 않는다.
- 한도 탭의 RunPod 계정 줄에 넷을 보인다.
  - 잔액: 새 `usage-read` 모양 `runpod-balance` 가 `GET https://api.runpod.io/v2/billing/balance` 를 읽는다(§2 출처 2).
  - 시간당 지출: 같은 모양이 `GET https://api.runpod.io/v2/account/limits` 의 `spendRate.current` 를 읽는다(출처 3). 403(조직 계정)이면 「읽을 수 없음」으로 적고 0 으로 바꾸지 않는다.
  - worker 대기·실행 수: 이미 있는 `healthcheck.url` 응답의 `workers{idle,running}` 을 읽는다(출처 4). 유료 worker 를 깨우지 않는 길이다.
  - lane 미배정 칩(D6).
- `usage-read` 의 같은 호스트 규칙은 #56702 가 healthcheck 에 둔 방식과 같이 푼다. 운영자가 url 을 적은 경우에만 다른 호스트로 키를 보낸다. 키에 `billing:read`·`account:read` scope 가 필요하다는 것을 설정 문서에 적는다.
- ~/me 의 잔액 스크립트가 쓰는 GraphQL 은 2027년 초 폐지된다(출처 5). 그 이전은 이 저장소 밖의 일이다.

### D10 Pulse

- Pulse 의 런타임 카드(「Active Keepers」, 「Available Runtimes」, 「Spend / 24h」, 「한도 소진 N」)를 지운다.
- 그 자리에 지금 탭과 같은 데이터·같은 정의의 요약 한 줄을 둔다.

```
턴 열림 a · 쓸 수 있는 계정 k · 막힘 x · 24h 비용 $c     Quotas →
```

- 비용은 사용량 탭과 같은 출처(`/api/v1/runtime/metrics`)에서 가져온다.

### D11 시각과 신선도

- 모든 시각을 브라우저 시간대로 적고, 가까운 미래·과거는 상대 시간을 같이 적는다(「10:50 (12분 뒤)」).
- UTC 를 표시 없이 적는 `formatUnixTime`·`formatIsoTime` 의 Quotas 사용처를 지운다. 드로어의 「관측 일수」처럼 UTC 날짜로 세던 값도 브라우저 날짜로 센다.
- 탭 머리에 그 탭이 읽은 응답의 시각(`generated_at_iso`)을 적는다. 다시 읽기에 실패하면 옛 값을 보이되 「읽기 실패 · 마지막 성공 HH:MM」을 같이 적는다.

## 4. 열린 질문

- **Q1 사용자 spend limit 400 을 어떻게 알아보나.** 이 응답에는 `error_code` 가 없고, 같은 400 `invalid_request_error` 가 잘못된 요청에도 쓰인다. 헌법은 문자열·부분 문자열 비교로 다음 로직을 정하는 것을 금한다. 후보:
  - (가) 제공사가 문서로 정한 메시지 머리를 경계에서 한 번 파싱해 typed 값으로 바꾼다. 문서가 정한 계약이라 상상 속 문장이 아니라는 논리다. 그래도 문자열 비교다.
  - (나) 운영자가 Console 에서 사용자 spend limit 을 쓰지 않고, 등급 상한(429 + `error_code`)에만 기댄다. 코드 변경은 없지만 운영자의 지출 통제를 잃는다.
  - (다) Anthropic Admin API 로 이달 지출과 spend limit 을 읽어 호출 전에 결제 쉼을 건다. Admin 키가 필요하고, 읽기 주기만큼 늦다(확인 필요).
  - 다른 모델(Codex·Opus)에 설계 판단을 받은 뒤 정한다. 정할 때까지 D5-2 층은 시작하지 않는다.
- **Q2 RunPod 키 scope.** 지금 키에 `billing:read`·`account:read` 가 있는지 운영자가 확인한다. 없으면 잔액 줄은 「권한 없음」으로 나온다.

## 5. 바뀌지 않는 것

- 디스패처가 후보를 고르는 규칙은 바꾸지 않는다. 예외는 Q1 이 정해진 뒤의 사용자 spend limit 400 하나다.
- Keeper 흐름에 누적 턴·시간·토큰·비용 게이트를 두지 않는다(헌법 `budget_gate`). 이 RFC 의 숫자는 모두 보이기만 한다.
- 운영자 계정 한도를 Admin 만 읽는 규칙(operator-quota-under-accounts)은 그대로다.

## 6. 운영자가 정한 것 (12-09)

1차:
- 탭은 지금·한도·사용량 셋이다. 조치는 Settings 쪽으로 뺀다.
- Keeper 일함은 턴 열린 Keeper 를 세고 안을 쪼갠다.
- 런타임 일함은 HTTP·CLI·ACP 로 나누지 않는다(「중요하질 않아」).
- 쓸 수 있음은 실제 결과와 서버 쉼을 합친 4상태다.

2차:
- 런타임 일함의 한 줄은 계정 단위다.
- 한도 정확도 네 원인(헤더, spend limit 400, 멈춘 사용률, 429 판정)을 모두 고친다.
- 추정 카드와 평균 이력 차트는 지우고 실측으로 바꾼다.
- RunPod 는 Serverless 를 유지하고 상태·잔액만 보인다.

3차:
- Pulse 는 요약 한 줄과 링크로 바꾼다.
- 지금 탭은 확인됨·일하는 중·막힘만 펼친다.
- 한도 줄은 가장 빠듯한 한 가지를 보이고 펼치면 전부 보인다.
- 개인 조치는 Account, 호스트 조치는 Settings 로 옮긴다.

## 7. 층

L0 — 이 RFC(`main` 에서 따로, 먼저 병합):
- 옛 RFC runtime-and-infra-screens-lead-with-counts-and-spend 에서 D4 절과 그 층 줄을 지운다. 이 RFC 를 `related` 에 더한다.

stack A — 서버(`main` 에서 한 줄로):
1. A1 `last_outcome` 과 `rate_limit_retry_at` 을 resolved 응답에 더한다(D4·D5-4). 공식 클라이언트 결과 잇기를 확인한다.
2. A2 Anthropic 응답 헤더를 분당 창으로 적는다(D5-1).
3. A3 사용량 기록 조회가 관측한 점을 모두 준다. 하루 마지막 점 투영을 지운다(D7).
4. A4 `usage-read` 모양 `runpod-balance` 와 healthcheck worker 수(D9).
- A5 사용자 spend limit 400(D5-2)은 Q1 이 정해진 뒤 따로 쌓는다.

stack B — 대시보드(`main` 에서 한 줄로):
1. B1 조치를 옮긴다. Account 「제공자 계정」 탭과 Settings 「제공자」 섹션(D1).
2. B2 Quotas 를 탭 셋으로 나누고 경로를 단다. `quotas-tab.ts` 를 탭 경계로 나눈다(D1·D11).
3. B3 지금 탭(D2·D3·D4·D8).
4. B4 한도 탭(D5-3·D6·D9 화면).
5. B5 사용량 탭(D7). 추정 카드·평균 차트·capacity model 을 지운다.
6. B6 Pulse 요약 한 줄(D10). admission 슬롯 표시와 서버 투영을 지운다(D3).

- stack B 가 쓰는 서버 필드는 stack A 가 만든다. 필드가 아직 없으면 화면은 null 을 「미확인」·「읽을 수 없음」으로 보이고, 값을 지어내지 않는다.

검증:
- OCaml: PR 의 `type-check` 가 타입을 본다. 바뀐 시험 suite 는 `test.yml` 을 dispatch 해 돌린다.
- 대시보드: `npx tsc --noEmit` 과 바뀐 파일의 vitest. 4상태 판정, 계정 집계, 가장 빠듯한 한도 고르기, 예측 한 줄을 순수 함수로 두고 시험한다. 문구·배치 스냅숏 시험은 쓰지 않는다.
- 화면: 층마다 운영 설치본 응답으로 화면을 띄워 스크린숏을 찍는다. 같은 순간의 turns 응답과 지금 탭 숫자가 같은지 견준다. 증거는 PR 본문과 CI 산출물에 둔다.
