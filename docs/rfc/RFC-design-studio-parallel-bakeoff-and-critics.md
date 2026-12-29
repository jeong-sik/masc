---
rfc: "design-studio-parallel-bakeoff-and-critics"
title: "멀티 Keeper 병렬 경연(Parallel Bake-Off), 보드 라이브 진행 레일, usual.json 안티슬롭 계측과 멀티 비평가 패널"
status: Draft
created: 2026-12-27
updated: 2026-12-27
author: yousleepwhen
related: ["keepers-draw-designs-and-people-choose-them", "design-studio-codebase-lift-and-parts", "design-studio-interactive-flow-prototypes"]
---

# 멀티 Keeper 병렬 경연(Parallel Bake-Off), 보드 라이브 진행 레일, `usual.json` 안티슬롭 계측과 멀티 비평가 패널

- **배경**: [RFC-keepers-draw-designs-and-people-choose-them.md](RFC-keepers-draw-designs-and-people-choose-them.md)의 9장(`data/usual.json`), 10장 7단계(심판과 배선 틀), 11장(그리는 동안 다른 Keeper와 화면이 기다리는 문제)을 구체 설계로 풀어낸다.
- **바뀌는 동작**: 사람이 의뢰 하나를 보드에서 여러 Keeper(서로 다른 모델)에게 동시에 보낸다. 엔진은 격리된 브라우저 슬롯 2~4개로 시안을 병렬 렌더링한다. 보드는 폴링 없이 기존 `lane_addons` SSE 스트림으로 진행 상태를 실시간으로 보여 준다. 시안마다 `usual.json` 기준 구조 유사 계측과 멀티 모델 비평가 메모가 붙되, 점수·순위·고름 차단은 두지 않는다.
- **앞선 결정과의 관계**: 앞선 RFC D5(고르는 것은 사람뿐이다. 점수·추천·순위를 보여 주지 않는다. 모델의 의견을 코드가 거르지 않는다)를 절대 불변식으로 지킨다.
- **코드 기준**: `main` `65f3b979d5d` (`65f3b979d5d13f87c3be8f946aff51c527355e0c`).

## 0. 요약

한 의뢰에서 정말 다른 시안을 얻으려면 한 모델에게 세 번 묻는 것보다 여러 Keeper와 모델이 각자 다른 방향 씨앗으로 동시에 그리는 편이 낫다. 지금 구조는 요청 UI, 작업자 세마포어, 엔진 큐가 모두 직렬로 잠겨 있다.

| 층 | 지금 상태 (`65f3b979d5d`) | 이 RFC가 더하는 것 | 하지 않는 것 |
|---|---|---|---|
| **보드** (`dashboard/src/workspaces/design-board`) | `DesignStart`가 Keeper 1명만 고르고 채팅 링크로 넘긴다 | 멀티 Keeper 선택·방향 씨앗 입력, 라이브 진행 레일(SSE), 접힌 비평가 메모 패널 | `setInterval` 폴링, 점수·별점·추천 배지 표시, 블라인드 순서 깨기 |
| **작업자** (`lib/design_studio_worker`) | `design_studio_engine.ml:56`이 `Semaphore.make 1`로 그리기를 1건씩 묶는다. `design/drafts` 등 완료 레인 4개만 관측한다 | `bakeoffs`·`critiques` 기록, 자동 `readers` 등록, `Semaphore.make K` 동시 슬롯, `design/progress` 관측, `design_critique` 도구 | 모델 의견 필터링·재채점, 미완료 시안으로 강제 자동 고름 |
| **엔진** (`tools/design`) | `answers.ts:45-53`이 `inTurn` 체인으로 직렬화한다. `data/`에 `usual.json`이 없다 | 격리 슬롯 풀(`N=2..4`)과 슬롯별 `within()` 감시, `data/usual.json` 구조 동질성 계측 | `usual.json`을 `Bound` 실패나 점수로 승격, Chromium `--no-sandbox` 허용 |

## 1. 지금 무엇이 문제인가

| 문제 | 확인한 코드 좌표 (`65f3b979d5d`) | 실제 동작 |
|---|---|---|
| 요청 UI가 단일 Keeper에 묶여 있다 | `dashboard/src/workspaces/design-board/design-start.ts:35-39,101-109,127` | `Brief.keeper`가 문자열 하나다. 여러 모델에게 동시에 맡기려면 양식을 여러 번 제출하고 `DesignReaders`(`design-readers.ts:35-82`)에서 일일이 Keeper를 들여야 한다 |
| 요청 뒤 보드 흐름이 끊긴다 | `dashboard/src/workspaces/design-board/design-request.ts:77-100` | 접수 후 정적 문구와 `대화 보기` 링크(`keeperPath(keeper, 'chat')`)만 띄운다. 보드에 머물면서 누가 그리는 중인지 볼 길이 없다 |
| 병렬 그리기가 세 겹으로 직렬화돼 있다 | `lib/lane_addon/lane_addon_worker_protocol.ml:33,209,348`, `lib/design_studio_worker/design_studio_engine.ml:49,56,175`, `tools/design/src/serve/answers.ts:44-53`, `tools/design/src/serve/limits.ts:20,49-68` | 호스트 `t.mutex`, 작업자 `Semaphore.make 1`, 엔진 `inTurn` 체인이 모두 1건씩 통과시킨다. `limits.ts`는 단일 Chromium의 전체 PID 합산 RSS·CPU를 재서 동시 실행 시 무고한 시안까지 같이 끊는다 |
| 모드 붕괴(`usual.json`) 기준이 비어 있다 | `tools/design/data/` (`eyes.json`, `fonts.json`만 존재), `tools/design/src/eyes/counts.ts:9-27` | RFC 9장이 정한 `data/usual.json`이 아직 없다. `countsOf`가 이미 크기·굵기·글꼴·색상환·모서리·그림자·상자 수를 재고도 기준 분포와 견주지 않는다 |
| RFC 7단계 멀티 비평가 패널이 없다 | `config/patch-templates/preset-design-studio/groups/` (`design-builders.toml`, `design-users.toml`만 존재) | `picks`·`releases`용 그룹 틀만 있고, 시안(`drafts`·`to_choose`)에 관점별 메모를 다는 비평가 틀과 저장소·UI가 없다 |

