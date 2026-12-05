---
rfc: "tool-arguments-are-closed-unless-declared-open"
title: "Refuse a tool argument the declaration does not name, unless the declaration opts out"
status: Draft
created: 2026-12-05
updated: 2026-12-05
author: claude
related: []
---

# 선언에 없는 도구 인자는 거절한다

기준 커밋은 `53ea862d611` (main), 측정 시각은 2026-12-05T21:30Z 다.
코드는 읽기만 했다. 빌드와 시험은 돌리지 않았다.

## 1. 요약

- 지금은 `config/tools/<tool>.toml` 에 `additional_properties = false` 를 적은 도구만 모르는 인자를 거절한다. 230개 중 157개가 적었고 73개는 적지 않았다.
- 적지 않은 73개에서는 모르는 인자가 handler 까지 간다. handler 는 그 인자를 읽지 않는다. 호출은 성공으로 끝난다.
- 31일 동안 Keeper 가 열린 도구에 모르는 인자를 실어 보낸 호출은 575건이다. 514건이 성공으로 끝났다.
- 이 RFC 는 기본값을 뒤집는다. 선언이 이름을 적지 않은 인자는 거절한다. 열어 두려면 그 선언에 `additional_properties = true` 를 적는다.
- 지금 열어 둘 도구는 없다. `Grep` 과 `keeper_task_claim` 도 닫는다. 둘을 닫기 전에 고칠 곳은 5절에 있다.
- 닫고 나면 손으로 쓴 인자 이름 검사 네 곳이 죽는다. 지운다.

## 2. 지금 동작

### 2.1 선언이 schema 가 되는 길

- `lib/tool_surface/tool_definition_toml.ml:736-753` `assemble_input_schema` 가 schema 를 만든다. `additional_properties` 가 없으면 `additionalProperties` 를 내지 않는다 (`:748-750`).
- 맨 위 값은 `:835-841` 에서, `[keeper_projection]` 과 `[agent_core_projection]` 값은 `:767-774` 에서 읽는다.
- 안쪽 object 인자는 `:322-344`, 배열 원소 object 는 `:472-494` 에서 읽는다. 여기서는 boolean 과 `{ type = ... }` 표를 둘 다 받는다.
- loader 를 쓰는 곳은 바이너리에 든 `config/tools` 뿐이다 (`lib/tool_surface/tool_definition_embedded.ml:5-10`).

`config/tools/*.toml` 230개를 `tomllib` 로 센 값이다.

| 자리 | `false` | 없음 | `true` | schema 표 |
|---|---|---|---|---|
| 맨 위 | 157 | 73 | 0 | - |
| `[keeper_projection]` | 8 | 1 | 0 | - |
| `[agent_core_projection]` | 3 | 0 | 0 | - |
| 안쪽 object, `params` 있음 | 33 | 6 | 0 | 0 |
| 배열 원소 object, `params` 있음 | 9 | 9 | 0 | 0 |
| 안쪽 object 와 원소, `params` 없음 | 0 | 14 | 3 | 0 |

- 맨 위가 없는 73개 중 7개는 인자가 하나도 없다. 이 7개는 지금도 인자를 받으면 거절한다 (`lib/tool_input_contract/tool_input_contract.ml:979-993`).
- 맨 위가 없는 73개 중 8개는 `[keeper_projection]` 이 닫혀 있다. Keeper 는 닫힌 schema 로, MCP 는 열린 schema 로 검사받는다.

### 2.2 검사

- `lib/tool_input_contract/tool_input_contract.ml:234-248`: `additionalProperties` 가 `false` 일 때만 모르는 이름을 모은다.
- `:368-384` `schema_shape_error`: 거절 문구에 모르는 이름과 선언된 이름을 같이 적는다.
- `:963-1086` `check_arguments`: `Host_tool` 은 `_` 로 시작하는 키를 먼저 뗀다 (`:12-18`, `:965`). 호출자 표시 `_agent_name` 이 이 길로 빠진다 (`lib/mcp_actor_injection.ml:3`).
- 안쪽 object 는 `packages/agent_core/lib/tool_input_validation.ml:342-404` 가 같은 규칙으로 본다.

### 2.3 경로별 검사 자리

