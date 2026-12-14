---
rfc: "a-production-template-brings-qualified-desks-and-typed-checks"
title: "제작 템플릿이 책상을 싣고, 책상은 앉을 자격을 묻고, 검사는 타입 있는 판정을 낸다"
status: Draft
created: 2026-12-14
updated: 2026-12-14
author: claude
related: ["patchbay-stages-first-class-modules-across-bays", "keeper-group-is-a-config-file-that-names-its-goals", "a-patch-cable-connects-named-jacks-across-modules", "a-goal-states-its-measure-as-a-typed-value"]
---

# RFC a-production-template-brings-qualified-desks-and-typed-checks: 제작 템플릿이 책상을 싣고, 책상은 앉을 자격을 묻고, 검사는 타입 있는 판정을 낸다

- 상태: **초안.** 구현은 이 RFC 가 병합된 뒤 Native Stack 으로 한다(§6).
- 기준 코드 좌표: `origin/main` `440437b1e11`.

## 0. 요약

외부 제작 흐름 하나를 Patchbay 위로 옮겨 보았다. 개념 설명 페이지 한 장을 요청에서 게시까지 만드는 흐름이고, 조사·설계·그림·검사·검수·게시로 이어진다. 흐름은 지금 패치의 낱말 네 종류로 다 쓸 수 있었다. 입구, 그룹, Task 신호, Goal 이다. 모자란 것은 언어가 아니라 낱말이었다.

1. **템플릿이 책상을 싣는다.** 템플릿은 지금 패치 파일 한 장이다. 템플릿이 쓰는 그룹 파일도 같이 싣게 한다. 형식은 지금 그룹 파일 그대로다(§4 D1).
2. **책상은 앉을 자격을 묻는다.** 그룹이 필요한 연결 서비스와 샌드박스 이미지를 적는다. 자격이 모자란 구성원에게는 그룹으로 가는 케이블이 전하지 않는다(§4 D2).
3. **검사는 타입 있는 판정을 낸다.** 그룹이 검사 명령을 적는다. Keeper 는 실행만 부른다. 결과는 `passed | failed | stopped` 닫힌 합으로 읽어 기록하고, 세 출력 잭으로 울린다(§4 D3).
4. **실패 집합이 줄었는지는 게이트 낱말이다.** `failures_shrank` 를 더한다. 고치기 고리를 횟수 없이 끝낼 수 있게 한다. 쓸지는 템플릿이 고른다(§4 D4).
5. **`web` 샌드박스 이미지를 싣는다.** Node 와 브라우저 검사가 필요한 책상의 자격이 된다(§4 D5).

새 DSL 은 만들지 않는다. 패치 TOML 이 이미 DSL 이다(§4 D0).

## 1. 2026-12-14 기준 동작

### 1.1 템플릿은 패치 한 장이다

- 템플릿은 `config/patch-templates/<id>.toml` 이고 저장된 패치와 같은 파서로 읽는다(`lib/patchbay_templates.mli`).
- 하위 폴더의 파일은 템플릿 스캔이 거절한다(같은 파일의 `Invalid_file_name`).
- 템플릿의 그룹 이름은 역할 자리다. 대시보드가 자리를 실제 그룹으로 바꾸게 한다(`dashboard/src/workspaces/lanes/patchbay-stage-reseat.ts`). 그룹은 운영자가 따로 만든다.
- 그래서 흐름 하나를 꾸리려면 그룹 파일, 그룹 지시문, Keeper 선언, 패치를 따로 만들어야 한다.

### 1.2 그룹은 아무 Keeper 나 받는다

- Keeper 는 선언의 `group` 칸 하나로 그룹 하나에 속한다(`lib/keeper/keeper_types_profile.mli:208`).
- 그룹 파일의 칸은 `name`, `description`, `instructions`, `goals` 넷이다. 모르는 칸은 거절한다(`lib/patchbay/keeper_group_config.ml:150-190`).
- 그룹 지시문은 구성원 Keeper 의 시스템 프롬프트에 들어간다(`lib/keeper/keeper_prompt.ml:106-118`). 역할을 그룹에 적으면 Keeper 는 아무나 그 자리에 앉을 수 있다.
- 그룹으로 가는 케이블은 구성원을 한 가지 기준으로만 거른다. 운영자 패치만 받는 구성원이다(`lib/patchbay/patchbay_engine.ml:577-620`). 연결 서비스나 샌드박스는 보지 않는다.
- 연결 서비스는 Keeper 마다 붙는다(`config/identity/*.toml`, `Keeper_identity_tools.attached_provider_ids`). 지금 연결 목록은 패치 전달과 상관이 없다.

