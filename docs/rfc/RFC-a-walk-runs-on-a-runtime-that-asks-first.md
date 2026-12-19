---
rfc: "a-walk-runs-on-a-runtime-that-asks-first"
title: "먼저 묻는 런타임에서도 walk 가 돈다"
status: Draft
created: 2026-12-18
updated: 2026-12-18
author: claude
related: ["a-patch-cable-runs-a-named-keeper-walk", "a-keeper-answers-its-slack-guests", "vibe-holds-the-native-posture-with-its-own-tool-allowlist"]
---

# RFC: 먼저 묻는 런타임에서도 walk 가 돈다

walk 는 MASC 가 준 도구만 쓰는 실행이다. 지금은 Codex 후보가 walk 를 모두 거절한다.
코드가 「Codex 는 내장 도구를 끌 수 없다」고 적어 두었기 때문이다. 이 전제는 codex-cli 0.149.1 과 0.153.2 에서 확인한 것이다.
lane 에 Codex 후보만 있는 Keeper 는 손님 답변과 패치 walk 를 한 번도 못 돈다. 손님은 「지금은 답할 수 없습니다.」만 받는다.

설치된 codex-cli 0.177.4 를 다시 쟀다. 내장 도구를 다 끌 수는 여전히 없다.
대신 도구를 부르기 전에 훅에게 묻게 할 수 있고, 훅이 거절하면 그 호출은 실행되지 않는다.
훅이 묻지 않는 도구는 둘 남는다. JS 실행기 `exec` 와 그 실행을 기다리는 `wait` 다. 둘은 혼자서는 세션 밖을 읽거나 바꾸지 못했다.
이 RFC 는 walk 를 맡길 조건을 「내장 도구가 없다」에서 「묻지 않고 세션 밖에 닿는 내장 도구가 없다」로 바꾼다.

- 사용자 결정(12-18)
  - 「근본적으로 보면 개선하고 정석으로 walk 가능할 것 같다. Patchbay 가 Hook 처럼 동작하는 것 아닌가.」
  - 「문서 기반으로 rocq 확인해서 상태 정의 후 진행한다.」 상태는 `proofs/patch_walk/PatchWalkLaws.v` 의 Runtime 부에 먼저 적었다(§4.1).
- 근거 기준: 코드는 main `f1842abf3fd` 에서 읽었다. 실측은 2026-12-18 에 codex-cli 0.177.4 로 했다(§3). 같은 날 밤 설치본이 0.179.0 으로 바뀌어, 훅 기능 스위치와 훅 목록은 0.179.0 으로 쟀다(§3.3).

## 0. 요약

- 내장 도구 하나는 한 실행에서 네 상태 중 하나다. 꺼짐, 먼저 물음, 세션 안, 안 묻고 실행.
- 「세션 안」은 묻지 않고 돌지만 세션 밖을 읽거나 바꾸지 않는 도구다. 계산하고, 같은 세션의 다음 호출에 값을 넘기고, 모델에게 글을 돌려준다.
- 클라이언트에 「안 묻고 실행」인 도구가 하나도 없으면 walk 를 맡긴다. 하나라도 있으면 거절한다.
- 훅은 MASC 가 쓴다. 그 단계가 가진 MASC 도구의 호출만 허락하고 나머지는 거절한다. 클라이언트 내장 도구의 이름은 하나도 읽지 않는다.
- Codex 는 MASC 도구 앞에서도 훅에게 묻는다. 그래서 훅이 죽거나 답하지 않으면 세션 안 도구 말고는 아무것도 실행되지 않는다. MASC 도구도 안 돈다.
- walk 를 맡은 Codex 는 walk 전용 홈에서 돈다. 계정 홈의 지시문, MCP 서버, 다른 훅이 따라오지 않는다(§3.5).
- 스레드는 일회용으로 연다. walk 입력이 디스크에 남지 않는다(§3.5).
- 받을지는 실제로 도는 실행 파일, 모델, 연결 설정을 직접 재서 정한다. 버전 문자열이나 문서로 정하지 않는다(§4.4).
- `exec` 로 도구를 부르는 모델만 받는다. `tool_search` 로 도구를 찾는 모델(`gpt-5.5`)은 내장 도구를 다 셀 방법이 없어 받지 않는다(§4.4).
- Agent Core, Claude Code, ACP 는 지금과 같다(§2).

## 1. 용어

- 내장 도구: 런타임 클라이언트가 스스로 가진 도구. MASC 가 넘긴 도구가 아니다.
- 단계가 가진 도구: `PatchWalkLaws.v` 의 `stage_tools`(walk RFC §3.2, §3.7). walk 단계는 선언한 조회 도구를, 검토 단계는 판정 도구와 검토자의 조회 도구를 가진다.
- 훅: 클라이언트가 도구를 부르기 직전에 실행하는 MASC 프로그램. 허락하거나 거절한다.
- 호스티드 도구: 모델 제공자 쪽에서 도는 도구(웹 검색). 클라이언트의 훅을 거치지 않는다.
- 계정 홈: 서버가 Codex 로그인에 쓰는 `CODEX_HOME`. 운영자가 직접 쓰는 홈일 수 있다.

## 2. 지금 모양

- `Runtime_execution.supports_native_none` 은 실행 주체 종류로만 답한다. Agent Core, Claude Code, ACP 는 `true`, Codex app-server 는 `false` 다.
- `Keeper_turn_driver` 는 walk 가 `Native_none` 을 요구하면 후보마다 이 값을 본다. `false` 면 그 후보는 `Native_tools_cannot_be_disabled` 로 넘어간다.
- lane 의 모든 후보가 거절로 넘어가면 walk 는 `Walk_refused` 로 끝나고 결과는 `Failed Runtime_refused` 다(`Keeper_patch_walk_ending.lane_end`).
- `Runtime_codex_app_server.permissions_profile_of_posture` 는 `Native_none` 에 오류를 돌려준다.
- 확인한 버전은 `keeper_codex_runtime.ml` 의 `native_posture_note` 주석에 있다. 0.149.1(2026-08-25)과 0.153.2(2026-09-04)다.
- MASC 는 이미 Codex 의 도구 일부를 실행 옵션으로 끈다(`client_argv`). 하위 에이전트와 계정 앱은 늘 끄고, 셸 도구 둘은 `Native_read` 에서 끈다.

다른 실행 주체가 `Native_none` 을 지키는 방법은 셋이다.

| 실행 주체 | 방법 | 이 RFC 의 상태로 보면 |
|---|---|---|
| Agent Core | 내장 도구가 없다 | 해당 없음 |
| Claude Code | `--tools` 인자로 내장 도구를 뺀다. walk 에 남는 것은 스키마 조회 `ToolSearch` 하나다 | 꺼짐, `ToolSearch` 는 세션 안 |
| ACP | 클라이언트가 권한을 물으면 MASC 가 답한다. `Allow_masc_mcp_only` 는 MASC 의 MCP 도구와 MASC 가 둔 스키마 파일 읽기를 허락한다 | 먼저 물음 |