## 2. 결정과 아키텍처

### B1. 멀티 Keeper 병렬 경연 (Parallel Bake-Off)

의뢰 하나에서 참가자 2~5명(`design_studio_exports.ml:189`의 `most_shown = 5`와 일치)이 한 디자인 안에서 경쟁하고, 하나의 블라인드 `Round`로 모인다.

```
[보드 DesignStart]
  1개 의뢰 + N명 Keeper(2..5) + 선택 방향 씨앗
        │
        ▼ (1) operator action: start_bakeoff (Designs.make + N명 Designs.let_in + bakeoffs 행 기록)
[design_studio_worker]
        │
        ▼ (2) 보드가 참가자별 operationId로 enqueueKeeperChat N건 발송
[Keeper 1 (Model A)]   [Keeper 2 (Model B)]   [Keeper 3 (Model C)]
        │                      │                      │
        ▼ design_draw          ▼ design_draw          ▼ design_draw
[엔진 슬롯 풀 N=2..4 병렬 렌더링]
        │
        ▼ 전원 제출(또는 운영자 조기 마감)
[단일 블라인드 Round (Rounds.put + by_lot 셔플)] ─▶ 사람이 고른다
```

1. **사전 권한 부여 (`readers` 자동 등록)**:
   - 보드가 `enqueueKeeperChat`을 보내기 전에 먼저 작업자 operator 액션 `start_bakeoff`를 부른다.
   - 작업자는 새 디자인을 만들고(`Designs.make`, 소유자는 첫 번째 참가자 또는 지정 대표 Keeper), 나머지 참가자 전원을 한 트랜잭션 안에서 `Designs.let_in`(`design_studio_designs.ml:38-40`)으로 `readers`에 넣는다.
   - 그래서 참가 Keeper가 `design_draw`를 부를 때 `Closed`/`not_let_in`(`design_studio_kit.ml:60-62`)으로 거절되지 않는다.
2. **선택 방향 씨앗(Direction Seeds)**:
   - `SKILL.md:50-53`의 "한 번에 방향 셋 쓰기"를 경연 단계로 올린다.
   - 운영자가 참가자별로 짧은 방향 씨앗(예: `1: 시간표 중심`, `2: 사진 카드 중심`, `3: 단색 전단 중심`)을 선택 입력한다. 비워 두면 각 Keeper가 자기 모델과 지시문대로 방향을 잡는다.
   - 각 Keeper 메시지에 공유 `design` 이름, `bakeoff_id`, 자기 방향 씨앗, 마감 기준("시안 1개 이상 `design_draw` 후 종료. `design_show`는 부르지 말 것")을 넣는다.
3. **단일 블라인드 `Round` 수렴과 마감·취소 경합 불변식**:
   - 각 참가자가 제출한 시안과 렌더 상태(`draft`, `render_sha`, `stage`)를 `bakeoff_entries` 표에 기록한다.
   - 모든 참가자가 시안을 1개 이상 그려 마쳤거나, 마감 시각이 지나거나, 운영자가 보드에서 「지금까지 온 시안으로 고르기」(`open_bakeoff_round`)를 누르면 작업자는 단일 `Store.write` 트랜잭션(`BEGIN IMMEDIATE`, `design_studio_store.ml:58`) 안에서 다음을 원자적으로 처리한다.
     - `bakeoffs.status = 'open'`인지 확인한다. 이미 `'closed'` 또는 `'cancelled'`이면 아무것도 열지 않는다.
     - 참가자마다 **마감 시점에 이미 성공(`drawn`)한 최신 시안과 그 렌더 식별자(`render_sha`)**를 한 번만 고정하고 `design_studio_show.ml:69-72`의 `by_lot` 순서도 한 번만 정한다. 예컨대 참가자 `A`가 시안 1은 `drawn`이고 시안 2가 `drawing` 진행 중일 때 참가자 `B`가 마감 조건을 채우면, `Round`에는 `A`의 시안 1과 `B`의 최신 `drawn` 시안만 들어간다.
     - 같은 트랜잭션에서 `bakeoffs.status`를 `'closed'`로 바꾼다. 성공 시안이 하나 이상이면 단일 블라인드 `Round`를 기록한다. 기존 `Rounds.put`(`design_studio_rounds.ml:197-217`)에서 현재 DB 쓰기 연결을 받는 기록 함수를 분리해 양쪽에서 재사용한다. 마감에서는 같은 연결을 넘긴다. 기록 실패 시 상태 변경도 롤백한다.
     - 마감 시각에 성공 시안이 0개면 `'closed'`와 종료 사유 `no_successful_drafts`를 저장하고 `Round`는 0개로 끝낸다. 보드에 종료 사유를 표시하며, 이후 타이머 재시도나 늦은 렌더 완료로 `Round`를 열지 않는다.
   - **늦은 완료·실패와 취소 경합 방어**:
     - 마감 커밋 뒤 진행 중이던 시안(`A`의 시안 2 등)이 뒤늦게 성공하거나 실패해도 `drafts`/`drawings`에 일반 기록만 남고, 이미 열린 `Round`의 `lot`·`shown`·고정 렌더 스냅샷은 절대 바꾸지 않는다.
     - `cancel_bakeoff`도 같은 `BEGIN IMMEDIATE`에서 `status = 'open'`일 때만 `'cancelled'`로 바꾼다. 취소가 먼저 커밋되면 후속 마감·타이머는 모두 거절되어 **0개의 `Round`**가 열린다. 반대로 마감이 먼저 커밋되면 `cancel_bakeoff`는 거절되며, 이미 열린 `Round` 철회는 기존 `Rounds.take_back`(`design_studio_rounds.ml:219-225`) 경로만 쓴다.
   - 사람이 「맡기기」를 누르기 전까지는 `DesignChoose` 화면에 Keeper 이름과 모델 이름을 숨긴다.

