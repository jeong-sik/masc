---
rfc: "the-operator-quiz-runs-on-patchbay-cables-and-only-the-operator-reads-its-answers"
title: "운영자 퀴즈는 Patchbay 케이블로 움직이고, 답과 정답은 운영자만 읽는다"
status: Draft
created: 2026-12-19
updated: 2026-12-31
author: vincent + claude
supersedes: []
superseded_by: null
related: ["operator-quiz-lane", "a-patch-cable-connects-named-jacks-across-modules", "every-add-on-worker-runs-in-ocaml-and-calls-the-extracted-proofs"]
---

# RFC: 운영자 퀴즈는 Patchbay 케이블로 움직이고, 답과 정답은 운영자만 읽는다

## 0. 요약

- 운영자 퀴즈(`operator-quiz`)는 Patchbay 에 잭 하나(`out.quiz`)로만 닿는다. 기록·예약·출제·채점·질문은 선언, `runtime.toml`, Schedule 안에 고정돼 있다.
- V1 전에는 어느 Keeper 나 퀴즈 출력을 읽었다. 그 출력에 운영자의 답과 정답이 있다(§1.4).
- V1 이 읽기 범위를 먼저 고쳤다. 기록 권한을 가진 설치는 운영자만 읽는다.
  - 이 규칙은 기록 권한에서 나온다. 기록 권한은 선언에도, 보관된 바인딩 기록에도 적혀 있다(§3.1).
  - 그래서 V1 전에 `Shared` 로 적힌 옛 기록도 같은 규칙으로 좁혀 읽는다.
- 그다음 네 묶음을 층으로 넣는다.
  - A 보이게: 출력을 lane 하나에 하나씩 일곱으로 나눈다. 카드에서 울리지 않는 잭을 지운다. 기록 권한과 `author`·`grade` slot 을 카드에 보인다. 코치 Keeper 에게 결과를 보내는 운영자 패치를 안내서에 싣고, 같은 패치를 템플릿으로 싣는다. 템플릿을 적용할 때 walk 를 맡을 운영 Keeper 를 고른다.
  - B 알림: 퀴즈 질문이 대시보드 Inbox, 데스크톱 알림, Web Push 로 간다.
  - C 케이블로 움직이기: 케이블이 `compose` 를 보낸다. 시계 모듈이 예약을 맡는다. 케이블이 가리키는 기록을 재료로 읽는다. walk 가 `author`·`grade` 를 채운다.
  - D 증명: 세션과 채점의 상태 기계를 Rocq 로 증명한다. 워커는 뽑은 함수를 부른다.
- walk 가 `author`·`grade` 를 채운다(§3.4 C4). 사용자 결정(2026-12-20)이다.
  - `runtime.toml` 에 표가 없는 exact output 의 요청이 `out.exact:<출력>` 으로 울린다. 운영자는 그 잭에서 walk 의 `in.run` 으로 케이블 하나를 긋는다.
  - 호스트가 그 walk 의 영수증을 읽는다. 답이 스키마에 맞으면 요청의 결과로 적는다. walk 가 Add-on 으로 답을 보내는 케이블은 없다. 그래서 새 고리가 없고, 고리 법칙과 Rocq 고리 모델을 고치지 않는다.
  - 같은 attach 는 같은 번호를 한 번 보낸다. 받은 walk 가 없던 번호만 다시 보낸다. 호스트는 walk 가 끝날 때, 정비 박자(60초)에, 다른 호스트 사건에 영수증을 읽는다.
  - 답이 없으면 walk 의 끝으로 정한다. 리뷰가 막았거나, 답이 틀렸거나, 요청이 너무 크거나, 모델이 출력 한도나 거절로 멈췄으면 결과로 적는다. 다시 돌아 지날 수 있는 끝이면 번호가 하나 늘고 다시 울린다.
  - provider 가 밝힌 시각이나 운영자의 바꿈을 기다려야 하는 끝이면 그때까지 쉰다. 쉬는 동안 다시 울리지 않는다. 패치를 저장하면 쉼을 버리고 한 번 더 울린다.
  - 이 RFC 의 C4 층은 walk 만 다룬다. 심의(panel)도 채울 수 있게 하는 일은 라디오 대본 RFC 의 3층이 한다(운영자 결정 2026-12-31, §3.4 C4 「심의도 채운다」).
  - 채점 요청은 Keeper 에게 가지 않는다. walk 는 세션 없이 돌고 Keeper 이름으로 아무것도 적지 않는다.
- Keeper 에게 여는 퀴즈 출력은 없다. 코치 Keeper 는 운영자가 골라 보낸 것만 받는다. 운영자 패치나 운영자의 증거 전달이다(§3.1).
- `out.quiz` 는 지운다. 호환 경로는 없다. 그 잭을 부르던 케이블은 울리지 않고, 같은 패치의 다른 케이블은 그대로 돈다(§3.2 A1, §5).
- 새로 더하는 것과 그 자리. 각각 없으면 무엇을 못 하는지 §3 에 적는다.
  - 패키지 키 하나(`[world.actions] cabled`), 바인딩 키 하나(`cabled_questions`).
  - 예약 종류 하나(`masc.patchbay_clock`)와 모듈 하나(`clock:<id>`), 잭 하나(`clock:<id>.out.tick`).
  - 호스트 요청 하나(`read_ref`), 대기 목록 하나(`Installation_questions`).
  - 권한 거절 둘. 둘 다 「누가 운영자 권한으로 무엇을 하는가」라는 사실을 지킨다.
    - Keeper 가 만드는 `masc.patchbay_clock` 예약은 거절한다(§3.4 C2). 시계는 운영자 패치의 동작이 언제 도는지 정한다. Keeper 가 만들면 운영자 권한 동작의 때를 Keeper 가 정한다.
    - `Operator_only` 가 아닌 설치의 `read_ref` 는 `not_allowed` 다(§3.4 C3a). 이 읽기는 운영자 권한이다. 받아 주면 Keeper 가 못 읽던 글이 Keeper 가 읽는 행으로 나간다.
  - 오래 남는 칸의 새 값 하나: 인용 pin 종류 `cable_ref`(§3.4 C3b). pin 은 퀴즈 로그에 적히고 다시 읽힌다(`lib/addon_records/addon_records_pin.mli:1~4`). 이것이 없으면 케이블 재료로 만든 질문이 무엇을 인용했는지 기록에 남지 않고, 인용 확인이 그 바이트를 다시 보지 못한다.
  - C4 의 잭 하나(`out.exact:<출력>`), 포인터 종류 하나(`Exact_request_ref`), 사실 하나(`Addon_exact_requested`). 이것이 없으면 요청을 walk 에 넘길 길이 없다. `out.all` 은 이 사실을 듣지 않는다(§3.4 C4a).
  - exact 기록의 새 값 셋(§3.4 C4c). 기록은 워커가 받은 결과를 누가 정했는지 적는 증거다.
    - 시도 `Filled { patch_walks; final }`: walk 의 끝이 결과를 정했다. 이것이 없으면 walk 의 결과를 slot 호출의 끝(`Completed_call`)으로 적어야 한다. 그러면 기록이 하지 않은 provider 호출을 말한다. `invalid_output`·`input_refused` 결과에는 누가 정했는지 적을 칸도 없다.
    - 「끝나지 않음」 까닭 `Patch_walk_unanswered { patch_walks }`: 울림을 받은 walk 가 모두 끝났고 쓸 답이 없다. 그 가운데 다시 돌아 지날 수 있는 끝이 있다. 이것이 없으면 그 끝을 `invalid_output` 결과로 적어야 한다. 그러면 기록이 모델이 틀린 답을 냈다고 거짓을 말하고, 요청은 다시 시도되지 않는다. 울림 번호도 이 수에서 나온다.
    - 결과의 `answered_by = Slot _ | Patch_walk _`. 지금 `Answered` 의 `slot` 칸을 바꾼다. 이것이 없으면 walk 의 이름이 slot 칸에 들어가 Candle 이 그것을 slot 으로 적는다.
  - walk 의 새 끝 셋(§3.4 C4b). 요청이 너무 크다(`Input_too_large`). provider 가 기다릴 시각을 밝혔다(`Provider_held`, 시각을 같이 나른다). 모델이 출력 한도나 거절로 멈췄다(`Model_stopped`).
    - 크기가 없으면 너무 큰 `author` 요청이 퀴즈의 `input_refused` 로 가지 못하고 끝없이 다시 울린다.
    - 시각이 없으면 그 시각까지 박자마다 다시 울려 채점 글 사본이 쌓인다.
    - 멈춤이 없으면 출력 한도에 닿는 요청이 울릴 때마다 한도만큼 모델을 부르고 다시 울린다.
  - 새 읽기 하나. walk 와 Fusion 이 `Exact_request_ref` 로 exact 요청 글(`system`, `messages`, 스키마)을 읽는다(§3.4 C4a). 두 모듈은 운영자 권한 패치에만 둔다. C3a 의 `read_ref` 는 이 포인터를 거절한다. 채점 요청에는 정답과 운영자의 답이 있다. 이 글은 Keeper 에게 가지 않는다(§3.4 C4 「노출」).
  - 울림의 진행(보냄, 받은 walk, 아무도 받지 않음, 쉼)은 기록에 적지 않는다. 워커 attach 마다 프로세스 메모리의 표에 둔다. 서버가 다시 뜨면 같은 번호를 다시 보내고, walk 영수증이 같은 walk 를 다시 돌리지 않는다(§3.4 C4d).
  - 호스트 사건 하나. 패치를 저장하거나 지우면 울림 표에 칸이 있는 설치를 깨운다. 저장 전에 정한 쉼은 버린다(§3.4 C4d). 이것이 없으면 케이블을 나중에 그은 요청이 그 설치의 다음 호스트 사건까지 멈춘다.
  - 새 Gate, 새 바인딩 기록 칸, 새 설정 키, 새 템플릿 카드 키, 새 passage 수신자, walk 배선 법칙의 새 규칙은 없다. 누가 채우는지는 `runtime.toml` 의 표가 이미 말한다(§3.4 C4). 템플릿의 walk 주인 고르기는 템플릿 패치에 walk 가 있는지로 뜬다. 템플릿 적용에도 서버 검사를 더하지 않는다. walk 의 주인은 켤 때 지금 법칙이 본다(§3.2 A4).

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
- `author`·`grade` 는 `runtime.toml` 의 표가 부르는 모델만 채운다([안내서](../guides/operator-quiz.md)의 「`author` 와 `grade` 를 맡을 모델 정하기」). Keeper·walk·Fusion 은 못 채운다.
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
  - 둘 다 `Lane_addon_host_cycle.installation_questions` 로 모든 선언의 질문을 읽는다(`server_routes_http_routes_lane_addons.ml:936~937`, `lib/graphql_lane_addons.ml:2079`). 읽는 사람을 가리지 않는다.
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
- walk 가 exact output 을 채운다. 호스트가 walk 의 영수증을 읽는다. 새 고리를 만들지 않는다.
- 코치 패치를 템플릿 하나로 적용한다. walk 를 맡을 운영 Keeper 는 적용할 때 고른다.

하지 않는 것.

- Slack 으로 답하기. 답은 운영자 신원으로 와야 하고, Keeper 가 대신 답할 수 없다. 설계가 따로 필요하다.
- `masc_schedule_lane_act_create` 를 지우기. `export` 처럼 케이블로 못 보내는 동작이 이 예약을 쓴다.
- `binding.sources` 열기. 퀴즈는 다른 설치의 출력을 읽지 않는다. 재료는 C3 의 케이블 길로 넣는다.
- 옛 구독(`Lane_addon_subscription`) 기능을 지우기. 케이블 RFC 의 일이다. V1 뒤 퀴즈 구독을 지우는 일은 §5 에 있다.
- 문제 품질 판정. 증명은 규칙만 본다.
- 이미 Keeper 가 읽은 답을 되돌리기. V1 전에 Broadcast 로 낸 증거도 그대로 둔다.
- 심의(panel)가 `author`·`grade` 를 채우는 길을 이 RFC 의 층에서 만들기. 허용은 정해졌고, 만드는 곳은 라디오 대본 RFC 의 3층이다(§3.4 C4 「심의도 채운다」).
- 워커가 내는 exact 요청의 총수나 한 요청의 울림 수에 상한이나 쉬는 시간을 두기. slot 길에도 없다. 퀴즈의 상한은 D 가 증명한다(§3.4 C4d 「다시 묻기의 상한」).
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
- 이 함수를 세 곳이 부른다.
  - 선언: `installation_visibility`(`lane_addon_runtime.ml:4029~4042`)가 `d.binding` 으로 부른다. `shared_storage` 와 같은 갈래다.
  - 선언 파일: `binding_visibility` 가 그 파일의 바인딩으로 부른다. 선언 파일을 경로로 여는 읽기가 이 범위를 따른다.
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

선언의 범위는 `installation_visibility` 에서 나와 카드와 살아 있는 인스턴스까지 간다(`:4044~4075`, `:6492~6493`). 그것만으로는 세 길이 열려 있다. 경로로 여는 선언 파일, 옛 인스턴스의 기록, 질문 목록이다. 그래서 고치는 곳은 넷이다.

- `installation_visibility`: 위 규칙.
- 선언 파일을 경로로 열 때 쓰는 `binding_visibility`: 위 규칙.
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

- `Lane_addon_host_cycle.installation_questions` 가 `~reader` 를 받는다. 호출자가 읽는 설치의 질문만 돌려준다. 판정은 설치 목록과 같은 `Lane_addon_visibility.reads` 다. 그래서 Keeper 의 주인은 그 Keeper 만 읽는 설치의 질문도 본다.
- 거르는 일을 이 함수 안에 둔다. 그래서 길마다 결과가 다를 수 없다.
  - REST `asks_payload`(`server_routes_http_routes_lane_addons.ml:936~937`)는 `read_context`(`:93~96`)의 권한과 부른 사람을 넘긴다.
  - GraphQL `laneAddonAsks`(`graphql_lane_addons.ml:2079`)는 `auth.access` 와 `auth.caller` 를 넘긴다. 같은 파일의 `run_inspect` 가 이미 쓰는 값이다(`:1858`).
  - B 의 알림 목록은 `Operator_configuration` 을 넘긴다(§3.3).
- 지운 선언의 질문은 `m.configuration_visibility` 에 없다(`:6192`). 그래서 운영자만 본다.
- 운영자가 아닌 호출자의 읽기는 읽을 수 없는 선언의 로그를 열지 않는다. 망가진 로그의 오류 글은 그 줄을 인용한다.

V1 뒤에 바뀌는 것.

