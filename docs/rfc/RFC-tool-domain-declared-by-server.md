---
rfc: "tool-domain-declared-by-server"
title: "도구 묶음(domain)은 서버가 도구 정의에 선언한다"
status: Draft
created: 2026-12-01
updated: 2026-12-01
author: claude
related: []
---

# 도구 묶음(domain)은 서버가 도구 정의에 선언한다

- 이슈: #49176 가운데 「접두어 분류를 선언된 domain 으로 바꾼다」
- 사실의 근거: main `67d72ad0639ab` 의 코드다. 서버는 띄우지 않았다.

## 읽기 전에 — 말의 뜻

| 말 | 뜻 |
|---|---|
| 묶음(domain) | 화면이 도구를 나눠 보이는 단위. 이 RFC 가 서버에 두는 닫힌 값이다 |
| 도구 정의 | `config/tools/<name>.toml` 한 파일. 모두 229개다. 서버 실행 파일에 들어가고 부팅 때 모두 읽힌다 |
| inventory | `GET /api/v1/dashboard/tools` 응답의 `tool_inventory.tools` 행들. Tools 화면이 보이는 도구다 |
| raw 행 | `Config.raw_all_tool_schemas` 에서 온 inventory 행 |
| 투영 행 | Keeper 모델에게 보이는 공개 이름으로 들어온 inventory 행. 예: `WebSearch` 의 원래 도구는 `masc_web_search` 다 |
| 분류기 | TUI 의 `classify_tool_domain_family`. 도구 이름의 접두어로 묶음을 고른다 |

## 0. 요약

- 서버는 도구의 묶음을 보내지 않는다.
- TUI 는 이름 접두어로 묶음을 추측한다. 대시보드는 모든 도구를 「기타」 하나에 넣는다.
- 추측은 틀린다. inventory 190행에 분류기를 돌려 봤다(§2).
  - Task 도구 14개가 묶음 셋, 하위 묶음 여섯으로 흩어진다.
  - `keeper_` 48개와 `masc_keeper_` 17개가 한 묶음이 된다.
- 서버에는 묶음으로 쓸 typed 분류가 없다(§3). 그래서 닫힌 타입 `Tool_domain.t` 를 새로 둔다.
- 도구 정의 파일마다 `domain = "work"` 처럼 묶음을 적는다. 빠지거나 모르는 값이면 서버가 부팅하지 않는다.
- 서버는 inventory 행마다 `domain` 을 싣는다.
- TUI 는 분류기와 대체값을 지우고 서버 값만 읽는다. 값이 없거나 모르는 값이면 디코드 오류다.
- 대시보드도 같은 값을 읽는다. 「기타」 대체값과 옛 응답 모양을 받는 길을 지운다.
- 묶음은 화면에만 쓴다. 권한, 승인, Keeper 도구 표면에는 쓰지 않는다.

## 1. 지금

### 1.1 서버는 묶음을 보내지 않는다

- inventory 행을 만드는 곳은 `Tool_misc_introspection.tool_inventory_json` 하나다(`lib/tool_misc_introspection.ml:18`).
- 두 route 가 이 결과를 싣는다. 둘 다 `Server_dashboard_snapshot_select.select_tools_response` 를 거친다.
  - 단일 사용자 서버: `lib/server/server_routes_http_routes_dashboard.ml:1095`
  - 계정 서버 bridge: `lib/server/server_account_dashboard_bridge.ml:822`, `:1509`
- 행의 키는 다음과 같다.
  - `lib/tool_misc_introspection.ml:85-109`: `name`, `description`, `registered_schema`, `dispatch_registered`, `direct_call_allowed`, `doc_refs`, `prompt_hints`, `surfaces`
  - `Tool_catalog.metadata_to_fields`(`lib/tool/tool_catalog.ml:705`): `visibility`, `lifecycle`, `implementationStatus`, `requiredPermission`, `reason`, `mcpContextRequired`
- `domain`, `family`, `category` 는 어느 쪽에도 없다.
- #49176 본문은 「도구 정의에 이미 선언된 domain 이 있어도」라고 추정했다. 이 추정은 사실이 아니다.

### 1.2 TUI 는 이름에서 추측한다

- #49176 이 인용한 `bin/masc_tui_tool_tree.ml` 은 옛 TUI 와 함께 지워졌다. 새 TUI 에 같은 분류기가 다시 들어왔다(#54483).
- `decode_inv_item` 은 `domain`·`family` 를 있으면 읽는다(`lib/masc_tui/protocol/wire_runtime.ml:2694-2700`).
- 없으면 `classify_tool_domain_family name` 의 값을 쓴다. 서버가 둘 다 보내지 않으므로 화면은 늘 분류기를 따른다.
- 분류기는 `String.starts_with` 로 묶음 일곱 개 중 하나를 고른다(`wire_runtime.ml:2433-2484`).
  - board, work, run, keeper ops, keeper self, system, unsorted
- `tool_domain` 에는 `Domain_other of string` 이 있다. `tool_domain_of_string` 은 모르는 문자열을 여기에 담는다(`wire_runtime.ml:2412`).
- 분류기를 부르는 곳은 셋이다.
  - `wire_runtime.ml:2696`: inventory 행
  - `wire_runtime.ml:2792`: `tool_inventory` 가 없는 옛 평평한 `tools` 모양(`:2781-2832`)
  - `lib/masc_tui/store/runtime_store.ml:1850`: dashboard 행이 비었을 때 `tools_catalog` 에서 다시 만드는 행
- 시험 두 곳이 분류기를 직접 부른다: `test/masc_tui_v2/protocol_net/test_protocol_net.ml:5615`, `:8499`
- 서버는 옛 평평한 `tools` 모양을 보내지 않는다. 준비 중(warming) 응답도 `tool_inventory` 를 싣는다(`lib/server/server_dashboard_http_runtime_info.ml:2249-2271`).

### 1.3 대시보드는 모두 「기타」에 넣는다

- `dashboard/src/workspaces/runtime/tools-tab.ts:249-254` 가 `domain`, `family`, `category` 를 읽는다. 서버는 셋 다 보내지 않는다.
- 분류 요약은 `r.family ?? r.domain ?? '기타'` 로 센다(`tools-tab.ts:716`).
- 그래서 요약에는 「기타 (N)」 하나만 나온다(`tools-tab.ts:1070-1082`).
- 대시보드는 이름 접두어로 묶지 않는다.
- 디코더는 옛 응답 모양도 받는다. `tool_inventory` 가 없으면 `tools`, `entries`, 맨 배열을 차례로 읽는다(`tools-tab.ts:190-198`). 이름이 없으면 `'unknown'` 을 넣는다(`:203`).
- `fetchDashboardTools`(`dashboard/src/api/dashboard-tools-prompts.ts:960`)는 `category ?? 'uncategorized'` 와 `tier ?? '(unknown tier)'` 를 채운다(`:971-972`). 이 함수를 부르는 화면은 없다. `dashboard/src/api/dashboard.ts:335` 의 re-export 와 시험만 있다.