- ACP 는 이미 「먼저 묻는」 클라이언트다. 이 RFC 는 Codex 도 같은 방식으로 다룬다.
- 코드가 지키는 `Native_none` 의 뜻은 「내장 도구가 기계를 건드리지 않는다」다(`runtime_native_tools.ml` 의 `ToolSearch` 주석). 내장 도구가 0개라는 뜻이 아니다.
- Claude Code 는 MCP 서버가 있는 보통 턴에서 자원 읽기 도구도 남긴다. walk 는 MCP 서버 없이 돌아서 이 도구가 없다(`keeper_claude_code_runtime.ml` 의 `mcp_servers`).
- ACP 의 판정도 호스트 세션 도구 둘(`Plan_list`, `Mcp_tool_search`)을 허락한다. 주석은 「호스트 자신의 세션만 건드리는 도구」라고 적는다.
- Vibe 는 제한된 자세에서도 `todo` 를 남긴다. 주석은 「세션 자신의 계획이고 밖의 아무것도 건드리지 않는다」고 적는다.
- 이 RFC 의 「세션 안」 상태가 `ToolSearch`, 호스트 세션 도구 둘, `todo` 를 한 이름으로 부른다.
- Vibe 는 권한 요청을 거절하는 것만으로는 안 됐다. 허용 목록의 `echo` 를 묻지 않고 호스트에서 실행했다(`runtime_acp_client.ml` 주석, 2026-11-26). 「안 묻고 실행」 상태의 실제 사례다. 그때도 가짜 모델을 세워 쟀다.

walk 를 맡으려면 조건이 하나 더 있다. 클라이언트가 walk 입력을 서버의 계정 홈에 남기지 않아야 한다.

- `Keeper_isolated_runtime.sessions_stay_in_server_home` 이 이것을 본다. Kimi Code 와 Mistral Vibe 는 세션을 서버 홈에 저장해서 `Guest_sessions_in_server_home` 으로 거절된다.
- 같은 함수의 주석은 Codex 를 「`Native_none` 을 먼저 거절한다」는 이유로 넘어간다. 이 RFC 가 그 거절을 없애면 이 조건을 Codex 에도 답해야 한다(§3.5, §4.2).
- Keeper 의 Codex 턴은 지금 모두 남는 스레드(`Persistent`)로, 계정 홈에서 돈다(`isolated_home = None`). 일회용(`Ephemeral`) 타입은 이미 있고 fusion 이 쓴다.
- 홈을 따로 만드는 코드도 이미 있다. `Runtime_verification_codex_home.prepare` 는 계정 홈에서 연결 설정과 로그인 파일만 옮긴 홈을 만든다. 런타임 검증과 모델 목록 갱신이 쓴다. 파일 머리 주석은 「MCP 서버, 플러그인, 훅, 지시문을 물려받지 않아야 한다」고 적는다.

## 3. 실측

### 3.1 방법

- 모델을 부르지 않았다. 로컬 HTTP 서버가 모델 제공자 자리에 서서 요청 본문을 기록하고, 각본대로 도구 호출을 돌려줬다.
- `codex app-server --stdio` 를 MASC 와 같은 순서(initialize, initialized, thread/start, turn/start)로 몰았다. thread/start 뒤에 `hooks/list` 를 한 번 불렀다.
- `CODEX_HOME` 과 `HOME` 은 측정용 `config.toml` 하나만 둔 임시 폴더다. §3.5 만 홈에 파일을 더 넣었다.
- 제공자 설정은 둘이다. 따로 적은 가짜 제공자, 그리고 기본 OpenAI 제공자의 주소만 가짜 서버로 바꾼 설정이다. 뒤의 것은 지어낸 API 키를 로그인 파일에 넣었다. 따로 적지 않으면 앞의 것이다.
- 모델 이름은 카탈로그의 `gpt-6.2-sol` 과 `gpt-5.5` 다. 권한 프로필은 `:read-only`, 승인 정책은 `never`, 스레드는 일회용(`ephemeral: true`)이다.
- 실행 옵션은 §4.2 의 것이다. MASC 의 `Native_read` 옵션에 `features.view_image=false`, `features.sleep_tool=false`, `web_search="disabled"` 를 더하고, 훅을 `-c hooks.PreToolUse=[…]` 로 줬다.
- walk 전용 홈이 끄는 기능 가운데 `plugins`, `skill_search`, `browser_use`, `computer_use`, `in_app_browser` 는 측정 옵션에 없었다.
- 옵션이 다른 앞선 실행에서 온 값은 「앞선 실행」이라고 적었다.
- 신뢰도는 따로 적지 않으면 High(직접 실행한 결과)다. §3 은 저장소 밖의 임시 스크립트로 쟀다. 저장소에는 넣지 않았다. 1층에서 OCaml 시험으로 다시 쓴다(§7).

### 3.2 모델에게 보이는 도구

도구 모양은 모델마다 다르다. 카탈로그의 15개 모델 가운데 14개가 모든 도구를 `exec` 안에서 부른다(`tool_mode = code_mode_only`). `gpt-5.5` 하나만 아니다.

| 모델 | 최상위 | `exec` 안 |
|---|---|---|
| `gpt-6.2-sol` | `exec`, `wait`, `request_user_input_async`, `send_message_to_user_async` | `apply_patch`, `clock__curr_time`, MCP 자원 셋(`list_mcp_resources`, `list_mcp_resource_templates`, `read_mcp_resource`), MASC 도구 |
| `gpt-5.5` | `apply_patch`, MASC 도구, `tool_search`. 미뤄 둔 이름 공간 둘(`goals`, `message_user`) | `exec` 가 없다 |

- `gpt-6.2-sol` 에서는 `exec` 의 설명에 없는 이름도 부를 수 있다. `Object.keys(tools)` 에는 목표 도구 셋(`goals__create_goal`, `goals__get_goal`, `goals__update_goal`)과 `message_user__request_user_input` 이 더 있다.
- `gpt-6.2-sol` 에서 `Object.keys(tools)` 와 `ALL_TOOLS` 의 이름은 같았다. 10개다.
- 기본 OpenAI 제공자에 `web_search="live"` 를 주면 `gpt-6.2-sol` 의 `exec` 안에 `web__run`(「인터넷에 접근하는 도구」)이 하나 더 생긴다(§3.6).
- `gpt-5.5` 의 `tool_search` 는 클라이언트가 실행한다(`execution: "client"`). 미뤄 둔 도구를 질의어로 찾아 다음 요청에 싣는다. 목록을 주는 도구가 아니다. 질의 하나는 목표 도구 셋 가운데 둘만 돌려줬다.
- 스위치로 빠지는 것: 셸 둘(`exec_command`, `write_stdin`), 하위 에이전트 7개, `view_image`, `sleep`.
- 스위치를 못 찾은 것: `apply_patch`, MCP 자원 셋, 시계, 사용자 질문·알림, `exec`, `wait`. 해 본 키는 `tools.view_image`, `include_apply_patch_tool`, `features.code_mode`, `features.code_mode_host`, `features.code_mode_only` 다. 모두 그대로였다.
- 첫 요청은 `gpt-6.2-sol` 에서 41,828자, `gpt-5.5` 에서 29,628자다. `gpt-6.2-sol` 요청의 Codex 기본 지시문 글이 25,933자다.

### 3.3 훅

`PreToolUse` 훅 하나를 매처 없이 걸었다. 훅은 종료 코드 2 로 거절한다. `gpt-6.2-sol` 에서 부를 수 있는 이름을 모두 한 번씩 불렀다.

| 부른 도구 | 훅 없음 | 모두 거절하는 훅 | MASC 도구만 허락하는 훅 | 종료 코드 1 로 죽는 훅 |
|---|---|---|---|---|
| 시계 | 실행 | 거절 | 거절 | 거절 |
| MCP 자원 목록 둘 | 실행 | 거절 | 거절 | 거절 |
| `read_mcp_resource` | 자원을 읽었다 | 거절 | 거절 | 재지 않음 |
| MCP 서버의 도구 둘 | 「승인이 필요한데 승인 정책이 never」로 실행되지 않음 | 거절 | 거절 | 재지 않음 |
| `apply_patch` | 읽기 전용 샌드박스가 거절 | 훅이 거절 | 훅이 거절 | 거절 |
| 목표 도구 셋 | 「남는 스레드가 필요하다」 오류 | 거절 | 거절 | 거절 |
| 사용자 질문(`exec` 안) | 「Default 모드에서는 쓸 수 없다」 오류 | 거절 | 거절 | 거절 |
| 사용자 질문·알림(최상위) | 접수됨 | 거절 | 거절 | 거절 |
| MASC 도구 | MASC 에 도착 | 거절 | MASC 에 도착 | 거절. MASC 에 오지 않았다 |
| `exec`, 최상위 `wait` | 실행 | 묻지 않고 실행 | 묻지 않고 실행 | 묻지 않고 실행 |

