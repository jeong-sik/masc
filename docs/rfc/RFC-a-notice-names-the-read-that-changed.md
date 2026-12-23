---
rfc: "a-notice-names-the-read-that-changed"
title: "알림은 바뀐 읽기를 이름으로 말하고, 대시보드는 그 읽기만 다시 한다"
status: Draft
created: 2026-12-16
updated: 2026-12-18
author: claude
supersedes: []
superseded_by: null
related: ["tui-rereads-what-the-notice-names", "health-wire-words-are-one-closed-set", "keeper-events-reach-their-readers"]
---

# RFC a-notice-names-the-read-that-changed: 알림은 바뀐 읽기를 이름으로 말하고, 대시보드는 그 읽기만 다시 한다

줄 번호는 main `a7c0ffdd42b` 기준이다.
코드에 대한 주장마다 `파일:줄` 을 붙였다.
줄을 대지 못한 주장은 **(추정)** 으로 적었다.

## 0. 요약

- 대시보드를 띄워 두기만 해도 같은 답을 계속 다시 읽는다. 다섯 읽기를 브라우저로 쟀더니 137 회 중 124 회가 304 였다(§1).
- 304 도 서버는 질의를 끝까지 돈다. ETag 는 답을 다 만든 뒤 그 본문으로 만든다(§1.2).
- 원인은 두 겹이다.
  - 서버 알림 이름 하나가 읽기 여럿을 묶는다. `gate` 와, Shell 을 다시 만들 때마다 나오는 `runtime_resolved` 가 그렇다.
  - 대시보드는 그 이름을 문자열 별칭 표로 한 번 더 넓힌다(§2).
- 제안 A(§3):
  - 서버는 읽기 모델 하나에 알림 이름 하나를 붙인다.
  - 대시보드는 알림을 한 곳에서 푼다. 서버 이름마다 답이 바뀌는 읽기를 표에 빠짐없이 적는다.
  - 별칭 표, 문자열 집합, 죽은 키는 hard cut 으로 지운다. 호환 reader 는 두지 않는다.
- 층은 일곱이다. 층마다 따로 착지하고, 어느 층에서 멈춰도 그 층 때문에 놓치는 갱신은 없다(§3, §4). 지금도 놓치는 passage 날 파일 삭제는 L6 이 고친다(§2.2).
- 확인은 고정된 이벤트 흐름을 재생하는 하네스로 한다. 운영 서버는 쓰지 않는다(§5).

## 1. 문제: 운영자가 치르는 값

### 1.1 실측

2026-12-16 운영 대시보드를 읽기만 하며 쟀다. 화면은 가만히 두었다.

| 읽기 | 304 / 읽기 | 본 곳 |
|---|---|---|
| `PatchbayRelayQuery` | 37 / 44 | Lanes, 43초 |
| `ShellStateHostDiskObservationQuery` | 32 / 35 | Lanes 43초 + Pulse 30초 |
| `KeeperToolApprovalsQuery` | 22 / 23 | Lanes, 43초 |
| `DashboardGateQueueQuery` | 22 / 23 | Lanes, 43초 |
| `PulseDataKeepersQuery` | 11 / 12 | Pulse, 30초 |

- 합치면 137 회 중 124 회(약 91%)가 304 다.
- 읽기마다 바로 앞에 알림(change notice)이 하나 있었다.
- 알림은 SSE(Server-Sent Events) 흐름 `GET /api/v1/auth/events` 로 온다(`lib/server/server_account_dashboard_bridge.ml:3`).
- 이 RFC 는 위 표 밖의 운영 숫자를 쓰지 않는다. 빈도가 중요한 곳은 그 빈도를 정하는 코드 경로를 적는다.

### 1.2 304 도 질의를 끝까지 돈다

- 대시보드는 GraphQL GET 을 `cache: 'no-cache'` 로 보낸다(`dashboard/src/core/relay-environment.ts:299`). 브라우저는 매번 `If-None-Match` 를 실어 서버에 묻는다.
- 서버는 `If-None-Match` 를 읽은 뒤(`lib/server/server_routes_http_pages.ml:940`) 질의를 먼저 끝까지 돈다(`:1150-1167`).
- 그다음 답 본문의 digest 로 약한 ETag 를 만든다(`:999-1002`). 같으면 304 로 답한다(`:1178-1179`, `:1080`).
- 질의 전에 답하는 응답 캐시는 루트 필드 넷만 받는다(`lib/graphql_api.ml:19182-19190`). `workspaceMemoryLedger`, `workspaceMemoryContext`, `harnessHealth`, 순수한 `planning` 이다. 다섯 읽기는 여기에 없다.
- 그래서 304 하나는 질의 한 번이다. 304 가 아끼는 것은 본문 전송과 브라우저의 파싱뿐이다.

### 1.3 200 도 바뀐 답이 아닐 수 있다

- `DashboardGateQueueQuery` 는 `waitingSec` 를 고른다(`dashboard/src/api/dashboard-gate-read.ts:153`).
- 서버는 이 값을 읽는 순간의 시각에서 요청 시각을 빼서 만든다(`lib/graphql_dashboard_gate.ml:607-616`).
- 그래서 대기열이 비어 있지 않으면 답이 매초 달라지고 304 가 나지 않는다 **(추정)**. 표의 304 수는 낭비를 덜 센다.

### 1.4 왜 고치나

- 헌장의 성공 기준에 「연속 동작 중 서버 퍼포먼스 유지」가 있다(`docs/constitution.xml:243`). 띄워 둔 화면 하나가 서버에 질의를 계속 돌리게 한다. 화면이 늘면 질의도 그만큼 는다 **(추정)**.
- 운영자 화면에는 아무것도 바뀌지 않는다. 304 는 화면을 바꾸지 않는다.
- 돈은 이유가 아니다. 헌장은 비용을 지금 따지지 않는다(`docs/constitution.xml:448-449`). 이 RFC 는 서버 시간과 화면 반응을 다룬다.

## 2. 지금 구조

### 2.1 서버: 알림 한 장이 나가는 길

1. 사건(event)이 서버 버스에 실린다. 다리(bridge)는 프레임을 그대로 넘기고, 볼 수 있는 사람에게만 보낸다(`server_account_dashboard_bridge.ml:166-172`, 판정 `:137-164`).
   - Board 알림만 예외다. 내용을 지운 불투명 Board 프레임으로 바꿔 보낸다(`:167-168`, 프레임 `:124-131`).
   - Keeper 사건은 그 Keeper 를 읽을 수 있는 사람에게만 간다(`:141-143`, `Server_keeper_event_readers.reads`).
   - Workspace 사건은 `type` 이 아래 넷일 때만 지나간다(`:144-163`).
   - 아는 dataset 의 `workspace_dataset_changed`, `tui_v2_dataset_changed`, `workspace_message_delivery_changed`, 내부 agent run(관리자만)이다.
2. 서버 안에는 이미 타입이 있다.
   - `Server_observation_input.t` 는 사건 이름을 한 번 풀어 만든 닫힌 variant 다(`lib/server/server_observation_input.mli:48-94`). 날 사건을 푸는 곳은 `of_fields`(`server_observation_input.ml:158-230`)와 `of_event`(`:244-251`)다. 밖으로 내보내는 것은 `of_event` 다(`server_observation_input.mli:96`).
   - 날 사건이 아니라 프로세스 안 hook 으로만 오는 입력도 있다. 승인 감사, Workspace agent 신호, 도구 호출 기록, telemetry 빈칸, 전송 상태, 운영자 판단, Board attention 이다(`server_observation_input.ml:253-286`).
   - `Server_dashboard_observation_broadcast.observations` 는 그 variant 를 `{topic; scope}` 목록으로 바꾼다(`lib/server/server_dashboard_observation_broadcast.ml:9-77`). 와일드카드 갈래가 없다.
   - `topic` 은 ATD 열거형 `dashboard_observation_topic` 이고 이름이 34개다(`lib/sse_event/sse_event.atd:7-42`). `scope` 는 Workspace·Keeper·Operation·Artifact 다(`:49-54`).
   - 입력 없이 바로 쓰는 생산자는 `Dashboard_observation_commit` 을 부른다(`lib/dashboard_observation_commit.ml:37-41`). 예: 디스크 관찰(`lib/server/host_disk_observer.ml:19`), 외부 활동의 Gate 라벨(`lib/external_activity_capture.ml:25-29`), turn 을 열고 닫을 때의 `telemetry`(`lib/keeper/keeper_registry_setup.ml:1384`, `lib/keeper/keeper_registry.ml:133`), Phase 가 바뀔 때의 `attribution`(`lib/dashboard_attribution.ml:33`).
3. 알림은 `workspace_dataset_changed` 프레임에 dataset `dashboard_observation` 으로 실린다(`lib/workspace_dataset_event.ml:300-324`).
   - scope 가 Keeper 면 그 Keeper 사건으로, Workspace 면 Workspace 사건으로 나간다(`:293-298`).
   - 그래서 Keeper 알림은 위 1 의 Keeper 가시성 검사를 받는다. Workspace 알림은 받지 않는다.
4. 같은 key 의 알림이 함께 대기 중이면 하나로 합친다(`lib/server/server_workspace_invalidation.ml:1-25`, 쓰는 곳 `server_dashboard_observation_broadcast.ml:79-82`).

읽는 쪽은 둘이다.

- TUI 는 이 알림을 ATD 디코더로 푼다(`lib/masc_tui/protocol/wire_observer.ml:275-282`). 이름마다 갈래를 둔다(`lib/masc_tui/store/update_sse.ml:803-909`).
  - 모르는 topic 은 디코드 오류(`Undecodable`)다. TUI 는 사건 기록만 남기고 그 프레임을 건너뛴다(`update_sse.ml:1671-1680`).
  - 모르는 dataset 이름은 오류 없이 건너뛴다(`wire_observer.ml:284-295`).
- 대시보드는 타입으로 풀지 않는다.
  - `extractObserverTopics` 가 프레임의 여러 칸에서 문자열을 모은다(`dashboard/src/core/observer.ts:291-328`). `event`, `data.type`, `event_type`, `method`, `kind`, `topic`, `dataset(s)`, `payload.*`, `params.*` 이다.
  - `SERVER_TOPIC_ALIASES` 가 그 문자열을 더 넓은 문자열 묶음으로 바꾼다(`observer.ts:103-169`).
  - `scope` 는 읽지 않는다(`observer.ts:291-328`).
  - 그 문자열이 캐시 항목을 무효로 만든다(`observer.ts:339`, `dashboard/src/core/resource-cache.ts:574-605`). 화면은 자기 문자열 집합으로 다시 읽을지 정한다.
  - 규모: `subscribeObserverFrames` 를 부르는 파일 42개, `extractObserverTopics` 호출 32곳, 캐시 등록 `topics: [` 61곳이다(`rg`, 시험·`observer.ts` 제외).

### 2.2 다섯 읽기와 어긋남

어긋남은 이렇게 정한다. 알림이 읽기를 부르는데, 그 알림이 말하는 변경으로는 그 읽기의 답이 바뀔 수 없는 경우다.

답의 칸은 둘로 나뉜다.

- 사건 칸: 저장소나 메모리가 바뀔 때만 바뀐다. 그 변경의 알림을 따르면 된다.
- 시각 칸: 아무 사건 없이 시각이 지나기만 해도 바뀐다. 따를 알림이 없다. 셋 중 하나로 다룬다.
  - **때맞춘 알림**: 서버가 다음에 값이 바뀌는 시각에 깨어나 알린다. 선례는 경로 휴식(`lib/server/server_provider_rest_broadcast.ml:177-198`)과 디스크 관찰(`lib/server/host_disk_observer.ml:1-9`)이다.
  - **화면이 센다**: 서버는 시각의 원천만 주고 화면이 지금 시각으로 센다. 선례는 Lanes 의 「…부터」다(`dashboard/src/workspaces/lanes/lanes-flow-queued.ts:38-40`).
  - **주기 읽기**: 화면이 이름 붙인 주기로 다시 읽는다.

**① `PatchbayRelayQuery` (Lanes)**

- 읽는 것: 그룹(구성원 램프 포함)·패치·템플릿·Add-on 이다(`lib/graphql_patchbay.ml:470-487`). 램프는 `Patchbay_group_rosters.keeper_status` 에서 온다(`graphql_patchbay.ml:762-770`).
  - 그룹 fragment 는 그룹의 검사 정의(`checks`)와 검사 실행(`checkRuns`)도 고른다(`dashboard/src/workspaces/lanes/patchbay-relay.ts:229-269`). 정의는 그룹 파일에서 온다(`graphql_patchbay.ml:3725-3729`).
  - 케이블마다 「케이블이 넣었고 아직 turn 이 가져가지 않은 줄」의 수와 가장 오래된 시각(`passage.waiting`)도 읽는다(`patchbay-relay.ts:338-347`, 매핑 `:910-916`, `:959`, 서버 타입 `lib/patchbay/patchbay_passage.mli:182-185`).
  - 서버는 케이블이 줄을 넣은 모든 Keeper 의 사건 대기열을 읽어 이 수를 센다(`graphql_patchbay.ml:945-966`, `:970-1000`). 그룹 구성원이 아닌 Keeper 도 들어간다. `keeper:<name>` 으로 가는 케이블이 그렇다. 패치베이 사건 줄과, 케이블이 깨우는 일정 tick 줄을 함께 센다(`:953-961`).
  - Lanes → 목록은 이 수를 「큐에 남은 사건 N건 · …부터」로 그린다(`lanes-flow-queued.ts:14-18`, `:38-40`, `dashboard/src/workspaces/lanes/lanes-flows.ts:254-259`).
- 부르는 알림: dataset `patchbay` 다(`dashboard/src/workspaces/lanes/patchbay-live.ts:33-38`).
  - 서버는 라우팅 한 번에 효과가 하나라도 있을 때 이것을 낸다(`lib/patchbay_runtime.ml:1626-1630`, `:1917` → `:431`). 케이블이 줄을 넣는 때다.
  - Keeper 선언 스냅숏이 무효가 될 때도 낸다(`lib/workspace_dataset_event.ml:345-346`).
  - 패치나 그룹 파일을 저장하거나 지울 때도 낸다(`graphql_patchbay.ml:3297-3304`).
  - 검사 실행이 바뀌면 검사 서비스가 낸다(`lib/server/server_bootstrap_maintenance.ml:495-496`). 실행의 첫 줄을 쓴 뒤, 첫 멈춤 요청 뒤, 끝을 적은 뒤, 끝을 처음 못 적었을 때다(`lib/keeper/keeper_check_run_service.mli:66-70`).
- Lanes 흐름 탭은 Keeper 카드를 새로 읽을 때마다 패치 목록도 묻는다(`dashboard/src/workspaces/lanes/workflows-tab.ts:481-484`, 설명 `:470-472`). 카드를 부르는 문자열 집합에는 Task·Goal·검증 이름도 있다(`workflows-tab.ts:84-103`).
- 어긋남: 패치베이 줄과 무관한 Keeper 카드 갱신과 Task·Goal 변경은 답을 바꾸지 못한다. Task·Goal 행은 view 에 없다(`graphql_patchbay.ml:470-487`). 질의가 고르는 Goal 칸은 `goalThroughput.linkedGoalIds` 하나다(`patchbay-relay.ts:482-484`). 이 값은 켜진 패치의 유틸리티·케이블에 적힌 필터·Gate 와 그룹의 goal 목록에서 온다(`graphql_patchbay.ml:2103-2159`). Goal 저장소는 질의가 고르지 않는 칸에만 쓴다(`:2161-2171`).
- 빈자리 넷: 아래 네 변경은 ① 의 답을 바꾸지만 서버가 `patchbay` 를 내지 않는다.
  - 구성원 램프가 바뀔 때.
  - 대기열에서 케이블 줄이 빠질 때. turn 이 줄을 가져가면 대기열 커밋은 `keeper_waiting_inventory_changed`(`queue_kind = event_queue`)와 `keeper_event_queue_changed` 만 낸다(`lib/keeper/keeper_registry_event_queue.ml:10-24`, `lib/server/server_keeper_event_queue_broadcast.ml:1-19`). typed 알림은 `keeper_composite`(K)와 `gate`(W)다(`server_dashboard_observation_broadcast.ml:28-32`).
  - passage 날 파일을 지울 때. ① 은 기록의 가장 오래된 시각(`passageRecord.oldestAt`)을 고른다(`lib/patchbay_passage_store.mli:18-19`). 지운 날에 들어와 아직 대기열에 있는 줄은 어느 케이블의 줄도 아니게 된다(`:76-77`). 날 파일은 운영자 기간이 지나면 지운다(`lib/dated_jsonl/dated_jsonl_store.ml:164-166`). 지운 뒤 부르는 자리는 Keeper turn 기록만 가른다(`lib/server/server_runtime_startup_maintenance.ml:47-62`).
  - Add-on 선언이 바뀔 때. ① 의 Add-on 칸(`availableAddons`)은 부를 때마다 선언 폴더를 다시 읽는다(`graphql_patchbay.ml:1568-1577`). 선언 맞추기는 유지보수 박자마다 돌고(`lib/lane_addon/lane_addon_runtime.ml:6582-6592`), 끝에 `Configuration_changed` 하나만 낸다(`:6535`). 그 처리는 Lanes 표시가 바뀐 때만 dataset `lanes` 를 낸다(`lib/lane_registry/lane_inventory.ml:345-351`, `:376-382`).
  - 지금은 흐름 탭의 넓은 다시 읽기가 앞의 둘을 우연히 메운다. 흐름 탭은 `keeper`·`keeper_turn` 으로 카드와 패치 목록을 함께 다시 읽는다(`workflows-tab.ts:698-710`, `:726-727`).
    - 램프: Phase 가 바뀌면 registry 가 항목을 바꿔 넣으며 `keeper_row_changed` 를 낸다(`lib/keeper/keeper_registry_setup.ml:59-76`). 그 별칭이 `keeper` 를 만든다(`observer.ts:107`).
    - 빠진 줄: `keeper_waiting_inventory_changed` 별칭이 `keeper`·`keeper_turn` 을 만든다(`observer.ts:115`).
    - L1 하네스의 램프 단계와 대기열 단계가 둘을 잰다(§5.3). `keeper_row_changed` 별칭을 비우면 램프 단계의 ① 요청이 사라진다.
  - 날 파일 삭제는 지금도 놓친다. 지운 뒤에는 직접 커밋 `telemetry`(W) 하나만 나간다(`server_runtime_startup_maintenance.ml:113-122`). 서버 시작 때와 24시간마다 같은 함수가 돈다(`:110-112`).
  - 대시보드는 `telemetry` 를 `model_metrics`·`tool_metrics`·`keeper_costs`·`keeper_efficiency` 로 넓힌다(`observer.ts:165`). 흐름 탭은 이 넷을 듣지 않는다(`workflows-tab.ts:84-103`).
  - 선언 변경은 흐름 탭이 일부만 메운다. 흐름 탭은 `lanes`·`lane_addons` 도 듣는다(`workflows-tab.ts:84-87`). 둘 중 하나가 뒤따를 때만 메운다. 패치베이 화면의 읽기는 `patchbay` 만 들어(`patchbay-live.ts:33-38`) 놓친다.
  - `lane_addons` 는 ① 을 바꾸지 못한다. 이 dataset 은 Add-on 관찰을 커밋할 때마다 나간다(`lane_addon_runtime.ml:982-987`). ① 의 Add-on 칸은 선언에서만 오고, 울림 칸(`rings`)은 Add-on 종류의 고정 능력이다(`graphql_patchbay.ml:706-707`, `lib/patchbay/patchbay_jack_rings.mli:69`). 관찰 커밋은 둘 다 바꾸지 않는다.
- 시각 칸: 없다. 「…부터」는 화면이 `oldestAt` 으로 센다(화면이 센다). 검사 실행의 `startedAt`·`endedAt` 은 적힌 시각이라 시간이 흘러도 바뀌지 않는다.

**② `ShellStateHostDiskObservationQuery` (모든 화면)**

- 읽는 것: `dashboardShell(light: true).diskObservation` 이다(`dashboard/src/shell/shell-state.ts:596-625`). 서버는 이 값을 게시된 Shell 스냅숏에서 꺼낸다(`lib/graphql_dashboard_shell.ml:596-604`).
- 부르는 알림: `runtime_resolved` 가 든 모든 프레임이다(`shell-state.ts:866-868`).
- 서버는 Shell 을 다시 만들 때마다 비교 없이 게시하고 `runtime_resolved` 를 낸다(`lib/server/server_dashboard_snapshot_sources.ml:225-236`, `lib/dashboard/dashboard_snapshot.ml:112-126`).
- Shell 을 다시 만드는 입력은 많다.
  - 모든 Keeper 의 Phase·Composite·Row 가 `ide_presence` 를 낸다(`server_dashboard_observation_broadcast.ml:12-17`). `ide_presence` 는 Shell 을 다시 만든다(`server_dashboard_snapshot_sources.ml:8`).
  - 전체 Keeper 행, 실행 무효화, Backlog, 런타임 설정·probe·사용량·standing, 클라이언트·저장소도 그렇다(`server_dashboard_snapshot_sources.ml:7`, `:20-50`).
- 화면에 보이는 디스크 값은 판정, ENOSPC 횟수, probe 오류, 정수로 반올림한 사용률이다(`shell-state.ts:531-589`). 이 값을 쓰는 곳은 상단 막대 하나다(`:591-594`, `dashboard/src/shell/top-bar.ts:482`). 질의는 바이트까지 고르지만(`shell-state.ts:612-616`) 그리지 않는다. Infra 의 저장소 카드는 다른 질의의 값을 그린다(`dashboard/src/workspaces/infra/sandboxes-tab.ts:355`).
- 관찰자가 견주는 값(reading)은 건강, probe 오류, 0.5% 칸, ENOSPC 횟수다(`lib/keeper_runtime/keeper_disk_pressure.ml:269-287`, `:300`). 0.5% 칸은 `floor(pct × 2)` 라서(`:284`) 반올림이 바뀌는 경계를 모두 담는다. 그래서 화면에 보이는 값은 reading 이 바뀔 때만 바뀐다.
- 디스크 관찰자는 TTL 마다 reading 을 다시 재고, 다를 때만 `host_disk` 를 낸다(`lib/server/host_disk_observer.ml:1-9`).
- 어긋남: Shell 을 한 번 다시 만들 때마다 디스크를 한 번 읽는다. 다시 만든 이유는 대부분 디스크와 무관하다.
- 주석은 「읽는 사람이 볼 것이 바뀔 때 Shell 을 다시 만든다」고 적는다(`shell-state.ts:772-780`). 서버는 비교하지 않으므로 이 주석은 틀렸다.
- 시각 칸: 바이트와 실수 퍼센트는 probe TTL 마다 바뀐다(`keeper_disk_pressure.ml:224-251`). 화면은 그리지 않는다. 그리는 칸은 관찰자가 TTL 마다 재서 바뀔 때 알린다(때맞춘 알림).

**③ `KeeperToolApprovalsQuery` (모든 화면의 Shell)**

- 읽는 것: Keeper 도구 승인 대기 목록이다(`dashboard/src/api/keeper-tool-approvals.ts:16-30`). 원천은 메모리의 승인 registry 다. registry 는 대기열이 아니다(`lib/keeper/keeper_tool_approval_registry.mli:1-18`).
- 답을 바꾸는 사건은 `keeper_tool_approval_waits_changed` 하나다(`lib/keeper/keeper_tool_approval_broadcast.mli:1-14`).
- 부르는 알림:
  - Shell 의 HITL(사람 확인이 필요한 일) 표가 `approval`, `approvals`, `approval:pending`, `tool_approval` 을 이 읽기로 보낸다(`shell-state.ts:1779-1798`).
  - 별칭 표는 대기 목록 변경, 대기열(waiting inventory) 변경, 승인 모드 변경, durable Gate 대기열 사건 `approval:*`, 확인 대기 변경을 `approval` 로 바꾼다(`observer.ts:115-122`). 알림 `gate` 도 `approval` 이 된다(`observer.ts:137-138`).
- 서버의 `gate` 는 입력 13가지와 직접 커밋 하나에서 나온다(`server_dashboard_observation_broadcast.ml:28-32`, `:35-36`, `:38`, `:58-60`, `external_activity_capture.ml:29`).
- 어긋남: 그중 이 답을 바꾸는 것은 `Tool_approval_waits` 하나다.
- 시각 칸: 없다. 고르는 칸은 물은 시각과 제한 시간 같은 고정 값이다(`keeper-tool-approvals.ts:16-30`).

**④ `DashboardGateQueueQuery` (모든 화면의 Shell)**

- 읽는 것: durable Gate 승인 대기열이다(`dashboard/src/api/dashboard-gate-read.ts:141-167`).
- 답을 바꾸는 사건:
  - `approval:pending|resolved|summary_updated` 다(`lib/keeper/keeper_approval_queue_projection.ml:5-7`, 푸는 곳 `server_observation_input.ml:201`).
  - 같은 커밋이 내는 대기열의 승인 종류 알림이다(`lib/keeper/keeper_approval_queue_entry_update.ml:36`).
  - 승인 감사(`server_dashboard_observation_broadcast.ml:58-60`)와 외부 활동의 Gate 라벨(`external_activity_capture.ml:25-29`)이다.
- 부르는 알림: HITL 표의 `approval`·`approvals`·`approval:pending`·`gate` 줄이다(`shell-state.ts:1780-1782`, `:1789`).
- 어긋남: `gate` 를 내는 13가지 중 물음(Asks), 도구 승인 대기·모드, Keeper 사건 대기열, 규칙, Gate 모드, 설치 물음, 커넥터, 확인 대기는 이 대기열을 바꾸지 않는다. 대기 목록·모드 변경은 `approval` 별칭으로도 이 읽기를 부른다(`observer.ts:116-117`).
- 시각 칸: `waitingSec` 다(§1.3). 대시보드는 요청 시각 `requestedAt` 도 이미 고른다(`dashboard-gate-read.ts:152`). 화면이 세면 서버 칸이 필요 없다. TUI 질의는 `waitingSec` 만 고른다(`lib/masc_tui/protocol/dashboard_gate_graphql/dashboard_gate_graphql_query.ml:8`). 바꿀지는 §9-6 이다.

**⑤ `PulseDataKeepersQuery` (Pulse)**