### B2. 제한된 브라우저 풀(`N = 2..4`)과 감시 경계 보존

병렬 렌더링을 열되 Chromium 샌드박스와 메모리·CPU 감시(`tools/design/src/serve/limits.ts`)를 망가뜨리지 않는 것이 핵심이다.

#### 왜 단일 Chromium 안에 `BrowserContext`만 늘리면 위험한가

`tools/design/src/eyes/browser.ts:187`은 이미 호출마다 `Target.createBrowserContext({ disposeOnDetach: true })`를 만든다. 그러나 `tools/design/src/serve/limits.ts:49-68`은 `browser.programs()`의 **모든 PID**의 `rss`와 `time`을 합산해 `DRAWING = { work: 60, megabytes: 3_000, seconds: 300 }`과 견준다. 넘으면 `limits.ts:44`가 `browser.close()`로 브라우저 프로세스를 통째로 죽인다. 단일 Chromium 프로세스에서 시안 4개를 동시에 그리면 정상 페이지 4개의 메모리가 합산돼 3,000MB를 넘기고, 무거운 시안 1개가 나머지 3개까지 함께 죽인다.

#### 해법: 슬롯당 독립 프로세스 + `BrowserContext` 리스 풀 (`K = 2..4`)

1. **엔진 슬롯 풀 (`tools/design/src/serve/pool.ts`)**:
   - 엔진은 `--render-slots K`(기본 `2`, 허용 범위 `1..4`)로 슬롯 수를 정한다.
   - 각 슬롯은 자기 `Eyes` 인스턴스(독립 Chromium 프로세스, 독립 임시 프로필 `design-eyes-<pid>-<slot>-*`, 독립 pipe)와 자기 `within()` 감시 루프를 가진다.
   - 슬롯 안에서 요청 하나를 처리할 때는 기존처럼 `Target.createBrowserContext({ disposeOnDetach: true })`로 캐시·스토리지를 매번 비운다.
   - 한 슬롯이 단일 상한(CPU 60s, 슬롯 RSS 3,000MB, 시계 300s)을 넘겨 `too_heavy`로 죽어도 그 슬롯의 Chromium만 종료한다. 다른 `K-1`개 슬롯의 렌더링은 계속 돈다.
   - **단일 슬롯과 풀 전체 메모리 한도 분리**:
     - 단일 슬롯 한도는 `K`와 무관하게 기존 `limits.ts:20`의 `3,000 MB`를 유지한다. 따라서 `K=1`일 때나 `K >= 2`에서 무거운 시안 1개가 혼자 돌며 `2,500 MB`를 쓸 때도 기존처럼 정상 완료된다.
     - 풀 전체 합산 상한은 `pool_megabytes = max(3_000, K * 2_000)`(`K=1`: 3,000MB, `K=2`: 4,000MB, `K=4`: 8,000MB)으로 둔다. 동시 실행 중 합산 RSS가 `pool_megabytes`를 넘으면 가장 많은 RSS를 쓰는 슬롯 1개만 `too_heavy`로 종료하고 나머지 슬롯은 유지한다.
   - 유휴 슬롯(`slot >= 1`)은 180초 동안 일이 없으면 닫아 평소 메모리를 아낀다.
   - `--no-sandbox` 금지, `env: { HOME: profile, TMPDIR: profile }`, `--host-resolver-rules=MAP * ~NOTFOUND`, `Emulation.setScriptExecutionDisabled(true)`는 모든 슬롯에 그대로 적용한다(`eyes/browser.ts:43-67,116,191`).
2. **작업자 세마포어 정합 (`lib/design_studio_worker/design_studio_engine.ml`)**:
   - 엔진 `hello` 응답(`protocol.ts:262-265`)에 `slots: number`를 싣는다.
   - `design_studio_engine.ml:49,56,175`의 `browser = Semaphore.make 1`을 `Semaphore.make slots`로 바꾼다.
