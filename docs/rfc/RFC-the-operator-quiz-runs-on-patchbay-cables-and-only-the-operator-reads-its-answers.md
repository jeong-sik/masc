---
rfc: "the-operator-quiz-runs-on-patchbay-cables-and-only-the-operator-reads-its-answers"
title: "운영자 퀴즈는 Patchbay 케이블로 움직이고, 답과 정답은 운영자만 읽는다"
status: Draft
created: 2026-12-19
updated: 2026-12-19
author: vincent + claude
supersedes: []
superseded_by: null
related: ["operator-quiz-lane", "a-patch-cable-connects-named-jacks-across-modules", "an-add-on-act-runs-at-most-once-and-its-ledger-records-what-the-worker-did", "every-add-on-worker-runs-in-ocaml-and-calls-the-extracted-proofs", "a-patch-cable-runs-a-named-keeper-walk", "patchbay-stages-first-class-modules-across-bays"]
---

# RFC: 운영자 퀴즈는 Patchbay 케이블로 움직이고, 답과 정답은 운영자만 읽는다

## 0. 요약

- 운영자 퀴즈(`operator-quiz`)는 Patchbay 에 잭 하나(`out.quiz`)로만 닿는다. 기록·예약·출제·채점·질문은 선언, `runtime.toml`, Schedule 안에 고정돼 있다.
- 지금은 어느 Keeper 나 퀴즈 출력을 읽는다. 그 출력에 운영자의 답과 정답이 있다(§1.4).
- 이 RFC 는 먼저 읽기 범위를 고친다. 기록 권한을 가진 설치는 운영자만 읽는다. 이 규칙은 선언에 이미 있는 사실에서 나온다(§3.1).
- 그다음 네 묶음을 층으로 넣는다.
  - A 보이게: 출력을 lane 하나에 하나씩 일곱으로 나눈다. 카드에서 울리지 않는 잭을 지운다. 기록 권한과 `author`·`grade` slot 을 카드에 보인다. 「공부 책상」 템플릿을 싣는다.
  - B 알림: 퀴즈 질문이 대시보드 Inbox, 데스크톱 알림, Web Push 로 간다.
  - C 케이블로 움직이기: 케이블이 `compose` 를 보낸다. 시계 모듈이 예약을 맡는다. 케이블이 가리키는 기록을 재료로 읽는다. walk 나 Fusion 이 `author`·`grade` 를 채운다.
  - D 증명: 세션과 채점의 상태 기계를 Rocq 로 증명한다. 워커는 뽑은 함수를 부른다.
- `out.quiz` 는 지운다. 그 잭을 부르는 저장된 패치는 거절된다(§5).
- 새로 더하는 것과 그 자리. 각각 없으면 무엇을 못 하는지 §3 에 적는다.
  - 패키지 키 둘(`[world.actions] cabled`, `[world.outputs.*] record_free`), 바인딩 키 하나(`cabled_questions`), `runtime.toml` 키 하나(`patchbay`).
  - 바인딩 기록 칸 하나(`open_visibility`).
  - 예약 종류 하나(`masc.patchbay_clock`)와 모듈 하나(`clock:<id>`).
  - 잭 셋(`clock:<id>.out.tick`, `out.exact:<출력>`, `in.exact:<출력>`)과 포인터 종류 하나(`Exact_request_ref`).
  - 호스트 요청 하나(`read_ref`), 패치 거절 사유 하나(`Refused_addon_jack`), 대기 목록 하나(`Installation_questions`).

이 문서에서 쓰는 말이다.

| 말 | 뜻 |
|---|---|
| Patchbay | Lanes → Workflows 의 사건 배선. 모듈·잭·케이블 |
| Rack 계약 | RFC #60514 의 약속. 케이블이 보낸 동작은 워커에서 많아야 한 번 돌고, 장부는 워커가 한 일을 적는다 |
| Add-on 랙 | Lanes → Add-ons 의 데이터 배선 화면(`dashboard/src/workspaces/runtime/addon-rack.ts`) |
| 운영자 | Admin 자격으로 대시보드나 MCP 를 쓰는 사람. Lane 권한은 `Operator_configuration` 이다(`lib/mcp_server_eio_execute.ml:21~28`) |

## 1. 지금 모습

기준은 `origin/main` `399cad3b8f4` 다. 퀴즈 워커는 이미 OCaml 이다. `masc-addon-worker operator-quiz` 로 호스트에서 돈다(`addons/operator-quiz/lane.toml:2~7`). RFC #60623 의 5층이 끝난 상태다.

### 1.1 Patchbay 에 보이는 것

| 잭 | 어디서 오나 | 울리나 |
|---|---|---|
| `out.quiz` | lane 일곱을 묶은 출력 하나(`lane.toml:27~29`) | 고른 행이 바뀌면 울린다(`docs/guides/lane-output-ports.md:66~75`). 무엇이 바뀌었는지 케이블은 모른다 |
| `out.author`, `out.grade` | exact output 을 출력 목록에 더한다(`lib/graphql_patchbay.ml:1616~1621`) | 울리지 않는다. 호스트는 exact output 을 알리지 않는다(`:1611~1615`, `lib/patchbay/patchbay_jack_rings.ml:137~139`). 화면은 소리 없는 잭으로 그린다(`dashboard/src/workspaces/lanes/patchbay-rack.ts:1936~1939`) |
| `in.act:lane_act`, `out.action_completed:lane_act` | 동작 도구 이름을 동작 id 로 쓴다(`graphql_patchbay.ml:1623~1627`, `patchbay-rack.ts:4022~4044`) | 케이블 동작은 모두 거절된다. 아래 1.3 |
| `in.refresh` | webhook 패키지 말고 모두에 준다 | 울린다. 퀴즈는 로그를 다시 투영만 한다 |
| 기록 권한, 질문, 예약 | — | Patchbay 에 없다. 기록 권한은 Add-on 랙이 `record` 케이블로만 그린다(`addon-rack.ts:497~500`) |

### 1.2 워커와 선언에 고정된 것

- 기록 권한은 운영자 선언의 `binding.records` 다(`lane.toml:45~66`). 운영자가 쓴 TOML 만 가질 수 있다(`lib/lane_addon/lane_addon_runtime.ml:4436~4439`).
- `binding.sources` 는 늘 비어 있다(`lane.toml:38~40`). 워커가 다른 설치의 출력을 거절한다(`lib/operator_quiz/operator_quiz_flow.ml:43~48`).
- `author`·`grade` 는 `runtime.toml` 의 slot 만 채운다(`docs/guides/operator-quiz.md:87~102`). Keeper·walk·Fusion 은 못 채운다.
- 예약은 `masc_schedule_lane_act_create` 로 만든다. 예약 실행은 Patchbay 를 거치지 않는다(`lib/server/server_schedule_consumers.ml:759~818`). 그래서 `out.action_completed` 도 울리지 않는다. 완료 관찰자는 Patchbay 가 보낸 요청에만 움직인다(`lib/patchbay_runtime.ml:2630~2634`).
- 문제 수는 예약 본문의 `questions` 에만 있다. 패키지에 기본값이 없다(`docs/guides/operator-quiz.md:115`).
- 질문은 호스트 요청 `ask` 로 낸다. 본문에 정답과 출처가 없다(`lib/operator_quiz/operator_quiz_bodies.mli:62~64`).
- 호스트 요청 종류는 닫힌 집합이다(`lib/lane_addon/lane_addon_host_request.mli:8~31`). 케이블이 가리키는 기록을 읽는 요청은 없다.

### 1.3 어긋나는 곳

