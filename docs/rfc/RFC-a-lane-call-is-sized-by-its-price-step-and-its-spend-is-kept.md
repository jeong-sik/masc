---
rfc: "a-lane-call-is-sized-by-its-price-step-and-its-spend-is-kept"
title: "A lane call is sized by its provider's price step, and what it spends is kept"
status: Draft
created: 2026-12-08
updated: 2026-12-08
author: claude
supersedes: []
superseded_by: null
related: ["a-patch-cable-connects-named-jacks-across-modules", "patchbay-stages-first-class-modules-across-bays", "curator-narrows-a-refused-batch-and-sets-a-refused-fact-aside", "librarian-call-only-proposes-and-one-writer-per-keeper-commits-in-one-line", "runtime-and-infra-screens-lead-with-counts-and-spend", "exact-lane-walks-one-slot-list", "exact-lane-waits-for-a-stated-reset", "exact-request-skips-a-slot-that-refused-its-input", "0517"]
---

# lane 호출은 값 계단을 보고 크기를 정하고, 쓴 돈을 남긴다

## 1. 무슨 일이 있었나

한 운영 설치에서 선불 Anthropic API 계정 하나가 약 26시간 만에 바닥났다.
운영자는 같은 크레딧이 3주쯤 갈 것으로 어림했다.
그 어림은 masc 가 보여 준 지출에서 나왔다. 그 지출은 실제의 약 1% 였다.

- 이 계정의 Haiku 5.5 slot 은 exact lane 넷(`verifier_exact`, `librarian_exact`, `librarian_memory`, `board_attention_exact`)의 예비 자리였다. 나중에 `workspace_memory_curator` 에도 들어갔다.
- 앞자리의 Claude Code 구독 slot 은 모두 쉬는 중이었다. GLM 자리는 대부분 꽉 차 있었다. 그래서 예비 자리가 사실상 주 자리가 됐다.
- 기록과 코드로 다시 센 지출이다. 모두 추정이다.

  | 쓴 곳 | 비율 | 근거 |
  |---|---|---|
  | `librarian_memory` 의 Memory 읽기 | 약 50~70% | Keeper memory-log 의 `cause.slot`, 읽을 때마다의 Memory 크기를 log 로 재구성 |
  | `workspace_memory_curator` | 약 2~20% | `workspace-memory/log.jsonl` 의 batch, 프롬프트를 지금 ledger 로 재현 |
  | `librarian_exact`, `board_attention_exact` | 약 1% | `exact-lane-runs-v7.jsonl` 의 `usage` 와 visit 마다의 `slot_observations[].usage` |
  | 설명하지 못함 | 약 30% | 기록이 없는 호출(P3) |

- 크레딧이 바닥난 뒤 그 slot 은 모든 호출을 HTTP 400 으로 거절했다.
  - exact lane 은 76분 동안 그 slot 을 397번 더 불렀다.
  - 큐레이터는 이 거절을 「내용을 거절했다」로 읽고 묶음을 반씩 쪼개 다시 물었다. 커밋이 10분에 13~26개에서 1~6개로 줄었다.

## 2. 문제

### P1. Memory 읽기는 Memory 전체를 매번 다시 보낸다

- `lib/librarian/librarian_question.ml` 의 `memory_and_working_state` 가 Keeper 의 평범한 사실을 모두 프롬프트에 넣는다.
- Memory 는 `[memory_os] facts_max_bytes`(저장소 기본 524,288 바이트)까지 자란 뒤에야 molt 한다.
- 한 번 읽을 때 새로 들어오는 turn log 는 1KB 안팎이다. 그런데 보내는 것은 최대 약 560KB 다(질문 프롬프트 약 20KB + Memory + 색인).
- 프롬프트 캐시를 쓰지 않는다. 받은 usage 의 cache 토큰이 0 이다.
- 그래서 Memory 가 230~270KB 를 넘는 Keeper 는 읽을 때마다 비싼 값 계단(P2)에 든다.