- 읽는 것: Keeper 목록의 행이다(`pulse-data.ts:324`).
  - 행 필드는 상태, phase, 건강, 다음 행동, attention, blocker, 경로 휴식, 운영자 처분, 실패 연속, 최근 turn 등이다(`lib/keeper/keeper_tool_surface_ops.ml:636-666`).
  - 행을 만드는 코드에 승인·물음·대기열을 읽는 줄이 없다(`keeper_tool_surface_ops.ml:600-666`, `rg`). attention 은 런타임 blocker 와 실행 영수증의 처분에서만 나온다(`lib/keeper/keeper_status_bridge_blocker.mli:75-102`).
- 부르는 알림: `keeper`, `keeper_row_changed`, `keeper_roster_changed`, `keeper_turn_complete`, `provider_standing`, `keeper_turn`, `keeper_lifecycle` 이다(`pulse-data.ts:1489`).
  - 별칭이 memory 건강(`observer.ts:114`)과 승인 모드 변경(`:117`)을 `keeper` 로 바꾼다.
  - 대기열 변경(`:115`)과 대기 목록 변경(`:116`)은 `keeper_turn` 이 된다.
- Pulse 는 자기 이름 하나만 맞아도 묶음 전체를 다시 부른다(`dashboard/src/workspaces/pulse/index.ts:316-337`). 12초 TTL 이 지난 항목은 그때 다시 읽는다(`pulse-data.ts:1534-1538`).
- 어긋남: 승인 모드, memory 건강, 대기열, 대기 목록 변경은 행을 바꾸지 않는다. TTL 이 지난 뒤에는 Board·memory 알림도 이 읽기를 부른다.
  - 행 JSON 에는 이 넷에서 오는 칸이 없다(`lib/keeper/keeper_tool_surface_ops.ml:641-666`, `meta` 는 `:231-245`). context 칸은 turn 기록에서 온다(`lib/keeper/keeper_context_observation_projection.ml:169`, `:314`).
  - ⑤ 가 고르는 다른 칸의 원천은 L3 에서 따라갔다(§3.5). 알림 없이 시각으로 바뀌는 칸은 아래 「시각 칸」에 적는다.
- candle 알림은 어긋남이 아니다. ⑤ 는 `candleBalanceMilli` 를 고른다(`pulse-data.ts:386`, `:397`, `:408`). 잔액은 원장이 늘 때와 읽는 시각에 감쇠할 때 바뀐다(`lib/candle_runtime/candle_observe.mli:1-4`, `:34-38`). 원장 추가는 dataset `candle_ledger` 를 내고, 건드린 Keeper 마다 `keeper_row_changed` 도 낸다(모든 Keeper 면 `keeper_roster_changed`, `lib/server/server_candle_broadcast.ml:1-9`). 다만 Pulse 는 이 칸을 매핑만 하고 그리지 않는다(`pulse-data.ts:582`, `:620`, `:657`, 행 타입 `dashboard/src/workspaces/pulse/types.ts:81`).
- 시각 칸:
  - 경로 휴식 `runtimePathRest` 는 시각으로 바뀐다(`lib/keeper/keeper_tool_surface_ops.ml:337-340`). 서버가 다음 해제 시각에 깨어나 바뀐 Keeper 마다 `keeper_row_changed` 를 낸다(`server_provider_rest_broadcast.ml:177-182`). 때맞춘 알림이다.
  - `candleBalanceMilli` 는 감쇠로 바뀐다. 그리지 않으므로 질의에서 뺀다. L1b 가 L3 으로 미뤘다(§3.3, §3.5).
  - 다음 행동 `next_action` 은 시각으로 바뀐다. 행은 diagnostic 의 `next_action_path` 를 옮긴다(`lib/keeper/keeper_tool_surface_ops.ml:630-633`). 한 번도 돌지 않은 Keeper 는 만든 지 120초 안이면 `startup`, 그 뒤면 `never_started` 다(`lib/keeper/keeper_status_runtime.ml:11`, `:230-243`). 행은 이 마감 시각을 버리는 `keeper_diagnostic_json` 을 쓴다(`keeper_tool_surface_ops.ml:412`). 그래서 이 바뀜에는 알림이 없다. Pulse 는 이 칸을 `keeper_failure` 항목의 오류 상세에서만 보여 준다(`dashboard/src/workspaces/pulse/index.ts:144`, `:862-868`).
  - 최근 turn 칸 `recent_turns` 는 서버가 읽을 때 24시간으로 자른다. 스파크라인은 화면 시각으로 다시 자른다(`dashboard/src/workspaces/pulse/pulse-model.ts:465-`). Shell 점수표가 없을 때 쓰는 KPI 대체값은 자르지 않고 더한다(`pulse-model.ts:271-282`).

**Pulse 의 다른 자원**

다섯 읽기는 아니지만 L1 이 Pulse 의 다시 읽기를 바꾸므로 함께 적는다.

- 비용은 굴러가는 창이다(`PulseDataKeeperCostsQuery($windowMinutes)`, `pulse-data.ts:692-716`). 24시간 지표(`:1166-1170`, 읽기 `:1552-1557`)와 candle 요약(`:1584-1588`)도 그렇다. 셋 다 시각 칸이다.
- 지금 셋은 TTL 이 지난 뒤 아무 Pulse 알림이 오면 묶음과 함께 다시 읽힌다(`pulse/index.ts:316-337`, TTL `pulse-data.ts:1539-1543`, `:1553-1557`, `:1584-1588`). 사건이 없는 동안은 멈춘다.

### 2.3 죽은 키

대시보드가 기다리지만 이 흐름에 오지 않는 이름이다.

1. 서버도 별칭 표도 만들지 않는 이름이다(서버 `lib`·`bin` 리터럴 0, TUI·시험 제외, `rg`). 별칭 출력(`observer.ts:103-169`)에도 없다.
   - `tool_approvals`, `keeper_asks`, `gate_approval`(`shell-state.ts:1784`, `:1788`, `:1790`)
   - `dataset_invalidation`: `workflows-tab.ts:102`, `dashboard/src/workspaces/account/provider-accounts-read.ts:34`, `dashboard/src/workspaces/settings/host-providers-panel.ts:48`, `dashboard/src/workspaces/runtime/lanes-tab.ts:715`, `:716`, `dashboard/src/workspaces/runtime/quotas-tab.ts:586`, `dashboard/src/workspaces/runtime/cache-stats-reads.ts:28`, `dashboard/src/workspaces/runtime/mcp-clients-reads.ts:28`, `dashboard/src/workspaces/runtime/efficiency-tab.ts:1003`, `dashboard/src/workspaces/runtime/tools-tab.ts:1158`
   - `provider_accounts`: `provider-accounts-read.ts:34`, `:166`, `dashboard/src/workspaces/provider-credentials/integrations-read.ts:157`, `quotas-tab.ts:584`. 서버의 같은 글자는 REST 본문 키다(`lib/auth_preview.ml:704`). L5 가 이 이름을 typed 알림으로 만든다(§3.7).
   - `setup_inventory`: `dashboard/src/workspaces/runtime/setup-inventory-read.ts:233`, `host-providers-panel.ts:48`, `quotas-tab.ts:585`
2. 다리가 버리는 Workspace 사건 이름이다. 모두 Workspace 사건으로 나가고, 다리의 통과 목록(`server_account_dashboard_bridge.ml:144-163`)에 없다.
   - `goal_projection_changed`(`lib/goal_projection_broadcast.ml:1-10`)
   - `schedule_store_invalidated`(`lib/schedule_invalidation_event.ml:2`, 보내는 곳 `lib/server/server_schedule_invalidation.ml:6`). 대시보드와 TUI 가 기다리는 `schedule_store_changed`·`scheduled_automation_changed` 는 서버가 만들지 않는 이름이다.
   - `runtime_config_changed`(`lib/server/server_runtime_config_broadcast.ml:3-4`)
   - `gate_connector_changed`(`lib/server/server_gate_connector_broadcast.ml:1-4`)
   - `lane_addon_asks_changed`(`lib/lane_addon/lane_addon_ask_broadcast.ml:5`)
   - `lane_addon_exports_changed`(`lib/lane_addon/lane_addon_exports_broadcast.ml:9`)
   - `execution_snapshot`(`lib/server/server_dashboard_http_execution_surfaces.ml:116-117`)
   - 이 이름을 기다리는 곳: 별칭 키(`observer.ts:125`, `:128`, `:154`, `:159-161`), `RELEVANT_TOPICS`(`workflows-tab.ts:94`, `:98`), HITL 표(`shell-state.ts:1793`), Pulse(`pulse-data.ts:1488`, `:1496`).
   - 서버는 이 변경을 typed 알림으로만 전한다. 예: `Store Goals → telemetry`(`server_dashboard_observation_broadcast.ml:42`).
3. 이 흐름에 없는 이름이다: `task_updated`, `goal_updated`(`workflows-tab.ts:93`, `:97`). 서버 리터럴은 SSE 가 아닌 곳에만 있다(`lib/goal_document.ml:93`, `lib/runtime_claude_code.ml:1310`).
4. TUI 의 옛 프레임 이름 `dashboard_observation_changed` 갈래다(`wire_observer.ml:316`). TUI 밖 `lib`·`bin` 에 생산자가 없다(`rg`).

### 2.4 같은 커밋이 두 번 온다 (추정)

- 저장소 커밋 하나가 날 사건(raw event)과 typed 알림으로 두 번 온다.
  - 예: `keeper_tool_approval_waits_changed` 날 사건 하나가 온다.
  - 그것을 푼 알림 `keeper_composite`(Keeper)와 `gate`(Workspace)도 온다(`server_dashboard_observation_broadcast.ml:28-32`).
- 서버는 같은 key 의 대기 알림만 합친다(`server_workspace_invalidation.ml:1-25`). 날 사건과 알림은 따로 나간다 **(추정)**.
- 대시보드는 화면마다 늦춤(debounce)으로 둘을 대개 하나로 합친다.
  - Lanes 250ms(`workflows-tab.ts:709`), Shell 350ms(`shell-state.ts:1821`), Pulse 450ms(`pulse/index.ts:336`)다.
  - 둘이 늦춤 창 밖으로 벌어지면 두 번 읽는다 **(추정, 재지 않음)**.

### 2.5 다시 연결과 틈

- 다시 연결: handshake 가 읽는 쪽이 뒤처졌을 수 있다고 보면 캐시 전체를 무효로 하고 reconnect listener 를 부른다(`observer.ts:512-514`, `:527-533`). replay 가 `resumed` 가 아니거나, 직전에 틈이 기록됐거나, 다시 연결 시도 중이면 그렇게 본다.
- 틈(gap)은 두 갈래다. `markStreamGap` 이 `schedules` 하나만 무효로 하고 resync listener 에 이유를 문자열로 넘긴다(`observer.ts:225-236`).
  - 서버 틈: 서버는 replay 에 빈칸이 있으면 `observer_resync_required` 프레임을 `reason: replay_gap` 으로 보낸다(`server_account_dashboard_bridge.ml:233-241`, `:376-382`). cursor 에 instance 가 없으면 `unscoped_cursor` 로 보낸다(`:364-375`). 대시보드는 이 프레임을 `extractObserverTopics` 결과의 문자열로 찾는다(`observer.ts:365-373`).
  - 전송 손실: HTTP 상태(`observer.ts:489`), handshake 오류(`:503`), EOF(`:644`), 끊김(`:663`)이다.
- 틈 뒤에는 늘 「뒤처졌을 수 있다」 handshake 가 함께 온다.
  - 서버 틈 프레임과 handshake 의 `resumed-after-gap` 은 같은 replay 결과에서 나온다(`lib/server/server_observer_scope.ml:33-39`, `lib/sse_wire/sse_wire.ml:304-309`, `:317-319`). 그래서 서버 틈 프레임은 늘 그 handshake 바로 뒤에 온다.
  - `unscoped_cursor` 의 handshake(`reset-unscoped-cursor`)는 대시보드 파서가 받지 않는다(`dashboard/src/lib/observer-protocol.ts:33-58`). 대시보드는 그것을 handshake 오류로 보고 다시 연결한다(`observer.ts:498-505`).
  - 전송 손실 뒤의 다시 연결은 틈이 기록됐으므로 「뒤처졌을 수 있다」가 된다(`observer.ts:512-514`).
- 화면 여섯 곳이 `reason === 'observer_resync_required'` 로 서버 틈만 고른다(`dashboard/src/workspaces/work/work-read.ts:29`, `work/inbox-tab.ts:848`, `work/task-sources.ts:444`, `work/goals-tab-reads.ts:502`, `knowledge/memory-tab.ts:748`, `keepers/keeper-memory-tab.ts:252`). 문자열 분류기다.
- 디스크(`shell-state.ts:869-870`), Pulse(`pulse/index.ts:338-344`), 패치베이(`patchbay-live.ts:131-132`), 흐름 탭(`workflows-tab.ts:729-730`)은 이유를 보지 않고 틈과 다시 연결 모두에서 읽는다. 그래서 전송 손실 한 번에 두 번 읽는다. 손실 때 한 번, 다시 연결 때 한 번이다(다시 연결 대기가 첫 읽기보다 길 때).
- Shell 의 HITL 읽기(승인·대기열·물음·planning·검증)는 틈 listener 에서 사건 기록만 남긴다(`shell-state.ts:1770-1777`). 다시 읽기는 다시 연결 listener 가 다섯 원천 모두 한다(`:1881-1885`). 틈마다 위 handshake 가 함께 오므로 HITL 도 틈 뒤에 다시 읽는다.

### 2.6 빌드가 다른 탭과 TUI

- 다리는 관찰자 빌드 정보를 헤더로 보낸다(`server_account_dashboard_bridge.ml:319-326`). 헤더 이름은 `lib/sse_wire/sse_wire.ml:258-266` 에 있다. 빌드 commit 은 없을 수 있다(`binary_commit : string option`, `:232`, `:265`).
- 대시보드 handshake 는 instance 와 replay 만 읽는다(`dashboard/src/lib/observer-protocol.ts:33-58`).
- 서버를 올린 뒤에도 열려 있던 탭은 옛 번들로 새 알림을 읽는다. 알림 이름을 hard cut 으로 바꾸면 이 탭은 새 이름을 모른다(§4.5).
- 서버보다 오래된 TUI 도 같다. TUI 는 모르는 topic 을 디코드 오류로 받고 건너뛴다(§2.1). hard cut 뒤에는 `keeper_row`·`gate_queue` 같은 새 이름에 다시 읽지 않는다.

## 3. 설계 A

### 3.1 원칙

1. 알림 이름 하나는 읽기 모델 하나를 가리킨다. 뜻은 「이 읽기의 답이 바뀌었을 수 있다」 하나다.
2. 서버는 입력과 이름의 짝을 `observations` 한 곳에서 빠짐없이 정한다. 와일드카드 갈래를 쓰지 않는다.
3. 대시보드는 프레임을 한 곳에서 푼다. 서버 이름마다 답이 바뀌는 읽기를 표에 적는다. 표의 이름이 ATD 와 같은지는 시험이 본다(§4.2).
4. 알림은 projection 이다. 받았다는 확인(ack), 순서, 재시도 의무를 만들지 않는다. 놓친 알림은 「뒤처졌을 수 있다」 handshake 에서 다시 읽어 메운다. 전송 손실과, handshake 가 이미 말한 틈 프레임에서는 따로 읽지 않는다(§3.3, §4.4).
5. 새로 저장하는 상태는 없다. 서버 메모리에 비교 기준을 두는 곳이 셋 생긴다. L5 Shell 과 L6 램프는 마지막으로 알린 값을 둔다. L6 케이블 줄 감시는 빠진 줄 모음과 대기열을 못 읽은 Keeper 모음을 둔다(§3.8). 셋 다 파생 값이다. 서버를 다시 띄우거나 workspace scope 를 다시 설치하면 빈 채로 시작한다. 첫 계산이 한 번 알린다. 케이블 줄 감시는 빠진 줄이나 못 읽은 대기열이 있을 때 알린다. 그 감시를 위해 passage 저장소는 기록 전체의 줄 색인도 프로세스 메모리에 둔다. 이 색인도 날 파일에서 다시 쌓는 파생 값이다(§3.8).
6. 이름을 바꾸면 hard cut 이다. 옛 이름을 읽는 reader 를 두지 않는다. 서버와 대시보드 번들은 같은 빌드로 나간다. 열려 있던 옛 탭은 §4.5 가 다룬다.

### 3.2 층 한눈에

| 층 | 서버 | 대시보드 | TUI | 먼저 실패하는 시험 |
|---|---|---|---|---|
| L1 알림을 한 곳에서 푼다 | 없음 | 이름 표와 `followReads`. ①~④ 와 Shell 대기 목록 다섯을 옮긴다 | 모르는 topic 에 기록하고 다시 읽기 | 연결 손실 한 번, replay gap 한 번 → 디스크·Pulse 요청 각 1 (지금 2~3) |
| L2 `gate` 를 읽기 모델별로 나눈다 | ATD, `observations` | 새 이름의 갈래 | 갈래 | 모드 변경 → 승인·대기열 알림 0 (지금 `gate`) |
| L3 Keeper 행 알림을 좁힌다 | `keeper_composite` → `keeper_row` | Pulse Keepers | 갈래 이름 | 물음 변경 → 행 알림 0 (지금 있음) |
| L4 디스크는 자기 필드로 읽는다 | GraphQL `hostDisk` | 디스크 읽기가 `host_disk` 를 따른다 | 없음 | `runtime_resolved` → 디스크 요청 0 (지금 1) |
| L5 Shell 은 바뀐 때만 알린다 | 계정 목록 알림 `provider_accounts`, `shell` 이름과 비교 | 계정 목록이 `provider_accounts` 를, Shell 읽기가 `shell` 을 따른다 | 갈래 | 계정 기록 → `provider_accounts` 1 (지금 0). 같은 Shell 두 번 → 알림 1 (지금 2) |
| L6 ① 의 빈자리를 서버가 알린다 | 램프 감시, 케이블 줄 감시, passage 날 파일 삭제 알림, Add-on 선언 변경 알림 | 흐름 탭이 카드마다 패치 목록을 묻지 않는다 | 없음 | 구성원 아닌 Keeper 가 패치베이 줄을 가져감 → `patchbay` 알림 1 (지금 0) |
| L7 문자열 길을 지운다 | 없음 | 별칭 표·문자열 집합·죽은 키 삭제, 나머지 파일 이전 | 옛 갈래 삭제 | 없음(삭제 층) |

순서를 이렇게 둔 이유다.

- L1 이 먼저다. 이름 표가 있어야 L2~L6 에서 이름을 바꿀 때 이름 시험이 표에서 빠진 이름을 짚는다(§4.2). 문자열로 듣는 곳은 시험이 짚지 못한다. 그래서 이름을 바꾸는 층은 그 이름을 문자열로 듣는 곳을 목록으로 적고 같은 PR 에서 `followReads` 로 옮긴다(§3.4, §3.5, §3.7). L1 없이 이름을 바꾸면 문자열 표를 또 고쳐야 한다. 그것이 대안 B 의 병이다(§6.1).
- L2·L3 은 어휘만 바꾼다. 다섯 읽기 중 ③④⑤ 의 어긋남이 여기서 끝난다.
- L4 는 L5 와 따로 선다. 디스크가 Shell 을 거치지 않으면 ② 의 어긋남이 끝난다.
- L5 는 Shell 을 읽는 다른 화면과 TUI 의 낭비를 줄인다. Shell 알림을 걷기 전에, 그 알림이 우연히 덮던 계정 목록에 제 알림을 준다(§3.7).
- L6 은 ① 을 끝낸다. ① 의 빈자리는 넷이다(§2.2). 흐름 탭의 넓은 다시 읽기가 램프와 대기열에서 빠진 줄을 우연히 메우고, Add-on 선언 변경은 일부 메운다. 서버가 이 셋을 알린 뒤에야 그 다시 읽기를 걷을 수 있다. 날 파일 삭제는 지금도 놓치는 것이라 따로 고친다. 레지스트리 원자값 위험(§4.6)이 여기 걸려 있어 L6 을 따로 둔다.
- L7 은 남은 문자열 길을 지운다. 파일이 많아 5파일씩 여러 PR 로 나눈다.
- 층마다 짧은 native stack 하나로 main 에 착지한다(`docs/constitution.xml:301-322`, `:361-365`). 층 하나가 서버·TUI·대시보드를 함께 고치면 한 PR 에 둔다. 이름을 바꾼 PR 이 그 이름의 모든 갈래를 같이 고친다.
- L3 은 ⑤ 때문에 따로 둔다. L2 만으로는 ⑤ 가 남는다. `keeper_composite` 가 승인·물음·대기열 변경에도 나가기 때문이다(`server_dashboard_observation_broadcast.ml:28-32`, `:58-60`).

### 3.3 L1 — 대시보드가 알림을 한 곳에서 푼다

서버는 바꾸지 않는다.

TUI: `dashboard_observation` 프레임의 모르는 topic 을 다른 디코드 오류와 가른다. 사건 기록을 남기고 지금 화면의 읽기를 다시 한다(§4.5). 지금은 건너뛰기만 한다(`lib/masc_tui/store/update_sse.ml:1671-1680`). L2 의 첫 hard cut 보다 먼저 착지해야 한다. 대시보드와 PR 을 나눈다.

대시보드:

1. 새 파일 `dashboard/src/core/observer-notice.ts` 에 읽기 이름과 이름 표를 둔다.

   ```ts
   // 알림을 받아 다시 읽는 서버 읽기. L1 이 옮긴 읽기만 이름이 있다.
   export type ServerRead =
     | 'patchbay' | 'host_disk' | 'tool_approvals' | 'keeper_asks'
     | 'gate_queue' | 'goals' | 'verification_requests'

   type ReadsByName = Readonly<Record<string, readonly ServerRead[]>>

   // 서버 이름마다 답이 바뀔 수 있는 읽기. 바뀌는 읽기가 없는 이름도 빈 행으로 둔다.
   export const TOPIC_READS: ReadsByName = {     // dashboard_observation_topic 34개
     gate: ['tool_approvals', 'gate_queue'],     // L2 가 나눈다
     runtime_resolved: ['host_disk'],            // Shell 을 다시 만들 때마다 온다. L4 가 바꾼다
     verification_requests: ['verification_requests', 'goals'],
     logs: [], /* … */
   }
   export const DATASET_READS: ReadsByName = {   // workspace_dataset_named 27개
     patchbay: ['patchbay'], goals: ['goals'], backlog: ['goals'],
     verification_requests: ['verification_requests', 'goals'],
     lane_addons: [], /* … */
   }
   const EVENT_READS: ReadsByName = {            // 아직 typed 이름이 없는 날 사건
     keeper_asks_changed: ['keeper_asks'],
   }

   export type NoticeReading =
     | { kind: 'reads'; reads: readonly ServerRead[] }
     | { kind: 'unknown_name'; name: string }    // 아는 꼴인데 표에 없는 이름

   export function readNotice(data: unknown): NoticeReading
   ```

   - 표의 키가 ATD 와 같은지는 시험이 본다(§4.2). 행의 값은 닫힌 합타입이라 `tsc` 가 본다.
   - 읽기마다 `switch` 를 두지 않고 표를 둔 이유와 단점은 §4.2 에 있다.
   - 모르는 이름은 기본값으로 바꾸지 않는다(`docs/constitution.xml:206-210`). `unknown_name` 은 사건 기록을 남기고 다시 읽는다(§4.5).
   - 다른 꼴의 프레임(Board, 표에 없는 날 사건)은 빈 `reads` 다. 내용을 그리는 화면(채팅, 미리보기)은 이 풀이를 거치지 않는다.
   - 물음 목록이 따를 typed 알림은 묶음 이름 `gate` 뿐이다. 그래서 날 사건 `keeper_asks_changed` 를 표에 둔다. L2 가 물음에 제 이름을 주면 이 행을 지운다(§3.4).
   - 지금의 문자열 길(`extractObserverTopics`, 별칭 표, resync listener)은 L7 까지 둔다. 옮기지 않은 읽기가 쓴다(§3.9).

2. 읽기가 쓰는 구독 함수 하나를 둔다.

   ```ts
   export type RereadCause = 'changed' | 'maybe_behind'

   export function followReads(
     reads: readonly ServerRead[],
     reread: (due: readonly ServerRead[], cause: RereadCause) => void,
   ): () => void
   ```

   `reread` 를 부르는 때는 둘이다.

   - 알림이 `reads` 중 어느 것을 이름 댈 때(`changed`). `due` 는 그 읽기들이다. 모르는 이름이면 `reads` 모두다.
   - 「읽는 쪽이 뒤처졌을 수 있다」 handshake 때(`maybe_behind`, `observer.ts:512-514`). 지금 reconnect listener 를 부르는 자리다. 전송 손실 뒤 다시 연결과 서버 replay gap 이 모두 여기로 온다(§2.5). 캐시 전체 무효도 지금처럼 여기서 한다(`:527-528`).

   `reread` 를 부르지 않는 때:

   - 전송 손실. 다음 연결의 handshake 가 읽는다. 지금은 손실 때 한 번, 다시 연결 때 한 번 읽는다(§2.5).
   - 서버 틈 프레임. 서버는 이 프레임을 연결의 첫 프레임으로만 보낸다(§2.5).
     - `replay_gap` 은 `resumed-after-gap` handshake 와 같은 replay 결과에서 나온다(`server_observer_scope.ml:33-39`). 그 handshake 가 이미 읽었다.
     - `unscoped_cursor` 의 handshake 는 대시보드가 받지 않고 다시 연결한다. 다음 handshake 가 읽는다.
     - 그래서 틈의 이유를 가르는 갈래가 없다. 연결마다 handshake 를 기억하지도 않는다.

   늦춤은 읽기마다 지금 값을 그대로 쓴다(§7). Shell 대기 목록은 350ms 안의 알림을 한 번으로 합친다. 패치베이와 디스크는 읽는 중에 온 요청을 끝난 뒤 한 번 더 읽는다.

   지금은 화면마다 프레임·다시 연결·틈 구독 셋을 손으로 달고, 틈의 이유를 문자열로 가른다(§2.5). 한 함수가 구독을 달면 읽는 때가 한 곳에서 정해진다.

3. 서버 틈 프레임은 흐름 표시를 바꾸지 않는다.

   - 프레임은 지금처럼 남은 resync listener 에 이유를 넘긴다. 이유를 비교하는 여섯 곳이 아직 쓴다(§2.5, §3.9).
   - `viewProvenance` 는 handshake 가 둔 `SYNCED` 에서 시작한다. 프레임은 묶여 다음 그림 때 풀린다(`observer.ts` 의 `dispatchFrameBurst`). 그 사이 끝난 읽기가 표시를 `LIVE SSE` 로 바꾼다.
   - 늦게 풀린 프레임이 그 표시를 `STREAM_GAP` 으로 덮으면 표시가 거기 멈춘다. 틈 listener 를 걷은 읽기는 다시 읽지 않아 표시를 되돌리지 않는다.
   - 전송 손실은 지금처럼 `STREAM_GAP` 을 놓는다(`markStreamGap`).

