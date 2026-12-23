---
rfc: "board-attention-failure-reaches-the-keeper"
title: "판단에 실패한 Board 글은 운영자를 기다리지 않고 그 Keeper 에게 사실로 간다"
status: Draft
created: 2026-12-07
updated: 2026-12-23
author: claude
supersedes: []
superseded_by: null
related: ["exact-request-waits-only-for-a-seat", "one-slot-fault-judgment-for-every-walk", "exact-lane-waits-for-a-stated-reset", "keeper-reaction-and-queue", "curator-narrows-a-refused-batch-and-sets-a-refused-fact-aside"]
---

# RFC: 판단에 실패한 Board 글은 운영자를 기다리지 않고 그 Keeper 에게 사실로 간다

이슈 #54497 의 설계다. 코드 위치는 main `7357d43604c` 기준이다. 이 문서는 코드를 바꾸지 않는다.

## 0. 요약

- Keeper 는 자기에게 직접 오지 않은 Board 글을 볼지 판단 lane 에 묻는다(Board attention).
- 판단이 끝내 실패하면 그 글은 격리(`Quarantine`)된다. 운영자가 `Acknowledge_and_requeue` 로 다시 넣기 전에는 그 Keeper 에게 가지 않는다.
- 12-07 16:35 KST 에 격리된 후보는 402건이다. 11-23 에는 20건이었다. 12-01~07 에만 368건이 생겼다.
- 그 368건 중 360건은 글 내용과 무관하게 실패했다. 판단 lane 의 slot 이 돈·한도·자리 사정으로 답하지 못했다(§1).
- 이 RFC 는 실패를 이미 있는 typed 값으로 세 갈래로 나눈다(R1).
  - lane 사정이면 지금처럼 `Ready` 에서 기다린다. Keeper 에게는 아무것도 가지 않는다.
  - 입력 탓일 수 있으면 판단 실패다. 그 사실이 그 Keeper 에게 한 번 간다. 그 글을 읽을지는 Keeper 가 정한다.
  - masc 기록이 고장 났으면 파티션이 `Blocked` 로 남는다. 운영자가 읽기 전용 보기로 본다. 그 Keeper 가 다시 시작하면 `Ready` 로 돌아가 한 번 더 판단한다(R7).
- 운영자가 다시 넣는 명령은 지운다. 서버는 실패한 후보를 다시 판단하지 않는다. 숫자 상한이나 cooldown 없이 상태로 멈춘다.
- 이 RFC 는 #57726 과 main 에 병합된 #57728 위에 선다(§1.4). 두 변경이 자리가 찬 slot 을 lane 사정으로 다룬다.
- Board 판단 lane 을 공용 walker(`Exact_lane_walk`)로 옮기는 일을 이 RFC 의 구현과 같은 stack 에서 한다. 세 저장 모양 변경은 hard cut 한 번으로 한다(D4, §5).

## 1. 일어난 일

### 1.1 측정 방법

- 운영 서버의 두 원장을 12-07 16:35 KST 에 복사해 읽었다. 후보 원장(`board_attention_candidates/*.jsonl`)과 파티션 원장(`board_attention_partitions/*.jsonl`)이다. 원장은 고치지 않았다.
- 두 원장은 덧붙이기만 한다. 같은 id 의 마지막 줄이 지금 상태다.
- 후보 원장은 줄 1,081개, 후보 776개다. 파티션 원장은 줄 747개, 파티션 493개다.
- `rg --no-ignore --hidden` 으로 다시 셌다. 결과는 파이썬 집계와 같다.

| 폴더 | 훑은 원장 | 센 토큰 | 줄 수 | 대조 토큰 | 줄 수 |
|---|---:|---|---:|---|---:|
| 후보 | 18 (16개에 있음) | `"status":{"kind":"quarantined"` | 402 | `"schema_version":8,` | 1,081 |
| 파티션 | 18 (16개에 있음) | `"state":{"kind":"blocked"` | 402 | `"schema_version":7,` | 747 |

- 날짜는 KST 다. 이슈의 12-07 댓글(397건)은 이보다 몇 시간 앞에 센 값이다.

### 1.2 격리 수

| 날짜 | 격리 | `exact_lane_exhausted` | `durable_partition_invariant` | `domain_output_invalid` |
|---|---:|---:|---:|---:|
| 11-04 | 1 | 1 | | |
| 11-14 | 15 | | 15 | |
| 11-15 | 3 | 3 | | |
| 11-22 | 1 | 1 | | |
| 11-24 | 14 | 14 | | |
| 12-01 | 29 | 29 | | |
| 12-02 | 5 | 5 | | |
| 12-03 | 58 | 58 | | |
| 12-04 | 85 | 85 | | |
| 12-05 | 47 | 47 | | |
| 12-06 | 133 | 132 | | 1 |
| 12-07 (16:30 까지) | 11 | 11 | | |
| 합 | 402 | 386 | 15 | 1 |

- 격리된 후보 402건의 직전 상태는 모두 `Pending` 이다. 판단을 한 번도 받지 못했다.
- `Blocked` 파티션 402개와 격리된 후보 402건이 1:1 로 맞는다.
- Keeper 16명에게 걸쳐 있다. 가장 많은 Keeper 는 112건이다.
- 후보 하나는 Board 사건 하나다. 402건은 (Keeper, 글) 214쌍, 글 75개다. 한 쌍에 많게는 8건이 쌓였다. 같은 글에 달린 다른 댓글들이다.
- 기록에서 격리까지 중앙값은 1분이 안 된다. 격리된 지는 중앙값 3.1일, 가장 오래된 것은 32.8일이다.

### 1.3 12-01 이후 실패한 까닭

`exact_lane_exhausted` 386건의 파티션 `detail` 을 읽었다. 걸음이 마지막에 부른 slot 의 실패(표 2)와, 그 앞에서 본 다른 slot 의 사정(표 3)이다. slot 이름은 적지 않고 typed 값만 적는다.

표 2. 걸음의 마지막 실패

| 마지막 실패 | 건수 | 날짜 |
|---|---:|---|
| `Hard_quota`, 보낸 뒤 (credit 이 없다는 본문) | 317 | 12-03~07 |
| `Payment_required` (HTTP 402) | 33 | 12-01~02 |
| 연결 실패(DNS), 보내기 전 | 21 | 11-24, 12-06 |
| 연결 실패(그 밖), 보내기 전 | 6 | 11-24, 12-01, 12-03 |
| `Server_error` (HTTP 503) | 4 | 11-04, 11-15 |
| `Rate_limited` (HTTP 429) | 3 | 11-22, 12-07 |
| `invalid_request` (HTTP 400) | 1 | 12-03 |
| 네트워크 오류, 보낸 뒤 | 1 | 12-06 |

표 3. 같은 걸음 안의 다른 slot

| 걸음 안에서 본 것 | 걸음 수 |
|---|---:|
| 자리가 다 차서 지나친 slot(`Passed_over_while_full`)이 하나 이상 | 368 |
| 다른 slot 이 HTTP 400 `invalid_request` 로 거절 | 172 |
| 둘 다 | 163 |

- 172 걸음의 400 은 모두 같은 slot 하나가 냈다. 걸음 중간의 거절은 본문 없이 sha256 만 남는다.
- 같은 slot 이 걸음 끝에서 낸 400 한 건(표 2)은 본문이 남았다. 계정 사용 한도에 걸렸다는 문장이다.

표 4. 12-01~07 의 368건을 걸음에 섞인 typed 실패로 나누면

| 걸음에 섞인 실패 | 걸음 | 자리만 찬 slot 도 있음 | 읽은 것 | 이 RFC 규칙의 갈래(R1) |
|---|---:|---:|---|---|
| 계정 사정(한도·돈·쉼·보내기 전 네트워크)과 자리 참뿐 | 185 | 185 | 내용과 무관 | lane 사정 |
| 계정 사정뿐 | 2 | 0 | 내용과 무관 | 확인 필요(§9) |
| HTTP 400 `invalid_request` 가 섞임 | 173 | 163 | 내용과 무관(본문이 남은 한 건은 계정 사용 한도) | 입력 탓일 수 있음 |
| 보낸 뒤 네트워크 오류·시간 초과·못 읽는 답이 섞임 | 7 | 5 | 내용 탓일 수 있음 | 입력 탓일 수 있음 |
| `domain_output_invalid` | 1 | 0 | 내용 탓일 수 있음 | 입력 탓일 수 있음 |
| 합 | 368 | | 무관 360, 내용 탓일 수 있음 8 | lane 사정 185, 입력 181, 확인 필요 2 |

