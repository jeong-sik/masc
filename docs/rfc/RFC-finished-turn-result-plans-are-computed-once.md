---
rfc: "finished-turn-result-plans-are-computed-once"
title: "끝난 턴의 메시지는 Keeper 마다 한 번만 잰다"
status: Draft
created: 2026-11-27
updated: 2026-11-28
author: claude
related: ["tool-results-age-out-of-context"]
---

# RFC finished-turn-result-plans-are-computed-once: 끝난 턴의 메시지는 Keeper 마다 한 번만 잰다

- 상태: **초안(2026-11-27). 2026-11-28 1단계·후속 단계로 다시 씀.**
- 1단계는 #55268·#55397 의 현재 구현이다(§3). 남은 항목은 후속 단계로 Task 가 추적한다(§9).
- 11-27 18:35 에 다시 띄운 masc 서버에서, 11분 뒤 CPU 풀 스레드 둘이 5초 표본 내내 쉬지 않았다.
- 두 스레드는 끝난 턴의 큰 도구 결과를 요청마다 다시 직렬화해서 크기를 잰다.
- 이 RFC 는 그 측정을 끝난 메시지 하나에 한 번으로 줄인다.

## 0. 요약

- Keeper 는 provider 요청을 보낼 때마다 `Keeper_model_input_demotion.plan` 으로 durable 기록 전체를 훑는다.
- 끝난 턴에서 2,048바이트를 넘는 도구 결과를 만나면 preview 를 만든다.
- 그다음 요청 본문을 직렬화해서 marker 로 바꾼 쪽이 더 작은지 잰다.
- Agent Core lane 은 잰 크기를 provider 시도(attempt) 하나 동안만 기억한다. 시도가 바뀌면 처음부터 다시 잰다.
- 공식 클라이언트 lane(Claude Code·Codex·Antigravity·ACP)은 잰 크기를 기억하지 않는다.
- 끝난 턴의 메시지는 다시 바뀌지 않는다. 메시지만 읽는 인코더의 측정값은 메시지로만 정해진다.
- 결정
  - D1. 메시지로만 정해지는 측정값을 Keeper 의 registry 항목이 가진 표에 인코더마다 보관한다. 1단계는 (Keeper 이름, 인코더)별 모듈 전역 표였다. 키 동일성(task-4168)과 소유자 수명(task-4169) 단계가 그 표를 고친다.
  - D2. 공식 클라이언트 lane 네 곳은 인코더가 하나라서 표 하나를 같이 쓴다.
  - D3. 항목은 키가 붙잡는 힙으로 센다. 표 하나는 힙 64 MiB 까지, 프로세스의 표 전체는 512 MiB 까지 담는다. 1단계는 표마다 직렬화 길이 64 MiB 만 셌다. 프로세스 힙 한도 단계(task-4167)가 이를 바꾼다.
  - D4. provider 설정을 읽는 wire 인코더의 측정과 preview 는 2단계다. 설정을 키로 쓸 투영을 먼저 정한다.
- 바뀌지 않는 것: 어떤 결과가 marker 가 되는지, marker 글자, 요청 크기, durable 기록, checkpoint.

## 1. 관찰

### 1.1 CPU 표본

- macOS `sample <pid> 5` 로 5초씩 떴다. 파일은 `~/me/.tmp/masc-cpu-20261127/` 에 있다.
- 바쁜 표본은 스레드마다 대기 호출 밖에서 보낸 자기 시간(self)을 더한 값이다.
  - 대기 호출: `__psynch_cvwait`, `__psynch_mutexwait`, `kevent`, `poll`, `__ulock_wait` 등.
- 기계 load average 는 250~410 이었다. CPU 를 기다린 시간도 바쁜 표본에 들어가니 비율로 읽는다.

| 표본 | 프로세스 | 띄운 뒤 | 바쁜 표본 | 이 경로를 도는 스레드 |
|---|---|---|---|---|
| 15:10 | PID 10835 | 18분 (Fresh state 뒤) | — | 없음 |
| 17:30 | PID 10835 | 2시간 37분 | 3,183 | 1개: 1,022 (32%) |
| 18:46 | PID 98020 | 11분 | 4,244 | 2개: 958 + 958 (45%) |