4. 읽기를 옮긴다. 각 읽기가 따르는 것(지금 서버 이름 기준):

   | 읽기 | 따르는 것 | 끊는 것 |
   |---|---|---|
   | ① 패치베이 | dataset `patchbay` | 틈 listener. 흐름 탭의 카드 연동은 L6 까지 둔다 |
   | ② 디스크 | `runtime_resolved` | 틈 listener. 따를 이름은 L4 에서 바뀐다 |
   | ③ 도구 승인 | `gate` | 날 사건 별칭(`observer.ts:115-122`) |
   | ④ Gate 대기열 | `gate` | 대기 목록·모드·대기열 날 사건 별칭(`observer.ts:115-117`) |
   | Shell 의 물음 | 날 사건 `keeper_asks_changed` | 없음 |
   | Shell 의 planning | dataset `goals`·`backlog`·`verification_requests`, topic `verification_requests` | 없음 |
   | Shell 의 검증 | dataset·topic `verification_requests` | 없음 |
   | ⑤ Pulse Keepers | 지금과 같다 | 틈 listener 만 |

   - 끊는 날 사건은 모두 같은 커밋의 typed 알림이 있다. 서버가 그 이름을 입력으로 풀고(`of_event`, `server_observation_input.mli:96`, 안쪽 `of_fields` `server_observation_input.ml:158-230`), `observations` 가 알림을 낸다(`server_dashboard_observation_broadcast.ml:9-77`). 예: 승인 모드가 바뀌면 `keeper_composite`(K)와 `gate`(W)가 나간다(`:28-31`).
     - #60408 이 이 기준 커밋 뒤에 더한 Gate 모드 별칭 둘(`gate_mode_changed`, `gate_external_mode_changed` → `gate`)도 같다. 서버는 이 둘을 `Gate Mode`·`Gate External_mode` 입력으로 풀고(`server_observation_input.ml:203-204`), 같은 커밋에 `gate` 를 낸다(`server_dashboard_observation_broadcast.ml:35`). 그래서 Shell 은 이 별칭 없이도 Gate 대기열을 다시 읽는다.
   - Shell 대기 목록은 다섯 원천을 모두 옮긴다. 문자열 표(`shell-state.ts:1779-1798`)와 다리의 다시 연결 listener(`:1881-1885`)를 지운다. 표에 있던 죽은 키 셋(§2.3 의 1)도 같이 사라진다.
     - 물음·planning·검증이 따르는 이름은 옛 표와 별칭이 고르던 것과 같다(`observer.ts:118`, `:131`, `:144`, `:146`). 읽는 때는 그대로이고, 문자열 길만 걷는다.
     - planning 이 따르는 dataset `goals` 는 서버가 내지 않는다(`Workspace_dataset_event.announce` 를 부르는 곳에 없다). 목표가 확인 대기로 들고 나는 쓰기는 `telemetry`(W) 로만 온다(`server_dashboard_observation_broadcast.ml:42`, 훅 `server_dashboard_http.ml:651-655`). `telemetry` 는 turn 마다 나가므로(`:18-20`) planning 은 이것을 따르지 않는다. 옛 표도 목표 쓰기에 planning 을 다시 읽지 않았다. 옛 표의 `goal_projection_changed` 키(`shell-state.ts:1796`)는 다리가 버리는 이름이라 한 번도 맞지 않았다(§2.3 의 2). L2 가 이 빈자리를 메운다(§3.4).
     - `maybe_behind` 에서는 지금처럼 다섯을 모두 읽는다. 구성원 workspace 를 볼 수 있는 세션에서만 읽는다.
   - ① 은 `lane_addons` 를 따르지 않는다. 관찰 커밋은 ① 을 바꾸지 못한다(§2.2). 선언 변경은 넷째 빈자리라 L6 이 다룬다(§3.8).
   - ⑤ 는 틈 listener 만 걷는다. 자원마다 판단을 나누는 일과, 그리지 않는 `candleBalanceMilli` 를 빼는 일은 L3 으로 미룬다. L3 이 `keeper_composite` 를 `keeper_row` 로 바꾸고 좁힌 뒤 ⑤ 를 그 이름에 붙인다(§3.5). 그 전까지 ⑤ 는 이 이름을 따르지 않는다. 지금 판단을 적으면 L3 이 다시 적는다.

확인:

- 먼저 실패하는 시험(기능 면: 화면이 보낸 요청). 하네스 S2 가 잰다(§5.3).
  - 전송 손실(`eof`) 한 번 뒤 다시 연결한다. 디스크와 Pulse Keepers 가 한 번씩 읽는다. 전에는 두 번이었다.
  - replay gap 한 번(`resumed-after-gap` handshake 와 `replay_gap` 프레임)을 넣는다. 디스크와 Pulse Keepers 가 한 번씩 읽는다. 전에는 세 번이었다.
    - handshake 가 캐시를 비우고 다시 연결 listener 를 부른다(`observer.ts:527-532`). 뒤따르는 틈 프레임이 resync listener 를 또 불렀다(`observer.ts:365-373`).
    - 디스크와 패치베이는 둘 다 들었다. 읽는 중에 온 두 번째 요청은 끝난 뒤 한 번 더 읽는다(`shell-state.ts:843-846`, `:869-870`, `patchbay-live.ts:98`, `:105-107`, `:131-132`).
    - Pulse 는 두 listener 가 모두 `refresh` 를 불렀다(`pulse/index.ts:338-344`). 읽는 중에 무효가 된 항목은 끝난 뒤 한 번 더 읽는다(`resource-cache.ts:335-342`).
  - Lanes 의 ① 은 줄지만 1 이 되지 않는다. 전송 손실 3→2, replay gap 5→3 이다. 흐름 탭의 카드 연동이 L6 까지 남는다(§5.5 T6).
  - 패치베이 화면 시험: 흐름이 끊길 때는 읽지 않고, 돌아오면 한 번 읽는다.
  - Shell 시험: 알림마다 그 이름이 고른 목록만 읽는다. 날 사건 `keeper_tool_approval_mode_changed` 하나만 넣으면 다섯 목록 요청이 0번이다. 전에는 별칭으로 승인·대기열을 읽었다(`observer.ts:117`).
  - 흐름 표시 시험: replay gap 의 handshake 뒤에 읽기가 끝나고, 그다음 틈 프레임이 풀린다. 표시는 `LIVE SSE` 다. 틈 프레임이 `STREAM_GAP` 을 놓던 줄에서는 실패한다.
  - TUI(OCaml, 보낸 요청·저장한 상태): 모르는 topic 의 `dashboard_observation` 프레임 하나에 사건 기록이 하나 남고 지금 화면의 읽기 요청이 나간다. 지금은 요청이 0번이다(`update_sse.ml:1671-1680`).
- 바뀌지 않아야 하는 것: replay gap 한 번 뒤 HITL 다섯 원천이 한 번씩 읽는다. 하네스의 승인·대기열 수는 그대로다.
- 이름 시험: 표의 키가 ATD 와 같다(§4.2). 모르는 topic·dataset 은 `unknown_name` 이다. 모르는 이름의 알림마다 Shell 이 다섯 목록을 읽고, 사건 기록은 이름마다 하나만 남는다(§4.5).
- L3 으로 미룬 시험: Pulse 를 띄우고 TTL 을 넘긴 뒤 Board 알림 하나를 넣으면 `PulseDataKeepersQuery` 요청이 0번이다. 지금은 1번이다(`pulse/index.ts:316-337`, `pulse-data.ts:1534-1538`).

### 3.4 L2 — `gate` 를 읽기 모델별로 나눈다

서버:

- `dashboard_observation_topic` 에서 `gate` 를 지우고 아래 이름을 넣는다(`sse_event.atd:7-42`).
- `observations` 의 갈래를 바꾼다(`server_dashboard_observation_broadcast.ml:28-38`, `:58-60`). 표의 (K) 는 Keeper scope, (W) 는 Workspace scope 다.

| 입력 | 지금 | 바뀐 뒤 | 그 이름을 따를 읽기 |
|---|---|---|---|
| `Keeper Tool_approval_waits` | `keeper_composite`(K), `gate`(W) | `tool_approval_waits`(K) | ③ `KeeperToolApprovalsQuery` |
| `Keeper Tool_approval_mode` | 같음 | `tool_approval_mode`(K) | 도구 승인 모드(`dashboard/src/workspaces/keepers/keepers-api.ts:1826`) |
| `Keeper Asks` | 같음 | `keeper_asks`(K) | `KeeperAsksOpenQuery`(`dashboard/src/api/keeper-asks-read.ts:30`) |
| `Keeper Event_queue`, `Waiting_inventory (Event_queue \| Chat_operation)` | 같음 | `keeper_queue`(K) | 서버의 REST composite 캐시(§3.5). 대시보드는 예약 쪽·이력(`schedules`)이 따른다. 예약 쪽은 Workspace 읽기라 그 Keeper 를 읽을 수 없는 사람은 이 알림을 받지 않는다. 예약된 깨움이 큐에서 움직이면 서버가 Workspace `scheduled_automation` 도 낸다(`server_keeper_event_queue_broadcast.ml:29-41`). 그 알림이 예약 증거를 바꾸는 큐 변경을 모두 덮는지 확인한 뒤 이 줄을 뺀다(L7) |
| `Keeper Waiting_inventory (Approval_count \| Approval_detail)` | 같음 | `gate_queue`(W) | ④ `DashboardGateQueueQuery` |
| `Gate Approvals` (`approval:*`) | `gate`, `gate_tool_events` | `gate_queue`, `gate_tool_events` | ④ |
| `Keeper_approval_audit` | `keeper_composite`(K), `gate`·`gate_tool_events`·`telemetry`(W) | `gate` 자리만 `gate_queue`. `Gate_allowed` 는 `gate_queue` 를 내지 않는다 | ④ |
| 외부 활동 Gate 라벨(직접 커밋, `external_activity_capture.ml:29`) | `gate` | `gate_queue` | ④ |
| `Gate Rules` | `gate`, `gate_tool_events` | `gate_policy`, `gate_tool_events` | Gate 화면(`dashboard-gate-read.ts:170`) |
| `Gate Mode`, `Gate External_mode` | `gate`, `gate_tool_events` | `gate_policy`, `gate_queue`, `gate_tool_events` | Gate 화면, ④ |
| `Gate Installation_asks` | `gate`, `gate_tool_events` | `installation_asks`, `gate_tool_events` | Add-on 설치 물음 화면 |
| `Connector` | `gate` | `gate_connector` | `dashboard/src/api/gate-connectors-read.ts:63` |
| `Store Pending_confirms` | `gate` | 없음 | 없음 |

- Gate 모드와 외부 모드는 `gate_queue` 도 낸다. 모드가 대기열 줄 가운데 사람을 기다리는 줄을 정한다(`lib/keeper/keeper_gate_person.ml:8-27`). ④ 가 읽는 `waitsForPerson` 이 그 값이다(`dashboard-gate-read.ts:155`). 운영자 알림도 모드 변경을 Gate 대기 변경으로 본다(`lib/server/server_operator_waiting.ml:198-203`). L2 PR 이 처음 표에 빠져 있던 이 길을 찾아 넣었다.
- `Store Pending_confirms` 는 알림을 내지 않는다. 이 저장소는 운영자 동작의 확인 토큰이다(`lib/operator/operator_pending_confirm.ml`). 확인 대기 목표는 Goal 저장소의 phase 다(`server_operator_waiting.ml:124-131`). 알림을 따르는 읽기 가운데 확인 토큰을 고르는 것은 없다. 처음 표는 이것을 `goal_confirmations` 로 적었지만, 그 이름은 만들지 않았다. 확인 대기 목표는 아래 dataset `goals` 를 따른다.
- `keeper_composite` 는 이 층에서 그대로 둔다. L3 이 정한다.
- 규칙과 두 모드를 `gate_policy` 하나로 묶을지는 §9-5 다. 표는 묶는 쪽으로 적었다.
- `keeper_queue` 는 만든다. composite 는 대기열 깊이를 담고, REST composite 캐시는 알림 이름으로 비운다(§3.5). 이름이 없으면 그 캐시가 대기열 변경 뒤 TTL 동안 낡는다.
- `Gate_allowed` 는 기다림 없이 허용한 호출의 기록이다. 대기열에 들어가지 않고, 결정 이력은 `Resolved` 만 싣는다. 도구 호출마다 쓰이므로 `gate_queue` 를 내면 호출마다 대기열을 다시 읽는다.
- `gate_queue` 는 Workspace 다. 대기열은 Keeper 를 가리지 않고 한 목록으로 읽는다(`dashboard-gate-read.ts:141-167`).
- Keeper scope 이름은 그 Keeper 를 볼 수 없는 사람에게 가지 않는다(§2.1 의 3). 지금 `gate`(W)는 Workspace 사건이라 Keeper 가시성 검사를 받지 않는다(`workspace_dataset_event.ml:293-298`).
- 같은 커밋이 `approval:*` 와 대기열 승인 종류를 함께 내면 둘 다 `gate_queue`(W) 가 된다. key 가 같아서 둘이 함께 대기 중이면 하나로 합쳐진다(`server_workspace_invalidation.ml:1-25`).
- 목표 저장소 쓰기 훅(`server_dashboard_http.ml:651-659`)이 dataset `goals` 를 알린다. 이 훅은 쓰기 잠금 안에서 돈다. 그래서 `goal_projection_changed` 처럼 관찰자 세션에만 보내고 바깥 구독자의 callback 은 부르지 않는다(`goal_projection_broadcast.mli:1-16`, `Workspace_dataset_event.announce_to_observer_sessions`). Shell 의 planning 은 이미 이 이름을 따른다(§3.3). TUI 도 이 이름에 planning 을 다시 읽는다(`lib/masc_tui/store/update_sse.ml:747`). `Store Goals` 의 `telemetry` 는 그대로 둔다.
- `components_of_topic`(`server_dashboard_snapshot_sources.ml:6-18`)에 새 이름을 `[]` 로 넣는다. 지금 `gate` 도 `[]` 다. Tools 를 다시 만드는 일은 입력 갈래(`:21-24`)가 정하므로 그대로다.

TUI:

- `Gate | Gate_tool_events` 갈래(`update_sse.ml:909`)를 새 이름으로 나눈다. 지금 이 갈래는 Gate 질의 하나를 다시 부른다(`reread_gate`, `update_sse.ml:536-540`).
- TUI 의 Gate 질의는 대기열, 규칙, 최근 결정, Gate 모드·외부 모드를 한 번에 읽는다(`lib/masc_tui/protocol/dashboard_gate_graphql/dashboard_gate_graphql_query.ml:8`). 그래서 `gate_queue`·`gate_policy` 는 그 질의를 다시 부른다.
- 나머지 새 이름은 그 질의에 없다. 이름마다 TUI 갈래가 하는 일:
  - `tool_approval_waits`·`tool_approval_mode`·`keeper_asks`·`keeper_queue`: 빈 갈래다. TUI 는 이 읽기를 이미 Keeper 날 사건으로 따른다. 도구 승인 대기(`update_sse.ml:1549-1553`), 승인 모드(`:1554-1563`), 물음(`:1564-1568`), 대기 목록(`:1323`), 사건 대기열(`:1580`)이다. 갈래를 채우면 두 번 읽는다.
  - `gate_connector`: Runtime 화면이면 커넥터를 다시 읽는다. 지금 TUI 의 날 사건 갈래 `Gate_connector_changed`(`update_sse.ml:1570-1579`)는 불리지 않는다. 다리가 그 Workspace 사건을 버린다(§2.3). TUI 도 같은 다리 흐름을 읽는다(`wire_observer.ml:6`). L2 가 이 빈자리를 함께 메운다.
  - `installation_asks`: TUI 는 Add-on 물음을 REST 로 읽는다(`Cmd.Get_lane_addon_asks`, `lib/masc_tui/store/cmd.ml:994`). Runtime 과 Pulse 화면이면 물음만 다시 읽는다.
  - `gate_tool_events`: Gate 입력마다, 그리고 Keeper 의 도구 호출마다 온다(`server_dashboard_observation_broadcast.ml:71-73`). Gate 질의에는 도구 사건이 없다. 그래서 Gate 질의를 부르지 않고, Runtime → Tools 의 Gate 사건 목록이 보일 때만 그 목록을 다시 읽는다. 전에는 도구 호출마다 모든 TUI 가 Gate 질의를 다시 읽었다.
- OCaml 의 빠짐없는 `match` 가 빠진 갈래를 컴파일에서 잡는다.

대시보드:

- `TOPIC_READS` 를 ATD 와 같게 고친다. 이름 시험이 빠진 이름과 남은 이름을 짚는다(§4.2).
- ③ 은 `tool_approval_waits` 만, ④ 는 `gate_queue` 만 따른다. 물음·모드·커넥터 읽기는 자기 이름을, 확인 대기 읽기는 dataset `goals` 를 따른다.
- Shell 의 물음 읽기는 `keeper_asks`(K)를 따른다. 날 사건 표(`EVENT_READS`)의 `keeper_asks_changed` 행을 지운다. 두 알림을 모두 따르면 물음이 바뀔 때 두 번 읽는다.
- `gate` 를 문자열로 듣는 곳은 이름 시험이 짚지 못한다. L2 뒤에는 서버가 `gate` 를 내지 않으므로 이곳들이 알림을 잃는다. 같은 PR 에서 `followReads` 로 옮긴다.

  | 듣는 곳 | 듣는 문자열 | L2 뒤 잃는 알림 | 따를 이름 |
  |---|---|---|---|
  | Runtime → Tools 커넥터 캐시(`dashboard/src/workspaces/runtime/tools-tab.ts:1086`, 구독 `:1146-1159`) | `connectors`, `gate`, `gate_connector_changed` | 커넥터 변경 전부. 지금 살아 있는 길은 `Connector → gate` 하나다(`server_dashboard_observation_broadcast.ml:36`) | `gate_connector` |
  | Inbox 의 Channel Gate 대기열(`dashboard/src/workspaces/work/inbox-tab.ts:590`) | `gate`, `approval:*` | 승인 감사와 외부 활동 Gate 라벨. 둘은 `gate` 로만 온다 | `gate_queue` |
  | 커넥터 결정 패널의 Gate(`dashboard/src/workspaces/keepers/connector-decision-read.ts:23`) | `gate`, `approval:*` | 위와 같다 | `gate_queue` |
  | 커넥터 결정 패널의 도구 승인과 결정 이력(`dashboard/src/workspaces/keepers/connector-decision-read.ts`) | `tool_approval`, 날 사건 둘 | 없다. `tool_approval` 은 `keeper_waiting_inventory_changed` 의 별칭이기도 해서 Keeper 대기열이 바뀔 때마다 헛되이 읽었다 | `tool_approval_waits` |
  | Inbox 의 도구 승인(`inbox-tab.ts:572`) | `approval`, `tool_approval`, 날 사건 둘 | 없다. `approval` 은 `gate` 별칭(`observer.ts:137`)에서도 나오지만 필요한 알림은 날 사건 별칭으로 온다 | `tool_approval_waits` |

  - 목록은 `a7c0ffdd42b` 에서 센 것이다. PR 은 `gate` 와 그 별칭 출력 `approval` 을 듣는 곳을 다시 센다.
  - L2 PR 에서 다시 셌다. `gate` 를 알림 문자열로 듣는 곳은 0곳, `connectors` 도 0곳이다. `approval` 은 Inbox 도구 승인 한 곳이 듣는다(`inbox-tab.ts:575`). 그래서 별칭 표의 `gate`·`gate_connector_changed` 줄과 다른 줄의 `gate` 출력을 지웠다. `approval` 출력은 남겼다.
  - Keeper 헤더의 승인 모드는 `tool_approval_modes` 를 따른다. 그 캐시 항목은 승인 대기 문자열 둘(`keeper_tool_approval_waits_changed`, `tool_approval`)을 더 듣지 않는다. 대기가 바뀌어도 모드는 그대로다.
  - `followReads` 는 화면이 열려 있을 때만 듣는다. 닫힌 화면의 캐시 항목은 `observer.ts:342` 가 프레임이 담은 이름으로 낡게 한다. 그 이름이 캐시 항목에 없으면, 화면을 TTL 안에 다시 열 때 옛 값이 나온다. 그 값은 다음 알림이 올 때까지 남는다.
  - 그래서 알림을 따르는 읽기는 캐시 항목을 그 읽기를 가리키는 알림 이름으로도 등록한다. 이름은 이름 표에서 뽑는다(`noticeNamesFor`, `dashboard/src/core/observer-notice.ts`). Inbox 의 목록 넷, Tools 커넥터, Add-on 물음, Keeper 채널 표시, Slack 봇 칸이 그렇다. L7 은 캐시가 읽기 이름으로 직접 등록하게 바꾸고 이 함수를 지운다(§3.9).
  - 승인 모드 복사본은 Keeper 의 날 사건 `keeper_tool_approval_mode_changed` 를 계속 듣는다. 이 사건은 Keeper 갈래로 나가 다리를 지난다(`keeper_tool_approval_broadcast.ml:4-8`). 그래서 닫힌 동안에도 낡음 표시를 받는다.
  - Keeper 채널 표시(`keeper-channel-bindings.ts`), Slack 봇 칸(`keeper-slack-bot-read.ts`), 설정의 커넥터 패널(`connectors-panel.ts`)은 날 사건 `gate_connector_changed` 를 들었다. 다리가 이 Workspace 사건을 버려서, 셋은 커넥터가 바뀌어도 다시 읽지 않았다. 셋 모두 `gate_connector` 를 따른다. 화면에서 커넥터를 쓴 뒤 스스로 낡게 하는 key 도 같은 이름이다.
  - Add-on 물음 카드(`dashboard/src/workspaces/runtime/addons-tab.ts`)는 `lane_addon_asks` 를 따른다. `installation_asks` 가 이 읽기를 가리킨다. 카드가 듣던 날 사건 `lane_addon_asks_changed` 는 Workspace 갈래라 다리가 버린다(`lib/lane_addon/lane_addon_ask_broadcast.ml:3-6`). 그래서 L2 전에는 새 물음이 TTL(15초)이나 다른 변경 뒤에야 보였다.
  - 자기 결정 뒤의 `invalidateTopic('gate')`(`inbox-tab.ts:1110-1201`)는 알림을 듣는 곳이 아니다. L2 뒤에는 `gate` 로 등록된 항목이 없어서 지운다. 바로 뒤의 `loadInbox('manual', ['channel_gate'])` 가 TTL 을 넘어 읽는다.
  - 별칭 `gate`(`observer.ts:137`)는 L2 뒤에 들어오는 이름이 없다. `gate_connector_changed`(`:161`)는 다리가 버려서 들어온 적이 없다. 둘 다 L2 에서 지운다.

확인:

- 먼저 실패하는 시험(OCaml, §5.2 의 공유 fixture): 입력 `Keeper Tool_approval_mode` 의 알림 목록에 `gate_queue`·`tool_approval_waits` 가 없다. 지금은 `gate` 가 있어 실패한다.
- 대시보드 시험: 알림 `tool_approval_mode`(K) 를 넣으면 승인·대기열 요청은 0번, 모드 요청은 1번이다.
- 대시보드 시험: 알림 `gate_connector` 를 넣으면 Tools 커넥터 요청이 1번이다. 승인 감사 입력의 알림을 넣으면 Channel Gate 대기열 요청이 1번이다.
- 먼저 실패하는 시험(OCaml): 목표를 확인 대기로 옮기면 dataset `goals` 알림이 하나 나간다. 지금은 0개다.

### 3.5 L3 — Keeper 행 알림을 좁힌다

§9-7 의 답대로 이 층을 이 RFC 에 둔다.

지금 `keeper_composite` 는 TUI 에서 「Keeper 행」으로 읽힌다. Keeper scope 면 그 행을, Workspace scope 면 목록 전체를 다시 읽는다(`update_sse.ml:850-855`). 대시보드에는 이 이름을 따르는 읽기가 없다(`rg`, 시험·생성 파일 제외). 그런데 서버는 행을 바꾸지 않는 입력에도 이 이름을 낸다(`server_dashboard_observation_broadcast.ml:28-32`, `:58-60`).

서버:

- 이름을 `keeper_row` 로 바꾼다(hard cut). 이름이 「Keeper 목록의 한 행」을 말한다.
- `keeper_row` 를 내는 입력: `Phase`, `Composite`, `Row`, `Turn`(K), `Every_keeper_row`(W). 지금 그대로다(`server_dashboard_observation_broadcast.ml:12-20`, `:34`).
- 내지 않게 바꾸는 입력: `Asks`, `Tool_approval_waits`, `Tool_approval_mode`, `Event_queue`, `Waiting_inventory`, `Keeper_approval_audit`. 이 입력은 L2 의 자기 이름만 낸다. 행은 이 입력이 바꾸는 것을 읽지 않는다(§2.2 ⑤).
- 날 사건 둘은 입력 갈래가 없다(`server_observation_input.ml:158-230`).
  - `keeper_turn_succeeded`(`lib/keeper/keeper_turn_broadcast.ml:2`, `:38`)
  - `keeper_turn_complete`(`lib/keeper/keeper_hooks_agent_core.ml:29`, `:65`)
  - turn 이 시작할 때와 끝날 때 Owner 가 `turn_in_flight` 를 바꾸고 `keeper_turn_changed` 를 낸다(`lib/keeper/keeper_owner.ml:658-665`, 시작 `:2151`, `:2257`, 끝 `:3592`). 이 사건은 `Turn` 입력이 되어 `keeper_row` 를 낸다(`server_observation_input.ml:182`). 그래서 날 사건 둘을 `Turn` 으로 푸는 갈래는 더하지 않는다.
  - 순서도 맞다. ⑤ 가 고르는 turn 칸은 turn 끝의 알림보다 먼저 쓰인다. 박자 turn 은 칸을 적은 뒤 `keeper_row_changed` 를 낸다(`lib/keeper/keeper_heartbeat_loop_cycle.ml:139-148`). Direct lane 은 turn 안에서 칸을 적는다(`lib/keeper/keeper_unified_turn_success.ml:692-697`). Owner 는 그 뒤에 turn 끝을 알린다(`lib/keeper/keeper_owner.ml:3708`, 알림 `:670-677`). 그래서 대시보드는 이 날 사건 둘을 따르지 않는다.
