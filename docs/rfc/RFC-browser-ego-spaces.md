---
rfc: "browser-ego-spaces"
title: "Keepers open their own ego lite Spaces, one browser Add-on worker per Space"
status: Draft
created: 2026-12-07
author: vincent + claude
related: ["browser-live-ego", "a-keeper-keeps-its-browser-space"]
---

# RFC — Keeper 가 ego Space 를 스스로 열고 고른다

## 1. 문제

Keeper 는 ego lite 의 Space 하나를 다 같이 쓴다. 그 Space 가 운영자에게 넘어가면 모든 Keeper 가 멈춘다.

2026-12-01 부터 12-07 까지의 tool call 기록을 셌다(실측 기록(`browser-ego-spaces-measurements.md`, 커밋 `ee008aca0f3`) U1).

- 브라우저 호출은 2,930번이고, 일을 못 하고 끝난 답은 256번이다.
- 그중 55번이 "the operator holds this ego task space, so nothing was done" 이다. 문구 하나로는 가장 많다.
- 그 주에 브라우저를 쓴 Keeper 11명이 모두 한 번 이상 받았다. 넘긴 Keeper 하나가 아니라 같은 Space 를 쓰던 나머지도 받는다.

원인은 넷이다. (기준 커밋 `1a4d0990fdd`)

1. 설정이 Space 하나를 담는다. `[browser.live.ego]` 의 `space` 가 값 하나이고,
   `lib/browser_lane_ego_setup.ml` 의 `default_space` 상수가 setup 때 그 이름을 써 넣는다. 운영 값이 코드에 있다.
2. Keeper 는 Space 를 더 열 수 없다. Space 를 하나 더 쓰려면 ego 설치를 하나 더 붙여야 하는데,
   host 프로세스 설치는 운영자만 붙인다(`Lane_addon_operator_authority.authorize_execution`).
3. 운영자가 만든 Space 는 열지 않는다. ownership 이 `user` 이면 `Browser_ego_peer.open_space` 가 거절한다.
4. Keeper 는 Space 가 어느 Profile 에 있는지 모른다. 로그인은 Profile 을 따라가는데 연결 정보에는 `space.id` 와 `space.name` 뿐이다.

## 2. 측정한 사실

실측 기록(`browser-ego-spaces-measurements.md`, 커밋 `ee008aca0f3`)에 있다. 이 RFC 에 필요한 것만 옮긴다.

- 로그인은 Space 가 아니라 브라우저 Profile 을 따라간다. `listTaskSpaces()` 행에 `profileId` 가 있다.
- 쿠키는 Profile 단위로 공유된다(E5). 같은 Profile 에 새로 만든 agent Space 는 운영자 Space 의 로그인을 읽는다.
- masc 가 `taskSpace(name)` 으로 만든 Space 는 기본 Profile 에 만들어졌다. masc 는 `profileId` 를 넘긴 적이 없다.
- `taskSpace(name, {profileId})` 는 새 Space 를 만들 때만 `profileId` 를 받는다. 이미 있는 agent Space 의 이름에 그 Space 와 같은 `profileId` 를 줘도 무시하지 않고 오류를 던진다(E10). 다른 `profileId` 를 준 경우와 운영자 소유 이름에 준 경우는 재지 않았다. masc 는 그 호출을 하지 않는다. 값은 `profiles()` 가 돌려주는 `id` 다(R1).
- 프로필 없이 만든 새 Space 는 그 시점의 `isDefault` Profile 에 들어간다(E8). `isDefault` 는 운영자가 바꾸는 상태다(R3).
- user 소유 Space 를 agent 가 쓰는 길은 `claimTaskSpace` 하나다. 소유가 agent 로 바뀌고 열려 있던 탭이 남는다(E2).
  SDK 는 `claimTaskSpace`, `takeOverTaskSpace`, `handOff` 를 승인 대화상자로 막지 않는다(E2, E3).
- `taskSpace(id)` 나 `takeOverTaskSpace(id)` 를 user 소유 Space 에 부르면 `nodejs` 프로세스가 끝난다(E1).
  이름으로 부르면 `EGO_TASK_SPACE_NAME_IN_USE` 가 `code` 로 오고 프로세스는 산다(E7).
- `finish` 는 user 나 unknown 출처의 탭을 닫지 않고 Space 를 사용자 소유로 돌린다(E4, E9).
- Space 셋을 `nodejs` 프로세스 셋으로 동시에 돌려도 대화상자와 `takeOverTaskSpace` 종료가 프로세스를 넘어 퍼지지 않는다(E6).
- 설치 여러 개의 Keeper 쪽 라우팅은 이미 된다. `Browser_addon_host` 가 모든 worker 의 연결을 모으고 clientId 로 worker 를 고른다.
  실제 worker 와 실제 ego 로 설치 둘 이상을 동시에 돌려 본 적은 없다.
