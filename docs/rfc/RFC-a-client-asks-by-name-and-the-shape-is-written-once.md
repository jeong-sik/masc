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

Dashboard 와 TUI 는 서버에 경로 문자열로 묻고, 받은 JSON 을 각자 손으로 읽어요. Goal 을 읽는 길만 해도 경로 둘에 view 가 다섯이고, 손으로 읽는 곳이 여덟이에요. 서버가 필드를 바꿔도 컴파일러는 아무 데도 알려 주지 않아요.

이 RFC 는 세 가지를 정해요.

- **서버가 내주는 모양은 GraphQL 스키마에 한 번 적어요.** 묻는 이름, 인자, 권한, 읽지 못한 이유가 거기 있어요.
- **클라이언트는 자기가 읽는 필드를 한 번 적어요.** Dashboard 는 React 19 로 옮긴 뒤 Relay fragment 로 적고, TUI 는 `.atd` 읽기 타입으로 적어요. query 와 reader 는 거기서 생성해요.
- **어긋남은 PR 에서 잡아요.** 스키마가 바뀌면 Dashboard 는 `relay-compiler` 와 `tsc` 가, TUI 는 `.atd` 를 스키마와 견주는 검사가 실패해요.

한 번에 바꾸지 않아요. planning 읽기 한 줄기를 끝까지 옮기고, 든 비용과 얻은 것을 잰 뒤 다음 도메인을 정해요(§5).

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
- **서버 조립이 넷이에요.** `dashboard_goals.ml` 에 pulse·work·tree 가 따로 있고, `server_dashboard_http.ml` 의 `planning_json` 이 넷째예요. planning 은 저장 코덱 `Goal_store.goal_to_yojson` 의 결과에 필드를 덧붙여 내보내요. 저장 모양을 바꾸면 응답 모양이 같이 바뀌어요.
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
- 페이지를 넘기는 목록만 connection 으로 내요. 나머지는 그냥 목록이에요.
- 깊이를 모르는 트리는 평평한 목록과 부모 참조로 내요. GraphQL query 는 깊이를 모르는 재귀를 고를 수 없어요. Goal tree 의 `children` 이 여기에 해당해요.
- GraphQL 의 `Int` 는 32비트인데 라이브러리는 범위를 검사하지 않아요. 바이트 수나 오프셋처럼 넘을 수 있는 값은 별도 scalar 로 내고 JSON 에서는 문자열로 적어요.

**읽지 못한 것과 없는 것**

- 클라이언트가 갈라서 다르게 보여 줘야 하는 실패는 union 멤버로 적어요. planning 은 Goal 저장소를 못 읽으면 `Goal_unavailable_envelope` 을 돌려주는데, 이것이 멤버 하나가 돼요. `errors` 는 요청이 틀렸을 때만 쓰고, 클라이언트는 그 문장을 읽어서 가르지 않아요.
- TUI 는 지금 키가 없으면 미보고, `null` 이면 없음으로 읽어요(`Wire_common.observed_of_json`, protocol 9파일 202줄). GraphQL 은 고른 필드를 빼지 않아서 키 없음으로는 뜻을 전할 수 없어요. 둘을 갈라야 하는 필드는 스키마에서 union 으로 적어요.

**권한**

- resolver 가 검사해요. 대상은 루트 필드, 다른 접근 등급의 객체로 건너가는 필드, `node(id:)` 예요. `node(id:)` 는 모든 타입으로 들어가는 문이라 타입마다 검사해요.
- ctx 가 인증된 주체와 판정 함수를 들고 와요. 지금 ctx 에는 `workspace_config` 하나뿐이에요. 판정은 값을 돌려주는 `Auth_gate.holds`·`decide` 를 써요.
- 필드 권한은 라우트 권한 표(`Route_access`)에 나타나지 않아요. 어디서 보이게 할지는 §6 의 5번에서 정해요.

라이브러리는 지금 쓰는 `graphql` 0.14.0 이에요. subscription, interface, union 을 지원해요. 없는 것은 셋이에요. SDL 출력이 없고, query 의 필드를 스키마와 미리 견주는 단계가 없고(모르는 필드는 그 객체를 읽는 순간에야 오류가 돼요), 깊이 제한이 없어요. 마지막 릴리스가 2022-07-08 이라는 점과 함께 §6 에서 물어요.

### 3.3 어긋남은 PR 의 검사가 잡아요

`atd-native-gen` 과 같은 방식을 써요. 생성물을 커밋하고, `@check` 규칙이 다시 만들어 `diff` 해요.

