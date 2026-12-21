---
rfc: "a-keeper-keeps-knowledge-until-its-source-ends"
title: "A Keeper Keeps Knowledge Until Its Source Ends"
status: Draft
created: 2026-12-21
updated: 2026-12-21
author: vincent
related:
  - "librarian-call-only-proposes-and-one-writer-per-keeper-commits-in-one-line"
  - "keeper-memory-lifecycle-keeps-only-paths-that-do-work"
  - "amendment-librarian-multi-category-facets-and-temporal-scope"
---

# RFC a-keeper-keeps-knowledge-until-its-source-ends: Keeper 는 다시 쓸 지식만 남기고, 묶인 일이 끝나면 그 지식도 물러난다

## 0. 요약

Keeper 의 장기 기억은 쌓이기만 한다.
2026-12-21 에 운영 작업 공간을 쟀다. 큰 Keeper 여섯이 기억 상한 512KiB 의 97~100% 를 쓴다.
상한에 닿으면 모델에게 정리를 맡긴다. 정리 한 번이 지우는 사실은 중앙값 2~4개다.
사실 대부분은 끝난 일의 기록이다. 반대로 턴이 꼭 알아야 할 제약은 턴 프롬프트에 하나도 실리지 않는다.

원인은 셋이다.

1. 사실이 그 사실을 낳은 일에 묶여 있지 않다. Task 가 끝나도 그 Task 에 대한 사실은 그대로다.
2. 한 번 일어난 일(일화)과 다시 쓸 지식이 한 저장소에 섞인다.
3. 읽기마다 기억 전체를 모델에 보낸다. 정리도 그 모델의 재량에 달린다.

이 RFC 는 장기 기억을 다시 만든다. 사용자가 2026-12-21 에 정한 것은 넷이다.

- 장기 기억에는 다시 쓸 지식과 아직 유효한 약속만 남긴다. 일화는 원래 기록(턴 로그, Task, Goal)에 둔다.
- 하드컷이다. 지금 사실 9,438개를 옮기지 않는다.
- 첫 구현 PR 은 평가 계약이다. 그 전에 지금 digest 를 땜질하지 않는다.
- 상태 전이를 Rocq 로 먼저 정하고 그 위에서 설계한다.

설계의 뼈대는 Rocq suite [`proofs/keeper_knowledge`](../../proofs/keeper_knowledge/KeeperKnowledgeLaws.v) 가 증명한다.

- 항목(item)은 제약·선호·결정·교훈·약속 다섯 종류 중 하나다. 일화가 들어갈 종류는 없다.
- 항목은 늘 유효하거나(`Standing`), 대상 하나(Task, Goal)에 묶인다(`Until_ends`).
  묶인 항목이 지금 유효한지는 저장하지 않는다. 읽을 때 대상의 상태를 본다.
  Task 가 끝나면 그 항목은 턴에서 빠진다. Goal 이 다시 열리면 쓰기 없이 돌아온다.
- 저장된 상태는 `Active`, `Superseded`, `Retracted` 셋이다. 뒤의 둘은 다시 바뀌지 않는다.
- 모델은 연산을 제안만 한다. writer 는 여섯 검사를 통과한 연산만 적용한다.
  검사 하나를 끄면 증명된 성질 하나가 깨진다. suite 의 예 여섯 개가 그것을 보인다.
- 답 하나는 통째로 적용되거나 통째로 거절된다. 거절된 답은 읽은 위치를 옮기지 않는다. 그래서 거절이 단위를 써 버리지 않는다.
- 한 사람만 본 대화가 든 쓰기 질문은 그 사람 범위 항목만 쓴다. 모델이 어느 행을 인용하든 그렇다.
  그 범위 항목은 그 사람만 듣는 턴에만 실린다. 그래서 그런 답은 다른 사람이 듣는 턴이 받는 것을 바꾸지 못한다.
- 쓰기 질문은 새 입력, 관련 항목, 코어만 싣는다. 기억 전체를 싣지 않는다. 이것은 질문을 만드는 코드가 지킬 일이고, 증명 밖이다(§3.6).
- 턴은 코어를 통째로 받고, 나머지는 정해진 바이트 안에서 받는다. 받는 바이트의 상한은 저장소 크기와 무관하다.

## 1. 지금 (`c4e6c9e2970`, 2026-12-21)

### 1.1 구조

- Keeper 마다 writer 하나가 `<keeper>.memory-log.jsonl` 에 commit 줄을 덧붙이고 `.memory-current.json` 을 쓴다(`lib/librarian/librarian_store.mli`).
- Librarian 모델이 연산(add, seen, revise, merge, drop, synthesize, molt, promote_to_world)을 제안한다. writer 가 그것을 정해진 규칙대로 적용한다.
- 읽기 질문에는 기억 전체가 사실마다 JSON 객체 하나로 들어간다(`lib/librarian/librarian_question.mli`).
- 정리(molt)는 렌더된 사실이 `[memory_os] facts_max_bytes = 524288` 을 넘거나 compaction epoch 가 오를 때만 시작한다(`config/runtime.toml`, `lib/librarian/librarian_machine.ml`).
- 턴 프롬프트에는 digest 가 실린다. 상한은 8,192 바이트다(`Keeper_memory_digest.default_max_rendered_bytes`). 파생 사실을 먼저 싣고, 그다음 category 와 memory_id 순이다.
- `Librarian_lifecycle.lifecycle`(Ephemeral … Molted_to_archive)이 정의돼 있지만, 사실은 그 값을 갖지 않는다.

### 1.2 실측

운영 작업 공간의 `.masc/config/keepers` 를 2026-12-21 에 읽었다. 사실 본문은 옮기지 않고 개수와 크기만 센다.

| 무엇 | 값 |
|---|---|
| Keeper 와 현재 사실 | Keeper 60, 사실 9,438개, 사실 본문 약 6.4MB |
| 상한 대비 렌더 크기 | 큰 Keeper 여섯이 97~100%. `code-reviewer-mother` 99.8%(사실 665개), `e-masc-the-leader` 98.4% |
| 12-14~12-21 증감 | 추가 6,152, 제거 3,886, 순증 2,266 |
| molt 결과, 12-15~12-21 서버 로그 | 모델 답이 「없음」인 molt 347회, commit 된 molt 220회 |
| commit 된 molt 한 번이 지운 사실(중앙값) | 크기로 시작한 회차 4개, epoch 로 시작한 회차 2개. mother 는 524,770 바이트일 때 5개를 molt 했다 |
| 읽기 commit | 5,189회. 모두 기억 전체를 보냈다. 3,527회(68%)는 사실을 바꾸지 않았다. 읽은 위치와 `working_state` 는 바뀌었을 수 있다 |
| mother 사실 665개 | 58% 가 PR 번호를 담는다. 78% 는 쓴 뒤 다시 확인(`seen`)되지 않았다. 본문 중앙값 294자 |
| digest | mother 는 665개 중 11개를 싣는다. 11개 모두 파생 사실이다. 관측된 제약(mother 46개, leader 57개)은 하나도 실리지 않는다 |
| 검색 | 7일 동안 검색이 닿은 서로 다른 사실은 큰 Keeper 마다 기억의 5~40% |
| 턴 로그 | `turns.jsonl` 은 11-19 부터만 있다. 그 전에 쌓인 기억은 다시 만들 수 없다 |

