---
rfc: "every-entity-is-a-node"
title: "Every Entity Is a Node"
status: Draft
created: 2026-12-21
updated: 2026-12-21
author: vincent
related:
  - "a-client-asks-by-name-and-the-shape-is-written-once"
---

# RFC every-entity-is-a-node: 남은 실체를 모두 `Node` 로 올린다

## 0. 요약

부모 RFC §3.7 은 그래프 규칙 셋을 정했다.

1. 제 id 로 혼자 다시 찾을 수 있는 것은 `Node` 다. 측정값·판정·집계는 아니다.
2. 같은 실체는 어느 길로 닿아도 같은 타입, 같은 `id` 다.
3. 다른 실체는 문자열 id 가 아니라 필드로 가리킨다. 문자열 id 필드는 남긴다.

부모 RFC §6 의 10번은 「`Node` 로 바꿀 실체의 목록과 순서」를 열어 두었다. 이 RFC 가 그 목록이다.
지금 `Node` 는 8개다. 남은 영역 셋(Board·콘텐츠, Patchbay·Lane·예약, Keeper·계정·런타임)을 쟀다.

- **Node 로 올린다**: 실체 28개(§3.3).
- **먼저 고친다**: 같은 실체가 길마다 다른 값이나 다른 타입으로 나오는 곳이 다섯이다(§3.2). 이대로 `Node` 를 붙이면 Relay store 에서 한 레코드가 다른 값으로 덮인다.
- **공통 장치를 먼저 만든다**(§3.1). 지금 Node 권한은 루트 읽기와 따로 적은 줄이다. 다른 모듈은 `Node` 를 구현할 길이 없다.
- **Keeper** 는 12-09 RFC(`keeper-is-a-node-in-the-graph`)가 정한 2단계를 #59551(12-15)이 `Node` 없이 다르게 구현했다. 그 RFC 의 남은 결정을 이 RFC 의 §3.5 로 옮기고 그 RFC 를 지운다.
- **Node 가 아니다**: 20개(§3.4). **먼저 정할 것**: 13개(§6).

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
| `node_typ` 를 볼 수 있는 곳 | `graphql_api.ml` 안뿐이다. Board, Patchbay, 공개 산출물, Gate, Lane Add-on 타입은 다른 모듈의 `make_fields` 안에서 만든다. `make_fields` 는 루트 필드 목록만 돌려준다 | `lib/graphql_board.mli:19-21`, `lib/graphql_board.ml:287`, `lib/graphql_patchbay.ml:3463`, `lib/graphql_published_artifacts.ml:271`, `lib/graphql_gate.ml:1716` |
| 모듈이 덧붙이는 읽기 검사 | Board 는 루트 권한 줄 뒤에 「활성 workspace 사람 멤버인가」와 board reader 를 더 본다 | `lib/graphql_api.ml:15402-15420` |
| 도메인 id 를 `id: String!` 로 이미 쓰는 타입 | Repository, PatchbayPatch, PatchbayGroup, PatchbayCheckRun, WebPushSubscription | `schema.graphql` |
| Keeper 를 문자열로 가리키는 필드 | 필드 이름으로 115개. 12-09 Keeper RFC 측정 때는 15개 | `schema.graphql` 을 스크립트로 셈. 분류는 §3.5 |

## 2. 고장

1. **화면이 실체 하나를 다시 읽지 못한다.** 루트 필드는 영역의 목록이나 snapshot 을 준다. 글 하나, 패치 하나를 고친 뒤에도 그 영역을 통째로 다시 읽는다.
2. **같은 실체가 길마다 다르다.** 같은 id 에 다른 값이 오거나(§3.2 의 ①②③), 같은 실체가 다른 타입으로 온다(④⑤). Relay store 는 id 로 레코드를 합친다. 그래서 늦게 온 값이 먼저 온 값을 덮고, 두 타입은 끝내 이어지지 않는다.
3. **문자열로 가리킨다.** Task 의 담당자, 승인 요청의 Keeper, 예약의 대상이 문자열이다. 화면은 그 이름으로 다른 읽기를 또 부른다.
4. **Node 권한이 루트 권한과 따로 논다.** Node 줄은 루트 필드 줄과 별개로 적는다. Board 처럼 모듈이 덧붙이는 검사는 Node 줄로 적을 수 없다. Board 글을 Node 로 올리면서 Node 줄만 적으면, 루트가 막는 호출자(Player, service)가 `node(id:)` 로 글을 읽는다.
5. **Keeper roster 가 REST JSON 을 다시 읽는다.** GraphQL 이 REST 가 만든 JSON 을 파싱한다(`lib/graphql_keepers.ml:632-652`).
   - `name` 이 없거나 `""` 면 행을 조용히 버린다.
   - `status` 가 없으면 `"unbooted"`, `phase` 가 없으면 `"offline"`, `runtime_class` 가 없으면 `"keeper"` 로 채운다(`string_or`, `:357`). `""` 는 그대로 둔다.
   - 읽지 못한 행도 기본값(`severity "error"` 등)으로 채운다.

   헌법 `strict_parse_no_default` 와 어긋난다.

