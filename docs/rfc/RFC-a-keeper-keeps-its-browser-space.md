---
rfc: "a-keeper-keeps-its-browser-space"
title: "A Keeper's browser calls go to its own Space, and a Space keeps its numbers"
status: Draft
created: 2026-12-31
author: vincent + claude
related: ["browser-ego-spaces", "browser-of-mascs-own", "browser-live-ego"]
---

# RFC — Keeper 의 브라우저 호출은 자기 Space 로 가고, Space 의 번호는 바뀌지 않는다

기준 커밋은 `4947c0313cd` 다.

## 1. 문제

Keeper 가 브라우저를 쓰려면 먼저 번호(`clientId`)를 알아내야 한다. 알아낸 번호는 오래가지 않는다.

1. **번호가 없으면 거절된다.** 연결이 둘 이상이면 masc 는 고르지 않고 `ambiguous_browsers` 로 답한다(`lib/browser_selection.ml`). Keeper 마다 Space 를 여는 지금은 거의 늘 둘 이상이다.
2. **번호가 있어도 거절된다.** worker 는 Space 에 붙을 때마다 새 UUID 를 만든다(`lib/browser_addon_live_ego.ml`). 서버를 다시 켜거나 Space 를 다시 열면 Keeper 가 가진 번호는 `selected_client_disconnected` 가 된다. 이 답은 다음에 할 일도 말하지 않는다.

Keeper 는 거절될 때마다 연결 목록을 읽고, 탭 목록을 읽고, 같은 일을 다시 부른다.

운영 기록을 보면 브라우저를 쓴 턴은 거의 모두 브라우저를 찾는 호출로 시작했다. 거절된 번호는 대부분 **Space 가 그대로 있는데** 번호만 바뀐 것이었고, 몇은 같은 이름으로 새로 만든 Space 였다. Keeper 가 연 Space 의 이름은 거의 모두 자기 이름으로 시작했다.

## 2. 무엇이 얼마나 가나

| 무엇 | 누가 가지나 | masc 가 다시 켜지면 | 브라우저가 다시 켜지면 |
|---|---|---|---|
| Space 의 번호와 이름 | 브라우저 | 그대로 | 그대로. 닫고 새로 만들면 번호가 바뀐다 |
| 페이지의 이름표(`p1`, `p2`) | 브라우저 SDK 가 Space 마다 적어 둔다 | 그대로. 닫은 이름표는 다시 쓰지 않는다 | ego lite 는 `p1` 부터 다시 센다. masc 브라우저는 그대로다 |
| `clientId` | masc worker | 새로 만든다 | 새로 만든다 |
| `tabId` | masc worker 가 본 순서대로 1, 2, 3 | 새로 센다 | 새로 센다 |

