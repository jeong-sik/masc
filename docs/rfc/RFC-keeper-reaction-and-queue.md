---
rfc: "keeper-reaction-and-queue"
title: "Keeper 는 무엇에 깨고 언제 깨는가 — 바로·틱·실림"
status: Draft
created: 2026-11-22
updated: 2026-12-25
author: vincent
related: ["a-keeper-takes-every-waiting-message-in-one-turn", "official-client-start-seed-window", "keeper-context-window-in-tokens"]
---

# RFC: Keeper 는 무엇에 깨고 언제 깨는가 — 바로·틱·실림

- 상태: Draft. §1 은 운영자 결정과 정할 것, §2~§3 은 실측과 지금 코드, §4 는 제안, §5·§6 은 불변식과 Librarian 제약, §8 은 켜는 순서와 판정 기준이다.
- 코드 기준: origin/main `3e2f6b7bb03c`. 실측: 2026-11-21 11:00~24:00 KST 운영(`~/me`).
- 이 RFC 는 `RFC-a-keeper-takes-every-waiting-message-in-one-turn.md`(이하 묶음 RFC)의 §1-3 일부와 §6 한 줄을 대체한다(§1.1).

## 0. 요약

- **[사실]** 13시간 동안 Keeper 17개가 턴 3,419번을 열었다. 큐 입력이 들어올 때마다 턴이 하나씩 열린다.
- **[사실]** 같은 구간 Claude Code 요청의 문맥 토큰은 20.7억이다. 예약 43%, Board 31%, heartbeat 밖(Keeper 사이 채팅) 15%, 주기 9% 다.
- **[사실]** 큐에 넣는 일은 하나만 빼고 모두 Keeper 를 깨운다. urgency 는 순서만 정하고 깨우기를 늦추지 않는다. 예외는 Board 읽기가 잠깐 실패할 때 남기는 `Board_routing_pending` 행이다(§3.1).
- **[제안]** 깨우는 규칙만 바꾼다. 받는 규칙은 그대로다.
  - 입력을 만드는 쪽이 깨우기를 셋 중 하나로 고른다. 바로(`Now`), 틱 경계에서(`At_tick`), 깨우지 않고 다음 턴에 실림(`Carry`)이다(§4.2).
  - 고르는 근거는 입력 종류와 보낸 사람 종류다. 둘 다 타입으로 읽는다. 업무 종류로 가르지 않는다.
  - 틱 경계는 Keeper 마다 고정 시차를 둔 격자다(§4.3).
  - 어느 까닭으로 열린 턴이든 기다리던 입력을 모두 가져간다(묶음 RFC §1-2).
  - 반응이 없으면 스스로 깨는 간격을 30분 → 1시간 → 2시간으로 늘린다. 반응이 오는 동안은 30분을 지킨다. Keeper 마다 따로 정할 수 있다(§4.4).
- **[제안]** 버리거나 중복을 지우는 입력은 없다. 모든 입력이 턴에 닿는다.

## 1. 운영자 결정과 정할 것

### 1.1 결정 (2026-11-22)

1. 묶음 RFC §1-3 의 「debounce, 라운드 상한도 두지 않는다」 중 **깨우는 시점**은 이 RFC 가 대체한다. 다른 Keeper 가 만든 입력은 틱 경계에서 깨운다.
   - 까닭: 그 결정 아래에서 claim 때 묶음은 채팅 548건 중 28번만 일어났다(§2.4). Keeper 가 한가할 때 입력이 오면 바로 혼자 돈다.
   - 묶음 RFC §6 의 「debounce」 줄도 같은 범위에서 대체한다.
2. 깨우지 않고 실을(`Carry`) 입력은 셋이다.
   - 관심 판정으로 들어온 Board 글(`Board_attention`)
   - Board 반응·투표(`Reaction_changed`, `Vote_cast`)
   - 승인된 완료(`Task_outcome`). 거절은 `Completion_authority_rejected` 로 따로 온다.
3. 바로(`Now`) 깨울 입력은 셋이다.
   - 사람이 보낸 입력
   - 외부 연결에서 온 알림(`Connector_attention`)
   - Keeper 가 스스로 시작한 일의 결과: 도구 결과, 백그라운드 작업, 조합 실행, fusion 심의
4. 입력을 모으는 틱의 값은 300초다. 선언된 설정으로 둔다(§4.3).
5. 반응이 없을 때 스스로 깨는 간격은 두 배씩 늘린다(§4.4).
   - 30분에서 시작해 1시간, 2시간으로 늘리고 2시간에서 멈춘다.
   - 반응이 오면 간격은 30분으로 돌아가고, 다음 스스로 깨는 시각은 30분 뒤로 당겨진다. 이미 잡힌 시각보다 늦추지는 않는다. 그래서 반응이 계속 오는 Keeper 는 지금처럼 30분마다 스스로 깬다.
   - 시작값과 상한은 Keeper 마다 따로 정할 수 있다. 정하지 않은 Keeper 는 전체 기본값을 쓴다.
   - 까닭: 5분 틱은 처리할 입력이 없으면 턴을 열지 않는다. 반응이 없을 때 Keeper 를 깨우는 것은 이 간격 하나다.
   - 반응 턴이 끝날 때마다 다음 시각을 다시 잡는 안은 고르지 않았다. 그러면 반응이 30분 안에 계속 오는 Keeper 에게는 스스로 할 일을 고르는 턴이 오지 않는다(§2.6).
6. 묶음 RFC 의 나머지 결정은 그대로다.
   - §1-1 큐는 업무 종류를 모른다.
   - §1-2 메시지는 한 번에 쭉 들어간다.
   - §1-3 의 휴리스틱 금지와 묶음 개수 상한 금지.
   - §1-4 멈추지 않는다.
   - §1-5 턴은 typed 끝에서 닫힌다.

### 1.2 정할 것

1. **켜는 순서.** 제안은 §8 이다.

## 2. 무슨 일이 있었나

### 2.1 턴은 입력 수만큼 열린다

2026-11-21 11:00~24:00 KST, 모든 Keeper 의 `turns.jsonl` `opened` 줄 3,419개를 실어 온 큐 입력 종류로 셌다. 턴 하나가 여러 종류를 실으면 각 종류에 한 번씩 센다.

| 입력 종류 | 그 종류를 실은 턴 | 그 종류만 실은 턴 |
|---|---|---|
| Board 신호(`board`) | 851 | 614 |
| 예약(`schedule`) | 850 | 765 |
| 판정으로 들어온 Board 글(`board_attention`) | 515 | 427 |
| 도구 결과(`tool_result`) | 380 | 366 |
| 위임 결과(`delegate`) | 346 | 158 |
| 완료 승인(`completion_approved`) | 59 | 19 |
| Ask 답(`ask`) | 22 | 12 |
| 작업 공간 메시지(`workspace_message`) | 20 | 2 |
| 완료 거절(`completion_rejected`) | 19 | 7 |
| 작업 취소(`task_cancelled`) | 1 | 1 |

