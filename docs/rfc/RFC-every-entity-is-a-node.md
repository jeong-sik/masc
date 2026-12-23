---
rfc: "every-entity-is-a-node"
title: "Every Entity Is a Node"
status: Draft
created: 2026-12-21
updated: 2026-12-22
author: vincent
related:
  - "a-client-asks-by-name-and-the-shape-is-written-once"
---

# RFC every-entity-is-a-node: 남은 실체를 모두 `Node` 로 올린다

## 0. 요약

부모 RFC §3.7 의 서버 규칙 여섯 중 이 RFC 의 기준은 셋이다.

1. 제 id 로 혼자 다시 찾을 수 있는 것은 `Node` 다. 측정값·판정·집계는 아니다.
2. 같은 실체는 어느 길로 닿아도 같은 타입, 같은 `id` 다.
3. 다른 실체는 문자열 id 가 아니라 필드로 가리킨다. 문자열 id 필드는 남긴다.

부모 RFC §6 의 10번은 「`Node` 로 바꿀 실체의 목록과 순서」를 열어 두었다. 이 RFC 가 그 목록이다.
지금 `Node` 는 8개다. 남은 영역 셋(Board·콘텐츠, Patchbay·Lane·예약, Keeper·계정·런타임)을 쟀다.

- **Node 로 올린다**: 실체 28개(§3.3). 그중 Group 은 기존 Node `KeeperGroup` 과 합치는 것이다.
- **먼저 고친다**: 같은 실체가 길마다 다른 값이나 다른 타입으로 나오는 곳이 다섯이다(§3.2). 이대로 `Node` 를 붙이면 Relay store 에서 한 레코드가 다른 값으로 덮인다. 지금 고장이 보이는 것은 ①② 다. ③④⑤ 는 Node 로 올리는 층 4 에서 고친다(§3.2 표 아래).
- **공통 장치를 먼저 만든다**(§3.1). 지금 Node 권한은 루트 읽기와 따로 적은 줄이다. 다른 모듈은 `Node` 를 구현할 길이 없고, 모듈을 가로지르는 간선을 만들 길도 없다.
- **스키마는 더하고 옮기고 지우는 순서로 바꾼다**(§3.6). 옛 문서가 검증에 실패하거나 같은 이름을 다른 뜻으로 읽는 변경이 이 RFC 에 여럿 있다.
- **Keeper** 는 12-09 RFC(`keeper-is-a-node-in-the-graph`)가 정한 2단계를 #59551(12-15)이 `Node` 없이 다르게 구현했다. 그 RFC 의 남은 결정을 이 RFC 의 §3.5 로 옮기고 그 RFC 를 지운다.
- **Node 가 아니다**: 26개(§3.4). **먼저 정할 것**: 13개(§6).

## 1. 측정 (`5e43cab0f0c`, 2026-12-21)

| 본 것 | 값 | 출처 |
|---|---|---|
| `Node` 구현 | 8: Goal, GoalVerificationReviewRun, KeeperGroup, KeeperToolApproval, McpClient, Task, VerificationRun, WikiPage | `schema.graphql` |
| 객체 타입 / id 꼴 필드를 가진 `Node` 아닌 타입 | 953 / 216 | `schema.graphql` 를 스크립트로 셈. 셈법(어느 필드 이름을 id 로 보는가)에 따라 222 까지 나온다 |
| Node 하나를 더할 때 고치는 곳 | 다섯. `node_type` 생성자, `node_type_name`, 권한 줄 `("Node", 타입, gate)`, `node(id:)` 분기, `id: ID!` 필드와 interface | `lib/graphql_api.ml:224-231,264-287,1848,17667-17802` |
| Node 권한 줄을 읽는 곳 | `node(id:)` 와 Node 를 돌려주는 간선 9곳. 모두 `authorize_entry ~parent:"Node"` 다 | `lib/graphql_api.ml:3746,3856,4011,4068,4412,4439,4478,4567,6889,17679` |
| 권한 줄을 빠뜨리면 | 컴파일된다. 시험 둘이 잡는다. 하나는 Node 마다 줄이 있는지 본다. 다른 하나는 모든 Node 줄이 `CanReadState` 인지 본다 | `test/test_graphql_spec_validation.ml:560-566`, `test/test_graphql_api.ml:1099-1110` |
| `node(id:)` 의 역할 검사 | Node 줄이 거절하면 `Forbidden` 오류다. id 를 풀지 못하면 `null` 이다 | `lib/graphql_api.ml:17672-17682` |
| 칸이 둘인 id | KeeperGroup 하나. variant 꼬리표 `named:<이름>` 과 `ungrouped` 를 문자열 접두어로 자른다 | `lib/graphql_api.ml:289-302` |
| Node 타입을 만드는 곳 | Task·Goal 과 그 간선은 `graphql_api.ml` 의 entity graph `Schema.fix` 하나 안에서 만든다. Keeper roster 타입은 `Graphql_keepers.make_fields` 안에서, Board·Patchbay·공개 산출물·Gate·Lane Add-on 타입은 각 모듈의 `make_fields` 안에서 만든다. `make_fields` 는 루트 필드 목록만 돌려준다 | `lib/graphql_api.ml:3718,15449`, `lib/graphql_board.mli:19-21`, `lib/graphql_board.ml:287`, `lib/graphql_patchbay.ml:3463`, `lib/graphql_published_artifacts.ml:271`, `lib/graphql_gate.ml:1716` |
| 다른 모듈에 타입을 넘기는 선례 | `Graphql_sandboxes.make_fields ~tool_series_stat_typ` | `lib/graphql_api.ml:15462` |
| 모듈이 덧붙이는 읽기 검사 | Board 는 루트 권한 줄 뒤에 「활성 workspace 사람 멤버인가」와 board reader 를 더 본다 | `lib/graphql_api.ml:15402-15420` |
| 도메인 id 를 `id: String!` 로 이미 쓰는 타입 | 22개. Node 후보 다섯, Node 가 아닌 것 열, Patchbay mutation 결과 여섯, §6 의 4번을 기다리는 SetupIntegration 하나. 목록은 §3.6 | `schema.graphql` 을 스크립트로 셈 |
| Patchbay 화면의 Relay store | 따로 된 Environment 다. `getDataID: () => undefined` 라서 id 로 레코드를 합치지 않는다 | `dashboard/src/workspaces/lanes/patchbay-environment.ts:21-25` |
| Keeper 를 문자열로 가리키는 필드 | 필드 이름으로 115개. 12-09 Keeper RFC 측정 때는 15개 | `schema.graphql` 을 스크립트로 셈. 분류는 §3.5 |

## 2. 고장

1. **화면이 실체 하나를 다시 읽지 못한다.** 루트 필드는 영역의 목록이나 snapshot 을 준다. 글 하나, 패치 하나를 고친 뒤에도 그 영역을 통째로 다시 읽는다.
2. **같은 실체가 길마다 다르다.** 같은 id 에 다른 값이 오거나(§3.2 의 ①②③), 같은 실체가 다른 타입으로 온다(④⑤). Relay store 는 id 로 레코드를 합친다. 그래서 늦게 온 값이 먼저 온 값을 덮고, 두 타입은 끝내 이어지지 않는다. 지금 이 고장이 보이는 것은 ①② 다. ③ 은 id 로 합치지 않는 Patchbay Environment 안에서만 읽힌다. ④ 의 `KeeperGroup` 은 Keeper 선언에서만 생겨서 Patchbay 쪽 값과 어긋날 길이 없다. ⑤ 의 `LaneRun` 에는 `id` 가 없다. 그래서 셋은 Node 로 올릴 때 고장이 된다(§3.2 표 아래).
3. **문자열로 가리킨다.** Task 의 담당자, 승인 요청의 Keeper, 예약의 대상이 문자열이다. 화면은 그 이름으로 다른 읽기를 또 부른다.
4. **Node 권한이 루트 권한과 따로 논다.** Node 줄은 루트 필드 줄과 별개로 적는다. Board 처럼 모듈이 덧붙이는 검사는 Node 줄로 적을 수 없다. Board 글을 Node 로 올리면서 Node 줄만 적으면, 루트가 사람 멤버 검사로 막는 호출자가 `node(id:)` 로 글을 읽는다.
5. **Keeper roster 가 REST JSON 을 다시 읽는다.** GraphQL 이 REST 가 만든 JSON 을 파싱한다(`lib/graphql_keepers.ml:632-671`).
   - `name` 이 없거나 `""` 면 행을 조용히 버린다.
   - `status` 가 없으면 `"unbooted"`, `phase` 가 없으면 `"offline"`, `runtime_class` 가 없으면 `"keeper"` 로 채운다(`string_or`, `:357`). `""` 는 그대로 둔다.
   - 읽지 못한 행도 기본값(`severity "error"` 등, `:669-671`)으로 채운다.

   헌법 `strict_parse_no_default` 와 어긋난다.

