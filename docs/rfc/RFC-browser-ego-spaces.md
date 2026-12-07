---
rfc: "browser-ego-spaces"
title: "One browser Add-on worker serves several ego lite Spaces and Keepers choose among them"
status: Draft
created: 2026-12-07
author: vincent + claude
related: ["browser-live-ego"]
---

# RFC — worker 하나가 ego Space 여러 개를 맡고, Keeper 가 고른다

## 1. 문제

운영자는 ego lite 에 Space 를 여러 개 만들어 두었다. Profile 마다 로그인이 다르다.
Keeper 는 그중 Space 하나에만 붙고, 나머지는 쓰지 못한다. 원인은 넷이다. (기준 커밋 `1a4d0990fdd`)

1. 설정이 Space 하나를 담는다. `Browser_configuration.live_ego = {command; space}` 이고
   `runtime.toml` 의 `[browser.live.ego]` 도 `space` 를 하나만 받는다.
   설치 binding 의 `space` 가 이를 덮어쓸 수 있지만, 설치 하나가 Space 하나다.
2. worker 가 Space 하나를 연다. `Browser_addon_owner` 는 ego 연결을 transport 당 하나만 받고
   (`attach_live`), `ego_space` 도 값 하나다. `Browser_addon_live_ego.run` 은 `serve_space` 를 한 번 돈다.
3. 운영자가 만든 Space 는 열지 않는다. ownership 이 `user` 이면 `Browser_ego_peer.open_space` 가
   "belongs to ..., not to an agent" 로 끝낸다. ego SDK 도 `claimTaskSpace` 없이는 `user` 소유 Space 를 열지 못한다.
4. Keeper 는 Space 가 무엇을 위한 것인지 모른다. 고르는 데 쓸 수 있는 값은 `space.id` 와 `space.name` 뿐이다.

추가로 `lib/browser_lane_ego_setup.ml` 의 `default_space` 상수가 setup 때 Space 이름을 `runtime.toml` 에 써 넣는다.
운영 값이 코드에 있다.

## 2. 측정한 사실

[실측 기록](browser-ego-spaces-measurements.md)에 있다. 이 RFC 에 필요한 것만 옮긴다.

- 로그인은 Space 가 아니라 브라우저 Profile 을 따라간다. `listTaskSpaces()` 행에 `profileId` 가 있다.
- masc 가 `taskSpace(name)` 으로 만든 Space 는 기본 Profile 에 만들어졌다. masc 는 `profileId` 를 넘긴 적이 없다.
- `taskSpace(name, {profileId})` 는 새 Space 에만 `profileId` 를 받는다. 값은 `profiles()` 가 돌려주는 `id` 다.
- user 소유 Space 를 agent 가 쓰는 길은 `claimTaskSpace` 하나다. 소유가 agent 로 바뀐다. 승인이 기술적 조건인지는 미실측(E2)이다.
- 설치 여러 개의 Keeper 쪽 라우팅은 이미 된다. `Browser_addon_host.resolve` 가 clientId 로 worker 를 고른다.
  브라우저 설치끼리 `browser_command` export 이름이 겹쳐도 충돌이 아니다(`lane_addon_runtime.ml` 의 `serves_public_tools`).
  실제 worker 와 실제 ego 로는 검증된 적이 없다.
- `Browser_ego_peer.t` 는 이미 Space 별 상태(`space`, `input`, `finish_state`, `pages`, `uploads`)다.
- `claimTaskSpace`, `takeOverTaskSpace`, `handOff` 는 SDK 가 승인 대화상자로 막지 않는다(E2, E3).
  claim 하면 소유가 `agent` 로 바뀌고 열려 있던 탭이 남는다. 탭은 라벨이 없어서 `adopt` 가 있어야 다시 라벨이 붙는다.
