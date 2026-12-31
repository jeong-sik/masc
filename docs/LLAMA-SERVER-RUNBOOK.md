# llama-server 로컬 모델 Runbook — KV 재사용 극대화

로컬 모델 실측을 운영 절차로 옮긴 문서다. 대상은 llama.cpp `llama-server`로 띄운 로컬 모델이 keeper에게 답하는 배포이며, 목표는 멀티턴 keeper의 턴당 prefill 비용을 "새 입력 분량"으로 유지하는 것이다.

검증 기준 빌드: llama.cpp **b10180 (11b068d06)**, 모델 Qwen3.8-27B UD-Q4_K_XL. 다른 빌드에서는 `llama-server --help`로 플래그 존재를 재확인한다 (`--reasoning-preserve`, `--ctx-checkpoints`는 2026년 추가분).

## 1. 기동

```sh
llama-server \
  -m <gguf-path> \
  --alias <model-alias> \
  --host 127.0.0.1 --port <port> \
  -c <ctx> -np <slots> \
  --jinja \
  --reasoning-format deepseek \
  --cache-reuse 256
```

| 플래그 | 값 | 이유 |
|---|---|---|
| `--alias` | 모델 이름 | `runtime.toml`에 적는 모델 이름(3.1)과 같아야 한다 |
| `--jinja` | 필수 | GGUF 내장 chat template 사용. `chat_template_kwargs`(enable_thinking / preserve_thinking)가 이 경로로만 동작한다 |
| `--reasoning-format` | `deepseek` | thinking을 `message.reasoning_content`로 분리. MASC의 `reasoning_streaming_format = "delta:reasoning_content"` 행과 짝 |
| `--cache-reuse` | `256` | 프리픽스 중간이 달라진 요청에서 KV shifting으로 청크 재사용. 기본 0(꺼짐). **hybrid(SSM) 모델에서는 서버가 로드 시 무효화한다** (`cache_reuse is not supported by this context` — Qwen3.8 실측). 그 경우 프리픽스 재사용은 슬롯 LCP + `--ctx-checkpoints`가 담당 |
| `--ctx-checkpoints` | 기본 32 유지 | hybrid(SSM)/SWA 모델의 부분 롤백 지점. Qwen3.8 같은 hybrid에 필수 (llama.cpp PR #15293) |
| `-sps` | 기본 0.10 유지 | 슬롯 선택이 프리픽스 유사도로 이미 동작. 다수 keeper가 한 서버를 공유할 때 슬롯 오염을 줄인다 |
| `--slot-save-path <dir>` | 선택 | 서버 재시작 간 슬롯 KV 영속화. `POST /slots/{id}?action=save\|restore` |
| (운영 주의) 벤치 요청 금지 | — | `-np 1` 운영 서버에 즉석 벤치/테스트 요청을 보내면 단일 슬롯의 은행된 keeper KV를 덮어쓰고 측정도 경합으로 오염된다. 성능 측정은 별도 포트의 전용 인스턴스에서 |
| `--reasoning-preserve` | 켜지 않는다 | 서버 전역 강제 대신 MASC가 요청별 `chat_template_kwargs {"preserve_thinking": true}`로 제어한다. 템플릿이 `supports_preserve_reasoning`을 선언하면 로드 로그에 안내가 찍힌다 |
| `cache_prompt` | 건드리지 않는다 | 요청 기본값이 이미 true |

슬롯 수(`-np`)는 이 서버를 공유하는 keeper 수에 맞춘다. `-np 1`로 keeper 여럿을 태우면 대기 굶김이 생긴다 (2026-08-11 HITL 사례: 84KB 요청이 30분간 로그에도 못 들어옴). 슬롯당 컨텍스트는 `-c / -np`로 쪼개지므로 함께 계산한다.

## 2. KV 재사용 계약 (클라이언트 쪽)

llama-server의 프리픽스 캐시는 요청 토큰열이 슬롯의 기존 열과 **바이트 단위로 이어질 때만** 작동한다. MASC agent-core는 이미 이 계약을 지킨다:

1. **안정 프리픽스**: system prompt는 세대 내 고정 (`keeper_unified_prompt.mli`), 히스토리는 append-only, 윈도우 컷은 messages_per_window 배수 메시지 번호에서 처음 열리는 atom 으로 양자화 (`runtime_model_input_tail_window.mli`).
2. **변동 정보는 꼬리로**: world_state·타임스탬프·recall 주입은 extra_system_context로 히스토리 **뒤에** 붙는다 (`agent_turn.ml:31`). 프리픽스 헤드에 매턴 변하는 내용을 넣으면 재처리 비용이 히스토리 길이에 비례해 커진다 — 실측 31배.
3. **reasoning 보존**: `preserve_thinking` 활성 시 이전 턴 생성물(thinking 포함)의 KV가 그대로 이어져 턴당 prefill이 새 user 메시지 분량(26~34 tok)으로 수렴한다.

실측 요약 (Qwen3.8-27B, 4턴, max_tokens 512):

| 히스토리 정책 | 턴4 재처리 |
|---|---|
| preserve + append-only | 26 tok / 0.7s |
| strip (Qwen 기본) | 32~122 tok |
| volatile-head (system에 타임스탬프) | 1,892 tok / 14.4s |
| volatile-tail | 61 tok / 1.0s |

## 3. MASC 등록

### 3.1 `<base-path>/.masc/config/runtime.toml`

```toml
[providers.llama_cpp]
display-name = "Local llama-server (llama.cpp)"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:<port>/v1"

[runtime.services.llama_cpp.models."<model-alias>"]
max-context = <slot-ctx>       # -c/-np, 모델 카드가 아니라 서버 실효값
tools-support = true
thinking-support = true
streaming = true

[runtime.services.llama_cpp.models."<model-alias>".capabilities]
max-output-tokens = <n>
supports-tool-choice = true
supports-response-format-json = true
supports-structured-output = true      # llama-server json_schema 지원
thinking-control-format = "chat-template-kwargs"
reasoning-streaming-format = "delta:reasoning_content"

[runtime.orders.local]
steps = [
  # thinking: keeper 대화는 추론을 켠다.
  # preserve-thinking: 이전 턴 reasoning_content 재주입 (KV 연속 + 사고 연속).
  # return-progress: prefill 동안 prompt_progress SSE 청크를 요청한다 (#28791).
  #   콜드/딥 prefill이 first-event/idle 데드라인에 생존신호를 먹여, 타임아웃이
  #   본래 역할(죽은 서버 감지)로 돌아간다. 미지원 서버는 필드를 무시한다.
  { service = "llama_cpp", model = "<model-alias>", thinking = true, preserve-thinking = true, return-progress = true },
]
```

이 순서를 쓸 keeper는 모델 화면에서 고르거나 `[runtime.assignments]`에 적는다. 계정, 순서,
칸이 함께 도는 방식은 [모델 안내서](guides/models.md)에 있다.

모델 표는 빼면 안 된다. AGENT_CORE 내장 카탈로그에 없는 모델의 컨텍스트 크기를 말하는 곳이 이
표뿐이다. 표가 없으면 저장이 그 칸을 거절한다. 손으로 고친 파일로 서버가 뜨면 그 칸을 지나가고
`/health`의 `steps_passed_over`에 적는다. 그 순서에 다른 칸이 없으면 파일 전체를 거절한다.
배포 전 점검(`bin/deployment_preflight_helper.ml`)은 지나가는 칸이 하나라도 있으면
runtime.toml을 거절한다. 모델 이름에 점, `/`, `:`이 있으면 표 이름에서 따옴표로 감싼다.

**`capabilities`에 적지 않은 키는 대부분 이 서버와 주고받는 형식(OpenAI 호환)의 기본 능력을
따른다.** 카탈로그에 없는 모델은 `Capabilities.capabilities_of_kind wire`를 바탕으로 삼고 표에
적은 키만 덮어쓴다(`lib/runtime/runtime_adapter.ml`). 따르지 않는 키가 셋 있다.

- 이미지·오디오·비디오·멀티모달 입력은 적지 않으면 꺼진다.
- `max-output-tokens`는 적지 않으면 값이 없다. wire 기본값을 가져오지 않는다.
- `thinking-control-format`은 적지 않으면 `No_thinking_control`이다. wire의 형식을 가져오지 않는다.

`max-context`·`tools-support`·`thinking-support`·`streaming`은 모델 표에 적고
`capabilities`에는 적지 않는다.

칸의 `preserve-thinking = true`는 따로 알아 둘 점이 있다. "이전 턴 reasoning을 다시 넣어라"까지만
말하고, **어떤 형식으로 넣을지는 runtime.toml에 적을 키가 없다.** 카탈로그 행이 없으면 그 형식은
wire 기본값을 따르고, OpenAI 호환 wire의 기본값은 `No_preserve_thinking_control`이다
(`capabilities.ml`). 2절 표의
preserve + append-only(26 tok / 0.7s)를 실제로 받으려면 이 모델이 AGENT_CORE 내장
카탈로그에 행을 가져야 한다. 행 없이 켜 두면 플래그만 켜진 상태가 된다.

MASC의 내부 작업(기억 정리, 도구 승인 같은 것)은 카탈로그가 아는 서비스만 부른다. `llama_cpp`는 카탈로그에 없는 이름이라 keeper의 턴만 답한다.

### 3.2 반영과 검증

대시보드의 **설정 → 설정 파일**에서 미리보기를 한 뒤 저장하면 돌고 있는
서버에 바로 적용된다. 파일을 손으로 고쳤으면 모델 화면에서 **다시 불러오기**를 누르거나 서버를 다시
시작한다.

반영 후 반드시 확인한다:

1. 모델 화면의 그 순서에 이 모델이 있고, `masc models check-default --base-path <작업 공간>`으로 물으면 답이 오는가 (`masc models check`는 stdin으로 JSON을 받는 저수준 명령이다).
2. 첫 keeper 턴 로그에 `cache_n=… prompt_n=…`이 찍히는가 (턴 2부터 cache_n > 0).
3. `timings.cache_n`이 0에 고정이면 프리픽스가 매턴 깨지고 있다는 뜻이다 — 요청 캡처로 어느 위치에서 바이트가 달라지는지 비교한다.
4. 콜드 prefill이 `stream_idle_timeout_sec`(fleet 전역)보다 길면 first-event 타임아웃으로 취소된다 — 취소돼도 prefill은 슬롯 KV에 적립되어 재시도가 이어받지만(2026-08-16 실측: 12K→22K→32K 적립 후 4번째 완주), `return-progress = true`가 근본 해법이다.

## 4. 알려진 함정

| 함정 | 증상 | 근거 |
|---|---|---|
| mlx_vlm.server를 같은 자리에 쓰기 | 매 요청 풀 re-prefill (Metal 캐시 소거), `apc_enabled:false` | Blaizzy/mlx-vlm#999 |
| hybrid 모델 + 프리픽스 헤드 변형 | 체크포인트 고갈 → cache_n 붕괴 (실측: 559→68) | 로컬 실측 |
| ollama 경유 서빙 | 같은 GGUF에서 decode 1/5 (3.2 vs 17.6 t/s, qwen35 arch 기준) + cache_n 무보고 | 로컬 실측 |
| `-np 1`에 다중 keeper | 뒤 요청 무기한 대기 | 2026-08-11 HITL 사례 |
| draft(speculative) + response_format | 서버가 거부 | 2026-08-15 mlx 실측과 동일 계열 — draft 미사용 인스턴스 분리 |
