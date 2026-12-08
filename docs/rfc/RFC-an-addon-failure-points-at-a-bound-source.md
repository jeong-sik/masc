---
rfc: "an-addon-failure-points-at-a-bound-source"
title: "Add-on 관측이 실패하면 입력 선마다 받은 것을 남기고, 원인은 binding 의 입력 하나로 가리킨다"
status: Draft
created: 2026-12-07
updated: 2026-12-08
author: claude
supersedes: []
superseded_by: null
related: ["a-patch-cable-connects-named-jacks-across-modules", "lane-patch-feedback"]
---

# RFC: Add-on 관측이 실패하면 입력 선마다 받은 것을 남기고, 원인은 binding 의 입력 하나로 가리킨다

## 0. 요약

- 소비자 Add-on 의 관측이 실패하면 기록은 `Worker_failed of string` 한 줄이다(`lib/lane_addon/lane_addon_runtime.ml:1796-1798`). 랙은 그 글을 모듈 옆에 적을 뿐, 어느 입력 선이 실패와 닿아 있는지 그리지 못한다.
- 1단계: 패키지가 스스로 실패를 알린 경우와 호스트 쪽 실패를 나눈다. 패키지 실패면, 그때 패키지가 받은 sources 에서 입력마다의 상태를 읽어 typed 실패 기록에 요약해 남긴다. 누가 원인이라고 말하지 않아도 호스트가 아는 사실이다.
- 2단계: 패키지가 실패 결과에 `source_id` 를 원인으로 적으면, binding 을 parse 한 source 목록에서 찾아 받는다. 글 안에서 이름을 찾지 않는다. 기록 모양은 1단계에서 정해 두고 2단계는 값만 채운다.
- 랙은 두 사실을 입력 선 위에 비춘다. 비추기만 한다. 재시도·기다림·일정·Gate 는 이것으로 정하지 않는다. `heal` 은 지금처럼 `Retry` 다.
- 지금은 이 길의 실패가 몇 번인지 셀 수 없다. 1단계가 셀 길을 만든다. 2단계는 1단계 측정에서 사례가 나온 뒤에만 한다.

## 1. 지금 볼 수 없는 것

생산자 P 와 소비자 C 가 같은 run 에 있고, C 의 binding 이 `source_id="upstream"`, `kind="lane_output"` 으로 P 를 읽는다고 하자(시험 fixture 의 모양과 같다, `test/test_lane_addon_composition.ml:138`).

1. P 의 관측이 실패한다. P 의 worker 는 계속 돈다.
2. C 가 깨어 source 를 읽는다. P 에 앞서 완료한 출력이 있으면 그 행이 오고 `producer_status` 는 `complete=false`, P 의 실패 글이 `detail` 이다(`lane_addon_runtime.ml:777-789`, `:831-848`). 완료한 출력이 없으면 그 source 는 `unavailable` 이다.
3. C 의 패키지가 그 입력으로는 답할 수 없어 `isError: true` 로 실패를 알린다.
4. 호스트는 그 글만 `Protocol_failed` 로 받고(`lib/lane_addon/lane_addon_worker_protocol.ml:251-252`), connection 에서 다시 글로 바꾼다(`lane_addon_runtime.ml:2136`).
5. C 의 기록은 `Worker_failed "<패키지 글>"` 이다. 랙은 C 의 램프를 `trouble` 로 켜고 그 글을 모듈 이유에 적는다(`dashboard/src/workspaces/runtime/addon-rack.ts:264-275`, `:297`, `:308`).
6. P → C 선은 `connected` 다. 선의 상태는 생산자가 없는지, 여럿인지, visibility 와 run 이 맞는지, 떠 있는지로 정한다(`addon-rack.ts:330-347`). 생산자의 관측이 실패했는지는 보지 않는다.

화면을 보는 사람은 C 의 글을 읽고 P 를 직접 찾아가야 한다. 글에 `upstream` 이 들어 있어도 랙은 그것으로 선을 고를 수 없다. 고르려면 글을 찾아 분기해야 하는데, 헌법이 막는다(`docs/constitution.xml` `forbidden#string_matching`).

이 길의 실패가 실제로 몇 번 있었는지는 지금 셀 수 없다.