### 1.3 검사 결과는 글로 남는다

- Task 판정 권한은 시스템 LLM 검증기나 사람 운영자다. 패치 안의 그룹이 아니다(`docs/guides/patchbay-office-scenarios.md` 1절).
- 결정론 검사(빌드, 타입 검사, 브라우저 검사)를 Keeper 가 돌리면 결과는 Keeper 의 글과 증거로 남는다. 검증기는 그 글을 읽고 판정한다.
- 도구 잭은 `succeeded`·`failed` 둘뿐이다(`lib/patchbay_stage/patchbay_first_class.ml:328-367`). 도구 실행이 실패했는지를 말할 뿐, 검사가 무엇을 통과하지 못했는지는 말하지 않는다.

### 1.4 고리 규칙

- 아무도 고르지 않는 사건만으로 닫히는 고리는 저장 때 거절된다. 근거는 Rocq 증명이다(`proofs/patchbay_loop/PatchbayLoopLaws.v`, `no_delivery_leads_back_no_loop`).
- Task 만들기·제출과 판정은 Keeper 가 고른 사건이다(`lib/patchbay/patchbay_loop.ml:113-125` 의 `OP_Other`). 그래서 만들고 → 검사하고 → 고치는 고리는 저장된다.
- 그런 고리가 끝나는지는 구조로 정해지지 않는다. 매 바퀴 Keeper 의 선택에 달렸다.

### 1.5 샌드박스 이미지

- 실린 이미지는 `base` 와 `ocaml` 이다(`config/sandbox-images.toml`).
- `base` 에는 Node 도 브라우저도 없다(`sandbox-images/base/Dockerfile`).

## 2. 문제

1. 템플릿을 골라도 흐름이 돌지 않는다. 그룹과 지시문을 운영자가 손으로 만든다.
2. 바깥 연결이 필요한 자리(예: Cloudflare 로 게시)에 그 연결이 없는 Keeper 가 앉아도 막을 길이 없다. 연결이 끊긴 뒤에도 일이 그 Keeper 에게 간다. 실패는 그 Keeper 의 턴 안에서야 드러난다.
3. 결정론 검사의 결과가 LLM 의 글이 된다. "검사를 통과했다"는 Keeper 의 말과 명령의 종료 결과가 구분되지 않는다. 키 유출 검사처럼 LLM 이 판단하면 안 되는 결과도 같은 길을 간다.
4. 고치기 고리를 끝내는 길이 Keeper 의 선택뿐이다. 횟수로 끝내는 것은 헌법이 막는다(`forbidden#budget_gate`).

## 3. 모양: 일 책상 + 검사 책상 + 되돌림

```mermaid
flowchart LR
  in[입구] --> intake[접수]
  intake --> d[설계] --> dc{설계 검사}
  dc -- 고칠 일 --> d
  dc -- 통과 --> sb[스토리보드] --> b[그림] --> g{검사}
  g -- 고칠 일 --> b
  g -- 통과 --> r{검수}
  r -- 고칠 일 --> b
  r -- 통과 --> goal((Goal 사람 확인))
  g -- 멈춤 --> goal
  goal -- 확인 --> pub[게시]
```

| 모듈 | 패치에서 하는 일 |
|---|---|
| 입구 (`board:<sub>`, 웹훅 Add-on) | 바깥 요청이 들어온다 |
| 책상 (`group:*`) | 일을 하거나 검사한다 |
| 작업 신호 (Task) | 만들기는 고칠 일 요청, 제출·승인은 앞으로 |
| Goal | 결과물 하나의 끝. 사람이 확인하면 내보내고, 막히면 사람에게 |

- 책상마다 신호의 뜻이 하나로 정해진다. 검사 책상의 `task_created` 는 언제나 "고칠 일"이다. 그래서 케이블은 신호가 어느 책상에서 났는지만 보면 된다. 문자열을 비교하지 않는다.
- 게시처럼 되돌릴 수 없는 일은 Goal 의 사람 확인 뒤에 둔다. `domain:goals.out.completed` 가 게시 책상을 깨운다.
- 같은 단위가 다른 흐름에도 맞는다. 기고문은 초고 → 사실 확인 → 편집장, QA 는 테스트 작성 → 커버리지 검사다.

## 4. 결정

### D0. 새 DSL 을 만들지 않는다

책상 그래프를 적는 언어를 따로 두고 패치로 펼치는 방식은 쓰지 않는다.

- 새 언어의 의미를 다시 증명해야 한다. 지금 고리 증명은 패치에만 닿는다.
- 거절 오류와 통과 기록이 펼친 케이블을 가리킨다. 사람이 쓴 것과 도는 것이 갈라진다.
- 헌법의 Facade 규칙(`engineering/facade`)이 경계하는 모양이다.

