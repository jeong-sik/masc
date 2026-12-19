---
rfc: "the-operator-quiz-runs-on-patchbay-cables-and-only-the-operator-reads-its-answers"
title: "운영자 퀴즈는 Patchbay 케이블로 움직이고, 답과 정답은 운영자만 읽는다"
status: Draft
created: 2026-12-19
updated: 2026-12-20
author: vincent + claude
supersedes: []
superseded_by: null
related: ["operator-quiz-lane", "a-patch-cable-connects-named-jacks-across-modules", "an-add-on-act-runs-at-most-once-and-its-ledger-records-what-the-worker-did", "every-add-on-worker-runs-in-ocaml-and-calls-the-extracted-proofs", "a-patch-cable-runs-a-named-keeper-walk", "patchbay-stages-first-class-modules-across-bays"]
---

# RFC: 운영자 퀴즈는 Patchbay 케이블로 움직이고, 답과 정답은 운영자만 읽는다

## 0. 요약

- 운영자 퀴즈(`operator-quiz`)는 Patchbay 에 잭 하나(`out.quiz`)로만 닿는다. 기록·예약·출제·채점·질문은 선언, `runtime.toml`, Schedule 안에 고정돼 있다.
- 지금은 어느 Keeper 나 퀴즈 출력을 읽는다. 그 출력에 운영자의 답과 정답이 있다(§1.4).
- 이 RFC 는 먼저 읽기 범위를 고친다. 기록 권한을 가진 설치는 운영자만 읽는다.
  - 이 규칙은 기록 권한에서 나온다. 기록 권한은 선언에도, 보관된 바인딩 기록에도 적혀 있다(§3.1).
  - 그래서 V1 전에 `Shared` 로 적힌 옛 기록도 같은 규칙으로 좁혀 읽는다.
- 그다음 네 묶음을 층으로 넣는다.
  - A 보이게: 출력을 lane 하나에 하나씩 일곱으로 나눈다. 카드에서 울리지 않는 잭을 지운다. 기록 권한과 `author`·`grade` slot 을 카드에 보인다. 코치 Keeper 에게 결과를 보내는 운영자 패치를 안내서에 싣고, 같은 패치를 템플릿으로 싣는다. 템플릿을 적용할 때 walk 를 맡을 운영 Keeper 를 고른다.
  - B 알림: 퀴즈 질문이 대시보드 Inbox, 데스크톱 알림, Web Push 로 간다.
  - C 케이블로 움직이기: 케이블이 `compose` 를 보낸다. 시계 모듈이 예약을 맡는다. 케이블이 가리키는 기록을 재료로 읽는다. walk 가 `author`·`grade` 를 채운다.
  - D 증명: 세션과 채점의 상태 기계를 Rocq 로 증명한다. 워커는 뽑은 함수를 부른다.
- walk 가 `author`·`grade` 를 채운다(§3.4 C4). 사용자 결정(2026-12-20)이다.
  - `runtime.toml` 에 표가 없는 exact output 의 요청이 `out.exact:<출력>` 으로 울린다. walk 의 끝이 `in.exact:<출력>` 으로 돌아와 그 요청을 채운다.
  - 고리 법칙은 짝지은 답만 받는다. `in.exact` 로 가는 배달은 일을 시작하지 않는다. 그 답은 요청의 지금 울림이 시작한 walk 의 끝일 때만 요청을 채운다. 다른 답은 아무것도 바꾸지 않는다.
  - 울림은 번호마다, 서버 프로세스마다 한 번이다. walk 가 막히거나 실패하면 결과가 아니다. 번호가 하나 늘고 다음 호스트 사건에 다시 울린다.
  - 울림을 듣는 walk 는 세 끝을 모두 `in.exact` 에 긋는다. 빠지면 켤 때 거절된다.
  - Fusion 은 채우지 않는다. Fusion 의 답은 자유 글이다(`docs/constitution.xml:177`).
  - 채점 요청은 Keeper 에게 가지 않는다. walk 는 세션 없이 돌고 Keeper 이름으로 아무것도 적지 않는다.
- Keeper 에게 여는 퀴즈 출력은 없다. 코치 Keeper 는 운영자가 골라 보낸 것만 받는다. 운영자 패치나 운영자의 증거 전달이다(§3.1).
- `out.quiz` 는 지운다. 호환 경로는 없다. 그 잭을 부르던 케이블은 울리지 않고, 같은 패치의 다른 케이블은 그대로 돈다(§3.2 A1, §5).
- 새로 더하는 것과 그 자리. 각각 없으면 무엇을 못 하는지 §3 에 적는다.
  - 패키지 키 하나(`[world.actions] cabled`), 바인딩 키 하나(`cabled_questions`).
  - 예약 종류 하나(`masc.patchbay_clock`)와 모듈 하나(`clock:<id>`), 잭 하나(`clock:<id>.out.tick`).
  - 호스트 요청 하나(`read_ref`), 대기 목록 하나(`Installation_questions`).
  - 권한 거절 셋. 셋 다 「누가 운영자 권한으로 무엇을 하는가」라는 사실을 지킨다.
    - Keeper 가 만드는 `masc.patchbay_clock` 예약은 거절한다(§3.4 C2). 시계는 운영자 패치의 동작이 언제 도는지 정한다. Keeper 가 만들면 운영자 권한 동작의 때를 Keeper 가 정한다.
    - `Operator_only` 가 아닌 설치의 `read_ref` 는 `not_allowed` 다(§3.4 C3a). 이 읽기는 운영자 권한이다. 받아 주면 Keeper 가 못 읽던 글이 Keeper 가 읽는 행으로 나간다.
    - 운영자 권한이 없는 패치는 `in.exact` 에 꽂지 못한다(§3.4 C4a). 채우기는 워커가 받는 모델 답을 정한다. Keeper 패치가 꽂으면 Keeper 가 채점 결과를 정한다.
  - 오래 남는 칸의 새 값 하나: 인용 pin 종류 `cable_ref`(§3.4 C3b). pin 은 퀴즈 로그에 적히고 다시 읽힌다(`lib/addon_records/addon_records_pin.mli:1~4`). 이것이 없으면 케이블 재료로 만든 질문이 무엇을 인용했는지 기록에 남지 않고, 인용 확인이 그 바이트를 다시 보지 못한다.
  - C4 의 잭 둘(`out.exact:<출력>`, `in.exact:<출력>`), 포인터 종류 하나(`Exact_request_ref`), 사실 하나(`Addon_exact_requested`). 이것이 없으면 요청을 walk 에 넘기고 답을 그 요청에 돌려줄 길이 없다. `out.all` 은 이 사실을 듣지 않는다(§3.4 C4a).
  - exact 기록의 새 시도 둘(§3.4 C4d). 기록은 워커가 받은 결과를 누가 정했는지 적는 증거다.
    - `Rang { ring; incarnation }`: 이 프로세스가 그 번호의 울림을 walk 에 넘겼다. 이것이 없으면 넘긴 요청과 아무도 받지 않은 요청이 기록에서 같다. 그러면 사이클마다 다시 울려 확인해야 한다.
    - `Filled { ring; by; final }`: walk 의 끝이 결과를 정했다. 이것이 없으면 walk 가 채운 결과와 slot 결과를 기록이 가르지 못한다.
  - exact 기록의 새 「끝나지 않음」 까닭 `Walk_unanswered { ring; by; ending }`(§3.4 C4d). walk 가 막혔거나 실패했거나 답 파일이 없다. 이것이 없으면 그 끝을 `invalid_output` 결과로 적어야 한다. 그러면 기록이 모델이 틀린 답을 냈다고 거짓을 말하고, 요청은 다시 시도되지 않는다. 보이기만 하는 `Walk_awaited` 는 기록에 적지 않는다.
  - passage 의 새 수신자 하나(`Addon_exact_fill`)와 새 「안 보냄」 까닭 셋(`Exact_request_absent`, `Exact_request_settled`, `Not_its_rings_reply`). passage 는 케이블마다 무엇이 일어났는지 적는 증거다. 이것이 없으면 아무것도 바꾸지 않은 답이 보낸 답과 같아 보인다.
  - walk 법칙의 새 규칙 하나(`Exact_end_unreplied`, §3.4 C4c). 울림을 듣는 walk 가 끝 하나를 `in.exact` 에 긋지 않으면 켤 때 거절한다. 이것이 없으면 그 끝으로 끝난 요청이 영원히 기다린다.
  - 새 읽기 하나. walk 와 Fusion 이 `Exact_request_ref` 로 exact 요청 글(`system`, `messages`, 스키마)을 읽는다(§3.4 C4b). 두 모듈은 운영자 권한 패치에만 둔다. 채점 요청에는 정답과 운영자의 답이 있다. 이 글은 Keeper 에게 가지 않는다(§3.4 C4 「노출」).
  - 새 Gate, 새 바인딩 기록 칸, 새 설정 키, 새 템플릿 카드 키는 없다. 누가 채우는지는 `runtime.toml` 의 표가 이미 말한다(§3.4 C4). 템플릿의 walk 주인 고르기는 템플릿 패치에 walk 가 있는지로 뜬다. 템플릿 적용에도 서버 검사를 더하지 않는다. walk 의 주인은 켤 때 지금 법칙이 본다(§3.2 A4).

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
- `Shared` 는 인증하지 않은 호출자까지 누구나 읽는다(`:425~426`). Keeper 자격의 Lane 권한은 `Keeper <이름>` 이다(`lib/mcp_server_eio_execute.ml:24~27`).
- 그래서 어느 Keeper 나 `masc_lane_slice` 로 이것을 읽는다.
  - `quiz/questions` 의 운영자 답(`response`), 정답(`key`), 출처 인용문(`lane.toml:103~105`).
  - `quiz/review` 의 같은 칸(`lane.toml:82~85`).
  - `quiz/topics` 의 `open_debt_items[].sources` 인용문(`lib/operator_quiz/operator_quiz_rows.ml:174~175`).
- 인용문은 기록 권한으로 읽은 글의 바이트다. `internal`·`direct` 글일 수 있다(`lane.toml:52~57`).
- 아직 못 맞힌 항목은 다시 나온다. 퀴즈 코드는 인용문이 답을 알려 줄 수 있다고 적는다(`lib/operator_quiz/operator_quiz_projection.mli:45~47`). 그래서 `topics` 의 인용문은 다음 질문의 답이다.
- 질문 목록도 그렇다. 길이 둘이다.
  - REST `/api/v1/lane-addons/asks` 는 `Read_auth` 다(`lib/server/server_routes_http_routes_lane_addons.ml:1125`). `Read_auth` 는 읽을 수 있는 모든 역할이 가진 `CanReadState` 다(`lib/auth_gate.ml:155~160`).
  - GraphQL `Query.laneAddonAsks` 도 `CanReadState` 다(`lib/graphql_api.ml:214`).
  - 둘 다 `Lane_addon_runtime.installation_questions` 로 모든 선언의 질문을 읽는다(`server_routes_http_routes_lane_addons.ml:936~937`, `lib/graphql_lane_addons.ml:2079`). 읽는 사람을 가리지 않는다.
  - 답은 질문 행의 `resolution` 에 있다(`server_routes_http_routes_lane_addons.ml:926~934`, `graphql_lane_addons.ml:2102`).
- Keeper 가 이미 읽은 것은 되돌릴 수 없다.

## 2. 목표와 하지 않는 것

목표.

- 퀴즈 출력은 운영자만 읽는다. Keeper 에게 가는 것은 운영자가 골라 보낸 것뿐이다.
- 퀴즈의 입력과 출력이 Patchbay 의 잭으로 보인다. 울리지 않는 잭은 없다.
- 케이블 하나로 출제를 시키고, 시계로 예약하고, 재료를 넣는다.
- 케이블이 보낸 출제도 Rack 계약 안에 있다.
- 퀴즈 질문은 다른 운영자 질문처럼 운영자를 찾아간다.
- 세션·채점 규칙을 Rocq 로 증명하고, 워커는 그 함수를 부른다.
- walk 가 exact output 을 채운다. 고리 법칙은 짝지은 답만 받는다.
- 코치 패치를 템플릿 하나로 적용한다. walk 를 맡을 운영 Keeper 는 적용할 때 고른다.

하지 않는 것.

- Slack 으로 답하기. 답은 운영자 신원으로 와야 하고, Keeper 가 대신 답할 수 없다. 설계가 따로 필요하다.
- `masc_schedule_lane_act_create` 를 지우기. `export` 처럼 케이블로 못 보내는 동작이 이 예약을 쓴다.
- `binding.sources` 열기. 퀴즈는 다른 설치의 출력을 읽지 않는다. 재료는 C3 의 케이블 길로 넣는다.
- 옛 구독(`Lane_addon_subscription`) 기능을 지우기. 케이블 RFC 의 일이다. V1 뒤 퀴즈 구독을 지우는 일은 §5 에 있다.
- 문제 품질 판정. 증명은 규칙만 본다.
- 이미 Keeper 가 읽은 답을 되돌리기. V1 전에 Broadcast 로 낸 증거도 그대로 둔다.
- Fusion 이 `author`·`grade` 를 채우기. Fusion 의 답은 자유 글이다(§3.4 C4).
- 워커가 내는 exact 요청의 총수나 한 요청의 울림 수에 상한이나 쉬는 시간을 두기. slot 길에도 없다. 퀴즈의 상한은 D 가 증명한다(§3.4 C4c).
- 패키지 선언으로 퀴즈 출력 일부를 Keeper 에게 열기. 까닭은 §3.1 「Keeper 에게는 운영자가 고른 것만 간다」에 있다.
- 선언에 없는 잭을 부르는 패치를 거절하기. 그 케이블은 울리지 않을 뿐이다(§3.2 A1).

## 3. 설계

### 3.1 읽기 범위

#### V1. 기록 권한을 가진 설치는 운영자만 읽는다

규칙: 바인딩 객체에 `records` 키가 있으면 그 설치의 범위는 `Operator_only` 다.

- 규칙은 함수 하나로 둔다: `narrow_by_records ~binding visibility`.
  - `binding` 이 객체이고 `records` 키가 있으면 `Operator_only` 를 준다. `Operator_only` 는 가장 좁은 범위라 무엇과 합쳐도 이 값이다.
  - 객체이고 그 키가 없으면 `visibility` 를 그대로 준다.
  - 객체가 아니면 오류다.
- 키가 있는지만 본다. 기록 권한의 문법은 읽지 않는다.
  - 호스트는 이미 같은 사실로 주인을 가른다. `records` 키가 있으면 운영자 선언만 받는다(`lib/lane_addon/lane_addon_records.ml:101~104`).
  - 기록 권한의 문법은 닫힌 종류와 정확한 키를 요구한다(`:55~87`). 문법을 읽어 범위를 정하면, 나중에 그 문법을 hard cut 할 때 옛 기록이 범위를 읽을 수 없는 기록이 된다.
  - 그런 기록이 떼어지지 않은 채 남으면 같은 선언은 붙지 않고 기다린다(`lane_addon_runtime.ml:4109~4111`, `:6441`). 문법을 고쳤을 뿐인데 퀴즈가 멈춘다.
  - 키만 보면 문법이 바뀌어도 옛 기록은 그대로 `Operator_only` 로 읽힌다.
  - `records = []` 도 `Operator_only` 다. 퀴즈 스키마는 하나 이상을 요구하므로(`lane.toml:47`) 퀴즈에는 이 경우가 없다. 다른 패키지라면 범위가 좁아질 뿐이다.
- 이 함수를 두 곳이 부른다.
  - 선언: `installation_visibility`(`lane_addon_runtime.ml:4029~4042`)가 `d.binding` 으로 부른다. `shared_storage` 와 같은 갈래다.
  - 보관된 바인딩 기록: 아래 `effective_visibility` 가 기록의 `binding` 칸으로 부른다.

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

선언의 범위는 `installation_visibility` 에서 나와 카드와 살아 있는 인스턴스까지 간다(`:4044~4075`, `:6492~6493`). 그것만으로는 두 길이 열려 있다. 옛 인스턴스의 기록과 질문 목록이다. 그래서 고치는 곳은 셋이다.

- `installation_visibility`: 위 규칙.
- 보관된 바인딩 기록을 읽는 `effective_visibility`: 아래.
- 질문 목록을 읽는 `installation_questions`: 아래.

#### V1. 보관된 바인딩은 그 기록에 적힌 기록 권한으로 읽는다

- `masc_lane_slice` 는 보관된 바인딩마다 그 기록에 적힌 범위로 읽는다(`:3935`).
- 서버가 다시 뜰 때마다 퀴즈는 새 인스턴스로 붙는다. V1 전의 기록은 `visibility` 가 `shared` 다.
- 그래서 `installation_visibility` 만 고치면 옛 질문 행은 계속 `Shared` 로 읽힌다.

규칙: 보관된 바인딩 기록의 범위는 `effective_visibility fields` 다.

- 기록의 `visibility` 칸을 읽는다(`visibility_of_fields`, `:415~424`).
- 기록의 `binding` 칸에 `narrow_by_records` 를 건다. 기록은 바인딩을 그대로 적는다(`entry_fields_with` 의 `"binding", e.binding`, `:695`).
- 그래서 기록 권한이 있는 기록은 언제 적혔든 `Operator_only` 로 읽힌다.
- `binding` 칸이 없거나 객체가 아니면 `Visibility_invalid` 다. 범위를 읽을 수 없는 기록과 같은 대접을 받는다(`:621~633`, `:6466~6477`).
- 저장된 바인딩 기록은 모두 `binding` 칸을 가진다. 읽기 권한 칸이 생기기 전의 기록을 담은 시험 fixture 도 그렇다(`test/fixtures/lane_addon_bindings_without_read_authority/*.json`).

이 함수를 고른 까닭.

- 새 칸을 더하지 않는다. 기록마다 이미 있는 사실에서 끌어낸다.
- 옛 모양을 읽는 reader 가 아니다. 새 기록과 옛 기록에 같은 규칙이 걸린다. V1 뒤의 새 기록은 `operator` 로 적히고 기록 권한도 있으니 결과가 같다.
- 이것이 없으면 옛 행의 답과 정답이 계속 열린다. 누가 읽을 수 있느냐는 durable truth 가 깨진다.

고르지 않은 것.