- 관측 실패는 로그 줄을 쓰지 않는다(`lane_addon_runtime.ml:1796-1798`, `failed` 는 `:942-947`). 반면 worker 가 혼자 끝난 실패는 줄을 쓴다(`:1710-1712`).
- 기록은 다음 상태가 덮는다. 다음 관측이 시작되면 `Failed` 가 `Observing` 으로 바뀐다(`:1656-1659`).
- detach 가 끝나면 원인이 남지 않는다. `Detached of release` 는 실패를 들지 않는다(`lib/lane_addon/lane_addon_lifecycle.mli:98-103`).
- sources 를 저장하는 곳은 `commit_output` 의 쓰기 하나다(`lane_addon_runtime.ml:1193-1196`). 패키지 `observe` 가 실패하면 그 자리에 가지 않는다.

## 2. 지금 동작

### 2.1 관측 한 번

`lane_addon_runtime.ml:1771-1805` 가 한 번의 관측이다.

- `backend.acquire` 가 binding 의 source 를 모두 읽어 JSON 배열을 만든다(`:1776-1780`).
- `refresh_fingerprint` 가 같은 입력이면 건너뛴다(`:1782-1789`).
- `c.observe` 가 패키지에 binding 과 sources 를 보낸다(`:1792`).
- `commit_output` 이 출력과 sources 를 저장한다(`:1793`, `:1175-1227`).
- 넷 중 하나라도 `Error message` 면 `failed m e (Lifecycle.Worker_failed message)` 다(`:1796-1798`). 호스트 쪽 실패와 패키지 실패가 같은 갈래로 간다.

### 2.2 source 하나가 비거나 덜 차면

- 실패한 capture 는 `unavailable` 봉투가 된다: `complete=false`, 관측 없음, 이유 글(`lib/lane_addon/lane_addon_sources.ml:612-623`, `:254-255`). 합친 크기가 한도를 넘는 source 도 같다(`:627-628`, `:643`).
- `lane_output` 은 생산자 상태나 coverage 가 불완전하면 `complete=false` 다(`:596-598`). 생산자가 그냥 새 관측 중(`Observing`)이어도 `complete=false` 다(`lane_addon_runtime.ml:780-786`). 그러니 「불완전」은 「생산자가 실패했다」가 아니다.
- 이 JSON 이 패키지가 받는 그대로다. 생산자 상태는 `coverage` 의 `complete` 와 글로만 실린다(`lane_addon_sources.ml:602`).

### 2.3 패키지가 실패를 알리면

- `lane_observe` 가 `isError: true` 면 `structuredContent` 를 보지 않고 글만 `Protocol_failed` 로 받는다(`lane_addon_worker_protocol.ml:251-252`). 전송 실패도 같은 갈래다(`:249`, `:275-278`).
- container 쪽은 `Lane_addon_worker.protocol_result` 가 같은 이름의 갈래로 옮긴다(`lib/lane_addon/lane_addon_worker.ml:72-76`). native 쪽은 protocol 오류를 `Protocol` 로 감싼다(`lib/lane_addon/lane_addon_native_worker.mli:14`).
- connection 의 `observe` 는 둘 다 글로 접는다(`lane_addon_runtime.ml:66`, `:2136`, `:2074-2079`). native 의 browser snapshot 갈래는 `lane_observe` 를 부르지 않고 호스트가 직접 관측을 만든다(`:2075-2077`).

### 2.4 기록과 화면

- `heal` 이 재시도와 기다림을 정하는 한 곳이다. `Worker_failed _ -> Retry` 다(`lane_addon_lifecycle.ml:110-119`).
- 기록 파일의 `lifecycle` 은 typed 실패를 JSON 으로 싣는다(`lane_addon_runtime.ml:526-529`, `lane_addon_lifecycle.ml:171-185`). 다시 읽을 때 `failure_of_json` 은 정해진 키만 받는다(`lane_addon_lifecycle.ml:214-234`, 읽는 곳 `lane_addon_runtime.ml:3049`, `:3358`).
- instance 응답도 `lifecycle` 을 싣는다(`lane_addon_runtime.ml:629`). 대시보드 타입은 그것을 읽지 않고 `phase.message` 만 읽는다(`dashboard/src/workspaces/runtime/types.ts:636`, `:665`). 그 글은 `Lifecycle.project` 가 접은 것이다(`lane_addon_lifecycle.ml:282-287`).
- 랙의 선은 `RackCable` 이다(`addon-rack.ts:109-127`). 입력 선은 `lane_output`·`source` 이고, `record` 선이 따로 있다(`:349-368`).

