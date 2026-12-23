---
rfc: "operator-keeper-runtime-over-mcp"
title: "운영자 Keeper 의 런타임을 MCP 로 바꾼다"
status: Draft
created: 2026-12-21
updated: 2026-12-23
author: claude
related: ["keeper-events-reach-their-readers"]
---

# RFC operator-keeper-runtime-over-mcp: 운영자 Keeper 의 런타임을 MCP 로 바꾼다

- 상태: Draft. 권한(D1)은 운영자가 정했다(2026-12-21).
- 코드 기준: main `d925bed1984` (2026-12-21). 결론을 모르는 검토자가 §1 과 §2 를 코드로 반박했고, 틀린 곳(배정을 쓰는 길의 수, 저장 뒤 함수를 내릴 수 있다는 전제, 이전 배정 읽기)은 고쳤다.
- 경위: 12-21 운영자가 Discord Keeper 셋(madeof-lead, madeof-story, sangsu)을 다른 계정의 런타임으로 옮기라고 했다. MCP 에는 그 길이 없었다. 그래서 세션이 운영자 브라우저 세션 파일로 runtime.toml 원문 저장 API 를 직접 불렀다. 운영자는 MCP 로 길을 내자고 했다.

## 0. 요약

운영자 Keeper 의 런타임 배정을 MCP 도구 하나로 바꾼다.

- 도구는 CanAdmin 이 아니라 Keeper 단위 판정(`Operator_admin`)으로 막는다. 운영자 PAT 는 통과하고, 사람 Keeper 와 남의 PAT 는 거절된다.
- 저장은 `masc_keeper_up` 의 `runtime_id` 와 같은 transaction 과 commit 을 쓴다. 쓰기 전에 그 Keeper 가 고를 수 있는 값인지 타입으로 확인한다.
- 도구는 결과마다 감사 기록을 한 줄 남긴다.

## 1. 지금

1. 배정은 runtime.toml `[runtime.assignments]` 의 `<keeper> = "<순서 이름>"` 줄이다. 런타임 id 도 받는다. 둘 중 무엇도 아닌 값은 설정 검증에서 거절된다(`Runtime.load_list`, `lib/runtime/runtime.mli:388`).
2. 배정을 쓰는 길은 모두 CanAdmin 이다.
   - `POST /api/v1/runtime/models`: 「모델」 화면이 부른다(`lib/server/server_routes_http_routes_runtime_models.ml`).
   - `POST /api/v1/runtime/config/assignment`: Keeper 하나의 배정을 쓴다. 부르는 화면은 없다(`lib/server/server_routes_http_routes_runtime_config.ml`).
   - `POST /api/v1/runtime/config/raw`: 원문 저장(`lib/server/server_routes_http_routes_runtime_config.ml`).
   - `masc_keeper_up` 의 `runtime_id` 인자: Keeper 설정 transaction 안에서 `Runtime.commit_keeper_assignment` 로 쓴다(`lib/keeper/keeper_turn_up_config_persistence.ml:808`).
   - 대시보드 Keeper 설정 저장의 `Field_runtime_id`(`lib/server/server_dashboard_http_keeper_api_post.ml:783`): 위와 같은 길이다.
   - 저장 뒤 Skill snapshot 반영(`Server_skill_snapshot_runtime.apply_commit`)과 감사 기록(`Audit_log.RuntimeConfigWrite`)은 `/api/v1/runtime/` 아래의 길만 한다. 둘 다 `lib/server`(dune 라이브러리 `masc_server`, `include_subdirs no`) 안의 `Server_runtime_config_editor` 가 서버 상태를 받아 한다.
