---
rfc: "world-promotion-joins-the-ledger-claim"
title: "A World Promotion Joins the Ledger Claim of Its Source"
status: Draft
created: 2026-12-06
updated: 2026-12-06
author: vincent
related: ["shared-ledger-keeps-support-through-molt-and-revise", "curator-narrows-a-refused-batch-and-sets-a-refused-fact-aside", "#57371"]
---

# RFC world-promotion-joins-the-ledger-claim: World 승격은 원본 기억의 장부 claim 으로 같은 지식을 묶는다

## 0. 요약

Librarian 이 기억을 World Memory 로 승격하면, World 는 그 글이 기존 사실의 글과 **똑같을 때만** 같은 사실로 본다.
Keeper 마다 표현이 달라서 같은 지식이 따로 쌓인다.
canonical 은 서로 다른 Keeper 둘이 같은 글을 승격해야 되므로 한 번도 생기지 않았다.
Librarian 프롬프트에는 canonical 만 들어가니, 지금 Librarian 은 World 사실을 하나도 받지 못한다.

같은 지식인지는 이미 공유 장부가 판정한다. 큐레이터가 Keeper 기억마다 「어느 claim 에 속하는가」를 모델로 정한다.
이 RFC 는 World 사실의 정체성을 글 해시 대신 원본 기억이 속한 **장부 claim** 으로 바꾸자고 한다.
같은 claim 을 가리키는 승격은 한 World 사실에 모이고, 서로 다른 Keeper 가 모이면 canonical 이 된다.
facet 태그로 글을 이어 붙이던 「합성」은 지운다.

같은지 판정은 큐레이터 하나가 한다. World 는 글을 비교하지 않는다. 숫자가 다른 글을 같은 사실로 묶지 않는 규칙은 아래층 RFC `shared-ledger-keeps-support-through-molt-and-revise` §3.2 를 따른다.

## 1. 지금 동작

코드는 origin/main `b2a958d76ef` 에서 읽었다. 파일은 `lib/world_memory/world_memory_store.ml` 이다.

- **정체성.** `fact_id` 는 (scope, claim 글)의 해시다(`lib/world_memory/world_memory_types.ml:293`). 승격은 그 id 로 기존 사실을 찾는다(`:2020`). 글이 한 글자라도 다르면 새 사실이다.
- **canonical.** 기존 사실에 다른 Keeper 의 승격이 합쳐져 서로 다른 Keeper 가 2명 이상이면 canonical 이 된다(`:2101`, `:2103`). 합쳐지는 것은 글이 같을 때뿐이다.
- **합성.** 같은 (scope, facet 태그)를 단 사실을 낸 Keeper 가 2명 이상이면, fact_id 순서로 앞선 4개의 글을 각각 300바이트에서 `...` 로 잘라 ` ; ` 로 이어 붙인 사실을 만든다(`:2143-2215`, `:2182`, `:2191`). 모델이 쓴 요약이 아니다.
- **Librarian 주입.** canonical 사실만 Librarian 프롬프트에 들어간다(`:996`).
- **digest.** 활성 사실의 앞부분을 8 KB 안에 담는다. 순서는 #57371 이 해시에서 최근 갱신 순으로 고친다.

## 2. 실측

2026-12-06 00:4x KST 에 운영 설치 하나를 읽기만 해서 쟀다.

| 값 | 측정 |
|---|---:|
| World 사실 | 290 (consolidated 194, working 96) |
| canonical | 0. digest 판 119~182 내내 0 |
| 출처 Keeper 가 하나뿐인 사실 | 232 (80%) |
| 낱말 겹침 0.5 이상으로 묶이는 사실(읽기용 근사) | 69개, 24묶음, 가장 큰 묶음 6개 |
| 이어 붙인 합성 사실 | 58, 모두 working |
| 합성 안에서 `...` 로 잘린 조각 | 150. 그중 7개는 숫자·버전 글자 바로 뒤에서 잘림 |
| Librarian 프롬프트에 들어가는 World 사실 | 0 |

중복의 예: 「리뷰 본문은 `gh api -F body=@file` 로 보낸다」가 서로 다른 사실 3개로 있다.

## 3. 제안

### 3.1 정체성은 원본 기억의 장부 claim