## 3. 외부 사례

다른 하네스(비공개 저장소)가 비슷한 자리를 이미 쓴다. 빌드 세션이 고칠 수 없는 원인을 정해진 범위의 파일로 지목하면, 실행기가 그 파일이 실제로 있는지만 보고 받는다. 받은 뒤 수리 반복을 멈추고, 실행 끝에 그 파일을 사람에게 보인다.

하루 실행 31번에서 지목이 10건 나왔고, 그중 2건이 하네스 수정으로, 1건이 게이트 조사로 이어졌다. 받는 조건이 「파일이 있다」뿐이라서 어긋난 일도 있었다. 같은 증상에 실행마다 다른 파일을 짚었고, 짚은 파일과 실제로 고친 파일이 달랐고, 실패와 무관한 기능 요청도 같은 통로로 들어왔다. 상세와 근거는 운영자의 연구 노트(비공개)에 있다.

이 RFC 는 「원인을 가리키는 자리를 타입으로 두고, 닫힌 집합에서 찾아 받고, 사람이 고칠 곳에 비춘다」만 가져온다. 멈춤은 가져오지 않는다. 그리고 주장보다 호스트가 아는 사실을 먼저 둔다.

## 4. 제안

이름 옆에 「(제안)」이 붙은 타입·함수·필드는 아직 없다.

### 4.1 1단계: 패키지 실패를 나누고, 받은 입력을 요약한다

**패키지 실패와 호스트 실패를 나눈다.**

- `Lane_addon_worker_protocol.error` 에 `Package_failed of { text : string; claim : raw_claim }`(제안)를 더한다. 명시적인 `isError: true` 만 이 갈래다. 1단계에서 `claim` 은 늘 `No_claim` 이다.
- container 는 `Lane_addon_worker.error` 에 같은 갈래를 더하고 `protocol_result` 와 `start_failure`(`lane_addon_worker.ml:45-55`)가 받는다. native 는 `Protocol` 로 감싸므로 바꿀 곳이 없다.
- connection 의 `observe` 오류를 `Host_failed of string | Package_failed of { text; claim }`(제안)로 바꾼다.
- 전송 실패, `Invalid_observation`, `Stopped`, browser snapshot 갈래의 오류, acquire·fingerprint·commit 실패는 `Host_failed` 다. 지금처럼 `Worker_failed` 로 남는다. 패키지가 입력을 보고 실패했다는 근거가 없으니 입력 요약을 붙이지 않는다.

**받은 입력을 요약한다.**

```ocaml
(* Lane_addon_types (제안). lifecycle 이 sources 를 참조하지 않게 여기 둔다. *)
type inflow =
  | Inflow_complete         (* complete=true *)
  | Inflow_partial          (* 관측은 왔고 complete=false. 생산자의 새 관측 중도 여기다 *)
  | Inflow_producer_failed  (* lane_output 이고 생산자의 phase 가 Failed 다 *)
  | Inflow_unavailable      (* 관측이 하나도 오지 않았다 *)
type raw_claim = No_claim | Names of string list | Unreadable_claim

(* Lane_addon_sources (제안). 패키지가 받은 JSON 을 엄격하게 읽는다. *)
val inflow : source list -> Yojson.Safe.t -> ((string * Lane_addon_types.inflow) list, string) result
```

- `inflow` 는 `refresh_fingerprint` 처럼 binding 순서와 길이가 같은 배열만 받는다(`lane_addon_sources.ml:232-238`). 그 JSON 이 패키지가 실제로 받은 입력이기 때문이다.
- `acquire` 의 결과 타입은 바꾸지 않는다. 바꾸면 공개 backend 타입(`lane_addon_runtime.mli:808-812`, `lane_addon_runtime.ml:90`, `:6130`)과 시험 stand-in 13개 파일의 15곳을 같이 고쳐야 한다.
- 「생산자가 실패 중」은 글이 아니라 타입으로 판단한다. `lane_output` 관측에 `producer_phase`(제안)를 `producer_status` 옆에 싣는다(`lane_addon_sources.ml:602`). 값은 `resolve_lane_output` 이 아는 `phase_of e` 다(`lane_addon_runtime.ml:843-846`). 이를 위해 `Lane_addon_sources.lane_output` 레코드(`lane_addon_sources.mli:65-75`)에 필드를 더한다. 만드는 곳은 `lane_addon_runtime.ml:843` 과 `test/test_lane_addon_worker.ml:2122` 둘이다. 읽기는 `Lane_addon_types.phase_of_json`(`lane_addon_types.mli:182`)이다.