- provider standing: 행은 standing 을 읽지 않는다. ⑤ 는 dataset `provider_standing` 을 따르지 않는다.
  - 행의 경로 휴식은 rest 감시가 덮는다. 감시는 보여 줄 쉼이 바뀐 Keeper 마다 `keeper_row_changed` 를 낸다(`server_provider_rest_broadcast.ml:181`). standing 문서가 바뀐 때는 dataset 을 따로 낸다(`:188-190`).
  - blocker 요약의 보류 시각은 마지막 영수증의 walk 근거에 적힌 값이다(`lib/keeper/keeper_status_bridge_blocker.ml:123-130`, 글 `lib/runtime/runtime_candidate_standing.ml:110-115`). 영수증을 쓰면 행 알림이 나간다(`lib/keeper/keeper_execution_receipt.ml:568-569`).
- candle: 원장 쓰기도 건드린 Keeper 의 `keeper_row_changed` 를 낸다(`lib/server/server_candle_broadcast.ml:5-8`). Keepers 작업 공간의 질의가 행에서 잔액을 고른다(`dashboard/src/workspaces/keepers/keepers-api.ts:464`, `:498`, `:532`). ⑤ 는 잔액을 그리지 않으므로 질의에서 뺀다. 그래도 원장 쓰기 뒤 ⑤ 의 요청은 남고 304 로 끝난다(§7).
- REST composite 캐시: 서버는 알림을 낼 때 `keeper_composite` 이면 그 Keeper(또는 전체)의 composite 캐시를 비운다(`server_dashboard_observation_broadcast.ml:100-111`). composite 는 대기열 깊이를 담는다(`lib/keeper/keeper_composite_observer.ml:211-218`). 그래서 이 비우기는 `keeper_row` 와 `keeper_queue`(K) 둘에서 한다. `keeper_row` 하나로 줄이면 대기열 변경 뒤 캐시가 TTL(5초, `lib/server/server_dashboard_http_keeper_api.ml:14`) 동안 낡는다.

TUI: `Keeper_composite` 갈래(`update_sse.ml:850-855`)의 이름만 바꾼다. 동작은 같다.

대시보드: ⑤ 는 `keeper_row`(모든 scope)만 따른다. 대시보드에는 `keeper_composite` 를 문자열로 듣는 곳도 별칭도 없다(`rg`). 옮길 청취자가 없다.

- Pulse 는 ⑤ 를 묶음에서 떼어 `followReads(['pulse_keepers'])` 로 읽는다. 450 ms 안에 온 알림은 한 번에 읽고, 프레임을 놓쳤을 수 있으면 한 번 읽는다.
- 다른 원천의 알림과 다시 연결은 ⑤ 를 뺀 나머지만 읽는다. 탭을 열 때와 새로 고침 버튼은 전부 읽는다.
- 캐시는 ⑤ 를 알림 이름으로 적어 둔다. 닫혀 있던 Pulse 도 다시 열 때 그사이 온 알림 뒤의 행을 읽는다.
- ⑤ 를 읽다 실패하면, 다음 Pulse 알림 때 다른 원천과 함께 다시 읽는다. L3 전에는 아무 알림 뒤의 읽기가 실패를 풀었다. 이 길이 없으면 조용한 작업 공간에서 실패한 행이 다음 행 알림까지 남는다.

L3 뒤에 알림 없이 낡는 것은 넷이다. L3 전에는 TTL 이 지난 ⑤ 를 아무 Pulse 알림 뒤에 다시 읽었고, 그때 이것도 맞춰졌다. 이제는 다음 행 알림까지 남는다.

- `next_action` 의 120초 바뀜(§2.2 ⑤). Pulse 는 `keeper_failure` 항목의 오류 상세에서만 보여 준다.
- Shell 점수표가 없을 때의 KPI 대체값. 24시간이 지난 칸을 다음 행 알림까지 더한다.
- 원격 lane 의 standing. probe 와 명령 전달이 standing 을 바꾸고(`lib/keeper/keeper_sandbox_remote.ml:936-947`, `:970-976`, `:1013-1015`), 행의 blocker 요약이 그 값을 읽는다(`lib/keeper/keeper_tool_surface_ops.ml:549`, `lib/keeper/keeper_status_bridge.ml:125-140`). 바꾸는 쪽은 알리지 않는다. turn 안이면 turn 끝의 행 알림이 덮는다. turn 밖의 probe(예: GitHub 로그인 lane 의 사전 확인, `lib/keeper/keeper_github_login_lane.ml:170`)는 덮이지 않는다.
- 선언만 있는 Keeper. ⑤ 는 선언만 있는 행도 읽는다(`KeeperRosterDeclared`). 선언을 쓰면 dataset `patchbay` 만 나간다(`lib/workspace_dataset_event.ml:345-346`). ⑤ 가 이 dataset 을 따르지 않는 까닭은 patchbay 효과(`lib/patchbay_runtime.ml:431-432`)와 그룹 검사 실행(`lib/server/server_bootstrap_maintenance.ml:495-496`)도 같은 dataset 을 내기 때문이다. 대본 s1 의 `cable_line_in` 에서 행은 바뀌지 않는다. 따르면 L3 이 지운 304 가 돌아온다.

확인:

- OCaml 대본 시험: 각 단계의 알림이 입력에서 다시 계산한 알림과 같다. 물음·승인·대기열·Gate 입력만 있는 열한 단계에는 행 알림이 없다(`test/test_observer_notice_script.ml`).
- OCaml 시험: 입력 `Keeper Event_queue` 의 알림이 나가기 전에 그 Keeper 의 composite 캐시가 비었다.
- 대시보드 하네스: S0 에서 ⑤ 요청이 0번이다. S1·S2 에서 ⑤ 는 행을 바꾸는 여섯 단계에서만 읽는다. 놓친 갱신은 0, 끊김마다 한 번이다.
- TUI 시험: 물음·승인·대기열 알림 뒤 요청이 0번이다(L2 의 `test_gate_notices_read_by_name`). TUI 검사는 보낸 요청만 본다(`docs/constitution.xml:343`).

### 3.6 L4 — 디스크는 자기 필드로 읽는다

서버:

- GraphQL 루트 필드 `hostDisk: DashboardShellDiskObservation` 을 더한다. 권한은 `dashboardShell` 과 같은 `CanReadState` 다(`lib/graphql_api.ml:157`).
- 값은 읽을 때마다 새로 잰다(`Keeper_disk_pressure.measured_json`). 경로는 관찰자와 같은 `Workspace.masc_dir` 다(`host_disk_observer.ml:15`). 푸는 함수는 `decode_disk_observation`(`graphql_dashboard_shell.ml:329`)이다.
  - probe 캐시는 거치지 않는다. 캐시는 probe 전에 시각을 적고, 끝난 뒤 칸을 조건 없이 덮는다(`keeper_disk_pressure.ml:224-236`). 두 probe 가 겹치면 먼저 시작해 늦게 끝난 쪽이 관찰자가 알린 값을 덮는다. 그러면 알림을 따른 읽기가 TTL 동안 알린 값보다 낡은 값을 읽는다.
  - 읽을 때마다 재면 알림 뒤에 잰 값을 읽는다. 읽기 한 번에 statvfs 한 번이다.
  - 위 막대는 처음 붙을 때, 세션이 바뀔 때, 알림이 오거나 다시 연결될 때 읽는다. 탭이 보이거나 숨을 때와 실패한 전송을 다시 보낼 때도 읽는다. 시계로 묻지는 않는다.
  - Shell 이 없을 때의 대체 경로에 있던 probe(`graphql_dashboard_shell.ml:935-938`)는 지운다.
- Infra 카드와 TUI 도 `host_disk` 를 따라 sandbox fleet 을 다시 읽는다(`sandboxes-tab.ts:306`, `lib/masc_tui/store/update_sse.ml:881`). fleet 답에 붙는 디스크(`server_dashboard_http_infra_sandboxes.ml:887-895`)도 같은 까닭으로 읽을 때마다 잰다.
  - probe 캐시는 시계에 맞춰 읽는 두 곳만 쓴다. `/health`(`server_routes_http_runtime.ml:596`)와 관찰자(`host_disk_observer.ml:30`)다. 늦게 끝난 probe 가 덮어 쓴 값도 TTL 이 지나면 새로 잰 값으로 바뀐다.
- Shell 의 `disk_observation` 칸을 지운다.
  - 이 칸은 Shell·light·Tools 가 함께 쓰는 fleet 필드에서 나온다(`lib/server/server_routes_http_runtime_health_fleet.ml:615-630`, 묶는 곳 `:747-788`).
  - 읽는 곳은 GraphQL `dashboardShell.diskObservation` 하나다(`graphql_dashboard_shell.ml:594-605`, 필드 `:1439-1442`). 그것을 고르는 질의는 ② 하나다(`shell-state.ts:599`). TUI 는 고르지 않는다(`lib/masc_tui` 0건).
  - 저장 공간 정리 RFC(`RFC-storage-cleanup-steps-come-from-one-list-and-leave-a-result.md` §2.5)는 TUI 가 이 칸을 읽는다고 적었다. 그 읽기(`ts_storage`)는 지금 코드에 없다(`rg` 0건). 그 RFC 는 `hostDisk` 를 읽게 고친다.
  - 그래서 `dashboardShell.diskObservation` 필드와, 읽는 곳 없는 대시보드 타입 칸(`dashboard/src/types/dashboard-execution.ts:98`)도 함께 지운다(`docs/constitution.xml:422-429`).
  - 남겨 두면 바이트 값이 probe TTL 마다 바뀌어(`keeper_disk_pressure.ml:240-251`) L5 의 비교가 「다르다」고 답한다.
  - REST 런타임 경로의 `disk_observation`(`lib/server/server_routes_http_runtime.ml:594-598`, `:689`)은 따로 된 생산자다. Shell 을 거치지 않는다. 그대로 둔다.
- `host_disk` 입력은 Shell 을 다시 만들지 않는다. `components_of_topic` 에서 `Host_disk` 를 `[Shell]` 에서 뺀다(`lib/server/server_dashboard_snapshot_sources.ml:8`).
  - Shell 에 디스크가 없으니 다시 만들 까닭이 없다.
  - 다시 만들면 `runtime_resolved` 만 한 번 더 나간다. TUI 는 그 이름에 런타임 문서를 다시 읽는다(`update_sse.ml:810`).
- `schema.graphql` 을 고친다. 바이트 일치 시험이 있다(`test/test_graphql_api.ml:108-112`).
- 인터페이스 주석을 고친다. `host_disk_observer.mli:9-12` 는 「Shell 이 다시 만들어져 `runtime_resolved` 로 알리고, 읽는 쪽은 그것을 따른다」고 적는다. L4 뒤에는 읽는 쪽이 `host_disk` 를 바로 따른다. TUI 는 이미 `host_disk` 로 샌드박스 목록을 다시 읽는다(`update_sse.ml:161-168`).

대시보드:

- 디스크 질의(`shell-state.ts:596-625`)를 `hostDisk` 로 바꾼다. 그리는 칸만 고른다. 판정(`status`, `healthStatus`), ENOSPC 횟수(`exhaustionTotal`), probe 오류(`filesystem.error`), 사용률(`filesystem.capacityPercent`)이다(`shell-state.ts:531-589`). 바이트 칸은 고르지 않는다(§2.2 ②).
- 다시 읽는 때: 알림 `host_disk`, 「뒤처졌을 수 있다」 handshake, 탭이 다시 보일 때다(`shell-state.ts:850`, `:869-871`). `runtime_resolved` 로는 읽지 않는다.
- 지금 `host_disk` 를 따르면 Shell 을 다시 만들기 전의 낡은 값을 읽는다. 값이 게시된 Shell 에서 오기 때문이다. `hostDisk` 는 그 함정이 없다. 관찰자는 잰 값이 다를 때 알리고(`host_disk_observer.ml:4-5`), `hostDisk` 는 알림 뒤에 다시 잰다.
- 틀린 주석(`shell-state.ts:772-780`)을 지운다.

확인:

- 먼저 실패하는 시험: Shell 을 띄우고 알림 `runtime_resolved` 를 넣으면 디스크 요청이 0번, `host_disk` 를 넣으면 1번이다. 지금은 반대라 실패한다(`shell-state.ts:866-868`).
- OCaml 시험: Shell·light·Tools 투영에 `disk_observation` 이 없다(`test/test_server_runtime_bootstrap.ml`).
- OCaml 시험: `hostDisk` 는 관찰자가 재는 디렉터리를 읽고, `CanReadState` 가 없는 호출을 거절한다(`test/test_graphql_dashboard_shell.ml`).
- 대시보드 하네스: 디스크 요청은 화면마다 S0 1 → 0, S1 8 → 1, S2 10 → 3 이다. Lanes 와 Pulse 가 같다.
  - 빠진 요청은 모두 Shell 을 다시 만들 때마다 나가 304 로 끝나던 읽기다.
  - 남은 요청은 디스크가 바뀐 단계 하나와 끊김마다 한 번이다. 놓친 갱신은 0 이다.

### 3.7 L5 — Shell 은 바뀐 때만 `shell` 로 알린다

서버 1 — 계정 목록 알림. 이 층의 Shell PR 보다 먼저 착지한다. 지금은 Shell 재빌드의 `runtime_resolved` 가 이 목록을 우연히 다시 읽게 한다. 그 알림을 걷기 전에 제 알림이 있어야 빈 사이가 없다.

- 답을 바꾸는 것: `providerAccounts` 는 부른 사람의 목록이다(`lib/graphql_api.ml:17889-17919`, `lib/provider_accounts_view.ml:193-199`).
  - 인증 상태에서 그 사람의 계정·막힘·Runtime 을 고른다(`provider_accounts_view.ml:130-185`).
  - 키 계정이면 키 파일의 상태를 더한다(`:142-147`). 런타임 설정에서 모델을 읽는다(`:178`, `:198`).
- 지금 알리는 것: 계정을 등록·교체·삭제하는 코드는 아무것도 알리지 않는다.
  - `lib/server/server_key_account_registration.ml`, `server_key_account_replacement.ml`, `server_key_account_purge.ml`, `lib/auth/authz_zone.ml` 에 announce·broadcast·`Dashboard_observation_commit` 이 0건이다.
  - 삭제는 서버 시작 때 뒤에서 이어지기도 한다(`server_key_account_purge.ml:190-215`).
  - L5 뒤에는 provider 사용 보고 같은 런타임 입력이 있을 때만 이 목록을 다시 읽는다(`lib/server/server_provider_usage_history.ml:22-30`). provider 호출이 없는 작업 공간에서는 뒤에서 끝난 삭제가 화면에 늦게 나온다.
- 답을 바꾸는 쓰기는 셋이다. 셋 다 알림에 닿아야 한다.
  1. 인증 상태. 영역(zone)이 기록을 붙이고 상태를 게시한다(`lib/auth/authz_zone.mli:35-39`, `:56-60`). `Authz_zone.commit` 을 부르는 곳은 여러 곳이지만 게시는 그 모듈 안에서만 한다. 등록·교체·삭제를 따로 고치지 않는다.
  2. 키 파일. 등록은 기록을 먼저 쓰고 파일을 나중에 만든다(`lib/server/server_key_account_registration.mli:13-21`). 기록의 알림만 있으면 화면이 파일보다 먼저 읽고 낡는다. 파일을 만들고 바꾸고 지우는 함수는 `Runtime_key_account_files` 한 모듈에 있다(`lib/runtime/runtime_key_account_files.mli:49-89`, `:125-147`, `:232-271`).
  3. 런타임 설정. `Store Runtime_config`·`Dataset Runtime_config` 가 이미 `runtime_resolved` 를 낸다(`server_dashboard_observation_broadcast.ml:39`, `:68`). 이것은 그대로 따른다.
     - 대시보드 계정 목록은 그 별칭 `config` 를 듣는다.
     - TUI 는 runtime config 알림(`Runtime_config_changed`)에 이 목록을 다시 읽는다(`update_sse.ml` 의 `reread_runtime_config`). `runtime_resolved` 는 사용량 보고마다 오므로 이 목록을 읽지 않는다.
  - 서버 시작 때 이어지는 삭제도 1·2 의 길로 쓴다. 끝난 기록은 영역에 붙이고(`lib/auth/authz_purge.ml:36`), 파일은 같은 모듈로 지운다(`server_key_account_purge.ml:71`).
    - 이 삭제는 엔진과 다른 fiber 에서 돈다(`lib/server/server_accounts.ml:684`). 그래서 관찰 방송을 설치하기 전에 쓸 수 있고, 그 알림은 듣는 곳이 없다.
    - 목록 읽기(`/graphql`, `Ready_read_signed_in`)와 관찰 스트림(`with_engine_after_auth`)은 엔진 상태가 있어야 답한다. 엔진 상태는 방송을 설치한 뒤에 생긴다(`server_runtime_bootstrap.ml:497`, `:2272-2274`). 그래서 그 쓰기보다 먼저 목록을 읽은 화면은 그 프로세스에 없다.
    - 앞 프로세스에 붙어 있던 화면은 다시 붙으며 목록을 다시 읽는다. 대시보드는 reconnect 에, TUI 는 서버 instance 가 바뀐 cold resync 에 읽는다.
- 1·2 는 아래 라이브러리가 구독을 열고 서버가 구독한다. `lib/auth`·`lib/runtime` 은 알림 모듈을 부르지 않는다.
  - 같은 꼴이 있다. `Tool_metrics.subscribe_written`, `Goal_event_observation.subscribe` 다(`server_dashboard_snapshot_sources.ml:190-196`).
  - 구독자는 쓰는 쪽을 막지 않고 신호만 남긴다(`lib/server/proactive_refresh.mli:113-114` 와 같은 약속).
- 1 의 구독 값은 닫힌 합 `Recorded of Authz_record.Kind.t | Held` 다(종류 `lib/auth/authz_record.mli:47`).
  - 영역은 게시한 상태를 세 자리에서 바꾼다(`lib/auth/authz_zone.ml`). 세 자리 모두 구독에 알린다.
  - `:446` 은 앞서 포기한 의도의 막힘을 이번 기록보다 먼저 게시한다(`hold_revocations`, `:410-415`). 상태에 없던 막힘이 생길 때만 `Held` 를 낸다. 붙이지 못한 시도의 막힘은 `:474` 에서 이미 게시됐다. 그 시도를 재시도가 포기해도 상태는 그대로다.
  - `:474` 는 기록을 붙이지 못하면 이번 감소의 막힘을 게시한다. 기록은 없다. 그때 `Held` 를 낸다.
  - `:482` 는 기록이 붙은 상태를 게시한다. 그때 `Recorded` 와 그 기록의 종류를 낸다.
  - 기록의 종류만 받는 구독은 앞의 두 자리를 보지 못한다. 드문 실패 길이지만, 그때 계정 목록이 다음 알림까지 낡는다.
- 서버는 구독 값을 와일드카드 없이 가른다.
  - `Held` 에는 늘 알린다. 막힌 Runtime 은 사용 중에서 빠지고, 막힘이 목록에 나온다(`lib/provider_accounts_view.ml:149-159`).
  - `Recorded` 는 이 목록이 읽는 것을 바꾸는 종류에만 알린다. 계정(`Provider_account`)·삭제(`Purge`)·Runtime·사람(`Principal`)이다. 사람을 지우면 목록이 읽는 membership 이 빠진다. 로그인 세션처럼 바꿀 수 없는 종류에는 알리지 않는다.
  - 막힘 취소(`Revocation_cancel`)에는 알리지 않는다. 취소는 주인이 있는 대상, 곧 초대·등록·사람의 막힘만 지운다(`Authz_state.owner_behind`, 없으면 `Cancel_owner_unknown`). 목록은 자격 증명(`Credential`)의 막힘만 읽는다(`Authz_state.account_removal`, `key_replacement_given_up`, `Authz_provider_account.availability`).
  - 권한 회수(`Permission_revocation`)에는 알리지 않는다. 이 기록은 grant 만 받는다(`lib/auth/authz_state.ml:1163-1221`). 목록은 Runtime 을 주인으로 읽고 grant 는 읽지 않는다(`lib/auth/authz_runtime.ml:41-43`).
  - 가르는 함수는 `Provider_accounts_view.changes_the_list` 다. 관찰 방송이 `Provider_accounts_view.subscribe_changed` 로 듣는다.
- ATD 에 `provider_accounts` 를 더한다. 비교 기준은 두지 않는다. 쓰기 하나가 알림 하나다.
- scope 는 §9-9 다. 이 읽기는 사람마다 다른데, 알림 scope 에는 사람이 없다(`lib/sse_event/sse_event.atd:49-54`).

서버 2 — Shell:

- ATD 에 `shell`(W)을 더한다.
- Shell 일꾼은 게시한 뒤 비교하고 알린다(`server_dashboard_snapshot_sources.ml:225-236`).
  - 비교 대상은 두 Shell(full·light)에서 `Query.dashboardShell` 이 답하는 값이다(`Graphql_dashboard_shell.answers`). 질의와 같은 디코더로 읽고, 빌드 시각(`generatedAt`)은 비운다.
  - JSON 을 그대로 견주지 않는다. Shell JSON 에는 질의가 답하지 않는 칸이 있고, 그중 일부는 다시 만들 때마다 바뀐다.
    - `generated_at`(`lib/server/server_dashboard_http_core.ml:544`)과 projection 진단(`:565-580`)이다.
    - 런타임의 열린 파일 수 `fd_observation`·`fd_accountant` 다(`lib/server/server_routes_http_runtime_health_fleet.ml`). 빌드 사이에 파일을 열고 닫으면 바뀐다.
    - 대시보드와 TUI 는 Shell 을 이 질의로만 읽는다. REST Shell 은 부트스트랩 목록에만 있다(아래 「대시보드」).
  - 마지막으로 알린 답을 일꾼 메모리에 둔다. 같으면 알리지 않는다. 실행 표면의 `Unchanged` 와 같은 꼴이다(`lib/server/server_dashboard_http_execution_surfaces.ml:93-97`).
  - 구현: 기준은 `Last_announced`(`lib/last_announced.mli`)다. L6 의 두 감시도 이것을 쓴다. 답의 같음은 스냅숏 타입에서 `ppx_deriving.eq` 로 만든다.
  - 이 기준은 workspace scope 마다 둔다. scope 를 다시 설치하면 빈 채로 시작한다(`Server_observation_refresh.install_scoped`, 쓰는 꼴 `server_dashboard_observation_broadcast.ml:87-88`).
  - 게시는 지금처럼 늘 한다. REST·GraphQL 이 읽는 캐시는 그대로 갱신된다(`lib/server/server_bootstrap_maintenance.ml:424-431`, `server_dashboard_http_execution_surfaces.ml:358-370`).
- Shell 일꾼은 `runtime_resolved` 를 더 내지 않는다(`server_dashboard_snapshot_sources.ml:236`). `runtime_resolved` 는 런타임 입력이 바뀔 때만 남는다(`server_dashboard_observation_broadcast.ml:39`, `:68-70`).
- 런타임 문서의 살아 있는 두 칸은 마지막으로 읽은 때의 값이다. 제공자 동시 요청 슬롯 수와 마지막 성공 시각이다.
  - quotas RFC 가 이 둘을 standing 비교에서 일부러 뺐다. 바뀌어도 알리지 않는다(`docs/rfc/RFC-quotas-says-who-works-what-is-usable-and-when-limits-free.md:84`, `:281`).
  - 지금까지는 Shell 재빌드의 `runtime_resolved` 가 이 두 칸도 자주 새로 읽었다. L5 뒤에는 런타임 입력, Keeper 목록 변경, Lanes 의 probe(캐시 15초가 지난 뒤, `RUNTIME_RESOLVED_TTL_MS`), 다시 연결, Lanes 의 「슬롯 새로 고침」 단추에서 읽는다.
  - 이 두 칸에 따로 읽기와 알림을 두지 않는다. 슬롯 표시는 quotas RFC 가 지울 계획이다(B3b).
- Keeper 목록이 바뀌면 `runtime_resolved`(W)도 낸다(`Every_keeper_row`, `server_dashboard_observation_broadcast.ml:34`).
  - 런타임 문서는 Keeper 이름마다 lane 을 적는다(`lib/runtime_resolved_view.ml:149-161`). 지금은 Shell 재빌드의 `runtime_resolved` 가 이 변경을 우연히 덮는다.
  - 이 입력은 Keeper 의 meta 가 생기거나 없어질 때 온다. #60646 부터 meta 를 바꾸는 세 길이 모두 `keeper_roster_changed` 를 낸다.
    - Owner 가 meta 를 만들거나 지우는 commit(`Keeper_owner.apply_transition`).
    - 읽을 수 없는 meta 를 실행 중에 옆으로 옮길 때(`Keeper_runtime.park_unreadable_meta_before_rematerialization`)와 부팅 때 옮길 때(`Keeper_store_boot_reconcile.move_aside`).
    - runtime 없이 `/up` 으로 만든 Keeper 는 runtime.toml 을 바꾸지 않는다. 그래서 Owner 알림만 온다.
  - runtime 목록이 바뀔 때(`lib/server/server_runtime_assignment_broadcast.ml`)와 Candle 반감기를 바꿀 때(`lib/server/server_candle_broadcast.ml:6`)도 온다. 모두 드물다.
  - 처음 안은 대시보드가 `keeper_row`(W)를 따르는 것이었다. 이름 표는 scope 를 가리지 않는다. `keeper_row` 행에 런타임 문서를 적으면 Keeper 마다 오는 행 알림에도 그 문서를 읽는다.
  - 날 사건 `keeper_roster_changed` 도 쓸 수 없다. Workspace 사건이라 다리가 버린다(`lib/server/server_account_dashboard_bridge.ml:144-163`). 그래서 서버가 읽기 모델의 이름을 준다.
  - 서버 안에서는 이 이름이 Tools 일꾼도 깨운다(`server_dashboard_snapshot_sources.ml:7`). Tools 일꾼은 견주지 않고 알린다(`:242-245`). 그래서 Keeper 목록이 바뀔 때마다 `tools` 알림이 하나 붙는다.