- 큐 입력 없이 열린 턴은 753번이다.
  - 주기 턴 234번
  - 구간 안에서 시작한 채팅 실행 499번. 시작한 작업 539건에서 묶여서 줄어든 40건을 뺀 값이다.
  - 아직 나누지 못한 20번
- 대부분의 턴은 입력 한 종류만 싣는다. 입력 하나가 턴 하나를 연다.

### 2.2 토큰은 어디서 나오나

Claude Code 요청을 그 요청이 속한 턴의 출처로 나눴다. 요청 하나의 문맥은 input + cache_read + cache_creation 토큰이다. 출처는 그 턴 직전 15초 안의 `keepalive turn scheduled` 로그 사유다. 그런 줄이 없으면 heartbeat 밖이다.

| 출처 | 턴 | Claude Code 요청 | 문맥 토큰 | 몫 |
|---|---|---|---|---|
| 예약 | 302 | 1,866 | 8.96억 | 43% |
| Board | 318 | 1,248 | 6.39억 | 31% |
| heartbeat 밖 | 136 | 643 | 3.18억 | 15% |
| 주기 | 125 | 361 | 1.87억 | 9% |
| 그 밖의 반응 | 23 | 59 | 0.32억 | 2% |

Claude Code 세션을 가진 Keeper 만 들어간다. 다른 runtime 의 토큰은 세지 않았다.

### 2.3 틱으로 다시 세면

같은 턴을 「Keeper 마다 틱 하나에 턴 하나」로 다시 셌다. Keeper 와 틱 번호의 쌍 수를 센 것이다. 묶인 턴이 길어질 수 있으니 토큰이 같은 비율로 줄지는 않는다.

| 틱 | 남는 턴 |
|---|---|
| 60초 | 2,872 (84%) |
| 300초 | 1,392 (41%) |
| 600초 | 924 (27%) |
| 1,800초 | 399 (12%) |

이 셈은 모든 입력을 틱에 맞춘 하한이다. 바로 깨우는 입력(§1.1-3)은 틱을 기다리지 않으니, 실제로 남는 턴은 이보다 많다.

### 2.4 claim 때 묶음은 드물다

같은 구간에 만든 채팅 작업 548건 가운데 다른 작업과 한 실행으로 묶인 것은 28번이다(2건 20번, 3건 7번, 7건 1번). 지금 `Keeper_chat_operation_batch.select` 는 출처·답할 곳·지시가 같은 연속 구간만 묶는다(묶음 RFC §2.2).

### 2.5 캐시는 1시간 안팎 유지된다

같은 transcript 안에서 앞 요청과의 간격으로 Claude Code 요청을 나눴다(02:00~15:30Z).

| 앞 요청과의 간격 | 요청 | cache_read | cache_creation |
|---|---|---|---|
| 0~60초 | 3,698 | 99% | 1% |
| 60~300초 | 373 | 98% | 2% |
| 330~600초 | 34 | 95% | 5% |
| 600~1,800초 | 52 | 93% | 7% |
| 1,800~3,600초 | 27 | 93% | 7% |
| 3,600초 넘음 | 1 | 0% | 100% |

30분 이하 틱은 Claude Code 캐시를 놓치지 않는다. 30분 넘는 간격의 표본이 작아 신뢰도는 Medium 이다. 다른 runtime 의 캐시는 재지 않았다.

### 2.6 쉬는 동안 간격을 늘리면

같은 구간을 규칙 셋으로 다시 돌렸다. 주기 턴이 한 번이라도 있던 Keeper 15개만 센다. 스크립트는 PR 본문에 있다.

- 입력으로 열린 턴은 실제 시각 그대로 둔다. 저절로 열린 턴이 뒤의 입력을 바꿨을 수 있지만 반영하지 않았다.
- 규칙 셋:
  - 고정: 스스로 깬 턴 끝에서 1,800초마다. 입력 턴과 상관없다.
  - 당기기: 입력 턴이 오면 간격을 시작값으로 돌리고, 다음 시각을 `min(잡힌 시각, 입력 + 시작값)` 으로 당긴다. 스스로 깬 턴 뒤에는 그 사이 입력이 있었으면 시작값, 없었으면 두 배다.
  - 다시 잼: 입력 턴이 오면 다음 시각을 `입력 + 시작값` 으로 다시 잡는다. 스스로 깬 턴 뒤에는 두 배다.

| 규칙 | 상한 1,800초 | 상한 3,600초 | 상한 7,200초 |
|---|---|---|---|
| 고정 | 390 | — | — |
| 당기기 | 375 | 352 | 348 |
| 다시 잼 | 86 | 60 | 56 |

- 실측은 234번이다. 고정 규칙의 시뮬레이션(390)보다 적다. 지금 코드는 주기 경계가 된 사이클에서 반응 턴이 돌아도 그 경계를 채운다. 시뮬레이션은 그것을 보지 않는다. 그래서 절대값보다 비율로 읽는다.
- 당기기는 고정보다 약 11% 적다. 반응이 30분 안에 계속 오는 Keeper 는 지금과 같고, 쉬는 Keeper 만 줄어든다. 주기 턴은 Claude Code 문맥 토큰의 9% 라(§2.2), 전체로는 약 1% 다.
- 다시 잼은 약 86% 적다. 전체로는 약 8% 다. 대신 반응이 계속 오는 Keeper 는 스스로 깨는 턴을 거의 갖지 못한다.
- 시작값을 300초로 두면 다시 잼으로도 751번으로 늘어난다. 입력 턴마다 300·600·1,200초 뒤에 턴이 열리기 때문이다.
- 운영자는 당기기를 골랐다(§1.1-5). 스스로 할 일을 고르는 턴을 바쁜 Keeper 에게서 빼앗지 않는다.

## 3. 지금 코드

### 3.1 넣으면 깬다

- `Keeper_event_queue` 머리 주석: enqueue 는 Event Layer 동작이고, dedup·urgency 는 enqueue 를 늦추지 않는다. Keeper 마다의 wakeup atomic 이 heartbeat sleep 을 끊는다.
- `Keeper_keepalive_signal.wakeup_keeper ?stimulus` 는 입력을 먼저 durable 하게 적고 깨운다.
- `proofs/keeper_scheduling/KeeperSchedulingLaws.v` 의 `krq_safety_invariant_unbounded` 가 이 계약을 무경계로 증명한다.
- urgency(`Immediate | Normal | Low`)는 큐 안 순서만 정한다.
- 예외가 하나 있다. Board 읽기가 잠깐 실패하면 `retain_unavailable_board_routing`(`keeper_keepalive_signal.ml`)이 `Board_routing_pending` 행을 깨우지 않고 넣는다. `board_routing_pending_stimulus` 의 문서 주석이 「This creates no wake or model input」이라고 적는다. 사이클이 읽을 때 경로를 다시 정한다. `Carry` 의 선례다.

### 3.2 깨운 뒤

