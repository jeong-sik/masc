---
rfc: "keeper-is-a-node-in-the-graph"
title: "Keeper Is a Node in the Graph"
status: Draft
created: 2026-12-09
updated: 2026-12-09
author: vincent
related: ["a-client-asks-by-name-and-the-shape-is-written-once"]
---

# RFC keeper-is-a-node-in-the-graph: Keeper 를 `Node` 로 스키마에 올린다

## 0. 요약

GraphQL 스키마에는 `Keeper` 타입이 없어요. Keeper 를 가리키는 필드 열다섯이 문자열이에요. 화면이 Keeper 의 상태를 보려면 REST 를 따로 읽어야 하고, 그 REST 는 둘이에요(목록과 턴). 두 응답이 같은 워크스페이스에서 왔는지는 클라이언트가 맞춰 봐요.

이 RFC 는 부모 RFC §6 의 10번 질문(`Node` 로 바꿀 실체의 목록) 중 Keeper 를 정해요.

- **id 는 Keeper 이름이에요.** `Keeper:<name>` 을 base64 로 감싸요. `Uid` 는 선언만 있는 Keeper 에 없어서 id 로 쓰지 않고, `keeperId` 필드로 내줘요(§3.1).
- **Keeper 는 세 가지로 관측돼요.** 시작한 Keeper, 선언만 있는 Keeper, meta 를 읽지 못한 Keeper 예요. 스키마에서는 union 으로 갈라요(§3.2).
- **필드는 지금 Dashboard 가 읽는 37개를 읽는 출처별로 묶어 옮겨요.** `chat_control_token` 은 옮기지 않아요(§3.2).
- **다른 실체가 가리키는 이름 옆에 nullable `Keeper` 를 더해요.** 이름 필드는 남겨요(§3.4).
- **읽기 권한은 지금 REST 가 요구하는 것을 그대로 옮겨요.** 판정은 `keeperToolApprovals` 가 쓰는 `reads_keeper` 를 재사용해요(§3.5).
- **서버에서 행을 타입 있는 레코드로 먼저 만들어요.** REST 응답과 GraphQL 이 그 레코드 하나에서 나와요(§3.6).

범위는 Keeper 의 목록과 상태예요. Keeper 의 기억, prompt, trace, 도구 호출을 읽는 `keepers/:name/...` 라우트는 이 RFC 밖이에요(§3.8).

## 1. 측정 (`88f10e8594c`, 2026-12-09)

