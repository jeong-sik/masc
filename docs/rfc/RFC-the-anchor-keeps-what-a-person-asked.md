---
rfc: "the-anchor-keeps-what-a-person-asked"
title: "압축 요약의 과제 문장은 사람이 한 요청이고, 넘치면 가장 오래된 턴부터 통째로 버린다"
status: Proposed
created: 2026-12-06
updated: 2026-12-10
author: claude
supersedes: []
superseded_by: null
related: ["compaction-anchor-names-a-turn-atom"]
---

# RFC the-anchor-keeps-what-a-person-asked: 압축 요약의 과제 문장은 사람이 한 요청이고, 넘치면 가장 오래된 턴부터 통째로 버린다

- 상태: **제안(2026-12-06).**
- 계기: "Agent Harnesses Need Their eBPF"(UT Austin, 2026-12-01)를 masc 에 비춰 보고, 운영 중인 Keeper 20명의 압축 기록을 읽기 전용으로 쟀다.
- 운영자는 측정에서 나온 후보로 RFC 를 쓰라고 했고, 하드코딩은 쓰지 않는다고 못박았다(2026-12-06).
- 코드는 main `b2a958d76ef` 에서 읽었다.

## 0. 요약

- **[사실]** 압축 요약(anchor)의 과제 문장(`active_intent`)은 덮은 기록에서 가장 최근의 `role = User && origin = Conversation` 메시지 첫 글이다(`fold_anchor`).
- **[사실]** 자율 턴의 입력(안내문 + 예약 요청 + Ask 답)도 그 조건에 맞는다. 운영 기록 1,997 개 요약 중 923 개(46%)의 과제 문장이 자율 턴 안내문이다.
- **[사실]** 누가 말한 입력인지는 이미 닫힌 타입으로 메시지에 붙어 있다(`Keeper_input_speaker`: `Person` / `Host_prompt`). 과제 문장을 고를 때만 이것을 읽지 않는다.
- **[사실]** 요약을 예산에 맞출 때 버린 실패 결과는 6,291 개다. 그중 5,379 개(85%)는 요약에 들어가기 전에 버려졌다. 그 사이 요약 바이트의 약 60% 는 "도구를 불렀다", "성공했다" 줄이다.
- **[사실]** 정식 턴 저장소(`Keeper_canonical_turn_store`)는 입력을 글(`user_input TEXT`)로만 저장한다. 그 행에서 다시 만든 메시지에는 화자가 없다. 최근 정식 턴 목록 압축의 사용자 메시지 511 개 모두 화자가 없었다.
- **[결정]** D0: 정식 턴 행에 입력의 화자를 같이 저장한다. 저장소 스키마는 1 → 2 이고 새로 시작한다(운영자, 2026-12-06 「A」).
- **[제안]** D1: 과제 문장은 화자가 `Person` 인 가장 최근 요청에서만 고른다.
- **[제안]** D2: 그 요청은 이전 요약의 문자열을 물려받지 않고, 보관된 원문에서 찾는다. 저장 형식은 바뀌지 않는다.
- **[결정]** D3: 예산에 맞출 때 가장 오래된 턴부터 통째로 버린다. 성공한 도구 호출은 요약에 남기지 않는다. 요약의 상한은 `turn.compaction_anchor_max_bytes` 다(운영자, 2026-12-10).
- **[제안]** D4: 위 약속을 압축 함수의 고정 시험으로 둔다.

## 1. 측정

### 1.1 방법

- `~/me/.masc/config/keepers/*.compaction.db` 20 개를 `mode=ro` 로 열었다(2026-12-06 00시대 KST).
- 각 epoch 의 저장된 요약과, 앞 요약 + 그 epoch 에 보관된 원문에서 나올 기록을 종류별로 셌다.
- 원문에서 기록을 뽑는 식은 `Keeper_compaction_observation.of_messages` 를 옮긴 근사다. 요약을 줄이지 않은 epoch 329 개 모두에서 셈이 정확히 맞았다(불일치 0).
- 스크립트와 노트: `~/me` `knowledge/research/2026-12-06-agent-harness-ebpf-masc-compaction/`.

