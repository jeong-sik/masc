---
rfc: "a-memory-found-after-it-left-is-recorded-as-found"
title: "A Memory Found After It Left Is Recorded as Found"
status: Draft
created: 2026-12-05
updated: 2026-12-05
author: vincent
related: ["0517", "one-memory-reads-as-one-timeline", "librarian-call-only-proposes-and-one-writer-per-keeper-commits-in-one-line", "amendment-librarian-multi-category-facets-and-temporal-scope", "#57009"]
---

# RFC a-memory-found-after-it-left-is-recorded-as-found: 떠난 기억을 찾은 검색도 사용으로 남긴다

## 0. 요약

Keeper 는 Memory 를 떠난 기억도 검색한다.
`keeper_memory_search` 의 `source=absorbed`·`dropped`·`all` 이 그 길이다.
그러나 떠난 기억이 결과로 전달돼도 사용 기록은 남지 않는다.
그래서 「내보낸 기억이 다시 필요했는가」를 잴 수 없다.

이 RFC 는 떠난 기억이 검색 결과로 전달되면 현재 기억과 같은 `Retrieved` 사건을 남기자고 한다.
바뀌는 곳은 사건 id 를 넘기는 두 자리다.
사건의 모양, 파일, 읽는 쪽은 그대로다.

이 RFC 는 Librarian 이 무엇을 내보내고 되들일지 고치기 전에 하는 측정이다.
되들이는 길은 이 기록을 모은 뒤 따로 연다(§6).

## 1. 지금 동작

코드는 origin/main `0f881ca0728` 에서 읽었다.

