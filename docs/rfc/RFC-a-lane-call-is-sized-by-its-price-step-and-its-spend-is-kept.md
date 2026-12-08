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
  | `librarian_exact`, `board_attention_exact` | 약 1% | `exact-lane-runs-v7.jsonl` 의 `usage` |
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
- 크기를 정하는 규칙 넷이 이 계단을 보지 않는다.
  - 큐레이터 요청 하나는 lane slot 들의 가장 큰 입력 창을 바이트로 채운다(`lib/server/server_workspace_memory_curator.ml` 603~614행).
  - Memory molt 기준은 바이트다.
  - 큐레이터 briefing 은 남은 항목을 모두 묻는다.
  - 바이트를 「토큰 한 개 이상」으로 센다. 한국어와 영어가 섞인 Memory 는 약 2.2 바이트가 토큰 하나라서(추정), 토큰을 2~3배 크게 본다.

### P3. 쓴 돈의 대부분이 기록되지 않는다

- `lib/exact_lane_run_registry.ml` 19~24행은 `librarian_memory`, 큐레이터, verifier 의 run 을 남기지 않는다.
- 큐레이터는 답한 slot 의 usage 를 버린다. `success.accepted` 만 읽는다(`server_workspace_memory_curator.ml` 의 분류 답과 briefing 답).
- run 을 남기는 lane 도 고른 slot 의 usage 만 적는다. 값을 받고도 실패한 호출은 적지 않는다. JSON 이 아닌 답, 의미 거절, 출력 한도에 걸린 답이 그렇다.
- 비용 장부(`costs/`)는 Keeper 턴만 담는다. RFC runtime-and-infra-screens-lead-with-counts-and-spend 도 그 범위다.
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

- 남길 것은 값을 받은 호출마다의 usage 다.
  - 고른 slot 만이 아니라 지나간 slot 도 남긴다.
  - 실패한 호출도 provider 가 usage 를 주면 남긴다.
  - 보내기 전 입력 측정(`Agent_core.Exact_output.flow_measurement_receipt`)이 받은 입력 토큰도 따로 센다. 지금은 아무도 남기지 않는다.
- 호출마다 한 줄을 쌓지 않는다. (lane, slot, 1시간) 칸에 더한다.
  - 칸 수는 lane 수 × slot 수 × 시간이다. 호출 수와 상관없다.
  - 장애 중 같은 호출이 되풀이돼도 칸 수는 늘지 않는다. I10 을 지킨다.
- 운영 화면은 이 칸을 읽어 「이 계정이 지금 속도로 며칠 가는가」를 보인다. 화면은 projection 이고 authority 가 아니다.
- 칸은 비용 장부에 새 행 종류로 넣는다(Q1).

### 4.2 Memory 읽기는 바뀐 것에만 값을 낸다 (P1)

세 길이 있다. 셋 다 먼저 잰다.

- (a) 프롬프트 캐시.
  - 프롬프트를 「잘 안 바뀌는 앞부분 → 바뀌는 뒷부분」 순서로 둔다. 질문 프롬프트와 오래된 사실이 앞, 새 사실과 turn log 가 뒤다.
  - binding 에 `cache-retention` 을 건다(`Runtime_schema.cache_retention`). 캐시 읽기는 입력 값의 0.1배다.
  - Librarian 이 보는 내용은 같다. 순서만 바뀐다.
  - 먼저 잴 것: 같은 Keeper 를 잇달아 읽을 때 프롬프트 앞부분이 몇 바이트나 그대로인가. 캐시가 유지되는 시간 안에 다음 읽기가 오는가.
- (b) 바뀐 것만 보낸다.
  - Memory 전체 대신 이번 turn log 와 그것과 닿는 사실만 보낸다.
  - RFC 0517(한 지식에 맞는 사실 하나)이 Librarian 에게 무엇을 보여야 한다고 정했는지 다시 봐야 한다. 그래서 따로 RFC 로 한다.
- (c) molt 기준을 값 계단 아래로 낮춘다.
  - 가장 단순하다.
  - 대가는 molt 가 잦아지는 것이다. 값 계단은 provider 와 모델마다 다른데, molt 기준은 하나다.