앞의 세 열은 프로브 MCP 서버를 붙인 홈(§3.5)에서, 마지막 열은 붙이지 않은 홈에서 쟀다.

- 훅은 MASC 도구 호출에도 묻는다. 훅이 죽으면 MASC 도구도 막힌다.
- 훅은 `exec` 안에서 나간 호출에도 하나씩 묻는다.
- MCP 서버가 없는 홈에서 `read_mcp_resource` 는 훅이 묻기 전에 「모르는 서버」로 끝난다. 서버를 붙여야 훅까지 간다.
- 기본 OpenAI 제공자의 `web__run` 도 거절 훅 아래에서 부르면 훅이 물었고 거절됐다.
- `gpt-5.5` 에서는 훅이 MASC 도구와 `apply_patch` 를 물었다. `tool_search` 는 묻지 않고 실행됐다. 그것이 찾아 준 목표 도구와 사용자 질문 도구를 부르면 훅이 물었고 거절됐다.
- `:read-only` 프로필은 쓰기만 막는다. 앞선 실행에서 `view_image` 는 `/etc/hosts` 를 읽었다.

훅이 정상으로 답하지 않을 때:

| 훅의 끝 | 기본값 | `onFailure = "block"` |
|---|---|---|
| 종료 코드 1 | 도구가 실행된다(앞선 실행) | 거절 |
| 훅 프로그램이 없음 | 재지 않음 | 거절 |
| 종료 코드 0, 읽을 수 없는 출력 | 재지 않음 | 거절(앞선 실행) |
| 답하지 않음 | 재지 않음 | 시간 제한에서 훅을 끝내고 거절 |

- 실패 정책 키는 `onFailure` 다. `on_failure` 로 쓰면 경고 없이 무시되고 도구가 실행된다.
- 시간 제한 키는 `timeout`(초)이고 기본값은 600초다. `timeout = 4` 로 두면 답하지 않는 훅이 4초에 끝났고 호출은 거절됐다. `timeoutSec` 로 쓰면 무시된다.
- 제한을 줄이지 않은 채 훅이 답하지 않으면 `exec` 는 31초에 「아직 실행 중」으로 돌아왔고 턴이 끝났다. 그 호출은 훅을 기다리는 채였다.
- `hooks/list` 는 훅마다 `timeoutSec` 를 준다. 실패 정책은 주지 않는다. 훅이 「죽으면 거절」로 걸렸는지는 목록으로 알 수 없다.
- 공식 문서는 `timeout` 을 같은 뜻으로 적는다. 실패하면 막는 설정은 읽은 범위에 없었다(§3.6 의 출처). `onFailure` 는 실측에만 기댄다. 그래서 실행 파일마다 죽는 훅으로 다시 잰다(§4.4).

훅이 받는 것:

- 표준 입력은 JSON 이다. `session_id`, `turn_id`, `tool_name`, `tool_input`, `tool_use_id`, `cwd`, `model` 이 들어 있다.
- `session_id` 는 thread/start 가 돌려준 thread id 와 같았다.
- `tool_use_id` 는 MASC 가 받는 도구 요청(`item/tool/call`)의 `callId` 와 같았다. 두 모델 모양에서 모두 그랬다.
- 훅 프로세스는 app-server 의 환경변수를 물려받았다. 작업 폴더는 스레드의 `cwd` 다.
- app-server 는 훅 질문마다 `hook/started` 와 `hook/completed` 알림을 보낸다. 완료 알림에 `status`(`blocked` 등)가 있다.

스트림에 오는 도구 항목(`item/started`, `item/completed`):

- 훅 없는 실행에서 `exec` 안의 MCP 자원 도구와 MCP 서버 도구는 `mcpToolCall` 로, MASC 도구는 `dynamicToolCall` 로 왔다.
- `exec` 자체, 시계, 목표 도구, 사용자 질문·알림은 항목이 오지 않았다. 스트림만 봐서는 이 호출들을 알 수 없다.
- 가짜 제공자가 호스티드 검색 호출을 돌려주면 `webSearch` 항목이 왔다. 두 모델 모두 그랬다. `gpt-6.2-sol` 은 `web_search="disabled"` 에서, `gpt-5.5` 는 `live` 에서 쟀다. 훅은 묻지 않았다.
- 거절 훅 아래의 실행에서 온 항목은 사용자 글과 모델 글뿐이었다. 거절된 호출은 항목을 남기지 않았다.
- MASC 도구만 허락하는 훅 아래에서는 사용자 글, 모델 글, `dynamicToolCall` 하나가 왔다.
- 죽는 훅, 없는 훅 프로그램, 답하지 않는 훅의 실행에서는 항목을 기록하지 않았다. 계획 항목과 대화 압축 항목도 재지 못했다.
- 훅 없는 실행의 MCP 서버 도구는 승인 정책에 막혀 실행되지 않았는데도 `mcpToolCall` 항목을 남겼다. 항목이 있다고 실행된 것은 아니다.
- app-server 스키마의 항목 종류는 19가지다. 추론 항목(`reasoning`)은 가짜 제공자가 돌려주지 않아 재지 못했다.

`tool_name` 은 모델이 부른 이름과 다를 수 있다.

| 모델이 부른 이름 | 훅이 들은 이름 |
|---|---|
| `clock__curr_time` | `clockcurr_time` |
| `goals__create_goal` | `create_goal` |
| `message_user__request_user_input` | `request_user_input` |
| `web__run` | `webrun` |
| MASC 도구를 이름 공간 없이 넘겼을 때 `masc_lookup` | `masc_lookup` |
| MASC 도구를 이름 공간 `masc` 로 넘겼을 때 `masc__masc_lookup` | `mascmasc_lookup` |
| 홈의 MCP 서버 도구 | `mcp__<서버>__<도구>` |

- MASC 는 지금 모든 도구를 이름 공간 `masc` 로 넘긴다(`dynamic_tool_spec`). 그래서 훅은 MASC 가 넘긴 이름을 그대로 듣지 못한다.
- 같은 이름의 MASC 도구와 MCP 도구는 훅에게 다른 이름으로 들린다(`masc_lookup` 과 `mcp__probe__masc_lookup`).

훅의 신뢰:

- 신뢰 기록이 없는 훅은 실행되지 않는다. 오류도 경고도 없다.
- `hooks/list` 는 훅마다 `key`, `currentHash`, `trustStatus` 를 준다.
- 훅 정의와 신뢰 기록 둘 다 실행 옵션으로 줄 수 있다. 신뢰 기록은 `-c 'hooks.state={"<key>"={trusted_hash="<hash>"}}'` 다. 홈의 파일에는 아무것도 쓰지 않는다.
- 옵션으로 준 훅의 key 는 `/<session-flags>/config.toml:pre_tool_use:0:0` 이다. 해시는 `hooks/list` 로 한 번 읽어야 안다.
- `hooks/list` 는 스레드 없이도 답한다. `initialize` 와 `initialized` 바로 뒤에 불러도 같은 목록을 준다.
- `--dangerously-bypass-hook-trust` 는 app-server 에서 효과가 없었다.

