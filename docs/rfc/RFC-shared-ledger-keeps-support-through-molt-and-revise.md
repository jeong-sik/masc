---
rfc: "shared-ledger-keeps-support-through-molt-and-revise"
title: "The Shared Ledger Keeps Support Through Molt and Revise"
status: Draft
created: 2026-12-06
updated: 2026-12-06
author: vincent
related: ["curator-narrows-a-refused-batch-and-sets-a-refused-fact-aside", "curator-ranks-each-short-term-once", "#57294"]
---

# RFC shared-ledger-keeps-support-through-molt-and-revise: 공유 장부는 molt 와 Revise 로 지지를 잃지 않는다

## 0. 요약

공유 기억 장부(`<base-path>/.masc/workspace-memory/ledger.json`)의 claim 은 Keeper 기억이 받친다.
지금은 Keeper 의 **현재 기억에 같은 글**이 있을 때만 지지로 센다.
그래서 기억을 molt 로 archive 에 내보내도, 글을 한 글자만 Revise 해도 지지가 끊긴다.
지지를 모두 잃은 claim 은 철회된다.

molt 는 자리를 비우는 일이지, 기억이 틀렸다는 판단이 아니다.
Revise 는 같은 지식을 고쳐 쓴 것일 수도 있고, 숫자를 바꿔 다른 사실이 된 것일 수도 있다.

이 RFC 는 두 가지를 바꾸자고 한다.

1. molt 된 기억은 지지를 유지한다. 지지가 끝나는 것은 기억이 틀렸다고 지워질 때(Drop, Retract)다.
2. Revise·Merge 된 기억의 지지는 바로 끊지 않는다. 큐레이터가 새 글을 판정할 때 옛 claim 을 먼저 보여 준다. 같은 claim 이면 지지가 새 기억으로 옮겨 가고, 다르면 그때 끝난다.

숫자·버전·id·날짜·문턱이 바뀐 글은 같은 claim 으로 보지 않는다.
글을 정규화해서 맞추는 길은 쓰지 않는다.

## 1. 지금 동작

코드는 origin/main `b2a958d76ef` 에서 읽었다.

- 장부는 Keeper 마다 현재 기억 스냅샷과 source-bound 기억을 읽는다(`lib/workspace_memory/workspace_memory_context.ml:87-101`).
- `reconcile_detailed` 는 장부의 지지 기록 가운데, 지금 읽은 기억에 같은 `(keeper, store, sha256(claim))` 이 없는 것을 「사라짐」으로 지운다(`lib/workspace_memory/workspace_memory_ledger.ml:687-725`).
- 지지를 모두 잃은 claim 은 철회된다. 로그에는 `Claim … retracted after losing all supporting Keepers` 가 남는다(`lib/server/server_workspace_memory_curator.ml:260-268`).
- 새 claim 과 새 지지는 큐레이터가 모델로 분류해야 생긴다.

기억이 현재 스냅샷을 떠나는 길은 Librarian 의 제거 종류로 나뉜다(`lib/librarian/librarian_effects.mli:18-32`). 장부는 이 종류를 보지 않는다.

| 제거 종류 | 뜻 | 지금 장부 |
|---|---|---|
| `Molted` | 자리를 비우려 cold archive 로 보냄 | 지지 끊김 |
| `Revised_into id` | 같은 기억을 고쳐 씀 | 지지 끊김 |
| `Merged_into id` | 다른 기억에 합침 | 지지 끊김 |
| `Superseded_by id` | 다른 claim 이 대신함 | 지지 끊김 |
| `Dropped`, `Retracted` | 틀렸거나 쓸모없어 지움 | 지지 끊김 |
| `Support_lost` | 상위 기억의 전제가 떠남 | 지지 끊김 |

## 2. 실측

2026-12-06 00:4x KST 에 운영 설치 하나를 읽기만 해서 쟀다.

- 장부 로그(`log.jsonl`)에는 11-20 부터 12-05 까지 묶음 39개, 변경 438건이 있다. 438건이 **모두** 철회(`claim_retracted`)나 지지 축소다. claim 이 생기거나 지지가 늘어난 변경은 0건이다.
- 철회는 12-01 에 58건으로 몰렸다. 그날 한 Keeper 가 기억 603개를 한 번에 molt 했다.
- 장부의 일반 기억 지지 970개 중 967개가 지금 기억과 글이 같다. 현재 기억 9,203개 가운데 장부에 들어간 것은 약 1,000개다.
- 공개된 briefing 은 출처 1,298개를 인용하는데, 그중 894개(69%)만 장부에 남아 있다.
- 11-20 부터 12-04 까지 molt 는 5,388건, Revise 는 3,743건이었다.

