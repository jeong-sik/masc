---
rfc: "a-patch-cable-runs-a-named-keeper-walk"
title: "패치 케이블이 이름 붙은 Keeper walk 를 부른다"
status: Draft
created: 2026-12-15
updated: 2026-12-15
author: claude
related: ["a-patch-cable-connects-named-jacks-across-modules", "patchbay-stages-first-class-modules-across-bays", "a-keeper-answers-its-slack-guests"]
---

# RFC: 패치 케이블이 이름 붙은 Keeper walk 를 부른다

Slack 손님 RFC 묶음 B 를 만들다 보니 손님 전용 장치가 계속 늘었다.
도구 고르기 기록, 기억 스위치, 도구마다 「사적 기록을 읽는가」 칸, 대기열 도구 금지 규칙, 검열 단계가 그렇다.
모두 같은 질문의 답이다. 「이 사건으로 도는 실행은 어떤 도구와 프롬프트와 기억을 받는가」.

이 RFC 는 그 답을 패치에 적게 한다.
패치가 이름 붙은 walk 를 선언한다. walk 는 Keeper 하나의 페르소나와 런타임을 빌려, 정해진 도구와 지시문과 기억으로 한 번 돈다.
케이블이 사건을 walk 에 꽂으면 그 사건마다 walk 가 한 번 돈다. 무엇이 깨웠는지가 정해지면 도구와 프롬프트도 정해진다.

- 사용자 결정(12-15)
  - 「결정론적 wake 대상에 따라 Tools 를 조정 가능하게, 특수 프롬프팅이 추가되게(캐시 효율을 따지며) 패치베이 랙에 설정할 것이 더 있어야 한다. 이런 제약이나 흐름은 패치베이다.」
  - 처음에는 손님에게 필요한 칸만 둔다(도구, 지시문, 기억, 검토). 나머지는 쓸 곳이 생길 때 더한다.
  - 「닫힌 구현이어야 한다」, 「Rocq 로도 설명되는지」: walk 를 정하는 결정은 Rocq 로 증명하고 OCaml 로 뽑아 쓴다(§3.10).
  - 첫 버전의 walk 도구는 읽기 전용이면서 Keeper 사적 기록을 읽지 않는 것만 받는다(§3.4).
  - Slack 손님 대화는 손님 한 사람과 스레드 하나로 묶는다. 같은 스레드의 다른 손님 말은 그 손님의 walk 에 넣지 않는다(§6 0층).
- 독립 검토: Codex(gpt-6.3-astra, 추론 high)가 코드를 읽고 판정했다. 지적은 이 판에 반영했다.
- 근거 기준: 코드는 main `b19c512d695` 에서 읽었다.

## 0. 요약

- 패치에 `[[walks]]` 를 선언한다. 칸은 `id`, `keeper`, `tools`, `instructions`, `memory`, `review` 다.
- 잭은 `walk:<id>.in.run`(입력), `walk:<id>.out.answered`·`out.blocked`·`out.failed`(출력)다.
- 케이블이 `in.run` 에 사건을 꽂으면 walk 가 한 번 돈다. 세션이 없는 일회용 실행이다. Keeper 의 대화, 큐, 세션은 건드리지 않는다.
- 도구는 `tools` 에 적은 이름만 받는다. 첫 버전은 읽기 전용이면서 Keeper 사적 기록을 읽지 않는 도구만 받는다. 런타임 자체 도구는 끈다.
- walk 의 도구, 지시문, 페르소나, 기억은 walk 를 가져갈 때 한 번 정해 기록한다. 도는 동안 바뀌지 않는다.
- 캐시는 walk 마다 고정된 앞부분으로 맞추려 한다. 맞는지는 잰다(§8). 사건 내용은 사용자 메시지로만 들어간다.
- `review` 는 다른 walk 를 검토자로 지정한다. 검토자가 통과시킨 답만 `out.answered` 로 나간다.
- masc 밖의 사람에게 답을 보내는 잭(Slack 손님 답장)은 검토를 통과한 답만 받는다. 저장할 때 막는다.
- Slack 손님은 이 위에 얹는다. 손님 묶음 B 의 도구 기록과 도구 묶음은 이것으로 바뀐다(§7).

