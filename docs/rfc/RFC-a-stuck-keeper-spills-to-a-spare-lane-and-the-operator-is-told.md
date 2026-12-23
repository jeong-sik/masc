---
rfc: "a-stuck-keeper-spills-to-a-spare-lane-and-the-operator-is-told"
title: "막힌 Keeper 는 예비 lane 으로 넘어가고, 사람만 고칠 수 있는 일은 운영자에게 알린다"
status: Draft
created: 2026-12-15
updated: 2026-12-15
author: vincent
related: ["one-slot-fault-judgment-for-every-walk", "provider-path-rest", "quotas-says-who-works-what-is-usable-and-when-limits-free"]
---

# 막힌 Keeper 는 예비 lane 으로 넘어가고, 사람만 고칠 수 있는 일은 운영자에게 알린다

## 말

이 글에서 쓰는 말이다.

- **배정**: Keeper 가 쓰는 lane 하나나 런타임 하나다. 런타임 하나는 후보 하나인 lane 으로 다룬다.
- **후보**: 배정이 적은 런타임이다. 턴 하나는 후보를 차례로 부른다. 이 차례 부르기를 walk 라고 한다.
- **쉼**: provider 가 풀리는 시각을 말하면, walk 는 그 시각까지 그 후보를 부르지 않는다.
  시각을 말하지 않은 429 뒤에는 masc 가 60초 쉬게 한다. 이 쉼은 순서만 뒤로 민다.
