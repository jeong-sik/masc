---
rfc: "a-persons-patch-reaches-their-own-keepers"
title: "사람이 저장한 패치는 그 사람의 Keeper 에 닿고, MCP 로도 저장한다"
status: Draft
created: 2026-12-21
updated: 2026-12-22
author: claude
related: ["a-persons-keeper-runs-on-the-engine", "a-patch-cable-connects-named-jacks-across-modules", "before-the-first-invite-an-outsider-reads-only-what-was-chosen"]
---

# RFC: 사람이 저장한 패치는 그 사람의 Keeper 에 닿고, MCP 로도 저장한다

## 0. 요약

초대받은 사람(Member)은 GitHub 으로 로그인해 자기 구독을 붙이고 자기 Keeper 를 만든다.
그런데 그 Keeper 를 패치베이 워크플로에 넣을 수 없다.
Member 가 저장한 패치는 어느 개인 Keeper 에게도 신호를 넣지 않는다.
MCP 클라이언트에는 패치를 저장하는 도구도 없다.

이 RFC 는 둘을 고친다.

1. 패치에 주인을 적는다. 패치의 권한은 셋 중 하나다. 운영자 패치, 주인이 있는 패치, 공유 패치다.
2. 주인이 있는 패치는 그 주인의 개인 Keeper 에 닿는다. 다른 사람의 개인 Keeper 에는 지금처럼 닿지 않는다.
3. 주인이 있는 패치는 주인만 고친다. 운영자는 지울 수 있다.
4. 계정 서버의 MCP 엔드포인트에 패치 도구 넷을 더한다. 패치 읽기, 잭 목록 읽기, 저장, 지우기다.

