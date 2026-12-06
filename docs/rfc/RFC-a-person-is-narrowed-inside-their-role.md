---
rfc: "a-person-is-narrowed-inside-their-role"
title: "사람의 권한은 역할 안에서 좁힌다"
status: Draft
created: 2026-12-05
updated: 2026-12-06
author: claude
related: ["keeper-events-reach-their-readers"]
---

# RFC: 사람의 권한은 역할 안에서 좁힌다

12-05 운영자가 계정 화면을 보고 물었다. "관리 및 권한 부여 화면은 없는데? AWS 식 권한 체계 같으면 좋긴 한데."
화면은 있었다. Dashboard → Account → Members 에서 관리자로 올리고 거두고, 비활성화하고, 지울 수 있다.
없는 것은 그 사이의 칸이다. 사람은 Admin·Member·Player 중 하나이고, 역할이 권한 10개를 통째로 정한다.
"Member 인데 읽기만", "이 사람은 이 모델 계정만" 같은 말은 지금 할 곳이 없다.

이 RFC 는 사람 한 명의 권한을 역할 안에서 좁히는 방법을 정한다.
운영자가 고른 네 가지 필요(12-05)를 다룬다.

1. 누가 무엇을 할 수 있는지 본다.
2. 사람마다 Keeper·모델(runtime)을 제한한다.
3. 권한 묶음을 만들어 여러 사람에게 붙인다.
4. 화면을 찾기 쉽게 하고 헷갈리지 않게 한다.

- 근거 기준: 코드는 main `463966b2f07` 에서 읽었다.
- 날짜는 운영자 현지 날짜(KST)다. 머리말의 `updated` 도 같다.
- 1과 4는 판단을 바꾸지 않아서 이 RFC 를 기다리지 않고 따로 PR 로 간다(§6 의 L0·L1).

## 0. 요약

- **[사실]** 판단하는 길은 둘이다. 도구 층은 역할 → 권한 10개 → 도구마다 필요한 권한 하나로 정한다. runtime 층은 grant·정책·범위의 교집합으로 정한다(§1).
- **[사실]** runtime 층은 이미 "모든 출처는 좁히기만 한다" 는 규칙으로 계산한다(`lib/auth/authz_decision.ml` `within_limits`). AWS 의 권한 경계(permission boundary)와 같은 모양이다.
- **[사실]** 남에게 runtime 을 쓰게 하는 `Runtime_grant.Delegated` 는 판단 함수만 읽는다. 만드는 코드는 없다. 만들어지는 grant 는 주인 자신의 `Self` 뿐이다(`lib/auth/authz_keeper_turn.ml:89`).
- **[결정]** 권한 묶음은 역할 위로 더 주지 않고 역할 안에서 좁히기만 한다(운영자, 12-05).
- **[결정]** 한 사람에 묶음은 하나다. `Delegated` grant 는 runtime 주인만 준다. 운영자 Keeper 를 사람별로 가르는 축은 두지 않는다. 묶음의 channel 은 늘 전부이고 화면에 보이지 않는다(운영자, 12-06, §8).
- **[결정]** 묶음은 역할이 Member 인 동안만 쓴다. Admin 으로 올려도 붙은 채 남고, 관리자를 거두면 다시 쓴다. 묶음을 지우는 409 는 지워지지 않은 사람(활성·비활성)을 센다(운영자, 12-06, §8).
- **[제안]** 권한 묶음(`Permission_set`)은 권한의 부분집합 하나와 `Authorization_scope` 하나를 담는다. Admin 이 만들고 사람에게 붙인다. 묶음이 없는 사람은 지금과 똑같다.
- **[제안]** 도구 층은 `역할의 권한 ∩ 묶음의 권한` 으로, runtime 층은 지금의 교집합에 묶음의 범위를 하나 더 넣어 판단한다. 새 판단 함수를 만들지 않는다. 도구 층의 집합은 인증할 때 한 번 만들고, 역할로 권한을 보는 네 자리(HTTP·MCP·여러 계정 binding·놀이방)가 같이 읽는다(§1.1, §2.3).
- **[제안]** 사람별 모델 제한은 두 가지를 붙여 만든다. 하나는 묶음 범위의 `runtimes` 이고, 다른 하나는 runtime 주인이 `Delegated` grant 를 주는 길이다(Q2).
- **[하지 않음]** JSON 정책 언어, 명시적 Deny, 조건문, 역할보다 큰 권한을 주는 묶음은 만들지 않는다(§5).

