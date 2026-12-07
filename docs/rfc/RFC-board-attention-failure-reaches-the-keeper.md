---
rfc: "board-attention-failure-reaches-the-keeper"
title: "판단에 실패한 Board 글은 운영자를 기다리지 않고 그 Keeper 에게 사실로 간다"
status: Draft
created: 2026-12-07
updated: 2026-12-07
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
- 이 RFC 는 운영자 대기를 지운다. 판단 실패는 후보에 사실로 남는다. 판단 결과 대신 그 사실이 그 Keeper 에게 한 번 간다. 그 글을 읽을지는 Keeper 가 정한다.
- 서버는 실패한 후보를 다시 판단하지 않는다. 숫자 상한이나 cooldown 없이 상태로 멈춘다.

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

표 4. 386 걸음을 다시 나누면

| 걸음 안의 실패 | 걸음 수 |
|---|---:|
| 지나친 slot 말고는 모두 계정 사정(한도·돈·쉼·보내기 전 네트워크) | 200 |
| 계정 사정이 아닌 typed 실패가 하나 이상 (172 은 표 3 의 400) | 181 |
| 기록만으로 나누지 못함 | 5 |

### 1.4 읽은 것

- 12-01 이후 격리 368건 중 360건은 글 내용과 무관하다. 그 기간 판단 lane 에는 돈이나 한도가 다 된 slot 이 있었다. 남은 slot 은 자리가 다 찼다.
- 나머지 8건은 입력 탓일 수도 있다. 7건은 걸음 안에 보낸 뒤 네트워크 오류·시간 초과·못 읽는 답이 섞였고, 1건은 `domain_output_invalid` 다.
- 걸음은 자리가 찬 slot 을 지나치고 돌아오지 않는다(`exact_output.mli:236` `Seats_full`). 마지막 slot 이 계정 사정으로 거절하면 걸음이 끝난다.
- 지금 코드는 모든 slot 이 쉬는 중일 때만 격리 대신 기다린다(`keeper_board_attention_worker_disposition.ml:202` `lane_disposition`).
- 지나친 slot 은 쉬는 중으로 세지 않는다(`exact_output.ml:1199` `flow_execution_binding_standing` 의 `Flow_advance_candidate_rejected _ -> false`). 그래서 표 4 의 200 걸음은 계정 사정만 있었는데도 격리됐다.
- 400 `invalid_request` 은 문장을 읽지 않으면 사용 한도인지 모른다. masc 는 문장을 읽어 나누지 않는다(constitution `string_matching`). 이 172 걸음은 이 RFC 뒤에도 실패로 남는다.
- 두 가지가 따로 있다.
  - 판단 lane 설정: 돈·한도가 다 된 slot 을 고치는 일이다. 운영자가 한다. 이 RFC 밖이다.
  - 이 RFC: 실패가 나면 글이 운영자 앞에서 멈춘다. 설정을 고쳐도 실패는 다시 난다. 그때 글이 묶이지 않게 한다.
- 지나친 slot 을 쉬는 중으로 셀지는 §8 의 1번이다.

## 2. 지금 동작

### 2.1 길

1. **만드는 쪽.** Keeper 가 Board 신호를 볼 때 route 가 `Judge_discoverable` 이면 후보를 만든다(`keeper_world_observation.ml:1211`, `Keeper_board_attention_candidate.record_and_wake`).
   - 받는 사람(`Targets`), broadcast, thread 참여자에게 온 글은 판단 없이 바로 간다(`keeper_board_audience.ml:66` `route_for_keeper`).
   - 판단은 Board 관심사(`board_interests`)가 있는 Keeper 에게, 직접 오지 않은 글에만 한다.
2. **판단.** 워커가 `Ready` 파티션을 잡아 exact 걸음을 돈다(`keeper_board_attention_exact_flow.ml`). 실패는 `execution_disposition`(`keeper_board_attention_worker_disposition.ml:212`)이 둘로 나눈다.
   - 모든 slot 이 쉬면 `Execution_deferred` 다. 파티션이 `Ready` 로 돌아가 maintenance pulse 에 다시 걷는다.
   - 그 밖은 `Execution_blocked reason` 이다.
