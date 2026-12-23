---
rfc: "graphql-denial-has-a-code"
title: "A GraphQL Permission Denial Carries a Code"
status: Draft
created: 2026-12-11
updated: 2026-12-15
author: vincent
related: ["a-client-asks-by-name-and-the-shape-is-written-once"]
---

# RFC graphql-denial-has-a-code: GraphQL 권한 거부에는 코드가 달려요

## 0. 요약

TUI 는 REST 로 읽을 때 `Http_error { status = 401 | 403 }` 를 받으면 그 읽기의 거부 latch(`*_auth_denied`)를 세우고 "CanAdmin 필요" 안내를 띄워요. 같은 읽기를 GraphQL 로 옮기면 권한 거부가 HTTP 200 과 `errors[0].message`(자유 문자열)로 와서 이 분기가 닿지 않아요.

이 RFC 는 거부에 닫힌 코드를 달아요.

- 서버는 호출자의 권한이나 소유 때문에 읽을 수 없는 모든 경우를 `extensions.code = "FORBIDDEN"` 이 달린 GraphQL 오류로 내요. 서버 설정이나 입력이 틀린 경우는 코드를 달지 않아요.
- TUI 는 GraphQL 응답을 받는 한 곳에서 이 코드를 보고 `Http_error { status = 403 }` 로 바꿔 기존 분기를 타요.
- 메시지 문구는 보지 않아요. 문자열 분류기를 만들지 않아요.

## 1. 일어난 일

PR #58366(TUI 검증 증거 탭을 GraphQL 로 읽기)이 병합되면서 거부 latch 가 있는 읽기가 하나 더 GraphQL 로 넘어갔어요. 리뷰어가 짚은 대로 거부가 `errors` 로 오니 "CanAdmin 필요" 안내와 재요청 중단이 닿지 않아요.

| 확인한 것 | 값 | 근거 |
|---|---:|---|
| `CanAdmin` 인 Query 필드 | 10 | `lib/graphql_api.ml` 의 `field_permissions` |
| 거부 latch 가 있는 GraphQL 읽기 | 5 | `checkpoints_auth_denied`, `prompt_capture_auth_denied`, `late_approval_auth_denied`, `async_requests_auth_denied`, `verification_evidence_auth_denied` |
| 그 latch 를 세우는 곳 | 읽기마다 1곳 | `mark_*_denied` 는 `Msg.Http_error { status = 401 \| 403 }` 분기에서만 불려요 |
| GraphQL 응답의 HTTP 상태 | `OK` 와 `Bad_request` 뿐 | `graphql_effective_status` (`lib/server/server_routes_http_pages.ml`) |

거부에 닿는 길은 둘이에요.

- **Keeper 별 거절.** `keeperCheckpoints` 와 `keeperPromptCaptures` 는 `CanAdmin` 을 통과한 뒤 `read_readable_keeper` 에서 `Error "caller is not authorized for this Keeper"` 를 내요. `Keeper_access.check_authenticated` 는 Person 소유 Keeper 의 `Private_read` 를 소유자이거나, 소유자가 공유했고 `CanReadState` 를 가진 호출자에게만 열어요. Admin 세션이라는 이유로는 열리지 않아요. 그래서 Admin 이 다른 사람의 공유되지 않은 Keeper 를 고르면 거절돼요. REST 의 Keeper 하위 읽기는 같은 거절에 403 을 냈고 TUI 는 그때 latch 를 세웠어요.
- **세션 확인 뒤 바뀐 역할.** TUI 의 RBAC 검사는 요청 전에 비관리자를 막아요. 그 검사를 지난 뒤 역할이 바뀌면 서버가 거부해요. Admin 배정이 있는 사용자는 `Auth.narrowing_of_principal` 이 `Unnarrowed` 라서 권한 집합이 좁혀진 Admin 은 없어요.

두 경우 모두 사용자는 전용 안내 대신 일반 읽기 오류를 보고, 화면을 열 때마다 다시 요청해요.

- resolver 오류 타입은 `string` 이에요. `Graphql.Schema` 는 `Graphql_schema.Make` 에 `field_error = string` 과 `extensions_of_field_error _ = None` 을 넘겨 만든 모듈이라, 오류에 `extensions` 를 달 수 없어요(`graphql` 0.14.0 의 `graphql.ml`).
- `Graphql_schema.Make` 는 오류 타입과 `extensions_of_field_error` 를 받아요. 그 값이 응답의 `errors[].extensions` 가 돼요(`graphql_schema.ml` 의 `data_to_json`, `to_response`). `Argument_error` 와 `Validation_error` 에는 붙지 않아요.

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