## 1. 지금 판단하는 길

### 1.1 도구 층

- 사람의 역할은 `Server_auth_context.effective_tool_role` 이 정한다. Admin 이 PAT 로 오면 Worker(=Member)로 내려간다(`lib/server/server_auth_context.ml:51`).
- 역할마다 권한 목록이 고정돼 있다(`lib/types/types_auth.ml` `permissions_for_role`).
  - Member(`Worker`): `CanReadState`, `CanAddTask`, `CanClaimTask`, `CanCompleteTask`, `CanBroadcast`, `CanVote`, `CanPlayMachine`.
  - Admin: Member 의 7개에 `CanInit`, `CanReset`, `CanAdmin` 을 더한다.
  - Player: `CanPlayMachine` 하나다.
- 도구마다 필요한 권한이 하나 있다(`Tool_catalog.registered_metadata`). catalog 에 없는 도구는 거절된다(`Auth.authorize_tool_for_principal`).
- PAT 는 이 위에서 좁히기만 한다. 권한을 effect 로 옮겨 PAT 범위의 `allowed_effects` 에 있는지 본다(`Auth.pat_effect_of_permission`). `CanInit`·`CanReset`·`CanAdmin` 은 PAT 로는 못 쓴다.
- 사람의 역할로 권한을 보는 자리는 넷이다(main `e8d47b81609` 에서 `git grep has_permission` 으로 센 9곳 중 판정하는 자리). 넷 다 `Masc_domain.has_permission 역할 권한` 을 부른다.
  - HTTP 경로(Dashboard·TUI): `Auth_gate.holds`(`lib/auth_gate.ml`). `Auth_gate.need_of` 가 경로마다 필요한 권한을 정하고 이 함수가 판정한다. 운영자 Keeper 읽기(`Server_auth_context.in_operator_keeper_pool`)도 이 함수로 `CanReadState` 를 본다.
  - MCP 도구: `Auth.authorize_permission_for_role` 와 `Auth.authorize_tool_for_principal`(`lib/mcp_server_eio_execute.ml`, `lib/mcp_server_eio_protocol.ml`). 이 경로의 `Auth.request_principal` 은 `Auth_gate.authenticated` 에서 만든다(`Auth.request_principal_of_auth_gate`).
  - 여러 계정 Dashboard binding: `Server_auth_context.multi_account_binding_active` 가 authz 상태에서 역할을 다시 정해 판정한다(machine stream, provider dispatch).
  - 놀이방 접속·갱신·행동: `Play_room_presence.permitted`(`lib/play/play_room_presence.ml`)가 `CanPlayMachine` 을 역할로 본다. 부르는 곳은 `Server_play_room_events.connect`·`renew`(SSE 클라이언트의 역할을 넘긴다)와 `Server_routes_http_routes_play_room.perform_http`(`~role`)다. Member 경로만 묶음과 닿는다. Player 에는 묶음을 붙이지 않는다.
- 판정이 아닌 자리도 하나 있다. L1 보기 API 의 `held` 표시(`lib/auth/login_member_routes.ml`)는 권한마다 역할이 가졌는지를 보여 준다. L3 에서 이 표시도 같은 집합을 읽는다(§4).
- 묶음과 닿지 않는 자리도 있다. `CanAdmin` 만 보는 자리(예: `verify_delete_session_owner`)는 바뀌지 않는다. Member 는 원래 `CanAdmin` 이 없고, 묶음은 Admin 에게 쓰이지 않는다(§2.2). Player 와 서비스 credential 에는 묶음을 붙이지 않는다.