### 1.2 결과

| 본 것 | 값 |
|---|---|
| Keeper / epoch | 20 / 1,997 |
| 요약을 예산에 맞춰 줄인 epoch | 1,668 (84%) |
| 과제 문장을 자른 epoch(`truncate_intent_to_budget`) | 0 |
| 과제 문장이 자율 턴 안내문인 epoch | 923 (46%) |
| 버린 실패 결과 / 그중 요약에 들어가기 전에 버린 것 | 6,291 / 5,379 |
| 지금 요약들에 남은 실패 결과 | 278 |
| 가장 최근 요약의 바이트 구성(근사) | 말한 글 38%, 도구 호출 줄 30%, 도구 결과 줄 30% |
| 보관 원문에서 최신 `Person` 메시지를 찾는 비용(최신부터) | 최대 원문 2,213 개 / 약 22MB / 0.54s (Python, 가장 큰 DB) |
| 보관 원문에 `Person` 메시지가 하나도 없는 Keeper | 1 (원문 41 개) |
| 최근 epoch 20 개 원문의 사용자 메시지 화자 — 정식 턴 목록 | 511 개 모두 없음 |
| 같은 범위 — 일반 기록(message_history) | 화자 있음 4,174 (host_prompt 2,732 · keeper 907 · owner 524 · external 11), 없음 20 |
| 정식 턴 목록으로 압축하는 Keeper | 8 (e-masc-the-leader 는 94 epoch 중 93) |

## 2. 지금 모양

- `Keeper_compaction.fold_anchor ~previous ~coverage ~fresh ~intent_atoms`
  - 과제 문장 = `intent_atoms` 에서 마지막 `User`·`Conversation` 메시지의 첫 글. 없으면 `previous.active_intent`.
  - `intent_atoms` 는 이번에 보관하는 원문 가운데 `intent_floor` 뒤의 것이다. 경계가 하한뿐이면 요약이 이미 담은 턴 뒤로 바닥을 올린다.
- 자율 턴 입력은 `Keeper_unified_prompt` 가 `wake_prompt :: scheduled_requests @ answered_asks` 를 이어 붙인 메시지 하나다. 화자는 `Host_prompt (Autonomous_wake { answered_asks })` 로 찍힌다.
- `Keeper_input_speaker.classify : metadata -> classification` (`Absent | Present of t | Invalid of string | Duplicate`). 문서: 화자는 메시지를 만들 때 정하고, 글에서 다시 읽지 않는다. 없으면 모른다고 하고 짐작하지 않는다.
- `bound_anchor_to_budget` 는 예산을 넘으면 "가장 무거운 종류(요청·결과·말한 글)의 가장 오래된 것"부터 버린다. 결과가 실패인지는 보지 않는다. 다 버려도 안 맞으면 과제 문장을 자른다.

## 3. 결정

### D0. 정식 턴 행은 입력의 화자를 같이 저장한다

- 정식 턴 저장소는 ACP 롤오버와 다른 runtime 으로 넘어갈 때 대화를 다시 만든다(`load_handoff_context`, `messages_of_canonical_turn`). 지금 행은 입력을 글로만 가져서, 다시 만든 메시지의 화자가 늘 "모름"이다.
- D1 만 넣으면 정식 턴 목록으로 압축하는 Keeper 는 새 원문에서 사람의 요청을 못 찾는다. 그러면 오래된 일반 기록의 요청으로 돌아가 지금보다 나빠진다.
- 행에 `input_speaker : Keeper_input_speaker.t option` 을 더한다(열 `input_speaker_json`). `None` 은 그 턴의 입력 메시지에 읽을 수 있는 화자가 없었다는 뜻이다.
- 화자는 턴을 기록하는 곳에서 이미 안다.
  - 일반 턴: `Keeper_agent_run.run_turn ~input_speaker` 를 마무리(`finalize`)까지 넘긴다.
  - ACP: turn driver 가 입력 메타데이터(`goal_metadata`)의 화자를 ACP runtime 의 기록까지 넘긴다.