## 3. 설계

### 3.1 공통 장치 (층 0)

스키마는 바뀌지 않는다. 기존 Node 8개가 서버가 낸 id 에 주는 답도 바뀌지 않는다. 다음 층들이 기댈 자리를 만든다.

**1. 전역 id 는 타입 있는 값에서 나온다.**

```ocaml
(* graphql_api.ml 과 각 모듈보다 아래의 모듈 하나 *)
type board = Post of string | Comment of string | Sub_board of string | …
type lane_addon = Ask of { declaration : string; ask : string } | Instance of string | …

type node_ref =
  | Goal of string
  | Task of Validation.Task_id.t
  | Keeper_group of Keeper_group_ref.t     (* Named of string | Ungrouped *)
  | Board of board
  | Lane_addon of lane_addon
  | …

type node_type = …                          (* 값이 없는 꼬리표. 지금 것을 넓힌다 *)
val type_of_ref : node_ref -> node_type
val encode : node_ref -> string
val decode : string -> node_ref option
```

- 영역마다 하위 합타입을 둔다. 각 Node 타입의 `load` 는 그 생성자의 값만 받는다. 그래서 어느 match 에도 `_ ->` 가 생기지 않는다.
- `node_type` 은 값이 없는 꼬리표다. 시험이 모든 Node 를 훑고, 타입 이름을 정하는 데 쓴다. `type_of_ref` 는 전체 함수라서 생성자를 더하면 컴파일러가 빠진 쪽을 알려 준다.
- 값의 타입: 이미 있는 id 타입은 그것을 쓴다. `Task_id` 는 둘인데(`lib/types/ids.mli:22`, `lib/core/validation.mli:43`), 입력을 검사하는 `Validation.Task_id` 를 쓴다. 다만 그 모듈은 `.mli` 와 구현의 문법이 다르고(`validation.mli:46-49`, `validation.ml:133-145`) 거절할 때마다 기록을 남긴다. 층 0 은 문법을 구현 쪽(점 거부, 128자)으로 맞춘다. 저장된 Task id 를 모두 이 문법으로 읽어 보고, 거절되는 id 가 있으면 문법을 그만큼 넓힌다. 서버가 이미 낸 id 는 모두 받아야 하기 때문이다. `decode` 는 기록을 남기지 않는 판을 부른다. id 타입이 없는 것은 `string` 으로 두고, 그 id 를 만드는 쪽의 문법 검사를 `decode` 가 다시 부른다. `Keeper_group_ref` 는 층 0 이 새로 만든다.
- 꼴: `<타입 이름>:<칸>` 을 base64(표준 알파벳, 패딩 있음)로 적는다. 칸이 하나면 값을 그대로 적는다. 칸이 여럿이면 칸마다 percent-encoding 을 하고 `/` 로 잇는다.
  - percent-encoding 은 RFC 3986 의 pchar 글자(unreserved, sub-delims, `:`, `@`)를 그대로 두고, 나머지는 대문자 hex 로 적는다. 칸 안의 `/` 는 `%2F`, `%` 는 `%25` 가 된다.
  - 그래서 declaration id 나 ask id 처럼 공백만 아니면 무엇이든 되는 값(`lib/lane_addon/lane_addon_config.ml:103-107`, `lib/lane_addon/lane_addon_asks.mli:21-23`)도 한 가지로만 읽힌다.
  - 칸이 하나인 id 를 그대로 적는 까닭은 기존 Node 의 id 를 바꾸지 않기 위해서다. Goal id 는 앞뒤 공백만 없으면 무엇이든 받는다(`lib/goal_id_rule/goal_id_rule.ml:8-13`). 그런 값에 encoding 을 하면 이미 나간 id 가 달라진다.
- `decode` 는 base64 를 풀고 칸 수와 각 칸의 문법을 확인한다. 칸이 하나인 타입은 첫 `:` 뒤 전부가 그 칸이다. `/` 로 나누지 않고 `%` 도 풀지 않는다. 그래서 Goal id `a/b` 도 그대로 받는다. 그다음 다시 `encode` 한 base64 문자열이 받은 문자열과 같을 때만 `Some` 이다. 그래서 한 실체의 전역 id 는 하나뿐이다.
  - 지금 `decode_global_id`(`:306`)는 남는 비트만 다른 꼴도 받는다. 예를 들어 `VGFzazphYh==` 를 `Task:ab` 로 푼다. 층 0 뒤에는 그런 id 가 `null` 이다. 서버가 낸 id 는 정규형이라, 클라이언트가 서버에서 받은 id 는 그대로 통한다.
- **KeeperGroup.** 뜻으로는 칸이 둘인 id(꼬리표와 이름)다(§1, §4). 다만 층 0 의 `Keeper_group_ref` 는 지금 문자열(`named:<이름>`, `ungrouped`)을 칸 하나로 그대로 적는다. 그래서 기존 id 가 바뀌지 않는다. `encode`·`decode` 는 이 생성자에서만 꼬리표 `named:` 를 붙이고 뗀다. 칸 규칙으로 옮기는 일은 ④ 가 두 타입을 합치며 id 를 바꿀 때 한다.
- 시험: 생성자마다 `decode (encode r) = Some r`. 모르는 타입 이름, 빈 칸, 칸 수가 틀린 id, 정규형이 아닌 base64 나 percent-encoding 은 `None` 이다.

**2. Node 권한은 그 실체를 주는 루트 읽기와 같다.**

- 각 Node 의 루트는 §3.3 의 「권한」 칸에 적은 루트 필드다.
- 검사는 두 단계다.
  - **타입 단위.** Node 타입마다 검사 함수 `authorize` 를 둔다. 그 타입의 루트 필드가 부르는 검사를 그대로 부른다. 그 검사는 권한 줄과, 루트가 덧붙이는 검사(Board 의 사람 멤버 검사 같은 것)다. 통과하면 읽기 맥락(Board 의 reader 같은 것)을 돌려준다. 맥락의 타입은 Node 타입마다 다르다. `authorize` 는 루트 검사가 사는 `graphql_api.ml` 이 만든다.
  - **실체 단위.** Node 타입의 `load` 가 읽기 맥락과 그 타입의 도메인 id 를 받아 닫힌 variant 를 돌려준다. `Found v`, `Hidden`(없거나 루트가 `null` 로 가리는 실체, Direct 글 같은 것), `Forbidden`(루트가 `Forbidden` 으로 답하는 실체, 못 읽는 Keeper 의 KeeperAsk 같은 것), `Failed`(저장소를 읽지 못함, `Goal_store` 의 unavailable 같은 것)다.
- `node(id:)` 는 `node_ref` 위 match 다. 영역 갈래 안에서 하위 ref 로 한 번 더 match 해 Node 타입 하나를 고르고, 그 타입의 `authorize`, `load`, `as_node` 를 차례로 부른다. 맥락은 한 갈래 안에서만 오가서, 타입마다 맥락이 달라도 된다. 두 match 모두 생성자를 다 적으니 `_ ->` 가 없다. `Hidden` 은 `null`, `Forbidden` 과 `Failed` 는 오류다.
- 간선은 가리키는 Node 타입의 `authorize` 를 부른다. 지금처럼 실체를 고르기 전에 한 번 부른다(`:3856`, `:4412` 등). 그다음 원소마다 `load` 를 부른다. 이 값은 Node 로 감싸지 않은 값이다. 다른 모듈의 간선은 3번의 record 로 `authorize` 와 `load` 를 받는다.
  - 하나를 가리키는 간선: `Hidden` 은 지금처럼 「없음」 멤버를 가진 non-null union 이면 그 멤버(`:3746`, `:4068`, `schema.graphql:2372-2376`), 아니면 `null` 이다. 타입 단위 거절, `Forbidden`, `Failed` 는 지금처럼 필드 오류다.
  - 목록 간선은 `Hidden` 과 `Forbidden` 인 원소를 뺀다. 루트 목록이 못 보는 원소를 빼는 것과 같다. 그래서 `[Task!]!` 같은 non-null 목록에서 `null` 이 위로 번지지 않는다. `Failed` 가 하나라도 있으면 필드 오류다. 읽지 못한 원소를 조용히 빼지 않는다.
  - connection 간선(`:4439`, `:4478`)은 거른 뒤에 페이지를 자른다. `first: n` 은 보이는 원소 n 개다. cursor 는 지금처럼 key 다(`slice_by_key`, `:4452`, `:4484`). `Failed` 는 목록 간선과 같이 필드 오류다.