- 설치 하나는 worker 프로세스 하나다. 떠 있는 `masc-browser-addon-worker` 의 RSS 는 53.8MB 였다(U2, 한 번 측정).
  `ego-browser nodejs` 프로세스는 어느 설계에서나 Space 마다 하나다.
- `Browser_addon_host` 는 이미 `Lane_addon_runtime` 을 부른다. runtime 에는 설치를 붙이는 `dispatch ~operation:Attach` 가 있다.

## 3. 결정 (2026-12-07, 운영자)

1. 운영자가 만든 Space 를 그대로 쓰고, 필요하면 새 Space 도 만들고, Keeper 가 알아서 고른다.
2. 기존 Space 를 쓰는 길은 두 개를 다 구현한다. `claim`(소유를 agent 로 바꿔 열린 탭까지 쓴다)과
   `profile`(같은 Profile 에 새 agent Space 를 만들어 로그인만 쓴다). 실측(E2, E5)에서 둘 다 되어서 둘 다 남긴다.
3. Keeper 는 충돌이나 점유를 이유로 멈추지 않는다. 쓰던 Space 를 못 쓰면 다른 Space 를 이름으로 열어 계속한다.
4. Keeper 가 Profile 을 스스로 판단해 Space 를 직접 연다. Profile 허용 목록은 두지 않는다.

같은 날 앞서 정한 "worker 하나가 Space 여러 개를 만들고 관리한다"는 결정 3, 4 로 바꾼다.
그 결정이 풀려던 것은 Keeper 가 Space 를 여럿 쓰는 일이고, 설치 단위로도 된다(§4.5).

## 4. 설계

### 4.1 Space 하나에 worker 하나

- 설치 하나가 Space 하나를 맡는다. 지금 구조 그대로다. `Browser_addon_owner` 와 `Browser_addon_live_ego` 는 바꾸지 않는다.
- Space 마다 worker, `ego-browser nodejs` 프로세스, socket, capture 디렉터리, downloads 폴더가 따로다.
  한 Space 가 운영자에게 넘어가거나 그 프로세스가 끝나도 다른 Space 는 계속 돈다.

### 4.2 선언

`Browser_configuration.ego_space` 와 `live_ego.space` 를 아래로 바꾼다. 옛 형식을 읽는 코드는 만들지 않는다(hard cut).

```ocaml
type admission =
  | Agent_space of int                       (* 이미 있는 agent Space 를 번호로 이어 연다. 만들지 않는다 *)
  | Claim_operator_space of int              (* 운영자가 만든 Space. take_over 가 claimTaskSpace 로 되찾는다 *)
  | Profiled_space of { name : string; profile_id : string }  (* profiles() 의 id. 이름이 아니다 *)
type live_ego = { command : string; space : admission option }
```

- `runtime.toml` 은 `[browser.live.ego.space]` 표 하나, 설치 binding 은 `space` 표 하나다.
  키는 `name` 과 `profile`, 또는 `agent_space_id`, 또는 `operator_space_id` 다. 섞으면 거절한다.
- 설치 binding 의 `space` 가 없으면 `runtime.toml` 의 것을 쓴다. 둘 다 없으면 그 설치는 시작하지 않고 이유를 말한다.
- worker CLI 는 `--live-ego-space <json>` 하나를 받는다. TOML, binding, CLI 가 같은 decoder 를 쓴다.
- `default_space` 상수를 지운다. setup 은 `command` 만 쓴다.
- 새 Space 는 항상 `Profiled_space` 로 만든다. `profileId` 를 생략하면 운영자가 `isDefault` 를 옮길 때 다른 Profile 에 생긴다(E8).
- `Profiled_space` 는 열기 전에 `listTaskSpaces()` 에서 그 이름을 찾는다(E10).
  이름이 있고 `profileId` 가 선언과 같으면 목록의 그 행을 번호로 이어 연다. `profileId` 가 다르면 열지 않고 거절한다.
  이름만으로 열지 않는 이유는 목록을 읽은 뒤 그 Space 가 닫혔을 때다. 이름만으로 부르면 ego 가 그 이름을 기본 Profile 에 새로 만들고(E11), 그 Space 가 이름을 쥔다. 번호로 부르면 사라진 Space 는 열리지 않고 아무것도 만들어지지 않는다(E11).
  그 이름의 Space 가 운영자 소유면 열지 않는다. 운영자가 만든 Space 를 번호로 열면 `nodejs` 프로세스가 끝났다(E1). agent 가 만들고 끝내서 운영자 소유가 된 Space(E7)를 번호로 여는 경우는 재지 않았고, 같은 것으로 보고 부르지 않는다.
  이름이 없을 때만 `profileId` 를 줘서 만든다. 목록을 못 읽으면 열지 않는다. `profileId` 없이 열면 없는 Space 가 그 시점의 `isDefault` Profile 에 생기기 때문이다.
  연 뒤에도 `profileId` 를 다시 읽어 선언과 다르면 거절한다.