3. **호스트 RPC 직렬화 회피 (`lib/lane_addon/lane_addon_worker_protocol.ml:348`)**:
   - 호스트는 `Eio.Mutex.use_ro t.mutex`로 워커 MCP 메시지를 한 번에 하나씩 주고받는다. 오래 걸리는 호출은 번호표를 받고 mutex를 놓으므로 다른 호출을 막지 않는다. `design_draw`는 `design_studio_kit.ml`의 `seconds_for_a_keeper = 30.`까지 기다렸다가 답한다.
   - 경연 참가자 4명이 동시에 `design_draw`를 부르면 네 호출이 함께 들어가지만, 브라우저 슬롯이 하나면 뒤 3명은 앞의 그림이 끝나기를 기다린다.
   - `design_draw`에 선택 인자 `wait_seconds`(0~10, 경연 모드 기본 `0`)를 두어 시안을 SQLite에 저장하고 백그라운드 `Jobs.begin_`(`design_studio_jobs.ml:9-14`)을 띄운 뒤 수 밀리초 만에 반환한다. 렌더 시작에는 호스트 RPC 직렬화 변경이 필요 없다. N개 시안은 워커에서 `K`개 브라우저 슬롯으로 배정된다. 완료 관측에 필요한 호스트 변경은 B3의 PR 3 범위에 둔다.

### B3. 보드 라이브 진행 레일 (Zero-Polling SSE)

보드는 이미 `lane_addons` SSE 프레임을 구독한다(`dashboard/src/workspaces/design-board/design-board.ts:162-175`). 이 배선을 그대로 써서 `setInterval` 폴링 없이 진행 상태를 띄운다.

- **데이터 경로**:
  1. `lib/design_studio_worker/design_studio_lanes.ml`에 관측 레인 `design/progress`(또는 `design/bakeoffs`)를 추가한다. 각 행은 `{ bakeoff_id, design, keeper, stage, draft, updated_at, note }`를 담는다. `stage`는 `queued | drawing | drawn | failed | cancelled` 다섯 값으로 닫힌 합타입이다.
  2. `addons/design-studio/lane.toml`에 `[world.outputs.progress]` (`lanes = ["design/progress"]`)를 선언한다.
  3. `May_change` 도구(`design_draw`, `design_edit`, `design_critique`)나 operator 액션(`start_bakeoff`, `cancel_bakeoff`, `open_bakeoff_round`)이 끝날 때마다 호스트(`lib/lane_addon/lane_addon_tool_call.ml:137,238-239`)가 `Lane_addon_instance.wake e`를 부른다. 이어서 `lane_observe` → `commit_output` → `notify_commit`(`lib/lane_addon/lane_addon_instance_record.ml:25-26`) → `Workspace_dataset_event.announce_lane_addon`(`lib/workspace_dataset_event.ml:343-344`) → SSE `lane_addons`(`lib/sse_event/sse_event.atd:194`)가 보드로 날아온다.
  4. **비동기 렌더링 완료의 필수 상태 저장과 관측 깨우기 (PR 3 필수)**:
     - 모든 참가 Keeper가 `wait_seconds = 0`으로 반환해 마지막 도구 깨우기(`lane_addon_tool_call.ml:235-239`)가 `stage = drawing`만 본 뒤 턴을 마치면, 이후 추가 도구 호출이 전혀 일어나지 않는다.
     - 따라서 `design_studio_drawings.ml:109-125`의 백그라운드 `Jobs` 파이버(`design_studio_jobs.ml:9-14`)가 렌더링을 끝낼 때 성공(`drawn` + `render_sha`)과 실패(`failed` + 사유) **모두**를 먼저 SQLite `bakeoff_entries`에 기록해야 한다(현재 `draw`는 실패 시 `stderr` 로그만 남기고 DB에 쓰지 않는다).
     - 그 커밋 직후 워커가 호스트로 MCP 알림(`notifications/lane_addon/changed`)을 보내고, 호스트(`lib/lane_addon/lane_addon_worker_protocol.ml`, `lib/lane_addon/lane_addon_instance_run.ml`)는 즉시 `Lane_addon_instance.wake e`를 호출한다. 보드는 이 관측 결과로 최종 상태를 갱신한다.
     - 통지가 유실되면 호스트가 비최종 항목이 있는 설치에 한해 기존 관측 경로를 제한된 간격으로 다시 실행한다. 시작·재연결 직후에도 저장된 상태를 한 번 읽는다. 관측은 설치마다 한 번에 하나로 합치고 최종 상태가 반영되면 재관측을 멈춘다. 브라우저는 SSE 재연결 때 최신 스냅샷을 받으며, 별도 브라우저 폴링이나 후속 도구 호출은 필요 없다.
- **보드 UI (`DesignBakeoffRail`)**:
  - `DesignWaiting`(`design-waiting.ts`) 상단과 `DesignStory`(`design-story.ts`) 상단에 진행 중인 경연 레일을 가로 카드로 띄운다.
  - 참가자별 상태(`대기 중` / `그리는 중` / `시안 #N 완료` / `실패`), 경과 시간, `대화 보기` 보조 링크, `지금까지 온 시안으로 고르기` 버튼, `경연 취소` 버튼을 한 화면에 둔다.
  - 진행 레일은 경연이 끝난 뒤 블라인드 `Round`로 전환되면 참가자-시안 대응을 접어 D5 블라인드 원칙을 지킨다.

### B4. `tools/design/data/usual.json` 안티슬롭 구조 계측 (비채점)

앞선 RFC 9장(303줄)의 원칙을 그대로 구현한다.

