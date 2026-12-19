---
rfc: "a-stored-service-reply-gives-its-beginning-to-the-model-as-a-block"
title: "저장된 붙은 서비스 응답도 앞부분을 모델에게 준다 — 마커는 그대로, 앞부분은 다른 글 블록"
status: Draft
created: 2026-12-19
updated: 2026-12-19
author: claude
related: ["a-keeper-uses-any-mcp-server-through-masc", "0510"]
---

# RFC: 저장된 붙은 서비스 응답도 앞부분을 모델에게 준다 — 마커는 그대로, 앞부분은 다른 글 블록

사람이 Figma 페이지의 스크린샷을 보여 달라고 했다. Keeper 는 페이지의 메타데이터를 불렀고 204,207바이트가 덩어리로 저장돼 `[masc:blob sha256=… bytes=204207 mime=text/plain preview=""]` 한 줄만 돌아왔다.
어디에 뭐가 있는지 보이지 않아서 Keeper 는 노드를 하나씩 훑었다. 한 턴에 메타데이터 호출 83번, 요청마다 모델을 한 번씩 부르다가 xAI 계정의 크레딧이 닳았다(2026-12-18).

사용자가 12-19 에 이것을 고치자고 했다. 이 판은 저장된 응답의 앞부분을 모델에게 글 블록 하나로 준다. 마커는 건드리지 않는다. 사람이 보는 글도 바뀌지 않는다.

