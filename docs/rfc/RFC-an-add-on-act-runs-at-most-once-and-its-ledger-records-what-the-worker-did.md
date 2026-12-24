---
rfc: "an-add-on-act-runs-at-most-once-and-its-ledger-records-what-the-worker-did"
title: "Add-on 동작 한 건은 많아야 한 번 돌고, 장부는 워커가 한 일을 적는다 — 영수증과 장부의 판정을 Rocq 로 증명한다"
status: Draft
created: 2026-12-17
updated: 2026-12-23
author: claude
related: ["a-patch-cable-runs-a-named-keeper-walk", "the-radio-station-core-runs-in-ocaml-on-a-rocq-proved-channel-state"]
---

# RFC: Add-on 동작 한 건은 많아야 한 번 돌고, 장부는 워커가 한 일을 적는다

## 0. 요약

패치 케이블이 Add-on 에게 동작을 시키면 기록 두 개가 그 한 건을 지킨다. Lane 이 쓰는 영수증과 패치베이가 쓰는 장부다. 둘이 함께 지키는 약속은 이것이다.

> 요청 하나는 워커에서 많아야 한 번 돈다. 장부에 적힌 결과는 워커가 한 일과 같다.

「많아야 한 번」이다. 「반드시 한 번」이 아니다. 한 번도 돌지 않고 닫히는 동작을 이 약속은 막지 않는다(§5.4).

이 RFC 를 쓸 때 이 약속은 Lane 쪽 함수 넷과 패치베이 쪽 소스 둘(`patchbay_addon_chain.ml`, `patchbay_addon_driver.ml`)에 나뉘어 있었고, 증명이 없었다. 패치베이 쪽 소스 둘은 2026-12-08 에 생겼고, 12-14 까지 커밋 9개가 더 고쳤다.

이 RFC 는 영수증과 장부의 규칙을 Rocq 표 둘로 쓰고, 두 표를 함께 놓고 약속을 증명한다. 그리고 Rocq 가 표에서 만들어 낸 OCaml 함수를 제품이 부르게 한다.

- 실험은 끝났다. 1층이 두 묶음을 저장소에 넣었고 2층이 장부 묶음을 고쳤다. 정리 39개가 저장소의 검증 이미지에서 공리 없이 닫힌다(§3.4). §3.2 표의 정리가 36개, 전제를 깼을 때의 반례가 3개다(§3.3).
- 3층부터 패치베이 장부가, 4층부터 Lane 영수증이 뽑은 함수를 부른다(§4.1, §4.2).
- 5층이 장부를 여는 판단까지 표로 옮겼다. 같은 사건이 몇 번을 다시 와도 장부를 여는 패스는 하나라는 것이 전제에서 정리가 됐다(§3.2 의 J7). 그 패스만 Act 를 보내는 것은 driver 의 `match` 하나이고 시험이 지킨다.
- 증명을 쓰다가 제품이 지키는지 확인하지 못한 전제 둘을 찾았다. 둘 다 코드를 읽어 찾았다.
  - 열린 장부가 가리키는 영수증이 지워질 수 있다(§5.2). 2층이 고쳤다. 고치기 전에는 워커가 돈 요청의 기록이 지워진 뒤에 읽은 장부가 「워커에 닿지 않음」으로 닫혔다. 그 순서를 진짜 Lane 과 설정 패스로 만드는 시험으로 재현했다(§5.2). 고친 뒤에는 그 읽기가 「결과 모름」으로 닫힌다. 그 요청의 완료 신호가 나가지 않는 것은 그대로다.
    - 2층 뒤에도 같은 거짓이 적히는 길이 둘 남아 있었다. 지워진 기록이 다시 쓰이는 길과, 설치 전 검사가 영수증만 지우라고 안내하는 길이다. 네 층을 넣은 뒤에 둘을 고쳤다(§5.2).
  - 다른 도메인에서 Act 를 보내다 취소되면 Lane 이 받기 전에 장부가 읽힐 수 있다(§5.3). 다른 도메인에서 Act 를 보내는 길은 찾지 못했다. 고친 것은 없다.
- 일정이 시킨 동작은 워커가 바뀌어도 남는다. 그 동작이 다음에 어디로 가는지도 Lane 쪽 묶음의 함수가 정한다(§3.6, 2026-12-23).
- 플러그인 작성자가 쓰는 공통 증명 틀은 이 RFC 에서 만들지 않는다(§8.1). 증명이 없는 Add-on 을 막는 Gate 도 만들지 않는다(§5.1).

계기는 운영자 제안(2026-12-17)이다. 플러그인·Lane·Patchbay 에 꽂는 Rack 형식에 기본 Rocq 증명 틀을 두고 SDK 처럼 쓰자는 제안이다. 이 RFC 는 틀을 먼저 만들지 않는다. 호스트가 이미 하는 약속 하나를 골라 끝까지 증명한다.

이 문서에서 쓰는 말이다.

| 말 | 뜻 |
|---|---|
| 동작 | 패치 케이블이 Add-on 의 `in.act` 잭으로 보내 시키는 일 |
| 요청 | 동작 한 건. `patchbay:<64hex>` 꼴 id 하나를 가진다 |
| 워커 | Add-on 패키지를 돌리는 프로세스. Lane 이 부른다. 이 문서는 요청을 실제로 하는 쪽을 모두 워커라고 부른다. webhook 포트가 선언한 동작은 패키지의 워커가 하지 않는다. 호스트가 HTTP POST 를 보낸다(`Host_webhook`). Lane 이 워커를 부르는 자리에서 똑같이 한 번 보낸다 |
| 인스턴스 | Add-on 설치 하나가 Lane 에 붙은 것 하나(`instance_id`) |
| 영수증 | Lane 이 요청마다 남기는 파일(`Lane_addon_action.receipt`) |
| 장부 | 패치베이가 요청마다 남기는 파일(`Patchbay_addon_chain.chain_receipt`). 코드는 이것도 receipt 라고 부른다 |
| 신호 | 동작이 confirmed 로 끝났을 때 패치베이가 내는 `action_completed` 사건 |

## 1. 지금 구조

기준은 `origin/main` `dc4bf5f7173` 다. 이 절은 그 커밋의 구조를 적는다. 이 문서의 줄 번호는 모두 그 커밋의 것이다. 3층이 §1.3 의 장부 함수 넷과 driver 의 `advance` 를 §4.1 모양으로 바꾸고 `mark_dispatched_to_worker` 를 지웠다. 2층이 Lane 의 `retained_action` 이 답하는 값과 `remove_superseded` 가 폴더를 지우는 조건을 바꿨다(§5.2). 4층이 §1.2 의 네 함수가 영수증의 상태를 정하는 식을 §4.2 모양으로 바꿨다. 5층이 장부를 여는 `acquire_dispatch` 를 §4.1 모양으로 바꿨다.

### 1.1 동작 한 건이 지나는 길

1. 케이블이 `in.act` 잭으로 사건을 보낸다. `Patchbay_addon_host.dispatch_act` 가 받는다(`lib/patchbay_runtime.ml:1248`).
2. 호스트가 장부를 연다. `acquire_dispatch` 가 `Preparing_dispatch` 를 쓴다(`lib/patchbay_addon/patchbay_addon_chain.ml:803`).
3. 호스트가 Lane 에 Act 를 보낸다. `admit_action` 이 영수증 `Queued` 를 저장한 뒤 워커의 큐에 넣는다(`lib/lane_addon/lane_addon_runtime.ml:5206`).
4. 워커 루프가 큐에서 꺼내 `perform_action` 을 돈다(`lane_addon_runtime.ml:1386`). `Running` 을 저장하고, 워커를 부르고(`:1404`. webhook 동작이면 호스트가 POST 를 보낸다, `:1406`), 결과와 증거를 저장하고, 끝 상태를 저장한다.
5. 끝 상태가 디스크에 놓이면 Lane 이 관찰자를 부른다(`lane_addon_runtime.ml:1280`). 패치베이의 `on_addon_action_settled` 가 그 요청의 장부를 다시 읽게 한다(`lib/patchbay_runtime.ml:2630`).
6. 장부는 Lane 영수증을 읽어 결과를 적는다. confirmed 면 신호를 내고 장부를 닫는다(`lib/patchbay_addon_host.ml:114`).
7. 서버가 다시 시작하면 열린 장부를 한 번씩 읽어 닫는다(`lib/server/server_bootstrap_maintenance.ml:528`). 동작을 다시 보내지 않는다.

### 1.2 Lane 영수증

상태는 다섯이다. `Queued`, `Running`, `Confirmed`, `Failed_before_effect`, `Outcome_unknown`(`lib/lane_addon/lane_addon_action.ml`). 뒤의 셋이 끝난 상태다.

상태를 정하는 자리는 `lib/lane_addon/lane_addon_runtime.ml` 의 네 함수에 13곳 있다.

| 함수 | 줄 | 정하는 것 |
|---|---|---|
| `admit_action` | 5206~5291 | 앞 영수증이 있으면 요청자와 입력을 견줘 그 영수증을 돌려주거나 거절한다. 없으면 `Queued` 를 저장한다(5253). 저장하는 사이 워커가 물러났으면 `Failed_before_effect`(5258) |
| `perform_action` | 1386~1464 | `Running`(1389). 그 저장이 실패하면 `Failed_before_effect`(1392)이고 워커를 부르지 않는다. 답이 없거나 틀리면 `Outcome_unknown`(1412). 답을 받아도 증거를 저장하기 전에는 `Outcome_unknown`(1415). 증거까지 저장하면 패키지가 말한 상태(1435~1438). 마지막 저장이 실패하면 `Outcome_unknown`(1448) |
| `finalize_actions` | 1287~1321 | 워커가 끝날 때 하던 요청이 `Queued` 였으면 `Failed_before_effect`(1306), 그 밖이면 `Outcome_unknown`(1310). 큐에 남은 요청은 `Failed_before_effect`(1318) |
| `retained_action_unlocked` | 5143~5168 | 읽을 때 주인 워커가 없으면 `Running` 은 `Outcome_unknown`(5161), `Queued` 는 `Failed_before_effect`(5163) |

### 1.3 패치베이 장부

단계는 넷이다(`lib/patchbay_addon/patchbay_addon_chain.ml`).

| 단계 | 뜻 |
|---|---|
| `Preparing_dispatch` | 장부를 열었다. Lane 이 요청을 받았는지 아직 적지 않았다 |
| `Dispatched_to_worker` | Lane 이 요청을 쥐고 있다고 읽었다 |
| `Settled_pending_emit` | 결과를 적었다. 아직 닫지 않았다 |
| `Emitted` | 닫았다 |

결과는 둘이다. `Action_confirmed` 는 결과의 digest 를 갖고, `Action_aborted` 는 사유 문자열을 갖는다.

| 함수 | 줄 | 정하는 것 |
|---|---|---|
| `acquire_dispatch` | 803 | 장부가 없으면 `Preparing_dispatch` 를 쓰고 보내도 된다고 답한다. 있으면 그 단계를 알려 준다. patch·케이블·Add-on·동작·주제·입력이 다르면 거절한다 |
| `settle_from_worker_state` | 933 | Lane 영수증을 읽은 값으로 단계를 옮긴다 |
| `abort_before_worker` | 887 | 워커에 닿기 전에 그만둔 요청에 결과를 적는다 |
| `mark_emitted` | 969 | 결과가 적힌 장부를 닫는다 |
| `owed_step` | 1007 | 열린 장부가 다음에 할 일을 고른다 |
| `advance`, `send` (`patchbay_addon_driver.ml`) | 57, 126 | 할 일에 따라 Lane 을 읽거나 Act 를 보낸다. Lane 에 영수증이 없을 때 무엇을 적을지도 여기서 정한다 |

`mark_dispatched_to_worker`(868)는 제품에서 부르는 곳이 없다. 시험만 부른다.

### 1.4 영수증과 장부를 묶는 것

- 호스트는 `ledger_mutex` 하나를 쥐고 장부를 쓴다(`lib/patchbay_addon_host.ml:17`). 장부를 옮기려고 Lane 을 읽을 때도, Act 를 보내는 동안에도 쥐고 있다(`:176`, `:221`). 신호를 낼 때는 놓는다. 잠금 없이 장부를 읽기만 하는 곳이 셋 있다(`:205`, `:324`, `lib/patchbay_addon_evidence.ml:21`).
- Lane 은 `action_mutex` 를 쥐고 영수증을 읽고 쓴다. 읽기 전에 덜 끝난 저장을 먼저 마친다(`repair_action_unlocked`, `lane_addon_runtime.ml:5146`).
- 두 잠금은 서로 다른 모듈에 있다. 영수증과 장부가 함께 맞는지는 어느 한쪽 코드만 읽어서는 알 수 없다.

### 1.5 이 길을 고친 이력

- 장부는 #57920, driver 와 호스트는 #57952 에서 생겼다(둘 다 12-08). 그 뒤 12-14 까지 장부와 driver 를 고친 커밋은 9개다. 그중 이름만 바꾼 것이 둘(#58034, #58082)이다.
- #58562(12-12)는 Lane 이 받지 않은 요청만 다시 고르게 했다. Lane 은 잠금을 쥐고 영수증을 찾아본 뒤에만 워커가 없다고 답한다.
- #58563(12-12)은 Lane 이 결과를 저장하는 동안 다른 읽기가 그 요청을 `Outcome_unknown` 으로 닫지 못하게 했다. 영수증과 장부를 맞추는 동안 동작을 다시 보내지 않게도 했다.
- #59419(12-14)는 패치베이 엔진이 사건 사이에 상태를 들지 않게 바꿨다. 확정된 결과를 다시 확인하는 `patchbay_addon_evidence.ml` 도 이때 생겼다.

### 1.6 시험

`test/test_patchbay_addon_act.ml`(827줄), `test/patchbay_addon/test_patchbay_addon.ml`(1,188줄), `test/test_lane_addon.ml`(2,893줄)이 이 길을 본다. 시험은 고른 순서를 돌려 본다. 가능한 모든 순서를 다루지는 않는다.

## 2. 지킬 규칙

Lane 영수증.

| | 규칙 |
|---|---|
| L1 | 영수증이 있는 요청은 새로 받지 않는다 |
| L2 | 끝난 영수증은 바뀌지 않는다 |
| L3 | 영수증은 앞으로만 간다. `Queued` → `Running` → 끝 |
| L4 | 영수증 하나에 워커는 많아야 한 번 불린다. 부르는 때는 `Running` 을 저장한 직후뿐이다 |
| L5 | `Confirmed` 로 끝났으면 워커가 한 번 불렸고 패키지가 confirmed 라고 답했다 |
| L6 | `Failed_before_effect` 로 끝났으면 워커가 불리지 않았거나 패키지가 그렇게 답했다 |
| L7 | 주인 워커가 없어진 영수증은 다시 불리지 않는다. 열려 있던 영수증은 모두 끝난다 |

패치베이 장부.

| | 규칙 |
|---|---|
| C1 | 장부는 앞으로만 간다 |
| C2 | 한 번 적힌 결과는 바뀌지 않는다. 다른 결과가 오면 거절한다 |
| C3 | confirmed 결과는 confirmed 로 읽힌 Lane 영수증에서만 온다. 워커에 닿기 전에 그만둔 요청은 confirmed 가 되지 않는다 |
| C4 | 신호를 빚지는 것은 confirmed 가 적히고 아직 닫히지 않은 장부뿐이다. 닫힌 장부는 빚진 것이 없다 |
| C5 | Lane 에 영수증이 없으면 장부에 confirmed 가 적히지 않는다. Lane 에서 그 영수증을 본 적 있는 장부에는 「결과 모름」이 적힌다. 본 적 없는 장부는 인스턴스의 기록이 남아 있으면 「워커에 닿지 않음」이, 기록도 없으면 「결과 모름」이 적힌다 |
| C6 | 장부가 없는 요청만 장부를 열고 Act 를 보낸다. 장부가 있으면 그 장부를 이어 간다. 그 장부가 다른 동작을 청한 것이면 거절하고 아무것도 보내지 않는다. 호스트는 있던 장부를 그 장부의 동작에 맞춰 마저 옮긴다 |