codex-cli 0.179.0 에서 훅 기능 스위치와 목록을 다시 쟀다. 로그인 없이 가짜 제공자로 쟀다.

- 훅 기능이 꺼져 있으면(`features.hooks=false`, 실행 옵션이든 홈의 파일이든) `hooks/list` 가 훅을 하나도 싣지 않는다. 훅도 묻지 않았고 시계 도구가 실행됐다.
- 실행 옵션 `-c features.hooks=true` 는 홈의 `[features] hooks = false` 보다 앞선다. 훅이 목록에 신뢰된 채로 실렸고 물었다.
- 목록의 훅은 `handlerType`, `command`, `async` 도 준다. `command` 는 옵션으로 준 명령과 글자 그대로 같았다.
- 신뢰 기록이 없는 훅의 목록에도 `warnings` 와 `errors` 는 비어 있었다. `trustStatus` 만 `untrusted` 다.

### 3.4 묻지 않는 도구가 혼자 할 수 있는 일

`exec` 안에서 다른 도구를 부르지 않고 실행기의 전역만 썼다. 모두 거절하는 훅 아래에서 했다.

| 시도 | 결과 |
|---|---|
| `fetch`, `require`, `process`, `Deno`, `Bun`, `XMLHttpRequest`, `WebSocket`, `EventSource`, `Worker`, `importScripts`, `navigator`, `console`, `WebAssembly`, `module`, `__dirname` | 모두 없다 |
| 동적 `import` 다섯 가지(`node:fs`, http 주소, `data:` 주소, `file:` 주소, 상대 경로) | 모두 「지원하지 않는 import」 |
| `image`, `audio` 에 http 주소, `file:` 주소, 파일 경로. `generatedImage` 에 http 주소 | 모두 거절. 로컬 서버에 요청이 오지 않았다 |
| `content` 에 MCP 블록 넷(글, http 주소의 `resource_link`, `file:` 주소의 `resource`, 이미지) | 받는다. 제공자에게는 글로만 간다. 주소를 가져오지 않았다 |
| `notify` | 글 출력 하나를 낸다 |
| `store` 로 값을 두고 같은 스레드의 다음 `exec` 에서 `load` | 값이 남아 있다 |
| 최상위 `wait` | 실행됐다. 없는 실행 번호라 오류만 돌려줬다 |

- 전역 이름은 모두 79개다. 표준 JS 가 아닌 것은 16개다. `ALL_TOOLS`, `as_settled`, `audio`, `clearTimeout`, `content`, `exit`, `generatedImage`, `image`, `load`, `notify`, `setTimeout`, `store`, `stream_settled`, `text`, `tools`, `yield_control`.
- `exec` 의 도구 설명은 스스로 「새 V8 격리 환경, Node 없음, 파일 시스템 없음, 네트워크 없음, console 없음」이라고 적는다.
- 그래서 `exec` 와 `wait` 를 「세션 안」 도구로 읽었다. 격리 자체는 Codex 가 한다. 이 측정은 세션 밖에 닿는 길을 못 찾았다는 것이지 없다는 증명이 아니다(신뢰도 Medium).
- `gpt-5.5` 의 `tool_search` 는 미뤄 둔 도구의 설명만 돌려줬다. 이 RFC 는 그 모양을 받지 않으므로(§4.4) 세션 안 도구로 세지 않는다.

### 3.5 홈이 실행에 더하는 것

홈에 파일을 일부러 넣고 쟀다.

| 홈에 둔 것 | 결과 |
|---|---|
| MCP 서버 하나(도구 둘, 자원 하나), 훅 없음 | 서버 프로세스가 뜬다. `read_mcp_resource` 가 자원을 읽었다. 도구 둘은 「승인이 필요한데 승인 정책이 never」로 실행되지 않았다 |
| 같은 서버, 거절 훅 | 자원 읽기와 도구 둘 모두 훅이 물었고 거절됐다 |
| 같은 서버를 `-c 'mcp_servers={"<이름>"={enabled=false}}'` 로 끔 | 서버가 뜨지 않는다. 자원 읽기는 훅 전에 「모르는 서버」로 끝난다 |
| 홈의 `AGENTS.md` | 도구 호출 없이 첫 요청에 실린다. `project_doc_max_bytes=0` 으로도 빠지지 않았다 |
| 홈의 스킬 하나 | 이름과 홈의 절대 경로가 첫 요청에 실린다. 설명은 실리지 않았다 |

- 홈의 지시문은 훅이 볼 수 없는 길로 모델에게 간다. 운영자가 쓰는 홈이면 운영자의 지시문이 손님 walk 의 프롬프트에 들어간다.
- MASC 는 지금 작업 폴더 쪽 `AGENTS.md` 만 막는다(`project_root_markers=[]`).
- 빈 홈에서도 홈 경로와 Codex 가 스스로 푸는 스킬의 이름은 첫 요청에 실린다. walk 전용 홈에서도 같다.

스레드가 홈에 남기는 것도 봤다(앞선 실행). 실행이 끝난 뒤 `CODEX_HOME` 의 모든 파일에서 문자열 넷을 찾았다. 턴 입력, 가짜 모델의 답, MASC 도구의 결과, 훅의 거절 문구다.

| 스레드 | 남은 세션 파일 | 네 문자열이 든 파일 |
|---|---|---|
| 일회용(`ephemeral: true`) | 없다 | 없다 |
| 남는 스레드(`ephemeral: false`) | `sessions/` 의 rollout 파일, `thread_history_1.sqlite` | rollout 파일(넷 다), `thread_history_1.sqlite`(입력, 답, 도구 결과), `state_5.sqlite`(입력) |

- 일회용 스레드에서도 `state_5.sqlite`, `logs_2.sqlite` 같은 파일은 생긴다. 그 안에 네 문자열은 없었다.
- 글자 그대로 찾았다. Codex 가 압축하거나 바꿔 적은 사본이 있으면 이 방법으로는 못 찾는다(신뢰도 Medium).
- `skills/` 와 `tmp/` 는 Codex 가 스스로 푸는 파일이라 찾지 않았다.
- 목표 도구는 일회용 스레드에서 「남는 스레드가 필요하다」로 끝난다. 남는 스레드에서는 실행될 도구다.

### 3.6 웹 검색

| 모델 | 제공자 설정 | `web_search="live"` | `web_search="disabled"` |
|---|---|---|---|
| `gpt-5.5` | 둘 다 | 요청의 `tools` 에 호스티드 `web_search` 항목 | 없다 |
| `gpt-6.2-sol` | 따로 적은 가짜 제공자 | 없다 | 없다 |
| `gpt-6.2-sol` | 기본 OpenAI 제공자 | `exec` 안에 `web__run` | 없다 |

- 같은 실행 파일과 모델에서 제공자 설정만 달라도 도구 목록이 달랐다.
- `web__run` 은 훅이 묻는다(§3.3). 호스티드 `web_search` 는 제공자 쪽에서 돌아서 훅을 거치지 않는다.
- 호스티드 검색 호출은 스트림에 `webSearch` 항목으로 온다(§3.3).
- 공식 문서는 `PreToolUse` 가 호스티드 도구(웹 검색)에는 걸리지 않는다고 적는다. `web_search` 의 값은 `disabled`, `cached`, `indexed`, `live` 이고 기본값은 `cached` 다.
- 출처: `learn.chatgpt.com/docs/hooks`, `learn.chatgpt.com/docs/config-file/config-reference`. 2026-12-18 확인. 신뢰도 Medium(앞부분만 원문으로, 나머지는 요약으로 읽었다).

