---
rfc: "one-keepers-lasting-refusal-does-not-stop-the-others"
title: "Keeper 하나가 계속 거절해도 다른 Keeper 의 사건은 멈추지 않는다"
status: Draft
created: 2026-12-14
updated: 2026-12-14
author: claude
related: ["patchbay-stages-first-class-modules-across-bays"]
---

# RFC: Keeper 하나가 계속 거절해도 다른 Keeper 의 사건은 멈추지 않는다

- 상태: **초안.**
- 기준 코드 좌표: main `daf47955dc6`.

## 0. 요약

- 패치베이는 순서 있는 저장소 셋에서 맨 앞 행부터 하나씩 꺼내 보낸다. 저장소는 Task outbox, 웹훅 수신 저장소, Goal 장부다.
- 받는 Keeper 하나가 재시도 거절(`Keeper_retryable`)을 내면 그 저장소가 선다. 뒤 행은 다른 Keeper 에게 가는 것이어도 기다린다.
- 거절이 한 번이면 다음 회차에 풀린다. 회차는 새 행이 들어올 때와 유지 보수 때 열린다. 유지 보수 사이는 60초가 가장 짧다(1.1).
- 제목은 목표다. 이 RFC 는 코드로 확인한 원인 하나를 고치고, 나머지는 잰 뒤에 정한다.
- 거절이 오래 가는 원인을 코드에서 다섯 찾았다(5.1). 그 가운데 Keeper 하나에게만 걸리는 것은 넷이다.
  - ㄱ 반응 장부를 엄격하게 읽지 못한다. 깨진 줄이 있거나 날짜 파일을 못 읽는 경우다.
  - ㄴ 웹훅을 받는 Keeper 의 주인 계정이 비활성이다. 계정이 지워져도 같다. 첫 웹훅부터 선다.
  - ㄹ 가운데, 한 Keeper 의 큐 파일이 깨진 경우.
  - ㅁ Keeper 큐가 4096 항목에서 찼다. 큐를 비우지 않는 Keeper 에게 케이블이 계속 보내면 생긴다.
- **1단계**: ㄴ 에서 곧바로 서는 막힘을 없앤다. 고를 때의 신원으로 본문 허락을 적고 큐에 넣는다(5.2).
  - 주인이 다시 활성되지 않으면 그 Keeper 의 큐가 자라 ㅁ 이 된다. 이 막힘을 끝내는 것은 운영자가 케이블을 빼는 일이다.
- **측정**: 1단계와 측정 도구를 배포한 뒤 14일 동안 저장소 머리가 3분 넘게 선 일과, 그 때문에 늦은 다른 받는 쪽의 사건을 센다. Keeper 별 큐 항목 수도 본다(7장).
- **그 뒤**: Keeper 하나 때문에 선 머리가 나오면 그 원인부터 고친다. ㄱ 의 깨진 줄이면 6.1 을 한다. ㅁ 처럼 뿌리에서 고칠 수 없는 원인이면 Keeper 별로 붙잡는 길(6.2)을 따로 RFC 로 쓴다.

## 1. 지금 구조

### 1.1 저장소 셋

| 저장소 | 꺼내는 곳 | 서는 곳 | 다시 시도하는 때 |
|---|---|---|---|
| Task outbox | `Workspace_patchbay_task_outbox.drain` 이 backlog 의 `Patchbay_task_input.head` 를 읽는다 | `accept` 가 `Error` 면 `let*` 로 끝난다 | 새 행, 유지 보수 회차, 서버 시작 |
| 웹훅 수신 저장소 | `Lane_webhook_ingress_store.drain` 이 `accepted=0 ORDER BY sequence LIMIT 1` 을 읽는다 | `accept` 가 `Error` 이고 그 행이 아직 맨 앞이면 `Error` 로 끝난다 | 새 행, 유지 보수 회차, 서버 시작 |
| Goal 장부 | `Patchbay_goal_producer.ring` 이 `Patchbay_runtime.emit_kept` 를 부른다 | `Error` 면 커서가 그 자리에 선다 | 새 장부 행(`patchbay_goal_producer.ml:531-535`), 유지 보수의 `goal_events` 단계 |

- 유지 보수는 60초를 쉰 뒤(`server_bootstrap_maintenance.ml:14`) 열 가지 넘는 단계를 차례로 돈다. 저장소 걷기(`patchbay_sources`)는 마지막 단계다(`:869-894`).
  - 단계마다 시간 제한은 없다. 그래서 유지 보수 사이는 60초가 가장 짧고, 앞 단계가 오래 걸리면 더 길어진다.
- 새 행이 없으면 막힌 머리는 유지 보수 때만 다시 시도된다.
- 일정(schedule)은 `Keep_every_refusal` 을 쓴다(`patchbay_runtime.ml:1855`). 한 Keeper 만을 위한 행이라 뒤에서 기다리는 것이 없다. 이 RFC 밖이다.
- Add-on·Fusion host 가 갚을 영수증은 하나씩 따로 낸다(`publish_owed` 의 `List.iter`). 거절 하나는 자기 영수증만 붙잡는다. 이 RFC 밖이다.
  - host 는 답을 받을 때까지 유지 보수마다 같은 신호를 다시 낸다(`patchbay_runtime.ml:1594-1602`, `:2104-2115`).
- 일정과 host 신호도 거절이 남으면 회차마다 통과 기록 줄을 다시 쓴다. 7장은 이 줄을 저장소 셋과 나눠 센다.

### 1.2 행이 남는 까닭

`Patchbay_runtime.kept_pass` 와 `after_pass` 가 정한다.

1. 재시도 거절: Keeper 큐 저장 실패(큐가 가득 참 포함), 반응 장부 엄격 읽기 실패, Keeper 신원 확인 실패, 웹훅 본문 허락 실패.
2. 패치 파일이나 폴더를 읽지 못했다. 어느 케이블이 들어 있을지 모르니 아무것도 보내지 않는다.
3. 서버가 멈추는 중이다.
4. 계획이나 실행이 예외를 냈다.

받는 쪽 하나라도 재시도 거절이면 행이 남는다. 같은 행의 다른 받는 쪽이 무엇을 답했든 같다(`patchbay_runtime.ml:1483-1486`).

행이 지나갈 때 받는 쪽마다 답은 셋 가운데 하나다(`:1483-1494`).