- 알림을 내는 새 함수는 `Workspace_dataset_event.try_announce_dashboard_observation` 이다(아래 「알림 실패」).
- 알림 실패: 지금 `announce_with_fields` 는 예외를 기록하고 센 뒤 `unit` 을 돌려준다(`lib/workspace_dataset_event.ml:300-324`). 처리기 `| exception exn ->`(`:313`)는 `Eio.Cancel.Cancelled` 도 받는다.
  - 비교 기준은 알림이 나간 값이어야 한다. 그래서 L5·L6 은 결과를 돌려주는 새 함수를 쓴다. 새 함수는 `Cancelled` 를 세거나 기록하지 않고 다시 던진다. L5 의 Shell 일꾼과 L6 의 두 감시만 부른다.
  - 지금 이 함수들을 부르는 36곳(`lib`·`bin`)은 바꾸지 않는다. 쓰기를 커밋한 뒤 알리는 자리는 취소를 다시 던지지 않고 보고하는 쪽을 일부러 골랐다(`lib/keeper/keeper_turn_broadcast.ml:4-8`).
  - 값이 바뀌면 게시하기 전에 기준을 비운다. 알리지 못한 값도 게시된 순간부터 다른 길(다시 연결, 손으로 새로 고침)로 읽힐 수 있다. 알림이 나가면 그 값을 기준으로 둔다.
  - 그래서 게시나 알림이 실패하거나 예외로 끝나면, 다음 게시는 값이 무엇이든 알린다. 예전 값으로 돌아가도 알린다(`docs/constitution.xml:222-225`). 게시와 알림은 `Last_announced.offer` 한 곳에서 이 순서로 돈다.
- 이것이 증상 억제가 아닌 이유:
  - 알림의 뜻은 「바뀌었다」다. 바뀌지 않은 Shell 을 알리는 지금이 거짓이다.
  - Shell 은 여러 입력을 모은 것이다. 입력 하나가 답을 바꿨는지는 다시 만든 뒤에야 안다. 비교는 알림을 사실대로 만든다.
  - 다시 만드는 횟수는 줄이지 않는다. 그것은 이 RFC 밖이다.

대시보드:

- Shell 을 읽는 곳은 `shell` 을 따른다. `dashboardShell` 읽기, `dashboard/src/api/dashboard-shell-paths.ts:9`, Pulse 의 Shell 자원(`pulse-data.ts:1488`)이다.
  - 경로 읽기는 일꾼 세션의 작업 공간 경로다(`work/types.ts`). 그 캐시를 `shell` 아래에도 둔다.
  - REST `/api/v1/dashboard/shell` 을 부르는 화면은 없다. 부트스트랩 목록에만 있다(`dashboard/src/api/core.ts:511`).
  - Queue 오버레이의 Shell 수(`dashboard/src/shell/queue-context-overlay.ts`)는 오버레이를 열 때 읽는다. 캐시는 알림 이름이 아니라 `workspace_dataset_changed` 프레임으로 비운다. 그래서 이 이름 바꿈과 상관없다.
- 별칭 표는 Keeper·Task·Goal 사건 열 가지에서 `shell` 을 만들었다(`observer.ts:107-147`). Shell 이 바뀌었으리라는 어림이다.
  - 서버가 `shell` 을 내면 이 어림은 같은 이름과 부딪힌다. `shell` 아래 둔 캐시를 turn 마다 낡게 하고, Pulse 는 Shell 을 그대로 자주 읽는다.
  - 그래서 이 출력을 지운다. 이 출력을 듣던 곳은 Pulse 의 Shell 자원 하나였다(`rg "'shell'"`).
- `runtime_resolved` 를 문자열로 듣는 곳은 이름 시험이 짚지 못한다. 같은 PR 에서 `followReads` 로 옮기고, 그 읽기가 무엇을 읽는지 하나씩 가른다.
  - 바로 듣는 곳: `shell-state.ts:867`, `dashboard/src/workspaces/keepers/keeper-memory-scene.ts:311`, `pulse-data.ts:1488`, `dashboard/src/workspaces/runtime/efficiency-tab.ts:1000`, `dashboard/src/workspaces/runtime/lanes-tab.ts:565`, `:715`, `dashboard/src/workspaces/runtime/quotas-tab.ts:577`.
  - 묶음 `RUNTIME_RESOLVED_TOPICS`(`dashboard/src/workspaces/runtime/types.ts:331-337`)를 쓰는 곳: `dashboard/src/workspaces/keepers/keeper-runtime-resolved.ts:30`, `:49`, `dashboard/src/workspaces/runtime/runtime-target-select.ts:71`, `quotas-tab.ts:500`, `pulse-data.ts:1491`.
  - Shell PR 에서 가른 결과:
    - 런타임 문서를 읽는 곳은 `followReads` 로 옮긴다. Keeper 의 Runtime 고르는 칸, Runtime select, Quotas, Lanes 의 failover, Pulse 다. 묶음은 `RUNTIME_RESOLVED_READS` 와 그 알림 이름 `RUNTIME_RESOLVED_NOTICES` 로 바꾼다.
    - Quotas·Lanes 는 `runtime`·`config` 도 들었다. 둘 다 서버가 보내는 이름이 아니다(ATD 0건). `runtime` 은 `runtime_resolved`·`runtime_probe` 의 별칭 출력이고, `config` 는 `runtime_resolved` 의 별칭 출력이다. 그래서 같이 걷는다. Lanes 는 probe 를 읽으므로 `runtime_probe` 는 그대로 듣는다. Quotas 는 probe 를 읽지 않는다.
    - 이름 표의 `runtime_probe` 행은 비워 둔다. 서버는 probe 에 `runtime_probe` 만 낸다(`server_dashboard_observation_broadcast.ml:67`). 런타임 문서는 probe 를 읽지 않는다(`lib/runtime_resolved_view.ml` 에 probe 0건).
    - 기억 장면(`keeper-memory-scene.ts:311`)과 Efficiency(`efficiency-tab.ts:1000`)는 런타임 문서도 Shell 도 읽지 않는다. 기억 장면은 사람의 runtime.toml 과 로그인 상태로 그림 생성기를 고른다(`lib/server/server_dashboard_http_keeper_memory_scenes.ml:86-104`). Efficiency 는 metric·비용·cache 를 읽는다.
    - 이 둘은 Shell 재빌드의 `runtime_resolved` 만 잃는다. 런타임 입력과 Keeper 목록의 것은 그대로 받는다. 아래 별칭 `config` 넷과 같이 L7 이 옮긴다.
    - `shell-state.ts:867` 은 L4 에서 이미 빠졌다.
  - 별칭 출력 `config`(`observer.ts:151`)만 듣는 곳: `dashboard/src/workspaces/account/provider-accounts-read.ts:34`, `dashboard/src/workspaces/provider-credentials/integrations-read.ts:157`, `dashboard/src/workspaces/runtime/setup-inventory-read.ts:233`, `dashboard/src/workspaces/settings/host-providers-panel.ts:48`, `dashboard/src/workspaces/settings/index.ts:261`, `dashboard/src/workspaces/work/types.ts:194`. 별칭 출력 `runtime` 을 듣는 곳은 위 두 목록 밖에 없다(`git grep`, main `a7c0ffdd42b`).
  - 이 여섯은 L5 뒤에도 런타임 입력의 `runtime_resolved` 는 받는다. 잃는 것은 Shell 재빌드로 오던 읽기다. 그중 `work/types.ts:194` 는 Shell 을 읽는다(일꾼 세션은 `dashboardShell(light: true)`, `:116`). 그래서 `shell` 을 따른다. 나머지 다섯은 Shell 을 읽지 않는다(그 파일들에 `dashboardShell`·`dashboard-shell` 0건).
  - 다섯 중 넷은 L5 뒤에도 런타임 입력이 덮는다.
    - `integrations-read.ts:157` 은 runtime.toml 을 읽는다(`lib/graphql_api.ml:17852-17866`). 그 변경은 `Store Runtime_config` → `runtime_resolved` 다.
    - `setup-inventory-read.ts:233` 은 runtime.toml 과 로그인 파일을 읽는다(`lib/graphql_api.ml:18509-18540`). 로그인 파일이 바뀌면 `Account_emails`(`lib/server/server_setup_account_login.ml:286`) → `runtime_resolved`(`server_dashboard_observation_broadcast.ml:69-70`)다.
    - `host-providers-panel.ts:48` 은 runtime.toml 의 revision 을, `settings/index.ts:261` 은 설정 schema 를 읽는다.
  - 계정 목록(`provider-accounts-read.ts:202`)은 덮이지 않는다. 서버 1 의 `provider_accounts` 를 따른다.
    - 개인 Keepers 의 Runtime 고르는 칸도 같은 목록을 읽는다(`personal-keepers-workspace.ts`). 지금까지는 처음 열 때만 읽었다. 서버 1 PR 에서 같은 묶음 `PROVIDER_ACCOUNTS_TOPICS` 를 듣게 했다.
    - 이 두 읽기도 위 목록과 같은 PR, 곧 Shell PR 에서 `followReads` 로 옮긴다. 이 읽기의 이름을 표의 `provider_accounts` 와 `runtime_resolved` 행에 적는다. `PROVIDER_ACCOUNTS_TOPICS` 와 `provider-accounts-read.ts:166` 의 캐시 등록을 함께 바꾼다.
    - 이 이름을 문자열로 듣는 나머지 둘(`integrations-read.ts:157`, `quotas-tab.ts:584`)은 지금 추출 길로 이 이름을 받는다(`observer.ts:305-307`). L7 이 옮긴다.
  - 예: `runtimeResolved` 는 런타임 스냅숏, Keeper 디렉터리, lane runtime id 를 매번 새로 읽는다(`lib/graphql_api.ml:17833-17851`, `lib/runtime_resolved_view.ml:149-161`). 게시된 Shell 을 읽지 않는다.
  - Keeper 이름 목록이 바뀌는 일은 지금 Shell 재빌드의 `runtime_resolved` 가 우연히 덮는다. L5 뒤에는 서버 2 의 `runtime_resolved` 로 온다. Keeper 목록 변경은 `keeper_roster_changed` → `Every_keeper_row` 입력(`server_observation_input.ml:181`) → `keeper_row`(W)·`runtime_resolved`(W)다(`server_dashboard_observation_broadcast.ml:34`).
- 각본의 Shell 일꾼 프레임(`via: shell`)을 바꾼다(§5.2 의 2번 칸).
  - S0 `shell_same_body` 는 답이 같다. Shell 프레임이 없다.
  - S1 의 일곱 단계는 `shell` 을 낸다. Phase 멈춤·재개는 실행 중 Keeper 수를, turn 은 24시간 turn 수를 바꾼다(`counts.keepers`, `scorecard_24h.turns_24h`, `lib/server/server_dashboard_http_core.ml:525`, `:552`). `shell_changed_body` 는 이름대로 답이 바뀐다.
  - 하네스가 세는 다섯 읽기는 `shell`·`runtime_resolved` 를 따르지 않는다. 기대 수는 바뀌지 않는다.

TUI:

- `Provider_accounts` 갈래를 더한다. 계정 화면이면 계정 목록을 다시 읽는다(`Cmd.Get_auth_provider_accounts`, `lib/masc_tui/app/cmd_executor.ml:1697-1701`).
  - 목록을 그리는 화면은 계정 overlay 와 개인 세션의 Keepers 둘이다. 다른 화면에서는 낡음으로 두고, 그 화면을 열 때 읽는다.
  - 목록을 읽는 조건(자기 제공자 관리 권한, 서버가 거절한 적 없음)은 `View_fetches.provider_accounts_fetch` 한 곳에 둔다. 알림 두 갈래(`Provider_accounts`, runtime config)가 이것을 같이 쓴다.
- `Shell` 갈래를 더하고 Shell 을 다시 읽는다(`Cmd.Get_dashboard_shell`, 지금 `Health` 갈래가 같은 요청을 보낸다 `update_sse.ml:808`).
- `Runtime_resolved` 갈래는 그대로다. 이 갈래는 Shell 이 아니라 런타임 해석을 다시 읽는다(`update_sse.ml:810`, `:182-192`). L5 뒤에는 Shell 재빌드로는 불리지 않고 런타임 입력과 Keeper 목록 변경으로만 불린다(서버 2).

확인:

- 먼저 실패하는 시험(OCaml, 기능 면): 키 계정을 등록하면 기록 뒤와 키 파일 뒤에 `provider_accounts` 가 나간다. 지금은 0번이다. 서버 1 의 PR 이 이 시험으로 시작한다.
- OCaml 시험: 로그인 세션 기록에는 `provider_accounts` 가 나가지 않는다.
- OCaml 시험: 감소 기록을 붙이지 못하면 구독이 `Held` 를 한 번 받는다. 기록은 없다. 실패는 있는 준비로 만든다(`fail_append`, `test/test_authz_zone.ml:1216-1221`).
- 대시보드 시험: 계정 목록을 띄우고 `provider_accounts` 를 넣으면 요청이 1번, `shell` 을 넣으면 0번이다.
- 먼저 실패하는 시험(OCaml, 기능 면): 같은 입력으로 Shell 을 두 번 다시 만들면 알림이 한 번 나간다. 지금은 두 번 나간다(`server_dashboard_snapshot_sources.ml:233-236`).
- OCaml 시험: 질의가 답하지 않는 칸(빌드 시각, projection 진단, 열린 파일 수)만 바뀐 Shell 은 알리지 않는다. `counts` 가 바뀐 Shell 은 알린다.
- 실패 시험: 첫 알림이 실패하면 다음 게시가 다시 알린다. 실패 뒤 예전 값으로 돌아가도 알린다. 게시가 예외로 끝난 뒤에도 알린다.
- OCaml 시험: Keeper 목록 변경은 `runtime_resolved`(W)를 낸다.
- 효과는 Shell 의 답이 유휴 상태에서 얼마나 자주 바뀌는지에 달렸다.
  - 답에는 시각 칸이 있다. 24시간 창 점수(`lib/server/server_dashboard_http_core.ml:502-534`)와 `counts.tasks_done_24h`(`:551`)다. 이 칸이 움직이면 비교는 「다르다」고 답한다. 사실이므로 알린다. 효과는 그만큼 줄어든다.
  - 디스크 바이트는 L4 가 지운다(§3.6).
  - PR 은 같은 입력으로 Shell 을 두 번 만들어 답이 같은지 OCaml 시험으로 본다. JSON 에서 빌드마다 바뀌는 칸은 위 「비교 대상」에 적었다. 시각 칸을 때맞춘 알림이나 화면 셈으로 옮길지는 이 RFC 밖이다(§7).

### 3.8 L6 — ① 의 빈자리 넷을 서버가 알린다

① 의 빈자리는 넷이다(§2.2). 앞의 둘(램프, 대기열에서 빠진 줄)은 지금 흐름 탭의 넓은 다시 읽기가 우연히 메운다. 서버 1·2 가 둘을 알린 뒤에야 그 다시 읽기를 걷을 수 있다. 셋째(날 파일 삭제)는 지금도 놓친다. 서버 3 은 걷기의 조건이 아니라 지금의 손실을 고친다. 넷째(Add-on 선언 변경)는 흐름 탭이 일부만 메우고 패치베이 화면은 놓친다. 서버 4 가 알린다. 스택은 서버 넷 → 대시보드 순이다.

서버 1 — 램프 감시(lamp watcher):

- Shell 일꾼처럼 입력을 구독한다(`server_dashboard_snapshot_sources.ml:200-202` 의 꼴).
- 입력마다 「램프를 바꿀 수 있나」를 빠짐없는 `match` 로 정한다. 와일드카드를 쓰지 않는다.
- 바꿀 수 있는 입력: `Phase`, `Row`, `Composite`, `Turn`(그 Keeper), `Every_keeper_row`(모두), `Event_queue`·`Waiting_inventory Event_queue`(그 Keeper)다. turn 의 시작과 끝은 `Composite` 만 낸다(`keeper_registry_setup.ml` `mark_turn_started`, `keeper_registry.ml` `mark_turn_finished`). 램프는 phase, turn 관찰·전환, 사건 대기열을 읽기 때문이다(`lib/patchbay_runtime.ml:97-137`, 대기열 `:77-88`).
- 그 Keeper 가 그룹 구성원이면 `keeper_status` 를 다시 계산한다. 구성원 목록은 라우팅이 쓰는 것을 그대로 읽는다(`patchbay_runtime.ml:387-388`).
- 마지막으로 알린 램프와 다르면 dataset `patchbay` 를 알린다. 라우팅이 쓰는 길과 같다(`patchbay_runtime.ml:431`).
- 케이블의 불도 같이 견준다. ① 은 케이블이 넣은 줄을 가져간 turn 이 도는 동안 그 케이블을 켠다(`PatchbayCableWaiting.turns`).
  - 불은 Keeper 가 turn 에 들어간 때와 나온 때 바뀐다. 케이블 끝의 Keeper 가 그룹 구성원이 아니면 이때 바뀌는 램프가 없다. 케이블 줄 감시(서버 2)는 줄이 빠질 때만 알린다. 그래서 램프만 견주면 turn 의 시작을 놓친다.
  - 견주는 값은 도는 turn 이 가져간 줄의 event id 와 turn 이 시작한 시각이다(`Patchbay_keeper_delivery.cable_turns`). registry 가 이미 들고 있는 turn 관찰의 `wake` 에서 읽는다. 새로 저장하는 값은 없다.
  - 도는 중에 끼어든 사건은 `wake` 에 없다. 그 사건을 넣은 케이블은 켜지지 않는다.

서버 2 — 케이블 줄 감시:

- 감시를 깨우는 입력은 대기열 커밋이 내는 둘, `Event_queue`·`Waiting_inventory Event_queue`(그 Keeper)뿐이다. 이 고름도 와일드카드 없는 `match` 다(§4.1).
  - 대기열 커밋은 줄이 들고 날 때마다 waiting inventory 를 알린다(`keeper_registry_event_queue.ml:10-24`).
  - 라우팅 알림(입력 `Dataset Patchbay`, `server_observation_input.ml:77-88`), 날 파일 삭제(서버 3), 감시 자신의 알림은 감시를 깨우지 않는다.
- 감시 값(아래)에 줄을 더하는 쓰기는 대기열 커밋과 passage 줄 둘이다. passage 줄은 입력을 내지 않지만 감시가 놓치지 않는다.
  - 라우팅은 줄을 대기열에 먼저 커밋하고(`patchbay_runtime.ml:891-892`), 그다음 passage 줄을 적는다(`:907-910` → `record_passage` `:1026-1041`).
  - 라우팅은 모든 효과의 passage 줄을 적은 뒤에 dataset `patchbay` 를 알린다. 효과가 예외로 끝나도 알린다(`:1265-1282`, `:1623-1630`, `:431-432`). 스케줄러 길도 줄을 먼저 적고 알린다(`:1911-1925`).
  - ① 은 passage 기록과 대기열을 한 질의에서 읽는다(`graphql_patchbay.ml:945-1000`). 그래서 passage 줄을 적기 전에 대기열에서 빠진 줄은 라우팅 알림 뒤의 ① 답에 이미 없다. passage 줄을 적은 뒤의 첫 계산이 이 줄을 새로 빠진 줄로 보고 한 번 더 알린다. ① 이 같은 답을 한 번 더 읽을 뿐이다.
  - passage 줄을 적은 뒤에 빠진 줄은 대기열 커밋이 입력을 낸다. 모음은 날 파일 삭제 말고는 줄지 않는다. 그래서 그 뒤 어느 계산이든 새 줄을 본다.
- 감시 값은 Keeper 마다 「빠진 케이블 줄」의 모음이다.
  - 케이블 줄은 `Delivered` passage 줄이 이름을 댄 줄이다. 줄은 (Keeper, event id)로 가린다. 저장소의 줄 색인과 GraphQL 이 쓰는 열쇠와 같다(`patchbay_passage.mli:164-166`, `graphql_patchbay.ml:994-998`).
  - 시각은 읽을 날 파일을 고르는 데만 쓴다. `waiting` 과 같다(`lib/patchbay_passage_store.ml:266-270`, `:284-288`).
  - 같은 사건이 같은 Keeper 에 다시 와도 새 `Delivered` 줄은 생기지 않는다. 대기열에 있거나 끝난 줄은 다시 만들지 않는다(`keeper_registry_event_queue.mli:339-344`). 라우팅은 그때 `Already_held` 줄을 적는다(`patchbay_runtime.ml:923-930`, `:786`).
  - 빠진 줄은 그 Keeper 의 대기열에 더는 없는 케이블 줄이다. 대기열은 GraphQL 과 같은 함수로 읽는다(`graphql_patchbay.ml:945-1000`).
  - 케이블 줄을 받은 Keeper(`Patchbay_passage.row_keepers`, `lib/patchbay/patchbay_passage.mli:159-160`)만 본다. 구성원인지는 묻지 않는다. `keeper:<name>` 케이블의 대상도 본다.
    - 구현은 이 Keeper 들을 줄 색인의 열쇠에서 읽는다(`Patchbay_passage.fold_delivered_rows`). 둘 다 Keeper 가 받은 `Delivered` 줄에서 오므로 `row_keepers` 와 같은 모음이고, 기록을 두 번 읽지 않는다.
- 이 값은 기록 전체의 `Delivered` 줄을 읽어야 나온다.
  - 지금 저장소가 프로세스에 두는 것은 두 칸이다(`patchbay_passage_store.ml:77-81`). `lines` 는 모든 날의 케이블별 줄 수와 시각이다. 줄 하나하나는 두지 않는다. `rows` 는 대기 줄이 들어온 날의 줄 색인뿐이다.
  - 그래서 기록 전체의 줄 색인(`delivered_rows`, `patchbay_passage.mli:168-180`)을 쌓는 읽기를 저장소에 더한다. 색인은 `kept` 의 셋째 칸에 둔다.
  - `rows` 를 같이 쓰지 않는다. `waiting` 은 부를 때마다 `rows` 를 요청한 날로 바꾼다(`patchbay_passage_store.ml:258-278`). 같이 쓰면 ① 을 읽을 때마다 다른 날이 버려진다. 그러면 감시는 그 뒤 계산마다 모든 날 파일을 처음부터 다시 읽는다.
  - 셋째 칸은 `Days.refresh` 와 줄을 푸는 함수(`patchbay_passage_store.ml:72-75`)를 그대로 쓴다. `lines` 의 꼴과 ① 의 줄 수 읽기는 바뀌지 않는다. 대신 늘어난 바이트를 `lines` 와 따로 한 번 더 읽는다.
  - `delivered_rows` 는 추상 타입이라 줄을 꺼낼 수 없다. 색인을 접는 함수를 `patchbay_passage.mli` 에 더한다.
- 계산마다 빠진 줄 모음과 대기열을 못 읽은 Keeper 모음을 만든다. 기준에 없던 줄이 있거나 못 읽은 Keeper 모음이 기준과 다르면 dataset `patchbay`(W)를 알린다. 어느 입력이 계산을 불렀는지는 가르지 않는다.
  - 못 읽은 Keeper 도 알리는 까닭: ① 은 그 Keeper 를 `unreadQueues` 로 이름 대고 그 케이블의 대기 줄 수를 그리지 않는다(`graphql_patchbay.ml` 의 `lines_unread_queues`). 다시 읽히면 대기 줄 수를 다시 그린다.
  - 알림이 나가면 지금 모음을 기준으로 둔다. 새 줄이 없을 때도 지금 모음을 기준으로 둔다.
  - 지운 날 파일의 줄은 다음 계산이 기준에서 뺀다. 그 전까지 기준에 남은 줄은 「기준에 없던 줄이 있는가」의 답을 바꾸지 않는다.
  - 대기열을 못 읽은 Keeper(`queues_unread`)의 줄은 빠진 줄로도 남은 줄로도 세지 않는다. 모르는 대기열을 빈 대기열로 보지 않는다(`docs/constitution.xml:206-210`). 그 Keeper 는 못 읽게 될 때와 다시 읽힐 때 모음이 바뀌어 한 번씩 알린다. 그래서 그 Keeper 의 옛 기준을 붙들지 않는다.
  - 계산을 깨우는 입력은 대기열 커밋뿐이다. 커밋 없이 읽기 가능 여부가 바뀌면(registry 를 떠난 Keeper 의 durable 대기열을 못 읽음) 다음 대기열 커밋 때 알린다.
  - passage 기록을 못 읽으면(`Error`) 그 계산에서 어느 기준도 바꾸지 않고 알리지 않는다. 다시 읽히는 계산이 그사이 빠진 줄을 알린다.
    - 구현은 이 계산을 실패로 끝낸다. 일꾼이 backoff 로 다시 계산한다(`Proactive_refresh.start_on_change`). 그래서 입력이 더 오지 않아도 다시 읽힌다.
- 그래서 줄이 들어올 때는 라우팅만 알린다. 새 줄은 아직 대기열에 있어 모음이 그대로다. 케이블 줄이 아닌 줄이 들고 나도 모음은 그대로다.
- 패널 fork 가 바로 가져간 줄은 대기열에 들지 않는다(`patchbay_runtime.ml:884-901`). 이 길은 직접 받은 webhook 이 `Wake_now`·`Wake_steer` 이고 사건이 하나일 때뿐이다(`:882-889`). 그 passage 줄도 `Delivered` 라, 감시는 다음 계산에서 이 줄을 빠진 줄로 보고 한 번 알린다. ① 이 같은 답을 한 번 더 읽을 뿐 놓치는 갱신은 없다. 대기열에 들었다 빠진 줄과 이 줄은 계산하는 때의 상태로 가를 수 없다.
- Keeper scope 이름 `keeper_queue` 로는 ① 을 부르지 않는다. ① 은 Workspace 읽기다. Keeper scope 알림은 그 Keeper 를 읽을 수 있는 사람에게만 간다(§2.1).

① 이 그리는 값(케이블마다 줄 수와 가장 오래된 시각)을 견주지 않는 이유:

- 감시는 Shell 일꾼의 꼴이라, 입력은 신호만 남기고 계산은 나중에 돈다.
  - 신호 칸이 하나라 여러 입력이 한 번의 계산으로 합쳐진다(`server_observation_refresh.ml:139-146`).
  - 입력이 부른 계산 사이에는 간격이 있다(`proactive_refresh.mli:37-44`). Shell 일꾼은 1초다(`server_dashboard_snapshot_sources.ml:211-215`).
  - 계산은 입력이 온 때가 아니라 계산하는 때의 상태를 읽는다.
- 그래서 둘째 줄부터 이런 순서가 생긴다.
  1. 그 Keeper 의 기준은 0줄이다. 케이블이 줄을 넣고 passage 줄을 적는다.
  2. 라우팅이 알린다. ① 이 1 을 그린다.
  3. turn 이 줄을 가져간다.
  4. 감시가 그제야 한 번 계산한다. 그린 값은 0 이고 기준도 0 이라 알리지 않는다. ① 은 1 에 남는다.
  - 라우팅 알림(`Dataset Patchbay`)을 입력으로 받아 기준만 고치고 알리지 않는 규칙도 같다. 그 계산이 3 뒤에 돌면 0 을 기준으로 삼고 끝난다.
