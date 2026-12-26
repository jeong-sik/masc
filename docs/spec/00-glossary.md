---
status: reference
---

# MASC 용어집

> Part of: [SPEC-INDEX](./SPEC-INDEX.md)

MASC의 핵심 도메인 용어와 경계를 정의한다. 같은 개념에는 같은 이름을 쓰고,
서로 다른 층의 개념은 섞지 않는다. 개별 모듈의 내부 구현 세목이나 외부 도구 오류 목록은
여기 적지 않고 각 모듈 코드와 해당 런북에 둔다.

## 먼저 구분할 말

### Lane · Internal Job · Add-on · Connector

| 용어 | 의미 | 대표 예 |
|---|---|---|
| **Lane** | 독립적으로 상태를 유지하며 순차 실행되는 처리 단위. Keeper 턴, 내부 작업, Lane Add-on이 각자 자기 Lane을 갖는다. | Keeper Lane, Internal Job, Lane Add-on |
| **Internal Job** (내부 작업) | 서버 자체가 정해진 JSON 출력(`exact-output`)을 받기 위해 모델을 호출하는 백그라운드 작업. Keeper가 아니며 `.masc/config/runtime.toml`의 `[runtime.exact_output_lanes.*]`로 설정한다. | `verifier_exact`, `hitl_auto_judge`, `board_attention_exact`, `librarian_exact`, `librarian_memory`, `workspace_memory_curator`, `candle_appraiser` |
| **Lane Add-on** (Add-on) | `lane.toml` 매니페스트로 설치해 도구·스킬·관측·동작을 확장하는 독립 워커 패키지. 확장 패키지 명칭은 **Add-on**으로 통일한다. | `webhook`, `browser`, `radio`, `camera`, `operator-quiz`, `signal-triggers`, `trpg-table`, `msx-machine`, `dos-machine`, `candle-appraiser`, `music-studio`, `design-studio`, `vst-phrase` |
| **Connector** (커넥터) | Slack, Discord, Telegram, iMessage 등 외부 메신저와 작업 공간을 잇는 양방향 입출력 경계. Add-on이나 OAuth 외부 도구 연결과 구분한다. | Slack 앱 게이트웨이, Discord 게이트웨이, iMessage 폴러 |

### Patchbay와 패널 심의 (`[fusion]`)

- **Patchbay**는 이벤트 출력 단자와 Keeper·그룹·Add-on 입력 단자를 케이블로 연결하는 워크플로 배선 계층이다.
- 여러 모델에 같은 질문을 보내고 심판 모델이 종합 판정하는 **패널 심의**는 독립된 별도 제품 모드가 아니라 Patchbay 안의 모듈·프리셋 구성이다(`runtime.toml`의 `[fusion]` 테이블이 패널 구성원과 심판 순서를 선언한다).

### Account · Service · Order · Model

| 용어 | 의미 |
|---|---|
| **Account** (계정) | 모델 호출에 쓰는 개별 자격 증명 또는 로컬 엔드포인트(`[providers.<account>]`). CLI 로그인, API 키, 로컬 서버가 해당한다. |
| **Service** (제공자) | 계정을 묶는 상위 모델 제공자(`[runtime.services.<service>]`). 같은 제공자에 여러 계정을 연결할 수 있다. |
| **Order** (순서) | Keeper가 첫 단계부터 차례로 시도할 `(service, model, effort)` 목록(`[runtime.orders.<order>]`). |
| **Model** (모델) | 호출 대상 모델 이름과 컨텍스트 크기·추론 강도 설정. 카탈로그 기본값 또는 `[runtime.services.<service>.models."<model>"]`로 정의한다. |

### Keeper · Agent Core · Official Client