### P2. 크기를 정하는 규칙이 값 계단을 모른다

- Haiku 5.5 는 프롬프트가 100K 토큰 이하면 백만 토큰당 입력 $0.10, 출력 $0.50 을 받는다. 넘으면 요청 전체에 $0.50, $2.50 을 받는다.
  - 99K 토큰 프롬프트는 입력이 약 $0.0099 다. 101K 토큰이면 약 $0.0505 다. 2K 토큰 차이로 값이 5배가 된다.
- 계단은 이미 선언돼 있다. 배포 catalog(`packages/agent_core/models.toml`)의 `claude-haiku-5-5` 에 `long_context_threshold_tokens = 100000`, `long_input_per_million`, `long_output_per_million` 이 있고, `Pricing` 이 이 계단으로 값을 계산한다.
- 그런데 크기를 정하는 규칙 넷은 이 계단을 보지 않는다.
  - 큐레이터 요청 하나는 lane slot 들의 가장 큰 입력 창을 바이트로 채운다(`lib/server/server_workspace_memory_curator.ml` 603~614행).
  - Memory molt 기준은 바이트다.
  - 큐레이터 briefing 은 남은 항목을 모두 묻는다.
  - 바이트를 「토큰 한 개 이상」으로 센다. 한국어와 영어가 섞인 Memory 는 약 2.2 바이트가 토큰 하나라서(추정), 토큰을 2~3배 크게 본다.

### P3. 쓴 돈의 대부분이 기록되지 않는다

- `lib/exact_lane_run_registry.ml` 19~24행은 `librarian_memory`, 큐레이터, verifier 의 run 을 남기지 않는다.
- 큐레이터는 답한 slot 의 usage 를 버린다. `success.accepted` 만 읽는다(`server_workspace_memory_curator.ml` 의 분류 답과 briefing 답).
- run 을 남기는 lane 은 지나간 slot 마다 그 호출의 usage 를 적는다(있을 때, `exact_lane_slot_observation.mli` 의 `of_evidence`). 거절된 앞 slot 도 들어간다. 이번 계정에서 실패한 visit 의 몫은 전체의 0.1% 남짓이었다.
- 그러나 그 usage 를 돈으로 더하는 곳이 없다. 비용 장부(`costs/`)는 Keeper 턴만 담는다. RFC runtime-and-infra-screens-lead-with-counts-and-spend 도 그 범위다.
- 그래서 운영자가 본 지출로는 계정이 언제 바닥날지 알 수 없다.

### P4. 크레딧 소진을 내용 거절로 읽는다

- Anthropic 은 크레딧이 없으면 HTTP 400 `invalid_request_error` 로 답한다. 크레딧 소진을 뜻하는 타입은 없다.
- `lib/exact_lane_slot_visit.ml` 61행은 `Invalid_request` 를 `Refused Unsized` 로 바꾼다. RFC curator-narrows-a-refused-batch-and-sets-a-refused-fact-aside 가 정한 그대로다(103·289행).
- 그래서 생기는 일이다.
  - 큐레이터는 다른 slot 이 답하지 못한 묶음을 반으로 나눠 다시 묻는다(`workspace_memory_narrowing.mli` 의 Narrow). 끝에는 사실 하나씩 묻는다.
  - 모든 slot 이 사실 하나를 거절하면 그 사실을 따로 뺀다(set aside). 이번에는 다른 slot 이 조용했기 때문에 빠진 사실이 없었다. 다른 slot 도 같은 계정 문제로 거절했다면 멀쩡한 사실이 빠졌을 것이다.
  - exact lane 은 그 slot 을 쉬게 하지 않고 run 마다 다시 부른다.

### P5. 예비 slot 이 주 slot 이 돼도 돈의 한도가 없다

