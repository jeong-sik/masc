# ego Space 여러 개 — 실측 기록

[RFC-browser-ego-spaces](RFC-browser-ego-spaces.md)가 기대는 사실을 모은다.
각 항목에 측정 날짜와 ego 버전을 적는다. 측정하지 않은 항목은 `미실측`이다.
Space 이름, Profile 이름, 탭 제목은 개인 정보라서 적지 않는다. 필드 모양과 ID만 적는다.

## 읽기 전용 실측 (2026-12-07, ego-browser 0.6.4.31, Chromium 158.0.8127.89)

### R1. `listTaskSpaces()` 행과 `profiles()`

행의 키는 아홉 개다.

| 키 | 값 |
|---|---|
| `id` | 정수 |
| `name`, `taskId` | 문자열. 이 측정에서는 둘이 같았다 |
| `ownership` | `user` 또는 `agent` |
| `createdBy` | `user` 또는 `agent` |
| `profileId` | `profiles()` 의 `id` (예: `Default`, `Profile 1`) |
| `profileName` | 사람이 읽는 Profile 이름 |
| `pinned` | 불리언 |
| `recentTabTitles` | 문자열 배열 |

`profiles()` 의 행은 `{id, isDefault, name}` 이다. 이 장비에는 Profile 이 셋 있었고 `isDefault` 는 하나뿐이었다.

관찰한 Space 다섯 개:

| id | ownership | createdBy | profileId |
|---|---|---|---|
| 0 | user | user | `Default` |
| 6 | user | user | `Profile 1` |
| 7 | user | user | `Profile 2` |
| 9 | agent | agent | `Default` |
| 13 | agent | agent | `Default` |

- masc 가 `taskSpace(name)` 으로 만든 Space(9)의 `profileId` 는 그 시점의 기본 Profile 이었다. masc 는 `profileId` 를 넘긴 적이 없다.
- 행에 `profileId` 가 있으므로, Space 를 연 뒤 선언한 Profile 과 같은지 masc 가 확인할 수 있다.

### R2. SDK 도움말 (`help(...)`) 원문

```
taskSpace(nameOrId, { profileId? })
  Reuse or create an Agent-owned task space; a name held by a user-owned space
  fails with EGO_TASK_SPACE_NAME_IN_USE. A new space starts with managed Page p1,
  and profileId applies only when creating it. Options: profileId: Browser
  profile id returned by profiles(); new spaces only.

claimTaskSpace(spaceId)
  Claim a user-owned or inactive space after user approval and return TaskSpace.

takeOverTaskSpace(spaceId)
  Resume an Agent-owned space after user approval and return TaskSpace.

listTaskSpaces()
  List Agent-owned and user-owned spaces available to reuse or claim.
```

- `taskSpace` 는 이름이나 숫자 ID 를 받는다.
- `profileId` 는 새 Space 에만 적용된다.
- "after user approval" 이 SDK 가 확인하는 조건인지는 아래 E2, E3 이 답한다.

### R3. 기본 Profile 은 바뀐다 (2026-12-07)

운영자가 Profile 을 둘 새로 만든 뒤 `profiles()` 를 다시 읽으니 `isDefault: true` 가 기존 `Default` Profile 에서 새 Profile 로 옮겨져 있었다.
`Default` 의 `id` 와 `name` 은 그대로였다. 기본 Profile 은 `id` 의 이름이 아니라 운영자가 정하는 상태다.

## 상태를 바꾸는 실측 (2026-12-07, 0.6.4.31)

운영자가 Profile 둘(`Profile 3`, `Profile 4`)을 새로 만들었다. Profile 마다 이름 없는 user 소유 Space 가 하나씩 생겼다(id 15, 16).
실험 스크립트는 15, 16 과 `probe-x-` 로 시작하는 이름의 Space 에만 바꾸는 호출을 하도록 가드를 두었다.
운영자가 쓰는 Space 와 `Default` Profile 의 Space 는 건드리지 않았다.