- 400 이 섞인 173 은 표 3 의 172 와 표 2 의 걸음 끝 한 건이다.
- 「보낸 뒤」 7 걸음의 실패는 끊긴 연결 5, 시간 초과 1, 못 읽는 JSON 1 이다.

### 1.4 읽은 것

- 12-01 이후 격리 368건 중 360건은 글 내용과 무관하다. 그 기간 판단 lane 에는 돈이나 한도가 다 된 slot 이 있었다. 남은 slot 은 자리가 다 찼다.
- 나머지 8건은 입력 탓일 수도 있다(표 4).
- 걸음은 자리가 찬 slot 을 지나치고 돌아오지 않는다(`exact_output.mli:236` `Seats_full`). 마지막 slot 이 계정 사정으로 거절하면 걸음이 끝난다.
- 지금 코드는 모든 slot 이 쉬는 중일 때만 격리 대신 기다린다(`keeper_board_attention_worker_disposition.ml:202` `lane_disposition`).
- 지나친 slot 은 쉬는 중으로 세지 않는다(`exact_output.ml:1204`, `flow_execution_binding_standing` 의 `Flow_advance_candidate_rejected _ -> false`). 그래서 표 4 의 185 걸음은 계정 사정과 자리 참뿐이었는데도 격리됐다.
- 400 `invalid_request` 은 문장을 읽지 않으면 사용 한도인지 모른다.
  - AGENT_CORE 는 이 거절을 입력 탓일 수 있는 쪽에 둔다(`exact_output.ml:1129` `provider_refusal_is_binding_rest`).
  - masc 는 문장을 읽어 나누지 않는다(constitution `string_matching`).
  - 그래서 typed 값으로는 173 걸음이 입력 갈래에 든다.
- 세 가지 일이 따로 있다.
  - 판단 lane 설정: 돈·한도가 다 된 slot 을 고치는 일이다. 운영자가 한다. 이 RFC 밖이다.
  - 12-07 에 정한 변경 둘:
    - #57726(Draft): Agent Core flow 에서 자리가 차서 지나친 slot(`Passed_over_while_full`)을 쉬는 중으로 센다. 계정 한도나 자리 참만 만난 걸음은 격리 대신 `Execution_deferred` 가 된다. 그 후보는 `Ready` 에서 기다린다.
    - #57728(main 에 병합, `1c74cea7a8a`): walker 에서 쉬라는 말을 들은 slot 은 자기 자리가 비어도 바쁜 slot 의 자리를 먼저 기다린다. 다른 slot 이 모두 실제로 실패했을 때만 불린다. walker 의 `standing` 도 자리 찬 slot 을 쉼으로 센다(main `exact_lane_walk.ml:138` 의 `Held { … } | Seats_full _ -> true`).
  - 이 RFC: 그래도 남는 실패를 typed 로 나눈다. 입력 탓일 수 있는 것만 Keeper 에게 넘긴다. 운영자 대기를 지운다.
- 지금 Board 는 walker 가 아니라 Agent Core 의 후보 여럿짜리 flow 로 걷는다.
  - 그 flow 의 자리 고르기(`exact_output.ml:1345` `seat_for_candidate`)는 쉬는 slot 이라도 자리가 먼저 나면 그 slot 을 고른다.
  - 그래서 #57728 의 규칙은 Board 가 walker 로 옮긴 뒤에 닿는다(§5 의 2층). 그전까지는 #57726 이 격리를 막는다.
- #57728 의 규칙이 닿으면 쉬는 slot 이 있는 걸음은 자리만 찬 slot 을 기다린다.
  - 400 이 섞인 173 걸음 중 163 걸음에 자리만 찬 slot 이 있었다.
  - 「보낸 뒤」 7 걸음 중 5 걸음에도 있었다.
  - 이 걸음 중 몇 개가 실제로 기다림으로 바뀌는지는 두 변경이 잰다.

## 2. 지금 동작

### 2.1 길

1. **만드는 쪽.** Keeper 가 Board 신호를 볼 때 route 가 `Judge_discoverable` 이면 후보를 만든다(`keeper_world_observation.ml:1211`, `Keeper_board_attention_candidate.record_and_wake`).
   - 받는 사람(`Targets`), broadcast, thread 참여자에게 온 글은 판단 없이 바로 간다(`keeper_board_audience.ml:66` `route_for_keeper`).
   - 판단은 Board 관심사(`board_interests`)가 있는 Keeper 에게, 직접 오지 않은 글에만 한다.
2. **판단.** 워커가 `Ready` 파티션을 잡아 exact 걸음을 돈다(`keeper_board_attention_exact_flow.ml`). 실패는 `execution_disposition`(`keeper_board_attention_worker_disposition.ml:212`)이 둘로 나눈다.
   - 모든 slot 이 쉬면 `Execution_deferred` 다. 파티션이 `Ready` 로 돌아가 maintenance pulse 에 다시 걷는다.
   - 그 밖은 `Execution_blocked reason` 이다.
   - `Ready` root 는 오래된 것부터 잡되, lane 이 필요 없는 root 를 먼저 잡는다(`keeper_board_attention_worker.ml:1329`).
   - 입력 탓일 수 있는 실패를 `Ready` 로 돌리면 그 후보가 다시 먼저 잡힌다. 그 Keeper 의 새 후보가 모두 그 뒤에 선다. 그래서 지금 코드는 그런 실패를 기다리게 하지 않는다(`keeper_board_attention_worker_disposition.ml:194` 주석).
   - 서버가 다시 뜨면 `Running` 파티션은 `Ready` 로 돌아간다(`keeper_board_attention_partition.ml:1006`).
   - `Exact_execution_interrupted` 와 `Exact_setup_unavailable` 을 만드는 코드는 없다. 옛 줄을 decode 할 때만 나온다.
3. **저장.** `blocked_step`(`keeper_board_attention_worker.ml:726`)이 파티션을 `Blocked { reason }` 로 쓴다. `project_blocked_root`(`:677`)가 후보에 `Quarantine { phase = Quarantined }` 를 쓴다. 후보는 직전 상태(`prior_status`)를 품고 멈춘다.
4. **읽는 쪽.** `Keeper_board_attention_quarantine_command.inventory`(`keeper_board_attention_quarantine_command.ml:709`)가 격리 목록을 만든다.
   - 운영자 snapshot(`operator_control_snapshot.ml:726` `board_attention_quarantines`)
   - HTTP GET `/board-attention/quarantines`(`server_dashboard_http_keeper_api.ml:331`)
   - TUI(`lib/masc_tui/store/board_recovery.ml`)
5. **부르는 쪽.** 운영자 도구 `masc_operator_board_attention_quarantine_requeue`(`operator_tool.ml`), HTTP POST `.../recovery`(`server_dashboard_http_keeper_api_post.ml`), TUI 명령이 `execute`(`keeper_board_attention_quarantine_command.ml:509`)를 부른다.
   - 후보 `Requeue_requested` → 후보 `Requeued` → 파티션 `Ready` 순서로 쓰고 워커를 깨운다.

서버 스스로 3에서 5로 가는 길은 없다. 후보에는 wall-clock 만료도 없다(constitution `<expiry>`). 운영자가 부르지 않으면 그 글은 그 Keeper 에게 끝내 가지 않는다.

### 2.2 운영자 대기가 들어온 경위

- 운영자 대기는 #25671(2026-07-24)에서 들어왔다.
- 그 PR 본문은 다시 넣기를 cursor-CAS·generation·fsync 로 단단히 하는 방법만 적는다. 왜 운영자를 기다려야 하는지는 적지 않는다.
- 같은 모듈의 `Exact_execution_interrupted` 주석은 판단을 다시 보내도 토큰만 쓴다고 적는다. 판단 lane 이 읽기 전용 모델 호출이기 때문이다(`keeper_board_attention_candidate.mli:106`).
- 판단은 Board 에 아무것도 쓰지 않는다. 운영자 확인이 막아 주는 바깥 효과가 없다.

### 2.3 constitution 과 맞지 않는 곳