- **`schema.graphql`.** 작은 실행 파일이 스키마를 SDL 로 찍어요. 라이브러리에 SDL 출력이 없어서 이 출력기는 새로 써요.
- **TUI query 와 대조.** `.atd` 읽기 타입에서 query 문자열을 생성하고, 같은 타입을 스키마와 견줘요. 필드가 있는지, 필수·선택이 non-null·nullable 과 맞는지, enum 값 집합과 union 멤버 집합이 같은지 봐요.
- **Dashboard.** `relay-compiler` 생성물을 커밋하고, `dashboard` 검사가 생성물이 최신인지 본 뒤 `tsc` 를 돌려요.

두 실행 파일이 `@check` 에서 돌려면 스키마 라이브러리가 서버 본체에 기대면 안 돼요. PR 의 `type-check` 는 캐시에서 되살린 switch 에 시스템 패키지를 설치하지 않아요. 근거가 「`@check` 가 링크하는 실행 파일은 OCaml 라이브러리만 쓴다」예요(`pr-type-check.yml`). 지금 스키마는 서버 본체 라이브러리 안에 있어요.

- Goal 타입은 `masc_goal` 라이브러리에 따로 있어요. 스키마 라이브러리는 이런 도메인 라이브러리에만 기대요.
- 본체에 있는 저장소 읽기와 권한 판정은 ctx 의 함수로 받아요.
- `masc_goal` 의 의존을 끝까지 따라가는 일은 1단계에서 해요. 시스템 패키지가 걸리면 두 검사는 서버 시험으로 내려가고, PR 에서는 잡지 못해요.

이 방식은 PR 마다 도는 검사를 늘려요. `@check` 에 실행 파일 둘, `dashboard` 검사에 한 단계예요. 헌법은 운영자 요청 없이 PR 검사를 늘리지 않으니 §6 에서 물어요.

값에 따라 달라지는 어긋남은 시험이 봐요. 서버와 TUI 를 같이 링크하는 시험(`test/server_tui_v2_api/` 가 선례)이 생성된 query 를 실행해 reader 로 읽어요. 이 시험은 PR 에서 돌지 않고 dispatch 로 돌려요.

남는 틈이 하나 있어요. `dashboard/` 만 바꾼 PR 에서는 `type-check` 가 `@check` 를 돌리지 않아서, `schema.graphql` 을 손으로 고친 PR 은 그 PR 에서 안 잡혀요. main 의 최소 빌드가 잡아요.

### 3.4 TUI 는 `.atd` 읽기 타입으로 읽어요

OCaml 용 GraphQL 클라이언트 생성 도구는 쓸 수 없어요. `graphql_ppx` 1.2.2 는 `ppxlib < 0.36.0` 을 요구하는데 masc 는 0.38.0 이라서 `opam install --dry-run` 이 충돌로 끝나요. `ppx_graphql` 은 opam 에서 찾지 못했어요(둘 다 2026-12-06).

대신 이렇게 해요.

- TUI 가 읽는 것 하나를 `.atd` 읽기 타입 하나로 적어요. 스키마 타입의 필드 가운데 TUI 가 쓰는 것만 적어요.
- 생성기가 그 타입의 필드를 전부 고르는 query 를 만들어요. union 자리에는 `__typename` 과 멤버별 inline fragment 를 넣어요. query 를 손으로 쓰지 않아요.
- 응답은 atdgen reader 로 읽어요.

두 표기법은 세 군데에서 만나요.

| | GraphQL 응답 | atdgen reader |
|---|---|---|
| 값이 없음 | 키는 있고 값이 `null` | 선택 필드의 `null` 을 없는 것으로 읽어요 |
| enum | 문자열 | payload 없는 합을 문자열로 읽어요 |
| union | `{"__typename":"T", …}` | `["T", {…}]` |

union 만 모양이 달라요. TUI 가 reader 에 넣기 전에 `__typename` 을 가진 객체를 `["T", {…}]` 로 바꿔요. `.atd` 에 adapter 를 달지 않아요. atdgen 의 type-field adapter 는 payload 없는 변이까지 `["T", {…}]` 로 바꾸고, writer 출력도 바꿔요.

`null` 과 enum 은 atdgen 문서와 생성 코드에서 읽은 것이에요. 실행해서 확인하는 일은 2단계에서 해요.

달라지는 동작이 하나 있어요. TUI 가 서버가 모르는 필드를 고르면 그 요청은 오류로 끝나요. 지금은 키가 없으면 미보고로 읽고 넘어가요.

### 3.5 지금 읽기가 가진 계약을 옮겨요

줄기를 옮기기 전에 그 읽기가 지금 가진 것을 적고, 옮기는 방법을 하나씩 정해요. Goal 읽기에는 넷이 있어요.