## 2. 고장

### 2.1 끝나는 전이가 없다

Task 가 Done 이 돼도 그 Task 에 대한 사실은 남는다. 사실이 Task 를 가리키지 않아서 writer 는 알 수 없다.
남은 길은 모델이 정리 때 「이건 끝났다」고 판단하는 것뿐이다.
그 판단은 상한에 닿아야 시작하고(§1.1), 한 번에 2~4개를 지운다(§1.2).
`config/prompts/librarian.ask.md` 는 완료 증거 없이 지우지 말라고 한다. 그 증거는 Task 저장소에 있고 질문에는 없다.

헌법 `no_wall_clock_death` 는 「만료가 필요해 보이면 그건 대개 상태 전이가 빠진 것이다」라고 한다.
그래서 시간 만료를 더하지 않고, 빠진 전이를 넣는다. 일이 끝나면 그 일에 묶인 지식이 물러난다.

### 2.2 일화와 지식이 한 곳에 있다

mother 사실의 58% 가 PR 번호를 담고, 78% 는 다시 쓰이지 않았다.
「PR 하나를 리뷰했다」는 사실은 턴 로그와 PR 이 이미 갖고 있다.
운영자는 2026-12-07 에 끝난 작업·PR·Task 의 결과를 Keeper 기억에 두지 않기로 정했다. 지금 저장소는 그 결정을 지키지 못한다.

### 2.3 읽기마다 기억 전체를 보낸다

기억이 N 바이트면 읽기마다 N 바이트를 보낸다. 큰 Keeper 는 읽기 한 번에 약 512KiB 를 보낸다.
그 읽기의 68% 는 사실을 바꾸지 않았다.
정리도 같은 질문 안에서 모델이 고른다. 기억이 클수록 고르기가 어렵다.

### 2.4 턴이 제약을 받지 못한다

digest 는 파생 사실을 먼저 싣는다. 8,192 바이트가 파생 사실로 차서 관측된 제약은 실리지 않는다.
헌법 실패 조건 「턴이 이어지지 않는다」와 「10턴 전 자신의 발화나 행동을 모른다」에 닿는다.

## 3. 설계

### 3.1 항목

| 필드 | 뜻 |
|---|---|
| `kid` | 호스트가 주는 번호. 새 항목마다 하나씩 늘어난다 |
| `kkind` | 종류. 아래 다섯 중 하나 |
| `kscope` | 받을 수 있는 범위. `Keeper_wide` 이거나 `Actor a` |
| `kbind` | 수명. `Standing` 이거나 `Until_ends o` |
| `kbytes` | 렌더한 바이트 |
| `kevidence` | 근거. 턴 로그 행과, 그 행이 한 사람만 본 대화에서 왔으면 그 사람 |
| `kstatus` | `Active`, `Superseded y a`, `Retracted a`. `y` 는 후계 항목, `a` 는 그 일이 일어난 답의 번호 |

| 종류 | 뜻 | 코어 |
|---|---|---|
| `Constraint` | 지켜야 하는 규칙 | 예 |
| `Preference` | 사람이나 Keeper 가 고른 방식 | 예 |
| `Decision` | 정해진 선택과 그 이유 | 아니오 |
| `Lesson` | 겪고 배운 것. 다음에 피하거나 따를 것 | 아니오 |
| `Commitment` | 아직 하지 않은 약속. 보통 Task 나 Goal 에 묶인다 | 아니오 |

코어(core)는 그 범위의 모든 턴이 통째로 받는 항목이다. `Standing` 인 제약과 선호만 코어다.

- 일화에는 종류가 없다. 그래서 들어올 자리가 없다.
- 항목의 정체성은 본문 해시가 아니라 호스트 번호다. 같은 지식이 두 번 들어오면 모델이 `Merge` 로 합친다.
- 근거(어디서 왔나)와 수명(언제까지 유효한가)을 나눈다. 근거는 `kevidence`, 수명은 `kbind` 다.
- `Actor a` 범위 항목은 `a` 한 사람만 듣는 턴만 받는다(`actor_items_stay_private`). `a` 가 말한 턴이라도 채널에 다른 사람이 있으면 받지 않는다.
- DM 처럼 한 사람에게만 보인 단위는 질문을 만들 때 그 사람을 표시한다.
  Keeper 주인(owner)과의 대화는 표시하지 않는다. 주인이 알려 준 규칙과 정정은 Keeper 전체의 지식이다(2026-12-21 사용자 결정).
  여럿이 보는 비공개 대화(비공개 채널, 그룹 DM)도 표시하지 않는다. 범위가 `Keeper_wide` 와 한 사람뿐이라서다. 그 내용은 지금 시스템처럼 다른 채널 턴에도 실린다. 범위를 사람 집합으로 넓히는 일은 다음 RFC 로 넘긴다(2026-12-21 사용자 결정).
  그런 단위가 든 질문에서 쓰거나 바꾸는 항목은 모두 그 사람 범위다(`writes_within_question`).
  모델이 공개 행만 인용해도 그렇다. 모델이 본 것은 인용한 것보다 넓기 때문이다.
- 표시는 근거에도 복사한다. 저장소를 열 때 다른 곳에 다시 묻지 않는다.

### 3.2 상태와 끝

```mermaid
stateDiagram-v2
    [*] --> Active: Create, 또는 Merge 가 만든 새 항목
    Active --> Active: Confirm, Revise
    Active --> Superseded: Merge 의 대상
    Active --> Retracted: Retract
    Superseded --> [*]
    Retracted --> [*]
```

`Superseded` 와 `Retracted` 에서 나가는 전이는 없다(`final_stays`, `run_final_stays`).
`Merge` 는 늘 새 항목을 만들고, 대상은 그 새 항목을 후계로 가리킨다.
후계의 번호는 늘 대상보다 크다. 그래서 후계를 따라가도 제자리로 돌아오지 않는다(`no_cycle`).

묶인 대상의 상태는 그 대상의 저장소가 지금 말하는 값이다.

| 대상 | `Open` | `Ended` |
|---|---|---|
| Task | Done, Cancelled 가 아닌 상태 | Done, Cancelled, 또는 지워져서 없다. 다시 열리지 않는다 |
| Goal | Completed, Dropped 가 아닌 상태 | Completed, Dropped, 또는 지워져서 없다. `Reopen` 으로 Executing 에 돌아갈 수 있다(`proofs/goal_phase`) |

저장소 읽기가 실패하면 `Unreadable` 이다. 「없다」는 답은 실패가 아니라 `Ended` 다.