- 18:46 두 스레드의 자기 시간 상위는 다음과 같다. JSON 문자열을 이스케이프하고 버퍼로 옮기는 일이다.
  - `Yojson.Safe.write_string_body` 302 + 345
  - `_platform_memmove` 124 + 115, `Stdlib.Buffer.add_substring` 120 + 110
  - `Stdlib.Bytes.unsafe_escape` 55 + 53
  - `Tool_blob_store.sanitize_utf8_slice` 50 (한 스레드. preview 를 만드는 함수다)
- 18:46 표본에서 Yojson 으로 들어간 경로 978개 중 976개는 바로 위가 잘려 있다.
  - OCaml 5 fiber 경계에서 native 스택이 끊긴다. 이 표본만으로는 누가 직렬화를 불렀는지 모른다.
  - 남은 2개는 `Keeper_claude_code_runtime.measure_model_input_message_bytes` ← `Keeper_model_input_demotion` 이다.
- 17:30 표본은 덜 잘렸다. 그 스레드에서 `plan` 이 부른 크기 memo 가 369 표본이다.
  - 그 아래 history JSON 측정이 250, wire 측정이 112 다. history JSON 은 provider 설정을 읽지 않는다.
  - memo 를 부른 자리는 메시지 비교(`keeper_model_input_demotion.ml:593`) 257, 본문 후보 비교(550) 85, 원래 블록 측정(567) 27 이다.
  - 같은 스레드에서 UTF-8 검사(`Utf8_sanitize`)가 268 이다.
  - 그중 166 은 `plan` 이 부른 측정 아래에 있다. 나머지 102 는 경로가 잘려 호출자를 모른다.

### 1.2 같은 표본의 다른 비용 (이 RFC 밖)

- 18:46 바쁜 표본의 41%(932 + 795)는 반응 원장 읽기다.
  - `Keeper_ask_answer_wake.pulse` 가 60초마다 답변된 질문의 전달 증명을 원장에서 다시 찾는다.
  - #55146, #55156, #55171, #55173 이 다룬다. #55146 댓글에 파일 수와 상한을 적었다.
- 메인 스레드의 TOML 파싱은 #55254 가 다룬다.

### 1.3 코드 (main `9cdbaa9ddf3ff`, 아래 파일은 `0473d5cc3aa30` 과 같다)

- 크기 memo 는 provider 시도마다 새로 만든다(`keeper_turn_driver_try_provider.ml:2248-2275`).
  - 주석: 턴 하나가 요청을 62~83번 보낸다(턴 두 개의 wire capture 실측). 요청마다 같은 기록을 다시 잰다.
  - 주석: 살아 있는 Keeper 의 기록은 메시지가 수만 개다.
- `plan` 은 durable 기록 전체를 받는다.
  - 같은 파일 1750-1758 이 `demotion_plan ~demote_before:finished messages` 를 부른다.
  - carried 창은 그 뒤 1771-1780 에서 자른다.
- `plan`(`keeper_model_input_demotion.ml:494-604`)은 끝난 메시지의 블록마다 아래 일을 한다.
  - `demotable_bodies`(403-424)로 2,048바이트(`aged_result_min_bytes`, try_provider 895) 이상인 본문을 고른다.
  - 본문마다 `planned_reference`(478-482)로 preview 를 만든다. preview 는 부를 때마다 `Buffer` 를 새로 만든다(`tool_blob_store.ml:218-232`).
  - 본문마다 그 블록 하나를 담은 provider 요청 본문을 통째로 직렬화해 길이를 잰다(545-567 → `keeper_model_input_wire_bytes.ml:48-58`).
  - 바뀐 메시지는 메시지 전체를 history 인코더로 두 번 더 잰다(593).
- 공식 클라이언트 lane 은 `keeper_official_client_host.ml:924-930` 에서 `plan` 을 부른다.
  - 두 측정 모두 `String.length (encode_history_message message)`(248)이고 memo 가 없다.
  - Claude Code(60)·Codex(106)·Antigravity(191) 런타임의 `measure_model_input_message_bytes` 와 ACP(2620)의 `Host.measure_message_bytes` 가 모두 이 식이다.

### 1.4 기억에 드는 값 (11-27 20~22시)

- run 을 시작할 때 넘겨받은 checkpoint 가 없으면 디스크에서 다시 읽는다(`keeper_run_context.ml:192-203`).
  - 그래서 앞 run 의 메시지 값은 이번 run 의 메시지와 문자열을 나눠 쓰지 않는다. 표의 키는 사본 하나를 붙잡는다.