| 경로 | 검사하는 곳 | 쓰는 schema |
|---|---|---|
| API runtime 의 Keeper | `packages/agent_core/lib/agent/agent_tools.ml:778`, 이어서 `lib/keeper/keeper_tools_agent_core_handler.ml:87`, `lib/keeper/keeper_tools_agent_core_bundle.ml:619` → `lib/keeper/keeper_tool_descriptor_resolution.ml:85-123` | descriptor 의 schema. projection 이 있으면 projection (`lib/keeper/keeper_tool_descriptor.ml:1374`, `:1737`) |
| vendor CLI bridge 의 Keeper | bridge 는 `tool.call` 만 부른다 (`lib/runtime/runtime_claude_code.ml:1041`). 검사는 `lib/keeper/keeper_tool_dispatch_runtime.ml:439-449` 가 같은 함수로 한다 | 같음 |
| MCP `tools/call` | pre-hook 등록 `lib/mcp_server_eio.ml:91`, 실행 `lib/mcp_server_eio_execute.ml:321` → `lib/tool_input_validation.ml:101-107` | 맨 위 schema (`Tool_dispatch.lookup_schema`) |
| 사람 MCP | `lib/server/server_person_mcp.ml:337-347` | 맨 위 schema. 이 도구 9개는 이미 모두 닫혀 있다 |
| Add-on export | `lib/mcp_server_eio_protocol.ml:1004` → `Tool_dispatch.guarded_external_dispatch` (`lib/tool/tool_dispatch.ml:228-238`) | Add-on 이 낸 schema |

### 2.4 열린 도구에서 일어나는 일

- `keeper_tasks_list`: `lib/keeper/keeper_tool_task_runtime.ml:360-361` → `lib/keeper/keeper_tasks_list_query.ml:29-43`. `assignee`, `goal_id`, `query`, `task_ids` 만 이름으로 읽는다. `keeper` 나 `owner` 를 보내면 거르지 않은 첫 쪽이 온다.
- `Write`: `translate_write_file` 이 모르는 키를 그대로 넘긴다 (`lib/keeper/keeper_tool_descriptor.ml:518-532`). 쓰기 runtime 은 `cwd` 를 읽지 않는다. `cwd` 를 보낸 호출은 `cwd` 없이 풀린 경로에 쓴다.
- `Grep`: 검색 handler 는 `path`, `pattern`, `type`, `glob`, `op` 를 읽는다 (`lib/keeper/keeper_workspace_ops.ml:21-26`, `lib/keeper/keeper_workspace_read_ops.ml:231-248`). `head_limit`, `-n`, `-C`, `output_mode` 는 읽지 않는다.

## 3. 실측

Keeper tool-call ledger 를 읽기만 했다. 도구 이름, 키 이름, 건수만 뽑았다.
선언은 기준 커밋의 것이다. 기간 안에 선언이 바뀐 도구는 틀리게 셀 수 있다.

### 3.1 31일 (2026-11-05 ~ 2026-12-05 UTC)

`open_census.py` 결과다. `tool_call` 행은 739,780개다.

- 지금 열린 73개 중 Keeper 가 부른 도구는 39개, 호출은 115,772건이다.
- 그중 맨 위에 모르는 키를 실은 호출은 13개 도구 575건이다. 성공 514, 다른 이유로 실패 35, 거절 26 이다. 거절 26건은 닫힌 `[keeper_projection]` 이 막은 Board 도구다.
- `params` 를 적고 flag 는 없는 안쪽 object 15곳에서는 모르는 키가 0건이다.

| 도구 | 모르는 키를 실은 호출 / 전체 | 결과 | 키 (건수) |
|---|---|---|---|
| `Grep` | 354 / 8,708 | 성공 340, 실패 14 | `head_limit` 325, `output_mode` 34, `-C` 33, `-n` 23, `cwd` 8, `-A` 8, `-B` 4 |
| `masc_board_post_get` | 115 / 35,498 | 성공 114, 실패 1 | `include_comments` 50, `comment_id` 45, `offset` 12, `limit` 7, `compact` 3 |
| `Write` | 47 / 11,365 | 성공 45, 실패 2 | `cwd` 44 |
| `keeper_broadcast` | 17 / 731 | 성공 4, 실패 13 | `message` 13, `mention` 4 |
| `keeper_tasks_list` | 7 / 7,783 | 성공 7 | `filter` 2, `tasks` 1, `priority` 1, `task_id` 1, `keeper` 1, `owner` 1 |
| `keeper_tool_search` | 4 / 3,302 | 실패 4 | `query` 4 |
| `keeper_task_create` | 2 / 506 | 성공 2 | `priority_note` 1, `description_note` 1 |
| `keeper_wiki_search` | 2 / 93 | 성공 2 | `limit` 2 |

