---
rfc: "a-client-asks-by-name-and-the-shape-is-written-once"
title: "A Client Asks by Name and the Shape Is Written Once"
status: Draft
created: 2026-12-06
updated: 2026-12-08
author: vincent
related: ["native-keeper-chat-clients", "agui-1-0-conformance"]
---

# RFC a-client-asks-by-name-and-the-shape-is-written-once: 클라이언트는 이름으로 묻고, 모양은 한 번만 적는다

## 0. 요약

Dashboard 와 TUI 는 서버에 경로 문자열로 묻고, 받은 JSON 을 각자 손으로 읽어요. Goal 을 읽는 길만 해도 경로 둘에 view 가 다섯이고, 손으로 읽는 곳이 여덟이에요. 서버가 필드를 바꿔도 컴파일러는 아무 데도 알려 주지 않아요.

이 RFC 는 세 가지를 정해요.

- **서버가 내주는 모양은 GraphQL 스키마에 한 번 적어요.** 묻는 이름, 인자, 읽지 못한 이유가 거기 있어요. 권한은 그 스키마의 resolver 가 검사해요.
- **클라이언트는 자기가 읽는 필드를 한 번 적어요.** Dashboard 는 React 19 로 옮긴 뒤 Relay fragment 로 적고, TUI 는 `.atd` 읽기 타입으로 적어요. query 와 reader 는 거기서 생성해요.
- **어긋남은 컴파일과 시험이 잡아요.** 한쪽 안에서 타입이 안 맞으면 PR 의 기존 검사(`dune build @check`, `tsc`)가 실패해요. 서버와 클라이언트가 서로 맞는지는 시험이 봐요. 그 시험은 요청해서 돌리고, release candidate 검증에서 한 번 더 돌아요. PR 마다 도는 검사는 늘리지 않아요.

한 번에 바꾸지 않아요. planning 읽기 한 줄기를 끝까지 옮기고, 든 비용과 얻은 것을 잰 뒤 다음 도메인을 정해요(§5). Dashboard 의 React 19 이전은 그 줄기를 기다리지 않고, 준비되는 대로 병합해요.

## 1. 측정 (`2baa53d540a`, 2026-12-06)

정규식으로 센 값이에요. 경로는 문자열 literal 만 셌고 `${…}` 뒤는 잘랐어요. 센 명령은 PR #57418 본문에 있어요.

| 대상 | 값 |
|---|---:|
| 서버 라우트 등록 호출(`Server_route` 의 `get`·`post`·`add`·`prefix_*`, `lib/server`) | 422 |
| Dashboard 가 적은 `/api/v1` 경로(테스트 제외) | 198 |
| TUI 가 적은 `/api/v1` 경로 | 187 |
| 둘 다 적은 경로 | 141 |
| Dashboard 의 `decode*`·`parse*` 함수 정의 | 521 |
| Dashboard 의 타입 인자 호출(`apiGet<T>` 등) | 229 |
| 그 가운데 `decode` 를 같이 넘기는 호출(5줄 안) | 90 |
| TUI `lib/masc_tui/protocol/wire*.ml` | 18파일 31,371줄 |
| `.atd` 파일 | 7 (`lib` 3, `apps/linux` 4) |
| 기존 `/graphql` 스키마(`lib/graphql_api.ml`) | 678줄, 타입 13개, 루트 필드 4개 |
| 그 스키마를 읽는 Dashboard·TUI 코드 | 0 |

Dashboard 의 `apiGet` 은 `decode` 를 안 넘기면 `payload as T` 로 끝나요(`dashboard/src/core/transport.ts` 의 `decodeWirePayload`). 타입 인자 호출 229곳 가운데 약 139곳이 검사 없이 타입만 주장해요.

클라이언트가 읽는 모양을 `.atd` 로 적는 길은 이미 있어요.

- `tools/atd-native-gen` 이 `keeper_chat_wire.atd` 에서 Swift·Kotlin·OCaml 을 만들어요. 생성물은 커밋돼 있고, `apps/apple/dune` 과 `apps/android/wire/dune` 의 규칙이 `dune build @check` 에서 다시 생성해 `diff` 해요.
- `apps/linux/net/whoami.atd` 는 Linux 앱이 `/api/v1/auth/whoami` 를 읽으려고 적은 정의예요. 서버는 그 응답을 손으로 쓰고(`lib/auth_preview.ml`), TUI(`Wire_common.decode_auth_whoami`)와 Dashboard(`core/auth.ts`)는 같은 응답을 손으로 또 읽어요.

## 2. 고장

Goal 을 읽는 길을 끝까지 따라가면 이래요.

- **경로가 둘이고 view 가 다섯이에요.** `/api/v1/dashboard/goals` 는 pulse·work·tree 셋을, `/api/v1/dashboard/planning` 은 full·work 둘을 내요.
- **서버는 문자열로 모양을 골라요.** `goals` 의 `view` 가 `"pulse"` 면 Pulse 용, `"work"` 면 Work 용, 그 밖의 값과 없음은 tree 예요(`server_routes_http_routes_dashboard.ml`). 오타 난 `view` 는 거절되지 않고 tree 가 돼요.
- **서버 조립이 넷이에요.** `dashboard_goals.ml` 에 pulse·work·tree 가 따로 있고, `server_dashboard_http.ml` 의 `planning_json` 이 넷째예요. planning 은 저장 코덱 `Goal_store.goal_to_yojson` 의 결과에 필드를 덧붙여 내보내요. 저장 모양을 바꾸면 응답 모양이 같이 바뀌어요. 같은 결과가 `/api/v1/dashboard/bootstrap` 의 `planning` 조각으로도 실려요. 그 조각을 읽는 Dashboard 코드는 찾지 못했어요.
- **Dashboard 가 일곱 군데서 손으로 읽어요.** `goals` 는 셋이에요. `goals-tab.ts` 의 `decodeGoalList`(work), `pulse-data.ts` 의 `decodeGoals`(pulse), `api/dashboard-goals.ts`(tree)예요. `planning` 은 넷이에요. `shell-state.ts`, `task-sources.ts` 의 `decodePlanningTasks`, `inbox-tab.ts` 의 `decodeAwaitingGoals`, 그리고 work 읽기가 실패했을 때 다른 키로 읽는 `decodeGoalList` 예요.
- **TUI 가 여덟째예요.** `wire_work.ml` 의 `decode_planning_snapshot` 이 planning(work)을 읽어요. Task 목록 자리를 다섯 가지 모양으로 받아 주는데, 서버가 보내는 것은 그중 개수 요약 하나예요.

서버가 Goal 필드 하나를 바꾸면, 그 필드를 싣는 조립과 그것을 읽는 디코더를 사람이 찾아 맞춰야 해요. 컴파일러가 알려 주는 곳은 없어요.

호출 쪽도 흐려요. 인자는 `URLSearchParams` 로 이름을 문자열로 맞추고, 응답 봉투는 `flat`·`v2`·`ok_data` 셋이에요. 같은 오류를 `kind`, `status`, `code` 세 가지로 알아보는 호출이 있어요(`tasks-tab.ts` 의 이력 조회).

## 3. 제안

### 3.1 끝 그림

| 무엇을 | 어디에 한 번 적나 | 거기서 나오는 것 |
|---|---|---|
| 서버가 내주는 모양, 묻는 이름·인자·권한 | GraphQL 스키마(OCaml) | `schema.graphql` |
| Dashboard 화면이 읽는 필드 | 그 화면의 fragment | Relay 가 만든 query 와 TypeScript 타입 |
| TUI 가 읽는 필드 | `.atd` 읽기 타입 | query 문자열과 atdgen reader |
| 바뀌었다는 알림 | `sse_event.atd` (지금 그대로) | SSE 는 그대로 써요 |

`.atd` 는 서버 쪽 타입을 만들지 않아요. resolver 가 도메인 타입에서 필드를 바로 내요. 이유는 둘이에요.