- 쿠키는 Space 가 아니라 Profile 단위로 공유된다(E5). 같은 Profile 에 새로 만든 agent Space 는 운영자 Space 의 로그인을 읽는다.
- 프로필 없이 만든 새 Space 는 그 시점의 `isDefault` Profile 에 들어간다(E8). `isDefault` 는 운영자가 바꾸는 상태다(R3).
- `taskSpace(id)` 나 `takeOverTaskSpace(id)` 를 user 소유 Space 에 부르면 `nodejs` 프로세스가 끝난다(E1).
  이름으로 부르면 `EGO_TASK_SPACE_NAME_IN_USE` 가 `code` 로 오고 프로세스는 산다(E7).
- `finish` 는 user 나 unknown 출처의 탭을 닫지 않고 Space 를 사용자 소유로 돌린다(E4).
- Space 셋을 `nodejs` 프로세스 셋으로 동시에 돌려도 대화상자와 `takeOverTaskSpace` 종료가 프로세스를 넘어 퍼지지 않는다(E6).

## 3. 결정 (2026-12-07, 운영자)

1. 운영자가 만든 Space 를 그대로 쓰고, 필요하면 새 Space 도 만들고, Keeper 가 알아서 고른다.
2. 기존 Space 를 쓰는 길은 두 개를 다 구현한다. `claim`(소유를 agent 로 바꿔 열린 탭까지 쓴다)과
   `profile`(같은 Profile 에 새 agent Space 를 만들어 로그인만 쓴다). 실측(E2, E5)에서 둘 다 되어서 둘 다 남긴다.
3. 범위는 worker 하나가 Space 여러 개를 만들고 관리하는 데까지다.

## 4. 설계

### 4.1 타입

`Browser_configuration.ego_space` 와 `live_ego.space` 를 아래로 바꾼다. 옛 형식을 읽는 코드는 만들지 않는다(hard cut).

```ocaml
type reference = Named of string | Numbered of int
type profile = Profile_id of string        (* profiles() 의 id. 이름이 아니다 *)
type admission =
  | Agent_space of reference               (* 이미 있는 agent Space 를 이어 연다. 만들지 않는다. user 소유는 거절 *)
  | Claim_operator_space of int            (* claimTaskSpace *)
  | Profiled_space of { name : string; profile : profile }
type declared = { admission : admission; purpose : purpose option }
type served = { declared : declared list; on_demand : on_demand option }
```

- `live_ego = { command; served }`. `runtime.toml` 은 `[[browser.live.ego.spaces]]`, 설치 binding 은 `spaces` 배열이다.
  설치 binding 의 `spaces` 는 `runtime.toml` 의 목록 전체를 바꾼다. 필드별 덮어쓰기는 없다.
- worker CLI 는 `--live-ego-space` 와 `--live-ego-space-id` 를 지우고 `--live-ego-spaces <json>` 하나를 받는다.
  CLI 와 binding schema 는 같은 decoder 를 쓴다.
- `default_space` 상수를 지운다. setup 은 Space 를 지정하지 않으면 에러로 끝난다.
- 새 Space 는 항상 `Profiled_space` 로 만든다. `profileId` 를 생략하면 그 시점의 `isDefault` Profile 에 들어가고
  운영자가 `isDefault` 를 옮기면 바뀐다(E8). 그래서 `Agent_space` 는 만들지 않고 이어 열기만 한다.
  지금 `masc-keepers` 같은 Space 는 `Profiled_space` 로 같은 Profile 을 적는다.
- `Profiled_space` 는 같은 이름의 agent Space 가 이미 있으면 이어 열고, 그 행의 `profileId` 가 선언과 다르면 거절한다.
  기본 Profile 로 대신 열지 않는다.
- Space 를 열기 전에 `listTaskSpaces()` 로 `ownership` 을 읽는다. user 소유 Space 에 `taskSpace(id)` 를 부르면
  `nodejs` 프로세스가 끝나기 때문이다(E1). 이름이 user 소유와 겹치면 `EGO_TASK_SPACE_NAME_IN_USE` 를 `code` 로 읽는다(E7).
- 이름이 빈 Space 는 이름을 붙이기 전에는 쓰지 않는다. `ego_space` 가 이름을 비우지 않는다는 규칙을 Goal Space binding 저장소도 쓴다.
- `Claim_operator_space` 는 `ownership` 이 `user` 인 Space 만 claim 한다. 선언이 운영자의 승인이다.
  claim 은 Keeper 가 `recover` 를 부를 때 한 번만 실행한다. worker 를 시작할 때 일괄 claim 하지 않는다.