- 앞자리가 모두 쉬면 lane 은 다음 slot 으로 넘어간다. 이것은 맞는 동작이다.
- 다음 slot 이 돈을 받는 API 여도 같은 규칙으로 넘어간다. 선불 계정의 하루 한도나 값이 싼 순서 같은 선언이 없다.

### P6. 출력 한도는 운영 설치가 지우기 쉽다

- Haiku 5.5 는 adaptive thinking 이 기본으로 켜져 있다. thinking 토큰도 출력 값으로 받는다. 비싼 계단에서는 백만 토큰당 $2.50 이다.
- 저장소의 `config/runtime.toml` 은 exact lane 마다 `max_output_tokens = 8192` 를 둔다. `thinking`(bool)도 lane 마다 고를 수 있다.
- 운영 설치가 lane 을 다시 적으면 이 줄이 빠진다. 그래도 아무 경고가 없다. 이번 설치에서는 다섯 lane 가운데 하나만 출력 한도를 남겨 두었다.

## 3. 지킬 것

- durable 기록은 들어온 일만큼 자란다. 패스 수나 장애 시간만큼 자라지 않는다(RFC librarian-call-only-proposes 의 I10). 지출 기록도 이것을 지킨다.
- 운영 값은 코드가 아니라 TOML 에 둔다. 한도, 값 계단, 단가가 그렇다. 선언이 없으면 코드 기본값으로 채우지 않는다.
- 문자열 분류기를 더하지 않는다. provider 가 타입으로 주지 않는 사실은 관찰로 가른다.
- Gate 는 없으면 durable truth 가 망가질 때만 더한다. 돈을 얼마나 쓸지는 운영자가 정한다(Q4).

## 4. 제안

### 4.1 lane 호출이 쓴 돈을 남긴다 (P3)

- 무엇을 남기나.
  - provider 가 usage 를 준 visit 마다 한 행이다. 고른 slot 만이 아니라 지나간 slot 도, 실패한 visit 도 남긴다.
  - run 을 남기지 않는 lane(`librarian_memory`, 큐레이터, verifier)도 같은 행을 남긴다. `success` 의 usage 만 쓰면 앞선 실패 visit 이 빠진다. run 을 남기는 lane 처럼 걸음 receipt 의 visit 별 usage 를 쓴다(`exact_output.mli` 의 `usage`).
  - 보내기 전 입력 측정(`Agent_core.Exact_output.flow_measurement_receipt`)이 받은 입력 토큰은 같은 행의 다른 필드다. 값을 받지 않는 측정이라 지출과 섞지 않는다.
- 어디에, 어떻게 쓰나(Q1).
  - 비용 장부(`costs/`)에 덧붙인다. 합을 다시 쓰지 않는다. 장부는 append-only 그대로다.
  - (lane, slot, 1시간) 합은 읽는 쪽이 만든다. 저장하지 않는 projection 이다. 그래서 재시작으로 잃는 합이 없다.
  - usage 가 없는 visit 은 둘로 나눈다.
    - provider 가 거절을 말한 HTTP 4xx 는 값을 받지 않는다. 지출 행을 쓰지 않는다. 크레딧이 바닥난 slot 을 장애 내내 불러도 장부는 자라지 않는다(I10). 그 반복을 보이는 일은 지출이 아니라 4.4(L2)가 맡는다.
    - 보냈는데 usage 를 모르는 visit 은 `Usage_unknown` 행을 쓴다. 보낸 뒤 시간 초과, 연결 끊김, usage 가 없는 응답, 개수가 빠져 파싱에 실패한 응답이 그렇다. provider 가 값을 받았을 수 있다. 값을 받았을 수 있는 시도 하나에 한 행이라 지출 행과 같은 규칙으로 자란다.
    - 화면은 lane·slot 별 `Usage_unknown` 수를 따로 보인다. 0 원과 섞지 않는다.
