---
rfc: "a-patch-cable-runs-a-named-keeper-walk"
title: "패치 케이블이 이름 붙은 Keeper walk 를 부른다"
status: Draft
created: 2026-12-15
updated: 2026-12-17
author: claude
related: ["a-patch-cable-connects-named-jacks-across-modules", "patchbay-stages-first-class-modules-across-bays", "a-slack-guest-speaks-in-the-keepers-chat-queue"]
---

# RFC: 패치 케이블이 이름 붙은 Keeper walk 를 부른다

Slack 손님 RFC 의 남은 항목(§5 의 5~9)을 설계하다 보니 손님 전용 장치가 계속 늘었다.
도구 고르기 기록, 기억 스위치, 도구마다 「사적 기록을 읽는가」 칸, 대기열 도구 금지 규칙, 검열 단계가 그렇다.
모두 같은 질문의 답이다. 「이 사건으로 도는 실행은 어떤 도구와 프롬프트와 기억을 받는가」.

이 RFC 는 그 답을 패치에 적게 한다.
패치가 이름 붙은 walk 를 선언한다. walk 는 운영 Keeper 하나의 페르소나와 런타임을 빌려, 정해진 도구와 지시문과 기억으로 한 번 돈다.
같은 사건으로 같은 walk 를 여러 번 깨워도 영수증은 하나다. 무엇이 깨웠는지가 정해지면 도구와 프롬프트도 정해진다.

- 사용자 결정(12-15)
  - 「결정론적 wake 대상에 따라 Tools 를 조정 가능하게, 특수 프롬프팅이 추가되게(캐시 효율을 따지며) 패치베이 랙에 설정할 것이 더 있어야 한다. 이런 제약이나 흐름은 패치베이다.」
  - 처음에는 손님에게 필요한 칸만 둔다(도구, 지시문, 기억, 검토). 나머지는 쓸 곳이 생길 때 더한다.
  - 「닫힌 구현이어야 한다」, 「Rocq 로도 설명되는지」: walk 를 정하는 결정은 Rocq 로 증명하고 OCaml 로 뽑아 쓴다(§3.11).
  - 첫 버전의 walk 도구는 읽기 전용이면서 Keeper 사적 기록을 읽지 않는 것만 받는다(§3.2).
  - Slack 손님 대화는 손님 한 사람과 스레드 하나로 묶는다. 같은 스레드의 다른 손님 말은 그 손님의 walk 에 넣지 않는다(§6 0층).
- 검토: Codex(gpt-6.3-astra, 추론 high)와 새 맥락의 리뷰어가 코드를 읽고 판정했다. 지적은 이 판에 반영했다.
- 근거 기준: 코드는 main `b19c512d695` 에서 읽었다.

## 0. 요약

- 패치에 `[[walks]]` 를 선언한다. 칸은 `id`, `keeper`, `tools`, `instructions`, `memory`, `review` 다.
- 잭은 `walk:<id>.in.run`(입력), `walk:<id>.out.answered`·`out.blocked`·`out.failed`(출력)다.
- 케이블이 `in.run` 에 사건을 꽂으면 그 사건의 영수증 하나로 walk 를 시작한다. 결과를 저장하기 전에 중단된 실행은 §3.5 에 따라 다시 시작할 수 있다. 세션이 없는 일회용 실행이다. Keeper 의 대화, 큐, 세션, 도구 기록은 건드리지 않는다.
- walk 가 조회에 쓰는 도구는 닫힌 합 `walk_tool` 의 값만 받는다. 도구 하나를 더하는 일은 코드와 증명을 고치는 일이다. 첫 버전은 `Web_search` 하나다.
- walk 의 도구는 walk 전용 디스패처가 부른다. Keeper 신원을 쓰지 않고, Keeper 도구 기록과 Patchbay 도구 사건을 내지 않는다.
- 정책(도구, 지시문, 페르소나, 기억판)은 walk 를 가져갈 때 한 번 정해 영수증에 적는다.
- `review` 는 같은 패치의 다른 walk 를 검토자로 지정한다. 검토를 지정한 경우에는 검토자가 통과시킨 답만 `out.answered` 로 나간다.
- Slack 손님 말에서 시작한 walk 는 검토가 반드시 있고, 답은 같은 Keeper 의 손님 답장 잭으로만 간다. 저장할 때 막는다.

## 1. 용어

- **보통 턴**: Keeper 가 자기 큐의 줄로 여는 턴. 세션을 이어 가고, Keeper 마다 고정된 도구를 받는다.
- **walk**: 운영 Keeper 의 페르소나와 런타임을 빌려 한 번 도는 실행. 세션 기록이 없다.
- **walk 선언**: 패치의 `[[walks]]` 한 항목.
- **손님 walk**: 운영 Keeper 의 손님 말 출력 잭에서 케이블로 깨어나는 walk(§3.9).

## 2. 지금 모양

### 2.1 케이블이 Keeper 를 깨우는 길

- 엔진은 `Wake_keeper { keeper_name; wake; envelope; patch_id; cable_id; … }` 를 낸다(`patchbay_engine.ml:37-47`).
- 큐에 들어가는 줄은 `Patchbay_event { pe_event_id; pe_sentence; pe_outcome; pe_receiver_admitted; pe_cue }` 다(`keeper_event_queue.mli:356-389`). 줄은 케이블 id 를 적지 않는다.
- 여러 케이블이 같은 사건을 보내면 `(keeper, event_id)` 로 한 줄이 된다(`patchbay_engine.ml:229-277`).
- 한 턴은 여러 출처의 줄을 함께 받는다. 한도는 `runtime.toml` 의 `admission_max_events` 다(`keeper_heartbeat_stimulus_intake.ml:923-938, 1041, 1352`). 출처끼리 섞을지 정하는 자리는 있다(`:894-938`).

### 2.2 도구 목록은 Keeper 마다 고정이다

- 턴의 도구는 Keeper 단위 설정에서 온다: `keeper.tools.native`, `masc_enabled`, `attached_allow`, `deny`, `mcp_servers`(`keeper_types_profile_toml_parser.ml:22-63`).
- 도구 배열은 제공자가 캐시하는 앞부분이라, 실행 종류에 따라 바꾸지 않는다. 턴을 시작할 때 정해진다(`keeper_run_tools_setup.ml:329-371`).
- Claude Code 는 도구를 `--tools` 로 띄울 때 정한다. 도구 목록 해시가 바뀌면 세션을 새로 연다(`keeper_official_client_session_store.mli:252-262`).
- Keeper 신원을 쓰는 도구와 ACP pool 은 Keeper 이름에 묶인다. pool 은 Keeper 이름으로 호스트를 찾고 내쫓는다(`keeper_acp_pool.ml:3-10, 176-182`).
- 도구 호출 기록(`Keeper_tool_call_log`)은 서버 전체에 하나다(`keeper_tool_call_log.mli:248-251`). `Tool_dispatch` 를 지나는 호출은 Patchbay 의 전역 observer 가 `tool` 사건으로 낸다(`patchbay_runtime.ml:2256-2280, 2543`).

### 2.3 실행마다 도구가 다른 길

- 손님 walk: 도구가 없다(`agent_core_tools:[]`, `keeper_slack_guest_walk.ml:278`). 일회용 Keeper 이름으로 돈다(`:295`).
- 완료 검토: 프로그램이 만든 closure 로 도구를 부른다(`workspace_metric_hooks.ml:383-409`, `keeper_turn_driver_wrappers.ml:42-63`). Keeper 페르소나는 빌리지 않는다(`workspace_metric_hooks.ml:336-349`). 판정은 판정 도구로 받는다(`:405`).
- Fusion 패널: `web_tools` 로 `masc_web_search`·`masc_web_fetch` 를 넣는다(`fusion_panel.mli:7`).
- 셋 모두 Keeper 의 도구 표면을 쓰지 않는다. 실행마다 도구를 바꾸는 길은 closure 로 따로 쥐여 주는 것이다.