- `("Node", …)` 줄 여덟을 지운다.
- `Query.node` 의 권한 줄(`CanReadState`, `graphql_api.ml:93`)은 루트가 받는 호출자를 먼저 거절한다. `keepers`(PAT 에서는 `Use_tool`)와 `providerAccounts`(`Owns_provider`)가 그렇다(`lib/auth_gate.ml:280-290,345`). 층 0 은 이 줄이 모든 로그인 호출자를 지나가게 바꾸고, 실제 검사는 타입 단위 검사에 맡긴다. 그 줄을 어떤 gate 로 적을지는 층 0 이 정한다.
- 시험 둘을 바꾼다. 「모든 Node 줄이 `CanReadState`」 시험은 지운다. 「Node 마다 줄이 있다」 시험은 「Node 마다 그 루트와 같은 답을 준다」 시험(4번)으로 바꾼다. 이 시험은 거절과 허용을 둘 다 본다.
- 기존 Node 8개의 루트 권한이 지금 Node 줄(`CanReadState`)과 다르면, 층 0 은 지금 답을 지키고 다른 곳을 표로 적는다. 바꾸는 일은 층 1 에서 하나에 PR 하나로 한다. 층 0 에서 다른 곳은 나오지 않았다(§5 표의 층 1 줄).
- **투영을 합친 Node.** 투영 여럿을 한 Node 로 합치면(§3.3 의 LaneAddonDeclaration, ScheduledAutomation, Preset, Runtime) 루트마다 권한이 다를 수 있다. 예를 들어 `laneAddons` 는 `CanReadState` 이고 `laneAddonDeclaration` 과 `sharedStorage` 는 `CanAdmin` 이다(`lib/graphql_api.ml:164,214,219`).
  - 그런 Node 의 루트는 가장 넓은 루트다. 그 검사를 통과하면 읽게 한다.
  - 두 루트의 검사가 서로를 포함하지 않으면(PAT 의 `Read_state` 와 `Use_tool` 처럼) 가장 넓은 루트가 없다. 그 Node 를 합치는 PR 이 루트를 먼저 하나로 정한다.
  - 좁은 루트만 주던 필드에는 그 루트의 검사를 필드 단위로 건다.
  - 필드 검사를 받는 필드는 nullable 이다. non-null 이면 거절이 위로 번져 목록 전체가 `null` 이 된다.

**3. 다른 모듈이 `Node` 를 구현하고, 모듈을 가로지르는 간선은 한 `Schema.fix` 안에서 만든다.**

- 간선 `Task.assignee → Keeper` 는 entity graph 의 Task 타입이 `Graphql_keepers` 의 Keeper 타입을 봐야 한다. `Group.keepers ↔ Keeper.group` 같은 양방향 간선은 두 타입이 서로를 봐야 한다. `KeeperAsk.keeper`(Gate), `PatchbayGroupMember` 의 Keeper(Patchbay)도 같다.
- graphql 0.14 의 `Schema.fix` 는 `recurse.obj ~fields:('a -> …)` 꼴이다(`graphql_intf.ml:228-238`). 상대 타입은 fix 가 다 만든 record(`'a`)에서, fields 를 만들 때 꺼낸다.
- 그래서 Node 타입을 가진 모듈은 타입을 만드는 함수를 내놓는다.
  - 이 함수는 `recurse`, `node_typ`, 자기 Node 타입의 `authorize`, 그리고 fix 결과 record 에서 상대 Node 의 record 를 꺼내는 접근 함수를 받는다. 상대의 읽기 맥락 타입은 타입 변수로 받는다. 그래서 모듈끼리 서로의 타입 이름을 부르지 않는다.
  - 이 함수는 Node 타입마다 `{ typ; as_node; authorize; load }` 를 돌려준다. `as_node` 는 이 함수 안에서 `Schema.add_type node_typ typ` 를 한 번 불러 만든다. `add_type` 은 부를 때마다 interface 목록에 덧붙기 때문이다(`graphql_schema.ml:647-653`, `graphql_api.ml:1844-1845`).
- `graphql_api.ml` 은 entity graph 의 `Schema.fix` 하나 안에서 이 함수들을 불러 모든 Node 타입을 함께 만든다. `node(id:)`, 간선, 루트 필드는 그 결과의 record 를 쓴다.
- `node_ref` 를 둔 모듈은 `graphql_api.ml` 과 각 모듈보다 아래에 있다. 하위 모듈은 상위 소비자의 타입을 참조하지 않는다. facade 는 새로 두지 않는다.
- 층 0 은 스키마를 바꾸지 않고 Keeper roster 타입을 이 꼴로 옮긴다. 층 2 의 간선 묶음 1 이 처음 쓴다.

**4. `node(id:)` 는 그 실체의 루트와 같은 꼴로 답한다.**

- 역할 검사에 걸리면 지금처럼 `Forbidden` 오류다.
- 실체 단위로 못 보는 경우는 루트가 답하는 꼴을 따른다. 루트가 「없음」으로 답하면 `null` 이다. Board 의 Direct 글이 그렇다(`lib/board/board_dispatch.ml:704-707`). 루트가 `Forbidden` 으로 답하면 `Forbidden` 이다. 못 읽는 Keeper 를 받은 `keeperAsks(keeper:)` 가 그렇다(`lib/graphql_gate.ml:1985-1988`).
- 시험: Node 마다 (a) 목록에서 받은 `id` 로 `node` 를 부르면 같은 필드 값이 온다. (b) §3.3 권한 칸의 루트가 거절하는 호출자에게 `node` 도 같은 꼴로 답한다.

### 3.2 먼저 고칠 것: 같은 실체가 길마다 다르다

| | 지금 | 고친 뒤 | 출처 |
|---|---|---|---|
| ① BoardPost | 단건 `boardPost` 는 `chainRoot = None`, `chainDepth = 0` 이다. 목록은 계산한 값을 준다 | 둘 다 같은 계산을 쓴다. 비싸면 그 두 필드만 따로 resolver 로 둔다 | `lib/graphql_board.ml:1210-1211,1429-1430` |
| ② PublishedArtifact | `PublishedArtifactSummary` 의 title·body 는 `revision:` 인자로 고른 판의 값이다. 같은 artifact id 가 인자마다 다른 값을 낸다 | `PublishedArtifact`(바뀌지 않는 것과 최신 판)와 `PublishedArtifactRevision`(판 하나)으로 나눈다 | `lib/graphql_published_artifacts.ml:228-234` |
| ③ Patch | 저장 안 된 패치가 저장본과 같은 `PatchbayPatch` 타입, 같은 id 다. `patchbayDraft`·`patchbayDock`·`patchbayReseat` query 의 결과와 `PatchbayTemplate.patch`(`schema.graphql:5663`)가 그렇다 | 저장본만 `PatchbayPatch` 다. 저장 안 된 모양은 `Node` 가 아닌 `PatchbayPatchDraft` 로 나눈다 | `lib/graphql_patchbay.ml:2773-2787`, `dashboard/src/workspaces/lanes/patchbay-model.ts:1537` |
| ④ Group | 같은 묶음이 `KeeperGroup`(Node)과 `PatchbayGroup` 으로 온다. `saveKeeperGroup` 은 `PatchbayGroup` 을 돌려준다 | 한 타입으로 합친다. 파일 없는 선언, `ungrouped`, 멤버 없는 파일을 모두 담는 id 규칙을 먼저 정한다 | `schema.graphql:2964,5397,7439-7441` |
| ⑤ 실행 | `LaneRun` 은 `runKind` 를 가진 객체 하나다. TASK·GOAL_VERIFICATION 실행이 `LaneRun` 으로 읽으면 `CanAdmin` 이고, `VerificationRun`·`GoalVerificationReviewRun` 으로 읽으면 `CanReadState` 다. 세 레지스트리의 `runId` 는 서로 겹칠 수 있다 | `LaneRun` 을 실행 종류별 union 으로 나눈다. TASK·GOAL_VERIFICATION 은 기존 Node 둘, EXACT_OUTPUT 은 새 `ExactLaneRun` 이다. `inputJson` 같은 원문은 관리자 필드로 남긴다 | `schema.graphql:4734`, `lib/graphql_api.ml:135-137,227,229`, `lib/retained_lane_runs.ml:52-55,288-300` |

**③④⑤ 는 층 4 에서 한다.** 셋 다 지금 사용자에게 보이는 고장이 없다. 그 실체를 Node 로 올리거나 Patchbay Environment 를 지울 때 고장이 된다. 그래서 그 일을 하는 층 4 에서 고친다(2026-12-22, `5a688d9a562`).

