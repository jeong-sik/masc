---
rfc: "quotas-says-who-works-what-is-usable-and-when-limits-free"
title: "Quotas 는 누가 일하는지, 무엇을 쓸 수 있는지, 한도가 언제 풀리는지를 탭 셋으로 나눠 보인다"
status: Draft
created: 2026-12-09
updated: 2026-12-10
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
- 코드 좌표는 `origin/main` `32a6a32aeba` 에서 읽었다. D4 의 「판정의 증명」은 `ce019b5dcdd` 에서 읽었다.
- 실측은 운영 설치본 하나의 HTTP 응답, `.masc` 7일치 기록, 브라우저 화면으로 했다. 이 저장소는 공개라서 운영 수치·기간·계정 이름·lane 상태는 싣지 않는다. 방법과 결론만 적는다.
- 결론을 모르는 검토자가 이 문서의 코드 주장을 반박해 보았다. 틀린 주장과 빠진 경우는 이 판에서 고쳤다.
- 12-10 에 운영자가 B3a 화면을 보고 Librarian 이 도는 것도 보이냐고 물었다. 그 답으로 D12 를 더했다.
- 같은 날 운영자가 「지금 돌고 있는 것, 어떤 Keeper 가 어떤 Runtime 의 실제 모델로 도는지」를 맨 위에 보고 싶다고 했다. 그 답으로 D2·D3·D8 을 고쳤다.
- D12 가 미뤄 둔 「Librarian 이 지금 도는지」는 D13 이 정한다(12-10).

## 읽기 전에 — 말의 뜻

| 말 | 뜻 |
|---|---|
| 턴 열림 | Keeper 의 턴이 시작했고 아직 끝나지 않았다. `GET /api/v1/keepers/turns` 의 `turn` 이 null 이 아니다 |
| 받는 중 | 턴 미리보기 활동 `streaming`(`Receiving_response`). 제공사가 토큰(생각이나 답)을 보내고 있다 |
| 도구 | 활동 `tool`(`Tool_observed`). 도구 호출이 열려 있다 |
| 응답 대기 | 활동 `waiting`(`Awaiting_response`). 요청을 보냈고 첫 토큰이 아직 없다 |
| 준비 · 실패 | 활동 `preparing` · `failed`. 첫 시도 전이거나, 시도가 실패하고 다음 시도가 아직 없다 |
| 계정 | 한도를 같이 쓰는 quota scope(같은 자격 증명 홈). `GET /api/v1/runtime/accounts` 의 `provider_usage_windows[]` 한 줄이고 `runtime_ids` 를 가진다 |
| 쓸 수 있음 4상태 | 런타임과 계정의 지금 상태. 막힘·미룸·확인됨·미확인(D4) |
| 미룸 | 서버가 같은 lane 의 다른 후보를 먼저 부른다. 빼지는 않는다. 화면에는 「뒤로 밀림」으로 적는다 |
| 한도 갈래 | 한도가 막는 방식. 분당·동시성, 사용 창, 결제(D5) |
| 관측 시각 | 그 값을 서버가 마지막으로 받은 시각 |
| 도는 run | run 저장소 셋(D13) 가운데 하나에 등록됐고 아직 끝나지 않은 run. 지금 모델을 부르고 있다는 뜻은 아니다 |

## 0. 요약

- 사람이 이 화면에서 묻는 것은 셋이다.
  - 지금 누가 일하고 있나. Keeper 쪽과 런타임 쪽 둘 다.
  - 지금 무엇을 쓸 수 있나. 못 쓰면 왜 못 쓰고, 언제 다시 부르나.
  - 얼마나 쓰고 있나.
- 지금 화면은 이 셋에 틀리게 답한다(§1).
  - 「Keeper N/M 가동」은 배정 lane 에 쓸 수 있는 런타임이 하나라도 있는 Keeper 수다. 턴이 도는 수가 아니다.
  - 「지금 도는 요청」은 공식 클라이언트(Claude Code·Codex·ACP)를 빼고 센다.
  - 「쓸 수 있음」은 「서버가 쉬라고 표시한 적 없음」이다. 실제로 호출이 되는지와 상관없다.
  - 「7일 최소 동시 가동 Keeper」는 동시 실행 수가 아니다. 사용량 이력 차트는 서로 다른 창의 % 를 평균 낸다.
- 이 RFC 는 열세 가지를 정한다.
  1. **D1** Quotas 를 지금·한도·사용량 탭 셋으로 나눈다. 자격 증명 조치는 Account(개인)와 Settings(호스트)로 옮긴다.
  2. **D2** 지금 탭 맨 위에 열린 턴을 계정, 모델 아래에 한 줄씩 펼친다. 줄마다 Keeper, 활동이 있다.
  3. **D3** 런타임이 일하는 것은 D2 의 계정·모델 묶음이 보인다. 계정 머리의 턴 수 말고는 계정별 활동 수와 admission 슬롯 표시를 두지 않는다. 전송 방식(HTTP·CLI·ACP)으로 나누지 않는다.
  4. **D4** 쓸 수 있음은 막힘·미룸·확인됨·미확인 4상태다. 계정의 사실, 서버의 미룸, 마지막 실제 호출 결과를 합친다. 판정은 Rocq 로 증명한 함수 하나이고, 서버가 그 함수로 상태를 정해 내보낸다.
  5. **D5** 한도는 분당·동시성, 사용 창, 결제 세 갈래로 나누고, 정확도를 떨어뜨리는 네 원인을 고친다.
  6. **D6** 한도 탭 계정 줄은 가장 빠듯한 한 가지를 보이고, 펼치면 전부 보인다.
  7. **D7** 사용량 탭은 실측만 보인다. 추정 카드와 평균 이력 차트를 지우고 계정·창별 사용률 선으로 바꾼다.
  8. **D8** 지금 탭의 계정 묶음은 확인됨·막힘만 펼쳐 둔다.
  9. **D9** RunPod Serverless 는 그대로 두고, 잔액·worker 수·lane 없음을 보인다.
  10. **D10** Pulse 의 런타임 카드는 지금 탭과 같은 정의의 요약 한 줄과 링크로 바꾼다.
  11. **D11** 시각은 모두 브라우저 시간대와 상대 시간으로 적고, 탭 머리에 읽은 시각을 둔다.
  12. **D12** Librarian 같은 Exact lane 도 lane 으로 센다. 그 계정은 「lane에 안 넣은 계정」에 접지 않고, 확인된 계정이 없는 Exact lane 수를 Keeper 줄 아래에 적는다.
  13. **D13** 지금 도는 Exact lane run 을 D2 의 턴 아래에 한 줄씩 적는다. 줄마다 lane, 요청자, 시작 시각이 있다.

## 1. 지금 무엇이 틀리나

### 1.1 「가동」은 턴이 아니다

- 「Keeper N/M 가동」의 N 은 배정 lane 에 standing 이 `usable` 인 런타임이 하나라도 있는 assignment 수다. M 은 assignment 전체다(`dashboard/src/workspaces/runtime/quotas-overview.ts:288`, `quotas-overview-model.ts:188-212`).
- 멈춘 Keeper 와 일시정지한 Keeper 도 M 에 든다. assignment 키와 Keeper 등록부를 합친 이름 전부다(`lib/server/server_dashboard_runtime_resolved_json.ml:364-366`).
- 운영 설치본에서 같은 순간을 세어 보았다. 화면은 모두 가동이라고 했다. 실제로 턴이 열린 Keeper 는 일부였고, 그 가운데 여럿은 첫 토큰을 기다리고 있었다.
- 턴의 활동은 서버에 이미 있다. 턴 미리보기는 `Preparing | Awaiting_response | Receiving_response | Tool_observed | Failed` 를 갖는다(`lib/keeper/keeper_turn_preview.mli:6`). turns 응답과 SSE `keeper_turn_preview_changed` 로 나간다. Quotas 는 이것을 읽지 않는다.
- Pulse 의 「Active Keepers · 실행 중」은 또 다른 기준이다. keepalive 가 돌거나 health 가 idle 인 Keeper 도 센다(`dashboard/src/workspaces/pulse/pulse-model.ts:136-153`).

### 1.2 「지금 도는 요청」은 일부만 센다

- `max-concurrent` 를 선언한 Agent Core HTTP 런타임의 admission 슬롯만 센다. Claude Code·Codex·ACP 는 0으로도 나오지 않고 빠진다. admission 은 허용량을 선언한 설정만 거친다(`packages/agent_core/lib/llm_provider/provider_admission.ml:276-278`).
- 슬롯 수가 바뀌어도 push 가 없다. standing 계산에서 일부러 뺐다(`server_dashboard_runtime_resolved_json.ml:628-630`). 숫자는 다른 이벤트가 올 때까지 남는다.
- 그래서 공식 클라이언트 턴이 스트리밍 중이어도 「도는 요청 없음」이 나올 수 있다.

### 1.3 「쓸 수 있음」에 근거가 없다

- 화면의 standing 은 `credential_state`, `credential_refused_at`, `quota_rest.until > now`, `rate_limited` 만 본다(`dashboard/src/workspaces/runtime/quotas-overview-model.ts:54-73`). 이 넷이 모두 비면 「쓸 수 있음」이다.
- `credential_state` 가 없으면 쓸 수 있다고 본다(`:63`). 모르는 값이 「가용」이 된다.
- 한 번도 부르지 않은 런타임도 「쓸 수 있음」이다.
- 결제 거절이 같은 런타임에서 되풀이된다. 운영 기록에서 같은 거절이 이어진 것을 확인했다. 원인은 둘이다.
  - 사용자가 정한 spend limit 의 400 은 관측으로 남지 않는다. Anthropic 은 등급 상한(tier cap)에는 429 와 `error_code: enforced_spend_limit_reached` 를 주고, 사용자가 정한 spend limit 에는 `error_code` 없는 400 `invalid_request_error` 를 준다(§2 출처 1). #56581 은 `error_code` 만 읽는다. 그다음 걸음은 `Rotate_now { rotate = Request_refused }` 에서 아무것도 적지 않고(`lib/keeper/keeper_turn_driver.ml:1218-1224`), `observe_http_error` 도 `InvalidRequest _` 를 버린다(`lib/runtime/runtime_candidate_standing.ml:189-192`). 모든 요청을 거절하는 계정이 순서에서도 화면에서도 멀쩡한 계정과 같아 보인다.
  - 날짜 없는 402 는 관측 시각에 cap(기본 900s)을 더한 때까지만 미룬다(`config/runtime.toml:54`, `lib/keeper_runtime/keeper_runtime_failure_route.ml:548-566`). 미룸은 빼는 것이 아니다. 다른 후보가 없는 lane, 다른 Keeper 의 걸음, 모든 후보가 미뤄진 걸음은 그 런타임을 다시 부른다(`lib/runtime/runtime_quota_window.mli:14-21`, `runtime_candidate_backpressure.mli:6`).
- 운영 기록에는 원인이 틀리게 적힌 실패도 있다. 코드 원인은 A1 에서 찾는다(D4).
  - 사용자 spend limit 400 은 일반 요청 오류(`invalid_request`)로 적힌다(위 첫째 원인).
  - ACP 런타임의 주간 한도가 속도 제한(`rate_limited`)으로 적힌 기록이 있다.
  - 429 가 JSON-RPC 내부 오류(`-32603`) 안에 들어가 원인을 잃은 기록이 있다.

### 1.4 한도 값이 부정확하다

- Anthropic 응답 헤더 `anthropic-ratelimit-*` 는 분당 요청·입력 토큰·출력 토큰의 남은 양과 회복 시각을 준다(§2 출처 1).
  - Agent Core 는 이 헤더를 파싱한다(`packages/agent_core/lib/llm_provider/http_client.ml:763-794`). 스트리밍 경로에는 이 값을 넘기는 hook `?on_rate_limit_headers` 도 있다(`http_client.mli:836`). 부르는 곳이 없다.
  - 그 값을 쓰는 곳은 exact-output 측정 경로뿐이다(`exact_output_measurement_transport.ml:435`).
  - 그래서 Claude API 계정은 화면에서 「한도를 알려 주지 않은 계정」에 접힌다.
- Claude Code 사용률은 그 계정으로 턴이 돌 때 오는 `rate_limit_event` 로만 바뀐다(`lib/runtime/runtime_provider_usage_read.mli:131-133`). Codex 도 턴 밖에서는 서버 시작·카탈로그 변경·거절 뒤에만 읽는다.
- 메모리 창 표에는 TTL 이 없다. 리셋이 지난 창도 새 보고가 올 때까지 옛 사용률을 보인다(`lib/runtime/runtime_provider_usage_window.mli:24-26`).
- Retry-After 가 없는 429 를 두 쪽이 다르게 본다.
  - 서버는 그 경로를 60s 동안 미룬다(`lib/config/env_config_keeper.mli:337-342`, `runtime_candidate_standing.mli:12-22`). 다른 후보가 없으면 그 안에도 부른다.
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
- 사용량 이력 차트의 「평균 사용률」은 모든 계정·모든 창(5시간, 7일, 크레딧 %, 막지 않는 창)을 한 시간 버킷에서 평균 낸다(`quotas-tab.ts:134-189`). Efficiency 탭도 같은 함수를 쓴다(`efficiency-tab.ts:658`).
  - 서버는 UTC 하루마다 창별 마지막 보고 한 점만 준다(`lib/server/server_provider_usage_history.mli:54`).
  - 1일 창에서는 점이 한 버킷에 모여 x 축이 몇 해에 걸쳐 그려진다.