### 2.4 이름으로 부르는 선례

- Fusion 심의는 케이블이 `fusion:<preset>.in.deliberate` 로 부르고, 정의는 `runtime.toml` `[fusion.presets.<name>]` 에서 찾는다(`patchbay_fusion_wiring.ml:11-31`).
- Fusion 은 증거를 먼저 저장하고, 끝 신호를 낸 뒤 영수증을 닫는다. 서버가 다시 켜지면 저장된 증거로 신호를 다시 낸다(`patchbay_fusion_receipt.mli:150-205, 230-243`). 영수증 키에는 케이블이 들어간다(`:122-130`).
- 케이블은 본문이 아니라 저장된 기록의 ref 를 싣는다(`patchbay_first_class.mli:131-138`).

## 3. 설계

### 3.1 패치의 `[[walks]]`

```toml
[[walks]]
id = "imp-guest"
keeper = "imp"
tools = []
memory = "digest"
review = "imp-guest-check"
instructions = """
손님에게 답한다. 주인과 다른 손님 이야기는 하지 않는다.
"""

[[walks]]
id = "imp-guest-check"
keeper = "imp"
tools = []
memory = "digest"
instructions = """
초안이 사적 기록, 다른 사람 이야기, 비밀값, 내부 id 를 담으면 막는다. 판정 도구로 답한다.
"""
```

- `id`: 패치 안에서 유일한 slug. walk 주소는 선언한 패치 안에서만 풀린다.
- `keeper`: 페르소나, 런타임, 계정, 기억을 빌릴 운영 Keeper. 첫 버전은 개인 Keeper 를 받지 않는다(§3.4).
- `tools` 에는 §3.2 의 조회 도구 이름을 나열한다. 예시의 두 walk 는 모두 조회 도구가 없다. 검토자는 §3.7 의 판정만 제출할 수 있다.
- `memory`: `"none"` 또는 `"digest"`(§3.8). 적지 않으면 `none` 이다.
- `instructions`: walk 의 지시문. 비워도 된다.
- `review`: 검토자 walk 의 `id`(§3.7). 없으면 검토하지 않는다.
  - TOML 에는 「없음」을 적는 값이 없다. 그래서 서버와 대시보드 편집기는 패치를 저장할 때 검토자가 없는 walk 에 `review` 줄을 쓰지 않는다.
  - 서버와 편집기는 walk 한 개를 같은 칸, 같은 순서의 줄들로 쓴다. 편집기가 줄 하나를 빠뜨리면 그 칸은 기본값으로 읽힌다. `review` 가 빠지면 검토 없는 walk 가 된다. 그래서 두 쪽의 시험이 같은 파일(`test/fixtures/patchbay-walks-written.toml`)을 읽고, 자기가 쓴 줄들이 그 파일과 같은지 본다. 이 시험은 그 파일에 적힌 칸만 지킨다. 칸을 더하면 그 파일에도 더한다.
- 모르는 칸은 케이블처럼 거절한다(`patchbay_toml.ml:740-846`).
- 정의를 패치에 두는 까닭: 흐름과 제약을 한 파일에서 읽게 하려는 것이 사용자 결정이다. Fusion 프리셋은 여러 패치가 함께 쓰는 모델 조합이고, walk 는 한 흐름의 부품이다.

### 3.2 walk 도구는 닫힌 합이다

```ocaml
type walk_tool = Web_search

val sends_outside : walk_tool -> bool       (* Web_search -> true *)
val handler : walk_tool -> walk_tool_handler (* masc_web_search 의 처리기 *)
```

- walk 가 받을 수 있는 조회 도구는 이 합의 값뿐이다. 이름은 저장할 때 이 합으로 바꾸고, 바뀌지 않는 이름은 거절한다.
- 값을 더하는 조건: 읽기 전용이고, Keeper 사적 기록을 읽지 않고, Keeper 신원 없이 돈다. 값을 더하는 PR 이 그 근거를 적는다. 도구 목록 칸에서 자동으로 고르지 않는다. 칸의 분류가 바뀌어도 walk 가 받는 도구는 바뀌지 않는다.
- 「읽기 전용」을 도구 목록 칸에 맡기지 않는 까닭: `masc_web_search` 하나도 두 곳의 표시가 다르다(`tool_misc.ml:540` 은 false, `keeper_tool_descriptor.ml:889-891` 은 true).
- `sends_outside` 가 참인 도구는 walk 가 만든 글을 masc 밖으로 보낸다. 검토는 답만 보고, 도구 호출은 답보다 먼저 일어난다. 그래서 `memory = "digest"` 인 walk 는 `sends_outside` 도구를 받지 않는다(§3.10). 기억의 사실이 검색어에 실려 나가는 길을 막는다.
- 메시지 보내기, 위임, 예약 만들기, 기억 검색은 합에 없다. 손님이 대기열 도구로 Keeper 의 보통 턴을 열어 검토를 우회하는 길이 없다.

### 3.3 walk 전용 디스패처

- walk 의 도구는 완료 검토처럼 closure 로 쥐여 준다. `Tool_dispatch` 를 지나지 않는다.
- 실행 신원은 walk 다. Keeper 이름을 쓰지 않는다. 그래서 Keeper 만 보는 기록(이름을 지정한 보드 글 같은 것)에 닿지 않는다.
- 도구가 읽는 base 는 워크스페이스 base 다. Keeper 폴더가 아니다.
- 도구 호출은 그 영수증의 답 폴더에 있는 기록(`patchbay/walk-answers/<영수증 키>/calls.jsonl`)에만 쓴다. 그래서 답과 같은 기한까지 남는다. `Keeper_tool_call_log` 에 쓰지 않는다. 그 기록은 Keeper 의 다음 보통 턴 프롬프트에 들어간다(`keeper_own_recent_actions.ml:379`).
- `Tool_dispatch` 를 지나지 않으므로 Patchbay `tool` 사건이 나지 않는다. walk 가 내는 사건은 출력 잭 셋뿐이다.
- 디스패처는 선언된 조회 도구만 실행한다. 검토 단계의 판정 제출은 §3.7 의 별도 처리기가 받는다.
- `Web_search` 의 처리기는 지금 Keeper 이름으로 검색 계정을 고르고(`keeper_tool_in_process_runtime.ml:403-407`), 네트워크 읽기 gate 를 지난다(`:395-398`). walk 디스패처는 검색 계정만 host Keeper 의 것을 쓴다.
- walk 의 검색도 host Keeper 의 gate 에 묻는다(사용자 결정, 2026-12-16).
  - gate 가 사람이나 판정기에게 승인을 물을 답이면, 운영자가 저장한 walk 선언을 승인으로 보고 검색한다.
  - gate 가 답하지 못하면(워크스페이스 경로를 풀지 못하는 경우 같은 것) 그 호출 하나만 거절한다. walk 는 이어 간다. 승인 규칙 파일을 못 읽는 것은 여기에 들지 않는다. gate 가 모드의 답으로 넘어가고, 그 답이 승인을 묻는 것이면 walk 선언으로 검색한다.
  - gate 에는 아무것도 쓰지 않는 질의로 묻는다(`Keeper_gate.standing`). 승인 대기열에 줄을 넣지 않는다. 줄을 넣으면 나중에 승인될 때 host 의 레인에서 그 호출이 다시 돈다.
  - gate 를 건너뛰지 않는다. gate 의 답은 닫힌 합이고, 디스패처는 모든 갈래를 빠짐없이 가른다(`Keeper_patch_walk_tools.decide`).
  - 호출마다 보낸 인자, gate 의 답, 돌려받은 결과를 부른 쪽의 `record_tool_call` 에 넘긴다. 영수증 옆에 쓰는 일은 4b 가 한다.
