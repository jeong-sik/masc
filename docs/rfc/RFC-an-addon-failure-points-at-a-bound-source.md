---
rfc: "an-addon-failure-points-at-a-bound-source"
title: "Add-on 관측이 실패하면 입력 선마다 받은 것을 남기고, 원인은 binding 의 입력 하나로 가리킨다"
status: Draft
created: 2026-12-07
updated: 2026-12-07
author: claude
supersedes: []
superseded_by: null
related: []
---

# RFC: Add-on 관측이 실패하면 입력 선마다 받은 것을 남기고, 원인은 binding 의 입력 하나로 가리킨다

## 0. 요약

- 소비자 Add-on 의 관측이 실패하면 기록은 `Worker_failed of string` 한 줄이다(`lib/lane_addon/lane_addon_runtime.ml:1796-1798`). 랙은 그 글을 모듈 옆에 적을 뿐, 어느 입력 선이 실패와 닿아 있는지 그리지 못한다.
- 1단계: 관측이 실패하면 호스트가 그때 source 마다 받은 것(완전·불완전·못 읽음)을 실패 기록에 남긴다. 누가 원인이라고 말하지 않아도 호스트가 이미 아는 사실이다.
- 2단계: 패키지가 실패 결과에 binding 의 `source_id` 를 원인으로 적으면, 호스트가 binding 을 parse 한 source 목록에서 찾아 받는다. 글 안에서 이름을 찾지 않는다.
- 랙은 두 사실을 선 위에 비춘다. 비추기만 한다. 재시도·기다림·일정·Gate 는 이것으로 정하지 않는다. `heal` 은 지금처럼 `Retry` 다.
- 지금은 이 길의 실패가 몇 번인지 셀 수 없다. 1단계가 셀 길을 만든다. 2단계는 1단계 측정에서 사례가 나온 뒤에만 한다.

## 1. 지금 볼 수 없는 것

생산자 P 와 소비자 C 가 같은 run 에 있고, C 의 binding 이 `source_id="upstream"`, `kind="lane_output"` 으로 P 를 읽는다고 하자(시험 fixture 의 모양과 같다, `test/test_lane_addon_composition.ml:138`).

1. P 의 관측이 실패한다. P 는 떠 있다.
2. C 가 깨어 source 를 읽는다. P 에 앞서 완료한 출력이 있으면 `producer_status` 는 `complete=false` 이고, P 의 실패 글이 `detail` 로 온다(`lane_addon_runtime.ml:777-789`, `:831-848`). 완료한 출력이 없으면 그 source 는 `unavailable` 이다.
3. C 의 패키지가 빈 입력으로는 답할 수 없어 `isError: true` 로 실패를 알린다.
4. 호스트는 그 글만 `Protocol_failed` 로 받고(`lib/lane_addon/lane_addon_worker_protocol.ml:251-252`), connection 에서 다시 글로 바꾼다(`lane_addon_runtime.ml:2136`).
5. C 의 기록은 `Worker_failed "<패키지 글>"` 이다. 랙은 C 의 램프를 `trouble` 로 켜고 그 글을 모듈 이유에 적는다(`dashboard/src/workspaces/runtime/addon-rack.ts:264-275`, `:297`, `:308`).
6. P → C 선은 `connected` 다. 선의 상태는 P 가 떠 있는지로만 정한다(`addon-rack.ts:330-347`).

화면을 보는 사람은 C 의 글을 읽고 P 를 직접 찾아가야 한다. 글에 `upstream` 이 들어 있어도 랙은 그것으로 선을 고를 수 없다. 그러면 글을 찾아 분기하게 되는데, 헌법이 막는다(`docs/constitution.xml` `forbidden#string_matching`).

이 길의 실패가 실제로 몇 번 있었는지는 지금 셀 수 없다.
- 관측 실패는 로그 줄을 쓰지 않는다(`lane_addon_runtime.ml:1796-1798`, `failed` 는 `:942-947`). 반면 worker 가 혼자 끝난 실패는 줄을 쓴다(`:1710-1712`).
- 기록은 다음 상태가 덮는다.
- detach 가 끝나면 원인이 남지 않는다. `Detached of release` 는 실패를 들지 않는다(`lib/lane_addon/lane_addon_lifecycle.mli:98-103`).
- 실패한 관측의 sources 배열은 저장되지 않는다. sources 를 저장하는 곳은 성공한 commit 뿐이다(`lane_addon_runtime.ml:1193-1196`).

마지막 항목은 헌법의 `failure_keeps_evidence`(실패는 증거를 남긴다)와도 어긋난다.

## 2. 지금 동작