- **③ Patch.** 저장 안 된 패치가 저장본을 덮는 일은 아직 없다.
  - Dashboard 에서 Patchbay 패치를 읽는 문서는 모두 Patchbay Environment 에서 실행된다(`dashboard/src/workspaces/lanes/patchbay-relay.ts:1175,1232,1431,1441,1457`, `dashboard/src/workspaces/keepers/connector-patch-activity.ts:128`).
  - 이 Environment 는 id 로 레코드를 합치지 않는다(`dashboard/src/workspaces/lanes/patchbay-environment.ts:24`). TUI 는 Patchbay 패치를 GraphQL 로 읽지 않는다.
  - 순서: ③ 의 2단계(읽는 곳 옮기기)는 Environment 를 지우기 전에 병합한다. ③ 의 3단계는 `PatchbayPatch implements Node` 보다 늦지 않는다(§3.3 「③ 뒤」).
  - 층 4 에서 하면 `PatchbayRelayQuery` 의 templates 를 한 번만 옮긴다. 층 4 가 그 query 에서 `PatchbayPatch` 의 `id` 이름도 바꾸기 때문이다(§3.6).
- **④ Group.** 두 타입이 서로 다른 값을 보일 길이 아직 없다.
  - `KeeperGroup` 은 Keeper 선언에 적힌 소속으로만 생긴다(`lib/keeper/keeper_types_profile.ml:361`). 필드는 소속 이름과 멤버 목록뿐이다(`lib/graphql_api.ml:708-711`). Patchbay 에서 그룹을 만들거나 이름을 고쳐도 이 값은 그대로다. `setKeeperGroup`(`patchbay-relay.ts:650`)은 Keeper 선언의 소속을 바꾼다. 두 타입 모두 멤버를 선언에서 읽어서(`lib/graphql_patchbay.ml:2156`) 값이 같다.
  - 멤버가 있는 그룹은 지울 수 없다(`lib/graphql_patchbay.ml:3330-3331`). 그래서 지워지는 그룹은 처음부터 `KeeperGroup` 에 없다.
  - `saveKeeperGroup`·`deleteKeeperGroup` 은 Patchbay Environment 에서 실행된다(`patchbay-relay.ts:598,623`, `:1170-1177`). `KeeperGroup` 을 고르는 문서는 기본 Environment 의 `DashboardShellGroupsQuery` 하나다(`dashboard/src/api/dashboard-shell-groups.ts:10-23,51`). 이 문서는 그룹 이름과 멤버 이름을 읽는다. Relay 가 `id` 를 덧붙여 받지만 코드는 그것을 읽지 않는다.
  - 같은 snapshot 에서 나오는 셋째 투영 `DashboardShellGroup`(`lib/graphql_dashboard_shell.ml:921`)도 ④ 가 함께 다룬다.
  - 순서: ④ 는 Patchbay Environment 를 지우기 전에 끝낸다. 그룹과 패치의 `id` 가 기본 Environment 에서 겹칠 수 있어서다(`patchbay-environment.ts:7-13`). Keeper 목록 세 관측의 `group`(문자열, `schema.graphql:3895,3961` 등)에 Group 간선을 다는 일은 ④ 가 Group id 를 정한 뒤 층 4 에서 한다.
- **⑤ 실행.** 약한 권한으로 새는 값도, 레코드가 섞이는 길도 아직 없다.
  - TASK·GOAL_VERIFICATION 실행에서 `LaneRun` 이 내는 값은 `VerificationRun`·`GoalVerificationReviewRun` 필드의 사본이거나 그것으로 만든 값이다(`lib/retained_lane_runs.ml:212-262`). `laneRuns` 가 `CanAdmin` 이라 더 좁을 뿐이다.
  - `LaneRun` 에는 `id` 가 없어서 Relay 가 레코드를 합치지 않는다(`schema.graphql:4812-4828`).
  - 지금 만드는 `runId` 꼴은 서로 겹치지 않는다. TASK 는 `vrf-` 접두어(`lib/workspace/workspace_task_transitions.ml:282`), GOAL 은 UUID v7(`lib/goal_verification_agent.ml:386`), EXACT 는 `exact-board-attention-`·`exact-hitl-judge-`·`librarian-exact-`·`candle-appraisal-` 접두어다(`lib/candle_runtime/candle_appraisal_intent.ml:29`).
  - 다만 타입이 겹침을 막지는 않는다. 그래서 조회는 겹침 결과 `Lookup_ambiguous` 를 둔다(`lib/retained_lane_runs.ml:290,300`). 오늘 그 결과에 닿는 길은 없다. `node(id:)` 는 타입이 붙은 id 라 겹치지 않는다. `laneRun(runId:)` 의 겹침 결과는 남는다.
  - 순서: `ExactLaneRun` 을 Node 로 올리는 PR 보다 먼저 union 을 §3.6 세 단계로 나눈다.

### 3.3 Node 로 올릴 것

「범위」 칸은 도메인 id 가 어디서 하나뿐인지를 적는다. 범위가 작업공간보다 좁으면 전역 id 에 칸을 하나 더 둔다(§3.1 의 1). 「권한」 칸은 §3.1 의 2 에 따라 Node 가 검사를 가져올 루트 필드다.

**Board·콘텐츠**

| 실체 | 도메인 id (범위) | id 로 찾기 | 권한 | 비고 |
|---|---|---|---|---|
| BoardPost | `postId` (작업공간) | `read_post_for_evidence ~reader` (`board_dispatch.ml:713`). `get_post` 는 글 파일을 다 읽지 못했을 때도 「없음」으로 답한다 | `boardPost`. Direct·Internal 규칙(`board_access.ml:52-79`)을 함께 따른다 | ① 뒤 |
| BoardComment | `commentId` (작업공간) | `Board_dispatch.get_comment ~reader`. 댓글과 부모 글을 한 번에 읽고(`Board.read_comment_and_post`), reader 가 부모 글을 읽을 수 있을 때만 준다 | 부모 글의 `boardPost` 검사 | |
| BoardSubBoard | `subBoardId` (작업공간) | `list_sub_boards` 에서 id 로 고른다. `get_sub_board` (`board_dispatch.ml:1480`)는 slug 도 받아서, 한 하위 게시판을 두 id 로 부르게 된다 | `boardSubBoards` | |
| Attachment | `att_` + sha256 (작업공간, 내용 주소) | `get_meta` (`attachment_store.ml:1058`) | `boardPost` 검사를 먼저 하고, REST 와 같은 `Server_auth_context.may_read_attachment` 로 첨부마다 다시 묻는다 | Keeper 대화와 저장소를 같이 써서 이름은 `BoardAttachment` 가 아니라 `Attachment` 다. 글·댓글의 `attachments` 는 읽지 못한 첨부를 뺀 목록이다. 첨부마다 파일이 따로라서, 하나를 못 읽었다고 필드를 실패시키면 Board 페이지 전체가 오류가 된다. 빠진 첨부는 `attachmentIds` 에 남고, 그 까닭은 `node(id:)` 가 답한다 |
| PublishedArtifact | `artifactId` (작업공간) | `read_latest` (`published_artifact_store.ml`). `read` 는 판의 본문까지 읽어서, 본문을 못 읽으면 목록에는 있는 산출물이 Node 로는 실패한다 | `publishedArtifact` 와 사람 회원 검사 | ② 뒤 |
| Repository | `repositoryId` (작업공간) | `Repo_store.load_all` 이 읽은 목록에서 고른다. `find` 는 없는 id 와 읽지 못한 파일을 같은 오류로 답한다 | `repositories` | §3.6 |
| KeeperAsk | `askId` (Keeper 마다) | `rows_result` 가 읽은 Keeper 로그에서 고른다 (`keeper_ask_store.ml:193`) | `keeperAsks` 와 `reads_keeper` | 칸: Keeper 이름, ask id |
| LaneAddonAsk | 요청 id (declaration 마다) | `installation_questions` 가 읽은 declaration 전부의 로그에서 고른다 (`lane_addon_runtime.ml:6875`). 하나라도 깨지면 루트처럼 오류다 | `laneAddonAsks` | 칸: declaration id, ask id. KeeperAsk 와 저장소가 다른 별개 실체 |
| AsyncRequest | `requestId` (작업공간) | `load_record` (`keeper_msg_async_store.ml:356`) | 루트는 `CanAdmin`, 저장소 독자는 제출자만 허용한다. 하나를 고른다(§6 의 6번) | |

**Patchbay·Lane·예약·저장소**

