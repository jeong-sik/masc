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
- **쉼**: walk 가 후보를 잠시 부르지 않는 것이다. provider 가 풀리는 시각을 말하면 그 시각까지 쉰다.
- **실패 표시**: 최근 실패한 후보에 남는 표시다. walk 순서에서 그 후보를 뒤로 민다.
- **효과 울타리**: 도구 효과가 있었을 수 있는 시도 뒤에는, 같은 입력을 다른 후보에 다시 보내지 않는 규칙이다.
- **운영자 Keeper**: 설치의 TOML 이 이름 붙인 Keeper 다. 서버가 호스트 계정으로 돌린다.
- **사람 Keeper**: 사람이 만든 Keeper 다. 주인의 계정으로만 돈다.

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

- 사람 몫 계정 막힘: (런타임, 끝난 사유)로 묶고, 그 런타임이 다시 성공할 때까지 한 번으로 셌다. 10번이다(400 5, 인증 4, 결제 1).
  실제 규칙은 자격증명 범위마다 한 번이고 시도마다 본다. 이 근사와 다를 수 있다.
- 부를 후보 없음: (배정, 날짜)로 묶어 9번이다. 실제 규칙은 들어갈 때마다 한 번이다.

합치면 일주일에 약 19번이다. 같은 주에 성공하지 못한 턴은 약 4,280개였다.

## 지금 모양

기준 커밋은 `2f0ae089ce8` 이다.

### walk 는 배정 안에서만 걷는다