### 2.1 관측 한 번

`lane_addon_runtime.ml:1771-1805` 가 한 번의 관측이다.

- `backend.acquire` 가 binding 의 source 를 모두 읽어 JSON 배열을 만든다(`:1776-1780`).
- `refresh_fingerprint` 가 같은 입력이면 건너뛴다(`:1782-1789`).
- `c.observe` 가 패키지에 binding 과 sources 를 보낸다(`:1792`).
- `commit_output` 이 출력과 sources 를 저장한다(`:1793`, `:1175-1227`).
- 넷 중 하나라도 `Error message` 면 `failed m e (Lifecycle.Worker_failed message)` 다(`:1796-1798`). 호스트 쪽 실패와 패키지 실패가 같은 갈래로 간다.

### 2.2 source 하나가 비면

- `Lane_addon_sources.acquire` 가 source 마다 capture 한다. 실패한 capture 는 `unavailable` 봉투가 된다: `complete=false`, `incarnation="unobserved"`, 이유 글(`lib/lane_addon/lane_addon_sources.ml:612-623`, `:254-255`).
- 합친 크기가 봉투 한도를 넘는 source 도 `unavailable` 이 된다(`:627-628`, `:643`).
- `lane_output` 은 읽었어도 생산자나 그 coverage 가 불완전하면 `complete=false` 다(`:596-598`).
- 호스트는 이 판단을 직접 한다. 하지만 결과는 JSON 으로만 나가고(`lane_addon_sources.mli:108-112`), 실패하면 버려진다.

### 2.3 패키지가 실패를 알리면

- `lane_observe` 가 `isError: true` 면 `structuredContent` 를 보지 않고 글만 `Protocol_failed` 로 받는다(`lane_addon_worker_protocol.ml:251-252`). 전송 실패도 같은 갈래다(`:249`, `:275-278`).
- connection 의 `observe` 는 오류를 글로 돌려준다(`lane_addon_runtime.ml:66`). container worker(`:2136`)와 native worker(`:2074-2079`) 둘 다 `error_to_string` 으로 접는다.

### 2.4 기록과 화면

- `heal` 이 재시도와 기다림을 정하는 한 곳이다. `Worker_failed _ -> Retry` 다(`lane_addon_lifecycle.ml:110-119`).
- 기록 파일의 `lifecycle` 은 typed 실패를 JSON 으로 싣는다(`lane_addon_runtime.ml:526-529`, `lane_addon_lifecycle.ml:171-185`).
- instance 응답도 이미 `lifecycle` 을 싣는다(`lane_addon_runtime.ml:629`). 대시보드 타입은 그것을 읽지 않고 `phase.message` 만 읽는다(`dashboard/src/workspaces/runtime/types.ts:636`, `:665`).
- `phase.message` 는 `Lifecycle.project` 가 실패를 글 하나로 접은 것이다(`lane_addon_lifecycle.ml:282-287`).
- 랙의 선은 `RackCable` 이다(`addon-rack.ts:109-127`). 선 하나는 소비자 모듈 id 와 `sourceId` 로 정해진다(`:349-368`).

## 3. 외부 사례

다른 하네스(비공개 저장소)가 비슷한 자리를 이미 쓴다. 빌드 세션이 고칠 수 없는 원인을 정해진 범위의 파일로 지목하면, 실행기가 그 파일이 실제로 있는지만 보고 받는다. 받은 뒤 수리 반복을 멈추고, 실행 끝에 그 파일을 사람에게 보인다.

하루 실행 31번에서 지목이 10건 나왔고, 그중 2건이 하네스 수정으로, 1건이 게이트 조사로 이어졌다. 받는 조건이 「파일이 있다」뿐이라서 어긋난 일도 있었다. 같은 증상에 실행마다 다른 파일을 짚었고, 짚은 파일과 실제로 고친 파일이 달랐고, 실패와 무관한 기능 요청도 같은 통로로 들어왔다. 상세와 근거는 운영자의 연구 노트(비공개)에 있다.

이 RFC 는 「원인을 가리키는 자리를 타입으로 두고, 닫힌 집합에서 찾아 받고, 사람이 고칠 곳에 비춘다」만 가져온다. 멈춤은 가져오지 않는다. 그리고 주장보다 호스트가 아는 사실을 먼저 둔다.

## 4. 제안

이름 옆에 「(제안)」이 붙은 타입과 함수는 아직 없다.

### 4.1 1단계: 호스트가 아는 사실

