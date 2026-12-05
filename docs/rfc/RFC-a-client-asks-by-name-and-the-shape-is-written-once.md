---
rfc: "a-client-asks-by-name-and-the-shape-is-written-once"
title: "A Client Asks by Name and the Shape Is Written Once"
status: Draft
created: 2026-12-06
updated: 2026-12-06
author: vincent
related: ["native-keeper-chat-clients", "agui-1-0-conformance"]
---

# RFC a-client-asks-by-name-and-the-shape-is-written-once: 클라이언트는 이름으로 묻고, 모양은 한 번만 적는다

## 0. 요약

Dashboard 와 TUI 는 서버에 경로 문자열로 묻고, 받은 JSON 을 각자 손으로 읽어요. 같은 Goal 하나를 읽는 코드가 네 군데에 있고, 서버가 필드를 바꿔도 컴파일러는 아무 데도 알려 주지 않아요.

이 RFC 는 두 가지를 정해요.

- **모양은 `.atd` 에 한 번 적어요.** 서버 타입과 TUI reader, 옮겨 가는 동안의 Dashboard reader 는 거기서 생성해요.
- **묻는 길은 GraphQL 하나로 모아요.** Dashboard 는 React 19 로 옮긴 뒤 Relay 로 읽고, TUI 는 같은 스키마에 query 를 보내요. 다 옮긴 도메인의 REST 경로는 지워요.

한 번에 바꾸지 않아요. Goal 읽기 한 줄기를 끝까지 옮기고, 든 비용과 얻은 것을 잰 뒤 다음 도메인을 정해요(§5).

## 1. 측정 (`2baa53d540a`, 2026-12-06)

정규식으로 센 값이에요. 경로는 문자열 literal 만 셌고 `${…}` 뒤는 잘랐어요.

| 대상 | 값 |
|---|---:|
| 서버 라우트 등록 호출(`Server_route.get` 등, `lib/server`) | 352 |
| Dashboard 가 적은 `/api/v1` 경로(테스트 제외) | 198 |
| TUI 가 적은 `/api/v1` 경로 | 187 |
| 둘 다 적은 경로 | 141 |
| Dashboard 의 `decode*`·`parse*` 함수 정의 | 521 |
| Dashboard 의 타입 인자 호출(`apiGet<T>` 등) | 229 |
| 그 가운데 `decode` 를 같이 넘기는 호출(5줄 안) | 90 |
| TUI `lib/masc_tui/protocol/wire*.ml` | 18파일 31,371줄 |
| `.atd` 파일 | 3 |
| 기존 `/graphql` 스키마(`lib/graphql_api.ml`) | 678줄, 타입 13개, 루트 필드 4개 |
| 그 스키마를 읽는 Dashboard·TUI 코드 | 0 |

Dashboard 의 `apiGet` 은 `decode` 를 안 넘기면 `payload as T` 로 끝나요(`dashboard/src/core/transport.ts` 의 `decodeWirePayload`). 타입 인자 호출 229곳 가운데 약 139곳이 검사 없이 타입만 주장해요.

저장소에는 이미 ATD 에서 클라이언트 코드를 만드는 길이 있어요. `tools/atd-native-gen` 이 `keeper_chat_wire.atd` 에서 Swift·Kotlin·OCaml 을 만들고, 생성물은 커밋돼 있어요. `apps/apple/dune` 과 `apps/android/wire/dune` 의 규칙이 `dune build @check` 에서 다시 생성해 커밋된 파일과 `diff` 해요.

## 2. 고장

Goal 목록(`/api/v1/dashboard/goals`)을 끝까지 따라가면 이래요.

- **서버는 문자열로 모양을 골라요.** `view` 가 `"pulse"` 면 Pulse 용, `"work"` 면 Work 용, 그 밖의 값과 없음은 tree 를 돌려줘요(`server_routes_http_routes_dashboard.ml`). 오타 난 `view` 는 거절되지 않고 tree 가 돼요.
- **Dashboard 는 같은 경로를 디코더 셋으로 읽어요.** `goals-tab.ts` 의 `decodeGoalList`, `pulse-data.ts` 의 `decodeGoals`, `api/dashboard-goals.ts` 의 `get<unknown>` 뒤 디코딩이에요.
- **TUI 는 넷째 디코더를 따로 가져요.** `wire_work.ml` 의 `decode_goal` 이에요.

서버가 Goal 필드 하나를 바꾸면 고칠 곳이 다섯(서버 조립 하나, 디코더 넷)인데, 컴파일러가 알려 주는 곳은 없어요. 넷은 서로 다른 시점에 어긋나요.

호출 쪽도 흐려요. 인자는 `URLSearchParams` 로 이름을 문자열로 맞추고, 응답 봉투는 `flat`·`v2`·`ok_data` 셋이에요. 같은 오류를 `kind`, `status`, `code` 세 가지로 알아보는 호출이 있어요(`tasks-tab.ts` 의 이력 조회).

## 3. 제안

### 3.1 끝 그림