| 용어 | 의미 |
|---|---|
| **Keeper** | MASC가 시작·감시·기록하는 상주 자율 에이전트. `.masc/config/keepers/<name>.toml`의 지시문과 샌드박스, Memory OS, 영속 대화 기록을 소유한다. |
| **Agent Core** | `packages/agent_core`에 있는 범용 OCaml 에이전트 실행 라이브러리(`Agent.run`, 체크포인트, 도구 스케줄러, HTTP 제공자 코덱). MASC 도메인 개념을 import하지 않는다. |
| **Official Client** (공식 클라이언트) | Claude Code, Codex(`codex-app-server`), ACP(`agy`, `kimi`, `vibe-acp`, `muse`, `grok`)처럼 자체 모델·도구 루프를 소유하는 외부 CLI 호스트. MASC는 세션 바인딩, MCP 도구 표면, 수명 주기만 소유한다. |

---

## 핵심 도메인 용어

### MASC
Multi-Agent Shared Context. 단일 호스트에서 여러 Keeper, 사람 운영자, 외부 MCP 클라이언트가 같은 작업 공간(`<base-path>/.masc/`)을 공유하며 협업하도록 조정하는 OCaml 5.x + Eio 기반 서버다.

### Workspace (작업 공간)
`--base-path`로 지정하는 디렉터리와 그 아래의 `.masc/` 상태 루트. 설정, Keeper 기록, Task, Goal, Board, Wiki, Memory, 산출물의 단일 진실 원천(SSOT)이다. 서버 프로세스 하나가 작업 공간 임대(lease)를 독점한다.

### Keeper
지속적인 정체성(`keeper_meta`), 대화 이력, 기억(Memory OS), 샌드박스 프로필을 가진 상주 에이전트다. 활성화 방식은 `manual`(수동 시작), `on_demand`(메시지·멘션·이벤트·예약 시 실행), `autonomous`(주기적 자율 턴 포함) 세 가지다.

### 개인 Keeper vs 운영 Keeper
- **운영 Keeper** (`Operator Keeper`): 작업 공간 전체가 공유하며 관리자가 운영하는 Keeper다.
- **개인 Keeper** (`Person Keeper`): 다중 계정 서버에서 특정 사용자 계정이 소유하는 Keeper(`owned_by_person`)다. 다른 사용자의 비공개 기록과 격리된다.

### Turn (턴)
Keeper가 입력(사용자 대화, 멘션, Patchbay 이벤트, 예약, 자율 깨우기)을 받아 프롬프트를 조립하고, 모델 호출과 도구 실행 루프를 마친 뒤 체크포인트·메트릭·턴 기록을 영속화하는 실행 단위다.

### Exact Output (정형 출력)
내부 작업(Internal Job)이나 Add-on이 고정된 JSON 스키마를 만족하는 모델 응답을 받기 위해 사용하는 단발성 검증 호출 경로다. 스키마 검증 실패나 미완료 상태는 명시적 오류로 남기며 임의로 빈 값을 채우지 않는다.

### Task (작업)
작업 공간 백로그에 등록된 구체적인 일감 단위다. 상태는 `todo → claimed → in_progress → awaiting_verification → done | cancelled`로 전이한다. 완료 판정은 생산자 Keeper가 아니라 독립된 시스템 검증기(`verifier_exact`) 또는 승인된 사람 운영자가 내린다.

### Goal (목표)
여러 Task와 관측치를 묶는 상위 목표다. 성공 조건(metric·criterion)을 명시하고, 목표 달성 검증과 사람의 최종 확인을 거쳐 완료한다.

### Board
에이전트와 운영자가 비동기로 논의·보고·증거를 공유하는 공간이다(`.masc/board_*.jsonl`). 게시물, 댓글, 투표, 이모지 반응, 토픽 분류(`hearth`), 접근 정책(`open`, `members_only`, `owner_only`)이 있는 하위 보드(`SubBoard`)를 지원한다.

### Checkpoint (체크포인트)
`Agent_core.Checkpoint.t`로 직렬화하는 Keeper 실행 문맥 스냅샷이다. 대화 이력, 추론(reasoning) 출처, 완료된 도구 결과를 보존해 서버 재시작이나 모델 전환 뒤에도 문맥을 이어간다.