- 받음: `Delivered`, 또는 이미 받은 `Already_held`.
- 정착 거절(`Settled`): 통과 기록(passage record)에 `Refused` 줄을 남긴다. Keeper 의 종료 울타리(`:839-843`), 등록 안 된 웹훅 수신자, Add-on·Fusion 거절이 여기에 든다.
- 「보내지 않음」(`Delivery_not_delivered`): 이번 회차는 이 사건을 그 받는 쪽에게 보내지 않는다. 사유는 `Patchbay_passage.not_delivered` 로 남는다(`patchbay_passage.mli:23-60`).
  - 판정할 것을 읽지 못한 사유: `Group_members_unread`, `Keeper_owner_unread`, `Goal_links_unread`, `Gate_unread`.
  - 그 밖의 사유: `Keeper_absent`(그 이름으로 선언된 Keeper 가 없다), `Operator_patch_required`, `Self_running_loop`, `Gate_shut`, `No_group_member`, `Quorum_short`, `No_pointer`, `Addon_not_live`, `Addon_ambiguous`.

### 1.3 회차가 하는 일

- 회차마다 머리 행의 효과를 처음부터 다시 돈다. 이미 받은 Keeper 는 `Already_held` 로 끝나고, 거절한 받는 쪽은 다시 거절한다. 정착 거절도 다시 적힌다.
- 결과마다 통과 기록을 한 줄 쓴다. 거절도 줄을 남긴다(`patchbay_runtime.ml:755-765`).
- 줄의 `Refused` 는 사유 글만 담는다. 재시도 거절인지 정착 거절인지는 담지 않는다(`patchbay_runtime.ml:706-711`).
- 효과 하나는 그 효과가 나온 케이블마다 통과 기록을 한 줄 쓴다(`record_wake`, `also_via`).
- 줄을 쓰지 못하면 로그만 남고 회차는 계속된다(`patchbay_runtime.ml:949-954`).
- 통과 기록 날짜 파일은 보존 기간이 지나면 지워진다.

## 2. 시간축으로 본 실패

예: Keeper A 의 반응 장부 D 일 파일에 엄격 읽기가 거절하는 줄이 하나 있다. 그 줄은 다른 사건의 줄이다. 엄격 읽기는 사건이 일어난 날부터 읽는다. 그래서 이 예는 r1 이 D 일이나 그 전에 일어났을 때 생긴다.

| 틱 | 일어난 일 | 결과 |
|---|---|---|
| N | Task T1 제출. 행 r1, 받는 쪽 A·B | B 는 받는다. A 는 D 일을 읽다가 거절한다. r1 이 남는다 |
| N+1 | Task T2 만들기. 행 r2, 받는 쪽 C | 비우기는 r1 부터 한다. A 가 다시 거절한다. r2 는 보지도 않는다 |
| N+2 … N+k | 유지 보수마다(60초 남짓), 그리고 Task 커밋마다 회차 | 같다 |
| N+k+1 | 사람이 A 의 장부를 고치거나, D 일 파일이 보존 기간을 넘겨 지워진다 | r1 이 지나가고, r2 부터 rk 까지 C·D·E 에게 한꺼번에 간다 |

- r1 이 그 전에 움직이는 길도 둘 있다.
  - A 의 상태가 바뀌어 `dispatch_one`·`quorum` 이 다른 구성원을 고른다.
  - A 가 멈추는 중이면 종료 울타리가 장부 읽기보다 먼저 거절한다. 이 거절은 정착 거절이라 r1 이 지나가고, A 는 r1 을 잃는다.
- 그동안 그 작업 공간의 Task 사건은 받는 Keeper 가 누구든 모두 기다린다.

사용 예에 얹으면:

- 회사 업무 흐름: 팀 가의 리뷰 Keeper 장부가 깨지면, 팀 나의 배포 Keeper 가 받을 Task 제출도 멈춘다.
- 외부 Add-on 하드웨어 입출력: 센서 웹훅이 10초마다 운영자 패치 직접 케이블로 Keeper X 에게 간다. 사람이 주말 동안 X 를 일시정지해 둔다.
  - X 의 큐는 약 11시간 뒤 4096 항목에서 찬다(ㅁ).
  - 그때부터 같은 저장소의 다른 웹훅도 기다린다. 장치를 멈춰야 하는 Keeper Y 의 경보도 X 가 다시 돌 때까지 늦는다.
- 제품 업그레이드·SaaS 개발: `goal:<id>` 사건을 받는 Keeper 하나가 막히면, 그 뒤 Goal 사건이 모두 멈춘다.

모두가 함께 겪는 실패(5.1 ㄷ)에서는 손해가 작다.

- 영역 판정을 못 읽으면 운영자 패치로 웹훅을 받는 Keeper 는 모두 거절한다. 다만 같은 저장소의 Add-on·Fusion 수신자는 받을 수 있었다. 머리가 서면 이들도 기다린다.
- Task outbox 는 이때 서지 않는다. 운영자 패치의 행은 큐에 들어가고, 다른 패치의 행은 「보내지 않음」(`Keeper_owner_unread`)으로 지나간다(`patchbay_runtime.ml:154-161`).

헌법과 맞대면:

- 게이트 정책: 「하드 게이팅을 기본으로 고려하지 않는다.」(`docs/constitution.xml:434`) Keeper 하나의 거절로 저장소 전체를 세우는 것은 하드 게이트다.
- 같은 정책: 「보편적 사용성을 해치면서 0.1% 케이스를 틀어막는 오버엔지니어링은 금지.」(`:436`) 그래서 일반 격리 장치보다 실제 까닭을 먼저 고치고, 나머지는 재 보고 정한다.
- 불변식 `failure_keeps_evidence`: 「전달 실패는 증거를 남기고 대상을 소비하지 않는다.」(`:222-225`) 그래서 막힌 받는 쪽의 몫을 버려 저장소를 풀지 않는다(4장).

## 3. 지킬 것

1. 행은 이번 회차가 이름을 댄 받는 쪽 모두에게 닿거나 정착 거절되기 전에는 저장소에서 지워지지 않는다. 「보내지 않음」이 된 몫은 지나간다(1.2).
2. 같은 사건은 한 Keeper 의 큐에 한 번만 들어간다(`Stimulus_already_present`). 근거가 반응 장부라서 보존 기간 안에서만 지켜진다.
3. 한 Keeper 는 한 저장소의 행을 저장소 순서대로 받는다. 맨 앞에서 서는 지금 구조가 이 약속을 준다.
4. 저장소 사이, Keeper 사이의 순서는 약속하지 않는다.

1단계는 넷을 그대로 지킨다. 6.2 는 3번을 약하게 만든다.

## 4. 하지 않는 것

