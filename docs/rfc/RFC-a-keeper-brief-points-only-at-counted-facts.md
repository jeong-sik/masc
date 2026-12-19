---
rfc: "a-keeper-brief-points-only-at-counted-facts"
title: "A Keeper Brief Points Only At Counted Facts"
status: Draft
created: 2026-12-20
updated: 2026-12-20
author: vincent
related:
  - "a-window-summary-starts-from-counted-facts"
  - "a-keeper-reads-the-operator-situation-from-dashboard-devices"
---

# RFC a-keeper-brief-points-only-at-counted-facts: Keeper 가 쓰는 정리는 센 사실만 가리킨다

## 0. 요약

커넥터 타임라인의 「요약」 패널은 기간의 사실을 센다. 턴, 도구 호출, 끝까지 가지 못한 턴, 실패, 앞 턴 반복이다(RFC `a-window-summary-starts-from-counted-facts`).
패널은 「반복 호출 12건」이라고만 말한다. 같은 페이지를 다시 읽은 것인지, 막혀서 맴돈 것인지는 사람이 행을 열어 읽어야 안다.
사용자는 「Keeper 나 에이전트가 돌아서 정리된 문서로 뿅 하고 나오게」 해 달라고 했다. 이 RFC 는 그 정리를 다룬다.

- Operator Keeper 가 읽기 도구로 패널과 같은 센 묶음을 읽는다. 읽을 수 있는 Keeper 는 기존 권한 판정(`Keeper_access.check_in_process`)이 정한다.
- Keeper 는 쓰기 도구로 정리를 낸다. 항목마다 센 사실 하나를 타입 있는 참조로 가리킨다.
- 서버는 쓸 때 다시 세서 참조를 맞춰 본다. 묶음에 없는 사실을 가리키는 정리는 받지 않는다. 받으면 항목마다 센 값을 도구 결과로 돌려준다.
- 정리는 그 턴의 도구 호출 행 하나로 남는다. 요약 패널은 맡긴 정리가 쓰이면 맨 위에 보여 준다. 새 저장소, 새 상태, 새 Gate 는 없다.
- 숫자는 Keeper 가 쓰지 않는다. 카드가 항목 옆에 도구 결과의 값을 그린다.
- 평가 사례와 통과 기준은 저장소에 고정한다. 실행기가 Keeper 에게는 문장만 보낸다.