- `<gates>` 는 하드 게이트를 기본으로 두지 않는다. 실익이 클 때만 둔다.
- `budget_gate` 는 누적 숫자로 행동을 막는 게이트를 금지한다. 「N번 실패하면 멈춘다」는 쓸 수 없다.
- `<keeper_attention>` `<recovery>` 는 운영자 복구를 적는다. 그 복구는 걸러 내는 것 없이 글을 묶어 두기만 한다.

### 2.4 운영자가 지금 보는 것

- 격리 목록: §2.1 의 4 다. 후보마다 한 줄이다.
- lane 관찰:
  - `/api/v1/lanes` 가 lane 마다 `slot_states` 를 보인다. slot 마다 `last_success`·`last_failure` 다(`exact_slot_projection.ml:139`).
  - `/api/v1/dashboard/exact-lane-runs` 가 run 마다 결과를 보인다. 실패면 `Failed { code; detail }` 다(`exact_lane_run_registry.mli`).
  - 둘 다 Admin 이다(`server_routes_http_routes_dashboard.ml:394`, `:403`).
- lane 관찰은 slot 과 run 단위다. 어느 Keeper 의 글이 몇 건 기다리거나 실패했는지는 격리 목록만 보인다.
- run 기록은 lane 마다 `max_completed_retained` 개까지만 남는다(`exact_lane_run_registry.mli:150`).

## 3. 규칙

- **R1. 걸음의 실패를 typed 세 갈래로 나눈다.** 이미 있는 typed 값으로 나눈다. 문장을 읽지 않는다. 표는 Board 가 walker 로 옮긴 뒤(§5 의 2층)의 값으로 적는다.

| 갈래 | typed 값 | 후보 | 파티션 | Keeper 에게 |
|---|---|---|---|---|
| lane 사정 | `Exhausted { standing = Every_slot_resting }`. 지나친 slot 이 모두 쉼(`Exact_lane_slots.rests`)이거나 provider 가 말한 시각 전(`Held`)이다. 자리만 찬 slot 도 쉼이다. walker 는 #57728 로 이미 그렇다. 2026-12-23 부터 걷기는 그 slot 의 자리를 기다려 부르므로, 이 갈래에 자리만 찬 slot 은 없다(`RFC-exact-lane-walks-one-slot-list` 3.6 규칙 2) | `Pending` | `Ready` (`Execution_deferred`) | 가지 않는다 |
| 입력 탓일 수 있음 | `Exhausted { standing = Not_every_slot_resting }`. 쉬지 않는 slot 의 실패가 하나 이상 있다 | `Judgment_failed` → `Consumed` | `Failed` → `Settled` | 실패 사실이 한 번 간다(R4) |
| masc 기록 고장 | `Stopped _`(방문 전 bind, 넘김 기록, flow id 실패)와 걷기 밖의 기록 실패(`Candidate_membership_conflict`, `Durable_partition_invariant`, `Exact_completion_failed`, `Unexpected_worker_failure`) | `Pending` | `Blocked` | 가지 않는다. 운영자가 본다(D6) |

  - 「쉬지 않는 slot 의 실패」는 AGENT_CORE 가 입력 탓일 수 있다고 읽는 것이다(`exact_output.ml:1129`, `:1145`, `:1166`). 400 `invalid_request`, 자격 거절, 보낸 뒤 네트워크 오류, 못 읽는 답, 도메인 검증 거절이 여기 든다.
  - walker 는 도메인 검증 거절과 provenance 불일치도 다음 slot 으로 넘긴다(`RFC-exact-lane-walks-one-slot-list` 3.3·3.4). 그래서 지금의 `Domain_output_invalid`·`Execution_provenance_mismatch` 는 걸음 끝의 따로 된 결과가 아니라 지나친 slot 의 실패가 된다.
  - 지금 코드의 `Exact_flow_replayed`·`Exact_flow_bookkeeping_failed`·`Exact_execution_quarantined` 는 walker 의 `Stopped` 가 된다.
  - 기록 고장에서 후보는 `Pending` 그대로다. 실행 상태는 파티션이 가진다. 후보에 같은 사실을 다시 적지 않는다.
  - 파티션 `Blocked` 는 기록 고장만 뜻한다. 입력 갈래는 새 상태 `Failed` 로 간다.
  - 만드는 코드가 없는 `Exact_setup_unavailable`·`Exact_execution_interrupted` 는 hard cut 에서 지운다(§2.1).
- **R2. 입력 갈래의 실패는 후보의 사실이다.** 후보 상태 `Quarantine` 을 `Judgment_failed` 로 바꾼다.
  - 남기는 것: 마지막으로 부른 slot 의 방문(walker RFC 3.8 의 `visit`), 파티션 id·generation, 시각. 지금 격리 기록의 `attempt_provenance` 자리다.
  - slot 마다의 결과는 적지 않는다. exact lane run 기록이 이미 slot 마다 남긴다(§2.4).
  - 지우는 것: `quarantine_id`, `quarantine_phase`, `prior_status`, `status_view`, `failure_category`.
- **R3. 서버는 실패한 후보를 다시 판단하지 않는다.** `Judgment_failed` 와 `Consumed` 에서 `Pending` 으로 가는 전이를 두지 않는다. Keeper 가 그 글을 고르면 Keeper 턴이 직접 읽는다.
- **R4. 실패 사실은 판단 결과 대신 그 Keeper lane 에 한 번 간다.** 지금 `consume_judged`(`keeper_board_attention_candidate.ml:1286`)와 같은 길이다.
  - 부모 글의 공개 범위를 다시 본다. 볼 수 없으면 사건 없이 `Consumed` 다.
  - Keeper 가 쓴 사건이면 사건 없이 `Consumed` 다(D1).
  - 그 밖이면 `Board_attention` 사건을 후보 id 로 넣는다. 넣은 뒤에 `Consumed` 로 쓴다.
  - 넣기가 실패하면 마지막 실패 증거를 남기고 `Judgment_failed` 에 머문다. 다음 drain 이 다시 넣는다.
  - 파티션은 후보가 `Consumed` 가 된 뒤 `Failed` 에서 `Settled` 로 간다. 성공 길의 `Completed` → `Settled` 와 같다.
- **R5. Keeper context 에는 typed 표지 하나만 싣는다.** 사건과 Board Activity 행이 「판단 실패」를 닫힌 합으로 가진다. 원인과 출처는 원장에만 둔다(D2).
- **R6. 운영자는 읽기만 한다.** 다시 넣는 길을 지운다. 명령 모듈, 운영자 도구, HTTP POST, TUI 명령, `Partition.requeue_blocked`, `Restored_candidate_quarantine` 다. 격리 목록 대신 세 갈래의 수와 시각을 읽기 전용으로 보인다(D6).
- **R7. 재시작 복구가 `Blocked` 파티션을 `Ready` 로 돌린다.** (2026-12-23 에 더했다.) `recover_for_process_start` 가 `Running` 을 돌리는 자리에서 같이 한다. 이 복구는 Keeper 의 판단 작업자가 뜰 때마다 돈다. 서버가 뜨면서 그 Keeper 를 시작할 때와, 같은 서버에서 그 Keeper 의 lane 이 다시 시작할 때다. 멈춰 둔 Keeper 의 글은 그 Keeper 가 시작할 때까지 `Blocked` 다.
  - 판단은 읽기만 하는 모델 호출이고, 새로 잡을 때마다 걸음을 처음부터 걷는다. 재시작이 끊은 걸음을 다시 걷는 까닭과 같다.
  - 전에는 원장이 계속 안 써지면 `Blocked` 도 못 써서 `Running` 으로 남았다가 재시작 때 돌아왔다. 한 번만 안 써진 글은 `Blocked` 로 적혀 영영 남았다. 12-22~23 에 원장 잠금이 한 번씩 겹쳐 13건이 그렇게 남았다.
  - reason 은 가르지 않는다. 두 원장이 아직 어긋나 있으면 다음에 잡을 때 모델을 부르지 않고 다시 `Blocked` 가 된다.
  - 비용: 걸음 중의 기록 고장이 그대로면 작업자가 뜰 때마다 그 글을 한 번 더 판단한다. 끊긴 `Running` 도 전부터 그렇다. 재시작 뒤에는 D6 의 기록 고장 수가 준다. 언제 왜 멈췄는지는 로그에 남는다. 멈출 때 `board_attention_partition_blocked`, 풀릴 때 `board_attention_partition_released` 줄이다.

