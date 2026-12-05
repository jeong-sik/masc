---
rfc: "curator-ranks-each-short-term-once"
title: "The Curator Scans Each Short Term Once per Index"
status: Draft
created: 2026-12-05
updated: 2026-12-06
author: vincent
related: ["curator-narrows-a-refused-batch-and-sets-a-refused-fact-aside", "#57294", "#57196"]
---

# RFC curator-ranks-each-short-term-once: 큐레이터는 짧은 낱말마다 기억을 한 번만 훑는다

## 0. 요약

밀린 기억이 수천 개인 설치에서 큐레이터는 모델을 한 번도 부르지 못한다(#57294).
첫 묶음을 만들려고 밀린 기억마다 이웃 순위를 매기는데, 질의 하나가 사실상 기억 전체를 훑는다.

질의 비용 대부분은 3글자 미만 낱말(「PR」, 「CI」, 숫자, 한 글자 낱말)이다.
같은 짧은 낱말이 수천 개 질의에 되풀이되는데, 지금은 질의마다 그 낱말로 기억 전체를 다시 비교한다.

이 RFC 는 색인 하나가 사는 동안 짧은 낱말마다 「그 낱말에 걸리는 기억」을 한 번만 구해 두고, 질의는 그것을 읽게 하자고 한다.
순위 결과는 바뀌지 않는다. 바뀌는 것은 비교 횟수다. 한 통과에 약 21억 번이던 비교가 약 6,600만 번으로 준다(§2).

## 1. 지금 동작

코드는 origin/main `5b5861813f1` 에서 읽었다.

1. 큐레이터는 첫 묶음을 `Request.prepare ~frame:max_int` 로 만든다(`lib/server/server_workspace_memory_curator.ml:576`).
2. `Fill_frame` 은 묶음이 frame 에 들어가는 동안 두 배씩 늘린다(`lib/workspace_memory/workspace_memory_request.ml:326-332`). frame 이 끝이 없어서 밀린 기억 전부가 들어간다. 이것은 RFC `curator-narrows-a-refused-batch-and-sets-a-refused-fact-aside` §1.2 의 전제이고, 이 RFC 는 바꾸지 않는다.
3. 그래서 모델을 부르기 전에 밀린 기억마다 질의 하나를 돌린다. 질의는 그 기억의 글 전체이고, 다른 Keeper 의 기억에서 이웃을 찾는다(`Index.with_excluding_owners`, `lib/keeper/keeper_memory_search_index.ml:432`).
4. `compile_query` 는 낱말을 둘로 나눈다(`:88-89`). 3글자 이상은 FTS5 trigram `MATCH` 로, 3글자 미만은 `claim LIKE '%x%'` 를 OR 로 이어 후보를 넓힌다.
5. 돌아온 행마다 OCaml 이 짧은 낱말 수만큼 `String_util.contains_query_term_ci` 를 부른다(`count_short_term_hits`, `:143`, `:300-322`). 짧은 ASCII 낱말은 단어 경계를 보고(「RC」는 「SRC」에 안 걸린다), 부를 때마다 행의 글을 소문자로 새로 만든다.
6. 짧은 낱말이 있는 질의에서 `Excluding` 의 `limit` 은 OCaml 이 돌아온 행을 모두 정렬한 뒤에 걸린다. trigram 낱말만 있는 질의는 SQL `LIMIT` 이 건다.

## 2. 실측

2026-12-05 에 운영 설치 하나를 읽기만 해서 쟀다. 현재 기억 9,204개, Keeper 32명, 장부에 없는 기억 약 8,200개다.
스크립트와 출력은 PR 본문에 둔다. 비교 횟수는 언어와 상관없는 값이고, 시간은 Python 대리 값이다.

| 값 | 측정 |
|---|---:|
| 질의 하나의 짧은 낱말 수(중간값) | 21 |
| 짧은 낱말 LIKE 에 걸리는 다른 Keeper 기억(중간값) | 8,205 / 9,203 (89%) |
| 모든 기억을 질의로 쓴 한 통과의 부분 문자열 비교, 지금 | 약 2.1e9 |
| 같은 통과, 짧은 낱말마다 한 번(서로 다른 짧은 낱말 7,165개 × 기억 9,204개) | 약 6.6e7 (32배 적음) |
| trigram `MATCH` 한 번(중간값) | 28 ms, 5,172행 |
| trigram `MATCH` 를 모든 기억에 한 번씩 | 약 4분 |
| Python 대리, 지금 경로 질의 하나 | 8.05초 |

운영 서버는 0.83.36 으로 다시 띄운 뒤 4시간 20분 동안 큐레이터 모델 호출이 0건이었다.
그동안 스택 표본의 가장 바쁜 스레드는 `count_short_term_hits` 안의 부분 문자열 비교였다(#57294).

## 3. 제안

### 3.1 짧은 낱말마다 한 번

`with_excluding_owners` 가 여는 색인은 한 `prepare` 동안 산다. 그 색인과 같은 수명의 표를 하나 둔다.

- 열쇠는 짧은 낱말 글자 그대로다. 값은 그 낱말이 `contains_query_term_ci` 로 걸리는 행 번호의 정렬된 배열이다.
- 질의가 처음 보는 짧은 낱말이면 기억 전체를 한 번 훑어 표에 넣는다. 같은 낱말은 다시 훑지 않는다.
- 판정은 지금과 같은 `String_util.contains_query_term_ci` 다. 비교 한 번의 비용은 그대로이고 횟수만 준다.

### 3.2 질의 하나

- 짧은 낱말이 있는 질의는 SQL 에서 `LIKE` 를 뺀다. trigram 낱말이 있으면 `MATCH` 로 `(행, bm25)` 만 받는다.
- 행마다 짧은 낱말 적중 수는 표의 배열에서 센다. 같은 낱말이 질의에 두 번 있으면 지금처럼 두 번 센다.
- 후보는 「`MATCH` 에 걸린 행」과 「적중 수가 1 이상인 행」의 합이다. 점수는 지금과 같다: `bm25 (없으면 0) − 적중 수`. 정렬과 `Excluding` 의 owner 빼기·`limit` 도 지금과 같다.
- 짧은 낱말만 있는 질의는 SQL 을 부르지 않는다.

### 3.3 결과가 같은 이유

- 지금 `LIKE` 는 거르는 데만 쓰인다. 행을 남길지는 OCaml 의 `count_short_term_hits > 0` 이 정한다.
- 두 비교는 같은 범위를 본다. SQLite `LIKE` 와 `contains_substring_ci` 는 둘 다 ASCII 만 대소문자를 무시한다. 단어 경계는 `LIKE` 가 보지 않고 OCaml 만 본다. 그래서 `LIKE` 에 걸린 행은 OCaml 판정의 상위 집합이다.
- 표는 같은 `contains_query_term_ci` 로 같은 판정을 미리 해 둔 것이다. 그래서 남는 행과 점수가 같다.
- Python 대리에서 무작위 질의 8개의 상위 31개가 모두 같았다. 독립 리뷰가 옛 OCaml 경로와 새 경로를 실제 sqlite3 로 나란히 돌린 무작위 질의 33,600개에서도 행·점수·순서의 차이가 0건이었다.
- 옛 경로와 같다는 말은 claim 이 유효한 UTF-8 이고 NUL 이 없을 때다. SQLite `LIKE` 는 NUL 에서 글을 끊고 code point 로 비교한다. `contains_query_term_ci` 는 바이트로 비교한다. 그래서 NUL 이나 깨진 UTF-8 이 든 claim 은 옛 경로에서 걸러지고 새 경로에서 남을 수 있다. 측정한 설치의 claim 9,205개에는 둘 다 없었다.
- 짧은 낱말이 약 1,000개를 넘는 질의는 옛 경로에서 SQLite 식 깊이 한도로 실패했다. 새 경로는 `LIKE` 를 쓰지 않아 답한다.

### 3.4 고른 이유와 다른 길

| 길 | 장점 | 단점 |
|---|---|---|
| **짧은 낱말마다 한 번(이 RFC)** | 결과가 같다. 비교가 32배 준다. `LIKE` 스캔도 사라진다 | 색인 수명 동안 표를 메모리에 둔다(낱말 7,165개, 행 번호 배열) |
| 행 소문자만 미리 만들기 | 가장 작은 변경 | 비교 횟수 2.1e9 는 그대로다. 비교 한 번의 비용만 준다 |
| trigram 낱말이 있으면 짧은 낱말을 버리기 | `LIKE` 와 비교가 모두 사라진다 | 이웃 순위가 바뀐다. 짧은 낱말만 겹치는 이웃이 빠지고 점수 순서도 바뀐다. 품질 판단이 따로 필요하다 |
| 첫 묶음에서 전부를 순위 매기지 않기 | 첫 호출이 빨라진다 | `frame:max_int` 전제(큐레이터 RFC §1.2)를 바꾼다. 묶음 크기를 정할 숫자가 필요해진다 |

### 3.5 영구 색인도 같은 판정으로

Keeper 검색의 영구 색인(`search_persistent`, `rank_persistent_for_facts`)도 짧은 낱말을 `LIKE` 로 거르지 않는다.
그 Keeper 의 행을 읽어 같은 `contains_query_term_ci` 로 판정한다. 표는 두지 않는다. 질의가 하나라 낱말마다 한 번 훑는 것과 같다.

- 두 색인이 어떤 claim 바이트에서도 같은 답을 낸다. 메모리 안 색인만 바꾸면 NUL·깨진 UTF-8 claim 에서 둘이 갈린다. `rank_persistent_for_facts` 는 영구 색인이 답하지 못하면 메모리 안 색인으로 넘어가므로, 갈리면 같은 사실에 다른 답이 나온다.
- 짧은 낱말이 약 1,000개를 넘는 질의도 영구 색인에서 답한다.
- 한 Keeper 의 행(수백 개)을 질의마다 읽는다. `LIKE` 도 같은 행을 훑었다.

### 3.6 바꾸지 않는 것

- 큐레이터의 묶음 크기, 좁히기, 거절 처리.
- `compile_query` 의 3글자 경계와 `contains_query_term_ci` 의 규칙.
- 메모리 안 색인의 `rank`·`rank_by`·`rank_many` 는 같은 `search` 를 지나며 부를 때마다 표를 새로 만든다. 질의가 하나면 표를 만들며 훑는 양이 `LIKE` 가 훑던 양과 같아서 얻는 것도 잃는 것도 거의 없다.

### 3.7 첫 묶음은 레인이 선언한 창 안에서 (2026-12-06 추가)

짧은 낱말 비용을 줄인 뒤에도, 운영(밀린 기억 8,231개)에서 큐레이터는 32분 넘게 첫 요청을 보내지 못했다. 원인은 §3.4 표의 넷째 길이 말한 전제다. 첫 묶음이 `frame:max_int` 라서 밀린 기억 전부의 순위를 매긴 뒤에야 모델을 부른다.

- 요청의 frame 은 레인 slot 들이 선언한 입력 창 가운데 가장 큰 값이다. HTTP slot 은 레지스트리가 얼린 `window`, CLI slot 은 런타임의 `max-context` 다.
- frame 은 렌더한 프롬프트의 바이트로 잰다. 토큰 하나는 1바이트 이상이라, 바이트로 창 안이면 토큰으로도 창 안이다.
- 준비는 묶음이 frame 을 채울 때까지만 순위를 매긴다. 새 숫자는 없다. 묶음 크기는 선언된 창에서 나온다.
- 창이 더 작은 slot 은 크기로 거절하고, 좁히기가 묶음을 반으로 줄인다. 다른 크기 거절과 같다.
- 창을 선언한 slot 이 없는 레인은 지금처럼 한도가 없다.

## 4. 확인 방법

- 시험. 짧은 낱말과 trigram 낱말이 섞인 질의, 짧은 낱말만 있는 질의, 같은 낱말이 두 번 든 질의, 「RC」·「SRC」 같은 경계 낱말을 fixture 로 둔다.
  - 영구 색인과 메모리 안 색인이 같은 facts 에 같은 claim·점수·순서를 내는지 본다. 짧은 낱말 1,001개 질의도 둘 다 답하는지 본다.
  - 한 `with_excluding_owners` 안에서 여러 질의가 표를 나눠 써도 각 질의가 혼자 돌 때와 같은 답을 내는지 본다.
- 운영. 배포 뒤 다시 띄우고, 큐레이터 레인의 첫 모델 호출이 exact lane 기록에 남는지 본다. #57294 의 닫는 조건이다.

## 5. 이 RFC 밖

- 좁히기 뒤 `prepare` 가 다시 열리면 색인과 표를 다시 만든다. 한 통과 안에서 순위를 이어 쓰는 일은 측정 뒤에 본다.
- 표를 채우는 비용. `contains_query_term_ci` 는 부를 때마다 낱말을 다시 자르고, 짧은 ASCII 낱말이면 claim 을 소문자로 복사한다. 리뷰의 합성 벤치에서 표 채우기가 가장 컸고, 표를 나눠 쓴 뒤 질의 비용의 약 74%는 trigram `MATCH` 와 bm25 였다. 다음 병목은 `MATCH` 다.
- 표는 색인의 job 들이 겹치지 않는다는 약속에 기댄다. 같은 `Sqlite3.db` 도 이 약속에 기대 왔다. 지금 운영 호출처는 job 안에서 `rank` 를 차례로 부른다.
- `rank_many` 와 `rank_many_excluding_owners` 는 시험만 부른다. 운영 경로는 `with_excluding_owners` 하나다. 지우는 일은 따로 한다.