- 빠진 줄 모음은 4 에서 줄 하나가 는다. 그래서 알린다. passage 줄과 대기열에서 빠짐을 둘 다 지난 첫 계산이 그 줄을 처음 본다. 계산이 언제 돌든 같다.
- 개수 대신 모음을 견주는 이유도 있다. 날 파일을 지우면 passage 줄이 줄어 빠진 줄 수도 준다(§2.2). 지운 수와 새로 빠진 수가 한 계산에서 같으면 개수가 그대로라 놓친다. 「기준에 없던 줄이 있는가」만 물으면 지우기는 답을 바꾸지 않는다.
- 비용:
  - 셋째 칸의 줄 색인은 새 메모리다. 크기는 기간 안 `Delivered` 줄 수에 비례한다. 모음도 기간 안 케이블 줄마다 Keeper 와 event id 를 둔다.
  - 기간은 `maintenance.jsonl_retention_days` 다(기본 30, `config/runtime.toml:292`). 설정 표는 1 이상을 적는다(`lib/config/keeper_runtime_setting_registry.ml:1238`). 지우는 함수는 0 이하를 「지우지 않음」으로 읽는다(`lib/dated_jsonl/dated_jsonl.ml:2820-2826`). 그때는 색인과 모음에 한계가 없다.
  - 기간 말고 다른 한계는 없다. passage 저장소는 바이트 한도 없이 연다(`patchbay_passage_store.ml:12`).
  - 새 읽기는 날 파일을 처음에 한 번 읽고, 그 뒤에는 는 바이트만 읽는다(`lib/dated_jsonl_kept_days/dated_jsonl_kept_days.mli:40-43`).
  - 서버를 다시 띄운 뒤 첫 계산은 모든 날 파일을 처음부터 읽는다. 이 읽기가 서버 시작을 막지 않게 한다.
    - 구현: 계산은 pool 일(`Pool_work.cpu`)로 돈다. 일꾼 fiber 는 daemon 이라 서버 시작을 기다리게 하지 않는다. HTTP 읽기는 read pool 로 가서 이 일 뒤에 서지 않는다(`lib/core/pool_lane.mli`).
    - Shell 첫 게시는 기다리지 않는다. 24시간 비용 읽기는 같은 일꾼 안의 promise 로 기다린다(`server_dashboard_snapshot_sources.ml:216-224`). 감시는 다른 일꾼이라, 기다리려면 두 일꾼 사이에 새 신호가 든다. read pool 이 없고 domain 이 하나인 pool 에서는 Shell 첫 시도가 이 읽기 뒤에 설 수 있다.
    - timeout 은 24시간 비용 읽기처럼 120초다. timeout 이 끊은 계산은 pool 일까지 취소되고(`lib/core/executor_pool_submission.ml`) 저장소는 다 읽은 값만 남긴다. 짧으면 다음 시도도 처음부터 읽는다.

서버 3 — passage 날 파일 삭제:

- 이 층은 잃을 것을 막는 층이 아니라 지금의 손실을 고치는 층이다(§2.2). 지금은 지운 뒤 `telemetry` 만 나가고, 흐름 탭은 그 이름을 듣지 않는다.
- 날 파일을 지운 뒤 부르는 자리(`server_runtime_startup_maintenance.ml:50-62`)를 저장소 종류(`Dated_jsonl.Store.of_location`, `lib/dated_jsonl/dated_jsonl_store.mli:96-97`)로 빠짐없이 가른다. 지금은 Keeper 저장소인지만 묻고 나머지는 `None -> ()` 로 넘긴다.
- passage 저장소(`Root Patchbay_passages`)면 dataset `patchbay` 를 알린다. 이 자리는 날 파일을 지운 저장소마다 한 번, 잠금을 푼 뒤에 불린다(`lib/dated_jsonl/dated_jsonl.mli:667-673`).
- 비교 기준은 두지 않는다. 지우기는 가장 오래된 날부터 지우므로 ① 의 `passageRecord.oldestAt` 이 바뀐다.

서버 4 — Add-on 선언 변경:

- 선언 맞추기(`reconcile_configuration`, `lib/lane_addon/lane_addon_runtime.ml:6077`)가 바뀐 package 를 찾으면 dataset `patchbay` 를 알린다.
- 바뀐 package 는 맞추기가 이미 센다(`configuration_event_packages`, `:6065-6076`). 선언의 id·경로·revision·켜짐이 앞 읽기와 다르면 바뀐 것이다. 새 비교 기준은 두지 않는다.
- 읽지 못한 파일은 package 를 대지 않아 그 셈에 들지 않는다. 패치베이는 그 파일을 거절된 Add-on(`refusedAddons`)으로 보인다(`graphql_patchbay.ml` 의 `refused_addons`). 그래서 읽기의 문제 목록(`snapshot.issues`)이나 완전성이 앞 읽기와 달라도 알린다(`configuration_load_changed`). 이것도 맞추기가 이미 저장한 앞 읽기와 견준다.
- 맞추기는 유지보수 박자마다 돌고(`:6582-6592`), 끝날 때마다 `Configuration_changed` 를 낸다(`:6535`). 바뀐 package 도, 바뀐 문제 목록도 없으면 `patchbay` 는 내지 않는다.
- 서버로 선언을 저장하면 맞추기를 깨운다(`configuration_nudge`). 파일을 손으로 고친 변경은 다음 박자에 같은 길로 잡힌다.

서버 1·2 의 두 감시에 같은 규칙:

- 기준 규칙은 L5 와 같다. 값이 바뀌면 게시하기 전에 기준을 비우고, 알림이 나간 뒤에 그 값을 기준으로 둔다(`Last_announced.offer`). 기준은 workspace scope 마다 두고, scope 를 다시 설치하면 빈 채로 시작한다.
- 레지스트리 원자값 위험은 §4.6 이 다룬다.

대시보드(스택 맨 위, 서버 넷이 main 에 들어간 뒤):

- 흐름 탭은 Keeper 카드를 새로 읽을 때 패치 목록을 묻지 않는다(`workflows-tab.ts:481-484`). ① 은 dataset `patchbay` 와 「뒤처졌을 수 있다」 handshake 에서만 읽는다.
- 램프와 Keeper 카드를 묶어 둔 설명(`workflows-tab.ts:470-472`, `:486-492`)을 지운다.

확인:

- 케이블 줄 감시의 시험은 계산 함수를 정한 때에 직접 부른다. 일꾼이 언제 도는지에 기대지 않는다.
- 먼저 실패하는 시험(OCaml, 기능 면): 구성원이 아닌 Keeper 의 turn 이 대기열에서 케이블 줄을 가져가면 `patchbay` 가 한 번 나간다. 지금은 0번이다(`keeper_registry_event_queue.ml:10-24`).
- OCaml 시험(둘째 줄): 기준이 있는 Keeper 에 둘째 줄을 넣는다. 감시 계산을 passage 줄 앞에 돌린다. turn 이 줄을 가져가면 `patchbay` 가 한 번 나간다.
- OCaml 시험(늦은 계산): 기준이 있는 Keeper 에 줄이 들어오고, passage 줄이 적히고, 라우팅이 알리고, turn 이 줄을 가져간다. 그 뒤에 감시가 처음 계산한다. `patchbay` 가 한 번 나간다. ① 이 그리는 값을 견주는 감시로는 0번이다.
- OCaml 시험(넣는 단계): 줄이 들어올 때 감시는 알리지 않는다. 감시 계산을 passage 줄 앞에 돌려도 뒤에 돌려도 같다.
- OCaml 시험(쓰기 순서): 줄을 대기열에 넣고, passage 줄을 적기 전에 뺀다. passage 줄을 적은 뒤 ① 의 질의를 돌리면 그 케이블의 대기 줄 수는 0 이다. 라우팅 알림 뒤의 읽기가 이미 맞다는 뜻이다. 감시의 알림 수는 단언하지 않는다.
- OCaml 시험: 같은 Keeper 의 대기열에 케이블 줄이 아닌 줄이 들고 나면 `patchbay` 가 나가지 않는다. 운영자 취소로 빼도 같다(`keeper_registry_event_queue.ml:814-827`).
- OCaml 시험: 대기열을 못 읽게 될 때와 다시 읽힐 때 한 번씩 알린다. 못 읽은 대기열을 빈 대기열로 읽는 코드는 다시 읽힐 때 알리지 않아 실패한다. 그 알림이 실패하면 다음 계산이 보낸다.
- OCaml 시험: passage 기록을 못 읽은 계산은 알리지 않고 기준도 그대로다. 다시 읽히는 계산에서 그사이 빠진 줄을 알린다.
- 비교 함수 시험: 기준의 줄 하나가 사라지고(날 파일 삭제) 새로 줄 하나가 빠지면 알린다.
- 먼저 실패하는 시험(OCaml, 서버 3): passage 날 파일을 지우면 `patchbay` 가 한 번 나간다. 지금은 0번이다(`server_runtime_startup_maintenance.ml:50-62`).
- 먼저 실패하는 시험(OCaml, 서버 4): Add-on 선언 하나를 켜고 맞추기를 부르면 `patchbay` 가 한 번 나간다. 지금은 0번이다. 바뀐 것 없이 다시 부르면 나가지 않는다. 읽지 못하는 선언 파일이 생기거나 없어져도 한 번 나간다.
- OCaml 시험: 구성원의 Phase 가 바뀌어 램프가 IDLE 에서 BUSY 가 되면 `patchbay` 가 한 번 나간다. 램프가 그대로면 나가지 않는다.
- 대시보드 시험: Lanes 를 띄우고 구성원이 아닌 Keeper 의 카드 알림을 넣는다. 패치베이 요청이 0번이다. 지금은 카드 갱신이 패치 목록을 물어 1번이다.

### 3.9 L7 — 문자열 길을 hard cut 으로 지운다

대시보드에서 지운다.

- `SERVER_TOPIC_ALIASES`(`observer.ts:103-169`), `addTopic`(`observer.ts:270-284`), `extractObserverTopics`(`observer.ts:291-328`).
- 문자열 무효화 `invalidateTopic`·`invalidateTopics`(`resource-cache.ts:559-605`)와 `topics: [` 등록 61곳. 캐시 항목은 topic 대신 읽기 이름(`ServerRead`)으로 등록하고, 이름 표가 고른 이름으로 무효로 한다.
- 문자열 집합: `RELEVANT_TOPICS`(`workflows-tab.ts:84-103`), `PULSE_RESOURCE_TOPICS`·`PULSE_OBSERVER_TOPICS`(`pulse-data.ts:1487-1521`), `RUNTIME_RESOLVED_TOPICS`(`runtime/types.ts:331-337`).
- 틈의 문자열 길: resync listener(`subscribeObserverResync`)와 이유 문자열을 지운다. 읽기는 모두 「뒤처졌을 수 있다」 handshake 에서 읽는다(§3.3). 서버 틈 프레임은 그 연결의 handshake 가 이미 말한 틈이라(§2.5) 받을 곳이 없다. 그 프레임을 `extractObserverTopics` 로 찾는 자리(`observer.ts:365-373`)도 지운다. 전송 손실은 `STREAM_GAP` 표시만 남긴다. Shell 의 틈 사건 기록(`shell-state.ts:1768-1777`)은 그 표시를 읽는다. 틈 때 `schedules` 를 무효로 하는 줄(`observer.ts:228-230`)도 지운다. handshake 가 캐시 전체를 무효로 한다(`:527-528`).
- 이유 문자열 `'observer_resync_required'` 를 비교하는 여섯 곳을 `followReads` 로 옮긴다. `dashboard/src/workspaces/work/work-read.ts:29`, `work/inbox-tab.ts:848`, `work/task-sources.ts:444`, `work/goals-tab-reads.ts:502`, `dashboard/src/workspaces/knowledge/memory-tab.ts:748`, `dashboard/src/workspaces/keepers/keeper-memory-tab.ts:252` 다. 파일 머리 설명(`observer.ts:9-10`)도 고친다.
- §2.3 의 남은 죽은 키 모두. L5 가 typed 이름으로 만든 `provider_accounts` 는 지우지 않고, 남은 문자열 listener 만 `followReads` 로 옮긴다.
- 별칭을 시험하던 시험. 옛 회귀 시험은 지운다(`docs/constitution.xml:458-459`).
- 남은 listener 파일(42개 중 L1~L6 이 옮기지 않은 것)을 `followReads` 로 옮긴다. 5파일씩 PR 을 나눈다.
- 날 Keeper 사건은 그 내용을 그리는 화면만 받는다(채팅, 미리보기). 다시 읽기를 정하는 데 쓰지 않는다.
  - Inbox 의 「결정됨」 표시도 이런 화면이다. `approval:resolved` 가 이름을 댄 요청은 결정 단추를 거둔다. 요청의 id·입력·순번은 기다리는 동안 바뀌지 않아서 다른 승인 사건은 행을 바꾸지 않는다.
    - 행 id 를 싣는 날 사건은 승인 대기열의 셋뿐이다: `approval:pending`·`approval:resolved`·`approval:summary_updated`(`lib/keeper/keeper_approval_queue_projection.ml`). id 는 Channel Gate 행의 `id` 다.
    - Inbox 는 그중 요청을 끝내는 `approval:resolved` 하나만 읽는다. 별칭 표와 문자열 추출을 거치지 않는다.
    - 도구 승인·질문·waiting inventory 사건은 Keeper 이름만 싣는다. 옛 길에서도 행을 고르지 못했다.
- 별칭 표를 지우기 전까지, `followReads` 로 옮긴 목록은 별칭 표가 만드는 이름으로 캐시에 등록하지 않는다.
  - 별칭 표는 날 사건마다 문자열 이름을 만들어 그 이름의 캐시 답을 stale 로 표시한다(`observer.ts`). 옮긴 목록은 그 날 사건에 다시 읽지 않으므로 stale 로 남는다.
  - 예(묶음 3): Inbox 도구 승인 목록이 쓰기 이름 `tool_approval` 로도 등록돼 있었다. waiting inventory·승인 모드·`approval:*` 날 사건이 이 목록을 stale 로 두었고, 결정 단추가 잠겼다. 두 목록(도구 승인·질문)은 알림 이름으로만 등록한다. 쓰기 이름이 알림 이름과 같거나(`goals`), 그 이름을 만드는 날 사건이 모두 같은 목록의 알림과 함께 오면(`schedules`, `verification`) 남긴다.
- 옮기다 찾은 이름 표의 빈칸은 같은 PR 에서 메운다.
  - `Query.verificationRequests` 는 요청마다 Task 제목을 싣고, backlog 를 못 읽었을 때를 `backlogError` 로 말한다. 그래서 dataset `backlog` 의 행에 `verification_requests` 를 더했다(묶음 3). 옛 길은 Goals 탭이 `backlog` 별칭으로 이 목록을 다시 읽어 빈칸이 드러나지 않았다.
- typed 알림이 없는 변경을 기다리는 읽기가 있다. 파일을 옮길 때 하나씩 정한다. 서버가 그 읽기 모델의 이름을 주는 쪽을 먼저 본다. 아니면 그 날 사건의 이름을 날 사건 표(`EVENT_READS`)에 적는다.
  - Board 입력은 typed 알림을 내지 않는다(`server_dashboard_observation_broadcast.ml:47`). Board 알림은 다리가 불투명 프레임으로 바꿔 보낸다(`server_account_dashboard_bridge.ml:167-168`). L1 의 풀이는 이것을 빈 `reads` 로 둔다. Board 를 읽는 곳을 옮길 때 이 프레임을 날 사건 표에 더한다.
  - Infra 샌드박스 probe 결과는 `tui_v2_dataset_changed` 로만 알린다(`server_dashboard_http_v2_envelope.ml` 의 `announce_v2_dataset`). `dataset` 이 닫힌 이름이 아닌 문자열이라, 날 사건 표에 이 종류를 적으면 모든 v2 dataset 알림에 다시 읽는다. 이것을 읽는 두 파일(`infra/sandboxes-tab.ts`, `keepers/keeper-work-sandbox-tab.ts`)을 옮길 때 서버가 `workspace_dataset_named` 에 이름을 더하는 쪽을 먼저 본다.
    - Keeper 의 Phase·Row·작업 변경은 typed topic `keeper_sandbox` 로도 알린다(`server_dashboard_observation_broadcast.ml`). TUI 는 이 이름에 샌드박스 목록을 다시 읽는다. 이름 표의 `keeper_sandbox` 행은 비어 있어 옮길 때 같이 채운다.

TUI 에서 지운다: 옛 프레임 이름 갈래(`wire_observer.ml:316`). 다리가 버리는 Workspace 날 사건을 푸는 갈래도 지운다. TUI 도 같은 다리 흐름을 읽어서(`wire_observer.ml:6`) 이 갈래들은 불리지 않는다. `gate_connector_changed`, `goal_projection_changed`, `runtime_config_changed`, 그리고 일정 갈래(`schedule_store_changed` 등 세 이름)다(§2.3 의 2, `wire_observer.ml:483-493`).

서버는 고치지 않는다. L3 에서 중복으로 확인된 날 사건이 있고 읽는 곳이 없으면 그 생산자를 지운다.

확인: 삭제 층이라 먼저 실패하는 시험이 없다. PR 본문에 `rg` 수가 0 인 것을 적는다(`SERVER_TOPIC_ALIASES`, `extractObserverTopics`, `topics: [`). 이 수는 시험으로 걸지 않는다(`docs/constitution.xml:341`).

## 4. 놓치는 갱신이 없다

### 4.1 서버: 입력마다 이름을 빠짐없이 정한다

- `observations` 는 `Server_observation_input.t` 전체를 와일드카드 없이 가른다(`server_dashboard_observation_broadcast.ml:9-77`). 입력 갈래를 더하면 이름을 정하기 전에는 컴파일이 깨진다.
- `components_of_topic` 도 와일드카드가 없다(`server_dashboard_snapshot_sources.ml:6-18`). 이름을 더하면 Shell·Tools 를 다시 만들지 정해야 컴파일된다.
- L6 의 두 감시도 같은 꼴로 짠다.
- 직접 커밋(`Dashboard_observation_commit.written`)은 입력을 거치지 않는다. 그래도 이름이 ATD 의 닫힌 열거형이라, 이름을 지우거나 바꾸면 부르는 곳이 컴파일에서 깨진다(`host_disk_observer.ml:19`, `external_activity_capture.ml:29`).
- 남는 빈칸은 입력 자체가 없는 변경이다. 사건을 내지 않고 바뀌는 상태는 어떤 알림도 만들지 못한다.
  - 알려진 것은 §4.6 의 레지스트리 원자값이다.
  - passage 날 파일 삭제도 입력 없이 ① 을 바꾸었다(§2.2). L6 이 지운 자리에서 알린다(§3.8 서버 3).
  - 인증 기록과 키 파일도 입력 없이 계정 목록을 바꾸었다. L5 가 두 구독으로 알린다(§3.7 서버 1).
  - `candle.toml` 은 운영자만 디스크에서 고친다. 서버에 쓰는 길이 없어 알림도 없다. 반감기로 줄어드는 잔액도 읽는 시각에 따라 바뀌어 알림이 없다(`graphql_candle.ml` 의 `now`, `candle_status.ml` 의 `observed_view`).
    - Candle 원장 장부와 Keeper 의 아이템(`candle_ledger`)은 읽을 때마다 이 파일과 시각을 읽는다.
    - Keeper 화면은 다음 원장 알림이나 「뒤처졌을 수 있다」 handshake 에서 바뀐 값을 본다. Work 의 Candle 탭은 알림을 따르지 않아 다시 열거나 새로 고칠 때 본다(L7 묶음 4).

### 4.2 대시보드: 이름마다 바뀌는 읽기를 빠짐없이 적는다

- 이름 표 셋(`TOPIC_READS`, `DATASET_READS`, `EVENT_READS`)이 서버 이름마다 답이 바뀌는 읽기를 적는다. 바뀌는 읽기가 없는 이름도 빈 행으로 둔다. 행의 값은 닫힌 합타입 `ServerRead` 라 `tsc` 가 본다.
- 읽기마다 `switch` 를 두지 않고 표를 둔다.
  - 장점: 이름 목록이 표의 키 하나뿐이다. `switch` 는 TS 이름 목록과 견줄 뿐이라, 그 목록을 ATD 와 견주는 시험이 따로 있어야 한다. 표는 시험 하나가 ATD 와 바로 견준다.
  - 장점: 이름 하나를 더할 때 고칠 곳이 표의 행 하나다. `switch` 면 읽기마다 `case` 를 하나씩 더한다.
  - 단점: 표의 키는 `string` 이라 `tsc` 가 빠진 이름을 짚지 못한다. 아래 이름 시험이 짚는다. 그래서 이 시험이 언제 도는지가 더 무겁다.
- 표의 키와 ATD 를 같게 두는 시험을 둔다(`dashboard/src/core/observer-notice.test.ts`).
  - 대시보드 시험 하나가 `lib/sse_event/sse_event.atd` 의 `dashboard_observation_topic` 블록에서 `<json name="…">` 를 뽑아 `TOPIC_READS` 의 키와 견준다.
  - 블록의 variant 줄(`| X`)마다 이름이 하나씩 나와야 통과한다. 줄 수와 이름 수가 다르면 실패한다. 블록 모양이 바뀌어 이름을 덜 뽑으면 시험이 적은 이름으로 그냥 통과하는 일을 막는다.
  - dataset 이름(`workspace_dataset_named`, `sse_event.atd:176-203`)도 같은 방식으로 `DATASET_READS` 의 키와 견준다.
  - 저장소 밖 파일을 대시보드 시험이 읽는 선례가 있다(`dashboard/src/workspaces/keepers/connector-input.test.ts:71-78`).
  - 코드 생성기는 들이지 않는다. 이름이 수십 개이고 시험 하나로 맞는지 볼 수 있다. 건강 낱말 RFC 도 같은 판단을 했다(`docs/rfc/RFC-health-wire-words-are-one-closed-set.md` §4).
- 이 시험이 언제 도는지가 걸린다.
  - PR CI 의 대시보드 검사는 `dashboard/` 나 `schema.graphql` 이 바뀔 때만 돈다(`docs/constitution.xml:326-328`). 바뀐 대시보드 파일을 import 하는 시험만 돈다(`vitest related`, `.github/workflows/pr-type-check.yml:374-390`). ATD 만 바꾼 PR 에서는 돌지 않는다.
  - 이 검사는 아직 필수 검사가 아니다(`pr-type-check.yml:41-43`).
  - 출시 전 검사(`.github/workflows/full-check.yml:113-124`)는 정해진 시험 파일 아홉 개만 돈다. 전체 vitest 가 아니다. 이 시험은 그 목록에 없다.
  - 그래서 규칙을 둔다. 이름을 바꾸는 PR 은 대시보드 표를 같이 고친다. 그러면 표 파일이 바뀌고 `vitest related` 가 이 시험을 돌린다.
  - 경로 조건을 넓힐지, 이 검사를 필수로 할지, 출시 전 목록에 넣을지는 §9-2 다. PR 마다 도는 검사는 운영자 요청 없이 늘리지 않는다(`docs/constitution.xml:329`).
- TUI 는 이미 빠짐없다. ATD 디코더가 모르는 이름을 거절하고(`wire_observer.ml:275-282`), 갈래가 이름을 모두 적는다(`update_sse.ml:803-909`). 서버가 이름을 더하면 TUI 가 먼저 컴파일에서 깨진다.

### 4.3 이름과 읽기의 짝이 옳은지

- 빠짐없음은 「모든 이름을 정했다」만 보장한다. 「옳게 정했다」는 따로 봐야 한다.
- 짝은 §5.2 의 공유 fixture 가 본다. 단계마다 「이 사건으로 답이 바뀌는 읽기」를 적는다. 하네스는 그 읽기가 요청됐는지 본다.
- 답이 바뀌는데 요청이 없으면 놓친 갱신이다. 이 쪽은 CI 시험으로 건다(§5.5 T5).
- 그 정답 칸이 틀리면 T5 가 손실을 통과시킨다. 그래서 정답 칸은 계산할 수 있으면 계산한다. 못 하면 리뷰가 지킨다(§5.2).

### 4.4 다시 연결과 틈

- `followReads` 로 단 읽기는 「뒤처졌을 수 있다」 handshake 에서 다시 읽는다(§3.3). 전송 손실 뒤 다시 연결과 서버 replay gap 이 모두 그 handshake 를 거친다(§2.5). 화면마다 손으로 달지 않는다.
- 캐시 전체 무효도 그 handshake 가 지금처럼 한다(`observer.ts:527-528`). 마운트되지 않았던 항목은 다음 마운트 때 읽는다.
- 지금도 틈 뒤에 다시 읽지 않는 읽기는 없다. Shell HITL 은 틈 listener 에서 읽지 않지만 다시 연결 listener 가 다섯 원천을 모두 읽는다(`shell-state.ts:1770-1777`, `:1881-1885`). 틈마다 그 handshake 가 함께 온다(§2.5).
- A 가 바꾸는 것은 둘이다. 읽는 때를 한 곳으로 모은다. 전송 손실 한 번에 두 번 읽던 화면이 한 번 읽는다.
- 서버 틈 프레임은 흐름 표시를 바꾸지 않는다(§3.3 의 3). handshake 가 둔 `SYNCED` 를 읽기가 끝나며 `LIVE SSE` 로 바꾼다. 늦게 풀린 틈 프레임이 그것을 `STREAM_GAP` 으로 덮지 않는다.

### 4.5 모르는 이름과 빌드가 다른 탭·TUI

- 같은 빌드의 서버와 번들이면 모르는 이름이 없다(§4.2).
- 서버를 올린 뒤 열려 있던 탭은 다르다. 흐름은 다시 연결되지만(`observer.ts:512-514`) 번들은 옛것이다. hard cut 뒤 새 이름은 `unknown_name` 으로 풀린다.
- 규칙은 셋이다.
  1. `unknown_name` 은 사건 기록을 남기고 `followReads` 로 단 읽기를 모두 다시 읽는다. 갱신은 놓치지 않는다. 기록은 지금 틈 기록과 같은 `recordIncident` 를 쓴다(`shell-state.ts:1771-1776`). Shell 이 이름마다 한 번 남기고, 다시 읽기는 알림마다 한다. 기록이 있어야 같은 빌드 안의 어긋남이 「전부 다시 읽기」 뒤에 숨지 않는다. 문자열로 듣는 읽기는 L7 까지 자기 문자열만 본다.
  2. handshake 가 말하지 않은 서버 틈은 생기지 않는다. 서버는 틈 프레임을 연결의 첫 프레임으로만 보낸다(§2.5). `replay_gap` 의 handshake 는 `resumed-after-gap` 이라 읽기가 이미 다시 읽는다. `unscoped_cursor` 의 handshake 는 대시보드가 받지 않고 다시 연결한다. 그래서 대시보드는 이 경우를 따로 가르지 않는다(§3.3). 서버가 흐름 가운데 틈 프레임을 보내게 바꾸면 이 규칙을 다시 정한다(§4.7).
  3. 빌드가 다른 탭은 다시 불러올 때까지 알림마다 전부 다시 읽는다. 그래서 handshake 에서 빌드를 견준다. 다리는 이미 빌드 정보를 헤더로 보낸다(`server_account_dashboard_bridge.ml:319-326`). 빌드 commit 은 없을 수 있다(`sse_wire.ml:232`). 없으면 견주지 않고 1 만 따른다. 다르면 화면이 다시 불러오기를 안내한다.