## 4. 정할 것

### D1. 같은 글과 그 답글이 계속 실패할 때 무엇으로 멈추나

**권하는 답: (가) 후보 하나는 상태로 멈춘다. 사건 사이의 고리는 Keeper 가 쓴 사건에서 끊는다.**

- 후보 하나는 Board 사건 하나다(`candidate_id_of_signal`). 같은 사건을 다시 기록하면 `Duplicate` 다.
- 후보는 판단(`Judged`), 기다림(`Ready`), 실패(`Judgment_failed`) 중 하나로 걸음을 끝낸다. 기록 고장이면 파티션이 `Blocked` 로 멈추고, 작업자가 다시 뜨기 전에는 걷지 않는다(R7).
- 실패 뒤에는 돌아가는 전이가 없다. 실패 사실이 한 번 가면 그 후보는 끝난다.
- 같은 글에 새 댓글이나 수정이 오면 새 사건이라 새 후보다. 그 후보도 한 번 걷는다. 서버가 세는 값은 없다.
- 사건 사이의 고리는 이렇게 생긴다.
  1. Keeper A 가 실패 사실을 보고 답글을 단다.
  2. 그 답글이 관심 있는 Keeper B·C 의 새 후보가 된다.
  3. 판단 lane 이 아직 고장이면 그 후보도 실패해 사실로 간다.
  4. B 가 다시 답글을 단다. 1로 돌아간다.
- lane 사정이면 고리가 시작되지 않는다. 후보가 `Ready` 에서 기다리고 Keeper 에게 아무것도 가지 않는다(R1).
- 그런데 입력 갈래에도 lane 고장이 섞인다. 400 으로 온 계정 한도(§1.4), 자격 거절(`Auth_failed`)이 그렇다. 이런 고장이 오래가면 위 고리가 돈다.
- 그래서 Keeper 가 쓴 사건의 판단 실패는 넘기지 않는다. 후보는 `Consumed(Failed_and_delivered Keeper_authored_not_forwarded)` 로 끝난다.
  - 사람이 쓴 사건의 실패 사실은 그대로 간다. 고리는 한 단계에서 멈춘다.
  - 실패 사실의 수는 (사람이 쓴 사건 수) × (관심 있는 Keeper 수) 를 넘지 않는다.
  - 보낸 쪽은 후보를 만들 때 정해 후보에 적는다. `sender_kind_of_author`(`keeper_world_observation_board_signal.ml:455`)가 registry 줄과 저장된 metadata 로 정한다. 이름 모양은 보지 않는다.
  - Keeper 가 쓴 글이 판단에 성공하면 지금처럼 간다. 받는 사람·broadcast·thread 참여자로 가는 길도 그대로다.
  - 잃는 것: 판단에 실패한 Keeper 글은 관심 있는 다른 Keeper 에게 가지 않는다. 지금도 격리돼 가지 않는다. 글은 Board 에 남는다.

대안:

- (나) Keeper·글 단위로 실패 사실을 한 줄로 접는다. 사건은 그대로 넣고, Board Activity 가 같은 글의 `Unjudged` 행을 한 줄로 보인다.
  - 장점: Keeper 가 쓴 글도 간다.
  - 단점: 고리는 그대로 돈다. 접히는 것은 보이는 줄 수뿐이다. 원장과 큐는 Keeper 수 × 사건 수로 는다.
- (다) 판단 lane 의 세대가 바뀌면 `Judgment_failed` 를 다시 걷는다. 큐레이터 RFC 의 규칙 4 와 같은 모양이다.
  - 장점: 운영자가 slot 을 고치면 밀린 글이 저절로 판단된다.
  - 단점: 실패 사실이 늦게 가거나 두 번 간다. 세대는 판단과 무관한 설정 쓰기에도 바뀐다. `Judgment_failed → Pending` 전이를 다시 만든다.
- (라) N번 실패 뒤 멈추기, cooldown 뒤 다시 걷기. `budget_gate` 에 걸린다. 쓰지 않는다.

### D2. 실패 사실을 Keeper context 에 어떤 모양으로 싣나

**권하는 답: (가) 같은 사건에 typed 표지를 단다. 원인은 싣지 않는다. 깨우기는 laws 의 `Board_attention_ambient` 를 따른다.**

```ocaml
(* lib/keeper_runtime/keeper_event_queue.mli *)
and board_attention = {
  candidate_id : string;
  signal : board_stimulus;
  admission : board_attention_admission;
}

and board_attention_admission =
  | Judged_relevant
  | Judgment_failed
```

```ocaml
(* lib/keeper/keeper_world_observation.mli : pending_board_event 에 한 칸 *)
type attention_mark =
  | Addressed        (* 판단 없이 받은 글: 받는 사람, broadcast, thread 참여자 *)
  | Judged_relevant
  | Unjudged
```

```ocaml
(* lib/keeper/keeper_board_attention_candidate.mli *)
type author =
  | Keeper_author    (* registry 줄이나 저장된 metadata 가 Keeper 로 아는 이름 *)
  | Human_author

type judgment_failure =
  { last_visit : Partition.visit option   (* 마지막으로 부른 slot. 부른 slot 이 없으면 None *)
  ; partition_id : string
  ; partition_generation : Partition_generation.t
  ; failed_at : float
  }

type failed_state =
  { failure : judgment_failure
  ; last_delivery_failure : delivery_failure option
  }

type failure_delivery =
  | Failure_enqueued_to_keeper_lane
  | Parent_not_discoverable         (* 부모가 Unlisted·Direct 이거나 지워졌다 *)
  | Keeper_authored_not_forwarded   (* D1 *)

type consumed_resolution =
  | Judged_and_delivered of { judgment : judgment; delivery : delivery }
  | Failed_and_delivered of { failure : judgment_failure; delivery : failure_delivery }

type consumed_state =
  { resolution : consumed_resolution
  ; consumed_at : float
  }

type status =
  | Pending of pending_state
  | Judged of judged_state
  | Judgment_failed of failed_state
  | Consumed of consumed_state

(* 후보 t 에 [author : author] 칸이 는다. 후보를 만들 때 한 번 정한다. *)
```

```ocaml
(* lib/keeper/keeper_board_attention_partition_types.mli
   visit 과 running_state 의 진행 기록은 walker 층(§5 의 2층)이 RFC-exact-lane-walks-one-slot-list 3.8 대로 바꾼다 *)
type state =
  | Ready
  | Running of running_state
  | Completed of { item : completed_item; completed_at : float }
  | Failed of Candidate.judgment_failure   (* 입력 갈래 *)
  | Settled of { settled_at : float }
  | Abandoned of { abandoned_at : float }
  | Blocked of { reason : blocked_reason; blocked_at : float }   (* 기록 고장만 *)
```

- Board Activity 행은 `Unjudged` 일 때 한 줄을 더 싣는다. 내용은 사실 하나다. 「이 글은 관련성 판단에 실패해 판단 없이 전달됐다.」 무엇을 하라고 쓰지 않는다.
- 원인과 시도 출처는 싣지 않는다. Keeper 가 글을 읽을지 정하는 데 쓰이지 않는다. 마지막 방문은 후보 원장에, slot 마다의 결과는 run 기록에 남는다.
- 사건 id 는 후보 id 다. 한 후보는 판단 결과와 실패 사실 중 하나만 가진다. 같은 id 에 다른 payload 가 들어갈 일이 없다.
- 깨우기는 laws 가 정한다. 실패 사실은 `Keeper_stimulus_wake_policy.stimulus_wake_policy_of ~input_kind:Board_attention_ambient ~sender_kind:System_sender` 를 거친다.
  - laws 는 이 kind 를 모든 보낸 쪽에서 `Carry` 로 둔다(`keeper_heartbeat_laws.ml:90`). 사건은 큐에 남고, 다른 까닭으로 열린 턴이 같이 싣는다.
  - 넣은 뒤 owner 깨우기(`request_owner_wake`)를 부르지 않는다.
  - 지금 `Board_attention_ambient` 를 쓰는 runtime 코드는 없다. 시험(`test_keeper_keepalive_helpers.ml:1872`)만 쓴다. 「주소 없이 왔고 걸러지지 않은 글」이 이 kind 의 뜻과 맞는다. 실패 사실이 첫 생산자가 된다.
  - 받는 사람·broadcast·thread 참여자로 온 글은 판단을 거치지 않는다(§2.1). `Carry` 가 늦게 보여 주는 것은 Keeper 에게 직접 오지 않은 글뿐이다.