```ocaml
(* Lane_addon_types (제안). lifecycle 이 sources 를 참조하지 않게 여기 둔다.
   런타임의 [e.held](보류 중인 관측, lane_addon_runtime.ml:197)와 헷갈리지 않게 inflow 라 부른다. *)
type inflow = Inflow_complete | Inflow_incomplete | Inflow_unavailable

(* Lane_addon_sources (제안). acquire 의 결과가 된다. *)
type acquired = { sources : Yojson.Safe.t; inflow : (string * Lane_addon_types.inflow) list }

(* Lane_addon_lifecycle.failure 에 갈래 하나 (제안) *)
| Observation_failed of {
    detail : string;                                    (* 사람이 읽는 글. 지금 Worker_failed 의 글 *)
    inflow : (string * Lane_addon_types.inflow) list;   (* binding 의 source 마다 하나 *)
    named : string list;                                (* 2단계. 1단계에서는 늘 [] *)
    unbound : string list;                              (* 2단계. 1단계에서는 늘 [] *)
  }
```

- capture 함수 여섯이 JSON 대신 봉투 레코드를 돌려주고, `acquire` 가 한 곳에서 JSON 과 `inflow` 를 같이 만든다. `inflow` 의 id 는 `parse` 가 돌려준 source 의 `source_id` 그대로다(`lane_addon_sources.ml:136-146`). `validate` 가 binding 안에서 겹치지 않게 막는다(`:243-247`).
- `Observation_failed` 는 패키지의 `observe` 가 실패했을 때만 쓴다(`lane_addon_runtime.ml:1792`). 그때 패키지가 받은 입력이 바로 `inflow` 다.
- acquire·fingerprint·commit 의 실패(`:1776`, `:1783`, `:1793`)는 패키지가 입력을 보기 전이거나 본 뒤의 호스트 실패다. 지금처럼 `Worker_failed` 로 둔다. 여기에 `inflow` 를 붙이면 랙이 입력과 무관한 실패에 선을 표시한다.
- 그러려면 `:1775-1795` 의 `let*` 사슬이 어느 걸음에서 실패했는지 갈래로 돌려줘야 한다. 지금은 넷이 같은 `string` 이다.
- 같은 자리에서 구조화 로그 한 줄을 쓴다: instance, package, `inflow` 중 완전하지 않은 id. 이 줄은 측정용이다. 코드는 이 줄을 읽지 않는다. 고침은 typed 기록이고, 로그는 2단계를 할지 정하는 데만 쓴다.

### 4.2 2단계: 패키지의 지목

- 패키지는 `lane_observe` 실패 결과에 `structuredContent: {"cause": {"source_ids": ["upstream"]}}` 를 싣는다(제안 wire).
- `Lane_addon_worker_protocol.error` 에 `Package_failed of { text : string; named : string list }` 를 더한다(제안). `isError: true` 를 받으면 위 모양만 엄격하게 읽는다.
- connection 의 `observe` 오류를 글에서 `Host_failed of string | Package_failed of { text; named }`(제안)로 바꾼다. container 와 native 두 길 모두.

### 4.3 받는 규칙: parse

- 런타임의 한 함수(제안 `observation_failure ~binding ~detail ~inflow ~named`)만 `Observation_failed` 를 만든다.
- 그 함수는 `Lane_addon_sources.parse binding` 의 source 목록에서 각 이름을 찾는다. 있으면 `named`, 없으면 `unbound` 다. 버리지 않는다.
- 이것은 닫힌 집합에서 식별자를 찾는 일이다. `output_id` 를 패키지가 선언한 출력에서 찾는 것(`lane_addon_sources.ml:571`)과 같다. 글 안에서 낱말을 찾는 분기가 아니다.
- `source_id` 는 지금 `.mli` 에 없다(`lane_addon_sources.ml:145-146`). 이 함수를 위해 내보낸다(제안).

### 4.4 랙 선에 비추기

- `LaneAddonInstanceRow` 가 이미 오는 `lifecycle` 을 읽는다(제안). 실패 갈래의 `kind` 는 닫힌 합의 wire 이름이다. `decodeInput` 처럼 아는 이름만 받고(`addon-rack.ts:170-188`), 모르는 이름이면 표시하지 않는다.
- `cause` 가 `observation_failed` 면 그것을, 아니면 `first` 를 본다(`lane_addon_lifecycle.mli:75-79`).
- 그 모듈로 들어오는 선마다 `atFailure: null | { inflow; named }`(제안)를 붙인다. 짝은 `toModuleId` 와 `sourceId` 로 맞춘다.
  - `inflow` 가 완전하지 않으면 「실패 때 비어 있던 선」으로 그린다. 원인이라고 부르지 않는다.
  - `named` 에 든 선은 「패키지가 원인으로 지목한 선」으로 그린다.
  - `unbound` 는 선이 없으므로 모듈 글에 「binding 에 없는 입력 이름」으로 적는다.