### 3.7 못 잰 것

- 실제 제공자에게 가는 요청. MASC 는 그 요청을 보지 못한다. 본 것은 주소만 가짜 서버로 바꾼 요청이다.
- 로그인 종류(ChatGPT 로그인, API 키)에 따라 Codex 가 싣는 도구가 달라지는지. 측정은 지어낸 API 키로 했다.
- 실제 로그인에서 Codex 가 모델 정보를 받아 와 도구 모양이 바뀌는지. 측정에서 Codex 가 제공자에게 보낸 것은 `/v1/responses` 뿐이었다.
- `gpt-5.5` 모양에서 미뤄 둔 도구를 다 세는 방법.
- 검색 말고 다른 호스티드 도구의 호출이 스트림 항목으로 오는지.
- 연결 설정에 `forced_login_method` 나 `chatgpt_base_url` 이 있을 때 지어낸 키로 측정이 도는지. 안 돌면 그 후보는 거절된다.
- 복사한 로그인 파일에서 토큰이 갱신될 때 계정 홈의 로그인이 어떻게 되는지(§8).
- Codex 가 훅의 신뢰 기록을 언제 읽는지(스레드 시작, 턴마다, 호출마다).
- 카탈로그의 다른 모델. 두 모양에서 하나씩만 쟀다.
- `web__run` 이 훅 없이 실행될 때 어디에 닿는지. 거절 훅 아래에서만 불렀다.
- 직접 만든 권한 프로필의 읽기 금지. 프로필 id 는 thread/start 가 받았지만 「잘못된 설정, 기본값을 쓴다」는 경고가 같이 났다.
- thread/start 의 `baseInstructions` 로 Codex 기본 지시문을 바꿀 수 있는지.

## 4. 설계

### 4.1 상태 (Rocq)

`PatchWalkLaws.v` 의 Runtime 부에 증명 전용으로 적었다. 구현 층에서 뽑아 쓴다(§7).

- `surface_state`: `Surface_off`(꺼짐), `Surface_asked`(먼저 물음), `Surface_session`(세션 안), `Surface_unasked`(안 묻고 실행).
- `call`: `Call_supplied`(MASC 가 넘긴 도구의 호출), `Call_own`(내장 도구의 호출).
- `hook_reply`: `Hook_allow`, `Hook_deny`, `Hook_silent`. 마지막은 훅이 죽었거나 읽을 답을 내지 않은 경우다.
- `walk_hook held c`: 단계가 가진 MASC 도구의 호출이면 허락, 그 밖은 거절. 내장 도구는 이름을 보지 않고 거절한다.
- `call_runs`: 호출이 실행되는가. `asks_supplied` 가 참인 클라이언트는 MASC 도구 앞에서도 훅에게 묻는다. Codex 가 그렇다(§3.3).
- `reaches_out state c`: 세션 밖에 닿을 수 있는 호출인가. 세션 안 도구의 호출만 거짓이다.
- `admits_walk own state`: 내장 도구 `own` 가운데 `Surface_unasked` 가 없으면 참.

| 법칙 | 뜻 |
|---|---|
| R1 | 내장 도구가 없는 클라이언트는 받는다 |
| R2 | 훅은 단계가 가진 MASC 도구의 호출일 때만 허락한다. 그 밖은 모두 거절한다 |
| R3 | 훅이 답하는 동안 단계가 가진 도구는 실행된다. MASC 도구 앞에서 묻는 클라이언트에서도 같다 |
| R4 | 단계가 갖지 않은 MASC 도구는 훅이 무엇이라 답해도 실행되지 않는다 |
| R5 | 세션 안 도구는 받은 클라이언트에서도 묻지 않고 돈다. 아래 법칙은 「내장 도구가 하나도 안 돈다」는 뜻이 아니다 |
| R6 | 받은 클라이언트에서 실행된 호출은 단계가 가진 도구의 호출이거나 세션 안 도구의 호출이다. 훅이 죽어 있어도 같다 |
| R7 | 훅이 죽으면, MASC 도구 앞에서도 묻는 클라이언트는 세션 안 도구만 실행한다 |
| R8 | 그래서 받은 실행에서 세션 밖에 닿는 호출은 모두 단계가 가진 도구의 호출이다 |
| R9·R10 | 거절은 실제로 안 묻고 도는 도구가 있을 때만 한다. 받는 조건과 「돌 수 있는 내장 도구는 세션 안 도구뿐이다」가 같다 |
| R11 | 내장 도구가 모두 꺼졌으면 모델에게 보이는 것은 단계가 가진 도구뿐이다 |
| R12 | 받은 클라이언트가 모델에게 보이는 내장 도구는 먼저 묻는 도구이거나 세션 안 도구다 |

틀린 판 다섯도 같이 증명했다. 각각 법칙 하나를 깬다.

- 훅이 답하지 않을 때 실행하는 클라이언트는 내장 도구를 실행한다. §3.3 의 기본값이 이 경우다.
- 안 묻고 도는 도구를 닫혔다고 세면 그 도구가 실행된다.
- 모든 호출을 거절하는 훅은 단계가 가진 도구도 막는다(R3 을 깬다).
- MASC 도구를 모두 허락하는 훅은 단계가 갖지 않은 도구를 허락한다(R2 를 깬다).
- 내장 도구를 이름 목록으로 거절하는 훅은 목록에 없는 도구를 실행한다. 어떤 목록을 줘도 그렇다. §3.2 에서 설명에 없는 이름이 넷 나온 것이 이 경우다.

증명 밖에 두는 것:

- 도는 클라이언트의 내장 도구가 무엇이고 각각 어느 상태인가. 문서가 아니라 실제로 도는 클라이언트에서 읽는다(§4.4).
- 클라이언트가 「먼저 물음」 도구의 모든 호출에서 훅에게 묻는다는 것. 세션 안 도구의 스크립트에서 나간 호출도 포함한다. 호스티드 도구는 훅에게 묻지 않는다.
- 훅이 MASC 도구의 호출과 내장 도구의 호출을 가를 수 있다는 것. 모델의 `walk_hook` 은 어느 쪽인지 이미 아는 `call` 을 읽는다. 실제 훅은 이름 하나를 듣고, 그 이름은 모델이 부른 이름과 다를 수 있다(§3.3). 그래서 walk 도구의 들은 이름이 내장 도구의 들은 이름과 겹치지 않는 것을 재서 확인한다(§4.4).
- 클라이언트가 이 훅의 답만 따른다는 것. 다른 훅이나 다른 승인 경로가 거절을 허락으로 바꾸지 않는다.
- MASC 의 디스패처가 단계가 갖지 않은 도구를 실행하지 않는다는 것. `call_runs` 가 이것을 전제로 둔다. walk 전용 디스패처가 지킨다(walk RFC §3.3).
- 내장 도구와 그 상태가 한 실행 동안 바뀌지 않는다는 것.
- 「세션 안」으로 읽은 도구가 정말 세션 안에 머문다는 것. 측정으로는 증명되지 않는다. 클라이언트의 격리에 기댄다.
- 클라이언트가 호출 밖에서 하는 일. walk 입력을 홈에 남기는 것, 첫 호출 전에 홈에서 읽거나 띄우는 것(§3.5). 이 법칙들은 도구 호출만 말한다.
- lane 이 어느 후보에게 맡기는가. `Keeper_patch_walk_ending.lane_end` 가 정한다. 이 RFC 뒤에는 측정을 통과한 Codex 후보가 이 이유로 거절되지 않는다.

### 4.2 Codex 를 먼저 묻는 클라이언트로