SDK 는 이름표를 「브라우저가 켜진 때」마다 따로 적는다. 그 값은 SDK 가 도는 프로세스의 부모 번호다([`runtimeInstanceId`](https://github.com/citrolabs/ego-lite/blob/98d33c9de9d3a3d5dcfe1fe9cea64c8cf0feb29f/package/ego-browser/src/page-ledger.ts#L110)). masc 의 스크립트도 같은 프로세스에서 돌아서 그대로 읽는다.

아래 두 줄은 위 두 줄과 이 값에서 계산할 수 있다. 저장할 것은 없다.

## 3. 설계

### 3.1 대지 않으면 자기 Space 다

Keeper 가 `clientId` 없이 부르면 자기 이름의 Space 로 간다. 없으면 연다.

| 부른 사람 | `clientId` | 가는 곳 |
|---|---|---|
| Keeper | 있음 | 그 Space. 다른 곳으로 가지 않는다 |
| Keeper | 없음, `BrowserTabs {}` 이고 Task 의 Goal 에 묶인 Space 가 있음 | 묶인 Space(지금과 같다) |
| Keeper | 없음 | 자기 이름의 Space |
| Keeper 가 아닌 호출 | 없음 | 지금의 고르기 규칙 |

- `tabId` 를 대는 호출은 지금처럼 `clientId` 도 댄다. `tabId` 만 받으면 닫고 새로 만든 Space 에서 옛 번호가 다른 페이지를 가리킨다.
- 여는 길은 `open_space` 하나다. 브라우저는 지금 순서대로 고른다(ego lite 먼저). Profile 은 운영자가 선언한 것이고, 둘 이상이면 지금처럼 어느 것인지 묻는다.
- 같은 Profile 이면 로그인은 다른 Space 와 같다. 자기 Space 로 바뀌어도 로그인은 그대로다.
- 답에는 지금처럼 `clientId` 가 붙는다. 그래서 첫 호출이 바로 `open_tab` 이어도 된다.
- 다른 계정이 필요하거나 여러 일을 동시에 하면 Keeper 가 이름을 정해 더 연다. 이 길은 그대로다.

### 3.2 번호를 Space 에서 계산한다

- `clientId` 는 네 가지로 만든 UUID(version 5)다. 브라우저 종류, 브라우저가 켜진 때, Space 번호, Space 이름.
- 그래서 masc 를 다시 켜도 `clientId` 는 같다. Space 를 새로 만들거나 ego lite 가 다시 켜지면 달라진다. 이름표가 새로 매겨지는 때와 `clientId` 가 바뀌는 때가 같아서, 옛 번호 둘이 다른 페이지를 가리키지 않는다.
- masc 브라우저는 다시 켜져도 이름표를 지킨다. 켜진 때 대신 늘 같은 값을 쓴다.
- `tabId` 는 이름표의 숫자다(`p3` 은 3). Space 가 관리하지 않는 탭(사람이 연 탭)에는 이름표가 없다. 지금처럼 한 연결 안에서만 쓰는 번호를 주고, 이름표와 겹치지 않는 범위에서 센다.
- `adopt_tab` 의 `pageLabel` 을 없앤다. 이름표를 마음대로 지으면 숫자가 없다. 쓰는 곳도 없다.
- `clientId` 는 비밀이 아니다. 지금도 연결 목록이 모두에게 알려 준다.
- 끝난 `clientId` 를 다시 받지 않는 목록(`retired_clients`)은 없앤다. 그 목록은 번호가 매번 새것이라는 전제로 있다. `take_over` 는 같은 worker 가 같은 Space 에 다시 붙는 일이라, 목록이 남으면 막힌다. 늦게 온 답은 요청 번호로 거른다.

### 3.3 연결이 없으면 다시 열고 한 번 보낸다

호출이 `clientId` 를 댔는데 그 연결이 없으면, 거절하기 전에 host 가 한 번 다시 연다.

1. 그 브라우저의 Space 목록을 읽는다(`list_spaces` 와 같은 읽기).
2. 계산한 `clientId` 가 같은 Space 를 찾는다.
3. 있으면 그 이름과 Profile 로 `open_space` 를 하고, 호출을 보낸다.
4. 없으면 거절한다. 답은 「그 Space 는 닫혔다. `clientId` 를 빼면 자기 Space 에서 일한다」다.

- 다시 여는 동안 명령은 나가지 않았다. 그래서 누르기나 입력도 두 번 되지 않는다.
- 명령을 보낸 뒤에 끊긴 경우는 바꾸지 않는다. 지금처럼 「결과를 모른다」고 답한다.
- 사람에게 넘어간 Space 는 다시 열지 않는다. 지금의 거절과 안내를 그대로 쓴다.
- 읽어 볼 연결이 그 브라우저에 하나도 없으면 다시 열지 못한다. 그때는 지금처럼 거절한다.

### 3.4 무엇이 사라지나

- Keeper 에게는 `ambiguous_browsers` 가 나오지 않는다.
- `selected_client_disconnected` 는 Space 가 정말 닫혔거나 브라우저가 다시 켜졌을 때만 남는다.
- 일을 시작할 때마다 연결 목록을 읽을 이유가 없어진다. 도구 설명과 스킬에서 그 순서를 뺀다.

## 4. 앞선 결정과의 관계

2026-12-07 에 운영자는 「Keeper 가 알아서 고른다」고 정했다. RFC-browser-ego-spaces 5절은 「자동으로 Keeper 마다 Space 를 만드는 코드」를 하지 않을 일로 적었다.

이 RFC 는 뒤의 것을 바꾼다. Keeper 가 고르는 것은 그대로다. **고르지 않았을 때** 거절하던 자리에 기본값을 둔다. Keeper 들이 이미 스스로 하던 일이다.

Keeper 와 Space 의 짝은 저장하지 않는다. 이름에서 계산한다. 다른 Keeper 의 Space 를 막지도 않는다.

## 5. 고르지 않은 방법

| 방법 | 좋은 점 | 고르지 않은 이유 |
|---|---|---|
| 거절에 새 번호를 적어 준다 | 가장 작다 | 거절은 그대로 나온다. 부를 때마다 한 번 더 부른다 |
| Space 와 탭을 글 하나로 부른다(`이름/177/p3`) | 번호가 둘에서 하나로 준다. 읽기도 쉽다 | 브라우저 도구 전부와 대시보드의 모양이 바뀐다. 얻는 것은 이 설계와 거의 같다 |
| `clientId` 를 Space 이름만으로 만든다 | 닫고 새로 만들어도 번호가 같다 | 옛 `tabId` 가 새 Space 의 다른 페이지를 가리킨다 |
| Keeper 와 Space 의 짝을 저장한다 | 이름을 바꿔도 따라간다 | 브라우저가 가진 사실을 두 번 적는다. 어긋나면 고칠 일이 생긴다 |

## 6. 치르는 것

- 브라우저를 쓰는 Keeper 마다 worker 가 하나씩 뜬다. 하나에 45~55MB 다.
- 자기 Space 가 아직 없으면 첫 호출이 Space 를 여는 만큼 늦다. 대개 1초 안쪽이다.
- 한 Keeper 의 채팅과 예약 작업이 같은 Space 를 쓴다. 한 Space 는 명령을 하나씩 받으므로 긴 작업이 있으면 기다린다. 기다리기 싫으면 이름을 정해 하나 더 연다.
- 자기 이름의 Space 가 사람 것이 되면(페이지를 남기고 끝낸 경우) 그 이름은 사람이 닫을 때까지 열리지 않는다. masc 가 다른 이름을 지어내지는 않는다. 거절이 다른 이름으로 열라고 알려 준다.
- ego lite 가 다시 켜지면 그 전의 번호는 모두 거절된다. 페이지 이름표가 정말 바뀌어서 막을 수 없다. `clientId` 를 빼고 다시 부르면 된다.
- 켜진 때를 프로세스 번호로 안다. 운영체제가 같은 번호를 다시 주면 두 때를 구별하지 못한다. SDK 의 이름표 기록도 같은 값을 써서 같은 한계를 가진다.

## 7. 순서

| PR | 내용 | 확인 |
|---|---|---|
| 1 | 대지 않으면 자기 Space 다. 도구 설명과 스킬 | 연결이 셋인 상태에서 두 Keeper 가 번호 없이 불러 서로 다른 Space 에서 일한다 |
| 2 | `clientId` 와 `tabId` 를 계산한다. `retired_clients` 와 `pageLabel` 을 없앤다 | worker 를 끝내고 다시 띄워도 같은 두 번호로 같은 페이지를 읽는다. 새로 만든 Space 와 다시 켜진 ego lite 는 옛 번호를 거절한다 |
| 3 | 연결이 없으면 다시 열고 한 번 보낸다 | 서버를 다시 켠 것과 같은 상태에서 누르기를 부르면 한 번만 눌린다. 닫힌 Space 와 사람 것이 된 Space 는 거절한다 |

PR 1 만으로 브라우저를 고르라는 거절이 없어진다. PR 2 와 3 은 masc 를 다시 켠 뒤에도 하던 일을 잇는다.

- 어디로 보내고 언제 다시 여는지는 순수한 규칙 하나로 두고 증명한다(`proofs/browser_opening`). 증명할 것은 둘이다. 이름을 댄 호출은 다른 Space 로 가지 않는다. 한 호출은 많아야 한 번 다시 연다.
- PR 1 과 2 는 도구 설명을 바꾼다. 업그레이드 전에 Codex·ACP Keeper 의 대기 중인 승인을 처리해야 한다.
- 설치한 뒤 하루치 기록으로 거절 두 가지와, 연결을 찾느라 쓴 호출이 줄었는지 센다.

## 8. 하지 않는 것

- 쉬는 Space 를 알아서 닫는 일. 얼마나 쌓이는지 먼저 본다.
- Space 개수 제한.
- Keeper 마다 로그인을 나누는 일. RFC-browser-of-mascs-own 의 다음 단계다.
- 자체 브라우저를 먼저 고르게 순서를 바꾸는 일. 따로 정한다.

## 9. 열린 질문

- ego lite 를 다시 켜면 Space 번호가 남고 이름표가 새로 매겨진다는 것은 공개 SDK 의 소스와 SDK 가 남긴 파일 이름으로 판단했다. 직접 껐다 켜 보지는 않았다. PR 2 에서 확인한다.
- Goal 에 Space 를 묶는 기능(`bind_goal`)을 남길지. 자기 Space 가 기본이 되면 하는 일이 겹친다. 쓰는 곳이 없으면 PR 1 에서 지운다.