- claim 한 Space 에는 `finish` 규칙을 따로 두지 않는다. `finish` 는 user 나 unknown 출처의 탭을 닫지 않는다(E4).
  남은 위험은 `adopt` 한 탭이다. `adopt` 하면 agent 의 탭이 되어 `finish({keep: []})` 가 닫을 수 있다(E9, 미실측).
  E9 가 닫힌다고 답하면 claim 한 Space 의 `adopt` 를 막을지, `finish` 를 막을지를 그때 정한다.

### 4.2 owner 와 supervisor 를 Space 별로

- 연결된 Space 는 `client_id` 로, 못 연 Space 는 새 `slot_id`(UUID)로 가리킨다. 이름 비교로 대상을 찾지 않는다.
- `Browser_addon_owner`: `ego_space` 를 목록으로 바꾼다. "transport 당 연결 하나"를 "Space id 당 하나"로 바꾼다.
  못 연 Space 의 기록, 복구 함수, claim 진행 표시를 slot 별로 둔다. 같은 slot 의 claim 두 개는 계속 거절한다.
- `Browser_addon_live_ego.run`: 선언한 slot 마다 `serve_space` 반복을 띄운다. slot 마다 session, socket,
  `ego-browser nodejs` 프로세스, capture 디렉터리, downloads 폴더(`ego/<client_id>`)가 따로다.
  [RFC-browser-live-ego](RFC-browser-live-ego.md) §4 의 "연결 하나 = 프로세스 하나"를 Space 단위로 지킨다.
- 시작한 뒤 한 slot 이 실패하면 worker 를 끝내지 않고 그 slot 의 못 연 기록을 게시한다. 지금은 worker 가 끝난다.
  ego 버전을 읽지 못하는 것처럼 모든 slot 이 함께 겪는 실패만 worker 를 끝낸다.
- `take_over` 는 clientId 가 있는 경우만 남긴다. clientId 가 없는 경우는 worker 범위 제어 `Recover_space of slot_id` 로 나눈다.
  못 연 Space 가 여럿이면 Keeper 가 slot 을 지정한다.

### 4.3 Keeper 가 새 Space 를 연다

- BrowserAct 에 `open_space { name; purpose }` 를 더한다. clientId 는 받지 않는다.
  host 가 `on_demand` 를 선언한 worker 로 보낸다. 그런 worker 가 여럿이면 목록을 담은 거절을 낸다.
- Profile 은 운영자가 쓴 `on_demand` 선언에서 온다. Keeper 는 이름과 purpose 만 준다.
  Keeper 는 설치를 붙일 수 없다(`operator_authority`). 이미 허가된 worker 안에서 Space 를 여는 것이라 새 권한이 필요 없다.
- 같은 이름을 user 소유 Space 가 쥐고 있으면 거절한다.
- masc 는 Space 목록을 저장하지 않는다. Space 의 존재와 소유는 ego 가, 권한은 선언이 가진다.
  서버를 다시 시작하면 선언한 slot 만 서빙하고, on-demand Space 는 Keeper 가 `open_space` 를 다시 불러 이름으로 이어 연다.

### 4.4 Keeper 가 고른다

- `Browser_lane.client_info` 에 `purpose : purpose option` 을 `space` 옆에 더한다. `ego_space` 안에 넣지 않는다.
  `ego_space` 의 정확한 필드 decoder 를 Goal Space binding 저장소도 쓴다.
- `client_json` 과 observation 의 정확한 필드 목록, `Browser_addon_wire.client_of_json` 을 같이 바꾼다.
- `lane=live` 에 clientId 가 없는 모호한 거절도 `clients` 를 싣는다. 지금은 id 만 간다.
- Keeper 가 `space.name` 과 `purpose` 를 읽고 의미로 고른다. 코드는 문자열을 비교해 고르지 않는다.
  Keeper 가 쓴 `purpose` 는 지시가 아니라 데이터다. 스킬 문서에 그렇게 적는다.