### 1.4 inventory 는 도구 정의 전체가 아니다

- raw 행은 `Config.raw_all_tool_schemas` 다(`lib/config.ml:5-15`). 정의 파일 229개 가운데 177개가 여기 들어간다.
- 투영 행은 `Preferred_public_name` 13개다(`lib/keeper/keeper_tool_descriptor.ml:1031-1313`). descriptor 의 내부 이름은 모두 raw 이름이어야 부팅한다(`lib/unified_tool_registry.ml:226-240`). 그래서 투영은 공개 이름 13개만 더한다.
- 합하면 inventory 는 190행이다. 이 수는 코드를 읽어 셌다. 운영 서버의 `tool_inventory.count` 로는 확인하지 않았다.
- 정의 파일이 있지만 inventory 에 없는 도구가 47개다.
  - `masc_msx_*` 14개, `masc_dos_*` 13개: add-on worker 도구
  - `masc_operator_*` 7개: `lib/operator/operator_tool.ml` 이 `Tool_spec` 으로 따로 등록한다
  - `masc_pause_status`: `Tool_schemas_misc.control_schemas` 로 따로 등록한다(`lib/unified_tool_registry.ml:58`)
  - `masc_my_*` 8개, `masc_whoami`: 사람용 MCP 표면이다(`lib/server/server_person_mcp.ml:52`)
  - `keeper_skill`, `keeper_tool_search`: `Tools.raw_schemas`(`lib/tool_schemas/tools.ml:31-40`)에 없다
  - `report_review_verdict`: 검증자 전용 도구다
- `Read`, `Write`, `Edit`, `Grep`, `Execute` 의 정의 파일 5개는 raw 행이 아니라 투영 행으로 보인다.
  - `Read`·`Edit`·`Write`·`Grep` 파일은 투영 이름의 schema 다(`lib/tool_schemas/tool_schemas_filesystem_files.ml:19-22`).
  - `Execute` 투영은 `tool_execute` 의 설명과 schema 를 쓴다(`lib/keeper/keeper_tool_descriptor.ml:1035-1037`). `Execute.toml` 은 이름으로 훑는 곳만 읽는다.

## 2. 측정 — 분류기가 지금 묶는 모양

방법은 다음과 같다.

- `wire_runtime.ml:2393-2484` 를 그대로 떼어 `ocaml` 스크립트로 돌렸다.
- 입력은 §1.4 의 inventory 190행 이름이다. raw 177개와 투영 13개다.
- 운영 서버의 응답은 읽지 않았다. 이 설치의 route 는 401 을 돌려줬고(strict auth), 이 작업은 토큰을 읽지 않는다. 기본 설정에서는 이 route 가 `Public_read` 다.

| 분류기의 묶음 | 행 수 |
|---|---|
| keeper ops | 65 |
| system | 47 |
| run | 23 |
| board | 23 |
| work | 19 |
| unsorted | 9 |
| keeper self | 4 |

틀린 곳은 다음과 같다.

- Task 도구 14개가 묶음 셋, 하위 묶음 여섯으로 흩어진다.
  - `masc_tasks`, `masc_task_history`, `masc_task_set_goal` → work / tasks
  - `masc_add_task` → system / add, `masc_batch_add_tasks` → system / batch
  - `masc_transition` → system / transition, `masc_update_priority` → system / update
  - `keeper_task_*` 5개, `keeper_tasks_list`, `keeper_tasks_audit` → keeper ops / keeper
- keeper ops 65개는 `keeper_` 48개와 `masc_keeper_` 17개다. 그 안에 서로 다른 일이 섞인다.
  - Task 7, Candle 5, artifact 4, job 4, Slack·Discord surface 4, 이미지·음악 4, voice 3, constitution 3, skill 2, Wiki 2
- Wiki 가 둘로 갈린다. `masc_wiki_*` 6개는 system, `keeper_wiki_*` 2개는 keeper ops 다.
- 접두어가 겹친다.
  - `masc_runtime_verify`, `masc_runtime_ollama_probe` 가 `masc_run` 에 걸려 run / exec 에 들어간다.
  - `masc_plan_*` 3개는 하위 묶음이 verification 이다. work 갈래의 마지막 else 값이다.
- 한 도구가 두 묶음에 있다.
  - `Grep` 은 run / files 다. 같은 도구의 내부 이름 `tool_search_files` 는 unsorted 다.
  - `masc_web_search` 는 run 이다. 그 투영 이름 `WebSearch` 는 unsorted 다. Browser 투영 6개도 같다.
- system 47개는 하위 묶음 24개로 나뉜다. 그중 18개는 도구가 하나뿐이다.

## 3. 서버에 이미 있는 분류

새 개념을 만들기 전에 서버의 typed 분류와 지난 시도를 모두 봤다.

| 분류 | 자리 | 묶음으로 못 쓰는 이유 |
|---|---|---|
| `Tool_dispatch.module_tag` 16개 | `lib/tool/tool_tag_types.mli:8-24` | dispatch 가 handler 모듈을 고르는 값이다. 파일 주석이 제품 분류는 여기 두지 않는다고 적는다(`:3-5`). Keeper handler 수십 개(파일, memory, constitution, surface, voice, artifact, 이미지 등)가 `Mod_external` 하나로 간다(`lib/unified_tool_registry.ml:90-127`). 웹 검색·브라우저는 `Mod_misc` 다(`:79-85`). Board 도구는 `Mod_inline` 이다(`lib/board_tool_adapter/board_tool_dispatch.ml:115`) |
| `Capability_registry.surface` | `lib/capability_registry.mli:24-27` | 누가 보는가다(public_mcp, spawned_agent_mcp, keeper). 무엇에 쓰는가가 아니다 |
| `Keeper_tool_descriptor.runtime_handler` | `lib/keeper/keeper_tool_descriptor.mli:98` | Keeper descriptor 마다 handler 하나다. Keeper 도구만 있다 |
| `Tool_catalog.metadata` 의 preset | `lib/tool/tool_catalog.ml:522-603` | `keeper_shard_read` 같은 값은 권한과 읽기 전용 여부다 |
| `Tool_name.Task_name`, `Board_name`, `Goal_name`, `Operator_name` | `lib/tool/tool_name.mli:11-98` | dispatch 가 쓰는 이름 어휘다. 229개 중 41개만 덮는다 |
| 지난 시도: `keeper_tool_group` | #24123 이 더하고 #31728 이 지웠다 | 아래 |