- 다시 만든 사용자 메시지에는 그 화자를 메타데이터로 붙인다. 행에 화자가 없으면 붙이지 않는다(읽는 쪽은 "모름"으로 본다).
- 저장소 `user_version` 은 1 → 2 다. 옛 파일은 거절된다(`Schema_not_current`). 정식 턴 행은 압축되면 정리되므로 남은 행은 적다(2026-12-06: code-reviewer 134, code-reviewer-uncle 28, code-reviewer-father 9, e-masc-the-leader 8, wkbl-web-leader 3).

### D1. 과제 문장은 사람이 한 요청이다

과제 문장은 화자가 `Present (Person _)` 인 가장 최근 `User`·`Conversation` 메시지의 첫 글이다.

| 화자 분류 | 과제 문장이 되나 | 이유 |
|---|---|---|
| `Present (Person (Owner \| Keeper _ \| External _))` | 된다 | 누군가 시킨 일이다 |
| `Present (Host_prompt (Autonomous_wake _))` | 안 된다 | 호스트가 쓴 안내문이다. 같은 메시지 안의 Ask 답은 답이지 새 요청이 아니다 |
| `Present (Host_prompt Official_client_resume)` | 안 된다 | 호스트가 쓴 재개 신호다 |
| `Absent` / `Invalid _` / `Duplicate` | 안 된다 | 화자를 모르면 사람이라고 짐작하지 않는다 |

- 표는 `Keeper_input_speaker.classify` 결과에 대한 빠짐없는 `match` 로 쓴다. 와일드카드를 쓰지 않아, 새 화자 종류가 생기면 컴파일러가 이 자리를 묻는다.
- 글 내용("지금은 자율 턴…")은 보지 않는다. 안내문 문장은 운영자가 바꿀 수 있다.

### D2. 그 요청은 보관된 원문에서 찾는다

- 이번에 보관하는 원문(`intent_atoms`)에서 D1 에 맞는 메시지를 최신부터 찾는다.
- 없으면 `previous.active_intent` 를 물려받지 않는다. 대신 이 Keeper 의 `archived_atoms` 를 최신부터 읽어 D1 에 맞는 첫 메시지를 쓴다.
- 이유: 이전 요약의 과제 문장은 문자열뿐이라 누가 말했는지 모른다. 지금 요약의 46% 가 안내문을 물려받고 있어서, 물려받으면 잘못이 계속 이어진다. 보관 원문은 화자 메타데이터를 그대로 갖고 있다.
- 찾기는 대화를 지운 자리에서 멈춘다. 지우기 전 대화의 요청은 새 대화의 과제가 아니다.
- 거기까지 없으면 과제 문장은 빈 문자열이다. 지금도 첫 요약에서 생길 수 있는 값이다.
- `intent_floor` 규칙은 그대로다. 요약이 이미 담은 턴보다 오래된 요청을 고르지 않는다.
- 압축 저장 형식(`anchor_json`, `archived_atoms`)은 바뀌지 않는다. 옛 요약은 다음 epoch 에서 이 규칙으로 다시 고른 값으로 바뀐다. 새로 시작하는 저장소는 D0 의 정식 턴 저장소 하나다.
- "최신"은 커밋 순서(`epoch_id`, 그 안의 `sequence_ord`)다. 요약이 이전 요약을 고르는 순서(`select_latest_epoch`)와 같고, 두 종류의 목록을 함께 본다.
- 비용: 측정한 최악이 원문 2,213 개 / 22MB 였다. 압축은 provider 한도를 넘을 때만 일어난다(20 Keeper 합쳐 1,997 epoch). 읽기는 기존 원칙대로 Eio 메인 도메인 밖에서 한다(`Domain_pool_ref.submit_io_or_inline`).

