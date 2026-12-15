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

한도 조회(`usage-read`)는 계정 전체의 퍼센트만 준다. 어느 Keeper, 어느 모델이 썼는지는 응답에만 있다. 응답을 버리면 다시 구할 수 없다. 원문 응답을 남기는 `wire_capture`는 진단용 스위치이고 보존 기간이 있다. 장부가 아니다.

## 하지 않는 것

- 이 값으로 요청을 막거나, 순서를 바꾸거나, provider를 고르지 않는다. 기록만 한다.
- 값이 없을 때 카탈로그 가격으로 계산해 채우지 않는다. 없으면 `null`이다.
- 기존 `cost_usd`의 뜻과 합산 방식을 바꾸지 않는다.
- Keeper 턴이 아닌 호출은 다루지 않는다. 장부에 행을 쓰는 호출은 Keeper 턴뿐이다.
- Anthropic 형식 경로는 다루지 않는다. `config/runtime.toml`의 OpenCode Go는 `openai-compatible-http`다.

## 확인한 것

masc는 `https://opencode.ai/zen/go/v1`을 호출한다. 문서는 `/inference` 경로를 설명한다. masc가 쓰는 경로가 문서의 값을 주는지 실제 요청으로 확인했다.

- 모델 `deepseek-v4.1-flash`, `stream: true`, `stream_options.include_usage: true`, `reasoning_effort: low`, `max_tokens: 32`. Go 한도를 쓰는 요청이었다.
- 마지막 `usage`에 `opencode.billing_source`(`go-plus`), `list_cost`, `allowance`, `tokens`가 모두 왔다. `cost`는 `0`이었다.
- `usage`가 `finish_reason: "stop"` 청크에 같이 실려 왔다. `choices`가 비지 않았다. 스트림 파서(`openai_stream.ml`)는 stop과 같은 청크의 usage도 내보내므로 이 모양을 받는다. 새 필드도 같은 길로 실어야 한다.
- `allowance`(3.636e-05)가 `list_cost`(3.03e-05)보다 컸다. 비율이 1.2다. 요청 한 번의 값이라 늘 1.2인지는 모른다. `list_cost`를 `allowance` 대신 쓸 수 없으므로 둘 다 남긴다.
- 응답 헤더에는 한도 정보가 없었다. 사용량 헤더에 기댈 수 없다.

모델이 하나, 요청이 한 번이다. 비스트리밍 응답과 캐시 토큰이 있는 요청의 모양은 확인하지 못했다. 구현할 때 비스트리밍 파서 시험으로 따로 고정한다.

## 설계

### 1. 원문 값을 telemetry에 싣는다

캐시 토큰은 파서가 원문 값을 `inference_telemetry.reported_cache_usage`에 따로 담는다. 같은 방식을 쓴다. `api_usage`는 바꾸지 않는다.

```ocaml
type billing_source =
  | Free
  | Balance
  | Go
  | Go_plus
  | Byok
  | Unrecognized_billing_source of string

type reported_gateway_spend =
  { billing_source : billing_source option
  ; list_cost_usd : float option
  ; allowance_usd : float option
  ; cost_estimated : bool option
  }
```

- `usage.opencode` 객체가 없으면 값 전체가 `None`이다.
- 음수, 무한대, 숫자가 아닌 값은 그 필드만 `None`이다. 지금 `cost`를 읽는 규칙과 같다.
- 모르는 `billing_source`는 버리지 않고 문자열 그대로 남긴다.

### 2. 스트림과 비스트림 둘 다 읽는다

Keeper 턴은 스트림 경로(`complete_stream_serialized`)와 비스트림 경로(`complete_serialized`)를 둘 다 쓴다. 스트림에서 값은 `stream_options.include_usage`로 오는 마지막 usage 조각에 있다. masc는 OpenAI 호환 스트림에 이 옵션을 이미 넣는다.

| 경로 | 파일 |
|---|---|
| 비스트림 파서 | `packages/agent_core/lib/llm_provider/backend_openai_parse.ml` |
| 스트림 조각 | `openai_wire.ml`, `types.ml`의 `delta_usage` |
| 스트림 마무리 | `complete_stream_state.ml` |

### 3. 요청 하나를 나타내는 행에만 적는다

장부의 `Raw_observation Per_request` 행은 응답 하나에 하나다. 네 필드는 이 행에만 넣는다.

- `gateway_billing_source`
- `gateway_list_cost_usd`
- `gateway_allowance_usd`
- `gateway_cost_estimated`

`Resolved_delta`와 `Resolved_attempt_delta` 행은 `null`이다. 턴 합계는 여러 요청을 더한 값이라 요청 하나의 `billing_source`를 가질 수 없다.

옛 행에는 필드가 없다. 읽는 쪽은 없는 필드를 `null`로 읽는다. 변환 코드는 만들지 않는다.

### 4. 읽는 곳을 함께 만든다

기록만 하면 쓰는 사람이 달라지는 것이 없다. 기록(1~3) 다음 PR에서 Keeper별 합계를 보여 준다.

- 합산 대상은 `Per_request` 행의 `gateway_allowance_usd`다.
- `cost_usd` 합계(`Resolved_*` 행)와 섞지 않는다.
- 값이 없는 요청 수를 같이 보여 준다.

## 한계

합계는 정산 금액이 아니다.

- 중간에 끊긴 요청은 usage를 받지 못한다. 그만큼 합계가 적다.
- 문서에 따르면 요청 도중 한도가 바닥나면 알려 준 값보다 덜 청구될 수 있다. 그만큼 합계가 많다.

남은 한도는 `usage-read`의 값이 기준이다.

## 검증

- 파서: `usage.opencode`가 있음, 없음, 모르는 `billing_source`, 음수 값. 스트림과 비스트림 각각.
- 장부: `Per_request` 행에는 값이 있고 `Resolved_*` 행은 `null`.
- 합계: 같은 턴의 `Resolved_delta` 행이 있어도 `allowance`가 두 번 더해지지 않는다.

## 정할 것

- Keeper별 합계를 어디에 보여 줄지. 후보는 대시보드 한도 탭, TUI 한도 탭, `masc-cost`다.
- OpenRouter도 `is_byok`, `cost_details`를 준다. 이번에는 넣지 않는다.