## 1. 용어

- **보통 턴**: Keeper 가 자기 큐의 줄로 여는 턴. 세션을 이어 가고, Keeper 마다 고정된 도구를 받는다.
- **walk**: Keeper 의 페르소나와 런타임을 빌려 한 번 도는 실행. 세션 기록이 없다. 지금 손님 walk 와 완료 검토가 이렇게 돈다.
- **walk 선언**: 패치의 `[[walks]]` 한 항목. walk 가 받을 도구, 지시문, 기억, 검토자를 정한다.

## 2. 지금 모양

### 2.1 케이블이 Keeper 를 깨우는 길

- 엔진은 `Wake_keeper { keeper_name; wake; envelope; patch_id; cable_id; … }` 를 낸다(`patchbay_engine.ml:37-47`).
- 큐에 들어가는 줄은 `Patchbay_event { pe_event_id; pe_sentence; pe_outcome; pe_operator_authority; pe_cue }` 다(`keeper_event_queue.mli:356-389`). 줄은 케이블도, 잭도, 패치도 적지 않는다.
- 여러 케이블이 같은 사건을 보내면 `(keeper, event_id)` 로 한 줄이 된다(`patchbay_engine.ml:206-340`).
- 한 턴은 여러 출처의 줄을 최대 32개까지 함께 받는다(`keeper_heartbeat_stimulus_intake.ml:960-1474`, `runtime.toml` `admission_max_events`).
- 그래서 보통 턴에서는 「어느 케이블이 깨웠는지」가 턴의 성질이 될 수 없다.

### 2.2 도구 목록은 Keeper 마다 고정이다

- 턴의 도구는 Keeper 단위 설정에서 온다: `keeper.tools.native`, `masc_enabled`, `attached_allow`, `deny`, `mcp_servers`(`keeper_types_profile_toml_parser.ml:22-63`).
- 도구 배열은 제공자가 캐시하는 앞부분이라, 실행 종류에 따라 바꾸지 않는다(`keeper_run_tools_setup.ml:329-335`).
- Claude Code 는 도구를 `--tools` 로 띄울 때 정한다. 도구 목록 해시가 바뀌면 세션을 새로 연다(`keeper_official_client_session_store.mli:252-262`). ACP pool 도 이 해시를 키에 넣는다(`keeper_acp_pool.ml:3-35`).

### 2.3 이미 있는 walk 둘

- 손님 walk: 도구 없음, `Native_none`, 페르소나 + 손님 안내 프롬프트, 대화는 첫 메시지들로 넣는다(`keeper_slack_guest_walk.ml:253-289`).
- 완료 검토: 보고 도구와 조회 도구만, `Native_none`, 판정 도구로 끝난다(`workspace_metric_hooks.ml:383-418`).
- 둘 다 `Keeper_turn_driver.run_named` 를 인자만 바꿔 부른다. 실행마다 도구가 다를 수 있는 길은 지금 이것뿐이다.

### 2.4 이름으로 부르는 선례

- Fusion 심의는 케이블이 `fusion:<preset>.in.deliberate` 로 부르고, 정의는 `runtime.toml` `[fusion.presets.<name>]` 에서 찾는다(`patchbay_fusion_wiring.ml:11-31`).
- 끝나면 `out.settled`·`out.degraded` 가 울리고, 받는 Keeper 줄의 `pe_outcome` 에 답이 실린다.
- walk 도 같은 모양을 따른다. 다른 점은 정의가 패치 안에 있다는 것이다(§3.1).

## 3. 설계

### 3.1 패치의 `[[walks]]`

```toml
[[walks]]
id = "imp-guest"
keeper = "imp"
tools = ["masc_web_search"]
memory = "digest"
review = "guest-check"
instructions = """
손님에게 답한다. 주인과 다른 손님 이야기는 하지 않는다.
"""

[[walks]]
id = "guest-check"
keeper = "imp"
tools = []
memory = "none"
instructions = """
초안이 사적 정보, 다른 손님 이야기, 비밀값, 내부 id 를 담으면 막는다.
마지막 답은 {"verdict":"pass"} 또는 {"verdict":"block","reason":"private_record"} 같은 한 줄이다.
"""
```