모자란 것은 지금 언어의 낱말로 더한다. D1~D5 가 그 낱말이다.

### D1. 템플릿이 책상을 싣는다

```text
config/patch-templates/
├── make-and-review.toml              # 지금처럼 패치만 있는 템플릿
└── concept-page-workshop/            # 책상을 싣는 템플릿
    ├── patch.toml                    # 지금 패치 형식 그대로
    └── groups/
        ├── workshop-draft.toml       # 지금 그룹 파일 형식 그대로
        └── workshop-check.toml
```

- 폴더 템플릿의 id 는 폴더 이름이다. `patch.toml` 은 `Patchbay_toml.parse_toml` 로, `groups/*.toml` 은 `Keeper_group_config.parse_toml` 로 읽는다. 새 파서를 만들지 않는다.
- `patch.toml` 의 `group:<id>` 는 같은 템플릿의 `groups/<id>.toml` 을 가리켜야 한다. 실리지 않은 그룹을 가리키면 그 템플릿을 거절한다.
- 템플릿 시험은 지금처럼 모든 템플릿을 파서와 그래프 검사에 통과시킨다. 폴더 템플릿은 그룹 파일까지 읽는다.
- 적용 순서:
  1. 대시보드가 그룹 id 가 지금 워크스페이스의 그룹과 겹치는지 본다. 겹치면 지금의 자리 바꾸기(`Query.patchbayReseat`)로 이름을 바꾼다.
  2. 그룹을 `saveKeeperGroup` 으로 만든다.
  3. 패치를 꺼진 채(`enabled = false`) `savePatch` 로 저장한다.
- Keeper 선언은 템플릿에 싣지 않는다. 그 자리에 앉을 Keeper 는 운영자가 고르거나 만든다. 런타임, 계정, 엔드포인트는 워크스페이스마다 다르다.

### D2. 책상은 앉을 자격을 묻는다

```toml
[group]
name = "게시"
description = "사람이 확인한 결과물을 내보낸다"
instructions = "..."
goals = []

[requires]
identity = ["cloudflare", "github"]   # config/identity/<id>.toml 의 id
sandbox_image = "web"                 # config/sandbox-images.toml 의 이름
```

- `[requires]` 는 고를 수 있는 칸이다. 없으면 지금과 같다.
- 값은 정해진 목록에서만 받는다. `identity` 는 실린 `config/identity/*.toml` 의 id, `sandbox_image` 는 `config/sandbox-images.toml` 의 이름이다. 모르는 값이면 그룹 파일을 거절한다.
- Keeper 가 `group` 칸에 그 그룹을 적는 것은 막지 않는다. 대신 자격이 모자란 동안에는 앉은 구성원으로 세지 않는다.
  - 연결: `Keeper_identity_tools.attached_provider_ids` 에 그 id 가 있고 그 서비스가 켜져 있다.
  - 샌드박스: Keeper 선언의 `sandbox_image` 가 그 이름이다.
- 그룹으로 가는 케이블은 운영자 패치 거르기(`patchbay_engine.ml:577-620`) 옆에서 자격으로 한 번 더 나눈다.
  - 자격이 모자란 구성원만 남으면 전하지 않는다. 통과 기록에 새 이유 `Withheld_unqualified` 와 모자란 자격을 적는다.
  - `dispatch_one`, `route_owner`, `broadcast`, `quorum:<k>` 모두 같다. 합동 인원을 셀 때도 자격 있는 구성원만 센다.
- 엔진은 사건 사이에 기억하지 않는다. 자격은 명단을 만들 때마다 다시 읽는다. 연결 목록을 읽지 못하면 그 구성원은 자격 모자람이 아니라 `Withheld_gate_unread` 와 같은 「읽지 못함」으로 적는다. 모르는 것을 없는 것으로 세지 않는다.
- 대시보드 그룹 카드는 구성원마다 모자란 자격을 보인다.

### D3. 검사는 타입 있는 판정을 낸다

```toml
[check]
argv = ["npm", "run", "check:masc"]   # 그룹이 정한다. Keeper 는 바꾸지 못한다
```

- 그룹 파일에 `[check]` 가 있으면 그 그룹의 구성원은 검사 도구(이름은 구현 PR 에서 정함)를 부를 수 있다.
  - 도구 인자는 검사할 Task 하나다.
  - masc 는 그 Keeper 의 샌드박스에서 그룹이 정한 `argv` 를 돌린다. Keeper 는 명령을 고르지 못한다. 평가 기준을 에이전트가 바꾸지 못하게 하려는 것이다.
