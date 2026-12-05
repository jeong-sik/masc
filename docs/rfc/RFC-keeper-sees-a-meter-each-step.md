---
rfc: "keeper-sees-a-meter-each-step"
title: "Show the Keeper its own meter on every provider round"
status: Active
created: 2026-12-06
updated: 2026-12-06
author: vincent
related: ["keeper-context-window-in-tokens"]
---

# RFC: Keeper 가 provider 요청마다 자기 계기판 한 줄을 본다

## 1. 결정할 것 (운영자)

1. Keeper 의 매 provider 요청 끝에 계기판 한 줄을 붙인다. 내용은 직전 요청의 크기, 이번 턴의 토큰·비용, 턴 경과 시간이다(§4).
2. 계기판은 설명만 한다. 「얼마를 넘으면 무엇을 하라」 같은 규칙·기준·알림을 붙이지 않는다(§4.4).
3. 처음에는 Keeper 별로 켜고 끈다. 켜고 끈 Keeper 를 §5 로 견주고, 기준을 넘지 못하면 블록과 설정을 함께 지운다.
4. 판정 기준(운영자, 2026-12-06): 완료 과제당 입력 토큰 중앙값이 10% 이상 줄고 검증 통과율이 떨어지지 않으면 남긴다. 그 밖이면 지운다.
5. 실험 방식(운영자, 2026-12-06): 운영 Keeper 를 짝지어 한쪽만 켜고 7일 견준다. 실험은 최상위 등급 모델이 Agent Core 레인에서 도는 Keeper 가 생길 때까지 미룬다(운영자, 2026-12-06). 계기판은 Agent Core 시도에서만 붙는데(§3), 지금 최상위 등급 Keeper 는 모두 공식 클라이언트 레인이다. 구현은 병합하되 어느 Keeper 에도 켜지 않는다.
6. 요청별 사용량을 내지 않는 레인(운영자, 2026-12-06): 아는 칸만 싣고 모르는 칸은 「모름」으로 적는다. 레인별로 끄는 설정은 두지 않는다.
7. 누적 범위(운영자, 2026-12-06): 이번 Keeper 턴 하나다.
8. 붙는 단계(운영자, 2026-12-06): 켠 Keeper 는 Agent Core 시도의 매 provider 요청에 붙인다. 하위 등급 레인에는 켜지 않는다(§3 의 task-514). 처음 정한 「하위 등급은 첫 요청에만」은 지웠다. 누적 범위가 이번 턴이라(7) 첫 요청의 계기판은 늘 `round 1 · this turn 0 in / 0 out · $0.00 · 0s` 였다.

## 2. 왜

- Microsoft Research 의 FreeHand 하네스는 모델에게 셸 하나, 스스로 고치는 컨텍스트, 계기판만 준다. 계기판은 매 턴 뒤 「턴 번호, 컨텍스트 크기, 지금까지 토큰(캐시 몫)과 비용, 경과 시간」 한 줄이다. README 기준으로 최상위 모델에서는 1st-party 하네스보다 점수가 높고 비용이 낮았다. 하위 모델에서는 순서가 뒤집혔다(§6). https://github.com/microsoft/FreeHand
- masc Keeper 는 자기 사용량을 볼 길이 없다. `keeper_context_status` 설명이 "Context-window occupancy is not currently observed and is not returned" 라고 적는다(`config/tools/keeper_context_status.toml`). 토큰·비용은 운영자 기록(`Keeper_agent_prompt_metrics`, `Cost_ledger`)으로만 잰다.
- 값은 이미 있다. 보여 주는 projection 만 없다.

## 3. 현재 (main, 2026-12-06)