| 지금 | 옮기는 방법 |
|---|---|
| 브라우저와 TUI 가 ETag 로 다시 물어 304 를 받아요. 이 재검증 목록의 처음 경로들이 한 번 갱신하는 바이트의 81.6% 였어요(2026-08-13 실측, `dashboard/src/api/core.ts` 주석). `goals` 와 `planning` 둘 다 목록에 있어요 | 읽기 query 는 GET 으로 보내 같은 재검증을 타요. `/graphql` 은 이미 GET·POST 로 등록돼 있고, 두 클라이언트의 전송 코드는 저장소 안에 있어요. query 가 URL 에 싣기에 길면 이름으로 부르는 길을 1단계에서 정해요 |
| 서버가 Goal tree 응답을 세대 키로 캐시하고 옛 tree 를 먼저 줘요. 계산 한 번에 9.3초가 걸린 기록이 있어요(2026-10-28, `server_dashboard_http.ml` 주석). planning 에도 캐시가 있어요 | 캐시를 응답이 아니라 계산한 값에 둬요. 클라이언트마다 고르는 필드가 달라서 응답을 통째로 캐시할 수 없어요. 요청마다 드는 직렬화 비용은 옮길 때 재요 |
| GET 의 `expected_base_path`·`expected_masc_root` 로 workspace 가 맞는지 확인해요(`validate_read_workspace_precondition`) | `/graphql` 요청의 URL 인자로 그대로 두고 같은 함수가 검사해요 |
| workspace 를 지정한 tree 읽기는 응답 헤더 `x-masc-goal-tree-read: direct-v1` 을 요구해요 | 헤더는 요청 하나에 하나라 필드마다 달 수 없어요. 그 읽기의 결과 타입에 필드로 적어요 |

첫 줄기인 planning 에는 첫째와 둘째가 걸려요. 셋째가 걸리는지는 1단계에서 확인해요. 넷째는 tree 를 옮길 때의 일이에요.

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
| `@testing-library/preact` 를 쓰는 테스트 | 89파일 | React 용으로 바꿔요 |

`onFocusIn=` 부터 `defaultValue` 까지 네 줄의 React 쪽 동작은 실행해 보지 않았어요. 4단계의 첫 PR 이 속성마다 확인해요.

따로 볼 것이 셋이에요.

- **signals 구독.** `@preact/signals-react` 의 Babel transform 은 "대문자 이름 + JSX 포함"으로 컴포넌트를 찾는데 Dashboard 는 JSX 가 0개예요. 구독이 빠지면 에러 없이 화면만 안 바뀌어요. `useSignals()` 호출이나 `@useSignals` 주석 가운데 하나를 골라 codemod 로 넣어요.
- **accounts 진입점.** 로그인 전 화면(`vite.accounts.config.ts`, 테스트 제외 39파일)도 Preact 를 써요. 본체와 나누는 코드는 `lib/type-guards` 와 `lib/sse-reader` 뿐이에요. 같은 codemod 로 옮기되 층을 따로 두고, inline 을 금지한 빌드 설정이 그대로 지켜지는지 봐요.
- **병합.** 파일 약 775개가 한 번에 바뀌어요. codemod 를 다시 돌릴 수 있는 스크립트로 만들고, 병합 직전에 main 위에서 다시 돌려요. 그동안 다른 dashboard PR 과 부딪히니 병합 시점은 운영자가 정해요.

Relay 로 옮긴 화면이 지켜야 할 것은 둘이에요.

- network 함수는 지금 transport 의 인증·CSRF·세션 epoch 처리를 그대로 불러요.
- `Observed<T>` 의 없음·미보고·stale 구분과 `viewProvenance` 표시는 계약이에요. SSE 알림이 오면 해당 query 를 다시 가져오고, 끊긴 구간(`STREAM_GAP`)은 지금처럼 표시해요. 표현 방법은 5단계 설계에서 정해요.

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

서버·TUI 줄기(1~3)와 Dashboard 줄기(4~5)가 따로 가요. 단계마다 native stack 하나이고, 단계마다 손으로 쓴 코드를 지워요.