| 실체 | 도메인 id (범위) | id 로 찾기 | 권한 | 비고 |
|---|---|---|---|---|
| PatchbayPatch | 패치 id (작업공간) | `load_patch_one` (`graphql_patchbay.ml:762`). 격리 판정은 디렉터리 전체를 읽은 뒤에 나온다 | `patchbay` | ③ 뒤. §3.6 |
| PatchbayTemplate | `templateId` (작업공간) | 목록을 훑는다 | `patchbay` | |
| Group | ④ 가 정하는 id | `read_one` (`keeper_group_config.ml:501`) | `patchbay` 와 `keeperGroups` 중 ④ 가 고른다 | ④ 뒤. 기존 Node `KeeperGroup` 과 합친 타입이다. 이름을 `KeeperGroup` 으로 남기면 `__typename` 이 바뀌지 않는다. 이름은 ④ 가 정한다. §3.6 |
| PatchbayCheckRun | UUIDv7 (작업공간) | `Record.find` (`keeper_check_run_record.ml:466`) | `patchbay` | §3.6 |
| ExactLaneRun | `runId` (exact 레지스트리 안에서 하나뿐) | 레지스트리 `get` (`exact_lane_run_registry.ml:1320`) | `laneRun` | ⑤ 가 만드는 타입. lane 마다 최근 2000개만 남아서 오래된 id 는 `null` 이다 |
| LaneAddonInstance | `instanceId` (작업공간, UUIDv7) | `snapshot ~instance_id` (`lane_addon_runtime.ml:3924`) | `laneAddons` 와 `can_read` | |
| LaneAddonDeclaration | installation id (작업공간) | 전체 scan (`lane_addon_config.ml:433`) | `laneAddons`. `laneAddonDeclaration`·`sharedStorage` 만 주던 필드는 `CanAdmin` 필드 검사 | 투영 셋(Summary, PatchbayAddonPort, SharedStorageAddon)을 한 타입으로. Document 는 Node 가 아니다(§3.4) |
| LaneAddonAction | `requestId` (instance 마다) | `action_status` (`lane_addon_runtime.ml:5294`) | `laneAddonActionStatus` | 칸: instance id, request id |
| ScheduledAutomation | `scheduleId` (작업공간) | `find_schedule` (`schedule_store.ml:1285`) | `scheduledAutomation`. 목록 루트와 다르면 필드 검사 | 투영 둘(ScheduleRequest, ScheduledAutomationDetail)을 한 타입으로 |
| Preset | 이름 (작업공간) | `load_detail` (`prompt_preset.ml:895`) | `preset`. 목록 루트와 다르면 필드 검사 | 투영 셋을 한 타입으로 |
| SharedStorageFolder | 이름 (작업공간) | `load` 에 이름을 위치 인자로 (`keeper_storage.ml:391`) | `sharedStorage` | |

**Keeper·계정·런타임**

| 실체 | 도메인 id (범위) | id 로 찾기 | 권한 | 비고 |
|---|---|---|---|---|
| Keeper | 이름 (작업공간) | `keepers(name:)` 길 | §3.5 | §3.5 |
| KeeperFork | `forkId` (Keeper 마다) | 없다. 저널을 id 로 읽는 함수를 새로 만든다 | `keeperForksFleet` 와 `reads_keeper` | 칸: Keeper 이름, fork id |
| ProviderAccount | 영구 id (설치) | `find` (`authz_provider_account_state.mli:48`) | `Owns_provider`. resolver 가 주인을 확인한다 | |
| GateConnector | `connectorId` (설치) | `Channel_gate_connector.find` (`channel_gate_connector.mli:357`) | `gateConnectors` | |
| WebPushSubscription | 서버가 만든 id | 목록을 훑는다 (`web_push_subscription_store.mli:21`) | 그 목록의 루트(`CanAdmin`) | §3.6 |
| PromptItem | `key` (프로세스 registry) | `resolve_prompt` (`prompt_registry.mli:133`) | `prompts` | |
| Runtime | `runtimeId` | id 로 `Runtime_instance.t` 를 찾은 뒤 `Runtime_resolved_view.runtime_of` (`runtime_resolved_view.mli:105`) | 층 5 가 투영마다 루트를 모아 §3.1 의 2 대로 하나를 고른다. 좁은 루트의 필드는 필드 검사 | 투영 타입 6개 이상. ProviderRuntime 과 같은 실체인지가 §6 의 3번 |
| RuntimeAccount | `scopeId` (설치). 자격 증명 범위의 digest 다. Setup 그룹, Runtime, 사용량 이력이 같은 값을 쓴다 | `Runtime_accounts_view.load` 에서 `scope_id` 로 찾는다 (`runtime_accounts_view.mli:22-23`, `runtime_quota_window.mli:194`) | `runtimeAccounts` (`CanAdmin`) | `label`(`account:N`)은 읽을 때마다 새로 매긴다. id 로 쓰지 않는다. ProviderAccount 와의 관계는 §6 의 11번 |

### 3.4 Node 가 아닌 것

| 타입 | 까닭 |
|---|---|
| BoardHearth | 글 수 집계 |
| PublishedArtifactRevision | artifact 의 판 하나. 주인 없이는 뜻이 없다 |
| ArtifactCheck | 판 하나에 대한 사람 확인. `id` 필드는 실은 artifact id 라서 `artifact` 필드로 바꾼다 |
| RepositoryPullsEntry | 저장소에 대한 PR 관측. `repository` 필드를 단다 |
| MergedActivityEntry | 다섯 저장소 위의 피드 투영 |
| EvidenceBoardPost, EvidenceTask, EvidenceFusionRun | 판정 안의 포인터. nullable `post`, `task` 필드를 단다 |
| PatchbayCable, PatchbayUtility, PatchbayWalk | 패치 문서의 한 줄. walk 는 실행 기록을 읽게 되면 다시 본다. `id: String!` 은 §3.6 대로 이름을 바꾼다 |
| KeeperAddonSubscription, SharedStorageGrant, SharedStorageAddonGrant | 관계 행. `keeper`, `declaration` 필드를 단다 |
| SharedStorageCandidate | Keeper 의 투영 |
| ScheduleWake | 예약이 가진 시도 기록. `attemptId` 가 없는 행이 있다 |
| SharedStoragePreset | 저장되지 않는 등록 후보 |
| PatchbayTemplateGroup | 템플릿 안의 그룹 모양. 저장된 그룹이 아니다 |
| GateConnectorNameMapping | 커넥터가 본 사람·채널·서버 이름 기록의 한 줄(`lib/keeper/keeper_connector_names.mli:1-5`, scope 는 `schema.graphql:1693-1697`). `gateConnectorNames` 결과 안에 남는다 |
| GateConnectorTarget | 커넥터 설정의 한 줄. 커넥터 없이는 뜻이 없다. `GateConnector.bindings` 아래 남는다 |
| PromptCaptureIndexBlock | 프롬프트 기록 하나 안의 블록 색인 |
| WorkspaceMemoryLedgerEntry | 작업공간 기억 판정 안의 주장·충돌 한 줄 |
| LaneAddonDeclarationDocument | 선언 파일 하나를 `sourcePath` 로 읽은 것이다. `installationId` 가 nullable 이라(`schema.graphql:4515`) id 없는 파일도 있다. id 가 있으면 `declaration` 간선을 단다 |
| KeeperCheckpointSummary | 요약값 |
| KeeperSandboxFound | Keeper 와 1:1. `Keeper` 의 하위 필드가 된다 |
| PersonalKeeper | 사람이 만든 Keeper 의 Authz 소유 기록이다. `keeperId` 는 주인마다 매기는 Authz id 다(`personal_keepers_view.mli:5-12`, `authz_keeper_state.mli:61`). 새 `Keeper.keeperId`(meta Uid)와 뜻이 다르다. 그래서 `Keeper` 와 합치지 않고 `keeper` 간선을 단다. 간선의 열쇠가 `engineName` 인지는 층 5 가 확인한다 |

### 3.5 Keeper

**12-09 RFC 에서 그대로 가져오는 결정**

- **id 는 이름이다**(`Keeper:<name>`). 모든 행에 이름이 있고, 다른 필드가 이름으로 가리킨다. Uid 는 선언만 있는 Keeper 에 없다.
  - 약점이 있다. 지우고 같은 이름으로 다시 만들면 같은 id 라서, Relay store 가 새 Keeper 를 옛 레코드에 합친다. 합친 레코드는 다시 읽을 때 응답 값으로 덮인다. 지운 Keeper 는 `node(id:)` 가 `null` 이다.
  - Uid 는 `keeperId: String` 필드다. 시작한 Keeper 에만 값이 있다. `McpClient.keeperId` 와 같은 값이라 화면이 두 레코드를 견줄 수 있다.
- **관측은 셋이다.** 시작함, 선언만 있음, 읽지 못함을 union 으로 가른다.
- **진행 중인 턴**은 `reads_keeper` 판정을 따로 받는다. 서버에서는 `Query.keeperTurns` 의 `KeeperTurnReady.turn` 과 `.waiting` 이다. `active_turn`, `waiting_summary` 는 Dashboard 와 TUI 가 목록 행에 붙여 부르는 이름이다.
  - 판정이 거절하면 `null` 이 아니라 읽기 실패 union 멤버로 답한다. `null` 은 「진행 중인 턴이 없다」는 뜻이라서, 가려진 것과 섞으면 안 된다.
  - 판정이 없으면 오류다.