- 「창 경과 X · 현재 페이스 기준 약 Y 지속 예상」의 Y 는 창 시작부터 소진까지의 길이다. 남은 시간이 아니고, 창 길이와 견주지도 않는다(`quota-scope-view.ts:423-430`).
- 「가용」의 정의가 넷이다. 런타임 standing, 계정 `computeScopeUsability`, 풀 pill, 카드 부제가 서로 다르게 센다.
- 모르는 값을 아는 값처럼 그린다. % 를 모르는 가용 계정은 셀을 가득 채우고(`quotas-overview.ts:746-750`), 시간당 차트는 모르는 토큰을 0으로 그린다(`quotas-tokens-model.ts:24,102`).
- UTC 시각과 로컬 시각이 한 화면에 섞인다. `formatUnixTime` 은 UTC 를 표시 없이 적는다(`dashboard/src/workspaces/runtime/types.ts:1130-1141`).

### 1.6 RunPod 가 보이지 않는다

- provider 와 모델 binding 을 선언해도 lane 에 붙이지 않으면 아무도 부르지 않는다. 서버는 binding 경고 로그만 남기고, 화면은 그 provider 를 「한도를 알려 주지 않은 계정」 안에 접는다. 운영자가 알아챌 길이 없다.
- 잔액을 읽는 길이 없다.
  - `usage-read` 모양은 다섯 가지뿐이고 RunPod 가 없다(`lib/runtime/runtime_schema.ml:131-137`).
  - `usage-read` url 은 provider endpoint 와 호스트가 같아야 한다(`runtime_toml_providers.ml:365-399`). RunPod 잔액 호스트는 Serverless endpoint 호스트와 다르다.
- 12-03 에 운영자가 정한 것: masc 에 켜기·끄기 코드를 넣지 않고 Serverless 를 OpenAI 호환 provider 한 줄로 쓴다. 이 결정은 유지한다(D9).

### 1.7 조치와 관측이 섞여 있다

- 키 등록·Re-auth 진입점이 네 곳이다. 헤더 버튼, 계정 드로어, 일시 중지 그룹, 인벤토리.
- Account 화면은 제공사 계정을 Quotas 에서 다루라고 안내만 한다(`dashboard/src/workspaces/account/index.ts:41-54`).
- 화면을 모두 펼치면 블록 13개, 1만 px 이 훌쩍 넘는다. 런타임 표 하나가 런타임 전체를 한 줄씩 나열한다.

### 1.8 Exact lane 이 보이지 않는다

- 12-10 에 본 화면은 Keeper lane 만 셌다. Librarian·Verifier·큐레이터가 쓰는 Exact lane 은 resolved 문서의 `lanes` 에 없었다. 그 계정은 Librarian 이 계속 불러도 「lane에 안 넣은 계정」에 접혔다(D12).
- 지금 도는 Exact lane run 은 지금 탭이 읽는 응답 어디에도 없었다. Librarian 이 도는 동안에도 화면에는 아무 줄이 없었다(D13).

## 2. 근거

- 운영자는 6주 동안 같은 불만을 말했다. Working 표시와 실제 스트리밍이 다르다, 지난 실패와 지금 실패가 구분되지 않는다, 한도와 잔고가 선명하지 않다. 11-13 에는 「휴리스틱은 아니도록」이라고 정했다.
- 「쓸 수 있음」을 실제 결과로 정하는 것은 헌법의 `failure_keeps_evidence`·`strict_parse_no_default` 와 같은 뿌리다. 모르는 것은 「미확인」이고, 거절은 증거로 남는다.
- 한도를 세 갈래로 나누는 이유는 사람이 할 일이 다르기 때문이다. 분당·동시성은 기다리면 풀린다. 사용 창은 리셋을 기다린다. 결제는 사람이 충전하거나 한도를 올려야 풀린다.

### 출처

1. Anthropic, Rate limits — 응답 헤더, spend cap 429(`enforced_spend_limit_reached`), 사용자 spend limit 400, ramp limit 429. https://platform.claude.com/docs/en/api/rate-limits (2026-12-09 확인, 신뢰도 High)
2. Anthropic, API reference 공통 오류 객체 — `message` 는 문구가 바뀔 수 있으니 코드에서 맞춰 보지 말라. Admin API `GET /v1/organizations/spend_limits`(early access). https://platform.claude.com/docs/en/api (2026-12-09 확인, High)
3. RunPod, Get the account balance — `GET https://api.runpod.io/v2/billing/balance`, Bearer, scope `billing:read`, 응답 `balanceAmount`·`billingMode`. https://docs.runpod.io/api-reference-v2/billing/get-the-account-balance (2026-12-09 확인, Medium — Q2)
4. RunPod, Serverless operation reference — `GET https://api.runpod.ai/v2/<id>/health` 의 `workers{idle,running}`. https://docs.runpod.io/serverless/endpoints/operation-reference (2026-12-09 확인, High). 12-03 실측으로 load-balancing endpoint 에도 200 을 주고 worker 를 깨우지 않았다(#56702).
5. RunPod, GraphQL — 2027년 초 폐지 예정, REST v2 를 권한다. https://docs.runpod.io/sdks/graphql/configurations (2026-12-09 확인, High)

## 3. 결정

### D1 탭 셋과 조치 옮기기

- 경로는 `observability/quotas/now`, `observability/quotas/limits`, `observability/quotas/usage` 다. `observability/quotas` 는 `now` 를 연다.
- 탭이 답하는 질문:
  - **지금**: 누가 일하고, 무엇을 쓸 수 있나(D2·D3·D4·D8).
  - **한도**: 계정마다 무엇이 얼마나 남았고 언제 풀리나(D5·D6·D9).
  - **사용량**: 토큰·비용·창별 사용률이 어떻게 흘렀나(D7).
- 자격 증명 조치는 Quotas 에서 지운다.
  - 개인 구독 잇기·끊기 → Account 의 새 탭 「제공자 계정」. 이 탭은 이미 있는 `GET /api/v1/auth/provider-accounts` 를 읽는다.
  - 호스트 키·CLI OAuth·제공사 인벤토리(Admin) → Settings 의 새 섹션 「제공자」.
  - 막힘(인증·키 없음) 줄에는 그 계정 설정으로 가는 링크 하나만 둔다.
- 누가 무엇을 보나. 출처의 권한을 그대로 따른다.
  - accounts·사용량 기록·metrics 는 Admin 만 읽는다(`server_provider_usage_history.ml:13`, `server_routes_http_routes_provider_runs.ml:204`). 그래서 계정 줄, 한도 탭, 사용량 탭은 Admin 만 본다(operator-quota-under-accounts).
  - 구성원은 지금 탭의 Keeper 줄(turns 응답이 그 사람에게 주는 Keeper)과 Account 「제공자 계정」 탭의 자기 구독을 본다.

### D2 지금 도는 것

- 지금 탭 맨 위다. 열린 턴을 한 줄씩 펼쳐 둔다. 접지 않는다.

```
지금 도는 것   턴 a · 받는 중 b · 도구 c · 응답 대기 d · 준비 p · 실패 f
  <계정> · 턴 n
    <모델>
      <Keeper>   받는 중       HH:MM (n초 전)
      <Keeper>   도구 <이름>   HH:MM (n초 전)
  런타임 고르기 전 · 턴 n
      <Keeper>   준비          HH:MM (n분 전)
  런타임 모름 · 턴 n
      <Keeper>   활동 모름     HH:MM (n분 전)
Keeper       확인된 계정 없음 e
```