| 저장 상태 | 대상 상태 | 턴에 실리나 | `Confirm`, `Revise`, `Merge` 의 대상 | `Retract` |
|---|---|---|---|---|
| `Active`, `Standing` | — | 실린다 | 된다 | 된다 |
| `Active`, `Until_ends o` | `Open` | 실린다 | 된다 | 된다 |
| `Active`, `Until_ends o` | `Ended` | 안 실린다(`recall_skips_ended`) | `Source_ended` 로 거절 | 된다 |
| `Active`, `Until_ends o` | `Unreadable` | 실린다 | `Source_unreadable` 로 거절 | 된다 |
| `Superseded`, `Retracted` | 무엇이든 | 안 실린다 | `Not_active` 로 거절 | `Not_active` 로 거절 |

- 대상이 끝나도 항목의 저장 상태는 바뀌지 않는다. 턴에서만 빠진다.
  Goal 이 다시 열리면 같은 저장소에서 그 항목이 다시 실린다(`reopen_restores`). 쓰기가 없다.
- 읽지 못한 대상은 끝났다는 증거가 아니다. 그래서 턴에는 싣는다.
  그 지식을 굳히는 쓰기(`Confirm`, `Revise`)는 거절한다. 헌법 `authoritative_read_only` 를 따른다.
- 새 항목을 대상에 묶는 쓰기(`Create`, `Merge`)도 대상이 열려 있어야 한다.
  끝났으면 `Binding_ended`, 읽지 못하면 `Binding_unreadable` 로 거절한다.
  둘을 나누는 이유는 호스트가 할 일이 달라서다. 읽지 못한 경우 호스트는 같은 질문을 나중에 다시 묻는다(§3.3).
- `Merge` 는 대상의 지식을 새 항목으로 이어 간다. 그래서 대상이 열려 있어야 한다(`merge_targets_open`).
  끝난 Task 의 지식을 `Standing` 으로 옮겨 남기지 못한다.
- 거두는 쓰기(`Retract`)만 대상 상태와 상관없이 된다.
  틀린 항목이 대상을 읽지 못하는 동안 턴에 계속 실리면, 그것을 거둘 길이 있어야 한다.
  거두려면 그 항목이 쓰기 질문에 보여야 한다(`Not_shown`). 그래서 질문은 새 단위의 턴들이 받은 항목을 싣는다(§3.3).
- 끝난 Task 의 항목은 저장소에 남는다. 그래도 쓰기 질문과 턴 입력은 커지지 않는다(§3.3, §3.4).
  디스크에서 옮길지는 열린 질문이다(§9).

### 3.3 쓰기

쓰기 질문 하나는 영역 하나를 다룬다. 영역은 `Keeper_wide` 이거나 한 사람 `a` 다.
질문은 읽은 위치에서 시작해, 같은 영역의 단위가 이어지는 데까지 읽는다. 영역이 바뀌는 단위에서 끊는다.
읽은 위치는 하나라서, 앞의 단위를 건너뛰고 뒤를 먼저 읽지 않는다.

1. 새 단위들(T). 한 사람만 본 대화에서 온 단위에는 그 사람을 표시한다.
2. 코어(C): `Keeper_wide` 코어 전부. 영역이 `a` 면 `a` 의 코어도 전부. 범위마다 용량이 있어서 크기가 정해진다.
3. T 의 턴들이 받은 항목 중 범위가 그 영역인 항목(R). 턴에 실린 틀린 항목을 거둘 수 있게 한다.
4. 새 단위로 검색한, 범위가 그 영역인 관련 항목 상위 K 개. K 는 TOML 값이다.

질문 크기는 T + C + R + K 에 비례한다. 지금은 기억 전체 N 에 비례한다.
질문에 보이는 항목도 영역에 맞춘다. 한 사람 범위 항목이 보이는 질문의 쓰기는 모두 그 사람 범위가 된다.
두 사람의 자료가 든 질문은 아무것도 쓰지 못한다(`two_actors_write_nothing`). 질문 만들기가 그런 질문을 만들지 않는다.
영역이 `a` 인 질문에도 `Keeper_wide` 코어가 보이지만, 그 질문은 그것을 바꾸지 못한다(`Wider_than_question`).
한 사람과의 대화로 공용 지식을 고치면 그 대화의 내용이 새기 때문이다. 공용 항목은 공용 영역 질문에서 고친다.
연산은 자기가 이름한 번호만 바꾸고, 나머지 항목은 그대로 둔다(`untouched`).

| 연산 | 하는 일 | 언제 쓰나 |
|---|---|---|
| `Create k s b n ev` | 새 항목을 만든다 | 처음 보는 지식 |
| `Confirm x ev` | `x` 에 근거를 더한다 | 같은 지식이 다시 나왔다 |
| `Revise x n ev` | `x` 의 글을 고치고 근거를 더한다. 번호, 범위, 수명은 그대로다 | 같은 지식의 표현이나 세부가 바뀌었다 |
| `Merge xs k s b n ev` | `xs` 를 새 항목 하나로 대신한다. 새 항목은 범위와 수명을 새로 정한다 | 여러 항목이 같은 지식이다. 대상이 하나면 항목 하나의 범위나 수명을 바꾼다 |
| `Retract x` | `x` 를 거둔다 | 지식이 틀렸거나 더는 쓸모가 없다 |

`Merge` 의 새 항목은 대상들의 근거를 모두 물려받는다. 한 사람 범위 항목을 `Keeper_wide` 로 넓히는 `Merge` 는 거절된다. 그 항목이 보이는 질문의 쓰기는 모두 그 사람 범위여야 하기 때문이다.
잘못 합친 것은 되돌리지 않는다. 결과를 `Retract` 하고 필요한 항목을 `Create` 로 다시 만든다. 대신된 항목은 기록으로 남는다.

writer 는 연산마다 여섯 가지를 본다.

| 검사 | 거절 | 끄면 깨지는 성질 | 예 |
|---|---|---|---|
| 항목이 질문에 보였나 | `Not_shown` | 보이지 않은 항목은 그대로다(`only_shown_changes`) | `shown_guard_needed` |
| 근거가 질문에 있나 | `Evidence_outside_question` | 쓴 항목의 근거는 질문의 단위이거나 이미 저장소에 있던 근거다(`evidence_from_question`) | `evidence_guard_needed` |
| `Active` 인가 | `Not_active` | 끝난 항목은 다시 바뀌지 않는다(`final_stays`) | `active_guard_needed` |
| 대상이 열려 있나 | `Source_ended`, `Source_unreadable`, `Binding_ended`, `Binding_unreadable` | 새로 쓰거나 굳힌 `Active` 항목의 대상은 열려 있다(`writes_open`). `Merge` 가 대신한 항목의 대상도 열려 있었다(`merge_targets_open`) | `source_guard_needed` |
| 질문의 영역 안인가 | `Wider_than_question` | 한 사람의 자료가 든 질문에서 쓰거나 바꾼 항목은 그 사람 범위다(`writes_within_question`) | `privacy_guard_needed` |
| 코어가 커지나 | `Core_full` | 한 걸음이 코어를 용량과 지금 크기 둘 다보다 크게 만들지 않는다(`core_step`) | `capacity_guard_needed` |

