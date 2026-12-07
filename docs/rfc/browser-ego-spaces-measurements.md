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

`profiles()` 의 행은 `{id, isDefault, name}` 이다. 이 장비에는 Profile 이 셋 있고 `isDefault` 는 하나뿐이다.

관찰한 Space 다섯 개:

| id | ownership | createdBy | profileId |
|---|---|---|---|
| 0 | user | user | `Default` |
| 6 | user | user | `Profile 1` |
| 7 | user | user | `Profile 2` |
| 9 | agent | agent | `Default` |
| 13 | agent | agent | `Default` |

- masc 가 `taskSpace(name)` 으로 만든 Space(9)의 `profileId` 는 기본 Profile 이다. masc 는 `profileId` 를 넘긴 적이 없다.
- 그래서 masc 가 만든 Space 는 기본 Profile 의 로그인만 이어받는다. 다른 Profile 의 로그인은 Space 를 새로 만들 때 `profileId` 를 주어야 한다.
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

- `taskSpace` 는 이름이나 숫자 ID 를 받는다. 이름이 user 소유 Space 에 있으면 `EGO_TASK_SPACE_NAME_IN_USE` 로 실패한다.
- `profileId` 는 새 Space 에만 적용된다. 이미 있는 Space 에는 무시되는지 거절되는지 문서에 없다.
- `claimTaskSpace` 와 `takeOverTaskSpace` 의 "after user approval" 이 SDK 가 확인하는 조건인지, 호출하는 쪽이 지킬 약속인지 도움말만으로는 알 수 없다. E2 가 답한다.

## 상태를 바꾸는 실측 (미실측)

일회용 Space 에서만 한다. 운영자가 ego 에서 직접 만든다. 이미 있는 운영자 Space 에는 하지 않는다.
결과는 이 문서의 해당 항목 아래에 날짜·버전과 함께 적는다.

| 항목 | 알아낼 것 | 결과가 바꾸는 것 |
|---|---|---|
| E1 | user 소유 Space 에 `taskSpace(id)` 를 하면 핸들이 오는가, 어떤 오류 코드인가 | claim 없이 열 길이 있는가 |
| E2 | `claimTaskSpace` 가 승인 대화상자를 요구하는가. 부른 뒤 `ownership` 과 열린 탭이 어떻게 되는가 | `Claim_operator_space` 를 둘지, 선언만으로 충분한지 |
| E3 | claim 한 Space 에서 새 탭 열기, `handOff`, `takeOverTaskSpace` | claim 뒤 Keeper 가 할 수 있는 일 |
| E4 | claim 한 Space 에 `finish({keep:'all'})` 와 `finish({keep:[]})` 를 했을 때 소유와 탭 | `finish_allowed` 의 모양 |
| E5 | 같은 Profile 에 새로 만든 agent Space 가 운영자 Space 의 쿠키로 로그인된 화면을 보는가. 다른 Profile 에서는 어떤가 | `Profiled_space` 가 필요한가 |
| E6 | Space 셋에 `ego-browser nodejs` 프로세스 셋을 동시에 띄웠을 때 대화상자가 섞이는가. `takeOverTaskSpace` 가 자기 프로세스만 죽이는가 | slot 마다 프로세스를 따로 둔 설계가 유효한가 |
| E7 | user 소유 Space 와 같은 이름으로 `taskSpace(name)` 를 했을 때, 그리고 agent Space 를 이름으로 이어 열 때 | `open_space` 의 거절·재개 규칙 |

이미 측정된 관련 사실(원문은 [RFC-browser-live-ego](RFC-browser-live-ego.md)):

- 2026-10-22, 0.6.0.16: Space 들은 같은 Profile 의 쿠키를 공유했다(RFC §2 "로그인").
- 2026-11-02, 0.6.2.5: task 가 끝나 user 소유가 된 Space 에 `takeOverTaskSpace` 를 하면 `nodejs` 프로세스 전체가 끝난다. `claimTaskSpace` 만 되찾는다.
- 2026-11-04, 0.6.2.5: ownership 이 `user` 로 바뀌는 때는 task 가 끝날 때다. Space 안에서 클릭하거나 서버를 다시 시작해도 바뀌지 않는다.
