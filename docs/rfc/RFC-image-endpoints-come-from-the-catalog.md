---
rfc: "image-endpoints-come-from-the-catalog"
title: "이미지 생성 endpoint 는 카탈로그가 정한다 (xAI Grok Imagine 추가)"
status: Accepted
created: 2026-11-30
updated: 2026-12-21
author: claude
supersedes: []
superseded_by: null
related: []
implementation_prs: []
---

# RFC image-endpoints-come-from-the-catalog: 이미지 생성 endpoint 는 카탈로그가 정한다

- 상태: Accepted(2026-12-21). §9 의 운영자 결정이 모두 정해졌다. §1 은 관측과 읽은 코드, §4 가 설계, §7 이 검증이다.
- 코드 기준: main `32f292902db6c` (2026-11-30). §1.4 는 main `77b6ae629cd` (2026-12-21) 기준이다.
- 경위: 운영자가 xAI 키를 받아 `grok-4.7`·`grok-4.3` 을 runtime 으로 더했다(2026-11-30). Grok 으로 이미지를 만들 길이 MASC 에 없다는 것이 확인됐고, 운영자가 「RFC 부터」를 골랐다.

## 0. 요약

`keeper_generate_image` 는 텍스트 runtime 의 자격 증명으로 같은 회사의 이미지 endpoint 를 부른다(이하 sibling). 어느 회사에 어떤 이미지 endpoint 가 있는지는 지금 **코드 안 host 문자열**이 정한다. `openrouter.ai`, `api.openai.com`, `api.z.ai`·`open.bigmodel.cn` 세 갈래이고, 모델 id 도 코드에 박혀 있다.

- 새 회사(xAI)를 붙이려면 갈래를 하나 더 써야 한다. 저장소 규칙이 거절하는 문자열 분류기 보강이다.
- 같은 사실(어느 회사의 이미지 모델이 무엇인가)이 코드와 카탈로그 두 곳에 있다. 11-30 에는 둘이 어긋났고(`gpt-image-1` 대 `gpt-image-2`), 그 뒤 손으로 맞췄다(§1.4). 최신 `gpt-image-2.6-*` 는 카탈로그에 있지만 코드가 부르지 않는다.

이 RFC 는 두 가지를 한다.

1. sibling 을 카탈로그 데이터에서 찾는다. 카탈로그에서 같은 HTTPS origin 을 가진 이미지 provider 행(`task = "image_generation"` 모델을 가진 행)을 찾고, 요청에 쓸 base URL 과 경로의 조합을 확인한다. 코드에서 host 문자열과 모델 id 가 빠진다.
2. xAI 이미지 API 용 요청 형식 `Xai_images_v1` 을 더하고, 카탈로그에 `xai-image` provider 와 Grok Imagine 모델 행을 더한다.

## 1. 배경 (관측)

### 1.1 관측

- 2026-11-30, 운영 서버. `[providers.xai]`(endpoint `https://api.x.ai/v1`) 아래 `grok-4.7`·`grok-4.3` binding 을 더했다. 두 runtime 모두 `vision_input: true` 로 투영된다(`/api/v1/runtime/resolved`).
- 같은 날 셸에서 xAI chat-completions 를 직접 두 번 불렀다. 각 요청에 무작위 숫자·도형·색 PNG(base64 data URL)와 함수 도구 하나를 실었다.
  - `grok-4.7`: `finish_reason=tool_calls`, 인자가 정답과 같다(숫자·도형·색). 1.8초, `cost_in_usd_ticks=20180000`.
  - `grok-4.3`(`reasoning_effort=low`): 같은 결과. 2.3초, `cost_in_usd_ticks=12906000`.
- 텍스트·도구·이미지 읽기는 된다. 이미지 생성은 `keeper_generate_image` 가 고를 후보에 xAI 가 없다.

### 1.2 읽은 코드

