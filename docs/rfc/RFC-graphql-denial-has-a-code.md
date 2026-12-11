---
rfc: "graphql-denial-has-a-code"
title: "A GraphQL Permission Denial Carries a Code"
status: Draft
created: 2026-12-11
updated: 2026-12-11
author: vincent
related: ["a-client-asks-by-name-and-the-shape-is-written-once"]
---

# RFC graphql-denial-has-a-code: GraphQL 권한 거부에는 코드가 달려요

## 0. 요약

TUI 는 REST 로 읽을 때 `Http_error { status = 401 | 403 }` 를 받으면 그 읽기의 거부 latch(`*_auth_denied`)를 세우고 "CanAdmin 필요" 안내를 띄워요. 같은 읽기를 GraphQL 로 옮기면 권한 거부가 HTTP 200 과 `errors[0].message`(자유 문자열)로 와서 이 분기가 닿지 않아요.

이 RFC 는 거부에 닫힌 코드를 달아요.

- 서버는 resolver 의 권한 거부를 `extensions.code = "FORBIDDEN"` 이 달린 GraphQL 오류로 내요.
- TUI 는 응답 envelope 의 이 코드를 보고 `Http_error { status = 403 }` 로 바꿔 기존 분기를 타요.
- 메시지 문구는 보지 않아요. 문자열 분류기를 만들지 않아요.

## 1. 일어난 일

PR #58366(TUI 검증 증거 탭을 GraphQL 로 읽기)에 리뷰 P2 가 달렸어요. 거부가 `errors` 로 오니 "CanAdmin 필요" 안내와 재요청 중단이 닿지 않는다는 지적이에요. 같은 모양이 이미 병합된 읽기에도 있어요.

| 확인한 것 | 값 | 근거 |
|---|---:|---|
| `CanAdmin` 인 Query 필드 | 9 | `lib/graphql_api.ml` 의 `field_permissions` |
| 그 필드를 TUI 가 GraphQL 로 읽는 `.atd` | 9 | `lib/masc_tui/protocol/*_graphql/*.atd` |
| 거부 latch 가 있는 읽기 | 4 | `checkpoints_auth_denied`, `prompt_capture_auth_denied`, `late_approval_auth_denied`, `async_requests_auth_denied` |
| 그 latch 를 세우는 곳 | 읽기마다 1곳 | `mark_*_denied` 는 `Http_error { status = 401 \| 403 }` 분기에서만 불려요 |
| GraphQL 응답의 HTTP 상태 | `OK` 와 `Bad_request` 뿐 | `graphql_effective_status` (`lib/server/server_routes_http_pages.ml`) |

- 비관리자는 TUI 의 RBAC 검사가 요청 전에 막아서 이 분기에 닿지 않아요. 닿는 사람은 권한 집합이 좁혀진 Admin 세션이에요. 이 사람은 전용 안내 대신 일반 읽기 오류를 보고, 화면을 열 때마다 다시 요청해요.
- resolver 오류 타입은 `string` 이에요. `Graphql.Schema` 는 `Graphql_schema.Make` 에 `field_error = string` 과 `extensions_of_field_error _ = None` 을 넘겨 만든 모듈이라, 오류에 `extensions` 를 달 수 없어요(`graphql` 0.14.0 의 `graphql.ml`).
- `Graphql_schema.Make` 는 오류 타입과 `extensions_of_field_error` 를 받아요. 그 값이 응답의 `errors[].extensions` 가 돼요(`graphql_schema.ml` 의 `data_to_json`, `to_response`).

## 2. 선택지

| | 방법 | 얻는 것 | 드는 것 |
|---|---|---|---|
| A | 오류 타입을 `Forbidden of string \| Failed of string` 으로 바꾸고 `Make` 에 넘겨요 | 거부가 타입이라 컴파일러가 빠진 자리를 잡아요. 응답 모양은 표준 `extensions` 하나만 늘어요 | resolver 의 `Error "…"` 를 모두 고쳐요(§3) |
| B | `authorize` 가 거부한 (부모, 필드)를 요청 ctx 에 적고, `handle_query` 가 `errors[].path` 와 맞춰 `extensions` 를 붙여요 | 오류 타입은 그대로예요 | 요청마다 가변 상태가 생기고, 응답 JSON 을 다시 써요. 거부 기록과 오류가 따로 놀아요 |
| C | 거부가 있으면 HTTP 403 으로 답해요 | TUI 는 지금 분기를 그대로 써요 | 한 요청에 필드가 여럿인 Dashboard(Relay)가 부분 data 를 잃어요 |
| D | 거부를 오류가 아니라 union 멤버(`…Forbidden`)로 돌려줘요 | 필드마다 타입이 있어요 | 관리자 필드 9개마다 union 이 늘고, 거부는 `errors` 라는 `test_graphql_api` 의 거부 목록 규칙이 깨져요 |
| E | 메시지 문구를 비교해요 | 서버를 안 고쳐요 | 문자열 분류기예요. `Auth_gate.reason_to_string` 문구가 바뀌면 조용히 깨져요 |