## 3. 설계

### 3.1 공통 장치 (층 0)

스키마는 바뀌지 않는다. 기존 Node 8개의 답도 바뀌지 않는다. 다음 층들이 기댈 자리를 만든다.

**1. 전역 id 는 타입 있는 값에서 나온다.**

```ocaml
type node_type = Goal_node | Keeper_group_node | … | Board_post_node | …  (* 꼬리표. 지금 것을 넓힌다 *)

type node_ref =
  | Goal of string
  | Keeper_group of Keeper_group_ref.t     (* Named of string | Ungrouped *)
  | Keeper_ask of { keeper : string; ask : string }
  | Lane_addon_ask of { declaration : string; ask : string }
  | …

val type_of_ref : node_ref -> node_type
val encode : node_ref -> string
val decode : string -> node_ref option
```

- `node_type` 은 값이 없는 꼬리표다. 시험이 모든 Node 를 훑고, 타입 이름을 정하는 데 쓴다. `node_ref` 는 값을 든다. 둘을 잇는 `type_of_ref` 는 전체 함수라서 생성자를 더하면 컴파일러가 빠진 쪽을 알려 준다.
- 값의 타입: 이미 있는 id 타입은 그것을 쓴다. `Task_id` 는 둘이라(`lib/types/ids.mli:22`, `lib/core/validation.mli:43`) 층 0 이 하나를 고른다. id 타입이 없는 것은 `string` 으로 두고, 그 id 를 만드는 쪽의 문법 검사를 `decode` 가 다시 부른다. `Keeper_group_ref` 는 층 0 이 새로 만든다.
- 꼴: base64(`<타입 이름>:<칸>`) 다. 칸이 여럿이면 칸마다 percent-encoding 을 하고 `/` 로 잇는다. 칸 안의 `/` 는 `%2F` 가 된다. 그래서 declaration id 나 ask id 처럼 공백만 아니면 무엇이든 되는 값(`lib/lane_addon/lane_addon_config.ml:103-107`, `lib/lane_addon/lane_addon_asks.mli:21-23`)도 한 가지로만 읽힌다. Keeper 이름(`[a-z0-9._-]`)은 바뀌지 않는다.
- `decode` 는 칸 수가 맞고, 각 칸이 문법을 지키고, 다시 `encode` 한 값이 받은 문자열과 같을 때만 `Some` 이다. 그래서 한 실체의 전역 id 는 하나뿐이다.
- 시험: 생성자마다 `decode (encode r) = Some r`. 모르는 타입 이름, 빈 칸, 칸 수가 틀린 id, 정규형이 아닌 percent-encoding 은 `None` 이다.

**2. Node 권한은 그 실체를 주는 루트 읽기와 같다.**

- `node_authorize : live -> node_ref -> (unit, Gql_field_error.t) result` 를 `node_ref` 위 전체 함수로 둔다. 각 갈래는 그 실체를 주는 루트 필드가 부르는 검사를 그대로 부른다. 그 검사는 권한 줄과, 모듈이 덧붙이는 검사(Board 의 사람 멤버 검사 같은 것)다.
- `("Node", …)` 줄 여덟을 지운다. `node(id:)` 와 간선 9곳이 `node_authorize` 를 부른다.
- 시험 둘을 바꾼다. 「모든 Node 줄이 `CanReadState`」 시험은 지운다. 「Node 마다 줄이 있다」 시험은 「Node 마다 그 루트 읽기와 같은 답을 준다」 시험(4번)으로 바꾼다.
- 기존 Node 8개의 루트 권한이 지금 Node 줄(`CanReadState`)과 다르면, 층 0 은 지금 답을 지키고 다른 곳을 표로 적는다. 바꾸는 일은 층 1 에서 하나에 PR 하나로 한다.
- 투영 여럿을 한 Node 로 합치면(§3.3 의 LaneAddonDeclaration, ScheduledAutomation, Preset, Runtime) 루트마다 권한이 다를 수 있다. 예를 들어 `laneAddons` 는 `CanReadState` 이고 `laneAddonDeclaration` 과 `sharedStorage` 는 `CanAdmin` 이다(`lib/graphql_api.ml:164,214,218`). 그런 Node 는 가장 넓은 루트의 검사로 연다. 좁은 루트만 주던 필드에는 그 루트의 검사를 필드 단위로 건다.