- heartbeat loop 의 sleep 은 기본이 `Interrupt_on_wakeup` 이다. 깨우기가 오면 바로 사이클을 돈다.
- `Serve_wakeup_after_duration` 은 이미 있다. 깨우기를 기간 끝에 한 번 처리한다. 지금은 provider 쉼에만 쓴다(#34653).
- 사이클은 준비된 큐 입력을 받아 한 턴에 싣는다. 결과 전달이 있는 예약은 같은 답할 곳끼리만 한 턴을 나눈다.
- 채팅 작업은 다른 줄이다. Owner 가 `Chat_operation_store.claim_next ~batch:Keeper_chat_operation_batch.select` 로 집는다.

### 3.3 주기

- 운영의 주기는 `keeper.keepalive_interval_sec = 1800` 이다(`runtime_params.json`). Keeper toml 에 덮어쓰기는 없다.
- 주기 사이클도 큐를 읽는다. `heartbeat_event_intake` 는 깨운 종류로 막지 않는다.
- 모든 Keeper 가 `reactive = true` 다. 그래서 큐에 행이 있으면 사이클이 턴을 연다. `on_demand` Keeper 도 같다.
- scheduled-autonomous gate 가 꺼진 Keeper 는 큐 행이 없는 주기 사이클을 `Scheduled_autonomous_disabled` 로 Skip 한다(`keeper_world_observation.ml` 의 판정). 그래도 `periodic_cadence_after_cycle` 은 `periodic_due` 면 주기 경계를 쓴다.
- `pending_stimulus_remains`(`next_cycle_starts_now` 가 읽는다)는 `~ready:(fun _ -> true)` 로 모든 행을 센다.
- #54338 뒤로는 끝까지 돈 예약 턴도 주기 경계를 채운다.

### 3.4 보낸 사람은 어디서 아나

- 큐 입력(`stimulus`)은 `post_id`·`urgency`·`arrived_at`·`payload` 넷뿐이다. 보낸 사람 종류가 없다.
- 만드는 쪽은 이미 알거나 같은 방법으로 알 수 있다.
  - 작업 공간 메시지: `workspace_message_speaker` 가 가른다. Keeper 등록부에 같은 이름이 있으면 Keeper, 아니면 외부 작성자다. 주석대로 등록부 일치가 증명이고, 이름의 모양으로 가르지 않는다.
  - 완료 판정: `completion_authority = Human_operator | System_llm_agent` 다.
  - 채팅 작업: 저장소의 `speaker_authority` 가 있다.
  - Board 글·댓글: 작성자는 `Agent_id` 다. 같은 등록부 일치로 가를 수 있다.
  - 작업 취소: 취소한 쪽은 `task_terminal_actor` 타입으로 온다. 운영자면 사람이다. agent 면 그 이름이 Keeper 등록부나 Keeper meta 파일에 있는지 `Keeper_producer_route.resolve` 로 읽는다. 파일이 있는데 지금 형식으로 풀리지 않으면 그 이름의 Keeper 로 본다. 이 알림은 다시 보내는 곳이 없어서, 줄을 큐에 두고 그 Keeper 가 다시 시작할 때 읽게 한다. 파일을 읽지 못하면 Keeper 가 아니라고 보지 않고 실패로 돌려준다.

## 4. 제안

### 4.1 깨우기 표

만드는 쪽과 지금 urgency 는 코드에서 읽었다. 「결정」은 §1.1 의 운영자 결정이다.

| 입력 | 만드는 쪽 | 지금 urgency | 깨우기 |
|---|---|---|---|
| `Board_signal` 글·댓글 | Board 쓰기 → `Board_wake`, Keeper 의 cursor 읽기. 두 쪽 모두 큐가 행을 받으면 그 lane 의 Board 사건 메모(`board_queued_events`)에 적는다 | 깨우기 칸을 따른다. `Now` 는 Immediate, `At_tick` 은 Normal, `Carry` 는 Low | 사람이 쓰면 `Now`, Keeper 가 쓰면 `At_tick` |
| `Board_signal` 반응·투표 | Board 쓰기 → `Board_wake` | 같음 | `Carry` (결정) |
| `Board_routing_pending` | Board 부모 읽기 실패 | 경로가 읽히면 될 `Board_signal` 행과 같다. audience 와 사건 종류가 어느 lane 에도 전달될 수 없는 것이면 Normal. 이 행은 Board 읽기가 잠깐 실패한(`Read_source_unavailable`) lane 마다 남는다. 글이나 댓글이 없어서 실패하면 남지 않는다. 글을 못 읽으면 지목받았는지와 상관없이 글쓴이를 뺀 lane 모두가 받는다. 받는 이를 적지 않은 답글이나 반응에서 댓글 목록만 못 읽으면 글 주인은 정상으로 전달받고 나머지 lane 이 받는다. 받는 이를 적지 않은 Public·Internal 새 글은 예외다. 서버에서는 fan-out(`Keeper_board_attention_fanout`)이 이 글을 맡고 읽기 실패를 metric 과 경고 로그로만 남긴다. 이 행은 남지 않는다 | `Carry` (지금도 깨우지 않음) |
| `Board_attention` | `keeper_board_attention_candidate` | Normal | `Carry` (결정) |
| `Bootstrap` | `keeper_supervisor_launch` | Normal | `Now` |
| `Schedule_due` | `server_schedule_consumers` | 예약 body 가 정함 | `Now` (예약이 시각을 정함) |
| `Connector_attention` | `server_connector_attention_delivery` | Low | `Now` (결정) |
| `Hitl_resolved` | 승인 큐 | Immediate | `Now` (결정) |
| `Ask_answered` | `keeper_ask_answer_wake` | 깨우기 칸을 따른다 | `Now` (결정) |
| `Tool_result_ready` | `keeper_client_tool_outbox_wake` | Immediate | `Now` (결정) |
| `Composition_completed` | `keeper_composition_completion_wake` | Immediate | `Now` (결정) |
| `Task_outcome` | `keeper_task_outcome_wake` | Immediate | `Carry` (결정) |
| `Completion_authority_rejected` | `completion_authority_wakeup` | Immediate | `Human_operator` 면 `Now`, `System_llm_agent` 면 `At_tick` |
| `Task_cancelled` | `keeper_task_cancellation_wake` | 깨우기 칸을 따른다 | 사람이 취소하면 `Now`, Keeper 가 취소하면 `At_tick` |
| `Workspace_message` | `server_bootstrap_loops` | Immediate | 외부 작성자면 `Now`, Keeper 면 `At_tick` |
| `Delegate_completed` | `keeper_delegate_completion_wake` | Immediate | `At_tick` |
| 채팅 작업 | 채팅 저장소 | 별도 줄 | Keeper 가 보내면 `At_tick`, 사람·외부면 `Now` |
| 주기 | heartbeat loop | — | 틱 격자 위(§4.4) |

- 이 표는 손으로 적었다. 구현 PR 은 이 표를 입력 종류와 보낸 사람 종류의 `match` 로 바꾼다. 새 payload 가 생기면 컴파일러가 빈 칸을 알린다.
- `At_tick` 은 다른 Keeper 가 만든 입력에만 붙는다.
- Board 사건 메모: 큐가 Board 글·댓글 행을 받으면(`Stimulus_enqueued`, `Stimulus_already_present`) 그 lane 의 registry entry 에 사건과 cursor 자리를 메모리로 적는다.
  - 적는 곳은 셋이다. hook 의 `Deliver`, hook 의 `Board_routing_pending` 보존, cursor 읽기의 `Deliver`. 큐가 거절하거나 실패하면 적지 않는다.
  - 묻는 곳은 cursor 읽기의 `Deliver` 하나다. 메모에 같은 사건이 있으면 행을 새로 넣지 않는다. 같은 사건인지는 큐의 진입 정체(`admission_identity_equal`)로만 가른다.
  - cursor 를 옮길 때 같은 갱신에서 cursor 가 지난 사건을 지운다. cursor 를 0 으로 되돌릴 때도 비운다. 디스크에 쓰지 않는다.
  - 까닭: hook 이 넣은 행을 턴이 소비한 뒤에는 큐에 그 사건의 흔적이 없어서, cursor 읽기가 같은 사건을 다시 넣었다.
  - Board 사건 하나는 lane 마다 입력 하나다. 두 번째 행은 입력이 아니라 같은 사건을 두 번 만든 것이고, 큐는 여전히 들어온 행을 지우지 않는다. §0 의 「버리거나 중복을 지우는 입력은 없다」와 §10 「하지 않는 것」의 「입력을 버리거나 중복을 지우는 일」은 이 메모와 부딪히지 않는다.

### 4.2 바로 | 틱 | 실림 — 만드는 쪽이 고른다

- 입력을 만드는 쪽이 `Now | At_tick | Carry` 중 하나를 고른다. 입력 종류와 보낸 사람 종류를 `match` 로 빠짐없이 적는다.
  - `Now`: 지금처럼 적고 깨운다.
  - `At_tick`: 적고, 그 Keeper 의 다음 틱 경계에 깨운다(§4.3).
  - `Carry`: 적기만 한다. 다음에 열리는 턴에 실린다. 어느 까닭으로 열린 턴이든 된다.
- 보낸 사람 종류는 만드는 쪽에서 타입으로 읽는다(§3.4). 이름의 모양이나 접두어로 가르지 않는다.
- 만드는 쪽이 고른 깨우기 종류를 큐 행에 typed 필드로 적는다. 보낸 사람이 아니라 만드는 쪽의 결정을 적는 것이다.
  - 까닭: 턴을 열지 정하는 판정도 그 행이 깨우기를 올렸는지 알아야 한다. 같은 Board 댓글이라도 사람이 쓰면 `Now`, Keeper 가 쓰면 `At_tick` 이라, payload 만으로는 가를 수 없다.
  - 필드가 없으면 판정이 보낸 사람을 다시 추론해야 한다. 그러면 이름으로 가르는 문자열 분류가 된다. 프로세스 메모리에 두면 재시작과 깨우기 신호가 늦게 남는 경우(§5.1 `LateWake`)에 맞지 않는다.
- 「깨우기를 올렸나」는 한 함수가 계산한다. `Now` 는 늘 참, `At_tick` 은 `arrived_at` 뒤 첫 틱 경계가 지났으면 참, `Carry` 는 늘 거짓이다. 틱이 `Off` 면 `At_tick` 도 늘 참이다.
- 이 함수를 세 곳이 같이 부른다. 세 곳을 손으로 따로 맞추지 않는다.
  - `keeper_cycle_decision` 의 `Board_event_pending`. 지금 `has_pending_board_activity` 는 반응·투표를 포함해 모든 pending 이벤트를 센다.
  - `event_queue_trigger_of_stimulus`. `Task_outcome` 은 trigger 와 observation 주입 두 길로 들어온다.
  - `pending_stimulus_remains`. `peek_when_result` 가 이미 `~ready` 를 받으니, 이 함수를 넘기면 된다.
- `Carry` 행은 주기 경계가 된 사이클에서만 턴을 연다. 그 밖의 사이클에서 `Carry` 행만으로 턴을 열지 않는다(§5.5-3, `TurnHasCause`).
- 주기 경계가 된 사이클은 `Carry` 가 기다리면 gate 와 상관없이 턴을 연다(§5.5-5).
  - 지금은 큐 행이 있으면 판정이 그 행을 반응형 트리거로 세어 턴을 연다. 그래서 지금은 문제가 없다.
  - gate 가 꺼진 Keeper 가 주기 사이클을 Skip 하는 것은 큐 행이 없을 때뿐이다(§3.3).
  - 문제는 `Carry` 를 반응형 트리거에서 빼는 순간(§5.5-3) 생긴다. 그래서 §5.5-5 는 §5.5-3 보다 먼저, 늦어도 같은 PR 에 들어가야 한다.
- 그래서 `Carry` 가 기다리는 시간의 상한은 주기 하나와 턴 하나다(§5.2 `CarryAgeBound`). 쉬는 간격이 늘어나면(§4.4) 주기 하나는 그 Keeper 의 상한(기본 2시간)이다.
- 입력의 뜻과 보낸 사람을 타입으로 가르는 일이라 시간 장치가 아니다.

### 4.3 틱 경계 — 언제 깨는가

**정의.**
- Keeper k 의 틱 경계는 `n × T + offset(k)` 다. T 는 틱 길이다.
- `offset(k)` 는 Keeper 이름에서 정해지는 고정값이다(0 ≤ offset < T). 모든 Keeper 가 같은 초에 함께 출발하지 않게 한다.
- 경계는 마지막 턴 시각에서 재지 않는다. 그래서 cooldown 이 아니다.

**깨우는 규칙.**
- `At_tick` 입력이 들어오면 적기만 한다. 깨우기는 그 Keeper 의 다음 경계에 한 번 보낸다.
- 경계에 기다리던 입력이 있으면 턴을 연다. 한 턴에 묶을 수 없는 입력(답할 곳이 다른 예약 등)이 남으면 이어서 다음 턴을 연다. 다음 경계를 기다리지 않는다.
- 그래서 턴 수에 상한을 두지 않는다. 깨우는 시각만 경계로 모은다.

**받는 규칙(그대로).**
- 어느 까닭으로 열린 턴이든, 그때 기다리던 입력을 모두 가져간다. 사람이 연 턴, 주기 턴, 예약 턴도 같다.
- 그래서 경계 전에 `At_tick` 입력이 와 있으면, `Now` 입력이 연 턴에 같이 실릴 수 있다. 도착 시각으로 거르지 않는다.

**설정.**
- 틱 길이는 runtime.toml 의 `heartbeat.turn_tick_sec` 하나이고, 저장하면 바로 듣는다. 코드의 타입은 `Off | Every of seconds` 이고 값은 `"off"` 또는 초다. 0 같은 특별한 값으로 끄지 않는다.
- 출하값은 300초다(§1.1-4, 2026-12-09 운영자 결정). 패치베이의 `at_tick` 케이블과 heartbeat loop 가 같은 설정을 읽는다.

**구현 지점(스케치).**
- 깨우는 쪽: 만드는 쪽이 `wakeup_keeper` 에 깨우기 종류를 넘긴다. `wakeup_keeper` 는 보낸 사람을 추론하지 않는다. `At_tick` 이면 wakeup atomic 대신 「다음 경계에 깨움」을 건다.
- heartbeat loop: sleep 길이를 「주기 경계」와 「걸린 틱 경계」 중 이른 쪽으로 잡는다. `Now` 깨우기는 지금처럼 sleep 을 끊는다(`Interrupt_on_wakeup`).
- 턴이 끝난 뒤 남은 입력이 이미 받은 묶음에서 나온 것이면 바로 다음 턴을 연다(`next_cycle_starts_now`, 지금과 같음). 턴 도중 새로 온 `At_tick` 입력은 다음 경계를 기다린다.
- 채팅 줄: Keeper 가 보낸 작업은 경계에서만 claim 을 시작한다. 사람·외부가 보낸 작업은 지금처럼 바로 claim 한다. claim 하면 기다리던 작업을 봉투째 함께 집는다(선행 조건).

**선행 조건.**
- 출처가 다른 채팅을 봉투째 한 턴에 넣는 일(묶음 RFC §4.2·§4.3)이 먼저다. 출처는 지금 `select` 가 묶는 기준(답할 곳·보낸 쪽·지시·화면)이다.
- 지금 `select` 는 같은 출처의 연속 구간만 묶는다. 틱만 넣으면 출처 수만큼 경계마다 턴이 이어진다(§5.3 `bug_krq_claim_one_source_and_one_turn_per_tick`). 턴 수는 줄지 않고 지연만 는다.

### 4.4 주기와 하나로

- 주기 턴도 틱 격자 위에서 연다. 주기 경계가 되면 그 뒤 첫 틱 경계에서 연다.
- #54338 의 규칙(끝까지 돈 예약 턴이 주기 경계를 채움)은 그대로다.
- 그러면 Keeper 마다 시계가 틱 하나로 모인다. 예약만 자기 시각을 따로 가진다.

**서버가 뜰 때.**
- 모든 Keeper 가 한꺼번에 살아난다. 그래서 스스로 깨는 첫 턴을 그 Keeper 의 다음 틱 경계로 미룬다. 틱까지 미루는 것은 이 턴 하나다.
- 큐에 남아 있던 입력은 자기 종류대로 깨운다. `Now` 는 바로, `At_tick` 은 다음 경계에 턴을 열고, `Carry` 는 다음에 열리는 턴에 실린다.
- 턴은 열 때 정한 도구를 끝까지 쓴다. 그래서 첫 턴은 그 Keeper 가 읽는 Add-on 이 뜰 때까지 기다린다. 끝내 뜨지 않는 Add-on 은 두 번째 틱 경계까지만 기다린다.
- 어느 Keeper 가 어느 Add-on 을 읽는지는 서버가 선언을 한 번 다 훑어야 안다. 그때까지는 모든 Keeper 가 기다린다.
- 기다리는 동안 온 승인은 그 승인을 기다리던 요청에 바로 넘긴다. 이 일에는 턴이 필요 없다.
- Keeper 하나를 새로 띄우거나 다시 띄우면 첫 사이클을 바로 돈다.

**쉬는 간격.**
- 반응이 없을 때 Keeper 가 스스로 깨는 간격은 시작값에서 두 배씩 늘어 상한에서 멈춘다. 기본은 30분 → 1시간 → 2시간이다(§1.1-5).
- 루프는 간격이 아니라 다음 도래 시각을 들고 있는다. 그 시각은 사이클이 끝날 때 정한다.
  - 스스로 깬 턴이 끝나면: 그 사이 반응 턴이 있었으면 간격은 시작값, 없었으면 두 배다(상한까지). 다음 도래는 `끝 + 간격` 이다.
  - 끝까지 돈 예약 턴이 끝나면: #54338 대로 주기 경계를 채운다. 간격은 시작값, 다음 도래는 `끝 + 시작값` 이다.
  - 그 밖의 반응 턴이 끝나면: 간격은 시작값이다. 다음 도래는 `min(잡힌 도래, 끝 + 시작값)` 이다. 당기기만 하고 늦추지 않는다. 그래서 반응이 이미 도래한 주기를 굶기지 않는다.
- 반응 턴은 깨우기를 올린 입력(`Now`·`At_tick`)으로 열린 턴이다. 끝까지 돌았는지와 상관없이 위 셋째 줄을 따른다.
  - 실패하거나 체크포인트에서 멈춘 턴은 깨우기를 올린 행을 큐에 남긴다. 다음 도래가 `끝 + 시작값` 안으로 당겨지니, 다시 해 보는 것은 지금처럼 최대 30분 안이다.
  - 다음 도래를 사이클 끝에 정해 두므로, 간격이 줄어드는 순간 이미 지난 경계가 생기지 않는다. 반응 턴 바로 뒤에 스스로 깨는 턴이 붙지 않는다.
  - 까닭: 주기 경계는 진척 없는 턴을 다시 해 보는 타이머이기도 하다(`due_schedule_service_of_cycle` 주석). 처리되지 않은 반응이 남았다는 것은 반응이 이미 왔다는 뜻이다.
- `Carry` 입력만 실린 턴은 반응이 아니다. 시작값으로 돌리지 않는다.
- 스스로 깬 턴이 실패해도 간격은 위 첫째 줄대로 정한다.
- 간격은 Keeper 마다 따로 센다. 한 Keeper 가 바빠도 다른 Keeper 의 간격은 그대로 늘어난다.

**쉬는 간격의 설정.**
- 값은 `{ start; cap }` 한 쌍이다. `start ≤ cap` 이 아니면 설정을 읽을 때 거절한다. 늘리지 않으려면 `start = cap` 으로 둔다.
- 전체 기본값: runtime.toml 에 둔다. 지금 `heartbeat.interval_sec` 가 시작값 자리다.
- Keeper 마다 덮어쓰기: Keeper 설정(TOML)에 `activation_mode` 와 같이 둔다. 정하지 않은 Keeper 는 기본값을 쓴다.
  - `masc_keeper_up` 이 revision compare-and-swap 으로 쓴다. 충돌하면 아무것도 바꾸지 않고 실패한다(`keeper_config_revision_conflict`).
  - 돌고 있는 Keeper 에는 hot-reload 가 한 sweep(약 30초) 안에 적용한다. 서버를 다시 시작하지 않아도 된다.
  - 구현은 `rg -n activation_mode lib/` 로 그 값이 지나는 곳(profile 기본값, meta overlay, owner reducer 의 `Update_profile`, `masc_keeper_up` 인자, snapshot)을 따라간다.
  - 루프가 간격을 읽는 곳은 지금 `Keeper_heartbeat_snapshot.keepalive_interval_sec` 를 부르는 두 곳(주기 도래 판단, sleep 길이)이다. 지금 `periodic_cadence` 는 `After_periodic completed_at` 을 들고 읽을 때마다 간격을 더한다. 이것을 다음 도래 시각을 드는 값으로 바꾸면 두 곳이 같은 값을 읽는다.
- 예약이 잦은 Keeper 는 예약 턴이 간격을 계속 시작값으로 돌린다. 그런 Keeper 는 덮어쓰기가 없어도 늘 30분 안에 움직인다.

### 4.5 결정론과 비결정론의 경계

- masc 가 정한다(결정론):
  - 입력 종류와 보낸 사람 종류마다 `Now`·`At_tick`·`Carry`(타입)
  - 틱 경계(설정과 Keeper 이름)
  - 쉬는 간격의 시작값과 상한(전체 기본값과 Keeper 마다의 덮어쓰기)
- Keeper 가 정한다(비결정론): 받은 묶음에서 무엇이 낡았는지, 무엇부터 할지, 답을 어떻게 쓸지.
- 새로 저장하는 것은 둘이고, 성격이 다르다.
  - 큐 행의 깨우기 종류: 입력이 생길 때 만드는 쪽이 정한 사실이다. 쓸 때 정하고, 읽을 때 다시 추론하지 않는다.
  - Keeper 설정의 쉬는 간격 덮어쓰기: 운영자가 선언한 값이다. `activation_mode` 처럼 저장한다.
- 틱 경계는 시계와 설정에서 계산한다. 쉬는 간격이 지금 몇 단계인지는 프로세스 메모리에만 둔다. 재시작하면 시작값부터 다시 센다.

## 5. 불변식과 Rocq 증명

형식 모델과 증명은 `proofs/keeper_scheduling/KeeperSchedulingLaws.v`(Section 2e)에 있으며 `bash proofs/verify.sh`로 검증한다(§8).

### 5.1 모델

- Keeper 하나의 큐다. 입력의 깨우기 종류는 §4.2 의 셋이다(모델 이름 `now`·`at_tick`·`carry`).
  - `Now`: 넣을 때 깨운다.
  - `At_tick`: 다음 틱 경계에서 깨운다. 그때 기다리던 `At_tick` 입력을 모두 한 번에 깨운다.
  - `Carry`: 깨우지 않는다.
- 입력마다 출처(`source`)가 있다. 출처는 지금 `select` 가 묶음을 가르는 기준이다(묶음 RFC §2.2). 보낸 사람 종류(§3.4)와 다르다. `bug_krq_claim_one_source_and_one_turn_per_tick` 반례 정리만 출처를 쓴다.
- 어느 까닭으로 열린 턴이든 기다리던 입력을 모두 가져간다.
- 시간은 틱 경계로 센다. 턴 하나는 `TurnBound` 경계 안에 끝난다.
- 쉬는 간격은 `Period` 경계를 넘지 않는다. `Period` 는 그 Keeper 의 상한(기본 2시간)이다.
  - 간격은 사이클이 끝날 때마다 1 부터 `Period` 사이의 아무 값으로 바뀔 수 있다. 자는 동안에는 잠들 때 정한 간격을 쓴다.
  - §4.4 의 두 배 늘리기, 시작값으로 되돌리기, Keeper 마다의 덮어쓰기가 모두 이 안에 든다. 그래서 늘어나는 모양을 따로 모델링하지 않는다.
- 깨운 Keeper 는 다음 경계 전에 사이클을 연다.
- 주기 경계는 그 경계에서 연 턴이 끝날 때 채운다(`periodic_cadence_after_cycle`).
- 지금 코드는 깨우기 신호를 먼저 소비하고, 큐는 턴이 나중에 가져간다.
  - 그 사이에 온 입력은 이번 턴에 실리지만 깨우기 신호는 남는다. 모델의 `LateWake` 가 이 경우다.
  - 남은 신호가 연 사이클은 턴을 열지 않는다.

### 5.2 지키는 성질

| 이름 | 뜻 |
|---|---|
| `NowRoutable` | 기다리는 `Now` 입력에는 깨우기 신호나 도는 턴이 있다 |
| `RaisedRoutable` | 깨우기를 올린 입력에는 깨우기 신호나 도는 턴이 있다 |
| `NowAgeBound` | `Now` 입력은 도는 턴 하나(`TurnBound`)보다 오래 기다리지 않는다 |
| `AtTickAgeBound` | `At_tick` 입력은 `max(1, TurnBound)` 보다 오래 기다리지 않는다. 입력 수와 출처 수에 상관없다 |
| `CarryAgeBound` | `Carry` 입력은 간격의 상한과 턴 하나(`Period + TurnBound`)보다 오래 기다리지 않는다 |
| `TurnHasCause` | 턴은 깨우기를 올린 입력이 있거나 주기 경계가 될 때만 열린다 |
| `CarryAgeBound`·진행 결합 | `krq_safety_invariant_unbounded`가 모든 대기 입력의 유한 나이 상한(`turn_bound`, `max(1, turn_bound)`, `period + turn_bound`)을 보존한다(별도 무한 트레이스 공정성 활성 정리는 미포함) |

- 나이 상한 셋은 하나씩 낮추면 정상 모델에서도 깨진다. 상한이 실제로 닿는 값이라는 뜻이다.
- `Carry` 의 상한이 「간격의 상한과 턴 하나」인 까닭: 주기 경계는 그 경계에서 연 턴이 끝날 때 채워진다. 그 턴이 입력을 가져간 직후 온 `Carry` 는 턴이 끝난 뒤 간격 하나를 더 기다린다.
- 간격이 `1 <= interval <= period` 범위에서 어떻게 바뀌든, 임의의 `period >= 1`, `turn_bound >= 1`과 무경계 입력 수·출처 수에 대해 `krq_safety_invariant_unbounded`가 공리 없이 증명한다.
- 서버가 뜬 순간부터도 같다. 남아 있던 입력은 몇 개든 그 순간에 하나씩 들어온 것과 같다(`krq_a_start_keeps_every_bound`).
- 서버가 뜬 뒤 정해진 시각까지 아무 턴도 열지 않으면, 상한은 길어야 그 시각만큼 늘어난다(`krq_a_held_start_adds_at_most_the_hold`). Add-on 을 기다리는 첫 턴(§4.4)이 이 경우이고, 그 시각은 늦어도 두 번째 틱 경계다.

### 5.3 일부러 심은 결함과 반례 정리

결함 동작마다 구성적 반례 정리로 안전성·나이 상한 위반을 증명한다.

| 정리 | 결함 동작 | 깨지는 성질 |
|---|---|---|
| `bug_krq_missed_wake_and_now_waits_and_unraised_turn` | 깨우기 신호 유실 / `Now` 경계 대기 / 미상승 입력에 대한 턴 개시 | `RaisedRoutable`, `NowRoutable`, `TurnHasCause` |
| `bug_krq_claim_one_source_and_one_turn_per_tick` | 가장 오래된 출처만 claim / 남은 입력의 깨우기까지 상실 | `AtTickAgeBound`, `RaisedRoutable` |
| `bug_krq_periodic_skips_carry_and_interval_past_cap` | 주기 사이클이 `Carry`를 두고 경계 소비 / 턴 종료 시 간격이 `period` 초과 | `CarryAgeBound` |
| `bug_krq_a_start_delay_holds_waiting_rows` | 서버가 뜬 뒤 턴 하나보다 오래 아무 턴도 열지 않음 | `NowAgeBound` |

- `bug_krq_claim_one_source_and_one_turn_per_tick` 는 §4.3 선행 조건의 근거다.
  - 반례: `Carry` 입력(출처 1)과 `At_tick` 입력(출처 2)이 같이 기다릴 때 경계 뒤 턴이 출처 1 만 가져가면 다음 경계에서 `At_tick` 입력의 나이가 `max(1, turn_bound)`를 넘는다.
  - 남은 입력의 깨우기까지 버리면 한 턴에 못 실은 입력을 다음 경계까지 아무도 맡지 않는다.
- `bug_krq_periodic_skips_carry_and_interval_past_cap` 는 §4.4 의 「상한에서 멈춘다」가 `Carry` 의 상한을 받친다는 근거다.
  - 주기 사이클이 `Carry`를 남기고 경계를 소비하거나, 턴 종료 시 `interval > period`로 설정되면 `Carry` 대기 시간이 `period + turn_bound`를 넘는다.

### 5.4 검증 결과

`bash proofs/verify.sh`(고정된 Rocq 컨테이너)가 `krq_safety_invariant_unbounded`, `krq_a_start_keeps_every_bound`, `krq_a_held_start_adds_at_most_the_hold`와 위 반례 정리가 모두 `Closed under the global context`(공리 0개)임을 확인한다. 임의의 자연수 `period >= 1`, `turn_bound >= 1`과 무경계 시각·입력·출처에 대해 성립한다.

### 5.5 구현이 지킬 것

모델의 성질은 아래를 지킬 때만 코드에서도 선다.

1. `Now` 입력은 넣을 때 깨운다(`NowRoutable`).
2. 틱 경계는 그때 기다리던 `At_tick` 입력을 개수와 상관없이 모두 깨운다. 턴은 기다리던 입력을 출처와 상관없이 모두 가져간다(`AtTickAgeBound`).
3. 판정은 깨우기를 올린 입력이 있거나 주기·예약 시각이 될 때만 턴을 연다. `Carry` 행이나 경계 전 `At_tick` 행만 있으면 턴을 열지 않는다(`TurnHasCause`).
4. `pending_stimulus_remains`(`next_cycle_starts_now` 가 읽는다)는 깨우기를 올린 행만 센다. 아니면 턴 도중 들어온 Carry 가 턴이 끝나자마자 다음 사이클을 연다.
5. 주기 경계가 된 사이클은 Carry 가 기다리면 턴을 연다(`CarryAgeBound`).
   - 지금 판정은 scheduled-autonomous gate 가 꺼진 Keeper 의 주기 사이클을 `Scheduled_autonomous_disabled` 로 Skip 한다.
   - 그래도 `periodic_cadence_after_cycle` 은 주기 경계를 쓴다.
   - 이대로 Carry 를 켜면, 그 Keeper 의 Carry 는 깨우기를 올린 입력이 올 때까지 실리지 않는다(`bug_krq_periodic_skips_carry_and_interval_past_cap`의 첫째 반례).
6. 쉬는 간격은 상한을 넘지 않는다. 자는 Keeper 는 잠들 때 정한 간격보다 늦게 깨지 않는다(`CarryAgeBound`, `bug_krq_periodic_skips_carry_and_interval_past_cap`의 둘째 반례).
   - 덮어쓰기로 상한을 낮추면, 그때 자던 잠은 옛 간격으로 끝날 수 있다. 그 잠 하나에서는 옛 상한이 `Period` 다.

### 5.6 모델 밖

- 예약 전달의 답할 곳 갈래(§3.2). 예약은 제 시각에 깨고, 이 RFC 는 예약의 묶음 규칙을 바꾸지 않는다.
- Keeper 여럿과 고정 시차(`offset(k)`). Keeper 하나의 모델에서는 보이지 않는다. 같은 초에 몰리는지는 §8 에서 잰다.
- provider 쉼(`Serve_wakeup_after_duration`). 쉬는 동안은 `Now` 입력도 쉼이 끝날 때까지 기다린다. `NowAgeBound` 는 쉼이 없을 때의 값이다.
- 실패하거나 체크포인트에서 멈춘 턴. 모델의 `CycleStart` 는 기다리던 입력을 한 번에 가져가 모두 처리한다. 그래서 §5.2 의 나이 상한은 턴이 끝까지 돌 때만 선다.
  - 실패한 사이클은 받은 행을 ack 하지 않는다(`stimuli_acked = false`). 그 행은 큐에 남는다. 그래서 나이 상한 셋에는 실패 한 번마다 턴 하나와 다시 해 보기까지의 기다림이 더해진다. 그 기다림은 시작값 이하다(기본 30분 = 틱 6개).
  - 그런 턴이 남긴 행은 시작값 간격(§4.4)으로 다시 시도한다.
- 실패한 턴을 이어 받는 사이클(`cycle_wake = Deferred_runtime_lane`, 판정의 `deferred_runtime_lane_pending`). 입력도 주기도 아닌 세 번째 원인이다. 구현은 `TurnHasCause` 를 옮길 때 이 사이클을 막지 않는다.
  - 이어 받기는 남은 후보가 줄어드는 만큼만 이어진다(`after_failure` 주석). 후보가 떨어지면 provider 쉼과 같다.

## 6. Librarian 제약

- 봉투가 커지면 턴의 첫 요청이 커진다.
- 다음 턴의 예상 최대치(`Keeper_model_input_ledger.next_turn_peak`)가 runtime 의 입력 한도를 넘으면, `Keeper_carried_range.past_max_context` 가 요청의 시작을 뒤로 옮긴다.
- 옮기는 자리는 그 Keeper 의 기억 쓰는 쪽이 읽은 끝에 달렸다.
  - 읽은 끝(`Covered`)이 창의 시작보다 뒤면 그 끝으로 옮긴다(`Librarian_point_at_max_context`). 요청에서 빠지는 메시지는 이미 Memory 에 있다.
  - 읽은 끝이 없거나 창의 시작보다 앞이면 지금 턴의 시작으로 옮긴다(`Turn_start_at_max_context`). 창의 시작과 턴 시작 사이의 메시지는 요청에도 Memory 에도 없다.
- 지금 운영에는 `librarian_memory` lane 표가 없다. 쓰는 쪽에 읽은 끝이 없으니, 창을 넘는 요청은 턴 시작으로 옮겨진다.
- 그래서 묶음을 키우는 단계(§8 의 5·6)는 Librarian 컷을 설치하고 `librarian_memory` lane 을 켠 뒤(§8 의 4)에 둔다. #54335(`RFC-official-client-start-seed-window.md`)도 같은 까닭으로 컷 설치 뒤에 켠다.
- 켠 뒤에는 W2 경보로 본다.
  - W2 는 요청이 읽은 끝보다 뒤에서 시작해, 요청에도 Memory 에도 없는 메시지가 생긴 Keeper 에 뜬다(`Keeper_request_start.standing` 의 `Behind`, #54344).
  - §8 은 W2 가 늘면 끈다.
- 쓰는 쪽은 maintenance tick(60초)마다 깨어 턴 기록을 따라간다. 턴 수가 줄면 턴 사이에 따라잡을 시간이 는다. 이 효과는 재지 않았다. §8 의 W2 수로 본다.
- 이 RFC 는 턴이 무엇을 받는지 바꾸지 않는다. 그래서 runtime 을 넘는 턴을 이어 붙이는 규칙(`Keeper_turn_bridge`)도 그대로다.

## 7. 무엇이 나빠지나

- 다른 Keeper 가 만든 입력에 대한 응답이 최대 틱 하나만큼 늦다. 위임 → 결과 → 다음 일처럼 이어지는 사슬은 한 단계마다 틱 하나까지 늦어진다(300초 틱이면 단계마다 최대 5분).
- `Carry` 입력(관심 판정 글, 반응·투표, 승인된 완료)은 다른 턴이 열릴 때까지 기다린다. 쉬는 간격이 상한까지 늘어난 Keeper 에서는 최대 2시간이다.
- 할 일이 남은 Keeper 도 반응이 없으면 최대 2시간에 한 번만 스스로 움직인다. 입력 없이 스스로 깬 턴이 실패하면, 다시 해 보는 것도 그 간격 뒤다. 그런 Keeper 는 쉬는 간격을 따로 짧게 둔다.
- 반응이 남은 채 실패한 턴은 지금처럼 최대 30분 안에 다시 해 본다(§4.4).
- 턴 하나가 받는 입력이 많아져 턴이 길어진다. 첫 요청이 커진다(§6).
- 틱보다 긴 턴을 도는 Keeper 는 효과가 작다. 턴이 끝나면 이미 지난 경계의 입력을 바로 받는다.
- 예약 간격이 틱보다 짧아도 예약은 제 시각에 깬다. 예약을 틱으로 늦추지 않는다.

## 8. 켜는 순서와 판정 기준

**순서.**
1. 깨우기 표를 `match` 로 바꾸고 `Now | At_tick | Carry` 를 넣는다. 그 값을 큐 행에 적는다(저장 형식 hard cut, 배포 안내에 Fresh state 항목을 둔다). 기본은 모두 `Now` 다(동작 변화 없음). 같은 단계에서 §5.5 의 1~5 를 코드에 넣는다. `pending_stimulus_remains` 는 깨우기를 올린 행만 세고, 주기 경계가 된 사이클은 `Carry` 가 있으면 gate 와 상관없이 턴을 연다. 불변식은 `proofs/keeper_scheduling/KeeperSchedulingLaws.v` 를 따른다(§5).
2. Board 글·댓글과 작업 취소의 보낸 사람 종류를 만드는 쪽에서 등록부 일치로 읽는다(§3.4).
3. 묶음 RFC §4.2·§4.3(봉투 묶음)을 구현한다.
4. Librarian 컷을 설치하고 `librarian_memory` lane 을 켠다.
5. §1.1-2 의 `Carry` 를 켠다.
6. `heartbeat.turn_tick_sec` 는 출하값 300초로 켜져 있다. 이 단계는 끝났다.
7. 쉬는 간격을 켠다. 전체 기본값은 30분 → 2시간이다. Keeper 마다의 덮어쓰기는 이 단계에서 같이 넣는다. 이 단계는 §5.5-6 을 지킨다.

**판정.** 켜기 전과 켠 뒤를 같은 길이 구간으로 잰다.
- Keeper 마다 연 턴 수, 입력 종류별 턴 수(§2.1 의 셈)
- 출처별 문맥 토큰(§2.2 의 셈)
- cache_read 몫(§2.5 의 셈)
- 입력 종류별 도착 → 턴 시작 지연. 반응 원장(`Keeper_reaction_ledger`)의 stimulus → `Turn_started` 로 잰다. 켜기 전 값부터 먼저 잰다.
- 저절로 열린 턴 수(§2.6 의 셈), Keeper 마다 쉬는 간격이 어디까지 늘었는지, 반응 턴 바로 뒤(틱 하나 안)에 스스로 깬 턴이 열린 수
- 새 세션 첫 요청이 자기 창을 넘은 비율, W2 경보 수
- 첫 턴 실패 수

`Now` 입력의 지연이 늘거나, 첫 턴 실패나 W2 경보가 늘면 끈다.

## 9. 열린 질문

1. 다른 runtime(Codex, Agent Core, HTTP provider)의 캐시 유지 시간은 재지 않았다.
2. `offset(k)` 를 이름에서 정하면, Keeper 이름을 바꿀 때 경계가 옮겨진다. 문제가 되는지 본다.
3. 여러 계정 배포(`is_multi_account`)에서 틱을 어디서 세는지 정해야 한다.
4. 큐 입력 없이 열린 턴 20번이 어디서 왔는지 아직 나누지 못했다(§2.1).
5. Board 가 내려간 동안 다시 남긴 routing 행이 사이클을 이어 여는가. 코드를 읽은 답은 「한 번은 더 열 수 있지만 이어 열지는 않는다」다(시험은 돌리지 않았다).
   - `next_cycle_starts_now` 는 `stimuli_acked` 일 때만 큐를 본다.
   - `stimuli_acked` 는 접수한 입력이 하나 이상이고 영수증이나 철회로 모두 정산됐을 때 참이다. 체크포인트도 이 조건을 충족할 수 있다. 보관할 입력이 남거나 턴이 열리지 않았으면 거짓이다. 예약 완료에 필요한 영수증은 별도로 판정한다.
   - §5.5-4 가 들어가면 `Carry` 인 routing 행은 아예 세지 않는다.

## 10. 하지 않는 것

- 입력을 버리거나 중복을 지우는 일
- 턴 수나 묶음 크기의 상한
- 입력의 깨우기를 마지막 턴에서 재서 늦추는 일(cooldown). §4.4 의 쉬는 간격은 반응이 없을 때 스스로 깨는 턴에만 쓴다.
- 업무 종류(리뷰, 배포 등)로 가르는 일
- 이름의 모양이나 접두어로 보낸 사람을 가르는 일
- 도는 턴을 끊는 일
- Keeper 지시나 프롬프트에 「덜 깨라」를 적는 일
