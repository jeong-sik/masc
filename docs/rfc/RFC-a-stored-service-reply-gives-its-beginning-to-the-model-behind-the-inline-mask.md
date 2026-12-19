---
rfc: "a-stored-service-reply-gives-its-beginning-to-the-model-behind-the-inline-mask"
title: "저장된 붙은 서비스 응답도 앞부분을 모델에게 주고 사람에게는 인라인과 같게 가린다"
status: Draft
created: 2026-12-19
updated: 2026-12-19
author: claude
related: ["a-keeper-uses-any-mcp-server-through-masc", "0510"]
---

# RFC: 저장된 붙은 서비스 응답도 앞부분을 모델에게 주고 사람에게는 인라인과 같게 가린다

사람이 Figma 페이지의 스크린샷을 보여 달라고 했다. Keeper 는 페이지의 메타데이터를 불렀고 204,207바이트가 덩어리로 저장돼 `[masc:blob sha256=… bytes=204207 mime=text/plain preview=""]` 한 줄만 돌아왔다.
어디에 뭐가 있는지 보이지 않아서 Keeper 는 노드를 하나씩 훑었다. 한 턴에 메타데이터 호출 83번, 요청마다 모델을 한 번씩 부르다가 xAI 계정의 크레딧이 닳았다(2026-12-18).

사용자가 12-19 에 이것을 고치자고 했다. 이 RFC 는 모델이 저장된 응답의 앞부분을 보게 하되, 사람에게 보이는 글에는 인라인 응답과 같은 가림을 유지하는 법을 정한다.

- 근거 기준: 코드는 main `90b6b2c50cf` 에서 읽었다. 사고 기록은 그날의 서버 로그(`masc-start-20261218T103333Z.log`)와 그 Keeper 의 raw-traces 턴 `turn-1797591441889-33b8-000167` 이다.
- 이 RFC 는 MCP 서버 RFC(`a-keeper-uses-any-mcp-server-through-masc`)의 층이 아니다. 그 문서는 같은 날 여러 세션이 고치고 있다. 붙은 서비스 전체에 닿는 일이라 따로 쓴다.

## 0. 요약

- **[사실]** 인라인 한도를 넘는 붙은 서비스 응답은 덩어리로 저장되고 모델에게는 미리보기가 빈 마커 한 줄만 간다. 한도는 갈래마다 다르다: Agent Core 65,536바이트, Claude Code 32,768바이트, Codex·ACP 16,384바이트(`lib/runtime/runtime_execution.ml:96`, `:114-119`).
- **[사실]** 미리보기가 비어 있는 것은 결함이 아니라 안전 설계다. 마커는 사람에게 가림 없이 그대로 보인다. 마커에 응답 글을 넣으면 모델에게만 허락된 글이 새어 나간다(§2).
- **[사실]** 다른 도구의 저장 결과는 4KiB 머리+꼬리 미리보기를 마커에 싣는다. 그 목적이 주석에 「모델이 여러 턴에 걸쳐 덩어리를 읽는 일을 피하게 한다」로 적혀 있다.
- **[사실]** 저장된 응답을 읽는 길은 `keeper_artifact_read` 하나다. 한 쪽은 최대 16,384바이트이고 `contains` 로 줄을 찾을 수 있다. 도구 설명에 「런타임은 저장된 아티팩트를 모델 기록에 다시 넣지 않는다. 이 도구가 읽는 유일한 길이다」라고 적혀 있다.
- **[사실]** 사고 턴에서 모델은 다른 노드 38개를 요청마다 하나씩 읽었고(19:57:39~20:00:30), 이어서 같은 노드를 43번 연속 똑같이 불렀다(20:00:34~20:03:47). 턴 도중 덩어리 두 개(105,159·204,207바이트)를 `keeper_artifact_read` 로 다섯 번 읽었다.
- **[제안]** 모델에게는 응답의 앞부분을 마커 앞에 준다. 사람에게는 그 앞부분을 인라인 응답과 같은 규칙으로 가린다. 마커는 응답 글을 담지 않는다(§3).
- **[결정]** 크기는 4,096바이트고, 미디어가 섞인 응답에도 같은 길을 쓴다. 사용자가 12-19 에 「사용자에게 좋은 쪽」, 「사람에게 유용한가, Keeper 에게도 유용한가」로 판단을 맡겼다. 근거는 §3.3 과 §3.5 다.
- **[사실]** `keeper_artifact_read` 설명의 「이 도구가 읽는 유일한 길이다」는 앞부분이 생기면 틀린 문장이 된다. 「전체를 읽는 유일한 길」로 고친다.
- **[사실]** 같은 호출의 반복은 이 RFC 가 다루지 않는다. RFC-0510 은 병합돼 있다. 붙은 서비스 도구에는 그걸 켤 자리가 없고, 사고 난 반복 결과는 497바이트라 최소 크기에 못 미친다(§3.6).