- Space 를 열기 전에 `listTaskSpaces()` 로 `ownership` 을 읽는다(E1). 번호로 선언한 Space 는 목록을 못 읽으면 열지 않는다.
- `Claim_operator_space` 만 claim 한다. claim 은 Keeper 가 `take_over` 를 부를 때 한 번 실행한다. worker 를 시작할 때 claim 하지 않는다.
- claim 한 Space 에는 `finish` 규칙을 따로 두지 않는다. `finish` 는 user 나 unknown 출처의 탭을 닫지 않는다(E4, E9).

### 4.3 Keeper 가 Space 를 연다

- BrowserAct 에 `open_space { name; profile }` 을 더한다. clientId 는 받지 않는다. 답은 새 연결의 clientId 다.
- host 가 runtime 에 설치를 하나 더 붙인다. 패키지는 운영자가 붙였고 worker 가 돌고 있는 ego 설치의 것을 그대로 쓴다.
  Keeper 가 연 설치의 패키지는 쓰지 않는다. 운영자의 ego 설치가 하나도 없으면 열지 않는다.
  binding 은 `space = { name, profile }` 이다. host 에서 도는 명령은 운영자가 설치한 그대로이고, Keeper 가 주는 것은 이름과 Profile 뿐이다.
- 여는 것은 Keeper 와 운영자다. Keeper 가 뒤에 없는 호출(로그인만 한 agent)은 거절한다.
- 그래서 Keeper 에게 host 프로세스 설치를 붙이는 권한을 주지 않는다. `authorize_execution` 은 바꾸지 않는다.
  넓어지는 것은 Keeper 가 닿는 로그인 Profile 이고, 이는 결정 4 다.
- masc 는 Space 목록을 저장하지 않는다. Space 의 존재와 소유는 ego 가 가진다.
  Keeper 가 연 Space 는 `finish_space` 로 닫는다. 닫지 않은 Space 는 ego 에 남고, 같은 이름으로 `open_space` 하면 이어 연다.
- runtime 은 설치마다 "Keeper 가 열었다"는 표시 하나를 메모리에 둔다. 갈아 끼우기와 자동으로 떼기는 이 표시가 있는 설치에만 한다.
  운영자가 붙인 설치는 설정 선언이 있든 없든 건드리지 않는다.
- 이름은 Keeper 사이에 공유한다. runtime 은 "Keeper 가 열었다"만 적고 어느 Keeper 인지는 적지 않는다.
  다른 Keeper 가 연 이름을 부르면 그 Space 의 연결을 `alreadyOpen: true` 로 받는다. 운영자가 설정한 Space 를 Keeper 들이 같이 쓰는 지금 방식과 같다.
  혼자 쓸 Space 는 이름에 자기 Keeper 이름을 넣는다. 도구 설명과 스킬이 이를 적는다. Keeper 마다 소유를 가르는 일은 하지 않는다(§5).

이 절에서 "Space"는 두 가지를 가리킨다. 섞어 쓰지 않는다. "선언"도 두 말로 나눠 쓴다.
설치가 Space 를 **맡는다**는 것은 그 설치가 열 Space 가 §4.2 의 Space 선언(이름과 Profile, 또는 번호)으로 정해져 있다는 뜻이다. 운영자가 붙였든 `open_space` 가 붙였든 같다.
**설정 선언**은 운영자가 Add-on 설정 파일에 적은 설치 자체를 가리킨다. 설정 적용이 붙이고 갈아 끼우는 것은 설정 선언이 있는 설치뿐이다.

| 말 | 누가 가진 것 | 식별자 | 서버를 다시 시작하면 |
|---|---|---|---|
| ego Space | ego | 번호(`id`)와 이름 | ego 에 그대로 남는다 |
| 설치(와 그 연결) | masc runtime | 설치 `instance_id`, 연결 `clientId` | Keeper 가 연 것은 다시 뜬다고 기대하지 않는다 |

**같은 이름이 두 번 오면**