- 권고: (a) 를 먼저 잰다. 모자라면 (b) 를 따로 RFC 로 쓴다.

### 4.3 크기를 값 계단에 맞춘다 (P2)

- 모델 선언에 값 계단을 적는다. 예: `prompt-price-step-tokens = 100000`. 선언이 없으면 계단이 없는 것으로 본다. 지금 동작과 같다.
- 크기를 정하는 규칙은 바이트 대신 측정한 토큰을 쓴다. 보내기 전 입력 측정이 이미 있다.
- 큐레이터 요청 크기는 「lane 의 가장 큰 창」이 아니라 「그 요청을 받을 slot 의 창과 계단 중 작은 것」으로 정한다.
  - 계단이 있는 slot 에는 계단 아래 묶음을 보낸다.
  - 계단이 없는 slot(구독, 정액)에는 지금처럼 큰 묶음을 보낸다.
- 먼저 큐레이터 요청 크기에만 쓴다(Q2). molt 기준과 briefing 은 4.2(a) 측정 뒤에 정한다.

### 4.4 계정이 막힌 거절과 내용 거절을 나눈다 (P4)

provider 는 크레딧 소진을 타입으로 주지 않는다. 메시지 문구로 가르면 문자열 분류기가 된다. 그래서 관찰로 가른다.

- 같은 slot 이 서로 겹치지 않는 두 요청을 모두 `Unsized` 로 거절하면, 그 거절은 내용이 아니라 slot 의 것이다.
  - 큐레이터에서는 나눈 두 반쪽이 그 두 요청이다. 그때는 더 나누지 않고 그 slot 을 이번 패스에서 뺀다.
  - 사실 하나를 따로 빼는 판단에서는 「slot 의 거절」을 거절로 세지 않는다.
- exact lane 은 서로 다른 run 에서 같은 관찰이 나오면 그 slot 을 쉬게 할 수 있다.
  - 다만 provider 가 풀리는 시각을 말하지 않았다. RFC exact-lane-waits-for-a-stated-reset 의 「시각 없는 쉼」 규칙과 맞춰야 한다(Q3).

### 4.5 돈의 한도 (P5)

- Gate 를 두지 않는다(Q4). 4.1 의 칸으로 「남은 날」을 보이고 운영자가 정한다.
- 수치가 쌓인 뒤 다시 볼 대안: binding 에 하루 돈 한도를 선언하고, 넘으면 그 slot 을 다음 날까지 쉬게 한다. cap 이 아니라 backpressure 다.

### 4.6 출력 한도 (P6)

- 새 장치는 만들지 않는다. lane 마다 이미 있는 `max_output_tokens` 와 `thinking` 을 쓴다.
- 운영 설치의 lane 에 `max_output_tokens` 가 없고 그 lane 에 값을 받는 slot 이 있으면, 설정 미리보기(`/api/v1/runtime/config/raw/preview`)가 경고를 낸다. 저장은 막지 않는다.
- exact lane 의 thinking 을 끌지는 lane 이 바라는 답의 질과 같이 정한다(Q5).

## 5. 하지 않는 것

- provider 가격표를 코드에 넣지 않는다. 계단과 단가는 운영자가 선언한다.
- verifier 의 자리 문제는 다루지 않는다(RFC exact-lane-walks-one-slot-list §7).
- ACP 한 번 답하기와 slot 걷기를 하나로 모으는 일은 다른 RFC 가 다룬다.

## 6. 결정할 것

- **Q1. 지출 칸과 단가는 어디에?** — 정함(운영자, 2026-12-08).
  - lane 지출 칸은 비용 장부(`costs/`)에 새 행 종류로 넣는다. 지출은 한 곳에서 읽는다.
  - 단가와 값 계단은 `runtime.toml` 의 모델 선언에 적는다.
- **Q2. 값 계단을 어디부터 쓸까?** — 정함(운영자, 2026-12-08).
  - 큐레이터 요청 크기에 먼저 쓴다.
  - molt 기준과 briefing 은 4.2(a) 캐시 측정 뒤에 다시 정한다.