- 몇 번 실패하면 행을 버리는 상한. 사건을 잃는다.
- 거절하는 받는 쪽의 몫을 「보내지 않음」이나 정착 거절로 넘기기. 그 Keeper 의 사건을 잃는다. `failure_keeps_evidence` 에 어긋난다.
- 큐 상한(4096)을 올리거나 없애기. 큐에 넣을 때마다 큐 전체를 다시 쓰므로(`keeper_event_queue_persistence.ml:243-260`) 상한은 자원 경계다. 올려도 막힘이 늦게 올 뿐이다.
- 경고·통과 기록·대시보드에 막힘을 보이게만 하기. 막힘은 그대로 남는다.
- 거절 문구를 보고 고르는 분류기. `refusal` 은 이미 닫힌 합타입이다.
- 수신자별 빚 목록 같은 새 durable 저장소.
- 남은 행의 첫 계획을 메모리에 들고 다음 회차에 다시 쓰기. #59419 가 지운 「얼린 계획」을 다시 들이는 일이다.

## 5. 오래 가는 재시도 거절과 1단계

### 5.1 까닭

| | 까닭 | 코드 | 얼마나 가나 | 할 일 |
|---|---|---|---|---|
| ㄱ | 반응 장부를 엄격하게 읽지 못한다 | 찾는 사건이 증명되지 않았고 범위에 깨진 줄이 하나라도 있으면, 그 줄이 무엇을 가리키든 `Evidence_incomplete` 다(`keeper_reaction_ledger.ml:1461-1467`). 날짜 파일을 읽지 못하면 `Evidence_read_error` 다(`:1445`) | 깨진 줄은 그 날짜 파일이 보존 기간을 넘길 때까지. 읽기 오류는 파일을 다시 읽을 수 있을 때까지 | 깨진 줄은 측정 뒤(6.1) |
| ㄴ | 주인 계정이 비활성이거나 지워진 Keeper 가 웹훅을 받는다 | 한 회차 안에서 두 번 판정한다. 앞의 것은 사람 신원을 주고(`lane_webhook_grant.ml:42-43`), 뒤의 것은 오류를 낸다(`:27`) | 주인이 다시 활성되거나 운영자가 그 케이블을 뺄 때까지. 지워진 계정은 다시 활성되지 않는다 | 1단계(5.2) |
| ㄷ | 영역 판정을 못 읽는다 | 운영자 패치로 웹훅을 받는 Keeper 는 모두 `Uncertain` 으로 거절한다(`patchbay_runtime.ml:745-746`) | 원인이 풀릴 때까지 | 둔다. Keeper 별로 붙잡아도 다른 Keeper 의 행이 지나가지 못한다 |
| ㄹ | 큐 저장이 실패한다 | 저장소는 Keeper 마다 따로 있다(`keeper_event_queue_persistence.ml:1484-1488`). 디스크가 차면 모두가, 한 Keeper 의 파일이 깨지면 그 Keeper 만 겪는다 | 원인이 풀릴 때까지 | 측정(7장) |
| ㅁ | Keeper 큐가 가득 찼다 | 큐는 4096 항목에서 넣기를 거절한다(`keeper_event_queue_state_core.ml:178`, `:452-454`). 그 오류가 재시도 거절이 된다(`keeper_registry_event_queue.ml:593`, `patchbay_runtime.ml:844-845`) | 그 Keeper 가 큐를 비우거나 운영자가 케이블을 뺄 때까지 | 측정. 다가오면 6.2(5.3) |

ㅁ 이 생기는 Keeper:

- 일시정지했거나, 충돌했거나, 선언만 되고 시작된 적이 없다.
- 종료가 끝나 멈춰 있는 Keeper 도 그렇다. 다음 작업 없이 종료가 끝나면 종료 울타리가 풀린다(`keeper_shutdown_finalize.ml:715-734`, `keeper_shutdown_intake_fence.ml:95-107`). 메타를 남기는 운영자 종료는 그 Keeper 를 일시정지로 둔다(`keeper_shutdown_types.ml:358-359`).
- 주인이 비활성이다. 부팅은 그 Keeper 를 띄우지 않는다(`server_bootstrap_loops.ml:2152-2156`).
- 종료가 진행 중이거나 울타리가 다음 작업으로 넘어간 동안(`keeper_shutdown_finalize.ml:735-740`)은 아니다. 울타리가 서서 넣기가 정착 거절로 끝난다(`patchbay_runtime.ml:839-843`). 큐는 차지 않고, 그 Keeper 는 그 사건을 잃는다.

ㅁ 으로 보내는 케이블:

- 직접 케이블은 받는 Keeper 의 상태를 보지 않고 보낸다(`patchbay_engine.ml:556-567`).
- 그룹 방송 케이블은 멈춘 구성원에게도 보낸다. quorum 은 쉬는·바쁜 구성원을 합쳐도 모자라면 멈춘 구성원도 고른다(`patchbay_engine.ml:424-450`, `:635-663`). `dispatch_one` 도 쉬는·바쁜 구성원이 없으면 멈춘 구성원을 고른다(`:395-400`).
- 주인이 비활성인 Keeper 는 그룹에서 빠진다(`patchbay_runtime.ml:162-170`). 그래서 그런 Keeper 에게는 직접 케이블만 보낸다.

코드에는 있지만 도는 서버에서 오래 가지 않는 것도 확인했다.

- 적힌 허락의 신원이 지금 신원과 다르다(`lane_webhook_ingress_store.ml:347-353`).
  - 신원은 엔진 이름·주인·keeper_id 로 만든다(`lane_webhook_grant.ml:19-28`).
  - 엔진 이름은 한 설치 안에서 한 번만 쓰인다(`authz_keeper_state.ml:140-141`, `:215-225`).
  - 한 번 만든 Keeper 는 주인을 바꾸지 않는다(`authz_keeper_state.mli:22`).
  - 그래서 계정 기록을 통째로 갈아 끼울 때만 생긴다.
- 계정 상태가 없다(`No_keeper_access`). 이때 고르기는 `Uncertain` 을 준다(`lane_webhook_grant.ml:37-38`).
  - HTTP 서버의 엔진 시작 함수는 계정 상태를 낸 증표(`published`)를 받는다(`server_accounts.ml:466`). 그 증표는 계정 상태를 낸 뒤에만 생긴다(`runtime_account_access.mli:141-143`).
  - stdio 서버도 엔진 전에 Multi_account 를 낸다(`main_stdio_eio.ml:197-201`).
  - Host_tool 은 CLI 도구만 낸다(`main_eio.ml:1785`, `:2216`).