| 무엇이 Keeper 에게 갔나 | 남는 기록 | 위치 |
|---|---|---|
| 현재 기억이 검색·선택 결과로 | `Retrieved {query}` 한 줄 | `<keeper>.memory-events.jsonl`, `lib/keeper/keeper_tool_memory_runtime.ml:926-941` |
| 현재 기억이 매 턴 digest 본문으로 | `ordinary_memory_ids` | prompt capture, `lib/keeper/keeper_run_tools_hooks.ml:865` (#57009) |
| 떠난 기억이 `absorbed`·`dropped` 결과로 | 없음 | `left_answer` 가 `~matched_memory_ids:[]` 를 넘긴다(`:847`) |
| 떠난 기억이 `all` 결과로 | 없음 | `ordinary_memory_id_of_all_match` 가 `All_absorbed`·`All_dropped` 에 `None` 을 준다(`:517-522`) |

빠진 이유는 `:832-836` 주석에 있다.

> No Retrieved event: a fact that left is not a current memory, and the events sidecar is about current memories.

그러나 사건 파일의 계약은 이미 떠난 기억의 사건을 품는다(`lib/keeper/keeper_memory_os_events.mli`).

> Events outlive the fact they name; a dropped fact keeps its events and a reader attaches them only to facts that still exist.

떠나기 전에 찾힌 사건은 남고, 떠난 뒤에 찾힌 사건만 빠진다.

## 2. 실측

2026-12-05 에 운영 설치 하나의 `<base-path>/.masc` 를 읽기만 해서 쟀다.
읽기 스크립트와 출력은 PR 본문에 둔다.

- 현재 기억은 9,192개, 기억을 가진 Keeper 는 32명이다.
- 11-20 이후 molt 된 기억은 5,395개다.
  - 이 중 molt 전에 검색된 적이 있는 것은 651개(12%)다. 현재 기억에서는 30%다.
- `keeper_memory_search` 의 `source` 선택은 `current` 2,438번, `history` 296번, `all` 253번, `dropped` 6번, `absorbed` 4번이었다(decision 로그). 이름이 바뀌기 전의 `memory` 1,933번은 뺐다.
- 떠난 기억이 같은 글로 다시 현재 기억이 된 것은 0건이다.
  - 이 0 은 「다시 필요 없었다」는 뜻이 아니다. `all` 253번의 결과에 떠난 기억이 몇 번 나왔는지 기록이 없어 셀 수 없다.
- digest 기록은 이미 쌓인다. 12-04~05 prompt capture 4,066행 중 2,668행이 `ordinary_memory_ids` 를 가졌다(Keeper 18명). 1,398행에는 그 필드가 없다.

## 3. 제안

### 3.1 떠난 기억도 `Retrieved` 로 남긴다

- `source=absorbed`·`dropped`: 결과에 든 떠난 기억의 `Keeper_memory_os_types.memory_id left.fact` 를 `matched_memory_ids` 로 넘긴다.
- `source=all`: `All_absorbed`·`All_dropped` 도 id 를 돌려준다. 함수 이름은 `memory_id_of_all_match` 로 바꾼다.
- `All_history` 와 `File_source` 결과는 기억이 아니다. 지금처럼 `None` 이다.
- `Retrieved` 의 doc 을 「현재 기억이든 떠난 기억이든, 결과로 전달된 기억」으로 고친다. `:832-836` 주석은 지운다.

### 3.2 바꾸지 않는 것

- 사건 모양. 새 필드도 새 kind 도 없다. 디코더와 저장된 줄이 그대로라 hard cut 이 없다.
- 읽는 쪽. 사건은 읽는 쪽이 요청한 id 에만 붙는다(`Keeper_memory_os_events.summaries_for`, `read_event_heat_table ~wanted`). Keeper 기억 화면은 현재 기억만 요청해서, 떠난 기억의 사건은 붙지 않는다.
  - memory diff 는 바뀌기 전 기억(`before`)과 창 안에서 들어왔다 떠난 기억도 요청한다(`lib/server/server_dashboard_http_memory_v2.ml:759-767`). 이 행의 검색 횟수와 heat 에는 떠난 뒤의 검색도 더해진다. 옛 판이 바뀐 뒤에도 찾힌다는 것은 사실이라 그대로 둔다.
  - 같은 글이 다시 들어오면 id 가 같아 그 사건이 붙는다. 그 글이 찾혔다는 것은 사실이다.
  - memory diff 의 `retrieval_heat.total_events` 는 사건 파일의 모든 줄을 센다(`lib/server/server_dashboard_http_memory_v2.ml:630-645`). 이 수는 새 사건만큼 늘어난다. 뜻은 「사건 파일의 줄 수」 그대로다.
- Librarian 질문. 이 RFC 에서 바꾸지 않는다(§6 의 R1).

### 3.3 새 kind 를 만들지 않는 이유

`Retrieved_left {query; how}` 같은 kind 를 따로 둘 수도 있다.

- 장점: 읽는 쪽이 archive 를 읽지 않고도 「떠난 뒤 찾힘」을 안다.
- 단점: 같은 사실을 두 곳에 적는다. 떠난 시각은 이미 archive 의 `at` 에 있다. 새 kind 는 디코더와 읽는 쪽 넷(`mcp_server_eio_resource.ml`, `server_dashboard_http_keeper_memory_reads.ml`, `server_dashboard_http_memory_v2.ml`, `keeper_durable_store.ml`)을 같이 바꾼다.

떠난 뒤 찾혔는지는 사건 시각과 archive 의 `at` 을 견주면 나온다.
그 읽기가 필요한 곳은 R2 하나다. 그래서 파생으로 두고 저장하지 않는다.

## 4. 「쓰였다」의 정의

- Keeper 에게 전달된 것을 쓰였다고 센다. 검색·선택 결과(`Retrieved`)와 digest 본문(`ordinary_memory_ids`)이다.
- 답에 실제로 쓰였는지는 세지 않는다. 그 판단은 모델 판정이 필요해 하네스에서 따로 본다.
- 두 기록은 다른 파일에 있다. 둘을 합친 사용 이력은 읽을 때 만들고 저장하지 않는다.

## 5. 확인 방법

- 시험. `test/test_keeper_memory_write.ml` 의 `source=dropped`·`absorbed`·`all` 시나리오에 단언을 더한다.
  - 떠난 기억이 결과에 나오면 사건 파일에 그 id 의 `Retrieved` 가 한 줄 생긴다.
  - 결과가 없으면 사건도 없다.
  - 현재 기억 검색이 남기는 사건은 그대로다.
- 운영. 배포 뒤 사건 파일에서 archive 에 있는 id 의 `Retrieved` 를 센다.
  - 0 이 이어지면 Keeper 가 query 를 주고 떠난 기억을 결과로 받은 적이 없다는 뜻이다. 지금과 달리 이 0 은 측정값이다.
- 한계. query 없이 훑은 결과는 사건으로 남지 않는다. `Retrieved` 는 빈 query 를 받지 않고, 도구는 거절된 사건마다 경고를 남긴다. 현재 기억도 같다. decision 로그의 `matched_memory_ids` 에는 id 가 남는다.

## 6. 이 RFC 밖

- **R1** 사용 이력을 Librarian 질문에 사실로 싣는다. 마지막 검색 시각, 검색된 서로 다른 턴 수, digest 에 들어간 턴 수다. 점수와 문턱은 만들지 않는다(constitution `magic_number`, spec 12 의 "No priority score, recency rule, or silent eviction heuristic").
- **R2** 떠난 기억이 다시 찾히면 다음 Librarian 질문의 후보로 싣는다. 되들일지는 Librarian 이 정한다. 이 RFC 의 기록에 떠난 기억이 찾힌 사건이 생기면 연다.
- 교훈과 증거를 나눠 쓰는 일, 다시 읽을 수 있는 상태를 원래 시스템에서 읽는 일, World 승격 기준은 따로 다룬다.