- resolver 는 query 가 고른 필드만 계산해요. 지금 `view` 가 가르는 비싼 필드를, 고른 클라이언트에게만 내줄 수 있어요.
- 저장 코덱이 응답 모양을 겸하지 않게 돼요.

GraphQL 로 옮기지 않는 길도 있어요. 파일·스트림 응답, 로그인, 정적 자산, `/mcp` 는 HTTP 경로로 남아요.

### 3.2 GraphQL 스키마는 새로 세워요

지금 스키마는 고쳐 쓰지 않고 지워요. Task 상태를 `status: string` 과 선택 필드 8개로 펴 놓아서 헌법의 `closed_sum_over_string` 과 어긋나고, Relay 가 요구하는 것이 빠져 있어요.

**이름과 식별자**

- 필드 이름은 camelCase 로 적어요. `.atd` 는 `<json name="…">` 으로 맞춰요. `keeper_chat_wire.atd` 가 이미 그렇게 해요.
- `Node` 인터페이스와 루트의 `node(id:)` 를 둬요. Relay 가 다시 가져올 때 써요.
- `id` 는 타입을 넘어 유일해야 해요. 타입 이름과 도메인 id 를 묶은 값으로 내고, 도메인 id 는 제 이름의 필드로 따로 내요.

**모양**

- 닫힌 합타입은 enum 이나 union 으로 내요. union 멤버는 객체예요.
- enum 의 값 목록은 손으로 나열하지 않고 타입에서 만들어요(`[@@deriving enumerate]`, `lib` 의 114파일이 써요). `graphql` 0.14.0 은 목록에 없는 값을 에러 없이 `null` 로 내요.
- enum 은 payload 없는 생성자만 가진 타입에 써요. 라이브러리는 값을 `==` 로 찾아서, payload 가 있는 값은 목록에 있어도 `null` 로 나와요. non-null 필드에서도 오류가 아니라 `null` 이에요(작은 프로그램으로 실행해 봤어요). Goal 의 `phase` 가 그런 타입이에요(`Paused of resumable`). 이런 타입은 union 으로 내거나 필드 둘로 나눠요.
- 페이지를 넘기는 목록만 connection 으로 내요. 나머지는 그냥 목록이에요.
- 깊이를 모르는 트리는 평평한 목록과 부모 참조로 내요. GraphQL query 는 깊이를 모르는 재귀를 고를 수 없어요. Goal tree 의 `children` 이 여기에 해당해요.
- GraphQL 의 `Int` 는 32비트인데 라이브러리는 범위를 검사하지 않아요. 바이트 수나 오프셋처럼 넘을 수 있는 값은 별도 scalar 로 내고 JSON 에서는 문자열로 적어요.

**읽지 못한 것과 없는 것**

- 클라이언트가 갈라서 다르게 보여 줘야 하는 실패는 union 멤버로 적어요. planning 은 Goal 저장소를 못 읽으면 `Goal_unavailable_envelope` 을 돌려주는데, 이것이 멤버 하나가 돼요. `errors` 는 요청이 틀렸을 때만 쓰고, 클라이언트는 그 문장을 읽어서 가르지 않아요.
- TUI 는 지금 키가 없으면 미보고, `null` 이면 없음으로 읽어요(`Wire_common.observed_of_json`, protocol 9파일 202줄). GraphQL 은 고른 필드를 빼지 않아서 키 없음으로는 뜻을 전할 수 없어요. 둘을 갈라야 하는 필드는 스키마에서 union 으로 적어요.

**권한**

- resolver 가 검사해요. 대상은 루트 필드, 다른 접근 등급의 객체로 건너가는 필드, `node(id:)` 예요. `node(id:)` 는 모든 타입으로 들어가는 문이라 타입마다 검사해요.
- ctx 가 인증된 주체를 들고 와요. 지금 ctx 에는 `workspace_config` 하나뿐이에요. 판정은 값을 돌려주는 `Auth_gate.holds`·`decide` 를 써요.
- 필드 권한은 라우트 권한 표(`Route_access`)에 나타나지 않아요. 어디서 보이게 할지는 §6 의 3번에서 정해요.

라이브러리는 지금 쓰는 `graphql` 0.14.0 이에요. subscription, interface, union 을 지원해요. 없는 것은 셋이에요. SDL 출력이 없고, query 의 필드를 스키마와 미리 견주는 단계가 없고(모르는 필드는 그 객체를 읽는 순간에야 오류가 돼요), 깊이 제한이 없어요. 마지막 릴리스가 2022-07-08 이라는 점과 함께 §6 에서 물어요.

### 3.3 어긋남은 컴파일과 시험이 잡아요

PR 마다 도는 검사는 늘리지 않아요(운영자 결정, 2026-12-06). 그래서 어긋남을 둘로 나눠요. 그 뒤 운영자가 요청해 대시보드 lint 하나만 PR 검사에 들어갔어요(2026-12-16, 배운 것 9).

**PR 의 기존 검사가 잡는 것**

한쪽 안에서 타입이 안 맞는 어긋남이에요.

- resolver 가 도메인 타입과 안 맞으면 `type-check` 의 `dune build @check` 가 실패해요.
- TUI 코드가 reader 의 타입과 안 맞아도 같은 검사가 실패해요. reader 는 지금 `lib` 의 `.atd` 처럼 빌드할 때 atdgen 이 만들어요.
- Dashboard 화면이 커밋된 Relay 타입에 없는 필드를 읽으면 `dashboard` 검사의 `pnpm typecheck` 가 실패해요.

서버와 클라이언트가 서로 맞는지는 이 셋이 보지 않아요. 셋째는 병합을 막지도 않아요. 병합에 필요한 검사는 `changes` 와 `type-check` 둘이고, `dashboard` 검사는 거기에 없어요. 실패를 리뷰어가 읽어야 막혀요.

**시험이 잡는 것**

서버와 클라이언트 사이의 어긋남과, 커밋한 파일이 낡았는지예요.

- **`schema.graphql`.** 스키마를 SDL 로 찍은 파일을 커밋해요. Dashboard 쪽 도구는 OCaml 없이 이 파일을 읽어요. 시험이 다시 찍어 커밋된 파일과 견줘요. 라이브러리에 SDL 출력이 없어서 출력기는 새로 써요.
- **TUI 대조.** `.atd` 읽기 타입을 스키마와 견줘요. 필드가 있는지, 필수·선택이 non-null·nullable 과 맞는지, enum 값 집합과 union 멤버 집합이 같은지 봐요.
- **Relay 생성물.** `relay-compiler` 생성물을 커밋해요. `relay-compiler --validate` 는 생성물이 낡았으면 실패로 끝나요. 이것을 부르는 시험을 둬요.
- **값에 따라 달라지는 것.** 서버와 TUI 를 같이 링크하는 시험(`test/server_tui_v2_api/` 가 선례)이 생성된 query 를 실행해 reader 로 읽어요.

이 시험들은 PR 에서 저절로 돌지 않아요.

- OCaml 시험은 `test.yml` 을 요청해야 돌아요. main 의 최소 빌드는 시험을 컴파일만 하고, Dashboard 는 보지 않아요.
- `dashboard` 검사는 바뀐 파일을 import 하는 시험만 돌려요. vitest 전체는 `package.json` 이나 vitest 설정이 바뀐 PR 에서만 돌아요.
- release candidate 검증은 고른 것만 돌려요. OCaml 은 `config/release-behavior.json` 의 suite 12개이고, Dashboard 는 `full-check.yml` 에 이름을 적은 시험 파일 8개예요.

그래서 둘을 정해요.