- 명령은 표준 출력 마지막 줄에 판정 하나를 JSON 으로 낸다.

  ```json
  {"result": "passed"}
  {"result": "failed", "steps": ["render", "text-overlap"]}
  {"result": "stopped", "reason": "secret string in page"}
  ```

  - 닫힌 합으로 읽는다. 모르는 `result`, 빈 `steps`, 없는 `reason` 은 판정이 아니다. 그때 도구는 실패로 끝나고 아무 잭도 울리지 않는다. 판정을 편한 기본값으로 바꾸지 않는다(`strict_parse_no_default`).
  - `failed` 는 고칠 수 있는 실패, `stopped` 는 고쳐서 될 일이 아닌 실패다. 어느 쪽인지는 명령이 정한다.
- 판정은 append-only 기록에 남는다. 칸은 검사한 Task, 그 Task 의 Goal, 그룹, 판정, 실행한 Keeper, 시각이다. 기록이 사실의 근거다. 행동을 정하는 장치가 아니다.
- 그룹과 Keeper 모듈에 출력 잭 셋을 더한다. `out.check_passed`, `out.check_failed`, `out.check_stopped` 이고 `Task_ref`·`Goal_ref` 를 싣는다.
- 고리 규칙: 검사는 Keeper 가 도구를 불러서 생긴 사건이다. 세 잭은 `OP_Other` 로 분류한다(`patchbay_loop.ml:113-125`). Rocq 정의는 바뀌지 않는다.
- 믿음의 경계: 명령은 Keeper 가 고친 작업 폴더에서 돈다. 검사 스크립트 자체를 작업이 고치지 못하게 하는 것은 그 프로젝트의 일이다. 예를 들어 검사 명령이 하네스 파일이 기준 커밋과 같은지부터 본다. masc 는 명령을 고르지 못하게 할 뿐이다.

### D4. 실패 집합이 줄었는지는 게이트 낱말이다

```toml
[[cables]]
id = "check-failed-back-to-draft"
from = "group:workshop-check.out.check_failed"
to = "group:workshop-draft.in.route_owner"
gate = "failures_shrank"

[[cables]]
id = "check-failed-not-shrinking-to-lead"
from = "group:workshop-check.out.check_failed"
to = "keeper:workshop-lead.in.inbox"
gate = "not(failures_shrank)"
```

- `failures_shrank` 는 사건을 낸 검사 기록과 같은 Goal·같은 그룹의 바로 앞 기록을 견준다.
  - 앞 기록이 없거나 `passed` 면 참이다. 첫 실패다.
  - 앞 기록이 `failed` 이고 지금 `steps` 가 앞 `steps` 의 진부분집합이면 참이다.
  - 그 밖은 거짓이다.
- 유한 집합의 진부분집합 사슬은 반드시 끝난다. 그래서 이 게이트를 단 고치기 고리는 끝난다. 이 정리를 `proofs/` 에 더하고 추출한다.
- 횟수를 세지 않는다. 실제 실패 상태로만 정한다.
- 기록을 읽지 못하면 지금 게이트처럼 `Withheld_gate_unread` 로 남긴다.
- 쓸지는 템플릿이 고른다. 이 게이트를 달지 않은 고리는 지금처럼 Keeper 의 선택으로 끝난다.
- 지금 게이트 낱말은 사건 밖의 상태를 읽는다(`approval_clear`, `group_has_idle:<g>`, `goal_phase:<id>=<phase>`). `failures_shrank` 는 사건이 가리키는 기록을 읽는 첫 낱말이다. 검사 잭 밖에서 오는 사건에 달면 저장을 거절한다.

### D5. `web` 샌드박스 이미지

- `sandbox-images/web/Dockerfile` 에 Node LTS 와 Playwright Chromium 을 넣는다. `config/sandbox-images.toml` 에 `path` 와 `read_roots` 를 적는다.
- 버전 고정은 프로젝트가 정한다. 이미지는 Node 주 버전 하나를 싣는다.
- 이미지를 바꾸는 PR 은 changelog 에 다시 빌드하고 promote 하라고 적는다(`config/sandbox-images.toml` 머리 주석).

## 5. 다른 방법과 고르지 않은 이유