- 중복을 가르는 키는 Space 이름이다. ego 가 이미 있는 Space 를 이름으로 찾기 때문이다(E7, E10).
- `open_space` 는 runtime 의 Attach 와 Detach 가 잡는 잠금 안에서 "이 이름을 맡은 설치가 있는지 찾고, 없으면 붙인다"를 한 번에 한다.
  잠금은 worker 가 뜨기를 기다리기 전에 놓는다. 예약 표는 없다. 그래서 따로 풀 것도 없다.
  갈아 끼울 설치의 정리를 기다릴 때도 잠금을 놓는다. 정리가 끝나면 잠금을 다시 잡고 그 이름을 처음부터 다시 찾는다.
- 두 호출이 같은 이름으로 동시에 오면 둘째는 첫째가 붙인 설치를 찾아 같은 시작을 기다린다.
  둘 다 같은 `clientId` 를 받고, 둘째의 답에는 `alreadyOpen: true` 가 붙는다.
- 같은 이름을 다른 Profile 로 부르면 붙이기 전에 거절한다. `profileId` 없이 다시 열어도 Space 의 Profile 은 그대로다(E10).
- 번호로 맡은 설치(`agent_space_id`, `operator_space_id`)는 runtime 이 그 이름을 모른다.
  그 Space 를 이름으로 열면 연결 둘이 같은 Space 번호를 올린다. host 가 이를 보고 새로 붙인 설치를 뗀 뒤 거절한다.
  번호로 맡은 설치를 이 호출자가 읽지 못하면 그 연결이 목록에 없다. 그래서 host 는 연결 목록과 따로,
  새 연결의 Space 번호를 맡은 다른 설치가 있는지 runtime 에 묻는다. runtime 은 누가 읽는 설치인지 가리지 않고 답한다.
- 이름을 쥔 설치를 이 호출자가 읽지 못하면 거절한다. 이름이 쓰이고 있다는 것은 ego 의 Space 목록(§4.4)이 누구에게나 알려 주는 것과 같다.

**설치의 상태와 같은 이름의 호출이 하는 일**

같은 이름을 맡은 설치가 있을 때 `open_space` 가 무엇을 하는지는 runtime 이 본 그 설치의 상태 하나로 정한다. 상태는 아래 여섯이 전부다.

| 상태 | 뜻 | Keeper 가 연 설치 | 운영자가 붙인 설치 |
|---|---|---|---|
| 뜨는 중 | worker 가 시작에 아직 답하지 않았다 | 같은 시작을 기다린다 | 같은 시작을 기다린다 |
| 서빙 | worker 가 Space 를 열고 준비됐다고 답했다 | 그 Space 가 아직 있는지 worker 에 물은 뒤 연결을 `alreadyOpen: true` 로 답한다. 연결이 없으면 아래 「닫은 이름」 | 왼쪽과 같다 |
| 돌아오는 중 | 결과를 모르는 명령 뒤에 실패로 표시됐다. worker 는 살아 있고 다음 관찰이 걸려 있다 | 그 관찰이 끝나기를 기다린다. 갈아 끼우지 않는다 | 왼쪽과 같다 |
| 끝남 | 시작 실패, worker 종료, 실행 루프의 관찰 실패. 다시 서빙하지 않는다 | 떼고 새 설치로 연다 | 거절하고 어느 설치인지 답한다 |
| 떼는 중 | Detach 의 정리가 돌고 있다 | 정리가 끝나기를 기다린 뒤 이름을 다시 찾는다 | 거절한다 |
| 없음 | 떼어져서 목록에 없다 | 새로 붙인다 | 새로 붙인다 |

- "뜨는 중"과 "닫힘"은 같은 조건이 아니다. worker 는 Space 를 연 뒤에야 시작에 답한다.
  그래서 "서빙인데 연결 목록에 그 Space 가 없다"는 그 연결에서 더 일할 수 없다는 뜻이고(아래 「닫은 이름」), 아직 뜨는 설치는 "뜨는 중"으로만 보인다.
- masc 는 "닫힘"을 어디에도 적지 않는다. 판정 재료는 둘이다. runtime 메모리에 있는 설치 상태(worker 가 시작에 답했는가)와 그 worker 가 지금 올리는 연결 목록이다.
  host 는 그 브라우저에서 뜨는 중·돌아오는 중·떼는 중인 설치가 없어질 때까지 기다린 뒤에 연결 목록을 읽으므로, 뜨는 중인 설치가 "연결 없음"으로 읽히지 않는다.
- 판정과 떼기 시작은 Attach·Detach 잠금 안에서 한 번에 한다. host 는 "연결 없음"을 본 설치의 `instance_id` 를 runtime 에 넘기고,
  runtime 은 잠금 안에서 그 이름을 맡은 설치가 여전히 그 `instance_id` 일 때만 뗀다. 다른 호출이 이미 갈아 끼웠으면 새 설치를 받는다.