- 기록을 셌다. 11-26 이후 snapshot 을 쓴 trace 14개의 history segment 와 turn bundle 을 읽었다.
  - 도구 결과 글이 2,048바이트 이상인 메시지: Keeper 하나에 많게는 7,664개(저장 JSON 127.3 MiB), 14개를 합치면 27,429개(323.6 MiB). 11-28 21:40 에 다시 셌다.
  - 글 길이는 plan 처럼 잰다. 결과의 `content` 와 안쪽 Text 블록 합 가운데 긴 쪽이다(`keeper_model_input_demotion.ml` 의 `result_text_bytes`).
  - 블록 목록으로 저장된 결과는 글이 `text_content` 에 있다. decoder 가 이 글을 `content` 로 읽는다(`packages/agent_core/lib/base/history.ml`).
  - 11-27 에 처음 센 값(많게는 3,295개, 합 19,905개)은 이런 결과를 빠뜨렸다.
  - 이 서버(PID 98020)의 RSS(`ps -o rss`)
    - 띄운 지 1시간 59분: 8,045,856KiB(7.7GiB)
    - 3시간 12분(21:47): 10,642,176KiB(10.1GiB)
- history 인코더(`Keeper_context_core.message_measurer`)는 측정기 하나에 버퍼 하나를 둔다(`keeper_context_core_message_json.ml:169-189`). 측정기는 걸음 하나의 것이다.
- `Provider_config.t` 의 `credential_source` 는 `Refreshable_credential of (unit -> …)` 를 담는다.
  - `Stdlib.compare` 는 함수 값에서 예외를 낸다. 설정 값을 통째로 표의 키로 쓸 수 없다.
  - 응답 캐시는 필드를 빠짐없이 펼쳐(warning 9) 고른 값만 키에 넣는다(`packages/agent_core/lib/llm_provider/cache.ml`).

## 2. 원인

- 끝난 턴의 메시지는 durable 기록에서 바뀌지 않는다.
- history 인코더와 공식 lane 인코더의 측정값은 메시지로만 정해진다.
- 그런데 Agent Core lane 은 측정값을 provider 시도 하나 동안만 기억한다. 공식 클라이언트 lane 은 기억하지 않는다.
- 그래서 CPU 는 새로 끝난 결과 수가 아니라 「durable 기록에 쌓인 큰 결과 수 × 시도 수」를 따라 는다.
- Fresh state 뒤에는 끝난 턴이 없어서 `plan` 이 497-498 에서 바로 끝난다. 15:10 에 이 경로가 없던 까닭이다.
- 18:35 재시작 뒤에는 11분 만에 나타났다. 비용이 가동 시간이 아니라 남은 기록을 따른다는 뜻이다.

## 3. 결정

### D1. (Keeper 등록, 인코더)별 표에 측정값을 보관한다