- 승격은 원본 Keeper 기억 id(`source_fact_ids`, `sha256:` + 글의 해시)를 싣는다(`lib/librarian/librarian_lifecycle.mli:51-54`). 장부의 지지 기록은 같은 해시(`claim_sha256`)로 기억을 가리킨다. 측정한 설치에서 장부 지지 970개 중 967개가 현재 기억과 맞았다.
- World 사실의 정체성은 (scope, 장부 `claim_id`) 다. 같은 claim 을 가리키는 승격은 provenance 를 합친다. 글은 가장 최근 승격의 글을 보이고, 앞선 글들은 provenance 에 남긴다.
- 원본 기억이 아직 분류되지 않았으면, 승격은 지금처럼 그 글로 working 사실을 만든다. 큐레이터가 그 기억을 claim 으로 분류하면 같은 claim 의 사실과 합친다. 장부가 그 기억을 `Excluded` 로 판정하면 working 사실을 그대로 둔다.
- 원본 기억이 장부의 충돌(conflict)에 속하면 합치지 않는다. 충돌의 두 쪽을 같은 사실로 만들지 않는다.

### 3.2 canonical 은 지금 규칙 그대로

- 합쳐진 provenance 에서 서로 다른 Keeper 가 2명 이상이면 canonical 이다. 표현이 달라도 같은 claim 이면 이제 닿는다.
- 한계: 같은 출처를 읽은 Keeper 둘은 독립된 증거가 아니다. 이 RFC 는 Keeper 수만 본다. 출처가 독립인지는 §6 의 질문으로 남긴다.

### 3.3 이어 붙이는 합성을 지운다

- facet 태그가 같다는 이유로 글을 이어 붙이지 않는다. 같은 지식을 묶는 일은 §3.1 이 맡는다.
- 이미 있는 합성 사실 58개는 Molted 로 바꾼다. 운영 명령 한 번으로 하고, 옛 합성 경로를 위한 코드는 남기지 않는다.

### 3.4 바꾸지 않는 것

- Librarian 주입은 canonical 만이다. canonical 에 닿을 수 있게 되면 이 문이 처음으로 열린다.
- private scope 사실은 지금처럼 합치지도 보이지도 않는다.

### 3.5 다른 길

| 길 | 장점 | 단점 |
|---|---|---|
| 지금처럼 글 해시 | 모델이 필요 없다 | 표현이 다르면 따로 쌓인다. canonical 0, Librarian 에게 가는 사실 0 |
| 글 정규화·유사도 문턱 | 모델이 필요 없다 | 숫자만 다른 사실을 합친다. 문턱 숫자가 필요하다(constitution `magic_number`) |
| World 가 승격마다 따로 모델에 묻기 | 장부가 멈춰도 돈다 | 같은지 판정이 둘이 되어 장부와 어긋날 수 있다 |
| **장부 claim 을 정체성으로(이 RFC)** | 판정이 하나다. 숫자 규칙이 한 곳에 있다 | 장부 분류가 멈추면 합치기도 멈춘다. 그동안 승격은 working 으로 쌓인다 |

## 4. 확인 방법

- 시험(`test/test_stack_c_living_memory_circulation.ml`).
  - 표현이 다른 두 Keeper 기억이 장부에서 같은 claim 이면, 두 승격이 한 World 사실이 되고 canonical 이 된다.
  - 숫자만 다른 두 기억이 장부에서 다른 claim 이면, World 사실 둘로 남는다.
  - 분류 전 승격은 working 으로 남고, 분류 뒤 같은 claim 의 사실과 합쳐진다.
  - 충돌에 속한 기억의 승격은 합쳐지지 않는다.
  - 합성 사실을 만들지 않는다.
- 운영. 낱말 겹침 묶음 수, canonical 수, Librarian 에게 가는 World 사실 수를 다시 잰다.

## 5. 의존

- 아래층 RFC `shared-ledger-keeps-support-through-molt-and-revise`. 장부가 molt·Revise 로 줄지 않아야 claim 이 World 의 정체성이 될 수 있다.
- 장부 분류가 돌아야 한다(#57294).

## 6. 열린 질문

1. 출처가 독립인지 볼 것인가. 같은 프로젝트 Keeper 들(예: 같은 저장소를 읽는 둘)의 승격을 한 표로 볼지. 권장: 이 RFC 에서는 보지 않고, canonical 수가 생긴 뒤 그 분포를 보고 정한다.
2. 합쳐진 사실의 글을 무엇으로 보일까. 권장: 가장 최근 승격의 글. 모델이 다시 쓰게 하지 않는다.