**기록한다.**

```ocaml
(* Lane_addon_lifecycle (제안) *)
type claim = No_claim | Names of { bound : string list; unbound : string list } | Unreadable_claim
type observation_failure = private {
  detail : string;                                    (* 사람이 읽는 글. 지금 Worker_failed 의 글 *)
  inflow : (string * Lane_addon_types.inflow) list;   (* binding 의 source 마다 하나 *)
  claim : claim;                                      (* 1단계에서는 늘 No_claim *)
}
val observation_failure :
  source_ids:string list -> detail:string ->
  inflow:(string * Lane_addon_types.inflow) list -> Lane_addon_types.raw_claim -> observation_failure
(* failure 에 갈래 하나 *)
| Observation_failed of observation_failure
```

- 런타임은 `Package_failed` 를 받았을 때만 `Observation_failed` 를 쓴다.
- 같은 자리에서 구조화 로그 한 줄을 쓴다. 담는 것은 instance, package, `observation_seq`, `Inflow_producer_failed`·`Inflow_unavailable` 인 id 다.
  - 이 줄은 측정용이고 코드는 읽지 않는다. 고침은 typed 기록이다.
  - 실패하는 동안 `observation_seq` 는 그대로다. seq 는 commit 이 durable 해질 때만 오른다(`lane_addon_runtime.ml:920-922`). 그래서 다시 깨어 다시 실패한 줄은 같은 `(instance, seq)` 로 묶이고, 에피소드 수를 셀 수 있다.
- 1단계는 sources 를 저장하지 않는다. 입력마다 네 값 중 하나만 남긴다.

### 4.2 2단계: 패키지의 지목

- 패키지는 `lane_observe` 실패 결과에 `structuredContent: {"cause": {"source_ids": ["upstream"]}}` 를 싣는다(제안 wire).
- protocol 이 이 모양만 엄격하게 읽어 `raw_claim` 을 채운다. 없으면 `No_claim`, 모양이 틀리면 `Unreadable_claim` 이다.
- 기록 모양은 1단계와 같다. 2단계는 `claim` 값만 채운다.

### 4.3 받는 규칙: parse

- `observation_failure` 는 `source_ids` 에 있는 이름을 `bound`, 없는 이름을 `unbound` 로 나눈다. 버리지 않는다. `source_ids` 는 `Lane_addon_sources.parse binding` 의 결과에서 얻는다. `source_id` 는 지금 `.mli` 에 없으니 내보낸다(`lane_addon_sources.ml:145-146`, 제안).
- 이것은 binding 마다 정해진 짧은 목록에서 식별자를 찾는 일이다. `output_id` 를 패키지가 선언한 출력에서 찾는 것(`lane_addon_sources.ml:571`)과 같다. 글 안에서 낱말을 찾는 분기가 아니다.
- 레코드가 `private` 라서 쓸 때는 이 함수만 값을 만든다. `failure_of_json` 은 같은 모듈 안에서 binding 없이 다시 만든다. 그래서 binding 파일을 읽는 런타임 쪽(`lifecycle_of_fields`, `lane_addon_runtime.ml:490-492`)이 같은 기록의 `binding` 으로 다시 확인한다(제안). `first` 와 `cause` 둘 다 본다.
  - `inflow` 의 id 목록이 binding 의 source id 목록과 개수·순서까지 같아야 한다.
  - `bound` 의 이름은 모두 그 목록에 있어야 하고, `unbound` 의 이름은 없어야 한다.
- 맞지 않으면 실패 갈래만 버리지 않고 기록 전체를 거절한다. 지금 `lifecycle` 모양이 틀린 기록과 같이 `Record_invalid` 가 된다(`parse_retained_binding`). detach 되지 않은 기록이면 운영자가 고칠 때까지 그 선언이 막힌다(`blocking_faults`). instance 의 `binding` 은 바뀌지 않고 값은 위 함수만 만들므로, 어긋남은 파일을 손으로 고쳤거나 깨진 경우다.

### 4.4 랙 선에 비추기