- `Gql_field_error.t`의 세 경우 모두 `message` 원문을 유지해요. `Forbidden`은 `FORBIDDEN`, `Keeper_roster_unavailable`은 `KEEPER_ROSTER_UNAVAILABLE`을 `extensions.code`에 담아요. `Failed`에는 `extensions`가 없어요.
- `Query.keepers`의 명단 도구가 `Runtime_failure`를 반환할 때만 `Keeper_roster_unavailable`을 사용해요. `Query.node`로 Keeper 하나를 읽을 때도 같은 도구, 같은 코드예요. Dashboard는 HTTP 200에 `data: null`이고 유일한 오류의 경로가 `["keepers"]`이며 이 코드가 있을 때만 명단 갱신을 재시도할 수 있어요. 이전 조회 범위가 유효할 때는 마지막 명단과 채팅 초안을 유지하고 갱신 실패를 표시해요. 일반 입력 오류와 다른 경로의 오류에는 적용하지 않아요.
- `Graphql_schema.Make` 를 `Graphql.Schema` 와 같은 동기 IO 로 한 번 인스턴스화하고, `graphql_api.ml`, `graphql_patchbay*.ml`, `graphql_schema_meta.ml` 이 이 모듈을 써요.
- 규칙은 하나예요. **호출자의 권한이나 소유 때문에 읽을 수 없으면 `Forbidden`, 서버 설정이나 입력이 틀렸으면 `Failed`** 예요. 생성자만 고르고 문구는 보지 않아요.
- `Forbidden` 인 자리: `authorize` 에서 `Auth_gate.holds` 가 거부한 경우, `read_readable_keeper` 의 "caller is not authorized for this Keeper", 같은 문구의 inline Keeper 검사(`graphql_api.ml` 의 두 번째 자리), `read_board_hearths` 의 "member access requires an active workspace member". 이 목록은 찾은 자리이고 전수가 아니에요. 구현 PR 은 모든 `Error` 를 `Gql_field_error.t`로 분류해야 컴파일되므로, 그때 자리마다 규칙으로 고르고 PR 본문에 목록을 적어요.
- `Failed` 인 자리: "introspection-only context", `authorize_entry` 의 "Missing permission declaration", "Keeper read judge is not configured", 입력 검증 오류. `authorize_entry` 호출처 63곳은 결과를 그대로 넘겨서 모양이 바뀌지 않아요.
- 나머지 resolver 의 `Error "…"` 는 `Error (Failed "…")` 로 바꿔요. `Error` 낱말 수는 `graphql_api.ml` 202, `graphql_patchbay.ml` 107, `graphql_patchbay_dock.ml` 4 이고, 이 수는 상한이에요. 컴파일러가 빠진 자리를 모두 알려 줘요.
- 응답: `{ "message": …, "path": […], "extensions": { "code": "FORBIDDEN" } }`. HTTP 상태, 메시지 문구, 권한 판정은 바뀌지 않아요.

**TUI**

- 변환 자리는 `Executor_http.fetch_and_decode_get_with_endpoint` 예요. latch 가 있는 GraphQL 읽기 5개가 모두 `fetch_and_decode_get` 으로 이 함수를 지나요. `decode_raw_json` 은 REST 와 같이 써서 맞지 않아요. 요청 경로가 GraphQL 경로(`/graphql?query=`)이면 디코더에 넘기기 전에 응답의 `errors` 를 읽어요. `fetch_planning_graphql` 처럼 따로 가져오는 읽기에 latch 가 생기면 같은 변환을 불러요.
- `errors[].extensions.code` 가 하나라도 `FORBIDDEN` 이면 그 읽기는 `Msg.Http_error { status = 403; body = <그 오류의 message>; api_error = None }` 이에요. 오류가 여럿이어도 같고, `data` 가 일부 있어도 버려요. TUI 의 GraphQL 읽기는 요청마다 루트 필드가 하나라서(`query_root` 가 필드 하나) 버려서 잃는 필드가 없어요.
- 거부 latch 와 안내는 지금 코드 그대로 닿아요. 읽기마다 분기를 고치지 않아요.
- `FORBIDDEN` 이 없으면 지금처럼 디코더가 `errors` 를 `Decode_error` 로 돌려줘요.

## 4. 순서

1. 서버 PR: `Gql_field_error`, `Make` 인스턴스, resolver 치환, `authorize` 의 `Forbidden`. 시험은 거부 응답에 `extensions.code = "FORBIDDEN"` 이 붙고 다른 오류에는 안 붙는 것과, Admin 세션이 남의 공유되지 않은 Keeper 의 checkpoints 를 읽으면 `FORBIDDEN` 이 오는 것을 봐요.
2. TUI PR: 위 변환 한 곳. 5개 latch 읽기 중 하나(Keeper 별 거절인 `keeperCheckpoints`)가 `FORBIDDEN` 으로 latch 를 세우는 것과, 코드 없는 오류가 디코드 오류로 남는 것을 봐요. 범위에 `verification_evidence_auth_denied` 를 포함해요.

1 은 `graphql_api.ml` 전체를 건드리는 기계적 변경이에요. 열려 있는 GraphQL PR 과 충돌하면 먼저 병합되는 쪽을 기다렸다가 rebase 해요.

## 5. 열린 질문

- `Failed` 에도 코드가 필요한가요. 지금 읽는 쪽이 없어서 달지 않아요.
- 401(로그인 안 됨)은 HTTP 층에서 이미 나와요. 이 RFC 는 건드리지 않아요.
- `Graphql_schema.Make` 는 `graphql` 0.14.0 의 `graphql_schema.mli` 에 공개돼 있고, `Graphql.Schema` 가 같은 함수로 만들어져요. 라이브러리를 올릴 때 이 시그니처가 유지되는지 확인해요.
