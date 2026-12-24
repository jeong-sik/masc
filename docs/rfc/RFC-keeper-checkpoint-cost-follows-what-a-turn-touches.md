---
rfc: "keeper-checkpoint-cost-follows-what-a-turn-touches"
title: "턴 하나의 체크포인트 비용은 그 턴이 만지는 양을 따른다"
status: Draft
created: 2026-12-03
updated: 2026-12-24
author: claude
related: ["main-domain-scheduler-latency"]
---

# 턴 하나의 체크포인트 비용은 그 턴이 만지는 양을 따른다 (keeper-checkpoint-cost-follows-what-a-turn-touches)

- 근거는 main `775689934cef` 의 코드와 운영 서버(0.83.28, 2026-12-03 15:11 KST 재시작)에 보낸 읽기 요청이다.
- 읽은 것은 `/health` 의 `scheduler`, `/api/v1/diagnostics/memprof`, `sample`, 디스크의 체크포인트 파일이다.

## 0. 요약

Keeper 턴은 체크포인트를 읽을 때 Keeper 가 살아온 이력 전체를 펼친다. 저장할 때는 그 전체를 다시 encode 하고 검증한다. 이 일을 줄이던 lineage 캐시는 #52454 로 한도가 생겼다. 지금 이력은 그 한도보다 커서 캐시가 큰 Keeper 를 잡지 못한다. 그래서 턴 비용이 평생 이력 크기를 따라 자라고, 서버는 오래 돌수록 느려진다.

이 RFC 는 저장소를 전체 기록 그대로 두고, 턴이 읽고 쓰는 경로만 좁힌다. 저장은 새로 쓴 메시지만큼, 읽기는 요청이 실제로 쓰는 꼬리만큼 비용을 낸다. 첫 단계(S1)는 저장이다.

## 1. 본 것

| 무엇 | 값 | 어떻게 잰 것 |
|---|---|---|
| 기동 → ready | 약 13분 | 프로세스 시작 15:11, `/health/ready` 200 은 15:25 |
| main 도메인 지연 | 40분째 p95 5.9초·p99 24.2초, 1시간째 p99 1.1초 | `/health` `scheduler.lag`(60초 창) |
| shared pool 실행 합 | 7분 창에 2,337초(도메인 8개 중 5.3개분) | `scheduler.pool_wait.background` 두 번 읽은 차(16:07→16:14) |
| 그중 체크포인트 | `offload_checkpoint_cpu` 802초, 26회, 평균 31초 | 같은 차분. 이 이름 아래 로드 decode 와 저장 검증·계획(`keeper_checkpoint_store_save.ml:63,66`)이 같이 돈다 |
| live 힙 | 9.1 → 10.0 GB(4분) | memprof 두 번 읽기 |
| 그중 체크포인트 | 약 3.4 GB | 로드 decode(`Checkpoint_objects.decode_message` 경유) 1.4 GB, 저장 쪽 재encode·검증(`validated_message_encoding` 경유) 약 2.0 GB |
| canonical 체크포인트 크기 | 33개 중 최대 205 MB, 합 1,639 MB, 17개가 32 MB 초과 | head 에서 64자 hex 참조를 따라 닿는 객체 파일 크기 합 |

canonical 크기는 상한이다. bundle 과 메시지 객체가 같은 바이트를 두 번 담을 수 있다. 절반으로 잡아도 12개 이상이 32 MB 를 넘고, 합은 820 MB 이상이다.

## 2. 왜 이렇게 되는가

### 2.1 턴이 평생 이력을 펼친다

- history 는 64턴씩 묶은 segment 의 연결 목록이다. 각 segment 가 앞 segment 를 가리킨다(`packages/agent_core/lib/checkpoint_objects.mli:1-17`).
- `load_with`(`checkpoint_objects.ml:1139-1210`)는 첫 segment 까지 거슬러 모든 bundle 을 읽는다. bundle 을 hash 하고, 메시지 조각을 다시 hash 하고, decode 하고, chain 을 한 걸음씩 센다.
- 결과는 `Checkpoint.t.messages` 라는 보통 리스트다.

### 2.2 저장이 전체를 다시 encode 한다

- `plan_save`(`checkpoint_objects.ml:563-648`)는 모든 위치의 digest 와 chain 을 만든다(`entries_and_chains`, `ml:455-476`).
- 공유된 앞부분은 memo 의 decode 값과 `==` 로 맞춘다(`ml:431-450`). memo 가 없으면 모든 메시지를 `validated_message_encoding` 으로 다시 encode·검증·decode 한다.
- 저장은 옛 segment 를 읽지 않는다. 하지만 메시지 전체 목록을 받는다.

### 2.3 memo 를 들던 캐시는 큰 Keeper 를 못 잡는다

- 2026-10-17 의 P4b 2단계(RFC-main-domain-scheduler-latency)가 canonical 파일마다 lineage 를 두었다. lineage 는 memo 와 decode 값을 들었고, 처음엔 한도가 없었다. 하네스에서 파일 크기의 2.28배를 들었다.
- #52454 는 이 상주가 RSS 를 수 GB 로 키운다고 적었다. #52497(11-16)이 전체 128 MiB 로, #54390(11-22)이 Keeper 당 32 MiB 로 묶었다(`keeper_checkpoint_store_lineage.ml:36-37`).
- Keeper 당 한도를 넘는 lineage 는 로그 없이 버린다(`shed_overweight_keepers`, `lineage.ml:125-132`). 나머지는 전체 한도 안에서 서로 밀어낸다.
- 그래서 지금 이력 크기에서는 거의 모든 턴이 전체 decode 와 전체 재encode 를 한다.

### 2.4 이력은 줄지 않는다

- `Keeper_compaction` 은 provider 한도에서만 돌고, 모델 입력만 자른다. 밀려난 메시지는 `<id>.compaction.db` 에 따로 둔다. 체크포인트는 쓰지 않는다.
- trace 는 Keeper 를 만들 때만 생긴다(`keeper_input_birth.ml:31`). 몇 턴이나 몇 바이트에서 새 canonical 로 넘어가는 규칙은 없다.
- 문서도 체크포인트를 전체 기록으로 둔다. RFC-compaction-anchor-names-a-turn-atom 은 "checkpoint 기록은 앞에서 잘리지 않는다"고 적었다.

## 3. 결정

- 저장소는 전체 기록으로 둔다. 좁히는 것은 턴이 읽고 쓰는 경로다.
- lineage 한도를 올리지 않는다. 한도를 올리면 #52454 가 거절한 「decode 한 이력 전체를 상주시키는 설계」로 돌아간다.
- 저장은 디스크 head 와 「로드한 값의 증명」으로 계획한다. 계획기가 증명에 묶인 메시지와 저장할 메시지를 `==` 로 맞춘 앞부분만 디스크 바이트를 재사용한다.
  - `packages/agent_core/lib/llm_provider/types.ml` 의 메시지 타입에는 mutable 필드가 없다.
  - 각 digest 는 그 값을 decode 한 바이트나 encode 한 바이트의 digest 다.
  - memo 가 이미 같은 근거(`==`)로 앞부분을 맞춘다.

## 4. 단계

각 단계는 운영 서버에서 1절과 같은 방법으로 전후를 잰다. 판정 기준에 못 미치면 원인을 적고 다음 단계로 넘어가지 않는다.

### S1. 저장은 디스크 head 위에 새 메시지만 얹는다

agent_core:

- `load_proven` 은 값과 함께 증명을 낸다.
  - 증명은 abstract 타입이다. 검증한 head 의 content digest 와 그 head 에서 디코드한 불변 메시지의 약한 참조를 위치별로 든다.
  - 메시지 하나에 한 word 를 쓰고, 메시지를 살려 두지 않는다.
  - 증명은 load 와 save 만 만든다. 저장 계획은 쓴 head 의 digest 와 그 바이트를 만든 메시지를 묶은 증명(`plan.written`)을 든다.
- `plan_onto ~read_object ~onto ?absent proof boundary cp` 를 더한다.
  - 계획기가 증명에 묶인 메시지와 `cp.messages` 를 같은 위치끼리 `==` 로 비교해 앞부분의 길이 n 을 구한다. 처음 다른 위치부터 다시 계획한다. 이 비교는 메시지를 다시 encode 하지 않는다.
  - `head_content_digest onto`(`ml:163-168`)가 증명의 digest 와 같아야 한다. 다르면 typed error 를 낸다.
  - 배치는 증명의 head 가 아니라, 세션 잠금 아래에서 읽은 디스크 head 위에 한다.
    - 주기 sweep 은 지금 루트가 가리키지 않는 객체를 지운다(`keeper_checkpoint_object_sweep.mli`).
    - `close_open_turn` 은 content digest 를 바꾸지 않고 배치만 바꾼다.
  - 갈라진 지점이 열린 turn 이나 마지막 닫힌 turn 안이면, 그 부분만 다시 쓴다. 마지막 닫힌 turn 을 다시 쓸 때는 bundle 하나의 전체 SHA-256 과 메시지 개수 및 체인을 확인한다. 헤더만 읽는 최적화에는 헤더와 재사용할 바이트가 디스크 head 의 bundle digest 에 결합됐음을 검증할 근거가 필요하다.
  - 갈라진 지점이 그보다 아래면 `Onto_rewrites_closed_turns` 로 거절한다. head 가 가리킨 객체가 빠졌으면 `Onto_objects_absent` 로 거절한다. 호출자는 전체 경로로 가고, 그 횟수를 센다.
- 계획은 decode 값을 들지 않는다. lineage 만 읽던 `plan.decoded` 와, 그 값을 찾던 전역 encode 표의 decoded 색인은 같이 지운다.
- 재사용하는 것:
  - `head_content_digest`
  - `close_open_turn`(`ml:1242-1270`)의 head 기반 계획
  - `find_last` 의 최신 turn 탐색 순서. `find_last` 는 bundle 전체의 SHA-256 을 검사하고 메시지를 모두 디코드한다. `plan_onto` 는 `turn_objects` 에서 마지막 bundle 의 바이트를 검증해 재사용한다.

keeper:

- 턴의 for-save 로드(`load_agent_core_for_save`)는 읽은 head 의 증명을 store 에 남긴다.
- 증명은 store 의 표(`keeper_checkpoint_store_proofs.ml`)에 산다. canonical 파일마다 하나, Keeper 마다 하나다.
  - 증명은 메시지를 약하게 들어서 `ToolResult.json` 을 붙잡지 않는다.
  - working context 로 넘기지 않는다. 그러면 저장 호출처 네 곳과 그 사이의 함수가 모두 바뀐다.
  - 낡은 증명의 값은 그 저장 한 번의 전체 계획이다. 저장은 잠금 아래 읽은 head 의 content digest 와 증명을 대조한다.
  - Keeper 등록을 지우면 그 Keeper 의 증명도 지운다.
- Keeper 저장(`save_agent_core_for_keeper`)은 `plan_onto` 를 먼저 쓰고, 거절되면 새 memo 의 `plan_save` 로 간다.
- 저장 검증(`Keeper_transcript_unit.validate`)은 이력 전체에 그대로 한다. 구조만 훑고 encode 하지 않는다. S1 뒤 저장 job 시간이 이력 크기를 따라가면 그때 줄인다.
- 다음 요청 예측(`keeper_next_request_forecast.ml`)은 읽기 전용 로드로 바꾼다. 예측은 저장하지 않는다. for-save 로드면 턴의 증명을 예측 사본의 증명으로 바꿔, 턴의 다음 저장이 전체 계획으로 간다.
- `keeper_checkpoint_store_lineage.ml` 은 같은 변경에서 지운다.
  - lineage 의 무게는 head 크기와 memo encode 바이트의 합이다(`lineage.ml:216-217`). decode 값은 세지 않는다.
  - S1 뒤 memo 가 비면 무게가 0 에 가까워진다. 그러면 한도가 걸리지 않고, decode 한 이력 전체가 모든 Keeper 에 상주한다. 2.3절에서 거절한 설계가 조용히 돌아온다.
  - 진행 중인 쓰기를 sweep 에서 지키는 고정(`has_active_lineage_for_session`)은 sweep 이 쓴다. 이 고정은 자기 모듈(`keeper_checkpoint_save_in_flight.ml`)로 옮긴다.
