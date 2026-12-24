---
rfc: "a-lane-is-a-ring-of-slots-and-its-order-picks-where-a-walk-enters"
title: "exact lane 은 슬롯 고리이고, 분배 방식은 걷기가 고리에 들어가는 자리를 정한다"
status: Draft
created: 2026-12-19
updated: 2026-12-24
author: vincent + claude
supersedes: []
superseded_by: null
related: ["exact-lane-walks-one-slot-list", "provider-path-rest", "exact-lane-waits-for-a-stated-reset", "lane-row-offers-actions-filled-from-its-own-fields"]
---

# exact lane 은 슬롯 고리이고, 분배 방식은 걷기가 고리에 들어가는 자리를 정한다

이 RFC 에서 **exact lane** 은 MASC 내부 작업 하나가 모델을 부르는 길이다(`[runtime.exact_output_lanes.<작업>]`).
**슬롯** 은 그 길의 부름 하나다. 작업의 `steps` 를 칸마다 답하는 계정까지 펼치면 슬롯 목록이 된다([참고 문서](../RUNTIME-TOML-REFERENCE.md#6-runtimeexact_output_lanesjob--mascs-own-jobs)).

## 1. 문제

### 1.1 운영에서 생긴 일 (2026-12-19 KST)

판정 큐가 멈췄다. `verifier_exact` 의 슬롯 다섯이 모두 막혔다.

| 슬롯 | 상태 |
|---|---|
| `openai-responses.gpt-6-2-sol-high` | 크레딧 소진(hard quota), 다시 받는 시각 없음 |
| Claude Code 계정 a42d | 12-20 15:00Z 까지 쉼 |
| Claude Code 계정 f245 | 12-24 11:00Z 까지 쉼 |
| Claude Code 계정 56b2 | 403 구독 만료 |
| Claude Code 계정 1c05 | 로그인 안 됨 |

검증 대기는 71건까지 쌓였다. 리더 Keeper 가 로그를 읽고 운영자에게 Ask 로 물었다.

### 1.2 어느 슬롯이 답했는지 세기 어렵다

- 슬롯마다 몇 번 답했는지는 Exact Output 실행 이력을 한 줄씩 열어야 안다. 판정 lane 은 그 이력에도 없다(3.6).

### 1.3 exact lane 에는 분배가 없다

- 서비스 표(`[runtime.services.<서비스>]`)는 `start = "first" | "by_keeper"` 를 받는다. `by_keeper` 는 Keeper 이름의 MD5 로 첫 계정을 돌려 정한다(`Runtime_lane.Spread_by_keeper`). Keeper 의 턴만 이것을 따른다.
- exact lane(`[runtime.exact_output_lanes.*]`)은 언제나 첫 슬롯부터 걷는다.
- 운영자는 「계정 여럿에 고르게 나눠 써라」를 적을 수 없다. 첫 슬롯 계정만 먼저 한도에 닿는다.

## 2. 지금 있는 것

- exact lane 은 슬롯 목록 하나를 적힌 순서대로 걷는다(`RFC-exact-lane-walks-one-slot-list`).
- 작업의 칸과 켜고 끄기, 출력 한도는 `POST /api/v1/runtime/models` 가 저장한다(`Runtime_models_edit`).
- 슬롯별 지금 상태는 standalone lane projection 의 `slot_states`(`Exact_slot_projection.slots_json`)가 이미 낸다.

## 3. 결정

### 3.1 exact lane 은 슬롯 고리다

적힌 칸을 계정까지 펼친 슬롯 목록을 고리로 본다. 마지막 슬롯 다음은 첫 슬롯이다.
걷기는 고리의 한 자리로 들어가 한 바퀴를 돈다. 모든 슬롯을 한 번씩 지나고 끝난다. 지금과 같다.

exact lane 의 분배 방식은 들어가는 자리만 정한다.

```ocaml
type exact_order =
  | Exact_fixed         (** 첫 슬롯으로 들어간다. *)
  | Exact_random_entry  (** 걷기마다 고르게 뽑은 슬롯으로 들어간다. *)
```

```toml
[runtime.exact_output_lanes.verifier_exact]
steps = [
  { service = "openai-responses", model = "gpt-6.2-sol", effort = "high" },
  { service = "claude-code", model = "claude-sonnet-5-5" },
]
order = "random_entry"
max_output_tokens = 8192
```

- `order` 가 없으면 `fixed` 다.
- 가중치는 없다. 들어갈 슬롯을 고를 확률은 슬롯마다 같다. 숫자로 흐름을 정하는 가중치는 constitution `magic_number` 가 금한다.
- 목록을 통째로 섞지 않는다. 고리의 「다음」은 운영자가 적은 그대로다. 운영자가 그린 그림과 실제 걷기가 같은 모양으로 남는다.
- Add-on exact lane(`[runtime.addon_exact_lanes.*]`)도 같은 파서와 같은 걷기를 쓰므로 `order` 를 받는다.

### 3.2 Keeper 가 쓰는 순서는 랜덤을 받지 않는다

`[runtime.orders.*]` 에는 `order` 키가 없다. 서비스의 `start` 는 `first` 와 `by_keeper` 만 받는다(`Runtime_lane.order`). `exact_order` 와 다른 타입이라 Keeper 의 턴에는 랜덤을 적을 수 없다(사용자 결정, 2026-12-19).

까닭은 턴이 이어져야 해서다.
- 공식 클라이언트 Keeper 턴은 런타임마다 vendor 세션을 따로 이어 간다(`Keeper_official_client_session_store`, 「per-runtime retained binding preserved across switches」).
- 턴마다 입구를 뽑으면 앞 계정이 실패했을 때만 하던 세션 바꾸기가 평소 일이 된다. constitution 실패 조건 「이전 턴과 다음 턴의 기억이 올바르게 이어지지 않는다」에 닿는다.
- 턴의 걷기 순서를 읽는 곳이 여럿이다(턴 직전 준비의 temperature·예산 기준, 도구 표면, 다음 요청 예측, 쉼 표시). 한 번만 뽑아 이 모두에 넘기는 일이 크다.

exact 요청은 한 번 묻고 끝난다. 이어지는 세션이 없다.

### 3.3 들어갈 슬롯은 걷기를 시작할 때 한 번 뽑는다

뽑은 값은 위치가 아니라 슬롯 id 다.

```ocaml
type walk_entry =
  | Declared_first
      (** [Exact_fixed]. 뽑지 않았다. *)
  | Drawn of { slot_id : string }
      (** [Exact_random_entry]. 적힌 고리에서 뽑은 슬롯. *)
```

- 걷는 목록은 적힌 고리와 다를 수 있다. Librarian 은 크기 사실이 있는 슬롯을 빼고(`librarian_ask.ml` 의 `to_call`), Curator 의 좁히기는 사실을 거절하지 않은 슬롯만 걷는다. 그래서 걷기는 「뽑은 슬롯이 걷는 목록에 있으면 거기서, 없으면 적힌 고리에서 시계 방향으로 다음에 있는 슬롯에서」 시작한다.
- 뽑기는 `Exact_lane_slots.walk` 한 곳에서 한다. 걷기마다 그 함수가 한 번 불리므로 한 번만 뽑힌다. 결과(`walk_result`)가 `walk_entry` 를 돌려주고, 부른 쪽이 run 기록에 적는다.
- verifier 는 walker 를 쓰지 않는다(`RFC-exact-lane-walks-one-slot-list` §3.10). 리뷰 한 번을 시작하는 곳에서 같은 함수로 한 번 뽑는다.
- 뽑는 함수는 `draw:(int -> int)` 를 받는다. 서버는 domain 마다 `Random.State.t` 하나를 둔다(`workspace_lease_acquisition.ml` 과 같은 방식). 시험은 정해진 값을 주는 `draw` 를 넣는다.

### 3.4 lane 의 정체는 적힌 고리다

`Librarian_memory_lane.t` 는 걷는 순서가 바뀌면 다른 lane 으로 본다. 그 값이 답과 크기 사실이 아직 유효한지 정한다. Curator 좁히기도 `lane_slots` 가 다르면 기억을 비운다.

그래서 걷기마다 돌린 순서는 이 둘에 닿지 않는다.
- 정체는 적힌 고리와 `order` 로 정한다. 돌리기는 정체를 정한 뒤, 걷기 안에서만 한다.
- `order` 를 바꾸면 정체가 한 번 바뀐다. 기억이 한 번 비워진다. 걷기마다 비워지지는 않는다.

### 3.5 쉼과 held 는 들어간 뒤에 그대로 적용한다

`RFC-exact-lane-walks-one-slot-list` §3.5 의 1단계 「적힌 순서에서 시작한다」는 「들어간 슬롯에서 한 바퀴 돈 순서에서 시작한다」가 된다. `fixed` lane 에서 둘은 같다. 나머지 단계는 그대로다.
- 뽑은 슬롯이 쉬는 슬롯이면 안정 분할이 뒤로 보낸다. 쉬지 않는 슬롯이 먼저 불린다.
- 뽑은 슬롯이 provider 가 말한 시각 전이면 이번 걷기에서 부르지 않는다.
- 그 RFC §3.5 의 2단계 「Keeper 선호 순서」는 지금 코드에 없다. 생기면 들어간 뒤에 입힌다.

### 3.6 run 기록과 슬롯 실측

**기록하는 곳.**
- `Exact_lane_run_registry` 는 Librarian(working-context), HITL, Board, Candle 만 기록한다.
- 판정 lane 은 따로 `Verification_run_registry` 에 남고, 거기에는 판정한 런타임(`evaluator_runtime`)만 있다. 슬롯 관측이 없다.
- `librarian_memory` 와 Curator 는 run 을 남기지 않는다. 그 lane 의 RFC 들이 정한 것이다.

그래서 판정 run 기록에 슬롯 관측(`Exact_lane_slot_observation.t list`)과 `walk_entry` 를 더한다(5장 2층). `librarian_memory` 와 Curator 는 이번 범위에서 지금 상태만 보인다.

**기록 형식.** run 줄의 디코더는 모르는 필드를 거절한다. `walk_entry` 는 필수 필드로 더하고, 파일은 v8 로 hard cut 한다. 걷지 않은 run(서버 재시작으로 다시 적힌 줄)은 `walk_entry = No_walk` 다. 그래서 기록의 타입은 3.3 의 둘에 `No_walk` 를 더한 것이다.

**실측 칸.** 기존 `slot_states` 에 칸을 더한다. 새 projection 을 따로 만들지 않는다.

| 칸 | 뜻 |
|---|---|
| `runs` | 집계에 쓴 run 수. 화면은 「최근 N건」으로 쓴다 |
| `entered` | `Drawn` 으로 이 슬롯에 들어간 run 수 |
| `called` | 요청을 실제로 보낸 방문 수. `Dispatch_started` 에 닿은 관측이다 |
| `passed` | 보내지 않고 지나간 방문 수. 자리가 꽉 찼거나 provider 가 말한 시각 전이었다 |
| `answered` | 이 슬롯이 답한 run 수 |
| `failed` | 결과 종류(`unresolved`, `admission_rejected`, `execution_failed`, `cli_failed`, `semantic_rejected`)별 수 |
| `median_ms` | 답한 방문의 시작~끝 중앙값. 답이 없으면 `null` |
| `last_outcome_at` | 마지막 방문이 끝난 시각 |

- 숫자는 기록에서 센 값이다. 점수나 순위로 바꾸지 않고, 순서를 자동으로 바꾸지도 않는다. 운영자가 숫자를 보고 고리를 고친다.
- `Random_entry` 가 고르게 들어갔는지는 `entered` 로 본다.

### 3.7 화면과 저장

작업은 「모델」 화면의 「내부 작업」에서 보고 고친다([모델 안내서](../guides/models.md)). `order` 와 3.6 의 실측 칸은 그 작업의 줄에 나온다. 저장은 작업을 고치는 요청이 `order` 를 같이 받는다.

### 3.8 함께 바꾸는 곳

- `Query.modelSettings` 의 작업과 `/api/v1/runtime/resolved` 의 `exact_lanes` 가 `order` 를 낸다. 대시보드 디코더와 TUI 디코더는 값을 엄격하게 읽으므로 서버와 같은 PR 에 들어간다.
- preset(`prompt_preset.ml`)이 exact lane 의 `order` 를 담고 비교한다.
- run 의 `walk_entry` 를 GraphQL(`graphql_api.ml`), 대시보드 lane run 질의, TUI lane run 상세가 읽는다.
- 첫 설정은 바꾸지 않는다. `order` 가 없으면 `fixed` 다.
- Fusion 자리(`fusion_seat.ml`)는 Keeper 가 쓰는 순서를 적힌 대로 걷는다. 순서는 바뀌지 않으므로 그대로다.

### 3.9 만들지 않는 것

- **Keeper 가 쓰는 순서의 랜덤**: 3.2.
- **가중치 분배**: constitution `magic_number`.
- **「N초 기다렸다 다음 슬롯」 같은 시간 손잡이**: 실패하면 바로 다음 슬롯으로 간다. 시간으로 행동을 막는 게이트는 constitution `budget_gate` 가 금한다. 화면은 실제 값(제공자 timeout, provider 가 말한 해제 시각)만 보인다.
- **지연·비용으로 자동 정렬**(LiteLLM 의 `latency-based-routing`, OpenRouter 의 `sort`): 점수로 순서를 바꾸는 일이다. 운영자가 3.6 의 숫자를 보고 고리를 고친다.

## 4. 이미 저장된 데이터

- `order` 키가 없는 표는 `fixed` 로 읽는다. 지금 파일은 그대로 뜬다.
- exact lane 파서는 모르는 키를 거절한다. 옛 binary 는 exact 표의 `order` 키를 거절한다. 배포는 새 binary 를 먼저 설치하고, 그 뒤 운영자가 `order` 를 적는다. 옛 binary 로 되돌리려면 그 키를 먼저 지운다.
- exact run 기록: `exact-lane-runs-v7.jsonl` → v8 hard cut. 옛 파일은 읽지 않는다. changelog 에 `Fresh state required` 로 적는다.
- 판정 run 기록: 슬롯 관측과 `walk_entry` 를 더하는 PR 이 그 저장 형식의 hard cut 을 같이 적는다.
- preset: `order` 를 담는 PR 뒤로 옛 preset 은 운영자가 한 번 다시 쓴다. 호환 reader 는 만들지 않는다.

## 5. 나눠 올리는 순서

슬롯 목록을 하나로 줄이는 hard cut 은 2026-12-19 에 끝났다(#60825). 그래서 「hard cut 뒤에 한다」는 전제를 2026-12-24 에 뺐다.
CLI 슬롯을 안 보여 주던 옛 화면은 #62206 이 지웠다. 그 결함을 적은 1.1 의 목록과 0층도 함께 뺐다.

1. **exact 분배와 기록.** `exact_order` 와 `order` 키, `walk_entry`, `Exact_lane_slots.walk` 의 뽑기, run 기록 v8, `Query.modelSettings` 와 `/api/v1/runtime/resolved` 의 `order`, 대시보드·TUI 디코더, preset, GraphQL.
2. **판정 run 기록의 슬롯 관측.** verifier 의 뽑기와 기록.
3. **슬롯 실측.** `slot_states` 의 칸.

## 6. 정한 것

- **Q1. 랜덤을 넣는가?** — 정함(사용자, 2026-12-19). exact lane 에 넣는다. 같은 요청이 매번 다른 슬롯으로 가면 「어느 슬롯이 잘 답하나」를 재기 어렵다는 반론이 있었다. 그래서 들어간 슬롯을 기록하고(3.6) 슬롯마다 들어간 수를 보인다.
- **Q2. Keeper 가 쓰는 순서에도 넣는가?** — 정함(사용자, 2026-12-19). 넣지 않는다(3.2).
- **Q3. 목록을 섞는가, 들어가는 자리만 뽑는가?** — 이 RFC 의 제안. 자리만 뽑는다(3.1).
- **Q4. 실측 창은 시간인가 건수인가?** — 이 RFC 의 제안. 남아 있는 run 기록 전체다. 시간 창을 두면 시간으로 숫자를 지우게 된다.

## 7. 다루지 않는 것

- Keeper 의 턴을 칸마다 센 실측.
- `librarian_memory`·Curator 의 run 기록. 그 lane 의 RFC 들이 기록하지 않기로 했다.
- 판정 lane 의 예약 재시도 시각. 지금 그 값을 알려 주는 API 가 없다.
- 계정의 시간 한도(`exact-body-timeout-s`) 편집.

## 8. 검증

- **순서 시험**: `Exact_fixed` 와 `Exact_random_entry` 마다, 정해진 `draw` 를 넣으면 들어간 슬롯에서 한 바퀴 도는 순서가 나온다. 슬롯 하나짜리 lane, 뽑은 슬롯이 걷는 목록에 없는 경우(시계 방향 다음 슬롯)를 적는다.
- **한 번 뽑기**: 한 걷기에서 `draw` 가 한 번만 불리고, 걷기와 run 기록이 같은 `walk_entry` 를 본다.
- **정체**: `random_entry` lane 을 여러 번 걸어도 `Librarian_memory_lane.t` 와 Curator 의 `lane_slots` 가 바뀌지 않는다. `order` 를 바꾸면 한 번 바뀐다.
- **쉼과 함께**: 뽑은 슬롯이 쉬는 슬롯이면 쉬지 않는 슬롯이 먼저 불린다. provider 가 말한 시각 전의 슬롯은 부르지 않는다.
- **Keeper 가 쓰는 순서**: `[runtime.orders.*]` 에 적은 `order` 는 로드가 거절한다.

## 9. 참고한 것

- LiteLLM Router: 기본 전략 `simple-shuffle` 은 rpm·tpm·`weight` 로 가중한 무작위다. 값이 없으면 고르게 뽑는다. cooldown 중인 deployment 는 후보에서 빠진다(https://docs.litellm.ai/docs/routing, 2026-12-19 확인). masc 는 가중치를 두지 않고, 쉬는 슬롯을 빼지 않고 뒤로 보낸다.
- OpenRouter provider routing: 기본은 최근 실측(가격, 처리량, 첫 토큰 시간, 신뢰도)으로 몫을 정하고 그 몫으로 가중한 무작위다. `order` 는 적힌 순서대로 시도하고, `sort` 는 가격·처리량·지연으로 줄 세운다(https://openrouter.ai/docs/guides/routing/provider-selection, 2026-12-19 확인). masc 는 실측을 보여 주되 순서는 운영자가 정한다.
- `RFC-exact-lane-walks-one-slot-list` §3.5(순서), §3.10(verifier).
- `Runtime_lane.Spread_by_keeper`: MD5 앞 16비트로 정하는 결정적 회전.