나머지 다섯 도구(`masc_board_comment` 14, `masc_board_list` 9, `masc_board_post` 2, `masc_board_search` 1, `masc_board_comment_vote` 1)는 거절이거나 실패다.

### 3.2 5일 (2026-12-01 ~ 2026-12-05 UTC)

`undeclared.py`, `follow.py` 결과다. 행은 107,942개다.

- 모르는 키를 실은 호출은 19개 도구 62건이다. 거절 42, 열린 도구에서 성공 10 이다.
- 거절 42건 뒤: 같은 턴에 고친 호출 31건(74%), 같은 키를 다시 보낸 호출 8건, 뒤이은 호출 없음 3건. 다음 호출까지 중앙값은 6초다.
- 성공 10건 뒤: 같은 턴에 고친 호출 1건, 같은 키를 다시 보낸 호출 2건, 뒤이은 호출 없음 6건.

거절은 고쳐진다. 조용한 성공은 고쳐지지 않는다.

## 4. 바꾸는 것

### 4.1 규칙

`params` 로 필드를 적은 object 는 닫힌다. 적지 않은 키는 거절한다.
열려면 그 object 에 `additional_properties = true` 를 적는다.

| 자리 | flag 없음 | `true` | `{ type = ... }` 표 |
|---|---|---|---|
| 맨 위 | `additionalProperties: false` | `additionalProperties: true` | 받지 않음 (지금과 같음) |
| `[keeper_projection]`, `[agent_core_projection]` | `false` | `true` | 받지 않음 |
| 안쪽 object 와 배열 원소, `params` 있음 | `false` | `true` | 그 type 의 값만 받음 (지금과 같음) |
| 안쪽 object 와 배열 원소, `params` 없음 | 내지 않음 (지금과 같음) | `true` | 지금과 같음 |

정한 것과 이유다.

- 맨 위는 인자가 0개여도 `false` 를 낸다. 인자 없는 도구는 지금도 인자를 거절한다. schema 가 같은 말을 하게 된다.
- projection 은 맨 위 값을 물려받지 않는다. projection 은 따로 선 schema 다. 없으면 닫힌다. 지금 flag 없는 projection 은 `masc_wiki_list` 하나고 인자가 0개라 동작이 같다.
- `params` 없는 안쪽 object 는 그대로 둔다. 선언이 필드를 하나도 적지 않았다. 닫으면 `{}` 만 통과한다. 이 14곳은 handler 의 parser 가 모양을 본다 (`masc_lane_act` 의 `action`, `masc_goal_upsert` 의 `measure`, `keeper_surface_post` 의 `blocks` 원소 등). loader 주석도 같은 이유를 적고 있다 (`lib/tool_surface/tool_definition_toml.ml:516-521`).
- `params` 있는 안쪽 object 는 맨 위와 같은 규칙을 따른다. 새로 닫히는 곳은 15곳, 도구 8개다: `keeper_task_create`, `masc_add_task`, `masc_task_set_goal`, `masc_tasks`, `masc_transition`, `masc_batch_add_tasks`, `masc_board_curation_submit`, `masc_board_post`.

### 4.2 loader

- `assemble_input_schema` 의 `additional_properties : bool option` 을 닫힌 타입으로 바꾼다.

  ```ocaml
  type undeclared_keys =
    | Refused   (* 선언에 flag 없음 *)
    | Admitted  (* additional_properties = true *)
  ```