**3. 다른 모듈이 `Node` 를 구현한다.**

- `graphql_api.ml` 은 `node_typ` 을 모듈의 `make_fields` 에 넘긴다.
- 모듈은 루트 필드와 함께 `resolve_node` 를 돌려준다. `resolve_node` 는 그 모듈의 `node_ref` 를 받아 `Schema.add_type node_typ X_typ` 로 감싼 값을 낸다. 모듈 타입 `X_typ` 은 그 모듈 안에서만 보이기 때문이다.
- `resolve_node` 는 그 모듈이 `make_fields` 로 받은 authorize 를 쓴다. 그래서 2번의 「루트 읽기와 같은 검사」가 모듈 안에서 저절로 맞는다.
- `node_ref` 는 `graphql_api.ml` 아래의 모듈에 둔다. 하위 모듈은 상위 소비자의 타입을 참조하지 않는다. facade 는 새로 두지 않는다.

**4. `node(id:)` 는 그 실체의 루트 단건 읽기와 같은 꼴로 답한다.**

- 역할 검사에 걸리면 지금처럼 `Forbidden` 오류다.
- 실체 단위로 못 보는 경우는 루트가 답하는 꼴을 따른다. 루트가 「없음」으로 답하면 `null` 이다. Board 의 Direct 글이 그렇다(`lib/board/board_dispatch.ml:704-707`). 루트가 `Forbidden` 으로 답하면 `Forbidden` 이다. 못 읽는 Keeper 를 받은 `keeperAsks(keeper:)` 가 그렇다(`lib/graphql_gate.ml:1985-1988`).
- 시험: Node 마다 (a) 목록에서 받은 `id` 로 `node` 를 부르면 같은 필드 값이 온다. (b) 루트가 거절하는 호출자에게 `node` 도 같은 꼴로 답한다.

### 3.2 먼저 고칠 것: 같은 실체가 길마다 다르다

| | 지금 | 고친 뒤 | 출처 |
|---|---|---|---|
| ① BoardPost | 단건 `boardPost` 는 `chainRoot = None`, `chainDepth = 0` 이다. 목록은 계산한 값을 준다 | 둘 다 같은 계산을 쓴다. 비싸면 그 두 필드만 따로 resolver 로 둔다 | `lib/graphql_board.ml:1210-1211,1429-1430` |
| ② PublishedArtifact | `PublishedArtifactSummary` 의 title·body 는 `revision:` 인자로 고른 판의 값이다. 같은 artifact id 가 인자마다 다른 값을 낸다 | `PublishedArtifact`(바뀌지 않는 것과 최신 판)와 `PublishedArtifactRevision`(판 하나)으로 나눈다 | `lib/graphql_published_artifacts.ml:228-234` |
| ③ Patch | 저장 안 된 draft, dock·reseat 결과, template 적용 결과가 저장본과 같은 `PatchbayPatch` 타입, 같은 id 다 | 저장본만 `PatchbayPatch` 다. 저장 안 된 모양은 `Node` 가 아닌 `PatchbayPatchDraft` 로 나눈다 | `lib/graphql_patchbay.ml:2773-2787`, `dashboard/src/workspaces/lanes/patchbay-model.ts:1537` |
| ④ Group | 같은 묶음이 `KeeperGroup`(Node)과 `PatchbayGroup` 으로 온다. `saveKeeperGroup` 은 `PatchbayGroup` 을 돌려준다 | 한 타입으로 합친다. 파일 없는 선언, `ungrouped`, 멤버 없는 파일을 모두 담는 id 규칙을 먼저 정한다 | `schema.graphql:2964,5397,7439-7441` |
| ⑤ 검증 실행 | TASK·GOAL_VERIFICATION 실행이 `LaneRun` 으로 읽으면 `CanAdmin` 이고, `VerificationRun`·`GoalVerificationReviewRun` 으로 읽으면 `CanReadState` 다 | `LaneRun` 에서 그 두 종류는 기존 Node 를 가리킨다. `inputJson` 같은 원문은 관리자 필드로 남긴다 | `lib/graphql_api.ml:135-137,227,229`, `lib/retained_lane_runs.ml:52-55` |