- 판단된 글의 깨우기는 바꾸지 않는다.
  - 판단된 글은 지금 `Normal` 로 넣고 owner 깨우기를 요청한다(`keeper_board_attention_candidate.ml:1199`, `:1286`).
  - 판단이 이 Keeper 와 관련 있다고 답했으니 더는 ambient 가 아니다. laws 의 `Carry` 에 맞추지 않는다.

대안:

- (나) 새 payload `Board_attention_unjudged` 를 둔다.
  - 장점: match 마다 컴파일러가 따로 묻는다.
  - 단점: `Keeper_event_queue.Board_attention` 을 적은 자리가 15개 파일 36곳이다. 대부분 같은 처리라 같은 팔을 둘로 늘린다.
- (다) 원인 넷을 사건에 싣는다: 판단 lane 이 답하지 못함, 답을 읽지 못함, 걸음이 끊김, 서버 기록 실패.
  - 장점: Keeper 가 「판단 lane 이 고장 났다」고 알릴 수 있다.
  - 단점: Keeper 가 할 일과 무관하다. 운영자는 D6 의 보기와 lane 관찰에서 본다.
- (라) 사건 없이 원장에서 실패 후보를 읽어 턴마다 보여 준다.
  - 단점: 「이미 보여 줬다」를 따로 적어야 한다. 사건 큐가 이미 하는 일이다.
- (마) 판단된 글과 같이 `Normal` 로 넣고 깨운다.
  - 단점: 실패가 몰리면 그만큼 그 Keeper 를 깨운다. 모두 판단 없는 글이다.
- (바) 판단된 글도 laws 를 거쳐 `Carry` 로 맞춘다.
  - 장점: Board attention 의 깨우기가 한 곳에서 정해진다.
  - 단점: 관련 있다고 판단된 글이 깨우지 못한다. 지금 문제가 없는 길을 바꾼다.

### D3. constitution `<keeper_attention>` 을 어떻게 고치나

**권하는 답: 아래 diff 를 3층 PR(§5)이 같이 고친다.** 이 RFC PR 은 constitution 을 고치지 않는다.

```diff
       <expiry>
         <rule>Task 에 wall-clock 만료는 없다.</rule>
         <evidence>types_core.mli 의 expires_at 은 message 소속이고 task_status 어디에도 없다.</evidence>
-        <evidence>Board attention candidate 도 같다. 판단과 전달이 성공할 때까지 durable 하게 남는다.</evidence>
+        <evidence>Board attention candidate 도 같다. 판단 또는 판단 실패 사실의 전달이 끝날 때까지 durable 하게 남는다.</evidence>
```

```diff
       <keeper_attention src="lib/keeper/keeper_board_attention_candidate.mli">
         <rule>Keeper 가 Board 에 반응할 후보는 모델 호출 전에 먼저 영속화된다.</rule>
-        <status>Pending | Judged | Consumed | Quarantine</status>
-        <lifecycle>Pending to Judged to Consumed</lifecycle>
-        <recovery>종단 실패는 Quarantined 로 투영된다.
-                  운영자가 소유한 복구가 Requeue_requested 를 거쳐 Requeued 로내며,
-                  이 과정에서 이전 도메인 상태를 잃지 않는다.
-                  격리 후보만 남고 파티션이 없으면 후보의 영속화된 격리 증거로
-                  Blocked 파티션을 복원한 뒤 같은 운영자 복구 절차를 적용한다.
-                  여러 건을 요청해도 각 후보의 격리 ID 로 따로 CAS·감사한다.
-                  응답은 성공·거절·결과 불확실로 집계하고 원장을 다시 읽는다.</recovery>
-        <invariant>판단이 owner lane 을 넘는 것은 owner 가 그 정확한 판단을
-                   durable 하게 적용하고 소비했을 때뿐이다.</invariant>
+        <status>Pending | Judged | Judgment_failed | Consumed</status>
+        <lifecycle>Pending to Judged to Consumed. Pending to Judgment_failed to Consumed.</lifecycle>
+        <failure>판단 lane 의 걸음이 입력 탓일 수 있는 까닭으로 끝나면 Judgment_failed 로 남는다.
+                 마지막으로 부른 slot 의 방문을 같이 적는다.
+                 서버는 그 후보를 다시 판단하지 않는다. Pending 으로 돌아가는 전이도, 운영자 명령도 없다.
+                 실패 사실은 판단 결과 대신 그 Keeper lane 에 한 번 전달된다.
+                 Keeper 가 쓴 사건의 실패 사실은 전달하지 않는다.
+                 그 글을 읽을지는 Keeper 가 정한다.</failure>
+        <invariant>판단 또는 판단 실패 사실이 owner lane 을 넘는 것은 owner 가 그것을
+                   durable 하게 적용하고 소비했을 때뿐이다.</invariant>
+        <invariant>masc 기록이 맞지 않아 멈춘 파티션은 Blocked 로 남고 후보는 Pending 이다.
+                   Keeper 에게 넘기지 않는다. 그 Keeper 가 다시 시작하면(서버 재시작 포함) Ready 로 돌아가 다시 판단한다.
+                   운영자는 읽기 전용 보기로 보고, 다시 넣는 명령은 없다.</invariant>
         <invariant>전달 실패는 최신 실패 증거를 남기고 후보를 소비하지 않는다.</invariant>
         <invariant>Pending 에는 wall-clock 만료가 없다.</invariant>
-        <invariant>계정 한도로 판정 레인이 쉬는 후보, 또는 요청이 나가기 전에 네트워크가 실패한 후보는
-                   격리하지 않고 Ready 로 돌린다.
+        <invariant>계정 한도로 판정 레인이 쉬는 후보, 또는 요청이 나가기 전에 네트워크가 실패한 후보는
+                   Judgment_failed 로 만들지 않고 Ready 로 돌린다.
                    새 Board 신호가 없어도 기존 maintenance pulse 간격에 다시 깨운다.</invariant>
-        <delivery>Enqueued_to_keeper_lane | Not_relevant</delivery>
+        <delivery>판단: Enqueued_to_keeper_lane | Not_relevant.
+                  판단 실패: Failure_enqueued_to_keeper_lane | Parent_not_discoverable | Keeper_authored_not_forwarded.</delivery>
       </keeper_attention>
```

- 쉬는 lane 의 invariant 는 뜻이 그대로다. 「격리」라는 낱말만 새 상태 이름으로 바꾼다. #57726 이 이 줄을 먼저 고치면 그 문장 위에서 같은 낱말만 바꾼다.
- `keeper_board_attention_candidate.mli` 머리 주석도 같은 내용으로 바꾼다.

대안:

- (나) `<recovery>` 를 남기고 「운영자 복구는 고를 수 있다」로 바꾼다. 다시 넣는 길이 둘이 되고 명령 코드가 남는다. 쓰지 않는다.
- (다) 상태 이름 `Quarantine` 을 두고 뜻만 바꾼다. 「격리」는 막혔다는 뜻으로 읽힌다. 쓰지 않는다.

### D4. 지금 묶인 402건을 어떻게 다루나

**권하는 답: 옛 빌드에서 한 번 비우고 기준 목록과 대조한다. drain 을 확인한 뒤 새 빌드를 hard cut 한 번으로 시작한다.**

- 이 stack 은 저장 모양을 셋 바꾼다.
  - 이 RFC 의 후보·파티션 상태다(3층).
  - walker 층의 파티션 진행 기록이다(`RFC-exact-lane-walks-one-slot-list` 3.8, 2층).
  - 사건 큐의 세대다(4층 앞 절반). `Board_attention` 사건이 `admission` 을 가지므로, 사건 wire 를 품은 저장소가 모두 세대를 올린다. 이 결정을 처음 쓸 때는 빠져 있었다.