- `LaneAddonInstanceRow` 가 이미 오는 `lifecycle` 을 읽는다(제안). 실패 갈래의 `kind` 는 닫힌 합의 wire 이름이다. `decodeInput` 처럼 아는 이름만 받고(`addon-rack.ts:170-188`), 모르는 이름이면 표시하지 않는다.
- `Failed` 이고 `cause` 가 `observation_failed` 일 때만 본다. `first` 는 보지 않는다. 다음 관측이 `Failed` 를 `Observing` 으로 바꾸므로(`lane_addon_runtime.ml:1656-1659`), `first` 에 남은 관측 실패는 다른 실패가 그 위에 얹혔을 때의 지난 사실이다. `Detaching` 도 표시하지 않는다.
- 그래서 다시 관측하는 동안에는 표시가 없다. 마지막 실패를 따로 저장하지 않는다. 다시 실패하면 다시 붙는다. 몇 번 실패했는지는 화면이 아니라 §4.1 의 로그 줄로 센다.
- 짝은 입력 선(`lane_output`·`source`)에서만 `toModuleId` 와 `sourceId` 로 맞춘다. `record` 선과는 맞추지 않는다. record 의 `source_id` 는 record 끼리만, source 의 `source_id` 는 source 끼리만 겹치지 않는다(`lib/lane_addon/lane_addon_records.ml:95-97`, `lane_addon_sources.ml:243-247`).
- 선마다 `atFailure: null | { inflow; bound }`(제안)를 붙인다.
  - `Inflow_unavailable` 이면 「실패 때 받지 못한 선」으로 그린다.
  - `Inflow_producer_failed` 이면 「실패 때 생산자도 실패 중이던 선」으로 그린다.
  - `Inflow_partial` 은 그리지 않는다. 생산자의 평범한 새 관측도 여기 들기 때문이다.
  - 셋 다 원인이라고 부르지 않는다.
  - `bound` 에 든 선은 「패키지가 원인으로 지목한 선」으로 그린다. `unbound` 와 `Unreadable_claim` 은 선이 없으니 모듈 글에 적는다.
- `joinOf` 가 정하는 선의 `state` 는 그대로 둔다(`addon-rack.ts:330-347`). 「이을 수 있나」와 「실패 때 무엇을 받았나」는 다른 사실이다.

### 4.5 패치베이 RFC 와의 관계

`RFC-a-patch-cable-connects-named-jacks-across-modules` 가 Add-on 을 `addon:<run_id>/<installation_id>` 모듈로, 입력을 이름 있는 `In` 잭으로 일반화하고, 대시보드 `Lanes` 패치베이를 Stage 5 에서 GraphQL `Query.patchbay` 로 그린다. 새 API 는 REST 가 아니라 GraphQL 로만 낸다(그 RFC §7.4).

- 기록(1단계 OCaml)은 그 RFC 와 겹치지 않는다. 실패 기록은 소비자 모듈 자신의 `lifecycle` 에 남고, 패치 파일이나 케이블 정의를 바꾸지 않는다.
- 투영(1단계 대시보드)은 그 RFC 의 Stage 5 보다 먼저 오면 지금의 instance 목록 응답(REST)에 기대게 된다. 그 RFC 가 REST 를 늘리지 않기로 정했으므로, 대시보드 단계는 `Query.patchbay` 가 생긴 뒤 그 케이블 상태에 `atFailure` 를 싣는 쪽으로 옮긴다(제안). 그 전에는 1단계 OCaml 의 로그 측정만 한다. 누가 보는지는 §4.6 이다.
- 이름: binding 의 `source_id` 가 그 RFC 에서 Add-on `In` 잭 이름이 되면, `bound` 는 잭 이름 목록에서 찾는다. 찾는 규칙(§4.3, 정해진 목록에서 식별자 찾기)은 그대로다.

### 4.6 누가 보는가

- 새 값(`inflow`, `claim`)은 소비자 instance 의 `lifecycle` 에만 실린다. 이 값을 읽는 규칙은 그 instance 를 읽는 규칙이다.
  - 목록 응답은 살아 있는 instance 를 `can_read access e.visibility` 로, 남은 기록을 `binding.read_visibility` 로 거른다(`snapshot`).
  - Observe·Detach 응답과 증거 얼리기도 같은 visibility 를 확인한 뒤에 기록을 준다(`require_visibility_for_caller`).
  - 선언 목록의 `reads_declaration` 은 쓰지 않는다. 선언의 `application` 은 운영자만 받고 실패 글만 싣는다(`configuration_application`).