### 3.3 Node 로 올릴 것

「범위」 칸은 도메인 id 가 어디서 하나뿐인지를 적는다. 범위가 작업공간보다 좁으면 전역 id 에 칸을 하나 더 둔다(§3.1 의 1). 「권한」 칸은 §3.1 의 2 에 따라 Node 의 검사를 가져올 루트 필드다.

**Board·콘텐츠**

| 실체 | 도메인 id (범위) | id 로 찾기 | 권한 | 비고 |
|---|---|---|---|---|
| BoardPost | `postId` (작업공간) | `get_post ~reader` (`board_dispatch.ml:716`) | `boardPost`. Direct·Internal 규칙(`board_access.ml:52-79`)을 함께 따른다 | ① 뒤 |
| BoardComment | `commentId` (작업공간) | `Board.get_comment` (`board_comments.ml:374`). reader 를 검사하는 판이 없다 | 부모 글의 `boardPost` 검사 | 댓글 → 글 → 읽기 검사를 잇는 함수를 새로 만든다 |
| BoardSubBoard | `subBoardId` (작업공간) | `get_sub_board` (`board_dispatch.ml:1480`) | `boardSubBoards` | |
| Attachment | `att_` + sha256 (작업공간, 내용 주소) | `get_meta` (`attachment_store.ml:1058`) | 지금 REST 규칙(`server_routes_http_routes_attachments.ml:639-654`)을 옮긴다 | Keeper 대화와 저장소를 같이 써서 이름은 `BoardAttachment` 가 아니라 `Attachment` 다 |
| PublishedArtifact | `artifactId` (작업공간) | `read` (`published_artifact_store.ml:82`) | `publishedArtifact` | ② 뒤 |
| Repository | `id` (작업공간) | `find` (`repo_store.ml:356`) | `repositories` | §3.6 |
| KeeperAsk | `askId` (Keeper 마다) | `find_row` 가 Keeper 로그를 훑는다 (`keeper_ask_store.ml:271`) | `keeperAsks` 와 `reads_keeper` | 칸: Keeper 이름, ask id |
| LaneAddonAsk | 요청 id (declaration 마다) | `find` (`lane_addon_asks.ml:227`) | `laneAddonAsks` | 칸: declaration id, ask id. KeeperAsk 와 저장소가 다른 별개 실체 |
| AsyncRequest | `requestId` (작업공간) | `load_record` (`keeper_msg_async_store.ml:356`) | 루트는 `CanAdmin`, 저장소 독자는 제출자만 허용한다. 하나를 고른다(§6 의 6번) | |

**Patchbay·Lane·예약·저장소**

| 실체 | 도메인 id (범위) | id 로 찾기 | 권한 | 비고 |
|---|---|---|---|---|
| PatchbayPatch | 패치 id (작업공간) | `load_patch_one` (`graphql_patchbay.ml:762`). 격리 판정은 디렉터리 전체를 읽은 뒤에 나온다 | `patchbay` | ③ 뒤. §3.6 |
| PatchbayTemplate | `templateId` (작업공간) | 목록을 훑는다 | `patchbay` | |
| Group | ④ 가 정하는 id | `read_one` (`keeper_group_config.ml:501`) | `patchbay` 와 `keeperGroups` 중 ④ 가 고른다 | ④ 뒤. KeeperGroup 과 한 타입. §3.6 |
| PatchbayCheckRun | UUIDv7 (작업공간) | `Record.find` (`keeper_check_run_record.ml:466`) | `patchbay` | §3.6 |
| LaneRun (EXACT_OUTPUT) | `runId` (exact 레지스트리 하나 안에서 하나뿐) | 레지스트리 `get` (`exact_lane_run_registry.ml:1320`) | `laneRun` | ⑤ 뒤. lane 마다 최근 2000개만 남아서 오래된 id 는 `null` 이다 |
| LaneAddonInstance | `instanceId` (작업공간, UUIDv7) | `snapshot ~instance_id` (`lane_addon_runtime.ml:3924`) | `laneAddons` 와 `can_read` | |
| LaneAddonDeclaration | installation id (작업공간) | 전체 scan (`lane_addon_config.ml:433`) | `laneAddons`. `laneAddonDeclaration`·`sharedStorage` 만 주던 필드는 `CanAdmin` 필드 검사 | 투영 넷(Summary, Document, PatchbayAddonPort, SharedStorageAddon)을 한 타입으로 |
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
| Runtime | `runtimeId` | id 로 `Runtime_instance.t` 를 찾은 뒤 `Runtime_resolved_view.runtime_of` (`runtime_resolved_view.mli:105`) | 투영마다 루트가 다르면 필드 검사 | 투영 타입 6개 이상. ProviderRuntime 과 같은 실체인지가 §6 의 3번 |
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
| PatchbayCable, PatchbayUtility, PatchbayWalk | 패치 문서의 한 줄. walk 는 실행 기록을 읽게 되면 다시 본다 |
| KeeperAddonSubscription, SharedStorageGrant, SharedStorageAddonGrant | 관계 행. `keeper`, `declaration` 필드를 단다 |
| SharedStorageCandidate | Keeper 의 투영 |
| ScheduleWake | 예약이 가진 시도 기록. `attemptId` 가 없는 행이 있다 |
| SharedStoragePreset | 저장되지 않는 등록 후보 |
| KeeperCheckpointSummary | 요약값 |
| KeeperSandboxFound | Keeper 와 1:1. `Keeper` 의 하위 필드가 된다 |
| PersonalKeeper | 사람이 만든 Keeper 의 Authz 소유 기록이다. `keeperId` 는 주인 안의 Authz id 다(`personal_keepers_view.mli:5-12`, `authz_keeper_state.mli:61`). 새 `Keeper.keeperId`(meta Uid)와 뜻이 다르다. 그래서 `Keeper` 와 합치지 않고 `keeper` 간선을 단다. 간선의 열쇠가 `engineName` 인지는 층 5 가 확인한다 |