| 무엇을 | 어디에 한 번 적나 | 거기서 나오는 것 |
|---|---|---|
| 주고받는 모양 | `.atd` | 서버 OCaml 타입, TUI reader, (옮겨 가는 동안) Dashboard reader |
| 묻는 이름·인자·권한 | GraphQL 스키마(OCaml) | `schema.graphql`, Dashboard 의 생성 타입 |
| 화면이 쓰는 필드 | 그 화면의 fragment | Relay 가 query 로 묶어 보내요 |
| 바뀌었다는 알림 | `sse_event.atd` (지금 그대로) | SSE 는 그대로 써요 |

GraphQL 로 옮기지 않는 길도 있어요. 파일·스트림 응답, 로그인, 정적 자산, `/mcp` 는 HTTP 경로로 남아요.

### 3.2 생성물은 커밋하고 `@check` 가 어긋남을 잡아요

`atd-native-gen` 과 같은 방식을 써요. 새 CI 검사를 만들지 않아요.

- Dashboard 용 TypeScript 는 `atdts` 로 만들어 `dashboard/` 아래에 커밋해요. dune 규칙이 `@check` 에서 다시 만들어 `diff` 해요.
- `schema.graphql` 도 같아요. 스키마를 출력하는 작은 실행 파일을 dune 규칙이 돌려 커밋된 파일과 `diff` 해요.

`atdts` 는 지금 `dune-project` 와 `masc.opam.locked` 에 없어요. `atd`·`atdgen` 과 같은 4.2.0 을 1단계에서 빌드 의존성으로 더해요.

`atdts` 4.2.0 은 `keeper_chat_wire.atd`(507줄)에서 TypeScript 2,061줄을 만들었고, 모르는 값은 reader 가 에러로 거절해요(2026-12-06 로컬 실행).

남는 틈이 하나 있어요. `dashboard/` 만 바꾼 PR 에서는 `type-check` 가 `@check` 를 돌리지 않아서, 생성물을 손으로 고친 PR 은 그 PR 에서 안 잡혀요. main 의 최소 빌드가 잡아요.

### 3.3 GraphQL 스키마는 새로 세워요

지금 스키마는 고쳐 쓰지 않고 지워요. Task 상태를 `status: string` 과 선택 필드 8개로 펴 놓아서 헌법의 `closed_sum_over_string` 과 어긋나고, Relay 가 요구하는 것이 빠져 있어요.

- `Node` 인터페이스와 루트의 `node(id:)` 를 둬요. Relay 가 다시 가져올 때 써요.
- 목록은 connection 으로 내고, 닫힌 합타입은 enum 이나 union 으로 내요.
- resolver 는 `.atd` 에서 나온 OCaml 타입을 돌려줘요. 필드 타입이 어긋나면 컴파일이 안 돼요.
- 권한은 resolver 가 검사해요. 루트 필드와, 다른 접근 등급의 객체로 건너가는 필드가 대상이에요. 등급은 지금 라우트 등록이 쓰는 것을 그대로 써요.
- GraphQL 의 `Int` 는 32비트예요. 바이트 수나 오프셋처럼 그 범위를 넘을 수 있는 값은 별도 scalar 로 내요.

라이브러리는 지금 쓰는 `graphql` 0.14.0 이에요. subscription, interface, union 을 지원해요. 마지막 릴리스가 2022-07-08 이라는 점은 §6 에서 물어요.

### 3.4 TUI 는 타입 전체를 고르는 query 를 보내고 ATD reader 로 읽어요

OCaml 용 GraphQL 클라이언트 생성 도구는 쓸 수 없어요. `graphql_ppx` 1.2.2 는 `ppxlib < 0.36.0` 을 요구하는데 masc 는 0.38.0 이라서 `opam install --dry-run` 이 충돌로 끝나요(2026-12-06).

대신 이렇게 해요.

- TUI 는 `.atd` 타입 하나의 필드를 전부 고르는 query 를 상수로 가져요.
- 응답의 그 객체를 atdgen reader 로 읽어요. 그러려면 GraphQL 필드 이름과 ATD 의 JSON 이름이 같아야 해요(§6).
- 서버 시험이 그 query 를 스키마에 실행해 reader 에 넣어 봐요. query 와 타입이 어긋나면 시험이 실패해요.

union 은 GraphQL 에서 `__typename` 으로 갈려요. ATD reader 가 그 모양을 읽게 하는 adapter 는 3단계에서 확인해요.

### 3.5 Dashboard 는 React 19 로 옮긴 뒤 Relay 를 써요

Relay 는 React 전용이에요. react-relay 21.0.1 의 peer 는 `react ^16.9 || ^17 || ^18 || ^19` 이고, Preact 는 11.3.0 문서에서도 `useTransition` 이 빈 구현이에요(둘 다 2026-12-06 확인).

이름만 바꾸는 곳은 codemod 로 옮겨요. `class=` 가 약 6,195곳, `htm/preact` import 가 194파일이에요(테스트 제외).

React 이전에서 뜻이 바뀌는 곳은 둘이에요.

- `onChange=` 101곳. Preact 는 입력이 끝났을 때, React 는 글자마다 불러요.
- signals 구독. `@preact/signals-react` 의 Babel transform 은 "대문자 이름 + JSX 포함"으로 컴포넌트를 찾는데 Dashboard 는 JSX 가 0개예요. 구독이 빠지면 에러 없이 화면만 안 바뀌어요.