3. **저장.** `blocked_step`(`keeper_board_attention_worker.ml:726`)이 파티션을 `Blocked { reason }` 로 쓴다. `project_blocked_root`(`:677`)가 후보에 `Quarantine { phase = Quarantined }` 를 쓴다. 후보는 직전 상태(`prior_status`)를 품고 멈춘다.
4. **읽는 쪽.** `Keeper_board_attention_quarantine_command.inventory`(`keeper_board_attention_quarantine_command.ml:709`)가 격리 목록을 만든다.
   - 운영자 snapshot(`operator_control_snapshot.ml:731`)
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

## 3. 규칙

- **R1. 판단의 종단 실패는 후보의 사실이다.** 후보 상태 `Quarantine` 을 `Judgment_failed` 로 바꾼다.
  - 남기는 것: 실패 category, 시도 출처(`attempt_provenance`), 파티션 id·generation, 시각. 지금 격리 기록에 있는 값이다.
  - 지우는 것: `quarantine_id`, `quarantine_phase`, `prior_status`, `status_view`.
- **R2. 서버는 실패한 후보를 다시 판단하지 않는다.** `Judgment_failed` 와 `Consumed` 에서 `Pending` 으로 가는 전이를 두지 않는다. Keeper 가 그 글을 고르면 Keeper 턴이 직접 읽는다.
- **R3. 실패 사실은 판단 결과 대신 그 Keeper lane 에 한 번 간다.** 지금 `consume_judged`(`keeper_board_attention_candidate.ml:1286`)와 같은 길이다.
  - 부모 글의 공개 범위를 다시 본다. 볼 수 없으면 사건 없이 `Consumed` 다.
  - `Board_attention` 사건을 후보 id 로 넣는다. 넣은 뒤에 `Consumed` 로 쓴다.
  - 넣기가 실패하면 마지막 실패 증거를 남기고 `Judgment_failed` 에 머문다. 다음 drain 이 다시 넣는다.
  - 파티션은 후보가 `Consumed` 가 된 뒤 `Blocked` 에서 `Settled` 로 간다. 성공 길의 `Completed` → `Settled` 와 같다.
- **R4. Keeper context 에는 typed 표지 하나만 싣는다.** 사건과 Board Activity 행이 「판단 실패」를 닫힌 합으로 가진다. 원인과 출처는 원장에만 둔다(D2).
- **R5. 운영자 복구 단계를 지운다.** 명령 모듈, 운영자 도구, HTTP GET·POST, TUI 화면·명령, snapshot 의 격리 목록을 지운다. `Partition.requeue_blocked` 와 `Restored_candidate_quarantine` 도 지운다.
- **R6. 쉬는 lane 은 지금처럼 기다린다.** `Execution_deferred` 는 실패가 아니다. 이 RFC 는 그 길을 바꾸지 않는다.

## 4. 정할 것

### D1. 같은 글이 계속 실패할 때 무엇으로 멈추나

**권하는 답: (가) 상태로 멈춘다.**

- 후보 하나는 Board 사건 하나다(`candidate_id_of_signal`). 같은 사건을 다시 기록하면 `Duplicate` 다.
- 후보는 판단(`Judged`), 기다림(`Ready`, R6), 실패(`Judgment_failed`) 중 하나로 걸음을 끝낸다.
- 실패 뒤에는 돌아가는 전이가 없다. 실패 사실이 한 번 가면 그 후보는 끝난다.
- 같은 글에 새 댓글이나 수정이 오면 새 사건이라 새 후보다. 그 후보도 한 번 걷는다.
- 걷는 횟수는 Board 사건 수로 정해진다. 서버가 세는 값은 없다.
- 12-06 처럼 하루 133건이 실패하면 Keeper 들에게 「판단 실패」 133건이 간다. 지금은 그 133건이 Keeper 에게 가지 않는다.

대안:

- (나) 판단 lane 의 세대가 바뀌면 `Judgment_failed` 를 다시 걷는다. 큐레이터 RFC 의 규칙 4 와 같은 모양이다.
  - 장점: 운영자가 slot 을 고치면 밀린 글이 저절로 판단된다.
  - 단점: 실패 사실이 늦게 가거나 두 번 간다. 세대는 판단과 무관한 설정 쓰기에도 바뀐다. `Judgment_failed → Pending` 전이를 다시 만든다.
- (다) N번 실패 뒤 멈추기, cooldown 뒤 다시 걷기. `budget_gate` 에 걸린다. 쓰지 않는다.
- (라) 서버가 다시 뜰 때 `Exact_execution_interrupted` 만 다시 걷는다. §8 의 3번이다.

### D2. 실패 사실을 Keeper context 에 어떤 모양으로 싣나

**권하는 답: (가) 같은 사건에 typed 표지를 단다. 원인은 싣지 않는다. 깨우기는 `Carry` 다.**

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
type judgment_failure =
  { category : judgment_failure_category  (* 지금 quarantine_failure_category 의 값 *)
  ; attempt_provenance : attempt_provenance option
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
  | Parent_not_discoverable  (* 부모가 Unlisted·Direct 이거나 지워졌다 *)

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
```

- Board Activity 행은 `Unjudged` 일 때 한 줄을 더 싣는다. 내용은 사실 하나다. 「이 글은 관련성 판단에 실패해 판단 없이 전달됐다.」 무엇을 하라고 쓰지 않는다.
- 원인(category)과 시도 출처는 싣지 않는다. Keeper 가 글을 읽을지 정하는 데 쓰이지 않는다. 원인은 후보 원장에 남는다.
- 깨우기는 `Carry` 다. 사건은 큐에 남고, 다른 까닭으로 열린 턴이 같이 싣는다. 넣은 뒤 owner 깨우기(`request_owner_wake`)를 부르지 않는다.
  - `Keeper_heartbeat_laws` 는 이미 `Ik_board_attention_ambient` 를 모든 보낸 쪽에서 `Wp_carry` 로 둔다(`keeper_heartbeat_laws.ml:90`).
  - 받는 사람·broadcast·thread 참여자로 온 글은 판단을 거치지 않는다(§2.1). `Carry` 가 늦게 보여 주는 것은 Keeper 에게 직접 오지 않은 글뿐이다.
- 사건 id 는 후보 id 다. 한 후보는 판단 결과와 실패 사실 중 하나만 가진다. 같은 id 에 다른 payload 가 들어갈 일이 없다.

대안:

- (나) 새 payload `Board_attention_unjudged` 를 둔다.
  - 장점: match 마다 컴파일러가 따로 묻는다.
  - 단점: `Keeper_event_queue.Board_attention` 을 적은 자리가 15개 파일 36곳이다. 대부분 같은 처리라 같은 팔을 둘로 늘린다.
- (다) 원인 넷을 사건에 싣는다: 판단 lane 이 답하지 못함, 답을 읽지 못함, 걸음이 끊김, 서버 기록 실패.
  - 장점: Keeper 가 「판단 lane 이 고장 났다」고 알릴 수 있다.
  - 단점: Keeper 가 할 일과 무관하다. 운영자는 원장과 lane 관찰에서 본다.
- (라) 사건 없이 원장에서 실패 후보를 읽어 턴마다 보여 준다.
  - 단점: 「이미 보여 줬다」를 따로 적어야 한다. 사건 큐가 이미 하는 일이다.
- (마) 판단된 글과 같이 깨운다. 판단된 글은 지금 `Normal` 로 넣고, 넣은 뒤 owner 깨우기를 요청한다(`keeper_board_attention_candidate.ml:1199`, `:1286`).
  - 단점: 12-06 처럼 하루 백 건이 넘으면 그만큼 그 Keeper 를 깨운다. 모두 판단 없는 글이다.

### D3. constitution `<keeper_attention>` 을 어떻게 고치나

**권하는 답: 아래 diff 를 2층 PR(§5)이 같이 고친다.** 이 RFC PR 은 constitution 을 고치지 않는다.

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
+        <failure>판단의 종단 실패는 Judgment_failed 로 남는다. 실패 category 와 시도 출처를 같이 적는다.
+                 서버는 그 후보를 다시 판단하지 않는다. Pending 으로 돌아가는 전이도, 운영자 명령도 없다.
+                 실패 사실은 판단 결과 대신 그 Keeper lane 에 한 번 전달된다.
+                 그 글을 읽을지는 Keeper 가 정한다.</failure>
+        <invariant>판단 또는 판단 실패 사실이 owner lane 을 넘는 것은 owner 가 그것을
+                   durable 하게 적용하고 소비했을 때뿐이다.</invariant>
         <invariant>전달 실패는 최신 실패 증거를 남기고 후보를 소비하지 않는다.</invariant>
         <invariant>Pending 에는 wall-clock 만료가 없다.</invariant>
-        <invariant>계정 한도로 판정 레인이 쉬는 후보, 또는 요청이 나가기 전에 네트워크가 실패한 후보는
-                   격리하지 않고 Ready 로 돌린다.
+        <invariant>계정 한도로 판정 레인이 쉬는 후보, 또는 요청이 나가기 전에 네트워크가 실패한 후보는
+                   Judgment_failed 로 만들지 않고 Ready 로 돌린다.
                    새 Board 신호가 없어도 기존 maintenance pulse 간격에 다시 깨운다.</invariant>
-        <delivery>Enqueued_to_keeper_lane | Not_relevant</delivery>
+        <delivery>판단: Enqueued_to_keeper_lane | Not_relevant.
+                  판단 실패: Failure_enqueued_to_keeper_lane | Parent_not_discoverable.</delivery>
       </keeper_attention>
```

- 쉬는 lane 의 invariant 는 뜻이 그대로다. 「격리」라는 낱말만 새 상태 이름으로 바꾼다.
- `keeper_board_attention_candidate.mli` 머리 주석도 같은 내용으로 바꾼다.

대안:

- (나) `<recovery>` 를 남기고 「운영자 복구는 고를 수 있다」로 바꾼다. 다시 넣는 길이 둘이 되고 명령 코드가 남는다. 쓰지 않는다.
- (다) 상태 이름 `Quarantine` 을 두고 뜻만 바꾼다. 「격리」는 막혔다는 뜻으로 읽힌다. 쓰지 않는다.

### D4. 지금 묶인 402건을 어떻게 다루나

**권하는 답: 옛 빌드에서 한 번 비우고, 새 빌드는 hard cut 으로 시작한다.**

1. 운영자가 판단 lane 설정을 고친다(§1.4). 이 RFC 밖이고 먼저 한다.
2. 옛 빌드에서 지금 있는 `Acknowledge_and_requeue` 로 402건을 한 번 다시 넣는다.
   - 명령은 한 번에 한 건이다. 운영자 도구나 HTTP POST 를 402번 차례로 부른다.
   - 판단을 받으면 지금처럼 전달되거나 `Not_relevant` 로 끝난다. 다시 실패하면 다시 격리된다.
   - 1 을 하기 전에 2 를 하면 같은 slot 에서 다시 실패한다.
3. 새 빌드 배포는 hard cut 이다.
   - 후보 원장 schema 8 → 9, 파티션 원장 schema 7 → 8.
   - 서버를 멈추고, 두 폴더를 보관하고, 지운 뒤 시작한다. #25671 과 같은 절차다.
   - changelog 에 `### Fresh state required` 로 적는다.

- reader·converter·migration 코드는 만들지 않는다.
- 2 를 거치면 hard cut 이 버리는 것은 2 뒤에도 실패한 후보와 배포 순간의 `Pending`·`Judged` 후보뿐이다.
- `Durable_partition_invariant` 15건의 원인은 이 이슈 범위 밖이다. 보관본에 증거가 남는다.

대안:

- (나) 2 없이 hard cut 만 한다.
  - 장점: 판단 호출 402번을 쓰지 않는다.
  - 단점: 12-03~07 의 관련 글을 Keeper 가 받을 기회가 없다. 글 자체는 Board 에 남는다.
- (다) 격리 줄을 `Judgment_failed` 로 한 번 바꿔 쓴다.
  - 단점: Keeper 16명에게 실패 사실 402건이 한꺼번에 간다. 바꿔 쓰는 코드가 converter 다. 쓰지 않는다.
- (라) 두 폴더에서 격리 줄만 지우고 schema 를 그대로 둔다.
  - 단점: 마지막 줄이 이기는 원장이라, 격리 줄만 지우면 그 앞 `Pending` 줄이 살아난다. 다시 넣기를 손으로 하는 셈이고 틀리기 쉽다. 쓰지 않는다.

## 5. 단계

stack 으로 올린다. 맨 위 PR 하나로 같이 병합한다.

1. **1a층. 운영자 복구 표면을 지운다(서버).** `keeper_board_attention_quarantine_command.ml(i)`, `keeper_board_attention_quarantine_pair.ml(i)`, `operator_tool.ml`·`operator_tool_toml.ml(i)`, `config/tools/masc_operator_board_attention_quarantine_requeue.toml`, `tool_name.ml(i)`, `tool_catalog.ml`, `mcp_server_eio_tool_profile.mli`, `config/prompts/mcp.md`, `operator_control_snapshot.ml`, `server_dashboard_http_keeper_api*.ml`.
   → 확인: `rg -w "quarantine_requeue|Keeper_board_attention_quarantine_command" lib bin config` 가 0건이다. `type-check` 통과.
2. **1b층. 운영자 복구 표면을 지운다(TUI).** `lib/masc_tui/store/board_recovery.ml(i)`, `cmd.ml(i)`, `msg.ml(i)`, `app/cmd_executor.ml`, `screens_ops/keeper_dive.ml`, wire runtime 의 격리 encoder·decoder, `board_types/board_quarantine.ml(i)`.
   → 확인: `rg -w "Board_quarantine" lib` 가 0건이다.
3. **2층. 후보·파티션 상태를 바꾼다.** `keeper_board_attention_candidate.ml(i)`, `_candidate_wire.ml`, `_partition_types.ml(i)`, `_partition_wire.ml(i)`, `_partition.ml(i)`, `keeper_board_attention_worker.ml`. constitution diff(D3)와 schema 올림을 같이 한다.
   → 확인: `test_keeper_board_attention_candidate`, `test_keeper_board_attention_partition`, `test_keeper_board_attention_worker`.
4. **3층. 실패 사실을 전달한다.** `consume_failed` 를 `consume_judged` 옆에 둔다. `Keeper_event_queue.board_attention` 에 `admission` 을 더하고 wire·identity 를 고친다.
   → 확인: `test_keeper_board_attention_worker`, `test_keeper_event_queue`.
5. **4층. Keeper context 에 표지를 싣는다.** `pending_board_event` 에 `attention_mark` 를 더하고 Board Activity 행에 한 줄을 싣는다.
   → 확인: `test_keeper_board_discoverable_cursor`.
6. **5층. changelog.** `### Fresh state required` 와 D4 의 절차를 적는다.

## 6. 시험

- `test_keeper_board_attention_worker`
  - `Exact_lane_exhausted` 로 끝난 걸음 뒤 후보는 `Judgment_failed` 를 거쳐 `Consumed(Failed_and_delivered)` 다. 그 Keeper 큐에 `admission = Judgment_failed` 사건이 후보 id 로 하나 있다. 파티션은 `Settled` 다. owner 깨우기 요청은 0번이다.
  - 같은 신호를 다시 기록하면 `Duplicate` 다. 워커는 다시 걷지 않는다. 판단 호출은 0번이다.
  - 큐 넣기가 `Storage_error` 면 후보는 `Judgment_failed` 에 `last_delivery_failure` 를 남긴다. 다음 drain 이 넣고 `Consumed` 로 쓴다.
  - 모든 slot 이 쉬면(`Every_binding_resting`) 지금처럼 `Ready` 로 돌아간다. 실패 사실을 만들지 않는다.
  - 부모가 `Unlisted` 인 댓글 후보가 실패하면 `Parent_not_discoverable` 로 끝나고 사건을 넣지 않는다.
- `test_keeper_board_attention_candidate`
  - `Judgment_failed`·`Consumed` 후보에 `record_judgment` 를 부르면 `Error` 다.
  - schema 8 줄은 rejected row 다(hard cut).
- `test_keeper_board_attention_partition`
  - `Blocked → Settled` 는 그 후보가 `Consumed` 일 때만 된다.
- `test_keeper_event_queue`
  - `admission` 두 값이 wire 를 왕복한다. 칸이 없는 줄은 decode 오류다.
- `test_keeper_board_discoverable_cursor`
  - `Judgment_failed` 사건이 Board Activity 행이 되고 그 행의 표지가 `Unjudged` 다.
- `test_keeper_board_attention_exact_flow`, `test_keeper_heartbeat_laws`
  - 바뀌지 않는다. 회귀 확인으로 돈다.
- 지우는 시험
  - `test_operator_control_actions`, `test_server_dashboard_operator_snapshot_flow`, `test_keeper_structured_output_schema` 의 격리 항목.
  - `masc_tui_v2` 의 `test_store`, `test_app`, `test_protocol_net` 의 격리 항목.
  - `test_keeper_board_attention_worker` 의 다시 넣기 시험.
- 프롬프트 문구를 비교하는 시험은 만들지 않는다(constitution `build_and_ci`). 행의 typed 표지만 본다.

## 7. 하지 않는 것

- 판단 lane 설정을 고치지 않는다. 운영자 일이다.
- 400 거절 문장을 읽어 사용 한도를 가려내지 않는다.
- Keeper 에게 「다시 판단해 달라」 도구를 주지 않는다. Keeper 가 글을 읽는 것이 판단이다.
- 실패 수나 비율로 무엇을 막거나 알리는 장치를 넣지 않는다.
- `Durable_partition_invariant` 15건의 원인을 다루지 않는다(이슈 본문 「건드리지 않는 것」).

## 8. 열린 질문

1. **지나친 slot 을 쉬는 중으로 셀까.** 12-01~07 의 200 걸음은 그렇게 셌으면 격리 대신 기다렸다. `flow_execution_binding_standing` 은 agent_core 에 있고 Librarian·verifier·HITL 판정도 같이 쓴다. 따로 이슈를 열고 RFC exact-request-waits-only-for-a-seat 와 같이 정한다. 이 RFC 는 그 답과 무관하게 선다.
2. **판단된 글도 `Carry` 로 맞출까.** 판단된 글은 지금 `Normal` 로 넣고 owner 깨우기를 요청한다. laws 는 `Board_attention_ambient` 를 `Carry` 로 둔다. 둘이 다른 까닭을 코드에서 찾지 못했다.
3. **`Exact_execution_interrupted` 는 서버가 다시 뜰 때 한 번 다시 걸을까.** 걷는 계기가 프로세스 시작이라 숫자 게이트는 아니다. 측정 기간에 0건이라 이 RFC 는 다른 실패와 같게 둔다.
4. **운영자 화면에 판단 실패를 읽기 전용으로 남길까.** Keeper·category 별 수와 최근 시각 정도다. `Consumed` 줄은 cursor 뒤에서 지워지므로 오래 남지 않는다. lane 관찰이 이미 slot 실패를 보이면 필요 없다.

## 9. 확인 못 한 것

- 걸음 중간의 400 `invalid_request` 172건은 본문이 없다. 걸음 끝의 한 건과 같은 문장인지 확인하지 못했다.
- 표 4 의 5 걸음은 `detail` 만으로 왜 쉬는 중으로 세지 않았는지 나누지 못했다.
- `Consumed` 줄은 cursor 뒤에서 지워진다. 같은 기간 판단에 성공한 수를 원장으로 셀 수 없어 실패율은 적지 않았다.