- 세 변경은 같은 배포에서 hard cut 한 번으로 한다.
  - 후보 원장 schema 8 → 9, 파티션 원장 schema 7 → 8 이다.
  - 사건 큐 state `v23` → `v24`, WAL `v12` → `v13`(파일 이름 `event-queue-transitions-v13.jsonl`), paused-work disposition `v8` → `v9`, paused-work 운영자 요청 `v5` → `v6`, reaction ledger `v9` → `v10` 이다.
  - 큐에 남은 사건은 hard cut 이 버린다. 큐 파일 이름 `event-queue-v19.json` 은 바뀌지 않으므로 지운 뒤 시작한다.
- walker RFC Q6 의 두 절차도 여기에 묶는다.
  - 「진행 중인 partition 이 비기를 기다린다」는 아래 5 의 drain 확인이다.
  - 「남은 Running·Blocked 행은 운영자 복구로 처음부터 다시 판단한다」는 아래 3 이 옛 빌드에서 한다. 새 빌드에는 다시 넣는 명령이 없다(R6).

1. 운영자가 판단 lane 설정을 고친다(§1.4). 이 RFC 밖이고 먼저 한다.
2. 기준 목록을 남긴다. 옛 빌드의 GET 격리 목록에서 후보 id 402개를 뽑아 파일 하나에 적는다. 원장 마지막 줄로 뽑아도 같다(§1.1).
3. 옛 빌드에서 지금 있는 `Acknowledge_and_requeue` 로 402건을 한 번 다시 넣는다.
   - 명령은 한 번에 한 건이다. 운영자 도구나 HTTP POST 를 402번 차례로 부른다.
   - 1 을 하기 전에 3 을 하면 같은 slot 에서 다시 실패한다.
   - #57726 이 먼저 들어갔으면 자리만 찬 걸음은 격리 대신 `Ready` 에서 기다린다.
4. 기준 목록과 대조해 다시 센다. id 마다 후보 원장의 마지막 줄을 읽는다.

   | 마지막 줄 | 뜻 |
   |---|---|
   | `Consumed`, 전달 `Enqueued_to_keeper_lane` | 판단됨, 관련 있음 |
   | `Consumed`, 전달 `Not_relevant` | 판단됨, 관련 없음 |
   | 원장에 없음 | 판단되고 `Consumed` 뒤 지워짐. 지우는 길은 `prune_consumed_behind_cursor`(`keeper_board_attention_candidate.ml:679`)뿐이다 |
   | `Quarantine`, phase `Quarantined` | 다시 실패 |
   | 그 밖(`Requeue_requested`, `Requeued`, `Judged`) | 아직 끝나지 않음 |

   - 다섯 줄의 합은 402 다.
   - 원장에서 지워진 id 는 관련 여부를 원장으로 알 수 없다. 판단됨으로만 센다.
   - 「다시 실패」와 「아직」만 hard cut 이 버린다. 세는 명령과 기준은 changelog 에 적고, 수는 배포 때 이슈 #54497 에 남긴다. 배포 전에는 수를 알 수 없다.
5. 옛 빌드를 멈추고 drain 을 확인한다. walker RFC Q6 의 「진행 중인 partition 이 비기를 기다린다」도 이 단계다.
   - 멈추기 전에 `Running` 파티션이 0 이 되기를 기다린다. 걷는 중인 판단이 끝나야 그 결과가 원장에 남는다.
   - 멈춘 뒤 두 원장을 읽는다. 마지막 줄이 `Judged` 인 후보와 `Completed` 인 파티션이 0 이어야 한다. 둘은 판단이 끝났지만 아직 전달되지 않은 것이다.
   - 0 이 아니면 옛 빌드를 다시 띄워 drain 을 기다리고 다시 멈춘다.
   - `Pending` 후보와 `Ready` 파티션은 판단 전이다. 멈춘 뒤에 남은 `Running` 도 판단 전에 끊긴 것이다. hard cut 이 버린다. 큐에 남은 사건도 버린다. 그 수를 이슈 #54497 에 남긴다.
6. 새 빌드 배포는 hard cut 한 번이다.
   - 두 원장 폴더와 paused-work disposition 폴더를 보관하고, 큐 파일과 reaction ledger 를 지운 뒤 시작한다. #25671 과 같은 절차다.
   - changelog 에 `### Fresh state required` 한 항목으로 세 저장 모양 변경, 위 절차, 버리는 것을 세는 명령을 같이 적는다.

- reader·converter·migration 코드는 만들지 않는다. walker RFC Q6 이 남긴 「requeue 가 옛 진행 기록을 읽지 않고도 되는가」는 물을 일이 없어진다. 새 빌드는 옛 기록을 읽지도, 다시 넣지도 않는다.
- `Durable_partition_invariant` 15건도 3 에서 다시 넣는다. 원인이 그대로면 다시 막힌다. 보관본에 증거가 남는다.
- hard cut 을 나누면 운영자가 서버를 여러 번 멈추고 drain 도 여러 번 확인한다. 그 사이 배포에서는 다시 넣는 명령이 새 진행 기록을 읽어야 한다. 그래서 나누지 않는다.

대안:

- (나) 2~4 없이 hard cut 만 한다.
  - 장점: 판단 호출 402번을 쓰지 않는다.
  - 단점: 12-03~07 의 관련 글을 Keeper 가 받을 기회가 없다. 글 자체는 Board 에 남는다.
- (다) 격리 줄을 `Judgment_failed` 로 한 번 바꿔 쓴다.
  - 단점: 바꿔 쓰는 코드가 converter 다(constitution `legacy_residue`). 402건 중 360건은 lane 사정이라 판단 없이 Keeper 에게 간다. 쓰지 않는다.
- (라) 두 폴더에서 격리 줄만 지우고 schema 를 그대로 둔다.
  - 단점: 마지막 줄이 이기는 원장이라, 격리 줄만 지우면 그 앞 `Pending` 줄이 살아난다. 다시 넣기를 손으로 하는 셈이고 틀리기 쉽다. 쓰지 않는다.

### D5. 실패를 무엇으로 나누나

**권하는 답: (가) walker 의 걷기 결과와 공용 쉼 판정을 그대로 쓴다.** 새 분류기를 만들지 않는다.

- slot 하나의 쉼은 `Exact_lane_slots.rests`(`exact_lane_slots.ml:141`)가 정한다. 그 안에서 HTTP 는 `flow_execution_binding_standing`, CLI 는 `refused_for_binding_rest` 를 읽는다. 지금 `lane_disposition` 이 읽는 것과 같은 함수다.
- 걷기 전체의 쉼은 walker 의 `standing` 이 정한다. lib 에서 이 값을 읽는 곳은 Curator 하나다(`server_workspace_memory_curator.ml:691`).
- walker 의 `standing` 은 자리 찬 slot 을 쉼으로 센다. #57728 이 이미 했다(main `1c74cea7a8a`, `exact_lane_walk.ml:138`). 이 stack 이 더할 일은 없다.
- #57726 은 Agent Core flow 쪽에 같은 규칙을 넣는다. Board 가 walker 로 옮기기 전까지 격리를 막는다.
- 입력 갈래는 `Exhausted { standing = Not_every_slot_resting }` 하나다.
- 기록 고장은 판단 lane 의 답과 무관하다. masc 가 자기 원장을 믿지 못하는 경우다.
  - Keeper 는 고칠 수 없다.
  - 넘길 사실도 믿을 수 없다. 멤버십 충돌이면 누구의 후보인지부터 틀릴 수 있다.
- 비용: 자격 거절과 400 으로 온 계정 한도가 입력 갈래에 든다. D1 의 Keeper 글 끊기와 D6 의 보기가 이 비용을 줄인다. 자격 거절은 §8 의 1번이다.

대안:

- (나) Board attention 만의 분류기를 둔다. 예를 들어 자격 거절을 lane 사정으로 읽는다.
  - 장점: 자격 고장이 나도 Keeper 에게 사실이 가지 않는다.
  - 단점: 같은 거절을 두 곳이 다르게 읽는다. Librarian·verifier·HITL 판정과 어긋난다.
- (다) 모든 실패를 `Ready` 로 기다리게 한다.
  - 단점: 입력 탓인 후보가 그 Keeper 의 가장 오래된 root 로 다시 잡힌다. 새 후보가 모두 그 뒤에 선다(§2.1). 그 글은 끝내 가지 않는다. 지금 격리와 같다.
- (라) 기록 고장도 Keeper 에게 사실로 넘긴다.
  - 단점: Keeper 는 고칠 수 없다. 운영자는 고칠 신호를 잃는다.