**1단계 (#55268·#55397, 착지하는 구현)**

- `Keeper_message_measurement_memo` 의 모듈 전역 표 `tables : (string * int, table) Hashtbl.t` 가 Keeper 이름과 인코더 번호로 표를 하나씩 둔다. 표는 프로세스가 끝날 때까지 남는다. Keeper 를 지우거나 이름을 바꾸거나 런타임을 내려도 해제하는 경로는 없다. 소유자 수명 단계(아래)가 표를 registry 항목으로 옮긴다.
- 키는 메시지 값이고, 같음은 `Agent_core.Types.Message_value` 의 구조 비교다. 인코더가 읽는 role·origin·content·name·tool_call_id·metadata 가 모두 키에 들어간다.
- raw JSON 의 `0.0` 과 `-0.0` 은 구조 비교로 같아서 한 항목을 같이 쓴다. 인코딩은 1바이트 다르다. 키 동일성 단계(아래)가 이런 메시지를 표에서 뺀다.
- 걸음은 기록 한 번 순회다. Agent Core 는 provider 시도, 공식 레인은 턴이 단위다. 걸음마다 측정기를 새로 만들어 버퍼를 걸음끼리 나누지 않는다.
- 레지스트리와 각 표의 조회·갱신은 잠금 안에서 하고, 측정은 잠금 밖에서 한다. 놓친 값은 잠금 밖에서 잰 뒤 잠금 안에서 다시 조회해 넣는다. 겹친 걸음은 같은 값을 두 번 잴 수 있지만 항목은 한 번만 넣는다.
- 적중하면 키를 이번 걸음의 메시지로 바꾼다. 앞 run 이 디코드한 사본을 더는 붙잡지 않는다(§1.4).
- provider 설정을 읽는 wire 측정은 시도 단위 memo 그대로다(D4).

**키 동일성 (task-4168)**

- 키 비교가 같다고 본 메시지는 인코딩 길이도 같아야 한다.
  - `Message_value.equal` 은 `compare` 라서 `0.0` 과 `-0.0` 을 같다고 본다. 두 NaN 도 같다고 본다.
  - 인코더는 이 둘을 다르게 쓸 수 있다. `-0.0` 은 1바이트 더 길다.
  - 그 밖의 float 는 비트가 같은 float 와만 같다. 무한대와 비정규 수도 그렇다.
- 메시지의 float 는 JSON payload 에만 있다.
  - `ToolUse.input`, `ToolResult.json`, 결과의 블록, `reasoning_detail.raw`, `metadata` 다.
- 표는 payload 에 0 이나 NaN 이 든 메시지를 넣지 않는다. 그 메시지는 걸음마다 잰다.
  - 조회는 한다. 표의 키에는 0 과 NaN 이 없어서 이 조회는 늘 빗나간다.
  - 조회 전에 검사하면 적중할 때마다 payload 를 다 훑어야 한다.
  - history 인코더는 NaN 과 무한대에서 예외를 낸다. Yojson 3 은 표준 JSON 만 쓴다. 표는 이 동작을 바꾸지 않는다.
- 해시(`Message_value_with.hash`)는 블록마다 문자열 길이, 표본 바이트 64개 이하, 마지막 바이트를 섞는다.
  - 같다고 본 메시지는 해시도 같다.
- 11-28 에 해시가 메시지를 버킷에 어떻게 나누는지 쟀다.
  - 대상은 11-26 이후 trace 14개의 서로 다른 메시지 171,661개다.
  - 큰 도구 결과는 몰리지 않았다. 결과마다 `tool_use_id` 가 다르다.
  - 길이가 같은 user 글이 몰렸다. trace 하나에서 174바이트 글 580개가 해시 값 하나를 같이 썼다.
  - 그 trace 의 조회 한 번은 평균 7.2개와 비교한다. 다른 13개 trace 는 1.6~2.7개다.
  - 이 580개를 한 걸음에 다 조회하면 CPU 8.7 ms 가 든다(합성 재현, `Sys.time`, load 89).
  - 글 전체를 `Hashtbl.hash` 로 해시하면 그 조회는 0.2 ms 다.
  - 그러나 그 Keeper 한 걸음(글 33,811개, 2.3 KB씩)의 해시는 4.0 ms 에서 62.5 ms 로 는다. 해시는 바꾸지 않는다.
- 값 키 대신 (턴, 메시지 순번)과 내용 다이제스트를 키로 쓰는 안과 비교했다. 값 키를 그대로 쓴다.
  - 다이제스트는 걸음마다 메시지의 바이트를 다 읽는다. 글 전체를 읽는 해시만 해도 표본 해시의 약 16배다.
  - 걸음은 `plan` 이 만든 marker 판도 잰다. 이 메시지는 기록에 없어서 순번이 없다.
  - 값 키는 적중하면 키를 이번 걸음의 메시지로 바꾼다. 다음 걸음에서 맞는 항목과의 비교는 같은 메시지라 바로 끝난다.
  - 그 뒤 키는 run 이 들고 있는 기록의 메시지와 같은 값이다. 기록에 남은 메시지라면 사본을 따로 붙잡지 않는다.
- durable 기록 형식은 바꾸지 않는다.

**소유자 수명 (task-4169)**

- 표는 Keeper 의 registry 항목이 가진다.
  - 항목의 `message_sizes`(`Keeper_message_measurement_memo.owner`)가 인코더마다 표를 하나 둔다.
  - 모듈 전역 표와 Keeper 이름 키는 없앤다.
- 걸음은 열 때 `Keeper_registry.message_sizes` 로 주인을 찾는다.
  - Agent Core lane 은 provider 시도마다, 공식 lane 은 Start 투영마다 찾는다.
  - registry 에 항목이 없는 Keeper 의 걸음은 메시지를 모두 재고, 표에 아무것도 넣지 않는다.
- 항목을 고치는 갱신은 주인을 그대로 둔다. 갱신은 레코드를 새로 만들지만 같은 주인을 옮겨 담는다.
- registry 가 주인을 놓는 때는 둘이다(`release`).
  - 항목이 registry 에서 빠질 때다(`finish_unregistration`). 운영에서 항목을 지우는 경로는 모두 이 함수를 지난다. 시험용 `For_testing.clear` 는 registry 를 비우며 주인을 모두 놓는다.
  - 다른 등록이 같은 키의 항목을 바꿀 때다(`swap_in`). 새 등록은 새 주인을 가져온다.
- 놓인 주인은 그 뒤로 표에 아무것도 넣지 않는다.
  - 걸음은 registry 에서 주인을 찾은 다음 표를 연다.
  - 그 사이에 주인이 놓이면, 그 걸음이 연 표는 다시 놓일 일이 없다.
  - 놓일 때 열려 있던 걸음은 계속 답한다. 그 걸음의 표는 비우고, 더 넣지 않는다.
- 되살린 항목은 새 주인을 받는다(`restore_entry_if_absent_for_lifecycle`).
  - 재시작이 실패하면 이전 항목을 되살린다. 그 항목의 주인은 바뀔 때 이미 놓였다.
- masc 에는 Keeper 이름을 바꾸는 경로가 없다. 이름이 다르면 새 등록이다.
- heap root 진단의 `keeper_registry` 는 크기 표를 빼고 registry 를 센다(`Keeper_registry.heap_root`).
  - 표는 표의 잠금 아래서 바뀐다. heap root 는 다른 domain 이 잠금 아래서 바꾸는 상태를 그 잠금 없이 세지 않는다(`heap_roots.mli`).
  - 그래서 크기 표는 heap root 에 잡히지 않는다. 1단계의 전역 표도 잡히지 않았다.

### D2. 공식 클라이언트 레인은 인코더 하나로 표를 같이 쓴다

- 네 런타임의 측정 식이 같다(§1.3). 공유 인코더는 그 인코딩을 정의한 모듈에서 한 번 만들고 토큰은 모듈 인터페이스에서 불투명하게 둔다. 레인이 토큰을 직접 구성하거나 다른 측정기를 대입할 수 없게 한다.
- 공유 식이 달라지는 레인은 기존 토큰을 재사용하지 않는다. 별도의 인코더를 정의하고 바이트 동일성을 따로 확인한다.
- `start_range_projection`이 걸음을 연다. 런타임이 측정기를 따로 넘기지 않게 인자를 없앤다.

### D3. 항목을 힙으로 세고, 표와 프로세스에 힙 한도를 둔다

**1단계 (#55268·#55397)**

- 표 하나의 한도는 `per_keeper_retained_bytes` = 64 MiB 였다. 항목은 인코더가 잰 직렬화 길이로 셌다.
- 프로세스 전체의 합산 한도는 없었다.
- 근거로 든 가장 큰 측정 대상(28.6 MB)은 블록 결과를 빠뜨린 값이었다(§1.4).

**프로세스 힙 한도 (task-4167)**

- 항목은 키가 붙잡는 힙으로 센다(`entry_heap_bytes`).
  - 메시지의 블록과 문자열을 헤더까지 하나씩 센다. 나눠 쓰는 문자열도 따로 센다.
  - 그래서 같은 메시지의 사본은 문자열을 어떻게 나눠 써도 이 값을 넘지 않는다.
  - 항목 레코드, `Hashtbl` 칸, 버킷 배열 두 칸을 더한다.
  - 버킷 배열은 칸마다 항목이 둘을 넘으면 두 배가 되고, 항목이 빠져도 줄지 않는다.
  - 쓸어 낸 뒤 남은 항목이 표를 지은 뒤로 가장 많았던 수의 절반 아래면, 남은 항목으로 표를 다시 짓는다.
  - 그래서 처음 16칸을 넘은 배열은 항목 하나에 두 칸을 넘지 않는다.
  - 걸음마다 몇 개씩 빠지는 표는 다시 짓지 않는다. 다시 지을 때 해시를 새로 하는 항목은 그동안 빠진 항목보다 적다.
  - 11-28 에 3만 항목 표로 쟀다(`Sys.time`, load 42). 300개가 빠지는 걸음의 첫 빗나감은 CPU 1.2~2.5 ms 다.
  - 쓸 때마다 다시 짓던 코드는 같은 걸음에 70~89 ms 를 썼다. 1만 8천 개가 빠져 다시 짓는 걸음은 26~41 ms 로 전(29~35 ms)과 비슷하다.
- 표 하나는 힙 64 MiB 까지 담는다(`per_keeper_retained_bytes`).
- 프로세스의 표는 모두 합쳐 512 MiB 까지 담는다(`process_budget`).
  - 표는 항목을 넣기 전에 예산에서 예약을 잡는다. 표마다 잠금이 따로라서 예약은 `Atomic` 으로 잡는다.
  - 표가 항목을 빼거나 주인이 놓이면 예약을 돌려준다.
- 표 한도나 예산에 자리가 없으면, 이번 걸음과 바로 앞 걸음이 모두 묻지 않은 항목을 그 표에서 먼저 뺀다.
  - 그래도 자리가 없으면 값을 재서 돌려주고 표에는 넣지 않는다.
  - 걸음은 매번 같은 순서로 기록을 돈다. 가장 오래 안 쓴 항목부터 빼면, 기록이 표보다 커진 뒤 모든 조회가 빗나간다.
  - 표는 자기 항목에서만 자리를 낸다. 다른 Keeper 의 표는 건드리지 않는다.
- 값의 근거: 11-28 21:41 에 §1.4 와 같은 trace 14개를 읽고, 저장 JSON 에 같은 추정식을 써서 힙을 셌다.
  - 걸음은 창에 싣는 메시지를 모두 표로 잰다(창의 바이트 합계, 공식 레인의 capacity cut).
  - 그래서 Keeper 하나의 표에 들 수 있는 것은 많게는 기록의 메시지 전부와 그 marker 다.
  - 메시지 전부와 marker: 14개 가운데 5개가 64 MiB 를 넘는다. 가장 큰 것은 181.8 MiB 다.
  - 표마다 64 MiB 로 자르면 합이 651.7 MiB 다. 14개가 다 돌면 예산이 잡는다.
  - plan 대상과 그 marker 만: 13개가 31.2 MiB 이하다. 가장 큰 것은 134.3 MiB 이고, 64 MiB 로 자른 합은 280.6 MiB 다.
  - 메시지 전부의 힙 추정치는 저장 JSON 길이의 1.18배다.
  - 표 한도를 128 MiB 로 두면, 메시지 전부 기준 합은 855.1 MiB 이고 넘는 Keeper 는 하나다.
- **판단: 표의 힙을 512 MiB 로 묶는다.** 512 MiB 는 §1.4 의 RSS(7.7~10.1 GiB)의 약 5~6.5% 다. 예산이 차면 늦게 채우는 Keeper 는 걸음마다 잰다.
- 64 MiB 와 512 MiB 는 이 단계 PR 리뷰에서 확정한다.
- 추정식은 시험으로 확인했다. 나눠 쓰는 것이 없는 메시지에서 추정치는 실제 힙(`Obj.reachable_words`)과 같다.
- 운영 서버의 실제 힙은 재지 않았다(확인 필요). 배포 뒤 RSS 로 본다(§8).

### D4. wire 측정과 preview 는 2단계에서 다룬다

- wire 측정기는 `Provider_config.t` 에 따라 다르다. 설정을 키로 쓰려면 §1.4 의 `cache.ml` 처럼 필드를 펼쳐 고른 투영이 필요하다.
- preview 는 본문으로만 정해진다. 결과는 `Keeper_model_input_demotion.result_marker_preview`(본문 앞 200 B, #55401), 인자는 `Tool_blob_store.make_preview` 다. 그러나 시도를 넘어 기억하려면 본문 사본이나 다른 키가 필요하다.
- 이 둘은 D1~D3 의 1단계를 배포해서 잰 뒤 다룬다. 17:30 표본에서 wire 는 memo 아래 369 중 112 다.

## 4. 바뀌는 동작

- 같은 메시지에서 marker 선택과 요청 크기는 직접 측정과 같다. 0 이나 NaN 이 든 메시지는 걸음마다 잰다(D1 키 동일성).
- Keeper의 첫 걸음은 값을 직접 잰다. 다음 걸음은 보관된 키와 같을 때 표에서 값을 읽는다. 키가 빠졌거나 표 한도(힙 64 MiB)나 프로세스 예산(512 MiB)에 자리가 없으면 값을 다시 잰다.
- Keeper 의 등록이 끝나면 그 표를 버린다. 항목이 registry 에서 빠지거나 다른 등록으로 바뀔 때다(D1 소유자 수명).
- registry 에 항목이 없는 Keeper 의 걸음은 표를 쓰지 않고 메시지를 모두 잰다.
- 프로세스의 표는 모두 합쳐 추정 힙 512 MiB 를 넘지 않는다(D3).

## 5. 경계 조건과 한계

- 시도 단위 wire memo 는 지금도 `0.0` 과 `-0.0` 을 한 항목으로 쓴다.
  - 그 크기는 수백 KB 한도와만 견주고 토큰으로 바꾸지 않는다(`keeper_turn_driver_try_provider.ml` 의 `Message_measurement_cache` 주석).
  - wire 측정은 D4 가 다룬다.
- registry 에 항목이 없는 Keeper 의 턴이 운영에서 얼마나 생기는지는 재지 않았다(확인 필요).
  - registry 의 턴 표시(`mark_turn_started`)는 항목이 없는 Keeper 를 그냥 지나간다.
  - 그런 턴은 1단계 전처럼 시도마다 기록을 모두 잰다.
- 쉬는 Keeper 의 표는 등록이 끝날 때까지 예약을 쥔다. 다른 Keeper 의 걸음은 그 표를 비우지 않는다(D3).
- 예산이 차면 그 뒤에 채우는 Keeper 는 표에 넣지 못하고 걸음마다 잰다. 누가 먼저 채우는지는 걸음 순서가 정한다.
- 조회마다 해시와 비교 비용이 생긴다. 길이가 같은 user 글이 한 해시에 몰린 Keeper 는 한 걸음에 약 9 ms 를 더 쓴다(D1 키 동일성).
- plan 이 재는 메시지의 31.8%(8,712개)는 가장 긴 결과 글이 4,096바이트 이하다(11-28 다시 셈, §1.4).
  - 11-22~27 에는 이 크기의 결과가 marker 가 되지 않았다(#55296). marker 가 blob store 의 4 KiB 미리보기를 실었다.
  - #55401(11-28) 뒤로 결과의 marker 는 본문 앞 200 B 만 싣는다. 끝난 턴의 2,048바이트 넘는 결과는 이 크기에서도 marker 로 바뀐다.
  - 어떤 결과가 marker 가 되는지는 이 RFC 가 바꾸지 않는다. 표는 잰 크기만 담는다.
- 18:46 표본은 경로가 잘려서 직렬화의 호출자를 다 보여 주지 않는다.
  - 근거는 17:30 표본의 경로와 코드다. 확신도는 Medium 이다.

## 6. 하지 않는 것

- 어떤 결과를 marker 로 바꿀지의 규칙(`tool-results-age-out-of-context`)은 바꾸지 않는다.
- durable 기록과 checkpoint 에 marker 를 쓰지 않는다. 기록은 지금처럼 본문 전체를 가진다.
- carried 창을 `plan` 앞에서 자르지 않는다. 창 경계는 marker 로 줄어든 크기로 정해지기 때문이다.
- 반응 원장 읽기(#55146, #55173)와 TUI 설정 TOML 파싱(#55254)은 다루지 않는다.
- 조회마다 메시지 하나를 다시 인코딩하는 `runtime_model_input_tail_window.ml:222-244` `digest_for_labelled` 도 다루지 않는다.

## 7. Fresh state required

- 아니다. 표는 메모리에만 있고 저장 형식이 바뀌지 않는다.

## 8. 검증

- 1단계에는 이 절의 항목 가운데 운영 관측과 기준선만 적용한다. 프로세스 상한, 해제, signed zero 제외 시험은 해당 후속 단계의 PR 에서 한다.

- 기준선
  - 같은 Keeper 기록과 인코더로 변경 전후의 요청 수, 걸음 수, 실제 측정과 직렬화 호출 수, 한 걸음의 wall time을 기록한다. 18:46 표본은 후속 운영 참고로 사용한다.
- 동작
  - 같은 Keeper의 다음 걸음에서 인코딩 길이가 같은 메시지는 값을 재사용한다. 다른 Keeper와 인코더는 표를 공유하지 않는다.
  - signed zero와 캐시에서 제외되는 값으로 2,048바이트 및 창 경계에 걸리는 입력을 만들어, 직접 측정과 marker 및 범위 결과를 대조한다.
    - 키 동일성 단계: 0 이나 NaN 이 든 메시지는 걸음마다 직접 재서, 답이 직접 측정과 같다. 경계 입력을 따로 만들지 않았다. 답이 같으면 marker 와 창 선택도 같다. 시험은 payload 다섯 자리에 0 을 하나씩 넣고, NaN 은 tool use 입력에 넣는다(`test_keeper_message_measurement_memo.ml` 의 keys).
  - 공통 머리말을 가진 큰 도구 결과를 넣어 최대 버킷 길이와 조회 시간을 기록하고, 값 키와 안정 식별자 후보를 동일 기록에서 비교한다.
    - 키 동일성 단계: 실제 기록과 합성 재현으로 쟀다(D1 키 동일성).
  - 두 걸음을 겹치고 한 키를 동시에 놓치게 해, 항목과 예약이 한 번만 생기고 늦게 끝난 걸음이 마지막 사용 번호를 되돌리지 않는지 확인한다.
    - 소유자 수명 단계: 먼저 연 걸음이 나중에 물어도 항목의 걸음 번호는 줄지 않는다(`test_keeper_message_measurement_memo.ml` 의 `an earlier walk does not age an entry`).
    - 프로세스 힙 한도 단계: 두 걸음이 한 메시지를 함께 놓쳐도 항목과 예약은 하나다(`two walks that miss together keep one entry`).
  - 여러 Keeper를 채워 프로세스 상한에 도달한 뒤에도 측정값이 반환되는지, 삭제·개명·해제 뒤 해당 표의 힙 예약을 반환하는지 확인한다. 추정한 보관 힙과 실측 힙을 같은 기록에서 비교한다.
    - 소유자 수명 단계: 항목이 빠지거나 바뀌면(재시작 등록, 시험용 clear 포함) 주인이 놓이고, 놓인 주인은 넣지 않는다. 갱신은 주인을 지키고, 되살린 항목은 새 주인을 받는다(`test_keeper_registry_hardening.ml` 의 message_sizes, memo 시험의 release).
    - 프로세스 힙 한도 단계: 예산이 찬 뒤 다른 등록의 걸음은 값을 받고 표에 넣지 않는다. 등록이 끝나거나 바뀌면 예약이 돌아온다(memo 시험의 budget·release, registry 시험의 message_sizes).
    - 프로세스 힙 한도 단계: 나눠 쓰는 것이 없는 메시지에서 추정치는 실제 힙과 같다. 적중한 사본은 표에 하나만 남는다. 쓸어 낸 표의 힙은 다시 지었든 버킷 배열을 그대로 두었든 받은 예약 안이다(memo 시험의 charges·budget). 운영 기록의 실측 힙과는 비교하지 않았다(확인 필요).
- 운영
  - 배포 뒤 11분과 2시간 무렵에 CPU 표본과 RSS를 관측한다. 요청 바이트는 같은 기록으로 직접 측정했을 때와 대조한다.

## 9. 단계와 추적

| 단계 | 내용 | 상태 |
|---|---|---|
| 1단계 | (Keeper 이름, 인코더)별 모듈 전역 표, 표당 64 MiB 직렬화 길이, `0.0`/`-0.0` 한 항목 공유, 공식 레인 인코더 하나 | #55268·#55397 |
| 후속 — 소유자 수명 | registry 항목이 가진 표, 항목이 빠지거나 바뀔 때 놓는 경로 (D1) | task-4169, 이 단계의 PR |
| 후속 — 프로세스 힙 한도 | 항목을 힙으로 세는 추정식, 표당 64 MiB, 프로세스 512 MiB 예산 (D3). 값은 그 PR 리뷰에서 확정 | task-4167, 이 단계의 PR |
| 후속 — 키 동일성 | 해시·키 규칙, `0.0`/`-0.0` 등 인코딩 길이가 다를 수 있는 값의 표 제외 (D1·§5) | task-4168, 이 단계의 PR |
| 2단계 | wire 측정기와 preview (D4) | 1단계 배포 뒤 |