1. Patchbay 는 받을 수 없는 동작 잭을 내민다.
   - 케이블 RFC 는 `in.act:<action_id>` 의 값이 본문 `action_id` 라고 적는다(`docs/rfc/RFC-a-patch-cable-connects-named-jacks-across-modules.md:108`).
   - 케이블 본문은 `{action_id, refs, subject_key, source_event_id, patch_id, cable_id}` 다(`lib/patchbay_addon/patchbay_addon_chain.ml:711~735`).
   - Lane 은 이 본문을 워커가 알린 스키마로 본다(`lib/lane_addon/lane_addon_runtime.ml:5326~5333`).
   - 퀴즈 스키마는 `kind` 가 정해진 `oneOf` 다(`lib/operator_quiz_worker/operator_quiz_worker_tools.ml:23~36`). 케이블 본문은 늘 거절된다.
   - trpg-table 은 `CABLED` 갈래로 `resolve` 하나를 받는다(`addons/trpg-table/schemas.py:98~110`). camera 는 `cable_action` 을 둔다(`lib/camera_worker/camera_worker.ml:20~29`). 그런데 Patchbay 는 두 패키지에도 도구 이름을 잭으로 내민다.
2. exact output 이 출력 잭 목록에 있다. 같은 파일이 그 출력은 알리지 않는다고 적는다(`graphql_patchbay.ml:1607~1610`).
3. 안내서는 질문이 Approvals 에 나온다고 적는다(`docs/guides/operator-quiz.md:3`, `:14`).
   - 대시보드 Inbox 의 목록은 `approvals|asks|gate|planning|verification` 이다(`dashboard/src/shell/shell-state.ts:1086`). Add-on 질문이 없다.
   - 대시보드에서는 Lanes → Add-ons 의 「열린 Add-on 질문」에만 나온다(`dashboard/src/workspaces/runtime/addons-tab.ts:1614`).
   - TUI 는 Add-on 질문 창을 따로 연다(`lib/masc_tui/store/update_action_modals.ml:434~435`).
   - 데스크톱 알림과 Web Push 를 내는 대기 목록도 Add-on 질문을 빼놓는다(`lib/server/server_operator_waiting.ml:244`).
4. 퀴즈 워커는 act 답 문자열을 손으로 적는다(`lib/operator_quiz_worker/operator_quiz_worker_state.ml:102`, `:111`). RFC #60623 은 act 워커가 호스트와 같은 코덱(`Lane_action_wire`)을 쓴다고 적는다.

### 1.4 누가 퀴즈를 읽나

- 설치의 읽기 범위는 `Shared`, `Operator_only`, `Keeper_only` 셋이다(`lane_addon_runtime.ml:158`).
- 바인딩의 범위는 `Shared` 에서 시작해 `sources` 만 좁힌다(`:3993~4014`). 퀴즈는 `sources` 가 비었으니 `Shared` 다.
- 선언에서 범위를 좁히는 것은 `shared_storage` 와 webhook 주인뿐이다(`:4029~4042`). 기록 권한은 범위를 좁히지 않는다.
- `Shared` 는 누구나 읽는다(`:425~426`). Keeper 자격의 Lane 권한은 `Keeper <이름>` 이다(`lib/mcp_server_eio_execute.ml:24~27`).
- 그래서 어느 Keeper 나 `masc_lane_slice` 로 이것을 읽는다.
  - `quiz/questions` 의 운영자 답(`response`), 정답(`key`), 출처 인용문(`lane.toml:103~105`).
  - `quiz/review` 의 같은 칸(`lane.toml:82~85`).
  - `quiz/topics` 의 `open_debt_items[].sources` 인용문(`lib/operator_quiz/operator_quiz_rows.ml:174~175`).
- 인용문은 기록 권한으로 읽은 글의 바이트다. `internal`·`direct` 글일 수 있다(`lane.toml:52~57`).
- 아직 못 맞힌 항목은 다시 나온다. 퀴즈 코드는 인용문이 답을 알려 줄 수 있다고 적는다(`lib/operator_quiz/operator_quiz_projection.mli:45~47`). 그래서 `topics` 의 인용문은 다음 질문의 답이다.
- 질문 목록도 그렇다. `/api/v1/lane-addons/asks` 는 `Read_auth` 다(`lib/server/server_routes_http_routes_lane_addons.ml:1125`). `Read_auth` 는 읽을 수 있는 모든 역할이 가진 `CanReadState` 다(`lib/auth_gate.ml:155~160`). 답은 질문 행의 `resolution` 에 있다(`:926~942`). 이 길은 읽는 사람을 가리지 않는다.
- Keeper 가 이미 읽은 것은 되돌릴 수 없다.

## 2. 목표와 하지 않는 것

목표.

- 퀴즈의 답·정답·인용문은 운영자만 읽는다. 답이 없는 출력(`scorecard`, `topics`)은 따로 연다.
- 퀴즈의 입력과 출력이 Patchbay 의 잭으로 보인다. 울리지 않는 잭은 없다.
- 케이블 하나로 출제를 시키고, 시계로 예약하고, 재료를 넣고, 채점을 walk·Fusion 에 맡긴다.
- 케이블이 보낸 출제도 Rack 계약 안에 있다.
- 퀴즈 질문은 다른 운영자 질문처럼 운영자를 찾아간다.
- 세션·채점 규칙을 Rocq 로 증명하고, 워커는 그 함수를 부른다.

하지 않는 것.

- Slack 으로 답하기. 답은 운영자 신원으로 와야 하고, Keeper 가 대신 답할 수 없다. 설계가 따로 필요하다.
- `masc_schedule_lane_act_create` 를 지우기. `export` 처럼 케이블로 못 보내는 동작이 이 예약을 쓴다.
- `binding.sources` 열기. 퀴즈는 다른 설치의 출력을 읽지 않는다. 재료는 C3 의 케이블 길로 넣는다.
- 옛 구독(`Lane_addon_subscription`) 정리. 케이블 RFC 의 일이다.
- 문제 품질 판정. 증명은 규칙만 본다.
- 이미 Keeper 가 읽은 답을 되돌리기.

## 3. 설계

### 3.1 읽기 범위

#### V1. 기록 권한을 가진 설치는 운영자만 읽는다

규칙: 선언의 바인딩에 기록 권한이 하나라도 있으면 설치의 범위는 `Operator_only` 다. `installation_visibility`(`lane_addon_runtime.ml:4029~4042`)에서 `shared_storage` 와 같은 갈래로 정한다.

이 사실을 고른 까닭.

- 코드가 이미 같은 이유로 `shared_storage` 를 좁힌다. 주석은 「워커는 읽은 것을 관찰·상태·출력에 넣을 수 있다. 첫 권한 전에도 설치 전체를 닫아 둔다」고 적는다(`:4030~4031`). 기록 권한도 워커가 읽는 비공개 입력이다.
- 기록 권한은 Board `internal`·`direct` 글과 저장소 파일을 읽게 한다(`lane.toml:52~57`). 퀴즈는 그 글을 인용해 행에 넣는다.
- `binding.records` 를 스키마에 둔 패키지는 operator-quiz 하나다(`addons/*/lane.toml` 검색). 다른 설치의 범위는 바뀌지 않는다.
- 퀴즈 스키마는 기록 권한을 하나 이상 요구한다(`lane.toml:47`). 그래서 퀴즈는 늘 `Operator_only` 다.

다른 사실을 고르지 않은 까닭.

- `[world.asks] operator = true` 는 trpg-table 도 선언한다(`addons/trpg-table/lane.toml:26~27`). 파티 Keeper 는 내보낸 도구로 테이블을 읽고, 그 도구는 설치를 읽을 수 있어야 부른다(`lane_addon_runtime.ml:2603`). 질문으로 좁히면 파티가 끊긴다.
- 새 선언 키(`[world] readers = "operator"` 같은 것)는 기록 권한이 이미 말하는 것을 한 번 더 적는다. 키를 빠뜨린 패키지는 새어 나간다. 권한에서 끌어내면 빠뜨릴 수 없다.

범위를 좁혀도 같은 설치 ID 를 쓴다. 상태가 있는 설치는 넓히기만 거절한다(`visibility_covers`, `:857~860`, `:4099~4100`).

워커가 읽는 것은 바뀌지 않는다. 기록 권한은 운영자 선언에만 있고(`:4436~4439`), 운영자 선언은 운영자 권한으로 읽는다(`:4303~4304`).