- **파일 위치와 스키마 (`tools/design/data/usual.json`)**:
  ```json
  {
    "measured_at": "2026-12-27",
    "sample_list_version": "2026-12-v1",
    "extractor_version": "1",
    "models": ["claude-sonnet-4", "gpt-5", "gemini-2.5-pro"],
    "corpus_size": 48,
    "human_corpus_size": 32,
    "features": [
      {
        "id": "card-grid-skeleton",
        "what": "제목-강조상자-3열카드 반복 뼈대",
        "ai": { "matched": 31, "eligible": 40, "excluded": 8, "excluded_by_reason": { "single_poster": 3, "too_few_cards": 5 } },
        "human": { "matched": 4, "eligible": 32, "excluded": 0, "excluded_by_reason": {} },
        "say": "제목·강조상자·카드 묶음이 적용 가능 AI 표본 40건 중 31건(77.5%, 제외 8건)과 같은 뼈대다"
      }
    ]
  }
  ```
- **측정 출처**: `tools/design/src/eyes/counts.ts:9-27`의 `Counts`(`sizes`, `weights`, `faces`, `hues`, `radius`, `shadows`, `boxes`, `nest`, `screens`)와 `tools/design/src/eyes/look.ts:50-53`의 `tally`·`palette`·`counts`, 그리고 `facts.blocks` DOM 골격 시그니처만 쓴다. 새 브라우저 패스를 추가하지 않는다.
- **교정(Calibration)과 분모 규칙**:
  - 특징마다 적용 조건과 제외 사유의 우선순위를 추출기에 명시한다. `card-grid-skeleton` 예시에서는 단일 포스터를 `single_poster`로 먼저 제외하고, 나머지에서 카드가 3개 미만이면 `too_few_cards`로 제외한다. 두 조건에 걸려도 첫 사유에 한 번만 센다. 카드를 3개 이상 가진 나머지 표본에서만 제목·강조상자·3열 카드 반복의 일치 여부를 잰다. 위 사유별 건수는 이 규칙을 확인하기 위한 예시다.
  - 특징마다 AI는 `ai.eligible + ai.excluded == corpus_size`, 사람은 `human.eligible + human.excluded == human_corpus_size`를 강제한다. 각 집단에서 `matched`는 `eligible` 이하여야 하고, `excluded_by_reason`의 합은 해당 집단의 `excluded`와 같아야 한다.
  - `ai.eligible == 0` 또는 `human.eligible == 0`처럼 분모가 0인 항목은 비율을 `0%`로 누르지 않고 **`측정 불가(unmeasurable)`**로 분리해 보고 문구와 교정 판정에서 뺀다.
  - 사람이 만든 페이지와 갈라내지 못하는 항목(예: `ai.matched/ai.eligible - human.matched/human.eligible < 0.25`)은 `usual.json`에 넣지 않거나 제거한다.
  - `sample_list_version`·`extractor_version`·날짜·모델 이름을 함께 기록하고 분기마다 갱신한다.
- **D5 비채점 불변식**:
  - 계측 결과는 `Drawn.notes`(`tools/design/src/protocol.ts:242`)의 서술 문장으로만 나간다.
  - `Drawn.bounds`에 넣지 않는다. `Design_records_laws.held`를 타지 않는다. `Draft.faults`(`design_studio_board.ml:95`)에 더하지 않는다.
  - 숫자 점수, 백분위 등급, "AI 슬롭 경고" 배지를 만들지 않는다. `DesignChoose` 화면에는 아예 노출하지 않고, Keeper의 `design_read what:"report"`와 `DesignDraft`의 「자세히」(`design-draft.ts:24-39`)에만 사실 문장으로 적는다.

### B5. 멀티 모델 비평가 패널 (RFC Stage 7)

네 가지 직교 관점(lens)을 둔다.

| 관점 (`lens`) | 보는 것 | 참고 근거 |
|---|---|---|
| `contrast` | 명암 대비, 어두운 화면 가독성, 시선 산만 요소 | WCAG 1.4.3 / `eyes.json:15-16` |
| `hierarchy` | 첫 화면 3초 안에 무엇이 먼저 읽히는지, 크기·여백 단계 | `SKILL.md:63-74` |
| `korean-craft` | 한글 행간, 어절 줄바꿈, 조사 고립, 숫자·단위 크기 차 | `references/hangul.md`, `eyes.json:17,19` |
| `brand-fit` | 의뢰(`brief`)에 적힌 사실 누락·창작 여부, 업종 고유 단서 | `SKILL.md:138-145` |

- **배선 구조**:
  - `config/patch-templates/preset-design-studio/groups/`에 `design-critics.toml` 틀을 꺼진 채로 둔다(RFC §7의 `design-builders.toml`·`design-users.toml` 패턴과 동일).
  - `design/to-choose`(또는 `design/drafts`) 출력에 비평가 Keeper 2~4명을 연결한다. 각 Keeper는 서로 다른 모델과 하나의 `lens`를 맡는다.
  - 비평가 Keeper는 `design_read`와 `design_look`으로 시안을 본 뒤, 새 도구 `design_critique`를 부른다.