개인 Keeper 를 막은 까닭은 「그 Keeper 의 턴은 주인의 구독에서 돈다」였다(#59419).
주인이 직접 저장한 패치는 주인의 구독을 주인 뜻으로 쓴다. 그래서 막을 까닭이 없다.

## 1. 지금 모양

main `4da5002ed3e` 에서 읽었다.

### 1.1 패치를 저장하는 쪽은 둘로만 나뉜다

- 저장하는 쪽의 타입은 `Operator | Keeper of string` 둘이다(`lib/patchbay/patchbay_toml.ml:1231`).
  `Operator` 는 누구인지 들지 않는다.
- GraphQL 은 `CanAdmin` 이 있으면 `Operator`, 없으면 `Keeper <id>` 로 넘긴다(`lib/graphql_api.ml:15226`).
  id 는 `actor_of_principal` 이 사람과 서비스를 가리지 않고 글자로 편 것이다(`lib/auth_gate.ml:190`).
- PAT 는 `CanAdmin` 을 받지 못한다(`lib/auth_gate.ml:280`). 그래서 PAT 로 저장한 패치는 늘 `Keeper` 쪽이다.
- `savePatch` 는 `CanBroadcast` 가 있으면 부를 수 있다(`lib/graphql_api.ml:236`).
  Member 와 서비스는 역할이 `Worker` 라 `CanBroadcast` 를 갖는다(`lib/auth_gate.ml:180-187`).
  PAT 는 이것을 `use_tool` 효과로 본다.
- `authorize_write` 는 `Keeper` 쪽이 운영자 패치를 고치거나 `operator_authority = true` 를 적는 것을 거절한다
  (`lib/patchbay/patchbay_toml.ml:1255`). 그 밖의 패치는 `Keeper` 쪽 누구나 고치고 지운다.

### 1.2 패치 파일에는 저장한 사람이 없다

- `patch_doc` 의 권한 칸은 `operator_authority : bool` 하나다(`lib/patchbay/patchbay_toml.mli` 의 `patch_doc`).
- 누가 저장했는지는 어디에도 남지 않는다. 그래서 「이 패치의 주인」을 지금은 물을 수 없다.

### 1.3 개인 Keeper 앞에는 검사가 두 번 있다

1. **엔진이 줄을 넣을 때.** `can_wake` 는 Rocq 에서 뽑은 `Recipients.allowed` 를 부른다
   (`lib/patchbay/patchbay_engine.ml:531`, `proofs/patchbay_loop/PatchbayLoopLaws.v:657`).
   `allowed declared restricted` 는 `declared`(운영자 패치)거나 받는 쪽이 제한되지 않았을 때만 참이다.
   제한 여부는 runtime 의 `operator_patch_only` 가 정한다(`lib/patchbay_runtime.ml:905`).
   개인 Keeper, 주인이 꺼진 Keeper, 권한 기록을 못 읽을 때가 제한이다.
   막힌 줄은 통과 기록에 남는다(`lib/patchbay_runtime.ml:1291-1314`).
   권한 기록을 못 읽었으면 `Await_owner` 로 거절해 다시 시도하고, Keeper 가 없으면 `keeper_absent`,
   그 밖에는 `operator_patch_required` 다.
2. **Keeper 가 턴을 열 때.** 큐 줄은 `pe_operator_authority` 를 든다
   (`lib/keeper_runtime/keeper_event_stimulus.ml:151`, 직렬화는 `keeper_event_queue_wire.ml:367`).
   개인 Keeper 는 이 값이 참인 줄에만 자율 턴을 연다(`lib/keeper/keeper_agent_run.ml:473`).

그룹으로 가는 케이블도 같다. 공유 패치의 그룹 케이블은 개인 Keeper 를 뺀 구성원에게 간다
(`docs/guides/patchbay-walkthrough.md` 「저장 권한」). 그룹을 만들고 구성원을 바꾸는 것은 `CanAdmin` 이 필요하다
(`lib/graphql_api.ml:238-242`).

### 1.4 MCP 에는 패치 도구가 없다

- 계정 서버 MCP 의 사람용 도구는 열 개다(`lib/server/server_person_mcp.ml:45`).
  Keeper 를 만들고, 구독을 붙이고, 대화하는 도구뿐이다. 도구 정의는 `config/tools/*.toml` 에서 읽는다.
- 패치는 대시보드나 GraphQL `savePatch` 로만 저장한다.
  저장과 지우기 본체는 GraphQL 밖에서도 부를 수 있는 함수다
  (`lib/graphql_patchbay.ml:2589` `save_patch`, `:2950` `delete_patch`).
  입구 검사(`CanBroadcast`)와 접근 값은 이 함수 밖, GraphQL 쪽에 있다(`lib/graphql_api.ml:236`, `:15208-15224`).

### 1.5 큐 줄 하나를 못 읽으면 큐 전체가 격리된다

- 큐 줄 직렬화는 키 목록을 정확히 본다(`keeper_event_queue_wire.ml:887`).
- 읽지 못한 snapshot 은 `Start_quarantine` 으로 간다(`keeper_event_queue_persistence.ml:946-947`).
  줄 하나가 아니라 snapshot 과 WAL 전체가 옆으로 옮겨진다. Board·예약·HITL 줄도 같이 빠진다.
- 그래서 이 RFC 는 큐 줄의 모양을 바꾸지 않는다(2.4).

### 1.6 Keeper 의 주인은 바뀌지 않는다

Keeper 권한 기록의 사건은 `Made | Assigned | Readers_set | Operator_registered` 넷이다
(`lib/auth/authz_keeper_event.ml:33-49`). 주인을 옮기는 사건이 없다.

### 1.7 이 RFC 가 다루지 않는 빈 곳

MCP 의 `masc_my_keeper_create` 는 권한 기록만 남기고 Keeper 정의(TOML)를 만들지 않는다.
엔진은 정의가 없는 Keeper 를 띄우지 않는다
(`lib/server/server_bootstrap_loops.ml:2146` 「has no TOML definition yet; skipping boot」).
그래서 이 RFC 만으로는 MCP 로 만든 Keeper 가 패치 신호를 받지 못한다.
운영자가 정의를 써 준 개인 Keeper 만 받는다.
MCP 로 만든 Keeper 를 엔진에 올리는 일은 [사람의 Keeper 가 엔진에서 돈다](RFC-a-persons-keeper-runs-on-the-engine.md) 의 S2·S3 가 한다.
그 작업 뒤로 `masc_my_keeper_create` 는 정의를 같이 쓴다. 그 전에 만든 Keeper 는 같은 이름으로 다시 만들면 정의가 생긴다.

## 2. 설계

### 2.1 저장하는 쪽과 패치의 권한

저장하는 쪽을 셋으로 나눈다. 사람은 id 를 든다.

```ocaml
type caller =
  | Operator of Patch_owner.t   (* CanAdmin 이 있는 브라우저 세션. 그 사람의 id *)
  | Person of Patch_owner.t     (* CanAdmin 이 없는 사람. PAT 를 쓴 Admin 도 여기다 *)
  | Service                     (* 서비스 계정 *)
```

`patch_doc` 의 `operator_authority : bool` 을 닫힌 합으로 바꾼다.

```ocaml
type patch_authority =
  | Operator                 (* 운영자가 보증한 패치. 지금의 operator_authority = true *)
  | Owned of Patch_owner.t   (* 한 사람이 주인인 패치 *)
  | Shared                   (* 주인 없는 공유 패치. 지금의 operator_authority = false *)
```

- `Patch_owner.t` 는 patchbay 라이브러리 안의 private 타입이다. patchbay 라이브러리는 `masc.auth` 를 모른다.
  저장할 때는 GraphQL 과 MCP 층이 `Authz_types.User_id.t` 에서만 만든다. 서비스 id 로는 만들 수 없다.
  디스크의 TOML 을 읽는 파서는 글자에서 만든다. 손으로 고친 `owner` 가 서비스 id 나 없는 사람을 가리키면
  2.3 에서 그 주인은 `Inactive` 로 읽혀 패치가 아무에게도 닿지 않는다.
- 「운영자 패치인가」만 묻는 곳(Add-on 동작, Fusion, walk)은 `Operator` 하나만 본다.
  컴파일러가 지금의 `operator_authority` 를 읽는 곳을 모두 짚는다.

TOML 은 지금 키를 그대로 두고 `owner` 하나를 더한다. 파서가 둘을 읽어 닫힌 합 하나로 만든다.

| `operator_authority` | `owner` | 권한 |
|---|---|---|
| `true` | 없음 | `Operator` |
| `false` | 없음 | `Shared` |
| `false` | `"<사람 id>"` | `Owned` |
| `true` | 있음 | 파서가 거절한다 |

지금 디스크에 있는 패치 파일은 `owner` 가 없으므로 그대로 읽힌다. 옮기는 코드도, 다시 쓰는 일도 없다.

GraphQL `Patch` 의 `operatorAuthority: Boolean!` 은 interface `authority: PatchbayPatchAuthority!` 로 바꾼다.
구현 타입은 `PatchbayOperatorPatch`, `PatchbayOwnedPatch { owner, mine }`, `PatchbaySharedPatch` 셋이다.
부르는 쪽이 고칠 수 있는지는 셋이 같이 가진 `editable` 로 준다. GraphQL 은 필드 없는 object type 을 받지 않아 union 으로 하지 않는다.
편집기가 보내는 초안은 `owner` 줄이 없다. 초안의 권한은 저장된 같은 id 의 패치에 대어 저장 법칙으로 정한다.

### 2.2 누가 무엇을 저장하고 지우나

`owner` 는 서버가 적는다. 요청 TOML 의 `owner` 는 아래 칸이 정한 값과 같을 때만 받는다. 다르면 거절한다.

| 부르는 쪽 | 새 패치 | 내 `Owned` | 남의 `Owned` | `Shared` | `Operator` |
|---|---|---|---|---|---|
| `Person p` | `Owned p` 로 저장 | 고치고 지운다. 주인 그대로 | 고치기·지우기 거절 | 고치고 지운다. `Shared` 그대로 | 거절(지금과 같다) |
| `Service` | `Shared` 로 저장(지금과 같다) | — | 고치기·지우기 거절 | 고치고 지운다 | 거절(지금과 같다) |
| `Operator a` | `Operator` 나 `Shared`(지금과 같다) | 고치고 지운다 | 지우기만 한다 | 고치고 지운다 | 고치고 지운다 |

- 사람이 공유 패치를 고쳐도 주인이 되지 않는다. 고친 사람이 주인이 되면 남의 패치를 빼앗을 수 있다.
- 공유 패치를 지우고 같은 id 로 다시 만들면 그 사람의 `Owned` 가 된다. 지금도 누구나 공유 패치를 지울 수 있으므로 새로 생기는 힘은 아니다.
- 운영자는 남의 `Owned` 를 고치지 않는다. 고친 내용이 그 사람의 구독을 쓰기 때문이다.
  그 Keeper 에 닿고 싶으면 `Operator` 패치를 따로 만든다. 지우기는 꺼진 사람의 패치를 치우는 길이다.
- 저장된 파일을 읽지 못하면 운영자는 지금처럼 새 패치로 덮어쓴다(`lib/graphql_patchbay.ml:2612-2616`).
  덮어쓴 패치는 `Operator` 나 `Shared` 가 되므로 남의 구독을 쓰는 길이 새로 생기지 않는다.
- `Owned` 는 운영자 부품(`in.act:*`, `in.deliberate`, walk, Fusion 자리)을 적을 수 없다. 지금 `Shared` 와 같다.

### 2.3 누구에게 닿나

엔진은 케이블마다, 받는 Keeper 마다 판정 하나를 받는다. 판정은 셋에서 나온다.

- 패치의 권한: `Operator | Owned u | Shared`
- `Owned u` 일 때 주인 u 의 상태: `Active | Inactive | Unread`. 꺼지거나 보류됐으면 `Inactive` 다.
- 받는 Keeper: `Open`(운영자 Keeper, 권한 기록에 없는 이름) `| Person v`(주인이 v 이고 켜진 개인 Keeper) `| Disabled`(주인이 꺼진 Keeper) `| Unread`

판정은 `Allow of vouched | Await | Withhold of reason` 이다. `Await` 는 지금의 `Await_owner` 처럼 다시 시도한다.
`vouched` 는 큐 줄에 싣는 bool 이다(2.4). 표에서 「Allow」는 `vouched = false`, 「Allow(보증)」은 `vouched = true` 다.
bool 을 판정 안에 두어 증명이 그 값까지 덮는다. 패치 권한만 보고 bool 을 정하면 안 된다.
서버가 권한 기록을 내걸기 전에는 개인 Keeper 도 `Open` 으로 읽힌다(`runtime_account_access.ml:616`).
그때 `Owned` 패치의 줄에 참을 실으면 남의 구독으로 턴이 열린다.

| 패치 \ 받는 Keeper | `Open` | `Person v` | `Disabled` | `Unread` |
|---|---|---|---|---|
| `Operator` | Allow(보증) | Allow(보증) | Allow(보증). 턴은 엔진이 거절, 지금과 같다 | Allow(보증). 지금과 같다 |
| `Owned u`, u `Active` | Allow | u = v 면 Allow(보증), 아니면 Withhold `owner_mismatch` | Withhold `operator_patch_required` | Await |
| `Owned u`, u `Inactive` | Withhold `patch_owner_inactive` | Withhold `patch_owner_inactive` | Withhold `patch_owner_inactive` | Withhold `patch_owner_inactive` |
| `Owned u`, u `Unread` | Await | Await | Await | Await |
| `Shared` | Allow | Withhold `operator_patch_required` | Withhold `operator_patch_required` | Await |

- 주인이 멈추면 패치도 멈춘다. 이 판정은 줄을 넣을 때 한 번 한다. 그 전에 넣은 줄은 큐에 남는다.
  운영자 Keeper 에 넣은 줄은 운영자 구독으로 돈다. 꺼진 주인의 개인 Keeper 는 엔진이 띄우지 않는다.
- `Unread` 인 Keeper 가 확실히 없으면 지금처럼 `keeper_absent` 로 끝낸다(`patchbay_runtime.ml:1296`,
  `Cable.direct`). 표는 Keeper 가 있을 때다.
- 주인 u 의 상태는 runtime 이 권한 기록에서 `User_id` 로 읽는다.
  지금은 받는 Keeper 를 이름마다 zone 을 새로 읽어 판정한다(`runtime_account_access.ml:619`).
  L2a 는 사건 하나를 나눌 때 zone 을 한 번 읽는다(`Runtime_account_access.read_once`).
  그 읽기 하나로 받는 Keeper 의 주인(`engine_keeper_admission_of`)과 패치 주인 상태(`patch_owner_standing_of`)를 함께 읽는다.
- 주인 상태는 이렇게 정한다.
  - zone 을 못 읽으면 `Unread_owner`. 판정은 `Await` 다(`authoritative_read_only`).
  - 기록에 없는 사람, `User_id` 로 읽히지 않는 글자는 `Inactive`. `is_active` 가 없는 id 에 거짓을 준다(`authz_principal_state.ml:66-69`).
  - 다계정으로 내걸지 않은 서버(`Unpublished`, `Host_tool`)에서도 `Inactive` 다. 거기서는 사람의 Keeper 가 돌지 않는다.
    `Await` 로 두면 내걸림이 오지 않는 서버에서 그 출처의 사건이 영영 기다린다(`patchbay_runtime.ml:1734-1749`).
    다계정 서버는 내건 뒤에 엔진을 띄운다(`server_accounts.ml` 의 `Runtime_account_access.publish` 다음 `start_engine`).
    그래서 내걸기 전에 패치를 나누는 창은 없다.
- 그룹 케이블은 구성원마다 이 판정으로 고른다. `Owned u` 의 그룹 케이블은 운영자 Keeper 와 u 의 개인 Keeper 에게 간다.
- 통과 기록의 까닭은 둘을 더한다. `owner_mismatch` 와 `patch_owner_inactive` 다.
  `operator_patch_required` 는 그대로 둔다. 옛 통과 기록은 그대로 읽힌다.
  GraphQL 의 까닭 enum 과 순위(`lib/graphql_patchbay.ml:195-240`, `lib/patchbay/patchbay_passage.ml:291`)에도 둘을 더한다.

Rocq 는 이 표를 법칙 하나로 적는다.

```coq
Inductive authority (U : Type) := Operator | Owned (u : U) | Shared.
Inductive standing := Active | Inactive | Unread_owner.
Inductive receiver (U : Type) := Open | Person (v : U) | Disabled | Unread.
Inductive withhold := Operator_patch_required | Owner_mismatch | Patch_owner_inactive.
Inductive verdict := Allow (vouched : bool) | Await | Withhold (w : withhold).

Definition admission {U} (same : U -> U -> bool) (standing_of : U -> standing)
    (a : authority U) (r : unit -> receiver U) : verdict := (* 위 표 *).
```

- `same u v = true <-> u = v` 를 가정으로 둔다.
- 이름은 `admit` 가 아니다. 증명 검사(`proofs/proof_inventory.py`)가 Rocq 의 `admit` 전술을 막느라 그 낱말을 거절한다.
- 주인 상태는 `Owned u` 일 때만 `standing_of u` 로 읽는다. 운영자 패치는 받는 쪽도 읽지 않는다.
- `Recipients.allowed` 는 `admission` 으로 바뀐다. 지금 `allowed` 와 `owner_unread` 로 나뉜 두 물음이
  (`lib/patchbay/patchbay_engine.ml:531-533`, `:595`) 판정 하나가 된다.
  엔진은 판정에서 `admitted`(닿는다)와 `awaits`(기다린다) 두 bool 을 꺼내 쓴다.
- 다시 말할 정리는 `allowed_iff`, `Composition.v:113` 의 `can_receive`, `live_targets_iff`·`group_authority`
  (`Composition.v:123-137`)다. `Cable.direct` 는 두 bool 을 그대로 받으므로 그 정리는 바뀌지 않는다.
- 추출한 `patchbay_loop_laws.ml` 을 다시 만들고 `rocq-proofs` 검사가 일치를 본다.

### 2.4 큐 줄과 턴

큐 줄의 모양은 바꾸지 않는다(1.5). 값의 뜻만 넓힌다.

- 큐 줄의 bool 은 「이 줄을 넣은 패치가 이 받는 Keeper 에 권한을 가졌다」가 된다.
  `Operator` 패치는 지금처럼 참이다. `Owned u` 패치가 u 의 개인 Keeper 에 넣은 줄도 참이다.
  `Shared` 패치와, `Owned u` 패치가 운영자 Keeper 에 넣은 줄은 거짓이다.
- OCaml 필드 이름은 `pe_operator_authority` 에서 `pe_receiver_admitted` 로 바꾼다.
  wire 의 키 `operator_authority` 는 그대로 둔다. 키를 바꾸면 그런 줄을 든 큐가 모두 격리된다(1.5).
  wire 키 이름은 큐의 다른 hard cut 과 같이 바꾼다.
- 한 Keeper 를 여러 케이블이 깨울 때 엔진은 bool 을 OR 로 합친다(`lib/patchbay/patchbay_engine.ml:277-279`).
  뜻이 넓어져도 그대로 맞다. 어느 하나가 권한을 가졌으면 그 줄은 턴을 연다.
- 턴 검사(`keeper_agent_run.ml:473`)는 그대로 bool 을 본다. Keeper 의 주인은 바뀌지 않으므로(1.6) 턴 때 주인을 다시 견줄 일이 없다.
- 이 bool 을 다르게 읽는 곳은 없다. 줄의 신원은 사건 id 다(`keeper_event_queue_identity.ml:91`).
  `:625` 의 비교는 줄 순서만 정한다. 턴 기록은 값을 버린다(`keeper_turn_log_turn.ml:184`).
  L3 는 `keeper_event_queue.mli:398-402` 의 설명을 새 뜻으로 고친다.
- 운영자가 큐 줄을 다른 Keeper 로 옮기면 bool 이 그대로 따라간다
  (`server_dashboard_http_keeper_event_queue_operator_execute.ml:562-567`). 이 길은 운영자만 쓰고,
  운영자는 어느 Keeper 든 `Operator` 패치로 보증할 수 있으므로 새 힘이 생기지 않는다.

### 2.5 MCP 도구 넷

`server_person_mcp.ml` 의 `tool` 합에 넷을 더한다. dispatch 는 지금처럼 `match` 다.
정의 파일 넷을 `config/tools/` 에 더한다. 잭 목록 도구는 L4c 에서 더한다.

| 도구 | 입력 | 하는 일 | PAT 에 필요한 효과 |
|---|---|---|---|
| `masc_my_patches` | 없음 | 저장된 패치(id, 이름, 켜짐, 권한, `editable`, `undelivered_cables`, `revision`, TOML), 읽지 못한 파일의 이름과 까닭 | `read_state` |
| `masc_my_patch_jacks` | `module`(빼도 된다) | 꽂을 수 있는 잭 목록. `module` 이 없으면 모듈 주소와 그 포트, 있으면 그 모듈의 잭 | `read_state` |
| `masc_my_patch_save` | `patch_id`, `toml`, `create_only`(bool), `expected_revision`(글자) | 저장한다. 답의 `patch` 는 `masc_my_patches` 의 패치 한 줄과 같다 | `use_tool` |
| `masc_my_patch_delete` | `patch_id`, 선택 `expected_revision` | 읽은 버전을 지정하면 그 버전만 지운다 | `use_tool` |

- 입구 판정은 GraphQL 과 같다. `Auth_preview.patch_reader` 는 `CanReadState` 를, `patch_writer` 는 `CanBroadcast` 를 본다.
  서비스 계정도 GraphQL 처럼 통과한다. 서비스의 새 패치는 `Shared` 다.
- 쓰는 사람과 접근 값은 `Patchbay_caller.writer`·`read_access` 가 정한다. GraphQL 도 이 둘을 부른다.
  PAT 는 `CanAdmin` 을 갖지 못하므로 Admin 의 PAT 도 `Person` 으로 저장한다.
- 저장과 지우기는 `Patchbay_patch_store.save`·`delete` 를 부른다. GraphQL `savePatch`·`deletePatch` 도 이 두 함수를 부른다.
  성공하면 MCP 길이 `Patchbay` 데이터셋을 알린다. 화면이 패치를 다시 읽는다.
  store 는 알리지 않는다. GraphQL 은 저장을 IO 풀 도메인에서 돌리므로, 알림은 부른 쪽 fiber 에서 한다.
- `undelivered_cables` 는 패치를 켜도 신호를 넣지 않을 케이블을 까닭과 함께 말한다. 정의를 쓰기 전의 서버에서 MCP 로 만든 Keeper 는 정의가 없다(1.7).
  그때 저장은 성공하는데 아무 일도 일어나지 않는다. 저장은 막지 않는다.
  - 판정은 배달과 같은 두 물음이다. 엔진의 `Patchbay_engine.admission`(2.3) 다음에 Keeper 정의가 있는지 본다. 까닭 이름은 통과 기록의 것이다.
  - Keeper 의 `in.inbox` 로 가는 케이블만 본다. 그룹으로 가는 케이블은 받을 구성원을 사건마다 고르므로 저장할 때 판정하지 않는다.
- `revision` 은 저장된 문서의 SHA-256 이다. `expected_revision` 을 보내면 저장은 파일 잠금 안에서 저장된 문서와 견준다.
  그사이 누가 고치거나 지웠으면 쓰지 않고 거절한다. 같은 패치를 고치던 두 세션이 서로의 고침을 모르고 덮지 않는다.
  `expected_revision` 을 안 보내면 저장된 것을 덮어쓴다. `create_only` 와 같이 보내면 거절한다. GraphQL `savePatch` 도 같은 저장소에서 이 조건을 검사한다.
  Rack 은 편집을 시작한 시점의 `PatchbayPatch.revision` 을 `expectedRevision` 으로 보낸다.
  저장 전에 패치가 바뀌거나 사라지면 파일을 건드리지 않고 `PatchValidationFailure` 로 돌려준다.
  삭제 확인도 같은 버전에 묶는다. `deletePatch` 와 `masc_my_patch_delete` 는 지울 권한을 확인한 뒤 같은 잠금 안에서 버전을 비교한다.
  변경분을 따로 복사하고 초안을 버린 뒤 새로 읽은 패치에 적용한다. 규칙을 읽을 수 없는 파일은 복구할 때도 규칙을 명시한다.
- `with_body` 는 글자 인자만 받는다. `create_only` 는 bool 해석을 따로 둔다(`with_flag`). 빠지면 거짓이다.
- 잭 목록은 `Patchbay_offered_jacks.load` 가 정한다. GraphQL `patchbay` 스냅샷도 이 함수를 부른다.
  둘 다 `Patchbay_caller.read_access` 의 접근 값과 부른 사람으로 부른다. 그래서 둘이 같으면 같은 out 잭을 읽는다.
  Admin 의 브라우저는 운영자로 읽고, PAT 는 운영자로 읽지 못한다.
  그래서 Admin 의 화면에는 Fusion 과 운영자만 보는 Add-on 이 더 나온다.
  MCP 길은 `load` 를 IO 풀에서 부른다(`Domain_pool_ref.submit_io_or_inline`). 패치 읽기·저장·지우기와 같다.
- 잭 목록은 `masc_my_patches` 에 싣지 않고 따로 둔다. 까닭은 답 크기다.
  도구 하나에 out 잭이 넷이다. 도구 247개의 out 잭만 약 61 KB(약 1만 5천 토큰)다.
  한 답에 실으면 패치만 읽으려는 호출도 그만큼 받는다.
- `module` 이 없으면 `modules` 에 포트가 같은 모듈끼리 묶어서 준다. 묶음마다 주소들(`addresses`)과 포트 한 벌이 있다.
  잭 이름은 주소, 점, 포트를 이은 것이다. `keeper:alpha` 와 `in.inbox` 는 `keeper:alpha.in.inbox` 다.
  잭을 모두 적으면 답이 모듈 수와 포트 수를 곱한 만큼 커진다. 모듈이 백여 개면 100 KB 를 넘는다.
  묶으면 모듈이 하나 늘 때 주소 하나만 는다.
- 묶을 때 모듈 종류를 보지 않고 포트 목록을 견준다(`Patchbay_offered_in_jacks.module_groups`).
  종류가 같으면 문법이 같은 포트를 받으므로 묶음은 종류마다 하나다.
- 완료했거나 접은 Goal 은 `finished_goals` 에 주소만 준다. 목록에서 빼지는 않는다.
  그런 Goal 도 다시 열 수 있고, 그때 `out.executing` 이 다시 울린다. 포트는 `domain:goals` 와 같다.
- 하위 게시판(`board:<slug>`)과 일정(`schedule:<id>`)도 `modules` 에 있다.
  일정은 부른 사람이 읽을 수 있고, 아직 안 끝났고, 배달이 `patchbay` 인 것만 준다. 도킹 후보도 같은 함수로 고른다.
- Add-on 은 저마다 포트가 달라 `addons` 에 주소만 준다. 도구는 `tools` 에 이름만 준다.
  둘의 잭은 `module` 에 주소(`tool:<이름>`)를 넣어 하나씩 묻는다.
- `unread_stores` 는 서버가 읽지 못한 저장소다(`goals`·`schedules`·`sub_boards`). 그 안의 모듈은 답에 없다.
  빈 목록으로 두면 없는 것과 못 읽은 것을 가를 수 없다.
- `module` 이 없는 답에는 `refused_groups`·`refused_addons` 도 있다. 서버가 읽지 못한 그룹·Add-on 파일이다.
  줄마다 `group`(Add-on 은 `addon`)과 `reason` 만 준다. `refused_patches` 의 `patch` 와 같은 꼴이고 detail 은 뺀다.
  폴더를 못 읽으면 `groups` 로 적는다. id 가 없는 Add-on 은 호스트 경로 대신 파일 이름으로 적는다.
  GraphQL 과 같은 함수(`Patchbay_offered_jacks.refused_groups`·`refused_addons`)로 고른다.
  그래서 깨진 `group:x` 와 없는 `group:x` 를 가를 수 있다.
- `module` 은 `Patchbay_first_class.parse_module_addr` 로 읽는다.
  모듈을 고르는 일은 `Patchbay_offered_in_jacks.jacks_at` 이 한다. `module_addr` 값을 `equal_module_addr` 로 견준다.
- `out_jacks` 는 케이블의 `from` 에 쓰는 잭이다. 줄마다 `jack`, `produced`, `operator_only`, `own_keeper_only` 가 있다.
  `produced` 는 패치 밖에서 그 잭으로 무언가 보내는지다.
  Keeper 의 `out.connector_message` 와 `out.connector_answer` 는 `own_keeper_only` 가 참이다. 같은 Keeper 의 `in.connector_turn` 과 `in.connector_reply` 로만 가고, 사람의 패치는 그 포트를 자기 Keeper 에만 쓴다. 운영자 패치는 어느 Keeper 에나 쓴다.
- `in_jacks` 는 모듈이 받는 잭이다. 케이블의 `to` 에 쓴다. 스냅샷에는 이 목록이 없어서 새로 만든다.
  패치 밖 모듈마다 매개변수 없는 in 포트를 문법(`validate_in_jack`)에 하나씩 묻는다. 문법이 받는 잭만 남긴다.
  유틸리티와 walk 는 패치 안에서만 선언되므로 묻지 않는다.
  저장은 케이블 규칙을 따로 본다. `route_owner` 는 이벤트가 가리키는 task 가 있어야 하고, 일정 출력은 Keeper inbox 로만 간다.
- 꺼진 Add-on 의 잭도 목록에 나온다.
- Add-on 의 `refresh`·`act:<action>` 은 Add-on 보기가 고른 것을 쓴다.
  Add-on 보기는 `webhook` 패키지에 `refresh` 를 내지 않는다. 문법에만 물으면 그 잭이 나온다.
- `in_jacks` 의 줄마다 `operator_only` 와 `own_keeper_only` 가 있다. `operator_only` 가 참이면 운영자 패치만 그 잭으로 케이블을 낸다.
  `own_keeper_only` 가 참이면 사람의 패치는 자기 Keeper 의 그 잭으로만 케이블을 낸다.
  값은 `Patchbay_first_class.port_authority` 가 정한다.
- 수를 받는 in 포트는 `in_jack_forms` 에 꼴로 준다. 지금은 `group:<id>.in.quorum:<k>` 하나다.
- in 포트는 매개변수 없는 종류 타입 `in_port_kind` 로 고른다. 목록은 `[@@deriving enumerate]` 가 만든다.
  `kind_of_in_port` 는 `in_port` 생성자마다 갈래가 있고 와일드카드가 없다.
  그래서 생성자가 늘면 종류를 더하기 전까지 컴파일되지 않는다. 종류를 더하면 목록에 저절로 들어간다.
  종류마다 할 일(`offer_of_kind`)도 와일드카드 없는 match 라서, 새 종류는 할 일을 정해야 컴파일된다.
  ppx_enumerate 는 목록 순서를 약속하지 않는다. 그래서 답의 in 잭은 `compare_in_port` 순서로 정렬한다.
- 자기 Keeper 는 `masc_my_keepers` 가 주는 `engine_name` 으로 `keeper:<engine_name>` 이 된다.
- 거절은 `isError: true` 와 `{"error": <문장>}` 으로 돌려준다.
  잭이 까닭이면 검증 문장 뒤에 `masc_my_patch_jacks` 를 적는다. 문법이 모르는 잭과 아무것도 보내지 않는 잭이 그렇다.
  어느 거절인지는 문장이 아니라 타입으로 가른다(`Patchbay_toml.Unknown_jack`, `Patchbay_patch_store.Save_jack_refused`).
  문법·walk 법칙 거절은 400, 권한 거절은 403, `create_only` 인데 id 가 있거나 `expected_revision` 이 저장된 것과 다르면 409,
  없는 패치 지우기는 404, 디스크 실패는 500 이다.
  `masc_my_patch_jacks` 는 읽지 못한 모듈 주소에 400 을 준다. 읽기에 없는 모듈에는 404 를 준다.

### 2.6 대시보드

- 패치베이 편집기는 `editable = false` 인 패치를 보기 모드로만 연다. 패치 카드에 주인을 적는다.
- `operatorAuthority` 를 읽던 패치베이 Relay 조각은 L2c 에서 `authority` 로 바꾼다.
  Add-on 웹훅 화면의 `operatorAuthority` 는 Add-on 선언의 다른 칸이라 건드리지 않는다.

### 2.7 보이는 범위

다른 사람의 `Owned` 패치도 지금처럼 읽는다. 패치베이 화면은 모든 패치를 보여 준다.
`Owned` 패치는 주인의 Keeper 엔진 이름을 든다.
엔진 이름은 비밀이 아니다(`lib/auth_preview_keeper.ml` 의 `draw_engine_name` 주석). 누가 그 Keeper 를 읽고 돌리는지는 권한 기록이 정한다.
[첫 초대 전에, 바깥 사람은 운영자가 고른 것만 읽게 한다](RFC-before-the-first-invite-an-outsider-reads-only-what-was-chosen.md)(Draft)가 구성원의 읽기를 좁히면 패치 읽기도 그 범위를 따른다. 그 RFC 는 지금 패치베이를 다루지 않는다.

## 3. 다른 길과 견준 것

| 길 | 장점 | 단점 |
|---|---|---|
| Member 에게 운영자 패치를 허락한다 | 바꿀 곳이 적다 | 남의 구독을 쓰는 패치와 Add-on 동작·Fusion 까지 열린다 |
| 주인 칸 없이 「마지막에 저장한 사람」의 Keeper 에만 닿게 한다 | 파일 모양이 그대로다 | 다른 사람이 패치를 한 번 고치면 대상이 바뀐다. 남의 패치를 빼앗는 길이 생긴다 |
| 케이블마다 주인을 둔다 | 한 패치를 여럿이 나눠 쓴다 | 패치 하나에 권한이 여럿 생긴다. 지금 필요한 일보다 크다 |
| 큐 줄에 주인 id 를 싣는다 | 턴 때 주인을 다시 견준다 | 큐 줄 모양이 바뀌어 그런 줄을 든 큐가 모두 격리된다(1.5). Keeper 주인은 바뀌지 않아 다시 견줄 것이 없다(1.6) |
| **패치마다 주인을 두고 판정을 법칙 하나로(이 RFC)** | 패치 단위 권한과 맞는다. 지금 패치 파일과 큐 줄이 그대로 읽힌다 | Rocq 법칙, 엔진, runtime, GraphQL 을 같이 바꾼다 |

## 4. 하지 않는 것

- MCP 로 만든 Keeper 를 엔진에 올리기. [사람의 Keeper 가 엔진에서 돈다](RFC-a-persons-keeper-runs-on-the-engine.md) S2·S3 가 한다.
- 사람에게 운영자 부품(Add-on 동작, Fusion, walk) 허락하기.
- 패치 주인 바꾸기, 여러 사람이 함께 가진 패치.
- 그룹의 주인. 그룹은 지금처럼 운영자가 만든다. 그룹에 든 개인 Keeper 는 2.3 판정으로 걸러진다.
- 큐 wire 키 `operator_authority` 이름 바꾸기(2.4).

## 5. 순서

native stack 하나로 쌓는다. 각 층은 아래층 위에서 빌드된다.

| 층 | 하는 일 | 끝나면 보이는 것 |
|---|---|---|
| L1 | Rocq `admission` 과 다시 말할 정리들(2.3). 엔진은 아직 `Operator`·`Shared` 와 지금의 받는 쪽만 넘긴다 | 동작이 그대로다. `rocq-proofs` 가 새 법칙과 추출을 본다(#61413) |
| L2a | runtime 이 주인 상태를 읽어 `admission` 에 넘긴다. 엔진이 막은 줄에 판정의 까닭을 싣는다. 통과 기록 까닭 둘 | 동작이 그대로다. 막힌 줄의 기록이 판정의 까닭을 그대로 적는다 |
| L2b | `caller` 셋, `patch_authority`, TOML `owner`, 2.2 표의 저장·지우기 권한, 서버가 적는 `owner` | Member 가 저장한 새 패치에 `owner` 가 적히고, 그 패치가 그 사람의 개인 Keeper 큐에 보증과 함께 줄을 넣어 턴을 연다. 남의 `Owned` 패치 고치기가 거절된다 |
| L2c | GraphQL `authority`·`editable` 과 패치베이 Relay 조각 | GraphQL 로 패치의 주인과 고칠 수 있는지를 읽는다 |
| L3 | 큐 줄 bool 의 OCaml 이름과 설명(2.4) | 이름이 뜻과 맞는다. 동작은 그대로다 |
| L4a | 패치 저장·지우기 본체를 GraphQL 모듈 밖 `Patchbay_patch_store` 로 뺀다 | 동작이 그대로다. GraphQL 은 같은 `save`·`delete` 를 부른다 |
| L4b | MCP 도구 셋(2.5)과 `Patchbay_caller`. `account-server-mcp.md`·`patchbay-walkthrough.md` 고침 | Claude Code 에서 MCP 로 패치를 읽고 저장하고 지운다 |
| L4c | 꽂을 수 있는 잭 목록을 GraphQL 스냅샷 밖 `Patchbay_offered_jacks` 로 빼서 도구 `masc_my_patch_jacks` 로 준다. 답 크기 때문에 `masc_my_patches` 와 나눈다(2.5) | MCP 로 잭 이름을 읽고 패치를 짠다 |
| L5 | 대시보드 편집기의 주인 표시와 보기 모드 | 남의 패치를 열면 보기 모드다 |

L2a 를 처음 순서(L3)에서 L2b 아래로 내렸다. 처음 순서대로 L2b 만 병합되면 사람의 새 패치가 L3 전까지 어느 Keeper 에도 닿지 않는다.
주인 상태를 읽지 않으면 판정이 모든 주인을 `Inactive` 로 보기 때문이다. 층마다 혼자 병합돼도 동작이 끊기지 않게 순서를 바꿨다.
큐 줄 bool 은 판정의 `Allow vouched` 에서 바로 나오므로, 2.4 의 새 뜻은 L2b 에서 이미 성립한다. L3 는 이름과 설명만 맞춘다.

## 6. 확인 방법

시험은 새로 생기는 동작만 본다.

- **L1:** `admission` 이 2.3 표의 칸마다 같은 판정을 낸다는 정리와, 다시 말한 정리들을 증명한다. 추출 일치는 `rocq-proofs` 가 본다.
- **L2a:** 엔진이 막은 줄에 판정의 까닭을 싣는다. 켜진 사람은 `Active`, 꺼진 사람은 `Inactive` 다.
  한 읽기가 bob 을 `Inactive` 로 읽으면 bob 의 Keeper 주인도 꺼졌다고 읽는다. 앞선 읽기는 읽은 대로 답한다.
- **L2b:** 사람 A 가 새 패치를 저장하면 파일에 `owner = A` 가 있다. B 의 저장과 지우기는 거절된다.
  A 가 `owner = B` 를 적어 보내면 거절된다. 서비스의 새 패치는 `Shared` 다. 운영자는 A 의 패치를 지울 수 있고 고칠 수 없다.
  엔진은 켜진 A 의 패치를 A 의 Keeper 에 보증해 넘기고, B 의 Keeper 에는 `owner mismatch` 로 막는다. 꺼진 A 의 패치는 모든 Keeper 에서 막힌다.
- **L2c:** 주인과 다른 사람, 운영자가 저장된 패치와 주인 줄 없는 초안을 읽을 때 `mine`·`editable` 이 저장 법칙과 같다.
- **L3:** 시나리오 시험 하나가 다섯을 본다.
  A 의 패치 → A 의 개인 Keeper 큐에 bool 참인 줄이 들어가고 턴이 열린다.
  B 의 패치 → A 의 개인 Keeper 에 넣지 않고 `owner_mismatch` 가 남는다.
  A 가 꺼지면 A 의 패치는 운영자 Keeper 에도 넣지 않고 `patch_owner_inactive` 가 남는다.
  권한 기록을 못 읽으면 `Await` 로 다시 시도한다.
  `Shared`·`Operator` 패치는 지금과 같다.
- **L4a:** 동작이 그대로라 새 시험이 없다. GraphQL 저장·지우기 시험이 그대로 통과한다.
- **L4b:** PAT 로 `masc_my_patch_save` → `masc_my_patches` 를 불러 저장한 패치가 내 것(`mine`, `editable`)으로 보이는지 본다.
  다른 사람은 그 패치를 남의 것으로 읽고, 고치지도 지우지도 못한다. `use_tool` 없는 PAT 의 저장은 거절된다.
  정의가 없는 Keeper 와 남의 Keeper 로 가는 케이블이 저장 답에 까닭과 함께 나온다. 정의가 생기면 그 케이블은 목록에서 빠진다.
  한 패치를 읽은 두 세션이 차례로 저장하면 둘째가 거절되고 첫째의 문서가 남는다. 지운 패치도 되살리지 않는다.
- **L4c:** GraphQL 스냅샷의 out 잭 목록이 `Patchbay_offered_jacks.load` 의 목록과 같다.
  그룹과 Keeper 가 있으면 그 in 잭과 `quorum:<k>` 꼴이 나온다. 꼴의 `<k>` 에 수를 넣으면 문법이 읽는다.
  `module` 없는 답의 주소와 포트를 이으면, 그 주소를 `module` 로 물은 답과 글자까지 같다.
  그룹을 스물 더 만들면 답은 주소 스물만큼만 는다. `module` 로 도구 하나는 out 잭 넷만 읽는다.
  끝난 Goal 은 `finished_goals` 에만 있다. 하위 게시판과 내가 읽을 수 있는 patchbay 일정이 나온다.
  Goal 저장소가 깨지면 `unread_stores` 에 `goals` 가 있다.
  못 읽는 주소와 없는 그룹은 거절된다. 깨진 그룹 파일은 `refused_groups` 에 나오고, 그 그룹을 물으면 거절된다.
  잭 때문에 거절된 저장은 문장에 `masc_my_patch_jacks` 가 있고, 다른 까닭이면 없다.
  `masc_my_patches` 의 답은 L4b 그대로다.
- **L5:** 브라우저에서 Member 로 남의 패치를 열어 보기 모드인지 본다. 스크린샷은 PR 본문에 둔다.

## 7. 열린 결정

사용자가 정한다. 각 줄의 앞이 이 RFC 가 고른 쪽이다.

1. **사람이 새로 만드는 패치는 늘 그 사람 것인가.** 고른 쪽: 그렇다. 사람이 새 공유 패치를 만드는 길은 없어진다. 있는 공유 패치는 그대로 고친다.
2. **운영자가 남의 `Owned` 패치를 고칠 수 있는가.** 고른 쪽: 지우기만 한다(2.2).
3. **다른 사람의 `Owned` 패치를 읽을 수 있는가.** 고른 쪽: 읽는다(2.7).

## 8. 이력

- 2026-12-21: 처음 씀.
- 2026-12-21: 공격 리뷰(P1 하나, P2 다섯) 뒤 고침. 판정을 주인 상태까지 받는 typed 법칙 하나로 바꿨다.
  저장하는 쪽에 사람 id 를 싣고 서비스를 나눴다. 큐 줄 모양은 바꾸지 않는다(줄 하나를 못 읽으면 큐 전체가 격리된다).
  MCP 입구 판정을 이름으로 적었다. 통과 기록 까닭은 바꾸지 않고 더한다.
- 2026-12-21: 재리뷰 APPROVE 뒤 P3 여섯을 반영했다. 큐 줄 bool 을 판정(`Allow of vouched`) 안에 두었다.
  주인 상태를 못 읽을 때와 없는 사람일 때를 나눴다. zone 을 사건마다 한 번 읽는다. 없는 Keeper, 손으로 고친 `owner`, 큐 줄 옮기기를 적었다.
- 2026-12-21: L1 을 쓰며 법칙 이름을 맞췄다. `admit` 는 증명 검사가 막는 낱말이라 `admission` 이다.
  받는 쪽 타입은 `receiver` 다. 주인 상태는 함수 `standing_of` 로 받아 `Owned u` 일 때만 읽는다.
- 2026-12-21: L1 병합 뒤 순서를 고쳤다. 주인 상태 읽기와 통과 기록 까닭을 L2a 로 내려 주인 적기(L2b)보다 먼저 둔다.
  GraphQL 보기는 L2c 로 나눴다. GraphQL 은 필드 없는 object type 을 받지 않아 union 대신 `editable` 을 가진 interface 로 한다.
- 2026-12-21: 사용자 결정으로 저장·지우기 본체를 GraphQL 모듈 밖 `Patchbay_patch_store` 로 뺐다.
  `Graphql_patchbay` 는 GraphQL 전용 비공개 모듈이라 MCP 가 부를 수 없다. MCP 와 GraphQL 은 같은 `save`·`delete` 를 부른다.
- 2026-12-21: L4 를 셋으로 나눴다. L4b 는 GraphQL 처럼 서비스 계정도 통과시킨다. 쓰는 사람을 정하는 규칙을 `Patchbay_caller` 하나로 모았다.
  저장 답은 `savePatch` 의 보기 대신 목록의 패치 한 줄이다. 보기는 GraphQL 전용 타입이라서다. 잭 목록은 L4c 로 미뤘다.
- 2026-12-22: L4c 를 쓰며 잭 계산을 `Patchbay_offered_jacks` 로 뺐다. 사용자 결정으로 in 잭도 싣는다.
  in 잭 목록은 스냅샷에 없어서 문법에 묻는 방식으로 새로 만들었다(2.5).
- 2026-12-22: 사용자 결정으로 잭 목록을 `masc_my_patches` 에서 떼어 `masc_my_patch_jacks` 로 옮겼다.
  도구 247개의 out 잭만 약 61 KB 라서, 패치만 읽는 호출도 그만큼 받았다.
- 2026-12-22: 독립 리뷰를 반영했다. 잭 목록 답에 읽지 못한 그룹·Add-on 파일을 싣는다.
  in 포트 목록은 종류 타입과 ppx_enumerate 로 만든다. in 잭 계산은 `Patchbay_offered_in_jacks` 로 나눴다.
- 2026-12-22: 독립 리뷰 뒤 L4b 에 둘을 더했다. 정의가 없는 Keeper 로 가는 케이블을 저장하면 성공만 말하고 배달되지 않았다.
  그래서 `undelivered_cables` 를 싣는다. 두 세션이 같은 패치를 고치면 나중 저장이 앞 저장을 조용히 덮었다. 그래서 `revision` 과 `expected_revision` 을 둔다.
- 2026-12-22: 독립 리뷰 뒤 L4c 의 답을 줄이고 채웠다. `module` 없는 답이 모듈 수와 포트 수를 곱한 만큼 커졌다.
  그래서 포트가 같은 모듈끼리 묶어 포트를 한 번만 적는다. 목록에 없던 하위 게시판과 일정, 읽지 못한 저장소를 더했다.