- 출처는 `GET /api/v1/keepers/turns` 와 SSE `keeper_turn_preview_changed` 다. 대시보드의 `fleet-turn-previews.ts` 가 이미 Keeper 마다 최신 미리보기를 쥔다. 이것을 다시 쓴다.
- 줄 하나는 열린 턴 하나다.
  - 활동은 미리보기의 최신 활동이다. 도구면 열린 도구 이름(`open_activities` 의 `tool_name`)을 같이 적는다. 열린 도구를 읽지 못하면 미리보기의 `last_tool` 을 적는다. TUI Fleet 줄과 같은 규칙이다.
  - 줄은 계정 아래, 그 안에서 모델 아래에 둔다(12-10, 운영자가 요청 위계로도 보고 싶다고 했다). 계정은 이름 순이고, 이름이 같은 두 계정은 키로 가려 따로 묶는다. 어느 쪽 읽기에도 없는 런타임은 「계정 모름」, 미리보기가 `runtime_id` 를 아직 싣지 않은 턴은 「런타임 고르기 전」, 미리보기를 읽지 못한 턴은 「런타임 모름」에 모은다. 한 모델 머리 밑에 런타임이 둘 이상이면 머리에 그 id 를 적는다.
  - 계정과 모델은 미리보기의 `runtime_id` 로 찾는다. 모델은 resolved 문서에서 그 런타임의 `model`, 곧 MASC 가 요청한 모델이다. 계정은 accounts 의 `runtime_ids` 로 찾은 계정 이름이다. accounts 에서 찾지 못하면 런타임의 제공사 이름을 적는다. accounts 를 읽지 못하는 세션, 아직 읽는 중이거나 읽기에 실패한 때, 어느 계정에도 없는 런타임이 그렇다.
  - `runtime_id` 는 지금 미리보기 JSON 에 필드로 없고 `status_text` 문장 안에만 있다. 문장에서 읽지 않는다. A7 이 필드로 더한다.
  - `runtime_id` 는 턴이 마지막으로 고른 후보다. 보내기 전에 거절된 후보(admission 거절, 카탈로그에 없는 런타임)도 실패 기록을 거쳐 이름이 실린다. 그 턴은 「실패」로 보이고, 줄은 거절된 후보의 계정과 모델 아래에 놓인다.
  - resolved 문서에 없는 `runtime_id` 는 그 id 를 모델 자리에 적는다. 버리지 않는다.
  - 시각은 미리보기의 `updated_at_unix` 다. 멈춘 턴을 쉬는 Keeper 와 가르는 근거다(#55067). 오래됐다고 상태를 바꾸지 않고 시각만 보인다.
  - 같은 모델 안의 줄은 Keeper 이름 순이다. 활동이 바뀌어도 줄이 자리를 옮기지 않고, 턴이 다른 런타임으로 갈 때만 옮긴다.
- 머리 줄의 활동별 수는 열린 턴의 최신 활동으로 센다. 0 인 칸은 적지 않는다. 칸의 합은 늘 「턴」과 같다.
- 제공사가 응답에 적은 모델(별칭이 풀린 이름 등)은 미리보기에 없다. 처음 판은 요청한 모델을 적는다. 둘이 다른 런타임을 보면 미리보기에 그 필드를 더하는 층을 따로 연다.
- 「확인된 계정 없음」은 배정 lane 에 확인됨(D4) 계정이 하나도 없는 Keeper 수다. 미룸·막힘 런타임도 다른 후보가 없으면 불리므로 「쓸 수 없음」이라 하지 않는다. 1 이상일 때만 적고, 누르면 그 Keeper 들이 나온다. accounts 를 읽어야 세므로 Admin 만 본다.
- 미리보기는 provider 시도, 스트림 이벤트, 도구 hook 이 쓴다. 공식 클라이언트가 스스로 돌리는 도구도 native block 으로 들어온다(`lib/keeper/keeper_turn_preview.mli:1-4`, `tool_stage`). B3b 에서 공식 클라이언트 턴 하나로 받는 중·도구가 실제로 나오는지 확인한다.
- 「가동」이라는 말은 지운다.

### D3 런타임이 일하는 것은 D2 의 줄이 보인다

- 계정은 provider id 가 아니라 quota scope 다. 계정 응답의 한 줄이 scope 하나다.
- D2 가 턴을 계정과 모델 아래에 둔다. 계정 머리에는 턴 수만 적고, 활동별 수를 계정마다 따로 세지 않는다. 같은 사실을 두 번 적게 된다(12-10).
- HTTP·CLI·ACP 를 나누지 않는다.
- 이 집계는 대시보드가 만든다. 미리보기와 resolved·accounts 응답에서 바로 나오는 파생 값이라 서버에 새 저장소를 두지 않는다.
- admission 슬롯 표시(「지금 도는 요청」)는 지운다. 런타임 일함을 턴 미리보기로 세면 이 표시는 같은 질문에 일부만 답하는 두 번째 숫자다.
  - 서버의 `provider_admission_pools` 필드도 같은 층에서 지운다. 소비처는 `rg provider_admission_pools lib bin dashboard/src test` 로 찾는다.
  - 모듈의 helper 둘(`scope_json`·`snapshot_json`)은 런타임 행(`server_dashboard_http_runtime_info.ml` 의 `runtime_admission_json`)도 쓴다. 필드를 지우면 쓰는 곳이 그 하나뿐이라, helper 를 그 자리로 옮기고 모듈은 지운다.

### D4 쓸 수 있음 4상태

- 서버가 런타임마다 상태 하나를 정해 내보낸다(A1). 근거인 마지막 성공·마지막 실패·계정의 사실·미룸도 같이 내보낸다. 대시보드와 TUI 는 받은 상태를 그린다.
- 판정은 Rocq 로 증명해 OCaml 로 뽑은 함수 하나다(아래 「판정의 증명」).
- 런타임 하나는 아래 순서에서 먼저 맞는 상태 하나에 든다.

| 순서 | 상태 | 조건 | 화면 |
|---|---|---|---|
| 1 | 막힘 (계정) | 그 계정의 사실이 모든 런타임을 막는다. `credential_state` 가 `missing`·`unconfigured`(키 없음), 인증이 거절됐다(quota scope 단위), 날짜 없는 결제·창 소진이 남아 있다(거절로 왔든 usage-read 로 왔든 같다), 또는 최소 요청까지 이유 없이 거절됐다(`Every_request_refused`, Q1). 그 scope 의 답이 오거나 날짜 있는 창이 적히면 지워진다. usage-read 가 말한 소진과 그 쉼이 끝나기 전의 거절은 뒤의 usage-read 가 여유를 찾아도 지워진다. 인증 거절은 운영자가 다시 로그인해도 지워진다 | 원인(키 없음·인증·결제·사용 창·모든 요청 거절)과 그 원인이 마지막으로 적힌 시각, 「다시 확인 HH:MM」(쉼이 남았을 때), 계정 설정 링크 |
| 2 | 미룸 | 디스패처의 부류가 `Told_to_rest` 다. 제공사가 날짜를 밝힌 scope 의 쉼(사용 창·결제)이나 런타임의 429 쉼이 지금 남아 있다(`runtime_candidate_standing.ml:62-68`). 계정의 거절은 끝났는데 MASC 가 정한 쉼이 남은 scope 도 여기다 | 원인 갈래, 「HH:MM 까지 다른 후보 먼저」, 그 시각을 누가 정했는지 |
| 3 | 막힘 | 디스패처의 부류가 `Failed_without_rest` 다. 걸음이 남긴 실패 표시가 그대로 있다(아래 표의 「막힘」 원인) | 원인과 그 시각 |
| 4 | 확인됨 | 마지막 성공이 있다 | 그 시각 |
| 5 | 미확인 | 부류가 `Not_demoted` 이고 이 서버 프로세스가 본 성공이 없다 | 「성공 기록 없음」 |

- 화면은 미룸을 「뒤로 밀림」, 미확인을 「성공 기록 없음」으로 적는다(12-10, 운영자가 「미룸」을 어색한 번역이라 했다). 이 글의 미룸·미확인은 상태 이름이다.
- 설정의 런타임 선택(필드 종류 `runtime_target`)은 확인됨 → 미확인 → 미룸 → 막힘 순으로 묶는다. lane 은 후보 가운데 가장 앞선 상태를 따른다. 확인됨·미확인 후보가 하나라도 있으면 걸음이 그것을 먼저 부르기 때문이다. 뒤로 밀림과 막힘 사이는 걸음의 순서(막힘을 먼저 부른다)가 아니라 막힘을 맨 아래에 보고 싶다는 운영자 요청을 따른다. 막힘도 목록에 남긴다.
- 실패 표시와 429 쉼은 그것이 끝난 뒤 시작한 시도가 답하면 지워진다. 이미 있는 관측 칸의 규칙이다(`runtime_candidate_backpressure_state.ml:55-68`, `note_candidate_success`). 그래서 응답 하나 안에서 미룸 증거와 「확인됨」이 어긋나지 않는다.
- 상태 3·4·5 가 아닌 실패는 줄 끝에 덧붙이는 말로만 보인다. 「지난 429 HH:MM」, 「요청 거절 HH:MM」. 상태를 바꾸지 않는다.
- 미룸의 원인은 `until` 을 정한 쉼의 원인이다. scope 의 쉼이면 `quota_rest.cause`, 런타임의 429 쉼이면 `rate` 다. 날짜 없는 429 뒤 usage-read 가 창 소진을 밝히면 원인은 사용 창이다.
- 미룸의 끝나는 시각은 둘로 나눈다. 둘은 뜻이 다르다.
  - 제공사가 밝힌 시각: `Runtime_candidate_standing.stated_until`. Retry-After, 제공사가 밝힌 리셋이다. 서버는 다른 후보가 있는 동안 이 시각 전에 부르지 않는다.
  - MASC 가 정한 시각: Retry-After 없는 429 의 관측 시각 + floor 다(`keeper_runtime_failure_route.ml:564`). cap 은 floor 보다 작게 둘 수 없어서 이 쉼은 늘 floor 다(`env_config_keeper.ml:699-704`). `stated_until` 은 이것에 일부러 `None` 을 준다(`runtime_candidate_standing.mli:37-48`). 서버는 이 동안 뒤로 미룰 뿐이다.
  - 날짜 없는 창 소진(거절, 리셋을 밝히지 않은 usage-read)도 관측 시각 + cap 동안 scope 를 미룬다(`runtime_candidate_standing.ml:174`, `:15-18`, `runtime_quota_window.ml:107-108`). 상태는 순서 1 이 먼저라 막힘(계정)이고, 그 끝은 「다시 확인 HH:MM」으로 보인다. 막힘이 쉼보다 먼저 끝나기도 한다. 최소 요청이 답을 받거나, usage-read 가 말한 소진을 뒤의 usage-read 가 여유로 거둘 때다. 그때부터 남은 쉼 동안은 미룸이다.
  - 화면은 둘 다 「다시 부르는 시각」으로 적고 「풀리는 시각」이라 하지 않는다. 다른 후보가 없는 lane 은 그 안에도 부른다는 것을 펼친 곳에 적는다.
  - 사용 창이 얼마나 찼는지로는 상태를 정하지 않는다. 호출을 막는 창이 한도까지 찼을 때만 소진으로 읽는다(`Runtime_provider_usage_window.record`). 재시작 때 디스크에서 되살린 소진은 리셋이 아직 남았을 때만 쉼이 된다. 리셋이 없는 소진은 되살리지 않는다.
- 실패 원인은 걸음의 typed 판정 `Keeper_runtime_failure_route.route` 에서 가져온다. A1 은 `route` 의 생성자를 모두 적는 함수 하나로 아래 표를 옮긴다. catch-all 은 쓰지 않는다. 문자열 비교를 새로 만들지 않는다.

| route | 원인 | 상태에 주는 영향 |
|---|---|---|
| `Rate_limited` | 분당·동시성 | 미룸 동안만 미룸. 끝나면 「지난 429」 |
| `Hard_quota Provider_quota_refused`, `Hard_quota Payment_refused` (제공사가 리셋을 밝힘) | 사용 창 · 결제 | 리셋까지 미룸. 리셋이 지나면 서버도 창을 지우므로(`runtime_quota_window.mli`) 「지난 창 소진 HH:MM」만 덧붙인다 |
| 같은 둘 (날짜 없음) | 사용 창 · 결제 | 계정 막힘(순서 1). scope 단위 사실이라 런타임 하나에 붙이지 않는다. 그 scope 의 호출이 답할 때까지 남는다 |
| `Provider_capacity`, `Server_error`, `Provider_timeout`, `Server_error_not_transient` | 제공사 오류 | 막힘 |
| `Network_transient` | 연결 | 막힘 |
| `Auth_failed` | 인증 | 계정 막힘(순서 1) |
| `Request_refused`, `Authorization_refused`, `Model_unavailable` | 요청 거절 | 덧붙이는 말만. 드라이버도 이 실패를 나중 턴의 근거로 보지 않는다(`keeper_turn_driver.ml:1203-1224`). 403 은 드라이버가 usage-read 를 부르고(`:1190-1192`), 창 소진이 밝혀지면 `Hard_quota` 로 바뀌어 사용 창 행을 따른다 |
| `Empty_completion` | — | 제공사가 답했다. 성공으로 남긴다(드라이버와 같다) |
| `Connection_not_opened`, `Local_admission_timeout`, `Context_window_exceeded`, `Candidates_filtered`, `Resumable_cli_session`, `Runtime_exhausted`, `No_progress_*`, `Refusal_body_not_received`, `Admission`, `Provider_reported_failure`, `Provider_wire_defect`, `Exhausted_visible_alive _` | — | 남기지 않는다. 그 런타임이 다음 요청에 답할지에 대해 아무것도 말하지 않는다 |

- 표의 「막힘」은 실패 표시를 남기는 Keeper 걸음의 결과다. Exact 걸음, 공식 클라이언트 one-shot, Fusion·vision 호출의 같은 실패는 표시를 남기지 않는다(`keeper_turn_driver.ml:1092`, `runtime_candidate_standing.ml:189-193`). 그 런타임은 확인됨·미확인에 덧붙이는 말로 보인다.
- 사용자 spend limit 400 은 지금 `Request_refused` 로 온다. 그래서 A5 가 들어오기 전에는 「확인됨 (옛 시각) · 요청 거절 HH:MM」으로 보인다. 확인된 시각이 오래되고 거절이 뒤에 쌓이는 것을 사람이 본다. A5 가 들어오면 이 거절은 `Every_request_refused` 로 남고 순서 1 의 계정 막힘이 된다.
- 계정 상태(서버가 같은 함수로 정해 계정 줄에 내보낸다):
  - 순서 1 의 사실이 있으면 계정은 막힘이다.
  - 아니면 런타임 하나라도 확인됨이면 확인됨이다. 줄 끝에 「막힘 n · 미룸 n」을 0 이 아닐 때만 붙인다.
  - 아니면 막힘 > 미룸 > 미확인 순서로, 그 상태인 런타임이 하나라도 있는 첫 상태다. 알려진 실패가 「미확인」 아래로 숨지 않는다.
  - 줄을 펼치면 런타임별 상태가 나온다.
  - 런타임이 없는 계정 줄은 `standing` 이 `null` 이다. 기록만 남은 scope 가 이렇다(`server_dashboard_runtime_resolved_json.ml:499-513`). 판정할 런타임이 없다.
- 경과 시간으로 상태를 바꾸지 않는다. 「확인됨 3시간 전」은 확인됨이고, 시각을 보고 판단하는 것은 사람이다.
- 서버 필드(A1):
  - `/api/v1/runtime/resolved` 의 런타임에 `standing` 을 더한다. `{ "state", "cause", "until", "until_by" }` 이다.
    - `state` 는 닫힌 합 `blocked_account | deferred | blocked | verified | unverified` 다. 위 표의 순서 1~5 다.
    - `cause` 는 막힘·미룸의 원인이다. 다른 상태에서는 `null` 이다. 값은 아래 원인 일곱에 `key_missing`(키 없음)을 더한 닫힌 합이다. 계정 사실이 여럿이면 키 없음 > 인증 > 결제 > 사용 창 > 모든 요청 거절 순서로 하나를 고른다. 제공사가 밝힌 원인을 MASC 가 미루어 안 원인보다 먼저 보인다.
    - 모든 요청 거절의 원인은 `request` 다. 제공사가 이유를 대지 않았으니 인증이나 결제로 바꿔 적지 않는다. 다른 상태의 `request` 는 덧붙이는 말이지만, 막힘(계정)의 `request` 는 「모든 요청 거절」로 적는다.
    - `until`·`until_by` 는 남은 쉼 가운데 가장 늦게 끝나는 것의 시각과 그 시각을 정한 쪽(`provider | masc`)이다. 미룸과 막힘(계정)에서만 값이 있고, 쉼이 없으면 `null` 이다. 디스패처도 쉼이 모두 끝나야 그 후보를 미루지 않는다.
  - `standing` 옆에 `account_fact_noted_at` 을 더한다. 계정을 막은 원인이 마지막으로 적힌 시각이다. 거절된 호출이나 창 소진을 찾은 usage-read 가 적는다. 계정 사실이 여럿이면 `cause` 가 고른 사실의 시각이라, 나중에 적힌 다른 사실이 옛 원인을 새것처럼 보이게 하지 않는다. 키 없음은 적은 호출이 없어 `null` 이다.
  - `/api/v1/runtime/accounts` 의 계정 줄에도 같은 함수로 정한 `standing` 을 더한다. 계정 상태는 같은 읽기 안에서 정한 런타임 상태로 정한다. 두 응답은 따로 읽으므로 `now` 가 다를 수 있다.
  - 근거도 더한다. `last_success`(`null` 또는 `{ "started_at", "at" }`)와 `last_failure`(`null` 또는 `{ "cause", "started_at", "at" }`)다. `last_failure` 는 원인과 상관없는 마지막 실패이고, 줄 끝에 덧붙이는 말에만 쓴다. 상태 3 은 이것이 아니라 실패 표시를 읽는다.
  - 근거 필드는 방송할지 견주는 standing 투영에서 뺀다. admission 수를 뺀 것과 같은 이유다(`server_dashboard_runtime_resolved_json.ml:627-630`). 넣으면 답마다 방송한다. `account_fact_noted_at` 도 뺀다. 넣으면 막힌 계정이 다시 거절할 때마다 방송한다. 그래서 「확인됨 HH:MM」과 막힘(계정)의 시각은 화면이 마지막으로 읽은 값이다.
  - 실패 원인은 닫힌 합이다. `rate | window | payment | credential | provider | connection | request`. 위 표의 원인 일곱이다.
  - 날짜 없는 결제·창 거절은 그 관측을 이미 쥔 `Runtime_quota_window` 에 둔다. 관측 하나가 두 사실을 말하고 끝이 서로 다르다. 쉼은 cap 에 끝나고 순서를 정한다. 계정이 거절했다는 사실은 답이 올 때까지 남고 화면만 읽는다(`Runtime_quota_window.read` 의 `unanswered`).
    - `Runtime_credential_refusal` 의 표에 더하지 않는다. 다음 시도가 그 표를 읽고 최소 요청을 먼저 보내므로(`Keeper_scope_probe`), 거기 두면 보이기만 할 사실이 부르는 방식을 바꾼다. 같은 거절을 두 저장소에 적게도 된다.
    - 날짜 있는 창이 적히면 지운다. 사용 창 칸도 이때 관측을 날짜 있는 창으로 바꾼다. 그 리셋 전에 온 날짜 없는 거절은 402 라도 그 창이 설명하므로 따로 남기지 않는다.
    - 답은 관측 시각까지의 거절을 지운다. 답보다 늦게 관측한 거절은 남는다. 최소 요청(`Keeper_scope_probe`)의 답은 그 요청을 보낸 시각까지의 거절을 지운다. 요청이 오가는 동안 온 거절은 남는다.
    - 뒤의 usage-read 가 여유를 찾으면 앞의 읽기가 말한 소진과, 그 쉼이 끝나기 전까지의 거절을 함께 거둔다. 충전한 계정이 다음 호출 전에 풀린다. 그 뒤의 거절은 남는다. 여유를 찾은 읽기가 바로 그 거절 때문에 나간 읽기일 수 있다. 소진을 말한 읽기가 없었어도 거절은 남는다. 사용 창에 여유가 있어도 크레딧이 없어 거절될 수 있다.
    - 여유는 `gate_coverage` 가 있는 출처만 말한다. 모델 묶음 하나라도 빠진 읽기는 여유도 소진도 말하지 않는다(`Groups_incomplete`). Codex 는 `gate_coverage` 가 없다. 거절 뒤에 읽은 Codex 의 날짜 없는 소진은 답이나 날짜 있는 창까지 남는다. Codex 프로토콜은 퍼센트나 리셋 시각으로 회복을 짐작하지 말라고 한다.
    - 늦게 적힌 거절도 자기 시각으로 판정한다. 이미 지운 시각까지의 거절은 다시 남지 않는다.
    - 거절과 usage-read 는 따로 둔다. 둘 다 남아 있으면 원인은 판정 함수의 순서(결제가 사용 창보다 먼저)를 따른다.
    - 인증 거절 표의 이유는 A5(Q1 의 (라))가 정한 닫힌 합 `Credential_rejected | Refused_without_reason | Every_request_refused` 그대로다. 「순서를 바꾸지 않는다」의 예외는 (라) 하나다(§5).
    - 인증 거절은 답이 오면 지운다. 운영자가 그 자리에 다시 로그인하고 클라이언트가 로그인을 확인해도 지운다. 거절당한 자격 증명을 로그인이 새것으로 바꾸기 때문이다. 결제·사용 창 거절과 제공사가 밝힌 리셋은 남는다. 로그인은 크레딧과 사용 창에 대해 아무것도 알려 주지 않는다. ACP 클라이언트는 어느 계정이 로그인했는지 알려 주지 않으므로 다음 답을 기다린다.
    - `Refused_without_reason` 은 계정 사실이 아니다. 화면의 막힘에 넣지 않고, 다음 시도가 최소 요청을 먼저 보내게만 한다.
  - 걸음 밖 호출(Fusion, vision 도구, `observe_http_error`, `runtime_exact_lane_backpressure.ml`, `exact_lane_slots.ml:291-297`, `server_lane_addon_sampling.ml:49-58`)은 `route` 가 아니라 `Runtime_candidate_standing.observation` 으로 같은 칸에 쓴다. A1 은 그 네 생성자(`Answered`, `Rate_limited`, `Hard_quota`, `Credential_refused`)도 같은 원인으로 옮긴다.
  - 자리는 런타임마다 이미 있는 관측 칸(`Runtime_candidate_backpressure.candidate`)이다. 이 칸은 지금도 429·실패 시도를 쥐고, 응답이 오면 지운다. 새 저장소를 만들지 않는다. Keeper 걸음은 공식 클라이언트에도 같은 곳에서 관측을 남긴다(`keeper_turn_driver.ml:1022-1032`).
  - 기존 기록에서 끌어내지 않는 이유: 런타임 metrics 장부는 턴의 결과를 그 턴에 답한 런타임(`executed_runtime_id`)에만 붙인다(`lib/model_inference_metrics/model_inference_metrics_entry.mli:177-210`). 걸음 중간에 거절된 런타임의 실패는 장부에 없다. 턴 receipt 는 시도마다 남지만 Keeper 마다 따로 있어, 읽을 때마다 전부 훑어야 한다.
  - 프로세스 메모리에 둔다. 재시작 뒤에는 둘 다 `null` 이고 화면은 「성공 기록 없음」이다. 지난 프로세스의 결과를 지금 결과로 보이지 않는다.
  - 이 값은 보이기만 한다. 디스패처는 읽지 않는다. 상태를 디스패처의 부류로 정의했으므로 둘은 같은 말을 한다(L1). A1 은 OCaml 부류 함수와 견주는 시험을 두고, R 층에서 디스패처가 같은 함수를 부른다(§7).
  - 분류가 틀리면 상태도 틀린 칸에 든다(§1.3). ACP 주간 한도와 JSON-RPC 오류 안의 429 는 A1 에서 원인을 찾는다. 응답에 typed 필드(코드·구조 필드)가 있으면 그것으로 고치고, 문장뿐이면 Q3 에 올린다.
- 지우는 것: `failed_attempt` 를 가용으로 세는 규칙, `credential_state` 가 없으면 가용으로 보는 규칙, 「가용」의 네 정의. 남는 정의는 이 표 하나다.
  - 네 정의(§1.5)는 화면에서 센 것이다. 코드에서는 대시보드와 TUI 의 함수 여럿이 쓸 수 있음을 스스로 정한다(아래 「판정의 증명」 끝). 모두 서버의 `standing` 을 읽게 바꾼다.

#### 판정의 증명

- 화면 상태를 디스패처와 따로 정의한 뒤 둘이 같다고 증명하지 않는다. 화면 상태를 디스패처가 후보에 매기는 부류에서 바로 정의한다.
  - 부류는 셋이다. `Not_demoted`, `Failed_without_rest`, `Told_to_rest`. Keeper 걸음은 이 순서로 후보를 놓는다(`runtime_candidate_standing.ml:13`, `:30-40`, `:62-68`).
  - 미룸은 `Told_to_rest`, 막힘(런타임)은 `Failed_without_rest` 다. 그래서 「화면이 미룸·막힘이면 디스패처가 미룬다」는 정의에서 바로 나온다.
- 이 저장소가 순수 상태기계를 증명하는 방식(`proofs/README.md`)을 따른다.
  - suite 는 `proofs/runtime_standing/` 이다. 뽑은 OCaml 은 `lib/runtime_standing_laws/runtime_standing_laws.{ml,mli}` 에 커밋한다.
  - 부르는 곳은 resolved·accounts 응답을 쓰는 `server_dashboard_runtime_resolved_json.ml` 의 `build_projection`(resolved), `build_accounts`(accounts), 깨우기 시각 `next_standing_change_at` 이다. R 층 뒤에는 `Runtime_candidate_standing.order` 도 부른다.
  - `proofs/verify.sh` 의 다섯 검사를 지킨다. 첫 검사는 `Admitted`·`admit`·`Axiom`·`Parameter`·`Conjecture` 를 막는다(`verify.sh:112`).
  - 새 suite 는 `verify.sh` 의 `SUITES`(`:61-75`)에 닫힌 정리 수와 같이 올린다. 올리지 않은 suite 는 검사를 받지 않는다.
  - CI `rocq-proofs.yml` 은 경로로 걸러 도는 검사이고 필수 검사가 아니다(`rocq-proofs.yml:6-8`). 그래서 A1·R PR 은 이 run 의 성공을 리뷰 근거로 남긴다.
- Rocq 에 두는 것:
  - 닫힌 타입. 실패 원인 일곱과 `key_missing`, 계정 사실의 이유, 상태 다섯, 부류 셋이다.
  - 관측 칸과 관측을 더하는 함수. 지금 `runtime_candidate_backpressure_state.ml` 의 `note_rate_limit`·`note_failed_attempt`·`clear_before_answered_attempt`·`observe`(읽을 때 Retry-After 가 지난 429 를 지움)가 하는 일이다.
    - 실패 표시는 남긴 Keeper(recorder)를 갖는다.
    - 칸의 실패는 지금처럼 `attempt_failure` 넷이다(`runtime_candidate_backpressure_state.ml:4-8`). 원인으로 옮기면 `Network_transient` 는 connection, 나머지 셋은 provider 다.
  - 부류 함수. 지금 `demotion_of_backpressure`·`failed_attempt_demotion`(`runtime_candidate_standing.ml:54-68`)이 하는 일이다. 걸음의 시작(`Fresh_walk_by` 인지)을 인자로 받는다.
  - 런타임 상태 함수, 계정 상태 함수, 다음 변화 시각 함수.
- OCaml 에 두는 것:
  - `Keeper_runtime_failure_route.route` 를 원인 일곱으로 옮기는 함수. 생성자를 모두 적는 `match` 라서 새 생성자는 컴파일러가 잡는다. route 는 제공사 코드와 같이 자주 바뀌므로 Rocq 로 옮기지 않는다.
  - 쉼이 끝나는 시각의 계산. 429 쉼은 `noted_at + rest_sec ~retry_after` 다(`keeper_turn_driver.ml:277-281`). OCaml 이 읽을 때마다 계산해 넘기고, Rocq 는 시각을 비교만 한다. scope 의 쉼은 `Runtime_quota_window.rest` 가 준다.
  - `stated_until`·`order_exact`·`split_exact`. 부르는 파일은 `keeper_turn_driver.ml`, `keeper_lane_cli_oneshot.ml`, `keeper_vision_tool.ml`, `exact_lane_walk.ml`, `runtime_exact_lane_backpressure.ml`, `server_workspace_memory_curator.ml` 이다. Exact 걸음은 실패 표시를 읽지 않는다(`runtime_candidate_standing.mli:76`). 이 RFC 는 그 규칙을 옮기지 않는다.
  - 시계 읽기, 프레임 읽기, scope 찾기.
- 시각과 recorder 는 타입 인자로 받는다.
  - 비교 함수와 같음 함수는 부르는 쪽이 넘긴다. 정리는 시각 비교가 전순서라고 가정한다. OCaml 쪽 비교는 `Float.compare` 로 만든다. `<` 는 NaN 에서 전순서가 아니다.
  - 선례는 반만 있다. `task_lifecycle` 은 `timestamp`·`actor` 를 타입 인자로, `same_actor` 를 함수 인자로 받고 닫힌 정리 검사를 지난다(`TaskLifecycleLaws.v:24`, `:137`, `:155`). 그러나 시각을 비교하지 않는다.
  - 비교가 전순서라는 가정은 Section 의 `Hypothesis` 로 둔다. `Hypothesis` 는 첫 검사가 막는 낱말이 아니다. Section 을 닫으면 정리의 전제가 되므로 닫힌 정리 검사도 지난다.
  - 시각을 `nat` 으로 모델링하지 않는다. 지금 suite 는 모두 `ExtrOcamlBasic` 만 쓰므로 `nat` 은 한 자리씩 센 수로 뽑힌다.
- 법칙. 판단을 바꾸는 것만 증명한다.
  - **L1 디스패처와 같은 말.** 계정 사실이 없을 때, 상태가 미룸이면 부류는 `Told_to_rest`, 막힘이면 `Failed_without_rest`, 확인됨·미확인이면 `Not_demoted` 다. 반대 방향도 성립한다. 기준은 그 표시를 남기지 않은 Keeper 의 걸음이다. 이 걸음은 `Every_mark_demotes` 와 같은 부류를 매긴다(`runtime_candidate_standing.ml:50-60`).
    - 정의에서 거의 바로 나온다. 값어치는 R 층 뒤에 디스패처와 화면이 같은 부류 함수를 부른다는 데 있다.
    - 막힘(계정)이면 부류는 셋 가운데 아무것이나 될 수 있다. 화면은 쉼이 남았으면 「다시 확인 HH:MM」으로 그것을 보인다. 인증 거절은 순서를 바꾸지 않는다(`runtime_credential_refusal.mli:11`). 날짜 없는 결제·창 거절은 cap 동안 scope 를 미룬다.
    - 실패를 마지막으로 남긴 Keeper 의 새 걸음(`Fresh_walk_by`)은 그 표시를 미루지 않는다(#38174, `runtime_candidate_standing.ml:54-60`). 칸에는 가장 최근 recorder 하나만 남는다(`runtime_candidate_backpressure_state.ml:49-53`). 화면은 펼친 곳에 그 Keeper 를 적는다.
    - Exact 걸음과 공식 클라이언트 one-shot(`keeper_lane_cli_oneshot.ml`, `order_exact`)은 실패 표시를 읽지 않으므로 L1 밖이다(`runtime_candidate_standing.mli:76`). 드라이버의 `One_shot_walk` 는 표시를 남기지 않지만 `Every_mark_demotes` 로 읽으므로 L1 안이다(`keeper_turn_driver.ml:1092`).
    - 응답의 시작 시각을 모르는 성공(`Answered { started_at = None }`)은 실패 표시를 지우지 않는다(`runtime_candidate_standing.ml:157-161`). Exact lane 의 답은 receipt 에 시작 시각이 없으면 이렇게 온다(`runtime_exact_lane_backpressure.ml:111-118`). 그래서 마지막 성공이 있어도 표시가 남으면 막힘이다. 디스패처도 그 후보를 미룬다.
    - A1 에서는 OCaml 디스패처가 아직 자기 칸 전이와 부류 함수를 쓴다. 그래서 A1 은 같은 입력에서 OCaml 쪽과 뽑은 쪽이 같은 칸과 부류를 내는지 OCaml 시험으로 견준다. R 층이 둘을 뽑은 모듈로 바꾸면 이 시험을 지운다.
  - **L2 칸의 뜻.** 관측을 시각 순서대로 더한 칸은 다음 정의와 같다. D4 표와 「지워진다」 문장이 칸의 실제 동작과 같은 말이라는 뜻이다.
    - 실패 표시는 가장 늦은 실패다. 단, 그 실패가 끝난 뒤 시작해 답한 시도가 있으면 없다.
    - 429 쉼도 같다. 읽는 시각에 Retry-After 가 지났으면 없다.
    - 같은 시각의 두 관측은 나중에 온 것이 남는다(`runtime_candidate_backpressure_state.ml:45`, `:51`). 정의도 같은 시각에는 나중에 온 것을 고른다.
    - 전제: 관측은 자기 시각 순서대로 칸에 온다. 오늘 코드는 시각을 읽고 양보 없이 같은 칸에 쓴다(`runtime_candidate_backpressure.ml:72-81`). 벽시계가 뒤로 가면 전제가 깨진다. 이 RFC 는 그 경우를 다루지 않는다.
  - **L3 다음 변화 시각.** 다음 변화 시각 함수는 남은 쉼의 끝 가운데 가장 이른 것을 준다. 지금과 그 시각 사이에서는 상태가 바뀌지 않는다. 쉼이 없으면 새 관측 없이는 상태가 바뀌지 않는다.
    - 지금 `next_standing_change_at` 은 Retry-After 없는 429 의 floor 끝을 놓친다. 지금은 `rate_limited` 가 성공까지 참이라 드러나지 않는다. A1 이 429 를 쉼 끝에 풀면(D5-4) 미룸이 화면에 남으므로, A1 은 이 함수를 L3 의 함수로 바꾼다.
  - **L4 우선과 시작.** 계정 사실이 있으면 런타임 관측과 상관없이 막힘(계정)이다. 계정 사실이 없고, 관측 칸이 비고, scope 쉼도 없으면 미확인이다. 재시작 직후가 보통 이렇다.
    - scope 쉼은 칸 밖(`Runtime_quota_window`)에 있다. 그래서 같은 scope 의 다른 런타임이 받은 날짜 있는 거절이나 usage-read 로, 칸이 빈 런타임도 미룸이 된다.
  - **L5 계정 집계.** 런타임이 하나 이상이고 계정 사실이 없을 때, 계정이 확인됨인 것은 확인됨인 런타임이 하나라도 있는 것과 같다. 확인됨이 없으면 계정은 막힘 > 미룸 > 미확인 순서로 그 상태인 런타임이 있는 첫 상태다. 같은 읽기 안에서만 성립한다.
- 증명이 하지 않는 것:
  - 원인을 잘못 분류하면 상태도 틀린다(§1.3). 분류는 A1 이 고친다.
  - OCaml 쪽 코드(route 옮기기, 쉼 끝 계산, 시계)는 증명 밖이다. 이 부분은 OCaml 시험이 본다.
- 왜 vitest 만으로 하지 않나:
  - 장점. 쓸 수 있음을 스스로 정하는 여러 곳이 하나로 모인다(아래). L2·L3 는 모든 순서와 시각에 대한 말이라 예시 시험으로는 덮지 못한다. 법칙을 적는 동안 D4 표가 디스패처와 어긋난 곳이 드러났다. 상태 3 이 읽던 칸과, 날짜 없는 창 소진이 두 상태로 갈리던 것이다.
  - 단점. 원인·상태·부류를 더하려면 Rocq 를 고치고 다시 뽑아야 한다. 한 번에 끝나던 변경이 두 걸음이 된다.
- 쓸 수 있음을 스스로 정하는 곳(`ce019b5dcdd`). B3·T1 이 서버의 `standing` 을 읽게 바꾸고 스스로 정하는 부분을 지운다.
  - 대시보드: `quotas-overview-model.ts:54-73`(`runtimeStanding`), `quotas-overview-model.ts:155`(`runtimeRecoveryAt`, `standing.until` 이 대신한다), `quota-scope-view.ts:552`(`runtimeBlockReason`), `quota-scope-view.ts:599`(`computeScopeUsability`), `quota-rest-groups.ts:242-246`(`isRestingRuntime`·`groupRestingRuntimes`), `runtime-liveness.ts:43`(`collectRuntimeLiveness`), `runtime-liveness.ts:59`(`runtimeIsAvailable`, `types.ts:1057` 이 부른다).
  - TUI: `runtime_store.ml:1562`(`standing_block_reason`), `runtime_store.ml:1622`(`account_usability`, 사용 창 숫자와 `cost_state` 로 정한다), `screen_runtime.ml:666`(`standing_override_for`).
    - Runtime 화면에는 더 있다. `screen_runtime.ml:393`(`runtime_quota_status`, 사용 창으로 런타임을 소진·쿨다운으로 정한다), `screen_runtime.ml:476`(`standing_restricts_readiness`), `screen_runtime.ml:537`(`active_quota_rest_cause`), `screen_runtime.ml:716`(`is_probe_effectively_ok`·`_failed`).
    - 읽기 쪽에도 있다. `wire_runtime.ml:1783`·`:1799`(`standing_restricts_readiness`·`standing_is_degraded`), `wire_runtime.ml:8498`(`is_payment_refused_cause`, cause 를 문자열로 가른다).

### D5 한도 세 갈래와 정확도

- 갈래와 사람이 할 일:

| 갈래 | 무엇 | 사람이 할 일 |
|---|---|---|
| 분당·동시성 | 429(Retry-After 있음·없음), ramp limit, Z.AI 동시성 429, Anthropic 분당 헤더 | 기다린다 |
| 사용 창 | 5시간·7일 같은 창, 창 소진 hard quota | 리셋을 기다린다 |
| 결제 | 402, spend cap 429, 사용자 spend limit 400, 크레딧·잔액 | 충전하거나 한도를 올린다 |

- 고치는 것 넷(운영자가 모두 골랐다):
  1. **Anthropic 응답 헤더를 읽는다(A2).** 스트리밍 경로의 있는 hook `?on_rate_limit_headers`(`http_client.mli:836`)를 Keeper 걸음에 잇는다. 값은 그 계정의 분당 갈래로 보인다(요청·입력 토큰·출력 토큰의 남은 양과 회복 시각). 창의 출처로 새 typed `source`(Anthropic 응답 헤더)를 둔다. 기록기는 보고마다 디스크에 쓰므로, 이 `source` 의 창은 사용량 기록에 쓰지 않고 프로세스 메모리에만 둔다. 창 길이 값으로 거르지 않는다. Codex 처럼 창 길이를 직접 밝히는 제공사가 있기 때문이다(`runtime_provider_usage_window.ml:280-291`).
  2. **사용자 spend limit 400 을 결제로 다룬다.** 이 응답에는 `error_code` 가 없다. 운영자가 §4 Q1 의 (라)를 골랐고(§6 4차), 이 층이 A5 다.
  3. **멈춘 사용률에 관측 시각을 붙인다(B4).** 창 값 옆에 관측 시각을 적는다. `resets_at < now` 인 창은 옛 % 대신 「리셋 뒤 관측 없음」을 적는다. 화면이 하는 일이고 서버는 바꾸지 않는다.
  4. **429 판정을 서버와 맞춘다(A1·B3).** 화면은 429 를 「성공할 때까지 가용 밖」으로 두지 않는다. D4 의 미룸으로 보이고, 끝나는 시각은 서버가 내는 값을 그대로 쓴다. 서버는 런타임마다 `standing.until` 과 `until_by` 를 낸다(D4). 같은 뜻의 옛 필드(`rate_limited`·`rate_limit_resets_at`)는 소비처(대시보드·TUI)를 같은 층에서 옮기고 지운다. ramp limit 은 `error_code` 로, Z.AI 동시성 429 는 이미 있는 typed 코드로 분당·동시성 갈래에 넣는다.

### D6 한도 탭 계정 줄

```
<제공사 (계정)>      확인됨 HH:MM   사용 창 5시간  p% 남음    리셋 HH:MM (n시간 뒤)    관측 HH:MM
<제공사 (계정)>      확인됨 HH:MM   사용 창 7일  p% 남음      리셋 HH:MM (n일 뒤)      관측 HH:MM · 요청 거절 HH:MM
<제공사 (계정)>      뒤로 밀림      분당 · HH:MM (m분 뒤) 까지 다른 후보 먼저           관측 HH:MM
RunPod Serverless   성공 기록 없음  결제 잔액 $x              worker 대기 i · 실행 r   선언됨 · lane 없음
```

- 줄에는 한도 하나, 그 시각, 관측 시각을 둔다. 한도 하나는 이 순서로 고른다.
  1. 지금 일을 막는 한도. D4 의 막힘·미룸 원인이 분당·동시성, 사용 창, 결제 가운데 하나일 때다. Codex 처럼 거절이 어느 창인지 밝히지 않으면 「사용 창 (어느 창인지 밝히지 않음)」으로 적는다. 원인이 키 없음·인증·제공사 오류·연결이면 한도가 아니므로 한도 대신 원인 이름을 적는다. 덧붙이는 말(지난 429, 요청 거절, 지난 창 소진)은 줄 끝에 둔다.
  2. 아니면 호출을 막는 사용 창(`role = Gates_model_calls`) 가운데 사용률이 가장 높은 창. 같으면 리셋이 먼저인 창이다. 호출을 막지 않는 창(`Counts_other_use`, `runtime_provider_usage_types.mli:40-43`)은 비교하지 않는다.
  3. 아니면 결제 갈래의 값(잔액·크레딧). 분모가 없는 잔액은 견주지 않고 그대로 보인다.
- 분당 갈래(Anthropic 응답 헤더 `source` 의 창과 429)는 1번일 때만 줄에 나온다. 분당 창과 5시간·7일 창은 % 를 나란히 견주지 않는다. 리셋까지의 길이가 달라서 같은 % 가 같은 뜻이 아니다.
- 펼치면 그 계정의 한도가 갈래별로 모두 나온다. 창마다 관측 시각과 리셋 시각을 적는다.
- lane 에 붙지 않은 계정에는 「선언됨 · lane 없음」 칩을 단다.
- 다계정 공식 클라이언트(Claude Code·Codex)는 제공사 한 줄로 접고 펼치면 계정별 줄이 나온다. 지금 화면의 묶음 규칙(`parseOfficialClient`)을 다시 쓴다.

### D7 사용량 탭은 실측만 보인다

- 남기는 것:
  - 토큰·비용 머리줄과 시간당 토큰 막대(지금 화면). 「1턴 평균 토큰」 카드는 이 머리줄에 합친다. 같은 장부의 값이 두 곳에 있던 중복을 없앤다.
  - 런타임별 토큰 목록(상위만, 나머지 접힘).
  - 토큰·비용은 지금처럼 24시간이다(`quotas-tab.ts:475-479`). 토큰 7일 보기는 요청마다 장부를 다시 읽어 느리고(옛 RFC §7), 이 RFC 는 그 속도를 바꾸지 않는다.
- 새로 넣는 것: 계정·창별 사용률 선(A3·B5).
  - 계정마다 창 하나에 선 하나를 그린다. 서로 다른 창을 평균 내지 않는다.
  - 서버의 사용량 기록 조회는 하루 마지막 한 점 대신 1시간 버킷마다 창별 마지막 값과 최고값을 준다. 조회 창은 기록이 받는 1·7·14일이다(`server_provider_usage_history.mli:37`). 상단 시간 창 선택은 이 셋에 맞춘다.
  - 바뀌는 응답을 읽는 곳은 넷이다. Pulse(`pulse-data.ts:718`)의 기록 읽기는 B6 이 런타임 카드와 함께 지운다. 요약 한 줄은 기록을 읽지 않는다. TUI(`lib/masc_tui/protocol/wire_runtime.mli:242-270`)는 A3 에서 새 응답에 맞춘다. Quotas 와 Efficiency 탭(`efficiency-tab.ts:658`)의 평균 차트와 `buildUsageHistoryChartData` 는 A3 에서 지운다. 새 응답에 맞춰 고친 뒤 다음 층에서 지우는 일을 하지 않는다.
  - 하루 투영 모듈은 재시작 복원도 맡는다(`server_provider_usage_history_projection.mli:59`). 복원은 두고 조회 투영만 바꾼다.
- 창마다 한 줄 예측을 붙인다. 계산식은 하나다.
  - 창 시작 = `resets_at` − 창 길이. 지금 속도 = 사용률 ÷ (관측 시각 − 창 시작).
  - 예상 소진 = 창 시작 + (관측 시각 − 창 시작) ÷ 사용률.
  - 예상 소진이 `resets_at` 보다 앞이면 「리셋 전에 소진 (예상 HH:MM)」, 아니면 「리셋이 먼저」다.
  - 창 길이를 모르는 창(제공사 라벨 창, 크레딧), 사용률이 0 인 창, `resets_at` 이 없는 창에는 적지 않는다. `resets_at < now` 인 창은 예측 대신 「리셋 뒤 관측 없음」(D5-3)을 적는다. 관측이 하나여도 계산된다.
- 지우는 것:
  - 「7일 최소 동시 가동 Keeper」 카드와 `quotas-capacity-model.ts`.
  - 사용량 이력 「평균 사용률·최고 사용률·일시 중지 수」 차트와 `buildUsageHistoryChartData`(A3). Efficiency 탭에는 B5 가 계정·창별 선을 같은 부품으로 넣는다.
- 지금 탭과 한도 탭은 시간 창 선택을 쓰지 않는다. 늘 「지금」이다.

### D8 지금 탭 펼침 기본값

```
지금 도는 것   턴 a · 받는 중 b · 도구 c · 응답 대기 d
  <계정> · 턴 n
    <모델>
      <Keeper>   받는 중   HH:MM (n초 전)
Exact lane run · 도는 것 r
  <lane>   <요청자>   HH:MM 시작 (n분 전)
Keeper       확인된 계정 없음 e
Exact lane   확인된 계정 없음 x

계정
  확인됨
    <제공사 (계정)>        확인됨 HH:MM   5시간 p% 남음
  막힘
    <제공사 (계정)>        인증 · HH:MM                     [계정 설정]
▸ 뒤로 밀림 n · 가장 빠른 끝 HH:MM (m분 뒤)
▸ 성공 기록 없음 u
▸ lane에 안 넣은 계정 v
```

- 펼침: 지금 도는 것(D2), 지금 도는 Exact lane run(D13), 확인됨인 계정, 막힘인 계정.
- 접힘: 뒤로 밀림(한 줄 요약과 가장 빠른 끝 시각), 성공 기록 없음, lane 에 안 넣은 계정. 한 묶음에 한 줄이다.
- 일하는 계정은 계정 묶음에서 따로 펼치지 않는다. 지금 도는 것의 계정 머리가 그 계정을 적는다.

### D9 RunPod

- 12-03 결정대로 켜기·끄기는 RunPod autoscale 에 맡긴다. masc 에 Pod 수명 코드를 넣지 않는다.
- 한도 탭의 RunPod 계정 줄에 셋을 보인다.
  - 잔액: 새 `usage-read` 모양 `runpod-balance` 가 `GET https://api.runpod.io/v2/billing/balance` 를 읽는다(§2 출처 3, Q2).
  - worker 대기·실행 수: 이미 있는 `healthcheck.url` 응답의 `workers{idle,running}` 을 읽는다(출처 4). 유료 worker 를 깨우지 않는 길이다.
  - 「선언됨 · lane 없음」 칩(D6). 서버 로그의 binding 경고만으로는 운영자가 알 수 없었다.
- 같은 호스트 규칙: 다섯 모양은 지금 가드를 그대로 둔다. `runpod-balance` 모양만 #56702 의 healthcheck 처럼 운영자가 적은 호스트를 받는다. 키에 `billing:read` scope 가 필요하다는 것을 설정 문서에 적는다.
- 시간당 지출(`GET /v2/account/limits`)은 넣지 않는다. URL 이 하나 더 필요하고, 조직 계정은 403 이다. 잔액으로 운영자의 질문(얼마 남았나)에 답한다.

### D10 Pulse

- Pulse 의 런타임 카드(「Available Runtimes」, 「Spend / 24h」, 「한도 소진 N」)를 지운다.
- 「Active Keepers」는 남긴다. 런타임이 아니라 Keeper 상태(실행 중·주의 필요·경로 휴식)를 세는 카드라 지금 탭과 정의가 겹치지 않는다.
- 그 자리에 지금 탭과 같은 데이터·같은 정의의 요약 한 줄을 둔다.

```
턴 열림 a · 쓸 수 있는 계정 k · 막힘 x · 24h 비용 $c     Quotas →
```

- 「쓸 수 있는 계정」은 D4 의 확인됨 계정 수다. 비용은 사용량 탭과 같은 출처(`/api/v1/runtime/metrics`)다.
- 구성원 세션은 「턴 열림」만 본다(D1).

### D11 시각과 신선도

- 모든 시각을 브라우저 시간대로 적고, 상대 시간을 같이 적는다(「10:50 (12분 뒤)」).
- UTC 를 표시 없이 적는 `formatUnixTime`·`formatIsoTime` 의 Quotas 사용처를 지운다.
- 드로어의 「관측 일수」는 UTC 날짜로 센다. 서버가 이력을 UTC 하루에 한 점씩 남기고, 조회 창도 UTC 자정에서 시작한다. 브라우저 날짜로 세면 서울에서는 서버의 이틀이 하루로 합쳐지고, 서쪽 시간대에서는 1일 창이 이틀로 보인다. A3 가 1시간 버킷을 주면 다시 정한다.
- 값 자리는 TUI 규칙(11-21)과 같이 쓴다. 모르는 값은 `—`, 읽기 실패는 `✕` 다. 모르는 값을 0 이나 가득 찬 막대로 그리지 않는다.
- 탭 머리에 읽은 시각을 적는다. 지금 탭은 응답 셋(turns, resolved, accounts)을 합쳐 그린다. Admin 세션은 run 목록(D13)까지 넷이다. 그 가운데 가장 오래된 시각을 적는다.
- 다시 읽기에 실패하면 옛 값을 보이되 「읽기 실패 · 마지막 성공 HH:MM」과 이유를 같이 적는다. 옛 값이 없으면 「읽기 실패 ✕」와 이유를 적는다. 이 줄은 alert 라서 상대 시간을 붙이지 않는다. 분마다 바뀌는 글자는 화면 낭독기가 분마다 다시 읽는다.

### D12 Exact lane 도 lane 으로 센다

- 코드 좌표는 `origin/main` `de99c4eea22` 에서 읽었다.
- Librarian·Verifier·큐레이터는 Keeper lane 이 아니라 Exact lane(`[runtime.exact_output_lanes.*]`, Lane Add-on 의 `[runtime.addon_exact_lanes.*]`)으로 부른다.
- 서버는 Exact lane 의 호출도 Keeper 와 같은 칸에 적는다.
  - CLI slot 의 답과 429 는 `exact_lane_slots.ml` 이 적는다.
  - HTTP slot 의 답은 `runtime_exact_lane_backpressure.ml` 이 적는다.
  - 그래서 런타임의 `standing` 에는 Librarian 의 호출 결과가 들어간다.
- 화면은 Exact lane 을 모른다. resolved 문서의 `lanes` 는 `[runtime.lanes]` 와 Keeper 배정이 만든 lane 만 싣는다(`server_dashboard_runtime_resolved_json.ml` 의 `dispatchable_lanes`). 그래서 둘이 틀린다.
  - Exact lane 만 쓰는 계정은 Librarian 이 계속 불러도 「lane에 안 넣은 계정」에 접힌다(D8).
  - D2 의 「확인된 계정 없음」은 Keeper 만 센다. Librarian lane 에 확인된 계정이 없어도 화면에 나오지 않는다.
- 서버는 resolved 문서에 `exact_lanes` 를 더한다.
  - 값은 둘 중 하나다. `{ "state": "read", "lanes": [...] }` 이거나 `{ "state": "unavailable", "reason": "..." }` 이다.
  - `lanes` 의 한 줄은 Exact 출력 레지스트리가 지금 받아들인 lane 하나다. built-in 과 Lane Add-on 을 모두 싣는다. 줄은 `{ "id", "runtime_ids" }` 다.
  - `runtime_ids` 는 lane 이 걷는 순서다. 받아들인 HTTP slot 다음에 CLI slot 이 온다.
  - slot id 는 런타임 id 와 같다(`runtime.ml` `exact_output_targets` 의 `target_ref = rt.id`). 런타임 binding 을 target 으로 쓰는 기본 길에서 그렇다. `AGENT_CORE_MODEL_CATALOG` 로 catalog 를 바꾸면 slot id 는 그 catalog 의 target id 라서 런타임과 맞지 않는다. 그때는 모든 Exact lane 이 「확인된 계정 없음」으로 세어진다. 이 결정은 기본 길만 다룬다.
  - 꺼진 lane(`enabled = false`)과 표가 없는 lane 은 싣지 않는다. 새 일을 받지 않기 때문이다. 받아들인 slot 이 하나도 없는 lane 은 빈 `runtime_ids` 로 싣는다.
  - 레지스트리를 읽지 못하면 `unavailable` 이다. 화면은 이것을 빈 목록으로 읽지 않는다. 「Exact lane 을 읽지 못했어요」와 이유를 적는다.
  - standing 비교(`Standing_comparison`)에는 넣지 않는다. lane 구성은 standing 이 아니다. 교체 중인 레지스트리는 잠시 `unavailable` 로 읽혀 바뀌지 않은 standing 을 방송하게 된다. 설정이 바뀌면 화면은 `Runtime_config` 사건으로 이 문서를 다시 읽는다.
- D8 의 「lane 에 든 계정」은 `lanes` 나 `exact_lanes` 의 `runtime_ids` 에 런타임이 하나라도 있는 계정이다. D6·D9 의 「lane 없음」 칩도 같은 정의를 쓴다.
- D2 의 Keeper 줄 아래에 한 줄을 둔다.

```
Exact lane  확인된 계정 없음 e
```

- e 는 `runtime_ids` 에 확인됨(D4) 계정의 런타임이 하나도 없는 Exact lane 수다. D2 의 Keeper 와 같은 정의다. 받아들인 slot 이 없는 lane 도 센다. 지금 부를 곳이 없기 때문이다.
- 1 이상일 때만 적고, 누르면 그 lane id 가 나온다. accounts 를 읽어야 세므로 Admin 만 본다. Keeper 줄과 같은 규칙이다.
- 대시보드가 `GET /api/v1/dashboard/standalone-lanes` 와 `GET /api/v1/lanes` 를 읽는 길은 받지 않는다.
  - 앞의 것은 built-in lane 만 싣고, 남은 run 을 모두 합쳐 읽는다. Add-on 의 Exact lane 은 뒤의 것에만 있다.
  - 지금 탭은 이미 여러 응답을 합친다(D11). lane 목록 하나를 위해 읽기를 둘 늘리면, 신선도 계산과 실패 처리도 같이 늘어난다.
- Exact lane 의 run 이 지금 도는지는 D13 이 정한다.

### D13 지금 도는 Exact lane run

- 코드 좌표는 `origin/main` `55391acbdb4` 에서 읽었다. A8a·A8b 가 병합된 뒤의 서술은 `c95ddcfab37` 에서 확인했다.
- D2 의 턴 목록 아래, Keeper·Exact lane 의 「확인된 계정 없음」 줄 위에 둔다. 펼쳐 둔다(D8).

```
Exact lane run · 도는 것 r
  더 오래된 run k
  <lane>   <요청자>   HH:MM 시작 (n분 전)
  런타임은 run 이 끝나면 적혀요
  세지 않는 것: Librarian Memory, 큐레이터, Candle 밖의 Add-on Exact 출력
```

- 「도는 run」은 저장소에 등록됐고 아직 끝나지 않은 run 이다. 지금 모델을 부르고 있다는 뜻은 아니다.
  - Candle 감정 run 은 Add-on 이 끝난 답(`Finished`)을 주기 전에 서버가 돌아가면 열린 채 다음 차례를 기다린다. 아직 `Pending` 인 답, 제출·읽기 RPC 실패, 맞지 않는 답이 그렇다(`server_candle_appraiser.ml`).
  - Goal 검증 run 은 서버가 다시 뜬 뒤 처음 요청의 `started_at` 으로 다시 등록된다(`goal_verifier_host.ml`). 그래서 시작 시각이 재시작보다 이를 수 있다.
- run 은 세 저장소에서 온다. run 목록이 이미 합쳐 읽는 저장소와 같다(`Retained_lane_runs`, `lib/retained_lane_runs.ml`).
  - Exact 출력 run(`Exact_lane_run_registry`): Librarian, HITL 자동 판정, Board attention, Candle 감정.
    - HITL 자동 판정 run 은 서버 안의 판정기가 적는다(`hitl_summary_worker.ml`). HITL Add-on 은 아직 선언만 있고 서버가 부르지 않는다(`addons/hitl-auto-judge/README.md`).
    - Candle 감정은 Add-on 의 Exact 출력으로 모델을 부른다. 서버가 그 호출을 감싸는 run 을 따로 적어서 여기 보인다(`server_candle_appraiser.ml`).
  - Task 검증 run(`Verification_run_registry`)과 Goal 검증 run(`Goal_verification_run_registry`).
- 이 묶음에 없는 호출이 둘 있다.
  - Librarian Memory 와 큐레이터는 run 을 남기지 않는다(`Lane_run_identity.keeps_run_records` 가 `false`). Librarian Memory 의 물음은 저장소를 거치지 않고 slot 을 부른다(`librarian/librarian_ask.ml`).
  - `[runtime.addon_exact_lanes.*]` 의 호출은 slot 관측만 만들고 run 을 등록하지 않는다(`lane_addon_exact.ml`). Candle 감정만 서버가 따로 run 을 적는다. 나머지를 같이 보이려면 그 run 을 적는 곳부터 정해야 한다. 이 결정은 그것을 다루지 않는다.
  - 그래서 「도는 것 r」은 run 을 남기는 것만 센 값이다. 묶음 끝에 세지 않는 것을 한 줄 적는다. r 이 0 일 때도 적는다. 0 이 틀릴 수 있는 때가 바로 그때다.
- A8a 전의 run 목록 `GET /api/v1/dashboard/exact-lane-runs` 는 상태로 거르지 못했다.
  - 받는 것은 `limit`·`before_started_at`·`before_run_id`·`lane`·`run_kind` 였다.
  - 최근 run 한 쪽을 읽어 도는 것만 고르면 오래 도는 run 이 쪽 밖으로 밀린다. 그러면 Librarian 이 도는데도 목록이 빈다.
- 서버는 run 목록에 `status=running` 을 받는다(A8a, #58245).
  - 받는 값은 `running` 하나다. 다른 값은 400 으로 거절한다.
  - 상태가 `Running` 인 run 만 고른다. 끝났지만 기록에 실패한 run(`Completion_persistence_failed`)은 고르지 않는다. 그 뒤 지금처럼 `lane`·`run_kind`·쪽 경계를 적용한다.
  - `total` 은 `status`·`run_kind`·`lane` 으로 거른 뒤의 수다. 쪽 경계(`before_started_at`·`before_run_id`)로는 줄이지 않는다. 그래서 같은 `total` 이 `status=running` 을 붙이면 도는 run 만 세고, 빼면 끝난 run 까지 센다.
  - `status` 가 없으면 응답은 지금과 같다. 정렬도 지금처럼 새 run 이 먼저다.
- 줄 하나는 도는 run 하나다.
  - lane 은 run 요약의 `lane` 이다. 검증 run 둘은 `lane` 이 같으므로 `run_kind` 로 Task 검증과 Goal 검증을 가려 적는다.
  - 요청자 칸은 run 종류마다 출처가 다르다. 요약의 `actor` 가 종류마다 다른 것을 담기 때문이다.

    | run | 요청자 칸 | 근거 |
    |---|---|---|
    | Librarian, HITL 자동 판정, Board attention | `actor`(Keeper 이름) | 세 생산자가 Keeper 이름을 `actor` 로 등록한다 |
    | Candle 감정 | `—` | `actor` 가 설치본 경로다(`server_candle_appraiser.ml`) |
    | Task 검증 | `task <subject_id>` | `actor` 는 검증 권한자(운영자 id 나 agent run id)다 |
    | Goal 검증 | `goal <subject_id>` | `actor` 는 늘 lane id `verifier` 다(`goal_verifier_host.ml`) |

  - 시각은 `started_at` 이다. 도는 동안 바뀌지 않으므로 「시작」이라고 적는다.
  - 줄은 시작 시각 순이다. 오래된 run 이 위에 있고, 새 run 은 아래에 붙는다.
- 쪽은 목록 최대값(200)으로 한 번 읽는다.
  - r 은 응답의 `total` 이다.
  - 서버는 새 run 부터 주므로, `has_more` 가 참이면 빠진 것은 가장 오래된 run 이다. 그래서 「더 오래된 run k」(k = `total` − `count`)를 묶음 맨 위에 적는다. `has_more` 가 거짓이면 이 줄은 없다.
- 런타임과 모델은 적지 않는다(운영자 결정, §6 6차).
  - 도는 동안 저장소의 run 에는 slot 이 없다. slot 은 run 이 끝날 때 `mark_completed`·`mark_completed_unmeasured` 가 `selected_slot`·`slot_observations` 로 함께 적는다.
  - 도는 동안의 slot 관측이 있는 곳은 run 종류마다 다르다.
    - Librarian, HITL 자동 판정, Board attention 은 그 run 을 부른 fiber 의 메모리(`Exact_lane_slot_capture`)에만 있다.
    - Candle 감정은 Add-on Exact 호출이 Add-on 저장소에 적고 서버가 다시 읽는다(`lane_addon_exact.ml`, `server_candle_appraiser.ml`).
    - 검증 run 은 도는 동안의 관측이 없다. 끝날 때 `evaluator_runtime` 만 남긴다.
  - 이것을 내보내는 일은 따로 정한다. §7 에는 아직 없다.
- 읽기:
  - D12 는 lane 목록 하나를 위해 읽기를 둘 늘리지 않았다. D13 은 읽기를 하나 늘린다. 도는 run 은 지금 탭이 읽는 다른 응답 어디에도 없어서, 늘리지 않으면 보일 수 없다.
  - 늘어난 읽기의 신선도와 실패 처리는 D11 을 그대로 따른다. 탭 머리의 읽은 시각에 run 목록도 들어간다. 다시 시도할 수 있는 실패면 옛 줄을 두고 묶음 머리에 「읽기 실패 · 마지막 성공 HH:MM」과 이유를 적는다. 옛 줄이 없거나, 다시 시도해도 같을 실패(decode 실패·400)면 옛 줄을 버리고 「읽기 실패 ✕」와 이유를 적는다(`use-running-lane-runs.ts` 의 `retainOnRetryableError`, `resource-cache.ts`).
  - 첫 읽기가 끝나기 전에는 「읽는 중」을 적는다. 도는 run 이 없으면 「도는 것 0」과 세지 않는 것 줄을 적는다. 0 과 읽지 못함을 섞지 않는다.
- run 목록은 Admin 만 읽는다(`exact_lane_run_permission = CanAdmin`). Admin 이 아닌 세션에는 이 묶음을 그리지 않는다. 「확인된 계정 없음」 줄과 같은 규칙이다.
- 다시 읽기:
  - 서버는 run 저장소가 바뀌면 `internal_agent_runs_changed` 를 방송한다(`server_runtime_bootstrap.ml`). 세 저장소 모두 run 을 등록할 때와 끝낼 때 알린다. 사건에는 저장소 이름(`exact_lane`·`verification`·`goal_verification`)만 있다.
  - 브라우저 스트림(`/api/v1/auth/events`)은 Workspace 사건을 이름 목록으로만 통과시킨다(`server_account_dashboard_bridge.ml` 의 `observer_event_visible_to`). A8b 전에는 이 이름이 목록에 없어서 대시보드가 이 사건을 받지 못했다.
  - TUI 도 같은 스트림을 듣고 이 사건의 처리기(`update_sse.ml` 의 `apply_internal_agent_runs_changed`)를 갖고 있다. 같은 거름 때문에 그 처리기는 A8b 전까지 불린 적이 없다. A8b 뒤에는 Admin TUI 도 이 사건으로 run 목록과 검증 대기열을 다시 읽는다. 세션 쿠키로 연 TUI 만 그렇다. TUI 는 로컬 세션 쿠키가 없으면 토큰(PAT)으로 연다(`cmd_executor.ml` 의 `load_disk_local_credential`). 거름의 `is_admin_session` 은 PAT 가 아닐 때만 참이라(`keeper_access.ml`), PAT 로 연 TUI 는 Admin 이어도 이 사건을 받지 못한다.
  - A8b(#58246)는 이 사건을 run 목록을 읽을 수 있는 세션(`CanAdmin`)에만 통과시킨다. 사건의 주제(`Workspace`)는 바꾸지 않는다.
  - 화면은 이 사건을 받으면 run 목록을 다시 읽는다. 사건이 몰리면 D2 의 턴 다시 읽기처럼 250ms 에 한 번으로 묶는다. 스트림이 다시 붙거나 다시 맞출 때도 다시 읽는다.

## 4. 열린 질문

- **Q1 사용자 spend limit 400 을 어떻게 알아보나.** 이 응답에는 `error_code` 가 없고, 같은 400 `invalid_request_error` 가 잘못된 요청에도 쓰인다. 헌법은 문자열·부분 문자열 비교로 다음 로직을 정하는 것을 금한다.
  - 경위: #49686 이 같은 400 을 다뤘다. 그때는 「문장으로만 구분되니 근본 해결은 설정(Console 한도 조정)」으로 정하고 12-01 에 닫았다. 같은 문제의 다른 문장(크레딧 부족 400)도 그 이슈에 적혀 있다.
  - 설정으로 닫아도, 같은 400 이 다시 오면 같은 일이 되풀이된다. 코드가 관측을 버리기 때문이다(§1.3). 화면이 그 런타임을 「쓸 수 있음」으로 보이니 운영자도 알아채지 못한다.
  - 후보와 판단(12-09, Opus 설계 판단, Anthropic 공식 문서 확인):
    - (가) 문서가 정한 메시지 머리를 경계에서 typed 값으로 바꾼다. **받지 않는다.** API reference 는 오류 `message` 에 「문구가 바뀔 수 있으니 맞춰 보지 말라」고 적는다(§2 출처 2). 머리도 셋(조직·workspace·크레딧 부족)이고, 다시 쓸 수 있는 시각도 문장에서 읽어야 한다. 이 저장소는 Z.AI(`backend_glm.ml:208-235`)와 Anthropic 429(`provider_wire_boundary.ml:256-273`) 모두 구조 필드만 읽는다.
    - (나) 설정만 고친다(#49686 의 선택). 관측을 버리는 결함이 남고, 다시 일어나도 아무도 모른다.
    - (다) Admin API 로 한도와 지출을 미리 읽는다. 설정한 한도는 `GET /v1/organizations/spend_limits` 가 주지만 early access 이고 Admin 키가 필요하다. 이달 지출은 Enterprise 조직만 읽는다. 크레딧 잔액 endpoint 는 찾지 못했다. 미리 견주면 숫자 gate 가 되므로, 쓴다면 거절 뒤 화면에 날짜를 붙이는 데까지다.
    - (라) **권하는 안.** 근거를 응답 문장이 아니라 두 요청의 관계에서 얻는다. 본문 요청과 경계 재전송이 모두 code 없는 400 이면, 같은 binding·자격 증명으로 MASC 가 정한 최소 요청(user 문장 하나, tools·system 없음)을 한 번 보낸다.
      - 최소 요청이 답하면 요청 내용 문제다. 지금처럼 다음 후보로 넘어간다.
      - 최소 요청도 같은 400 이면 typed 사실 `Every_request_refused` 를 그 scope 에 남긴다. 「잘못될 수 없는 요청도 거절됐다」는 사실이라 횟수 비교가 아니다.
      - 표시된 scope 에는 걸음이 본문 대신 최소 요청으로만 다가간다. 답하면 표시를 지우고 본문을 보낸다. 시계·cap·횟수가 없다.
      - 화면은 `Runtime_credential_refusal` 을 scope 거절 표로 넓혀 `Credential_rejected | Every_request_refused` 로 보인다. D4 의 순서 1(계정 막힘)에 든다. 제공사 문장과 request id 는 보이기만 한다.
      - 확인하지 못한 것: 거절된 400 이 과금되지 않는지, 없는 모델이 400 으로 오는지(그러면 최소 요청이 오판한다), 크레딧 부족 거절의 status. 세 가지 모두 공식 문서(§2 출처 1·2)에 없다(12-09 확인). 오류 표의 404 `not_found_error` 는 요청 URL 의 자원을 말하고, 크레딧과 가까운 항목은 402 `billing_error` 다.
  - **정함(12-09, 운영자): (라).** (라)는 디스패처 동작을 바꾸고 `Runtime_credential_refusal` 의 「순서를 바꾸지 않는다」 계약을 고친다. 구현은 A5 다(§7).
    - 시도의 마지막 오류가 이유 없는 거절(`InvalidRequest` 의 `Unknown_invalid_request`)이면, 그 시도는 scope 에 `Refused_without_reason` 만 적고 오류를 그대로 돌려준다. 경계 재전송이 있었다면 그 거절까지 지난 뒤다.
    - 최소 요청은 그 scope 의 다음 시도가 본문 앞에 보낸다. 실패한 시도에 왕복을 더하지 않으니 걸음은 바로 다음 후보로 간다. 취소가 그 시도의 실패 보고를 지우는 창도 생기지 않는다. 막힌 계정에 가는 요청 수는 같은 시도에서 보낼 때와 같다(첫 턴 본문 하나, 다음 턴부터 최소 요청 하나).
    - 없는 모델이 400 으로 오는 제공사에서는 같은 자격 증명의 다른 모델이 최소 요청에 답할 때 표시가 지워지고, 그 모델의 다음 시도에서 다시 선다. 이 왕복은 시도마다 최소 요청 하나다.
    - 최소 요청은 binding 의 출력 한도를 그대로 쓴다. 한도를 줄이면 thinking 설정과 부딪혀 거절될 수 있다. 그 거절도 이유 없는 400 으로 읽혀, 멀쩡한 scope 가 막힌다. 한 문장짜리 답은 한도보다 훨씬 먼저 끝난다.
    - 턴이 따로 정하는 thinking 설정은 최소 요청에 넣지 않는다. thinking 설정 때문에 거절된 턴은 요청 문제다. 최소 요청이 답하면 그렇게 판정된다.
  - **재개 시각 없는 결제 거절.** 공급자가 HTTP 402로 결제를 거절하면 기존 계정 관측을 공유한다. 유효한 재개 시각이 있으면 그 시각을 따른다. 시각이 없고 관측이 유효하면 그 계정의 다음 Keeper 시도에 최소 요청을 한 번 보낸다. 이유 없는 400 관측과 겹쳐도 한 번이다.
    - 다시 402를 받으면 본문 조립을 건너뛰고 새 응답과 재시도 정보를 원래 실패 처리 경로에 넘긴다. 다른 거절은 결제 거절을 확인해 주지 않는다. 답을 받으면 확인하던 관측만 지우고 같은 시도에서 본문을 보낸다. 이때 짧은 호출에도 과금될 수 있다.
    - 확인 응답에 유효한 대기 시간이 있거나 확인 도중 다른 시도가 같은 후보나 계정의 대기 시각을 기록하면 본문을 보내기 전에 K1을 다시 적용한다. 다른 계정에서 호출 가능한 후보는 계속 시도한다.
    - 구조화된 공급자 한도 거절이나 사용량 조회는 이 확인을 시작하지 않는다. 공급자 코덱에서 별도 원인으로 분류한 응답은 그 판정을 따른다. 판정에는 오류 문구를 쓰지 않는다.
  - A5 는 서버의 표와 디스패처만 바꾼다. 화면은 A1 의 `standing` 이 이 이유를 순서 1 로 읽을 때 보인다.
- **Q2 RunPod 잔액 API 와 키 scope.** 공식 문서(§2 출처 3)는 `GET /v2/billing/balance` 를 GraphQL `clientBalance` 의 대체로 적는다. RunPod docs 저장소의 이슈 #810 은 v2 에 잔액이 없다고 적어 엇갈린다(신뢰도 Medium). A4 를 시작하기 전에 운영자 키로 GET 한 번을 보내 응답 모양과 scope 를 확인한다. 이 GET 은 운영자 승인 뒤에 한다. 권한이 없으면 잔액 자리는 `✕` 와 「권한 없음」이다.
- **Q3 문장으로만 오는 다른 거절.** A1 에서 ACP 주간 한도나 JSON-RPC 안의 429 가 문장으로만 온다고 확인되면 여기에 적고, Q1 과 같은 방식으로 정한다.

## 5. 바뀌지 않는 것

- 후보의 순서는 그대로다. Q1의 이유 없는 거절과 재개 시각 없는 결제 거절은 같은 계정에서 최소 요청으로 확인한다. 이미 관측한 거절이 반복되면 턴의 요청을 보내지 않는다. R 층은 같은 입력에 같은 순서를 내는 규칙을 증명된 함수로 옮긴다.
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

4차(Q1):
- 사용자 spend limit 400 은 (라)로 알아본다. 디스패처가 표시된 scope 에 최소 요청을 먼저 보내는 것을 받아들인다.

5차(12-10):
- Librarian 같은 Exact lane 도 lane 으로 센다(D12). 운영자가 「진행」으로 받았다.
- 지금 탭 맨 위는 도는 턴 목록이다. 줄마다 Keeper, 계정, 모델이 있다(D2). 계정별 일함 수(옛 D3)는 이 목록으로 대신한다. 모델은 처음 판에 요청한 모델을 적는다. 운영자가 「바로 시작」으로 받았다.
- 도는 턴 목록은 계정 → 모델 → Keeper 순으로 묶는다. 운영자가 요청 위계로도 보고 싶다고 했다. 위 항목의 「줄마다 Keeper, 계정, 모델」은 이 결정으로 「줄마다 Keeper, 활동, 시각」이 되고 계정과 모델은 머리로 올라간다(D2).

6차(12-10):
- 지금 도는 Exact lane run 은 lane·요청자·시작 시각만 먼저 보인다(D13). 운영자가 「먼저 lane·요청자·시간만」으로 골랐다. 도는 동안의 런타임·모델은 뒤에 따로 정한다.

이 RFC 가 위 답에서 끌어낸 것(운영자 검토 대상):
- 「쉬는 중」이라 부르지 않는다. 서버는 쉬는 런타임을 빼지 않고 뒤로 미룰 뿐이라 사실과 다르다. 화면에는 「뒤로 밀림」으로 적는다.
- 계정 단위 사실(키 없음·인증 거절·날짜 없는 결제·창 거절)은 런타임의 마지막 결과보다 먼저 막힘으로 판정한다.
- 429·요청 거절·리셋이 지난 창 소진은 상태를 「막힘」으로 바꾸지 않는다. 미룸이 끝나면 덧붙이는 말로만 보인다. 미룸이 끝난 뒤에는 서버도 이것들을 나중 턴의 근거로 쓰지 않는다.
- admission 슬롯 표시와 서버 필드는 지운다. 런타임 일함을 턴 미리보기로 세기로 한 1차 답의 결과다.
- RunPod 시간당 지출은 넣지 않는다.
- Candle 감정 run 의 요청자 칸은 `—` 로 둔다(D13). 서버는 그 run 의 `actor` 에 설치본 경로(`base_path`)를 등록한다(`server_candle_appraiser.ml`). 경로는 요청자가 아니고, 그 run 에는 요청자를 적는 칸이 따로 없다.
- Exact lane run 의 요청자 칸에 검증 run 은 대상(task·goal id)을 적는다(D13). 6차에서 고른 「요청자」와 다르다. Task 검증 run 은 `producer` 를 들고 있지만 목록 요약에 싣지 않고, Goal 검증 run 은 요청자를 들지 않는다.

## 7. 층

- 이 목록은 계획이다. 병합된 층의 PR 번호와 실제 병합 순서는 D13 의 층(A8·B3d)에만 적었다(12-10). 다른 층의 병합 상태는 이 목록이 따라가지 않는다.

L0 — 이 RFC(`main` 에서 따로, 먼저 병합):
- 옛 RFC runtime-and-infra-screens-lead-with-counts-and-spend 에서 D4 와 D4 를 전제한 글을 지운다. 이 RFC 를 `related` 에 더한다.

stack 1 — 서버 필드가 필요 없는 화면(`main` 에서):
1. B1 조치를 옮긴다. Account 「제공자 계정」 탭과 Settings 「제공자」 섹션(D1).
2. B2 Quotas 를 탭 셋으로 나누고 경로를 단다. `quotas-tab.ts` 를 탭 경계로 나눈다(D1·D11).

stack 2 — 지금 탭(stack 1 병합 뒤 `main` 에서):
1. A1 Rocq suite `runtime_standing` 과 뽑은 모듈을 더한다(D4 「판정의 증명」, 법칙 L1~L5).
   - 그 함수로 정한 `standing` 을 resolved 응답과 accounts 응답에 더한다.
   - 근거 필드 `last_success`, `last_failure` 를 더하고 옛 필드를 옮긴다(D4·D5-4).
   - suite 를 `verify.sh` 의 `SUITES` 에 올린다. `next_standing_change_at` 을 L3 의 함수로 바꾼다.
   - OCaml 쪽 칸 전이·부류 함수와 뽑은 것이 같은 입력에 같은 칸과 부류를 내는지 시험으로 견준다(L1).
   - Exact lane 의 답과 lane add-on 표본이 scope 거절 표를 지우게 한다.
   - ACP 주간 한도와 JSON-RPC 안의 429 원인을 찾는다.
2. A6 resolved 문서에 `exact_lanes` 를 더한다(D12). 다른 층과 쌓지 않고 `main` 에서 혼자 연다. 레지스트리를 읽지 못한 경우, 꺼진 lane, Add-on lane, slot 이 없는 lane 을 OCaml 시험으로 본다.
3. A7 Keeper 턴 미리보기 JSON 에 `runtime_id`(문자열 또는 null)를 더한다(D2). 다른 층과 쌓지 않고 `main` 에서 혼자 연다.
4. A8 지금 도는 run 읽기(D13). 다른 층과 쌓지 않고 `main` 에서 PR 둘로 열었다. 둘은 서로 기대지 않는다. A8a 는 #58245, A8b 는 #58246 으로 병합됐다.
   - A8a run 목록이 `status=running` 을 받는다. 거름이 쪽 경계보다 먼저 도는지, 다른 거름과 겹치는지, 기록에 실패한 완료를 빼는지 OCaml 시험으로 본다.
   - A8b 브라우저 스트림이 `internal_agent_runs_changed` 를 `CanAdmin` 세션에 통과시킨다. 부트스트랩이 run 저장소 셋에 거는 방송을 이름 있는 함수로 꺼낸다. 시험은 그 함수를 걸고 실제 `register_running` 으로 사건을 일으킨다. 그리고 Admin·Member 세션으로 `/api/v1/auth/events` 를 열어 Admin 만 받는지, 다시 붙은 뒤에도 같은지 본다.
5. B3 지금 탭(D2·D3·D4·D8·D12·D13). A1 이 병합된 뒤 `main` 에서 나눠 연다. native stack 은 맨 위 PR 로만 병합하므로(헌법 `<merge>`), 화면 작업이 A1 의 병합을 붙잡지 않게 한다.
   - B3a 쓸 수 있음(D4, D8 의 상태별 묶음, D2 의 「확인된 계정 없음」). 상태는 서버의 `standing` 을 그리고, 대시보드에서 쓸 수 있음을 스스로 정하는 함수(D4 「판정의 증명」 끝)에서 그 부분을 지운다. 지금 탭 밖의 호출처(Lanes, 계정 서랍, 한도 탭, Pulse)도 같은 층에서 `standing` 을 읽는다. 「Keeper N/M 가동」(`computeFleetReadiness`)과 쉬는 런타임 묶음(`groupRestingRuntimes`)이 지울 함수를 부르므로, 그 자리를 채우는 D2·D8 의 두 부분도 이 층에 둔다. 옮긴 뒤 다음 층에서 지우는 일을 하지 않는다.
   - B3c Exact lane(D12). A6 과 B3a 가 병합된 뒤 `main` 에서 연다. 지금 탭의 「lane 에 든 계정」과 Keeper 줄 아래 한 줄을 `exact_lanes` 로 고친다.
   - B3b 일함(D2 의 도는 턴 목록, D3). A7 이 병합된 뒤 `main` 에서 연다. admission 슬롯 표시와 서버 필드를 지우고, 옛 RFC 의 D3 와 그 참조(`server_dashboard_admission_pools.mli:2`, `test/test_provider_usage_windows.ml:173`)를 같이 지운다.
   - B3d 지금 도는 Exact lane run(D13, #58251). 지금 탭에 run 묶음을 더하고, `internal_agent_runs_changed` 를 받으면 run 목록을 다시 읽는다.
     - 계획은 A8a·A8b 가 둘 다 병합된 뒤 여는 것이었다. 실제로는 A8a 병합 뒤 열었고, A8b 보다 24분 먼저 병합됐다.
     - 그 24분 동안 지금 탭은 run 사건으로 다시 읽지 못했다. 탭을 다시 열거나 새로고침, reconnect, resync 때만 run 목록을 읽었다. 틀린 줄은 나오지 않았다. A8b 가 병합되며 이 틈은 닫혔다.
6. T1 TUI 가 `standing` 을 읽고, 쓸 수 있음을 스스로 정하는 곳(D4 「판정의 증명」 끝의 TUI 목록)에서 그 부분을 지운다. 계정 쪽과 런타임 쪽을 PR 둘로 나눈다.
   - T1a 계정. Quotas & Credits 탭과 Pulse 가 `/runtime/accounts` 의 계정별 `standing` 을 읽는다(`standing_block_reason`·`account_usability`).
   - T1b 런타임. Runtime 화면의 런타임 줄, 레인 칸과 도달 수, probe 수, 쉬는 런타임 카드가 `/runtime/resolved` 의 런타임별 `standing` 을 읽는다(`standing_override_for` 와 Runtime 화면·읽기 쪽 목록). `standing` 을 읽지 못한 런타임은 쓸 수 있다고 그리지 않는다.
7. B6 Pulse 요약 한 줄(D10). 런타임 카드와 그 카드가 쓰던 사용량 기록 읽기를 지운다.

R — 디스패처가 같은 함수를 부른다(A1 병합 뒤 `main` 에서, 다른 stack 과 따로):
- `Runtime_candidate_standing.order` 의 부류 함수(`demotion_of_backpressure`)와 칸 전이(`Runtime_candidate_backpressure_state`)를 뽑은 모듈의 것으로 바꾼다. 부류 셋과 그 순서(`in_demotion_order`)는 그대로다.
- `stated_until`·`order_exact`·`split_exact` 는 바꾸지 않는다.
- A1 의 견주는 시험이 통과한 상태에서 바꾸고, 바꾼 뒤 그 시험을 지운다. 규칙은 바꾸지 않는다(§5).

stack 3 — 한도 탭(A1 병합 뒤 `main` 에서. B4 가 A1 의 필드를 읽는다):
1. A2 Anthropic 응답 헤더를 분당 갈래로 잇는다(D5-1).
2. A4 `usage-read` 모양 `runpod-balance` 와 healthcheck worker 수(D9). Q2 확인 뒤.
3. B4 한도 탭(D5-3·D6·D9 화면). 둘로 나눈다(12-11).
   - B4a 리셋이 지난 창의 값을 지우고 창마다 관측 시각을 단다(D5-3). 서버 필드가 필요 없어 A2 보다 먼저 `main` 에서 연다. 한도 탭은 리셋이 지난 `%` 창을 이미 「리셋 경과 · 대기」로 적었고, 계정 서랍과 달러·잔액 창은 옛 값을 그대로 적었다.
   - B4b 줄마다 가장 빠듯한 한도 하나(D6)와 RunPod 줄(D9). A2·A4 가 병합된 뒤 연다.

stack 4 — 사용량 탭(stack 2 병합 뒤 `main` 에서. B6 이 Pulse 의 「한도 소진」 카드를 먼저 지운다):
1. A3 사용량 기록 조회가 1시간 버킷을 준다. TUI 를 같은 층에서 고치고 Quotas·Efficiency 의 평균 차트를 지운다(D7).
2. B5 사용량 탭과 Efficiency 탭의 계정·창별 선(D7). 추정 카드와 capacity model 을 지운다.

- A5 사용자 spend limit 400(D5-2, Q1 의 (라))은 `main` 에서 따로 쌓는다. A5 가 `Runtime_credential_refusal` 의 이유를 닫힌 합으로 먼저 바꾸므로, A1 은 그 합에 생성자를 더한다.
- 화면 층은 자기가 읽는 서버 필드를 만드는 층 위에만 쌓는다. 필드가 없는 응답은 decode 실패로 다룬다. 없는 필드를 「미확인」으로 읽는 호환 코드는 만들지 않는다.
- 옛 RFC 를 지우는 일은 B3 병합 뒤 따로 한다. 지금 지우지 않는 이유는 둘이다. 옛 D3(admission 슬롯)가 아직 코드에 있고 B3 이 지운다. 그리고 옛 RFC 를 가리키는 곳이 여덟 곳 있다. 둘(`server_dashboard_admission_pools.mli`, `test/test_provider_usage_windows.ml`)은 B3 이 지운다. 남는 여섯(`dashboard/src/workspaces/infra/` 넷, `quotas-tokens-model.ts`, RFC a-lane-call-is-sized-by-its-price-step-and-its-spend-is-kept)을 옛 RFC 를 지울 때 같이 고치고, 옛 RFC §7 「남은 것」을 이슈로 옮길지 운영자에게 묻는다.

검증:
- OCaml: PR 의 `type-check` 가 타입을 본다. 바뀐 시험 suite 는 `test.yml` 을 dispatch 해 돌린다.
- 증명: `proofs/verify.sh` 의 다섯 검사. CI 는 `rocq-proofs.yml` 이다(필수 검사가 아니라 run 결과를 리뷰 근거로 남긴다). 4상태 판정, 계정 집계, 다음 변화 시각은 법칙 L1~L5 로 본다. 뽑은 함수를 부르는 OCaml(응답 JSON, route 옮기기, 쉼 끝 계산)은 OCaml 시험으로 본다.
- 대시보드: `npx tsc --noEmit` 과 바뀐 파일의 vitest. 가장 빠듯한 한도 고르기와 예측 한 줄을 순수 함수로 두고 시험한다. 4상태는 서버 값을 그리기만 하므로 판정 시험을 두지 않는다. 문구·배치 스냅숏 시험은 쓰지 않는다.
- 화면: 층마다 값을 가린 fixture 응답으로 화면을 띄워 스크린숏을 찍는다. 같은 fixture 의 turns 응답과 지금 탭 숫자가 같은지 견준다. 운영 설치본 화면은 PR 에 올리지 않는다. 증거는 PR 본문과 CI 산출물에 둔다.
