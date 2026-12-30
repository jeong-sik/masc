---
rfc: "amendment-librarian-multi-category-facets-and-temporal-scope"
title: "RFC #53148 개정 제안 — 교차 카테고리 Merge 의 다중 facets 와 wall-clock 만료 없는 인과적 temporal_scope"
status: Draft (Deferred atop L6)
created: 2026-11-19
updated: 2026-12-29
author: worker-d
supersedes: []
superseded_by: null
related: []
---

# RFC #53148 개정 제안 — 다중 카테고리 `facets` 와 인과적 `temporal_scope`

## 0. 현행 계약과 제안 범위

이 개정안은 [#53577](https://github.com/jeong-sik/masc/pull/53577)에서 제안한
일반 기억의 보조 카테고리와 시간 범위를 다룬다. 두 필드의 구현은 유보했다.
[일반 기억 타입](../../lib/keeper/keeper_memory_os_types.mli)의 `category`는 한 개다.

- [Librarian 응답](../../lib/librarian/librarian_answer.mli)은 질문 ID, 연산 목록과 작업 상태를 담는다. [계획 검사](../../lib/librarian/librarian_plan.ml)에서 읽기 방식에 따라 허용하는 연산과 참조를 제한한다. 일반 사실을 추가·수정하는 연산 외에 개인 관측, 합성, 탈피, World 승격이 있다.
- [#53538](https://github.com/jeong-sik/masc/pull/53538)의 병합·교정은 이른 `first_seen`을 이어받는다. [#53543](https://github.com/jeong-sik/masc/pull/53543)의 `seen`은 기존 사실과 관측 단위를 가리킨다. [기본 지시문](../../config/prompts/librarian.ask.md)은 자기 말의 반복을 재확인으로 쓰지 않도록 한다.
- **헌법 준수 (`docs/constitution.xml`)**:
  - `magic_number` / `budget_gate` 금지: 숫자·빈도·나이 임계값으로 승격하거나 삭제하지 않는다.
  - `no_wall_clock_death` 준수: 시간 경과(TTL)로 Memory fact 를 자동 삭제하지 않는다.
  - `closed_sum_over_string` / `strict_parse_no_default`: 닫힌 합타입으로 시간 범위를 표현하고, 모르는 토큰/필드는 기본값으로 누르지 않는다.
  - 단일 정본 원칙(`legacy_residue`): 기존 `Keeper_memory_os_types.fact` 를 직접 확장하며, 병렬 그림자 타입, 변환 어댑터, 단계 승격 임계값, 자동 만료 TTL 삭제를 두지 않는다.

---

## 1. 근거의 범위

### 1.1 예정된 기억을 남긴 실험

[2026년 11월 16일 원 보고서](https://github.com/jeong-sik/masc/blob/ed35550352e3e3d8373a50813bc30b9d3de6c772/docs/research/2026-11-16-librarian-dated-records-and-pass-time.md#L130-L204)는
E-synth 요청 90건에서 판정 시각만 더한 A와 시각·보존 규칙을 함께 넣은 F를
비교했다. 예정된 기억은 31개 묶음 중 9개에 속한 12개였다. 같은 기억을
요청마다 다시 세고 Inkling 기준선과 F를 두 번씩 실행해 각각 76번의 기회가 생겼다.

| 비교 | 예정된 기억을 남긴 횟수 | 묶음 단위로 다시 뽑은 보존율 차이의 구간 |
|---|---|---|
| F와 기존 기준선 | F 73/76, 기준선 52/76 | −0.022 ~ +0.484 |
| F와 시각만 넣은 A | F 73/76, A 23/38 | +0.204 ~ +0.449 |

[측정 기록](https://github.com/jeong-sik/masc/blob/ed35550352e3e3d8373a50813bc30b9d3de6c772/docs/evidence/research/2026-11-16-librarian-pass-time/README.md#L1-L8)은
실험용 하네스와 채택용 하네스를 구분한다. 각 기회를 독립으로 세면
첫 행의 차이는 `+4.5σ`지만, 묶음 단위 구간은
0을 포함한다. 남은 기억의 정확도는 양쪽 모두 226/250이었다.
[실험의 한계와 채택 기준](https://github.com/jeong-sik/masc/blob/ed35550352e3e3d8373a50813bc30b9d3de6c772/docs/research/2026-11-16-librarian-dated-records-and-pass-time.md#L268-L309)에서
같은 요청으로 문구를 고치고 평가했음을 밝힌다. 원 보고서는 사전에 정한
세 지표로 F를 채택할 근거가 부족하다고 결론 냈다.

A와 F는 별도의 ‘판정 시각’ 칸을 제공했다. 현행 질문은 단위의 `closed_at`을
싣고, 저장된 발화 시각이 있으면 항목의 `recorded_at`에 따로 표시한다.
[기록 시각과 단위 경계](../spec/12-memory-systems.md)를 구분한다. 별도 현재 시각은 보내지 않는다.
이 실험으로 지금의 지시문이나 이 RFC의 제안이 승인율을 높인다고 볼 수 없다.

또한 [L6g의 합성 사례 12개](https://github.com/jeong-sik/masc/blob/c9d039c70aa8e82a9838b2e666193856d2f1c040/test/test_librarian_l6g_scoring.ml#L511-L538)는
미리 작성한 답을 채점하고 호스트의 반영 결과를 검사했다. 모델이 그 답을
선택한 빈도는 재지 않았다. [#64081](https://github.com/jeong-sik/masc/pull/64081)에서
이 테스트를 걷어냈다. 현재 [질문 구성 테스트](../../test/test_librarian_l6g_question_corpus.ml)는
렌더링한 질문과 단위의 JSON 형식, 프롬프트 등록을 검사한다.

### 1.2 지금 타입이 담지 못하는 것

`Librarian_answer.new_fact`와 `Keeper_memory_os_types.fact`는 일반 기억을
한 카테고리에만 연결한다. 다른 범주의 내용은 문장으로 남을 수 있다.
상시 기억과 한시적 기억을 구분하는 구조도 없다. 아래 두 개정안은
이 구분을 각각 타입에 추가하자는 제안이다.

### 1.3 문헌에서 확인한 위험과 현재 적용 범위

`config/prompts/librarian.ask.md`는 모델에게 아래 기준으로 제안하도록 요청한다.
호스트가 참조와 구조를 검사해도, 발언이 독립된 증거인지 또는 시제가
보존됐는지까지 판정하지는 않는다. 이 RFC의 일반 기억 `facets`와
`temporal_scope`는 여전히 제안이다. World Memory의 색인용 `facets`와 구분한다.

| 출처 | 확인한 범위 | MASC에서 확인할 동작 |
|---|---|---|
| [Mem0 #4573](https://github.com/mem0ai/mem0/issues/4573) | 한 운영자가 10,134건 중 97.8%를 쓸모없다고 분류했다. [Claude Code #70525](https://github.com/anthropics/claude-code/issues/70525)는 도구 출력에 대한 해석이 자동 기억으로 강화됐다는 별개 사례다. | Keeper가 자기 기억을 인용한 것만으로 `add`나 `seen`을 제안하지 않도록 한다. 외부 근거를 확인한다. |
| [당시의 MASC 관측](https://github.com/jeong-sik/masc/pull/53543) | [예전 검사기가 찾지 못한 참조 27개](https://github.com/jeong-sik/masc/blob/ed35550352e3e3d8373a50813bc30b9d3de6c772/docs/research/2026-11-16-librarian-dated-records-and-pass-time.md#L260-L265) 중 18개는 남긴 입력 기억과 1~19자 달랐다. 별도 운영 관측의 3,584건 모두 `last_seen == first_seen`이었다는 당시 기록은 원자료로 재검증하지 않았다. | 같은 관측은 `seen`으로 기존 참조를 가리킨다. 글자 수로 동일성을 결정하지 않는다. |
| [Memory Consolidation Flattens the Temporal Shape of User Facts](https://arxiv.org/abs/2609.36457) | 원문의 대조 381쌍 중 210쌍에서 진행형만 일반 현재로 바뀌었고 역방향은 0쌍이었다. 읽는 모델에 따라 후속 해석은 달랐다. | `merge`할 때 진행 중인 상태와 지속적인 선호를 구분한다. |
| [The Sleeping Agent](https://arxiv.org/abs/2608.11775) | LoCoMo의 해당 요약 실험에서 시간 표현 보존율은 3.05%였고 지시문을 바꾸자 62.39%가 됐다. | 단위의 닫힌 시각을 기준으로 상대 날짜를 풀고, 서로 다른 날짜와 한정어를 유지한다. MASC에서도 같은 효과가 나는지는 따로 재야 한다. |
| [Graphiti #1728](https://github.com/getzep/graphiti/issues/1728) | 한 그래프의 약 3,950건 중 1,616건에 `invalid_at`이 있었다. 수동으로 살핀 4건 중 3건은 관련 없는 변경이었다. 전체 오판율은 알 수 없다. | 같은 대상에 직접 상충하는 주장을 `revise`한다. 기한이 지났다는 이유만으로 지우지 않는다. |
| [The Compaction Cliff](https://arxiv.org/abs/2608.22752) | Claude Code의 `/compact` 지시문과 Sonnet 4.6을 사용한 조건에서 안전 규칙 보존율은 압축 1회에 53%, 5회에 10%였다. | `working_state`와 현재 제약을 보존할 때의 근거다. 두 곳에 기록했을 때의 MASC 판단 개선량은 측정하지 않았다. |

[과거 문서](https://github.com/jeong-sik/masc/blob/c9d039c70aa8e82a9838b2e666193856d2f1c040/docs/rfc/RFC-amendment-librarian-multi-category-facets-and-temporal-scope.md#L84)에 적힌 두 Keeper의 검색 0/925턴과 0/551턴은 당시 관찰이다.
현재 일반 기억은 검색을 호출하지 않은 턴에도 들어갈 수 있다.
[회상 경로와 전달 증거](../spec/12-memory-systems.md#recall-contract)를 따른다.

---

## 2. 개정안 1 — `Merge` 및 `Synthesize` 의 다중 카테고리 `facets`

### 2.1 문제

일반 기억 한 건에 강제 규칙과 개인 선호를 함께 적으면 한쪽만
대표 `category`로 남는다. 검색으로 본문을 다시 읽을 수 있어도 두 항목의
규범적 강도를 자동으로 구분할 수 없다. 적용 범위나 강도가 다르면
별도 사실로 유지할 수 있다.

### 2.2 제안 타입 확장 (`Keeper_memory_os_types` 및 `Librarian_answer` 위 적층)

기존 `Keeper_memory_os_types.category` 를 깨뜨리지 않고(`category` 필드 유지), 보조 범주 목록 `facets : category list`를 덧붙인다. 보조 범주가 없으면 빈 목록이다.

```ocaml
(* Keeper_memory_os_types 확장안 — 기존 category 유지 *)
type fact =
  { claim : string
  ; category : category                  (* 기존 대표 카테고리 — 하위 소비자 호환 *)
  ; facets : category list               (* 선택적 보조/교차 카테고리 스펙트럼, 기본 [] *)
  ; first_seen : float
  ; last_seen : float
  ; origin : origin
  ; basis : basis
  }

(* Librarian_answer 확장안 (RFC #53148 §6.2 Merge.into / Add / Revise) *)
type new_fact =
  { claim : string
  ; category : category
  ; facets : category list               (* 새 응답 형식은 빈 목록도 명시 *)
  ; basis : basis
  ; from_units : string list
  }
```

### 2.3 불변식 및 정산 규칙

1. **정규화 및 중복 제거**: `facets` 는 `category_to_string` 기준 중복 없이 정렬된 리스트이며, 대표 `category` 자체는 `facets`에서 제외한다. 예약어 `"all"`, `"source"`, `"dropped"` 는 기존 `category_of_string` 과 동일하게 거부한다(`strict_parse_no_default`).
2. **원본 스펙트럼 상속 (`Librarian_plan`)**:
   - `Merge` 가 `refs` 를 합칠 때, 모델이 명시한 `into.facets` 에 더해(또는 검증 시) 대체된 원본들의 `(fact.category :: fact.facets)` 중 대표 `into.category` 와 다른 항목을 합집합으로 보존할 수 있다.
   - `Add` 와 `Revise` 는 단일 카테고리면 `facets = []` 를, 여러 측면을 종합(Synthesize)한 경우 해당 보조 `category list` 를 싣는다.
3. **`Keeper_memory_os_types.category` 무파괴**:
   - `category` 필드의 타입과 의미(`Code_change | Fact | Preference | Blocker | Goal | Constraint | Validated_approach | Lesson | Custom of category_name`)는 전혀 변경하지 않는다.
   - `facets` 만 보고 읽는 새 검색/선택 소비자는 `(fact.category :: fact.facets)` 전체를 대상으로 매칭하고, 기존 소비자는 `fact.category` 를 그대로 읽는다.
4. **와이어 엄격성 (`strict_parse_no_default`)**:
   - 현행 [응답 디코더](../../lib/librarian/librarian_answer.ml)는 `exact_field_names_result`로 필드 집합을 검사한다. 일반 기억에 임의로 `facets`를 넣은 답은 지금도 거부된다. 도입 시 응답·저장 형식, 디코더 및 예시를 함께 바꾸고 각 원소를 `category_of_string`으로 확인한다. 예약어나 잘못된 범주 이름은 거부하고 유효한 사용자 정의 범주는 유지한다.

---

## 3. 개정안 2 — `no_wall_clock_death` 를 지키는 명시적 `temporal_scope`

### 3.1 문제

예정된 일을 한 시점의 관측으로 분류하면 쓰기 전에 지울 수 있다.
반대로 기한이 지났다는 사실만으로는 그 일이 끝났는지 알 수 없다.
완료·취소·대체 근거를 확인하고, 단순 시간 경과에 따른 삭제는
`docs/constitution.xml`의 `no_wall_clock_death` 규칙에 따라 배제한다.

### 3.2 제안 타입 (`closed_sum_over_string`)

임의의 만료 시각 숫자나 자동 삭제 타이머 대신, fact 의 **구조적 시간 성격**을 닫힌 합타입으로 표현한다:

```ocaml
type temporal_scope =
  | Standing
      (** 정체성 결정, 아키텍처 불변식, 운영자 제약, 재사용 교훈.
          시간 경과로 절대 삭제되지 않으며, 명시적 대체/철회 증거로만 바뀐다. *)
  | Point_in_time
      (** 특정 순간의 일시적 상태/스냅샷(예: 큐 깊이, 대기 체크포인트).
          장기 기억으로 보존하지 않으며, 남길 교훈·제약 추출 후 인과적으로 정리한다. *)
  | Bounded of { valid_until_label : string }
      (** 특정 일정·마감·배포 창·목표 이벤트를 위해 유효한 기록(예: "2026-11-23").
          자동 TTL 삭제 대상이 아니다. *)
```

### 3.3 평가 규칙 (인과적 단위 시각 비교 — TTL 자동 삭제 절대 금지)

1. **자동 삭제 경로 없음 (`no_wall_clock_death`)**:
   - `Librarian_writer`, 스냅샷 로더, sweep 의 어느 코드도 `Unix.gettimeofday () > valid_until` 같은 벽시계 비교로 fact 를 자동 삭제하지 않는다.
   - 자동 만료 사유 생성자나 백그라운드 TTL sweeper 를 추가하지 않는다.
2. **평가 입력은 RFC `#53148 §5.5` 닫힌 단위 시각 + 완료 증거뿐**:
   - Librarian 은 질문 안 단위(`u1 … uK`)에 이미 기록된 **닫힌 턴 시각(`Closed.at`)** 과 **단위 본문/도구 관측 안의 완료·취소·대체 증거**만 보고 `Bounded { valid_until_label }` 이 아직 도래 전인지, 이미 종료됐는지 판단해 `Drop` 또는 `Revise` 제안을 낸다.
   - 단위가 없는 `Make_room` 질문이나 닫힌 시각 정보가 부족한 경우에는 상상한 `now` 로 `Bounded` 기억을 삭제하지 않는다.
3. **사유의 기록과 원복 가능성**:
   - `Bounded` 기억을 `Drop` 할 때는 반드시 단일 문장의 인과 사유(`Dropped { reason }`)를 `<k>.memory-log.jsonl` 에 남긴다. 원문은 반영 기록에 통째로 보존된다(`RFC #53148 §8.1`).
4. **현재의 지시문과 구분**
   - 현재 지시문은 상시 기억, 한 시점의 기록, 쓸 날이 정해진 기억을 글로 구분하고 상대 날짜의 기준이 불확실하면 단위 종료 시각으로 추측하지 말라고 요청한다. 호스트가 `temporal_scope`를 저장하거나 완료 근거의 의미까지 판정하지는 않는다.

---

## 4. 도입을 결정할 경우의 변경 범위

| 스택 단계 | 대상 모듈 | 내용 | 비고 |
|---|---|---|---|
| **A1** | `Keeper_memory_os_types` | `facets : category list` 및 `temporal_scope` 닫힌 합타입 + 엄격 JSON codec | 변환 어댑터 없이 L5/L6 snapshot schema 버전과 정합 |
| **A2** | `Librarian_answer`, `Librarian_plan` | `new_fact` 에 선택/명시 `facets`, `temporal_scope` 반영 및 `Merge` 시 원본 스펙트럼 합집합 보존 | `main` 의 `#53538` (`first_seen` 상속) 및 `#53543` (`seen`: 점수/횟수 임계값 없이 `last_seen` 과 단위 `sources` 만 갱신) 위 적층 |
| **A3** | `config/prompts/librarian.ask.md` | 프롬프트 스키마 예시 확장 및 다중 facet · `Bounded` 보존율 확인 | 확인 방법은 이 단계에서 정한다 |