Relay 로 옮긴 화면이 지켜야 할 것도 둘이에요.

- network 함수는 지금 transport 의 인증·CSRF·세션 epoch 처리를 그대로 불러요.
- `Observed<T>` 의 없음·미보고·stale 구분과 `viewProvenance` 표시는 계약이에요. SSE 알림이 오면 해당 query 를 다시 가져오고, 끊긴 구간(`STREAM_GAP`)은 지금처럼 표시해요. 표현 방법은 5단계 설계에서 정해요.

## 4. 대안

| 대안 | 고르지 않은 이유 |
|---|---|
| ATD 만 넓히고 REST 를 유지 | 손 디코더는 없어지지만 경로 문자열과 `view` 같은 모양 고르기가 남아요 |
| GraphQL 만 쓰고 Relay 는 안 씀 | Preact 를 유지할 수 있지만, 화면마다 쓰는 필드를 fragment 로 적는 길이 없어요 |
| Preact compat 위에서 Relay | Relay 가 지원하는 조합이 아니고, 다시 불러올 때마다 기존 화면이 fallback 으로 가려져요 |
| 지금 `/graphql` 스키마를 넓힘 | §3.3 의 이유로 새로 세워요 |

## 5. 단계와 확인

각 단계는 native stack 하나예요. 단계마다 손으로 쓴 코드를 지워요.

| 단계 | 하는 일 | 지우는 것 | 확인 |
|---|---|---|---|
| 1 | Goal 읽기 모양을 `.atd` 로 적고 서버·TUI·Dashboard 가 생성물을 써요. 모르는 `view` 값은 거절해요 | Dashboard Goal 디코더 셋, TUI `decode_goal` | `dashboard` 검사, TUI 시험 dispatch, Goal 탭·Pulse 화면 실측 |
| 2 | Goal 을 새 GraphQL 스키마로 내요. 권한 검사와 `schema.graphql` 생성 규칙을 넣어요 | 옛 스키마 | 인증 없는 요청 거절(h1·h2 계약 스크립트), Goal query 시험 |
| 3 | TUI 가 Goal 을 GraphQL 로 읽어요 | TUI 의 `goals_path` 사용 | 서버 시험이 TUI query 를 실행해 reader 로 읽음 |
| 4 | Dashboard 를 React 19 로 옮겨요. 1~3 과 나란히 갈 수 있어요 | Preact 의존 | vitest 전체, 화면 실측, `onChange` 101곳과 signals 구독 점검 |
| 5 | Dashboard 가 Goal 을 Relay 로 읽어요 | 1단계의 Goal TypeScript reader, `/api/v1/dashboard/goals` 라우트 | `rg` 로 그 경로의 남은 호출처가 0인지 본 뒤 삭제, Goal 탭·Pulse 화면 실측 |
| 6 | Goal 한 줄기에서 지운 줄 수, 남은 손 디코더, 겪은 고장을 재요 | | 다음 도메인을 정하거나 멈춰요 |

쓰기(POST)는 같은 도메인의 읽기가 옮겨진 뒤 mutation 으로 옮겨요.

전체 지표는 "검사 없이 타입만 주장하는 호출" 수예요. 지금 약 139곳이고, 0이 되면 `payload as T` 길을 지워요.

## 6. 열린 질문

1. `graphql` 0.14.0 은 2022-07-08 뒤로 릴리스가 없어요. 그대로 쓸지, 저장소 안으로 들여서 고칠 수 있게 할지 정해야 해요.
2. 필드 이름을 GraphQL 관례인 camelCase 로 할지, 지금 REST 와 ATD 가 쓰는 snake_case 로 할지 정해야 해요. TUI 가 ATD reader 로 읽으려면 둘이 같아야 해요.
3. React 이전(4단계)을 1단계와 같이 시작할지, 3단계 뒤에 할지 정해야 해요.
4. `GET /graphql` 의 Playground 화면을 남길지 정해야 해요.
5. 필드 권한이 사람별 권한 좁히기(#57350)와 어떻게 맞물리는지는 2단계 설계 전에 그 RFC 를 읽고 정해요.
6. `.atd` 에서 GraphQL 타입 정의를 생성하는 도구는 지금 만들지 않아요. 두세 도메인을 옮긴 뒤 같은 코드가 반복되면 그때 정해요.

## 출처

2026-12-06 확인.

- npm registry: `react-relay` 21.0.1, `preact` 11.3.0, `react` 19.3.1, `@preact/signals-react` 3.12.0
- relay.dev: glossary(Relay Hooks, Node), graphql-server-specification, quick-start(compiler 설정), network-layer
- preactjs.com guide v11: hooks(`useTransition`), upgrade-guide
- `preactjs/signals` 의 react-transform README
- GitHub API: `andreas/ocaml-graphql-server` 릴리스, `ahrefs/atd` 4.2.0
- `masc.opam.locked` 의 `ppxlib` 0.38.0 과 `opam install graphql_ppx --dry-run`