| 항목 | 호출 | 관찰 |
|---|---|---|
| E1 | user 소유 15 에 `taskSpace(15)` | 오류가 아니라 SDK 가 `nodejs` 프로세스를 끝내고 안내문을 출력했다. 종료 코드 0, 답 JSON 없음, 오류 코드 없음. 안내문은 "task 가 끝났다. 사용자가 이어서 하자고 한 뒤에 `claimTaskSpace` 로 되찾으라"는 내용이다 |
| E2 | `claimTaskSpace(15)` | 10ms 만에 돌아왔다. 승인 대기나 대화상자가 없었다. `ownership` 이 `user` 에서 `agent` 로 바뀌었고 `createdBy` 는 `user` 로 남았다. 원래 탭 1개가 그대로 있고 라벨이 없다(`openedBy: "unknown"`) |
| E3 | claim 뒤 `taskSpace(15)`, `newPage()`, `goto`, `evaluate`, `handOff()`, `takeOverTaskSpace(15)` | `taskSpace(15)` 가 열리고 `ownership` 이 `agent` 였다. `newPage()` 의 라벨은 `p1`, `goto` 와 `evaluate` 가 됐다. `handOff()` 뒤 같은 프로세스의 다음 호출에서 SDK 가 프로세스를 끝냈다(안내문 출력). 새 프로세스의 `takeOverTaskSpace(15)` 는 9ms 만에 돌아왔고 승인 대기가 없었다. 탭 둘(라벨 없는 원래 탭, `p1`)이 모두 남았다 |
| E4 | 15 에 `finish({keep: "all"})`. 16 을 claim 한 뒤 `finish({keep: []})` | `keep: "all"`: `closedSpace: false`, `keptManagedLabels: ["p1"]`, `preservedUnmanagedCount: 1`, `ownership` 은 `user` 로 돌아갔다. `keep: []`: SDK 가 "user 나 unknown 출처의 탭 1개가 남아서 Space 를 닫지 않았고 Space 는 사용자 소유가 됐다"고 출력했다. `closedSpace: false`, `preservedUnmanagedCount: 1` |
| E5 | `Profile 3` 에 새로 만든 agent Space 와 `Profile 4` 에 새로 만든 agent Space 에서 `example.com` 의 `document.cookie` 읽기 | claim 한 15 가 `Profile 3` 에서 쓴 쿠키를 `Profile 3` 의 새 Space 가 읽었다. `Profile 4` 의 새 Space 는 빈 쿠키였다. 쿠키는 Space 가 아니라 Profile 단위로 공유된다 |
| E6 | Space 셋에 `nodejs` 프로세스 셋을 동시에 띄움. 그중 하나는 JS 대화상자를 열어 둠. 별도 프로세스가 user 소유 16 에 `takeOverTaskSpace(16)` | 대화상자가 열린 Space 의 프로세스도 14초 동안 살아 있었고, 다른 두 프로세스의 `evaluate` 는 계속 됐다. `takeOverTaskSpace(16)` 을 부른 프로세스만 SDK 안내문과 함께 끝났고 나머지 셋은 정상 종료했다 |
| E7 | agent Space 를 `finish({keep: ["p1"]})` 한 뒤 같은 이름으로 `taskSpace(name)`. 그 id 에 `claimTaskSpace` | 끝낸 Space 는 이름이 남은 user 소유가 됐다. `taskSpace(name)` 은 `EGO_TASK_SPACE_NAME_IN_USE` 를 던졌고 오류 객체의 `code` 필드에 들어 있었다. 프로세스는 살아 있었다. 메시지는 "사용자에게 물어보고, 동의하면 `claimTaskSpace(id)` 를 부르고, 아니면 다른 이름을 쓰라"는 내용이다. 이어서 claim 하면 탭은 `openedBy: "agent"` 인데 라벨이 없다 |
| E8 | 프로필 없이 `taskSpace(name)` 으로 새 Space 만들기 | 그 시점의 `isDefault` Profile(R3 의 새 Profile)에 만들어졌다 |
| E9 | claim 한 15 에서 `openedBy: "unknown"` 인 탭을 `task.adopt(tab.page, {as: "adopted1"})` 한 뒤 `finish({keep: []})` | `adopt` 뒤에도 그 탭의 `openedBy` 는 `unknown` 이었다. `finish({keep: []})` 는 `adopted1` 을 닫지 않고 남겼다(`keptManagedLabels: ["adopted1"]`, `closedManagedLabels: []`). `finish` 전 `tabs()` 는 둘(`adopted1` 과 `openedBy: "agent"` 인 라벨 없는 탭)이었고, `finish` 뒤 `listTaskSpaces()` 행의 `recentTabTitles` 는 하나다. 다른 도구로 잰 값이라 agent 탭이 닫혔다는 것은 추정이다. Space 는 사용자 소유로 돌아갔다 |
| E10 | 기본 Profile 이 아닌 `Profile 3` 에 `taskSpace("probe-x-e10", {profileId: "Profile 3"})` 로 Space 를 만들었다. 새 프로세스에서 같은 호출을 다시 했다. 또 새 프로세스에서 `taskSpace("probe-x-e10")` 를 부르고 `finish({keep: []})` 했다 | 같은 `profileId` 로 다시 부르면 오류를 던졌다: `taskSpace profileId only applies when creating a new task space; "probe-x-e10" already exists`. `profileId` 를 무시하고 여는 것이 아니다. 오류에 `code` 는 없고 프로세스는 살아 있었다. `profileId` 없이 이름만으로 부르면 같은 id 의 Space 가 열렸고 목록의 `profileId` 는 `Profile 3` 그대로였다. `finish({keep: []})` 는 `closedSpace: true` 였고, 그 뒤 `listTaskSpaces()` 에 그 이름의 행이 없었다. 같은 오류를 masc 의 ego worker 가 시작하면서 낸 호출에서 먼저 봤다(2026-12-07, 0.6.4.31) |
| E11 | `Profile 3` 에 `probe-x-e11` 을 만들고 `finish({keep: []})` 로 닫았다(id 35, 목록에서 빠짐). 새 프로세스에서 `taskSpace(35)`. 또 새 프로세스에서 `taskSpace("probe-x-e11")`. 이때 `isDefault` Profile 은 `Profile 4` | 번호로 부르면 오류를 던졌다: `task space not found: 35`. Space 는 생기지 않았고(목록 행 수 그대로) 프로세스는 살아 있었다. 이름만으로 부르면 새 Space 가 생겼다. id 는 36 이고 `profileId` 는 원래의 `Profile 3` 이 아니라 그 시점의 기본 Profile 인 `Profile 4` 였다. 그 Space 도 `finish({keep: []})` 로 닫았다(2026-12-08, 0.6.4.31) |

