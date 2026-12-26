# 0.89.0에서 0.90.0으로 올리기

위에서 아래로 한 번만 따라 하면 됩니다.

**`runtime.toml`에 옛 모델 표가 있으면 설치하기 전에 손으로 새로 적어야 합니다.** 0.90.0은
모델을 [계정과 순서](models.md)로만 읽고, 옛 표가 하나라도 있으면 파일 전체를 거절합니다.
서버는 뜨지만 Keeper는 하나도 시작하지 않습니다. 업그레이드는 `runtime.toml`을 바꾸지 않고, 바꿔
주는 명령도 없습니다.

- **0.88.0이나 그 전에 만든 작업 공간**에는 옛 표가 있습니다. 그때의 기본 파일이 옛 표로 적혀
  있었습니다.
- **0.89.0에서 만든 작업 공간**의 기본 파일에는 옛 표가 없습니다. 하지만 0.89.0의 화면에서 계정이나
  레인을 더했으면 생겼을 수 있습니다.

1단계의 명령이 새로 적을 것이 있는지 알려 줍니다.

0.88.0에서 바로 올리지 않습니다. 먼저
[0.88.0에서 0.89.0으로 올리기](upgrade-0.88-to-0.89.ko.md)를 끝냅니다.

| 단계 | 서버 | 하는 일 |
|---|---|---|
| [1](#1-옛-서버가-도는-동안) | 0.89.0이 도는 중 | masc 밖의 앱과 감시 도구, 고칠 파일, 신호 다리를 찾습니다. 옛 모델 표가 있으면 사본에 새로 적습니다. 기다리는 일을 끝냅니다 |
| [2](#2-멈추고-백업하기) | 멈춤 | 전체를 백업합니다 |
| [3](#3-설정-고치기) | 멈춤 | 새로 적은 사본을 제자리에 놓고, 다른 설정 파일을 고칩니다 |
| [4](#4-검사하고-설치하기) | 멈춤 | 모두 통과할 때까지 검사하고, 그다음 설치합니다 |
| [5](#5-시작한-뒤) | 0.90.0이 도는 중 | 시작을 확인하고 남은 설정을 마칩니다 |
| [프롬프트 프리셋](#프롬프트-프리셋) | 0.90.0이 도는 중 | 저장해 둔 프리셋이 있을 때만 합니다 |

**`runtime.toml`은 백업한 뒤에만 바꿉니다.** 먼저 바꾸면 백업에 새 파일이 담기고, 돌아갈 옛
파일이 없습니다.

괄호 안 번호는 근거가 되는 변경의 PR 번호입니다. 자세한 설명은 `CHANGELOG.md`의
0.90.0 절에 같은 번호로 있습니다.

## 준비

이 문서의 명령은 아래 변수를 씁니다. 같은 셸에서 이어서 실행하세요. `BASE`는
`.masc` 폴더가 **들어 있는** 폴더입니다. `jq`와 `python3`가 필요합니다.

**시험하지 않은 환경이 있습니다.** 백업과 되돌리기 명령은 Linux에서 bash와 dash로 돌려 봤습니다.
macOS와 실제 Slack·Discord에 연결한 서버에서는 돌려 보지 않았습니다.

```sh
# [준비-1]
BASE=/path/to/workspace
M="$BASE/.masc"
SERVER=http://127.0.0.1:8935
ls -ld "$M"
find "$M/" -name playground -prune -o -type l -exec ls -ld {} +
```

`SERVER`는 서버 주소입니다. 포트를 바꿨다면 고칩니다. 마지막 두 줄은 `.masc`와 그 안의
링크를 보여 줍니다. Keeper의 작업 폴더인 `playground` 안은 보지 않습니다. 링크가 있으면
적어 두세요. `keepers` 폴더나 그 바로 아래의 링크는 2단계에서 실제 폴더로 바꾸므로
**복사할 디스크 여유**가 필요합니다.

- **`.masc` 자체가 링크이면 그대로는 올릴 수 없습니다.** 4단계의 `validate-stores`가
  거절합니다. 실제 폴더로 바꾸면 Add-on의 상태를 잃을 수 있으니, 먼저
  [0.89 안내의 준비](upgrade-0.88-to-0.89.ko.md#준비)에서 `.masc`가 링크인 경우를
  읽습니다. 작업 공간 폴더(`BASE`)가 링크인 것은 괜찮습니다.
- **작업 공간의 실제 경로와 서버를 켜는 사용자는 바꾸지 않습니다.** 서버는 그 경로로
  `~/.config/masc/`의 계정 기록을 찾습니다. 바꾸면 시작하지 않습니다.

새 검사 도구는 설치하지 않고 따로 받습니다. 지금 설치된 0.89.0 도구는 옛 모델 표를
정상으로 읽으므로 이 검사에 쓸 수 없습니다. `PLATFORM`은 `linux-x64`,
`linux-arm64`, `macos-arm64` 가운데 하나입니다.

```sh
# [준비-2]
TAG=v0.90.0
PLATFORM=linux-x64
URL="https://github.com/jeong-sik/masc/releases/download/$TAG"
TOOLS="$(mktemp -d "$HOME/masc-upgrade.XXXXXX")"
for f in SHA256SUMS "masc-deployment-preflight-helper-$PLATFORM" \
         "masc-check-runtime-deployment-preflight-$PLATFORM"; do
  curl -fsSL -o "$TOOLS/$f" "$URL/$f"
done
(cd "$TOOLS" && grep -E "preflight(-helper)?-$PLATFORM\$" SHA256SUMS > wanted &&
  if command -v sha256sum >/dev/null; then sha256sum -c wanted
  else shasum -a 256 -c wanted; fi)
chmod u+x "$TOOLS"/masc-*
NEW="$TOOLS/masc-deployment-preflight-helper-$PLATFORM"
GATE="$TOOLS/masc-check-runtime-deployment-preflight-$PLATFORM"
```

두 파일 모두 `OK`가 나와야 합니다. 받는 곳은 홈 폴더 아래 `masc-upgrade.`로 시작하는 폴더입니다. 임시
폴더에는 Keeper의 명령도 쓸 수 있습니다. 다 올린 뒤에 지웁니다.

## 1. 옛 서버가 도는 동안

**서버: 0.89.0이 도는 중.** 이 단계의 명령은 서버가 읽는 파일을 바꾸지 않습니다.

### 1-1. masc 밖의 앱과 감시 도구

없어지는 것을 읽는 앱이나 도구가 있으면 고친 판을 준비한 뒤에 올립니다. 제때 고칠 수
없으면 여기서 멈추고 0.89.0에 머뭅니다. 없으면 1-2로 갑니다.

**GraphQL을 직접 읽는 앱.** 다음 이름이 없어집니다
(#62204, #62215, #62224, #62225, #62416, #62506, #62527, #62528, #62529, #62530, #62578,
#62579). 쿼리나 필터에 이 이름을 쓰는 앱은 요청 전체가
거절됩니다.

| 없어지는 것 | 대신 읽을 것 |
|---|---|
| `MergedActivitySource.SYSTEM_LOG` | 없습니다. 활동 기록에 서버 로그가 섞이지 않습니다. 로그는 대시보드 Logs의 「서버 로그」에서 봅니다 |
| `MergedActivitySeverity.DEBUG`, `MergedActivitySeverity.ERROR` | 없습니다. 서버 로그만 쓰던 값입니다. `INFO`와 `WARN`은 남습니다 |
| `PresetLane.available`, `slots`, `thinking` | `steps`. 단계는 `PresetStep`이고 저마다 `thinking`이 있습니다. 기본 순서를 따르면 `null`입니다. 켜져 있는지는 전처럼 `enabled`입니다 |
| `PresetSnapshot.preservedLaneSettings`, `skippedLanes` | 없습니다. 프리셋을 되돌릴 때 작업 일부를 빼놓지 않습니다. 기본 순서로 돌아가는 작업은 `PresetDetailFound.jobsBackToDefault`에 있습니다 |
| 타입 `PresetBoolSetting`, `PresetIntSetting`, `PresetSavedSettingState`, `PresetPreservedLaneSetting`, `PresetSkippedLane` | 없습니다. 위 칸만 쓰던 타입입니다 |
| `Query.dashboardShell`의 인자 `light`, `DashboardShell.light`, `source`, `capabilities`, `configResolution` | 없습니다 |
| `DashboardShellCounts.tasksDone24h`, `persistedKeepers`, `totalRuntimes`, `DashboardShellScorecard.goalsCompleted24h` | 24시간 동안 끝난 Task 수는 `DashboardShellScorecard.tasksDone24h`에 있습니다. 나머지는 없습니다 |
| `DashboardToolsReady`, `DashboardToolsWarming`, `DashboardToolsResult` | `Query.dashboardTools`가 `DashboardTools`를 바로 돌려줍니다. `... on DashboardToolsReady`를 벗기고 그 안의 칸을 바로 묻습니다 |
| `volumeGcSummary`, `keeperCleanupSummary`, `DashboardToolInventoryEntry.registeredSchema` | 없습니다. Keeper마다 한 저장소 정리는 새 `Query.keeperCleanup`에 있습니다 |
| `Query.runtimeDefaults` | `Query.modelSettings` |
| `Query.cacheStats`, 이름이 `DashboardCache`로 시작하는 타입 | 없습니다. 이 칸이 보여 주던 응답 캐시가 없어졌습니다 |
| `RuntimeResolvedRuntime.isDefault` | `RuntimeResolved.defaultRuntime` |
| `RuntimeResolved.configPath` | `RuntimeConfigRaw.path` |
| `RuntimeResolvedRuntime.modelTableId`, `bindingTableKey`, `exactBodyDeadlineMissing`, `RuntimeConfigRaw.matchesLoadedConfig`, `ModelKeeper.outsideOrders`, 타입 `RuntimeAssignmentUnavailable` | 없습니다 |
| `SetupInventory.defaultRuntimeId`, 그리고 `SetupIntegration`에서 `id`와 `configuredRuntimeIds`를 뺀 모든 칸 | `Query.modelSettings`. 계정의 이메일(`accountEmails`)은 남습니다 |
| `AsyncRequest.completedAt`, 타입 `AsyncRequestStatus`와 그 안의 `AsyncRequestInFlight`, `AsyncRequestDone`, `AsyncRequestCancelling`, `AsyncRequestCancelled`, `AsyncRequestLost`, `AsyncRequestPersistenceFailed` | `AsyncRequest.status`가 이제 `QUEUED`나 `RUNNING` 값 하나입니다. `completedAt`은 없습니다. 이 목록은 전에도 끝나지 않은 요청만 답했습니다 |
| 타입 `DashboardShellSource`, `DashboardShellConfigResolution`, `DashboardShellConfigPathItem`, `DashboardShellConfigSource`, `DashboardShellConfigStatus`, `RuntimeDefaultsSnapshot`, `RuntimeDefaultEntry`, `SetupCredentialKind`, `SetupHostLogin`, `SetupIntegrationOrigin`, `SetupSupport` | 없습니다. 이 표에서 없어진 칸만 쓰던 타입입니다 |
| `KeeperMemoryHealthRow.changesSinceStart`, 타입 `KeeperMemoryChangesSinceStart`, `KeeperMemoryPassChanges` | 없습니다. 0.89.0에서도 늘 0이었습니다 |

**다음 칸은 이름이 남고 타입이 바뀝니다.** 스키마로 코드를 만드는 앱은 0.90.0의 `schema.graphql`로 다시
만듭니다.

| 칸 | 0.89.0 | 0.90.0 | 뜻 |
|---|---|---|---|
| `PresetLane.maxOutputTokens` | `PresetIntSetting!` | `Int` | 이제 한도인 숫자이고, 파일에 한도가 없으면 `null`입니다. `state`와 `value`를 묻는 쿼리는 거절됩니다 (#62204) |
| `DashboardShellCounts.tasks`, `DashboardShellScorecard`의 `tasksDone24h`, `tasksDoneTotal`, `tasksInProgress`, `tasksClaimed`, `tasksAwaitingVerification`, `tasksTodo`, `tasksCancelled`, `unansweredRejections` | `Int!` | `Int` | `null`은 Task를 읽지 못했다는 뜻이고 0이 아닙니다. 전에는 마지막으로 읽은 수를 보여 줬습니다 (#62224) |
| `GateConnectorImessageConfig.pollIntervalSec` | `Float!` | `Float` | `null`은 환경 변수로 준 확인 주기를 서버가 거절했다는 뜻입니다. 전에는 2초라고 답했습니다. `GET /api/v1/gate/connector/status?name=imessage`의 `imessage_config.poll_interval_sec`도 같습니다 (#62553) |
| `DashboardShell.scorecard24h` | `DashboardShellScorecard` | `DashboardShellScorecard!` | 늘 있습니다 (#62224) |
| `DashboardToolInventoryEntry.domain` | `String` | `String!` | 늘 있습니다 (#62225) |
| `AsyncRequest.elapsedSec` | `Float` | `Float!` | 늘 있습니다 (#62579) |

**승인 요청의 입력은 비밀값을 가려서 보냅니다** (#62451). 이름이 그대로라 쿼리는 거절되지 않고
값만 달라집니다. 승인 요청을 읽는 앱이 있으면 확인합니다.

- GraphQL `DashboardGatePendingApproval.inputJson`과 `inputPreview`는 가린 입력입니다. 가린 것이
  있는지는 `inputMasked`로 봅니다. `GET /api/v1/dashboard/gate`는 없어지니 GraphQL
  `Query.dashboardGate`로 읽습니다 (#62486).
- 원문이 필요하면 `originalInputJson`을 읽습니다. 가린 것이 없으면 `null`이고, 그때는
  `inputJson`이 원문입니다.
- 원문은 그 요청에 답할 수 있는 사람이 로그인한 세션으로 읽을 때만 옵니다. 관리자도 남의 개인
  Keeper가 한 요청에서는 `null`을 받습니다. **개인 액세스 토큰이나 서비스 자격으로 읽는 앱은 관리자
  권한이 있어도 늘 `null`을 받습니다.** `inputMasked`가 참인데 원문이 `null`이면 이 경우입니다.
- `GET /api/v1/external-activity/gate`와 `/api/v1/external-activity/mine/gate`는 남지만 `input`과
  `input_preview`가 가린 입력이 됩니다. 가린 것이 있는지는 `input_masked`로 봅니다. 가린 것이 없으면
  `original_input`은 `null`이고 `input`이 원문입니다. 가린 것이 있으면 원문은 `original_input`에 있고,
  위와 같은 사람에게만 옵니다. `mine/gate`는 요청에 답할 수 없는 사람에게도 이제 가린 입력을 줍니다 (#62598).

Hive를 쓴다면 이 이름을 읽는 앱이 있는지 Hive에서 봅니다. **Hive에 기록이 없다고 쓰는
앱이 없는 것은 아닙니다.** 기록을 보내지 않는 앱은 나오지 않으므로, 앱을 만든 사람에게
묻거나 앱의 소스에서 위 이름을 찾습니다.

**HTTP 주소, 이벤트, 지표를 읽는 도구.** 다음은 모두 없어집니다
(#62222, #62223, #62225, #62286, #62289, #62380, #62416, #62486~#62490, #62492, #62493, #62499,
#62500, #62506).

| | 없어지는 것 |
|---|---|
| 명령 | `masc runtime-resume`, `masc runtime-probe` |
| 주소 | `/api/v1/operator`, `/api/v1/tool-metrics`, `/api/v1/keepers/asks`. Keeper의 질문은 GraphQL `Query.keeperAsks`로 읽습니다 |
| 주소, `/api/v1/dashboard/` 아래 | `shell`, `project-snapshot`, `execution`, `execution/publication`, `execution-trust`, `bootstrap`, `goals/candle`, `tasks/search-text`, `tasks/detail`, `tasks/deletions`, `tasks/deletions/retry`, `telemetry`, `telemetry/summary`, `tools`, `board`, `config`, `exact-lane-runs`, `exact-lane-runs/<번호>`, `gate`, `keeper-costs`, `nav-event`, `provider-usage-history`, `runtime-probe`, `scheduled-automation`, `standalone-lanes`, `tool-quality`, `workspace`, `workspace-memory-context`, `workspace-memory-inventory`, `workspace-memory-ledger` |
| 주소, `/api/v1/keepers/<이름>/` 아래 | `metrics`, `board-attention/status`, `chat/history/initial-reply`, `file-changes`, `trajectory`, `transitions`, `lifecycle`, `eval`, `state-diagram`. 앞의 둘은 GraphQL로 읽습니다 |
| 주소, `/api/v1/runtime/` 아래 | `config/assignment`, `config/routing`, `config/fusion`, `setup/resume`, `official-client/probe`, `accounts`, `metrics`, `resolved` |
| 주소, `/api/v1/board/` 아래 | `karma/ledger`를 뺀 모든 읽기, `sub-boards`에 쓰는 요청, `context-inference`. `/api/v1/board`도 없어집니다. 반응을 다는 `POST /api/v1/board/reactions`는 남습니다 |
| 주소, `/api/v1/msx/` 아래 | `activity`, `carts`, `load`, `save`, `restore`, `disk`, `checkpoint-operation` |
| 주소, `/api/v1/` 아래 | `agent-activity`, `async-requests`, `async-requests/status`, `attribution/recent`, `attribution/summary`, `auth/integrations`, `auth/provider-accounts`, `candle/ledger`, `infra/sandboxes`, `infra/sandboxes/<이름>`, `keeper-efficiency`, `keepers/turns`, `lane-addons/broadcast-principal`, `lanes`, `memory/world`, `models/metrics`, `presets/show`, `repositories/pulls`, `skills`, `tool-metrics/series`, `verification/requests`, `wiki/log`, `wiki/search`, `wiki/lint`, `workspace/tree` |
| 읽는 요청(`GET`)만. 쓰는 요청은 남습니다. `runtime/params`는 `runtime/params/set`과 `runtime/params/clear`에, `wiki`는 `wiki/<이름>`에 씁니다 | `/api/v1/` 아래의 `presets`, `prompts`, `published-artifact-checks`, `published-artifacts`, `repositories`, `runtime/params`, `tui/preferences`, `wiki`, `wiki/<이름>` |
| 주소, `/api/v1/setup/` 아래 | `inventory`, `account-emails`, `accounts/removal`, `accounts/remove`, `host-accounts/add`, `host-accounts/models/…`, `host-accounts/unused/check`, `host-accounts/unused/add`, `host-accounts/unused/remove`, `host-providers/add`, `host-providers/models`, `host-providers/models/…` |
| 이벤트 | `execution_snapshot`, `operator_snapshot`, `operator_digest`, `project_snapshot`, `transport_health_snapshot`, `workspace_message_delivery_changed`, `lanes` |
| 응답 헤더 | `x-masc-execution-publication-epoch` |
| 지표 | `masc_dashboard_execution_render_phase_seconds`, `masc_dashboard_snapshot_latency_seconds`, `masc_dashboard_metric_all_zeros`, `masc_keeper_lifecycle_malformed_total`, `masc_telemetry_unified_source_read_failures_total`, `masc_tool_assignment_telemetry_failures_total`, `masc_operator_snapshot_stale_served_total`, `masc_telemetry_summary_cache_rescans_total`, `masc_cache_hits_total`, `masc_cache_misses_total`, `masc_cache_stuck_evictions_total`, `masc_cache_stuck_elapsed_seconds`. 이 지표로 만든 알림은 더는 울리지 않습니다 |

없어진 읽기 주소는 `404`로 답합니다. 다만 같은 주소에 쓰는 요청이 남은 `presets`, `prompts`,
`published-artifact-checks`, `published-artifacts`, `repositories`, `tui/preferences`,
`board/reactions`는 `405`로 답합니다.

없어진 읽기 주소는 모두 아래 셋 가운데 하나에 있습니다. GraphQL로 읽는 것, 다른 곳에서 읽거나 일부만
읽을 수 있는 것, 대신 읽을 곳이 없는 것입니다. 대신 읽을 곳은 0.89.0에도 있으므로 지금 바꿔도 됩니다. 답의 모양과 칸 이름은 옛
주소와 다르니, 쓰던 값이 있는지 하나씩 봅니다.

이름이 비슷하지만 남는 주소도 있습니다: `/api/v1/dashboard/scheduled-automation/failures` (#62489),
`/api/v1/published-artifacts/<id>`, `/api/v1/repositories/<id>`, `/api/v1/memory/diff`,
`/api/v1/verification/evidence` (#62493).

| 읽던 주소 | GraphQL `Query`의 이름 |
|---|---|
| `dashboard/shell`, `dashboard/bootstrap`의 `shell` | `dashboardShell` |
| `dashboard/execution`, `dashboard/bootstrap`의 `execution`에서 Keeper와 Task의 목록 | `keepers`, `tasks` |
| `dashboard/tasks/search-text`, `dashboard/tasks/detail` | `tasks`, `taskInspection` |
| `dashboard/tasks/deletions` | `taskInspection`. Task 하나씩 묻습니다. 지운 Task 전체의 목록은 없습니다 |
| `dashboard/goals/candle` | `goalCandle` |
| `dashboard/tools`, `tool-metrics` | `dashboardTools` |
| `dashboard/config` | 서버가 읽는 `runtime.toml`의 설정은 `configSchema(target: "runtime")`으로 읽습니다. 칸마다 지금 값, 기본값, 값이 어디서 왔는지가 있고 관리자만 읽습니다. 옛 주소처럼 환경 변수로 정하는 설정까지 한 번에 읽으려면 다음 표의 MCP 도구를 씁니다 |
| `dashboard/board`, `board`, `board/<번호>`, `board/hearths`, `board/sub-boards`, `board/sub-boards/<번호>` | `boardPosts`, `boardPost`, `boardHearths`, `boardSubBoards` |
| `board/reactions`, `board/reactions/batch`, `board/reactions/catalog` | `boardPosts`나 `boardPost`의 글과 댓글에 있는 `reactions`, `supportedReactionEmojis` |
| `dashboard/gate` | `dashboardGate` |
| `dashboard/exact-lane-runs`, `dashboard/exact-lane-runs/<번호>` | `laneRunsPage`, `laneRun` |
| `dashboard/standalone-lanes`, `lanes` | 내부 작업과 그 후보는 `runtimeResolved`의 `exactLanes`, 실행 기록은 `laneRunsPage`, Add-on은 `laneAddons` |
| `keepers/asks` | `keeperAsks` |
| `keepers/<이름>/metrics`, `keepers/<이름>/board-attention/status` | `keeperMetrics`, `keeperBoardAttention` |
| `dashboard/keeper-costs`, `keeper-efficiency`, `keepers/turns` | `keeperCosts`, `keeperEfficiency`, `keeperTurns` |
| `dashboard/provider-usage-history`, `runtime/accounts` | `providerUsageHistory`, `runtimeAccounts` |
| `dashboard/runtime-probe`, `runtime/resolved`, `runtime/metrics`, `runtime/params` | `runtimeProbe`, `runtimeResolved`, `runtimeMetrics`, `runtimeParams` |
| `dashboard/scheduled-automation`, `async-requests` | `scheduledAutomation`, `asyncRequests` |
| `async-requests/status` | `asyncRequests`의 목록에서 `requestId`와 `submittedBy`가 같은 것을 찾습니다. 이 목록에는 끝나지 않은 요청만 있습니다. 목록에 없으면 끝났거나 그런 요청이 없는 것이고, 둘을 가를 곳은 없습니다. `AsyncRequestsUnavailable`이 오면 목록을 읽지 못한 것이고, `recordErrors`가 0이 아니면 읽지 못한 기록이 있는 것이니, 이때는 끝났다고 보지 않습니다 |
| `dashboard/tool-quality`, `tool-metrics/series`, `models/metrics` | `toolQuality`, `toolSeries`, `modelsMetrics` |
| `dashboard/workspace-memory-ledger`, `dashboard/workspace-memory-context`, `memory/world` | `workspaceMemoryLedger`, `workspaceMemoryContext`, `worldMemory` |
| `dashboard/workspace-memory-inventory` | `workspaceMemoryLedger`. 개수는 목록을 세어 얻습니다 |
| `wiki`, `wiki/<이름>`, `wiki/log`, `wiki/search`, `wiki/lint` | `wikiIndex`, `wikiPage`, `wikiLog`, `wikiSearch`, `wikiLint` |
| `auth/provider-accounts`, `auth/integrations` | `providerAccounts`, `personIntegrations` |
| `infra/sandboxes`, `infra/sandboxes/<이름>` | `sandboxes`, `keeperSandbox` |
| `repositories`, `repositories/pulls` | `repositories`, `repositoryPulls` |
| `published-artifacts`, `published-artifact-checks` | `publishedArtifacts`, `publishedArtifactChecks` |
| `presets`, `presets/show`, `prompts`, `skills` | `presets`, `preset`, `prompts`, `skills` |
| `candle/ledger`, `tui/preferences`, `verification/requests` | `candleLedger`, `tuiPreferences`, `verificationRequests` |
| `setup/inventory`, `setup/account-emails` | `modelSettings` |
| `setup/host-accounts/models/<행>`, `setup/host-providers/models/<공급자>` | 계정을 연결한 서비스는 `modelSettings`, 아직 연결하지 않은 서비스는 `modelConnections`의 `services`에서 찾아 `offers`를 읽습니다. 모델 이름은 `model`, 문맥 크기는 `window`, 추론 강도는 `efforts`, 이미지 입력은 `takesImages`입니다. `runtime.toml`의 그 서비스에 적은 모델은 `described`가 `true`입니다. 공급자 주소는 도구를 쓸 수 있고 문맥 크기를 아는 모델만 답했으니, 같은 목록이 필요하면 `takesTools`가 `true`이고 `window`가 있는 것만 고릅니다 |

**다음은 GraphQL이 아닌 곳에서 읽거나, 일부만 읽을 수 있습니다.** MCP 도구는 `/mcp`에서 이름으로 부릅니다.
`masc_config`, `masc_operator_snapshot`, `masc_msx_meta`는 도구 목록(`tools/list`)에 나오지 않지만 부를 수 있습니다.

| 읽던 주소 | 대신 읽을 곳 |
|---|---|
| `dashboard/config` | MCP 도구 `masc_config`. 옛 주소와 같은 답입니다. `category`를 적으면 한 부분만 옵니다 |
| `operator` | MCP 도구 `masc_operator_snapshot`. 빠진 칸은 아래 「다음 값은 GraphQL에 없습니다」 표에 있습니다 |
| `dashboard/workspace` | 메시지는 MCP 도구 `masc_messages`로 읽습니다. 참여자 목록과 나를 부른 글만 모은 목록은 없습니다 |
| `msx/carts` | MCP 도구 `masc_msx_meta`에 `include_inventory`를 `true`로 적습니다 |
| `workspace/tree` | `GET /api/v1/workspace/children`. 한 번에 폴더 한 단계를 읽습니다 |
| `keepers/<이름>/transitions`, `keepers/<이름>/state-diagram` | 지금 단계만 `GET /api/v1/keepers/<이름>/composite`의 `phase`에 있습니다. 최근 전이 몇 건은 MCP 도구 `masc_keeper_status`의 `runtime_trust.causal_timeline`에 다른 사건과 섞여 나옵니다. 전이만 모은 목록과 그림은 없습니다 |
| `keepers/<이름>/trajectory` | 도구 호출은 GraphQL `keeperToolCalls`나 `GET /api/v1/keepers/<이름>/tool-calls`로 읽습니다. 이름, 입력, 결과, 걸린 시간, 성공 여부, `executionId`가 있습니다. 턴 번호는 REST의 답에만 `keeper_turn_id`로 있고, 기록되지 않은 호출에는 없습니다. `round`, `gate`와 생각이 있었다는 기록은 없습니다 |
| `keepers/<이름>/file-changes` | `GET /api/v1/ide/repository-activity?repo_id=<저장소>&window_hours=<시간>`의 `data.changes`에서 `keeper`가 같은 줄을 고릅니다. 줄의 모양은 옛 주소와 같고, 전처럼 관리자만 읽습니다. 저장소마다 따로 묻고, 등록하지 않은 저장소의 변경과 `calls_in_window`는 없습니다 |
| `keepers/<이름>/chat/history/initial-reply` | `GET /api/v1/keepers/<이름>/chat/history`에서 `autonomous_turn`이 있는 줄 가운데 `ts`가 가장 늦은 것입니다. 대화 전체를 읽으므로 답이 훨씬 큽니다 |
| `agent-activity` | Keeper마다 GraphQL `keeperToolStats(keeper, windowHours)`로 읽고 도구별 `callCount`, `successCount`, `failureCount`를 더합니다. 모두를 한 번에 주는 목록, 처음 부른 때(`first_seen`), Keeper가 아닌 에이전트의 수는 없습니다 |
| `dashboard/execution-trust` | `keepers[].trust`는 MCP 도구 `masc_keeper_status`의 `runtime_trust`로 Keeper 하나씩 읽습니다. 모든 Keeper를 한 번에 주는 목록과 `coverage_gaps` 같은 집계는 없습니다 |
| `dashboard/telemetry`, `dashboard/telemetry/summary` | 도구 호출은 GraphQL `keeperToolCalls`, Keeper의 지표는 `keeperMetrics`, 도구의 지표는 `toolSeries`와 `dashboardTools`로 읽습니다. 여러 원천을 시간순으로 합친 목록과 원천마다의 요약은 없습니다 |
| `dashboard/project-snapshot` | 바탕이 되는 값은 GraphQL `dashboardShell`, `keepers`, `tasks`로 읽습니다. 그 값으로 만들던 요약은 없습니다 |
| `dashboard/execution/publication` | `dashboard/execution`의 답을 알림을 보낸 때의 모습으로 주던 주소입니다. Keeper와 Task의 지금 목록은 GraphQL `keepers`, `tasks`로 읽습니다. 알림을 보낸 때의 모습은 없습니다 |
| `msx/activity` | 켜고 끄는 값은 GraphQL `configSchema(target: "runtime")`의 `machines.msx.enabled`입니다. 이 칸이 없으면 켜져 있습니다. 관리자만 읽습니다 |

**다음은 대신 읽을 곳이 없습니다.** 읽는 도구가 있으면 그 부분을 뺍니다.

- `/api/v1/keepers/<이름>/` 아래: `lifecycle`, `eval`
- `/api/v1/` 아래: `attribution/recent`, `attribution/summary`, `board/flairs`, `lane-addons/broadcast-principal`

`dashboard/execution`이 만들던 요약(`execution_queue`, `operation_briefs`, `continuity_briefs`)도 없습니다.

**다음 값은 GraphQL에 없습니다.** 없어진 주소에만 있었습니다. 쓰는 도구가 있으면 그 부분을 뺍니다.

| 읽던 주소 | GraphQL에 없는 값 |
|---|---|
| `operator`의 Keeper마다 있던 칸 | `recent_activity`, `latest_tool_names`, `recent_tool_names`, `last_proactive_reason`, `last_proactive_preview`. MCP 도구 `masc_operator_snapshot`에는 전에도 없었습니다. `latest_tool_names`는 MCP 도구 `masc_keeper_status`에 있습니다 (#62490) |
| `dashboard/standalone-lanes`, `lanes`, `async-requests` | 내부 작업에서 빠진 후보와 그 까닭, 후보마다 마지막으로 성공하고 실패한 때, Board 주목 판정이 준비됐는지, 서버가 시작할 때 되살린 비동기 요청의 보고 (#62486) |
| `runtime/resolved`, `runtime/accounts` | 서비스가 준 그대로의 한도 값, 모델마다 선언한 이미지 입출력과 이미지 출력 규약, 선언한 API 동시 실행 수 (#62488) |
| `async-requests/status` | 끝난 요청의 상태와 결과 (#62486) |
| `dashboard/workspace-memory-inventory` | 브리핑이 최신인지와 만드는 중인지, Keeper의 기억에 더는 없는 사실의 수 (#62486) |
| `dashboard/scheduled-automation` | 요약의 `live_supported_non_terminal_evidence`와, 줄마다 있던 큐·긴급도·다이제스트 칸 (#62489) |

**`asyncRequests`의 `status`는 지금 바꾸지 않습니다.** 0.89.0에서는 안의 칸까지 적어야 하고
0.90.0에서는 적으면 거절되어, 한 쿼리가 두 버전에서 함께 돌지 않습니다. 올릴 때까지는 `status`와
`completedAt`을 빼고 묻습니다 (#62579).

없어진 주소가 하던 일 가운데 다음은 이렇게 합니다.

- **답한 뒤의 진행 상황:** `/api/v1/keepers/asks`는 질문 목록과 함께, 답을 받은 Keeper가 그 뒤에 한 일도
  알려 줬습니다. 0.90.0에서는 `keeperAsks`의 `KeeperAskAnswered`에서 `turn`과 `toolResults`로 읽습니다.
  0.89.0에는 없는 칸이라 올린 뒤에 바꿉니다. 진행 상황을 이어서 보내던 스트림은 없어졌으니, 필요할 때
  다시 묻습니다 (#62289).
- **끝나지 않은 Task 삭제의 정리:** `tasks/deletions/retry` 대신 같은 Task의 삭제를 한 번 더 요청합니다.
  `POST /api/v1/dashboard/tasks/delete`에 같은 `task_id`를 보내면 남은 정리를 마칩니다. 정리가 남았으면
  답의 `status`가 `cleanup_failed`입니다 (#62286).
- **Board의 하위 게시판 고치기:** MCP 도구 `masc_board_sub_board_*`로 합니다 (#62492).
- **MSX에서 불러오기, 저장, 되돌리기:** MSX Add-on의 도구로 합니다 (#62500).
- **Add-on이 바뀐 것을 `lanes` 이벤트로 알던 앱:** Add-on 알림을 듣습니다. 선언이 바뀐 것은
  `lane_addon_declarations`, 도는 Add-on이 바뀐 것은 `lane_addons`입니다. Add-on, Workflow, 음악 화면도
  그렇게 바뀌었습니다 (#62486).
- `/api/v1/keepers/<이름>/lifecycle`은 없어지지만, Keeper의 수명 주기 이벤트는 전처럼 이벤트 버스로
  나갑니다 (#62380).

`providerAccounts`와 `personIntegrations`는 옛 주소처럼 로그인한 사람의 것만 답합니다 (#62493).

`keeperEfficiency`는 이번 달 것만, 모든 Keeper를 답합니다. `keeper-efficiency`에 `month`나 `active_only`를
붙여 읽었다면 대신 읽을 곳이 없습니다.

도구의 설정이나 스크립트가 있는 폴더를 `WATCHERS`에 넣고 찾습니다. 웹 화면에서만
설정하는 도구는 그 화면에서 직접 봅니다.

```sh
# [찾기-0]
WATCHERS=/path/to/monitoring-config
grep -rnE \
  -e '/api/v1/(operator|tool-metrics|keepers/asks)([^a-zA-Z/_-]|$)' \
  -e '/api/v1/runtime/(config/(assignment|routing|fusion|raw)|setup/resume|official-client/probe|accounts|metrics|resolved|params)([^a-zA-Z/_-]|$)' \
  -e '/api/v1/(agent-activity|async-requests|attribution|board|candle/ledger|infra/sandboxes|keeper-efficiency|keepers/turns|lanes|memory/world|models/metrics|msx|presets|prompts|published-artifact-checks|published-artifacts|repositories|repositories/pulls|skills|tool-metrics/series|tui/preferences|verification/requests|wiki|workspace/tree)([^a-zA-Z/_-]|$)' \
  -e '/api/v1/(attribution|board|infra/sandboxes|msx|wiki)/' \
  -e '/api/v1/(async-requests/status|auth/(integrations|provider-accounts)|lane-addons/broadcast-principal|presets/show)([^a-zA-Z/_-]|$)' \
  -e '/api/v1/keepers/[^/]+/config([^a-zA-Z/_-]|$)' \
  -e '/api/v1/setup/(inventory|account-emails|credential|accounts/(removal|remove))([^a-zA-Z/_-]|$)' \
  -e '/api/v1/setup/host-(accounts/(add|login|models|unused/(check|add|remove))|providers/(add|models))' \
  -e 'runtime-(resume|probe)([^a-zA-Z/_-]|$)' \
  -e '(masc_keeper_event_bus_drain_total|background_poll|masc_keeper_clear|session_record_started)' \
  -e '(dashboardShell|DashboardShell|dashboardTools|DashboardTool|[rR]untimeDefault|setupInventory|Setup(Inventory|Integration|CredentialKind|HostLogin|Support))' \
  -e '([mM]ergedActivity|Preset(Lane|Snapshot|BoolSetting|IntSetting|SavedSettingState|PreservedLaneSetting|SkippedLane)|KeeperMemory(ChangesSinceStart|PassChanges))' \
  -e '(^|[^a-zA-Z0-9_/-]|%[0-9A-Fa-f][0-9A-Fa-f]|\\[nrt])(preset|lanes)([^a-zA-Z0-9_/-]|$)' \
  -e '/api/v1/dashboard/(shell|project-snapshot|execution|execution/publication|execution-trust|bootstrap|goals/candle|tasks/search-text|tasks/detail|tasks/deletions|tasks/deletions/retry|telemetry|telemetry/summary|tools|board|config|exact-lane-runs|gate|keeper-costs|nav-event|provider-usage-history|runtime-probe|scheduled-automation|standalone-lanes|tool-quality|workspace|workspace-memory-(context|inventory|ledger))([^a-zA-Z_-]|$)' \
  -e '/api/v1/keepers/[^/]+/(metrics|board-attention/status|chat/history/initial-reply|file-changes|trajectory|transitions|lifecycle|eval|state-diagram|clear)([^a-zA-Z/_-]|$)' \
  -e 'MASC_KEEPER_MEMORY_OS_(RECALL|LIBRARIAN)' \
  -e '(execution_snapshot|operator_snapshot|operator_digest|project_snapshot|transport_health_snapshot|workspace_message_delivery_changed|x-masc-execution-publication-epoch)' \
  -e 'masc_(dashboard_execution_render_phase_seconds|dashboard_snapshot_latency_seconds|dashboard_metric_all_zeros|keeper_lifecycle_malformed_total|telemetry_unified_source_read_failures_total|tool_assignment_telemetry_failures_total|operator_snapshot_stale_served_total|telemetry_summary_cache_rescans_total|cache_(hits_total|misses_total|stuck_evictions_total|stuck_elapsed_seconds))' \
  -e '([rR]untimeResolved|modelTableId|bindingTableKey|exactBodyDeadlineMissing|matchesLoadedConfig|outsideOrders|RuntimeAssignmentUnavailable)' \
  -e '(missing_catalog_model|disabled_runtime_ids|unavailable_assignments|configured_default_runtime_id)' \
  -e 'masc_keeper_(up|runtime_assign)([^a-zA-Z_-]|$)' \
  -e '(SYSTEM_LOG|preservedLaneSettings|skippedLanes|MASC_PORT|--print-port|disconnect_account)' \
  -e '(tasks/(result|list|get|cancel)|io\.modelcontextprotocol/tasks)' \
  -e '(/api/v1/operator/digest|masc_operator_digest|source_notification_failures)' \
  -e '(dashboardGate|DashboardGatePendingApproval)([^a-zA-Z/_-]|$)' \
  -e '/api/v1/external-activity/(mine/)?gate([^a-zA-Z/_-]|$)' \
  -e '(asyncRequests|AsyncRequest(Status|InFlight|Done|Cancelling|Cancelled|Lost|PersistenceFailed)?)([^a-zA-Z/_-]|$)' \
  -e '(cacheStats|DashboardCache|projection_diagnostics|changesSinceStart|changes_since_start)' \
  -e '(maxOutputTokens|pollIntervalSec|poll_interval_sec)' \
  -e '(ignored_legacy_keys|recent_activity|latest_tool_names|recent_tool_names|last_proactive_(reason|preview))' \
  "$WATCHERS"
```

아무것도 나오지 않으면 이 폴더에는 이 이름을 그대로 적은 줄이 없습니다. **이름을 나누거나 바꿔 적은 앱은 나오지
않습니다.** 예를 들어 `/api/v1/dashboard`를 변수에 두고 `/shell`만 적거나, 주소의 `/`를 `\/`로 적은 앱입니다. 그런
앱이 있으면 위의 표와 직접 견줍니다. 폴더 안의 심볼릭 링크도 따라가지 않습니다. 링크가 가리키는 폴더는 `WATCHERS`에
그 경로를 적어 한 번 더 찾습니다.

나온 줄이 모두 고칠 줄은 아닙니다. 0.90.0에도 있는 이름이 함께 나옵니다. 다음과 같이 보고 고칩니다.

- 서버가 살아 있는지만 보던 것이면 `/health/live`나 `/health/ready`로 바꿉니다.
  0.89.0에도 있으므로 지금 바꿔도 됩니다. 상태를 자세히 읽던 것이면
  `/health?full=1`을 씁니다. 관리자만 읽는 주소라 관리자로 로그인한 세션 쿠키를 함께 보냅니다.
  만드는 법은 [로그인 안내의 「Scripts and `curl`」](sign-in.md#scripts-and-curl)에 있습니다.
- 읽던 주소는 위 표의 GraphQL 이름으로 바꿉니다. 쓰는 요청이 남는 주소도 함께 나오니, 읽는
  요청인지 먼저 봅니다. `/api/v1/tool-metrics/series/stream`과 `/api/v1/models/metrics/stream`은
  남습니다 (#62499).
- `/api/v1/keepers/<이름>/config`를 읽으면 `name`, `config_revision`, `metrics`만 오고, 고치면
  `runtime_sync`와 `config_write`만 옵니다. Keeper의 상태는 MCP 도구 `masc_keeper_status`로
  읽습니다 (#62503).
- `/api/v1/msx/press`는 `ok`와 `message`로 답하고 `expected_workspace`를 받지 않습니다 (#62500).
- `/api/v1/operator/digest`는 남지만 쿼리 매개변수를 받지 않습니다. `projection_diagnostics`
  (`read_completeness`, `read_error`)도 없어졌습니다. 읽지 못한 것의 이름은 `read_errors`에 있습니다. MCP 도구 `masc_operator_digest`도
  같고, 인자 `target_id`와 `include_workers`를 받지 않습니다 (#62490).
  `/api/v1/dashboard/transport-health`의 응답에서는 `source_notification_failures`가
  빠집니다 (#62222).
- `/api/v1/dashboard/keeper-memory-health`의 응답에서는 `changes_since_start`가 빠집니다. 늘
  0이던 칸입니다.
- `ignored_legacy_keys`는 아래에서, `recent_activity`처럼 `operator`의 Keeper 칸이던 이름은 위 표에서 봅니다.
  `masc_keeper_status`의 답에서 읽던 `latest_tool_names`는 그대로 남습니다.
- `dashboardShell`, `dashboardTools`, `setupInventory`, `preset`, `mergedActivityConnection`과 `Dashboard`, `Setup`,
  `Preset`, `MergedActivity`로 시작하는 타입은 이름이 남고 안의 칸이나 값이 줄었습니다. 그 쿼리나 fragment가 위 표의
  칸이나 값을 쓰는지 봅니다. 표에 타입째 없어진다고 적힌 것은 모두 고칩니다.
- `lanes`는 이벤트 이름이거나 `preset` 쿼리 안에 있을 때만 고칩니다. 이벤트면 위의 「Add-on이 바뀐 것을 `lanes`
  이벤트로 알던 앱」을 보고, 쿼리면 그 안에서 `available`, `slots`, `thinking`, `maxOutputTokens`를 묻는지 봅니다.
- `maxOutputTokens`, `pollIntervalSec`, `poll_interval_sec`가 나오면 프리셋이나 iMessage 연결을 읽는 줄인지
  보고, 맞으면 위의 타입 표대로 고칩니다.
- `runtimeResolved`도 이름은 남고 안의 칸이 줄었습니다. 위 표의 칸을 묻는지 봅니다.
- `/health?full=1`의 `runtime_startup_degradation`에서 `missing_catalog_model_count`,
  `missing_catalog_models`, `disabled_runtime_ids`, `unavailable_assignments`,
  `configured_default_runtime_id`가 빠집니다. 0.89.0은 모델 카탈로그에 없어서 쓰지 못하는 모델을 여기에
  적었습니다. 0.90.0은 그런 단계를 건너뛰거나 설정 파일을 거절합니다. 이 칸으로 경보를 울렸다면, 건너뛴 단계를
  적는 같은 자리의 `steps_passed_over`를 보게 고칩니다 (#62530).
- MCP 도구 `masc_keeper_up`과 `masc_keeper_runtime_assign`의 `runtime_id`는 순서 이름만 받습니다.
  `<계정>.<모델>`을 보내던 스크립트는 그 모델을 부르는 순서의 이름으로 바꿉니다. 대시보드의 배정 요청도
  같습니다. 거절하는 답에 지금 있는 순서의 이름이 나옵니다 (#62526).
- `asyncRequests`가 나오면 `status`나 `completedAt`을 묻는지 봅니다. 묻는다면 0.90.0에서 거절되니
  위의 설명대로 고칩니다 (#62579).
- `dashboardGate`가 나오거나 `/api/v1/dashboard/gate`, `/api/v1/external-activity/gate`,
  `/api/v1/external-activity/mine/gate`를 읽었으면, 승인 요청의 입력을 원문으로
  쓰는지 봅니다. 쓴다면 위의 설명대로 고칩니다 (#62451).
- 모델 설정을 바꾸거나 읽던 스크립트는 아래처럼 고칩니다 (#62416). 대신 쓸 주소와
  `modelSettings`는 0.89.0에도 있습니다.

  | 쓰던 것 | 대신 쓸 것 |
  |---|---|
  | `runtime/config/assignment`, `runtime/config/routing` | `POST /api/v1/runtime/models`. `[runtime.orders]`에 적습니다 |
  | `runtime/config/fusion` | `POST /api/v1/runtime/config/raw`로 `[fusion]`을 고칩니다 |
  | `setup/host-accounts/add`, `setup/host-accounts/unused/check`, `setup/host-accounts/unused/add`, `setup/host-providers/add`, `setup/host-providers/models` | `POST /api/v1/runtime/models/accounts` |
  | `setup/host-accounts/models/<행>`, `setup/host-providers/models/<공급자>` | GraphQL `modelSettings`, `modelConnections`의 `offers`. 칸은 위 표에 있습니다 |
  | `setup/host-accounts/unused/remove` | `POST /api/v1/runtime/models/logins/remove` |
  | `setup/accounts/removal`, `setup/accounts/remove` | `POST /api/v1/runtime/models`의 `disconnect_account`. 모델 화면에서 끊어도 됩니다 |
  | `setup/inventory`, `setup/account-emails` | GraphQL `modelSettings` |
  | `masc runtime-resume`, `runtime/setup/resume` | 모델 화면의 **다시 읽기**나 `masc setup` |
  | `masc runtime-probe`, `runtime/official-client/probe` | 없습니다 |

- **`runtime.toml`을 저장한 답의 `commit`에서 `ignored_legacy_keys`가 없어집니다** (#62300).
  `POST /api/v1/runtime/config/raw`, `POST /api/v1/tui/preferences`, 프롬프트 프리셋 복원의 답입니다. 무시한 옛 키의 이름이 들어 있던
  칸입니다. 0.90.0은 그 키를 무시하지 않고 저장을 거절하므로, 저장이 됐는지로 봅니다.
- 남아 있지만 달라진 주소도 있습니다 (#62416).
  - `/api/v1/runtime/config/raw`의 응답에서 `account_groups`, `account_emails`,
    `model_bindings`가 빠집니다. GraphQL `modelSettings`로 읽습니다.
  - `POST /api/v1/setup/credential`은 `expected_scope_id`를 받지 않습니다. `source_revision`이
    지금 파일의 것이 아니면 키를 거절합니다.
  - `POST /api/v1/setup/host-accounts/login`은 `runtime.toml`에 없는 `integration_id`를
    거절합니다. 새 계정에 로그인할 때는 `service`를 보냅니다.
- `POST /api/v1/runtime/models`의 `disconnect_account`를 부르는 스크립트는 `with_steps`에
  `true`나 `false` 대신, 함께 지워도 되는 단계의 목록을 보냅니다. 예:
  `[{"order": "main", "step": 1}]` (#62202).
- 환경 변수 `MASC_KEEPER_MEMORY_OS_RECALL`과 `MASC_KEEPER_MEMORY_OS_LIBRARIAN`의 값이
  `enabled`나 `disabled`이면 `true`나 `false`로 바꿉니다. 0.90.0은 두 낱말을 잘못된 값으로
  봅니다. `true`와 `false`는 0.89.0도 읽으니 지금 바꿔도 됩니다 (#62329).
- **환경 변수 `MASC_PORT`는 이름이 `MASC_HTTP_PORT`로 바뀌었습니다.** `install.sh`,
  `start-masc.sh`, `scripts/run-local.sh`, `masc-tui`가 모두 새 이름만 읽습니다. 옛
  이름을 남겨 두면 오류 없이 무시되고 작업 공간에 저장된 포트나 8935를 씁니다.
  `start-masc.sh --print-port`는 없어졌습니다 (#62255).

**직접 만든 MCP 클라이언트.** 오래 걸리는 일을 다루는 `tasks/` 메서드를 부르거나, 요청에
`io.modelcontextprotocol/tasks`를 지원한다고 적을 때만 해당합니다 (#62345, #62437).

- `tasks/result`와 `tasks/list`가 없어졌습니다. 부르면 `-32601`로 답합니다. 끝난 일의 결과나 오류는 `tasks/get`의 답에
  들어 있습니다.
- `tools/call`의 `params.task`는 무시합니다. 보통 호출로 실행합니다.
- `tasks/get`과 `tasks/cancel`은 요청에 `io.modelcontextprotocol/tasks`를 지원한다고 적어야
  받습니다. 적지 않으면 `-32021`로 거절합니다.
- `tools/call`에 지원한다고 적으면, 2초 안에 끝나지 않은 호출은 결과 대신 `taskId`를 먼저
  받습니다. 일은 계속되고 결과는 `tasks/get`으로 읽습니다. `taskId`를 다루지 못하는
  클라이언트는 지원한다고 적지 않습니다. 그러면 전처럼 끝난 뒤에 결과를 받습니다. 시간은
  `[transport]`의 `mcp_task_after_sec`로 바꿉니다.

이름은 남지만 값이 달라지는 것도 있습니다. [찾기-0]이 함께 찾습니다.

- 지표 `masc_keeper_event_bus_drain_total`의 `site="background_poll"`은 `site="background"`가 됩니다.
  이 값으로 거른 그래프와 알림을 고칩니다 (#62639).
- **Keeper의 대화를 지우는 호출이 이제 대화 속의 시스템 메시지도 함께 지웁니다.** 도구
  `masc_keeper_clear`와 `POST /api/v1/keepers/<이름>/clear`가 같습니다. `preserve_system_prompt`를 적지
  않고 부르던 스크립트는 오류 없이 더 많이 지웁니다. 전처럼 남기려면 `preserve_system_prompt`를 `true`로
  적습니다. 0.89.0도 이 값을 받으니 지금 고쳐도 됩니다. 시스템 프롬프트는 어느 쪽이든 남습니다 (#62431).
- 그 답에서 `session_record_started`가 없어지고 `writers_kept`가 생깁니다 (#62431).

### 1-2. 고칠 파일 찾기

```sh
# [찾기-1]
: "${BASE:?[준비-1]부터 실행하세요}" "${M:?[준비-1]부터 실행하세요}"
echo '== 1-3 옛 모델 표'
"$NEW" validate-runtime-config --base-path "$BASE"
echo '== 3-1 runtime.toml의 없어진 키'
grep -nE '(^|[^A-Za-z0-9_])(listener_retry_interval_sec|refresh_interval_sec|execution_timeout_sec|execution_trust_timeout_sec|shell_timeout_sec|shell_light_timeout_sec|shell_prewarm_inner_timeout_sec|shell_prewarm_outer_timeout_sec|cache_stale_grace_factor|cache_background_revalidate)[[:space:]"]*=' \
  "$M/config/runtime.toml"
awk '/^[[:space:]]*\[/ { operator = /^[[:space:]]*\[operator\]/ }
  operator && /^[[:space:]]*cache_ttl_sec[[:space:]]*=/ { print FNR ":" $0 }' "$M/config/runtime.toml"
echo '== 3-2 TRPG 테이블 선언'
if [ -d "$M/config/lane-addons" ]; then
  find -L "$M/config/lane-addons" -type f -name '*.toml' \
    -exec grep -nE '^[[:space:]]*manifest_path[[:space:]]*=.*trpg-table' /dev/null {} +
fi
echo '== 3-3 Slack 답변 조건'
awk '/^[[:space:]]*\[/ { slack = /^[[:space:]]*\[slack\]/ }
  slack && /trigger_policy[[:space:]]*=.*user_only/ { print FILENAME ":" FNR ": " $0 }' \
  "$M/config/runtime.toml"
if [ -e "$M/runtime_params.json" ]; then
  jq -r '.. | objects | to_entries[] | select(.key == "slack.trigger_policy") | .value | tojson
    | select(contains("user_only")) | "대시보드에서 저장한 값: \(.)"' "$M/runtime_params.json" ||
    echo '읽지 못했습니다'
fi
echo '== 3-5 Candle 감정사 선언'
if [ -d "$M/config/lane-addons" ]; then
  find -L "$M/config/lane-addons" -type f -name '*.toml' \
    -exec grep -nE '^[[:space:]]*(package|manifest_path)[[:space:]]*=.*candle-appraiser' /dev/null {} +
fi
echo '== 3-6 외부 글 규칙'
python3 - "$M/config/patches" <<'PY'
import os, re, sys

folder = sys.argv[1]
names = sorted(os.listdir(folder)) if os.path.isdir(folder) else []
for path in [os.path.join(folder, name) for name in names if name.endswith(".toml")]:
    with open(path, encoding="utf-8") as f:
        text = re.sub(r"#[^\n]*", "", f.read())
    rules = re.split(r"(?m)^\s*\[\[\s*outside_text\s*\]\]", text)[1:]
    if not rules and "outside_text" in text:
        print("직접 보세요: %s" % path)
    for rule in rules:
        rule = re.split(r"(?m)^\s*\[", rule)[0]
        asks = re.search(r"(?ms)^\s*ask\s*=\s*\[(.*?)\]", rule)
        if not asks:
            print("직접 보세요: %s" % path)
            continue
        found = {name for name in ("writes_outside", "sends_to_network") if name in asks.group(1)}
        if len(found) == 1:
            print("%s만 있음: %s" % (found.pop(), path))
PY
echo '== 3-7 Music Studio 선언'
if [ -d "$M/config/lane-addons" ]; then
  find -L "$M/config/lane-addons" -type f -name '*.toml' \
    -exec grep -nE '^[[:space:]]*manifest_path[[:space:]]*=.*music-studio' /dev/null {} +
fi
echo '== 3-8 masc가 싣는 패키지의 사본'
python3 - "$M/config/lane-addons" <<'PY'
import os, re, sys

HERE = {"trpg-table": "3-2", "candle-appraiser": "3-5", "music-studio": "3-7"}
OURS = {"camera", "operator-quiz", "signal-triggers", "vst-phrase", "webhook", *HERE}
MACHINES = {"dos-machine", "msx-machine"}


def key(text, name):
    top = re.split(r"(?m)^[ \t]*\[", text)[0]
    found = re.search(r'''(?m)^[ \t]*%s[ \t]*=[ \t]*(?:"([^"]*)"|'([^']*)')''' % name, top)
    return found and (found.group(1) or found.group(2))


for folder, _, names in os.walk(sys.argv[1], followlinks=True):
    for path in sorted(os.path.join(folder, n) for n in names if n.endswith(".toml")):
        try:
            with open(path, encoding="utf-8") as f:
                manifest = key(f.read(), "manifest_path")
            if not manifest:
                continue
            with open(os.path.join(folder, manifest), encoding="utf-8") as f:
                text = f.read()
        except (OSError, UnicodeDecodeError) as error:
            print("읽지 못했습니다: %s (%s)" % (path, error))
            continue
        package, host = key(text, "id"), key(text, "runtime") == "host_process"
        if package in OURS or (package in MACHINES and host):
            kind = "" if host else ", 컨테이너"
            step = "1-5" if package == "operator-quiz" and not host else HERE.get(package, "3-8")
            print("%s: %s%s → %s" % (path, package, kind, step))
PY
echo '== 5-3 없어진 프롬프트에 저장한 글'
GONE='^(agent_core\.handoff\..*|keeper\.(recall\.(status|body)\..*|world\.(autonomous_trigger\.since_last|recent_work\.preview))|librarian\.(working_context_input|turn_inputs|continuity|admission_policy|retirement_policy|absorb_.*))$'
if [ -e "$M/prompt_overrides.json" ]; then
  jq -r --arg gone "$GONE" '.overrides[].key | select(test($gone))' "$M/prompt_overrides.json" ||
    echo '읽지 못했습니다'
fi
echo '== 끝'
```

- **「1-3」에 `runtime.toml refused`가 나오면 [1-3](#1-3-모델-설정을-사본에-새로-적기)을 건너뛸 수
  없습니다.** 0.90.0의 검사 도구가 지금 파일을 읽고 한 말입니다. `runtime.toml accepted`가 나오면
  모델 설정은 고칠 것이 없습니다.
- 「1-3」에 `accepted`도 `refused`도 없으면 검사 도구가 돌지 않은 것입니다. 앞에 나온 오류를 풀고
  다시 실행합니다.
- 「3-1」에는 대개 열한 줄이 나옵니다. 0.89.0의 기본 파일에 들어 있던 키입니다. 「1-3」에 나오는
  `no longer used`도 이 키를 말합니다.
- 「3-2」, 「3-3」, 「3-5」, 「3-6」, 「3-7」, 「3-8」, 「5-3」은 나온 것만 해당합니다. 적어 두세요. 3-4와
  3-9는 서버를 멈춘 뒤에 봅니다.
- **「3-8」에 나온 선언은 바꾸지 않으면 0.90.0에서 켜지지 않습니다.** 화살표 뒤의 절에서 바꿉니다.
  폴더 이름이 패키지 이름과 달라도 나오므로, 「3-2」, 「3-5」, 「3-7」에 없던 선언이 여기에만 나올 수
  있습니다.
- `== 끝`이 나오지 않거나, `Permission denied`나 「읽지 못했습니다」가 나오면 확인하지
  못한 것입니다. 풀고 다시 실행합니다.

없어진 키와 같은 일을 하던 환경 변수도 읽지 않습니다. 남아 있어도 서버는 시작합니다
(#62222, #62224, #62490): `MASC_KEEPER_BOOTSTRAP_LISTENER_RETRY_INTERVAL_SEC`,
`MASC_OPERATOR_REFRESH_INTERVAL_S`, `MASC_DASHBOARD_EXECUTION_TIMEOUT_SEC`,
`MASC_DASHBOARD_EXECUTION_TRUST_TIMEOUT_SEC`, `MASC_DASHBOARD_SHELL_TIMEOUT_SEC`,
`MASC_DASHBOARD_SHELL_LIGHT_TIMEOUT_SEC`,
`MASC_DASHBOARD_SHELL_PREWARM_TIMEOUT_SEC`,
`MASC_DASHBOARD_SHELL_PREWARM_OUTER_TIMEOUT_SEC`, `MASC_OPERATOR_CACHE_TTL`,
`MASC_OPERATOR_CACHE_STALE_GRACE_FACTOR`, `MASC_OPERATOR_CACHE_BACKGROUND_REVALIDATE`.

### 1-3. 모델 설정을 사본에 새로 적기

[찾기-1]의 「1-3」에 `runtime.toml refused`가 나왔을 때만 합니다. `runtime.toml`에 아래 가운데
하나라도 있으면 0.90.0은 파일 전체를 거절합니다. 서버는 켜져서 까닭을 보여 주지만, 파일을 고칠 때까지
어느 Keeper도 시작하지 않습니다. 옛 파일을 바꿔 주는 도구는 없습니다 (#62528).

- `[models]`, `[model_sets]`, `[<계정>.<모델>]`, `[runtime.lanes]` 표
- 내부 작업의 `slots`와 `thinking`, 계정의 `model-set`과 `effort`
- `[runtime]`의 `default`와 `spare`, `[runtime.assignments]`에 순서가 아닌 이름
- `[slack_guests]`처럼 아무도 읽지 않는 표
- `[runtime.services.<서비스>.models."<모델>".capabilities]`에 `supports-reasoning-budget`이나
  `thinking-control-format = "no-thinking-control"` (#62300)

옛 모델 표는 세 경우에 생깁니다.

- **0.88.0이나 그 전 버전으로 작업 공간을 만들었을 때.** 그때의 기본 파일이 옛 표로 적혀
  있었습니다.
- **0.89.0의 설정 화면에서 계정이나 서비스를 더했을 때.** 0.89.0을 새로 설치한 사람도
  그렇습니다. `[models.<모델>]`과 `[<계정>.<모델>]`이 생겼습니다.
- **0.89.0의 대시보드나 TUI의 `/lane`으로 레인을 저장했을 때.** 새로 설치한 사람도 그렇습니다.
  Keeper의 레인은 `[runtime.lanes.<이름>]`에, 내부 작업의 레인은 `slots`에 적혔습니다.

Keeper를 모두 순서로 옮겼어도 옛 표는 파일에 남아 있습니다. `[providers.<계정>]` 표는 그대로
읽습니다.

**아직 `runtime.toml`을 고치지 않습니다.** 사본에 적어 두고, 백업한 뒤 [3-1](#3-1-runtimetoml)에서
제자리에 놓습니다. 사본을 고치는 동안에는 서버가 돌아도 됩니다. 그동안 화면에서 설정을 바꾸지
않습니다. 바꾼 것이 사본에 들어가지 않습니다.

```sh
# [옮기기-1]
F="$(realpath "$M/config/runtime.toml")" &&
cp -p "$F" "$F.new"
```

사본은 `runtime.toml` 옆의 `runtime.toml.new`입니다. 이 블록을 다시 실행하면 사본에 적은 것이
사라집니다.

거절한 까닭은 `refused` 뒤에 나옵니다. 옛 표가 있는 파일은 이렇게 나옵니다. 실제로는 한 줄이고,
여기서는 `…`로 줄였습니다.

```text
runtime.toml refused path=…: runtime config parse failed (…):
  slack_guests, models, claude_code, glm-coding: MASC reads no such table, so remove it. If it holds …;
  runtime.lanes: unknown [runtime] key "lanes"; expected default, spare, …;
  runtime.exact_output_lanes.librarian_exact.slots: unknown […] key "slots"; expected …
```

- **`slack_guests`만 나오면** 사본에서 그 표를 지웁니다. 0.88.0의 기본 파일에 있던 표이고, 대신
  적을 것은 없습니다. 같은 줄에 나오는 계정과 모델 적는 법은 이 표와 상관없습니다.
- **`capabilities`만 나오면** 사본에서 `supports-reasoning-budget` 줄을 지우고
  `"no-thinking-control"`을 `"none"`으로 바꿉니다.
- **Fusion 자리만 나오면** 사본에서 파일에 있는 순서의 이름으로 바꿉니다. 서버는 이런 파일로도
  Keeper를 시작하고 로그에 경고를 남깁니다. 그 프리셋은 돌릴 때마다 실패합니다.

  ```text
  [fusion.presets.trio].judge: no order is called "fusion-judge"; the orders are main
  ```

- **옛 표나 키가 나오면** 아래 두 길 가운데 하나로 사본을 새로 적습니다.

  | 길 | 이럴 때 |
  |---|---|
  | [손으로 옮겨 적기](#손으로-옮겨-적기) | 레인을 직접 만들었거나 Keeper마다 모델이 다릅니다 |
  | [기본 파일에서 다시 시작하기](#기본-파일에서-다시-시작하기) | 모델 설정을 거의 고치지 않았습니다 |

까닭은 한 번에 모두 나오지 않습니다. 예를 들어 Fusion 자리는 옛 표를 다 고친 뒤에 나옵니다. 남은
것은 [사본을 검사할 때](#사본을-미리-검사하기) 나옵니다.

#### 손으로 옮겨 적기

`runtime.toml.new`를 편집기로 열어 아래 차례로 고칩니다. 모델과 상관없는 표는 그대로 둡니다.

1. **계정은 그대로 둡니다.** `[providers.<계정>]` 표와 이름을 바꾸지 않습니다. 사람들이 자기
   로그인을 연결해 쓰는 서버에서는 그 연결이 이 이름을 씁니다.
2. **서비스의 이름을 찾습니다.** 순서에 적는 모델 하나를 칸(step)이라고 합니다. 칸에는 계정이
   아니라 서비스를 적습니다.

   | 계정의 `protocol` | 서비스 |
   |---|---|
   | `claude-code` | `claude-code` |
   | `codex-app-server` | `codex` |
   | `acp` | 그 계정의 `driver`. 예: `kimi_code` |
   | 그 밖 | 그 계정의 `catalog-provider`. 없으면 계정 이름 |

3. **옛 표를 하나씩 새로 적고 지웁니다.**

   | 옛 표와 키 | 새로 적는 곳 |
   |---|---|
   | `[runtime.lanes.<이름>]`의 `candidates` | `[runtime.orders.<이름>]`의 `steps`. 이름은 그대로 써도 됩니다 |
   | `candidates`에 같은 모델이 계정마다 있음 | 칸 하나와 `[runtime.services.<서비스>]`의 `accounts` |
   | 여러 계정 가운데 하나만 부르던 후보, 배정, 작업 | 칸의 `accounts = ["<계정>"]`. 적지 않으면 첫 계정부터 차례로 부릅니다 |
   | 레인의 `order = "spread_by_keeper"` | `[runtime.services.<서비스>]`의 `start = "by_keeper"`. 모델 화면에서는 「Keeper마다 나눠서」입니다. 한 서비스의 계정끼리만 나눕니다. Keeper마다 다른 모델로 나누는 순서는 없습니다 |
   | `[models.<모델>]`의 `api-name` | 칸의 `model`. `api-name`이 없으면 표 이름의 `<모델>`을 적습니다 |
   | `reasoning-effort`, `efforts`로 생긴 `<모델>-high` | 칸의 `effort = "high"` |
   | `thinking-support`로 생각을 켜거나 끔 | API 서비스 칸의 `thinking` |
   | `temperature`, `top-p`, `max-tokens`, `keep-alive`, `num-ctx`처럼 요청에 싣는 값 | API 서비스를 부르는 순서에서 칸의 같은 이름 키. 공식 클라이언트의 칸과 `verifier_exact` 밖의 작업은 받지 않으니 뺍니다 |
   | 카탈로그보다 줄여 적은 `max-context` | `[runtime.orders.<순서>]`의 `max-context` |
   | `[<계정>.<모델>]`의 `max-concurrent` | `[providers.<계정>]`의 `max-concurrent`. 그 계정의 모델을 모두 합친 수입니다 |
   | 내부 작업과 Add-on 작업의 `slots`, `thinking` | 그 표의 `steps`. 적지 않으면 기본 순서를 따릅니다. Add-on 작업의 표는 비어도 남깁니다 |
   | `[runtime.media]`의 런타임 이름 | 칸 하나. 예: `vision_reader = { service = "codex", model = "gpt-6.2-sol" }` |
   | `acp` 계정의 `effort` | 칸의 `effort` |
   | `[models]`, `[<계정>.<모델>]`, `[model_sets]`의 나머지, 계정의 `model-set`, `[slack_guests]` | 적지 않습니다 |

   모델의 크기, 도구, 가격은 서버에 든 카탈로그가 압니다. 카탈로그에 없는 모델만
   [서비스의 모델 표](models.md#a-model-the-catalog-does-not-know)로 옮깁니다. 이때
   `max-prompt-bytes`와 `supports-reasoning-budget`은 빼고, `thinking-control-format`의
   `"no-thinking-control"`은 `"none"`으로 적습니다 (#62300). 옛 키의 뜻은
   [0.89.0의 참고서](https://github.com/jeong-sik/masc/blob/v0.89.0/docs/RUNTIME-TOML-REFERENCE.md)에
   있습니다.

4. **이름을 부르는 곳을 봅니다.** `[runtime]`의 `default`와 `spare`, `[runtime.assignments]`,
   `[fusion.presets]`의 자리에는 순서 이름만 적습니다. 레인 이름을 그대로 순서 이름으로 썼다면
   고치지 않아도 됩니다. 0.89.0에서 이미 만든 순서가 있으면 그 이름을 적고 레인은 지웁니다.
   `<계정>.<모델>`을 적은 곳은 칸이 하나인 순서를 만들어 그 이름을 적습니다. 그 서비스에 계정이
   둘 이상이면 칸에 `accounts = ["<계정>"]`도 적습니다. Fusion 자리는
   `panel`, `judge`, `[[fusion.presets.<프리셋>.judges]]`의 `model`입니다. 0.88.0의 기본
   파일은 여기에 `<계정>.<모델>`과 레인 `fusion-judge`를 적었습니다.
5. **빠진 것을 더합니다.**
   - 칸이 부르는 서비스에 켜진 계정이 둘 이상이면 `[runtime.services.<서비스>]`의
     `accounts`에 부를 차례를 적습니다. **칸에 `accounts`가 없으면 그 계정을 모두 부릅니다.** 두 번째
     계정만 쓰던 Keeper도 첫 계정으로 답하게 되고, 검사는 이것을 거절하지 않습니다.
   - 내부 작업이 부르는 계정에는 공식 클라이언트면 `max-concurrent`, API면
     `exact-body-timeout-s`가 있어야 합니다.
   - 표가 없는 내부 작업은 기본 순서로 돕니다. 「Candle 보상」과 「함께 쓰는 기억 정리」를
     쓰지 않으면 `[runtime.exact_output_lanes.candle_appraiser]`와
     `[runtime.exact_output_lanes.workspace_memory_curator]`에 `enabled = false`를 적습니다.

모델에 관한 부분만 보면 이렇게 바뀝니다. 옮기기 전입니다.

```text
[providers.claude_code]
protocol = "claude-code"
command = "claude"

[models.claude-code-opus-5-5]
api-name = "claude-opus-5-5"
max-context = 1000000
tools-support = true
efforts = ["low", "medium", "high", "xhigh", "max"]

[claude_code.claude-code-opus-5-5]
max-concurrent = 2

[providers.glm-coding]
protocol = "openai-compatible-http"
endpoint = "https://api.z.ai/api/coding/paas/v4"
exact-body-timeout-s = 1200.0

[providers.glm-coding.credentials]
type = "env"
key = "ZAI_API_KEY"

[models.glm-5-4]
api-name = "glm-5.4"
max-context = 1000000
tools-support = true

[glm-coding.glm-5-4]
max-concurrent = 4

[runtime]
default = "coding"

[runtime.lanes.coding]
candidates = ["claude_code.claude-code-opus-5-5-high", "glm-coding.glm-5-4"]

[runtime.exact_output_lanes.librarian_exact]
slots = ["glm-coding.glm-5-4"]
max_output_tokens = 8192

[runtime.assignments]
scout = "glm-coding.glm-5-4"
```

옮긴 뒤입니다. `scout`는 모델 하나를 바로 불렀으므로 칸이 하나인 순서 `glm`을 만들었습니다.

```toml
[providers.claude_code]
protocol = "claude-code"
command = "claude"
max-concurrent = 2

[providers.glm-coding]
protocol = "openai-compatible-http"
endpoint = "https://api.z.ai/api/coding/paas/v4"
exact-body-timeout-s = 1200.0
max-concurrent = 4

[providers.glm-coding.credentials]
type = "env"
key = "ZAI_API_KEY"

[runtime]
default = "coding"

[runtime.orders.coding]
steps = [
  { service = "claude-code", model = "claude-opus-5-5", effort = "high" },
  { service = "glm-coding", model = "glm-5.4" },
]

[runtime.orders.glm]
steps = [{ service = "glm-coding", model = "glm-5.4" }]

[runtime.exact_output_lanes.librarian_exact]
steps = [{ service = "glm-coding", model = "glm-5.4" }]
max_output_tokens = 8192

[runtime.exact_output_lanes.candle_appraiser]
enabled = false

[runtime.exact_output_lanes.workspace_memory_curator]
enabled = false

[runtime.assignments]
scout = "glm"
```

다 적었으면 [사본을 미리 검사합니다](#사본을-미리-검사하기).

#### 기본 파일에서 다시 시작하기

0.90.0의 기본 파일을 사본으로 쓰고, 모델은 서버를 시작한 뒤에 화면에서 고칩니다. 이 컴퓨터에
있는 로그인은 그대로 씁니다.

1. 기본 파일을 받아 `runtime.toml.new`에 씁니다. `runtime.toml`은 아직 그대로입니다.

   `FROM`에는 작업 공간을 처음 만든 버전의 태그를 적습니다. 모르면 `v0.88.0`으로 둡니다. 마지막
   줄이 지금 파일과 `FROM`의 기본 파일이 다른 곳을 표 이름과 함께 보여 줍니다. `FROM`이 실제와
   다르면 그 버전들 사이에 바뀐 기본값도 섞여 나옵니다.

   ```sh
   # [새로-1]
   FROM=v0.88.0
   RAW=https://raw.githubusercontent.com/jeong-sik/masc
   F="$(realpath "$M/config/runtime.toml")" &&
   curl -fsSL -o "$TOOLS/runtime-new.toml" "$RAW/$TAG/config/runtime.toml" &&
   curl -fsSL -o "$TOOLS/runtime-from.toml" "$RAW/$FROM/config/runtime.toml" &&
   cp -p "$F" "$F.new" &&
   cat "$TOOLS/runtime-new.toml" > "$F.new" &&
   diff -U0 -F '^\[' "$TOOLS/runtime-from.toml" "$F"
   ```

   이 블록을 다시 실행하면 사본에 옮겨 적은 것이 사라집니다.

2. `+`로 시작하는 줄이 쓰던 값입니다. 그 가운데 **모델과 상관없는 것**을 사본의 같은
   표에 옮겨 적습니다. 빠뜨리면 기본값으로 돌아갑니다. `[voice]`나 `[[media_readers]]`처럼
   기본 파일에 없던 표는 통째로 옮깁니다. `[slack_guests]`는 옮기지 않습니다. 모델을 정하는
   표(`[providers]`, `[models]`, `[model_sets]`, `[runtime]`과 그 아래 표,
   `[<계정>.<모델>]`)는 아래 넷을 빼고 옮기지 않습니다.
   - 직접 고친 Fusion 프리셋은 옮기고, 모델 자리에 순서 이름 `main`을 적습니다.
   - Add-on 작업의 `[runtime.addon_exact_lanes]` 표는 `slots`와 `thinking`을 빼고 옮깁니다.
     그러면 기본 순서를 따릅니다. 남는 키가 없어도 표 이름은 적습니다. 표가 없으면 그
     작업은 돌지 않습니다.
   - 사람들이 자기 계정으로 쓰는 모델을 적은 `[runtime.services.<서비스>.models."<이름>"]`
     표는 그대로 옮깁니다.
   - 사람들이 자기 로그인이나 API 키를 연결해 쓰는 서버라면, 그 서비스의
     `[providers.<이름>]` 표와 딸린 표를 옛 파일에서 이름 그대로 옮기고 `model-set` 줄은
     뺍니다. `[providers.glm-coding]`에는 `max-concurrent = 4`를 더합니다. 그 계정을
     동시에 부르는 수입니다. 0.88.0 기본 파일이 모델마다 적던 값이니, 고쳐 썼다면 그 값을
     적습니다. 그 표의 `admission-priority-run-limit`는 이 값이 있어야 해서, 없으면 3-1의
     검사가 파일을 거절합니다. Claude Code와 Codex는 사본에 이미 있으니
     `[providers.claude-code]`와 `[providers.codex]`의 이름만 옛 이름으로 바꿉니다. 0.88.0
     기본 파일에서는 `claude_code`와 `codex_subscription`이었습니다. 옛 이름이 없으면 그
     사람들의 계정으로 도는 Keeper가 답하지 못합니다.

#### 사본을 미리 검사하기

서버를 멈추기 전에 사본을 검사합니다. 까닭이 여러 번에 나누어 나와도 그동안 서버는 돕니다.

```sh
# [옮기기-검사]
mkdir -p "$TOOLS/copy/.masc/config" &&
cp -p "$(realpath "$M/config/runtime.toml").new" "$TOOLS/copy/.masc/config/runtime.toml" &&
"$NEW" validate-runtime-config --base-path "$TOOLS/copy"
```

`refused`가 나오면 사본 `runtime.toml.new`를 고치고 다시 실행합니다. `accepted`가 나오면 다음으로
갑니다.

### 1-4. 다른 서버로 설정을 옮길 계획이 있을 때

**0.89.0에서 내보낸 설정 파일은 0.90.0에서 열리지 않습니다.** 비밀값을 따로 담던 파일도
없어졌습니다 (#62205). 옮길 계획이 있으면 이 서버를 먼저 0.90.0으로 올리고 5-4에서 다시
내보냅니다. 이미 내보낸 파일은 가져올 서버가 0.89.0일 때만 씁니다.

### 1-5. 멈추기 전에 끝낼 일

- **승인 요청에 답합니다.** 비밀값이 든 호출이 승인을 기다리는 동안 올리면 같은 호출을 한
  번 더 물을 수 있습니다 (#62299).
- **파일이 붙은 Slack·Discord 요청이 끝나기를 기다리거나 취소합니다.** 0.90.0은 옛 버전이 줄에 넣은 이런
  요청(Discord는 `discord_image`)을 읽지 못합니다. 답하기 전에 올리면 그 요청은 채널에
  아무 말 없이 실패하고, 보낸 사람이 다시 보내야 합니다 (#62305).
- **팀이나 한 모델을 고정한 플러그인에 맡긴 의뢰를 끝냅니다.** 플러그인도 새 버전으로 바꾸고
  검수자를 다시 배정해야 해서([5-6](#5-6-알아둘-것)), 하던 검수가 멈춥니다.
- **열린 Candle 정산이 없을 때 멈춥니다.** [3-5](#3-5-candle-감정사)를 해야 할 때만
  해당합니다. 감정사의 이름이 바뀌면 열려 있던 정산은 이어지지 않습니다 (#62377). 아래
  명령에 목표 ID가 나오면 그 정산이 아직 열려 있는 것입니다. `== 끝`만 나올 때까지
  기다립니다. 기한을 읽지 못해 실패로 끝난 정산(`payout_failed`)은 기다려도 이어지지 않으므로
  나오지 않습니다.

  ```sh
  # [찾기-2]
  if [ -e "${M:?[준비-1]부터 실행하세요}/candle-ledger.jsonl" ]; then
    jq -rs 'reduce .[] as $row ({};
        if $row.kind == "payout_owed" then .[$row.goal_id] = true
        elif ($row.kind | IN("paid", "unattributed", "payout_failed")) then del(.[$row.goal_id])
        else . end) | keys[]' "$M/candle-ledger.jsonl" || echo '읽지 못했습니다'
  fi
  echo '== 끝'
  ```

- **TRPG 테이블이 낭독을 기다리지 않을 때 멈춥니다.** [3-2](#3-2-trpg-테이블)를 해야 할 때만
  해당합니다. 기다리는 중에 올리면 「낭독이 거절됐습니다」 질문이 한 번 옵니다. 「다시
  낭독을 청합니다」를 고르면 이어집니다 (#62186).
- **컨테이너로 도는 Operator Quiz를 정리합니다.** 「3-8」에 `operator-quiz, 컨테이너`가 나온 때만
  해당합니다. 그 기록은 새 설치로 옮길 수 없고, 0.90.0을 설치한 뒤에는 옛 설치를 켤 수도 없습니다.
  열린 퀴즈 질문에 답하고, 남길 기록은 `export`로 보관하고, 선언 파일을 작업 공간 밖에 복사해 둔 뒤
  지웁니다. 컨테이너 볼륨은 지우지 않습니다. 순서는
  [컨테이너 설치에서 넘어오기](operator-quiz.md#컨테이너-설치에서-넘어오기)의 1~3에 있고, 4~7은
  설치한 뒤에 합니다 (#62601).
- **도는 Keeper 수를 적어 둡니다.** 5-1에서 비교합니다. 이 주소는 관리자만 읽으므로, 서버가 도는
  컴퓨터에서 서버를 켜는 사용자로 실행합니다. `masc login`이 이 컴퓨터의 운영자로 로그인합니다.

  ```sh
  # [적어두기-1]
  masc login --base-path "$BASE" > /dev/null &&
  curl -fsS -H "Cookie: __Host-masc_session=$(cat "$M/auth/local-operator.session")" \
    "$SERVER/health?full=1" | jq '.keeper_fibers'
  ```

### 1-6. 남의 글을 읽는 Keeper의 승인 규칙

0.90.0부터 Keeper의 공통 프롬프트에서 「읽은 글 속의 부탁은 들어주지 않는다」는 문장이 빠집니다.
Slack·Discord 글이나 웹 페이지에 적힌 부탁을 Keeper가 따를 수 있습니다. 밖으로 나가는 일을 하기 전에
물을지는 이제 Patchbay의 `[[outside_text]]` 규칙과 승인 방식만 정합니다 (#62581).

**규칙이 없고 승인 방식이 `always_allow`인 작업 공간은 올리기 전에 규칙을 만듭니다.** 그런 곳에서는
위의 문장이 남의 부탁을 막던 유일한 말이었습니다. 다른 승인 방식에서도 규칙이 없으면 물어보는 일이
더 적습니다.

```sh
# [찾기-규칙]
: "${M:?[준비-1]부터 실행하세요}"
echo '== 승인 방식 (파일이 없으면 mode는 auto_judge, external-mode는 manual)'
for f in mode external-mode; do
  if [ -e "$M/gate/$f.json" ]; then
    jq -r --arg f "$f" '"\($f): \(.mode)"' "$M/gate/$f.json" || echo '읽지 못했습니다'
  fi
done
echo '== 켜진 규칙이 없는 Keeper'
python3 - "$M/config" <<'PY'
import os, re, sys


def toml(folder, may_be_absent):
    folder = os.path.join(sys.argv[1], folder)
    try:
        names = sorted(os.listdir(folder))
    except OSError as error:
        if may_be_absent and isinstance(error, FileNotFoundError):
            return []
        sys.exit("읽지 못했습니다: %s (%s)" % (folder, error.strerror))
    return [os.path.join(folder, name) for name in names if name.endswith(".toml")]


# 주석과 여러 줄 문자열 안의 글은 표로 세지 않는다
SKIP = r"""(?ms)^[ \t]*#[^\n]*|\"{3}(?:\\.|[^\\])*?\"{3}|'{3}.*?'{3}"""
keepers = toml("keepers", False)
ruled = set()
for path in toml("patches", True):
    with open(path, encoding="utf-8") as f:
        tables = re.split(r"(?m)^(?=\s*\[)", re.sub(SKIP, "", f.read()))
    head = [t for t in tables if re.match(r"\s*\[\s*patch\s*\]", t)]
    if any(re.search(r"(?m)^\s*enabled\s*=\s*false", t) for t in head):
        continue
    for table in tables:
        if re.match(r"\s*\[\[\s*outside_text\s*\]\]", table):
            ruled.update(re.findall(r"""(?m)^\s*keeper\s*=\s*["']([^"']+)["']""", table))
for path in keepers:
    name = os.path.basename(path)[: -len(".toml")]
    if name not in ruled:
        print(name)
PY
echo '== 끝'
```

「읽지 못했습니다」나 오류가 나오면 확인하지 못한 것입니다. 이름이 나오지 않아도 규칙이 모두 있다는 뜻이
아닙니다. 풀고 다시 실행합니다.

나온 이름 가운데 Slack·Discord의 글이나 웹 페이지를 읽는 Keeper에 규칙을 만듭니다. 규칙이 있는 Keeper도
어느 글과 어느 일을 묻는지는 직접 봅니다. 구성원이 만든 개인 Keeper는 나오지 않습니다.

0.89.0의 대시보드에서 지금 만들 수 있습니다. **Patchbay → Rack**의 프리셋에서 「다른 사람이 쓴 글을 읽은
뒤의 도구 승인」을 고르고, 실제 Keeper를 놓고, 패치를 켜서 저장합니다. 저장된 규칙은 이런
모양입니다.

```toml
[patch]
name = "다른 사람이 쓴 글을 읽은 뒤의 도구 승인"
enabled = true
operator_authority = true

[[outside_text]]
keeper = "<Keeper 이름>"
writers = ["linked_person", "guest", "stranger", "bot", "web", "addon_outside"]
ask = ["posts_elsewhere", "hands_off", "persists", "writes_outside", "sends_to_network", "runs_code"]
```

- 이 규칙은 승인 방식이 `always_allow`여도 묻습니다. 이때는 판정 모델이 먼저 보고, 손님이 직접 시킨
  일은 사람이 봅니다.
- 읽은 대화에 바로 다는 답은 묻지 않습니다. 그것도 물으려면 `ask`에 `"answers_here"`를 더하는데,
  **0.90.0으로 올린 뒤에 [5-6](#5-6-알아둘-것)에서 더합니다.** 0.89.0은 이 값을 모릅니다. 화면에서는
  저장을 거절하고, 파일에 직접 적으면 승인 규칙 전체를 읽지 못합니다.
- `writers`에 `"unknown"`을 더하면 규칙을 켜기 전의 대화 때문에 거의 모든 일을 묻습니다.

### 1-7. 신호 다리 찾기

UDP, MQTT, 소리, 크론 같은 신호를 Patchbay로 보내려고 대시보드가 준 `python3
addons/signal-triggers/…` 명령을 띄워 둔 때만 합니다. 0.90.0에는 그 Python 파일이 없어 5-5에서 바꿉니다.

**서버를 멈추기 전에 찾아 둡니다.** 서버가 멈춘 동안 신호를 보내지 못한 다리는 스스로 끝날 수 있어,
나중에는 `ps`에 나오지 않습니다. **다리를 띄운 컴퓨터마다** 찾습니다. masc 서버와 다른 컴퓨터일 수
있습니다.

```sh
# [찾기-다리]
SCRIPTS=/path/to/scripts-and-services
BRIDGE='(signal-triggers|(^|[^A-Za-z0-9_.-])(hub|bridge)\.py)'
{
  echo '== 도는 다리'
  ps -axww -o pid,args | grep -E "$BRIDGE" | grep -vE 'grep|masc-addon-worker[^ ]* signal-triggers'
  echo '== 다시 켤 때 띄우는 곳'
  crontab -l 2>/dev/null | grep -E "$BRIDGE"
  grep -rnE "$BRIDGE" "$SCRIPTS"
  echo '== 끝'
} | sed -E -e 's/(--(secret|mqtt-password|http-call-token|sse-token)[ =])[^ ]+/\1…/g' \
  -e 's/([A-Z_]*(SECRET|PASSWORD|TOKEN)=)[^ ]+/\1…/g'
```

- 나온 명령줄과, 그 다리가 쓰는 웹훅 키가 어디 있는지 적어 둡니다. `--config`에 쓰는 파일이 있으면 그
  파일의 자리도 적습니다. `--config -`이면 연결이 명령줄에 나오지 않으니, 그때 붙여 넣은 연결 목록도 적어
  둡니다.
- 이름이 같은 다른 프로그램의 `hub.py`나 `bridge.py`가 섞일 수 있습니다. masc의 것만 적습니다.
- 다른 사용자의 `crontab`은 보지 않습니다. 그 사용자로 한 번 더 실행합니다.
- 알려진 옵션과 환경 변수의 비밀값은 가리지만 모두 가리지는 못합니다. 빈칸이 든 값이나 서비스 파일에
  따로 적은 값은 그대로 나올 수 있습니다. 출력을 공유하지 않습니다.

## 2. 멈추고 백업하기

```sh
# [멈추기-1]
masc stop --base-path "$BASE"
```

0으로 끝나야 이 작업 공간을 잡고 있는 서버가 없다는 뜻입니다. 1이면 마지막 줄에
나온 프로세스를 먼저 확인합니다. 같은 작업 공간을 쓰는 다른 MASC 프로세스도 모두
멈춥니다.

**백업하기 전에, `keepers`나 그 바로 아래에 링크가 있으면 실제 폴더로 바꿉니다.** 서버는
이 링크를 따라가지만 `validate-stores`는 거절합니다. 그대로 두면 4단계를 통과할 수 없고,
그 안의 다른 거절도 보이지 않습니다. 링크가 가리키던 원래 폴더는 지우지 않습니다.
되돌아가도 링크가 아니라 보통 폴더로 남습니다. 복사할 여유가 없으면 링크 대신 그 자리에
볼륨을 마운트합니다. `.masc` 자체가 링크이면 아래 명령을 실행하기 전에 지금 실제 폴더로
바꾸거나 마운트합니다.

```sh
# [고치기-링크]
real_copy() {
  new="$1.masc-copy"
  old="$1.masc-link"
  if [ -L "$old" ]; then
    if [ -e "$1" ]; then rm "$old" && echo "$1"; else mv "$old" "$1"; fi
  fi
  [ -L "$1" ] || return 0
  rm -rf "$new"
  if [ -d "$1" ]; then mkdir "$new" && cp -Rp "$1/." "$new/"; else cp -p "$1" "$new"; fi &&
  mv "$1" "$old" && mv "$new" "$1" && rm "$old" && echo "$1"
}
real_copy "$M/keepers"
find "$M/keepers" -mindepth 1 -maxdepth 1 -type l |
  while IFS= read -r p; do real_copy "${p%.masc-link}"; done
echo '== 남은 링크'
find "$M/keepers" -maxdepth 1 -type l
```

「남은 링크」 아래에 아무것도 나오지 않아야 합니다. 링크나 오류가 나오거나 중간에
끊겼으면, 오류를 풀고 이 블록을 **다시 실행합니다.** 복사에 실패한 링크는 그대로 남아
있고, 바꾸다가 끊긴 링크는 이름 끝에 `.masc-link`가 붙어 있습니다. 다시 실행하면 이어서
끝냅니다.

백업은 두 부분입니다. 먼저 `.masc`의 안을 담습니다. `.masc`가 다른 디스크로 가는
링크여도 그 안을 담습니다.

```sh
# [백업-1]
BACKUP="${BASE:?[준비-1]부터 실행하세요}/masc-0.89.0-backup.tar"
R="$(cd "${M:?[준비-1]부터 실행하세요}" && pwd -P)" &&
(umask 077 && tar -C "$R" -cf "$BACKUP" . && tar -tf "$BACKUP" > "$BACKUP.list") &&
ls -l "$BACKUP" &&
find "$R/keepers" -mindepth 1 -maxdepth 1 -type d | while IFS= read -r d; do
  k="$(basename "$d")"
  echo "$k 파일=$(find "$d" ! -type d | wc -l) 백업=$(grep -c "^\./keepers/$k/.*[^/]\$" "$BACKUP.list")"
done
```

Keeper마다 두 숫자가 같아야 합니다. 디스크 여유가 모자라면 `BACKUP`을 다른 디스크로
바꿉니다.

`tar`는 링크만 담고 링크가 가리키는 내용은 담지 않습니다. `.masc` 밖을 가리키는 링크와
끊어진 링크가 있는지 찾습니다.

```sh
# [백업-2]
LINKED="${BACKUP%.tar}-linked.txt"
: "${BASE:?[준비-1]부터 실행하세요}" "${R:?[백업-1]부터 실행하세요}" "${BACKUP:?[백업-1]부터 실행하세요}" &&
python3 - "$R" > "$LINKED" <<'PY'
import os, sys

root = os.path.realpath(sys.argv[1])
todo, kept = [root], []


def inside(path, top):
    return path == top or path.startswith(top.rstrip("/") + "/")


while todo:
    for here, dirs, files in os.walk(todo.pop()):
        if here == root:
            dirs[:] = [name for name in dirs if name != "playground"]
        for name in dirs + files:
            link = os.path.join(here, name)
            target = os.path.realpath(link)
            if not os.path.islink(link) or (inside(target, root) and os.path.exists(target)):
                continue
            said = f"{link} -> {target}"
            if inside(root, target) or not (os.path.isdir(target) or os.path.isfile(target)):
                print("담지 않음:", said, file=sys.stderr)
                continue
            print(said, file=sys.stderr)
            if not any(inside(target, top) for top in kept):
                kept = [top for top in kept if not inside(top, target)] + [target]
                todo.append(target)
for target in kept:
    print(target)
PY
cat "$LINKED"
```

아무것도 나오지 않으면 그런 링크가 없는 것이니 [백업-3]은 건너뜁니다. 나왔으면 다음을
봅니다.

- `->`가 있는 줄은 찾은 링크와 그것이 가리키는 곳입니다.
- `담지 않음`은 끊어진 링크이거나 이 작업 공간을 담은 폴더를 가리키는 링크입니다. 그 안에
  기록이 있어야 한다면 먼저 고치고 [백업-1]부터 다시 합니다.
- [고치기-링크]로 옮긴 폴더 안의 **상대 링크**는 옮기면서 끊어질 수 있습니다. 원래
  폴더에서 그 링크가 가리키던 곳을 찾아 `ln -sfn <절대 경로> <링크>`로 다시 만듭니다.
- 마지막에 나온 경로가 백업할 목록입니다. masc의 기록이나 설정이 아닌 것은 `$LINKED`
  파일에서 줄을 지웁니다. 되돌릴 때 그 내용이 통째로 옛것으로 바뀝니다.
- Keeper의 작업 폴더인 `playground` 안의 링크는 보지 않습니다.

```sh
# [백업-3]
: "${BACKUP:?[백업-1]부터 실행하세요}" "${LINKED:?[백업-2]부터 실행하세요}" &&
if [ -s "$LINKED" ]; then
  (umask 077 && sed 's#^/##' "$LINKED" | tar -C / -cf "${BACKUP%.tar}-linked.tar" -T -) &&
  tar -tf "${BACKUP%.tar}-linked.tar" | grep -c '[^/]$'
fi
```

나온 숫자는 백업된 파일 수입니다. 0이거나 오류가 있으면 진행하지 않습니다.

`.masc` 밖에 있는 계정 저장소도 **지금 함께** 복사합니다. 계정 서버를 따로 설정하지
않았어도 서버를 처음 켤 때 생깁니다. 서버를 켜는 사용자로 실행합니다.

```sh
# [백업-4]
: "${BASE:?[준비-1]부터 실행하세요}" "${BACKUP:?[백업-1]부터 실행하세요}" &&
python3 - "$BASE" "${BACKUP%.tar}-accounts.jsonl" <<'PY'
import hashlib, json, os, sys

base, copy = os.path.realpath(sys.argv[1]), sys.argv[2]
if not os.path.exists(os.path.join(base, ".masc/auth/authz.jsonl")):
    sys.exit("계정 기록이 없습니다: 복사할 것이 없습니다")
home = os.environ.get("XDG_CONFIG_HOME", "")
home = home if os.path.isabs(home) else os.path.expanduser("~/.config")
name = "authz-install-%s.json" % hashlib.sha256(os.fsencode(base)).hexdigest()[:16]
record = os.path.join(home, "masc", name)


def save(path, data):
    with open(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "wb") as f:
        f.write(data)


try:
    with open(record, "rb") as f:
        found = f.read()
    store = json.loads(found)["external_store"]
    with open(store, "rb") as f:
        save(copy, f.read())
    save(copy + ".record", found)
    save(copy + ".paths", os.fsencode("%s\n%s\n" % (store, record)))
except (OSError, ValueError, KeyError) as error:
    sys.exit("복사하지 못했습니다: %s" % error)
print("복사했습니다: %s" % store)
PY
```

`복사했습니다`가 나와야 합니다. 「계정 기록이 없습니다」가 나오면 넘어갑니다. 「복사하지
못했습니다」가 나오면 서버를 켜는 사용자와 `XDG_CONFIG_HOME`이 맞는지 보고 다시
실행합니다.

[백업-1]과 [백업-4]는 전에 만든 백업을 덮어씁니다. 아래에서 설정을 고쳤거나 0.90.0을 켰다면,
되돌리기를 끝내기 전에는 다시 실행하지 않습니다. 0.89.0의 백업이 없어집니다.

백업에는 자격 증명이 들어 있습니다. 공유 폴더에 두지 마세요. 되돌아가려면 이 백업들이
모두 있어야 하고, 백업한 때와 같은 경로와 같은 사용자여야 합니다.

## 3. 설정 고치기

**서버: 멈춤.** 고치거나 지우기 전의 파일은 방금 만든 백업에 있습니다.

### 3-1. `runtime.toml`

**새로 적은 모델 설정.** [1-3](#1-3-모델-설정을-사본에-새로-적기)을 했을 때만 합니다. 2단계의
백업을 모두 끝낸 뒤에 사본을 제자리에 놓고 검사합니다. 옛 파일은 `.before-orders`를 붙인
이름으로 옆에도 남습니다.

```sh
# [옮기기-2]
: "${BACKUP:?[백업-1]부터 실행하세요}" && test -s "$BACKUP" &&
F="$(realpath "$M/config/runtime.toml")" &&
if [ -e "$F.new" ]; then
  { [ "$F" -ef "$F.before-orders" ] || ln "$F" "$F.before-orders"; } &&
  mv -f "$F.new" "$F"
elif [ -e "$F.before-orders" ]; then
  echo '새 사본(.new)이 없습니다. 이미 제자리에 놓은 것으로 보고 검사만 합니다.'
else
  echo '사본이 없습니다. [옮기기-1]부터 실행하세요.' >&2
  false
fi &&
"$NEW" validate-runtime-config --base-path "$BASE"
```

- `accepted`가 나오면 됐습니다. 그 전에 끊겼으면 이 블록을 **다시 실행합니다.** 남은 것부터 이어서
  하고 검사까지 합니다.
- 사본을 놓은 적이 없는데 「이미 제자리에 놓은 것으로 보고」가 나오면, 전에 남긴 `.before-orders`가 있는
  것입니다. 그 파일을 다른 이름으로 옮기고 [옮기기-1]이나 [새로-1]부터 합니다.
- `refused`가 나오면 이제 `runtime.toml`을 바로 고치고 이 블록을 다시 실행합니다. `accepted`가
  나올 때까지 되풀이합니다.
- `ln`이 `File exists`로 끝나면 아무것도 바뀌지 않은 것입니다. 사본을 이미 제자리에 놓은 뒤에
  [옮기기-1]이나 [새로-1]을 또 실행했다면 `runtime.toml.new`를 지우고 다시 실행합니다. 아니라면 전에
  남긴 `.before-orders` 파일을 다른 이름으로 옮기고 다시 실행합니다.

**없어진 키.** 0.90.0은 아래 열한 개를 쓰지 않고, 남아 있으면 시작할 때마다 키마다 경고를 로그에
남깁니다 (#62222, #62224, #62353, #62490). 지우지 않아도 됩니다. 지우면 경고가 없어집니다. 값을 옮길
곳은 없습니다. 이 키가 조절하던 배경 갱신과 캐시가 없어졌습니다.

| 표 | 지울 수 있는 키 |
|---|---|
| `[bootstrap]` | `listener_retry_interval_sec` |
| `[operator]` | `refresh_interval_sec`, `cache_ttl_sec`, `cache_stale_grace_factor`, `cache_background_revalidate` |
| `[dashboard]` | `execution_timeout_sec`, `execution_trust_timeout_sec`, `shell_timeout_sec`, `shell_light_timeout_sec`, `shell_prewarm_inner_timeout_sec`, `shell_prewarm_outer_timeout_sec` |

`[memory_os]`에 `judge`를 직접 적었다면 그것도 경고가 나옵니다. 그 줄은 손으로 지웁니다 (#62528).
그 밖의 모르는 키는 전처럼 거절합니다. 이름을 잘못 적은 키가 있으면 4단계의 검사가 알려 줍니다.

`[web_search]`의 `cache_ttl_sec`는 지금도 쓰는 키이니 지우지 않습니다. 아래 명령도 그대로 둡니다.

아래 명령이 열한 개를 지웁니다.

```sh
# [고치기-키]
python3 - "$M/config/runtime.toml" <<'PY'
import os, re, shutil, sys

GONE = {
    "bootstrap": {"listener_retry_interval_sec"},
    "operator": {"refresh_interval_sec", "cache_ttl_sec", "cache_stale_grace_factor",
                 "cache_background_revalidate"},
    "dashboard": {"execution_timeout_sec", "execution_trust_timeout_sec", "shell_timeout_sec",
                  "shell_light_timeout_sec", "shell_prewarm_inner_timeout_sec",
                  "shell_prewarm_outer_timeout_sec"},
}
path = os.path.realpath(sys.argv[1])
with open(path, encoding="utf-8", newline="") as f:
    lines = f.read().splitlines(keepends=True)
table, kept, dropped = "", [], []
for number, line in enumerate(lines, 1):
    header = re.match(r"\s*\[\s*([^\[\]]+?)\s*\]\s*(#.*)?$", line)
    if header or re.match(r"\s*\[\[", line):
        table = header.group(1) if header else ""
    key = re.match(r"\s*([A-Za-z0-9_-]+)\s*=", line)
    if key and key.group(1) in GONE.get(table, ()):
        dropped.append("%d: %s" % (number, line.strip()))
    else:
        kept.append(line)
if dropped:
    new = path + ".masc-new"
    with open(new, "w", encoding="utf-8", newline="") as f:
        f.writelines(kept)
        f.flush()
        os.fsync(f.fileno())
    shutil.copymode(path, new)
    os.replace(new, path)
print("\n".join(dropped))
print("지운 줄: %d" % len(dropped))
PY
```

지운 줄이 모두 나옵니다. 다시 실행하면 0이 나오고 파일은 그대로입니다. 1-3에서 기본 파일로 다시
시작했어도 0이 나옵니다. 지운 키를 설명하던 주석은 남습니다. 이 명령은 위의 표 이름으로 적힌
것만 지웁니다. 표를 다르게 적은 파일(예: `dashboard = { … }`)에서는 남을 수 있고, 그러면
4단계의 검사가 경고로 그 키를 알려 줍니다. 손으로 지우거나 그대로 둡니다.

### 3-2. TRPG 테이블

[찾기-1]의 「3-2」에 출력이 있거나 「3-8」에 `→ 3-2`로 끝나는 줄이 있을 때만 합니다. 0.90.0부터 이
Add-on은 masc 안에 들어 있습니다. **선언을 바꾸지 않으면 TRPG 테이블이 켜지지 않습니다** (#62601).
`scripts/install-trpg-table.py`도 없어졌습니다 (#62186).

캠페인 기록은 이어집니다. `rulesets/`에 직접 넣은 룰셋으로는 새 캠페인을 열 수 없지만,
이미 연 캠페인은 그대로 이어집니다. 전에 설치한 판이 0.8.0보다 낮으면 바꾸기 전에
[판을 올렸더니 캠페인이 없다](trpg-table.md#판을-올렸더니-캠페인이-없다)를 읽습니다.

`TRPG`에는 [찾기-1]에 나온 파일 경로를 넣습니다. `manifest_path` 한 줄만
`package = "trpg-table"`로 바꿉니다. `id`와 `run_id`는 바꾸지 않습니다. 바꾸면 캠페인과
Patchbay 케이블이 이어지지 않습니다.

**`operator_authority = true` 줄도 그대로 둡니다.** 옛 설치 스크립트가 적은 줄이고, 없으면 테이블이
켜지지 않습니다 (#62186). 아래 명령은 이 줄을 건드리지도, 있는지 보지도 않습니다. 줄이 없거나
`false`이면 `package` 줄 아래에 `operator_authority = true`를 한 줄만 있게 적습니다.

**사본에서 화면 포트를 바꿨다면** 기본 포트 19474로 돌아갑니다. TRPG는 `arguments`로 포트를 받지
않으니 적지 마세요. 적으면 켜지지 않습니다. 테이블이 둘이면 캠페인은 둘 다 이어지지만, 화면은 포트를
먼저 잡은 테이블만 냅니다. 다른 테이블의 화면을 보려면 먼저 잡은 테이블의 선언에 `enabled = false`를
적어 끕니다. 켜진 서버는 선언을 기본 1분마다 다시 읽으므로 포트는 1분쯤 뒤에 넘어갑니다.

```sh
# [고치기-trpg]
TRPG="$M/config/lane-addons/trpg-table.toml"
python3 - "$TRPG" <<'PY'
import os, re, shutil, sys

path = os.path.realpath(sys.argv[1])
with open(path, encoding="utf-8", newline="") as f:
    text = f.read()
head = re.split(r"(?m)^[ \t]*\[", text)[0]
moved = r'''(?m)^([ \t]*)manifest_path[ \t]*=[ \t]*(?:"([^"\r\n]*)"|'([^'\r\n]*)')[^\r\n]*'''
packaged = r'(?m)^[ \t]*package[ \t]*='
found, has_package = re.findall(moved, head), re.search(packaged, head) is not None
if not found and has_package:
    sys.exit(print("이미 바꿨습니다"))
if len(found) != 1 or has_package:
    sys.exit("바꾸지 않았습니다: manifest_path %d줄, package 줄 %s" % (len(found), "있음" if has_package else "없음"))
# manifest_path는 선언이 놓인 폴더에서 푼다
manifest = os.path.join(os.path.dirname(sys.argv[1]), found[0][1] or found[0][2])
try:
    with open(manifest, encoding="utf-8") as f:
        copy = re.split(r"(?m)^[ \t]*\[", f.read())[0]
except (OSError, UnicodeDecodeError) as error:
    sys.exit("바꾸지 않았습니다: 사본을 읽지 못했습니다 (%s)" % error)
own = re.search(r'''(?m)^[ \t]*id[ \t]*=[ \t]*["']([^"']*)''', copy)
if not own or own.group(1) != "trpg-table":
    sys.exit("바꾸지 않았습니다: trpg-table의 사본이 아닙니다 (%s)" % manifest)
print("옛 줄:", re.search(moved, head).group(0).strip())
new = path + ".masc-new"
with open(new, "w", encoding="utf-8", newline="") as f:
    f.write(re.sub(moved, lambda m: m.group(1) + 'package = "trpg-table"', head) + text[len(head):])
    f.flush()
    os.fsync(f.fileno())
shutil.copymode(path, new)
os.replace(new, path)
print("바꿨습니다:", path)
PY
```

`바꿨습니다`나 `이미 바꿨습니다`가 나와야 합니다. 「바꾸지 않았습니다」가 나오면 파일을 열어
봅니다. 「사본이 아닙니다」는 `id`가 다른 패키지라는 뜻이니 그대로 둡니다. 두 줄이 함께 있으면
서버가 그 선언을 거절합니다. 옛 패키지 폴더는 지우지 않습니다.

### 3-3. Slack 답변 조건

[찾기-1]의 「3-3」에 출력이 있을 때만 합니다. Slack의 `trigger_policy`에서
`user_only:<id>`가 없어졌습니다. 누구에게 답할지는 이제 앱마다 등록한 주인과 그 주인이
초대한 손님으로 정해집니다 (#62306). Discord의 `user_only`는 그대로입니다.

- **`runtime.toml`에서 나온 것은 지금 고칩니다.** `[slack]`의 `trigger_policy`를
  `mention_only`, `mention_or_thread`, `all` 가운데 하나로 바꿉니다. 그대로 두면 서버는
  시작하지만 Slack이 시작하지 않고 설정 오류가 보입니다.
- **「대시보드에서 저장한 값」은 고치지 않아도 됩니다.** 0.90.0이 시작할 때 경고를 남기고
  버리며, 그 뒤로는 `runtime.toml`의 값을 씁니다. `runtime.toml`의 값이 원하는 것인지
  봅니다.

한 사람에게만 답하게 하려고 쓰던 값이라면, 올리기 전에 앱마다 주인이 그 사람인지와 초대한
손님이 누구인지 확인합니다. 조건이 없어지면 등록된 주인과 손님 모두에게 답합니다.

### 3-4. 늦은 승인 기록

기다리는 시간이 지난 뒤에 온 승인 답은 `.masc/gate/late-approval.log.jsonl`에 남습니다. 0.90.0은 새 형식
(`masc.late_approval.v3`)으로 적습니다. 0.89.0이 쓴 줄(`masc.late_approval.v2`)은 읽지 않고,
남아 있으면 시작할 때마다 줄마다 경고를 남깁니다 (#62301). 지우기 전에, 승인은 됐지만
**실행됐는지 알 수 없는 호출**이 있는지 봅니다. 0.90.0은 그 수를 `late_uncertain`에 세지 않고 알려 주지도
않습니다.

```sh
# [찾기-승인]
LATE="${M:?[준비-1]부터 실행하세요}/gate/late-approval.log.jsonl"
if [ -s "$LATE" ]; then
  jq -rs '(map(select(.op == "deliver" or .op == "ack_uncertain") | .consume_id)) as $closed
    | .[] | select(.op == "consume")
    | select(.consume_id as $id | $closed | index($id) | not)
    | [(.at | floor | todate), .base_path, .keeper, .tool] | @tsv' "$LATE" &&
  echo '== 끝'
else
  echo '기록이 없습니다'
fi
```

「기록이 없습니다」가 나오면 3-5로 갑니다. 나온 줄은 시각, 작업 공간, Keeper, 도구입니다. 그
도구의 기록에서 호출이 실제로 실행됐는지 하나씩 확인합니다. `== 끝`이 나오고 확인을
마쳤으면 파일을 지웁니다. 다시 실행해서 그런 파일이 없다고 나오면 이미 지운 것입니다.

```sh
# [고치기-승인]
rm "${M:?[준비-1]부터 실행하세요}/gate/late-approval.log.jsonl"
```

멈추기 직전 15분 안에 한 답은 다시 물을 수 있습니다.

### 3-5. Candle 감정사

[찾기-1]의 「3-5」에 출력이 있거나 「3-8」에 `candle-appraiser`가 나왔을 때만 합니다. 나온 줄이
`manifest_path`이면 아래를 하면서 그 줄을 `package = "candle-appraiser"`로 바꿉니다. 따로 복사해 둔
패키지를 가리켜도 같습니다. 바꾸지 않으면 감정사가 켜지지 않습니다 (#62601).

0.90.0의 감정사는 컨테이너가 아니라 masc를 켜는 사용자의 프로세스로 돕니다. 컨테이너에 있던
상태는 옮길 수 없어서 **서버를 시작하기 전에** 새 이름으로 다시 선언합니다 (#62377). 이미
정산한 것은 Candle 장부에 그대로 있습니다.

1. [찾기-1]에 나온 파일에서 `id`를 새 이름으로 바꾸고, 그 아래에 `operator_authority = true`를
   적습니다. `[binding]` 같은 표보다 위에 있어야 합니다. 나머지 줄은 그대로 둡니다.

   ```toml
   id = "candle-appraiser-host"
   operator_authority = true
   ```

2. `runtime.toml`에서 `[runtime.addon_exact_lanes.<옛 id>.grade]`, `.relation`, `.weights` 세
   표의 `<옛 id>`를 새 이름으로 바꿉니다.

옛 컨테이너 볼륨은 지우지 않습니다. 자세한 설명은
[감정사의 README](../../addons/candle-appraiser/README.md#moving-an-installation-from-the-container)에
있습니다.

### 3-6. 다른 사람의 글을 읽은 뒤에 묻는 규칙

규칙이 없는 Keeper는 [1-6](#1-6-남의-글을-읽는-keeper의-승인-규칙)에서 봤습니다. 여기서는 이미 만든
규칙을 봅니다. [찾기-1]의 「3-6」에 출력이 있을 때만 합니다. 기본으로 주는 규칙은 두 낱말이 모두 있어서
해당하지 않습니다.

Patchbay의 `[[outside_text]]` 규칙은 `ask`에 적힌 종류의 일을 하기 전에 승인을 묻습니다. 0.89.0은
연결된 서비스(Jira 등)의 도구를 모두 `writes_outside`로 봤습니다. 0.90.0은 서비스 선언의
`read_tools`에 적힌 조회 도구를 `sends_to_network`로 봅니다 (#62424).

- **`writes_outside만 있음`이면 조회 도구를 더는 묻지 않습니다.** 전처럼 물으려면 그 규칙의 `ask`에
  `"sends_to_network"`를 더합니다. 그러면 웹 검색과 웹 가져오기도 묻습니다.
- **`sends_to_network만 있음`이면 묻지 않던 조회 도구를 묻습니다.** 괜찮으면 그대로 둡니다.
- `직접 보세요`가 나오면 파일을 열어 `ask`에 두 낱말이 있는지 봅니다.

### 3-7. Music Studio

[찾기-1]의 「3-7」에 출력이 있거나 「3-8」에 `→ 3-7`로 끝나는 줄이 있을 때만 합니다. 0.90.0부터 이
Add-on의 작업자는 masc와 함께 설치됩니다 (#62532). **선언을 바꾸지 않으면 Music Studio가 켜지지
않습니다.** 대시보드의 편집기도 Keeper의 음악 도구도 쓰지 못합니다 (#62601).

`MUSIC`에는 [찾기-1]에 나온 파일 경로를 넣습니다. `manifest_path` 한 줄을 `package`와
`arguments` 두 줄로 바꿉니다. `arguments`에는 이 작업 공간의 곡 폴더가 들어갑니다. 곡, 나눔
목록, 편곡 요청은 그 폴더에 그대로 있습니다.

```sh
# [고치기-music]
MUSIC="$M/config/lane-addons/music-studio.toml"
python3 - "$MUSIC" "$M" <<'PY'
import json, os, re, shutil, sys

path = os.path.realpath(sys.argv[1])
songs = os.path.join(os.path.realpath(sys.argv[2]), "music", "projects")
with open(path, encoding="utf-8", newline="") as f:
    text = f.read()
head = re.split(r"(?m)^[ \t]*\[", text)[0]
moved = r'''(?m)^([ \t]*)manifest_path[ \t]*=[ \t]*(?:"([^"\r\n]*)"|'([^'\r\n]*)')[^\r\n]*(\r?\n|\Z)'''
named = r'(?m)^[ \t]*(package|arguments)[ \t]*='
found, has_new = re.findall(moved, head), sorted(set(re.findall(named, head)))
if not found and has_new == ["arguments", "package"]:
    sys.exit(print("이미 바꿨습니다"))
if len(found) != 1 or has_new:
    sys.exit("바꾸지 않았습니다: manifest_path %d줄, 이미 있는 줄 %s" % (len(found), ", ".join(has_new) or "없음"))
# manifest_path는 선언이 놓인 폴더에서 푼다
manifest = os.path.join(os.path.dirname(sys.argv[1]), found[0][1] or found[0][2])
try:
    with open(manifest, encoding="utf-8") as f:
        copy = re.split(r"(?m)^[ \t]*\[", f.read())[0]
except (OSError, UnicodeDecodeError) as error:
    sys.exit("바꾸지 않았습니다: 사본을 읽지 못했습니다 (%s)" % error)
own = re.search(r'''(?m)^[ \t]*id[ \t]*=[ \t]*["']([^"']*)''', copy)
if not own or own.group(1) != "music-studio":
    sys.exit("바꾸지 않았습니다: music-studio의 사본이 아닙니다 (%s)" % manifest)
print("옛 줄:", re.search(moved, head).group(0).strip())
lines = ['package = "music-studio"',
         "arguments = " + json.dumps(["--project-root", songs], ensure_ascii=False)]
new = path + ".masc-new"
with open(new, "w", encoding="utf-8", newline="") as f:
    f.write(re.sub(moved, lambda m: "".join(m.group(1) + line + (m.group(4) or "\n") for line in lines), head)
            + text[len(head):])
    f.flush()
    os.fsync(f.fileno())
shutil.copymode(path, new)
os.replace(new, path)
print("바꿨습니다:", path)
PY
grep -nE '^[[:space:]]*(id|run_id|package|arguments)[[:space:]]*=' "$MUSIC"
```

`바꿨습니다`나 `이미 바꿨습니다`가 나와야 합니다. 「바꾸지 않았습니다」가 나오면 파일을 열어
고칩니다. 「사본이 아닙니다」는 `id`가 다른 패키지라는 뜻이니 그대로 둡니다. 바꿨다면 마지막에 나온 네
줄을 확인합니다.

- `id`와 `run_id`는 둘 다 `"music-studio"`여야 합니다. 다르면 편집기가 열리지 않습니다.
- `arguments`의 폴더는 `.masc`의 **실제 경로** 아래 `music/projects`여야 합니다. 작업 공간이
  링크이면 링크가 아닌 진짜 경로를 적습니다. 위 명령은 그렇게 적습니다.

`scripts/install-music-studio-lane.py`와 `scripts/install-alphatex.sh`의 `--base-path`는
없어졌습니다. 부르는 스크립트가 있으면 지웁니다. 이제 음악 프로그램을 새로 설치해도 선언은
바꾸지 않습니다. 옛 패키지 폴더 `.masc/packages/music-studio/`는 되돌릴 때 쓰므로 아직 지우지
않습니다.

### 3-8. masc가 싣는 패키지의 사본

[찾기-1]의 「3-8」에 `→ 3-8`로 끝나는 줄이 있을 때만 합니다. masc가 함께 싣는 패키지를 따로 복사해
두고 `manifest_path`로 가리킨 선언입니다. `camera`, `candle-appraiser`, `music-studio`, `operator-quiz`,
`signal-triggers`, `trpg-table`, `vst-phrase`, `webhook`과 DOS·MSX의 host 패키지가 그렇습니다. 0.90.0은 이런
선언을 켜지 않습니다 (#62601). 직접 만든
패키지와 DOS·MSX의 컨테이너 패키지는 전과 같습니다.

`operator-quiz, 컨테이너`는 1-5에서 정리했으니 여기서는 건너뜁니다. 나머지는 줄마다 `DECL`에 그 파일
경로를 넣고 실행합니다. `id`와 `run_id`는 바꾸지 않습니다.

```sh
# [고치기-사본]
DECL="$M/config/lane-addons/camera.toml"
python3 - "$DECL" <<'PY'
import os, re, shutil, sys

path = os.path.realpath(sys.argv[1])
NAMES = {"camera": "camera", "operator-quiz": "operator-quiz", "signal-triggers": "signal-triggers",
         "vst-phrase": "vst-phrase", "webhook": "webhook",
         "dos-machine": "dos-machine-host", "msx-machine": "msx-machine-host"}


def top(text):
    return re.split(r"(?m)^[ \t]*\[", text)[0]


def stop(why):
    sys.exit("바꾸지 않았습니다: " + why)


with open(path, encoding="utf-8", newline="") as f:
    text = f.read()
head = top(text)
moved = r'''(?m)^([ \t]*)manifest_path[ \t]*=[ \t]*(?:"([^"\r\n]*)"|'([^'\r\n]*)')[^\r\n]*(\r?\n|\Z)'''
found, named = re.findall(moved, head), re.search(r"(?m)^[ \t]*package[ \t]*=", head)
if not found and named:
    sys.exit(print("이미 바꿨습니다"))
if len(found) != 1 or named:
    stop("manifest_path %d줄, package 줄 %s" % (len(found), "있음" if named else "없음"))
# manifest_path는 선언이 놓인 폴더에서 푼다
manifest = os.path.join(os.path.dirname(sys.argv[1]), found[0][1] or found[0][2])
try:
    with open(manifest, encoding="utf-8") as f:
        copy = f.read()
except (OSError, UnicodeDecodeError) as error:
    stop("사본을 읽지 못했습니다 (%s)" % error)
package = re.search(r'''(?m)^[ \t]*id[ \t]*=[ \t]*["']([^"']*)''', top(copy))
package = package.group(1) if package else "?"
host = re.search(r'''(?m)^[ \t]*runtime[ \t]*=[ \t]*["']host_process["']''', top(copy))
if package not in NAMES:
    stop("이 절에서 바꾸는 패키지가 아닙니다 (%s)" % package)
if not host and package in ("operator-quiz", "dos-machine", "msx-machine"):
    stop("컨테이너 패키지입니다 (%s)" % package)
authority = re.search(r"(?m)^[ \t]*operator_authority[ \t]*=[ \t]*(\w+)", head)
if authority and authority.group(1) != "true":
    stop("operator_authority를 true로 바꾸고 다시 실행하세요")
print("옛 줄:", re.search(moved, head).group(0).strip())
command = re.search(r"(?ms)^[ \t]*command[ \t]*=[ \t]*(\[.*?\])", top(copy))
print("사본의 명령:", " ".join(command.group(1).split()) if command else "없음")
lines = ['package = "%s"' % NAMES[package]] + ([] if authority else ["operator_authority = true"])
print("새 줄:", ", ".join(lines))
head = re.sub(moved, lambda m: "".join(m.group(1) + line + (m.group(4) or "\n") for line in lines), head)
new = path + ".masc-new"
with open(new, "w", encoding="utf-8", newline="") as f:
    f.write(head + text[len(top(text)):])
    f.flush()
    os.fsync(f.fileno())
shutil.copymode(path, new)
os.replace(new, path)
print("바꿨습니다:", path)
PY
```

`바꿨습니다`나 `이미 바꿨습니다`가 나와야 합니다. 「옛 줄」과 「새 줄」은 되돌릴 때 쓰므로 적어 둡니다.

- **`operator_authority = true`는 이 Add-on을 컨테이너 없이, masc를 켜는 사용자의 권한으로 돌려도 된다는
  뜻입니다.** 그 사용자가 읽고 쓰는 파일에 Add-on도 닿을 수 있습니다. 0.90.0의 이 패키지들은 모두 그렇게
  돌아서 이 값이 있어야 켜집니다. [고치기-사본]은 줄이 없으면 더하고, `false`가 적혀 있으면 바꾸라고만
  알립니다. 그때는 직접 바꾸고 다시 실행합니다.
- **사본에서 포트 같은 값을 바꿨다면** 「사본의 명령」에서 그 값을 찾아 `package` 줄 아래에 적습니다.
  적지 않으면 기본값으로 돕니다. 카메라의 기본 포트는 19473입니다.

  ```toml
  arguments = ["--port", "19500"]
  ```

- **사본의 코드나 다른 줄을 고쳐 쓰고 있었다면** 그 수정은 새 패키지에 없습니다. 고친 사본을 계속
  쓰려면 선언을 옛 줄로 되돌리고 사본의 `lane.toml`에서 `id`를 다른 이름으로 바꿉니다. DOS, MSX,
  Operator Quiz처럼 상태를 저장하는 패키지는 이때 빈 상태로 시작합니다. 옛 상태는 지워지지 않고 옛
  폴더에 남습니다. DOS·MSX는 TUI의 기계 화면에도 나오지 않습니다.
- **DOS·MSX의 host 패키지는** 릴리스 설치에 작업자가 들어 있지 않습니다. 4단계에서 설치한 뒤 서버를
  켜기 전에 `v0.90.0` 소스에서 `scripts/install-local-build.sh --machine-workers`를 실행합니다.
  masc도 그 빌드로 바뀝니다. 자세한 것은 [기계 Add-on의 상태](machine-addon-state.md)에 있습니다.

사본 폴더는 되돌릴 때 쓰므로 아직 지우지 않습니다.

### 3-9. 결과 없이 끝난 백그라운드 명령의 기록

Keeper가 백그라운드로 돌린 명령이 결과를 남기지 못하고 끝나면 0.89.0은 그 기록에 `lost`,
`cancelled`, `persistence_failed` 가운데 하나를 적습니다. 0.90.0은 이 세 가지를 읽지 못합니다. 남아 있으면
그 결과를 기다리던 대화가 계속 기다리고, 주기마다 경고가 남을 수 있습니다 (#62579). 서버를 멈출 때도
생기므로 **멈추고 백업한 지금** 찾습니다. [찾기-1]에는 나오지 않습니다.

```sh
# [찾기-실행]
old_runs() {
  python3 - "${M:?[준비-1]부터 실행하세요}/keeper_msg_requests/terminal" "$@" <<'PY'
import json, os, sys, time

folder, delete = sys.argv[1], sys.argv[2:] == ["delete"]
count = 0
for name in sorted(os.listdir(folder)) if os.path.isdir(folder) else []:
    path = os.path.join(folder, name)
    if not name.endswith(".json"):
        continue
    try:
        with open(path, encoding="utf-8") as f:
            run = json.load(f)
        status, keeper = run["status"], run["keeper_name"]
        at = time.strftime("%Y-%m-%d %H:%M", time.localtime(run["submitted_at"]))
    except (OSError, ValueError, KeyError, TypeError) as error:
        print("읽지 못했습니다: %s (%s)" % (path, error))
        continue
    if status in ("lost", "cancelled", "persistence_failed"):
        if delete:
            os.remove(path)
        print("지웠습니다:" if delete else "지울 것:", at, keeper, status, name)
        count += 1
print("== 끝: %d개" % count)
PY
}
old_runs
```

`== 끝: 0개`이면 4단계로 갑니다. 나온 줄은 명령을 시작한 시각, Keeper, 상태, 파일입니다. 그 명령은 끝까지
돌았을 수도, 중간에 멈췄을 수도, 시작하지 못했을 수도 있습니다. 0.90.0이 다시 돌리지는 않습니다. 지우면 결과를 기다리던 대화는
`unfinished`라는 답을 받습니다. 실행 기록이 아직 열려 있는 명령은 이 파일이 있는 동안 계속 열려 있습니다.
같은 셸에서 지웁니다.

```sh
# [고치기-실행]
: "${BACKUP:?[백업-1]부터 실행하세요}" && test -s "$BACKUP" && old_runs delete
```

- [찾기-실행]과 같은 수가 나와야 합니다. 다른 상태의 파일은 건드리지 않습니다.
- 중간에 끊겼으면 다시 실행합니다. 이미 지운 것은 세지 않으므로 수가 처음보다 작습니다. 그때는 [찾기-실행]을
  다시 실행해 `== 끝: 0개`가 나오는지 봅니다.
- 지운 기록을 기다리던 대화는 0.90.0을 켠 뒤 `unfinished`라는 답을 받고 이어집니다.
- 「읽지 못했습니다」가 나온 파일은 지우지 않습니다. 권한 때문이면 풀고 다시 실행합니다. JSON이 깨진
  파일은 0.89.0도 읽지 못하던 것이라 그대로 두어도 됩니다.

## 4. 검사하고 설치하기

**서버: 멈춤.** 검사는 잃는 것이 없습니다.

```sh
# [검사-1]
"$NEW" validate-runtime-config --base-path "$BASE" &&
"$NEW" validate-stores --base-path "$BASE"
```

- 거절할 것이 한 번에 모두 나오지는 않습니다. 저장소마다 첫 번째 거절만 나옵니다. 고친 뒤
  **0으로 끝날 때까지** 다시 실행합니다.
- `MASC reads no such table`, `unknown […] key`, `no order is called`가 나오면 모델 설정에 새로
  적을 것이 남은 것입니다. [1-3](#1-3-모델-설정을-사본에-새로-적기)의 표를 보고 `runtime.toml`을 바로
  고칩니다.
- `no longer used; the line can be deleted`는 경고입니다. 3-1의 키가 남아 있다는 뜻이고,
  검사는 통과합니다.
- `cannot be inspected safely`나 `has kind symbolic_link`가 나오면 그 경로가 링크인지
  봅니다. `keepers`나 그 바로 아래라면 [고치기-링크]를 다시 실행합니다.
- 저장소가 거절되면 [저장 상태 거절 해결](DURABLE-STORE-HARD-CUT.md)을 봅니다.
  `--accept-store-quarantine`으로 넘어가지 마세요.

**Task 기록에 빠진 칸이 있으면 채웁니다.** 0.90.0은 완료 반려를 적는 칸 두 개가 없는 기록을 읽지
않습니다. 그러면 모든 Task를 볼 수도 고칠 수도 없습니다 (#62423). 0.65.0부터는 늘 두 칸을 적으므로,
그보다 오래된 버전이 마지막으로 쓴 기록만 해당합니다. 아래 명령은 빠진 칸만 더합니다. 해당하지
않으면 아무것도 바꾸지 않으니 그냥 실행해도 됩니다.

```sh
# [고치기-task]
python3 - "${M:?[준비-1]부터 실행하세요}/tasks" <<'PY'
import json, os, shutil, sys

for name in ("backlog.json", "backlog.json.last-good"):
    path = os.path.join(sys.argv[1], name)
    if not os.path.lexists(path):
        print("없습니다:", path)
        continue
    if os.path.islink(path):
        sys.exit("링크라서 바꾸지 않았습니다: " + path)
    with open(path, encoding="utf-8", newline="") as f:
        text = f.read()
    try:
        record = json.loads(text)
    except ValueError as error:
        sys.exit("JSON으로 읽지 못해 바꾸지 않았습니다: %s (%s)" % (path, error))
    if not isinstance(record, dict) or not record:
        sys.exit("Task 기록의 모양이 아니라서 바꾸지 않았습니다: " + path)
    fields = ("pending_completion_rejections", "delivered_completion_rejections")
    absent = [field for field in fields if field not in record]
    if not absent:
        print("그대로 둡니다:", path)
        continue
    start = text.index("{") + 1
    new = path + ".masc-new"
    with open(new, "w", encoding="utf-8", newline="") as f:
        f.write(text[:start] + "".join('"%s": [], ' % field for field in absent) + text[start:])
        f.flush()
        os.fsync(f.fileno())
    shutil.copymode(path, new)
    os.replace(new, path)
    print("채웠습니다:", path, ", ".join(absent))
PY
```

오류가 나오면 그 파일은 바뀌지 않았습니다. 원인을 풀고 다시 실행합니다. 「링크라서」가 나오면 링크
대신 그 자리에 실제 파일을 복사해 둡니다. [검사-2]도 링크를 거절합니다.

칸을 채웠다면, 두 칸 어디에도 적히지 않은 옛 반려 알림은 이미 답한 것으로 보고 버립니다. 버렸다고
알려 주지 않으니, 서버를 시작한 뒤 진행 중인 Task를 한 번 봅니다.

[검사-1]이 통과하면 전체 배포 검사도 실행합니다. 작업 공간을 잠그므로 서버가 돌고 있으면
거절합니다.

```sh
# [검사-2]
MASC_DEPLOYMENT_PREFLIGHT_HELPER="$NEW" "$GATE" --base-path "$BASE"
```

이 검사가 TRPG 선언(3-2), Slack 답변 조건(3-3), Candle 감정사 선언(3-5), Music Studio
선언(3-7), 패키지의 사본(3-8)을 보는지는 확인하지 못했습니다. [찾기-1]을 다시 실행해 「3-8」에 남은
줄이 없는지 봅니다. masc 밖의 앱(1-1), 늦은 승인 기록(3-4), 외부 글
규칙(3-6), 백그라운드 명령의 기록(3-9)은 보지 않습니다. 직접 다시 봅니다. 3-9는 [찾기-실행]을 다시
실행해 `== 끝: 0개`가 나오면 됩니다.

모두 확인했으면 설치합니다. 처음 설치할 때와 같은 `--prefix`와 `--base-path`를
씁니다. `MASC_PORT`를 주던 스크립트로 설치한다면 `MASC_HTTP_PORT`로 바꿉니다.

```sh
# [설치-1]
curl -fsSL -o "$TOOLS/install.sh" "$URL/install.sh"
bash "$TOOLS/install.sh" --version "$TAG" --base-path "$BASE" --force --no-wizard
```

3-2, 3-5, 3-7, 3-8에서 선언을 바꿨다면 이 설치가 그 패키지도 설치합니다. 설치 끝에
`a carried Add-on package`로 시작하는 경고가 나왔으면, 원인을 풀고 서버를 시작하기 전에
방금 설치한 `masc`로 다시 실행합니다. 설치한 뒤에 선언을 고쳤을 때도 실행합니다.

```sh
# [설치-2]
masc carried-addon-setup --declared --base-path "$BASE"
```

## 5. 시작한 뒤

**서버: 0.90.0이 도는 중.**

### 5-1. 시작 확인

평소 쓰던 방법으로 서버를 시작하고, 서버가 도는 컴퓨터에서 서버를 켜는 사용자로 확인합니다.
`login failed: The workspace server is still starting`이 나오면 잠시 뒤 다시 실행합니다.

```sh
# [확인-1]
masc --version
masc login --base-path "$BASE" > /dev/null &&
curl -fsS -H "Cookie: __Host-masc_session=$(cat "$M/auth/local-operator.session")" \
  "$SERVER/health?full=1" |
  jq '{overall_status, overall_status_reasons, operator_action_required,
       operator_action_reasons, keeper_config_schema_status, keeper_config_errors,
       keeper_config_probe_error, keeper_config_unknown_keys, keeper_fibers,
       runtime_startup_degradation}'
```

- `keeper_config_schema_status`가 `ok`이고 `keeper_config_probe_error`가 `null`이어야
  합니다. `keeper_config_errors`에 Keeper가 나오면 그 설정을 고칩니다.
- **모델 화면에 「서버가 이 설정을 받지 않아서 Keeper가 답하지 않습니다」가 나오면** 뒤에 까닭이
  나옵니다. 서버의 로그에는 `Model setup required`로 나옵니다. `runtime.toml`을 고치고 까닭 옆의
  **설정 파일을 고쳤으면 다시 읽기**를 한 번 누르면 Keeper가 시작합니다. 화면이 고친 파일을 이미
  봤으면 버튼 이름이 **지금 읽기**입니다. TUI의 모델 화면에서는 `r`입니다. 서버를 다시 시작해도
  됩니다. 파일을 고치기만 해서는 시작하지 않습니다. 틀린 곳이 남았으면 새 까닭이 나옵니다.
- `keeper_fibers`가 [적어두기-1]의 수보다 적으면 빠진 Keeper를 찾습니다. 막 시작했다면
  조금 뒤 다시 봅니다.
- `operator_action_required`가 `true`이거나 `overall_status`가 `ok`가 아니면 이유를
  읽습니다. 이번 업그레이드로 생긴 것이면 풉니다.

**열려 있던 대시보드 탭은 모두 새로 고치고, 켜 둔 TUI는 0.90.0으로 올려 다시 시작합니다.** 둘 다
꼭 해야 합니다. 까닭은 서로 다릅니다.

- 옛 대시보드 탭은 없어진 주소와 값을 읽습니다. 새로 고치기 전까지 Shell, 도구 목록, 활동 기록,
  프롬프트 프리셋, 모델과 계정, 비용 화면의 캐시 읽기가 거절됩니다 (#62204, #62215, #62222, #62224,
  #62225, #62416, #62506, #62529).
- 옛 TUI는 Shell, 도구 목록, 비동기 요청, 모델과 계정 읽기가 거절됩니다 (#62224, #62225, #62416,
  #62530, #62579). TUI를 다른 컴퓨터에서 쓴다면 그곳에도 0.90.0을 설치합니다.

프롬프트 프리셋만 보면 TUI를 함께 올리는 것은 필수가 아니라 권장입니다. 0.90.0의 TUI는 프리셋을
복원하기 전에 기본 순서로 돌아갈 내부 작업을 보여 줍니다 (#62204).

3-2를 했다면 대시보드의 **Lanes → Add-ons**에 `trpg-table`이 붙었고 캠페인이 보이는지
확인합니다. 3-5를 했다면 새 이름의 감정사가 붙었는지 봅니다.

**대시보드의 Music Studio는 이제 masc에 들어 있습니다.** 서버의 `PATH`에 Node.js 22 이상만 있으면
됩니다. masc를 소스에서 직접 빌드한다면 `dune build` 전에 `scripts/build-music-studio.sh`를
실행합니다. 이 스크립트에는 `pnpm`도 있어야 합니다. 대시보드도 직접 빌드한다면 `cargo`가 필요합니다. 없으면 대시보드는 빌드되지만
Studio에서 소리가 나지 않고 까닭이 나옵니다 (#62395). **Lanes → Add-ons**에서 `music-studio`를 고르고
**Music Studio 열기**로 편집기가 열리는지 봅니다. 열리지 않으면 그 자리에 까닭이 나옵니다.

**터미널에서 곡을 열거나 녹음하거나 Keeper가 WAV를 만든다면 0.90.0 소스에서 `scripts/install-alphatex.sh`를
다시 실행합니다.** 터미널은 서버와 판이 다른 음악 프로그램(`masc-alphatex`)으로는 곡을 열지 않습니다.

### 5-2. 새로 적은 모델 설정

[1-3](#1-3-모델-설정을-사본에-새로-적기)을 했을 때만 합니다. 대시보드의 **모델** 화면에서 Keeper마다
다음에 답할 모델이 나오는지 봅니다.

기본 파일에서 다시 시작했다면 이렇게 되어 있습니다.

- 모든 Keeper가 순서 `main`을 따릅니다. Claude Code가 답하고, 막히면 Codex가
  답합니다. 이 컴퓨터에 둘 다 로그인하지 않았다면 다른 계정을 연결할 때까지 아무도 답하지
  못합니다. 모델 화면의 **모델 계정 연결**에서 나머지 계정을 연결합니다. 새 서비스는 `main`의
  끝에 들어갑니다. 전에 한 로그인과 환경 변수의 키는 「이 컴퓨터에서 찾았습니다」에
  나옵니다. 파일에 둔 키는 다시 붙여 넣습니다. 다른 모델을 쓰던 Keeper만 새 순서로
  옮깁니다.
- 내부 작업도 `main`을 따릅니다. 「Candle 보상」과 「함께 쓰는 기억 정리」는 꺼진 채로
  옵니다. 쓰려면 모델 화면에서 켭니다.

### 5-3. 없어진 프롬프트에 저장한 글

[찾기-1]의 「5-3」에 출력이 있을 때만 합니다. 0.90.0은 쓰는 곳이 없던 프롬프트 33개를
지웠습니다. `keeper.md`에서 기억 조회의 상태와 내용을 적던 줄과 `world.autonomous_trigger.since_last`,
`librarian.md`의 `working_context_input`, `turn_inputs`, continuity, admission, retirement, absorb 글입니다. 설정 화면에서는 `librarian.continuity`를 고칠 수 있었습니다. 저장해 둔 글은 전에도 동작을 바꾸지 않았고, 서버는 그대로 시작합니다.
다만 지울 때까지 시작할 때마다 로그에 남습니다 (#62312). `agent_core.handoff.description`과
`agent_core.handoff.prompt_param_description`(#62265), 대시보드의 미리보기에만 쓰던
`keeper.world.recent_work.preview`(#62503)도 없어졌고, 할 일은 같습니다.

대시보드의 **공유 프롬프트** 화면에서 지웁니다. 서버가 쓰지 않는 글로 표시됩니다. 프리셋은 지운 뒤에
저장합니다. 이 글이 든 프리셋은 지금 설정과 같다고 나오지 않습니다.

### 5-4. 설정을 다른 서버로 옮기기

0.90.0에서 새로 내보냅니다. 설정과 비밀값이 **한 파일**에 들어가고 처음에는 모두 선택되어
있습니다 (#62205).

- **같은 것을 두 서버가 함께 돌리지 않게 합니다.** 옛 서버를 멈추거나, 일정, 패치, Lane
  Add-on, 커넥터 토큰, OAuth 로그인을 선택에서 뺍니다. 켜져 있던 것은 켜진 채로
  들어갑니다.
- 파일에 비밀값이 들어 있습니다. 공유 폴더에 두지 말고, 옮긴 뒤 지웁니다.
- 받는 서버의 `[transport]`와 `[one_password]`는 바뀌지 않습니다.
- 옛 모델 표가 든 설정 파일은 가져올 때 통째로 거절합니다 (#62528).

### 5-5. 신호 다리

UDP, MQTT, 소리, 크론 같은 신호를 Patchbay로 보내려고 대시보드가 준 `python3
addons/signal-triggers/…` 명령을 띄워 둔 때만 합니다. 0.90.0에는 그 Python 파일(`hub.py`, `bridge.py`,
`detectors.py`, `watchers.py`)이 없습니다. 같은 일을
masc와 함께 설치되는 `masc-addon-worker signal-hub`가 합니다. Python도 masc 소스도 필요 없습니다
(#62469).

1-7에서 적어 둔 명령마다 아래를 합니다. **지금 `ps`에 나오지 않아도 1-7에 있었으면 합니다.** 서버가 멈춘
동안 신호를 보내지 못한 옛 다리는 스스로 끝났을 수 있습니다.

1. **새 프로그램이 있는지 봅니다.** `masc-addon-worker`는 `masc`와 같은 폴더에 설치됩니다. 아래 명령이
   `usage: masc-addon-worker signal-hub …`로 답해야 합니다. 찾지 못하면 그 폴더를 `PATH`에 넣거나 전체
   경로로 부릅니다. 0.89.0의 것은 이 명령을 모릅니다. masc가 없는 컴퓨터에는 릴리스의
   `masc-addon-worker-<PLATFORM>` 파일 하나만 받아도 됩니다.

   ```sh
   masc-addon-worker signal-hub
   ```

2. **새 명령을 만듭니다.** 대시보드 **Patchbay**에서 「트리거 · Webhook」을 열고 「기기·시스템」에서
   「실행 명령 복사」를 누릅니다. 전에 쓰던 웹훅 키를 채웁니다. 연결이 둘 이상이면 「묶음 실행 명령 복사」로 한 번에 띄웁니다.
   `hub.py --config`에 쓰던 파일이 있으면 그 파일을 그대로 씁니다. 먼저 검사합니다.

   ```sh
   masc-addon-worker signal-hub --config <파일> --dry-run
   ```

3. **옛 다리를 끄고 새 다리를 켭니다.** 두 다리는 같은 포트에서 함께 듣지 못합니다. 스크립트와 서비스
   파일도 새 명령으로 바꿉니다.
   - 포트를 듣지 않는 `cron_pulse`, `git_watch`, `mqtt` 같은 신호는 두 다리가 함께 돌 수 있습니다. 옛
     다리를 끄지 않으면 신호가 두 번 갑니다.
   - 끄고 켜는 사이의 신호는 오지 않습니다. `git_watch`처럼 바뀐 것을 살펴보는 신호는 새 다리가 켜진
     때부터 비교합니다.
4. **시험 신호를 보냅니다.** 다리에 `delivered`가 나오고 Patchbay의 잭에 신호가 보여야 합니다.

   ```sh
   masc-addon-worker signal-send udp 127.0.0.1:9100 '{"hello":"udp"}'
   ```

   `tcp`, `unix`, `osc`, `midi`, `mqtt`, `websocket`도 보낼 수 있습니다. 대시보드가 준 명령의 마지막
   줄에 그 신호에 맞는 시험 명령이 있습니다.

`bridge.py`의 명령줄에 적던 값은 새 명령의 `--routes`나 설정 파일에 있는 연결마다 적습니다. 비밀값은
값이 아니라 **환경 변수의 이름**을 적습니다.

| 옛 옵션이나 환경 변수 | 연결에 적을 것 |
|---|---|
| `--secret` | `secret_env` |
| `--mqtt-user`, `MASC_MQTT_USER` | `user_env` |
| `--mqtt-password`, `MASC_MQTT_PASSWORD` | `password_env`. `user_env`도 있어야 합니다 |
| `--mqtt-tls` | `"tls": true`. 전처럼 이 컴퓨터가 믿는 인증서여야 합니다 |
| `--mqtt-topic` 없이 `--mqtt-broker`만 | `arg`의 브로커 주소 뒤에 `#`. 적지 않으면 모든 토픽이 아니라 `home/#`만 듣습니다 |
| `--http-call-token`, `--http-call-token-file`, `MASC_SIGNAL_HTTP_TOKEN`, `--sse-token`, `MASC_SIGNAL_SSE_TOKEN` | `inbound_token_env` |
| `--allow-remote-bind` | `"allow_remote_bind": true` |
| `--allow-unauthenticated-local-http` | `"allow_unauthenticated_local": true` |

예를 들어 로그인과 TLS가 필요한 MQTT 브로커는 이렇게 적습니다.

```json
[{"id": "home", "kind": "mqtt", "url": "<대시보드가 보여 준 웹훅 주소>",
  "secret_env": "MASC_WEBHOOK_SECRET", "arg": "broker.example.com:8883 home/#",
  "user_env": "MQTT_USER", "password_env": "MQTT_PASSWORD", "tls": true}]
```

**대신할 것이 없는 옵션:** `--port-knock-proto udp`, `--port-knock-window`, `--sse-event`,
`--midi-channel`, `--midi-note`, `--fs-glob`, `--audio-device`, `--sample-rate`, `--test-poke`,
`--send-wol`. `--osc-prefix`는 늘 `/masc/`입니다. `signal-send mqtt`는 로그인이나 TLS가 필요한 브로커에는
보내지 못합니다.

**설정 파일에서 이제 거절하는 것:** `--dry-run`이 이유를 알려 줍니다.

- 그 신호가 쓰지 않는 칸. 예를 들어 `udp`에 적은 `interval_sec`나 `inbound_token_env`입니다.
- `net_presence`의 `arg`가 `wifi`도 `HOST:PORT`도 아닌 것.
- `stdin_pipe` 패턴의 `(?i)` 같은 플래그, 이름 붙인 그룹, 앞뒤를 내다보는 것과 되돌아 가리키는 것.

**`--dry-run`이 알려 주지 않는 것도 있습니다.**

- `fs_watch`의 폴더가 없으면 다리 전체가 끝납니다. 폴더를 먼저 만듭니다.
- `stdin_pipe` 패턴의 `.`과 `[…]`는 글자가 아니라 바이트를 봅니다. `[가-힣]`은 `é`에도 맞습니다.
  `오류`처럼 그대로 쓴 글자는 전과 같습니다.
- `http_poll`은 `HTTP_PROXY`를 쓰지 않습니다. 신호에 싣는 주소에서는 `?`와 그 뒤가 빠집니다. 받는
  쪽이 그 부분을 보고 신호를 가렸다면 고칩니다.
- Linux에서 Wi-Fi 이름을 보려면 `nmcli`가 필요합니다. 전에 쓰던 `iwgetid`는 보지 않습니다.

모든 칸과 신호의 뜻은 [신호 다리의 README](../../addons/signal-triggers/README.md)에 있습니다.

### 5-6. 알아둘 것

- **채널 글로 깬 Keeper가 이제 Slack을 읽습니다.** Slack에 연결된 주인이 앱이 있는 채널에 Keeper를 부르지
  않고 글을 쓰면, 0.89.0에서도 그 글이 운영 Keeper를 깨웠지만 그 턴의 Slack 읽기는 거절됐습니다.
  0.90.0에서는 그 스레드뿐 아니라 앱이 들어간 다른 채널과 DM도 읽습니다. **새로 켤 것 없이, 올리면 바로
  그렇게 됩니다** (#62551).
- **주인을 부른 채널 글로 Keeper를 깨우는 케이블이 새로 생겼습니다.** 케이블을 만들기 전에는 이 길로
  깨우지 않습니다. 만들면 누가 주인을 불러도 Keeper가 깨고, 읽는 범위는 위와 같습니다.
- **채널 글로 깬 Keeper가 읽은 것을 올리기 전에 물으려면** [1-6](#1-6-남의-글을-읽는-keeper의-승인-규칙)의
  규칙에서 `ask`에 `"answers_here"`(그 스레드)와 `"posts_elsewhere"`(다른 곳)가 있는지 봅니다. 1-6의
  예시에는 `"answers_here"`가 없으니 여기서 더합니다.
- **승인 화면에서 가려지는 것이 달라졌습니다.** 비밀값만 가리고 명령의 나머지는 보여
  줍니다 (#62214, #62216, #62221, #62254, #62299, #62326).
  - 가립니다: `--password` 같은 플래그의 값, `AWS_SECRET_ACCESS_KEY=` 같은 변수의 값,
    이름이 `password` 같은 칸의 값, `Authorization:` 같은 헤더의 값, 그 Keeper에 등록한
    비밀값.
  - **가리지 못할 수 있습니다:** `-p` 같은 짧은 플래그의 값, 빈칸이나 셸 기호, `$`, `*`,
    쉼표, 역슬래시가 든 값, 파일 이름인 값. 명령이 하는 일일 수 있어 그대로 보여 줍니다.
    TUI의 미리보기는 등록한 비밀값을 찾지 않습니다.
  - 대시보드는 가린 값이 있으면 그렇다고 알려 줍니다. 원문은 그 요청에 답할 수 있는 사람만
    「민감값 표시」를 눌러 봅니다 (#62451).
  - 승인 화면을 녹화하거나 공유한다면 비밀값이 보일 수 있다고 여깁니다.
- **모델을 고치는 화면이 하나로 모였습니다.** 대시보드의 **모델** 화면이 레인 대신 순서를 고치고, Observability의 Model
  Routing과 설정 원문, Settings의 Providers & Models와 Routing & Failover를 대신합니다. 옛
  주소는 이어지지 않습니다. `runtime.toml` 원문은 **설정 → 설정 파일**에서 고칩니다
  (#62206). 서버가 도는 동안 편집기로 직접 고쳤으면 모델 화면의 **다시 읽기**를 누르거나
  `masc setup`을 실행해야 적용됩니다 (#62416). TUI에서는 `Ctrl+L`이 여는 모델 화면이
  Quotas & Credits와 Failover Lanes 탭, `/lane` 명령, 설정의 Providers & Models와 Routing & Failover,
  계정 창(`@`)의 Keeper용 계정을 대신합니다. 계정을 연결하고, 로그인하고, 지우는 일도 그 모델 화면에서
  합니다. Runtime 탭에서 계정을 다루던 키는 없어졌습니다. 내 계정, 토큰, 로그인한 세션은 계정 창에
  그대로 있습니다 (#62246, #62249).
- **모델 화면에서 고치면 바로 저장됩니다.** 전처럼 바뀔 곳을 먼저 보여 주지 않습니다. 잘못 고쳤으면
  **되돌리기**를 누릅니다. 설정 파일 원문을 고칠 때는 전처럼 저장하기 전에 바뀔 곳을 보여 줍니다 (#62206).
- 모델을 고치던 화면에서 다음은 없어졌습니다 (#62206).
  - 계정마다 진행 중이거나 기다리는 요청의 수와, 계정의 플랜. 대시보드 어디에도 나오지 않습니다.
  - 모델마다 마지막으로 점검한 결과(HTTP 상태와 걸린 시간)를 모은 표. 대신 계정의 **불러 보기**로 그때 물어봅니다.
  - 설정 화면에 있던 계정, 모델, 레인, 내부 작업의 키. 모델 화면에 없는 것은 원문에서 고칩니다. HTTP 계정의
    `exact-body-timeout-s`가 그렇습니다.
  - 설정 하나를 바로 열던 `?key=` 주소와, Model Routing에서 Patchbay를 열던 `mode=fusion` 북마크.
  - 관리자가 아닌 사람이 Keeper의 다음 모델을 보던 것. 모델 화면에는 계정의 이메일이 나와서 관리자만
    엽니다.
- TUI에서 다음도 없어졌습니다. Pulse의 슬롯 수와, 없어진 탭에서 `r`로 모델마다 연결해 보던 것입니다. 내부
  작업이 돈 기록은 **Runtime → 내부 작업 기록**에 있고, 모델 화면에 없는 설정은 `Ctrl+E`로 `runtime.toml`을 열어
  고칩니다 (#62246). 파일 목록의 변경 표시 칸도 없어졌습니다. 늘 비어 있던 칸입니다 (#62493).
- **검수자 명단을 두는 플러그인도 새 버전이어야 합니다.** 명단에는 이제 모델만 적고 계정은
  적지 않습니다(`masc.lane.review-panel.v2`). 옛 형식(`masc.lane.review-panel.v1`)으로 답하는
  플러그인도 **검수는 계속합니다.** 다만 「모델 배정」이 열리지 않고, 신호는 이름 대신 ID로 나옵니다
  (#62651). v2를 지원하는 새 버전을 깐 뒤 **Lanes → Add-ons**에서 플러그인의 「모델 배정」을 엽니다.
  - 저장된 명단을 읽지 못한다고 나오면, 역할마다 검수자의 모델과 인원, 모델 고정을 다시 정하고 **모든
    역할을 이 인원으로 배정**을 누릅니다. 그때까지 새 버전은 검수를 시작하지 않습니다.
  - 1-3에서 `[runtime.addon_exact_lanes.*]`의 `slots`를 `steps`로 바꾸거나 뺐다면 검수자를 부르는 연결의
    이름이 달라집니다. 팀이나 고정한 모델은 다시 배정할 때까지 기다립니다. 「모델이 바뀌어 검수가 멈춰
    있습니다」가 나오는 역할마다 검수자에게 모델을 하나씩 정하고 **지금 모델로 배정**을 누릅니다 (#62206).
- 0.89.0이 MCP `tasks/`로 남긴 일은 0.90.0에서 모르는 일이라고 답합니다. 끝난 일의 결과는
  `.masc/mcp-tasks/<taskId>.json`의 `status.result`에 있으니 필요하면 옮겨 둡니다 (#62345).
- 화면 이름이 바뀌었습니다. Logs는 「서버 로그」와 「활동 기록」으로 나뉘고, 옛
  `?mode=merged` 주소는 「서버 로그」를 엽니다. Account → Access의 「활동 기록」은 「접근
  변경」입니다 (#62215). 「프롬프트」는 「공유 프롬프트」, 「샌드박스」는 「샌드박스 ·
  디스크」(#62229), Keeper가 함께 쓰는 기억 화면은 「공유 기억」입니다 (#62303).
- Tools 화면에 있던 설정 두 개는 원래 자리에서만 합니다. 메신저는 **설정 → 외부
  연결**, Keeper의 서비스 로그인은 그 Keeper의 설정입니다 (#62207).
- Slack 앱의 Messages 탭에 보이는 추천 질문은 그 Slack 앱의 설정에서 바꿉니다. 서버가 써
  넣던 것은 없어졌습니다. 앱 설정에 이미 있으면 보이지 않던 것입니다. masc가 준 설정으로 만든 앱에는
  이미 있습니다. 손으로 만들고 추천 질문을 적지 않은 앱에서는 보이던 질문이 없어질 수 있습니다 (#62307).
- 비용 화면에서 Exact-Output 통과율과 Keeper별 도구 호출·실패 수가 없어졌습니다. 도구
  오류는 Tools의 「호출」에서 봅니다 (#62218). 응답 캐시 칸도 없어졌습니다 (#62506).
- TUI의 설정에서 시작 화면, Candle 모양, 도움말 힌트가 없어졌습니다. 골라도 바뀌는 것이 없던
  설정입니다. `runtime.toml`의 `[tui]`에 남은 그 키는 두어도 되고 지워도 됩니다 (#62502).
- 날짜별 기록 파일의 줄 수를 세어 두던 표가 없어졌습니다. 서버가 시작할 때 읽고 5분마다 저장하던 것입니다.
  그 파일 `.masc/dated-jsonl-count-cache.json`과 `.masc/msx/checkpoint-operations.sqlite3`은 쓰지 않습니다.
  0.89.0으로 되돌아갈 일이 없어지면 지워도 됩니다 (#62487, #62500).
- 다시 시작한 뒤 Board, 설정, 기억 상태를 처음 열 때는 전보다 늦을 수 있습니다. 서버가
  시작하면서 미리 계산해 두지 않습니다. 실행 상태, 운영자 스냅샷과 요약, 텔레메트리 요약을 주기마다 다시
  계산하던 일과 운영자 스냅샷의 캐시도 없어졌습니다. 볼 때 읽습니다 (#62222, #62490).
- 요청 저장소에서 운영자 취소, 메모리에서만 하던 조회, 레인별 목록이 없어졌습니다. 부르는 곳이 없던 서버
  안의 기능이라 할 일은 없습니다 (#62578).

## 프롬프트 프리셋

0.89.0이나 그 전에 저장한 [프롬프트 프리셋](PROMPT-PRESETS.md)은 읽지 못합니다. 옛 프리셋의
`schema_version`은 2이고 0.90.0은 3만 읽습니다. 목록에는 남고 지울 수만 있습니다. 설정을 다시 맞춘 뒤 새 이름으로
저장합니다. 프리셋이 없어도 서버와 Keeper는 그대로 돕니다 (#62204).

## 되돌아가야 한다면

**서버: 멈춤.** 2단계에서 백업한 뒤에 그만둘 때는 어디서든 이 절차를 씁니다. 0.90.0이 쓴
기록을 0.89.0이 모두 읽는지는 확인하지 않았으므로 바이너리만 바꾸지 않습니다.

**읽지 못하는 것이 하나 알려져 있습니다.** 케이블로 일정을 받는 Keeper가 있으면 되돌리기 전에 그
이름을 적어 둡니다. 0.90.0에서 일정이나 그 다음 회차를 취소하거나, 읽지 않은 앞 회차의 글을 다음 회차가
대신하면, 케이블이 넣은 글이 Keeper의 큐에서 빠지고 큐의 기록에 그 일이 적힙니다. 그것이 마지막 기록인 동안 0.89.0은 그 큐를 읽지 못합니다
(#62423). 아래 순서대로 백업을 풀면 큐도 백업한 때로 돌아갑니다. 0.89.0을 켠 뒤 적어 둔 Keeper가
답하는지 봅니다.

0.90.0을 아직 켜지 않았고 3단계의 설정만 고쳤다면 되돌릴 필요 없이 0.89.0을 다시 켜도
됩니다. 0.89.0은 지운 키 없이도 기본값으로 시작합니다. 켜기 전에 다음을 봅니다.

- 3-1에서 새로 적은 모델 설정을 놓았다면 옛 파일을 제자리에 놓습니다. 새 파일에 적은 것은
  사라지고, 3단계에서 `runtime.toml`에 고친 다른 것도 옛것으로 돌아갑니다.

  ```sh
  # [되돌리기-모델]
  F="$(realpath "$M/config/runtime.toml")" &&
  mv -f "$F.before-orders" "$F"
  ```

  한 번 성공한 뒤에 다시 실행하면 `.before-orders`가 없다고 나옵니다. 이미 되돌린 것입니다.

- 3-2에서 TRPG 선언을 바꿨다면 [고치기-trpg]가 보여 준 옛 줄을 되돌려 적습니다.
- 3-5에서 Candle 감정사의 이름을 바꿨다면 선언과 세 표를 옛 이름으로 되돌리고
  `operator_authority` 줄을 지웁니다.
- 3-7에서 Music Studio 선언을 바꿨다면 `package`와 `arguments` 두 줄을 지우고
  [고치기-music]이 보여 준 옛 줄을 적습니다.
- 3-8에서 사본을 바꿨다면 [고치기-사본]이 보여 준 새 줄과 직접 적은 `arguments` 줄을 지우고 옛 줄을
  적습니다. `operator_authority`를 `false`에서 바꿨다면 그것도 되돌립니다. 0.89.0은 선언의
  `arguments`를 모르므로 남기면 그 선언을 거절합니다.
- 1-5에서 Operator Quiz의 선언을 지웠다면 복사해 둔 파일을 제자리에 둡니다.
- 3-9에서 지운 기록은 되돌리지 않아도 됩니다. 0.89.0도 기록이 없으면 기다리던 대화에 `unfinished`라고
  답합니다. 아래 순서로 백업을 풀면 지운 파일도 돌아옵니다.

**사본을 가리키는 옛 선언은 0.89.0을 다시 설치한 뒤에만 켜집니다.** 아래 순서로 백업을 풀면 옛
선언도 돌아오지만, 0.90.0이 설치된 채로 시작하면 거절합니다. 3번을 마친 뒤에 서버를 켭니다.

5-5에서 신호 다리를 바꿨다면 `masc-addon-worker signal-hub`를 끄고 옛 `python3` 명령으로 다시 띄웁니다.
0.89.0의 `masc-addon-worker`에는 `signal-hub`가 없습니다. 옛 명령은 masc 소스의 `v0.89.0` 태그에 있는
`addons/signal-triggers/`가 필요합니다.

**잃는 것:** 백업한 뒤에 한 일 전부입니다. 지금 기록은 이름 끝에 `.masc-0.90.0`을 붙여
옆에 남깁니다. 백업을 푸는 동안 두 벌이 있을 디스크 여유가 필요합니다.

**모델만 적은 `route_guard`로 묻는 Add-on을 붙였다면 그 Add-on도 옛 버전으로 되돌립니다.**
0.89.0은 그런 요청과 저장된 기록을 거절하고, 그 요청은 답을 받지 못합니다. 아래에서 백업을
되돌리면 그 기록은 남지 않습니다. 필요한 질문은 옛 Add-on에서 다시 합니다 (#62612).

1. [멈추기-1]로 서버를 멈춥니다. 새 셸이라면 [준비-1]부터 실행합니다. 2단계에서
   `BACKUP`을 바꿨다면 아래에서도 바꿉니다.

   **먼저 백업 목록을 봅니다.** 되돌리면 목록에 있는 경로의 내용이 백업한 때로 바뀝니다.

   ```sh
   # [되돌리기-확인]
   BACKUP="${BASE:?[준비-1]부터 실행하세요}/masc-0.89.0-backup.tar" &&
   echo '== 백업 목록' &&
   { cat "${BACKUP%.tar}-linked.txt"; echo '== .masc 안의 링크'; } &&
   find "${M:?[준비-1]부터 실행하세요}/" -name playground -prune -o -type l \
     -exec python3 -c 'import os, sys; [print(p, "->", os.path.realpath(p)) for p in sys.argv[1:]]' {} +
   ```

   - **목록에 masc와 상관없는 경로가 있으면** 되돌리지 말고, 목록 파일에서 그 줄을 먼저
     지웁니다. [되돌리기-1]은 목록에 남은 경로만 되돌립니다.
   - **목록 파일이 없다고 나오면** [백업-2]를 끝내지 않은 것입니다. 빈 목록을
     `: > "${BACKUP%.tar}-linked.txt"`로 만듭니다.
   - **`.masc` 밖을 가리키는 링크가 있는데 그 대상이 목록에 없으면** 그 내용은 백업되지
     않았습니다. 되돌려도 0.90.0이 쓴 그대로 남아 0.89.0이 읽지 못할 수 있습니다. 따로
     백업한 것이 없으면 되돌리지 말고 0.90.0에 머뭅니다. 목록에 있는 폴더의 안을 가리키는
     것은 백업된 것입니다.

   ```sh
   # [되돌리기-1]
   BACKUP="$BASE/masc-0.89.0-backup.tar"
   (
     set -e
     : "${BASE:?[준비-1]부터 실행하세요}" "${M:?[준비-1]부터 실행하세요}"
     LINKED="${BACKUP%.tar}-linked.txt"
     DOING="${BACKUP%.tar}-restoring.txt"
     RESTORED="${BACKUP%.tar}-restored.txt"
     THIS="backup $(cksum < "$BACKUP")"
     if [ ! -e "$DOING" ] && [ -e "$RESTORED" ] && grep -Fxq "$THIS" "$RESTORED"; then
       IFS= read -r R < "$RESTORED"
       if [ -n "$(find "$R" -type f -newer "$RESTORED" | head -n 1)" ]; then
         echo "앞에서 되돌리기를 끝냈고, 그 뒤에 기록이 바뀌었습니다: $R" >&2
         echo "0.89.0만 켰다면 이미 끝난 것입니다. 0.90.0을 켰다면 이 파일을 지우고 다시 실행하세요: $RESTORED" >&2
         exit 1
       fi
       echo "되돌렸습니다: $R"
       echo "앞에서 끝냈고 이번에는 바꾼 것이 없습니다."
       exit 0
     fi
     tar -tf "$BACKUP" > /dev/null
     test -e "$LINKED"
     if grep -q '^/' "$LINKED"; then tar -tf "${BACKUP%.tar}-linked.tar" > /dev/null; fi
     if [ ! -e "$DOING" ]; then
       R="$(cd "$M" && pwd -P)"
       { echo "$R"; awk 1 "$LINKED"; } |
         while IFS= read -r p; do
           if [ -e "$p.masc-0.90.0" ]; then echo "이미 있습니다: $p.masc-0.90.0" >&2; exit 1; fi
         done
       rm -f "${BACKUP%.tar}-canceled.txt"
       { echo "$R"; echo "$THIS"; } > "$DOING.new"
       mv "$DOING.new" "$DOING"
     fi
     if grep -Fxq canceling "$DOING"; then echo "그만두던 중입니다. [되돌리기-취소]를 다시 실행하세요" >&2; exit 1; fi
     IFS= read -r R < "$DOING"
     aside() {
       if grep -Fxq "moved $1" "$DOING"; then
         if [ -e "$1" ]; then mv "$1" "$1.masc-half-$(date +%s)-$$"; fi
       elif [ -e "$1" ] && [ -e "$1.masc-0.90.0" ]; then
         echo "둘 다 있습니다: $1, $1.masc-0.90.0" >&2; return 1
       else
         if [ -e "$1" ]; then mv "$1" "$1.masc-0.90.0"; fi
         echo "moved $1" >> "$DOING"
       fi
     }
     aside "$R"
     mkdir "$R"
     tar -C "$R" -xpf "$BACKUP"
     while IFS= read -r p || [ -n "$p" ]; do aside "$p"; done < "$LINKED"
     if grep -q '^/' "$LINKED"; then
       UNPACK="${BACKUP%.tar}-linked-unpack"
       drop_unpack() {
         [ -d "$UNPACK" ] || return 0
         find "$UNPACK" -type d -exec chmod u+rwx {} \;
         rm -rf "$UNPACK"
       }
       drop_unpack
       (umask 077 && mkdir "$UNPACK")
       tar -C "$UNPACK" -xpf "${BACKUP%.tar}-linked.tar"
       grep '^/' "$LINKED" |
         while IFS= read -r p; do mkdir -p "$(dirname "$p")"; mv "$UNPACK$p" "$p"; done
       drop_unpack
     fi
     mv "$DOING" "$RESTORED"
     echo "되돌렸습니다: $R"
   )
   ```

   마지막에 `되돌렸습니다`가 나와야 합니다. `.masc` 안의 기록과 링크, 링크가 가리키던
   곳의 내용이 모두 백업한 때로 돌아옵니다. `.masc`가 링크였다면 링크는 그대로이고
   실제 폴더의 내용이 돌아옵니다. 링크가 가리키던 곳의 백업은 백업 옆의
   `-linked-unpack` 폴더에 푼 뒤 목록에 있는 것만 제자리로 옮기고, 그 폴더는 지웁니다.

   **중간에 멈췄으면 서버를 켜지 말고, 오류를 푼 뒤 이 블록을 그대로 다시 실행합니다.**
   이름을 손으로 바꾸지 않습니다. 이 블록은 기록을 지우지 않습니다. 반쯤 푼 것은
   이름 끝에 `.masc-half-<숫자>`를 붙여 옆에 두고 백업에서 다시 풀므로, 그만큼 디스크
   여유가 더 필요합니다. 되돌리기를 마치고 서버를 확인한 뒤, 안을 보고 직접 지웁니다.

   **끝났는지 모르겠으면 이 블록을 다시 실행합니다.** 끝나면 백업 옆에 `-restored.txt`로 끝나는
   파일을 남깁니다. 같은 백업으로 되돌리기를 이미 끝냈다면 `되돌렸습니다`와 함께 「앞에서 끝냈고
   이번에는 바꾼 것이 없습니다」가 나오고, 기록은 건드리지 않습니다.

   「그 뒤에 기록이 바뀌었습니다」가 나오면 되돌리기를 끝낸 뒤에 서버를 켠 것입니다. 이때도 기록은
   건드리지 않습니다. 0.89.0만 켰다면 되돌리기는 이미 끝난 것이니 더 할 일이 없습니다. **0.90.0을 한 번이라도
   켰다면** 나온 파일을 지우고 다시 실행합니다. 0.90.0이 바꾼 기록 위에서도 0.89.0이 시작하고
   `/health/ready`에 답할 수 있어서, 서버가 켜지는 것만으로는 알 수 없습니다.

   「이미 있습니다」가 나오면 전에 남긴 `.masc-0.90.0`이 있다는 뜻이고, 이번에는 아무것도
   바꾸지 않았습니다. **아직 되돌리지 않은 것**이니, 나온 경로를 겹치지 않는 다른 이름으로
   옮기고 다시 실행합니다. 이 안내의 예전 판으로 되돌렸다면 `-restored.txt`를 남기지 않았으므로,
   이미 끝냈어도 이 말이 나옵니다. 그때 `되돌렸습니다`를 봤고 그 뒤에 0.90.0을 켜지 않았다면 다시 하지 않습니다.

   「둘 다 있습니다」가 나오면 폴더를 옮기다 멈춘 것이라 한쪽에 파일이 빠져 있을 수
   있습니다. 어느 쪽도 지우지 말고 `diff -rq <경로> <경로>.masc-0.90.0`으로 비교합니다.
   온전한 쪽을 원래 이름에 두고, 다른 쪽은 겹치지 않는 새 이름으로 옮긴 뒤 같은 블록을
   다시 실행합니다. 아래 `[되돌리기-취소]`에서 나와도 같습니다.

   **되돌리기를 마치지 않고 그만두려면** 아래 블록으로 지금 기록을 제자리에 돌려놓습니다.
   `.masc`만 손으로 옮기지 않습니다. 이미 `되돌렸습니다`가 나왔다면 쓰지 않습니다.

   ```sh
   # [되돌리기-취소]
   (
     set -e
     : "${BASE:?[준비-1]부터 실행하세요}"
     LINKED="$BASE/masc-0.89.0-backup-linked.txt"
     DOING="$BASE/masc-0.89.0-backup-restoring.txt"
     CANCELED="$BASE/masc-0.89.0-backup-canceled.txt"
     if [ ! -e "$DOING" ]; then
       if [ ! -e "$CANCELED" ]; then echo "되돌리던 중이 아닙니다. 이 파일이 없습니다: $DOING" >&2; exit 1; fi
       IFS= read -r R < "$CANCELED"
       echo "그만두었습니다: $R"
       exit 0
     fi
     IFS= read -r R < "$DOING"
     echo canceling >> "$DOING"
     { echo "$R"; awk 1 "$LINKED"; } |
       while IFS= read -r p; do
         [ -e "$p.masc-0.90.0" ] || continue
         if [ -e "$p" ]; then
           if grep -Fxq "back $p" "$DOING" || ! grep -Fxq "moved $p" "$DOING"; then
             echo "둘 다 있습니다: $p, $p.masc-0.90.0" >&2; exit 1
           fi
           mv "$p" "$p.masc-half-$(date +%s)-$$"
         fi
         echo "back $p" >> "$DOING"
         mv "$p.masc-0.90.0" "$p"
       done
     mv "$DOING" "$CANCELED"
     echo "그만두었습니다: $R"
   )
   ```

   `그만두었습니다`가 나와야 합니다. 중간에 멈췄거나 끝났는지 모르겠으면 같은 블록을 다시
   실행합니다. 이미 끝났어도 `그만두었습니다`가 나옵니다. 「되돌리던 중이 아닙니다」가 나오면
   함께 나온 파일 경로가 맞는지 먼저 봅니다. 2단계에서 `BACKUP`을 바꿨다면 세 경로도 바꾸고 다시
   실행합니다. 경로가 맞으면 [되돌리기-1]을 시작하지 않았거나 이미 끝낸 것입니다.

   마운트 지점은 이름을 바꿀 수 없어 `mv`에서 멈춥니다. 그때는 그 안의 내용을 다른
   폴더로 옮기고 손으로 풉니다. `.masc`는 `tar -C "$M" -xpf "$BACKUP"`으로 풉니다. 링크가
   가리키던 곳은 빈 새 폴더에 `tar -C <새 폴더> -xpf "${BACKUP%.tar}-linked.tar"`로 푼 뒤,
   목록에 있는 경로만 제자리로 옮깁니다. `-C /`로 풀면 목록에서 지운 경로까지 덮어씁니다.
   손으로 다 풀었으면
   `$BASE/masc-0.89.0-backup-restoring.txt`를 지웁니다.
2. [백업-4]에서 복사한 계정 저장소도 되돌립니다. 백업한 뒤에 권한이나 자격 증명을 바꿨다면
   `.masc`만 되돌려서는 서버가 시작하지 않습니다. [백업-4]에서 「계정 기록이 없습니다」가
   나왔다면 건너뜁니다.

   ```sh
   # [되돌리기-계정]
   (
     set -e
     : "${BACKUP:?[되돌리기-확인]부터 실행하세요}"
     ACCOUNTS="${BACKUP%.tar}-accounts.jsonl"
     check() {
       if [ -e "$1.masc-0.90.0" ] && [ -e "$2" ] &&
          ! cmp -s "$2" "$1" && ! cmp -s "$2" "$1.masc-0.90.0"; then
         echo "이미 있습니다: $1.masc-0.90.0" >&2; exit 1
       fi
     }
     put() {
       if [ -e "$2" ] && [ ! -e "$1.masc-0.90.0" ]; then
         cp -p "$2" "$1.masc-0.90.0.new"
         mv "$1.masc-0.90.0.new" "$1.masc-0.90.0"
       fi
       cp -p "$1" "$2.masc-new"
       mv "$2.masc-new" "$2"
     }
     { IFS= read -r STORE; IFS= read -r RECORD; } < "$ACCOUNTS.paths"
     check "$ACCOUNTS" "$STORE"
     check "$ACCOUNTS.record" "$RECORD"
     put "$ACCOUNTS" "$STORE"
     put "$ACCOUNTS.record" "$RECORD"
     echo "되돌렸습니다: $STORE"
   )
   ```

   `되돌렸습니다`가 나와야 합니다. 지금 저장소는 백업 옆에 이름 끝에 `.masc-0.90.0`을 붙여
   남깁니다. 중간에 멈췄으면 그대로 다시 실행합니다.

   「이미 있습니다」가 나오면 전에 되돌릴 때 남긴 파일이 있다는 뜻이고, 이번에는 아무것도
   바꾸지 않았습니다. 백업 옆에서 이름이 `-accounts.jsonl.masc-0.90.0`과
   `-accounts.jsonl.record.masc-0.90.0`으로 끝나는 두 파일을 겹치지 않는 다른 이름으로
   옮기고 다시 실행합니다.
3. 0.90.0을 설치했다면 0.89.0을 다시 설치합니다. 처음 설치할 때와 같은 `--prefix`를
   씁니다. `--force`는 실행 파일을 바꾸고 작업 공간의 설정은 그대로 둡니다.

   ```sh
   # [되돌리기-2]
   OLD="$(mktemp -d "$HOME/masc-upgrade.XXXXXX")"
   curl -fsSL -o "$OLD/install.sh" \
     https://github.com/jeong-sik/masc/releases/download/v0.89.0/install.sh &&
   bash "$OLD/install.sh" --version v0.89.0 --base-path "$BASE" --force --no-wizard
   masc --version
   ```

   `0.89.0`이 나와야 합니다. 5-1에서 `scripts/install-alphatex.sh`를 다시 실행했다면 0.89.0
   소스에서 한 번 더 실행합니다. 음악 프로그램이 0.90.0의 것이면 0.89.0의 편집기가 열리지
   않습니다.
4. **백업한 뒤에 폐기한 자격 증명과 바꾼 권한은 백업한 때의 상태로 돌아가 있습니다.**
   폐기하거나 거둔 것이 없으면 건너뜁니다. 서비스 자격 증명은 서버를 켜기 전에 0.89.0으로
   다시 폐기합니다. `<ID>`는 목록의 첫 칸입니다.

   ```sh
   # [되돌리기-폐기]
   masc auth service-credential list --base-path "$BASE"
   masc auth service-credential revoke --base-path "$BASE" --credential '<ID>'
   ```

   나머지는 서버를 켠 뒤 바로 합니다. 개인 토큰(PAT)은 토큰의 주인만 대시보드에서 폐기할 수
   있습니다. 다른 사람의 토큰은 그 사람에게 폐기를 부탁하거나, 관리자가 그 멤버를 막습니다.
   막는 것은 폐기가 아닙니다. 막은 것을 풀면 토큰도 다시 쓸 수 있으니, 풀면 바로 주인이
   폐기하게 합니다. 멤버의 역할을 바꾸거나 막거나 지우는 일은 관리자가 대시보드의
   Account → Members에서 합니다. 허용 목록은 [계정 서버 설정](account-server-setup.md)의
   방법으로 거둡니다.
5. 평소처럼 서버를 시작하고 `curl -fsS "$SERVER/health/ready"`가 성공하는지 봅니다.
   `되돌렸습니다`가 나온 것만으로는 0.89.0이 시작한다는 뜻이 아닙니다.

## 문제가 없으면

며칠 써 보고 문제가 없으면 정리합니다. 이 뒤로는 0.89.0으로 돌아갈 수 없습니다.

- `$BASE/masc-0.89.0-backup`으로 시작하는 백업 파일을 지웁니다. 모두 옛 대화와 자격
  증명을 담고 있습니다. `BACKUP`을 다른 곳으로 바꿨다면 그곳에서 지웁니다.
- 되돌린 적이 있으면 이름 끝에 `.masc-0.90.0`이나 `.masc-half-<숫자>`가 붙은 것도 안을
  보고 지웁니다.
- [고치기-링크]로 바꾼 것이 있으면, 링크가 가리키던 옛 폴더도 다른 곳에서 쓰지 않는지
  확인하고 지웁니다.
- 3-1에서 새로 적은 모델 설정을 놓았다면 `runtime.toml` 옆의 `runtime.toml.before-orders`를
  지웁니다.
- 3-7을 했다면 `.masc/packages/music-studio/` 폴더를 지울 수 있습니다. 전에 설치한 작업자입니다.
- `.masc/tool_usage/` 폴더를 지울 수 있습니다. 0.90.0은 쓰지 않습니다. 도구 호출 기록은 전처럼
  `.masc/tool_calls`(Keeper의 호출)와 `.masc/audit`(그 밖의 MCP 호출)에, 횟수는 도구 지표에
  남습니다. 저장소 크기 목록에는 `tool_usage`가 나오지 않습니다 (#62227).
- `.masc/mcp-tasks/`에 0.89.0이 남긴 파일은 필요한 결과를 옮긴 뒤, 이 작업 공간을 쓰는 서버를
  모두 멈추고 지울 수 있습니다. 0.90.0이 남긴 결과도 같은 폴더에 있으면 함께 지워집니다.
  0.90.0도 `taskId`를 준 호출의 결과를 이 폴더에 남기고 스스로 지우지 않습니다. 도구가 돌려준
  내용이 가려지지 않은 채 들어 있습니다 (#62437).