## 1. 지금 일어나는 일

1. `Keeper_identity_tools.tool_result_of_call` 이 응답을 모델 글로 합친다(`lib/keeper/keeper_identity_tools.ml:1062`).
2. 합친 글이 한도를 넘으면 `fit` 이 덩어리로 저장한다. 이때 미리보기는 `String.trim (compose "")` 다(`:947-950`). 성공 응답에서 `compose` 는 항등 함수라 미리보기는 늘 빈 문자열이다. 실패 응답에서는 안내문이 미리보기로 간다.
3. 모델은 마커 한 줄을 본다. 전체 글은 `Tool_blob_store` 에 있고 `keeper_artifact_read` 로만 읽는다(`config/tools/keeper_artifact_read.toml`).
4. 사람이 보는 글은 `Keeper_mcp_view.stored ~marker` 로 만든다(`keeper_identity_tools.ml:1103`, `lib/keeper/keeper_mcp_view.ml:30-31`). 이 함수는 마스크 범위(`spans`)를 전부 버린다.

## 2. 왜 마커의 미리보기에 넣으면 안 되는가

인라인 응답에는 두 글이 섞일 수 있다. 모두에게 공개된 글과 모델에게만 보이는 글(MCP 의 `annotations.audience`)이다.

- 인라인: 모델은 합친 글 전체를 본다. 사람은 `Keeper_mcp_view.observed_text` 가 공개 범위만 남기고 나머지를 `[REDACTED]` 로 바꾼 글을 본다(`keeper_mcp_view.ml:146-193`).
- 저장: `stored ~marker` 가 범위를 버린다. `redact` 는 범위가 없으면 기록된 글을 통째로 돌려준다(`:168`, `None -> whole recorded`). 즉 마커에 적힌 글은 사람에게 그대로 보인다.
- `for_result` 의 주석은 「다른 실행의 글이나 아티팩트 마커에는 색인을 적용하지 않는다」고 못 박는다(`:81-92`). `keeper_identity_tools.ml:1080` 의 주석도 「마커는 안전한 경고만 싣고 인라인 바이트를 싣지 않는다」고 적는다.

그래서 마커에 응답 앞부분을 넣는 고침은 하지 않는다. 12-19 에 로컬에서 그렇게 고쳤다가 이 사실을 보고 되돌렸다.

## 3. 설계

### 3.1 모델이 보는 것

한도를 넘는 성공 응답은 두 부분이 된다.

```text
<응답의 앞부분>
[masc:blob sha256=… bytes=… mime=text/plain preview=""]
```

- 앞부분은 합친 글의 접두사다. UTF-8 문자 경계에서 자른다.
- 마커는 지금과 같다. 응답 글을 싣지 않는다.
- 모델의 블록 목록은 지금처럼 `[Text 위의 글] @ 글자가 아닌 블록` 이다(`keeper_identity_tools.ml:1087-1100`).

### 3.2 사람이 보는 것

`Keeper_mcp_view` 에 함수 하나를 더한다. 입력은 원래 관찰 정보와 앞부분의 길이와 마커다.

- 공개 범위 중 앞부분 안에 시작하는 것만 남기고, 경계를 넘는 것은 경계에서 자른다.
- 마커 한 줄을 공개 글자 범위로 더한다.
- `has_omissions` 는 참이다. 응답의 나머지는 보이지 않는다.
- 글자 종류가 `Structured`·`Resource`·`Resource_link`·`Media` 인 범위는 공개 범위로 세지 않는다. 앞부분에서 잘린 JSON 이나 자원은 온전한 값이 아니다.

그 결과 `redact`(`keeper_mcp_view.ml:169-189`)는 공개 조각은 보여 주고, 그 밖의 자리에는 `[REDACTED]` 를 넣고, 마커를 그대로 싣는다. 경우는 넷이다.