- `id`: 패치 안에서 유일한 slug.
- `keeper`: 페르소나, 런타임, 계정, 기억을 빌릴 Keeper.
- `tools`: masc 도구 이름 목록. 비우면 도구 없이 답만 한다. 순서는 저장할 때 정렬한다. 받는 도구는 §3.4.
- `memory`: `"none"` 또는 `"digest"`. 다른 값은 거절한다.
- `instructions`: walk 의 지시문. 비워도 된다.
- `review`: 검토자 walk 의 `id`. 없으면 검토하지 않는다.
- 모르는 칸은 케이블처럼 거절한다(`patchbay_toml.ml:740-846`).
- 정의를 `runtime.toml` 이 아니라 패치에 두는 까닭: 흐름과 제약을 한 파일에서 읽게 하려는 것이 사용자 결정이다. Fusion 프리셋은 모델 조합이라 여러 패치가 함께 쓰지만, walk 는 한 흐름의 부품이다.

### 3.2 잭

- `walk:<id>.in.run`: 케이블이 꽂은 사건마다 walk 가 한 번 돈다.
  - 키는 `(patch id, walk id, event id)` 다. walk id 는 패치 안에서만 유일하기 때문이다.
  - 같은 키는 영수증 하나로 원자적으로 가져간다. 여러 케이블이 같은 사건을 꽂아도, 서버가 다시 켜져도 한 번만 돈다. Fusion 영수증과 같은 모양이다(`patchbay_fusion_receipt.mli:150-172, 236-243`).
  - 영수증에는 walk 선언의 해시(정책 판)와 입력 기록의 판을 적는다. 「돈 것」과 「출력을 보낸 것」을 따로 적는다. 출력이 두 번 나가지 않는다.
  - `wake` 칸은 walk 로 가는 케이블에 쓸 수 없다. walk 는 큐가 아니라 바로 돈다.
- `walk:<id>.out.answered`: 답이 나왔다. 검토자가 있으면 통과한 뒤에만 울린다. 받는 Keeper 줄의 `pe_outcome` 에 답이 실린다.
- `walk:<id>.out.blocked`: 검토자가 막았다. 닫힌 사유 코드만 싣는다(§3.6). 초안도, 검토자가 쓴 글도 싣지 않는다. 모델이 쓴 사유에는 초안이 인용될 수 있기 때문이다.
- `walk:<id>.out.failed`: 돌지 못했거나 답이 없었다. 닫힌 사유 코드만 싣는다(`runtime_refused`, `account_busy`, `restart`, `review_unreadable`, `no_answer`, `executor_raised`).
- 검토자 walk 의 잭은 따로 꽂지 않는다. 검토는 walk 안의 한 단계다(§3.6).

### 3.3 walk 한 번

- `Keeper_turn_driver.run_named` 로 돈다. walk owner 는 새 갈래 `Patch_walk { patch_id; walk_id; keeper }` 다.
- 입력은 사건이 가리키는 기록이다. Fusion 심의가 읽는 범위와 같다(작업, 목표, 보드 글과 댓글, 서명된 웹훅 본문, Add-on 출력과 동작 결과).
- 세션 기록은 없다. 임시 base 에서 돌고 끝나면 지운다. 손님 walk 의 정리 길(`keeper_slack_guest_walk.ml`)을 함께 쓴다.
- 런타임 자체 도구는 끈다(`Native_none`). 끌 수 없는 런타임(Codex, Kimi Code, Mistral Vibe)이면 `out.failed`(runtime_refused)다.
- 세션을 서버 HOME 에 저장하는 ACP 런타임도 `out.failed`(runtime_refused)다. 손님 walk 가 이미 거절하는 조건을 walk 전체로 넓힌다(`keeper_turn_driver.ml:894-911`). 요청 출처는 `Sessionless Patch_walk` 를 새로 둔다.
- 계정 자리가 차 있으면 기다리지 않고 `out.failed`(account_busy)다. 다시 돌리지 않는다. 다시 돌리는 일은 케이블을 다시 꽂는 쪽이 정한다.
- 한 번에 도는 walk 수는 `runtime.toml` `[patch_walks] max_concurrent` 로 묶는다.
- 서버가 다시 켜지면 돌던 walk 는 다시 돌리지 않고 `out.failed`(restart)로 끝낸다. Fusion 과 같다.