분류가 2주 넘게 돌지 않은 것은 운영 문제다(#57294, 큐레이터 레인). 그러나 분류가 돌아도, molt 와 Revise 가 지금 속도면 장부는 분류가 따라잡는 만큼 다시 줄어든다.

## 3. 제안

### 3.1 molt 된 기억은 지지를 유지한다

- 장부가 지지를 볼 때 Keeper 의 cold archive 에서 `Molted` 로 떠난 기억도 읽는다. 그 기억의 지지는 유지된다.
- 지지가 끝나는 종류는 `Dropped`, `Retracted`, `Superseded_by`, `Support_lost` 다. 앞의 둘은 기억이 틀렸다는 판단이고, 뒤의 둘은 다른 기억이 대신했거나 전제가 사라졌다는 사실이다.
- 시간이 지났다고 지지를 끊지 않는다(constitution `no_wall_clock_death`).

### 3.2 Revise·Merge 는 큐레이터가 이어 받기를 판정한다

- 옛 기억이 `Revised_into id` 나 `Merged_into id` 로 지금 기억에 흡수되고, 그 지금 기억이 장부에서 아직 분류되지 않았으면, 장부는 옛 지지를 지우지 않는다. 이것이 「다시 판정 대기」다. 대기 중인 지지도 claim 을 받친다.
- 대기는 저장하지 않고 계산한다. 커밋 로그가 옛 기억이 어디로 흡수됐는지 말하고(`Keeper_memory_left`), 장부가 그 지금 기억을 분류했는지 말한다. 장부 파일 모양은 바뀌지 않는다.
- 큐레이터는 새 기억을 분류할 때 옛 기억이 받치던 claim 을 그 기억의 `previous_claims` 로 보여 준다. 그 claim 은 이웃이 없어도 claim 표에 실린다.
- 새 기억이 분류되면 다음 reconcile 에서 옛 기억이 빠진다. 같은 claim 에 붙었으면 지지가 새 기억으로 옮겨 간 것이다. 다른 claim 이면 옛 지지가 거기서 끝난다.
- **숫자 규칙.** 숫자·버전·id·날짜·문턱·개수가 바뀐 글은 같은 claim 이 아니다. 새 기억은 새 claim 으로 가고(`Create_claim`), 옛 지지는 그때 끝난다. 두 값을 동시에 받치는 기억이 남아 있으면 충돌로 묶는다(`Create_conflict`·`Join_conflict`, `lib/workspace_memory/workspace_memory_ledger.mli:235-240`). 이 규칙은 큐레이터 프롬프트(`config/prompts/workspace_memory_curator.md`)에 적는다.
- **글 규칙으로 건너뛰지 않는다.** 점 하나만 바뀐 Revise 도 같은 판정을 거친다. 바뀐 글자가 적다는 이유로 같은 claim 이라고 정하지 않는다. 판정 비용은 큐레이터가 이미 쓰는 작은 묶음(`Up_to`)이다.

### 3.3 바꾸지 않는 것

- 새 claim 은 Keeper 의 현재 기억에서만 생긴다.
- briefing 이 출처가 바뀌면 stale 로 표시되는 규칙(`config/prompts/keeper.md` 의 `context.workspace_memory.briefing_stale`).
- 장부 파일의 모양. 「다시 판정 대기」는 §3.2 대로 커밋 로그와 장부에서 계산한다. Fresh state 가 필요 없다.

### 3.4 다른 길

| 길 | 장점 | 단점 |
|---|---|---|
| 지금처럼 현재 기억만 | 가장 단순하다. 장부가 늘 현재 기억과 같다 | molt·Revise 속도로 장부가 준다. 2주 동안 추가 0건, 철회·축소만 438건 |
| 글을 정규화해 Revise 를 이어 붙이기 | 모델을 부르지 않는다 | 숫자가 바뀐 수정을 같은 claim 으로 본다. 문자열 규칙이다(constitution `string_matching`) |
| **molt 는 유지, Revise 는 판정(이 RFC)** | 자리 비우기가 지식을 지우지 않는다. 뜻이 바뀐 수정은 모델이 가른다 | 낡은 claim 이 오래 남을 수 있다. 끝내는 길은 Drop·Retract·Superseded_by 뿐이다 |

## 4. 확인 방법

- 시험(`test/test_workspace_memory_*`).
  - molt 된 기억 하나만 받치는 claim 은 reconcile 뒤에도 남는다.
  - Drop 된 기억 하나만 받치는 claim 은 철회된다.
  - 같은 뜻으로 Revise 된 기억은, 큐레이터가 같은 claim 이라고 답하면 지지가 새 기억으로 옮겨 간다.
  - 숫자가 바뀐 Revise 는, 큐레이터가 새 claim 이라고 답하면 새 claim 이 생기고 옛 지지는 끝난다.
- 운영. 장부 로그에서 묶음마다 철회·추가·이어 받기 수를 센다. 분류가 돌기 시작한 뒤 claim 수가 molt 속도로 줄지 않는지 본다.

## 5. 이 RFC 밖

- 큐레이터가 모델을 부르지 못하는 문제는 #57294 와 레인 설정이 다룬다.
- World Memory 가 같은 지식을 묶는 기준은 이 RFC 위에 쌓는 RFC `world-promotion-joins-the-ledger-claim` 이 다룬다.

## 6. 열린 질문

1. archive 에 오래 머문 기억의 지지를 끝낼 계기가 따로 필요한가. 권장: 시간으로는 끊지 않는다. 그 기억이 archive 에서 Drop 되거나 다른 기억에 Superseded_by 될 때 끝낸다.
2. 「다시 판정 대기」가 오래 남으면 어떻게 보이는가. 권장: briefing 과 장부 보기에 대기 수를 보이고, 끝내지는 않는다.