| 앞부분의 모양 | 사람이 보는 것 |
|---|---|
| 전부 공개 | 앞부분 전체, 빈 줄, 마커 |
| 공개 글 사이에 비공개 글 | 공개 조각들 사이에 `[REDACTED]` |
| 앞부분이 비공개 글로 끝남 | 공개 조각, `[REDACTED]`, 마커 |
| 전부 비공개 | `[REDACTED]`, 마커 |

`for_result` 는 기록된 글의 지문을 검사하므로, 새 관찰 정보는 모델에게 준 글의 지문을 들고 있어야 한다.

### 3.3 크기

4,096바이트로 정한다. `Tool_blob_store.preview_max` 와 같은 수라 새 숫자가 없고, 다른 저장 결과가 이미 쓰는 예산과 같다.

재어 보면 사고 난 페이지 XML(204,207바이트)의 처음 2,048바이트는 23줄에 요소 17개, 4,096바이트는 43줄에 요소 30개, 16,384바이트는 204줄에 요소 128개다(12-19 실측). 셋 다 루트 `canvas` 와 첫 `section` 으로 시작한다. 루트와 첫 섹션이 보이는 것만으로 방향이 정해진다. 나머지 섹션의 목록은 `keeper_artifact_read` 의 `contains` 검색이 맡는다.

사용자에게 좋은 쪽을 고른 근거는 둘이다.

- 저장 응답을 한 번 더 읽는 호출은 모델 요청 하나이고, 요청마다 문맥 전체를 다시 보낸다. 그 호출 하나를 피하는 것이 이후 요청마다 4KiB 를 더 싣는 비용보다 크다.
- 16,384바이트는 `keeper_artifact_read` 의 한 쪽과 같다. 예산이 네 배라 쓰지 않는다.

저장 응답 하나가 그 턴의 이후 요청마다 4KiB 를 더 싣는다. 턴이 끝난 뒤 이 글이 낡은 결과를 줄이는 규칙(`lib/keeper/keeper_model_input_demotion.ml`)에 걸리는지는 §4 에서 확인한다.

### 3.4 실패 응답

바꾸지 않는다. 실패 응답의 마커는 지금도 안내문을 미리보기로 싣고 응답 글은 싣지 않는다(`keeper_mcp_view.failure_mask`, `:218`).

### 3.5 미디어·참조가 섞인 응답

같은 길을 쓴다. 지금은 글과 미디어 참조를 묶어 매니페스트로 저장하고 모델에게 매니페스트 마커만 준다(`keeper_identity_tools.ml:1067-1074`). 참조가 하나라도 있으면 응답이 작아도 마커뿐이라, Keeper 는 URL 목록 같은 글을 보려면 먼저 `keeper_artifact_read` 를 불러야 한다.

- Keeper 에게: 그 호출 하나가 없어진다. `download_assets` 처럼 글과 이미지가 함께 오는 응답에서 바로 글을 본다.
- 사람에게: 관찰 화면에 마커 한 줄만 보이던 자리에 응답의 공개된 앞부분이 보인다.

글은 `full_content`(응답 글과 참조 줄)의 접두사다. 참조 줄은 호스트가 쓴 글이라 공개 범위로 세고, 응답 글의 범위는 §3.2 와 같이 자른다.

구현은 두 단계로 나눈다. 글만 있는 응답이 먼저다.

### 3.6 같은 호출의 반복

이 RFC 는 43번의 반복을 다루지 않는다. masc 는 반복 횟수로 턴을 멈추지 않는다(헌법 `magic_number`).

RFC-0510 은 병합돼 있다. 문서는 #49591(2026-11-07), 첫 구현은 #55390(2026-11-28)이다. 도구 파일에 `same_turn_result_stub = true` 를 적은 도구에서, 같은 턴 안에서 글이 같은 결과를 `[masc:same-result first_tool_use_id=… bytes=… sha256=…]` 한 줄로 바꾼다(`lib/keeper/keeper_same_turn_result_stub.ml`, `keeper_turn_driver_try_provider.ml:2116-2141`). 지금 켜진 도구는 `masc_board_post_get` 하나다.

사고에는 닿지 않는다. 이유는 둘이다.

- 붙은 서비스 도구는 도구 파일이 없어서 선언할 자리가 없다(`keeper_tool_descriptor.ml:2752-2759`).
- 최소 크기가 2,048바이트인데(`aged_result_min_bytes`, `keeper_turn_driver_try_provider.ml:924`), 반복된 결과는 497바이트였다.