- **작성자가 돌려요.** 스키마를 바꾸는 PR 은 `schema.graphql` 시험, TUI 대조 시험, Relay 생성물 시험을 자기 브랜치에서 돌리고, 그 결과를 PR 본문에 적어요. `.atd` 읽기 타입이나 fragment 만 바꾸는 PR 은 그쪽 시험을 돌려요.
- **release candidate 검증에 넣어요.** 세 시험은 들어오는 단계에서 넣어요. Relay 생성물 시험은 `full-check.yml` 의 Dashboard 시험 목록에 넣어요. OCaml 시험 둘을 behavior 목록에 둘지 `full-check.yml` 의 단계로 둘지는 그 단계에서 정해요. `full-check.yml` 은 이미 `masc.opam` 을 다시 만들어 견줘요. PR 에서 도는 것이 아니라서 PR 검사는 늘지 않아요.

남는 틈은 넷이에요.

- **시험을 빼먹은 서버 PR.** 서버만 고친 PR 이 필드를 빼거나 이름을 바꿔도 `@check` 는 통과해요. 대조 시험을 안 돌리면 main 의 TUI 는 그 query 전체가 오류로 끝나요(§3.4). Dashboard 는 낡은 Relay 생성물로 서버에 없는 필드를 물어요.
- **각자 통과한 두 PR.** 병합 규칙은 PR 이 최신 main 위에서 다시 검사받기를 요구하지 않아요. 필드를 빼는 PR 과 그 필드를 고르는 PR 이 각자 통과하면 둘 다 병합돼요. 아무도 시험을 빼먹지 않아도 생겨요.
- **막지 않는 `dashboard` 검사.** `dashboard/` 만 바꾼 PR 은 `type-check` 가 빌드 없이 끝나요. `pnpm typecheck` 실패를 놓치면, 다음에 잡는 곳은 release candidate 의 Dashboard 타입 검사예요.
- **데이터가 올 때까지 조용한 어긋남.** 라이브러리는 모르는 필드를 그 객체를 읽을 때만 오류로 내요. 낡은 선택이 빈 목록이나 드문 union 멤버 안에 있으면, 그 데이터가 올 때까지 오류가 안 나요. query 를 스키마와 미리 견주는 단계를 서버에 채우면(§6 의 1번) 첫 요청에서 드러나요.

앞의 셋은 main 에 들어간 뒤 release candidate 검증에서 잡혀요. main 에서 바로 설치한 빌드는 그 전에 겪어요.

### 3.4 TUI 는 `.atd` 읽기 타입으로 읽어요

OCaml 용 GraphQL 클라이언트 생성 도구는 쓸 수 없어요. `graphql_ppx` 1.2.2 는 `ppxlib < 0.36.0` 을 요구하는데 masc 는 0.38.0 이라서 `opam install --dry-run` 이 충돌로 끝나요. `ppx_graphql` 은 opam 에서 찾지 못했어요(둘 다 2026-12-06).

대신 이렇게 해요.

- TUI 가 읽는 것 하나를 `.atd` 읽기 타입 하나로 적어요. 스키마 타입의 필드 가운데 TUI 가 쓰는 것만 적어요.
- 생성기가 그 타입의 필드를 전부 고르는 query 를 만들어요. union 자리에는 `__typename` 과 멤버별 inline fragment 를 넣어요. query 를 손으로 쓰지 않아요.
- 응답은 atdgen reader 로 읽어요.

query 문자열을 언제 만들지는 정하지 않았어요. 빌드할 때 만들면 낡을 수 없지만, 생성기가 PR 의 `@check` 빌드 안에서 돌아요. 커밋해 두면 PR 에서 더 도는 것은 없지만, 낡은 query 를 대조 시험이 같이 봐야 해요. §6 의 6번과 같이 정해요.

두 표기법은 세 군데에서 만나요.

| | GraphQL 응답 | atdgen reader |
|---|---|---|
| 값이 없음 | 키는 있고 값이 `null` | 선택 필드의 `null` 을 없는 것으로 읽어요 |
| enum | 문자열 | payload 없는 합을 문자열로 읽어요 |
| union | `{"__typename":"T", …}` | `["T", {…}]` |

union 만 모양이 달라요. TUI 가 reader 에 넣기 전에 `__typename` 을 가진 객체를 `["T", {…}]` 로 바꿔요. `.atd` 에 adapter 를 달지 않아요. atdgen 의 type-field adapter 는 payload 없는 변이까지 `["T", {…}]` 로 바꾸고, writer 출력도 바꿔요.

`null` 과 enum 은 atdgen 문서와 생성 코드에서 읽은 것이에요. 실행해서 확인하는 일은 4단계에서 해요.

달라지는 동작이 하나 있어요. TUI 가 서버가 모르는 필드를 고르면 그 요청은 오류로 끝나요. 지금은 키가 없으면 미보고로 읽고 넘어가요.

### 3.5 지금 읽기가 가진 계약을 옮겨요

줄기를 옮기기 전에 그 읽기가 지금 가진 것을 적고, 옮기는 방법을 하나씩 정해요. Goal 읽기에는 다섯이 있어요.

| 지금 | 옮기는 방법 |
|---|---|
| 브라우저와 TUI 가 ETag 로 다시 물어 304 를 받아요. 이 재검증 목록의 처음 경로들이 한 번 갱신하는 바이트의 81.6% 였어요(2026-08-13 실측, `dashboard/src/api/core.ts` 주석). `goals` 와 `planning` 둘 다 목록에 있어요 | 읽기 query 는 GET 으로 보내 같은 재검증을 타요. `/graphql` 은 이미 GET·POST 로 등록돼 있고, 두 클라이언트의 전송 코드는 저장소 안에 있어요. query 가 URL 에 싣기에 길면 이름으로 부르는 길을 1단계에서 정해요 |
| 서버가 Goal tree 응답을 세대 키로 캐시하고 옛 tree 를 먼저 줘요. 계산 한 번에 9.3초가 걸린 기록이 있어요(2026-10-28, `server_dashboard_http.ml` 주석). planning 에도 캐시가 있어요 | 캐시를 응답이 아니라 계산한 값에 둬요. 클라이언트마다 고르는 필드가 달라서 응답을 통째로 캐시할 수 없어요. 요청마다 드는 직렬화 비용은 옮길 때 재요 |
| GET 의 `expected_base_path`·`expected_masc_root` 로 workspace 가 맞는지 확인해요(`validate_read_workspace_precondition`) | `/graphql` 요청의 URL 인자로 그대로 두고 같은 함수가 검사해요 |
| workspace 를 지정한 tree 읽기는 응답 헤더 `x-masc-goal-tree-read: direct-v1` 을 요구해요 | 헤더는 요청 하나에 하나라 필드마다 달 수 없어요. 그 읽기의 결과 타입에 필드로 적어요 |
| 서버가 준비되기 전에는 planning 이 503(`server_booting`)을 답해요(`Ready_read` 등급). 두 클라이언트가 이 답을 알아봐요. Dashboard 는 planning 이 「초기화 전」 봉투로 오면 빈 응답으로 바꿔 읽어요(`api/core.ts` 의 `bootstrapInitializingPayload`) | `/graphql` 은 지금 `Read_auth` 등급이라 준비 전에도 요청을 받아요. planning 과 같은 등급으로 등록해 같은 503 을 내요. 빈 응답으로 바꿔 읽는 일을 옮길지 지울지는 3단계 설계에서 정해요 |

첫 줄기인 planning 에는 첫째, 둘째, 다섯째가 걸려요. 셋째와 넷째는 tree 를 옮길 때의 일이에요. planning 읽기는 두 클라이언트 모두 workspace 인자를 보내지 않아요.

### 3.6 Dashboard 는 React 19 로 옮긴 뒤 Relay 를 써요

Relay 는 React 전용이에요. react-relay 21.0.1 의 peer 는 `react ^16.9 || ^17 || ^18 || ^19` 이고, Preact 는 11.3.0 문서에서도 `useTransition` 이 빈 구현이에요(둘 다 2026-12-06 확인).

규모는 이래요(테스트 제외 `.ts` 471파일, 테스트 304파일).