- **실패 표시**: 최근 실패한 후보에 남는 표시다. 표시를 남긴 Keeper 가 새로 시작한 walk 에서는 제자리를 지킨다.
  그 밖의 walk 에서는 그 후보를 뒤로 민다(#38174).
- **효과 울타리**: 도구 효과가 있었을 수 있는 시도 뒤에는, 같은 입력을 다른 후보에 다시 보내지 않는 규칙이다.
- **운영자 Keeper**: 설치의 TOML 이 이름 붙인 Keeper 다. 서버가 호스트 계정으로 돌린다.
- **사람 Keeper**: 사람이 만든 Keeper 다. 주인의 계정으로만 돈다.
- **예비 lane**: 이 RFC 가 더하는 `[runtime] spare` 가 가리키는 lane 이다.

## 문제

2026-12-15, 운영 설치 하나에서 운영자 Keeper 여섯이 8시간 넘게 거의 턴을 못 돌았다.
여섯은 같은 lane 에 배정돼 있었다. 그 lane 의 후보 셋 가운데 둘은 provider 가 말한 시각까지 며칠을 쉬었다.
남은 하나는 429 와 망 실패를 되풀이했다.
한 Keeper 의 대기열은 485행까지 쌓였다. 가장 오래된 행은 8시간 37분을 기다렸다.

같은 시각 다른 provider 의 런타임들은 다른 Keeper 에게 답하고 있었다.
막힌 Keeper 는 그 런타임을 부를 길이 없었다. walk 는 자기 배정의 후보만 걷는다.

운영자가 다섯 Keeper 의 배정을 손으로 바꿨다. 그 뒤 30분 동안 18턴이 모두 성공했다.
대기열은 한 턴에 약 27행씩 줄었다. 막힌 곳은 대기열이 아니라 배정이었다.

그동안 운영자에게 먼저 온 알림은 없었다.
막힌 Keeper 하나는 같은 400 으로 21턴 연속 실패했지만 Pulse 주의 목록에 나오지 않았다(#59904).

이 일은 헌법의 실패 조건 「Keeper 가 턴을 못 돈다」에 걸린다.
성공 기준 「Runtime Failover 가 자연스럽다」도 못 채운다.

### 7일 기록

같은 설치의 7일 턴 기록을 셌다. Keeper 42명, 턴 16,401개, 성공 73.9%다.
성공하지 못한 약 4,280턴은 이렇게 나뉜다.

| 끝난 사유 | 턴 | 같은 후보에 다시 보내면 |
|---|---:|---|
| 400·401·402 (`invalid_request`·`auth`·`payment_required`) | 2,206 | 같은 답이 온다. 키·결제·사용 한도가 원인이면 사람이 고친다 |
| 망·연결 실패, 스트림 멈춤 | 약 990 | 시간이 지나면 낫는다 |
| 429 | 822 | 시간이 지나면 낫는다 |
| 한도 소진, 모든 후보 쉼 | 121 | provider 가 말한 시각에 낫는다 |
| checkpoint | 77 | 이 RFC 밖이다 |
| 그 밖 | 약 60 | 이 RFC 밖이다 |

한 Keeper 에서 성공하지 못한 턴이 1시간 넘게, 3턴 넘게 이어진 구간을 「막힘」으로 셌다.
막힘은 89번이다. Keeper 26명이 합쳐 410시간 막혀 있었다.

그중 61번(237시간, 58%)에는 막힌 Keeper 의 배정 밖 런타임이 같은 시각 다른 Keeper 의 턴에 성공하고 있었다.
막힌 Keeper 는 그 런타임을 한 번도 부르지 않았다.
237시간은 상한이다. 그 런타임이 막힌 Keeper 의 턴까지 받았을지는 모른다. 계정 자리가 찼을 수도, 창이 모자랐을 수도 있다.

61번이 시작된 사유는 이렇다. 대부분 시간이 지나면 낫는 실패다. 기다리는 동안 다른 런타임으로 돌 수 있었다.

| 시작한 사유 | 번 |
|---|---:|
| 망 실패 | 27 |
| 시각을 말하지 않은 429 | 17 |
| 400 | 6 |
| checkpoint | 4 |
| 인증 | 3 |
| 모든 후보 쉼 | 2 |
| 시각을 말한 한도 | 1 |
| 결제 | 1 |

### 이미 되는 것

- provider 가 풀리는 시각을 말하면 walk 는 그 전에 그 후보를 부르지 않는다.
  그 시각 안에서 다시 부른 호출은 7일 동안 58번(실패의 1.4%)이었다.
  일부는 서버를 다시 띄운 직후였다. 쉼은 메모리에만 있다(#49566). 이 RFC 는 이 58번을 다루지 않는다.
- 시각을 말하지 않은 429 뒤에는 masc 가 60초 쉬게 하고 순서만 뒤로 민다(RFC-provider-path-rest K4).
  그런 후보는 중앙값 59초 뒤 다시 불렸고 66%가 또 429 였다.
  배정에 다른 후보가 없으면 Keeper 는 이 60초 주기에 묶인다.

### 알림 규칙을 기록에 근사해 대 봤다

제안 2 의 두 알림을 같은 7일 기록에 근사해 대 봤다.
기록은 턴 단위라서, 시도 하나하나가 아니라 턴이 끝난 사유로 셌다.

- 사람 몫 계정 막힘: (런타임, 끝난 사유)로 묶고, 그 런타임이 다시 성공할 때까지 한 번으로 셌다. 9번이다(400 5, 인증 4).
  실제 규칙은 자격증명 범위마다 한 번이다. 400 은 가장 작은 요청까지 거절돼야 든다. 이 근사와 다를 수 있다.
  결제 1번은 이 RFC 의 알림에 들지 않는다(정한 것 5).
- 부를 후보 없음: (배정, 날짜)로 묶어 9번이다. 실제 규칙은 들어갈 때마다 한 번이다.

합치면 일주일에 약 18번이다. 같은 주에 성공하지 못한 턴은 약 4,280개였다.

## 지금 모양

기준 커밋은 `a165ebdcf4e` 이다.

### walk 는 배정 안에서만 걷는다

- 배정은 lane 으로 풀린다(`Runtime.resolve_assignment`). 런타임 하나를 바로 배정하면 후보 하나인 lane 이 된다(`lib/runtime/runtime.ml:1851`).
- 후보 순서는 선언 순서다. provider 가 말한 시각까지 쉬는 후보는 부르지 않는다(`split_by_stated_wait`, `lib/keeper/keeper_turn_driver.ml:1086`).
- masc 가 정한 쉼과 다른 Keeper 가 남긴 실패 표시는 그 후보를 뒤로 민다.
  Keeper 가 스스로 남긴 실패 표시는 그 Keeper 의 다음 새 walk 에서 제자리를 지킨다(`:275`, #38174).
- 재개 walk 는 hint 에 남은 미시도 후보, 나머지 후보, 직전 실패 후보 순으로 목록을 만든 뒤 쉼과 실패 표시로 순서를 조정한다(`resumed_walk_order`, `:371`, `resumed_runtime_lane`, `:401`).
- 기다릴지는 walk 의 머리가 정한다(`walk_rest`, `:564`). 쉬는 후보는 부를 수 있는 후보 뒤로 밀리므로, 머리가 쉬면 모두 쉰다.
- 모두 말한 시각까지 쉬면 턴을 쉼으로 끝낸다(`Provider_paths_waiting`, `:1919`).
- 다음 후보로 넘어갈지는 실패 판정이 정한다(`lane_should_retry`, `:914`).
  계정 확인 거절은 다음 후보로 넘기지 않고 턴을 끝낸다(`lib/keeper/keeper_turn_account.mli:4`).
- 마지막 후보가 실패하면 그 후보의 오류로 턴이 끝난다(`is_last`, `:1175`, `:1867`).
- 요청은 턴마다 한 번 만든다. 그래서 문맥 예산은 lane 후보 가운데 가장 작은 창이다(`lib/keeper/keeper_unified_turn_pre_dispatch.ml:140-181`, #28765).
  첫 후보의 창을 알 수 없으면 요청을 만들기 전에 실패한다. 나머지 후보 중 창을 알 수 없는 후보만 이 최솟값에서 빠진다.
- 뒤에 아직 시도하지 않았고 지금 부를 수 있는 후보가 남아 있으면 계정 자리를 기다리지 않고 넘어간다(`keeper_turn_driver.ml:1128-1138`). 그런 후보가 없으면 자리를 기다릴 수 있다(`with_call_slot`, `lib/keeper/keeper_turn_account.ml:92`).
- 이미지 턴은 쉬지 않고 이미지를 읽는 후보를 lane 앞에 세워 먼저 부른다(이미지 턴 재배치, `keeper_turn_driver.ml:2082`, `:2837`).
  그런 후보가 없으면 이미지를 글로 바꾼 요청이 간다. 이미지 걷기는 checkpoint 와 앞선 메시지의 이미지도 센다.
- 배정 밖으로 가는 길은 없다.

### 사람 몫으로 막힌 계정은 이미 안다

- `Runtime_credential_refusal`(`lib/runtime/runtime_credential_refusal.mli`)은 자격증명 범위마다 마지막 거절을 메모리에 둔다.
  - 401 이나 로그인이 풀린 공식 클라이언트는 `Credential_rejected` 다.
  - 이유 없는 400 은 `Refused_without_reason` 이다. 다음 시도는 가장 작은 요청을 먼저 보낸다(`Keeper_scope_probe`). 그것도 거절되면 `Every_request_refused` 다. 사용 한도 400 이 이 길로 간다.
  - 같은 범위에 답이 오면 지운다(`note_answered`, `:54`). 운영자가 그 계정에 다시 로그인하고 클라이언트가 확인하면 그 전의 401 도 지운다.
- runtime standing 은 이 표와 결제·한도 거절, 키 없음을 읽어 계정을 `Blocked_account` 로 막는다.
  원인은 하나만 붙인다. 키 없음, 자격증명, 결제, 한도 창, 요청 순으로 고른다(`account_cause`, `lib/runtime_standing_laws/runtime_standing_laws.ml:125`).
  Usage 화면이 이것을 보여 준다.
- 결제 거절과 날짜 없는 한도 거절은 계정이 답할 때까지 사실로 남는다(`Runtime_quota_window.read` 의 `unanswered`).
  제공사가 리셋 시각을 밝히거나, usage-read 가 말한 소진을 뒤의 usage-read 가 여유로 거두면 그때 끝난다.
  정해진 시간(`heartbeat.rate_limit_backoff_cap_sec`)이 지나 끝나는 것은 쉼이다.
- `Server_provider_rest_broadcast.install`(`lib/server/server_provider_rest_broadcast.ml:98`) fiber 는 쉼이나 거절이 바뀔 때(`:102`)와 날짜 있는 풀림 때(`:127`) 깬다.
  Keeper 행의 쉼(`shown_rest`)과 standing 문서를 다시 계산한다.

### 운영자에게 미는 알림이 없다

- 위 fiber 는 바뀐 것을 대시보드에 알리기만 한다(`Keeper_row_broadcast.changed`, `Workspace_dataset_event.Provider_standing`).
- 대시보드 셸 알림 종류는 `board`·`task`·`ask`·`schedule` 넷이다(`dashboard/src/shell/notifications/model.ts:11`).
  브라우저가 feed 를 읽어 만든다(`install.ts:120`). 탭이 열려 있을 때만 뜬다.
- 서버 OS 알림(`lib/notify.ml`)은 멘션에만 쓴다(`lib/mcp_tool_runtime_comm.ml:139`, `lib/mcp_tool_runtime_board.ml:332`·`:379`).
- receipt 가 사람 몫이면 Activity 사건 `keeper.operator_broadcast_required` 를 쓴다(`lib/keeper/keeper_execution_receipt.ml:510`). 이 사건을 골라 미는 곳은 없다.
- Pulse 주의 목록은 `attention.state` 가 `blocked` 인 Keeper 만 올린다. 매 턴 400 으로 실패하던 Keeper 는 `retrying` 이라 빠졌다(#59904).

## 제안 1. 예비 lane

`runtime.toml` 의 `[runtime]` 에 키 하나를 더한다.

```toml
[runtime]
default = "<lane 이나 런타임 id>"
spare = "<lane id>"
```

키가 없으면 지금과 똑같이 돈다.

### 누가 넘어가나

운영자 Keeper 의 턴만 넘어간다. walk 주인이 `Fleet_keeper_turn` 인 턴이다(`lib/keeper/keeper_turn_driver.ml:267`).

- 사람 Keeper 의 턴(`Person_keeper_turn`)은 넘어가지 않는다.
  호스트 런타임은 사람의 턴을 거절한다(`lib/runtime/runtime_account_access.mli:447-450`). 사람의 턴은 배정된 런타임만 부른다(`runtime_account_access.ml:483`).
- 사람 Keeper 의 손님 턴(`Person_keeper_guest_turn`)도 넘어가지 않는다. 주인의 런타임에서만 돈다.
  운영자 Keeper 의 손님 턴은 운영자 Keeper 턴이라 넘어간다(정한 것 3).
- one-shot walk(`One_shot_walk`), fusion 자리, Lane Add-on sampling 은 Keeper 턴이 아니다. 넘어가지 않는다.
- exact lane(`[runtime.exact_output_lanes]`, `[runtime.addon_exact_lanes]`)은 넘어가지 않는다. exact walk 는 출력 계약이 정한 후보만 걷는다.

### 어떻게 붙나

운영자 Keeper 턴의 후보 목록 끝에 예비 lane 의 후보를 붙인다.

- 자기 배정에 이미 있는 후보는 다시 붙이지 않는다.
- 선언한 창이 자기 배정 후보의 가장 작은 창보다 작은 후보는 붙이지 않는다. 창을 알 수 없는 후보도 붙이지 않는다.
  Keeper 의 문맥 override 는 예산을 줄이기만 한다(`lib/keeper/keeper_context_runtime.ml:183`). 그래서 이 기준을 넘는 후보는 그 배정의 어느 Keeper 예산에도 들어간다.
- 사람의 런타임은 붙이지 않는다. 운영자 Keeper 턴이 부르면 계정 확인에서 거절되고(`runtime_account_access.mli:449-450`), 이 거절은 턴을 끝낸다.
  사람의 런타임인지는 붙일 때 권한 기록에서 읽는다. 배정을 풀 때와 같은 읽기다(`runtime.ml:1878`).
- 문맥 예산은 지금처럼 자기 후보의 창으로만 정한다(#28765). 예비 후보 때문에 모든 턴의 예산이 줄지 않는다.
- 두 거르기(창, 사람의 런타임)는 배정과 설정, 권한 기록만 읽는다. 그래서 같은 배정의 Keeper 는 모두 같은 예비 후보를 받는다.
  순서만 `spread_by_keeper` 에 따라 Keeper 마다 다를 수 있다. `lib/runtime` 의 깨우기 snapshot 도 Keeper 이름으로 같은 목록을 계산한다. 턴 밖에서 목록을 읽는 곳도 같은 거르기를 쓰므로, 쉼 계산이 고른 머리를 턴이 버리는 일이 없다.
- 미디어로 거르지 않는다. 이미지를 못 읽는 후보는 지금처럼 이미지를 글로 바꾼 요청을 받는다.
- 이미지 턴 재배치는 자기 후보만 본다. walk 순서에 예비 후보를 붙여도 재배치에는 자기 후보만 넘긴다.
  예비 후보를 넘기면 막히지 않은 이미지 턴도 예비 후보로 먼저 간다. 이미지 걷기는 앞선 메시지의 이미지도 세므로 그 턴 뒤까지 이어진다.
- 붙이는 순서는 예비 lane 의 `order` 가 정한다. `spread_by_keeper` 를 권한다. 넘어간 Keeper 들이 첫 후보 하나에 몰리지 않는다.

### 붙인 뒤에는 지금 규칙이 목록 전체에 그대로 적용된다

- 선언 순서는 자기 후보가 먼저다. 조건이 같으면 자기 후보를 먼저 부른다.
- provider 가 말한 시각까지 쉬는 자기 후보는 부르지 않는다.
- masc 가 정한 쉼이나 다른 Keeper 의 실패 표시가 있는 자기 후보는, 부를 수 있는 예비 후보 뒤로 간다. 지금 lane 안에서 뒤 후보가 앞으로 오는 것과 같다.
- 새 walk 에서는 Keeper 가 스스로 남긴 실패 표시 때문에 그 후보를 뒤로 미루지 않는다(#38174). 그 밖의 조건이 같으면 자기 후보를 다 쓴 뒤 예비 후보로 간다.
- 재개 walk 는 hint 의 미시도 후보, 그 밖의 후보, 직전 실패 후보 순서로 시작한다. 그 뒤 목록 전체에 쉼과 실패 표시를 적용한다(`resumed_runtime_lane`, `keeper_turn_driver.ml:401`).
- 기다릴지는 지금처럼 머리가 정한다.
  자기 후보가 모두 쉬어도 쉬지 않는 예비 후보가 있으면 그 후보가 머리에 서므로 턴은 기다리지 않는다.
- 예비 후보까지 모두 말한 시각까지 쉬면 지금처럼 기다린다. 기다리는 시각은 목록 전체에서 가장 빠른 풀림이다.
- 다음 후보로 넘어가도 되는지는 실패 판정과 효과 울타리가 지금처럼 정한다. 예비 lane 은 후보를 늘릴 뿐이다.
- 아직 시도하지 않았고 지금 부를 수 있는 예비 후보도 「뒤에 남은 후보」다. 예비 후보가 모두 provider 가 말한 시각까지 쉬면 자기 후보의 자리가 빌 때까지 기다릴 수 있다.

### 후보 목록을 읽는 곳

예비 후보는 자기 후보와 나눈 값으로 들고 다닌다. 읽는 곳마다 아래 표대로 고른다.

| 읽는 곳 | 예비 후보 |
|---|---|
| walk 순서(`keeper_turn_driver.ml:2763`, 공식 클라이언트 이어가기 `:2748`) | 붙인다 |
| walk 쉼과 실패 뒤 기다림(`assignment_walk_rest` `:638`, `next_dispatch_after_failure` `:681`) | 붙인다 |
| 재개 순서(`resumed_walk_order` `:371`), 직접 재시도(`lib/keeper/keeper_direct_runtime_continuation.ml:48`) | 붙인다 |
| 저장된 재개 hint 의 확인(`lib/keeper/keeper_heartbeat_loop.ml:326`, `keeper_direct_runtime_continuation.ml:63`) | 붙인다. hint 가 예비 후보를 적을 수 있다 |
| 깨우기 snapshot(`host_keeper_dispatch_snapshot`, `runtime.ml:1944`) | 붙인다. 예비 lane 이 바뀌면 기다리던 Keeper 가 깬다 |
| 대기 목록(`lib/server_keeper_waiting_inventory.ml:1551`) | 붙인다. 예비 후보가 돌면 「배정을 바꾸라」고 하지 않는다 |
| 쉼 보여 주기(`server_provider_rest_broadcast.ml:35`), 위임 후보 행(`lib/keeper/keeper_tool_surface_ops.ml:684`), run context(`lib/keeper/keeper_run_context.ml:88`), 다음 요청 예보(`lib/keeper/keeper_next_request_forecast.ml:803`) | 붙인다. walk 와 같은 목록을 보여 준다 |
| 문맥 예산(`keeper_unified_turn_pre_dispatch.ml:82`), 첫 후보의 창(`keeper_context_runtime.ml:210`), 진입 런타임(`runtime.ml:2015`), 이미지 턴 재배치(`keeper_turn_driver.ml:2837`) | 붙이지 않는다 |
| 사람 Keeper(손님 턴 포함), one-shot, fusion, Lane Add-on sampling(`lib/server/server_lane_addon_sampling.ml:43`) | 붙이지 않는다 |

`assignment_walk_order`(`keeper_turn_driver.ml:610`)는 Keeper walk 와 Lane Add-on sampling 이 같이 읽는다.
walk 주인을 인자로 받아, `Fleet_keeper_turn` 일 때만 붙인다.

### 설정

- 없는 lane id 나 exact lane id 를 적으면 설정을 거절한다.
- `[runtime]` 는 모르는 키를 거절한다(`lib/runtime/runtime_toml.ml:161`). 키를 읽는 빌드를 설치한 뒤에 키를 적는다.
- lane 이름을 바꾸거나 지울 때, 배정·기본 경로·Fusion 자리와 함께 `spare` 도 옮기거나 거절한다(`lib/runtime/runtime_lane_edit.ml:153`).
- 대시보드 런타임 설정에서 `spare` 를 보고 고칠 수 있다. 헌법 성공 기준 「모든 설정을 직접 할 수 있고 TOML 이 올바르게 반영된다」를 따른다.

### 비용

- 넘어간 Keeper 는 예비 lane 에 원래 배정된 Keeper 와 계정 자리를 나눠 쓴다. 그 Keeper 들의 대기가 늘 수 있다.
- 막히지 않았어도 넘어간다. 자기 후보의 계정 자리가 잠깐 차 있기만 해도 예비 후보로 간다. 지금 lane 안에서 다음 후보로 가는 것과 같은 규칙이다. 얼마나 자주인지 잰다(검증).
- 예비 lane 의 모델은 자기 lane 의 모델과 다를 수 있다. 같은 Keeper 가 턴마다 다른 모델로 답할 수 있다. 지금 lane 안에서도 그렇다.

## 제안 2. 알림

거절 알림에 필요한 값 하나를 서버 메모리에 범위별로 둔다. 파일이나 DB 에 쓰지 않는다. 새 Activity 사건과 새 Gate 도 만들지 않는다.

### 가. 계정이 사람 몫으로 막혔다

자격증명 범위마다 본다. 아래 셋 가운데 하나가 있으면 켜진다.

- 자격증명 거절(`Credential_rejected`): 401 이나 로그인이 풀린 공식 클라이언트
- 가장 작은 요청까지 거절(`Every_request_refused`): 사용 한도 400 이 여기에 든다. 요청을 잘못 만들어 생긴 400 한 번으로는 들지 않는다.
- 키 없음: 설정한 키를 읽을 수 없다.

- 서버는 `Runtime_credential_refusal` 의 범위별 기록에 마지막 거절과 별도로 「알림 대상 거절이 있었음」을 기억한다.
  키 없음은 standing 이 쓰는 같은 값에서 읽는다(`lib/runtime_accounts_view.ml:113`). 범위 목록은 `Runtime_accounts_view.load`(`lib/runtime_accounts_view.mli:45`)가 준다.
- 지금 계정 기록에는 문자열 `scope_id` 만 있다(`runtime_accounts_view.mli:23`). `refused` 는 타입 있는 범위를 받는다. 계정 기록이 타입 있는 범위(`Runtime_quota_window.scope`)도 같이 내주게 한다.
- `note_refused` 가 마지막 답보다 뒤의 401 이나 최소 요청 거절을 받으면 같은 잠금 안에서 이 표시를 켠다. `probe_refused` 가 최소 요청의 거절을 기록할 때도 켠다.
  표시는 그 거절의 시각을 든다. 그런 거절이 여럿이면 가장 늦은 것을 따른다.
  이유 없는 400 만으로는 켜지지 않는다. 이미 켜졌다면 마지막 거절이 그 400 으로 바뀌어도 켜진 채로 둔다.
  표시는 마지막 거절을 따르지 않는다. 더 새 400 뒤에 늦게 도착한 401 도 표시를 켠다. 그래서 보고가 어떤 순서로 와도 표시는 같은 상태로 끝난다.
- 표시는 자기 거절의 시각 이후에 관측된 답(`note_answered_at`, `note_answered`)이 오면 꺼진다. 최소 요청의 답(`probe_answered`)도 표시를 끈다. 운영자의 확인된 로그인은 확인을 묻기 전까지의 거절에 답이 온 것과 같다. 최소 요청의 결과는 관찰했던 거절이 여전히 같을 때만 반영한다(`lib/runtime/runtime_credential_refusal.ml`의 `resolve_probe`).
  표시의 시각은 마지막 거절의 시각보다 늦지 않다. 그래서 거절 기록을 지우는 답은 표시도 지운다. 401 과 더 새 400 사이에 온 답은 표시만 지운다.
  이 표시는 알림에만 쓴다. 요청의 재시도와 최소 요청 여부는 계속 기존 거절 기록으로 정한다.
  fiber 가 깰 때까지 변경 여럿이 한 번으로 묶인다(`server_provider_rest_broadcast.ml:99-104`). 마지막 거절만 보면 401 뒤 바로 온 400 과 답이 온 뒤 다시 생긴 400 을 구별할 수 없다.
- 키 없음은 키를 읽을 수 있게 되면 꺼진다.
  설정 저장 없이 키 파일만 지우거나 되살리면, 서버의 알림은 다음 깨움(쉼 기록, 설정 저장, 날짜가 정해진 풀림)을 기다린다. 목록은 읽을 때마다 계산하므로, 목록을 읽는 쪽은 바로 본다.
- 같은 서버에서 하나의 범위가 계속 막혀 있으면 목록에 한 번만 올린다. 키 하나를 런타임 여럿이 써도 한 항목이다.
- standing 의 원인(`account_cause`)으로 정하지 않는다. 원인은 우선순위로 하나만 고른다.
  다른 사실이 생기거나 끝나면, 막힘이 이어져도 원인이 바뀐다.
- 결제 거절과 날짜 없는 한도 거절은 이 RFC 에서 알리지 않는다(정한 것 5).
- 서버가 열려 있는 Mac 로그인 밖에서 돌면(`Mac_login_session.Outside`) 로그인을 키체인에 두는 공식 클라이언트가 로그인이 풀렸다고 답해도 계정의 사실이 아니다. 그 답을 받은 계정마다 알리는 대신 `Outside_mac_login` 하나로 알리고, 서버를 Mac 화면에서 새로 연 터미널로 다시 시작하라고 말한다.
  API 키의 401 과 로그인을 파일에 두는 Codex 의 거절은 Mac 로그인과 무관하므로 그대로 계정 알림이다. 이 값은 읽을 때마다 macOS 에 묻고 저장하지 않는다.

예비 lane 은 죽은 키를 가린다. 키가 죽은 후보는 매 턴 먼저 불려 실패하고, 턴은 예비 후보에서 성공한다.
턴이 성공하니 receipt 도 Pulse 도 조용하다. 그래서 가 는 제안 1 과 같이 들어간다.

### 나. 부를 후보가 없다

- 배정마다 본다. 그 배정의 후보 목록(예비 후보 포함)이 모두 provider 가 말한 시각까지 쉬면 켜진다.
  walk 가 아무도 부르지 않고 턴을 쉼으로 끝내는 조건과 같다(`split_by_stated_wait`; `Runtime_candidate_standing.stated_until`, `lib/runtime/runtime_candidate_standing.mli:37`).
- 그 배정을 쓰는 운영자 Keeper 가 있을 때만 알린다.
- 알림에는 배정 id, 가장 빠른 풀림 시각과 그 런타임, 그 배정을 쓰는 Keeper 이름을 담는다.
- 후보 하나라도 부를 수 있게 되면 꺼진다. 운영자가 그 배정의 Keeper 를 모두 다른 배정으로 옮겨도 꺼진다.
  예비 lane 을 바꿔서 부를 수 있는 후보가 생겨도 꺼진다.
- 실패 횟수나 시간 문턱으로 알리지 않는다.

### 언제 다시 보나

- fiber 는 지금처럼 쉼·거절이 바뀔 때와 날짜 있는 풀림 때 깬다.
- `runtime.toml` 커밋도 fiber 를 깨운다. 지금은 깨우지 않는다.
  배정을 옮기면 나 가 바로 다시 계산된다. 키가 생기거나 없어지면 키 없음 알림이 바로 꺼지거나 켜진다. 거절 알림은 키를 바꿔도 답이 와야 꺼진다.
- 커밋은 쉼 알림(`install_rest_observer`)처럼 서버 안에서 fiber 를 직접 깨운다.
  `Workspace_dataset_event.announce` 는 브라우저 구독자에게만 가므로(`lib/workspace_dataset_event.mli:166`) 이 일을 못 한다.

### 어디로 가나

- 규칙은 서버 한 곳에만 둔다. fiber 가 켜진 조건 목록을 계산한다. 저장하지 않는 파생값이다.
- **서버**: 목록에 항목이 들어오거나 나가면 `Notify` 로 OS 알림을 보낸다. macOS 알림 도구가 있는 데스크톱에서만 뜬다. 도구가 없으면 알림을 건너뛴다(`lib/notify.ml:204-206`).
- **대시보드**: 셸 알림 종류에 `runtime` 을 더한다. 브라우저는 서버가 낸 목록만 읽고, 들어온 항목과 나간 항목을 알린다. 규칙을 다시 계산하지 않는다.
  - 목록은 읽기 하나로 낸다(`GET /api/v1/runtime/alerts`).
  - 목록이 바뀌면 fiber 가 데이터셋 알림의 새 종류(`Workspace_dataset_event.Runtime_alerts`)를 보낸다. 브라우저는 그때 다시 읽는다.
  - 브라우저는 항목을 범위 id(`scope_id`)나 배정 id 로 비교한다. 계정 `label` 은 읽을 때마다 번호가 바뀐다(`runtime_accounts_view.mli:21`).
- 목록을 읽는 권한은 계정 읽기(`/api/v1/runtime/accounts`, `lib/server/server_routes_http_routes_dashboard.ml:449`)와 같다. 그 권한이 없는 세션에는 이 종류가 없다.
- **무인 설치**에서는 계정 읽기 권한이 있는 감시 도구가 같은 목록을 주기적으로 읽고 당직자에게 알리도록 설정한다. 데스크톱이나 열린 탭, Keeper 턴이 없어도 전달한다. 두 번의 조회 사이에 생겼다 풀린 일은 놓칠 수 있다.
- 목록에는 서버와 작업 공간을 구별하는 기존 `Server_observer_scope.instance_id` 를 함께 싣는다.
  서버 기동, 페이지 열기, 감시 시작 또는 이 값이 바뀐 뒤 처음 온전히 읽은 목록에 켜진 항목이 있으면 한 번 묶어 알린다. 이후에는 같은 값 안에서 달라진 항목만 알린다.
- 읽기에 실패하면 마지막 목록을 유지하고 다시 읽는다. 재시작 때 잃은 거절과 쉼은 다시 관찰할 때까지 미확인이다. 사라졌다고 복구를 알리지 않는다.
- 알림은 provider 가 보낸 문장을 싣지 않는다. 사실 이름과 범위 또는 배정만 싣는다.
  계정 알림은 그 범위를 쓰는 런타임 id 도 싣는다. 범위 id 는 운영자가 읽을 수 없는 값이라, 운영자가 `runtime.toml` 에 적은 이름으로 어느 계정인지 알린다.
- Usage 와 Keeper 화면에 표시할 때에도 같은 목록을 쓴다.

### 알리지 않는 것

- 예비 후보까지 시간이 풀 실패(망 실패, 429)만 이어지는 Keeper 는 알리지 않는다. 이 Keeper 는 `retrying` 으로 보인다. 숫자 문턱 없이 알릴 방법은 정한 것 4 에서 다시 정한다.
- Keeper 주의 상태가 `blocked` 로 바뀔 때 미는 일은 이 RFC 밖이다. #59904 를 고친 뒤 정한다.

## 정한 것

운영자가 2026-12-15 에 이 RFC 가 적은 기본값으로 정했다.

1. 예비 키는 전역 하나다. 넘어가면 안 되는 운영자 Keeper 가 생기면 그때 끄는 길을 더한다.
2. 런타임 하나에 바로 배정한 운영자 Keeper 도 넘어간다. 바로 배정은 후보 하나인 lane 이다.
3. 운영자 Keeper 의 손님 턴은 운영자 Keeper 턴이라 넘어간다. 12-21 에 손님 말을 Keeper 턴으로 옮기면서 정했다(RFC `connector-requests-and-human-approval` §3.8).
4. 예비 후보까지 모두 실패한 턴은 지금 알리지 않는다. 「후보를 다 썼다」는 사실이라 숫자 문턱은 없다. 7일 기록에서 몇 번인지 세어 본 뒤 다시 정한다.
5. 결제 거절과 날짜 없는 한도 거절은 알리지 않는다. 이 둘은 관찰한 뒤 정해진 시간이 지나면 풀리고, 다음 호출이 또 거절되면 다시 생긴다. 알리면 막힘이 이어지는 동안 켜짐과 꺼짐이 그 주기마다 되풀이된다. 7일 근사에서 결제는 1번이었다.
   (2026-12-22: 이제 이 거절은 쉼이 끝나도 남는다. 켜짐과 꺼짐이 그 주기마다 되풀이된다는 이유는 없어졌다. 알릴지는 운영자가 다시 정한다. 그때까지 알리지 않는다.)
6. Slack·Discord 로 직접 보내지 않는다. 무인 설치의 당직자 알림에 특정 서비스를 요구하지 않는다.

## 단계

스택 PR 을 함께 병합한다. 첫 단계만 적용하면 예비 후보가 성공해도 원래 배정이 막힌 사실을 운영자에게 알리지 못한다. 세 단계를 모두 적용해도 정한 것 4·5는 알림에서 빠진다.

1. 예비 키와 walk
   - 키가 없으면 walk 후보 목록이 지금과 같다.
   - 자기 후보가 모두 말한 시각까지 쉬어도 지금 부를 수 있는 예비 후보가 있으면 그 후보를 부른다. 모두 쉬면 가장 이른 풀림 시각까지 기다린다.
   - 조건이 같으면 자기 후보가 예비 후보보다 먼저 불린다.
   - 스스로 남긴 실패 표시가 있는 자기 후보는 다음 새 walk 에서도 예비 후보보다 먼저 불린다.
   - 효과 울타리가 막은 실패 뒤에는 예비 후보로도 넘어가지 않는다.
   - 창이 자기 배정 후보의 가장 작은 창보다 작거나 창을 모르는 예비 후보는 붙지 않는다. 턴 밖의 쉼 계산도 같은 후보를 뺀다.
   - 같은 배정의 Keeper 는 문맥 override 가 달라도 같은 예비 후보 집합을 받는다(순서는 비교하지 않는다).
   - 예비 후보보다 앞에 서는 자기 후보가 있으면, 이미지를 읽는 예비 후보가 있어도 이미지 턴은 예비 후보로 먼저 가지 않는다.
   - 사람의 런타임은 예비 후보로 붙지 않는다.
   - 두 lane 에 같은 후보가 있으면 후보 목록에 한 번만 든다. 최소 요청 뒤 본 요청을 보내는 경우에도 같은 후보다(`keeper_scope_probe.ml:130`).
   - 재개 walk 에서 쉼과 실패 표시 조건이 같으면 직전 실패 후보는 미시도 예비 후보 뒤에 온다. 예비 후보가 모두 말한 시각까지 쉬면 그 후보를 건너뛴다.
   - 사람 Keeper 턴(손님 턴 포함), Lane Add-on sampling 의 후보에는 예비 후보가 붙지 않는다.
   - 없는 lane id 나 exact lane id 는 설정을 읽을 때 거절한다.
   - lane 이름을 바꾸면 `spare` 도 따라 바뀐다.
2. 알림 계산
   - 한 범위에 `Every_request_refused` 가 생기면 켜짐 하나, 답이 와서 지워지면 꺼짐 하나가 나온다. 같은 상태가 이어지면 더 나오지 않는다.
   - 결제 거절 관찰이 끝나고 다시 생겨도 알림은 나오지 않는다.
   - fiber 가 다시 읽기 전에 401 과 이유 없는 400 이 차례로 오면 알림이 켜진다. 이유 없는 400 만 오면 켜지지 않는다.
   - 켜진 항목에 이유 없는 400 이 오면 유지한다. 답이 오고 새로 이유 없는 400 이 오면, 그 둘이 한 번의 깨움에 묶여도 꺼진다.
   - 한 배정의 후보가 모두 말한 시각까지 쉬면 켜짐 하나가 나온다. 그 배정의 Keeper 를 모두 다른 배정으로 옮기는 설정 커밋 뒤 꺼짐이 나온다.
   - 목록 읽기는 계정 읽기 권한이 없는 세션에 거절된다.
3. 보내는 곳: 서버 `Notify`, 대시보드 셸 알림 종류 `runtime`, 무인 설치의 감시 도구.
   - 탭을 닫은 사이 생겨 다음 조회 때까지 이어진 막힘이 당직자에게 전달된다. 탭을 열면 현재 막힘을 한 번 묶어 알리고, 같은 목록을 다시 읽으면 조용하다.
   - 읽기 실패나 재시작만으로 복구를 알리지 않는다. 재시작 뒤에도 확인한 막힘은 한 번 알린다.

## 검증

넣은 뒤 일주일 기록을 같은 방법으로 다시 잰다.

- 방법: Keeper 마다 턴 행을 시간순으로 놓는다. 성공하지 못한 턴이 1시간 넘게, 3턴 넘게 이어진 구간을 막힘으로 센다.
- 막힘 Keeper-시간 합계를 본다. 지금은 410시간이다. 그중 237시간이 예비 lane 이 덮을 수 있던 몫의 상한이다.
- 예비 키를 켠 뒤 남은 막힘은 한 건씩 턴 기록을 연다. 예비 후보를 부르지 않은 이유를 적는다.
  이유는 아래 가운데 하나여야 한다. 다른 이유가 나오면 결함이다.
  - 효과 울타리
  - 예비 후보까지 모두 쉼
  - 창이나 사람의 런타임으로 거르기
  - 다음 후보로 넘기지 않는 실패(계정 확인 거절 같은 것)
  - 진척 없음 판정이 다음 후보를 막음
  - 운영자 Keeper 턴이 아님
- 알림 수를 본다. 근사로는 일주일에 약 18번이다.
- Keeper 화면의 턴 기록에서 실제로 예비 후보를 부른 턴을 구별할 수 있는지 확인한다. 예비 후보를 부른 시도를 둘로 나눠 센다. 자기 후보가 쉬거나 실패해서 간 것과, 자기 후보의 계정 자리가 차서 간 것이다.
- 예비 lane 에 원래 배정된 Keeper 의 계정 자리 대기 시간을 본다.
- 잰 스크립트는 저장소에 넣지 않는다. 결과는 구현 PR 본문에 남긴다.

## 하지 않는 것

- 아무 런타임이나 무작위로 고르지 않는다. 일부러 뺀 경로가 되살아난다. 돈이 드는 경로, 크레딧이 없는 경로가 그렇다.
  예비 lane 은 운영자가 적은 목록 안에서만 걷는다. 몰림은 `spread_by_keeper` 가 Keeper 이름으로 나눈다.
- 모든 런타임을 예비 후보로 자동으로 모으지 않는다. 같은 이유다.
- 쉼을 파일에 저장하지 않는다(#49566).
- 실패가 거듭될수록 쉼을 늘리지 않는다. 숫자가 흐름을 정하게 된다.
- 사람 몫으로 막힌 계정의 후보를 walk 에서 빼지 않는다. 지금처럼 그 후보를 다시 부른다.
  이유 없는 400 뒤에는 가장 작은 요청을 먼저 보낸다(`Keeper_scope_probe`). 빼려면 「풀었다」는 새 상태가 필요하다.
- provider 문장에서 이유를 읽지 않는다.
- 대기열 뭉치기(같은 PR 의 옛 알림 합치기)는 하지 않는다. 런타임이 돌자 한 턴에 약 27행씩 빠졌다.
- 시각 없는 429 를 한 번만 떠보는 일, 망 실패 뒤 기다림 바꾸기는 하지 않는다.
  예비 lane 이 들어가면 이 실패들은 「Keeper 가 멈춤」에서 「시도 하나가 실패」로 준다. 넣은 뒤 다시 잰다.

## 참고

- LiteLLM Router([routing](https://docs.litellm.ai/docs/routing)).
  배포(deployment)마다 쉼을 둔다. 429 는 바로 쉬게 한다.
  우선순위(`order`)를 다 쓰면 설정의 `fallbacks` 에 적은 모델 묶음으로 넘어간다.
  오류 종류마다 허용 실패 수를 따로 둔다(`AllowedFailsPolicy`).
- OpenRouter 모델 대체([model fallbacks](https://openrouter.ai/docs/guides/routing/model-fallbacks)).
  요청이 우선순위대로 적은 `models` 목록 안에서만 다음 모델로 넘어간다. 마지막 모델도 실패하면 그 오류를 돌려준다.
- Envoy outlier detection([outlier](https://www.envoyproxy.io/docs/envoy/latest/intro/arch_overview/upstream/outlier)).
  host 를 연달아 꺼낸 횟수만큼 꺼내 두는 시간을 늘린다(`max_ejection_time` 까지). 이 RFC 는 이 방식을 따르지 않는다.

LiteLLM 과 OpenRouter 모두, 다른 모델로 넘어가는 경로는 설정이나 요청에 적은 목록을 따른다.
