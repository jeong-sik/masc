---
rfc: "a-person-asks-their-own-runtime-for-a-draft-patch"
title: "사람이 고른 자기 런타임에게 말로 물어 패치 초안을 받는다"
status: Draft
created: 2026-12-08
updated: 2026-12-26
author: jeong-sik
related: ["a-patch-cable-connects-named-jacks-across-modules"]
---

# RFC a-person-asks-their-own-runtime-for-a-draft-patch: 사람이 고른 자기 런타임에게 말로 물어 패치 초안을 받는다

> **2026-12-26 구현 메모.** 아래는 최초 제안입니다. [사용 절차](../guides/patchbay-walkthrough.md#작업-계획서를-보고-첫-연결-만들기)를
> 기준으로 실행 경계를 좁혔습니다. 지금은 개인 계정을 준비하고 격리한 클라이언트를
> 실행하는 서버의 개인 턴 경로에 `GET /api/v1/auth/patch-plans/runtimes`와
> `POST /api/v1/auth/patch-plans`를 둡니다. 본인 소유와 Direct 호출을
> `Authz_turn_facts.own_model`로 확인하고 `Runtime_account_access.Own_account`로
> 호출할 계정과 네이티브 도구 제한을 확인합니다. 모델은 현재 케이블과 계획만 읽고
> 보통 연결의 추가·제거 목록을 제안합니다. 서버가 원본에 반영해
> `Patchbay_patch_store.check`로 검사하고 편집기는 기존 `Query.patchbayDraft`로
> 그립니다. 저장·켜기·권한·승인 규칙·심판과 대화 전달 설정은 이 도구로 바꿀 수
> 없습니다. 제안과 함께 받은 추가 답변도 보존합니다. §3의 실제 모델 평가는
> 고정 답변을 사용한 회귀 시험과 구별합니다. 문서의 권한도 비교하며, 초안 없이
> 답하는 네 사례는 사람이 각 `reply_criterion`을 검토한 뒤에만 점수에 반영합니다.
> 문장부호나 빈칸 여부만으로 되묻기가 맞았다고 판정하지 않습니다.

- 상태: **초안.** 운영자 요청(2026-12-08): 「자동 패치베이 만드는 기능은 여튼 있으면 좋겠음, 런타임 선택해서 질문하게」.
- 코드 좌표는 `origin/main` `b75b585eff3` 에서 읽었다.
- 이 RFC 는 패치베이 개정(#57969)에 기댄다. 잭마다 실제로 울리는지 알려 주는 `produced` 신호가 먼저 있어야 한다.

## 1. 무엇이 보였나

- 운영자가 Lanes 패치베이에서 원하는 패치를 만들지 못했다(2026-12-08).
  - 잭을 끌어서 이을 수 없었다. #57972 가 고쳤다.
  - Keeper 하나만 쓰는 패치를 어떻게 시작하는지 몰랐다.
  - 처음부터 모든 모듈이 펼쳐져 있어서 다 써야 하는 것처럼 보였다.
- 따라해보기(#57945)와 화면 고침은 「어떻게 꽂는가」를 알려 준다. 「무엇을 꽂아야 원하는 일이 되는가」는 여전히 사람이 잭 이름으로 옮겨야 한다.
  - 예: 「Task 가 끝나면 리뷰어를 깨워 줘」는 `domain:tasks.out.done -> keeper:<리뷰어>.in.inbox` 다.
- 서버는 패치를 엄격하게 검사한다(`lib/patchbay/patchbay_toml.ml` `save_atomic`).
  - 모르는 키·잭·필터는 거절한다.
  - 켜진 패치를 모두 합쳐 턴 없는 고리가 생기면 거절한다.
  - 이 검사는 저장할 때만 돈다. 저장하지 않고 패치 전체를 검사하는 길은 없다.
  - 놓기(`Query.patchbayDock`)는 놓으려는 케이블 하나만 본다(`lib/graphql_patchbay.ml:1865-1889`).
- 사람이 자기 런타임에게 무언가를 묻는 길은 지금 개인 Keeper 턴 하나다(`lib/server/server_preview_keeper_turn.ml:486-573`).
  - Keeper 가 있어야 돈다.
  - 도구 없이 돈다. 런타임 자체 도구도 꺼져 있고(`Native_none`) MASC MCP 도 붙지 않는다.
  - Codex 런타임의 턴은 시작 전에 거절된다. Codex 는 자체 도구를 끌 수 없다(`lib/runtime/runtime_codex_app_server.mli:45`). multi-account 프로세스는 자체 도구가 있는 턴을 거절한다(`lib/server/server_preview_keeper_turn.ml:278`, `:446-449`).

## 2. 결정

사람은 패치베이 옆 대화창에서 자기 런타임 하나를 고르고 말로 묻는다. 런타임은 서버가 단 도구로 잭 목록을 읽고 초안을 낸다. 서버 검사를 통과한 초안만 편집 중 초안이 될 수 있다. 저장과 켜기는 사람이 누른다.

### 2.1 질문 하나가 런타임 턴 하나다

- 입력은 셋이다. 런타임 id, 질문, 지금 편집 중인 초안(TOML, 없으면 새 패치)이다.
- 대화 기록은 서버에 남기지 않는다. 대화의 상태는 초안이다.
  - 다음 질문에는 고친 초안과 새 질문만 간다.
  - 화면은 지난 질문과 답을 보여 주기만 한다.
- 장점: 새 저장소가 없다. 대화가 길어져도 요청은 초안과 질문 하나만큼만 크다.
- 단점: 런타임은 지난 질문을 모른다. 「아까 말한 리뷰어」처럼 지난 말을 가리키면 초안에 남은 것만 보고 답한다.
- Keeper 를 만들지 않는다. 질문마다 다른 런타임을 고를 수 있다.
- 턴이 끝나야 답이 온다. 중간 진행은 보이지 않는다.

### 2.2 런타임 고르기

- 목록은 그 사람이 지금 쓸 수 있는 자기 런타임이다.
  - `GET /api/v1/auth/provider-accounts` 의 `runtimes` 와 같은 목록이다(`lib/provider_accounts_view.ml` 의 `load`).
  - 개인 Keeper 화면의 런타임 선택(`dashboard/src/workspaces/keepers/personal-keepers-workspace.ts:479-500`)과 같은 값을 보인다.
- 설치 런타임(운영자가 값을 내는 runtime.toml 의 런타임)은 목록에 넣지 않는다. 운영자도 자기 계정에 이은 런타임으로 묻는다.
  - 이유: 이 도우미는 사람이 자기 계정으로 쓰는 기능이다. 설치 런타임을 열면 그 비용을 누가 허락했는지 새로 정해야 한다.
- 고를 수 있는 종류는 두 조건을 다 채운다. 서버가 단 도구(`?dynamic_tools`)를 받고, 자체 도구를 끈 채(`Native_none`) 돈다.
  - 지금은 Claude Code 하나다(`lib/runtime/runtime_claude_code.mli:672`).
  - Codex app server 는 `?dynamic_tools` 를 받지만(`lib/runtime/runtime_codex_app_server.mli:539`) 자체 도구를 끌 수 없다. 목록에 보이되 고를 수 없고, 그 이유를 같이 보인다.
  - 그 밖의 종류도 목록에 보이되 고를 수 없고, 이유를 같이 보인다.
  - 「고를 수 있는가」는 서버가 런타임 종류를 `match` 해 `?dynamic_tools` 지원과 `Native_none` 표현 가능 여부를 직접 정한다(종류 이름 문자열을 견주지 않는다). 이 판정은 프로세스 모드(`Host_tool`·`Multi_account`·`Test_operator`)와 무관하다. `Native_none` 을 표현할 수 없는 종류(지금의 Codex)는 턴을 시작하기 전에 `PatchAssistantRefused` 의 「자체 도구를 끌 수 없는 종류」로 거절한다.
  - 도우미 턴의 posture 는 늘 `Native_none` 으로 고정한다. 권한 판정은 request-blind fallback 인 `Runtime_account_access.authorize_native`(`lib/runtime/runtime_account_access.ml:1195-1207`, `Host_tool`·`Test_operator` 에서 person home 이 없으면 `Native_read`·`Native_full` 을 통과시키고 런타임 종류를 보지 않는다)를 쓰지 않고, §2.6 의 `Patch_assistant_turn` 요청을 받는 `Runtime_account_access.authorize_native_for`(`lib/runtime/runtime_account_access.mli:587`, `.ml:1147-1181`)를 쓴다. `Patch_assistant_turn` 은 모든 `Published`·`Test_operator` 상태에서 `Native_none` 만 허용하고 `Native_read`·`Native_full` 은 `Keeper_turn`·`Own_account` 와 같이 거절하며, `Unpublished` 는 모두 거절한다.
  - Codex 가 `Native_none` 을 표현할 수 있게 되면 런타임 종류의 `Native_none` 지원 `match` 를 갱신해 같은 규칙으로 고를 수 있게 된다.

### 2.3 서버가 다는 도구 둘

런타임 자체 도구(파일·셸)와 MASC MCP 도구는 붙이지 않는다. 서버가 턴에 직접 다는 도구(`dynamic_tools`) 둘만 준다.

| 도구 | 하는 일 |
|---|---|
| `patchbay_catalog` | 모듈과 잭 목록을 읽는다. 잭마다 실제로 울리는지(`produced`)가 같이 온다. 설정된 Keeper·그룹·도구·Add-on 이름, 켜진 패치 이름, 서버 템플릿(stages §7.9)도 온다 |
| `patchbay_propose` | 초안 TOML 하나와 짧은 설명을 낸다. 서버가 §2.4 검사를 돌린다. 통과하면 이 턴의 답으로 받고, 아니면 문제 목록을 도구 결과로 돌려준다 |

- 도우미 검사는 저장 검사에 하나를 더한다. 출발 잭이 울리지 않으면(`produced = false`) 거절한다. 그럴듯하지만 아무 일도 하지 않는 초안을 막는다.
  - 이 검사는 P 스택이 `produced` 를 정한 뒤에야 뜻이 있다. 그 전에는 울리는 잭이 적어서 거의 모든 초안이 거절된다. 그래서 도우미는 P 스택 뒤에 만든다(§5).
- 런타임은 거절 이유를 읽고 고쳐서 다시 낼 수 있다. 한 턴에서 마지막으로 받은 초안이 답이다.
- 한 턴 안의 `patchbay_propose` 횟수에 상한을 두지 않는다. 턴은 런타임이 끝내고, 비용은 고른 사람의 계정이 낸다.
  - 평가 보고(§3)에 경우마다 제안 횟수와 턴 시간을 같이 적는다.
  - 긴 턴이 프록시에서 끊기는 일(§6)이 평가에서 보이면, 그 수치를 보고 다시 정한다.
- 런타임은 초안 없이 글로만 답할 수 있다. 질문이 모호하면 되묻는다. 이때 편집 중 초안은 바뀌지 않는다.
- 런타임에게는 TOML 을 보인다. 서버가 편집 중 초안을 엄격하게 읽고 `to_toml_string` 으로 다시 써서 프롬프트에 넣는다.
- 프롬프트 본문은 `config/prompts/patch-assistant.md` 에 둔다. 코드에 넣지 않는다.

### 2.4 저장 없는 검사

- `Patchbay_toml.save_atomic` 을 검사(`check`)와 쓰기(`write`)로 나눈다.
  - 검사는 지금 저장 검사 그대로다. 엄격 파싱, `validate_graph`, 켜진 패치를 합친 턴 없는 고리 검사다.
  - 검사가 통과하면 `checked` 값을 낸다. `checked` 는 `check` 만 만들 수 있다.
  - 쓰기는 `checked` 만 받는다. 검사하지 않은 문서는 쓸 수 없다.
- 저장도 이 검사를 거친다. 그래서 도우미가 받은 초안과 사람이 저장하는 초안은 같은 규칙을 지난다.
- 초안을 받은 뒤 저장하기 전에 다른 패치가 켜질 수 있다. 그래서 저장할 때 다시 검사한다.

### 2.5 초안이 화면에 들어가는 길

- 서버는 받은 초안을 패치 모양(GraphQL `PatchbayPatch`)으로 돌려준다. 대시보드는 TOML 을 읽지 않는다.
- 서버가 그래프 차이도 같이 낸다. 편집 중 초안과 견줘 더한 것과 뺀 것이다.
  - 모듈은 주소로 견준다.
  - 케이블은 id 가 아니라 (출발 잭, 도착 잭, wake, 필터)로 견준다. 런타임이 케이블 id 를 바꿔도 같은 케이블이다.
- 랙은 차이를 보여 준다. 사람이 「초안으로 쓰기」를 누르면 편집 중 초안을 바꾼다(`draft`·`isNewPatch`·`dirty`, `dashboard/src/workspaces/lanes/patchbay-rack.ts:567-573`).
- 런타임은 켜짐(`enabled`)을 정하지 못한다. 서버가 제안의 값을 덮어쓴다.
  - 새 패치로 받은 초안은 꺼진 채로 들어간다.
  - 이미 있는 패치를 고친 초안은 그 패치의 켜짐을 그대로 둔다.
  - 그래서 처음 만든 패치는 사람이 켜야 돈다. 고리를 잘못 만든 초안이 저장과 동시에 돌지 않는다.
- 패치 id 도 같다. 고치는 패치면 그 id 를 그대로 쓴다. 새 패치면 런타임이 낸 id 를 쓰고, 저장할 때 지금처럼 검사한다.

### 2.6 GraphQL 과 권한

- 입구는 mutation 하나다. `askPatchAssistant(runtimeId:, question:, draftToml:)`.
- 결과는 union 이다.

| 타입 | 언제 | 담는 것 |
|---|---|---|
| `PatchAssistantProposed` | 받은 초안이 있다 | 초안(`PatchbayPatch` 모양), 그래프 차이, 런타임의 답글 |
| `PatchAssistantReplied` | 초안 없이 답했다 | 런타임의 답글 |
| `PatchAssistantRefused` | 턴을 시작하지 않았다 | 이유 enum: 사람이 아님, 그 사람의 런타임이 아님, 서버 도구를 달 수 없는 종류, 자체 도구를 끌 수 없는 종류, 패치베이를 읽을 권한 없음, 편집 중 초안을 읽지 못함 |
| `PatchAssistantFailed` | 턴이 실패했다 | 런타임이 낸 오류 |

- 새 타입은 Node 가 아니다. `id` 라는 이름의 칸을 두지 않는다(task-4486 권고).
- `draftToml` 은 TOML 문자열이다. 패치를 받는 다른 입구(`savePatch`, `patchbayDock`)와 같다. 편집기가 구조 입력으로 옮길 때 세 입구를 같이 옮긴다.
- 권한은 두 가지를 다 본다. 둘 다 resolver 가 받는 `caller`(`Auth_gate.authenticated` 의 principal·pat_binding·role)에 있다.
  1. 런타임이 그 사람 것이다.
     - `Runtime_account_access.request` 에 생성자 `Patch_assistant_turn { owner; pat; runtime_id }` 를 더한다.
     - PAT 이면 그 범위에 그 런타임, `Direct` 채널, `Effect.Invoke_model` 이 있어야 한다.
     - 사람이 아닌 caller(서비스, player)는 거절한다.
  2. 패치베이를 읽을 수 있다. `patchbay_catalog` 가 패치베이를 읽기 때문이다.
     - mutation 을 GraphQL 권한 표(`authorize_entry`, `lib/graphql_api.ml:1502`)에 `CanReadState` 로 올린다.
     - 그래서 역할과 권한 좁힘(`narrowing`)을 다른 필드와 같은 길로 본다.
- 두 도구에는 `Effect.Use_tool` 을 묻지 않는다. 둘 다 패치베이를 읽기만 하고, 그 읽기는 2번이 이미 본다.
- 저장 권한은 묻지 않는다. 도우미는 초안만 낸다. 저장은 지금 저장 경로의 권한을 따른다.
- 비용은 고른 런타임의 계정이 낸다. 서버는 새 한도를 두지 않는다.

## 3. 평가를 먼저 둔다

- 런타임을 부르는 코드보다 평가 세트를 먼저 넣는다.
- 평가 세트를 고치는 PR 은 프롬프트와 도구를 같이 고치지 않는다. 평가 기준을 도우미 코드와 함께 바꾸지 못하게 하려는 것이다.
- 경우 하나는 `test/fixtures/patch_assistant_eval/<case>.toml` 파일 하나다.
  - `request`: 한국어 요청 한 줄.
  - `catalog`: 그 경우의 고정 카탈로그(Keeper·그룹·도구 이름, 켜진 패치). 운영 설정을 읽지 않는다.
  - `expected`: 정답 그래프, 또는 「초안 없음」.
- 판정은 결정론이다.
  - 받은 초안의 그래프가 정답과 같으면 통과다.
  - 그래프 비교는 §2.5 의 차이와 같은 함수를 쓴다. id 와 패치 이름은 보지 않는다.
  - 「초안 없음」이 정답이면, 받은 초안이 없고 답글이 비어 있지 않아야 통과다.
- 처음 경우는 스무 개다. 아래를 고루 넣는다.
  - Keeper 하나: 턴이 끝나면 다시 깨우기, Goal 이 `executing` 으로 돌아오면 깨우기.
  - Task: 끝나면 리뷰어 깨우기, 제출되면 그룹에서 한 명에게 보내기.
  - 판정: 거절되면 작업을 만든 Keeper 깨우기.
  - 만들 수 없는 요청: 없는 Keeper, 울리지 않는 사건.
- `Patch_assistant` 는 턴을 돌리는 함수를 인자로 받는다. 결정론 부분과 모델 호출을 나누려는 것이다.
  - mutation 은 계정 검사를 지난 런타임 호출을 넘긴다.
  - 평가 실행기는 고정 카탈로그와 고른 런타임 호출을 넘긴다. 자기 기계에서 자기 런타임으로만 돌리므로 계정 검사를 거치지 않는다.
  - CI 는 정해진 도구 호출을 내는 가짜 함수를 넘긴다.
- CI 는 모델을 부르지 않는다. CI 가 보는 것은 셋이다.
  - 모든 경우가 파서를 지난다.
  - 판정 함수.
  - 가짜 런타임으로 도구를 왕복하는 길. 카탈로그 읽기 → 제안 거절 → 고쳐 제안 → 받음.
- 실제 런타임 평가는 로컬 빌드를 할 수 있는 사람이나 Keeper lane 이 돌린다. 런타임 id 와 경우별 통과·실패를 PR 본문에 붙인다.
- 대화창 PR(§5 의 D)은 이 기준을 넘긴 결과가 있어야 병합한다. 고를 수 있는 런타임 하나 이상이 스무 경우 중 열여덟 이상 통과한다. 경우마다 한 번만 돌린다.

## 4. 하지 않는 것

- 런타임에게 패치를 저장하거나 켜는 도구를 주지 않는다.
- Keeper 가 패치를 고치는 MASC 도구를 더하지 않는다. 사람 없이 패치가 바뀌는 길이라 따로 정한다.
- 대화 기록을 서버나 Keeper 기억에 남기지 않는다.
- 대시보드에 TOML 파서를 넣지 않는다.
- 놓기(`Query.patchbayDock`)를 런타임 도구로 주지 않는다. 초안을 내는 길은 `patchbay_propose` 하나다.
- 설치 런타임을 쓰지 않는다(§2.2).

## 5. 단계

| 층 | 내용 | 확인 |
|---|---|---|
| R | 이 RFC | 문서 검토 (frontmatter·링크 확인) |
| E | 평가 세트, 그래프 비교 함수, 판정 함수 | 새 suite `test_patch_assistant_eval` |
| S1 | `Patchbay_toml.check` 와 `checked` 만 받는 `write`, 출발 잭 `produced` 검사 | `test_patchbay_*` |
| S2 | `Patch_assistant`: 도구 둘, 프롬프트, `Runtime_account_access.Patch_assistant_turn`, mutation | 가짜 런타임 왕복 suite, `test_graphql_api` |
| D | 대화창: 런타임 고르기, 질문, 차이 보기, 초안으로 쓰기 | dashboard 검사, §3 기준 |

- 모든 층은 stages §7 의 P 스택 뒤에 둔다.
  - 그 전에는 울리지 않는 잭이 많다. 도우미가 그럴듯하지만 아무 일도 안 하는 초안을 낸다.
- E 는 P 스택이 잭 문법을 정한 바로 뒤에 넣는다. S1·S2·D 는 E 뒤다.

## 6. 확인할 것

- 운영자 계정의 자기 런타임 목록이 비어 있지 않은지. 비어 있으면 운영자는 계정을 먼저 이어야 도우미를 쓸 수 있다. S2 를 시작할 때 `masc_my_runtimes` 로 확인한다. 이 RFC 를 쓰면서는 확인하지 못했다.
- 턴이 길면 앞단 프록시가 응답을 먼저 끊을 수 있다. S2 에서 개인 Keeper 턴이 같은 문제를 어떻게 다루는지 보고 같은 방식을 따른다.
- 지금 고를 수 있는 런타임은 Claude Code 하나다(§2.2). 그래서 §3 기준은 Claude Code 로 닿아야 한다. 닿지 않으면 프롬프트와 도구를 고친다. 기준은 낮추지 않는다.