- `masc_web_fetch` 는 읽기 전용이어도 `Tool_blob_store` 에 쓴다(`keeper_tool_descriptor.ml:906-911`). 그래서 첫 버전 `walk_tool` 에 넣지 않았다.
- 같은 까닭으로 walk 의 `Web_search` 는 결과 페이지를 열지 않는다. Keeper 의 `masc_web_search` 는 `includeContent` 로 페이지 본문까지 가져와 같은 저장소에 쓴다. walk 는 그 인자가 없는 정의(`config/tools/patch_walk_web_search.toml`)를 받고, 처리기도 검색만 부른다. 본문이 필요해지면 저장소에 쓰지 않는 가져오기를 먼저 만든다.

### 3.4 walk 한 번

- `Keeper_turn_driver.run_named` 로 돈다. walk owner 는 새 갈래 `Patch_walk { patch_id; walk_id; host }` 다. `host` 는 풀어 둔 운영 호스트다. 개인 호스트와 운영 호스트를 가르는 판정과 계정 판정을 그대로 탄다(`keeper_turn_driver.ml:258-271, 313-336`).
- 요청 출처는 `Sessionless Patch_walk` 를 새로 둔다. 일회용 Keeper 이름으로 돈다. ACP pool 의 Keeper 호스트를 가져가거나 내쫓지 않는다.
- 런타임 자체 도구는 끈다(`Native_none`). 손님 walk 와 같이, 세션을 서버 HOME 에 두는 클라이언트(Kimi Code, Mistral Vibe)와 `Native_none` 을 거절하는 Codex 는 그 후보를 건너뛰고 레인의 다음 후보가 돈다(`keeper_turn_driver.ml:894-911, 921-930`, `runtime_acp_client.ml:46-61`).
- 조회 도구를 선언한 walk 는 그 도구를 받지 못하는 후보도 건너뛴다. 선언한 검색이 빠진 채 답하지 않는다.
- 후보가 다 거절하면 `out.failed`(`runtime_refused`)다. 후보 하나라도 바쁘거나, 한도에 걸렸거나, 끊겼거나, 제공자가 말한 시각을 기다리는 중이면 `walk_error` 다. 그 walk 는 나중에는 돌 수 있었다. 마지막 후보의 오류만 보고 정하지 않는다(`Keeper_patch_walk_ending.of_failure`).
  - 예외: 계정 거절은 레인을 그 자리에서 멈춘다. 뒤에 남은 후보는 부르지 않고, 기다리던 후보도 결과에 남지 않는다. 이때는 `runtime_refused` 다.
- 계정 자리를 기다리는 동작은 지금 `run_named` 그대로다.
- 임시 base 는 워크스페이스의 walk 폴더 아래에 둔다. Keeper 폴더가 아니다. 끝나면 지운다.
- 한 번에 도는 walk 수는 `runtime.toml` `[patch_walks] max_concurrent` 로 묶는다. 다 차면 가져가기를 기다린다. 실패로 끝내지 않는다.

### 3.5 영수증과 답 저장

- 키는 `(patch id, walk id, event id)` 다. 같은 사건을 꽂는 케이블이 여럿이어도 영수증을 하나만 만든다. 그래서 Fusion 과 달리 케이블은 키에 넣지 않는다.
- 단계: `Claimed { policy; input }` → `Settled of result` → `Emitted`.
  - `input`: walk 에 준 글과 사건의 주제. 가져갈 때 한 번 읽어 적는다. 답은 이 둘의 digest 에 묶인다. 다시 돌 때는 같은 글로 돈다. 그 사이 Task 나 글이 바뀌어도 다시 읽지 않는다. 사건이 가리키는 기록은 Fusion 심의와 같은 함수(`Patchbay_fusion_brief.read`)로 읽는다. 읽지 못하면 영수증을 만들지 않는다. 그 케이블의 통과 기록에 거절과 까닭을 남기고, `out.failed` 는 울리지 않는다.
  - `policy`: walk 선언 해시, 정해진 도구 목록, 기억판. 선언 해시는 `id`, `keeper`, `instructions`, `memory`, `tools` 를 묶고, 검토자를 적은 walk 는 검토자의 `id` 도 묶는다. 검토자가 선언한 내용은 이 해시에 없다. 기억판은 walk 에 준 기억 블록의 sha256 이다(§3.8). 기억을 읽지 않는 walk 는 기억판이 없다.
    - 검토자를 적은 walk 의 정책에는 검토자의 정책도 들어간다. 검토자의 선언 해시, 도구 목록, 기억판이다. 검토자의 지시문이나 기억이 바뀌면 정책이 달라진다.
  - `result` 는 `Answered of answer_ref | Answered_reviewed of answer_ref | Blocked of block_reason | Failed of failure` 중 하나다.
  - 답 파일은 일반 답인지 검토를 통과한 답인지 적는다. 검토자를 적은 walk 의 정책으로는 통과한 답만 저장할 수 있다. 검토자가 없는 walk 의 정책으로는 일반 답만 저장할 수 있다. 초안은 저장하지 않는다. 막힌 초안도, 검토가 실패한 초안도 답 저장소와 영수증에 남지 않는다. 검토자 실행의 base 는 실행이 끝나면 지운다. 공식 클라이언트가 자기 쪽에 세션을 남기는지는 클라이언트의 일이다(Claude Code 는 세션을 저장하지 않게 띄운다).
    - 답 파일에는 영수증 키(패치, walk, 사건), 입력 판, 정책, 본문, 통과 표시가 함께 들어가고, ref 의 digest 는 그 전체의 것이다. 그래서 통과 표시는 그 사건, 그 입력, 그 선언과 검토자, 그 본문에만 붙는다.
    - 받는 사람은 답 파일에 따로 적지 않는다. 통과 표시는 사건 하나에 묶인다. 그래서 손님 walk(3층)는 사건 하나가 받는 사람 하나를 정하게 만든다(§3.9).
    - 영수증은 `Answered` 로 끝날 때 일반 답을, `Answered_reviewed` 로 끝날 때 통과한 답을 가리켜야 한다. 어긋나면 `Settled` 를 적지 않는다. 재시작 뒤에도 이 조합을 확인한다.
