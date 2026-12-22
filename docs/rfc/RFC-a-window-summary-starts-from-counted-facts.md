---
rfc: "a-window-summary-starts-from-counted-facts"
title: "A Window Summary Starts From Counted Facts"
status: Draft
created: 2026-12-19
updated: 2026-12-19
author: vincent
related: []
---

# RFC a-window-summary-starts-from-counted-facts: 기간 요약은 센 사실에서 시작한다

## 0. 요약

운영자가 「지난 한 시간 동안 Keeper 들이 무엇을 했나」를 알려면 지금은 커넥터 타임라인을 끝까지 내려 읽어야 한다.
그런데 타임라인은 Keeper 마다 최근 호출 50건만 읽는다. 바쁜 Keeper 의 한 시간은 그보다 길다.
2026-12-19 하루에 커넥터 호출은 448건이었다. 그중 168건은 같은 Keeper 의 앞 턴 호출과 도구·입력이 같았다.

이 RFC 는 기간 요약의 바닥을 만든다.

- 서버가 기간 `[from, to)` 안의 사실을 센다. 턴, 도구 호출, 앞 턴 반복, 실패, 끝까지 가지 못한 턴, 사람을 기다리는 일이다.
- 대시보드가 그 사실을 세 칸으로 그린다. 「지금 하는 일」, 「사람이 할 일」, 「봐야 할 것」이다. 숫자와 링크는 모두 서버가 센 값이다.

Keeper 가 이 사실을 읽고 글로 정리하는 일은 다음 RFC 로 넘긴다(§5). 평가 기준을 먼저 고정해야 하기 때문이다.

새 Gate·행동 유도 장치·권위 저장소는 없다. 요약은 원장(ledger)과 턴 로그의 projection 이다.

- 근거 기준: 코드는 main `152497d269c` 에서 읽었다. 운영 수치는 `~/me/.masc` 를 읽기만 해서 셌다.
- 독립 리뷰(새 맥락, 읽기만) 한 번을 거쳤다. 첫 초안의 P1 넷을 고쳤다. 기다리는 일을 이미 끝난 결정에서 읽었고, 턴의 끝을 빈 칸으로 짐작했고, 도구 이름을 접두어로 provider 에 붙였고, Keeper 가 부르는 도구의 읽기 범위가 너무 넓었다. P2 여섯도 반영했다.

## 1. 지금

### 1.1 화면이 아는 것

| 단계 | 위치 | 하는 일 |
|---|---|---|
| 읽기 | `dashboard/src/workspaces/keepers/keeper-connector-timeline.ts:267` | Keeper 마다 최근 호출 50건을 읽는다. 「더 보기」로 늘린다 |
| 시간 칸 | `dashboard/src/workspaces/keepers/connector-timeline-facets.ts:80` (`HourSummary`) | 읽어 온 행만 시간별로 센다 |
| provider 붙이기 | `dashboard/src/workspaces/keepers/connector-timeline-model.ts:263-269` | 도구 이름의 앞부분을 Keeper 의 지금 연결과 맞춰 본다 |

화면이 세는 숫자는 「읽어 온 만큼」이고, 기간의 숫자가 아니다.

### 1.2 12-19 운영 기록에서 센 것 (00:00~21:31 KST)

| 항목 | 값 |
|---|---|
| MCP 커넥터 호출 | 448 |
| 그 호출이 나온 (Keeper, 턴) | 107 |
| 같은 Keeper 앞 턴 호출과 도구·입력 지문이 같은 호출 | 168 (37%) |
| 성공했지만 답이 `{}` 인 호출 | 11 |