| 축 | 좌표 (main `32f292902db6c`) | 하는 일 |
|---|---|---|
| sibling 유도 | `lib/runtime/runtime_agent.ml:1016` `derived_sibling_image_targets_of_runtime` | Agent Core runtime 마다 sibling 을 만든다. `Gemini`·`Glm` 은 `Provider_kind` 로 갈리고, `OpenAI_compat` 은 endpoint host 문자열로 갈린다: `:1061` `openrouter.ai`, `:1070` `api.openai.com`, `:1080` `api.z.ai`·`open.bigmodel.cn`. 모델 id(`gpt-image-1`, `glm-image`, `google/gemini-2.5-flash-image`, `gemini-2.5-flash-image`, `imagen-3.0-generate-002`)와 `request_path` 가 코드 리터럴이다. |
| 직접 후보 | `lib/runtime/runtime_agent.ml:998` `direct_image_target_of_runtime` | binding 의 투영된 `image_output` 이 `Endpoint_images_api` 면 그 binding 이 후보다. |
| 후보 순서 | `lib/runtime/runtime_agent.ml:1110` `image_generator_candidates_of` | active direct → `[runtime.media] image_generator` → 건강한 direct(HTTP 먼저) → active sibling → 건강한 sibling → 쉬는 direct → 쉬는 sibling. 이름(label)으로 중복을 뺀다. |
| sibling 실행 | `lib/keeper/keeper_generate_image.ml:103`, `:530` | 원래 runtime 의 설정을 복사하고 `model_id`·`provider_id`·`request_path` 만 바꾼다. **base URL 은 원래 runtime 의 것**이다. |
| 요청 형식 | `packages/agent_core/lib/llm_provider/image_gen.ml:56`, `:126`, `:230`, `:410` | dialect 셋(`Openai_images_v1`, `Zai_images_v4`, `Gemini_imagen_predict`)마다 지원하지 않는 옵션, 기본 경로, 요청 본문, 응답 해석이 다르다. `Openai_images_v1` 은 `n`·`size`·`quality`·`output_format` 을 보내고 `aspect_ratio`·`negative_prompt` 는 지원하지 않는다고 보고한다. `response_format` 은 보내지 않는다. |
| 어휘 | `packages/agent_core/lib/llm_provider/capability_vocab.ml:929-960` | dialect 와 `image_output` 계약의 문자열 표. 카탈로그 `image_output = "<값>"` 이 이 표로 읽힌다. |
| 카탈로그 | `packages/agent_core/models.toml:2746-2810`(모델 행), `:3290-3325`(이미지 provider 행), `:3406`(`xai`) | `openai-image`(기본 `gpt-image-2`), `zai-image`(`glm-image`), `gemini-image`(`gemini-3.1-flash-image`), `openrouter-image`(`google/gemini-2.5-flash-image`). 이미지 provider 행마다 `base_url`·`request_path`·`default_model` 이 있다. xAI 이미지 행은 없다. |
| 카탈로그 읽기 | `packages/agent_core/lib/llm_provider/provider_catalog.mli:43` `entries`, `model_catalog.mli:202` `lookup_for_provider`, `:50-57` | provider 행(`base_url`·`request_path`·`default_model`)과 모델 행(`task`·`image_output`)을 읽는 함수가 이미 있다. 같은 `model_id` 가 provider 여럿에 있어도 된다(`deepseek-v4-pro` 는 넷). `open.bigmodel.cn` 은 provider 행이 없고 `models.toml:2003` 주석에만 나온다. |
| 창 검사 | `lib/runtime/runtime_config_validation.ml:180` `validate_runtime_max_context` | 모든 binding 은 context window 를 가져야 load 된다. 이미지 모델을 binding 으로 직접 걸면 지어낸 창이 필요하다. |
| 시험 | `test/test_vision_attachments_overhaul.ml:130-134`, `:459-469`, `:1092-1104` | 직접 binding 예는 `gpt-image-1` 에 `max-context = 32000` 을 적는다. sibling 시험은 OpenAI·Gemini 자격 증명에서 `gpt-image-1` 이 나오는지, `api.z.ai` 에서 `glm-image` 가 나오는지, `my-openai-proxy.internal`·`xyz.ai` 가 sibling 을 만들지 않는지 본다. |

읽지 않은 것: Vertex Gemini 자격 증명 경로(`:1027`)의 sibling 이 실제로 부르는 URL, `glm-coding` endpoint(`/api/coding/paas/v4`)를 base 로 쓴 Z.AI sibling 의 실제 응답, `open.bigmodel.cn` 의 `glm-image` 응답. `open.bigmodel.cn` 갈래는 시험도 없다.