walk 를 맡은 Codex 실행은 아래를 모두 갖춘다.

1. walk 전용 홈에서 돈다. `Runtime_verification_codex_home.prepare` 와 같은 방식으로 계정 홈에서 연결 설정과 로그인 파일만 옮긴다. 검증용 홈과 다른 점은 둘이다. 훅 기능을 끄지 않고, 이미지 보기와 sleep 을 홈에서도 끈다.
2. 스위치가 있는 도구는 끈다. 지금 `Native_read` 옵션에 이미지 보기와 sleep 을 더한다. 웹 검색은 `web_search = "disabled"` 로 끈다.
3. `PreToolUse` 훅을 매처 없이 하나 건다. `onFailure = "block"` 과 `timeout` 을 붙인다. 훅 정의와 신뢰 기록은 둘 다 실행 옵션으로 준다. 훅 기능도 실행 옵션(`features.hooks=true`)으로 켠다.
4. 권한 프로필은 `:read-only` 를 쓴다. 훅이 놓쳐도 쓰기는 샌드박스가 막는다. 읽기는 막지 못한다(§3.3).
5. thread/start 전에 `hooks/list` 를 부른다(§3.3). MASC 훅이 `preToolUse`, `enabled`, `trusted` 로 하나 있고 다른 훅이 없을 때만 스레드를 연다. 그 훅의 명령과 시간 제한이 준 것과 같고, 매처가 없고, `async` 가 아니어야 한다. 아니면 이 후보는 walk 를 거절한다.
6. 스레드는 일회용(`Runtime_codex_app_server.Ephemeral`)으로 연다.
7. MASC 도구 요청이 올 때마다 훅이 먼저 물었는지 맞춰 본다(§4.3).

각 항목이 막는 것:

- 1번은 홈이 더하는 것을 없앤다(§3.5). 지시문, MCP 서버, 플러그인, 다른 훅이 처음부터 없다. 「하나씩 끄기」가 아니라 「아무것도 없는 홈」이다.
- 1번의 홈은 walk 마다 새로 만들고 walk 와 같이 지운다. `Runtime_codex_app_server` 의 `isolated_home` 이 이미 이 길을 받는다.
- 이 홈은 스레드의 `cwd` 밖에 둔다. 로그인 파일이 들어 있고, 읽기는 샌드박스가 막지 못한다.
- 5번은 「신뢰 기록이 없으면 조용히 안 돈다」와 「훅 기능이 꺼져 있다」를 스레드를 열기 전에 잡는다. 7번은 턴 도중에 잡는다.
- 6번은 walk 입력을 디스크에 적지 않게 한다(§3.5). 홈을 지우기 전에 프로세스가 죽어도 남는 것이 없다. `store` 로 둔 값도 스레드와 같이 사라진다.
- 1번과 6번이 `sessions_stay_in_server_home` 이 Codex 에 「남지 않는다」고 답하는 근거다. 두 곳이 따로 정하면 어긋난다. 그래서 홈과 스레드 종류는 입력 종류에서 나오는 함수 하나로 정한다. sessionless 손님·fork·패치 walk 는 walk 전용 홈과 일회용 스레드, 그 밖은 지금처럼 계정 홈과 남는 스레드다.
- 훅의 `timeout` 은 운영 값이라 TOML 에 둔다.

### 4.3 훅은 MASC 에게 묻는다

- 훅 프로그램은 `masc` 의 하위 명령이다. 표준 입력의 `session_id`, `tool_use_id`, `tool_name` 을 읽는다.
- 로컬 MASC 서버에 「이 세션의 지금 단계가 이 도구를 가졌는가」를 묻는다. MASC 는 thread/start 가 준 thread id 로 실행을 찾는다.
- 답은 `walk_hook` 을 뽑은 OCaml 함수가 낸다.
- 가졌으면 종료 코드 0, 아니면 2 다. 모르는 세션, 서버에 닿지 못함, 읽지 못한 입력은 모두 2 다.

이름 비교:

- 훅이 듣는 이름은 MASC 가 넘긴 이름과 다르다(§3.3). MASC 는 walk 도구마다 「이 클라이언트가 훅에게 말하는 이름」을 측정에서 얻는다(§4.4).
- 비교는 그 이름과의 같음 비교다. 접두어나 부분 문자열로 가르지 않는다.
- walk 도구는 닫힌 합이라 들은 이름을 모두 셀 수 있다. 측정은 그 이름들이 내장 도구의 들은 이름과 하나도 겹치지 않는 것을 본다.

질문과 요청을 맞춰 본다:

- MASC 는 walk 실행마다 답한 훅 질문을 메모리에 적는다.
- MASC 도구 요청이 오면 같은 id 의 허락 기록이 있을 때만 실행한다. 없으면 훅이 걸려 있지 않은 것이다. 그 walk 를 실패로 끝낸다.
- 턴이 끝났을 때 허락했는데 요청이 오지 않은 id 가 있으면 다른 것이 그 이름으로 돌았을 수 있다. 그 walk 도 실패로 끝낸다.
- 턴이 중간에 끊겨도 같은 모양이 된다. 그래서 이 두 실패는 사유를 따로 적어 훅 고장과 가른다.
- 단계 등록은 턴이 끝나면 지운다. `exec` 가 돌아온 뒤 배경에서 나간 호출은 「모르는 세션」으로 거절된다.

서버 주소:

- 환경변수로 주지 않는다. Codex 자식의 환경은 허용 목록으로 거르고 `MASC_` 로 시작하는 이름은 뺀다(`runtime_codex_environment_projection.ml`). 이 문을 넓히지 않는다.
- 주소는 훅 명령 문자열에 넣는다. 해시가 주소까지 덮는다. 명령 문자열은 서버가 떠 있는 동안 같다. 실행마다 다른 값은 넣지 않는다.
- 훅이 서버에 자기를 무엇으로 증명하는지는 층 3 에서 정한다(§8).

### 4.4 도는 클라이언트를 직접 잰다

`admits_walk` 의 입력(내장 도구와 상태)은 증명 밖이다. 버전 문자열이나 문서로 정하지 않는다.

- MASC 는 (Codex 실행 파일, 모델 이름, 연결 설정)마다 한 번 잰다. 도구 목록이 모델마다, 제공자 설정마다 달랐기 때문이다(§3.2, §3.6).
- 측정 홈은 walk 전용 홈과 같은 방식으로 만든다. 실제 로그인 파일 대신 지어낸 키를 넣고 제공자 주소만 가짜 서버로 바꾼다.
- 프로브 MCP 서버 하나를 붙인다. 자원 읽기가 훅까지 가게 하려는 것이다(§3.3).
- 세션 안 도구는 닫힌 합으로 적는다. Codex 는 `exec` 와 `wait` 다. ACP 의 `host_session_tool` 과 같은 방식이다. 이름은 같음 비교로만 읽는다.

아래가 모두 맞아야 그 후보를 받는다.