선언의 범위는 `installation_visibility` 에서 나와 카드와 질문 목록까지 간다(`:4044~4059`, `:4061~4075`). 그래서 이 함수 한 곳만 고친다.

#### V1. 옛 인스턴스의 기록도 좁힌다

- `masc_lane_slice` 는 보관된 바인딩마다 그 바인딩에 적힌 범위로 읽는다(`:3935`).
- 서버가 다시 뜰 때마다 퀴즈는 새 인스턴스로 붙는다. V1 전의 인스턴스는 `Shared` 로 적혀 있다.
- 정리 규칙은 범위가 다른 옛 바인딩을 지우지 않고 남긴다(`lib/lane_addon/lane_addon_superseded.mli:36~38`). 그래서 V1 만으로는 옛 질문 행이 계속 `Shared` 로 읽힌다.

규칙: 보관된 바인딩은 「자기 범위」와 「같은 주인의 가장 새 바인딩 범위」 가운데 좁은 쪽으로 읽는다.

- 가장 새 바인딩은 정리 규칙이 대표를 고르는 방법 그대로 고른다(`lane_addon_superseded.mli:51~53`).
- 두 범위를 합치는 식은 `binding_visibility_with` 의 `merge` 다(`lane_addon_runtime.ml:3995~3998`).
- 선언을 지워도 새 바인딩은 남는다. 그래서 운영자가 선언을 지운 뒤에도 옛 행은 넓어지지 않는다.
- 범위를 다시 넓혀도 옛 좁은 행은 좁게 남는다.
- 정리 규칙의 비교는 바꾸지 않는다. 이 규칙은 읽는 자리에만 건다.
- 읽는 자리는 `slice`(`:3919`), `snapshot` 의 지난 인스턴스(`:3864~3867`), `authorize_retained_read`(`:663~679`), 브라우저 상태(`:3316`)다.

#### V1. 질문 목록도 좁힌다

- `/api/v1/lane-addons/asks` 는 호출자가 읽는 선언의 질문만 답한다. 판정은 `reads_declaration`(`lane_addon_runtime.ml:797~801`)이다.
- 호출자의 Lane 권한은 같은 파일의 `read_context`(`server_routes_http_routes_lane_addons.ml:93~96`)로 구한다.

V1 뒤에 바뀌는 것.

- Keeper 는 퀴즈를 못 읽고, `dispute` 도 못 보낸다. Act 는 설치를 읽을 수 있어야 한다(`lane_addon_runtime.ml:5835`, `:5839~5844`). 운영자는 대시보드의 행 동작으로 이의를 건다(`lane.toml:115~118`).
- Keeper 가 만든 퀴즈 예약은 거절된다. 예약은 만든 사람의 권한으로 돈다(`server_schedule_consumers.ml:764~769`).
- Patchbay 카드는 운영자에게만 퀴즈를 보인다. 카드가 보이는 설치는 이미 읽는 사람의 권한으로 거른다(`graphql_patchbay.ml:1635~1636`).
- 운영자 권한 패치의 walk·Fusion 은 퀴즈 출력을 읽는다. 그 읽기는 운영자 권한이다(`lib/patchbay_addon_evidence.ml:196~198`). 운영자가 그 결과를 Keeper 에게 보내는 케이블을 그으면 그것은 운영자의 선택이다.

#### V2. 답이 없는 출력을 연다

규칙: 패키지가 출력에 `record_free = true` 를 적으면, 그 출력의 lane 은 기록 권한이 좁히기 전의 범위로 읽힌다.

```toml
[world.outputs.scorecard]
lanes = ["quiz/scorecard"]
record_free = true
```

- 뜻: 「이 출력의 행은 기록 권한과 운영자 질문으로 받은 글을 옮기지 않는다」. 패키지의 약속이다.
- 열린 출력의 범위는 기록 권한 항을 뺀 `installation_visibility` 다. `sources`·`shared_storage`·webhook 주인이 좁힌 것은 그대로다. 그래서 Keeper 한 명의 것이 모두에게 열리는 일은 없다.
- 기존 사실에서 끌어낼 수 없다. 출력 선언은 이름과 lane 만 가진다(`lib/lane_addon/lane_addon_types.mli:28~30`). `world` 의 다른 키(`lib/lane_addon/lane_addon_manifest.ml:270~271`)도 출력의 내용을 말하지 않는다.
- 운영자 선언이 아니라 패키지에 둔다. 행에 무엇이 있는지는 패키지 코드가 정한다. 운영자는 TOML 을 읽고 그것을 판단할 수 없다.

저장하는 것.

- 바인딩 기록은 범위를 `visibility` 칸 하나로 적는다(`lane_addon_runtime.ml:697`, `:415~424`). V1 뒤의 퀴즈는 이 칸이 늘 `operator` 다. 기록 권한을 빼기 전의 범위는 이 칸에서 다시 얻을 수 없다.
- 그래서 V2 는 바인딩 기록에 `open_visibility` 칸을 더한다. 기록 권한 항을 뺀 범위다. `record_free` 출력이 있고 기록 권한이 있는 바인딩에만 적는다.
- 이 칸이 없는 기록에는 열린 출력이 없다. V2 전의 기록이 그렇다. 칸이 없다는 사실 그대로 읽으므로 옮길 데이터도 없다.
- 보관 바인딩은 패키지의 출력 표를 이미 적는다(`lib/patchbay_addon_evidence.ml:200~204`). `record_free` 는 그 표에 같이 적는다.
- V1 의 규칙 (b) 를 열린 범위에도 건다. 옛 바인딩의 열린 범위는 자기 것과 가장 새 바인딩의 것 가운데 좁은 쪽이다.

읽는 자리.

- 행을 주는 길은 행마다 본다. 설치 범위로 읽거나, 행의 lane 이 열린 출력에 있고 열린 범위로 읽으면 준다. 그 길은 `snapshot`(`:3863~3867`), `slice`(`:3935`), `observe` 다. `observe` 는 지금 설치 범위로 먼저 막는다(`:5834`, `:5839~5845`). V2 는 열린 범위로 들여보내고 행을 거른다.
- coverage 는 설치 범위로 읽는 사람에게만 준다.
- `lane_output` 소스가 열린 출력을 이름으로 고르면, 그 소비자는 열린 범위를 물려받는다(`lib/lane_addon/lane_addon_sources.mli:10`). 지금은 설치 범위로 본다(`lane_addon_runtime.ml:908~914`, `:4003~4007`).
- Patchbay 카드는 출력 잭마다 「운영자만」 표시를 단다. 읽을 수 없는 사람에게는 열린 출력 잭만 보인다.

퀴즈에서 여는 출력은 `scorecard` 와 `topics` 둘이다.

- `topics` 행은 지금 열 수 없다. `open_debt_items[].sources` 에 인용문이 있다(`operator_quiz_rows.ml:174~175`). V2 는 이 칸에서 `sources` 를 빼고 `item_id` 만 남긴다. 인용문은 `quiz/items`·`quiz/review` 에 그대로 있다.
- `scorecard` 행은 수와 `miss_topics` 다(`lane.toml:74~80`). 주제 이름은 author 모델이 기록을 읽고 붙인 이름이다. 인용문이 아니다. §6 의 1번이 이것을 다룬다.

### 3.2 A. 보이게

#### A1. 잭은 패키지가 선언한 것만 내민다

호스트 규칙 셋을 바꾼다. 모든 패키지에 걸린다.