| 방법 | 고르지 않은 이유 |
|---|---|
| 책상 그래프 DSL 을 패치로 펼치기 | D0 |
| 외부 러너를 지휘자로 두고 세션만 Keeper 에게 넘기기 | 흐름이 패치 밖 러너 코드에 남는다. 러너가 다음 세션을 냈다는 사실은 파일 변화라 Add-on 없이는 사건이 되지 않는다 |
| 검사를 Add-on 동작으로 | host 의 Add-on 은 Keeper 샌드박스의 작업 폴더를 보지 못한다. `operator_authority` 가 있어야 한다. 바깥에서만 볼 수 있는 검사에는 지금처럼 Add-on 을 쓴다 |
| 검사 결과를 검증기 LLM 이 판정 | 결정론 결과를 글로 바꿨다가 다시 읽는다. 문제 3 그대로다 |
| 고치기를 횟수로 끝내기 | `forbidden#budget_gate` |
| 자격을 운영자가 손으로 지키기 | 지금도 된다. 하지만 연결은 나중에 끊기거나 만료된다. 끊긴 Keeper 에게 일이 가면 실패가 턴 안에서야 드러난다 |
| Keeper 가 앞 검사 기록을 읽고 실패가 줄었는지 판단 | 할 수 있다. 하지만 집합 비교는 판단이 아니라 계산이다. 고리가 끝나는지가 LLM 판단에 달린다 |

## 6. 단계와 확인 방법

한 층이 PR 하나다. 맨 아래 층만 `main` 을 base 로 한다.

| 층 | 내용 | 확인 |
|---|---|---|
| 1 | 그룹 `[requires]` 파싱, 명단의 자격 나누기, `Withheld_unqualified`, 대시보드 표시 | 자격 모자란 구성원만 있는 그룹으로 가는 케이블이 그 이유로 통과 기록을 남긴다(엔진 시험) |
| 2 | 폴더 템플릿 스캔, `Query.patchbay.templates` 에 그룹, 대시보드 적용(그룹 → 패치) | 실린 템플릿이 모두 읽히고, 없는 그룹을 가리키는 템플릿은 거절된다 |
| 3 | 검사 도구, 판정 기록, 세 출력 잭 | 그룹이 정한 명령의 세 판정이 각각 다른 잭으로 울리고, 모르는 판정은 아무 잭도 울리지 않는다 |
| 4 | `failures_shrank` 와 Rocq 정리 | 진부분집합일 때만 참이고, 같거나 새 실패가 섞이면 거짓이다. 정리가 `proofs/` 검사를 통과한다 |
| 5 | `web` 이미지 | 이미지 안에서 Node 와 Chromium 이 뜬다 |
| 6 | 개념 설명 페이지 제작소 템플릿, 두 번째 템플릿(기고문) | 두 템플릿을 엔진에 올려 걸어 본다(`test/fixtures/patchbay_scenarios/` 처럼). 두 번째 템플릿은 엔진 코드를 바꾸지 않는다 |

## 7. 성공 조건

1. 제작소 템플릿 하나를 적용하고 Keeper 를 앉히면, 요청 한 건이 사람 확인 대기까지 사람 손 없이 간다. 운영에서 한 번 재고 통과 기록과 Goal 단계 기록을 PR 본문에 붙인다.
2. 두 번째 템플릿이 엔진 코드를 바꾸지 않고 같은 낱말로 돈다.
3. `failures_shrank` 를 단 고치기 고리는 실패 집합이 줄지 않으면 사람 쪽 케이블로 간다.

## 8. 남는 것

- **맥락 없이 여는 검수**: 어떤 검수는 앞 작업의 맥락 없이 해야 한다. 작성자와 다른 Keeper 가 검수하면 그 조건은 지킨다. 다만 검수 Keeper 에게 쌓이는 다른 작업의 기억이 판정을 기울이는지는 재지 않았다.
- **모델 하한을 자격으로 둘지**: 단계마다 모델 등급 하한을 두는 흐름이 있다. masc 는 Provider·Model Free 가 원칙이라 자리가 모델을 고르는 것이 맞는지 따로 정한다.
- **검사 명령이 무엇을 검사할지 받는 방법**: 도구 인자는 Task 하나다. 명령이 그 Task 의 결과물 위치(예: git 가지)를 받는 길은 구현 PR 에서 정한다. 후보는 둘이다. Task 의 정해진 칸을 환경 변수로 넘기거나, 그룹이 받을 인자 모양을 선언한다.
- **Keeper 하나는 그룹 하나**: 한 Keeper 가 책상 둘을 겸할 수 없다. 작은 워크스페이스에서 불편하면 따로 다룬다.
- **`domain:goals` 는 모든 Goal 에 울린다**: 게시 책상이 다른 흐름의 Goal 완료에도 깨어난다. 필터가 필요하면 따로 다룬다.
- **넘길 때 드는 시간**: 책상을 넘길 때마다 깨우는 시간과 검증기 판정 시간이 더 든다. 단계 6 에서 잰다.