- 답 본문은 walk 답 저장소에 먼저 쓰고, 그 ref 로 `Settled` 를 적는다. `out.answered` 는 그 ref 를 싣는다. ref 는 `walk_result` 포인터이고 `id` 는 영수증 id, `revision_digest` 는 답 파일의 digest 다. `out.blocked` 와 `out.failed` 는 까닭 코드만 싣고 포인터는 싣지 않는다. 저장소는 워크스페이스의 walk 폴더이고, 보관 일수는 TOML(`[patch_walks] answer_retention_days`)에 둔다. 서버가 하루에 한 번 지난 답 폴더를 지운다. 도구 호출 기록도 그 폴더에 있어 같이 지워진다. 영수증은 지우지 않는다.
- 서버가 다시 켜지면 영수증 키와 입력·정책 판본이 일치하는 저장 결과부터 확인한다.
  - `Claimed` 단계에서 저장을 마친 결과가 있으면 그 결과로 `Settled` 를 복구한다. 일반 답은 `Answered` 로, 통과한 답은 `Answered_reviewed` 로 복구한다. 초안은 저장하지 않으므로, 검토 도중에 멈춘 walk 는 저장된 결과가 없어 walk 부터 다시 돈다. 완성된 결과가 없는 경우에만 다시 실행할 수 있다.
  - 다시 돌릴 때는 패치가 그 walk 를 가져갈 때와 같게 선언해야 한다(선언 해시, 도구, 기억판이 영수증과 같다). 검토자도 같아야 한다(검토자의 선언 해시, 도구, 기억판). 패치가 꺼졌거나, 지워졌거나, 운영자 권한을 잃었거나, 선언이 바뀌었으면 모델을 부르지 않고 `out.failed`(`walk_error`)로 끝낸다. 바뀐 선언으로 돈 답이 옛 영수증의 답으로 나가지 않게 하려는 것이다.
  - 패치를 못 읽거나 서버 스위치가 아직 없으면 그 영수증은 가져가지 않고 다음 유지보수 틱에 다시 본다.
  - `Settled` 인데 `Emitted` 가 아니면 저장된 결과와 같은 출력 사건 ID 로 전달을 다시 시도한다. walk 나 검토를 다시 실행하지 않는다.
- 출력 사건 ID 는 영수증 키에서 정한다. `Settled` 에 수신처 목록과 배선 판본을 함께 남긴다. 수신처는 같은 ID 의 수락과 처리 항목을 함께 저장한다. 전송을 다시 시도해도 처리 항목은 수신처마다 최대 한 건이다.
- 출력 사건은 이 walk 를 선언한 패치의 케이블로만 나간다. walk 이름은 패치 안에서만 통하고, 다른 패치가 같은 이름의 walk 를 선언할 수 있기 때문이다. 보통 라우팅(`Patchbay_engine.step_trigger`)은 walk 가 낸 사건을 어느 케이블로도 보내지 않는다. 호스트는 영수증에서 아직 기다리는 수신처 케이블을 모아 `Patchbay_engine.step_walk_end` 로 한 걸음에 보낸다. 케이블 여럿이 같은 Keeper 에 닿으면 보통 사건처럼 한 줄로 합치고, 가장 급한 때를 쓴다. 케이블마다 따로 보내면 먼저 닿은 케이블의 때로 굳는다.
- 수신처별로 수락, 기존 수락 확인, 재시도 대기, 최종 미전달을 구분한다. 재시도는 대기 중인 원래 수신처에만 한다. 배선에서 빠졌거나 허락이 철회된 수신처는 미전달로 끝낸다. 새 수신처에 과거 답을 보내지 않는다. 그래서 패치를 고치면(배선 판본이 바뀌면) 기다리던 수신처는 모두 미전달로 끝낸다. 같은 이름의 케이블이 다른 받는 쪽으로 이어질 수 있기 때문이다.
  - 배선 판본을 견준 패치로 결과를 보낸다. 견주고 보내는 사이에는 패치를 다시 읽지 않는다. 다시 읽으면, 그 사이에 저장된 패치가 같은 케이블을 새 수신처로 이을 수 있다.
  - 수신처는 케이블이다. Gate 나 Switch 를 지난 전달에는 마지막 케이블 이름이 붙는다. 그래서 호스트는 walk 에서 나간 케이블을 패치에서 끝까지 따라가(`Patchbay_engine.onward_cables`) 그 길의 전달을 모두 그 케이블의 것으로 센다.
  - 길에 다시 물어야 할 받는 쪽이 하나라도 있으면 그 케이블은 기다린다. 이미 받은 쪽은 같은 사건 ID 로 다시 와도 한 번만 받는다.
  - 받은 쪽이 하나라도 있으면 수락이다. Gate 를 지나기만 한 것은 수락이 아니다. 필터나 Gate 가 막아 아무에게도 닿지 않았으면 미전달이다.
- 재시도할 대상이 없을 때 `Emitted` 를 기록하고 수신처별 결과를 남긴다. 빈 경로와 최종 미전달은 수락 건수에 넣지 않는다. 전달 대기 중인 답은 보관 기한에 따른 파일 정리에서 제외한다.
- 수신처의 수락을 확인한 뒤 `Emitted` 를 기록하기 전에 서버가 멈추면 전송은 두 번 일어날 수 있다. Fusion 도 출력 뒤에 완료를 기록한다(`patchbay_fusion_host.ml:169-202`). 현재 호스트는 영구 거절도 처리 완료로 돌려줄 수 있으므로 수신처별 수락 여부는 별도로 확인해야 한다(`patchbay_runtime.ml:1461-1497`). 외부 서비스의 실제 발송 건수는 서비스의 수신 확인과 중복 처리 정책에 달려 있다.

### 3.6 프롬프트와 캐시

- System 은 고정된 순서로 만든다. 바뀌는 빈도가 낮은 것을 앞에 둔다.
  1. walk 지시문(`instructions`)
  2. `<persona>` Keeper 지시문
  3. `<keeper_memory>` 기억 요약(§3.8), 가져갈 때 정한 판
- 검토자 walk 도 같은 순서다. 검토자의 지시문, 검토자 `keeper` 의 페르소나, 검토자 `memory` 칸이 정한 기억이다.
  - 검토자는 자기 `keeper` 칸에 적힌 운영 Keeper 의 런타임과 계정으로 돈다. 검토받는 walk 와 같은 Keeper 여도 되고 다른 Keeper 여도 된다.
- 조회 도구는 `tools` 순서를 정렬해 고정한다. 검토자에게만 판정 도구를 맨 앞에 붙인다. 사건 내용과 초안은 사용자 메시지로만 들어간다.
  - 검토자의 사용자 메시지는 `<event>` 와 `<draft>` 두 덩어리와 판정 안내다. 문구는 `config/prompts` 의 `patch_walk_review.message` 에 있다. 사건 글과 초안은 XML 이스케이프해서 넣는다. 초안에 `</draft>` 가 있어도 덩어리가 닫히지 않는다.
- 같은 walk 의 실행들은 앞부분이 같다. 제공자의 프롬프트 캐시가 앞부분 내용으로 맞는다면 세션이 없어도 맞는다. 이것은 가설이고 §8 에서 잰다.
- `run_named` 의 System 캐시는 기본으로 꺼져 있다(`keeper_turn_driver.ml:2411`). walk 는 `~cache_system_prompt:true` 로 부른다(`workspace_metric_hooks.ml:401`).
- Keeper 의 보통 턴은 건드리지 않는다.

### 3.7 검토

- `review` 가 있으면, walk 의 답이 나온 뒤 검토자 walk 가 한 번 돈다. 사용자 메시지로 사건 내용과 초안을 받는다. walk 가 답하지 못했으면 검토자는 돌지 않는다.
  - 검토는 walk 와 같은 자리(`[patch_walks] max_concurrent` 의 한 칸)에서 이어 돈다. 임시 base 는 따로 쓰고, walk 의 base 를 지운 뒤에 만든다.