### 3.4 도구

- 첫 버전이 받는 도구는 두 조건을 다 맞아야 한다. 저장할 때 본다(§3.8).
  - 등록된 실행 정책이 읽기 전용이다(`Tool_spec` 의 `is_read_only = true`). 효과를 내는 도구는 검토가 막지 못한다. 도구는 답보다 먼저 효과를 낸다.
  - 도구 목록 행이 Keeper 사적 기록을 읽지 않는다(`Tool_catalog.guest_record_reach = Some Reads_no_keeper_records`). 예: `keeper_memory_search` 는 Keeper 대화 기록의 사용자 메시지 원문까지 읽는다(`keeper_tool_memory_runtime.ml:435-499`). 그래서 받지 않는다.
  - 이 둘로 메시지 보내기·위임·예약 만들기 같은 대기열 도구도 빠진다. 손님이 그 도구로 Keeper 의 보통 턴을 열어 검토를 우회하는 길이 없다.
- walk 를 가져갈 때 `tools` 와 그 Keeper 의 지금 도구 표면의 교집합을 한 번 정해 영수증에 적는다. 도는 동안 바뀌지 않는다. 빠진 이름은 영수증에 남는다.
- 목록에 없는 도구를 모델이 부르면 디스패치가 거절한다. 목록에서 빼는 것과 실행 때 거절하는 것을 둘 다 한다.
- 승인을 묻는 도구 호출은 거절한다. walk 에는 승인할 사람이 없다.
- walk 의 도구 호출은 walk 의 기록에만 남긴다. Keeper 의 도구 기록(`Keeper_tool_call_log`)에 쓰지 않는다. 그 기록은 Keeper 의 다음 보통 턴 프롬프트에 들어가기 때문이다(`keeper_own_recent_actions.ml:379`).
- walk 의 도구 호출은 Patchbay 사건을 내지 않는다. 보통 턴의 도구 결과는 `tool` 사건을 낸다(`patchbay_runtime.ml:2256-2280`). walk 가 내는 사건은 출력 잭 셋뿐이다.

### 3.5 프롬프트와 캐시

- System 은 고정된 순서로 만든다. 바뀌는 빈도가 낮은 것을 앞에 둔다.
  1. walk 지시문(`instructions`) — 패치를 고칠 때만 바뀐다.
  2. `<persona>` Keeper 지시문 — Keeper 설정을 고칠 때만 바뀐다.
  3. `<keeper_memory>` 기억 요약 — Librarian 이 새 epoch 를 커밋할 때만 바뀐다(§3.7).
- 도구 배열은 정렬한 `tools` 로 고정이다.
- 사건 내용은 사용자 메시지로만 들어간다. System 에 넣지 않는다.
- 그래서 같은 walk 의 실행들은 앞부분이 같다. 제공자의 프롬프트 캐시가 앞부분 내용으로 맞는다면 세션이 없어도 맞는다. 이것은 가설이고 §8 에서 잰다.
- `run_named` 의 System 캐시는 기본으로 꺼져 있다(`keeper_turn_driver.ml:2411`). walk 는 완료 검토처럼 `~cache_system_prompt:true` 로 부른다(`workspace_metric_hooks.ml:401`).
- Keeper 의 보통 턴은 건드리지 않는다. 보통 턴의 캐시는 그대로다.
- walk 가 다르면 앞부분이 다르다. walk 를 많이 만들수록 캐시가 갈린다. 그래서 walk 는 흐름마다 몇 개로 둔다.

### 3.6 검토

- `review` 가 있으면, walk 의 답이 나온 뒤 검토자 walk 가 한 번 돈다.
- 검토자가 받는 것은 사건 내용과 초안뿐이다. 검토자 자신의 지시문이 System 이다.
- 검토자의 마지막 답은 JSON 한 줄이다. 해석한 결과는 닫힌 합 `Pass | Block of block_reason | Unreadable` 이다.
  - `block_reason` 도 닫힌 합이다: `Private_record | Another_person | Secret | Internal_id | Off_instructions`. 모르는 코드는 `Unreadable` 이다.
  - `Pass`: `out.answered` 에 초안을 싣는다.
  - `Block`: `out.blocked` 에 사유 코드만 싣는다.
  - `Unreadable`: `out.failed`(review_unreadable). 읽지 못한 판정으로 답을 내보내지 않는다.
