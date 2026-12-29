---
rfc: "a-board-ledger-snapshot-holds-pieces-so-an-append-copies-one-line"
title: "원장 snapshot 은 조각으로 들고, 줄을 붙일 때 그 줄만 새로 잡는다"
status: Draft
created: 2026-12-07
updated: 2026-12-29
author: claude
supersedes: []
superseded_by: null
related: ["main-domain-scheduler-latency"]
---

# RFC: 원장 snapshot 은 조각으로 들고, 줄을 붙일 때 그 줄만 새로 잡는다

## 0. 요약

- Board 댓글 하나를 쓰면 디스크에는 그 줄만 붙는다. 메모리에서는 원장 전체를 새 문자열로 복사한다.
- 댓글 원장은 지금 122 MB 다. 댓글마다 122 MB 를 새로 잡고, 그 할당이 major GC 일을 늘려 메인 도메인을 멈춘다(#51573).
- 이 RFC 는 `Fs_compat.private_jsonl_snapshot` 이 파일 내용을 조각 목록으로 들게 바꾼다. 줄을 붙이면 조각이 하나 늘 뿐, 앞 조각은 복사하지 않는다.
- guard 의 뜻은 그대로다. 파일의 바이트 전체가 snapshot 과 같아야 쓴다. 비교 함수가 조각을 따라 비교할 뿐이다.
- 글·댓글 원장은 2026-12-29 부터 바이트를 들지 않고 파일 버전으로 비교한다(§3.5). 조각과 바이트 비교는 투표·하위 보드·리액션·삭제 결정 원장에 남는다.
- 디스크 형식은 바뀌지 않는다. Fresh state 가 필요 없다.

## 1. 문제

### 1.1 일어난 일

- #51573 본문의 운영 추적: 댓글 도구 fiber 가 메인 도메인에서 한 번에 725.5 ms 를 돌았고, 그중 GC 가 181.7 ms 였다. 그동안 HTTP 응답과 다른 Keeper 턴이 못 돌았다.
- 댓글 원장은 11-12 에 68.4 MB·38,327행이었다. 12-07 에는 121,980,770 B·63,785행이다. 글 원장은 41,290,222 B·13,218행이다.
- 댓글 쓰기는 하루 800~1,300번이다(#51573 12-07 댓글). 원장은 계속 커지고, 댓글 하나의 비용도 같이 커진다.

### 1.2 지금 동작

1. 디스크 쓰기는 이미 덧붙이기다. `lib/board/board_comments_source.ml:691` 이 `append_private_jsonl_durable_locked_at_snapshot_result` 에 붙일 줄(`suffix`)만 넘긴다. `lib/fs_compat/fs_compat_private_jsonl_write.ml:835` 의 `append_fd_durable` 이 그 줄만 쓴다.
2. 다음 쓰기의 guard 는 「파일 바이트 전체 = snapshot 의 `bytes`」를 본다(`fs_compat_private_jsonl_write.ml:821`, `:213` 의 `private_jsonl_verify_exact_bytes`). 그래서 쓰기 뒤 snapshot 도 파일 전체를 들어야 한다.
3. 그 snapshot 을 `before_bytes ^ suffix` 로 만든다(`board_comments_source.ml:684`). 원장 전체 복사본이 부른 fiber 의 도메인, 곧 메인 도메인에서 새로 잡힌다.
4. 같은 꼴이 네 곳에 있다.
   - 댓글: `board_comments_source.ml:684`
   - 글: `board_posts_source.ml:452` (`append`, 글 만들기와 투표가 부른다), `:491` (하위 보드 정책과 같이 확인하는 글 만들기)
   - 투표: `board_votes_source.ml:312`
   - 하위 보드: `board_sub_boards_source.ml:282`
5. guard 의 바이트 비교 자체는 host 도메인(`Systhread_host`)에서 돈다. 댓글이면 댓글 원장 전체와, 부모 글 guard 로 글 원장 전체를 읽어 비교한다(`board_comments_source.ml:696-700`). 할당은 없다.
6. #51573 11-13 추가분이 짚은 글 원장 전체 해석(`Board_posts_rows.latest`)은 지금 main 에서 일어나지 않는다. `Snapshot_bytes_cache` 가 해석 결과를 snapshot 문자열의 물리 동일성(`==`)으로 붙들고 있다(`board_posts_rows.ml:185`).

## 2. 측정

합성 프로그램으로 쟀다. 운영 서버 프로파일이 아니다.

- 장비와 런타임: Apple M3 Max, OCaml 5.5.2 native.
- GC 설정: 서버 부팅 값과 같다. `space_overhead=100`, minor heap 4M words.
- 데이터: 크기와 행 수가 운영과 같은 합성 JSONL 이다. 댓글 121,980,770 B·63,785행, 글 41,290,222 B·13,218행. 붙이는 줄은 1,912 B 다.
- 살아 있는 힙: 작은 블록 4천만 개(약 1 GB)를 들고 잰다.
- 요청 같은 일: 메인 도메인에서 작은 할당 2백만 번이다. 이 구간의 minor GC 가 앞선 할당이 진 major GC 일을 치른다.
- 30번 돌려 median 과 p90 을 적는다. 「지금 코드」와 「조각」 줄은 붙이기와 요청 같은 일을 같이 잰다. 「다른 도메인」 줄은 메인 도메인의 요청 같은 일만 잰다.

| 방식 | 메인 도메인 한 번 (median / p90) | 댓글 하나에 major 할당 |
|---|---|---|
| 기준: 붙이기 없음 | 3.2 / 3.4 ms | 0.1 MB |
| 지금 코드: 메인에서 `before_bytes ^ suffix` | 60.9 / 137.5 ms | 122.1 MB |
| 같은 `^` 를 다른 도메인에서 | 48.6 / 167.3 ms | 메인 0.1 MB (다른 도메인 122.1 MB) |
| 조각: 줄을 조각 하나로 덧붙임 | 3.2 / 4.6 ms | 0.1 MB |

- 살아 있는 힙이 없을 때 지금 코드는 5.9 / 16.8 ms 였다. 살아 있는 힙이 클수록 같은 할당이 더 비싸다. 운영 서버의 힙은 1 GB 보다 크다.
- host 도메인의 전체 비교(64 KiB 씩 읽고 8 바이트씩 비교, 파일 캐시가 데워진 상태, 10번 median): 댓글 원장 72.7 ms, 글 원장 15.3 ms.

### 2.1 다른 도메인으로 옮기는 것은 고침이 아니다

- 표의 셋째 줄이 근거다. 메인 도메인은 할당하지 않았는데도 median 48.6 ms, p90 167.3 ms 를 썼다.
- OCaml 5 에서 major heap 은 모든 도메인이 같이 쓴다. major GC 의 mark·sweep 일도 도메인마다 나눠서 한다. 어느 도메인이 122 MB 를 잡든 다음 major 주기가 당겨지고, 그 일을 메인 도메인도 진다.
- 그래서 할당을 다른 도메인으로 옮기지 않고, 할당 자체를 없앤다.

## 3. 결정

### 3.1 조각 목록

`Fs_compat` 에 파일 내용을 조각으로 드는 모듈을 둔다.

```ocaml
module Private_jsonl_content : sig
  type t
  (** 파일 바이트 [0, length) 를 순서대로 놓인 조각으로 든다.
      한 조각을 다른 조각으로 복사하지 않는다. *)

  val of_read : string -> t
  (** 읽기 결과 하나를 조각 하나로 감싼다. 복사하지 않는다. *)

  val append : t -> string -> t
  (** 조각 하나를 뒤에 붙인다. 앞 조각은 물리적으로 같은 값으로 남는다. *)

  val length : t -> int

  val equal : t -> t -> bool
  (** 바이트가 같으면 참이다. 조각을 어디서 나눴는지는 보지 않는다.
      물리적으로 같은 값이면 바로 참이다. *)

  val fold_pieces : t -> init:'a -> f:('a -> offset:int -> string -> 'a) -> 'a
  (** 조각을 파일 순서로 돈다. [offset] 은 그 조각이 파일에서 시작하는 자리다. *)

  val blit : t -> src_offset:int -> Bytes.t -> dst_offset:int -> len:int -> unit
  (** 파일 자리 [src_offset] 부터 [len] 바이트를 옮긴다. 조각 경계를 넘어도 된다. *)
end
```

- 안에서는 조각을 시작 자리로 찾는 균형 트리로 든다. `append` 는 O(log 조각 수), `blit` 의 조각 찾기도 O(log 조각 수) 다.
- 전체를 문자열 하나로 만드는 함수는 두지 않는다. 쓰기 길에서 원장 전체를 다시 복사하는 코드를 쓸 수 없게 하려는 것이다.
- 조각은 다시 읽기나 rewrite 뒤에는 하나로 돌아간다. 그 사이에 붙인 줄 수만큼 늘어난다. 조각 하나는 붙인 줄 그 자체이고, 지금도 그 줄은 큰 문자열 안에 들어 있다. 그래서 상한을 두지 않는다.

### 3.2 읽기 결과와 fence 를 나눈다

```ocaml
type private_jsonl_read =
  { bytes : string                       (* 읽기가 돌려준 바이트 *)
  ; cursor : Private_jsonl_cursor.t
  }

type private_jsonl_snapshot =
  { content : Private_jsonl_content.t     (* 파일이 이래야 쓴다 *)
  ; cursor : Private_jsonl_cursor.t
  }

val snapshot_of_read : private_jsonl_read -> private_jsonl_snapshot
(** 조각 하나짜리 snapshot. 복사하지 않는다. *)
```

- 읽기 함수는 `private_jsonl_read` 를 돌려준다. 읽기만 하는 모듈은 지금처럼 `bytes` 문자열을 해석한다.
- `~expected` 를 받는 함수(at-snapshot append·rewrite·purge, snapshot guard)는 `private_jsonl_snapshot` 을 받는다.
- 필드 이름이 `bytes` 에서 `content` 로 바뀌고 타입도 바뀐다. 빠진 호출처는 컴파일러가 모두 찾는다. 문자열 `^` 는 `content` 에 쓸 수 없다. 그래서 네 곳의 이어 붙이기가 같이 사라진다.

### 3.3 비교 함수

- `private_jsonl_verify_exact_bytes` 는 `expected_bytes : string` 대신 `Private_jsonl_content.t` 를 받는다.
- 길이가 다르면 거짓이다. 같으면 파일을 64 KiB 씩 읽고, 읽은 구간을 그 구간이 걸친 조각들과 8 바이트씩 비교한다. 지금과 같은 비교를 조각을 따라 할 뿐이다.
- guard 의 뜻은 그대로다. 「cursor(장치·inode·끝 자리)가 같고, 파일의 바이트 전체가 snapshot 과 같다」. 같은 inode 에서 같은 길이로 제자리 고친 것도 지금처럼 `Transaction_content_changed` 로 거절한다(`fs_compat_private_jsonl_write.ml:242-245` 의 약속).

### 3.4 Board

- 쓰기 뒤 observation 은 `{ content = Private_jsonl_content.append before.content suffix; cursor }` 다. 메인 도메인의 일은 줄 하나만큼이다.
- 알 수 없는 쓰기를 기록하는 필드 여섯(글·댓글·삭제의 `intended_bytes`, `policy_intended_bytes`, `reaction_intended_bytes`, `vote_intended_bytes`)도 `Private_jsonl_content.t` 가 된다. 붙이기에서는 이 필드도 지금 전체 복사본을 든다.
- 바이트 키 캐시(`Board_posts_rows.Snapshot_bytes_cache`, `board_comments_source.ml` 의 `comments_cache`)는 `Private_jsonl_content.t` 값의 물리 동일성을 키로 쓴다. 해시는 길이다. 붙이기 뒤 `register_append` 가 새 content 를 키로 색인을 이어 둔다. 줄이 canonical 인지는 그 줄(`suffix`)에서 본다.
- 색인을 처음 만들 때는 `fold_pieces` 로 조각마다 줄을 돈다. Board 가 받는 조각은 줄 경계에서 끝난다. 읽기는 끝이 덜 쓰인 파일을 거절하고, append 는 `\n` 으로 끝나지 않는 줄을 거절하기 때문이다. 조각 경계를 넘는 줄이 오면 그 줄만 이어 붙여 읽는다.
- rewrite 때 줄 재사용(`render_snapshot`, `render_comments_snapshot`)은 `Bytes.blit_string base_bytes` 대신 `Private_jsonl_content.blit base` 를 쓴다. 결과 바이트는 같다.
- rewrite 와 settle 의 「snapshot 이 그대로인가」 검사는 `String.equal` 대신 `Private_jsonl_content.equal` 을 쓴다.

### 3.5 글과 댓글은 파일 버전으로 본다 (2026-12-29)

- 글 원장은 74 MB, 댓글 원장은 190 MB 다. 서버는 비교하려고 두 원장의 바이트를 늘 메모리에 들고, 댓글 하나를 쓸 때마다 두 파일을 처음부터 끝까지 다시 읽었다.
- 두 원장의 observation 은 `Private_jsonl_version.t` 를 든다. 장치·inode·크기·수정 시각(mtime)이다. 쓰기와 guard 는 파일을 잠그고 `fstat` 한 번으로 비교한다.
- rewrite 는 바뀐 줄만 미리 인코딩한다. 안 바뀐 줄은 잠근 채 파일을 읽어 그 자리에서 옮긴다. 결과 바이트는 전과 같다.
- 쓰기 뒤에는 그 쓰기가 남긴 파일의 버전을 다음 비교에 쓴다. 버전의 크기는 `fstat` 의 값이 아니라 그 쓰기가 만든 크기다. 잠금을 거치지 않는 프로그램이 그 사이에 줄을 붙이면 다음 쓰기가 거절하고, Board 는 파일을 다시 읽는다.
- 붙이기가 실패해 원래 길이로 되돌리면 수정 시각이 바뀐다. Board 는 그 observation 을 버리고 다음 호출에서 파일을 다시 읽는다.
- 변경 시각(ctime)은 보지 않는다. 파일을 옮겼다가 되돌리면 ctime 은 바뀌지만 파일은 같다.
- 같은 길이의 제자리 고침은 수정 시각이 달라져 `Transaction_content_changed` 로 거절한다. 다른 파일로 바꿔치기하면 inode 가 달라져 `Cursor_mismatch` 로 거절한다.
- **놓치는 경우:** 같은 inode 에서 길이를 그대로 두고 고친 뒤 수정 시각까지 되돌린 경우와, 바로 앞 쓰기와 같은 시각 눈금 안에서 그렇게 고친 경우다. masc 의 쓰기는 모두 파일 잠금을 거치고 길이나 inode 를 바꾸므로 여기에 들지 않는다.
- 투표·하위 보드·리액션·삭제 결정 원장은 들고 있는 바이트를 실제로 해석한다. 그래서 바꾸지 않는다.

## 4. 대안

- **할당을 다른 도메인으로 옮긴다.** §2.1 의 측정대로 메인 도메인이 풀리지 않는다. 고르지 않는다.
- **B. 크기·inode·끝부분 digest 로 fence 한다.** 메모리에 원장을 들 필요가 없어진다. 그러나 끝부분만 보면, 같은 inode 에서 같은 길이로 앞부분을 제자리에서 고친 것을 놓친다. 지금 guard 가 막는 바로 그 경우다. 전체 digest 로 바꾸면 그 성질은 남는다. 대신 host 쪽은 여전히 O(n) 으로 읽는다. 고르지 않는다. §3.5 는 끝부분 대신 수정 시각을 보아 제자리 고침을 잡는다.
- **`private_jsonl_snapshot` 하나가 조각을 들고, 읽기만 하는 모듈은 전체를 문자열로 바꿔 쓴다.** 그 변환 함수가 있으면 조각이 여럿일 때 복사한다. Board 쓰기 길에서 그 함수를 부르면 지금 문제가 소리 없이 돌아온다. 그래서 §3.2 처럼 읽기 결과와 fence 를 타입으로 나눈다.
- **cap·cooldown·묶어 쓰기.** 댓글 하나의 비용이 원장 크기에 비례하는 것은 그대로다. 고르지 않는다.

## 5. 바뀌는 곳

`private_jsonl_snapshot` 이나 `snapshot.bytes` 를 쓰는 파일을 `rg` 로 셌다. lib 32개, test 11개다. 필드 이름이 바뀌므로 이 목록에서 빠진 곳은 컴파일러가 찾는다.

- **Fs_compat (9):** `fs_compat.mli`, `fs_compat_private_jsonl_transaction.ml/.mli`, `fs_compat_private_jsonl_write.ml/.mli`, `fs_compat_private_jsonl_guard.ml/.mli`, `fs_compat_owned_private_jsonl.ml/.mli`
- **Board (15):** `board_types.ml/.mli`, `board_comments_source.ml/.mli`, `board_posts_source.ml`, `board_posts_rows.ml/.mli`, `board_votes_source.ml`, `board_sub_boards_source.ml`, `board_reactions_source.ml`, `board_deletion_source.ml`, `board_deletion.ml`, `board_policy_admission.ml`, `board_target_admission.ml`, `board_write_target.ml`
- **Board 밖 모듈 (8):** `artifact_draft_store.ml`, `auth/authz_jsonl_file.ml`, `candle_store/candle_ledger.ml`, `keeper/keeper_approval_queue_load.ml`, `keeper/keeper_board_attention_candidate.ml`, `keeper/keeper_board_attention_partition.ml`, `published_artifact_check_store.ml`, `server/server_keeper_conversation.ml`. 타입 이름이 `private_jsonl_read` 로 바뀐다. `artifact_draft_store.ml` 은 at-snapshot append 에 `snapshot_of_read` 를 넘긴다.
- **시험 (11):** `owned_private_jsonl_cases.ml`, `test_fs_compat_durable_append.ml`, `test_fs_compat_missing_binding.ml`, `test_fs_compat_snapshot_guard.ml`, `test_board_cleanup_admission.ml`, `test_board_dispatch.ml`, `test_board_posts_source_authority.ml`, `test_board_reactions_source.ml`, `test_board_target_admission.ml`, `test_dashboard_execute_output.ml`, `test_server_runtime_startup_maintenance.ml`
- **Board 안에서 뜻이 바뀌는 곳:** 바이트 키 캐시 둘, rewrite 때 줄 재사용 둘(`render_snapshot`, `render_comments_snapshot`), `*_intended_bytes` 필드 여섯, 붙이기 네 곳.

## 6. 단계

네 곳(댓글·글·투표·하위 보드)을 한 층에서 같이 옮긴다. 공유 타입을 먼저 바꾸면 컴파일러가 네 곳을 모두 막으므로, 일부만 고친 상태가 main 에 들어가지 않는다.

1. **층 1 — `Private_jsonl_content`.** 모듈과 그 시험(§7 의 T1)만 넣는다. 아직 쓰는 곳이 없다. → 확인: 그 시험 suite 와 PR `type-check`.
2. **층 2 — 공유 타입을 바꾸고 호출처를 옮긴다.** `private_jsonl_read` 와 조각을 든 `private_jsonl_snapshot` 을 두고, 비교 함수가 조각을 따라 비교하게 한다. §5 의 모든 파일을 이 층에서 옮긴다. Board 네 곳의 `^`, 바이트 키 캐시, rewrite 때 줄 재사용, `*_intended_bytes` 가 여기서 바뀐다. 중간 호환 층(두 필드를 같이 드는 타입, 변환 shim)은 두지 않는다. → 확인: §7 의 T2~T6, PR `type-check`.
3. **운영 확인.** 설치 뒤 runtime events 추적에서 댓글 도구 fiber 의 `fs-compat-durable-append` 뒤 긴 실행이 사라지면 #51573 을 닫는다. §2 의 합성 측정을 층 2 head 에서 다시 돌려 PR 본문에 적는다.

층 2 는 파일이 많다. 대부분은 타입 이름과 필드 접근을 바꾸는 기계적인 변경이다. 뜻이 바뀌는 곳은 §5 마지막 줄뿐이다.

## 7. 시험

- **T1 조각 비교.** 같은 바이트를 여러 자리에서 조각으로 나눠도 `equal` 은 참이고 `blit` 결과도 같다. 나누는 자리는 8 바이트 단어 경계와 64 KiB 읽기 경계의 안팎을 포함한다. 바이트 하나가 다르면 거짓이다.
- **T2 guard 의 뜻.** 조각이 여럿인 snapshot 으로 at-snapshot append·rewrite·purge·guard 가 성공한다. 같은 inode 에서 같은 길이로 첫 조각 안쪽이나 붙인 조각 안쪽의 바이트 하나를 고치면 `Transaction_content_changed` 로 거절한다.
- **T3 줄만 붙는다.** 줄 하나를 쓴 뒤 파일은 쓰기 전 바이트에 그 줄 하나를 붙인 것과 같다. 파일 길이는 그 줄 길이만큼 는다. 기존 줄은 그대로다. 투표·하위 보드에서는 새 observation 의 앞 조각이 쓰기 전 observation 의 조각과 물리적으로 같다(`==`). 글·댓글에서는 새 observation 의 버전이 파일을 다시 읽은 버전과 같다.
- **T4 색인.** 붙이기 뒤 붙인 글과 댓글을 찾는다.
- **T5 rewrite 줄 재사용.** 안 바뀐 줄은 파일에 있던 바이트 그대로 남고, 바뀐 줄만 다시 인코딩한다.
- **T6 알 수 없는 쓰기.** 결과를 모르는 쓰기는 자기가 기준으로 삼은 observation 을 남긴다.
- **T7 버전.** 같은 길이의 제자리 고침과, 바이트와 시각이 같은 다른 파일을 append·rewrite·guard 가 모두 거절한다. 옮겼다가 되돌린 파일은 받는다. 쓰기가 돌려준 버전은 다시 읽은 버전과 같다.

시간·할당량을 재는 시험은 만들지 않는다. 그 수치는 PR 본문의 Evidence 에 둔다.

## 8. 하지 않는 것

- cursor 만 보거나 끝부분만 보는 fence 로 바꾸지 않는다. 같은 길이의 제자리 고침을 놓친다.
- 디스크 형식을 바꾸지 않는다. 원장 파일은 지금처럼 JSONL 이다.
- 할당이나 비교를 다른 도메인이나 pool 로 옮기는 것으로 끝내지 않는다.
- 쓰기 횟수를 묶거나 늦추지 않는다.

## 9. 열린 질문

- **Q1. host 쪽 O(n) 비교.** 댓글 하나에 host 도메인이 댓글 원장(72.7 ms)과 글 원장(15.3 ms)을 읽어 비교한다. 하루 800~1,300번이면 70~115초다. 할당은 없고 메인 도메인 밖이다. 다른 파일 작업이 host 도메인의 lock 을 그만큼 기다릴 수 있다.
  - (가) 그대로 둔다.
  - (나) mmap 과 `memcmp` 로 상수를 줄인다. C stub 이 하나 는다.
  - (다) 파일 버전으로 비교한다(§3.5). 바이트를 읽지 않는다.
  - 정함(운영자, 12-08): (가) 그대로 둔다. 층 2 를 설치한 뒤 다시 잰다.
  - 정함(운영자, 12-29): 글·댓글은 (다). 출처는 MASC 질문 `askf02d498e436d01c2` 의 답(2026-12-29 09:32:52 UTC)이다. 다시 재니 댓글 하나의 읽기만 24~36 ms 였고, 두 원장이 메모리를 약 0.26 GB 차지했다.
- **Q2. append 가 새 snapshot 을 돌려줄지.** 지금 append 는 cursor 만 돌려주고, 호출자가 content 를 붙여 snapshot 을 만든다. Fs_compat 가 `{ content; cursor }` 를 같이 돌려주면 cursor 와 content 의 짝이 어긋날 수 없다. 대신 at-snapshot append 를 부르는 곳의 반환 타입이 모두 바뀐다.
  - 정함(운영자, 12-08): append 가 `{ content; cursor }` 를 같이 돌려준다. 층 2 가 호출처를 옮길 때 같이 바꾼다.