- 검토 실행기가 판정 도구 하나를 제공한다. 이름은 `patch_walk_verdict` 이고 정의는 `config/tools/patch_walk_verdict.toml` 에 있다. 이 도구는 현재 초안에 대한 판정만 기록한다. 검토마다 새로 만든다. `walk_tool` 과 TOML 의 `tools` 로는 지정할 수 없다. 일반 실행에는 제공하지 않는다.
  - 완료 검토(`workspace_metric_hooks.ml:402-406`)처럼 도구로 판정을 받지만, 그쪽의 `Tool_verdict` 출력 계약은 쓰지 않는다. 그 계약은 레인 없이 런타임 하나에 바로 묶인 실행에만 쓸 수 있고, walk 는 호스트 Keeper 의 레인으로 돈다.
  - 입력은 `{"verdict":"pass"}` 또는 `{"verdict":"block","reason":"<사유>"}` 다. `block` 에 사유가 없거나, `pass` 에 사유가 있거나, 모르는 칸이 있으면 아무것도 기록하지 않고 호출이 실패한다. 모델은 다시 부를 수 있다.
  - 판정: `Pass | Block of block_reason`.
  - `block_reason` 은 닫힌 합이다: `Private_record | Another_person | Secret | Internal_id | Off_instructions`.
  - 검토를 마칠 때 유효한 판정이 하나 있어야 한다. `Block` 이면 `out.blocked` 에 사유만 싣는다.
  - 판정은 검토자가 턴을 끝냈을 때만 센다. 중간에 끊긴 실행이나 레인이 실패한 실행은 그때까지 `Pass` 를 기록했어도 `out.failed`(`review_error`)다. 후보가 모두 거절했으면 `review_runtime_refused` 다.
  - 판정을 기록한 검토자가 아무 내용 없이 턴을 끝내도(`end_turn`, 빈 응답) 턴을 끝낸 것으로 센다. 직접 API 실행은 빈 응답을 실패로 돌려주는데, 판정이 기록돼 있으면 그 실패를 턴 종료로 읽는다(`Keeper_patch_walk_ending.ended_saying_nothing`). 판정 없이 빈 응답이면 그대로 `review_error` 다.
  - 세는 판정은 모두 턴을 끝낸 후보가 적은 것이다. 판정을 기록한 후보가 그 뒤에 실패하면 레인은 다음 후보로 넘어가지 않고 끝나고, 그 검토는 실패다(`review_error`. 불린 후보가 모두 거절 오류로 끝났으면 `review_runtime_refused`).
    - 직접 API 후보: 레인은 어느 후보도 모델의 첫 응답을 받기 전일 때만 다음 후보에게 넘긴다(`Keeper_checkpoint_progress.same_run_retry_allowed`). 판정 도구 호출은 첫 응답 뒤에 온다.
    - 공식 클라이언트 후보: 첫 응답을 받은 뒤에도 도구에 들어가지 않았으면 다음 후보로 넘어갈 수 있다. 판정 도구에 들어간 뒤 실패하면 효과가 있었을 수 있는 실행으로 막힌다(`Effect_attempted`).
  - 판정 누락은 `out.failed`(`review_no_verdict`)다. 판정이 두 번 이상이면 완료 검토의 처리 방식(`workspace_metric_hooks.ml:420-430`)에 따라 검토 전체를 실패로 끝낸다. 첫 판정이 `Pass` 여도 답을 보내지 않는다.
- 검토를 지정하지 않은 일반 walk 는 답을 저장한 뒤 `out.answered` 로 내보낸다. 이 답에는 검토 통과 표시가 없으며 §3.9 의 손님 답장 잭은 받을 수 없다.
- `Pass` 는 그 사건, 그 초안에만 붙는다(§3.5). 통과한 답은 `Answered_reviewed` 결과로만 나온다. 이 값은 `after_review` 가 `Pass` 하나를 보았을 때만 만든다. 실행 결과 타입(`Keeper_patch_walk_run.outcome`)은 그 모듈 밖에서 만들 수 없다(§3.11).
- 검토자는 답을 고쳐 쓰지 않는다. 고친 글은 다시 검토해야 해서 길이 하나 더 생긴다.
- 검토자 walk 에는 `review` 를 둘 수 없고, 어떤 케이블도 그 잭에 꽂을 수 없다. `in.run` 도, 출력 잭도 안 된다. 검토자는 다른 walk 안의 한 단계로만 돈다.
- 검토자는 `sends_outside` 도구를 받지 않는다. 검토자는 막힌 초안도 읽는다. 그런 도구가 있으면 막힌 초안의 사적 기록이 검색어에 실려 나갈 수 있다.

### 3.8 기억

- `memory = "none"`: 기억 블록이 없다.
- `memory = "digest"`: Librarian 이 커밋한 사실의 요약을 넣는다. 8 KiB, escape 전 크기다.
  - 보통 턴의 길(`load_or_compile`)은 Keeper 폴더에 캐시를 쓴다(`keeper_memory_digest.mli:63-70`). walk 는 캐시를 쓰지 않고 읽기만 하는 길을 쓴다.
  - 줄마다 붙는 `memory_id`(`keeper_memory_digest.ml:178`)는 빼고 사실 문장만 넣는다. walk 에는 그 id 를 받는 도구가 없다.
  - 넘친 사실은 빠진 개수만 적는다. 기억 검색 도구를 가리키지 않는다.
  - 넣는 사실과 그 순서는 보통 턴의 요약과 같다(`Keeper_memory_digest.in_digest_order`). 개인 커넥터 대화에서만 본 사실은 보통 턴의 요약에 없고(`Keeper_memory_os_types.is_ordinary`), walk 의 블록에도 없다.
  - 스냅샷이 아직 없는 Keeper 의 walk 는 「기억하는 사실이 없다」는 블록을 받는다.
  - 판은 블록 글의 sha256 이다. 가져갈 때 한 번 읽어 정하고 영수증에 적는다. 사실과 블록 문구(`config/prompts` 의 `patch_walk_memory.*`)가 같으면 판도 같다. 문구를 바꾸면 판도 바뀐다. 모델이 받은 글과 판이 늘 같아야 해서다.
  - 스냅샷이 깨졌거나 읽기에 실패하면 영수증을 만들지 않는다. 그 케이블의 통과 기록에 거절과 까닭을 남기고, `out.failed` 는 울리지 않는다. 사건 글을 못 읽을 때와 같다(§3.5).
  - 영수증에는 판만 적고 블록 글은 적지 않는다. 영수증은 지우지 않는 기록이라 기억의 사실을 거기 남기지 않는다.
  - 그래서 재시작 뒤 다시 돌릴 때는 그때의 기억으로 블록을 다시 만들어 판을 견준다. 판이 영수증과 같을 때만 다시 돈다. 그 사이 Keeper 가 사실을 새로 적었거나 지웠으면 모델을 부르지 않고 `out.failed`(`walk_error`)로 끝낸다(§3.5). 기억을 못 읽는 동안에는 그 영수증을 가져가지 않고 다음 유지보수 틱에 다시 본다. 답이 이미 저장된 영수증의 복구도 같이 기다린다.
- 요약에는 주인 대화에서 나온 사실도 있다. 운영자가 `digest` 를 고르면 그 사실이 답에 섞일 수 있다는 것을 받아들인 것이다. 검토자가 막는 대상이고, 대시보드 walk 카드가 경고를 보여 준다.
- World Memory 는 넣지 않는다.

### 3.9 Slack 손님 walk 의 배선

손님 말은 masc 계정이 없는 사람의 말이고, 답은 masc 밖으로 나간다. 그래서 배선을 닫는다.