- `assemble_input_schema` 는 `additionalProperties` 를 늘 낸다. `None -> []` 갈래가 사라진다.
- 안쪽 object 는 `typed_schema_json` (`:381-396`) 과 `items_json` (`:522-535`) 이 `params` 를 읽는 자리에서 같은 값을 붙인다. `params` 가 있고 `additional_properties` 키가 없으면 `false` 를 붙인다.
- 검사 코드(`tool_input_contract.ml`, agent_core 의 `tool_input_validation.ml`)는 고치지 않는다. schema 만 바뀐다.
- provider 로 가는 schema 에도 `additionalProperties` 가 실린다. 157개가 이미 싣고 있다. Gemini 는 `parametersJsonSchema` 로 받는다 (`packages/agent_core/lib/llm_provider/backend_gemini.ml:778-782`).

### 4.3 opt-out 을 쓰는 도구

지금은 없다. 5절의 세 가지를 고치면 73개 모두 닫을 수 있다.
`true` 는 handler 가 임의 키를 실제로 읽는 도구가 생길 때 쓴다.

## 5. 닫기 전에 고칠 곳

### 5.1 Grep

- `Grep` 은 번역 앞뒤로 같은 schema 에 두 번 검사받는다 (`lib/keeper/keeper_tool_descriptor.ml:788-792`, `lib/keeper/keeper_tool_descriptor_resolution.ml:110-116`).
- 번역 `translate_search_files` (`keeper_tool_descriptor.ml:536-562`) 가 하는 일은 둘이다. `-i` 를 지운다. `-i` 가 참이면 `pattern` 앞에 `(?i)` 를 붙인다. 나머지 키는 이름 그대로 넘긴다.
- 번역 뒤 입력이 갖는 이름은 `pattern`, `path`, `glob`, `type`, `endpoint` 다. 모두 `config/tools/Grep.toml` 이 적은 이름이다. 내부 이름은 생기지 않는다.
- 그래서 `Grep.toml` 을 닫아도 두 번째 검사는 맞는 호출을 거절하지 않는다.
- 다만 두 번째 검사는 번역된 모양을 공개 schema 에 댄다. 번역이 이름 하나를 바꾸는 날 닫힌 schema 가 맞는 호출을 거절한다. `Read` 는 이미 `file_path` 를 `path` 로 바꾼다 (`:451-464`).
- 고치는 방법: `Grep` 을 `Read`, `Edit`, `Write` 와 같은 `Validate_before_then_runtime_handler` 로 옮긴다. `Validate_before_and_after_translation` 은 쓰는 곳이 `Grep` 하나라 생성자째 지운다. `shape_changing_validation` 은 생성자가 하나 남으므로 타입을 지우고 `Shape_changing of { translate }` 로 줄인다.
- 도구 이름 문자열로 가르는 코드는 없다.
- handler 가 읽는 `op` 는 선언에 없다. 닫으면 닿지 않는다. 6절에서 지운다. 31일 동안 `op` 를 보낸 호출은 0건이다.

### 5.2 MCP 가 실행할 수 없는 도구: `keeper_task_claim`, `keeper_tasks_list`

- PR #54376 은 `keeper_task_claim.toml` 을 일부러 열어 뒀다. MCP 가 "use the keeper in-process task handler" 거절을 먼저 답하게 하려는 것이다. 모르는 키는 parser 가 손으로 거절한다 (`lib/task/tool_task_args.ml:57-89`).
- 원인은 순서다. MCP 는 인자 검사를 먼저 하고 (`lib/mcp_server_eio_execute.ml:321`), 그 뒤에 tag 를 보고 거절한다 (`:565-574`). `Mod_keeper_task` 도구 6개(`lib/unified_tool_registry.ml:25-35`)와 `Mod_code_query` (`:416-427`)가 같은 꼴이다.
- 이 endpoint 는 이 도구들을 어떤 인자로도 실행하지 못한다. 인자를 고쳐도 결과가 같다.
- 정한 것: opt-out 을 쓰지 않고 순서를 바꾼다. `dispatch_by_tag` 가 tag 를 먼저 본다. `Mod_keeper_task` 와 `Mod_code_query` 는 pre-hook 을 돌리지 않고 지금의 거절을 답한다. 나머지 tag 는 지금 순서 그대로다.
- 판단은 `module_tag` variant 로 한다. 새 Gate 가 아니다. 두 거절의 순서만 바뀐다.
- 이렇게 하면 `keeper_tasks_list` 와 나머지 네 도구도 같이 풀린다. `test/test_mcp_server_eio.ml:2713-2718` 의 단언은 그대로 통과한다.
- `keeper_task_claim` 은 다른 도구와 같이 닫힌다. `test/test_tool_input_validation.ml:2243-2264` 는 `task` 별칭이 schema 에서 거절되는 단언으로 바꾼다.
- Keeper 경로는 descriptor 검사를 거친 뒤 handler 로 간다 (`lib/keeper/keeper_tool_dispatch_runtime.ml:439-457`). parser 의 모르는 키 갈래는 닿지 않게 된다. 6절에서 지운다.