- `joinOf` 가 정하는 선의 `state` 는 그대로 둔다(`addon-rack.ts:330-347`). 「이을 수 있나」와 「실패 때 무엇을 받았나」는 다른 사실이다.

## 5. 되면 안 되는 것

- Gate 가 아니다. `inflow` 나 `named` 때문에 attach·관측·action 을 거절하지 않는다.
- 재시도 규칙이 아니다. `heal (Observation_failed _) = Retry` 로 지금의 `Worker_failed` 와 같다(`lane_addon_lifecycle.ml:115`). 새 `condition`(`lane_addon_lifecycle.mli:106-111`)을 만들지 않는다. 생산자가 새 출력을 commit 하면 소비자를 깨우는 길은 이미 있다(`lane_addon_runtime.ml:849-852`).
- 일정 결정이 아니다. 과거 실패를 근거로 다음 관측을 미루거나 당기지 않는다.
- 평판이 아니다. 패키지별 지목 수를 세어 패키지를 판정하지 않는다.
- 글 분기가 아니다. 패키지의 실패 글에서 source 이름을 찾지 않는다. `structuredContent` 만 읽는다.
- authority 가 아니다. 기록 파일의 `lifecycle` 이 유일한 저장이고, 랙은 투영이다. 다른 저장소에 다시 쓰지 않는다.
- Keeper 지시가 아니다. Keeper 프롬프트에 규칙을 더하지 않는다. Keeper 는 inspect 로 읽을 수 있을 뿐이다.

## 6. 건드리는 길

| 층 | 지금 | 바뀌는 것 |
|---|---|---|
| producer(호스트 사실) | `Lane_addon_sources.acquire`(`lane_addon_sources.ml:608-646`) | `acquired` 를 돌려준다(1단계) |
| producer(패키지 지목) | `Lane_addon_worker_protocol.observe`(`lane_addon_worker_protocol.ml:230-283`), native `observe`(`lane_addon_native_worker.mli:65-66`) | `Package_failed`(2단계) |
| connection | `observe` 오류가 글(`lane_addon_runtime.ml:66`, `:2074-2079`, `:2136`) | 합타입(2단계) |
| 기록 | `failed m e (Worker_failed message)`(`lane_addon_runtime.ml:1796-1798`), `failed`(`:942-947`) | `Observation_failed`, 로그 한 줄(1단계) |
| 저장 | binding 파일의 `lifecycle`(`lane_addon_runtime.ml:526-529`), `failure_to_json`·`failure_of_json`(`lane_addon_lifecycle.ml:171-234`) | 새 `kind` 하나 |
| 소비(서버) | `Lifecycle.project`(`lane_addon_lifecycle.ml:282-287`), `status_coverage`(`lane_addon_runtime.ml:777-789`) | 그대로. `detail` 글이 지금 글과 같다 |
| 소비(대시보드) | `types.ts:636-665`, `moduleOf`·`cablesOf`(`addon-rack.ts:283-368`) | `lifecycle` 읽기, 선마다 `atFailure`(1단계 둘째 PR) |
| 부르는 곳 | instance 목록 응답(`lane_addon_runtime.ml:623-640`) → `rackOf`(`addon-rack.ts:370-416`) | 진입점 그대로 |

## 7. 다른 길

- **글 그대로 둔다.** 비용이 없다. 패키지가 글에 source 이름을 적을 수는 있다. 하지만 랙이 선을 고르려면 글을 찾아야 하고, 헌법이 막는다. 실패한 관측의 source 사실도 계속 사라진다.
- **따로 사건으로 낸다.** `Lane_addon_resource_events` 처럼 이벤트 버스에 낸다(`lib/lane_addon/lane_addon_resource_events.mli:1-14`). detach 뒤에도 남는 장점이 있다. 하지만 읽는 곳이 둘이 되고, 랙이 instance 와 seq 로 사건을 다시 이어야 한다. 실패 기록은 이미 저장되고 응답에 실려 있다. 이 RFC 는 기록 쪽을 고른다. detach 뒤 이력은 §9 에 남긴다.
- **패키지 선언에 적는다.** manifest 에 「이 source 가 비면 실패한다」를 적는다. 정적이라 이번 실패가 어느 선 때문인지 말하지 못한다. 의존은 호스트가 이미 안다(`lane_addon_sources.ml:239-242`). 선언이 생기면 「선언한 source 가 비면 관측하지 않는다」는 Gate 로 자라기 쉽다.
- **호스트가 원인을 추론한다.** 「비어 있던 선이 원인이다」로 부른다. 같이 일어났다는 것이지 원인이라는 증거가 아니다. 그래서 1단계는 「실패 때 비어 있던 선」이라고만 부른다.