한 Keeper 는 15분마다 같은 도구 순서를 되풀이했다. 입력 하나가 38번 나왔다.
다른 Keeper 는 Jira 검색을 197번 했고, 서로 다른 입력은 66개였다.
닷새(12-15~12-19) 동안 턴 기록 25,854개 중 676개는 `finish_reason` 과 raw trace 참조가 둘 다 없었다. 그 턴들 안의 도구 실행 8,666번은 원래 결과 전체를 다시 읽을 수 없다(#60796).

### 1.3 이미 있는 재료

| 재료 | 위치 | 이 RFC 에서 |
|---|---|---|
| 도구 호출 원장의 색인 | `lib/keeper_tool_call_index/keeper_tool_call_index.ml:19-36`. `rows` 표에 `ts`, `keeper_name` 이 있고 `(keeper_name, ts)`, `(ts)` 색인이 있다 | 기간 읽기를 여기에 더한다. 지금 읽기는 최근 N개(`recent_rows`)와 실행 id 뿐이다 |
| 도구 호출 행 디코더 | `lib/keeper_tool_call_view.mli` 의 `row`. 실패 분류는 닫힌 타입 `failure_class`(`:25`) | `turn_ref`(행의 `trace_id` 와 `keeper_turn_id`)와 `input_fingerprint` 를 같은 디코더에 더한다. 두 번째 디코더는 만들지 않는다 |
| 턴 로그 | `lib/keeper/keeper_turn_log.mli:174-205`. `Opened { at; turn_ref; … }`, `Closed { turn; at; outcome; … }`. `outcome` 은 닫힌 타입(`:57`) | 턴의 시작 시각과 끝난 모습을 여기서 읽는다. 짐작하지 않는다 |
| 기다리는 일 | `Server_keeper_waiting_inventory.keeper_summary_for_keeper` (GraphQL `keeperWaitingInventory`, `lib/graphql_api.ml:18740`) | 사람이 답할 Ask·승인 |

## 2. 목표와 하지 않을 것

목표.

- 운영자가 기간(지난 1시간·4시간·오늘·직접 고른 범위)을 고르면 그 기간의 사실이 한 화면에 나온다.
- 화면의 모든 숫자는 서버가 원장과 턴 로그에서 센 값이다. 모든 줄은 커넥터 타임라인의 해당 턴이나 행으로 간다.

하지 않을 것.

- 「너무 많다」, 「이상하다」를 정하는 기준값. 서버는 세기만 하고 순서는 개수로 정한다. 판단은 사람이 한다.
- 반복 호출을 막거나 줄이는 장치. 이 RFC 는 보이게만 한다. 줄일지는 각 Keeper 지시문의 몫이다.
- 요약을 따로 저장하는 곳. 요약은 읽을 때마다 센다.
- Keeper 의 글 정리. §5 의 다음 RFC 가 맡는다.

## 3. 설계

### 3.1 기간 읽기

`Keeper_tool_call_index` 에 기간 읽기를 더한다.

```ocaml
val rows_between :
  store:Dated_jsonl.t -> ?keeper_name:string -> from:float -> until:float -> limit:int -> unit ->
  (window, string) result

type window = {
  entries : Yojson.Safe.t list;   (* ts 순. recent_rows 처럼 원장에서 다시 읽어 확인한 행 *)
  truncated : bool;            (* limit 에 걸렸다 *)
  ledger_from : float option;  (* 색인에 남은 가장 오래된 행의 ts. from 보다 늦으면 그 앞은 셀 것이 없다 *)
}
```

- `ts >= from && ts < until` 를 `(keeper_name, ts)` 색인으로 고른다. 날짜 파일 전체를 읽지 않는다.
- 행은 `Keeper_tool_call_view.row` 하나로 디코드한다. 색인에 든 행을 디코드하지 못하면 타임라인처럼 `Row_unreadable` 로 실패한다. 건너뛰고 세면 빠진 숫자가 맞는 숫자처럼 보인다.
- 색인에 들지 못한 줄(JSON 이 아닌 줄, `keeper`·`ts` 가 없는 줄)은 이 읽기로 셀 수 없다. 색인을 만들 때 그런 줄을 건너뛰기 때문이다.
- `Tool_call` 행만 호출로 센다. `Composition_run` 은 이미 센 호출을 모은 행이고, `Lifecycle_event` 는 호출 안의 한 걸음이다.
- `ledger_from` 은 날짜 파일 이름에서 날짜를 읽지 않고 색인의 `MIN(ts)` 로 정한다. 보존 기간은 날짜 파일을 통째로 지우므로 이 값보다 앞은 남아 있지 않다.
- `limit` 은 `config/runtime.toml` 의 `dashboard.activity_summary_rows` 다.

### 3.2 요약 사실

모듈 `Keeper_activity_summary` 가 Keeper 하나의 기간을 받아 묶음 하나를 만든다. 종류는 모두 닫힌 타입이다.

```ocaml
type turn_end =
  | Closed of Keeper_turn_log.outcome  (* 턴 로그의 Closed 줄 *)
  | Open                               (* Opened 뒤 Closed 가 아직 없다 *)
  | Not_in_log                         (* 원장 행이 가리키는 턴이 턴 로그에 없다 *)

type tool_count = {
  tool : string;           (* 원장에 적힌 도구 이름. 같음으로만 비교한다 *)
  calls : int;
  repeated : int;          (* 앞 턴과 같은 도구·같은 input_fingerprint. 지문이 없는 호출은 세지 않는다 *)
  failed : int;
}

type turn = {
  turn_ref : Ids.Turn_ref.t;   (* trace 와 턴 번호. 같은 이름으로 다시 만든 Keeper 도 갈린다 *)
  opened_at : float option;    (* 턴 로그 Opened.at. Not_in_log 면 없다 *)
  first_call_at : float;
  last_call_at : float;
  ended : turn_end;
  tools : tool_count list;
}

type attention =
  | Ended_not_completed of { turn_ref : Ids.Turn_ref.t; outcome : Keeper_turn_log.outcome; calls : int }
  | Failed_calls of { failure_class : Keeper_tool_call_view.failure_class option; calls : int }
  | Repeated_calls of { calls : int; turns : int }

type t = {
  keeper : string;
  from_ : float;
  until : float;
  calls : int;
  calls_outside_turns : int;        (* 턴을 적지 않은 호출 *)
  turns : turn list;                (* 첫 호출 순 *)
  attention : attention list;       (* 호출 수가 많은 순 *)
  truncated : bool;
  ledger_from : float option;
}
```

- `Ended_not_completed` 는 `outcome` 이 `Completed` 도 `Rolled_over` 도 아니면서 호출이 있었던 턴이다. 빈 칸에서 짐작하지 않고 턴 로그의 값을 그대로 쓴다.
- `Failed_calls` 의 분류가 없는 행은 `None` 으로 센다. 버리지 않는다.
- 반복은 같은 trace 에서 호출한 턴 가운데 번호가 가장 가까운 아래 턴과 비교한다. 사이에 답만 한 턴은 반복을 끊지 않는다. 커넥터 타임라인의 턴 접기도 같다. 그 턴의 행은 기간 안과, 기간의 가장 오래된 호출 앞에서 읽은 행에서 모은다. 그래서 기간 시작 전에 시작한 반복도 센다. 원장은 호출이 끝날 때 시각을 찍어서 두 턴의 행이 섞일 수 있다. 턴 번호는 trace 안에서 커지기만 하므로 행 순서에 기대지 않는다. trace 에서 처음 호출한 턴은 비교할 앞 턴이 없다.
- 앞 턴을 찾는 읽기는 `from` 이 아니라 기간의 가장 오래된 호출까지다. 행이 한도를 넘어 잘린 기간은 오래된 행을 잃는다. `from` 까지 읽으면 잃은 행의 턴을 건너뛰고 한 턴 더 앞과 비교한다.
- 턴 로그는 통째로 읽지 않는다. 끝에서부터 거슬러 올라가 `Opened` 줄 하나를 찾는다. 그 줄은 시각이 기간의 가장 오래된 호출 이하이고, 턴 번호가 기간의 그 trace 턴 가운데 가장 낮은 번호 이하인 가장 가까운 줄이다. 번호 조건은 취소된 턴의 호출이 다음 턴이 열린 뒤에 찍힌 경우를 위해 있다. 기간이 이름하지 않은 trace 의 줄은 시작이 되지 않는다. 같은 이름으로 다시 만든 Keeper 가 로그를 이어 쓰면 그 줄에서 멈춰 기간의 턴을 놓치기 때문이다. 기간 호출이 턴을 하나도 적지 않았으면 턴 로그를 읽지 않는다. 답은 거슬러 읽은 줄에서 바로 만든다. `until` 이후에 열린 턴을 만나면 그 줄과 그 뒤의 줄은 기간 밖이라 버린다. 한 로그에 열린 턴은 하나뿐이라(`Keeper_turn_log.step`) 턴의 `Closed` 줄은 다음 `Opened` 줄보다 앞에 있다. 운영 턴 로그는 Keeper 하나에 최대 18.6MB(12-19 측정)라서 통째로 읽으면 요청마다 수백 ms 가 든다.
- 거슬러 읽기는 잠금 한 번에 `Keeper_turn_log_store.scan_window_rows` 줄까지만 읽고 잠금을 놓는다. 다음 읽기는 멈춘 줄부터 이어 간다. 턴 로그에 쓰는 쪽은 이 한도만큼만 기다린다. 기간이 로그의 `Log_started` 보다 앞이면 첫 줄까지 거슬러 읽는다.
- `Closed` 줄은 `Opened` 줄의 offset 으로 턴을 가리킨다. 순서로 짝짓지 않는다.
- provider 는 서버가 붙이지 않는다. 도구 이름은 원장에 적힌 그대로다. 화면은 지금처럼 Keeper 연결로 이름표를 붙인다. provider 를 원장에 쓰는 일은 §6 의 열린 질문이다.

### 3.3 읽는 길과 권한

- REST `GET /api/v1/keepers/<name>/activity-summary?from=<unix>&until=<unix>` 다. Keeper 하나에 하나다.
- Keeper 아래 경로라서 `/tool-calls` 와 같은 권한(`Private_read`)으로 읽힌다. 커넥터 타임라인이 Keeper 마다 `/tool-calls` 를 부르듯 화면이 Keeper 마다 부른다. 여러 Keeper 를 한 번에 읽는 권한 규칙을 따로 만들지 않는다.
- 읽는 행 수는 `config/runtime.toml` 의 `dashboard.activity_summary_rows` 다. 기간 안의 행과, 앞 턴을 찾으려고 읽는 `from` 앞의 행에 각각 적용된다.
- 사람이 답할 Ask·승인은 이 묶음에 넣지 않는다. 화면은 커넥터 타임라인이 이미 읽는 「응답 대기」 결정(입력 요청·Ask·승인·gate)의 수를 그대로 쓰고, 누르면 그 필터를 건다. 같은 값을 두 길로 나르지 않는다.
- 이 RFC 에서는 MCP 도구를 만들지 않는다. Keeper 가 남의 활동을 읽는 범위는 §5 에서 정한다.

### 3.4 화면: 커넥터 타임라인의 「요약」

커넥터 타임라인 위에 「요약」 단추와 기간 고르기를 둔다. 누르면 같은 자리에 세 칸이 열린다.

| 칸 | 묶음에서 오는 것 | 누르면 |
|---|---|---|
| 지금 하는 일 | Keeper 마다 호출 수 막대, 턴 수, 진행 중인 턴, 마지막 호출 시각, 많이 부른 도구 세 개 | 그 Keeper 와 센 기간으로 거른 타임라인 |
| 사람이 할 일 | 타임라인이 이미 읽는 「응답 대기」 결정의 수 | 타임라인의 「응답 대기」 필터 |
| 봐야 할 것 | `attention`. 끝까지 가지 못한 턴, 실패한 호출, 앞 턴 반복. 모든 Keeper 를 호출 수 순으로 | 그 Keeper 와 센 기간으로 거른 타임라인 |

- `truncated` 이거나 `ledger_from` 이 `from` 보다 늦으면 칸 위에 「어디부터 셌는지」를 적는다. 빈 결과를 「활동 없음」으로 바꾸지 않는다.
- 막대와 숫자는 화면이 그린다.
- 센 기간은 `[counted_from, until)` 이다. 서버가 `counted_from` 을 답한다. 잘린 요약이면 읽은 가장 오래된 행의 시각이고, 아니면 `from` 과 원장의 가장 오래된 행 가운데 늦은 쪽이다(`until` 을 넘지 않는다).
- 센 기간은 타임라인의 기간 필터(`period`, 초 단위, 시작 포함·끝 제외)로 넘긴다. 날짜·시간 고르기는 지운다. 둘이 겹치면 기간을 다 가릴 수 있다. 나중에 날짜나 시간을 고르면 기간이 풀린다. 저장된 보기는 이 필터를 남기지 않는다.

## 4. 단계

| 단계 | PR | 확인 |
|---|---|---|
| 1 | `rows_between`, `Keeper_tool_call_view.row` 에 두 필드 | 고정 원장 조각 시험: 기간 경계, limit, 읽지 못한 행은 실패, 빈 원장의 `ledger_from` |
| 2 | `Keeper_activity_summary`, `Keeper_activity_turns`, Keeper 별 REST | 고정 원장·턴 로그 조각 시험: 반복(기간 첫 턴 포함), 다시 만든 Keeper, 열린 턴, 로그에 없는 턴 |
| 3 | 대시보드 「요약」 세 칸 | 묶음 → 화면 시험, 1440·390 폭 화면 확인 |

## 5. 다음 RFC: Keeper 가 쓰는 정리

사용자는 「Keeper 나 에이전트가 돌아서 정리된 문서로 나오게」를 원했다. 이 부분은 다음 RFC 로 쓴다.
코드를 쓰기 전에 아래를 먼저 정한다.

- 평가 기준. 만든 묶음(운영 기록이 아닌 손으로 만든 것)과, 묶음마다 짚어야 할 `attention` 목록을 저장소에 고정한다. Keeper 는 이 기준을 바꿀 수 없다.
- 근거를 다는 길. 글에서 `keeper#turn` 같은 꼴을 찾아 링크로 바꾸는 일은 문자열 해석이다. 대신 Keeper 가 고른 `attention` 을 타입 있는 값으로 돌려주는 길이 필요하다.
- 읽기 범위. Keeper 가 남의 활동을 읽을 때는 그 턴을 누가 시작했는지로 정한다. 운영자 상황 RFC(`a-keeper-reads-the-operator-situation-from-dashboard-devices` §3.6)와 같은 규칙이다. 확인된 사람의 턴은 그 사람이 읽을 수 있는 Keeper, 운영자 콘솔과 operator Keeper 의 자율 깨어남은 전부, 나머지는 거절이다.
- 맡기는 길. 단추는 Keeper 에게 보통 메시지를 보내고, 일정은 기존 `masc_schedule_create` 를 쓴다. 매시간 도는 일정은 같은 문장을 보내므로, 기간은 메시지가 아니라 「받은 시각 기준 지난 한 시간」으로 정한다.

## 6. 다른 길

| 길 | 좋은 점 | 나쁜 점 |
|---|---|---|
| 모델이 원장을 직접 읽고 요약 | 만들 것이 적다 | 숫자를 지어낸다. 같은 원장을 매번 다시 읽는다. 검증할 수 없다 |
| 화면이 읽어 온 행으로 계산 | 서버 변경이 없다 | 1.1 처럼 읽어 온 만큼만 센다 |
| 요약 문서 저장소와 전용 스케줄러 | 지난 요약을 모아 볼 수 있다 | 새 상태와 스케줄러가 생긴다. Keeper 대화·일정과 겹친다 |
| 이 RFC (센 사실 + 화면, 글은 다음 RFC) | 숫자는 정확하고 모두 링크로 간다 | 서버 읽기 하나와 모듈 하나를 새로 둔다. 글 정리는 늦게 온다 |

## 7. 열린 질문

1. provider 를 원장 행에 쓸지. 지금은 화면이 도구 이름 앞부분을 연결과 맞춰 붙이고, 연결을 떼면 옛 행은 이름표를 잃는다. 쓸 때 적으면 이 맞춤이 사라진다.
2. 「사람이 할 일」에 끝까지 가지 못한 턴도 넣을지. 지금은 기다리는 Ask·승인만 넣는다.
3. 운영 원장은 하루 파일이 크다(`lib/keeper_tool_call_log.mli:560-562`, 24시간 242MB 측정). 색인으로 고른 행만 다시 읽으므로 기간이 짧으면 작다. 「오늘」 같은 긴 기간에서 실제로 걸리는 시간은 단계 1 에서 잰다.