A 를 택해요. 거부가 오류의 타입에 있고, 클라이언트가 읽는 신호는 GraphQL 표준 필드(`extensions.code`)예요. B 는 같은 신호를 가변 상태로 흉내 내고, C 는 Dashboard 를 해쳐요.

## 3. 설계 (A)

**서버**

- `Gql_field_error`: `type t = Forbidden of string | Failed of string`. `message_of_field_error` 는 문자열을 그대로 내요. `extensions_of_field_error (Forbidden _)` 는 `Some [ ("code", `String "FORBIDDEN") ]`, `Failed _` 는 `None` 이에요.
- `Graphql_schema.Make` 를 `Graphql.Schema` 와 같은 동기 IO 로 한 번 인스턴스화하고, `graphql_api.ml`, `graphql_patchbay*.ml`, `graphql_schema_meta.ml` 이 이 모듈을 써요.
- `authorize` 는 `Auth_gate.holds` 가 거부한 경우만 `Error (Forbidden reason)` 을 내요. 같은 함수의 "introspection-only context" 와 `authorize_entry` 의 "Missing permission declaration" 은 권한 거부가 아니라 서버 쪽 사정이라 `Failed` 예요. `authorize_entry` 호출처 63곳은 결과를 그대로 넘겨서 모양이 바뀌지 않아요.
- 나머지 resolver 의 `Error "…"` 는 `Error (Failed "…")` 로 바꿔요. `Error` 낱말 수는 `graphql_api.ml` 202, `graphql_patchbay.ml` 107, `graphql_patchbay_dock.ml` 4, `graphql_patchbay_cable_wakes.ml` 2 이고, 이 수는 상한이에요. 컴파일러가 빠진 자리를 모두 알려 줘요.
- 응답: `{ "message": …, "path": […], "extensions": { "code": "FORBIDDEN" } }`. HTTP 상태, 메시지 문구, 권한 판정은 바뀌지 않아요.

**TUI**

- GraphQL 응답을 디코더에 넘기기 전에 envelope 의 `errors[].extensions.code` 를 읽어요. `FORBIDDEN` 이면 `Msg.Http_error { status = 403; detail = message }` 로 바꿔요. 이 변환은 GraphQL 응답을 읽는 한 곳에 둬요.
- 거부 latch 와 안내는 지금 코드 그대로 닿아요. 읽기마다 분기를 고치지 않아요.
- `extensions.code` 가 다른 값이거나 없으면 지금처럼 디코드 오류예요.

## 4. 순서

1. 서버 PR: `Gql_field_error`, `Make` 인스턴스, resolver 치환, `authorize` 의 `Forbidden`. 시험은 거부 응답에 `extensions.code = "FORBIDDEN"` 이 붙고 다른 오류에는 안 붙는 것만 봐요.
2. TUI PR: envelope 의 코드를 `Http_error 403` 으로 바꾸는 한 곳. 시험은 `CanAdmin` 거부 응답이 거부 latch 를 세우는 것(위 4개 읽기 중 하나)과, 코드 없는 오류가 디코드 오류로 남는 것을 봐요.
3. #58366 은 2 가 병합된 뒤 새 head 에서 다시 읽어요.

1 은 `graphql_api.ml` 전체를 건드리는 기계적 변경이에요. 열려 있는 GraphQL PR 과 충돌하면 먼저 병합되는 쪽을 기다렸다가 rebase 해요.

## 5. 열린 질문

- `Failed` 에도 코드가 필요한가요. 지금 읽는 쪽이 없어서 달지 않아요.
- 401(로그인 안 됨)은 HTTP 층에서 이미 나와요. 이 RFC 는 건드리지 않아요.
- `Graphql_schema.Make` 는 `graphql` 0.14.0 의 `graphql_schema.mli` 에 공개돼 있고, `Graphql.Schema` 가 같은 함수로 만들어져요. 라이브러리를 올릴 때 이 시그니처가 유지되는지 확인해요.