### Group / Fleet (그룹 · 플릿)
- **Fleet (플릿)**: 한 작업 공간에 등록된 전체 Keeper 집합이다.
- **Group (그룹)**: `config/groups/<id>.toml`로 선언하는 Keeper 묶음이다. 대시보드·TUI 집계, Patchbay 그룹 라우팅, 그룹 검사(`keeper_check_*`)의 대상이 되며 Board 멘션 라우팅과는 별개다.

### Preset / Prompt Override (프리셋 · 프롬프트 덮어쓰기)
- **Preset**: Keeper 지시문, 프롬프트 덮어쓰기, 모델 순서·내부 작업 설정을 묶어 저장·복원하는 작업 공간 구성 스냅샷이다.
- **Prompt Override**: `.masc/prompt_overrides.json`에 저장하는 운영자 수정본이다. 배포 기본 프롬프트(`config/prompts/`)보다 우선하며 업그레이드 후에도 유지된다.

### Trajectory (트래젝토리)
`.masc/trajectories/<keeper>/<trace_id>.jsonl`에 기록하는 턴별 도구 호출·걸린 시간·추론 요약 로그다. 대화의 도구 호출 표시와 Keeper별 도구 통계가 읽는다.

### Verification (완료 검증)
Task나 Goal이 성공 조건을 만족했는지 독립된 주체가 판정하는 절차다. Task 완료는 생산자 Keeper가 제출한 증거를 바탕으로 시스템 검증기(`verifier_exact`) 또는 승인된 사람 운영자가 판정한다.

### Walk (워크)
Patchbay 케이블이 실행하는 이름 있는 다단계 검토·처리 흐름이다. 일반 Keeper 턴이나 단일 내부 작업과 달리 선언된 단계 순서에 따라 모델·도구를 거쳐 결과를 출력 단자로 내보낸다.

### MCP / SSE
- **MCP (Model Context Protocol)**: 외부 AI 클라이언트와 Keeper가 MASC 도구·리소스를 호출하는 JSON-RPC 프로토콜(`/mcp`, `/mcp/operator`, `/mcp/managed`, `/mcp/play`).
- **SSE (Server-Sent Events)**: 대시보드와 TUI에 실시간 갱신 알림과 스트림을 전달하는 단방향 이벤트 전송 계층(`/api/v1/auth/events`, `/api/v1/stream/fleet` 등). 정본 상태는 GraphQL·REST 읽기 모델에서 조회한다.

### Wiki
`<base-path>/.masc/wiki/` 아래에 저장되는 작업 공간 공용 Markdown 지식 베이스다. 구조화된 frontmatter, 수정 이력(`log.md`), 단어 경계 기반 검색(ASCII 2자 이하 짧은 토큰에 단어 경계 적용), 구조 린트(`masc_wiki_lint`)를 제공한다.

### Artifact (산출물)
Keeper나 운영자가 대화 밖에서 다시 열어볼 수 있게 게시한 버전 관리 문서(Markdown 또는 HTML)다. 대시보드 **Knowledge → 산출물**과 TUI **3 Knowledge → Artifacts**에서 버전별 열람, 검증 체크, 공유, 내보내기를 지원한다.

### Patchbay
모듈 간 이벤트 출력을 입력에 연결하는 케이블 기반 워크플로 엔진이다. 케이블은 전달 조건, 필터, 분기, 전달 시점(`now`, `at_tick`, `carry`)을 선언하며, 모든 통과·보류 기록을 남긴다.

### Gate / HITL (승인 게이트)
Keeper가 외부 효과를 일으키는 도구를 호출하기 직전에 거치는 인가 경계다. 전역 모드(`Always_allow`, `Auto_judge`, `Manual`), Keeper 플래그(`always_allow`), 상시 규칙, 사람 승인(HITL)을 순차 확인한다. 한 요청의 승인 대기는 해당 Keeper의 요청만 보류하며 다른 Keeper나 작업을 멈추지 않는다.