- 「자기 범위와 같은 주인의 가장 새 바인딩 범위 가운데 좁은 쪽」.
  - 정리 규칙의 묶음은 `(id, source_path, revision)` 이다(`lane_addon_superseded.ml:43~44`). 선언 revision 은 패키지의 거의 모든 칸을 담는다(`lane_addon_config.mli:76~80`).
  - A2 가 패키지 revision 을 올리면 옛 기록은 다른 묶음이 된다. 그 묶음의 가장 새 바인딩은 `Shared` 인 옛 기록이다. 그래서 좁혀지지 않는다.
  - 선언을 고치거나, V1 전에 끄거나 지워도 같다.
- 옛 인스턴스를 지우는 hard cut. 운영자가 지우기 전까지는 열려 있다. 정리 규칙은 범위가 다른 기록을 지우지 않고 남긴다(`lane_addon_superseded.mli:34~38`).

이 함수를 거치는 자리. `rg -nw "visibility_of_fields|read_authority" lib/` 로 모두 찾았다(`399cad3b8f4`). `lib/keeper/` 와 `lib/verification_authority_tools.ml` 의 `read_authority` 는 샌드박스 읽기 권한이라는 다른 타입이다.

- `read_authority`(`:600~614`)가 `effective_visibility` 를 돌려준다. 그래서 이것을 거치는 자리는 따라온다.
  - `parse_retained_binding`(`:621~633`)의 `read_visibility`: `slice`(`:3935`), `snapshot` 의 지난 인스턴스(`:3867`), 브라우저 상태(`:3316`), 정리 계획(`superseded_binding`, `:4140`).
  - `authorize_retained_read`(`:663~679`): 구독(`lane_addon_subscription.ml:233`, `:237`), Patchbay 증거 읽기(`lib/patchbay_addon_evidence.ml:196~198`).
  - 보관 기록 목록(`retained_inventory_instance`, `:3339`).
- `visibility_of_fields` 를 바인딩 기록에 바로 거는 자리는 `effective_visibility` 로 바꾼다.
  - Observe·Action_status·Detach·Restart·Act·Retain 의 앞 검사(`:5833~5844`). 저장된 기록을 읽는 갈래다. 살아 있는 인스턴스는 `e.visibility` 를 읽는다.
  - Evidence 의 `freeze_with_visibility`(`:5903~5918`). `masc_lane_evidence` 가 이 길이다. 행과 보관된 원문을 Keeper 에게 발행한다(`lane_addon_store.mli:436~440`).
  - `preserve_state_owner`(`:4096`). 결과는 같다. `Operator_only` 는 무엇이든 덮는다(`:857~860`).
  - `owner_from_retained_bindings`(`:5686`, `:5693`). 결과는 같다. 기록 권한은 운영자 권한으로 읽는 선언만 가지므로(`:4317~4322`), `Keeper_only` 와 같이 붙지 않는다(`:4299~4302`).
  - 선언 적용의 `retained_visibility`(`:6453~6490`). 지난 기록(`:6458~6459`)과 읽지 못한 기록(`:6471`) 둘 다다.
- 바꾸지 않는 자리는 Broadcast 기록 하나다(`:5634`). 바인딩 기록이 아니다. 거기 적힌 범위는 증거를 낼 때 `freeze_with_visibility` 가 구한 값이다. V1 뒤에 낸 퀴즈 증거는 `operator` 로 적힌다. V1 전에 낸 증거는 이미 나갔다(§2).
- V1 전에 퀴즈 출력을 `lane_output` 소스로 받은 소비자가 있었다면, 그 보관 기록은 `records` 키가 없어 좁혀지지 않는다. 출하 패키지 가운데 그런 소비자를 만들 수 있는 것은 없다. binding 스키마가 있는 패키지는 `sources` 를 비우거나(`maxItems: 0`) 자기 파일 하나만 받는다(`addons/vst-phrase/lane.toml:34~40`). V1 뒤의 새 읽기는 `resolve_lane_output` 이 거절한다(`lane_addon_runtime.ml:912~915`).

선언 적용이 멈추지 않는다.

- 선언 적용은 같은 `(id, source_path, revision)` 의 살아 있는 인스턴스와 지난 기록의 범위를 모은다. 둘 이상이면 `Records_unsettled` 로 선언을 붙이지 않는다(`:6453~6490`).
- `installation_visibility` 만 고치면 이렇게 된다.
  - V1 뒤 첫 적용은 지난 `shared` 기록에서 `Shared` 를 얻고, 새 인스턴스를 `Operator_only` 로 붙인다.
  - 다음 적용은 `[Shared; Operator_only]` 를 모은다. 선언이 「ambiguous retained ownership」으로 멈춘다(`:6490`).
- 지난 기록도 `effective_visibility` 로 읽으면 모은 값은 `[Operator_only]` 하나다. 선언은 그대로 붙는다.

옛 인스턴스는 보통 정리 대상이 된다.

- 정리 계획은 같은 묶음 대표와 범위가 다른 기록을 남긴다(`lane_addon_superseded.ml:90~91`). 비교하는 값은 `read_visibility` 다(`:4140`).
- 이제 옛 기록과 새 대표가 둘 다 `Operator_only` 다. 옛 기록은 다른 기록과 같은 조건으로 지울 대상이 된다. 놓여났고, 살아 있지 않고, 대표가 아니어야 한다(`lane_addon_superseded.ml:77~91`).
- 묶음마다 가장 새 기록 하나는 대표라서 남는다(`lane_addon_superseded.mli:48~53`). 그 기록도 `Operator_only` 로 읽힌다.

A2 가 revision 을 올려도 같다.

- A2 는 패키지 revision 을 올린다. 선언 revision 도 바뀐다(`lane_addon_config.mli:76~80`).
- 옛 기록은 다른 묶음이 된다. `effective_visibility` 는 묶음을 보지 않는다. 기록 권한이 기록 안에 있으므로 옛 기록은 그대로 `Operator_only` 다.
- 새 revision 의 첫 적용은 같은 revision 의 기록이 없다. 그래서 선언에서 범위를 구한다(`:6488~6489`). 그 값도 `Operator_only` 다.
- 선언을 끄거나 지우거나 id 를 바꿔도 같다. 이 규칙은 선언을 다시 읽지 않는다.

#### V1. 질문 목록도 좁힌다

- `Lane_addon_runtime.installation_questions` 가 `~access` 를 받는다. 호출자가 읽는 선언의 질문만 돌려준다. 판정은 `reads_declaration`(`lane_addon_runtime.ml:797~801`)이다.
- 거르는 일을 이 함수 안에 둔다. 그래서 길마다 결과가 다를 수 없다.
  - REST `asks_payload`(`server_routes_http_routes_lane_addons.ml:936~937`)는 `read_context`(`:93~96`)의 권한을 넘긴다.
  - GraphQL `laneAddonAsks`(`graphql_lane_addons.ml:2079`)는 `auth.access` 를 넘긴다. 같은 파일의 `run_inspect` 가 이미 쓰는 값이다(`:1858`).
  - B 의 알림 목록은 `Operator_configuration` 을 넘긴다(§3.3).
- 지운 선언의 질문은 `m.configuration_visibility` 에 없다(`:6192`). 그래서 운영자만 본다.

V1 뒤에 바뀌는 것.

- Keeper 는 퀴즈를 못 읽고, `dispute` 도 못 보낸다. Act 는 설치를 읽을 수 있어야 한다(`lane_addon_runtime.ml:5835`, `:5839~5844`). 운영자는 대시보드의 행 동작으로 이의를 건다(`lane.toml:115~118`).
- Keeper 의 `masc_lane_observe`·`masc_lane_action_status`·`masc_lane_evidence` 도 거절된다. 옛 인스턴스도 같다.
- Keeper 의 `masc_lane_slice` 는 오류 없이 퀴즈 행을 빼고 답한다. 읽을 수 없는 기록은 건너뛴다(`:3935~3936`). Keeper 에게는 퀴즈가 없는 것처럼 보인다.
- `compose`·`export` 를 부르라는 Keeper 지시문은 더 돌지 않는다. 부를 때마다 읽을 수 없는 설치라는 거절로 끝난다.
- Keeper 가 만든 퀴즈 예약은 회차마다 거절된다. 예약은 만든 사람의 권한으로 돈다(`server_schedule_consumers.ml:764~769`). 거절은 그 회차의 실패로 끝나고, 다음 회차도 같다(`:771~791`).
- Patchbay 카드는 운영자에게만 퀴즈를 보인다. 카드가 보이는 설치는 이미 읽는 사람의 권한으로 거른다(`graphql_patchbay.ml:1635~1636`).
- 운영자 권한 패치의 walk·Fusion 은 퀴즈 출력을 읽는다. 그 읽기는 운영자 권한이다(`lib/patchbay_addon_evidence.ml:196~198`). 운영자가 그 결과를 Keeper 에게 보내는 케이블을 그으면 그것은 운영자의 선택이다.

남는 것은 때(timing)다. 이 RFC 는 이것을 받아들인다.

- Patchbay 사건은 포인터만 싣고 내용은 싣지 않는다(`lib/patchbay_addon_host.ml:282~307`). 출력 사건은 설치의 범위를 보지 않고 울린다.
- Keeper 도 운영자 권한이 없는 패치를 저장한다. `savePatch` 는 `CanBroadcast` 이고(`lib/graphql_api.ml:232`) Worker 역할이 이것을 가진다(`lib/types/types_auth.ml:291~294`). 퀴즈 출력에서 자기 inbox 로 케이블을 그으면 세션이 열린 때와 답이 들어온 때를 안다.
- 질문 신호 `lane_addon_asks_changed` 도 선언 id 만 싣고, 받는 사람을 거르지 않는다(`lib/lane_addon/lane_addon_ask_broadcast.ml`, `lib/sse.ml:347~348`).
- 받아들이는 까닭: 때는 답·정답·인용문을 말하지 않는다. 내용은 읽는 자리에서 막는다. 지금 `shared_storage` 로 좁힌 설치도 같은 처지다. 막으려면 Patchbay 가 모든 패키지의 사건을 패치 권한으로 걸러야 한다. 이 RFC 밖의 일이다.

V1 은 Lane 의 읽기 길만 닫는다. 파일을 직접 읽는 길은 다른 경계에 기댄다.