- 얼린 증거는 instance 기록을 통째로 담는다(`Lane_addon_store.freeze`). 새 값도 담긴다. 그 증거를 나누는 것은 지금의 증거 규칙을 따른다.
- `Inflow_producer_failed` 는 생산자의 phase 를 말한다. 소비자를 읽는 사람은 모두 생산자도 읽을 수 있다.
  - `resolve_lane_output` 은 소비자 visibility 가 생산자 visibility 를 덮을 때만(`visibility_covers`) 생산자의 값을 준다. 덮는 경우는 소비자가 운영자 전용, 생산자가 shared, 같은 Keeper 전용의 셋이고, 셋 다 소비자 독자가 생산자 독자 안에 든다(`can_read`).
  - instance 의 visibility 는 바뀌지 않는다(`entry.visibility` 는 mutable 이 아니다).
  - visibility 때문에 거절된 입력은 관측이 없다. `Inflow_unavailable` 이고 생산자 상태를 담지 않는다.
- 로그 줄은 id 만 담고 실패 글은 담지 않는다. HTTP 로 서버 로그를 읽는 길은 `CanAdmin` 이다.
- `Query.patchbay` 로 비출 때는 그 query 의 `CanReadState` 만으로 `atFailure` 나 실패 글(`detail`, `claim`)을 싣지 않는다. 실패 글에는 패키지가 받은 입력의 내용이 들 수 있다. 호출자가 소비자 instance 를 `can_read` 할 때만 싣고, 아니면 `null` 이다. 대시보드 단계는 `Query.patchbay` 와 그 호출자별 거름이 main 에 들어온 뒤에 연다.

## 5. 되면 안 되는 것

- Gate 가 아니다. `inflow` 나 `claim` 때문에 attach·관측·action 을 거절하지 않는다.
- 재시도 규칙이 아니다. `heal (Observation_failed _) = Retry` 로 지금의 `Worker_failed` 와 같다(`lane_addon_lifecycle.ml:115`). 새 `condition`(`lane_addon_lifecycle.mli:106-111`)을 만들지 않는다. 생산자가 새 출력을 commit 하면 소비자를 깨우는 길은 이미 있다(`lane_addon_runtime.ml:849-852`).
- 일정 결정이 아니다. 과거 실패를 근거로 다음 관측을 미루거나 당기지 않는다.
- 평판이 아니다. 패키지별 지목 수를 세어 패키지를 판정하지 않는다.
- 글 분기가 아니다. 패키지의 실패 글이나 `producer_status.detail` 에서 이름이나 상태를 찾지 않는다.
- authority 가 아니다. 기록 파일의 `lifecycle` 이 유일한 저장이고, 랙은 투영이다.
- Keeper 지시가 아니다. Keeper 프롬프트에 규칙을 더하지 않는다.

## 6. 건드리는 길

| 층 | 지금 | 바뀌는 것 |
|---|---|---|
| 입력 생산 | `lane_output` 관측(`lane_addon_sources.ml:567-606`), `resolve_lane_output`(`lane_addon_runtime.ml:831-848`) | `producer_phase` 필드(1단계) |
| 입력 요약 | 없음. 비슷한 읽기는 `refresh_fingerprint`(`lane_addon_sources.ml:206-238`) | `Lane_addon_sources.inflow`(1단계) |
| 패키지 실패 | `Protocol.observe`(`lane_addon_worker_protocol.ml:230-283`), `Lane_addon_worker.protocol_result`·`start_failure`(`lane_addon_worker.ml:45-55`, `:72-76`), native `Protocol`(`lane_addon_native_worker.mli:14`) | `Package_failed`(1단계), `claim` 읽기(2단계) |
| connection | `observe` 오류가 글(`lane_addon_runtime.ml:66`, `:2074-2079`, `:2136`) | `Host_failed`·`Package_failed`(1단계) |
| 기록 | `failed m e (Worker_failed message)`(`lane_addon_runtime.ml:1796-1798`), `failed`(`:942-947`) | `Observation_failed`, 로그 한 줄(1단계) |
| 저장·다시 읽기 | `lifecycle` JSON(`lane_addon_runtime.ml:526-529`), `failure_to_json`·`failure_of_json`(`lane_addon_lifecycle.ml:171-234`), `lifecycle_of_fields`(`lane_addon_runtime.ml:490-492`, 읽는 곳 `:3049`, `:3358`) | 새 `kind`, 읽을 때 `inflow`·`bound` 확인(1단계) |
| 소비(서버) | `Lifecycle.project`(`lane_addon_lifecycle.ml:282-287`), `status_coverage`(`lane_addon_runtime.ml:777-789`) | 그대로. `detail` 글이 지금 글과 같다 |
| 소비(대시보드) | `types.ts:636-665`, `moduleOf`·`cablesOf`(`addon-rack.ts:283-368`) | `lifecycle` 읽기, 입력 선마다 `atFailure`(1단계 둘째 PR, §4.5 에 따라 `Query.patchbay` 뒤, 읽기 규칙 §4.6) |
| 부르는 곳 | instance 목록 응답(`lane_addon_runtime.ml:623-640`) → `rackOf`(`addon-rack.ts:370-416`) | 진입점 그대로 |