- `Pass` 는 그 사건, 그 받는 사람, 그 초안에만 붙는다. 통과한 답은 `Reviewed_answer` 라는 따로 된 타입으로만 만들어진다. 이 타입은 `Pass` 판정에서만 만들 수 있다.
- masc 밖의 사람에게 보내는 입력 잭(Slack 손님 답장 `slack:<app>.in.reply`)은 `Reviewed_answer` 만 받는다. 검토자가 없는 walk 의 `out.answered` 를 그 잭에 꽂는 케이블은 저장을 거절한다(§3.8).
- 검토자는 답을 고쳐 쓰지 않는다. 고친 글은 다시 검토해야 해서 길이 하나 더 생긴다.
- 검토자 walk 는 도구가 없고 기억이 `none` 이어야 한다. 아니면 저장을 거절한다.
- 검토자 walk 에는 `review` 를 둘 수 없다.

### 3.7 기억

- `memory = "none"`: 기억 블록이 없다.
- `memory = "digest"`: 보통 턴이 받는 일반 기억 요약과 같은 것을 넣는다(`Keeper_memory_digest`, 8 KiB, escape 전 크기).
  - 잠금 없이 읽기만 한다. Keeper 폴더에 아무것도 쓰지 않는다.
  - 넘친 사실은 빠진 개수만 적는다. 첫 버전 walk 는 `keeper_memory_search` 를 받지 않기 때문이다(§3.4).
  - 요약은 Librarian 이 대화에서 뽑은 사실이다. 주인 대화에서 나온 사실도 들어 있다. 운영자가 `digest` 를 고르면 그 사실이 손님 답에 섞일 수 있다는 것을 받아들인 것이다. 대시보드 walk 카드가 그 경고를 보여 준다.
  - 운영 Keeper 에만 쓸 수 있다. 개인 Keeper 에는 Librarian 기억이 없다.
- World Memory 는 넣지 않는다.

### 3.8 저장할 때 보는 것

패치를 저장할 때 아래 중 하나라도 맞지 않으면 저장을 거절한다. 실행 중에 판단하지 않는다.

- `keeper` 가 등록된 Keeper 다.
- `tools` 의 이름이 모두 §3.4 의 두 조건을 맞는다. 도구 목록에 행이 없는 이름(Add-on 내보내기, 붙인 계정 도구)은 받지 않는다. 「사적 기록을 읽는가」 칸은 손님 묶음 B 7a 에서 온다(§7).
- 검토자가 없는 walk 의 `out.answered` 가 masc 밖으로 보내는 잭에 이어지지 않는다(§3.6).
- 모든 켜진 패치를 함께 보고, walk 의 출력에서 출발해 Gate, Switch, Fusion, Add-on, Keeper 를 거쳐 같은 walk 의 `in.run` 으로 돌아오는 길이 없다. 패치 하나만 보면 다른 패치를 거쳐 도는 고리를 놓친다(`patchbay_engine.ml:961-981`).
- 개인 Keeper 의 walk 는 `tools = []`, `memory = "none"` 이다.
- `review` 가 같은 패치의 walk 이고, §3.6 조건을 맞는다.
- `[[walks]]` 가 있는 패치는 운영자만 저장한다. walk 는 사건을 보낸 사람이 누구든 Keeper 의 도구를 쓰게 하기 때문이다.

### 3.9 기록

- walk 한 번마다 passage 기록에 줄 하나: 패치, walk id, 사건 id, 결과(`answered`·`blocked`·`failed` 와 사유), 걸린 시간.
- 초안과 답 본문은 passage 에 적지 않는다. `out.answered` 를 받은 쪽이 그 답을 가진다.
- walk 의 도구 호출 기록은 walk 영수증 옆에 따로 둔다. Keeper 의 도구 기록과 섞지 않는다(§3.4).

### 3.10 닫힌 결정과 Rocq 증명