### 5.3 내부 이름 선언 네 개

- `tool_read_file`, `tool_edit_file`, `tool_write_file`, `tool_search_files` 는 handler 내부 이름의 선언이다. 맨 위가 열려 있다.
- 선언이 handler 와 다르다. `tool_read_file.toml` 은 `path`, `max_bytes` 를 적었다. 번역된 `Read` 입력은 `path`, `cwd`, `offset`, `limit`, `endpoint`, `include_source` 를 싣는다.
- Keeper 경로는 이 schema 를 쓰지 않는다. descriptor 의 공개 schema 로 검사하고 번역한 뒤 handler 로 간다.
- 이 schema 를 쓰는 곳은 MCP pre-hook 이다 (`lib/unified_tool_registry.ml:225-237` 가 등록한다). MCP 는 검사 뒤에 "keeper-internal" 로 거절한다 (`lib/mcp_server_eio_execute.ml:535-565`). 닫으면 어느 거절이 먼저 나오는지만 달라진다.
- 정한 것: 넷도 기본값을 따라 닫는다. 따로 다루지 않는다. descriptor 없이 이 schema 로 검사하는 길(`lib/keeper/keeper_tools_agent_core_handler.ml:98-104`)을 부르는 곳이 남았는지는 3단계 PR 에서 `rg` 로 확인한다.

## 6. 지우는 손 검사

닫힌 schema 가 먼저 거절하므로 아래는 닿지 않는다. 두 번째 검사로 남기지 않는다.

| 자리 | 하는 일 | 처리 |
|---|---|---|
| `lib/task/tool_task_args.ml:59-71` | `keeper_task_claim` 의 `task_id` 밖 키 거절 | 갈래를 지운다. `Claim_next` 와 `Claim_specific` 가르기는 남는다 |
| `lib/task/tool_task_handlers.ml:137-157` | `masc_add_task` 의 `valid_keys` 7개 | 지운다 |
| `lib/task/tool_task_handlers.ml:258-266` | `masc_task_set_goal` 의 `valid_keys` 2개 | 지운다 |
| `lib/task/tool_task_handlers.ml:321`, `:355-370` | `masc_batch_add_tasks` 원소의 `valid_item_keys` 5개와 `required_role`, `required_verifier_role` 거절 | 지운다 |
| `lib/task/tool_task_args.ml:18-32` | `contract` 의 `reject_unknown_fields` | 지운다. `contract` 는 `masc_add_task` 에서 이미 닫혀 있고 `keeper_task_create` 에서 새로 닫힌다 |
| `lib/keeper/keeper_workspace_ops.ml:26-65` | `Grep` 의 `op` 읽기와 `rg` 밖 값 거절 | 지운다 |

남기는 것도 적는다.

- `lib/task/tool_task.ml:367` 은 지우지 않는다. `creation_request_id` 를 다른 인자와 같이 쓰지 못하게 하는 조합 규칙이다. 선언된 이름끼리의 규칙이라 닫아도 죽지 않는다. `unknown_args` (`tool_task_args.ml:91-98`)는 이 한 곳 때문에 남는다.
- `lib/workspace/workspace_utils_paths_backend.ml:15-34` 는 `expected_workspace` 의 값을 본다. 이름 검사가 아니다.

위 표의 손 목록은 지금 선언과 같다. `masc_add_task` 는 선언 8개에서 `expected_workspace` 를 뺀 7개다. `masc_task_set_goal`, `masc_batch_add_tasks` 원소, `contract` 도 같다. 지워도 거절되는 집합이 달라지지 않는다.

## 7. 시험