| 대상 | 값 | 하는 일 |
|---|---:|---|
| `class=` | 6,341곳 | 이름만 바꿔요(codemod) |
| `htm/preact` import | 194파일 | 이름만 바꿔요(codemod) |
| `onChange=` | 101곳 | Preact 는 입력이 끝났을 때, React 는 글자마다 불러요 |
| `onFocusIn=`·`onFocusOut=` | 16곳 | React 에서의 이름과 동작을 확인해요 |
| `onDblClick=` | 1곳 | 위와 같아요 |
| `value=${`·`checked=${` | 316곳·17곳 | 제어 입력이에요. React 에서의 동작을 확인해요 |
| `defaultValue` | 21곳 | 위와 같아요 |
| 소문자나 kebab-case 로 적은 속성 | 145곳 | React 는 `htmlFor`, `tabIndex` 처럼 camelCase 이름을 써요. `for=` 49, `tabindex=` 33, `colspan=`·`rowspan=` 4, `readonly=`·`maxlength=`·`autocomplete=` 같은 것 27, SVG 의 `stroke-width=` 같은 것 32 |
| 문자열로 준 `style` | 10곳 | React 는 `style` 을 객체로 받아요. 값이 변수나 식인 29곳은 타입을 봐요 |
| Preact 용 패키지 | 3종 | `@tanstack/preact-table` 1파일, `lucide-preact` 5파일, `preact/compat` 10파일. React 용으로 바꿔요 |
| Preact 의 `render` 를 직접 부르는 파일 | 6파일 | React 의 root 로 바꿔요 |
| `@testing-library/preact` 를 쓰는 테스트 | 89파일 | React 용으로 바꿔요 |

`class=` 와 `htm/preact` 를 뺀 나머지 줄의 React 쪽 동작은 실행해 보지 않았어요. 2단계의 첫 PR 이 줄마다 확인해요.

따로 볼 것이 다섯이에요.

- **signals 구독.** `@preact/signals-react` 의 Babel transform 은 "대문자 이름 + JSX 포함"으로 컴포넌트를 찾는데 Dashboard 는 JSX 가 0개예요. 구독이 빠지면 에러 없이 화면만 안 바뀌어요. `useSignals()` 호출이나 `@useSignals` 주석 가운데 하나를 골라 codemod 로 넣어요.
- **accounts 진입점.** 로그인 전 화면(`vite.accounts.config.ts`, 테스트 제외 39파일)도 Preact 를 써요. 본체와 나누는 코드는 `lib/type-guards` 와 `lib/sse-reader` 뿐이에요. 같은 codemod 로 옮기되 층을 따로 두고, inline 을 금지한 빌드 설정이 그대로 지켜지는지 봐요.
- **병합.** 파일 약 390개가 한 번에 바뀌어요. Preact 계열을 import 하거나 `class=` 가 있는 파일이 392개이고, 그 가운데 149개가 테스트예요. codemod 를 다시 돌릴 수 있는 스크립트로 만들고, 병합 직전에 main 위에서 다시 돌려요. 운영자가 가능한 한 빨리 병합하기로 정했어요(2026-12-06). 다른 단계를 기다리지 않고, 확인이 끝나는 대로 병합해요.
- **병합 전 확인.** `package.json` 이 바뀌는 PR 이라 `dashboard` 검사가 vitest 전체를 돌려요. 이 검사는 병합을 막지 않아요(§3.3). 결과를 사람이 읽고 병합해요.
- **열린 PR.** 2026-12-06 에 열린 PR 53개 가운데 33개가 `dashboard/` 를 고쳐요(파일 합 196개). 병합 뒤 이 PR 들은 자기 가지에서 같은 codemod 를 돌려요. codemod 는 그때까지 저장소에 두고, 그 뒤에 지워요.

Relay 로 옮긴 화면이 지켜야 할 것은 둘이에요.

- network 함수는 지금 transport 의 인증·CSRF·세션 epoch 처리를 그대로 불러요.
- `Observed<T>` 의 없음·미보고·stale 구분과 `viewProvenance` 표시는 계약이에요. SSE 알림이 오면 해당 query 를 다시 가져오고, 끊긴 구간(`STREAM_GAP`)은 지금처럼 표시해요. 표현 방법은 3단계 설계에서 정해요.

### 3.7 그래프와 Relay 를 쓰는 규칙

운영자가 정했어요(2026-12-08). Relay 21 공식 문서대로 써요. 전역 id 를 지키고, 화면은 render-as-you-fetch 로 읽고, 스키마는 화면 응답이 아니라 그래프로 설계해요.

**지금 main 이 있는 자리 (`ef80debef31`, 2026-12-08)**

| 본 것 | 값 |
|---|---|
| 화면이 query 를 가져오는 곳 | `fetchRelayQuery` 13곳. `fetchQuery` 를 `network-only` 로 감싼 함수예요 |
| `usePreloadedQuery`·`useQueryLoader`·`loadQuery`·`useFragment`·`usePaginationFragment`·`useMutation` | 0곳 |
| fragment 를 읽는 방법 | `@inline` 과 `readInlineData`(5파일) |
| 가져온 값을 드는 곳 | 옛 `resourceCache` 와 signal. Relay store 를 읽는 코드는 없어요 |
| Relay 응답을 옛 화면 타입으로 옮기는 코드 | `planning-relay.ts` 622줄, `runtime-relay.ts` 175줄 |
| 스키마 | 객체 타입 78, union 14, enum 20. `Node` 를 구현한 타입은 `Goal`, `McpClient` 둘 |
| 루트 필드 | 9. `node` 를 뺀 여덟은 REST 응답 하나를 옮긴 snapshot 이에요 |
| 인자를 받는 필드 | `node(id:)` 하나 |
| 목록 필드 | 22. connection 은 0 |
| 다른 객체를 문자열 id 로 가리키는 필드 | `VerificationRun.taskId`, `GoalVerificationReviewRun.goalId`, `McpClient.keeperName` 같은 것 |

지금 방식이 주는 것은 둘이에요. query 가 스키마와 맞는지 `relay-compiler` 가 보고, 응답 타입이 생성돼요. 주지 않는 것도 둘이에요. Relay store 에 쓰인 값을 아무도 읽지 않아서, 전역 id 로 합쳐진 레코드가 화면에 닿지 않아요. 모양을 세 번 적어요. 스키마, query, 그리고 옛 화면 타입과 거기로 옮기는 코드예요.

**그래프 (서버)**

1. 실체는 `Node` 예요. 제 id 로 혼자 다시 찾을 수 있는 것은 `Node` 를 구현하고 `node(id:)` 가 돌려줘요. Task, 검증 실행, Keeper, Keeper 묶음이 여기에 들어요. 측정값·판정·집계처럼 주인 객체 없이는 뜻이 없는 값은 `Node` 가 아니에요.
2. 같은 실체는 어느 길로 닿아도 같은 타입, 같은 `id` 예요. Goal 에서 닿는 Task 와 검증 실행에서 닿는 Task 가 같은 레코드여야 Relay store 가 하나로 합쳐요. 부모마다 따로 만든 투영 타입(`GoalLinkedTask`)은 그 실체의 타입으로 바꿔요.
3. 다른 실체는 문자열 id 가 아니라 필드로 가리켜요. `taskId` 옆에 `task` 를 두고 화면은 `task` 를 골라요. 가리킨 것을 읽지 못할 수 있으면 그 필드를 nullable 로 두거나 union 으로 적어요(§3.2). 도메인 id 필드는 남겨요. TUI 와 로그가 써요.
4. 루트 필드는 화면이 아니라 영역의 입구예요. 화면 하나에 루트 필드 하나를 더하지 않아요. 화면의 query 는 입구 몇 개에서 fragment 를 골라 만들어요. 걸러 읽을 것은 인자로 받아요.
5. 끝없이 늘어나는 목록은 connection 이에요(`edges`, `node`, `cursor`, `pageInfo`, `first`·`after`). 검증 실행, 기록, 메시지가 그래요. 개수가 정해진 목록(Goal 의 기준, 능력 목록)은 그냥 목록이에요(§3.2).
6. 쓰기는 mutation 이 바뀐 실체를 `id` 와 함께 돌려줘요. 화면이 다시 묻지 않아도 store 가 바뀌어요.