### D6. 운영자는 무엇을 보나

**권하는 답: (가) Keeper 마다 세 갈래의 수와 시각을 읽기 전용으로 보인다.** 다시 넣는 쓰기 길은 지운다(R6).

```ocaml
(* lib/keeper/keeper_board_attention_status.mli : 두 원장을 읽기만 한다 *)
type waiting = { count : int; oldest_recorded_at : float }
type failed = { count : int; latest_failed_at : float }
type held = { reason : Partition.blocked_reason_kind; count : int; latest_blocked_at : float }

type keeper_status =
  { keeper_name : string
  ; waiting : waiting option
  ; failed : failed option
  ; held : held list
  }
```

- 나누는 축은 갈래와, 기록 고장의 typed reason 이다.

- 기다림: `Ready` 파티션 수와 그중 가장 오래된 후보의 기록 시각이다.
  - lane 이 오래 쉬면 이 수와 나이가 는다. 이번처럼 lane 설정이 고장 나면 운영자는 여기서 본다.
  - 시각은 파티션의 `created_at` 이다. 새 칸을 더하지 않는다.
- 판단 실패: `Judgment_failed` 와 `Consumed(Failed_and_delivered _)` 후보의 수와 가장 최근 시각이다.
  - 입력 갈래 안을 더 나누지 않는다. walker 뒤에는 걸음 하나에 slot 마다 다른 실패가 섞인다. slot 마다의 결과는 lane 관찰이 보인다(§2.4).
  - `Consumed` 줄은 cursor 뒤에서 지워진다. 원장에 남은 줄만 센다.
- 기록 고장: `Blocked` 파티션의 reason 별 수와 가장 최근 시각이다. 작업자가 다시 뜰 때까지 남는다(R7).
- 원인 문장(`detail`)은 싣지 않는다. 원장과 lane 관찰(§2.4)에 있다.
- 보이는 곳은 지금 격리 목록이 있던 곳이다.
  - 운영자 snapshot 의 `board_attention_quarantines` 칸을 `board_attention_status` 로 바꾼다.
  - Keeper GET `/board-attention/quarantines` 를 `/board-attention/status` 로 바꾼다.
  - TUI 의 Keeper 화면(`screens_ops/keeper_dive.ml`)은 이 GET 을 읽어 수만 보인다.
- lane 관찰과 겹치지 않는다. lane 관찰은 slot·run 단위라 어느 Keeper 의 글이 쌓이는지 보이지 않는다(§2.4).

대안:

- (나) lane 관찰만 쓴다.
  - 장점: 새 코드가 없다.
  - 단점: slot 이 실패한 것은 보이지만 글이 쌓이는 것은 보이지 않는다. run 기록은 lane 마다 `max_completed_retained` 개만 남는다.
- (다) 격리 목록처럼 후보마다 한 줄을 보인다.
  - 단점: 다시 넣는 명령이 없으니 한 줄씩 볼 까닭이 없다. 402줄 목록은 수 하나보다 읽기 어렵다.
- (라) 수나 비율이 넘으면 알린다. 문턱 숫자가 필요하다. `budget_gate` 와 같은 문제다. 쓰지 않는다.

## 5. 단계

- 앞선 변경: #57728 은 main 에 있다(`1c74cea7a8a`). 이 stack 이 나가면 Board 는 walker 로 걷고, 자리 참과 쉼만 만난 걸음은 #57728 의 규칙으로 기다린다. #57726 은 이 stack 이 나가기 전까지 지금 flow 에서 같은 걸음의 격리를 막는다(§1.4).
- stack 으로 올린다. 맨 위 PR 하나로 같이 병합한다. 그래서 두 저장 모양 변경이 한 배포에 같이 나간다(D4).
- walker 층의 자리는 1a·1b 뒤, 상태를 바꾸는 3층 앞이다.
  - 1a·1b 뒤인 까닭: 다시 넣는 명령이 옛 진행 기록을 읽는다(`requeue_blocked`, `Restored_candidate_quarantine`). 먼저 지우면 walker 층이 `visit` 으로 바꿀 곳이 준다.
  - 3층 앞인 까닭: 세 갈래가 walker 의 `Exhausted { standing }`·`Stopped` 를 바로 읽는다. 옛 flow 결과(`execution_disposition`)에 한 번 쓰고 walker 층에서 다시 쓰지 않는다.

1. **1a층. 격리 표면을 지운다(서버).** `keeper_board_attention_quarantine_command.ml(i)`, `keeper_board_attention_quarantine_pair.mli`, `operator_tool.ml(i)`, `operator_tool_toml.ml(i)`, `config/tools/masc_operator_board_attention_quarantine_requeue.toml`, `tool_name.ml(i)`, `tool_catalog.ml`, `mcp_server_eio_tool_profile.mli`, `config/prompts/mcp.md`, `operator_control_snapshot.ml`, `server_dashboard_http_keeper_api*.ml(i)`, `server_dashboard_http_keeper_get_route.ml(i)`, `docs/SUPERVISOR-MODE.md`, `docs/spec/00-glossary.md`.
   → 확인: `rg -w "quarantine_requeue|Keeper_board_attention_quarantine_command|board_attention_quarantines" lib bin config docs/SUPERVISOR-MODE.md docs/spec` 가 0건이다. `type-check` 통과.
2. **1b층. 격리 표면을 지운다(TUI).** `lib/masc_tui/store/board_recovery.ml(i)` 와 그것을 부르는 store·app·protocol·screen 파일, `board_types/board_quarantine.ml(i)`.
   → 확인: `rg -w "Board_quarantine|Board_recovery" lib` 가 0건이다.
3. **2층. Board 판단 lane 을 walker 로 옮긴다.** `RFC-exact-lane-walks-one-slot-list` 5장 3층의 Board 단계다.
   - `keeper_board_attention_exact_flow.ml(i)` 가 `Exact_lane_slots.walk` 로 걷는다. Agent Core 의 후보 여럿짜리 flow 와 `cli_tail_standing` 을 쓰지 않는다.
   - 파티션 진행 기록을 walker RFC 3.8 의 `visit` 합타입으로 바꾼다. 전이 표는 `_ -> false` 없이 모든 쌍을 적는다. 파티션 schema 를 7 → 8 로 올린다.
   - walker 의 `standing` 은 #57728 로 이미 자리 찬 slot 을 쉼으로 센다(D5). 이 층은 그 값을 읽기만 한다.
   - walker RFC 의 Q6 문장을 이 RFC 의 D4 로 고친다. 다시 넣기는 옛 빌드에서 하고, 새 빌드에는 다시 넣는 명령이 없다.
   - 이 층에서는 지금 격리 상태를 그대로 쓴다. 바뀌는 것은 걷는 길과 진행 기록뿐이다.
   → 확인: `test_keeper_board_attention_exact_flow`, `test_keeper_board_attention_partition`, `test_keeper_board_attention_worker`.
4. **3층. 상태와 세 갈래.** `keeper_board_attention_candidate.ml(i)`, `_candidate_wire.ml`, `_partition_types.ml(i)`, `_partition_wire.ml(i)`, `_partition.ml(i)`, `keeper_board_attention_worker_disposition.ml`, `keeper_board_attention_worker.ml`, `keeper_world_observation.ml`(후보의 `author`). constitution diff(D3)와 후보 schema 8 → 9 를 같이 한다. 파티션 schema 는 2층이 올린 8 위에서 고친다. stack 이 한 번에 나가므로 8 의 모양은 하나다.
   → 확인: `test_keeper_board_attention_candidate`, `test_keeper_board_attention_partition`, `test_keeper_board_attention_worker`.
5. **4층. 실패 사실을 전달한다.** `consume_failed` 를 `consume_judged` 옆에 둔다. `Keeper_event_queue.board_attention` 에 `admission` 을 더하고 wire·identity 를 고친다. 깨우기는 laws 를 거친다(D2).
   → 확인: `test_keeper_board_attention_worker`, `test_keeper_event_queue`, `test_keeper_keepalive_helpers`.
6. **5층. 운영자 보기.** `keeper_board_attention_status.ml(i)` 를 새로 둔다. snapshot 칸, Keeper GET, TUI Keeper 화면이 이것을 읽는다.
   → 확인: `test_keeper_board_attention_status`, `test_dashboard_http_core`, `test_server_dashboard_operator_snapshot_flow`, `masc_tui_v2` 의 `test_store`·`test_protocol_net`.