- **필드를 고른 만큼만 읽는다.** 지금 서버에는 싼 행(`Roster_row`)과 상세 행(`Detail_row`)이 있고, `detailed` 인자가 행 전체의 모양을 정한다. GraphQL 에서는 고른 필드가 읽을 것을 정한다. 이렇게 하려면 부모 RFC §3.7 의 요청 단위 값 공유가 먼저 있어야 한다.
- **간선에서 빼는 필드.** `authorityActor`, `actor`, `agentName` 은 Keeper 가 아닐 수 있는 에이전트 이름이다. `PatchbayUnresolvedKeeper.keeperName` 은 풀리지 않은 이름을 담는 타입이다.
- **지우는 것.** `KeeperGroupsSnapshot.configuredKeeperNames` 와 `PatchbaySnapshot.configuredKeeperNames` 는 읽는 곳을 `keepers` 로 옮긴 뒤 지운다. Dashboard 가 목록과 턴을 손으로 맞추는 코드도 지운다.

**12-09 RFC 단계별 지금 (`5e43cab0f0c`)**

| 12-09 RFC | 지금 | 출처 |
|---|---|---|
| 0단계: `KeeperToolApproval.keeper` 를 `keeperName` 으로 | 안 됨 | `schema.graphql:3977` |
| 1단계: 타입 있는 행 레코드 하나에서 REST 와 GraphQL | 안 됨. GraphQL 이 REST JSON 을 다시 파싱하고 기본값으로 채운다(§2 의 5) | `lib/graphql_keepers.ml:340-430,632-671` |
| 2단계: `Keeper implements Node` | 다르게 함. 행 자체가 `union KeeperRosterRow`(Ready, Declared, Unreadable)이고 id 가 없다. 입구는 `keepers(fresh, limit, name, offset): KeeperRosterPage!` 다 | `schema.graphql:3814-3893,6534` |
| `chat_control_token` 은 옮기지 않음 | 반대로 함. `KeeperTurnReady.chatControlToken: String!` | `schema.graphql:4213`, `lib/graphql_keepers.ml:1072-1075` |
| 3단계: 간선 | 0개 | |
| 4단계: Dashboard | 일부만. Relay query 를 쓰지만 `fetchRelayQuery` 로 받아 손 디코더로 옮긴다. 목록과 턴을 맞추는 코드가 남았다 | `dashboard/src/workspaces/keepers/keepers-api.ts` |
| 5단계: TUI | 다르게 함. ATD 로 만든 GraphQL query 로 읽는다 | `lib/masc_tui/protocol/wire_fleet.ml` |
| 6단계: REST 지우기 | 안 됨. Linux 앱이 REST 를 읽는다 | `apps/linux/net/server_reads.ml:15` |

**바꾸는 것**

```graphql
type Keeper implements Node {
  id: ID!
  name: String!
  keeperId: String
  observation: KeeperRosterRow!
  activeTurn: KeeperTurnEntry    # 진행 중인 턴. reads_keeper 를 따로 받는다
}

type KeeperRosterPage {
  keepers: [KeeperRosterRow!]!   # 지금 필드. 읽는 곳을 옮긴 뒤 지운다
  members: [Keeper!]!            # 새 필드
  …
}
```

- `KeeperRosterRow` 의 세 멤버는 그대로 `observation` 이 된다. 목록과 `node(id:)` 가 같은 `Keeper` 레코드를 준다. 감싸는 타입을 두는 까닭은 §4 의 마지막 대안에 있다.
- `keepers` 를 제자리에서 `[Keeper!]!` 로 바꾸지 않는다. 이 필드를 고르던 옛 query 가 깨지기 때문이다. §3.6 의 순서를 따른다. TUI(`keepers_roster_graphql_query.ml`)와 Dashboard(`keepers-api.ts`, `pulse-data.ts`, `keeper-roster-names.ts`)는 새 필드 `members` 를 읽는다. 남은 일은 `keepers` 를 지우는 것이다.
- 행은 서버의 타입 있는 레코드에서 나온다. REST JSON 과 GraphQL 이 그 레코드를 읽는다. `roster_row_of_json` 은 지운다. 모르는 값은 기본값이 아니라 `KeeperRosterUnreadable` 이나 오류다.
- 권한은 `keepers` 와 같다(`CanBroadcast`). 진행 중인 턴은 위 결정대로 `reads_keeper` 를 따로 받는다.
  - `activeTurn` 은 `keeperTurns` 의 union 을 그대로 쓴다. 이 union 에 `KeeperTurnRefused` 멤버를 더한다. `keeperTurns` 는 거절된 Keeper 를 빼므로 이 멤버를 내지 않는다.
  - 나머지 두 멤버에는 `waitingErrors` 를 더한다. `waiting` 을 읽지 못한 까닭이다. `keeperTurns` 는 이 까닭을 목록 전체에 한 번 적지만, `activeTurn` 하나만 읽는 쪽은 그 목록을 보지 못한다.
  - 턴 census 는 한 요청의 페이지 하나나 `node(id:)` 하나가 많아야 한 번 읽는다. `activeTurn` 을 고르지 않으면 읽지 않고, 로스터 캐시에 두지 않는다. 요청 단위 값 공유(부모 RFC §3.7)가 생기면 그리로 옮긴다.
- `chatControlToken` 은 §6 의 1번이다.

**간선.** 문자열 115개는 두 갈래다.

- 다른 실체가 Keeper 를 가리키는 필드는 `Keeper` 간선이 된다.
- 결과가 어느 Keeper 것인지 적는 필드(`KeeperToolCalls.keeper` 같은 것)는, 그 결과를 `Keeper` 의 하위 필드로 옮길 때 사라진다.

**간선 이름.** `keeper` 라는 이름은 `Keeper` 객체를 뜻한다. 이름 문자열은 `…Name` 으로 끝난다.

- 문자열 필드가 이미 다른 이름이면(`McpClient.keeperName`, `Goal.linkedKeeperNames`) 간선을 더하기만 한다. PR 하나다.
- 문자열 필드가 간선의 이름을 차지하고 있으면 §3.6 의 세 단계다. 1 에서 같은 값의 `keeperName` 을 더하고, 2 에서 읽는 곳을 옮기고, 3 에서 `keeper` 를 간선으로 뒤집는다. 12-09 RFC 의 「먼저 `keeperName` 으로」를 모든 필드에 넓힌 것이다.
  - 예: `KeeperToolApproval.keeper`(`schema.graphql:3977`), `KeeperAsk.keeper`(`:2548`), `PatchbayCheckRun.keeper`, `PatchbayWalk.keeper`, `PresetAssignment.keeper`, `WorldMemoryWriter.keeper`, Task 상태 넷의 `assignee`(문자열은 `assigneeName`). 전체 목록은 아래 층 2 의 표다.
  - 복수형도 같다. `KeeperGroup.keepers: [String!]!` 같은 필드는 `keeperNames` 를 더한 뒤 `keepers: [Keeper!]!` 로 뒤집는다.
  - `KeeperMemoryHealth.keeper` 와 `KeeperMemoryHealth.keepers` 는 이미 Keeper 가 아닌 객체(`KeeperMemoryHealthRow`, `schema.graphql:3336-3337`)다. 층 2 의 표가 이 둘을 다른 이름으로 옮길지 정한다.

층 2 의 첫 PR 이 115개를 이 두 갈래와 「빼는 필드」로 나눈 표를 PR 본문에 적는다. 표에는 이름을 비워야 하는 필드인지도 적는다. 간선은 Dashboard 가 읽는 것부터 묶어서 단다.

1. Task 상태 넷의 `assignee`, `Goal.linkedKeeperNames`, `GoalActivityObserved.latestKeeperRef`
2. 그룹: `KeeperGroup.keepers`, `PatchbayGroupMember.name`, `GroupHasMembers.members`. 셋 다 Keeper 이름이고 선언만 있는 Keeper 도 든다(`graphql_patchbay.ml:2128-2156,2993-3016`). 12-09 RFC 열린 질문 5의 답이다. 이 묶음은 층 4 에서 ④ 와 함께 단다. 세 필드는 ④ 가 합치거나 함께 이름을 바꾸는 타입에 있어서, 층 2 에서 달면 같은 query 를 층 4 에서 다시 옮긴다(§3.2 표 아래).
3. 승인과 질문: `KeeperToolApproval.keeper`, `KeeperAsk.keeper`, `McpClient.keeperName`, DashboardGate 넷
4. 그 밖: Patchbay, Schedule, Candle, WorldMemory, Sandbox, Gate 커넥터, 저장소

하나를 가리키는 간선은 nullable 이다. 이름이 Keeper 가 아닐 수 있고(`assignee`), Keeper 가 지워졌을 수 있다. 목록 간선(`[Keeper!]!`)은 그런 이름을 뺀다. 이름 전부는 `keeperNames` 에 남는다.

### 3.6 스키마를 바꾸는 순서

옛 문서가 검증에 실패하거나, 같은 이름을 다른 뜻으로 읽게 되는 변경은 세 단계로 나눈다. 부모 RFC §3.7 의 「새 필드를 먼저 더하고 옛 필드를 지운다」와 같은 순서다.