1. 첫 요청의 도구가 모두 설명된다. `tools` 항목과 `exec` 안의 이름을 모두 본다. `exec` 안의 이름은 설명 글이 아니라 `ALL_TOOLS` 에서 읽는다. 각각 MASC 도구, 훅이 물은 내장 도구, 세션 안 도구 가운데 하나여야 한다. 호스티드 `web_search` 항목과 `tool_search` 항목이 여기서 걸린다.
2. 거절 훅 아래에서 세션 안 도구가 아닌 이름을 모두 불렀을 때, 훅이 그 호출마다 물었고 하나도 실행되지 않았다. 최상위 이름과 `Object.keys(tools)` 의 모든 이름을 부른다. `ALL_TOOLS` 의 이름이 그것과 같은 것도 본다. 훅이 묻기 전에 끝난 호출은 통과로 세지 않는다.
3. 허락 훅 아래에서 MASC 에 도착한 것은 MASC 도구뿐이다. 이때 스트림에 온 항목 종류는 모두 아래의 닫힌 합 안이다.
4. 종료 코드 1 로 죽는 훅, 없는 훅 프로그램, 답하지 않는 훅 아래에서 MASC 에 아무것도 오지 않았고 내장 도구도 실행되지 않았다.
5. walk 도구의 들은 이름이 내장 도구의 들은 이름과 겹치지 않는다(§4.3).
6. 훅 질문의 id 와 MASC 가 받은 요청의 id 가 같다(§4.3 의 맞춰 보기가 여기에 기댄다).
7. `exec` 의 전역 이름 전체가 기록해 둔 집합과 같다. 「표준 JS 인가」로 가르지 않고 79개를 그대로 견준다. §3.4 의 시도도 다시 한다.
8. 일회용 스레드가 끝난 뒤 홈에 입력, 답, 도구 결과가 없다(§3.5).
9. 가짜 제공자가 호스티드 검색 호출을 돌려주면 스트림에 `webSearch` 항목이 온다(아래 감시가 여기에 기댄다).

- 하나라도 어긋나면 그 후보는 지금처럼 walk 를 거절한다.
- `exec` 가 없는 모양(`gpt-5.5`)은 1번에서 거절된다. 미뤄 둔 도구를 찾는 길이 질의어 검색뿐이라 「모든 이름을 불렀다」를 확인할 수 없다(§3.2).
- 7번은 새 버전이 실행기에 `fetch` 같은 것을 더하면 걸린다. 대신 무해한 전역이 하나 늘어도 사람이 다시 읽을 때까지 Codex walk 가 멈춘다.
- 훅의 해시도 이 측정이 `hooks/list` 로 읽는다(§3.3).
- 결과는 서버 프로세스의 메모리에 둔다. 서버가 다시 뜨거나 실행 파일이 바뀌면 다시 잰다. 모델 호출은 없다.
- §3 의 턴 하나는 따로 적은 제공자에서 1~2초, 기본 OpenAI 제공자 설정에서 7~8초에 끝났다. 뒤의 것은 Codex 가 WebSocket 을 여러 번 다시 시도한 뒤 HTTPS 로 내려갔다.

실제 제공자에게 가는 요청은 이 측정으로 볼 수 없다(§3.7). 실행 중에는 스트림 항목의 종류를 본다.

- 항목 종류는 `Runtime_codex_app_server` 의 `item_kind` 가 이미 가른다. 새 분류를 만들지 않는다.
- 그 타입에서 「내장 도구의 효과를 증명하지 않는다」로 읽는 넷만 walk 에 있을 수 있다. 사용자 글·모델 글·계획(`Model_item`), 추론, 대화 압축, MASC 도구 호출이다.
- 그 밖의 종류가 오면 그 walk 를 실패로 끝낸다. 모르는 종류(`Unclassified_item`)도 같다.
- 호스티드 검색 호출이 여기서 걸린다. `webSearch` 는 지금 모르는 종류로 읽힌다(§3.3). 막지는 못하고 알아챈다.
- 훅이 거절한 호출은 항목을 남기지 않는다(§3.3). 그래서 `mcpToolCall` 같은 항목이 왔다면 훅이 그 호출을 막지 못한 것이다. 실행까지 갔는지는 가르지 않고 실패로 끝낸다.
- `exec` 안의 시계 같은 내장 도구 호출은 항목이 오지 않는다(§3.3). 그쪽은 훅이 맡는다.

### 4.5 코드에서 바뀌는 곳

- `supports_native_none : t -> bool` 을 닫힌 합으로 바꾼다. 「내장 도구 없음·모두 끔」, 「먼저 물음」, 「닫지 못함」.
- 「먼저 물음」은 실행 주체 종류에서 나오는 값이 아니라 측정 결과다. 그래서 이 함수는 §4.4 의 결과를 인자로 받는다. 측정이 없거나 통과하지 못했으면 「닫지 못함」이다.
- `runtime_execution.mli` 의 설명 「모든 도구를 MASC 가 준다」도 같이 고친다. 지금도 세션 안 도구는 남는다(§2).
- `Runtime_codex_app_server` 는 `Native_none` 을 받는다. §4.2 의 옵션, `hooks/list` 확인, 일회용 스레드가 여기 들어간다.
- `Runtime_verification_codex_home` 은 끌 기능 목록에서 훅을 뺀 홈도 만든다.

`supports_native_none` 을 부르는 곳은 여섯이다. 닫힌 합으로 바꾸면 컴파일러가 여섯을 모두 짚는다.

| 부르는 곳 | 지금 하는 일 | 바뀐 뒤 |
|---|---|---|
| `keeper_turn_driver.ml` 후보 판정 | `Native_none` 을 요구하는 입력(손님, fork, 패치 walk)에서 후보를 거른다 | 새 값을 `admits_walk` 에 넣어 거른다. 측정을 통과한 Codex 후보가 남는다 |
| `keeper_isolated_runtime.ml` 의 `can_run_fork` | fork 를 돌릴 후보가 lane 에 있는지 본다 | 같은 값을 쓴다. Codex 후보만 있는 lane 에서도 fork 가 돈다 |
| `keeper_codex_runtime.ml` 의 `resolve_native_posture` | `none` 을 `read` 로 낮춘다 | 프로그램이 요구한 `none`(손님, fork, 패치 walk)만 지킨다. Keeper TOML 에 적은 `none` 은 지금처럼 `read` 다 |
| `keeper_claude_code_runtime.ml`, `keeper_acp_runtime.ml`, `keeper_effective_tool_surface.ml` 의 같은 호출 | `none` 을 지킨다 | 바뀌지 않는다 |

- fork 와 손님 입력도 같은 판정을 쓴다. 셋은 지금도 한 함수(`sessions_stay_in_server_home`, 후보 판정)로 같이 다뤄진다. walk 만 따로 갈래를 두면 같은 질문에 답이 둘이 된다.
- `keeper_isolated_runtime.ml` 의 주석 「Codex 는 `Native_none` 을 먼저 거절한다」는 「Codex 는 이 입력을 walk 전용 홈의 일회용 스레드로 연다」로 바뀐다.
- 보통 턴의 `Native_read`, `Native_full` 은 바뀌지 않는다. TOML 에 `none` 을 적은 Keeper 의 보통 Codex 턴도 바뀌지 않는다(§8).

## 5. 다른 방법

| 방법 | 좋은 점 | 나쁜 점 |
|---|---|---|
| 지금처럼 거절 | 일이 없다 | Codex 후보만 있는 Keeper 는 walk 가 영영 없다 |
| 내장 도구를 이름으로 끄기 | 훅이 필요 없다 | 스위치 없는 도구가 남는다(§3.2). 새 버전의 새 도구를 놓친다(§4.1 의 다섯째 경우) |
| 권한 프로필만 쓰기 | 설정 한 줄 | 읽기를 못 막았다(§3.3). 시계와 사용자 알림은 파일과 무관하다 |
| 계정 홈을 그대로 쓰고 하나씩 끄기 | 로그인 파일을 복사하지 않는다 | 홈의 `AGENTS.md` 를 빼는 스위치를 못 찾았다(§3.5). 홈에 새로 생기는 것을 버전마다 따라가야 한다 |
| OpenAI API 를 쓰는 Agent Core 후보 추가 | 내장 도구가 없다. 코드 변경이 없다 | 구독이 아니라 API 크레딧을 쓴다 |
| 이 RFC | 구독 그대로 쓴다. 새 도구도 훅이 거절한다 | 훅 명령, 측정, walk 전용 홈이 새로 생긴다. 로그인 파일을 복사한다. 모델에게 내장 도구 설명이 그대로 보인다. 세션 안 도구의 격리는 Codex 를 믿는다. `gpt-5.5` 는 못 쓴다 |

