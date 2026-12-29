---
rfc: "keeper-memory-lifecycle-keeps-only-paths-that-do-work"
title: "Keeper Memory Lifecycle Keeps Only Paths That Do Work"
status: Draft
created: 2026-12-07
updated: 2026-12-29
author: vincent
related: []
---

# RFC keeper-memory-lifecycle-keeps-only-paths-that-do-work: Keeper 기억의 한살이를 한 장에 적고, 일하지 않는 길을 지운다

## 구현 현황 (2026-12-29)

4.2절과 5.1절에서 삭제를 제안한 두 기능은 아직 코드에 남아 있다.
`Librarian_plan`은 `Read (Range _)`에서도 `Molt`를 허용한다.
`keeper_memory_select`와 공유 기억의 호스트 선택은 같은 정책을 확인하며
저장소 설정은 `workspace_memory_selection_enabled = false`다. 꺼져 있으면
해당 도구를 제시하지 않고 호스트도 후보를 읽지 않는다. 켜져 있어도
공유 기억 도구를 직접 부르거나 불러올 수 있는 요청은 호스트 선택을 쓰지 않는다.
실제 입력 경로는 [Memory Systems](../spec/12-memory-systems.md#recall-contract)에 정리했다.

## 0. 요약

Keeper 기억이 언제 들어오고, 언제 빠지고, 빠진 뒤 어디에 남는지가 코드·프롬프트·문서마다 다르게 적혀 있다.
운영 기록으로 재 보면 실제로 일하는 길은 몇 개뿐이다.
이 RFC 는 한살이를 상태도 한 장으로 적고, 일하지 않는 길을 지운다.

- 남긴다: 정리 라운드 계기 둘(컨텍스트 정리, 크기 기준), 검색, 쓰기·철회, 보관소, 턴마다 붙는 digest 목록.
- 지운다: 아무도 쓰지 않는 생명주기 type, 보통 읽기 질문의 molt 허용, 꺼져 있는 「모델이 기억을 고르는 길」.

만드는 곳이 없는 계기 `Synthesis_cycle_completed` 는 #57669 에서 따로 지운다.

## 1. 한살이

코드는 origin/main `355aa7ea2a6` 에서 읽었다.

```mermaid
stateDiagram-v2
    [*] --> Current : Librarian add, keeper_memory_write
    Current --> Current : seen
    Current --> Absorbed : revise, merge, supersede
    Current --> Dropped : drop, keeper_memory_retract, support_lost
    Current --> Molted : molt in a molt round
```

| 상태 | 저장 위치 | Keeper 가 보는 길 |
|---|---|---|
| Current | `<keeper>.memory-current.json` | 턴마다 붙는 digest(`[memory_os] digest_max_bytes`), `keeper_memory_search` 의 `source=current` |
| Absorbed | commit log, `compact_log` 뒤에는 `<keeper>.memory-archive.jsonl` | `source=absorbed`·`all` |
| Dropped, Molted | 같은 곳 | `source=dropped`·`all` (`lib/keeper/keeper_memory_left.mli:37`) |

떠난 기억을 지우는 길은 없다.
보관소는 떠난 기억마다 줄이 남아 계속 자란다.
molt 는 「틀렸다」가 아니라 「자리를 비운다」는 뜻이라, 공유 장부에서는 지지를 잃지 않는다(RFC shared-ledger-keeps-support-through-molt-and-revise).

## 2. 정리 라운드 계기

정리 라운드는 Librarian 에게 현재 기억을 보이고 molt·merge·revise·synthesize·promote_to_world 를 묻는 질문이다.
무엇을 뺄지는 Librarian 이 정한다.
나이나 사용 횟수로 빼는 규칙은 없다(spec 12 「Librarian disposition」).

| 계기 | 만드는 곳 | 최근 7일 커밋 | 뺀 기억 | 합친 기억 |
|---|---|---|---|---|
| Keeper 컨텍스트 정리 epoch 커밋 | `lib/keeper/keeper_memory_writers.ml:56` | 134 | 539 | 125 |
| 커밋이 그린 현재 사실을 `memory_os.facts_max_bytes`(기본 512 KiB, `config/runtime.toml:129`) 너머로 키움 | `lib/keeper/keeper_memory_os_render.ml:166`, `lib/librarian/librarian_machine.ml:196` | 89 | 1,216 | 83 |
| (참고) 정리 라운드가 아닌 보통 읽기 질문 | `lib/librarian/librarian_plan.ml:238` | 1,854 | 0 | 2 |

기록이 남은 전체 기간으로 보면 다음과 같다.

- 컨텍스트 정리 라운드: 커밋 367번, 뺀 기억 2,210개
- 크기 기준 라운드: 커밋 152번, 뺀 기억 2,895개
- 보통 읽기: 커밋 16,296번, 뺀 기억 0개

잰 방법은 다음과 같다.

- 보관소의 상세 줄은 `source.trace_id` 를 가진다. 정리 라운드의 trace 이름은 계기에 따라 `compaction-epoch-`·`memory-growth-molt-` 로 시작한다(`lib/librarian/librarian_machine.ml:138`). 보통 읽기는 턴의 `trace-` 이다.
- 운영 작업공간 하나에서 2026-12-07 KST 에 셌다.
- 12-01~12-07 서버 로그에서 답을 받은 정리 라운드 241번 중 220번이 무언가를 바꿨다.

크기 기준은 사실상 Keeper 하나의 기억 상한이다.
가장 큰 세 Keeper 의 그린 크기는 기준의 98.6~99.7% 다. 렌더 형식을 다시 만들어 잰 값이라 ±1% 쯤 틀릴 수 있다.
기준을 넘는 커밋이 라운드를 부르고, 라운드가 기준 아래로 되돌린다.

## 3. 판정 기준

길 하나는 아래 둘을 모두 만족할 때 남긴다.

1. 운영에서 그 길을 여는 쪽과 받는 쪽이 둘 다 있다.
2. 기록된 기간에 그 길로 기억이 바뀌었거나 Keeper 에게 전달된 적이 있다.

둘 중 하나라도 아니면 지운다.
설정으로 꺼져 있는 길은 지울지 켤지를 운영자가 정한다(§5).

## 4. 지우는 것

### 4.1 아무도 쓰지 않는 생명주기 type

`Librarian_lifecycle.lifecycle`(`Ephemeral`·`Working`·`Consolidated`·`Canonical`·`Superseded_by`·`Molted_to_archive`)과 `transition` 은 운영 코드에서 부르는 곳이 없다.
`test/test_living_librarian.ml:55` 의 시험 하나만 부른다.
실제 한살이(§1)와 다른 생명주기가 한 모듈 안에 있어서, 읽는 사람이 둘 중 어느 것이 맞는지 헷갈린다.

type, `transition`, `invalid_transition`, 문자열 변환과 그 시험을 지운다.

### 4.2 보통 읽기 질문의 molt 허용

`Read_range` 질문은 `molt` 를 허용한다(`lib/librarian/librarian_plan.ml:238`, `config/prompts/librarian.ask.md:46`).
기록된 16,296번의 읽기 커밋에서 molt 는 0번이었다.

허용 목록에서 `molt` 를 뺀다.
그러면 「molt 는 정리 라운드에서만 일어난다」가 규칙이 된다.
읽기 답에 molt 가 오면 다른 거절 갈래와 같이 효과 없이 left out 으로 남는다.

`Make_room` 질문의 molt 허용은 그대로 둔다.
`Make_room` 은 자리가 모자랄 때 묻는 질문이라 molt 가 목적에 맞다.
보관소 기록만으로는 `Make_room` 커밋을 읽기 커밋과 가를 수 없어 따로 재지 못했다.

## 5. 운영자가 정한 것

### 5.1 모델이 기억을 고르는 길

모델로 기억을 고르는 소비자가 둘 있다.

- 턴마다 World 사실을 골라 동적 맥락에 넣는 길(`lib/keeper/keeper_run_tools_hooks.ml:711`, `lib/keeper/keeper_workspace_memory_host_recall.ml:289`)
- `keeper_memory_select` 도구(`lib/keeper/keeper_memory_select.ml:173`)

둘 다 `system_one.workspace_memory_selection_enabled`를 켜고 공유 기억 선택에 쓸 경로를 지정해야 돈다.
12월 7일 조사 때는 저장소 설정과 운영 설정 모두에서 꺼져 있었다.
그 기간에는 호스트가 World 사실을 고른 기록이 없었고 `keeper_memory_select` 호출은 `unavailable` 이었다.
11-01~12-07 에 `keeper_memory_select` 호출은 4번, `keeper_memory_search` 는 3,225번이었다.

같은 고르기 모듈을 쓰던 길이 하나 더 있었다.
지금은 없는 successor recall 길이다(#55423·#55426 에서 지움).
운영 `memory-selection-evaluations.jsonl*` 에는 10-12~11-20 기록이 남아 있다.
그중 고르기를 마친 760번은 모두 이 길의 것이다(purpose `successor_memory_recall`).
지금 두 소비자는 purpose 에 `current_input` 을 적는다.
이렇게 적힌 기록은 0건이다.

- **A. 지운다.** 두 소비자, `Keeper_workspace_memory_selection`·`_io`, 스위치, 도구 선언을 지운다.
- **B. 켜서 잰다.** 몇 Keeper 에만 켠다. 고르기는 턴마다 후보 전체를 요약 한 묶음, 근거 한 묶음으로 모델에 보인다(`lib/keeper/keeper_workspace_memory_selection.mli:46`). 그래서 입력 토큰이 「후보 수 × 턴 수」로 는다.

**결정(2026-12-07): A.**
지금 두 소비자는 켜진 적이 없다. 꺼진 채로 두면 읽는 사람이 World 사실이 턴마다 골라진다고 잘못 안다.
상황에 맞는 기억을 떠올리게 하는 길이 필요하면, 정답 세트(§6)를 먼저 만든 뒤 새로 설계한다.

### 5.2 턴마다 붙는 digest 목록

이 RFC 를 쓸 때 digest 는 8 KiB 안에 파생 기억 → 범주 → `memory_id` 순서로 기억을 채웠다.
관련성은 보지 않았다.
큰 Keeper 는 500개 넘는 기억 중 9~14개가 들어갔다.
쓸모는 아직 재지 못했다.

- **A. 그대로 둔다.**
- **B. 개수와 검색 안내 줄만 남긴다.** 턴마다 약 8 KiB 를 덜 싣는다.

**결정(2026-12-07): A.** 정답 세트(§6)로 쓸모를 잴 수 있을 때까지 바꾸지 않는다.

**2026-12-23 결정으로 32 KiB를 채택했다.** 당시 재생 실험이 잰 값은
검색 답 후보가 요약에 포함되는 건수다. 실제 검색 감소, 과금 토큰 절약,
후속 선택과 작업 승인에 미친 영향은 이 수치로 알 수 없다.

12-14 부터 12-22 까지 네 Keeper 가 스스로 기억을 찾은 것 가운데, 답이 저장소에 있던 110건이다.
찾기 직전에 이 크기의 digest 가 있었다면 답이 이미 들어 있었을 수를 셌다. 가장 최근에 본 사실부터 채운다.

| digest 크기 | 답이 들어 있던 수 |
|---|---|
| 8 KiB | 17 |
| 16 KiB | 26 |
| 24 KiB | 34 |
| 32 KiB | 44 |
| 48 KiB | 54 |
| 64 KiB | 68 |
| 128 KiB | 89 |

- 줄마다 붙는 범주와 id 까지 센 크기다. 찾을 때는 있었고 그 뒤에 지워진 사실도 자리를 차지한 것으로 셌다.
- digest 에 없어서 찾은 것이라 8 KiB 의 수는 낮게 나온다. 크기끼리 견주는 데만 쓴다.
- 답이 어느 사실인지는 모델이 골랐고 사람이 확인하지 않았다. 110건 가운데 53건이 한 Keeper 의 것이다.
- 이어 쓰는 세션은 바뀐 줄만 받으므로(RFC a-request-part-sits-where-its-change-rate-fits §3.6), 턴마다 싣는 기억은 8 KiB 에서 약 4.1k token, 32 KiB 에서 13.0k, 64 KiB 에서 22.9k 다. 12-23 의 턴 2,125개를 되감아 2.8 바이트를 1 token 으로 셌다. 요청 하나의 중앙값은 약 179k token 이다.
- 8 KiB 에서 32 KiB 로 가면 27건을 8.9k token 에 더 담고, 거기서 64 KiB 로 가면 24건을 9.9k 에 더 담는다. 뚜렷하게 꺾이는 자리는 없다. 요청이 길어지는 것이 답에 해로운지 재지 않았으므로 먼저 32 KiB 로 키운다.
- 크기는 `[memory_os] digest_max_bytes` 다. 순서는 #61873 부터 최근에 본 것이 먼저다.
- Keeper 의 답이 나아졌는지는 재지 않았다.

## 6. 이 RFC 밖: 꺼내기 품질

검색 질의 24개를 무작위로 골라 상위 3개를 한 사람이 판정했다.
맞음 11번, 일부만 맞음 7번, 엉뚱함 6번이었다.
검색은 질의의 단어 하나만 맞아도 결과를 낸다(`lib/keeper/keeper_memory_search_match.mli`).
그래서 「그런 기억이 없다」가 결과 몇 개처럼 보인다.
이것을 고치려면 「이 턴에는 이 기억이 떠올랐어야 했다」로 정답을 붙인 고정 세트가 먼저 있어야 한다.
그 세트는 따로 만든다.

## 7. 구현 순서

main 에서 native stack 으로 올린다.

1. L1: §4.1 생명주기 type 을 지운다.
2. L2: §4.2 읽기 질문의 molt 허용을 지운다. §1 의 상태도와 표를 `docs/spec/12-memory-systems.md` 「Librarian disposition」에 옮긴다.
3. L3: §5.1 에 따라 모델 고르기 길을 지운다. #57662 가 이 스위치의 값을 `config/runtime.toml` 로 옮기므로, L3 는 그 PR 뒤에 올리고 그 줄도 지운다.

세 층 모두 hard cut 이다(2026-12-07 운영자 결정).
옛 데이터와 옛 설정을 읽는 호환 코드를 두지 않는다.
L1·L2 는 저장된 데이터를 바꾸지 않는다.
L3 뒤에는 `[system_one]` 에 `workspace_memory_selection_enabled` 가 남은 `runtime.toml` 을 거절한다. `[system_one]` 는 모르는 키를 거부하기 때문이다.
그래서 L3 의 changelog 에 설치 전에 그 줄을 지우라고 적는다.

PR 이 아닌 운영 정리도 있다.
운영 작업공간의 `memory-recall-evaluations.jsonl*` 와 `memory-selection-evaluations.jsonl*` 를 지운다.
두 파일의 기록은 모두 지금은 없는 recall 길이 남긴 것이고, 마지막 기록은 11-22 이다.
2026-12-07 에 28개, 158 MB 를 지웠다.

## 8. 확인

- L1: `rg` 로 지운 이름이 0건인지 본다. type-check 가 지나가야 한다.
- L2: 읽기 질문의 molt 답이 left out 으로 남는지 plan 시험으로 본다. 배포 뒤 보관소의 읽기 커밋은 여전히 molt 0 이어야 하고, 정리 라운드의 molt 수는 이전 7일과 견준다.
- L3: Keeper 도구 목록에 `keeper_memory_select` 가 없어야 한다. 운영 설정에 지운 키가 없는지 배포 전에 `validate-runtime-config` 로 본다.

## 9. 하지 않는 것

- 나이나 사용 횟수로 기억을 빼는 규칙
- 검색 방식 변경
- 여러 모듈에 붙은 `recall` 이름 정리. 이름이 같은 다른 것 여섯이 있지만, 범위가 커서 따로 다룬다.