- **`design_critique` 계약 (렌더 식별자 결속)**:
  - 같은 시안(`design`, `draft`)도 글꼴 보충이나 엔진 갱신으로 다시 그려질 수 있다(`design_studio_store.ml:21-22`, `design_studio_drawings.ml:100-103,120-124`). 렌더 식별자 없이 `(design, draft, lens, keeper)`만 유일 키로 쓰면, 이전 렌더 `R1`에 대한 늦은 비평가 메모가 새 렌더 `R2`에 잘못 붙거나 `R2`용 메모 저장을 충돌로 막는다.
  - 따라서 `design_critique`는 비평가가 실제로 본 렌더 식별자 `render_sha`를 필수 입력으로 받는다. 형식은 보관된 정규화 `Drawn` JSON의 SHA-256을 소문자 16진수 64자로 표현한 값으로 통일한다. 렌더 읽기 응답에서 받은 값을 입력·저장·화면 조회에 그대로 쓴다. 저장 전 같은 `(design, draft, render_sha)`로 접근 가능한 보관 렌더를 확인한다. 접근 가능한 옛 렌더는 허용하고 존재하지 않거나 다른 디자인·시안에 속한 값은 기록 전에 거절한다.
    - 입력: `{ draft: "slow-bread/4", render_sha: "<sha256>", lens: "contrast" | "hierarchy" | "korean-craft" | "brand-fit", notes: string (최대 1,200바이트), places?: [{ frame, mark?, say }] }`.
  - **금지 필드**: `score`, `rank`, `winner`, `recommend`, `verdict` 필드는 스키마에 두지 않는다(`Argument_shape.closed`로 거부).
  - 저장: SQLite `critiques` 표(추가 전용: `seq, design, draft, render_sha, lens, keeper, model, notes, places, at`, `UNIQUE (design, draft, render_sha, lens, keeper)`). `picks`·`rounds`·`drafts`를 건드리지 않는다.
  - 노출 결속: `DesignChoose`는 해당 `Round`에 고정된 스냅샷의 `render_sha`와 일치하는 메모만 보여 주고, `DesignDraft`는 현재 표시 중인 렌더의 `render_sha`와 일치하는 메모만 보여 준다. 늦게 도착한 `R1` 메모는 `R2`에 노출되지 않으며 `R2` 메모 저장도 막지 않는다.
  - 접근 제어: 비평가 Keeper는 `design_read`로 라운드에 올라간 시안 그림을 읽을 수 있게 하거나, 경연 시작 시 읽기 전용 `critic` 역할로 들인다(수정은 불가).
- **비차단·블라인드 UI (`DesignChoose`)**:
  - 비평가 메모가 아직 안 왔거나 일부 모델이 실패해도 `Round` 열기와 사람의 「맡기기」를 막지 않는다.
  - `DesignChoose` 화면에서 비평가 메모는 **기본 접힘 상태**(`비평가 메모 보기 (N건)`)다. 펼쳐도 현재 보고 있는 시안의 블라인드 번호(`1번`, `2번`) 아래에 관점별 짧은 글만 보여 준다.
  - 작업자 코드는 비평가 글의 내용을 재분류하거나 점수화하지 않는다(RFC D5).

## 3. 실패·취소·쿼터 의미론

| 상황 | 동작 | 불변식 |
|---|---|---|
| 참가자 3명 중 1명이 쿼터 초과 또는 무응답 | 진행 레일에 해당 Keeper를 `failed`(사유 포함)로 표시한다. 나머지 2명의 시안만으로 `Round`를 열 수 있다 | 한 참가자의 실패가 전체 경연을 중단하지 않는다 |
| 운영자가 경연 취소 vs 마감 경합 | `cancel_bakeoff`와 `open_bakeoff_round`(마감)가 같은 `BEGIN IMMEDIATE`에서 `status = 'open'`을 선점한다. 취소가 먼저 커밋되면 **0개의 `Round`**가 열리고 기존 `drafts`는 그대로 남는다(D1 불변). 마감이 먼저 커밋되면 `cancel_bakeoff`는 거절되고, 진행 중이던 시안의 늦은 완료·실패도 열린 `Round`를 바꾸지 못한다 | 시안 번호는 재사용·삭제하지 않으며, 취소·마감 경합에서 `Round` 중복·변조가 없다 |
| `enqueueKeeperChat` 일부 전송 실패 | 참가자별 `operationId`가 분리돼 있으므로 실패한 참가자만 `같은 요청 다시 보내기`로 재시도한다(`design-request.ts:91-96` 재사용) | 성공한 참가자에게 중복 메시지를 보내지 않는다 |
| 비평가 Keeper 실패·지연 또는 옛 렌더(`R1`) 메모 늦은 도착 | `critiques`가 비어 있어도 `Round`와 `design_release`는 정상 진행한다. `R1`에 대한 늦은 메모는 `render_sha`로 분리 저장돼 `R2` 화면에 뜨지 않고 `R2` 메모 저장도 막지 않는다 | 비평가 장애와 렌더 교체가 사람 고르기와 최신 메모를 깨지 않는다 |
| 브라우저 슬롯 메모리 초과(`too_heavy`) | 해당 슬롯의 Chromium만 종료하고 해당 시안만 `not_drawn`으로 기록한다. 다른 슬롯의 경연 시안은 그대로 끝난다 | 슬롯 장애가 다른 슬롯에 번지지 않는다 |
| 예산·횟수 상한 | 경연당 참가자 최대 5명, 비평가 관점 최대 4개, 비평가 1회 호출당 글 1,200바이트. 자동 무한 재시도는 두지 않는다 | 폭주·쿼터 소진 방지 |

## 4. 호출처 조사 (Call-site Census)

기준 커밋: `65f3b979d5d13f87c3be8f946aff51c527355e0c`.

