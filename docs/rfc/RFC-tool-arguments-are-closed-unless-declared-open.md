---
rfc: "tool-arguments-are-closed-unless-declared-open"
title: "Refuse a tool argument the declaration does not name, unless the declaration opts out"
status: Draft
created: 2026-12-05
updated: 2026-12-06
author: claude
related: []
---

# 선언에 없는 도구 인자는 거절한다

기준 커밋은 `53ea862d611` (main) 이다. 실측은 2026-12-05T22:15Z 에 다시 셌다.
코드는 읽기만 했다. 빌드와 시험은 돌리지 않았다.

## 1. 요약

- 지금은 `config/tools/<tool>.toml` 에 `additional_properties = false` 를 적은 도구만 모르는 인자를 거절한다. 230개 중 157개가 적었고 73개는 적지 않았다.
- 적지 않은 73개에서는 모르는 인자가 handler 까지 간다. handler 는 그 인자를 읽지 않는다. 호출은 성공으로 끝난다.
- 맨 위가 열린 73개 중 65개는 Keeper 경로에서도 schema 가 열려 있다. 나머지 8개는 닫힌 `[keeper_projection]` 을 쓴다. 이 수는 선언 파일 전체를 센 것이다. Keeper 가 부를 수 없는 운영자 전용 도구와 내부 이름(`tool_*_file`)도 들어 있다.
- 31일 동안 Keeper 가 이 65개에 schema 밖 인자를 실어 보낸 호출은 549건이다. 514건이 성공으로 끝났다. 거절은 0건이다.
- 이 RFC 는 기본값을 뒤집는다. 선언이 이름을 적지 않은 인자는 거절한다. 열어 두려면 그 선언에 `additional_properties = true` 를 적는다.
- 지금 열어 둘 도구는 없다. `Grep` 과 `keeper_task_claim` 도 닫는다. 둘을 닫기 전에 고칠 곳은 5절에 있다.
- 닫고 나면 손으로 쓴 인자 이름 검사 네 곳이 죽는다. 지운다.

## 2. 지금 동작

### 2.1 선언이 schema 가 되는 길

- `lib/tool_surface/tool_definition_toml.ml:736-753` `assemble_input_schema` 가 schema 를 만든다. `additional_properties` 가 없으면 `additionalProperties` 를 내지 않는다 (`:748-750`).
- 맨 위 값은 `:835-841` 에서, `[keeper_projection]` 과 `[agent_core_projection]` 값은 `:767-774` 에서 읽는다.
- 안쪽 object 인자는 `:322-344`, 배열 원소 object 는 `:472-494` 에서 읽는다. 여기서는 boolean 과 `{ type = ... }` 표를 둘 다 받는다.
- 서버가 도는 동안 loader 가 읽는 것은 바이너리에 든 `config/tools` 다 (`lib/tool_surface/tool_definition_embedded.ml:5-10`).
- 빌드 때는 `bin/gen_board_tool_registry.ml:128` 이 `config/tools/masc_board_*.toml` 을 디스크에서 읽는다. 여기서 쓰는 값은 `identity_fields` 하나다 (`:132-141`). schema 는 쓰지 않는다.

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
- projection 이 없는 Board 도구는 Keeper 가 보는 schema 가 맨 위와 다르다. 맨 위 schema 에서 `identity_fields` 를 뺀 것이다 (`lib/keeper/keeper_tool_descriptor.ml:1058`, `:1366-1375`). 맨 위가 열려 있으면 이 schema 도 열려 있다. 이런 도구는 8개다.
- 그래서 Keeper 경로에서 열린 schema 는 73개가 아니라 65개다. 그중 5개는 인자가 하나도 없다.

### 2.2 검사

- `lib/tool_input_contract/tool_input_contract.ml:234-248`: `additionalProperties` 가 `false` 일 때만 모르는 이름을 모은다.
- `:368-384` `schema_shape_error`: 거절 문구에 모르는 이름과 선언된 이름을 같이 적는다.
- `:963-1086` `check_arguments`: `Host_tool` 은 `_` 로 시작하는 키를 먼저 뗀다 (`:12-18`, `:965`). 호출자 표시 `_agent_name` 이 이 길로 빠진다 (`lib/mcp_actor_injection.ml:3`).
- 안쪽 object 는 `packages/agent_core/lib/tool_input_validation.ml:342-404` 가 같은 규칙으로 본다.

### 2.3 경로별 검사 자리

| 경로 | 검사하는 곳 | 쓰는 schema |
|---|---|---|
| API runtime 의 Keeper | `packages/agent_core/lib/agent/agent_tools.ml:778`, 이어서 `lib/keeper/keeper_tools_agent_core_handler.ml:87`, `lib/keeper/keeper_tools_agent_core_bundle.ml:619` → `lib/keeper/keeper_tool_descriptor_resolution.ml:85-123` | descriptor 의 schema. projection 이 있으면 projection (`lib/keeper/keeper_tool_descriptor.ml:1374`, `:1737`). projection 없는 Board 도구는 맨 위 schema 에서 `identity_fields` 를 뺀 것 (`:1366-1375`) |
| vendor CLI bridge 의 Keeper | bridge 는 `tool.call` 만 부른다 (`lib/runtime/runtime_claude_code.ml:1041`). 검사는 `lib/keeper/keeper_tool_dispatch_runtime.ml:439-449` 가 같은 함수로 한다 | 같음 |
| MCP `tools/call` | pre-hook 등록 `lib/mcp_server_eio.ml:91`, 실행 `lib/mcp_server_eio_execute.ml:321` → `lib/tool_input_validation.ml:101-107` | 맨 위 schema (`Tool_dispatch.lookup_schema`) |
| 사람 MCP | `lib/server/server_person_mcp.ml:337-347` | 맨 위 schema. 이 도구 9개는 이미 모두 닫혀 있다 |
| Add-on export | `lib/mcp_server_eio_protocol.ml:1004` → `Tool_dispatch.guarded_external_dispatch` (`lib/tool/tool_dispatch.ml:228-238`) | Add-on 이 낸 schema |