영수증과 장부를 이으면.

| | 규칙 |
|---|---|
| J1 | 요청 하나에 워커는 많아야 한 번 돈다 |
| J2 | 장부에 confirmed 가 적혔으면 워커는 정확히 한 번 돌았다. Lane 영수증은 `Confirmed` 이거나, 그 뒤에 인스턴스의 기록과 함께 지워졌다. 장부의 digest 는 그 영수증에서 읽은 값이다 |
| J3 | 장부가 「워커에 닿지 않음」으로 적혔으면 Lane 은 그 요청을 받은 적이 없고 워커는 한 번도 돌지 않았다. 인스턴스의 기록이 지워진 뒤에 읽은 장부도 그렇다 |
| J4 | 장부에 적힌 결과는 어떤 순서에서도 바뀌지 않는다. 전제를 깬 순서에서도 그렇다 |
| J5 | 재시작 뒤 읽기 한 번과 닫기 한 번이면 그 장부는 닫힌다 |
| J6 | 워커가 돈 요청의 기록이 지워진 뒤에 읽은 장부는 「결과 모름」으로 닫힌다. confirmed 로 끝난 요청이어도 신호는 나가지 않는다 |
| J7 | 같은 사건이 몇 번을 다시 와도 Act 를 보내는 패스는 많아야 하나다. 워커는 많아야 한 번 돌고, 장부에 confirmed 가 적혔으면 정확히 한 번 돌았다 |

## 3. 판단 모델

### 3.1 표 둘과 이은 모델

Lane 표 `next` 다. 빈칸은 영수증을 그대로 둔다.

| 상태 | `Dispatch_recorded` | `Dispatch_record_failed` | `Package_answered s` | `Result_not_kept` | `Owner_gone` | `Withdrawn` |
|---|---|---|---|---|---|---|
| `Queued` | `Running`. 이때만 워커를 부른다 | `Failed_before_effect` | | | `Failed_before_effect` | `Failed_before_effect` |
| `Running` | | | `s` 가 말한 상태 | `Outcome_unknown` | `Outcome_unknown` | |
| 끝난 상태 | | | | | | |

사건이 생기는 자리는 다음과 같다.

| 사건 | 제품의 자리 |
|---|---|
| `Dispatch_recorded` | `perform_action` 이 `Running` 을 저장했다 |
| `Dispatch_record_failed` | 그 저장이 실패했다 |
| `Package_answered s` | 패키지의 결과, 증거, 영수증을 모두 저장했다. webhook 동작은 저장할 증거가 없다(1428~1430) |
| `Result_not_kept` | 답이 없거나 틀렸다. 또는 증거나 영수증을 저장하지 못했다 |
| `Owner_gone` | 워커가 끝났다(`finalize_actions`). `Queued` 를 저장하는 사이 워커가 물러났다(`admit_action`, 5257~5260). 또는 읽는 쪽이 그 요청을 쥔 워커를 찾지 못했다(`retained_action_unlocked`) |
| `Asked_again` | 같은 요청이 다시 왔다. 영수증은 그대로이고 `admission_of` 가 답을 고른다 |
| `Withdrawn` | 요청의 차례가 왔는데 그 동작을 시킨 일정이 더는 빚지지 않는다(`perform_action`, §3.6). 워커를 부르지 않는다. §4.2 의 열한 자리에 하나를 더한 자리다 |

표의 상태는 Lane 이 저장을 확인한 마지막 상태다. `perform_action` 이 메모리에만 두는 중간 값은 표 밖이다.

저장이 rename 뒤에 실패하면 파일이 표보다 한 걸음 앞선다(`lib/fs_compat/atomic_replace.ml:196~199`). Lane 은 그 저장을 실패로 보고 다음 상태를 쓴다. `Running` 저장이 그렇게 실패하면 파일은 잠깐 `Running` 이었다가 `Failed_before_effect` 가 된다(`lane_addon_runtime.ml:1390~1395`). 워커는 불리지 않았으니 L4~L6 은 그대로다. 끝 상태 저장이 그렇게 실패하면 Lane 은 `Outcome_unknown` 으로 덮을 값을 기억해 둔다(`:1448~1450`). 워커가 끝날 때나 다음 읽기가 그 값을 먼저 쓴다(`:1314`, `:5146`). 그래서 읽는 쪽은 덮은 뒤의 값을 본다.

틈이 하나 남는다. `Running` 저장이 rename 뒤에 실패하고, 이어 쓰는 `Failed_before_effect` 저장이 rename 전에 실패하는 경우다. Lane 은 예외를 내고 워커가 끝난다(`lane_addon_runtime.ml:1396`, `:2014~2018`). 파일은 `Running` 인데 Lane 이 든 영수증은 `Queued` 다(`:1387`). 이 길에는 덮을 값을 기억해 두는 코드가 없다. 그때 읽는 쪽이 `finalize_actions` 보다 먼저 쓰면(§4.2) 파일의 `Running` 을 보고 `Outcome_unknown` 을 쓴다(`:5161`). 이어서 `finalize_actions` 가 들고 있던 `Queued` 로 `Failed_before_effect` 를 덮어쓴다(`:1306`, `:1312~1314`). 끝난 영수증이 파일에서 한 번 바뀌니, 그 파일에서는 L2 가 깨진다. 워커는 불리지 않았으니 L4~L6 과 J1~J3 은 그대로다. 먼저 읽은 쪽이 호스트면 장부는 Lane 영수증에서 온 `outcome_unknown` 사유로 닫히고 영수증은 `Failed_before_effect` 로 남는다. 코드를 읽어 찾았고 재현하지 않았다. 4층은 판정하는 자리만 옮기니(§6) 이 틈은 4층 뒤에도 남는다.

장부 표다. 「거절」은 장부를 그대로 두고 오류를 낸다.

| 단계 | Lane 이 아직 하는 중 | Lane 이 결과 `o` 로 끝남 | 닿기 전 그만둠(사유 `r`) | 닫기 | 빚진 일 |
|---|---|---|---|---|---|
| `Preparing_dispatch` | `Dispatched_to_worker` | 결과 `o` 를 적는다 | aborted `r` 을 적는다 | 거절 | Lane 을 읽어 맞춘다 |
| `Dispatched_to_worker` | 그대로 | 결과 `o` 를 적는다 | 거절 | 거절 | Lane 을 읽는다 |
| 결과 `p` 가 적힘 | 거절 | `p` 와 같으면 그대로, 다르면 거절 | `p` 와 같으면 그대로, 다르면 거절 | 닫는다 | confirmed 면 신호, aborted 면 닫기 |
| 닫힘 | 거절 | 거절 | 거절 | 그대로 | 없음 |

호스트가 Lane 을 읽은 값으로 장부를 옮기는 규칙 `read` 다. 3층 전에는 driver 의 `advance` 가 손으로 하던 판정이다(`patchbay_addon_driver.ml:57~88`). 3층부터 장부의 `read_worker` 가 이 표를 부른다(§4.1). 2층이 영수증이 없는 칸을 둘로 갈랐다(§5.2).

| 단계 | Lane 에 영수증이 있다 | 영수증이 없고 인스턴스의 기록은 있다 | 영수증도 인스턴스의 기록도 없다 |
|---|---|---|---|
| `Preparing_dispatch` | 위 표의 앞 두 칸을 따른다 | aborted 「워커에 닿지 않음」을 적는다 | aborted 「결과 모름」을 적는다. 사유는 기록이 지워졌다는 문장이다 |
| `Dispatched_to_worker` | 위 표의 앞 두 칸을 따른다 | aborted 「결과 모름」을 적는다 | aborted 「결과 모름」을 적는다. 사유는 왼쪽 칸과 같다 |
| 결과가 적힘, 닫힘 | Lane 을 읽지 않는다 | Lane 을 읽지 않는다 | Lane 을 읽지 않는다 |

인스턴스의 기록은 Lane 이 인스턴스마다 하나씩 두는 바인딩 파일이다. Lane 은 인스턴스를 살아 있다고 올리기 전에 이 파일을 쓴다. 인스턴스의 기록을 지울 때는 이 파일을 영수증 폴더보다 먼저 지운다.

이은 모델은 요청 하나의 상태를 값 여섯 개로 적는다. 장부 단계, Lane 영수증(없음 또는 상태), 인스턴스의 기록이 디스크에 있는가, Lane 이 그 요청을 받은 적이 있는가, Act 호출이 아직 열려 있는가, 워커가 불린 횟수다. 이 상태를 바꾸는 움직임은 열한 가지다.

| 움직임 | 뜻 | 제품의 자리 |
|---|---|---|
| `Lane_takes` | Lane 이 요청을 받아 `Queued` 를 저장한다. Act 가 열려 있고 아직 받지 않았을 때만 | `admit_action` |
| `Act_returns` | Act 호출이 돌아온다 | `Patchbay_addon_driver.send` |
| `Act_not_taken` | Lane 이 받지 않은 채 Act 가 돌아오고, 호스트가 Lane 을 읽지 않고 「워커에 닿지 않음」을 적는다 | `Patchbay_addon_driver.send` 의 세 갈래(아래) |
| `Lane_event e` | 영수증에 사건 `e` 가 생긴다 | Lane 표 |
| `Read_worker` | 호스트가 Lane 을 읽어 `read` 대로 장부를 옮긴다. Act 가 돌아온 뒤에만 | `Patchbay_addon_driver.advance` |
| `Mark_emitted` | 장부를 닫는다 | `mark_emitted` |
| `Record_removed` | 인스턴스의 기록이 지워진다 | `remove_superseded` 와 그 밖의 두 자리(§5.2) |
| `Receipts_removed` | 인스턴스의 영수증이 지워진다. 기록이 지워진 뒤에만 | `remove_superseded` |
| `Read_during_act` | Act 가 돌아오기 전에 읽는다 | 제품이 `ledger_mutex` 로 막는다(§5.3) |
| `Receipts_removed_first` | 기록이 남은 채 영수증이 지워진다 | 서버 안에서는 2층부터 `remove_superseded` 가 막는다. 설치 전 검사는 영수증을 그 인스턴스의 기록과 함께 지우라고 안내한다(§5.2) |
| `Record_rewritten` | 지워진 기록이 다시 쓰인다 | 인스턴스의 상태를 저장하는 `persist` 가 막는다. 이 프로세스가 쥔 인스턴스 목록(`m.entries`)에서 빠진 인스턴스의 기록은 쓰지 않는다(§5.2) |

앞의 여덟은 전제가 지켜질 때의 움직임이다. 뒤의 셋은 전제를 깨는 움직임이다.

모델은 제품보다 순서를 넓게 허락한다. 제품의 두 갈래를 따로 두지 않고 위 움직임으로 본다.

- Act 가 영수증을 돌려주면 제품은 바로 그 답으로 장부를 옮긴다(`patchbay_addon_driver.ml:144`). 모델에서는 `Act_returns` 뒤의 `Read_worker` 다. 돌려받은 답이 그사이 낡았어도 규칙은 그대로다. 끝나지 않은 답은 장부를 `Dispatched_to_worker` 로만 옮기고, 끝난 답은 바뀌지 않는다(L2).
- Lane 을 읽지 않고 바로 그만두는 경우가 셋이다. 보낼 요청을 만들지 못했을 때(`patchbay_addon_driver.ml:141`), Lane 이 워커가 없다고 답했을 때(`:148`), Lane 이 거절했을 때(`:150`)다. 제품은 사유를 적어 장부를 닫는다. 모델에서는 셋 모두 `Act_not_taken` 이다. Lane 이 그 요청을 받지 않았을 때만 생기는 움직임이다. 제품에서 그러려면 그때 Lane 에 그 요청의 영수증이 없어야 한다(전제 A9). 이 셋은 인스턴스의 기록을 읽지 않는다. 그래서 `Read_worker` 와 따로 뒀다.

그래서 모델의 「워커에 닿지 않음」은 제품에서 문장 하나가 아니다. 표의 `abort_before_worker` 가 적는 사유 전부다. 워커가 그 요청을 쥐고 있지 않다는 문장(`patchbay_addon_driver.ml:52`), Lane 의 거절 문장, 요청을 만들지 못한 사유가 여기에 든다.

모델은 사유를 서로 다른 값 다섯으로 둔다. 제품의 사유는 문자열 하나다. Lane 영수증에서 온 사유와 「결과 모름」 문장 둘은 `failed_before_effect` 나 `outcome_unknown` 으로 시작한다(`patchbay_addon_chain.ml:916~931`). `abort_before_worker` 는 받은 사유를 그대로 적는다(`patchbay_addon_chain.ml:892`). 그 사유가 `failed_before_effect` 나 `outcome_unknown` 으로 시작하지 않는다는 것은 타입이 막아 주지 않는다(§8.4).

### 3.2 증명한 규칙

| 규칙 | 정리 |
|---|---|
| L1 | `only_a_request_without_a_receipt_is_taken` |
| L2 | `a_settled_receipt_stays` |
| L3 | `every_change_moves_forward` |
| L4 | `the_worker_is_called_at_most_once` |
| L5 | `a_confirmed_receipt_had_one_call_and_its_answer` |
| L6 | `no_effect_means_no_call_or_the_package_said_so` |
| L7 | `a_lost_owner_is_never_called_again`, `a_lost_owner_settles_every_open_receipt` |
| C1 | `settling_moves_forward`, `aborting_moves_forward`, `emitting_moves_forward`, `reading_moves_forward` |
| C2 | `a_recorded_outcome_is_kept`, `a_different_result_is_refused`, `reading_keeps_a_recorded_outcome` |
| C3 | `a_confirmed_outcome_comes_from_a_confirmed_worker`, `an_abort_before_the_worker_never_confirms` |
| C4 | `only_a_confirmed_result_owes_a_signal`, `an_emitted_ledger_owes_nothing` |
| C5 | `an_instance_that_holds_none_closes_without_a_result`, `gone_records_close_without_saying_never_reached` |
| C6 | `only_a_request_without_a_ledger_is_sent`, `a_pass_goes_on_with_the_ledger_it_found` |
| J1 | `the_worker_runs_a_request_at_most_once` |
| J2 | `a_published_completion_ran_once_and_confirmed`, `a_confirmed_run_reaches_a_published_completion` |
| J3 | `a_never_reached_ledger_means_no_receipt_and_no_run` |
| J4 | `the_ledger_keeps_its_outcome` |
| J5 | `a_restart_closes_every_open_ledger` |
| J6 | `removed_records_close_a_preparing_ledger_as_unknown`, `removed_records_lose_a_confirmed_result` |
| J7 | `a_request_is_sent_by_one_pass`, `every_ledger_is_one_history`, `an_event_reaches_the_worker_at_most_once`, `a_completion_of_an_event_ran_once`, `an_event_handed_over_four_times_runs_once` |

J1~J3 은 앞의 여덟 움직임으로 만든 모든 순서에서 성립한다. 기록과 영수증이 차례로 지워지는 움직임도 그 여덟에 든다. J4 는 열한 움직임 모두에서 성립한다. J2 의 가정을 채우는 순서가 있다는 것은 `a_confirmed_run_reaches_a_published_completion` 이 보인다. 여덟 움직임만 쓴 순서 하나가 confirmed 장부를 닫는 데까지 간다. J6 의 두 정리도 순서 하나씩이다. 워커가 confirmed 로 끝낸 뒤 기록과 영수증이 지워지고 그다음에 장부가 읽는다. 앞 정리의 장부는 그때까지 Lane 을 읽은 적이 없고, 뒤 정리의 장부는 한 번 읽었다. J1~J6 의 이은 정리 열한 개는 모두 장부 표의 `read` 위에서 증명했다. 제품이 `read_worker` 에서 부르는 함수와 같은 함수다(§4.1).

J7 은 장부가 하나도 없는 데서 시작해 패스가 요청을 가져오는 일과 요청 하나 안의 움직임이 아무 순서로 섞인 역사를 본다. 패스마다 장부를 표의 `claim_of` 에 묻는다. 어느 요청이든 장부에 적힌 것은 그 장부를 연 패스에서 시작한 여덟 움직임의 순서 하나다(`every_ledger_is_one_history`). 그래서 J1~J3 이 다시 온 사건에도 그대로 선다. 마지막 정리는 사건 하나를 네 번 가져오는 순서 하나다. 워커는 한 번 돌고 장부는 confirmed 로 닫힌다.