### 1.2 runtime 층

Keeper 턴이 모델 계정(runtime)을 쓰는 판단은 `Authz_decision.allowed` 다. 순서는 그 `.mli` 에 적혀 있다.
이 RFC 와 닿는 조건은 셋이다.

- 맡긴 사람(initiator)과 실행하는 쪽(executor)이 각각 그 runtime 의 현재 grant 를 가진다.
- 정책(`Delegate_policy`)이 그 짝과 channel 을 덮는다. Keeper 를 만들 때 정책이 함께 생긴다(`Authz_keeper.make` 의 `turn_scope`).
- runtime·channel·요청한 effect 가 모든 제한의 교집합 안에 있다.

```ocaml
(* lib/auth/authz_decision.ml, within_limits *)
Authorization_scope.inter
  stored_scope
  (Authorization_scope.inter policy_scope (Pat_binding.scope pat_scope))
(* 그리고 effect 는 두 grant 의 allowed_effects 와도 교집합 *)
```

`Authorization_scope` 는 세 축이다. `runtimes`(어느 모델 계정), `channels`(직접·위임·예약 등 10가지), `allowed_effects`(도구 사용·모델 호출 등 10가지)다. `All` 은 교집합의 항등원이다.

### 1.3 사람에게 줄 수 있는 것과 없는 것