3. PAT 는 CanAdmin 을 받지 않는다(`Auth.pat_effect_of_permission`, `lib/auth/auth.ml:123`). MCP 도구 문도 같은 규칙으로 판정한다(`Auth.authorize_tool_for_principal`). 그래서 `admin_tool` 인 `masc_keeper_up`, `masc_keeper_down`, `masc_keeper_clear` 도 PAT 로는 부를 수 없다. `/mcp/operator` 는 모든 도구에 CanAdmin 을 물어서, PAT 는 `/mcp` 로만 들어온다(`lib/mcp_server_eio_execute.ml:278`).
4. D7(RFC keeper-events-reach-their-readers)은 Keeper 단위 판정에서 PAT 에 길을 열었다.
   - 주인이 Admin 이고 scope 가 `manage_operator_keeper` 를 이름으로 적으면, 그 PAT 는 운영자 Keeper 를 Admin 세션처럼 다룬다(`Keeper_access.pat_operates_operator_keepers`, `lib/keeper_access.ml:117`).
   - 쓰기 범위(`Private_mutate`, `Sandbox_or_stop`, `Operator_admin`)는 `manage_own_keeper` 도 요구한다.
   - `masc mcp-config` 가 만드는 운영자 PAT 는 두 효과를 다 가진다(`Authz_local_operator.mcp_pat_scope`).
   - 이 길로 `masc_keeper_msg`(`Private_mutate`, CanBroadcast)는 MCP 에서 부를 수 있다.
5. 사람 Keeper 는 `masc_my_keeper_assign` 으로 바꾼다. 운영자 Keeper 는 그 도구에 보이지 않는다.
6. transaction 과 commit 은 이미 있다.
   - `Runtime.with_keeper_assignment_transaction` 은 runtime.toml 잠금을 잡고 파일을 다시 읽는다. Keeper 설정 journal 이 풀리지 않았으면 잠금을 거절한다.
   - 그 안에서 `Runtime.keeper_assignment_revision` 이 지금 배정을, `Runtime.commit_keeper_assignment` 가 새 배정을 쓴다.
   - commit 은 그 Keeper 줄만 바꾼다. 다른 배정이 달라지는 편집은 거절한다(`lib/runtime/runtime_config_text.ml:52-59`).
   - commit 은 설정을 검증하고 원자적으로 쓰고 catalogue 를 publish 한다. publish 를 보고 대시보드 명단 갱신 신호가 나간다(`Server_runtime_assignment_broadcast`).
7. 값이 그 Keeper 에 맞는지는 `Runtime.resolve_assignment_for_keeper` 가 타입으로 답한다(`lib/runtime/runtime.mli:908`).
   - `` `Lane `` 은 고를 수 있는 값, `` `Unavailable `` 은 선언은 됐지만 모델 카탈로그 행이 없는 값, `` `Missing `` 은 선언되지 않았거나 그 Keeper 의 범위 밖인 값이다.
   - 운영자 Keeper 에는 사람의 런타임이 `` `Missing `` 이다.
   - 고를 수 있는 값은 `Runtime.lanes`(순서의 이름)와 `Runtime.get_runtime_ids`(런타임 id)로 읽는다.
8. MCP 로 지금 배정을 읽는 길은 `masc_keeper_status` 의 `context_budget.runtime_id` 하나다. 선언된 런타임 목록을 읽는 MCP 도구는 없다.
9. 공개 MCP 도구는 권한 거절에 MCP 감사 기록을 남기지 않는다(`lib/mcp_server_eio_execute.ml:228`, 공개가 아닌 도구만 남긴다).

## 2. 결정

### D1. 권한은 Keeper 단위 판정이 정한다

운영자가 정했다(2026-12-21).

- 도구 목록 행: `Names_keeper { argument = "name"; scope = Operator_admin }`, 도구 권한은 `broadcast_tool`. `masc_keeper_msg` 와 같은 문이다.
- 통과한다:
  - Admin 브라우저 세션.
  - 주인이 Admin 이고 scope 가 `use_tool`, `manage_operator_keeper`, `manage_own_keeper` 를 이름으로 적은 PAT. `use_tool` 은 도구 문(CanBroadcast)이 묻고, 나머지 둘은 Keeper 판정이 묻는다. scope `All` 은 이름으로 적은 것이 아니라서 통과하지 못한다.
