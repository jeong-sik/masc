---
rfc: "operator-keeper-runtime-over-mcp"
title: "운영자 Keeper 의 런타임을 MCP 로 바꾼다"
status: Draft
created: 2026-12-21
updated: 2026-12-21
author: claude
related: ["keeper-events-reach-their-readers"]
---

# RFC operator-keeper-runtime-over-mcp: 운영자 Keeper 의 런타임을 MCP 로 바꾼다

- 상태: Draft. 권한(D1)은 운영자가 정했다(2026-12-21).
- 코드 기준: main `d925bed1984` (2026-12-21).
- 경위: 12-21 운영자가 Discord Keeper 셋(madeof-lead, madeof-story, sangsu)을 다른 계정의 런타임으로 옮기라고 했다. MCP 에는 그 길이 없었다. 그래서 세션이 운영자 브라우저 세션 파일로 runtime.toml 원문 저장 API 를 직접 불렀다. 운영자는 MCP 로 길을 내자고 했다.

## 0. 요약

운영자 Keeper 의 런타임 배정을 MCP 도구 하나로 바꾼다.

- 도구는 CanAdmin 이 아니라 Keeper 단위 판정(`Operator_admin`)으로 막는다. 운영자 PAT 는 통과하고, 사람 Keeper 와 남의 PAT 는 거절된다.
- 저장은 대시보드와 같은 writer 를 쓴다. 저장 뒤에 하는 일(Skill snapshot 반영, 감사 기록)은 HTTP 길과 도구가 같은 함수로 한다.

## 1. 지금

1. 배정은 runtime.toml `[runtime.assignments]` 의 `<keeper> = "<runtime id 또는 lane id>"` 줄이다. 둘 중 무엇도 아닌 값은 설정 검증에서 거절된다(`Runtime.load_list`, `lib/runtime/runtime.mli:388`).
2. 배정을 바꾸는 HTTP 길은 둘이고, 둘 다 CanAdmin 이다(`lib/server/server_routes_http_routes_runtime_config.ml:612-624`).
   - `POST /api/v1/runtime/config/assignment`: 대시보드 런타임 화면이 부른다(`dashboard/src/workspaces/runtime/lanes-tab.ts` `handleSaveAssignment`).
   - `POST /api/v1/runtime/config/raw`: 원문 저장.
3. PAT 는 CanAdmin 을 받지 않는다(`Auth.pat_effect_of_permission`, `lib/auth/auth.ml:123`). MCP 도구 문도 같은 규칙으로 판정한다(`Auth.authorize_tool_for_principal`). 그래서 `admin_tool` 인 `masc_keeper_up`, `masc_keeper_down`, `masc_keeper_clear` 도 PAT 로는 부를 수 없다.
4. D7(RFC keeper-events-reach-their-readers)은 Keeper 단위 판정에서 PAT 에 길을 열었다.
   - 주인이 Admin 이고 scope 가 `manage_operator_keeper` 를 이름으로 적으면, 그 PAT 는 운영자 Keeper 를 Admin 세션처럼 다룬다(`Keeper_access.pat_operates_operator_keepers`, `lib/keeper_access.ml:117`).
   - 쓰기 범위(`Private_mutate`, `Sandbox_or_stop`, `Operator_admin`)는 `manage_own_keeper` 도 요구한다.
   - `masc mcp-config` 가 만드는 운영자 PAT 는 두 효과를 다 가진다(`Authz_local_operator.mcp_pat_scope`).
   - 이 길로 `masc_keeper_msg`(`Private_mutate`, CanBroadcast)는 MCP 에서 부를 수 있다.
5. 사람 Keeper 는 `masc_my_keeper_assign` 으로 바꾼다. 운영자 Keeper 는 그 도구에 보이지 않는다.
6. writer 는 이미 있다.
   - `Runtime.set_runtime_id_for_keeper` 와 `Runtime.set_keeper_assignment_if_revision` 은 같은 transaction(`with_keeper_assignment_transaction`)과 `commit_keeper_assignment` 를 쓴다.
   - 설정을 검증하고 원자적으로 쓰고 배정 캐시를 갱신한다. 런타임 catalogue 를 publish 하면 대시보드 명단 갱신 신호가 나간다(`Server_runtime_assignment_broadcast`).
   - `set_runtime_id_for_keeper` 는 지금 시험만 부른다.
7. HTTP 길은 저장한 뒤 두 가지를 더 한다(`Server_runtime_config_editor.respond_runtime_config_commit`).
   - Skill snapshot 반영: `Server_skill_snapshot_runtime.apply_commit`. 이 모듈은 `lib/server` 밖에 있다.
   - 감사 기록: `Audit_log.RuntimeConfigWrite`. operation 타입(`Runtime_config_assignment`)과 상세 JSON 은 `lib/server` 안에 있다.
8. MCP 로 지금 배정을 읽는 길은 `masc_keeper_status` 의 `context_budget.runtime_id` 하나다. 선언된 런타임 목록을 읽는 MCP 도구는 없다.

## 2. 결정

### D1. 권한은 Keeper 단위 판정이 정한다

운영자가 정했다(2026-12-21).

- 도구 목록 행: `Names_keeper { argument = "name"; scope = Operator_admin }`, 도구 권한은 `broadcast_tool`. `masc_keeper_msg` 와 같은 문이다.
- 통과한다:
  - Admin 브라우저 세션.
  - 주인이 Admin 이고 scope 에 `manage_operator_keeper` 와 `manage_own_keeper` 가 있는 PAT.