- 매 provider 요청 직전 `Keeper_run_tools_hooks` 의 `before_turn_params` hook 이 프롬프트 블록을 붙인다. 블록 종류는 닫힌 합타입 `Prompt_block_id.t`(15종)이고, 붙인 블록은 `record_block` 으로 receipt 에 남는다. 새 종류를 기록 없이 붙이면 컴파일이 깨진다.
- 블록마다 `Prompt_block_id.injected_on_post_tool_round` 로 도구 결과 뒤 요청에 다시 붙을지가 정해진다.
- 추가 컨텍스트는 요청 맨 뒤의 User 역할 메시지로 실린다(agent_core `Agent_turn.context_message`). 도구 결과 뒤 요청에 상태를 다시 붙이면 모델이 「또 누가 말했다」로 읽는다. DeepSeek·GLM 도구 루프가 그 상태에 매 단계 다시 답한 기록이 있어서(task-514, 2026-08-24), 시계(`Temporal_summary`) 같은 상태 블록은 첫 요청에만 싣는다. 매 요청 실리는 블록은 승인 상관키(`Completion_authority`)처럼 없으면 판단이 틀어지는 것들이다.
- 요청별 토큰·비용은 `Cost_ledger` 행이다. 행의 범위(`Runtime_usage_scope`)는 요청 하나, 공식 클라이언트 턴 하나, 대화 누적으로 갈리고, 범위가 다른 행은 더하면 안 된다. 사용량을 내지 않는 런타임은 `Usage_missing` 이다.
- 다음 요청 크기 예측은 `Keeper_next_request_forecast` 에 있다.
- `before_turn_params` 는 Agent Core 시도에서만 요청마다 돈다. 공식 클라이언트(Claude Code·Codex·ACP·Antigravity)는 조립된 컨텍스트를 한 번 받아 자기 도구 루프를 돌리고, 사용량도 자기 범위로 낸다(`Runtime_execution.usage_report`: `Each_agent_core_response` 와 `Client_usage_stream`). 그래서 공식 클라이언트 레인에는 계기판이 붙지 않는다.
- 명령 시간은 이미 모델이 정한다(`Execute` 의 `timeout_sec`·`run_in_background`). 이 RFC 는 그 부분을 건드리지 않는다.
- 창 크기는 숫자로 정하지 않고, 기억 정리는 Librarian 이 한다(`RFC-keeper-context-window-in-tokens` §1). 이 RFC 는 그 설계를 바꾸지 않는다.

## 4. 제안

### 4.1 한 줄의 모양

```
meter: round 7 · last request 41,200 input tokens (cache 88%) · this turn 212,400 in / 6,100 out · $0.84 · 3m 12s
```

| 칸 | 값 | 출처 |
|---|---|---|
| round | 이번 Keeper 턴의 provider 요청 순번 | 이번 턴에 받은 응답 수 + 1. `before_turn_params` 의 `turn` 은 Keeper 턴이 바뀌어도 이어 세서 쓰지 않는다 |
| last request | 직전 요청의 입력 토큰과 캐시 몫. 첫 요청이면 칸을 뺀다. 런타임이 캐시 수를 내지 않으면 「모름」 | Agent Core 응답마다 받는 요청 범위 사용량(턴 지출이 기록하는 것과 같은 값) |
| this turn | 이번 턴 입력·출력 토큰 합 | 같은 요청 범위 값을 agent_core `Agent_turn.accumulate_usage` 로 더한다. 사용량 없는 응답 수를 함께 적는다 |
| 비용 | 이번 턴 비용 합 | 가격 공백(`pricing_gap`)이나 사용량 없는 응답이 하나라도 있으면 「모름」으로 쓰고 0 으로 채우지 않는다 |
| 경과 | Keeper 턴 시작부터 | 단조 시계 |

창 대비 비율(%)은 싣지 않는다. 창 크기를 숫자로 정하지 않는 설계(`RFC-keeper-context-window-in-tokens` §1.1)와 부딪치고, 모르는 값을 기본값으로 채우게 된다.

### 4.2 붙는 자리

- `Prompt_block_id` 에 `Meter` 를 더하고, `before_turn_params` 가 추가 시스템 컨텍스트 맨 끝(운영자 메모 바로 앞)에 붙인다. 도구 결과 뒤 요청에도 실린다(`injected_on_post_tool_round Meter = true`).
- 다른 블록처럼 `record_block` 으로 receipt 에 남는다.
- 맨 끝에 붙여 앞부분의 캐시 접두사를 바꾸지 않는다. 바뀌는 것은 한 줄뿐이다.

### 4.3 켜고 끄기