관찰에서 읽은 것:

- `claimTaskSpace`, `takeOverTaskSpace`, `handOff` 는 SDK 가 승인 대화상자로 막지 않는다. "after user approval" 은 호출하는 쪽이 지킬 약속이다.
- user 소유 Space 에 `taskSpace(id)` 나 `takeOverTaskSpace(id)` 를 부르면 그 `nodejs` 프로세스가 끝난다. 이름으로 부르면 `EGO_TASK_SPACE_NAME_IN_USE` 오류로 끝나고 프로세스는 산다. masc 는 user 소유 Space 를 `taskSpace(id)` 로 열기 전에 `listTaskSpaces()` 로 `ownership` 을 읽어야 한다.
- 이름과 Profile 로 여는 Space 는 `listTaskSpaces()` 에서 그 이름을 먼저 찾아야 한다. 있으면 `profileId` 없이 열고, 없을 때만 `profileId` 를 준다(E10). 이 문서를 처음 쓸 때는 "이미 있는 Space 는 `profileId` 를 무시한다"고 재지 않고 가정했다.
- 목록에 있는 Space 는 이름이 아니라 목록의 번호로 열어야 한다. 목록을 읽은 뒤 그 Space 가 닫히면, 이름만으로 부른 호출은 기본 Profile 에 같은 이름의 Space 를 만들고 번호로 부른 호출은 아무것도 만들지 않는다(E11).
- claim 한 Space 의 원래 탭과 operator 가 연 탭은 `finish` 가 닫지 않는다. `adopt` 해도 출처가 `unknown` 으로 남아서 마찬가지다(E9). 닫는 대상은 `openedBy: "agent"` 인 탭으로 보이지만 그 탭이 닫힌 것은 추정이다(E9).
- `probe-x-` 이름으로 만든 시험 Space 는 모두 `finish({keep: []})` 로 닫았다(`closedSpace: true`). E10 의 `probe-x-e10` 과 E11 의 `probe-x-e11` 둘도 닫았다. 15, 16 은 user 소유 빈 Space 로 남아 있다.
- 15, 16 은 이름이 비어 있다. masc 의 `Browser_lane.ego_space_of_json` 은 빈 이름을 거절한다(`String.trim name <> ""`).

이미 측정된 관련 사실(원문은 [RFC-browser-live-ego](RFC-browser-live-ego.md)):

- 2026-10-22, 0.6.0.16: Space 들은 같은 Profile 의 쿠키를 공유했다(RFC §2 "로그인").
- 2026-11-02, 0.6.2.5: task 가 끝나 user 소유가 된 Space 에 `takeOverTaskSpace` 를 하면 `nodejs` 프로세스 전체가 끝난다. `claimTaskSpace` 만 되찾는다.
- 2026-11-04, 0.6.2.5: ownership 이 `user` 로 바뀌는 때는 task 가 끝날 때다. Space 안에서 클릭하거나 서버를 다시 시작해도 바뀌지 않는다.