- pool job 이름을 로드와 저장으로 나눈다. 로드 decode 는 `offload_checkpoint_cpu`, 저장의 검증·계획은 `offload_checkpoint_save_cpu` 다. 판정은 이 이름으로 읽는다.
- 저장 결과(`Saved`)가 어느 길로 계획됐는지(`plan_route`)를 든다. 턴의 `checkpoint_save` 로그 줄은 그것을 `plan=onto_head` 나 `plan=full:<이유>` 로 남긴다.
  - 처음엔 counter 로 셌다. 이 저장소의 counter 는 프로세스 메모리에만 있어서 운영에서 읽을 수 없었다. 그래서 저장 결과와 로그 줄로 옮겼다.

판정:

- 저장 job 의 7분 창 실행 합이 새 메시지 양을 따라간다. 이력 크기를 따라가지 않는다.
- `plan=full:` 저장은 trace 의 첫 저장(`full:no_stored_head`)과 다른 쓰는 쪽이 끼어든 저장(`full:not_proven`)만큼만 나온다. 재시작 뒤에도 턴은 for-save 로드로 증명을 얻으므로 `plan=onto_head` 로 간다. `full:no_proof` 나 `full:rewrites_closed_turns` 가 꾸준히 나오면 원인을 적는다.
- memprof live 에서 `validated_message_encoding` 경유가 약 2.0 GB 에서 0.2 GB 아래로 내려간다.
- live 힙 합이 1절의 10 GB 보다 늘지 않는다.

결과(2026-12-03, main `977570c04b2f` 빌드, 23:06 KST 재시작. 1절과 같은 가동 시간에 같은 방법으로 읽었다):

| 판정 | 전(1절) | 후 | 결과 |
|---|---|---|---|
| 저장 job | 로드와 섞인 `offload_checkpoint_cpu` 802초, 26회 | `offload_checkpoint_save_cpu` 7분 창 5.7초, 607회, 가장 긴 것 0.10초 | 통과 |
| `plan=full:` 비율 | — | 이 빌드에는 `plan=` 필드가 없다. #56894 가 그 뒤에 병합됐다 | 재지 않음 |
| `validated_message_encoding` 경유 live | 2.0~3.1 GB(69·73분째) | 0.24~0.40 GB(43·73분째) | 못 미침 |
| live 합 | 9.1~10.0 GB | 7.0~7.4 GB | 통과 |

- 같은 가동 시간의 pool 7분 창 실행 합은 2,337초(56→63분)에서 1,034초(62→69분)로 줄었다. 60분째 main 지연 p99 는 1.1초에서 0.22초가 됐다(62분째 0.78초, 69분째 0.38초).
- `checkpoint_save` 로그의 저장 시간은 10분 묶음 p50 이 옛 빌드가 가장 한가할 때 151~209 ms, 새 빌드에서 20~46 ms 다.
- 남은 `validated_message_encoding` 경유 live 는 73분째 `content_digest` 215 MB 와 `exact_snapshot_of_value` 186 MB 다(43분째에는 CAS 저장의 `plan_save` 112 MB 도 있었다). 모두 S1b 의 대상이다. 그래서 S2 전에 S1b 를 한다.
- 로드 decode 경유 live 는 1.4 GB 에서 2.1~3.1 GB 로 늘었다. lineage 가 작은 Keeper 에게 건네던 decode 값이 없어서 모든 로드가 새로 decode 한다. S2 가 이 몫을 줄인다.
- memprof 는 이 서버에서 표본을 버렸다(`dropped_samples` 1,168,017. 1절의 읽기는 0). 재시작 뒤 39분 동안 아무도 보고서를 읽지 않아서, 읽을 때만 비는 이벤트 스택(`max_pending_events` 1,000,000)이 찼다. 그때 `alloc_profile.mli` 는 프로파일이 도는 동안 몇 분마다 읽으라고 적었다. 버린 블록은 끝까지 추적되지 않아서 live 가 작게 나온다. 같은 가동 시간의 두 읽기 중 앞 읽기는 live 가 1 GB 남짓으로 크게 작아서, 위 표의 후 값은 뒤 읽기에서 땄다.
- `Server_diagnostics_memprof.run_drain_loop` 이 있는 빌드에서는 서버가 30초마다 스택을 스스로 비운다. 그런 빌드는 측정 전에 따로 읽어 비우지 않아도 된다.
- 이제 7분 창에서 큰 비용은 모델 입력 만들기(`offload_model_input_cpu`, 434초·761회)와 로드 decode(`offload_checkpoint_cpu`, 221초·88회, 평균 2.5초)다. S3 와 S2 의 대상이다.