- 거절한다:
  - 사람 Keeper 이름. `Operator_admin` 은 사람 Keeper 에 늘 거짓이다.
  - 주인이 Admin 이 아닌 PAT, 두 효과 중 하나라도 없는 PAT.
- Keeper 모델에는 내보내지 않는다. 운영자 Keeper 의 턴은 모든 운영자 Keeper 에 `Operator_admin` 이 참이다(`Keeper_access.check_operator_turn`, `lib/keeper_access.ml:193`). 모델이 부를 수 있으면 어느 운영자 Keeper 든 자기와 다른 운영자 Keeper 를 다른 유료 계정으로 옮길 수 있다. 계정을 고르는 일은 운영자가 한다.
  - descriptor 는 형제 도구(`masc_keeper_up`)처럼 `Operator_only` 로 둔다. Keeper 표면의 모든 도구에 descriptor 하나를 요구하는 무결성 시험이 있고, `Operator_only` 는 모델에 이름을 주지 않는다.
  - Keeper 턴 디스패처(`Keeper_dispatch_ref`)는 이 도구 이름을 받으면 정책 거절을 돌려준다.
- 다른 후보와 버린 이유:
  - 새 PAT 효과(`manage_runtime_assignment`): 발급, 문서, 시험할 곳이 늘어난다. 운영자 PAT 는 이미 운영자 Keeper 를 모두 다룬다.
  - 대시보드만 쓰기: 운영자가 MCP 길을 원했다. 12-11 Slack bind 도구(#58428)를 닫은 결정과 다르다. 그 도구는 CanAdmin 이라 아무도 부를 수 없었다.
- 대가: 운영자 PAT 가 새면, 운영자 Keeper 를 runtime.toml 에 이미 선언된 다른 런타임(다른 유료 계정 포함)으로 옮길 수 있다. 같은 PAT 로 오늘도 운영자 Keeper 에 메시지를 보내 턴을 돌릴 수 있다.

### D2. 도구 모양

- 이름: `masc_keeper_runtime_assign`. 공개 MCP 표면(`Tool_catalog_surfaces.public_mcp_surface_tools`)에 넣는다.
- 인자: `name`(운영자 Keeper), `runtime_id`(`[runtime.assignments]` 가 받는 값. 순서의 이름이나 런타임 id 다).
- handler 는 Keeper 판정이 넘긴 이름(`judged_keeper`)만 쓴다. 판정이 이름을 넘기지 않으면(`name` 이 빠진 호출) 거절한다.
- 쓰기 전에 `resolve_assignment_for_keeper ~keeper_name runtime_id` 로 확인한다.
  - `` `Lane `` 이면 쓴다.
  - `` `Unavailable `` 이면 쓰지 않고 `runtime_unavailable` 로 거절한다.
  - `` `Missing `` 이면 쓰지 않고 `unknown_runtime` 으로 거절한다. 응답에 그 Keeper 가 고를 수 있는 값의 목록을 싣는다. 목록은 `lanes` 와 `get_runtime_ids` 의 id 중 같은 함수가 `` `Lane `` 으로 답한 것이다. 목록을 읽는 다른 MCP 도구가 없어서다.
  - writer 의 검증 오류 글자를 분류하지 않는다.
- 쓰기는 `with_keeper_assignment_transaction` 안에서 한다. 같은 transaction 에서 `keeper_assignment_revision` 으로 이전 배정을 읽고 `commit_keeper_assignment` 로 쓴다. `masc_keeper_up` 과 같은 길이다.
- 성공 응답: `keeper`, `previous`(명시 배정이 없으면 null), `runtime_id`, `applied`. 이미 같은 값이면 commit 이 `Assignment_unchanged` 로 답하고 `applied = false` 다.
- 비교 없이 쓴다. 같은 Keeper 를 두 곳에서 동시에 바꾸면 나중 쓰기가 남는다. 대시보드처럼 파일 전체 revision 을 받으면, 다른 키가 바뀔 때마다 MCP 호출이 충돌한다. 다른 Keeper 의 줄은 commit 이 지킨다(§1-6).

### D3. 저장 뒤 일

- Skill snapshot 은 다시 내지 않는다. 배정 줄은 Skill 선언이 아니다. 같은 commit 을 쓰는 `masc_keeper_up` 과 대시보드 Keeper 설정 저장도 내지 않는다(§1-2).
- 감사 기록은 도구가 남긴다. handler 에 닿은 호출마다 `Audit_log.RuntimeConfigWrite` 한 줄이다.
  - 상세: `keeper`, `previous`, `runtime_id`, 결과(`committed`, `unchanged`, `unknown_runtime`, `runtime_unavailable`, 쓰기 실패).
  - `Audit_log.log_action` 은 `Workspace.config` 를 받아서 도구 문맥에서 부를 수 있다.
- handler 에 닿기 전 권한 거절은 감사 기록이 없다. `masc_keeper_msg` 와 같다(§1-9).
- 처음 안은 HTTP 길의 저장 뒤 함수를 `lib/server` 밖으로 내려 같이 쓰는 것이었다. 내리려면 서버 상태와 서버 전용 모듈(`Server_dashboard_runtime_request`, `Server_skill_write_audit`)까지 갈라야 한다. 같은 commit 을 쓰는 다른 두 길도 그 함수를 쓰지 않으므로 하나로 모이지도 않는다.

## 3. 하지 않는 것

- 선언된 런타임 목록을 읽는 도구. `unknown_runtime` 거절의 목록으로 충분한지 써 본 뒤 정한다.
- 배정을 쓰는 길마다 다른 저장 뒤 일(Skill snapshot, 감사)을 하나로 맞추기. 지금은 `/api/v1/runtime/` 아래의 길만 둘 다 한다.
- 배정 해제, `[runtime].default` 바꾸기, 순서 고치기. 「모델」 화면이 한다.
- `masc_keeper_up`, `down`, `clear` 를 PAT 에 여는 일. 같은 질문이지만 이 RFC 밖이다.

## 4. 시험

- 권한은 `tools/call` 인증을 지나는 시험으로 본다. `Tool_misc.dispatch` 를 바로 부르면 권한 문을 건너뛴다(#58428 의 교훈).
  - 지금은 MCP `tools/call` 의 Keeper 칸 판정(`Keeper_tool_access.judge_tool_call`)을 지나는 시험이 없다. 그 뼈대부터 만든다.
  - 주인이 Admin 이고 세 효과를 가진 PAT: 통과.
  - `manage_operator_keeper` 가 없는 PAT, scope 가 `All` 인 PAT, 주인이 Admin 이 아닌 PAT: 거절.
  - 사람 Keeper 이름: 거절. 판정 시험용 대역(`Test_operator_access`)은 모든 이름을 운영자 Keeper 로 보므로, 사람 Keeper 가 있는 계정 구역을 만든다.
  - `name` 이 빠진 호출: 거절.
  - Keeper 모델에 도구 이름이 나가지 않고, Keeper 턴이 부르면 거절된다.
- 쓰기는 임시 runtime.toml 로 본다.
  - 그 Keeper 줄만 바뀌고 다른 줄은 그대로다.
  - 같은 값이면 `applied = false` 이고 파일 revision 이 그대로다.
  - 없는 id 는 `unknown_runtime` 과 목록을 돌려주고 파일은 그대로다. 목록에 사람의 런타임이 없다.
  - 모델 카탈로그 행이 없는 id 는 `runtime_unavailable` 이고 파일은 그대로다.
- 감사: 결과마다 `RuntimeConfigWrite` 한 줄이 남는다.

## 5. 층

- PR 하나: 도구, `tools/call` 판정 시험 뼈대, 시험, `config/tools/masc_keeper_runtime_assign.toml`, changelog.

## 6. 배포 뒤 확인

- 운영자 PAT 세션에서 madeof-story 를 지금 런타임으로 한 번 배정한다. `applied = false` 가 나와야 한다.
- 다른 런타임으로 바꿨다가 되돌리는 확인은 운영자 승인 뒤에 한다.