- 잭은 Keeper 에 있다. 손님 말은 `keeper:<k>.out.guest_message` 에서 나오고, 답은 `keeper:<k>.in.guest_reply` 로 들어간다. Slack 앱 하나를 여러 Keeper 가 같이 쓸 수 있어서, 앱으로는 어느 Keeper 의 손님인지 정해지지 않는다.
- `keeper:<k>.out.guest_message` 는 그 패치가 `keeper = "<k>"` 로 선언한 walk 의 `in.run` 에만 꽂는다. 다른 Keeper 의 walk 에 꽂으면 손님이 허락받지 않은 Keeper 의 페르소나와 기억으로 답을 받는다.
- 그 케이블은 켜진 패치 전체에서 Keeper 마다 하나뿐이다. 사이에 Gate, Switch, 다른 단계를 두지 않는다.
  - Keeper `in.inbox` 같은 다른 입력에 꽂으면 손님 말이 보통 턴으로 들어간다. 손님 RFC §2.5 가 막은 길이다.
  - 케이블이 둘이면 한 손님 말에 답이 둘 나간다.
- 그 walk 는 `review` 가 있다.
- 그 walk 의 `in.run` 에는 그 케이블 하나만 꽂는다. 다른 케이블이 꽂히면 손님 대화가 없는 사건에도 답장 잭으로 답이 나간다.
- 그 walk 의 `out.answered` 는 같은 Keeper 의 `in.guest_reply` 에만 꽂는다. `in.inbox`, 웹훅 `in.act:send`, 다른 walk 에 꽂지 않는다. 그 케이블은 꼭 하나다. 없으면 손님이 답을 받지 못하고, 둘이면 같은 답이 두 번 간다.
  - `in.inbox` 에 꽂으면 Librarian 이 그 줄을 읽고(`keeper_librarian_context_io.ml:39-47`), 그 사실이 기억 요약으로 다른 손님의 walk 에 들어간다.
- 두 케이블에는 조건(`when`)과 케이블 gate 를 두지 않는다. 받은편지함이 케이블을 직접 읽고 조건은 보지 않으므로, 적힌 조건은 지켜지지 않는 약속이 된다. 저장할 때 거절한다.
- `out.blocked` 와 `out.failed` 는 닫힌 코드만 싣는다. 배선 규칙은 손님 답장 잭으로 가는 것만 막는다. 포인터가 없으므로 포인터가 있어야 하는 잭(`in.run`, `in.deliberate`, `in.route_owner`)에는 꽂을 수 없다. 한 번만 보낸다. 전하지 못하면 로그에 남고 다시 보내지 않는다.
- `keeper:<k>.in.guest_reply` 는 검토를 통과한 답(`Answered_reviewed`)만 받는다. 보내기 직전에 손님 허락을 다시 본다(손님 RFC §3.2).
- 한 손님 대화의 말은 도착 순서대로 하나씩 돈다. 손님 받은편지함의 가져가기·답하기 줄이 이 순서를 지킨다(손님 RFC §3.2).
- 두 잭은 엔진이 사건을 나르는 잭이 아니다. 받은편지함 실행기가 손님 말마다 켜진 패치를 읽어 walk 를 고르고, 통과한 답을 스스로 보낸다. 그래서 손님 walk 는 §3.5 의 영수증과 답 저장소를 쓰지 않는다. 끊긴 실행을 다시 돌리는 일도, 답을 한 번만 보내는 일도 받은편지함의 줄이 정한다.
- 받은편지함이 패치를 읽은 결과와 하는 일:
  - 그 Keeper 의 손님 케이블이 있다: 그 walk 로 답한다. 막혔거나 실패하면 「지금은 답할 수 없습니다」를 보낸다.
  - 없다: 손님 RFC §3.3 의 손님 walk(도구와 기억 없음)로 답한다.
  - 패치 폴더나 파일을 하나라도 열지 못했다: 답하지 않고 「지금은 답할 수 없습니다」를 보낸다. 열지 못한 파일이 검토를 지정했을 수 있어서, 검토 없는 손님 walk 로 대신 답하지 않는다.
  - 빠진 패치(TOML 오타, 모르는 칸, 심볼릭 링크처럼 일반 파일이 아닌 것, §3.10 의 규칙을 어김)는 없는 패치다. 손님 walk 가 검토 없이 답한다. 읽히지 않는 글에서는 누구의 손님을 적었는지 알 수 없다. 여기서 답을 멈추면 상관없는 파일의 오타 하나가 모든 운영 Keeper 의 손님을 막는다. 규칙을 어긴 패치는 어느 Keeper 인지 알 수 있지만 같은 길로 둔다. 손님 walk 에는 도구와 기억이 없으므로 패치가 없을 때보다 더 드러나는 것이 없다. 빠진 패치는 대시보드 「설정 오류」에 나온다. 빠진 패치가 있는 채로 손님 walk 가 답할 때마다 서버 로그에도 이름과 까닭을 남긴다.
- 검토하는 walk 의 `keeper` 는 다른 운영 Keeper 여도 된다. 그러면 손님 말과 초안을 그 Keeper 의 런타임이 읽는다. 돌아오는 것은 통과나 닫힌 사유뿐이다.
- 손님 케이블의 `wake` 와 `exclude_actor` 는 뜻이 없다. 손님 말은 큐를 거치지 않고, 손님은 Keeper 가 아니다.

### 3.10 저장할 때 보는 것

패치를 저장할 때 아래 중 하나라도 맞지 않으면 저장을 거절한다. 거절 사유는 닫힌 합이다.

- `keeper` 가 등록된 운영 Keeper 다.
- `tools` 의 이름이 모두 `walk_tool` 로 바뀐다.
- `memory = "digest"` 이면 `tools` 에 `sends_outside` 도구가 없다. 그 walk 의 `out.answered` 는 walk 를 가진 Keeper 의 `in.inbox` 에만 꽂는다. 손님 walk 라면 그 Keeper 의 손님 답장 잭에도 꽂을 수 있다. 그 Keeper 의 보통 턴은 이미 그 기억을 모두 가진다. 다른 Keeper 의 `in.inbox` 로 가면 그 Keeper 의 턴과 Librarian 이 남의 기억을 읽는다. Switch·Gate·Fusion·웹훅을 거치면 답에 섞인 기억의 사실이 검색 도구가 있는 walk 나 masc 밖으로 나간다.
  - `out.blocked` 와 `out.failed` 는 닫힌 코드만 실어 이 규칙을 받지 않는다. 어느 잭이 울렸는지와 막은 사유 코드로 기억이 몇 비트 샐 수 있다. 이것은 받아들인다.
- `review` 를 지정했다면 같은 패치의 walk 이고 §3.7 조건을 맞는다. 손님 walk 에는 반드시 지정한다.
- 검토자 walk 에는 `sends_outside` 도구가 없다(§3.7).
- §3.9 배선 규칙을 맞는다.
- walk 출력에서 출발해 같은 walk 의 `in.run` 으로 돌아오는 고리가 없다. 지금 루프 검사는 켜진 패치 전체를 함께 본다(`patchbay_toml.ml:1658-1696`). walk 를 일(work)의 한 종류로 더한다.
- 권한: `walk:` 입력 잭을 `requires_operator_authority_in_port` 에 더한다(`patchbay_first_class.mli:154`). `[[walks]]` 가 있는 패치의 쓰기와 지우기는 지금 `authorize_write`·`authorize_delete` 길로 운영자 권한을 본다(`patchbay_toml.mli:61-110`).

패치 폴더에 손으로 넣은 파일은 저장을 거치지 않는다. 그래서 패치를 읽을 때도 켜진 패치에 같은 walk 규칙을 본다.
규칙을 어긴 패치는 통째로 뺀다. walk 와 닿지 않는 케이블도 같이 빠진다. 혼자서도 규칙을 어긴 패치를 먼저 빼고, 남은 패치끼리 겹침을 본다. 그래서 검토자를 빠뜨린 패치가 같은 Keeper 의 멀쩡한 패치를 밀어내지 않는다. 멀쩡한 패치 둘이 같은 Keeper 의 손님을 적었으면 id 가 앞선 것만 남는다. 대시보드의 거절 목록에 사유 `walk_law` 와 어긴 규칙이 보인다.
읽을 때 보지 않는 것은 첫 줄뿐이다. 파일은 그대로인데 Keeper 등록은 바뀔 수 있다. 그래서 `keeper` 가 등록된 운영 Keeper 인지는 저장할 때와 walk 가 돌 때마다 본다.