첫 판(#60647, `f3f0a5ffd8f`)은 마커 앞에 앞부분을 한 글로 붙였다. 리뷰(code-reviewer-uncle)가 마커를 알아보는 곳은 글 전체가 마커여야 한다고 짚었고, 그 판은 걷어냈다(§2.2).

- 근거 기준: 코드는 main `dcc01f50881` 에서 읽었다. 사고 기록은 그날의 서버 로그(`masc-start-20261218T103333Z.log`)와 그 Keeper 의 raw-traces 턴 `turn-1797591441889-33b8-000167` 이다.
- 이 RFC 는 MCP 서버 RFC(`a-keeper-uses-any-mcp-server-through-masc`)의 층이 아니다. 붙은 서비스 전체에 닿는 일이라 따로 쓴다.

## 0. 요약

- **[사실]** 인라인 한도를 넘는 붙은 서비스 응답은 덩어리로 저장되고, 모델에게는 미리보기가 빈 마커 한 글 블록만 간다. 한도는 갈래마다 다르다: Agent Core 65,536바이트, Claude Code 32,768바이트, Codex·ACP 16,384바이트(`lib/runtime/runtime_execution.ml:96`, `:114-119`).
- **[사실]** 도구 결과에는 글(`content`)과 글 블록 목록(`content_blocks`)이 따로 있다. 모델은 모든 갈래에서 블록을 읽는다. 사람이 보는 글은 `content` 에서 나온다(§1.2).
- **[사실]** 마커를 알아보는 곳은 글 전체가 마커여야 한다. 마커에 글을 붙이면 보존·줄이기·화면이 마커를 못 알아본다(§2.2).
- **[사실]** 미리보기가 비어 있는 것은 결함이 아니라 안전 설계다. 마커는 사람에게 가림 없이 그대로 보인다(§2.1).
- **[사실]** 다른 도구의 저장 결과는 4KiB 머리+꼬리 미리보기를 마커에 싣는다. 붙은 서비스는 싣지 않는다.
- **[사실]** 저장된 응답 전체를 읽는 길은 `keeper_artifact_read` 하나다. 한 쪽은 최대 16,384바이트이고 `contains` 로 줄을 찾을 수 있다.
- **[사실]** 사고 턴에서 모델은 다른 노드 38개를 요청마다 하나씩 읽었고(19:57:39~20:00:30), 이어서 같은 노드를 43번 연속 똑같이 불렀다(20:00:34~20:03:47). 턴 도중 덩어리 두 개(105,159·204,207바이트)를 `keeper_artifact_read` 로 다섯 번 읽었다.
- **[제안]** 한도를 넘은 성공 응답에서 `content` 는 마커 하나로 그대로 두고, `content_blocks` 의 마커 앞에 응답의 앞부분을 글 블록 하나로 넣는다(§3.1).
- **[결정]** 앞부분은 4,096바이트고, 한도를 넘은 미디어 응답에도 같은 길을 쓴다(사용자, 2026-12-19. §3.4, §3.5).
- **[사실]** `keeper_artifact_read` 설명의 「이 도구가 읽는 유일한 길이다」는 앞부분이 생기면 틀린 문장이 된다. 「전체를 읽는 유일한 길」로 고친다.
- **[사실]** 같은 호출의 반복은 이 RFC 가 다루지 않는다(§3.7).

## 1. 지금 일어나는 일

### 1.1 저장되는 흐름

1. `Keeper_identity_tools.tool_result_of_call` 이 응답을 모델 글로 합친다(`lib/keeper/keeper_identity_tools.ml:1062`).
2. 합친 글이 한도를 넘으면 `fit` 이 덩어리로 저장한다. 이때 미리보기는 `String.trim (compose "")` 다(`:947-950`). 성공 응답에서 `compose` 는 항등 함수라 미리보기는 늘 빈 문자열이다. 실패 응답에서는 안내문이 미리보기로 간다.
3. 모델 블록은 `Text 마커` 와 글자가 아닌 블록이다(`:1097-1099`). 글자 블록은 버린다.
4. 사람이 보는 글은 `Keeper_mcp_view.stored ~marker` 로 만든다(`:1103`, `lib/keeper/keeper_mcp_view.ml:30-31`).

### 1.2 글은 어디로 가나

`content` 와 `content_blocks` 는 끝까지 따로 다닌다. 어느 것을 다른 것에 합치는 코드는 없다.

| 읽는 곳 | 읽는 것 | 근거 |
|---|---|---|
| Agent Core 모델: Anthropic | `content_blocks` 만 | `packages/agent_core/lib/llm_provider/backend_anthropic.ml:557-569` |
| Agent Core 모델: OpenAI 호환·Ollama | `content_blocks` 만 | `backend_openai_serialize.ml:457-480` |
| Agent Core 모델: Responses | `content_blocks` 만 | `backend_openai_responses.ml:163-170` |
| Agent Core 모델: Gemini | 둘 다 | `backend_gemini.ml:471-491` |
| Claude Code·Codex·ACP | `content_blocks` 만 | `lib/runtime/runtime_official_client_tool.ml:125-139` |
| Agent Core 기록·실행 일지 | 둘 다 (블록과 `text_content`) | `packages/agent_core/lib/base/history.ml:292-304` |
| 도구 호출 장부의 `output` | `content` | `lib/keeper/keeper_hooks_agent_core.ml:791-800`, `lib/keeper_tool_call_log.ml:938-943` |
| 사람 화면: TUI | `content` | `lib/masc_tui/store/chat_transcript.ml:706-722` |
| 사람 화면: 대시보드 | `content` | `dashboard/src/workspaces/keepers/keeper-chat-tab.ts:3295`, `dashboard/src/lib/tool-blob-marker.ts:30-57` |
| tool-result 경로 | `content` | `lib/server/server_keeper_tool_result.ml:84-100` |
| 실행 기록 화면(CanAdmin) | 블록 글 (비밀 값 가림만) | `lib/server/server_dashboard_http_keeper_execution_history.ml:63-75` |
| 덩어리 보존 스윕 | `content` 와 각 글 블록을 따로 | `lib/tool_blob_store/tool_blob_maintenance.ml:309-311` |
| 끝난 턴 줄이기 | `content` 와 각 글 블록을 따로 | `lib/keeper/keeper_model_input_demotion.ml:187-191` |

두 가지가 여기서 나온다.

- 모델은 블록을 읽는다. 블록에 글을 넣으면 모델이 본다.
- 사람이 보는 글은 `content` 에서 나온다. `content` 를 바꾸지 않으면 사람이 보는 글은 바뀌지 않는다.

## 2. 마커에는 글을 못 붙인다

### 2.1 미리보기에 넣으면 안 되는다

인라인 응답에는 두 글이 섞일 수 있다. 모두에게 공개된 글과 모델에게만 보이는 글(MCP 의 `annotations.audience`)이다.

- 인라인: 모델은 합친 글 전체를 본다. 사람은 `Keeper_mcp_view.observed_text` 가 공개 범위만 남기고 나머지를 `[REDACTED]` 로 바꾼 글을 본다(`keeper_mcp_view.ml:146-193`).
- 저장: `stored ~marker` 가 범위를 버린다. `redact` 는 범위가 없으면 기록된 글을 통째로 돌려준다(`:168`). 즉 마커에 적힌 글은 사람에게 그대로 보인다.
- `for_result` 의 계약은 「다른 실행의 글이나 아티팩트 마커에는 색인을 적용하지 않는다」다(`keeper_mcp_view.mli:17-19`). `keeper_identity_tools.ml:1080` 의 주석도 「마커는 안전한 경고만 싣고 인라인 바이트를 싣지 않는다」고 적는다.

그래서 마커의 미리보기에 응답 앞부분을 넣는 고침은 하지 않는다. 12-19 에 로컬에서 그렇게 고쳤다가 이 사실을 보고 되돌렸다.

### 2.2 한 글로 붙여도 안 된다

`Tool_output.is_marker` 는 접두사만 본다(`lib/tool_blob_store/tool_output.ml:344`). 그런데 `decode_from_agent_core` 는 글 전체를 읽는다(`:545-546`). 앞부분이 붙은 글은 `Not_marker` 다.

마커를 읽는 곳은 그 글을 더는 마커로 세지 않는다.

- 보존: `add_references` 는 마커도 JSON 도 아닌 글을 「참조 없음」으로 센다(`tool_blob_maintenance.ml:309-311`). 기록에 남은 결과가 덩어리를 붙잡지 못할 수 있다.
- 끝난 턴 줄이기: `is_plain_text_body` 가 그 글을 평문으로 본다(`keeper_model_input_demotion.ml:187-191`). 머리와 마커를 새 덩어리로 또 저장할 수 있다.
- 화면: tool-result 경로는 `content` 가 온전한 마커여야 덩어리를 열어 준다(`server_keeper_tool_result.ml:84-100`). 대시보드의 마커 분석기도 글 전체에 묶인 정규식이다(`tool-blob-marker.ts:30`).

## 3. 설계

### 3.1 모델이 보는 것

한도를 넘은 성공 응답의 블록은 세 부분이 된다.

```text
Text <응답의 앞부분>
Text [masc:blob sha256=… bytes=… mime=text/plain preview=""]
<글자가 아닌 블록>
```

- 바뀌는 곳은 `keeper_identity_tools.ml:1098` 의 `Some (Text content :: native)` 하나다. 그 앞에 `Text` 블록을 하나 더한다.
- `content` 는 마커 그대로다. 마커는 응답 글을 싣지 않는다.
- 앞부분은 합친 글의 접두사다. UTF-8 문자 경계에서 자른다.
- 모든 갈래가 블록을 모델에게 보내므로(§1.2), 갈래마다 다른 일은 없다.

### 3.2 사람이 보는 것

사람 화면과 장부는 바뀌지 않는다. 관리자용 실행 기록 화면 하나는 아래 셋째 줄과 같이 달라진다.

- 사람 화면과 장부는 `content` 를 읽는다(§1.2). `content` 는 마커 하나이므로 사람은 지금처럼 마커를 보고 그것을 열어 응답 전체를 읽는다.
- 블록 글은 CanAdmin 실행 기록 화면에만 보인다. 거기에는 비밀 값 가림만 있고 모델 전용 글을 가리는 가림은 없다. 인라인 응답의 블록은 지금도 같은 화면에서 같은 방식으로 보인다.
- 저장된 응답에서는 앞부분이 그 화면에 새로 보인다. 모델 전용 글이 그 안에 있으면 관리자도 본다. 범위는 관리자 화면 하나뿐이다.
- 새 가림 코드는 없다. 첫 판이 제안한 `Keeper_mcp_view` 의 앞부분 가림 함수는 필요하지 않다.

### 3.3 보존과 줄이기

- 마커는 `content` 에 그대로 있다. 모든 마커 인식기가 지금처럼 읽는다.
- 스윕은 기록의 모든 글자열을 훑어 참조를 찾는다. 기록의 `text_content` 와 장부의 `output` 이 마커를 그대로 담고 있다.
- 앞부분 블록은 줄이기에서 자기 자신의 평문 본문이다. 턴이 끝난 뒤 요청이 줄면 자기 마커로 바뀐다. 마커 안의 마커가 아니다.

### 3.4 크기

4,096바이트다. 이름은 따로 둔다(`stored_reply_head_bytes`). `Tool_blob_store.preview_max` 와 값이 같지만, 그 상수는 머리+꼬리 미리보기의 예산이라 뜻이 다르다. 한쪽만 바꿀 일이 생겨도 서로 묶이지 않는다.

재어 보면 사고 난 페이지 XML(204,207바이트)의 처음 2,048바이트는 23줄에 요소 17개, 4,096바이트는 43줄에 요소 30개, 16,384바이트는 204줄에 요소 128개다(12-19 실측). 셋 다 루트 `canvas` 와 첫 `section` 으로 시작한다. 나머지 섹션의 목록은 `keeper_artifact_read` 의 `contains` 검색이 맡는다.

사용자에게 좋은 쪽을 고른 근거는 둘이다.

- 저장 응답을 한 번 더 읽는 호출은 모델 요청 하나이고, 요청마다 문맥 전체를 다시 보낸다. 그 호출 하나를 피하는 것이 이후 요청마다 4KiB 를 더 싣는 비용보다 크다.
- 16,384바이트는 `keeper_artifact_read` 의 한 쪽과 같다. 예산이 네 배라 쓰지 않는다.

저장 응답 하나가 그 턴의 이후 요청마다 4KiB 를 더 싣는다. 끝난 턴에는 §3.3 의 줄이기가 적용된다.

### 3.5 한도를 넘은 미디어 응답

같은 길을 쓴다.

- 미디어 참조가 있는 응답은 글과 참조 줄을 묶어 매니페스트로 저장하고 `content` 에 매니페스트 마커를 싣는다(`keeper_identity_tools.ml:1064-1075`).
- 한도 안에서는 모델이 이미 글을 본다. 블록이 응답 글 블록과 마커다(`:1099`). 그래서 작은 응답은 바꾸지 않는다.
- 한도를 넘으면 글이 없다. 블록이 `Text 마커` 와 글자가 아닌 블록이다(`:1098`). 여기에 앞부분을 넣는다. 앞부분은 `full_content`(응답 글과 참조 줄)의 접두사다.
- 사람에게 달라지는 것은 없다. `content` 는 매니페스트 마커 그대로다.

### 3.6 실패 응답

바꾸지 않는다. 실패 응답의 마커는 지금도 안내문을 미리보기로 싣고 응답 글은 싣지 않는다(`keeper_mcp_view.failure_mask`, `:218`).

### 3.7 같은 호출의 반복

이 RFC 는 43번의 반복을 다루지 않는다. masc 는 반복 횟수로 턴을 멈추지 않는다(헌법 `magic_number`).

RFC-0510 은 병합돼 있다. 문서는 #49591(2026-11-07), 첫 구현은 #55390(2026-11-28)이다. 도구 파일에 `same_turn_result_stub = true` 를 적은 도구에서, 같은 턴 안에서 글이 같은 결과를 `[masc:same-result first_tool_use_id=… bytes=… sha256=…]` 한 줄로 바꾼다(`lib/keeper/keeper_same_turn_result_stub.ml`, `keeper_turn_driver_try_provider.ml:2116-2141`). 지금 켜진 도구는 `masc_board_post_get` 하나다.

사고에는 닿지 않는다. 이유는 둘이다.

- 붙은 서비스 도구는 도구 파일이 없어서 선언할 자리가 없다(`keeper_tool_descriptor.ml:2752-2759`).
- 최소 크기가 2,048바이트인데(`aged_result_min_bytes`, `keeper_turn_driver_try_provider.ml:924`), 반복된 결과는 497바이트였다.

## 4. 확인

- 모델 블록: 한도를 넘은 성공 응답의 블록이 `[앞부분; 마커; 글자가 아닌 블록]` 이다. `content` 는 마커 하나이고 `decode_from_agent_core content` 는 `Decoded` 다(`test/test_keeper_identity_tools.ml`).
- 앞부분: 4,096바이트를 넘지 않고 UTF-8 문자 경계에서 끝난다.
- 갈래: Anthropic·OpenAI 호환·Responses·Ollama·Gemini 와 공식 클라이언트 세 갈래가 앞부분 블록을 보낸다. 이 경로들을 시험하는 기존 시험이 그대로 통과한다.
- 사람: 장부의 `output` 과 tool-result 경로가 지금과 같다(`test_keeper_tool_call_log.ml`, `test_keeper_tool_result_source.ml`).
- 보존: 턴이 끝난 뒤 스윕이 그 덩어리를 참조로 센다.
- 줄이기: 끝난 턴에 앞부분 블록이 어떻게 되는지 재고 적는다.
- 미디어 응답: 한도를 넘은 응답에 앞부분 블록이 있고 한도 안의 응답은 지금과 같다.
- 실패 응답: 지금 시험(`test_tool_error_does_not_authorize_retry`)이 그대로 통과한다.

## 5. 하지 않는 것

| 하지 않는 것 | 이유 |
|---|---|
| 마커의 미리보기에 응답 글 넣기 | 마커는 사람에게 가림 없이 보인다(§2.1) |
| 마커와 앞부분을 한 글로 붙이기 | 마커를 알아보는 곳이 깨진다(§2.2) |
| 사람이 보는 글 바꾸기 | `content` 가 마커로 남아야 보존·화면이 그대로다 |
| 꼬리 부분도 주기 | 필요해지면 더한다 |
| 인라인 한도 올리기 | 204,207바이트는 올려도 넘는다. 한도는 전송 예산이다 |
| 반복 횟수로 턴 멈추기 | 헌법 `magic_number` |
| 붙은 서비스 도구에 같은 턴 포인터 켜기 | 선언할 자리와 최소 크기를 바꿔야 한다. 별도 결정이다(§3.7) |
| 다른 도구의 저장 결과 바꾸기 | 그 마커는 이미 미리보기를 싣는다. 가림이 없는 도구다 |

## 6. 정해진 것과 남는 것

정해진 것 (사용자, 2026-12-19)

1. 앞부분은 4,096바이트다. 사용자가 「사용자에게 좋은 쪽」으로 판단을 맡겼고 §3.4 의 근거로 정했다.
2. 한도를 넘은 미디어 응답에도 앞부분을 준다. 사용자가 「사람에게 유용한가, Keeper 에게도 유용한가」를 물었다. Keeper 에게는 그 호출 하나가 없어진다. 사람에게는 달라지는 것이 없다. 첫 판은 「응답의 공개된 앞부분이 보인다」라고 적었는데, 사람 화면은 `content` 만 읽으므로 틀린 말이었다(§3.5).
3. `keeper_artifact_read` 설명의 「이 도구가 읽는 유일한 길이다」는 「전체를 읽는 유일한 길」로 고친다.

남는 것

- 붙은 서비스 도구에 같은 턴 포인터(RFC-0510)를 켤 것인가. 이 RFC 의 범위 밖이다(§3.7).
- 끝난 턴에 앞부분 블록이 줄이기 규칙에 어떻게 걸리는지는 구현할 때 재고 §4 에 적는다.
- 읽다 본 것: 저장된 응답을 tool-result 경로로 열면 서버는 덩어리를 가림 없이 준다(`server_keeper_tool_result.ml:84-100`). 클라이언트가 가리는지는 확인하지 못했다. 이 RFC 와 무관하니 따로 본다.

## 7. 출처

확인 시각은 2026-12-19 이다.

- 서버 로그 `~/me/.masc/logs/masc-start-20261218T103333Z.log`: `kidsnote-vincent-agent-leader` 의 `figma_get_metadata` 호출 기록.
- raw-traces `~/me/.masc/keepers/kidsnote-vincent-agent-leader/raw-traces/turn-1797591441889-33b8-000167.jsonl`: 도구 호출 88(`figma_get_metadata` 83, `keeper_artifact_read` 5), `run_finished` 의 오류 문장.
- `lib/keeper/keeper_mcp_view.ml` 과 `.mli`, `lib/keeper/keeper_identity_tools.ml`, `lib/tool_blob_store/`(`tool_output.ml`, `tool_blob_store.ml`, `tool_blob_maintenance.ml`), `config/tools/keeper_artifact_read.toml`.
- RFC-0510 `docs/rfc/RFC-0510-a-repeated-tool-result-in-one-turn-is-sent-as-a-pointer-to-the-first.md`, `lib/keeper/keeper_same_turn_result_stub.ml`, `config/tools/masc_board_post_get.toml:36`, GitHub #49591·#55390.
- 리뷰 #60647 의 code-reviewer-uncle 판정(2026-12-19 04:33 UTC): §2.2 와 §1.2 의 판을 그 지적에서 시작했다.