- 배정은 lane 으로 풀린다(`Runtime.resolve_assignment`). 런타임 하나를 바로 배정하면 후보 하나인 lane 이 된다(`lib/runtime/runtime.ml:1851`).
- 후보 순서는 선언 순서다. 실패 표시가 있는 후보는 뒤로 간다. provider 가 말한 시각까지 쉬는 후보는 부르지 않는다(`split_by_stated_wait`, `lib/keeper/keeper_turn_driver.ml:1086`).
- 재개 walk 는 hint 가 적은 후보, 나머지 후보, 실패한 후보 순으로 걷는다(`resumed_walk_order`, `:371`).
- 기다릴지는 walk 의 머리가 정한다(`walk_rest`, `:564`). 쉬는 후보는 부를 수 있는 후보 뒤로 밀리므로, 머리가 쉬면 모두 쉰다.
- 모두 말한 시각까지 쉬면 턴을 쉼으로 끝낸다(`Provider_paths_waiting`, `:1919`).
- 마지막 후보가 실패하면 그 후보의 오류로 턴이 끝난다(`is_last`, `:1175`, `:1867`).
- 요청은 턴마다 한 번 만든다. 그래서 문맥 예산은 lane 후보 가운데 가장 작은 창이다(`lib/keeper/keeper_unified_turn_pre_dispatch.ml:140-181`, #28765).
- 뒤에 부를 후보가 남아 있으면 계정 자리를 기다리지 않고 넘어간다. 마지막 후보만 자리를 기다린다(`with_call_slot`, `lib/keeper/keeper_turn_account.ml:92`).
- 배정 밖으로 가는 길은 없다.

### 사람 몫으로 막힌 계정은 이미 안다

- `Runtime_credential_refusal`(`lib/runtime/runtime_credential_refusal.mli`)은 자격증명 범위마다 마지막 거절을 메모리에 둔다.
  - 401 이나 로그인이 풀린 공식 클라이언트는 `Credential_rejected` 다.
  - 이유 없는 400 은 `Refused_without_reason` 이다. 다음 시도는 가장 작은 요청을 먼저 보낸다(`Keeper_scope_probe`). 그것도 거절되면 `Every_request_refused` 다. 사용 한도 400 이 이 길로 간다.
  - 같은 범위에 답이 오면 지운다.
- runtime standing 은 이 표와 결제·한도 거절을 읽어 계정을 `Blocked_account` 로 막고 원인을 붙인다(`Runtime_standing_laws.account_cause`). 원인은 키 없음, 자격증명, 결제, 한도 창, 요청 다섯이다. Usage 화면이 이것을 보여 준다.
- `Server_provider_rest_broadcast.install`(`lib/server/server_provider_rest_broadcast.ml:98`) fiber 는 쉼이나 standing 이 바뀔 때 깬다. Keeper 행의 쉼(`shown_rest`)과 standing 문서를 다시 계산한다.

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

운영자 Keeper 의 턴만 넘어간다(`Operator_keeper_turn`).

- 사람 Keeper 의 턴과 Slack 손님 walk 는 주인의 런타임에서만 돈다. 다른 런타임은 거절된다(`lib/runtime/runtime_account_access.mli:447-452`). 그래서 넘어가지 않는다.
- one-shot walk, 도구 판정 walk, fusion 자리, Lane Add-on sampling 은 Keeper 턴이 아니다. 넘어가지 않는다.
- exact lane(`[runtime.exact_output_lanes]`, `[runtime.addon_exact_lanes]`)은 넘어가지 않는다. exact walk 는 출력 계약이 정한 후보만 걷는다.

### 어떻게 붙나

운영자 Keeper 턴의 후보 목록 끝에 예비 lane 의 후보를 붙인다.

- 자기 배정에 이미 있는 후보는 다시 붙이지 않는다.
- 이번 턴 요청을 받을 수 없는 후보는 붙이지 않는다.
  - 선언한 창이 이번 턴 문맥 예산보다 작은 후보
  - 요청에 든 미디어를 못 읽는 후보
- 문맥 예산은 지금처럼 자기 후보로만 정한다. 예비 후보 때문에 모든 턴의 예산이 줄지 않는다.
- 붙이는 순서는 예비 lane 의 `order` 가 정한다. `spread_by_keeper` 를 권한다. 넘어간 Keeper 들이 첫 후보 하나에 몰리지 않는다.

### 붙인 뒤에는 지금 규칙이 목록 전체에 그대로 적용된다

- 선언 순서는 자기 후보가 먼저다. 조건이 같으면 자기 후보를 먼저 부른다.
- 실패 표시가 있거나 쉬는 자기 후보는, 부를 수 있는 예비 후보 뒤로 간다. 지금 lane 안에서 뒤 후보가 앞으로 오는 것과 같다.
- 재개 walk 의 차례도 같다. 실패한 후보는 자기 후보든 예비 후보든 맨 뒤에 온다.
- 기다릴지는 지금처럼 머리가 정한다.
  예비 후보 하나라도 부를 수 있으면 머리는 그 후보다. 자기 후보가 모두 며칠 쉬어도 턴은 기다리지 않는다.
- 예비 후보까지 모두 말한 시각까지 쉬면 지금처럼 기다린다. 기다리는 시각은 목록 전체에서 가장 빠른 풀림이다.
- 다음 후보로 넘어가도 되는지는 실패 판정과 효과 울타리(`allow_retry`)가 지금처럼 정한다. 예비 lane 은 후보를 늘릴 뿐이다.
- 예비 후보도 「뒤에 남은 후보」다. 자기 후보의 계정 자리가 차 있으면 기다리지 않고 다음 후보로 간다. 자리를 기다리는 것은 목록의 마지막 후보뿐이다.

### 후보 목록을 읽는 곳

예비 후보는 자기 후보와 나눈 값으로 들고 다닌다. 읽는 곳마다 아래 표대로 고른다.

| 읽는 곳 | 예비 후보 |
|---|---|
| walk 순서(`keeper_turn_driver.ml:2763`, 공식 클라이언트 이어가기 `:2748`) | 붙인다 |
| walk 쉼과 실패 뒤 기다림(`assignment_walk_rest` `:638`, `next_dispatch_after_failure` `:681`) | 붙인다 |
| 재개 순서(`resumed_walk_order` `:371`) | 붙인다 |
| 저장된 재개 hint 의 확인(`lib/keeper/keeper_heartbeat_loop.ml:326`, `lib/keeper/keeper_direct_runtime_continuation.ml:63`) | 붙인다. hint 가 예비 후보를 적을 수 있다 |
| 깨우기 snapshot(`host_keeper_dispatch_snapshot`, `runtime.ml:1944`) | 붙인다. 예비 lane 이 바뀌면 기다리던 Keeper 가 깬다 |
| 대기 목록(`lib/server_keeper_waiting_inventory.ml:1551`) | 붙인다. 예비 후보가 돌면 「배정을 바꾸라」고 하지 않는다 |
| 쉼 보여 주기(`server_provider_rest_broadcast.ml:35`), run context(`lib/keeper/keeper_run_context.ml:88`), 다음 요청 예보(`lib/keeper/keeper_next_request_forecast.ml:803`) | 붙인다. walk 와 같은 목록을 보여 준다 |
| 문맥 예산(`keeper_unified_turn_pre_dispatch.ml:82`), 첫 후보의 창(`lib/keeper/keeper_context_runtime.ml:210`), 진입 런타임(`runtime.ml:2015`) | 붙이지 않는다 |
| 사람 Keeper, 손님 walk, one-shot, 도구 판정, fusion, Lane Add-on sampling(`lib/server/server_lane_addon_sampling.ml:43`) | 붙이지 않는다 |

`assignment_walk_order`(`keeper_turn_driver.ml:610`)는 Keeper walk 와 Lane Add-on sampling 이 같이 읽는다.
누구의 walk 인지를 인자로 받아, 운영자 Keeper 턴일 때만 붙인다.

### 설정

- 없는 lane id 나 exact lane id 를 적으면 설정을 거절한다.
- 예비 lane 에 사람의 런타임이 있으면 거절한다. 운영자 Keeper 턴은 사람의 런타임에서 거절된다(`runtime_account_access.mli:449-450`).
- `[runtime]` 는 모르는 키를 거절한다(`lib/runtime/runtime_toml.ml:161`). 키를 읽는 빌드를 설치한 뒤에 키를 적는다.
- lane 이름을 바꾸거나 지울 때, 배정·기본 경로·Fusion 자리와 함께 `spare` 도 옮기거나 거절한다(`lib/runtime/runtime_lane_edit.ml:153`).
- 대시보드 런타임 설정에서 `spare` 를 보고 고칠 수 있다. 헌법 성공 기준 「모든 설정을 직접 할 수 있고 TOML 이 올바르게 반영된다」를 따른다.

### 비용

- 넘어간 Keeper 는 예비 lane 에 원래 배정된 Keeper 와 계정 자리를 나눠 쓴다. 그 Keeper 들의 대기가 늘 수 있다.
- 예비 lane 의 모델은 자기 lane 의 모델과 다를 수 있다. 같은 Keeper 가 턴마다 다른 모델로 답할 수 있다. 지금 lane 안에서도 그렇다.

## 제안 2. 알림

새 상태·새 사건·새 Gate 를 만들지 않는다. 이미 계산하는 두 값이 바뀔 때 알린다.

### 가. 계정이 사람 몫으로 막혔다

- runtime standing 이 자격증명 범위를 `Blocked_account` 로 바꾸면 알린다. 원인(`account_cause`)을 같이 보인다.
- 사용 한도 400 은 가장 작은 요청까지 거절된 뒤(`Every_request_refused`) 여기에 든다. 요청을 잘못 만들어 생긴 400 한 번으로는 들지 않는다.
- 자격증명 범위마다 한 번이다. 키 하나를 런타임 여럿이 써도 알림은 하나다.
- 그 범위에 답이 와서 막힘이 풀리면 풀림을 알린다.

예비 lane 은 죽은 키를 가린다. 키가 죽은 후보는 매 턴 먼저 불려 실패하고, 턴은 예비 후보에서 성공한다.
턴이 성공하니 receipt 도 Pulse 도 조용하다. 그래서 가 는 제안 1 과 같이 들어간다.

### 나. 부를 후보가 없다

- 한 배정의 Keeper 가 모두 provider 가 말한 시각까지 기다리면 알린다. 예비 후보까지 모두 쉬는 경우다.
- 알림에는 배정 id, 가장 빠른 풀림 시각과 그 런타임, 기다리는 Keeper 이름을 담는다.
- 값은 fiber 가 Keeper 행마다 이미 계산하는 쉼(`shown_rest`)에서 나온다.
- 그 배정의 Keeper 하나라도 부를 수 있게 되면 풀린다. 운영자가 Keeper 를 다른 배정으로 옮겨도 풀린다.
- 실패 횟수나 시간 문턱으로 알리지 않는다.

### 어디로 가나

- **서버**: 위 fiber 가 가 나 의 바뀜을 보면 `Notify` 로 OS 알림을 보낸다. 알림 도구가 있는 데스크톱에서만 뜬다.
- **대시보드**: 셸 알림 종류에 `runtime` 을 더한다. 지금 종류처럼 브라우저가 feed(standing 문서, Keeper 행의 쉼)를 읽어 바뀜을 찾는다. 탭이 열려 있으면 브라우저 알림이 뜬다.
- 서버를 다시 띄우거나 페이지를 새로 열면, 처음 읽은 값을 기준으로 삼는다. 그 뒤 바뀜만 알린다. 지금 막힌 것은 Usage 화면과 Keeper 화면이 보여 준다.
- 알림은 provider 가 보낸 문장을 싣지 않는다. 원인과 런타임 또는 배정만 싣는다. 자세한 것은 Usage 화면과 Keeper 화면이 지금 권한으로 보여 준다.
- Activity 에 사건을 쓰지 않는다. 알림은 기록이 아니라 보이기다.

### 알리지 않는 것

- 예비 후보까지 시간이 풀 실패(망 실패, 429)만 이어지는 Keeper 는 알리지 않는다. 이 Keeper 는 `retrying` 으로 보인다. 숫자 문턱 없이 알릴 방법은 정할 것 4 에 둔다.
- Keeper 주의 상태가 `blocked` 로 바뀔 때 미는 일은 이 RFC 밖이다. #59904 를 고친 뒤 정한다.

## 정할 것

1. 예비 키를 전역 하나로 둘지, lane 마다 둘지. 이 RFC 는 전역 키 하나로 시작한다. 넘어가면 안 되는 운영자 Keeper 가 생기면 그때 끄는 길을 더한다.
2. 런타임 하나에 바로 배정한 운영자 Keeper 도 넘어갈지. 이 RFC 는 넘어간다고 본다. 바로 배정은 후보 하나인 lane 이다.
3. 알림을 Slack·Discord 로도 보낼지. 이 RFC 는 서버 OS 알림과 대시보드만 켠다.
4. 예비 후보까지 모두 실패한 턴을 알릴지. 「후보를 다 썼다」는 사실이라 숫자 문턱은 없다. 7일 기록에서 몇 번인지는 아직 세지 않았다. 세어 본 뒤 정한다.
5. 가 의 원인 가운데 「한도 창」(날짜 없는 한도 거절)도 알릴지. 한도 창은 시간이 지나면 풀린다. 언제 풀리는지 모를 뿐이다.

## 단계

스택 PR 셋이다. 시험은 새 동작만 본다.

1. 예비 키와 walk
   - 키가 없으면 walk 후보 목록이 지금과 같다.
   - 자기 후보가 모두 말한 시각까지 쉬면 walk 가 예비 후보를 부른다. 턴은 기다리지 않는다.
   - 조건이 같으면 자기 후보가 예비 후보보다 먼저 불린다.
   - 효과 울타리가 막은 실패 뒤에는 예비 후보로도 넘어가지 않는다.
   - 창이 이번 턴 예산보다 작은 예비 후보는 붙지 않는다.
   - 두 lane 에 같은 후보가 있으면 한 번만 불린다.
   - 재개 walk 에서 실패한 후보는 예비 후보 뒤에 온다.
   - 사람 Keeper 턴과 Lane Add-on sampling 의 후보에는 예비 후보가 붙지 않는다.
   - 없는 lane id, exact lane id, 사람의 런타임이 든 lane 은 설정을 읽을 때 거절한다.
   - lane 이름을 바꾸면 `spare` 도 따라 바뀐다.
2. 알림 계산
   - standing 이 `Blocked_account` 로 바뀌면 바뀜 하나, 풀리면 풀림 하나가 나온다. 같은 상태가 이어지면 더 나오지 않는다.
   - 한 배정의 Keeper 가 모두 말한 시각까지 기다리면 바뀜 하나가 나온다. Keeper 를 다른 배정으로 옮기면 풀림이 나온다.
3. 보내는 곳: 서버 `Notify`, 대시보드 셸 알림 종류 `runtime`.

## 검증

넣은 뒤 일주일 기록을 같은 방법으로 다시 잰다.

- 방법: Keeper 마다 턴 행을 시간순으로 놓는다. 성공하지 못한 턴이 1시간 넘게, 3턴 넘게 이어진 구간을 막힘으로 센다.
- 막힘 Keeper-시간 합계를 본다. 지금은 410시간이다. 그중 237시간이 예비 lane 이 덮을 수 있던 몫의 상한이다.
- 예비 키를 켠 뒤 남은 막힘은 한 건씩 턴 기록을 연다. 예비 후보를 부르지 않은 이유를 적는다.
  이유는 효과 울타리, 모두 쉼, 창·미디어 거름, 사람 Keeper 가운데 하나여야 한다. 다른 이유가 나오면 결함이다.
- 알림 수를 본다. 근사로는 일주일에 약 19번이다.
- 예비 lane 에 원래 배정된 Keeper 의 계정 자리 대기 시간을 본다.
- 잰 스크립트는 저장소에 넣지 않는다. 결과는 구현 PR 본문에 남긴다.

## 하지 않는 것

- 아무 런타임이나 무작위로 고르지 않는다. 일부러 뺀 경로가 되살아난다. 돈이 드는 경로, 크레딧이 없는 경로가 그렇다.
  예비 lane 은 운영자가 적은 목록 안에서만 걷는다. 몰림은 `spread_by_keeper` 가 Keeper 이름으로 나눈다.
- 모든 런타임을 예비 후보로 자동으로 모으지 않는다. 같은 이유다.
- 쉼을 파일에 저장하지 않는다(#49566).
- 실패가 거듭될수록 쉼을 늘리지 않는다. 숫자가 흐름을 정하게 된다.
- 사람 몫으로 막힌 계정의 후보를 walk 에서 빼지 않는다. 지금처럼 가장 작은 요청을 먼저 보내 보고 넘어간다. 빼려면 「풀었다」는 새 상태가 필요하다.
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

LiteLLM 과 OpenRouter 는 대체 경로를 설정이나 요청에 적은 목록으로 둔다. 무작위로 고르지 않는다.