- Keeper 는 퀴즈를 못 읽고, `dispute` 도 못 보낸다. Act 는 설치를 읽을 수 있어야 한다(`lane_addon_runtime.ml:5835`, `:5839~5844`). 운영자는 대시보드의 행 동작으로 이의를 건다(`lane.toml:115~118`).
- Keeper 의 `masc_lane_observe`·`masc_lane_action_status`·`masc_lane_evidence` 도 거절된다. 옛 인스턴스도 같다.
- Keeper 의 `masc_lane_slice` 는 오류 없이 퀴즈 행을 빼고 답한다. 읽을 수 없는 기록은 건너뛴다(`:3935~3936`). Keeper 에게는 퀴즈가 없는 것처럼 보인다.
- `compose`·`export` 를 부르라는 Keeper 지시문은 더 돌지 않는다. 부를 때마다 읽을 수 없는 설치라는 거절로 끝난다.
- Keeper 가 만든 퀴즈 예약은 회차마다 거절된다. 예약은 만든 사람의 권한으로 돈다(`server_schedule_consumers.ml:764~769`). 거절은 그 회차의 실패로 끝나고, 다음 회차도 같다(`:771~791`).
- 한 Keeper 만 읽는 설치를 `sources` 로 받는 운영자 선언도 기록 권한을 가질 수 있다. 전에는 그 Keeper 의 권한으로 읽는 선언이라 기록 권한이 거절됐다. 이제 `Operator_only` 로 붙고 운영자 권한으로 읽는다.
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
   - C4 가 exact output 마다 잭 하나를 따로 더한다. 요청이 울리는 `out.exact:<출력>` 이다. 출력 잭과 이름이 다르다. 받는 잭은 없다. walk 의 답은 호스트가 읽는다(§3.4 C4a). 카드는 그 잭이 울리는지를 보인다(C4e).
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
- exact output 마다 묶인 slot: `runtime.toml` 의 `[runtime.addon_exact_lanes.<설치>.<출력>]` 의 `steps`([안내서](../guides/lane-addon-toml.md#패키지가-선언하는-exact-output)의 「패키지가 선언하는 exact output」). 표가 없으면 「묶이지 않음」이다.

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
- `source` 에 `Installation_questions` 를 더한다(`:37`). `current` 는 V1 의 `installation_questions ~reader` 로 열린 질문을 읽는다. 질문 목록을 읽는 길은 그 함수 하나다. 그래서 B 는 V1 뒤에 온다.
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
  - 포인터 종류는 `_ ->` 없이 경우마다 따진다. 뒤에 오는 C4a 가 exact 요청 포인터를 더하면 컴파일러가 이 자리를 보인다. C4a 는 그 종류를 `not_allowed` 로 적는다.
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

사용자가 2026-12-20 에 이 RFC 에 넣기로 정했다. 같은 날 방식을 다시 정했다. 호스트가 walk 의 결과를 읽는다(§6). walk 가 Add-on 에 답을 밀어 넣지 않는다. 심의는 2026-12-31 결정으로 뒤에 더한다(아래 「심의도 채운다」).

운영자가 긋는 배선은 케이블 하나다.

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

# walk 의 끝은 긋지 않아도 된다. 호스트가 walk 영수증을 읽는다.
```

한 요청이 지나는 길.

1. 워커가 요청 `r` 을 목록에 올린다. 그 출력에 `runtime.toml` 표가 없다. 호스트의 `run` 이 `r` 의 울림 번호 `n` 으로 사건 하나를 낸다. 사건은 `out.exact:<출력>` 에서 나간다.
2. 케이블이 그 사건을 walk 의 `in.run` 에 넣는다. Gate·Switch 를 지나도 된다. walk host 가 영수증을 잡고 walk 를 돌린다.
3. walk 가 끝나면 영수증이 정착한다.
4. 호스트가 다음에 `r` 을 돌릴 때 그 영수증을 읽는다. 답이 스키마에 맞으면 결과로 적는다.
5. 답이 없으면 walk 의 끝으로 정한다. 같은 입력으로는 바뀌지 않는 끝이면 결과(`invalid_output`, `input_refused`, `output_limit_reached`)로 적는다. 다시 돌아 지날 수 있는 끝이면 다음 번호로 다시 묻는다. provider 가 밝힌 시각이나 운영자의 바꿈을 기다려야 하면 그때까지 쉰다(C4d).

다섯 층으로 나눈다. C4a 는 잭·포인터·brief, C4b 는 walk 의 새 끝(크기 거절, 밝힌 기다림, 모델의 멈춤, 설정), C4c 는 exact 기록의 새 값, C4d 는 울리고 읽기, C4e 는 카드와 안내서다.

##### 누가 채우나

새 설정 키를 두지 않는다. `runtime.toml` 의 표가 정한다.

- 출력에 `[runtime.addon_exact_lanes.<설치>.<출력>]` 표가 있으면 지금처럼 slot 이 채운다(안내서의 「패키지가 선언하는 exact output」).
- 표가 없으면 lane 은 `Lane_unconfigured` 다(`lib/server/server_lane_addon_exact.ml:280`). 지금 이 요청은 끝나지 않은 시도(`Deferred`)로 남고 기다리기만 한다(`lib/lane_addon/lane_addon_exact.ml:1509~1512`). C4 뒤에는 이때 `out.exact:<출력>` 이 울린다(C4d).
- `Lane_off`, `No_admitted_slots`, 레지스트리를 못 읽음은 울리지 않는다. 운영자가 slot 으로 채우기로 한 출력이다.
- 선언 없이 손으로 붙인 인스턴스는 울리지 않는다. 선언 id 가 없어 Add-on 주소가 없다(`lib/lane_addon/lane_addon_runtime.ml:1612~1614`).
- 표를 나중에 더하면 lane 이 바뀐 것이 호스트 사건이다(`lane_addon_runtime.ml:1963~1977`). 다음 호스트 사이클에 slot 이 채운다. 이미 울린 요청도 같다. runner 는 사이클마다 불린다. walk 가 먼저 채웠으면 그 결과가 남는다. 먼저 적힌 결과가 이긴다.
- 표를 지우면 다음 호스트 사이클에 울린다.

새 키를 두지 않은 까닭: 표가 없는 출력은 지금 채울 길이 없다. 울려도 slot 길에서 빼앗는 것이 없다. 키를 두면 같은 사실(「이 출력은 slot 이 채우지 않는다」)을 두 곳에 적는다.

##### 고리: 새 고리가 생기지 않는다

케이블은 Add-on 에서 walk 로 가는 것 하나다. walk 에서 Add-on 으로 돌아오는 케이블은 없다. 호스트가 영수증을 읽는 일은 케이블이 아니다.

- 턴 없는 고리 법칙: 케이블마다 변 하나다(`lib/patchbay/patchbay_signal.ml:591~598`). 울림 케이블의 변은 `(Add-on, walk)` 다. Gate 를 지나면 `(Add-on, Gate)`, `(Gate, walk)` 다. 돌아오는 변이 없으니 고리가 없다. 법칙을 고치지 않는다.
- Rocq 고리 법칙(`proofs/patchbay_loop/`): 고치지 않는다. OCaml 이 새 잭을 있는 값으로 읽는다.
  - `out.exact:<출력>` 은 `OP_Addon_output` 이다(`lib/patchbay/patchbay_loop.ml:113~143`). 울림은 호스트 사이클에서 나고, 호스트 사이클은 그 Add-on 의 어떤 동작이나 새로 읽기 뒤에도 돈다. 그래서 울림은 그 Add-on 의 일의 끝으로 듣는 것이 맞다. 법칙도 Add-on 의 출력을 그렇게 듣는다(`proofs/patchbay_loop/PatchbayLoopLaws.v:107~116`, `:200~209`).
  - `Exact_request_ref` 걸러내기는 `FL_Addon_output_ref` 다(`patchbay_loop.ml:148~159`). 모델에서 이 값은 「Add-on 이 자기 끝에 싣는 포인터」다(`PatchbayLoopLaws.v:264~277`). 울림의 포인터도 그 Add-on 의 것이다.
  - `FL_Other` 로 읽으면 틀린다. Gate·Switch 를 지나는 길의 걸러내기는 처음 케이블의 주인과 잭으로 읽는다(`patchbay_loop.ml:313~327`). `FL_Other` 는 Add-on 에서 아무것도 듣지 않는다(`PatchbayLoopLaws.v:115`). 그러면 그 길의 고리가 법칙에 보이지 않는다.
- 고리 모델에 새 값을 두지 않는다. 울림만 따로 가르는 값(`OP_Exact_request`, `FL_Exact_request_ref`)을 두어도 듣는 것이 위 값과 같다. 둘을 다르게 들을 받는 잭이 없다.
- 운영자가 walk 의 끝을 그 Add-on 의 `in.act`·`in.refresh` 로 그으면 지금처럼 고리로 거절된다. walk 를 지나는 고리는 턴 없는 고리다(`lib/patchbay_stage/patchbay_first_class.mli:286~293`). 그 배선은 실제로 돌 수 있다. 새로 읽기가 새 요청을 낳고, 그 요청이 다시 울린다.
- 케이블 밖의 길: 호스트가 결과를 적고, 워커가 그 결과를 받고 새 요청을 낼 수 있다. slot 이 채울 때와 같은 길이다. 요청 하나에 결과는 하나다(`lane_addon_exact.ml:1411~1412`, `:1466~1467`). 퀴즈가 다시 묻는 수는 D 가 증명한다(아래 「다시 묻기의 상한」).

##### C4a. 잭, 포인터, brief

새 값.

| 칸 | 값 |
|---|---|
| 잭 | `Out_addon_exact of string`(`out.exact:<출력>`). 출력 잭 `out.<출력>` 과 이름이 다르다. 받는 잭은 없다 |
| 사실 | `Addon_exact_requested { output_id }`. `out_ports_of_fact` 가 `[Out_addon_exact output_id]` 를 준다(`lib/patchbay/patchbay_signal.ml:353` 옆) |
| 포인터 종류 | `Exact_request_ref`. id 는 새 `make_exact_request_ref ~run_id ~installation_id ~request_id` 가 만들고, `revision_digest` 는 exact 기록의 `digest` 다(`lane_addon_exact.ml:507~512`) |
| 사건의 주제(`subject_key`) | 요청 id |
| 사건의 출처(`source`) | `Mod_addon { run_id; installation_id }`. 설치 id 는 선언 id 다(`lane_addon_runtime.ml:832`, `:1013~1014`) |
| 사건 id | `"pb-addon-exact-" ^ digest_of_parts [선언 id; 요청 id; 울림 번호]`. `digest_of_parts` 는 길이를 앞에 붙여 겹치지 않는다(`lib/patchbay_addon/patchbay_addon_chain.ml:240~245`). 울림 번호는 C4d 에 있다 |

- `out.all` 은 울림을 듣지 않는다.
  - 지금 `out_port_matches_fact` 는 `Out_all` 이면 모든 사실에 참이다(`patchbay_signal.ml:370~372`). 새 함수 `heard_on_all : fact -> bool` 을 두고, `Out_all` 은 이 함수가 참인 사실만 듣는다. 함수는 사실을 경우마다 적는다. `Addon_exact_requested _` 만 거짓이다.
  - `produced_ref_kinds` 에서 `Out_all` 을 지금 묶음(`patchbay_first_class.ml:519~529`)에서 떼어, `Exact_request_ref` 를 뺀 목록을 준다. 그래서 `out.all` 에 `exact_request_ref` 걸러내기를 달면 저장이 `Filter_ref_never_produced` 로 거절한다(`patchbay_signal.ml:691~695`).
  - 까닭: 울림은 일의 끝이 아니라 물음이다. 빼지 않으면 지금 저장된 운영자 패치의 `addon:…/operator-quiz.out.all → walk:x.in.run` 이 C4 뒤에 채점 요청 전체(문항, 정답 키, 운영자의 답)를 읽는다. 그 walk 의 답은 그 끝이 그어진 곳(예: Keeper 그룹)으로 간다. 운영자가 고른 적 없는 길이다.
- 고리 법칙의 읽기는 위 「고리」대로다(`patchbay_loop.ml` 의 `read_out_port`, `filter_kind`).
- walk 법칙은 Add-on 에서 오는 케이블을 잭과 상관없이 `From_other` 로 읽는다(`lib/patchbay/patchbay_walks.ml:332~335`). 고칠 것이 없다.

`Exact_request_ref` 를 읽는 쪽.

- `Patchbay_fusion_brief` 가 이 포인터를 글로 읽는다. walk 는 이 함수로 사건을 읽는다(`lib/patchbay_walk_host.ml:397~398`).
- 글은 요청의 `system`, 역할을 붙인 `messages`, 스키마다(`lib/lane_addon/lane_addon_exact.mli:29~41`). 스키마는 `schema_for_request` 가 고른다(`lane_addon_exact.ml:147~151`).
- 기록은 사건의 출처와 주제로 찾는다. 포인터 id 는 풀지 않는다. 같은 셋으로 `make_exact_request_ref` 를 다시 불러 같은지 본다. 기록의 `digest` 가 `revision_digest` 와 다르면 `Record_unreadable` 이다.
- `all_payload_ref_kinds` 에 들어간다. 그래서 `in.run` 과 `in.deliberate` 가 받는다(`patchbay_first_class.ml:646~649`).
- 이것은 새 읽기다. walk 와 Fusion 이 exact 요청 글을 읽는다. 두 모듈은 운영자 권한 패치에만 둔다(`patchbay_first_class.ml:631~636`). §0 에 적는다.
- Keeper 에게 가는 행은 포인터만 싣는다. 포인터를 글로 읽는 곳은 walk 와 Fusion 이다(`rg "Patchbay_fusion_brief\." lib`).
- C3a 의 `read_ref` 도 brief 를 부른다. 이 층은 `read_ref` 의 종류 `match` 에 `Exact_request_ref` → `not_allowed` 를 적는다. 받아 주면 운영자 권한 동작을 받은 `Operator_only` 설치는 어느 것이든 다른 설치의 채점 요청 글(정답, 운영자의 답)을 자기 행에 넣는다.

대시보드 `dashboard/src/workspaces/lanes/patchbay-model.ts`.

- 지금 Add-on 의 나가는 잭 이름은 `all`, `action_completed:<id>` 가 아니면 모두 출력 이름으로 읽힌다(`:617~623`). `exact:grade` 가 `{ kind: 'addon_output', outputId: 'exact:grade' }` 가 된다. 그 앞에 `exact:<출력>` → `{ kind: 'addon_exact', outputId }` 를 둔다. 잭 문법을 읽는 것이고, 지금 `action_completed:` 와 같은 자리다.
- 잭 종류(`:478` 옆)와 이름 쓰기(`:833` 옆)에 `addon_exact` 를 더한다.
- 걸러내기 종류(`:2324`, `:2351`, `:2378` 옆)와 이름(`:1664` 옆)에 `has_ref:exact_request` 를 더한다.
- `steer` 는 지금처럼 Add-on 출력 → Keeper inbox 에만 뜬다(`:1243~1245`). 서버 규칙과 같다(`lib/patchbay/patchbay_signal.ml:750~753`).

고칠 파일이 많다. 경우마다 따지는 `match` 에 갈래가 하나씩 는다. `rg -l -w "Out_addon_output|Addon_output_ref|Addon_output_committed" lib test` 가 37 파일을 보인다(`399cad3b8f4`). `_ ->` 를 더하지 않는다. 이 층은 아직 울리지 않는다.

##### C4b. walk 의 새 끝: 크기, 밝힌 기다림, 모델의 멈춤, 설정

지금 walk 가 쓸 답 없이 끝나면 끝은 둘 가운데 하나다. 거절이면 `Walk_refused`, 그 밖은 `Walk_crashed` 다(`lib/keeper/keeper_patch_walk_ending.ml:108~122`, `lib/keeper/keeper_patch_walk_run.ml:154~161`). 호스트가 이 둘만 보면 네 가지를 놓친다.

- 크기. 런타임이 요청이 너무 크다고 거절해도 `Walk_crashed` 다(`lib/keeper/keeper_patch_walk_ending.mli:42~45`, `lib/keeper/keeper_patch_walk_ending.ml:82~84`). 리뷰 단계의 크기 거절도 `Review_crashed` 다(`:124~128`).
  - 호스트가 이것을 다시 울리면 너무 큰 `author` 요청이 끝없이 돈다. 퀴즈가 재료를 줄이는 길은 `input_refused` 하나다(`lib/operator_quiz/operator_quiz_flow.ml:229~234`).
- 밝힌 기다림. lane 은 provider 가 밝힌 시각까지 부르지 않은 후보(`held`)를 알린다. 그 시각은 typed 값이다(`lib/keeper_runtime/keeper_runtime_walk_evidence.mli:18~23`).
  - 그래도 끝은 `Walk_crashed` 이고 시각은 버려진다(`keeper_patch_walk_ending.ml:112~114`).
  - 호스트가 이것을 모르면 그 시각까지 박자마다 다시 울린다. 울릴 때마다 채점 글을 실은 영수증이 하나 남는다.
- 모델의 멈춤. lane 이 성공해도 답이 없을 수 있다. 모델이 출력 한도(`MaxTokens`), 문맥 창(`ContextWindowExceeded`), 거절(`Refusal`), 걸러냄(`ContentFilter`), 되풀이 자름(`RepetitionTruncation`)으로 멈춘 경우다.
  - 지금은 모두 `Walk_crashed` 다. 답이 없는 실행은 `Ok None` 이다(`keeper_patch_walk_ending.ml:7~19`, `keeper_patch_walk_run.ml:156~158`).
  - agent_core 는 `MaxTokens`·`Refusal`·`ContentFilter`·`RepetitionTruncation` 을 빈 응답이어도 오류로 바꾸지 않는다. provider 가 밝힌 마지막 멈춤이라서다(`packages/agent_core/lib/llm_provider/complete_common.ml:199~215`, `packages/agent_core/lib/llm_provider/backend_openai_parse.ml:793`).
  - 같은 입력이면 같은 멈춤이다. 호스트가 이것을 다시 울리면 울릴 때마다 출력 한도만큼 모델을 부르고 끝없이 돈다.
  - slot 길은 이 멈춤을 다시 묻지 않는다. 출력 한도는 `Output_limit` 이다. 글 없이 문맥 창에 닿으면 `Input_refused Context_overflow` 다. 거절과 걸러냄은 쓸 수 없는 출력이다(`lib/server/exact_lane_failure.ml:83`, `:86~89`, `lib/server/server_lane_addon_exact.ml:17~19`).
  - 리뷰어의 멈춤은 지금처럼 `Review_crashed` 다(`keeper_patch_walk_run.ml:177~179`). 리뷰어의 입력에는 울릴 때마다 새 초안이 실린다. 같은 입력이 아니다. 헌법은 판정 없이 답한 리뷰어도 다음 시도의 근거로 본다(`docs/constitution.xml:92~94`).
- 설정. 운영자가 고치기 전까지 같은 끝이 나는 자리도 `Walk_crashed`·`Review_crashed` 다.
  - walk: 주인 Keeper 에 지금 모양의 메타가 없음, 주인의 프로필 설정이 틀림(`keeper_patch_walk_run.ml:45~54`, `:99`), walk 도구를 못 만듦(`:233~236`).
  - 리뷰: 판정 도구를 못 만듦(`:283~284`), 리뷰 글을 못 그림(`:285`), 리뷰 도구를 못 만듦(`:296`), 리뷰어가 없음(`:311~313`), walk 가 그 리뷰어를 이름하지 않음(`:328~330`), 리뷰어 호스트의 메타나 프로필이 위와 같음(`:104`).
  - 시간이 지나면 풀린다는 근거가 코드에 없다. 페르소나는 Keeper 메타와 프로필에서 읽고(`keeper_patch_walk_run.ml:45~54`), 리뷰 글은 프롬프트 파일에서 그린다(`:245~254`). 둘 다 운영자가 고친다.
  - 메타가 없거나 이 바이너리가 풀지 못하는 것은 타입으로 안다(`lib/keeper/keeper_meta_store.mli:34~42`). 프로필도 파일을 못 읽은 것(`Read_error`)과 틀린 설정을 타입으로 안다(`lib/keeper/keeper_types_profile.mli:59~68`).
  - 「다시」로 두면 리뷰 설정이 깨진 동안 울릴 때마다 walk 단계의 모델 호출 값을 낸다.
  - 주인 권한을 정하지 못함(`Authorization_undecided`)과 실행 폴더를 못 만듦(`keeper_patch_walk_run.ml:195~213`)은 그대로 crashed 다. 권한 판정과 파일 시스템은 다시 하면 지날 수 있다.
  - 메타 파일을 읽다 난 오류도 그대로 crashed 다. 그 오류는 I/O 오류와 JSON 이 아닌 파일을 같은 글로 준다(`lib/keeper/keeper_meta_store.ml:266~268`, `:285~287`). 글을 읽어 가르지 않는다.

walk 법칙 모델(`proofs/patch_walk/PatchWalkLaws.v`).

- 새 종류 둘. `size_refusal := Size_context_overflow | Size_body_refused`, `model_stop := Stop_output_limit | Stop_withheld | Stop_repeating`.
  - `Stop_withheld` 는 provider 가 답을 거절하거나 걸러 낸 멈춤이다. `Stop_repeating` 은 provider 가 되풀이하는 출력을 자른 멈춤이다. 거절이 아니므로 둘을 나눈다. 영수증을 읽는 운영자가 까닭을 가를 수 있다.
  - `model_stop` 을 나누는 증명은 없다. `Walk_stopped m` 은 `m` 을 나르기만 한다. 생성자 수는 아래 `destruct` 의 갈래 수를 바꾸지 않는다.
- 끝 타입에 기다림 자리 `T` 를 더한다. `failure T`, `walk_end D T`, `review_end T`, `outcome D T`, `walk_step D T` 다. 법칙은 `T` 를 비교하지 않고 나르기만 한다.
  - `W` 라고 부르지 않는다. `W` 는 이미 `walk_decl W` 의 자리다(`PatchWalkLaws.v:1238`, `:1269`, `:1276`, `:1304`). 같은 이름이면 선언의 타입과 기다림의 타입이 하나가 된다. 뽑은 OCaml 에서 `law_walk` 선언과 `float` 기다림을 같이 쓸 수 없다.
- `walk_end` 에 `Walk_too_large s`, `Walk_held t`, `Walk_stopped m` 을 더한다. `review_end` 에 `Review_too_large s`, `Review_held t` 를, `failure` 에 `Input_too_large s`, `Provider_held t`, `Model_stopped m` 을 더한다(`lib/patch_walk_laws/patch_walk_laws.mli:215~231`).
- `after_walk` 는 `Walk_too_large s` 를 `Failed (Input_too_large s)` 로, `Walk_held t` 를 `Failed (Provider_held t)` 로, `Walk_stopped m` 을 `Failed (Model_stopped m)` 으로 정한다. `after_review` 는 `Review_too_large s` 와 `Review_held t` 를 같은 실패로 정한다. 다른 실패처럼 `out.failed` 로 나간다.
- 리뷰어의 멈춤은 `Review_crashed` 로 온다(아래 OCaml 의 `review_end_of_result`). `Model_stopped` 는 walk 단계에서만 나온다.
- 크기와 기다림은 단계를 나누지 않는다. walk 의 끝이든 리뷰의 끝이든 호스트가 하는 일이 같다.
- `Walk_refused`·`Review_refused` 의 뜻을 「설정대로는 돌 수 없다」로 넓힌다. 모든 후보의 거절에 위 설정 끝을 더한다.
  - 지금도 운영 Keeper 가 아니거나 런타임이 없는 호스트가 여기에 든다(`keeper_patch_walk_run.ml:97~99`, `lib/keeper/keeper_patch_walk_run.mli:71~74`). 후보의 거절만이 아니다.
  - 법칙의 갈래는 그대로다. 주석만 고친다(`PatchWalkLaws.v:1202~1203`).

정리의 문장이 바뀐다. 증명만 고치는 것이 아니다.

- 끝 타입과 `outcome` 을 받는 정의가 모두 `T` 를 받는다. `after_walk`, `verdict_outcome`, `after_review`, `decide_with`, `decide_outcome`, `outcome_port`, `outcome_draft`, `reply_accepts` 다(`:1238~1302`).
- `decide_outcome_cases`(`:1304~1309`)는 지금 문장 그대로면 거짓이다. 새 끝을 덮는 갈래가 없다. 갈래 셋을 더한다.
  - `(exists s, e = Walk_too_large s /\ o = Failed (Input_too_large s))`
  - `(exists t, e = Walk_held t /\ o = Failed (Provider_held t))`
  - `(exists m, e = Walk_stopped m /\ o = Failed (Model_stopped m))`
  - `Walk_answer` 의 갈래(`:1306~1307`)처럼 `exists` 로 값을 묶는다. 묶지 않으면 `s`·`t`·`m` 은 문장에서 정해지지 않은 이름이다.
  - 이 정리의 증명에서 `destruct e as [d | |]`(`:1312`)는 여섯 갈래가 된다.
  - 이 경우 나눔을 푸는 정리 셋의 `destruct` 모양이 넷에서 일곱 갈래로 는다(`:1355`, `:1371`, `:1385`).
- `review_end` 를 나누는 `destruct r as [vs | |]` 는 다섯 갈래가 된다(`:1324`, `:1335`, `:1344`).
- `a_second_verdict_fails_the_review`(`:1394~1396`)는 묶음에 `T` 를 적는다. 문장에서 추론되지 않는다. `outcome D` 를 묶는 `only_answers_carry_drafts`(`:1398`), `:1405`, `:2428` 도 `T` 를 적는다. 버그 정의 `reply_accepts_any_answer {D}`(`:2419`)는 `{D T}` 를 받는다.
- 파일에 `Set Implicit Arguments` 가 없다. 그래서 `Arguments` 줄을 모두 고친다.
  - `walk_end`(`:1208~1210`), `outcome`(`:1225~1228`), `walk_step`(`:1235~1236`)의 줄은 `{D T}` 가 된다. `walk_end` 의 새 생성자 셋도 같은 줄을 받는다.
  - `failure T` 와 `review_end T` 는 지금 `Arguments` 줄이 없다. 생성자마다 `Arguments … {T}` 줄을 새로 둔다. 없으면 `Failed Runtime_refused` 에서 `Runtime_refused` 가 `T` 를 받지 못해 타입이 맞지 않는다.
- 버그 정의 `after_review_no_verdict_passes`(`:2380~2386`)와 `after_review_block_sends_draft`(`:2398~2406`)는 새 `review_end` 갈래 둘을 `after_review d r` 로 받는다. 버그 정리(`:2389`, `:2409`)는 `walk_end nat unit` 처럼 `T` 를 정한다.
- 새 정리 둘. 타입은 시각을 지어내지 못하게만 막는다. 받은 시각을 그대로 나르는 것은 이 둘이 말한다.
  - `walk_held_time_is_carried`: `decide_outcome decl (Walk_held t) review = Failed (Provider_held t)`.
  - `review_held_time_is_carried`: `after_review d (Review_held t) = Failed (Provider_held t)`.
- 두 정리를 `proofs/patch_walk/Assumptions.v` 에 `Print Assumptions` 줄로 더한다. `proofs/suites.tsv` 의 그 줄 마지막 칸은 그 묶음이 나열한 정리 수다(`proofs/verify.sh:164~165`, `:198`). 둘을 더한다. 같은 줄이 `lib/patch_walk_laws/patch_walk_laws.ml(i)` 를 다시 뽑는다.

시각을 법칙 밖에 따로 나르지 않는 까닭: `Failed Provider_held` 와 시각을 따로 나르면 짝이 어긋날 수 있다. 시각 없는 `Provider_held` 나 시각이 붙은 다른 끝을 타입이 막지 못한다. 자리 `T` 하나면 그런 짝이 생기지 않는다.

- 법칙은 어느 시각인지 말하지 않는다. 가장 이른 시각은 `lane_end` 가 고르고 시험 (3) 이 본다.
- 유한하지 않은 시각은 들어오는 곳에서 거른다. `lane_end` 는 유한한 시각에서만 `Lane_held` 를 만든다(아래 OCaml 의 `lane_end` 1). 유한한 시각이 없는 기다림은 그 후보가 죽은 것으로 친다. 그 walk 는 「다시」로 끝난다.
  - `Provider_held` 는 `Lane_held` 에서만 나온다. 그래서 영수증 저장소에 유한하지 않은 시각이 닿지 않는다.
  - 저장소는 자기 막으로 `check_time`(`lib/patch_walk_store/patch_walk_receipt_io.ml:16~19`)을 둔다. 지금은 잡기·정착·내보내기·지우기의 시각만 본다(`lib/patch_walk_store/patch_walk_receipt.ml:34`, `:77`, `:197`, `lib/patch_walk_store/patch_walk_answer_prune.ml:46`). C4b 는 `settle` 이 `Failed (Provider_held until)` 의 `until` 도 보게 한다. 유한하지 않으면 `Bad_input` 이다.

OCaml.

- 모델의 멈춤을 가른다. `Keeper_patch_walk_ending` 에 `turn_stop = Window_full | Model_stop of Patch_walk_laws.model_stop | Unfinished` 를 둔다. `ended_text` 가 `None` 을 주던 자리(`keeper_patch_walk_ending.ml:7~19`)를 이렇게 나눈다.
  - 요청을 마친 실행(`Completed _`)에서 provider 의 멈춤이 `ContextWindowExceeded` 면 `Window_full` 이다. `MaxTokens` 면 `Model_stop Stop_output_limit`, `Refusal`·`ContentFilter` 면 `Model_stop Stop_withheld`, `RepetitionTruncation` 이면 `Model_stop Stop_repeating` 이다.
  - 그 밖은 `Unfinished` 다. 빈 답, 읽지 못한 도구 사용, `StopToolUse`·`PauseTurn` 같은 멈춤, 요청을 마치지 못한 실행이다. provider 가 밝힌 마지막 멈춤이 아니다. agent_core 도 빈 응답을 재시도 분류기에 넘긴다(`complete_common.ml:199~201`, `:211~213`). 같은 입력에 같은 끝이 난다는 근거가 없다.
  - slot 길은 이것들도 쓸 수 없는 출력으로 끝낸다(`exact_lane_failure.ml:87~89`). walk 는 「다시」로 둔다. 도구 없는 walk 에서도 그렇다. 채점 walk 는 `tools = []` 다. 이 끝이 되풀이되면 박자마다 모델 호출 하나다(「한 요청이 끝나지 않는 경우」).
  - `answer` 는 `walk_turn = Walk_text of string | Walk_cut of turn_stop` 을, `review_turn` 은 `Turn_ended | Turn_cut of turn_stop` 을 준다(`keeper_patch_walk_ending.mli:5~19`).
  - `walk_end_of_result`(`keeper_patch_walk_run.ml:154~161`)는 `Window_full` 을 `Walk_too_large Size_context_overflow` 로, `Model_stop m` 을 `Walk_stopped m` 으로, `Unfinished` 를 `Walk_crashed` 로 옮긴다.
  - `review_end_of_result`(`:175~191`)는 `Window_full` 만 `Review_too_large Size_context_overflow` 로 옮긴다. `Model_stop _` 과 `Unfinished` 는 지금처럼 `Review_crashed` 다. 판정을 적고 빈 글로 턴을 끝낸 리뷰는 `Turn_ended` 라 판정대로다(`keeper_patch_walk_ending.ml:33~37`).
- 설정 끝을 거절로 옮긴다.
  - 호스트를 못 세우는 까닭 `host_refusal`(`keeper_patch_walk_run.ml:27~31`)에 `Persona_unset of string` 을 더한다.
  - `resolve_host` 는 메타를 `read_meta_presence`(`lib/keeper/keeper_meta_store.mli:203`)로 읽는다. `Meta_absent`, `Meta_not_current _`, 틀린 프로필은 `Persona_unset` 이다. `read_meta_presence` 의 `Error` 와 프로필 파일을 못 읽은 `Read_error` 는 `Persona_unreadable` 이다. 프로필의 까닭은 `Keeper_unified_turn_pre_dispatch.profile_and_meta` 가 타입째 준다.
  - `walk_end_of_host_refusal`·`review_end_of_host_refusal`(`keeper_patch_walk_run.ml:97~105`)에서 `Persona_unset _` 은 `Walk_refused`·`Review_refused` 다. `Persona_unreadable _` 은 지금처럼 `Walk_crashed`·`Review_crashed` 다. `admitted_as_operator`(`:109~111`)와 `host_refusal_to_string`(`:114~118`)도 갈래를 받는다.
  - 위 「설정」의 나머지 자리도 `Walk_refused`·`Review_refused` 를 준다. 로그는 지금처럼 자리마다의 까닭을 적는다.
  - 인터페이스의 끝 목록(`keeper_patch_walk_run.mli:68~75`, `:107~113`)을 같이 고친다.
- `Keeper_patch_walk_ending.lane_end` 를 넷으로 나눈다(`keeper_patch_walk_ending.ml:108~116`). 후보를 부른 순서대로 `attempt_errors @ [error]` 를 본다. 이 목록을 「오류 목록」이라 부른다.
  - 기다리는 후보가 없으면 patch walk 의 lane 은 한 후보의 오류로 끝난다. 마지막 후보는 다음으로 넘기지 않고(`lib/keeper/keeper_turn_driver.ml:1030`, `:1723~1727`) 그 후보의 오류를 돌려준다(`:1979~1980`, `:1916~1922`). `run_patch_walk` 이 부르는 `run_named` 은 후보를 늘 하나 이상 넘긴다(`:3016~3028`).
  - 남은 후보가 모두 밝힌 시각을 기다려 멈췄으면 `error` 는 lane 의 기다림 오류(`Provider_paths_waiting`)다(`keeper_turn_driver.ml:2029~2031`, `:2114~2122`). 거절이 아니다. 그래서 1 은 `error` 를 보지 않는다.
  - 위에서부터 처음 맞는 것이다.
  1. `Lane_held { until }`: 기다리는 후보가 있고(`held ≠ []`), 그 시각이 모두 유한하며(`Float.is_finite`), 부른 후보의 오류(`attempt_errors`)가 모두 거절이나 크기 거절이다. 오류는 비어도 된다. 들어갈 때 모든 후보가 기다리면 아무도 부르지 않는다(`keeper_turn_driver.ml:2124~2130`). `until` 은 가장 이른 시각이다. 그 시각이 지나야 남은 후보가 그 입력을 받을 수 있다.
     - 시각이 유한하지 않은 기다림이 하나라도 있으면 그 후보가 죽은 것으로 친다. 다시 부르면 지날 수 있는 오류와 같아서 4 다.
  2. `Lane_too_large s`: 기다리는 후보가 없고, 오류 목록이 모두 거절이나 크기 거절이며, 크기 거절이 하나 이상이다. 거절한 후보는 다시 불러도 거절한다. 남은 후보는 입력이 줄어야 받는다.
     - 크기 거절은 `Keeper_context_overflow.is_size_refusal` 이 정한다(`lib/keeper/keeper_context_overflow.ml:7~10`).
     - `s` 는 처음 크기 거절의 종류다. `ContextOverflow` 는 `Size_context_overflow`, `Request_body_refused_by_provider` 는 `Size_body_refused` 다.
  3. `Lane_refused`: 기다리는 후보가 없고, 오류 목록이 모두 거절이다. 지금과 같다. 모든 후보가 거절한 lane 이 여기에 든다(`test/test_keeper_patch_walk_lane.ml:312~316`).
  4. `Lane_crashed`: 그 밖이다. 바쁨, rate limit, 네트워크처럼 다시 부르면 지날 수 있는 오류가 하나라도 있다. lane 앞에서 끝난 실행도 여기다(아래 「한 요청이 끝나지 않는 경우」). 지금과 같다.
- `of_failure` 와 `review_of_failure` 는 넷을 `walk_end`·`review_end` 의 새 값으로 옮긴다(`keeper_patch_walk_ending.ml:118~128`).
- 영수증 결과는 `Failed of float Patch_walk_laws.failure` 다(`lib/patch_walk_store/patch_walk_receipt_record.mli:32~36`). 시각은 Unix 초다.
  - 실패의 이름은 꼬리표다. `failure_name : _ failure -> string` 은 `"input_too_large"`, `"provider_held"`, `"model_stopped"` 처럼 생성자만 적는다(`lib/patch_walk_store/patch_walk_names.ml:40~55`).
  - 값은 칸을 따로 둔다. `Input_too_large` 는 `"size"`, `Provider_held` 는 `"until"`, `Model_stopped` 는 `"stop"` 이다. 읽는 쪽은 꼬리표를 닫힌 `match` 로 나누고, 꼬리표마다 그 칸 하나만 받는다(`lib/patch_walk_store/patch_walk_receipt_record.ml:105~109`, `:186~190`). 글에서 숫자를 뽑아 읽지 않는다.
  - `"stop"` 칸은 `model_stop` 의 이름이다. `"output_limit"`, `"withheld"`, `"repeating"` 셋을 이름 코덱(`lib/patch_walk_store/patch_walk_names.ml`)이 닫힌 `match` 로 오간다.
  - 새 값이라 옛 파일을 읽는 길은 필요 없다.
- Patchbay 사건은 시각을 싣지 않는다. `Walk_failed` 는 `unit Patch_walk_laws.failure` 를 싣는다(`lib/patchbay/patchbay_signal.mli:77`, `lib/patchbay/patchbay_signal.ml:92`, `:366`). 영수증에서 사건을 만드는 곳이 시각을 지운다(`lib/patchbay/patchbay_producer.ml:417`).
  - 사건 JSON 은 꼬리표와 `size`·`stop` 칸을 싣는다(`lib/patchbay/patchbay_json.ml:268`, `:444`).
  - 사건 이름은 꼬리표만 쓴다. `walk_ending_to_string`(`patchbay_signal.ml:94~97`, 이름 `:186`)은 바뀌지 않는다.
- 끝 타입을 적은 곳이 자리 하나를 더 받는다. `lib/keeper/keeper_patch_walk_run.mli:13`, `lib/keeper/keeper_patch_walk_run.ml:10`, `:97`, `:102`, `lib/patchbay_walk_host.ml:319`, `:479` 다.
- 끝을 경우마다 따지는 곳이 갈래를 받는다. 이름 코덱, `test/test_keeper_patch_walk_run.ml:55~69`, `test/test_keeper_patch_walk_lane.ml:77~87`, `test/walk_store_codec_cases.ml:23~31` 이다. 이름으로 오가던 왕복(`walk_store_codec_cases.ml:30~31`, `:65`)은 꼬리표와 칸을 같이 오가게 바꾼다.
- drive 를 흉내 내는 시험이 새 답 모양을 준다.
  - `test/test_keeper_patch_walk_run.ml` 의 `:79`, `:494`, `:531`, `:639`, `:693` 같은 줄이다.
  - `test/test_patchbay_walk_host.ml:119~120`, `:134` 와 `test/slack_guest_patch_walk_cases.ml:75`, `:86` 이다.
  - drive 의 타입은 `keeper_patch_walk_run.mli:134`, `:140` 이다.
- 손님 walk 와 다른 walk 도 같은 값을 받는다. 그 끝은 지금처럼 `out.failed` 로 나간다. 설정 끝의 실패 이름은 `walk_error`·`review_error` 에서 `runtime_refused`·`review_runtime_refused` 로 바뀐다.
- 지금 시험에서 뒤집히는 줄.
  - `test/test_keeper_patch_walk_run.ml:447~450` 은 기다리는 후보가 있는 lane 을 `crashed` 로 본다. 기다림의 갈래가 된다.
  - `:686`, `:691` 은 리뷰어가 없거나 walk 가 이름하지 않은 리뷰어를 `failed review_error` 로 본다. `failed review_runtime_refused` 가 된다.
  - `test/test_keeper_patch_walk_lane.ml:333` 의 `failed walk_error` 는 `failed provider_held` 가 된다.
- `out.failed` 의 실패 이름이 모든 walk 에서 바뀐다. `changelog.d/` 에 조각 하나를 둔다.

##### C4c. exact 기록의 새 값

기록 타입(`lib/lane_addon/lane_addon_exact.ml(i)`).

- `type patch_walk_ref = { patch_id : string; walk_id : string }`.
  - 이 모듈에서 「walk」는 이미 slot 을 차례로 도는 일을 가리킨다(`Keeper_exact_walk_receipt`, `lib/keeper/keeper_exact_walk_receipt.mli:1~3`). 그래서 새 이름에는 `patch_walk` 를 붙인다.
- `recorded_attempt`(`lane_addon_exact.ml:451~459`)에 `Filled of { patch_walks : patch_walk_ref list; final : call_final }` 를 더한다. walk 의 끝이 결과를 정했다.
- `not_final`(`lane_addon_exact.mli:172~176`)에 `Patch_walk_unanswered of { patch_walks : patch_walk_ref list }` 를 더한다. 울림 하나를 받은 walk 가 모두 끝났고 쓸 답이 없다. 그 가운데 다시 돌아 지날 수 있는 끝이 있다(C4d 판정의 4번).
- 울림 번호는 적지 않는다. 1 더하기 그 앞의 `Patch_walk_unanswered` 수다. 기록에서 계산되는 값을 다시 적지 않는다.
- 끝난 모양의 자세한 까닭(막힘의 종류, 실패의 종류)은 다시 적지 않는다. `patch_walks` 와 울림 번호가 가리키는 walk 영수증이 적는다.

누가 답했는지는 타입으로 적는다.

- 지금 `Answered { output; slot : string; usage }` 다(`lane_addon_exact.mli:81~82`). `slot` 을 `answered_by : answered_by` 로 바꾼다. `type answered_by = Slot of string | Patch_walk of patch_walk_ref`.
- JSON 은 `"slot": "<slot id>"` 나 `"patch_walk": { "patch_id", "walk_id" }` 둘 중 하나만 싣는다. 둘 다 있거나 둘 다 없으면 읽지 않는다.
- 까닭: `slot = "walk:<id>"` 로 적으면 Candle 이 그 글을 slot 으로 읽는다. 실행 기록의 slot 칸에 적고(`lib/server/server_candle_appraiser.ml:171~178`), 실행 목록은 그것을 `Slot` 으로 보인다(`lib/lane_registry/standalone_lane_projection.ml:410~414`).
- 읽는 곳.
  - `lane_addon_exact.ml` 의 코덱과 검사: `lane_addon_exact.ml:259`, `:291`, `:321~323`, `:336~338`, `:370~372`, `:1459~1461`.
  - 테마 워커 `lib/theme_studio_worker/theme_request.ml` 의 `answered`. 모르는 칸을 거절하므로 `"slot"` 이나 `"patch_walk"` 하나를 받게 한다.
  - Candle 서버는 워커가 돌려준 결과를 다시 읽는다(`lib/server/server_candle_appraiser.ml:42~56`, `:169~179`). Candle 의 판정 기록은 slot id 를 요구한다(`lib/candle/candle_appraisal.ml:6`, `:76~82`). `Patch_walk _` 답은 판정으로 쓰지 않는다. 답을 읽지 못한 때와 같은 `candle_appraisal_rejected` 로 거절한다(`server_candle_appraiser.ml:174`). walk 가 Candle 을 채우려면 그 기록부터 바꿔야 한다. 이 RFC 는 그 일을 하지 않는다.
  - 퀴즈는 `slot` 을 읽지 않는다(`lib/operator_quiz/operator_quiz_results.ml:27~45`). trpg-table 은 모르는 칸을 건너뛴다(`lib/trpg_table/trpg_answer.ml` 의 `when_answered`).
- 만드는 곳. slot 길의 끝이 `Answered` 를 만든다(`lib/server/server_lane_addon_exact.ml:264~268`). 거기서 `answered_by = Slot <slot id>` 가 된다.
- 시험에서 `Answered` 를 만들거나 푸는 줄도 고친다. `test/test_lane_addon_exact_runner.ml:135`, `:1283`, `test/test_lane_addon_host_cycle.ml:20`, `:88`, `:932` 다.

`validate_record`(`lane_addon_exact.ml:581~611`)의 새 법칙.

- `Filled` 는 `Completed_call` 처럼 결과를 정한 시도다. 기록의 `final` 은 `Call_final f` 이고 `Filled` 의 `final` 과 같다.
- `Filled` 가 `Answered` 면 `patch_walks = [w]` 이고 `answered_by = Patch_walk w` 다. 그 밖의 `Answered` 는 `answered_by = Slot _` 다.
- `Filled.patch_walks` 와 `Patch_walk_unanswered.patch_walks` 는 비지 않는다.

시도를 경우마다 따지는 `match` 는 13 곳이다. 모두 `Filled` 갈래를 받는다.

- 코덱 둘: `recorded_attempt_to_json`(`:461~471`), `recorded_attempt_of_json`(`:473~503`).
- `validate_record` 안 다섯: `:585~589`, `:590~598`, `:599~602`, `:605~608`, `:616~624`.
- `proof_matches_attempt`(`:872~889`). `Filled` 자리를 가리키는 증명은 `Error` 다. walk 의 결과에는 실행 증명이 없다. JSON 이 달라 거절되기를 기대하지 않고 갈래로 적는다.
- `latest_attempt_ordinal`(`:1039~1043`), `:1168~1170`, `:1316~1325`, `:1330~1333`, `run` 의 복구(`:1413~1428`).
- `not_final` 을 따지는 곳: 코덱(`not_final_reason`, `not_final_to_json`, `not_final_of_json`), `outcome_of_json`, `exact_retry_at`(`lib/lane_addon/lane_addon_instance.ml`).

이 층은 아직 울리지 않는다. 새 값을 쓰는 곳은 C4d 다.

##### C4d. 울리고 읽는다

###### Lane 과 Patchbay 사이

Lane runtime 은 Patchbay 를 모른다. Patchbay 가 함수 둘(`ring`, `read`)을 꽂는다. 새 자리는 `Lane_addon_exact_rings.install_port` 다. 지금 관찰자 둘을 꽂는 자리(`Patchbay_runtime.install`) 옆에서 부른다. 두 함수는 `lib/patchbay_exact_ring.ml(i)` 에 있다. 꽂힌 것이 없으면 지금처럼 `Deferred (Lane_unavailable Lane_unconfigured)` 다.

`ring : asked -> on_done:(ring_result -> unit) -> (unit, unheard) result`.

- 바로 돌아온다. 길은 서버의 fiber 에서 돈다. 관찰자도 「빨리 돌아와야 한다」는 약속을 진다(`lib/lane_addon/lane_addon_runtime.mli:800~804`, `:809~812`). 그래서 길이 호스트 사이클의 exact 자리(`max_exact_in_flight`, `lane_addon_runtime.ml:1868`)를 잡지 않는다.
- fiber 를 띄우는 자리는 walk host 와 같다(`Eio_context.root_post`). 부른 쪽의 fiber 값을 물려받지 않는다.
  - 서버 switch 가 없거나 끝나는 중이면 `Error No_server_fiber` 다. 서버가 멈추는 중이면 `Error Server_stopping` 이다.
  - 관찰자가 쓰는 `fork_for_addon` 은 쓰지 않는다. 그 함수는 취소와 자리 없음을 삼키고 아무것도 돌려주지 않는다. `ring` 은 띄웠는지를 돌려준다. 그래서 칸이 `Sent` 에 머물지 않는다.
- fiber 는 패치를 한 번 읽는다(`read_patches`, `patchbay_runtime.ml:1439~1465`).
  - 못 읽은 패치(`unread`)가 있으면 `Unheard Patches_unread` 다. routing pass 도 이때 아무것도 보내지 않는다(`:1595~1596`). 못 읽은 패치에 듣는 케이블이 있을 수 있다. 그래서 「듣는 walk 없음」으로 정하지 않는다.
  - 읽은 패치 그대로 routing pass 하나를 돌린다(`via:Every_cable_of`). 서버가 멈추는 중이면 `Unheard Server_stopping` 이다. 오류 글을 다시 읽어 까닭을 가르지 않는다.
  - 듣는 walk 가 없어도 사건은 보낸다. 같은 출력을 듣는 Keeper·심의·Add-on 은 다른 사건처럼 듣는다.
- pass 의 결과는 효과와 그 결과의 짝 목록이다(`patchbay_runtime.ml:1516~1525`). 효과가 `Trigger_patch_walk { patch_id; walk; … }` 이고 결과가 `Delivery_delivered` 나 `Delivery_already_held` 인 것을 모은다(`lib/patchbay/patchbay_engine.mli:231~242`, `patchbay_runtime.ml:797~801`). 두 케이블이 같은 walk 에 닿으면 효과가 둘이다. (패치 id, walk id) 로 하나로 친다.
- 모은 walk 가 있으면 `Reached` 를 `on_done` 에 준다. 적어도 하나라는 것을 타입이 말한다. Gate 나 Switch 를 지나 닿은 walk 도 같은 사건으로 잡혔다. 그래서 `Reached` 에 든다.
- 모은 walk 가 없으면 같은 패치에서 `out.exact:<출력>` 에서 walk 까지 가는 길을 찾는다. `Patchbay_loop.walks_asked` 가 Gate·Switch 를 지나 따라간다. 늘 닫힌 Gate(`gate_never_opens`)는 길이 아니다.
  - 길이 없으면 `No_walk_listens` 다. 심의·Keeper·Add-on 만 듣는 출력도 여기에 든다. 라디오 대본 RFC 3층부터는 심의만 듣는 출력도 길이다.
  - 길이 있으면 `Unheard No_walk_took` 이다. Gate 가 지금 닫혔거나 walk host 가 받지 않았다. Gate 는 Goal 단계, 그룹의 쉬는 멤버, 승인으로 열린다. 패치 저장 없이도 열린다.
  - 케이블의 걸러내기가 그 사건에 맞지 않아도 여기에 든다. `walks_asked` 는 걸러내기를 따지지 않는다.
- fiber 는 pass 의 예외를 잡아 `Unheard Pass_raised` 를 준다. 취소는 그대로 올린다.
  - `root_post` 로 보낸 일은 새는 예외를 버린다(`lib/eio_context/eio_context.mli`). 그러면 결과가 오지 않으니 fiber 가 잡아 결과로 바꾼다.
- 울림은 거절을 지켜 다시 보내는 출처가 아니다. 같은 번호를 다시 보내는 것은 둘뿐이다. `Unheard` 뒤, 그리고 듣는 walk 가 없던 번호를 패치 저장 뒤에 보낼 때다.
  - 그래서 같은 `out.exact` 를 듣는 Keeper·Fusion·Add-on 이 잠깐 거절해도, walk 하나라도 닿았으면 그 번호로 다시 보내지 않는다.
  - Add-on 동작의 끝 같은 출처는 거절을 지켜 다음 정비 박자에 다시 보낸다(`patchbay_runtime.ml:1778~1785`). 울림은 그렇게 하지 않는다. 호스트가 결과로 읽는 것은 walk 뿐이다(라디오 대본 RFC 3층부터는 심의도). 다른 수신자의 배달은 결과에 들지 않는다.

`read : asked -> patch_walk_ref -> walk_reading`. 그 walk 의 영수증을 읽는다.

- 열쇠는 `Patch_walk_key.of_strings ~patch_id ~walk_id ~event_id` 다. walk host 가 잡을 때 쓰는 것과 같다(`lib/patchbay_walk_host.ml:498~501`).
- 영수증은 `Patch_walk_receipt.read` 로 읽는다(`lib/patch_walk_store/patch_walk_receipt.mli:99~102`). 답은 `Patch_walk_answer_store.read` 로 읽는다(`lib/patch_walk_store/patch_walk_answer_store.mli:65~72`).

새 값. 모두 닫힌 종류다. 글로 까닭을 나르지 않는다.

| 값 | 생성자 |
|---|---|
| `ring_result` | `Reached of patch_walk_ref * patch_walk_ref list`, `No_walk_listens`, `Unheard of unheard` |
| `unheard` | `No_server_fiber`, `Server_stopping`, `Patches_unread`, `Pass_raised`, `No_walk_took` |
| `walk_reading` | `Still_running`, `Unreadable_now of Patch_walk_store_error.t`, `Ended of walk_end` |
| `walk_end` | `Answer of string`, `Unusable of unusable`, `Too_large of input_refusal`, `Held of { until : float }`, `Refused`, `Again of again` |
| `unusable` | `Blocked of Patch_walk_laws.block_reason`, `Many_verdicts`, `Stopped of Patch_walk_laws.model_stop` |
| `again` | `Walk_error`, `Review_error`, `No_verdict`, `Answer_gone`, `Receipt_gone`, `Store_fault of Patch_walk_store_error.t` |

`read` 이 주는 값. 셋째 칸은 그 끝이 요청에 무엇을 하는지다. 아래 판정이 쓴다.

| 영수증 | `walk_reading` | 끝의 종류 |
|---|---|---|
| `Claimed` | `Still_running` | 기다림 |
| `Answered`·`Answered_reviewed`, 답 파일이 읽힘 | `Ended (Answer 본문)` | 답 |
| 같고, 답 파일이 없음(`Answer_missing`) | `Ended (Again Answer_gone)` | 다시 |
| `Blocked r` | `Ended (Unusable (Blocked r))` | 끝 |
| `Failed Review_many_verdicts` | `Ended (Unusable Many_verdicts)` | 끝 |
| `Failed (Input_too_large s)` | `Ended (Too_large 종류)`. `Size_context_overflow` 는 `Context_overflow`, `Size_body_refused` 는 `Request_body_refused` 다(`lane_addon_exact.mli:72~76`) | 끝 |
| `Failed (Model_stopped s)` | `Ended (Unusable (Stopped s))` | 끝 |
| `Failed (Provider_held until)` | `Ended (Held { until })` | 쉼 |
| `Failed Runtime_refused`, `Failed Review_runtime_refused` | `Ended Refused` | 쉼 |
| `Failed Walk_error`, `Failed Review_error`, `Failed Review_no_verdict` | `Ended (Again …)` | 다시 |
| 영수증이 없음 | `Ended (Again Receipt_gone)` | 다시 |
| 저장소 오류 `Io` | `Unreadable_now e` | 기다림 |
| 그 밖의 저장소 오류 12 가지 | `Ended (Again (Store_fault e))` | 다시 |

- 「끝」은 같은 입력으로 다시 돌아도 같은 끝이다.
  - 리뷰가 막은 답(`Blocked`)은 입력 탓일 수 있다. 채점 요청에는 정답이 있다. 헌법은 입력 탓일 수 있는 까닭으로 끝난 판단을 다시 하지 않는다(`docs/constitution.xml:153~158`).
  - 판정을 둘 넘게 낸 리뷰는 쓸 수 없는 출력이다. slot 길도 쓸 수 없는 출력(`Output_unusable`)은 다시 묻지 않는다(`lib/server/server_lane_addon_exact.ml:17~19`).
  - 크기 거절은 입력이 줄어야 지난다.
  - walk 가 출력 한도에 닿은 멈춤과 provider 의 거절·걸러냄·되풀이 자름도 같은 입력이면 같은 끝이다(C4b). slot 길도 다시 묻지 않는다. 리뷰어의 멈춤은 여기에 들지 않는다.
- 「다시」는 다시 돌아 지날 수 있는 끝이다.
  - 판정 없이 답한 리뷰와 멈춘 리뷰어도 여기에 든다(`Review_no_verdict`, `Review_error`). 헌법은 판정 보고 도구를 부르지 않고 답한 자리를 다음 시도의 근거로 본다(`docs/constitution.xml:92~94`). 리뷰어의 입력은 울릴 때마다 새 초안을 싣는다.
  - 영수증이 없거나 그 파일이 맞지 않는 것은 `Reached` 와 맞지 않는다. walk host 는 영수증을 잡은 뒤에야 `Delivered` 를 준다(`lib/patchbay_walk_host.ml:408~418`). 그 walk 는 답 없이 끝난 것으로 친다. 다음 번호는 새 열쇠라 새 영수증이다.
- 「쉼」은 그냥 다시 울리면 같은 끝이 나는 끝이다. provider 가 밝힌 시각이나 운영자의 바꿈을 기다린다. 설정대로는 돌 수 없는 walk(C4b 의 `Walk_refused`)가 여기에 든다. 헌법은 provider 가 밝힌 시각까지만 더 기다린다(`docs/constitution.xml:85~87`).
- 「기다림」은 아직 끝을 모른다. `Io` 는 다음 박자에 다시 읽는다. 호스트 상태에 그 오류가 보인다.
  - 시간이 지나도 풀리지 않는 `Io` 도 있다. 권한(`EACCES`)이나 파일 종류(`EISDIR`) 오류다(`lib/patch_walk_store/patch_walk_store_error.ml:63~72`). 그때 요청은 그 오류를 보이며 기다린다. 운영자가 파일을 고치면 다음 박자에 읽는다.
- `read` 는 저장소 오류 14 가지를 `_ ->` 없이 나눈다(`lib/patch_walk_store/patch_walk_store_error.mli:6~47`).
- walk 답은 영수증이 `Emitted` 가 되고 `retention_days` 뒤 지워진다(`lib/patch_walk_store/patch_walk_answer_prune.mli:3~8`). 끝을 받는 케이블이 없는 walk 는 정착하자마자 `Emitted` 다(`lib/patchbay_walk_host.ml:186~190`). 호스트가 `retention_days` 안에 읽지 못하면 `Answer_gone` 이다. 서버가 그만큼 꺼져 있던 경우다.

###### 울림 번호와 사건 id

- 요청 하나의 울림 번호 `n` 은 1 더하기 그 기록의 `Deferred (Patch_walk_unanswered _)` 수다.
- 사건 id 는 `"pb-addon-exact-" ^ digest_of_parts [선언 id; 요청 id; string_of_int n]` 이다.
- 같은 번호는 같은 사건 id 다. walk 영수증의 열쇠도 같다(`lib/patch_walk_store/patch_walk_key.mli:4~5`). 같은 번호를 다시 보내면 walk 는 다시 돌지 않는다. 번호가 바뀌면 새 열쇠라 walk 가 다시 돈다.
- Gate·Switch 를 지나도 같은 사건이 간다(`patchbay_engine.mli:312~320`). 그래서 그 뒤의 walk 도 같은 열쇠다.
- 「시도 자리」와 다르다. `proof_matches_attempt` 의 순번은 attempts 목록의 자리다(`lane_addon_exact.ml:872~873`).

###### 울림 표

표는 워커 attach 마다 하나다. 호스트 항목 하나가 attach 하나다(`lib/lane_addon/lane_addon_runtime.ml:223~227`). 그 항목이 표를 갖는다. 모듈 전역 값이 아니다. 시험용으로 표를 비우는 함수는 두지 않는다. 기록에 쓰지 않는다.

- `Lane_addon_exact.run` 은 그대로 둔다. 안쪽을 `run_with ~ended ~without_table` 로 넓히고 `run` 이 그것을 부른다. runner 가 `Lane_unconfigured` 를 주면 `run_with` 는 열린 요청을 `without_table` 에 넘긴다. `run` 의 `without_table` 은 지금 동작(미루거나 거절)이다. 그래서 `run` 을 부르는 시험 40 곳은 바뀌지 않는다.
  - 넘기는 값은 울림 번호와 함수 다섯이다. 요청 기록 남기기(`keep`), 지금 동작(`leave`), 답 검사(`check`), 답 없이 끝난 울림 적기(`unanswered`), 결과 적기(`filled`). 기록의 모양은 `Lane_addon_exact` 만 안다.
  - 울림 표와 판정은 새 모듈 `Lane_addon_exact_rings` 에 있다. 호스트 사이클이 함수가 꽂혀 있을 때만 그 `run` 을 `without_table` 로 준다.
  - 경로 세대는 관리자에 있다. 호스트 사이클이 `fun () -> Atomic.get m.routes_generation` 을 넘긴다.
- 요청마다 칸이 하나다. 칸은 `{ ring : int; generation : int; stage : stage }` 다. 번호가 다른 칸은 없는 칸으로 본다.
  - `stage = Sent | Rang of ring_result | Rests of rest` 다.
  - `rest = Until_beat of { patch_walks : patch_walk_ref list } | Held_until of { until : float } | Walks_refused | Nothing_listens` 다.
  - `generation` 은 그 칸의 울림을 보낼 때의 경로 세대다(아래 「패치 저장은 호스트 사건이다」).
- `on_done` 은 `ring_result` 만 받는다. `Sent` 나 `Rests` 를 결과로 받는 일은 타입이 막는다.
- 표는 `Stdlib.Mutex.protect` 하나로 지킨다. 잠근 안에서는 표를 읽고 바꾸는 순수한 연산만 한다. walk host 의 정착 표와 같다(`lib/patchbay_walk_host.ml:89~95`).
  - `ring`, `read`, 저장소 쓰기는 잠금 밖에서 한다. `Eio.Fiber.fork` 는 새 fiber 를 먼저 돌린다. 잠근 채 `ring` 을 부르면 새 fiber 의 `on_done` 이 같은 domain 에서 그 잠금을 다시 잡는다. `Stdlib.Mutex` 는 그때 `Sys_error` 를 올린다.
  - `on_done` 은 다른 domain 의 fiber 에서도 온다. `Stdlib.Mutex` 는 domain 사이에서도 지킨다.

칸의 수명.

- `run` 은 잠근 채 지금 세대로 `Sent` 를 적고 잠금을 푼다. 그다음 `ring` 을 부른다. 두 걸음이다. 그 요청의 `claim` 안이라 그사이 다른 `run` 이 그 칸을 보지 않는다.
- `run` 은 그 울림의 세대를 `on_done` 에 묶어 넘긴다. `on_done` 은 그 요청의 칸이 같은 번호, 같은 세대의 `Sent` 일 때만 `Rang` 으로 바꾼다. 세대는 그대로다. 그 밖이면 아무것도 하지 않는다.
  - 칸이 없거나 `Sent` 가 아니면 그사이 slot 이 결과를 적었거나 요청이 목록에서 빠졌다.
  - 세대가 다르면 그 칸은 뒤에 보낸 울림의 것이다. 요청이 목록에서 빠졌다 돌아와 저장 뒤에 같은 번호를 다시 울린 경우다. 앞 울림의 `No_walk_listens` 는 저장 전 패치를 읽은 답이다. 그것을 새 칸에 적으면 지금 세대의 쉼이 되어 다음 저장까지 울리지 않는다.
- 요청의 결과를 적은 `run` 은 그 요청의 칸을 지운다.
- 목록을 처음부터 끝까지 읽은 호스트 사이클은 목록에 없는 요청의 칸을 지운다. 워커가 거둔 요청의 칸이 남지 않는다. 일부만 읽은 사이클은 지우지 않는다. 다음 창에 있는 요청일 수 있다.
- 패치 저장은 칸을 지우지 않고 세대를 올린다. 옛 세대의 칸은 다음 `run` 이 다룬다(아래 표).
- 표에 칸이 없으면 이 attach 는 그 번호를 보낸 적이 없다. 서버가 다시 뜨면 표가 비므로 같은 번호를 다시 보낸다. 같은 사건 id 라 이미 잡은 walk 는 `Already_held` 다(`patchbay_walk_host.ml:503~505`). 잃은 울림도 이렇게 되찾는다. 쉬던 요청은 다시 뜬 뒤 한 번 더 울린다.
- 워커가 다시 attach 해도 새 항목의 표는 비어 있다. 서버가 다시 뜬 것과 같이 쉬던 요청이 한 번 더 울린다. 요청마다 walk 영수증 하나(채점 글 사본)가 는다. 옛 항목의 울림이 끝나면 `on_done` 은 버려진 옛 표에 적는다. 새 표에는 닿지 않는다.
- 서버가 다시 뜨면 워커 초기화가 첫 호스트 사건이다(`lane_addon_runtime.ml:1978~1979`). 돌던 walk 는 `recover_walks` 가 다시 돌린다(`lib/server/server_bootstrap_maintenance.ml:546~549`).

###### `run` 의 새 갈래

runner 가 `Error Lane_unconfigured` 를 주고, 인스턴스에 선언이 있고, 함수가 꽂혀 있을 때다. lane 이 꺼졌거나 들인 slot 이 없으면 울리지 않는다. 운영자가 표로 정한 일이다. 권한·선언 검사는 runner 앞에서 이미 지났다(`:1440~1481`). 모두 `run` 의 `claim` 안이다. 새 요청의 기록은 지금 runner 뒤에야 저장된다(`:1404~1407`, `:1511`). 그래서 울리기 전에 저장한다.

「옛 세대」는 칸의 세대가 지금 경로 세대보다 작다는 뜻이다. 그 칸의 울림 뒤에 패치가 저장됐다.

| 표의 칸 | 하는 일 | 기록 |
|---|---|---|
| 없음 | 기록이 저장소에 없으면 지금 모양(`attempts = []`, `final = None`)으로 먼저 저장한다. brief 가 그 기록을 읽는다. 잠근 채 `Sent` 를 적고, 잠금 밖에서 `ring` 을 부른다. `Ok` 면 `Awaiting Ringing` 이다. `Error u` 면 다시 잠가 `Rang (Unheard u)` 를 적고 `Awaiting (Not_heard u)` 다 | 새 요청일 때만 한 번 쓴다 |
| `Sent` | `Awaiting Ringing` | 쓰지 않는다 |
| `Rang (Unheard u)`, 지금 세대 | `Awaiting (Not_heard u)` 다. 정비 박자가 칸을 지우면(`release_for_beat`) 다음 `run` 이 같은 번호를 다시 보낸다 | 쓰지 않는다 |
| `Rang No_walk_listens`, 지금 세대 | 표가 없을 때의 지금 동작이다. 기다리는 요청은 `Deferred (Lane_unavailable Lane_unconfigured)` 를 덧붙이고 `Not_final` 로 돌아간다. 칸을 같은 세대의 `Rests Nothing_listens` 로 바꾼다. 표가 없으면 거절해 달라고 한 요청(`Refuse_when_unconfigured`)은 `Not_allowed` 로 끝나고 칸을 지운다 | 한 번 쓴다 |
| `Rang No_walk_listens`·`Rang (Unheard u)`, 옛 세대 | 칸을 지우고 「없음」처럼 같은 번호를 울린다. 저장한 패치에는 듣는 walk 가 있을 수 있다 | 쓰지 않는다 |
| `Rang (Reached walks)` | 세대와 상관없이 walk 마다 `read` 하고 아래대로 정한다. 닿은 walk 는 이미 돌았다 | 정할 때만 쓴다 |
| `Rests r`, 옛 세대 | 칸을 지우고 「없음」처럼 울린다. 쉼의 까닭은 저장 전 패치의 것이다 | 쓰지 않는다 |
| `Rests (Until_beat { patch_walks })`, 지금 세대 | `Awaiting (Resting r)` 다. 정비 박자가 칸을 지우면 다음 `run` 이 다음 번호를 보낸다 | 쓰지 않는다 |
| `Rests (Held_until { until })`, 지금 세대 | 지금이 `until` 앞이면 `Awaiting (Resting r)` 다. 지났으면 칸을 지우고 「없음」처럼 울린다 | 쓰지 않는다 |
| `Rests Walks_refused`, `Rests Nothing_listens`, 지금 세대 | `Awaiting (Resting r)` | 쓰지 않는다 |

`Rang (Reached walks)` 의 판정. walk 는 (패치 id, walk id) 순서로 본다.

1. 쓸 만한 답이 하나라도 있으면 결과다. `Answer` 본문을 JSON 으로 읽고 slot 의 답과 같은 검사(`validate_answer`)를 건다. 처음 지나는 답 `w` 로 `Filled { patch_walks = [w]; final = Answered { output; answered_by = Patch_walk w; usage = None } }` 를 덧붙이고 기록의 `final` 을 적는다.
2. 아니고 `Still_running` 이 하나라도 있으면 `Awaiting Awaited` 다.
3. 아니고 `Unreadable_now e` 가 있으면 처음 것으로 `Awaiting (Unreadable { walk; error = e })` 다.
4. 아니면 모든 walk 가 끝났다. 「다시」나 「쉼」이 하나라도 있으면 `Deferred (Patch_walk_unanswered { patch_walks })` 를 덧붙이고 `Not_final` 로 돌아간다. 이 번호의 칸을 지운다. 다음 번호의 칸은 이렇게 둔다.
   - 「다시」가 하나라도 있으면 `Rests (Until_beat { patch_walks })` 이다. 다음 정비 박자까지 쉰다. 읽을 때 이미 지난 `Held` 도 「다시」로 본다.
   - 아니고 `Held` 가 있으면 `Rests (Held_until { until })` 이다. `until` 은 가장 이른 시각이다.
   - 아니면 `Rests Walks_refused` 다.
   - 세 쉼은 이 번호 칸의 세대를 받는다. 지금 세대가 아니다. 울림과 이 판정 사이에 저장했으면 그 쉼은 옛 세대라 다음 `run` 이 바로 울린다.
5. 아니면 모든 끝이 「끝」이다. 결과를 적고 그 요청의 칸을 지운다. 고르는 순서는 slot 길과 같다(`lib/server/server_lane_addon_exact.ml:50~54`).
   - `Too_large` 가 하나라도 있으면 `Filled { patch_walks; final = Input_refused 종류 }` 다. 종류는 처음 `Too_large` 의 것이다. 퀴즈는 이것을 받아 재료를 줄인다.
   - 아니고 `Unusable (Stopped Stop_output_limit)` 이 있으면 `Filled { patch_walks; final = Output_limit_reached { detail } }` 다.
   - 아니면 `Filled { patch_walks; final = Invalid_output { detail } }` 다. 답이 틀렸거나, 리뷰가 막았거나, provider 가 walk 의 답을 거절하거나, 걸러 내거나, 되풀이를 잘랐다.
   - `detail` 은 walk 마다의 끝을 적는다.

- 「다시」와 「쉼」이 「끝」보다 앞선다. 다른 walk 가 같은 입력에 답할 수 있다. 이 순서는 slot 길과 같다. 지날 수 있는 거절이 있으면 결과를 적지 않고, `invalid_output` 은 모든 slot 이 답했을 때만이다(`lib/server/server_lane_addon_exact.ml:27~55`). 다시 묻는 박자는 다르다(아래 「몇 번 도나」).
- 고치지 않는다. 코드 울타리를 벗기거나, 앞뒤 글을 자르거나, 비슷한 키를 맞추지 않는다. 울타리로 감싼 JSON 도 `invalid_output` 이다.
  - slot 은 스키마를 provider 에 넘긴다. walk 는 넘기지 않는다. walk 의 답은 자유 글이다(`lib/keeper/keeper_patch_walk_run.mli:10~11`).
  - 스키마를 넘기려면 모든 walk 의 실행 길을 바꿔야 한다. 손님 walk 도 같은 길을 쓴다. 이 RFC 는 하지 않는다.
  - 대신 brief 가 스키마를 글로 싣는다(C4a). 안내서는 지시문에 「코드 울타리 없이 JSON 하나만」을 적게 한다(C4e).
- 결과를 적은 `run` 이 바로 워커에게 결과를 준다(`lane_addon_runtime.ml:1672~1673`). 따로 깨울 일이 없다.
- walk 의 결과는 `run` 이 `claim` 안에서만 적는다. walk host 와 `ring` 의 fiber 는 exact 기록을 쓰지 않는다. 그래서 `claim` 을 두고 다투는 일이 없다.

walk 둘이 받은 경우. walk A 가 2초에 실패하고 B 가 60초에 답한다. A 가 끝나도 B 가 `Still_running` 이라 번호가 늘지 않는다. B 의 답이 결과가 된다. 번호는 울림을 받은 walk 가 모두 끝났을 때만 는다.

- 남는 경우 하나: 서버가 다시 뜬 뒤 다시 보낸 울림이 앞 프로세스에서 울림을 받은 walk 에 닿지 않을 때다. 운영자가 그사이 그 케이블을 지웠거나 Gate 가 닫혔다. 그 walk 의 답은 읽히지 않는다. Gate 가 다시 열리면 아래 박자에서 다시 보내고, 그 walk 는 `Already_held` 로 다시 닿는다.
- 울림을 받은 walk 를 기록에 적지 않는 까닭: 다시 보내면 같은 목록이 다시 나온다. 패치를 미리 읽어 목록을 정하려면 `run` 안에서 모든 패치를 읽고 검사해야 한다(`patchbay_runtime.ml:1439~1465`). 그 일은 호스트 사이클의 exact 자리를 잡는다.

###### `run` 의 답

- `Lane_addon_exact_rings.run` 의 답은 `ran = Ran of attempt | Awaiting of ring_wait` 다. `attempt` 는 그대로다. `Lane_addon_exact.run` 의 답도 그대로다.
  - `ring_wait = Ringing | Awaited | Unreadable of { walk : patch_walk_ref; error : Patch_walk_store_error.t } | Not_heard of unheard | Resting of rest`.
  - `attempt` 에 갈래를 더하지 않는 까닭: slot 길도 `attempt` 를 따진다. 그 길은 기다림을 만들지 않는다. 더하면 그곳들에 일어날 수 없는 갈래가 생긴다.
- `not_final` 은 기록에 적는 값이다. 기다림은 여기에 넣지 않는다. 그래서 `Deferred Awaited` 같은 기록은 타입이 만들 수 없다.
- 호스트 상태의 기다림 `exact_wait` 의 `reason` 은 `Waiting_not_final of not_final | Waiting_ring of ring_wait` 다. 상태 JSON 이 둘을 보인다. `Resting Nothing_listens` 는 기록과 같은 `lane_unconfigured` 로 보인다.

###### 호스트가 끝을 아는 때

울림의 결과가 오면 호스트를 깨운다. 울림이 닿은 walk 가 정착해도 깨운다. 깨운 사이클이 영수증을 읽는다. 따로 도는 고리를 두지 않는다.

- `on_done` 이 그 항목의 호스트를 깨운다. 울림은 routing pass 하나라 곧 끝난다. 깨우지 않으면 표가 없을 때 바로 거절하던 요청이 박자 하나(60초)를 기다린다. 깨운 사이클은 요청마다 많아야 하나를 한다. 듣는 walk 가 없음을 적거나, 닿은 walk 를 한 번 읽거나, `Not_heard` 를 보인다.
- 다시 묻는 것은 정비 박자뿐이다. 사이클 하나는 열린 요청을 모두 본다. 그래서 실패한 요청의 칸을 바로 지우면, 다른 요청의 walk 가 끝나 깨운 사이클이 그 요청을 박자 없이 다시 울린다. 두 요청이 늘 실패하면 서로를 계속 울린다. 실패한 요청의 칸은 `Until_beat` 로, 아무도 받지 않은 울림은 `Rang (Unheard u)` 로 남는다. 박자가 `release_for_beat` 로 지운다.

- 정비 박자가 깨운다. 지금 `wake_expired_exact_waits` 가 박자마다 호스트의 기다림을 보고 깨운다(`lane_addon_runtime.ml:6680~6699`, `:6708~6717`). 박자는 `config/runtime.toml:299` 의 60초다.
  - `Ringing`, `Awaited`, `Unreadable _`, `Not_heard _`, `Resting (Until_beat _)`: 깨운다. 깨우기 전에 `release_for_beat` 를 부른다. 다음 `run` 이 표를 보고 읽거나 다시 보낸다.
  - 기록의 까닭 `Patch_walk_unanswered`: 위와 같이 깨운다. 다음 `run` 이 다음 번호를 보내거나, 다른 쉼의 칸을 보고 `Resting` 을 준다. 헌법은 잠깐 실패한 일을 정해진 박자 간격으로 다시 묻는다(`docs/constitution.xml:84~87`, `:165~167`).
  - `Resting (Held_until { until })`: `until` 이 지났을 때만 깨운다. `Every_slot_held` 와 같은 규칙이다(`exact_retry_at`).
  - `Resting (Walks_refused | Nothing_listens)`: 깨우지 않는다. 패치 저장이 깨운다.
  - `Lane_unconfigured`: 지금처럼 깨우지 않는다.
- 다른 호스트 사건도 같다. 워커의 답, 동작, 새로 읽기, lane 바뀜이 오면 그 사이클의 `run` 이 표를 본다.
- walk 의 정착이 깨운다. walk host 는 영수증에 끝을 적은 바로 뒤, 케이블로 내보내기 전에 `settled` 로 알린다. 그 walk 에 닿은 울림을 가진 호스트만 깨어난다(`Lane_addon_exact_rings.awaits`).
  - 알림은 결과를 싣지 않는다. 끝은 영수증에서만 읽는다. 사실이 오는 길은 하나이고, 알림은 읽을 때만 정한다.
  - 사건의 출처를 묻지 않는다. 그래서 서버가 다시 뜬 뒤 `recover_walks` 가 돌린 walk 도 같은 길로 알린다. 알림이 울림의 결과보다 먼저 오면 `on_done` 이 깨운 사이클이 읽는다.
  - 박자는 그대로 둔다. `Unheard`, `Unreadable`, 쉼은 walk 의 끝으로 풀리지 않는다.

###### 패치 저장은 호스트 사건이다

- 지금 호스트를 깨우는 것은 lane 바뀜(`lane_addon_runtime.ml:1972`), 워커 초기화(`:1979`), 동작 끝(`:2031`), 도구 호출(`:3126`), 운영자의 답(`:6794`), 박자(`:6699`)다. 패치 저장은 없다.
- 그래서 듣는 walk 가 없던 요청은 운영자가 나중에 케이블을 그어도 다음 호스트 사건까지 기다린다. 설정대로는 돌 수 없어 쉬던 요청(`Walks_refused`)도 같다.
- 관리자(`manager`, `lib/lane_addon/lane_addon_runtime.ml:315`)에 경로 세대 `routes_generation : int Atomic.t` 를 둔다. 프로세스 메모리의 값이다. 기록에 쓰지 않는다. 울림 표의 `run` 이 이 값을 읽는다(위 「울림 표」).
- 패치를 저장하거나 지우면 새 `Lane_addon_configuration_pass.routes_changed` 를 부른다. 부르는 자리는 `Patchbay_patch_store.save`·`delete` 다. GraphQL 의 저장·지우기와 설정 가져오기가 모두 이 둘을 지난다. 끝을 확인하지 못한 쓰기도 파일을 바꿨을 수 있어 부른다. 거절된 저장은 부르지 않는다.
  - 이 함수는 세대를 하나 올린다. 그다음 울림 표에 칸이 하나라도 있는 모든 항목을 깨운다.
  - 저장은 pool 에서 돈다. 주인 domain 에 일을 보내고 기다리지 않는다(`Eio_context.owner_post`).
  - 칸은 지우지 않는다. 다음 `run` 이 옛 세대의 `Rang No_walk_listens` 와 쉼을 없는 칸처럼 보고 다시 울린다(위 표).
- 울리는 사이에 저장해도 잃지 않는다.
  - 울림이 패치를 읽은 뒤에 저장하면 그 칸은 옛 세대다. `Sent`·`Rang` 칸이 있는 항목도 깨운다. 사이클 중에 온 깨움은 사이클 하나를 더 부른다(`lane_addon_runtime.ml:753~760`).
  - 울림이 패치를 읽기 전에 저장하면 칸은 옛 세대이고 울림은 새 패치를 읽었다. 같은 번호를 한 번 더 보낼 수 있다. 같은 사건 id 라 walk 는 다시 돌지 않는다.
- 모든 쉼을 버린다.
  - `Walks_refused` 와 `Nothing_listens` 는 패치나 설정이 바뀌어야 풀린다.
  - `Held_until` 도 버린다. 저장이 walk 를 다른 Keeper·런타임으로 옮겼거나 지웠으면 밝힌 시각은 그 walk 와 상관없다. 옮겼는지 가리려고 패치를 비교하지 않는다.
  - 같은 런타임이고 모든 후보가 아직 기다리면 lane 은 들어갈 때 아무도 부르지 않고 다시 `Provider_held` 로 끝난다(`lib/keeper/keeper_turn_driver.ml:2124~2130`). 모델 호출은 없다. 거절한 후보가 섞였던 lane 은 들어갈 때 그 후보를 다시 부른다(`:2131~2139`).
- 값. 어느 설치의 어느 패치를 저장해도, 쉬던 요청은 저마다 한 번 더 울린다.
  - `Walks_refused`·`Held_until`: walk 실행 하나와 walk 영수증 하나(채점 글 사본), 그리고 `Deferred` 한 줄이다. `Walks_refused` 는 거절까지 돈다. `Held_until` 은 모든 후보가 기다리면 모델을 부르지 않는다. 거절한 후보가 섞였으면 그 후보를 다시 부른다.
  - `Nothing_listens`: routing pass 하나와 `Deferred (Lane_unconfigured)` 한 줄이다.
  - 저장은 운영자가 화면에서 한다. 박자처럼 저절로 되풀이되지 않는다.
- 손으로 고친 패치 파일은 이 사건을 내지 않는다. 그런 요청은 서버 재시작, 워커의 다시 attach, 어느 패치든 저장하거나 지운 때 다시 울린다. 그 설치의 다른 호스트 사건은 쉬는 칸을 그대로 둔다.
- walk 주인 Keeper 의 런타임이나 페르소나, 리뷰 글을 고친 것도 호스트 사건이 아니다. 운영자는 그 패치를 다시 저장한다. 호스트 상태에 `patch_walk_refused` 가 보인다.

###### 몇 번 도나

- 요청 하나는 호스트 사이클 하나에 `run` 한 번이다. 결과가 없으면 그 사이클에서 다시 돌지 않는다(`lane_addon_runtime.ml:1588`, `:1803~1805`, `:1831`). pass 를 여러 번 돌아도 같다.
- `run` 한 번은 많아야 하나를 한다. 울리거나, 읽고 정하거나, 표만 보고 돌아간다.
- 번호 하나가 늘려면 사이클 둘이 필요하다. 울리는 사이클과 읽고 정하는 사이클이다. `Patch_walk_unanswered` 를 적은 `run` 은 울리지 않는다.
- 박자는 설치 하나의 호스트 사이클 전체를 깨운다. 지금 `Every_slot_held` 도 그렇다(`lane_addon_runtime.ml:6680~6699`). 그 사이클에서 목록의 모든 요청이 `run` 을 한 번 돈다.
  - 같은 설치의 slot 요청은 그때 runner 를 다시 부른다. 다른 호스트 사건에서도 그렇다.
  - 쉬는 요청은 표만 본다. 쓰지 않는다.
  - 듣는 walk 가 없는 요청은 `Deferred (Lane_unconfigured)` 를 한 번 적고 쉰다. 패치를 저장하면 한 번 더 적는다. 지금은 호스트 사건마다 적는다(`lane_addon_exact.ml:1509~1512`).
- 기다리는 요청 하나가 박자마다 끝없이 도는 경우와 그 값.
  - walk 가 늘 「다시」로 끝난다: 박자마다 울림 하나다. walk 의 끝을 바로 읽으므로 다음 박자가 다음 번호를 보낸다. walk 가 박자보다 오래 돌면 그 끝 뒤의 박자다. 울림마다 듣는 walk 가 저마다 실행 하나와 walk 영수증 하나(채점 글 사본)를 낸다. 그리고 `Deferred` 한 줄, passage 한 줄이다.
  - 아무 walk 도 받지 않는다(`Unheard`): 박자마다 routing pass 하나와 passage 한 줄이다. 기록과 영수증은 쓰지 않는다.
  - walk 가 오래 돈다(`Awaited`): 박자마다 영수증 읽기 하나다. 쓰지 않는다.
- 다시 묻는 박자는 slot 길과 다르다.
  - slot 길의 `Provider_refused` 는 박자가 깨우지 않는다(`lane_addon_runtime.ml:6694~6697`). 다음 호스트 사건에 runner 를 다시 부른다.
  - walk 의 「다시」는 박자만 다시 묻는다(`Until_beat`). walk 의 끝도 호스트를 깨우지만, 그 사이클은 끝을 읽어 적기만 한다.
  - 울림 하나는 듣는 walk 를 모두 다시 돌린다. 앞 번호에서 「끝」으로 끝난 walk 도 돈다. 번호가 바뀌면 열쇠가 새것이다.
  - 예: walk A 는 늘 판정 없이 답하고(「다시」), walk B 는 늘 리뷰에 막힌다(「끝」). 박자(60초)마다 A 의 walk·리뷰와 B 의 walk·리뷰로 모델 호출이 넷이다. 운영자가 바꿀 때까지 이어진다.
  - A 를 다시 묻는 것은 헌법대로다(`docs/constitution.xml:92~94`). B 를 다시 돌리지 않으려면 울림을 walk 마다 나눠야 한다. 울림은 Patchbay 사건 하나라 듣는 walk 가 모두 받는다. 이 RFC 는 나누지 않는다.

###### 한 요청이 끝나지 않는 경우

- 시간이 지나도 죽이지 않는다(`docs/constitution.xml:192`).
- walk 가 늘 「다시」로 끝난다: 번호가 늘고 `Patch_walk_unanswered` 가 쌓인다. 운영자는 walk 의 주인 런타임을 고치거나 slot 표를 둔다. 그렇게 도는 끝과 울림 하나의 값이다.
  - 모델이 빈 답을 내거나, 읽지 못한 도구 사용이나 `StopToolUse`·`PauseTurn` 으로 멈춘다(C4b 의 `Unfinished`): walk 실행 하나다. 도구 없는 walk 는 모델 호출 하나다.
  - 리뷰어가 멈춘다(`Review_error`): walk 실행과 리뷰 실행 둘이다.
  - walk 주인의 메타 파일이나 프로필 파일을 읽다 오류가 난다: 모델을 부르지 않는다.
  - walk 주인의 런타임 설정이 lane 앞에서 깨졌다: 모델을 부르지 않는다. 런타임 id 가 `runtime.toml` 에 없거나(`lib/keeper/keeper_turn_driver.ml:2907`, `:2915~2921`), 카탈로그 항목을 쓸 수 없거나(`:2908~2910`), lane 의 후보를 하나도 찾지 못한 경우다(`:2961~2968`).
  - 어느 것이든 울림마다 walk 영수증 하나(채점 글 사본)와 `Deferred` 한 줄이 남는다.
  - 마지막 둘을 `Walks_refused` 로 쉬게 하지 않는 까닭: 설정 탓인지 가를 타입이 없다. 글을 읽어 가르지 않는다.
    - 메타 읽기의 오류는 I/O 오류와 JSON 이 아닌 파일을 같은 글로 준다(C4b).
    - 런타임 id 가 없으면 `Internal` 글이다. 그 앞의 `Runtime.resolve_assignment` 가 주는 `Missing` 은 다중 계정에서 권한 영역을 읽지 못한 때도 나온다(`lib/runtime/runtime.ml:1912~1916`).
    - 후보를 못 찾는 것은 reload 가 후보를 지운 사이에도 난다(`keeper_turn_driver.ml:2941~2944`).
    - 카탈로그 항목은 `Config` 로 온다(`lib/runtime/runtime_agent_core_runner.ml:68~70`). 부른 후보 없이 돌아온 `Config` 가 모두 설정 탓인지는 `run_named` 의 갈래를 모두 따져야 안다. 이 RFC 는 따지지 않는다.
- 설정대로는 walk 가 돌 수 없다(`Walks_refused`: 런타임의 거절, 페르소나나 리뷰 설정): 한 번 적고 쉰다. 운영자가 고치고 패치를 다시 저장하면 다시 울린다.
- provider 가 시각을 밝혔다: 그 시각까지 쉰다. 시각이 지나면 박자가 깨운다. 그 전에 패치를 저장해도 한 번 울린다.
- 듣는 walk 가 없다: 한 번 적고 쉰다. 케이블을 그은 패치를 저장하면 다시 울린다.
- Gate 가 닫혔거나 walk host 가 받지 않았다: 박자마다 같은 번호를 다시 보낸다. 기록은 그대로다. 호스트 상태에 `patch_walk_unheard` 와 까닭이 보인다.
- 케이블의 걸러내기가 그 사건에 늘 맞지 않는다: 위와 같다(`No_walk_took`). 박자마다 routing pass 하나다. 운영자가 걸러내기를 고치거나 케이블을 뽑을 때까지 이어진다.

###### 심의도 채운다

운영자가 2026-12-31 에 정했다(질문 `ask76f9246212e82255`). 여러 모델이 함께 답하는 심의(panel)도 배선한 곳이면 요청에 답할 수 있다.

- C4a~C4e 는 walk 만 다룬다. 심의를 더하는 일은 [라디오 대본 RFC](RFC-a-radio-script-is-judged-in-the-patchbay-and-the-station-records-and-airs-it.md) §4.6 과 그 3층이다. 그 층이 `ring`·`read`·`answered_by` 에 심의를 넣는다.
- 심의의 답은 자유 글이다(`docs/constitution.xml:177`). walk 의 답도 글이다. 호스트가 둘 다 스키마로 확인한다. 맞지 않으면 `invalid_output` 이다.
- 그 층이 들어오기 전에는 `ring` 이 walk 배달만 모은다. 심의만 들으면 듣는 walk 가 없는 출력이다(`No_walk_listens`). 한 번 적고 쉰다.
- 심의 뒤에 돈 walk 는 채우지 못한다. 그 walk 의 사건은 심의의 끝이고 울림이 아니다. 울림 사건으로 잡은 것만 `Reached` 에 든다.
- 심의에 연결하면 요청 글이 참여하는 모든 모델에 간다. 채점 요청에는 정답과 운영자의 답이 있다. 안내서에 적는다.

###### 다시 묻기의 상한

- 퀴즈가 `author` 를 다시 묻는 길은 `input_refused` 하나다(`lib/operator_quiz/operator_quiz_flow.ml:229~234`). `reduce`(`:173~188`)는 이렇다.
  - 범위가 `All` 이고 기록에 빚이 아닌 항목(`Grading.open_debt` 가 거짓)이 하나라도 있으면, 범위를 `Open_debt_only` 로 한 번 좁힌다.
  - 그다음은 재료를 반으로 줄인다. 앞쪽 `m/2` 개를 버리고 뒤쪽 `⌈m/2⌉` 개를 남긴다.
  - 재료가 하나 이하면 세션이 `Author_input_refused` 로 끝난다.
  - 그래서 세션 하나의 `author` 요청은 많아야 `2 + ⌈log₂ max(1, m₀)⌉` 개다. `m₀` 는 첫 요청의 재료 수다.
- `grade` 결과는 다시 묻지 않는다. 모든 결과가 판정이나 채점 실패로 끝난다(`lib/operator_quiz/operator_quiz_results.ml:140~152`). 새 채점 요청은 운영자의 답(`operator_quiz_flow.ml:238~247`)과 운영자의 이의에서만 나온다.
- walk 로 채우면 결과는 `answered`, `invalid_output`, `input_refused`, `output_limit_reached` 다.
  - `input_refused` 는 C4b 의 크기 거절에서만 나온다. 그때 퀴즈가 `reduce` 를 부른다.
  - 리뷰가 막은 답, 틀린 답, provider 가 거절하거나 걸러 내거나 되풀이로 자른 답은 `invalid_output` 이다. `author` 면 세션이 실패로 끝난다(`lib/operator_quiz/operator_quiz_results.ml:40`, `operator_quiz_flow.ml:234`). 다시 묻지 않는다.
  - `output_limit_reached` 는 C4b 의 출력 한도 멈춤에서만 나온다. 퀴즈는 `invalid_output` 과 같이 읽는다(`lib/operator_quiz/operator_quiz_results.ml:40`, `:146`). 다시 묻지 않는다.
  - 「다시」·「쉼」 끝은 결과가 아니라 같은 요청의 다음 번호다. 요청 수를 늘리지 않는다.
- 이 상한은 호스트 법칙이 아니다. D 가 증명한다. D1 에 정리 `author_requests_bounded` 와 뽑은 함수 `narrow` 를 더한다. `(범위, 재료 수)` 가 사전식으로 줄어든다. D2 에서 `reduce` 가 `narrow` 를 부른다(§3.6).

###### 호스트가 지키는 상한과 지키지 않는 것

- 지킨다: 울림 번호 하나와 (패치, walk) 쌍 하나에 walk 실행 하나, 요청 하나에 결과 하나, 번호 하나를 사이클 둘보다 빨리 늘리지 않음, 「쉼」 끝 뒤에 밝힌 시각, 패치 저장, 서버 재시작, 워커의 다시 attach 전에는 다시 울리지 않음.
- 되밀기(backpressure)는 walk 풀이다. 동시에 도는 walk 수는 `runtime.toml` `[patch_walks] max_concurrent` 이고 넘는 것은 기다린다(`lib/keeper/keeper_patch_walk_run.mli:31~32`).
- 지키지 않는다: 워커가 내는 요청의 총수, 한 요청의 울림 번호 수. slot 길도 `Provider_refused` 를 호스트 사건마다 다시 시도하고 수를 세지 않는다(`lane_addon_exact.mli:170~171`).
- 상한(cap)이나 쉬는 시간(cooldown)은 두지 않는다. 몇 번이 많은지 정할 사실이 없다. 헌법은 누적 숫자로 행동을 막는 게이트를 금한다(`docs/constitution.xml:396~400`). 「쉼」은 정해진 시간이 아니다. provider 가 밝힌 시각이나 운영자의 바꿈이라는 사실을 기다린다.
- 늘 「다시」로 끝나는 walk 는 운영자에게 보인다. exact 기록에 `Patch_walk_unanswered` 가, walk 영수증이 번호마다 하나씩 쌓인다. 운영자는 케이블을 뽑거나 slot 표를 둔다.

##### C4e. 카드와 안내서

- 카드가 `out.exact:<출력>` 잭을 내민다. 표가 없으면 울리는 잭이고, 표가 있으면 울리지 않는 잭이다. 울리지 않는 잭은 까닭을 말한다(「답할 모델이 따로 정해져 있거나 …」). 새 GraphQL 칸은 두지 않는다. 지금의 `outJacks { jack produced }` 가 답한다.
  - 울리는지는 `Patchbay_jack_rings` 가 답한다. 서버가 켜 둔 Add-on 의 출력 가운데 표가 없는 것(`walk_exact`)을 넘긴다. 호스트가 묻는 것과 같은 자리(`Runtime_exact_output_registry.resolve_lane`)를 읽는다.
  - 출력 잭 목록에서 exact output 이름을 뺀다(A1a 의 그 부분). 그대로 두면 카드에 `grade` 와 `요청: grade` 가 나란히 서고 앞의 것은 울리지 않는다. 이미 그은 케이블은 그대로 그려진다.
- 받는 잭은 없다. 케이블은 `out.exact:<출력>` → `walk:<id>.in.run` 하나다. 대시보드는 지금 규칙으로 그린다. 운영자 권한이 없으면 `in.run` 을 고를 수 없다(`patchbay_first_class.ml:631~636`).
- 안내서 `docs/guides/operator-quiz.md` 에 「패치의 walk 에게 맡기기」 절과 위 채점 walk 예시를 싣는다. 절에 적는 것은 이렇다.
  - walk 의 끝은 긋지 않아도 된다.
  - 케이블을 먼저 긋고 저장한 뒤 `runtime.toml` 표를 지운다(§5 「C4 뒤」).
  - walk 지시문에 「코드 울타리 없이 JSON 하나만」을 적는다. 울타리로 감싼 답은 `invalid_output` 이다(C4d).
  - walk 가 끝나면 바로 결과가 적힌다.
  - 호스트 상태의 `patch_walk_held`·`patch_walk_refused`·`patch_walk_unheard` 가 뜻하는 것. 대시보드의 요청 대기 줄도 울림의 기다림을 말로 보인다(`dashboard/src/workspaces/runtime/addon-host-wait.ts`). walk 주인 런타임·페르소나나 리뷰 설정을 고친 뒤에는 패치를 다시 저장한다. 손으로 고친 패치 파일은 요청을 깨우지 않는다.
  - 모델이 출력 한도에 닿거나 답을 거절하면 다시 울리지 않고 결과로 적는다. 퀴즈는 실패로 읽는다.
- `docs/guides/lane-addon-toml.md` 의 exact lane 절에 「표가 없으면 울린다」를 적는다.

##### 노출: 채점 요청은 Keeper 에게 가지 않는다

`grade` 요청에는 정답과 운영자의 답이 있다. 그 글이 가는 곳을 코드로 확인했다(`399cad3b8f4`).

| 자리 | 누가 읽나 |
|---|---|
| Lane store 의 exact 기록 | 지금은 `Lane_addon_exact` 와 저장소 검사만 읽는다(`rg load_exact_request lib`). C4a 뒤에는 brief 가 `Lane_addon_exact` 를 거쳐 읽는다. brief 를 부르는 곳은 walk, Fusion, C3a 의 `read_ref` 다. `read_ref` 는 `Exact_request_ref` 를 거절한다(C4a). Keeper 도구 길이 없다. `Lane_addon_exact` 는 기록을 지우지 않는다 |
| 울림 사건과 Keeper 행 | 포인터만 싣는다. 포인터를 글로 읽는 곳은 walk 와 Fusion 이다 |
| Fusion 심의 증거 | `out.exact` → Fusion 이면 심의가 요청 글을 질문으로 받는다. 증거 파일 `<masc_dir>/fusion/evidence/<run_id>.json` 이 그 질문과 프롬프트를 싣는다(`lib/patchbay_fusion/fusion_evidence_store.mli:3~4`, `lib/patchbay_fusion/fusion_evidence_store.ml:531~534`). 수신자에게는 공개 결과만 간다. 심의의 끝을 받는 walk 는 brief 로 그 질문을 읽는다(`lib/patchbay_fusion_brief.ml:49~60`). 그 walk 도 운영자 권한 패치에만 있다 |
| 이미 저장된 `out.all` 케이블 | 울림을 듣지 않는다(C4a). walk 가 요청 글을 읽으려면 운영자가 `out.exact:<출력>` 을 새로 긋는다 |
| walk 영수증의 입력 글 | `Patchbay_walk_host` 와 C4d 의 `read` 가 읽는다. `read` 는 정착한 결과만 보고 입력 글은 쓰지 않는다. GraphQL 과 대시보드는 walk 영수증을 읽지 않는다(`rg -l "Patch_walk_receipt" lib dashboard/src`) |
| walk 실행 | 주인 Keeper 의 런타임으로 돌되 세션이 없다. 버리는 이름과 자기 폴더로 돌고, 그 폴더는 끝나면 지운다(`lib/keeper/keeper_turn_driver.ml:4608~4630`, `lib/keeper/keeper_patch_walk_run.mli:1~8`, `lib/keeper/keeper_request_source.mli:1~9`) |
| walk 도구 | 웹 검색 하나다(`lib/patch_walk_laws/patch_walk_laws.mli:20~21`). Keeper 이름으로 도구 기록·승인·Gate 영수증을 남기지 않는다(`lib/keeper/keeper_patch_walk_tools.mli:1~8`). Board 에 쓰는 도구가 없다 |
| walk 런타임의 provider | 요청 글을 받는다. slot provider 와 같은 처지다 |
| walk 답 | 호스트가 읽는다. 운영자가 walk 의 끝을 다른 곳에 그으면 그 케이블로도 간다. 채점 walk 의 답을 Keeper 에게 긋는 것은 운영자 권한 패치의 선택이다 |

- 채점 walk 는 `tools = []`, `memory = "none"` 으로 둔다. 웹 검색에 채점 글이 실리지 않는다.
- 울림을 듣는 walk 의 답은 케이블 없이 Add-on 으로 간다. 저장 검사(`Patchbay_walks.check`)는 그 답을 「다른 잭으로 나가는 `out.answered`」 하나로 읽는다. 어느 walk 가 요청을 듣는지는 저장 검사와 울림이 같은 함수(`Patchbay_loop.walks_asked`)로 정한다. 다른 잭으로 켜지는 walk 는 걸리지 않는다. Gate·Switch 를 지나 닿은 walk 도 그렇다.
  - 그래서 기억을 읽는 walk(`memory = "digest"`)와 로그인한 화면을 보는 walk(`browser_look`)는 `out.exact` 를 들을 수 없다. 그 답은 주인 Keeper 의 받은함으로만 간다(`DIGEST_ANSWER_ELSEWHERE`, `PRIVATE_ANSWER_ELSEWHERE`).
- V1 의 남은 길(Keeper 내장 도구가 `.masc` 를 직접 읽음)은 여기에도 같다(§3.1).

채점 글의 사본.

- walk 영수증은 입력 글 전체를 싣는다(`lib/patchbay_walk_host.ml:397~412`). 영수증은 지우지 않는다. 같은 사건이 walk 를 다시 돌리지 않게 막는 것이 영수증이다(`lib/patch_walk_store/patch_walk_answer_prune.mli:8~10`).
- 그래서 요청 하나에 사본이 「울림 번호 수 × 울림을 받은 walk 수」만큼 남는다. 번호는 「다시」 끝이면 박자마다, 「쉼」 끝이면 밝힌 시각, 패치 저장, 서버 재시작, 워커의 다시 attach 마다 하나 는다. 「끝」이면 늘지 않는다.
- 사본을 읽는 곳은 위 표의 walk 영수증 줄과 같다. exact 기록과 같은 운영자 저장소(`.masc`) 안이다.
- 운영자가 `out.exact` 를 Fusion 에 그었으면 울림 번호마다 심의 증거 파일 하나가 사본을 싣는다. 같은 번호를 다시 보내도 심의는 다시 돌지 않는다(`lib/patchbay_fusion_host.mli:5~9`). 라디오 대본 RFC 3층부터는 심의가 「다시」로 끝나면 walk 처럼 번호를 하나 올려 새로 울린다. 증거 저장소에는 지우는 함수가 없다(`lib/patchbay_fusion/fusion_evidence_store.ml(i)`).
- walk 답 파일과 도구 기록(`calls.jsonl`)은 `retention_days` 뒤 지워진다(`patch_walk_answer_prune.mli:3~11`).
- 영수증의 보관 기간을 바꾸는 일은 모든 walk 에 걸린다. 이 RFC 는 하지 않는다. 늘 「다시」로 끝나는 walk 는 위 「한 요청이 끝나지 않는 경우」대로 운영자에게 보인다.

### 3.5 Rack 계약이 덮는 것

RFC #60514 의 규칙은 둘로 나뉜다. Lane 영수증 규칙 L1~L7 은 모든 Lane 동작에 걸린다. 장부 규칙 C1~C5 와 이은 규칙 J1~J6 은 `patchbay:<64hex>` 요청에만 걸린다(그 RFC §2). Lane 과 장부는 이미 뽑은 함수를 부른다(`lane_addon_runtime.ml:1277`, `:1311`, `:1426`).

| 길 | 덮는 규칙 | 이 RFC 가 더하는 것 |
|---|---|---|
| C1 케이블 `compose`, C3b `compose_from_refs` | L1~L7, C1~C5, J1~J6 | 없다. 퀴즈가 케이블 본문을 받게 될 뿐이다 |
| C2 시계 → `in.act` | 위와 같다 | 회차 → 사건 id 가 결정적이라는 전제. 사건 id 로 요청 id 가 정해진다 |
| `masc_schedule_lane_act_create` | L1~L7 | 없다. 완료 신호는 울리지 않는다 |
| C3a `read_ref` | 덮지 않는다. 읽기다 | 결과 블롭은 SHA-256 으로 고정된다 |
| C4 walk 가 채우기 | 덮지 않는다. 동작이 아니라 exact 결과다. exact 기록의 규칙이 덮는다(`lib/lane_addon/lane_addon_exact.mli:1~13`) | 요청 하나에 결과 하나, 먼저 적힌 결과가 이긴다. walk 의 결과도 `run` 이 `claim` 안에서 적는다. 새 시도 `Filled` 와 새 까닭 `Patch_walk_unanswered` 는 `validate_record` 가 본다(§3.4 C4c) |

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
| 세션 하나의 `author` 요청은 많아야 `2 + ⌈log₂ max(1, m₀)⌉` 개다. `narrow` 는 범위를 한 번 좁히고, 그다음 재료를 `⌈m/2⌉` 로 줄이고, 하나 이하면 끝낸다. `(범위, 재료 수)` 가 사전식으로 줄어든다(§3.4 C4d 「다시 묻기의 상한」) | 호스트가 크기 거절을 provider 가 말한 대로 전한다. walk 가 채울 때는 walk 의 크기 끝을 그 종류로 전한다(§3.4 C4b) |

- 워커가 부르는 함수: 세션 `step`, 채점 `step`, `verdict`, `changed`, 행을 낼지 정하는 `shows_key`, 다시 물을 요청을 정하는 `narrow`.
- `narrow` 는 재료를 목록 대신 개수로 받고 남길 꼬리의 길이를 준다. 워커가 그 길이로 재료를 자른다(`operator_quiz_flow.ml:186~187`).
- `Operator_quiz_session.fold` 는 사건마다 세션 `step` 을 부른다. `None` 이면 지금처럼 「모순된 기록」으로 거절한다(`operator_quiz_session.mli:33~37`).
- C1·C3 은 이 상태 기계를 바꾸지 않는다. 세션이 열리는 까닭과 재료의 출처만 다르다. 그래서 D 는 C 앞에 둔다. C 의 층이 증명된 모델 위에서 움직인다.
- C4 도 상태 기계를 바꾸지 않는다. 결과를 누가 만들었는지만 다르다. `answered` 결과의 `slot` 자리에 `patch_walk` 가 올 수 있다. 퀴즈는 그 칸을 읽지 않는다(`lib/operator_quiz/operator_quiz_results.ml:27~45`, §3.4 C4c).

## 4. 층

층 하나가 PR 하나다. 시험은 새로 생기는 P0~P2 동작에만 쓴다. 빌드와 시험은 CI 가 돌린다(`type-check`, `test.yml`, `rocq-proofs`).

| 층 | 하는 일 | 고치는 파일 | 시험 | 확인 |
|---|---|---|---|---|
| V1 | `narrow_by_records`, `effective_visibility`, `installation_questions ~reader` 는 했다 | `lib/lane_addon/lane_addon_visibility.ml(i)`(앞의 두 함수), 같은 폴더의 `lane_addon_binding_visibility.ml`, `lane_addon_configuration_pass.ml`, `lane_addon_host_cycle.ml(i)`, `lane_addon_installation_keeper.ml`, `lane_addon_retained_binding.ml`, `lane_addon_runtime.ml`, `lane_addon_snapshot.ml`, `lib/server/server_routes_http_routes_lane_addons.ml(i)`, `lib/graphql_lane_addons.ml`, `test/test_lane_addon_reconcile.ml`(시험 1·2), `test/test_lane_addon_ask_routes.ml`·`test/test_graphql_lane_addons.ml`(시험 3), `docs/guides/operator-quiz.md`, `docs/guides/lane-addon-toml.md`, `changelog.d/` | (1) 기록 권한이 있는 선언은 `Operator_only` 로 붙고, Keeper 권한 `slice` 는 퀴즈 행을 못 읽는다. (2) 기록 권한이 있는데 `shared` 로 적힌 보관 기록을 Keeper 권한 `inspect`·`slice`·`evidence` 가 못 읽고, `detach` 가 못 뗀다. 같은 revision 에 그 기록이 있어도 선언은 `Records_unsettled` 없이 붙는다. (3) Keeper 권한의 REST 질문 목록과 GraphQL `laneAddonAsks` 에 퀴즈 질문이 없다 | 시험 셋이 고치기 전 커밋에서 실패하고 고친 뒤 통과한다. `rg -nw "visibility_of_fields" lib/` 가 정의, `effective_visibility` 안, Broadcast 기록(`lane_addon_fleet_broadcast.ml`) 세 곳만 보인다. 안내서의 「Keeper 는 `masc_lane_act` 로 이 action 을 보낸다」(`docs/guides/operator-quiz.md`)가 지워졌다 |
| A1a | 출력 잭에서 exact output 빼기. `[world.actions] cabled` | `lib/lane_addon/lane_addon_manifest.ml`, `lane_addon_types.ml(i)`, `lib/graphql_patchbay.ml`, `lib/patchbay/patchbay_jack_rings.ml(i)`, `addons/trpg-table/lane.toml`, `addons/camera/lane.toml` | (1) `Query.patchbay` 가 exact output 을 출력 잭으로 내밀지 않는다. (2) `cabled` 밖의 동작 id 에서 나가는 케이블은 `fromJackProduced = false` 다. (3) 선언에 없는 출력에서 나가는 케이블이 있는 패치도 저장되고, 그 케이블만 `fromJackProduced = false` 이며 같은 패치의 다른 케이블은 `true` 다 | `Query.patchbay` 가 trpg-table 에 `in.act:resolve` 만 내민다 |
| A1b | 카드에 기록 권한과 exact slot 보이기. 도구 이름 잭 지우기 | `schema.graphql`, `lib/graphql_patchbay.ml`, `dashboard/src/workspaces/lanes/patchbay-rack.ts` 와 그 시험 | 없다. 화면 문구를 보는 시험은 만들지 않는다 | 브라우저 실측 스크린숏을 PR 본문에 둔다 |
| A2 | 퀴즈 출력 일곱. `out.quiz` 삭제. revision 올리기 | `addons/operator-quiz/lane.toml`, `docs/guides/operator-quiz.md`, `changelog.d/` | 없다. 울리지 않는 케이블은 A1a 가 시험한다 | `Query.patchbay` 가 퀴즈에 출력 잭 일곱을 내민다 |
| A4 | 공부 코치 템플릿(A3 의 패치 포함). 적용할 때 운영 Keeper 고르기. 카드 키는 없다 | `config/patch-templates/preset-study-coach/`(`card.toml`, `patch.toml`, `groups/study-coaches.toml`), `docs/guides/operator-quiz.md`(「코치에게 결과 보내기」 절), `dashboard/src/workspaces/lanes/patchbay-rack.ts`, 새 `patchbay-preset-walk-host.ts`, `patchbay-preset-outputs.ts`(`:195~196` 문구), 그 시험, `test/test_patchbay_templates.ml` | (1) walk 를 선언한 템플릿은 walk 주인을 시험용 운영 Keeper 로 바꾸고 켠 사본이 거절 없이 저장된다. (2) `test_every_cable_starts_from_a_ringing_jack` 이 템플릿의 walk 를 넘겨 묻고 코치 템플릿도 지난다. (3) 대시보드: 템플릿 패치에 walk 가 있으면 고르는 칸이 뜨고, 고른 운영 Keeper 가 모든 walk 의 `keeper` 가 되며 `operator_authority = true`, `enabled = false` 로 저장된다. 운영 Keeper 가 없으면 적용 버튼이 막힌다. walk 가 없는 템플릿에는 칸도 문구 변화도 없다 | 시험 셋 통과. 브라우저 실측 스크린숏을 PR 본문에 둔다 |
| B | Add-on 질문 알림. 질문은 V1 의 `installation_questions ~reader` 로 읽는다 | `lib/server/server_operator_waiting.ml(i)`, `lib/server/server_web_push.ml`, `dashboard/src/shell/shell-state.ts`, Inbox 화면, `docs/guides/operator-quiz.md` | (1) 열린 퀴즈 질문이 `current` 에 있고 답한 것은 없다. (2) 답하면 `Ended` 가 나온다 | 질문을 내고 데스크톱 알림과 Inbox 항목을 실측한다 |
| D1 | Rocq 모델과 정리, 뽑은 모듈. 제품은 아직 부르지 않는다 | `proofs/operator_quiz/`, `lib/operator_quiz_laws/`, `proofs/suites.tsv`, `proofs/README.md` | 없다. 증명이 시험이다 | `rocq-proofs` 통과. `Print Assumptions` 가 모두 공리 없이 닫힌다 |
| D2 | 세션 fold, 판정, 다시 묻기가 뽑은 함수를 부른다 | `lib/operator_quiz/operator_quiz_session.ml`, `operator_quiz_grading.ml`, `operator_quiz_rows.ml`, `operator_quiz_flow.ml`(`reduce` 가 `narrow` 를 부른다), `lib/operator_quiz/dune` | 없다. 동작이 같다. 기존 퀴즈 시험이 그대로 통과한다 | 네 파일에 상태 전이와 줄일 길이를 고르는 손 `match` 가 남지 않는다 |
| C1 | 케이블 `compose`, `cabled_questions`, act 답 코덱 | `addons/operator-quiz/lane.toml`, `lib/operator_quiz_worker/operator_quiz_worker_tools.ml`, `operator_quiz_worker_state.ml`, `lib/operator_quiz_worker/dune`(`masc.lane_action_wire`), `docs/guides/operator-quiz.md` | (1) 케이블 본문과 바인딩 수로 세션이 열리고 `confirmed` 다. (2) `cabled_questions` 가 없으면 `failed_before_effect` 다. (3) 케이블 → 장부 confirmed → `out.action_completed:compose` 가 울린다 | 시험 셋 통과 |
| C2a | `Mod_clock` 주소와 저장 규칙. 사건은 아직 내지 않는다 | `lib/patchbay_stage/patchbay_first_class.ml(i)` 와 `module_addr` 를 경우마다 따지는 모든 파일. `rg -l Mod_walk lib test` 가 26 파일을 보인다(`399cad3b8f4`). lib: `patchbay_stage/patchbay_sticky_dock.ml`, `patchbay/patchbay_engine.ml`, `patchbay/patchbay_fusion_wiring.ml`, `patchbay/patchbay_jack_rings.ml`, `patchbay/patchbay_loop.ml`(`owner_kind` 는 `OK_Other`, Rocq 모델은 그대로), `patchbay/patchbay_producer.ml`, `patchbay/patchbay_reseat.ml`, `patchbay/patchbay_signal.ml`, `patchbay/patchbay_toml.ml`, `patchbay/patchbay_walks.ml`, `patchbay_causes/patchbay_causes.ml`, `patchbay_addon_evidence.ml`, `patchbay_runtime.ml`, `patchbay_webhook_outbound.ml`, `graphql_patchbay.ml`, `graphql_patch_view.ml`. test: `patchbay_stage/test_patchbay_stage.ml`, `patchbay_stage/test_patchbay_sticky_dock.ml`, `test_patchbay_core.ml`, `test_patchbay_example_patches.ml`, `test_patchbay_jack_rings.ml`, `test_patchbay_loop.ml`, `test_patchbay_producer.ml`, `test_patchbay_walk_host.ml` | (1) `clock:<id>.out.tick` → `in.act` 는 운영자 패치에서 저장되고, `schedule:<id>.out.tick` → `in.act` 는 그대로 거절된다 | 시험 통과. `_ ->` 를 더하지 않고 모든 `match` 에 갈래를 적는다 |
| C2b | `masc.patchbay_clock` 예약 종류, 소비자, 회차 → 사건 | `lib/schedule/`, `lib/server/server_schedule_consumers.ml`, `lib/patchbay/patchbay_producer.ml(i)`, `lib/patchbay_runtime.ml(i)` | (1) 같은 회차를 두 번 넘겨도 동작은 한 번이다. (2) Keeper 가 만든 시계는 거절된다 | 시험 둘 통과 |
| C2c | 시계 모듈 화면 | `schema.graphql`, `lib/graphql_patchbay.ml`, `dashboard/src/workspaces/lanes/` | 없다 | 브라우저 실측 |
| C3a | 호스트 요청 `read_ref` | `lib/lane_addon/lane_addon_host_request.ml(i)`, `lane_addon_runtime.ml`, `lib/patchbay_fusion_brief.ml(i)`, `docs/guides/lane-addon-toml.md` | (1) 동작 본문에 없는 포인터는 `not_allowed` 다. (2) `Operator_only` 가 아닌 설치의 `read_ref` 는 `not_allowed` 다. (3) Board 글 포인터는 글과 SHA-256 을 준다 | 시험 셋 통과 |
| C3b | 퀴즈 `compose_from_refs`, pin `cable_ref` | `lib/addon_records/addon_records_pin.ml(i)`, `lib/operator_quiz/`, `lib/operator_quiz_worker/`, `addons/operator-quiz/lane.toml`, `docs/guides/operator-quiz.md` | (1) 케이블 포인터의 글로 만든 질문의 인용 확인이 그 블롭을 본다. (2) 글로 읽힌 포인터가 없으면 세션이 `no_material` 로 끝난다 | 시험 둘 통과 |
| C4a | 잭 `out.exact:<출력>`, 포인터 종류 `Exact_request_ref`, 사실 `Addon_exact_requested`, `heard_on_all`, 고리 법칙의 OCaml 읽기, brief 가 `Exact_request_ref` 를 글로 읽기, `read_ref` 의 거절, 대시보드의 잭 이름 읽기. 아직 울리지 않는다 | `lib/patchbay_stage/patchbay_first_class.ml(i)`, `lib/patchbay/patchbay_signal.ml(i)`, `lib/patchbay_addon/patchbay_addon_chain.ml(i)`, `lib/patchbay/patchbay_loop.ml`, `lib/patchbay_fusion_brief.ml(i)`, C3a 의 `read_ref`(`lib/lane_addon/lane_addon_runtime.ml`), `dashboard/src/workspaces/lanes/patchbay-model.ts`, `patchbay.test.ts`, 그리고 경우를 따지는 나머지 파일(§3.4 C4a 의 37 파일) | (1) `out_port_matches_fact Out_all (Addon_exact_requested _)` 은 거짓이고 `Out_addon_exact o` 는 참이다. `out.all` 에 `exact_request_ref` 걸러내기를 단 케이블은 `Filter_ref_never_produced` 로 거절된다(`test/test_patchbay_core.ml`). (2) 턴을 지나는 고리. `keeper:k.out.turn_closed` → 케이블 동작 하나를 가진 Add-on 의 `in.act:<id>`, 그 Add-on 의 `out.exact:grade` → Gate → `walk:grader.in.run`, `walk:grader.out.answered` → `keeper:k.in.inbox`(`wake = "now"`). 이 패치는 저장이 고리로 거절된다(`test/test_patchbay_loop.ml`, `lib/patchbay/patchbay_engine.mli:393~394`). 턴 없는 고리 법칙은 이 고리를 보지 않는다. 고리가 Keeper 의 턴을 지난다(`lib/patchbay/patchbay_signal.ml:789`). 그래서 `read_out_port` 가 `out.exact` 를 `OP_Other` 로 읽으면 이 패치가 저장되고 시험이 실패한다. (3) brief 가 `Exact_request_ref` 를 요청 글과 스키마로 읽고, 기록의 digest 가 다르면 `Record_unreadable` 이다. (4) 대시보드가 `out.exact:grade` 를 `addon_exact` 로 읽는다. (5) `read_ref` 가 동작 본문의 `Exact_request_ref` 를 `not_allowed` 로 답한다 | 시험 다섯 통과. `_ ->` 를 더하지 않고 모든 `match` 에 갈래를 적는다 |
| C4b | walk 의 새 끝. walk 법칙 모델의 `size_refusal`·`model_stop`, 기다림 자리 `T`, `Walk_too_large`·`Walk_held`·`Walk_stopped`, `Review_too_large`·`Review_held`, `Input_too_large`·`Provider_held`·`Model_stopped`, 정리 둘. `turn_stop` 으로 모델의 멈춤 가르기, 설정 끝을 거절로 옮기기, `lane_end` 의 `Lane_too_large`·`Lane_held`(유한한 시각만), `Persona_unset`, 정착의 시각 검사 | `proofs/patch_walk/PatchWalkLaws.v`, `proofs/patch_walk/Assumptions.v`, `proofs/suites.tsv`(`:42` 의 마지막 칸), 다시 뽑는 `lib/patch_walk_laws/patch_walk_laws.ml(i)`, `lib/keeper/keeper_patch_walk_ending.ml(i)`, `lib/keeper/keeper_patch_walk_run.ml(i)`, `lib/patch_walk_store/patch_walk_names.ml(i)`, `lib/patch_walk_store/patch_walk_receipt_record.ml(i)`, `lib/patch_walk_store/patch_walk_receipt.ml`(`settle` 의 시각 검사), `lib/patchbay/patchbay_signal.ml(i)`, `lib/patchbay/patchbay_producer.ml`, `lib/patchbay/patchbay_json.ml`, `lib/patchbay_walk_host.ml`, `test/test_keeper_patch_walk_run.ml`, `test/test_keeper_patch_walk_lane.ml`, `test/walk_store_codec_cases.ml`, `test/test_patch_walk_store.ml`, `test/test_patchbay_walk_host.ml`, `test/slack_guest_patch_walk_cases.ml`, `docs/rfc/RFC-a-patch-cable-runs-a-named-keeper-walk.md`(`:153`, `:211`), `changelog.d/` | (1) 모든 후보가 `ContextOverflow` 로 거절한 walk 는 `Failed (Input_too_large Size_context_overflow)` 로 정착하고 `out.failed` 로 나간다. 리뷰 단계의 크기 거절도 같다. (2) 크기 거절 하나와 거절 하나가 섞이면 `Input_too_large` 다. 크기 거절 하나와 rate limit 하나가 섞이면 지금처럼 `Failed Walk_error` 다. 모든 후보가 거절하는 lane 은 지금처럼 `Failed Runtime_refused` 다(`test/test_keeper_patch_walk_lane.ml:312~316`). (3) 부른 후보가 모두 거절하고 남은 후보가 밝힌 시각을 기다리면 `Failed (Provider_held t)` 이고 `t` 는 가장 이른 시각이다. 들어갈 때 모든 후보가 기다려도 같다. 기다리는 후보의 시각이 유한하지 않으면 `Failed Walk_error` 이고, 영수증 저장소의 `Bad_input` 은 나지 않는다. (4) 새 값이 영수증 코덱을 꼬리표와 따로 둔 칸으로 오가고, Patchbay 사건에는 시각이 없다. (5) 모델이 `MaxTokens` 로 멈춘 walk 는 `Failed (Model_stopped Stop_output_limit)`, `Refusal`·`ContentFilter` 는 `Failed (Model_stopped Stop_withheld)`, `RepetitionTruncation` 은 `Failed (Model_stopped Stop_repeating)`, `ContextWindowExceeded` 는 `Failed (Input_too_large Size_context_overflow)` 다. `StopToolUse` 와 빈 답은 지금처럼 `Failed Walk_error` 다. 리뷰어가 `ContextWindowExceeded` 로 멈추면 `Input_too_large` 이고, `MaxTokens`·`Refusal` 로 멈추면 `Failed Review_error` 다. 판정을 적고 빈 글로 턴을 끝낸 리뷰는 판정대로다. (6) 메타가 없는 walk 주인은 `Failed Runtime_refused` 다. 리뷰어가 없거나 walk 가 이름하지 않은 리뷰어면 `Failed Review_runtime_refused` 다. `Authorization_undecided` 와 메타 파일을 읽다 난 오류는 지금처럼 `Failed Walk_error` 다 | `rocq-proofs` 통과. `Print Assumptions` 가 공리 없이 닫히고 `suites.tsv:42` 의 수가 95 다. 시험 여섯 통과 |
| C4c | exact 기록의 새 값. `patch_walk_ref`, 시도 `Filled`, 까닭 `Patch_walk_unanswered`, `answered_by`. 아직 아무도 적지 않는다 | `lib/lane_addon/lane_addon_exact.ml(i)`(타입, 13 곳의 `match`, 코덱, `validate_record`), `lib/lane_addon/lane_addon_instance.ml`(`exact_retry_at` 의 갈래), `lib/server/server_lane_addon_exact.ml`(`:264~268`), `lib/theme_studio_worker/theme_request.ml`, `lib/server/server_candle_appraiser.ml`, `test/test_lane_addon_exact.ml`, `test/test_lane_addon_exact_runner.ml`(`:135`, `:1283`), `test/test_lane_addon_host_cycle.ml`(`:20`, `:88`, `:932`), `test/test_candle_appraiser_contract.ml`, `test/test_candle_appraiser_transport.ml`, `test/theme_studio/test_theme_studio_worker.ml` | (1) `Filled` 와 `Patch_walk_unanswered` 가 코덱을 오간다. `validate_record` 는 C4c 의 법칙을 어긴 기록을 거절한다(빈 `patch_walks`, `answered_by = Slot _` 인 `Filled`, `Filled` 와 다른 `final`). `final` 이 `Output_limit_reached` 인 `Filled` 는 받는다. (2) `answered` 에 `"slot"` 과 `"patch_walk"` 가 둘 다 있거나 둘 다 없으면 호스트와 테마 워커가 모두 거절한다. (3) Candle 은 `Patch_walk _` 답을 `candle_appraisal_rejected` 로 거절한다 | 시험 셋 통과 |
| C4d | 울리고 읽기. 꽂는 함수 둘, attach 마다의 울림 표, 경로 세대, `run_with` 의 새 갈래와 답 `ran`, 호스트 상태의 `Waiting_ring`, 울림 결과와 박자에 깨우기, 패치 저장이 깨우기 | `lib/lane_addon/lane_addon_exact_rings.ml(i)`(새 모듈: 두 함수의 타입과 꽂는 자리, attach 마다의 울림 표, 판정, `ran`), `lib/lane_addon/lane_addon_exact.ml(i)`(`run_with`), `lib/lane_addon/lane_addon_instance.ml(i)`(항목의 표, 관리자의 경로 세대, `exact_wait_reason`, `exact_retry_at`), `lib/lane_addon/lane_addon_attach.ml`, `lib/lane_addon/lane_addon_host_cycle.ml`(표를 부르고 결과가 오면 깨움, 목록에 없는 칸 지우기), `lib/lane_addon/lane_addon_configuration_pass.ml(i)`(`routes_changed`), `lib/patchbay_exact_ring.ml(i)`(새 모듈: `ring`, `read`, 사건 id), `lib/patchbay/patchbay_loop.ml(i)`(`walks_asked`), `lib/patchbay_routing.ml(i)`(`Every_cable_of`), `lib/patchbay_runtime.ml`(꽂기), `lib/patchbay_patch_store.ml(i)`(저장·지우기 뒤 부르기), `test/test_lane_addon_exact_rings.ml`, `test/test_patchbay_exact_ring.ml`, `test/test_lane_addon_host_cycle.ml` | (1) 표가 없는 출력의 요청이 한 번 울린다. 같은 프로세스의 다음 사이클은 울리지 않고 기록에 쓰지 않는다. 표가 빈 새 프로세스는 같은 사건 id 로 다시 보내고 walk 는 `Already_held` 다. (2) walk 답 JSON 이 그 요청의 `answered` 가 되고 `Filled` 가 적힌다. 코드 울타리로 감싼 JSON 만 있으면 `invalid_output` 이다. 리뷰가 막아도 `invalid_output` 이다. 모든 walk 가 크기 거절이면 `input_refused` 다. 모델이 출력 한도에 닿으면 `output_limit_reached`, 답을 거절하거나 되풀이로 잘리면 `invalid_output` 이다. (3) walk 둘이 받고 하나가 먼저 실패해도 다른 하나의 답이 결과가 된다. 하나는 틀린 답, 하나는 `Walk_error` 면 `Patch_walk_unanswered` 가 적히고, 다음 `run` 이 번호 2 의 새 사건 id 로 보낸다. (4) `Provider_held t` 로 끝나면 `Patch_walk_unanswered` 를 적고, `t` 전에는 다른 호스트 사건이 와도 울리지 않는다. `t` 가 지난 박자가 번호 2 를 보낸다. `t` 전이라도 패치를 저장하면 번호 2 를 보낸다. (5) walk 가 `Runtime_refused` 로 끝나면 한 번 적고 쉰다. 다른 설치의 패치를 저장해도 번호 2 를 보낸다. (6) 듣는 walk 가 없으면 `Deferred (Lane_unavailable Lane_unconfigured)` 를 한 번 적고 쉰다. 케이블을 그은 패치를 저장하면 울린다. 못 읽은 패치가 있으면 `Patches_unread` 이고 쉬지 않는다. (7) Gate 를 지나 닿은 walk 도 읽는다. Gate 가 닫혀 있으면 기록에 쓰지 않고 박자마다 다시 보낸다. 열리면 채운다. (8) 영수증을 읽다 `Io` 가 나면 기다리고 다음 박자에 다시 읽는다. 답 파일의 digest 가 다르면 번호 2 로 보낸다. (9) 표가 있는 출력은 울리지 않는다. (10) 울림이 `No_walk_listens` 로 끝난 뒤 다음 박자 전에 케이블을 그은 패치를 저장한다. 다음 `run` 이 그 칸을 옛 세대로 보고 같은 번호를 다시 울려 walk 가 돈다. 닿은 walk 가 `Runtime_refused` 로 끝나고 호스트가 읽기 전에 저장해도 번호 2 를 바로 보낸다 | 시험 열 통과 |
| C4e | 카드와 안내서 | `lib/patchbay/patchbay_jack_rings.ml(i)`(`walk_exact`), `lib/patchbay_offered_jacks.ml`(잭 내밀기, 표 읽기), `lib/patchbay_stage/patchbay_first_class.ml(i)`(`addon_exact_port`), `dashboard/src/workspaces/lanes/patchbay-addon-strip.ts`, `dashboard/src/workspaces/runtime/addon-host-wait.ts`, `docs/guides/operator-quiz.md`(「패치의 walk 에게 맡기기」 절), `docs/guides/lane-addon-toml.md`, `changelog.d/` | 표가 없는 요청 잭은 울리고 표가 있으면 울리지 않는다(`test/test_patchbay_jack_rings.ml`). 켜 둔 Add-on 이 요청 잭을 내민다(`test/test_graphql_api_patchbay_view.ml`). 화면 문구를 보는 시험은 만들지 않는다 | 브라우저 실측 스크린숏을 PR 본문에 둔다. 표가 없는 `grade` 잭이 울리는 잭으로 보인다 |

- 순서는 의존 순서다.
  - V1 이 먼저다. B 는 V1 의 `installation_questions ~reader` 를 쓴다. C3a 는 V1 이 퀴즈를 `Operator_only` 로 만든 뒤에야 퀴즈가 쓸 수 있다.
  - A2 는 A1a 에 기대지 않는다. `out.quiz` 를 지워도 그 케이블은 지금 판정대로 울리지 않는다(§3.2 A1 의 3번).
  - A4 는 A2 의 `out.scorecard` 를 쓴다. V1 뒤에 와야 「코치는 운영자가 보낸 것만 받는다」가 참이 된다. 퀴즈 설치를 고르는 일은 지금의 `output_binding` 이 맡는다.
  - A3 은 층이 아니다. 패치 파일은 A4 가 템플릿 폴더에 처음 만든다. 같은 스택에서 파일을 만들고 옮기지 않는다.
  - C1 은 A1a 의 `cabled` 를 쓴다. C2a 의 시험은 C1 의 케이블 `compose` 를 쓴다. C2b 는 C2a 의 주소로 사건을 낸다. C3b 는 C1 의 케이블 갈래와 C3a 의 `read_ref` 를 쓴다.
  - D1·D2 는 앞 층에 기대지 않는다. C 앞에 둔다(§3.6).
  - C4a 는 A1a 뒤다. A1a 가 exact output 을 출력 잭에서 뺀 뒤에 요청 잭을 따로 더한다.
  - C4b 와 C4c 는 C4a 에 기대지 않는다. C4b 는 walk 의 끝만, C4c 는 exact 기록의 값만 더한다. 둘 다 아직 아무도 쓰지 않는다.
  - C4d 는 C4a·C4b·C4c 뒤다. 울림 잭, walk 의 새 끝, 기록의 새 값을 모두 쓴다. C4d 전에는 아무것도 울리지 않는다.
  - C4a 는 C3a 뒤다. C3a 는 넷째 스택, C4a 는 다섯째 스택에 있다. 그래서 C4a 가 `read_ref` 의 종류 `match` 에 `Exact_request_ref` 갈래를 적는다.
  - C4e 는 C4d 뒤다. 카드가 울리는 잭으로 보이는 것은 서버가 채운 뒤다. A1b 에는 기대지 않는다.
  - C4 는 퀴즈 파일을 고치지 않는다. 퀴즈의 다시 묻기 상한은 D 가 증명한다(§3.4 C4d).
- 호스트 기능과 퀴즈 변경은 한 층에 섞지 않는다.
  - 섞였던 C3 을 호스트 C3a 와 퀴즈 C3b 로 나눴다.
  - A4 는 호스트 층이다. 퀴즈 파일을 고치지 않는다. 템플릿 폴더와 카드, 대시보드만 고친다.
  - A1a 의 trpg-table·camera `lane.toml` 은 퀴즈가 아니다. 호스트 규칙과 같이 가야 두 패키지의 동작 잭이 사라지지 않는다. 그래서 A1a 에 둔다.
  - B 의 안내서 고침(`docs/guides/operator-quiz.md`)은 문서뿐이다.
- 스택은 짧게 나눈다. 다섯이다: V1·B / A1a·A1b·A2·A4 / D1·D2 / C1·C2a·C2b·C2c·C3a·C3b / C4a·C4b·C4c·C4d·C4e.
  - 둘째 스택은 첫째가 main 에 들어간 뒤 시작한다. A4 의 안내서 절이 V1 을 전제한다.
  - 넷째 스택은 첫째·둘째·셋째가 들어간 뒤 시작한다. C 는 D 가 증명한 모델 위에서 돌고, C1·C3b 와 D2 는 같은 퀴즈 파일을 고친다.
  - 다섯째 스택은 앞 넷이 들어간 뒤 시작한다. C4a 와 C2a 는 같은 `match` 들에 갈래를 더한다. C4e 의 안내서 예시는 A2 의 출력과 A3 의 패치 꼴을 쓴다.
  - C4 를 다섯으로 나눈 까닭: C4a 는 37 파일에 갈래를 더한다. C4b 는 Rocq 묶음 하나를 다시 뽑는다. C4c 는 exact 기록의 `match` 13 곳과 코덱 둘을 고친다. 그래서 C4d 에는 울리고 읽는 길만 남는다. 한 층에 모으면 리뷰 한 번에 읽기 어렵다.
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

- 순서가 있다. 먼저 운영자 권한 패치에 walk 하나와 케이블 하나(`out.exact:<출력>` → `walk:<id>.in.run`)를 긋고 저장한다. 안내서 「패치의 walk 에게 맡기기」 절의 예시다. walk 의 끝은 긋지 않아도 된다.
- 그다음 그 exact output 의 `runtime.toml` 표(`[runtime.addon_exact_lanes.<설치>.<출력>]`)를 지운다. 표를 지운 것이 호스트 사건이라 기다리던 요청이 바로 울린다. 표가 있는 동안은 지금처럼 slot 이 채운다.
  - 순서를 바꿔도 멈추지는 않는다. 듣는 walk 가 없던 요청은 쉬다가, 케이블을 그은 패치를 저장할 때 울린다.
  - 손으로 고친 패치 파일은 저장 사건을 내지 않는다. 그때는 서버 재시작, 워커의 다시 attach, 어느 패치든 화면이나 설정 가져오기로 저장하거나 지운 때 울린다.
- walk 지시문에 「코드 울타리 없이 JSON 하나만」을 적는다. 울타리로 감싼 답은 `invalid_output` 이다.
- walk 가 끝나면 바로 결과가 적힌다.
- 리뷰가 막거나 답이 틀리면 그 요청은 `invalid_output` 으로 끝난다. 요청이 너무 크면 `input_refused` 이고 퀴즈가 재료를 줄인다.
- 모델이 출력 한도에 닿으면 `output_limit_reached`, 답을 거절하거나 걸러 내거나 되풀이로 자르면 `invalid_output` 이다. 퀴즈는 둘 다 실패로 읽는다.
- walk 가 잠깐 실패하면 다음 번호로 다시 울린다. 계속 실패하면 exact 기록에 `Patch_walk_unanswered` 가, walk 영수증이 번호마다 하나씩 쌓인다. 그때 walk 의 주인 런타임을 고치거나 slot 표를 둔다.
- walk 주인 런타임이 거절하거나, 주인의 메타가 없거나 프로필이 틀렸거나, 리뷰 설정이 깨졌으면 요청은 쉰다. 호스트 상태에 `patch_walk_refused` 가 보인다. 고친 뒤 그 패치를 다시 저장한다.
- provider 가 기다릴 시각을 밝혔으면 그 시각까지 쉰다. 시각이 지나면 다시 울린다.
- Gate 가 닫혀 있거나 케이블의 걸러내기가 그 사건에 맞지 않으면 요청은 기다린다. 호스트 상태에 `patch_walk_unheard` 와 그 까닭이 보인다. 심의도 채우는 층이 들어오기 전에는, 심의만 듣는 출력은 듣는 walk 가 없는 출력이다.
- 심의에 연결하면 요청 글이 참여하는 모든 모델에 간다. 채점 요청에는 정답과 운영자의 답이 있다.
- walk 의 `keeper` 는 운영 Keeper 다. 채점 walk 는 `tools = []`, `memory = "none"` 으로 둔다.
- 다시 slot 으로 바꾸려면 표를 다시 둔다. 기다리던 요청은 다음 호스트 사건에 slot 이 채운다.
- `out.all` 케이블은 울림을 받지 않는다. 지금의 `out.all` 케이블은 C4 뒤에도 같은 사건만 받는다. 울림을 받으려면 `out.exact:<출력>` 을 긋는다.
- candle-appraiser 의 exact output 은 walk 로 채우지 않는다. Candle 은 walk 의 답을 거절한다(§3.4 C4c). 표를 둔다.

옮길 데이터는 없다. 퀴즈 로그 형식과 행 모양은 바뀌지 않는다. 옛 exact 기록은 그대로 읽힌다. slot 결과의 JSON 은 C4 뒤에도 같다.

## 6. 결정

사용자가 2026-12-20 에 둘을 이 RFC 에 넣기로 정했다. 둘 다 열린 질문이었다.

| 결정 | 내용 | 자리 |
|---|---|---|
| C4 를 넣는다 | walk 가 `author`·`grade` 를 채운다. 호스트가 walk 의 영수증을 읽는다(아래 고침) | §3.4 C4, 층 C4a·C4b·C4c·C4d·C4e |
| 공부 코치 템플릿을 넣는다 | 템플릿 패치에 walk 가 있으면 적용할 때 운영 Keeper 를 고른다. 카드 키는 두지 않는다. 안내서의 절은 남긴다 | §3.2 A3·A4, 층 A4 |

운영자가 2026-12-31 에 하나를 바꿨다(질문 `ask76f9246212e82255`). 심의(panel)도 배선한 곳이면 `author`·`grade` 를 채울 수 있다. 앞서 2026-12-20 에는 심의가 채우지 않는다고 정했다. 만드는 곳은 라디오 대본 RFC 의 3층이다.

C4 방식은 같은 날 한 번 고쳤다.

- 처음 결정: walk 의 답이 케이블로 Add-on 의 받는 잭에 들어온다. 고리 법칙은 짝지은 답만 받는다.
- 그 설계에는 받는 잭, 고리 모델의 새 값, 답 배선 저장 규칙, walk host 의 다시 보내기가 필요했다. 리뷰마다 요청이 멈추는 길이 새로 나왔다. 채우기가 `claim` 을 놓쳐 다시 보내지지 않거나, Gate 를 지나 저장 규칙을 비껴갔다.
- 고친 결정: 호스트가 walk 의 영수증을 읽는다(사용자 결정, 2026-12-20).
  - 케이블은 Add-on → walk 하나다. 돌아오는 케이블이 없으니 고리가 없다. 「고리 법칙은 짝지은 답만 받는다」는 받을 답이 없어 할 일이 없다. 고리 법칙과 Rocq 고리 모델(`proofs/patchbay_loop/`)은 그대로다.
  - 결과는 `run` 이 `claim` 안에서 적는다. 다른 곳은 exact 기록을 쓰지 않는다.
  - Rocq 를 고치는 곳은 walk 법칙의 끝 타입이다(§3.4 C4b). 크기 거절, provider 가 밝힌 기다림, 모델의 멈춤을 이름 있는 값으로 나른다. 고리 때문이 아니라 그 끝을 호스트가 읽기 위해서다.