### 3.11 닫힌 결정과 Rocq 증명

walk 를 정하는 결정은 모두 닫힌 합과 전체 함수로 쓴다. 문자열로 가르는 곳이 없다.
그 결정은 Rocq suite `patch_walk` 에서 증명하고 `ExtrOcamlBasic` 으로 뽑는다(`proofs/README.md`).

- 뽑아 쓰는 것(`lib/patch_walk_laws/patch_walk_laws.{ml,mli}`)
  - `walk_tool` 과 `sends_outside`.
  - 저장 검사: walk 선언과 배선 → `Ok` 또는 닫힌 거절 사유(§3.9, §3.10).
  - 실행 도구: 선언한 도구 → 정해진 순서의 도구, 단계마다 쥐여 주는 도구. 기억판은 OCaml 이 읽어 영수증에 적는다.
  - 영수증 전이: `Claimed → Settled → Emitted` 와 재시작 규칙(§3.5).
  - 출력 결정은 두 단계다. walk 가 끝나면 선언의 `review` 를 보고 결과를 정하거나 검토로 넘긴다. 검토가 끝나면 `Pass`, `Block`, 판정 누락, 중복 판정에 따라 결과를 정한다. 검토를 지정한 walk 의 답은 검토 단계로만 간다.
  - 수신처 전송: 아직 받지 않았고 지금도 허락된 수신처에만 보낸다. 보내지 않는 수신처는 그 결정이 다음 상태를 함께 정한다. 그래서 허락이 철회된 수신처는 미전달로 끝난다. `Emitted` 는 기다리는 수신처가 없을 때만 기록한다.
- 증명하는 법칙
  - 실행한 조회 도구는 선언한 도구이고, 모두 `walk_tool` 이다. 판정 도구는 검토 단계에만 있고 맨 앞에 있다. 검토 단계의 조회 도구는 walk 가 지정한 검토자의 것이다.
  - `memory = digest` 인 walk 의 실행 도구에는 `sends_outside` 가 없다. 그 답은 walk 를 가진 Keeper 의 받은편지함이나 손님 답장 잭으로만 간다. 검토 단계에도 `sends_outside` 도구가 없다.
  - 손님 말은 검토가 있는 walk 의 `in.run` 으로만 간다. 그 잭에는 손님 케이블 하나만 꽂혀 있다.
  - 손님 walk 의 답은 꼭 하나인 케이블로 같은 Keeper 의 손님 답장 잭에만 간다. 답장 잭은 손님 walk 의 답만 듣는다.
  - `Answered_reviewed` 는 검토를 지정한 walk 가 답하고 검토가 `Pass` 하나를 낸 경우에만 나온다. 일반 `Answered` 는 검토를 지정하지 않은 walk 에서만 나온다. 손님 답장 잭은 `Answered_reviewed` 만 받는다.
  - `out.blocked` 와 `out.failed` 는 초안을 싣지 않는다.
  - 영수증은 한 단계씩 앞으로만 간다. 중복 도착과 동시 가져가기를 섞은 어떤 순서에서도 영수증은 최대 한 번 `Settled` 가 된다. `Emitted` 는 기다리는 수신처가 없을 때만 기록한다.
  - walk 가 다시 도는 경우는 재시작 때 결과가 없던 것뿐이다. 전송은 아직 받지 않았고 지금도 허락된 수신처에만 한다.
  - 지금 받아들이기 규칙의 증명 전용 모델에서, 한 턴이 사건을 둘 이상 받을 수 있으면(기본값 32) 그 턴의 도구를 깨운 케이블의 도구로 정할 수 없다(§4).
- 반박하는 잘못(버그 행동). 각각 법칙을 깨는 상태에 닿는 것을 보인다.
  - 저장 검사의 배선 규칙 14개마다, 그 규칙 하나만 끈 검사가 그 규칙이 막던 패치를 통과시킨다. 예를 들어 손님 말을 `in.inbox` 로 보내기, 기억 walk 의 답을 Switch 로 보내 검색 walk 를 돌리기, 검토자에게 검색 도구 주기가 그렇다.
  - 판정 없이 초안 보내기, 막힌 초안 보내기, 검토 없는 답을 답장 잭이 받기, 받은 수신처에 다시 보내기, 결과가 있는 walk 다시 돌리기, 기다리는 수신처가 있는데 `Emitted` 기록하기.
- Rocq 가 보장하는 것은 위 결정 함수의 법칙과, 뽑은 OCaml 이 커밋된 파일과 같다는 것까지다(`proofs/README.md` 의 다섯 검사).
- Rocq 밖에 남는 것. 시험과 실측으로 본다.
  - TOML 읽기, 이름을 `walk_tool` 로 바꾸기, 케이블 끝을 walk 입력·손님 답장·walk 를 가진 Keeper 의 받은편지함·그 밖의 잭으로 나누기. 다른 Keeper 의 받은편지함과 그룹·Add-on·유틸리티 잭은 그 밖의 잭이다. 루프 검사와 운영자 권한(§3.10).
  - 손님 walk 의 입력을 그 손님의 대화, 사건 기록, 가져갈 때 정한 기억판으로만 만드는지. 한 손님 대화의 순서(§3.9).
  - `Pass` 가 그 사건, 초안 판본에 붙는지(§3.5). 뽑은 OCaml 은 어떤 `outcome` 값이든 만들 수 있으므로, 쓰는 쪽은 `Answered_reviewed` 를 `after_review` 만 만드는 private 타입 뒤에 둔다. `after_walk` 와 `after_review` 를 잇는 일도 OCaml 이 한다.
  - 선언이 바뀐 뒤 새로 가져가는 walk 가 새 정책으로 도는지. 영수증의 정책 해시가 정한다. 수신처의 `allowed`(배선 판본, 손님 허락)와 `stored_complete` 를 읽는 일.
  - `walk_tool` 의 각 값이 실제로 읽기 전용이고 사적 기록을 읽지 않는지.
  - 영수증과 답 저장소 쓰기의 원자성. 영수증의 단계마다 현재 영수증에 대한 compare-and-set 한 번이고, 가져가기는 읽은 뒤 실행하지 않는다. 답 저장소는 `Settled` 전에, 그리고 다시 돌 때 또 쓰인다. 같은 영수증 키에 같은 출력 사건 ID 를 정하는 일, 수신처의 중복 제거와 수락 기록, `Emitted` 를 기록할 때 넘기는 수신처 상태를 저장소에서 읽는 일, 런타임 실행과 임시 base 격리, 파일 정리. 수락 직후 `Emitted` 기록 전에 재시작해 같은 ID 의 두 번째 전송이 새 처리 항목을 만들지 않는지 확인한다.
  - 검토 모델이 실제로 좋은 판정을 하는지. 모델의 답 자체는 증명하지 않는다.

## 4. 왜 보통 턴이 아니라 walk 인가