- `test/test_tool_input_validation.ml:1111-1129` 는 `Keeper_schema.schemas` 16개만 본다. 이 시험을 모든 선언을 도는 시험으로 바꾼다.
- 목록은 선언에서 얻는다. `Embedded_config.file_list` 에서 `tools/` 아래 파일을 고르고 `Tool_definition_toml.load` 로 읽는다 (`test/test_tool_definition_toml.ml:789-798` 이 같은 길을 쓴다). 손으로 쓴 이름 목록과 개수는 두지 않는다.
- 선언마다 맨 위 schema, 두 projection 에 같은 검사를 한다.
  1. 선언이 적은 이름에 없는 키 하나를 만든다. 적힌 이름을 모두 이어 붙인 문자열을 쓴다.
  2. 그 키만 실은 인자를 `Tool_input_contract.check_arguments` 에 넣는다.
  3. schema 의 `additionalProperties` 가 `true` 가 아니면 `Unsupported_fields` 나 `Arguments_for_fieldless_schema` 로 거절돼야 한다. `true` 면 이 이유로 거절되면 안 된다.
- 안쪽 object 는 schema 를 내려가며 본다. `properties` 가 있는 object 는 `additionalProperties` 키를 가져야 한다.
- loader 시험(`test/test_tool_definition_toml.ml`)에 네 경우를 더한다. flag 없는 맨 위, flag 없는 projection, `params` 있는 안쪽 object, `params` 없는 안쪽 object.
- 동작 시험 둘을 더한다. `keeper_tasks_list` 에 `owner` 를 실으면 거절이 오고 목록이 오지 않는다. `Write` 에 `cwd` 를 실으면 파일이 생기지 않는다.
- 화면 문구나 건수를 고정하는 시험은 만들지 않는다.

## 8. ledger 가 보여 주지 않는 호출자

| 호출자 | 인자가 남는 곳 | 측정 |
|---|---|---|
| Keeper 가 아닌 MCP client | 공개되지 않은 도구는 audit 에 키 이름이 남는다 (`lib/mcp_server_eio_execute.ml:167-189`) | 31개 일자 파일, 136건, 도구 18개. 열린 도구에 모르는 키는 3건: `masc_wiki_search` 의 `limit` 2, `masc_wiki_read` 의 `page` 1 |
| 공개 도구를 부르는 MCP client | 키 이름이 남는 저장소를 찾지 못했다 | 측정 못 함 |
| 사람 MCP | `lib/server/server_person_mcp.ml:337-347` | 도구 9개가 이미 닫혀 있다. 바뀌지 않는다 |
| schedule | `schedules.json` 의 `payload.body` | 194건. `masc.keeper_wake` 193, `masc.lane_act` 1. 호스트 도구 인자를 담은 payload 는 0건 |
| 도구 schema 로 검사하는 HTTP route | `server_routes_http_routes_activity.ml:188`, `..._dos.ml:119`, `..._msx.ml:109` | schedule, DOS, MSX 도구는 이미 닫혀 있다. 바뀌지 않는다 |
| handler 를 직접 부르는 서버 코드 | schema 검사를 거치지 않는다 | 바뀌지 않는다 |
| composition | `Composition_tool` 을 만드는 코드가 `lib/` 에 없다 | 저장된 인자를 찾지 못했다 |

- schedule 은 두 종류만 받는다 (`lib/schedule/schedule_supported_kinds.ml:18-24`). `masc.keeper_wake` 는 Keeper 에게 가는 글이다. `masc.lane_act` 의 `action` 은 Add-on 이 낸 schema 로 검사한다.
- 저장된 인자를 닫힌 schema 로 다시 읽는 길은 찾지 못했다. 옮길 데이터가 없다. 변환 코드는 만들지 않는다.

## 9. 건드리지 않는 것

- Lane Add-on export 와 외부 MCP 도구의 schema 는 `config/tools` 에서 오지 않는다. loader 를 거치지 않는다. 이 RFC 는 바꾸지 않는다.
- `External_export` 계약(`lib/tool_input_contract/tool_input_contract.ml:1017-1029`)은 원격 schema 가 스스로 닫았을 때만 거절한다. 그대로 둔다.
- 거절 문구, 실패 분류, telemetry 는 그대로 둔다.
- `Grep` 에 `head_limit` 같은 인자를 새로 만드는 일은 이 RFC 밖이다 (13절 1번).

## 10. PR 단계