### 컴파일러가 강제하는 OCaml 변경 지점

| 파일 | 변경 내용 |
|---|---|
| `lib/design_studio_worker/design_studio_tools.{mli,ml}` | `asked`에 `Critique` 추가, `draw`에 `wait_seconds` 선택 필드 추가 |
| `lib/design_studio_worker/design_studio_state.ml:21-27` | `for_a_keeper`에 `Critique` 분기 추가 |
| `lib/design_studio_worker/design_studio_exports.ml:60-243` | `design_critique` 스키마와 `all` 항목 추가 |
| `lib/design_studio_worker/design_studio_engine.{mli,ml}` | `Semaphore.make 1`(`design_studio_engine.ml:56`)을 엔진 `hello.slots` 기반 세마포어로 교체 |
| `lib/design_studio_worker/design_studio_protocol.{mli,ml}` | `hello`에 `slots` 필드 추가 |
| `lib/design_studio_worker/design_studio_operator.ml:22-53` | operator 액션에 `start_bakeoff`, `cancel_bakeoff`, `open_bakeoff_round` 추가 |
| `lib/design_studio_worker/design_studio_board.ml` | `front`·`design` 응답에 `bakeoffs`·`critiques` 포함 |
| `lib/design_studio_worker/design_studio_lanes.ml` | `design/progress` 레인 행 생성 |
| `lib/design_studio_worker/design_studio_store.ml:11-39` | `bakeoffs`, `bakeoff_entries`, `critiques` 표 추가 (RFC §5에 따라 DB 판 전환 시 반영) |

### 호스트 본체 변경 (필수 1건, PR 3 비동기 완료 라이브 푸시용)

- `lib/lane_addon/lane_addon_worker_protocol.ml` 및 `lib/lane_addon/lane_addon_instance_run.ml`: 워커가 백그라운드 렌더링 종료(`drawn` 또는 `failed`)를 SQLite에 저장한 직후 보내는 `notifications/lane_addon/changed`를 받아 즉시 `Lane_addon_instance.wake e`를 부른다. 이 훅이 있어야 `wait_seconds = 0` 이후 추가 도구 호출 없이도 보드 진행 레일이 실시간으로 끝난다.

### 컴파일러가 잡지 않는 설정·템플릿·대시보드·엔진 지점

- `addons/design-studio/lane.toml:22-39`: `export`에 `"design_critique"`, `[world.outputs.progress]` 추가.
- `config/patch-templates/preset-design-studio/groups/design-critics.toml`: 신규 비평가 그룹 틀(꺼진 기본값).
- `tools/design/src/serve/pool.ts`(신규), `tools/design/src/serve/answers.ts:44-53`, `tools/design/src/serve/limits.ts`, `tools/design/serve.ts`: 슬롯 풀과 슬롯별 감시.
- `tools/design/data/usual.json`(신규), `tools/design/src/usual.ts`(신규), `tools/design/src/studio.ts:166-196`: `usual.json` 비교 문장을 `Drawn.notes`에 추가.
- `dashboard/src/workspaces/design-board/`: `design-start.ts`(멀티 Keeper 선택·방향 씨앗), `design-request.ts`(멀티 발송), `design-answers.ts`(스키마), `design-line.ts`(operator 액션), `design-bakeoff-rail.ts`(신규 진행 레일), `design-choose.ts`(접힌 비평가 메모).

## 5. 범위 밖 (Out of Scope)

- **자동 승자 선택 또는 모델 투표 집계**: D5 위반이다. 최종 선택은 사람만 한다.
- **여러 호스트 머신에 걸친 분산 Chromium 클러스터**: 단일 호스트의 제한된 풀(`N=2..4`)로 끝낸다.
- **Keeper 모델 자동 라우팅·프로바이더 스케줄러 변경**: 각 Keeper가 자기 설정된 모델을 쓰고, 보드는 기존 `readKeeperRosterSources()` 목록에서 고른다.
- **실시간 토큰 스트리밍(글자 단위 타이핑 중계)을 디자인 보드에 띄우기**: 진행 레일은 단계(`queued`/`drawing`/`drawn`/`failed`)만 보여 준다.

## 6. 가장 작은 첫 PR (Smallest First PR)

네 축이 서로 독립이므로 가장 위험이 작고 나머지 축의 발판이 되는 것부터 쪼갠다.

### PR 1: 엔진 제한 슬롯 풀(`N=2..4`) + 작업자 `Semaphore.make slots` + `wait_seconds`

- **포함 파일**:
  - `tools/design/src/serve/pool.ts`, `tools/design/src/serve/answers.ts`, `tools/design/src/serve/limits.ts`, `tools/design/src/protocol.ts`, `tools/design/serve.ts`, `tools/design/test/pool.test.ts`
  - `lib/design_studio_worker/design_studio_protocol.{mli,ml}`, `design_studio_engine.ml`, `design_studio_tools.{mli,ml}`, `design_studio_exports.ml`, `design_studio_make.ml`, `test/test_design_studio_engine.ml`