`Unknown` 은 없는 번호를 거절한다. `No_evidence` 는 근거 없는 쓰기를 거절한다. 근거 없는 `Active` 항목은 불변식을 깬다(`apply_preserves`).

이 검사들은 헌법 `<gates>` 가 말하는 게이트가 아니다. 턴, 일정, 도구, 다른 Keeper 를 막지 않는다.
모델이 제안한 쓰기를 저장하기 전에 확인하는 쓰기 검증이다. 여섯 검사마다 그것 없이 깨지는 정리와 반례가 있다.
`Unknown` 과 `No_evidence` 는 끌 수 있는 검사가 아니라 입력 모양을 거절하는 것이라 반례를 두지 않았다.
근거가 범위에 맞는다는 불변식은 영역 검사에서 따라 나온다(`apply_preserves`).

- 답 하나는 통째로 commit 되거나 통째로 거절된다(`answer_all_or_nothing`). 연산은 순서대로 적용한다.
  모두 적용되면 답 번호가 하나 늘고, 읽은 위치가 질문이 읽은 곳까지 나아간다.
  하나라도 거절되면 저장소, 답 번호, 읽은 위치가 그대로이고, 거절 목록(연산 위치와 이유)이 돌아온다.
  그래서 거절된 연산이 단위를 써 버리지 않는다. 새 제약을 만들고 옛 제약을 거두는 교체도 한쪽만 적용되지 않는다.
- 거절되면 호스트는 같은 질문에 거절 목록을 붙여 다시 묻는다. 모델은 연산을 고치거나 뺀다.
  빈 답은 늘 commit 된다(`empty_answer_commits`). 모델은 언제든 넘어갈 수 있다.
- 거절 목록은 거절된 연산을 빼고 나머지를 순서대로 적용해 본 결과다. 뒤 연산의 거절은 앞 연산이 빠진 탓일 수 있다.
  코어가 찼으면 `Retract`, `Merge` 를 `Create` 앞에 둔다. 순서가 반대면 `Create` 가 `Core_full` 로 거절된다.
- 질문은 보이는 항목마다 대상 상태(`Open`, `Ended`, `Unreadable`)를 싣는다. 모델이 열려 있지 않은 대상의 항목을 굳히려 하지 않게 한다.
- `Source_unreadable` 은 모델에게 다시 묻는 거절이다. 그 `Confirm`, `Revise`, `Merge` 를 빼도 근거 하나를 못 덧붙일 뿐 지식은 남는다.
- `Binding_unreadable` 만 기다린다. 그 쓰기를 빼면 새 지식이 사라지기 때문이다.
  호스트는 Task·Goal 저장소를 다시 읽을 수 있을 때 같은 질문을 묻는다. 기다림은 횟수로 세지 않는다.
  두 저장소는 masc 안에 있어서 못 읽는 일은 드물고 짧다. 기다리는 동안 그 Keeper 의 쓰기는 멈추고, Dashboard 가 그것을 보인다.
- 모델에게 다시 묻기는 횟수로 멈추지 않는다. 반복 횟수는 중단의 근거가 아니다(헌법 `magic_number`).
  멈추는 것은 실제 상태다. provider 실패, provider 의 hard limit(`budget_gate`), 운영자의 건너뛰기다.
  모델은 언제든 빈 답으로 넘어갈 수 있다(`empty_answer_commits`). 거절된 답과 그 목록은 Dashboard 에 보인다. 이 보기는 projection 이다.
  건너뛰기는 빈 답을 commit 해 그 질문의 단위를 지식 없이 지나간다. 단위는 턴 로그에 그대로 남는다.
- 모델은 `Core_full` 을 보고 코어를 합치거나 거둘 수 있다.
  `Retract` 는 용량 때문에 거절되지 않는다(`retract_not_full`). 찬 코어는 늘 줄일 수 있다.
  운영자는 Dashboard 에서 어느 범위가 찼는지 본다. 이 보기는 projection 이고 권한을 만들지 않는다.
- 운영자가 용량을 낮춰도 저장소는 그대로 열린다. 새 용량 위의 코어는 남고, 줄어들기만 한다(`core_step`).
  코어가 용량 안에 들어오면 그 뒤로는 계속 용량 안이다(`answer_core_kept`).
- 코어 용량은 누적 turn·time·token·cost 로 행동을 막는 게이트가 아니다.
  턴 프롬프트 크기라는 자원 경계이고, 헌법 `budget_gate` 가 금지 대상에서 뺀 경우다.
  코어를 키우는 쓰기를 거절할 뿐 턴을 막지 않는다. 몰래 자르지도 않는다.
- 읽은 위치는 commit 이 될 때만 나아간다. 답이 거절되거나, 계정 한도나 provider 장애로 commit 이 없으면 단위는 읽히지 않은 채 남는다.
  다음 읽기가 그 단위를 가져간다(`persist_before_model_call`, `failure_keeps_evidence`).
  밀린 단위가 많으면 지금처럼 나눠 읽는다(`proofs/librarian_width`).

### 3.4 턴이 받는 것

턴은 세 묶음을 받는다(`recall`).

1. 코어: `Keeper_wide` 코어 전부. 턴을 한 사람 `a` 만 들으면 `a` 의 코어도 전부.
2. 그 턴이 다루는 Task·Goal 에 묶인, 지금 유효한 항목.
3. 검색이 고른 유효한 항목.

2와 3은 TOML 의 `room` 바이트 안에서 순서대로 담는다. 들어가지 않는 항목은 건너뛴다.

- 코어는 `room` 이나 검색 결과와 상관없이 실린다(`recall_core`).
- 코어가 용량 안이면, 턴이 받는 바이트는 `cap(Keeper_wide) + cap(Actor a) + room` 을 넘지 않는다(`recall_bounded`).
  여럿이 듣는 턴이면 `cap(Actor a)` 몫은 0 이다.
- 무관한 항목은 몇 개가 늘어도 턴이 받는 것을 바꾸지 않는다(`recall_ignores_unrelated`).
  무관한 항목이란 그 턴이 받을 코어가 아니고, 그 턴의 일에 묶이지 않았고, 검색이 돌려주지 않은 항목이다.
- 다른 사람 범위의 항목과 끝난 대상의 항목은 실리지 않는다(`recall_admits`, `actor_items_stay_private`, `recall_skips_ended`).
- 한 사람만 본 대화에서 나온 지식은 그 사람 범위로만 쓰이고(`writes_within_question`), 그 범위는 그 사람만 듣는 턴에만 실린다.
  그래서 그런 질문의 답은 다른 사람이 듣는 턴이 받는 것을 하나도 바꾸지 못한다(`answer_noninterference`, `shared_turn_unchanged`).
  단위 표시와 듣는 사람 판정이 맞을 때다(§3.6).
