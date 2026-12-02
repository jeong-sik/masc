---
rfc: "mega-corporation-decision-farm"
title: "MASC 를 멀티·메가 코퍼레이션 에이전트 의사결정 Farm 으로 격상한다"
status: Draft
created: 2026-11-30
updated: 2026-11-30
author: vincent
related: ["goal-candle-ledger", "keeper-reaction-and-queue"]
---

# RFC: MASC 를 멀티·메가 코퍼레이션 에이전트 의사결정 Farm 으로 격상한다

> *"코드 줄 수가 `1,368,333` 줄인데 `Candle` 원장에 기록된 실제 지급(`Paid`)이 역사상 단 1건이라면, 우리는 중앙은행 건물을 대리석으로 지어놓고 구내식당 식권 한 장만 찍은 셈이다."*

이 문서는 MASC(`v0.83.17`, OCaml `5.5.2`, Dune `3.22`)의 현행 코드베이스와 실제 운영 런타임을 **적대적으로 감사(Adversarial Audit)** 하고, 일반적인 코딩 에이전트 하네스를 아득히 넘어 **복수 법인(Multiple Corporations) 및 메가 코퍼레이션(Mega-Corporation) 수준의 자율 의사결정 Farm** 으로 진화시키기 위한 마스터 아키텍처와 단계별 구현 규약을 정의한다.

- **적용 차원**: `Horizon {N, N+1, N+2, N+3, ..., N+M} x K Keepers x Q Priority-Coalesced Queues x P Proactive Loops`
- **표기 규약**: **[사실]** 은 저장소 코드와 라이브 런타임 텔레메트리에서 직접 채증한 수치이며, **[제안]** 은 이 RFC 와 동반 구현 스택이 도입하는 결정론적 설계다.

## 1. 적대적 감사 (Adversarial Audit): 현행 MASC 의 12대 구조적 병목

현행 MASC 는 타입 안전성(`-w +4+32+69 -warn-error +a`)과 불변식 문화(`docs/constitution.xml`)라는 훌륭한 골격을 갖추었으나, 메가 코퍼레이션 규모의 의사결정 Farm 으로 확장하는 순간 아래 12가지 병목에서 즉시 파산한다.