## 사용 기록 실측 (2026-12-07)

### U1. Keeper 의 브라우저 호출이 일을 못 하고 끝난 이유

운영 workspace 의 tool call 기록(`.masc/tool_calls/2026-12/` 의 01~07일 파일 52개)에서 `Browser` 로 시작하는 도구의 행을 셌다.
읽기만 했다. Keeper 이름과 URL 은 옮기지 않는다.

| 항목 | 값 |
|---|---|
| 브라우저 호출 | 2,930번 (`BrowserRead` 1,130, `BrowserInteract` 943, `BrowserGoto` 362, `BrowserTabs` 347, `BrowserAct` 148) |
| 브라우저를 쓴 Keeper | 11명 |
| 일을 못 하고 끝난 답 | 256번 (문구 36가지) |
| "the operator holds this ego task space, so nothing was done" | 55번. ownership 이 `agentDelegatedToUser` 일 때 36번, `user` 일 때 19번 |
| 그 거절을 받은 Keeper | 11명 중 11명. Keeper 하나가 29번, 나머지는 1~6번 |
| 그 거절이 나온 날 | 12-01 에 11번, 12-02 에 5번, 12-03 에 35번, 12-07 에 4번 |
| `selected_client_disconnected` | 20번, Keeper 6명 |

읽은 것:

- 모든 Keeper 가 Space 하나를 같이 쓴다. 그 Space 가 운영자에게 넘어가면 넘긴 Keeper 가 아닌 Keeper 도 거절을 받는다.
- 이 거절 가운데 넘긴 Keeper 자신이 받은 것과 나머지가 받은 것을 나누어 세지는 않았다.
- "일을 못 하고 끝난 답"은 답의 `ok`, `error`, `status` 와 기록의 오류 칸으로 가렸다. 도구가 정한 분류가 아니라 이 측정의 기준이다.

### U2. worker 프로세스 하나의 메모리

`ps` 로 한 번 읽었다. `masc-browser-addon-worker` 의 RSS 는 53.8MB, 그 아래 `ego-browser nodejs` 는 58.5MB 였다.
worker 는 뜬 지 1분 19초였다. 오래 돈 뒤의 값은 재지 않았다.

### U3. Space 가 사용자에게 넘어간 까닭 (2026-12-08 에 셈)

U1 과 같은 tool call 기록(12-01 ~ 12-07, 한국 시각)에서 셌다. 읽기만 했다. Keeper 이름과 URL 은 옮기지 않는다.

| 항목 | 값 |
|---|---|
| Keeper 가 부른 `hand_off` | 3번 (12-01 에 1번, 12-03 에 2번) |
| ego 가 스스로 넘긴 것 | 2번 (12-03 에 1번, 12-07 에 1번). 둘 다 사이트가 알림 권한 창을 띄웠을 때다 |
| 12-07 의 거절 4번 | 모두 ego 가 넘긴 뒤 4분 30초 사이에 나왔다. ownership 은 `agentDelegatedToUser` |

ego 가 스스로 넘기면서 그 단계에 준 답이다(0.6.4.31, 원문).

> A browser permission prompt for notifications has appeared.
> The user now controls this task space. Wait for the user to handle the prompt.
> Resume only after the user confirms, using takeOverTaskSpace(spaceId).

읽은 것:

- Space 가 사용자에게 넘어갔다고 사람이 그 Space 를 쓰고 있는 것은 아니다. 12-07 에 운영자는 그 Space 를 쓰지 않았다.
- 12-07 에 권한 창을 만난 Keeper 는 운영자에게 묻고 기다린 뒤, clientId 를 준 `take_over` 로 되찾았다. 그동안 같은 Space 를 쓰던 Keeper 셋이 거절을 받았다.
- 그 셋 가운데 하나는 `take_over` 를 `lane=live` 로 clientId 없이 불렀고 거절됐다. 그 길은 worker 가 user 소유나 사라짐으로 알린 Space 만 되찾는다.
- 권한 창이 뜬 채로 되찾는 일과 권한을 미리 정해 두는 일은 아래 E12 ~ E14 에서 쟀다.

### U4. 오래 쓰지 않은 Space 는 ego 목록에서 없어지곤 한다 (2026-12-24 에 셈)