| 단계 | 하는 일 | 지우는 것 | 확인 |
|---|---|---|---|
| 1 | 새 스키마에 planning 읽기를 내요(Goal 목록, rollup, Task 개수). 스키마 라이브러리, `schema.graphql` 규칙, ctx 의 권한 판정, 읽기 실패 union, GET 재검증이 여기서 들어와요 | 옛 스키마 `lib/graphql_api.ml` | 인증 없는 요청 거절(h1·h2 계약 스크립트), planning query 시험 dispatch, Relay 가 만드는 꼴의 query(fragment·변수·`@include`)를 서버가 읽는지 보는 시험 |
| 2 | TUI 가 planning 을 GraphQL 로 읽어요. `.atd` 읽기 타입, query 생성, 스키마 대조가 여기서 들어와요 | `decode_planning_snapshot`, `decode_goal`, 호출처가 없는 `goals_path` | `@check` 의 대조, 서버·TUI 시험 dispatch, TUI 화면 실측 |
| 3 | 1~2 에서 더한 줄 수, 지운 줄 수, 겪은 고장을 재요 | | Dashboard 줄기를 이어 갈지, 멈출지 정해요 |
| 4 | Dashboard 를 React 19 로 옮겨요(§3.6) | Preact 의존 | vitest 전체, 화면 실측, §3.6 표의 속성 점검 |
| 5 | Dashboard 의 planning 읽기 넷을 Relay 로 옮겨요(§2) | 그 넷의 손 디코더, `/api/v1/dashboard/planning` 라우트 | `rg` 로 `dashboard/`·`lib/`·`scripts/`·`test/` 에 남은 호출처가 0인지 본 뒤 삭제, Work 화면의 Tasks·Inbox·Goals 탭 실측 |
| 6 | planning 한 줄기에서 지운 줄 수, 남은 손 디코더, 겪은 고장을 재요 | | 다음 도메인을 정하거나 멈춰요 |

4단계는 되돌리기 어려워요. codemod 는 1단계와 같이 만들기 시작하고, 병합은 3단계 판정 뒤로 두기를 제안해요(§6 의 3번).

`goals` 경로의 pulse·work·tree 읽기와 쓰기(POST)는 그 뒤예요. 쓰기는 같은 도메인의 읽기가 옮겨진 뒤 mutation 으로 옮겨요.

전체 지표는 둘이에요. Dashboard 는 "검사 없이 타입만 주장하는 호출" 수예요. 지금 약 139곳이고, 0이 되면 `payload as T` 길을 지워요. TUI 는 `wire*.ml` 의 줄 수예요. 지금 31,371줄이에요.

## 6. 열린 질문

1. `graphql` 0.14.0 은 2022-07-08 뒤로 릴리스가 없고 §3.2 의 셋이 없어요. 그대로 쓰면서 밖에서 채울지, 저장소 안으로 들여서 고칠지 정해야 해요.
2. §3.3 은 PR 마다 도는 검사를 늘려요. `@check` 에 실행 파일 둘, `dashboard` 검사에 한 단계예요. 넣을지 정해야 해요. 안 넣으면 어긋남은 dispatch 한 시험과 main 에서 잡혀요.
3. React 이전(4단계)을 언제 병합할지 정해야 해요. 제안은 준비를 1단계와 같이 시작하고 병합은 3단계 판정 뒤에 하는 것이에요.
4. `GET /graphql` 은 지금 Playground 화면을 돌려줘요. 읽기 query 를 GET 으로 받으면 Playground 는 query 가 없을 때만 나와요. 남길지 정해야 해요.
5. 필드 권한이 사람별 권한 좁히기(#57350)와 어떻게 맞물리는지, 필드 권한을 어디서 한눈에 볼지는 1단계 설계 전에 그 RFC 를 읽고 정해요.
6. 새 `.atd` 를 atdgen 으로 읽을지 atdml 로 읽을지 정해야 해요. ATD 문서는 atdml 을 후계로 권하고 atdgen 은 최소 유지보수만 받는다고 적어요. 같은 문서가 atdml 을 experimental 로 표시해요. 제안은 지금 `.atd` 들이 쓰는 atdgen 이에요.
7. introspection 은 끌 수 없고 깊이·alias 제한이 없어요. 지금은 막지 않아요. 여러 사람이 쓰기 전에 정해요.

## 출처

2026-12-06 확인.

- npm registry: `react-relay` 21.0.1, `preact` 11.3.0, `react` 19.3.1, `@preact/signals-react` 3.12.0, `@urql/preact` 5.0.0
- relay.dev: glossary(Relay Hooks, Node), graphql-server-specification, quick-start(compiler 설정), network-layer
- preactjs.com guide v11: hooks(`useTransition`), upgrade-guide
- `preactjs/signals` 의 react-transform README
- the-guild.dev GraphQL Code Generator: client preset 의 fragment masking, 지원 클라이언트 목록
- atd.readthedocs.io: atdgen reference(`null` 필드, `adapter.ocaml`), atdml
- GitHub API: `andreas/ocaml-graphql-server` 릴리스, `ahrefs/atd` 4.2.0
- 설치된 소스: `graphql` 0.14.0 의 `graphql_schema.ml`, `atdgen-runtime` 4.2.0 의 `json_adapter.ml`
- `masc.opam.locked` 의 `ppxlib` 0.38.0·`ppx_enumerate` v0.17.0, `opam install graphql_ppx --dry-run`