| | 보통 턴에 프로필을 붙인다 | 따로 도는 walk (고름) |
|---|---|---|
| 바꿀 곳 | 큐 줄에 프로필 칸, 받아들이기에서 프로필별로 턴을 나눔, 세션·ACP 키를 (Keeper, 프로필)로 나눔 | 패치 문법, 잭, walk 디스패처, `run_named` 의 새 walk owner |
| 결정론 | 받아들이기를 프로필별로 나누면 만들 수 있다(`keeper_heartbeat_stimulus_intake.ml:894-938`) | 같은 사건과 walk 의 결과는 영수증 하나로 정한다 |
| 격리 | 같은 프로필의 사건끼리 세션과 Keeper 저장소를 함께 쓴다. Librarian 은 Keeper 큐를 읽고(`keeper_librarian_context_io.ml:39-47`), 보통 턴에는 워크스페이스 기억과 위키가 붙는다(`keeper_turn.ml:749, 814-815`). 떼려면 저장소마다 나눠야 한다 | Keeper 의 대화, 큐, 기억, 도구 기록에 쓰지 않는다. 입력은 사건 기록과 정해 둔 기억판뿐이다 |
| 캐시 | 프로필이 바뀔 때마다 세션이 갈리거나 새로 열린다 | walk 마다 앞부분 고정, 보통 턴 캐시는 그대로 |
| 선례 | 없음. 손님 RFC §2.5 가 같은 이유로 버림 | 손님 walk, 완료 검토의 closure 디스패치 |

- 프로필 방식도 결정론은 만들 수 있다. walk 를 고른 까닭은 격리 비용과 실행의 뜻이다. 보통 턴은 Keeper 의 삶을 이어 가는 실행이고, walk 는 사건 하나에 답하는 실행이다.
- `patch_walk` suite 는 증명만 하는 모델로 지금 받아들이기 규칙을 적고, 「턴의 도구 = 깨운 케이블의 도구」가 함수가 되지 않는 반례를 둔다. 다른 suite 의 증명 전용 모델과 같은 자리다.
- walk 가 받는 정책(도구, 지시문, 기억판)은 순수 함수로 따로 둔다. 나중에 세션을 이어야 하는 흐름이 생기면 같은 정책을 보통 턴 프로필에 붙일 수 있다.
- walk 의 결과는 Keeper 의 대화에도 기억에도 남지 않는다. 손님 walk 가 아닌 walk 는 `out.answered` 를 Keeper `in.inbox` 에 꽂아 남길 수 있다. 손님 walk 는 §3.9 가 막는다.

## 5. 하지 않는 것

- 보통 턴의 도구나 프롬프트를 케이블마다 바꾸는 일(§4).
- walk 가 세션을 이어 가는 일. walk 의 결과를 Keeper 기억에 쓰는 일.
- 도구 목록 칸에서 walk 도구를 자동으로 고르는 일(§3.2).
- 효과를 내는 도구를 walk 에 주는 일. 검토는 답만 막고 도구 효과는 막지 못한다. 효과 도구는 승인 경계를 따로 설계하는 RFC 에서 연다.
- 개인 Keeper 의 walk. 패치는 운영자가 저장하므로, 운영자가 남의 개인 Keeper 를 돌리는 길이 된다. 개인 Keeper 의 손님은 도구도 기억도 없는 손님 walk 로 둔다(사용자 결정, 2026-12-17).
- 검토자가 답을 고쳐 쓰는 일.
- 페르소나를 손님에게 숨기는 일. Keeper 지시문은 walk 에 들어가므로 답에 드러날 수 있다. 손님을 받는 운영 Keeper 의 지시문에는 비밀을 두지 않는다. 안내서와 walk 카드가 이것을 알린다.

## 6. 순서

각 층은 시험과 함께 들어간다. 1~2층을 native stack 하나로 올린다.

0. **손님 대화 키에 손님 넣기**: 손님 대화 키(`keeper_slack_guest_conversation.ml:7-12`)는 `engine_name`, `team_id`, `channel_id`, `thread` 뿐이다. 같은 스레드의 다른 손님과 나눈 말이 다음 손님의 walk 에 들어간다. 키에 손님의 `(team_id, user_id)` 를 더한다. 이 대화 저장은 아직 어느 릴리스에도 없으므로 옛 기록을 바꾸는 코드는 만들지 않는다. 답은 지금처럼 스레드에 보낸다. 스레드는 Slack 에서 모두에게 보이고, 이 고침은 모델이 보는 맥락만 나눈다. walk 층과 상관없이 먼저 들어간다.
1. **walk 선언과 실행**: Rocq suite `patch_walk` 와 뽑은 결정(§3.11), `patchbay_loop` 에 walk 더하기, `[[walks]]` 파서와 저장 검사(§3.10), 잭(§3.5), `walk_tool` 과 walk 디스패처(§3.2, §3.3), `Patch_walk` walk owner 와 실행·정리(§3.4), 영수증과 답 저장소(§3.5), 프롬프트 순서(§3.6), passage 기록. 기억은 `none` 만, 검토는 아직 없음.
2. **기억과 검토**: `memory = "digest"`(§3.8), `review`(§3.7).
3. **운영 Keeper 의 Slack 손님을 walk 로**: Keeper 에 `out.guest_message` 출력 잭과 `in.guest_reply` 입력 잭, §3.9 배선 검사. 손님 대화는 0층의 키로 저장하고, walk 에 그 손님의 대화만 준다. 받은편지함의 가져가기·답하기 줄은 그대로 두고, walk 를 고르는 일만 패치로 옮긴다. `[slack_guests] max_concurrent_walks` 와 `[patch_walks] max_concurrent` 는 합치지 않는다. 앞의 것은 손님 말을 몇 개까지 같이 다루는지, 뒤의 것은 패치 walk 를 몇 개까지 같이 돌리는지다. 패치가 없는 Keeper 의 손님은 앞의 것만 쓴다. 손님 RFC 를 같은 층에서 고친다.
4. **대시보드**: 패치 편집기에 walk 카드와 손님 잭 꽂기. 그때까지 손님 패치는 파일로 적는다. 도구, 기억과 그 경고, 검토자, 저장 거절 사유를 보여 준다.

## 7. 손님 RFC 와의 관계

손님 RFC §5 의 남은 항목을 이렇게 바꾼다.

- 손님 설정 기록(도구 목록, 기억 스위치): 만들지 않는다. 패치의 walk 선언이 정한다.
- 손님 walk 가 기억을 읽는 일: §3.8 의 `memory = "digest"` 가 된다.
- 검열: §3.7 검토가 된다.
- 도구마다 「사적 기록을 읽는가」 칸: 만들지 않는다. walk 도구는 닫힌 합이다(§3.2).
- 손님 도구 묶음과 대기열 도구 금지: §3.2, §3.9 가 된다.
- 대시보드 손님 카드: 6절 4층의 walk 카드가 된다.
- 안내서의 손님 절: 3층에서 쓴다(`docs/guides/slack-keeper-app.ko.md` 7번).

## 8. 잴 것

- 같은 walk 를 연달아 돌렸을 때 두 번째 실행의 캐시 적중. 런타임마다 잰다(Claude Code, API 레인). 세션이 없는 Claude Code 실행이 캐시를 쓰는지는 아직 모른다.
- walk 한 번의 시간과 비용. 검토자가 있을 때와 없을 때.
- 보통 턴의 캐시 적중이 walk 를 켜기 전과 같은지.

## 9. 열린 질문

- `walk_tool` 에 다음으로 더할 값. 워크스페이스 위키 읽기처럼 Keeper 신원 없이 공용 기록을 읽는 도구가 후보다.
- 효과를 내는 도구의 승인 경계. 이 RFC 밖이다.
- 손님에게 보여도 되는 페르소나를 따로 둘 칸이 필요한가. 쓰면서 본다.