- 허락을 적는 `grant_keeper` 의 다른 오류(`lane_webhook_ingress_store.ml:321-355`). 웹훅 영수증이나 출력 포인터를 못 찾는 경우다. 저장소 셋의 머리에서 오래 가는 길은 찾지 못했다. 저장소 파일을 못 열면 모두가 겪는다.

### 5.2 ㄴ: 주인이 비활성인 Keeper 의 웹훅 몫

어디서 생기나:

- 운영자 권한 패치의 직접 inbox 케이블에서만 생긴다.
  - 그룹 케이블은 주인이 비활성인 Keeper 를 구성원에서 뺀다(`patchbay_runtime.ml:162-170`, `:223`).
  - 다른 패치의 직접 케이블은 이 사건을 보내지 않는다(`patchbay_engine.ml:564-566`).
- 같은 케이블의 Task·Goal 사건은 본문 허락이 필요 없다(`patchbay_runtime.ml:728-729`). 그래서 그 Keeper 의 큐에 들어가고, 엔진이 그 Keeper 의 턴을 거절한다.

웹훅에서 일어나는 일:

- `give_webhook_body` 가 `keeper_recipient_at_selection` 을 부르고 곧바로 `grant_keeper` 를 부른다(`patchbay_runtime.ml:731-735`). 두 판정은 같은 회차의 같은 자리에서 일어난다.
- 앞의 것은 주인이 비활성이어도 사람 신원을 준다(`lane_webhook_grant.ml:42-43`).
- 뒤의 것은 `keeper_subject` 로 신원을 다시 읽는다(`lane_webhook_ingress_store.ml:342-343`). 주인이 비활성이면 오류다(`lane_webhook_grant.ml:27`).
- 이 오류가 재시도 거절이 된다(`patchbay_runtime.ml:734-736`).

이것은 설계된 동작이다.

- 인터페이스 문서가 「주인이 비활성인 받는 쪽은 게시를 기다린다」고 적는다(`lane_webhook_grant.mli:24-26`, `lane_webhook_binding.mli:31-33`).
- 「비활성 Keeper 는 읽기 허락을 받지도 쓰지도 못한다」고도 적는다(`lane_webhook_binding.mli:35-37`, `lane_webhook_ingress_store.mli:32-35`).
- 기다림이 저장소 전체를 세우는 것은 재시도 거절의 구조 탓이다.
- 주인이 비활성인 것은 계정이 비활성이거나 권한 회수가 진행 중일 때다(`runtime_account_access.ml:545-554`).
- 계정이 지워져도 같다. 삭제는 권한 묶음·Slack 링크·Slack 손님만 지우고 Keeper 기록은 남긴다(`authz_state.ml:663-676`). 그래서 그 Keeper 도 `Owner_disabled` 로 읽힌다(`runtime_account_access.ml:557-570`).
- 계정이 다시 활성이고 회수도 끝나야 기다림이 끝난다. 계정이 계속 비활성이거나 지워졌으면 기다림에 끝이 없다.

고침:

- `grant_keeper` 가 `keeper_subject` 로 신원을 다시 읽지 않는다. 고를 때 받은 신원으로 허락을 적는다(`lane_webhook_ingress_store.ml:342-343` 을 뺀다).
- 허락 표(`keeper_receivers`)를 읽어 본문을 내주는 곳은 `authorized_body` 하나다(`:238-257`, 그 안의 `readers` `:227-236`). 이 함수는 적힌 신원이 지금 신원과 같을 때만 본문을 준다(`:246-250`).
  - 표를 읽는 곳은 그 밖에 `grant_keeper` 가 적힌 신원을 확인하는 고르기 하나 더 있다(`:350-353`). 본문을 내주지 않는다. 코드 검색에서 `keeper_receivers` 는 이 모듈 안에만 있고 모듈 밖에는 없다.
  - 그래서 비활성 동안은 아무도 그 허락으로 읽지 못한다.
  - 다시 활성되면 같은 Keeper 가 읽는다. 지금 다시 활성된 뒤에 일어나는 일과 같다.
  - 허락 표를 보지 않는 본문 읽기(`read_ref`·`read_event_ref`, `:298-319`, Fusion 요약 `patchbay_fusion_brief.ml:131`)는 이 고침과 상관없다.
- 사건을 잃지 않는다. 같은 케이블의 Task·Goal 행이 지금 큐에 들어가는 것과 같아진다.
- 고칠 문서:
  - 위 인터페이스 문서 넷. 비활성 Keeper 도 허락을 가질 수 있고, 읽을 때 막힌다고 쓴다.
  - `patchbay_runtime.mli:222-226` 의 「under who the Keeper is now」. 고를 때의 신원으로 고친다.
  - `give_webhook_body` 주석의 「a Keeper is not woken for a body it cannot read」.

근거:

- `failure_keeps_evidence`. 막힌 받는 쪽의 몫을 소비하지 않는다.
- 비활성은 있던 것을 지우지 않는다. Slack 손님 허락도 주인이 비활성이면 그대로 남는다(`test/test_authz_slack_guest.ml:242-252`).
  - 같은 시험에서 비활성 주인은 손님을 새로 허락하지 못한다. 그것은 주인이 하는 일이다.
  - 웹훅 허락은 주인이 하는 일이 아니다. 운영자 패치가 Keeper 에게 사건을 보내는 일이다. 그래서 1단계는 이 시험과 어긋나지 않는다.
- 게이트 정책. 허락 때의 확인은 본문을 지켜 주는 것 없이 저장소만 세운다.

버린 길:

- 그 받는 쪽에게만 새 사유로 「보내지 않음」. 비활성 동안의 웹훅을 그 Keeper 가 잃는다. 통과 기록 사유가 늘어 GraphQL·대시보드까지 바뀐다.
- 정착 거절. 등록 안 된 받는 쪽과 같은 처리다(`patchbay_runtime.ml:740-744`). 같은 손실이다.

남는 것:

- 비활성 동안 그 Keeper 의 큐가 자란다. 4096 항목에 닿으면 ㅁ 이 되어 저장소가 다시 선다.
- 주인이 곧 다시 활성되면 막힘은 없다. 큐는 다시 활성된 뒤 비워진다.
- 주인이 다시 활성되지 않으면 1단계는 막힘을 늦출 뿐이다.
  - 케이블이 10초마다 보내면 약 11시간, 하루 몇 번이면 몇 해 뒤다.
  - 끝내는 것은 운영자가 그 케이블을 빼는 일이다. 같은 케이블의 Task·Goal 행은 지금도 이렇다.