- Lane 저장소는 서버의 `.masc` 아래에 있다(`lib/lane_addon/lane_addon_store.ml:20~21`).
- 「Keeper 의 내장 도구는 자기 작업 폴더만 읽는다」 RFC(#60797, `docs/rfc/RFC-a-keeper-built-in-tool-reads-only-its-own-folder.md`)는 공식 클라이언트의 내장 도구가 지금 `.masc` 아래도 읽는다고 적는다(`:13~16`). 호스트에서 도는 Keeper 가 그렇게 읽으면 V1 을 돌아간다.
- 그 RFC 가 이 길을 닫는다. 사용자 결정(2026-12-19)이고, 막을 수 없는 런타임은 내장 읽기를 받지 못한다.
- 그 RFC 의 층 1(Claude Code, #60798)은 main 에 있다. Codex·ACP·타입 선언 층은 아직이다. 그 층들이 들어가기 전에는 이 길이 열려 있다.
- 그래서 V1 의 「운영자만 읽는다」는 그 경계가 모든 런타임에 들어간 뒤에 온전히 참이다. 이 RFC 는 그 경계를 다시 만들지 않는다.

#### Keeper 에게는 운영자가 고른 것만 간다

V1 뒤 퀴즈 출력은 모두 운영자만 읽는다. 패키지 선언으로 일부를 Keeper 에게 여는 길은 두지 않는다. 처음 방향은 「답이 없는 출력만 따로 연다」였다. 아래 까닭으로 바꿨다.

- 열 후보는 `scorecard` 와 `topics` 였다. 둘 다 답·정답 칸이 없다.
- 그래도 두 행에는 기록 권한으로 읽은 글에서 나온 말이 있다.
  - `scorecard` 의 `miss_topics` 와 `topics` 의 행 id 는 주제 이름이다(`lane.toml:74~80`). author 모델이 기록을 읽고 붙인 자유 글이다.
  - 기록은 Board `internal`·`direct` 글일 수 있다(`lane.toml:52~57`). 주제 이름은 그 글이 무엇에 관한 것인지 말한다.
  - `topics` 행은 인용문도 싣는다(`operator_quiz_rows.ml:174~175`).
- 패키지가 「이 출력에는 비공개 글이 없다」고 약속할 수 없다. 모델이 쓴 글이 무엇을 옮길지 코드가 정하지 못한다.
- 그래서 무엇을 Keeper 에게 보낼지는 운영자가 고른다. Keeper 에게 가는 길은 운영자가 고른 것뿐이다.
  - 운영자 패치(§3.2 A3): walk 가 읽고 답 글을 보낸다.
  - 운영자의 `masc_lane_evidence` 전달: 운영자가 행을 골라 Keeper 하나나 Broadcast 로 보낸다(`lane_addon_runtime.ml:5859~5867`, `:5903~5918`). 지금도 있는 길이다.

운영자 패치로 보내는 것은 읽기 권한이 아니라 투영이다.

- 운영자 권한 패치의 walk 가 퀴즈 출력을 읽는다. walk 는 사건이 가리키는 Add-on 출력을 글로 읽고(`lib/patchbay_walk_host.ml:397~398`, `lib/patchbay_fusion_brief.mli:6~12`), 그 읽기는 운영자 권한이다(`lib/patchbay_addon_evidence.ml:196~198`).
- walk 의 답 글이 사건과 함께 받는 쪽에 간다(`lib/patchbay_walk_host.ml:130~137`). 코치 Keeper 가 받는 것은 그 글뿐이다.
- 코치 Keeper 는 퀴즈 설치를 읽을 권한을 얻지 않는다. `masc_lane_slice` 는 여전히 퀴즈 행을 빼고 답한다.
- walk 를 돌리는 케이블은 운영자 권한 패치에만 둘 수 있다(`lib/patchbay_stage/patchbay_first_class.ml:631~636`, `lib/patchbay/patchbay_toml.ml:873~881`). Keeper 가 저장한 패치로는 이 길을 열 수 없다.
- 운영자가 쓰는 패치는 §3.2 A3 에 있다.

### 3.2 A. 보이게

#### A1. 잭은 패키지가 선언한 것만 내민다

호스트 규칙 둘을 바꾼다. 모든 패키지에 걸린다. 셋째 항목은 새 규칙이 아니라 지금 동작을 적은 것이다.

1. 출력 잭은 패키지의 `[world.outputs.*]` 와 webhook 포트만이다. exact output 은 뺀다(`graphql_patchbay.ml:1616~1621`). 퀴즈와 candle-appraiser, trpg-table 의 exact output 잭이 같이 빠진다. 셋 다 울린 적이 없다.
   - C4 가 exact output 마다 잭 둘을 따로 더한다. 요청이 울리는 `out.exact:<출력>` 과 답이 들어가는 `in.exact:<출력>` 이다. 출력 잭과 이름이 다르다(§3.4 C4a, 카드는 C4e).
2. 동작 잭은 패키지가 케이블로 받는다고 선언한 id 와, 선언의 webhook outbound 포트다. webhook 쪽은 지금 그대로다(`graphql_patchbay.ml:1623~1625`).

   ```toml
   [world.actions]
   tool = "lane_act"
   cabled = ["compose"]
   ```

   - `in.act:<id>` 와 `out.action_completed:<id>` 를 `cabled` 의 id 마다 하나씩 내민다.
   - 동작 도구 이름과 내보낸 도구 이름은 동작 잭이 되지 않는다(`graphql_patchbay.ml:1626~1627`).
   - trpg-table 은 `["resolve"]`, camera 는 `["request_preview", "disconnect"]` 를 적는다. 둘 다 지금 스키마가 받는 id 다.
   - dos-world 는 동작 도구가 있지만 케이블 본문을 받는 갈래가 없다. 그래서 `cabled` 를 적지 않고, 동작 잭이 사라진다.
   - signal-triggers 와 webhook 은 다르다. 동적 포트 패키지라서(`lib/lane_webhook_config.ml:41~42`) 동작 잭이 이미 선언의 webhook outbound 포트뿐이다(`graphql_patchbay.ml:1625`). 그 잭은 지금 그대로 남는다.
   - `cabled` 는 그 패키지 이름 분류기를 대신하지 않는다. 분류기는 「포트가 패키지가 아니라 선언의 webhook 에서 온다」를 가른다. `cabled` 는 패키지 동작 가운데 케이블 본문을 받는 id 를 적는다. 다른 사실이다.
   - 분류기는 Lane 설정과 webhook 경로도 쓴다(`lib/lane_addon/lane_addon_config.ml:277`, `lane_addon_runtime.ml:1001`, `lib/server/server_routes_http_routes_lane_webhooks.ml:292`). 이 RFC 는 그 분류기를 늘리지도 바꾸지도 않는다.
   - 지금 `[world.actions]` 는 `tool` 키 하나만 받는다(`lib/lane_addon/lane_addon_manifest.ml:291`). A1a 가 `cabled` 를 받게 넓힌다.
   - 지금 `Patchbay_jack_rings.Package_actions` 는 인자가 없다(`lib/patchbay/patchbay_jack_rings.mli:25`). 그래서 동작 도구가 있는 패키지의 동작 id 는 모두 울린다고 답한다(`patchbay_jack_rings.ml:142`).
   - A1a 는 `Package_actions` 가 `cabled` 의 id 목록을 갖게 바꾼다. 목록 밖의 `action_completed` 는 울리지 않는다고 답한다.
   - 퀴즈는 A1 에서 빈 목록이다. C1 이 `compose` 를 더한다.
3. 선언된 설치가 갖지 않은 출력 잭에서 나가는 케이블은 울리지 않는다. 패치는 거절하지 않는다.
   - 저장 검사는 Add-on 출력 잭이 울릴 수 있는지를 선언 없이 본다. 출력 이름이 무엇이든 울린다고 답한다(`lib/patchbay/patchbay_producer.ml:599~604`, `:788~792`). 그래서 `out.quiz` 를 부르는 패치도 저장되고 읽힌다.
   - 엔진은 서버가 돌리는 Add-on 이 알린 출력만 울린다. 런타임은 패키지 출력의 커밋만 알리고(`graphql_patchbay.ml:1607~1610`), Add-on 호스트는 출력마다 사건 하나를 만든다(`lib/patchbay_addon_host.ml:282~307`). A2 뒤 퀴즈는 `quiz` 출력을 알리지 않으므로 그 케이블에는 사건이 오지 않는다.
   - 카드는 그 케이블을 「울리지 않음」으로 그린다. 선언에 없는 출력은 울리지 않는다고 답하는 판정이 이미 있다(`lib/patchbay/patchbay_jack_rings.ml:137~139`). 화면은 그 답으로 소리 없는 잭을 고른다(`dashboard/src/workspaces/lanes/patchbay-rack.ts:1936~1939`, `:3686`).
   - exact output 잭(`out.author`, `out.grade`, trpg-table 의 `out.narrate`)과 `cabled` 밖의 `out.action_completed` 잭도 같다. 판정은 출력에 `outputs`, 동작에 1번·2번의 목록을 쓴다(`patchbay_jack_rings.ml:137~143`).
   - 들어가는 잭은 울리지 않는다. `cabled` 밖의 `in.act` 로 들어가는 케이블은 앞 잭이 울리면 동작을 보내고, Lane 이 워커 스키마로 그 동작을 거절한다(`lane_addon_runtime.ml:5326~5333`). 지금과 같다.
   - 같은 패치의 다른 케이블은 그대로 돈다. 새 Gate 는 없다.
   - `out.quiz` 는 그래도 지운다. 포트가 없어지고, 옛 이름을 새 출력으로 옮겨 읽는 길은 두지 않는다.

선언을 읽는 때와 출처.

- 카드는 GraphQL 호출마다 선언 폴더를 다시 읽는다(`graphql_patchbay.ml:1588~1595`, `:1664~1671`). 1번·2번의 잭 목록과 3번의 「울리지 않음」은 이 읽기에서 나온다.
- 엔진은 Add-on 선언을 읽지 않는다. 돌고 있는 워커가 알린 출력만 울리고, 동작은 Lane 이 워커 스키마로 본다(`lane_addon_runtime.ml:5326~5333`).
- 그래서 `lane.toml` 을 고친 뒤 선언이 다시 적용되기 전에는 둘이 어긋날 수 있다.
  - 카드는 새 동작 잭을 보이는데, 돌고 있는 워커는 아직 그 동작을 받지 않는다. 그 동작은 Lane 이 스키마로 거절하고, 장부에 실패가 남는다.
  - 카드가 「울리지 않음」으로 그린 케이블에 옛 워커가 아직 사건을 보낼 수 있다. 다시 적용하면 맞는다.

`cabled` 를 선언으로 둔 까닭.

- 동작 id 는 워커가 알린 스키마에도 있다. 그런데 그 스키마는 워커가 떠 있어야 읽힌다. 카드는 선언에서 계산한다(`graphql_patchbay.ml:1683`). 저장 검사는 선언을 읽지 않는다(§3.2 A1 의 3번).
- 퀴즈 워커는 자기 `lane.toml` 을 실행 파일에 넣는다(`lib/operator_quiz_worker/dune` 의 `ocaml-crunch` 규칙). 그래서 워커의 케이블 갈래를 같은 목록에서 만든다. 출처는 하나다.

카드에 더하는 것. 읽기 전용이다.

- 기록 권한: `source_id` 와 종류. Add-on 랙의 `record` 케이블과 같은 값이다(`addon-rack.ts:497~500`).
- exact output 마다 묶인 slot: `runtime.toml` 의 `[runtime.addon_exact_lanes.<설치>.<출력>]` 의 `slots`, `cli_slots`(`docs/guides/lane-addon-toml.md:477~491`). 표가 없으면 「묶이지 않음」이다.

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
- 서버가 다시 뜨면 행을 고르는 출력마다 한 번 울린다(`docs/guides/lane-output-ports.md:73~75`). A3 의 패치는 그때마다 walk 를 돌린다.

#### A3. 코치에게 결과를 보내는 운영자 패치

이 절은 패치의 내용과 저장 검사를 적는다. 층은 따로 두지 않는다. A4 가 이 패치를 템플릿으로 싣는 한 층이다.

- 패치 파일은 처음부터 템플릿 폴더의 `config/patch-templates/preset-study-coach/patch.toml` 이다(A4). 예시 폴더(`docs/examples/`)에 사본을 두지 않는다. 같은 스택에서 파일을 만들고 옮기는 일이 없고, 두 사본이 어긋날 일도 없다.
- 안내서 `docs/guides/operator-quiz.md` 에 「코치에게 결과 보내기」 절을 더한다. 그 파일을 가리키고 고칠 곳을 적는다. 파일을 손으로 쓰는 운영자를 위한 것이다.

```toml
[patch]
name = "공부 코치"
description = "퀴즈 점수표가 바뀌면 운영자가 고른 Keeper 의 walk 가 읽고, 코치 그룹에 할 일만 보냅니다."
enabled = false
operator_authority = true

[[walks]]
id = "study-coach"
keeper = "concierge"
tools = []
memory = "none"
instructions = """
퀴즈 점수표 행을 읽는다. 코치가 이번 주에 볼 주제와 읽을거리 종류를 짧게 쓴다.
정답, 운영자의 답, 출처 인용문은 옮기지 않는다.
"""

[[cables]]
id = "scorecard-to-coach"
from = "addon:operator-study/operator-quiz.out.scorecard"
to = "walk:study-coach.in.run"
wake = "now"

[[cables]]
id = "coach-to-group"
from = "walk:study-coach.out.answered"
to = "group:study-coaches.in.dispatch_one"
wake = "carry"
```

- `concierge` 는 운영 Keeper 이름의 예다. 운영자가 자기 운영 Keeper 이름으로 바꾼 뒤 켠다.
- 주소 `addon:operator-study/operator-quiz` 는 서버가 싣는 선언의 run 과 설치 이름이다(`docs/examples/lane-addons/operator-quiz.toml:5~7`, `patchbay_first_class.ml:169~170`). 다른 이름으로 설치했으면 그 이름으로 바꾼다.
  - 이름이 틀려도 저장은 된다. 저장 검사는 선언을 읽지 않는다(§3.2 A1 의 3번). 카드가 그 케이블을 「울리지 않음」으로 그린다.
- 예시는 `out.scorecard` 하나만 보낸다. `out.topics` 는 넣지 않는다.
  - `topics` 행의 `open_debt_items[].sources` 는 출처 인용문이다(`lib/operator_quiz/operator_quiz_rows.ml:174~175`). 못 맞힌 항목은 다시 나오고, 그 인용문이 답을 알려 줄 수 있다(`lib/operator_quiz/operator_quiz_projection.mli:45~47`).
  - 운영자가 `out.topics` 케이블을 더하면 그 투영을 알고 고른 것이다. 안내서에 이 문장을 그대로 적는다.
- walk 는 운영자가 고른 Keeper 의 런타임으로 돈다. 그 런타임이 퀴즈 출력을 읽는다. 운영자가 고른 일이다.
- 지시문은 모델에게 주는 부탁이다. 무엇이 나가는지를 코드가 보장하지 않는다. 나가기 전에 한 번 더 보고 싶으면 운영자가 검토 walk 를 더한다(`docs/rfc/RFC-a-patch-cable-runs-a-named-keeper-walk.md:38`).

저장 검사를 지나는가. 모두 지금 코드다.

- 운영자 권한: walk 를 선언하거나 `in.run` 에 꽂는 패치는 `operator_authority = true` 여야 한다(`lib/patchbay/patchbay_toml.ml:873~881`, `patchbay_first_class.ml:631~636`). 운영자가 저장한다.
- 포인터: Add-on 출력 사건은 `Addon_output_ref` 를 싣는다(`patchbay_first_class.ml:556`). `in.run` 은 포인터 종류 가운데 하나를 요구하고(`:646~649`), 그 목록에 `Addon_output_ref` 가 있다(`:465~478`). walk 의 `out.answered` 는 `Walk_result_ref` 를 싣고(`:560`), `in.dispatch_one` 은 포인터를 요구하지 않는다(`:650~657`).
- 턴 없는 고리: Add-on 과 walk 는 턴 없는 모듈이고, 그룹은 아니다(`:2058~2073`). 변은 퀴즈 → walk, walk → 그룹 둘이다. 턴 없는 모듈끼리 돌아오는 변이 없다.
- Rocq 고리 법칙: `carry` 줄은 법칙이 따라가지 않는다. 도착해도 턴을 열지 않고 다음 턴을 기다리기 때문이다(`lib/patchbay/patchbay_loop.mli:19~22`). 게다가 코치 그룹에서 나가는 케이블이 없다.
- walk 법칙: 주인이 운영 Keeper 이고, `memory = "none"` 이고, 손님 walk 가 아니다. 그룹 잭은 walk 법칙에서 「그 밖의 잭」이다(walk RFC `:310`). 그 잭으로 답을 보내는 것은 손님 walk 와 `digest` walk 에만 막힌다(`:250`, `:271`).
- `wake` 로 길을 가리는 것은 `steer` 하나다(`lib/patchbay/patchbay_signal.ml:750~753`). `carry` 면 코치는 다음 턴에 답 글을 본다.

이 패치를 템플릿으로 싣는 데 지금 모자란 것.

- walk 의 `keeper` 는 등록된 운영 Keeper 여야 켜진다(walk RFC `:269`). 켤 때 저장 검사가 그 Keeper 가 운영 Keeper 인지 묻고(`lib/patchbay/patchbay_walks.ml:266`), 아니면 `Host_not_operator` 로 거절한다(`lib/patch_walk_laws/patch_walk_laws.mli:76`).
- 템플릿은 작업 공간의 Keeper 이름을 알 수 없다. 템플릿은 역할을 적고 작업 공간의 모듈을 적지 않는다(`test/test_patchbay_templates.ml:198~203`). 템플릿의 `keeper` 는 예시 이름이고, 적용할 때 바꿔야 켤 수 있다.
- 카드가 적용할 때 고르게 하는 것은 Add-on 설치 하나뿐이다(`lib/patchbay_template_card.mli:18~25`). walk 의 주인을 고르는 칸이 없다.

#### A4. 공부 코치 템플릿: 적용할 때 운영 Keeper 를 고른다

사용자가 2026-12-20 에 이 RFC 에 넣기로 정했다. A3 의 패치를 버튼 한 번으로 적용한다. 호스트 층이고 퀴즈 파일은 바뀌지 않는다. A3 의 패치 파일과 안내서 절도 이 층에서 낸다.

카드는 새 키를 두지 않는다.

```toml
[card]
order = 16
category = "tools_addons"
short_label = "공부 코치"
summary = "퀴즈 점수표가 바뀌면 고른 운영 Keeper 의 walk 가 읽고, 코치 그룹에 이번 주에 볼 주제를 보냅니다."
output_binding = "chosen_installation"
```

- walk 주인을 고르는 칸은 템플릿 패치의 `walks` 가 비어 있지 않을 때 뜬다. 대시보드는 템플릿 패치를 `walks` 와 함께 받는다(`dashboard/src/workspaces/lanes/patchbay-relay.ts:455~458`, `:334~340`).
- 카드 키를 두지 않는 까닭: 「이 템플릿은 walk 주인을 골라야 한다」는 「템플릿 패치에 walk 가 있다」에서 나온다. 키를 두면 같은 사실을 두 곳에 적고, 둘을 맞추는 시험이 따로 있어야 한다. `runtime.toml` 키를 두지 않은 까닭(§3.4 C4 「누가 채우나」)과 같다.
- 카드 파서(`lib/patchbay_template_card.ml(i)`)와 GraphQL 카드(`lib/graphql_patchbay.ml:4401~4434`)는 바뀌지 않는다.

템플릿 폴더 `config/patch-templates/preset-study-coach/`.

- `card.toml`: 위 카드.
- `patch.toml`: A3 의 패치다. 이 층에서 새로 만든다.
- `groups/study-coaches.toml`: 코치 그룹. 멤버는 적용할 때 운영자가 고른다. 다른 템플릿 그룹과 같다(`config/patch-templates/preset-trpg-table/groups/`).
- 보내는 출력은 `out.scorecard` 하나다. `out.topics` 는 넣지 않는다. `topics` 행의 인용문이 다시 나올 문제의 답일 수 있다(§3.2 A3).
- 안내서의 「코치에게 결과 보내기」 절(§3.2 A3)은 이 `patch.toml` 을 가리킨다.

적용하는 길. 템플릿 적용은 대시보드가 패치를 만들어 `savePatch` 로 저장하는 일이다.

- 지금 길: 시트가 열리면 `usePresetOutputs` 가 설치와 출력을 고르게 한다(`dashboard/src/workspaces/lanes/patchbay-preset-outputs.ts:118~206`). `presetPatch` 가 그 결과로 패치를 만든다(`dashboard/src/workspaces/lanes/patchbay-rack.ts:2252~2260`). `executeApplyPreset` 이 그룹을 만들고 배정한 뒤 저장한다(`:2278`, `:2386~2388`).
- 새 훅 `usePresetWalkHost` 를 `dashboard/src/workspaces/lanes/patchbay-preset-walk-host.ts` 에 둔다. `usePresetOutputs` 와 같은 자리, 같은 꼴이다.
  - 템플릿 패치에 walk 가 없으면 아무것도 하지 않는다.
  - 고를 수 있는 이름은 서버가 준 운영 Keeper 목록이다. `walkHostKeeperNames` 는 등록된 Keeper 를 `is_operator_keeper` 로 거른 것이고, 운영자에게만 준다(`lib/graphql_patchbay.ml:2388~2393`, `:1790~1798`). 대시보드는 `walkVocabulary.hostKeepers` 로 받는다(`dashboard/src/workspaces/lanes/patchbay-relay.ts:1150~1154`).
  - 목록이 비면 「운영 Keeper 가 없습니다. 운영 Keeper 를 등록한 뒤 적용하세요.」를 보이고 적용 버튼을 막는다.
  - 고르면 패치의 모든 walk 의 `keeper` 를 그 이름으로 바꾼다. `operatorAuthority` 는 `true`, `enabled` 는 `false` 다.
  - 쓰기 직전에 최신 목록에 그 이름이 아직 있는지 다시 본다. 없으면 쓰지 않는다. `usePresetOutputs` 의 `stillCurrent` 와 같은 자리다(`patchbay-preset-outputs.ts:146~153`).
- `presetPatch` 는 출력을 묶은 뒤 walk 주인을 앉힌다. 순서가 반대면 `bindOutputs` 가 `operatorAuthority` 를 `false` 로 덮는다(`patchbay-preset-outputs.ts:108~109`). walk 를 선언한 패치는 `operator_authority = true` 여야 저장된다(`lib/patchbay/patchbay_toml.ml:1255~1266`).
- 고르기 전에는 walk 의 `keeper` 가 예시다. 시트는 읽기 전용이다.
  - `bindingPreview`(`patchbay-rack.ts:1694`)는 넓히지 않는다. 그 값은 출력 고르기가 끝났는지(`:2239`)와 개인 Keeper 거르기(`:2261`)에도 쓰인다.
  - 템플릿의 walk 를 보는 값을 따로 두고 `isReadOnly`(`:1695`)에 더한다. 주인을 고르지 않았으면 그 값이 적용을 막는다.
- 시트 문구.
  - 지금 출력 고르기 시트는 「출력을 하나 이상 연결하세요. 일반 패치로 꺼진 채 저장합니다.」라고 쓴다(`dashboard/src/workspaces/lanes/patchbay-preset-outputs.ts:195~196`). walk 가 있는 템플릿에서는 틀린 문장이다. 이 패치는 운영자 권한 패치다.
  - 템플릿 패치에 walk 가 있으면 둘째 문장을 「운영자 권한 패치로 꺼진 채 저장합니다. 켤 때 walk 의 주인을 다시 확인합니다.」로 바꾼다. 같은 시트에 두 문구가 함께 뜨지 않는다. 나머지 문장은 그대로다.

서버는 적용할 때 새로 검사하지 않는다.

- 꺼진 패치는 돌지 않는다. 켤 때 walk 법칙이 `Host_not_operator` 로 거절한다(`lib/patchbay/patchbay_toml.mli:244~250`). 그사이 주인이 운영 Keeper 가 아니게 되면 그때 걸린다.
- 적용할 때 같은 검사를 서버에 더하면 같은 사실을 두 번 본다. 꺼진 패치가 잘못된 주인을 적어도 durable truth 는 다치지 않는다.

템플릿 시험(`test/test_patchbay_templates.ml`).

- 지금 시험은 그대로 둔다. 모든 템플릿을 꺼진 채, 운영 Keeper 가 없다고 보고 저장한다(`:145~176`). 꺼진 패치는 walk 법칙을 건너뛰므로 코치 템플릿도 지난다.
- 새 시험 하나: walk 를 선언한 템플릿은, 모든 walk 의 주인을 시험용 운영 Keeper 로 바꾸고 켠 사본이 거절 없이 저장된다. `is_operator_keeper` 는 그 이름에만 `true` 다. 그래프·포인터·턴 없는 고리·Rocq 고리·walk 법칙을 모두 지난다. 켜서 저장하는 꼴은 Slack 손님 예시 시험(`test/test_patchbay_example_patches.ml:209~233`)을 따른다.
- `test_every_cable_starts_from_a_ringing_jack`(`:181~196`)은 지금 walk 를 모르고 묻는다(`P.produces cable.from_jack`). walk 의 끝 잭은 선언되지 않은 walk 로 읽혀 거짓이 된다(`lib/patchbay_stage/patchbay_first_class.ml:1060~1063`). 템플릿의 walk id 를 넘겨 묻게 고친다(`Patchbay_producer.produces ?walks`, `lib/patchbay/patchbay_producer.ml:788~792`). walk 를 가진 첫 템플릿이라서 지금 드러난다.
- 예시 폴더에 파일이 없으므로 `test/test_patchbay_example_patches.ml` 에 시험을 더하지 않는다. 위 시험이 같은 것을 본다.

### 3.3 B. 질문 알림

`Server_operator_waiting` 에 Add-on 질문을 더한다. 이 모듈이 Inbox 목록을 읽어 데스크톱 알림과 Web Push 를 낸다(`lib/server/server_operator_waiting.mli:1~7`).

- `item` 에 `Installation_question { declaration_id; ask_id; title; prompts }` 를 더한다(`:11`).
- `source` 에 `Installation_questions` 를 더한다(`:37`). `current` 는 V1 의 `installation_questions ~access:Operator_configuration` 으로 열린 질문을 읽는다. 질문 목록을 읽는 길은 그 함수 하나다. 그래서 B 는 V1 뒤에 온다.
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

둘로 나눈다. C3a 는 호스트 요청이고 모든 패키지에 걸린다. C3b 는 퀴즈가 그 요청을 쓰는 일이다.

##### C3a. 호스트 요청 `read_ref`

```json
{"kind": "read_ref", "request_id": "…", "act_request_id": "patchbay:…",
 "ref": {"kind": "board_post", "id": "…", "revision_digest": "…"}}
```

- 설치 범위: 살아 있는 인스턴스의 범위가 `Operator_only` 일 때만 받는다. 그 밖은 `not_allowed` 다.
  - 이 읽기는 Keeper 의 읽기보다 넓다. Board 는 Direct 를 뺀 모든 글을 읽고(`lib/patchbay_fusion_brief.mli:14~15`), Add-on 출력은 운영자 권한으로 읽는다(`lib/patchbay_addon_evidence.ml:196~198`). 읽은 글은 워커의 행에 들어갈 수 있다.
  - `Shared` 나 `Keeper_only` 설치가 이것을 받으면, Keeper 가 읽지 못하던 글이 Keeper 가 읽는 행으로 나간다. V1 이 기록 권한에 대해 막은 것과 같은 새는 길이다.
  - 퀴즈는 V1 뒤로 늘 `Operator_only` 다. 그래서 C3a 는 V1 뒤에 온다.
- 동작: `act_request_id` 는 이 설치가 받은 Patchbay 동작이어야 한다. `ref` 는 그 동작 본문의 `refs` 가운데 하나여야 한다. Lane 영수증이 받은 본문을 보관한다(`lane_addon_runtime.ml:5335~5336`). 그 밖은 `not_allowed` 다. 운영자 권한 케이블이 가리킨 것만 읽는다.
- 읽기: Fusion·walk 에 주는 읽기를 그대로 쓴다(`lib/patchbay_fusion_brief.mli:1~16`). Task, Goal, Board 글과 댓글, 앞선 심의, webhook 본문, Add-on 출력과 동작 결과, walk 답을 글로 읽는다(`lib/patchbay_fusion_brief.ml:164~176`). Board 의 Direct 글은 읽지 않는다(`lib/patchbay_fusion_brief.mli:14~15`).
- 답: 읽은 글을 Lane store 에 블롭으로 보관하고 그 SHA-256 과 함께 준다. `read_records` 의 페이지와 같다. 퀴즈의 인용 확인이 보관된 바이트를 본다(`operator_quiz_flow.ml:203`).
- 글로 읽지 않는 종류(예약 회차, 판정)는 `unreadable` 로 답한다. 기록이 없으면 끝난 실패이고, 저장소를 못 읽으면 다음 호스트 사건까지 기다린다.

##### C3b. 퀴즈의 `compose_from_refs`

퀴즈는 케이블 동작 id 하나를 더한다. C1 의 케이블 갈래와 C3a 의 `read_ref` 를 쓴다.

- `compose_from_refs`: 케이블의 포인터가 가리키는 기록만 재료로 쓴다. 기록 권한의 커서는 움직이지 않는다.
- 글로 읽힌 포인터가 하나도 없으면 세션은 `no_material` 로 끝난다.
- 인용 pin 에 새 종류 `cable_ref` 를 더한다. 모양은 `<포인터 종류>:<id>@<revision>` 이다.
- `compose` 와 나눈 까닭: 한 동작이 포인터 유무로 재료를 바꾸면 그 규칙을 알아야 결과를 읽는다. 잭 이름이 무엇을 읽는지 말한다.
- 가리킨 기록은 `author` slot 의 provider 에게 간다. 기록 권한의 글과 같다(`lane.toml:57`). 무엇을 보낼지는 운영자의 케이블이 정한다.

#### C4. walk 가 `author`·`grade` 를 채운다

사용자가 2026-12-20 에 이 RFC 에 넣기로 정했다. walk 가 exact output 을 채운다. Fusion 은 채우지 않는다(아래 「Fusion 은 채우지 않는다」).

운영자가 긋는 배선은 이것이다.

```toml
[[walks]]
id = "grader"
keeper = "concierge"
tools = []
memory = "none"
instructions = """
채점 요청을 읽는다. 요청에 적힌 스키마에 맞는 JSON 하나만 답한다. 다른 글은 쓰지 않는다.
"""

[[cables]]
id = "grade-asks"
from = "addon:operator-study/operator-quiz.out.exact:grade"
to = "walk:grader.in.run"
wake = "now"

[[cables]]
id = "grade-answered"
from = "walk:grader.out.answered"
to = "addon:operator-study/operator-quiz.in.exact:grade"
wake = "now"

# out.blocked, out.failed 도 같은 잭으로 긋는다. 빠지면 켤 때 거절된다(C4c 답 배선 법칙).
```

다섯으로 나눈다. C4a 는 타입과 코덱, C4b 는 passage·턴 없는 고리·brief, C4c 는 Rocq 법칙 둘, C4d 는 울림과 채우기, C4e 는 카드·대시보드·안내서다. 앞 둘은 경우를 따지는 파일이 많아 한 층에 두지 않는다.

##### 누가 채우나

새 설정 키를 두지 않는다. `runtime.toml` 의 표가 정한다.

- 출력에 `[runtime.addon_exact_lanes.<설치>.<출력>]` 표가 있으면 지금처럼 slot 이 채운다(`docs/guides/lane-addon-toml.md:477~491`).
- 표가 없으면 lane 은 `Lane_unconfigured` 다(`lib/server/server_lane_addon_exact.ml:280`). 지금 이 요청은 끝나지 않은 시도(`Deferred`)로 남고 기다리기만 한다(`lib/lane_addon/lane_addon_exact.ml:1509~1512`). C4 뒤에는 이때 `out.exact:<출력>` 이 울린다(C4d).
- `Lane_off`, `No_admitted_slots`, 레지스트리를 못 읽음은 울리지 않는다. 운영자가 slot 으로 채우기로 한 출력이다.
- 선언 없이 손으로 붙인 인스턴스는 울리지 않는다. 선언 id 가 없어 Add-on 주소가 없다(`lib/lane_addon/lane_addon_runtime.ml:1613~1615`).
- 표를 나중에 더하면 lane 이 바뀐 것이 호스트 사건이다(`lane_addon_runtime.ml:1963~1977`). 다음 호스트 사이클에 slot 이 채운다. 이미 울린 요청도 같다. runner 는 사이클마다 불린다(C4d). walk 가 먼저 채웠으면 그 결과가 남는다. 먼저 적힌 결과가 이긴다.
- 표를 지우면 다음 호스트 사이클에 울린다.

새 키를 두지 않은 까닭: 표가 없는 출력은 지금 채울 길이 없다. 울려도 slot 길에서 빼앗는 것이 없다. 키를 두면 같은 사실(「이 출력은 slot 이 채우지 않는다」)을 두 곳에 적는다.

##### C4a. 타입과 코덱

새 값.

| 칸 | 값 |
|---|---|
| 잭 | `Out_addon_exact of string`(`out.exact:<출력>`), `In_addon_exact of string`(`in.exact:<출력>`). 출력 잭 `out.<출력>` 과 이름이 다르다 |
| 사실 | `Addon_exact_requested { output_id }`. `out_ports_of_fact` 가 `[Out_addon_exact output_id]` 를 준다(`lib/patchbay/patchbay_signal.ml:353` 옆) |
| 포인터 종류 | `Exact_request_ref`. id 는 새 `make_exact_request_ref ~run_id ~installation_id ~request_id` 가 만들고, `revision_digest` 는 exact 기록의 `digest` 다(`lane_addon_exact.ml:507~512`) |
| 사건의 주제(`subject_key`) | 요청 id |
| 사건의 출처(`source`) | `Mod_addon { run_id; installation_id }`. 설치 id 는 선언 id 다(`lane_addon_runtime.ml:832`, `:1013~1014`) |
| 사건 id | `"pb-addon-exact-" ^ digest_of_parts [선언 id; 요청 id; 울림 번호]`. `digest_of_parts` 는 길이를 앞에 붙여 겹치지 않는다(`lib/patchbay_addon/patchbay_addon_chain.ml:240~245`). 울림 번호는 C4d 에 있다 |

잭의 성질.

- `in.exact` 는 포인터를 요구하지 않는다(`Req_any`). walk 의 `out.blocked`·`out.failed` 는 포인터가 없다(`lib/patchbay_stage/patchbay_first_class.ml:561`). 요청은 주제로 찾는다.
- `in.exact` 는 운영자 권한 잭이다. `requires_operator_authority_in_port` 에 더한다(`patchbay_first_class.ml:631~644`).
- `out.all` 은 울림을 듣지 않는다.
  - 지금 `out_port_matches_fact` 는 `Out_all` 이면 모든 사실에 참이다(`patchbay_signal.ml:370~372`). 새 함수 `heard_on_all : fact -> bool` 을 두고, `Out_all` 은 이 함수가 참인 사실만 듣는다. 함수는 사실을 경우마다 적는다. `Addon_exact_requested _` 만 거짓이다.
  - `produced_ref_kinds` 에서 `Out_all` 을 지금 묶음(`patchbay_first_class.ml:519~529`)에서 떼어, `Exact_request_ref` 를 뺀 목록을 준다. 그래서 `out.all` 에 `exact_request_ref` 걸러내기를 달면 저장이 `Filter_ref_never_produced` 로 거절한다(`patchbay_signal.ml:691~695`).
  - 까닭: 울림은 일의 끝이 아니라 물음이다. 빼지 않으면 지금 저장된 운영자 패치의 `addon:…/operator-quiz.out.all → walk:x.in.run` 이 C4 뒤에 채점 요청 전체(문항, 정답 키, 운영자의 답)를 읽는다. 그 walk 의 답은 그 끝이 그어진 곳(예: Keeper 그룹)으로 간다. 운영자가 고른 적 없는 길이다.
  - 울림을 들으려면 `out.exact:<출력>` 을 긋는다. 출력 이름이 무엇을 받는지 말한다.
- Rocq 고리 법칙은 C4c 에서 새 잭을 읽는다. 이 층에서는 새 잭을 가장 많이 듣는 쪽으로 읽는다. `out.exact` 는 `OP_Addon_output`, `Exact_request_ref` 걸러내기는 `FL_Addon_output_ref`, `in.exact` 는 `IP_Addon_refresh` 다(`lib/patchbay/patchbay_loop.ml:113~143`, `:148~159`, `:170~184`). 그래서 이 층에서는 답 배선이 고리로 거절된다.

고칠 파일이 많다. 경우마다 따지는 `match` 에 갈래가 하나씩 는다. `rg -l -w "Out_addon_output|In_addon_act|Addon_output_ref|Addon_output_committed" lib test` 가 37 파일을 보인다(`399cad3b8f4`). `_ ->` 를 더하지 않는다.

##### C4b. passage, 턴 없는 고리, brief

passage.

- 받는 쪽은 새 passage 수신자 `Addon_exact_fill { run_id; installation_id; output }` 이다(`lib/patchbay/patchbay_passage.mli:7~23` 옆).
- 「안 보냄」 까닭 셋을 더한다. `Exact_request_absent`, `Exact_request_settled`, `Not_its_rings_reply` 다. 뜻은 C4d 의 표에 있다.
- 엔진은 이 잭으로 가는 사건을 C4d 의 채우기에 넘긴다. Patchbay 가 Lane runtime 을 부르는 방향은 지금 `in.act` 와 같다(`lib/patchbay_addon_host.ml:54`). C4d 전에는 채우기가 없다. 그동안 수신자는 `Not_delivered Not_its_rings_reply` 를 적는다. C4d 전에는 아무 요청도 울리지 않으므로 이 잭에 닿는 끝은 모두 울림의 답이 아니다. `Refused` 로 두지 않는다. `Refused` 면 walk 가 정비 때마다 다시 보낸다(`lib/patchbay_runtime.ml:1651~1653`).

`Exact_request_ref` 를 읽는 쪽.

- `Patchbay_fusion_brief` 가 이 포인터를 글로 읽는다. walk 는 이 함수로 사건을 읽는다(`lib/patchbay_walk_host.ml:398`).
- 글은 요청의 `system`, 역할을 붙인 `messages`, 스키마다(`lib/lane_addon/lane_addon_exact.mli:29~41`). 스키마는 `schema_for_request` 가 고른다(`lane_addon_exact.ml:147~151`).
- 기록은 사건의 출처와 주제로 찾는다. 포인터 id 는 풀지 않는다. 같은 셋으로 `make_exact_request_ref` 를 다시 불러 같은지 본다. 기록의 `digest` 가 `revision_digest` 와 다르면 `Record_unreadable` 이다.
- `all_payload_ref_kinds` 에 들어간다. 그래서 `in.run` 과 `in.deliberate` 가 받는다(`patchbay_first_class.ml:646~649`).
- 이것은 새 읽기다. walk 와 Fusion 이 exact 요청 글을 읽는다. 운영자 권한 패치만 두 모듈을 둔다(`patchbay_first_class.ml:631~636`). §0 에 적는다.
- Keeper 에게 가는 행은 포인터만 싣는다. 포인터를 글로 읽는 곳은 walk 와 Fusion 둘뿐이다(`rg "Patchbay_fusion_brief\." lib`).

턴 없는 고리 법칙.

- `in.exact` 로 가는 케이블은 이 법칙의 변이 아니다. 받는 쪽은 일을 시작하지 않는다(C4c).
- 새 함수 `FC.turnless_edge : out_jack -> in_jack -> (module_addr * module_addr) option` 를 둔다. `in_port` 를 경우마다 따져 `In_addon_exact _` 만 `None` 이다.
- 이 법칙의 변을 만드는 자리는 일곱이다. 모두 이 함수를 거친다. 한 곳만 고치면 나머지가 어긋난다.

| 자리 | 지금 변 | 바뀌는 것 |
|---|---|---|
| `Patchbay_signal.patch_edges`(`patchbay_signal.ml:591~598`) | 케이블마다 `(from.owner, to.target)` | 케이블마다 `turnless_edge from to` |
| `Patchbay_sticky_dock.module_edges_of_cables`(`lib/patchbay_stage/patchbay_sticky_dock.ml:380~384`) | 같다 | 같다. 끼우기 확정(`:2557~2564`)과 새 케이블 확정(`:2648~2653`)도 이 함수로 실제 케이블을 다시 본다 |
| 모듈을 케이블에 끼워 보기(`:1066~1068`) | 카드 주소 `addr` 를 거치는 두 변 | 끼울 케이블의 `to_jack` 이 `in.exact` 면 둘째 변(`addr → to.target`)을 빼고, 첫 변은 그대로 둔다. 확정은 위 줄이 실제 잭으로 다시 본다 |
| 잭에서 잭으로 끌기(`:1185~1186`) | `(out_j.owner, in_j.target)` | `turnless_edge out_j in_j` |
| 잭에서 카드로 끌기(`:1213~1214`) | `(out_j.owner, dst_addr)` | 아래 「카드로 끌기」 |
| 카드에서 잭으로 끌기(`:1261~1262`) | `(src_addr, in_j.target)` | 아래 「카드로 끌기」. 나가는 잭 후보마다 `turnless_edge o in_j` |
| 카드에서 카드로 끌기(`:1290`) | `(src_addr, dst_addr)` | 아래 「카드로 끌기」 |

- 카드로 끌기. 카드 자리는 아직 잭을 고르지 않았다. 후보 짝은 `check_candidate_cable_pairs` 가 본 짝이다(`:1206~1209`, `:1255~1257`, `:1282~1285`).
  - 후보 짝마다 `turnless_edge` 로 변 하나(또는 없음)를 만들고 고리를 본다.
  - 짝 하나라도 고리 없이 지나면 받는다. `check_candidate_cable_pairs`(`:779~822`)가 짝 하나라도 맞으면 받는 것(`:815~816`)과 같은 규칙이다.
  - 그룹 카드(`Card_in_polyphonic_group`, `:783~787`)는 후보 잭이 없고 `in.exact` 도 없다. 지금 변을 그대로 둔다.
  - 그래서 `in.exact` 만 후보인 카드로 답을 끌면 고리로 거절되지 않는다. 실제로 그은 케이블은 확정 때 다시 본다.

##### C4c. Rocq 법칙 둘

###### 고리 법칙: 짝지은 답은 일을 시작하지 않는다

규칙.

- `in.exact` 로 가는 배달은 아무 일도 시작하지 않는다.
- `out.exact` 의 울림은 그 Add-on 의 일의 끝으로 듣는다. `out.output` 과 같다. 그 Add-on 의 어떤 동작이나 새로 읽기 뒤에도 따라온다.
- 그래서 `out.exact` → walk → `in.exact` 는 고리가 아니다. `walk.out.answered` → `in.act:compose` 는 지금처럼 고리다.

Rocq 모델(`proofs/patchbay_loop/PatchbayLoopLaws.v`).

- `out_kind` 에 `OP_Exact_request` 를 더한다(`:46~55`).
- `filter_kind` 에 `FL_Exact_request_ref` 를 더한다(`:60~65`).
- `in_kind` 에 `IP_Addon_reply` 를 더한다(`:141~147`). `starts IP_Addon_reply _ = S_Nothing` 이다(`:168~179`).
- `hears` 의 `OK_Addon` 갈래(`:107~116`)를 이렇게 바꾼다.

  | 잭 | `FL_None` | `FL_Addon_output_ref` | `FL_Exact_request_ref` |
  |---|---|---|---|
  | `OP_Action_completed` | `H_Action_end` | `H_Action_end` | `H_Nothing` |
  | `OP_Addon_output` | `H_Addon_work_end` | `H_Addon_work_end` | `H_Nothing` |
  | `OP_Exact_request` | `H_Addon_work_end` | `H_Nothing` | `H_Addon_work_end` |
  | `OP_All` | `H_Addon_work_end` | `H_Addon_work_end` | `H_Nothing` |

  - 울림은 `Exact_request_ref` 만 싣는다. 출력 사건은 `Addon_output_ref` 만 싣는다. 걸러내기는 자기 포인터를 싣는 사건만 듣는다.
  - `OP_All` 은 울림을 듣지 않는다(C4a). 그래서 `FL_Exact_request_ref` 를 단 `out.all` 은 아무것도 듣지 않는다.
  - Fusion 과 walk 는 `FL_Exact_request_ref` 를 듣지 않는다. 지금 `FL_Addon_output_ref` 와 같다.
- 정리.
  - `a_module_end_passes_only_its_own_pointer`(`:264~277`)에 새 걸러내기 줄을 더한다.
  - `carry_starts_no_turn_and_a_module_reads_no_wake`(`:288~296`)에 `forall w, starts IP_Addon_reply w = S_Nothing` 을 더한다.
  - 새 `an_exact_request_is_heard_only_as_add_on_work`: `hears o OP_Exact_request f <> H_Nothing` 이면 `o = OK_Addon` 이고 `H_Addon_work_end` 다.
  - 새 `a_reply_continues_no_work`: 어떤 일 `w` 와 들은 것 `h` 에도 `continues w h same (starts IP_Addon_reply k) ex act = false` 다. `asks _ S_Nothing = false` 에서 나온다(`:227~236`).
  - 새 `next_has_no_loop`, `bug_reading_a_reply_as_a_refresh_loops`: 아래 버그 동작이다.
  - `continues_exactly` 처럼 경우를 모두 따지는 정리에 새 갈래가 붙는다. `proofs/patchbay_loop/Assumptions.v` 에 새 정리마다 `Print Assumptions` 줄을 더한다.
- `Extract.v` 가 뽑는 `patchbay_loop_laws.ml(i)` 는 다시 뽑힌다. `proofs/suites.tsv:22` 의 묶음이다.

증명이 맡는 것과 전제.

- `starts IP_Addon_reply _ = S_Nothing` 은 정의다. 정리는 이 정의 아래에서 케이블이 만든 고리가 없음을 보인다. 「답 배달이 일을 시작하지 않는다」가 코드에서도 참인지는 증명이 말하지 않는다.
- 그것은 두 가지에 달렸다.
  - OCaml 이 `in.exact` 를 `IP_Addon_reply` 로 읽는다(`patchbay_loop.ml` 의 `started_by`). 아래 OCaml 시험이 본다.
  - 워커가 결과 하나를 받았다고 그 때문에 새 exact 요청을 내지 않는다. 이것은 증명 밖의 가정이다. `PatchbayLoopLaws.v` 머리 주석에 이 문장을 적는다.
- `in.exact` 를 모델에 두는 까닭: 지금 `In_guest_reply` 는 OCaml 에서만 `S_Nothing` 으로 읽는다(`patchbay_loop.ml:182~183`). 그 매핑은 정리가 보지 않는 손 코드다. `in.exact` 를 모델에 두면 `continues_exactly` 같은 정리가 새 갈래를 따지고, 매핑 하나만 손 코드로 남는다.

`lib/patchbay/patchbay_loop.ml`.

- `owner_kind` 는 그대로다(`:102~110`).
- `read_out_port` 는 `Out_addon_exact _` 를 `(OP_Exact_request, None)` 으로 읽는다(`:113~143`).
- `filter_kind` 는 `Filter_has_ref Exact_request_ref` 를 `FL_Exact_request_ref` 로 읽는다(`:148~159`).
- `started_by` 는 `In_addon_exact _` 를 `starts IP_Addon_reply wake` 로 읽는다(`:170~184`).
- `started_work` 의 안쪽 `match`(`:197~204`)와 `enough` 의 `match`(`:432`)에 `In_addon_exact _` 를 적는다. `_ ->` 는 쓰지 않는다.

버그 동작과 불변식.

- 불변식: 아무도 고르지 않은 배달이 자기에게 돌아오지 않는다. `Patchbay_loop.loop_through` 가 `None` 이다. 모델의 `no_delivery_leads_back_no_loop`(`PatchbayLoopLaws.v:602~612`)다.
- `Next`: 채점 배선이다. `out.exact:grade` → `walk:grader.in.run`, `walk:grader.out.{answered,blocked,failed}` → `in.exact:grade`. `starts` 로 읽는다. 불변식을 지킨다.
- `BugAction`: 답을 일의 시작으로 읽는다. `starts_buggy IP_Addon_reply _ = S_Refresh` 이고 나머지는 `starts` 와 같다.
- `NextBuggy`: 같은 배선을 `starts_buggy` 로 읽는다. 불변식을 어겨야 한다. 답 배달이 그 Add-on 의 새로 읽기(`W_Refresh`)를 열고, 울림은 그 Add-on 의 어떤 일 뒤에도 따라오는 끝으로 들린다(`PatchbayLoopLaws.v:200~209`). 그래서 walk 가 다시 돈다.
- 이 버그는 새 갈래 `IP_Addon_reply` 를 직접 시험한다. 짝짓지 않은 답 케이블(`walk.out.answered` → `in.act:compose`)은 지금 법칙도 거절하므로 새 갈래를 시험하지 않는다.
- Rocq: `next_has_no_loop` 은 `Next` 의 케이블로 만든 일 그래프에서 `reached_from` 을 계산해 고리가 없음을 보인다. `bug_reading_a_reply_as_a_refresh_loops` 는 `starts_buggy` 로 만든 그래프에서 walk 일이 자기에게 닿음을 보인다.
- OCaml 시험(`test/test_patchbay_loop.ml`): `Next` 배선에서 `Patchbay_loop.loop_through` 가 `None` 이다. 답 케이블 셋의 `in.exact:grade` 를 `in.refresh` 로 바꾼 배선에서는 `Some _` 다. `in.refresh` 는 `started_by` 가 `S_Refresh` 로 읽는 잭이라, OCaml 에서 `starts_buggy` 를 재현한다. 둘 다 돌려야 시험이 유효하다.

###### 답 배선 법칙: 울림을 듣는 walk 는 세 끝을 모두 돌려준다

- 규칙: `out.exact:<출력>` 을 `in.run` 으로 듣는 walk 는 `out.answered`, `out.blocked`, `out.failed` 셋 모두에서 같은 설치의 `in.exact:<출력>` 으로 가는 케이블을 가진다. 없으면 켜서 저장할 때 거절한다.
- 까닭: 끝을 받을 케이블이 없으면 그 끝은 어디에도 가지 않는다. `out.failed` 를 긋지 않은 패치에서 walk 가 실패하면 요청은 기다리기만 한다. 다시 울려도 받을 케이블이 없다(C4d 「끝을 다시 보낸다」). 운영자의 빠뜨림 하나가 요청을 영원히 묶는다.
- 손님 walk 의 답 규칙과 같은 꼴이다. 손님 walk 는 답을 손님에게 돌리는 케이블이 없으면 거절된다(`Guest_walk_unanswered`, `proofs/patch_walk/PatchWalkLaws.v:584~594`).
- walk 법칙 모델(`proofs/patch_walk/PatchWalkLaws.v`)에 더한다.
  - 케이블 출처 `From_exact_ring of X`, 케이블 자리 `To_exact_reply of X`. `X` 는 (Add-on 주소, 출력)이다. 모델의 새 매개 타입이다.
  - 거절 `Exact_end_unreplied of W * walk_out * X`, 규칙 이름 `Rule_exact_reply`.
  - 정리 `checked_ring_walks_reply_on_every_end`: `check` 가 빈 목록이고 walk `w` 가 울림 `x` 를 들으면, 세 끝 `p` 마다 `From_walk w p` → `To_exact_reply x` 케이블이 있다.
  - 버그 정리 `bug_dropping_the_exact_reply_rule_strands_a_request`: `check_with (all_but Rule_exact_reply)` 는 `out.answered` 만 돌려주는 배선을 받고, `check` 는 거절한다. 손님 규칙의 `bug_dropping_the_one_answer_rule_answers_a_guest_twice`(`:2235~2243`)와 같은 꼴이다.
  - `Assumptions.v` 에 `Print Assumptions` 줄을, `proofs/suites.tsv:42` 의 묶음이 다시 뽑는 `lib/patch_walk_laws/patch_walk_laws.ml(i)` 에 새 생성자를 받는다.
- OCaml 은 `lib/patchbay/patchbay_walks.ml` 의 매핑 두 곳을 고친다.
  - `law_source`(`:322~335`): `Mod_addon` 의 `Out_addon_exact o` 는 `From_exact_ring (주소, o)` 다.
  - `law_target`(`:362~388`): `Mod_addon` 의 `In_addon_exact o` 는 `To_exact_reply (주소, o)` 다.
  - 거절 글은 `refusal_to_string`(`:490~500` 옆)에 더한다.
- walk 법칙은 켜진 패치에만 돈다(`lib/patchbay/patchbay_toml.mli:244~250`). 꺼진 패치에는 걸리지 않는다.

###### 왜 맞나

- 고리 법칙이 막는 것은 케이블이 만든 고리다. 배달이 일을 열고, 그 일의 끝이 다시 배달을 낳는 고리다.
- `in.exact` 의 배달은 일을 열지 않는다. 워커가 목록에 올린 요청 하나를 끝내거나 다음 울림 번호로 넘길 뿐이다. 이것은 코드의 세 사실이 받친다.
  1. 호스트는 exact 요청을 만들지 않는다. 요청은 워커의 목록에서만 온다(`lane_addon_runtime.ml:1838~1871`).
  2. 요청 하나에 결과는 하나다. 같은 프로세스 안에서는 `claim` 이 막고(`lane_addon_exact.ml:1098~1100`), 기록의 `final` 이 결과를 고정한다(`:1411~1412`, `:1466~1467`). 채우기도 이 길을 쓴다(C4d).
  3. 채우기는 요청의 지금 울림 번호가 시작한 walk 의 끝만 받는다(C4d 「짝짓기」). 다른 까닭으로 돈 walk 의 답은 아무것도 바꾸지 않는다.
- 그래서 Patchbay 가 이 길에서 만드는 일은 울림 번호마다 walk 하나다. walk 실행 수는 「울림 번호 수 × `out.exact` 에서 닿는 (패치, walk) 쌍」을 넘지 않는다. 여러 케이블이 한 walk 에 같은 사건을 넣어도 영수증은 하나다(`patch_walk_key.mli:4~5`).
- 울림 번호는 walk 의 끝이 답이 아닐 때만 하나 는다(C4d). 다음 번호는 다음 호스트 사건에 울린다. 채우기가 호스트를 깨우지 않는다. 그래서 막히거나 실패하는 walk 도 호스트 사건 하나에 많아야 한 번 돈다.
- 결과를 받은 워커가 다른 출력을 바꿀 수 있다. 그 출력이 케이블로 돌아와 `in.act`·`in.refresh` 를 울리면 지금 법칙이 그 고리를 본다. Add-on 의 출력은 그 Add-on 의 어떤 동작 뒤에도 따라온다고 읽기 때문이다(`PatchbayLoopLaws.v:200~209`).
- 남는 길은 하나다. 워커가 결과를 받을 때마다 스스로 새 요청을 낸다. 이것은 케이블이 아니라 패키지의 선택이다. slot 이 채워도 똑같이 끝없이 묻는다. Patchbay 를 거치든 아니든 같은 수의 요청이다. 위 「전제」다.

###### 다시 묻기의 상한

- 퀴즈가 `author` 를 다시 묻는 길은 `input_refused` 하나다(`lib/operator_quiz/operator_quiz_flow.ml:229~234`). `reduce`(`:173~188`)는 이렇다.
  - 범위가 `All` 이고 기록에 빚이 아닌 항목(`Grading.open_debt` 가 거짓)이 하나라도 있으면, 범위를 `Open_debt_only` 로 한 번 좁힌다.
  - 그다음은 재료를 반으로 줄인다. 앞쪽 `m/2` 개를 버리고 뒤쪽 `⌈m/2⌉` 개를 남긴다.
  - 재료가 하나 이하면 세션이 `Author_input_refused` 로 끝난다.
  - 그래서 세션 하나의 `author` 요청은 많아야 `2 + ⌈log₂ max(1, m₀)⌉` 개다. `m₀` 는 첫 요청의 재료 수다.
- `grade` 결과는 다시 묻지 않는다. 모든 결과가 판정이나 채점 실패로 끝난다(`lib/operator_quiz/operator_quiz_results.ml:140~152`). 새 채점 요청은 운영자의 답(`operator_quiz_flow.ml:238~247`)과 운영자의 이의에서만 나온다.
- Patchbay 로 채우면 결과는 `answered` 나 `invalid_output` 뿐이다(C4d). `input_refused` 가 없으니 `reduce` 를 부르지 않는다. 세션 하나에 `author` 요청은 하나다. 막힘·실패는 결과가 아니라 같은 요청의 다음 울림이다. 요청 수를 늘리지 않는다.
- 이 상한은 호스트 법칙이 아니다. D 가 증명한다. D1 에 정리 `author_requests_bounded` 와 뽑은 함수 `narrow` 를 더한다. `(범위, 재료 수)` 가 사전식으로 줄어든다. D2 에서 `reduce` 가 `narrow` 를 부른다(§3.6).

###### 호스트가 지키는 상한과 지키지 않는 것

- 지킨다: 울림 번호 하나와 (패치, walk) 쌍 하나에 walk 실행 하나, 요청 하나에 결과 하나, 울림 번호 하나에 프로세스마다 울림 한 번. 사슬은 한 걸음씩 간다. 채운 결과는 다음 호스트 사이클에 워커에게 가고, 그 뒤에야 워커가 다음 요청을 낸다.
- 되밀기(backpressure)는 walk 풀이다. 동시에 도는 walk 수는 `runtime.toml` `[patch_walks] max_concurrent` 이고 넘는 것은 기다린다(`lib/keeper/keeper_patch_walk_run.mli:31~32`).
- 지키지 않는다: 워커가 내는 요청의 총수, 한 요청의 울림 번호 수. slot 길도 `Provider_refused` 를 호스트 사건마다 다시 시도하고 수를 세지 않는다(`lane_addon_exact.mli:170~171`).
- 상한(cap)이나 쉬는 시간(cooldown)은 두지 않는다. 몇 번이 많은지 정할 사실이 없다. 헌법은 누적 숫자로 행동을 막는 게이트를 금한다(`docs/constitution.xml:396~400`).
- 끝없이 묻는 워커와 늘 실패하는 walk 는 운영자에게 보인다. exact 기록에 울림과 `Walk_unanswered` 가, walk 영수증이 번호마다 하나씩 쌓인다. 운영자는 케이블을 뽑거나 slot 표를 둔다.

##### C4d. 울림과 채우기

###### 울림 번호

- 요청 하나의 울림 번호 `n` 은 1 더하기 그 기록의 `Deferred (Walk_unanswered _)` 시도 수다. 따로 세는 칸이 없다. 기록에서 계산한다.
- 사건 id 는 `"pb-addon-exact-" ^ digest_of_parts [선언 id; 요청 id; string_of_int n]` 이다.
- 같은 번호는 같은 사건 id 다. 번호가 바뀌면 새 사건이고 walk 영수증 열쇠도 새것이다(`patch_walk_key.mli:1~11`). 그래서 같은 walk 가 그 요청을 다시 돈다.
- 「시도 자리」와 다르다. `proof_matches_attempt` 의 순번은 attempts 목록의 자리다(`lane_addon_exact.ml:872~873`). 울림 번호는 walk 의 끝이 답이 아니었던 횟수다.

###### 한 번 울린다

울리는 때. Lane runtime `produce` 가 exact 요청을 `Lane_addon_exact.run` 에 넘긴다(`lane_addon_runtime.ml:1610~1675`). runner 가 `Error Lane_unconfigured` 를 주고 인스턴스에 선언이 있을 때만 이 길이다(`lane_addon_exact.ml:1509~1512`). 권한·선언 검사는 runner 앞에서 이미 지났다(`:1440~1481`).

1. 기록의 마지막 시도가 `Rang { ring = n; incarnation }` 이고 `incarnation` 이 이 프로세스 값이면 울리지 않는다. 기록에 쓰지 않는다. `Not_final (Walk_awaited { ring = n })` 를 준다. 이 값은 기록에 적지 않는다. `Attempt_in_progress` 와 같다(`:1382`).
2. 아니면 울린다.
   - Lane runtime 은 Patchbay 를 모른다. 새 자리 `install_exact_ringer` 에 Patchbay 가 함수를 꽂는다. 지금 관찰자 둘과 같은 꼴이다(`lib/lane_addon/lane_addon_runtime.mli:798~818`, `lib/patchbay_runtime.ml:2876~2878`). 꽂힌 함수가 없으면 지금처럼 `Deferred (Lane_unavailable Lane_unconfigured)` 다.
   - 함수의 답은 Lane 의 타입이다. `Ring_taken` 이나 `Ring_not_taken of string` 이다.
   - Patchbay 는 그 출력을 듣는 켜진 케이블이 없으면 길을 돌리지 않고 `Ring_not_taken` 을 준다. `cabled_addon_outputs` 와 같은 걸러내기다(`patchbay_runtime.ml:2642~2657`).
   - 있으면 routing pass 하나로 보내고 그 결과를 기다린다. `whole_pass` 다(`patchbay_runtime.ml:1590~1601`). pass 가 `Trigger_patch_walk` 를 `Delivery_delivered` 나 `Delivery_already_held` 로 하나라도 냈으면 `Ring_taken` 이다(`lib/patchbay/patchbay_engine.mli:231`, `patchbay_runtime.ml:797~799`). 아니면 `Ring_not_taken` 이다.
3. `Ring_taken` 이면 `Rang { ring = n; incarnation = 이 프로세스 }` 를 덧붙이고 `Walk_awaited` 를 준다. `Ring_not_taken` 이면 지금처럼 `Deferred (Lane_unavailable Lane_unconfigured)` 를 덧붙인다.

- 이 일은 모두 `run` 의 `claim` 안에서 한다. 그래서 채우기는 `Rang n` 이 적힌 뒤에만 그 번호의 끝을 기록에 적는다. 그 전에 온 끝은 `claim` 을 못 잡아 `Refused` 이고 다시 온다.
- runner 는 사이클마다 부른다. 표를 나중에 두면 runner 가 `Ok call` 을 주고 slot 이 채운다. `Rang` 이 있어도 같다.

울림은 번호마다, 프로세스마다 한 번이다.

- 같은 프로세스에서 마지막 시도가 `Rang n` 이면 사이클이 다시 돌아도 기록에 쓰지 않고, 길을 돌리지 않고, passage 줄을 남기지 않는다.
- 잃은 울림은 저장된 기록으로 안다. 기록이 열려 있고 마지막 시도가 다른 프로세스의 `Rang n` 이면, 이 프로세스는 그 울림을 보내지 않았다. 사이클마다 쓰는 것 없이 이미 읽는 기록 하나로 안다. `Started` 의 incarnation 이 「그 호출이 이 프로세스의 것인가」를 정하는 꼴과 같다(`lane_addon_exact.ml:1414~1419`). incarnation 은 프로세스마다 하나인 32자 hex 값이다(`:476~478`).
- 서버가 다시 뜨면 워커 초기화가 첫 호스트 사건이다(`lane_addon_runtime.ml:1978~1979`). 워커가 낸 목록의 열린 요청마다 `run` 이 다른 프로세스의 `Rang n` 을 보고 같은 번호로 다시 울린다. `recover_addon_acts` 가 시작할 때 열린 영수증을 다시 보는 것과 같은 자리다(`lib/server/server_bootstrap_maintenance.ml:527~529`). 워커가 더는 내지 않는 요청은 울리지 않는다. 그 요청은 워커가 거둔 것이다.
- 같은 번호의 사건 id 는 같다. walk 영수증이 있으면 `Already_held` 다. 그때 지난 끝을 다시 보낸다(아래 「끝을 다시 보낸다」).
- `Ring_not_taken` 이면 다음 호스트 사건에 다시 울린다. 듣는 케이블이 없거나, 패치를 못 읽었거나, walk 가 받지 않은 경우다. 이때는 지금의 「표 없음」처럼 사이클마다 `Deferred` 를 덧붙인다(`lane_addon_exact.ml:1509~1512`). 정상 길에서는 `Rang` 한 줄뿐이다.

###### 짝짓기

채우기는 이 셋을 모두 볼 때만 기록을 바꾼다.

1. 사건이 walk 의 끝이다. 사실이 `Walk_ended _` 이고 출처가 `Mod_walk w` 다(`lib/patchbay/patchbay_producer.ml:405~424`).
2. 사건의 주제가 받는 설치·출력의 끝나지 않은 요청 id 다.
3. 그 요청의 지금 울림 번호 `n` 의 울림이 그 walk 를 시작했다.
   - 기대하는 시작 사건 id `e0` 를 다시 계산한다. `exact_event_id ~declaration_id ~request_id:subject_key ~ring:n` 이다.
   - 열쇠 `k0 = Patch_walk_key.make ~patch_id ~walk_id:w ~event_id:e0` 를 만든다. 패치는 케이블의 패치다. walk 의 끝은 그 walk 를 선언한 패치의 케이블로만 나간다(`lib/patchbay_walk_host.mli:1~3`).
   - `Patch_walk_key.output_event_id k0` 가 사건 id 와 같아야 한다(`lib/patch_walk_store/patch_walk_key.mli:38~42`). 문자열을 풀지 않는다. 같은 함수로 만든 값을 견준다.
   - 앞 번호가 시작한 walk 의 늦은 끝은 3번이 틀린다. 그 번호는 이미 끝났다.

| 경우 | 바뀌는 것 | Patchbay 장부 |
|---|---|---|
| 셋 다 맞고 walk 가 답했다 | 결과(`answered` 나 `invalid_output`)를 적는다 | `Delivered { row_id = Some 요청 id }` |
| 셋 다 맞고 walk 가 막혔거나 실패했거나 답 파일이 지워졌다 | `Walk_unanswered` 시도를 덧붙인다. 번호가 하나 는다 | `Delivered { row_id = Some 요청 id }` |
| 같은 walk 끝이 이미 적혔다 | 없다 | `Already_held` |
| 다른 쪽(slot 이나 다른 walk)이 먼저 결과를 적었다 | 없다 | `Not_delivered Exact_request_settled` |
| 그 설치·출력에 그 id 의 끝나지 않은 요청이 없다. 다른 설치의 요청 id 를 주제로 단 사건도 여기다 | 없다 | `Not_delivered Exact_request_absent` |
| 3번이 틀리다. Fusion 의 끝, 다른 패치·walk 의 끝, 다른 사건이 시작한 walk 의 끝, 앞 번호의 끝 | 없다 | `Not_delivered Not_its_rings_reply` |
| slot 호출이 도는 중이거나, `claim` 을 못 잡았거나, 저장소를 못 읽었거나, 권한 검사가 거절했다 | 없다 | `Refused { detail }`. walk 가 다시 보낸다 |

- `Not_delivered` 셋은 passage 의 새 값이다(C4b). walk 는 이것을 다시 보내지 않는다. `Refused` 는 다시 보낸다(`lib/patchbay_runtime.ml:1651~1674`, `lib/patchbay_walk_host.ml:179~182`). 다음 보냄은 결과가 생긴 뒤면 `Exact_request_settled` 로 멈춘다.
- 「같은 walk 끝이 이미 적혔다」는 마지막 시도가 같은 번호, 같은 (패치, walk)의 `Filled` 나 `Walk_unanswered` 인 경우다.
- 권한 검사가 거절하면 채우기는 결과를 적지 않는다. 다음 호스트 사이클의 `run` 이 같은 검사로 `not_allowed` 를 적는다(`lane_addon_exact.ml:1430~1450`). 거절 결과를 쓰는 곳은 `run` 하나로 둔다.

###### `Lane_addon_exact.fill`

- `run` 과 같은 `claim` 열쇠를 잡는다(`lane_addon_exact.ml:1380~1382`). 잡지 못하면 `Refused` 다.
- 보관된 기록을 읽는다. 기록이 없거나 이미 `final` 이 있으면 위 표대로다. 마지막 시도가 `Started` 면 slot 호출이 돌고 있으니 `Refused` 다.
- `run` 의 검사를 다시 한다. 선언된 출력, `schema_for_request`, `authorize_request`, `before_dispatch` 다(`:1440~1481`). 요청이 기다리는 동안 선언이 바뀔 수 있다.
- 끝에 따라 적는다.
  - `out.answered`: 답 파일을 포인터로 읽는다(`Patch_walk_receipt.read_pointed_answer`, `lib/patchbay_fusion_brief.ml:164~168`).
    - 읽히면 그 바이트를 JSON 으로 읽는다. 읽히면 `validate_answer`(`lane_addon_exact.ml:159~164`)와 `authorization.validate_output` 을 건다. 둘 다 지나면 `Answered { output; slot = "walk:<walk id>"; usage = None }` 이다.
    - JSON 이 아니거나 스키마에 맞지 않으면 `Invalid_output { detail }` 이다. 모델이 답을 냈고 그 답이 틀린 경우다. slot 길의 `invalid_output` 과 같은 사실이다(`lane_addon_exact.mli:83~84`).
    - 고치지 않는다. 코드 울타리를 벗기거나, 앞뒤 글을 자르거나, 비슷한 키를 맞추지 않는다.
    - 파일이 지워졌으면(`Ok None`) `Walk_unanswered { ending = Answer_gone }` 이다. 저장소를 못 읽으면(`Error`) `Refused` 다.
  - `out.blocked`: `Walk_unanswered { ending = Blocked }` 다.
  - `out.failed`: `Walk_unanswered { ending = Failed }` 다.
- 결과를 낼 때는 `answered` 와 `invalid_output` 말고는 내지 않는다. 크기 거절(`input_refused`)과 출력 한도(`output_limit_reached`)는 provider 가 말한 사실이다. walk 의 끝은 그것을 말하지 않는다.
- 결과를 적을 때 새 시도 `Filled { ring; by; final }` 를 덧붙이고 기록의 `final` 을 적는다.
  - `by = { patch_id; walk_id }` 다. walk 의 시작 사건 id 는 적지 않는다. `(선언, 요청, ring)` 과 `by` 에서 다시 계산된다. 답 파일의 digest 도 적지 않는다. walk 영수증이 그 답을 가리킨다(`lib/patch_walk_store/patch_walk_receipt_record.mli:45~49`).
  - 끝난 모양의 자세한 까닭(막힘의 종류, 실패의 종류)은 다시 적지 않는다. `by` 와 `ring` 이 가리키는 walk 영수증이 적는다.
- 결과가 아닐 때 `Deferred (Walk_unanswered { ring; by; ending })` 를 덧붙인다.
  - `ending` 은 닫힌 종류 `Blocked | Failed | Answer_gone` 이다. 자세한 까닭은 위와 같이 walk 영수증에 있다.
  - 시각(`until`) 칸은 두지 않는다. walk 의 끝은 provider 가 말한 시각을 싣지 않는다. `walk_end` 는 `Walk_answer | Walk_refused | Walk_crashed` 뿐이고(`lib/patch_walk_laws/patch_walk_laws.mli:223~226`), 말한 대기 안에 있던 후보도 `Walk_crashed` 로 접힌다(`lib/keeper/keeper_patch_walk_ending.mli:42~45`). 읽을 값이 없는 칸이다.
  - 다음 번호는 다음 호스트 사건에 울린다. 채우기는 호스트를 깨우지 않는다. slot 의 `Provider_refused` 와 같다(`lane_addon_exact.mli:170~171`). `wake_expired_exact_waits` 도 이 값에 거짓이다(`lane_addon_runtime.ml:6680~6699`). 깨우면 rate limit 으로 바로 실패하는 walk 가 쉬지 않고 돈다.
  - 결과로 적지 않는 까닭: 막힘·실패는 모델이 답을 낸 사실이 아니다. `invalid_output` 으로 적으면 기록이 「모든 slot 이 답했고 스키마에 맞는 답이 없다」를 말한다(`lane_addon_exact.mli:83~84`). 퀴즈는 그것을 출제 실패로 끝내고(`operator_quiz_results.ml:40`), candle 은 끝난 거절로 읽는다(`lib/server/server_candle_appraiser.ml:180~181`). slot 길이었으면 `Provider_refused` 로 다시 시도됐을 일이다.
- 결과를 적은 뒤에는 그 선언의 인스턴스마다 `wake_host` 를 부른다. 운영자 질문에 답할 때와 같은 꼴이다(`lane_addon_runtime.ml:6784~6797`). 다음 호스트 사이클에서 워커가 결과를 받는다.
- 워커가 받는 모양은 바뀌지 않는다. `slot` 은 글자일 뿐이고, 그 값으로 갈래를 나누는 워커는 없다. 퀴즈는 `slot` 을 읽지 않는다(`operator_quiz_results.ml:26~46`, `:140~152`). Python 워커 공용 코덱은 글인지만 본다(`addons/exact_worker.py:130~140`).
- 보관된 결과를 다시 줄 때도 `run` 이 다시 검사한다(`lane_addon_exact.ml:1458~1467`). 채운 결과도 같은 검사를 다시 지난다.

기록 타입(`lib/lane_addon/lane_addon_exact.ml(i)`).

- `recorded_attempt`(`:451~459`)에 `Rang of { ring : int; incarnation : string }` 와 `Filled of { ring : int; by : filler; final : call_final }` 를 더한다.
- `not_final`(`lane_addon_exact.mli:172~176`)에 `Walk_unanswered of { ring : int; by : filler; ending : walk_unanswered }` 와 `Walk_awaited of { ring : int }` 를 더한다.
- `validate_record`(`:581~611`)의 새 법칙.
  - 열린 기록은 `Deferred`·`Rang` 이 이어지고 마지막에 `Started` 가 하나 올 수 있다.
  - `Rang`·`Walk_unanswered`·`Filled` 의 `ring` 은 1 더하기 그 앞의 `Walk_unanswered` 수다. 아니면 거절한다.
  - `Filled` 는 `Completed_call` 처럼 결과를 정한 시도다. 기록의 `final` 은 `Call_final` 이고 `Filled` 의 `final` 과 같다.
  - 기록에 `Deferred (Walk_awaited _)` 가 있으면 거절한다.
- 시도를 경우마다 따지는 `match` 는 13 곳이다. 모두 `Rang`·`Filled` 갈래를 받는다.
  - 코덱 둘: `recorded_attempt_to_json`(`:461~471`), `recorded_attempt_of_json`(`:473~503`).
  - `validate_record` 안 다섯: `:585~589`, `:590~598`, `:599~602`, `:605~608`, `:616~624`.
  - `proof_matches_attempt`(`:872~889`). `Rang`·`Filled` 자리를 가리키는 증명은 `Error` 다. walk 의 채우기에는 실행 증명이 없다. JSON 이 달라 거절되기를 기대하지 않고 갈래로 적는다.
  - `latest_attempt_ordinal`(`:1039~1043`), `:1168~1170`, `:1316~1325`, `:1330~1333`, `run` 의 복구(`:1413~1428`).
- `not_final` 을 따지는 곳: 코덱(`not_final_reason`, `not_final_to_json`, `not_final_of_json`, `lane_addon_exact.mli:191~200`), `wake_expired_exact_waits`(`lane_addon_runtime.ml:6687~6697`).

###### 끝을 다시 보낸다

- 지금 walk 의 끝은 settle 때 고정한 케이블로만 간다(`lib/patchbay_walk_host.ml:139~147`). 그 뒤 패치를 고치면 기다리던 케이블에도 보내지 않는다(`:154~160`). 가드의 까닭은 「같은 케이블이 이제 다른 수신자로 갈 수 있다」다(`:154~156`).
- `in.exact` 수신자에게는 그 까닭이 서지 않는다. 짝짓기가 받는 쪽을 한 요청으로 묶는다.
  - 채우기는 사건 id 가 `output_event_id (make ~patch_id ~walk_id ~event_id:(울림 id 선언 요청 n))` 와 같을 때만 기록을 바꾼다. 선언·요청·지금 번호 가운데 하나라도 다르면 사건 id 가 다르다. 둘 다 길이를 앞에 붙인 sha256 이라 겹치지 않는다(`patchbay_addon_chain.ml:240~245`, `patch_walk_key.mli:38~42`).
  - 그래서 고친 패치의 그 케이블이 다른 설치·출력으로 가면 `Not_its_rings_reply` 나 `Exact_request_absent` 다. 아무것도 바꾸지 않는다. 지난 답이 다른 요청에 들어갈 길이 없다.
- 고치는 곳 둘.
  1. `publish_settled`(`patchbay_walk_host.ml:149~160`). 패치가 settle 때와 다르면 지금 `allowed_now` 는 빈 목록이다. 이것을 「settle 때 받는 쪽으로 적힌 케이블 가운데, 지금 패치에서도 이 walk 의 끝에서 `in.exact` 로 가는 케이블」로 바꾼다.
     - 새 함수 `Patchbay_engine.walk_reply_cables` 가 `walk_end_cables`(`lib/patchbay/patchbay_engine.ml:450~464`)에서 `to_jack.port` 가 `In_addon_exact _` 인 것만 남긴다. `in_port` 를 경우마다 따진다.
     - 다른 케이블은 지금처럼 보내지 않는다.
     - 효과: 채우기가 `Refused` 로 미룬 끝을 `publish_owed`(`lib/patchbay_walk_host.mli:144~151`)가 다시 보낸다. 그사이 운영자가 같은 패치의 다른 곳을 고쳐도 답 케이블은 받는다.
  2. `held`(`:345~349`). 같은 번호가 다시 울려 영수증이 이미 있으면, 지금은 `Settled` 만 다시 내보낸다. 이것을 바꾼다. `Settled` 와 `Emitted` 모두 지금 패치의 `walk_reply_cables` 로 정착된 끝을 한 번 보낸다.
     - 영수증의 받는 쪽 목록은 바꾸지 않는다. 이 보냄의 결과도 영수증에 적지 않는다. `send_once`(`:426~453`)와 같은 꼴이다. 무엇을 받았는지는 exact 기록이 적는다.
     - 같은 번호가 다시 울리는 때는 서버가 다시 뜬 뒤 하나다(「한 번 울린다」). 그래서 이 보냄은 번호마다, 프로세스마다 한 번이다.
     - 효과: settle 뒤에 id 를 바꿨거나 새로 그은 답 케이블도 다음 시작에 끝을 받는다.
- 답 파일이 지워졌을 때. walk 답은 영수증이 `Emitted` 가 되고 `retention_days` 뒤 지워진다(`lib/patch_walk_store/patch_walk_answer_prune.mli:1~11`). 그때 `read_pointed_answer` 는 `Ok None` 을 준다(`lib/patch_walk_store/patch_walk_receipt.mli:109~120`). 채우기는 이것을 `Walk_unanswered { ending = Answer_gone }` 로 적는다. 번호가 하나 늘고 다음 호스트 사건에 새 번호로 울린다. `Refused` 로 두지 않는다. `Refused` 면 다시 보낼 때마다 같은 일이 끝없이 난다.

###### 한 요청이 끝나지 않는 경우

- 시간이 지나도 죽이지 않는다(`docs/constitution.xml:192`).
- 끝을 받을 케이블이 처음부터 없는 경우는 저장이 막는다(C4c 답 배선 법칙).
- 남는 경우는 하나다. walk 가 끝난 뒤 채우기가 받기 전에, 운영자가 그 패치의 답 케이블 id 를 바꾸거나 패치를 끈다.
  - 꺼진 패치는 `walk_exits` 가 찾지 않는다(`lib/patchbay_runtime.ml:1801~1805`). 그래서 기다리던 받는 쪽은 다음 정비 때 「보낼 수 없음」으로 닫힌다(`lib/patch_walk_store/patch_walk_receipt.mli:68~73`). 영수증은 `Emitted` 가 된다.
  - 그 끝은 패치가 켜진 채 서버가 다시 뜰 때 다시 울림에서 지금 패치의 답 케이블로 간다(「끝을 다시 보낸다」의 2).
  - 그 전에 운영자가 slot 표를 두면 다음 호스트 사이클에 slot 이 채운다(「누가 채우나」).
  - 바로 닫으려면 패치 저장이 Lane 호스트 사건이어야 한다. 지금 패치 저장(`Patchbay_toml.save_atomic`)은 Lane 호스트를 깨우지 않는다. 저장마다 모든 Add-on 호스트를 깨우는 길을 이 창 하나 때문에 더하지 않는다.

###### Fusion 은 채우지 않는다

- Fusion 의 답은 자유 글이고 JSON 을 요구하지 않는다(`docs/constitution.xml:177`). 채우려면 Fusion 이 JSON 을 약속해야 한다. 그 계약을 이 RFC 가 바꾸지 않는다.
- Fusion 의 끝을 `in.exact` 에 그으면 저장은 된다. 배달마다 `Not_its_rings_reply` 로 아무것도 바꾸지 않는다.
- `out.exact` → Fusion 은 된다. 심의가 요청을 글로 읽는다. 그러나 그 심의 뒤에 돈 walk 는 채우지 못한다. 그 walk 는 울림이 아니라 심의의 끝이 시작했다(짝짓기 3번). 채우는 walk 는 울림을 직접 받아야 한다.
- Fusion 만 울림을 받은 경우는 `Ring_taken` 이 아니다. walk `in.run` 배달이 없기 때문이다. 요청은 「표 없음」처럼 기다린다.

##### C4e. 카드, 대시보드, 안내서

카드.

- `out.exact:<출력>` 은 표가 없을 때 「울림」, 표가 있을 때 「울리지 않음: slot 이 채운다」로 그린다. 표를 읽는 일은 A1b 의 slot 표시와 같다.
- `in.exact:<출력>` 은 exact output 마다 하나 내민다.

대시보드 `dashboard/src/workspaces/lanes/patchbay-model.ts`. 서버 판정을 따라 한다.

- in 잭 이름 읽기(`:735~740`)에 `exact:<출력>` → `{ kind: 'addon_exact', output }` 을 더한다. 지금은 모르는 이름이라 `null` 이다.
- Add-on 이 받는 잭(`:1112~1119`)에 `addon_exact` 를 더한다. 지금은 `addon_refresh` 와 `addon_act` 만 받는다. `isAdmin === false` 면 `operator_authority_required` 다. `addon_act` 와 같다.
- 운영자 권한 잭(`inPortNeedsOperatorAuthority`, `:997~999`)에 `addon_exact` 를 더한다.
- 턴 없는 고리.
  - `addScopedTurnlessEdges`(`:932~943`)는 받는 잭이 `addon_exact` 인 케이블을 변으로 넣지 않는다. 서버의 `FC.turnless_edge` 와 같다.
  - `canConnectJacks` 는 받는 잭이 `addon_exact` 면 `detectTurnlessCycle`(`:1139~1144`)을 부르지 않는다.
- 시험(`dashboard/src/workspaces/lanes/patchbay-walk-jacks.test.ts`, `canConnectJacks` 시험 자리 `:96~112`).
  - 울림 케이블(`addon:…/operator-quiz.out.exact:grade` → `walk:grader.in.run`)이 있을 때 `walk:grader.out.answered` → `addon:…/operator-quiz.in.exact:grade` 가 `{ ok: true }` 다.
  - 같은 것을 `isAdmin: false` 로 그으면 `operator_authority_required` 다.
  - 같은 울림 케이블 아래 `walk:grader.out.answered` → `addon:…/operator-quiz.in.act:compose` 는 `turnless_addon_cycle` 이다.

안내서 `docs/guides/operator-quiz.md` 에 「walk 로 채우기」 절과 위 채점 walk 예시를 싣는다. `docs/guides/lane-addon-toml.md` 의 exact lane 절에 「표가 없으면 울린다」를 적는다.

##### 노출: 채점 요청은 Keeper 에게 가지 않는다

`grade` 요청에는 정답과 운영자의 답이 있다. 그 글이 가는 곳을 코드로 확인했다(`399cad3b8f4`).

| 자리 | 누가 읽나 |
|---|---|
| Lane store 의 exact 기록 | `Lane_addon_exact` 와 저장소 검사만 읽는다(`rg load_exact_request lib`). Keeper 도구 길이 없다 |
| 울림 사건과 Keeper 행 | 포인터만 싣는다. 포인터를 글로 읽는 곳은 walk 와 Fusion 이다 |
| 이미 저장된 `out.all` 케이블 | 울림을 듣지 않는다(C4a). walk 가 요청 글을 읽으려면 운영자가 `out.exact:<출력>` 을 새로 긋는다 |
| walk 영수증의 입력 글 | `Patchbay_walk_host` 만 읽는다. GraphQL 과 대시보드는 walk 영수증을 읽지 않는다(`rg -l "Patch_walk_receipt" lib dashboard/src`) |
| walk 실행 | 주인 Keeper 의 런타임으로 돌되 세션이 없다. 버리는 이름과 자기 폴더로 돌고, 그 폴더는 끝나면 지운다(`lib/keeper/keeper_turn_driver.ml:4608~4630`, `lib/keeper/keeper_patch_walk_run.mli:1~8`, `lib/keeper/keeper_request_source.mli:1~9`) |
| walk 도구 | 웹 검색 하나다(`lib/patch_walk_laws/patch_walk_laws.mli:20~21`). Keeper 이름으로 도구 기록·승인·Gate 영수증을 남기지 않는다(`lib/keeper/keeper_patch_walk_tools.mli:1~8`). Board 에 쓰는 도구가 없다 |
| walk 런타임의 provider | 요청 글을 받는다. slot provider 와 같은 처지다 |
| walk 답 | 그 답을 듣는 케이블로만 간다. 채점 walk 의 답을 Keeper 에게 긋는 것은 운영자 권한 패치의 선택이다 |

- 채점 walk 는 `tools = []`, `memory = "none"` 으로 둔다. 웹 검색에 채점 글이 실리지 않는다.
- V1 의 남은 길(Keeper 내장 도구가 `.masc` 를 직접 읽음)은 여기에도 같다(§3.1).

### 3.5 Rack 계약이 덮는 것

RFC #60514 의 규칙은 둘로 나뉜다. Lane 영수증 규칙 L1~L7 은 모든 Lane 동작에 걸린다. 장부 규칙 C1~C5 와 이은 규칙 J1~J6 은 `patchbay:<64hex>` 요청에만 걸린다(그 RFC §2). Lane 과 장부는 이미 뽑은 함수를 부른다(`lane_addon_runtime.ml:1277`, `:1311`, `:1426`).

| 길 | 덮는 규칙 | 이 RFC 가 더하는 것 |
|---|---|---|
| C1 케이블 `compose`, C3b `compose_from_refs` | L1~L7, C1~C5, J1~J6 | 없다. 퀴즈가 케이블 본문을 받게 될 뿐이다 |
| C2 시계 → `in.act` | 위와 같다 | 회차 → 사건 id 가 결정적이라는 전제. 사건 id 로 요청 id 가 정해진다 |
| `masc_schedule_lane_act_create` | L1~L7 | 없다. 완료 신호는 울리지 않는다 |
| C3a `read_ref` | 덮지 않는다. 읽기다 | 결과 블롭은 SHA-256 으로 고정된다 |
| C4 `in.exact` 채우기 | 덮지 않는다. 동작이 아니라 exact 결과다. exact 기록의 규칙이 덮는다(`lib/lane_addon/lane_addon_exact.mli:1~13`) | 요청 하나에 결과 하나, 먼저 적힌 결과가 이긴다. 채우기도 `run` 과 같은 `claim` 열쇠를 잡는다. 새 시도 `Rang`·`Filled` 와 새 까닭 `Walk_unanswered` 는 `validate_record` 가 본다(§3.4 C4d) |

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
| 세션 하나의 `author` 요청은 많아야 `2 + ⌈log₂ max(1, m₀)⌉` 개다. `narrow` 는 범위를 한 번 좁히고, 그다음 재료를 `⌈m/2⌉` 로 줄이고, 하나 이하면 끝낸다. `(범위, 재료 수)` 가 사전식으로 줄어든다(§3.4 C4c) | 호스트가 크기 거절을 provider 가 말한 대로 전한다. walk 의 채우기는 크기 거절을 내지 않는다 |

- 워커가 부르는 함수: 세션 `step`, 채점 `step`, `verdict`, `changed`, 행을 낼지 정하는 `shows_key`, 다시 물을 요청을 정하는 `narrow`.
- `narrow` 는 재료를 목록 대신 개수로 받고 남길 꼬리의 길이를 준다. 워커가 그 길이로 재료를 자른다(`operator_quiz_flow.ml:186~187`).
- `Operator_quiz_session.fold` 는 사건마다 세션 `step` 을 부른다. `None` 이면 지금처럼 「모순된 기록」으로 거절한다(`operator_quiz_session.mli:33~37`).
- C1·C3 은 이 상태 기계를 바꾸지 않는다. 세션이 열리는 까닭과 재료의 출처만 다르다. 그래서 D 는 C 앞에 둔다. C 의 층이 증명된 모델 위에서 움직인다.
- C4 도 바꾸지 않는다. 결과를 누가 만들었는지만 다르다. 워커가 받는 결과의 모양은 같다(§3.4 C4d).

## 4. 층

층 하나가 PR 하나다. 시험은 새로 생기는 P0~P2 동작에만 쓴다. 빌드와 시험은 CI 가 돌린다(`type-check`, `test.yml`, `rocq-proofs`).

| 층 | 하는 일 | 고치는 파일 | 시험 | 확인 |
|---|---|---|---|---|
| V1 | `narrow_by_records`, `effective_visibility`, `installation_questions ~access` | `lib/lane_addon/lane_addon_runtime.ml(i)`, `lib/server/server_routes_http_routes_lane_addons.ml`, `lib/graphql_lane_addons.ml`, `test/test_lane_addon_host_cycle.ml`(`installation_questions` 를 부르는 `:1761`, `:1877`), `docs/guides/operator-quiz.md`, `docs/guides/lane-addon-toml.md`, `changelog.d/` | (1) 기록 권한이 있는 선언은 `Operator_only` 로 붙고, Keeper 권한 `slice` 는 퀴즈 행을 못 읽는다. (2) 기록 권한이 있는데 `shared` 로 적힌 보관 기록을 Keeper 권한 `slice`·`observe`·`evidence` 가 못 읽는다. 같은 revision 에 그 기록이 있어도 선언은 `Records_unsettled` 없이 붙는다. (3) Keeper 권한의 REST 질문 목록과 GraphQL `laneAddonAsks` 에 퀴즈 질문이 없다 | 시험 셋이 고치기 전 커밋에서 실패하고 고친 뒤 통과한다. `rg -nw "visibility_of_fields" lib/` 가 정의, `effective_visibility` 안, Broadcast 기록(`lane_addon_runtime.ml:5634`) 세 곳만 보인다. 안내서의 「Keeper 는 `masc_lane_act` 로 이 action 을 보낸다」(`docs/guides/operator-quiz.md:247`)가 지워졌다 |
| A1a | 출력 잭에서 exact output 빼기. `[world.actions] cabled` | `lib/lane_addon/lane_addon_manifest.ml`, `lane_addon_types.ml(i)`, `lib/graphql_patchbay.ml`, `lib/patchbay/patchbay_jack_rings.ml(i)`, `addons/trpg-table/lane.toml`, `addons/camera/lane.toml` | (1) `Query.patchbay` 가 exact output 을 출력 잭으로 내밀지 않는다. (2) `cabled` 밖의 동작 id 에서 나가는 케이블은 `fromJackProduced = false` 다. (3) 선언에 없는 출력에서 나가는 케이블이 있는 패치도 저장되고, 그 케이블만 `fromJackProduced = false` 이며 같은 패치의 다른 케이블은 `true` 다 | `Query.patchbay` 가 trpg-table 에 `in.act:resolve` 만 내민다 |
| A1b | 카드에 기록 권한과 exact slot 보이기. 도구 이름 잭 지우기 | `schema.graphql`, `lib/graphql_patchbay.ml`, `dashboard/src/workspaces/lanes/patchbay-rack.ts` 와 그 시험 | 없다. 화면 문구를 보는 시험은 만들지 않는다 | 브라우저 실측 스크린숏을 PR 본문에 둔다 |
| A2 | 퀴즈 출력 일곱. `out.quiz` 삭제. revision 올리기 | `addons/operator-quiz/lane.toml`, `docs/guides/operator-quiz.md`, `changelog.d/` | 없다. 울리지 않는 케이블은 A1a 가 시험한다 | `Query.patchbay` 가 퀴즈에 출력 잭 일곱을 내민다 |
| A4 | 공부 코치 템플릿(A3 의 패치 포함). 적용할 때 운영 Keeper 고르기. 카드 키는 없다 | `config/patch-templates/preset-study-coach/`(`card.toml`, `patch.toml`, `groups/study-coaches.toml`), `docs/guides/operator-quiz.md`(「코치에게 결과 보내기」 절), `dashboard/src/workspaces/lanes/patchbay-rack.ts`, 새 `patchbay-preset-walk-host.ts`, `patchbay-preset-outputs.ts`(`:195~196` 문구), 그 시험, `test/test_patchbay_templates.ml` | (1) walk 를 선언한 템플릿은 walk 주인을 시험용 운영 Keeper 로 바꾸고 켠 사본이 거절 없이 저장된다. (2) `test_every_cable_starts_from_a_ringing_jack` 이 템플릿의 walk 를 넘겨 묻고 코치 템플릿도 지난다. (3) 대시보드: 템플릿 패치에 walk 가 있으면 고르는 칸이 뜨고, 고른 운영 Keeper 가 모든 walk 의 `keeper` 가 되며 `operator_authority = true`, `enabled = false` 로 저장된다. 운영 Keeper 가 없으면 적용 버튼이 막힌다. walk 가 없는 템플릿에는 칸도 문구 변화도 없다 | 시험 셋 통과. 브라우저 실측 스크린숏을 PR 본문에 둔다 |
| B | Add-on 질문 알림. 질문은 V1 의 `installation_questions ~access:Operator_configuration` 으로 읽는다 | `lib/server/server_operator_waiting.ml(i)`, `lib/server/server_web_push.ml`, `dashboard/src/shell/shell-state.ts`, Inbox 화면, `docs/guides/operator-quiz.md` | (1) 열린 퀴즈 질문이 `current` 에 있고 답한 것은 없다. (2) 답하면 `Ended` 가 나온다 | 질문을 내고 데스크톱 알림과 Inbox 항목을 실측한다 |
| D1 | Rocq 모델과 정리, 뽑은 모듈. 제품은 아직 부르지 않는다 | `proofs/operator_quiz/`, `lib/operator_quiz_laws/`, `proofs/suites.tsv`, `proofs/README.md` | 없다. 증명이 시험이다 | `rocq-proofs` 통과. `Print Assumptions` 가 모두 공리 없이 닫힌다 |
| D2 | 세션 fold, 판정, 다시 묻기가 뽑은 함수를 부른다 | `lib/operator_quiz/operator_quiz_session.ml`, `operator_quiz_grading.ml`, `operator_quiz_rows.ml`, `operator_quiz_flow.ml`(`reduce` 가 `narrow` 를 부른다), `lib/operator_quiz/dune` | 없다. 동작이 같다. 기존 퀴즈 시험이 그대로 통과한다 | 네 파일에 상태 전이와 줄일 길이를 고르는 손 `match` 가 남지 않는다 |
| C1 | 케이블 `compose`, `cabled_questions`, act 답 코덱 | `addons/operator-quiz/lane.toml`, `lib/operator_quiz_worker/operator_quiz_worker_tools.ml`, `operator_quiz_worker_state.ml`, `lib/operator_quiz_worker/dune`(`masc.lane_action_wire`), `docs/guides/operator-quiz.md` | (1) 케이블 본문과 바인딩 수로 세션이 열리고 `confirmed` 다. (2) `cabled_questions` 가 없으면 `failed_before_effect` 다. (3) 케이블 → 장부 confirmed → `out.action_completed:compose` 가 울린다 | 시험 셋 통과 |
| C2a | `Mod_clock` 주소와 저장 규칙. 사건은 아직 내지 않는다 | `lib/patchbay_stage/patchbay_first_class.ml(i)` 와 `module_addr` 를 경우마다 따지는 모든 파일. `rg -l Mod_walk lib test` 가 26 파일을 보인다(`399cad3b8f4`). lib: `patchbay_stage/patchbay_sticky_dock.ml`, `patchbay/patchbay_engine.ml`, `patchbay/patchbay_fusion_wiring.ml`, `patchbay/patchbay_jack_rings.ml`, `patchbay/patchbay_loop.ml`(`owner_kind` 는 `OK_Other`, Rocq 모델은 그대로), `patchbay/patchbay_producer.ml`, `patchbay/patchbay_reseat.ml`, `patchbay/patchbay_signal.ml`, `patchbay/patchbay_toml.ml`, `patchbay/patchbay_walks.ml`, `patchbay_causes/patchbay_causes.ml`, `patchbay_addon_evidence.ml`, `patchbay_runtime.ml`, `patchbay_webhook_outbound.ml`, `graphql_patchbay.ml`, `graphql_patchbay_jack_parts.ml`. test: `patchbay_stage/test_patchbay_stage.ml`, `patchbay_stage/test_patchbay_sticky_dock.ml`, `test_patchbay_core.ml`, `test_patchbay_example_patches.ml`, `test_patchbay_jack_rings.ml`, `test_patchbay_loop.ml`, `test_patchbay_producer.ml`, `test_patchbay_walk_host.ml` | (1) `clock:<id>.out.tick` → `in.act` 는 운영자 패치에서 저장되고, `schedule:<id>.out.tick` → `in.act` 는 그대로 거절된다 | 시험 통과. `_ ->` 를 더하지 않고 모든 `match` 에 갈래를 적는다 |
| C2b | `masc.patchbay_clock` 예약 종류, 소비자, 회차 → 사건 | `lib/schedule/`, `lib/server/server_schedule_consumers.ml`, `lib/patchbay/patchbay_producer.ml(i)`, `lib/patchbay_runtime.ml(i)` | (1) 같은 회차를 두 번 넘겨도 동작은 한 번이다. (2) Keeper 가 만든 시계는 거절된다 | 시험 둘 통과 |
| C2c | 시계 모듈 화면 | `schema.graphql`, `lib/graphql_patchbay.ml`, `dashboard/src/workspaces/lanes/` | 없다 | 브라우저 실측 |
| C3a | 호스트 요청 `read_ref` | `lib/lane_addon/lane_addon_host_request.ml(i)`, `lane_addon_runtime.ml`, `lib/patchbay_fusion_brief.ml(i)`, `docs/guides/lane-addon-toml.md` | (1) 동작 본문에 없는 포인터는 `not_allowed` 다. (2) `Operator_only` 가 아닌 설치의 `read_ref` 는 `not_allowed` 다. (3) Board 글 포인터는 글과 SHA-256 을 준다 | 시험 셋 통과 |
| C3b | 퀴즈 `compose_from_refs`, pin `cable_ref` | `lib/addon_records/addon_records_pin.ml(i)`, `lib/operator_quiz/`, `lib/operator_quiz_worker/`, `addons/operator-quiz/lane.toml`, `docs/guides/operator-quiz.md` | (1) 케이블 포인터의 글로 만든 질문의 인용 확인이 그 블롭을 본다. (2) 글로 읽힌 포인터가 없으면 세션이 `no_material` 로 끝난다 | 시험 둘 통과 |
| C4a | 타입과 코덱. 잭 `out.exact:<출력>`·`in.exact:<출력>`, 포인터 종류 `Exact_request_ref`, 사실 `Addon_exact_requested`, `heard_on_all`. 고리 법칙은 새 잭을 가장 많이 듣는 쪽으로 읽는다(`IP_Addon_refresh` 등). 아직 울리지 않고 채우지 않는다 | `lib/patchbay_stage/patchbay_first_class.ml(i)`, `lib/patchbay/patchbay_signal.ml(i)`, `lib/patchbay_addon/patchbay_addon_chain.ml(i)`, `lib/patchbay/patchbay_loop.ml`, `lib/patchbay/patchbay_walks.ml`(`To_other`·`From_other` 갈래), 그리고 경우를 따지는 나머지 파일(§3.4 C4a 의 37 파일) | (1) 운영자 권한이 없는 패치의 `in.exact` 케이블은 거절된다(`test/test_patchbay_core.ml`). (2) `out_port_matches_fact Out_all (Addon_exact_requested _)` 은 거짓이고 `Out_addon_exact o` 는 참이다. `out.all` 에 `exact_request_ref` 걸러내기를 단 케이블은 `Filter_ref_never_produced` 로 거절된다(`test/test_patchbay_core.ml`) | 시험 둘 통과. `_ ->` 를 더하지 않고 모든 `match` 에 갈래를 적는다 |
| C4b | passage 수신자 `Addon_exact_fill` 와 까닭 셋, `FC.turnless_edge` 와 변을 만드는 일곱 자리, brief 가 `Exact_request_ref` 를 글로 읽기 | `lib/patchbay/patchbay_passage.ml(i)`, `lib/patchbay/patchbay_signal.ml`, `lib/patchbay_stage/patchbay_sticky_dock.ml`, `lib/patchbay_fusion_brief.ml(i)`, `lib/patchbay_runtime.ml`(수신자 연결), `test/patchbay_stage/test_patchbay_sticky_dock.ml`, `test/test_patchbay_core.ml` | (1) `FC.turnless_edge` 가 `in.exact` 로 가는 짝에 `None` 이다. `patch_edges` 와 sticky dock 의 여섯 자리가 같은 판정을 낸다. `in.exact` 만 후보인 카드로 끌면 고리로 거절되지 않는다. (2) brief 가 `Exact_request_ref` 를 요청 글과 스키마로 읽고, 기록의 digest 가 다르면 `Record_unreadable` 이다. (3) passage 의 새 값이 코덱을 오가고, 채우기 전의 `in.exact` 수신자는 `Not_its_rings_reply` 를 적는다 | 시험 셋 통과 |
| C4c | Rocq 법칙 둘. 고리 모델에 `OP_Exact_request`, `FL_Exact_request_ref`, `IP_Addon_reply`. walk 법칙에 `From_exact_ring`, `To_exact_reply`, `Exact_end_unreplied`. OCaml 이 새 잭을 그 값으로 읽는다 | `proofs/patchbay_loop/PatchbayLoopLaws.v`(머리 주석의 가정 포함), `Composition.v`, `Assumptions.v`, 다시 뽑는 `lib/patchbay_loop_laws/patchbay_loop_laws.ml(i)`, `lib/patchbay/patchbay_loop.ml`, `proofs/patch_walk/PatchWalkLaws.v`, `proofs/patch_walk/Assumptions.v`, 다시 뽑는 `lib/patch_walk_laws/patch_walk_laws.ml(i)`, `lib/patchbay/patchbay_walks.ml`, `test/test_patchbay_loop.ml`, `test/test_patchbay_core.ml` | (1) `Next` 배선(`out.exact` → walk, walk 의 세 끝 → `in.exact`)에서 `loop_through` 가 `None` 이고, 켜서 저장된다. (2) 같은 배선의 답 잭을 `in.refresh` 로 바꾸면 `loop_through` 가 `Some _` 다. 둘 다 돌린다. (3) `out.failed` 를 `in.exact` 에 긋지 않은 채점 패치는 켜서 저장할 때 `Exact_end_unreplied` 로 거절된다 | `rocq-proofs` 통과. `Print Assumptions` 가 공리 없이 닫힌다. 시험 셋 통과 |
| C4d | 울림과 채우기. 울림 번호, `install_exact_ringer`, 시도 `Rang`·`Filled`, 까닭 `Walk_unanswered`·`Walk_awaited`, `Lane_addon_exact.fill`, `walk_reply_cables`, `publish_settled`·`held` 의 다시 보냄 | `lib/lane_addon/lane_addon_exact.ml(i)`(타입, 13 곳의 `match`, 코덱, `validate_record`, `run` 의 울림 갈래, `fill`), `lib/lane_addon/lane_addon_runtime.ml(i)`(`install_exact_ringer`, `fill_exact`, `wake_expired_exact_waits`), `lib/patchbay_runtime.ml`(울리는 함수, 채우기 연결), `lib/patchbay/patchbay_engine.ml(i)`(`walk_reply_cables`), `lib/patchbay_walk_host.ml`, `lib/patchbay/patchbay_producer.ml(i)`, `test/test_lane_addon_exact.ml`, `test/test_patchbay_walk_host.ml`, `test/test_patchbay_runtime.ml` | (1) 표가 없는 출력의 요청이 한 번 울리고 `Rang 1` 이 적힌다. 같은 프로세스의 다음 사이클은 기록에 쓰지 않고 울리지 않는다. 다른 incarnation 의 `Rang 1` 은 같은 사건 id 로 다시 울린다. (2) walk 답 JSON 이 그 요청의 `answered` 가 되고 `Filled` 가 적힌다. 워커는 다음 호스트 사이클에 받는다. JSON 이 아닌 답과 스키마에 맞지 않는 답은 `invalid_output` 이다. (3) walk 의 막힘·실패와 지워진 답 파일은 `Walk_unanswered` 이고 결과가 없다. 다음 호스트 사건에 `ring = 2` 의 새 사건 id 로 울린다. 앞 번호의 늦은 끝은 `Not_its_rings_reply` 다. (4) 다른 사건이 시작한 walk 의 끝, 다른 설치의 요청 id, 이미 결과가 있는 요청은 기록을 바꾸지 않고 passage 에 까닭을 남긴다. (5) 채우기가 `Refused` 인 동안 같은 패치의 다른 케이블을 고쳐도 `publish_owed` 가 답 케이블로 다시 보내 채운다. 다시 울린 번호의 `Emitted` 영수증은 지금 답 케이블로 한 번 보낸다. (6) 표가 있는 출력은 울리지 않는다 | 시험 여섯 통과 |
| C4e | 카드, 대시보드, 안내서 | `lib/graphql_patchbay.ml`, `schema.graphql`, `dashboard/src/workspaces/lanes/patchbay-model.ts`(`:735~740`, `:932~943`, `:997~999`, `:1112~1119`, `:1139~1144`), `patchbay-rack.ts`, `patchbay-walk-jacks.test.ts`, `docs/guides/operator-quiz.md`(「walk 로 채우기」 절과 채점 walk 예시), `docs/guides/lane-addon-toml.md`, `changelog.d/` | (1) 대시보드: 울림 케이블 아래 `walk.out.answered` → `in.exact:grade` 가 `{ ok: true }`, 운영자가 아니면 `operator_authority_required`, `in.act:compose` 로 그으면 `turnless_addon_cycle` 이다 | 시험 통과. 브라우저 실측 스크린숏을 PR 본문에 둔다 |

- 순서는 의존 순서다.
  - V1 이 먼저다. B 는 V1 의 `installation_questions ~access` 를 쓴다. C3a 는 V1 이 퀴즈를 `Operator_only` 로 만든 뒤에야 퀴즈가 쓸 수 있다.
  - A2 는 A1a 에 기대지 않는다. `out.quiz` 를 지워도 그 케이블은 지금 판정대로 울리지 않는다(§3.2 A1 의 3번).
  - A4 는 A2 의 `out.scorecard` 를 쓴다. V1 뒤에 와야 「코치는 운영자가 보낸 것만 받는다」가 참이 된다. 퀴즈 설치를 고르는 일은 지금의 `output_binding` 이 맡는다.
  - A3 은 층이 아니다. 패치 파일은 A4 가 템플릿 폴더에 처음 만든다. 같은 스택에서 파일을 만들고 옮기지 않는다.
  - C1 은 A1a 의 `cabled` 를 쓴다. C2a 의 시험은 C1 의 케이블 `compose` 를 쓴다. C2b 는 C2a 의 주소로 사건을 낸다. C3b 는 C1 의 케이블 갈래와 C3a 의 `read_ref` 를 쓴다.
  - D1·D2 는 앞 층에 기대지 않는다. C 앞에 둔다(§3.6).
  - C4a 는 A1a 뒤다. A1a 가 exact output 을 출력 잭에서 뺀 뒤에 요청 잭과 답 잭을 따로 더한다.
  - C4b 는 C4a 의 생성자에 길을 붙인다. C4c 는 C4a 의 생성자를 두 모델의 값으로 읽는다.
  - C4d 는 C4c 뒤다. C4c 전에는 답 배선이 고리로 거절되고 답 배선 법칙도 없다. 그때 울리면 채울 길이 없거나, 끝을 받을 케이블 없이 켜진 패치가 요청을 묶는다.
  - C4e 는 C4d 뒤다. 대시보드가 답 배선을 그리게 하는 것은 서버가 그 배선을 받고 채운 뒤다. C4e 의 카드는 A1b 의 slot 표시를 쓴다.
  - C4 는 퀴즈 파일을 고치지 않는다. 퀴즈의 다시 묻기 상한은 D 가 증명한다(§3.4 C4c).
- 호스트 기능과 퀴즈 변경은 한 층에 섞지 않는다.
  - 섞였던 C3 을 호스트 C3a 와 퀴즈 C3b 로 나눴다.
  - A4 는 호스트 층이다. 퀴즈 파일을 고치지 않는다. 템플릿 폴더와 카드, 대시보드만 고친다.
  - A1a 의 trpg-table·camera `lane.toml` 은 퀴즈가 아니다. 호스트 규칙과 같이 가야 두 패키지의 동작 잭이 사라지지 않는다. 그래서 A1a 에 둔다.
  - B 의 안내서 고침(`docs/guides/operator-quiz.md`)은 문서뿐이다.
- 스택은 짧게 나눈다. 다섯이다: V1·B / A1a·A1b·A2·A4 / D1·D2 / C1·C2a·C2b·C2c·C3a·C3b / C4a·C4b·C4c·C4d·C4e.
  - 둘째 스택은 첫째가 main 에 들어간 뒤 시작한다. A4 의 안내서 절이 V1 을 전제한다.
  - 넷째 스택은 첫째·둘째·셋째가 들어간 뒤 시작한다. C 는 D 가 증명한 모델 위에서 돌고, C1·C3b 와 D2 는 같은 퀴즈 파일을 고친다.
  - 다섯째 스택은 앞 넷이 들어간 뒤 시작한다. C4a 와 C2a 는 같은 `match` 들에 갈래를 더한다. C4e 의 안내서 예시는 A2 의 출력과 A3 의 패치 꼴을 쓴다.
  - C4a 와 C4b 를 나눈 까닭: 둘 다 경우를 따지는 파일이 많다. 타입과 코덱(37 파일의 갈래)과 길(passage, 일곱 자리, brief)을 한 층에 두면 리뷰 한 번에 읽기 어렵다.
- 층마다 시작하기 전에 그 층이 닫는 것과 남은 일을 다시 견준다.

## 5. 운영자가 할 일

### V1 뒤

- 선언은 고치지 않는다. 같은 선언이 같은 설치 ID 로 `Operator_only` 가 된다. 옛 인스턴스의 기록도 그 자리에서 좁혀 읽힌다.
- Keeper 가 만든 퀴즈 예약(`masc.lane_act`)을 취소한다. 두면 회차마다 거절이 쌓인다. `masc_schedule_list` 로 찾고 `masc_schedule_cancel` 로 취소한다. 필요하면 운영자 자격으로 다시 만든다(`POST /api/v1/tools/masc_schedule_lane_act_create`, `docs/guides/operator-quiz.md:106`).
- Keeper 지시문에서 퀴즈를 부르는 줄을 지운다. `compose`·`export`·`dispute` 는 거절되고, `slice` 는 오류 없이 퀴즈 행을 빼고 답한다. Keeper 는 실패를 모른 채 빈 결과를 볼 수 있다.
- 이의는 대시보드 `quiz/questions` 행의 「Dispute this grade」로 건다.
- 퀴즈 출력을 Keeper 에게 보내던 옛 구독은 「읽을 수 없음」만 전한다. 구독은 Keeper 권한으로 읽는다(`lib/lane_addon/lane_addon_subscription.ml:270~274`).
  - 서버는 구독을 지우지 않는다. 운영자가 구독 목록을 다시 저장해 지운다.
  - 운영자 저장은 목록 전체를 쓰고, Keeper 저장은 자기 줄만 쓴다(`lane_addon_subscription.ml:526~532`). 그래서 Keeper 도 자기 구독을 지울 수 있다.

### A1a·A2 뒤: `out.quiz` 와 울리지 않던 잭

- 새 masc 를 깔면 설치가 `masc carried-addon-setup --declared` 를 다시 불러 새 revision 의 패키지 폴더를 쓴다(`docs/guides/operator-quiz.md:140`). 선언은 고치지 않는다.
- 이 잭을 부르는 저장된 케이블은 울리지 않는다. 패치는 거절되지 않고, 같은 패치의 다른 케이블은 그대로 돈다. 옛 이름을 새 출력으로 옮겨 읽는 길은 없다.
  - `addon:<run>/<설치>.out.quiz`
  - exact output 잭: `out.author`, `out.grade`, trpg-table 의 `out.narrate`, candle-appraiser 의 exact output
  - 동작 도구 이름과 내보낸 도구 이름의 완료 잭: `out.action_completed:lane_act`, `out.action_completed:trpg_*` 같은 것
- `in.act:lane_act` 처럼 `cabled` 밖의 동작으로 들어가는 케이블은 지금처럼 보낸 동작이 Lane 에서 거절된다. 거절은 장부에 남는다.
- 운영자가 보는 것: Lanes → Workflows → Patchbay 에서 그 케이블이 「울리지 않음」으로 그려진다. 패치는 편집기에서 여느 때처럼 열린다.
- 운영자가 할 일: 그 케이블의 `from` 을 새 출력(`out.review`, `out.scorecard` 등)으로 바꾸거나 케이블을 지운다. 그대로 두어도 다른 케이블에는 영향이 없다. 서버는 파일을 고쳐 쓰지 않는다.

### A4 뒤

- Lanes → Workflows → Patchbay 의 템플릿 메뉴에서 「공부 코치」를 연다.
- 퀴즈 설치를 고르고, 그 설치의 `scorecard` 출력이 템플릿 자리에 가는지 본다.
- walk 를 맡을 운영 Keeper 를 고른다. 목록이 비면 운영 Keeper 를 먼저 등록한다.
- 코치 그룹의 멤버를 고르고 적용한다. 패치는 운영자 권한으로 꺼진 채 저장된다. 확인한 뒤 켠다.
- 템플릿 메뉴를 쓰지 않으면 안내서 「코치에게 결과 보내기」 절이 가리키는 `patch.toml` 을 복사한다. `concierge` 를 자기 운영 Keeper 이름으로 바꾸고, 퀴즈를 다른 이름으로 설치했으면 run·설치 이름도 바꾼다. 코치 그룹을 만든 뒤 운영자 자격으로 저장하고 켠다.
- 두 길로 두 패치를 다 켜면 코치가 같은 점수표를 두 번 받는다.
- 코치에게 무엇이 가는지는 walk 의 지시문이 정한다. 운영자가 그 글을 고친다.

### C1 뒤

- 케이블로 출제하려면 `[binding]` 에 `cabled_questions` 를 적는다. 적지 않으면 케이블 `compose` 는 거절되고 이유가 장부에 남는다.

### C2 뒤

- 운영자 자격으로 `masc.patchbay_clock` 예약을 만든다.
- 운영자 권한 패치에 `clock:<예약 id>.out.tick` → `addon:<run>/<설치>.in.act:compose` 를 긋는다.
- 시계로 옮기면 같은 시각의 `masc.lane_act` `compose` 예약을 취소한다. 두면 하루에 두 번 낸다.

### C4 뒤

- walk 로 채우려는 exact output 의 `runtime.toml` 표(`[runtime.addon_exact_lanes.<설치>.<출력>]`)를 지운다. 표가 있으면 지금처럼 slot 이 채운다.
- 운영자 권한 패치에 walk 하나와 케이블 넷을 긋는다. 안내서 「walk 로 채우기」 절의 예시다. walk 의 세 끝(`out.answered`, `out.blocked`, `out.failed`)을 모두 `in.exact` 에 긋는다. 하나라도 빠지면 켤 때 `Exact_end_unreplied` 로 거절된다.
- walk 가 막히거나 실패하면 그 요청은 결과 없이 기다리다 다음 호스트 사건에 다시 울린다. 계속 실패하면 exact 기록에 `Walk_unanswered` 가 쌓인다. 그때 walk 의 주인 런타임을 고치거나 slot 표를 둔다.
- walk 가 끝난 뒤 채우기 전에 그 패치의 답 케이블 id 를 바꾸거나 패치를 끄면, 그 끝은 패치가 켜진 채 서버가 다시 뜰 때 다시 간다. 기다리지 않으려면 slot 표를 둔다.
- walk 의 `keeper` 는 운영 Keeper 다. 채점 walk 는 `tools = []`, `memory = "none"` 으로 둔다.
- 다시 slot 으로 바꾸려면 표를 다시 둔다. 기다리던 요청은 다음 호스트 사건에 slot 이 채운다.
- `out.all` 케이블은 울림을 받지 않는다. 지금의 `out.all` 케이블은 C4 뒤에도 같은 사건만 받는다. 울림을 받으려면 `out.exact:<출력>` 을 긋는다.

옮길 데이터는 없다. 퀴즈 로그 형식과 행 모양은 바뀌지 않는다.

## 6. 결정

사용자가 2026-12-20 에 둘을 이 RFC 에 넣기로 정했다. 둘 다 열린 질문이었다.

| 결정 | 내용 | 자리 |
|---|---|---|
| C4 를 넣는다 | walk 가 `author`·`grade` 를 채운다. 고리 법칙은 짝지은 답만 받는다. Fusion 은 채우지 않는다 | §3.4 C4, 층 C4a·C4b·C4c·C4d·C4e |
| 공부 코치 템플릿을 넣는다 | 템플릿 패치에 walk 가 있으면 적용할 때 운영 Keeper 를 고른다. 카드 키는 두지 않는다. 안내서의 절은 남긴다 | §3.2 A3·A4, 층 A4 |