두 사건이 같은 요청 id 를 갖지 않는다는 것은 해시에 대한 가정이다. J7 은 이 가정을 쓰지 않는다. 겹치면 뒤에 온 사건이 앞 사건의 장부를 만나 나가지 않는다.

J5 는 표 안에서만 참이다. 제품에서는 두 가지가 더 성공해야 한다. confirmed 장부를 닫으려면 신호 내기가 성공해야 한다. 실패하면 장부는 열린 채 신호를 빚지고, 다음 패스가 다시 낸다. Lane 을 읽는 일도 성공해야 한다. 실패하면 장부는 열린 채 남는다(`patchbay_addon_host.ml:253~254`). 그 장부를 다시 읽는 때는 같은 사건이 다시 오거나 서버가 다시 시작할 때다(`lib/patchbay_runtime.ml:2628~2629` 의 주석).

### 3.3 전제를 깼을 때

전제를 깨는 움직임 셋을 넣으면 규칙이 깨진다는 것도 정리로 적었다.

| 정리 | 순서 | 결과 |
|---|---|---|
| `reading_during_the_act_lets_an_aborted_request_run` | Act 가 돌아오기 전에 읽는다 → Lane 이 받는다 → 워커가 돈다 | 장부는 「워커에 닿지 않음」인데 워커가 한 번 돌았다 |
| `removing_receipts_before_the_record_hides_a_confirmed_run` | 워커가 confirmed 로 끝낸다 → 기록이 남은 채 영수증이 지워진다 → `Preparing_dispatch` 장부가 읽는다 | 장부는 「워커에 닿지 않음」인데 워커가 한 번 돌았다 |
| `a_rewritten_record_hides_a_confirmed_run` | 워커가 confirmed 로 끝낸다 → 기록과 영수증이 차례로 지워진다 → 기록이 다시 쓰인다 → `Preparing_dispatch` 장부가 읽는다 | 위와 같다 |

첫 정리의 움직임은 `ledger_mutex` 가 막는다(§5.3). 둘째 정리의 움직임은 서버 안에서는 2층부터 지우는 쪽이 막는다. 서버를 멈추고 손으로 지울 때는 설치 전 검사가 영수증을 그 인스턴스의 기록과 함께 지우라고 안내한다(§5.2). 셋째 정리의 움직임은 인스턴스의 상태를 저장하는 `persist` 가 막는다(§5.2). 남은 기록을 치우는 길이 지워진 기록을 다시 쓰는 순서는 찾지 못했다(§3.5 의 A14).

### 3.4 실험 결과

초안을 저장소의 검증 이미지(Coq 8.20.1, OCaml 5.3.0)에서 `proofs/verify.sh` 로 돌렸다. 스크립트는 기준 커밋의 것 그대로다.

- Lane 묶음: 선언 23개가 모두 공리 없이 닫힌다. `Assumptions.v` 에 이름을 올린 정리는 8개다.
- 장부 묶음: 선언 47개가 모두 공리 없이 닫힌다. 이름을 올린 정리는 20개다(장부 12, 이은 정리 8).
- 뽑은 OCaml 은 201줄이다(75줄, 126줄). masc 경고 플래그로 컴파일되고 `Obj.magic` 은 0이다. 다시 뽑아도 바이트가 같다.
- 두 묶음을 함께 쓰는 정리는 8개다. 두 묶음 모두 그 정리로 서로 이어진다.
- 증명 원문은 `.v` 세 파일 894줄이다.
- 실험 때의 §4 스케치를 뽑은 모듈 둘과 함께 같은 경고 플래그로 컴파일했다. 그 스케치를 그때 제품의 판정에서 파일 읽기·쓰기를 뺀 사본과 견줬고, 985건에서 다른 것이 없다. 사본은 제품 코드를 손으로 옮겨 적은 것이다. 사본에 적은 Lane 사유 문자열 13개는 제품 코드에 글자 그대로 있다. 스크립트로 견줬다. §4.1 은 그 뒤 3층이 넣은 모양으로 고쳤고, 이 985건은 그 모양을 보지 않았다.
  - 장부 760건. 장부 단계 20개마다 Lane 이 준 값 14개, 사유 7개, 닫기, 빚진 일, 읽기 15개를 넣었다. 읽기 사본은 `advance` 가 Lane 을 읽은 값으로 하는 판정만 추렸다. 빈 사유를 거절하는 검사(`patchbay_addon_chain.ml:888`)는 사본에 없다.
  - 장부의 사유 문자열 4건. 지금 시험이 보는 문자열을 기대값으로 적어 견줬다.
  - Lane 영수증 83건. 영수증을 바꾸는 자리는 열한 곳이다(§4.2). 요청 하나가 그 자리를 지나는 길을 걸음 81개로 늘어놓고, 걸음마다 영수증의 `state`·`detail`·`executor`·`result` 를 견줬다. 81 걸음 가운데 33 걸음은 제품이 만들지 않는 조합이다. 패키지 길인데 호스트가 준 문장이 있는 것이 9걸음이다(1404). webhook 길인데 그 문장이 없는 것이 9걸음이다(1406~1407). webhook 길인데 증거 저장을 기다리거나 그 저장이 실패하는 것이 4걸음이다(1430). 읽은 영수증이 `Queued`·`Running` 인데 `detail` 이 있거나, 끝난 상태인데 `detail` 이 없는 것이 10걸음이다. 읽은 영수증이 `detail` 이 있는 `Confirmed` 인데 주인이 아직 쥐고 있는 것이 1걸음이다(1455~1456, 5146). 두 쪽에 똑같이 넣었다. 나머지 2건은 제품 쪽 걸음 이름이 서로 겹치지 않는지와 두 쪽의 걸음 수가 같은지를 본다. 걸음마다 표에 넣는 저장된 상태는 검사 코드가 손으로 적는다(§4.2).
  - Lane 영수증을 읽은 장부 130건. 영수증이 바뀐 걸음은 65개다. 걸음마다 호스트가 그 영수증을 읽으면 열린 장부 두 단계에 무엇이 적히는지 견줬다. Lane 이 상태 이름을 쓰는 표와 호스트가 그 이름을 읽는 표(A12)는 검사 코드가 손으로 이어 적었다. Lane 이 제 영수증 파일을 다시 읽는 표는 검사에 없다.
  - 같은 요청이 다시 왔을 때 `admission_of` 가 고르는 답 8건.
- 틀린 모양 셋을 넣으면 이 검사가 실패한다.
  - 「결과 모름」 문장을 앞머리 없이 넘기면 2건이 달라진다.
  - `Running` 으로 가는 자리가 `detail` 도 쓰면 8건이 달라진다. `Running` 영수증, 워커가 도중에 끝난 영수증, 그 영수증을 읽은 장부의 사유다.
  - 인터페이스가 타입 등식을 감추면 `move` 가 컴파일되지 않는다(§4.2).

실험은 등록부에 이 두 묶음만 둔 작은 나무에서 돌렸다. 로컬에서 12초가 걸렸다. 그 뒤 main `94ce08e9285` 의 46개 묶음에 이 두 묶음을 더한 나무에서도 돌렸다. 그 나무의 증명과 뽑은 모듈은 기준 커밋의 것과 같다.