- 그래도 1단계를 먼저 한다.
  - 지금은 첫 웹훅부터 서고, 주인이 곧 다시 활성되어도 그 사이 다른 받는 쪽의 웹훅이 모두 기다린다.
  - 1단계 뒤 남는 경우는 「다시 활성되지 않는 주인 + 잦은 케이블」 하나다. 그것은 ㅁ 이고, 7장이 잰다.

### 5.3 ㅁ: 큐가 가득 찬 Keeper

- 뿌리에서 고칠 수 없다.
  - 상한은 자원 경계다(4장).
  - 큐를 비우지 않는 것은 Keeper 의 정당한 상태다. 사람이 일시정지했거나 주인이 비활성이다.
- `failure_keeps_evidence` 를 지키며 다른 Keeper 에게 보내는 길은 6.2 뿐이다. 막힌 Keeper 의 몫만 저장소에 남긴다.
- 운영자가 그 Keeper 의 큐 항목을 취소하거나 옮기면 자리가 생겨 머리가 지나간다(`server_dashboard_http_keeper_event_queue_operator_execute.ml:4-20`). 케이블이 그대로면 큐는 다시 찬다.
- 7장이 Keeper 별 큐 항목 수를 한 시간에 한 번 본다. 상한의 4분의 1(1,024 항목)을 넘는 Keeper 가 나오면 사람이 둘을 본다.
  - 큐가 표본마다 늘고 있나. 늘지 않는 큐는 상한에 닿지 않는다.
  - 그 Keeper 에게 보내는 케이블이 있나. 없으면 큐가 차도 패치베이 저장소는 서지 않는다.
- 둘 다 맞으면 6.2 를 쓴다. 상한에 닿기를 기다리지 않는다. 닿았을 때는 이미 저장소가 서 있다.
  - 큐 항목에는 패치베이 말고 다른 사건(커넥터 알림, 일정, 도구 결과)도 든다(`server_keeper_waiting_inventory.ml:352-386`). `pending_count` 는 이것까지 모두 센다(`keeper_event_queue_fleet_projection.ml:118-133`). 어느 사건으로 찼든, 찬 큐는 패치베이 넣기를 거절한다. 그래서 늘고 있는지와 케이블이 있는지를 본다.
  - 10초마다 보내는 케이블 하나라면 1,024 에서 4096 까지 약 8.5시간이다. 한 시간에 한 번 보면 차기 전에 안다.
  - 더 빨리 차면 표본이 놓칠 수 있다. 그때 서는 머리는 7장의 1~3 이 잡는다.
- 큐 항목 수는 운영 상태 경로가 내는 Keeper 큐 요약의 `pending_count` 로 읽는다(`keeper_event_queue_fleet_projection.ml:118-133`, `server_routes_http_runtime_health_fleet.ml:568`).
  - 같은 요약의 `owner_lifecycle` 이 큐가 왜 안 비는지 알려 준다(`Paused_dead`·`Retained_disabled`·`Shutdown_fenced` 등, `:110-116`).
  - 대기 목록(`masc_keeper_waiting_inventory`)의 줄 수는 쓰지 않는다. 같은 종류의 사건을 한 줄로 묶어 센다(`server_keeper_waiting_inventory.ml:352-386`, `:1482`). 큐가 거의 찼어도 몇 줄로 보일 수 있다.
- 누가 어느 화면에서 읽는지는 PR 2 가 본문에 적는다. 지금 있는 길은 운영 상태 경로의 `keeper_event_queue` 머리 하나다(`server_routes_http_runtime.ml:569`). 대시보드는 이 머리를 그리지 않는다. `dashboard/src` 에 이 머리의 필드를 읽는 소스가 없다(2026-12-14 검색).
  - 그래서 PR 2 는 대시보드에 표를 그리는 일과 운영을 맡은 Keeper 의 순회가 경로를 읽는 일 가운데 하나를 정한다. 한 시간 표본 파일을 어디에 두는지도 적는다.

### 5.4 1단계가 바꾸지 않는 것

- 저장소를 걷는 방법(맨 앞에서 선다)과 3장의 약속 넷.
- ㄱ·ㄷ·ㄹ·ㅁ 의 동작. 이것들이 실제로 일어나는지는 7장 측정으로 본다.

## 6. 측정 뒤에 할 수 있는 것

### 6.1 ㄱ: 깨진 줄은 그 줄이 가리킬 수 있는 사건의 증거로만 친다