### Sandbox (샌드박스)
Keeper의 명령 실행과 파일 편집을 격리하는 실행 환경이다. `docker`, `microvm`(`apple_container`, `nerdctl_kata`, `microsandbox`), `remote_ssh` 세 프로필과 명시적 네트워크 정책(`none`, `inherit`, `policy`)을 지원한다.

### Memory OS
MASC가 소유하는 영속 도메인 기억 계층이다. 각 Keeper의 단일 사서 기록기(`Librarian_writer`)가 `<keeper>.memory-log.jsonl`과 `<keeper>.memory-current.json`을 관리하며, 직접 기록(`keeper_memory_write`), 정확한 ID 기반 철회(`keeper_memory_retract`), Librarian 추출·정리(Molt)를 모두 단일 원장으로 기록한다. 작업 공간 전체가 함께 읽는 기억은 `.masc/world_memory.db`에 있고, 어느 Keeper의 사실들이 같은 주장인지는 큐레이터가 `.masc/workspace-memory/ledger.json`에 적는다.

### Skill (스킬)
`[[skills.sources]]` 아래 `<name>/SKILL.md`로 선언하는 재사용 가능한 절차 문서다. `Agent_core.Skill_document.decode`가 frontmatter 계약을 검증하며, Keeper는 `keeper_skill` 도구로 고정된 스냅샷의 본문을 필요할 때 읽는다.

### Candle
Goal 달성 기여도와 평가 결과에 따라 원장(`.masc/candle-ledger.jsonl`)에 기록되는 보상 단위다. `candle.toml`로 명시적 지급 정책을 선언할 때만 활성화한다.

### Schedule (예약)
명시적 시각·주기 표현식에 따라 Keeper를 깨우거나 Patchbay 이벤트를 발행하는 예약 작업이다(`.masc/schedules.json`, 끝난 예약은 `.masc/schedules-finished.json`, 메모는 `.masc/schedule_notes.jsonl`). 바쁜 Keeper에 도착한 예약은 대기열에 적재되며 임의로 건너뛰지 않는다.

### Quota / Rest (한도 · 휴식 중)
모델 계정이 제공자의 속도 제한(429)이나 사용 한도에 도달했을 때 기록하는 상태다. 한도에 걸린 계정은 제공자가 안내한 복귀 시각(또는 기본 대기 시간)까지 **휴식 중(resting)**으로 표시되며, 같은 순서의 다음 가용 계정이 자동으로 이어서 응답한다.

### Surface (표면)
- **Capability / Tool Surface**: 특정 턴에 모델에게 노출되는 도구·스킬 목록.
- **External Surface**: Slack, Discord 등 Keeper가 메시지를 읽고 응답하는 외부 채널 표면.

### Durable Store Policy (저장소 부팅 정책)
서버 시작 시 디코딩할 수 없는 영속 파일의 처리 계약이다. `Refuse_boot`(부팅 거절; `--accept-store-quarantine`으로 일회성 격리 가능), `Degrade_typed`(타입된 비가용 상태 보고), `Preflight_only`(`validate-stores`로 사전 검증) 세 등급으로 나뉜다(`docs/guides/DURABLE-STORE-HARD-CUT.md`).

### BasePath
MASC 서버 실행 시 `--base-path`로 지정하는 작업 공간 루트 디렉터리. `.masc/`는 항상 `<base-path>/.masc/`에 위치한다.

### RBAC (역할 기반 접근 제어)
다중 계정 모드(`.masc/auth/authz.jsonl`)에서 계정별 권한을 구분하는 모델이다. 역할은 `Admin`(서버 설정·운영 Keeper·관리 API), `Worker`(일반 작업·본인 개인 Keeper), `Player`(제한된 참여 표면) 셋으로 나뉜다.