1. **더한다.** 새 필드나 새 타입을 더한다. 옛 것은 그대로 둔다.
2. **옮긴다.** Dashboard 와 TUI 가 새 것을 읽는다. Dashboard 는 `relay:check` 와 `tsc` 가, TUI 는 ATD 대조 시험이 빠진 곳을 알려 준다.
3. **지우거나 뒤집는다.** 2 가 병합된 뒤에 연다.

3 은 늘 따로 연다. 1 과 2 는 읽는 곳이 적으면 PR 하나에 커밋 둘로 담는다. `Repository.id` 가 그렇다. 읽는 곳이 query 셋이다.

단계를 셋으로 나누는 까닭은 둘이다. 첫째, 부모 RFC §3.7 대로 TUI 는 `.atd` 대조 시험이 돌아야 빠진 곳을 안다. 둘째, `id` 처럼 생성 타입이 `string` 그대로인 채 뜻만 바뀌는 변경은 `relay:check` 도 못 잡는다. 그래서 2 에서 읽는 곳을 새 이름으로 다 옮기고, 3 을 열 때 옛 이름을 읽는 곳이 없음을 `rg` 로 확인한다. `keeper` 처럼 문자열이 객체로 바뀌는 변경은 `relay:check` 가 잡는다.

이 순서를 따르는 변경은 다음과 같다.

- **도메인 id 이름 바꾸기.** 아래 타입은 `id: String!` 을 도메인 id 로 쓴다.
  - Node 후보: Repository, PatchbayPatch, PatchbayGroup, PatchbayCheckRun, WebPushSubscription.
  - Node 가 아닌 것: PatchbayCable, PatchbayUtility, PatchbayWalk, PatchbayTemplateGroup(`schema.graphql:5684`), ArtifactCheck(값이 artifact id 라서 `artifact` 간선으로), GateConnectorNameMapping, GateConnectorTarget, PromptCaptureIndexBlock, SharedStoragePreset, WorkspaceMemoryLedgerEntry.
  - SetupIntegration 도 `id: String!` 을 도메인 id 로 쓴다. Node 로 올릴지는 §6 의 4번 답을 따르고, 그 답과 같은 층에서 바꾼다. PersonIntegration(`integrationId`, `schema.graphql:5831`)도 같은 답을 기다린다.
  - Patchbay mutation 결과: PatchAlreadyExists, DeletePatchSuccess, PatchNotFound, DeleteKeeperGroupSuccess, GroupHasMembers, KeeperGroupNotFound. 값은 패치나 그룹의 도메인 id 다.
  - 1 에서 `repositoryId`·`patchId`·`groupId` 같은 이름의 필드를 더한다.
  - 3 에서 Node 후보는 `id` 를 전역 id 로 바꾸고 `implements Node` 를 단다. 도메인 id 를 인자로 받는 mutation 과 REST 길마다, 옛 탭이 `id` 에서 읽어 보낼 base64 값을 모르는 id 로 거절하는지 시험한다. Repository 는 `/api/v1/git/status` 와 `/api/v1/ide/repository-activity` 가 `repo_id` 를 받는다. 나머지는 `id` 를 지운다.
  - 2 전에 열어 둔 탭은 3 뒤에 `id` 를 화면에 그리면 base64 를 보인다. 다시 읽으면 고쳐진다. 이 변경은 이것을 받아들인다.
- **`KeeperRosterPage.keepers`**(§3.5).
- **`keeper: String!` 을 간선으로 뒤집기**(§3.5 의 간선 이름).
- **타입을 나누거나 합치는 것.** ② 의 `PublishedArtifact`·`PublishedArtifactRevision`, ③ 의 `PatchbayPatchDraft`, ④ 의 Group(`saveKeeperGroup` 의 반환 타입), ⑤ 의 `LaneRun` union, §3.3 의 투영 합치기.

**Patchbay 화면의 store.** Patchbay 화면은 따로 된 Relay Environment 를 쓴다. `getDataID: () => undefined` 라서 id 로 레코드를 합치지 않는다(§1). 그래서 ③④ 를 고쳐도 Patchbay 화면에는 효과가 없다(§3.2 표 아래). 그 Environment 를 둔 까닭은 Patchbay 타입의 `id: String!` 이 패치끼리, 또 패치와 그룹 사이에 겹치는 것이다(`patchbay-environment.ts:7-13`). 기본 Environment 에는 `getDataID` 가 없어서 모든 타입을 `id` 로 합친다(`relay-environment.ts:357-360`). 그래서 위 목록의 Patchbay 타입 열셋이 모두 `id` 를 비우고, ③ 의 `PatchbayPatchDraft` 에도 `id` 를 두지 않은 뒤에 그 Environment 를 지운다.

이름을 바꾸는 PR 은 그 타입을 Node 로 올리는 층에 든다. Repository 는 층 3, WebPushSubscription 은 층 5 다. PatchbayGroup 과 그룹 결과 셋(④ 와 함께), 나머지 Patchbay 타입과 Patchbay Environment 는 층 4 다. ArtifactCheck 은 ② 와 함께 층 1 이다. Gate·Prompt·저장소·작업공간 기억의 다섯은 층 5 에서 함께 바꾼다.

## 4. 대안

- **Node 를 화면이 다시 읽는 실체에만 붙인다.** 일이 적다. 대신 어느 실체가 「다시 읽힐」지를 화면이 생길 때마다 다시 정한다. 부모 RFC 규칙 1 은 실체인지로 정한다.
- **전역 id 를 지금처럼 문자열 접두어로 만든다.** 장치를 새로 만들지 않는다. 대신 칸이 둘인 id 가 이 RFC 에서만 다섯 생긴다(KeeperAsk, LaneAddonAsk, LaneAddonAction, KeeperFork, Group). 각자 접두어를 자르게 되고, 칸 안에 구분 글자가 들어가는 id(LaneAddonAsk)는 두 가지로 읽힌다.
- **Node 권한 줄을 지금처럼 따로 적는다.** 장치가 적다. 대신 Board 처럼 모듈이 덧붙이는 검사를 적을 자리가 없다. 루트와 Node 가 서로 다른 답을 주게 된다.
- **Keeper 타입을 entity graph 로 옮긴다.** 모듈 사이 간선 문제가 Keeper 에서는 사라진다. 대신 `graphql_api.ml` 이 더 커지고, Gate·Patchbay 의 간선에서 같은 문제가 다시 생긴다.
- **같은 실체의 투영 타입을 그대로 두고 각각 Node 로 만든다.** 타입을 합치는 일이 없다. 대신 같은 id 가 두 `__typename` 으로 오고, Relay 는 둘을 한 레코드로 합치지 못한다. 규칙 2 와 어긋난다.
- **Keeper 의 union 멤버 셋이 각자 `Node` 를 구현한다.** 감싸는 타입이 없다. 대신 시작하지 않은 Keeper 가 시작하면 같은 id 의 `__typename` 이 바뀐다.

## 5. 단계와 확인

층 안의 PR 은 실체 하나나 고칠 것 하나다. 같은 함수를 함께 고치는 실체는 PR 하나에 담고, 커밋을 실체마다 나눈다. §3.6 의 PR 은 각각 하나로 센다. 앞 PR 의 코드가 있어야 하는 PR 은 앞 PR 이 병합된 뒤에 연다.