- 행의 모양.
  - `Cost_ledger` 의 행은 닫힌 종류다. Keeper 턴 식별자가 없는 새 생성자(예: `Lane_visit { lane; slot; call_id; usage; cost }`)를 더한다.
  - 행을 읽는 모든 곳(`keeper_efficiency` 의 집계 포함)은 match 로 새 생성자를 다뤄야 컴파일된다. Keeper 턴 집계는 이 행을 명시적으로 뺀다.
- 값을 모를 때.
  - exact 실행의 usage 에는 `cost_usd` 가 없다(`Pricing_annotation_omitted`). 값은 catalog 단가로만 계산한다(Q1). 비용 계산이 읽는 단가가 `Provider_config.pricing_source`(catalog 의 request policy)이기 때문이다.
  - 단가가 없는 모델이면 `cost` 를 `Unpriced` 로 적는다. `0.0` 으로 채우지 않는다. 기존 Keeper 장부 길(`Keeper_usage_resolution.reported_cost_usd`)처럼 보고가 없을 때 0 을 쓰면, 이번 사건처럼 지출이 작게 보인다.
  - 화면은 값을 아는 visit 의 합과 `Unpriced` visit 수를 따로 보인다.
- 쓰기가 실패할 때.
  - 장부 쓰기는 `result` 를 돌려준다. 실패하면 호출은 이미 일어났으므로 되돌리지 않는다.
  - 대신 서버 로그에 lane·slot·call_id 를 남기고, 상태 화면에 「지출 기록 실패 수」를 보인다. 조용히 지나가지 않는다.
- 화면(Q4).
  - 계정별·lane 별 시간당·하루 지출을 보인다. projection 이고 authority 가 아니다.
  - 「남은 날」은 보이지 않는다. provider 에 잔액 조회 API 가 없다. 잔액은 운영자가 provider 콘솔에서 본다.

### 4.2 Memory 읽기는 바뀐 것에만 값을 낸다 (P1)

세 길이 있다. 셋 다 먼저 잰다.

- (a) 프롬프트 캐시.
  - 프롬프트를 「잘 안 바뀌는 앞부분 → 바뀌는 뒷부분」 순서로 둔다. 질문 프롬프트와 오래된 사실이 앞, 새 사실과 turn log 가 뒤다.
  - 켜는 길을 새로 만들어야 한다. `cache-retention` 만으로는 아무 일도 없다.
    - Anthropic 요청은 binding config 의 `cache_system_prompt` 가 참일 때만 `cache_control` 을 낸다(`backend_anthropic.ml` 의 `prompt_caching_active`). `cache-retention` 은 TTL 만 고른다.
    - exact 요청의 `cache_system_prompt` 는 binding config 에서 온다(`exact_output_resolver.ml` 866행). `runtime_adapter.ml` 은 이 값을 정하지 않아 기본값 `false` 다.
    - 그래서 binding 선언에 캐시를 켜는 항목을 더하고, adapter 가 그것을 `cache_system_prompt` 로 옮긴다.
  - 프롬프트를 블록으로 나눈다. 지금 Memory 읽기는 한 블록이라 앞부분만 같아도 캐시가 맞지 않는다. 앞 블록(질문 프롬프트, 오래된 사실)에 캐시 지점을 둔다.
  - 캐시 읽기는 입력 값의 0.1배다(catalog 의 캐시 배수).
  - Librarian 이 보는 내용은 같다. 순서와 블록 경계만 바뀐다.
  - 먼저 잴 것: 같은 Keeper 를 잇달아 읽을 때 프롬프트 앞부분이 몇 바이트나 그대로인가. 캐시가 유지되는 시간 안에 다음 읽기가 오는가.
- (b) 바뀐 것만 보낸다.
  - Memory 전체 대신 이번 turn log 와 그것과 닿는 사실만 보낸다.
  - RFC 0517(한 지식에 맞는 사실 하나)이 Librarian 에게 무엇을 보여야 한다고 정했는지 다시 봐야 한다. 그래서 따로 RFC 로 한다.