한 native stack 으로 올린다. 각 층은 파일 8개 이하다.
아래층이 먼저 들어가도 main 은 맞는 호출을 거절하지 않는다.

| 층 | 바꾸는 것 | 증명하는 것 | hosted suite |
|---|---|---|---|
| 1 | `lib/mcp_server_eio_execute.ml` 의 순서. `test/test_mcp_server_eio.ml` 에 닫힌 `Mod_keeper_task` 도구가 모르는 키를 받아도 routing 거절을 답하는 경우 추가 | MCP 가 실행 못 하는 도구는 인자와 무관하게 같은 거절을 답한다. 동작이 바뀌는 호출은 이 두 tag 의 도구를 인자 검사에 걸리는 인자로 부른 MCP 호출뿐이고, 그 호출은 전에도 거절이었다 | `test_mcp_server_eio` |
| 2 | `Grep` 의 검사 방식. `keeper_tool_descriptor.ml`, `.mli`, `keeper_tool_descriptor_resolution.ml`, `test/test_keeper_tool_descriptor_registry_integrity.ml:868` | 선언된 인자를 모두 실은 `Grep` 호출이 통과한다. 생성자 하나가 사라진다 | `test_keeper_tool_descriptor_registry_integrity`, `test_keeper_tool_dispatch_runtime` |
| 3 | loader 기본값. `tool_definition_toml.ml`, `.mli`, `test_tool_definition_toml.ml`, `test_tool_input_validation.ml`, 동작 시험 둘, `docs/spec/00-glossary.md:1549` 둘레, `lib/tool_schemas/tool_schemas_filesystem_files.ml:10-15` 주석 | 모든 선언이 닫힌다. 7절의 시험이 선언을 돌며 확인한다 | `test_tool_definition_toml`, `test_tool_input_validation`, `test_keeper_task_outcomes`, `test_keeper_tool_dispatch_runtime`, `test_mcp_server_eio` |
| 4 | 6절의 손 검사 삭제와 그 시험 정리 | 지운 뒤에도 같은 호출이 schema 에서 거절된다 | `test_keeper_task_outcomes`, `test_tool_input_validation` |

- 3층을 올리기 전에 3층 가지에서 전체 suite 를 한 번 돌린다. 열린 도구에 모르는 키를 싣던 시험 fixture 가 드러난다. 두 동작에서 모두 맞는 fixture 수정은 3층 아래에 층을 하나 더 두고 넣는다. 3층이 8개를 넘으면 이 층으로 덜어 낸다.
- 3층은 4층보다 먼저다. 손 검사를 먼저 지우면 `keeper_task_claim` 이 모르는 키를 받고 다음 task 를 잡는다.
- hosted 실행은 `gh workflow run test.yml --ref <branch> -f suite=<suite> -f minimal=true` 다. 로컬 dune 은 쓰지 않는다.
- 3층 증명: loader 의 기본값을 되돌리면 7절의 시험이 실패해야 한다.

## 11. 전후 측정

설치한 날을 빼고 앞 이틀과 뒤 이틀(UTC 하루 전체)을 견준다.
스크립트는 저장소에 넣지 않는다. PR 본문에 붙인다.

- `python3 -I open_census.py <repo> <first> <last>`: 선언이 닫히지 않은 도구에서 모르는 키를 싣고 성공한 호출. 3층 뒤에는 열린 도구가 0개라 0건이어야 한다. 기준은 31일 514건이다.
- `python3 -I undeclared.py <first> <last>`: 모르는 키를 실은 호출의 결과 분포. `ok` 가 거절로 옮겨 간다. 기준은 5일 62건 중 거절 42, 성공 10 이다.
- `python3 -I follow.py <first> <last>`: 거절 뒤 같은 턴에 고친 비율. 기준 42건 중 31건(74%). 같은 키를 다시 보낸 호출은 기준 42건 중 8건이다.
- `Grep` 은 따로 본다. 기준은 31일 8,708건 중 354건(4.1%)이 모르는 키를 실었다. 거절 뒤 고친 비율과 반복 건수를 도구별로 뽑는다.
- 총량이 아니라 비율과 호출당 값으로 견준다. 하루 호출 수가 크게 다르다.

## 12. 위험