- **완료 기준**:
  1. `wait_seconds = 0`은 저장 직후 반환하므로 도구 응답 시간은 렌더링 속도 향상을 증명하지 않는다. 따라서 `pool.test.ts` 벤치마크는 동일한 시안 쌍(2건)·동일 엔진 빌드·동일 글꼴 캐시·동일 프레임(`390`, `1440`)에서 워밍업 1회를 뺀 뒤 `K=1`과 `K=2`를 최소 5쌍 교대 실행(`K=1, K=2, ...`)한다.
  2. **첫 제출 시각부터 두 시안 모두 렌더링이 끝나 `drawings`에 저장된 시각까지의 벽시계 중앙값(median wall time)**이 `K=2`에서 단축되고, 두 모드의 출력(타일 해시·측정값) 동치, 실패 0건, 피크 풀 RSS `<= pool_megabytes`를 함께 확인한다.
  3. 한 슬롯에 의도적 `too_heavy` 페이지를 넣어도 다른 슬롯의 정상 시안이 성공하고, 단일 `2,500 MB` 시안이 `K=1`과 단독 `K=2` 모두에서 거절되지 않음을 확인한다.
  4. 모든 슬롯 프로세스에서 네트워크 차단과 샌드박스 켜짐 시험(`tools/design/test/walls.test.ts`)이 통과한다.
- **다음 PR 순서**:
  - **PR 2 (`data/usual.json` + 교정 스크립트 + `Drawn.notes` 계측)**: 엔진과 데이터만 바뀌며 DB·UI 변경이 없다. 고정 표본 묶음에서 두 분수(`ai.matched/ai.eligible`, `human.matched/human.eligible`), 집단별 전체 수, 우선순위를 적용한 사유별 제외 건수, 분모 0의 `측정 불가`, `Drawn.notes` 표시 문구를 재집계 결과와 대조한다. 위 예시의 집단별 합계를 통과시키고, 사람 표본의 `excluded`만 1로 바꾸면 실패해야 한다. 총 제외 수는 같지만 사유가 하나 다른 기록도 재집계에서 불일치로 잡아야 한다.
  - **PR 3 (멀티 Keeper 경연 `bakeoffs` + 호스트 비동기 `wake` 훅 + 보드 `DesignStart` 멀티 선택 + 라이브 진행 레일)**: PR 1의 병렬 렌더링 위에서 동작한다. 완료 기준에 (a) 전원 `wait_seconds = 0`으로 반환해 마지막 도구 깨우기가 `drawing`만 본 뒤 추가 도구 호출·수동 새로고침 없이 백그라운드 렌더링 성공(`drawn`)과 실패(`failed`)가 모두 보드 진행 레일에 실시간 표시되는 시험과, (b) `A` 시안 1 `drawn`·시안 2 `drawing` 중 `B` 완료로 마감될 때 `A` 시안 1+`B`와 `lot` 순서가 한 번만 고정되고 시안 2의 늦은 완료·실패가 `Round`를 바꾸지 않으며 취소가 먼저 커밋되면 `Round`가 0개 열리는 경합 시험을 포함한다. 완료 통지 한 건을 버려도 호스트 재관측만으로 최종 상태가 보드에 반영되는지 확인한다. 성공 시안이 없는 타이머 마감은 `no_successful_drafts`로 닫히며, 늦은 완료 후에도 `Round`가 0개인지 확인한다.
  - **PR 4 (`design_critique` + `design-critics.toml` + `DesignChoose` 접힌 비평가 패널)**: RFC Stage 7 마무리. 완료 기준에 이전 렌더 `R1`에 대한 늦은 `design_critique`가 새 렌더 `R2` 화면에 노출되지 않고 `R2`에 대한 새 비평가 메모 저장도 막지 않음을 확인한다. 접근 가능한 `R1`의 지연 요청과 존재하지 않는 SHA, 다른 시안에 속한 SHA를 각각 보내 첫 요청만 저장되는지 단언한다.

## 7. 위험과 아직 모르는 것

| 위험 | 지금 아는 것 | 대응 |
|---|---|---|
| Chromium 프로세스 4개가 동시에 돌면 저사양 개발 머신에서 RAM이 모자랄 수 있다 | `limits.ts:18` 실측 기준 일반 페이지 1개가 약 600 MB를 쓴다 | 기본값을 `K=2`로 두고, 유휴 슬롯 180초 자동 회수와 풀 합산 상한 `max(3_000, K * 2_000) MB`·슬롯당 `3,000 MB` 상한을 둔다 |
| `usual.json` 기준이 몇 달 뒤 모델 세대가 바뀌면 낡는다 | RFC 9장이 "몇 달마다 바뀐다"고 명시했다 | `measured_at`이 180일을 넘으면 `Drawn.notes`에 기준 날짜가 오래됐음을 함께 적고 교정 스크립트를 다시 돌린다 |
| 비평가 메모가 사람의 판단을 은근히 유도할 수 있다 | ScreenProof 논문(RFC §1)은 모델이 정상 화면 18~62%에서 흠을 지어낸다고 보고했다 | `DesignChoose`에서 기본 접힘 상태를 강제하고, 점수·추천·순위를 스키마 수준에서 금지한다 |
| `wait_seconds = 0` 이후 백그라운드 렌더링 완료가 호스트 `wake` 없이 영영 `drawing`에 묶일 수 있다 | `lane_addon_tool_call.ml:235-239`는 도구 반환 시점에만 `wake`를 부르고, `design_studio_drawings.ml:109-125`는 실패를 DB에 저장하지 않는다 | PR 3에서 `drawn`/`failed` 최종 상태 DB 저장 + `notifications/lane_addon/changed` → `Lane_addon_instance.wake e` 훅을 필수 요건으로 묶어 무후속 호출·무새로고침 E2E로 검증한다 |