RFC-0510 의 목적은 요청 크기이고 「반복을 끊거나 Keeper 에게 말을 얹지 않는다」고 적고 있다. 붙은 서비스 도구에 이걸 켤지는 별도 결정이다.

## 4. 확인

- 모델 글: 한도를 넘는 성공 응답이 `앞부분 ^ "\n" ^ 마커` 이다. 앞부분은 4,096바이트를 넘지 않고 UTF-8 문자 경계에서 끝난다(`test/test_keeper_identity_tools.ml`).
- 가림: §3.2 표의 네 경우를 `Keeper_mcp_view.observed_text` 로 확인한다. 비공개 글과 생략된 조각이 사람이 보는 글에 없다(`test/test_keeper_identity_tools.ml`, `test/test_keeper_tool_result_source.ml`).
- 카드: 앞부분에 잘린 `structuredContent` 가 있어도 `has_shared_output` 가 거짓이다(`test/test_keeper_identity_gate.ml`).
- 지문: 모델에게 준 글과 관찰 정보의 지문이 같다. 다른 글에 같은 관찰 정보를 쓰면 `None` 이다.
- 미디어가 섞인 응답: 모델이 매니페스트 마커 앞에 글의 앞부분을 보고, 참조 줄은 사람에게 보인다.
- 끝난 턴: 낡은 결과를 줄이는 규칙이 이 글을 마커로 줄이는지 재고 적는다.
- 실패 응답: 지금 시험(`test_tool_error_does_not_authorize_retry`)이 그대로 통과한다.

## 5. 하지 않는 것

| 하지 않는 것 | 이유 |
|---|---|
| 마커의 미리보기에 응답 글 넣기 | 마커는 사람에게 가림 없이 보인다(§2) |
| 꼬리 부분도 주기 | 관찰 정보가 두 조각으로 나뉜다. 필요해지면 더한다 |
| 인라인 한도 올리기 | 204,207바이트는 올려도 넘는다. 한도는 전송 예산이다 |
| 반복 횟수로 턴 멈추기 | 헌법 `magic_number` |
| 붙은 서비스 도구에 같은 턴 포인터 켜기 | 선언할 자리와 최소 크기를 바꿔야 한다. 별도 결정이다(§3.6) |
| 다른 도구의 저장 결과 바꾸기 | 그 마커는 이미 미리보기를 싣는다. 가림이 없는 도구다 |

## 6. 정해진 것과 남는 것

정해진 것 (사용자, 2026-12-19)

1. 앞부분은 4,096바이트다. 사용자가 「사용자에게 좋은 쪽」으로 판단을 맡겼고 §3.3 의 근거로 정했다.
2. 미디어·참조가 섞인 응답에도 앞부분을 준다. 사용자가 「사람에게 유용한가, Keeper 에게도 유용한가」를 물었고 둘 다 그렇다(§3.5).
3. `keeper_artifact_read` 설명의 「이 도구가 읽는 유일한 길이다」는 「전체를 읽는 유일한 길」로 고친다.

남는 것

- 붙은 서비스 도구에 같은 턴 포인터(RFC-0510)를 켤 것인가. 이 RFC 의 범위 밖이다(§3.6).
- 끝난 턴에 이 글이 낡은 결과 규칙에 걸리는지는 구현할 때 재고 §4 에 적는다.

## 7. 출처

확인 시각은 2026-12-19 이다.

- 서버 로그 `~/me/.masc/logs/masc-start-20261218T103333Z.log`: `kidsnote-vincent-agent-leader` 의 `figma_get_metadata` 호출 기록.
- raw-traces `~/me/.masc/keepers/kidsnote-vincent-agent-leader/raw-traces/turn-1797591441889-33b8-000167.jsonl`: 도구 호출 88(`figma_get_metadata` 83, `keeper_artifact_read` 5), `run_finished` 의 오류 문장.
- `lib/keeper/keeper_mcp_view.ml`, `lib/keeper/keeper_identity_tools.ml`, `lib/tool_blob_store/tool_blob_store.ml`, `config/tools/keeper_artifact_read.toml`.
- RFC-0510 `docs/rfc/RFC-0510-a-repeated-tool-result-in-one-turn-is-sent-as-a-pointer-to-the-first.md`, `lib/keeper/keeper_same_turn_result_stub.ml`, `config/tools/masc_board_post_get.toml:36`, GitHub #49591·#55390.