1. 출력 잭은 패키지의 `[world.outputs.*]` 와 webhook 포트만이다. exact output 은 뺀다(`graphql_patchbay.ml:1616~1621`). 퀴즈와 candle-appraiser, trpg-table 의 exact output 잭이 같이 빠진다. 셋 다 울린 적이 없다.
2. 동작 잭은 패키지가 케이블로 받는다고 선언한 id 와, 선언의 webhook outbound 포트다. webhook 쪽은 지금 그대로다(`graphql_patchbay.ml:1623~1625`).

   ```toml
   [world.actions]
   tool = "lane_act"
   cabled = ["compose"]
   ```

   - `in.act:<id>` 와 `out.action_completed:<id>` 를 `cabled` 의 id 마다 하나씩 내민다.
   - 동작 도구 이름과 내보낸 도구 이름은 동작 잭이 되지 않는다(`graphql_patchbay.ml:1626~1627`).
   - trpg-table 은 `["resolve"]`, camera 는 `["request_preview", "disconnect"]` 를 적는다. 둘 다 지금 스키마가 받는 id 다.
   - dos-world 와 signal-triggers 는 동작 도구가 있지만 케이블 본문을 받는 갈래가 없다. 그래서 `cabled` 를 적지 않고, 동작 잭이 사라진다.
   - 지금 `[world.actions]` 는 `tool` 키 하나만 받는다(`lib/lane_addon/lane_addon_manifest.ml:291`). A1a 가 `cabled` 를 받게 넓힌다.
   - `Patchbay_jack_rings.Package_actions` 는 id 목록을 갖는다(`lib/patchbay/patchbay_jack_rings.mli:25`). 목록 밖의 `action_completed` 는 울리지 않는다고 답한다.
   - 퀴즈는 A1 에서 빈 목록이다. C1 이 `compose` 를 더한다.
3. 선언된 설치가 갖지 않은 잭을 부르는 패치는 거절한다.
   - 저장할 때 거절한다. 저장 길은 이미 Fusion 배선을 디스크에서 읽어 본다(`graphql_patchbay.ml:2571`, `:2662`). 같은 자리에 둔다.
   - 저장된 파일도 읽을 때 거절한다. 사유는 새 `Refused_addon_jack` 이고, 잭 이름을 적는다. 지금 스캔이 walk 법칙을 어긴 파일을 격리하는 것과 같은 모양이다(`lib/patchbay/patchbay_toml.mli:173~178`).
   - 엔진은 `read_patches` 로 패치를 읽고 거절된 파일을 따로 둔다(`lib/patchbay_runtime.ml:1439~1465`). 화면 목록은 `graphql_patchbay.ml:783~784` 에서 읽는다. 두 곳이 스캔 뒤에 같은 검사를 부른다. 거절 사유의 `match` 는 경우를 다 적으므로(`patchbay_runtime.ml:1446~1455`) 새 사유를 빠뜨리면 컴파일이 멈춘다.
   - 판정 입력은 Lane 런타임이 메모리에 든 선언 읽기다(`lane_addon_runtime.ml:284~291`, `:321`). 라우팅마다 디스크를 더 읽지 않는다.
   - 선언이 없는 설치를 부르는 케이블은 거절하지 않는다. 템플릿처럼 설치 전에 쓴 패치가 있다.
   - 선언을 아직 읽지 못했으면 이 사유로 거절하지 않는다. 그동안 엔진은 선언되지 않은 출력을 울리지 않고, 선언되지 않은 동작은 Lane 이 스키마로 거절한다.

`cabled` 를 선언으로 둔 까닭.

- 동작 id 는 워커가 알린 스키마에도 있다. 그런데 그 스키마는 워커가 떠 있어야 읽힌다. 카드와 저장 검사는 선언에서 계산한다(`graphql_patchbay.ml:1683`).
- 퀴즈 워커는 자기 `lane.toml` 을 실행 파일에 넣는다(`lib/operator_quiz_worker/dune` 의 `ocaml-crunch` 규칙). 그래서 워커의 케이블 갈래를 같은 목록에서 만든다. 출처는 하나다.

카드에 더하는 것. 읽기 전용이다.

- 기록 권한: `source_id` 와 종류. Add-on 랙의 `record` 케이블과 같은 값이다(`addon-rack.ts:497~500`).
- exact output 마다 묶인 slot: `runtime.toml` 의 `[runtime.addon_exact_lanes.<설치>.<출력>]` 의 `slots`, `cli_slots`(`docs/guides/lane-addon-toml.md:477~491`). 표가 없으면 「묶이지 않음」이다. C4 뒤에는 Patchbay 로 채우는 출력에 잭 둘이 대신 선다.

#### A2. 퀴즈 출력을 lane 하나에 하나씩 나눈다

| 출력 | lane | 울리는 때 |
|---|---|---|
| `sessions` | `quiz/sessions` | 세션이 열리고, 질문을 내고, 답을 받고, 실패할 때 |
| `questions` | `quiz/questions` | 답한 문제가 생기고, 판정·이의·채점 상태가 바뀔 때 |
| `review` | `quiz/review` | 아직 못 맞힌 복습 항목이 바뀔 때 |
| `items` | `quiz/items` | 복습 항목의 풀이 기록이 바뀔 때 |
| `topics` | `quiz/topics` | 주제별 수가 바뀔 때 |
| `scorecard` | `quiz/scorecard` | 채점된 답이 늘 때 |
| `measures` | `quiz/measures` | R·P·G 와 세션 수가 바뀔 때, 그리고 `export` 마다 |

- 한 lane 에 출력 하나다. 묶는 기준을 정할 사람이 없고, 케이블은 필요한 것만 고른다.
- `out.quiz` 는 지운다. 패키지 revision 을 올린다.
- 「질문이 나왔다」만 따로 울리는 lane 은 만들지 않는다. 그 알림은 B 가 운영자에게 직접 보낸다.
- 서버가 다시 뜨면 행을 고르는 출력마다 한 번 울린다(`docs/guides/lane-output-ports.md:73~75`). 템플릿은 `carry` 로 받는다.

#### A3. 「공부 책상」 템플릿

`config/patch-templates/preset-study-desk/` 에 `patch.toml`, `card.toml`, `groups/study-coaches.toml` 을 둔다.

- 카드는 `output_binding = "chosen_installation"` 이다. 적용할 때 운영자가 돌고 있는 퀴즈 설치를 고른다(`lib/patchbay_template_card.mli` 의 `Chosen_installation`).
- 케이블은 둘이다. 둘 다 V2 가 연 출력에서 나간다.
  - `addon:operator-study/operator-quiz.out.scorecard` → `group:study-coaches.in.dispatch_one`, `wake = "carry"`.
  - `addon:operator-study/operator-quiz.out.topics` → `group:study-coaches.in.dispatch_one`, `wake = "carry"`.
- 패치는 `operator_authority = false` 다. 운영자만 읽는 출력에서 나가는 케이블은 없다.
- 그룹 지시문: 점수표와 주제를 `masc_lane_slice` 로 읽는다. 약한 주제에 대해 워크스페이스의 기록에서 읽을거리를 고른다. 운영자에게 어디로 말할지는 Keeper 가 정한다.
- trpg-table 의 프리셋과 같은 모양이다(`config/patch-templates/preset-trpg-table/patch.toml:11~25`). 템플릿 시험이 모든 템플릿을 파서와 그래프 검사에 통과시킨다(`docs/rfc/RFC-patchbay-stages-first-class-modules-across-bays.md:872`).

### 3.3 B. 질문 알림

`Server_operator_waiting` 에 Add-on 질문을 더한다. 이 모듈이 Inbox 목록을 읽어 데스크톱 알림과 Web Push 를 낸다(`lib/server/server_operator_waiting.mli:1~7`).

