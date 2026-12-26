---
rfc: "native-keeper-chat-clients"
title: "macOS·iOS·Linux·Android 앱은 ATD 정의 하나에서 만든 타입으로 Keeper 대화를 읽는다"
status: Draft
created: 2026-11-28
updated: 2026-12-04
author: claude
related: []
---

# macOS·iOS·Linux·Android 앱은 ATD 정의 하나에서 만든 타입으로 Keeper 대화를 읽는다

- 상태: 초안.
- 계기: 2026-11-28 운영자가 macOS·iOS·Android 설치판을 빠르게 동작하게 만들고 싶다고 했다. 운영자가 정한 것은 다음과 같다.
  - 모바일 앱은 원격 클라이언트다. 서버는 지금처럼 Mac 에서 돈다.
  - 앱은 플랫폼별 네이티브로 만든다. SwiftUI 하나로 macOS·iOS 를, Jetpack Compose 로 Android 를 만든다.
  - 첫 버전 화면은 Keeper 대화 하나다.
  - 코드는 이 저장소 `apps/` 에 둔다.
  - 첫 버전은 시뮬레이터·에뮬레이터·로컬 실행에서만 쓴다.
  - 「빠르다」는 화면 반응, 앱 시작·연결, 배터리·알림, macOS 서버 자체를 뜻한다. 이 RFC 는 앞의 셋 가운데 첫 버전이 닿는 부분을 다룬다(§3).
- 2026-12-02 운영자가 더 정했다.
  - macOS 앱을 먼저 만든다. iOS 는 같은 SwiftUI 코드로 그 뒤에 만든다.
  - Linux 앱도 만든다. OCaml 과 GTK 로 만든다.
  - macOS 앱이 서버를 품는 일은 macOS 대화 앱 다음에 새 RFC 로 다룬다(§3).
- 2026-12-03 운영자가 더 정했다.
  - 앱은 진행 중인 답을 TUI 규칙대로 그린다(§1.4, D5).
  - 단계 2 는 그 규칙이 읽는 CUSTOM payload 를 모두 타입으로 만든다(D1).
  - TUI 와 Dashboard 의 규칙을 맞추는 일은 다른 RFC 로 다룬다(§3).
- 먼저 있는 결정:
  - 대화 스트림은 AG-UI 모양의 SSE 다. frame 은 `type` 필드를 가진 평평한 JSON 객체다. 모양은 `lib/keeper_chat_wire/keeper_chat_wire.atd` 에 있고, 서버 타입 `Ag_ui.event` 는 그 생성 타입이다(`lib/ag_ui/ag_ui.ml:32`).
  - 끊긴 스트림은 같은 `request_id` 에 `since_seq` 를 주어 다시 POST 하면 이어진다. 서버는 `since_seq` 의 이벤트부터(포함) 다시 보내고, 클라이언트가 frame 위치로 거른다(RFC-agui-1-0-conformance D2). TUI(`lib/masc_tui/app/cmd_streams.ml` 의 `chat_reattach_delay`)와 Dashboard(`dashboard/src/workspaces/keepers/chat-stream.ts`)가 이 길을 쓴다.
  - `transport.http_base_url` 이 loopback 이 아니면 strict auth 가 켜진다(`docs/spec/09-server-transport.md:410-412`).
  - ATD 선례: `lib/sse_event/sse_event.atd` 는 dune 의 atdgen 으로 OCaml 을 만든다. Dashboard 는 `dashboard/src/schemas/sse.ts` 에서 SSE 응답을 해석한다.
  - 성능 목표 `docs/PERFORMANCE-SLO.md`: SSE 연결 1초 미만, 이벤트 전달 P95 500ms 미만.
- 코드 좌표는 `origin/main` `43b3fb7eb7fa` 에서 읽었다. 서버·TUI 좌표는 2026-12-02 `73b79206fb7c` 에서 다시 맞췄다. ATD 는 이 Mac 의 opam switch `5.5.2` 에 있는 4.2.0 이다.

## 읽기 전에 — 말의 뜻

- **앱**: `apps/apple/` 의 SwiftUI 앱(macOS·iOS 한 타깃), `apps/linux/` 의 OCaml·GTK 앱, `apps/android/` 의 Compose 앱이다.
- **응답 정의**: `lib/keeper_chat_wire/keeper_chat_wire.atd` 다. 첫 버전 앱이 주고받는 JSON 의 모양을 적는다. 이 RFC 가 새로 만든다.
- **생성 타입**: 응답 정의에서 만든 코드다. OCaml 은 atdgen 이 만들고, Swift·Kotlin 은 `tools/atd-native-gen/` 이 만든다. Linux 앱은 서버와 같은 OCaml 생성 타입을 쓴다.
- **type-field variant**: payload 를 가진 variant 가 JSON 에서 `{"type": "<이름>", ...payload 필드}` 로 나오는 모양이다. atdgen 은 `<json adapter.ocaml="Atdgen_runtime.Json_adapter.Type_field">` 로 이 모양을 읽고 쓴다.

## 0. 요약

앱이 쓸 서버 길은 이미 있다. 자격 하나(D3)로 Keeper 목록을 읽고, 대화를 보내고, 스트림을 받고, 끊기면 이어 받을 수 있다. 서버에 새 route 는 필요 없다.

문제는 응답 모양을 적은 정의가 없다는 데 있다.

- 지금은 서버 encoder 가 유일한 권위다.
- Dashboard(valibot)와 TUI(`lib/masc_tui/protocol/wire_fleet.ml`)는 같은 모양을 각자 손으로 다시 쓴다.
- 앱 둘이 같은 방식으로 붙으면 손으로 쓴 정의가 다섯 벌이 된다. 서버가 필드 하나를 바꾸면 다섯 곳을 맞춰야 하고, 빠진 곳은 실행 중에야 드러난다.

제안은 셋이다.

1. 첫 버전이 쓰는 모양을 ATD 파일 하나에 적는다. 서버 encoder 는 그 파일에서 atdgen 이 만든 타입으로 쓴다.
2. Swift·Kotlin 타입은 같은 파일에서 `tools/atd-native-gen/` 이 만든다. 기성 생성기는 AG-UI frame 의 실제 모양을 적지 못한다(§2 D2).
3. 앱 성능은 고정 입력으로 재고, 측정값은 앱 PR 본문에 증거로 남긴다. 숫자로 PR 을 막는 검사는 만들지 않는다(헌장 `build_and_ci`).

성공 기준은 셋이다.

- 서버 encoder 가 낸 fixture 를 OCaml·Swift·Kotlin 생성 decoder 가 모두 읽는다.
- 응답 정의와 커밋된 생성물이 어긋나면 기존 필수 검사 `type-check`(`dune build @check`)가 실패한다. 새 CI 작업은 더하지 않는다.
- 앱 PR 본문마다 D4 측정값과, 같은 fixture 로 잰 Dashboard 값이 있다.

## 1. 지금 동작

### 1.1 앱이 쓸 길