- 번들이 자기 빌드 commit 을 아는지는 확인하지 않았다 **(추정)**. 안내만 할지 바로 다시 불러올지는 §9-3 이다.
- TUI 도 같은 규칙을 둔다.
  - 지금 TUI 는 모르는 topic 을 디코드 오류로 받는다(`lib/masc_tui/net/sse_hub.ml:216`, `wire_observer.ml:525-535`). 사건 기록만 남기고 그 프레임을 건너뛴다(`update_sse.ml:1671-1680`). hard cut 뒤 서버보다 오래된 TUI 는 `keeper_row`·`gate_queue` 에 다시 읽지 않는다.
  - L1 에서 TUI 가 `dashboard_observation` 프레임의 모르는 topic 을 따로 가른다. 기록과 함께 지금 화면의 읽기를 다시 한다. 칸을 낡음으로 두지는 않는다. 모든 칸을 낡음으로 두는 함수(`Model.mark_all_domains_stale`)는 사람이 연 화면 상태도 닫는다. 이 변경이 L2 의 첫 hard cut 보다 먼저 착지해야 한다.
  - 그래서 TUI 는 빌드가 다른 동안 규칙 1 의 「놓치지 않는다」를 다 지키지 못한다. 숨은 화면은 보이는 동안 다음 알림이 올 때까지 옛 값이다. 읽는 중이면 다시 묻지 않는 칸 셋(영수증, 옷장, Keeper 샌드박스)은 변경 전 답이 그대로 앉을 수 있다. 칸마다 `mark_stale_all` 이 낡음 표시와 화면 상태 초기화를 함께 하기 때문이다. 둘을 나누면 닫힌다(§7).
  - L1 보다 오래된 TUI 는 이 규칙이 없다. 다시 띄워야 새 이름을 따른다. 오래된 탭을 다시 불러와야 하는 것과 같다.
- 규칙 3 은 아직 어느 층에도 없다. L1 의 대시보드와 TUI 는 규칙 1 의 사건 기록으로 다시 불러오기·다시 띄우기를 알린다(§9-3 답: 안내만).

### 4.6 레지스트리 원자값 (`patchbay_runtime.ml:126-133`)

램프는 아래를 읽는다(`lib/patchbay_runtime.ml:97-137`).

- registry 항목과 종료 울타리(`:98-106`), 입장(`:108-115`), phase(`:117-124`)
- Running 일 때 turn 관찰, turn 전환, `waiting_for_inference`(`:126-130`)
- wake 가 걸렸는지: `fiber_wakeup`, `cycle_before_turn`(`:131-133`)
- turn 이 곧 열리는지: 사건 대기열(`:77-88`, 설명 `:58-76`)

입력이 있는 것은 phase(`Phase`), 사건 대기열(`Event_queue`, `Waiting_inventory Event_queue`)이다.

turn 은 반만 있다.

- 램프가 읽는 turn 관찰·전환(`current_turn_observation`·`current_turn_switch`)을 쓰는 곳은 일곱 곳이다. `lib/keeper/keeper_registry.ml:130`, `lib/keeper/keeper_registry_setup.ml:1352`, `:1380`, `:1430`, `:1501`, `:1513`, `:1566` 다.
- `Turn` 입력이 되는 `keeper_turn_changed` 는 Owner 의 `turn_in_flight` 가 바뀔 때 나간다(`keeper_owner.ml:658-665`). 둘은 다른 원자값이다.
- 일곱 곳이 `turn_in_flight` 변경과 늘 짝을 이루는지는 따라가지 않았다.
- turn 을 여는 `mark_turn_started` 와 닫는 `mark_turn_finished` 는 `keeper_composite_changed` 를 낸다. 이것이 `Composite` 입력이 되고, 램프 감시가 듣는다.

입력이 없는 것:

- `fiber_wakeup` 이 켜지는 곳: `lib/keeper/keeper_registry.ml:414`, `lib/keeper/keeper_registry_setup.ml:1064`, `lib/keeper/keeper_paused_work_resume_transaction.ml:183`, `lib/keeper/keeper_keepalive.ml:238`, `:1401`.
- `fiber_wakeup` 이 꺼지는 곳: fiber 를 띄울 때(`keeper_registry.ml:1071`, `:1097`), wake 를 쓰는 기다림(`lib/keeper/keeper_keepalive_signal.ml:423`, 지금은 `Keeper_wake_flag.take wakeup`). 이 기다림은 `~wakeup:reg.fiber_wakeup` 으로 들어온다(`lib/keeper/keeper_supervisor_launch.ml:273`).
- `cycle_before_turn` 이 켜지는 곳: `lib/keeper/keeper_heartbeat_loop.ml:1953`, `:2363`. 꺼지는 곳: `:1646`, `:2105`, `:2391`.
- 가까운 신호: 박자 잠(cadence sleeping)이 바뀌면 Workspace `telemetry` 를 직접 커밋한다(`keeper_heartbeat_loop.ml:2350-2353`, `keeper_registry.ml:1072-1073`). 이 커밋에는 Keeper 이름이 없다.
  - wake 를 쓰는 기다림은 시작할 때 박자 잠을 켜고 알린다(`keeper_keepalive_signal.ml:404-411`). 끝날 때 끄고 알린다(`:451-453`). 그래서 소비 자리(`:423`) 뒤에는 이 신호가 따라온다.
  - 나머지 자리에서도 따라오는지는 확인하지 않았다.
- `waiting_for_inference` 는 `lib` 에서 거짓으로만 쓴다(`keeper_registry.ml:1074`, `:1100`, 처음 값 `keeper_registry_setup.ml:594`, `:913`). 참으로 쓰는 곳은 시험 하나다(`test/test_patchbay_runtime.ml:1677`). 운영에서는 늘 거짓이다.

위험:

- wake 가 걸리고 대기열에 쓸 줄이 있으면 램프는 BUSY 다(`patchbay_runtime.ml:131-137`).
- turn 없이 wake 가 소비되면 입력 없이 IDLE 로 돌아간다. L6 뒤에는 다음 입력이 올 때까지 대시보드 램프가 BUSY 로 남는다.
- 지금은 흐름 탭이 Keeper 카드마다 패치 목록을 다시 읽어 이 빈칸을 우연히 메운다(§2.2 ①).
- (가)를 고른 뒤: 두 깃발을 추상 타입 `Keeper_wake_flag.t` 로 감쌌다. 모든 쓰기가 `set`·`take` 를 거치고, 값이 바뀐 쓰기만 구독자에게 workspace 와 Keeper 이름을 알린다. 램프 감시가 그 workspace 의 깃발을 구독한다. `current_turn_switch` 는 감싸지 않았다. turn 관찰이 열린 동안에만 바뀐다. `run_turn` 이 turn switch 를 걸고 풀며(`keeper_agent_run.ml`), turn 을 끊는 compare-and-set 은 관찰이 있을 때만 한다(`keeper_registry_setup.ml` `interrupt_current_turn_exact`).

램프에서 원자값을 빼는 길은 막혀 있다. 라우팅이 같은 함수로 「지금 wake 가 닿는 구성원」을 고른다(`patchbay_runtime.ml:376-385`). 램프는 라우팅이 보는 것을 그대로 보여 줘야 한다.

선택지:

- (가) 원자값이 바뀌는 자리에서 프로세스 안 신호를 낸다. 램프 감시가 그 Keeper 의 램프만 다시 계산한다. SSE 프레임은 늘지 않는다. Shell 일꾼이 이미 이런 프로세스 안 구독을 쓴다(`server_dashboard_snapshot_sources.ml:190-195`).
- (나) 램프는 마지막 입력 때까지만 맞다고 받아들인다. 다시 연결과 틈에서 다시 읽는다.
- (다) 박자 잠 `telemetry` 커밋마다 모든 구성원 램프를 다시 계산한다. wake 소비 자리 하나는 이 신호가 따라온다(위). 나머지 자리가 모두 따라오는지 먼저 증명해야 한다.

권고는 (가)다.

- 신호 자리는 스무 곳이다. wake·`cycle_before_turn` 을 바꾸는 열세 곳(켜는 일곱, 끄는 여섯)과 turn 관찰·전환을 쓰는 일곱 곳이다.
- turn 일곱 곳은 자리마다 `turn_in_flight` 변경과 짝인지 적는다. 짝인 자리는 `Turn` 입력이 이미 알리므로 신호를 따로 내지 않는다.
- 신호는 프로세스 밖으로 나가지 않는다.
- 결정은 §9-1 이다.

`waiting_for_inference` 는 L6 에서 지운다. 늘 거짓인 값이 라우팅 판단을 읽기 어렵게 만든다(`docs/constitution.xml:422-429`). 이것은 묻지 않는다. 코드가 이미 죽은 값이라고 말한다.

### 4.7 알림을 못 보낸 경우

- `announce_with_fields` 는 실패를 기록하고 세기만 한다(`workspace_dataset_event.ml:300-324`). 실패는 broadcast 호출이 예외를 던질 때다. 대시보드는 그 실패를 알 길이 없다.
- 서버가 보내는 틈은 replay gap 과 unscoped cursor 둘뿐이다(§2.5). 알림 실패를 틈으로 바꾸는 길은 지금 없다.
- 관찰자 쪽 큐가 넘치는 경우는 다르다. 흐름이 끝나고(`lib/server/server_sse_pump.mli:14`), 다시 연결의 replay 가 빈칸을 판정한다. 이 경우는 이미 틈으로 덮인다.
- 지금은 넓은 다시 읽기가 실패를 가린다. A 뒤에는 실패 한 번이 다음 알림까지 낡은 화면이 된다.
- L5·L6 은 게시나 알림이 실패하면 비교 기준을 비운다(§3.7, §3.8). 다음 계산이 값이 무엇이든 다시 알린다.
- 다른 알림의 실패를 모든 관찰자에게 틈으로 알릴지는 §9-4 다. 운영자는 알리는 쪽으로 답했다.
  - L1 뒤의 대시보드는 틈 프레임에서 읽지 않는다(§3.3). 읽는 때는 「뒤처졌을 수 있다」 handshake 다.
  - 그래서 알리는 길은 서버가 관찰자 흐름을 끝내는 것이다. 다시 연결하면 그 handshake 가 오고, 모든 읽기가 다시 읽는다(§2.5).
  - 흐름 가운데 틈 프레임을 보내면 대시보드가 그 프레임에서 읽어야 한다. 그러면 replay gap 의 틈 프레임과 가를 기억이 연결마다 필요하다. L1 은 그 기억을 두지 않았다.

### 4.8 같은 커밋이 두 번 오는 일

- A 뒤에는 날 사건이 다시 읽기를 부르지 않는다(L1, L7). 두 번 오는 일(§2.4)이 다시 읽기 두 번이 되지 않는다.
- typed 알림끼리는 key 가 같으면 서버가 보내기 전에 합친다(`server_workspace_invalidation.ml:1-25`).

### 4.9 알림 뒤 읽기가 알림 전 요청에 붙는다

- 대시보드 transport 는 같은 GET 을 하나로 합친다. 열쇠는 세션 세대, scope 세대, mutation 세대, URL, 헤더다(`dashboard/src/core/transport.ts:477`). 알림을 받은 때는 열쇠에 없다.
- 그래서 알림 뒤 읽기가, 다른 읽기가 알림 전에 보낸 같은 요청에 붙을 수 있다. 그 답은 바뀌기 전 목록인데, 읽은 쪽은 새 답으로 받는다.
- 예: 알림 feed 와 Inbox 는 Shell 과 같은 질문·승인 질의를 마감 없이 읽는다(`dashboard/src/shell/notifications/feed.ts:202`, `dashboard/src/workspaces/work/inbox-tab.ts:141`, `:163`). feed 는 모든 화면에 깔린다(`dashboard/src/app.ts:590`).
- Shell 은 자기 읽기가 나가 있을 때 온 알림만 한 번 더 읽는다. 자기 읽기가 없을 때 온 알림의 읽기가 남의 옛 요청에 붙으면, 다음 알림까지 낡은 목록이 남는다.
- main 에도 있다. 이 RFC 의 층은 이것을 바꾸지 않는다.
- 고치는 길은 transport 가 알림 뒤 읽기를 알림 전 요청에 붙이지 않는 것이다. 예: 읽기마다 알림 세대를 두고 열쇠에 넣는다. mutation 세대가 결정 전 요청을 떼어 내는 꼴과 같다(`transport.ts:218-224`). 다음 일로 둔다(§7).
- 코드를 읽고 찾았다. 리뷰가 바로 읽기 버튼에서 같은 꼴을 시험으로 재현했다. 버튼이 끊은 읽기에 알림이 걸려 있던 경우는 Pulse PR 이 한 번 더 읽어 메웠다.

## 5. 측정 계획

### 5.1 원칙

- 운영 서버를 쓰지 않는다. 고정된 각본(scripted) 이벤트 흐름을 재생한다.
- 각본은 시험이 읽는 입력이다. 저장소에는 그것만 둔다(`docs/constitution.xml:467`). 결과 수는 PR 본문과 CI artifact 에 둔다(`:466`).
- 각본에 운영 이름을 쓰지 않는다. Keeper 는 `k1`, `k2` 처럼 부른다.
- 같은 각본을 모든 층에 쓴다. 층마다 바뀌는 것은 서버가 내는 프레임(아래 2번 칸)과 대시보드 코드뿐이다.

### 5.2 공유 fixture

파일 하나에 단계를 적는다. 단계마다 네 칸이 있다.

0. 상태 변경. 시험 작업 공간에서 그 단계를 일으키는 행동이다. 저장소 함수의 호출로 적는다. 예: 도구 승인 대기를 만들고 끝낸다(`Keeper_tool_approval_registry.await`·`settle`). Gate 대기열에 올린다(`Keeper_approval_queue.submit_pending`). 운영자가 대기열 줄을 취소한다(`Keeper_registry_event_queue.cancel_pending_accepted_result`). 시험이 일으킬 수 없는 단계는 이 칸을 비운다.
1. 입력. 닫힌 세 갈래 중 하나다.
   - `raw_event`: 서버 버스에 실리는 날 사건의 이름과 필드다. Keeper 사건이면 `keeper` 칸에 그 Keeper 를 적는다. 칸이 없으면 Workspace 사건이다.
   - `input`: 프로세스 안 hook 으로만 오는 입력 값(`Server_observation_input.t`)이다. 승인 감사, Workspace agent 신호, 도구 호출 기록, telemetry 빈칸, 전송 상태, 운영자 판단, Board attention 이 그렇다(`server_observation_input.ml:253-286`).
   - `direct_commit`: `Dashboard_observation_commit` 을 바로 부르는 생산자가 내는 이름이다(§2.1). 각본에는 디스크 관찰의 `host_disk`, turn 의 `telemetry`, Phase 전이의 `attribution` 이 나온다.
   - Shell·디스크·램프·케이블 줄 단계는 조건도 적는다. 예: Shell 은 「답이 같다/다르다」, 「케이블 줄이 빠진다/아닌 줄이 빠진다」.
2. 그 입력에 서버가 내는 프레임. 날 사건이 다리를 지나면 그것도 적는다.
3. 그 입력으로 답이 바뀌는 읽기 모델 목록. 정답(ground truth)이다. 읽기마다 `computed`(아래 1 로 계산함)와 `declared`(손으로 적음) 중 하나를 붙인다. 어느 읽기가 어느 쪽인지는 아래 표에 있다.

두 쪽이 같은 파일을 읽는다.

- 파일은 `dashboard/` 아래에 둔다. 예: `dashboard/src/core/observer-notice-script.json`. 하네스 시험이 이 파일을 import 하므로, 이 파일만 바뀐 PR 에서도 `vitest related` 가 하네스를 고른다. CI 를 바꾸지 않고 대시보드 검사 경로에 걸린다(`docs/constitution.xml:326-328`).
- OCaml 시험이 모든 단계의 2번 칸을 본다. 1번 칸의 갈래마다 넣는 곳이 다르다.
  - `raw_event` 는 `of_event`(`server_observation_input.mli:96`)로 풀어 `observations` 에 넣는다. 안쪽의 `of_fields`(`server_observation_input.ml:158-230`)는 내보내지 않으므로 쓰지 않는다.
  - `input` 은 그 값을 만들어 `observations` 에 바로 넣는다.
  - `direct_commit` 은 그 생산자가 부르는 이름을 2번 칸과 그대로 견준다.
  - 날 사건의 프레임은 그 사건이 다리를 지나는지로 정한다. Workspace 사건은 다리의 판정 함수에 묻는다(`observer_event_visible_to`, `server_account_dashboard_bridge.ml:137-164`).
  - 조건이 붙은 단계는 L5·L6 의 비교 함수로 본다.
  - 감시가 내는 프레임은 손으로 적고 `via` 를 붙인다. Shell·도구·telemetry 일꾼의 알림(`via: shell`·`tools`·`telemetry`)과, 램프·케이블 줄 감시의 dataset `patchbay`(`via: patchbay_lamp`·`patchbay_cable_line`)다. 감시는 비교 값이 바뀐 때만 알리고, 이 시험은 감시를 띄우지 않는다. 그래서 `via` 프레임은 1번 칸에서 끌어내지 않는다. 시험은 그 감시가 내는 이름과 범위인지만 본다. 그 알림이 대신하는 답이 바뀌는지는 아래 계산이 본다.
- 대시보드 하네스가 2번·3번 칸을 쓴다(§5.3).
- 같은 꼴의 선례가 있다. `test/fixtures/connector-input-formats.json` 을 OCaml(`test/keeper_mcp_form_cases.ml:93`)과 대시보드(`dashboard/src/workspaces/keepers/connector-input.test.ts:71-78`)가 함께 읽는다. OCaml 시험이 `dashboard/` 아래 파일을 읽는 선례도 있다(`test/test_graphql_query_limits.ml:360-380`).

손으로 적은 3번 칸이 틀리면 하네스는 그 손실을 통과시킨다. 3번 칸에 없는 읽기는 요청이 없어도 놓친 갱신으로 세지 않기 때문이다(§5.3). 평가 기준을 고치는 사람과 코드를 고치는 사람이 같으면 기준이 코드를 따라간다. 정답 칸을 지키는 것은 셋이다.

1. **계산.** 0번 칸이 있는 단계는 OCaml 시험이 그 행동을 실제로 한다.
   - 시험 작업 공간에서 0번 칸의 행동을 한다. 그동안 나온 날 사건·입력·직접 커밋을 모아 1번 칸과 견준다. 입력은 `Server_observation_input` 을 구독해 모은다(선례 `test/test_server_observation_input.ml:154`). 모은 입력에 `observations` 가 낸 이름을 2번 칸과 견준다.
   - 대기열에 줄을 넣고 운영자 취소로 뺀 뒤, 직접 커밋과 관찰 알림을 세는 시험이 이미 있다(`test/test_dashboard_observation_broadcast.ml:232-257`). 이 시험은 `Scheduled_automation` 한 이름만 센다(`:233-244`).
   - 같은 준비(작업 공간, 구독, 세는 법)를 쓴다. 대기열에 넣고 빼는 것은 레지스트리 함수로 한다. 레지스트리 함수는 커밋 뒤에 waiting inventory 입력을 낸다(`keeper_registry_event_queue.ml:10-24`, 취소 `:814-827`).
   - 선례는 `Keeper_event_queue_persistence` 를 바로 불러(`test_dashboard_observation_broadcast.ml:160`, `:176`, `:206-207`) 그 입력이 나오지 않는다.
   - 행동 앞뒤에 대시보드가 보내는 질의 텍스트를 실제 resolver 로 돌린다(`Graphql_api.handle_query`, 선례 `test/test_graphql_keeper_tool_approvals.ml:84`). 질의 텍스트는 Relay 산출물의 `"text"` 줄에서 읽는다(선례 `test/test_graphql_query_limits.ml:360-380`). 답의 시각 칸(§2.2)은 빼고 견준다.
   - `computed` 읽기마다, 답이 바뀌었는데 3번 칸에 없거나 3번 칸에 있는데 답이 같으면 실패한다.
   - 그래서 3번 칸만 고쳐서는 통과하지 못한다. 0번 칸이나 시험을 함께 고쳐야 하고, 그 diff 가 리뷰에 드러난다.
2. **리뷰.** `declared` 읽기와, 0번 칸이 빈 단계의 3번 칸은 리뷰가 지킨다. 칸을 바꾸는 PR 은 본문에 바뀐 칸과 이유를 적는다. 정답 칸을 바꾸는 PR 이 다른 코드를 함께 바꾸지 못하게 기계로 막을지는 §9-8 이다.
3. **기대값.** `test.fails` 는 쓰지 않는다. 시험이 어떤 이유로든 실패하면 통과하기 때문이다. 하네스의 기대값은 main 의 지금 수다. 층마다 그 층이 바꾸는 수만 고친다. T5(놓친 갱신)는 모든 층에서 0 이다.

기계가 잡는 것은 1 과 3 이다. 1 은 `computed` 읽기의 3번 칸을, 3 은 하네스가 센 수를 지킨다. 1 은 `test.yml` 대상 실행에서, 3 은 필수가 아닌 대시보드 검사에서 돈다. 병합을 막는 것은 리뷰다(아래 「이 시험이 도는 곳과 그 한계」). 칸이 바뀌었다는 것만 보는 검사는 두지 않는다. 예를 들어 칸의 digest 를 다른 파일에 적어 두고 견주는 검사는 맞는 변경과 틀린 변경에 똑같이 실패한다. 그 실패는 기능 고장을 뜻하지 않는다(`docs/constitution.xml:341`).

읽기마다 계산 여부와, 계산을 넣는 PR:

| 읽기 | 칸 | 계산을 넣는 PR | 근거 |
|---|---|---|---|
| ③ 도구 승인 | `computed` | L1 의 둘째 PR | 시험이 승인 대기를 만들고 끝낸다(`test/test_graphql_keeper_tool_approvals.ml:33-58`) |
| ④ Gate 대기열 | `computed` | L1 의 둘째 PR | 시험이 대기열에 올리고(`test/test_graphql_dashboard_gate.ml:318`) 결정을 감사에 적는다(`:565`). `waitingSec` 는 시각 칸이다 |
| ⑤ Pulse Keepers | `computed` | L1 의 둘째 PR | 시험 registry 에 Keeper 를 올리고(`Keeper_registry.For_testing.register`, `test/test_patchbay_runtime.ml:171-182`) turn 을 열고 닫는다(`keeper_registry.mli:260`, `:350`). 질의 선례는 `test/test_graphql_keepers.ml:107-112` 의 `exec_ok` 다 |
| ① 패치베이 | `computed` | L6 대시보드 앞의 서버 PR | 시험 작업 공간이 k1 만 든 그룹과 k2 로 가는 케이블을 선언한다(`test/observer_notice_computed.ml` 의 `declare_patchbay`). 램프 단계는 Phase 를 옮기고, 케이블 줄 단계는 라우팅(`Patchbay_routing.emit_trigger`), turn 의 줄 정산(`terminalize_pending_turn_completed_result`), 운영자 취소를 실제로 한다. 서버 1·2 의 PR 은 감시 시험만 넣고 이 계산은 넣지 않았다. 날 파일 단계는 각본에 없다 |
| ② 디스크 | `declared` | 없음 | 답이 파일 시스템 probe 에서 온다(`keeper_disk_pressure.ml:224-236`). 시험이 디스크 단계를 골라 바꿀 길이 resolver 쪽에 없다. 디스크 관찰자는 `read` 를 인자로 받지만(`host_disk_observer.mli:22-30`) resolver 는 그것을 거치지 않는다. 그래서 디스크 단계는 0번 칸이 비고, 1번·2번 칸은 위의 이름 시험만 본다. 계산 시험은 ② 의 질의를 돌리지 않는다. L4 전의 답에는 바이트가 있어 시험 기계의 디스크 쓰기로도 바뀐다(§3.6) |

계산을 넣는 때: 읽기의 계산은 그 읽기의 알림을 처음 끊는 PR 보다 먼저 main 에 들어간다(처음 끊는 층은 §5.5 의 층별 표).

- 끊기 전에는 넓은 다시 읽기가 그 읽기를 거의 모든 단계에서 부른다. 3번 칸이 틀려도 화면은 낡지 않는다.
- 끊는 PR 이 3번 칸을 처음 믿는다. 계산이 그 PR 에 같이 들어오면 한 PR 이 코드와 정답을 함께 정한다. 먼저 들어와 있으면, 끊는 PR 은 자기가 쓰지 않은 정답과 견줘진다.
- ③④⑤ 는 L1 이 처음 끊는다. 그래서 끊기 전에, 동작을 바꾸지 않는 L1 의 둘째 PR 이 계산을 넣는다. 첫 PR 은 하네스와 fixture 다(§5.3).
- ① 은 L6 의 대시보드 PR 이 처음 끊는다. 그 앞의 서버 PR 들이 계산을 넣는다.

이 시험이 도는 곳과 그 한계:

- PR CI 는 `type-check`(`dune build @check`)와 대시보드 검사만 돈다(`docs/constitution.xml:324-328`). OCaml 시험은 수동 `test.yml`(`.github/workflows/test.yml:5-13`)에서만 돈다.
- 그래서 정답 칸이나 이 시험을 잘못 고친 PR 도 PR CI 는 통과한다.
- 이 빈칸은 규칙으로 메운다. 이 RFC 의 층 PR 은 Evidence 에, 그 PR head 에서 돌린 `test.yml` 대상 실행의 결과를 적는다. 대상에는 이 시험의 suite 를 넣는다. 이 규칙도 리뷰가 지킨다.
- 이 규칙은 이 RFC 의 층 PR 에만 걸린다. L7 뒤에 이 읽기를 건드리는 PR 은 필수가 아닌 대시보드 검사와 수동 `test.yml` 에 기댄다. 그 뒤를 어떻게 걸지는 §9-2 다.