walk 를 정하는 결정은 모두 닫힌 합과 전체 함수로 쓴다. 문자열로 가르는 곳이 없다.
그 결정은 Rocq suite `patch_walk` 에서 증명하고 `ExtrOcamlBasic` 으로 뽑는다. 다른 39개 suite 와 같은 모양이다(`proofs/README.md`).

- 뽑아 쓰는 것(`lib/patch_walk_laws/patch_walk_laws.{ml,mli}`)
  - 저장 검사: walk 선언 → `Ok` 또는 닫힌 거절 사유(§3.8).
  - 실행 도구: 선언한 도구와 Keeper 의 지금 도구 표면의 교집합.
  - 한 walk 의 상태 전이: `Running → Drafted → Reviewing → Answered | Blocked | Failed of reason`, 그리고 어느 출력 잭이 울리는가.
  - 검토 판정 해석 결과 `Pass | Block | Unreadable` 에서 출력으로 가는 함수.
- 증명하는 법칙
  - 실행 도구는 선언한 도구의 부분집합이고, Keeper 도구 표면의 부분집합이다.
  - 저장을 통과한 walk 에서 `memory = none` 이면 실행 도구에 `Reads_keeper_records` 도구가 없다.
  - `out.answered` 는 검토자가 없거나 판정이 `Pass` 일 때만 울린다.
  - `out.blocked` 와 `out.failed` 는 초안을 싣지 않는다.
  - 한 `(walk, event)` 에 walk 는 많아야 한 번 돈다. 재시작 뒤 돌던 walk 는 `Failed restart` 로만 끝난다.
  - 사건 내용은 System 에 들어가지 않는다. System 조각의 순서는 지시문, 페르소나, 기억이다.
  - 실행 도구는 모두 읽기 전용이고 사적 기록을 읽지 않는다.
  - 손님 A 의 walk 가 받는 입력과 내는 출력은, 주인의 비공개 기록이나 손님 B 의 대화가 바뀌어도 같다. 입력은 A 의 대화, 사건 기록, 정해 둔 기억 요약판뿐이다.
  - masc 밖으로 나가는 답에는 그 사건, 그 받는 사람, 그 초안에 대한 `Pass` 가 반드시 있다.
  - 권한을 거두거나 walk 선언이 바뀐 뒤 새로 가져가는 walk 는 새 정책 판으로만 돈다. 판정을 읽지 못하면 답이 나가지 않는다.
  - 같은 사건이 여러 번 오거나, 두 곳이 동시에 가져가려 하거나, 서버가 다시 켜지거나, 출력을 다시 보내도 실행과 답 보내기는 각각 많아야 한 번이다.
- 반박하는 잘못(버그 행동). 각각 법칙을 깨는 상태에 닿는 것을 보인다.
  - 검토 없이 답하기, 막힌 초안 싣기, 같은 사건으로 두 번 돌기, 기억을 끄고 사적 기록 도구 쓰기, 다른 손님 대화를 입력에 넣기, 판정을 못 읽고 답 보내기.
- 루프: walk 의 출력은 아무도 고르지 않은 사건이다. `patchbay_loop` suite 에 walk 를 일(work)의 한 종류로 더한다. walk 출력이 같은 walk 로 돌아오는 패치는 저장을 거절한다.
- Rocq 가 보장하는 것은 위 결정 함수의 법칙과, 뽑은 OCaml 이 커밋된 파일과 같다는 것까지다(`proofs/README.md` 의 다섯 검사).
- Rocq 밖에 남는 것. 이것은 시험과 실측으로 본다.
  - TOML 읽기, 도구 이름을 닫힌 이름으로 바꾸기.
  - 도구 목록 행의 분류(읽기 전용, 사적 기록)가 실제 도구 동작과 맞는지.
  - 영수증 파일 쓰기의 원자성, 런타임 실행과 임시 base 격리, 파일 정리.
  - 검토 모델이 실제로 좋은 판정을 하는지.

## 4. 왜 보통 턴이 아니라 walk 인가

