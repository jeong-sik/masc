# 0.92.0에서 0.93.0으로 올리기

괄호 안 번호는 근거가 되는 변경의 PR 번호입니다.

## 올리는 순서

이 안내에는 0.92.0 뒤에 바뀐 것만 있습니다. 백업, 검사, 설치, 되돌리기의 명령은
[0.89.0에서 0.90.0으로 올리기](upgrade-0.89-to-0.90.ko.md)의 것을 이름만 바꿔 씁니다. 그 안내의
1단계와 3단계는 하지 않습니다.

1. **0.92.0이 도는 동안** [masc 밖의 앱과 감시 도구](#masc-밖의-앱과-감시-도구)를 봅니다.
2. **멈추고 백업합니다.** [0.90 안내의 준비](upgrade-0.89-to-0.90.ko.md#준비)에서 [준비-1]과
   [준비-2]를, [2단계](upgrade-0.89-to-0.90.ko.md#2-멈추고-백업하기)를 모두 실행합니다. 두 곳을 바꿉니다.
   - [준비-2]의 `TAG=v0.90.0`은 `TAG=v0.93.0`으로.
   - **[백업-1]의 `masc-0.89.0-backup.tar`는 `masc-0.92.0-backup.tar`로.** 그대로 두면 전에 올릴 때 만든
     백업을 덮어씁니다.
3. **검사하고 설치합니다.** 0.90 안내의 [4단계](upgrade-0.89-to-0.90.ko.md#4-검사하고-설치하기)에서
   [검사-1], [검사-2], [설치-1]만 차례로 실행합니다. 검사가 거절하면 고친 뒤에 설치합니다.
4. **TUI도 서버와 함께 0.93.0으로 설치합니다.** 0.92.0의 TUI는 0.93.0 서버의 Board (#62930)와
   Keeper의 기억 상태 (#62932)를 읽지 못하고, Goal의 완료를 확정하지 못합니다 (#62931). TUI를
   다른 컴퓨터에서 쓴다면 그곳에도 설치합니다. 열려 있던 대시보드 탭은 새로 고칩니다.

## masc 밖의 앱과 감시 도구

아래 이름을 읽는 앱이나 스크립트가 있으면 서버를 올리기 전에 고치거나 멈춥니다. `WATCHERS`에는 그 파일이 있는
폴더를 적습니다. 이 검색으로는 앱이 실행하면서 만드는 쿼리나 다른 곳에 저장한 쿼리가 빠질 수 있습니다.
그런 앱은 실제로 보내는 쿼리를 새 스키마와 대조합니다.

```sh
WATCHERS=/path/to/scripts
grep -rnE \
  -e '(runtimeProbe|RuntimeProbe|runtime_probe)' \
  -e '(board/reactions|boardPosts?([^a-zA-Z]|$))' \
  -e '(goals/confirmation|goalConfirmation)' \
  -e '(keeper-memory-health|[kK]eeperMemoryHealth)' \
  -e '(KeeperRosterDeclared|KeeperRosterReady|KeeperRosterUnreadable|SetupAccountRead)' \
  -e '/graphql([^a-zA-Z]|$)' \
  "$WATCHERS"
```

**GraphQL `runtimeProbe`와 타입 `RuntimeProbe…`, 바뀐 것을 알리는 이름 `runtime_probe`가 없어집니다** (#62928).
이것을 묻는 쿼리는 거절됩니다. 대신할 값은 없습니다. 서버가 30초마다 모든 모델 서비스에 요청을 보내 만들던
값인데, 0.90.0부터는 화면에도 보이지 않았습니다. 계정마다 지금 부를 수 있는지는 관리자가 `runtimeAccounts`의
`standing`으로 봅니다.

**Board를 읽는 GraphQL의 모양이 바뀌고 `POST /api/v1/board/reactions`가 없어집니다** (#62930). 전에 만든
`boardPosts`와 `boardPost` 쿼리는 거절됩니다. 이렇게 바꿉니다.

| 0.92 | 0.93 |
|---|---|
| `boardPosts`의 `limit`, `offset` | `first`, `after`. `first`와 `sortBy`는 꼭 보냅니다 |
| `boardPosts`의 `posts` | `edges`마다 있는 `node` |
| `boardPosts`의 `hasMore` | `pageInfo`의 `hasNextPage`. 다음 쪽은 `endCursor`를 `after`로 보내 읽습니다 |
| `boardPosts`의 `signalOnly`, 글의 `isSignal` | `excludeSystem`과 `postKind`. MASC가 쓴 `SYSTEM` 글만 신호가 아닙니다 |
| `boardPosts`의 `author`, `subBoard`, `excludeAutomation`과 개수 | 없습니다 |
| `boardPost`의 `BoardPostFound`에 있던 `post` | `BoardPost`가 바로 나옵니다 |
| `boardPost`의 `commentLimit`, `commentOffset`과 `comments` | 글의 `comments(first:, after:)` |
| `boardPost`의 `commentFocus`와 `commentContext` | 글의 `comment(id:)`와 댓글의 `ancestors` |
| 댓글의 `postId`, `parentId` | `post`와 `parent`. 글과 댓글이 바로 나옵니다 |
| 닫힌 글의 `successorId`, 글의 `successionChainRootId`와 `chainDepth` | 글의 `successor`와 `predecessors` |
| 추천하지 않았을 때 `null`이던 `currentVote` | `NONE`. `null`은 서버가 읽지 못했다는 뜻입니다 |
| `attachmentIds` | `attachments`. 줄 수 없는 파일은 `AttachmentUnavailable`로 나옵니다 |
| `POST /api/v1/board/reactions` | `toggleBoardReaction(input: { targetId, emoji })`. `targetId`는 글이나 댓글의 `id`입니다. 사람 회원만 쓸 수 있으니, 서비스 자격증명으로 부르던 앱은 `masc_board_reaction` 도구를 씁니다 |

표에 없는 칸은 대신할 것 없이 없어집니다. 글의 `metaJson`과 `threadId`, 닫힌 글의 `closedAt`과 `closedAtIso`,
첨부의 `createdAtUnix`, 하위 Board의 `owner`와 `access` 같은 것입니다. 아래처럼 두 버전의 스키마를 비교하면 모두
나옵니다.

서버가 글, 댓글, 추천, 반응의 기록을 다 읽지 못하면 `boardPosts`의 `unreadableSources`에 그 이름이 나옵니다.
목록이 비었는지 보는 앱은 이 칸도 봅니다.

**Goal의 완료를 확정하던 `GET`·`POST /api/v1/goals/confirmation`과 GraphQL `goalConfirmation`이
없어집니다** (#62931). 증명은 Goal을 읽을 때 함께 옵니다. `verification`의 `completion`이
`GoalProofProven`이면 그 `verdict`가 증명입니다. `verdict`의 `criterion.revision`, `requestId`,
`verificationRunId`와 Goal의 `id`를 `confirmGoal(input: { goalId, criterionRevision, requestId, verificationRunId })`로
보내면 확정됩니다. 그사이 증명이 바뀌었으면 서버가 `GoalConfirmationFailed`로 거절합니다.

**`GET /api/v1/dashboard/keeper-memory-health`가 없어집니다** (#62932). GraphQL에서 Keeper 하나는
`keeperMemoryHealth(keeper:)`로, 전체는 `keeperMemoryHealthFleet`으로 읽습니다. `keeperMemoryHealth`도 모양이
바뀌어 전에 쓰던 쿼리는 거절됩니다. 합계는 나온 Keeper를 더해서 구하고, Librarian의 상태는 `worldMemory`의
`writers`에서 봅니다. **이제 읽을 권한이 있는 Keeper만 나옵니다.** 개인 액세스 토큰으로 운영자 Keeper를
읽으려면 범위에 `manage_operator_keeper`가 있는 관리자의 토큰을 씁니다.

**GraphQL에서 칸 331개와 타입 65개가 없어집니다** (#62929). 없어진 칸을 하나라도 물으면 쿼리 전체가
거절됩니다. 이전 배포본에서 쓰는 다음 네 칸은 0.92.0이 도는 동안에도 미리 바꿀 수 있습니다.

- `KeeperRosterDeclared.name`, `KeeperRosterReady.name`, `KeeperRosterUnreadable.name`을 읽는다면
  `observation` 안에서 묻던 `name`을 바깥의 `Keeper`에서 한 번만 묻습니다. 이름만 필요하면
  `query { keepers { members { name } } }`으로 읽습니다. 응답을 읽는 코드도 각 항목의
  `observation.name`에서 `name`으로 바꿉니다.
- `setupInventory`에서 계정을 읽을 때 `SetupAccountRead.plan`을 빼고, 요금제에 의존하는 표시나 판단도
  함께 바꿉니다. 이 타입에는 `email`만 남습니다. 요금제가 필요한 앱은 다른 출처를 마련할 때까지 멈춥니다.

다른 칸도 두 버전의 스키마를 비교해 그 앱이 묻는 칸이 남는지 봅니다.

```sh
for v in v0.92.0 v0.93.0; do
  curl -fsSL -o "schema-$v.graphql" "https://raw.githubusercontent.com/jeong-sik/masc/$v/schema.graphql"
done
diff -U0 -F '^[a-z]' schema-v0.92.0.graphql schema-v0.93.0.graphql | grep -E '^(@@|-)'
```

`@@` 줄의 끝에 타입이 나오고, 그 아래 `-` 줄이 그 타입에서 없어지는 것입니다. 위에서 말한 다른 변경도 함께
나옵니다. 감시 도구가 읽을 만한 것은 이렇게 바꿉니다.

| 없어지는 것 | 대신 읽을 것 |
|---|---|
| `goalVerificationRuns` | Goal의 `verificationRuns` |
| Goal과 `tasks`의 `tasksConnection` | Goal의 `tasks`, `tasks`의 `currentTasks` |
| `runsConnection`, `recentVerdictsConnection` | `runs`, `recentVerdicts` |
| `dashboardTools`의 `usageByTool`, `neverCalled` | `tools`마다 있는 `usage` |
| `gateConnectors`의 `connected` | `connection` |
| `hostDisk`의 바이트 수 | `GET /health?full=1`의 `disk_observation` |
| `dashboardShell`의 `paths`에 있던 진단 | `GET /health`의 `paths` |
| `scheduledAutomation`의 `runnerStatus` | `GET /health`의 `schedule_runner` |
| `runtimeObservables`에서 `stores`가 아닌 것 | OpenTelemetry로 내보내는 지표 |
| `dashboardLogs`의 개수와 순서 번호 | `GET /api/v1/dashboard/logs` |
| `Keeper`의 `keeperId` | `name` |
| `KeeperGroup`의 `groupId` | `patchbay`의 `groups`에 있는 `id` |

## 모델 계정의 `healthcheck`

**`runtime.toml`의 `[providers.<계정>.healthcheck]`를 이제 읽지 않습니다** (#62928). GLM Coding Plan, Ollama,
Ollama Cloud, OpenCode Go, OpenRouter, DeepSeek API, Tinker 계정을 연결할 때 0.92.0까지의 서버가 스스로 적던
표입니다. 서비스가 답하는지 볼 때만 쓰였고, 0.93.0은 그 요청을 보내지 않습니다.

남아 있어도 서버는 켜집니다. 켤 때마다 로그에 `[providers.<계정>.healthcheck] can be deleted`가 나옵니다. 그
줄과 아래의 `path`나 `url` 줄은 언제 지워도 됩니다.
