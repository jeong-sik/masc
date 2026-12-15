---
rfc: "the-ledger-keeps-what-a-gateway-says-a-request-spent"
title: "게이트웨이가 알려 준 요청별 사용액을 장부에 남긴다"
status: Draft
created: 2026-12-15
updated: 2026-12-15
author: vincent
related: []
---

# 게이트웨이가 알려 준 요청별 사용액을 장부에 남긴다

## 문제

구독형 게이트웨이를 쓰면 요청 비용이 `0`이다. 장부만 보면 Keeper가 한도를 얼마나 썼는지 알 수 없다.

OpenCode는 응답마다 얼마를 썼는지 알려 준다. masc는 이 값을 읽지 않고 버린다.

```json
"usage": {
  "prompt_tokens": 37,
  "completion_tokens": 16,
  "cost": 0,
  "opencode": {
    "billing_source": "go-plus",
    "list_cost": 3.03e-05,
    "allowance": 3.636e-05,
    "tokens": { "input": 37, "output": 16, "reasoning": 13, "cache_read": 0, "cache_write_5m": 0, "cache_write_1h": 0 }
  }
}
```

위 값은 2026-12-15에 `https://opencode.ai/zen/go/v1/chat/completions`로 스트리밍 요청 한 번을 보내 받은 마지막 `usage`다(토큰 필드 일부는 줄였다). 필드의 뜻은 [Inference API 문서](https://opencode.ai/docs/console/api/inference/)를 따른다.

| 필드 | 뜻 |
|---|---|
| `cost` | 잔액에서 빠진 달러. 무료 모델과 한도 안의 Go 사용은 `0`. 가격이 없는 모델에는 필드가 없다 |
| `opencode.billing_source` | `free`, `balance`, `go`, `go-plus`, `byok` 가운데 하나 |
| `opencode.list_cost` | 모델 정가로 센 달러 |
| `opencode.allowance` | Go 전용. 이 요청이 월 한도에서 차지한 달러 |
| `opencode.estimated` | 내 API 키(BYOK)를 쓸 때만. `cost`가 추정치라는 표시 |

OpenCode Go의 한도 조회(`usage-read`, #59685)는 계정 전체의 퍼센트만 준다. 어느 Keeper, 어느 모델이 썼는지는 응답에만 있다. 응답을 버리면 다시 구할 수 없다. 원문 응답을 남기는 `wire_capture`는 진단용 스위치다. 장부는 요청별 값을 보존 기간(`maintenance.jsonl_retention_days`, 30일) 동안 남긴다.

## 하지 않는 것

- 이 값으로 요청을 막거나, 순서를 바꾸거나, provider를 고르지 않는다. 기록만 한다.
- 값이 없을 때 카탈로그 가격으로 계산해 채우지 않는다. 없으면 `null`이다.
- 기존 `cost_usd`의 뜻과 합산 방식을 바꾸지 않는다.
- Keeper 턴이 아닌 호출은 다루지 않는다. 장부에 행을 쓰는 호출은 Keeper 턴뿐이다.
- Anthropic 형식 경로와 Responses API 경로(`backend_openai_responses.ml`)는 다루지 않는다. `config/runtime.toml`의 OpenCode Go는 `openai-compatible-http`이고, 요청은 `Openai_chat`·`Glm_chat` 코덱을 지난다.
- BYOK 추정 표시(`opencode.estimated`)는 남기지 않는다. masc는 BYOK 키를 설정하지 않았고, 실측에도 없었다.

## 확인한 것

masc는 `https://opencode.ai/zen/go/v1`을 호출한다. 문서는 `/inference` 경로를 설명한다. masc가 쓰는 경로가 문서의 값을 주는지 실제 요청으로 확인했다.

- 모델 `deepseek-v4.1-flash`, `stream: true`, `stream_options.include_usage: true`, `reasoning_effort: low`, `max_tokens: 32`. Go 한도를 쓰는 요청이었다.
- 마지막 `usage`에 `opencode.billing_source`(`go-plus`), `list_cost`, `allowance`, `tokens`가 모두 왔다. `cost`는 `0`이었다.
- `usage`가 `finish_reason: "stop"` 청크에 같이 실려 왔다. `choices`가 비지 않았다. 스트림 파서(`openai_stream.ml`)는 stop과 같은 청크의 usage도 내보내므로 이 모양을 받는다. 새 필드도 같은 길로 실어야 한다.
- `billing_source`가 `go-plus`인 요청에도 `allowance`가 왔다.
- `allowance`(3.636e-05)가 `list_cost`(3.03e-05)보다 컸다. 비율이 1.2다. 요청 한 번의 값이라 늘 1.2인지는 모른다. `list_cost`를 `allowance` 대신 쓸 수 없으므로 둘 다 남긴다.
- `list_cost`는 카탈로그 정가(`packages/agent_core/models.toml`, 입력 $0.30·출력 $1.20 per M)로 37×0.30 + 16×1.20 = 30.3µ$와 맞는다. 이 정가는 피크 요금이다. 시간대에 따라 비율이 달라지는지는 모른다. `output` 16에는 `reasoning` 13이 들어 있다.
- 응답 헤더에는 한도 정보가 없었다. 사용량 헤더에 기댈 수 없다.

모델이 하나, 요청이 한 번이다. 비스트리밍 응답과 캐시 토큰이 있는 요청의 모양은 확인하지 못했다. 구현할 때 비스트리밍 파서 시험으로 따로 고정한다.

## 설계

### 1. 원문 값을 telemetry에 싣는다

캐시 토큰은 파서가 원문 값을 `inference_telemetry.reported_cache_usage`에 따로 담는다. 같은 방식을 쓴다. `api_usage`는 바꾸지 않는다.

```ocaml
type reported_gateway_spend =
  { billing_source : string option
  ; list_cost_usd : float option
  ; allowance_usd : float option
  }
```

`reported_gateway_spend`는 `types.ml`에서 `delta_usage`보다 앞에 정의한다. `delta_usage`가 이 타입을 담기 때문이다.

`billing_source`는 변이가 아니라 게이트웨이가 보낸 글자 그대로 둔다. 코어에는 이 값으로 갈래를 나누는 곳이 없고, 읽는 쪽도 글자마다 세기만 한다. 변이로 두면 `Free`·`Go` 같은 OpenCode 어휘가 코어 타입에 들어가고, 알려진 글자와 `Unrecognized`를 구분하는 상태가 하나 더 생긴다. 어느 글자가 무슨 뜻인지는 읽는 쪽(대시보드, Lane Add-on)이 정한다.

- `usage.opencode` 객체가 없거나, 있어도 인식한 필드가 하나도 없으면 값 전체가 `None`이다. 필드가 모두 `None`인 레코드는 만들지 않는다.
- 음수, 무한대, 숫자가 아닌 값은 그 필드만 `None`이다. 지금 `cost`를 읽는 규칙과 같다.
- `billing_source`는 게이트웨이가 보낸 글자다(관측한 값은 `go-plus`이고, OpenCode 문서는 `free`, `balance`, `go`, `byok`도 적는다). 공백뿐인 글자는 값이 없는 것으로 읽고, 앞뒤 공백은 지우지 않는다.

### 2. 스트림과 비스트림 둘 다 읽는다

Keeper 턴은 스트림 경로(`complete_stream_serialized`)와 비스트림 경로(`complete_serialized`)를 둘 다 쓴다. 스트림에서 값은 `stream_options.include_usage`로 받은 usage에 있다. masc는 `Openai_chat`·`Glm_chat` 코덱에 이 옵션을 이미 넣는다. 값은 두 모양으로 올 수 있다. 실측은 `finish_reason: "stop"` 청크에 usage가 같이 실려 왔다. 표준 모양은 `choices`가 빈 마지막 청크다. 스트림 파서(`openai_stream.ml`)는 둘 다 usage를 내보낸다. 새 값도 같은 길로 가야 한다.

| 경로 | 파일 |
|---|---|
| 비스트림 파서 | `packages/agent_core/lib/llm_provider/backend_openai_parse.ml` |
| 스트림 청크 | `openai_wire.ml`, `types.ml`의 `delta_usage` |
| 스트림 합치기 | `complete_stream_state.ml`의 `overlay_delta_usage` |
| 스트림 마무리 | `complete_stream_state.ml` |

스트림 값은 `delta_usage`에 새 필드 `gateway_spend : reported_gateway_spend option`으로 싣는다. `reasoning_tokens`와 `cache_write_lifetime`이 같은 길(`delta_usage` → telemetry)로 가는 선례다. `complete_stream.ml`의 참조 셀(`stream_upstream_provider`)은 usage가 아닌 청크 정보를 모으는 길이라 고르지 않는다. 길이 둘이 되기 때문이다.

- `overlay_delta_usage`의 "모든 필드가 `None`이면 current를 돌려준다" 검사에 새 필드를 넣는다. 안 넣으면 gateway 값만 담은 delta가 버려지고 컴파일러가 잡지 못한다.
- 합칠 때는 레코드째 고른다. 새 값이 있으면 새 값이고, 없으면 이전 값이다. 게이트웨이는 값을 usage와 함께 한 번 보낸다.
- `delta_usage` 레코드 리터럴은 여러 파일에 흩어져 있다(`anthropic_stream.ml`, `ollama_stream.ml`, `responses_stream.ml`, `keeper_acp_runtime.ml`, 시험 여럿). 모두 `gateway_spend = None`을 적는다. 빠진 곳은 컴파일러가 잡는다.

### 3. 요청 하나를 나타내는 행에만 적는다

Agent Core 응답 하나는 usage 토큰이 있으면 `Raw_observation Per_request` 행 하나가 된다. usage가 없거나 토큰이 모두 0이면 `Usage_scope_unavailable` 행이 되고, 이 행의 gateway 값은 `null`이다. 필드는 `Raw_observation Per_request` 행에만 넣는다.

- `gateway_billing_source`
- `gateway_list_cost_usd`
- `gateway_allowance_usd`

`Resolved_delta`와 `Resolved_attempt_delta` 행은 `null`이다.

- `Resolved_delta`는 한 턴의 합계다. 여러 요청을 더한 값이라 요청 하나의 `billing_source`를 가질 수 없다.
- `Resolved_attempt_delta`는 읽기 하나의 스펜드다. 같은 읽기가 `Raw_observation Per_request` 행에도 있다. 두 행에 `allowance`를 다 넣으면 합할 때 두 번 더해진다.

구현에서 조건은 `Raw_observation Per_request`로 쓴다. `Raw_observation _`로 쓰면 `Usage_scope_unavailable` 행에도 값이 들어간다.

장부에는 지금 요청별 사실(`response_id`, 캐시 토큰, `cache_write_lifetime`)을 `emit_cost_event`가 `Cost_ledger.to_json ~extra_fields`로 쓰고, 읽는 쪽은 `request_cache_fields_of_json`이다. 같은 방식을 쓴다. `Cost_ledger.t`에 타입 있는 필드를 더하지 않는다. 세 키의 이름과 읽는 규칙은 `lib/cost_ledger`의 `Gateway_spend_fields`에 한 번만 둔다. 쓰는 쪽(`keeper_hooks_agent_core_cost_events.ml`)과 읽는 쪽(`Keeper_efficiency`)이 같은 모듈을 쓴다. `Keeper_efficiency`는 `masc` 라이브러리에 의존하지 않아서 `request_cache_fields_of_json` 옆에 읽는 함수를 두면 키 이름이 두 곳에 생긴다.

필드 정의는 "이 요청에서 게이트웨이가 알려 준 값, 알려 주지 않았으면 `null`"이다. 키가 없는 행도 같은 뜻으로 읽는다. 이 읽기 규칙은 아래 「정한 것」의 첫 항목이다.

### 4. 읽는 곳을 함께 만든다

기록만 하면 쓰는 사람이 달라지는 것이 없다. 읽는 곳이 정해지기 전에는 기록 PR을 시작하지 않는다. 읽는 곳은 기록(1~3) 다음 PR이 아니라 같은 묶음으로 낸다.

- 합산 대상은 `Per_request` 행의 `gateway_allowance_usd`다.
- `cost_usd` 합계(`Resolved_*` 행)와 섞지 않는다.
- Keeper와 `billing_source` 글자(게이트웨이가 보낸 그대로)마다 세 수를 남긴다. `requests`는 게이트웨이 사용액이 하나라도 있는 요청 수, `requests_with_allowance`는 그중 allowance가 있는 요청 수, `allowance_usd`는 그 합계다.
- 어느 `billing_source`가 allowance를 보내야 하는지는 정하지 않는다. 측정하지 않은 가정이기 때문이다. "allowance 없음"은 읽는 쪽이 `requests - requests_with_allowance`로 읽는다. 처음 안 `go`·`go-plus` 목록으로 세던 규칙은 지웠다.
- 합계는 보존 기간 안의 행만 더한다. 창 길이는 읽는 함수의 인자(`~days`)이고 모듈 안에 상수로 두지 않는다. 대시보드가 정한 7일을 넘긴다.
- `Keeper_efficiency`의 하루 단위 경계 캐시에 `gateway` 구역을 더하고 캐시 스키마를 `v6`으로 올린다. 옛 캐시는 장부에서 다시 계산한다. `keeper_month`와 월 뷰 JSON은 바꾸지 않는다.

이 합산은 문서화된 계약의 예외다. `keeper_efficiency.mli`는 "Raw observation은 스펜드를 반복하므로 합산하지 않는다"고 쓰고, `cost_ledger.mli`는 합산하는 행을 `Resolved_*`로 정의한다. 이 필드는 `Raw_observation Per_request` 행에만 있으므로 이중 계산이 없다. 구현 PR은 두 `.mli`에 이 예외를 적는다.

대안은 `Resolved_*` 행에 `allowance_usd`를 두는 것이다. 계약에는 맞지만 `Keeper_turn_spend`와 `Keeper_usage_resolution`의 입력 표본에 값을 실어야 한다. 바꿀 곳이 많아서 고르지 않는다.

## 한계

합계는 정산 금액이 아니다.

- 중간에 끊긴 요청은 usage를 받지 못한다. 그만큼 합계가 적다.
- 빈 응답 에러나 턴 후처리 전에 끝난 응답은 과금됐어도 장부에 안 갈 수 있다. 이 경로가 usage를 장부에 쓰는지는 확인하지 못했다.
- Keeper 턴이 아닌 호출(검증자, 기억 레인)이 같은 키를 쓰면 그 사용분은 합계에 없고 `usage-read`의 퍼센트에는 있다.
- 문서에 따르면 요청 도중 한도가 바닥나면 알려 준 값보다 덜 청구될 수 있다. 그만큼 합계가 많다.
- 보존 기간(30일)보다 긴 창의 합계는 하한이다.
- `allowance`가 월 한도에 어떻게 잡히는지는 문서를 따른다. 5시간·주간 한도와의 관계는 모른다.

남은 한도는 `usage-read`의 값이 기준이다.

## 검증

- 파서: `usage.opencode`가 있음, 없음, 필드가 모두 무효, 모르는 `billing_source`, 음수 값. 스트림(stop 청크에 실린 usage와 `choices`가 빈 청크)과 비스트림 각각.
- `overlay_delta_usage`: gateway 값만 담은 delta가 버려지지 않는다.
- 장부: `Per_request` 행에는 값이 있고 `Resolved_*`·`Usage_scope_unavailable` 행은 `null`. AfterTurn에서 행까지 한 번 통과하는 시험을 하나 둔다.
- 같은 턴에 `Resolved_delta`·`Resolved_attempt_delta` 행이 있어도 `allowance`는 한 번만 더해진다.
- `Per_request` 행에 `gateway_list_cost_usd`만 있으면 `billing_source`가 `null`인 묶음에서 `requests`만 1 늘어난다. 이 요청 한 건은 "allowance 없음"에 포함된다.
- `gateway_allowance_usd`가 0이면 `requests`와 `requests_with_allowance`가 각각 1 늘어난다. 세 필드가 모두 없거나 `null`인 행은 집계에서 빠진다.

## 정한 것

2026-12-15에 소유자가 아래처럼 정했다.

- 키가 없는 행은 `null`로 읽는다. `cache_write_lifetime`과 같은 방식이다. 새 필드 하나 때문에 30일치 장부를 Fresh state로 비우지 않는다. 키 없음을 에러로 읽는 쪽(a)은 고르지 않았다.
- Keeper별 합계는 대시보드 한도 탭(`quotas-overview.ts`)에 보여 준다. `usage-read` 퍼센트가 이미 거기 있어서 옆에서 비교할 수 있다. TUI 한도 탭과 `masc-cost`는 이번에 하지 않는다.
- 합계의 시간 창은 7일이다. 보존 기간(`maintenance.jsonl_retention_days = 30`) 안이고 주간 한도와 같은 단위다.
- OpenRouter는 이번 기록에서 뺀다. 실측이 없어서 같은 방식으로 설계하기 이르다. OpenCode로 먼저 확인한다.
