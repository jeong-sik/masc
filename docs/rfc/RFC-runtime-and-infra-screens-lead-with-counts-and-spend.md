---
rfc: "runtime-and-infra-screens-lead-with-counts-and-spend"
title: "Runtime·Infra 화면은 「몇 개 중 몇 개·얼마나」를 장부와 같은 숫자로 먼저 보인다"
status: Draft
created: 2026-12-05
updated: 2026-12-05
author: claude
supersedes: []
superseded_by: null
related: []
---

# RFC runtime-and-infra-screens-lead-with-counts-and-spend: Runtime·Infra 화면은 「몇 개 중 몇 개·얼마나」를 장부와 같은 숫자로 먼저 보인다

- 상태: **초안.** 구현은 이 RFC 위에 쌓은 층에 있다(§5). 운영자가 정할 것은 정했다(§6).
- 출발점은 운영자가 12-05 에 Runtime → Quotas 화면을 보고 한 말이다.
  - 경로가 보이고 정보가 너무 많아서 읽히지 않는다.
  - 알고 싶은 것은 몇 개 중 몇 개가 얼마나 돌고 있는지다.
  - 남은 용량을 차트로 보고 싶다.
  - Infra 화면도 같은 기준으로 정리하고 싶다.
- 화면을 따라가다 런타임별 24시간 기록이 Agent Core 턴의 마지막 요청만 세는 결함을 찾았다(#57313). 이 RFC 는 그 고침도 정한다.
- 코드 좌표는 `origin/main` `0cf7efaaa87` 에서 읽었다. 실측은 운영 설치본 하나의 장부와 HTTP 응답으로 했다. 이 저장소는 공개라서 운영 수치는 싣지 않고 방법과 결론만 적는다.
- 결론을 모르는 검토자가 이 문서의 코드 주장을 반박해 보았다. 틀린 주장과 빠진 경우는 이 판에서 고쳤다.

## 읽기 전에 — 말의 뜻

| 말 | 뜻 |
|---|---|
| 턴 | Keeper 가 한 번 일하는 단위. decision 기록 하나 |
| 읽기 | 턴 안에서 런타임이 보고한 사용량 하나. Agent Core 는 제공사 요청마다, 공식 클라이언트는 클라이언트 턴마다 하나 |
| 턴 읽기 | 성공한 턴의 마지막 읽기. 장부에 `resolved_delta` 행(턴 행)으로 남고 decision 과 짝을 짓는다 |
| attempt 행 | 턴 읽기가 아닌 읽기. 장부의 `resolved_attempt_delta` 행 |
| 장부 행이 없는 턴 | 턴 행이 장부에 닿지 못한 decision. 다음 실행이 그 턴의 읽기를 attempt 행으로 정산한다 |
| 런타임별 기록 | `GET /api/v1/runtime/metrics`. Quotas 탭의 24시간 목록이 읽는다 |
| 모델별 기록 | `GET /api/v1/models/metrics`. Efficiency 탭이 읽는다 |
| 슬롯 풀 | 동시 요청 허용량을 함께 쓰는 런타임 묶음. `Provider_admission` 의 scheduler 하나 |
| 창 | 제공사가 한도를 재는 시간 구간(5시간, 7일 같은 것). 사용 % 와 리셋 시각만 알려 준다 |

## 0. 요약

- 사람이 이 화면에서 묻는 것은 넷이다.
  - 지금 몇 개 중 몇 개를 쓸 수 있나.
  - 한도가 얼마 남았고 언제 풀리나.
  - 토큰을 얼마나 쓰고 있나.
  - 지금 요청이 몇 개 돌고 있나.
- 지금 Quotas 화면은 계정 카드를 격자로 깐다. 카드마다 자격 증명 경로·이메일·버튼이 붙는다. 위 숫자 칸은 계정 수와 런타임 수를 같은 「Runtime」 이름으로 섞는다.
- 토큰 숫자는 틀리다. 런타임별 기록은 Agent Core 턴의 마지막 요청만 센다(§1.2). 시간 버킷에는 토큰 합계가 없다(§1.3).
- 이 RFC 는 다섯 가지를 정한다.
  1. **D1** 런타임별 기록은 attempt 행을 그 런타임으로 센다. 토큰과 캐시는 모든 읽기로 한 번씩 세고, 턴 수·성공·오류·지연·비용은 decision 으로 센다.
  2. **D2** 버킷에 입력·캐시 읽기·출력 토큰 합계를 싣는다. 런타임별 기록에 1시간 버킷을 붙인다.
  3. **D3** 서버가 슬롯 풀을 풀마다 한 번 내보낸다. 풀은 서버 안에서 키로 비교해 묶고, 키는 내보내지 않는다.
  4. **D4** Quotas 화면을 네 부분으로 다시 그린다. 요약 막대, 남은 한도 막대 목록, 시간당 토큰 막대, 지금 도는 요청 순서다. 경로·이메일·버튼은 상세 서랍으로 옮긴다.
  5. **D5** Infra 세 탭을 같은 규칙으로 정리한다.

## 1. 지금 무엇이 틀리나

### 1.1 Quotas 화면

- 위 숫자 칸 넷이 단위를 섞는다. 계정 수와 런타임 수가 둘 다 「Runtime」으로 불린다.
- 계정 카드는 격자로 깔리고, 카드마다 자격 증명 경로, 이메일, 다시 인증·설정 버튼이 붙는다.
- 잔액을 보고하지 않는 계정 카드는 같은 「잔액 미확인」 문구를 여러 번 되풀이한다. 화면의 상당 부분이 이 카드로 찬다.
- 24시간 목록의 「호출」 열은 실제로는 턴 수다. 공식 클라이언트는 한 턴이 요청 여러 번이라, 한 「호출」의 입력이 문맥 한도보다 크게 나온다.
- 차트가 없다. 「몇 개 중 몇 개」는 숫자 칸에만 있고, 남은 한도는 카드 안의 문장에만 있다.

### 1.2 런타임별 기록이 Agent Core 턴의 마지막 요청만 센다 (#57313)

장부에 쓰는 쪽:
- 성공한 턴: `Keeper_turn_spend.resolve_turn`(`lib/keeper/keeper_turn_spend.ml:269`)이 마지막 시도의 마지막 읽기를 턴 읽기로 고른다.
  - 턴 읽기는 `resolved_delta` 행이 된다.
  - 같은 시도의 앞선 읽기와 앞선 시도의 읽기는 `Keeper_turn_spend_ledger.write` 를 거쳐 attempt 행이 된다(`lib/keeper/keeper_unified_turn_success.ml:759`).
- 다음 턴은 `Keeper_turn_spend_commit.commit` 으로 모든 읽기를 attempt 행으로 쓴다(`lib/keeper/keeper_turn_spend_commit.ml:62`).
  - 실패한 턴.
  - 입력을 기다리며 오류로 멈춘 턴(`lib/keeper/keeper_unified_turn.ml:827`).
  - 직결 lane 이 성공 길 밖으로 끝낸 턴(`lib/keeper/keeper_turn.ml:915`). 이 출구들은 decision 을 쓰지 않는다.
- 정산되지 않은 턴은 다음 실행이 같은 방식으로 쓴다(`lib/keeper/keeper_unsettled_spend.ml:174`).
- attempt 행은 `runtime_id` 를 JSON 에 적는다(`lib/keeper/keeper_turn_spend_ledger.ml:51` 의 `~runtime_attempt`). 그러나 행 타입 `Cost_ledger.attempt_reading`(`lib/cost_ledger/cost_ledger.mli:35`)에는 이 필드가 없다.

읽는 쪽:
- 장부에만 있는 행은 `executed_runtime_id = None`, `outcome = Success` 로 읽힌다(`lib/model_inference_metrics/model_inference_metrics_parser.ml:435`).
- 런타임별 기록은 `executed_runtime_id` 가 없는 행을 런타임 행에서 빼고 `unattributed_entries` 로만 센다(`lib/model_inference_metrics/model_inference_metrics_json.ml:343`).
- 짝을 지은 턴의 토큰은 decision 에서 온다(`model_inference_metrics_reader.ml:276`). 짝이 없는 decision 도 자기 토큰을 그대로 갖는다.

그래서:
- Agent Core 런타임의 토큰은 턴마다 마지막 요청 하나만 남는다. 도구를 여러 번 부르는 런타임일수록 작게 보인다.
- 캐시 히트도 마지막 요청으로만 계산된다. 운영 설치본에서는 마지막 요청의 캐시 히트가 앞선 요청보다 높아서, 런타임 캐시 히트가 실제보다 높게 보였다.
- `cost_ledger.mli` 의 `Resolved_attempt_delta` 설명은 실패한 턴의 시도, 뒤 시도가 대체한 시도, 커밋 전에 서버가 멈춘 시도만 말한다. 성공한 시도의 앞선 읽기도 이 행이 된다는 말이 없다.

운영 설치본 하루치 장부로 확인한 것:
- 요청별 원본 행(`raw_observation`, per_request) 합은 `resolved_delta` + attempt 행 합과 같다. 같은 요청을 두 번 쓴 행은 없다.
- 성공한 턴에서 decision 의 `agent_core_turn_ordinal` 은 앞선 attempt 행들의 바로 다음 번호다.
- attempt 행의 대부분은 실패한 재시도가 아니라, 성공한 시도 안에서 앞서 보낸 요청이다.
- 장부에 남은 attempt 행은 하나도 빠짐없이 `runtime_id` 를 갖는다.
- 하루 동안 성공한 decision 은 모두 턴 행과 짝을 지었다. 입력·출력·캐시 읽기 토큰도 짝지은 턴 행과 같았다. 그래서 짝지은 턴의 토큰은 그 턴의 마지막 읽기다.

모델별 기록(Efficiency 탭)은 같은 행을 이름이 가려진 `runtime` 칸 하나로 묶는다. attempt 행의 `model` 이 `runtime_lane_label` 이라서다(`lib/keeper/keeper_hooks_agent_core_response_metrics.ml:59`). 이 RFC 는 이것을 고치지 않는다(§7).

### 1.3 시간 버킷에 토큰이 없다

- `bucket_metric`(`lib/model_inference_metrics/model_inference_metrics_entry.ml:56`)은 턴 수·성공·오류·지연·비용·캐시 비율을 싣는다. 토큰은 캐시를 함께 보고한 행의 입력·캐시 읽기 합(`b_cached_input`)뿐이다. 캐시를 보고하지 않은 행의 입력과 모든 출력은 버킷에 없다.
- TUI 버킷 디코더는 이미 `input_tokens`·`output_tokens`·`cache_read_tokens` 를 읽는다(`lib/masc_tui/protocol/wire_runtime.ml:1208`). 서버가 이 필드를 보내지 않아 늘 비어 있다.
- 런타임별 기록은 버킷이 늘 비어 있다(`model_inference_metrics_aggregate.ml:227` 의 `buckets = []`).
- Efficiency 의 「Token Velocity」 그래프는 이름과 달리 버킷당 요청 수를 그린다.
- 그래서 시간당 토큰 소비를 어느 화면도 보일 수 없다.

### 1.4 슬롯은 런타임마다 되풀이된다

- `runtime_admission_json`(`lib/server/server_dashboard_http_runtime_info.ml:1589`)은 Agent Core 런타임마다 scheduler snapshot 을 싣는다. 같은 scheduler 를 쓰는 런타임은 같은 숫자를 되풀이한다.
- 어느 런타임끼리 scheduler 를 함께 쓰는지는 싣지 않는다. 화면이 제공사 이름이나 같은 숫자로 묶으면 추측이 된다.
  - `admission_account` 를 선언하지 않은 런타임은 종류·URL·키가 모두 같아야 한 풀이다. 키가 다르면 같은 제공사도 다른 풀이다.
  - `admission_account` 를 선언하면 URL 과 키에 상관없이 그 계정 이름이 풀을 정한다(`packages/agent_core/lib/llm_provider/provider_admission_state.ml:16`).
- 대시보드가 받는 선언 `api_declaration`(`lib/runtime/runtime_account_access.ml:995`)은 키를 지운 사본이다. 이것으로 `Provider_admission.same_endpoint` 를 부르면 키가 다른 런타임도 같은 풀로 나온다.

### 1.5 Infra 세 탭

- Sandboxes:
  - 원시 코드(`observation_only`, `low_disk_space`, `apple_container · net:inherit`), 마운트 경로, epoch 초가 본 화면에 그대로 보인다.
  - 모든 행이 같은 값인 열이 있다. 화면을 차지하지만 아무것도 가르지 않는다.
  - 비어 있는 Docker 표가 머리글째 그려진다.
  - 손대야 할 디스크 경고가 맨 아래에 있다.
- Repos: 대체로 읽힌다. 로컬 경로가 본 화면에 보인다.
- Logs:
  - LOG 와 EVT 가 한 배열에 섞이고 1,000줄에서 잘린다(`logs-tab.ts:40`, `:101`). EVT 가 몰리면 LOG 줄이 밀려 나간다.
  - 시각은 ISO 문자열을 잘라 UTC 로 보인다(`logs-tab.ts:80`, `:261`). 다른 화면은 브라우저 시간대다.

## 2. 근거

출처는 모두 2026-12-05 에 읽었다. 논문 수치는 PDF 원문에서 다시 찾아 확인했다.

### 2.1 다른 제품

- **한도:** Claude 앱과 Claude Code 는 창마다 막대 하나와 리셋 시각을 보인다(5시간 세션, 주간 한도) [1][2].
- **사용량:**
  - OpenAI 사용량 대시보드는 막대와 선을 바꿔 가며 1일·1시간·1분 버킷으로 본다. 캐시 입력은 따로 된 계열이다 [3].
  - Anthropic Console 은 분당 입력 토큰의 시간별 최댓값을 분당 한도와 같이 그린다 [4].
- **캐시:** Claude 는 「입력의 몇 %가 캐시」를 한 줄 문장으로 보인다 [1][2].
- **도넛:** Datadog 만 모델별 비중에 도넛을 쓴다 [5]. 한도나 캐시를 도넛으로 그린 제품은 찾지 못했다.

### 2.2 막대인가 원인가

- **정확도:** 각도로 읽는 원은 같은 기준선 위의 위치보다 판단 오차가 1.96배다 [6, p. 541]. 재현 실험에서도 약 2배였다 [7].
- **도넛과 원:** 정확도가 같다 [8].
- **한눈에 읽기:**
  - 두 값 중 큰 쪽 고르기: 막대 <300ms, 도넛 <220ms, 동심원 막대 <1,780ms [9]. 값 하나를 한눈에 보는 데는 도넛도 빠르다. 창을 동심원으로 겹치면 약 6배 느리다.
  - 목표 대비 진행률 하나 읽기: 막대 318ms, 링 397ms. 오차는 24% 대 26% 다 [10, 표 4–5].
- **하루 패턴:** 시계 모양 원형 차트보다 일직선 막대가 더 정확하고 빨랐다(n=92) [11].
- **결론:** 이 화면은 모집단 둘(Keeper 가 쓰는 런타임, 전체 런타임)과 계정·창 여럿을 견준다. 그래서 같은 기준선 위의 막대를 쓴다. 작은 상태는 막대에서도 얇으니 숫자 라벨을 붙인다.

### 2.3 캐시 히트 계산

- 제공사마다 입력 필드에 캐시가 들어 있는지가 다르다.
  - Anthropic 만 빼고 보고한다 [12].
  - OpenAI·Gemini·DeepSeek·Mistral·Kimi 는 넣어서 보고한다 [13]–[16][18]. Z.AI 는 문서 예시와 계산식으로만 그렇게 보인다 [17].
- masc 는 모두 「캐시를 넣은 입력」으로 맞춘다.
  - `backend_anthropic.ml` `usage_of_wire_counts` 가 캐시 쓰기와 읽기를 더한다.
  - `anthropic_stream.ml` 은 누계를 더하지 않고 바꿔 넣는다(#28903).
  - `backend_openai_parse.ml` 은 캐시 필드 셋 중 하나만 읽는다.
  - Gemini 경로는 캐시를 더하지 않는다.
- 히트율은 `캐시 읽기 ÷ 입력` 이고, 캐시를 함께 보고한 행끼리만 짝지어 계산한다(`cached_input_of_entries`).
- 계산식은 맞다. 틀린 것은 대상이다(§1.2).

### 2.4 버킷 단위

- Anthropic 과 OpenAI 의 사용량 API 는 같은 세 단위를 준다 [4][13]:
  - 1분: 최대 1,440개 = 24시간
  - 1시간: 최대 168개 = 7일
  - 1일: 최대 31개
- 분당 속도는 분당 한도 옆에 둘 때 쓸모 있다. 구독 계정의 창은 % 만 알려 주니, 토큰 수로 「남은 양」을 만들 수 없다.
- 그래서 24시간은 시간당 막대로 그리고, 분당 값은 툴팁의 평균으로만 둔다.

### 출처

1. Claude 사용량 문서. https://claude.com/docs/government/account/usage
2. Claude Code 비용 문서. https://code.claude.com/docs/en/costs.md
3. OpenAI API usage dashboard. https://help.openai.com/en/articles/10478918-api-usage-dashboard
4. Anthropic rate limits · usage and cost API. https://platform.claude.com/docs/en/api/rate-limits · https://platform.claude.com/docs/en/manage-claude/usage-cost-api
5. Datadog LLM Observability. https://docs.datadoghq.com/llm_observability/monitoring/
6. Cleveland & McGill (1984). Graphical Perception. JASA 79:531–554.
7. Heer & Bostock (2010). Crowdsourcing Graphical Perception. CHI.
8. Skau & Kosara (2016). Arcs, Angles, or Areas. EuroVis.
9. Blascheck et al. (2019). Glanceable Visualization. IEEE TVCG (InfoVis 2018). https://www.microsoft.com/en-us/research/uploads/prod/2018/08/GlanceableVis-InfoVis2018.pdf
10. Blascheck et al. (2023). 진행률 막대·링 비교 연구, 표 4–5. https://tingying-he.github.io/assets/publications/papers/Blascheck_2023_Studies.pdf
11. Waldner et al. (2019). Linear vs. radial time charts. https://arxiv.org/abs/1907.13534
12. Anthropic prompt caching. https://platform.claude.com/docs/en/build-with-claude/prompt-caching
13. OpenAI prompt caching · usage API. https://developers.openai.com/api/docs/guides/prompt-caching
14. Gemini generateContent. https://aistudio.google.com/api-reference/generate-content
15. DeepSeek chat completion. https://api-docs.deepseek.com/api/create-chat-completion
16. Mistral prompt caching. https://docs.mistral.ai/studio-api/conversations/advanced/prompt-caching
17. Z.AI cache. https://docs.z.ai/guides/capabilities/cache
18. Kimi chat. https://platform.kimi.ai/docs/api/chat

## 3. 결정

### D1 런타임별 기록은 모든 읽기를 한 번씩 센다

- `Cost_ledger.attempt_reading` 에 `runtime_id : string` 을 더한다. 디코더는 이 필드를 요구한다.
  - 장부 형식은 바뀌지 않는다. 같은 이름의 필드를 같은 값으로 적고, JSON 키 순서만 바뀐다.
  - 운영 설치본 장부의 attempt 행은 모두 이 필드를 갖고 있다. 옛 행을 위한 reader 는 만들지 않는다(hard cut). 이 필드가 없는 행은 디코드 오류가 되어 셈에서 빠지고 `cost_read` 진단에 보인다.
  - 이 레코드를 만드는 곳은 디코더(`cost_ledger.ml`), `Keeper_turn_spend_ledger.write`, 시험 둘(`test_cost_token_decouple.ml`, `test_keeper_efficiency.ml`)이다. 원시 JSON 으로 attempt 행을 쓰는 픽스처 둘(`test_model_inference_metrics.ml`, `test_masc_cost_goal.py`)에도 필드를 더한다.
  - 디코더를 쓰는 다른 곳(`bin/masc_cost.ml`, keeper_efficiency, keeper_unsettled_spend 등)도 이 필드가 없는 행을 읽지 않는다. 미정산 읽기 스캔(`keeper_unsettled_spend.ml:24`)은 읽지 못한 행에서 멈추지 않는다. 그래서 필드가 없는 attempt 행이 어떤 Keeper 의 가장 새 정산 행이면, 이미 정산한 원본 행을 다시 정산할 수 있다. 운영 설치본에는 그런 행이 없다.
- 읽은 행을 무엇으로 세는지 타입(`counted`)으로 단다. 문자열이나 bool 로 가르지 않는다.
  - `Turn`: 턴 행과 짝을 지은 decision.
  - `Turn_without_ledger_row`: 턴 행이 장부에 없는 decision. 두 길로 생긴다.
    - decision 을 쓴 뒤(`keeper_unified_turn_success.ml:656`) Owner 메타 커밋이 실패하면 예외로 빠져나가 턴 행을 쓰지 않는다(`:710`, `:425`).
    - 턴 행 append 가 실패한다(`:735`).
    - 다음 실행은 Keeper 의 가장 새 정산 행보다 새 원본 행을 attempt 행으로 정산한다(`:724`). 그래서 이 decision 의 토큰까지 더하면 같은 요청을 두 번 센다.
    - 턴 행만 실패하고 같은 턴의 다른 attempt 행이 들어가면, 마지막 읽기의 원본 행은 그 행보다 오래되어 정산되지 않는다(#47973). 이 읽기는 이 셈에서도 빠진다.
  - `Reading`: attempt 행. 그 시도를 돌린 런타임(`runtime_id`)으로 센다.
  - 가르는 기준은 두 가지다. 행의 `inference_key` 가 `Attempt_inference` 면 읽기다. 그 밖에는 새 필드 `ledger_row`(`Own_ledger_row | No_ledger_row`)로 가른다.
  - 셋 다 아닌 행은 `unattributed_entries` 로 센다. 짝 없는 턴 행, 수동 CLI 행(`bin/masc_cost.ml:61`), 응답한 런타임을 모르는 decision 이 여기에 든다.
- 런타임별 기록은 이렇게 센다.
  - 턴 수·성공·오류·지연·도구 호출·`recent_entries`·비용: 두 가지 턴으로.
  - 토큰 합계(입력·출력·캐시 읽기·캐시 쓰기)와 캐시 짝(`cached_input`): 턴 행이 있는 성공한 턴과 모든 읽기로.
  - 읽는 쪽은 실패한 decision 의 토큰을 읽지 않는다(`model_inference_metrics_parser.ml:209`). 실패한 턴의 읽기는 모두 attempt 행에 있으니 빠지는 것이 없다.
- 비용은 바꾸지 않는다. attempt 행은 보고받지 못한 비용을 `0.0` 으로 적고(`keeper_usage_resolution.ml:73`), decision 은 `null` 로 적는다. 장부 디코더가 「알려진 0」과 「보고 없음」을 가르기 전에 읽기의 비용을 더하면, 합계가 완전해 보이지만 모자란다(§7).
- 응답에 런타임마다 `reading_count` 를, 위에 `attributed_readings` 를 더한다. `attributed_entries` 는 턴 수다. 셋을 더하면 읽은 행 수다.
- 모델별 기록은 바꾸지 않는다. 모든 행을 `Turn` 으로 센다.
- 런타임별 기록을 읽는 곳은 대시보드 Pulse·Quotas 와 TUI 다. 둘 다 키로 필드를 찾고 모르는 필드는 무시한다(`dashboard/src/workspaces/runtime/quota-scope-view.ts:246`, `lib/masc_tui/protocol/wire_runtime.ml:1514`). 있던 이름은 바꾸지 않는다. 원래 빠졌던 몫이 들어오니 토큰 값은 커진다.
- `cost_ledger.mli` 의 `Resolved_attempt_delta` 설명을 코드에 맞춰 고친다.
- 시험(장부 픽스처 하나):
  - 다른 런타임에서 한 번 실패한 뒤 요청 셋으로 답한 턴, 읽기 둘로 실패한 턴, 턴 행이 장부에 닿지 못해 읽기 하나로 정산된 턴을 넣는다.
  - 런타임 행의 토큰은 요청마다 한 번씩 더한 합이다. 턴 수는 3(성공 2, 오류 1)이다. 실패한 첫 시도의 런타임은 턴 0, 읽기 1 이다.
  - 런타임 행 토큰의 합이 원본 per_request 행의 합과 같다. 이 비교가 두 번 세기와 빠뜨리기를 함께 잡는다.
- 결과마다 정산 길을 확인했다.
  - `Checkpoint`: 성공 길을 탄다. 턴 행을 쓰고 decision 과 짝을 짓는다.
  - 입력 대기에는 두 길이 있다.
    - 실행이 오류로 멈추면 모든 읽기를 attempt 행으로 쓰고 decision 은 쓰지 않는다(`keeper_unified_turn.ml:827`).
    - 실행이 입력 대기 결과를 돌려주면(`lib/runtime/runtime_agent.ml:1827`) 성공 길을 탄다. 마지막 provider 턴 번호가 없어서(`runtime_agent.ml:45`) 턴 행을 쓰지 않는다. 그 읽기는 다음 실행이 정산한다(`keeper_unified_turn_success.ml:751`).
    - 둘째 길의 decision 은 결과를 `success`, 번호를 `null` 로 적는다(`keeper_unified_metrics_decision.ml:378`). 읽는 쪽은 이 행을 스키마 위반으로 거절하고, 이 행이 창 안에 있는 동안 런타임별 기록 전체가 `unavailable` 이 된다.
    - 운영 설치본 decision 기록에는 둘째 길로 적힌 행이 없다. 이 RFC 는 고치지 않는다(§7).

### D2 버킷에 토큰을 싣는다

- `bucket_metric` 에 `b_input_tokens`, `b_output_tokens`, `b_cache_read_tokens : int option` 을 더한다.
  - JSON 이름은 TUI 가 이미 읽는 `input_tokens`, `output_tokens`, `cache_read_tokens` 다. 대시보드 타입도 앞의 둘을 선택 필드로 갖고 있다(`dashboard/src/workspaces/runtime/types.ts:420`).
  - `b_cached_input` 은 캐시를 함께 보고한 행만 담고, 새 필드는 값을 보고한 모든 행을 담는다. 시간당 막대의 「나뉘지 않은 입력」은 둘의 차이다.
  - 각 기록의 합계와 같은 행을 더한다. 모델별 기록은 성공한 행이고, 런타임별 기록은 D1 의 규칙을 따른다.
  - 그 버킷에 값을 보고한 행이 없으면 `None` 이다.
  - 버킷 비용은 지금처럼 턴만 센다.
- 런타임별 기록에 60분 버킷을 붙이고 응답에 `bucket_minutes` 를 싣는다. 창은 지금처럼 1,440분이다. 버킷 크기는 `window_minutes` 옆 상수로 둔다(`lib/server/server_runtime_metrics.ml`).
  - 행은 장부에 적힌 시각의 버킷에 든다. attempt 행과 턴 행은 정산할 때 적히니, 턴의 토큰은 턴이 끝난 시간에 든다.
  - 원본 행은 응답을 받은 때 적힌다(`keeper_hooks_agent_core_cost_events.ml:308`). 읽는 쪽은 원본 행을 읽지 않는다. 그래서 긴 턴의 토큰은 턴이 걸린 시간만큼 뒤로 밀린다.
  - 버킷은 그 시간에 턴이나 읽기가 하나라도 있으면 만든다. 다음 실행이 정산한 읽기는 턴 없이 버킷에 든다.
- 버킷 함수는 `counted` 를 받는다. 모델별 기록은 지금처럼 모든 행을 `Turn` 으로 넘긴다.
- 모델별 기록의 버킷에도 토큰 필드가 생긴다. 더하기만 한다. TUI 의 24시간 속도 그래프는 Efficiency 속도 표본이 없을 때 모델 버킷을 읽는다(`lib/masc_tui/store/runtime_store.ml:2170`). 버킷에 토큰이 생기면 턴 수·비용 대신 토큰을 그린다(`:2185`).
- 분당 버킷과 7일 창은 이 RFC 에서 만들지 않는다(§7).
- 시험:
  - 요청 셋짜리 턴 하나는 정산 시각의 버킷 하나에 토큰 합과 턴 1 로 든다.
  - 나중에 정산된 읽기만 있는 시간에는 턴 0 과 그 토큰으로 버킷이 생긴다.

### D3 서버가 슬롯 풀을 한 번씩 내보낸다

- 판정 함수는 이미 있다. `Runtime_account_access.same_api_admission_endpoint`(`lib/runtime/runtime_account_access.ml:1095`)는 키가 남은 원본 설정을 비교한다.
  - 허용량 편집기가 같은 scheduler 를 쓰는 실행을 함께 고칠 때 이 함수를 쓴다(`lib/runtime/runtime.ml:3441`).
  - 이 RFC 는 이 함수를 고치지 않고 그대로 쓴다. 사람 키를 빼는 일은 구성원을 고를 때 한다.
- `build_projection` 은 `include_provider_admission` 일 때 `provider_admission_pools` 를 더 싣는다.

```json
"provider_admission_pools": [
  {
    "pool": "pool:1",
    "scope": "process_admission_account",
    "runtime_ids": ["…", "…"],
    "snapshot": { "max_slots": 2, "active": 1, "available": 1, "queue_length": 0 }
  }
]
```

- 풀 이름은 런타임 목록에서 첫 구성원이 나온 순서로 매긴다. 계정 읽기의 `account:N` 과 같은 방식이다(`server_dashboard_runtime_resolved_json.ml:618`). 한 번 읽은 값 안에서만 뜻이 있다.
- 풀 구성원은 허용량을 선언한 운영자 키 Agent Core 실행이다.
  - 허용량은 실행 설정의 `max_concurrent_requests` 로 본다. 바인딩의 `max-concurrent` 가 이 값이 된다(`lib/runtime/runtime_adapter.ml:1468`).
  - 런타임 행의 `enforced_for_runtime` 과 같은 판정이다.
  - 사람 키 실행(`Runtime_account_access.is_person_api`)은 뺀다. 사람 키는 부른 사람마다 주입되니(`runtime_account_access.ml:1102`) 템플릿 설정으로는 풀을 정할 수 없다.
  - 허용량을 선언하지 않은 실행은 같은 키를 써도 admission 을 거치지 않는다(`packages/agent_core/lib/llm_provider/provider_admission.ml:278`). 그 요청은 `active` 와 `queue_length` 에 없다.
- `snapshot` 은 런타임 행처럼 null 을 받는 필드다.
  - 설정을 읽을 때 선언된 허용량마다 scheduler 를 만든다(`lib/runtime/runtime.ml:1119`). 그래서 풀은 요청이 오기 전에도 값이 있다.
  - null 은 「요청 없음」이 아니라 「scheduler 를 찾지 못함」이다.
- 런타임마다 싣는 `provider_admission` 행은 그대로 둔다. Lanes 탭과 TUI 가 읽는다. 풀은 같은 값에서 얻은 파생 값이고 따로 저장하지 않는다.
- 시험:
  - 같은 종류·URL·키 → 풀 하나.
  - 같은 URL 에 키가 다름 → 풀 둘.
  - 서로 다른 URL 이 같은 `admission_account` 를 선언함 → 풀 하나.
  - 사람 키 런타임 → 풀에 없음.
  - 허용량을 선언하지 않은 런타임 → 풀에 없음.

### D4 Quotas 화면

화면은 위에서 아래로 네 부분이다.

```
Runtime · Quotas                                              [새로고침]

┌ 지금 작업 가능 상태 ────┐ ┌ 1턴 평균 토큰 · 24h ──┐ ┌ 7일 최소 동시 가동 Keeper ┐
│ Keeper a/b 가동 [판정]  │ │ X/턴       [캐시 Y%]  │ │ 최소 K기 동시   [여유/주의]│
│ Keeper ██████░░ a / b   │ │ ████▒▒░░              │ │ 일일 안전 예산 ~N턴/일    │
│ 전체   ████████ e / f   │ │ 새 입력·캐시·출력·요청 │ │ 병목 · 산출 근거 (접힘)   │
└─────────────────────────┘ └───────────────────────┘ └───────────────────────────┘

제공사별 가용 상태 및 한도                              가용 u / t 풀 · 표로 보기
  지금 작업 가능 (u)
    ▸ <제공사 풀>  N계정  [a / N 가용]  ▮▮▮▯▯  가용 잔여 p–q%  다음 충원 t  개별 확인
    <단일 제공사>  API 키 [가용]       5시간 ████░░ n% 남음    리셋 2시간 뒤
  소진 · 차단됨 (t - u)
    ▸ <제공사 풀>  M계정  [0 / M 소진]  ▯▯▯    7일 0% 남음     복구 2일 뒤  개별 확인
  한도를 알려 주지 않은 계정 N개 ▸

토큰 · 24시간          입력 X (평균 x/턴) · 캐시 히트 Y% · 출력 Z · 턴 T · 비용 $C
  ▁▂▃▅▇█▇▅▃▂▁▁▂▃▅▆▇█▇▅▃▂▁▁   (시간당 막대: 캐시 읽기 | 새 입력 | 나뉘지 않음)
  런타임별      <제공사 (계정) · 모델>  ██████████████  X1 (x1/턴) · 턴 t1 · 캐시 p1%
                <제공사 · 모델>         ███████         X2 (x2/턴) · 턴 t2 · 오류 e2
                나머지 N개 ▸

지금 도는 요청
  <제공사 (계정) · 모델>  ████  a / m · 대기 q
```

- **상단 3카드 요약 strip:**
  - **지금 작업 가능 상태:** 배정된 Keeper 기준 가동 판정(`작업 가능`·`일부 대기`·`작업 불가`·`런타임 없음`)과 같은 기준선의 분할 막대 두 줄(`Keeper 런타임`, `전체 런타임`). 한 런타임은 키 없음 → 인증 거부 → 쉼 → 속도 제한 순서로 먼저 맞는 상태 하나에 들며, 조각을 누르면 서랍에 목록이 열린다.
  - **1턴 평균 토큰 · 24h (Admin):** 입력·출력을 보고한 행의 `entry_count`로만 나눈 턴당 평균 토큰과 캐시 분리(새 입력·캐시 읽기·미분리), 요청/턴, 활동 Keeper 수(`keeper-costs?window=1440`)를 적는다. `windowMinutes <= 0`이면 기본값으로 대체하지 않고 사용 불가로 표시한다.
  - **7일 최소 동시 가동 Keeper (Admin):** 비이월 창 구간(`[start, end, amountPct]`)의 EDF 이진 탐색으로 풀별 7일 무중단 일일 허용 턴을 구하고, `keeper-costs`의 24h 활동 Keeper 수로 나눈 하한(`floor`)을 표시한다. `keeper-costs`가 실패하거나 활동 Keeper가 0기·미확인이면 일일 턴 예산으로 전환하고 그 사유를 카드 하단에 적는다. 비-Admin 세션에는 두 관리자 카드를 숨기고 한도 섹션의 관리자 전용 안내 한 줄만 둔다.
- **제공사별 가용 상태 및 한도:**
  - 공식 클라이언트 다계정 로그인은 `parseOfficialClient` 닫힌 합타입으로 제공사 풀 한 줄에 접고, 클릭 가능한 비례 미니 셀과 인라인 `개별 확인` 펼침을 둔다.
  - `지금 작업 가능` 풀을 `소진 · 차단됨` 풀보다 위에 둔다.
  - 계정 가용 여부는 `EnrichedQuotaScope.isUsable`을 그대로 따르며, 한 계정의 모든 창을 한 행에 묶는다(`7일 0%`·`5시간 100%` 계정은 소진으로 묶고 미소진 창은 흐리게 표시). 비-% 소진 계정은 `0%` 막대 대신 잔액과 사유를 적는다.
  - `표로 보기`는 창 단위 대신 계정 단위 행을 제공하며 `상태`·`실효 잔여`·`리셋 / 복구`(병목 리셋 또는 복구 시각)·`Keeper` 열로 정렬할 수 있다.
  - 가용하면서 한도 창을 하나도 보고하지 않은 계정은 한 줄로 접는다.
  - **단일 계정 명명:** `scope_id`마다 활성·무보고(silent) 계정을 함께 묶어 이름을 한 번만 정하고(`resolveCanonicalScopeNamings`), `제공사별 가용 상태`·`한도를 알려 주지 않은 계정`·`토큰 · 24시간`·`지금 도는 요청`이 같은 `providerTitleById` / `runtimeProviderTitleById` 맵을 읽는다. 관리자 전용 본 화면의 확장 행·표에서는 원시 연결 해시(`claude_code_<hex>`) 대신 읽힌 로그인 이메일·플랜을 표시하고, 파일 경로·환경변수명·원시 자격 증명 ID·복구 버튼은 서랍에만 둔다.
- **토큰:**
  - 머리줄에 24시간 입력(및 평균 입력/턴)·캐시 히트·출력·턴을 적는다.
  - 비용은 비용을 보고한 행이 하나라도 있을 때만 적는다.
  - 시간당 막대는 입력을 셋으로 쌓는다. 캐시 읽기, 새 입력, 캐시를 보고하지 않아 나뉘지 않은 입력이다.
  - 출력은 입력의 작은 몫이라 막대에서는 거의 보이지 않는다. 툴팁과 표에 숫자로 둔다.
  - 캐시 히트 % 는 막대 위에 겹쳐 그리지 않는다. 축이 둘이 되기 때문이다.
  - 툴팁은 그 시간의 값과 분당 평균을 보인다.
  - 아래에 런타임별 막대 목록을 입력 순으로 상위 8개만 두고 나머지는 접는다.
  - 열 이름 「호출」은 「턴」으로 바꾼다.
- **지금 도는 요청:** D3 의 풀마다 `active / max_slots` 막대와 대기 수를 둔다. `snapshot` 이 null 인 풀은 막대 없이 「읽지 못함」으로 적는다.
- **지우는 것:**
  - 옛 숫자 칸 넷과 카드 격자, 카드 격자용 정렬·필터 조작
  - 본 화면의 원시 연결 해시·파일 경로·환경변수명·복구 버튼
- 차트마다 「표로 보기」를 둔다. 시각은 브라우저 시간대로 적는다.
- 시험:
  - 상태 나누기, 제공사 풀 묶기 및 단일 계정 명명 일치, 턴 경제성·7일 EDF 용량, 시간당 계열 만들기, 풀 행 만들기를 순수 함수로 두고 vitest 로 본다.
  - 기존 RBAC·라우팅·쉼 시계 시험은 새 구조에 맞춰 유지한다.
  - 문자열·배치 스냅숏 시험은 쓰지 않는다.

### D5 Infra 세 탭

세 탭에 같은 규칙을 쓴다.

1. 손댈 것을 맨 위에 둔다. 경고가 있으면 첫 줄에 막대와 함께 둔다.
2. 원시 코드·경로·epoch 숫자는 본 화면에 두지 않는다. 사람 말로 바꾸고 원문은 서랍과 툴팁에 둔다.
   - 코드는 스키마에서 닫힌 합타입으로 읽는다.
   - 모르는 값은 `unknown` 갈래로 원문을 그대로 보인다. 기본값으로 바꾸지 않는다.
3. 모든 행이 같은 값인 열은 표에서 빼고, 표 위 요약에 한 번 적는다. 예: 「Shim 일치 n/n」.
4. 빈 표는 그리지 않고 한 줄로 적는다.
5. 시각은 브라우저 시간대로 적는다.
6. 숫자 칸 하나에는 단위 하나만 둔다.

탭마다 바꾸는 것:
- **Sandboxes:**
  - 위 숫자 칸을 바꾼다. MicroVM 실행 수를 「n / m」 분할 막대로, SSH 풀은 풀 수와 연결된 Keeper 수를 따로 적는다.
    컨테이너 목록(`container list --all`)은 멈춘 컨테이너도 담는다. 서버의 `presence` 는 목록 행의 상태로 `running`·`stopped` 를 가르고, 그 밖의 상태나 상태가 없는 행은 `present`(있음, 실행 여부 모름)로 쓴다. 실행 수는 `running` 만 센다.
  - 디스크 경고가 있으면 맨 위로 올린다.
  - 표는 규칙 3·4 를 따른다.
  - 볼륨 GC 시각은 epoch 대신 「n분 전」으로 적는다.
- **Repos:** 로컬 경로를 서랍으로 옮긴다. 상태 열은 규칙 3 을 따른다.
- **Logs:**
  - LOG 와 EVT 를 따로 담는다. 각각 1,000줄이고, EVT 가 몰려도 LOG 줄이 밀려 나가지 않는다.
  - 처음 보이는 종류는 LOG 다. EVT 는 고르면 보인다.
  - 시각은 기존 `formatTimestampKo` 같은 브라우저 시간대 형식으로 적는다.
- 시험: 같은 값 열 찾기, 코드 읽기(모르는 값 포함), 두 버퍼 합치기를 순수 함수로 두고 vitest 로 본다.

## 4. 바뀌지 않는 것

- 장부 형식과 decision 기록.
- 모델별 기록의 셈과 Efficiency 탭. 모델 버킷에 토큰 필드가 더해지는 것만 바뀐다(D2).
- 모델 이름 가림(`runtime_lane_label`).
- 런타임마다 싣는 `provider_admission` 행. TUI 디코더와 Lanes 탭도 그대로다.
- 운영 서버 재시작 절차. 새 응답 필드는 같은 빌드의 대시보드가 읽는다.

## 5. 층

stack A(`main` 에서 한 줄로):
1. L0 이 RFC.
2. L1 D1 — `cost_ledger`, `keeper_turn_spend_ledger`, `model_inference_metrics` 와 시험.
3. L2 D2 — 버킷 토큰, 런타임별 시간 버킷과 시험.
4. L3 D3 — 서버 풀 응답, 대시보드 스키마와 시험.
5. L4 D4 — Quotas 화면.

PR B(`main` 에서 따로): D5 Infra 세 탭. 서버 변경에 기대지 않는다.

검증:
- OCaml: PR 의 `type-check` 가 타입을 본다. 바뀐 시험 suite 는 `test.yml` 을 dispatch 해 돌린다.
- 대시보드: `npx tsc --noEmit` 과 vitest 를 돌린다.
- 화면: 개발 서버로 띄워 스크린숏을 찍는다. 새 필드가 운영 서버에 없을 때는 브라우저가 응답을 가로채 장부에서 계산한 값으로 채운다. 저장소 코드에 가짜 모드를 넣지 않는다.
- 증거는 PR 본문과 CI 산출물에 둔다.

## 6. 운영자가 정한 것 (12-05)

- Quotas 화면은 「요약 + 차트 셋」이다. 카드 격자를 없애고, 경로·버튼은 서랍으로 옮기고, 잔액을 보고하지 않는 계정은 접는다.
- 지금 도는 요청은 서버까지 고쳐서 넣는다(D3).
- Infra 는 세 탭 모두 정리한다(D5).
- 서버 범위에 D1 과 D2 를 넣는다.
- #57313 을 올린다.
- 운영자가 원차트가 어울리는지 물었다. §2.2 의 근거로 막대를 골랐다.

## 7. 남은 것 (이 RFC 밖)

- 7일 일별 롤업과 요일×시간 히트맵.
  - 지금 7일 창은 요청마다 장부를 처음부터 다시 읽는다. 운영 설치본에서 한 번에 30초 넘게 걸렸다.
  - 미리 모아 둔 기록이 생긴 뒤에 그린다.
- Efficiency 탭:
  - attempt 행이 이름이 가려진 `runtime` 칸 하나에 모인다.
  - 「Token Velocity」 그래프가 요청 수를 그린다.
- 분당 최고 속도. 분당 한도를 선언한 런타임이 생기면 그 옆에 둔다.
- 읽기의 비용. 장부 디코더가 비용이 「알려진 값」인지 「보고 없음」인지를 타입으로 내야 한다. 지금은 행의 `cost_usd_source`·`cost_status_reason` 문자열을 keeper_efficiency 가 따로 읽는다(`lib/keeper_efficiency/keeper_efficiency.ml:189`). 그 판정을 `Cost_ledger` 한 곳으로 옮긴 뒤 읽기의 비용을 더한다.
- 입력 대기 결과로 끝난 턴의 decision 이 결과를 `success` 로 적고 번호를 비운다(D1). 결과를 그대로 적어야 읽는 쪽이 이 행을 거절하지 않는다.