### 3.5 Keeper

**12-09 RFC 에서 그대로 가져오는 결정**

- **id 는 이름이다**(`Keeper:<name>`). 모든 행에 이름이 있고, 다른 필드가 이름으로 가리킨다. Uid 는 선언만 있는 Keeper 에 없다.
  - 약점이 있다. 지우고 같은 이름으로 다시 만들면 같은 id 라서, Relay store 가 새 Keeper 를 옛 레코드에 합친다. 합친 레코드는 다시 읽을 때 응답 값으로 덮인다. 지운 Keeper 는 `node(id:)` 가 `null` 이다.
  - Uid 는 `keeperId: String` 필드다. 시작한 Keeper 에만 값이 있다. `McpClient.keeperId` 와 같은 값이라 화면이 두 레코드를 견줄 수 있다.
- **관측은 셋이다.** 시작함, 선언만 있음, 읽지 못함을 union 으로 가른다.
- **진행 중인 턴**(`active_turn`, `waiting_summary`)은 `reads_keeper` 판정을 따로 받는다.
  - 판정이 거절하면 `null` 이 아니라 읽기 실패 union 멤버로 답한다. `null` 은 「진행 중인 턴이 없다」는 뜻이라서, 가려진 것과 섞으면 안 된다.
  - 판정이 없으면 오류다.
- **필드를 고른 만큼만 읽는다.** 지금 서버에는 싼 행(`Roster_row`)과 상세 행(`Detail_row`)이 있고, `detailed` 인자가 행 전체의 모양을 정한다. GraphQL 에서는 고른 필드가 읽을 것을 정한다. 이렇게 하려면 부모 RFC §3.6 의 요청 단위 값 공유가 먼저 있어야 한다.
- **간선에서 빼는 필드.** `authorityActor`, `actor`, `agentName` 은 Keeper 가 아닐 수 있는 에이전트 이름이다. `PatchbayUnresolvedKeeper.keeperName` 은 풀리지 않은 이름을 담는 타입이다.
- **지우는 것.** `KeeperGroupsSnapshot.configuredKeeperNames` 와 `PatchbaySnapshot.configuredKeeperNames` 는 읽는 곳을 `keepers` 로 옮긴 뒤 지운다. Dashboard 가 목록과 턴을 손으로 맞추는 코드도 지운다.

**12-09 RFC 단계별 지금 (`5e43cab0f0c`)**

| 12-09 RFC | 지금 | 출처 |
|---|---|---|
| 0단계: `KeeperToolApproval.keeper` 를 `keeperName` 으로 | 안 됨 | `schema.graphql:3977` |
| 1단계: 타입 있는 행 레코드 하나에서 REST 와 GraphQL | 안 됨. GraphQL 이 REST JSON 을 다시 파싱하고 기본값으로 채운다(§2 의 5) | `lib/graphql_keepers.ml:340-430,632-652` |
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
}