- (c) molt 기준을 값 계단 아래로 낮춘다.
  - 가장 단순하다.
  - 대가는 molt 가 잦아지는 것이다. 값 계단은 provider 와 모델마다 다른데, molt 기준은 하나다.
- 권고: (a) 를 먼저 잰다. 모자라면 (b) 를 따로 RFC 로 쓴다.

### 4.3 크기를 값 계단에 맞춘다 (P2)

- 값 계단은 새로 선언하지 않는다(Q1). 배포 catalog 의 `long_context_threshold_tokens` 를 쓴다. catalog 에 계단이 없는 모델은 계단이 없는 것으로 본다. 지금 동작과 같다.
- 크기를 정하는 규칙은 바이트 대신 측정한 토큰을 쓴다. 보내기 전 입력 측정이 이미 있다.
- 큐레이터 요청 크기는 「lane 의 가장 큰 창」이 아니라 「그 요청을 받을 slot 의 창과 계단 중 작은 것」으로 정한다.
  - 계단이 있는 slot 에는 계단 아래 묶음을 보낸다.
  - 계단이 없는 slot(구독, 정액)에는 지금처럼 큰 묶음을 보낸다.
- 먼저 큐레이터 요청 크기에만 쓴다(Q2). molt 기준과 briefing 은 4.2(a) 측정 뒤에 정한다.

### 4.4 계정이 막힌 거절과 내용 거절을 나눈다 (P4)

provider 는 크레딧 소진을 타입으로 주지 않는다. 메시지 문구로 가르면 문자열 분류기가 된다. 그래서 관찰로 가른다.

- 「같은 slot 이 서로 겹치지 않는 두 요청을 모두 `Unsized` 로 거절」만으로는 모자라다.
  - 거절을 부르는 사실이 두 반쪽에 하나씩 있으면 두 반쪽이 모두 거절된다. `Unsized` 에는 refusal·content filter 도 들어간다(curator RFC §4.1).
  - 이것을 slot 의 거절로 읽으면 그 slot 이 패스마다 빠지고, 두 사실은 끝내 따로 빠지지 않는다. slot 이 하나인 lane 은 같은 자리에서 멈춘다.
- 그래서 내용이 괜찮다는 증거가 하나 더 있을 때만 slot 의 거절로 본다. 후보는 셋이다(Q3 의 열린 것).
  - (a) 다른 slot 이 같은 요청 본문(`request_body_sha256`)을 받아들였다. 본문에 `model` 이 들어가므로, 같은 모델을 두 계정에 둔 경우에만 성립한다.
  - (b) 같은 slot 이 사실이 없는 작은 확인 요청까지 `Unsized` 로 거절했다. 확인 요청 한 번의 값이 든다.
  - (c) 같은 slot 이 이번 패스에서 이미 받아들인 요청보다 작은 요청을 거절했다. 내용은 다르므로 (a)·(b) 보다 약하다.
- 증거가 있으면 큐레이터는 더 나누지 않고 그 slot 을 이번 패스에서 뺀다. 사실 하나를 따로 빼는 판단에서는 그 slot 의 거절을 세지 않는다.
- 증거가 없으면 지금처럼 나눈다. 거절을 부르는 사실 둘은 지금처럼 따로 빠진다.
- exact lane 은 서로 다른 run 에서 같은 관찰이 나오면 그 slot 을 쉬게 할 수 있다.
  - 다만 provider 가 풀리는 시각을 말하지 않았다. RFC exact-lane-waits-for-a-stated-reset 의 「시각 없는 쉼」 규칙과 맞춰야 한다(Q3).

### 4.5 돈의 한도 (P5)

- Gate 를 두지 않는다(Q4). 4.1 의 화면으로 계정별 쓰는 속도를 보이고, 운영자가 잔액과 견줘 정한다.
- 수치가 쌓인 뒤 다시 볼 대안: binding 에 하루 돈 한도를 선언하고, 넘으면 그 slot 을 다음 날까지 쉬게 한다. cap 이 아니라 backpressure 다.