- **Q3. slot 의 거절을 가르는 규칙을 어디에 둘까?** — 방향 정함(운영자, 2026-12-08): 확장을 생각해 패치베이 방식으로 둔다. 세부는 열림.
  - 걷는 코드 셋(큐레이터, exact lane, Add-on exact lane)에 같은 규칙을 세 번 쓰지 않는다. Add-on exact lane 의 걸음(`lib/server/server_lane_addon_exact.ml`)은 지금 자리도 잡지 않고 slot 을 쉬게 하지도 않는다.
  - 그림은 이렇다.
    - lane 걸음이 slot 결과를 `Tap Out` 으로 낸다. 예: `lane:<lane_id>.out.slot_refused`. 원문 대신 거절 증거를 가리키는 `Payload_ref` 를 싣는다(RFC a-patch-cable-connects-named-jacks-across-modules §3).
    - 판단은 모듈이 한다. Utility 나 Add-on 이 「같은 slot 이 서로 겹치지 않는 두 요청을 `Unsized` 로 거절」을 보고 `out.slot_unavailable` 을 낸다.
    - lane 은 `in.rest_slot` 잭으로 받고, 쉬게 하는 일은 자리를 가진 lane 이 한다.
    - 같은 잭에 다른 판단 모듈을 꽂을 수 있다. Q4 의 돈 한도를 다시 볼 때나 값 계단에 따라 slot 을 고를 때가 그 예다.
  - 이 방향이 요구하는 것.
    - 패치베이 모듈 우주(닫힌 합 `module_addr`)에 `lane:<lane_id>` 를 더한다. 패치베이 RFC 의 개정이다.
    - 걷는 코드 셋이 같은 잭을 내야 한다. 걸음을 하나로 모으는 RFC(ACP 한 번 답하기와 slot 걷기)와 같이 가거나 그것이 먼저다.
  - 열린 것.
    - 비동기 `Tap Out` 으로 충분한가, 동기 `Insert`(예: `before_slot_visit`)가 필요한가. 같은 패스의 다음 요청 전에 slot 을 빼려면 `Insert` 가 맞다. `Insert` 는 `operator_authority = true` 가 필요하다(패치베이 RFC §4.2).
    - 판단 모듈을 기본으로 꽂아 둘지, 운영자가 꽂을 때만 켤지.
- **Q4. 돈의 한도를 Gate 로 둘까?** — 정함(운영자, 2026-12-08). 두지 않는다.
  - 4.1 의 칸으로 「지금 속도로 남은 날」을 보이고, 운영자가 정한다.
  - Gate 는 수치가 쌓인 뒤 다시 본다.
- **Q5. exact lane 의 thinking 을 끌까?** — 열림. 4.1 의 지출 수치가 나온 뒤 정한다.

## 7. 검증

- 지출(4.1): 이번 사건의 기록으로 칸을 다시 만들어, 운영자가 provider 콘솔에서 본 시간별 사용량과 견준다.
- 캐시(4.2a): 같은 Keeper 의 연속 읽기에서 프롬프트 앞부분이 그대로인 비율을 잰다. 켠 뒤 usage 의 cache 토큰 비율을 본다.
- 크기(4.3): 큐레이터 batch 를 재현해 계단 아래로 나눴을 때 요청 수와 값을 표로 낸다.
- 거절(4.4): 모든 호출을 400 으로 거절하는 가짜 HTTP provider 로 본다. 큐레이터가 두 번 만에 그 slot 을 빼는지, 사실을 빼지 않는지 확인한다.

## 8. 단계

1. L1: 4.1 지출 칸. 다른 판단의 근거다.
2. L2: 4.4 거절 가르기. 큐레이터의 헛걸음을 멈춘다. 패치베이 방식(Q3)이라 `lane:` 모듈과 걸음 통합이 먼저 필요하다.
3. L3: 4.2(a) 측정, 결과에 따라 캐시 적용.
4. L4: 4.3 값 계단 선언과 크기 규칙.
5. L5: 4.5 의 「남은 날」 표시, 4.6 의 미리보기 경고.

L1 은 RFC 리뷰 뒤에 시작한다(운영자, 2026-12-08). L2 는 Q3 의 열린 것이 정해질 때까지 시작하지 않는다.