| # | 감사 영역 | 실증 채증 결과 ([사실]) | 메가 코퍼레이션 확장 시 파산 양상 |
|---|---|---|---|
| 1 | **주의력 파산과 큐 부패** | 라이브 `masc_keeper_waiting_inventory` 실측: `31`개 Keeper 중 `22`개 대기, 총 `276`건(`event_queue_pending` `216` + `schedule_waiting` `60`). 최장 적체 `5,402,550초`(**62.5일**, 일시정지된 `gayo-yoga-leader` `27`건). 활성 Keeper `goo-yang-bong` 에 동일 토픽 `"Board 알림 대기 (즉시)"` 등 **`61`건** 중복 적체. `task-1664` 기준 `sangsu` 는 `13`일간 `205`건 방치, `drain_owner_absent_pending_result` 의 프로덕션 호출자는 **0곳**이다. | `RFC-keeper-reaction-and-queue` 의 `Now / At_tick / Carry` 만으로는 깨우는 시각만 늦출 뿐, 한 턴에 실리는 동일 토픽 알림 `61`건을 무손실 요약(Digest Coalescing)하지 못해 문맥 창(Context RAM)이 알림 쓰레기로 채워진다. |
| 2 | **동기-비동기-스토리지-잠금 비정형성** | `lib/keeper/keeper_event_queue_cells.mli`, `keeper_msg_async_locks.mli`, `goal_store.mli` 주석으로만 잠금 순서를 설명한다(`Goal -> backlog -> links -> ledger`). 컴파일 타임 잠금 계층 증명이 없다. | 다수 법인·다수 Keeper 가 교차 위임과 자산 결제를 동시에 수행하면 Eio fiber 간 잠금 역전(Lock-Order Inversion)이나 `Stable_lock_contended` 재시도 폭풍이 발생한다. |
| 3 | **극단적 파일 I/O 증폭** | 라이브 `task-1650`: Codex 재개 경로가 전체 이력을 매번 직렬화해 하루 **`23.9 GB/day`** 를 쓰면서도 모델 입력에는 닿지 않는다. `task-1651`: TUI `next-request` 예측이 호출마다 **최대 `83 MB` 체크포인트 전체**를 읽고 주석화한다. `docs/PROMPT-MAP.md` 실측: 단일 턴 프롬프트 중 도구 스키마가 `66,271 B`(`43.4%`), 기억 회상이 `40,761 B`(`26.7%`)를 차지한다. | 수백 명의 Keeper 가 초 단위로 턴을 돌면 NVMe IOPS 와 파일 디스크립터(`nofile`)가 추론보다 먼저 고갈된다. JSONL 전체 재스캔 구조는 이차 시간 I/O 벽에 막힌다. |
| 4 | **거대 단일 파일(God-Files)과 하드코딩 문자열** | 전체 `.ml` 코드 `1,368,333` 줄 중 `lib/masc_tui/store/update_nav.ml`(`14,703`줄), `update_http.ml`(`11,605`줄), `update_actions.ml`(`9,924`줄), `screen_runtime.ml`(`8,087`줄), `wire_runtime.ml`(`7,674`줄), `lane_addon_runtime.ml`(`5,283`줄), `keeper_turn_driver_try_provider.ml`(`4,955`줄) 등 거대 파일에 UI 카피·프롬프트 조각·프로토콜 분기가 혼재한다. | 에이전트가 자기 코드를 수정할 때 단일 파일 읽기에만 수만 토큰을 소모하며, 다국어·세계관 교체가 코드 재컴파일에 묶인다. |
| 5 | **RemoteSSH 단일 테넌트 충돌 & 샌드박스 부채** | 원격 SSH 부트스트랩 모듈이 원격 기기의 단일 공유 바이너리·설정 경로를 덮어쓴다. `docs/MICROVM-REMOTE-RUNBOOK.md` 기준 `microsandbox`(`msb 0.6.16`)는 `microvm_constraint_unexpressible` 로 막혀 있고, `dos-machine`·`msx-machine`·`vst-phrase`·`keeper-librarian` 은 여전히 **Docker** 위에서 돈다. | 복수 개발자·복수 법인이 한 대의 고성능 리눅스 빌드 서버에 RemoteSSH 로 붙는 순간 서로의 `shim` 바이너리와 허용 루트 설정을 파괴한다. |
| 6 | **Add-on Lane 폴링 낭비와 정적 결합** | 라이브 `masc_lane_inspect` 실측: `wkbl-pbp` 가 변경 없는 소스를 **`28,029`회** 재조회(`unchanged_source_refreshes`)했고, `keeper-librarian` 은 `8,429`회 `coalesced_wakes` 끝에 `failed`(`previous_process`) 상태로 멈춰 있다. 새 내장 Lane 하나를 추가할 때마다 `Standalone_lane.t`, 서버, TUI, 대시보드 TS 파일 7곳 이상을 동시 수정해야 한다(`RFC-goal-candle-ledger` 2절). | 법인별 특수 분석기·시장 조성기·음악 DSP 레인을 무중단 플러그인으로 붙일 수 없다. |
| 7 | **System-1 단일 장애점과 관측 오염** | `task-1667`: System-1 트리아지 엔진(`Jev`)이 하루 **`121`회** 실패(`503`/`529`/타임아웃/`PROTOCOL_ERROR`)했으나 대체 후보 슬롯이 없다. `task-1656`: 종료 텔레메트리가 실제 모델 ID 대신 상수 `"runtime"` 을 하루 **`3,357`줄** 기록해 비용·성능 통계를 오염시킨다. | 빠른 직관(System-1)이 죽으면 느린 숙고(System-2)까지 눈이 멀거나 모든 잡일마다 고비용 프론티어 모델을 깨우게 된다. |
| 8 | **장난감 수준에 머문 Candle 경제** | `docs/constitution.xml` 과 `docs/spec/candle-requirements.md`(`CND-DOM-04`)가 Candle 사용처를 **초상화 장신구 18종** 으로 못 박았다. 실제 원장 역사를 통틀어 `Paid` 는 단 `1`건뿐이며, 법인 대차대조표·자본금·에스크로·주식 호가창·배당이 전무하다. | 복수 코퍼레이션이 자본 효율성(ROI)과 주가 신호로 의사결정을 경쟁·검증할 수 없다. |
| 9 | **평면 이벤트 로그에 갇힌 기억 구조** | `lib/activity_graph/activity_graph_types.mli` 는 이름은 그래프이나 실제로는 `(seq, actor, subject, payload)` 평면 JSONL 배열이다. 인과 간선, 유효 시각 구간(Bi-temporality), 반증 계보가 없다. | Keeper 수십 명이 수개월간 축적한 사실이 충돌할 때 어느 시점의 어떤 근거가 최신 진실인지 즉시 역추적할 수 없다. |
| 10 | **세계관 번들의 반쪽 이식성** | `lib/world_configuration/world_configuration_bundle.mli` 는 `runtime.toml`, `overrides`, `keepers/*.toml` 만 묶는다. 법인 정관, `candle.toml`, `lane-addons`, `skills`, `wiki` 스키마가 빠져 세계관 통째 Export/Import 가 불가능하다. | 성공적인 코퍼레이션 세계관(조직도+규범+스킬+경제 정책)을 스냅샷 떠서 다른 클러스터나 시뮬레이션 리그로 복제할 수 없다. |
| 11 | **TUI 와 크리에이티브 도구의 단절** | `tools/alphatex/` 아래에 훌륭한 Node/Swift 음악 도구(`sequencer-tui.mjs`, `arrangement-tui.mjs`, CoreMIDI/UMP)가 존재하지만 `masc-tui` 의 Elm 상태 루프 및 `/slash` 키맵과 분리된 별도 `:colon` 서브프로세스로 돈다. | 개발자가 TUI 안에서 에이전트 오케스트레이션과 DAW 시퀀서·MIDI·Guitar Tab(`alphaTex`) 작업을 단일 조작 문법으로 오갈 수 없다. |
| 12 | **인간 위주 CI 병목과 리뷰어 폭주** | 병합 워커 워크플로 표본 `60`회 중 `48`회가 빈손 대기였고 실패 `12`건 중 `6`건이 GitHub API 레이트 리밋이었다. `6`명 이상의 리뷰어 Keeper 가 5~15분 주기로 PR 목록을 중복 폴링한다. | 에이전트 코퍼레이션의 생산 속도를 외부 CI 큐와 API 쿼터가 스스로 목 조른다. |