## 7. 다른 길

- **글 그대로 둔다.** 비용이 없다. 패키지가 글에 source 이름을 적을 수는 있다. 하지만 랙이 선을 고르려면 글을 찾아야 하고, 헌법이 막는다.
- **`acquire` 가 typed 요약을 같이 돌려준다.** 다시 읽지 않아도 된다. 대신 공개 backend 타입과 stand-in 15곳이 바뀌고, 패키지가 실제로 받은 JSON 과 요약이 갈라질 자리가 생긴다.
- **따로 사건으로 낸다.** `Lane_addon_resource_events` 처럼 이벤트 버스에 낸다(`lib/lane_addon/lane_addon_resource_events.mli:1-14`). detach 뒤에도 남는다. 하지만 읽는 곳이 둘이 되고, 랙이 instance 와 seq 로 사건을 다시 이어야 한다. 이 RFC 는 이미 저장되고 응답에 실린 기록 쪽을 고른다.
- **패키지 선언에 적는다.** manifest 에 「이 source 가 비면 실패한다」를 적는다. 정적이라 이번 실패가 어느 선 때문인지 말하지 못한다. 의존은 호스트가 이미 안다(`lane_addon_sources.ml:239-242`). 「선언한 source 가 비면 관측하지 않는다」는 Gate 로 자라기 쉽다.
- **호스트가 원인을 추론한다.** 같이 일어났다는 것은 원인의 증거가 아니다. 그래서 1단계는 「실패 때 받지 못한 선」처럼 사실로만 부른다.

## 8. hard cut 판단

- `Worker_failed of string` 은 남는다. 시작·slot·native 쪽의 다른 생산자가 계속 쓴다(`lane_addon_slot.ml:64`, `:120`, `:140-142`, `lane_addon_worker.ml:52`, `lane_addon_runtime.ml:1684`, `:1710`, `:1810`, `:1901-1917`, `:1962-1964`).
- 패키지 실패 자리 하나만 `Observation_failed` 로 바뀐다. 옛 기록의 `worker_failed` 는 그대로 읽힌다.
- `failure_of_json` 은 정해진 키만 받으므로, 기록 모양은 1단계에서 끝까지 정한다. `claim` 과 `Unreadable_claim` 을 1단계부터 둔다. 2단계는 값만 채우므로 1단계 기록이 계속 읽힌다.
- 호환 reader 를 만들지 않는다. Fresh state 는 필요 없다.
- 패키지가 받는 `lane_output` 관측에 `producer_phase` 키가 하나 는다. 저장소 안 패키지는 이 키를 거절하지 않는다(§9-2). 저장소 밖 패키지는 확인하지 못했다.
- 같은 입력을 건너뛰는 지문(`refresh_fingerprint`)은 이 키 때문에 더 자주 바뀌지 않는다. `producer_status` 의 `complete`·`detail` 이 이미 phase 마다 다르다(`status_coverage`).

## 9. 정할 것

「미룸」과 「제안」은 아직 결정이 아니다. 제안은 이 RFC 의 권고다.