### 1.3 xAI 이미지 API (docs.x.ai, 2026-11-30 읽음)

| 항목 | 내용 | 출처 |
|---|---|---|
| 경로 | `POST https://api.x.ai/v1/images/generations`. 편집은 `POST /v1/images/edits`(JSON 본문) | `/developers/rest-api-reference/inference/images` |
| 요청 필드 | `model`, `prompt`, `n`(1–10, 기본 1), `response_format`(`url` 기본, `b64_json`), `aspect_ratio`(`1:1`…`auto`), `resolution`(`1k`·`2k`), `quality`(`low`·`medium`·`auto`, `grok-imagine-image-2.0` 만), `user`, `deferred`, `storage_options` | 같은 페이지, `/developers/model-capabilities/images/generation` |
| 없는 필드 | `size`, `style`, `output_format` 은 문서에 없다. 보냈을 때 400 인지 무시인지는 문서에 없다 | 같은 페이지 |
| 응답 | `data[].url` 또는 `data[].b64_json`(data URI 접두어 없음), `data[].mime_type`, `usage.cost_in_usd_ticks`. URL 은 임시 | 같은 페이지 |
| 모델·값 | `grok-imagine-image` 출력은 장당 $0.02다. `grok-imagine-image-2.0` 출력은 해상도와 품질에 따라 장당 $0.04–$0.08이다. 1K·Low는 $0.04, 1K·Medium은 $0.06이다. | [공식 요금표](https://docs.x.ai/developers/pricing#image--video-api) |

### 1.4 다시 본 코드와 관측 (2026-12-21)

- 운영자가 OpenAI API 키(anyang.sleepers)를 runtime 으로 붙였다. 그 키의 `/v1/models` 에 `gpt-image-2.6-sunburst`·`gpt-image-2.6-flare`(2026-10-28 생성)가 있다. OpenAI 문서는 2.6 을 최신 이미지 모델로 적는다. sunburst 는 세밀한 작업용, flare 는 빠른 반복용이다([모델 목록](https://developers.openai.com/api/docs/models)).
- 카탈로그(`packages/agent_core/models.toml:2336-2390`)에는 2.6 두 모델 행이 이미 있다. `openai-image` provider 의 `default_model` 은 `gpt-image-2` 다(`:2900-2906`).
- 코드의 리터럴은 그 사이 손으로 두 번 바뀌었다. 지금 `lib/runtime/runtime_agent.ml:1015-1094` 에 `gemini-3.1-flash-image`, `imagen-4.0-generate-001`, `glm-image`(두 번), `google/gemini-3.1-flash-image`, `gpt-image-2` 가 있다. 같은 사실을 두 곳에서 손으로 맞추는 일이 이어진다. 최신 모델을 고르려면 masc 를 다시 릴리스해야 한다.
- 경로 결함(코드를 읽고 찾음, 측정 안 함). sibling 은 원래 runtime 의 base URL 을 쓰고 요청 경로만 `/images/generations` 로 바꾼다(`lib/keeper/keeper_generate_image.ml:103`). 운영 설정의 OpenAI endpoint 는 `https://api.openai.com` 이라 base 에 경로가 없다. 그래서 OpenAI sibling 요청은 `https://api.openai.com/images/generations` 로 가고 `/v1` 이 빠진다.
- Gemini 는 sibling 이 둘이다. in-turn `gemini-3.1-flash-image` 와 predict `imagen-4.0-generate-001` 이다. 카탈로그에서 imagen 모델 행은 `gemini-image` provider 아래에 있고, 그 provider 의 `default_model` 은 flash-image 다.

## 2. 문제

1. **문자열 분류기.** sibling 이 있는 회사 목록이 코드의 host 리터럴이다. 새 회사마다 갈래가 늘고, 갈래마다 모델 id 가 코드에 박힌다.
2. **같은 사실이 두 곳에 있다.** 어느 회사의 이미지 모델이 무엇인지 코드와 카탈로그가 따로 적는다. 11-30 에는 OpenAI 가 갈렸고, 지금은 최신 모델을 고르려면 코드를 고쳐야 한다(§1.4).
3. **xAI 는 어느 dialect 에도 맞지 않는다.** `Openai_images_v1` 을 쓰면 문서에 없는 `size`·`output_format` 을 보내고, xAI 가 받는 `aspect_ratio` 는 지원하지 않는다고 보고한다. 기본 응답이 `url` 이라 임시 URL 을 한 번 더 받아야 한다.
4. **직접 binding 은 답이 아니다.** 이미지 모델에는 context window 가 없는데 binding 은 창을 요구한다. 숫자를 지어내야 한다.

## 3. 목표와 비목표

목표

- sibling 은 카탈로그 데이터에서 나온다. `runtime_agent.ml` 에서 host 리터럴과 모델 id 리터럴이 빠진다.
- xAI 자격 증명이 있는 runtime 이 있으면 `keeper_generate_image` 가 Grok Imagine 을 후보로 고른다.
- 기존 세 회사의 sibling 은 §9 에서 정한 대로만 바뀐다.

비목표

- 영상 생성, 음성 합성, 이미지 편집(`/v1/images/edits`).
- 이미지 모델 binding 의 창 요구를 푸는 일(§6.2).
- `Gemini`·`Glm` 의 `Provider_kind` 갈래 정리(§9 결정 3 에서 범위를 정한다).

## 4. 설계

### D1. sibling 후보는 같은 HTTPS origin 의 이미지 provider 행이다

`derived_sibling_image_targets_of_runtime` 전체를 카탈로그 조회 하나로 바꾼다. `OpenAI_compat` 갈래만이 아니라 `Gemini`·`Glm` 갈래도 같다(§9 결정 3). 함수에 `Provider_kind` 별 갈래와 모델 리터럴이 남지 않는다.

```
sibling_targets(rt):
  rt 가 원격 Agent Core 이고 자격 증명이 있을 때만
  origin = normalized_https_origin(rt 의 base_url)
  for row in 카탈로그 [[providers]] (선언 순서):
    row 의 base_url 에서 얻은 HTTPS origin = origin 이고
    row 아래에 task = image_generation 인 모델이 있으면
      model   = row.default_model (그 모델 행이 task = image_generation 이어야 한다)
      target  = row 모델 행의 image_output 에 따라
                Endpoint_images_api d  → 현재 base 경로에 맞는 요청 경로가 있을 때만
                                           Derived_sibling_images_endpoint { dialect = d; request_path }
                                           (아래의 경로 규칙 적용)
                In_turn_* c            → Derived_sibling_in_turn { contract = c }
      label   = rt.provider.id ^ "." ^ model
```

- 행은 runtime 의 wire kind 로 닿을 수 있어야 한다. 행의 `kind` 나 `identity_kinds` 에 그 kind 가 있어야 한다. sibling 요청은 원래 runtime 의 kind 와 인증 헤더를 그대로 쓰기 때문이다. 같은 `api.z.ai` 의 Anthropic wire endpoint(`/api/anthropic`)나 Gemini host 의 OpenAI 호환 endpoint(`/v1beta/openai`)는 이 조건으로 빠진다. Z.AI 이미지 행 둘은 `identity_kinds = ["glm", "openai_compat"]` 를 선언한다. 지금 운영의 `glm-coding` 이 OpenAI 호환 wire 로 Z.AI 이미지를 부르기 때문이다.
- Codex·ACP in-turn 계약(`In_turn_codex_item`, `In_turn_acp_chunk`)은 그 host 안의 기능이라 HTTP sibling 이 되지 않는다.
- HTTPS origin 은 scheme, 정규화한 host, 유효 포트로 비교한다. 이 비교는 카탈로그 후보를 찾는다. 자격 증명은 원래 runtime 의 설정에 묶고, 카탈로그 행의 base URL 로 옮기지 않는다.
- 요청 경로 규칙은 둘이다. runtime base 에 경로가 있으면 카탈로그 행의 `request_path` 를 그대로 쓴다. runtime base 에 경로가 없으면 카탈로그 행 base 의 경로와 `request_path` 를 합친다. 원래 runtime base URL 에 이 경로를 한 번 붙인다. 이 규칙이 §1.4 의 `/v1` 누락을 고친다.
- Z.AI coding endpoint(`/api/coding/paas/v4`)는 경로가 있으므로 `/images/generations` 를 붙인다. 지금 코드가 만드는 URL 과 같다. 별도 매핑 칸은 두지 않는다.
- in-turn 계약(`In_turn_*`)의 sibling 은 요청 경로를 바꾸지 않는다. 지금과 같다.

| runtime base URL | 요청 경로 | 최종 URL 의 경로 |
|---|---|---|
| `https://api.openai.com/v1` | `/images/generations` | `/v1/images/generations` |
| `https://api.openai.com` | `/v1/images/generations` | `/v1/images/generations` |
| `https://api.x.ai/v1` | `/images/generations` | `/v1/images/generations` |
| `https://api.x.ai` | `/v1/images/generations` | `/v1/images/generations` |
| `https://api.z.ai/api/paas/v4` | `/images/generations` | `/api/paas/v4/images/generations` |
| `https://api.z.ai/api/coding/paas/v4` | `/images/generations` | `/api/coding/paas/v4/images/generations` |

- 모델은 provider 행의 `default_model` 하나다. 행마다 sibling 하나가 된다. Gemini 의 두 sibling 은 행 둘로 지킨다(D3 `gemini-imagen`).
- Vertex 로 붙인 Gemini runtime 은 base URL 이 지역마다 다르다. 같은 origin 의 카탈로그 행이 없으니 sibling 이 생기지 않는다. 그런 운영자는 이미지 모델 runtime 을 직접 선언하고 `[runtime.media] image_generator` 로 고른다. 2026-12-21 운영 설정에 Vertex runtime 은 없다.
- `default_model` 행이 `task = image_generation` 이 아니거나 `image_output` 이 없으면 그 행은 sibling 을 만들지 않는다. 조용히 다른 값으로 채우지 않는다.
- host 가 같은 이미지 provider 행이 둘 이상이면 선언 순서대로 모두 후보가 된다. 지금 카탈로그에는 host 마다 하나다.
- `api.openai.com` 아래의 `openai-speech` 처럼 이미지 모델이 없는 행은 조건에서 빠진다.

### D2. 요청 형식 `Xai_images_v1`

`images_api_dialect` 에 생성자 하나를 더한다. 문자열 표기는 `xai_images_v1` 이다.

| 단계 | 내용 |
|---|---|
| 기본 경로 | base 가 `/v1` 로 끝나면 `/images/generations`, 아니면 `/v1/images/generations`(OpenAI 와 같다) |
| 본문 | `model`, `prompt`, `n`(있을 때), `aspect_ratio`(있을 때), `response_format = "b64_json"` |
| 지원하지 않음 | `size`, `quality`, `output_format` 는 보내지 않고 `ignored_options` 로 돌려준다. `negative_prompt` 는 `openai_images_v1`·`zai_images_v4` 처럼 거절한다 |
| 응답 | `parse_openai_or_zai_data` 를 그대로 쓴다. `b64_json` 과 `mime_type` 을 읽는다 |

- `response_format` 을 `b64_json` 으로 고정하는 이유: 기본값 `url` 은 임시 URL 이라 한 번 더 내려받아야 하고, 그 사이에 만료될 수 있다.
- `quality` 는 보내지 않는다. API 기본값 `auto` 가 답한다.
  - `grok-imagine-image-2.0` 만 `low`, `medium`, `auto` 를 받는다. [공식 이미지 생성 문서](https://docs.grok.com/developers/model-capabilities/images/generation#quality)
  - 도구는 공급자 공통 인자로 `high` 도 안내한다. 받지 않는 값은 400 이고, `keeper_generate_image` 는 400 에서 다음 후보로 넘어가지 않고 멈춘다.
  - 처음 결정은 "카탈로그 모델 행이 선언한 품질 값만 보낸다"였다. 카탈로그에는 품질 값을 적는 칸이 없고, 그 칸을 만들려면 `Capabilities` 까지 바꿔야 한다. 그래서 2단계 PR(2026-12-21)은 품질을 보내지 않는다. 품질 조절이 필요해지면 그 칸을 먼저 만든다.
- xAI 문서는 2026-12 에 `docs.grok.com` 으로 옮겼고, 예시 주소도 `api.grok.com` 이다. `api.x.ai` 도 같은 키로 같은 모델 목록을 돌려준다(2026-12-21 `/v1/models` 확인). 운영 `[providers.xai]` 와 카탈로그 `xai` 행이 `api.x.ai` 라서 `xai-image` 행도 `api.x.ai` 에 둔다. `api.grok.com` 을 endpoint 로 쓰는 runtime 은 이 sibling 을 얻지 못한다.
- `n` 의 1–10 범위는 xAI 가 정한 한도다. 넘으면 API 가 거절하고, 그 오류를 그대로 보여 준다.
- `resolution` 은 `keeper_generate_image` 에 맞는 인자가 없어 보내지 않는다. API 기본값을 쓴다.

새 생성자는 아래 파일에 하나씩 더 적어야 한다: `capability_vocab.ml`(문자열 표 둘과 `to_string`), `capability_profile.ml`·`capabilities.mli`(타입 재선언), `provider_config.ml:167` `unsupported_image_generation_options`, `image_gen.ml` 의 네 함수. 타입 재선언과 `match` 는 빠지면 컴파일이 실패한다. 문자열 표 둘(`capability_vocab.ml:929`, `:950`)은 컴파일러가 못 잡는다. 그 표의 왕복 시험(`packages/agent_core/test/test_bidirectional_multimodal.ml:70-78`)도 생성자를 손으로 적은 목록이라, 새 생성자를 그 목록에 같이 넣는다.

### D3. 카탈로그 행

```toml
[[providers]]
id = "xai-image"
kind = "openai_compat"
base_url = "https://api.x.ai/v1"
request_path = "/images/generations"
auth = "api-key"
capabilities_base = "openai_chat_extended"
default_model = "grok-imagine-image-2.0"

[[models]]
model_id = "grok-imagine-image-2.0"
provider_name = "xai-image"
task = "image_generation"
image_output = "xai_images_v1"

[[models]]
model_id = "grok-imagine-image"
provider_name = "xai-image"
task = "image_generation"
image_output = "xai_images_v1"
```

`open.bigmodel.cn` 갈래를 지키려면 행이 하나 더 있어야 한다. 지금 코드가 그 host 에 `glm-image` 를 부르므로, 같은 모델을 그 host 아래에 적는다.

```toml
[[providers]]
id = "zai-image-cn"
kind = "glm"
base_url = "https://open.bigmodel.cn/api/paas/v4"
request_path = "/images/generations"
auth = "api-key"
capabilities_base = "glm"
default_model = "glm-image"

[[models]]
model_id = "glm-image"
provider_name = "zai-image-cn"
task = "image_generation"
image_output = "zai_images_v4"
```

Gemini 의 imagen sibling 을 지키는 행이다. 같은 base 의 provider 행을 하나 더 두고 imagen 모델 행을 그 아래로 옮긴다.

```toml
[[providers]]
id = "gemini-imagen"
kind = "gemini"
base_url = "https://generativelanguage.googleapis.com/v1beta"
request_path = ""
auth = "api-key"
capabilities_base = "gemini"
default_model = "imagen-4.0-generate-001"
```

OpenAI 이미지 기본 모델은 최신으로 바꾼다(§9 결정 2).

```toml
[[providers]]
id = "openai-image"
default_model = "gpt-image-2.6-sunburst"
```

운영 runtime.toml 은 바꾸지 않는다. `[providers.xai]` 가 있으면 D1 이 sibling 을 찾는다.

## 5. 바뀌는 것과 그대로인 것

| 대상 | 전 | 후 |
|---|---|---|
| xAI 자격 증명이 있는 runtime | 이미지 sibling 없음 | `xai-image` sibling 하나 |
| OpenAI | `gpt-image-2` (코드), endpoint 에 경로가 없으면 `/v1` 이 빠진 URL | 카탈로그 `default_model` `gpt-image-2.6-sunburst`, `/v1/images/generations`(§9 결정 2) |
| OpenRouter | `google/gemini-2.5-flash-image` in-turn | 같다(카탈로그 값과 같다) |
| Z.AI(`api.z.ai`) | `glm-image`, `Zai_images_v4` | 같다 |
| Z.AI(`open.bigmodel.cn`) | `glm-image`, `Zai_images_v4` (코드) | D3 의 `zai-image-cn` 행으로 같다 |
| Gemini(`generativelanguage.googleapis.com`) | `gemini-3.1-flash-image` in-turn, `imagen-4.0-generate-001` predict (코드) | 같다. `gemini-image`·`gemini-imagen` 두 행에서 나온다 |
| Glm `Provider_kind`(`api.z.ai`) | `glm-image` (코드) | 같다. `zai-image` 행에서 나온다 |
| Vertex 로 붙인 Gemini | Gemini sibling 둘(코드, 실제 응답은 확인 안 함) | sibling 없음. 이미지 runtime 을 직접 선언한다 |
| host 가 다른 프록시(`my-openai-proxy.internal`) | sibling 없음 | 같다 |
| 카탈로그와 host만 같고 scheme 또는 포트가 다른 endpoint | host로 sibling 후보 선택 | catalog와 HTTPS origin이 같을 때만 후보로 제공(§9 결정 4) |
| 별도 지역 endpoint(`us.api.x.ai`) | xAI sibling 없음 | 해당 origin을 선언한 카탈로그 행이 있어야 제공 |
| sibling 요청의 base URL | 원래 runtime 의 base URL | 같다 |

## 6. 고려한 대안

1. **`api.x.ai` 갈래를 하나 더 쓴다.** 가장 작다. 저장소 규칙의 문자열 분류기 보강이라 거절했다. 코드와 카탈로그의 어긋남도 그대로다.
2. **이미지 모델을 runtime binding 으로 직접 건다.** 문자열은 늘지 않지만 binding 마다 지어낸 context window 가 필요하다(§1.2 창 검사). 이미지 task 모델을 창 검사에서 빼는 일은 따로 다룰 수 있다. 이 RFC 범위 밖이다.
3. **runtime.toml provider 마다 이미지 endpoint 를 운영자가 적는다.** 자동 유도가 사라져서, 지금 sibling 을 쓰는 운영자가 설정을 더 해야 한다. 카탈로그 유도 위에 덮어쓰기로 나중에 더할 수 있다.
4. **구독으로 로그인한 Grok Build 를 ACP host 로 붙인다.** Grok Build(`grok`)는 `grok agent stdio` 로 ACP 에이전트가 되고, `/imagine`·`/imagine-video` 가 있다(docs.x.ai `build/cli/reference`, `build/modes-and-commands`, 2026-11-30 읽음). 구독 계정으로 로그인하면 Grok 과 Cursor 가 함께 쓰는 주간 사용량에서 빠지고, 장당 API 요금이 없다(`x-subscription/usage-limits`). 이 RFC 를 대신하지 않는다. API 키 경로와 별개인 runtime 이고, 새 ACP driver 가 필요하다. driver 는 #55770 에서 다룬다.

   2026-11-30 에 구독 계정으로 로그인한 grok 1.0.92 를 ACP 로 직접 불러 쟀다.
   - `/imagine` 한 턴은 28.4초 걸렸고 모델 호출이 세 번이었다. 모델은 번들 skill `imagine/SKILL.md` 를 읽은 뒤 Grok 의 `image_gen` 도구를 {prompt, aspect_ratio "1:1", filename} 으로 불렀다.
   - 그림은 ACP 로 오지 않는다. `image_gen` 이 1024×1024 JPEG(126 KB)를 `$GROK_HOME/sessions/<url-encoded cwd>/<session id>/images/<filename>` 에 저장한다.
   - tool_call_update 의 `rawOutput` 은 `{type: "ImageGen", path, filename, session_folder: "images"}` 이다. `content` 는 같은 경로와 "Do not re-display it" 문구가 든 텍스트다. ACP image 블록은 없다.
   - 그래서 MASC 가 그림을 쓰려면 host 가 알려 준 경로의 파일을 읽어 가져와야 한다. 그 경로가 그 세션의 `images/` 안에 있는지 확인하는 일도 필요하다. #55770 위의 후속 PR 이 이 일을 한다.
   - 같은 날 텍스트 턴은 4.3초, PNG 읽기는 정답 그대로 2.8초였다. 구독으로 쓸 수 있는 모델은 `grok-4.7`, `grok-4.7-build-fast`, `grok-4.6`, `grok-4.5` 였다.
   - 이 경로의 비용은 장당 API 요금이 아니다. 구독의 주간 사용량에서 빠진다. 턴의 `_meta.usage.costUsdTicks` 가 무엇을 세는지는 확인하지 못했다.

   그래서 두 경로는 서로를 대신하지 않는다. API 키 runtime 은 이 RFC 의 `xai-image` sibling 으로 그림을 만든다. 구독 runtime 은 Grok Build host 안의 `image_gen` 으로 그림을 만든다.

## 7. 검증

- 기존 시험 `test/test_vision_attachments_overhaul.ml` 의 sibling 사례(`:459-469`, `:1092-1104`)가 그대로 통과한다. OpenAI 모델 이름은 §9 결정 2 에 따라 기대값을 바꾼다.
- 새 사례: 같은 host 에서 HTTP 또는 별도 비기본 포트를 쓰는 runtime 은 HTTPS 카탈로그 후보로 연결하지 않는다. 기본 `443` 을 명시한 HTTPS 주소는 같은 origin 이다.
- D1 표의 각 base URL로 endpoint 후보를 만들고, 직렬화한 최종 URL 경로가 표와 일치하는지 확인한다.
- 새 사례: `[providers.xai]` endpoint `https://api.x.ai/v1` 에 자격 증명이 있으면 `xai.<default_model>` sibling 이 `Xai_images_v1` 로 나온다. endpoint 가 `https://api.x.ai.example` 이면 나오지 않는다.
- 새 사례: OpenAI 호환 runtime 의 endpoint 가 `https://open.bigmodel.cn/api/paas/v4` 면 `glm-image` sibling 이 `Zai_images_v4` 로 나온다. 지금 시험이 없는 갈래라 PR 1 이 옮기기 전에 먼저 넣는다.
- 새 사례: `Xai_images_v1` 본문에 `response_format = "b64_json"` 이 있고 `size`·`output_format` 이 없으며, 두 값이 `ignored_options` 로 돌아온다. 2.0 요청에는 `quality=low` 를 싣고, `high` 와 1.0 요청의 명시적인 `quality` 는 무시한 옵션으로 기록한다.
- 실측: 병합·배포 뒤 Keeper 하나가 `keeper_generate_image` 로 Grok Imagine 이미지 한 장을 만들고 응답의 `usage.cost_in_usd_ticks` 로 실제 비용을 확인한다. 결과 파일과 서버 로그를 PR 본문에 붙인다.

## 8. PR 계획

Native stack 둘.

1. sibling 을 카탈로그에서 찾는다(D1). 모든 `Provider_kind` 가 같은 조회를 쓴다. `zai-image-cn`·`gemini-imagen` 행, `openai-image` 기본값 변경, 경로 규칙과 그 시험이 같이 들어간다.
2. `Xai_images_v1` 과 `xai-image` 카탈로그 행(D2·D3), 문서, changelog. 1 과 따로 간다.

## 9. 운영자 결정

- 결정 1(2026-11-30 정함). xAI 기본 이미지 모델은 `grok-imagine-image-2.0` 이다. 공식 문서의 권장 모델이며 `quality` 를 받는다. 1K·Low 출력은 장당 $0.04다. `grok-imagine-image`(장당 $0.02)는 카탈로그 행으로만 둔다.
- 결정 2(2026-12-21 정함). OpenAI sibling 은 카탈로그 기본값을 따르고, 기본값은 최신 `gpt-image-2.6-sunburst` 다. 운영자 말: 「최신모델이 중요」.
- 결정 3(2026-12-21 정함). `Gemini`·`Glm` 갈래도 PR 1 에서 카탈로그로 옮긴다. 운영자 말: 「코드에 박아 둔 모델은 고치자」.
- 결정 4(2026-12-21 정함). 같은 HTTPS origin 규칙을 쓴다. 2026-12-21 운영 설정의 이미지 관련 endpoint(OpenAI·OpenRouter·Z.AI coding·Gemini·xAI)는 모두 기본 포트의 HTTPS 다.