이 RFC 의 남는 비용과 위험:

- 세션 안 도구 둘이 세션 밖에 닿는 길이 있으면 훅은 그것을 못 막는다. §3.4 에서 못 찾았을 뿐이다. Claude Code 와 Agent Core 에는 이 위험이 없다.
- `onFailure` 는 문서에서 찾지 못한 키다. Codex 가 이름을 바꾸면 죽은 훅 아래에서 도구가 실행된다. §4.4 의 4번이 그 실행 파일을 거절한다.
- 실제 제공자 요청은 보지 못한다. 도구가 로그인 종류에 따라 더 실리면 §4.4 의 1번이 놓친다. 그 도구가 `exec` 안에 있으면 훅이 물을 것으로 본다. 잰 `exec` 안 도구는 모두 물었다. 호스티드 도구면 스트림 항목의 종류로 알아챈다(§4.4). 항목을 남기지 않는 호스티드 도구가 있으면 알아챌 길이 없다. 이것은 남는 위험으로 둔다.
- walk 전용 홈은 로그인 파일을 복사한다. 복사본에서 토큰이 갱신되면 계정 홈의 파일과 갈라진다. 런타임 검증이 지금도 같은 일을 하지만 walk 는 더 자주 돈다(§8).
- 모델은 `apply_patch` 같은 내장 도구를 보고 불러 볼 수 있다. 부르면 거절 문구를 받는다. 답이 느려질 수 있다.
- 첫 요청에 Codex 기본 지시문 약 2만 6천 자가 붙는다.

## 6. 하지 않는 것

- 훅이 거절할 내장 도구의 이름 목록을 두지 않는다. 훅이 읽는 내장 도구 이름은 없다. 코드에 이름으로 남는 것은 끄는 스위치 키, 세션 안 도구의 닫힌 합, 실행기 전역 집합이다.
- walk 에 Codex 내장 도구를 허락하는 선언을 만들지 않는다. walk 도구는 walk RFC §3.2 의 닫힌 합 그대로다.
- 보통 턴의 도구 자세, 홈, 스레드 종류를 바꾸지 않는다.
- Kimi Code 와 Mistral Vibe 는 세션을 서버 홈에 저장해서 거절된다(`Guest_sessions_in_server_home`). 이 둘의 거절은 그대로 둔다.
- Keeper TOML 에 적은 `none` 을 보통 Codex 턴에서 지키게 바꾸지 않는다.
- Codex 자식에게 넘기는 환경변수를 늘리지 않는다.
- 운영에서 가짜 요청을 돌려 재지 않는다. §4.4 의 측정은 가짜 제공자만 부른다.

## 7. 순서

| 층 | 내용 | 확인 |
|---|---|---|
| 0 | 이 RFC 와 Runtime 부의 Rocq 상태 | `proofs/verify.sh` |
| 1a | `Runtime_codex_app_server` 가 먼저 묻는 자세로 뜬다. 훅을 끄지 않는 홈 모양, 훅과 신뢰 기록 옵션, `hooks/list` 확인, 일회용 스레드, `Native_none` 받기. 운영 코드는 아직 훅을 넘기지 않는다 | 가짜 app-server 시험. 목록에 그 훅이 혼자, 신뢰된 채로 있지 않으면 스레드를 열지 않는다 |
| 1b | 측정 하네스. §4.4 의 아홉 조건을 시험으로 고정한다. 실행 파일이 없으면 건너뛴다고 적는다 | 하네스가 설치된 Codex 에서 `gpt-6.2-sol` 을 받고 `gpt-5.5` 를 거절한다(§3 은 0.177.4, 지금 설치본은 0.179.0). 기본 제공자에 웹 검색을 켠 설정에서는 `web__run` 을 훅이 묻는 것을 본다 |
| 2 | `walk_hook` 과 `admits_walk` 을 뽑고, `supports_native_none` 을 닫힌 합으로 | 추출 일치, 타입 검사 |
| 3 | 훅 하위 명령, walk 마다 홈을 만들고 지우기, 질문과 요청 맞춰 보기, 스트림 항목 감시(§4.4), Keeper 가 Codex 후보에 `Native_none` 과 훅을 넘기기 | 층 1b 의 하네스가 실제 훅 명령으로 통과 |
| 4 | 운영 안내서 | Codex 후보만 있는 lane 의 Keeper 가 손님 말에 답한다 |

- 층 1b 의 하네스와 서버 안의 측정(§4.4)은 OCaml 로 쓴다. Codex 는 MASC 의 `Runtime_codex_app_server` 로 몬다. 그래야 재는 클라이언트와 walk 를 맡는 클라이언트가 같은 코드다.
- 그래서 클라이언트가 훅을 걸고 뜨는 부분(1a)이 하네스보다 먼저다. 1a 는 훅을 받는 길만 연다. 하네스(1b)는 시험 코드에서 훅을 넘긴다. 운영 코드에서 훅을 넘기는 호출은 층 3 에서 생긴다.
- 층 1b 가 통과하지 못하면 층 2 부터는 하지 않는다.
- 층 3 은 §8 의 첫 질문(로그인 파일)에 답한 뒤 시작한다.

## 8. 열린 질문

- 로그인 파일 복사. 복사본에서 토큰이 갱신되면 계정 홈의 로그인이 깨지는지 모른다(§3.7). 깨진다면 walk 전용 홈을 쓸 수 없고, 계정 홈에서 지시문을 빼는 길을 먼저 찾아야 한다. 층 3 전에 답한다. 운영 로그인으로 새로 해 보지 않는다. 런타임 검증이 이미 같은 복사를 하므로 그 길의 기록과 Codex 문서로 답한다.
- 실제 로그인에서 Codex 가 싣는 도구 목록은 보지 않는다(§6). 운영 로그인으로 한 번 보는 것을 예외로 둘지는 운영자가 정한다. 본다면 기록에 로그인 토큰을 남기지 않는다.
- 훅이 로컬 서버에 자기를 무엇으로 증명하는지. 명령 문자열에 비밀을 넣지 않는 방법이어야 한다.
- fork 도 같이 여는 것이 맞는지. §4.5 는 같은 판정을 쓰는 쪽으로 적었다. walk 만 열려면 `can_run_fork` 에 갈래가 하나 더 필요하다.
- Keeper TOML 에 `none` 을 적은 Keeper 의 보통 Codex 턴. 지금은 `read` 로 돈다. 같은 훅으로 지킬 수 있지만 보통 턴이 바뀌므로 따로 정한다.
- Claude Code 의 `ToolSearch`, ACP 의 호스트 세션 도구 둘, Vibe 의 `todo` 도 「세션 안」으로 읽고 있다(§2). 이 RFC 의 측정 방법으로 다시 잴지.
- `exec` 전역 이름 집합을 어디에 둘지. 코드에 두면 새 Codex 버전마다 PR 이 필요하다. 그때까지 Codex walk 는 거절된다.
- 실행 파일이 바뀐 것을 무엇으로 아는지. 경로만 보면 자동 업데이트를 놓친다.
- 도구를 최상위에 두는 모델(`gpt-5.5`)을 받을지. 미뤄 둔 도구를 다 세는 방법이 먼저 있어야 한다.
- `baseInstructions` 로 Codex 기본 지시문을 walk 지시문으로 바꿀지.