다시 잰 결과(2026-12-04, main `c5d78356546d` 빌드, 00:58 KST 재시작. #56894 의 `plan=` 필드가 있고, memprof 를 재시작 3분째부터 3분마다 읽어 `dropped_samples` 0 이다). 위 결과의 memprof 값은 이 값으로 바꿔 읽는다:

| 판정 | 후 | 결과 |
|---|---|---|
| `plan=full:` 비율 | 0~73분 저장 889번이 모두 `plan=onto_head` | 통과 |
| `validated_message_encoding` 경유 live | 69분째 0.21 GB, 73분째 1.10 GB | 못 미침 |
| live 합 | 6.9 GB(69·73분째) | 통과 |

- 위 결과의 0.24~0.40 GB 는 표본을 버려서 작게 나온 값이었다.
- 73분째 남은 1.10 GB 는 `content_digest` 0.50 GB, `exact_snapshot_of_value` 0.48 GB, CAS 저장 쪽 `plan_save` 0.12 GB 다. 앞 둘은 턴이 만든 checkpoint 를 새 memo 로 전체 digest 하는 몫이다.
- 69→73분 4분 동안의 할당은 로드 decode 3.63 GB, 모델 입력 만들기 2.62 GB, `exact_snapshot_of_value` 0.63 GB 다.
- 60분째 main 지연 p99 는 0.10초(62분째 0.15초, 69분째 0.33초)다. 같은 가동 시간의 pool 7분 창 실행 합은 1,224초(62→69분)다.
- 17분째 저장 세 번이 191~201초 걸렸다. 그 시각 `Keeper_tool_call_index.blocking` job 하나가 278초 돌면서 pool 대기가 최대 202.9초까지 늘었다. 저장의 계획은 이 대기와 관계없다.

### S1b. CAS 저장과 참조

- `save_agent_core_if_source` 경로는 저장마다 새 memo 를 만든다(`keeper_checkpoint_store_cas_save.ml:106`). 그래서 문서 전체를 다시 encode 한다. 이 경로도 증명과 `plan_onto` 를 쓴다. encode 는 잠금 밖에서, 배치는 잠금 안에서 한다.
- `exact_snapshot_of_value` 는 값을 새 memo 로 다시 hash 해서 참조를 만든다(`keeper_checkpoint_store_exact_snapshot.ml:44-47`). 참조는 저장이 돌려준 content digest 나 증명에서 얻는다.
- direct continuation 의 앞부분 비교(`List_util.is_prefix ~equal:( = )`)는 그 위치의 chain 값 비교로 바꾼다.

### S2. 꼬리만 읽는다

- agent_core 에 `load_tail ~read_object ~from head` 를 더한다. `from` 은 메시지 위치(앞에 있는 메시지 개수)다.
  - 최신 쪽부터 읽는다.
  - `from` 이하에서 가장 최근의 닫힌 turn 경계에서 멈추고, header, base(메시지 개수, chain), 꼬리 메시지를 돌려준다. 닫힌 메시지 끝도 경계라서, `from` 이 그 끝 이상이면 열린 메시지만 읽는다.
  - base 는 digest 로 이어진 segment 객체에서 얻는다.
  - 읽은 객체의 SHA-256 검사와 strict decode 는 그대로 한다.
  - chain 은 base 부터 걸어서 꼬리의 turn 마다, 그리고 head 와 맞춘다.
- 경계는 새 숫자로 정하지 않는다. 요청의 범위 선택이 이미 계산하는 시작점을 쓴다.
  - 순서: Librarian covered point(닫힌 메시지 개수라 head 로 찾는다) → seed → `Turn_start`.
  - 그 시작점 이하에서 가장 최근의 닫힌 turn 을 고른다. 그 turn 은 atom 을 열고, 모든 도구 묶음을 닫아야 한다.
  - 시작점이 풀리지 않으면 전체를 읽는다.
- 보내는 창(K턴)과 compaction anchor 는 경계로 쓰지 않는다. K 는 숫자이고, 창의 바이트는 로드 뒤에 고르는 lane 에 달려 있다. anchor 는 overflow 뒤에만 있다.
- 꼬리 로드는 segment 를 첫 segment 까지 모두 읽고, 그 turn 개수의 합을 head 가 적은 개수와 맞춘다. base 의 메시지 개수가 이 합이다. segment 객체만 읽고 bundle 은 읽지 않는다. 메시지 47,448개짜리 체크포인트는 segment 37개, 388KB 였다.
- 경계 아래 bundle 이 있는지는 꼬리 로드가 증명하지 않는다. 전체 로드를 하는 소비자와 sweep 의 도달 검사가 그 일을 맡는다.

### S3. 턴 경로를 꼬리 위에서 돌린다

턴 경로의 history 는 `Full` 과 `Tail` 의 닫힌 합이다. history clear, purge, approval 중복 검사, 체크포인트 이력 위의 compaction 생산자는 `Full` 을 명시한다.

이 절에서 「Keeper turn」은 turn ID 가 가리키는 Keeper 의 턴이다. 「닫힌 turn」은 체크포인트 head 의 turn, 곧 bundle 하나다.

#### S3 에서 잰 것

2026-12-11 에 운영 체크포인트 파일을 읽기만 하는 scratch 프로그램으로 쟀다. 경우마다 한 번씩 잰 값이다. 디스크 캐시 상태는 맞추지 않았다.

| 무엇 | 값 | 어떻게 잰 것 |
|---|---|---|
| 전체 로드 | 메시지 약 47,000개 체크포인트 4개에서 5.9~8.5초, 할당 1.5 GB, 최고 힙 약 380 MB | `load_proven` 한 번 |
| 꼬리 로드 | 같은 체크포인트의 마지막 메시지 300개 0.12~0.65초, 1,000개 0.21~0.97초, 3,000개 0.64~0.97초. 할당 18~157 MB | `load_tail` 한 번. segment 를 첫 segment 까지 모두 읽는 시간을 포함한다 |
| 요청이 보낸 atom | 이력이 5,000 atom 이상인 turn 기록 1,456개에서 p50 61, p90 384, 최대 790 | 12-10~11 turn 기록의 창 필드 `transmitted_atoms` |
| 끊겼다가 다시 나오는 turn ID | 체크포인트 6개의 turn ID 9,296개 중 0개 | 전체 로드 뒤 메시지 메타데이터의 turn ID 가 다른 turn 뒤에 다시 나오는지 셈 |
| turn ID 가 없는 앞부분 | 큰 체크포인트에서 turn ID 가 처음 나오는 메시지 번호는 7,030~21,114 다 | 같은 셈 |
| 저장된 pinned 메시지 | 읽을 수 있는 체크포인트 90개, 메시지 1,559,127개에서 0개. 형식이 옛 판이라 읽지 못한 체크포인트 3개는 빠졌다 | 전체 로드 뒤 아래 pinned 규칙에 드는 메시지를 셈 |

atom 하나는 메시지 하나 이상이다. 그래서 보낸 atom 790개는 메시지 790개 이상이다. 꼬리의 크기는 보낸 창이 아니라 시작점이 정한다.

#### 위치의 단위는 메시지 번호다

- 지금 seed, ledger, demotion, turn 기록의 창은 위치를 절대 atom 번호로 적는다(`keeper_carried_front.mli:70-80`, `keeper_model_input_ledger.mli:115-132`).
- atom 번호는 메시지 0 부터 `annotate` 해야 나온다. pinned 메시지는 atom 이 아니고, Tool 과 historical 행은 앞 atom 에 붙는다(`runtime_model_input_tail_window.ml:188-213`). 그래서 꼬리만으로는 base 앞의 atom 개수를 모른다.
- 위치는 메시지 번호로 적는다. 메시지 번호는 전체 이력에서 그 메시지 앞에 있는 메시지 개수다. Librarian covered point 와 turn log 의 `closed_messages` 는 이미 이 단위다.
- atom 의 위치는 그 atom 을 여는 메시지의 번호다. `After_history` 증인은 마지막으로 뺀 atom 을 여는 메시지를 가리킨다. 꼬리 경계는 증인이 가리키는 메시지 이하에서 고른다.
- 꼬리 안에서 메시지 번호 n 은 `n - base_messages` 번째 메시지다. n 이 base 보다 작으면 꼬리에 없으므로 `Whole_history_required` 로 전체를 읽는다.
- base 는 다음 중 가장 앞선 것 이하에서 고른다. 실제로 읽는 자리는 S3f 의 「어디까지 읽나」에 적었다.
  - 시작점
  - 이번 Keeper turn 이 시작한 자리. 턴 중간에 앞이 여기로 물러난다(rule 8, `keeper_carried_front.mli:49-54`).
  - refused start
  - 요청에 실리는 working state 의 read end. 창을 붙잡는 동안 이 값은 지금 Librarian 지점보다 앞설 수 있다(`keeper_turn_driver_try_provider.ml:1708-1712`).
  - 용량 자르기 격자의 후보 하나(아래 「용량 자르기」)
- 꼬리의 atom 경계가 전체의 것과 같으려면 꼬리가 atom 을 여는 메시지에서 시작해야 한다.
  - `annotate_by` 는 메시지마다 앞 atom 에 붙을지, 새 atom 을 열지, pinned 인지만 정한다.
  - 다만 아직 atom 이 없을 때 붙을 행은 새 atom 0 이 된다(`runtime_model_input_tail_window.ml:199-200`).
  - 그래서 꼬리 로드는 replay 뒤 첫 non-pinned 메시지가 User 나 Assistant 이고, origin 이 `Historical_system_context` 가 아닌지 검사한다. 어기면 닫힌 turn 하나 앞에서 다시 읽는다.
  - base 가 0 이면 꼬리가 곧 전체라 검사하지 않는다. 꼬리에 non-pinned 메시지가 없으면 atom 이 없어서 경계도 같다.
  - 이 조건이 서면 꼬리를 annotate 한 결과는 전체를 annotate 한 결과의 끝과 같다. 번호만 base 앞 atom 개수만큼 작다.
- 전체 atom 개수(`total_atoms`, ledger 의 `atom_count`)는 꼬리에서 알 수 없다. head 의 메시지 개수로 바꾼다.

#### 바꾸는 곳

| 위치 | 지금 | 저장 | 단계 |
|---|---|---|---|
| turn 기록 창 `transmitted_atoms`·`total_atoms`(`turn_record.mli:95-104`)와 `Model_input_front.validate`. seed 가 `total - transmitted` 로 시작 atom 을 만든다(`keeper_carried_front.ml:76-84`) | atom 개수 | 디스크 `turn-records` | S3c1 |
| seed·refused start 의 `first_atom`(`keeper_carried_front.mli:70-80, 187-192`)과 seed 가 읽는 ledger 값(`of_ledger`, `keeper_carried_front.mli:133`) | atom | 메모리 | S3c2. S3c1 은 저장된 seed 를 읽을 때만 바꾼다 |
| TUI 와 대시보드의 turn 기록 창 표시(`keeper_context_view.ml:378-418`, `dashboard/src/api/dashboard-turn-records.ts`) | atom 개수 | wire | S3c1 |
| forecast `first_atom`(`keeper_next_request_forecast.mli:67`, `wire_keeper_context.ml:479`) | atom | wire | 바꾸지 않는다. 한 목록 안에서 계산한다. 꼬리를 받을지는 S3d |
| `Turn_boundary`·`Covered` 의 `end_atom`. turn log 와 Librarian 의 메시지 개수를 메시지 0 부터 훑어 atom 으로 바꾼다(`keeper_turn_driver_try_provider.ml:97-147`, `keeper_covered_point.ml:81-101`) | atom | 메모리. 저장 값은 이미 메시지 개수 | S3c2b. 바꾸는 자리만 `openings` 로 옮긴다(`atom_at_or_after`) |
| 나머지 ledger 값(`keeper_model_input_ledger.mli:67, 115-134, 146-147, 184-186`) | atom | 메모리. 턴을 넘어 산다 | S3c2a. 표에 넣고 꺼낼 때만 바꾼다 |
| demotion `demote_before`(`keeper_model_input_demotion.mli:150-160`), occurrence `(message_index, block_index)`(`keeper_model_input_demotion.ml:526-636`) | atom, 받은 목록 안 번호 | 메모리 | `demote_before` 는 ledger 와 함께 S3c2a. occurrence 는 한 목록 안이라 그대로 둔다 |
| `Keeper_request_start.t.sends_from`. Librarian `closed_messages` 와 견준다(`keeper_request_start.ml:135-139`) | 받은 목록 안 메시지 번호 | 메모리 | S3c2b. `Runtime_model_input_tail_window.sends_from` 이 목록 첫 메시지 번호를 더한다 |
| official client 의 `first_atom`·`own_first_atom`·`refused_first_atom`·`end_atom`(`keeper_official_client_host.mli:480-537`), ACP 가 request start 에서 구하는 `first_atom`(`keeper_acp_runtime.ml`의 `ledger_request`) | atom | 메모리 | 바꾸지 않는다. 한 요청을 만드는 동안만 산다. ACP 는 S3c2b 부터 request start 를 `atom_at_or_after` 로 읽는다 |
| 범위를 고르기 전 원천 이력 전체에 거는 용량 자르기(`keeper_official_client_host.ml:1060`). 증명에서 뽑은 `Tail_window_laws.cut` 이 자리를 고른다(`proofs/tail_window`) | 메시지 번호 | 메모리 | S3c2c. 격자를 고정되지 않은 메시지 번호로 센다(`project_with_drop_from ~first_message`) |
| compaction anchor 이름 `Leading k`, `In_turn {turn; ordinal}`(`keeper_compaction_atom.mli:17-29`)과 그 생산자 `advance`(`keeper_compaction_atom.ml:440-460`) | 목록 앞부터 센 순번 | 디스크 compaction 기록 | 이름은 그대로 둔다. 생산자는 S3d, 꼬리 읽기는 S3f |

#### compaction anchor

anchor 는 위치가 아니라 이름이다(RFC-compaction-anchor-names-a-turn-atom D1). 이름은 바꾸지 않는다.

- **생산자는 `Full` 을 쓴다.** 체크포인트 이력 위에서 coverage 를 새로 쓰는 생산자가 넷이다.
  - Agent Core `commit_compaction_for_evicted`(`keeper_turn_driver_try_provider.ml:1092`)
  - Codex. `start_range_projection` 이 받은 이력 전체 위에서 돈다(`keeper_codex_runtime.ml:150-177, 2287-2300`).
  - Claude Code. Codex 와 같은 꼴이다(`keeper_claude_code_runtime.ml:70-95, 2108-2122`).
  - ACP 의 `History_*` 대체 경로(`keeper_acp_runtime.ml:1908-1988`)
  - 꼬리에서 돌면 앞 epoch 의 `through` 가 base 앞이라 `Not_in_list` 가 되고, 새 `through` 는 꼬리 atom 을 가리킨다.
  - 그 coverage 를 전체 목록에서 읽으면 새 `through` 앞 atom 이 모두 덮인 것이 된다. 하지만 앞 `through` 와 base 사이 atom 은 어느 epoch 도 보관하지 않았다.
  - 꼬리에서 고른 eviction 앞부분은 메시지 번호로 넘긴다. 생산자는 전체 목록에서 그 번호를 다시 atom 으로 바꾼다.
  - compaction 은 provider 의 크기 거절 뒤와 Codex 의 `Effect_fenced` 거절 뒤에 돈다(`keeper_codex_runtime.ml:1133-1135`). 그래서 `Full` 읽기는 그때만 생긴다.
- **읽는 쪽은 꼬리에서 이름을 푼다.**
  - 꼬리에 없는 이름은 꼬리 atom 을 덮지 않는다. 그 이름은 base 앞에 있거나, 전체에도 없다(`keeper_compaction_atom.mli:107-111`).
  - `Not_in_list` 와 `Front_at_least` 는 그대로 둔다. 정확한 위치로 바꾸지 않는다. 그 차이를 읽는 것은 생산자뿐이고, 생산자는 `Full` 을 쓴다.
  - 읽는 쪽 `anchor_covers_past` 는 덮은 끝을 working state 의 read end 와 견준다(`keeper_turn_driver_try_provider.ml:1747-1755`). base 가 그 read end 이하라서, 덮은 끝이 base 앞이면 전체에서도 read end 앞이다. 그래서 꼬리와 전체가 같은 답을 낸다.
  - `Leading k` 는 첫 turn ID 앞의 atom 이다. 꼬리 첫 atom 이 turn ID 를 가지면 모든 `Leading` atom 은 base 앞에 있다.
  - `In_turn` 의 순번은 목록 전체에서 Keeper turn 마다 센다. 그 Keeper turn 이 base 앞에서 시작했으면 꼬리의 순번이 작아진다.
  - 그래서 꼬리 첫 메시지에 turn ID 가 없으면 더 앞에서 다시 읽는다. ID 가 있는 첫 메시지는 그 Keeper turn 의 첫 메시지다. Agent Core 턴은 입력에만 ID 가 있고, 이어 붙인 턴의 행 중간에서는 닫히지 않는다. 운영 경계에서 ID 있는 첫 메시지 1,265개 가운데 turn 중간인 것은 0개였다(2026-12-23). 그래서 anchor 가 꼬리 첫 Keeper turn 을 가리켜도 순번이 같고, 로더는 anchor 를 읽지 않는다.
  - rollover 로 닫힌 turn 은 마지막 Assistant 앞에서 닫힌다(`keeper_turn_checkpoint.ml:83-107`). Assistant 응답에는 turn ID 가 없다. 그래서 rollover 바로 뒤 꼬리는 한 번 물러난다.
  - 꼬리 안에서 시작한 Keeper turn 은 순번이 전체와 같다. 이것은 turn ID 가 끊겼다가 다시 나오지 않는다는 데 기댄다. 운영에서 0건이었다(위 표).
- **S3c3 는 운영 anchor 를 모두 꼬리와 전체로 풀어 견준다.** `front` 가 메시지 이력 위에 놓는 `Canonical_turns` 경계도 포함한다(`keeper_compaction_atom.ml:323-369`). 다른 atom 을 가리키는 것이 하나라도 있으면 S3f 로 가지 않는다. rollover 때문에 물러난 횟수도 같이 센다.
- **S3c3 측정(2026-12-12, 읽기만).**
  - 대상: 운영 Keeper 의 compaction 저장소 29개에서 frame 마다 마지막 coverage 를 꺼냈다. message history 29개, canonical turns 12개다. 체크포인트 head 가 남은 Keeper 26명을 쟀다. 3명은 coverage 가 가리키는 세션의 head 가 없다.
  - 방법: main 빌드의 `atoms_of_messages`, `covered_end`, `front` 를 그대로 링크했다. 같은 체크포인트를 전체와 꼬리로 읽고, 꼬리에는 위 물러남 규칙을 건다.
  - 꼬리 시작: 마지막 300·1,000·3,000·10,000 메시지 지점, 그리고 마지막 3,000 메시지 안의 Keeper turn 시작마다다.
  - 결과: 꼬리 시작 5,860곳 중 5,859곳에서 꼬리가 덮은 atom 수와 `front` 가 전체에서 옮긴 값과 같다. 그중 5,205곳은 anchor 가 꼬리 안의 atom 을 덮는다.
  - 물러남: 한 번 92곳, 두 번 0곳이다. 전체를 읽어야 한 것은 1곳이다. 메시지 42개짜리 이력이라 꼬리를 읽을 일이 없다.
  - 꼬리 안에서 시작한 Keeper turn 의 atom 이름은 6,147,975개를 견줬고 모두 전체와 같다. turn ID 가 끊겼다 다시 나오는 경우가 없다는 가정과 맞는다.
  - 그래서 S3f 로 간다. 꼬리는 S3f 전까지 생기지 않으므로 S3c3 는 코드를 넣지 않는다. 생산자가 `Full` 을 받는 타입은 `Full` 이 처음 생기는 S3d 에서, 꼬리에서 물러나는 규칙은 base 를 고르는 S3f 로더에서 짠다. 부르는 곳 없는 코드를 미리 넣지 않는다.

#### 용량 자르기

- Agent Core 경로는 `project_with_drop` 을 부르지 않는다. 고른 시작에서 `project_from_atom` 으로 자른다.
- official client 의 `window_carried_range`(`keeper_official_client_host.ml:745`)는 이미 자른 범위를 넘긴다. 격자가 범위의 첫 메시지(working state 가 있으면 그다음)에서 시작하므로 꼬리와 전체가 같다.
- Claude Code 와 새 Codex thread 는 범위를 고르기 전에 원천 이력 전체에 용량 자르기를 건다(`keeper_official_client_host.ml:1012-1018, 1060`). 그 자르는 자리가 범위를 정한다(`ml:466-479`).
  - S3c2c 전의 격자는 그 목록의 atom 0 부터 셌다. 꼬리에서는 atom 0 이 base 라서 자르는 자리가 달라진다.
  - 격자를 메시지 번호로 센다. 고정 메시지는 세지 않는다. 요청마다 붙는 task reference·working state·carrier 가 격자를 밀지 않고, 저장된 이력에는 고정 메시지가 없어서 번호가 저장된 메시지 번호와 같다. 후보는 메시지 번호 k·Q 이상에서 처음 열리는 atom 이다. 격자가 이력에 고정돼 있어 보낸 앞부분이 prompt cache 를 다시 쓸 수 있다(`runtime_model_input_tail_window.ml:391-398`).
  - lane 의 자르는 자리(`own_first_atom`)는 네 값과 견준다.
    - seed(`ml:479`)
    - turn start(`ml:466`)
    - Librarian 이 읽은 끝 `end_atom`. working state 가 있든 없든 견준다(`ml:597, 619`). seed 가 없으면 `librarian_must_reach` 가 자르는 자리 자신이라(`ml:503-506`), 실제로 견주는 값은 이 끝이다.
    - refused start(`ml:550`)
  - g 는 이 네 값 중 가장 앞선 것 이하의 가장 큰 후보다. base 는 g 이하에 둔다.
  - base 가 격자 줄 위에 있지 않으면 꼬리는 자기 atom 0 을 후보로 내지 않는다. 그래서 꼬리 전체가 맞아도 첫 격자 후보까지 자르고, `dropped_atoms` 로는 g 가 맞았는지 알 수 없다. S3d 는 g 를 적기 전에 g 뒤의 크기를 직접 견준다(S3c2c 독립 리뷰).
  - 꼬리에서 g 가 맞으면 자르는 자리는 g 이하라는 것만 안다. 네 값이 모두 g 이상이라 견준 결과는 전체와 같다. lane 은 자르는 자리를 g 로 적는다.
  - g 가 맞지 않으면 전체의 자르는 자리도 g 뒤, 곧 꼬리 안에 있다. 자르기를 늦출수록 남는 크기는 줄기만 해서 꼬리가 같은 자리를 찾는다.
  - g 를 저장하는 곳은 없다. turn 기록, ledger, `sends_from` 은 고른 projection 을 읽는다(`ml:1110-1130`).
  - turn boundary 를 모르는 갈래(`ml:468-475`)는 lane 의 자르는 자리가 곧 범위다. 그래서 turn log 의 마지막 끝을 모르면 전체를 읽는다.
  - 이것은 Claude Code 와 새 Codex thread 의 지금 자르는 자리를 바꾼다.
  - Q 는 메시지 120 개다. 설정 키 `tail-window-atoms` 를 `tail-window-messages` 로 바꿨다(hard cut, 사용자 결정). 운영 TOML 에는 이 키가 없었다.
    - 운영 체크포인트(12-11, 세션 41개, 메시지 507,043개)에서 atom 하나는 평균 메시지 1.8 개였다. 최근 3,000 메시지에서 60 atom 창은 메시지 p10 80개, p50 113개, p90 120개에 걸쳤다. 120 이면 자르는 자리가 옮겨 가는 빈도가 60 atom 과 비슷하다.
  - 고른 범위를 자르는 `window_carried_range` 도 메시지 격자를 쓴다. 격자는 범위의 첫 메시지부터 센다. 꼬리와 전체가 같은 범위를 받으니 같은 자리를 자른다. 단위가 하나라 설정 키도 하나다.

#### pinned 메시지

- `annotate` 는 다음 메시지를 pinned 로 둔다(`runtime_model_input_tail_window.ml:154-172, 188-213`).
  - origin 이 `System_context` 나 `Outside_context` 인 메시지
  - working state, compaction anchor
  - System 역할의 non-historical 메시지
- pinned 메시지는 어느 자르기에서도 남는다. 그래서 base 앞에 저장된 pinned 메시지가 있으면 꼬리와 전체의 요청이 다르다.
  - preamble 도 갈린다. 꼬리 첫 atom 부터 여는 range 도 base 앞 메시지를 빼므로, 그 atom 이 User 메시지가 아니면 preamble 을 붙인다(`project_from_atom` 이 `first_message` 를 받는다, S3d5c). 전체는 base 앞 pinned 메시지 가운데 compaction anchor 가 있으면 preamble 을 붙이지 않는다.
- 운영 체크포인트에 저장된 pinned 메시지는 0개였다(위 표). working state 와 compaction anchor 는 요청마다 만들고 저장하지 않는다.
- 저장할 때 pinned 메시지를 거절하는 검사는 두지 않는다(S3e). 막을 저장이 운영에 하나도 없는데, 검사를 두면 이력 저장이 실패하는 길만 하나 는다. 누군가 pinned 메시지를 저장하기 시작하면 그 변경이 이 절을 다시 정한다.
- head 에 pinned 색인을 두지 않는다. 그 색인은 purge 와 clear 가 같이 맞춰야 하는 두 번째 정본이 된다.
- 요청마다 앞에 붙는 pinned 행은 `openings` 와 용량 격자가 다르게 센다(S3d2 에서 찾음, S3d 전부터 그렇다).
  - Codex 와 Claude Code 는 task reference 를 이력 앞에 붙인다(`keeper_codex_runtime.ml:1271`, `keeper_claude_code_runtime.ml:1194`).
  - 격자는 고정되지 않은 메시지만 센다(`atoms_to_cut`). `openings` 는 모든 자리를 센다.
  - 그래서 그 목록에서 `openings` 가 주는 메시지 번호는 저장된 번호보다 하나 크다. digest 없이 저장된 개수(Librarian 닫힌 메시지, 턴 로그)를 atom 으로 바꾸면 한 atom 앞에서 열 수 있다. seed 와 ledger 는 여는 메시지 digest 를 보므로 어긋나면 버려진다. `sends_from` 은 0번 atom 에서 시작하지 않을 때 하나 크게 적힌다.
  - `openings` 가 세는 법은 그대로 둔다(S3e). task reference 는 Resume 에만 붙고, Resume 은 보낼 범위를 고르지 않는다. 그래서 이 목록의 번호로 저장된 이력을 읽는 곳이 없다.

#### 턴 경로 밖의 소비자 (S3d)

2026-12-12 에 main 을 읽어 턴의 체크포인트 값을 받는 곳과 턴 안에서 체크포인트를 따로 읽는 곳을 찾았다. 아래 단계 표의 S3d 행이 적었던 넷(bridge, hydrate, exact snapshot 참조, forecast)보다 많다. 턴 밖에서 디스크를 직접 읽는 곳(boot 꼬리 복구, 대시보드 체크포인트 API, history clear)은 턴 값과 상관없어 그대로 둔다.

- 턴의 로드는 `Keeper_context_core.load_context_from_checkpoint_classified` 한 곳이다(`keeper_context_core.ml:213-217`, `keeper_run_context.ml:196-206`). 값은 `ctx_work`·`existing_history_messages`·`resume_agent_core_checkpoint` 로 bridge, hydrate, forecast, 입력 checkpoint producer, approval, driver 로 간다.
- Claude Code, Codex, ACP 는 체크포인트를 따로 읽지 않는다. driver 의 `initial_messages` 를 받는다.
- #58475 가 턴 로드마다 `checkpoint_load` 시간 줄을 남긴다. 운영에서 잰 값은 아래 S3f 판정에 있다.

턴 경로의 history 는 닫힌 합이다.

```
Keeper_turn_history.t =
  | Full of Agent_core.Checkpoint.t
  | Tail of Keeper_checkpoint_store.tail
```

- `first_message` 는 Full 이면 0, Tail 이면 `base_messages` 다. working context 도 이 값을 든다. 그래서 그 `message_count` 는 `first_message + 꼬리 길이` 다.
- 저장은 한 함수(`Keeper_turn_history.save`)다. Full 은 지금 저장, Tail 은 `save_agent_core_tail_for_keeper` 로 간다. `Turn_closes_before` 의 `open_from` 은 둘 다 메모리 목록 안 번호다(`plan_after_base` 도 꼬리 목록 안에서 자른다).
- writer 의 `sink` 는 Agent Core 의 메시지 목록을 그대로 넘긴다. Agent Core 는 `initial_messages` 뒤에 붙이기만 하므로, Tail 이면 그 목록은 꼬리와 이번 턴 메시지다. base 앞 메시지는 메모리에 없어 다시 쓰이지 않는다. `initial_messages` 가 꼬리이고 `sink` 값이 그 꼬리로 시작하는지는 시험으로 고정한다(#58533 리뷰).
- 앞 판은 Full 에 출처(`Loaded_for_save`, `Rewritten`, `Fresh`), Tail 에 증명과 head 를 더 붙였다. 읽는 곳이 생기는 단계에서 붙인다. 증명은 S3d3 의 턴 자기 증명, 출처는 읽는 곳이 없어 붙이지 않았다.
- `exact_reference` 는 Tail 이면 턴 자기 증명으로 만든다. 전역 증명 표에 기대지 않는다. 기대면 증명이 없을 때 꼬리만의 digest 가 조용히 나온다(`keeper_checkpoint_store_exact_snapshot.ml:53`).
- 전체 목록(`Keeper_turn_history.whole`)은 필요한 곳에서만 읽는다.
  - 저장소의 `load_agent_core_before_base` 가 head 전체를 decode 하고 앞 `base_messages` 개를 돌려준다. 그 읽기의 증명은 남기지 않는다. 그래서 턴의 for-save 증명을 바꾸지 않는다.
  - 읽은 head 의 `base_messages` 지점 chain 이 꼬리의 `base_chain` 과 다르면 `Base_moved` 다. 다른 쓰는 쪽이 끼어든 경우다.
  - 결과는 디스크의 앞 `base_messages` 개와 메모리의 지금 꼬리를 잇는다. 읽고 버린다. 이 결과는 턴의 history 가 되지 않고 저장에도 가지 않는다. 꼬리 저장에 전체 목록을 넘기면 `plan_after_base` 가 앞부분을 두 번 쓴다.
  - 그래서 compaction 생산자처럼 읽고 끝나는 곳만 부른다. Full 이면 아무것도 읽지 않고 받은 목록을 그대로 돌려준다.
- 턴 시작에 꼬리로 풀 수 없는 소비자(bridge, hydrate, 턴 안 forecast)는 이유를 든 `Whole_history_required` 를 낸다. 처리는 `Keeper_turn_start.read` 한 곳이다. 거기서 for-save 전체 로드로 다시 읽고 `Full` 로 돈다. 이유는 로그 한 줄로 남긴다. 아직 아무것도 저장하지 않았으니 증명을 바꿔도 된다.

| 소비자 | 언제 | 꼬리 설계 | 꼬리에 없으면 |
|---|---|---|---|
| bridge `keeper_turn_bridge.ml:709-734` | 매 턴 | 꼬리 행만으로 dedup 한다(`uncheckpointed_official_turns_after`). pending turn 마다 `Closed` 줄의 mark 를 같이 든다. 그 turn 의 행은 뒤 turn 이 읽은 전체 이력 뒤에 붙고, 그 이력은 mark 의 닫힌 개수 이상이다. 그래서 꼬리에 표시가 없는 pending turn 의 닫힌 개수가 base 이상이면 전체에서도 표시가 없다. 회복 purge 는 구조가 깨진 곳부터 끝까지 자르고 reset 으로 세지 않는다. 그래서 head 가 mark 아래로 내려간 뒤 다음 턴이 그 turn 을 mark 아래에 다시 붙일 수 있어, 그 뒤로는 mark 를 믿지 않는다. head 가 turn log 의 마지막 줄 뒤에 바뀌었는지도 같은 읽기에서 본다. 그 reset 은 다음 줄을 쓸 때에야 적히고, 턴의 Admit 줄은 `prepare_run_context` 뒤에 쓰인다 | 닫힌 개수가 base 보다 작거나, 닫힌 뒤 회복 purge 가 있었거나, head 가 마지막 줄 뒤에 바뀌었으면 `Whole_history_required` → 전체 로드 |
| hydrate `keeper_canonical_hydrate.ml`(`missing_turns_after`). 꼬리 입구를 부르는 곳은 턴 시작 `Keeper_turn_start.read` 와 ACP 세션 시작 `Keeper_acp_start_list.load` | 매 턴 | 저장된 행은 차례로, 앞 행이 끝난 자리부터 맞춘다. turn ID 표시가 글보다 먼저다. 꼬리가 표시한 가장 새 행의 마지막 표시 뒤에서 앞 행이 끝날 수 없으면, 전체 이력도 가장 새 행을 그 표시에서 맞춘다. 그 뒤 행은 표시 뒤만 읽으므로 꼬리에서 같은 함수로 맞춘다. 글 맞추기도 같다. 앞 행이 표시 뒤에서 끝나는 길은 셋이다. 그 행의 표시가 그 자리나 뒤에 있을 때(같은 ID 가 두 행에 있으면 같은 자리다), 그 행의 입력이 표시 없이 뒤에 있을 때, 입력 없는 행의 답이 표시 없이 뒤에 있을 때다. 입력은 표시까지의 마지막 user 메시지(글이나 표시가 있어 답 찾기가 거기서 멈춘다)부터 본다 | 꼬리에 대화가 없거나, 표시된 행이 없거나, 표시까지 답 찾기를 멈출 user 메시지가 없거나, 위 셋 중 하나면 `Whole_history_required` → 턴 시작은 전체 로드, ACP 세션 시작은 그 자리에서 base 앞을 읽어 전체로 맞춘다 |
| 턴 안 forecast `keeper_next_request_forecast.ml:455-505, 694-722` | 매 턴 | `read_range` 가 history 를 받고 `openings` 를 `first_message` 에서 연다. 꼬리 입구(`first_request_after`)는 range 가 읽는 네 위치를 메시지 번호로 본다. Memory read end, turn log 마지막 unit 끝, runtime ledger 의 atom, 가장 새 응답 기록의 front 다. seed 는 range 가 읽을 때만 본다. 붙잡는 ledger 가 없거나 read end 가 있을 때다 | 넷 중 하나가 base 앞이면 `Whole_history_required` → 전체 로드 |
| 단독 forecast `keeper_next_request_forecast.ml:758-833` | 운영자 조회 | 턴 history 가 없다. 전체를 읽으니 읽은 목록의 길이가 곧 head 의 개수다. S3f 에서도 그대로 둔다. 운영자가 한 번 묻는 조회라 턴을 붙잡지 않는다 | — |
| 요청의 `openings` (driver, try_provider, official host, ACP) | 요청마다 | history 의 `first_message` 를 넘긴다. ACP `prefer_handoff` 목록은 체크포인트 번호가 아니라 0 부터 세고, 시작 자리도 그 목록 위에서 고른다(`Keeper_acp_start_list`). driver 도 forecast 의 네 위치를 꼬리에서 읽는다. 꼬리가 놓지 못한 ledger 는 `lookup_in_history` 가 표에서 지운다(`keeper_turn_driver_try_provider.ml:2605, 2876`). 꼬리 첫 atom 부터 여는 range 의 preamble 은 전체와 같다(위 pinned 메시지). anchor 는 Keeper turn 이름으로 놓는다. 꼬리에 없는 turn 이면 덮은 것이 꼬리 앞에서 끝난 것이라, 전체에서처럼 읽은 끝 뒤를 덮지 않는다(`anchor_covers_past`) | 아래 「어디까지 읽나」로 생기지 않는다 |
| `provider_transcript_admission` `keeper_agent_run.ml:169-248` | 매 턴 | 꼬리를 검사하고 꼬리 안의 열린 묶음을 닫는다. tool_use id 는 한 assistant 메시지 안에서, 결과 id 는 한 도구 묶음 안에서만 겹침을 거절한다(`keeper_transcript_unit.ml:207, 267`, `tool_result_projection.mli:34-36`). 그래서 base 앞뒤의 id 겹침은 거절되지 않는다. base 앞의 열린 묶음은 꼬리 턴이 보지 못한다(아래) | 지금처럼 고칠 수 없는 구조는 거절 |
| 턴 저장·finalize `keeper_turn_checkpoint.ml:79-128` | 단계마다 | 위 저장 함수 | — |
| `saved_tool_boundary_is_current` `keeper_turn_checkpoint.ml:45-61` | 도구 결과 저장 뒤 모델 재시도 | 잠금 아래 head 바이트의 digest 를 견준다. 달라졌을 때만 전체 이력을 검증해 저장한 content digest 와 견준다 | — |
| 입력 checkpoint producer `keeper_input_checkpoint_producer.ml:53-115` | 입력 참조가 있는 trace 의 매 턴 | retained head 만 읽고 저장 chain 으로 앞부분을 본다. chain 이 앞부분을 보이지 못하면 retained 메시지를 decode 해 값으로 견준다. 꼬리면 base 앞 메시지를 그 자리에서 읽어 잇는다. retain 은 `plan_after_base` | base 앞을 읽지 못하면 `Earlier_history_unread` |
| manifest 개수 `keeper_agent_run.ml:1274-1307` | 매 턴 | `base_messages + 꼬리 길이` | — |
| 승인 판단 모델에 알리는 뺀 이력 개수 `keeper_run_tools_setup.ml` | 승인이 걸린 도구 호출 | `first_message + 꼬리에서 뺀 개수` | — |
| wire capture 개수 `keeper_wire_capture.ml:251` | 요청마다 | 바꾸지 않는다. 요청이 받은 목록을 세고, 옆 digest 도 같은 목록을 해시한다. 저장된 이력이 아니라 그 요청을 적는다 | — |
| Session `message_count`, memory 상태 | 매 턴 | working context 의 `first_message + 길이` | — |
| post-turn 개수 | 매 턴 | 바이트 수처럼 디스크 head 에서 센다(`canonical_message_count`). 꼬리 저장의 결과 checkpoint 는 꼬리뿐이다 | — |
| 모델 교체 이미지 판단, media, identity tool 이어 들기 | 매 턴 | 꼬리만 훑는다. 꼬리는 보내는 범위를 포함한다. 꼬리 앞에서만 부른 도구는 이어 들지 않는다. 그 턴은 도구 배열이 바뀌어 provider 의 cache prefix 를 한 번 새로 쓴다 | — |
| compaction 생산자: Agent Core `keeper_turn_driver_try_provider.ml:1116, 1196`, Codex, Claude Code, ACP `History_*` | 크기 거절·overflow·cold-seed 실패 넘김 | 턴 history 의 front 를 받는다. 꼬리면 commit 하기 전에 전체 목록을 읽고, 자기 목록에서 정한 atom eviction 을 메시지 번호로 전체 목록에 옮긴다(`Keeper_turn_history.whole_for_eviction`). 꼬리만으로 coverage 를 먼저 보지 않는다(아래) | 읽기 실패·`Base_moved` 면 commit 을 건너뛰고 남긴다 |
| ACP 원본 해시 `Keeper_canonical_source.of_turn` | ACP 매 턴 | v2 해시: 턴의 읽기가 증명한 head 의 메시지 chain 에서 시작해 저장 전 메시지를 이어 걷는다. base 와 상관없다 | — |
| approval admission, direct continuation | Gate 해결·재개 | Full 로 읽는다. 승인을 저장할 때 head 가 사라졌으면, 전체를 든 턴은 든 이력을 저장하고 꼬리를 든 턴은 거절한다. 꼬리만 저장하면 그것이 이력 전체가 된다. 그 턴의 history 는 `Full{Rewritten}` 이다. 꼬리로 시작한 턴이 승인으로 전체를 받으면, 인자 참조를 묶을 목록에도 꼬리 앞 메시지를 이어 같은 번호로 맞춘다(`Keeper_turn_history.from_message_zero`). direct continuation 과 입력 대기 응답은 원본과 지금 exact snapshot 을 통째로 읽고 decode 한 뒤 값으로 견준다. chain 으로 견줘도 읽기와 decode 는 그대로라 값 비교를 둔다 | — |
| native 호출 기록 `keeper_direct_native_continuation.ml`, 답 잘라 내기 `keeper_input_history_cut.ml` | 사람이 거는 채팅 턴의 단계마다 | 턴은 꼬리로 시작한다. 보관하는 체크포인트는 꼬리의 증명으로 전체 이력의 참조를 만들고 base 뒤에 계획한다. 그래서 단계마다 꼬리만 encode 하고, 재시작은 보관본을 전체로 읽는다. 실행이 시작한 메시지의 자리는 이력 전체의 번호로 저장한다(`Agent.execution_store ~first_message`): 재시작한 실행은 꼬리가 아니라 전체 목록을 든다. 보관본에서 읽은 전체 목록은 턴이 든 값으로 바꿔 끼운다(`Keeper_turn_history.from_front`): 증명은 읽은 그 값만 덮는다. 답을 받은 턴은 전체를 읽지 않는다. 전체를 읽는 때는 재시작, 잘라 내기 증명, 도구를 쓴 호출이 실패한 뒤다: 끝난 도구 결과가 보관본에 남았는지 견주고, 다음 호출이 그 이력을 잇는지 다시 견준다 | 보관본이 턴이 읽은 이력과 이어지지 않으면 거절 |
| `persist_pre_tool_rejects` `keeper_official_client_host.ml` | 거절이 있는 실패 턴 | `Keeper_turn_history.load` 로 마지막 닫힌 turn 부터 읽는다. 답 없는 호출이 남아 있으면 닫고, 그 뒤에 붙인다 | — |
| memory `search_history` `keeper_tool_memory_runtime.ml` | 이력을 찾는 도구 호출 | 꼬리에서 정확히 맞는 것이 한도보다 적으면 저장된 이력을 뒤에서부터 이어 훑는다(`find_last_agent_core_message`). 그다음 `history.jsonl` 을 본다. 체크포인트의 user 메시지는 `history.jsonl` 에 같은 글로 있지 않다(2026-12-23, 이력 6개의 서로 다른 메시지 433개 중 0개) | 읽지 못하면 `history_read_errors` 에 적는다 |

찾은 것 넷. 첫째는 지금도 비용이 들고, 나머지는 설계를 묶는다.

- 입력 checkpoint producer 는 입력 참조가 있는 trace 의 매 턴에 retained head 를 전부 decode 하고 `is_prefix` 로 견준다(`keeper_input_checkpoint_producer.ml:37-66`). 참조 행은 지워지지 않는다. 운영에서 참조를 든 Keeper 는 20명이고 모두 지금 세션을 가리킨다. 이력은 모두 작다(최대 메시지 2,268개). 그래서 지금 비용은 작다.
- retained 저장(`retain_exact_snapshot`)은 값 전체를 계획한다(`retain_exact_snapshot_with`). 입력 대기 publish, Gate suspend, direct defer, native 호출 기록이 이 길을 쓴다. 꼬리를 넘기면 둘로 갈린다.
  - 꼬리를 덮는 증명이 있으면 참조가 전체 digest 라 `Candidate_content_mismatch` 로 거절된다.
  - 증명이 없으면(읽는 사이 파일이 바뀐 꼬리 읽기, 또는 전체 로드·저장이 꼬리의 증명을 바꾼 뒤) 참조와 계획이 모두 꼬리만의 digest 라 꼬리만 든 retained head 가 조용히 설치된다.
  - 그래서 S3d3b 에서 꼬리 읽기는 자기 증명을 든다. 참조는 그 증명으로만 만든다(`exact_snapshot_of_tail`).
  - 값이 증명한 메시지로 시작하지 않으면 참조를 만들지 않는다(`Tail_not_proven`).
  - retained head 와 Gate 가 남기는 head 는 canonical 의 base 뒤에 계획한다. canonical 에 base 가 없으면 설치하지 않는다(`Candidate_not_after_base`).
- 열린 도구 묶음이 base 앞에 남을 수 있다. 저장 검사는 열린 묶음이 뒤의 도구 없는 메시지를 건너 남는 것을 허락한다(`keeper_transcript_unit.ml:180-186, 244-248`). CAS 저장(approval, direct 재개, history clear, 입력 대기 응답, boot 꼬리 복구, purge)은 이 검사를 거치지 않는다(`keeper_checkpoint_store_cas_save.ml:90-106`).
  - 그러면 꼬리 admission 이 그 묶음을 닫지 못한다. 꼬리의 다음 tool_use 는 꼬리 검사를 지나고, 저장된 이력은 전체 검사에서 `Overlapping_tool_cycle` 이 된다. 아무도 알리지 않는다.
  - 운영 head 39개(2026-12-12, 읽기만)에서 열린 묶음은 2개였고 둘 다 마지막 메시지 하나였다.
  - S3f 는 저장에 표시를 더하지 않고 읽은 꼬리만 본다. 꼬리의 도구 묶음이 꼬리만으로 맞지 않으면(base 앞 호출의 결과가 꼬리에 있으면) 더 앞에서 다시 읽는다. 그런 꼬리를 쓰면 검사가 매 턴 `Orphan_tool_result` 로 턴을 거절한다.
  - 결과를 끝내 받지 못한 묶음은 base 앞에 남을 수 있다. 그래도 해가 없다. 마지막 닫힌 turn 과 그 뒤는 늘 꼬리에 있어서, 끊긴 턴의 묶음은 바로 다음 턴의 검사가 닫는다. 그보다 앞에 남은 것은 요청이 싣지 않는 메시지이고, 전체를 읽는 턴의 검사가 닫는다.
- cold-seed 실패 넘김(`keeper_turn_driver_try_provider.ml:3133-3170`)은 요청에 working state 가 없으면 provider 시도마다 compaction 생산자를 부를 수 있다. 앞 판은 그래서 생산자가 꼬리에서 먼저 coverage 를 본다고 적었다. S3d6 은 그 검사를 두지 않았다.
  - 생산자가 불리는 일은 드물다. 운영 로그(2026-12-13 하루)에서 Agent Core 생산자가 epoch 을 쓴 것은 58번, 준비한 것은 73번이다. 같은 날 턴의 `checkpoint_load` 는 7,135번이다. 아무것도 쓰지 않은 호출은 로그에 남지 않는다. cold-seed 길은 working state 없이 턴 경계에서 여는 요청마다 앞 턴을 새로 덮으므로, 그 길의 호출은 대개 epoch 을 쓴다.
  - 꼬리에서 coverage 를 읽는 것은 위 물러남 규칙과 turn ID 가 끊겼다가 다시 나오지 않는다는 데 기댄다. S3c3 측정에서 꼬리 시작 5,860곳 중 1곳이 달랐다. 생산자가 꼬리에서 덮였다고 잘못 읽고 건너뛰면, 덮지 않은 atom 이 보관되지 않은 채 남는다. 드문 호출의 전체 읽기를 아끼려고 그 위험을 지지 않는다. S3f 측정에서 전체 읽기가 잦으면 다시 본다.
  - 꼬리 턴은 base 앞 메시지도 요청에서 빠진다. 그래서 cold-seed 길은 꼬리에서 빠진 atom 이 없어도 base 가 0 보다 크면 생산자를 부른다. 같은 요청이 전체 이력에서도 base 앞 atom 을 빠뜨리기 때문이다. 같은 까닭으로 working state 가 없을 때 anchor 를 싣는 판단(`anchor_rides`)과 commit 뒤 다시 짜는 판단(`leaves_out_past_working_state`)도 base 가 0 보다 크면 빠진 것이 있다고 본다.

사용자 결정(2026-12-12).

- ACP 해시는 v2 로 바꾼다. 바꾼 뒤 첫 턴에 ACP Keeper 마다 vendor 세션이 한 번 새로 열린다.
- 이력 전체를 훑던 셋(모델 교체 이미지 판단, identity tool 이어 들기, manifest 이력 digest)은 꼬리 기준으로 바꾼다. base 앞의 오래된 이미지는 더 이상 모델 교체를 일으키지 않는다.
- 입력 producer 의 앞부분 검사는 저장된 바이트의 chain 으로 먼저 견준다(S3d4). chain 이 어긋나면 값으로 견주므로 업그레이드 뒤에도 `Source_changed` 로 끝나지 않는다.

**어디까지 읽나(S3f).** 읽을 길이는 읽기 전에 정한다(`Keeper_history_reach`). 턴의 요청이 어디서 시작하는지는 턴을 시작하기 전에 모두 적혀 있고, 모두 저장된 이력의 메시지 번호다. 그래서 메시지를 하나도 읽지 않고 고를 수 있다.

- 보는 자리는 넷이다: turn log 마지막 unit 의 끝, Memory 가 읽은 닫힌 메시지 수(commit log 의 마지막 줄. 열린 작업자는 그 줄을 들고 있고, 서버가 막 켜져 아직 열리지 않았으면 디스크에서 읽는다), 가장 새 응답 기록의 front(빈 이력이면 메시지 0), 그 trace 의 runtime 마다 크기 ledger 가 적은 가장 앞 메시지. ledger 는 front 만이 아니라 `read_end` 와 `measured_end_atom` 까지 본다. 창을 붙잡는 동안 ledger 의 front 가 앞 턴에 머물러도 꼬리가 그것을 담는다.
- 가장 앞선 자리의 메시지 하나 앞까지 읽는다. 전체에서처럼 모든 자리 앞에 이력이 있어야 한다. 마지막 닫힌 turn 이 꼬리에 들어서 hydrate 가 맞출 행도 생긴다.
- 그 번호를 용량 격자의 줄로 내린다. 줄 간격은 runtime 마다 다를 수 있으니(`tail-window-messages`) 모든 runtime 의 간격으로 내려 가장 앞선 줄을 쓴다. 그러면 위 네 자리보다 앞선 격자 후보가 꼬리에 있어서 g 를 따로 적지 않아도 자르는 자리가 전체와 같다.
- 가장 앞선 자리가 atom 안에 떨어지면 읽은 뒤에 한 번 더 앞에서 읽는다(`Keeper_history_reach.further_back`). 한 호출의 결과 둘 사이에서 끝난 턴의 끝이 그렇다. 이력의 끝도 가장 새 atom 안으로 본다. 다음 메시지가 그 atom 에 붙을 수 있기 때문이다. 요청은 그 atom 을 연 메시지에서 시작하는데, 그 메시지가 고른 줄보다 앞이면 atom 이 꼬리의 격자 후보에서 빠진다. 그래서 여는 메시지 앞의 줄까지 읽는다. 이렇게 읽으면 그 자리와 용량으로 자른 자리 가운데 더 뒤의 것이 전체에서와 같은 atom 임을 `proofs/tail_window` 가 증명한다.
- 거절된 시작점은 읽는 길이를 묶지 않는다. 요청은 그 뒤에서 열리므로, 꼬리가 그것을 지나 시작해도 놓을 것이 없다.
- 자리를 읽지 못하면 전체를 읽는다: turn log 가 비었거나 읽히지 않을 때, 마지막 unit 이 다른 trace 일 때, Memory commit log 가 읽히지 않을 때, turn 기록을 어디까지 거슬러 읽을지 turn log 가 주지 못할 때다.
- pending bridged turn 의 닫힌 개수는 따로 읽지 않는다. 그 turn 이 base 앞에서 닫혔으면 bridge 가 `Whole_history_required` 를 낸다. 드문 일이고, 읽는 곳을 하나 더 두지 않아도 답이 맞다.

꼬리가 전체의 끝처럼 읽히는지는 읽은 뒤에 본다(`Keeper_turn_history.load`). 아니면 한 메시지 앞의 경계에서, 다음에는 그 두 배 앞에서 다시 읽고, 메시지 0 에 닿으면 전체다.

- 첫 메시지가 atom 을 연다. 아니면 그 뒤 atom 번호가 모두 하나씩 어긋난다.
- 첫 메시지에 Keeper turn 이름이 있다. 없으면 compaction 이름이 그 turn 의 atom 을 틀린 자리부터 센다.
- 닫힌 메시지가 하나는 있다.
- 도구 묶음이 꼬리만으로 맞는다(위).

운영에서 잰 값이다(2026-12-23 새벽, 경계 1,426곳). 이름 있는 user 메시지로 시작하는 경계가 1,202곳, 이름 있는 assistant 메시지가 171곳이다. Keeper 57개는 한 번도 물러나지 않았고 하나가 다섯 번 물러났다. hydrate 가 전체를 요구한 경우는 없었다. Memory 가 며칠째 읽지 못한 Keeper 둘과, ACP 인계 목록의 번호가 이력 번호로 잘못 적힌 기록을 빼면 꼬리는 모두 메시지 1,660개 이하다. 앞의 둘은 읽은 끝이 멈춘 자리까지 읽으므로 Memory 가 다시 읽을 때까지 지금처럼 길게 읽는다.

`Full{Rewritten}` 턴(approval 해결, direct 재개)은 계속 전체를 읽고 전체를 저장한다. `checkpoint_load` 줄은 이 턴을 남기지 않는다(continuation 은 exact snapshot 으로 읽는다). direct continuation 만 세는 기록은 없다. 상한은 운영 transition audit(2026-12-11, 끝난 턴 3,287)에서 잰다. 자극 없는 턴(직접 요청과 자기 주기)이 558(17%), Ask 답으로 깬 턴이 60(1.8%)이다.

S3d 는 여덟 단계로 나눈다. 턴이 전체를 읽는 동안 S3d4 와 S3d8 말고는 동작이 같다. `first_message` 는 0 이고, `Full` 에서는 `Whole_history_required` 가 나지 않는다.

- S3d4 는 입력 producer 의 앞부분 검사에서 저장된 바이트의 chain 을 먼저 본다. 두 chain 이 같으면 같은 메시지라서 retained 메시지를 decode 하지 않는다. chain 이 다르거나 턴의 읽기 증명이 값을 덮지 않으면, retained 메시지를 decode 해 지금처럼 값으로 견준다. 다른 빌드가 쓴 바이트는 값이 같아도 chain 이 다르기 때문이다. 그래서 위 결정이 받아들인 업그레이드 뒤 `Source_changed` 는 생기지 않는다. 꼬리는 base 앞 메시지를 들지 않아 값으로 견줄 수 없다. 꼬리 턴의 chain 이 어긋나면 S3f 가 base 앞 메시지를 읽어 견준다.
- S3d8 은 ACP 해시를 바꾼다. ACP Keeper 마다 vendor 세션이 한 번 새로 열린다. 바꾸는 순간 답을 기다리던 ACP Gate 는 원본이 바뀐 것으로 읽혀 거절된다.

| 단계 | 하는 일 |
|---|---|
| S3d1 | `Keeper_turn_history` 와 저장 함수. 턴 writer 가 history 로 저장한다. working context 가 `first_message` 를 들고, manifest·Session·memory 상태는 `first_message + 길이`, post-turn 은 디스크 head 에서 센다 |
| S3d2 | `first_message` 를 forecast `read_range` 와 요청 `openings` 로 넘긴다. driver, try_provider, official host(Codex, Claude Code), ACP 가 받는다. ACP 는 Start 목록이 canonical handoff 이면 0, 턴 자기 목록(handoff 가 비었거나 못 읽은 경우 포함)이면 턴의 번호다. 단독 forecast 는 전체를 읽으니 0 이다 |
| S3d3 | 두 PR 이다. S3d3a: 저장 결과가 head 바이트와 전체 이력의 digest 를 각각 든다(꼬리 저장도 같다). `saved_tool_boundary_is_current` 는 잠금 아래 head 바이트가 그대로면 메시지 디코드를 건너뛴다. 배치가 바뀌면 이력을 검증한 뒤 content digest 가 같을 때만 허용한다. S3d3b: `exact_reference` 와 꼬리 retain 은 턴 자기 증명으로만 만든다 |
| S3d4 | agent_core `chain_at`·`head_chain`. 증명이 head 의 history 를 들어 base 앞 위치도 segment 와 bundle 하나로 chain 을 낸다. 입력 producer 는 retained head 만 읽고(`load_retained_head`) 턴 history 의 저장 chain 이 그 chain 으로 시작하는지 본다(`Keeper_turn_history.shows_prefix`). 보이지 않으면 retained 를 decode 해 값으로 견준다. 지금 걸리는 매 턴 전체 decode 가 여기서 사라진다 |
| S3d5 | 세 PR 이다. 소비자마다 꼬리 입구를 두고, 같은 체크포인트에서 꼬리와 전체가 같은 답을 내거나 전체를 요구함을 시험으로 보인다. 부르는 곳은 S3f 다. S3d5a: bridge 가 pending turn 마다 `Closed` mark 를 들고 꼬리 입구가 `Whole_history_required` 를 낸다. S3d5b: hydrate 꼬리 입구가 가장 새 표시 행에서 이어 맞추거나 `Whole_history_required` 를 낸다. S3d5c: 턴 안 forecast 꼬리 입구가 read end, turn log 끝, ledger, seed 중 base 앞에 있는 것을 `Whole_history_required` 로 낸다. 꼬리 첫 atom 부터 여는 range 도 preamble 을 붙인다 |
| S3d6 | 두 PR 이다. S3d6a: 저장소가 base 앞 메시지를 읽고(`load_agent_core_before_base`) `Keeper_turn_history.whole` 이 꼬리와 잇는다. atom eviction 은 메시지 번호로 전체 목록에 옮긴다(`Keeper_compaction_atom.eviction_in_whole`). Agent Core 생산자(cold-seed, 크기 한도, 거절 단계)가 driver 의 `history_front` 로 그 위에서 commit 한다. S3d6b: Codex, Claude Code, ACP 의 `run` 도 `history_front` 를 받는다. Codex·Claude Code 는 꼬리면 commit 전에 전체를 읽고 앞부분 eviction 을 옮긴다. base 앞 메시지도 요청에서 빠진 것으로 보아 rollover anchor 를 싣는다. ACP 는 rollover·overflow compaction 전에 전체를 읽어 keep ratio 와 coverage 를 전체에서 정한다 |
| S3d7 | `persist_pre_tool_rejects` 가 이력의 끝만 읽고 그 뒤에 붙인다. 이미지 판단과 identity tool 이어 들기는 이미 턴이 든 메시지만 훑으므로 바뀌지 않는다 |
| S3d8 | ACP 해시 v2. `Keeper_turn_history.front` 가 턴이 읽은 증명을 들고, `stored_and_after` 가 저장된 이력의 chain 과 턴의 체크포인트가 그 뒤에 든 메시지를 가른다. 보내는 목록이 아니라 체크포인트에서 가르므로, 끊긴 호출을 이력 중간에서 닫거나 이미지를 빼도 해시는 같다. 승인 뒤 재개와 direct 재개는 조건부 저장이 놓은 값으로 턴을 잇는다. 그 저장도 턴의 증명을 남겨서, 재개한 턴과 다음 턴이 같은 해시를 낸다. 증명이 턴의 값을 덮지 않으면 메시지마다 인코딩한다 |

#### 단계

| 단계 | 하는 일 | 상태 |
|---|---|---|
| S3a | 증명이 자기 base 를 든다 | #58361 병합 |
| S3b1 | agent_core `plan_after_base`: 꼬리를 그 base 뒤에 저장하는 계획 | #58374 병합 |
| S3b2 | Keeper 저장소가 꼬리를 읽고, 꼬리를 자기 base 뒤에 저장한다 | #58384 병합 |
| S3c1 | turn 기록 창과 `Model_input_front` 가 메시지 번호를 든다. 저장된 seed 와 거절된 시작점은 읽을 때 atom 으로 바뀐다. turn 기록 hard cut | #58420 병합 |
| S3c2a | `openings` 가 목록 첫 메시지의 번호를 든다. ledger 표가 위치를 메시지 번호로 저장한다 | #58436 병합 |
| S3c2b | 메시지 개수로 저장된 값(turn log, Librarian covered, request start)이 `openings` 로 atom 이 된다 | #58452 병합 |
| S3c2c | 용량 자르기 격자가 메시지 번호로 센다 | #58459 병합 |
| S3c2d | demotion 계획이 요청이 보내는 첫 atom 부터만 잰다. 운영 실측(2026-12-12, 메시지 2만 넘는 이력의 요청 353개): 계획 중앙값 4.5초·최대 32초, 계획이 다룬 메시지의 98.8% 가 첫 atom 앞이었다 | #58463(측정) 병합, 고침 #58491 |
| S3c3 | 운영 anchor 를 꼬리와 전체로 풀어 견준다. 코드 없음: 생산자의 `Full` 은 S3d, 꼬리 읽기는 S3f | 측정 통과(위) |
| S3d | 턴 경로 밖의 소비자가 꼬리를 받거나 `Full` 을 명시한다. 여덟 단계(S3d1~S3d8, 위). 먼저 턴 로드 시간을 운영에서 잰다 | #58475(측정), S3d1 #58533, S3d2 #58549, S3d3a #58578, S3d3b #58617, S3d4 #58663, S3d5a #58737, S3d5b #59113, S3d5c #59313, S3d6 #59405, S3d8 #61894, S3d7 #62023 |
| S3e | 쓰는 곳이 없는 옛 compaction anchor 표시 읽기를 지운다. pinned 메시지 저장은 거절하지 않는다(위) | #62023 |
| S3f | 턴 경로가 꼬리를 읽는다. 턴이 시작하며 읽는 것을 `Keeper_turn_start.read` 한 곳에 모은다. 어디까지 읽을지 정하고(`Keeper_history_reach`), 꼬리를 읽고, 저장되지 않은 뒤 턴들(bridge, hydrate)과 첫 요청이 여는 자리(forecast)를 꼬리에서 낸다. 하나라도 `Whole_history_required` 를 내면 전체를 읽고 처음부터 다시 낸다. 입력 producer 와 ACP 세션 시작은 그 뒤에 돌아서 거기로 돌아갈 수 없다. 둘은 그 자리에서 디스크의 base 앞 메시지를 읽어 전체로 답한다(ACP 는 사용자 결정 2026-12-14: 드물고 답이 정확하다). 꼬리의 atom 0 은 이력의 처음이 아니다. 꼬리 첫 atom 부터 보낸 요청은 `At_atom` 으로 적어 seed 를 남긴다. 로드 시간 줄(#58475)에 `from` 과 `base` 를 더해 전후를 잰다 | #62023 |

- S3c1 의 turn 기록 창은 이렇게 바뀐다.
  - `Model_input_front` 의 증인이 메시지 번호를 같이 든다. `At_atom` 과 `After_history` 는 `{message; digest}` 다.
  - `total_atoms` 를 지운다. 지금 이 값으로 가르는 경우가 둘이다(`keeper_carried_front.ml:76-84`, `keeper_turn_driver_try_provider.ml:3690-3706`). 둘을 `Model_input_front` 의 갈래로 나눈다.
    - 앞에 뺀 atom 이 없는 요청(`transmitted = total`)은 seed 를 남기지 않는다. 이것을 `From_first_atom {message; digest}` 로 적는다.
    - floor(#39013)는 atom 이 있는 이력에서 atom 을 하나도 싣지 않은 응답이다. 지금은 `Empty_history` 에 끝 너머 위치를 붙여 적는다. 이것을 `Floor` 로 적는다. `Empty_history` 는 이력에 atom 이 없을 때만 쓴다.
  - 저장된 seed 와 거절된 시작점은 메시지 번호를 든다. seed 를 읽는 함수(`seed_reader`)가 손에 든 이력의 여는 메시지 목록(`openings`)을 받는다. 그 자리에서 번호를 atom 으로 바꾸며 증인을 확인한다. 이것이 저장된 위치를 메모리 위치로 바꾸는 유일한 자리다.
    - `for_history` 가 아니라 읽는 자리에서 바꾸는 까닭: ACP 는 `for_history` 앞에서 기록된 seed 의 `first_atom` 을 옮겨 간 위치와 견준다(`keeper_acp_runtime.ml`). 거절된 시작점도 `for_history` 를 지나지 않고 쓰인다.
    - 번호가 이력의 여는 메시지가 아니면 `Front_atom_missing`, 증인이 다르면 `Front_message_differs` 로 버린다. 버린 seed 는 WARN 한 줄, 버린 거절된 시작점은 INFO 한 줄을 남긴다.
    - 가장 새 응답이 `Floor` 면 seed 가 없다. 잃은 위치가 없으니 아무 줄도 남기지 않는다. 그 응답은 이력의 atom 을 하나도 싣지 않았다는 답이다. 거절된 시작점이 `Floor` 면 `Front_atom_missing` 으로 버린다.
    - ACP 는 seed 가 없으면 자기 ledger 가 옮긴 위치(`moved_to`)에서 시작한다. 전에는 floor seed 가 `moved_to` 보다 뒤라서 남았다가 `for_history` 에서 버려져, seed 없이 시작했다.
  - 메모리의 seed, ledger, 그 밖의 위치는 S3c2 까지 atom 을 쓴다. 그래서 바꾸는 자리는 창을 적을 때(`observe`, ledger 의 응답 기록)와 seed 를 읽을 때 둘뿐이다. S3c2 가 메모리 위치를 메시지 번호로 바꾸면 두 자리의 변환이 사라진다.
  - TUI 는 `보낸 atom 수 / 전체 atom 수` 대신 보낸 atom 수와 앞 메시지 번호를 보여 준다. 대시보드는 새 모양을 디코드하지만 창을 그리지 않는다.
- S3c2 가 함께 풀 것(S3c1 리뷰).
  - 메시지 번호는 요청 목록의 자리로 센다. Claude Code 와 Codex lane 은 저장된 이력 앞에 task reference 메시지를 하나 붙일 수 있다(`keeper_claude_code_runtime.ml`, `keeper_codex_runtime.ml`). 그러면 번호가 저장된 이력보다 하나 크다. 지금은 task reference 가 Resume 에만 붙고 Resume 은 시작 범위를 고르지 않아 이 경우가 없다. 생겨도 증인이 달라 seed 를 버린다. S3c2 는 꼬리를 이 번호로 읽기 전에 저장된 이력 기준으로 센다.
  - ledger 의 `Carried_atoms` 는 digest 만 든다. 응답 기록은 같은 `openings` 에서 증인을 다시 구한다. ledger 위치가 메시지 번호가 되면 `Carried_atoms` 가 증인을 들어 이 재계산이 사라진다.
- S3c2 는 메모리 위치를 모두 메시지 번호로 바꾸지 않는다. 한 목록 안에서 계산하고 버리는 위치는 그 목록의 atom 번호로 둔다. 한 목록 안에서는 atom 번호끼리 서로 맞는다.
  - 목록을 넘어 사는 값만 메시지 번호로 둔다. ledger 표는 턴을 넘어 살고, 다음 턴의 꼬리는 base 가 다를 수 있다. turn 기록, turn log, Librarian covered, request start 는 이미 메시지 번호다.
  - official client, ACP, origin, demotion occurrence, forecast 의 위치는 한 요청을 만드는 동안만 산다. 들어오는 값을 바꾸면 그대로 맞는다.
  - 개수(뺀 atom 수, 재지 않은 atom 수)는 base 와 상관없다. 그대로 둔다.
  - 앞 판은 이 값들을 모두 메시지 번호로 바꾼다고 적었다. 그러면 30개 파일의 541곳이 바뀌고, 한 목록 안의 계산마다 변환이 생긴다.
- `openings` 는 목록 첫 메시지의 번호를 든다. 전체 이력이면 0, 꼬리면 base 다. 메시지 번호와 atom 사이 변환은 모두 `openings` 로 한다.
  - atom 에서 메시지: 그 atom 을 여는 메시지의 번호다. 끝 위치(atom 개수)는 가장 새 atom 을 여는 메시지 바로 다음 번호다. atom 이 없으면 목록 첫 번호다.
    - 목록 끝이 아닌 까닭: 턴 문맥을 실은 요청의 목록은 끝에 고정 메시지(carrier)가 붙고, 다음 목록에는 그 메시지가 없다. 목록 끝을 적으면 다음 라운드의 응답과 도구 결과가 그 자리에 들어와 끝이 atom 하나 뒤로 밀린다. 그러면 ledger 가 매 라운드 처음부터 다시 시작하고, 다음 턴에는 버려진다(S3c2a 독립 리뷰가 찾았다).
  - 메시지에서 atom: 그 번호 앞에서 열린 atom 의 수다. 목록 첫 메시지보다 앞선 번호는 이 목록에 없다.
  - 메시지 개수에서 atom(turn log 의 닫힌 메시지 수, Librarian covered, request start): 그 번호나 그 뒤에서 처음 만나는 고정되지 않은 메시지의 atom 이다(`atom_at_or_after`). 도구 결과처럼 앞 atom 에 붙는 메시지에서 끝나는 개수는 그 atom 이 된다. 바로 앞 줄의 변환은 다음 atom 을 준다. 하나는 열린 자리를, 하나는 닫힌 개수를 읽어서 둘을 따로 둔다.
    - 꼬리 앞에서 끝나는 개수는 그 꼬리에서 읽지 못한다. turn 경계는 모름(`Turn_boundary_unknown`)이 되고, Memory 읽은 끝은 `History_starts_after` 로 풀리지 않는다. S3f 는 base 를 이 둘보다 앞에 두어 이 경우를 만들지 않는다.
  - request start 는 그 요청이 빼는 마지막 메시지 바로 다음 번호에 목록 첫 번호를 더한 값이다. 그래서 Librarian 의 닫힌 메시지 수와 전체 이력 기준으로 견준다.
  - 목록 끝에 다른 atom 에 붙는 메시지가 늘어도, 옛 끝 번호는 같은 atom 수로 돌아온다. 그 메시지는 atom 을 열지 않는다.
- S3c2a 의 ledger 표는 넣을 때 그 요청 목록의 `openings` 로 위치를 메시지 번호로 바꾼다. 꺼낼 때는 손에 든 목록의 `openings` 로 atom 으로 바꾼다.
  - 바꿀 수 없는 위치가 있으면 그 ledger 는 이 목록에 맞지 않는다. 지금 `holds` 가 실패할 때와 같다.
  - 순수 `observe` 와 `holds` 는 atom 번호로 계산한다. 표만 바뀐다.
  - demotion 경계는 아래쪽 경계다. 꺼낼 때 목록 첫 메시지보다 앞선 경계는 목록의 첫 위치가 된다. 그 목록의 atom 은 모두 경계 뒤에 있다.
  - 넣을 때 목록 끝을 넘은 demotion 경계는 목록 끝 번호로 적는다. 거절된 요청의 atom 개수가 그 뒤 요청의 목록보다 클 수 있다. 끝을 넘은 경계는 목록의 atom 을 모두 강등한다.
  - 넣을 때 바꿀 수 없는 위치가 있으면 표에 넣지 않고 WARN 을 남긴다. 다음 요청은 새 ledger 로 시작한다.
  - 후보 하나가 쓰는 ledger 는 첫 요청을 만들 때 표에서 읽는다. 그때 처음 목록을 손에 든다. 앞 판은 후보를 만들 때 읽었다.
  - 넣을 때 바꿀 수 없는 turn 경계도 표에 넣지 않는다. 꺼낼 때 목록 밖의 turn 경계는 경계 없음이다.
- S3c2a 와 S3c2b 의 독립 리뷰가 남긴 셋은 S3f 에서 이렇게 풀었다.
  - ledger 의 `read_end` 와 `measured_end_atom` 도 꺼낼 때 목록 안에 있어야 한다. base 를 고를 때 front 와 함께 그 둘도 센다(`Table.names_from`).
  - `openings_from` 의 목록에서 첫 고정되지 않은 메시지가 atom 을 열어야 한다. 꼬리를 읽은 뒤 첫 메시지를 보고, 아니면 더 앞에서 다시 읽는다.
  - base 바로 앞에 고정 메시지가 있으면 request start 가 전체와 달라진다. 저장된 고정 메시지가 없어서 따로 보지 않는다(위 pinned 메시지).
- S3c1 의 hard cut 은 #51625 와 같은 절차다. 업그레이드 때 각 Keeper 의 `turn-records` 저장소를 비운다.
  - 비우지 않으면 옛 행은 decode 되지 않는다. `Turn_record.of_json` 은 모르는 키와 빠진 키를 거절한다.
  - 업그레이드 전 turn 의 요청 관찰(요청 크기, 창, 값)이 대시보드, TUI, GraphQL 에서 사라진다. autonomous turn 이력, context observation 의 지난 값, 지난 실행의 도구 결과 원문 조회(`server_keeper_tool_result.ml`)도 사라진다.
  - raw trace 도 지워진다. 보존 참조는 turn 기록에서 읽는다(`keeper_raw_trace_retention.ml:71-96`). 첫 새 turn 기록 뒤 `prune` 이 그 Keeper 의 raw trace 를 모두 지운다(`keeper_agent_run.ml:113-121`).
  - 남기려면 서버를 멈춘 뒤 `turn-records` 와 raw trace 폴더를 함께 저장소 밖으로 옮긴다. 하나만 옮기면 turn 과 raw trace 를 잇는 참조가 끊긴다.
  - 모든 lane 이 seed 를 잃는다. 재시작 뒤 첫 요청은 Librarian 지점이나 `Turn_start` 에서 시작한다.
- S3c1~S3e 의 판정은 같은 체크포인트에서 꼬리와 전체가 같은 위치, 이름, 자르기를 푸는 시험이다. 성능 판정은 S3f 에서 한다.
- S3f 판정: 메시지 4만 개 넘는 체크포인트에서 턴의 체크포인트 로드가 1초 아래다. S3 앞에서는 5.9~8.5초였다.
  - 1,101번 가운데 1,085번(98.5%)이 1초 아래다. 운영 서버의 `checkpoint_load` 로그 줄에서 `base` 와 `messages` 를 더한 수가 4만을 넘는 것만 셌다. 꼬리만 읽은 줄의 `messages` 는 해독한 수라서 둘을 더해야 전체 수가 된다. S3f 는 2026-12-23 14:30 에 켠 서버부터 들어 있다.

    | 언제(KST) | 읽은 횟수 | 중앙값 | p90 | 최대 | 1초 넘음 |
    |---|---:|---:|---:|---:|---:|
    | S3f 전, 2026-12-23 09:00~14:00 | 363 | 10.5초 | 29.2초 | 72.1초 | 363 |
    | S3f 뒤, 2026-12-24 01:00~14:22 | 1,101 | 0.08초 | 0.35초 | 4.72초 | 16 |

  - 1초를 넘긴 16번은 모두 08:59 뒤에 있다. 해독한 메시지는 79~1,755개이고, 같은 자리를 읽은 로드들의 중앙값은 62~141ms 다. 이 시간은 CPU 풀을 기다린 시간도 센다.
  - 승인 해결 턴과 직접 재개 턴은 지금도 전체를 읽는다. `checkpoint_load` 줄을 남기지 않아 이 표에 없다.
  - 줄 하나는 턴 하나가 아니라 읽기 하나다. 꼬리가 모자라 더 앞에서 다시 읽으면 줄이 또 남는다. S3f 뒤의 이 줄들에는 같은 대화를 5초 안에 더 앞부터 다시 읽은 것이 없었다.
  - S3f 뒤 숫자에는 그 사이 병합된 다른 PR 의 효과도 섞여 있다.

## 5. 하지 않는 것

- lineage 한도나 캐시 크기를 조정하지 않는다(3절).
- 읽기 풀 줄막힘(#52361)은 이 RFC 에 넣지 않는다. 지금은 CPU 경합이 모든 job 의 실행 시간을 부풀린다. S1 뒤 다시 잰 값으로 따로 정한다.
- 체크포인트를 자르거나 trace 를 돌리지 않는다. 전체 기록은 Librarian, purge, 재생이 읽는다.

## 6. 위험과 시험

| 위험 | 막는 방법 | 시험 |
|---|---|---|
| 디스크 head 가 증명 뒤에 바뀐다 | 디스크 head 와 증명의 content digest 를 맞춘다 | 낡은 증명이 typed error 를 낸다. 다른 쓰는 쪽 뒤의 Keeper 저장은 전체 계획으로 간다 |
| 현재 head 의 증명에 앞부분을 바꾼 값을 짝짓는다 | 계획기가 증명에 묶인 메시지와 같은 위치의 동일성을 확인한다 | 디스크 head 를 그대로 두고 마지막 닫힌 turn 보다 앞선 메시지를 교체한다. `plan_onto` 는 `Onto_rewrites_closed_turns` 를 내고, 전체 경로로 저장한 결과를 다시 읽으면 교체한 메시지가 남는다 |
| 증명이 이력을 붙잡는다 | 메시지를 약하게 든다. Keeper 마다 하나만 둔다 | full major GC 뒤 증명의 메시지가 비어 있다 |
| `plan_onto` 결과가 지금과 다르다 | — | 무작위 append·열린 turn 자르기·위치 p 편집·`close_open_turn` 에서 `plan_onto` 와 새 memo `plan_save` 의 content digest 가 같다. 결과를 `load` 하면 메시지가 같다 |
| head 가 쓰지 않은 객체를 가리킨다 | 잠금 아래 읽은 디스크 head 위에만 배치한다 | 새 head 가 가리키는 객체는 이번에 썼거나 디스크 head 가 이미 가리킨 것이다 |
| lineage 삭제 뒤 sweep 이 쓰는 중인 세션을 지운다 | 쓰기 고정을 자기 모듈로 옮긴다 | sweep 이 진행 중 저장 세션을 건너뛴다 |
| S2 꼬리가 전체의 끝과 다르다 | base 를 segment 객체에서 얻고 chain 을 맞춘다 | `load_tail` 결과가 `load` 결과의 끝과 같다. 손상된 꼬리 객체와 base·head 불일치는 error |
| S3 에서 꼬리와 전체의 결과가 다르다 | — | 같은 체크포인트에서 꼬리와 전체의 projection·forecast·validate 결과가 같다 |
| 꼬리에서 위치가 다른 메시지를 가리킨다 | 위치는 메시지 번호로 적고, 증인 digest 를 그 메시지와 맞춘다. 꼬리는 atom 을 여는 메시지에서 시작한다 | 같은 체크포인트·같은 위치에서 꼬리와 전체가 같은 메시지와 atom 을 푼다. base 앞 위치는 `Whole_history_required` 다. 첫 행이 Tool 이나 historical 행인 꼬리는 더 앞에서 다시 읽는다 |
| 용량 자르기가 꼬리와 전체에서 다른 범위를 연다 | 격자를 메시지 번호로 세고, base 를 lane 의 자르는 자리와 견주는 네 값 아래의 가장 큰 후보 이하에 둔다. turn boundary 를 모르면 전체를 읽는다 | 같은 체크포인트에서 꼬리와 전체의 용량 자르기가 같은 범위를 연다. seed 가 없고 전체의 자르는 자리 c 가 Librarian 끝 e 보다 앞서며 e 가 turn start 보다 앞선 경우를 넣는다 |
| compaction 생산자가 꼬리에서 보관하지 않은 atom 을 덮었다고 적는다 | 생산자는 `Full` 을 쓴다 | 꼬리를 든 턴의 overflow 가 전체를 읽고 coverage 를 쓴다. 전체 경로와 같은 coverage 가 나온다 |
| compaction anchor 이름이 꼬리에서 다른 atom 을 가리킨다 | 꼬리 첫 메시지에 turn ID 가 없으면 더 앞에서 다시 읽는다 | rollover 뒤 꼬리와 꼬리 첫 Keeper turn 을 가리키는 anchor 를 꼬리와 전체가 같은 atom 으로 푼다 |
| turn 기록 hard cut 이 raw trace 를 지운다 | 업그레이드 절차에 raw trace 를 옮기는 단계를 적는다 | 옛 창 필드를 가진 행은 decode 되지 않는다 |
