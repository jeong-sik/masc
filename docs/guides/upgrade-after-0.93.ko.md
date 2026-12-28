# 0.93.0에서 main으로 올릴 때 확인할 API 다섯 가지

[v0.93.0](https://github.com/jeong-sik/masc/releases/tag/v0.93.0)과
[2026년 12월 28일의 `main`](https://github.com/jeong-sik/masc/commit/9847cffe49dbf4aa41b58822f8e86e0703c4bba1) 사이에 바뀐 요청과 응답을 정리했습니다.
`v0.93.0` 태그로 설치한다면 아래 변경은 적용되지 않습니다.
0.92.0에서 올린다면 먼저 [0.93.0까지의 변경](upgrade-0.92-to-0.93.ko.md)을 확인합니다.

서버와 TUI는 같은 커밋으로 설치하고 기존 대시보드 탭을 새로 고칩니다.
별도 앱과 감시 도구는 서버를 바꾸기 전에 다음 요청을 확인합니다.

| 0.93.0에서 쓰던 요청 | 바꿀 부분 |
|---|---|
| `GET /api/v1/memory/diff`, `Query.memoryDiff` | [공유 기억과 개인 기억을 구분해 조회](#기억의-변경-내역) |
| `Query.worldMemory` | [기억 사이의 관계와 제안자](#공유-기억) |
| `Query.verificationRuns` | [해당 Task의 검증 기록](#검증기-실행) |
| `POST /api/v1/prompts`, `Query.prompts` | [프롬프트 저장과 삭제에 쓰는 ID와 판본](#공유-프롬프트) |
| `PUT /api/v1/wiki/<이름>`, `wikiPage`, `saveWikiPage` | [문서 충돌과 첨부 누락](#wiki-문서) |

앱의 소스 폴더에서 아래 명령으로 먼저 찾습니다.
저장된 쿼리의 ID만 보내는 앱은 쿼리 원본도 확인합니다.

```sh
rg -n -e 'memory/diff|memoryDiff\b|worldMemory\b' \
  -e 'verificationRuns\b|VerificationToolObservation' \
  -e 'api/v1/prompts|\bprompts\b|overrideValue|hasOverride|heldBack' \
  -e 'api/v1/wiki|[wW]ikiPage\b|saveWikiPage|SaveWikiPage' .
```

## 기억의 변경 내역

`GET /api/v1/memory/diff`와 GraphQL `memoryDiff`가 사라집니다 (#64013).
공유 기억은 `worldMemoryDiff`, 한 Keeper의 기억은 `keeperMemoryDiff(keeper:)`로 읽습니다.
기간으로 고르면 `window: WINDOW_24H`처럼 보냅니다. 기간과 판본을 모두 생략하면 최근 24시간을 읽습니다.
판본으로 고르면 `window`를 빼고 `fromRev`를 보냅니다.
끝 판본을 지정하려면 `fromRev` 이상의 `toRev`를 함께 보냅니다.
서버가 기록을 읽지 못하면 `MemoryDiffUnavailable.detail`에서 이유를 확인합니다.

변경은 일어난 순서대로 `changes`에 나옵니다.
기존 `counts`는 사라집니다. 이번 응답에서 종류별 건수를 구하려면 다음과 같이 나눠 셉니다.

공유 기억은 `__typename`으로 관계와 색인 변경을 구별합니다.
`WorldMemoryDiffClaimChange`는 `kind`로 추가, 수정, 철회를 구별합니다.
Keeper 기억은 `__typename`으로 추가, 수정, 철회를 구별합니다.

| 0.93.0 | 이후의 main |
|---|---|
| 공유 기억의 `claimText`, `beforeText`, `authorKeeper` | `claim`, `previousClaim`, `actor` |
| 공유 기억의 `payloadJson`, `afterJson`, `currentLifecycle` | 없습니다 |
| 공유 기억의 `recordedAt`(날짜 문자열) | `recordedAt`(유닉스 시간, 초 단위). 시각을 모르면 `null`입니다 |
| Keeper 기억의 `text`, `firstSeenUnix` | `claim`, `firstSeen` |
| 수정한 Keeper 기억의 `atUnix` | `KeeperMemoryDiffUpdatedFact`의 `recordedAt`. `atRev`와 `relation`은 그대로입니다 |
| 철회한 Keeper 기억의 `atUnix`, `removedAtRev`, `dropReason` | `KeeperMemoryDiffRetractedFact`의 `recordedAt`, `atRev`, `reason` |
| Keeper 기억의 `retrievalCount`, `heat` | `retrieval`의 `count`, `heat`. `retrieval`은 `null`일 수 있습니다 |
| Keeper 기억의 `lastSeenUnix`, `lastRetrievedAtUnix` | 없습니다 |
| 추가된 기억의 `addedAtRev`, `atUnix` | 없습니다. 처음 적힌 때는 `fact.firstSeen`입니다 |
| 근거가 없어져 빠진 기억의 목록 `invalidated` | 철회된 기억 가운데 `missingPremiseIds`가 있는 것 |
| Keeper 기억의 `coverage` | `partialHistory`. 기록을 빠짐없이 읽었으면 `null`입니다 |

## 공유 기억

`worldMemory`의 `conflicts` 대신 `edges`에서 `kind`가 `CONTRADICTS`인 관계를 읽습니다 (#64015).
`fromFactId`와 `toFactId`를 각각 `claims`의 `claimId`와 비교하면 두 기억을 찾을 수 있습니다.
제안자는 `proposals` 대신 `supportingKeepers`에서 읽습니다.
`indexCount`와 `digest`의 `sha256`, `canonicalCount`, `artifactCount`, `resourceCount`도 사라집니다.

## 검증기 실행

`Query.verificationRuns` 대신 `Task.verificationRuns(first:, after:)`로 해당 Task의 실행을 최신순으로 읽습니다 (#64016).
`null`이면 응답의 `errors`를 확인합니다. 목록을 읽었지만 이번 페이지에 실행이 없으면 `edges`가 빈 배열입니다.
`Goal.verificationRuns`는 그대로입니다.

관리자는 `edges[].node.verificationId`를 `laneRun(runId:)`에 넘겨 상세 기록을 읽습니다.
`__typename`에 따라 다음과 같이 구분합니다.

- `LaneRunDetailNotFound`이면 찾지 못한 실행입니다.
- `LaneRunDetailAmbiguous`이면 같은 ID에 여러 실행이 있어 구분할 수 없습니다.
- `LaneRunDetailFound`이면 `run.runKind`가 `TASK_VERIFICATION`이고 `run.subjectId`가 해당 Task의 ID인지 확인합니다.

| 실행 목록에서 사라지는 필드 | 상세 기록에서 읽는 위치 |
|---|---|
| `startedAt`, `VerificationRunCompleted.elapsedSeconds` | `run.startedAt`, `run.elapsedSeconds` |
| `producer`, `authorityKind` | `inputJson`을 해석한 뒤 `payload.producer`, `payload.authority_kind` |
| `VerificationRunCompleted.tools` | 완료된 실행의 `outputJson`을 해석한 뒤 `tools` |
| `VerificationOutcomeInfrastructureUnavailable.stage` | 인프라 문제로 검증하지 못한 경우에만 `outputJson`을 해석한 뒤 `stage` |

`inputJson`과 `outputJson`은 `LaneRunDetailFound`에서 `run`과 나란히 읽습니다.
두 값은 JSON 문자열입니다. 실행 중에는 `run.elapsedSeconds`와 `outputJson`이 `null`입니다.
도구마다 `tool_name`, `output_excerpt`, `output_truncated`, `duration_ms`, `finished_at`을 읽습니다.
`VerificationToolObservation.inputJson`에 해당하는 `input`은 이미 JSON 값이므로 다시 해석하지 않습니다.
Patchbay의 `PatchbayCheckRun.artifacts`와 `PatchbayCheckRunEnded.sentence`는 여전히 `null`일 수 있습니다.

JSON 안에서 열거형을 비교하는 코드는 소문자 문자열을 읽습니다.
`authority_kind`는 `human_operator` 또는 `system_llm_agent`입니다.
`disposition`은 `completed`, `deferred`, `failed` 중 하나이고
`stage`는 `review_preparation` 또는 `lookup_surface`입니다.

## 공유 프롬프트

`POST /api/v1/prompts` 대신 GraphQL로 저장하고 지웁니다 (#64017).
저장과 삭제에 쓰는 ID와 판본이 다릅니다.

| 할 일 | 요청 | ID와 `expectedRevision`을 읽을 곳 |
|---|---|---|
| 저장 | `savePromptOverride(input: { promptId, value, expectedRevision })` | `PromptItem`의 `id`와 `revision` |
| 삭제 | `deletePromptOverride(input: { overrideId, expectedRevision })` | 저장한 `PromptOverride`의 `id`와 `revision` |

다른 사람이 먼저 저장했거나 기본 글이 바뀌면 서버는 아무것도 쓰지 않습니다.
`PromptOverrideMoved`를 받으면 쓰던 글을 보관하고 `prompt`에서 현재 내용을 확인합니다.
해당 키의 프롬프트가 없으면 `prompt`는 `null`입니다.

| 0.93.0 | 이후의 main |
|---|---|
| `hasOverride` | `source`가 `OVERRIDE` |
| `overrideValue`, `overrideDefaultMoved` | `override`의 `value`, `defaultMoved` |
| `PromptCatalog.heldBack`은 `[PromptHeldBack!]!` | `[PromptOverride]!`입니다. 목록에서 `null`인 항목만 건너뛰고 다음 글을 읽습니다 |
| `heldBack`의 `bytes`, `reason` | `heldBack`의 `value`, `heldBackReason` |
| `charCount`, `fileExists`, `requiredFile`, `authoringIssues`의 `code` | 없습니다 |

## Wiki 문서

`PUT /api/v1/wiki/<이름>` 대신 GraphQL `saveWikiPage`를 사용합니다 (#64018).
`input`에는 `slug`와 `body`가 필요합니다. `tags`와 `note`도 보낼 수 있습니다.

- 새 문서에는 `title`, `summary`, `source`도 넣습니다. `expectedRevision`과 `expectedSha256`은 뺍니다.
- 기존 문서는 `wikiPage(slug:)`에서 읽은 `revision`과 `sha256`을 각각 `expectedRevision`과 `expectedSha256`으로 보냅니다.
  둘 중 하나 이상이 필요합니다. 둘 다 보내면 둘 다 일치해야 합니다. 기존 `source`는 바꿀 수 없습니다.

저장 결과는 `__typename`으로 구별합니다.

- `SaveWikiPageSuccess`이면 저장은 끝났습니다. 찾지 못한 첨부는 `warnings`에 나옵니다.
  저장 직후 문서를 다시 읽지 못하면 `page`가 `null`입니다. 이때는 저장을 반복하지 말고 `wikiPage(slug:)`로 조회합니다.
- `SaveWikiPageConflict`이면 저장되지 않았습니다. 작성 중인 내용을 보관하고 `page`에서 현재 문서를 읽습니다.
  문서가 지워졌으면 `page`가 `null`입니다.
- `SaveWikiPageValidationFailure`나 `SaveWikiPageUnavailable`이면 `message`에서 이유를 확인합니다.

없는 문서를 `wikiPage(slug:)`로 조회하면 `null`이 나옵니다. 응답에 `errors`가 있으면 먼저 그 이유를 확인합니다.

`SaveWikiPageSuccess`에서 `slug`와 `missingMediaRefs`가 사라집니다.
`SaveWikiPageConflict.message`와 `SaveWikiPageValidationFailure.field`도 사라집니다.