- handler 가 선언에 없는 키를 실제로 읽는 도구가 남아 있으면 그 호출이 거절된다. 찾은 것은 `Grep` 의 `op` 하나다. 73개 handler 를 줄 단위로 다 읽지는 않았다. 31일 ledger 에 나온 키 가운데 handler 가 읽는 것으로 확인된 키는 없다. `keeper_broadcast` 의 `mention` 4건은 확인하지 못했다.
- `Grep` 거절이 늘어난다. 31일 기준 하루 11건쯤이다. 호출자는 `head_limit` 같은 다른 제품의 인자 이름을 쓴다. 지금은 무시되고 결과가 통째로 온다. 닫으면 선언된 이름을 적은 거절이 온다. 한 번 더 부르는 비용이 생긴다.
- 거절이 턴을 끝내는 vendor CLI 가 있으면 비용이 커진다. 5일 기준 거절 42건 중 39건은 같은 턴에 다음 호출이 있었다. 3건은 모른다.
- 새로 닫히는 안쪽 object 15곳의 parser 가 선언 밖 키를 읽을 수 있다. `expected_workspace`, `contract`, `masc_batch_add_tasks` 원소는 선언과 같음을 확인했다. `handoff_context` 와 Board 의 네 원소는 3층에서 parser 를 읽고 확인한다. 31일 동안 이 15곳에 모르는 키는 0건이다.
- Keeper 가 아닌 MCP client 가 공개 도구에 모르는 키를 보내는지는 모른다. 닫으면 거절로 드러난다.
- 운영 값은 늘지 않는다. 새 설정 키, 새 Gate, 새 저장 필드는 없다.

## 13. 소유자가 정할 것

1. `Grep` 에 `head_limit`, `-n`, `-C` 를 진짜 인자로 만들지. 이 RFC 는 만들지 않고 거절한다. 31일 수요는 `head_limit` 325건, `-C` 33건, `-n` 23건이다.
2. 남는 `additional_properties = false` 210줄(파일 167개)을 지울지. 기본값이 닫힘이면 이 줄은 뜻이 없다. 지우려면 파일 167개를 한 번에 고치는 PR 이 하나 필요하다. 지운 뒤에는 loader 가 `false` 를 거절하게 해서 쓰는 방법을 하나로 둘 수 있다. 권하는 쪽은 지우는 것이다. 파일 수 규칙의 예외라 묻는다.
3. `Write` 의 `cwd`. 이 RFC 는 거절한다. `Edit` 은 `cwd` 를 선언하고 경로에 붙인다 (`lib/keeper/keeper_tool_descriptor.ml:486-516`). `Write` 에도 선언할지는 따로 정한다. 31일 44건이다.

## 14. 고르지 않은 길

- 조용한 성공이 나온 네 도구만 닫기. 손으로 하나씩 닫는 일을 또 한 번 하는 것이다. 31일로 넓히면 조용한 성공은 네 개가 아니라 일곱 도구에서 나온다. 다음 도구가 생기면 또 열린 채로 들어온다.
- 모든 파일이 flag 를 적게 하기. 73개 파일에 줄을 더하고 loader 에 필수 키를 하나 더 둔다. 적는 값은 거의 모두 `false` 다. 기본값 하나로 같은 결과가 나온다.

## 15. 확인하지 못한 것

- 아무것도 빌드하거나 실행하지 않았다. 시험 영향은 `rg` 로 읽은 것이다. 열린 도구에 모르는 키를 싣는 시험 fixture 는 세지 못했다.
- 선언은 기준 커밋의 것으로 견줬다. 31일 안에 선언이 바뀐 도구의 건수는 틀릴 수 있다. `masc_board_post_get` 의 `include_comments` 와 `comment_id` 가 그럴 수 있다.
- ledger 에서 입력이 잘린 문자열로 남은 11,787행과 선언 파일이 없는 이름의 38,655행은 세지 않았다.
- vendor CLI bridge 는 한 종류만 따라갔다. 나머지 bridge 가 같은 검사 함수로 들어오는지는 줄 단위로 보지 않았다.
- 공개 도구를 부르는 MCP client 의 인자 키는 남는 곳을 찾지 못했다.
- 73개 handler 가 읽는 키를 선언과 하나씩 견주지 않았다. 견준 것은 task 도구, `Grep`, `Write`, `keeper_tasks_list`, `expected_workspace` 다.