### 4.6 출력 한도 (P6)

- 새 장치는 만들지 않는다. lane 마다 이미 있는 `max_output_tokens` 와 `thinking` 을 쓴다.
- 운영 설치의 lane 에 `max_output_tokens` 가 없고 그 lane 에 값을 받는 slot 이 있으면, 설정 미리보기(`/api/v1/runtime/config/raw/preview`)가 경고를 낸다. 저장은 막지 않는다.
- exact lane 의 thinking 을 끌지는 lane 이 바라는 답의 질과 같이 정한다(Q5).

## 5. 하지 않는 것

- 가격표를 새로 만들지 않는다. 단가와 계단은 배포 catalog(`packages/agent_core/models.toml`)가 이미 갖고 있다.
- runtime.toml binding 의 `price-input`·`price-output` 을 비용 계산에 넣지 않는다. 지금 이 두 값은 턴 기록(`keeper_agent_run.ml`, `Runtime.pricing_of_runtime_id`)과 대시보드·TUI 의 단가 표시에만 쓰인다. 필드가 둘뿐이라 100K 위 단가와 캐시 배수와 섞는 규칙도 없다. 계정마다 단가가 다른 경우가 생기면 따로 다룬다.
- verifier 의 자리 문제는 다루지 않는다(RFC exact-lane-walks-one-slot-list §7).
- ACP 한 번 답하기와 slot 걷기를 하나로 모으는 일은 다른 RFC 가 다룬다.

## 6. 결정할 것

- **Q1. 지출 기록과 단가는 어디에?** — 정함(운영자, 2026-12-08, 리뷰 뒤 다시 확인).
  - lane 지출은 비용 장부(`costs/`)에 새 행 종류로 덧붙인다. 지출은 한 곳에서 읽는다.
  - 단가와 값 계단은 새로 선언하지 않고 배포 catalog 만 쓴다. binding 의 `price-input`·`price-output` 은 지금처럼 표시용으로 둔다(§5).
  - 처음에는 runtime.toml 모델 선언에 적기로 했다. catalog 에 이미 있다는 리뷰와, binding 값이 계산에 쓰이지 않는다는 리뷰를 보고 두 번 다시 정했다.
- **Q2. 값 계단을 어디부터 쓸까?** — 정함(운영자, 2026-12-08).
  - 큐레이터 요청 크기에 먼저 쓴다.
  - molt 기준과 briefing 은 4.2(a) 캐시 측정 뒤에 다시 정한다.
- **Q3. slot 의 거절을 가르는 규칙을 어디에 둘까?** — 방향 정함(운영자, 2026-12-08): 확장을 생각해 패치베이 방식으로 둔다. 세부는 열림.
  - 걷는 코드 셋(큐레이터, exact lane, Add-on exact lane)에 같은 규칙을 세 번 쓰지 않는다. Add-on exact lane 의 걸음(`lib/server/server_lane_addon_exact.ml`)은 지금 자리도 잡지 않고 slot 을 쉬게 하지도 않는다.
  - 그림은 이렇다.
    - lane 걸음이 slot 결과를 `Tap Out` 으로 낸다. 예: `lane:<lane_id>.out.slot_refused`. 원문 대신 거절 증거를 가리키는 `Payload_ref` 를 싣는다(RFC a-patch-cable-connects-named-jacks-across-modules §3).
    - 판단은 모듈이 한다. Utility 나 Add-on 이 「같은 slot 이 서로 겹치지 않는 두 요청을 `Unsized` 로 거절」에 더해 §4.4 의 증거 조건이 설 때만 `out.slot_unavailable` 을 낸다. 증거가 없으면 내지 않고, 큐레이터는 지금처럼 나눈다.
    - lane 은 `in.rest_slot` 잭으로 받고, 쉬게 하는 일은 자리를 가진 lane 이 한다.
    - 같은 잭에 다른 판단 모듈을 꽂을 수 있다. Q4 의 돈 한도를 다시 볼 때나 값 계단에 따라 slot 을 고를 때가 그 예다.
  - 이 방향이 요구하는 것.
    - 패치베이 모듈 우주(닫힌 합 `module_addr`)에 `lane:<lane_id>` 를 더한다. 패치베이 RFC 의 개정이다.
    - 걷는 코드 셋이 같은 잭을 내야 한다. 걸음을 하나로 모으는 RFC(ACP 한 번 답하기와 slot 걷기)와 같이 가거나 그것이 먼저다.
  - 열린 것.
    - 비동기 `Tap Out` 으로 충분한가, 동기 `Insert`(예: `before_slot_visit`)가 필요한가. 같은 패스의 다음 요청 전에 slot 을 빼려면 `Insert` 가 맞다. `Insert` 는 `operator_authority = true` 가 필요하다(패치베이 RFC §4.2).
    - 판단 모듈을 기본으로 꽂아 둘지, 운영자가 꽂을 때만 켤지.
    - 4.4 의 증거 조건 (a)~(c) 가운데 무엇을 쓸지. (b) 는 확인 요청 한 번의 값이 든다.