- 거절한다:
  - 사람 Keeper 이름. `Operator_admin` 은 사람 Keeper 에 늘 거짓이다.
  - 주인이 Admin 이 아닌 PAT, 두 효과 중 하나라도 없는 PAT.
- Keeper 턴 도구 표면에는 넣지 않는다. 운영자 Keeper 의 턴은 운영자 Keeper 에 `Operator_admin` 이 참이다(`Keeper_access.check_operator_turn`). 넣으면 Keeper 가 자기를 다른 유료 계정으로 옮길 수 있다. 계정을 고르는 일은 운영자가 한다.
- 다른 후보와 버린 이유:
  - 새 PAT 효과(`manage_runtime_assignment`): 발급, 문서, 시험할 곳이 늘어난다. 운영자 PAT 는 이미 운영자 Keeper 를 모두 다룬다.
  - 대시보드만 쓰기: 운영자가 MCP 길을 원했다. 12-11 Slack bind 도구(#58428)를 닫은 결정과 다르다. 그 도구는 CanAdmin 이라 아무도 부를 수 없었다.
- 대가: 운영자 PAT 가 새면, 운영자 Keeper 를 runtime.toml 에 이미 선언된 다른 런타임(다른 유료 계정 포함)으로 옮길 수 있다. 같은 PAT 로 오늘도 운영자 Keeper 에 메시지를 보내 턴을 돌릴 수 있다.

### D2. 도구 모양

- 이름: `masc_keeper_runtime_assign`. 공개 MCP 표면(`Tool_catalog_surfaces.public_mcp_surface_tools`)에 넣는다.
- 인자: `name`(운영자 Keeper), `runtime_id`(runtime id 또는 lane id, `[runtime.assignments]` 가 받는 값).
- 쓰기 전에 공개된 catalogue 에서 `runtime_id` 를 runtime id 와 lane id 로 찾는다. 없으면 쓰지 않고 `unknown_runtime` 으로 거절하고, 선언된 runtime id 와 lane id 목록을 싣는다. 목록을 읽는 다른 MCP 도구가 없어서다. writer 의 검증 오류 글자를 분류하지 않는다.
- 성공 응답: `keeper`, `previous`(명시 배정이 없으면 null), `runtime_id`, `applied`. 이미 같은 값이면 쓰지 않고 `applied = false` 다.
- 비교 없이 쓴다(`set_runtime_id_for_keeper`). 같은 Keeper 를 두 곳에서 동시에 바꾸면 나중 쓰기가 남는다. 대시보드처럼 파일 전체 revision 을 받으면, 다른 키가 바뀔 때마다 MCP 호출이 충돌한다.
- writer 가 잠금 안에서 파일을 다시 읽고 그 Keeper 줄만 바꾸는지는 층 2 시험으로 확인한다. 다른 줄이 사라지면 이 결정을 다시 연다.

### D3. 저장 뒤 일은 한 함수가 한다

- Skill snapshot 반영과 감사 기록을 `lib/server` 밖 함수 하나로 옮긴다. HTTP 길과 도구가 그 함수를 부른다. HTTP 응답 JSON 만 서버에 남는다.
- 감사 operation 타입과 상세 JSON 을 만드는 함수도 같이 내린다. 도구는 HTTP 길과 같은 operation(`Runtime_config_assignment`)으로 기록한다.
- 도구가 따로 감사와 Skill 반영을 쓰면 같은 일이 두 곳에 생기고, 한쪽만 고치는 일이 생긴다.

## 3. 하지 않는 것

- 선언된 런타임 목록을 읽는 도구. `unknown_runtime` 거절의 목록으로 충분한지 써 본 뒤 정한다.
- 배정 해제, `[runtime].default` 바꾸기, lane 정의 바꾸기.
- `masc_keeper_up`, `down`, `clear` 를 PAT 에 여는 일. 같은 질문이지만 이 RFC 밖이다.

## 4. 시험

- 권한은 `tools/call` 인증을 지나는 시험으로 본다. `Tool_misc.dispatch` 를 바로 부르면 권한 문을 건너뛴다(#58428 의 교훈).
  - 주인이 Admin 이고 두 효과를 가진 PAT: 통과.
  - `manage_operator_keeper` 가 없는 PAT, 주인이 Admin 이 아닌 PAT: 거절.
  - 사람 Keeper 이름: 거절.
  - Keeper 턴 도구 표면에 도구가 없다.
- 쓰기는 임시 runtime.toml 로 본다.
  - 그 Keeper 줄만 바뀌고 다른 줄은 그대로다.
  - 같은 값이면 `applied = false` 이고 파일 revision 이 그대로다.
  - 없는 id 는 `unknown_runtime` 과 목록을 돌려주고 파일은 그대로다.
- 저장 뒤: 감사 기록 한 줄이 HTTP 길과 같은 operation 으로 남는다.

## 5. 층

1. 저장 뒤 함수를 내린다. 동작은 그대로이고 HTTP 길만 옮긴다.
2. 도구, 시험, `config/tools/masc_keeper_runtime_assign.toml`, changelog.

## 6. 배포 뒤 확인

- 운영자 PAT 세션에서 madeof-story 를 지금 런타임으로 한 번 배정한다. `applied = false` 가 나와야 한다.
- 다른 런타임으로 바꿨다가 되돌리는 확인은 운영자 승인 뒤에 한다.