### D3. 넘치면 가장 오래된 턴부터 통째로 버린다

- 처음 제안은 "실패한 결과는 마지막에 버린다"였다. 넣기 전에 운영 중인 Keeper 하나의 요약을 다시 쟀다(2026-12-10).
  - 요약은 약 400KB, 2,554 줄이었다. 도구 요청 줄은 137 턴, 결과 줄은 133 턴에 걸쳐 있었다. 말한 글은 최근 57 턴뿐이었다.
  - 80 턴 남짓은 말한 글이 다 잘리고 "도구를 불렀다", "성공했다" 줄만 남아 있었다. 무엇을 하려 했고 무엇을 알았는지는 없었다.
  - 실패를 마지막까지 남기면 같은 모양이 실패 줄로 되풀이된다. 운영자는 도구 줄이 그 턴의 말한 글보다 오래 남지 않게 하라고 정했다(2026-12-10).
- 버리는 단위는 턴이다. 목록에서 같은 턴 id 가 연달아 놓인 기록 묶음이 한 턴이다.
  - 경계가 하한뿐인 접기(`Front_at_least`)는 요약이 이미 담은 턴을 뒤에 다시 붙인다. 이 사본은 더 새로운 묶음이라, 앞의 옛 사본이 먼저 빠진다.
- 가장 오래된 묶음부터 통째로 버려, 남은 묶음이 예산에 들 때까지 간다. 한 턴의 요청·결과·말한 글은 같이 빠진다.
- 가장 새 묶음 하나만 남았는데도 넘치면, 그 안에서 지금 규칙(가장 무거운 종류의 가장 오래된 것부터)으로 버린다. 긴 인용 하나가 그 턴의 도구 결과를 먼저 밀어내지 않게 하려는 것이다.
- 성공한 도구 호출은 요약에 남기지 않는다. 그 줄에는 도구 이름과 호출 id 만 있었다.
  - 짝은 원문의 자리로 맞춘다. assistant 의 ToolUse 묶음은 바로 뒤 Tool 결과 묶음만 가진다(`Tool_result_projection`).
  - 같은 묶음의 결과로 답이 된 요청은 줄을 남기지 않는다. 그 결과가 실패면 결과 줄만 남고, 도구 이름을 단다. 성공이면 아무 줄도 남지 않는다.
  - 결과가 없는 요청은 요청 줄로 남는다. 짝을 맞출 수 없는 원문은 지금처럼 모든 줄을 남긴다.
  - 성공한 호출의 원문은 `archived_atoms` 에 남는다. 다만 Keeper 가 그것을 읽는 도구는 아직 없다(§6).
- 상한은 `runtime.toml` 의 `turn.compaction_anchor_max_bytes` 다. 출하 값은 65536 이다.
  - 모델 창의 1/4(토큰당 4바이트)이 더 작으면 그 값을 쓴다. 창을 모르면 설정값을 쓴다. 코드에 있던 32KiB 상수는 지운다.
  - 같은 Keeper 요약에 성공 줄을 빼고 65536 을 적용하면 최근 26 턴의 말한 글이 남는다. 성공 줄을 그대로 두면 21 턴이다.
- 과제 문장 자르기는 지금처럼 모든 기록을 버린 뒤의 마지막 수단이다.

### D4. 고정 시험

`test/test_keeper_compaction.ml` 에 property 시험을 더한다. 기존 PBT 시험(`test/test_keeper_state_machine_pbt.ml` 등)과 같은 도구를 쓴다.

1. 화자가 `Host_prompt` 인 메시지만 있는 원문을 접어도 과제 문장은 바뀌지 않는다.
2. 과제 문장은 보관 원문 + 이번 원문에서 화자가 `Person` 인 가장 최근 메시지의 첫 글과 같다.
3. 어떤 예산에서도, 가장 새 턴이 아닌 턴은 기록이 모두 남거나 모두 빠진다. 다시 붙은 턴의 옛 사본은 그 뒤의 턴보다 먼저 빠진다.
4. 예산에 맞춘 요약은 예산 안에 든다(지금 시험과 같다).