- 떼기 시작한 설치의 정리는 잠금을 놓고 기다린다. 끝나면 잠금을 다시 잡고 이 표를 처음부터 다시 적용한다.
  두 호출이 닫힌 이름을 같이 다시 열어도 한쪽만 붙이고, 다른 쪽은 그 설치의 시작을 같이 기다린다.

**닫은 이름을 다시 열면**

- 연결은 그 Space 에서 더 일할 수 없게 된 명령과 함께 끝난다. `finish_space` 의 답이 나가면 그 연결은 목록에 없다.
  이유는 셋이다. ego 에 Space 가 없다. Space 가 운영자 것이 됐다. `finish_space` 를 보냈는데 끝났는지 확인하지 못했다.
  worker 는 이유를 먼저 올리고 연결을 내린다. 언제 끝나고 무엇을 이유로 올리는지는 증명한 규칙(`proofs/browser_outcome`)이 정한다.
- 연결이 끝난 설치는 그대로 남는다. worker 가 Space 를 스스로 다시 만들지 않는다.
- 같은 이름으로 `open_space` 를 부르면 host 가 "이 이름을 맡아 서빙하는데 연결이 없는 설치"를 보고 runtime 에 한 번 갈아 달라고 한다.
  Keeper 가 연 설치는 떼고 새 설치로 연다. 운영자가 붙인 설치는 떼지 않고, 그 worker 가 다시 여는 길(`take_over`, lane=live)을 답한다.
- Space 가 실제로 닫혔을 때만 그렇다. Page 를 남기고 끝냈거나 Keeper 가 열지 않은 탭이 남으면 Space 는 닫히지 않고 운영자 것이 된다(E4).
  이름은 그 Space 가 계속 쥔다(E7). 그 이름은 다시 열리지 않고, Keeper 는 다른 이름을 고른다.
  이런 이름도 `open_space` 는 설치를 한 번 갈아 본다. 그 뒤에 운영자가 Space 를 닫았는지는 새로 뜨는 worker 가 ego 에 물어야 안다.
  열리지 않으면 떼어 낸 worker 가 올렸던 이유를 답에 함께 적는다.
- 끝났는지 확인하지 못한 이름을 다시 열면, 그 Space 가 아직 agent 것이면 그 Space 를 이어 열고, 없어졌으면 새로 만든다.
- clientId 없는 `take_over` 는 Space 를 쓸 수 없게 됐다고 올린 worker 가운데 운영자가 붙인 설치의 것 하나로만 간다.
  Keeper 가 연 Space 는 이름으로 다시 연다. 그래서 그 worker 는 이 길로 불리지 않고, 끝난 채 남은 것이 여럿 있어도 운영자의 Space 를 되찾는 길을 막지 않는다.
  운영자 쪽에서 올린 worker 가 없거나 둘 이상이면 고르지 않고 거절한다. 거절 문구는 나머지 두 길을 적는다.
  Keeper 가 연 Space 는 이름으로 `open_space`, 실행 중에 넘어간 Space 는 그 연결의 clientId 로 `take_over` 다.
- 불린 worker 는 올려 둔 이유로 정하지 않는다. ego 목록을 그때 다시 읽는다. 연결이 끝난 뒤에 운영자가 그 Space 를 닫거나 가져갔을 수 있어서다.
  운영자가 가진 Space 는 `operator_space_id` 로 선언했을 때만 되찾는다. 이름으로 선언했으면 운영자가 가진 동안 거절한다.
  아직 agent 것이면 그 Space 를 이어 열고, 선언한 이름이 목록에 없으면 새로 만든다. 선언한 번호가 목록에 없으면 거절한다. 그때는 선언을 바꿔야 한다.
  무엇을 되찾고 다시 여는지는 증명한 규칙(`proofs/browser_space`)이 정한다.
- 되찾았다고 답하는 것은 그 Space 를 이제 agent 가 가졌다고 ego 가 답했을 때뿐이다. claim 이 나갔을 수 있는데 그 답이 없으면 결과를 모른다고 답한다.
  그때는 올려 둔 이유가 틀렸을 수 있다. worker 는 이유를 내리고 ego 목록을 다시 읽는다. 되찾아졌으면 그 Space 를 열고, 아니면 이유를 새로 올린다.
  그 사이의 `take_over` 는 거절된다. 그래서 목록을 다시 보기 전에 같은 Space 를 두 번 claim 하지 않는다. 이 규칙도 증명했다(`proofs/browser_outcome`).