| 하는 일 | 길 | 필요한 권한 |
|---|---|---|
| Keeper 목록 | `GET /api/v1/gate/keepers?detailed=false` | `channel_gate` = CanBroadcast(`tool_catalog.ml:275`) |
| 지금 도는 턴·control token | `POST /graphql` 의 `Query.keeperTurns` | CanReadState |
| 기록 한 쪽 | `GET /api/v1/keepers/:k/chat/history/page?limit=1..400&cursor=` | 공개 읽기(strict auth 에서는 읽기 credential) |
| 보내기와 스트림 | `POST /api/v1/keepers/chat/stream` | `masc_keeper_delegate` = CanBroadcast |
| 도는 턴 멈추기 | `POST /api/v1/keepers/turn/interrupt` | `masc_keeper_delegate_cancel` = CanBroadcast |
| 첨부 올리기 | `POST /api/v1/attachments` | CanBroadcast |
| 첨부 받기 | `GET /api/v1/attachments/<id>?max_px=160\|320\|640\|1280` | CanReadState |
| operation 하나 조회 | `GET /api/v1/keepers/:k/chat/operations/:id` | CanReadState |

- Keeper 목록은 `detailed=false` 일 때 행마다 6 필드다: `name`, `status`, `phase`, `health`, `paused`, `runtime_path_rest`(`lib/keeper/keeper_tool_surface_ops.ml:431-439`). 이 route 는 `detailed` 가 없으면 `true` 로 읽으므로 앱은 `false` 를 꼭 보낸다(`lib/server/server_routes_http_routes_channel_gate.ml:654`).
- 기록 쪽의 schema 이름은 `masc.keeper_chat_history.page.v2` 다. cursor 는 opaque 이고, 낡은 cursor 는 409 다(`lib/server/server_dashboard_http_keeper_chat_history.ml`).
- `chat/stream` 본문은 모르는 key 와 겹친 key 를 거절한다(`server_routes_http_keeper_stream.ml:330-358`). 응답은 `retry: 1500`, `RUN_STARTED`, journal 재생, 실시간 frame 순서다. 30초 동안 조용하면 `: keepalive` 를 보낸다.
- `/chat/events` 는 턴의 추론 전문을 담는다. 라우터는 그 Keeper 의 기록을 읽는 권한(`Private_read`)으로 판정한다. 앱은 이 길을 쓰지 않는다. 끊긴 답은 `since_seq` 로 이어 받는다.
- Worker 역할은 CanInit·CanReset·CanAdmin 만 없다(`lib/types/types_auth.ml:505`). 표의 권한은 역할로 보는 검사다.
- 2026-12-03(#56525·#56413)부터 서버는 여러 계정 모드로만 뜬다. Keeper 의 기록과 보내기는 역할 검사 뒤에 그 Keeper 의 주인을 한 번 더 본다(`lib/server/server_auth_context.ml` `check_keeper_access`).
  - `masc keeper-create` 로 만든 운영자 Keeper 는 PAT 가 아닌 Admin 세션만 연다. 서비스 자격(Worker)과 운영자 PAT 는 403 이다(2026-12-04 격리 masc 0.83.28 에서 쟀다).
  - 사람 Keeper 는 그 사람의 자격만 연다. PAT 로 보내려면 scope 에 `manage_own_keeper` 가 있어야 한다.
- bearer 요청은 `Origin` 이 없어도 통과한다. 세션 쿠키 요청은 `Origin` 이 다르면 거절된다. 읽기는 `Origin` 이 없어도 되지만, 바꾸는 요청(POST 등)은 같은 `Origin` 과 `x-masc-csrf-token` 이 모두 있어야 한다(`lib/auth/authz_browser_request.ml` `unsafe_needs`). CSRF 가 없으면 403 이다(2026-12-04 격리 masc 0.83.28 에서 쟀다). `Host` 는 bind 주소나 `transport.http_base_url` 과 같아야 하고, 다르면 400 `request_authority_untrusted` 다(`lib/server/server_request_authority.mli`).

### 1.2 응답 모양이 정해지는 곳

- 서버:
  - AG-UI frame 은 단계 1 에서 ATD 생성 타입이 됐다(`lib/keeper_chat_wire/keeper_chat_wire.atd`). CUSTOM 이름 34개도 이 파일에 있다.
  - 나머지는 손으로 쓴 yojson encoder 다.
    - 기록 쪽: `lib/server/server_dashboard_http_keeper_chat_history.ml:98-114`
    - 기록 행: `Keeper_chat_projection.message_to_json`(`lib/keeper/keeper_chat_projection.ml:403`)
    - `KEEPER_ATTACHMENT` payload: `lib/server/server_keeper_chat_agui_projection.ml:220`
    - `KEEPER_TURN_FAILED` payload: 같은 파일 `:604`
    - 첨부 meta: `Attachment_store.meta_to_wire_json`(`lib/attachment_store/attachment_store.ml:866`)
    - Keeper 목록 행: `lib/keeper/keeper_tool_surface_ops.ml:431`
  - `chat/stream` 요청 본문은 손으로 쓴 parser 가 읽는다(`server_routes_http_keeper_stream.ml:324`).
- Dashboard: `dashboard/src/workspaces/keepers/chat-history-api.ts`, `dashboard/src/api/schemas/keeper-chat-history.ts`(손으로 쓴 valibot).
- TUI: `lib/masc_tui/protocol/wire_fleet.ml:2747`(요청), `:3314`(기록 쪽), `:3651`(CUSTOM), `:4030`(스트림 조각). 손으로 쓴 decoder 다.
- `/api/v1/openapi.json`(`lib/server/server_routes_http_routes_frontend.ml:91`)에는 대화·첨부 길이 없다.

### 1.3 화면 성능

- Dashboard 대화는 가상화 없이 마지막 120~1000행을 그린다(`dashboard/src/workspaces/keepers/keeper-chat-tab.ts:158-159`, `:2462`). 이전 기록은 40행씩 버튼으로 더 읽는다.
- markdown 은 `marked` 와 DOMPurify 로 그리고, 결과를 256개 LRU 로 캐시한다.
- 대화 화면과 대화 스트림의 성능 시험은 없다.

### 1.4 진행 중인 답을 그리는 규칙

좌표는 2026-12-03 `b1c54de7` 에서 읽었다.

- TUI 와 Dashboard 는 frame 을 그릴 것으로 바꾸는 규칙을 각자 손으로 쓴다.
  - TUI: `lib/masc_tui/store/fleet_store.ml`. Keeper 마다 진행 중 버퍼 하나를 둔다.
  - Dashboard: `dashboard/src/workspaces/keepers/keeper-chat-tab.ts:1111-1689`(`createAssistantStreamCallbacks`). 보낸 메시지마다 assistant 항목 하나를 둔다.
- 두 클라이언트 모두 글을 `messageId` 로 묶지 않는다. text·thinking 을 하나씩 두고 이어 붙인다. `TEXT_MESSAGE_START`·`TEXT_MESSAGE_END` 와 `REASONING_*` 경계 frame 은 그리는 데 쓰지 않는다(`wire_fleet.ml:4048-4054`).
- 받을 bytes 는 `metadata.masc` 의 response owner(`content_generation`, `stream_scope`)로 고른다. 지나간 owner 의 bytes 는 버린다(`fleet_store.ml:1640-1647`). owner 필드는 단계 1 에서 타입이 됐다(`keeper_chat_wire.atd` `response_identity`).
- CUSTOM 여럿이 그려지는 모양을 바꾼다. 무시하면 다르게 그려진다. 예:
  - `KEEPER_STREAM_MESSAGE_START`: 새 owner 를 받아들인다.
  - `KEEPER_RUNTIME_ATTEMPT_STARTED`: 재시도할 때 text·thinking 을 비운다.
  - `KEEPER_REPLY_DETAILS`: text 를 reply 전체로 바꾼다(`fleet_store.ml:2396-2418`).
  - `KEEPER_TOOL_CALL_ARGS_REPLACED`: 도구 인자 글 전체를 바꾼다.
  - 이것들을 무시하는 앱은 실패한 시도의 글을 답에 섞어 그린다.
- TUI 가 `value` 를 읽는 CUSTOM 은 20개다(`wire_fleet.ml:3651-4005`). `KEEPER_TURN_STARTED`·`KEEPER_EXTERNAL_EFFECT_COMPLETED` 는 이름만 본다.
- `KEEPER_TURN_FAILED` 는 둘 다 그리지 않는다(`wire_fleet.ml:3660`, `schemas/sse.ts`). 턴이 아니라 run 이 `RUN_FINISHED`·`RUN_ERROR` 로 끝나기 때문이다.
- 진행 중 항목은 기록 쪽 행이 받아 간다. 기록 행 provenance 의 operation id(또는 `KEEPER_CHAT_BATCH_BOUND` 의 id)에 terminal result 가 있으면 진행 중 항목을 숨긴다. TUI 는 `chat_transcript.ml:1288-1301`, Dashboard 는 `chat-blocks.ts:1017-1024` 에서 한다.
- 두 클라이언트는 19곳에서 다르게 그린다. 예:
  - `KEEPER_TURN_STARTED` 때 TUI 만 text 를 비운다.
  - 같은 도구의 `TOOL_CALL_START` 가 다시 오면 TUI 는 새 행을 만들고, Dashboard 는 그 행을 고친다.
  - 끝날 때 열린 도구를 TUI 는 「결과 미확인」으로, Dashboard 는 completed·interrupted 로 보인다.
  - 취소된 run 을 TUI 는 오류로 보이지 않고, Dashboard 는 실패로 보인다.

## 2. 제안

### D1. 첫 버전이 쓰는 모양을 ATD 파일 하나에 적는다

`lib/keeper_chat_wire/keeper_chat_wire.atd` 에 다음만 둔다.

- Keeper 목록 행: `detailed=false` 의 6 필드다(§1.1).
- Keeper 목록 바깥 모양: `count`, `keepers`, `items`, `total`, `limit`, `truncated`, 이름으로 거른 목록이면 `name` 이다(`keeper_tool_surface.ml:115-134`).
  - `items` 에는 행이 두 종류다. 읽은 행과, 설정을 읽지 못해 `effective_meta_error` 를 가진 행이다. 두 종류에 tag 가 없어서 앱은 그 key 가 있는지로 decoder 를 고른다. wire 를 바꾸지 않으므로 이 판정은 남는다.
- 기록 쪽과 행. 행의 `role` 은 서버의 닫힌 집합(`user`, `assistant`, `system`, `tool`, `request_failure`, `keeper_chat_types.ml:36-41`)이므로 문자열이 아니라 enum 으로 둔다.
- operation 조회(`GET /api/v1/keepers/:k/chat/operations/:id`)의 오류 봉투: `schema` 가 `masc.keeper_chat_operation.error.v1` 이고, `error`, `message`, `incident_id` 와, 없는 operation 이면 `absent_operation`(`keeper_name`, `operation_id`)을 가진다(`keeper_chat_operation_read.ml:7-16`).
  - 서버는 operation 이 없을 때와, 그 operation 을 맡은 쪽이 켜지거나 꺼지는 중일 때 모두 404 를 준다. TUI 는 `confirms_absence`(`keeper_chat_operation_read.ml:32-41`, `wire_fleet.ml:3387`)로 둘을 가른다. 봉투가 이 Keeper 와 이 operation 을 가리킬 때만 없는 것으로 본다.
  - 단계 3a 의 macOS 앱은 이 규칙을 손으로 옮겨 쓴다. 봉투에 타입이 생기면 그 사본을 지운다.
- `chat/stream` 요청 본문. `admission_intent` 를 포함한다.
- AG-UI frame. type-field variant 이고, 이벤트 종류마다 그 종류의 필드만 가진다.
- TUI 규칙(§1.4)이 `value` 를 읽는 CUSTOM payload. `KEEPER_TOOL_CALL_ARGS_REPLACED` 는 단계 1 에서 타입이 됐고, 단계 2 는 나머지 19개를 더한다.
  - 글: `KEEPER_STREAM_MESSAGE_START`, `KEEPER_STREAM_MESSAGE_STOP`, `KEEPER_MODEL_CONTENT_ACTIVITY`, `KEEPER_THINKING_SNAPSHOT`, `KEEPER_REPLY_DETAILS`.
  - 시도: `KEEPER_RUNTIME_ATTEMPT_STARTED`, `KEEPER_PROVIDER_RETRY`, `KEEPER_CONTINUATION_CHECKPOINT`, `KEEPER_STREAM_PROTOCOL_ERROR`.
  - 도구: `KEEPER_TOOL_CALL_ADMITTED`, `KEEPER_TOOL_APPROVAL_REQUESTED`, `KEEPER_TOOL_APPROVAL_SETTLED`, `KEEPER_TOOL_RESULT_READY`, `KEEPER_NATIVE_TOOL_START`, `KEEPER_NATIVE_TOOL_END`, `KEEPER_NATIVE_TOOL_PROGRESS`.
  - 기록과 미디어: `KEEPER_CHAT_BATCH_BOUND`, `KEEPER_ATTACHMENT`, `KEEPER_MEDIA_DELTA`.
  - 서버는 이 payload 를 `lib/server/server_keeper_chat_agui_projection.ml:293-583` 에서 만든다.
  - TUI 는 몇 필드를 camel·snake 두 이름으로 읽는다. 예: `executionId`·`execution_id`, `isError`·`is_error`(`wire_fleet.ml:3700-3711`). ATD 에는 서버 encoder 가 쓰는 이름 하나만 적는다.
  - 나머지 CUSTOM 은 열린 variant 로 받는다(D2). `KEEPER_TURN_FAILED` 는 그리지 않으므로 타입을 만들지 않는다(§1.4).
  - 수락은 따로 frame 이 아니다. `RUN_STARTED` 의 `metadata.masc` 이고, 단계 1 에서 타입이 됐다.
- 첨부 meta.

서버는 이 파일에서 atdgen 이 만든 타입으로 쓴다.

- 위 encoder 들의 손 yojson 은 지운다.
- `Ag_ui.event` 는 단계 1 에서 생성된 sum type 이 됐다. 종류마다 필요한 필드가 타입으로 강제되어, `delta` 없는 `TEXT_MESSAGE_CONTENT` 는 만들 수 없다.
- wire 는 바뀌지 않는다. 표현을 바꾸기 전에 지금 encoder 가 내는 JSON 을 fixture 로 먼저 남긴다. 표현을 바꾸는 층은 그 fixture 가 그대로인지로 옛 encoder 와 새 encoder 를 비교한다.
  - 옛 encoder 를 남겨 두고 나란히 비교하지 않는다. 그러려면 새 frame 을 옛 record 로 바꾸는 이전용 코드가 생기고, 다음 층에서 바로 지워야 한다.
  - 비교 단위는 JSON 값이다. 객체 key 순서는 보지 않고, 수는 수로 비교한다. 빠진 option 은 key 가 없는 것으로 본다. 바이트는 지금처럼 transport 의 정규 JSON encoder(`Sse_wire.format_event_yojson`)가 쓴다.
  - 비교할 값은 표본이 아니라 만드는 곳 목록에서 뽑는다. 먼저 이벤트를 만드는 곳을 모두 frame 종류별 생성 함수로 옮긴다. 그러면 이벤트는 frame 종류마다 하나인 생성 함수로만 만들어진다. fixture 는 생성 함수마다 만드는 곳에서 나오는 option 조합을 모두 넣는다. 만드는 곳이 새로 생겨도 생성 함수를 거치므로 새 모양이 나오지 않는다. 만드는 곳 목록은 PR 본문에 둔다.
- 같은 fixture(`apps/fixtures/keeper_chat/`)를 각 언어의 생성 decoder 가 읽는지도 본다. 표현을 바꾼 뒤에는 이 protocol 경계 시험만 남는다.

단계 1 은 이 가운데 AG-UI frame 만 옮긴다. 나머지 모양은 단계 2 다(§4).

Dashboard·TUI 를 생성 타입으로 옮기는 일은 이 RFC 밖이다(§3).

### D2. Swift·Kotlin 타입은 `tools/atd-native-gen/` 이 만든다

2026-11-28 실험(ATD 4.2.0):

| 도구 | type-field variant 를 어떻게 적나 | AG-UI wire 와 같나 |
|---|---|---|
| atdgen + `Type_field` adapter (OCaml) | `{"type":"RUN_STARTED","threadId":…}` | 같다 |
| `atdcat -jsonschema` | `["RUN_STARTED", {…}]` 배열(`prefixItems`) | 다르다 |
| `atdts` | `['RUN_STARTED', …]` 배열을 읽고 쓴다 | 다르다 |

- adapter 는 OCaml 전용이다. `atd` 의 JSON annotation 이 아는 adapter 는 `adapter.ocaml` 과 `adapter.java` 뿐이다(`atd/json.ml`).
- 그래서 JSON Schema 를 거치는 기성 생성기는 실제 wire 와 다른 타입을 만든다. AG-UI 는 바깥 규격이라 wire 를 배열 모양으로 바꿀 수 없다.

`tools/atd-native-gen/` 은 OCaml `atd` 라이브러리로 `.atd` AST 를 읽어 Swift·Kotlin 을 낸다.

- 다루는 범위: record, option, nullable, list, enum, `<json name>`, type-field variant.
  - `x : t nullable` 은 키를 유지하고 값 또는 JSON `null` 을 쓴다. `?x : t option` 은 값이 없으면 키를 생략한다. 리스트 요소도 `nullable` 일 수 있다.
  - Swift 는 SSE payload 를 `Frame.decode(Data)` 로 읽는다. 앱은 공개 `WireValue` 의 `init(wire:)` 로 `CUSTOM` 의 `value` 를 생성 타입으로 읽고, 생성 record 의 초기화 함수와 `encode()` 로 JSON 요청을 만든다. 열린 JSON 값은 숫자 원문과 객체 멤버 순서를 보존한다.
  - Kotlin 은 tagged sum 을 `sealed interface` 로 만들고 `KSerializer` 로 읽고 쓴다. 알려진 경우에는 `"type"` 과 `@Serializable` record 의 필드를 한 JSON 객체에 쓴다. 열린 variant 의 `Unrecognized(name, raw)` 는 받은 JSON 값을 그대로 쓴다.
  - Linux 앱은 이 생성기를 쓰지 않는다. 서버와 같은 atdgen OCaml 타입으로 읽고 쓴다.
- 열린 variant: 앱은 서버보다 늦게 업데이트되므로, 모르는 이름을 받아도 decode 가 실패하면 안 된다.
  - type-field variant 에 생성기 전용 annotation `<native open>` 을 붙이면, 생성기가 `unrecognized(name, raw)` 경우를 더한다. 앱은 이 경우를 기본값으로 바꾸지 않고 「이 앱이 모르는 이벤트」로 보인다.
  - ATD 의 `<json open_enum>` 은 payload 없는 enum 에만 쓸 수 있어 이 자리에 맞지 않는다.
  - atdgen 은 모르는 annotation 절을 무시한다. ATD 4.2.0 에서 `<native open>` 을 붙인 파일로 `atdgen -t`·`-j` 가 그대로 통과했다. 서버는 이 variant 를 쓰기만 하므로 OCaml 쪽 동작은 바뀌지 않는다.
- 그 밖의 annotation 은 생성을 거절한다. 다른 adapter, 다른 field name 의 `Type_field.Param` 이 여기에 든다. 모르는 모양을 비슷한 모양으로 바꿔 내지 않는다.
- 생성물은 `apps/apple/MascWire/Generated/`, `apps/android/wire/src/main/kotlin/masc/wire/generated/` 에 커밋한다. Swift·Kotlin 은 dune 이 빌드하지 않기 때문이다.
- 어긋남 검사는 dune rule 로 둔다. 생성기를 돌린 결과를 커밋본과 `diff` 하는 rule 을 `@check` alias 에 붙인다. 그러면 지금 도는 `type-check` 가 이 검사를 같이 한다. 응답 정의만 바꾸고 생성물을 다시 만들지 않으면 `type-check` 가 실패한다.

### D3. 앱은 자격 하나와 `chat/stream` 하나로 대화한다

- 처음 실행할 때 사람이 서버 URL 과 자격을 넣는다. 자격은 둘 중 하나다.
  - **이 컴퓨터의 masc 작업 폴더.** 앱은 `<작업 폴더>/.masc/auth/local-operator.key` 로 `POST /api/v1/auth/local-login` 을 불러 세션 쿠키(`__Host-masc_session`)와 `csrf_token` 을 받는다.
    - 요청마다 쿠키와 `Origin` 을 보내고, 바꾸는 요청에는 `x-masc-csrf-token` 도 보낸다.
    - TUI 와 같은 길이다(`lib/masc_tui/app/local_operator_login.ml` `try_local_login_refresh`, `lib/masc_tui/net/http_client.ml`). CSRF 값은 TUI 처럼 계산하지 않고 local-login 응답의 `csrf_token` 을 쓴다(`lib/auth/login_routes.ml`).
    - local-login 은 loopback 연결만 받는다(`lib/auth/login_routes.ml` `local_request`). 앱은 주소가 loopback 이 아니면 키를 보내지 않는다.
    - 세션은 메모리에만 둔다. 401 이면 한 번 다시 로그인한다.
  - **토큰(bearer).** 운영자 Keeper 대화에는 쓸 수 없다(§1.1). 사람 Keeper 와 이 컴퓨터 밖의 클라이언트는 §5 Q6 이다.
- 2026-12-04 Linux 앱이 작업 폴더 자격으로 옮겼다. Apple·Android 앱은 아직 토큰을 쓴다(§5 Q6).
- 토큰은 Keychain(Apple)과 Keystore 키로 암호화한 DataStore(Android)에 둔다. Linux 앱은 주소와 자격을 0600 `connection.json` 에 같이 둔다.
- 보내기와 스트림은 `POST chat/stream` 하나다.
- 앱은 CanAdmin 이 필요한 길을 쓰지 않는다. 작업 폴더 자격의 세션은 Admin 권한을 갖지만, 앱이 쓰는 길은 그대로다.
- 첫 버전이 실시간으로 받는 턴은 앱이 보낸 턴뿐이다. TUI·Dashboard 가 시작한 턴은 대화를 열 때와 앱이 앞으로 돌아올 때 기록 쪽을 다시 읽어 보인다. 다른 곳에서 턴이 도는지는 `Query.keeperTurns` 로 안다. 그런 턴을 실시간으로 따라가는 일은 §5 Q4 다.

#### 이어 받기

서버가 지키는 사실:

- 같은 `request_id` 로 다시 POST 하면, 서버는 그 operation 을 알 때만 journal 을 `since_seq` 의 이벤트부터(포함) 다시 보낸다(`server_routes_http_keeper_stream.ml:3834-3851`, `acceptance.existing`). 새 턴은 시작하지 않는다.
- 서버가 모르는 operation 이면 `since_seq` 를 무시하고 처음 제출로 받는다.
- 다시 보낸 본문의 admission 이 처음과 다르면 `Idempotency_conflict` 로 거절한다(`lib/keeper_chat_operations/keeper_chat_operation_store.ml:1572-1577`, `admission_digest`).
- journal 은 운영자 보존 일수(`[maintenance] jsonl_retention_days`, `Env_config_runtime_services.Maintenance.jsonl_retention_days`)가 지나면 서버가 시작할 때 지운다.
- journal 쓰기가 실패한 이벤트는 실시간으로만 나가고, 더 높은 seq 뒤에 올 수 있다(`live_event_is_new` 위 주석).

그래서 앱은 다음과 같이 한다.

- 보낼 때 operation 하나를 디스크에 먼저 적는다. 적는 것은 Keeper 이름, `request_id`, 보낸 본문 원문, 받은 frame 위치 집합이다. 수락 frame 을 받으면 그 사실도 적는다. 턴이 끝난 frame(`RUN_FINISHED`·`RUN_ERROR`)을 받으면 지운다.
- 중복은 위치 순서가 아니라 위치 집합으로 거른다. 위 다섯째 사실 때문이다. frame 위치는 (seq, 순번)이고 SSE `id:` 는 `<seq>:<순번>` 이다(RFC-agui-1-0-conformance D2).

| 상황 | 하는 일 |
|---|---|
| 스트림만 끊김, 앱은 살아 있음 | 저장한 본문 원문을 그대로, `since_seq` = 받은 가장 큰 위치의 seq 로 다시 POST |
| 앱이 뒤로 갔다 돌아옴 | 위와 같다 |
| 앱이 종료된 뒤 다시 켬, 수락 frame 을 받았던 operation | 먼저 `GET …/:k/chat/operations/:id` 로 서버가 아는지 본다. 알면 위와 같이 다시 POST 한다 |
| 그 조회가 `Unknown_operation` | 다시 POST 하지 않는다. 다시 보내면 새 턴이 되어 같은 말을 두 번 보내게 된다. 기록 쪽을 다시 읽고, 「보낸 것으로 확인되지 않음」을 그 메시지에 보인다 |
| 앱이 종료된 뒤 다시 켬, 수락 frame 을 못 받은 operation | 위 조회로 정한다. 알면 다시 POST 하고, 모르면 「보내지 않음」으로 보이고 사람이 다시 보내게 둔다 |
| 다시 POST 했는데 재생이 비고 스트림이 닫힘 | journal 이 이미 지워졌을 수 있다. 기록 쪽을 다시 읽고 message id 로 화면과 맞춘다 |
| `Idempotency_conflict` | 원문을 그대로 보내므로 나오면 앱 버그다. 오류로 보이고 다시 시도하지 않는다 |
| 401(자격 거절) | 작업 폴더 자격이면 한 번 다시 로그인한다. 첫 POST 가 수락 전에 401 로 끝났으면 같은 요청 ID 로 보낸다. 그 외에는 operation 조회부터 한다. 재로그인 뒤에도 401 이거나 토큰 자격이면 입력 화면으로 간다 |
- Android 에뮬레이터는 `adb reverse tcp:8935 tcp:8935` 로 `127.0.0.1:8935` 에 붙는다. `10.0.2.2` 로 붙으면 `Host` 가 bind 주소와 달라 400 이다.

### D4. 성능은 고정 입력으로 재고, 값은 PR 본문에 남긴다

- 입력: 측정 target 안의 가짜 서버가 fixture 를 정해진 속도로 낸다.
  - 기록: 1만 행
  - 스트림: delta 초당 50개, 긴 답 하나
  - 이미지 행: 20개
- 재는 것:

  | 무엇 | Apple | Android |
  |---|---|---|
  | 첫 화면까지 | `XCTApplicationLaunchMetric` | Macrobenchmark `StartupTimingMetric` |
  | 스크롤 끊김 | `XCTOSSignpostMetric` scroll | `FrameTimingMetric` |
  | frame 을 받고 글이 보이기까지 | signpost 구간 | trace section |

- 측정은 손으로 돌리는 target 이다(`xcodebuild test -only-testing:MascPerf`, `gradle :macrobenchmark:connectedCheck`). 통과·실패를 숫자로 가르는 검사로 만들지 않는다.
  - 헌장 `build_and_ci` 는 기능 고장과 이어지지 않는 숫자 검사를 만들지 않게 한다. PR 마다 도는 검사를 운영자 요청 없이 늘리지도 못하게 한다.
  - 같은 헌장 규칙과 `docs/guides/WORKSPACE-STORAGE.md` 에 따라, 측정값은 저장소에 커밋하지 않고 그 앱 PR 본문에 남긴다. 조건(기기, OS, fixture, 빌드 설정)을 같이 적는다.
- 비교 기준으로 같은 fixture 를 Dashboard 에서 Playwright 로 한 번 잰다. 「Dashboard 보다 얼마나 빠른가」를 같은 입력으로 말하기 위해서다.
- 시뮬레이터·에뮬레이터 값은 실기기 값이 아니다. 첫 버전 값은 이 Mac 에서 앞 PR 과 비교하는 데만 쓴다. 실기기 값은 실기기 배포 RFC 에서 다시 잰다.

### D5. 앱 화면 규칙

- 앱을 열면 마지막 Keeper 목록과 Keeper 별 마지막 기록 쪽을 디스크 캐시에서 먼저 그린다. 서버 응답이 오면 바꾼다.
- 대화 목록은 stable id 를 가진 lazy 목록(`LazyVStack`, `LazyColumn` + key)으로 그린다.
- markdown 은 끝난 메시지만 main thread 밖에서 한 번 바꾼다. 스트리밍 중인 메시지는 delta 를 화면 한 frame 에 한 번 모아 붙인다. token 마다 layout 을 다시 하지 않는다.
- 이미지는 보일 크기 × 화면 배율에 맞는 `max_px` 파생본을 받는다. ETag 로 캐시한다.
- SSE 는 앱이 앞에 있고 턴이 도는 동안만 연다. 뒤로 가면 닫고, 돌아오면 `since_seq` 로 이어 받는다. 주기적으로 묻지(polling) 않는다.
- 진행 중인 답은 TUI 규칙(`fleet_store.ml`)대로 그린다. TUI 는 앱과 같은 길로 이어 받는다. frame 위치로 거르고, 끊기면 `since_seq` 로 다시 POST 한다(D3).
  - owner 를 고르는 일, 재시도 때 비우는 일, `KEEPER_REPLY_DETAILS` 로 바꾸는 일, 도구 키(scope·block occurrence), 끝날 때 열린 도구를 「결과 미확인」으로 보이는 일, 기록 행으로 넘기는 일을 모두 따른다.
  - Dashboard 와 다르게 그리는 곳은 앱 PR 본문에 적는다. 둘을 맞추는 일은 이 RFC 밖이다(§3).

### D6. Linux 앱은 `lablgtk3` 와 Eio 로 만들고, GTK 는 main domain 에서만 부른다

2026-12-02~03 에 저장소 밖 Docker container 에서 확인했다. 환경은 Ubuntu 24.04, Xvfb, `masc.opam.locked` 의 버전(OCaml 5.5.2, dune 3.24.1, Eio 1.3, atdgen 4.2.0)이다.

| 확인 | 결과 |
|---|---|
| `lablgtk3` 빌드 | opam 에 공개된 `lablgtk3`(3.1.4~3.1.5-1)는 모두 `dune < 3.24` 를 요구한다. PR garrigue/lablgtk#195 head `e0cd3a72` 를 path pin 하면 빌드된다. 그 PR 의 opam 파일에서 `{ dev }` 의존 두 줄(`camlp5`, `ocamlfind`)을 지워야 한다. |
| 긴 목록 | `GtkTreeView` 10,000행, 실행마다 12/12 끝 행이 보였다. 끝으로 점프 4.5 ms(애니메이션 끔, 켜면 207.9 ms), 실행에서 첫 draw 까지 177~245 ms(중앙값). |
| frame 전달 | Eio worker domain 이 `Mutex` + `Queue` 에 넣고 main domain 이 비운다. pipe 한 바이트 + `GMain.Io`, `GMain.Idle.add`, 16 ms `GMain.Timeout` 세 방식 모두 10,000/10,000, 순서·중복·누락 0. 초당 50개일 때 지연은 pipe 방식이 p50 0.10 ms, p99 10.4 ms. |
| fixture 읽기 | 서버와 같은 atdgen 생성 타입으로 `agui_frames.json` 60/60, `agui_frames.sse` 60/60, 잘못된 frame 4/4 거부. |
| 오래 돌리기 | `GMain.main` 으로 1,608회(pipe 804, idle 804) 돌려 멈춤 0. 이 조건의 멈춤 비율 95% 상한은 회당 0.19%. frame 사이 최대 간격 230.7 ms. 그동안 이 Mac 의 1분 부하 평균은 18~279 였다. |
| 직접 짠 loop | `Glib.Main.wrap_poll_func` 를 부르지 않은 loop 는 멈춘다. 재현했고 backtrace 를 잡았다. |

- 처음 62회 가운데 2회가 30초 넘게 멈췄다. 둘 다 같은 container 안에서 `apt-get install` 이 도는 동안이었다. 그 묶음은 `docker exec` 시작이 84~145초 늦었고, 실행 시간도 보통 20초 대신 57~80초였다.
  - 두 회는 모양이 달랐다. 한 회는 worker 가 Eio backend 를 정하기도 전에 45초 동안 frame 0개였다. 다른 한 회는 frame 943개를 넘긴 뒤 32.5초 동안 끊겼다.
  - 2026-12-03 apt 를 같이 돌려 12회씩 두 묶음을 다시 돌렸고, 멈춤은 0이었다. 둘째 묶음은 dpkg 가 실행마다 20초 중 17.5초(약 87%) 돌았다. frame 사이 최대 간격만 64.8~86.5 ms 로 늘었다(첫 묶음 29.1~51.4 ms).
  - 그래서 dpkg 하나로는 멈추지 않는다고 본다(신뢰도 Medium, 근거는 주로 1,608회). 멈춘 묶음에서만 보인 차이는 Docker VM 이 밀린 상태(`docker exec` 시작 84~145초 지연)다. 이 상태와 멈춤의 관계는 시험하지 않았다. 공용 Mac 에 일부러 부하를 거는 일이라서다.
- 앱은 다음을 지킨다.
  1. main loop 는 `GMain.main` 으로만 돌린다. 직접 짜면 먼저 `Glib.Main.wrap_poll_func` 를 부른다. main domain 에서 runtime lock 을 쥔 채 막히는 C 호출을 하지 않는다.
  2. GTK 호출과 `lablgtk3` 값은 main domain 에만 둔다. Eio worker 는 frame 을 잠긴 queue 에 넣고, pipe 한 바이트나 `GMain.Idle.add` 로 main 을 깨운다.
  3. 앱 안에 멈춤 감지를 둔다. main loop 가 정한 시간 넘게 돌지 않으면 기록한다.
- `lablgtk3` 는 PR #195 를 고정한 fork 로 들고 간다. upstream 은 2024-06-10 뒤 커밋이 없다.
- 화면은 `GtkTreeView`·`GtkTextView` 로 만든다. `lablgtk3` 에는 `GtkListBox`, `HeaderBar`, `Popover`, `FlowBox` 바인딩이 없다. 행마다 widget 을 두는 말풍선이 필요하면 C stub 을 직접 쓴다.
- `apps/linux/` 는 opam package `masc-desktop` 로 따로 둔다. 이 package 만 `cairo2`, `conf-gtk3`, `lablgtk3`, `eio_linux`, `uring` 을 요구한다. 다른 빌드와 CI 는 GTK 를 요구하지 않는다.
- 대화 로직은 GTK 없는 OCaml library 로 둔다. `chat/stream` 보내기, SSE 읽기, 이어 받기(D3)를 담고, 서버와 같은 생성 타입을 쓴다.
  - 진행 중인 답은 TUI 규칙을 따른다(D5). Swift 앱은 그 규칙을 옮겨 쓰지만, Linux 앱은 같은 언어다. 그래서 TUI 의 buffer reducer(`fleet_store.ml`)를 TUI 밖 library 로 빼서 부를 수 있는지 첫 층에서 본다. 빼지 못하면 옮겨 쓰고, 같은 응답 fixture(`agui_responses/*.sse`)로 시험한다.

장점과 단점:

- 장점: 서버와 같은 OCaml 생성 타입을 써서 세 번째 생성기가 필요 없다. TUI 규칙 코드를 그대로 부를 여지가 있다. 위 측정에서 목록, 전달, 읽기 모두 앱에 충분했다.
- 단점:
  - GTK 본가는 GTK4 로 옮겨 갔고, GTK3 는 유지보수만 받는다. opam 에 GTK4 바인딩은 없다.
  - 유지보수자가 없는 바인딩의 fork 를 이 저장소가 진다.
  - 위젯 바인딩이 모자라 화면 모양이 macOS·Android 앱과 다르다.
  - OCaml 5 runtime lock 때문에, main domain 이 lock 을 쥔 채 막히면 창 전체가 멈춘다. 규칙 1 과 멈춤 감지로 막는다.
- 확인하지 않은 것:
  - 배포 package(deb, flatpak, 시스템 GTK 3.24 를 쓰는 AppImage).
  - 창을 20초보다 오래 띄운 세션.
  - 실제 네트워크 SSE.
  - 부하 평균 200 이 넘게 이어지는 상태.

## 3. 하지 않는 것

- 기기 안에서 서버 돌리기. iOS 는 Docker·Apple Container·VM 을 돌리지 못한다.
- 푸시 알림. APNs·FCM 발신자는 `Server_observation_input.subscribe` 에 붙일 수 있어 보이지만, 다음 RFC 에서 다룬다.
- 기기 페어링(QR, 범위를 좁힌 token, 갱신).
- 게시판, 리뷰, 서버 관리 화면.
- macOS 앱이 서버를 품는 일(시작·업데이트·메뉴 막대). 2026-12-02 운영자가 바란다고 했다. macOS 대화 앱(§4 단계 3) 다음에 새 RFC 로 다룬다. 서버 시작 시간은 #55235 에서 다룬다.
- macOS 시스템 통합: 알림 센터, 메뉴 막대, 단축어(App Intents), Spotlight, 공유. 2026-11-28 운영자가 바란다고 했다. 첫 버전 대화 화면이 자리 잡은 뒤 다음 RFC 에서 다룬다.
- 실기기 설치와 TestFlight. 이 Mac 에는 코드 서명 인증서가 없다.
- Dashboard·TUI 를 생성 타입으로 옮기기. D1·D2 가 자리 잡은 뒤 따로 한다.
- TUI 와 Dashboard 가 진행 중인 답을 다르게 그리는 19곳을 맞추기(§1.4). 2026-12-03 운영자가 다른 RFC 로 미뤘다. 후보는 둘이다.
  - 규칙 하나와 공용 fixture(frame 을 넣으면 그릴 항목이 나오는 쌍)를 두고, 모든 클라이언트가 그 fixture 를 통과한다.
  - 서버가 그릴 상태를 타입 있는 stream 으로 보낸다.

## 4. 단계

헌장 `execution_protocol` 대로 native stack 으로 쌓는다.

- 단계마다 main 위의 새 스택으로 시작한다. 앞 단계 스택이 main 에 들어간 뒤에 연다.
- 각 스택은 맨 위 PR 로 한 번에 병합한다. 단계 1 은 이 RFC 가 맨 아래 층이다.
- 2026-11-28 운영자가 단계 1 을 AG-UI frame 과 생성기로 닫고, 나머지 응답 모양을 단계 2 로 나누기로 했다. 아래 층을 고칠 때마다 위 층을 다시 쌓는 일을 줄이기 위해서다.

1. **AG-UI frame 과 생성기**
   - 층 1-a: ATD 파일과 atdgen rule. 서버 encoder 는 아직 그대로 둔다.
   - 층 1-b: frame 종류마다 타입 있는 생성 함수를 두고, 이벤트를 만드는 곳을 모두 옮긴다. `make_event` 는 공개 interface 에서 뺀다. 표현과 encoder 는 그대로 둔다.
   - 층 1-c: 지금 encoder 로 fixture(`apps/fixtures/keeper_chat/*.json`, `*.sse`)를 만들고, 서버 출력이 fixture 와 같은 JSON 값인지 보는 테스트를 둔다.
   - 층 1-d: 서버 표현을 생성 타입으로 바꾸고 손으로 쓴 encoder 를 지운다. 1-c 의 fixture 는 그대로여야 한다.
   - 층 1-e: `tools/atd-native-gen/` 의 Swift 출력, `apps/apple/MascWire` 생성물, `@check` 어긋남 rule.
   - 층 1-f: Kotlin 출력. inherit 으로만 쓰이는 record 는 쓰지 않는다.
   - 층 1-g: `apps/android/wire` 생성물과 어긋남 rule.
   - 확인: 대상별 `dune build --root .`, fixture 비교 테스트, 생성기 거절 테스트(모르는 annotation, 두 언어가 담지 못하는 이름), Swift·Kotlin 생성물의 fixture decode(로컬 `swift test`·`gradle :wire:test`), 기존 Dashboard·TUI 테스트 통과.
2. **나머지 응답 모양**
   - 대상: 기록 쪽과 행(`role` enum 포함), `chat/stream` 요청 본문, 첨부 meta, TUI 규칙이 읽는 CUSTOM payload 19개(D1), Keeper 목록 행(`detailed=false`)과 바깥 모양, operation 조회의 오류 봉투.
   - 모양마다 단계 1 과 같은 순서로 간다. 지금 출력을 fixture 로 남기고, 서버 표현을 생성 타입으로 바꾸고, 생성물을 다시 만든다.
   - 기록 행은 최상위 field 가 22개다(기록 쪽은 `stream_contract` 를 뺀다). `blocks`·`surface`·`speaker`·`audio`·`approval_lifecycle` 은 각자 encoder 가 있다. 앱이 그리지 않는 하위 값은 ATD 에서 `json` 으로 두고, 그 값을 만드는 모듈이 계속 쓴다. Dashboard·TUI 가 읽는 바이트는 바뀌지 않는다.
   - 요청 본문: 서버 parser 는 모양을 읽은 뒤 trim, 빈 값, 연결 문맥 조건을 본다. 생성 reader 는 모양만 읽고, 그 뒤 검사는 그대로 둔다. 거절 문구가 바뀌는지는 fixture 로 본다.
   - 층 2-0: 이 RFC 를 2026-12-02 결정과 지금 코드에 맞춘다.
   - 층 2-a: 생성기 쓰기. `nullable`, Swift 쓰기 경로, Kotlin tagged sum 의 `KSerializer`, Swift 생성 decoder 공개.
   - 층 2-b: ATD 모양과, 지금 encoder 로 만든 fixture.
   - 층 2-c: 서버 encoder 와 요청 parser 를 생성 타입으로 바꾼다. 2-b 의 fixture 는 그대로여야 한다.
   - 층 2-d: Swift·Kotlin 생성물과 fixture decode 시험.
   - 확인: 단계 1 과 같다.
3. **macOS 앱 v1**
   - 확인: `swift test`, `xcodebuild test`(macOS), fixture decode, D4 측정.
   - 실서버 확인: 로컬 서버에 Worker token 으로 붙어 보내기, 스트리밍, 끊긴 뒤 이어 받기, 이미지.
   - 이 단계 다음에 macOS 앱이 서버를 품는 RFC 를 따로 연다(§3).
4. **iOS 앱 v1**
   - 단계 3 의 SwiftUI 코드에 iOS target 을 더한다.
   - 확인: iOS 26.5 시뮬레이터에서 `xcodebuild test`, D4 측정, 같은 실서버 확인.
5. **Linux 앱 v1 (OCaml + GTK3)**
   - 저장소 밖 확인은 끝났다(D6).
   - 층 5-a: `masc-desktop` opam package, `lablgtk3` fork pin, lock 에 GTK 쪽 package 더하기.
   - 층 5-b: GTK 없는 대화 library. `chat/stream`, SSE, 이어 받기, 진행 중인 답(TUI reducer 를 빼서 부를 수 있는지 먼저 본다).
   - 층 5-c: GTK 화면. Keeper 목록, 기록 쪽, 보내기, 멈춤 감지.
   - 확인: 대상별 `dune build --root .`, fixture decode, 응답 fixture 시험, 직접 짠 loop 가 멈추는 대조 시험과 짧은 `GMain.main` 반복 시험, Xvfb 스크린샷, 같은 실서버 확인. CI 에서 돌릴지는 Q3 를 따른다.
6. **Android 앱 v1**
   - 확인: `gradle test`, 에뮬레이터 `connectedCheck`, D4 측정, 같은 실서버 확인.

앱 빌드·테스트를 CI 에서 돌릴지는 운영자가 정한다(§5 Q3). 정하기 전에는 앱 PR 본문에 로컬 결과를 남긴다.

## 5. 열린 질문

- **Q1. Keeper 목록 크기.** `detailed=true` 응답은 `masc_keeper_list` 도구 출력을 그대로 담는다(meta, 최근 턴, portrait).
  - 2026-12-02 답: 같은 route 가 `detailed=false` 로 6 필드 행을 준다(§1.1). 앱은 이 모양을 쓰고, 목록 projection 을 따로 두지 않는다.
- **Q2. 기록 쪽 응답 압축.** `json_value ~compress:true` 를 쓰는 route 가 있다. 기록 쪽도 쓰는지, 터널 너머에서 몇 바이트인지 잰다.
- **Q3. 앱 CI 작업.** 헌장은 PR 마다 도는 검사를 운영자 요청 없이 늘리지 않게 한다. 앱 빌드·테스트를 CI 에서 돌리려면 운영자가 정해야 한다.
  - 정한다면 `apps/apple/**` 는 macOS runner, `apps/android/**` 는 Ubuntu runner 에서 돈다. 각 작업은 그 경로가 바뀐 PR 에서만 돈다.
  - macOS runner 는 Linux runner 보다 비싸다.
  - 생성물 어긋남 검사는 이 질문과 상관없다. 이미 도는 `type-check` 안에서 돈다(D2).
- **Q4. 다른 곳에서 시작한 턴 따라가기.** Dashboard 는 observer 스트림(`/mcp?sse_kind=observer`, 다중 계정에서는 `/api/v1/auth/events`)으로 모든 대화 operation 의 AG-UI 이벤트를 받는다(`dashboard/src/core/observer.ts`). 앱이 이 스트림을 쓰면 TUI·Dashboard 가 시작한 턴도 실시간으로 보인다.
  - 대신 앱이 앞에 있는 동안 연결 하나를 늘 열어 둔다.
  - Worker token 으로 열리는지, 다시 붙을 때(`Last-Event-ID`, `observer_resync_required`) 무엇을 다시 읽어야 하는지 확인한 뒤 정한다.
- **Q5. AG-UI 1.0 과 얼마나 맞출지.** 2026-11-28 `docs.ag-ui.com/spec/1.0` 을 읽었다. 서버의 `Ag_ui.protocol_version` 은 `"0.1.0"` 이고 부르는 곳이 없다.
  - 1.0 의 HTTP SSE binding 에는 이어 받기가 없다. SSE `id:` 는 무시하라고 하고, 끊긴 스트림은 새 `runId` 로 다시 시작하게 한다(`spec/1.0/basic/transports/http-sse.md` 「No resumption」). masc 의 `id: <journal seq>` 와 `since_seq` 이어 받기(D3)는 이 binding 밖의 확장이다. 앱은 뒤로 갔다 돌아올 때 이 확장이 필요하다.
  - 1.0 schema 에서 생성한 SDK 는 TypeScript·Python·.NET 이다(`migrating-to-1-0.md`). Kotlin SDK 는 community 이고(`introduction.md`), Swift SDK 는 없다. 앱 쪽 타입은 D2 생성기가 계속 만든다.
  - 1.0 표준 이벤트와 뜻이 겹쳐 보이는 CUSTOM 이 있다. `KEEPER_THINKING_*` 와 `REASONING_*`, `KEEPER_TOOL_RESULT_READY` 와 `TOOL_CALL_RESULT`, `KEEPER_NATIVE_TOOL_*` 와 `ACTIVITY_*` 가 후보다. 뜻이 정확히 같은지는 아직 보지 않았다. 바꾸면 Dashboard·TUI 가 읽는 wire 가 바뀌므로 따로 정한다.
  - 2026-12-02 비교: 앱은 기록 쪽을 1.0 `MESSAGES_SNAPSHOT` 으로 받지 않고, 기록 행을 그대로 옮긴다.
    - masc 의 snapshot 은 행의 글만 담는다(`lib/server/server_keeper_chat_snapshot.ml:9-33`). 이미지, 첨부, `turn_ref`, 승인 상태가 없다. 1.0 메시지 모양은 이미지 ContentPart 를 담을 수 있지만 masc 가 채우지 않는다.
    - AG-UI 1.0 route 는 최근 100행만 보내고, 이전 기록 cursor 와 `since_seq` 이어 받기가 없다(`lib/server/server_routes_http_agui_run.ml:14`).
- **Q6. 이 컴퓨터 밖의 클라이언트와 사람 Keeper 의 자격.** 2026-12-03 부터 운영자 Keeper 대화는 PAT 가 아닌 Admin 세션만 열린다(§1.1). local-login 은 loopback 만 받으므로 iOS 앱과 다른 기계의 앱은 D3 의 작업 폴더 자격을 쓸 수 없다.
  - 후보(확인 필요): `POST /api/v1/auth/local-login-links` 의 한 번 쓰는 코드를 다른 기기가 세션으로 바꾸는 길, 사람 Keeper 와 `manage_own_keeper` scope PAT, 서버가 운영자 Keeper 에 PAT 를 받게 하는 서버 변경.
  - macOS 앱(3a·3c)은 서버와 같은 Mac 에서 돈다. 그래서 Linux 앱과 같은 길로 옮길 수 있지만, 아직 옮기지 않았다.
  - Q4 의 observer 스트림도 같은 자격 질문을 진다.
