---
rfc: "a-blocked-lane-spills-to-an-overflow-lane-and-tells-the-operator"
title: "막힌 lane 은 넘침 lane 으로 이어 걷고, 사람만 고칠 수 있는 일은 운영자에게 알린다"
status: Draft
created: 2026-12-15
updated: 2026-12-15
author: vincent
related: ["one-slot-fault-judgment-for-every-walk", "provider-path-rest", "exact-lane-waits-for-a-stated-reset"]
---

# 막힌 lane 은 넘침 lane 으로 이어 걷고, 사람만 고칠 수 있는 일은 운영자에게 알린다

## 문제

2026-12-15, 운영 설치 하나에서 Keeper 여섯이 8시간 넘게 거의 턴을 못 돌았다.
여섯은 같은 lane 을 썼다. 그 lane 의 후보 셋 가운데 둘은 provider 가 말한 시각까지 며칠을 쉬었다.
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
실패 약 4,300턴은 이렇게 나뉜다.

| 실패 | 턴 | 다시 보내면 낫나 |
|---|---:|---|
| 400·401·402 (`invalid_request`·`auth`·`payment_required`) | 2,206 | 같은 답이 온다. 원인이 키·결제·사용 한도면 사람이 고친다 |
| 망·연결 실패, 스트림 멈춤 | 약 990 | 시간이 지나면 낫는다 |
| 429 | 822 | 시간이 지나면 낫는다 |
| 한도 소진, 모든 후보 쉼 | 121 | provider 가 말한 시각에 낫는다 |
| checkpoint | 77 | 이 RFC 밖이다 |

한 Keeper 가 1시간 넘게, 3턴 넘게 실패만 한 구간을 「막힘」으로 셌다.
막힘은 89번이다. Keeper 26명이 합쳐 410시간 막혀 있었다.

그중 61번(237시간, 58%)은 막힌 Keeper 의 배정 밖 런타임이 같은 시각 다른 Keeper 의 턴에 성공하고 있었다.
막힌 Keeper 는 그 런타임을 한 번도 부르지 않았다.
237시간은 상한이다. 그 런타임이 막힌 Keeper 의 턴까지 받아 줬을지는 모른다. 동시 실행 한도와 모델 차이가 있다.

61번이 시작된 실패는 이렇다.

| 시작한 실패 | 번 |
|---|---:|
| 망 실패 | 27 |
| 시각을 말하지 않은 429 | 17 |
| 400 | 6 |
| checkpoint | 4 |
| 인증 | 3 |
| 모든 후보 쉼 | 2 |
| 시각을 말한 한도 | 1 |
| 결제 | 1 |

대부분 시간이 지나면 낫는 실패다. 기다리는 동안 다른 런타임으로 돌 수 있었다.

### 이미 되는 것