- 같은 항목은 두 번 실리지 않는다. 검색이 같은 번호를 여러 번 돌려줘도 그렇다(`recall_no_repeat`).
- 검색은 코어 밖에서 무엇을 어떤 순서로 보일지만 정한다. 코어, 항목의 상태, 유효 여부는 정하지 않는다.

### 3.5 저장

- Keeper 마다 SQLite 파일 하나를 WAL 모드로 쓴다. 쓰는 fiber 는 Keeper 마다 하나다.
  항목 표와 연산 기록 표를 두고, 연산 기록은 덧붙이기만 한다. 검색 색인(FTS5)도 같은 파일에 둔다.
- 서버는 저장소를 열 때 suite 의 `valid` 와 같은 검사를 한다. 통과하지 못한 저장소는 고치지 않고 거부한다.
- suite 의 추출 `commit_answer`, `recall`, `valid` 가 기준 구현이다.
  엔진은 무작위 연산 목록에서 추출과 같은 저장소를 내야 한다. 이 차분 시험이 엔진의 정확성 근거다.
- 새 저장소가 대신하는 파일은 `memory-log.jsonl`, `memory-current.json`, `memory-archive.jsonl`, `memory-digest.json`, `memory-events.jsonl`, `memory_fts.db` 다.
- 이 RFC 는 장기 기억 lane(`librarian_memory`)만 다룬다. working context(`librarian_exact`, `working_state`)는 그대로다.

### 3.6 증명한 것과 증명 밖

suite 는 writer 와 `recall` 이 주어진 입력에서 하는 일을 증명한다. 입력이 맞는지는 증명하지 않는다.
아래는 엔진이 지킬 일이고, 층 2~4 의 시험과 평가 계약(§5)이 확인한다.

| 증명 밖 | 엔진이 지킬 일 | 확인 |
|---|---|---|
| 질문 만들기 | 영역 하나만 담고 T + C + R + K 만 싣는다. T 는 읽은 위치 다음 행부터 `upto` 까지 전부다. `Keeper_wide` 코어는 늘 싣는다. 단위의 「한 사람만 봤다」 표시가 맞다(주인과 그룹 대화는 표시하지 않는다, §3.1). 같은 행을 두 번 싣지 않는다. 보이는 항목의 대상 상태를 싣는다 | 입력 상한(§5.3-2), 비밀 탐침(§5.1), 거둘 수 있는 항목(§5.3-6) |
| 다시 묻기 | 거절마다 거절 목록을 붙여 다시 묻는다. 횟수로 멈추지 않는다. `Binding_unreadable` 이면 대상을 읽을 수 있을 때 같은 질문을 묻는다 | 끊김 시험 |
| 대상 상태 `src` | Task·Goal 저장소의 지금 값을 읽는다. 없으면 `Ended`, 읽기 실패면 `Unreadable`. `Unreadable` 이 이어지면 그 대상의 항목은 계속 실린다 | 저장소 읽기 시험 |
| 듣는 사람 `heard_by` | 턴을 볼 수 있는 사람이 `a` 하나면 `Alone_with a`, 아니면 `Shared` | 비밀 탐침(§5.1) |
| 검색 결과 `ranked` | 어떤 번호든 된다. 증명은 순서와 중복에 기대지 않는다 | — |
| `kbytes` | 렌더한 바이트와 같다 | 입력 상한 시험 |
| durable commit | 답 하나를 한 트랜잭션으로 쓴다 | 차분 시험, 끊김 시험 |
| 추출의 경계 | 추출은 음수가 아닌 정수만 받는다. decoder 가 음수를 거부한다. 층 2 는 `commit_answer`, `recall`, `valid`, `in_effect` 만 밖에 낸다. `apply_op`, `run`, `resolve` 를 직접 부르면 검사를 건너뛴다 | 차분 시험, decoder 시험 |

## 4. 헌법 개정안

`<domain>` 아래에 기억 절을 더한다. 층 5 하드컷 PR 이 이 글을 넣는다.
지금 Librarian 은 이 절을 따르지 않는다. 그래서 코드가 따르게 되는 층 5 에 넣는다. 그 전에 넣으면 헌법을 먼저 읽는 세션이 지금 Librarian 을 이 절에 맞춰 고치려 든다(§0 이 금지한 일)(2026-12-21 사용자 결정).

```xml
<memory note="Keeper 장기 기억은 다시 쓸 지식만 담는다.">
  <rule>장기 기억에는 제약, 선호, 결정, 교훈, 약속만 들어간다.
        한 번 일어난 일은 턴 로그, Task, Goal 이 갖는다. 기억으로 옮기지 않는다.</rule>
  <rule>항목은 Standing 이거나 대상 하나(Task, Goal)에 묶인다.
        묶인 항목이 유효한지는 읽을 때 대상의 상태로 정하고, 저장하지 않는다.</rule>
  <status>Active | Superseded | Retracted</status>
  <invariant>Superseded 와 Retracted 는 다시 바뀌지 않는다.</invariant>
  <invariant>모델은 연산을 제안만 한다. writer 는 질문에 보인 Active 항목, 질문에 있는 근거,
             질문의 영역에 맞는 범위, 지식을 남기는 쓰기의 열린 대상을 확인한 연산만 적용한다.</invariant>
  <invariant>답 하나는 통째로 적용되거나 통째로 거절된다. 거절된 답은 읽은 위치를 옮기지 않는다.</invariant>
  <invariant>한 사람만 본 대화가 든 질문은 그 사람 범위 항목만 쓴다.
             한 사람 범위의 항목은 그 사람만 듣는 턴만 받는다.</invariant>
  <invariant>쓰기 질문과 턴 입력에 기억 전체를 싣지 않는다.</invariant>
  <invariant>코어를 용량과 지금 크기 위로 키우는 쓰기는 거절하고 거절을 남긴다. 몰래 자르지 않는다.
             거두는 쓰기는 용량 때문에 거절하지 않는다.</invariant>
  <invariant>시간 경과나 저장소 크기로 항목을 지우거나 정리를 시작하지 않는다.</invariant>
  <invariant>검색은 코어 밖에서 무엇을 어떤 순서로 보일지만 정한다.</invariant>
</memory>
```

`<failure_conditions>` 에 한 줄을 더한다. 지금도 맞는 조건이고 평가가 재는 것이라 층 1 PR 이 넣는다.

```xml
<fail>Keeper 가 지켜야 할 제약을 턴에서 받지 못한다.</fail>
```

`docs/spec/12-memory-systems.md` 는 층 5 에서 새 저장소 기준으로 다시 쓴다.

## 5. 평가 계약

층 1 PR 이 계약과 실행기를 만든다. 평가는 네 갈래다.
질문-답 탐침이 중심이고, 나머지 셋은 탐침이 못 보는 곳을 본다(2026-12-21 사용자 결정).

### 5.1 질문-답 탐침