## 8. hard cut 판단

- `Worker_failed of string` 은 남는다. 시작·slot·native 쪽의 다른 생산자가 계속 쓴다(`lane_addon_slot.ml:64`, `:120`, `:140-142`, `lane_addon_worker.ml:52`, `lane_addon_runtime.ml:1684`, `:1710`, `:1810`, `:1901-1917`, `:1962-1964`).
- 관측 자리 하나만 `Observation_failed` 로 바뀐다. 옛 기록의 `worker_failed` 는 그대로 읽힌다.
- `failure_of_json` 은 새 `kind` 도 다른 갈래처럼 정해진 필드만 받는다(`lane_addon_lifecycle.ml:214-234`). 호환 reader 를 만들지 않는다. Fresh state 는 필요 없다.

## 9. 정할 것

1. 2단계를 할지. §10 의 측정 뒤에 정한다.
2. `named`·`inflow` 의 id 를 끝까지 private 타입(제안 `bound_id`)으로 들지, 기록 안에서는 `string` 으로 두고 만드는 함수 하나로 지킬지. 이 RFC 는 뒤쪽을 제안한다.
3. `structuredContent` 가 틀린 모양일 때. 지목 없음으로 접지 않으려면 `unreadable` 같은 표시가 하나 더 필요하다.
4. detach 뒤 실패가 사라지는 것(`lane_addon_lifecycle.mli:98-103`)을 같이 다룰지. 측정은 로그 줄로 하므로 이 RFC 에서는 다루지 않기를 제안한다.
5. A → B → C 사슬에서 각 지목을 이어 「처음 원인」까지 그릴지. 잇는 것은 추론이 되므로 선마다만 그리기를 제안한다.
6. 지목된 선의 생산자 모듈에도 표시할지. 선에만 두기를 제안한다.

## 10. 성공의 잣대

- 1단계 동작: scratch 서버에서 P → C 를 잇고 P 의 관측을 실패시킨다. C 의 패키지가 빈 입력에 실패하면, 랙의 P → C 선이 「실패 때 비어 있던 선」으로 보인다. 증거는 브라우저 스크린샷과 시험 run 을 PR 본문에 둔다.
- 1단계 측정: 설치 뒤 14일 동안 `Observation_failed` 로그 줄 수와, 그중 완전하지 않은 source 가 있는 줄 수를 센다.
- 2단계 판단: 둘째 수가 0 이면 2단계를 하지 않고, 이 RFC 를 1단계로 닫는다.
- 2단계 동작: 패키지가 binding 에 있는 id 를 지목하면 지목 표시가 그 선에만 붙는다. 없는 id 를 지목하면 지목 표시가 어느 선에도 붙지 않고 모듈 글에 남는다. 두 경우 모두 `heal` 결과는 `Retry` 다.

## 11. 단계와 시험

Native Stack 으로 쌓는다.

1. 1단계 OCaml: `inflow`, `acquired`, `Observation_failed` 와 JSON, 로그 한 줄. 시험은 `test/test_lane_addon_composition.ml` 의 생산자·소비자 fixture(`:42`, `:138`)에서 생산자 실패 → 소비자 실패 → `inflow` 에 `upstream` 이 불완전으로 남는지 본다.
2. 1단계 대시보드: `lifecycle` 읽기와 선마다 `atFailure`. 시험은 `addon-rack.test.ts` 에서 랙 모델이 맞는 선에 표시를 붙이는지 본다. 문구와 배치는 보지 않는다.
3. (2단계) 프로토콜 `Package_failed`, connection 합타입, `named`·`unbound`. 시험은 같은 fixture 에서 있는 id 와 없는 id 를 지목한다.
4. (2단계) 랙의 지목 표시와 패키지 작성자 안내.

## 12. 범위 밖

- 선언 쪽 `Lane_addon_application.activity` 의 `Worker_failed of string`(`lib/lane_addon/lane_addon_application.mli:4`).
- action 실패와 시작 실패.
- 하류가 보는 `producer_status.detail` 글(`lane_addon_runtime.ml:787`).
- 성공한 출력의 `coverage.source_id`(`lib/lane_addon/lane_addon_types.mli:20-26`). 패키지가 이미 source 를 이름으로 적지만, binding 과 견주지 않는다(`lane_addon_runtime.ml:1114-1118` 은 행만 바꾼다). 같은 parse 를 걸지는 따로 정한다.