| 하고 싶은 것 | 지금 |
|---|---|
| 관리자로 올리기·거두기, 비활성화, 삭제 | 된다. `/api/v1/auth/members/<id>/…` 다섯(`lib/server/server_login_http.mli`, 처리는 `lib/auth/login_member_routes.ml`), Members 화면 |
| 초대할 때 역할 고르기 | 된다. Admin 이 보내는 초대는 Admin·Member·Player 중 하나다(`lib/auth/authz_invite_event.ml` `roles`). 로컬 운영자 경로는 Admin 초대만 보낸다(`lib/auth/authz_invite_state.ml` `apply`) |
| 내 토큰의 범위 좁히기 | 된다. PAT 의 runtime·channel·effect·만료 |
| 남의 권한을 역할 안에서 좁히기 | 안 된다 |
| 내 runtime 을 남이 쓰게 하기 | 판단은 읽지만 만드는 길이 없다(`Delegated` grant) |
| 운영자 Keeper 를 누가 읽나 | 설치 전체에 한 값이다. `[keeper_readers] operator_keepers = "admins" \| "everyone"`(#57302) |
| 이 사람이 이걸 할 수 있나 보기 | 화면도 API 도 없다 |

## 2. 권한 묶음

### 2.1 모양

```ocaml
module Permission_set : sig
  type t =
    { id : Permission_set_id.t
    ; name : Permission_set_name.t      (* 화면에 보이는 이름. 설치 안에서 하나 *)
    ; permissions : Permission.Set.t    (* 권한 10개의 부분집합 *)
    ; scope : Authorization_scope.t     (* runtimes × channels × allowed_effects; channels 는 늘 All *)
    }
end
```

- 묶음은 좁히기만 한다. 그래서 `permissions` 가 역할보다 넓어도 거절하지 않는다. 계산에서 교집합으로 잘린다.
- 이름 예: "읽기만"(`CanReadState` 하나), "Keeper 운영"(Member 권한 전부 + runtime 둘), "Claude 계정만"(권한은 Member 그대로, `runtimes` 하나).
  - `runtimes` 는 그 사람 자신의 runtime 도 좁힌다(§3.1). 「Claude 계정만」을 붙이면 그 사람이 가진 다른 runtime 도 쓰지 못한다.

### 2.2 붙이기

- 한 사람에게 묶음은 많아야 하나다(운영자 결정, 12-06). AWS 의 권한 경계도 사용자마다 하나다. 여럿을 붙이면 교집합인지 합집합인지 사람이 헷갈린다.
- 같은 묶음을 여러 사람에게 붙인다. 이것이 "그룹" 의 쓰임을 대신한다.
- Admin 에게는 붙이지 않는다. Admin 을 좁히고 싶으면 관리자를 거두고 Member 로 붙인다. 마지막 Admin 이 스스로 갇히는 길을 만들지 않으려는 것이다.
- Player 는 권한이 `CanPlayMachine` 하나라 좁힐 것이 없다. 붙이기를 거절한다.
- 붙인 뒤 역할이 바뀌면(운영자 결정, 12-06):
  - 묶음은 저장된 역할이 Member 인 동안만 쓴다. `effective_tool_role` 이 PAT 때문에 Admin 을 Worker 로 내린 경우는 Member 로 세지 않는다.
  - `grant-admin` 으로 올려도 붙이기는 그대로 남는다. Admin 인 동안에는 쓰지 않는다. 그래서 「읽기만」 묶음이 붙은 사람을 올려도 그 Admin 은 `CanAdmin` 을 잃지 않고, 스스로 묶음을 뗄 수 있다.
  - `revoke-admin` 으로 거두면 남아 있던 묶음을 다시 쓴다.
  - `grant-admin`·`revoke-admin` 은 묶음 기록을 쓰지 않는다. 역할 기록과 붙이기 기록이 각자 하나의 사실만 담는다.
  - 보기 API(§4)는 Admin 에게 붙은 묶음을 「붙어 있으나 Admin 이라 쓰지 않음」으로 보인다.

### 2.3 계산

- 도구 층: 저장된 역할이 Member 이고 묶음이 붙어 있으면 `허용 = permissions_for_role 역할 ∩ 묶음.permissions` 이다. 그 밖에는 지금과 같다(`permissions_for_role 역할`).
  - 이 집합은 요청을 인증할 때 한 번 만든다. `Auth_gate.authenticated` 가 그 집합을 담고, `Auth.request_principal` 은 만들 때 옮겨 받는다. 호출마다 묶음을 찾지 않는다.
  - 만드는 함수는 하나다. authz 상태, principal, 저장된 역할을 받아 집합을 낸다. `multi_account_binding_active` 도 이 함수를 부른다.
  - §1.1 의 네 자리는 `has_permission 역할 권한` 대신 이 집합을 읽는다. 놀이방은 `role` 대신 인증한 사람의 집합을 받는다. 한 자리만 바꾸면 그 길만 좁혀진다. 예를 들어 MCP 만 바꾸면 「읽기만」 묶음이 붙은 사람이 Dashboard 에서 Task 를 그대로 만든다.
- PAT 는 지금처럼 그 위에서 effect 로 한 번 더 좁힌다.
- runtime 층: `within_limits` 의 교집합에 `묶음.scope` 를 하나 더 넣는다. 출처는 맡긴 사람의 묶음이고, 맡긴 사람의 저장된 역할이 Member 일 때만 넣는다. 실행하는 Keeper 는 사람의 정책(`Delegate_policy`)으로 이미 좁혀진다.
- 거절 이유는 새로 하나 둔다. 도구 층은 `Forbidden { action = "<tool> (permission set <name> lacks <permission>)" }`, runtime 층은 지금의 `Runtime_out_of_scope`·`Channel_out_of_scope`·`Effects_out_of_scope` 를 그대로 쓴다. 다만 어느 출처가 잘랐는지 함께 적는다.
- 묶음을 바꾸면 그 뒤에 내리는 판단부터 바뀐다. 진행 중인 Keeper 턴은 턴 진입 시(`Runtime_account_access.admit_turn`)와 각 모델·CLI 호출 직전(`Keeper_turn_account.authorize*` → `Runtime_account_access.authorize*` → `Authz_keeper_turn.decide`)마다 `Authz_zone.read` 로 최신 스냅샷을 다시 읽어 판단하며, Person Keeper 의 도구 읽기(`Keeper_access.check_person_turn`)도 호출마다 최신 스냅샷을 읽는다. 이미 출발한 단일 모델 호출 1회만 끝까지 돌고, 다음 라운드·다음 시도부터 바뀐 묶음이 적용된다.

### 2.4 기록

권한을 정하는 사실이라 재시작 뒤에도 남아야 한다. authz 로그에 기록 종류 둘을 더한다.

| 기록 종류 | 내용 | 쓰는 사람 |
|---|---|---|
| `Permission_set` | 만들기·고치기·지우기. 고치기는 새 판으로 바꾸고, 지우기는 붙은 사람이 없을 때만 된다 | Admin |
| `Permission_set_attachment` | 사람 ↔ 묶음 붙이기·떼기 | Admin |

- 지우는 묶음이 아직 붙어 있으면 409 로 거절한다. 붙은 사람을 먼저 떼게 한다.
  - 「붙은 사람」은 지워지지 않은 사람이다. 활성인 사람과 비활성인 사람을 모두 센다(운영자 결정, 12-06). 비활성은 `enable` 로 되돌릴 수 있어서, 그 사이에 묶음이 지워지면 다시 켠 사람이 역할 전체로 넓어지기 때문이다.
  - 사람을 지우면(`Principal` 의 `Deleted`) 그 사람의 붙이기는 replay 에서 함께 사라진다. 떼기 기록을 따로 쓰지 않는다. 같은 id 로 다시 들어와도 옛 묶음이 붙지 않는다.
- 옛 빌드는 이 두 종류를 모른다. 이 기록이 든 로그를 옛 빌드로 열면 시작하지 않는다. changelog 의 `Fresh state required` 에 적는다.

## 3. 사람별 Keeper·모델 제한

### 3.1 모델(runtime)

두 길이 있고, 하는 일이 다르다.

- **묶음의 `scope.runtimes`**: 이 사람이 쓸 수 있는 runtime 을 좁힌다. 자기 runtime 도 포함해서 좁힌다.
- **`Delegated` grant**: 이 사람이 남의 runtime 을 쓰게 한다. 판단은 이미 읽는다. 만드는 쪽만 없다.
  - 주는 사람: runtime 주인만(운영자 결정, 12-06). Admin 도 자기 runtime 만 남에게 준다. 남의 runtime 을 주면 주인이 모르는 사이에 주인의 구독 사용량이 남에게 쓰이기 때문이다.
  - 담는 것: grantee, `allowed_effects`, 만료(없으면 거둘 때까지).
  - grantee 는 사람(`Principal.Human`)이다. Keeper 턴은 주인 사람의 grant 로 돈다. 오늘의 `self_grant` 도 사람에게만 답한다(`lib/auth/authz_keeper_turn.ml` `self_grant`). §2.3 의 「맡긴 사람의 묶음」도 그 주인 사람의 묶음이다.
  - 거두기: 지금의 `Permission_revocation` 기록으로 거둔다. 이 기록은 거둘 대상으로 `Subject.Grant` 를 담는다(`lib/auth/authz_record.ml` `Kind`).
  - API: `POST /api/v1/auth/runtimes/<id>/grants`, `DELETE …/grants/<grant_id>`.

### 3.2 Keeper

- 자기 Keeper 는 지금처럼 주인이 쓴다. 묶음이 그 Keeper 턴의 runtime·effect 를 좁힌다(§2.3).
- 운영자 Keeper 를 누가 읽는지는 지금 설치 전체에 한 값(#57302)이다. 사람별로 가르려면 범위에 축이 하나 더 필요하다(`keepers`). 이 RFC 는 그 축을 더하지 않는다(운영자 결정, 12-06). 묶음에서 `CanReadState` 를 빼면 운영자 Keeper 를 포함한 상태 읽기가 막힌다. 특정 Keeper 만 골라 열어야 하는 쓰임이 생기면 그때 축을 더한다.

## 4. 보기

L1 이 이 RFC 보다 먼저 들어간다. 지금 판단을 그대로 보여 준다.

- `GET /api/v1/auth/members/<id>/access` (Admin, #57355): 역할, 행동할 수 있는지(`acts`), 권한 10개마다 역할이 가졌는지와 그 권한이 필요한 도구 이름, 가진 runtime 과 Self grant 의 effect, 가진 Keeper, 열린 PAT 수.
- `GET /api/v1/auth/members/<id>/access?tool=<name>`: 그 도구를 쓸 수 있는지와 이유. 답은 실제 판단 함수(`Auth.authorize_tool_for_principal`)가 낸다. 화면이 따로 계산하지 않는다.
- 묶음이 들어오면(L3) 같은 답에 붙은 묶음과, 묶음이 자른 권한을 더한다. 권한마다의 `held` 도 역할 대신 §2.3 의 집합을 읽는다.

## 5. 하지 않는 것

- **JSON 정책 언어**: 사람 몇 명이 쓰는 설치에 문법과 평가 순서를 들이면 사람이 판단을 읽지 못한다. 묶음은 고정된 칸 둘(권한, 범위)이다.
- **명시적 Deny**: 좁히기만 하는 계산에서는 "빼기" 가 곧 Deny 다. 따로 두면 Allow 와 Deny 의 우선순위가 생긴다.
- **조건문**(시간·IP 등): 쓰임이 나오지 않았다.
- **역할보다 큰 권한**: 운영자 결정(12-05)이다. Member 가 초대해야 하면 관리자로 올린다.
- **리소스 이름 체계(ARN)**: runtime 은 이미 id 가 있다. 다른 리소스를 묶음에 넣을 쓰임이 나오면 축을 하나씩 더한다.

## 6. 층

| 층 | 내용 | 판단 바뀜 | 기다리는 것 |
|---|---|---|---|
| L0 | Account 화면 찾기·문구, 옛 계정 화면 코드(`dashboard/src/accounts`) 정리 | 없음 | — |
| L1 | §4 보기 API 와 Members 화면 펼침 | 없음 | — |
| L2 | `Permission_set`·`Permission_set_attachment` 기록, 저장·replay, Admin API | 없음(기록만) | 이 RFC |
| L3 | 도구 층 계산(§2.3), 거절 문구, 보기 API 에 묶음 | 있음 | L2 |
| L4 | runtime 층 계산(§2.3) | 있음 | L2 |
| L5 | `Delegated` grant 만드는 API·거두기(§3.1) | 있음(남의 runtime 을 쓰게 됨) | 이 RFC |
| L6 | 묶음 화면: 만들기·고치기·붙이기, 사람 행에 묶음 표시 | 없음 | L2·L3 |

- L3·L4 는 각각 "묶음이 붙은 사람만 판단이 바뀐다" 를 시험으로 보인다. 묶음이 없는 사람의 판단이 그대로인지도 같은 시험에서 확인한다.
- L3 의 시험은 §1.1 의 네 자리를 모두 지난다. MCP `tools/call` 하나, HTTP 경로 하나(예: Dashboard 에서 Task 만들기), 운영자 Keeper 읽기 하나(`operator_keepers = "everyone"` 에서 `CanReadState` 를 뺀 묶음), 놀이방 행동 하나(`CanPlayMachine` 을 뺀 묶음)를 넣는다.
- L3 는 묶음이 붙은 Member 를 Admin 으로 올리면 좁힘이 풀리고, 관리자를 거두면 좁힘이 돌아오는지도 시험한다. L2 는 비활성인 사람에게 붙은 묶음을 지우면 409 인지, 지운 사람의 붙이기가 replay 뒤에 남지 않는지 시험한다.
- L5 는 grant 를 받은 사람이 받은 runtime 만 쓰고 다른 runtime 은 못 쓰는지, 거둔 뒤에는 못 쓰는지 시험으로 확인한다.

## 7. 헌법과 대조

- `<gates>`(`docs/constitution.xml`): "하드 게이팅을 기본으로 고려하지 않는다." 묶음은 Admin 이 붙일 때만 작동한다. 묶음이 없으면 판단은 지금과 같다.
- 아래 두 기준은 헌법이 아니라 운영자의 작업 지침이다. 이 저장소에는 다른 RFC 가 옮겨 적은 문장으로 있다(`docs/rfc/RFC-keeper-world-state-shows-open-work.md`, `docs/rfc/RFC-every-durable-store-has-one-boot-policy.md`, `docs/rfc/RFC-workspace-documents-are-written-together.md`).
  - 새 상태를 더하는 조건: "없으면 durable truth 가 손상될 때만." 묶음과 붙이기는 권한을 정하는 사실이다. 메모리에만 두면 재시작한 뒤 좁혔던 사람이 다시 넓어진다. 그래서 authz 로그에 둔다.
  - "가시성은 authority 가 아니라 projection." L1 의 보기 API 는 판단 함수의 답을 옮길 뿐, 따로 저장하지 않는다.

## 8. 정한 것 (운영자, 12-06)

열린 질문 여섯을 운영자가 정했다. Q5·Q6 은 리뷰에서 나온 빈칸이다.

- **Q1. 한 사람에 묶음 몇 개?** 하나. 여럿이면 교집합이라 붙일수록 줄어들어, 붙일수록 늘어나는 AWS 그룹과 반대로 읽힌다.
- **Q2. 남의 runtime grant 는 누가 주나?** runtime 주인만. Admin 도 자기 runtime 만 준다.
- **Q3. 운영자 Keeper 를 사람별로 가르나?** 지금은 가르지 않는다. `CanReadState` 를 빼는 것으로 읽기를 막는다.
- **Q4. channel 을 화면에 보이나?** 보이지 않는다. 묶음의 `channels` 는 늘 `All` 이다. Admin API 도 channel 을 받지 않는다.
- **Q5. 묶음이 붙은 Member 를 Admin 으로 올리면?** 붙인 채 두고, Admin 인 동안 쓰지 않는다. 관리자를 거두면 다시 쓴다. 올릴 때 떼는 안은 `grant-admin` 이 기록 둘을 쓰게 되고, 거둘 때 좁힘을 다시 붙여야 해서 고르지 않았다(§2.2).
- **Q6. 묶음을 지우는 409 는 누구를 세나?** 지워지지 않은 사람 모두다. 활성인 사람만 세면, 비활성인 사람을 다시 켤 때 그 사람이 역할 전체로 넓어진다(§2.4).

## 9. 재지 못한 것

- 역할로 권한을 보는 자리(§1.1)는 main `e8d47b81609` 에서 `git grep -n has_permission -- lib bin` 으로 셌다(`types_auth` 의 정의와 `runtime_antigravity` 의 같은 이름 함수는 뺐다). 9곳 중 판정 자리가 넷, `CanAdmin` 만 보는 자리가 하나, 보기 표시가 하나다. L3 를 시작할 때 같은 명령으로 다시 센다.

- 운영 설치에 지금 몇 명이 들어와 있는지 세지 않았다. 셀 때는 Admin 세션으로 `GET /api/v1/auth/members` 를 읽는다.
- 권한마다 도구가 몇 개인지 세지 않았다. catalog 는 실행 중에 도구 정의를 모아 만들어져 소스만으로 세기 어렵다. L1 의 보기 API 가 이 수를 답한다.