| | 보통 턴에 프로필을 붙인다 | 따로 도는 walk (고름) |
|---|---|---|
| 바꿀 곳 | 큐 줄에 프로필 칸, 받아들이기에서 프로필별로 턴을 나눔, 세션·ACP 키를 (Keeper, 프로필)로 나눔 | 패치 문법, 잭, `run_named` 의 새 walk owner |
| 캐시 | 프로필이 바뀔 때마다 세션이 갈리거나 새로 열림 | walk 마다 앞부분 고정, 보통 턴 캐시는 그대로 |
| 대화 이어 가기 | 프로필마다 이어 감 | 없음. 사건이 가리키는 기록만 읽음 |
| 결정론 | 받아들이기를 프로필별로 나누면 만들 수 있음(출처별로 섞을지 정하는 자리가 이미 있다, `keeper_heartbeat_stimulus_intake.ml:894-938`) | 사건 하나에 walk 한 번 |
| 격리 | 같은 프로필의 사건끼리 세션과 Keeper 저장소를 함께 씀. Librarian 은 Keeper 큐와 대화를 읽고(`keeper_librarian_context_io.ml:39-56`), 보통 턴에는 워크스페이스 기억과 위키가 붙음(`keeper_turn.ml:749, 814-815`). 떼려면 저장소마다 나눠야 함 | Keeper 저장소에 아무것도 쓰지 않음. 입력은 사건 기록뿐 |
| 선례 | 없음. 손님 RFC §2.5 가 같은 이유로 버림 | 손님 walk, 완료 검토 |

- 프로필 방식도 결정론은 만들 수 있다. walk 를 고른 까닭은 격리 비용과 실행의 뜻이다. 보통 턴은 Keeper 의 삶을 이어 가는 실행이고, walk 는 사건 하나에 답하는 실행이다.
- Rocq 로 보이는 차이: 지금 받아들이기 규칙의 모델에서는 「턴의 도구 = 깨운 케이블의 도구」가 함수가 되지 않는다. 두 케이블의 줄이 한 턴에 함께 들어가는 상태에 닿기 때문이다(§2.1). walk 의 모델에서는 사건 하나가 walk 하나를 열므로 함수다. `patch_walk` suite 가 두 모델을 다 적고, 앞의 것에는 반례를, 뒤의 것에는 증명을 둔다.
- walk 가 받는 실행 정책(도구, 지시문, 기억)은 순수 함수로 따로 둔다. 나중에 세션을 이어야 하는 흐름이 생기면 같은 정책을 보통 턴 프로필에 붙일 수 있다.
- walk 의 단점: walk 의 결과는 Keeper 의 대화에도 기억에도 남지 않는다. 남기려면 `out.answered` 를 그 Keeper 의 `in.inbox` 에 꽂는다. 그러면 Keeper 의 보통 턴이 그 답을 한 줄로 받는다.
- 대화를 이어야 하는 흐름(Slack 손님)은 그 출처가 대화를 저장하고, 사건 기록에 실어 보낸다(§6 3층).

## 5. 하지 않는 것

- 보통 턴의 도구나 프롬프트를 케이블마다 바꾸는 일(§4).
- walk 가 세션을 이어 가는 일.
- walk 의 결과를 Keeper 기억에 쓰는 일.
- Add-on 내보내기 도구와 붙인 계정 도구를 walk 에 주는 일. 도구 목록에 행이 없어 사적 기록을 읽는지 정할 수 없다.
- 검토자가 답을 고쳐 쓰는 일.
- 효과를 내는 도구를 walk 에 주는 일. 검토는 답만 막고 도구 효과는 막지 못한다. 효과 도구는 승인 경계를 따로 설계하는 RFC 에서 연다.
- 페르소나를 손님에게 숨기는 일. Keeper 지시문은 walk 에 들어가므로 손님 답에 드러날 수 있다. 운영자는 손님을 받는 Keeper 지시문에 비밀을 두지 않는다. 안내서와 walk 카드가 이것을 알린다.

## 6. 순서

각 층은 시험과 함께 들어간다. 1~2층을 native stack 하나로 올린다.