- 다시 여는 데 실패하면 worker 는 같은 이유를 다시 올리고 다음 `take_over` 를 기다린다. 설치는 실패로 표시되지 않는다.
  실패로 표시되면 다른 Keeper 의 ego 명령까지 모두 거절된다.

**연 뒤에 확인하는 것**

- 이미 있던 설치의 연결은 그 worker 에 `space_status` 를 한 번 물은 뒤에 준다. 오래 쓰지 않은 Space 는 ego 목록에서 없어지곤 하는데(U4), worker 는 물을 때만 그것을 안다.
  Space 가 없어졌거나 운영자 것이 됐으면 연결이 그때 끝나고, 같은 호출이 위의 「닫은 이름」대로 새로 연다.
  답을 기다리는 호출이 있는 연결에는 묻지 않는다. 그 Space 는 쓰이고 있다.
  물음은 읽기라서 읽기의 시한(18초) 안에 끝난다. 그 안에 ego 가 답하지 않으면 그 SDK 실행을 멈추고, 목록에 있는 연결을 그대로 준다.
  host 는 물음의 답으로 고르지 않고 연결 목록을 다시 읽는다. 묻고, 주고, 갈아 끼우는 순서는 증명한 규칙(`proofs/browser_opening`)이 정한다.
  규칙은 순서만 정한다. 물음 하나가 얼마나 걸리는지는 규칙이 아니라 위의 시한이 막는다.
- host 는 새 연결이 그 Space 의 하나뿐인 제어자인지 본 뒤에 답한다. ego 설치를 모두 읽을 수 있어야 한다.
  같은 브라우저에 뜨는 중·돌아오는 중·떼는 중인 설치가 있으면 끝나기를 기다린다. 다른 Keeper 가 같은 때에 다른 Space 를 여는 경우다. 다른 브라우저의 설치는 이 Space 를 제어할 수 없으므로 기다리지 않는다.
- 읽는 사이에 설치 목록이 바뀌어서 답하지 못했으면 다시 읽는다. 목록이 그대로인데 답하지 못하면 붙인 설치를 떼고 오류를 답한다.
- 이미 있던 설치가 Space 의 둘째 제어자로 드러나면, Keeper 가 연 설치일 때 뗀다.
- 답은 `take_over` 의 응답 시한(60초) 안에 한다. worker 의 시작에는 따로 시한이 없어서,
  시작에 답하지 않는 worker 가 하나 있으면 이 기다림이 끝나지 않는다. 시한이 지나면 기다림을 취소하고 실패로 답한다.
  취소된 호출이 붙인 설치는 뗀다.

**열지 못하면**

- worker 는 Space 를 연 뒤에야 준비됐다고 답한다. 운영자가 만든 Space 가 그 이름을 쥐고 있거나,
  그 이름의 Space 가 다른 Profile 에 있거나, 없는 Profile id 면 worker 가 끝난다. claim 하지 않는다.
- 그러면 붙인 설치를 떼고 나서 오류를 답한다. 그 시작을 같이 기다리던 호출도 오류를 받는다.
- 뜬 뒤에 worker 가 끝난 설치도 그때 뗀다. Keeper 가 연 설치는 설정 선언이 없어서 설정 적용이 바꿔 주지 않는다.
  끝난 채 남으면 "누가 제어하는지 모르는 ego 설치"로 세어져서 다른 설치의 ego 명령까지 거절된다.
- 결과를 모르는 명령은 설치를 실패로 표시하고 관찰을 한 번 부른다. 그 관찰이 성공하면 설치는 돌아온다. 이 사이에는 떼지 않고, 같은 이름의 호출도 그 관찰을 기다린다.
  그 관찰까지 실패하면 설치는 누가 다시 관찰을 부를 때까지 실패로 머문다. Keeper 가 연 설치는 부를 사람이 없으니 끝난 것으로 보고 뗀다.
- 호출이 worker 를 기다리거나 연결을 확인하다 취소되면 그 호출이 붙인 설치를 뗀다.
- 운영자가 붙인 ego 설치가 실패한 채 머물러 있으면 새 Space 를 열지 않는다. 그동안은 어떤 ego 명령도 받지 않기 때문이다.
  거절 문구가 어느 설치인지 적는다.
- Keeper 가 연 설치가 끝난 채 아직 붙어 있으면, 이름이 달라도 worker 를 띄우기 전에 먼저 뗀다.
  정리를 확인하지 못하면 그렇다고 답하고 아무것도 시작하지 않는다. 다음 호출이 다시 떼어 본다. 운영자가 뗄 수도 있다.
