---
rfc: "chat-transcript-index-lives-beside-the-transcript"
title: "대화 기록의 색인은 기록 옆 파일에 두고, 붙이기는 새 줄만 읽는다"
status: Draft
created: 2026-12-07
updated: 2026-12-07
author: claude
supersedes: []
superseded_by: null
related: []
---

# RFC: 대화 기록의 색인은 기록 옆 파일에 두고, 붙이기는 새 줄만 읽는다

## 0. 요약

- 서버가 멈출 때 chat operation 을 돌리던 Keeper 의 정지가 3초 상한을 자주 넘기고, 10초 강제 종료(exit 124)에 걸린다(#49684).
- 원인은 Keeper 대화 기록에 한 줄을 붙일 때마다 파일 전체를 다시 파싱하는 데 있다. 행이 10,000개를 넘는 기록은 색인을 메모리에 남기지 않는다(#54390). 그래서 #51101 의 「새 줄만 읽기」가 그런 기록에서는 동작하지 않는다.
- 취소된 chat operation 하나가 멈추면서 기록에 두 번 이상 쓴다. 쓰기마다 기록 전체를 다시 파싱하고, 이 파싱은 Keeper 사이에서 차례로 돈다.
- 이 RFC 는 색인을 기록 옆 SQLite 파일에 둔다. 붙이기는 옆 파일이 기억하는 끝 뒤의 행만 읽는다. 메모리에는 색인을 남기지 않으므로 #54390 의 메모리 상한이 필요 없어진다.
- 옆 파일은 파생 상태다. 기록과 어긋나면 읽을 때 거절하고 1행부터 다시 만든다. 옆 파일이 없으면 처음부터 만들면 되므로 Fresh state 가 필요 없다.

## 1. 일어난 일

운영 서버 한 대의 시작 로그로 2026-11-23 부터 2026-12-07 까지 SIGTERM 종료를 셌다.

- 종료 88번:
  - 38번은 정상 완료로 끝났다.
  - 50번은 10초 감시에 걸려 exit 124 로 끝났다. 27번은 HOOKS 단계에서 Keeper owner 정지가 끝나기 전에 걸렸고, 23번은 owner 정지가 끝난 뒤 다음 단계에서 걸렸다.
  - owner 정지 완료 줄이 찍힌 61번 중 32번이 3초를 넘겼다. 가장 긴 것은 9.2초다.
- 진행 중인 턴을 멈춘 owner 하나의 정지 시간(`stop_s`, n=551):
  - 중앙값 1.18초, p90 5.87초, 최대 9.66초. 141개가 3초를 넘겼다.
  - lane 별 3초 넘김은 chat_operation 103개 중 74개, autonomous 448개 중 67개다.

Keeper 이름이 같이 남은 구조화 로그로 원인을 짚을 수 있는 종료 50번을 더 봤다.

- owner 정지가 3초를 넘긴 15번 중 14번은 마지막으로 멈춘 Keeper 가 chat_operation 이었다. 그 Keeper 는 settle 단계(`on_operation_execution_settled`)에 들어가 있었다.
- 10초 감시에 걸린 종료 20번에서, 그때까지 멈추지 못한 Keeper 는 34개다. 그중 33개는 대화 기록의 행이 10,000개를 넘는다.
- 행이 10,000개를 넘는 Keeper 의 chat_operation 정지는 n=59, 중앙값 5.07초, p90 7.44초다. 59개 중 49개가 3초를 넘겼다.
- 같은 Keeper 들의 autonomous 정지 중앙값은 1.07초(n=139)다. 행이 10,000개 아래인 Keeper 의 autonomous 정지 중앙값은 0.60초(n=131)다.
- 행 수는 2026-12-07 에 셌다. 측정 기간에는 지금보다 적었으므로 10,000개 기준의 구분은 근사다.

2026-12-07 기준으로 행이 10,000개를 넘는 기록은 10개다. 7개는 34,813~52,589행(45~64 MB)이고, 3개는 11,393~12,117행이다.

한 종료(2026-12-03)의 흐름은 이렇다.

- chat operation 여섯이 SIGTERM 뒤 +2~+3초에 settle 에 들어갔다.
- +4·+4·+5·+6·+8·+8초에 하나씩 끝났다.
- operation 둘을 묶은 Keeper 하나는 둘째 operation 의 settle 을 +6초에 시작했다.
- 여섯 모두 행이 10,000개를 넘는 기록을 가졌다. settle 이 약 1초 간격으로 하나씩 끝나는 모양은 같은 자원을 차례로 쓴다는 뜻이다.

## 2. 지금 동작

### 2.1 종료 길과 상한

1. SIGTERM 을 받으면 HOOKS 단계가 `cleanup_timeout_s`(3.0초, `lib/shutdown.ml:21`) 안에 `Shutdown_hooks.run_all` 을 부른다(`bin/main_eio.ml:746-751`).
2. Keeper owner 정지는 `Eio.Cancel.protect` 안에서 돈다(`lib/shutdown_hooks.ml:44`). 그래서 3초 상한이 정지를 끊지 못한다. 「HOOKS: timeout after 3.0s」 줄은 owner 정지가 끝난 뒤에 찍힌다.
3. 10초 감시(`force_timeout_s` 10.0, `lib/shutdown.ml:22`)가 그 전에 끝나지 않은 프로세스를 exit 124(`lib/shutdown.ml:117`)로 끝낸다(`bin/main_eio.ml:706`).

### 2.2 취소된 chat operation 이 기록에 쓰는 것

- 취소 갈래가 이미 돈 tool 행을 남긴다. `persist_ran_tool_calls` 를 protect 안에서 부른다(`lib/server/server_routes_http_keeper_stream.ml:2004`, `:2460`).
- settle hook 이 실패 행을 남긴다. 호출은 다음 순서로 이어진다.
  - `on_operation_execution_settled`(`:3498`)
  - `Keeper_chat_failure_projection.persist`(`:3519`, `lib/keeper/keeper_chat_failure_projection.ml:132-141`)
  - `append_settled_failure_once`(`lib/keeper/keeper_chat_store_message_append.ml:131`)
  - `append_lines_once_with_added_slots`(`lib/keeper/keeper_chat_store_append_once.ml:154-160`)
  - `update_indexed_transcript`
- operation 을 둘 묶은 batch 는 settle 쓰기도 둘이다.

### 2.3 색인과 그 상한

- #51101 이 기록 path 마다 색인과 끝 커서를 메모리에 남기게 했다. 다음 갱신은 끝 뒤의 행만 읽는다.
  - 갱신 함수는 `update_indexed_transcript` 다(`lib/keeper/keeper_chat_store_transcript_index.ml:146-179`).
  - 끝 뒤만 읽는 갈래는 `Read_after_cursor` 다(`lib/fs_compat/fs_compat_private_file_update.ml:160-178`).
- #54390 이 메모리 상한 셋을 더했다(`keeper_chat_store_transcript_index.ml:14-16`): 기록 하나 10,000행, 전체 64,000행, 색인 64개.
- 갱신이 끝날 때 접은 행이 10,000개를 넘으면 색인을 버린다(`:163-172`). 다음 갱신은 커서가 없어서 1행부터 읽는다(`:129`).
- 1행부터 읽으면 행마다 `Yojson.Safe.from_string` 으로 JSON 을 모두 푼다(`lib/keeper/keeper_chat_store_provenance_index.ml:46`, `:334-345`). 본문이 긴 행도 다 푼다.
- 갱신은 fiber 가 취소돼도 끝까지 간다(`keeper_chat_store_transcript_index.mli:46-47`).
- 갱신은 system-thread host 도메인 하나의 systhread 에서 돈다(`lib/fs_compat/systhread_host.ml:135-166`). 같은 도메인의 systhread 는 runtime lock 을 나눠 쓴다. 그래서 CPU 를 쓰는 파싱은 Keeper 가 달라도 차례로 돈다.

## 3. 평소 비용

`index_of_file` 의 1행부터 읽기와 같은 일을 하는 독립 프로그램으로 쟀다. 파일을 읽고, 줄로 나누고, 줄마다 `Yojson.Safe.from_string` 을 부른다. 노트북 한 대에서 쟀고, heap 이 작은 단독 프로세스다.

| 기록 | 1행부터 한 번 읽기 |
|---|---|
| 11,393행, 18 MB | 0.17초 |
| 34,813행, 45 MB | 0.48초 |
| 52,589행, 64 MB | 0.84초 |
| 34,813행 파일을 한 도메인의 thread 넷이 동시에 | 1.75초 |

- 행이 10,000개를 넘는 기록은 평소에도 붙이기 한 번에 0.2~0.8초를 쓴다.
- 운영 프로세스에서는 재지 않았다. 운영 프로세스는 heap 이 훨씬 커서 GC 비용이 더 붙을 수 있다.
- 종료 때는 이 비용이 Keeper 수와 쓰기 수만큼 차례로 쌓인다. 예를 들어 Keeper 여섯이 두 번씩 쓰면 0.5초 × 12 = 6초다.

## 4. 규칙

### 4.1 옆 파일이 담는 것

옆 파일은 지금 메모리 색인이 담는 것을 그대로 담는다. 본문은 담지 않는다.

- **끝 기록(한 행):**
  - 스키마 버전
  - 기록 파일의 device·inode
  - 읽은 끝의 byte offset(`end_offset`)과 그 앞의 줄 수(`row_count`)
  - 0 부터 `end_offset` 까지 바이트의 sha256
- **표 여섯 개.** 지금 `provenance_index`(`keeper_chat_store_provenance_index.ml:157-164`)의 Hashtbl 여섯과 key·값이 같다.

| 표 | key | 값 |
|---|---|---|
| `valid` | provenance(delivery_key, transcript_slot) | 행 하나(row_id, role) 또는 중복 |
| `poisoned_delivery_keys` | delivery_key | 거절 사유 |
| `tool_ordinals` | (delivery_key, ordinal) | 행 하나(slot, row_id) 또는 중복 |
| `executions` | execution_id | 주인 하나(delivery_key, ordinal) 또는 재사용 |
| `autonomous_inputs` | delivery_key | 입력 binding 없음 / binding 목록 / 충돌 |
| `user_rows` | row_id | 행(delivery, content sha256) / 거절 사유 / 중복 |

- 지금 메모리 색인은 행마다 offset 을 담지 않는다. 조회는 모두 key 로 묻는다(`find_indexed_provenance`, `find_indexed_settled_failure`, `find_indexed_user_row`). 그래서 옆 파일도 행 offset 을 담지 않는다.
- 접는 규칙은 하나만 둔다. 지금의 `add_provenance`·`add_user_line`·`register_execution_identity`·`register_autonomous_inputs` 를 표 접근(찾기·바꾸기) 위에서 동작하게 바꾼다. 같은 규칙이 SQLite 표 위에서 돈다.

### 4.2 언제 쓰는가

- 옆 파일은 기록의 path mutex 와 파일 잠금 안에서만 열고 쓴다. 기록에 붙이는 트랜잭션과 같은 자리다.
- 끝 기록은 잠금 안에서 읽는다.
  - 지금은 끝 커서를 잠금 밖에서 넘긴다(`keeper_chat_store_transcript_index.ml:177`). 메모리 상태는 프로세스 안의 mutex 가 지켜 주므로 문제가 없었다.
  - 옆 파일은 다른 프로세스도 열 수 있다. 그래서 `Fs_compat` 에 잠금 안에서 시작 offset 을 고르는 읽기 갈래를 더한다.
- 갱신 한 번은 다음 순서로 돈다.
  1. 끝 기록을 읽는다.
  2. 기록과 대조한다(4.3).
  3. 끝 뒤의 행을 읽는다.
  4. 그 행들을 표에 접고, 끝 기록을 새 끝으로 옮긴다. 이 둘은 SQLite 트랜잭션 하나로 커밋한다.
  5. `decide` 가 표에 묻는다.
  6. `decide` 가 고른 행을 기록에 durable 하게 붙인다.
- 붙인 행은 다음 갱신의 3번이 읽는다. 지금 계약과 같다(`keeper_chat_store_transcript_index.mli:41-42`).
- 그래서 옆 파일은 늘 기록의 앞부분을 말한다.
  - 4번 뒤에 멈추면 붙이기 전의 끝과 같다.
  - 6번 뒤에 멈추면 붙인 행만큼 뒤처진다. 다음 갱신이 그 행만 접는다.
  - 기록보다 앞서지 않는다. 잠금 안에서 기록에서 읽은 행, 곧 이미 durable 하게 붙은 행만 접는다.
- 옆 파일은 파생 상태다. 마지막 SQLite 커밋을 잃으면 뒤처질 뿐이다. SQLite 트랜잭션은 표와 끝 기록을 같이 남기거나 같이 잃는다.

### 4.3 기록과 어긋나면

원칙은 쓸 때 검증하고 읽을 때 거절하는 것이다. 옆 파일을 고쳐 쓰지 않는다.

- **쓸 때 검증한다.** 표에 접는 행은 지금처럼 `provenance_of_line` 을 통과한 행뿐이다. 표에 넣는 값은 그 결과 타입 그대로다.
- **읽을 때 대조한다.** 하나라도 어긋나면 옆 파일을 거절한다.
  - 옆 파일을 열 수 없다. 또는 스키마 버전이 다르거나 끝 기록이 없다.
  - device·inode 가 다르다.
  - `end_offset` 이 기록 길이보다 크다. 또는 `end_offset` 에서 행이 시작하지 않는다.
  - 0 부터 `end_offset` 까지 바이트의 sha256 이 끝 기록과 다르다.
- **해시는 프로세스가 아직 보지 않은 바이트만 계산한다.** path 마다 sha256 진행 상태(위치와 context)를 메모리에 둔다. 이 상태는 색인이 아니고 크기가 일정하다.
  - 프로세스가 뜬 뒤 첫 갱신은 0 부터 끝까지 해시한다. 45 MB 는 0.19초, 64 MB 는 0.38초가 걸렸다(독립 프로그램으로 잼).
  - 그 뒤에는 새로 접는 행만 더한다.
  - 다른 프로세스가 끝을 옮겼으면 그 사이 바이트만 더해 대조한다.
- **거절하면 옆 파일을 지운다.** 같은 트랜잭션에서 1행부터 다시 만든다. 이유를 로그 한 줄로 남긴다.
- **끝 뒤를 이어 접는 것은 거절이 아니고 평소 동작이다.** 옆 파일은 「끝까지의 행을 접은 결과」로 정의된다. 기록은 덧붙이기만 하므로, 끝 뒤 행을 접는 것은 정의 그대로다. 앞부분이 달라졌다는 증거가 위 조건에 하나라도 있으면 이어 접지 않는다.
- **끝 뒤에서 읽을 수 없는 행을 만나면** 지금처럼 아무것도 접지 않고 그 갱신을 거절한다(`keeper_chat_store_provenance_index.ml:332-333`). 그리고 옆 파일을 버린다. 다음 갱신은 1행부터 읽는다. `test_a_refused_delivery_is_asked_of_the_whole_file_again`(`test/test_keeper_chat_store_transcript_index.ml:481`)이 지키는 지금 동작과 같다.
- **지금 약속을 지킨다.** 서버가 멈춘 동안 누가 기록 앞부분을 손으로 고쳐도, 다음 프로세스의 첫 해시 대조가 알아챈다. 지금 문서(`keeper_chat_store_transcript_index.mli:22-31`)는 그런 수정이 재시작 뒤 다시 읽힌다고 약속한다. 옆 파일이 재시작을 넘어 남아도 그 약속은 그대로다.
- **하나는 나아진다.** 다른 길로 지운 기록 자리에 같은 inode 로 새 파일이 생겨도 sha256 이 달라 거절된다. 지금은 purge 만이 두 파일을 가른다(`test/test_keeper_chat_store_transcript_index.ml:362` 의 주석).
- **지우기:** `purge_indexed_transcript`(`keeper_chat_store_transcript_index.ml:181`)가 기록과 같이 옆 파일도 지우고, 그 path 의 sha256 진행 상태도 버린다. 기록을 지우는 길은 이것 하나다(`Keeper_chat_store.purge_transcript` 를 `rg` 로 확인).

### 4.4 메모리 상한(#54390)과의 관계

- #54390 의 상한 셋과 LRU 는 메모리에 남는 색인의 크기를 묶으려고 있다.
- 옆 파일로 옮기면 갱신과 갱신 사이에 메모리에 남는 색인이 없다. 갱신 하나가 쓰는 메모리는 끝 뒤 행과 조회 결과뿐이다.
- 그래서 다음을 지운다:
  - `folded`, LRU, 상한 셋
  - `with_index_cache_limits`, `retained_index_count`
  - 이것들만 쓰던 시험 부분(`test/test_stack_e_cross_runtime_circulation.ml:449-468`)
- path 마다 차례를 지키는 `entry.mutex` 는 남긴다. sha256 진행 상태도 path 마다 하나씩 남는다.
- #54390 이 함께 넣은 기록 읽기 캐시(`Keeper_chat_store_transcript_rows`)는 이 RFC 범위 밖이다.

## 5. 왜 이 방법인가

| 방법 | 장점 | 단점 |
|---|---|---|
| 상한을 올려 큰 기록의 색인도 메모리에 둔다 | 코드가 가장 적게 바뀐다 | 메모리가 기록 길이만큼 자란다. 기록은 줄지 않는다. 사용자 결정으로 고르지 않았다 |
| 기록 파일을 나누거나 보관한다 | 파일이 작게 유지된다 | 기록 화면의 페이지 읽기와 다시 불러오기에 얽힌다. 고르지 않았다 |
| 옆 파일을 덧붙이기 JSONL 로 둔다 | 기록과 같은 저장 방식이다 | 갱신마다 옆 파일 전체를 다시 접어야 한다. 본문이 없어 바이트는 작지만 여전히 기록 길이에 비례한다(재지 않음). 메모리에 들고 있으면 첫 방법과 같다 |
| 옆 파일을 SQLite 로 둔다(이 RFC) | key 로 묻는다. 갱신 비용이 끝 뒤 행 수와 조회 수에 비례한다. 메모리가 기록 길이와 무관하다 | 파일이 하나 더 생긴다(-wal·-shm 포함). 배포 뒤 처음 만들 때 한 번은 전체를 읽는다. SQLite 쓰기 비용은 재지 않았다 |

Keeper 마다 SQLite WAL 저장소를 두는 방식은 이미 쓰고 있다(`Keeper_canonical_turn_store`).

## 6. hard cut 판단

Fresh state 는 필요 없다. changelog 에 `Fresh state required` 를 두지 않는다. 근거는 다음과 같다.

- 기록 파일의 형식과 행은 그대로다. 옆 파일만 새로 생기는 파생 상태다.
- 옆 파일이 없으면 첫 갱신이 1행부터 만든다. 지금 메모리 색인이 비었을 때 하는 일과 같다. 옛 형식을 읽는 reader·converter·migration 이 없다.
- 스키마 버전이 다른 옆 파일은 거절하고 다시 만든다. 옛 버전을 읽는 코드를 두지 않는다.
- 새 빌드에서 옛 빌드로 갔다가 새 빌드로 돌아오는 경우도 괜찮다.
  - 옛 빌드는 옆 파일을 모르고 기록에 덧붙이기만 한다.
  - 새 빌드가 다시 뜨면 옆 파일은 뒤처져 있다. 해시 대조를 통과하고 끝 뒤 행만 접는다.
- 비용은 배포 뒤 기록마다 첫 갱신 한 번이다. 그때 전체를 읽는다(0.17~0.84초 + SQLite 쓰기, 쓰기는 재지 않음). 그 첫 갱신이 종료 중에 오면 그 종료는 지금처럼 느릴 수 있다(D3).

## 7. 정할 것

- **D1. 저장 형식.**
  - (가) SQLite
  - (나) 덧붙이기 JSONL
  - (가)를 권한다. 이유는 §5 의 표에 있다.
  - 정함(운영자, 12-08): (가).
- **D2. 자리와 이름.**
  - (가) 새 폴더 `keeper_chat_index/<keeper>.sqlite3`
  - (나) `keeper_chat/` 안
  - `keeper_chat/` 는 blob 범위가 `tree` 로 훑는다(`lib/server/server_tool_blob_scope.ml:87`). 새 폴더는 blob 참조가 없는 자리(`no_reference`)로 등록하면 된다.
  - (가)를 권한다.
  - 정함(운영자, 12-08): (가).
- **D3. 처음 만들기와 첫 해시 대조를 언제 하나.**
  - (가) 그 기록의 첫 갱신 때
  - (나) 부팅 준비 단계
  - (가)는 길이 하나라 단순하다. 대신 첫 갱신이 종료 중이면 그 비용을 종료가 낸다.
  - (가)를 권하고, 운영 측정(§9 O1)에서 다시 본다.
  - 정함(운영자, 12-08): (가).
- **D4. SQLite 연결.**
  - (가) 갱신마다 열고 닫는다.
  - (나) path 마다 열어 둔다.
  - (가)를 권한다. 벤치(§9 B1)에서 여는 비용이 보이면 (나)로 바꾼다.
  - 정함(운영자, 12-08): (가).

## 8. 단계 계획

1. **`Fs_compat` 에 읽기 갈래를 더한다.** 잠금 안에서 시작 offset 을 고르고, 해시 대조용으로 앞 바이트도 읽을 수 있게 한다.
   - 확인: 다른 holder 가 잠금 사이에 끝을 옮겨도 행을 두 번 접지 않는 시험.
2. **옆 파일 저장소 모듈을 만든다(SQLite).** 끝 기록, 표 여섯, 접는 규칙 하나를 담는다.
   - 확인: 시험 T1.
3. **`update_indexed_transcript` 가 옆 파일을 쓰게 바꾼다.**
   - 메모리 색인·LRU·상한을 지운다.
   - `purge_indexed_transcript` 가 옆 파일도 지운다.
   - blob 범위에 새 폴더를 등록한다.
   - `decide` 를 부르는 다섯 곳은 그대로 둔다: `keeper_chat_store_append_primitives.ml:12`, `keeper_chat_store_message_append.ml:221`·`:312`·`:331`, `keeper_chat_store_append_once.ml:160`.
   - 확인: `test_keeper_chat_store_transcript_index` 의 기존 시험이 바뀌지 않고 통과한다. 지금 불변식(다른 writer 의 행, 바뀐 inode, 짧아진 파일, purge, 끝을 가로지른 다시 쓰기, 읽을 수 없는 행)이 그 시험에 있다. 새 시험 T2~T6 도 통과한다.
4. **잰다.**
   - 확인: 벤치 B1.
5. **배포 뒤 14일을 같은 방법으로 다시 잰다.**
   - 확인: 운영 목표 O1.

1·2·3 은 stack 으로 연다.

## 9. 시험 계획

- **T1. 같은 답.** 무작위 행 묶음을 접은 뒤, 모든 조회가 메모리 Hashtbl 위의 같은 접기와 같은 답을 내는지 본다. 묶음에는 중복 provenance, 거절된 delivery key, user 행, tool ordinal, execution 재사용, autonomous binding 을 섞는다.
- **T2. 새 줄만 읽는다.**
  - 옆 파일을 만든 뒤, 1행을 같은 길이의 읽을 수 없는 바이트로 바꾼다.
  - 같은 프로세스의 다음 붙이기가 성공한다.
  - 지금 코드는 상한을 넘긴 기록에서 이 붙이기를 「provenance decode failed at line 1」로 거절한다.
- **T3. 거절하고 다시 만든다.** 아래 경우마다 1행부터 다시 만들고, 답이 전체 읽기와 같은지 본다.
  - inode 가 바뀐 경우
  - 파일이 짧아진 경우
  - 끝에서 행이 시작하지 않는 경우
  - 앞부분 sha256 이 다른 경우
  - 스키마 버전이 다른 경우
  - 열 수 없는 옆 파일인 경우
  - 해시 대조 함수는 따로 단위 시험한다. 「새 프로세스의 첫 대조가 손으로 고친 앞부분을 거절한다」가 대상이다.
- **T4. 뒤처진 옆 파일.**
  - 옆 파일을 거치지 않고 기록에 행을 붙인다. 옛 빌드나 다른 writer 를 흉내 낸다.
  - 다음 갱신이 그 행을 접는다.
  - 같은 delivery 의 붙이기는 `Already_present` 로 답한다.
- **T5. purge 가 옆 파일도 지운다.**
- **T6. 종료가 기록 길이에 매이지 않는다.**
  - Keeper 일곱이 chat operation 을 돌린다. 각 Keeper 의 기록은 12,000행이고 옆 파일이 있다.
  - 각 기록의 1행을 T2 처럼 바꿔 둔다.
  - `begin_stopping_all` 을 부른다.
  - 모든 owner 가 멈추고, 취소된 operation 마다 tool 행과 settled failure 행이 남아야 한다. 1행을 다시 읽었다면 쓰기가 거절되고 「chat operation projection pending」 이 남는다.
  - 시간 단언은 CI 에 두지 않는다. 러너마다 속도가 다르기 때문이다. 시간은 B1 과 O1 로 본다.
- **B1. 벤치.**
  - 52,589행·64 MB 합성 기록에 붙이기 한 번을 잰다. 지금 코드와 바꾼 뒤를 비교한다.
  - 바꾼 뒤에는 1,000행 기록과 같은 자릿수여야 한다.
  - 첫 만들기 비용과 프로세스 첫 해시 대조 비용도 따로 적는다.
- **O1. 운영 목표.** 배포 뒤 14일을 §1 과 같은 방법으로 잰다.
  - 행이 10,000개를 넘는 Keeper 의 chat_operation 정지 중앙값이 5.07초에서 3초 아래로 내려간다.
  - 10초 감시에 걸린 종료에서, 기록 색인 쓰기에 멈춰 있던 Keeper 가 0 이다.

## 10. 범위 밖

- **ACP 프로세스 회수 기다림.**
  - `Acp.close` 가 protect 안에서 자식 프로세스 회수를 최대 6초 기다린다. 값은 `default_reap_grace_seconds` 5.0 + 1.0 이다(`lib/runtime/runtime_acp_client.ml:87`, `:2917`, `:3738`).
  - 한 종료(2026-12-06)에서 ACP 턴 일곱에 +1초에 취소가 닿았고, claim 은 +3~+6초에 풀렸다.
  - ACP autonomous 정지: n=54, 중앙값 1.98초, p90 6.59초, 14개가 3초를 넘겼다.
  - 로그 시각이 1초 단위라 원인 확신은 중간이다.
- **다른 런타임.** Codex autonomous 정지는 61개 중 11개, Claude Code 는 16개 중 2개가 3초를 넘겼다. 원인은 조사하지 않았다.
- **owner 정지 뒤 exit 124.** owner 정지가 끝난 뒤 다음 단계에서 exit 124 로 끝난 종료 23번은 #40920 이 다룬다.
- **HOOKS 3초 상한.** protect 된 owner 정지를 끊지 못하는 것은 설계대로다. 바꾸지 않는다.
- **settle 의 나머지 비용.** operation 저장소 쓰기와 journal 다시 읽기는 따로 재지 않았다. O1 에서 남는 숫자로 본다.
- **재지 않은 것.** 부팅 때의 기록 읽기와 기록 화면 읽기 캐시는 재지 않았다.

## 11. 하지 않는 것

- 종료 상한·timeout·메모리 상한을 올리지 않는다.
- 기록 행의 형식을 바꾸지 않는다.
- 어긋난 옆 파일을 고쳐 쓰지 않는다. 거절하고 1행부터 다시 만든다.
- 메모리 색인과 옆 파일을 같이 두지 않는다. 파생 상태는 하나만 둔다.