- 48개 묶음이 모두 통과했다.
- 그 나무의 묶음 사이 보고서에서도 두 묶음은 정리 8개로 서로 이어진다. main 의 다른 묶음과 잇는 정리는 없다. 그 실행은 종료 코드 1 로 끝난다. main 의 `group_membership` 과 `radio_clock` 이 어느 이은 정리에도 들지 않아서다. 두 묶음 때문이 아니다.
- CI 가 돌린 결과는 아니다. 1층 PR 의 CI 는 묶음을 모두 다시 검증한다(`.github/workflows/rocq-proofs.yml:41`). 그 검사는 뒤에 `.github/workflows/pr-type-check.yml` 의 `rocq-proofs` job 으로 옮겨졌다(#60496). 묶음 사이 보고서는 CI 가 돌리지 않는다. 1층 PR 에서 손으로 다시 돌린다.
- 뽑은 모듈을 둔 폴더는 1층과 다르다(§6).

기준 커밋 뒤에 main 은 검증기를 Rocq 9.3.1 로 바꿨다. 새 검증기는 옛 문법을 오류로 본다. main `5d8bcc28dee` 의 검증 스크립트로 두 묶음을 다시 돌렸다.

- `From Coq Require` 다섯 줄을 `From Stdlib Require` 로 바꾸면 두 묶음이 통과한다. 뽑은 파일은 바이트까지 같다.
- 바꾸지 않으면 그 줄에서 실패한다.
- 48개 묶음을 함께 돌린 것은 옛 검증기에서 한 번뿐이다.

1층은 두 묶음을 `From Stdlib Require` 꼴로 넣었다. 표와 뽑는 정의는 실험의 것 그대로다. 뽑은 파일 넷은 실험 때와 바이트까지 같다. 정리는 세 곳을 고쳤다.

- `a_different_result_is_refused` 를 넓혔다. 실험의 정리는 열린 장부에 `settle` 로 온 결과만 다뤘다. 이제 결과가 적힌 장부는 닫혔든 아니든, 결과가 `settle` 로 오든 `abort_before_worker` 로 오든 다른 결과를 거절한다.
- `a_confirmed_run_reaches_a_published_completion` 을 더했다(§3.2).
- J3 의 정리 이름을 바꿨다. 실험 때 이름은 `a_request_the_lane_never_took_never_runs` 였다. 가정이 Lane 쪽에 있는 것처럼 읽혔다.

그래서 장부 묶음은 선언이 48개, 이름을 올린 정리가 21개다(장부 12, 이은 정리 9). Lane 묶음은 그대로다.

main `876cc4387ac` 의 47개 묶음에 두 묶음을 더한 가지에서 `bash proofs/verify.sh --with-tests --composition` 을 로컬에서 돌렸다. 검증기는 Rocq 9.3.1 이다.

- 49개 묶음이 모두 통과했다.
- 묶음 사이 보고서에서 두 묶음은 정리 9개로 서로 이어진다. main 의 다른 묶음과 잇는 정리는 없다.
- 그 실행은 종료 코드 1 로 끝난다. main 의 `group_membership`, `outside_text`, `radio_clock` 이 어느 이은 정리에도 들지 않아서다. 두 묶음 때문이 아니다.
- 두 묶음만 둔 나무에서는 새 검증기로 12~21초가 걸렸다(세 번).

2층은 장부 묶음을 고쳤다. Lane 묶음은 그대로다.

- 표의 `read` 가 Lane 을 읽은 값을 셋으로 받는다(§3.1). C5 의 정리 하나가 둘이 됐다.
- 이은 모델에 값 둘을 더했다. 인스턴스의 기록이 디스크에 있는가와 Lane 이 요청을 받은 적이 있는가다.
- 움직임은 일곱에서 열하나가 됐다. `Act_not_taken`, `Record_removed`, `Record_rewritten` 을 더했다. 영수증이 지워지는 움직임은 둘로 갈랐다. 기록이 지워진 뒤에 지워지면 전제 안의 움직임이고(`Receipts_removed`), 기록이 남은 채 지워지면 전제를 깨는 움직임이다(`Receipts_removed_first`).
- 2층 전에는 영수증이 지워지는 것 자체가 전제를 깨는 움직임이었고, 반례 둘이 그 결과를 적었다. 2층 뒤에는 차례로 지워지는 순서가 J1~J3 안에 든다. 그 순서의 결과는 J6 의 정리 둘이 적고, 순서를 어긴 결과는 새 반례 둘이 적는다(§3.3).
- 그래서 장부 묶음은 선언이 53개, 이름을 올린 정리가 24개다(장부 13, 이은 정리 11).
- 뽑은 장부 모듈은 `read` 와 그 입력 타입이 바뀌었다. 다시 뽑아도 바이트가 같다.
- 두 묶음만 둔 나무에서 `proofs/verify.sh` 가 통과했다(Rocq 9.3.1, 로컬). 저장소의 묶음을 모두 돌리는 것은 PR 의 `rocq-proofs` 검사다.

### 3.5 증명이 보지 않는 것

증명은 표의 판정만 본다. 아래 열다섯 가지는 증명하지 않고 참이라고 둔 것이다. 하나라도 틀리면 증명이 통과해도 제품은 어긋난다.

| | 전제 | 지금 지키는 코드 |
|---|---|---|
| A1 | Lane 은 큐에 넣기 전에 영수증을 저장한다. 큐에서 꺼낸 요청은 한 번만 실행에 들어간다 | `admit_action` 의 `commit`(5252~5262), 워커 루프의 `Queue.take`(1974~1975) |
| A2 | `patchbay:` id 로는 패치베이만 Act 를 보낸다. 장부를 연 패스는 Act 를 많아야 한 번 보낸다. 장부 파일은 지워지지 않는다 | `admit_action`(5215), 다시 읽는 호스트는 보내지 않는다(`patchbay_addon_host.ml:38`), driver 는 장부를 새로 열었을 때만 한 자리에서 보낸다(`patchbay_addon_driver.ml:193`). 장부 파일을 지우는 코드는 없다. 어느 패스가 장부를 여는지는 5층부터 표가 정한다(J7). 열지 않은 패스가 보내지 않는 것은 driver 의 `match` 이고, `test_patchbay_addon.ml` 이 두 번째 패스 뒤에도 Act 가 한 번인지 본다 |
| A3 | 호스트는 Act 가 돌아오기 전에 Lane 을 읽지 않는다. 이 폴더의 장부를 쓰는 서버 프로세스는 하나다 | 앞 문장은 `ledger_mutex`(`patchbay_addon_host.ml:17`, `:176`, `:221`). 보내는 fiber 가 주인 도메인(서버의 루트 switch 를 가진 도메인)에 있을 때는 지켜진다. 다른 도메인에서 보내는 길은 찾지 못했다. 끝까지 따라가지 않은 호출이 남아 있다(§5.3). 뒤 문장은 base path 잠금이다(`lib/server/server_startup_takeover.ml:1050`). 서버를 띄우는 실행 파일 둘이 시작할 때 이 잠금을 얻는다(`bin/main_eio.ml:472`, `bin/main_stdio_eio.ml:51`) |
| A4 | 장부를 옮기는 값은 Lane 의 문(`action_mutex` 와 저장 마무리)을 거쳐 나온다 | 읽기는 `retained_action`(5175). Act 가 돌려주는 영수증도 문 안에서 만든다(5227~5264). 문 밖 읽기는 `lib/patchbay_addon_evidence.ml:54` 하나이고 장부를 바꾸지 않는다 |
| A5 | 요청 하나는 인스턴스 하나에 고정된다 | `require_recorded_instance`(`patchbay_addon_chain.ml:857`) |
| A6 | 파일은 한 번에 바뀐다 | `write_receipt_atomic`, Lane 의 `save_action`. 임시 파일을 쓰고 rename 한다. rename 뒤의 폴더 sync 가 실패하면 오류를 내지만 새 내용은 보인다(`lib/fs_compat/atomic_replace.ml:196~199`) |
| A7 | 인스턴스의 영수증은 그 인스턴스의 기록이 지워진 뒤에만 지워진다. 읽는 쪽은 영수증을 먼저, 기록을 나중에 읽는다 | 서버에서 영수증 폴더를 지우는 곳은 `remove_superseded` 하나다. 기록을 먼저 지우고, 기록을 지우지 못한 인스턴스의 폴더는 남긴다. 읽는 쪽은 `retained_action` 이다. 2층이 둘을 이 모양으로 고쳤다(§5.2). 서버 밖에서 영수증을 지우라고 안내하는 곳은 설치 전 검사 하나다. 읽지 못하는 영수증을 그 인스턴스의 기록과 함께 지우라고 안내한다(`receipt_with_binding`, §5.2). 운영자가 안내와 달리 영수증만 지우면 이 전제는 깨진다. 서버가 영수증 하나만 지우는 경우는 하나다. 일정이 시킨 동작을 넘기다가 첫 저장이 실패로 끝났을 때다(`scheduled_act`). 큐에 넣지 않은 요청이라 워커를 부르지 않았고, 패치베이 장부의 요청도 아니다 |
| A8 | 워커가 한 답은 참이다. `failed_before_effect` 라고 답했으면 효과가 없었다 | 없다. 패키지의 답은 작성자의 몫이다. webhook 동작의 답은 호스트가 HTTP 결과로 정한다(`lib/patchbay_webhook_outbound.ml:123~130`). 둘 다 증명 밖이다 |
| A9 | Act 가 요청을 못 만듦, 워커 없음, 거절로 끝났으면 Lane 에 그 요청의 영수증이 없다 | 영수증을 처음 저장하는 곳은 `commit` 하나다(5254). 저장한 뒤에는 받았다고 답하거나 `Runtime_failed` 로 끝난다(5257~5264). 저장이 실패했을 때와, 4층 뒤로는 표가 다음 상태를 주지 않았을 때다(§4.2. 닿지 않는 갈래다). `Runtime_failed` 는 거절이 아니고, 그때 호스트는 Lane 을 읽는다(`patchbay_addon_host.ml:248~254`). 워커가 없다는 답은 잠금을 쥐고 앞 영수증이 없음을 본 뒤에만 나온다(`lane_addon_runtime.ml:5270~5291`). 영수증을 쥔 채 하는 거절은 요청자나 입력이 다를 때뿐이고(`:5267~5268`) A2 가 막는다 |
| A10 | `Owner_gone` 은 그 요청을 쥔 워커가 없을 때만 생긴다 | `finalize_actions` 는 워커 루프가 끝난 뒤에만 돈다(2017~2018. 예외로 끝난 길은 2022~2023). 읽는 쪽은 잠금을 쥐고, 돌고 있는 워커가 그 요청을 하는 중이거나 큐에 쥐고 있으면 영수증을 그대로 둔다(5154~5159). 큐에서 꺼낸 요청은 다른 fiber 가 끼어들기 전에 하는 중으로 적힌다(1974~1975, 1387). 받는 쪽은 영수증을 저장하고 큐에 넣을 때까지 같은 잠금을 쥔다(5227~5262) |
| A11 | 워커를 한 번 부르면 요청은 한 번만 나간다 | `perform_action` 은 워커를 한 번 부른다(1404, 1406). 그 아래 코드는 요청을 다시 보내지 않는다. 패키지 워커 쪽은 `lib/lane_addon/lane_addon_worker_protocol.ml:305`, `packages/agent_core/lib/protocol/mcp.ml:96`, MCP SDK 1.3.0 의 `send_request` 가 요청을 한 번 쓰고 답을 기다린다. webhook 쪽은 POST 를 한 번 보내고(`lib/patchbay_webhook_outbound.ml:87~88`), HTTP 풀은 스스로 다시 보내지 않고(`lib/masc_http_client/pool.ml:11`) redirect 도 따라가지 않는다(`:258~261`, piaf 0.2.0 의 기본값) |
| A12 | 장부를 옮기는 값은 Lane 영수증의 상태와 같다 | 모델에서는 `view` 다. 제품에는 손으로 맞춘 표가 셋 있다. Lane 이 상태 이름을 쓰는 표(`lib/lane_addon/lane_addon_action.ml:10~11`), Lane 이 제 영수증 파일을 다시 읽는 표(`lib/lane_addon/lane_addon_action.ml:45~48`), 호스트가 그 이름을 읽는 표(`patchbay_addon_chain.ml:431~449`)다. 호스트가 Lane 을 다시 읽을 때는 셋을 모두 지난다. Lane 이 파일에서 읽어 다시 적어 준 이름을 받는다(`lane_addon_runtime.ml:5151`, `lib/patchbay_addon_host.ml:75`). Act 의 답으로 바로 받는 새 영수증은 파일을 다시 읽지 않고 적은 이름이다(`lane_addon_runtime.ml:5260`, `:5264`, `lib/patchbay_addon_host.ml:59`). 이 길은 쓰는 표와 호스트의 읽는 표만 지난다. 기존 Lane 시험은 Lane 의 읽는 표로 상태 이름 다섯을 모두 읽는다(`test/test_lane_addon_actions.ml:234`, `:303~304`, `:421~422`, `:532`). 호스트의 읽는 표는 시험이 상태 이름 다섯을 넣어 본다(`test/patchbay_addon/test_patchbay_addon.ml:326~392`). 세 표가 서로 맞는지는 실제 Lane runtime 을 쓰는 시험(`test/test_patchbay_addon_act.ml`)이 지나가는 상태만 본다. 다섯을 모두 지나가는지는 세지 않았다. 3층부터는 `law_worker` 도 여기에 든다(§4.1) |
| A13 | 영수증의 사건은 §3.1 에 적은 자리에서만 생긴다. 그때 표에 넣는 상태는 저장을 확인한 마지막 상태다. 워커는 `Dispatch_recorded` 가 생긴 자리에서만 불린다 | `perform_action` 은 `Running` 저장이 성공한 갈래에서만 워커를 부른다(1397~1406). 실패한 갈래는 부르지 않고 `Failed_before_effect` 를 쓴다(1391~1396). 패키지의 답은 증거를 저장한 뒤에만 상태가 된다(1431~1442). webhook 동작은 저장할 증거가 없어 그 걸음을 건너뛴다(1428~1430). 영수증 파일을 쓰는 호출은 여덟 곳이다(1271, 1320, 1390, 1394, 1455, 5168, 5254, 5260). 모두 §1.2 의 네 함수와 덜 끝난 저장을 마치는 `repair_action_unlocked` 안에 있다. 4층 뒤에도 손으로 쓰는 코드가 남는다. 자리마다 사건과 저장된 상태를 고르는 코드(§4.2), 워커를 부르는 코드, 새 영수증의 첫 `Queued`(5253)다. 표의 `calls_worker` 는 증명에만 쓰고 뽑지 않는다. `Owner_gone` 이 생겨도 되는 때는 A10 이 따로 본다 |
| A14 | 지워진 기록은 다시 쓰이지 않는다 | 기록 파일을 쓰는 곳은 인스턴스의 상태를 저장하는 `persist` 와, 남은 기록의 자원을 치우는 길이다(`historical_detach`, `publish_cleanup`). 치우는 길은 설정 패스가 남은 기록을 회수할 때와 운영자의 Detach, Retain 에서 불린다. 이 길이 지워진 기록을 다시 쓰는 순서는 찾지 못했다. `historical_detach` 는 이미 떼어진 기록에는 쓰지 않고, Retain 은 실패 상태로 남은 기록만 받는다. `remove_superseded` 는 이 프로세스가 쥔 인스턴스와 회수하는 중인 인스턴스의 기록을 지우지 않는다. `persist` 는 이 프로세스가 쥔 인스턴스 목록(`m.entries`)에서 빠진 인스턴스의 기록을 쓰지 않는다(`holds`). 목록에서 빼는 일(`release_detached`)은 먼저 시작한 저장이 끝난 뒤에 한다(§5.2) |
| A15 | 영수증이 지워진 요청은 Lane 에서 더 움직이지 않는다 | 영수증을 바꾸는 것은 그 인스턴스의 워커 루프와, 주인 워커가 없는 영수증을 끝 상태로 고쳐 쓰는 읽기다(§1.2). 워커 루프가 도는 인스턴스는 이 프로세스가 쥔 인스턴스라서 `remove_superseded` 가 지우지 않는다. 지켜지지 않는 길이 둘 있다. 첫째, 끝 상태를 저장하다 실패하면 Lane 은 그 영수증을 메모리에 쥐고(`remember_action_repair`), 다음 읽기가 파일이 있는지 보지 않고 다시 쓴다(`repair_action_unlocked`). 영수증 폴더가 지워진 뒤에도 그렇다. 쥐는 값은 `Outcome_unknown` 이거나, 큐에서 꺼냈지만 워커에 보내기 전인 요청의 `Failed_before_effect` 다. confirmed 는 쥐지 않는다. 둘째, 읽기는 주인 워커가 없는 영수증을 파일에서 읽은 뒤에 끝 상태로 고쳐 쓴다(`retained_action_unlocked`). 지우는 쪽은 `action_mutex` 를 쥐지 않는다. 읽은 뒤 쓰기 전에 폴더가 지워지면 그 쓰기가 폴더와 영수증을 다시 만든다. 쓰는 값은 같은 둘이다. 그 순서가 실제로 생기는 것을 보지는 않았다. 두 길 모두 읽기는 「영수증 있음」으로 답하고, 열려 있던 장부는 그 영수증대로 닫힌다. 모델에는 이 쓰기들이 없다 |

### 3.6 일정이 시킨 동작

일정(`masc.lane_act`)이 시킨 동작 한 건은 워커가 바뀌어도 남는다. 요청 id 는 그 회차의 id 이고 워커가 바뀌어도 같다. 그래서 동작 한 건이 워커마다 영수증을 하나씩 가질 수 있다. 앞 절의 표는 영수증 하나를 본다. 이 절은 한 동작의 영수증을 모두 본다. 일정 쪽 설계는 운영자 퀴즈 RFC(`RFC-operator-quiz-lane.md`) §4.7 에 있다.

여기서 「시작」은 `Running` 을 저장하고 워커를 부르는 일이다.

| | 규칙 | 정리 |
|---|---|---|
| S1 | 동작 한 건은 워커를 모두 합쳐 많아야 한 번 시작한다 | `a_due_act_starts_at_most_once`, `an_act_is_given_only_when_nothing_of_it_began_or_waits` |
| S2 | 일정이 동작을 「끝남」으로 닫았으면 그 동작은 한 번 시작했다 | `an_act_closed_as_done_was_started_once`, `an_act_is_over_only_when_it_may_have_started`, `an_act_is_done_once_its_worker_started_it` |
| S3 | 그만뒀거나 만료됐거나 일정이 바뀌어서 닫았으면 그 동작은 시작한 적이 없다 | `an_act_said_not_to_have_run_was_never_started`, `an_expiry_ends_only_an_act_that_did_not_start`, `a_change_replaces_only_an_act_that_did_not_start` |
| S4 | 닫힌 동작은 아무도 시작하지 않는다. 큐에서 기다리다 취소된 동작도 그렇다 | `nothing_starts_a_closed_act` |
| S5 | 시작하지 않은 동작은 워커와 함께 없어지지 않는다. 일정이 빚지고 있으면 다음 워커가 받아 시작한다 | `a_stop_loses_no_act` |
| S6 | 일정을 몇 번 바꿔도 예약 시각 하나에 시작하는 동작은 많아야 하나다 | `a_due_time_starts_at_most_once_over_its_changes` |

`due_act_of` 가 다음 걸음을 정한다. 위에서부터 처음 맞는 줄이 답이다.

| 그 동작의 영수증 | 선언과 워커 | 답 |
|---|---|---|
| 시작했을 수 있는 것이 있다 | 보지 않는다 | 끝났다. 무슨 일이 있었는지는 그 영수증이 말한다 |
| 큐에서 기다리는 것이 있다 | 보지 않는다 | 차례를 기다린다 |
| | 선언을 아직 다 읽지 못했다 | 읽을 때까지 기다린다 |
| | 선언이 없다 | 그만둔다(`declaration_missing`) |
| | 선언이 꺼져 있다 | 그만둔다(`declaration_disabled`) |
| | 켜져 있고, 동작을 받는 워커가 없다 | 워커가 붙을 때까지 기다린다 |
| 지금 워커의 것이 이미 있다 | 동작을 받는 워커가 있다 | 그만둔다(`start_not_recorded`) |
| | 동작을 받는 워커가 있다 | 그 워커에게 준다 |

- 시작했을 수 있는 영수증은 `Running`, `Confirmed`, `Outcome_unknown` 과, 워커 이름(`executor`)이 적힌 `Failed_before_effect` 다. 워커 이름은 `Running` 과 함께 적는다. 이름이 없는 `Failed_before_effect` 는 워커를 부르지 않았다는 뜻이다.
- 주인 워커가 없어진 영수증은 답을 고르기 전에 `Owner_gone` 으로 끝낸다. 그래서 큐에 있던 동작은 다음 워커가 받고, 돌던 동작은 `Outcome_unknown` 으로 끝난다.
- 모델의 움직임은 여덟이다. 워커가 붙는다, 워커가 끝난다, 일정이 묻는다, 만료된다, 일정이 바뀐다, 영수증에 사건이 생긴다, 사람이 취소한다, 없어진 워커의 영수증이 지워진다.
- 바뀐 일정은 새 요청 id 로 동작을 따로 빚진다. 예약 시각은 그대로일 수 있다. 그래서 앞 동작이 시작하지 않았을 때만 일정을 바꾼다.
- 워커 루프의 표와도 이었다(`proofs/lane_host_progress/Composition.v`). 루프가 읽기를 하는 동안 동작은 차례를 기다린다(`a_reading_worker_keeps_the_act_due`). 워커가 그 동작까지 온 뒤에 끝나면 불리는 워커는 하나다. 이 워커이거나, 이 워커가 불리지 않았으면 다음 워커다(`this_worker_or_the_next_is_called`).

전제를 깨면 규칙이 깨진다는 정리도 넷 있다.

| 정리 | 순서 | 결과 |
|---|---|---|
| `closing_a_queued_act_as_done_loses_it` | 영수증이 큐에 있을 때 일정을 「끝남」으로 닫는다 | 그 뒤로 동작을 시작하는 순서가 없다. 이 절을 쓰기 전에 제품이 하던 방식이다 |
| `removing_the_receipt_of_an_owed_act_starts_it_twice` | 워커가 동작을 시작하고 끝난다 → 일정이 닫히기 전에 그 영수증이 지워진다 → 다음 워커가 받는다 | 동작이 두 번 시작한다 |
| `a_loop_that_does_not_ask_runs_a_cancelled_act` | 큐에서 기다리는 동작을 사람이 취소한다 → 루프가 일정을 보지 않고 시작한다 | 취소한 동작이 돈다 |
| `a_change_that_does_not_look_starts_a_due_time_twice` | 동작이 시작한다 → 영수증을 보지 않고 일정을 바꾼다 → 바뀐 일정의 동작이 시작한다 | 같은 예약 시각의 동작이 두 번 시작한다 |

증명은 아래 넷을 참이라고 둔다.

| | 전제 | 지금 지키는 코드 |
|---|---|---|
| B1 | 영수증을 읽고 답을 고르고 새 영수증을 저장하는 사이에 다른 쪽이 그 동작의 영수증을 쓰지 않는다 | `scheduled_act` 가 `action_mutex` 를 한 번 쥔 채 셋을 다 한다 |
| B2 | 루프는 일정이 아직 그 동작을 빚지는지 보고 시작을 적는다. 그 사이에 일정이 닫히지 않는다 | `take_scheduled_turn` 이 일정 원장의 잠금을 쥔 채 원장을 다시 읽고 시작을 적는다. 취소와 만료와 변경도 같은 잠금을 쥐고 쓴다. 잠금을 얻지 못하면 동작은 큐로 돌아가 다음 차례를 기다린다. 원장을 읽지 못하면 시작한다. 이미 취소됐거나 바뀐 일정의 동작이어도 그때는 돈다 |
| B3 | 일정이 아직 빚진 동작의 영수증은 워커가 없어져도 남는다 | `keep_owed_receipts`. 원장을 읽지 못한 패스는 영수증 폴더를 지우지 않는다. 사람이 영수증을 손으로 지우면 깨진다 |
| B4 | 만료와 변경은 그 동작이 시작했을 수 있는지 보고 일정을 닫는다. 그 사이에 동작이 시작하지 않는다 | `Schedule_store.refresh_due` 와 `update_request` 의 `may_have_begun`. 둘 다 원장의 잠금을 쥔 채 묻고 쓴다. 영수증을 읽지 못하면 만료로 닫지 않고 변경은 거절한다 |

일정은 시작한 동작을 다음 틱에 「끝남」으로 적는다. 그 사이에 온 변경은 `transition_refused` 로 거절하고, 시작을 적은 뒤에 받는다. 그 사이에 사람이 취소하면 일정은 취소로 닫히고 동작은 끝까지 돈다. 취소로 닫힌 일정은 동작이 돌았는지 말하지 않는다. 영수증이 말한다.

## 4. 제품이 표를 부르는 모양

### 4.1 패치베이 장부

열린 장부의 다음 단계와 빚진 일은 뽑은 함수가 고른다. 장부 파일은 그 답을 읽고 쓰고, 오류 문장을 고른다. 3층이 이 모양으로 바꿨다. 장부를 여는 `acquire_dispatch` 는 5층부터 표의 `claim_of` 에 묻는다.

```ocaml
(* lib/patchbay_addon/patchbay_addon_chain.ml *)
module Laws = Patchbay_addon_chain_laws

let write_step ~masc_dir ~settled_at ~refused existing = function
  | Laws.Stays -> Ok existing
  | Laws.Conflict -> Error (refused ())
  | Laws.Moves after ->
      let* phase =
        phase_of_law ~request_id:existing.request_id ~settled_at after
      in
      let updated = { existing with phase } in
      let* () = write_receipt_atomic ~masc_dir updated in
      Ok updated

let settle_from_worker_state ~masc_dir ~now ~request_id ~instance_id ~worker_state =
  let* existing = require_existing_receipt ~masc_dir ~request_id in
  let* () = require_recorded_instance existing ~instance_id in
  let* moved =
    write_step ~masc_dir ~settled_at:(Some now)
      ~refused:(settlement_refused existing) existing
      (Laws.settle String.equal String.equal
         (law_phase existing.phase) (law_worker worker_state))
  in
  Ok (settlement_of moved)
```

- 표에는 시각이 없다. `law_phase` 는 `settled_at` 을 떼고, `phase_of_law` 는 표가 새로 적으라고 한 결과에 `settled_at` 을 붙인다.
- `abort_before_worker` 와 `mark_emitted` 도 표의 답을 `write_step` 에 넘긴다. `mark_emitted` 는 시각을 받지 않는다. 그래서 `~settled_at:None` 을 넘긴다. 표가 `mark_emitted` 에 결과를 새로 적으라고 답하면 `phase_of_law` 가 오류를 낸다. 지금 표는 그렇게 답하지 않는다.
- `owed_step` 은 표의 `owed_step` 이 고른 일에 장부를 붙여 돌려준다. 신호를 빚진 장부에서 표가 주는 것은 digest 다. 결과를 적은 시각은 장부에서 꺼낸다(`settled_time`). 시각이 없는 단계인데 표가 신호를 빚졌다고 답하면 오류다. 지금 표는 그렇게 답하지 않는다.
- 옮긴 장부가 워커를 더 읽어야 하는지는 `settlement_of` 가 표의 `owed_step` 에 묻는다. driver 는 그 답을 보고 멈추거나 이어 걷는다.
- 표는 거절한 이유를 말하지 않는다. 오류 문장은 장부 파일이 고른다(`settlement_refused`). 문장은 전과 같다. 표의 `read` 는 거절로 답하지 않는다. 그래서 `read_worker` 가 넘기는 거절 문장은 지금 쓰이지 않는다. 표의 `settle` 은 결과를 아직 적지 않은 장부(`Preparing_dispatch`, `Dispatched_to_worker`)를 거절하지 않는다. 그래서 `settlement_refused` 가 그 두 단계를 받는 패턴은 지금 닿지 않는다. 결과가 적힌 장부를 받는 패턴은 같은 갈래에 있고 쓰인다.
- 표에 없는 입력 검사는 남는다. `abort_before_worker` 는 빈 사유를 거절한다. `read_worker` 는 「워커에 닿지 않음」 문장이 비었으면 거절한다. 둘 다 장부에 사유로 적히는 문자열이고, 장부를 읽는 쪽은 빈 사유를 거절한다.
- `mark_dispatched_to_worker` 는 지웠다. 제품에서 부르는 곳이 없었다. 그 함수를 부르던 시험 세 곳은 `settle_from_worker_state` 에 `Worker_queued` 를 넣는 호출로 바꿨다. 두 곳은 장부가 전과 같이 `Dispatched_to_worker` 로 간다. 한 곳은 다른 인스턴스의 답이라 전과 같이 거절된다.

장부를 여는 판단은 이렇게 부른다.

```ocaml
(* lib/patchbay_addon/patchbay_addon_chain.ml *)
  let* stored = read_receipt ~masc_dir ~request_id in
  match Laws.claim_of same_dispatch stored proposed with
  | Laws.Opens ->
      let* () = write_receipt_atomic ~masc_dir proposed in
      Ok (Opened proposed)
  | Laws.Goes_on held -> Ok (Held held)
  | Laws.Names_another -> Error (...)
```

- 답은 둘이다. `Opened` 를 받은 driver 만 Act 를 보내고, `Held` 를 받으면 그 장부를 이어 간다. 전에는 있던 장부의 단계를 이름 셋으로 갈라 답했고, driver 는 셋을 똑같이 다뤘다. 단계는 장부에 적혀 있다.
- 읽지 못한 장부는 표에 묻지 않는다. 오류로 끝나고 아무것도 보내지 않는다.

Lane 을 읽은 값으로 장부를 옮기는 판정도 뽑은 함수가 한다.

```ocaml
(* lib/patchbay_addon/patchbay_addon_chain.ml *)
let read_worker ~masc_dir ~now ~request_id ~instance_id
    ~never_reached ~no_longer_held ~records_removed reading =
  let* () = require_non_blank ~field:"never_reached" never_reached in
  let* existing = require_existing_receipt ~masc_dir ~request_id in
  let* () = require_recorded_instance existing ~instance_id in
  let* moved =
    write_step ~masc_dir ~settled_at:(Some now)
      ~refused:(settlement_refused existing) existing
      (Laws.read String.equal String.equal
         never_reached
         (format_abort_reason ~tag:outcome_unknown_tag (Some no_longer_held))
         (format_abort_reason ~tag:outcome_unknown_tag (Some records_removed))
         (law_phase existing.phase) (law_reading reading))
  in
  Ok (settlement_of moved)
```

- `reading` 은 Lane 을 읽은 값이고 셋 가운데 하나다. 영수증이 있으면 `Holds`, 영수증이 없고 인스턴스의 기록이 있으면 `Holds_none`, 영수증도 기록도 없으면 `Records_gone` 이다. `law_reading` 이 표의 값으로 옮긴다. 2층이 이 모양으로 바꿨다. 3층에서는 영수증이 있거나 없는 둘이었다.
- driver 의 `advance` 는 Lane 을 읽어 이 함수에 넘긴다. 영수증이 없을 때 무엇을 적을지 고르던 갈래는 driver 에서 없어졌다. driver 는 사유 문장 셋을 함께 넘긴다. `advance` 가 빚진 일을 따라 걷는 것은 그대로다. aborted 가 적히면 이어서 닫는다.
- 판정은 `read_worker` 가 다시 읽은 장부의 단계로 한다. 전에는 driver 가 앞서 읽은 단계로 갈래를 골랐다. 호스트는 `ledger_mutex` 를 쥐고 driver 를 부르니(§1.4) 두 단계는 같다.
- 3층은 장부에 적히는 사유 문자열을 바꾸지 않았다. 2층이 사유 하나를 더했다. 인스턴스의 기록이 지워졌다는 문장이다. `read_worker` 는 「워커에 닿지 않음」 문장을 그대로 표에 넘기고, 「결과 모름」 문장 둘에는 `outcome_unknown:` 을 앞에 붙여 넘긴다. Lane 이 준 사유에는 `law_worker` 가 `failed_before_effect:` 나 `outcome_unknown:` 을 붙인다. 붙이는 함수는 전과 같은 `format_abort_reason` 이다. 시험 넷이 이 문자열 다섯을 본다(`test/patchbay_addon/test_patchbay_addon.ml` 의 `test_driver_refused_and_unanswered_act`, `test_driver_keeps_instance_and_closes_lost_requests`, `test_driver_closes_removed_records_as_unknown`, `test_chain_receipt_lifecycle_and_recovery`). `test_read_worker_closes_by_phase_and_reading` 은 `read_worker` 를 직접 불러 단계와 읽은 값의 조합마다 적히는 사유를 본다.
- `send` 가 Lane 을 읽지 않고 바로 그만두는 세 경우는 `abort_before_worker` 를 그대로 부른다. 전제 A9 는 남는다.

### 4.2 Lane 영수증

네 함수는 사건을 만들어 `next` 에 묻고, 받은 답을 영수증의 상태로 쓴다. 4층이 이 모양으로 바꿨다. 손으로 적는 상태는 새 영수증의 첫 `Queued` 하나다(5253). 표에는 첫 상태를 주는 함수가 없다.

```ocaml
(* lib/lane_addon/lane_addon_action.ml 과 lane_addon_action.mli *)
type state = Lane_action_laws.state =
  | Queued | Running | Confirmed | Failed_before_effect | Outcome_unknown
type package_status = Lane_action_laws.package_status =
  | Package_confirmed | Package_failed_before_effect | Package_outcome_unknown

(* lib/lane_addon/lane_addon_runtime.ml *)
let move ~saved (receipt : Lane_addon_action.receipt) event =
  Option.map (fun state -> {receipt with Lane_addon_action.state})
    (Lane_action_laws.next saved event)
```

표는 상태만 정한다. `detail`·`executor`·`result` 는 자리마다 지금처럼 채운다. 영수증을 바꾸는 자리는 열한 곳이다.

- `Running` 으로 갈 때는 `executor` 만 적는다. `detail` 은 건드리지 않는다(1389). 그 저장이 실패하면 `Queued` 영수증에서 다시 만든다. 그래서 `executor` 가 비어 있다(1392).
- 워커가 끝났을 때와 끝 상태 저장이 실패했을 때는 앞 `detail` 뒤에 잇는다(1291, 1445~1447).
- 나머지 자리는 `detail` 을 새 문장으로 바꾼다. 패키지의 답을 받은 자리는 `result` 도 적는다(1415~1417).

열한 곳은 §1.2 의 13곳과 세는 법이 다르다. 새 영수증의 첫 `Queued` 는 뺐다. `finalize_actions` 의 두 갈래(1306, 1310)와 `retained_action_unlocked` 의 두 갈래(5161, 5163)는 한 자리씩으로 셌다. 상태는 두고 `detail` 만 바꾸는 자리(1432~1433)를 더했다.

`next` 가 `None` 을 주면 영수증을 그대로 둔다. 제품에서 `None` 이 실제로 나오는 자리는 읽는 쪽 하나다. 끝난 영수증을 읽었을 때다(5165). 나머지 열 자리의 `None` 갈래는 전제 A13 이 지켜지면 지나가지 않는다. 그래도 그 갈래를 말없이 지나가게 쓰지 않는다. 자리마다 오류로 남긴다.

- `perform_action` 의 일곱 자리는 예외 `Action_move_refused` 를 낸다. 워커가 실패로 끝나고, `finalize_actions` 가 하던 요청의 영수증에 끝 상태를 쓴다. `Running` 으로 가는 자리(1389)도 그렇게 끝나니 워커를 부르지 않는다. 예외 없이 그냥 돌아오면 워커가 그 요청을 쥔 채 남기 때문이다(1387). 끝 상태 저장이 실패했을 때 쓸 영수증은 저장하기 전에 표에 물어 둔다. 저장이 낸 예외를 이 예외가 가리지 않는다.
- `finalize_actions` 의 두 자리는 오류 로그를 남기고 영수증을 그대로 둔다. 워커가 이미 끝난 뒤다.
- `admit_action` 의 한 자리는 그 요청에 `Runtime_failed` 로 답한다.

표의 정리가 막는 갈래가 둘 더 있다. 읽는 쪽에서 끝난 영수증에 표가 다음 상태를 주면 읽기가 오류로 끝난다(`a_settled_receipt_stays`). `admit_action` 에서 `admission_of` 의 답이 앞 영수증이 있는지와 어긋나면 `Runtime_failed` 로 답한다(`only_a_request_without_a_receipt_is_taken`).

영수증의 상태를 보고 상태와 문장을 `match` 하나로 고르는 자리가 둘이었다(1305~1311, 5160~5166). 4층 뒤에는 그 `match` 가 문장만 고른다.

Lane 의 `detail` 은 장부의 중단 사유가 된다(`patchbay_addon_chain.ml:447~448`, `:924~931`). 한 자리라도 다르게 채우면 장부에 적히는 사유가 달라진다. 증거를 저장할 때는 `Running` 영수증이 출처(`sources`)로 통째로 함께 적힌다(1421~1422, 1429).

메모리에만 두는 중간 값(1415)은 표의 상태가 아니다(§3.1). 그 값에 적는 상태는 결과를 지키지 못하면 쓸 상태다. 그래서 `Result_not_kept` 로 표에 물어 얻는다.

Lane 의 상태와 패키지 답은 뽑은 타입과 생성자가 같다(`lib/lane_addon/lane_addon_action.ml:2`, `:8`). 그래서 뽑은 타입을 그대로 다시 내보낸다. 두 선언이 어긋나면 컴파일이 실패한다. 등식은 인터페이스에도 적는다(`lib/lane_addon/lane_addon_action.mli:3`, `:16`). 인터페이스가 등식을 감추면 `lane_addon_runtime.ml` 에서 두 타입이 서로 다른 타입으로 보이고 `move` 가 컴파일되지 않는다. `lib/librarian/librarian_bottom.mli:24` 가 같은 방법을 쓴다. Lane 쪽에는 타입을 옮기는 함수가 없다.

`admit_action` 은 앞 영수증이 있는지, 요청자와 입력이 같은지를 `admission_of` 에 넘겨 답을 받는다.

`saved` 는 저장을 확인한 마지막 상태다. 메모리의 `receipt.state` 가 아니다. `perform_action` 은 끝 상태를 저장하기 전에 메모리의 영수증을 그 상태로 바꿔 둔다(1443). 그때 워커가 끝나면 `finalize_actions` 는 메모리 값이 `Confirmed` 여도 `Outcome_unknown` 을 쓴다(1308~1311). 메모리 값을 표에 넣으면 「끝난 영수증은 그대로」가 되어 동작이 달라진다. 그래서 4층은 하던 요청마다 저장을 확인한 상태를 따로 들고, 그 값을 표에 넣는다. `current_action` 의 `Action_in_progress` 가 그 상태를 영수증 옆에 `saved` 로 든다.

그 값은 워커 쪽이 제 저장을 확인했을 때만 고친다. 읽는 쪽은 파일에서 읽은 상태를 표에 넣고(5160), 워커가 든 값은 고치지 않는다. 읽는 쪽이 잠금을 쥐고 파일을 읽는 동안(5147) 워커가 끝나면(2017, 2022), `finalize_actions` 가 잠금을 얻기 전에(1299) 읽는 쪽이 그 영수증을 끝 상태로 먼저 고쳐 쓴다(5154~5168). 지금 `finalize_actions` 는 하던 요청이면 그 위에 다시 쓴다(1304~1314). 읽는 쪽이 워커가 든 값까지 고치면 표가 `None` 을 주어 다시 쓰지 않고, `detail` 이 지금과 달라진다. 이 순서는 코드를 읽어 찾았고 재현하지 않았다.

### 4.3 바뀌지 않는 것

- 영수증과 장부의 저장 형식. 중단 사유는 문자열 그대로이고 `String.equal` 로 견준다.
- 두 잠금, 저장 순서, 관찰자, 신호 id.
- 동작. 3층과 4층은 판정하는 자리를 옮길 뿐이다. 기존 시험이 그대로 통과하는지로 확인한다.
  - 기존 시험이 보지 않는 것이 둘 있다. 그래서 4층은 `detail`·`executor`·`result` 를 채우는 식을 그대로 두고 상태를 정하는 식만 바꾼다. PR 리뷰가 열한 자리를 하나씩 본다. 자리마다 표에 넣는 값이 저장을 확인한 상태인지, 닿지 않는 `None` 갈래를 오류로 남기는지 본다(§6).
    - `detail`. Lane 이 쓴 영수증의 `detail` 을 보는 시험은 두 곳이다(`test/test_patchbay_addon_act.ml:742`, `test/test_lane_addon_actions.ml:498~501`). 앞 시험은 호스트가 준 문장을, 뒤 시험은 끝 상태 저장이 실패했을 때 잇는 모양을 본다. Lane 사유 문자열 13개 가운데 두 시험에 나오는 것은 둘이다. 나머지 열하나는 Lane 이 쓴 값으로는 어느 시험도 보지 않는다. 그 가운데 하나는 장부 시험이 손으로 적은 영수증에 나온다(`test/patchbay_addon/test_patchbay_addon.ml:1117`). 그 시험은 그 영수증을 읽은 장부의 사유를 본다(`test/patchbay_addon/test_patchbay_addon.ml:1125`). `Running` 영수증의 `detail` 과 워커가 도중에 끝난 영수증의 `detail` 도 보지 않는다.
    - 표에 넣는 저장된 상태. 저장을 확인한 상태 대신 메모리의 `receipt.state` 를 넣어도 기존 시험이 통과하는 자리가 둘이다. 증거 저장이 실패한 자리(1432)에서는 상태가 같게 나오고 `detail` 만 달라진다. `finalize_actions` 에서는 패키지의 답을 받은 뒤 끝 상태 저장이 끝나기 전에 워커가 끝나는 길이 그렇다(§4.2). 그 길을 지나는 시험을 찾지 못했다. 영수증과 증거의 저장을 가로채는 시험 여섯 곳을 읽었고, 저장을 붙잡은 채 워커를 끝내는 시험은 없다.

## 5. 경계

### 5.1 증명이 덮는 것

- 증명은 호스트 코드에 대한 것이다. Add-on 패키지에 증명을 요구하지 않는다. 증명이 없다고 설치나 실행을 막지 않는다.
- 증명은 「호스트가 약속대로 판정한다」를 말한다. 워커가 일을 맞게 했는지, 워커의 답이 참인지는 말하지 않는다(A8). 패키지의 워커 안은 작성자가 구현하고 시험한다. webhook 동작에서 POST 를 보내고 HTTP 결과로 답을 정하는 호스트 코드도 증명 밖이다.
- 잠금, 파일, 프로세스 수는 전제다(§3.5).

### 5.2 지워지는 영수증

2층이 고쳤다. 고치기 전에는 워커가 돈 요청의 장부가 「워커에 닿지 않음」으로 닫힐 수 있었다. 이 절의 줄 번호는 고치기 전 코드의 것이다(§1).

고치기 전의 코드.

- 지우는 쪽. `remove_superseded` 가 인스턴스의 영수증 폴더를 지운다(`lane_addon_runtime.ml:4134`). 대상은 `Lane_addon_superseded.plan` 이 고른다(`lane_addon_superseded.ml:59`). 아래가 모두 맞아야 지운다.
  1. 저장된 상태가 떼어짐이다. 네이티브 자원을 남긴 떼어짐(`Native_retained`)은 빠진다(`lane_addon_runtime.ml:4073~4078`).
  2. 주인 선언이 적혀 있고, 인스턴스 id 에서 읽은 시각이 지금보다 뒤가 아니다(`lane_addon_superseded.ml:32~35`, `:78~82`).
  3. 이 프로세스가 쥔 인스턴스 목록에 없고 치우는 중도 아니다(`lane_addon_runtime.ml:4099`).
  4. 주인 선언에 막는 결함이 없다(`lane_addon_runtime.ml:4100~4101`).
  5. 주인·소스·revision 이 같은 더 새 인스턴스가 있다. 그중 가장 새 인스턴스는 지우지 않는다(`lane_addon_superseded.ml:85~88`).
  6. 그 가장 새 인스턴스와 보이는 범위가 같다(`lane_addon_superseded.ml:90`).
  7. 상태를 저장하지 않는 패키지다. 저장하는 패키지면 주인과 패키지가 같은 더 새 인스턴스가 있고 그 runtime 이 같아야 한다(`lane_addon_superseded.ml:63~75`).
- 바인딩이 이미 지워지고 폴더만 남은 인스턴스의 폴더도 지운다(`lane_addon_runtime.ml:4108~4126`).
- 바인딩을 지우지 못한 인스턴스의 폴더도 지웠다(`lane_addon_runtime.ml:4144~4149`).
- 그 인스턴스로 보낸 요청의 장부가 열려 있는지는 조건에 없다.
- 읽는 쪽. 영수증 파일이 없으면 `retained_action_unlocked` 는 `None` 을 준다(5149). `retained_action` 은 그 `None` 을 그대로 돌려줬다. 「받은 적 없음」과 「지워짐」을 가르지 않았다. 장부는 `None` 을 단계에 따라 「워커에 닿지 않음」 또는 「결과 모름」으로 적었다(3층 전에는 driver 가 골랐다, `patchbay_addon_driver.ml:68~86`).
- 장부를 보는 조건은 없지만, 다른 조건 때문에 지워지지 않는 경우가 둘 있다.
  - 워커가 요청을 쥔 동안은 3번이 막는다. 워커가 끝나면 Lane 은 끝 상태를 저장하고 관찰자를 부른 뒤에 인스턴스를 그 목록에서 뺀다(`lane_addon_runtime.ml:2017~2021`).
  - 5번 때문에 같은 선언·같은 revision 의 가장 새 인스턴스는 남는다. 지울 목록은 설정 패스가 새 인스턴스를 붙이기 전에 짠다(`lane_addon_runtime.ml:6103~6112`). 그래서 지워지는 인스턴스에는 앞선 패스가 저장한 더 새 인스턴스가 이미 있다.
- 남는 경우는 장부가 열린 채 그 인스턴스가 조건을 모두 채울 때다. 열린 장부를 읽는 때는 셋이다. 관찰자가 시켰을 때(`lib/patchbay_runtime.ml:2630`), 서버가 시작할 때(`lib/server/server_bootstrap_maintenance.ml:528`), 같은 사건이 다시 왔을 때(`lib/patchbay_runtime.ml:1248`)다. 앞의 두 읽기가 돌지 않았거나 실패하면 장부는 열린 채 남는다(`lib/patchbay_runtime.ml:2628~2629` 의 주석).
- 읽기와 지우기 가운데 어느 쪽이 먼저 끝나는지를 정하는 코드는 찾지 못했다. Lane 은 끝난 인스턴스를 목록에서 빼면서 설정 패스를 깨운다(`lane_addon_runtime.ml:1100~1102`). 관찰자가 시킨 읽기는 그보다 먼저 다른 fiber 에 맡겨진다(`lib/patchbay_runtime.ml:2622~2624`). 서버가 시작할 때도 설정 서비스의 첫 패스(`lib/server/server_bootstrap_maintenance.ml:524`, `lib/pulse/pulse.ml:171`)와 회복이 따로 돈다.

닿는 길.

- 같은 선언·같은 revision 에 인스턴스가 둘이 되는 일은 워커가 끝난 뒤 같은 선언이 다시 붙을 때마다 생긴다. 워커가 죽거나 멈췄을 때, 다시 시작을 청했을 때, 선언을 껐다 켰을 때, 서버가 다시 시작했을 때다. revision 은 선언의 id, run, manifest 경로, 패키지, binding 으로 만든다. 켜짐·꺼짐은 들어가지 않는다(`Lane_addon_config`).
- 옛 인스턴스의 기록은 새 인스턴스를 붙인 다음 패스에서 지워진다. 패스는 서버의 유지 주기마다 돌고, 그 사이에 패스를 깨우는 호출이 다섯 곳에 있다(`configuration_nudge`).
- 워커가 끝났을 때의 장부 읽기는 새 인스턴스를 붙일 패스보다 먼저 맡겨진다. 그 읽기가 돌지 않았거나 오류로 끝난 장부만 열린 채 남는다. 서버가 도는 동안 열린 장부를 주기적으로 다시 읽는 코드는 없다.
- 그래서 이 길은 앞선 장부 읽기가 한 번 실패한 뒤에만 닿는다. 그 실패가 운영에서 몇 번 있었는지는 세지 않았다. 운영에서 이 일이 생겼다는 보고는 없다.

재현 시험.

- 시험 `test_a_receipt_whose_instance_records_were_removed_does_not_close_as_never_reached`(`test/test_patchbay_addon_act.ml`)는 진짜 Lane 과 진짜 설정 패스로 그 디스크 상태를 만든다.
  1. 관찰자를 끈 채 동작을 보낸다. 워커가 confirmed 로 끝낼 때까지 기다린다.
  2. 장부를 Act 를 보내기 전의 단계로 되돌린다. 장부 파일을 지우고 같은 값으로 다시 연다.
  3. 선언을 껐다 켠다. 다른 인스턴스가 붙을 때까지 기다린다. 선언이 같으니 revision 도 같다.
  4. 설정 패스를 돌린다. 옛 인스턴스의 기록이 없어질 때까지 되풀이하고, 그 영수증도 없는지 본다.
  5. 서버가 시작할 때 도는 회복(`recover_addon_acts`)을 부른다.
  6. 장부가 닫힌 사유를 본다. 완료 신호가 나가지 않았는지, 워커가 한 번만 불렸는지도 본다.
- 고치기 전 커밋에서 이 시험은 6번에서 실패했다. 5번에서 장부가 「워커에 닿지 않음」(`the worker holds no such request`)으로 닫혀 있었다. 워커는 그 요청을 한 번 돌렸다. 같은 묶음의 나머지 13개는 통과했다.
- 고친 커밋에서는 이 시험이 통과한다. 못 읽은 기록을 보는 Lane 시험(`test_an_unreadable_binding_fails_the_reading`)도 통과한다. 둘 다 큰 `masc` 라이브러리를 링크하는 시험이라 CI 의 `test.yml` 로 돌렸다(2026-12-19). 실행 번호와 통과 수는 2층 PR 본문에 적었다.
- 2번은 시험이 손으로 한다. 답이 장부에 닿지 않는 길을 시험이 밟지는 않는다. Act 가 답하지 못했거나 보내다 예외·취소가 난 길이다. 시험은 그 길이 남기는 파일에서 시작한다.

고친 것.

- 읽는 쪽이 세 갈래로 답한다(`Lane_addon_action_dispatch.retained_action`). 영수증이 있다. 영수증이 없고 인스턴스의 기록은 있다. 영수증도 기록도 없다.
- 기록 파일을 읽지 못하면 세 갈래 가운데 어느 것도 아니다. 읽기가 오류로 끝나고 장부는 움직이지 않는다. 파일을 여는 호출은 파일이 없는 자리에서도 실패할 수 있어서, 못 읽은 것을 「기록은 있다」로 치면 지워진 기록이 「워커에 닿지 않음」으로 적힌다.
- 읽는 순서는 영수증이 먼저, 기록이 나중이다. 거꾸로 읽으면 두 읽기 사이에 지워진 인스턴스가 「기록은 있고 영수증은 없다」로 보인다.
- 지우는 쪽은 기록을 지우지 못한 인스턴스의 폴더를 그 패스에서 남긴다(`remove_superseded`). 기록을 먼저, 폴더를 나중에 지우는 순서는 전과 같다.
- 장부는 셋째 갈래를 「결과 모름」으로 적는다(표의 `read`, §3.1). 사유는 `outcome_unknown:the instance's records were removed` 다. 위 시험은 6번에서 이 사유를 기대한다.
- 새 저장 상태도 Gate 도 없다. 저장 형식은 그대로다.
- 일정이 아직 빚진 동작의 영수증 폴더는 그 일정이 닫힐 때까지 남긴다(`keep_owed_receipts`, §3.6. 2026-12-23). 기록은 전처럼 지운다.

기록이 없는 것을 「지워졌다」로 읽는 까닭은 이렇다. 장부는 살아 있다고 보인 인스턴스만 적는다(`resolve_live_instances`). Lane 은 인스턴스를 살아 있다고 올리기 전에 그 기록을 쓴다(`attach_live_entry`). 그래서 장부에 적힌 인스턴스에는 기록이 있었다.

남는 것.

- 신호를 잃는 경우. 워커가 confirmed 로 끝낸 요청의 기록이 지워진 뒤에 읽은 장부는 「결과 모름」으로 닫히고 신호가 나가지 않는다(J6). 장부가 어느 단계였든 같다. 이것까지 막으려면 §8.2 의 2번이 필요하다.
- 워커에 닿지 않은 요청이 「결과 모름」으로 닫히는 경우. 기록이 없는 인스턴스의 요청은 워커에 닿았든 아니든 「결과 모름」이다. 기록이 바로 지워지는 인스턴스도 있다. 관찰을 한 번도 저장하지 않고 자원 없이 떼어진 인스턴스는 떼어질 때 기록이 지워진다(`leaves_no_record`). 동작을 다시 보내지 않는 것은 어느 쪽이든 같다.
- 기록을 지우는 자리는 `remove_superseded` 말고 둘이 더 있다. `persist` 의 `leaves_no_record` 갈래와 재시작 뒤의 회수다. 둘 다 영수증 폴더는 지우지 않는다. 남은 폴더는 뒤의 패스가 지운다.

네 층 뒤에 고친 것. 2층을 넣을 때는 아래 두 길이 남았고, 두 길 모두 「워커에 닿지 않음」이 거짓으로 적힐 수 있었다.

- 지워진 기록이 다시 쓰이던 길(전제 A14). 인스턴스의 상태를 저장하는 `persist` 는 기록 파일을 쓴다. 떼는 쪽은 걸려 있는 호출을 기다리지 않고, 이 프로세스가 쥔 인스턴스 목록(`m.entries`)에서 그 인스턴스를 뺀다(`release_detached`). 그 뒤의 설정 패스는 그 인스턴스의 기록과 영수증을 지울 수 있다. 다시 쓰인 기록이 남아 있는 동안 그 인스턴스의 `Preparing_dispatch` 장부를 읽으면 「워커에 닿지 않음」이 적혔다(§3.3 의 셋째 정리). 코드를 읽어 찾았다. 운영에서 재현하지는 않았다.
  - 목록에서 빠진 인스턴스에 `persist` 를 부르는 길이 넷 있었다. 셋은 걸려 있던 호출이 결과를 모르는 채 끝나는 곳이다(`call_operator`, `call_manager_browser_service`, `call_exported_tool_on_owner`). 이 셋은 지워진 기록을 다시 쓸 수 있었다.
  - 넷째는 떼기의 끝에서 상태를 저장하는 `detach_entry` 다. 워커 정리가 바로 끝나면 인스턴스가 목록에서 먼저 빠지고 이 저장이 뒤에 왔다. 다만 `detach_entry` 를 부르는 쪽은 모두 설정 잠금(`configuration_mutex`)을 쥐고 있고, 설정 패스는 지울 기록을 그 잠금 아래에서 고른다. 그래서 넷째가 지워진 뒤에 쓰는 순서는 찾지 못했다. 같은 규칙으로 함께 막았다.
  - `persist` 는 그 목록에 없는 인스턴스의 기록을 쓰지 않는다(`holds`). 붙일 때의 첫 저장만 목록에 넣기 전에 쓴다(`attach_live_entry`).
  - 목록에서 빼는 일은 저장과 같은 잠금(`persistence_mutex`) 아래에서 한다. 먼저 시작한 저장이 끝난 뒤에 빠지고, 빠진 뒤에 시작한 저장은 쓰지 않는다. 이 항목은 찾아낸 순서를 막지 않는다. 바로 위 항목의 검사가 파일을 쓰는 동안에도 참이게 한다.
  - 세 곳은 함수 하나(`end_after_unknown_effect`)를 부른다. 그 함수는 이미 떼어진 인스턴스를 그대로 둔다. 전에는 떼어진 인스턴스를 실패 상태로 되돌리고 워커 정리를 한 번 더 돌렸다. 그 정리가 성공하면 해제를 확인했다는 사건(`Release_confirmed`)이 한 번 더 나갔고, 실패하면 해제가 끝나지 않았다는 사건(`Release_incomplete`)이 나갔다.
  - 선언 없이 붙인 인스턴스의 떼기에서 워커 정리가 바로 끝나면, Detach 의 답이 인스턴스가 목록에서 빠지기 직전에 나갈 수 있다. 전에는 빠진 뒤에 나갔다. 선언이 있는 인스턴스는 답하기 전에 선언 파일을 지우느라 기다리므로 전과 같다. 정리가 오래 걸리는 떼기도 전과 같다. 설정 패스처럼 `detach_entry` 를 부르는 다른 곳도 같은 순서로 바뀐다. 이 순서에 기대는 곳은 찾지 못했다.
  - 시험은 둘이다. `test/test_lane_addon.ml` 의 `test_a_call_ending_after_its_detach_writes_no_record` 는 세 곳이 부르는 함수를 본다. 걸어 둔 내보낸 도구 호출이 Detach 뒤에 끊겨도 기록이 다시 쓰이지 않고 워커 정리가 한 번만 도는지 본다. `test/test_lane_addon_actions.ml` 의 `test_a_binding_is_written_only_while_the_instance_is_held` 는 넷째 길을 본다. 떼기가 기록을 쓸 때마다 인스턴스가 아직 목록에 있는지 본다. `holds` 검사와 잠금 가운데 하나만 있어도 이 시험은 통과한다. 둘을 따로 가르는 시험은 쓰지 않았다.
- 손으로 지우는 영수증(전제 A7). 설치 전 검사는 읽지 못하는 영수증 파일을 거절하고, 서버를 멈춘 뒤 지울 것을 안내한다. 전에는 그 파일 하나만 적었고 인스턴스의 기록은 남았다. 그 요청의 장부가 `Preparing_dispatch` 로 열려 있었으면 다음 시작의 회복이 「워커에 닿지 않음」을 적었다(§3.3 의 둘째 정리). 워커가 그 요청을 돌렸는지는 모른다. 영수증을 읽을 수 없었다. 영수증 형식을 바꾼 빌드를 설치하면 새 빌드가 읽지 못하는 옛 영수증이 이렇게 거절된다.
  - 이제 안내는 그 인스턴스의 기록을 먼저, 영수증을 나중에 적는다(`Lane_addon_store_preflight` 의 `receipt_with_binding`). 기록이 없으니 읽기는 「결과 모름」으로 답한다. 기록만 지우고 멈추면 영수증이 남아 다음 검사가 다시 거절한다.
  - 기록을 지우면 서버는 그 인스턴스의 워커를 기록으로 찾지 못한다. 서버가 정상으로 멈추고 워커 정리가 성공하면 남는 워커가 없다. 컨테이너는 워커를 맡은 switch 가 풀리면서 지워지고(`lane_addon_worker.ml`), 호스트 프로세스는 서버가 먼저 뗀다(`detach_native_for_shutdown`). 정리가 실패하면 서버 로그에 적힌다(`Lane Add-on worker cleanup failed`, `[Shutdown] LANE: … did not detach`). 그때 남은 워커는 아래의 죽은 서버와 같이 다룬다.
  - 서버가 죽으면 워커가 남는다. 기록이 있으면 다음 시작이 기록에 적힌 값으로 치운다(`historical_detach`). 기록이 없으면 컨테이너는 라벨로 찾는 훑기가 지운다(`engine_control.sweep`). 이 훑기는 선언이나 남은 기록이 쓰는 runtime 에서만 돈다. 상태를 저장하는 패키지의 컨테이너는 같은 설치가 다음에 시작할 때도 지운다(`Lane_addon_slot.claim`).
  - 죽은 서버가 남긴 호스트 프로세스의 자리(`native-claims/<설치 digest>`)는 같은 설치가 다음에 시작할 때 넘겨받는다(`prepare_native`). 선언이 없어진 설치의 자리는 그 설치를 다시 선언할 때까지 남는다.
  - 기록은 그 설치가 저장한 상태를 누가 볼 수 있고 어느 runtime 의 것인지도 말한다. 서버는 같은 패키지의 남은 기록을 보고, 같은 설치 id 를 그 상태를 덮지 못하는 보이는 범위나 다른 runtime 으로 선언하면 거절한다(`preserve_state_owner`). 더 넓은 범위와 다른 Keeper 의 범위가 덮지 못하는 범위다. 기록을 지우면 같은 설치가 다시 붙어 새 기록을 쓸 때까지 이 거절이 없다. 그 설치의 다른 기록이 남아 있으면 거절은 그대로다.
  - 읽지 못하는 기록을 거절했을 때의 안내도 그 기록을 지운다(`scan_bindings`). 잃는 것은 위의 워커 찾기와 상태의 주인이다. 호스트 프로세스의 자리를 거절했을 때의 안내는 자리와 기록, 관찰 폴더를 지운다(`scan_native_claims`).
  - 그 인스턴스의 다른 영수증은 안내에 넣지 않는다. 읽을 수 있는 영수증은 참을 말한다. 다만 새 빌드의 첫 설정 패스가 기록 없는 인스턴스의 폴더를 지운다. 남은 기록 가운데 인스턴스 id 를 읽지 못하는 것이 하나라도 있으면 그 패스는 폴더를 지우지 않는다. 기록 목록을 읽지 못한 패스도 지우지 않는다. 폴더가 지워진 뒤에 읽은 장부는 「결과 모름」으로 닫힌다(위의 신호를 잃는 경우).
  - 운영자가 안내와 달리 영수증만 지우면 전과 같다. 서버는 그것을 알 수 없다.
  - 시험은 검사가 적는 삭제 대상을 본다(`test/test_deployment_store_directories.ml` 의 `test_lane_addon_actions`). 기록이 없으면 영수증만, 기록이 있으면 기록과 영수증이다.

### 5.3 취소된 Act

코드를 읽어 찾은 가능성이다. 재현하지 않았다. 2층에서 남은 진입점을 읽었다. 다른 도메인에서 Act 를 보내는 길은 찾지 못했고, 고친 것은 없다.

확인한 것.

- 호스트는 `ledger_mutex` 를 쥐고 Act 를 보낸다(`patchbay_addon_host.ml:221`). Lane 은 그 요청을 주인 도메인(owner domain)에서 받는다(`Eio_context.run_on_owner_domain`, `lane_addon_runtime.ml:5300`).
- 보내는 fiber 가 주인 도메인에 있으면 Lane 이 받는 일도 그 fiber 안에서 돈다(`lib/eio_context/eio_context.ml:203`). 그 fiber 가 끝나면 받는 일도 끝난다.
- 보내는 fiber 가 다른 도메인에 있으면 주인 도메인에 일을 맡기고 답을 기다린다(`lib/eio_context/eio_context.ml:214~215`). 기다리다 취소되면 호스트는 잠금을 놓고 나간다. 맡긴 일은 주인 도메인에서 계속 돈다. 장부는 `Preparing_dispatch` 에 남는다.
- Task, webhook, 호스트 신호, 도구 호출, Keeper 턴 끝, Add-on 관찰자에서 시작한 라우팅은 서버의 루트 switch 에 딸린 fiber 에서 돈다(`on_server_fiber` `lib/patchbay_runtime.ml:2365`, `dispatch_tool_envelope` `:2518`, `fork_for_addon` `:2615`, `after_turn` `:2885`). 그 fiber 는 주인 도메인에 있고, 서버가 멈출 때 취소된다.
- 서버가 도메인을 더 만드는 곳은 다섯을 찾았다. HTTP 를 받는 도메인(`lib/server/server_accounts.ml:707~713`. 기본으로 꺼져 있다, `lib/config/env_config_runtime.ml:349`), executor pool 셋(`lib/core/domain_pool.ml:22`, `lib/keeper_runtime/keeper_event_queue_snapshot_codec.ml:14`, `packages/agent_core/lib/execution_runtime.ml:87`. 셋째는 서버가 `lib/server/server_runtime_bootstrap.ml:1116` 에서 켠다), 막히는 호출을 맡는 도메인(`lib/fs_compat/systhread_host.ml:166`)이다.
- 부른 쪽 fiber 에서 그대로 라우팅하는 진입점은 여섯을 찾았다. 넷은 서버의 switch 에 딸린 fiber 에서 돈다. 일정(`schedule_tick`)은 일정 러너의 fiber, 자기 커서를 가진 생산자(`emit_kept`)는 생산자의 fiber, 검사 끝(`publish_check_end`)은 검사를 돌린 fiber 와 유지 fiber 다. walk 끝(`walk_exits` 가 돌려주는 `send`)은 그런 fiber 셋에서 불린다. walk 를 돌린 fiber(`Patchbay_walk_host.live_ground` 가 주인 도메인의 루트 switch 에 fork 하고, 다른 도메인에서는 주인 도메인에 맡긴다), `offer_host_signals` 가 서버의 switch 에 띄우는 fiber(유지 주기와 서버 시작에서 불린다), 서버가 시작할 때의 회수(`recover_walks`)다. 그 밖에, 같은 사건이 결과를 아직 내보내지 않은 walk 영수증을 가리키면 그 사건을 라우팅하던 fiber 가 내보낸다(`Patchbay_walk_host.held`). 그 fiber 는 그 사건이 들어온 진입점이 정한다. walk 의 out jack 은 다른 호스트 신호와 같은 종류로 읽힌다(`Patchbay_jack_rings.source`). walk 끝에서 Add-on 동작으로 가는 cable 을 따로 막는 검사는 찾지 못했다. 둘은 부른 쪽의 fiber 에서 돈다. 게시판 신호(`observe_board_signal`)는 게시판에 쓴 쪽, 승인 순간(`observe_approval_moment`)은 승인을 청하거나 정한 쪽이다.
- HTTP 를 받는 도메인을 켜도 요청 처리는 주인 도메인으로 넘어간다(`Server_http_ingress` 의 `owner_relay`). 넘기지 않는 라우트는 liveness GET 둘과 IDE LSP 의 WebSocket 하나다. 그래서 HTTP 로 들어온 게시판 쓰기와 승인 결정은 주인 도메인에서 돈다.
- 풀과 스레드에 일을 맡기는 호출은 701곳이다(2026-12-18 의 main, `lib` 와 `packages`). 맡기는 closure 의 본문에서 게시판 쓰기, 승인 대기열, 패치베이 라우팅을 직접 부르는 곳은 없었다. 모듈 이름 열하나를 스크립트로 찾았다. 나온 아홉 곳은 게시판 읽기 넷과 Lane 함수를 부르는 GraphQL 리졸버 다섯이다. Lane 함수는 스스로 주인 도메인으로 넘어간다.

확인하지 않은 것.

- 풀에 맡긴 closure 가 다른 이름의 함수를 거쳐 게시판 쓰기나 승인 대기열에 닿는 경우. 위 검사는 closure 본문에 모듈 이름이 직접 나오는지만 봤다.
- walk 끝을 내보내는 fiber 는 fork 하는 switch 까지만 읽었다.
- Keeper 턴과 도구 호출이 도는 fiber 를 하나씩 따라가지는 않았다. 위에 적은 것(도구 호출과 Keeper 턴 끝의 라우팅은 서버의 루트 switch 에 딸린 fiber 에서 돈다)에 기댔다.
- 다른 도메인의 fiber 가 서버가 사는 동안 취소되는 경우가 있는가.

다른 도메인에서 보내는 길이 있다면, 취소된 뒤 같은 사건이 다시 올 때 §3.3 의 첫 정리와 같은 일이 생길 수 있다. 맡긴 일이 영수증을 저장하기 전이면 호스트가 Lane 을 읽고 「워커에 닿지 않음」을 적는다. 그 뒤 Lane 이 요청을 받아 워커가 돈다. 같은 사건이 다시 오지 않으면 어긋나지 않는다. Lane 이 끝났을 때 관찰자가 장부를 읽어 맞게 닫는다.

그런 길을 찾으면 고칠 후보는 `Eio_context.run_on_owner_domain_joined` 다(`lib/eio_context/eio_context.ml:221`). 부른 쪽이 취소돼도 맡긴 일이 끝난 뒤에 돌아온다.

### 5.4 이 RFC 가 닫는 것과 닫지 않는 것

닫는 것.

- 표가 정하는 판정을 고칠 때 약속이 깨지는 일. 표가 정하는 것은 영수증의 다음 상태, 장부를 열지 말지, 장부의 다음 단계, 장부가 빚진 일, 영수증이 없을 때 장부에 적을 결과다. 3층과 4층 뒤에는 제품이 표에서 뽑은 함수를 부른다. 판정을 바꾸려면 표를 바꿔야 하고, 약속이 깨지면 CI 의 Rocq 검증이 실패한다.
- 워커가 돈 요청이 그 기록이 지워진 뒤에 「워커에 닿지 않음」으로 적히는 경우(2층, §5.2).

표 밖에 남는 것.

- Lane 이 요청을 받는 순서(`admit_action`), 읽는 쪽이 주인 워커를 찾는 판정, 두 잠금, driver 가 보내고 읽는 순서. 4층 뒤에도 손으로 쓴 코드다.
- 장부 둘이 같은 동작을 청하는지 보는 `same_dispatch`. 패치, 케이블, 설치, 동작, 주제, 입력을 견준다. 표는 그 답을 받는다.
- 자리마다 어느 사건과 저장된 상태를 표에 넣는가, 워커를 부르는 자리, 새 영수증의 첫 상태(전제 A13). 4층 뒤에도 `perform_action` 의 갈래가 워커를 부른다(`lane_addon_runtime.ml:1397~1406`).
- 영수증의 `detail`·`executor`·`result` 를 채우는 코드. 표는 상태만 정한다. `detail` 은 장부의 중단 사유가 되고(§4.2), 지금 시험은 그 일부만 본다(§4.3).
- #58562 와 #58563 이 고친 규칙이 여기에 든다. 정리가 되지 않고 전제로 적힌다. #58562 는 A9, #58563 은 A10 과 A2 다.
- 장부 쪽에서 타입을 옮기는 함수 여섯(`law_outcome`, `outcome_of_law`, `law_phase`, `phase_of_law`, `law_worker`, `law_reading`), 표의 답을 장부에 쓰거나 driver 가 쓰는 꼴로 바꾸는 함수 셋(`write_step`, `settlement_of`, `owed_step`), Lane 영수증을 읽는 디코더(`decode_lane_action_receipt`, `patchbay_addon_chain.ml:353`), Lane 이 상태 이름을 쓰고 다시 읽는 표 둘(`lib/lane_addon/lane_addon_action.ml:10~11`, `:45~48`). 뽑은 코드가 아니다. 상태를 잘못 옮기면 표를 바꾸지 않고도 판정이 바뀐다(전제 A12). 타입을 보고 고르는 쪽(장부 쪽 함수 아홉과 Lane 이 쓰는 표)은 빠뜨린 갈래를 컴파일러가 잡는다. 이름을 읽는 표 둘은 문자열을 견준다. 이름 하나를 빠뜨려도 컴파일되고, 그 이름을 읽을 때 오류가 난다(`lib/lane_addon/lane_addon_action.ml:48`, `patchbay_addon_chain.ml:449`). 빠뜨린 이름과 잘못 이은 갈래는 시험이 잡아야 한다. 지금 시험이 보는 범위는 A12 에 적었다.
- Lane 이 영수증과 인스턴스의 기록을 읽어 세 갈래로 답하는 코드(`retained_action`)와, 호스트가 그 답을 장부의 값으로 옮기는 코드(`Patchbay_addon_host.lane` 의 `action_status`). 지우는 순서와 읽는 순서는 전제 A7 이다.
- 표에 없는 입력 검사. `abort_before_worker` 가 빈 사유를 거절하는 검사가 그렇다(`patchbay_addon_chain.ml:888`).

닫지 않는 것.

- 동작이 한 번도 돌지 않고 닫히는 경우. 약속은 「많아야 한 번」이다. 코드를 읽어 찾은 길이 둘 있고 재현하지 않았다. 두 길 모두 장부에 적힌 말은 참이고 동작은 돌지 않는다.
  - 장부를 여는 저장이 rename 뒤에 실패하면(`patchbay_addon_chain.ml:832`) 호스트는 Act 를 보내지 않고 장부를 읽어 「워커에 닿지 않음」으로 닫는다(`patchbay_addon_host.ml:248~254`). 같은 사건이 다시 와도 닫힌 장부라서 건너뛴다.
  - 장부를 연 뒤 Lane 이 영수증을 저장하기 전에 취소가 아닌 예외가 나면 호스트는 장부를 읽지 않고 거절로 답한다(`patchbay_addon_host.ml:258~265`). 장부는 `Preparing_dispatch` 에 남는다. 같은 사건이 다시 오면 Act 를 보내지 않고 Lane 을 읽어 「워커에 닿지 않음」으로 닫는다(`patchbay_addon_chain.ml:845~846`).
- 요청 id 를 무엇으로 만드는가. #58857 은 성공 한 건이 두 주제로 동작을 청한 일이었다.
- Keeper 쪽 송출 중복(#59122, #60033). 다른 길이다.
- 신호를 받는 쪽의 중복 제거.
- 워커 안의 동작.

## 6. 순서

층 하나가 PR 하나다. 층마다 시작하기 전에 그 층이 닫는 것과 남은 일을 다시 견준다.

| 층 | 바꾸는 것 | 닫는 것 | 확인 |
|---|---|---|---|
| 1 | 증명 두 묶음과 이은 정리, 뽑은 모듈 둘, 장부 쪽 모듈의 `dune`, 증명 문서의 표 둘. 제품은 아직 부르지 않는다 | 없다. 규칙을 한 곳에 적는다 | PR 의 Rocq 검증이 두 묶음을 포함해 통과한다. 묶음 사이 보고서를 손으로 돌려 두 묶음이 이어지는지 본다. `type-check` 통과 |
| 2 | §5.2 를 재현하는 시험과 고침. Lane 의 읽기가 세 갈래로 답하고, 지우는 쪽은 기록을 지우지 못한 인스턴스의 폴더를 남긴다. 표의 `read` 와 이은 모델을 거기에 맞춘다. 전제 A7 은 지우는 순서와 읽는 순서로 좁히고, 그 순서에서 J3 을 다시 증명한다. §5.3 은 남은 진입점의 도메인을 읽었고 고칠 곳을 찾지 못했다 | 돈 요청이 「워커에 닿지 않음」으로 적히는 경우 | 새 시험이 고치기 전에 실패하고 고친 뒤 통과한다. PR 의 Rocq 검증과 `type-check` 통과 |
| 3 | 패치베이 장부가 뽑은 함수를 부른다. driver 의 `advance` 는 Lane 을 읽은 값을 `read` 에 넘긴다(§4.1). 장부 라이브러리의 `libraries` 에 뽑은 모듈의 라이브러리를 더한다 | 장부 판정이 증명 없이 바뀌는 일 | `type-check` 통과. 기존 장부 시험이 그대로 통과. 장부 파일의 네 함수(`settle_from_worker_state`, `abort_before_worker`, `mark_emitted`, `owed_step`)에 다음 단계를 고르는 `match` 가 남지 않는다. driver 의 `advance` 에 영수증이 없을 때 적을 결과를 고르는 갈래가 남지 않는다 |
| 4 | Lane 영수증이 뽑은 함수를 부른다(§4.2) | 영수증 판정이 증명 없이 바뀌는 일 | `type-check` 통과. 기존 Lane 시험이 그대로 통과. Lane 의 상태 타입과 패키지 답 타입이 `.ml` 과 `.mli` 에서 뽑은 타입을 다시 내보낸다. 네 함수에서 상태를 손으로 적는 곳이 15곳에서 첫 `Queued` 하나로 준다. `state` 칸을 쓰는 식도 열한 곳에서 그 하나로 준다. 영수증을 바꾸는 열한 자리에서 `detail`·`executor`·`result` 를 채우는 식이 그대로이고, 사유 문자열 13개가 문자열 리터럴로 한 번씩 남는다. 자리마다 표에 넣는 값이 저장을 확인한 상태이고, 닿지 않는 `None` 갈래가 오류로 남는다(§4.2, §4.3) |
| 5 | 장부를 여는 `acquire_dispatch` 가 표의 `claim_of` 에 묻는다. 이은 모델 위에 사건이 여러 번 오는 역사를 얹는다(J7) | 있던 장부를 보고도 Act 를 다시 보내게 고치는 일 | PR 의 Rocq 검증과 `type-check` 통과. 장부 시험과 Act 시험이 통과한다. `acquire_dispatch` 에 단계를 고르는 `match` 가 남지 않는다 |

- 1층은 증명 문서의 표 둘에 줄을 더한다. 묶음 표(`proofs/README.md`)는 사용처 칸에 부르는 곳이 아직 없다고 적는다. 3층과 4층이 그 칸을 채운다. 묶음 사이 표(`proofs/COMPOSITION.md`)는 이은 정리 하나와, 그 가정을 견줄 제품 코드를 적는다.
- 뽑은 모듈 둘은 두는 자리가 다르다. 장부 라이브러리 `masc.patchbay_addon` 은 큰 라이브러리 `masc` 밖에 있고, `masc` 가 그것에 기댄다(`lib/patchbay_addon/dune:11~18`, `lib/dune` 의 `libraries` 목록). 장부 쪽 모듈을 `masc` 안에 두면 장부가 부를 수 없다. 그래서 `lib/patchbay_loop_laws/dune` 과 같은 모양의 따로 라이브러리로 두고, 3층에서 장부의 `libraries` 에 더한다(`lib/patchbay_addon/dune:18`). Lane 코드는 `masc` 안에 있다. Lane 쪽 모듈을 `lib/lane_addon/` 에 뽑으면 고칠 `dune` 이 없다. `lib/librarian` 에 뽑는 묶음들이 그렇게 한다(`proofs/suites.tsv`). 실험 나무는 두 모듈을 `dune` 없는 폴더 둘에 뽑았다.
- 넣은 순서는 1층, 3층, 2층, 4층이다. 3층을 2층보다 먼저 넣었다. 1층이 넣은 장부 쪽 모델은 제품이 부르기 전까지 손으로 맞춘 사본이었다(§7). 3층은 2층에 기대지 않는다.
- 2층은 §8.2 의 1번으로 고쳤다. 3층 뒤에 넣었으니 장부의 판정은 표의 `read` 를 고쳐서 바꿨다.
- 네 층을 넣은 뒤에 전제 A14 와 A7 이 지켜지지 않던 길을 PR 하나로 고쳤다(§5.2). 표와 증명은 바꾸지 않았다. 증명 파일은 머리말의 설명만 고쳤다. 시험 둘을 더하고 하나를 고쳤다.
- 2층의 시험은 선언을 껐다 켜서 revision 이 같은 새 인스턴스를 붙이고, 설정 패스를 더 돌려 옛 인스턴스의 기록을 지운다. 장부를 Act 를 보내기 전의 단계로 되돌리는 일은 시험이 손으로 한다(§5.2).
- 3층과 4층은 동작을 바꾸지 않는다. 그래서 새 시험을 쓰지 않는다. 2층은 동작을 바꾼다. 시험 넷을 더했다. Lane 과 설정 패스를 돌리는 시험 하나, 못 읽은 기록이 읽기를 오류로 끝내는지 보는 Lane 시험 하나, 가짜 Lane 을 쓰는 장부 시험 둘이다. 넷 다 통과한다. 첫 시험이 고치기 전 커밋에서 실패하는 것도 봤다(§5.2).
- 4층의 확인이 세는 15곳은 네 함수가 영수증의 상태가 될 생성자를 식으로 적은 곳이다(1306, 1310, 1318, 1389, 1392, 1412, 1415, 1436~1438, 1448, 5161, 5163, 5253, 5258). 표에 넣는 저장된 상태를 적은 곳은 세지 않는다. 4층 뒤에 남은 곳은 `admit_action` 이 새 영수증에 적는 `Queued` 하나다. 저장된 상태를 가르는 패턴 열 개는 식이 아니라서 세지 않는다.
- 생성자 없이 `state` 칸을 쓰는 식은 그 15곳에 들지 않는다. 그래서 따로 센다. 4층 전에 네 함수에서 `state` 칸을 쓰는 식은 열한 곳이었다(1292, 1389, 1392, 1412, 1415, 1442, 1448, 5161, 5163, 5253, 5258). 영수증을 바꾸는 열한 자리(§4.2)와는 다른 것을 센 수다. 4층 뒤에는 새 영수증의 하나(5253)만 남았고, `move` 안에 하나가 생겼다.
- 사유 문자열 13개는 4층 앞뒤로 `lane_addon_runtime.ml` 에 문자열 리터럴로 한 번씩 있다. 줄을 찾아 세면 `action result persistence failed: ` 가 두 줄에 나온다(1446, 1447). 1447 은 앞에 `; ` 가 붙은 다른 리터럴이다.
- 저장 형식을 바꾸지 않으니 옮길 데이터가 없다. 되돌릴 때는 그 층의 PR 을 되돌린다.

## 7. 대가와 위험

- 이 길의 규칙을 바꾸려면 증명도 같이 고쳐야 한다. 생긴 뒤 엿새 동안 커밋 9개가 고친 길이다.
- 제품이 부르지 않는 모델은 손으로 맞춘 사본으로 남아 낡는다. 표 둘은 제품이 부른다(장부는 3층부터, Lane 은 4층부터). 남은 사본은 아래에 적는다.
- 3층과 4층은 지금 보이는 고장을 고치지 않는다. 이득은 앞으로의 변경뿐이다(§5.4). 이 RFC 가 고치는 고장은 2층의 하나와 네 층 뒤에 고친 둘이다. 셋 다 코드를 읽어 찾았다. 2층의 것은 시험으로 재현했고, 운영에서 재현한 것은 없다(§5.2). Keeper 를 쓰는 사람에게 평소에 달라지는 것은 없다. 운영자가 장부에서 읽는 사유가 달라진다.
- 전제(§3.5)가 틀리면 증명이 통과해도 어긋난다.
- 4층 뒤에도 손으로 맞추는 것이 남는다. 이은 모델(`Composition.v` 의 움직임 열하나)과 전제 표다. 제품이 부르는 것은 표 둘의 함수이고, 이은 모델은 제품이 부르지 않는다. driver 나 Lane 의 순서를 바꾸면 이은 모델과 전제 표를 손으로 다시 맞춰야 한다.
- 뽑은 모듈 둘, 장부 쪽 모듈의 `dune` 하나, 장부 쪽에서 타입을 옮기는 함수 여섯이 는다. Lane 은 하던 요청마다 저장을 확인한 상태를 하나 더 든다(§4.2).
- 2층 뒤로 기록이 없는 인스턴스의 요청은 워커에 닿지 않았어도 「결과 모름」으로 닫힌다(§5.2). 다시 보내지 않는 것은 같다.
- 설치 전 검사가 영수증 하나를 거절하면 안내가 그 인스턴스의 기록도 지우게 한다. 서버가 죽거나 종료 때 정리에 실패해 남은 워커는 기록 없이 치워진다. 치워지지 않는 경우는 §5.2 에 적었다. 남은 영수증은 첫 설정 패스가 지운다. 그 설치가 저장한 상태를 누가 볼 수 있는지 말하던 기록도 같이 없어진다(§5.2).
- 1층은 Rocq 검증에 두 묶음을 더한다(로컬에서 12초, §3.4). 그 workflow 는 15분에 끊긴다(`.github/workflows/rocq-proofs.yml:29`). 최근 성공한 여섯 번은 9.4~11.6분이 걸렸다(2026-12-17 UTC, 기다린 시간 포함).

## 8. 열린 질문

### 8.1 공통 틀을 지금 만들까

권고는 만들지 않는 것이다. 같은 모양의 파일이 셋 있다.

| | walk 영수증 | Fusion 영수증 | Add-on 동작 |
|---|---|---|---|
| 증명 | 있다(`proofs/patch_walk` 의 `receipt_next`, `on_restart`) | 없다 | 이 RFC |
| 단계 | absent → claimed → settled → emitted | dispatched → terminal_pending_emit → emitted | preparing → dispatched → settled → emitted |
| 일을 하는 쪽 | 이 서버의 Keeper walk | 이 서버가 부르는 모델 | 다른 프로세스인 워커 |
| 재시작 때 결과가 없으면 | 다시 돈다 | 다시 돌지 않고 degraded 를 낸다 | 다시 보내지 않고 닫는다 |

- 같은 부분은 「결과는 한 번 적히면 바뀌지 않는다」와 「내보내기는 결과를 적은 뒤」다. 정리 두세 개 분량이다.
- 다른 부분은 재시작 규칙과 일을 하는 쪽이다. 약속의 핵심이 여기에 있다.
- 틀로 빼면 세 묶음이 한 정의에 묶인다. 한 파일의 규칙을 바꿀 때 나머지 둘의 증명도 다시 돌려야 한다.
- Fusion 영수증을 증명하면서 같은 정리를 세 번째로 쓰게 되면 그때 뺀다.

### 8.2 지워진 기록을 어떻게 다룰까

2층에서 1번으로 고쳤다(§5.2). 후보는 둘이었다.

1. 읽기가 세 갈래로 답한다. 「영수증 있음」, 「이 인스턴스에 그런 요청 없음」, 「이 인스턴스의 기록이 지워짐」. 장부는 세 번째를 늘 「결과 모름」으로 적는다. 지우는 쪽은 바인딩을 먼저 지우니(`lane_addon_runtime.ml:4127` 의 주석) 바인딩이 남아 있는지로 가를 수 있다. 그러려면 두 가지를 같이 고친다. 고치기 전에는 바인딩을 지우지 못해도 폴더를 지웠다(`lane_addon_runtime.ml:4144~4149`). 바인딩을 지우지 못한 인스턴스의 폴더는 남긴다. 읽는 쪽은 영수증을 먼저 보고 바인딩을 나중에 본다. 새 저장 상태도 Gate 도 없다. 2층을 넣을 때는 「워커에 닿지 않음」이 거짓이 되는 경우가 둘 남았다. 지워진 바인딩이 다시 쓰이는 길(전제 A14)과, 설치 전 검사가 지우라고 한 영수증이다(전제 A7). 둘은 네 층 뒤에 고쳤다(§5.2). 신호를 잃는 경우는 남는다.
2. 지우는 쪽이 기다린다. 열린 장부가 가리키는 인스턴스의 영수증 폴더는 지우지 않는다. Lane 은 패치베이를 직접 알 수 없으니 콜백으로 묻는다. 두 경우가 모두 없어진다. 대신 Lane 의 정리가 패치베이 상태에 묶인다.

2번은 넣지 않았다. 신호를 잃는 경우가 실제로 문제면 그때 더한다.

### 8.3 작성자가 자기 플러그인을 미리 돌려 보는 검사기

이 RFC 밖이다. 4층이 끝난 뒤 따로 정한다.

- 미리 볼 수 있는 것. 요청 하나에 답이 하나인가, 답의 모양이 맞는가, 워커가 죽었다 살아났을 때 영수증이 어떻게 끝나는가. 호스트가 쓰는 것과 같은 표로 돌려 볼 수 있다.
- 볼 수 없는 것. 답이 참인가(A8), 워커 안의 일이 맞는가.

### 8.4 중단 사유를 닫힌 타입으로 바꿀까

이 RFC 밖이다. 지금 사유는 문자열이고(`patchbay_addon_chain.ml:455`) 문자열로 견준다(`patchbay_addon_chain.ml:461`). 사유를 읽어 갈래를 고르는 코드는 없다. 사유를 쓰는 곳은 경고 로그(`patchbay_addon_host.ml:99`)와 케이블에 돌려주는 거절 설명(`patchbay_addon_host.ml:184~185`)이다. 그래서 J3 이 말하는 「워커에 닿지 않음」은 지금 글로만 읽힌다.

닫힌 타입으로 바꾸면 「워커에 닿지 않음」을 타입이 가른다. 대신 장부의 저장 형식이 바뀐다. 사유를 갈라 읽는 코드가 필요해지면 그때 바꾼다. 문자열 앞머리로 가르는 코드는 넣지 않는다.