### 4.5 Why 이 설계

| 선택 | 얻는 것 | 치르는 것 |
|---|---|---|
| Space 별 프로세스 | 대화상자 등 프로세스 안 상태가 Space 끼리 섞이지 않는다(E6) | Space 수만큼 `ego-browser nodejs` 프로세스가 뜬다. 셋까지 동시에 돌려 봤고 그 이상은 안 봤다 |
| `claim` 과 `profile` 둘 다 | `claim` 은 열린 탭까지 쓰고, `profile` 은 운영자 Space 를 건드리지 않고 로그인만 쓴다(E2, E5) | 타입에 변형이 둘이다. `claim` 한 Space 의 탭은 라벨이 없어서 `adopt` 가 필요하다 |
| 설치 대신 worker 가 Space 를 만든다 | Keeper 가 새 권한 없이 Space 를 만든다 | owner 와 supervisor 를 Space 별 상태로 바꾸는 재설계다 |
| Space 목록을 masc 가 저장하지 않는다 | ego 와 이중 SSOT 가 없다 | 서버를 다시 시작하면 on-demand Space 를 Keeper 가 다시 열어야 한다 |

## 5. 하지 않는 것

- claim 없이 user 소유 Space 를 여는 길. SDK 에 없다.
- Space 개수 상한. ego 자체 한계를 경계로 본다.
- 문자열 비교로 Space 를 고르는 코드.
- 옛 `space` 키를 읽는 reader 나 converter.
- 연결되지 않은 Space 목록을 보여 주는 화면. 실측 R1 의 행 모양이 나왔으니 따로 판단한다.

## 6. 구현 순서

native stack 으로 올린다. PR 하나는 출력 20k token 이하다.

| PR | 내용 |
|---|---|
| 0 | 이 RFC 와 실측 기록. E1~E7 결과로 `Profile` 모양과 지울 admission 을 정한다 |
| 1 | 타입, 설정, CLI, peer. `default_space` 삭제. worker 는 임시로 slot 하나만 받는다 |
| 2 | owner 를 slot 별로. `Recover_space`. host 라우팅 |
| 3 | supervisor 를 slot 별로. 임시 slot 한도를 지운다 |
| 4 | `open_space` 와 `on_demand` |
| 5 | `purpose`, 거절 응답의 `clients`, 스킬 문서, 화면 |
| 6 | 생략. `claim` 과 `profile` 이 둘 다 실측을 통과해서 지울 admission 이 없다 |

운영 `runtime.toml` 의 `space` 키는 새 빌드가 거절한다. PR 1 이 병합되면 운영자가 백업한 뒤 `[[spaces]]` 로 바꾼다.

## 7. 열린 질문

- E9: claim 한 Space 에서 `adopt` 한 탭이 `finish({keep: []})` 에 닫히는지. `adopt` 의 호출 모양은 이 측정에서 확인하지 못했다.
- 이름이 빈 Space(운영자가 Profile 창을 열면 생긴다)는 이름을 붙이기 전에는 쓰지 못한다. 빈 이름을 받게 할지는 Goal Space binding 저장소의 규칙과 함께 정한다.
- Profile 단위 쿠키 공유는 같은 사이트에 다른 계정으로 로그인한 두 Space 를 같은 Profile 에 두면 서로 덮어쓴다는 뜻이다. `on_demand` 의 Profile 선택이 이를 피하는 유일한 수단이다.
- `on_demand` 선언은 사실상 게이트다. 필요한 이유는 새 Space 의 Profile 을 어디서 받느냐 하나뿐이다. PR 4 전에 다시 판단한다.
- slot 하나가 보존 상태로 끝나면 모든 Space 의 downloads 가 함께 보존된다(`Browser_addon_downloads` 의 정리 단위). 보수적이지만 거칠다.
- 서버를 다시 시작한 뒤 Goal 에 묶인 on-demand Space 는 Keeper 가 다시 열 때까지 서빙되지 않는다. 얼마나 자주 일어나는지는 운영해 보고 판단한다.