U1 과 같은 tool call 기록(12-09 ~ 12-23, 파일 213개)에서 셌다. 읽기만 했다. 그동안 ego 는 0.6.4.31 부터 0.6.5.39 까지 다섯 버전이었다.
한 연결에 이어서 온 두 명령마다, 둘 사이의 시간과 둘째 명령이 "Space 가 ego 목록에 없다"는 답을 받았는지를 셌다.
첫 명령이 이미 그 답을 받았거나 `finish_space` 인 짝은 뺐다. `open_space` 는 연결에 온 명령이 아니라서 세지 않았다.

| 앞 명령 뒤 지난 시간 | 있었다 | 없었다 |
|---|---|---|
| 30분 안 | 17,033 | 20 |
| 30~45분 | 29 | 20 |
| 45분~1시간 | 21 | 102 |
| 1~2시간 | 23 | 32 |
| 2시간 넘게 | 23 | 5 |

읽은 것:

- 탭을 닫아서 없어지는 것이 아니다. 앞 명령이 `close_tab` 인 짝은 30분 안에는 274번 모두 Space 가 있었고, 45분~1시간에는 68번 가운데 65번 없었다.
- 없어진 까닭은 재지 않았다. ego 가 스스로 닫았는지 사람이 닫았는지는 이 기록에 없다.
- worker 는 ego 에 물을 때만 안다. 12-19 ~ 12-23 에 `open_space` 189번 가운데 39번의 답이 `alreadyOpen: true` 였다.
  그 연결에 온 다음 명령은 27번 "목록에 없다"는 답을, 4번은 "이미 끝난 task" 라는 답을 받았다. 앞의 27번 가운데 25번은 그 연결을 43분 넘게 쓰지 않은 때였다.

## 권한 창 실측 (2026-12-08, ego-browser 0.6.4.31)

`Profile 3` 에 `probe-x-e12` 를 만들어 쟀고, 끝난 뒤 `finish({keep: []})` 로 닫았다(`closedSpace: true`). 다른 Space 는 건드리지 않았다.

| 항목 | 호출 | 관찰 |
|---|---|---|
| E12 | 페이지에 넣은 버튼을 `mouse.click` 으로 눌러 `Notification.requestPermission()` 을 부름 | 권한 창이 뜨자 SDK 가 U3 의 안내문을 출력하고 `nodejs` 프로세스를 끝냈다. 종료 코드는 0 이고, 그 전에 `console.log` 로 찍은 줄도 출력에 없었다. 새 프로세스의 `listTaskSpaces()` 에서 `ownership` 은 `agentDelegatedToUser` 였다 |
| E13 | 권한 창을 아무도 누르지 않은 채 새 프로세스에서 `takeOverTaskSpace(id)` | 30ms 만에 돌아왔고 `ownership` 은 `agent` 였다. 이어서 `evaluate`, `mouse.click`, `snapshot` 이 됐다. 페이지의 `requestPermission()` 약속은 끝나지 않은 채였고 `Notification.permission` 은 `default` 였다. 그동안 `ownership` 은 `agent` 로 남았다 |
| E14 | `page.cdp("Browser.setPermission", {permission: {name: "notifications"}, setting, origin})` 를 `denied`, `granted`, `prompt` 로, `origin` 을 주고도 빼고도 부른 뒤 새로 고침 | 호출은 모두 `{}` 로 돌아왔다. 페이지의 `Notification.permission` 은 `default`, `permissions.query` 는 `prompt` 그대로였다. `denied` 로 정한 origin 에서 `requestPermission()` 을 부르자 권한 창이 떴고 E12 처럼 넘어갔다. `task.cdp` 로 부르면 `'Browser.setPermission' wasn't found` 였다 |

읽은 것:

- 넘어가는 때는 권한 창이 뜨는 순간이다. 되찾은 뒤에는 창이 떠 있어도 다시 넘어가지 않았다(E13).
- 되찾는 데 사람이 필요하지 않다. 창에 답하지 않아도 그 Space 에서 일이 이어진다(E13).
- 알림 권한을 CDP 로 미리 정해 창을 막는 길은 없다(E14). 위치 권한을 `Browser.setPermission` 으로 주는 기존 코드가 페이지에 닿는지는 재지 않았다.
- SDK 가 프로세스를 끝내면 그 프로세스가 앞서 찍은 출력도 사라진다. 실측 스크립트는 단계마다 파일에 적는다(E12).