### 2.4 열린 도구에서 일어나는 일

- `keeper_tasks_list`: `lib/keeper/keeper_tool_task_runtime.ml:360-361` → `lib/keeper/keeper_tasks_list_query.ml:29-43`. `assignee`, `goal_id`, `query`, `task_ids` 만 이름으로 읽는다. `keeper` 나 `owner` 를 보내면 거르지 않은 첫 쪽이 온다.
- `Write`: `translate_write_file` 은 선언하지 않은 키를 그대로 넘긴다 (`lib/keeper/keeper_tool_descriptor.ml:520-534`). 쓰기 runtime 은 그 가운데 `path` 만 읽는다. `file_path` 와 함께 `path` 를 보내면 입력에서 먼저 적힌 쪽에 쓴다. `cwd` 는 선언되어 있고 `Edit` 과 같은 함수로 경로에 붙는다 (13절 3).
- `Grep`: 검색 handler 는 `path`, `cwd`, `pattern`, `type`, `glob`, `endpoint`, `op` 를 읽는다 (`lib/keeper/keeper_workspace_ops.ml:21-26`, `lib/keeper/keeper_workspace_read_ops.ml:163-172`, `:231-248`). 선언에 없는 `limit` 도 읽는다 (`lib/keeper/keeper_tool_shared_runtime.ml:321-323`). 값이 없으면 40줄이고, 있으면 1~200 으로 맞춘다. `head_limit`, `-n`, `-C`, `output_mode` 는 읽지 않는다. 그래서 `head_limit` 를 실은 호출도 40줄까지만 받았다.
- projection 없는 Board 도구 가운데 Keeper 가 부를 수 있는 것은 여섯 개다 (`lib/keeper/keeper_tool_descriptor.ml:1392-1415`). 괄호 안은 schema 에서 빠진 identity field 다.
  - `masc_board_close` (`closed_by`), `masc_board_comment_vote` (`voter`), `masc_board_delete` (`author`)
  - `masc_board_post_update` (`author`), `masc_board_reaction` (`user_id`), `masc_board_reopen` (`reopened_by`)
- Keeper 가 이 field 를 보내면 열린 schema 를 지난다. 그 뒤 `bind_board_identity` 가 값을 Keeper 이름으로 덮어쓴다 (`lib/keeper/keeper_tool_board_runtime.ml:91-96`). Keeper 는 덮어쓴 것을 알 수 없다.

## 3. 실측

Keeper tool-call ledger 를 읽기만 했다. 도구 이름, 키 이름, 건수만 뽑았다.
선언은 기준 커밋의 것이다. 기간 안에 선언이 바뀐 도구는 틀리게 셀 수 있다.

schema 밖 키는 그 경로가 검사에 쓰는 schema 로 가렸다. 선언의 `params` 전체로 가리지 않았다.

- Keeper 경로: `[keeper_projection]` 이 있으면 projection. 없으면 맨 위 `params` 에서 `identity_fields` 를 뺀 것.
- MCP 경로: 맨 위 `params`. 8절의 audit 에만 쓴다.

### 3.1 31일 (2026-11-05 ~ 2026-12-05 UTC)

`keeper_path_census.py` 결과다. `tool_call` 행은 740,088개다. 12-05 는 측정 시각까지의 행이다.

- Keeper 경로에서 열린 65개 중 Keeper 가 부른 도구는 32개, 호출은 71,993건이다.
- 그중 schema 밖 키를 실은 호출은 9개 도구 549건이다. 성공 514, 다른 이유로 실패 35, 거절 0 이다.
- projection 이 닫힌 Board 도구에서는 4개 도구 46건이 거절됐다. `masc_board_comment` 31, `masc_board_list` 12, `masc_board_post` 2, `masc_board_search` 1 이다. 이 중 `author` 를 보낸 호출이 17건이다.
- 2.4절의 Board 도구 여섯 개는 1,164번 불렸다. identity field 를 보낸 호출은 0건이다.
- `params` 를 적고 flag 는 없는 안쪽 object 15곳에서는 모르는 키가 0건이다 (`open_census.py`).
- 닫힌 schema 에서 schema 밖 키를 싣고 성공한 호출이 31일에 807건 있다. 기간 안에 선언에서 빠진 키다. GitHub API 의 파일 내력으로 확인했다. `masc_schedule_create` 는 11-23 #54500 에서 `source` 를 빼고 11-27 에 Lane 필드를 따로 나눴다. `masc_dashboard` 는 11-14 #51990 에서 닫혔다. `keeper_artifact_draft` 는 11-28 #55387, 12-01 #56108 에서 인자가 바뀌었다. `masc_goal_upsert` 는 11-18 #52903 에서 `target_value`·`metric` 대신 타입 있는 measure 를 받게 됐다. 성공한 4건은 그 전인 11-16~17 이다. 검사를 건너뛰는 길은 아니다. 3절의 거절 건수는 출력 문구로 가려서 이 영향을 받지 않는다.