- `item` 에 `Installation_question { declaration_id; ask_id; title; prompts }` 를 더한다(`:11`).
- `source` 에 `Installation_questions` 를 더한다(`:37`). `current` 는 `Lane_addon_asks.declarations` 와 `rows` 에서 열린 질문을 읽는다(`lib/lane_addon/lane_addon_asks.mli:31~37`).
- `Gate (Installation_asks _)` 입력이 이 목록을 다시 읽게 한다. 지금은 아무 목록에도 가지 않는다(`server_operator_waiting.ml:244`).
- `dashboard_source` 는 `addon_asks` 다(`server_operator_waiting.mli:53`). 알림을 누르면 Inbox 의 그 질문이 열린다.
- Web Push 의 `teller` 는 어떤 항목이든 보낸다(`lib/server/server_web_push.mli:48~61`). 새 생성자 하나를 `match` 에 더할 뿐이다.
- 대시보드 Inbox 의 목록 키에 `addon_asks` 를 더한다(`shell-state.ts:1086`). 카드는 Lanes → Add-ons 의 `AddonAskCard`(`dashboard/src/workspaces/runtime/addon-asks.ts`)를 그대로 쓴다. 답은 지금처럼 `/api/v1/lane-addons/ask-answer` 로 간다.
- 알림 제목은 패키지 이름, 본문은 질문 글이다. 퀴즈 질문 글에는 정답과 출처가 없다(`operator_quiz_bodies.mli:62~64`).
- 답하거나 패키지가 거두면 `Ended` 가 알림을 내린다(`server_operator_waiting.mli:69~72`).

이 일은 퀴즈 전용이 아니다. 운영자에게 묻는 모든 Add-on 질문에 걸린다. 퀴즈 RFC 는 패키지가 대시보드 부품을 요구하면 계약 실패라고 적는다(`docs/rfc/RFC-operator-quiz-lane.md:134`). 이 층은 호스트의 질문 목록을 넓힌다.

### 3.4 C. 케이블로 움직이기

#### C1. 케이블이 `compose` 를 보낸다

- 퀴즈 `lane.toml` 의 `[world.actions] cabled` 에 `compose` 를 더한다.
- 워커의 동작 스키마에 케이블 갈래를 더한다. `action_id` 는 `cabled` 목록의 값만 받는다. 나머지 다섯 칸은 trpg-table 의 `CABLED` 와 같다.
- 문제 수는 바인딩에서 온다. 케이블 본문에는 포인터만 있다.

  ```toml
  [binding]
  cabled_questions = 5
  ```

  - `cabled_questions` 는 1 이상의 정수이고, 없어도 된다.
  - 없으면 케이블 `compose` 를 `failed_before_effect` 로 거절하고 이유에 키 이름을 적는다. 장부에는 그 이유가 그대로 적힌다.
  - 꼭 적게 하지 않는 까닭: 그러면 케이블을 쓰지 않는 운영자도 선언을 고쳐야 한다. 이 칸이 빠진 지금 선언은 스키마 검사에서 걸린다(`docs/guides/operator-quiz.md:119~129`).
- 세션은 예약 `compose` 와 같이 열린다. `action_request_id` 는 `patchbay:<64hex>` 이고, `questions` 는 바인딩 값이다(`operator_quiz_flow.ml:76`).
- act 답의 상태는 `Lane_action_wire.status_json` 으로 적는다(`lib/lane_action_wire/lane_action_wire.mli:19`). 다른 OCaml 워커가 `Addon_worker.answer` 로 쓰는 코덱이다(`lib/addon_worker/addon_worker.mli:82~90`). 손으로 적은 두 곳(§1.3 의 4번)을 지운다.
- `confirmed` 는 「세션을 열었다」는 뜻이다(`docs/guides/operator-quiz.md:149`). 그래서 `out.action_completed:compose` 는 세션이 열릴 때 울린다. 질문이 나온 때가 필요하면 `out.sessions` 를 쓴다.
- 고리 규칙은 그대로다. 예를 들어 Keeper 의 `out.turn_closed` → `in.act:compose`, `out.sessions` → 같은 Keeper `wake = "now"` 는 아무도 고르지 않은 사건의 고리라 저장이 거절된다(`docs/guides/patchbay-walkthrough.md:245~246`).

#### C2. 시계 모듈

예약 종류 `masc.patchbay_clock` 을 더한다. 지금 종류는 `masc.keeper_wake` 와 `masc.lane_act` 다(`lib/schedule/schedule_supported_kinds.ml:18`, `:22`).

- 본문은 빈 객체다. 반복은 다른 예약처럼 `recurrence_*` 로 적는다.
- 운영자(`Human_operator`)만 만든다. 만들 때 다른 행위자를 거절한다. 시계의 사건은 운영자 패치의 `in.act` 를 울리므로, Keeper 가 그 때를 정하면 안 된다.
- 모듈 주소는 `clock:<예약 id>` 다. `module_addr` 에 `Mod_clock` 을 더한다(`lib/patchbay_stage/patchbay_first_class.mli:25~42`). 잭은 `out.tick` 하나다.
- 회차가 오면 사건 `clock-tick-<회차 id>` 를 낸다. 주제(`subject_key`)는 회차 id 이고, 포인터는 `Schedule_occurrence_ref` 다.
- 스케줄러는 지금의 `Tick_only` 길처럼 보낸다(`server_schedule_consumers.ml:953~964`, `lib/patchbay_runtime.mli:273~280`). 보내기가 실패하면 회차를 쥐고 다시 보낸다.

`schedule:<id>` 를 넓히지 않고 새 모듈을 둔 까닭.

- `schedule:<id>.out.tick` 은 자기 Keeper 의 inbox 로만 간다(`lib/patchbay_stage/patchbay_first_class.ml:1929~1930`, `:1964~1968`). 회차가 그 Keeper 의 것이기 때문이다.
- 패치를 저장할 때 검사는 예약 저장소를 읽지 않는다. 주소만 보고 Keeper 깨움 예약과 시계를 가를 수 없다. 주소가 다르면 저장할 때 판정된다.

영수증은 셋이고, 각자 다른 사실을 적는다.

| 기록 | 적는 사실 |
|---|---|
| 예약의 수락 | 회차를 Patchbay 에 넘겼다 |
| Patchbay 장부 | 케이블이 그 회차로 동작을 많아야 한 번 보냈다 |
| Lane 영수증 | 워커가 많아야 한 번 돌았다 |

같은 회차를 다시 넘겨도 사건 id 가 같다. 그래서 요청 id 도 같고(`RFC-a-patch-cable-connects-named-jacks-across-modules.md:106`), 장부가 두 번째를 막는다. 시계는 새 영수증을 만들지 않는다.

#### C3. 케이블이 가리키는 기록을 읽는다

호스트 요청 `read_ref` 를 더한다.

```json
{"kind": "read_ref", "request_id": "…", "act_request_id": "patchbay:…",
 "ref": {"kind": "board_post", "id": "…", "revision_digest": "…"}}
```

- 권한: `act_request_id` 는 이 설치가 받은 Patchbay 동작이어야 한다. `ref` 는 그 동작 본문의 `refs` 가운데 하나여야 한다. Lane 영수증이 받은 본문을 보관한다(`lane_addon_runtime.ml:5335~5336`). 그 밖은 `not_allowed` 다. 운영자 권한 케이블이 가리킨 것만 읽는다.
- 읽기: Fusion·walk 에 주는 읽기를 그대로 쓴다(`lib/patchbay_fusion_brief.mli:1~16`). Task, Goal, Board 글과 댓글, 앞선 심의, webhook 본문, Add-on 출력과 동작 결과, walk 답을 글로 읽는다(`lib/patchbay_fusion_brief.ml:164~176`). Board 의 Direct 글은 읽지 않는다(`lib/patchbay_fusion_brief.mli:14~15`).
- 답: 읽은 글을 Lane store 에 블롭으로 보관하고 그 SHA-256 과 함께 준다. `read_records` 의 페이지와 같다. 퀴즈의 인용 확인이 보관된 바이트를 본다(`operator_quiz_flow.ml:203`).
- 글로 읽지 않는 종류(예약 회차, 판정)는 `unreadable` 로 답한다. 기록이 없으면 끝난 실패이고, 저장소를 못 읽으면 다음 호스트 사건까지 기다린다.

퀴즈는 케이블 동작 id 하나를 더한다.