0. **손님 대화 키에 손님 넣기**: 손님 묶음 A 의 대화 키(`keeper_slack_guest_conversation.ml:7-12`)는 앱, 워크스페이스, 채널, 스레드뿐이다. 같은 스레드의 다른 손님과 나눈 말이 다음 손님의 walk 에 들어간다. 키에 손님의 `(team_id, user_id)` 를 더한다. 묶음 A 는 아직 어느 릴리스에도 없으므로 옛 기록을 바꾸는 코드는 만들지 않는다. 답은 지금처럼 스레드에 보낸다. 스레드는 Slack 에서 모두에게 보이고, 이 고침은 모델이 보는 맥락만 나눈다. walk 층과 상관없이 먼저 들어간다.
1. **walk 선언과 실행**: Rocq suite `patch_walk` 와 뽑은 결정(§3.10), `patchbay_loop` 에 walk 더하기, `[[walks]]` 파서와 저장 검사(§3.1, §3.8), `walk:<id>.in.run` 과 출력 잭 셋(§3.2), `Patch_walk` walk owner 와 실행·정리(§3.3), 도구 좁히기와 거절(§3.4), 프롬프트 순서(§3.5), passage 기록(§3.9). 기억은 `none` 만. 검토는 아직 없음.
2. **기억과 검토**: `memory = "digest"`(§3.7), `review`(§3.6).
3. **Slack 손님을 walk 로**: Slack 앱에 `slack:<app>.out.guest_message` 출력 잭과 `slack:<app>.in.reply` 입력 잭. 손님 대화는 0층의 키로 저장하고, 사건 기록에 그 손님의 대화만 싣는다. `in.reply` 는 `Reviewed_answer` 만 받는다. 받은편지함의 가져가기·답하기 줄은 그대로 두고, walk 를 고르는 일만 패치로 옮긴다. 자세한 것은 손님 RFC 를 고쳐 정한다.
4. **대시보드**: 패치 편집기에 walk 카드. 도구 고르기, 기억, 검토자, 저장 거절 사유를 보여 준다.

## 7. 손님 RFC 묶음 B 와의 관계

로컬에만 있고 올리지 않은 묶음 B 층을 이렇게 다룬다.

- 5층(손님 설정을 authz 에 기록): 버린다. 도구와 기억은 패치의 walk 선언이 정한다.
- 6층(손님 walk 가 기억 요약을 읽기만 함): 살린다. §3.7 의 `memory = "digest"` 가 된다. 넘친 줄이 기억 검색 도구를 가리키는 갈래는 첫 버전에서 쓰지 않는다.
- 6b(검열 RFC): §3.6 검토로 바뀐다.
- 7a(도구 목록마다 「사적 기록을 읽는가」 칸): 살린다. §3.8 의 저장 검사가 쓴다.
- 7a 의 분류에 실행 정책의 읽기 전용 표시를 더해 §3.4 의 두 조건을 만든다.
- 7b(손님 도구 묶음, Ask 거절, `acting`): §3.4 로 바뀐다. `acting` 줄은 3층에서 손님 받은편지함과 함께 다시 정한다.
- 8층(손님 카드): 6절 4층의 walk 카드로 바뀐다.

## 8. 잴 것

- 같은 walk 를 연달아 돌렸을 때 두 번째 실행의 캐시 적중. `cache_system_prompt:true` 로 런타임마다 잰다(Claude Code, API 레인). 세션이 없는 Claude Code 실행이 캐시를 쓰는지는 아직 모른다.
- walk 한 번의 시간과 비용. 검토자가 있을 때와 없을 때.
- 보통 턴의 캐시 적중이 walk 를 켜기 전과 같은지.

## 9. 열린 질문

- walk 의 입력을 읽는 함수를 Fusion 심의와 함께 쓸 수 있는가. 1층에서 확인한다.
- `out.failed`(account_busy)를 다시 돌릴 길이 패치 안에 필요한가. 지금은 「다시 돌리지 않는다」로 시작한다.
- Slack 손님의 가져가기·답하기 줄과 Patchbay passage 를 어떻게 잇는가(3층).
- 패치 저장을 운영자로만 묶는 것이 너무 좁은가. 운영자가 아닌 사람이 자기 개인 Keeper 의 walk 를 만들 길이 필요한가.
- 효과를 내는 도구의 승인 경계를 어떻게 둘 것인가. 이 RFC 밖이다.
- 손님에게 보여도 되는 페르소나를 따로 둘 칸이 필요한가. 쓰면서 본다.