| 도구 | schema 밖 키를 실은 호출 / 전체 | 결과 | 키 (건수) |
|---|---|---|---|
| `Grep` | 354 / 8,708 | 성공 340, 실패 14 | `head_limit` 325, `output_mode` 34, `-C` 33, `-n` 23, `cwd` 8, `-A` 8, `-B` 4, 그 밖 5 |
| `masc_board_post_get` | 115 / 35,536 | 성공 114, 실패 1 | `include_comments` 50, `comment_id` 45, `offset` 12, `limit` 7, `compact` 3, 그 밖 4 |
| `Write` | 47 / 11,368 | 성공 45, 실패 2 | `cwd` 44, 그 밖 3 |
| `keeper_broadcast` | 17 / 731 | 성공 4, 실패 13 | `message` 13, `mention` 4 |
| `keeper_tasks_list` | 7 / 7,786 | 성공 7 | `filter` 2, `tasks` 1, `priority` 1, `task_id` 1, `keeper` 1, `owner` 1 |
| `keeper_tool_search` | 4 / 3,306 | 실패 4 | `query` 4 |
| `keeper_task_create` | 2 / 506 | 성공 2 | `priority_note` 1, `description_note` 1 |
| `keeper_wiki_search` | 2 / 93 | 성공 2 | `limit` 2 |
| `masc_board_comment_vote` | 1 / 983 | 실패 1 | `vote` 1 |

호출 뒤에 같은 호출자가 15분 안에 같은 도구를 다시 부른 첫 호출을 봤다.

- 거절 607건 뒤 (닫힌 schema 전체): 같은 턴에 그 키 없이 다시 부른 호출 448건(74%), 다음 턴에 고친 호출 9건, 같은 키를 다시 보낸 호출 128건(21%), 다른 schema 밖 키 1건, 뒤이은 호출 없음 21건. 다음 호출까지 중앙값은 5초다.
- 열린 도구에서 성공한 514건 뒤: 같은 키를 다시 보낸 호출 355건(69%), 고친 호출 68건(13%), 다른 schema 밖 키 6건, 뒤이은 호출 없음 85건.

### 3.2 5일 (2026-12-01 ~ 2026-12-05 UTC)

같은 스크립트 결과다. 행은 108,214개다.

- schema 밖 키를 실은 호출은 19개 도구 62건이다. 닫힌 schema 에서 거절 42, 성공 3, 다른 이유로 실패 2 다. 열린 schema 에서 성공 10, 다른 이유로 실패 5 다.
- 거절 42건 뒤: 같은 턴에 고친 호출 31건(74%), 같은 키를 다시 보낸 호출 8건, 뒤이은 호출 없음 3건. 다음 호출까지 중앙값은 6초다.
- 성공 10건 뒤: 같은 턴에 고친 호출 1건, 다음 턴에 고친 호출 1건, 같은 키를 다시 보낸 호출 2건, 뒤이은 호출 없음 6건.

거절은 고쳐진다. 조용한 성공은 같은 키로 되풀이된다.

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
- projection 없는 Board 도구의 Keeper schema 는 맨 위를 따라 닫힌다. `remove_schema_fields` 는 `properties` 와 `required` 만 고치고 `additionalProperties` 는 그대로 넘긴다 (`lib/keeper/keeper_tool_descriptor.ml:1058`). 따로 고칠 코드는 없다.
- 그러면 Keeper 가 보낸 identity field 는 거절된다. 뜻한 동작이다. Keeper 는 그 값을 정할 수 없다. 지금은 말없이 덮어쓴다. `[keeper_projection]` 이 닫힌 Board 도구 여덟 개는 이미 거절한다. MCP 경로는 맨 위 schema 를 쓰므로 identity field 를 지금처럼 받는다.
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

지금은 없다. 5.1절과 5.2절을 고치면 73개 모두 닫을 수 있다.
`true` 는 handler 가 임의 키를 실제로 읽는 도구가 생길 때 쓴다.

## 5. 닫기 전에 고칠 곳

### 5.1 Grep