- `compose_from_refs`: 케이블의 포인터가 가리키는 기록만 재료로 쓴다. 기록 권한의 커서는 움직이지 않는다.
- 글로 읽힌 포인터가 하나도 없으면 세션은 `no_material` 로 끝난다.
- 인용 pin 에 새 종류 `cable_ref` 를 더한다. 모양은 `<포인터 종류>:<id>@<revision>` 이다.
- `compose` 와 나눈 까닭: 한 동작이 포인터 유무로 재료를 바꾸면 그 규칙을 알아야 결과를 읽는다. 잭 이름이 무엇을 읽는지 말한다.
- 가리킨 기록은 `author` slot 의 provider 에게 간다. 기록 권한의 글과 같다(`lane.toml:57`). 무엇을 보낼지는 운영자의 케이블이 정한다.

#### C4. walk 나 Fusion 이 `author`·`grade` 를 채운다

`runtime.toml` 의 exact 표에 `patchbay = true` 를 더한다.

```toml
[runtime.addon_exact_lanes.operator-quiz.grade]
patchbay = true
```

- `patchbay = true` 와 `slots`·`cli_slots` 는 함께 쓸 수 없다. 둘 다 있으면 로드를 거절한다.
- 호스트는 그 출력의 새 요청을 보관한 뒤 모델을 부르지 않는다. 대신 잭 `out.exact:<출력>` 을 울린다. 포인터는 새 종류 `Exact_request_ref` 다. `id` 는 요청 id, `revision_digest` 는 요청 digest 다(`lib/lane_addon/lane_addon_exact.mli` 의 `digest`). 주제는 요청 id 다.
- walk·Fusion 은 이 포인터를 요청의 `system` 과 `messages` 로 읽는다. Fusion 읽기에 이 종류를 더한다.
- 답은 잭 `in.exact:<출력>` 으로 돌아온다. 운영자 권한 패치에서만 꽂는다(`In_addon_act` 처럼 `requires_operator_authority_in_port`, `lib/patchbay_stage/patchbay_first_class.ml:631~644`). `Walk_result_ref` 나 `Fusion_run_ref` 를 하나 이상 요구한다(`required_refs_of_in_port`, `:646~657`).
- 요청 글에는 기록 인용이 있고, `grade` 요청에는 정답과 운영자 답도 있다. walk 는 빌린 Keeper 의 runtime provider 로 그 글을 보낸다. slot provider 가 받는 것과 같은 노출이다(`lane.toml:57`). 그래서 운영자 권한 패치만 이 잭을 꽂는다.
- walk 와 Fusion 의 끝 사건은 처음 사건의 주제를 그대로 싣는다(`lib/patchbay_walk_host.ml:110~117`, `lib/patchbay_fusion_host.ml:176~180`). 호스트는 그 주제로 요청을 찾는다.
- 호스트는 답 글을 JSON 으로 읽고, 모델 답과 같은 스키마로 본다. 맞으면 `Answered` 다. 채운 쪽을 닫힌 값으로 적는다: slot, walk(패치·walk·영수증), Fusion(실행 id). 틀리면 `Invalid_output` 이다.
- walk 의 `out.failed`·`out.blocked`, Fusion 의 `out.degraded` 를 `in.exact` 로 받으면 끝난 실패로 적는다. 퀴즈는 지금처럼 다음 `compose` 때 다시 요청한다(`docs/guides/operator-quiz.md:207`).
- 한 요청에 끝난 결과는 하나다. exact 기록은 요청마다 끝난 결과를 보관하고 다시 준다(`lib/lane_addon/lane_addon_exact.mli:1~13`). `in.exact` 는 끝난 결과가 이미 있으면 아무것도 바꾸지 않는다. 먼저 온 것이 남는다.
- 퀴즈는 바뀌지 않는다. 같은 호스트 요청으로 같은 모양의 결과를 받는다. 초안 인용 확인도 그대로다.

### 3.5 Rack 계약이 덮는 것

RFC #60514 의 규칙은 둘로 나뉜다. Lane 영수증 규칙 L1~L7 은 모든 Lane 동작에 걸린다. 장부 규칙 C1~C5 와 이은 규칙 J1~J6 은 `patchbay:<64hex>` 요청에만 걸린다(그 RFC §2). Lane 과 장부는 이미 뽑은 함수를 부른다(`lane_addon_runtime.ml:1277`, `:1311`, `:1426`).

| 길 | 덮는 규칙 | 이 RFC 가 더하는 것 |
|---|---|---|
| C1 케이블 `compose`, C3 `compose_from_refs` | L1~L7, C1~C5, J1~J6 | 없다. 퀴즈가 케이블 본문을 받게 될 뿐이다 |
| C2 시계 → `in.act` | 위와 같다 | 회차 → 사건 id 가 결정적이라는 전제. 사건 id 로 요청 id 가 정해진다 |
| `masc_schedule_lane_act_create` | L1~L7 | 없다. 완료 신호는 울리지 않는다 |
| C4 `in.exact` | 덮지 않는다. 동작이 아니다 | 한 요청에 끝난 결과 하나(exact 기록), walk 는 사건 하나에 한 번 돈다(`lib/patchbay_walk_host.mli:5~7`) |
| C3 `read_ref` | 덮지 않는다. 읽기다 | 결과 블롭은 SHA-256 으로 고정된다 |

- 퀴즈의 `confirmed` 는 세션을 연 사실이다. 질문을 냈다는 뜻이 아니다. 장부 J2 는 「워커가 한 번 돌았고 confirmed 라고 답했다」까지만 말한다.
- 증명은 호스트의 약속을 본다. 퀴즈가 세션으로 무엇을 하는지는 D 가 본다.

### 3.6 D. 세션과 채점을 증명한다

자리는 RFC #60623 과 trpg-table 을 따른다.

- 증명 묶음 `proofs/operator_quiz/`: `OperatorQuizLaws.v`, `Extract.v`, `Assumptions.v`.
- 뽑은 모듈은 `lib/operator_quiz_laws/` 의 작은 라이브러리 `masc.operator_quiz_laws` 다. `lib/lane_action_laws/dune` 과 같은 모양이다. `proofs/suites.tsv` 에 한 줄 더한다(지금 `:48`, `:52` 와 같은 꼴).
- 퀴즈는 `masc.operator_quiz` 라이브러리다. 그 `dune` 의 `libraries` 에 더한다.
- 수는 작은 정수라 `nat` 을 `int` 로 뽑는다(`proofs/trpg_campaigns/Extract.v` 와 같다). 선택지 id 는 문자열 대신 질문의 선택지 순서 번호로 넘긴다. 저장소의 증명 묶음은 문자열 추출 모듈(`ExtrOcamlString`)을 쓰지 않는다.

모델.

- 세션 상태: `Writing | Asked | Answered | Failed | Superseded`(`lib/operator_quiz/operator_quiz_session.mli:7~12`).
- 세션 사건: 다음 세션 열림, 질문 냄, 실패, 답 받음, 질문 거절됨.
- 질문 하나의 채점 상태: 요청 없음, 요청 하나 기다림, 끝남. 사건: 채점 요청, 판정, 채점 실패, 이의.
- 판정: 선택형은 정답 번호 집합과 고른 번호 집합의 같음, 건너뜀은 놓침, 서술형은 판정을 기다림. 마지막 판정이 정한다. `void` 는 풀이에서 빠진다(`operator_quiz_grading.mli:1~8`).