| 본 것 | 값 | 출처 |
|---|---|---|
| 스키마의 객체 타입 / `Node` 구현 | 176 / 6 (Goal, GoalVerificationReviewRun, KeeperGroup, McpClient, Task, VerificationRun) | `schema.graphql` |
| `Keeper` 객체 타입 | 없음 | 같은 파일 |
| Keeper 를 문자열로 가리키는 필드 | 15. Keeper 이름 9, `Uid` 1(`McpClient.keeperId`), 담당자 이름 5(`assignee`. Keeper 가 아닐 수 있어요) | 같은 파일. `McpClient.keeperId` 는 `types_core.ml` 주석이 "stable keeper UUID" |
| Keeper 목록을 읽는 REST | 둘. `GET /api/v1/gate/keepers?detailed=true` 와 `GET /api/v1/keepers/turns` | `server_routes_http_routes_channel_gate.ml`, `server_routes_http_routes_keepers.ml` |
| 목록을 부르는 곳 | Dashboard 3(`keepers-api.ts`, `pulse-data.ts`, `tools-tab.ts`), TUI `store/cmd.ml`, Linux 앱 `apps/linux/net/server_reads.ml`. Linux 앱은 경로를 조각으로 나눠 써서 문자열 검색에 안 잡히고 `detailed=false` 로 읽어요 | 호출을 직접 읽었어요 |
| 턴을 부르는 곳 | Dashboard `keepers-api.ts`, TUI `store/cmd.ml` | 같은 방법 |
| 목록 행을 읽는 Dashboard 파일 | 13 | `KeeperRosterItem`·`decodeKeeperRoster`·`loadKeeperRosterSource` |
| Dashboard 가 읽는 행의 필드 | 37. 34개는 목록 응답에서, 3개(`chat_control_token`, `active_turn`, `waiting_summary`)는 턴 응답에서 와서 클라이언트가 합쳐요. 목록 디코더가 이 셋을 `null` 로 두어요 | `types.ts` 의 `KeeperRosterItem`, `keepers-api.ts` |
| 서버가 주고 Dashboard 가 버리는 필드 | 있어요. `Detail_row` 가 `meta`, `created_at`, `updated_at`, `runtime_class` 등을 더 줘요. 37개는 서버 필드의 전부가 아니고 Dashboard 가 붙인 이름이에요 | `keeper_tool_surface_ops.ml` |
| 서버의 행 종류 | 넷. 싼 행(`Roster_row`, 6개 필드: `name`, `status`, `phase`, `health`, `paused`, `runtime_path_rest`), 상세 행(`Detail_row`), 선언 행(`Keeper_declared_roster.to_json`. 시작한 적 없는 Keeper), 오류 행(`keeper_list_error_row_json`. meta 를 읽지 못한 Keeper) | `keeper_tool_surface_ops.ml`, `keeper_declared_roster.mli` |
| 선언 행이 나오는 때 | `detailed=true` 이거나 `name` 을 줄 때. 짧은 목록(`detailed=false`)에는 안 나와요 | `keeper_tool_surface.ml` |
| 서버에서 타입으로 적힌 행 | 선언 행(`Keeper_declared_roster.t`), ATD 의 싼 행과 오류 행(`keeper_chat_wire.atd` 의 `keeper_roster_row`, `keeper_roster_unreadable_row`. OCaml·Kotlin·Swift 로 생성돼요). 상세 행은 JSON 으로 바로 조립돼요 | |
| 목록 상한 | 200. 응답에 `total`, `limit`, `truncated` 가 있어요. 시험 주석이 129개 Keeper 작업공간이 50 으로 잘려 읽히는 예를 들어요(masc#29077) | `keeper_list_max_limit`, `keeper_tool_surface.ml`, `test_keeper_list_truncation.ml` |
| `meta.keeper_id` | `Keeper_id.Uid.t option`. 새 Keeper 를 만들 때 한 번 만들어요 | `keeper_meta_contract.mli`, `keeper_input_birth.mli` |

읽는 권한과 Keeper 를 거르는 규칙은 읽기마다 달라요. 코드를 읽어 본 결과예요. 세션별 실제 응답은 재지 않았어요. 2단계의 첫 시험이 재요.

| 읽기 | 권한과 거름 |
|---|---|
| `GET /api/v1/gate/keepers` | `channel_gate` 도구 권한이 있는 세션만 불러요. 이 도구의 필요 권한은 `CanBroadcast` 예요(`tool_catalog.ml`). 부르면 모든 Keeper 가 나오고 `can_read_keeper_private` 를 부르지 않아요. 소유자 정보를 행에 붙이고, candle 은 관리자 세션에서만 읽어요 |
| `GET /api/v1/keepers/turns` | 로그인한 읽기 세션이 불러요. 호출자 문맥이 있으면 `can_read_keeper_private` 가 아닌 Keeper 를 행에서 빼요. 문맥이 없으면 거르지 않아요 |
| `Query.keeperToolApprovals` (#58098 브랜치) | 같은 판정으로 빼요. 판정이 없으면 오류예요. 이 줄만 main 이 아니라 그 PR 브랜치(`853092e3f5d`) 기준이에요 |

## 2. 고장

1. **화면이 Keeper 의 상태를 스키마로 못 물어요.** Task 의 담당자, 승인 요청의 Keeper, 그룹의 구성원이 모두 문자열이에요. 문자열로 닿은 Keeper 의 상태는 REST 를 따로 읽어 와요. Relay store 에서 Task 와 Keeper 가 이어지지 않아요.
2. **같은 Keeper 를 두 번 읽고 클라이언트가 맞춰요.** 목록과 턴이 따로 나가서 서로 다른 워크스페이스에서 올 수 있어요. Dashboard 에 맞추는 코드가 있어요(`sameKeeperListingScope`, `displacedKeeperSource`, `withinKeeperInstance`). GraphQL resolver 가 요청 하나에서 워크스페이스 scope 를 한 번만 잡으면 이 어긋남이 한 요청 안에서는 생기지 않아요(§3.6).
3. **같은 Keeper 에 읽기마다 다른 권한이 있어요.** 목록은 `CanBroadcast` 가 있으면 전부 보이고, 턴은 로그인한 읽기 세션이 부르되 비공개 Keeper 를 빼요. 스키마의 필드 권한 표에는 이 차이가 적히지 않아요.
4. **모양을 여러 번 적어요.** 서버의 JSON 조립, Dashboard 의 `KeeperRosterItem` 과 디코더(`keepers-api.ts` 3,709줄), Pulse 의 `decodePulseKeepers`, tools 탭의 인라인 타입, TUI 의 `roster_row`, ATD 의 `keeper_roster_row` 예요. 상세 행에는 서버 타입이 없어서 필드를 바꿔도 컴파일러가 어느 쪽에도 알려 주지 않아요.

## 3. 제안

### 3.1 id 는 이름이고, `Uid` 는 필드예요

`id` 는 `encode_global_id Keeper_node name` 이에요. `node(id:)` 는 `keeper_list_body` 의 `name` 인자(한 Keeper 만 다시 읽는 길)로 풀어요. 이 길은 서버 목록 캐시를 타지 않아요.

| | 이름 | `Uid` |
|---|---|---|
| 모든 행에 있어요 | 예. Keeper 이름 문법은 `[a-z0-9._-]` 라서 `:` 이 들어가지 않아요 | 아니요. `option` 이고, 선언만 있는 Keeper 에는 런타임 기록이 없어서 없어요 |
| 다른 필드가 가리키는 키예요 | 예. 담당자, 승인, 그룹, 클라이언트(`McpClient.keeperName`)가 이름으로 가리켜요 | `McpClient.keeperId` 한 곳이에요 |
| 지우고 같은 이름으로 다시 만들면 | 같은 id 예요. store 가 새 Keeper 를 옛 레코드에 합쳐요 | 다른 id 예요 |

이름의 약점은 마지막 줄이에요. 합쳐진 레코드는 다시 읽을 때 응답의 값으로 덮여요. Keeper 를 지우면 `node(id:)` 가 `null` 을 줘요. 새 Keeper 가 옛 Keeper 의 저장소를 읽던 문제(#58100)는 서버 저장소의 일이고, 화면의 id 와는 상관없어요.

`Uid` 는 `Keeper.keeperId: String` 으로 내줘요. 스키마가 이미 `McpClient.keeperId` 로 같은 값을 내주고 있어서, 화면이 두 레코드가 같은 Keeper 인지 비교할 수 있어야 해요. 시작한 Keeper 에만 값이 있고 나머지는 `null` 이에요. 도메인 id 는 남긴다는 부모 RFC §3.7 의 3번과 같아요.

### 3.2 Keeper 는 세 가지로 관측돼요

서버의 행은 넷이에요(§1). 선언 행에는 `health`, `paused`, `runtime_path_rest` 가 없고, 오류 행에는 이름과 오류뿐이에요. 한 타입에 모두 nullable 로 담으면 "값이 없다"와 "읽지 못했다"가 섞여요. 부모 RFC §3.7 의 표대로 union 으로 갈라요.

```graphql
type Keeper implements Node {
  id: ID!
  name: String!
  keeperId: String
  ownership: KeeperOwnership!
  observation: KeeperObservation!
}

union KeeperObservation = KeeperRunning | KeeperDeclared | KeeperUnreadable
```

- `KeeperRunning`: 시작한 Keeper. 싼 행 여섯 중 `name` 을 뺀 다섯과 아래 묶음이 여기 있어요.
- `KeeperDeclared`: 시작한 적 없는 Keeper. 시작하려면 더 필요한 것(`requirements`)을 담아요.
- `KeeperUnreadable`: meta 를 읽지 못한 Keeper. 읽지 못한 이유(오류 행의 `effective_meta_error`)를 담아요.

`ownership` 은 핸들러가 이름으로 붙이는 값이라서 세 가지 모두에 있어요. `group` 이 선언 행과 오류 행에도 있는지는 구현 전에 읽어요.

Dashboard 가 읽는 37개를 읽는 출처로 나눴어요. 출처가 다르면 읽는 비용과 권한이 달라서 resolver 도 따로 둬요.

| 묶음 | Dashboard 필드 | 서버에서 오는 곳 | 개수 |
|---|---|---|---|
| Keeper 자체 | `name`, `ownership` | 모든 행. `ownership` 은 핸들러가 붙여요 | 2 |
| 싼 행 | `status`, `phase`, `health`, `paused`, `runtime_path_rest` | `Roster_row` 와 `Detail_row`. `Roster_row` 도 선언 파일과 저장된 meta 를 읽어요. receipt, turn pulse, blocker 읽기만 건너뛰어요 | 5 |
| 시작한 Keeper 의 정체와 표시 | `activation_mode`, `runtime_id`, `sandbox_profile`, `group`, `keepalive_running`, `portrait_equipment` | `Detail_row`. `portrait_equipment` 는 관리자가 아니어도 받아요 | 6 |
| 선언 | `declaration` | 선언 행 | 1 |
| 읽지 못함 | `directory_issue` | 오류 행 | 1 |
| 컨텍스트 | `context_ratio`, `context_tokens`, `context_max`, `context_provenance`, `estimated_context_ratio`, `context_unavailable_reason` | `Detail_row` | 6 |
| 막힘 | `runtime_blocker_summary`, `runtime_blocker_signature`, `runtime_blocker_class`, `operator_disposition`, `operator_disposition_reason`, `failing_since`, `next_action`, `runtime_lane_failures`, `last_failure` | `Detail_row`. `runtime_blocker_class` 는 목록 행이 쓰는 것으로 읽히지 않아요(디코더는 읽어요) | 9 |
| 턴 집계 | `turns_24h`, `turns_24h_breakdown` | `Detail_row` | 2 |
| 관리자 투영 | `candle_account_revision`, `candle_balance_milli` | candle. 관리자 세션에서만 읽어요 | 2 |
| 진행 중 | `active_turn`, `waiting_summary` | 턴 응답. Owner 메모리(프로세스 안) | 2 |
| 옮기지 않아요 | `chat_control_token` | 턴 응답. Owner 메모리 | 1 |

합이 37이에요. 묶음의 출처는 행을 만드는 코드를 읽어 가른 것이에요. Dashboard 이름과 서버 이름이 다른 필드가 있어서(예를 들어 `turns_24h` 는 서버 필드를 더해 만들어요), 2단계 앞에서 대응표를 읽어요. 서버가 주지만 화면이 읽지 않는 필드(`meta`, `created_at` 등)는 옮기지 않아요. 읽는 화면이 생기면 그때 더해요.

GraphQL 에서는 묶음마다 객체 하나로 모아요(예: `context: KeeperContext`, `blocker: KeeperBlocker`). 화면이 읽는 이름을 정하는 일은 구현 PR 의 몫이고, 이 RFC 는 묶음의 경계만 정해요.

`Roster_row` 와 `Detail_row` 의 차이는 GraphQL 에서 필드를 고르는 일로 풀려요. 싼 행 다섯만 고른 query 는 `Detail_row` 가 읽는 것을 읽지 않아요. 지금은 `detailed` 인자가 행 전체의 모양을 정해요. 이 필드 단위 읽기를 하려면 §3.6 의 요청 단위 값 공유가 먼저 있어야 해요. 짧은 목록(`detailed=false`)만 읽는 Linux 앱은 이 다섯과 이름만 고르는 query 가 돼요.

`chat_control_token` 은 옮기지 않아요. Owner 가 들고 있는 값이고 채팅 턴을 조종하는 권한이에요. Relay store 에 들어가면 Keeper 레코드를 읽는 모든 화면 코드가 그 값을 볼 수 있어요. 채팅 시작과 중단이 mutation 으로 옮겨지면 서버가 그 값을 안에서 쓰게 되어 화면이 들 이유가 없어져요. 그때까지 `GET /api/v1/keepers/turns` 가 토큰을 줘요(§5 의 6단계).

### 3.3 입구는 둘이에요

```graphql
type Query {
  keepers: KeeperRoster!
  keeper(name: String!): Keeper
}

type KeeperRoster {
  keepers: [Keeper!]!
  total: Int!
  truncated: Boolean!
}
```

`keepers` 는 지금 REST 의 `total`, `truncated` 를 그대로 실어요. 이름 순서로 200 에서 자르고 잘렸음을 알리는 지금 동작을 옮겨요(masc#29077). 선언만 있는 Keeper 는 지금 `detailed=true` 일 때만 목록에 나오는데, GraphQL 에는 `detailed` 인자가 없으므로 항상 나와요. connection 으로 바꿀지는 6장 4번이에요. `keeper(name:)` 는 주소에 이름이 있는 화면(Keeper 하나를 여는 곳)이 써요. 이름을 id 로 바꾸는 일은 서버가 하고, 클라이언트는 id 를 만들지 않아요.

### 3.4 다른 실체에서 Keeper 로 가는 길

이름 필드는 남기고 옆에 `Keeper` 를 더해요(부모 RFC §3.7 의 3번). 이름이 Keeper 가 아닐 수 있는 필드, 예를 들어 `assignee` 는 nullable 이에요.

| 지금 | 더하는 것 | 비고 |
|---|---|---|
| `Task` 상태 넷의 `assignee: String!` | `assigneeKeeper: Keeper` | Keeper 가 아닌 담당자는 `null` |
| `GoalLinkedTask.assignee` | 없음 | `GoalLinkedTask` 가 `Task` 로 바뀔 때 같이 풀려요(부모 RFC 규칙 2) |
| `Goal.linkedKeeperNames` | `linkedKeepers: [Keeper!]!` | |
| `GoalActivityObserved.latestKeeperRef` | `latestKeeper: Keeper` | 값이 Keeper 이름이에요(`graphql_api.ml` 이 `(시각, Keeper, turn)` 을 모아 정해요) |
| `KeeperGroup.keepers` | `members: [Keeper!]!` | 그룹 파일에 이름이 있어도 Keeper 가 없으면 `members` 에서 빠져요. 이름은 `keepers` 에 남아요 |
| `McpClient.keeperName` | `keeper: Keeper` | `keeperId`(Uid)는 도메인 id 로 남아요 |
| `KeeperToolApproval.keeper: String!` (#58098) | 이름을 `keeperName` 으로 바꾸고 `keeper: Keeper` | 같은 필드 이름에 두 타입이 못 있어요. #58098 이 병합되기 전에 바꾸는 쪽이 싸요(§5 의 0단계) |
| `KeeperGroupsSnapshot.configuredKeeperNames`, `PatchbaySnapshot.configuredKeeperNames` | 없음 | `Query.keepers` 가 생기면 읽는 곳을 옮기고 지워요 |

건드리지 않는 것이 있어요. `authorityActor`, `actor`, `agentName` 은 Keeper 가 아닐 수 있는 에이전트 이름이라서 그대로 둬요. `PatchbayUnresolvedKeeper.keeperName` 은 풀리지 않은 이름을 담는 타입이라서 이름이 맞아요. `GroupHasMembers.members` 와 `PatchbayGroupMember.name` 은 Keeper 이름으로 보이지만 resolver 를 끝까지 읽지 않았어요(6장 5번).

### 3.5 읽기 권한은 지금과 같게 옮겨요

옮기는 PR 이 사람이 보는 것을 바꾸지 않게 해요. 권한을 바꾸는 일은 따로 정해요(6장 1번).

- **`Keeper` 의 필드**는 지금 목록 REST 가 요구하는 `channel_gate` 도구 권한(`CanBroadcast`)을 `Graphql_api.field_permissions` 에 적어요. 이 표는 `(타입, 필드, 게이트)` 세 쌍이고 게이트는 역할 권한(`Holds`)이나 제공자 소유(`Owns_provider`)라서 Keeper 별 판정을 적을 칸이 없어요. 관리자 투영 두 필드는 관리자 세션만 읽어요.
- **진행 중 묶음**(`active_turn`, `waiting_summary`)은 `reads_keeper` 판정을 따로 받아요. `keeperToolApprovals` 가 쓰는 `?reads_keeper` 인자와 같아요. 판정이 거절하면 `null` 이 아니라 읽기 실패 union 멤버로 답해요. `null` 은 "진행 중인 턴이 없다"는 뜻이라서 가려진 것과 섞이면 안 돼요. 판정이 없으면 오류예요.
- 턴 REST 는 호출자 문맥이 없을 때 거르지 않는데, GraphQL 은 `reads_keeper` 가 없으면 오류라서 이 분기를 옮기지 않아요.

### 3.6 서버는 타입 있는 행 레코드를 먼저 만들어요

지금 상세 행은 `keeper_list_row_json_of_shape` 가 JSON 으로 바로 조립해요. GraphQL resolver 가 이 JSON 을 다시 읽으면 모양이 하나 더 생겨요. REST 를 지울 때까지 두 길이 같은 값을 내려면 한쪽이 다른 쪽을 읽거나, 둘 다 한 레코드에서 나와야 해요. 후자를 택해요.

- 레코드는 행 종류 셋(시작, 선언, 읽지 못함)의 variant 예요. 선언 행에는 `Keeper_declared_roster.t` 가, 싼 행과 오류 행에는 ATD 의 `keeper_roster_row`·`keeper_roster_unreadable_row` 가 이미 있어요. 새로 만드는 것은 상세 행이에요. 기존 타입을 쓸지 새 레코드로 모을지는 구현 때 정해요. ATD 정의는 Kotlin·Swift 생성물이 따라와서, 바꾸려면 그 앱들도 같이 봐야 해요(6장 3번).
- JSON 조립(`..._to_yojson`)과 GraphQL resolver 가 같은 레코드를 읽어요.
- 같은 요청 안에서 같은 Keeper 를 두 번 계산하지 않게 값을 요청 단위로 들어요(부모 RFC §3.7). 워크스페이스 scope 도 요청마다 한 번만 잡아요. 목록 캐시의 stamp 와 TTL(`gate_keepers_stamp`)은 `keepers` 필드가 `fresh` 가 아닐 때 그대로 써요.
- 이 단계에서 REST 응답은 바이트로 같아야 해요. 옮기기 전 main 에서 고정 입력(시작한 Keeper, 선언만 있는 Keeper, meta 를 못 읽는 Keeper)의 응답 JSON 을 떠서 시험으로 남기고, 옮긴 뒤 같은 입력이 같은 JSON 을 내는지 봐요. `test_keeper_list_truncation` 은 싼 행의 키 집합을 정확히 여섯으로 고정하고 상세 행과 값이 같은지도 봐요. 상세 행 전체를 고정하지는 않아서 그 부분은 새로 써요.

치르는 값이에요. 이 단계는 화면에 보이는 것이 없는데 `keeper_tool_surface_ops.ml`(1,611줄)의 조립부를 건드려요. 그래서 따로 PR 로 내요.

### 3.7 클라이언트가 지우는 것

옮긴 뒤 지울 수 있는 것이에요. 지울지는 5장의 단계에서 호출처가 0인지 보고 정해요.

- Dashboard: 목록과 턴을 맞추는 코드(`sameKeeperListingScope`, `displacedKeeperSource`, `withinKeeperInstance`), `KeeperRosterItem` 과 `decodeKeeperRoster`, Pulse 의 `decodePulseKeepers`, tools 탭의 인라인 타입.
- TUI: `wire_fleet.ml` 의 `decode_keepers_roster`, `decode_keepers_roster_extras`, `roster_row`.

### 3.8 이 RFC 밖이에요

`GET /api/v1/keepers/:name/...` 의 열두어 개 읽기(memory-facts, memory-journal, provider-input, raw-trace, tool-calls, tool-stats, turn-records 등)는 `Keeper` 의 하위 필드나 connection 이 될 거예요. 모양과 크기가 각각 달라서(기록은 끝없이 늘어나요) 하나씩 따로 정해요. 채팅 스트림(SSE)과 `asks` 도 따로예요.

## 4. 대안

- **id 를 `Uid` 로 해요.** 지우고 다시 만든 Keeper 를 화면이 구분할 수 있어요. 대신 선언만 있는 Keeper 에 id 가 없고, 이름으로 가리키는 필드(`assignee`, `linkedKeeperNames`, `McpClient.keeperName` 등 열네 곳)가 모두 이름에서 Uid 를 찾아야 해요. §3.1 의 표예요.
- **스키마에 `keepers: JSON` 하나를 둬요.** 서버 쪽 일이 가장 적어요. 모양을 클라이언트가 다시 적게 돼서 이 RFC 가 풀려는 문제가 그대로 남아요.
- **GraphQL resolver 가 `keeper_list_body` 의 JSON 을 읽어요.** 서버에 타입을 새로 만들지 않아도 돼요. 모양이 하나 더 생기고, REST 를 지운 뒤에도 JSON 중간 단계가 남아요.
- **`Keeper` 에 모든 필드를 nullable 로 두고 union 을 쓰지 않아요.** 스키마가 짧아요. 선언만 있는 Keeper 의 빈 `health` 와 meta 를 읽지 못한 Keeper 의 빈 `health` 가 같은 `null` 이 돼서 화면이 둘을 구분하지 못해요.
- **`keepers` 를 connection 으로 해요.** 200 에서 잘리는 뒤쪽을 페이지로 읽을 수 있어요. 지금 화면은 목록을 한 번에 읽어서(`rosterPath` 한 번) 쓸 곳이 없고, `edges`·`pageInfo` 와 cursor 규칙이 더해져요. 6장 4번이 정해요.

## 5. 단계와 확인

| 단계 | 하는 일 | 먼저 | 확인 |
|---|---|---|---|
| 0 | #58098 의 `KeeperToolApproval.keeper` 를 `keeperName` 으로 바꿔요(병합 전이면 그 PR 에서, 뒤면 한 PR 로) | | 스키마 시험, Relay 생성물 시험 |
| 1 | 서버에 행 레코드를 만들고 REST 가 그 레코드에서 JSON 을 만들게 해요(§3.6) | | 옮기기 전에 떠 둔 고정 입력의 REST 응답 JSON 이 옮긴 뒤에도 바이트로 같아요 |
| 2 | `Keeper implements Node`, `KeeperObservation`, `Query.keepers`, `Query.keeper(name:)`. 권한을 §3.5 대로 적어요. Dashboard 이름과 서버 이름의 대응표를 먼저 읽어요 | 1 | 세션별(Player·Worker·Admin)로 지금 REST 가 내는 필드와 같은 필드가 오는지 시험. 판정이 없을 때 오류 시험. 선언 행과 오류 행이 union 의 다른 멤버로 오는지 시험 |
| 3 | §3.4 의 간선을 더해요. 간선마다 가리킨 Keeper 를 읽을 수 없을 때를 시험해요 | 2 | 스키마 시험 |
| 4 | Dashboard 가 목록과 턴 읽기를 Relay 로 옮겨요. Keepers 탭, Pulse, tools 탭, lanes 모델이 읽어요. §3.7 의 맞추는 코드를 지워요 | 3 | 화면 실측과 vitest. 탭을 열 때 나가는 요청 수를 앞뒤로 재요 |
| 5 | TUI 가 목록을 `.atd` 읽기 타입으로 읽어요. `wire_fleet.ml` 의 디코더를 지워요 | 3 | TUI 대조 시험 |
| 6 | 호출처가 없어진 REST 를 지워요. 먼저 저장소 안의 나머지 호출처(Linux 앱, Android·Apple 앱의 ATD 읽기)를 확인하고, 경로를 조각으로 나눠 쓴 호출도 찾아요(`["api"; "v1"; "gate"; "keepers"]` 꼴). `GET /api/v1/gate/keepers` 는 `channel_gate` 도구 권한이 붙은 길이라서 저장소 밖 소비자가 있는지도 확인해요. `GET /api/v1/keepers/turns` 는 토큰 때문에 채팅 이전까지 남아요 | 4, 5 | 문자열과 조각 꼴 둘 다 `rg` 로 세어 0 |
| 7 | 더한 줄 수, 지운 줄 수, 남은 손 디코더, 탭을 열 때 나가는 요청 수를 재요 | 6 | |

1단계는 화면에 보이는 것이 없어서 병합 여부를 사람이 정해요. 4단계와 5단계는 서로 기다리지 않아요.

## 6. 열린 질문

1. **`Keeper` 의 입구 권한을 무엇으로 할까요.** 목록은 `CanBroadcast` 가 있어야 읽고, 턴은 로그인한 읽기 세션이 읽어요. 한 타입에 두 규칙이 있어요. Dashboard 가 두 읽기를 같이 부르는 화면이 많아서 실제로는 `CanBroadcast` 세션이 읽는 것으로 보이는데, 확인하지 않았어요. 이 RFC 는 지금 상태를 그대로 옮겨요(§3.5). 목록이 `CanBroadcast` 세션에게 소유와 상관없이 막힘 상세와 마지막 실패 원인까지 주는 것이 맞는지는 제품 결정이에요.
2. **워크스페이스 선행조건을 GraphQL 에서 어떻게 보낼까요.** 목록 REST 는 `expected_workspace` 를 받아 서버 워크스페이스가 바뀌었으면 409 로 답해요(둘 중 하나만 주면 400). GraphQL 읽기가 이 조건을 어디에 싣는지(헤더, 인자) 정해야 해요. 부모 RFC 는 계정과 workspace 가 바뀌면 환경을 새로 만든다고만 적어요.
3. **ATD 의 `keeper_roster_row` 를 어떻게 할까요.** Linux 앱이 이 여섯 필드 행을 `detailed=false` 로 읽고, Kotlin·Swift 생성물도 있어요. 이 앱들이 GraphQL 로 옮겨 갈지, ATD 정의를 `Keeper` 의 싼 행과 맞춰 둘지 정해야 해요. 정하지 않으면 싼 행 여섯 필드를 적는 곳이 GraphQL 과 ATD 둘이 돼요.
4. **`keepers` 를 connection 으로 바꿀까요.** 지금 REST 는 이름 순서로 200 에서 자르고 `truncated` 로 알려요. 잘린 줄 모르고 화면이 그리면 뒤쪽 Keeper 가 사라진 것처럼 보여요(masc#29077 가 이 문제로 `total` 과 `truncated` 를 더했어요). 이 RFC 는 `KeeperRoster` 에 같은 값을 실어 동작을 옮겨요. connection 은 뒤쪽을 페이지로 읽게 하지만 화면이 목록을 한 번에 그리는 한 쓸 곳이 없어요. 200 을 넘는 작업공간이 실제로 있는지는 재지 않았어요. 있으면 connection 으로 바꿔요.
5. **`GroupHasMembers.members` 와 `PatchbayGroupMember.name` 은 Keeper 이름인가요.** 이름으로 보이는데 resolver 를 끝까지 읽지 않았어요. 맞으면 §3.4 에 간선을 더해요.
6. **`chat_control_token` 은 채팅 이전 때 정해요.** mutation 이 서버 안에서 쓰게 하는 안이 하나예요. 다른 안은 토큰을 필드로 두는 것인데, §3.2 의 이유로 권하지 않아요.

## 출처

2026-12-09 확인. 아래는 `88f10e8594c` 의 이 저장소 코드예요. #58098 의 `keeperToolApprovals` 만 그 PR 브랜치예요. 이 문서의 주장은 별도의 읽기 전용 검토자가 코드와 대조했고, 틀린 곳과 빠진 곳을 이 판에 반영했어요.

- `schema.graphql`, `lib/graphql_api.ml`(`node_type`, `encode_global_id`, `field_permissions`)
- `lib/server/server_routes_http_routes_channel_gate.ml`(`handle_gate_keepers`, `with_keeper_ownership`, `keeper_list_max_limit`)
- `lib/server/server_routes_http_keeper_control.ml`(`handle_keeper_turns_list`)
- `lib/keeper/keeper_tool_surface.ml`(`keeper_list_body`), `lib/keeper/keeper_tool_surface_ops.ml`(`keeper_list_row_json_of_shape`, `keeper_list_error_row_json`), `lib/keeper/keeper_declared_roster.mli`
- `lib/keeper_chat_wire/keeper_chat_wire.atd`(`keeper_roster_row`, `keeper_roster_unreadable_row`)
- `lib/keeper_registry/keeper_id.mli`, `lib/keeper/keeper_meta_contract.mli`, `lib/keeper/keeper_input_birth.mli`, `lib/types/types_core.ml`
- `lib/tool/tool_catalog.ml`(`channel_gate`, `broadcast_tool`)
- `dashboard/src/workspaces/keepers/types.ts`, `keepers-api.ts`, `dashboard/src/workspaces/pulse/pulse-data.ts`
- `lib/masc_tui/protocol/wire_fleet.ml`, `lib/masc_tui/store/cmd.ml`, `apps/linux/net/server_reads.ml`