`keeper_tool_group` 은 이렇게 달랐다.

- #24123 은 Keeper 도구를 보여 줄 때 쓰는 typed 묶음으로 더했다.
- 뒤에 RFC-0389(#29986)가 Keeper 마다 `[keeper.tools]` 에 그룹을 선언해 도구 표면을 좁히는 데 썼다. 승인 면제도 그룹을 읽었다.
- 선언한 Keeper 가 없어서 #31728 이 지웠다. 그룹 승인 면제와 TUI·대시보드의 그룹 표시(`ets_tool_groups`)도 같이 지웠다.
- 화면 묶음으로 시작한 어휘가 표면 좁히기와 승인에 쓰이다가 함께 사라졌다.
- 이 RFC 의 묶음은 선택 기능이 아니다. 모든 정의 파일이 적고, 두 화면이 늘 읽는다.
- 묶음은 승인, 권한, 도구 표면에 쓰지 않는다. #31728 이 지운 그룹 면제 같은 길을 다시 만들지 않는다.
- 그 어휘의 주석 한 줄이 남아 있다(`lib/keeper/keeper_tool_descriptor.mli:33`). 층 1 이 지운다.

결론:

- 묶음 축은 없다. 그래서 새로 만든다.
- `Tool_name` 의 네 모듈을 묶음과 맞추는 시험은 만들지 않는다. 제품 묶음을 고정할 뿐 기능 고장과 이어지지 않는다(constitution `build_and_ci`).

## 4. 설계

### 4.1 닫힌 타입 `Tool_domain.t`

- 자리는 `lib/types/tool_domain.ml{,i}` 다. 라이브러리는 `masc_types` 다(`lib/types/dune` 의 `modules` 목록에 더한다).
- 서버 쪽 `masc_tool_surface`(`lib/tool_surface/dune`)와 TUI 쪽 `masc_tui_protocol`(`lib/masc_tui/protocol/dune`)이 이미 `masc_types` 를 쓴다. TUI 는 같은 라이브러리의 `Turn_record` 를 이미 읽는다. 그래서 두 쪽이 한 타입을 쓴다.
- `all` 은 손으로 쓰지 않는다. `[@@deriving enumerate]` 로 만든다(`masc_types` 는 이미 `ppx_enumerate` 를 쓴다, `lib/types/dune:44-48`).
- `of_wire` 는 `all` 과 `to_wire` 에서 만든다. `Tool_name` 이 같은 방식이다(`lib/tool/tool_name.mli:3-4`).

```ocaml
type t =
  | Work | Board | Knowledge | Memory | Files | Execution | Web
  | Messaging | Keepers | Lanes | Judgement | Candle | Media | Play
  | Operation
[@@deriving enumerate]              (* all : t list, 화면 순서 *)

val to_wire : t -> string           (* 생성자마다 갈래가 있는 match *)
val of_wire : string -> t option    (* 모르는 값은 None *)
```

값의 초안은 다음과 같다.

- 도구 수는 이름과 설명으로 나눈 초안이다. 층 1 에서 파일마다 설명을 읽고 다시 정한다.
- 「화면 행」은 inventory 190행 기준이다. 투영 행은 원래 도구의 묶음으로 셌다.
- 「정의 파일」은 229개 기준이다.

| wire | 뜻 | 화면 행 | 정의 파일 | 예 |
|---|---|---|---|---|
| `work` | Goal·Task·Plan·Schedule·Run 을 만들고 옮긴다 | 36 | 36 | `masc_add_task`, `keeper_task_claim`, `masc_schedule_create` |
| `board` | Board 글·댓글·투표·sub-board·큐레이션 | 23 | 23 | `masc_board_post` |
| `knowledge` | 함께 읽는 지식: Wiki, artifact, Skill | 14 | 15 | `masc_wiki_read`, `keeper_artifact_publish`, `keeper_skill_publish` |
| `memory` | Keeper 자신의 memory 와 constitution | 8 | 8 | `keeper_memory_write`, `keeper_constitution_read` |
| `files` | 파일 읽기·쓰기·찾기, 코드 질의, 파일 메모 | 13 | 13 | `Read`, `tool_search_files`, `keeper_code_query` |
| `execution` | 명령 실행과 백그라운드 job | 7 | 7 | `Execute`, `keeper_job_start`, `keeper_receipt_wait` |
| `web` | 웹 검색·가져오기와 브라우저 | 16 | 8 | `masc_web_search`, `WebSearch`, `masc_browser_act` |
| `messaging` | broadcast, 메시지, 운영자에게 묻기, Slack·Discord surface, voice | 13 | 13 | `masc_broadcast`, `masc_ask`, `keeper_surface_post` |
| `keepers` | Keeper 와 에이전트를 띄우고 멈추고 보고 맡긴다 | 24 | 32 | `masc_keeper_up`, `masc_keeper_delegate`, `masc_agent_card` |
| `lanes` | Lane Add-on 붙이기·관찰·행동 | 12 | 12 | `masc_lane_attach`, `keeper_lane_status` |
| `judgement` | Fusion, 판단 모델, 검증자의 판정 보고 | 4 | 5 | `masc_fusion`, `masc_decide`, `report_review_verdict`(화면 행 아님) |
| `candle` | Candle 잔액·상점·선물·장착 | 5 | 5 | `keeper_candle_balance` |
| `media` | 이미지 생성·분석·읽기, 음악 | 4 | 4 | `keeper_generate_image` |
| `play` | MSX·DOS 에뮬레이터와 게임 방 | 1 | 28 | `masc_play_room` |
| `operation` | 서버 상태·설정, 도구 안내, 런타임 점검, 운영자 행동 | 10 | 20 | `masc_config`, `masc_tool_help`, `masc_runtime_verify` |

- 「unsorted」, 「system」, 「other」 같은 남는 칸은 두지 않는다. 남는 칸이 있으면 고르기 어려운 도구가 다 그리로 간다.
- 어디에도 맞지 않는 도구가 생기면 값을 더하는 PR 을 낸다.
- 새 생성자를 더하면 컴파일러가 빠진 갈래를 잡는 곳은 둘이다. 서버의 `to_wire`, 그리고 TUI 의 이름표 함수(§4.6)다. 둘 다 모든 생성자를 적는 `match` 다.

### 4.2 선언 자리 — 도구 정의 TOML

- 정의 파일마다 맨 위에 한 줄을 적는다: `domain = "work"`
- `Tool_definition_toml.load` 가 `domain` 을 필수 키로 읽는다.
  - 키가 없으면 `Error "missing domain"` 이다.
  - `Tool_domain.of_wire` 가 `None` 이면 `Error "unknown domain <값>"` 이다.
- `Tool_definition_toml.loaded` 에 `domain : Tool_domain.t` 를 더한다.

TOML 을 고른 이유:

1. 이 트리가 내장 도구 정의의 집합이다. 부팅 때 `validate_embedded` 가 모든 파일을 읽는다. 하나라도 안 읽히면 부팅을 거절한다(`lib/tool_surface/tool_definition_toml.mli:175-186`, `lib/server/server_runtime_bootstrap.ml:1198`, `:1294`).
2. 로더가 이미 닫힌 어휘로 읽는다. 모르는 키와 값은 `Error` 다(`tool_definition_toml.mli:5-9`).
3. 도구의 설명, 인자, loading 이 이미 이 파일에 있다. 묶음도 설명 옆에서 고른다.

모든 파일이 적는 이유:

- 지금 묶음을 읽는 곳은 inventory 뿐이다. 그래서 52개 파일의 값은 아직 읽는 곳이 없다.
  - inventory 에 없는 도구 47개(§1.4)
  - 투영 이름 파일 5개. 투영 행은 원래 도구 파일의 값을 읽는다(§4.3).
- 그래도 모든 파일에 적는다.
  - 로더는 어느 파일이 inventory 행이 될지 모른다. 「행이 될 파일만 필수」는 로더 밖의 목록을 따로 들고 있어야 한다.
  - 규칙이 하나면 검사도 하나다. 도구가 inventory 에 들어오는 날 다시 옮길 일이 없다.
- 이 47개를 Tools 화면에 보일지는 「물을 것」 4 에 적는다.

`Tool_catalog.metadata` 에 두지 않는 이유:

1. `metadata` 는 모르는 이름에 fail-closed 기본값을 준다(`lib/tool/tool_catalog.ml:669-690`). 거기에 묶음을 두면 그 갈래에도 기본 묶음이 필요하다. 지우려는 대체값이 서버에 다시 생긴다.
2. catalog 에는 도구가 아닌 이름이 있다. route 권한 키(`keeper_ask_answer_route` 등, `:292-331`)와 `sidecar`(`:604`)다. 이 이름들에 묶음은 뜻이 없다.

`Masc_domain.tool_schema` 의 필드로 두지 않는 이유:

- 이 레코드는 add-on export, MCP 연결 도구, Skill composition 도 만든다. 필드를 필수로 하면 이 RFC 밖의 출처마다 묶음을 정해야 한다.

### 4.3 inventory 행의 묶음

- inventory 행은 두 출처에서 온다(`lib/tool_misc_introspection.ml:50-84`).
  - raw: `Config.raw_all_tool_schemas`
  - 투영: seed(`lib/capability_registry.ml:161-178`)
- raw 행은 자기 이름의 정의 파일에서 묶음을 읽는다.
- 투영 행은 `backend_tool_name` 의 정의 파일에서 읽는다(`capability_registry.ml:177`).
  - 그래서 `WebSearch` 는 `masc_web_search` 와 같은 묶음이다.
  - `Read` 행은 `tool_read_file` 의 `domain` 을 읽는다. `Read.toml` 의 `domain` 은 읽지 않는다.
  - 같은 행의 help 는 행 이름의 파일에서 읽는다(`lib/tool_misc_introspection.ml:88`, `lib/tool_surface/tool_help_registry.ml:183-184`). 그래서 투영 행 하나가 help 는 자기 파일에서, `domain` 은 원래 도구 파일에서 읽는다.
  - 짝을 이룬 파일 여섯 쌍 가운데 `[help]` 표를 가진 파일은 지금 없다. 그래서 두 출처가 어긋나는 일은 아직 없다.
  - 권한 metadata(`visibility`, `requiredPermission`)도 행 이름으로 읽는다(`lib/tool_misc_introspection.ml:92`). 투영 이름 13개는 catalog 에 항목이 없다. 그래서 `Tool_catalog.metadata` 의 fail-closed 갈래 값(`CanAdmin`, `hidden`)이 실린다(`lib/tool/tool_catalog.ml:669-688`). 이 대체 권한은 #55941 이 다룬다. 이 RFC 의 `domain` 은 이 길을 지나지 않는다.
- 두 출처 모두 모듈을 초기화할 때 정해지는 정적 목록이다. 부팅 뒤 바뀌지 않는다.
- 그래서 부팅 때 행과 묶음의 짝을 한 번 만든다. 응답을 만들 때는 만들어 둔 짝을 싣기만 한다. 응답 경로에는 `option` 이 없다.
- 짝을 만들 때 정의 파일이 없는 행이 있으면 부팅을 거절한다.
  - 지금 구조로는 이 거절이 일어나지 않는다. raw 행은 모두 `Tool_definition_embedded.schema` 로 만들어지고, 파일이 없으면 모듈 초기화에서 이미 실패한다. descriptor 의 내부 이름은 raw 이름이어야 한다(`lib/unified_tool_registry.ml:226-240`).
  - 이름으로 다시 찾는 길이라서 `Result` 로 받고 거절을 남긴다.
- 고르지 않은 길: 정의를 읽는 자리에서 묶음을 함께 들고 오기. `Tool_definition_embedded.schema` 가 지금 묶음을 버리므로 더 곧은 길이다. 하지만 `raw_all_tool_schemas` 의 원소 타입을 바꿔야 하고, 이 목록을 만드는 모듈 열 개를 모두 고쳐야 한다.

### 4.4 선언이 빠진 도구를 막는 곳

| 언제 | 무엇을 보나 | 결과 |
|---|---|---|
| PR CI `type-check` | `gen_board_tool_registry` 가 `masc_board_*.toml` 23개를 읽는다(`lib/board_tool_adapter/dune:11-18`, `bin/gen_board_tool_registry.ml:128`) | board 파일만 걸린다 |
| 부팅 | `validate_embedded`: `domain` 이 없거나 모르는 값인 파일 | 부팅 거절 |
| 부팅 | inventory 행과 묶음의 짝을 못 만듦 | 부팅 거절 |
| 시험 `test_shipped_embedded_tree_loads`(`test/test_tool_definition_toml.ml:789`) | 부팅과 같은 검사 | 실패 |
| 새 시험 | `tool_inventory_json ~include_hidden:true` 의 모든 행에 `domain` 이 있고 `Tool_domain.all` 안의 값이다. route 와 같은 인자다(`server_dashboard_http_runtime_info.ml:2299`) | 아니면 실패 |

- board 가 아닌 파일 206개는 PR CI 에서 걸리지 않는다. test.yml 이나 부팅에서야 걸린다. #30278 과 같은 틈이다. 「물을 것」 1 에 적는다.

층 1 에서 고칠 시험 fixture:

- `Tool_definition_toml.load` 에 inline TOML 을 넘기는 시험은 `domain` 줄이 필요하다.
  - `test/test_tool_definition_toml.ml`(`minimal`, `:442` 와 그 밖의 inline 정의)
  - `test/test_tool_loading_declarations.ml:43-56` 과 같은 파일의 다른 fixture
  - `test/test_tool_same_turn_result_declarations.ml:13-17`
  - `test/test_keeper_shell_tool_command.ml:190-246` 의 `toml` helper(`:198-203`). `read` 와 `distinct_read` 둘 다 이 helper 로 만든다. helper 에 `domain = "board"` 를 넣는다.
  - `test/test_keeper_tool_descriptor_registry_integrity.ml:216-247`
  - `test/test_tool_definition_toml.ml:906-960` 의 가짜 `validate_embedded` 트리
  - `test/test_lane_addon_skills.ml:77` 과 `test/test_descriptor_description_from_catalog.ml:35` 는 내장 파일만 읽는다. 고칠 것이 없다.
- 함정이 둘 있다.
  - `test_keeper_tool_descriptor_registry_integrity.ml:216-225` 는 잘못된 param 타입으로 `Error` 가 나는지만 본다. `domain` 을 넣지 않으면 「missing domain」 으로 `Error` 가 나서 엉뚱한 이유로 통과한다. `domain` 을 넣어 param 타입에서 실패하게 한다.
  - `test_keeper_shell_tool_command.ml` 의 「서로 다른 경로」 case(`:234-246`)는 `reject_duplicate_paths` 가 `Ok` 인지만 본다. `declarations_of` 가 빈 목록을 돌려줘도 `Ok` 다. 중복 case(`:222-227`)처럼 이 case 도 `declarations_of` 결과가 두 항목인지 먼저 단언하게 한다.

load 실패를 말없이 버리는 reader 셋:

- 정의 파일은 모두 `Tool_definition_toml.load` 로 읽는다. 그 결과를 받는 곳은 대부분 실패를 올린다.
  - 부팅 검사 `validate_embedded`(`lib/tool_surface/tool_definition_toml.ml:995`, `lib/server/server_runtime_bootstrap.ml:1198-1205`)
  - board 생성기(`bin/gen_board_tool_registry.ml:128-130`)
  - 도구 제목(`lib/mcp_server_eio_tool_profile.ml:190-192`)
  - loading 선언(`lib/tool_surface/tool_loading_declarations.ml:6-8`)
  - 같은 턴 결과 선언(`lib/tool_surface/tool_same_turn_result_declarations.ml:14-20`)
  - `Tool_definition_embedded.find`(`lib/tool_surface/tool_definition_embedded.ml:5-9`)를 거치는 `load`(`:12-16`), agent_core 투영(`lib/agent_core_tool_contract.ml:40-48`), DOS·MSX 도구 schema(`lib/dos_worker/dos_addon_worker.ml:69-72`, `lib/msx_worker/msx_addon_worker.ml:155-160`)
- 셋은 실패한 파일을 말없이 뺀다.
  - shell 명령 선언 `declarations_of`(`lib/keeper/keeper_shell_tool_command.ml:77-80`): `Error _ -> None`
  - help 표(`lib/tool_surface/tool_help_registry.ml:121-124`): `Error _ -> table`
  - `Tool_definition_embedded.path_params`(`:27-38`): `Error _ -> []`
- `path_params` 는 사정이 하나 더 있다.
  - `find` 는 파일이 없을 때와 디코드에 실패할 때 같은 `Error string` 을 돌려준다(`:7-9`).
  - 파일이 없는 것은 정상이다. 붙인 서비스 도구처럼 정의 파일이 없는 이름이 있다(`tool_definition_embedded.mli:30-35`).
  - 그래서 디코드 실패도 `[]` 가 된다.
- 운영 서버에서는 이 셋이 지금 결과를 바꾸지 않는다. 내장 트리에 디코드되지 않는 파일이 있으면 부팅 검사와 loading 선언 표가 부팅을 멈춘다.
  - `declarations_of` 주석이 load 실패를 loading 선언 표에 맡기는 이유다(`:77-78`).
- 하지만 시험이 주입한 bytes 는 loading 선언 표를 지나지 않는다. 그래서 위 shell 시험이 빈 목록으로 통과할 수 있다. 말없는 제외는 대체값 경로다.
- 층 1 이 셋을 고친다. 층 1 이 필수 키를 더해 load 실패의 종류를 넓히기 때문이다.
  - `declarations_of` 는 load 실패를 결과에 담아 돌려준다. 내장 트리의 호출처는 그 실패를 중복 거절과 같은 길로 보인다. 지금 중복 거절은 `declaration_error` 값이 되고(`:94-97`), `rewrite` 가 typed 오류로 답한다(`:244-252`).
  - help 표는 loading·같은 턴 선언처럼 모듈 초기화에서 실패한다.
  - `path_params` 는 표를 모듈 초기화에서 내장 트리 전체로 한 번 만든다. `Tool_loading_declarations` 와 같은 방식이다. 디코드 실패는 그때 help 표처럼 실패한다.
  - 호출 때는 표에 없는 이름만 `[]` 다. 정의 파일이 없는 이름이다. 매 도구 호출의 로그 경로(`keeper_runtime_contract.ml:140`)에는 예외가 생기지 않는다.
  - `find` 의 반환 타입은 바꾸지 않는다. 그래서 `find` 를 부르는 다른 곳은 고치지 않는다.

### 4.5 응답 형식

- route: `GET /api/v1/dashboard/tools`. 단일 사용자 서버와 계정 서버 bridge 둘 다 같은 함수의 결과를 싣는다(§1.1).
- 필드: `tool_inventory.tools[].domain`
  - 문자열이다.
  - 모든 행에 있다.
  - 값은 §4.1 의 열다섯 개 중 하나다.

```json
{
  "tool_inventory": {
    "tools": [
      { "name": "masc_board_post", "domain": "board", "...": "..." },
      { "name": "WebSearch", "domain": "web", "...": "..." }
    ]
  }
}
```

- 준비 중 응답은 `tools: []` 라서 바뀌지 않는다.

### 4.6 TUI

지운다:

- `tool_domain`, `tool_domain_of_string`, `tool_domain_to_string`, `tool_domain_rank`, `classify_tool_domain_family`(`wire_runtime.ml:2393-2484`, `wire_runtime.mli:739-752`)
- 옛 평평한 `tools` 디코드 갈래 전체(`wire_runtime.ml:2781-2832`). `tool_inventory` 는 필수 필드가 된다. 없으면 빈 목록이 아니라 `Error` 다(`:2604`).
- `runtime_store.ml:1838` 의 `tools_catalog` 대체 행. 화면 행은 `tools_dashboard` 에서만 만든다.
  - `tools_catalog` 은 같은 dashboard snapshot 에서 만든다(`runtime_store.ml:820-839`). 대체 행이 하던 일은 지난 snapshot 을 다시 보이는 것뿐이다.
- 하위 묶음(family)
  - `tool_catalog_entry.family`(`wire_runtime.mli:683-697`)
  - `tool_family_group` 과 `tool_domain_group.families`(`runtime_store.ml:73-82`, `runtime_store.mli:84-91`)
  - 검색 필터의 `e.family`(`runtime_store.ml:1875-1876`)
  - 커서가 하위 묶음 머리 행을 건너는 walk(`runtime_store.ml:2341-2364`)
  - 화면의 하위 묶음 머리 행(`lib/masc_tui/screens_domain/screen_runtime.ml:4597-4780`)
  - `docs/TUI-GUIDE.md:508` 의 「Domain → Family → Tool」

바꾼다:

- `tool_catalog_entry.domain` 의 타입을 `string` 에서 `Tool_domain.t` 로 바꾼다.
- `decode_inv_item` 이 `domain` 을 필수 문자열로 읽고 `Tool_domain.of_wire` 로 바꾼다.
  - 키가 없으면 응답 디코드가 `Error` 다.
  - `None` 이면 `Error "tool_inventory.tools: unknown domain <값>"` 이다. 기본값으로 바꾸지 않는다.
- `grouped_tools_catalog`(`runtime_store.ml:1888`)는 `Tool_domain.t` 로 묶고 `Tool_domain.all` 순서로 줄 세운다. `domain_rank`(`:1885`)는 지운다.
- 화면의 이름표는 TUI 에 `label : Tool_domain.t -> Say.t` 로 둔다. 모든 생성자를 적는 `match` 이고, 한국어와 영어를 같이 적는다(`Say.make ~ko ~en`).
- 행 id 는 `Tool_domain.to_wire` 로 만든다. 지금은 문자열을 대문자로 바꿔 쓴다(`screen_runtime.ml:4694-4701`).
- 검색 필터는 `e.domain` 대신 지금 언어의 이름표를 본다.
- `e.domain` 을 문자열로 쓰는 곳 둘도 이름표로 바꾼다.
  - 도구 상세 배지 `Printf.sprintf "%s / %s" e.domain e.family`(`screen_runtime.ml:7700`)
  - 설명이 없을 때 대신 보이는 값(`lib/masc_tui/store/update_nav.ml:381`)

#55941 과의 관계:

- #55941 은 같은 디코더에 권한·노출 칸을 더한다. 칸 하나를 읽지 못하면 그 칸에만 `ERR` 를 보이고 카탈로그는 살린다.
- 층 3 은 그 칸 단위 `ERR` 를 그대로 둔다. 층 3 이 바꾸는 것은 `domain` 하나다.
- 이 RFC 는 `domain` 하나를 읽지 못하면 Tools 응답 디코드 전체를 실패시킨다. 이유는 둘이다.
  - 권한은 행의 속성이다. 칸 하나가 `ERR` 여도 행의 자리는 그대로다. `domain` 은 행이 들어갈 묶음, 곧 자리를 정한다. 읽지 못한 행을 살리려면 「읽을 수 없음」 같은 남는 묶음이 필요하다. 이 RFC 가 지우려는 대체 칸이다.
  - 서버는 `domain` 이 없거나 모르는 값이면 부팅하지 않는다. 그래서 TUI 가 `domain` 을 못 읽는 경우는 TUI 와 서버의 버전이 다를 때뿐이다. 그때는 응답 전체를 의심하는 편이 맞다.
- 병합 순서: #55941 이 먼저 병합된다고 본다.
  - #55941 은 층 3 이 지우는 곳 둘에 권한 칸을 더한다. 옛 평평한 `tools` 갈래(`decode_flat`)와 `tools_catalog` 대체 행(`runtime_store.ml:1838`)이다.
  - 두 PR 은 `tool_catalog_entry` 레코드(`wire_runtime.mli:683-697`)도 같이 고친다.
  - 층 3 은 #55941 위에 올라간다. 그 두 곳을 #55941 이 더한 줄과 함께 지운다. `Field_not_reported` 주석의 「summary-only catalog」 문장도 고친다.
  - 층 3 이 먼저 병합되면 #55941 이 그 두 곳의 변경을 뺀다.

시험:

- 분류기 단언을 지운다: `test_protocol_net.ml:5615`, `:8499`
- 옛 평평한 모양 시험을 지운다: `test_protocol_net.ml:5570-5579`
- fixture 에 `domain` 을 넣는다.
  - `test_protocol_net.ml` 의 `live_tools_json`(`:5479`)과 alias 행(`:5588-5605`)
  - `test/masc_tui_v2/protocol_net/test_server_wire_roundtrip.ml:177-195`
  - `test/masc_tui_v2/screens_domain/test_screens_domain.ml:3906`
- 새 단언 둘: `domain` 이 없는 행은 `Error`, 모르는 값도 `Error`.

### 4.7 대시보드

- 이 RFC 범위에 넣는다. TUI 만 고치면 두 화면이 따로 노는 #49176 의 원인이 대시보드에 남는다.
- `decodeToolsCatalogPayload`(`tools-tab.ts:180`)가 성공과 실패를 나눠 돌려준다.
  - 지금은 `{ rows, isWarming }` 만 돌려주고 실패를 알릴 길이 없다. `useMemo` 안에서 불린다(`:649-652`).
  - `tool_inventory.tools` 만 읽는다. `tools`, `entries`, 맨 배열을 받는 길(`:190-198`)과 `'unknown'` 이름(`:203`)을 지운다.
  - `domain` 을 비어 있지 않은 필수 문자열로 읽는다. 키가 없거나, 문자열이 아니거나, 비었거나 공백뿐인 행이 있으면 실패다.
  - TUI 도 같은 값을 거절한다. 키가 없거나 문자열이 아니면 디코드 `Error` 다(§4.6). 빈 값과 공백뿐인 값은 `Tool_domain.of_wire` 가 `None` 을 돌려주고, 그것도 `Error` 다.
  - 실패는 화면에 보인다. 지금 「도구 카탈로그 조회 실패」 알림(`:1084`)은 요청 실패(`toolsObs.kind === 'failed'`)일 때만 뜬다. 디코드 실패도 같은 자리에 보이게 한다.
- `family`, `category` 읽기와 `'기타'` 를 지운다.
- 대시보드는 `domain` 값으로 분기하지 않는다. 묶고 세기만 한다. 그래서 TS 쪽에 닫힌 목록을 두 벌째로 두지 않는다.
- 묶음 이름은 wire id(`work`, `board` …) 그대로 보인다. 묶음은 이름순으로 줄 세운다. 지금은 도구 수가 많은 묶음부터다(`tools-tab.ts:713-719`).
  - 그래서 두 화면의 값은 같지만 이름표와 순서는 다르다. TUI 는 한국어·영어 이름표를 `Tool_domain.all` 순서로 보인다.
  - 맞추는 길 둘(TS 닫힌 목록, 서버의 `domains` 목록)은 §7 에서 고르지 않았다.
- `fetchDashboardTools` 와 그 타입, 시험을 지운다.
  - 부르는 화면이 없다.
  - `DashboardToolInventoryItem` 은 서버가 보내지 않는 `category`·`tier`·`category_description`·`canonicalName`·`replacement` 를 들고 있다(`dashboard-tools-prompts.ts:25-42`).
  - 같이 지울 타입: `DashboardToolInventoryResponse`(`:49-53`), `DashboardToolsResponse`(`:528`), 그리고 `dashboard.ts:280`, `:302` 의 re-export

### 4.8 하지 않는 것

- 묶음을 권한, 승인, Keeper 도구 표면에 쓰지 않는다(§3). #55941 과의 관계는 §4.6 에 적는다.
- inventory 에 들어가는 도구는 바꾸지 않는다. inventory 에 없는 47개를 보일지는 「물을 것」 4 다.
- 서버 텔레메트리의 이름 분류는 그대로 둔다. 메트릭 라벨이고 화면 묶음이 아니다. 같은 뿌리라서 PR 본문 「남은 것」에 적는다.
  - `Tool_telemetry.tool_type_of_name`(`lib/tool_telemetry.ml:46`)
  - `Tool_dispatch.surface_of_tool_name`(`lib/tool/tool_dispatch.ml:127`)
- 대시보드 Keeper 도구 호출의 reach 배지는 다른 축이다. 서버 `reach` 가 없을 때 이름으로 고른다(`dashboard/src/workspaces/keepers/tool-hierarchy.ts:98`).
- `effective_keeper_surface.tools`, add-on export, MCP 연결 도구는 inventory 행이 아니다. 이 도구들이 inventory 에 들어오는 날, 그 출처(add-on manifest 등)가 `domain` 을 선언해야 한다.
- #49176 의 나머지는 다루지 않는다. 마지막 호출·Keeper 수·권한·상태 열과 Skill 사용량이다.

## 5. 층과 확인

native stack 한 개, 네 층이다.

| 층 | 바꾸는 것 | 확인 |
|---|---|---|
| 1. 타입과 선언 | `lib/types/tool_domain.ml{,i}`, `Tool_definition_toml` 의 필수 키, 정의 파일 229개에 `domain` 한 줄, §4.4 의 fixture, §4.4 의 말없는 reader 셋(`keeper_shell_tool_command.ml`, `tool_help_registry.ml`, `tool_definition_embedded.ml`), `keeper_tool_descriptor.mli:33` 의 남은 주석 | test.yml 을 `test_tool_definition_toml` 과 §4.4 의 fixture 시험 suite 로 돌린다. 키가 빠진 파일과 모르는 값이 `Error` 인지 본다. `domain` 없는 주입 TOML 에서 `declarations_of` 가 `[]` 가 아니라 load 오류를 돌려주는지 본다. PR CI `type-check` 가 board 파일을 읽어 통과한다 |
| 2. 서버 응답 | 부팅 때 행과 묶음의 짝을 만든다. `tool_inventory_json` 이 `domain` 을 싣는다 | §4.4 의 inventory 시험. `WebSearch` 행과 `masc_web_search` 행의 묶음이 같다. 운영 반영 뒤 운영자가 대시보드 로그인 세션으로 route 를 읽어 `tool_inventory.count` 와 `domain` 있는 행 수가 같은지 본다. strict auth 설치는 인증 없이 401 이다 |
| 3. TUI | §4.6 | `test_protocol_net` 의 새 단언. `rg -n classify_tool_domain_family lib test` 와 `rg -n Domain_other lib/masc_tui` 가 0건. 재시작 뒤 Tools > Catalog Tree 에 unsorted 와 system 이 없다 |
| 4. 대시보드 | §4.7 | `dashboard` 검사(vitest related). 디코드 실패가 알림으로 보이는 시험. 브라우저 실측 스크린샷: 분류 요약에 「기타」가 없고 묶음이 둘 이상이다 |

- 층 1 은 hard cut 이다. `domain` 을 선택 키로 두는 중간 단계를 만들지 않는다. 선택 키는 대체값과 같다.
- 층 1 의 파일 229개는 한 줄씩이다. 리뷰는 §4.1 표와 파일별 값을 대조한다.
- 「물을 것」 1 은 층 1 전에 정한다. 층 1 전에 갈라진 PR 이 `domain` 없는 board 밖 정의 파일을 더하면, 필수 검사가 초록이어도 병합 뒤 시험이나 부팅에서 실패한다.
- PR 검사를 늘리지 않기로 하면, 층 1 작성자가 다음을 한다.
  1. 층 1 을 Ready 로 올릴 때, `config/tools/*.toml` 을 더하거나 이름을 바꾸는 열린 PR 을 찾는다. PR 마다 파일 목록을 끝까지 읽는다. 찾은 PR 은 층 1 PR 본문에 적는다.
  2. 같은 stack 안의 새 정의 파일은 층 1 이 같이 고친다. 다른 PR 에는 「층 1 뒤에는 `domain` 줄이 필요하다」는 댓글을 남긴다. 리뷰어는 그 PR 의 새 정의 파일에 `domain` 이 있는지 본다.
  3. 층 1 병합 직전에 1 을 다시 한다. 그 사이 병합된 PR 의 새 정의 파일도 층 1 이 같이 고친다.
  4. 층 1 병합 뒤 main head 에 test.yml 을 `test_tool_definition_toml` suite 로 한 번 돌려 내장 트리가 읽히는지 본다. 실패하면 층 1 작성자가 그 파일에 `domain` 을 넣는 PR 을 바로 낸다.

## 6. 장점과 단점

장점:

- 묶음이 서버의 도구 정의 한 곳에 있다. TUI 와 대시보드가 같은 값을 보인다.
- 이름을 어떻게 짓든 묶음이 바뀌지 않는다. `masc_runtime_*` 가 run 에 들어가는 일이 없다.
- 새 도구에 묶음을 적지 않으면 서버가 부팅하지 않는다.
- TUI 의 분류기, `Domain_other`, 옛 평평한 디코더, `tools_catalog` 대체 행이 사라진다.
- 대시보드의 옛 응답 모양 디코드와 부르는 곳 없는 `fetchDashboardTools` 가 사라진다.

단점:

- 층 1 이 파일 229개를 고친다. 한 줄씩이지만 리뷰가 크다.
- 52개 파일의 값은 아직 읽는 곳이 없다(§4.2).
- 묶음 열다섯 개를 정하는 일은 제품 판단이다. 시간이 지나면 값을 더하거나 나누는 PR 이 생긴다. `play` 는 지금 화면 행이 하나뿐이다.
- PR CI 는 board 파일만 읽는다. `domain` 이 빠진 다른 새 파일은 부팅이나 test.yml 에서야 걸린다.
- `domain` 이 없거나 모르는 값이면 TUI 의 Tools 응답 디코드 전체가 실패한다. 같은 응답에서 읽는 `effective_keeper_surface` 도 보이지 않는다(`wire_runtime.ml:2602-2610`).
- `domain` 을 보내지 않는 옛 서버에 TUI 가 붙어도 같다. 미출시 제품이라 옛 응답 호환은 하지 않는다(constitution `legacy_residue`).
- 두 화면이 모르는 값을 다르게 다룬다. TUI 는 디코드 오류를 보이고, 대시보드는 그 문자열로 묶음을 하나 더 만든다. 서버와 두 화면이 같은 커밋에서 나가므로, 이 차이는 서버만 새 값을 먼저 배포했을 때 보인다.
- 하위 묶음(family)이 사라진다. `work` 36행은 한 묶음 안에 길게 나온다.

## 7. 고르지 않은 길

| 길 | 고르지 않은 이유 |
|---|---|
| 분류기에 접두어를 더한다 | 문자열 분류기 보강이다. 이 저장소가 거부하는 워크어라운드다 |
| 서버가 이름 접두어로 `domain` 을 계산해 보낸다 | 추측하는 자리만 서버로 옮긴다 |
| TUI 가 서버 값을 먼저 쓰고 분류기를 대체값으로 남긴다 | 두 분류가 따로 노는 원인이 남는다 |
| `Tool_catalog.metadata` 에 둔다 | §4.2 |
| `module_tag` 를 묶음으로 쓴다 | §3 |
| inventory 행이 될 파일만 `domain` 을 필수로 한다 | 로더 밖에 「행이 될 파일」 목록이 따로 생긴다. 도구가 inventory 에 들어올 때마다 다시 옮겨야 한다 |
| 대시보드에 TS 닫힌 목록을 둔다 | 대시보드는 값으로 분기하지 않는다. 목록 두 벌만 생긴다. 서버가 순서나 이름표를 정해야 하는 날에는 inventory 에 `domains` 목록을 더한다 |

## 8. 물을 것

1. PR CI 에서 정의 파일 전체를 검사할까요? 층 1 전에 정해야 한다(§5).
   - 지금은 board 파일 23개만 `type-check` 에서 읽힌다.
   - 길은 둘이다. board 처럼 빌드 때 파일을 읽어 표를 만드는 dune 규칙을 모든 파일로 넓히거나, `dune build @check` 에 `validate_embedded` 실행을 붙인다.
   - constitution 은 운영자 요청 없이 PR 검사를 늘리지 않는다고 적는다.
   - 붙이지 않으면 test.yml 과 부팅에서 걸린다.
2. 하위 묶음이 필요할까요?
   - 기본안은 두지 않는다.
   - 필요하면 같은 TOML 에 `family` 를 적고, 묶음마다 닫힌 하위 variant 를 둔다.
3. 값 열다섯 개와 초안 배정(§4.1)이 맞나요?
   - `keepers` 와 `lanes`, `memory` 와 `knowledge` 를 나눌지 묻는다.
   - 화면 행이 하나인 `play` 를 둘지 묻는다.
   - `masc_check`, `masc_start`, `keeper_pull_requests_list` 의 자리를 묻는다. 초안은 각각 `work`, `keepers`, `work` 다.
4. inventory 에 없는 도구 47개(§1.4)를 Tools 화면에 보일까요?
   - 운영자 도구, `masc_pause_status`, add-on worker 도구, 사람용 MCP 도구가 지금 Tools 화면에 없다.
   - 보이기로 하면 별도 PR 이다. 이 RFC 는 inventory 에 들어가는 도구를 바꾸지 않는다.

## 9. 이력

- 2026-12-01: 초안. 운영자가 #49176 의 첫 항목을 「도메인을 서버 선언으로 (RFC)」로 정했다.
- 2026-12-01: 독립 리뷰 반영. 측정 기준을 정의 파일 229개에서 inventory 190행으로 바꿨다. inventory 에 없는 47개, board 파일의 빌드 때 읽기, 지난 시도 `keeper_tool_group`, 대시보드 디코드 실패 경로를 더했다.
- 2026-12-01: 두 번째 리뷰의 P3 반영. TUI 이름표 언어, 빠진 소비처 둘, 지울 대시보드 타입, help 와 `domain` 의 출처를 더했다.
- 2026-12-01: PR 리뷰(P2 1건, P3 3건) 반영. shell 명령 선언 시험, load 실패를 말없이 버리는 reader 셋, #55941 과의 관계와 병합 순서, 층 1 전 열린 PR 점검, 대시보드의 이름·순서·빈 값 거절을 더했다.
