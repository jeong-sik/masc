# 0.92.0에서 0.93.0으로 올리기

괄호 안 번호는 근거가 되는 변경의 PR 번호입니다.

## 올리는 순서

이 안내에는 0.92.0 뒤에 바뀐 것만 있습니다. 백업, 검사, 설치, 되돌리기의 명령은
[0.89.0에서 0.90.0으로 올리기](upgrade-0.89-to-0.90.ko.md)의 것을 이름만 바꿔 씁니다. 그 안내의
1단계와 3단계는 하지 않습니다.
서버를 멈추기 전에 [Keeper와 Add-on의 읽기 권한](#keeper와-add-on의-읽기-권한)을 확인합니다.

1. **0.92.0이 도는 동안** [masc 밖의 앱과 감시 도구](#masc-밖의-앱과-감시-도구),
   [Patchbay 패널의 전송 기록](#patchbay-패널),
   [늦게 답한 도구 승인](#늦게-답한-도구-승인),
   [공식 클라이언트가 시작하는 폴더](#공식-클라이언트가-시작하는-폴더),
   [Keeper 폴더에 등록한 저장소](#keeper-폴더에-등록한-저장소),
   [Docker 샌드박스의 컨테이너](#docker-샌드박스의-컨테이너)를 봅니다.
   공식 클라이언트로 답하는 Keeper에 승인을 기다리는 요청이 있으면 멈추기 전에 답합니다. 까닭은 [켠 뒤](#켠-뒤)에
   있습니다.
2. **멈추고 백업합니다.** [0.90 안내의 준비](upgrade-0.89-to-0.90.ko.md#준비)에서 [준비-1]과
   [준비-2]를, [2단계](upgrade-0.89-to-0.90.ko.md#2-멈추고-백업하기)를 모두 실행합니다. 두 곳을 바꿉니다.
   - [준비-2]의 `TAG=v0.90.0`은 `TAG=v0.93.0`으로.
   - **[백업-1]의 `masc-0.89.0-backup.tar`는 `masc-0.92.0-backup.tar`로.** 그대로 두면 전에 올릴 때 만든
     백업을 덮어씁니다.
3. **서버를 멈춘 채로** [Patchbay 패널](#patchbay-패널)의 설정을 옮기고
   [Codex Keeper의 명령](#codex-keeper의-명령)을 봅니다. `macos_say` 음성의 `command`에 직접
   만든 프로그램을 적었으면 그 프로그램도 봅니다. 이제 말할 글 앞에 `--`가 하나 더 옵니다.
4. **검사하고 설치합니다.** 0.90 안내의 [4단계](upgrade-0.89-to-0.90.ko.md#4-검사하고-설치하기)에서
   [검사-1], [검사-2], [설치-1]만 차례로 실행합니다. 검사가 거절하면 고친 뒤에 설치합니다. 설치기는 받은 파일을
   설치하는 폴더(`--prefix`, 정하지 않으면 `~/.local/bin`)에 잠시 두니, 거기에 빈 자리가 있어야 합니다.
   멤버에게 권한 묶음을 붙인 적이 있으면 켜기 전에 [권한 묶음을 쓴 작업 공간](#권한-묶음을-쓴-작업-공간)을 봅니다.
5. **TUI도 서버와 함께 0.93.0으로 설치합니다.** 0.92.0의 TUI는 0.93.0 서버의 Board (#62930),
   Keeper의 기억 상태 (#62932), 공유 기억 (#64015), 기억에서 바뀐 것 (#64013), 공유
   프롬프트 (#64017)를 읽지 못하고, Goal의 완료를 확정하거나 (#62931) Wiki 문서를 저장하지 (#64018)
   못합니다. TUI를 다른 컴퓨터에서 쓴다면 그곳에도 설치합니다. 열려 있던 대시보드 탭은 새로 고칩니다.
6. **SSH나 microVM 샌드박스를 쓰면** [SSH와 microVM 샌드박스](#ssh와-microvm-샌드박스)를 봅니다.
7. [켠 뒤](#켠-뒤)를 봅니다.

## Patchbay 패널

**Fusion 패널의 모델과 지시문을 패치마다 저장합니다** (#63588).
패널 이름이 같아도 [결과는 질문을 보낸 패치 안에서만 전달됩니다](patchbay-walkthrough.md#패널-심의).
0.92.0의 기본 `runtime.toml`에도 `[fusion]`이 있습니다.
패널을 한 번도 쓰지 않았어도 아래 2번을 확인합니다.

1. **0.92.0이 도는 동안** 새 심의 요청을 멈춥니다. `.masc/patchbay/fusion-receipts/*.json`에서
   `phase.state`가 `emitted`인 건은 전송이 끝났습니다. 나머지는 0.92.0에서 전송을 마칩니다.
   꺼져 있거나 이름을 찾지 못한 전역 프리셋의 `gate_denied`는 새 서버에서 다시 보낼 수 없습니다.
   패치를 끄거나 지우면 대기 중인 결과를 받지 못합니다.
2. **서버를 멈춘 뒤** 백업에 `runtime.toml`과 해당 패치 파일이 있는지 확인합니다.
   패치 파일은 설정 폴더의 `patches/<id>.toml`입니다.
   사용 중인 `runtime.toml`에서 `[fusion]`과 하위 표를 모두 뺍니다.
   `[fusion.presets.trio]`나 `[[fusion.presets.quorum.judges]]`도 포함합니다.
   하나라도 남으면 설치 전 검사에서 멈춥니다.
3. **멈춘 상태에서** 전역 프리셋을 참조하거나 모델 자리에 `instructions`가 빠진 패치를 찾습니다.
   [trio 예시](../../config/patch-templates/fusion-trio.toml)를 참고해 해당 `patches/<id>.toml`을 직접 고칩니다.
   패치 ID와 패널 이름은 유지합니다. 모델 순서의 이름을 바꿨으면 그 이름을 쓰는 자리의 `order`도 바꿉니다.
   입력과 결과를 받을 곳은 기존 패치에서 확인합니다.
4. **새 서버를 켠 뒤** 대시보드에서 [패널과 심판의 배선](patchbay-walkthrough.md#패널-심의와-심판-배선하기)을 확인합니다.

**0.92.0으로 돌아갈 때** 백업에서 `fusion` 표와 하위 표만 현재 `runtime.toml`에 복원합니다.
구버전은 모델 자리의 `instructions`를 거절합니다.
서버를 켜기 전에 새 패치는 패치 폴더 밖에 보관하고 기존 패치는 백업에서 복원합니다.

## 늦게 답한 도구 승인

0.92.0에서 시간이 초과된 질문과 그 답은 업그레이드 뒤에 다시 쓰지 않습니다. 대기 중인 작업은
멈추기 전에 확인하세요. `.masc/gate/late-approval.log.jsonl`은 그대로 둡니다. 새 질문과 답은
기한이 있는 v4로 기록합니다. 실행 결과가 불확실하다는 경고와 운영자가 확인한 기록은 같은
v3 형식을 계속 쓰므로 서버를 바꿔도 남습니다.

되돌리면 0.92.0이 v4 질문과 답을 건너뜁니다. 남아 있는 v3 답의 기한이 아직 지나지 않았다면
다시 쓸 수 있습니다. [원래 작업 결과와 미확인 실행](DURABLE-STORE-HARD-CUT.md#late-approval-journal)을
확인한 뒤 필요한 작업만 요청하세요. 기록에 기한을 임의로 넣거나 버전 번호를 바꾸지 마세요.

## masc 밖의 앱과 감시 도구

아래 이름을 읽는 앱이나 스크립트가 있으면 고친 판을 준비한 뒤에 올립니다. `WATCHERS`에는 그 파일이 있는
폴더를 적습니다. 아무것도 나오지 않으면 이 절은 끝입니다. 쿼리를 다른 곳에 저장해 둔 앱은 이 검색에 나오지
않으니 따로 봅니다.

```sh
WATCHERS=/path/to/scripts
grep -rnE \
  -e '(runtimeProbe|RuntimeProbe|runtime_probe)' \
  -e '(board/reactions|boardPosts?([^a-zA-Z]|$))' \
  -e 'keepers_bulk/event-queue' \
  -e '(goals/confirmation|goalConfirmation)' \
  -e '(keeper-memory-health|[kK]eeperMemoryHealth)' \
  -e '(selfChatGuid|self_chat_guid|gate/connector/status|fusionSeats)' \
  -e '(keepers/[^/]+/(native-tasks|child-content|turns)|keeper_(native_tasks|child_content)_appended)' \
  -e '(inputJson|outputExcerpt|PatchbayCheckRun|VerificationToolObservation)' \
  -e '(attached-tools|masc_operator_snapshot|masc_operator_digest|withheld_change_count)' \
  -e 'transition[_-]audit|decision_audit|schedule_runner' \
  -e 'paused-work([^-]|$)' \
  -e 'keeper_tool_call' \
  -e '(memory/diff|memoryDiff([^a-zA-Z]|$))' \
  -e 'worldMemory([^a-zA-Z]|$)' \
  -e '[vV]erificationRuns([^a-zA-Z]|$)' \
  -e '(api/v1/prompts|overrideValue|hasOverride)' \
  -e '(api/v1/wiki|[wW]ikiPage([^a-zA-Z]|$))' \
  -e '/graphql([^a-zA-Z]|$)' \
  "$WATCHERS"
```

**iMessage의 상태와 설정을 구분합니다** (#63514).
`GateConnectorImessageStatus.selfChatGuid`를 요청하면 쿼리 전체가 거절됩니다.
상태는 `selfChat { state reason }`으로 읽습니다.
`KNOWN`은 대화 ID를 직접 설정했거나 `chat.db`에서 찾았다는 뜻입니다.
`ABSENT`는 조회했지만 대화를 찾지 못했다는 뜻입니다.
`NOT_LOOKED_UP`이면 아직 조회하지 않았습니다. `UNREADABLE`이면 `reason`을 확인합니다.
`GET /api/v1/gate/connector/status?name=imessage`에서는 `self_chat_guid` 대신 `self_chat`을 읽습니다.
이 응답의 상태 이름은 소문자입니다. 설정을 읽는 `GateConnectorImessageConfig.selfChatGuid`는 남아 있습니다.

**`GET /api/v1/keepers/<이름>/native-tasks/…`와 `…/child-content/…`가 없어집니다.** 새 기록을 알리던 사건
`keeper_native_tasks_appended`와 `keeper_child_content_appended`도 함께 없어집니다. Claude Code Keeper의 하위 에이전트가
한 말과 상태를 따로 적던 기록을 0.93.0은 남기지 않습니다. 대신할 주소는 없습니다. 하위 에이전트가 쓴 도구는 전처럼 그
턴에서 봅니다.

**`GET /api/v1/keepers/<이름>/turns/<턴>/events`가 없어집니다.** 자율 턴의 사건을 읽거나 `follow=true`로 따라가던
주소입니다. 대신할 주소는 없습니다. 기록은 전처럼 `.masc/keeper_turn_events/`에 남습니다.

**패널에서 쓰는 모델은 패치에서 찾습니다** (#63588).
`ModelOrder.fusionSeats`를 요청하던 쿼리에서 이 필드를 뺍니다.
`PatchbayUtility`의 `modelSeat { order instructions }`로 각 자리의 설정을 읽습니다.
입력이나 출력처럼 모델을 쓰지 않는 자리에서는 `modelSeat`가 `null`입니다.

**GraphQL `runtimeProbe`와 타입 `RuntimeProbe…`, 바뀐 것을 알리는 이름 `runtime_probe`가 없어집니다** (#62928).
이것을 묻는 쿼리는 거절됩니다. 대신할 값은 없습니다. 서버가 30초마다 모든 모델 서비스에 요청을 보내 만들던
값인데, 0.90.0부터는 화면에도 보이지 않았습니다. 계정마다 지금 부를 수 있는지는 관리자가 `runtimeAccounts`의
`standing`으로 봅니다.

**이벤트 `keeper_tool_call`에 도구의 입력과 결과가 실리지 않습니다.**
`tool_args`, `tool_result`, `tool_args_preview`, `tool_output_preview`, `error_text`, `tool_io_redacted`가 빠집니다.
도구 이름, 턴 번호, 걸린 시간과 끝난 상태는 그대로 옵니다. 입력과 결과는
`GET /api/v1/keepers/<Keeper 이름>/tool-calls`에서 읽습니다.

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
| 글의 `authorKarma` | 글과 댓글에서 `authorKarma`와 `unreadableKarmaSources`를 함께 읽습니다. 뒤의 목록이 비어 있을 때만 합계를 표시합니다. 새 TUI가 두 필드를 요청하므로 서버와 함께 갱신합니다 |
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

**여러 Keeper의 대기열을 한 요청으로 취소하던 `POST /api/v1/keepers_bulk/event-queue`가 없어집니다.**
한 건씩은 `POST /api/v1/keepers/<이름>/events/operator`로 취소합니다.
작업 공간에 `.masc/event-queue-bulk-backups/` 폴더가 있으면 지워도 됩니다.

**멈춘 Keeper의 대기 목록을 보고 한 건을 정하던 `GET`·`POST /api/v1/keepers/<이름>/paused-work`가 없어집니다.**
이렇게 바꿉니다.

| 0.92의 `operation` | 0.93 |
|---|---|
| `resume_owner` | `POST /api/v1/keepers/<이름>/directive`에 `action`을 `resume`으로, `operator_operation_id`와 함께 보냅니다 |
| `cancel_accepted`, `transfer_owner` | `POST /api/v1/keepers/<이름>/events/operator`에 `action`을 `cancel`이나 `transfer`로 보냅니다. 어느 건인지는 `GET /api/v1/keepers/<이름>/waiting-inventory`의 `source_ref`와 `source_incarnation`으로 적습니다 |
| `ack_source_terminal` | 없습니다. 승인 결과를 알리는 이벤트는 Keeper를 다시 켜서 턴에 넘기거나 취소합니다 |

`.masc/paused-work-dispositions-v9/`는 지우지 않습니다. Keeper를 다시 켠 기록을 거기에 계속 씁니다.

**`GET /api/v1/dashboard/keeper-memory-health`가 없어집니다** (#62932). GraphQL에서 Keeper 하나는
`keeperMemoryHealth(keeper:)`로, 전체는 `keeperMemoryHealthFleet`으로 읽습니다. `keeperMemoryHealth`도 모양이
바뀌어 전에 쓰던 쿼리는 거절됩니다. 합계는 나온 Keeper를 더해서 구하고, Librarian의 상태는 `worldMemory`의
`writers`에서 봅니다. **이제 읽을 권한이 있는 Keeper만 나옵니다.** 개인 액세스 토큰으로 운영자 Keeper를
읽으려면 범위에 `manage_operator_keeper`가 있는 관리자의 토큰을 씁니다.

**`GET /api/v1/memory/diff`와 GraphQL `memoryDiff`가 없어집니다** (#64013). 공유 기억에서 바뀐
것은 `worldMemoryDiff`로, 한 Keeper의 기억에서 바뀐 것은 `keeperMemoryDiff(keeper:)`로 읽습니다. 기간은
`window: WINDOW_24H`처럼 보내고, 번호로 고를 때는 `fromRev`와 `toRev`를 보냅니다. 추가, 수정, 철회가
`changes` 하나에 일어난 차례대로 나옵니다. 몇 건인지는 따로 나오지 않으니 셉니다. 서버가 기록을 읽지 못하면
`MemoryDiffUnavailable`이 까닭을 말합니다. 많이 쓰는 이름은 이렇게 바뀝니다. 나머지는 아래처럼 두 버전의
스키마를 비교하면 나옵니다.

| 0.92 | 0.93 |
|---|---|
| 공유 기억의 `claimText`, `beforeText`, `authorKeeper` | `claim`, `previousClaim`, `actor` |
| 공유 기억의 `payloadJson`, `afterJson`, `currentLifecycle` | 없습니다 |
| 공유 기억의 `recordedAt`(날짜를 적은 글자) | `recordedAt`(1970년부터 센 초) |
| Keeper 기억의 `text`, `firstSeenUnix` | `claim`, `firstSeen` |
| 고치거나 철회한 Keeper 기억의 `atUnix`, `removedAtRev`, `dropReason` | `recordedAt`, `atRev`, `reason` |
| Keeper 기억의 `retrievalCount`, `heat` | `retrieval`의 `count`, `heat` |
| Keeper 기억의 `lastSeenUnix`, `lastRetrievedAtUnix` | 없습니다 |
| 추가된 기억의 `addedAtRev`, `atUnix` | 없습니다. 처음 적힌 때는 `firstSeen`입니다 |
| 근거가 없어져 빠진 기억의 목록 `invalidated` | 철회된 기억 가운데 `missingPremiseIds`가 있는 것 |
| `coverage` | `partialHistory`. 기록을 빠짐없이 읽었으면 `null`입니다 |

**GraphQL `worldMemory`에서 같은 내용을 두 번 말하던 칸이 없어집니다** (#64015). `conflicts` 대신
`edges`에서 `kind`가 `CONTRADICTS`인 것을 읽습니다. 서로 어긋나는 두 기억은 `fromFactId`와 `toFactId`로 `claims`에서
찾습니다. 기억을 제안한 Keeper는 `proposals` 대신 `supportingKeepers`에 있습니다. `indexCount`와 `digest`의
`sha256`, `canonicalCount`, `artifactCount`, `resourceCount`도 없어집니다.

**검증기 실행은 해당 Task에서 읽습니다** (#64016).
`Query.verificationRuns`가 없어집니다. `Task.verificationRuns(first:, after:)`는
그 Task의 실행만 최신순으로 돌려줍니다. `null`이면 응답의 `errors`를 확인합니다.
목록을 읽었고 이번 페이지에 실행이 없으면 `edges`가 빈 배열입니다.

관리자는 `edges[].node.verificationId`를 `laneRun(runId:)`에 넘겨 상세 기록을 읽습니다.
`__typename`이 `LaneRunDetailNotFound`이면 찾지 못한 실행입니다.
`LaneRunDetailAmbiguous`이면 같은 ID에 여러 실행이 있어 구분할 수 없습니다.
`LaneRunDetailFound`이면 `run.runKind`가 `TASK_VERIFICATION`이고
`run.subjectId`가 해당 Task의 ID인지 확인합니다. `inputJson`과 `outputJson`은 JSON 문자열입니다.

| 실행 목록에서 사라지는 필드 | 상세 기록에서 읽는 위치 |
|---|---|
| `startedAt`, `VerificationRunCompleted.elapsedSeconds` | `run.startedAt`, `run.elapsedSeconds` |
| `producer`, `authorityKind` | `inputJson`을 해석한 뒤 `payload.producer`, `payload.authority_kind` |
| `VerificationRunCompleted.tools` | 완료된 실행의 `outputJson`을 해석한 뒤 `tools` |
| `VerificationOutcomeInfrastructureUnavailable.stage` | 인프라 문제로 검증하지 못한 경우에만 `outputJson`을 해석한 뒤 `stage` |

실행 중에는 `run.elapsedSeconds`와 `outputJson`이 `null`입니다.
도구별로 `tool_name`, `output_excerpt`, `output_truncated`, `duration_ms`, `finished_at`을 읽습니다.
기존 도구의 `inputJson`은 `input`으로 바뀝니다. 이미 JSON 값이므로 다시 해석하지 않습니다.
JSON 안에서 열거형을 비교하던 코드는 소문자 문자열을 읽도록 바꿉니다.
예를 들어 `authority_kind`는 `human_operator` 또는 `system_llm_agent`입니다.
`disposition`은 `completed`, `deferred`, `failed` 중 하나이고
`stage`는 `review_preparation` 또는 `lookup_surface`입니다.

**`POST /api/v1/prompts`가 없어집니다** (#64017). 공유 프롬프트에 글을 저장할 때는 GraphQL
`savePromptOverride(input: { promptId, value, expectedRevision })`를, 저장한 글을 지울 때는
`deletePromptOverride(input: { overrideId, expectedRevision })`를 보냅니다. 저장할 때는 `prompts`에서 읽은
프롬프트의 `id`와 `revision`을, 지울 때는 그 `override`의 `id`와 `revision`을 씁니다. 그사이 다른 글이
저장됐거나 기본 글이 바뀌었으면 서버는 아무것도 쓰지 않고 `PromptOverrideMoved`로 지금 글을 돌려줍니다.
`prompts`의 칸도 바뀝니다.

| 0.92 | 0.93 |
|---|---|
| `hasOverride` | `source`가 `OVERRIDE` |
| `overrideValue`, `overrideDefaultMoved` | `override`의 `value`, `defaultMoved` |
| `PromptCatalog.heldBack`은 `[PromptHeldBack!]!` | `[PromptOverride]!`입니다. 목록에서 `null`인 항목만 건너뛰고 다음 글을 읽습니다. |
| `heldBack`의 `bytes`, `reason` | `heldBack`의 `value`, `heldBackReason` |
| `charCount`, `fileExists`, `requiredFile`, `authoringIssues`의 `code` | 없습니다 |

**`PUT /api/v1/wiki/<이름>`이 없어집니다** (#64018). Wiki 문서는 GraphQL
`saveWikiPage(input: { slug, title, summary, source, tags, body, note, expectedRevision, expectedSha256 })`로
저장합니다. 고칠 때는 `wikiPage(slug:)`에서 읽은 `revision`과 `sha256`을 보내고, 새로 만들 때는 둘 다 뺍니다.
그사이 문서가 바뀌었으면 서버는 아무것도 쓰지 않고 `SaveWikiPageConflict`의 `page`로 지금 문서를 돌려줍니다.
문서가 지워졌으면 그 `page`가 `null`입니다. `saveWikiPage`의 답에서 `slug`, `missingMediaRefs`,
`SaveWikiPageConflict`의 `message`, `SaveWikiPageValidationFailure`의 `field`가 없어집니다. 저장한 문서는
`page`에서 읽고, 찾지 못한 첨부는 `warnings`에 나옵니다. 없는 문서를 `wikiPage(slug:)`로 읽으면 에러 대신
`null`이 나옵니다.

**GraphQL에서 타입 62개가 사라집니다** (#62929). 남는 타입에서도 필드 334개가 사라집니다.
이 수치는 #62929 한 건의 집계입니다.
구버전 앱이나 직접 만든 쿼리가 사라진 필드를 하나라도 요청하면 쿼리 전체가 거절됩니다.
위 명령에 `/graphql`이 나온 앱은 두 버전의 스키마를 비교해 사용하는 필드가 남는지 확인합니다.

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
| `KeeperRosterReady`, `KeeperRosterDeclared`, `KeeperRosterUnreadable`의 `name` | 그 바깥 `Keeper`의 `name` |
| `KeeperGroup`의 `groupId` | `patchbay`의 `groups`에 있는 `id` |

`setupInventory`가 계정마다 주던 요금제 이름(`SetupAccountRead.plan`)은 대체 필드가 없습니다.
`dashboardLogs`에서는 로그 출처(`source`)와 설치 ID(`query.installation`)를 계속 읽을 수 있습니다.
읽지 못한 줄 수(`query.unreadableRows`)는 실시간 로그에서 `null`입니다.
설치별 로그 파일을 모두 읽으면 `0`입니다.

**지표 `masc_keeper_transition_audit_queue_depth`와 `masc_keeper_decision_audit_ring_overflows_total`이
없어집니다.** `masc_store_bytes`와 `masc_store_files`에서도 `store="transition-audit"`가 빠집니다. 이 지표가 세던
기록을 0.93.0은 남기지 않습니다.

**`GET /health`의 `schedule_runner`에서 `emitted`와 `rescheduled`가 없어집니다.** `last_counts`와 `totals`에 함께 있던
칸입니다. `emitted`가 세던 기록은 이제 남기지 않고, `rescheduled`는 늘 0이었습니다. 예약이 몇 번 나갔는지는
`dispatch_succeeded`에 있습니다.

**값이 하나뿐이던 두 칸이 HTTP 답에서 없어집니다.** `GET /health`의 `paths`에 있던 `startup_abort_eligible`은
`startup_rejected`와 늘 같았습니다. 저장소 가지 목록의 `is_remote`는 늘 `false`였습니다.

## Keeper와 Add-on의 읽기 권한

### 앱과 토큰

**`masc mcp-config`가 만드는 토큰은 90일 뒤에 끝납니다** (#63528). 끝나지 않는 토큰이 필요하면 `--no-expiry`를 적고, 다른
기간이 필요하면 `--expiry-hours`를 적습니다. 이미 만든 토큰의 기간은 바뀌지 않습니다.

**`masc login`은 저장한 세션이 통하면 새로 만들지 않습니다.** 하루에 한 번 실행해서 세션을 이어 쓰던 스크립트는 세션을
쓰기 직전마다 실행하게 고칩니다.

**Keeper 목록을 GraphQL로 읽으려면 토큰에 `read_state`가 필요합니다** (#63520).
0.92에서 `use_tool`만으로 목록을 읽던 앱도 확인합니다. 목록에는 실패 종류와 횟수가 나옵니다.
실패한 턴이나 도구, 모델 제공자가 남긴 원문은 해당 Keeper를 읽을 수 있는 사람에게만 보입니다.
관리자도 토큰으로 운영 Keeper의 원문이나 공유 기억을 읽으려면 `manage_operator_keeper`가 필요합니다.

확인을 기다리는 운영자 작업은 관리자의 브라우저 세션에서 확인합니다.
토큰으로 `masc_operator_snapshot`이나 `masc_operator_digest`를 부르면 목록과 개수에서 빠집니다.
`GET /api/v1/keepers/oauth/attached-tools`에 읽을 수 없는 Keeper를 지정하면 403을 받습니다 (#63527).

**Patchbay의 검사 결과를 읽는 앱은 `PatchbayCheckRun.artifacts`와 `PatchbayCheckRunEnded.sentence`에
`null`이 와도 실행 기록을 보여 줘야 합니다** (#63525). 해당 Keeper를 읽을 수 없으면 검사에 제출한 경로와 종료 문장이
가려집니다. 검사가 어떻게 끝났는지는 볼 수 있습니다.

### 공유 기억과 예약

**공유 기억에는 읽을 수 있는 Keeper가 남긴 문장만 보입니다** (#63521).
`masc://world-memory/log`의 순번과 개수도 읽는 사람에 따라 달라집니다.
숨긴 변경 수를 나타내던 `withheld_change_count`는 없어집니다.
계정 기록에 없는 Keeper가 남긴 문장은 관리자도 읽을 수 없습니다.
계정 도입 전부터 쓰던 운영 Keeper라면 서버를 멈춘 뒤
`masc auth register-operator-keepers --keeper <이름>`으로 등록합니다.

**선언에 `binding.records`가 있는 Add-on은 운영자만 씁니다** (#63523).
운영자 퀴즈처럼 이 설정을 쓰는 Add-on의 기존 기록과 질문도 관리자에게만 보입니다.
이 Add-on의 출력을 `lane_output`으로 받는 선언은 운영자가 `operator_authority = true`를 설정하고
리비전을 바꿔 다시 적용합니다. 같은 리비전으로 다시 붙이면 기존 공개 범위가 유지됩니다.

예약은 그 Add-on을 읽을 수 있는 사람에게 보입니다. 취소하거나 메모를 남기려면 실행 권한도 필요합니다.
운영자 전용 Add-on의 예약을 토큰으로 조회하려면 관리자 토큰에 `manage_operator_keeper`가 있어야 합니다.
Keeper가 만든 운영자 전용 Add-on 예약은 매번 거절됩니다. 만든 Keeper도 그 예약을 보거나 취소할 수 없습니다.
올린 뒤 관리자가 기존 예약을 취소하고 필요한 예약을 다시 만듭니다.

## 권한 묶음을 쓴 작업 공간

**멤버에게 권한 묶음을 붙이거나 붙인 묶음을 고친 적이 있으면, 0.93.0은 처음에 켜지지 않습니다** (#63531). 0.93.0은 그 일을 작업
공간 밖의 계정 저장소에도 적는데, 옛 기록에는 그것이 없습니다. 권한 묶음을 쓴 적이 없으면 할 일이 없습니다.

0.93.0을 설치하고 서버를 켜기 전에 봅니다. 이 명령은 읽기만 합니다.

```sh
BASE=/path/to/workspace
masc auth status --base-path "$BASE"
```

`No server starts on this workspace.`가 나오면 까닭과 다음 명령도 함께 나옵니다. 사람과 관리자의 수가 맞는지 보고, 나온
`masc auth recover … --accept-head …`를 그대로 실행한 뒤 서버를 켭니다.

**0.92.0으로 돌아갈 때:** 0.93.0에서 멤버에게 권한 묶음을 붙이거나 묶음을 고쳤으면 0.92.0은 계정 기록을 읽지 못해 켜지지
않습니다. 백업을 풀 때 0.90 안내의 [되돌리기-계정]까지 합니다.

## 모델 계정의 `healthcheck`

**`runtime.toml`의 `[providers.<계정>.healthcheck]`를 이제 읽지 않습니다** (#62928). GLM Coding Plan, Ollama,
Ollama Cloud, OpenCode Go, OpenRouter, DeepSeek API, Tinker 계정을 연결할 때 0.92.0까지의 서버가 스스로 적던
표입니다. 서비스가 답하는지 볼 때만 쓰였고, 0.93.0은 그 요청을 보내지 않습니다.

남아 있어도 서버는 켜집니다. 켤 때마다 로그에 `[providers.<계정>.healthcheck] can be deleted`가 나옵니다. 그
줄과 아래의 `path`나 `url` 줄은 언제 지워도 됩니다.

## 공식 클라이언트가 시작하는 폴더

Docker 샌드박스를 쓰는 Keeper가 Claude Code나 Codex 같은 공식 클라이언트로 답할 때, 0.92.0은 그 클라이언트를
샌드박스가 쓰는 폴더에서 시작했습니다. 0.93.0은 사용자 설정 폴더 아래 `masc/official-clients/`에 있는 Keeper 자기
폴더에서 시작합니다. 다른 샌드박스를 쓰는 Keeper는 전부터 그랬습니다.

**설정 폴더가 작업 공간 안에 있으면 다음 Keeper는 더 시작하지 않습니다.** 홈 폴더를 작업 공간으로 쓸 때 그렇습니다.

- Docker 샌드박스에서 Claude Code로 답하는 Keeper
- Docker 샌드박스에서 Kimi Code, Grok Build, Mistral Vibe로 답하고 `keeper.tools.native`가 `read`나 `full`인 Keeper

0.91 안내의 [Antigravity Keeper의 폴더](upgrade-0.90-to-0.91.ko.md#antigravity-keeper의-폴더)에 있는 Python 확인을
실행합니다. 그 절의 `driver` 줄은 보지 않습니다. 「괜찮습니다」가 나오면 할 일이 없습니다. 「작업 공간 안입니다」가
나오면 그 절에 적힌 대로 설정 폴더를 작업 공간 밖으로 옮깁니다. Codex, Muse Code, Antigravity로 답하는 Keeper는
0.92.0에서도 이 폴더가 작업 공간 밖에 있어야 했습니다.

## Keeper 폴더에 등록한 저장소

0.93.0은 Keeper의 작업 폴더(`.masc/playground`) 안에 있는 폴더를 저장소로 등록하지 않습니다. 이미 등록한 것은 더
동기화하지 않고, 다음 동기화 때부터 저장소 화면에 이유가 오류로 나옵니다. 아래 명령에 아무것도 나오지 않으면 할 일이
없습니다. 링크로 그 안을 가리키는 폴더도 거절하지만, 이 명령에는 나오지 않습니다.

```sh
BASE=/path/to/workspace
grep -nE '^[[:space:]]*local_path.*\.masc/playground' "$BASE/.masc/config/repositories.toml"
```

나온 저장소는 「등록 해제」한 뒤 Git 주소로 다시 등록합니다. 서버가 `.masc/repos/` 아래에 새로 받습니다. Keeper가 쓰던
체크아웃은 지워지지 않습니다.

## Docker 샌드박스의 컨테이너

Docker 샌드박스를 쓰는 Keeper가 없으면 이 절은 건너뜁니다.

**0.93.0은 전 버전이 만든 컨테이너를 쓰지 않고 Keeper마다 새로 만듭니다.** Keeper가 쓰는 이미지가 서버 컴퓨터에 있어야
합니다. 작업 폴더의 파일은 그대로 있습니다.

옛 컨테이너는 돌던 것이든 멈춘 것이든 그대로 남습니다. 새 컨테이너로 일하는 것을 본 뒤 지웁니다. 운영자로 연결한
에이전트에서 `masc_keeper_sandbox_stop`을 부르고 `container_kind`에 `all`, `timeout_sec`에 기다릴 초(예: `60`)를
적습니다. `name`을 적지 않으면 모든 Keeper의 컨테이너를 지웁니다. 새 컨테이너도 함께 지워지고, Keeper가 다음 명령을
실행할 때 다시 만들어집니다. Keeper를 삭제하면 그 Keeper의 옛 컨테이너도 지워집니다.

이미지를 직접 만들었으면 두 가지를 더 봅니다.

- 이미지에 `python3`와 `git`이 있어야 합니다. 없으면 `masc_keeper_status`에 체크아웃 목록 대신 이유가 나옵니다.
- **이미지가 `VOLUME`으로 적은 폴더에 남길 파일이 있으면 올리기 전에 Keeper의 작업 폴더로 옮깁니다.** 새 컨테이너에는
  그 파일이 없습니다. 옮기지 않은 파일은 옛 컨테이너를 지울 때 함께 지워집니다.

## Codex Keeper의 명령

Codex로 답하고 `keeper.tools.native`가 `full`인 Keeper가 없으면 이 절은 건너뜁니다. 0.93.0은 그런 Keeper의 명령이
masc가 잠시 쓰는 파일에 닿지 못하게 막습니다.

**0.92.0을 멈춘 뒤, 0.93.0을 켜기 전에 그런 명령이 켜 둔 프로그램을 끝냅니다.** 아직 돌고 있는 프로그램은 막히지
않습니다. 무엇이 남았는지 모르면 컴퓨터를 다시 시작합니다.

켠 뒤에는 두 가지를 지킵니다. 지키지 않으면 그 Keeper의 명령이 아래 프로그램의 파일을 읽거나 바꿀 수 있습니다.

- `masc` 명령과 TUI는 서버와 같은 `TMPDIR`로 켭니다. `TMPDIR` 없이 켜도 됩니다. `nix develop`처럼 `TMPDIR`을 바꾸는
  셸에서는 켜지 않습니다.
- 공식 클라이언트를 새로 설치하는 동안에는 그 Keeper를 멈춰 둡니다. 설치 프로그램이 받은 것을 시스템의 임시 폴더에
  풀기 때문입니다. Linux에서 `masc setup`으로 설치할 때는 그대로 두어도 됩니다.

그 Keeper의 명령에는 그 Keeper의 홈 폴더에 있는 `.zshrc`의 alias와 함수가 더 적용되지 않습니다. 필요한 것은
`.zshenv`로 옮깁니다. 그 홈 폴더의 `.agents/skills`에 둔 스킬도 목록에 나오지 않습니다.

## SSH와 microVM 샌드박스

SSH나 microVM 샌드박스를 쓰는 Keeper가 없으면 이 절은 건너뜁니다.

**서버를 올린 뒤 SSH 엔드포인트마다 shim을 0.93.0의 것으로 바꿉니다.** 전의 shim으로도 돌지만, 이번에 고친 보안 문제
가운데 shim에 있던 것은 바꾼 뒤에야 막힙니다. 0.93.0 릴리스의 shim을 받아 `masc-exec-ssh-bootstrap`을 처음과 같은
인자로 다시 실행합니다. 받을 파일과 명령은 [SSH endpoint 운영서](../operations/ssh-endpoints-runbook.md)의 2절과
3절에 있습니다. 엔드포인트의 설정과 Keeper의 폴더는 그대로 남습니다. microVM의 shim은 설치기가 서버와 함께 바꿉니다.

Write와 Edit는 이제 엔드포인트와 microVM 안의 `mv -T`, `readlink -f`, `stat -c`, `sha256sum`, `flock`을 씁니다. 앞의 넷은
GNU coreutils에, `flock`은 util-linux에 있습니다.

**등록한 저장소의 주소에 비밀번호나 토큰을 적었으면 새로 발급해 바꾸고 옛것을 폐기합니다.** 0.92.0은 체크아웃 목록을
만들 때 그 주소를 샌드박스 안의 프로그램에 그대로 넘겨서, 같은 샌드박스에서 도는 다른 프로그램이 볼 수 있었습니다.
0.93.0은 그 부분을 빼고 넘깁니다.

```sh
BASE=/path/to/workspace
grep -nE '^[[:space:]]*url[[:space:]]*=.*https?://[^/"]+@' "$BASE/.masc/config/repositories.toml" | cut -d: -f1
```

나온 숫자는 주소에 계정이 적힌 줄 번호입니다. 토큰은 출력하지 않습니다.

## 켠 뒤

- **공식 클라이언트로 답하는 Keeper는 새 대화를 한 번 엽니다.** 0.92.0은 대화를 그때의 masc 도구에 묶어 저장했고,
  0.93.0에서 도구의 설명이 바뀌었기 때문입니다. 샌드박스가 무엇이든 같습니다. Claude Code만 다릅니다. 도구가 바뀌어도
  하던 대화를 잇고, Docker 샌드박스를 쓰는 Keeper만 시작하는 폴더가 바뀌어서 새 대화를 엽니다.
  새 대화를 여는 Keeper에서는 승인을 기다리던 채팅 요청이 하던 대화에서 이어지지 않습니다. 남은 일은 Keeper의 다음
  턴이 새 대화에서 맡습니다.
- **갑자기 꺼진 0.92.0이나 그 전 버전이 임시 폴더에 남긴 것을 지웁니다.** 로그인 사본이나 토큰이 들어 있을 수 있습니다.
  0.93.0은 이런 파일을 임시 폴더 바로 아래에 만들지 않고, 남은 것을 치우지도 않습니다. 전 버전의 masc가 하나도 돌지
  않을 때 아래 명령에 나온 것을 지웁니다.

  ```sh
  find "${TMPDIR:-/tmp}/" -maxdepth 1 -user "$(id -un)" \( -name 'masc-process-*' \
    -o -name 'masc-antigravity-usage-*' -o -name 'masc-gh-tool-*' -o -name 'masc-claude-system-*' \
    -o -name 'masc-muse-workspace-*' -o -name 'masc-setup-*' -o -name 'masc-remote-gh-token-*' \)
  ```

- **더 쓰지 않는 기록 폴더는 지울 수 있습니다.** 0.93.0은 아래 폴더에 적지도, 읽지도 않고 오래된 파일을 치우지도
  않습니다. 크기를 보고 지웁니다. 지운 뒤에 0.92.0으로 돌아가도 0.92.0이 폴더를 새로 만듭니다. 이름이 비슷한
  `schedules.json`과 `schedules-finished.json`은 예약 자체이니 지우지 않습니다.

  ```sh
  (cd /path/to/workspace/.masc && du -sh tool-events transition-audit decision_audit schedules/)
  ```

- **라디오 방송국을 서비스 관리자로 따로 켜 두었으면** 라디오를 새로 게시한 뒤 그 서비스를 새 폴더에서 다시 켭니다.
- **TUI에서 곡을 열거나 녹음하거나 Keeper가 WAV를 만든다면 0.93.0 소스에서 `scripts/install-alphatex.sh`를 다시
  실행합니다.** TUI는 서버와 판이 다른 음악 프로그램(`masc-alphatex`)으로는 곡을 열지 않습니다. `masc-alphatex`를 직접
  켜서 쓸 때도 다시 실행해야 이번에 고친 것이 들어갑니다.
- `… is not a folder of the current user, and masc keeps there what its programs read`라는 오류가 나오면, 임시 폴더의
  `masc-<사용자 번호>` 자리에 링크나 다른 사용자의 폴더가 있는 것입니다. 그것을 치우면 됩니다. 0.93.0은 공식
  클라이언트, 음성, 사진과 영상, 브라우저, Music Studio가 잠시 쓰는 파일을 그 자리의 폴더에 둡니다.
- **macOS에서 작업 공간을 `/System/Volumes/Data/`로 시작하는 경로로 등록했으면** 서버를 멈춘 채로
  `masc auth recover --base-path <작업 공간>`을 한 번 실행합니다 (#63529). 계정은 그대로입니다. Keeper마다 공식
  클라이언트의 폴더와 microVM의 작업 볼륨이 새로 생기고, 옛것은 디스크에 남습니다.

## 되돌아가야 한다면

0.90 안내의 [되돌아가야 한다면](upgrade-0.89-to-0.90.ko.md#되돌아가야-한다면)에서 **번호 1부터** 차례로 실행하고,
명령마다 아래 이름을 바꿉니다. 그 앞의 글은 0.90.0의 설정에 관한 것이라 하지 않습니다.
패널을 쓰면 [Patchbay 패널](#patchbay-패널)의 끝도 봅니다.

| 그 안내의 이름 | 바꿀 이름 |
|---|---|
| `masc-0.89.0-backup` | `masc-0.92.0-backup` |
| `.masc-0.90.0` | `.masc-0.93.0` |
| `v0.89.0` | `v0.92.0` |
| 다시 설치한 뒤 나와야 하는 `0.89.0` | `0.92.0` |

백업한 뒤에 한 일은 되돌린 작업 공간에 없습니다. TUI도 0.92.0으로 다시 설치합니다.

**계정 기록:** 0.93.0에서 아래 일을 한 번이라도 했으면 0.92.0은 계정 기록을 읽지 못해 켜지지 않습니다. 백업을 풀 때 0.90
안내의 [되돌리기-계정]까지 해야 합니다.

- 구성원에게 권한 묶음을 붙이거나 묶음을 고쳤을 때 (#63531)
- 백업에서 되돌린 기록이 구성원으로 아는 사람의 관리자 권한을 다시 내렸을 때 (#63529)
- 운영 Keeper의 Slack 손님을, 그 Keeper의 Slack 앱을 등록하지 않은 관리자가 끝냈을 때
- 초대나 허용 목록에 권한 묶음을 적었을 때