- **Q4. 돈의 한도를 Gate 로 둘까?** — 정함(운영자, 2026-12-08). 두지 않는다.
  - 계정별 쓰는 속도만 보인다. 잔액 조회 API 가 없어서 「남은 날」은 보이지 않는다(리뷰 뒤 운영자가 정함).
  - Gate 는 수치가 쌓인 뒤 다시 본다.
- **Q5. exact lane 의 thinking 을 끌까?** — 열림. 4.1 의 지출 수치가 나온 뒤 정한다.

## 7. 검증

- 지출(4.1):
  - 이번 사건의 기록으로 행을 다시 만들어, 운영자가 provider 콘솔에서 본 시간별 사용량과 견준다.
  - 단가가 없는 모델의 visit 이 `0.0` 이 아니라 `Unpriced` 로 남는지 본다.
  - 장부 쓰기를 실패시키는 시험으로 「지출 기록 실패 수」가 오르는지 본다.
  - 400 만 돌려주는 slot 을 오래 불러도 장부 행이 늘지 않는지 본다(I10).
  - 보낸 뒤 시간 초과로 끝난 visit 이 `Usage_unknown` 행으로 남고, 화면에서 0 원과 따로 보이는지 본다.
- 캐시(4.2a): 같은 Keeper 의 연속 읽기에서 프롬프트 앞부분이 그대로인 비율을 잰다. 켠 뒤 usage 의 cache 토큰 비율을 본다.
- 크기(4.3): 큐레이터 batch 를 재현해 계단 아래로 나눴을 때 요청 수와 값을 표로 낸다.
- 거절(4.4):
  - 모든 호출을 400 으로 거절하는 가짜 HTTP provider 로 본다. 고른 증거 조건이 서면 큐레이터가 그 slot 을 빼고, 사실을 빼지 않는지 확인한다.
  - 거절을 부르는 사실 둘을 두 반쪽에 하나씩 둔 묶음으로 본다. 지금처럼 나뉘어 두 사실이 따로 빠지는지 확인한다.

## 8. 단계

1. L1: 4.1 지출 기록과 화면. 다른 판단의 근거다.
2. L2: 4.4 거절 가르기. 큐레이터의 헛걸음을 멈춘다. 패치베이 방식(Q3)이라 `lane:` 모듈과 걸음 통합이 먼저 필요하다.
3. L3: 4.2(a) 측정, 결과에 따라 캐시 적용.
4. L4: 4.3 크기 규칙(catalog 의 계단을 읽는다).
5. L5: 4.6 의 미리보기 경고.

L1 은 RFC 리뷰 뒤에 시작한다(운영자, 2026-12-08). L2 는 Q3 의 열린 것이 정해질 때까지 시작하지 않는다.
