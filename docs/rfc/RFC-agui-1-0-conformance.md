---
rfc: "agui-1-0-conformance"
title: "Keeper 대화 스트림을 AG-UI 1.0 에 맞추고 외부 AG-UI 클라이언트가 붙는 길을 연다"
status: Draft
created: 2026-11-28
updated: 2026-12-05
author: claude
related: []
---

# Keeper 대화 스트림을 AG-UI 1.0 에 맞추고 외부 AG-UI 클라이언트가 붙는 길을 연다

- 상태: 초안.
- 계기: 2026-11-28 운영자가 CopilotKit 같은 외부 AG-UI 클라이언트도 masc Keeper 와 대화할 수 있게 하기로 정했다.
- 먼저 있는 결정:
  - 네이티브 앱 RFC(#55393, 스택 #55396)는 AG-UI frame 을 `lib/keeper_chat_wire/keeper_chat_wire.atd` 하나에 적는다. 서버와 Swift·Kotlin 이 그 파일에서 만든 타입으로 쓰고 읽는다. 이 RFC 는 그 스택이 main 에 들어간 뒤 구현한다.
  - 그 RFC 의 열린 질문 Q5(AG-UI 1.0 과 얼마나 맞출지)를 이 RFC 가 이어받는다.
- 출처:
  - AG-UI 1.0 문서 `docs.ag-ui.com/spec/1.0/*`. 2026-11-28 에 읽었다. 아래에서 `lifecycle.md` 처럼 파일 이름만 쓰면 이 문서의 page 다.
  - 1.0 strict JSON Schema `https://ag-ui.com/spec/1.0/schema.json`. 2026-11-28 에 받았다. 92 KB, sha256 `4b5c93226838a0e72d88e6c5df20633c686c49fcb75d9be2815c6cbf9e48e71a`, JSON Schema draft 2020-12.
- 코드 좌표: main `65737a88b03e` 와 스택 #55396 의 맨 위 `e2c3ba60`. 스택에만 있는 파일은 그렇다고 적는다. Dashboard 인용 가운데 #57505 가 고친 것은 `910ccd5c19b` 좌표다.

## 읽기 전에 — 말의 뜻

- 1.0 클라이언트: AG-UI 1.0 규격대로 이벤트를 읽는 클라이언트다. 공식 TypeScript SDK `@ag-ui/client` 를 쓰는 CopilotKit 이 예다.
- masc 클라이언트: Dashboard, TUI, 네이티브 앱이다. masc 가 직접 만든다.
- masc 확장: 1.0 에 없는데 masc 클라이언트가 쓰는 필드와 이벤트다.
- run: 1.0 의 실행 단위다. `RUN_STARTED` 로 열고 `RUN_FINISHED` 나 `RUN_ERROR` 로 닫는다.
- operation: masc 가 받은 대화 요청 하나다. id 는 요청의 `request_id` 다. 큐에서 기다리다 턴으로 실행된다.
- 턴: operation 을 한 번 실행하는 구간이다. continuation 이 있으면 operation 하나가 턴 여럿으로 실행된다.
- journal: operation 마다 쓰는 내부 이벤트 기록(`keeper_chat_event_log`)이다. AG-UI frame 이 아니다. wire frame 은 journal 을 projection 해서 만든다.

## 0. 요약

- 지금 masc frame 은 1.0 클라이언트와 맞지 않는다. fixture 21개 중 20개가 1.0 스키마에서 거절된다. 통과한 1개도 timestamp 단위가 달라 날짜가 틀리게 읽힌다(§1.1).
- run 의 단위를 operation 으로 정한다. 턴의 시작과 끝은 `masc.` CUSTOM 으로 보낸다(D2).
- 바꾸는 것:
  - timestamp 를 정수 ms 로 쓴다.
  - masc 확장 필드를 이벤트의 `metadata.masc` 로 옮긴다.
  - message·tool call 의 id 를 서버가 만든다.
  - CUSTOM 이름 앞에 `masc.` 를 붙인다.
  - 응답을 `RUN_STARTED` 로 시작하고, operation 이 끝날 때 run 을 닫는다.
  - thinking 글을 `REASONING_*` 이벤트로 보낸다.
- 더하는 것:
  - `RunAgentInput` 을 받는 길. 외부 클라이언트는 이 길로 붙는다.
  - 1.0 스키마 사본으로 서버 출력을 검사하는 시험.
- 그대로 두는 것:
  - 이어 받기(`since_seq`). masc 클라이언트가 계속 쓴다. frame 위치만 (seq, 순번)으로 넓힌다(D2).
  - `chat/stream` 요청 본문.
  - journal 의 턴 경계와 `content_generation`.
- wire 는 한 번에 바꾼다. 옛 모양을 읽는 reader 를 두지 않는다. 서버와 masc 클라이언트 셋을 같은 스택에서 바꾼다.

## 1. 지금 동작

### 1.1 스키마 검사 결과

- 입력: 스택 #55396 의 `apps/fixtures/keeper_chat/agui_frames.json`. 서버 encoder 가 쓴 frame 21개다.
- 방법: frame 마다 1.0 스키마의 자기 `type` 정의(`#/$defs/<Type>Event`)와 전체 `Event` 로 검사했다. 검사기는 Python `jsonschema` 4.26.0(`Draft202012Validator`)이다.

| 위반 | frame 수 |
|---|---|
| `timestamp` 가 정수가 아님(`1795821563.25`) | 20 |
| 정의에 없는 필드가 있음 | 20 |
| 필수 `messageId` 없음 | 2 |
| 필수 `toolCallId` 없음 | 1 |
| `TOOL_CALL_ARGS` 에 필수 `delta` 없음 | 1 |

- `Event` 를 통과한 frame 은 1개다. timestamp 가 마침 정수 초 `13` 인 `RUN_FINISHED` 다. 1.0 SDK 는 이 값을 ms 로 읽는다(`schema.json` BaseEvent: "every SDK ... uses milliseconds since the Unix epoch"). 그래서 이 frame 도 날짜가 틀리게 읽힌다.
- 정의에 없는 필드는 다음과 같다.

| 이벤트 | 필드 |
|---|---|
| `TEXT_MESSAGE_*`, `TOOL_CALL_*`, `CUSTOM`, `RUN_ERROR` | `threadId`, `runId` |
| `TEXT_MESSAGE_CONTENT` | `textStreamScope`, `textResponse` |
| `TOOL_CALL_*` | `toolStreamScope`, `providerMessageId`, `toolCallBlockIndex` |
| `TOOL_CALL_ARGS` | `snapshot` |

- `threadId`·`runId` 는 1.0 에서 `RUN_STARTED`·`RUN_FINISHED` 에만 있다. `RUN_ERROR` 에는 둘 다 없다.
- 1.0 클라이언트는 정의에 없는 필드 때문에 run 을 멈추지 않는다. 경고를 남기고 그 필드를 지운다(`processing.md`: "A consumer MUST NOT let a stripped property survive into the value application code receives"). 그래서 위 값은 1.0 클라이언트에게 보이지 않는다.

### 1.2 1.0 규칙과 다른 곳

| 규칙 | 1.0 | masc 지금 | 1.0 클라이언트가 겪는 일 |
|---|---|---|---|
| 시각 | `timestamp` 정수. SDK 는 ms | 초 단위 float. `Time_compat.now ()` | 스키마가 거절한다. 숫자로 받는 SDK 는 1970-01-21 로 읽는다 |
| 확장 자리 | `metadata`. key 로 열려 있고 지우지 않는다. `ag-ui` key 는 예약 | 이벤트 최상위 필드 | 경고와 함께 지운다 |
| 필수 id | `TEXT_MESSAGE_CONTENT`·`END` 의 `messageId`, `TOOL_CALL_*` 의 `toolCallId` | 빠질 수 있다. provider 가 준 id 를 쓴다 | 거절한다 |
| 인자 조각 | `TOOL_CALL_ARGS` 는 `delta` 만 | `delta` 또는 지금까지의 인자 전문 `snapshot` | 거절한다 |
| 스트림 시작 | "A stream MUST begin with RUN_STARTED or RUN_ERROR"(`lifecycle.md`) | `chat/stream` 은 CUSTOM 수락 frame 을 먼저 보낸다(`lib/server/server_routes_http_keeper_stream.ml:3687`). 큐에 든 operation 은 턴이 시작할 때 `RUN_STARTED` 가 온다 | 첫 이벤트부터 규격 밖이다 |
| run 의 끝 | `RUN_FINISHED` 로 닫힌 run 뒤에는 새 `RUN_STARTED` 만 온다(`lifecycle.md`) | 턴마다 `RUN_FINISHED` 를 쓴다. continuation 이 남아도 첫 턴 끝에서 stream 이 닫힌다(§1.4) | 첫 턴의 답만 받는다 |
| CUSTOM 이름 | vendor·application prefix 를 SHOULD 로 붙인다. prefix 없는 이름은 protocol 예약이다. 예시는 `com.example.cart-updated` 하나다(`passthrough.md`) | 30개 모두 prefix 없음 | 지금은 모르는 이름이라 무시한다. 1.0 이 같은 이름을 정하면 겹친다 |
| 이어 받기 | 없다. "SSE's Last-Event-ID mechanism is not used", 클라이언트는 `id:` 를 무시한다(`http-sse.md`) | `chat/stream` 은 `id:` + `since_seq`, `/ag-ui/events` 는 `Last-Event-ID` 재생 | `id:` 를 무시한다. 끊기면 새 run 이다 |
| run 시작 요청 | `POST` + `RunAgentInput`(`threadId`, `runId`, `messages`, `tools`, `context`, `state`, `forwardedProps`, `resume`, `protocolVersion`) | `chat/stream` 자체 본문(`request_id`, `name`, `message`, `admission_intent`, `since_seq` …) | 붙을 길이 없다 |
| 승인 | run 을 `RUN_FINISHED` outcome `interrupt` 로 끝내고, 새 run 의 `resume` 으로 답한다(`interrupt-resume.md`) | 턴이 그 호출에서 멈추고 운영자 답을 기다린다(`lib/keeper/keeper_chat_events.mli:233-246`) | 승인 요청을 모른다. CUSTOM 이라 무시한다 |
| 대화 기록 | `messages` 를 "the complete history" 로 MUST 취급한다(`run-input.md`) | 서버가 기록을 가진다 | D3 이 이 규칙을 따르지 않는다고 적는다 |

- 서버의 `Ag_ui.protocol_version` 은 `"0.1.0"` 이고 부르는 곳이 없다(`lib/ag_ui/ag_ui.ml:187`). `RUN_STARTED` 에는 `protocolVersion` 이 없다.
- `TEXT_MESSAGE_START` 의 role 은 1.0 에서 `developer`·`system`·`assistant`·`user` 다. 서버가 이 frame 에 쓰는 role 은 `User`·`Assistant` 뿐이다(`lib/keeper/keeper_chat_events.mli:27`). 스택의 ATD `role` 에는 `tool` 이 더 있다.
- provider message·call id 는 "may be blank or reused" 다(`lib/keeper/keeper_chat_events.mli:79-81`). 1.0 은 `messageId` 가 thread 안에서 하나뿐이어야 한다고 정한다(`basic/index.md`).

### 1.3 CUSTOM 30개와 1.0 이벤트

이름과 `keeper_chat_events.mli` 주석으로 묶었다. 「1.0 에서 같은 뜻」 칸은 필드와 규칙을 맞대 본 결과다.

| CUSTOM | 하는 일 | 1.0 에서 같은 뜻 | 판정 |
|---|---|---|---|
| `KEEPER_CHAT_OPERATION_ACCEPTED` | operation 을 받았다 | run 의 시작 | `RUN_STARTED.metadata.masc` 로 옮기고 지운다(D2) |
| `KEEPER_THINKING_DELTA` | thinking 글 조각 | `REASONING_MESSAGE_CONTENT`. 앞뒤로 `REASONING_START`·`REASONING_MESSAGE_START`·`_END`·`REASONING_END` | 옮긴다(D2) |
| `KEEPER_THINKING_SNAPSHOT` | 지금까지의 thinking 전문 | 없다. reasoning 에는 snapshot 이 없다 | `masc.` |
| `KEEPER_THINKING_SIGNATURE_DELTA` | 서명 바이트 수(`signature_bytes : int`) | `REASONING_ENCRYPTED_VALUE` 는 값 자체를 싣고, 클라이언트가 다음 run 입력에 그대로 돌려준다 | 다르다. masc 는 서명을 서버에 둔다. `masc.` |
| `KEEPER_TOOL_RESULT_READY` | 결과가 tool-call 저장소에 기록됐다. 내용은 없다 | `TOOL_CALL_RESULT` 는 `content` 가 필수다 | 다르다. Q2 |
| `KEEPER_TOOL_APPROVAL_REQUESTED`·`_SETTLED` | 턴 안에서 운영자 답을 기다린다 | interrupt 는 run 을 끝낸다 | 다르다. Q1 |
| `KEEPER_NATIVE_TOOL_START`·`_END`·`_PROGRESS` | provider 가 직접 도는 도구(검색 등)의 진행 | `ACTIVITY_*`: "structured progress that is not conversation content"(`activity.md`) | 가깝다. Q3 |
| `KEEPER_STREAM_MESSAGE_START`·`_DELTA` | provider 메시지의 model, stop reason, usage | `RUN_FINISHED.usage`·`RUN_ERROR.usage`(`TokenUsage[]`)는 usage 만 받는다 | 이벤트는 `masc.` 로 남는다. run 끝의 usage 는 Q8 |
| `KEEPER_CONNECTED`, `KEEPER_RUNTIME_ATTEMPT_STARTED`, `KEEPER_PROVIDER_RETRY`, `KEEPER_STREAM_MESSAGE_STOP`, `KEEPER_STREAM_PING`, `KEEPER_CONTENT_BLOCK_START`·`_STOP`, `KEEPER_MODEL_CONTENT_ACTIVITY`, `KEEPER_STREAM_PROTOCOL_ERROR`, `KEEPER_MEDIA_DELTA` | provider 스트림과 runtime 관찰 | 없다 | `masc.` |
| `KEEPER_CHAT_BATCH_BOUND`, `KEEPER_CONTINUATION_CHECKPOINT`, `KEEPER_EXTERNAL_EFFECT_COMPLETED`, `KEEPER_REPLY_DETAILS`, `KEEPER_TOOL_CALL_ADMITTED`, `KEEPER_TOOL_TRANSCRIPT_COMMITTED`, `KEEPER_ATTACHMENT` | masc 대화 operation 과 저장 사실 | 없다 | `masc.` |
| `MASC_EVENT` | `/ag-ui/events` 의 masc 이벤트 | 없다 | `masc.` |

- 마지막 세 묶음은 층 2-b① 에서 이름을 바꿀 때 하나씩 맞대 봤다. 모두 1.0 에 같은 뜻의 이벤트가 없어 `masc.` 로 남는다.
  - provider 스트림 이벤트(`KEEPER_STREAM_MESSAGE_*`, `KEEPER_STREAM_PING`, `KEEPER_CONTENT_BLOCK_*`): `RAW` 는 provider 이벤트를 번역하지 않고 넘긴다("untranslated"). masc 는 runtime 마다 다른 이벤트를 `Agent_core` 타입으로 옮겨 싣고, `stream_scope`·`content_generation` 같은 masc 의 값을 더한다.
  - `KEEPER_RUNTIME_ATTEMPT_STARTED`: `STEP_STARTED` 는 `STEP_FINISHED` 와 짝을 이룬다. attempt 에는 끝 이벤트가 없고, 앞 attempt 의 끝나지 않은 글을 버리라는 뜻도 `STEP` 에 없다.
  - `KEEPER_MODEL_CONTENT_ACTIVITY`: `ACTIVITY_*` 는 activity message 로 만들어져 message 순서 안에 자리를 남긴다(`ActivityMessage`). masc 의 것은 지나가는 진행 표시다.
  - `KEEPER_STREAM_PROTOCOL_ERROR`: `RUN_ERROR` 는 run 을 끝낸다. 이 이벤트는 run 을 끝내지 않는다.
  - `KEEPER_MEDIA_DELTA`, `KEEPER_ATTACHMENT`: 1.0 에는 서버가 내는 media 이벤트가 없다.
  - `KEEPER_CHAT_BATCH_BOUND`: `SUBAGENT_*` 는 하위 agent 의 실행이다. 묶음은 operation 여럿이 모델 호출 하나를 나눠 쓰는 것이다.
  - `KEEPER_REPLY_DETAILS`: `MESSAGES_SNAPSHOT` 은 producer 가 가진 message 전체를 보낸다. 이 이벤트는 한 턴의 최종 글과 outcome 을 알린다.
  - `KEEPER_CONNECTED`, `KEEPER_PROVIDER_RETRY`, `KEEPER_CONTINUATION_CHECKPOINT`, `KEEPER_EXTERNAL_EFFECT_COMPLETED`, `KEEPER_TOOL_CALL_ADMITTED`, `KEEPER_TOOL_TRANSCRIPT_COMMITTED`, `MASC_EVENT`: 1.0 이벤트 목록에 뜻이 가까운 것이 없다.

### 1.4 run, operation, 턴

- operation 하나는 턴 여럿으로 실행될 수 있다. continuation 을 남기면 operation 은 `Running → Queued(Operation_deferred) → Running` 을 거친다. 턴마다 journal 에 `Run_started` 와 `Run_finished` 를 쓰고, runId 는 늘 `keeper-operation-run-<operation>` 이다.
- 턴 경계는 journal 계약이다. `Keeper_chat_event_log.next_sequence` 는 남은 continuation 의 마지막 이벤트가 `Run_finished` 나 `Event_error` 이길 요구한다.
- 턴의 `Run_started` seq 가 응답 식별자 `content_generation` 의 원천이다. 이 값이 `textResponse` 와 thinking 의 `response_generation` 으로 나간다.
- `chat/stream` 은 `RUN_FINISHED`·`RUN_ERROR` 를 쓰면 stream 을 닫는다(`ag_ui_terminal_event`, `server_routes_http_keeper_stream.ml:44`).
- 끝 이벤트:
  - 실패: settle 이 journal 에 `Event_error` 를 쓰고 그 seq 로 `RUN_ERROR` 를 보낸다(`synthesize_wire_terminal_on_settle`, `:3409`). seq 없이 보내면 live 클라이언트와 이어 받는 클라이언트가 어긋난다(같은 곳 주석, #41687).
  - 성공: 마지막 턴의 `Run_finished` 가 끝이다. connector 길은 전달이 끝날 때까지 wire `RUN_FINISHED` 를 잡아 둔다(`:2940`).
  - 큐에서 취소: `cancel_queued` 는 journal 에 쓰지 않는다.
- 끝을 보충하는 곳:
  - 재생 뒤 보충(`operation_terminal_after_replay`, `:3589`)은 operation 기록이 `Failed` 이고 그 끝을 아직 보내지 않았을 때만 `RUN_ERROR` 를 만든다. seq 는 없고 timestamp 는 기록의 `completed_at` 이다.
  - heartbeat(`operation_heartbeat_decision`, `:3539`)는 stream 이 조용할 때 기록을 읽는다. 기록이 끝 상태면 끝 frame 없이 stream 을 닫는다.
- 묶인 턴: `Keeper_chat_operation_batch.event_for_member` 가 member operation 마다 runId 를 바꿔 각자의 journal 에 쓴다. 지금도 run 은 operation 마다다.
- TUI 와 Dashboard 의 journal 재구성은 `RUN_STARTED` 를 「턴이 시작됐다」로 읽는다. Dashboard 는 journal 을 다시 쌓을 때(`workspaces/keepers/keepers-api.ts` 의 `reconstructJournalReply`, `:1772`) 쌓은 text 를 비운다. TUI `fleet_store.ml` 의 `Chunk_run_started` 처리는 text·thinking·대기 도구를 비운다. Dashboard 대화 stream 의 `RUN_STARTED`(`:2357`)는 수락 응답으로 읽는다.

## 2. 제안

### D1. 1.0 스키마 사본으로 서버 출력을 시험한다

- 사본: `apps/fixtures/agui-1.0/schema.json`. 옆의 `SOURCE` 에 URL, 받은 날, sha256 을 적는다.
- 사본 규칙: 사람만 바꾼다. 바꾸는 PR 은 따르는 upstream 판을 본문에 적는다. 리뷰어는 `curl -sL https://ag-ui.com/spec/1.0/schema.json | shasum -a 256` 로 값을 다시 잰다. masc 가 따를 1.x 새 판이 나오면 다시 받는다.
- 사본 확인: 시험이 사본의 sha256 을 `SOURCE` 값과 비교한다. 이 비교는 실수로 고친 사본을 잡는다. 사본과 값을 같이 고친 변경은 잡지 못하고, 위 리뷰 규칙이 막는다.
- fixture: frame 생성자마다, CUSTOM 이름마다 하나 이상 둔다. fixture 표는 생성자를 받아 fixture 를 돌려주는 빠짐없는 `match` 로 만든다. 생성자를 더하고 fixture 를 더하지 않으면 컴파일이 실패한다.
  - CUSTOM 이름: `test/keeper_chat_wire/custom_name_sources.ml` 의 `source` 가 이름마다 journal 이벤트를 돌려준다. fixture 는 그 이벤트를 서버 projection(`Server_keeper_chat_agui_projection.project`)에 넣어 나온 frame 이다(`custom_name_cases.ml`). fixture 는 이 입력이 만드는 frame 을 확인한다. `masc.MASC_EVENT` 는 event bus 의 delivery 로 `/ag-ui/events` 의 frame 함수(`Server_mcp_transport_http_agui.For_testing.masc_event_of_delivery`)가 만든다.
    - projection 은 live·재생 길처럼 임시 base path 의 첨부 store 에서 meta 를 읽는다. `masc.KEEPER_ATTACHMENT` 는 고정 PNG 를 store 에 넣고(`Attachment_store.put ~now`) 그 id 를 쓴다. frame 에 store meta(`sha256`)가 없으면 생성기가 멈춘다. store 에 meta 가 없을 때 projection 이 만드는 모양은 fixture 에 두지 않는다.
    - 턴 밖의 첨부(run 없음, `runId` 없음)도 projection 의 frame 으로 둔다(`projected masc.KEEPER_ATTACHMENT before RUN_STARTED (no run_id)`).
    - 손으로 쓴 case 는 option 조합(`runId` 없음, null 값 등)만 남긴다. projection 이 같은 frame 을 만드는 손 case 는 두지 않는다.
  - 목록: fixture 생성기가 이름과 frame 종류를 ATD 에서 읽는다(atd-native-gen 과 같은 `Native_ir`). 어느 frame 종류도 쓰지 않는 case 목록이면 생성기가 실패하고, `check` 의 fixture 규칙이 깨진다.
- 시험은 둘이다.
  - frame 시험: frame 마다 자기 `type` 정의와 `Event` 로 검사한다.
  - 순서 시험: 녹화한 응답이 `lifecycle.md` 를 지키는지 본다. 스키마는 순서를 보지 못하기 때문이다.
    - 첫 이벤트는 `RUN_STARTED` 나 `RUN_ERROR` 다.
    - message·tool call·reasoning 은 열고 닫는다. 열지 않은 id 에 content·end 를 보내지 않는다. 같은 id 를 두 번 열지 않는다.
    - 닫힌 run 뒤에는 `RUN_STARTED` 만 온다. `RUN_FINISHED` 뒤의 늦은 `RUN_ERROR` 는 예외다.
  - 녹화하는 응답: 턴 하나, continuation 으로 턴 둘, 큐에서 취소, 턴 중 provider 재시도, 턴 중 실패.
    - 큐 취소는 둘이다. 턴 전에 취소한 것과, gate 승인을 기다리는 턴 뒤에 취소한 것이다(`Requeue_continuation` 으로 턴을 돌린 operation 도 `Cancelled` 가 된다).
    - 턴 중 실패는 tool call 인자가 오는 중에 stream 이 끊긴다. journal 에 `TOOL_CALL_END` 와 message stop 이 없다.
    - 응답은 끝난 operation 에 다시 붙은 클라이언트가 받는 것이다. route 의 `serve_accepted_chat` 이 머리, journal 전체의 재생, 기록으로 만든 끝을 붙인다. journal 은 route 가 턴을 쓰는 순서대로 손으로 쓰고(`test/keeper_chat_wire/agui_turn_events.ml`), journal codec 을 한 번 지나게 한다.
    - 파일은 `apps/fixtures/keeper_chat/agui_responses/<case>.sse` 다. `check` 가 새로 만든 응답과 비교하고, 커밋된 파일에 순서 검사기를 돌린다.
    - live 길(settle hook, heartbeat)이 끝을 넣는 순서와 실서버 녹화는 이 시험 밖이다.
  - 검사기: `test/agui_schema/agui_order.ml`. 위 세 규칙과 `streaming.md` 「Open, content, close」를 본다. masc 규칙 둘을 더 본다.
    - id 는 한 응답에서 한 번만 연다. 1.0 은 닫힌 message 를 다시 열어 덧붙이는 것을 허용하지만, masc 는 다시 열지 않으므로 두 번째 열기는 중복이다.
    - 기록한 응답은 run 이 닫힌 채로 끝난다. 1.0 은 끝 전에 끊긴 stream 을 잘린 것으로 보고 틀렸다고 하지 않는다.
- 도는 곳: 필수 `type-check`(`dune build --root . @check`)다.
  - fixture 어긋남 규칙(`apps/fixtures/keeper_chat/dune`)은 네이티브 생성물 규칙처럼 `check` alias 에 둔다.
  - 스키마 검사기는 OCaml 이다(Q4). `test/agui_schema` 의 JSON Schema 2020-12 검사기는 이 스키마가 쓰는 키워드만 받는다. 모르는 키워드가 나오면 스키마 컴파일이 실패한다. `pattern` 은 ECMA-262 문법 가운데 검사기가 아는 부분만 받는다.
  - 검사기는 yojson 과 digestif 만 링크한다. system package 가 필요 없으니 `type-check` job 은 그대로이고, 스키마 시험·fixture 어긋남 규칙·순서 시험이 모두 `check` 에서 돈다.
  - 스키마 시험은 단계 2-c 의 첫 PR 부터 `check` alias 에서 돈다. 그 PR 에서 fixture 30개가 모두 1.0 스키마를 지킨다.
  - 검사기 자체 시험은 `runtest` 에서만 돈다. PR 마다 돌지 않는다.
- `schema-files.md` 는 strict 스키마를 받는 쪽 검사에 쓰지 말고 작성과 시험에 쓰라고 한다. 이 RFC 는 서버 출력 시험에만 쓴다.

### D2. wire 를 1.0 모양으로 한 번에 바꾼다

#### run 의 단위

- run 은 operation 하나다. 클라이언트가 보낸 요청 하나가 run 하나고, 턴은 그 run 안의 구간이다.
- 이유: 1.0 클라이언트는 `RUN_FINISHED` 에서 run 이 끝났다고 본다. 턴마다 run 을 닫으면 continuation 뒤의 답을 받지 못한다.
- 턴마다 새 runId 로 run 을 여럿 보내는 방법은 쓰지 않는다. 1.0 은 한 응답에 run 여럿을 실을 수 있다고 하지만, 요청한 run 앞에 기록을 재생하는 경우다(`http-sse.md`). 요청한 run 뒤에 오는 run 은 1.0 클라이언트가 기다리지 않는다.

#### 응답 머리

- 응답은 `RUN_STARTED` 로 시작한다. route 가 응답마다 operation 기록으로 만들고, journal 에는 쓰지 않는다. SSE `retry:` frame 처럼 응답의 머리다.
  - runId: `chat/stream` 은 지금의 operation run id 다. D3 길은 클라이언트가 보낸 runId 다.
  - threadId: `keeper:<Keeper 이름>` 이다.
  - `protocolVersion` 은 `"1.0"` 이다.
  - 수락 frame `KEEPER_CHAT_OPERATION_ACCEPTED` 의 값은 `metadata.masc` 로 옮긴다. 그 CUSTOM 은 지운다.
- 큐에서 기다리는 동안 run 은 열려 있고, 서버는 지금처럼 SSE comment 를 보낸다. 1.0 클라이언트는 comment 를 받아 넘겨야 한다(`http-sse.md`: "MUST tolerate SSE comment lines").
- journal 에 쓰지 않으므로 수락 때 새 writer 가 생기지 않는다. 업그레이드 전 journal 도 응답마다 같은 머리를 받는다.

#### 턴 경계

- journal 은 그대로다. 턴의 `Run_started`·`Run_finished`·`Event_error` 를 wire 에서는 `masc.KEEPER_TURN_STARTED`·`masc.KEEPER_TURN_FINISHED`·`masc.KEEPER_TURN_FAILED` 로 보낸다.
- `Event_error` 는 run 의 끝이 아닐 수 있다. continuation 이 남은 operation 은 턴 outcome 을 보지 않고 `Operation_deferred` 로 `Queued` 에 돌아간다. 그 뒤의 display·transcript 실패도 `Event_error` 를 낸다(`operation_execution_of_outcome_with_ref` 주석). projection 은 journal 만의 함수라 그 이벤트가 마지막인지 모른다.
- settle 이 쓰는 `Event_error`(`record_terminal_error`, `synthesize_wire_terminal_on_settle`)도 journal 에서는 같은 이벤트라 `masc.KEEPER_TURN_FAILED` 가 된다. run 의 실패 끝은 기록에서 따로 만든다(「run 의 끝」).
- `next_sequence` 의 경계 조건, settle 보정, `content_generation` 의 원천은 바뀌지 않는다.
- masc 클라이언트는 「대기」를 `RUN_STARTED` 로, 「실행 시작」을 `masc.KEEPER_TURN_STARTED` 로 구분한다. Dashboard 의 `run_started` 처리(`workspaces/keepers/keepers-api.ts:1772`)와 TUI 의 `Chunk_run_started` 처리를 턴 CUSTOM 으로 옮긴다.
- masc 클라이언트는 `masc.KEEPER_TURN_FINISHED`·`_FAILED` 로 run 을 닫지 않고, `_FAILED` 를 오류로 그리지 않는다. run 의 실패는 기록으로 만든 `RUN_ERROR` 하나로 그린다. 턴이 `Event_error` 를 낸 뒤 settle 이 `Event_error` 를 또 쓰면 `_FAILED` 가 두 번 오기 때문이다.
- 묶인 턴(`masc.KEEPER_CHAT_BATCH_BOUND`)은 지금처럼 member operation 마다 run 이다.

#### run 의 끝

- run 의 끝은 operation 의 끝이다. 끝 상태는 operation 기록이 정한다. settle 할 결과도 기록을 읽어 고른다(`operation_execution_of_outcome_with_ref`, `server_routes_http_keeper_stream.ml:2821`). journal 형식은 바꾸지 않는다.

| operation 기록 | wire | seq |
|---|---|---|
| `Succeeded` | `RUN_FINISHED`, outcome `success` | 없음 |
| `Cancelled` | `RUN_FINISHED`, outcome `cancelled`(`lifecycle.md`: 실패가 아닌 이유로 멈춘 run 은 MUST) | 없음 |
| `Failed` | `RUN_ERROR`. code 와 message 는 기록의 공개 failure 다(`Keeper_chat_operation.to_public_json` 의 typed code 와 고정 문구). private detail 은 싣지 않는다 | 없음 |

- 세 끝 모두 seq 없이 기록으로 만든다. timestamp 는 기록의 `completed_at` 이다. 지금 `Failed` 보충(`operation_terminal_after_replay`)과 같은 꼴이다.
- 끝을 보내는 길은 셋이다. 셋 다 operation 기록을 읽는다.
  - live: settle hook(`on_operation_execution_settled`)이 `Succeeded`·`Failed` 끝을, 큐 취소 hook(`on_queued_operation_cancelled`)이 `Cancelled` 끝을 보낸다. 받는 곳은 `chat/stream` 응답의 live sink(`publish_operation_live_event`)와 observer 길(`Keeper_chat_broadcast.operation_event`) 둘이다. 지금 settle 이 `Failed` 의 `Event_error` 를 두 곳에 보내는 길을 쓴다. 큐 취소는 HTTP cancel 길과 도구 길 모두 `Keeper_owner.cancel_queued_operation` 을 지난다. 그래서 hook 은 Owner 의 `operation_runner` 에 한 칸으로 둔다. Owner 는 취소가 commit 된 뒤, 답하기 전에 그 batch 를 다시 읽어 hook 에 넘긴다. 실행한 child 가 없으니 settle hook 은 이 정산을 보지 못한다. 묶음 실행은 `cancel_queued` 가 member 까지 정산하므로 member operation 마다 보낸다. journal 은 쓰지 않는다. 취소는 턴을 돌리지 않는다.
    - 스스로 미뤄진 continuation 은 앞 턴의 끝(`Run_finished`·`Event_error`)을 journal 에 쓴 뒤에 큐로 돌아온다(`Stream_done`·`Stream_error` 갈래).
    - 재시작은 native call 이 Active 인 operation 을 끝을 쓰지 않은 채 큐로 되돌린다(`keeper_chat_operation_store.ml` `settle_running_without_executor_with_journal_terminal`). 그 턴의 item 은 journal 에서 열린 채로 남는다.
    - 그래서 run 끝을 보내는 모든 길(settle hook, 큐 취소 hook, heartbeat, 재생 뒤 끝)이 같은 `operation_run_close` 를 쓴다. journal 을 처음부터 projection 해 열린 item 의 `_END` 를 먼저 내고(위치 없음, 완료 시각), 그 뒤에 기록의 끝을 낸다. 「끊긴 item」의 「run 끝 앞」이 이것이다. 이 `_END` 는 journal 에 쓰지 않으므로, 다시 붙는 client 도 같은 계산으로 같은 frame 을 받는다.
    - settle hook 은 기록이 commit 된 뒤 불린다. 그래서 failure projection(`Keeper_chat_failure_projection.persist`)이나 journal 쓰기가 `Error` 여도 기록의 끝을 보낸다. 지금은 `on_operation_execution_settled` 가 두 `Error` 에서 `drop_wire` 만 하고, `synthesize_wire_terminal_on_settle` 은 journal `Error` 면 방송을 건너뛴다(#41687). 건너뛴 이유는 seq 없는 끝이 live 와 재생을 어긋나게 해서였다. 이제 끝은 늘 seq 없이 기록에서 나오고, 재생 뒤 보충도 같은 끝을 만든다.
    - settle 이 journal 에 새로 쓴 `Event_error`(`Recorded_terminal_error`)는 그 seq 로 `masc.KEEPER_TURN_FAILED` 를 live·observer 에 보낸 뒤 끝을 보낸다. settle hook 이 끝을 먼저 보낸 응답에서는 재생에 있는 이 frame 이 live 에도 있다.
      - 기록 commit 뒤 settle hook 보다 heartbeat 가 먼저 끝을 보내 응답을 닫으면, 그 응답의 live 에는 이 frame 이 없고 재생에만 있다. 끝은 같다.
    - `Existing_terminal_error` 는 턴이 그 seq 로 이미 publish 했으므로 다시 보내지 않는다. 다시 보내도 소비자가 위치로 버린다.
  - heartbeat: 기록이 끝 상태면 그 끝을 live queue 에 넣고, pump 가 보내고 닫는다. 지금은 frame 없이 닫는다. heartbeat 는 pump 와 다른 fiber 라서 직접 쓰면 queue 에 남은 frame 보다 끝이 앞설 수 있다. 그래서 heartbeat 는 끝을 route 의 live queue 에 넣고 `Quiet` 를 돌려준다. `Server_sse_response` 는 바꾸지 않는다.
  - 재생 뒤 보충: `operation_terminal_after_replay` 를 `Succeeded`·`Cancelled` 로 넓힌다.
    - journal 의 `Event_error` 를 재생했으면 보충하지 않던 억제(`already_sent`, `:3595`)를 없앤다. 그 행은 이제 `masc.KEEPER_TURN_FAILED` 라 run 끝이 아니다. 억제가 남으면 journal 이 온전한 보통의 `Failed` 에 다시 붙은 응답이 `RUN_ERROR` 없이 닫힌다.
    - 한 응답에 끝이 둘 가지 않는 것은 pump 의 `Send_last` 가 맡는다.
- observer 가 받는 끝은 live 하나다. heartbeat 와 재생 뒤 보충은 `chat/stream` 응답에만 있다. observer 가 끊겨 끝을 놓치면 기록을 다시 읽는다(「observer 길」).
- 셋이 같은 끝을 만들 수 있다. pump 는 첫 끝을 `Send_last` 로 보내고 닫으므로 한 응답에 끝은 하나다.
- 순서: 셋 다 그 operation 의 journal 이벤트 뒤에 온다.
  - settle hook 은 턴과 그 publisher 가 끝난 뒤 불린다(`:3395` 주석).
  - heartbeat 의 끝은 live queue 를 거치므로 먼저 들어온 frame 뒤에 나간다. publish 는 기록 commit 전에 끝난다.
  - 재생 뒤 보충은 재생 중에 쌓인 live 이벤트 뒤에 들어간다(`serve_accepted_chat` 주석, `:3680`).
- 이 셋으로 끝이 빠지는 창이 닫힌다.
  - 기록을 commit 한 뒤 settle hook 이 보내기 전에 heartbeat 가 온 경우: heartbeat 가 보낸다.
  - live 로 보내지 못한 경우(연결 전, 큐 취소 직후 프로세스가 죽음): 다시 붙으면 재생 뒤 보충이 보낸다.
  - settle 이 journal 에 `Event_error` 를 쓰지 못한 경우: 지금은 broadcast 를 건너뛰고 frame 없이 닫힌다. 끝은 기록에서 나오므로 journal 쓰기와 상관없이 간다(위 settle hook 갈래).
- stream 은 끝 frame 을 보내고 닫는다. 턴의 `Run_finished`·`Event_error` 로는 닫지 않는다. journal 중간의 `Event_error` 뒤에 다음 턴이 와도 live·재생·observer 가 run 을 이어 간다.
- 끝을 journal 에 쓰지 않는 이유:
  - 기록과 journal 두 곳이 끝을 가지면, 두 쓰기 사이의 창마다 기록 보충이 어차피 필요하다.
  - 시작 복구 대상, journal codec 의 새 태그, 옛 바이너리로 되돌릴 때의 재생이 새 문제가 된다.
  - 단점: 끝에는 seq 가 없다. `since_seq` 로 다시 붙은 클라이언트는 재생 뒤 보충으로 끝을 받는다. 순서 시험은 journal 녹화에 operation 기록의 끝 상태를 더해서 돌린다.
- seq 없는 끝의 중복: 소비자는 위치로 거르지 않고 run 상태로 거른다. 이미 끝난 run 에 온 끝은 버린다. observer 의 중복 제거(`keeper-chat-tab.ts` 의 `recordObserverPosition`, `:405`)는 지금도 위치 없는 frame 을 거르지 않는다(`:1997`).
- 업그레이드 전 journal 도 같은 길로 끝을 받는다. 옛 journal 을 위한 reader 는 더하지 않는다.
- masc 클라이언트는 outcome `cancelled` 를 실패와 따로 받는다(TUI `Chunk_run_cancelled`, Dashboard `onCancelled`).
  - `cancelled` 는 큐에서 취소된 run 이다. 첫 턴 전일 수도 있고, 큐로 돌아간 continuation 의 턴 사이일 수도 있다(reducer `Requeue_continuation`).
  - 앞 턴이 남긴 도구는 끝난 run 처럼 정리한다. 예: gate 승인을 기다리다 큐에서 취소된 operation 의 도구는 「승인 대기」로 남지 않는다.
- 응답 머리의 끝 상태로는 run 을 닫지 않는다. 끝난 operation 에 붙은 응답도 재생 뒤에 끝이 오므로, 끝 frame 없이 닫힌 stream 은 끊긴 것으로 보고 journal 을 읽는다.

#### frame 모양

- timestamp: 정수 ms 로 쓴다. 생성 타입은 `int` 다(Swift `Int`, Kotlin `Long`). 서버는 `Time_compat.now ()` 의 초를 ms 로 바꿔 쓴다.
- 확장 필드: 이벤트의 `metadata.masc` 객체로 옮긴다. ATD 에서는 종류마다 `metadata` record 를 적는다. masc 는 `metadata` 에서 `masc` key 하나만 쓴다.
  - 옮길 필드: `TEXT_MESSAGE_*`·`TOOL_CALL_*`·`CUSTOM` 의 `threadId`·`runId`, `textStreamScope`, `textResponse`, `toolStreamScope`, `providerMessageId`, `toolCallBlockIndex`.
  - `RUN_ERROR` 의 `threadId`·`runId` 는 지운다. `RunErrorEvent` 에 그 자리가 없고, stream 에 열린 run 이 곧 그 run 이다.
- id: 서버가 occurrence 로 만든다. provider id 는 id 로 쓰지 않는다. provider message id 는 `metadata.masc.providerMessageId` 에, provider tool call id 는 `metadata.masc.providerToolCallId` 에 싣는다.
  - `messageId`: `keeper-message-<runId>-<turn>-<textStreamScope>`.
  - `toolCallId`: `keeper-tool-<runId>-<turn>-<toolStreamScope>-<toolCallBlockIndex>`.
  - reasoning 의 `messageId` 도 thinking 의 response 식별자로 같은 꼴을 쓴다.
  - `<runId>` 는 그 frame 이 속한 run 의 id 다. `chat/stream` 에서는 operation run id 이고(「응답 머리」), autonomous 턴에서는 그 턴의 run id 다. projection 이 가진 값을 그대로 쓴다. run id 에서 operation id 를 문자열로 떼어 내지 않는다.
  - `<turn>` 은 그 턴의 `Run_started` journal seq 다. bridge 의 `content_generation` 이 이 값이다(`lib/server/server_routes_http_keeper_stream.ml:1531`, `lib/keeper/keeper_autonomous_stream.ml:70`).
    - tool occurrence 에는 generation 이 없다. 그래서 projection 은 이벤트의 journal seq 를 받고, `Run_started` 에서 그 seq 를 턴으로 기억한다.
    - live, 재생, observer 모두 이벤트의 seq 를 가지므로 같은 id 를 낸다.
    - 턴은 그 턴의 `Run_started` 에서 열리고 `Run_finished`·`Event_error` 에서 닫힌다. 열린 턴이 없을 때 온 tool 이벤트는 거절한다. id 를 지어내지 않는다.
    - journal 쓰기가 실패해도 bus 는 이벤트를 계속 보낸다(`Keeper_chat_events.publish_with_sequence`). 그래서 continuation 턴의 `Run_started` 만 journal 에서 빠질 수 있다.
    - 그 경우 재생은 그 턴의 tool 이벤트를 닫힌 턴 뒤에서 만나 거절한다. live 에는 있고 재생에는 없는 frame 이 된다. 앞 턴의 seq 로 다른 id 를 내지는 않는다.
  - 서버가 쓴 글(`Unobserved_scope None`)에는 provider response 가 없다. 그 message 는 `keeper-message-<runId>-<turn>-server` 다.
    - 접수를 다시 맞춰야 하는 갈래의 안내(`Stream_reconciliation_required`, `server_routes_http_keeper_stream.ml:2694`)와 fallback 글(`:2736`)이 이 경우다.
    - live 는 `Unobserved_scope (Some n)` 을 내지 않는다. journal 읽기만 그 값을 받는다. 그 경우의 id 는 2-b 에서 정한다.
  - 겹치지 않는 근거.
    - run id 는 thread 안에서 하나뿐이다. `<turn>` 은 journal seq 라 run 안의 턴마다 다르다.
    - runtime attempt 가 바뀌면(fallback, 바깥 재시도) stream scope 가 새 값이 된다. 「later attempt advances to a fresh scope」(`lib/keeper/keeper_stream_tool_accum.mli:36-37`).
    - provider 요청 재시도(`Provider_retry_observed`, wire 의 `masc.KEEPER_PROVIDER_RETRY`)는 runtime attempt 를 바꾸지 않는다.
      - 진행도 tool occurrence 도 없는 scope 에 다른 MessageStart 가 오면 새 scope 로 넘어간다(`prepare_message_start`, `keeper_stream_tool_accum.ml:261`).
      - 진행이 있는 scope 에서는 넘어가지 않는다. bridge 는 그 MessageStart 를 충돌로 보고 scope 를 막는다.
      - 같은 id 가 두 번 나가는 길은 찾지 못했다. 단계 2 시험에 이 재시도를 넣는다.
    - 닫힌 provider call 뒤에도 새 값이 된다(`keeper_stream_tool_accum.ml:1111`, `advance_to_empty_scope` `:163`).
    - block index 는 scope 안에서 하나뿐이다.
    - id 끝의 정수 자리 수가 정해져 있다. 그래서 `<runId>` 에 `-` 가 있어도 오른쪽에서 나누면 하나로 읽힌다. 이 조합이 겹치지 않는지는 순서 시험이 본다.
  - 묶인 턴은 모델 호출 하나를 member 마다 보낸다. member 마다 runId 가 달라서 `toolCallId` 도 다르고, `providerToolCallId` 는 같다.
  - masc 클라이언트는 tool 행을 지금처럼 occurrence 로 고른다. 행이 가진 provider id 는 admission, 결과 준비, 기록 행과 맞대는 데 쓴다.
    - AG-UI `TOOL_CALL_*` frame 에서는 그 값을 `metadata.masc.providerToolCallId` 에서 읽는다. frame 의 `toolCallId` 는 읽지 않는다.
    - Dashboard 에서 frame 을 받는 곳은 `workspaces/keepers/keepers-api.ts` 의 stream dispatcher(`createChatStreamFrameDispatcher`)의 `TOOL_CALL_START`·`ARGS`·`END` 갈래(`:2382-2397`) 하나다.
    - 이 reader 는 `schemas/sse.ts` 의 `keeperChatEventFields`(`:109`)가 올린 모양을 읽는다. 올릴 때 `metadata.masc.providerToolCallId` 를 도메인 `toolCallId` 자리에 넣고, frame 의 `toolCallId` 는 버린다. 그래서 reader 와 `KeeperChatStreamEvent` 의 뜻은 그대로다.
    - Dashboard 에서 그 값을 맞대는 곳: dispatcher 의 admission(`:2445`)과 결과 준비(`:2454`) 갈래가 `keeper-chat-tab.ts` 의 `onToolAdmitted`(`:1427`)·`onToolResultReady`(`:1495`)를 부르고, 둘 다 `workspaces/keepers/chat-blocks.ts` 의 `findToolCallIndex`(`:584`)로 행을 고른다.
    - TUI 의 `resolve_tool_reference`(`lib/masc_tui/protocol/wire_fleet.ml:3332`)는 `TOOL_CALL_START` frame, CUSTOM value, snake_case chunk 를 같이 읽는다. frame 을 읽는 갈래를 나눠 `metadata.masc.providerToolCallId` 를 읽게 한다. value 와 chunk 는 지금처럼 `toolCallId` 를 읽는다.
  - CUSTOM value 의 `toolCallId`·`tool_call_id` 는 그대로 provider id 다.
    - `KEEPER_TOOL_CALL_ADMITTED`, `KEEPER_TOOL_RESULT_READY`, `KEEPER_NATIVE_TOOL_*`, `KEEPER_TOOL_APPROVAL_REQUESTED` 가 그렇다(`server_keeper_chat_agui_projection.ml`).
    - 승인 답 API 도 provider id 를 받는다(`lib/server/server_routes_http_keeper_control.ml:45`).
  - provider 가 id 를 주지 않으면 `providerToolCallId` 를 쓰지 않는다. 클라이언트는 그 자리를 `toolCallId` 로 채우지 않는다.
  - 도구 출력은 `execution_id` 로 짝짓는다(`dashboard/src/workspaces/keepers/keeper-chat-tab.ts` 의 `requestToolResult`, `:1022`). provider id 와 `toolCallId` 는 출력을 고르지 않는다.
- 끊긴 item: projection 은 응답마다 열린 message·tool call·reasoning 을 들고 있다가 닫는다.
  - 닫는 때: 턴 끝(`masc.KEEPER_TURN_FINISHED`·`_FAILED` 앞), provider 재시도(`masc.KEEPER_PROVIDER_RETRY` 앞), run 끝 앞.
    - 끝이 journal 에 남지 않은 턴의 item 은 다음 `RUN_STARTED` 앞에서 닫는다. 그 item 은 앞 턴의 것이라 새 턴 안에서 닫지 않는다.
      - 다음 턴 없이 run 이 끝나면(재시작이 큐로 되돌린 operation 의 취소) run 끝 앞에서 닫는다(`operation_run_close`).
      - live 도 같다. 새 턴의 live projection(observer 와 Dashboard·Gate adapter)은 그 턴의 첫 seq 앞까지 journal 을 fold 한 상태에서 시작한다(`resumed_projections`). 그래서 재시작 뒤 다시 실행된 턴의 `Run_started` 가 live 에서도 재생과 같은 `_END` 를 같은 위치로 낸다. 첫 seq 뒤의 줄은 fold 에 넣지 않으므로, 새 턴이 journal 에 쓰기 시작한 뒤에 읽어도 같다.
      - run 끝의 `_END` 와 끝은 모든 live sink 에 먼저 넣고 observer 에 보낸다. live push 는 멈추지 않으므로 heartbeat 의 끝이 그 사이에 끼지 않는다.
    - 다른 응답의 글이나 thinking 이 오면 열린 message·reasoning 을 먼저 닫는다. block 의 `masc.KEEPER_CONTENT_BLOCK_STOP` 은 그 block 의 reasoning 을 닫는다. journal 의 `Text_message_end` 는 열린 message 를 닫는다.
    - 닫는 순서는 reasoning, message, tool call(시작한 순서)이다.
    - Owner 가 settle 때 journal 에 쓴 오류는 재생이 그 seq 에 내는 frame 을 journal 에서 다시 읽어 보낸다. 닫는 `_END` 들과 `masc.KEEPER_TURN_FAILED` 가 live·observer·재생에서 같은 위치를 가진다(`publish_settled_operation`). 그 뒤의 `RUN_ERROR` 는 기록에서 만들고 위치가 없다.
      - journal 을 다시 읽지 못하면 그 seq 의 frame 도, run 끝 앞의 `_END` 도 없이 기록의 끝만 간다.
  - 재시도 뒤 item 은 앞과 다른 id 를 쓴다. runtime attempt 재시도는 새 scope 에서 item 을 연다. provider 요청 재시도는 진행이 없으면 새 scope 로 넘어가고, 진행이 있으면 그 scope 를 막는다(위 「겹치지 않는 근거」). 그래서 runtime attempt 를 id 에 넣지 않는다.
- `snapshot`: `TOOL_CALL_ARGS` 는 `delta` 만 싣는다(Q5). projection 이 열린 call 마다 지금까지 보낸 인자 글을 들고, provider 의 snapshot 을 셋으로 나눈다.
  - 보낸 글과 같다: frame 을 내지 않는다. Gemini 가 같은 값을 다시 보내는 경우다.
  - 보낸 글로 시작한다(처음 snapshot 은 빈 글로 시작한다): 늘어난 부분만 `delta` 로 보낸다.
  - 보낸 글과 앞부분이 다르다: 1.0 에 담을 자리가 없다. `masc.KEEPER_TOOL_CALL_ARGS_REPLACED` 가 새 글 전체를 싣는다. 값은 call 을 `TOOL_CALL_*` 의 `metadata.masc` 와 같은 필드(`toolStreamScope`, `toolCallBlockIndex`, `providerMessageId`, `providerToolCallId`)와 서버 `toolCallId` 로 가리킨다. masc 클라이언트는 인자를 바꿔 그리고, 1.0 클라이언트는 CUSTOM 을 넘겨 쌓은 글을 그대로 둔다.
  - journal 은 provider 가 보낸 snapshot 을 그대로 둔다. 재생은 journal 처음부터 projection 을 다시 돌리므로 보낸 글도 같게 다시 만든다.
- role: ATD `role` 을 1.0 의 네 값으로 좁힌다. `tool` 이 빠지고 `developer` 가 생긴다. 서버는 이 frame 에 `User`·`Assistant` 만 쓰므로(§1.2) 빠지는 값을 쓰는 곳이 없다.
- CUSTOM 이름: `masc.` 를 앞에 붙인다. 예: `masc.KEEPER_CONNECTED`.
  - `passthrough.md` 는 prefix 꼴을 정하지 않는다. 예시 `com.example.cart-updated` 처럼 `.` 으로 나눈다. reverse-DNS 이름은 masc 가 가진 domain 이 없어 쓰지 않는다.
  - 스택의 생성기 `atd-native-gen` 은 wire 이름을 ASCII 영문·숫자·`_` 만 받는다(`native_ir.ml` `plain_name`). 이 단계에서 `.` 도 받게 한다. `.` 은 Swift·Kotlin 문자열 literal 에서 escape 가 필요 없어 `naming.ml` 의 전제가 그대로다. 거절 시험은 `x-y` 를 계속 거절하고 `masc.x` 를 받는지 본다.
- thinking: `KEEPER_THINKING_DELTA` 를 `REASONING_*` 로 보낸다. provider content block 하나가 reasoning 하나다. block 이 열릴 때 `REASONING_START`·`REASONING_MESSAGE_START` 를, 닫힐 때 `_END` 둘을 보낸다. thinking 의 응답과 block 은 `metadata.masc` 의 `reasoningResponse`·`thinkingBlockIndex` 로 간다.
  - `KEEPER_THINKING_SNAPSHOT`·`_SIGNATURE_DELTA` 는 CUSTOM 으로 남는다.
- `messageId`: provider 응답 하나가 text message 하나다. turn 은 `toolCallId` 와 같은 `Run_started` 의 seq 다.
  - text: `keeper-message-<runId>-<turn>-<scope>`. 서버가 쓴 글(`Unobserved_scope None`)은 `keeper-message-<runId>-<turn>-server` 다.
  - journal 에만 있는 `Unobserved_scope (Some n)` 은 scope `n` 을 쓴다. 한 턴 안에서 그 글은 scope `n` 으로 관측된 응답과 같은 응답이다.
  - reasoning: `keeper-reasoning-<runId>-<turn>-<scope>-<thinkingBlockIndex>`. 응답 하나에 thinking block 이 여럿일 수 있어 block 번호를 넣는다. 머리말이 달라 같은 scope 의 text message 와 겹치지 않는다.
  - frame 을 내지 않는 이벤트: route 가 턴마다 쓰는 `Text_message_start`(`keeper-operation-message-<operation>`), 응답이 없는 thinking(옛 journal 줄에만 있다), 열린 턴 밖의 글·thinking(tool 이벤트와 같은 규칙).
- usage: 첫 버전은 run 끝에 싣지 않는다(Q8). 1.0 에서 `usage` 는 선택 필드다(`RunFinishedEvent`·`RunErrorEvent` 의 required 에 없음). masc 클라이언트는 지금처럼 `masc.KEEPER_STREAM_MESSAGE_*` 에서 provider 메시지의 usage 를 받는다.
- `Ag_ui.protocol_version` 은 `"1.0"` 으로 바꾸고 `RUN_STARTED.protocolVersion` 에 쓴다.

#### frame 위치와 이어 받기

- journal 이벤트 하나가 frame 여럿이 된다. `REASONING_START`·`REASONING_MESSAGE_START`, 턴 끝·재시도 앞의 `_END` 가 그렇다. 응답의 첫 글 조각도 그렇다. 그 응답의 `TEXT_MESSAGE_START` 와 `TEXT_MESSAGE_CONTENT` 를 같이 낸다. projection(`Server_keeper_chat_agui_projection.project`)은 이벤트 하나에 frame 목록을 낸다.
  - route 는 operation 마다 같은 id `keeper-operation-message-<operation>` 로 journal 에 `Text_message_start` 를 쓴다(`server_routes_http_keeper_stream.ml:3350`). 이 이벤트는 frame 을 내지 않아서 continuation 턴들이 한 messageId 를 다시 쓰지 않는다.
- frame 위치는 (journal seq, 순번)이다. 순번은 그 이벤트가 낸 frame 안에서 0 부터 센다. projection 은 journal 만의 함수라 live, 재생, observer 가 같은 위치를 낸다.
- SSE `id:` 는 `<seq>:<순번>` 이다. TUI `cmd_executor.ml` 은 두 부분을 음이 아닌 십진 정수로 엄격하게 디코드한다. Dashboard 의 대화 stream(`keepers-api.ts`)은 `id:` 를 읽지 않고 `since_seq` 로 다시 붙지 않는다. 1.0 클라이언트는 이 필드를 무시한다. observer 는 정수 `seq` 와 `frame_index` 를 함께 보내고, 위치 없는 frame 은 둘 다 생략한다.
- 이어 받기: `since_seq` 는 그대로 정수 seq 다. 재생은 그 seq 의 이벤트부터(포함) 보내고, 소비자가 위치로 거른다. 묶음 중간에서 끊긴 클라이언트도 나머지 frame 을 받는다. 포함 규칙은 chat SSE 재생에만 해당한다. journal 조회와 Dashboard·TUI 의 journal 커서, `seq_is_after` 는 기존 배타 규칙을 유지한다.
  - 재생은 열린 item 을 알아야 하므로 journal 을 처음부터 projection 하고, 앞의 frame 은 보내지 않는다.
- 소비자 중복 제거는 이미 (seq, 순번)으로 거른다. Dashboard observer 의 `recordObserverPosition`(`keeper-chat-tab.ts:405`, 키는 `lib/keeper-chat-frame-position.ts:42`)과 TUI `fleet_store.ml` 의 `seen_positions`(`:97`)다.
- 위치가 없는 frame 은 둘이다. journal 이벤트에서 나오지 않은 수락·제출 오류 frame 과 기록으로 만든 끝이다.
  - journal 에 쓰지 못한 이벤트의 frame 도 bus seq 로 위치를 가진다. journal append 는 실패를 기록만 하고 넘어가서(`Keeper_chat_event_log.append`), live frame 은 그대로 나간다. 그 위치는 재생되지 않는다.
- `since_seq` 로 이어 받은 응답도 `RUN_STARTED` 로 시작한다. 앞 응답에서 연 item 의 content 가 이어서 올 수 있어 1.0 순서 규칙을 지키지 않는다. masc 클라이언트만 쓰고, 순서 시험 대상이 아니다. D3 길은 `since_seq` 를 받지 않는다.

#### observer 길

- `Keeper_chat_broadcast.operation_event` 는 operation 의 frame 을 `keeper_chat_operation_event` 로 runtime observer 에게 보낸다. 다른 곳에서 시작한 operation 을 보는 길이다.
- 읽는 곳: Dashboard `workspaces/keepers/keeper-chat-tab.ts` 와 `workspaces/keepers/keepers-api.ts` 의 `createChatStreamFrameDispatcher`(`:2331`), TUI `lib/masc_tui/protocol/wire_observer.ml:439`.
- frame 은 `chat/stream` 과 같은 projection 과 같은 위치를 쓴다. 끝도 같은 두 곳(settle hook, 큐 취소 길)에서 받는다(「run 의 끝」).
- observer 가 연결이 끊겨 끝을 놓치면 operation 기록을 다시 읽어 정리해야 한다. Dashboard·TUI 가 지금 그 길을 갖는지는 층 2-b 에서 확인하고, 없으면 더한다.

#### `/ag-ui/events`

- `server_mcp_transport_http_agui.ml` 은 SSE delivery 를 `Ag_ui.of_custom` 으로 감싸 보낸다(`MASC_EVENT`). chat projection 을 쓰지 않고, run stream 도 아니다.
- frame 시험은 이 endpoint 의 frame 함수(`masc_event_of_delivery`) 출력을 본다. 순서 시험 대상은 아니다.
- `dashboard/src` 와 `lib/masc_tui` 에서 이 경로를 부르는 곳은 없다(`rg 'ag-ui/events'`).

#### 함께 바꿀 곳

- 옛 모양 reader 는 두지 않는다(hard cut). 아래는 CUSTOM 이름, `RUN_STARTED`, `timestamp` 를 읽는 곳을 `rg` 로 모은 목록이다. 시험 파일은 뺐다.
- 서버: `lib/ag_ui/ag_ui.ml`·`.mli`, `lib/server/server_keeper_chat_agui_projection.ml`, `lib/server/server_routes_http_keeper_stream.ml`, `lib/server/server_keeper_chat_replay.ml`, `lib/server/server_sse_response.ml`, `lib/server/server_mcp_transport_http_agui.ml`, `lib/keeper/keeper_chat_broadcast.ml`, `lib/keeper/keeper_chat_events.mli`, `lib/keeper/keeper_chat_types.ml`, `lib/keeper_chat_operations/keeper_chat_operation.mli`.
- Dashboard(`dashboard/src/`): `api/attachments.ts`, `lib/keeper-chat-stream-contract.ts`, `schemas/sse.ts`(`:890` 수락 모양 검사, `:952` timestamp 검사), `workspaces/keepers/keeper-chat-tab.ts`, `workspaces/keepers/keepers-api.ts`.
- TUI: `lib/masc_tui/app/cmd_executor.ml`(SSE 위치 디코드), `lib/masc_tui/protocol/wire_fleet.ml`·`.mli`, `lib/masc_tui/protocol/wire_observer.ml`, `lib/masc_tui/screens_ops/keeper_dive.ml`, `lib/masc_tui/store/fleet_store.ml`·`.mli`.
- 스크립트: `scripts/keeper-first-turn-smoke.py:214-229`.
  - 지금은 수락 → `RUN_STARTED` → `KEEPER_REPLY_DETAILS` → `RUN_FINISHED` 순서를 단언한다.
  - 새 순서는 `RUN_STARTED` → `masc.KEEPER_TURN_STARTED` → `masc.KEEPER_REPLY_DETAILS` → `masc.KEEPER_TURN_FINISHED` → `RUN_FINISHED` 다.
  - `scripts/install-smoke.sh` 와 `.github/workflows/kata-volume-smoke.yml` 이 이 스크립트를 쓴다.
- 네이티브 앱: ATD 를 바꾸고 생성물을 다시 만든다.
- 시험: 같은 이름을 쓰는 `test/` 파일 목록은 단계 2 의 PR 본문에 남긴다. 옛 끝 규칙을 고정한 두 시험은 기대를 바꾼다. `test/test_keeper_wire_terminal.ml` 의 `test_settle_is_silent_when_terminal_already_sent`(`:249`)와 "ordinary replay already includes this exact terminal"(`:872`)이다.

### D3. `RunAgentInput` 을 받는 길을 더한다

- `POST /api/v1/ag-ui/keepers/:keeper`. 경로 이름은 단계 3 에서 정한다.
  - 요청: `Accept: text/event-stream`, `Content-Type: application/json`, 본문은 `RunAgentInput` 하나다.
  - 응답: 200 과 `text/event-stream` 이다. 본문이 `RunAgentInput` 이 아니거나 아래 표의 400 이면 이벤트 스트림 없는 HTTP 오류 상태다(`http-sse.md`).
- 인증: `chat/stream` 과 같은 bearer 다. 1.0 은 인증을 정하지 않는다(`transports/index.md`).
- 브라우저: CORS 헤더는 same-origin 과 허용된 dev origin 에만 붙는다(`lib/server/server_auth.ml:795`). 첫 버전은 서버 쪽 runtime(CopilotKit runtime, Node 의 `HttpAgent`)이 중계하는 구성만 쓴다.

#### 대화 기록은 masc 가 가진다

- 1.0 은 `messages` 를 producer 가 보는 "the complete history" 로 MUST 취급하라고 한다(`run-input.md`). 이 길은 이 규칙을 따르지 않는다.
- 모델이 보는 기록은 masc 기록이다. 클라이언트가 보낸 `messages` 에서는 마지막 user 메시지 하나만 본다. 그 뒤의 assistant·reasoning·tool 메시지는 쓰지 않는다.
- 클라이언트에서 지우기·고치기·다시 만들기를 해도 반영되지 않는다. run 의 `MESSAGES_SNAPSHOT` 이 클라이언트 화면을 masc 기록으로 되돌린다(`state.md`: snapshot 에 없는 메시지는 버린다).

#### 입력 해석

| 필드 | 받는 값과 하는 일 | 그 밖의 값 |
|---|---|---|
| `threadId` | `keeper:<경로의 keeper>` | 400. Keeper 하나에 대화는 하나라 새 thread 를 만들 수 없다. 클라이언트 설정으로 threadId 를 정해야 한다. CopilotKit 기본값은 UUID 라 설정 없이는 이 갈래다. React 는 `CopilotChat` 의 `threadId`, Core 는 agent 의 `threadId` 가 그 설정이다(Q6) |
| `runId` | 아무 문자열. 이 응답의 `RUN_*` 에 그대로 쓰고 저장하지 않는다 | — |
| `messages` 의 마지막 user 메시지 | 그 id 로 operation 을 찾거나 만든다(아래). 그 뒤에 assistant·reasoning·tool 메시지가 있어도 같다 | user 메시지가 없으면 턴을 만들지 않는다. `RUN_STARTED` → `MESSAGES_SNAPSHOT` → `RUN_FINISHED` 로 닫는다 |
| 그 메시지의 content part | text part 를 이어 붙여 입력으로 쓴다 | 다른 part 는 건너뛰고 `masc.KEEPER_INPUT_PART_SKIPPED` 를 보낸다(`run-input.md`: 쓸 수 없는 part 로 run 을 실패시키지 MUST NOT). 이은 글이 비었거나 공백뿐이면 턴을 만들지 않고 위처럼 닫는다 |
| `protocolVersion` | 없음, `1.x`, 해석할 수 없는 값. 그대로 진행하고 응답에는 `"1.0"` 을 쓴다. `1.0` 이 아니면 서버 로그에 경고한다 | 다른 major 만 `RUN_STARTED` 전에 400 이다(`versioning.md`) |
| `tools` | 무시한다. 첫 버전 Keeper 는 클라이언트 도구를 부르지 않는다 | — |
| `context` | 첫 버전은 모델에 넘기지 않는다. `run-input.md` 의 SHOULD 를 따르지 않는 곳이다(Q6) | — |
| `state`, `forwardedProps`, `parentRunId` | 무시한다 | — |
| `resume` | 없거나 비어 있음 | 400. masc 는 interrupt 를 내지 않는다 |

#### operation 찾기와 중복 전송

- operation id: (보낸 주체, keeper, 마지막 user 메시지 id)의 sha256 앞 32자에 `agui-` 를 붙인다. `Keeper_operation_id` 규칙(영문·숫자·`_`·`-`·`.`, 128 byte 이하)을 늘 지킨다.
- 마지막 user 메시지를 U 라 하면, 응답은 다음 셋 중 하나다.
  1. U 의 operation id 로 operation 이 있으면 그 operation 에 붙는다.
  2. 없고 U 의 id 가 masc 가 snapshot 에 준 id 면 그 id 가 가리키는 operation 에 붙는다. snapshot 으로 받은 메시지를 클라이언트가 다시 보낸 경우다.
     - 이 Keeper 의 operation id 면 그 operation 이다. 행이 아직 없는 user 메시지는 snapshot 에서 operation id 를 받는다(「이벤트 순서」).
     - user 행 id 면 그 행의 delivery key `Operation <id>` 가 가리키는 operation 이다. 다른 key 의 행(connector 입력 등)이면 턴을 만들지 않고 `RUN_STARTED` → `MESSAGES_SNAPSHOT` → `RUN_FINISHED` 로 닫는다.
     - id 의 문자열 모양으로 가르지 않는다. `Keeper_operation_id.of_string` 으로 읽은 값으로 operation 을 찾고, 없으면 행을 찾는다.
     - 붙기 전에 U 의 글을 snapshot 이 그 id 로 보낸 글과 비교한다. operation id 면 operation 입력의 글, user 행 id 면 그 행의 글이다. 다르면 붙지 않고 `RUN_ERROR` 하나로 끝낸다. code 는 `idempotency_conflict` 다(정함 2026-12-01 운영자, 아래 표 「고쳐 보냄」). 클라이언트가 snapshot 으로 받은 메시지를 고쳐 다시 보낸 경우다.
     - 행은 글을 가려서 저장한다(`Keeper_secret_redaction`). 그래서 행과 비교할 때는 U 의 글을 지금 설정으로 가린 뒤 sha256 끼리 비교한다. sha256 은 append-once 색인이 user 행마다 가진다. 행 id 는 `Keeper_chat_store.user_row`, operation id 는 `accepted_user_row` 로 읽고, 비교할 값은 `user_text_sha256` 로 만든다. 비교하려고 history page 를 읽지 않는다.
     - 행을 쓴 뒤 가리기 설정이 바뀌면(비밀값을 더하거나 바꿈) 같은 글도 다르게 가려진다. 그 글이 바뀐 값을 담고 있으면 다시 보낸 글은 「고쳐 보냄」으로 거절된다. 붙지 않는 쪽으로 틀리므로 턴이 두 번 돌지는 않는다.
     - 행 id 로 보낸 글은 operation 이 입력을 아직 가져도 행과 비교한다. 행 id 를 가진 클라이언트는 snapshot 이 준 가린 글을 들고 있기 때문이다. 그래서 가린 뒤 행과 같아지는 글은 붙는다. 모양으로 찾는 비밀값(`sk-proj-…` 등)은 어떤 값이든 `[REDACTED]` 가 되므로, 그 자리만 다른 값으로 바꾼 글도 붙는다. 등록된 값으로 찾는 비밀값은 그 값 그대로일 때만 같아진다.
     - 끝난 operation 은 입력을 지우므로(`keeper_chat_operation_reducer.ml`) 그 user 행과 비교한다. 첫 턴 전에 취소되어 둘 다 없으면 비교할 글이 없어 붙는다.
     - user 행 id 도 같은 색인으로 찾는다. 색인은 provenance 가 없는 행(connector 의 ambient 메시지 등)까지 모든 user 행을 안다. `Operation` key 의 accepted user 행이 아니거나, 행이 가리키는 operation 이 더는 없으면 턴 없이 닫는다. 같은 id 의 user 행이 둘이거나, 행이 key 를 오염시켰거나, 그 key 가 격리돼 있으면 `store_unreadable` 이다.
  3. 둘 다 아니면 U 로 새 operation 을 만든다.
- operation 저장소는 같은 id 를 다시 받으면 있는 operation 을 돌려준다. 같은 id 에 다른 입력이면 `Idempotency_conflict` 를 낸다(`lib/keeper_chat_operations/keeper_chat_operation_store.mli:14`). 판정은 Keeper 의 Owner 안에서 하므로, 동시에 온 요청 둘이 operation 둘을 만들지 않는다.

| 경우 | 동작 |
|---|---|
| 답이 일부 온 뒤 끊겨 다시 보냄(새 runId) | 같은 operation 에 붙는다. SDK 는 `TEXT_MESSAGE_START` 에서 assistant 메시지를 `messages` 에 쌓으므로 마지막 메시지가 assistant 여도 U 로 찾는다. 끝날 때 snapshot 으로 답을 받는다(아래 상태 표) |
| 큐에서 기다리는 중 다시 보냄 | 같은 operation 에 붙는다. 턴은 한 번만 돈다 |
| 앞 메시지가 operation 이 되기 전에 거절됨(400, `keeper_not_started`) | 그 메시지에는 operation 이 없다. 새 마지막 user 메시지가 입력이 된다. 거절된 메시지는 쓰지 않고, snapshot 이 화면에서 지운다 |
| 끝난 operation 의 메시지를 다시 보냄 | 붙어서 기록 행으로 만든 snapshot 과 끝을 받는다. 같은 말을 다시 시도하려면 클라이언트가 새 메시지로 보내야 한다 |
| 같은 id 의 메시지를 고쳐 보냄 | `Idempotency_conflict`. 응답은 `RUN_ERROR` 하나다. code 는 `chat/stream` 과 같은 공개 코드 `idempotency_conflict` 다(`Keeper_chat_public_error`). 스트림은 `RUN_ERROR` 로 시작해도 된다(`lifecycle.md`). 클라이언트 id 면 operation 저장소가(1번), snapshot 이 준 masc id 면 위의 글 비교가(2번) 판정한다 |

- paused Keeper 는 거절하지 않는다. operation 은 큐에 들어가고, 응답은 큐 대기와 같다.
- 클라이언트 메시지 id 는 저장하지 않는다(정함 2026-12-01 운영자). operation id 를 만드는 데만 쓴다. snapshot 은 그 메시지를 masc 의 id 로 보낸다(「snapshot 의 id」).

#### 이벤트 순서

- 이 operation 의 내용은 기록 행으로만 보낸다. journal 을 frame 으로 다시 보내거나, journal 을 접어 snapshot 을 만들지 않는다.
  - journal 로 다시 보내면 글이 두 번 쌓인다. 1.0 클라이언트는 이미 가진 id 의 `TEXT_MESSAGE_START` 를 그 메시지를 다시 여는 것으로 보고 글을 덧붙인다(`text-messages.md`).
  - journal 을 접은 snapshot 은 클라이언트가 받은 답을 지울 수 있다. 클라이언트는 snapshot 에 없는 assistant·tool 메시지를 버린다(`state.md`).
    - journal 쓰기는 실패해도 턴을 멈추지 않는다(`keeper_chat_event_log.mli` `append`). 보존 기간이 지나면 지워진다(`server_runtime_startup_maintenance.ml`).
    - continuation 턴 하나의 쓰기가 통째로 빠지면 seq 는 이어지고 마지막 이벤트도 앞 턴의 경계라, journal 만 봐서는 빠진 것을 알 수 없다.
  - 각 요청의 user 행은 그 요청의 operation id로 찾는다. 답·tool 행은 `batch_membership.execution_id`의 delivery key로 찾고, 묶음이 없으면 요청의 operation id를 쓴다(`Server_keeper_operation_transcript.persist`). 미뤄진 runtime 시도(`Runtime_deferred`)는 tool 행만 쓴다(`tools_only`).
  - 채팅 기록 행에서 snapshot 을 만든다. 채팅 행과 trace 의 thinking 줄에는 본문이 없고, trace 는 metadata 를 남긴다(`trajectory.mli` `withheld_thinking_entry`). operation journal 의 thinking 보존과 live 제한은 아래 「reasoning」을 따른다.
- 응답은 live를 먼저 등록하고 operation 을 만들거나 찾은 뒤, 그 결과와 기록 상태로 갈린다.
- 이 요청이 operation 을 새로 만들었으면(submit 의 `existing = false`) live frame 을 보낸다. live 를 먼저 등록했으므로 이 operation 의 이벤트는 모두 live 로 온다. submit 결과의 `existing` 으로 안다. live 에는 「reasoning」의 송신 규칙을 적용한다.
- 이미 있던 operation 에 붙으면 첫 claim 사실을 보지 않는다. 그 사실은 저장하지 않는다(정함 2026-12-01 운영자). `Queued` 는 claim 여부와 상관없이 하나로 다룬다.
  - 이 목적으로 저장한 사실은 없다. `claim_next` 는 native call 행을 쓰지 않고, journal 은 fail-open 이고 보존 기간이 지나면 지워진다.
  - 「`Queued` 이고 direct semantic execution 행이 없으면 claim 된 적 없다」는 지금 코드에서 읽어 낼 수 있다. running → queued 는 `requeue_continuation_with_db` 하나뿐이고(`keeper_chat_operation_store.ml:2276`), 그 호출 9곳이 같은 transaction 에서 그 행을 쓰거나 그 행이 있어야 들어간다(#55982 리뷰).
  - 이 판정은 쓰지 않는다(정함 2026-12-01 운영자, 위 사실을 알린 뒤 다시 물음). 이 목적으로 둔 필드가 아니라 호출 9곳의 관례다. 새 requeue 길이 그 행을 쓰지 않으면 판정이 조용히 틀리고, client 는 앞 턴의 글을 놓친다.
  - 새 필드는 durable truth 를 지키는 데 필요하지 않다. 없어도 답이 틀리지 않고, 큐에 있는 operation 에 다시 붙은 client 가 live frame 대신 끝에서 한 번에 받을 뿐이다.

| 경우 | 응답 |
|---|---|
| 새로 만든 operation | `RUN_STARTED` → `MESSAGES_SNAPSHOT`(기록과 U) → live frame(「reasoning」 규칙 적용) → 기록으로 만든 끝 |
| 이미 있던 `Queued` | `RUN_STARTED` → SSE comment → operation 이 끝나면 `MESSAGES_SNAPSHOT`(끝난 상태의 행) → 끝. live frame 은 보내지 않는다 |
| 이미 있던 `Running` | 위와 같다 |
| `Succeeded`·`Failed`·`Cancelled` | `RUN_STARTED` → `MESSAGES_SNAPSHOT`(기록과 이 operation 의 행) → 기록으로 만든 끝(D2 「run 의 끝」) |
| 끝났는데 행 읽기가 `Error` | `RUN_STARTED` → `masc.KEEPER_RESTORE_FAILED` → 기록으로 만든 끝. snapshot 을 보내지 않으므로 클라이언트가 가진 메시지는 그대로다 |

- 「행 읽기가 `Error`」는 없음과 다르다. 행 저장소는 깨진 행을 없음으로 읽지 않고 `Error` 로 돌려준다(`keeper_chat_store.mli` `append_assistant_message_once` 주석). 행이 하나도 없는 끝(첫 턴 전에 취소됨)은 snapshot 에 U 만 든다.
- 새로 만든 operation 과 붙은 `Queued`·`Running` 에서도 snapshot 을 만들 행 읽기가 `Error` 면 snapshot 자리에 `masc.KEEPER_RESTORE_FAILED` 를 보낸다. 쓰는 중이라 덜 쓰인 마지막 행도 `Error` 다(`keeper_chat_history_page.mli` `read`). 클라이언트는 가진 메시지를 그대로 두고, 다음 run 의 snapshot 으로 맞춘다.
- 끝은 늘 기록에서 만든다. 붙은 응답이 run 을 실패로 알리는 것은 기록이 `Failed` 일 때뿐이다. 돌고 있거나 성공한 operation 에 복원 오류 `RUN_ERROR` 를 보내지 않는다.
- 기다린 뒤 읽는 행은 이미 있다. 행은 턴 안에서 쓰고(`persist_operation_attempt`), settle hook 은 턴과 그 publisher 가 끝난 뒤 불린다(`:3395` 주석).
- 기다리는 동안 run 은 열려 있고 SSE comment 만 온다. 큐 대기와 같은 모양이다(「못 하는 것」).
- snapshot 은 masc 기록과 같다. 기록에 없는 것은 1.0 클라이언트 화면에서도 없어진다.
- snapshot 범위: masc 기록의 마지막 N 행과 이 operation 의 행이다. user 행이 아직 없으면 operation source 의 메시지로 채운다.
  - N 은 단계 3 에서 응답 크기를 재고 정한다. 잘라 보내면 클라이언트 화면에서 그보다 앞 메시지가 지워진다. 다른 connector 에서 온 메시지도 masc 기록이라 들어간다.
- reasoning: 이 길은 snapshot 에도 live 에도 reasoning 을 넣지 않는다(정함 2026-12-01 운영자, 아래 사실을 알린 뒤 다시 물음). masc 앱·Dashboard 의 live thinking 은 그대로다.
  - 채팅 기록 행과 trace 에 thinking 본문이 없다. operation journal 에는 비밀값을 가린 thinking delta 와 snapshot 이 일정 기간 남을 수 있다(`Keeper_chat_event_log`). journal 은 fail-open 이고 보존 기간 뒤 정리된다. 이 길의 snapshot 은 채팅 행에서만 만들므로 journal 의 thinking 을 복원하지 않는다.
  - 외부 응답으로 내보낼 projected frame 에서 reasoning 계열 `REASONING_*`, 본문을 담는 `masc.KEEPER_THINKING_SNAPSHOT`, 서명 크기만 담는 `masc.KEEPER_THINKING_SIGNATURE_DELTA` 를 제외한다. frame 종류와 CUSTOM 이름의 타입을 기준으로 구분한다.
  - `@ag-ui/client` 1.0.5 는 snapshot 에 reasoning 이 없으면 클라이언트의 reasoning 을 그 자리에 남기고, 바뀐 메시지는 뒤에 붙인다(`apply/default.ts:1327-1346`). live 로 reasoning 을 받은 클라이언트는 다음 snapshot 에서 그 reasoning 이 자기 질문 위로 올라가고, 턴마다 맨 위에 쌓인다. SDK 를 실제로 돌려 확인했다(두 턴, 결과 `[reasoning(1턴), user 1, assistant 1, user 2, ...]`).
  - 글 없는 reasoning 자리를 snapshot 에 넣으면 순서는 맞지만 live 로 본 글이 다음 턴에 비고, 창 안 어느 턴에도 trace 가 없으면 다시 위로 올라간다.
  - 외부 클라이언트에서 reasoning 을 다시 표시하려면 snapshot 이 사용할 지속적인 본문 출처와 보존·노출 계약을 별도로 정한다.
- 행 → 메시지:

| 행 | 메시지 |
|---|---|
| `User` | user. content 는 글이다. 첨부는 첫 버전에서 넣지 않는다. 글이 빈 행(첨부만 보낸 메시지)은 넣지 않는다 |
| `Assistant` | assistant. content 는 행의 글이다. 글이 빈 행은 넣지 않는다 |
| `Tool` | assistant 의 `toolCalls` 하나. 메시지 id 와 tool call id 는 모두 행 id 다(provider id 는 D2 처럼 id 로 쓰지 않는다). 함수 이름은 행의 `tool_call_name`(읽을 때 빈 값을 거절함), 인자는 행의 content 다. 결과(`ToolMessage`)는 Q2 전까지 넣지 않는다 |
| `System` | system. 승인 단계 행(`approval_lifecycle` 이 있는 행)은 넣지 않는다. 글이 비어 있고 승인 내용은 typed field 로만 있으며, 1.0 클라이언트는 승인하지 않는다(「못 하는 것」) |
| `Request_failure` | 넣지 않는다. 1.0 메시지에 실패 자리가 없고, 지금 run 의 실패는 `RUN_ERROR` 가 알린다 |

- snapshot 의 id 는 모두 masc 가 정한다(정함 2026-12-01 운영자). 행 id 를 쓰고, 행이 아직 없는 이 operation 의 user 메시지는 operation id 를 쓴다. 클라이언트 id 와 live id 는 쓰지 않는다.
  - 이유: `@ag-ui/client` 1.0.5 는 id 가 같은 메시지를 그 자리에서 바꾸고, 새 id 는 뒤에 붙이고, snapshot 에 없는 메시지는 버린다. id 가 일부만 맞으면 순서가 깨진다. 예: 클라이언트 `[U1, A1(live id), U2]` 에 user 만 같은 id 인 snapshot 이 오면 `[U1, U2, A1]` 이 된다.
  - masc id 만 쓰면 맞는 것은 앞선 snapshot 으로 받은 오래된 메시지뿐이다. 나머지는 모두 바뀌어 snapshot 순서대로 뒤에 붙으므로 순서가 맞다.
  - 행으로는 live id 를 다시 만들 수 없다. live id 는 턴 seq·stream scope·block index 로 만드는데(D2) 행에는 그 값이 없다. 그래서 클라이언트는 live 로 받은 메시지를 snapshot 때 한 번 바꿔 그린다.

#### 첫 버전에서 1.0 클라이언트가 못 하는 것

- 큐 대기와 승인 대기 동안 run 은 열려 있고 SSE comment 만 온다. 무엇을 기다리는지는 `masc.` CUSTOM 이라 보이지 않는다(Q1, Q3).
- 승인은 Dashboard·TUI 에서 한다.
- 연결을 끊어도 operation 은 취소되지 않는다. 다시 보내면 붙는다. 외부 클라이언트의 취소는 없다.
- 클라이언트가 live frame 을 `keeper_chat_max_queued_events`(4,096)개 넘게 받지 못하고 밀리면 응답은 끝 없이 닫힌다. 일부 frame 을 잃었으므로 끊긴 연결과 같이 다룬다. operation 은 계속 돌고, 메시지를 다시 보내면 붙어서 snapshot 과 끝을 받는다.
- 기다리는 동안 operation 기록을 읽지 못하면 SSE comment 도 보내지 않는다(`chat/stream` heartbeat 와 같다). 기록에서 끝을 만들 수 없으므로 다시 읽힐 때까지 run 은 열려 있다.
- 실행 중이거나 continuation 을 기다리는 operation 에 다시 붙으면 남은 글이 흐르지 않는다. 끝나면 snapshot 으로 한 번에 보인다(Q7).
- text part 가 하나도 없는 메시지(이미지만)는 턴 없이 닫히고, snapshot 이 그 메시지를 화면에서 지운다. 알림은 `masc.` CUSTOM 뿐이라 1.0 클라이언트 사용자는 이유를 볼 수 없다.

### D4. 외부 클라이언트로 확인한다

- `@ag-ui/client` 의 `HttpAgent` 를 Node 에서 띄워 로컬 서버에 붙는다. 확인할 것:
  - run 하나를 끝까지 받는다.
  - 답이 일부 온 뒤 끊고, SDK 가 쌓은 `messages` 로 다시 보내 같은 답을 한 번만 받는다.
  - 큐에서 기다리는 중 다시 보내도 턴이 한 번 돈다.
  - snapshot 을 받은 뒤 클라이언트의 메시지 순서가 masc 기록 순서와 같다.
- 받은 이벤트와 SDK 경고를 PR 본문에 남긴다.
- CopilotKit 화면에서 대화가 보이는지는 사람이 확인한다.

## 3. 하지 않는 것

- 클라이언트가 보내는 도구(frontend tools), `STATE_*`, `SUBAGENT_*`, protobuf binding.
- 승인을 interrupt 로 바꾸기(Q1).
- 외부 클라이언트의 취소와 새 thread.
- image part 를 masc 첨부로 받기.
- Dashboard·TUI 를 `@ag-ui/client` 나 CopilotKit 으로 바꾸기.
- 이어 받기를 없애기. masc 클라이언트가 계속 쓴다.

## 4. 단계

- 순서:
  1. 네이티브 앱 RFC 의 단계 1 스택 #55396 이 main 에 들어간다. 이 RFC 는 그 스택의 ATD 와 생성기를 쓴다.
  2. 이 RFC 의 단계 1·2.
  3. 네이티브 앱 RFC 의 단계 2(기록 쪽, 요청 본문, 첨부 meta, CUSTOM payload, 목록 행). CUSTOM payload 를 새 이름 위에서 타입으로 적는다.
  4. 이 RFC 의 단계 3. `RunAgentInput`·`Message` 는 OCaml 전용 ATD 에 둔다. frame 의 `MESSAGES_SNAPSHOT.messages` 는 네이티브 생성물에 `json` 으로 간다. 네이티브 생성기는 `"type"` 으로 갈리는 합만 받고(`tools/atd-native-gen/native_ir.ml`) `Message` 는 `"role"` 로 갈린다. masc 앱은 이 길을 쓰지 않는다.
  5. 네이티브 앱 RFC 의 단계 3(Apple 앱).
- 3 과 4 는 서로 기다리지 않는다. 같은 ATD 를 고치므로 나중 것을 먼저 들어간 것 위에 다시 얹는다. 네이티브 단계 2 가 기록 쪽을 `Message` 모양으로 받을지는 그쪽에서 정한다.
- 네이티브 앱 RFC 의 단계 번호는 #55489(그 RFC 의 단계 나누기, 아직 병합 전)의 것이다.

1. **스키마 사본과 검사기**
   - 사본, `SOURCE`, 검사기를 넣는다. fixture 어긋남 규칙을 `check` alias 로 옮긴다. 시험은 모든 fixture 가 통과하는 층에서 켠다. 그 전 층은 위반 수를 PR 본문에 남긴다.
   - 확인: 검사기가 지금 fixture 에서 §1.1 과 같은 수를 낸다. 같은 입력에서 Python `jsonschema`(측정에 쓴 것)와 판정이 같다. 이 비교는 로컬에서만 한다.
2. **wire 를 1.0 모양으로**
   - 층마다 서버, masc 클라이언트 셋, fixture 를 같이 바꾼다. 각 층의 CI 가 깨지지 않게 하기 위해서다.
   - 층 2-a: timestamp, `metadata.masc`, `toolCallId` 와 `providerToolCallId`, role.
   - 층 2-b: 응답 머리, 턴 CUSTOM, 기록으로 만드는 끝과 그 세 길, CUSTOM 이름과 생성기의 `.`, thinking, `messageId`, 두 SSE reader 와 observer 위치의 동시 전환, smoke 스크립트.
     - PR 넷으로 나눠 쌓는다. 각 PR 이 서버와 masc 클라이언트를 같이 바꿔 main 이 늘 돈다.
       - ①: CUSTOM 이름의 `masc.` 와 생성기의 `.`.
       - ②(#55857 로 병합): frame 위치 `(seq, 순번)`, SSE `id:`, 소비자 중복 제거, `since_seq` 포함 재생. frame 내용은 그대로라 순번은 늘 0 이다.
       - ③: 응답마다 `messageId`, `REASONING_*`, 열린 item 닫기.
       - ④a: 응답 머리, 턴 CUSTOM, 기록으로 만드는 끝(settle hook, heartbeat, 재생 뒤 보충), smoke 순서.
       - ④b: 큐 취소 직후의 live 끝. `operation_runner` 에 `on_queued_operation_cancelled` 를 더하고, Owner 가 취소 commit 뒤 부른다.
     - `messageId` 가 2-b 인 이유: 응답마다 message 를 열면 이벤트 하나가 frame 둘을 낸다(「frame 위치와 이어 받기」). 그 위치 `(seq, 순번)` 이 2-b 에서 생긴다. `TOOL_CALL_*` 는 이벤트 하나에 frame 하나라 2-a 에서 바꿀 수 있다.
   - 층 2-c: fixture 를 생성자마다 채우고 frame 시험과 순서 시험을 켠다.
     - 첫 PR: Q5(`TOOL_CALL_ARGS` 는 `delta` 만, 덮어쓰기는 `masc.KEEPER_TOOL_CALL_ARGS_REPLACED`)와 스키마 시험을 `check` 로 옮기기.
     - 둘째 PR: CUSTOM 이름마다 projection 으로 만든 fixture(이름 32개, fixture 모두 62개).
     - 셋째 PR: 순서 검사기와 기록한 응답 6개.
     - 넷째 PR: TUI 가 응답 머리가 아니라 run 끝에서 stream 을 닫는다.
     - 다섯째 PR: run 끝을 보내는 모든 길이 journal 에 열린 채 남은 item 을 먼저 닫는다(#55930·#55963 리뷰 P2). 기록한 응답에 「끊긴 턴 뒤 큐 취소」를 더한다.
     - 여섯째 PR: 첨부 fixture 를 store meta 길로 만들고, projection 과 같은 손 case 를 지운다(#55964 리뷰 P2·P3-2).
     - 일곱째 PR: `masc.MASC_EVENT` fixture 를 `/ag-ui/events` 의 frame 함수로 만든다(#55964 리뷰 P3-1).
     - 여덟째 PR: 재시작 뒤 다시 실행된 operation 의 live projection 을 journal fold 에서 시작한다(#55970 리뷰 P2).
     - TUI `fleet_store` 는 run 끝(`Chunk_turn_done`·`Chunk_run_cancelled`·`Chunk_error`)에서 stream 을 닫는다. 응답 머리의 끝 상태(`Succeeded`·`Failed`·`Cancelled`)로는 닫지 않으므로, 끝난 operation 에 붙어도 재생 frame 과 실패 메시지를 받는다. 이 RFC 전에는 머리로 닫았다.
   - 확인: 두 시험 통과, `toolCallId` 가 live·재생·observer 에서 같고 runtime attempt 재시도·provider 요청 재시도(`masc.KEEPER_PROVIDER_RETRY`)·continuation 턴·묶인 member 사이에서 겹치지 않는 시험, 닫힌 턴 뒤의 tool 이벤트를 거절하는 시험, 끝을 보내는 세 길마다 시험(성공 직후 heartbeat, 큐 취소 live, 끝난 뒤 다시 붙기), observer 가 성공·취소 끝을 받는 시험, frame 여럿을 내는 이벤트 중간에서 끊고 이어 받아 빠짐·겹침이 없는 시험, continuation 이 남은 operation 에서 턴 `Event_error` 뒤에 다음 턴이 와도 live·재생·observer 가 run 을 닫지 않고 끝을 기록에서 한 번 받는 시험, settle 의 `Event_error` 까지 재생한 `Failed` 에 `RUN_ERROR` 가 한 번 오는 시험, failure projection 이나 journal 쓰기가 실패해도 live·observer 가 `Failed` 끝을 받는 시험, settle 이 새로 쓴 `Event_error` 가 live 와 재생에 같은 위치로 오는 시험(heartbeat 가 settle hook 보다 먼저 닫는 순서에서는 live 에 없고 재생에만 있는 것까지), Dashboard·TUI 기존 시험 통과, 네이티브 생성물 decode 시험 통과, smoke 스크립트 로컬 실행.
3. **`RunAgentInput` 길**
   - 정함(2026-12-01): 첫 claim 사실은 저장하지 않는다. snapshot id 는 masc 가 정한 것만 쓰고, 이 길은 reasoning 을 보내지 않는다. 고쳐 다시 보낸 masc id 메시지는 conflict 다(「이벤트 순서」「operation 찾기」). CopilotKit 이 보내는 값은 Q6 에서 쟀다.
   - 확인: 새로 만든 operation 의 응답이 끝 전에 live frame 을 받는 시험, 입력 해석 표의 행마다 시험, 중복 전송 표의 행마다 시험(붙은 응답의 최종 글이 한 번인지 포함), `MESSAGES_SNAPSHOT` 을 포함한 응답이 순서 시험을 통과, snapshot frame 이 스키마 사본의 `MessagesSnapshotEvent` 를 통과.
   - 이벤트 순서의 상태 표 행마다 시험: 첫 턴 전 큐, continuation 대기, active native call 중 재시작해 다시 대기하는 경우, 실행 중, 성공, 실패, 첫 턴 전 취소와 continuation 뒤 취소, 행 읽기 `Error`. 묶음의 실행 head가 아닌 member로 다시 붙었을 때와 같은 operation 에 여러 번 다시 붙었을 때 snapshot 의 메시지 id 가 매번 같은지도 본다. 새 operation 에 thinking delta·snapshot·signature 이벤트를 보내서 외부 live 응답에 thinking 본문이나 해당 frame 이 없고 assistant 글은 도착하는지 본다. 고쳐 다시 보낸 masc id 메시지가 `idempotency_conflict` 인지도 본다. journal 을 지운 끝난 operation 에 붙어도 답이 기록 행과 같은지도 본다.
4. **외부 클라이언트 확인**(D4)

## 5. 열린 질문

- **Q1. 승인과 interrupt.** masc 는 턴을 그 호출에서 멈추고 운영자 답을 기다린다. 1.0 은 run 을 interrupt 로 끝내고 클라이언트가 새 run 으로 답한다. 외부 클라이언트가 승인하게 하려면 run 의 끝과 턴의 끝을 나눠야 한다. 운영자가 승인할 곳(TUI, Dashboard, 외부 클라이언트)을 먼저 정한다.
- **Q2. 도구 결과.** `TOOL_CALL_RESULT` 는 `content` 가 필수다. tool-call 저장소에서 결과를 읽어 실을지 정한다. 결과 크기와, 결과에 든 비밀값을 가리는 규칙이 같이 정해져야 한다.
- **Q3. provider native 도구, 큐 대기와 `ACTIVITY_*`.** `ACTIVITY_*` 는 `messages` 로 되돌아가지 않는 진행 표시다. native 도구의 진행과 큐 대기가 그 뜻에 맞는지 이벤트마다 본다.
- **Q4. 검사기.** 정함(2026-11-30 운영자): pip 를 쓰지 않는다. 2026-11-28 `opam search` 로 JSON Schema 2020-12 검사기를 찾지 못했고, Python `jsonschema` 를 쓰면 `type-check` job 에 설치가 는다. 그래서 이 스키마가 쓰는 키워드만 OCaml 로 검사한다(D1).
- **Q5. 인자 `snapshot`.** 정함(2026-12-01 운영자): 보낸 글과 같으면 frame 없음, 보낸 글로 시작하면 늘어난 부분만 `delta`, 앞부분이 다르면 `masc.KEEPER_TOOL_CALL_ARGS_REPLACED`(D2 「`snapshot`」). snapshot 은 OpenAI 호환·Ollama 서버가 `arguments` 를 문자열 대신 JSON 객체로 보낼 때와 Gemini 가 같은 값을 다시 보낼 때 온다(agent_sdk `InputJsonSnapshot`).
- **Q6. CopilotKit 이 기본으로 보내는 값.** 측정함(2026-12-01, `@copilotkit/core`·`@copilotkit/runtime` 1.90.2, `@ag-ui/client` 1.0.5).
  - 방법: `CopilotKitCore`(React hook 아래의 client)를 Node 에서 돌려 `CopilotRuntime`(v2, `HttpAgent` 하나)에 붙이고, `HttpAgent` 가 부르는 주소에 요청을 기록하는 로컬 서버를 뒀다. 밖으로 나가는 요청은 막고 기록했고 0건이었다.
  - runtime 은 client 가 보낸 본문을 그대로 agent 에 넘긴다. 아래 값은 Node 에서 돌린 `CopilotKitCore` 가 정한 값이다. React provider 와 브라우저는 돌리지 않았다.
  - `protocolVersion`: `"1.0"`. `state`: `{}`. `parentRunId`: 없음.
  - `threadId`: agent 마다 만든 UUID. 같은 agent 의 run 끼리는 같다.
    - Core 를 직접 쓸 때는 그 agent 의 `threadId` 를 바꾼다(`@ag-ui/client` `AgentConfig.threadId`, `AbstractAgent.threadId` setter).
    - React 의 `CopilotChat` 은 마운트할 때 agent 의 `threadId` 를 자기 값으로 덮어쓴다. 그 값은 prop 또는 chat configuration 의 `threadId` 이고, 없으면 새 UUID 다(`@copilotkit/react-core` 1.90.2 배포물, #55982 리뷰). 그래서 React 앱은 그 `threadId` 를 `keeper:<name>` 으로 줘야 한다. 실제 화면은 D4 에서 확인한다.
  - `runId`: run 마다 만든 UUID.
  - `messages`: run 마다 그 thread 의 기록 전체. 앞 run 의 assistant 메시지도 agent 가 준 id 로 들어 있다.
  - `tools`: 기본은 `[]`. frontend tool 을 등록하면 `{name, description, parameters(JSON Schema)}`.
  - `context`: Core 측정에서는 기본이 `[]` 이고, 앱이 넣은 항목만 `{description, value}` 로 왔다. React provider 는 A2UI·Open Generative UI 를 켜면 앱 코드 없이 catalog·schema·design guideline 을 `context` 에 넣는다(#55982 리뷰). 기본 구성에서 켜지는지는 확인하지 않았다.
  - `forwardedProps`: 늘 `__copilotkitRequestId`(요청마다 UUID)가 있고, 앱이 정한 `properties` 가 더해진다.
  - 헤더(runtime → agent): `content-type: application/json`, `accept: text/event-stream`. 인증 헤더는 `HttpAgent` 의 `headers` 로 따로 줘야 한다.
  - `context` 를 모델에 넘기지 않는 첫 버전 동작을 바꿀 근거는 측정에서 나오지 않았다.
- **Q7. 실행 중 다시 붙기의 이어 흘리기.** 첫 버전은 끝날 때 snapshot 으로 보낸다. 실행 중에 이어 흘리려면 그 시점까지의 내용을 journal 에서 만들어야 하고, 아래가 같이 정해져야 한다.
  - journal 이 빠짐없다는 판정. seq 연속만으로는 continuation 턴 하나가 통째로 빠진 경우를 못 잡는다.
  - live owner 의 위치와 journal 끝을 맞대는 길.
  - 열린 tool call 의 인자. 1.0 은 다시 연 call 의 인자를 덧붙이고(`tool-calls.md`), `@ag-ui/client` 1.0.5 는 첫 `TOOL_CALL_ARGS` 로 바꾼다(`replaceToolCallArgs`). snapshot 에 인자를 빈 문자열로 두면 두 읽기가 같아진다. `FunctionCall.arguments` 는 필수 string 이다.
  - 열린 reasoning span 을 다시 여는 규칙은 1.0 에 없다.
- **Q8. run 끝의 usage.** 정확히 싣으려면 셋이 정해져야 한다.
  - 묶음 실행: 모델 호출 하나를 member journal 마다 쓴다(`keeper_chat_operation_batch.mli`, `event_for_member`). member 마다 실으면 N 배로 센다. 한 member(`operation_id = execution_id`)만 싣고, 그 member 가 취소될 때의 처리를 정한다.
  - provider 이름: `KEEPER_STREAM_MESSAGE_START` 에는 model 만 있다. 1.0 은 provider·model 마다 한 항목이다(`RunFinishedEvent.usage`). `runtime_id` 를 쓸지 비울지 정한다.
  - 빠짐없음: `Succeeded.outcome_ref` 는 마지막 턴의 `turn_ref` 다. 그 턴의 `Run_finished` 가 journal 에 있는지까지 봐야 continuation 턴이 통째로 빠진 경우를 잡는다.
  - 계산법은 정해져 있다. `api_usage` 는 `input_tokens`·cache 쓰기·cache 읽기를 따로 두고, 1.0 `inputTokens` 는 둘을 포함한다.