1. (미룸) 2단계를 할지. §10 의 측정 뒤에 정한다.
2. (확인함) `lane_output` 관측의 모르는 키를 거절하는 저장소 안 패키지는 없다. `producer_status` 를 읽는 패키지는 `addons/` 아래 다섯이다(output-statistics, value-difference, frame-progress, fusion-report, fusion-compute). 확인한 방법과 결과는 PR #57844 본문에 있다. 1단계 PR 은 host 가 실제로 만드는 JSON 으로 다시 확인한다.
3. (제안) id 를 끝까지 private 타입(`bound_id`)으로 들지 않고, 지금처럼 `string` 과 private 레코드로 지킨다.
4. (제안) detach 뒤 실패가 사라지는 것(`lane_addon_lifecycle.mli:98-103`)은 이 RFC 에서 다루지 않는다. 측정은 로그 줄로 한다.
5. (제안) A → B → C 사슬의 지목을 이어 「처음 원인」을 그리지 않는다. 잇는 것은 추론이다. 선마다만 그린다.
6. (제안) 지목된 선의 생산자 모듈에는 표시하지 않고 선에만 둔다.

## 10. 성공의 잣대

- 1단계 동작: scratch 서버에서 P → C 를 잇는다. P 의 관측을 실패시키고, C 의 패키지가 그 입력에 `isError` 로 실패하게 한다. 그러면 랙의 P → C 선이 「실패 때 생산자도 실패 중이던 선」으로 보인다. P 가 평범하게 새 관측 중일 때는 표시가 없다. C 가 다시 관측을 시작하면 표시가 사라지고, 다시 실패하면 다시 붙는다. C 를 읽지 못하는 호출자의 응답에는 `atFailure` 가 없다. 증거는 브라우저 스크린샷과 시험 run 을 PR 본문에 둔다.
- 1단계 측정: 설치 뒤 14일 동안 로그 줄을 `(instance, observation_seq)` 로 묶어 에피소드 수를 센다. 그중 `Inflow_producer_failed` 나 `Inflow_unavailable` 이 있는 에피소드 수를 따로 센다.
- 2단계 판단: 둘째 수가 0 이면 2단계를 하지 않고, 이 RFC 를 1단계로 닫는다.
- 2단계 동작: 패키지가 binding 에 있는 id 를 지목하면 지목 표시가 그 선에만 붙는다. 없는 id 나 틀린 모양이면 지목 표시가 어느 선에도 붙지 않고 모듈 글에 남는다. 모든 경우 `heal` 결과는 `Retry` 다.

## 11. 단계와 시험

Native Stack 으로 쌓는다.

1. 1단계 OCaml
   - 바꾸는 것: `Package_failed`·`Host_failed`, `producer_phase`, `inflow`, `Observation_failed` 와 JSON·다시 읽기 확인, 로그 한 줄.
   - 시험 fixture 를 고친다. `test/test_lane_addon_composition.ml` 의 소비자 `observe` 는 지금 늘 `Ok` 다(`:79-81`). 패키지 실패를 돌려줄 수 있게 고친다.
   - 시험: 그 fixture(`:42`, `:138`)에서 생산자 실패 → 소비자 패키지 실패 → `inflow` 에 `upstream` 이 `Inflow_producer_failed` 로 남는지 본다. 생산자가 새 관측 중일 때는 `Inflow_partial` 인지도 본다. `inflow` 가 binding 과 어긋난 기록을 거절하는지도 본다.
2. 1단계 대시보드
   - 바꾸는 것: `lifecycle` 읽기와 입력 선마다 `atFailure`.
   - 시험: `addon-rack.test.ts` 에서 랙 모델이 맞는 입력 선에만 표시를 붙이고 `record` 선에는 붙이지 않는지 본다. 서버 쪽에서는 소비자를 읽지 못하는 호출자에게 `atFailure` 가 `null` 인지 본다. 문구와 배치는 보지 않는다.
3. (2단계) protocol 이 `structuredContent` 의 `cause` 를 읽는다. 시험은 같은 fixture 에서 있는 id, 없는 id, 틀린 모양을 지목한다.
4. (2단계) 랙의 지목 표시와 패키지 작성자 안내.

## 12. 범위 밖

- 선언 쪽 `Lane_addon_application.activity` 의 `Worker_failed of string`(`lib/lane_addon/lane_addon_application.mli:4`).
- action 실패와 시작 실패.
- `Invalid_observation`(패키지가 틀린 출력을 낸 경우). 패키지 탓이지만 입력을 보고 실패했다는 신호가 아니다.
- 하류가 보는 `producer_status.detail` 글(`lane_addon_runtime.ml:787`).
- 성공한 출력의 `coverage.source_id`(`lib/lane_addon/lane_addon_types.mli:20-26`). 패키지가 이미 source 를 이름으로 적지만, binding 과 견주지 않는다(`lane_addon_runtime.ml:1114-1118` 은 행만 바꾼다).