- 설치가 왜 실패했는지, 왜 붙이거나 떼지 못했는지는 host 의 경로와 worker 오류가 들어 있어서 서버 로그에만 적는다.
  Keeper 가 받는 문구에는 그런 일이 있었다는 것과 로그에서 찾을 설치 `instance_id` 만 있다.
- 실패 응답은 셋으로 가른다. 요청 거절과 "붙이지 못함"은 아무것도 시작하지 않았다.
  "시작했지만 쓰지 못함"은 ego 에 Space 가 생겼을 수 있어서 결과를 모른다고 답한다.

**서버를 다시 시작하면**

- Keeper 는 같은 이름으로 `open_space` 를 다시 부른다. 설치가 떠 있으면 그 연결을, 없으면 ego 에 남은 Space 를 이어 연 새 연결을 받는다.
  `clientId` 는 바뀔 수 있다.

### 4.4 Keeper 가 판단할 재료

- Keeper 가 ego 의 Profile 목록과 Space 목록을 읽는 요청을 하나 더한다. BrowserAct `list_spaces` 다.
  ego 연결의 `clientId` 로 묻고, 그 연결의 worker 가 읽는다. `space_status` 와 같은 길이라서 host 와 worker 사이에 새 명령을 두지 않는다.
  Profile 은 `id` 와 이름, Space 는 `id`, 이름, `profileId`, `ownership` 이다. 연결되지 않은 Space 도 보인다.
  Keeper 는 운영자가 붙인 Space 이름과 그 Profile 을 보고 어느 Profile 에 열지 판단한다.
- 이 목록을 연결 목록(`BrowserTabs` 의 `mode=connections`)에 싣지 않는다. 연결 목록은 worker 가 기억한 상태를 읽고 ego 를 부르지 않는다.
  Profile 과 Space 목록은 ego SDK 를 불러야 나오고, worker 마다 같은 답을 낸다. 그래서 물을 때 worker 하나가 한 번 읽는다.
  어느 worker 인지는 Keeper 가 `clientId` 로 고른다. ego 연결이 하나도 없으면 읽지 못한다.
  운영자가 Space 를 쥐고 있어도 읽힌다. 읽기만 하고 Space 를 건드리지 않는다(`space_status` 와 같다).
- Profile 은 `id`, 이름, `isDefault` 를 싣는다. Space 행에는 `profileName` 도 싣는다. 운영자가 부르는 이름이 Profile 인지 Space 인지 Keeper 가 두 목록에서 가려야 하기 때문이다.
  ego 가 Space 행에 같이 주는 탭 제목은 싣지 않는다.
- Space 가 사용자에게 넘어가 있을 때의 거절 문구는 Keeper 가 혼자 할 수 있는 길을 말한다. 자기 Space 를 열어 계속한다.
  실행 중에 넘어간 Space(`agentDelegatedToUser`)는 그 연결의 clientId 로 `take_over` 해서 되찾는다.
  누가 넘겼는지는 거절 답에 없다. 자기 `hand_off` 나 자기 단계의 권한 창으로 넘어간 것일 때 되찾고, 아니면 자기 Space 에서 계속한다.
  문구는 사람이 그 Space 를 쓰고 있다고 말하지 않는다. ego 는 사람 없이도 Space 를 넘긴다(실측 기록(`browser-ego-spaces-measurements.md`, 커밋 `ee008aca0f3`) U3).
- `skills/browser-lanes` 와 `addons/browser/ego/skills/browser-ego` 에 같은 내용을 적는다.
- 코드는 문자열을 비교해 Space 를 고르지 않는다. 고르는 것은 Keeper 다.

### 4.5 Why 이 설계

| 선택 | 얻는 것 | 치르는 것 |
|---|---|---|
| Space 하나에 worker 하나 | owner 와 supervisor(957줄)를 다시 쓰지 않는다. Space 끼리 프로세스, 파일, 실패가 이미 나뉘어 있다(E6) | Space 마다 worker 프로세스가 하나 더 뜬다(53.8MB, U2). 설치 목록에 행이 Space 수만큼 생긴다 |
| worker 하나에 Space 여럿(버림) | 프로세스가 Space 당 하나 적다 | owner 의 연결, 복구, claim 상태를 모두 Space 별로 다시 쓴다. PR 이 넷 더 든다 |
| Keeper 가 Profile 을 고른다 | 운영자가 Space 마다 선언하지 않아도 된다 | Keeper 가 운영자의 모든 Profile 로그인에 닿는다 |
| `claim` 과 `profile` 둘 다 | `claim` 은 열린 탭까지 쓰고, `profile` 은 운영자 Space 를 건드리지 않고 로그인만 쓴다(E2, E5) | 타입에 변형이 둘이다. `claim` 한 Space 의 탭은 라벨이 없어서 `adopt` 가 필요하다 |
| Space 목록을 masc 가 저장하지 않는다 | ego 와 이중 SSOT 가 없다 | 서버를 다시 시작하면 Keeper 가 연 Space 를 다시 열어야 할 수 있다(§7) |