시험은 단계마다 「이 알림 → 이 요청 집합」을 단언한다. T1~T4 는 그 단언의 합이다. 화면이 보낸 요청을 보는 시험이다(`docs/constitution.xml:343`). 1 의 계산 시험은 정답 칸이 틀린 것을 잡는다. 틀린 정답은 놓친 갱신을 숨기므로 기능 고장과 이어진다(`:341`).

CI 에 남는 빈칸: 서버 `observations` 만 바꾸고 대시보드를 건드리지 않는 PR 은 대시보드 검사를 거치지 않는다. 서버 이름을 바꾸는 층은 대시보드 갈래도 같이 고치므로(§4.2) 걸린다. 나머지를 걸지는 §9-2 다.

### 5.3 대시보드 하네스

- vitest 에서 Lanes 와 Pulse 가 거는 읽기를 그대로 건다. 화면마다 따로 돈다.
- 관찰자 흐름은 가짜다. 2번 칸의 프레임을 가짜 시계로 정해진 시각에 넣는다. 늦춤 창도 가짜 시계로 돈다.
- GraphQL 전송도 가짜다.
  - 요청마다 operation 이름을 적는다.
  - 답은 읽기 모델마다 판 번호(revision)로 만든다. 3번 칸에 그 읽기가 있으면 판 번호가 오른다.
  - ETag 는 판 번호다. `If-None-Match` 가 같으면 304 로 답하고 센다. 서버가 본문 digest 로 ETag 를 만드는 판정과 같다(`server_routes_http_pages.ml:999-1002`).
  - 가짜 전송은 시각 칸(§2.2)을 만들지 않는다. 시각 칸을 다루는 꼴(때맞춘 알림, 화면 셈, 주기 읽기)은 층마다 따로 시험한다. 예: 경로 휴식의 해제 시각 알림, Pulse 비용 창의 TTL 읽기(§3.3). `waitingSec` 의 효과는 §5.6 의 운영 확인이 본다.
- 하네스가 세는 것:
  - 읽기별 GraphQL GET 수(마운트 때 첫 읽기는 뺀다)
  - 그중 304 수
  - 놓친 갱신 수: 3번 칸에 있는데 다음 단계 전까지 요청이 없는 경우
  - 아낀 서버 질의 수: main 에서 잰 GET 수에서 바뀐 뒤 GET 수를 뺀 값. GET 하나가 서버 질의 한 번이다(§1.2).
- main 기준값을 얻는 법: L1 의 첫 PR 이 하네스와 fixture 를, 그 위에 쌓은 둘째 PR 이 ③④⑤ 의 계산 시험(§5.2)을 더한다. 둘 다 동작을 바꾸지 않는다. 첫 PR 에서 잰 수가 기대값의 시작이다.

### 5.4 각본

- **S0 유휴 1분**: 다섯 읽기의 답을 바꾸는 단계가 하나도 없다. 담는 것:
  - turn 미리보기, 채팅 추가, 도구 호출, agent core 사건, telemetry 표본
  - memory journal 추가, 비동기 요청 변경
  - 도구 승인 모드 변경, Gate 규칙 변경, Keeper 물음 변경
  - 케이블 줄을 받은 Keeper `k2`(구성원이 아님)의 사건 대기열에 케이블 줄이 아닌 줄이 들어오고, 운영자가 그 줄을 취소한다(`keeper_registry_event_queue.ml:814-827`). turn 없이 빼야 ⑤ 가 바뀌지 않는다(아래 S1 의 짝)
  - Board 변경(Pulse 의 다른 자원)
  - 답이 같은 Shell 재빌드
- **S1 바쁜 1분**: 읽기마다 답을 바꾸는 단계가 정해진 수만큼 있다. 예:
  - 도구 승인 대기 변경 둘(③)
  - Gate 대기열 등록 하나와 결정 하나(④). 결정은 구성원 `k1` 의 대기열에 답 줄을 넣어, 다음 tick 에 turn 이 열릴 `k1` 의 램프를 BUSY 로 바꾼다(①).
  - 디스크 단계 변경 하나(②)
  - 구성원 램프 변경 둘(①, 그 Keeper 의 행도 바뀌므로 ⑤)
  - 케이블이 `k2` 의 대기열에 줄을 넣는다(①). 라우팅만 알린다(§3.8). S0 의 짝과 같은 Keeper 다.
  - `k2` 의 turn 이 그 줄을 가져간다(①, ⑤). turn 은 Keeper 행도 바꾼다(`keeper_owner.ml:658-665`, ⑤ 가 고르는 칸 `pulse-data.ts:324-412`).
  - 케이블이 `k2` 에 줄을 하나 더 넣는다(①). 이제 `k2` 는 감시의 기준이 있다. 라우팅만 알린다.
  - 운영자가 그 줄을 취소한다(①). turn 없이 빠지므로 ⑤ 는 그대로다. S0 의 짝과 같은 길이고, 케이블 줄인지만 다르다.
  - passage 날 파일 하나가 지워진다(①). 이 단계는 L6 의 서버 3 PR 이 더한다. 그 전의 main 은 이 변경을 놓치므로(§2.2) T5 가 0 일 수 없다.
  - 구성원이 아닌 Keeper 의 행 변경 셋(⑤)
  - 답이 바뀐 Shell 재빌드 하나
  - 같은 읽기를 바꾸는 단계 사이는 늦춤 창보다 넓게 둔다. 그래야 기대 GET 수가 하나로 정해진다.
- S0 과 S1 의 취소 단계는 짝이다. 같은 Keeper 의 대기열에서 운영자 취소로 줄 하나가 빠진다. 케이블 줄이면 ① 이 바뀌고 아니면 바뀌지 않는다. turn 없이 빼므로 ⑤ 는 둘 다 그대로다. 하네스와 서버가 둘을 가르는지 본다. 이 짝이 S0 에 있어야 「S0 은 다섯 읽기의 답을 바꾸지 않는다」는 정의가 지켜진다.
- **S2 끊김**: S1 가운데에 둘을 넣는다.
  - 전송 손실(`eof`) 한 번과 그 뒤 다시 연결.
  - replay gap 한 번. `resumed-after-gap` handshake 와 `replay_gap` 프레임이다(§2.5). 이 틈 동안 케이블이 `k2` 에 줄을 하나 넣고(①), `k2` 의 turn 이 그 줄을 가져간다(①, ⑤).

### 5.5 목표

모든 목표는 하네스에서 확인한다. 값은 S0·S1·S2 에 대해 정확한 수다.

| 목표 | 각본 | 값 | 닿는 층 |
|---|---|---|---|
| T1 Lanes 유휴 1분 GET (다섯 읽기, 마운트 읽기 제외) | S0 | 0 | L6 |
| T2 Pulse 유휴 1분 GET (다섯 읽기 중 Pulse 에 있는 ②③④⑤) | S0 | 0 | L4 |
| T3 다섯 읽기의 304 수 | S0, S1 | 0 | L6 |
| T4 읽기별 GET 수 | S1 | 3번 칸에서 그 읽기가 나온 단계 수와 같다 | L6 |
| T5 놓친 갱신 | S0, S1, S2 | 0 | 모든 층 |
| T6 S2 의 끊김 둘 각각에 마운트된 읽기의 GET | S2 | 읽기마다 정확히 1 | L1. 흐름 탭의 ① 은 L6 |
| T7 아낀 서버 질의 수 | S0, S1 | 읽기별로 기준값 대비 수를 적는다 | 층마다 PR 본문 |

T6 의 흐름 탭 ①:

- 흐름 탭은 다시 연결과 틈 listener 에서 카드를 다시 읽고 패치 목록을 묻는다(`workflows-tab.ts:729-730`, `:698-710`).
- 그 물음은 ① 의 읽기 함수로 간다. 읽는 중이면 끝난 뒤 한 번 더 읽는다(`workflows-tab.ts:494-509`, `patchbay-live.ts:102-110`).
- 그래서 L1~L5 에서 흐름 탭의 ① 은 끊김 한 번에 두 번 넘게 읽는다. `followReads` 의 읽기와 카드 연동의 읽기다. L1 은 패치베이 읽기의 틈 listener 를 걷어 이 수를 줄인다. 하네스 실측은 전송 손실 3→2, replay gap 5→3 이다. L6 이 카드 연동을 걷을 때 1 이 된다.

층별로 S0 에서 0 이 되는 읽기:

| 층 | 0 이 되는 것 | 남는 것 |
|---|---|---|
| L1 | ⑤ 의 다른 자원·TTL 읽기, ③④⑤ 의 날 사건 별칭 읽기 | `gate`·`keeper_composite`·`runtime_resolved` 로 오는 읽기, ① 의 카드 연동 |
| L2 | ③④ | ②, ⑤ 의 `keeper_composite`, ① |
| L3 | ⑤ | ②, ① |
| L4 | ② | ① |
| L5 | 다섯 읽기 밖의 Shell 읽기 | ① |
| L6 | ① | 없음 |

CI 에 거는 것과 PR 본문에만 적는 것을 나눈다.

- T5 와 T6 은 기능 고장과 바로 이어진다. CI 시험으로 건다.
- T1~T4 는 단계마다 「알림 X 에 읽기 Y 를 보내지 않는다/보낸다」는 단언의 합이다. 화면이 보낸 요청을 보는 시험이라 CI 에 건다(`docs/constitution.xml:343` 과 같은 기준). 기대값은 main 의 지금 수에서 시작하고, 층마다 그 층이 바꾸는 단계의 기대값만 고친다(§5.2 의 3).
- T7 은 비교한 수다. 시험으로 걸지 않고 PR 본문 표로 적는다(`docs/constitution.xml:341`, `:466`).

### 5.6 운영 확인

- 설치 뒤 브라우저로 같은 다섯 읽기를 다시 잰다(`docs/constitution.xml:246`).
- 목표: 열린 승인이 없는 유휴 화면에서 다섯 읽기의 304 가 0 이다. 열린 승인이 있으면 대기열 읽기는 `waitingSec` 때문에 200 이다(§1.3). 그때도 읽기 수는 그 읽기를 부르는 알림 수와 같다.
- 설치 뒤 다시 잰 운영 수는 공개 저장소와 PR 에 적지 않는다. 확인 결과는 운영자에게 따로 알린다. 운영 수는 §1.1 의 표만 예외다.

## 6. 고르지 않은 길

### 6.1 대안 B — 대시보드의 문자열 표만 고친다

서버는 그대로 둔다. 대시보드가 지금 사건 이름으로 의존을 다시 적는다. 예를 들어 승인은 그 Keeper 의 `keeper_tool_approval_waits_changed` 에만, 대기열은 `approval:*` 나 승인 종류 대기열 변경에만 다시 읽는다. TUI RFC 가 이 꼴로 TUI 를 고쳤다(`docs/rfc/RFC-tui-rereads-what-the-notice-names.md`).

장점:

- 가장 작다. 서버와 TUI 를 건드리지 않는다.
- 읽기 하나를 PR 하나로 고칠 수 있다.

단점:

- typed 알림이 이미 있는데 문자열 분류기를 키운다. 헌장이 금한다(`docs/constitution.xml:200-204`, `:388-392`). 워크어라운드 거부 기준의 「문자열 분류기 보강」에 걸린다.
- 어느 날 사건이 어느 저장소를 바꾸는지를 대시보드가 서버 코드에서 베껴 와야 한다. 그 지식은 wire 를 건너 검사되지 않는다.
- `runtime_resolved` 와 `gate` 는 거칠게 남는다. ② 를 못 고친다. 디스크 읽기를 `host_disk` 로 바꾸면 Shell 을 다시 만들기 전의 값을 읽는다(§3.6).
- 다리가 버리는 날 사건이 있어(§2.3) 문자열 표가 다시 죽은 키를 만든다.

그래서 B 는 고르지 않는다. 다만 L1 이 B 의 좋은 점을 가져온다. 서버를 고치지 않고 먼저 착지한다.

### 6.2 대안 C — 304 를 싸게 만든다

서버 응답 캐시의 판 번호(stamp)를 다섯 읽기로 넓힌다. 질의 전에 `If-None-Match` 에 답한다. 지금 캐시는 루트 필드 넷만 받는다(`lib/graphql_api.ml:19182-19190`).

장점:

- 대시보드를 고치지 않는다.
- 304 하나가 질의 한 번 대신 판 번호 비교 한 번이 된다.

단점:

- 요청 수는 그대로다. 띄워 둔 화면은 계속 묻는다.
- 판 번호가 입력을 하나라도 빠뜨리면 서버가 바뀐 답에 304 를 준다. 화면이 조용히 낡는다.
  - `waitingSec` 는 시각에서 나온다(§1.3).
  - Keeper 행과 램프는 여러 저장소와 레지스트리 원자값을 읽는다(§2.2 ⑤, §4.6).
- durable truth 가 필요로 하지 않는 판 상태를 읽기 모델마다 더한다.
- 잘못된 알림-읽기 짝을 캐시로 가린다. 워크어라운드 거부 기준의 「원인을 고치지 않는 dedup」에 걸린다.

그래서 C 는 고르지 않는다. A 뒤에도 304 계산 비용이 재서 크게 나오면 그때 다시 본다.

### 6.3 케이블 줄 감시의 다른 꼴 — 커밋 자리에서 뺀 줄을 모은다

대기열 커밋이 뺀 줄을 커밋 자리에서 모아 두고, 감시가 그 줄만 `waiting` 으로 케이블 줄인지 묻는다.

- 장점: 기록 전체를 읽지 않는다. 메모리는 아직 안 본 뺀 줄만큼이다. 재시작과 패널 fork 의 추가 알림이 없다.
- 단점: `lib/keeper` 에 뺀 줄을 싣는 구독을 새로 연다. 쓰는 쪽을 막지 않는 버퍼가 필요하다. 지금의 칸은 이 프로세스에 등록된 Keeper 에만 있다(`lib/keeper/keeper_event_queue_cells.mli:26-30`). passage 줄을 적기 전에 빠진 줄은 라우팅 알림이 덮는다는 논리(§3.8)에 기댄다.

그래서 고르지 않는다. 모음(§3.8)은 계산하는 때의 상태만으로 빠진 줄을 안다.

## 7. 범위 밖

- **코드에 박힌 시간 값.** 운영 값은 TOML 로 옮긴다는 규칙과 성공 기준 「모든 설정을 직접 할 수 있고 TOML 이 올바르게 반영된다」(`docs/constitution.xml:245`)를 따르는 다음 일로 둔다.
  - 서버: 알림 간격 1초(`lib/server/server_observation_retry.ml:1`, 쓰는 곳 `server_dashboard_snapshot_sources.ml:211-215`), Tools 3초·Telemetry 5초(`server_dashboard_snapshot_sources.ml:209-210`).
  - 서버: 디스크 TTL 기본 30초와 환경변수 `MASC_KEEPER_DISK_SNAPSHOT_TTL_SEC`(`lib/keeper_runtime/keeper_disk_pressure.ml:148-151`). 환경변수 남용 조항에도 걸린다(`docs/constitution.xml:416-420`).
  - 대시보드: 늦춤 250·350·450ms(`workflows-tab.ts:709`, `shell-state.ts:1821`, `pulse/index.ts:336`), Pulse TTL 12·15·30초(`pulse-data.ts:1529-1548`).
  - A 뒤에는 알림 하나가 변경 하나라서 늦춤과 TTL 이 필요 없을 수 있다. 헌장은 「없어도 되는 타임아웃은 제거한다」고 한다(`docs/constitution.xml:394-401`). 옮기기 전에 지울 수 있는지부터 본다.
- **서버 Keeper 목록 캐시.** 변경이 이 캐시를 늘 비우지 않아서 Pulse 가 `fresh: true` 로 읽는다(`pulse-data.ts:676-678`). 알림과 캐시가 어긋나는 다른 문제다. 이 RFC 는 `fresh: true` 를 그대로 둔다.
- **Shell 을 다시 만드는 횟수.** L5 는 알림만 사실대로 만든다.
- **시각 칸의 다른 꼴.** Pulse 의 비용 창·24시간 지표·candle 요약은 지금 동작(TTL 이 지난 뒤 다음 알림 때 읽기)을 남긴다(§3.3). ⑤ 의 `next_action` 과 KPI 대체값은 다음 행 알림까지 남는다(§3.5). Shell 의 24시간 칸은 L5 의 비교에서 「다르다」로 남는다(§3.7). 둘을 때맞춘 알림이나 화면 셈으로 옮기는 일은 다음 일이다. `waitingSec` 만 §9-6 에서 묻는다.
- **행을 바꾸고 알리지 않는 쪽.** 원격 lane 의 standing 과 선언 쓰기는 행을 바꾸지만 행 알림을 내지 않는다(§3.5). 바꾸는 쪽이 `keeper_row_changed`(선언이면 `keeper_roster_changed`)를 내게 하면 넷 중 둘이 닫힌다. standing 은 blocker 요약이 바뀔 때만, 선언은 행 목록이 바뀔 때만 내는 것이 맞는지 따로 정한다.
- **candle 원장의 행 알림.** 원장 쓰기는 건드린 Keeper 의 `keeper_row_changed` 를 낸다(§3.5). L3 뒤 ⑤ 는 잔액을 고르지 않으므로 이 알림 뒤 ⑤ 의 요청은 304 로 끝난다. 잔액을 읽는 쪽이 dataset `candle_ledger` 를 따르게 하고 이 행 알림을 걷는 일은 다음 일이다.
- **Keeper 합성 관찰의 wake 표시.** 이 관찰도 `fiber_wakeup` 을 보여 준다(`lib/keeper/keeper_composite_observer.ml:368`, `:531`). §4.6 과 같은 빈칸이 있지만 다섯 읽기 밖이다.
- **알림 뒤 읽기의 요청 합치기.** 알림 뒤 읽기가 알림 전 요청의 답을 받는 일(§4.9). transport 의 열쇠를 바꾸는 일이라 이 RFC 의 층과 따로 한다.
- **Pulse Keepers 를 한 행만 다시 읽기.** 알림이 Keeper scope 를 가지므로 할 수 있다(TUI RFC 의 꼴). 이 RFC 는 목록 전체를 다시 읽는다.
- **TUI 의 낡음 표시와 초기화 나누기.** TUI store 마다 `mark_stale_all` 이 둘을 함께 한다. 표시만 하는 함수를 나누면 빌드가 다른 동안의 빈자리 둘(§4.5)이 닫힌다. store 아홉 곳을 바꾸는 일이라 따로 한다.

## 8. 헌장 대조

| 조항 | 이 RFC 가 하는 것 |
|---|---|
| `closed_sum_over_string` (`docs/constitution.xml:200-204`) | 알림 이름은 서버 ATD 열거형이다. 대시보드는 wire 이름을 `readNotice` 한 곳에서 읽어 닫힌 합타입(`NoticeReading`, 읽기 이름 `ServerRead`)으로 바꾼다. 그 뒤로는 문자열을 비교하지 않는다. 표의 이름은 시험이 ATD 와 같게 둔다(§4.2). 틈의 이유는 가르지 않는다(§3.3). |
| `strict_parse_no_default` (`:206-210`) | 모르는 이름은 `unknown_name` 이다. 기본 이름으로 바꾸지 않는다. 기록을 남기고 다시 읽는다(§4.5). 케이블 줄 감시는 못 읽은 대기열을 빈 대기열로 보지 않는다(§3.8). |
| `failure_keeps_evidence` (`:222-225`) | 게시나 알림이 실패하면 비교 기준을 비우고, 다음 계산이 다시 알린다(L5, L6, §4.7). |
| 성공 기준 서버 퍼포먼스 (`:243`) | 이 RFC 의 동기다(§1.4). |
| 성공 기준 TOML (`:245`) | 시간 값은 다음 일로 둔다(§7). 새 시간 값을 더하지 않는다. |
| 성공 기준 Browser 실측 (`:246`) | §5.6. |
| `types` (`:287-289`) | 알림·scope·디코드 결과를 합타입으로 둔다. |
| `abstraction` (`:290`) | 풀이 함수 `readNotice` 하나와 구독 함수 `followReads` 하나만 둔다. 코드 생성기는 들이지 않는다(§4.2). |
| `facade` (`:291-293`) | `followReads` 는 다른 facade 를 부르지 않는다. 화면마다 단 구독 셋을 대신한다. 인증·키 파일 모듈은 알림 모듈을 부르지 않고 구독을 연다(§3.7). |
| `work_unit`, `merge` (`:301-322`, `:361-365`) | 층마다 짧은 native stack 으로 착지한다(§3.2). |
| `build_and_ci` (`:326-329`, `:336`, `:341`, `:343`, `:345`) | 대시보드 검사의 경로 조건을 따른다. PR 마다 도는 검사를 늘리지 않는다. fixture 를 `dashboard/` 아래에 두어 바뀐 파일을 import 하는 시험만 돈다. 로컬 전체 빌드를 요구하지 않는다. 비교 수는 시험으로 걸지 않는다. 시험은 단계마다 보낸 요청을 본다. 정답 칸은 계산으로 보고, 칸이 바뀐 것만 보는 검사는 두지 않는다(§5.2). OCaml 계산 시험은 PR CI 에 더하지 않고, 층 PR 의 Evidence 에 대상 실행 결과를 적는다. |
| `string_matching` (`:388-392`) | 별칭 표와 문자열 추출을 지운다(L7). |
| `budget_gate` (`:394-401`) | 시간 값을 더하지 않는다. 늦춤은 지울 수 있는지 본다(§7). |
| `env_var_sprawl` (`:416-420`) | 디스크 TTL 환경변수는 §7 의 다음 일이다. |
| `legacy_residue` (`:422-429`) | 이름은 hard cut 이다. 호환 reader 를 두지 않는다. 죽은 키, 늘 거짓인 원자값, 읽는 곳 없는 Shell `disk_observation` 을 지운다. |
| `gates` (`:433-438`) | 새 게이트가 없다. 알림은 확인·순서·재시도 의무를 만들지 않는다. |
| `cost_and_observability` (`:448-451`) | 돈이 아니라 서버 시간을 다룬다. 관측은 줄이지 않는다. |
| `testing` (`:454-459`) | 화면이 보낸 요청을 본다. 옛 별칭 시험은 지운다. |
| `evidence` (`:463-468`) | fixture 만 저장소에 둔다. 수는 PR 본문과 CI artifact 에 둔다. |

## 9. 열린 질문

운영자가 정할 것만 남긴다. 코드가 답한 것은 본문에 옮겼다. 운영자가 답한 것은 그 자리에 답을 적는다.

1. **레지스트리 원자값(§4.6).** (가) 프로세스 안 신호, (나) 마지막 입력까지만 맞다고 받아들임, (다) 박자 잠 `telemetry` 커밋마다 다시 계산 중 무엇인가. 권고는 (가)다. 신호 자리는 스무 곳이다. 답: (가).
2. **이름 맞춤 시험과 CI(§4.2, §5.2).** 대시보드 시험이 ATD 를 읽을까, GraphQL enum 으로 내보내 Relay 가 타입을 만들게 할까. 권고는 ATD 를 읽는 시험이다. 답: ATD 를 읽는 시험이다. 아래는 PR 마다 도는 검사를 바꾸는 일이라 운영자가 정한다(`docs/constitution.xml:329`). 아래 넷은 아직 답하지 않았다.
   - 대시보드 검사의 경로 조건에 `lib/sse_event/sse_event.atd` 와 `lib/server/server_dashboard_observation_broadcast.ml` 을 넣을까.
   - 대시보드 검사를 필수로 할까(`pr-type-check.yml:41-43`).
   - 이름 맞춤 시험과 하네스를 출시 전 검사 목록(`full-check.yml:113-124`)에 넣을까.
   - 층 PR 의 Evidence 규칙(§5.2)을 L7 뒤에 이 읽기를 건드리는 PR 에도 걸까.
3. **빌드가 다른 탭과 TUI(§4.5).** handshake 에서 빌드가 다르면 안내만 할까, 바로 다시 불러올까. TUI 는 안내만 할까, 다시 띄우라고 할까. 답: 둘 다 안내만 한다.
4. **알림 실패(§4.7).** broadcast 가 예외를 던진 알림을 모든 관찰자에게 틈으로 알릴까. 답: 알린다. 알리는 길은 §4.7 에 있다.
5. **이름 묶음(§3.4).** 규칙과 두 모드를 `gate_policy` 하나로 묶을까. TUI Gate 질의는 셋을 한 번에 읽는다(`dashboard_gate_graphql_query.ml:8`). 권고는 하나다. 답: 하나로 묶는다.
6. **`waitingSec`(§1.3, §2.2 ④).** 서버가 요청 시각만 주고 화면이 기다린 시간을 셀까. 대시보드는 `requestedAt` 을 이미 고른다. 그러면 열린 승인이 있어도 대기열 읽기가 304 가 될 수 있다. TUI 질의는 `waitingSec` 만 고르므로 함께 바뀐다.
7. **L3 의 자리.** `keeper_composite` 를 `keeper_row` 로 바꾸고 좁히는 층을 이 RFC 에 둘까, 다른 RFC 로 뺄까. 권고는 둔다. 빼면 ⑤ 의 어긋남이 남는다. 답: 이 RFC 에 둔다.
8. **정답 칸을 바꾸는 PR(§5.2).** 정답 칸을 바꾸는 PR 은 fixture·RFC 밖의 `lib/`·`dashboard/src` 파일을 함께 바꾸지 못하게 기계로 막을까. PR 마다 도는 검사를 바꾸는 일이라 운영자가 정한다(`docs/constitution.xml:329`). 정하기 전까지는 리뷰가 지킨다. 칸을 바꾸는 PR 은 본문에 바뀐 칸과 이유를 적는다.
9. **계정 목록 알림의 scope(§3.7).** `providerAccounts` 는 부른 사람의 목록인데, 알림 scope 에는 사람이 없다(`lib/sse_event/sse_event.atd:49-54`).
   - (가) Workspace 이름으로, 내용 없이 낸다. 모든 브라우저가 자기 목록을 다시 읽는다. 누구의 계정인지는 실리지 않고, 어느 계정이 바뀐 때만 모두에게 보인다.
   - (나) 사람 scope 를 더한다. 다리가 그 사람의 세션에만 보낸다. 다리는 부른 사람의 principal 을 이미 안다(`server_account_dashboard_bridge.ml:36-37`). ATD 갈래 하나와 다리의 판정 하나가 는다.
   - 권고는 (가)다. 계정 변경은 드물고, 다시 읽는 것은 각자의 목록 하나다. 바뀐 때가 남에게 보이는 것이 받아들일 수 없으면 (나)다. 답: (가).