## 2. 철학적·학술적 기반: 구체적 진실과 증명된 연구, 그리고 안드(Andrej Karpathy)의 통찰

추측성 엔지니어링을 배제하고 모든 하위 설계를 검증된 연구와 [Andrej Karpathy](https://karpathy.ai/)의 시스템 통찰 위에 세운다.

1. **LLM OS 와 문맥 창 = 유한한 워킹 RAM**: [Andrej Karpathy](https://karpathy.ai/)가 제시하고 [Towards an Agent Operating System](https://arxiv.org/html/2607.25076v1) 및 [LLM OS 커널 연구](https://arxiv.org/html/2406.17809v2)가 정식화했듯, LLM 은 CPU 이고 Context Window 는 극도로 비싸고 유한한 **L1/RAM 페이지**다. `PROMPT-MAP.md` 에서 드러난 도구 스키마 `43.4%` 점유는 OS 커널이 사용자 프로세스 메모리의 절반을 시스템 콜 테이블로 낭비하는 것과 같다. 따라서 모든 자원(도구, 기억, 알림)은 **Demand Paging** 과 **Salience Coalescing** 을 거쳐 페이지 인(Page-in)되어야 한다.
2. **System 1 / System 2 와 "생각하기 위한 토큰(Tokens to Think)"**: [Karpathy 의 State of GPT 강연](https://cedricchee.com/blog/karpathy-state-of-gpt-presentation/) 및 [Tree of Thoughts (Yao et al., NeurIPS 2023)](https://arxiv.org/abs/2305.10601)가 증명했듯, 트랜스포머는 단일 순방향 패스에 과도한 도약을 강요받으면 환각한다. 저지연 상태 분류·살리언스 필터링·라우팅은 경량 결정론/소형 슬롯(**System-1**)이 전담하고, 전략 수립·반증 탐색·자본 배분은 다중 분기 탐색과 Fusion 심의(**System-2**)가 전담해야 한다. 또한 [들쭉날쭉한 지능(Jagged Intelligence)](https://arxiv.org/html/2504.10405v1)을 보완하기 위해 산술·회계·잠금 순서는 100% OCaml/Zarith 정적 코어가 집행한다.
3. **기억의 컴파일 (`Raw Sources -> Wiki -> Schema`) 과 양시성 그래프**: [Karpathy 의 LLM Wiki 아키텍처](https://aaif.io/blog/karpathys-llm-wiki-as-agent-memory)는 원시 로그를 매번 검색(RAG)하는 대신 백그라운드 큐레이터가 구조화된 위키와 스키마로 지속 컴파일할 것을 요구한다. 여기에 [Stanford Generative Agents (Park et al., 2023)](https://arxiv.org/abs/2304.03442)의 `Recency x Importance x Relevance` 반성 루프와 [Zep / Graphiti 양시성(Bi-Temporal) 지식 그래프 (2025)](https://arxiv.org/abs/2501.13956)의 `(t_valid, t_invalid, t_created, t_expired)` 간선 모델을 결합해 모순 없는 시간 맥락을 보장한다.
4. **이중 원장(Two-Ledger) 가상 기업 경제**: [Virtual Agent Economies (Tomasev et al., 2025)](https://arxiv.org/abs/2509.10147), 하이에크적 가격 신호를 활용한 [Economy of Minds](https://arxiv.org/html/2606.02859v2), 그리고 멀티에이전트 트랜잭션 원가 회계를 정립한 [The Two-Ledger Model](https://arxiv.org/abs/2611.06989) 및 [Token Economics](https://arxiv.org/abs/2605.09104)에 기반하여, **물리적 추론 원가 원장(Observational USD/Token Ledger)** 과 **내생적 자본·주식 원장(Candle Corporate & Equity Ledger)** 을 분리한다. 이로써 헌법의 `forbidden#budget_gate` 를 완벽히 준수하면서도, 법인 간 자본 배분·현상금·배당·주가 발견이라는 실제 시장 메커니즘을 작동시킨다.
5. **OCaml 5.5 극한 활용과 Jane Street OxCaml 도입 경로**: [OxCaml](https://oxcaml.org/)이 증명한 [모드 시스템(Modes)](https://oxcaml.org/documentation/modes/intro/), [Locality 기반 스택 할당](https://blog.janestreet.com/oxidizing-ocaml-locality/), [Uniqueness/Linearity 소유권](https://oxcaml.org/documentation/uniqueness/intro/), [행동 타입과 모드 교차(Mode Crossing, ICFP '26)](https://iris-project.org/pdfs/2026-icfp-modecrossing.pdf), [데이터 레이스 없는 멀티코어 병렬성](https://oxcaml.org/documentation/tutorials/intro-to-parallelism-part-1/)을 정적 불변식의 북극성으로 삼는다. 현행 OCaml `5.5.2` 트리에서는 GADT·유령 타입(Phantom Types)·비공개 생성자(`private`)로 동일한 선형 소유권과 잠금 순서를 인코딩하고, 핫 루프 할당을 줄여 향후 OxCaml 스위치 전환 시 무마찰로 이행한다.
6. **원격 SSH 다중 테넌시와 Firecracker MicroVM**: 컨테이너 데몬 공유의 취약성을 넘어 [Firecracker microVM](https://firecracker-microvm.github.io/) 및 [AWS Lambda MicroVM 기반 멀티테넌트 에이전트 샌드박스 아키텍처](https://aws.amazon.com/blogs/compute/running-self-hosted-ai-agent-sandboxes-with-aws-lambda-microvms/)의 스냅샷 복원·커널 격리 모델을 채택하고, 원격 기기가 먼저인 환경에서는 사용자 공간(User-space) 네임스페이스 격리형 **RemoteSSH** 를 1순위로 둔다.

## 3. 25대 요구사항 전수 해결 아키텍처

### 3.1 [요구사항 1, 4, 19] 정적 잠금 계층(GADT) + SQLite WAL + 무손실 주의력 큐

1. **컴파일 타임 잠금 순서 증명 (`lib/attention_scheduler/lock_hierarchy.mli`)**:
   - 잠금 계층을 4단계 유령 타입으로 고정한다: `L1_intake` (큐 수락) `<` `L2_lifecycle` (Keeper 오너/Turn FSM) `<` `L3_storage_wal` (SQLite WAL / CAS 원장 커밋) `<` `L4_cell_atomic` (원자적 상태 셀).
   - 상위 잠금 토큰 `'held token` 을 보유한 코드가 하위 잠금을 획득하려면 반드시 GADT 증거 `('held, 'target) can_acquire` 를 제시해야 한다. 역방향 전이는 생성자가 존재하지 않아 컴파일 타임에 거절된다.
2. **파일 I/O 병목 타파 (JSONL 재스캔 -> SQLite WAL + CAS Content-Addressed Blobs)**:
   - [SQLite 원자적 커밋 및 WAL 모드](https://www.sqlite.org/atomiccommit.html)를 핫 인덱스 계층의 단일 표준으로 삼는다(`lib/sqlite_file` 확장).
   - `task-1651` 의 `83 MB` 체크포인트 전체 읽기 병목은 **체크포인트 헤더 프로젝션 테이블(`turn_head_summary`, `< 4 KB`)** 로 분리해 TUI 와 스케줄러가 본문 블롭을 열지 않고 상수 시간에 다음 턴 토큰 예측치를 읽게 한다.
   - `task-1650` 의 `23.9 GB/day` Codex 이력 직렬화 누수는 증분 델타 커서(`last_synced_turn_seq`)로 차단한다.
3. **일시정지 Keeper 격리 (`Paused_quarantine`)**:
   - 헌법 `no_wall_clock_death` 를 지키기 위해 오래된 자극을 시계로 삭제하지 않는다. 대신 오너가 `Paused` 상태인 Keeper 의 큐 항목은 즉시 `Paused_quarantine` 뷰로 투영하여 활성 주의력 지표(`actionable_waiting`)를 왜곡하지 않게 하고, 재개(`Resume`) 또는 다른 Keeper 로의 명시적 위임 이관(`Transfer`) 시 무손실 복원한다.

### 3.2 [요구사항 3, 8, 9, 10] 코어 통합 신호 프로토콜, 플러그형 Lane, Hooks x Exact 판정, System 1/2

1. **Unified Signal Envelope (`Core_signal.t`)**:
   - 모든 프로바이더 어댑터가 코어와 대화할 때 문자열이나 벤더별 JSON 조각 대신 닫힌 대수적 신호(`Turn_started | Thinking_delta | Tool_call_requested | Media_emitted | Rate_limited_until of Ptime.t | Terminal_verdict`)만 교환한다.
   - `task-1656` 의 `"runtime"` 상수 오염을 막기 위해 `resolved_model_identity = { vendor; model_id; account_slot }` 레코드를 모든 종단 신호의 필수 필드로 강제한다.
2. **무재컴파일 플러그형 Multi Add-on Lane**:
   - 내장 닫힌 variant `Standalone_lane.t` 에 새 생성자를 추가할 때마다 7개 모듈을 고치던 구조를 `Builtin of Builtin_lane.t | Dynamic_plugin of Lane_plugin_id.t` 2계층으로 분리한다.
   - 외부 Add-on 은 `lane.toml` 매니페스트만 등록하면 `masc_lane_attach` 로 즉시 장착되며, 모든 Add-on 소스에 **콘텐츠 SHA-256 커서 게이트(`source_digest_unchanged -> zero wake`)** 를 기본 장착해 `wkbl-pbp` 의 `28,029`회 헛폴링을 제거한다.
3. **판정 파이프라인: Deterministic Hooks x Exact Lane Output**:
   - 모든 Task·Goal·거래 판정은 **Stage A (결정론적 OCaml Hook)** -> **Stage B (System-1 Exact Lane + 다중 슬롯 자동 폴백으로 `task-1667` 해결)** -> **Stage C (System-2 Escalation: 불확실성 임계치 초과 시 다중 모델 Fusion 이사회 심의)** 의 3단 파이프라인을 탄다.

### 3.3 [요구사항 5] 샌드박싱 계층: Multi-Tenant RemoteSSH 1순위 -> MicroVM 2순위 -> Docker 최후순위

1. **1순위 — Multi-Operator Shared RemoteSSH 격리**:
   - 원격 기기 내 테넌트별 사용자 공간 경로(`tenants/{operator}/{commit}/bin/masc-exec-shim` 및 `0600` 테넌트별 설정)로 완전 격리하여 복수 운영자가 단일 원격 빌드 서버를 공유해도 충돌이 발생하지 않는다.
   - SSH ControlMaster 멀티플렉싱 위에 Linux User Namespace + Landlock LSM 을 결합해 워크트리와 소켓을 테넌트·Keeper 단위로 봉쇄한다.
2. **2순위 — MicroVM (`Firecracker` / macOS `Virtualization.framework` / `Kata`)**:
   - 리눅스 호스트에서는 [Firecracker](https://firecracker-microvm.github.io/) vsock 게스트 에이전트(`shim_agent` 소켓 릴레이 재사용)와 CoW 스냅샷 부팅(< 150ms)을 기본 MicroVM 백엔드로 승격한다. 볼륨 명명에 `<workspace_digest>` 를 강제 포함해 워크스페이스 간 볼륨 충돌을 차단한다.
3. **최후순위 — Docker 퇴출 로드맵**:
   - Docker 위에서 돌던 `dos-machine`, `msx-machine`, `keeper-librarian`, `vst-phrase` 를 모두 `masc_native_addon_launcher.exe` 기반 네이티브/MicroVM 워커로 이관하고, Docker 는 레거시 호환용 opt-in 폴백으로만 남긴다.

### 3.4 [요구사항 6, 7, 18] RBAC 대시보드 정화 & TUI + 음악 스튜디오(`alphaTex`/MIDI/DAW) 대통합

1. **외부 대시보드 Capability Projection & 레거시 숙청**:
   - 대시보드 API 는 인증된 Principal 의 역할(`Public_spectator | Shareholder_observer | Keeper_operator | Corp_director | Farm_governor`)에 따라 응답 JSON 자체를 서버에서 프로젝션한다. 초기의 중복 상태 카드와 전수 폴링 엔드포인트를 제거하고 단일 타이핑 SSE 스트림(`sse_event.atd`)으로 일원화한다.
2. **TUI 중심주의와 크리에이티브 음악 워크벤치 통합**:
   - `lib/masc_tui/store/` 의 거대 단일 파일을 화면 도메인별 독립 Elm 서브-스토어로 분해하고, 전 화면에 일관된 모달 키맵(`Normal` / `Command /` / `Insert·Perform`)을 적용한다.
   - `tools/alphatex/` 의 `sequencer-tui`, `arrangement-tui`, Guitar Tab(`alphaTex`), CoreMIDI/UMP 플레이어를 별도 `:colon` 섬으로 두지 않고 **`masc-tui` 의 `Studio` 네이티브 도메인 탭 및 MCP Lane(`music_studio_lane`)** 으로 통합한다.

### 3.5 [요구사항 11, 12] Candle 거시경제 & 법인 주식 거래소 (Candle Corporate Exchange)

1. **헌법 정합적 이중 원장(Two-Ledger) 설계**:
   - **원장 A (Observational Compute Ledger)**: 토큰·지연·USD 환산 비용과 목표 달성당 토큰 효율을 정밀 계측하되 절대 Keeper 의 턴을 막지 않는다(`forbidden#budget_gate` 수호).
   - **원장 B (Candle Capital & Corporate Equity Ledger, `lib/candle_exchange/`)**: `Zarith`(`Z.t`) 완전 정수 연산 기반의 **복식부기(차변 합 = 대변 합)** 경제 엔진이다.
2. **법인 설립·주식 발행·지속적 양방향 경매(CDA) 호가창·배당**:
   - **법인 설립 (`incorporate`)**: 복수의 Keeper 가 정관 해시, 발행 주식 수, 초기 출자금을 모아 코퍼레이션을 설립한다.
   - **실시간 주식 호가창 (`place_limit_order`)**: 지정가 매수(`Bid`)·매도(`Ask`) 제출 시 자금과 주식이 원자적 에스크로 계좌에 잠기며, 가격-시간 우선 체결 시 메이커 가격으로 체결되고 공격적 매수자의 차액(Price Improvement)은 즉시 환급된다.
   - **성과 연동 배당 (`distribute_dividend`) & 주주 정족수 의결 (`check_governance_quorum`)**: 검증 완료된 Goal 수익이 법인 국고(`Corp_treasury`)로 유입되어 현상금 발주 자금 또는 `Largest_remainder` 무손실 주주 배당으로 분배된다.

### 3.6 [요구사항 2, 13, 14, 15, 16, 17, 20, 21, 22, 23, 24, 25] 세계관·도구·그래프·운영 완결성

- **용어 및 살아있는 문서 [요구사항 2]**: `docs/spec/00-glossary.md` 를 코드 타입과 1:1 매핑하고 용어 드리프트를 정적 검사한다.
- **외부 도구 완전 지원 [요구사항 13]**: `Identity_vault`, 회로 차단기 내장 `MCP Federation`, SHA-256 `Artifact & Wiki`, 그리고 `Web Search -> Web Renderer -> Ego Agent Browser` 3단 웹 스택을 완비한다.
- **세계관 Export/Import & 텍스트 완전 외부화 [요구사항 14, 15, 20]**: `<base-path>` 를 선언부와 상태 원장부로 분리해 `.masc-world.tar.zst` 단일 번들로 세계관을 이식하고, 모든 프롬프트·정관·유머 카탈로그를 외부 TOML/Markdown 에서 엄격히 로드한다.
- **에이전트 친화적 개발 파이프라인 [요구사항 16]**: 중복 리뷰어 폴링을 단일 이벤트 수집기 + 영향 범위 한정 검증으로 전환해 API 쿼터 병목을 해소한다.
- **멀티모달 외부 위임 [요구사항 17]**: 대용량 이미지·오디오·악보 해석을 외부 지각 도구로 위임하고 구조화된 증거 JSON 만 코어 턴에 주입한다.
- **양시성 그래프 기억 & 5대 `*-as-a-Tool` [요구사항 21, 22]**: 모든 엔티티를 양시성 속성 그래프로 엮고, `Anything / Keeper / Async / Batch / Memory-as-a-Tool` 단일 모피즘으로 노출한다.
- **유머 감각의 보존 [요구사항 24]**: 건조한 위트를 잃지 않되, 위트조차 외부 `wit_catalog_ref` 에서 타입 안전하게 로드한다.

## 4. 4차원 진화 마트릭스: `(N ... N+M) x Keepers x Queues x Proactive`

| 단계 | Keeper 토폴로지 (K) | 다중 큐 아키텍처 (Q) | 능동성 루프 (P) | 핵심 달성 마일스톤 및 산출물 |
|---|---|---|---|---|
| **Horizon N (기반 정립 — 본 브랜치 구현 완료)** | 법인 내 역할 분화 Keeper (`Executive`, `Builder`, `Auditor`, `Curator`) | **5-Lane 살리언스 응집 큐** (`Q0_interrupt` .. `Q4_dream`) + `Paused_quarantine` | 결정론적 틱 격자 + 토픽 무손실 다이제스트 응집 | `masc.attention_scheduler`(정적 잠금 GADT + 5-큐 응집 스케줄러), `masc.candle_exchange`(복식부기 + 법인 설립 + CDA 주식 호가창 + 배당), `masc.farm_charter`(외부 TOML 정관 로더) 구현 완료. |
| **Horizon N+1 (I/O 혁신 & 샌드박스 격리 — 본 브랜치 구현 완료)** | 10~50 Keepers (다중 운영자 원격 협업) | 체크포인트 헤더 프로젝션(`<= 4 KB`, 상수 시간 예측) + 증분 델타 체인 | 콘텐츠 해시 게이트형 반응(`unchanged -> 0 wake`) + System-1 다중 슬롯 폴백 | `masc.sandbox_tenancy` + `masc_exec_ssh_bootstrap --tenant/--corporation`, `masc.checkpoint_header`(`task-1650`/`1651`/헛폴링 근절), `masc.core_signal`(통합 신호 + `Hook->Exact->Fusion` 3단 판정 + 멀티모달 외부 위임) 구현 완료. |
| **Horizon N+2 (유니버설 도구 & 그래프 기억 — 본 브랜치 구현 완료)** | 복수 전문 코퍼레이션 (3~10 Corps, 법인별 이사회 보유) | 법인 간 SLA 계약 큐(`Q1`) + 백그라운드 기억 컴파일 큐(`Q4`) | `P2` Karpathy Wiki 자율 반성(`raw -> wiki -> schema`) + 모순 탐지 깨움 | `masc.temporal_graph`(양시성 속성 그래프 + 모순 탐지), `masc.tool_morphism`(5대 `*-as-a-Tool` 지연 스키마 모피즘), `masc.tui_studio`(모달 DAW 시퀀서·MIDI·Guitar Tab/`alphaTex` Elm 서브스토어) 구현 완료. |
| **Horizon N+3 (자본 시장 & 세계관 이식 — 본 브랜치 구현 완료)** | 메가 코퍼레이션 지주사 + 자회사 생태계 (100+ Keepers) | 주문집행·배당 결제 전용 MCP 디스패처 + 크로스-법인 청산 | `P3` 시장 신호(주가·배당·토큰 효율 통계) 기반 자율 사업 재편 | `masc.candle_exchange_mcp`(법인 거래소 MCP 7종 도구 + 토큰 통계 분석기), `masc.rbac_projection`(5단계 권한 프로젝션 + 레거시 라우트 숙청), `masc.world_pack`(세계관 번들 Export/Import + 비밀 제외 `<base-path>` 증분 동기화 + 외부 위트 카탈로그) 구현 완료. |
| **Horizon N+M (자기 진화형 OxCaml Farm)** | 다중 클러스터 연합 에이전트 경제 (1,000+ Keepers, Firecracker 플릿) | [OxCaml](https://oxcaml.org/) `local`/`unique` 제로-할당 락프리 멀티코어 도메인 큐 | `P_M` 토큰/수익률 통계 기반 자율 R&D(스킬 합성·분사·합병 제안) | OxCaml 모드 어노테이션 전면 활성화, MicroVM 스냅샷 라이브 마이그레이션, 인간 운영자는 헌법 개정과 주주총회 거부권(Veto)만 행사하는 자율 의사결정 Farm 완성. |

## 5. 헌법(`docs/constitution.xml`) 정합성 및 리뷰어 불변식 강화 (`p-9f9f16638b31202e360f4e5989975aee` 반영)

내부 규약 개정 절차(`a-24301bb07`)를 존중해 본 피처 스택에서는 `docs/constitution.xml` 본문을 일방 수정하지 않고 `main` 정본을 그대로 유지하며, 적대적 리뷰(`ocaml-dev`, `context-reviewer`, `code-reviewer`, `e-masc-the-leader`)에서 제기된 6대 경계 조건을 코드 타입으로 강제한다.

- **원장 완전 분리 (`candle-ledger.jsonl` 불침해)**: 현행 헌법의 `Candle`(`candle-ledger.jsonl`, 초상화 장신구 전용·반감기 감쇠)과 법인 시뮬레이션 자본 스크립트(`corporation-exchange-events.jsonl`, `milli_credit`)를 물리적·논리적으로 완전히 분리한다. 법인 정족수 의결은 시뮬레이션 내부 배당·정관 안건에만 적용되며 MASC 운영자 권한을 구매하지 못한다.
- **`forbidden#magic_number` & `closed_sum_over_string` 엄수 (`Core_signal`)**: 모델 ID는 경계 디코드 함수 `parse_model_identity` 에서 닫힌 합타입 `model_release` 로 변환되어 `"runtime"`/`"default"` 상수가 생성자 수준에서 배제된다. System-1 슬롯 전환(`slot_posture`), System-2 에스컬레이션(`prior_system1_disposition`), `Hook -> Exact -> Fusion` 판정(`exact_outcome`) 모두 정수 임계치나 실패 횟수 카운터 없이 닫힌 합타입으로만 분기한다.
- **2단계 해시 커서 커밋·재시작 영속화 및 찢어진 쓰기 감지 (`Checkpoint_header`)**: `probe_source_payload` 는 소비자 전달이 성공해 `commit_source_wake` 가 호출되기 전까지 커서를 `Settled` 로 전진시키지 않으며, `record_source_delivery_failure` 상태(`gate_entry_to_yojson` / `gate_entry_of_yojson` 로 프로세스 재시작 시에도 보존)에서는 소스 SHA-256 이 동일해도 다음 펄스에 재깨움(`Probe_wake_retry_failed_delivery`)을 보장한다(`failure_keeps_evidence` 준수). 또한 `reconcile_head_with_body` 로 헤더·본문 불일치 시 전체 재스캔 경로를 강제하고 `4096B` 초과 시 닫힌 `wire_error` 를 반환한다.
- **개별 자극 보존·단건 소비·전역 증거 ID 유일성 및 운영자 복구 전이 (`Salience_queue`)**: 다이제스트 응집 후에도 `retained_items` 에 원본 `stimulus` 전체를 보존해 `find_stimulus_by_id`·`consume_stimulus_by_id` 단건 처리가 가능하고 전역 `evidence_id` 중복(`Duplicate_evidence_id`)을 거부하며, 우회 세터 없이 `pause_to_quarantine` 및 `Paused_quarantine -> Requeue_requested -> Active_owner` 전이를 강제한다.
- **격리 하한선 및 강등 영수증 (`Sandbox_tenancy`)**: `isolation_floor`(`Floor_remote_ssh_only | Floor_vm_or_remote | Floor_allow_legacy_container`)를 강제해 강한 격리 요청이 Docker 로 조용히 내려가지 않고 `Isolation_floor_unsatisfied` 를 반환하며, 허용된 강등도 `degraded_from` 에 기록한다.
- **거래 RPC `CanAdmin` 게이트·행위자 귀속 멱등성·찢어진 꼬리 행 복구 및 World Pack Dry-Run 경계 (`Server_routes_http_routes_corp_farm` & `Screen_studio`)**: 모든 `/api/v2/corporation-farm/*` 및 `/api/v2/world-pack/*` 엔드포인트는 `Masc_domain.CanAdmin` 권한을 요구한다. 변경 RPC 는 `(actor, request_id, payload_sha256, row_sha256)` 봉투를 강제해 동일 행위자·동일 페이로드 재전송만 1회 적용(`idempotent_replay = true`)하고 타 행위자나 상이한 페이로드 재사용은 `409 Conflict` 로 거절하며, `GET /api/v2/corporation-farm/receipts` 로 재시작 후 영속된 영수증을 조회한다. 크래시로 마지막 저널 줄이 개행(`\n`) 전에 잘린 경우 서버는 조용히 거래를 유실하지 않고 `corrupt_journal_row` 로 fail-closed(`503`)하며, 운영자가 불완전한 마지막 미개행 조각만 점검·절단한 뒤 재기동한다. `POST /api/v2/world-pack/import` 는 본 호라이즌에서 순수 무결성 검증 전용(`dry_run_integrity_check`, 디스크 쓰기 `0`건)으로 동작하며, `Tui_studio` 는 `lib/masc_tui/screens_domain/screen_studio.{mli,ml}` 에 직접 마운트된다.

## 6. 전 스택(Horizons N ~ N+3) 구현 수록 모듈 일람

1. **Horizon N — 주의력·경제·외부 정관 기반**:
   - `lib/attention_scheduler/lock_hierarchy.{mli,ml}`: 4계층(`L1_intake < L2_lifecycle < L3_storage_wal < L4_cell_atomic`) GADT 정적 잠금 순서 증명기.
   - `lib/attention_scheduler/salience_queue.{mli,ml}`: 5-Lane(`Q0`..`Q4`) x `Paused_quarantine` x 토픽별 무손실 다이제스트 응집 스케줄러.
   - `lib/candle_exchange/candle_exchange.{mli,ml}`: `Zarith` 복식부기 원장, 법인 설립(`incorporate`), 지속적 양방향 경매(CDA) 지정가 주식 호가창(`place_limit_order`), `Largest_remainder` 배당(`distribute_dividend`), 주주 정족수 의결(`check_governance_quorum`).
   - `lib/farm_charter/farm_charter.{mli,ml}` & `docs/examples/corporation-farm/corporation_farm.toml`: 외부 TOML 법인 농장 정관 로더.
2. **Horizon N+1 — 멀티테넌트 샌드박스·O(1) I/O·통합 신호**:
   - `lib/sandbox_tenancy/sandbox_tenancy.{mli,ml}` & `bin/masc_exec_ssh_bootstrap.ml`: 무특권 사용자 공간 멀티테넌트 RemoteSSH(`--tenant`, `--corporation`), 워크스페이스 다이제스트 기반 Firecracker MicroVM 볼륨·vsock CID 플래너, `RemoteSSH -> MicroVM -> Docker` 계층 선택기.
   - `lib/checkpoint_header/checkpoint_header.{mli,ml}`: 순수 RFC-6234 SHA-256, `<= 4 KB` 고정 상한 체크포인트 헤더 `O(1)` 토큰 예측기(`task-1651` 해결), 롤링 해시 체인 증분 재개 슬라이서(`task-1650` 해결), 콘텐츠 해시 커서 게이트(`wkbl-pbp` 헛폴링 해결).
   - `lib/core_signal/core_signal.{mli,ml}`: 프로바이더 중립 신호 봉투, `"runtime"` 상수 오염을 차단하는 엄격한 모델 정체성 검증(`task-1656` 해결), System-1 다중 슬롯 폴백(`task-1667` 해결) + System-2 에스컬레이션, `Hook -> Exact -> Fusion` 3단 판정기, 동적 Add-on Lane 매니페스트 검증기, 멀티모달 외부 지각 도구 라우터.
3. **Horizon N+2 — 양시성 그래프·5대 도구 모피즘·TUI 음악 스튜디오**:
   - `lib/temporal_graph/temporal_graph.{mli,ml}`: `[valid_from, valid_to) x [recorded_at, superseded_at)` 양시성 속성 그래프, 비파괴 간선 대체(`supersede_edge`), 시점 질의(`query_active_as_of`), 모순 탐지기(`detect_contradictions`).
   - `lib/tool_morphism/tool_morphism.{mli,ml}`: `Anything / Keeper / Async / Batch / Memory-as-a-Tool` 단일 모피즘 지연 스키마 합성기(`PROMPT-MAP.md` 도구 스키마 `43.4%` 점유 절감), 비동기 핸들 상태 기계, 순수 배치 플래너, 그래프 기억 회상기.
   - `lib/tui_studio/tui_studio.{mli,ml}`: `< 500` LOC 순수 Elm 서브스토어로 구현한 일관된 모달(`Normal` / `Command` / `Perform`) 음악 워크벤치 — 16스텝 DAW 시퀀서, 어레인지먼트 리전, 실시간 MIDI 노트 트리거, 6현 ASCII 기타 탭 렌더러, `alphaTex` 스코어 커밋.
4. **Horizon N+3 — 자본 시장 MCP·RBAC 대시보드 프로젝션·세계관 이식**:
   - `lib/candle_exchange_mcp/candle_exchange_mcp.{mli,ml}`: 법인 거래소 7종 MCP 도구 디스패처(`masc_corp_*`) 및 토큰 효율·모델 ROI 통계 분석기(`evaluate_token_efficiency`).
   - `lib/rbac_projection/rbac_projection.{mli,ml}`: 5단계 역할(`Public_spectator` .. `Farm_governor`) 서버 사이드 JSON 프로젝션 직렬화기 및 레거시 폴링 라우트 숙청 분류기.
   - `lib/world_pack/world_pack.{mli,ml}` & `docs/examples/corporation-farm/dry_wit_catalog.toml`: SHA-256 매니페스트 검증형 세계관 번들 Export/Import, 비밀 키를 자동 배제하는 `<base-path>` 증분 동기화 플래너, 외부 TOML 건조한 위트 카탈로그 로더.
5. **통합 검증 스위트**:
   - `test/test_mega_corp_foundation.ml` 및 `test/test_mega_corp_fullstack.ml`: 전 12개 라이브러리와 외부 TOML·헌법 정합성을 검증하는 단위 시험 스위트.