- Keeper TOML 의 `[keeper] meter = true` 로 켠다. 없거나 `false` 면 붙이지 않는다. 불 값이 아니면 다른 타입 키처럼 읽기가 실패한다.
- 실험 동안만 두는 설정이다. §5 판정 뒤에는 기본으로 굳히고 설정을 지우거나, 블록과 설정을 함께 지운다.

### 4.4 붙이지 않는 것

- 기준값, 경고, 「줄여라」 같은 지시. 계기판은 사실만 적고, 판단은 Keeper 가 한다.
- 창 대비 비율, 남은 예산, 예상 비용.

## 5. 측정과 판정

- 같은 런타임 등급의 Keeper 를 켠 쪽과 끈 쪽으로 나눠 7일 돌린다. 최상위 등급 레인과 하위 등급 레인을 따로 본다(§6).
- 재는 것은 이미 있는 기록에서 읽는다.
  - 완료된 과제 하나당 입력 토큰과 비용(`Cost_ledger` 의 `Resolved_delta`)
  - 턴 길이, provider 요청 수, 도구 출력 바이트
  - 크기 거절 횟수
  - 과제 검증 결과(검증 기록)
- 판정(§1.4):
  - 남긴다: 완료 과제당 입력 토큰 중앙값이 10% 이상 줄고, 검증 통과율이 떨어지지 않는다.
  - 지운다: 그 밖. 하위 등급 레인에서 통과율이 떨어지면 그 등급에는 켜지 않는다.

## 6. 근거와 조건

- FreeHand README 표(저자 측정, 논문 미확인):
  - 최상위 모델 3종 × 벤치마크 5종, 설정 11개 모두에서 점수 최고·비용 최저. 예: Terminal-Bench 4, Claude Opus 5.5 — 61.9% · $3.38 대 Claude Code 54.9% · $4.91.
  - 하위 모델에서는 뒤집힘(Terminal-Bench 4): GPT-6 Sol 34.9% 대 29.2%, Claude Sonnet 5.5 41.6% 대 34.9%, DeepSeek V4.1 Flash 28.9% 대 23.8%(앞이 1st-party 하네스).
- FreeHand 의 이득은 계기판 하나에서 온 것이 아니다. 프롬프트·도구·컨텍스트를 함께 바꾼 결과다. 이 RFC 는 그중 masc 설계와 부딪치지 않는 계기판만 떼어 재 본다. 효과가 없을 수 있다. masc Keeper 는 창을 직접 고치지 않으므로, 효과는 도구 출력 크기·턴 길이를 스스로 조절하는 데서 나와야 한다.

## 7. 위험

- 요청마다 수십 토큰이 늘어난다.
- 모델이 계기판 줄에 매 요청 답할 수 있다(task-514 와 같은 꼴). 최상위 등급에만 켜고, §5 에서 요청 수와 턴 길이가 늘었는지 본다.
- 서명된 thinking 을 쓰는 Anthropic 레인은 요청의 컨텍스트를 다음 요청의 기록에 남긴다(agent_core `Agent_turn.context_message` 주석). 그 레인에서는 지난 계기판 줄이 기록에 쌓인다. 줄 하나는 약 150 B 다.
- 비용을 본 약한 모델이 일을 일찍 끝낼 수 있다. §5 의 통과율로 잡는다.
- 범위가 다른 사용량을 더하면 틀린 숫자가 나간다. §4.1 의 범위 규칙을 시험으로 고정한다.

## 8. 범위 밖

- Keeper 프롬프트 줄이기(최상위 등급 레인 A/B). 이 RFC 결과를 본 뒤 따로 다룬다.
- 모델이 자기 창을 고치기. Librarian 설계와 겹치므로 다루지 않는다.
- 도구를 셸 하나로 합치기. 권한·sandbox·쓰기 귀속이 도구 단위로 판정되므로 다루지 않는다.

## 9. 정한 질문

- 요청별 사용량을 내지 않는 레인: §1.6. 공식 클라이언트 레인에는 붙지 않는다(§3).
- 붙는 단계: §1.8.
- 누적 범위: §1.7.
- 켜고 끈 쪽을 나누는 법: §1.5. 같은 과제 묶음 재생은 이 실험 결과가 애매할 때 따로 다룬다.