- 근거 기준: 코드는 main `f851dd56b84` 에서 읽었다.
- 독립 리뷰(새 맥락, 읽기만) 두 번을 거쳤다.
  - 첫 번째: P1 하나와 P2 다섯을 고쳤다. P1 은 새 범위 표가 기존 권한보다 넓게 읽었고, 읽은 사실이 더 넓은 독자의 원장에 남은 것이다. P2 는 원장 입력이 원문 그대로라는 틀린 주장, 다시 셀 때 사라지는 참조, 갈 곳 없는 링크, 출처 없는 카드 숫자, 포함만 세는 평가였다.
  - 두 번째: P2 둘을 고쳤다. 링크가 읽어 둔 50행만 걸러 빈 목록을 열 수 있었다. 그래서 타임라인이 기간을 서버에서 읽게 했다(#60871). 쓴 시각으로 정리를 고르면 맡긴 기간의 정리가 패널에 안 나올 수 있었다. 그래서 정리 자신의 기간으로 고른다.

## 1. 문제

### 1.1 센 사실은 「무엇」만 말한다

`Keeper_activity_summary.attention`(`lib/keeper/keeper_activity_summary.mli:41`)은 세 가지다. 끝까지 가지 못한 턴, 실패한 호출, 앞 턴 반복이다.
이 셋은 정확하지만 이유와 다음 할 일을 말하지 않는다. 그 판단은 행을 읽어야 나온다. 행 읽기는 Keeper 가 사람보다 빠르다.

### 1.2 모델에게 원장을 맡기면 숫자를 지어낸다

모델이 원장(ledger)을 직접 읽고 요약하면 셀 때마다 다른 숫자를 쓴다. 쓴 숫자가 맞는지 확인할 길도 없다. 앞 RFC §6 이 이 길을 버린 이유다.

### 1.3 글 속 이름을 링크로 바꾸면 문자열 해석이다

정리 글에서 `alpha#7` 같은 꼴을 찾아 링크로 바꾸면, 글이 그 꼴을 틀리게 쓰는 순간 링크가 틀린 턴을 가리킨다. 저장소 규칙이 금지하는 semantic string matching 이다.

## 2. 목표와 비목표

목표

- Keeper 가 기간의 센 사실을 읽고, 이유와 다음 할 일을 짧게 쓴다.
- 정리가 가리키는 사실은 모두 서버가 센 사실이다. 카드의 숫자도 서버가 센 값이다.
- 사람은 요약 패널에서 정리를 바로 보고, 항목을 눌러 그 턴·도구·실패의 타임라인으로 간다.

비목표

- 정리를 모아 두는 저장소와 전용 스케줄러. Keeper 대화, 원장, 기존 일정이 그 일을 한다.
- 정리 결과로 Keeper 행동을 막거나 바꾸는 장치.
- Slack 게시. Keeper 가 원하면 기존 표면 도구로 올린다.

## 3. 설계

### 3.1 읽기 도구 `keeper_activity_summary`

| 칸 | 값 |
|---|---|
| descriptor | `Tool_activity_summary`, `In_process`, `Ordinary Concurrent`, 읽기만 |
| 입력 | `{ "keepers"?: string[], "from"?: int, "until"?: int }` (unix 초) |
| 기간 | `until` 은 읽는 시각을 넘지 못한다. 없으면 턴을 받은 시각이다. `from` 이 없으면 `until` − `[dashboard] activity_summary_default_seconds`(runtime.toml, 3600)다 |
| 출력 | Keeper 마다 `Keeper_activity_summary_json.to_json` 한 벌, 읽지 못한 Keeper 는 `{ keeper, refusal }` |

- 세는 일은 HTTP 경로의 `summary`(`lib/server/server_dashboard_http_keeper_activity_summary.ml:31`)를 그대로 쓴다. `Keeper_tool_call_view.read_between` 으로 읽고 `Keeper_activity_summary.assemble` 로 센다. 행 한도도 같은 `activity_summary_rows` 다. 이 함수를 HTTP 모듈 밖으로 옮겨 두 길이 같이 쓴다.
- `keepers` 가 없으면 §3.2 가 허락하는 Keeper 전부를 읽는다.
- 원장 저장소가 설정되지 않은 설치에서 `read_between` 은 빈 기간을 돌려준다(`lib/keeper_tool_call_log.ml:1595-1597`). 도구는 저장소가 있는지 먼저 보고, 없으면 빈 묶음 대신 `ledger_not_configured` 로 거절한다. 「활동 없음」과 「원장 없음」을 섞지 않는다.
- 매시간 도는 일정은 같은 문장을 보낸다. 기간을 메시지에 적지 않아도 기본 기간이 그 시각의 지난 한 시간이 된다.

### 3.2 읽기 범위

새 범위 타입을 만들지 않는다. Keeper 하나하나를 기존 판정 `Keeper_access.check_in_process ~caller ~scope:Private_read ~keeper` 로 본다. `masc_agent_timeline` 이 Keeper 를 읽을 때 쓰는 판정과 같다(`lib/keeper_tool_access.ml:105`).
그 위에 두 가지를 더 본다. 턴의 caller 와 말한 쪽이다. 읽은 사실이 더 넓은 독자에게 가지 않게 하려는 것이다.

| 턴의 caller(`Keeper_access.caller`) | 말한 쪽(`Keeper_input_speaker.t`) | 읽기 |
|---|---|---|
| `Operator_keeper_turn` | `Person Owner`, 확인된 사람 또는 계정 없이 도는 설치(콘솔) | Keeper 마다 `check_in_process` |
| `Operator_keeper_turn` | `Autonomous_wake`, 실린 Ask 답이 없거나 모두 `Owner` | Keeper 마다 `check_in_process` |
| `Operator_keeper_turn` | `Person Owner` 인데 계정이 있는 설치에서 확인된 사람이 없음, `Person External`, `Person Keeper`, `Person Agent_session`, `Owner` 가 아닌 답이 실린 `Autonomous_wake`, `Official_client_resume` | 거절 |
| `Person_keeper_turn`, `Slack_linked_person`, `Unresolved_turn` | 모두 | 거절 (§6 질문 1) |

walk 의 주인이 `Fleet_keeper_turn` 이 아니면(fork, Patch, 손님, 한 번 도는 walk) 두 도구 모두 거절한다. Patch walk 는 선언한 도구를 그대로 받으므로(운영자 상황 RFC §3.6) 이 거절을 도구 쪽에 둔다.

무엇이 어디로 가는가

| 무엇 | 남는 곳 | 읽는 사람 |
|---|---|---|
| 읽기 도구의 결과 | 그 Operator Keeper K 의 원장 행(4000 bytes 미리보기)과 raw trace | K 에 `Private_read` 가 있는 사람 |
| 정리(쓰기 도구의 입력과 결과) | K 의 원장 행 | 같다 |
| Keeper 의 답 글 | 말한 사람이 있는 표면 | 그 표면의 사람(§6 질문 2) |

새는 곳이 없는 이유다.

- `Operator_keeper_turn` 은 Admin 세션 규칙으로 판정된다(`lib/keeper_access.mli:15-17`). Admin 은 Operator Keeper 전부와, 주인이 공유한 Person Keeper 만 읽는다. 공유하지 않은 Person Keeper 는 읽지 못한다(`lib/keeper_access.ml:144-148`).
- K 의 원장을 읽는 사람은 Admin 이다. `operator_keepers = "everyone"` 이면 `CanReadState` 를 가진 모든 사람이다. 그 사람들도 Operator Keeper 와 공유된 Person Keeper 를 읽는다(`lib/keeper_access.mli` 의 `Private_read` 규칙).
- 그래서 K 의 원장에 남는 사실은 모두 K 의 독자가 이미 읽을 수 있는 Keeper 의 사실이다.

### 3.3 쓰기 도구 `keeper_activity_brief`

| 칸 | 값 |
|---|---|
| descriptor | `Tool_activity_brief`, `In_process`, `Ordinary Serial` |
| 입력 | `{ "from": int, "until": int, "opening"?: string, "items": item[] }` |
| item | `{ "about": about, "says": string }`, `says` 는 공백만이면 받지 않는다 |
| 받으면 | 항목마다 그 사실의 묶음 값(§3.3.2) |
| 받지 않으면 | 맞지 않은 항목의 번호와 이유 |

#### 3.3.1 참조

`about` 은 네 가지다. JSON 꼴은 이것뿐이고, 모르는 키나 빠진 키는 받지 않는다.

```json
{ "kind": "turn",           "keeper": "alpha", "trace_id": "t-1", "turn": 7 }
{ "kind": "tool",           "keeper": "alpha", "tool": "jira_search" }
{ "kind": "failed_calls",   "keeper": "alpha", "failure_class": null }
{ "kind": "repeated_calls", "keeper": "alpha" }
```

- `failure_class` 키는 꼭 있어야 한다. `null` 은 분류가 없는 실패 묶음이다. 키가 빠진 것과 다르다.
- `tool` 은 그 Keeper 의 어느 턴 `tools` 에 있는 이름이다. 턴을 적지 않은 호출은 가리킬 수 없다.
- 끝까지 가지 못한 턴은 `turn` 으로 가리킨다. 결과는 묶음의 `Ended_not_completed` 에서 온다.
- 묶음 안에서 `failed_calls` 는 (Keeper, 분류) 마다 하나, `repeated_calls` 는 Keeper 마다 하나라서(`lib/keeper/keeper_activity_summary.ml:190-232`) 참조가 둘을 가리키는 일은 없다.

```ocaml
type about =
  | Turn of { keeper : string; turn_ref : Ids.Turn_ref.t }
  | Tool of { keeper : string; tool : string }
  | Failed_calls of { keeper : string;
                      failure_class : Keeper_tool_call_view.failure_class option }
  | Repeated_calls of { keeper : string }

type counted   (* private: 묶음과 맞춰 본 about 만 이 타입이 된다 *)

val resolve : Keeper_activity_summary.t list -> about -> (counted, mismatch) result
```

#### 3.3.2 쓸 때 맞춰 보기

- 서버는 §3.2 와 같은 판정으로, 같은 기간을 다시 센다. `until` 은 쓰는 시각을 넘지 못한다. 항목마다 `resolve` 를 부른다.
- 하나라도 `Error` 면 정리 전체를 받지 않는다. 이유는 도구 결과로 돌아가고, Keeper 는 다시 읽고 고쳐서 부를 수 있다.
- 다시 세면 참조가 사라질 수 있다. 행 한도에 걸린 기간은 새 행만 남긴다(`lib/keeper_tool_call_view.mli:133`). 늦게 적힌 행이 앞 턴 비교를 바꾸면 `repeated_calls` 가 사라진다. 보존 기간이 하루 파일을 지운다. 그때는 받지 않는다. 사라진 사실을 가리키는 정리를 남기지 않는다.
- 받으면 결과에 항목마다 그 사실의 묶음 값을 담는다. `turn` 은 결과, 첫·마지막 호출 시각, 도구별 수다. `tool` 은 턴들에서 그 도구의 호출·실패·반복 합이다. `failed_calls` 와 `repeated_calls` 는 묶음 값 그대로다. 카드는 이 행 하나만 읽고 다시 세지 않는다.

#### 3.3.3 원장에 원문 그대로 남기기

원장은 입력을 `Observability_redact.redact_json_value` → `preview_input_strings` 로 바꾼다. 그다음 직렬화한 길이가 `max_output_len`(4000 bytes)을 넘으면 통째로 미리보기 문자열로 바꾼다(`lib/keeper_tool_call_log.ml:945-959`, `:1394-1397`). 바꾸는 중에 문자열 끝을 다듬고, 비밀처럼 생긴 글을 가린다(`lib/observability_redact.ml:29-31`, `:55-63`).

- 쓰기 도구는 같은 함수로 바꾼 입력이 원래 입력과 구조가 같고, 직렬화한 길이가 `max_output_len` 안일 때만 받는다. 그러면 원장의 입력이 정리 원문 그대로다.
- 결과도 같다. 원장은 결과도 가리고 자른다(`lib/observability_redact.ml:313-317`). 서버가 만든 결과가 같은 변환 뒤에도 구조가 같고 그 길이 안일 때만 받는다.
- 한국어로 항목 여덟 개, 항목마다 100자 정도가 들어간다.

정리에 숫자를 쓰지 말라는 말은 도구 설명에 둔다. 글 속 숫자는 검사하지 않는다(§6 질문 3).

### 3.4 정리가 사는 곳과 그리는 곳

- 정리는 그 턴의 `keeper_activity_brief` 호출 행 하나다. 입력이 정리이고, 결과가 센 값이다. 다른 저장소에 다시 쓰지 않는다.
- 요약 패널은 자기가 맡긴 정리를 따라간다. 「정리 맡기기」 로 보낸 뒤, 그 Keeper 의 호출을 보낸 시각부터 지금까지 기간 읽기(#60871 의 `/tool-calls?from&until`)로 읽는다. 그 가운데 `keeper_activity_brief` 이고 `wire_outcome = ok` 이며, 입력의 `from`·`until` 이 맡긴 기간과 같은 행을 세 칸 위에 보인다.
- 정리를 쓴 시각이 아니라 정리 자신의 기간으로 고른다. 그래서 지난 기간을 맡겨도 그 기간의 정리가 나온다. 다른 기간의 정리를 맡긴 정리로 보이지 않는다.
- 기간 읽기가 행 한도에 걸려(`window.truncated`) 정리 행을 찾지 못했으면, 패널은 「정리를 아직 찾지 못했습니다」가 아니라 「그 사이 호출이 많아 정리를 찾지 못했습니다」라고 말하고 대화를 연다.
- 원장 색인에는 도구 열이 없다(`lib/keeper_tool_call_index/keeper_tool_call_index.mli`). 그래서 도구 이름으로 고르는 서버 읽기를 만들지 않고, 맡긴 Keeper 하나의 짧은 기간만 읽는다.
- 일정이 만든 정리와 다른 패널에서 맡긴 정리는 그 Keeper 의 대화와 도구 호출 살펴보기에서 본다(§6 질문 6).
- 도구 호출 살펴보기(`keeper-tool-call-inspector.ts`)도 같은 해독기로 정리를 카드로 그린다.
- 받지 않은 호출(`wire_outcome = error`)은 정리로 그리지 않는다. 다른 실패 호출처럼 그린다.

항목을 누르면 가는 곳이다. 모두 커넥터 타임라인의 기존 필터와 #60871 의 기간 필터(`period`)로 간다. 타임라인은 기간을 서버에서 읽으므로, 오래된 기간도 그 기간의 행으로 열린다. 턴 하나만 여는 화면은 없어서, 턴은 그 턴의 호출 시각으로 거른다. 같은 Keeper 의 다른 턴이 그 시각에 호출했으면 그 행도 같이 보인다.

| 참조 | 필터 |
|---|---|
| `turn` | Keeper, 기간 = 그 턴의 첫 호출 ~ 마지막 호출 + 1초 |
| `tool` | Keeper, 도구, 기간 = 그 Keeper 의 센 기간 |
| `failed_calls` | Keeper, 상태 = 실패, 기간 = 그 Keeper 의 센 기간 |
| `repeated_calls` | Keeper, 기간 = 그 Keeper 의 센 기간. 타임라인이 반복을 접어 보여 준다 |

- 센 기간은 쓸 때 다시 센 묶음의 `[counted_from, until)` 이다(#60871). 묶음이 행 한도에 잘렸거나 원장이 `from` 보다 늦게 시작하면 정리의 기간보다 짧다. 도구 결과는 항목마다 이 `counted_from` 을 같이 돌려준다.

### 3.5 맡기는 길

- 요약 패널에 「Keeper 에게 정리 맡기기」 를 둔다. 사람이 Operator Keeper 하나를 고르면, 대시보드 대화와 같은 길로 보통 메시지를 보낸다. 메시지는 기간을 말과 unix 초로 적는다.
- 정기 정리는 기존 `masc_schedule_create` 로 만든다. 문장은 매번 같고, 기간은 §3.1 의 기본값이 정한다.
- 메시지는 요청일 뿐이다. 응답, 대기, 재시도 의무를 만들지 않는다. Keeper 가 정리를 쓰지 않아도 아무것도 막히지 않는다.

### 3.6 평가 하네스

평가 기준은 Keeper 가 닿지 않는 곳에 둔다. `benchmarks/coding/` 과 같은 꼴이다.

```
benchmarks/activity-brief/cases/<case-id>/
  case.json      # id, prompt, from, until, timeout_sec
  ledger/        # 스크래치 서버의 원장에 그대로 놓는 행 (손으로 만든 것)
  turns/         # Keeper 마다 턴 로그 줄
  expect.json    # must, must_not: about 목록. max_items: 수
```

- 사례는 손으로 만든다. masc 는 공개 저장소라서 운영 원장을 옮기지 않는다.
- 실행기는 코딩 평가처럼 스크래치 서버를 띄우고, 사례의 행과 턴 로그를 놓고, `prompt` 만 보낸다. `expect.json` 은 서버에도 Keeper 작업 폴더에도 놓지 않는다. 그 턴의 `keeper_activity_brief` 호출을 원장에서 읽는다.
- 판정은 결정론이다. 받은 정리가 `must` 를 모두 가리키고, `must_not` 을 하나도 가리키지 않고, 항목이 `max_items` 이하면 통과다. 정리를 쓰지 않았거나 시간 안에 받은 정리가 없으면 실패다.
- `must_not` 은 사례를 만든 사람이 일부러 넣은 잡음이다. 같은 턴에서 바로 다시 불러 성공한 실패 한 건이 그 예다. 모든 사실을 다 가리키는 정리는 여기서 떨어진다.
- `says` 의 쓸모는 채점하지 않는다. 이 평가는 「무엇을 골랐나」만 잰다.
- 사례는 여섯으로 시작한다. 조용한 기간(빈 정리가 맞다), 실패 한 종류, 반복 한 종류, 끝까지 가지 못한 턴, 셋이 섞인 기간, 행 한도에 걸린 기간이다.
- 실행기는 지금 Docker Keeper 만 돌린다(`benchmarks/coding/README.md:64`). 통과 기준은 Docker Keeper 런타임마다 사례당 10번 돌려 9번 이상이다. 이 기준은 사례와 같이 저장소에 둔다. 측정은 스크래치 서버에서만 한다.

## 4. 단계

| 단계 | PR | 확인 |
|---|---|---|
| 1 | 읽기 도구와 범위. descriptor, `config/tools/keeper_activity_summary.toml`, 도구 목록의 Keeper 칸, `base_tools`, `config/prompts/keeper.md` 한 줄, runtime.toml 기본 기간 | §3.2 표의 행마다 시험 하나, walk 주인 거절, `until` 이 읽는 시각을 넘지 않음, `keepers` 로 거르기, 저장소 없음 거절 |
| 2 | 쓰기 도구와 `resolve`, 결과의 센 값 | 네 참조마다 맞음과 없음, `failure_class` 키가 빠지면 거절, 범위 밖 Keeper 거절, 바꾼 입력이 원래와 다르면 거절(끝 공백, 비밀처럼 생긴 글), 길이 초과 거절, 결과 값이 묶음 값과 같음, 공백만인 `says` 거절 |
| 3 | 평가 하네스와 사례 여섯 | Docker Keeper 런타임 둘 이상에서 측정한 통과율을 PR 본문에 적는다 |
| 4 | 대시보드: 「정리 맡기기」, 맡긴 정리 따라가기, 카드 해독기, 링크 | 기간이 같은 정리만 보임, 받지 않은 호출은 정리로 그리지 않음, 한도에 걸린 읽기는 그렇다고 말함, 참조 네 가지가 각각 다른 필터로 감, 보낸 메시지의 기간 |

3단계 통과율이 기준에 못 미치면 4단계를 열지 않고 도구 설명과 사례를 다시 본다. 4단계는 #60871(기간 읽기)이 병합된 뒤에 연다.

## 5. 다른 길

| 길 | 좋은 점 | 나쁜 점 |
|---|---|---|
| 글에서 `keeper#turn` 꼴을 찾아 링크로 | 도구가 하나다 | 문자열 해석이다. 틀린 꼴은 틀린 턴을 가리킨다 |
| 정리 저장소와 전용 화면 | 지난 정리를 모아 본다 | 새 상태와 권위 저장소가 생긴다. 대화·원장과 겹친다 |
| 서버가 템플릿 문장을 만든다 | 모델이 없다 | 패널이 이미 하는 일이다. 이유와 다음 할 일을 쓰지 못한다 |
| 사람마다 읽을 Keeper 를 따로 정하는 범위 타입 | 개인 Keeper 도 쓸 수 있다 | 읽은 사실이 더 넓은 독자의 원장에 남는다. 기존 판정과 갈라진다 |
| 요약 묶음에 기간 안에 쓰인 정리를 담기 | 패널이 더 읽지 않는다 | 정리는 기간이 끝난 뒤에 쓰여서, 맡긴 기간의 정리가 그 기간 패널에 나오지 않는다 |
| 이 RFC (기존 판정으로 읽고, 참조로 쓰고, 쓸 때 다시 세서 맞춰 봄) | 모든 항목과 숫자가 센 사실에서 온다. 저장소가 없다 | 도구 둘과 해독기 하나가 생긴다. 글 속 숫자와 글의 쓸모는 검사하지 못한다 |

## 6. 열린 질문

1. Person Keeper 턴과 Slack 으로 링크된 사람의 턴이 정리를 쓰게 할지. 그 Keeper 가 공유되어 있으면, 주인만 읽는 다른 Keeper 의 사실이 공유된 원장에 남는다. 규칙을 따로 정해야 한다.
2. §3.2 의 「새는 곳이 없다」는 원장만 다룬다. `Person Owner` 가 여러 사람이 있는 Slack 채널에서 물으면 답 글이 채널에 간다. Keeper 가 정리를 Slack 이나 Board 에 올릴 수도 있다. 그 사람들에게 `Private_read` 가 없을 수 있다. 기존 활동 도구도 같은 자리에 있고, 운영자 상황 RFC §3.6 도 이 자리를 Owner 로 읽게 했다.
3. 정리 글의 숫자를 어떻게 다룰지. 지금은 쓰지 말라고만 하고 카드가 센 값을 옆에 그린다.
4. 「사람이 할 일」(기다리는 Ask·승인)을 참조 종류에 넣을지. 지금 묶음에는 없다.
5. 4000 bytes 가 정리에 충분한지. 모자라면 원장 한도를 늘리지 않고, 카드가 원문을 raw trace 에서 읽는 길(`/tool-result`)을 쓴다. 3단계 측정에서 본다.
6. 지난 정리를 패널에서 모아 볼지. 그러려면 원장 색인이 도구로 고를 수 있어야 한다.