type KeeperRosterPage {
  keepers: [Keeper!]!   # 지금은 [KeeperRosterRow!]!
  …
}
```

- `KeeperRosterRow` 의 세 멤버는 그대로 `observation` 이 된다. 목록과 `node(id:)` 가 같은 `Keeper` 레코드를 준다. 감싸는 타입을 두는 까닭은 §4 의 마지막 대안에 있다.
- 행은 서버의 타입 있는 레코드에서 나온다. REST JSON 과 GraphQL 이 그 레코드를 읽는다. `roster_row_of_json` 은 지운다. 모르는 값은 기본값이 아니라 `KeeperRosterUnreadable` 이나 오류다.
- 권한은 `keepers` 와 같다(`CanBroadcast`). 진행 중인 턴은 위 결정대로 `reads_keeper` 를 따로 받는다.
- `chatControlToken` 은 §6 의 1번이다.

**간선.** 문자열 115개는 두 갈래다. 다른 실체가 Keeper 를 가리키는 필드는 `Keeper` 간선이 된다. Keeper 별 읽기 결과의 주어 키(`KeeperToolCalls.keeper` 같은 것)는 그 결과를 `Keeper` 의 하위 필드로 옮길 때 사라진다. 층 2 의 첫 PR 이 115개를 이 두 갈래와 「빼는 필드」로 나눈 표를 PR 본문에 적는다. 간선은 Dashboard 가 읽는 것부터 묶어서 단다.

1. Task 상태 넷의 `assignee`, `Goal.linkedKeeperNames`, `GoalActivityObserved.latestKeeperRef`
2. 그룹: `KeeperGroup.keepers`, `PatchbayGroupMember.name`, `GroupHasMembers.members`. 셋 다 Keeper 이름이고 선언만 있는 Keeper 도 든다(`graphql_patchbay.ml:2128-2156,2993-3016`). 12-09 RFC 열린 질문 5의 답이다
3. 승인과 질문: `KeeperToolApproval.keeper`(먼저 `keeperName` 으로), `KeeperAsk.keeper`, `McpClient.keeperName`, DashboardGate 넷
4. 그 밖: Patchbay, Schedule, Candle, WorldMemory, Sandbox, Gate 커넥터, 저장소

간선은 nullable 이다. 이름이 Keeper 가 아닐 수 있고(`assignee`), Keeper 가 지워졌을 수 있다.

### 3.6 도메인 id 필드 이름 바꾸기

Repository, PatchbayPatch, PatchbayGroup, PatchbayCheckRun, WebPushSubscription 은 `id: String!` 을 도메인 id 로 쓴다. `Node` 의 `id: ID!` 와 이름이 같아서 둘을 함께 둘 수 없다.

같은 이름 `id` 의 뜻이 바뀌면 옛 클라이언트는 검증 오류 없이 base64 를 도메인 id 로 쓴다. 그래서 타입마다 세 PR 로 나눈다. 부모 RFC §3.7 의 「새 필드를 먼저 더하고 옛 필드를 지운다」와 같은 순서다.

1. **더한다.** `repositoryId` 같은 이름으로 도메인 id 필드를 더한다. `id` 는 그대로 둔다.
2. **옮긴다.** Dashboard 와 TUI 가 도메인 id 를 새 필드에서 읽는다. Dashboard 는 `relay:check` 와 `tsc` 가, TUI 는 ATD 대조 시험이 빠진 곳을 알려 준다.
3. **뒤집는다.** `id` 를 전역 id 로 바꾸고 `implements Node` 를 단다.
   - 이 PR 은 2 가 운영에 깔린 뒤에 연다.
   - 그 id 를 인자로 받는 mutation 마다, 옛 탭이 보낼 base64 값을 모르는 id 로 거절하는지 시험한다.

이름을 바꾸는 PR 은 그 타입을 Node 로 올리는 층에 든다. Repository 는 층 3, PatchbayPatch·PatchbayGroup·PatchbayCheckRun 은 층 4, WebPushSubscription 은 층 5 다.

## 4. 대안

- **Node 를 화면이 다시 읽는 실체에만 붙인다.** 일이 적다. 대신 어느 실체가 「다시 읽힐」지를 화면이 생길 때마다 다시 정한다. 부모 RFC 규칙 1 은 실체인지로 정한다.
- **전역 id 를 지금처럼 문자열 접두어로 만든다.** 장치를 새로 만들지 않는다. 대신 칸이 둘인 id 가 이 RFC 에서만 다섯 생긴다(KeeperAsk, LaneAddonAsk, LaneAddonAction, KeeperFork, Group). 각자 접두어를 자르게 되고, 칸 안에 구분 글자가 들어가는 id(LaneAddonAsk)는 두 가지로 읽힌다.
- **Node 권한 줄을 지금처럼 따로 적는다.** 장치가 적다. 대신 Board 처럼 모듈이 덧붙이는 검사를 적을 자리가 없다. 루트와 Node 가 서로 다른 답을 주게 된다.
- **같은 실체의 투영 타입을 그대로 두고 각각 Node 로 만든다.** 타입을 합치는 일이 없다. 대신 같은 id 가 두 `__typename` 으로 오고, Relay 는 둘을 한 레코드로 합치지 못한다. 규칙 2 와 어긋난다.
- **Keeper 의 union 멤버 셋이 각자 `Node` 를 구현한다.** 감싸는 타입이 없다. 대신 시작하지 않은 Keeper 가 시작하면 같은 id 의 `__typename` 이 바뀐다.

## 5. 단계와 확인

각 층은 Native Stack 하나다. 층 안의 PR 은 실체 하나나 고칠 것 하나다.

| 층 | 하는 일 | 먼저 | 확인 |
|---|---|---|---|
| 0 | `node_type`·`node_ref`·`type_of_ref`·`encode`·`decode`, `node_authorize`(Node 줄 여덟 지우기, 간선 9곳, 시험 둘 바꾸기), 모듈의 `resolve_node`, KeeperGroup id 를 `node_ref` 로 옮기기 | | `node_ref` 왕복 시험. 기존 Node 8개의 `node(id:)` 시험과 간선 시험이 그대로 통과한다. 루트 권한과 지금 Node 줄이 다른 곳의 표 |
| 1 | §3.2 의 ①~⑤, 층 0 표에서 나온 권한 차이. 하나에 PR 하나 | 0 | 고친 실체마다 두 길로 읽은 값이 같다 |
| 2 | Keeper: 행 레코드 → `Keeper` Node 와 `KeeperRosterPage.keepers` → `KeeperToolApproval.keeperName` → 간선 묶음 1~4 | 0 | REST 응답 JSON 이 옮기기 전과 바이트로 같다. 세 관측이 union 의 다른 멤버로 온다. 간선마다 지운 Keeper 는 `null`. 진행 중인 턴을 거절하면 실패 멤버, 판정이 없으면 오류 |
| 3 | Board·콘텐츠 9개, Repository 이름 바꾸기 | 0, 1 | Node 마다 §3.1 의 4 시험 |
| 4 | Patchbay·Lane·예약·저장소 11개, PatchbayPatch·PatchbayGroup·PatchbayCheckRun 이름 바꾸기 | 0, 1 | Node 마다 §3.1 의 4 시험. 합친 Node 는 필드 검사 시험 |
| 5 | Keeper·계정·런타임의 나머지 7개, WebPushSubscription 이름 바꾸기, PersonalKeeper 간선 | 2 | Node 마다 §3.1 의 4 시험 |
| 6 | §6 에서 정한 것 | 그 답 | |

Dashboard 가 새 Node 를 쓰는 일(refetchable fragment, 투영 타입 지우기)은 그 화면을 고치는 PR 이 한다. 이 RFC 의 층은 서버와 스키마, 그리고 이름이 바뀌는 필드를 읽는 곳까지다.

## 6. 열린 질문

1. **`chatControlToken` 을 GraphQL 에 둘까.** 12-09 RFC 는 옮기지 않기로 했다. Relay store 에 들어가면 Keeper 레코드를 읽는 화면 코드가 모두 볼 수 있다는 이유였다. #59551 이 옮겼다. 받는 사람은 REST 와 같다(`reads_keeper`). 채팅 시작·중단을 mutation 으로 옮기면 서버가 안에서 쓰고 화면은 토큰을 들 필요가 없다.
2. **`keepers` 의 권한.** 목록은 `CanBroadcast` 세션에 소유와 상관없이 막힘 상세와 마지막 실패까지 준다. 턴은 `reads_keeper` 로 거른다. 12-09 RFC 의 열린 질문 1과 같다.
3. **ProviderRuntime 과 Runtime 은 같은 실체인가.** id 공간이 같은지 확인하지 못했다.
4. **PersonIntegration 과 SetupIntegration 은 같은 실체인가.** 같다면 한 타입으로 합친 뒤 Node 로 올린다.
5. **턴의 id.** `KeeperFailedTurn` 의 `traceId`·`turnId` 는 nullable 이고 `KeeperTurnRecords` 는 `absoluteTurn` 을 쓴다. 턴은 실체지만 id 가 하나가 아니다.
6. **AsyncRequest 를 누가 읽나.** 루트는 관리자, 저장소는 제출자만 허용한다.
7. **FusionRun.** 실체지만 GraphQL 타입과 읽기 권한이 없다. `EvidenceFusionRun.runId`, `BoardPostOrigin.fusionRunId` 가 가리킨다.
8. **KeeperToolCall, 메모리 fact, Skill, LaneAddonPackage.** `executionId` 가 nullable 이다. fact 는 아홉 타입에 흩어져 있다. Skill 은 id 가 세 칸이다. Package 의 id 에는 호스트 절대 경로가 들어간다.
9. **DashboardGate 승인은 KeeperToolApproval 과 같은 승인인가.** `DashboardGatePendingApproval` 과 `DashboardGateResolvedApproval` 은 `approvalId` 를 쓴다. 출처는 `Rules_types.pending_approval` 과 결정 기록이다(`lib/graphql_dashboard_gate.ml:118-119,434`). `KeeperToolApproval` 은 `Keeper_tool_approval_registry.pending` 에서 온다(`lib/graphql_api.ml:7027-7093`). 같은 승인이면 §3.2 의 여섯째로 층 1 에 넣는다. `DashboardGateApprovalRule`(`ruleId`)을 Node 로 올릴지도 같이 정한다.
10. **재지 않은 실체.** `VerificationRequest`(`requestId`)와 `WorldMemoryClaim`(`claimId`, `revision`)은 id 로 찾는 함수와 권한을 재지 않았다.
11. **RuntimeAccount 와 ProviderAccount.** 사람의 API 키 범위에서는 `scopeId` 가 그 사람의 provider account 를 가리킨다(`runtime_quota_window.mli:194-200`). 같은 계정을 두 Node 가 다른 id 로 부르게 되는지 정한다.
12. **workspace 선행조건.** 목록 REST 는 `expected_workspace` 를 받아, 서버 workspace 가 바뀌었으면 409 로 답한다. GraphQL 의 `keepers` 가 이 조건을 어디에 싣는지(헤더, 인자) 정한다. 12-09 RFC 의 열린 질문 2다.
13. **ATD 의 `keeper_roster_row`.** Linux 앱이 이 행을 `detailed=false` 로 읽고, Kotlin·Swift 생성물도 있다. 이 앱들이 GraphQL 로 옮길지, ATD 정의를 `Keeper` 의 싼 필드와 맞춰 둘지 정한다. 정하지 않으면 싼 필드를 적는 곳이 둘이 된다. 12-09 RFC 의 열린 질문 3이다.

## 출처

2026-12-21, `5e43cab0f0c`. 세 영역은 읽기 전용 측정 에이전트 셋이 코드를 읽어 쟀다. 독립 리뷰가 인용 45개 넘게 대조했다. 설계를 바꾸는 주장은 직접 다시 읽었다.

- Node 장치: `lib/graphql_api.ml:224-325,1806-1838,15402-15420,17667-17802` 와 간선 9곳
- 시험: `test/test_graphql_api.ml:1099-1110`, `test/test_graphql_spec_validation.ml:560-566`
- id 문법: `lib/lane_addon/lane_addon_config.ml:103-107`, `lib/lane_addon/lane_addon_asks.mli:21-23`
- §3.2 ①~⑤ 의 출처 줄, `lib/graphql_keepers.ml:357,632-652,1072-1075`
- 지운 12-09 RFC: `git show 5e43cab0f0c:docs/rfc/RFC-keeper-is-a-node-in-the-graph.md` §3.1, §3.4, §3.5, §6

그 밖의 출처:

- 부모 RFC `docs/rfc/RFC-a-client-asks-by-name-and-the-shape-is-written-once.md` §3.6, §3.7, §6 의 10번
- `schema.graphql`, `lib/graphql_api.ml`, `lib/graphql_board.ml`, `lib/graphql_patchbay.ml`, `lib/graphql_published_artifacts.ml`, `lib/graphql_gate.ml`, `lib/graphql_dashboard_gate.ml`, `lib/graphql_lane_addons.ml`, `lib/graphql_keepers.ml`
- 각 표의 `.ml`·`.mli` 줄