- provider 가 풀리는 시각을 말하면 walk 는 그 전에 그 후보를 부르지 않는다.
  그 시각 안에서 다시 부른 호출은 7일 동안 58번(실패의 1.4%)이었다.
  일부는 서버를 다시 띄운 직후였다. 쉼은 메모리에만 있다(#49566). 이 RFC 는 이 58번을 다루지 않는다.
- 시각을 말하지 않은 429 는 60초 쉬고 순서만 뒤로 민다(RFC-provider-path-rest K4).
  그런 후보는 중앙값 59초 뒤 다시 불렸고 66%가 또 429 였다.
  같은 배정에 다른 후보가 없으면 Keeper 는 이 60초 주기에 묶인다.

### 알림을 기록에 대 봤다

이 RFC 의 두 알림 규칙(§2, §3)을 같은 7일 기록에 대 봤다.

- §3 「아무것도 못 돈다」: (배정, 날짜)로 묶어 9번.
- §2 「사람만 고칠 수 있다」: (런타임, 실패 코드)로 묶고, 그 런타임이 다시 성공할 때까지 한 번으로 세어 10번. 400 5번, 인증 4번, 결제 1번이다.

일주일에 약 19번이다. 같은 주 실패 턴은 약 4,300개였다.

## 지금 모양

기준 커밋은 `2f0ae089ce8` 이다.

### walk 는 배정 안에서만 걷는다

- 배정은 lane 하나나 런타임 하나를 가리킨다(`Runtime.resolve_assignment`).
- lane 이면 `Runtime_lane.ordered_candidates_for`(`lib/runtime/runtime_lane.mli:36`)가 후보 목록을 준다.
  이 목록을 5파일 10곳이 읽는다.
  - walk 순서: `lib/keeper/keeper_turn_driver.ml:616`
  - walk 쉼: `:630`
  - 재개 순서: `:374`
  - 첫 후보의 창 크기: `lib/keeper/keeper_context_runtime.ml:210`
  - 진입 런타임: `lib/runtime/runtime.ml:2015`
  - 요청 준비: `lib/keeper/keeper_unified_turn_pre_dispatch.ml:82`
  - 그 밖에 `keeper_turn_driver.ml:2748`·`:2763`, `runtime.ml:1953`, `keeper_direct_runtime_continuation.ml:48`
- walk 는 provider 가 말한 시각 전에는 후보를 부르지 않는다(`split_by_stated_wait`, `keeper_turn_driver.ml:1086`).
- 다음 후보로 넘어가도 되는지는 실패 판정(`Candidate_fault`)과 효과 울타리가 정한다.
- 후보가 모두 쉬면 walk 는 가장 빠른 풀림까지 턴을 쉼으로 끝낸다(`Provider_paths_waiting`, `:1919`).
- 후보가 모두 실패하면 턴은 `runtime lane %S exhausted all candidates`(`:1121`)로 끝난다.
- 배정 밖으로 가는 길은 없다.

### receipt 가 사람 몫과 시간 몫을 나눈다

- 실패 판정은 401·402·403·404 를 `Binding` 으로 둔다.
  이유를 기계가 못 읽는 거절은 `Unattributed` 다(`packages/agent_core/lib/llm_provider/candidate_fault.mli`).
  walk 는 둘 다 다음 후보로 넘긴다.
- 턴이 끝나면 receipt 가 처분을 정한다.
  - 인증 거절은 사람 몫이다(`Authorization_refused` → `Disp_operator_action_required`, `lib/keeper/keeper_execution_receipt.ml:290`).
  - 400 은 `Provider_runtime_failure Persistent` 다(`lib/keeper_runtime/keeper_terminal_reason.ml:256`). 처분은 `Disp_retry_later` 다(`keeper_execution_receipt.ml:315`).
  - 그래서 사용 한도가 400 으로 오면 다음 턴이 풀 일로 분류된다(#59904).

### 운영자에게 미는 알림이 없다

- receipt 가 사람 몫이면 Activity 사건 `keeper.operator_broadcast_required` 를 쓴다(`keeper_execution_receipt.ml:510`).
  이 사건을 골라 사람에게 미는 곳은 없다.
- 대시보드 셸 알림 종류는 `board`·`task`·`ask`·`schedule` 넷이다(`dashboard/src/shell/notifications/model.ts:11`).
  observer frame 으로 깨어 다시 읽는다(`install.ts:120`). 탭이 열려 있을 때만 뜬다.
- 서버 OS 알림(`lib/notify.ml`)은 멘션에만 쓴다(`lib/mcp_tool_runtime_comm.ml:139`, `lib/mcp_tool_runtime_board.ml:332`·`:379`).
- Pulse 주의 목록은 `attention.state` 가 `blocked` 인 Keeper 만 올린다(`dashboard/src/workspaces/pulse/pulse-model.ts:401`).

## 제안

### 1. 넘침 lane

`runtime.toml` 의 `[runtime]` 에 키 하나를 더한다.

```toml
[runtime]
default = "<lane 이나 런타임 id>"
overflow = "<lane id>"
```

키가 없으면 지금과 똑같이 돈다.

키가 있으면 Keeper 의 walk 는 자기 후보 뒤에 넘침 lane 의 후보를 이어 붙여 걷는다.
자기 후보에 이미 있는 후보는 다시 붙이지 않는다.

**자기 후보가 먼저다.**

- 순서는 두 부분에 따로 정한다. 넘침 후보는 아직 부를 수 있는 자기 후보 앞에 오지 않는다.
  실패 표시가 있는 자기 후보도 그렇다. walk 중간에 순서를 다시 정할 때(`demote_rest`, `keeper_turn_driver.ml:1069`)도 같다.
- 자기 후보가 모두 provider 가 말한 시각까지 쉬면, walk 는 기다리지 않고 넘침 후보를 부른다.
- 자기 후보가 이번 walk 에서 모두 실패하면, walk 는 넘침 후보로 이어 간다.

**넘어가는 규칙은 바꾸지 않는다.**

- 넘어가도 되는지는 실패 판정과 효과 울타리(`allow_retry`)가 지금처럼 정한다. 넘침은 후보를 늘릴 뿐이다.
- 넘침 후보까지 모두 쉬면 지금처럼 기다린다. 기다리는 시각은 두 부분 전체에서 가장 빠른 풀림이다.
- 넘침 lane 의 `order` 는 그 lane 이 정한다. `spread_by_keeper` 를 권한다. 넘친 Keeper 들이 첫 후보 하나에 몰리지 않는다.

**넘치는 배정과 안 넘치는 배정.**

- lane 배정과 런타임 하나 배정이 모두 넘친다. 런타임 하나는 후보 하나인 lane 으로 본다.
- exact lane(`[runtime.exact_output_lanes]`, `[runtime.addon_exact_lanes]`)은 넘치지 않는다. exact walk 는 출력 계약이 정한 후보만 걷는다.

**넘침을 붙이는 곳은 한 군데다.**

- 배정을 후보로 바꾸는 함수가 두 부분(`own`, `overflow`)을 나눈 값 하나를 돌려준다.
- 반환 타입이 바뀌므로 10곳은 컴파일러가 모두 짚는다. 자리마다 `own` 만 읽을지 둘 다 읽을지 고른다.
- 첫 후보만 읽는 곳(창 크기, 진입 런타임, 요청 준비)은 `own` 의 첫 후보를 그대로 읽는다.
- walk 순서, walk 쉼, 재개 순서는 두 부분을 다 읽는다.

**설정을 읽을 때 거절한다.**

- 없는 lane id 나 exact lane id 를 적으면 설정을 거절한다.
- `[runtime]` 는 모르는 키를 거절한다(`lib/runtime/runtime_toml.ml:161`). 키를 읽는 빌드를 설치하기 전에 키를 적으면 서버가 설정을 거절한다.

**비용.**

- 넘친 Keeper 는 넘침 lane 의 원래 Keeper 와 동시 실행 자리를 나눠 쓴다.
- 자리가 차면 지금처럼 masc 의 permit 대기열에서 기다린다(`Local_admission`).
- 넘침 lane 원래 Keeper 의 대기 시간은 늘 수 있다. §6 에서 잰다.

### 2. 사람만 고칠 수 있는 실패를 알린다

넘침은 고장 난 키를 가린다.
키가 죽은 후보는 매 턴 먼저 불려 실패한다. 턴은 넘침 후보에서 성공한다.
턴이 성공하니 receipt 도 Pulse 도 조용하다. 그래서 §1 과 §2 는 같이 들어간다.

**대상.** 후보 시도 하나가 아래로 끝났고, provider 가 풀리는 시각을 말하지 않았다.

- `Binding Credential`(401), `Binding Account`(402), `Binding Account_access`(403), `Binding Model_absent`(404)
- `Unattributed`. 사용 한도 400 이 여기 든다.
- 실패 판정 밖에 있는 provider 오류 계열의 인증 거절(`Llm_provider.Error.AuthError`, `AuthorizationError`)

**알림에 담는 것.** 런타임 id, 판정, provider 가 보낸 문장 그대로다.
masc 는 문장을 읽고 갈래를 나누지 않는다(RFC-one-slot-fault-judgment-for-every-walk §5). 문장은 사람이 읽는다.

**상태가 바뀔 때만 알린다.**

- 런타임이 「사람 몫」에 들어갈 때 한 번 알린다.
- 그 런타임이 다시 성공할 때 한 번 알린다(풀림).
- 같은 런타임이 같은 판정으로 또 실패하면 알리지 않는다.
- 「사람 몫」은 런타임마다 마지막 시도 결과에서 나온 파생값이다. 메모리에만 둔다.
- 서버를 다시 띄우면 비고, 다음 실패에서 한 번 더 알린다.

### 3. 아무것도 못 돌 때 알린다

**대상.** 넘침 후보까지 모두 provider 가 말한 시각까지 쉬어서 턴이 쉼으로 끝났다(`Provider_paths_waiting`).
넘침 키가 없으면 자기 후보만으로 같다.

**알림에 담는 것.** 배정 id, 가장 빠른 풀림 시각과 그 런타임, 지금 그 배정에서 기다리는 Keeper 수와 대기 행 수다.

**상태가 바뀔 때만 알린다.** 배정마다 들어갈 때 한 번이다. 그 배정에서 턴 하나가 성공하면 풀린다.

실패 횟수나 시간 문턱으로 알리지 않는다.
망 실패와 429 가 이어지는 일은 넘침이 받는다.
넘침까지 실패만 이어지는 Keeper 는 주의 상태가 보여 준다(#59904).

### 4. 알림이 가는 곳

**사건.** Activity 에 `runtime.attention` 한 종류를 더한다. 원인은 닫힌 합타입이다.

```ocaml
type needs_person =
  | Credential | Account | Account_access | Model_absent | Unattributed | Provider_auth

type cause =
  | Needs_person of { runtime_id : string; fault : needs_person; provider_sentence : string }
  | Nothing_callable of { assignment_id : string; release_at : float; waiting_on : string }

type change = Entered of cause | Cleared of cause
```

**소비자 하나가 두 사건을 읽는다.**

- 새 `runtime.attention`
- 지금 미는 곳이 없는 `keeper.operator_broadcast_required`. 같은 (Keeper, 이유)는 그 Keeper 의 턴이 성공할 때까지 한 번만 민다.

**보내는 곳.**

- 대시보드: 셸 알림 종류에 `runtime` 을 더한다. 탭이 열려 있으면 브라우저 알림이 뜬다.
- 서버: `Notify` 로 OS 알림을 보낸다. 알림 도구가 있는 데스크톱에서만 뜬다.

## 5. 정할 것

1. 넘침 키를 전역 하나로 둘지, lane 마다 둘지.
   이 RFC 는 전역 키 하나로 시작한다. 넘치면 안 되는 lane 이 생기면 그때 lane 별 끄기를 더한다.
2. 넘침 lane 에 다른 주인의 계정이 있으면, 개인 Keeper 의 턴이 그 계정으로 돈다.
   넘침 lane 에 무엇을 넣을지는 운영자가 정한다. 이 RFC 는 막지 않는다. 막아야 하면 1 의 lane 별 끄기가 그 자리다.
3. 런타임 하나에 바로 배정한 Keeper 도 넘칠지. 이 RFC 는 넘친다고 본다.
4. 알림을 어디로 보낼지. 이 RFC 는 대시보드와 서버 OS 알림 둘을 켠다. Slack·Discord 로 보낼지는 정하지 않았다.
5. §2 에 `Unattributed` 를 넣을지.
   넣으면 요청을 잘못 만들어 생긴 400 도 알린다. 그 런타임이 다시 성공하면 풀린다. 7일 기록에서 400 알림은 5번이었다.
6. §2 에 `Account_access`(403)를 넣을지.
   403 뒤 walk 는 provider 사용량을 읽는다. 풀리는 시각이 나오면 §3 쪽 일이다.
   넣는다면 사용량을 읽은 뒤 시각이 없을 때만 알린다.

## 6. 단계와 검증

스택 PR 셋이다. 시험은 새 기능의 동작만 본다.

1. 넘침 키와 walk
   - 키가 없으면 walk 후보 목록이 지금과 같다.
   - 자기 후보가 모두 말한 시각까지 쉬면 walk 가 넘침 후보를 부른다.
   - 실패 표시가 있는 자기 후보가 표시 없는 넘침 후보보다 먼저 불린다.
   - 효과 울타리가 막은 실패 뒤에는 넘침 후보로도 넘어가지 않는다.
   - 넘침 후보까지 모두 쉬면 기다리는 시각이 두 부분 전체의 가장 빠른 풀림이다.
   - 두 lane 에 같은 후보가 있으면 한 번만 불린다.
   - 없는 lane id 나 exact lane id 는 설정을 읽을 때 거절한다.
2. `runtime.attention` 사건과 상태 바뀜
   - 같은 런타임이 같은 판정으로 두 번 실패해도 사건은 하나다.
   - 그 런타임이 성공하면 풀림 사건이 하나 나온다.
   - 넘침 후보까지 모두 쉬면 `Nothing_callable` 사건이 하나 나온다.
3. 소비자
   - 대시보드 셸 알림 종류 `runtime` 과 서버 `Notify` 가 사건 하나에 한 번 뜬다.
   - `keeper.operator_broadcast_required` 도 같은 소비자가 읽는다.

넣은 뒤 일주일 기록을 같은 방법으로 다시 잰다.

- **방법.** Keeper 마다 턴 행을 시간순으로 놓는다. 성공이 아닌 턴이 1시간 넘게, 3턴 넘게 이어진 구간을 막힘으로 센다.
  막힘 동안 그 Keeper 가 부르지 않은 런타임이 다른 Keeper 에게 성공했는지 본다.
- **목표.** 넘침 키를 켠 뒤 「넘침 후보를 한 번도 부르지 않은 막힘」이 0번이다. 지금은 61번(237시간)이다.
- **같이 볼 것.**
  - 막힘 Keeper-시간 합계. 지금은 410시간이다.
  - 알림 수. 기록에 대 본 값은 주 약 19번이다.
  - 넘침 lane 원래 Keeper 의 permit 대기 시간.
- 잰 스크립트는 저장소에 넣지 않는다. 결과는 PR 본문에 남긴다.

## 7. 하지 않는 것

- 아무 런타임이나 무작위로 고르지 않는다. 일부러 뺀 경로가 되살아난다. 돈이 드는 경로, 크레딧이 없는 경로, 다른 주인의 계정이 그렇다.
  넘침은 운영자가 적은 lane 안에서만 걷는다. 몰림은 `spread_by_keeper` 가 Keeper 이름으로 나눈다.
- 모든 런타임을 넘침 후보로 자동으로 모으지 않는다. 같은 이유다.
- 쉼을 파일에 저장하지 않는다(#49566).
- 실패가 거듭될수록 쉼을 늘리지 않는다. 숫자가 흐름을 정하게 된다.
- 사람 몫 실패가 난 후보를 사람이 풀 때까지 막지 않는다.
  막으려면 「풀었다」는 새 상태와 Gate 가 필요하다. 그 후보는 매 턴 한 번 빨리 실패하고 walk 는 다음으로 간다.
  이 비용은 넣은 뒤 잰다.
- provider 문장에서 이유를 읽지 않는다.
- exact lane 은 넘치지 않는다.
- 대기열 뭉치기(같은 PR 의 옛 알림 합치기)는 하지 않는다. 런타임이 돌자 한 턴에 약 27행씩 빠졌다.
- 시각 없는 429 를 한 번만 떠보는 일, 망 실패 뒤 기다림 바꾸기는 하지 않는다.
  넘침이 들어가면 이 실패들은 「Keeper 가 멈춤」에서 「시도 하나가 실패」로 준다. 넣은 뒤 다시 잰다.

## 8. 참고

- LiteLLM Router([routing](https://docs.litellm.ai/docs/routing)).
  배포(deployment)마다 쉼을 둔다. 429 는 바로 쉬게 한다.
  우선순위(`order`)를 다 쓰면 설정의 `fallbacks` 에 적은 모델 묶음으로 넘어간다.
  오류 종류마다 허용 실패 수를 따로 둔다(`AllowedFailsPolicy`).
- OpenRouter 모델 대체([model fallbacks](https://openrouter.ai/docs/guides/routing/model-fallbacks)).
  요청이 우선순위대로 적은 `models` 목록 안에서만 다음 모델로 넘어간다. 마지막 모델도 실패하면 그 오류를 돌려준다.
- Envoy outlier detection([outlier](https://www.envoyproxy.io/docs/envoy/latest/intro/arch_overview/upstream/outlier)).
  host 를 연달아 꺼낸 횟수만큼 꺼내 두는 시간을 늘린다(`max_ejection_time` 까지). 이 RFC 는 이 방식을 따르지 않는다(§7).

LiteLLM 과 OpenRouter 는 대체 경로를 설정이나 요청에 적은 목록으로 둔다. 무작위로 고르지 않는다.