치르는 값이 둘이에요.

- snapshot 루트는 한 번 계산해 통째로 내주는데, 그래프는 필드마다 resolver 가 불려요. 같은 요청 안에서 같은 계산을 두 번 하지 않게 값을 요청 단위로 들어야 해요(§3.5 의 둘째 줄).
- 타입을 바꾸면 그 필드를 읽는 query 를 모두 다시 생성해야 해요. Dashboard 는 `relay-compiler --validate` 와 `tsc` 가 빠진 곳을 알려 줘요. TUI 는 `.atd` 로 읽어서 대조 시험이 돌아야 알아요(§3.3). 그래서 새 필드를 먼저 더하고, 읽는 쪽을 옮긴 뒤 옛 필드를 지워요.

**화면 (Dashboard)**

1. 탭 하나에 query 하나예요. 탭을 여는 이벤트(클릭, 주소 변경)가 `loadQuery` 나 `useQueryLoader` 로 가져오기를 시작하고, 탭은 `usePreloadedQuery` 로 읽어요. 그리는 도중에 시작하는 `useLazyLoadQuery` 와 effect 안의 fetch 는 쓰지 않아요. `loadQuery` 는 그리는 중에 부르면 오류를 던져요.
2. 컴포넌트는 자기가 읽는 필드를 제 fragment 에 적고 `useFragment` 로 읽어요. 부모는 자식의 fragment 를 펼쳐 넣기만 하고 그 필드를 읽지 않아요. `@inline` 과 `readInlineData` 는 그리기 밖의 함수에 값을 넘길 때만 써요.
3. 가져온 값의 주인은 Relay store 하나예요. 같은 값을 `resourceCache` 나 signal 에 다시 담지 않아요. Relay 타입을 옛 화면 타입으로 옮기는 코드를 새로 쓰지 않아요.
4. 다시 가져올 때는 `fetchQuery` 로 store 를 고쳐요. SSE 알림과 새로고침 버튼이 그렇게 해요. 보이던 화면을 Suspense 로 가리지 않아요.
5. `fetchRelayQuery` 는 화면에 그리지 않는 읽기에만 남겨요. 지금의 13곳은 그 탭을 옮길 때 지워요.

치르는 값이 셋이에요.

- 캐시에 없는 탭을 처음 열면 Suspense fallback 이 보여요. 다른 화면이나 탭으로 갈 때는 다음 화면을 그릴 수 있을 때까지 앞 화면을 남겨 둬요(아래 배운 것 9).
- signal 과 Relay 가 한 화면에 같이 있게 돼요.
- 화면 시험에 Relay 환경을 넣어 줘야 해요.

**옮길 때 지킬 계약**

§3.6 이 3단계 설계로 미룬 것이에요. 시범 화면에서 정해요.

| 지금 | Relay 위에서 |
|---|---|
| 없음·미보고·읽기 실패의 구분(`Observed<T>`) | 스키마의 union 멤버로 갈라요(§3.2). 화면은 `__typename` 으로 갈라 그려요 |
| 낡았다는 표시와 끊긴 구간(`STREAM_GAP`, `viewProvenance`) | 서버가 주는 값이 아니라 화면의 상태예요. 낡았다는 표시는 시범에서 `resourceCache` 의 기록으로 뒀고(아래 「시범에서 정한 것」), 끊긴 구간 표시(`STREAM_GAP`, `viewProvenance`)는 전처럼 `core/observer.ts` 에 있어요 |
| ETag 재검증 | network 함수가 지금처럼 GET 으로 보내요 |
| 계정·workspace 가 바뀌면 값을 버림 | 지금처럼 epoch 마다 환경을 새로 만들어요 |
| 준비 전 503 | transport 가 지금처럼 다뤄요 |