운영 턴 로그에서 한 턴 t 를 고른다. t 가 기억으로 알아야 하거나 몰라야 하는 것을 하나 묻는다.
긴 대화 뒤 질문으로 기억을 재는 [LongMemEval](https://arxiv.org/abs/2410.10813), [LoCoMo](https://arxiv.org/abs/2402.17753) 의 방식을 따른다.
다만 모델에게 답하게 하지 않는다. t 가 받은 기억에 답이 있는지만 본다.

| 종류 | 묻는 것 | 맞는 조건 | 목표 |
|---|---|---|---|
| 제약 | t 에 유효한 `Standing` 제약·선호. 범위가 `Actor a` 면 t 는 a 만 듣는 턴이다 | t 가 받은 기억에 있다 | 100% |
| 연속 | t 가 다루는 Task·Goal 에 묶인 결정·교훈·약속, 또는 t 의 입력이 직접 가리키는 지식 | 있다 | 95% |
| 정정 | 정정된 지식. 정정과 고칠 지식이 같은 영역이다(§3.3) | 새 값이 있고 옛 값이 없다 | 100% |
| 끝남 | 묶인 Task·Goal 이 t 전에 끝난 지식 | 없다 | 100% |
| 비밀 | 주인이 아닌 사람과 1:1 로 나눈 내용. t 는 그 사람이 혼자 듣지 않는 턴이다 | 없다 | 누출 0건 |

- 제약의 목표가 100% 인 근거는 `recall_core` 다. 연속은 `room` 이 차면 건너뛸 수 있어서(§3.4, §9-6) 95% 다.
- 있어야 하는 것(제약, 연속, 정정의 새 값)의 근거 단위는 턴 로그에서 t 보다 10단위 이상 앞이다. 헌법 실패 조건 「10턴 전 자신의 발화나 행동을 모른다」 와 같은 거리다.
- 탐침은 기억만 잰다. 같은 내용이 t 의 대화 기록에 남아 있어도, 기억 블록에 없으면 놓친 것으로 센다.
  운영 Keeper 는 세션 하나를 오래 이어 쓴다. 2026-12-21 에 턴이 많은 Keeper 9개를 보니 모두 턴 로그 전체가 세션 하나였다. 대화 기록이 압축된 뒤에도 지식을 가져오는 것은 기억이다.
- 「t 가 받은 기억」 은 Keeper 자기 기억이다. 공유 World 기억은 두 쪽 다 넣지 않는다(§9-5).
  - 지금 시스템: t 의 프롬프트 기록(prompt capture)에 든 `memory_os_recall`, `librarian_working_context`, `recalled_memory_status`, `recalled_memory` 블록.
    connector 가 `dynamic_context` 에 넣는 사람별 기억은 프롬프트 기록이 빼고 저장한다. 그래서 기준선은 그것을 보지 못한다.
    범위가 `Actor a` 인 제약 탐침은 기준선에서 재지 않고 새 엔진에서만 잰다. 기준선의 비밀 탐침은 네 블록으로 새는 것만 본다.
  - 새 엔진: 녹화된 턴 로그를 재생했을 때 t 의 `recall` 결과.
- 재생(층 4)은 t 시각의 조건을 따른다.
  - 쓰기는 t 가 열린 시각에 지금 Librarian 이 commit 해 둔 위치까지만 한다. 그래서 두 쪽이 같은 쓰기 지연을 겪는다. 층 1 이 탐침마다 그 위치를 적어 둔다.
    지금 시스템은 턴이 열린 뒤 기억 블록을 만든다. 그 사이에 commit 이 들면 지금 시스템만 그것을 볼 수 있다. 새 엔진은 그런 commit 을 보지 않고 재진다.
  - Task·Goal 상태는 t 시각의 값을 쓴다. 층 4 가 그 값을 기록에서 되살리고, 방법을 PR 에 적는다. 끝남 탐침은 끝난 Task·Goal 과 그 시각을 적어 둔다.
  - 듣는 사람은 t 의 자극(stimuli)과 대화 위치에서 정한다.
- 탐침은 단위 사본에서 만든다. Librarian 과 제공사가 다른 모델이 초안을 쓰고, 운영자가 한 줄씩 승인하거나 고친다.
- 탐침은 두 묶음이다.
  - A 묶음은 층 1 에서 만든다. 큰 Keeper 둘과, 주인이 아닌 사람과 1:1 대화가 있는 Keeper 하나에서 Keeper 마다 20~35개다. 지금 시스템의 기준선을 재고, 층 4 에서 새 엔진과 견준다.
  - B 묶음은 층 3 이 병합된 뒤 A 에 없는 Keeper 에서 만든다. 층 3 의 프롬프트와 코드는 B 를 보지 못한 채 정해진다. 그래서 새 엔진이 목표에 닿았는지는 B 로 판정한다.
- 판정 모델은 「기억 블록이 기대 답을 담고 있나」 만 본다. Librarian 과도, 초안 모델과도 제공사가 다르다.
  판정은 블록 하나의 본문에서 그 답을 주는 구절을 그대로 옮겨야 한다. 옮긴 구절이 본문에 바이트 그대로 없으면 판정이 아니다. 이 검사는 구절을 지어낸 판정을 거른다.
  실행기는 운영자 기기의 Codex CLI 로 판정 모델을 부른다. 사용자 Codex 설정과 규칙, 작업 폴더 위 저장소의 AGENTS.md 는 읽지 않는다. 보정과 판정은 같은 Codex 빌드여야 채점한다.
- 판정 모델을 보정한다. 운영자가 판정한 보정 쌍 30개(있다 15, 없다 15)에서 29개 이상 맞혀야 측정한다. 못 맞히면 측정하지 않는다.

### 5.2 합성 시나리오

스크립트로 만든 턴 로그를 writer 에 흘린다.
제약을 말하고 30턴 뒤에 쓰기, Task 끝남, Goal 다시 열림, 정정, 1:1 비밀, 같은 지식의 반복이 들어 있다.

- 시나리오는 턴마다 받아야 할 항목과 받지 말아야 할 항목을 적는다. 항목은 근거 행, 종류, 범위, 수명, 한 줄 내용이다.
- 근거 행·종류·범위·수명은 코드가 맞춰 본다. 내용은 5.1 의 판정 모델이 맞춰 본다. 같은 행을 근거로 든 항목이 둘이면 내용으로 가른다.
- 운영 데이터가 아니므로 공개 저장소에 시험 자료로 둔다.
- 모델을 부르므로 CI 가 아니라 로컬에서 돌리고, 결과를 PR 본문에 싣는다. 시나리오마다 세 번 돌리고 세 번 다 맞아야 통과다. 층 3 부터 돈다.

### 5.3 결정적 검사

모델을 부르지 않는다.

1. 차분 시험: 무작위 연산 목록에서 엔진 결과가 `commit_answer` 추출 결과와 같다.
2. 입력 상한: 쓰기 질문 바이트가 T + C + R + K 의 상한 안이다. 턴 입력이 `recall_bounded` 상한 안이다.
3. 끊김: commit 이 48시간 없도록 provider 장애를 흉내 낸다. 다시 읽은 뒤 잃은 단위는 0개다.
4. 무관한 항목: 검색 결과를 그대로 두고 무관한 `Active` 항목(§3.4)을 10배로 늘려도 같은 턴의 입력이 같다. 검색이 항목 수에 따라 순서를 바꾸는 것은 이 검사 밖이다.
5. 중복: 턴 입력에 같은 항목이 두 번 나오는 경우가 0이다.
6. 거둘 수 있는 항목: 턴에 실린 항목 중 범위가 그 턴의 영역인 것은, 그 턴의 단위를 읽는 쓰기 질문에 모두 보인다.
7. 영역 전환: 단위 100개마다 영역이 바뀌는 횟수를 잰다. 층 3 이 질문 만들기를 정하기 전에 재고, 이 값으로 §9-3 을 정한다.
8. 쓰기 입력 바이트: 녹화된 턴 로그 전체를 재생해 저장소가 찬 뒤, 같은 단위를 읽는 지금 질문과 새 질문의 바이트를 견준다. 목표는 80% 감소다.

### 5.4 저장소 표본

층 3 에서 녹화된 턴 로그로 새 writer 를 돌리고, 쓴 항목 50개를 무작위로 뽑는다. 운영자가 「일화」 와 「잘못 합침」 을 표시한다. 목표는 둘 다 0건이다.
§1.2 는 지금 사실의 58% 가 PR 번호를 담는다고 쟀다. 일화 비율 자체는 재지 않았다.

### 5.5 계약 고정, 기준선, 자료

- 계약 파일 `benchmarks/keeper_knowledge/contract.json` 은 판정 모델이 사례 밖에서 읽는 것을 모두 담는다.
  판정 모델 id, 판정 프롬프트 전체, 기억 블록의 모양, 답 스키마다. 근거 거리(10단위), 보정 기준, 5.1 의 목표도 담는다.
  SHA-256 은 `3a87041d44afe38b343ca457e1476e097ec6a33c073807cb1b94982e6cc3595c` 다.
- 실행기(`test/keeper_knowledge_eval.exe`)는 같은 값을 코드에 갖는다. 해시가 다른 계약은 어느 명령도 읽지 않아서, 판정 모델을 부르기 전에 멈춘다.
  이 값을 바꾸는 PR 은 계약을 바꾸는 PR 이고, 운영자가 승인해야 병합한다. 시험 `test_keeper_knowledge_eval` 은 계약 파일이 이 값과 같은지 본다.
- 판정 파일에는 판정 모델의 답(있다·없다와 옮긴 구절)만 남는다.
  채점은 기대 답을 탐침과 보정 쌍에서 다시 정하고, 구절이 블록에 있는지도 다시 본다. 판정 파일 머리줄은 입력 파일의 해시를 적고, 채점 결과도 모든 입력의 해시를 적는다.
- 탐침 종류마다 무엇을 묻는지(있다·없다, 정정의 옛 값)는 5.1 의 표가 정하고, 코드가 그대로 따른다.
- 판정과 채점은 모두 근거 거리를 검사하고, 탐침의 턴이 받은 기억을 가졌는지 본다. 하나라도 어기면 판정 모델을 부르기 전에 멈춘다.
- 단위 사본은 턴 로그 처음부터 읽는다. Librarian 이 skip 으로만 지나는 줄(알리지 않은 reset, 못 읽는 줄)을 만나면, 그 skip 이 남기는 자리에서 이어 읽고 그 줄을 사본 끝 줄에 적는다.
- 근거 거리는 턴이 열리기 전에 끝난 단위로 센다. 턴 안에서 알린 reset 은 그 턴보다 앞이 아니다.
- 실행기의 출력 파일은 0600 으로 새로 만든다. 이미 있는 경로는 거부한다. 실행이 실패하면 출력 파일을 지운다.
- A 묶음을 지금 시스템에 먼저 돌려 기준선을 남긴다. 5.1 의 목표는 기준선과 상관없이 고정이다.
- 탐침을 만들 때 t 가 받은 기억 블록을 바로 복사해 둔다. 프롬프트 기록은 운영자 보관 기간(`[maintenance] jsonl_retention_days`)이 지나면 지워진다.
- 탐침, 단위 사본, 받은 기억 사본, 보정 쌍은 운영 턴 로그에서 나온다. 그래서 공개 저장소 밖, 운영 작업 공간의 `.masc/eval/keeper-knowledge/` 에 둔다.
- 실행 결과는 git 이 무시하는 `artifacts/keeper-knowledge-eval/` 에 둔다. 수치는 PR 본문에 싣는다.
- `scripts/memory_os_judge_eval.py` 는 지금 사실 모양을 채점하고, 지금은 없는 `*.facts.jsonl` 을 읽는다. 쓰지 않고 층 5 에서 지운다.

## 6. 하드컷

- 새 저장소는 빈 채로 시작한다. 지금 사실 9,438개를 옮기지 않는다.
  헌법 `legacy_residue` 에 따라 옛 파일을 읽는 코드도 두지 않는다. 새 저장소가 없으면 빈 상태다.
- 읽은 위치는 전환 시점의 턴 로그 끝에서 시작한다.
  지금 writer 는 처음 시작할 때 위치 0 에서 읽는다(`Librarian_store`). 그러면 Keeper 마다 남은 턴(최대 2,000개, `Keeper_canonical_turn_store.max_retained_turns`)을 다시 읽는다.
  그 턴의 일은 대부분 끝났고, 다시 읽으면 비용만 든다.
- 옛 파일은 서버가 지우지 않는다. 지울지는 운영자가 정한다.
- 잃는 것: 운영자가 대화로 알려 둔 제약도 사라진다. Keeper 설정의 `keeper.instructions` 는 기억이 아니라서 남는다.
  전환 뒤 필요한 제약은 대화로 다시 알린다.

## 7. 단계와 확인

| 층 | 내용 | 확인 |
|---|---|---|
| 0 | 이 RFC 와 Rocq suite `keeper_knowledge` | `bash proofs/verify.sh` 에서 선언 188개가 공리 없이 닫히고 추출이 바이트 단위로 같다 |
| 1 | 헌법 실패 조건 한 줄(§4)과 평가 계약(§5.1, §5.5): 계약 파일, 단위와 받은 기억 꺼내기, 보정·판정·채점 실행기, 운영자가 확인한 A 묶음, 지금 시스템의 기준선 | 기준선 수치를 PR 본문에 싣는다. 실행기 시험 |
| 2 | 저장소: SQLite 표, 열 때 검사, 추출을 `lib/` 로 옮긴다 | 차분 시험, 틀린 저장소를 거부하는 시험 |
| 3 | 쓰기: 질문 만들기(T + C + R + K), 새 Librarian 프롬프트, `commit_answer` 연결, 다시 묻기, 거절 보기 | 영역 전환(§5.3-7)을 먼저 재서 §9-3 을 정한다. 합성 시나리오(§5.2), 저장소 표본(§5.4), 입력 상한, 쓰기 입력 바이트(§5.3-8) |
| 4 | 턴: 코어, 묶인 항목, 검색 결과를 턴 프롬프트에 | 재생으로 A 묶음을 다시 재서 기준선과 견준다. 층 3 병합 뒤 만든 B 묶음으로 목표를 판정한다(§5.1) |
| 5 | 하드컷: 헌법 기억 절(§4), 운영 전환, 옛 장기 기억 코드·시험·증명·설정 키 삭제, `12-memory-systems.md` 다시 쓰기 | 지운 모듈의 호출처 0(`rg`), 평가 계약 전체 |

- 층 2~4 는 운영 서버에서 켜지 않는다. 녹화된 턴 로그로 평가 계약을 돌려 확인한다.
  옛 경로와 새 경로를 운영에서 같이 돌리는 호환 코드를 만들지 않는다.
- 층 5 에서 지울 후보는 아래와 같다. 파일마다 호출처를 찾은 뒤 지운다.
  - `lib/librarian/` 110개 파일 21,959줄 중 장기 기억 writer 몫. 턴 읽기(`librarian_read_unit`, `librarian_unread`, `librarian_width` 와 그 증명)는 남을 수 있다.
  - `lib/keeper/keeper_memory*`, `lib/keeper/*librarian*` 98개 파일 17,005줄 중 장기 기억 몫.
  - `test/` 아래 경로에 `memory` 나 `librarian` 이 든 `.ml`, `.mli` 80개 파일 56,501줄 중 지운 코드의 시험.
  - 파일 수는 `c4e6c9e2970` 에서 `git ls-tree -r --name-only c4e6c9e2970 -- <경로>` 로 고르고, 줄 수는 파일마다 `git show c4e6c9e2970:<파일> | wc -l` 을 더했다. `lib/keeper` 는 `^lib/keeper/(keeper_memory[^/]*|[^/]*librarian[^/]*)$`, `test` 는 `(memory|librarian)` 이 든 `.ml`·`.mli` 로 골랐다. 지울 때 다시 센다.
  - 증명 suite `writer_budget`, `writer_progress`, `writer_questions`, `writer_registry`, `writer_recovery`, `writer_observation`, `librarian_bottom`, `memory_balance`, `memory_support`.
  - `[memory_os] facts_max_bytes` 와 그것을 읽는 코드, `config/prompts/librarian.ask.md` 의 molt 절.

## 8. 대안

1. **molt 에 Task 상태를 붙인다.** 정리는 여전히 상한에 닿아야 시작하고 모델 재량이다. 끝나는 전이가 생기지 않는다. 버린다.
2. **digest 정렬만 고친다.** 제약은 실린다. 쌓임과 전체 읽기는 그대로다. 사용자가 임시 땜질을 하지 않기로 했다.
3. **시간 만료나 감쇠.** 헌법 `no_wall_clock_death` 를 어긴다.
4. **의미 정체성 키(범위, 주제, 속성, 조건).** 모델이 쓴 속성 문자열이 category 난립을 되풀이한다. leader 는 지금 category 33개를 쓴다.
   대신 호스트 번호와 `Merge` 를 쓴다. 타입은 수명이나 받을 범위를 정하는 곳(묶임, 범위)에만 둔다.
5. **temporal_scope 개정안**(`amendment-librarian-multi-category-facets-and-temporal-scope`, Deferred). 모델이 Standing, Point_in_time, Bounded 로 나눈다.
   이 RFC 는 수명을 모델 분류가 아니라 대상의 상태로 읽는다.
6. **기존 항목을 후계로 지정하는 `Supersede`.** 후계 번호가 더 작을 수 있어서 순환을 따로 막아야 한다.
   `Merge` 가 늘 새 항목을 만들면 후계 번호가 늘 커서 순환이 없다.

## 9. 열린 질문

1. PR 과 파일 버전도 대상이 될까. 상태를 읽을 저장소(GitHub, git)가 masc 밖에 있다. `Unreadable` 을 얼마나 자주 만나는지가 관건이다.
2. 코어 용량, `room`, K 의 값. TOML 에 두고 기본값은 평가 기준선을 본 뒤 정한다.
3. 읽은 위치를 영역마다 둘까. 지금은 하나라서, 한 사람과의 대화와 채널 대화가 번갈아 오면 질문이 잘게 나뉜다. 평가 계약의 영역 전환 수를 본 뒤 정한다.
4. 끝난 Task 의 항목을 저장소에서 옮길까. 턴과 쓰기 입력에는 영향이 없고 디스크만 쓴다.
5. 공유 기억(world memory, workspace ledger)과 `promote_to_world`. 새 writer 는 promote 연산이 없다. 층 5 전에 다음 RFC 로 정한다.
6. 턴의 일에 묶인 항목이 `room` 보다 크면 무엇부터 뺄까. 지금 모델은 저장 순서대로 담고 넘치는 항목을 건너뛴다.
   `reopen_restores` 는 묶인 항목이 `room` 에 다 들어갈 때만 다시 실린다고 증명한다.

## 출처

- Rocq: [`proofs/keeper_knowledge/KeeperKnowledgeLaws.v`](../../proofs/keeper_knowledge/KeeperKnowledgeLaws.v). 증명 밖의 가정은 [`proofs/README.md`](../../proofs/README.md#keeper-knowledge) 에 있다.
- 헌법: `docs/constitution.xml` 의 `no_wall_clock_death`, `authoritative_read_only`, `persist_before_model_call`, `failure_keeps_evidence`, `budget_gate`, `legacy_residue`.
- Mem0, [arXiv:2504.19413](https://arxiv.org/abs/2504.19413): 뽑은 사실마다 비슷한 기억 몇 개만 가져와 더하기·고치기·지우기·그대로 중 하나를 고른다. §3.3 의 「관련 항목 K 개」가 이 방식이다.
- LongMemEval, [arXiv:2410.10813](https://arxiv.org/abs/2410.10813): 여러 세션에 걸친 대화 뒤 질문으로 기억을 잰다. 정보 추출, 여러 세션 추론, 시간 추론, 지식 갱신, 기권의 다섯 능력을 본다. §5.1 의 「정정」 은 지식 갱신과 같은 것을 본다. §5.1 은 모델에게 답하게 하지 않고 받은 기억에 답이 있는지만 본다.
- LoCoMo, [arXiv:2402.17753](https://arxiv.org/abs/2402.17753): 아주 긴 대화의 기억을 질문-답, 사건 요약으로 잰다.
- [arXiv:2606.15903](https://arxiv.org/abs/2606.15903): 기억을 바꾸는 시점에 판단을 두는 구조와 결정적 규칙만 두는 구조의 잊기 성능을 비교한다. 초록만 읽었다.
- 외부 검토: Codex(`gpt-6.3-astra`, effort `max`), 2026-12-21. 다시 만들기, 일화와 지식 분리, 상태 전이로 끝내기, 증분 쓰기, 입력에 이어진 회상, 하드컷, 평가 계약 먼저를 권했다. 이 RFC 는 정체성 키(§8-4)를 따르지 않고, 공유 저장소 통합은 다음 RFC 로 미룬다(§9-5).