- 다루는 것은 깨진 줄(`Evidence_incomplete`)뿐이다. 날짜 파일 읽기 오류(`Evidence_read_error`)는 파일을 다시 읽을 수 있게 하는 것이 고침이다.
- 지금 하지 않는 까닭:
  - 반응 장부는 `Preflight_only` 저장소다(`keeper_durable_store.ml:1006`). 부팅은 읽지 않는다.
  - 배포 전 검사(`validate-stores`)는 무효 줄이 하나라도 있으면 시작을 거절한다(`bin/deployment_preflight_helper.ml:1069-1092`, `scripts/check-runtime-deployment-preflight.sh:211`).
  - 그래서 11-04(#48087)처럼 설치가 옛 줄을 깨는 길은 이미 막혔다.
- 남은 길: 돌고 있는 빌드의 쓰기 결함, 충돌로 잘린 줄, 검사 없이 다시 시작한 서버. 이것들이 실제로 일어나는지는 7장이 답한다.
- 할 때의 규칙:
  - 줄에서 읽을 수 있는 사건 이름을 모두 본다. `reaction.post_id` 와 `reaction.transition_source.post_id` 다. 둘이 다르면 줄이 무효가 되므로(`keeper_reaction_ledger_wire.ml:371-377`), 하나만 보면 다른 사건으로 잘못 볼 수 있다.
  - 영수증의 `transition.source` 는 보지 않는다. 여러 출처 전이의 줄은 모두 같은 영수증을 담는다(`keeper_reaction_ledger.ml:594-611`). 그래서 맞는 줄에서도 다른 사건을 가리킨다.
  - 읽은 이름이 모두 이 사건의 post_id 와 다를 때만 이 사건 판단에서 뺀다. 이름을 하나도 못 읽으면 지금처럼 「모름」이다. stimulus_kind 는 비교하지 않는다.
  - 기록 종류가 stimulus 로 읽히는 줄은 세지 않는다. stimulus 줄은 맞는 줄이어도 증거가 되지 않는다(`keeper_reaction_ledger.ml:1238`).
  - #48087 의 줄은 참조를 영수증보다 먼저 푼다(`keeper_reaction_ledger_wire.ml:410-411`, `:442`). 그래서 그 줄의 참조는 읽혔다.
- 같이 바뀌는 것:
  - `source_in_snapshot` 은 transfer 의 `source_finished_result` 도 쓴다(`keeper_reaction_ledger.ml:1478-1492`). 둘 다 바뀐다.
  - 배포 전 검사 주석(`keeper_durable_store.ml:841-842`)의 「its verdict is the one those wakes get」도 고친다.

### 6.2 Keeper 별로 붙잡기

뿌리에서 고칠 수 없는 원인을 위한 것이다. 지금 아는 것은 ㅁ 이다. ㄹ 가운데 한 Keeper 의 파일이 깨지는 일을 막을 수 없을 때도 쓴다. 7장이 부를 때 따로 RFC 로 쓴다. 지금 아는 모양과, 29차 리뷰가 짚은 반드시 같이 할 일을 적어 둔다.

- 모양: 회차는 메모리에 거절한 Keeper 집합 `refusing` 을 둔다. 뒤 행은 `refusing` 에게 갈 효과만 남기고 나머지를 보낸다. 회차가 끝나면 버린다. Goal 생산자의 `held` 는 붙잡은 까닭이라 이름을 달리한다.
- 약속 3 을 약하게 쓴다: 「행을 남긴 회차에 그 행의 받는 쪽이었던 Keeper 에게는 저장소 순서를 지킨다.」
  - 회차마다 계획을 새로 세우므로 뒤 회차에 받는 쪽이 바뀔 수 있다. 그룹 재선택(`dispatch_one`·`quorum`), 나중에 열리는 gate, 나중에 풀리는 Task 링크(`Awaiting_index`), 주인 판정, 패치 수정이 그렇다.
  - 예: 그룹 G={A,B}, `dispatch_one`. N 회차에 r1 은 A, r2 는 B 로 간다. A 가 r1 을 거절해 `refusing={A}`, r2 는 B 가 받는다. N+1 회차에 A 가 턴 중이라 r1 이 B 로 간다. B 는 r2 를 r1 보다 먼저 받았다.
- 거절한 Keeper 는 사건을 받지 못해 idle 로 남는다. `dispatch_one` 은 idle 구성원부터 고르므로, 새 행의 약 1/(idle 수) 가 그에게 가서 기다린다.
- 붙잡은 몫은 저장소에 남는다. 큐를 비우지 않는 Keeper 에게 잦은 케이블이 이어지면 이번엔 저장소가 자란다. 그 RFC 는 이 크기를 다룬다.
- 걷기:
  - `accept` 의 답을 닫힌 합으로 바꾼다: 끝남 / 이 Keeper 들 때문에 남김 / 회차 멈춤.
  - 걷기는 명시적 sequence cursor 를 들고 간다.
  - 웹훅 drain 의 「다른 drainer 가 이미 처리했나」 판정을 「그 행이 아직 미처리인가(`accepted=0 AND receipt=?`)」로 바꾼다. 지금처럼 머리를 다시 읽으면 남긴 행을 지난 뒤 한 회차 안에서 끝없이 처음부터 돈다.
  - 한 회차는 저장소 스냅숏 하나만 읽는다. 지금 Task 걷기는 단계마다 backlog 전체를 읽어, 남은 행 n 개에 O(n²) 이다.
- 남은 행의 Keeper 아닌 효과도 회차마다 다시 돈다: Add-on refresh, `Withheld_*`·`Passed_on` 기록, Add-on act, Fusion. 「이미 한 효과」 메모리가 이것까지 덮어야 한다. 덮지 않으면 기록 줄 수가 붙잡힌 날수에 비례해 는다.
- 그 메모리의 키는 Keeper 이름과 trace id 를 함께 쓴다. 같은 이름으로 다시 선언된 Keeper 를 구분해야 한다.
- Goal 생산자는 커서, Goal 별 메모리, `held` 를 들고 있다(`patchbay_goal_producer.ml:35-42`). 붙잡은 행을 넘기려면 계산한 신호까지 들고 있어야 한다. 따로 정한다.

## 7. 측정과 판정

이 RFC 는 코드 읽기에서 나왔다. 새 엔진(#59419)은 2026-12-14 에 병합됐고, 그 뒤로 이 측정을 한 적은 없다. 재는 것은 「저장소 머리가 오래 서서 다른 받는 쪽의 사건이 늦었나」다. 뒤에 아무 행도 없는 머리는 아무도 늦게 하지 않는다.

PR 1 과 PR 2 가 모두 배포된 날부터 14일을 센다. 표본은 PR 2 가 있어야 적히기 때문이다. 읽기만 하는 스크립트가 다음을 읽는다.

- 통과 기록: 시각, 받는 쪽 이름, 사건 봉투, 결과(`patchbay_passage.mli:62-86`).
- 웹훅 수신 저장소의 `observations`: `sequence` 와 도착 시각 `at`.
- Goal 장부 행의 시각.
- Task backlog 표본: 1분마다 대기 중인 행의 `sequence`, 사건 id, `observed_at` 만 적는다(`patchbay_task_input.ml:39`, `:151`, `patchbay_runtime.ml:1899-1914`). 행은 확인되면 지워지므로(`workspace_patchbay_task_outbox.ml:20-28`) 대기 중에 적어야 한다.
  - 읽는 곳은 작업 공간의 `tasks/backlog.json` 원본이다(`workspace_utils_paths_backend.ml:46-48`, `:84`). 공개 읽기는 Submitted·Completed 행만 남겨(`patchbay_task_input.ml:19-21`, `:200-205`) Claimed·Started·Cancelled 머리를 못 본다.
  - `canonical_details` 는 옮겨 적지 않는다.
- Keeper 큐 요약: 한 시간에 한 번 Keeper 별 `pending_count`, `owner_lifecycle`, `counts_complete`, `read_errors` 를 적는다(5.3).
  - 큐를 못 읽으면 `pending_count` 가 0 으로 나온다(`keeper_event_queue_fleet_projection.ml:142-151`). `counts_complete` 가 거짓인 표본은 0 으로 세지 않는다. 그 Keeper 는 ㄹ 후보다.

통과 기록의 보존 일수는 빌드에 들어 있는 `config/runtime.toml` 의 `maintenance.jsonl_retention_days` 다(30일, `:255`, `shipped_runtime_toml.ml:9-19`). 환경 변수 `MASC_JSONL_RETENTION_DAYS` 가 있으면 그 값을 쓴다(`env_config_runtime_services.ml:80-91`). 측정 전에 운영 서버의 환경 변수를 보고, 쓰이는 값이 14일 이상인지 본다.

줄을 저장소에 잇는 법:

- 웹훅 수신 저장소의 행은 `Patchbay_signal.is_webhook_event_id` 가 알아보는 사건 id 를 갖는다(`patchbay_signal.mli:122-123`). 「webhook:」 뒤에 SHA-256 16진수가 붙은 꼴이다(`patchbay_signal.ml:173-179`). 스크립트는 이 판정을 그대로 쓴다.
- Task outbox 의 행은 봉투 출처가 `Mod_tasks`·`Mod_verifier` 이고, Goal 장부의 행은 `Mod_goal` 이다(`patchbay_producer.ml:117-133`, `:163-169`).
- 나머지 줄은 저장소 셋에 들지 않는다. Add-on·Fusion host 가 다시 내는 신호와 일정이 그렇다(1.1). 따로 센다.
- 봉투의 출처는 저장소가 아니다. 웹훅은 설치마다, Goal 은 Goal 마다 다르다. 그래서 「같은 출처」가 아니라 「같은 저장소」로 센다.

세는 법:

1. 선 머리: 저장소 셋 가운데 하나의 사건 H 가 다음을 모두 맞춘다.
   - H 의 줄이 회차마다 되풀이된다. 저장소는 머리에서 서므로, 되풀이되는 사건은 그 저장소의 머리다.
   - 첫 줄과 마지막 줄 사이가 3분을 넘는다. 유지 보수 회차 둘을 넘게 기다렸다는 뜻이다.
   - 되풀이된 줄 가운데 `Refused` 가 하나 이상 있다. 없으면 받은 뒤 확인이 실패했거나, 서버가 다시 시작해 같은 행을 다시 돈 것이다. 이 경우는 따로 센다. 2 에서 사람이 사유를 읽어 정착 거절뿐인 H 도 여기로 옮겨 센다.
   - 회차는 줄의 `at` 으로 묶는다. 한 회차는 시각을 한 번 정하고 모든 줄에 쓴다(`patchbay_runtime.ml:1532`, `:1573`, `:940`).
   - 막힌 구간은 H 의 첫 줄부터 마지막 줄까지다. 끝은 받는 쪽이 아니라 H 로 정한다. 회차마다 계획을 새로 세워 받는 쪽이 바뀔 수 있기 때문이다(`patchbay_runtime.ml:1525-1531`).
   - 케이블을 빼 H 의 효과가 없어지면 H 는 줄 없이 지나간다(`patchbay_runtime.ml:1572-1582`). 그때 끝은 한 회차쯤 이르게 잡힌다. 3분 판단에는 영향이 작다.
2. 막은 받는 쪽: H 의 회차마다 `Refused` 줄을 남긴 받는 쪽과 그 사유다.
   - 줄은 재시도 거절과 정착 거절을 가르지 않는다. 행을 남긴 회차는 정착 거절도 다시 적는다(1.3).
   - 그래서 스크립트는 목록만 낸다. 어느 받는 쪽이 머리를 세웠는지는 사람이 사유를 읽어 정한다.
3. 늦은 사건: 같은 저장소에서 H 뒤에 있던 사건 가운데, 2 의 받는 쪽이 아닌 받는 쪽에게 `Delivered` 인 줄이 있는 사건이다.
   - 받는 쪽은 Keeper·Add-on·Fusion 이다. `Cable_end`(Gate·Switch 의 잭, 또는 받는 쪽을 고르기 전에 멈춤)는 받는 쪽이 아니다(`patchbay_passage.mli:7-21`).
   - 줄이 없거나 「보내지 않음」뿐인 사건은 뺀다. 기다린 받는 쪽이 없다. 효과가 없으면 줄도 없다(`patchbay_runtime.ml:934-954`).
   - 웹훅: `sequence` 가 H 보다 크고 `at` 이 막힌 구간이 끝나기 전인 행. H 의 첫 줄보다 먼저 들어온 행도 H 뒤에서 기다렸다. 늦음은 그 사건의 첫 줄 시각에서 `at` 을 뺀 값이다.
   - Goal: 장부에서 H 뒤에 있고 장부 시각이 막힌 구간이 끝나기 전인 행. 늦음은 첫 줄 시각에서 장부 시각을 뺀 값이다.
   - Task: 표본에서 H 가 머리였을 때 그 뒤에 있던 행. 늦음은 첫 줄 시각에서 `observed_at` 을 뺀 값이다.
   - 스크립트는 사건마다 늦음을 낸다. 문턱은 두지 않는다. 막힌 구간 끝 무렵에 들어온 사건은 조금만 늦는다.
4. 가르기: 사람이 2 의 사유를 읽는다.
   - 사유가 그 Keeper 에게만 해당하면 Keeper 로컬이다. 장부, 큐 파일, 큐 상한, 주인 비활성이 그렇다.
   - 영역 판정을 못 읽음, 디스크 가득처럼 모두에게 해당하면 모두의 실패다.
   - 다른 저장소의 `Delivered` 줄로 가르지 않는다. 영역 판정을 못 읽어도 Task outbox 는 계속 보내기 때문이다(2장).
5. 줄 없는 막힘: 3분 넘게 늦은 사건이 있는데 그 앞에 1 의 선 머리가 없으면 따로 센다.
   - 웹훅·Goal 은 3 처럼 도착 시각으로, Task 는 표본의 머리 나이로 찾는다.
   - 서버 재시작, 패치를 못 읽음(`patchbay_runtime.ml:1508-1518`), 계획 예외, 깨진 머리 행(`lane_webhook_ingress_store.ml:152-166`)이 여기에 든다.
   - 회차 하나가 몇 분 걸리는 느린 머리도 여기에 든다. H 의 줄이 한 번뿐이라 1 이 못 잡는다. 예를 들면 받는 Keeper 의 넣기 잠금을 기다리거나(`keeper_shutdown_intake_fence.ml:186-189`), 큰 큐를 통째로 다시 쓰는 경우다(`keeper_event_queue_persistence.ml:243-260`).
   - 줄을 쓰지 못한 막힘도 여기에 든다(1.3). 디스크가 차면 그렇다. 이때는 2 의 사유가 없어 서버 로그를 읽어야 한다.
6. 큐 항목 수: 한 시간에 한 번 Keeper 별 `pending_count` 와 `owner_lifecycle` 을 적는다. ㅁ 이 다가오는지 본다.

막힘이 잦아 사람이 읽기 어려우면, 통과 기록의 `Refused` 에 거절 종류와 까닭 종류를 닫힌 합으로 더하는 일을 먼저 한다. 이것은 판단에 쓰는 입력이다. 막힘을 고치지 않는다(4장).

3분·14일·1,024 항목은 사람이 판단할 때 쓰는 기준이다. 코드의 게이트가 아니다. 스크립트는 이 값을 인자로 받는다. 14일 결과는 그 결과로 여는 다음 PR 본문에 적는다. 6.1·6.2 를 쓰는 PR, 또는 이 RFC 를 닫는 PR 이다. 저장소에는 넣지 않는다.

판정:

- Keeper 로컬 막힘 때문에 3 의 늦은 사건이 하나라도 생겼으면, 그 원인을 찾는다.
  - 뿌리에서 고칠 수 있으면 고친다. ㄱ 의 깨진 줄이면 6.1 이다. ㄹ 의 한 Keeper 파일이면 깨진 까닭부터 찾는다.
  - 뿌리에서 고칠 수 없으면 6.2 를 쓴다. ㅁ 이 그렇다.
- 어느 Keeper 의 큐가 1,024 항목을 넘으면 5.3 의 둘을 보고 6.2 를 쓸지 정한다.
- 5 의 줄 없는 막힘이 나오면 그 원인을 따로 찾는다. 거절이 아닌 막힘이라 6.2 로는 풀리지 않는다.
- 14일 동안 Keeper 로컬 막힘도, 1,024 를 넘는 큐도, 줄 없는 막힘도 없으면 6.1·6.2 모두 쓰지 않는다.

자신감:

- Keeper 하나의 오래 가는 재시도 거절이 저장소 전체를 세운다: 0.9. 저장소 셋의 코드 경로를 끝까지 읽었다. 실행해서 확인하지는 않았다.
- ㄴ 이 그런 거절을 만든다: 0.9. 같은 회차의 두 판정이 다른 답을 내는 것을 코드로 확인했다. 운영에서는 재지 않았다.
- 1단계의 고침이 본문을 새로 드러내지 않는다: 0.9. 허락 표를 읽어 본문을 내주는 곳이 하나이고, 그곳이 지금 신원을 다시 확인한다.
- ㅁ 이 14일 안에 운영에서 생긴다: 0.1. 큐를 비우지 않는 Keeper 에게 잦은 케이블이 이어져야 생긴다.
- 1단계 뒤 6.2 가 필요 없다: 0.6. ㄱ 은 배포 전 검사가, ㄹ 은 대부분 모두의 실패로 걸러진다. ㅁ 은 쓰임새에 달렸다.

## 8. 순서

| PR | 내용 | 확인 |
|---|---|---|
| 1 | 5.2 ㄴ 의 고침. 곧바로 서는 막힘을 없앤다. 다시 활성되지 않는 주인의 Keeper 는 ㅁ 으로 남는다 | 시험: 주인이 비활성인 Keeper 에게 운영자 패치 직접 케이블로 웹훅이 온다. 허락이 적히고 그 Keeper 의 큐에 들어가며, 같은 저장소의 다음 행이 다른 Keeper 에게 간다. 그 Keeper 의 본문 읽기는 주인이 다시 활성된 뒤에만 된다 |
| 2 | 집계 스크립트와 표본 둘 | 7장. Task backlog 표본(1분)과 Keeper 큐 요약(1시간)을 적고, 통과 기록·웹훅 수신 저장소·Goal 장부와 잇는다. 모두 읽기만 한다. PR 1·2 가 모두 배포된 날부터 14일을 재고, 결과는 다음 PR 본문에 적는다 |

- PR 1 은 저장된 데이터의 모양을 바꾸지 않는다. 옮길 데이터도 없다.
- PR 1 은 인자 이름과 설명도 같이 고친다. `grant_keeper` 의 `expected_principal`(`lane_webhook_ingress_store.ml:321`)과 `.mli:33-35` 의 「currently active identity must match」 는 지금은 「지금 활성인 신원」을 뜻한다. 고친 뒤에는 「고를 때의 신원」이 되므로 이름과 설명을 그 뜻에 맞춘다(context-reviewer, Board `c-9654b559f5d29a6705ea421eff4bdd83`).

## 9. 위험

- 주인이 비활성인 동안 그 Keeper 의 큐가 자란다. 큐에 넣을 때마다 큐 전체를 다시 쓰므로, 웹훅이 잦으면 쓰기 비용도 커진다.
- 그 큐가 4096 항목에 닿으면 ㅁ 이 된다. 주인 계정이 지워진 Keeper 도 같다. 운영자가 케이블을 뺄 때까지 자란다.
- 측정이 못 보는 것이 있다. 통과 기록 줄을 쓰지 못하면 막은 받는 쪽을 알 수 없다(7장 5).
- 1단계는 ㄱ·ㄷ·ㄹ·ㅁ 로 생기는 막힘을 그대로 둔다. 7장이 이것을 센다.

## 10. 정할 것

- ㄴ 을 5.2 대로 고치는 것. 다른 두 길(새 사유로 보내지 않음, 정착 거절)은 그 Keeper 의 사건을 잃어 버렸다.
- 1단계를 6.2 판단보다 먼저 하는 것. 다시 활성되지 않는 주인에게 잦은 케이블이 이어진 경우는 막힘이 늦게 올 뿐이다. 그 경우는 운영자가 케이블을 빼거나 6.2 가 다룬다.
- 7장의 기준: 3분, 14일, 큐 1,024 항목(넘으면 사람이 5.3 의 둘을 본다), 「원인부터 고치고 6.2 는 뿌리에서 못 고칠 때만」.
- 주인 계정이 지워진 Keeper 로 가는 운영자 패치 직접 케이블을 운영자에게 보여 주는 일. 그 Keeper 는 다시 활성되지 않으므로 1단계 뒤에도 큐가 자라 ㅁ 이 된다(9장). 끝내는 것은 운영자가 그 케이블을 빼는 일이라, 운영자가 어느 케이블인지 찾을 수 있어야 한다. PR 2 의 표본에 그 Keeper 로 가는 직접 케이블을 적을지, 따로 보일지는 PR 2 에서 정한다.
- 허락 표(`keeper_receivers`)와 관찰 표(`observations`)의 보존 창. 지금은 그 Keeper 의 행이 저장소 머리에서 멈춰 있어 큐로 쌓이지 않는다. 1단계 뒤 다시 활성되지 않는 Keeper 에는 허락 행과 큐 행이 함께 쌓인다. 큐는 4096 에서 멈추지만 두 표에는 지우는 문이 없다(`lane_webhook_ingress_store.ml` 에 SQL `DELETE` 가 없다, 2026-12-14 검색). 보존 창은 6.2 나 뒤따르는 RFC 에서 정한다(context-reviewer, Board `c-9654b559f5d29a6705ea421eff4bdd83`).