| 정리가 맡는다 | 전제로 남는다 |
|---|---|
| 세션은 앞으로만 간다. `Answered`·`Failed`·`Superseded` 는 사건을 받지 않는다 | 로그의 줄 순서가 워커가 덧붙인 순서다. 줄을 읽는 디코더는 손으로 썼다 |
| 다음 세션이 열리면 `Writing` 세션만 `Superseded` 가 된다. 질문을 낸 세션은 그대로다 | 한 설치에 워커는 하나다. 호스트의 native lease 가 맡는다(RFC #60623 §5) |
| `Writing` 세션은 늘 많아야 하나다 | 호스트가 한 요청 id 에 주는 결과는 바뀌지 않는다(`lane_addon_exact.mli:1~13`) |
| 질문 묶음 하나는 답을 한 번만 받는다 | `compose`·답·판정이 언제 오는지 |
| 질문 하나에 결과 없는 채점 요청은 많아야 하나다 | 운영자 시간대의 날짜 계산(R) |
| 판정과 채점 실패는 기다리던 그 요청 id 에서만 온다 | 인용문이 보관 바이트에 있는지(바이트 검색) |
| 이의는 답한 질문에, 기다리는 요청이 없을 때만 받는다(`operator_quiz_session.mli:61~67`) | author·grade 답의 내용과 품질 |
| 선택형 판정은 두 번호 집합이 같을 때만 정답이다. 마지막 판정이 정답 key 보다 앞선다 | 질문 id 를 번호로 바꾸는 일(워커) |
| 정답·출처가 있는 행은 `Answered` 세션의 질문에서만 나온다 | 행을 JSON 으로 쓰는 일 |
| G 는 이미 있던 판정을 바꾼 판정만 센다. 서술형 답의 첫 판정은 세지 않는다(`operator_quiz_grading.mli:33~37`) | — |

- 워커가 부르는 함수: 세션 `step`, 채점 `step`, `verdict`, `changed`, 행을 낼지 정하는 `shows_key`.
- `Operator_quiz_session.fold` 는 사건마다 세션 `step` 을 부른다. `None` 이면 지금처럼 「모순된 기록」으로 거절한다(`operator_quiz_session.mli:33~37`).
- C1·C3·C4 는 이 상태 기계를 바꾸지 않는다. 세션이 열리는 까닭, 재료의 출처, 판정을 채운 쪽만 다르다. 그래서 D 는 C 앞에 둔다. C 의 층이 증명된 모델 위에서 움직인다.

## 4. 층

층 하나가 PR 하나다. 시험은 새로 생기는 P0~P2 동작에만 쓴다. 빌드와 시험은 CI 가 돌린다(`type-check`, `test.yml`, `rocq-proofs`).

| 층 | 하는 일 | 고치는 파일 | 시험 | 확인 |
|---|---|---|---|---|
| V1 | 기록 권한 → `Operator_only`. 옛 인스턴스 좁히기. 질문 목록 좁히기 | `lib/lane_addon/lane_addon_runtime.ml`, `lib/server/server_routes_http_routes_lane_addons.ml`, `docs/guides/operator-quiz.md`, `docs/guides/lane-addon-toml.md`, `changelog.d/` | (1) 기록 권한이 있는 선언은 `Operator_only` 로 붙고, Keeper 권한 `slice` 는 퀴즈 행을 못 읽는다. (2) `Shared` 로 보관된 옛 바인딩은 같은 주인의 새 `Operator_only` 바인딩이 생기면 Keeper 가 못 읽는다. (3) Keeper 권한의 질문 목록에 퀴즈 질문이 없다 | 시험 셋이 고치기 전 커밋에서 실패하고 고친 뒤 통과한다. 안내서의 「Keeper 는 `masc_lane_act` 로 이 action 을 보낸다」(`docs/guides/operator-quiz.md:247`)가 지워졌다 |
| A1a | 출력 잭에서 exact output 빼기. `[world.actions] cabled`. 선언에 없는 잭을 부르는 패치 거절 | `lib/lane_addon/lane_addon_manifest.ml`, `lane_addon_types.ml(i)`, `lib/graphql_patchbay.ml`, `lib/patchbay/patchbay_jack_rings.ml(i)`, `lib/patchbay/patchbay_toml.ml(i)`, `lib/patchbay_runtime.ml`, `addons/trpg-table/lane.toml`, `addons/camera/lane.toml` | (1) 선언에 없는 출력·동작을 부르는 패치는 저장이 거절된다. (2) 그런 저장 파일은 `Refused_addon_jack` 으로 격리되고 엔진이 돌리지 않는다. (3) 선언이 없는 설치를 부르는 패치는 그대로 돈다 | `Query.patchbay` 가 trpg-table 에 `in.act:resolve` 만 내민다 |
| A1b | 카드에 기록 권한과 exact slot 보이기. 도구 이름 잭 지우기 | `schema.graphql`, `lib/graphql_patchbay.ml`, `dashboard/src/workspaces/lanes/patchbay-rack.ts` 와 그 시험 | 없다. 화면 문구를 보는 시험은 만들지 않는다 | 브라우저 실측 스크린숏을 PR 본문에 둔다 |
| A2 | 퀴즈 출력 일곱. `out.quiz` 삭제. revision 올리기 | `addons/operator-quiz/lane.toml`, `docs/guides/operator-quiz.md`, `changelog.d/` | 없다. 거절은 A1a 가 시험한다 | `Query.patchbay` 가 퀴즈에 출력 잭 일곱을 내민다 |
| V2 | `record_free`. 열린 출력 읽기. `topics` 에서 인용문 빼기 | `lane_addon_manifest.ml`, `lane_addon_types.ml(i)`, `lane_addon_runtime.ml`, `lib/graphql_patchbay.ml`, `addons/operator-quiz/lane.toml`, `lib/operator_quiz/operator_quiz_rows.ml`, `docs/` | (1) Keeper 권한 `slice` 가 `quiz/scorecard`·`quiz/topics` 는 읽고 `quiz/questions`·`quiz/review` 는 못 읽는다. (2) `Keeper_only` 소스를 가진 설치의 `record_free` 출력은 그 Keeper 만 읽는다 | `quiz/topics` 행에 `sources` 가 없다 |
| A3 | 「공부 책상」 템플릿 | `config/patch-templates/preset-study-desk/`, `docs/guides/operator-quiz.md` | 없다. 기존 템플릿 시험이 읽는다 | 템플릿 메뉴에서 적용해 케이블 둘이 저장된다 |
| B | Add-on 질문 알림 | `lib/server/server_operator_waiting.ml(i)`, `lib/server/server_web_push.ml`, `dashboard/src/shell/shell-state.ts`, Inbox 화면, `docs/guides/operator-quiz.md` | (1) 열린 퀴즈 질문이 `current` 에 있고 답한 것은 없다. (2) 답하면 `Ended` 가 나온다 | 질문을 내고 데스크톱 알림과 Inbox 항목을 실측한다 |
| D1 | Rocq 모델과 정리, 뽑은 모듈. 제품은 아직 부르지 않는다 | `proofs/operator_quiz/`, `lib/operator_quiz_laws/`, `proofs/suites.tsv`, `proofs/README.md` | 없다. 증명이 시험이다 | `rocq-proofs` 통과. `Print Assumptions` 가 모두 공리 없이 닫힌다 |
| D2 | 세션 fold 와 판정이 뽑은 함수를 부른다 | `lib/operator_quiz/operator_quiz_session.ml`, `operator_quiz_grading.ml`, `operator_quiz_rows.ml`, `lib/operator_quiz/dune` | 없다. 동작이 같다. 기존 퀴즈 시험이 그대로 통과한다 | 세 파일에 상태 전이를 고르는 손 `match` 가 남지 않는다 |
| C1 | 케이블 `compose`, `cabled_questions`, act 답 코덱 | `addons/operator-quiz/lane.toml`, `lib/operator_quiz_worker/operator_quiz_worker_tools.ml`, `operator_quiz_worker_state.ml`, `lib/operator_quiz_worker/dune`(`masc.lane_action_wire`), `docs/guides/operator-quiz.md` | (1) 케이블 본문과 바인딩 수로 세션이 열리고 `confirmed` 다. (2) `cabled_questions` 가 없으면 `failed_before_effect` 다. (3) 케이블 → 장부 confirmed → `out.action_completed:compose` 가 울린다 | 시험 셋 통과 |
| C2a | `masc.patchbay_clock`, `Mod_clock`, 회차 → 사건 | `lib/schedule/`, `lib/server/server_schedule_consumers.ml`, `lib/patchbay_stage/patchbay_first_class.ml(i)`, `lib/patchbay/patchbay_producer.ml(i)`, `lib/patchbay/patchbay_signal.ml(i)`, `lib/patchbay_runtime.ml(i)` | (1) 같은 회차를 두 번 넘겨도 동작은 한 번이다. (2) Keeper 가 만든 시계는 거절된다. (3) `clock:<id>.out.tick` → `in.act` 는 운영자 패치에서 저장되고, `schedule:<id>.out.tick` → `in.act` 는 그대로 거절된다 | 시험 셋 통과 |
| C2b | 시계 모듈 화면 | `schema.graphql`, `lib/graphql_patchbay.ml`, `dashboard/src/workspaces/lanes/` | 없다 | 브라우저 실측 |
| C3 | `read_ref`, `compose_from_refs`, pin `cable_ref` | `lib/lane_addon/lane_addon_host_request.ml(i)`, `lane_addon_runtime.ml`, `lib/patchbay_fusion_brief.ml(i)`, `lib/addon_records/addon_records_pin.ml(i)`, `lib/operator_quiz/`, `lib/operator_quiz_worker/`, `addons/operator-quiz/lane.toml`, `docs/` | (1) 동작 본문에 없는 포인터는 `not_allowed` 다. (2) Board 글 포인터는 글과 SHA-256 을 준다. (3) 그 글로 만든 질문의 인용 확인이 그 블롭을 본다 | 시험 셋 통과 |
| C4 | `patchbay = true`, `out.exact:<o>`, `in.exact:<o>`, `Exact_request_ref`, 채운 쪽 기록 | `lib/runtime/` 의 exact 표 읽기, `lib/lane_addon/lane_addon_exact.ml(i)`, `lib/patchbay_stage/patchbay_first_class.ml(i)`, `lib/patchbay/patchbay_producer.ml(i)`, `lib/patchbay_fusion_brief.ml`, `lib/graphql_patchbay.ml`, `docs/` | (1) walk 답이 스키마에 맞으면 `Answered` 이고 채운 쪽이 walk 다. (2) 두 번째 채움은 아무것도 바꾸지 않는다. (3) JSON 이 아니면 `Invalid_output` 이다. (4) walk `out.failed` 는 끝난 실패다 | 시험 넷 통과 |

- 순서는 의존 순서다. A1a 의 거절 규칙이 있어야 A2 가 `out.quiz` 를 지운다. V2 는 A2 의 출력이 있어야 연다. A3 은 V2 가 연 출력을 쓴다. C1 은 A1a 의 `cabled` 를 쓴다. C2 의 시험은 C1 의 케이블 `compose` 를 쓴다. C3 은 C1 의 케이블 갈래를 쓴다.
- B, D1, D2, C4 는 앞 층에 기대지 않는다. 표의 자리는 묶어 넣기 좋은 순서다.
- 스택은 짧게 나눈다. 넷이다: V1·A1a·A1b·A2 / V2·A3 / B·D1·D2 / C1·C2a·C2b·C3·C4.
- 층마다 시작하기 전에 그 층이 닫는 것과 남은 일을 다시 견준다.

## 5. 운영자가 할 일

### V1 뒤

- 할 일은 없다. 같은 선언이 같은 설치 ID 로 `Operator_only` 가 된다.
- Keeper 가 만든 퀴즈 예약은 거절된다. 운영자 자격으로 다시 만든다(`POST /api/v1/tools/masc_schedule_lane_act_create`, `docs/guides/operator-quiz.md:106`).
- 이의는 대시보드 `quiz/questions` 행의 「Dispute this grade」로 건다. Keeper 는 더 못 보낸다.
- 퀴즈 출력을 Keeper 에게 보내던 옛 구독은 「읽을 수 없음」만 전한다. 구독은 Keeper 권한으로 읽는다(`lib/lane_addon/lane_addon_subscription.ml:270~274`). 지운다.

### A1a·A2 뒤: `out.quiz` 와 울리지 않던 잭

- 새 masc 를 깔면 설치가 `masc carried-addon-setup --declared` 를 다시 불러 새 revision 의 패키지 폴더를 쓴다(`docs/guides/operator-quiz.md:140`). 선언은 고치지 않는다.
- 이 잭을 부르는 저장된 패치는 거절된다. 호환 경로는 없다.
  - `addon:<run>/<설치>.out.quiz`
  - exact output 잭: `out.author`, `out.grade`, trpg-table 의 `out.narrate`, candle-appraiser 의 exact output
  - 동작 도구 이름과 내보낸 도구 이름의 잭: `in.act:lane_act`, `out.action_completed:lane_act`, `out.action_completed:trpg_*` 같은 것
- 운영자가 보는 것: Lanes → Workflows → Patchbay 의 패치 목록에 그 패치가 「거절됨」으로 있다. 사유는 `Refused_addon_jack` 이고 잭 이름이 적혀 있다. 엔진은 그 패치의 케이블을 하나도 돌리지 않는다.
- 운영자가 할 일: 케이블의 `from` 을 새 출력(`out.review`, `out.scorecard` 등)으로 바꾸거나 케이블을 지우고 저장한다. 서버는 파일을 고쳐 쓰지 않는다.

### C1 뒤

- 케이블로 출제하려면 `[binding]` 에 `cabled_questions` 를 적는다. 적지 않으면 케이블 `compose` 는 거절되고 이유가 장부에 남는다.

### C2 뒤

- 운영자 자격으로 `masc.patchbay_clock` 예약을 만든다.
- 운영자 권한 패치에 `clock:<예약 id>.out.tick` → `addon:<run>/<설치>.in.act:compose` 를 긋는다.
- 시계로 옮기면 같은 시각의 `masc.lane_act` `compose` 예약을 취소한다. 두면 하루에 두 번 낸다.

### C4 뒤

- `runtime.toml` 의 그 exact 표를 `patchbay = true` 로 바꾸고 `slots` 를 지운다.
- 운영자 권한 패치에 `out.exact:grade` → `walk:<grader>.in.run`, `walk:<grader>.out.answered` → `in.exact:grade`, `walk:<grader>.out.failed` → `in.exact:grade` 를 긋는다.

옮길 데이터는 없다. 퀴즈 로그 형식은 바뀌지 않는다. V2 의 `topics` 행은 다음 관찰이 새 모양으로 다시 낸다.

## 6. 열린 질문

1. 주제 이름을 모든 Keeper 에게 보여도 되나.
   - `scorecard` 의 `miss_topics` 와 `topics` 의 행 id 는 author 모델이 기록을 읽고 붙인 이름이다. 인용문은 아니다. 그래도 `internal`·`direct` 글을 읽게 한 설치에서는 그 글이 무엇에 관한 것인지 드러낼 수 있다.
   - 제안: 정한 대로 연다. 안내서의 `visibilities` 설명(`docs/guides/operator-quiz.md:57`)에 「주제 이름은 열린 출력으로 Keeper 에게 보인다」를 더한다.
2. `patchbay = true` 표를 다시 slot 으로 바꾸면 기다리던 요청은 어떻게 되나.
   - 지금 exact 요청은 lane 이 설정되지 않았으면 끝나지 않은 시도로 남고, 정해진 호스트 사건에 다시 시도한다(`docs/rfc/RFC-operator-quiz-lane.md:386`, `lib/lane_addon/lane_addon_exact.mli:5~8`).
   - 제안: Patchbay 로 넘긴 요청도 끝나지 않은 시도로 둔다. 표가 slot 으로 바뀐 뒤의 호스트 사건에 slot 으로 부른다. 그 뒤 늦게 온 walk 답은 먼저 끝난 결과 때문에 아무것도 바꾸지 않는다.
3. 아무 케이블도 받지 않는 `out.exact:<o>` 는 어떻게 보이나.
   - 요청은 끝나지 않는다. 시간이 지나도 죽이지 않는다(`docs/constitution.xml:192` 의 `no_wall_clock_death`). 서술형 답은 `awaiting_judgment` 로 남고, 그 질문의 이의도 기다린다(`operator_quiz_session.mli:61~67`).
   - 제안: Lane 의 호스트 요청 화면과 퀴즈의 `grading` 칸에 「Patchbay 를 기다림」을 그대로 보인다. 막는 장치는 두지 않는다.