이 시험은 Keeper 가 바꿀 수 없는 평가 기준이다.

## 4. 버린 대안

| 대안 | 버린 이유 |
|---|---|
| 안내문 문장과 같으면 건너뛴다 | 문자열 판정이다. 운영자가 `autonomous.wake_prompt` 를 바꾸면 깨진다 |
| 자율 턴 메시지의 origin 을 `Conversation` 이 아닌 값으로 바꾼다 | 그 메시지에는 사람의 Ask 답도 들어 있다. 출처는 이미 화자 타입이 말하고 있다 |
| 요약에 과제 문장의 화자·atom 을 새 필드로 적는다 | `anchor_json` 모양이 바뀐다. masc 는 옛 모양을 읽지 않으니 압축 저장소를 새로 시작해야 하고, 그러면 Keeper 의 보관 원문(기억)이 사라진다 |
| 정식 턴 행의 화자를 압축할 때 턴 기록(turn log)에서 찾아 붙인다 | 저장 형식은 그대로지만, 압축이 저장소 하나를 더 읽고 두 저장소를 잇는 코드가 는다. 화자는 행을 쓰는 순간 이미 안다 |
| D1 을 일반 기록에만 적용한다 | 정식 턴 목록으로 압축하는 8 Keeper 의 잘못이 그대로 남는다 |
| 이전 과제 문장을 계속 물려받는다 | 지금 요약 46% 의 잘못이 이어진다 |
| 에이전트가 쓴 압축 정책을 Z3 로 검증한다(원 글) | masc 는 행동을 유도하거나 강제하는 장치를 넣지 않는다. 기계 장치(압축)는 하네스가 이미 쥐고 있다 |
| 성공한 호출을 도구별 수로 묶는다 | 기록 종류가 는다. 줄에 도구 이름과 호출 id 만 있어서, 수로 묶어도 Keeper 가 얻는 것이 적다. D3 는 그 줄을 남기지 않는다 |
| 실패한 결과는 마지막에 버린다(처음 D3) | 실패 줄이 그 턴의 말한 글보다 오래 남는다. 무엇을 하려다 실패했는지 없이 도구 이름만 남는다 |
| 턴 수로 자른다(예: 50 턴) | 턴마다 크기가 2KB 에서 8KB 까지 다르다. 바이트 상한이 프롬프트 크기를 직접 정한다 |

## 5. 스택

| 층 | 내용 |
|---|---|
| 1 | 이 RFC |
| 2 | D0·D1·D2: 정식 턴 행의 화자(스키마 2), `fold_anchor` 가 화자로 고르고 없으면 보관 원문을 최신부터 읽는다. 시험 D4-1·2 와 행 화자 왕복 |
| 3 | D3: `bound_anchor_to_budget` 가 가장 오래된 턴부터 통째로 버린다. 시험 D4-3 |
| 4 | D3: `Keeper_compaction_observation.of_messages` 가 성공한 호출을 남기지 않는다 |
| 5 | D3: `turn.compaction_anchor_max_bytes` |

## 6. 남은 것

- D3 를 넣은 뒤 같은 DB 로(쓰기 없이) 요약 크기와 남는 턴 수를 다시 잰다.
- Keeper 가 `archived_atoms` 를 읽는 길은 없다. 성공한 호출의 흔적은 요약에서 사라진다. Keeper 가 같은 일을 되풀이하는지 턴 기록으로 본다.
- 요약이 요청 컨텍스트에서 차지하는 비율은 아직 재지 않았다. 실제 요청 바이트로 잰다.
- 보관 원문 6 행이 UTF-8 로 읽히지 않았다(code-reviewer-brother 5, code-reviewer 1). masc 리더가 이 행을 어떻게 읽는지는 따로 확인한다.