## 5. 하지 않는 것

- worker 하나가 Space 여럿을 맡는 구조. 얻는 것이 Space 당 프로세스 하나다.
- Profile 허용 목록과 `on_demand` 선언. 필요해지면 더한다.
- Space 의 `purpose` 필드. Space 이름과 Profile 이 그 역할을 한다. 모자라면 더한다.
- Keeper 가 브라우저를 쓰지 않는데 Space 를 만드는 일. 어디인지 대지 않고 부른 호출은 자기 Space 로 간다(RFC-a-keeper-keeps-its-browser-space).
- claim 없이 user 소유 Space 를 여는 길. SDK 에 없다.
- Space 개수 상한. ego 자체 한계를 경계로 본다.
- Keeper 마다 Space 소유를 가르는 기록과 거절. 이름은 공유한다(§4.3). Keeper 끼리 서로의 Space 를 닫는 일이 실제로 생기면 그때 더한다.
- 문자열 비교로 Space 를 고르는 코드.
- 옛 `space` 값(문자열이나 숫자)을 읽는 reader 나 converter.

## 6. 구현 순서

native stack 으로 올린다. PR 하나는 출력 20k token 이하다.

| PR | 내용 |
|---|---|
| 0 | 이 RFC 와 실측 기록(E1~E11, U1~U2) |
| 1 | 선언 타입, 설정, CLI, peer 의 열기 규칙. `default_space` 삭제 |
| 2 | `open_space`, 운영자가 쥔 Space 의 거절 문구, 스킬 문서 |
| 3 | Profile 과 Space 목록 읽기(`list_spaces`) |
| 4 | 못 연 운영자 Space 가 여럿일 때 `take_over` 가 되찾을 Space 를 번호로 받는다. `operator_space_id` 선언이 둘 이상일 때만 생기는 일이라, 그런 구성이 생기면 한다 |

운영 `runtime.toml` 의 `space = "..."` 는 새 빌드가 거절한다. PR 1 이 병합되면 운영자가 백업한 뒤 `[browser.live.ego.space]` 표로 바꾼다.

PR 1 을 설치한 뒤 실제 ego 로 worker 둘 이상을 동시에 돌려 본다. 결과를 실측 기록에 더한다.

## 7. 열린 질문

- 설정 선언 없이 붙인 설치가 서버를 다시 시작한 뒤 다시 뜨는지 읽지 않았다. 어느 쪽이든 Keeper 는 같은 이름으로 다시 연다(§4.3).
- Keeper 가 연 worker 가 뜨는 동안에는 다른 설치의 ego 명령도 잠깐 거절된다. "뜨는 중인 ego 설치가 있으면 누가 제어하는지 모른다"는 기존 규칙이다.
  실제로 얼마나 걸리는지 PR 2 를 설치한 뒤 잰다. worker 여럿이 같이 뜰 때 거절이 얼마나 이어지는지도 같이 잰다.
- worker 가 Space 를 열지 못한 이유는 서버 로그에만 남는다. Keeper 가 받는 문구는 열리지 않는 세 경우와 로그에서 찾을 설치를 적는다.
- 없는 Profile id 로 열 때 ego 에 Space 가 남는지 재지 않았다.
- 닫은 Space 의 worker 는 같은 이름을 다시 열거나 운영자가 뗄 때까지 연결 없이 떠 있다. 닫을 때 바로 뗄지는 worker 가 얼마나 쌓이는지 보고 정한다.
- ego 가 worker 몇 개까지 버티는지 모른다. `nodejs` 프로세스 셋까지 돌려 봤다(E6).
- Keeper 가 `open_space` 로 운영자 Space 를 claim 하게 할지. 지금은 운영자가 `operator_space_id` 로 선언한 Space 만 claim 한다.
  같은 Profile 에 Space 를 하나 더 열면 로그인은 이미 쓴다(E5). claim 은 운영자가 쓰던 탭의 소유를 가져온다.
- Keeper 가 닫지 않은 Space 가 ego 에 쌓인다. 얼마나 쌓이는지 운영해 보고 판단한다.
- 이름이 빈 Space(운영자가 Profile 창을 열면 생긴다)는 이름을 붙이기 전에는 쓰지 못한다.
- Profile 단위 쿠키 공유는 같은 사이트에 다른 계정으로 로그인한 두 Space 를 같은 Profile 에 두면 서로 덮어쓴다는 뜻이다.
