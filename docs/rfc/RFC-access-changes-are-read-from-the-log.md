---
rfc: "access-changes-are-read-from-the-log"
title: "접근을 바꾼 일은 인증 기록에서 읽는다"
status: Draft
created: 2026-12-08
updated: 2026-12-08
author: claude
related: ["a-person-is-narrowed-inside-their-role"]
---

# RFC: 접근을 바꾼 일은 인증 기록에서 읽는다

12-08 운영자가 Account 화면을 보고 "아직 덜 성숙하다. 기능도 그렇고"라고 했다.
화면 쪽 문제는 따로 고쳤다(#57936). 기능 쪽에서 가장 큰 빈칸은 하나다.
Members 탭에서 사람을 관리자로 올리고, 내리고, 비활성화하고, 지울 수 있다.
그런데 그 일이 끝난 뒤 "누가, 언제, 누구에게 했는가"를 볼 곳이 없다.
기록은 이미 있다. 읽는 길이 없을 뿐이다.

## 0. 요약

- 인증이 바뀌는 일은 모두 `authz.jsonl` 에 한 줄씩 쌓인다. 줄마다 순번, 시각, 작성자, 종류, 본문이 있고, 앞 줄의 해시를 이어 받는다. 지우거나 바꾸면 뒤의 해시가 깨진다.
- 이 기록을 사람이 읽는 길은 지금 없다. 권한 종류 `read_audit_metadata` 는 이름만 있고 쓰는 곳이 없다.
- 제안: 기록을 접는 자리(`Authz_state.apply`)에서 **사람이 읽을 항목**만 뽑아 메모리에 최근 N개를 둔다. 관리자 전용 읽기 길 `GET /api/v1/auth/changes` 로 내주고, Account 에 「활동 기록」 탭을 둔다.
- 새 권위(authority)도, 새 저장소도, 디스크 스키마 변경도 없다. 읽기 모델은 기록에서 다시 만들어진다. 서버를 다시 켜면 처음부터 다시 접는다.
- 비밀 값은 항목에 넣을 칸이 없다. 항목이 닫힌 합타입이라서, 세션·초대·PAT 의 digest 는 타입에 없다.

## 1. 지금

### 1.1 기록이 가진 것

`<base path>/.masc/auth/authz.jsonl`. 한 줄은 `seq`, `previous_hash`, `at_ms`, `author`, `kind`, `body`, `hash` 다.
작성자는 `Authenticated of Principal.t`, `Local_operator`, `System_cron`, `System_maintenance` 넷 중 하나다.
종류(`Authz_record.Kind.t`)는 스물다섯 가지다. 그중 사람이 "접근을 바꿨다"고 읽을 종류는 아래다.

| 종류 | 일 |
|---|---|
| `Invite` | 초대를 만들거나 해지한다 |
| `Admission` | 초대로 사람이 들어온다(초대가 쓰이고, 신원이 묶이고, 주체가 생긴다) |
| `Admin_assignment` | 관리자를 올리거나 내린다(내릴 때는 닫힌 원인이 붙는다) |
| `Principal` | 사람을 비활성화·재활성화·삭제한다 |
| `Registration` | 로그인 허용 목록에 신원을 올리거나 지운다 |
| `Permission_set`, `Permission_set_attachment` | 권한 묶음을 만들고 고치고 지운다. 사람에게 붙이고 뗀다 |
| `Permission_revocation`, `Revocation_cancel` | 권한을 거두는 일과, 포기된 거둠의 차단을 푸는 일 |
| `Mode_event`, `Local_recovery` | 설치의 모드가 바뀌거나 운영자가 복구 기록을 쓴다 |

나머지 종류(`Session`, `Pat`, `Provider_account`, `Runtime`, `Keeper`, `Operator_keeper`, `Purge`, `Runtime_grant`, `Delegate_policy`, 서비스·Player 자격, 증거 기록)는 이 RFC 의 범위 밖이다. 3.2 에서 이유를 적는다.

### 1.2 읽는 길

- 구성원 목록 `GET /api/v1/auth/members` 는 지금 상태(누가 관리자이고 활성인가)만 준다. 어떻게 그렇게 됐는지는 준다고 정해진 것이 없다.
- 권한 종류 `Read_audit_metadata` 는 `authz_types.ml`·`.mli` 에만 있다. 정의, 문자열 변환, `is_management` 의 `false` 쪽 나열이 전부이고, 다른 모듈에서 쓰는 곳이 없다(`rg Read_audit_metadata lib/`).
- 대시보드의 Members 탭은 승격·삭제 확인 문구에 사람의 전체 ID 를 보여 준다. 그 확인 뒤의 흔적은 어디에서도 읽을 수 없다.

### 1.3 왜 지금인가

되돌릴 수 없는 일(삭제, 관리자 내림)을 하는 화면이 있는데, 그 일의 뒤를 읽는 화면이 없다. 기록은 해시 체인이라서 "누가 했나"의 증거로 쓸 만하다. 쓰지 않을 이유가 기록 쪽에는 없다.

## 2. 읽는 모델

### 2.1 항목

닫힌 합타입 하나다. 안에 digest 같은 비밀 값이 들어갈 칸이 없다.

```ocaml
type change =
  | Mode_changed of { mode : ... }
  | Invite_issued of { role : Authz_invite_event.role }
  | Invite_revoked
  | Person_joined of { user_id : User_id.t; role : Authz_invite_event.role }
  | Admin_granted of { user_id : User_id.t }
  | Admin_revoked of { user_id : User_id.t; cause : Authz_admin_event.cause }
  | Person_disabled of { user_id : User_id.t }
  | Person_enabled of { user_id : User_id.t }
  | Person_deleted of { user_id : User_id.t }
  | Allowlist_registered of { identity : ... }
  | Allowlist_removed of { identity : ... }
  | Permission_set_changed of { set_id : ...; how : Created | Revised | Deleted }
  | Permission_set_attached of { user_id : User_id.t; set_id : ... }
  | Permission_set_detached of { user_id : User_id.t; set_id : ... }
  | Permission_revoked of { subject : Authz_records.Subject.t }
  | Block_cancelled of { subject : Authz_records.Subject.t }
  | Recovery_recorded

type entry = { seq : int; at_ms : int; author : Authz_records.Author.t; change : change }
```

필드의 정확한 모양은 구현 PR 에서 본문 타입(`Authz_*_event`)에 맞춘다. 위는 읽는 쪽이 필요로 하는 것의 목록이다.

### 2.2 뽑는 함수

```ocaml
val of_record : Authz_record.t -> (entry option, error) result
```

`Kind.t` 를 모두 적는 `match` 다. 보이지 않을 종류도 `_ ->` 로 묶지 않고 하나씩 `Ok None` 으로 적는다.
보일 종류의 본문을 읽지 못하면 건너뛰지 않고 `Error` 를 낸다. 로그에 붙은 기록은 이 함수에서도 읽혀야 해서, 이 오류는 보고할 결함이다.
새 종류가 생기면 컴파일이 여기서 멈춘다. 그 종류를 보일지 말지는 그때 정한다.
`Authz_record.admits` 가 이미 같은 방식으로 새 종류를 막고 있다.

### 2.3 둘 자리

고리는 `Authz_state.apply` 에 걸지 않는다. `apply` 는 기록이 로그에 붙기 전에 불린다.
`authz_zone.ml` 의 쓰기 경로(`in_zone`)는 `apply` 가 `Ok` 를 낸 뒤에도 settlement 확정, intent 쓰기, `L.append` 를 차례로 하고, 어느 단계에서든 `Error` 로 끝날 수 있다(`Intent_not_written`, `Record_not_appended`).
닫을 블록이 있으면 기록을 `R.closing` 으로 다시 만들어 `apply` 를 한 번 더 부른다.
`apply` 의 `Ok` 에 걸면 로그에 없는 삭제와 관리자 내림이 활동 기록에 나오고, 닫는 기록은 항목이 둘이 된다.

항목은 기록이 로그에 있다고 확정된 두 자리에서만 받는다.

- 재생: `Authz_zone.Replay.step` 의 `Ok` 분기. 부트스트랩이 로그를 다시 접을 때 줄마다 지난다.
- 쓰기: `in_zone` 에서 `L.append` 가 `Ok head` 를 낸 뒤, 스냅숏을 게시하는 `Atomic.set t.current snapshot` 자리. 항목은 실제로 붙은 기록에서 하나만 뽑는다. 닫는 블록이 있으면 다시 만든 기록이 그 기록이다.

`Authz_state.apply` 의 production 호출처는 이 둘이 전부다. main 의 `authz_zone.ml` 에서 재생 한 곳, 쓰기 한 곳이고, 나머지 호출은 시험이다(9).

- 위치: `Authz_state` 옆의 모듈 `Authz_change_view`. 고리는 게시되는 스냅숏(`{ state; head }`)의 필드다. 그래야 3.1 이 답하는 `head.seq`·`head.hash` 와 항목 목록이 같은 시점을 가리킨다. 따로 두면 Atomic 둘 사이에서 머리와 목록이 어긋날 수 있다. 재생 쪽에서는 `Replay.t` 가 같은 고리를 들고, 재생이 끝나면 첫 스냅숏에 넣는다.
- 크기: 최근 N개의 고리(ring). N 은 코드 상수가 아니라 `config/runtime.toml` 의 `[dashboard] access_change_ring_entries` 다(8 의 3). 서버가 부팅할 때 읽어 빈 고리를 만들고 `Authz_zone.open_at_start ~changes` 로 넘긴다. 1 미만이면 부팅이 멈춘다. 명령줄 도구와 시험은 고리 없이(`~changes:None`) 연다.
- 메모리 밖에서 읽는 일은 하지 않는다. 고리보다 오래된 기록은 `authz.jsonl` 에 있고, 화면은 그렇다고 알려 준다.

이 고리는 파생 상태다. 서버를 다시 켜면 처음부터 다시 만들어진다. 새로 정해 둔 진실이 아니라서 어긋날 곳이 없다.

## 3. 길

### 3.1 `GET /api/v1/auth/changes`

구성원 목록과 같은 모양이다. 같은 관리자 읽기 게이트를 쓰되, 머리와 항목이 한 스냅숏에서 나오도록 스냅숏 전체를 돌려주는 `Login_routes.admin_reading_snapshot` 을 쓴다. 읽기라서 CSRF 토큰은 필요 없다. 답은 `cache-control: no-store` 다.

| 쿼리 | 뜻 |
|---|---|
| `before` | 이 `seq` 보다 작은 항목만. 없으면 가장 최근부터 |
| `limit` | 1 이상 100 이하. 없으면 50 |

```json
{
  "changes": [
    { "seq": 412, "at_ms": 1765000000000, "author": { "kind": "human", "user_id": "…" },
      "change": { "kind": "person_deleted", "user_id": "…", "identity": { … } } }
  ],
  "head": { "seq": 412, "hash": "8bde6559" },
  "more": false,
  "older": true
}
```

작성자 `kind` 는 `human`(`user_id`), `service`(`service_id`), `local_operator`, `system_cron`, `system_maintenance` 다. 변경 `kind` 는 2.1 의 합타입 경우마다 하나이고(`mode_changed`, `invite_issued`, `person_joined`, `permission_revoked` …), 주체(`subject`)는 `{ "kind": "invite", "id": "…" }` 꼴이다.

- `head.hash` 는 체인 머리의 앞 여덟 자다. 운영자가 "이 시점까지 읽었다"를 적어 둘 수 있다.
- `more` 는 고리에 이 쪽의 마지막 항목보다 오래된 항목이 더 있는가다. 「더 보기」가 `before=<마지막 seq>` 로 다시 읽을지 정한다.
- `older` 는 고리 밖에 더 오래된 기록이 있는가다. 고리가 한 번이라도 항목을 놓았으면 참이다.
- 관리자가 아니면 403. 로그가 멈춰 있으면(`Authz_log.stopped`) 체인 머리를 믿을 수 없으므로 503 이다. 이 경우는 구성원 목록의 동작을 따른 것이다(`Authz_zone.read` 가 `Error` 를 내면 `Login_routes` 가 503 으로 답한다). 고리 없이 zone 을 연 프로세스도 빈 목록 대신 503 으로 답한다.
- 알 수 없는 쿼리 값은 400 이다. 기본값으로 바꾸어 읽지 않는다.

### 3.2 무엇을 보이지 않는가

| 보이지 않을 종류 | 이유 |
|---|---|
| `Session` | 로그인마다 한 줄이다. 양이 많고 "접근을 바꿨다"가 아니라 "들어왔다"다 |
| `Pat`, `Provider_account`, `Runtime`, `Keeper`, `Operator_keeper`, `Purge` | 사람이 자기 것을 만드는 일이다. 다른 사람의 접근을 바꾸지 않는다 |
| `Runtime_grant`, `Delegate_policy` | 사람 사이의 위임이라서 별도 화면이 맞다. 따로 정한다(9) |
| 서비스·Player 자격, `Trigger_evidence`, `Lease_terminal_evidence`, `Preauthorized_expiry` | 기계 쪽 증거나 자격이다. 사람이 읽을 문장이 없다 |

이 목록이 곧 `of_record` 의 `None` 줄이다. 코드와 이 표가 같아야 한다.

## 4. 화면

Account 의 관리자 탭 「활동 기록」. 새 줄이 위에 온다.

```
12-08 15:20  관리자 8bde6559…  →  구성원 e800c717… 을(를) 비활성화했어요
12-08 15:11  운영자(로컬)      →  초대를 만들었어요 (관리자)
12-07 23:02  관리자 8bde6559…  →  권한 묶음 「읽기만」을 만들었어요
```

- 문장은 `change` 의 닫힌 표에서 나온다(Account 의 `words.ts` 와 같은 방식). 와이어 값은 화면에 나오지 않는다.
- 알 수 없는 종류는 「알 수 없는 변경」으로 보인다. 숨기지 않는다.
- ID 는 짧게 보이고 복사 버튼이 있다(#57936 의 `ShortId`).
- 목록 끝에는 「더 보기」, 고리 밖이면 "이보다 오래된 기록은 서버의 `authz.jsonl` 에 있어요"를 적는다.
- 처음 화면에는 필터가 없다. 접근을 바꾼 일만 나오므로 짧다.

## 5. 하지 않는 것

- 항목을 고치거나 지우는 일. 읽기만 한다.
- 새 디스크 파일, 새 권위, 새 기록 종류.
- 세션·PAT·Runtime·Keeper 의 활동. 3.2 의 이유로 이 RFC 가 아니다.
- 구성원의 표시 이름. 지금 기록에는 외부 신원(제공자와 숫자 ID)만 있고 이름은 없다. 이름은 새 기록 종류가 필요해서 따로 정한다(9).
- 내보내기(export)와 오래 두는 기간. 기록 파일 자체가 영구 보관이다.
- 다른 워크스페이스의 기록.

## 6. 층

| 층 | 내용 | 확인 |
|---|---|---|
| 1a | `Authz_change_view` + `of_record` + 고리. 어디에도 연결하지 않는다 | 종류마다 항목이 나오는 시험. 고리가 N 에서 오래된 쪽을 버리는 시험 |
| 1b | 고리를 스냅숏과 `Replay.t` 에 넣고, `Replay.step` 의 `Ok` 와 `L.append` 성공 뒤(2.3)에서 항목을 받는다 | 재생한 로그의 항목 수 시험. `apply` 는 `Ok` 인데 append 가 실패한 기록이 항목이 되지 않는 시험. 닫는 블록이 있는 기록이 항목 하나만 만드는 시험 |
| 2 | `GET /api/v1/auth/changes` + 쿼리 검사 | 관리자·비관리자·멈춘 로그 시험. `before`·`limit` 경계 시험 |
| 3 | 대시보드 와이어 디코더(닫힌 합 + `unrecognised`) + 「활동 기록」 탭 + 단어표 | 디코더 시험. 탭 시험. 모든 변경 종류에 한국어 단어가 있는 시험 |

층 1a, 1b, 2 는 OCaml 이고 로컬에서 dune 을 돌리지 않는다. CI 의 targeted run 으로 확인한다.
층 3 은 층 2 가 병합된 뒤에 시작한다. 그 전에는 서버가 답하지 않는다.

## 7. 헌법과 대조

- 가시성은 authority 가 아니라 projection 으로 준다: 새 권위가 없고 고리는 기록에서 다시 만들어진다.
- 새 상태·필드는 없으면 durable truth 가 손상될 때만 더한다: 디스크에 더하는 것이 없다.
- 닫힌 합타입, `_ ->` 없는 `match`: `change` 와 `of_record` 가 그렇다. 새 종류는 컴파일이 멈춘다.
- 모르는 값을 편한 기본값으로 바꾸지 않는다: 알 수 없는 쿼리는 400, 알 수 없는 변경은 「알 수 없는 변경」으로 보인다.
- 비밀 값: 항목 타입에 digest 칸이 없다. 구성원 목록과 같은 관리자 게이트를 쓴다.

## 8. 정한 것 (운영자, 12-08)

1. **범위**: 1.1 의 표(접근을 바꾼 일 11종)만 보인다. 세션 로그인 기록과 위임(`Runtime_grant`)은 넣지 않는다. 필요해지면 필터와 함께 더한다.
2. **읽기 게이트**: 활성 관리자(`Login_routes.admin_reading`). 「기록만 읽는 사람」이 필요해질 때 `read_audit_metadata` 효과 게이트를 더한다.
3. **고리 크기 N**: 500 으로 시작한다. 근거는 이 설치의 인증 기록을 12-08 에 잰 값이다(종류별 개수만 셌다).
   - 162줄, 77KB, 5.3일치. 종류별로 `session` 114, `operator_keeper` 31, `pat` 11, `invite` 2, `admission` 2, `mode_event` 1, `keeper` 1.
   - 화면에 나올 접근 변경은 5줄(3%)이고 하루 약 1줄이다. 이 속도면 500개는 1년 넘게 담긴다.
   - 값은 코드 상수가 아니라 TOML 에 둔다. 운영 값은 코드에 두지 않는다는 규칙을 따른다. 키는 `config/runtime.toml` 의 `[dashboard] access_change_ring_entries` 이고 최솟값은 1 이다.
   - 잰 곳은 이 한 설치뿐이다. 더 큰 설치에서는 다시 본다.
4. **작성자 표시**: 짧은 ID(앞 여덟 자)와 복사 버튼을 쓰고, 전체 값은 마우스를 올리면 보인다. 로컬 운영자와 시스템 작성자는 한국어 이름으로 보인다. 표시 이름이 생기면 같은 자리에서 이름으로 바뀐다.

## 9. 재지 못한 것

- 기록 분포는 이 설치 한 곳만 쟀다(8 의 3). 항목 하나의 크기와 항목을 뽑는 비용은 재지 않았다. 부트스트랩 때 이미 모든 줄을 접으므로 부트스트랩 시간은 늘지 않을 것으로 본다. N=500 의 메모리는 층 1b 에서 잰다.
- `Authz_state.apply` 의 production 호출처는 둘이다. `rg -F -w "Authz_state.apply"` 가 `.ml` 에서 `authz_zone.ml` 두 줄(재생 `Replay.step`, 쓰기 `in_zone`)과 시험 한 곳의 주석만 찾았다. `module S = Authz_state` 별칭을 쓰는 `lib/` 파일 일곱 곳은 `S.apply` 를 부르지 않고, 별칭으로 부르는 곳은 시험(`test_authz_state.ml` 등)이다. 고리를 놓을 자리는 `apply` 가 아니라 2.3 의 두 자리다.
- 항목마다 본문에서 어떤 필드를 옮길 수 있는지(특히 `Registration` 의 신원 표기)는 `Authz_*_event` 를 줄마다 읽고 정한다. 위 타입은 목록이다.
- 표시 이름, 세션 목록과 해지는 이 RFC 밖이다. 세션은 `Authz_session_state` 가 사용자별 세션을 이미 들고 있어 비용이 중간이고, 표시 이름은 새 기록 종류가 필요해 높다. 둘 다 각자의 RFC 로 정한다.