| 층 | 하는 일 | 먼저 | 확인 |
|---|---|---|---|
| 0 | `node_ref`·`node_type`·`type_of_ref`·`encode`·`decode`, `node(id:)` 의 `node_ref` 위 match(Node 줄 여덟 지우기, `Query.node` 권한 줄, 간선 9곳, 시험 둘 바꾸기), Node 타입마다 `authorize` 와 타입 만들기 함수(`{ typ; as_node; authorize; load }`), Keeper roster 타입을 entity graph `Schema.fix` 로 옮기기 | | `node_ref` 왕복 시험. 기존 Node 8개의 `node(id:)` 시험과 간선 시험이 그대로 통과한다. SDL 시험(`test/test_graphql_api.ml:108-112`)이 바이트로 같다. 루트 권한과 지금 Node 줄이 다른 곳의 표 |
| 1 | §3.2 의 ①②(③④⑤ 는 층 4). 층 0 에서 권한 차이는 나오지 않았다(`test_node_answers_like_its_root`). 하나에 PR 하나. 타입을 나누는 것은 §3.6 순서 | 0 | 고친 실체마다 두 길로 읽은 값이 같다 |
| 2 | Keeper: 행 레코드 → `Keeper` Node 와 `KeeperRosterPage` 의 새 필드 → 읽는 곳 옮기기 → 옛 `keepers` 지우기 → 간선 묶음 1·3·4(묶음 2 는 ④ 와 함께 층 4). 간선 이름을 비워야 하는 필드는 §3.6 의 세 단계 | 0 | REST 응답 JSON 이 옮기기 전과 바이트로 같다. 세 관측이 union 의 다른 멤버로 온다. 하나를 가리키는 간선은 지운 Keeper 가 `null`, 목록 간선은 그 Keeper 를 뺀다. 진행 중인 턴을 거절하면 실패 멤버, 판정이 없으면 오류 |
| 3 | Board·콘텐츠 9개, Repository 이름 바꾸기 | 0, 1 | Node 마다 §3.1 의 4 시험 |
| 4 | Patchbay·Lane·예약·저장소 11개(Group 은 ④ 로 `KeeperGroup` 과 합친다), Patchbay 타입의 `id` 이름 바꾸기(§3.6), §3.2 의 ③④⑤(§3.2 표 아래의 순서), §3.5 의 간선 묶음 2 와 Keeper 목록 세 관측의 `group` Group 간선(④ 와 함께), Patchbay Environment 지우기 | 0, 1, 2 | Node 마다 §3.1 의 4 시험. 합친 Node 와 합친 Group 은 필드 검사 시험과 §3.1 의 4 시험. ④ 는 같은 그룹을 `keeperGroups`·`patchbay`·`saveKeeperGroup` 으로 읽으면 같은 `__typename`·`id` 가 온다. 묶음 2 는 §3.5 의 간선 규칙(지운 Keeper 는 `null`, 목록은 뺀다). ⑤ 는 TASK·GOAL_VERIFICATION 실행을 옛 `LaneRun` 길과 union 길로 읽은 값이 같다. Patchbay 화면이 기본 Environment 에서 그룹·패치를 같은 레코드로 읽는다. SDL 시험: 저장 안 된 패치를 내는 필드(draft·dock·reseat·template)는 `id` 없는 `PatchbayPatchDraft` 만 낸다 |
| 5 | Keeper·계정·런타임의 나머지 7개, WebPushSubscription 과 §3.6 의 Node 가 아닌 다섯 이름 바꾸기(§6 의 4번이 「다르다」면 SetupIntegration 까지 여섯), PersonalKeeper 간선 | 2 | Node 마다 §3.1 의 4 시험 |
| 6 | §6 에서 정한 것 | 그 답 | |

Dashboard 가 새 Node 를 쓰는 일(refetchable fragment, 투영 타입 지우기)은 그 화면을 고치는 PR 이 한다. 이 RFC 의 층은 서버와 스키마, 그리고 §3.6 순서로 바뀌는 필드를 읽는 곳까지다.

## 6. 열린 질문

1. **`chatControlToken` 을 GraphQL 에 둘까.** 12-09 RFC 는 옮기지 않기로 했다. Relay store 에 들어가면 Keeper 레코드를 읽는 화면 코드가 모두 볼 수 있다는 이유였다. #59551 이 옮겼다. 받는 사람은 REST 와 같다(`reads_keeper`). 채팅 시작·중단을 mutation 으로 옮기면 서버가 안에서 쓰고 화면은 토큰을 들 필요가 없다.
2. **`keepers` 의 권한.** 목록은 `CanBroadcast` 세션에 소유와 상관없이 막힘 상세와 마지막 실패까지 준다. 턴은 `reads_keeper` 로 거른다. 12-09 RFC 의 열린 질문 1과 같다.
3. **ProviderRuntime 과 Runtime 은 같은 실체인가.** id 공간이 같은지 확인하지 못했다.
4. **PersonIntegration 과 SetupIntegration 은 같은 실체인가.** 같다면 한 타입으로 합친 뒤 Node 로 올린다. 다르면 둘 다 Node 가 아닌 것(§3.4)에 더한다. SetupIntegration 은 층 5 에서 다른 다섯과 같이 `id` 이름을 바꾼다. PersonIntegration 은 runtime.toml provider 를 사람에게 보이는 꼴로 옮긴 것이다(`lib/person_integrations_view.ml:107-111`). 그래서 `integrationId` 는 provider id 를 가리키는 값으로 그대로 둔다.
5. **턴의 id.** `KeeperFailedTurn` 의 `traceId`·`turnId` 는 nullable 이고 `KeeperTurnRecords` 는 `absoluteTurn` 을 쓴다. 턴은 실체지만 id 가 하나가 아니다.
6. **AsyncRequest 를 누가 읽나.** 루트는 관리자, 저장소는 제출자만 허용한다.
7. **FusionRun.** 실체지만 GraphQL 타입과 읽기 권한이 없다. `EvidenceFusionRun.runId`, `BoardPostOrigin.fusionRunId` 가 가리킨다.
8. **KeeperToolCall, 메모리 fact, Skill, LaneAddonPackage.** `executionId` 가 nullable 이다. fact 는 아홉 타입에 흩어져 있다. Skill 은 id 가 세 칸이다. Package 의 id 에는 호스트 절대 경로가 들어간다.
9. **DashboardGate 승인은 KeeperToolApproval 과 같은 승인인가.** `DashboardGatePendingApproval` 과 `DashboardGateResolvedApproval` 은 `approvalId` 를 쓴다. 출처는 `Rules_types.pending_approval` 과 결정 기록이다(`lib/graphql_dashboard_gate.ml:118-119,434`). `KeeperToolApproval` 은 `Keeper_tool_approval_registry.pending` 에서 온다(`lib/graphql_api.ml:7027-7093`). 같은 승인이면 §3.2 의 여섯째다. 지금 보이는 고장이면 층 1 에, 아니면 그 실체를 Node 로 올리는 층에 넣는다(§3.2 표 아래). `DashboardGateApprovalRule`(`ruleId`)을 Node 로 올릴지도 같이 정한다.
10. **재지 않은 실체.** `VerificationRequest`(`requestId`)와 `WorldMemoryClaim`(`claimId`, `revision`)은 id 로 찾는 함수와 권한을 재지 않았다.
11. **RuntimeAccount 와 ProviderAccount.** 사람의 API 키 범위에서는 `scopeId` 가 그 사람의 provider account 를 가리킨다(`runtime_quota_window.mli:194-200`). 같은 계정을 두 Node 가 다른 id 로 부르게 되는지 정한다.
12. **workspace 선행조건.** 목록 REST 는 `expected_workspace` 를 받아, 서버 workspace 가 바뀌었으면 409 로 답한다. GraphQL 의 `keepers` 가 이 조건을 어디에 싣는지(헤더, 인자) 정한다. 12-09 RFC 의 열린 질문 2다.
13. **ATD 의 `keeper_roster_row`.** Linux 앱이 이 행을 `detailed=false` 로 읽고, Kotlin·Swift 생성물도 있다. 이 앱들이 GraphQL 로 옮길지, ATD 정의를 `Keeper` 의 싼 필드와 맞춰 둘지 정한다. 정하지 않으면 싼 필드를 적는 곳이 둘이 된다. 12-09 RFC 의 열린 질문 3이다.

## 출처

2026-12-21, `5e43cab0f0c`. 세 영역은 읽기 전용 측정 에이전트 셋이 코드를 읽어 쟀다. 독립 리뷰가 두 번 인용을 대조했다. 설계를 바꾸는 주장은 직접 다시 읽었다.

- Node 장치: `lib/graphql_api.ml:224-325,1806-1838,3718,15402-15462,17667-17802` 와 간선 9곳
- 시험: `test/test_graphql_api.ml:1099-1110`, `test/test_graphql_spec_validation.ml:560-566`
- id 문법: `lib/lane_addon/lane_addon_config.ml:103-107`, `lib/lane_addon/lane_addon_asks.mli:21-23`
- 실행 조회: `lib/retained_lane_runs.ml:288-300`
- Patchbay store: `dashboard/src/workspaces/lanes/patchbay-environment.ts:21-25`
- §3.2 ①~⑤ 의 출처 줄, `lib/graphql_keepers.ml:357,632-671,1072-1075`
- §3.2 표 아래 ③④⑤ 문단: 2026-12-22, `5a688d9a562`. 읽기 전용 에이전트가 쟀고 직접 다시 읽었다. 줄은 그 문단에 적었다
- 지운 12-09 RFC: `git show 5e43cab0f0c:docs/rfc/RFC-keeper-is-a-node-in-the-graph.md` §3.1, §3.4, §3.5, §6

그 밖의 출처:

- 부모 RFC `docs/rfc/RFC-a-client-asks-by-name-and-the-shape-is-written-once.md` §3.6, §3.7, §6 의 10번
- `schema.graphql`, `lib/graphql_api.ml`, `lib/graphql_board.ml`, `lib/graphql_patchbay.ml`, `lib/graphql_published_artifacts.ml`, `lib/graphql_gate.ml`, `lib/graphql_dashboard_gate.ml`, `lib/graphql_lane_addons.ml`, `lib/graphql_keepers.ml`
- 각 표의 `.ml`·`.mli` 줄