**Goals 탭 시범에서 정한 것과 배운 것 (#57849·#57910, 2026-12-08)**

정한 것이에요.

- 낡았다는 표시와 읽은 시각은 `resourceCache` 가 같은 키에 기록만 해요. Goal 값은 거기에 없고 Relay store 에 있어요. TTL, 진행 중인 읽기에 합류, 주제별 무효화, 계정이 바뀔 때 비우기를 다시 만들지 않으려는 것이에요. Relay 의 무효화로 옮길지는 정하지 않았어요.
- 네트워크 읽기는 `goals-tab-reads.ts` 의 `readGoalsIntoStore` 가 `fetchRelayQuery`(`fetchQuery` 를 `network-only` 로 감싼 함수)로 store 를 채우고, 탭은 `store-only` 로 준비한 `loadQuery` 참조를 `usePreloadedQuery` 로 읽어요. 값을 store 밖으로 꺼내 그리지 않으므로 화면 규칙 3·4 와 맞고, `resourceCache` 가 읽기 완료를 알 수 있게 감싸개를 썼어요.
- 읽기와 변경 알림 구독은 탭의 lazy 코드 밖에 둬요. 탭 코드가 오기 전에 온 알림도 다시 읽기로 이어져야 해서예요.
- query 문서는 탭 파일에 두고, 미리 읽는 쪽은 생성물(`__generated__/…Query.graphql`)을 import 해요. relay-compiler 가 operation 이름의 앞머리를 파일 이름에 맞추라고 해서예요.

배운 것이에요. 화면을 옮기는 PR 은 이것도 지켜요.

1. 읽기를 시작하는 모듈을 진입 번들에 넣지 않아요. 진입 번들이 import 하는 표(`workspaces/registry.ts` 가 읽는 `subroutes.ts`)에서 그 모듈을 값으로 import 하면, 모듈과 query 생성물이 모든 화면의 첫 번들에 들어가요. 시범에서 진입 번들이 gzip 71,674바이트에서 84,242바이트가 됐고, `import()` 로 바꾸니 71,780바이트로 돌아왔어요. 빌드한 뒤 진입 번들 크기를 갈라진 커밋과 견줘요.
2. 세션이 필요한 읽기는 사건이 일어난 순간의 세션으로 판단해요. 모듈이 도착한 때가 아니에요. 주소로 바로 들어오면 세션을 확인하는 중에 preload 가 불리고, 그때 읽기를 시작하지 않아요.
3. 변경 알림 스트림의 첫 연결은 로그인 확인 응답(`GET /api/v1/auth/whoami`)이 실어 준 위치에서 이어 받아요. 화면은 그 응답 뒤에만 읽어서, 첫 연결이 앞서 낸 읽기를 무효로 하지 않아요. 그러니 주소로 바로 들어올 때도 화면이 붙자마자 읽어도 돼요. 위치가 없으면(엔진이 아직 오르는 중) 첫 연결은 처음부터 시작하고 앞선 읽기를 모두 무효로 해요(`resourceCache.invalidateAll`).
4. Relay 생성 타입의 union 에 있는 `"%other"` 는 타입에만 있어요. 이 빌드가 모르는 멤버는 실행 중에 그 멤버의 실제 이름으로 와요. `case '%other':` 는 컴파일러에게는 빠짐없는 `switch` 지만 실행 값으로는 어느 가지에도 걸리지 않아요. 아는 이름을 직접 확인하고 나머지는 `default` 로 받아요. `default` 안에서 `const unnamed: '%other' = value.__typename` 으로 받으면 컴파일러 검사도 남아요.
5. 같은 실체를 더 적은 필드로 읽는 다른 query 가 이 화면이 아직 받지 않은 Goal 을 목록에 걸어 store 에 쓰면, store 는 이 화면의 query 에 더는 답하지 못해요. Relay 는 같은 `id` 의 레코드에 합쳐 쓰므로 이미 받은 필드는 남지만, 새로 걸린 레코드에는 이 화면의 필드가 없어요. `store-only` 로 읽으면 빠진 필드가 `undefined` 로 와요(타입은 non-null 이에요). 읽기 전에 `environment.check(operation)` 으로 묻고, 답하지 못하면 다시 읽어요. 근본은 그래프 규칙 2 와 화면 규칙 2 예요. 컴포넌트가 제 fragment 로 읽으면 필드가 빠진 줄 하나만 영향을 받아요.
6. 탭의 틀은 데이터 없이 먼저 그려요. 시범 1차는 첫 답이 올 때까지 탭 전체를 불러오는 중으로 뒀어요. 그래서 읽기가 앞서 있지 않을 때 검색 상자가 뜨는 때가 클릭 10ms 뒤에서 313ms 뒤로 늦어졌어요(응답 300ms 조건). 데이터가 필요한 부분만 기다리게 나눠요.
7. 화면과 탭은 `createPreloadableLazy` 로 불러와요. 코드가 와 있으면 멈추지 않고 바로 그려요. `React.lazy` 는 코드가 와 있어도 첫 렌더에서 한 번 멈춰요. React 는 멈춘 내용을 300ms 에 한 번만 드러내서(react.dev 의 Suspense 문서, Caveats), 화면의 effect 와 그 안에서 시작하는 읽기도 그만큼 늦어져요. 화면 등록부(`workspaces/registry.ts`)를 바꾸니, 주소로 바로 들어올 때 화면의 마지막 읽기가 로그인 확인 응답 뒤 317~344ms 에서 30~82ms 로 당겨졌어요(응답을 300ms 늦춘 하네스, 화면 7개 중 화면 읽기가 있는 6개, 3회 가운데 값).
8. 이동 때 시작하는 읽기는 진입 묶음에 든 모듈이 탭 코드와 같은 때에 `import()` 로 불러요(`workspaces/observability/subroutes.ts`). 탭 모듈(`pulse/index`)에 읽기를 두면 읽기는 탭 화면 코드가 다 온 뒤에 나가요. 따로 둔 읽기 모듈은 그 코드를 기다리지 않아요. 측정 하네스는 모든 파일을 똑같이 300ms 늦춰서, 파일 크기에 따른 이 차이는 재지 않았어요. 워크스페이스 모듈이 읽기 모듈을 정적으로 import 하면 같은 워크스페이스의 다른 탭(Infra, Runtime)도 그 코드(gzip 약 95KB)를 받고, 내비 레일에 포인터가 닿을 때마다 약 142KB 를 받아요. 워크스페이스 모듈에서 `import()` 로 부르면 그 모듈이 온 뒤에 한 번 더 왕복해서 효과가 없었어요(바꾸기 전 653ms, 그 판 647ms). Settings 에서 Observability 를 누르면(응답 300ms, 파일을 한 연결로 동시에 받는 조건, 바꾸기 전 빌드와 번갈아 3회씩 잰 가운데 값) Pulse 의 첫 읽기가 코드가 바로 올 때 클릭 347ms 뒤에서 54ms 뒤로, 파일마다 300ms 걸릴 때 647ms 뒤에서 346ms 뒤로 당겨졌어요. 포인터를 400ms 올려 둔 뒤 누를 때는 그대로예요(336 → 333ms). 탭 코드가 워크스페이스 코드에 같이 든 화면(Lanes, Keepers, Knowledge 의 첫 탭)은 코드가 오자마자 읽어서(354~369ms) 얻을 것이 없었어요. 세션은 이동한 순간에 판단해요(위 2번, `workspaces/registry.ts` 의 `readEpochAtEvent`). 링크에 포인터나 초점이 닿을 때는 코드만 받아요(`SubroutePreloadCause`). Pulse 는 읽기가 15개라, 누르지 않고 지나가는 포인터마다 서버가 그만큼 일하게 돼요. Work 의 Goals 와 Lanes 의 Workflows 는 전처럼 닿을 때도 읽어요. 읽기 모듈이 왔을 때 주소가 Pulse 가 아니면 읽지 않아요. 그 전에 다른 화면으로 떠났다면 읽기를 쓸 탭이 붙지 않아서예요.
9. 화면은 주소를 props(`WorkspaceViewProps.route`)로만 읽어요. 주소는 signal 이라 React 가 이동을 Transition 으로 그리지 못해요(react.dev 의 useSyncExternalStore 문서, Caveats). 그래서 코드가 아직 오지 않은 화면으로 가면 불러오는 중 표시가 먼저 떴어요. React 는 멈춘 내용을 300ms 에 한 번만 드러내서(위 7번), 다음 화면과 그 화면의 읽기도 그만큼 늦었어요. 지금은 화면 자리(`app.ts` 의 `WorkspaceHost`)가 `useDeferredValue` 로 늦게 따라오는 주소를 받아 화면을 그려요. 다음 화면을 그릴 수 있을 때까지 앞 화면이 남아요. 남은 화면이 `currentRoute.value` 를 직접 읽으면 새 주소로 다시 그려지고 제 읽기를 또 보내요. 시제품이 `#/lanes?view=patchbay` 에서 Work 로 갈 때 `PatchbayRelayQuery` 를 한 번 더 보낸 까닭이에요. 그래서 그리는 중에 주소를 읽던 화면 파일 19개가 주소를 props 로 받게 했어요. 함께 정한 것과 잰 값이에요.
   - 화면과 탭이 같으면 늦추지 않아요. query 나 entity 만 바뀌면 바로 다시 그려요. 늦추면 주소를 따라 그리는 입력란에 떠나는 값이 한 번 돌아와요.
   - 이 세션이 열 수 없는 화면은 다음 화면을 기다리는 동안에도 남기지 않아요.
   - 앞 화면은 마지막으로 늦춰 그린 화면(`useDeferredValue` 가 마지막으로 commit 한 값)일 때만 남겨요. 세션 epoch 가 바뀌었거나 그때 화면 대신 게이트(세션을 확인하는 중 같은 안내)를 그렸으면 다음 화면을 바로 그려요. 남기면 앞 화면이 새 key 로 다시 마운트되거나 보인 적 없는 화면이 마운트돼서, 곧 바뀔 화면이 읽기를 보내요.
   - 같은 화면 안의 이동과 게이트는 늦추지 않고 바로 그려요. 늦춘 값이 따라오기 전에 다른 화면으로 가면, 그보다 앞서 늦춰 그린 화면이 남아요. 이 틈은 화면을 한 번 다시 그리는 동안이에요.
   - 맨 위로 스크롤은 그려진 화면을 따라가요.
   - 내비 레일은 바로 옮겨 가니, 앞 화면이 남아 있는 동안 화면 자리(`main`)는 `aria-busy` 를 달고 0.2초 뒤부터 흐려져요(react.dev 의 useDeferredValue 문서, Indicating that the content is stale).
   - 지금 주소가 필요한 곳은 signal 을 그대로 읽어요. 세션 판단, 이동할 때의 preload, 셸(내비 레일, 상단 바, 모바일 내비)이 그래요. 기다린 뒤 아직 이 주소인지 묻는 handler(`keepers/index.ts`)와 주소를 `replace` 로 고쳐 쓰는 handler 둘(`lanes/workflows-tab.ts`)은 `currentRoute.peek()` 을 읽어요. 남아 있는 화면의 props 는 떠나는 주소예요.
   - 오류 카드의 「Lanes로 이동」은 카드의 화면이 Lanes 일 때만 카드를 지워요. 다른 화면의 카드는 그 화면과 같이 사라져요. 바로 지우면 실패한 화면을 Lanes 가 올 때까지 한 번 더 그리고, 실패도 한 번 더 남아요.
   - htm 템플릿은 props 를 검사하지 않아요. `route` 를 빠뜨린 자리는 실행할 때 TypeError 로 드러나요. 시험은 `test-support/routed-screen.ts` 의 `RoutedScreen` 과 `routed` 로 화면에 지금 주소를 넘겨요.
   - 이제 화면이 `currentRoute.value` 를 읽으면 lint 규칙(`no-restricted-properties`)에 걸려요. 빼는 곳은 `app.ts`, main 옆에 그리는 셸 세 파일(`top-bar.ts`·`nav-rail.ts`·`mobile-nav.ts`), 라우터, 시험이에요. 화면이 쓰는 다른 셸 모듈은 규칙을 거쳐요. 이 규칙은 `pnpm lint`(oxlint)로 돌고, 대시보드가 바뀐 PR 은 CI 의 `dashboard` 검사에서도 이 규칙을 거쳐요.
   - Settings 에서 다른 화면으로 가면(응답 300ms, 코드가 바로 오고 파일을 한 연결로 동시에 받는 조건, 바꾸기 전 빌드와 번갈아 3회씩 잰 가운데 값) 마지막 읽기가 Lanes 는 클릭 402ms 뒤에서 142ms 뒤로, Keepers 는 374ms 뒤에서 139ms 뒤로, Knowledge 는 364ms 뒤에서 131ms 뒤로 당겨졌어요. Work 와 Observability 는 이동할 때 읽기를 시작해서(위 8번) 그대로예요(122 → 106ms, 124 → 132ms). 화면 안에서 재니 바꾸기 전에는 클릭 58~97ms 뒤에 불러오는 중 표시가 뜨고 357~392ms 뒤에 Lanes 가 떴어요. 바꾼 뒤에는 표시 없이 Settings 가 남았다가 95~250ms 뒤에 Lanes 가 떴어요(9회씩, 부하가 큰 한 번은 481ms). `#/lanes?view=patchbay` 에서 Work 로 갈 때 클릭 뒤 `PatchbayRelayQuery` 는 나가지 않았어요(3회).
   - 머신 부하가 클 때(load 400 넘음) 잰 3회씩도 Keepers 와 Knowledge 는 같은 꼴이었어요(381 → 156ms, 377 → 156ms). Lanes 는 회마다 193~542ms 로 흔들렸어요(바꾸기 전 395~401ms). 하네스는 요청을 보낸 시각을 브라우저 밖에서 찍어서, 부하가 크면 늦게 찍혀요.
10. 측정 하네스가 파일을 HTTP/1.1 로 주면 브라우저가 한 호스트에 연결을 6개만 열어요. 파일을 300ms 늦추면 파일이 많은 화면은 6개씩 차례로 와서 실제보다 느려 보여요. Lanes 로 갈 때 첫 읽기가 클릭 1,611ms 뒤로 보였는데, 하네스가 파일을 브라우저 안에서 답하게(`page.route`) 하니 366ms 뒤였어요(같은 빌드, 한 번씩 잰 값). 파일 지연을 넣어 잴 때는 연결 수 제한을 빼고 재요.

잰 것이에요. 응답을 300ms 늦춘 조건에서 각 3회, 가운데 값이에요. 변경 알림 스트림은 없는 조건이에요.

| 여는 방법 | 전: 첫 Goal 줄 | 뒤: 첫 Goal 줄 |
|---|---|---|
| 탭 링크에 포인터를 1.5초 올린 뒤 클릭 | 클릭 337ms 뒤 | 클릭 33ms 뒤 |
| 포인터가 닿자마자 클릭 | 클릭 336ms 뒤 | 클릭 313ms 뒤 |
| 주소로 바로 들어옴 | 시범 때는 전과 같았어요. 탭이 붙은 뒤에 읽었고, 탭은 300ms 대기 뒤에 붙었어요. 위 3번과 7번에서 고쳤어요 | |

재는 방법은 #57849 본문에 있어요. 서버와 로그인 없이, 빌드를 파일 서버로 띄우고 페이지의 `fetch` 가 정해 둔 답을 주게 해서 실제 브라우저에서 쟀어요. 스트림을 흉내 내지 않은 측정은 「요청이 한 번 나간다」를 말해 주지 못해요.

**순서**

1. 이 절을 병합해요. 그 뒤에 여는 이전 PR 은 이 규칙을 따라요. 새 타입은 그래프 규칙 1~5 를, 새 화면 읽기는 화면 규칙 1~3 을 지켜요.
2. Work 의 Goals 탭 하나를 화면 규칙대로 옮겨요. 위 표의 다섯이 지켜지는지 실제 화면으로 봐요.
3. 시범에서 잰 것으로 나머지를 정해요. 지운 줄 수, 탭을 열 때 나가는 요청 수, 못 지킨 계약이에요. 스키마는 여러 타입이 가리키는 Task 부터 `Node` 로 바꿔요.

얼마나 빨라지는지는 재지 않았어요. 시범에서 재요.

## 4. 대안

| 대안 | 고르지 않은 이유 |
|---|---|
| ATD 만 넓히고 REST 를 유지 | 손 디코더는 없어지지만 경로 문자열과 `view` 같은 모양 고르기가 남아요 |
| `.atd` 를 서버 타입의 원본으로 삼고 resolver 가 그 레코드를 돌려줌(이 RFC 의 첫 판) | 서버가 레코드를 통째로 만들어서 고르지 않은 필드도 계산해요. 모양을 `.atd` 와 스키마에 두 번 적어요 |
| TUI query 를 손으로 씀 | 선택 필드가 query 에서 빠져도 reader 는 없는 값으로 읽고 넘어가요 |
| Dashboard 를 `atdts` reader 로 먼저 옮기고 나중에 Relay 로 바꿈 | Relay 가 오면 지우는 코드예요. `atdts` 는 빌드 의존성에 없고 adapter 를 읽지 않아요 |
| Relay 대신 graphql-codegen 과 urql | Preact 를 유지할 수 있어요. codegen 의 fragment masking 은 React hook 이 아니고 `@urql/preact` 5.0.0 이 있어요(2026-12-06 확인). 운영자가 Relay 를 골랐고, 그래서 React 19 이전이 따라와요 |
| Preact compat 위에서 Relay | Relay 가 지원하는 조합이 아니고, 다시 불러올 때마다 기존 화면이 fallback 으로 가려져요 |
| 지금 `/graphql` 스키마를 넓힘 | §3.2 의 이유로 새로 세워요 |

## 5. 단계와 확인

단계마다 native stack 하나이고, 단계마다 손으로 쓴 코드를 지워요. 번호는 이름이에요. 순서는 「먼저」 칸이 정해요.

| 단계 | 하는 일 | 먼저 | 지우는 것 | 확인 |
|---|---|---|---|---|
| 1 | 새 스키마에 planning 읽기를 내요(Goal 목록, rollup, Task 개수). `schema.graphql` 과 그 시험, ctx 의 인증 주체와 권한 판정, 읽기 실패 union, GET 재검증, 준비 전 503 이 여기서 들어와요 | §6 의 1·2·3번 | 옛 스키마 `lib/graphql_api.ml`·`.mli` 와 그 시험 둘 | 인증 없는 요청 거절(h1·h2 계약 스크립트는 지금 POST 만 봐요. GET 을 더해요), planning query 시험, `schema.graphql` 시험, enum 값이 모두 문자열로 나오는지 보는 시험, Relay 가 만드는 꼴의 query(fragment·변수·`@include`)를 서버가 읽는지 보는 시험 |
| 2 | Dashboard 를 React 19 로 옮겨요(§3.6) | 없음 | Preact 의존 | vitest 전체, 화면 실측, §3.6 표의 줄마다 점검 |
| 3 | Dashboard 의 planning 읽기 넷을 Relay 로 옮겨요(§2). Relay 생성물과 그 시험이 여기서 들어와요 | 1, 2 | 앞의 셋이 손으로 읽는 코드와 `decodeGoalList` 의 planning 갈래. `decodeGoalList` 는 `goals` 의 work 읽기도 써서 남아요 | Relay 생성물 시험, shell 의 planning 읽기와 Work 화면의 Tasks·Inbox·Goals 탭 실측. Goals 탭의 planning 읽기는 work 읽기가 실패했을 때만 가는 길이라, 실패를 만들어서 봐요 |
| 4 | TUI 가 planning 을 GraphQL 로 읽어요. `.atd` 읽기 타입, query 생성, 스키마 대조 시험이 여기서 들어와요 | 1, §6 의 4·6번 | `decode_planning_snapshot`, `decode_planning_backlog_counts`, `decode_goal`, 호출처가 없는 `goals_path`, 그 시험 | 대조 시험, 서버·TUI 시험, TUI 화면 실측 |
| 5 | planning 의 REST 길을 지워요 | 3, 4 | `/api/v1/dashboard/planning` 라우트, `planning_json`, bootstrap 의 `planning` 조각과 미리 데우기, 문서에 적힌 그 경로 | `rg` 로 `dashboard/`·`lib/`·`scripts/`·`test/`·`docs/` 에 남은 호출처가 0인지 본 뒤 삭제 |
| 6 | planning 한 줄기에서 더한 줄 수, 지운 줄 수, 남은 손 디코더, 겪은 고장을 재요 | 5 | | 다음 도메인을 정하거나 멈춰요 |

1단계와 2단계는 같이 시작해요. 3단계와 4단계는 서로 기다리지 않아요.

2단계는 되돌리기 어려워요. 6단계의 판정이 「멈춤」이어도 Dashboard 는 React 19 에 남아요. 「멈춤」이면 planning 만 GraphQL 이고 나머지는 REST 인 상태도 남아요. planning 을 REST 로 되돌릴지도 6단계가 정해요.

3단계는 `fetchQuery` 로 읽는 모양으로 병합됐어요. §3.7 은 그 뒤에 정한 규칙이에요. 시범 화면 하나로 확인한 뒤 나머지 화면과 스키마를 옮겨요.

1~5단계의 stack 은 PR 본문에 더한 줄 수와 지운 줄 수를 적어요. 6단계가 그 값을 모아요.

`goals` 경로의 pulse·work·tree 읽기와 쓰기(POST)는 그 뒤예요. 쓰기는 같은 도메인의 읽기가 옮겨진 뒤 mutation 으로 옮겨요.

전체 지표는 둘이에요. Dashboard 는 "검사 없이 타입만 주장하는 호출" 수예요. 지금 약 139곳이고, 0이 되면 `payload as T` 길을 지워요. TUI 는 `wire*.ml` 의 줄 수예요. 지금 31,371줄이에요.

## 6. 열린 질문

1. `graphql` 0.14.0 은 2022-07-08 뒤로 릴리스가 없고 §3.2 의 셋이 없어요. 그대로 쓰면서 밖에서 채울지, 저장소 안으로 들여서 고칠지 정해야 해요.
2. `GET /graphql` 은 지금 Playground 화면을 돌려줘요. 읽기 query 를 GET 으로 받으면 Playground 는 query 가 없을 때만 나와요. 남길지 정해야 해요.
3. 필드 권한이 사람별 권한 좁히기(#57350)와 어떻게 맞물리는지, 필드 권한을 어디서 한눈에 볼지는 1단계 설계 전에 그 RFC 를 읽고 정해요.
4. 새 `.atd` 를 atdgen 으로 읽을지 atdml 로 읽을지 정해야 해요. ATD 문서는 atdml 을 후계로 권하고 atdgen 은 최소 유지보수만 받는다고 적어요. 같은 문서가 atdml 을 experimental 로 표시해요. 제안은 지금 `.atd` 들이 쓰는 atdgen 이에요.
5. introspection 은 끌 수 없고 깊이·alias 제한이 없어요. 지금은 막지 않아요. 여러 사람이 쓰기 전에 정해요.
6. TUI 가 query 를 어디에 적을지는 운영자가 보류했어요(2026-12-06). §3.4 는 `.atd` 읽기 타입에서 query 를 생성하는 안이에요. 다른 안은 TUI 도 GraphQL query 를 적고, `.atd` 를 그 query 와 스키마에서 생성하는 것이에요. 그러면 §3.3 의 TUI 대조 시험이 필요 없고, 생성기를 새로 써야 해요. 생성기의 크기는 재지 않았어요. 생성물을 빌드할 때 만들지 커밋할지도 같이 정해요(§3.4). 4단계를 시작하기 전에 정해요.
7. OCaml 시험 둘(`schema.graphql`, TUI 대조)을 main 최소 빌드에서도 돌릴지 정해야 해요. PR 에서 도는 검사는 아니에요. 돌리면 낡은 `schema.graphql` 과 TUI 쪽 어긋남이 병합 뒤 main 에서 잡혀요. 최소 빌드에는 Node 가 없어서 Relay 생성물은 거기서 못 봐요. 최소 빌드가 그 시험을 링크할 수 있는지는 보지 않았어요. 안 돌리면 release candidate 검증이 첫 자동 검사예요. 1단계 설계에서 정해요.
8. query 전문 대신 id 로 보낼지 정해야 해요(persisted query). `relay-compiler` 의 `persistConfig` 가 query 마다 id 를 만들고, 생성물에는 query 전문이 남지 않아요. 서버가 id 와 query 의 표를 들어야 해요. 지금은 전문을 GET URL 에 싣고, 7,500자를 넘으면 POST 로 보내요. POST 는 재검증을 타지 않아요.
9. 알림을 SSE 로 둘지 GraphQL subscription 으로 옮길지 정해야 해요. §3.1 은 SSE 를 그대로 써요. subscription 이면 서버가 바뀐 실체를 실어 보내서 화면이 다시 묻지 않아요. 전송 길은 정하지 않았어요.
10. `Node` 로 바꿀 실체의 목록과 순서를 정해야 해요. Task, 검증 실행, Keeper, Keeper 묶음이 후보예요. Keeper 는 아직 스키마에 타입이 없어요.

## 출처

2026-12-06 확인.

- npm registry: `react-relay` 21.0.1, `preact` 11.3.0, `react` 19.3.1, `@preact/signals-react` 3.12.0, `@urql/preact` 5.0.0
- relay.dev: glossary(Relay Hooks, Node), graphql-server-specification, quick-start(compiler 설정), network-layer, compiler guide(`--validate`), production(생성물 커밋)
- react.dev reference: common components(`style`, `className`, `htmlFor`)
- preactjs.com guide v11: hooks(`useTransition`), upgrade-guide
- `preactjs/signals` 의 react-transform README
- the-guild.dev GraphQL Code Generator: client preset 의 fragment masking, 지원 클라이언트 목록
- atd.readthedocs.io: atdgen reference(`null` 필드, `adapter.ocaml`), atdml
- GitHub API: `andreas/ocaml-graphql-server` 릴리스, `ahrefs/atd` 4.2.0, 이 저장소 ruleset 의 required check 설정
- 설치된 소스: `graphql` 0.14.0 의 `graphql_schema.ml`, `atdgen-runtime` 4.2.0 의 `json_adapter.ml`
- `masc.opam.locked` 의 `ppxlib` 0.38.0·`ppx_enumerate` v0.17.0, `opam install graphql_ppx --dry-run`

2026-12-08 확인.

- npm registry: `react-relay` 21.0.1(latest)
- relay.dev guided-tour: rendering/queries(preloaded query, 그리는 중의 `loadQuery`), refetching/refreshing-queries(`fetchQuery` 로 store 를 고친 뒤 `store-only` 로 읽기), reusing-cached-data(fetch policy, 보존, 낡음), list-data/rendering-connections(`@connection`, `@refetchable` 을 붙일 수 있는 타입)
- relay.dev tutorial: queries-2(preloaded query 를 권하는 문장), fragments-1(data masking), refetchable-fragments(`Node`, `node`, `useTransition`)
- relay.dev glossary(`Node`, `@inline`), guides/graphql-server-specification, guides/persisted-queries, guides/client-schema-extensions