7. **6층. Keeper context 에 표지를 싣는다.** `pending_board_event` 에 `attention_mark` 를 더하고 Board Activity 행에 한 줄을 싣는다.
   → 확인: `test_keeper_board_discoverable_cursor`.
8. **7층. changelog.** `### Fresh state required` 한 항목에 세 저장 모양 변경(2층 진행 기록, 3층 상태, 4층 사건 큐 세대), D4 의 절차, hard cut 이 버리는 것을 세는 명령과 기준을 같이 적는다. 층마다 적었던 `Fresh state required` 는 이 항목으로 옮긴다. 실제 수는 배포 때 이슈 #54497 에 남긴다.

## 6. 시험

- `test_keeper_board_attention_worker`
  - 세 갈래(typed 결과마다 한 줄인 표 시험):
    - 걷기가 `Exhausted { standing = Every_slot_resting }` 로 끝나면 파티션은 `Ready`, 후보는 `Pending` 이다. Keeper 큐는 비어 있다.
    - 쉬지 않는 slot 이 `Invalid_request` 로 거절한 걸음은 후보가 `Judgment_failed` 를 거쳐 `Consumed(Failed_and_delivered Failure_enqueued_to_keeper_lane)` 다. 파티션은 `Failed` 를 거쳐 `Settled` 다. 큐에 `admission = Judgment_failed` 사건이 후보 id 로 하나 있다.
    - 모든 slot 의 답이 도메인 검증에서 거절된 걸음도 같다.
    - `Stopped` 와 걷기 밖의 기록 고장 넷 각각: 파티션은 `Blocked`, 후보는 `Pending`, 큐는 비어 있다. 다음 drain 은 그 후보를 다시 걷지 않는다. 재시작 복구 뒤의 drain 은 한 번 더 걷는다. 멤버십 충돌이면 걷지 않고 다시 `Blocked` 다.
  - 답글 사슬:
    - Keeper N명(관심사 있음), 사람이 쓴 댓글 M개, 모든 걸음이 쉰다. 그 뒤 Keeper 마다 Keeper 이름으로 댓글을 하나씩 더 단다. 모든 Keeper 큐의 `Board_attention` 사건은 0개이고 파티션은 모두 `Ready` 다.
    - 같은 구성에서 모든 걸음이 `Invalid_request` 로 끝난다. 사람이 쓴 댓글 하나의 실패 사실은 관심 있는 Keeper 마다 하나다. Keeper 들이 단 댓글의 후보는 모두 `Keeper_authored_not_forwarded` 로 끝나고 사건이 늘지 않는다. 사건 수는 N 이지 N × (1 + N) 이 아니다.
  - 실패 사실을 넣은 뒤 owner 깨우기 요청은 0번이다. 사건 urgency 는 laws 가 `Board_attention_ambient`·`System_sender` 에 준 값이다.
  - 같은 신호를 다시 기록하면 `Duplicate` 다. 워커는 다시 걷지 않는다. 판단 호출은 0번이다.
  - 큐 넣기가 `Storage_error` 면 후보는 `Judgment_failed` 에 `last_delivery_failure` 를 남긴다. 다음 drain 이 넣고 `Consumed` 로 쓴다.
  - 부모가 `Unlisted` 인 댓글 후보가 실패하면 `Parent_not_discoverable` 로 끝나고 사건을 넣지 않는다.
- `test_keeper_board_attention_exact_flow` (2층)
  - Board 가 walker 로 걷는다. HTTP 실패 뒤 CLI slot 을 bind 할 수 있다. 진행 기록이 `visit` 으로 남는다.
  - 지금 시험은 걷는 길이 바뀌는 단언 말고는 그대로 초록이다(walker RFC 5장 3층의 하네스).
- `test_keeper_board_attention_candidate`
  - `Judgment_failed`·`Consumed` 후보에 `record_judgment` 를 부르면 `Error` 다.
  - `author` 칸이 없는 줄과 schema 8 줄은 rejected row 다(hard cut).
- `test_keeper_board_attention_partition`
  - 진행 기록 전이 표의 모든 쌍을 적는다. `_ -> false` 가 없다(2층).
  - `Failed → Settled` 는 그 후보가 `Consumed` 일 때만 된다.
  - `Blocked` 는 재시작 복구로 `Ready` 로만 나간다.
  - schema 7 줄은 rejected row 다.
- `test_keeper_board_attention_status` (새로 만든다)
  - 세 갈래의 수와 시각이 두 원장과 맞는다. `Consumed` 줄이 지워지면 판단 실패 수도 준다.
- `test_keeper_event_queue`
  - `admission` 두 값이 wire 를 왕복한다. 칸이 없는 줄은 decode 오류다.
- `test_keeper_board_discoverable_cursor`
  - `Judgment_failed` 사건이 Board Activity 행이 되고 그 행의 표지가 `Unjudged` 다.
- `test_dashboard_http_core`, `test_server_dashboard_operator_snapshot_flow`
  - GET `/board-attention/status` 와 snapshot `board_attention_status` 가 같은 수를 보인다. POST `.../recovery` 는 없다.
- `test_keeper_heartbeat_laws`, `test_keeper_keepalive_helpers`, `test_exact_lane_walk`, `test_exact_lane_slots`
  - 바뀌지 않는다. 회귀 확인으로 돈다.
- 지우는 시험
  - `test_operator_control_actions`, `test_mcp_server_eio`, `test_keeper_structured_output_schema` 의 격리·다시 넣기 항목.
  - `masc_tui_v2` 의 `test_store`, `test_app`, `test_protocol_net` 의 격리 항목.
  - `test_keeper_board_attention_worker` 의 다시 넣기 시험.
- 프롬프트 문구를 비교하는 시험은 만들지 않는다(constitution `build_and_ci`). 행의 typed 표지만 본다.

## 7. 하지 않는 것

- 판단 lane 설정을 고치지 않는다. 운영자 일이다.
- slot 하나의 쉼 판정(`Exact_lane_slots.rests`, AGENT_CORE binding standing)과 walker 의 `standing` 을 바꾸지 않는다. 자리 참은 #57726(flow)과 #57728(walker)이 다룬다.
- 400 거절 문장을 읽어 사용 한도를 가려내지 않는다.
- Keeper 에게 「다시 판단해 달라」 도구를 주지 않는다. Keeper 가 글을 읽는 것이 판단이다.
- 실패 수나 비율로 무엇을 막거나 알리는 장치를 넣지 않는다.
- 기록 고장(`Durable_partition_invariant` 15건 등)의 원인을 다루지 않는다(이슈 본문 「건드리지 않는 것」). 다시 넣는 명령도 두지 않는다.
- 판단된 글의 깨우기를 바꾸지 않는다(D2).

## 8. 열린 질문

1. **자격 거절을 쉼으로 읽을까.**
   - AGENT_CORE `provider_refusal_is_binding_rest`(`exact_output.ml:1129`)는 `Auth_failed`·`Authorization_refused` 를 입력 탓일 수 있는 쪽에 둔다. 자격이 경로마다 다를 수 있다는 까닭이다.
   - Board attention 은 같은 binding 으로 묻는다. 자격 거절은 입력과 무관하다.
   - 바꾸면 같은 판정을 읽는 Librarian·Curator·verifier·HITL 도 같이 바뀐다. 그래서 이 RFC 밖에서 정한다.
   - 정하기 전에는 자격 거절이 입력 갈래에 든다. D1 의 Keeper 글 끊기와 D6 의 보기가 그 비용을 줄인다.

## 9. 확인 못 한 것

- 걸음 중간의 400 `invalid_request` 172건은 본문이 없다. 걸음 끝의 한 건과 같은 문장인지 확인하지 못했다.
- 표 4 의 「계정 사정뿐」 2 걸음은 지금 코드라면 기다렸어야 한다. `detail` 만으로는 왜 격리됐는지 나누지 못했다.
- `Consumed` 줄은 cursor 뒤에서 지워진다. 같은 기간 판단에 성공한 수를 원장으로 셀 수 없어 실패율은 적지 않았다.
- #57726·#57728 과 2층이 표 4 의 걸음 중 몇 개를 기다림으로 바꿀지는 재지 않았다.