- 이 RFC 를 쓸 때 `Grep` 은 번역 앞뒤로 같은 schema 에 두 번 검사받았다. 두 번째 검사는 번역된 모양을 공개 schema 에 댔다. 번역이 이름 하나를 바꾸면 닫힌 schema 가 맞는 호출을 거절했을 것이다.
- 2층(#57508)이 고쳤다. 이제 `Grep` 은 `Read`, `Edit`, `Write` 처럼 번역 앞에서 한 번만 검사받는다. 두 번 검사하던 생성자와 타입은 지웠다. 번역은 `Shape_changing { translate = translate_search_files }` 하나다 (`lib/keeper/keeper_tool_descriptor.ml:790-791`).
- 번역 `translate_search_files` (`keeper_tool_descriptor.ml:538-563`) 가 하는 일은 둘이다. `-i` 를 지운다. `-i` 가 참이면 `pattern` 앞에 `(?i)` 를 붙인다. 나머지 키는 이름 그대로 넘긴다.
- 번역 뒤 입력이 갖는 이름은 `pattern`, `path`, `cwd`, `glob`, `type`, `endpoint` 다. 모두 `config/tools/Grep.toml` 이 적은 이름이다. 내부 이름은 생기지 않는다.
- 도구 이름 문자열로 가르는 코드는 없다.
- handler 가 읽는 `op` 와 `limit` 은 선언에 없다. 닫으면 둘 다 닿지 않는다. `limit` 은 늘 40 이 된다. 6절에서 지운다. 31일 동안 `op` 를 보낸 호출은 0건, `limit` 은 1건이다.

### 5.2 MCP 가 실행할 수 없는 도구: `keeper_task_claim`, `keeper_tasks_list`

- PR #54376 은 `keeper_task_claim.toml` 을 일부러 열어 뒀다. MCP 가 "use the keeper in-process task handler" 거절을 먼저 답하게 하려는 것이다. 모르는 키는 parser 가 손으로 거절한다 (`lib/task/tool_task_args.ml:57-89`).
- 원인은 순서다. MCP 는 인자 검사를 먼저 하고 (`lib/mcp_server_eio_execute.ml:321`), 그 뒤에 tag 를 보고 거절한다 (`:565-574`). `Mod_keeper_task` 와 `Mod_code_query` (`:416-427`)가 같은 꼴이다.
- `Mod_keeper_task` 를 받는 도구는 8개다. `task_descriptor` 로 만든 descriptor 가 모두 `Tool_task_dispatch` 를 쓰고 (`lib/keeper/keeper_tool_descriptor.ml:1446-1456`), 그 handler 의 tag 가 `Mod_keeper_task` 다 (`lib/unified_tool_registry.ml:89`).
  - `keeper_tasks_list`, `keeper_tasks_audit`, `keeper_broadcast`, `keeper_task_claim`
  - `keeper_task_create`, `keeper_task_done`, `keeper_task_cancel`, `keeper_task_release`
- 여덟 개 모두 맨 위가 열려 있다. `lib/unified_tool_registry.ml:25-35` 의 이름 6개는 `tag_of_name` (`:130-142`) 에만 쓰인다. `cancel` 과 `release` 는 descriptor 쪽에서 같은 tag 를 받는다.
- 이 endpoint 는 이 도구들을 어떤 인자로도 실행하지 못한다. 인자를 고쳐도 결과가 같다.
- 정한 것: opt-out 을 쓰지 않고 순서를 바꾼다. `dispatch_by_tag` 가 tag 를 먼저 본다. `Mod_keeper_task` 와 `Mod_code_query` 는 pre-hook 을 돌리지 않고 지금의 거절을 답한다.
- 판단은 `module_tag` variant 로 한다. 새 Gate 가 아니다. 두 거절의 순서만 바뀐다.
- 나머지 tag 는 pre-hook 이 먼저인 지금 순서 그대로다. `Mod_external` 에도 MCP 가 실행하지 못하는 이름이 있다. 이 갈래는 tag 로 가를 수 없다. 5.3절에 적는다.
- 이렇게 하면 여덟 도구가 같이 풀린다. `test/test_mcp_server_eio.ml:2713-2718` 의 단언은 그대로 통과한다.
- `keeper_task_claim` 은 다른 도구와 같이 닫힌다. `test/test_tool_input_validation.ml:2243-2264` 는 `task` 별칭이 schema 에서 거절되는 단언으로 바꾼다.
- Keeper 경로는 descriptor 검사를 거친 뒤 handler 로 간다 (`lib/keeper/keeper_tool_dispatch_runtime.ml:439-457`). parser 의 모르는 키 갈래는 닿지 않게 된다. 6절에서 지운다.

### 5.3 MCP 가 인자 검사 뒤에 keeper-internal 로 거절하는 열린 도구

- `Mod_external` 이름은 MCP 에서 `Keeper_tool_boundary.dispatch` 로 간다. 이 함수는 `Keeper_tool_name` 으로 읽히는 이름만 실행한다 (`lib/keeper/keeper_tool_surface.ml:501-508`). 나머지는 "keeper-internal; not available on this MCP endpoint" 로 거절한다 (`lib/mcp_server_eio_execute.ml:535-565`).
- 실행할 수 있는지는 dispatch 가 이름을 읽어야 안다. tag 만으로는 가를 수 없다. 그래서 5.2절처럼 순서를 바꾸지 않는다. pre-hook 이 먼저 돈다.
- 열린 도구 가운데 이 길을 타는 것으로 확인한 것은 일곱 개다.
  - `tool_read_file`, `tool_edit_file`, `tool_write_file`, `tool_search_files`: handler 내부 이름의 선언이다.
  - `keeper_voice_agent`, `keeper_voice_listen`, `keeper_voice_speak`: `Tool_voice_dispatch` 를 쓴다 (`lib/keeper/keeper_tool_descriptor.ml:1441`).
- handler 의 tag 로 보면 같은 길인 열린 도구가 더 있다. `keeper_surface_*` 넷, `keeper_tool_search`, `keeper_wiki_read`, `keeper_wiki_search` 다 (`lib/unified_tool_registry.ml:90-127`).
- 닫은 뒤 달라지는 것은 하나다. MCP client 가 이 도구에 선언에 없는 키를 실으면 keeper-internal 거절 대신 인자 거절을 먼저 받는다. 키를 빼고 다시 부르면 keeper-internal 거절을 받는다. 앞에서도 뒤에서도 실행되지 않는다.
- `keeper_voice_agent` 는 인자가 0개다. 지금도 인자를 받으면 pre-hook 이 거절한다. 바뀌지 않는다.
- `tool_*` 넷은 선언이 handler 와 다르다. `tool_read_file.toml` 은 `path`, `max_bytes` 를 적었다. 번역된 `Read` 입력은 `path`, `cwd`, `offset`, `limit`, `endpoint`, `include_source` 를 싣는다.
- Keeper 경로는 `tool_*` schema 를 쓰지 않는다. descriptor 의 공개 schema 로 검사하고 번역한 뒤 handler 로 간다. 이 schema 를 쓰는 곳은 MCP pre-hook 이다 (`lib/unified_tool_registry.ml:225-237` 가 등록한다).
- 정한 것: 이 도구들도 기본값을 따라 닫는다. 따로 다루지 않는다. descriptor 없이 `tool_*` schema 로 검사하는 길(`lib/keeper/keeper_tools_agent_core_handler.ml:98-104`)을 부르는 곳이 남았는지는 3층 PR 에서 `rg` 로 확인한다.

### 5.4 호출자 이름으로 읽던 `agent_name`

- MCP 문은 둘이다. HTTP (`lib/server/server_mcp_transport_http.ml:211-215`, 부르는 곳 `:435`) 와 stdio (`lib/mcp_server_eio.ml:218-224`) 다. 둘 다 `tools/call` 마다 자격의 이름을 `_agent_name` 에 쓴다. 인자가 없는 호출에도 쓴다 (`lib/mcp_actor_injection.ml:5-30`).
- `Client_identity.from_mcp_params` 는 `_agent_name` 이 없을 때 밑줄 없는 `agent_name` 을 호출자 이름으로 읽는다 (`lib/client_identity.ml:188-192`). 읽는 길은 `Client_registry_eio.get_or_create_identity` 하나고 (`lib/client_registry_eio.ml:70-91`), 부르는 곳은 셋이다 (`lib/mcp_server_eio_execute.ml:91`, `lib/mcp_server_eio_call_tool.ml:561`, `lib/mcp_server_eio_protocol.ml:995`).
- 두 문이 `_agent_name` 을 늘 쓰므로 운영 경로에서 이 갈래는 호출자 이름을 정하지 못한다. `_agent_name` 이 이긴다. 이 갈래에 닿는 것은 문을 거치지 않고 executor 를 직접 부르는 시험뿐이다.
- 그래서 죽은 길이다. 살려서 선언하지 않는다. `supplied "agent_name"` 갈래를 지운다 (10절 5층).
- 3층이 바꾸는 것은 따로 있다. 열린 73개 중 72개는 `agent_name` 을 선언하지 않았다. `masc_operator_*` 다섯 개가 여기 든다. 이 도구에 `agent_name` 을 실으면 지금은 아무도 읽지 않고 호출이 지나간다. 3층 뒤에는 거절된다. 닫힌 157개 중 `agent_name` 을 선언하지 않은 152개는 이미 그렇게 거절한다.
- `agent_name` 을 대상 인자로 선언한 도구 6개는 그대로 받는다. `masc_broadcast`, `masc_agent_timeline`, `masc_agent_card`, `masc_agent_fitness`, `masc_get_metrics`, `masc_run_init` 이다.
- 보내는 쪽을 찾았다. 저장소 스크립트 가운데 `tools/call` 에 `agent_name` 을 싣는 것은 둘이고 (`scripts/harness/contract/golden_path_1_contract.sh:129`, `scripts/harness/contract/public_tool_live_sweep.sh:218`, `:302`), 받는 도구는 `masc_broadcast` 와 `masc_agent_timeline` 이다. TUI 와 dashboard 는 `tools/call` 에 싣지 않는다. audit 136건에서 `_agent_name` 은 136건, `agent_name` 은 0건이다.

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
| `lib/keeper/keeper_tool_shared_runtime.ml:321-323` | `Grep` 의 `limit` 읽기. 없으면 40, 있으면 1~200 으로 맞춘다 | 읽기를 지운다. 40 을 둘 곳은 13절 1번에서 정한다 |
| `lib/board_tool_adapter/board_tool_post.ml:340-344` | `masc_board_list` 가 `sort_by` 가 없으면 선언에 없는 `sort` 를 읽는다 | 별칭 읽기를 지운다. 이 별칭으로 handler 를 바로 부르는 시험(`test/test_tool_board_coverage.ml:2487`)은 `sort_by` 로 옮긴다 |
| `lib/board_tool_adapter/board_tool_format.ml:590-592` | `masc_board_post` 가 `judgment` 가 없으면 선언에 없는 `judgement` 를 읽는다 | 별칭 읽기를 지운다 |
| `lib/board_tool_adapter/board_tool_handlers.ml:324` | `masc_board_reaction` 이 `user_id` 가 없으면 선언에 없는 `user` 를 읽는다 | 별칭 읽기를 지운다 |

남기는 것도 적는다.

- `lib/task/tool_task.ml:367` 은 지우지 않는다. `creation_request_id` 를 다른 인자와 같이 쓰지 못하게 하는 조합 규칙이다. 선언된 이름끼리의 규칙이라 닫아도 죽지 않는다. `unknown_args` (`tool_task_args.ml:91-98`)는 이 한 곳 때문에 남는다.
- `lib/workspace/workspace_utils_paths_backend.ml:15-34` 는 `expected_workspace` 의 값을 본다. 이름 검사가 아니다.

위 표의 손 목록은 지금 선언과 같다. `masc_add_task` 는 선언 8개에서 `expected_workspace` 를 뺀 7개다. `masc_task_set_goal`, `masc_batch_add_tasks` 원소, `contract` 도 같다.

거절되는 집합은 한 곳에서 달라진다.

- `masc_batch_add_tasks` 의 `tasks[]` 원소 안에서 `_` 로 시작하는 키다. 지금은 `unknown_args` 가 건너뛴다 (`lib/task/tool_task_args.ml:91-98`, `lib/task/tool_task_handlers.ml:360`). 닫힌 schema 는 거절한다. `Host_tool` 이 `_` 키를 떼는 곳은 맨 위뿐이다 (`lib/tool_input_contract/tool_input_contract.ml:12-18`).
- 달라지는 시점은 손 검사를 지우는 4층이 아니라 원소 schema 가 닫히는 3층이다.
- 원소에 `_` 키를 넣는 코드는 찾지 못했다. 두 MCP 문은 `_agent_name` 을 맨 위에만 쓴다 (`lib/mcp_actor_injection.ml:5-11`). 이 도구를 부르는 저장소 스크립트 둘은 선언된 키만 싣는다 (`scripts/harness/perf/server_artifact_session.py:228`, `scripts/harness/contract/public_tool_live_sweep.sh:190`).
- Keeper ledger 전체에 이 도구 호출은 0건이다. audit 에는 21건이 있지만 원소의 키는 남지 않는다.
- 그래서 원소 안의 `_` 키는 따로 받지 않는다. 거절한다.

## 7. 시험

- `test/test_tool_input_validation.ml:1111-1129` 는 `Keeper_schema.schemas` 16개만 본다. 이 시험을 모든 선언을 도는 시험으로 바꾼다.
- 목록은 선언에서 얻는다. `Embedded_config.file_list` 에서 `tools/` 아래 파일을 고르고 `Tool_definition_toml.load` 로 읽는다 (`test/test_tool_definition_toml.ml:789-798` 이 같은 길을 쓴다). 손으로 쓴 이름 목록과 개수는 두지 않는다.
- 선언마다 맨 위 schema, 두 projection 에 같은 검사를 한다.
  1. 선언이 적은 이름에 없는 키 하나를 만든다. 적힌 이름을 모두 이어 붙인 문자열을 쓴다.
  2. 그 키만 실은 인자를 `Tool_input_contract.check_arguments` 에 넣는다.
  3. schema 의 `additionalProperties` 가 `true` 가 아니면 `Unsupported_fields` 나 `Arguments_for_fieldless_schema` 로 거절돼야 한다. `true` 면 이 이유로 거절되면 안 된다.
- Keeper descriptor 의 `input_schema` 에도 같은 검사를 한다. 목록은 descriptor registry 에서 얻는다. Board 도구는 `Board_tool_registry.identity_fields_for_board_name` 이 주는 이름을 실어 거절되는지 본다.
- 안쪽 object 는 schema 를 내려가며 본다. `properties` 가 있는 object 는 `additionalProperties` 키를 가져야 한다.
- loader 시험(`test/test_tool_definition_toml.ml`)에 네 경우를 더한다. flag 없는 맨 위, flag 없는 projection, `params` 있는 안쪽 object, `params` 없는 안쪽 object.
- 동작 시험 둘을 더한다. `keeper_tasks_list` 에 `owner` 를 실으면 거절이 오고 목록이 오지 않는다. `Write` 에 선언하지 않은 `mode` 를 실으면 거절이 오고 파일은 그대로다.
- 화면 문구나 건수를 고정하는 시험은 만들지 않는다.

## 8. ledger 가 보여 주지 않는 호출자

| 호출자 | 인자가 남는 곳 | 측정 |
|---|---|---|
| Keeper 가 아닌 MCP client | 공개되지 않은 도구는 audit 에 키 이름이 남는다 (`lib/mcp_server_eio_execute.ml:167-189`) | 31개 일자 파일, 136건, 도구 18개. 열린 도구에 모르는 키는 3건: `masc_wiki_search` 의 `limit` 2, `masc_wiki_read` 의 `page` 1. 밑줄 없는 `agent_name` 은 0건이다. `masc_operator_*` 호출은 이 136건에 없다 |
| 공개 도구를 부르는 MCP client | 키 이름이 남는 저장소를 찾지 못했다 | 측정 못 함 |
| 사람 MCP | `lib/server/server_person_mcp.ml:337-347` | 도구 9개가 이미 닫혀 있다. 바뀌지 않는다 |
| schedule | `schedules.json` 의 `payload.body` | 194건. `masc.keeper_wake` 193, `masc.lane_act` 1. 호스트 도구 인자를 담은 payload 는 0건 |
| 도구 schema 로 검사하는 HTTP route | `server_routes_http_routes_activity.ml:188`, `..._dos.ml:119`, `..._msx.ml:109` | schedule, DOS, MSX 도구는 이미 닫혀 있다. 바뀌지 않는다 |
| handler 를 직접 부르는 서버 코드 | schema 검사를 거치지 않는다 | 바뀌지 않는다 |
| composition | `Composition_tool` 을 만드는 코드가 `lib/` 에 없다 | 저장된 인자를 찾지 못했다 |

- schedule 은 두 종류만 받는다 (`lib/schedule/schedule_supported_kinds.ml:18-24`). `masc.keeper_wake` 는 Keeper 에게 가는 글이다. `masc.lane_act` 의 `action` 은 Add-on 이 낸 schema 로 검사한다.
- 저장된 인자를 닫힌 schema 로 다시 읽는 길은 찾지 못했다. 옮길 데이터가 없다. 변환 코드는 만들지 않는다.

## 9. 건드리지 않는 것

- 외부 MCP 도구와 바깥 Lane Add-on 의 schema 는 `config/tools` 에서 오지 않는다. loader 를 거치지 않는다. 이 RFC 는 바꾸지 않는다.
- 내장 Add-on worker 둘은 다르다. DOS 와 MSX worker 는 `config/tools` 에서 읽은 schema 를 export 한다 (`lib/dos_worker/dos_addon_worker.ml:69-72`, `lib/msx_worker/msx_addon_worker.ml:149-153`). `masc_dos_*` 13개와 `masc_msx_*` 14개는 이미 모두 닫혀 있다. 그래서 바뀌지 않는다.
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
| 5 | `lib/client_identity.ml:188-192` 의 `supplied "agent_name"` 갈래 삭제. `test/test_client_identity.ml` 과 `test/test_mcp_server_eio.ml` 에서 밑줄 없는 `agent_name` 으로 호출자를 정하던 fixture 를 `_agent_name` 으로 옮기고, fallback 을 고정하던 경우(`test/test_client_identity.ml:69-90`)를 지움 | 호출자 이름은 문이 쓴 `_agent_name` 에서만 온다 (5.4절) | `test_client_identity`, `test_mcp_server_eio` |

- 5층은 1~4층과 순서가 없다. 닫는 일은 5층 없이도 맞게 돈다. 따로 올려도 된다.
- 3층은 Board 도구 여섯 개의 Keeper schema 도 닫는다 (4.1절). 고칠 코드는 없다. 7절의 시험이 확인한다.
- 3층을 올리기 전에 3층 가지에서 전체 suite 를 한 번 돌린다. 열린 도구에 모르는 키를 싣던 시험 fixture 가 드러난다. 두 동작에서 모두 맞는 fixture 수정은 3층 아래에 층을 하나 더 두고 넣는다. 3층이 8개를 넘으면 이 층으로 덜어 낸다.
- 3층은 4층보다 먼저다. 손 검사를 먼저 지우면 `keeper_task_claim` 이 모르는 키를 받고 다음 task 를 잡는다.
- hosted 실행은 `gh workflow run test.yml --ref <branch> -f suite=<suite> -f minimal=true` 다. 로컬 dune 은 쓰지 않는다.
- 3층 증명: loader 의 기본값을 되돌리면 7절의 시험이 실패해야 한다.

## 11. 전후 측정

설치한 날을 빼고 앞 이틀과 뒤 이틀(UTC 하루 전체)을 견준다.
스크립트는 저장소에 넣지 않는다. PR 본문에 붙인다.

명령은 `python3 -I keeper_path_census.py <repo> <first> <last>` 하나다. Keeper 경로의 schema 로 가린다.

- Keeper 경로에서 열린 schema 로 schema 밖 키를 싣고 성공한 호출. 3층 뒤에는 열린 schema 가 0개라 0건이어야 한다. 기준은 31일 549건 중 성공 514건이다.
- schema 밖 키를 실은 호출의 결과 분포. 성공이 거절로 옮겨 간다. 기준은 5일 62건 중 거절 42, 열린 schema 에서 성공 10 이다.
- 거절 뒤 같은 턴에 고친 비율. 기준은 31일 607건 중 448건(74%), 5일 42건 중 31건(74%) 이다.
- 같은 키를 다시 보낸 비율. 거절 뒤 기준은 31일 607건 중 128건(21%) 이다. 조용한 성공 뒤 기준은 31일 514건 중 355건(69%) 이다. 이 값이 거절 뒤 값 쪽으로 내려와야 한다.
- `Grep` 은 따로 본다. 기준은 31일 8,708건 중 354건(4.1%)이 schema 밖 키를 실었다. 거절 뒤 고친 비율과 반복 건수를 도구별로 뽑는다.
  - 354건 중 330건은 11-26·27 이틀에 나왔다. 모두 runtime 하나가 보냈다. 그 runtime 은 11-28 뒤 `Grep` 을 한 번도 부르지 않았다.
  - 그래서 날짜를 11-28~12-06 으로 좁힌 기준도 같이 본다. 1,971건 중 5건(0.25%)이고 모두 `head_limit` 이다.
- Board 도구 여섯 개에 identity field 를 실은 호출도 같은 출력에 나온다. 기준은 31일 0건이다.
- 총량이 아니라 비율과 호출당 값으로 견준다. 하루 호출 수가 크게 다르다.

## 12. 위험

- handler 가 선언에 없는 키를 실제로 읽는 도구가 남아 있으면 그 호출이 거절된다. 찾은 것은 `Grep` 의 `op` 와 `limit`, Board 도구 셋의 별칭 `sort`·`judgement`·`user` 다(6절). 31일 Keeper 호출에서 별칭을 실은 것은 `masc_board_list` 의 `sort` 1건이다. 그 1건은 닫힌 Keeper projection 이 이미 거절했다. MCP client 가 별칭을 보내는지는 모른다. 73개 handler 를 줄 단위로 다 읽지는 않았다. 31일 ledger 에 나온 키 가운데 handler 가 읽는 것은 그 `sort` 1건뿐이다. `keeper_broadcast` 의 `mention` 4건은 확인하지 못했다.
- `Grep` 거절이 늘어난다. 31일 평균은 하루 11건쯤이다. 11-28 뒤로는 9일에 5건이다(11절). 호출자는 `head_limit` 같은 다른 제품의 인자 이름을 쓴다. 지금은 그 이름이 무시되고 결과가 40줄로 잘린다. 닫으면 선언된 이름을 적은 거절이 온다. 한 번 더 부르는 비용이 생긴다.
- 거절이 턴을 끝내는 vendor CLI 가 있으면 비용이 커진다. 5일 기준 거절 42건 중 39건은 같은 턴에 다음 호출이 있었다. 3건은 모른다.
- 새로 닫히는 안쪽 object 15곳의 parser 가 선언 밖 키를 읽을 수 있다. `expected_workspace`, `contract`, `masc_batch_add_tasks` 원소는 선언과 같음을 확인했다. 나머지는 3층에서 parser 를 읽고 확인했다.
  - Board 의 네 원소는 선언된 키만 읽는다. `masc_board_post` 의 `attachments` 원소는 `kind`, `url`, `sha256`, `name` 을 읽는다 (`lib/board_tool_adapter/board_tool_attachment.ml:136-170`). `sources` 원소는 `url`, `quote` 를 읽는다 (`board_tool_format.ml:633-655`). `masc_board_curation_submit` 의 `tag_suggestions`·`answer_matches` 원소도 선언된 셋과 넷만 읽는다 (`board_tool_curation.ml:9-37`).
  - `handoff_context` 는 선언에 없는 `updated_at`·`updated_by` 도 읽는다 (`lib/types/types_core.ml:474-475`). 서버가 두 값을 덮어쓴다 (`lib/task/tool_task_args.ml:234-235`). 그래서 거절돼도 잃는 동작은 없다.
  - 31일 동안 이 15곳에 모르는 키는 0건이다.
- Keeper 가 아닌 MCP client 가 공개 도구에 모르는 키를 보내는지는 모른다. 닫으면 거절로 드러난다.
- Keeper 가 Board 도구 여섯 개에 identity field 를 보내면 3층 뒤에는 거절된다 (2.4절, 4.1절). 뜻한 변화다. projection 이 닫힌 Board 도구 여덟 개와 같은 동작이 된다. 31일 동안 이 여섯 도구 1,164건 중 그런 호출은 0건이다. 거절 문구는 선언된 이름을 적으므로 Keeper 는 그 field 를 빼고 다시 부를 수 있다.
- 바깥 MCP client 가 `agent_name` 을 선언하지 않은 열린 도구에 `agent_name` 을 실으면 3층 뒤에는 거절된다 (5.4절). 열린 72개가 해당한다. `masc_operator_*` 다섯 개가 여기 든다. 지금 그 값은 아무도 읽지 않는다. 공개되지 않은 도구의 audit 136건에서는 0건이다. 공개 도구와 `masc_operator_*` 를 부르는 client 는 측정하지 못했다.
- `masc_batch_add_tasks` 원소 안의 `_` 키는 3층 뒤에 거절된다 (6절). 보내는 코드는 찾지 못했다.
- 운영 값은 늘지 않는다. 새 설정 키, 새 Gate, 새 저장 필드는 없다.

## 13. 소유자가 정할 것

1. `Grep` 에 `head_limit`, `-n`, `-C` 를 진짜 인자로 만들지. 31일 수요는 `head_limit` 325건, `-C` 33건, `-n` 23건이다. 12-06 에 만들기로 했다. 그 뒤 날짜별로 다시 세니 전제가 달라졌다.
   - 수요 대부분은 11-26·27 이틀에 runtime 하나가 보냈다. 그 runtime 은 11-28 뒤 `Grep` 을 부르지 않았다.
   - 11-28 뒤로는 9일에 `head_limit` 5건이다. `-n`, `-C` 는 0건이다.
   - 그래서 3층은 셋을 만들지 않고 닫는다. 만들지는 소유자에게 다시 묻는다.
   - 6절에서 `limit` 읽기를 지울 때 40 을 둘 곳이 필요하다. `head_limit` 하나만 선언하면 기본값 40 이 `Grep.toml` 로 간다.
2. 남는 `additional_properties = false` 210줄(파일 167개)을 지울지. 지우기로 정했다(12-06). 3층 다음 PR 하나가 지우고, loader 가 `false` 를 거절하게 한다.
   - 210줄은 모두 flag 가 없어도 닫히는 자리에 있다. 맨 위 157줄, projection 11줄, `params` 를 적은 안쪽 object 33줄과 배열 원소 9줄이다. 지운 뒤 schema 는 검사에서 같은 답을 낸다.
   - `params` 를 적은 안쪽 object 와 원소 42곳(도구 14개)은 JSON 키 순서만 바뀐다. 42곳 모두 flag 가 `params` 앞에 있었다. 지우면 `additionalProperties` 가 `properties` 뒤로 간다. 맨 위와 projection 은 순서를 `assemble_input_schema` 가 정하므로 바뀌지 않는다.
   - `false` 는 네 자리 모두에서 거절한다. `params` 없는 안쪽 object 에서 `false` 는 빈 object 만 받는다. 쓰는 곳이 없어서 같이 거절한다.
3. `Write` 의 `cwd`: 선언하기로 정했다(12-06). `Edit` 과 같은 `join_cwd_into_path` 로 경로에 붙인다 (`lib/keeper/keeper_tool_descriptor.ml:458-487`). 31일 44건이다.

## 14. 고르지 않은 길

- 조용한 성공이 나온 네 도구만 닫기. 손으로 하나씩 닫는 일을 또 한 번 하는 것이다. 31일로 넓히면 조용한 성공은 네 개가 아니라 일곱 도구에서 나온다. 다음 도구가 생기면 또 열린 채로 들어온다.
- 모든 파일이 flag 를 적게 하기. 73개 파일에 줄을 더하고 loader 에 필수 키를 하나 더 둔다. 적는 값은 거의 모두 `false` 다. 기본값 하나로 같은 결과가 나온다.

## 15. 확인하지 못한 것

- 아무것도 빌드하거나 실행하지 않았다. 시험 영향은 `rg` 로 읽은 것이다. 열린 도구에 모르는 키를 싣는 시험 fixture 는 세지 못했다.
- 선언은 기준 커밋의 것으로 견줬다. 31일 안에 선언이 바뀐 도구의 건수는 틀릴 수 있다. `masc_board_post_get` 의 `include_comments` 와 `comment_id` 가 그럴 수 있다.
- ledger 에서 입력이 잘린 문자열로 남은 11,788행과 선언 파일이 없는 이름의 38,657행은 세지 않았다.
- Keeper 경로의 schema 는 선언 파일에서 계산했다. descriptor 가 실제로 내는 `input_schema` 를 실행해서 견주지 않았다. 선언 파일이 없는 descriptor 는 빠져 있다.
- 5.3절에서 handler 의 tag 로만 본 일곱 도구(`keeper_surface_*` 넷, `keeper_tool_search`, `keeper_wiki_read`, `keeper_wiki_search`)는 MCP 거절까지 따라가지 않았다. 공개 이름 `Grep`, `Write` 가 MCP 에서 어느 갈래로 가는지도 보지 않았다.
- 5.4절: 자격 이름이 빈 문자열이 될 수 없는지는 `Authz_types` 를 읽어 확인하지 않았다. 밑줄 없는 `agent_name` 으로 호출자를 정하는 시험 fixture 수는 세지 못했다. `"agent_name"` 문자열은 시험 파일 42개에 78번 나온다.
- 저장소 밖 MCP client 가 `agent_name` 을 싣는지는 audit 에 남는 136건 밖에서는 알 수 없다.
- vendor CLI bridge 는 한 종류만 따라갔다. 나머지 bridge 가 같은 검사 함수로 들어오는지는 줄 단위로 보지 않았다.
- 공개 도구를 부르는 MCP client 의 인자 키는 남는 곳을 찾지 못했다.
- 73개 handler 가 읽는 키를 선언과 하나씩 견주지 않았다. 견준 것은 task 도구, `Grep`, `Write`, `keeper_tasks_list`, `expected_workspace` 다.
