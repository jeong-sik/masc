---
rfc: "a-production-template-brings-qualified-desks-and-typed-checks"
title: "제작 템플릿이 책상을 싣고, 책상은 앉을 자격을 묻고, 검사는 타입 있는 판정을 낸다"
status: Draft
created: 2026-12-14
updated: 2026-12-17
author: claude
related: ["patchbay-stages-first-class-modules-across-bays", "keeper-group-is-a-config-file-that-names-its-goals", "a-patch-cable-connects-named-jacks-across-modules", "a-goal-states-its-measure-as-a-typed-value"]
---

# RFC a-production-template-brings-qualified-desks-and-typed-checks: 제작 템플릿이 책상을 싣고, 책상은 앉을 자격을 묻고, 검사는 타입 있는 판정을 낸다

- 상태: **초안.** 구현은 이 RFC 가 병합된 뒤 Native Stack 으로 한다(§6).
- 기준 코드 좌표: `origin/main` `75d7ccaa49e`.

## 0. 요약

외부 제작 흐름 하나를 Patchbay 위로 옮겨 보았다. 개념 설명 페이지 한 장을 요청에서 게시까지 만드는 흐름이고, 조사·설계·그림·검사·검수·게시로 이어진다. 흐름은 지금 패치의 모듈 네 종류로 다 쓸 수 있었다. 입구, 그룹, Task 신호, Goal 이다. 모자란 것은 언어가 아니라 낱말이었다.

1. **템플릿이 책상을 싣는다.** 템플릿 폴더가 패치 한 장과 그 패치가 쓰는 그룹 파일을 같이 싣는다. 서버가 한 번에 적용한다(§4 D1).
2. **책상은 앉을 자격을 묻는다.** 그룹이 필요한 연결 서비스를 적는다. 대시보드가 구성원마다 모자란 자격을 보이고, 자리에 앉힐 Keeper 를 고를 때 자격 있는 Keeper 를 먼저 보인다. 거절은 하지 않는다. 막을 수 있는 자리가 선언 저장 하나뿐인데, 그 자리는 지키는 불변식이 없다(§4 D2).
3. **검사는 타입 있는 판정을 낸다.** 그룹이 이름 붙은 검사 정의(명령, 하네스 다이제스트, 단계 목록, 도는 상자)를 정한다. 검사는 정의가 이름 붙인 검사 상자에서 masc 가 돌린다. 검사 상자는 runtime.toml 의 SSH endpoint 이고, 어느 Keeper 의 상자도 아니다. 들어가는 것은 masc 가 묶은 결과물 사본과 고정된 하네스뿐이다. 판정은 닫힌 합으로 기록되고 잭 셋으로 울린다. 판정이 아닌 출력도 잭 하나로 울린다. 같은 사슬에서 실패가 줄지 않으면 masc 가 판정을 「멈춤」으로 적는다. 그래서 고치기 고리는 횟수를 세지 않고도 단계 수 안에 통과하거나 사람에게 간다. 앞 기록을 읽지 못한 실패는 「진척 모름」으로 따로 보인다(§4 D3).
4. **검사 상자 안내서를 싣는다.** Node 와 브라우저가 필요한 검사를 돌릴 상자를 운영자가 준비하는 방법이다(§4 D4).
5. **검수 반려도 줄어야 한다.** 반려가 결함 id 목록을 실으면 masc 가 앞 반려와 견준다. 줄지 않으면 `verdict_stopped` 가 울린다. 그래서 줄어든 반려는 첫 목록의 길이를 넘지 못하고, 그 뒤 목록을 실은 반려는 사람에게 간다(§4 D5).

새 DSL 은 만들지 않는다. 패치 TOML 이 이미 DSL 이다(§4 D0).

## 1. 2026-12-14 기준 동작

### 1.1 템플릿은 패치 한 장이다

- 템플릿은 `config/patch-templates/<id>.toml` 이고 저장된 패치와 같은 파서로 읽는다(`lib/patchbay_templates.mli`).
- 하위 폴더의 파일은 템플릿 스캔이 `Invalid_file_name` 으로 거절한다.
- 템플릿의 그룹 이름은 역할 자리다. 대시보드가 자리를 실제 그룹으로 바꾼다(`Query.patchbayReseat`).
- 대시보드의 프리셋 적용 시트는 없는 그룹을 만든다. 그룹 이름·설명·지시문은 대시보드 코드에 적혀 있다(`dashboard/src/workspaces/lanes/patchbay-presets.ts`, 프리셋 11개, 그룹 25개). 같은 id 그룹이 이미 있으면 그대로 쓴다(`patchbay-preset-roles.ts`).
- 그래서 그룹 내용은 서버 템플릿에 없다. 새 흐름을 올리려면 패치는 템플릿에, 그룹 내용은 대시보드 코드에 따로 써야 하고, 다른 클라이언트는 그룹 내용을 볼 수 없다.

### 1.2 그룹은 아무 Keeper 나 받는다

- Keeper 는 선언의 그룹 칸 하나로 그룹 하나에 속한다(`lib/keeper/keeper_types_profile.mli:110` `declared_group`).
- 그룹 파일은 `[group]` 표 하나이고 칸은 `name`, `description`, `instructions`, `goals` 넷이다. 모르는 칸과 다른 표는 거절한다(`lib/patchbay/keeper_group_config.ml:150-230`).
- 그룹 지시문은 구성원 Keeper 의 시스템 프롬프트에 들어간다(`lib/keeper/keeper_prompt.ml:106-118`). 역할을 그룹에 적으면 그룹에 든 Keeper 는 모두 그 역할을 받는다.
- 그룹 저장 mutation `saveKeeperGroup` 은 그 네 칸만 받는다(`schema.graphql:1505`).
- 연결 서비스는 Keeper 마다 붙는다(`config/identity/*.toml`). 어느 서비스를 붙였는지는 `Keeper_identity_tools.attached_provider_ids` 로 읽는다. Keeper 의 모든 계정을 본다. 이 목록은 붙일 때와 운영자가 요청할 때 적어 둔 카탈로그에서 온다. 토큰이 아직 통하는지는 보지 않는다(`lib/keeper/keeper_identity_tools.mli:1-13`).
- 지금은 그룹에 드는 일과 연결 서비스 사이에 아무 관계가 없다.
- 비슷한 선례가 있다. Keeper 가 고른 샌드박스 이미지가 카탈로그에 없으면 그 Keeper 는 뜨기 전에 거절된다(`lib/keeper/keeper_sandbox_image_admission.mli`).

### 1.3 검사 결과는 글로 남는다

- Task 판정 권한은 시스템 LLM 검증기나 사람 운영자다. 패치 안의 그룹이 아니다. 반려는 케이블 없이 제출한 Keeper 에게 돌아간다(`docs/guides/patchbay-office-scenarios.md` 1절).
- 결정론 검사(빌드, 타입 검사, 브라우저 검사)를 Keeper 가 자기 작업 폴더에서 돌리면 결과는 Keeper 의 글로 남는다. 어떤 트리를 어떤 하네스로 검사했는지도 Keeper 가 정한다.
- 도구 잭은 `called`, `succeeded`, `failed` 셋이다(`lib/patchbay_stage/patchbay_first_class.ml:327-329`). 도구 실행이 실패했는지를 말할 뿐, 검사가 무엇을 통과하지 못했는지는 말하지 않는다.

### 1.4 masc 가 이미 가진 세 부품

- **제출 때 파일을 잡아 둔다.** Task 를 제출할 때 `artifact:<경로>` 증거는 그 순간의 파일을 사본으로 남긴다. 텍스트는 64 MiB 까지 받고, 큰 것은 내용 주소 블롭 저장소에 통째로 둔다(`lib/workspace/workspace_verification_store.mli:28-60`, `text_artifact_max_bytes`).
- **격리 작업.** `keeper_job_start` 는 명령을 따로 띄운 Docker 에서 돌린다. 네트워크도, Keeper 신원도, 작업 폴더 마운트도 없다. 체크섬을 확인한 입력 사본만 들어간다(`config/tools/keeper_job_start.toml`). 이미지 내용 식별자를 고정해 두고(`lib/keeper/keeper_owned_job_backend.mli` `preparation`), 끝나면 그 Keeper 를 깨운다(`lib/keeper_runtime/keeper_event_stimulus.ml` `Owned_job_completed`).
- **원격 실행.** 원격 SSH 프로필 Keeper 의 도구는 runtime.toml 의 `[exec.ssh.endpoints.<이름>]` 상자에서 돈다. masc 는 OpenSSH 로 상자의 실행 shim 을 부르고 결과를 받는다(`lib/keeper/keeper_sandbox_remote.mli` `Openssh`). 어느 상자를 쓸지는 Keeper 선언의 `remote_endpoint` 가 정한다(`lib/keeper/keeper_sandbox_ssh.mli`).

### 1.5 고리 규칙

- 아무도 고르지 않는 사건만으로 닫히는 고리는 저장 때 거절된다. 근거는 Rocq 증명이다(`proofs/patchbay_loop/PatchbayLoopLaws.v`, `no_delivery_leads_back_no_loop`).
- Task 사건, 판정 사건, 도구 사건은 그 분류에서 `OP_Other` 다(`lib/patchbay/patchbay_loop.ml:113-125`). Keeper 나 판정 권한이 고른 결과라서, 이 사건을 지나는 고리는 저장된다.
- 그런 고리가 끝나는지는 구조로 정해지지 않는다.

### 1.6 Keeper 프로필

- Keeper 는 Docker, microVM, 원격 SSH 세 프로필 가운데 하나로 돈다. 호스트에서 바로 도는 갈래는 없다(`lib/keeper_types_profile_sandbox/keeper_types_profile_sandbox.mli`).
- 워크스페이스에 Docker 가 없을 수 있다. 지금 격리 작업은 Docker 프로필 Keeper 만 부를 수 있다(`lib/keeper/keeper_owned_job_backend.ml` `prepare`).
- microVM 손님은 Keeper 이름으로 볼륨과 네트워크를 갖는다(`lib/keeper/keeper_sandbox_microvm.mli`). Keeper 없이 도는 microVM 은 없다.

## 2. 문제

1. 템플릿을 골라도 흐름이 돌지 않는다. 그룹과 지시문을 운영자가 손으로 만든다.
2. 바깥 연결이 필요한 자리(예: Cloudflare 로 게시)에 그 연결이 없는 Keeper 가 앉을 수 있다. 그 자리에 어떤 연결이 필요한지가 어디에도 적혀 있지 않다. 실패는 일을 받은 그 Keeper 의 턴 안에서야 드러난다.
3. 결정론 검사의 결과가 LLM 의 글이 된다. 검사한 트리와 하네스도 LLM 이 준비한다. "검사를 통과했다"는 말과 명령의 종료 결과를 가를 수 없다.
4. 고치기 고리를 끝내는 길이 Keeper 의 선택뿐이다. 횟수로 끝내는 것은 헌법이 막는다(`forbidden#budget_gate`).

## 3. 모양: 일 책상 + 검사 + 판정 + 되돌림

```mermaid
flowchart LR
  in[입구] --> intake[접수 책상]
  intake -- task_created --> d[설계 책상]
  d -. 검사 도구 .-> d
  d -- 제출 --> v1{판정 권한}
  v1 -- 반려: 자동으로 되돌아감 --> d
  v1 -- verdict_approved --> b[그림 책상]
  b -. 검사 도구 .-> b
  b -- 제출 --> v2{판정 권한 = 검수}
  v2 -- 반려 --> b
  v2 -- verdict_approved --> lead[책임 Keeper]
  d -- check_stopped --> lead
  b -- check_stopped --> lead
  v1 -- verdict_stopped --> lead
  v2 -- verdict_stopped --> lead
  lead -. Goal 확인 요청 .-> human((사람))
  human -. 확인 .-> goals[domain:goals.out.completed]
  goals --> pub[게시 책상]
```

| 모듈 | 패치에서 하는 일 |
|---|---|
| 입구 (`board:<sub>`, 웹훅 Add-on) | 바깥 요청이 들어온다 |
| 책상 (`group:*`) | 일을 하고, 그룹이 정한 검사를 부른다 |
| 작업 신호 (Task) | 만들기는 일 맡기기, 제출은 판정 요청, 승인은 앞으로, 반려는 같은 책상으로 |
| Goal | 결과물 하나의 끝. 사람이 확인하면 내보낸다 |

- 결정론 검사는 LLM 의 일이 아니다. 그래서 검사만 하는 책상을 두지 않는다. 일 책상의 Keeper 가 검사를 부르고, 판정은 masc 가 적는다.
- 내용 검수는 판정 권한이 한다. 반려는 지금처럼 케이블 없이 제출한 Keeper 에게 돌아간다. 반려가 결함 목록을 실으면 masc 가 앞 반려와 견주고, 줄지 않으면 `verdict_stopped` 를 같이 울린다(D5).
- Goal 에는 들어가는 잭이 없다. Goal 을 사람 확인으로 올리는 것은 책임 Keeper 의 일이다. 게시처럼 되돌릴 수 없는 일은 사람이 확인한 뒤 `domain:goals.out.completed` 가 게시 책상을 깨운다.
- 같은 모양이 다른 흐름에도 맞는다. 기고문은 초고 → 사실 확인 검사 → 편집 판정이고, QA 는 테스트 작성 → 커버리지 검사 → 리뷰 판정이다.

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
    ├── card.toml                     # 템플릿 메뉴 카드(RFC-patchbay-stages §7.9)
    └── groups/                       # 그룹 파일. D2·D3 의 표가 더해진 형식
        ├── concept-intake.toml
        ├── concept-design.toml       # [check.design]
        ├── concept-figure.toml       # [check.page]
        ├── concept-lead.toml
        └── concept-publish.toml      # [requires] identity = ["cloudflare"]
```

- 폴더 템플릿의 id 는 폴더 이름이다. `patch.toml` 은 `Patchbay_toml.parse_toml` 로, `groups/*.toml` 은 `Keeper_group_config.parse_toml` 로 읽는다. 새 파서를 만들지 않는다. 그룹 파서는 D2 의 `[requires]` 와 D3 의 `[check.<이름>]` 표를 더 받는다.
- `patch.toml` 의 `group:<id>` 는 같은 템플릿의 `groups/<id>.toml` 을 가리켜야 한다. 실리지 않은 그룹을 가리키면 그 템플릿을 거절한다.
- 템플릿 시험은 지금처럼 모든 템플릿을 파서와 그래프 검사에 통과시킨다. 폴더 템플릿은 그룹 파일까지 읽는다.
- `Query.patchbay.templates` 는 템플릿마다 실은 그룹(`groups`)을 내준다. 패치만 있는 템플릿은 빈 목록이다.
- 대시보드 코드에 적혀 있던 프리셋 그룹 내용은 템플릿 폴더로 옮긴다. 그룹이 있는 프리셋 11개가 모두 폴더 템플릿이 된다. 시트가 보이던 역할 글은 그룹 설명(`description`)을 쓴다. 25개 가운데 24개는 둘이 같았다.
- 적용은 지금 시트가 지금 순서로 한다. 바뀌는 것은 그룹 내용이 어디서 오는가다.
  1. 템플릿이 실은 그룹 가운데 워크스페이스에 없는 것을 `saveKeeperGroup` create-only 로 만든다. 이름·설명·지시문·`[requires]`·`[check.<이름>]` 는 템플릿 파일의 것을 보낸다. 템플릿의 검사 정의에는 `runner` 와 `harness_sha256` 이 없다. 그룹 카드는 빈 칸을 「상자 미지정」처럼 보이고, 운영자가 그룹 파일이나 `saveKeeperGroup` 으로 채운다.
  2. 같은 id 의 그룹이 이미 있으면 그대로 쓴다. 내용을 견주지 않는다. 운영자가 고친 지시문은 운영자의 것이다. 시트와 적용 결과는 그 그룹을 「기존 그룹 사용」으로 적는다.
  3. Keeper 배정, 패치 저장은 지금처럼 그 뒤에 한다. 중간에 멈추면 만든 그룹과 배정이 남고, 시트가 그 진척을 적는다.
- 서버 mutation 하나로 묶지 않는다. 같은 id 그룹을 그대로 쓰면 「전부 아니면 전무」로 쓸 까닭이 약하다. 묶으려면 시트의 Keeper 배정도 서버로 옮겨야 한다.
- Keeper 선언은 템플릿에 싣지 않는다. 런타임, 계정, 엔드포인트는 워크스페이스마다 다르다. 자리에 앉을 Keeper 는 운영자가 고르거나 만든다.

### D2. 책상은 앉을 자격을 묻는다

```toml
[group]
name = "게시"
description = "사람이 확인한 결과물을 내보낸다"
instructions = "..."
goals = []

[requires]
identity = ["cloudflare", "github"]   # config/identity/<id>.toml 의 id
```

- `[requires]` 는 고를 수 있는 표다. 없으면 지금과 같다.
- `identity` 값은 실린 `config/identity/*.toml` 의 id 여야 한다. 모르는 id 는 그 목록을 쓰는 저장에서 거절한다. 읽을 때는 거절하지 않는다. 나중 릴리스가 서비스를 빼도 저장된 그룹 파일은 읽힌다. 그 서비스는 누구도 연결할 수 없으니 모든 구성원에게 「자격 모자람」으로 보인다. 이미 적힌 목록은 다른 칸을 고치는 저장에서 다시 따지지 않는다.
- `saveKeeperGroup` 에서 `requiredIdentities` 를 빼면 파일의 목록을 그대로 둔다. 빈 목록을 보내야 지운다. 그래서 지시문만 고치는 저장이 자격을 지우지 않는다.
- 자격은 보이기만 한다. 두 곳에서 보인다.
  - **그룹 카드.** 구성원마다 요구한 서비스가 연결 목록에 있는지, 켜져 있는지 보인다. 모자라면 「자격 모자람」이다. 카탈로그를 읽지 못하면 「읽지 못함」이다. 모르는 것을 없는 것으로 세지 않는다.
  - **자리에 앉힐 Keeper 고르기.** 대시보드에서 Keeper 를 그룹에 넣는 화면은 자격 있는 Keeper 를 먼저 보이고, 다른 Keeper 에게는 모자란 서비스를 적는다. 고르는 것은 운영자다.
- 거절하는 곳은 두지 않는다. 자리마다 따져 보았다.
  - 케이블 전달: 엔진은 보류한 사건을 붙잡아 두지 않는다. 걸러 내면 일이 사라지고 통과 기록 한 줄만 남는다.
  - Keeper 부팅: 부팅 검사는 뜰 때마다 돈다(`lib/keeper/keeper_runtime.ml:565-583` `admit_boot_meta`). 연결 하나를 끄거나 떼면 그 Keeper 의 모든 일이 멈춘다. 이미지 거절은 모든 턴이 어차피 실패하는 경우라서 정당하지만, 연결 하나가 빠지면 도구 한 갈래만 못 쓴다.
  - 그룹을 적는 선언 저장: 막을 수는 있다. 하지만 들어온 뒤 연결을 떼는 것과 손으로 고친 TOML 은 이 검사를 지나지 않는다. 지키는 불변식이 없는 게이트가 된다.
- 운영자는 「자격이 있어야 들어올 수 있다」를 원했고, 거절을 넣을지는 이 RFC 에 맡겼다. 넣지 않는다.
  - 막을 수 있는 자리는 선언 저장 하나다. 그 자리는 위처럼 지키는 불변식이 없다.
  - 저장 직후 그룹 카드가 같은 사실을 「자격 모자람」으로 보인다. 거절이 더 알려 주는 것이 없다.
  - 헌법은 하드 게이팅을 기본으로 두지 않고(`gates/default`), 게이트 추가를 success_bar 를 다 도달한 뒤로 미룬다(`gates/order`).
  - 다시 열 조건: 「자격 모자람」이 보이는데도 자격 없는 Keeper 가 그 자리 일을 받아 실패한 기록이 쌓일 때다. 그때도 부팅과 전달은 건드리지 않는다.
- 표시가 지키는 것과 못 지키는 것:
  - 지킨다: 자리에 필요한 연결이 템플릿과 그룹 파일에 적힌다. 운영자는 연결 없는 Keeper 를 앉히기 전에 그 사실을 본다.
  - 못 지킨다: 토큰이 만료되거나 취소된 것은 모른다. 카탈로그는 타이머로 갱신하지 않는다(§1.2).

### D3. 검사는 타입 있는 판정을 낸다

```toml
[check.page]
runner = "web-checker"                               # runtime.toml 의 [exec.ssh.endpoints.<이름>]. 템플릿은 이 키를 빼고 싣는다
harness_sha256 = "…"                                 # 설정 폴더 check-harnesses/ 의 하네스 묶음. 템플릿은 이 키를 빼고 싣는다
timeout_sec = 600                                    # 이 시간이 지나면 masc 가 끊는다
argv = ["sh", "-c", "tar -xf harness.tar && sh harness/check.sh deliverable.tar"]
steps = ["schema", "render", "text-overlap", "provenance"]   # 이 검사가 낼 수 있는 실패 단계
```

**검사 정의.** 한 그룹은 이름 붙은 검사 정의를 여럿 둘 수 있다(`[check.<이름>]`). 이름은 그룹 id 와 같은 문법이다. 다섯 칸(`runner`, `harness_sha256`, `timeout_sec`, `argv`, `steps`)이 한 검사 정의다. 정의의 `steps` 가 비었거나 이름이 겹치면 그룹 파서가 그 파일을 거절한다. 저장도, 읽기도 같다. masc 는 다섯 칸으로 정의 다이제스트를 만들어 기록마다 남긴다. `runner` 와 `harness_sha256` 은 템플릿이 알 수 없는 운영자 값이라 빼고 실을 수 있다. `timeout_sec` 은 1 이상, GraphQL `Int` 가 담을 수 있는 수 이하의 정수(초)다. 템플릿은 하네스가 걸리는 시간을 알아서 실을 수 있고, 운영자가 바꿀 수 있다. 이 칸도 빼고 실을 수 있다. 셋 가운데 빠진 것이 있으면 검사 도구는 `Runner_unset`·`Harness_unset`·`Timeout_unset` 으로 거절한다. 빈 값으로 자리를 채우지 않는다.

**저장.** `saveKeeperGroup` 의 `checks` 인자는 이름 붙은 정의 목록이다. 빼면 파일의 정의를 그대로 두고, 빈 목록을 보내야 지운다. 그래서 지시문만 고치는 저장이 검사 정의를 지우지 않는다.

**고르기.** 검사 도구는 정의 이름 하나를 받는다. 이름은 빼지 못한다. 정의가 하나뿐인 그룹도 같다. 그룹에 없는 이름이면 `Unknown_check` 로 거절한다.

- 원본 흐름에서는 설계 단계가 고른 템플릿이 뒤 단계의 검사와 모델 하한을 정한다. 같은 책상이 고른 것에 따라 다른 검사를 부르는 셈이다.
- 여기서는 앞 책상이 고른 것을 Task 설명에 적는다. 뒤 책상의 Keeper 가 그 이름의 검사를 부른다.
- 기록과 `check:` 증거에 정의 이름이 남는다. 맞는 검사였는지는 판정 권한이 읽는다.
- masc 는 Task 와 검사 이름을 묶지 않는다(§5).

**도는 곳.** 그룹에 검사 정의가 하나라도 있으면 구성원은 검사 도구 `keeper_check_start` 를 부를 수 있다. 시작한 Keeper 는 `keeper_check_status` 로 읽고 `keeper_check_cancel` 로 끊는다.

- 인자는 정의 이름, Task 하나, `artifact:<경로>` 목록이다. `artifact:` 는 제출 증거와 같은 문법이다.
- masc 는 고른 파일들을 상대 경로 그대로 묶음 하나(`deliverable.tar`)로 만들어 검사 상자로 보낸다. 하네스 묶음은 `harness.tar` 다. 두 이름은 masc 가 정한다.
  - 기록에는 묶음의 내용 주소만 남는다. 묶음은 블롭 저장소에 넣지 않는다.
  - 같은 파일인지는 주소로 견준다. 제출 증거가 잡아 둔 사본을 같은 방법으로 묶어 주소를 구한다(아래 `Same_as_checked`). 그래서 묶음 바이트를 읽는 곳이 없다.
  - 넣으면 실행마다 64 MiB 까지 쌓이고, 기록 줄이 지워지지 않는 동안 블롭 정리가 그 바이트를 지우지 못한다.
- 검사는 정의의 `runner` 가 이름 붙인 검사 상자에서 돈다. 부른 Keeper 의 샌드박스 프로필과 상관없다. masc 호스트에 Docker 가 없어도 된다.
  - `runner` 는 runtime.toml 의 `[exec.ssh.endpoints.<이름>]` 이름이다. 선언에 없으면 `Runner_unknown` 으로 거절한다.
  - 그 계정은 비공개(`private_home = true`)여야 한다. 아니면 `Runner_open_to_keepers` 로 거절한다.
    - `remote_ssh` Keeper 는 호출마다 다른 endpoint 이름을 적어 그 계정에서 명령을 돌릴 수 있다(`lib/keeper/keeper_tool_call_endpoint.ml`). 그 길을 닫는 것은 비공개 계정뿐이다(`keeper_sandbox_ssh.ml` `named_endpoint`).
    - 계정의 이름 가운데 하나만 비공개로 적혀도 그 계정은 비공개다.
  - 어느 Keeper 의 `remote_endpoint` 가 같은 계정에 닿으면 `Runner_shared_with_keeper` 로 거절한다. 그 Keeper 는 상자의 도구를 바꿀 수 있어서, 그 상자의 판정은 증거가 못 된다.
    - 같은 계정은 호스트·포트·사용자가 같다는 뜻이다. runtime.toml 은 한 계정에 이름 둘을 붙일 수 있어서, 이름이 아니라 계정으로 견준다(`lib/runtime/exec_ssh_endpoint.mli` `same_account`).
    - 읽히지 않는 Keeper 선언이 있으면 그 Keeper 가 어느 상자를 쓰는지 모른다. 그때는 `Runner_claim_unread` 로 거절하고 그 Keeper 이름을 알린다.
    - 같은 base path 의 선언만 본다. `own_endpoint_claim` 은 Keeper 하나를 놓고 묻고, `resolve_check_box` 는 endpoint 하나를 놓고 묻는다(`keeper_sandbox_ssh.mli`).
  - microVM 상자는 VM 안에 sshd 를 띄워 같은 표로 선언한다. masc 의 microVM 손님은 Keeper 에 묶여 있어서 검사 상자로 쓰지 않는다(§1.6).
  - masc 는 실행마다 그 endpoint 의 `remote_root` 아래에 새 폴더를 만든다. `harness.tar` 와 `deliverable.tar` 를 옮기고, 그 폴더에서 `argv` 를 돌린다. 끝나면 폴더를 지운다.
  - 전송은 원격 Keeper 가 쓰는 OpenSSH 실행 경로다(§1.4). 그 경로는 Keeper 이름으로 실행 루트를 정한다. 층 3 이 Keeper 이름 없이 도는 검사용 실행 루트를 더한다.
  - 상자의 도구와 네트워크는 운영자가 정한다. masc 는 네트워크를 막지 않고, 도구 버전도 고정하지 않는다(§8).
  - 작업이 끝나면 부른 Keeper 를 깨운다.
- Keeper 는 명령도, 하네스도 고르지 못한다. 고르는 것은 그룹이 정한 정의 가운데 어느 것을 부를지와 무엇을 검사에 낼지뿐이다. 하네스를 바꾸는 길은 그룹 파일을 바꾸는 것뿐이다. 그룹 저장은 운영자 권한이다.
- 의존성은 검사 상자나 하네스 묶음에 들어 있어야 한다.
- 검사 도구는 시작, 상태, 취소 셋을 받는다. 시작은 그룹 구성원이 부른다. 상태와 취소는 그 검사를 부른 Keeper 가 부른다. 그사이 그룹을 떠났어도 된다. 셋 다 프로필과 상관없다. 지금의 `keeper_job_status`·`keeper_job_cancel` 은 Docker 프로필 Keeper 만 부를 수 있어서(`keeper_capability_surface.mli:86-89`) 검사에는 쓰지 않는다.
- 운영자도 검사를 끊을 수 있다. 층 3 이 운영자 취소 mutation 을 더한다.
- 실행 shim 은 시간 한도 없이는 명령을 돌리지 않는다(`lib/keeper/keeper_sandbox_remote.mli` `runner` 의 `timeout_sec`). 그래서 정의의 `timeout_sec` 이 지나면 masc 가 끊는다. 그 실행은 판정이 아니고 `check_invalid` 를 울린다(아래 「판정」). 부른 Keeper 나 운영자는 그 전에도 끊을 수 있다.
- 검사가 도는 동안 masc 는 그 SSH 연결을 붙들고 있다. 서버가 다시 뜨면 돌던 검사는 끊긴 것으로 적고, 부른 Keeper 를 깨운다.
- 대시보드는 돌고 있는 검사와 시작 시각을 보인다. 끊긴 검사와 시작이 확인되지 않은 채 끝난 검사는 판정이 아니다.

**판정.** 명령은 표준 출력 마지막 줄에 판정 하나를 JSON 으로 낸다.

```json
{"result": "passed"}
{"result": "failed", "steps": ["render", "text-overlap"]}
{"result": "stopped", "reason": "secret string in page"}
```

- 닫힌 합으로 읽는다. 아래 경우는 판정이 아니다.
  - 모르는 `result`
  - 판정 JSON 의 `steps` 가 비었거나, 같은 이름이 두 번 나오거나, 정의의 `steps` 목록에 없는 이름을 담은 것. 정의 쪽 오류는 여기까지 오지 않는다. 위 「검사 정의」에서 그룹 파서가 거절한다.
  - `reason` 이 없는 `stopped`
  - 마지막 줄이 JSON 이 아닌 것
- 판정이 아니면 그 출력은 「판정 아님」 기록으로 남고 `out.check_invalid` 가 울린다. 판정을 편한 기본값으로 바꾸지 않는다(`strict_parse_no_default`).
  - 판정 줄은 8KiB 까지다(`Keeper_check_verdict.line_max_bytes`). 넘는 줄은 판정이 아니다. 판정 줄의 글은 기록에 통째로 남고, 제출이 그 실행을 가리키면 판정 권한의 요청에도 통째로 실린다. 검사한 페이지를 까닭에 옮겨 적는 하네스가 그 요청을 채우지 못하게 한다.
  - `tool:<name>.out.failed` 로는 알릴 수 없다. 검사 도구의 시작 호출은 작업이 뜨면 성공으로 끝난다. 「판정 아님」은 나중에 작업이 끝나는 처리 경로에서 드러나고, 그 경로는 도구 dispatch 가 아니다(`patchbay_runtime.ml` `observe_tool_dispatch` 만 `Tool_failed` 를 낸다).
  - 그래서 그 처리 경로가 `check_invalid` 를 직접 울린다. 하네스가 늘 판정 아닌 줄을 내면 사슬은 줄지도 멈추지도 않는다. 템플릿은 이 잭을 `check_stopped` 처럼 사람에게 보낸다. 하네스를 고치는 것은 그룹 파일을 바꿀 수 있는 운영자다.
  - 정의의 `timeout_sec` 이 지나 masc 가 끊은 검사도 판정이 아니다. 「한도 지남」 기록을 남기고 `check_invalid` 를 울린다. 하네스가 늘 한도보다 오래 걸리면, 잭 없이는 시작과 끊김이 사람 모르게 되풀이된다. 고칠 사람은 한도나 하네스를 바꿀 수 있는 운영자다.
  - 부른 Keeper 나 운영자가 끊은 검사와 시작이 확인되지 않은 채 끝난 검사도 판정이 아니다. 그 사람이 고른 결과라서 기록만 남고 잭은 울리지 않는다.
  - 서버가 다시 떠서 끊긴 검사도 판정이 아니다. 하네스 탓이 아니라서 기록만 남고 잭은 울리지 않는다. 부른 Keeper 는 깨어나 다시 부를 수 있다.
- `failed` 는 고칠 수 있는 실패, `stopped` 는 고쳐서 될 일이 아닌 실패다. 키 유출, 범위 밖 파일 같은 것이다. 어느 쪽인지는 명령이 정한다.
- masc 는 판정을 작업이 끝나는 처리 경로에서 쓴다. Keeper 가 결과를 읽는지와 상관없다.

**사슬과 진척.** 진척은 사슬 안에서 정한다.

- 사슬의 열쇠는 셋이다. Task, 검사 정의 다이제스트, 낸 파일 경로의 집합이다. 운영자가 정의를 바꾸거나, Keeper 가 내용이 다른 정의를 부르거나 다른 파일 집합을 내면 새 사슬이다. 이름이 달라도 다섯 칸이 같은 정의는 같은 사슬이다.
- 한 사슬에서는 검사 하나만 돈다. 돌고 있는 동안 같은 사슬의 검사를 부르면 `Check_running` 으로 거절하고 돌고 있는 작업 id 를 알린다. 그래서 기록 순서가 시작 순서와 같다. 이 거절은 Task claim 처럼 같은 대상의 동시 쓰기를 막는다. 지난 기록이 아니라 지금 돌고 있는 작업을 읽는다. 잠금은 그 작업이 끝나거나 끊기면 풀린다. 취소가 아직 확인되지 않은 동안에는 잠금도 남는다. 대시보드는 그 상태를 그대로 보인다.
- masc 는 판정을 기록하기 전에 같은 사슬의 앞 기록과 견준다.
  - 비교 기준은 마지막 `passed` 뒤에 나온 기록 가운데 가장 최근의 `failed` 다. `stopped` 와 「판정 아님」은 기준이 되지 않는다.
  - 기준이 없으면 `failed` 를 그대로 적는다(첫 실패).
  - 지금 `steps` 가 기준 `steps` 의 진부분집합이면 `failed` 를 그대로 적는다(줄었다).
  - 그 밖이면 `stopped` 로 적는다. 이유는 `Not_shrinking { previous; current }` 다. 명령이 낸 `stopped` 와는 이유의 갈래로 구분한다.
  - 앞 기록을 읽지 못하면 `failed` 의 진척 갈래를 `Unread` 로 적는다. 「첫 실패」로 적지 않는다(`strict_parse_no_default`). 깨진 줄만 건너뛰고 읽지 않는다.
  - `Unread` 는 기준이 되지 않고 `check_stopped` 도 울리지 않는다. 진척 갈래는 `check_failed` 사건과 검사 작업의 결과 행에 실린다. 대시보드는 깨진 기록이 아니라 그 결과 행에서 「진척 모름」을 읽는다.
- Goal 은 쓰지 않는다. Goal 없는 Task 도 같은 규칙을 따른다(헌법 `goal_link`).

이렇게 하면 다음이 성립한다. 한 사슬에서 `passed` 없이 이어진 `failed` 가운데 진척을 계산한 것(`Unread` 가 아닌 것)은 그 정의의 `steps` 개수를 넘지 못한다. 기준이 매번 진부분집합으로 줄고, 비어 있는 실패는 판정이 아니기 때문이다. 그다음 실패는 `Unread` 가 아니면 반드시 `stopped` 로 적힌다. 이 정리를 `proofs/` 에 더하고, 진척을 정하는 함수는 추출한 코드를 쓴다.

이 정리가 보장하는 범위는 한 사슬에서 masc 가 낸 신호의 순서까지다. 범위 밖은 셋이다.

- `stopped` 뒤에도 Keeper 는 일을 이어갈 수 있다. 막는 장치는 넣지 않는다. `check_stopped` 케이블이 사람에게 이어져 있으면, 줄지 않는 실패가 날 때마다 사람에게 알림이 간다.
- Keeper 가 실패하는 파일을 빼고 검사에 내면 새 사슬이 된다. 그 파일을 제출에 넣으면 `Partly_checked` 가 이름을 적는다(아래 「제출과 묶기」).
- Keeper 가 내용이 다른 정의를 불러도 새 사슬이 된다. 이 일은 제출 때 `check:` 증거의 정의 이름으로 드러난다.
- 같은 파일 집합에 내용만 바꿔 낸 `passed` 도 비교 기준을 처음으로 돌린다. 그 내용이 제출 사본과 다르면 제출 때 `Differs_from_checked` 로 드러난다.
- Keeper 가 검사 밖에서 같은 명령을 돌려 본 결과는 이 기록에 들어가지 않는다. 로컬에서 시험을 먼저 돌려 보는 것과 같다.

**기록과 잭.**

- 판정은 append-only 기록에 남는다. 칸은 다음과 같다.
  - Task
  - 검사 정의 이름과 다이제스트
  - 낸 파일 경로 집합과 `deliverable.tar` 의 내용 주소
  - 판정과 진척 갈래
  - 부른 Keeper
  - 검사 실행 id
  - 시각
- 기록은 사실의 근거다. 행동을 정하지 않는다. 진척 갈래는 쓸 때 한 번 계산해 기록에 박는다. 케이블은 사건에 실린 판정만 읽는다. 전달 때 지난 기록을 다시 읽지 않는다.
- 그룹과 Keeper 모듈에 출력 잭 넷을 더한다. `out.check_passed`, `out.check_failed`, `out.check_stopped`, `out.check_invalid` 다. 넷 다 작업이 끝나는 처리 경로에서 울린다. 사건은 `Task_ref` 와 새 ref 종류 `Check_ref`(판정 기록 하나)를 싣는다. Task 에 Goal 이 있으면 `Goal_ref` 도 싣는다.
- 사건에는 닫힌 이름과 포인터만 싣는다([RFC-a-patch-cable-connects-named-jacks-across-modules.md](RFC-a-patch-cable-connects-named-jacks-across-modules.md) §3 「원문 금지」). 실패한 단계, 진척 갈래, 시간 한도는 사건에 있다. 검사가 쓴 까닭 글은 사건에 없다. masc 는 그 글을 사건 옆에 따로 넘긴다. Keeper 큐 행은 심의의 답처럼 문장과 나눠 `pe_outcome` 칸에 담는다.
- `check_stopped` 에는 명령이 낸 멈춤과 `Not_shrinking` 이 같이 실린다. 지금 케이블 필터로는 둘을 가를 수 없다. 템플릿은 둘 다 사람에게 보낸다. 가를 일이 생기면 따로 다룬다.
- 고리 규칙: 검사는 Keeper 가 도구를 불러서 생긴다. 네 잭은 `OP_Other` 로 분류한다(`patchbay_loop.ml:113-125`). 고리 Rocq 정의는 바뀌지 않는다.

**제출과 묶기.** 제출 증거에 `check:<기록 id>` 를 더한다.

- 지금 `task:`·`board:` 처럼 그 기록을 사본으로 잡는다. 검사 상자의 계정과 주소, 폴더를 적은 칸은 사본에 넣지 않는다. 상자가 실패한 까닭에는 상자가 낸 글이 실린다. 그 글에는 폴더 이름이 있을 수 있다.
- 끝난 실행만 낸다. 기록에 없거나 아직 끝나지 않은 실행이면 제출을 거절하고 까닭을 알린다. 서버가 기록의 어느 줄을 읽지 못해 그 실행이나 끝을 모를 때도 거절한다. 실패하거나, 판정이 아니거나, 다른 Task·Keeper 의 실행은 그대로 받는다. 사본이 그 사실을 보인다.
- 제출에 `check:` 가 있으면 masc 는 실행이 본 파일들의 제출 사본을 검사 때와 같은 방법으로 묶어 내용 주소를 구한다. 그리고 기록의 묶음과 같은지를 증거에 적는다. 넷 가운데 하나다.
  - `Same_as_checked`: 실행이 본 파일이 그대로 제출됐고, 다른 파일은 없다.
  - `Partly_checked { unchecked }`: 실행이 본 파일은 그대로 제출됐고, 실행이 보지 않은 파일이 더 있다. `unchecked` 가 그 이름이다. `check:` 가 여럿이면 실행마다 따로 견준다. 실행 A 가 a, b 를 보고 실행 B 가 a 만 봤을 때 a, b 를 그대로 내면 A 는 `Same_as_checked`, B 는 `Partly_checked { unchecked = [b] }` 다.
  - `Differs_from_checked`: 실행이 본 파일이 빠졌거나 바뀌었다.
  - `Not_compared { reference; reason }`: 실행이 본 파일이 모두 제출에 있는데 제출 증거가 그 파일의 바이트를 잡지 못했다. 같은지 모르므로 다르다고 적지 않는다.
- 견주는 파일은 제출 증거가 잡아 둔 사본이다. Keeper 의 파일을 다시 읽지 않는다.
- 같은지는 masc 가 계산한다. 판정 권한은 계산된 결과를 읽는다.
- Goal 측정과 Goal 증명은 `check:` 를 받지 않는다. 견줄 제출 파일이 없기 때문이다.

**판정 권한과의 관계.** 검사 판정은 증거다. Task 를 끝내는 판정은 지금처럼 판정 권한이 낸다. masc 는 통과한 검사가 없는 제출을 막지 않는다. 검사가 실패했는데 판정 권한이 승인하면, 그것은 판정 권한의 결정으로 둘 다 기록에 남는다.

### D4. 검사 상자 안내서

- `docs/guides/` 에 검사 상자 안내서를 싣는다(`docs/guides/check-box.md`). 상자에 둘 것은 sshd, masc 실행 shim(`masc-exec-shim`), `sh`, `tar`, `xz`, Node LTS, Chromium 이 도는 데 필요한 시스템 라이브러리, 되돌림이 쓰는 계정·IPC 도구다. runtime.toml 선언 예와 키 만드는 법도 적는다.
- 실행마다 상자를 되돌리는 방법도 적는다. 버리는 사용자 계정이나 스냅숏에서 되살리는 VM 이 그 예다(§8).
- 검사 상자는 Keeper 상자와 다른 기계에 둔다고 적는다. masc 는 계정을 호스트 문자열로 견주어서, 같은 기계의 별칭은 잡지 못한다(§8).
- 브라우저는 하네스 묶음에 싣는다. 프로젝트가 쓰는 Playwright 버전과 리비전이 맞아야 하기 때문이다. 상자에 하나를 고정해 두고 프로젝트가 그 버전을 쓰게 해도 된다.
  - 브라우저를 실은 묶음은 `uploadCheckHarness` 한도(약 15 MiB)를 넘는다. 그런 묶음은 운영자가 설정 폴더에 직접 둔다(「하네스 묶음이 사는 곳」).
  - 묶음은 shim 이 요청 하나로 받는 256 MiB 보다 작아야 한다. 층 6 에서 잰 묶음(playwright-core 1.66.0 과 linux-arm64 Chrome Headless Shell)은 압축 전 320,624,640 바이트라 상자가 업로드를 거절했고, `xz -3` 으로 96,994,468 바이트가 되어 들어갔다.
- 이 방식이 되는지는 단계 6 에서 잰다. 실제 SSH 검사 상자에서, 하네스 묶음의 Playwright 와 브라우저로 페이지 한 장을 렌더해 본다.
- masc 는 상자의 도구 버전을 고정하지 않는다. 상자를 바꾸면 안내서대로 같은 렌더를 다시 돌려 본다.

### D5. 검수 반려도 같은 진척 규칙을 따른다

원본 흐름은 검수 고리를 구조로 닫는다. 첫 검수가 결함 목록을 정한다. 고친 뒤의 검수는 그 목록이 고쳐졌는지만 본다. 그 확인 검수의 결과가 답이다. masc 는 횟수로 끝낼 수 없다(`forbidden#budget_gate`). 그래서 같은 모양을 D3 의 진척 규칙으로 쓴다.

**결함 목록.** 지금 판정은 `Approve of string | Reject of string` 이다(`lib/task/anti_rationalization.mli:78`).

- 판정 도구(`config/tools/report_review_verdict.toml`)의 `REJECT` 에 `flaws` 칸을 더한다. 결함 하나는 짧은 id 와 한 줄 설명이다.
- `flaws` 는 빼도 된다. 적었다면 하나 이상이어야 한다. 빈 목록, 빈 id, 빈 설명, 한 판정 안에서 겹친 id 는 그 판정을 받지 않는다. 지금 빈 `reason` 의 반려를 받지 않는 것과 같다.
- `APPROVE` 는 `flaws` 를 받지 않는다. 결함을 적은 승인은 그 판정을 받지 않는다. 막지 않는 남은 결함은 승인의 `reason` 에 쓴다.
- Task 판정에만 쓴다. Goal 판정도 같은 도구를 쓰니, 도구 설명에 「Task 판정에만」이라고 적는다. `flaws` 를 실은 Goal 판정은 빈 `reason` 처럼 판정 전체를 받지 않는다.
- 운영자가 사람으로 낸 반려는 목록 없는 반려다.

**검수 기록.** 기준을 찾으려면 그 Task 의 반려를 끝까지 읽어야 한다. 지금 저장소는 둘 다 그 이력을 남기지 않는다.

- 검증 실행 기록은 끝난 실행을 저장소 전체에서 최근 64개만 둔다(`lib/verification_run_registry.ml` `completed_retention`).
- 반려 관계는 Task 마다 하나이고, release 때 지워진다(`lib/types/types_core.mli` `backlog`, `lib/workspace/workspace_task.ml` `retire_rejections`).
- 그래서 Task 레코드에 결함 반려 목록 칸을 더한다. 덧붙이기만 한다. 줄 하나의 칸은 검증 id, 판정 권한, 결함 목록, 진척 갈래, 시각이다.
- 칸이 없는 backlog 의 Task 는 빈 목록이다. 형식이 틀린 칸은 빈 목록으로 읽지 않고 backlog 전체를 거부한다(`lib/types/types_core.mli` `pending_completion_approvals` 와 같은 규칙).
- 판정 타입의 반려(`completion_verdict` 의 `Verdict_rejected { reason }`)에 결함 목록이 붙는다.
- 줄은 판정 커밋(`Workspace.commit_verdict_r`)과 같은 backlog 쓰기에서 덧붙는다. 진척 갈래도 그 자리에서 계산한다.
  - 그래서 커밋된 결함 반려에만 줄이 있고, 커밋된 결함 반려에는 모두 줄이 있다. 같은 검증 id 는 한 번만 들어간다.
  - 줄을 따로 쓰면 둘 중 하나가 생긴다. 커밋되지 않은 반려가 기준이 되어 거짓 `Not_shrinking` 이 나거나, 커밋된 반려가 빠져 상한이 처음으로 돌아간다.
  - backlog 를 읽지 못하면 판정 커밋도 지금처럼 되지 않는다. 그래서 이력을 읽지 못한 채 진척을 적는 경우가 없다.
- 이 칸은 Task 레코드(`Masc_domain.task`) 안에 둔다. backlog 의 반려 관계 두 목록(`pending_completion_rejections`, `delivered_completion_rejections`)과는 다른 자리다.
  - release 하는 두 경로(`recover_owned_task_to_todo_r`, `release_unroutable_rejected_task_r`)는 반려 관계를 `retire_rejections` 로 걸러 낸다(`lib/workspace/workspace_task.ml`). Task 레코드는 `{ task with task_status = Todo }` 로 복사한다. 바꾸는 것은 상태와, 인계가 있으면 `handoff_context` 뿐이다. 그래서 이 칸은 남는다.
  - 반려 관계에 이 목록을 두면 release 한 번에 사슬이 지워진다. 그 자리에 두지 않는다.
  - 지우는 것은 Task 를 지울 때뿐이다.
- 진척 갈래는 판정 사건(`Verification_verdict`)에도 싣는다. 대시보드는 Task 의 이 칸을 읽어 보인다.

**사슬과 진척.** 사슬은 Task 하나이고, 승인으로 끝난다. release 로는 끝나지 않는다. 다음에 맡는 Keeper 가 같은 결함을 고친다.

- 비교 기준은 그 Task 에서 결함 목록을 실은 가장 최근 반려다. `Not_shrinking` 으로 적힌 반려는 기준이 되지 않는다.
- 기준이 없으면 그대로 적는다(첫 반려).
- 지금 id 집합이 기준 id 집합의 진부분집합이면 그대로 적는다(줄었다).
- 그 밖이면 진척 갈래를 `Not_shrinking { previous }` 로 적는다. `previous` 는 기준의 결함 목록이다. 지금 목록은 그 줄의 결함 목록이라 진척 갈래에 다시 적지 않는다.
- 결함 목록 없는 반려는 사슬에 들지 않는다. 기준도 되지 않고 진척도 계산하지 않는다. D3 이 검사를 부른 경우에만 해당하는 것과 같다.

**확인 검수.** 판정 권한이 같은 Task 를 다시 검수하면, masc 는 기준 반려의 결함 목록을 검수 지시에 싣는다. 판정 권한은 그 id 로 답한다. 새 id 를 적으면 진부분집합이 아니니 `Not_shrinking` 이 된다. 원본에서 확인 검수가 답이 되는 자리와 같다.

- 기준 뒤에 `Not_shrinking` 반려가 있으면, 그 반려에만 나온 결함도 「새로 나온 결함」으로 같이 싣는다. 고치다 생긴 회귀가 다음 검수에서 빠지지 않게 하려는 것이다.
- 그 id 를 다시 적어도 기준의 진부분집합이 아니니 `Not_shrinking` 이다. 그래서 아래 정리의 상한은 그대로다.

**막는 결함과 막지 않는 결함.** 원본은 「막는가」를 결함마다가 아니라 판정 하나에 붙인다. 확인 검수에서 막지 않는 결함만 남으면 통과다. masc 에서는 그것이 승인이다. 남은 결함은 승인 사유에 적는다. 새 칸을 두지 않는다.

**기록과 잭.**

- 진척 갈래는 판정을 쓸 때 한 번 계산해 결함 반려 목록 줄에 박는다. 판정은 반려 그대로다. Task 도 지금처럼 제출한 Keeper 에게 돌아간다.
- `Not_shrinking` 반려는 `verdict_rejected` 와 새 잭 `verdict_stopped` 를 같이 울린다. 한 사건이 잭 둘을 울리는 길은 이미 있다(`lib/patchbay/patchbay_signal.ml` 의 `Goal_phase_changed`). 그래서 지금 `verdict_rejected` 에 꽂힌 케이블은 사건을 잃지 않는다.
- 고리 규칙: `verdict_stopped` 도 판정 권한이 고른 결과라 `OP_Other` 다(`patchbay_loop.ml:113-125`).

이렇게 하면 다음이 성립한다. 한 Task 에서 승인 전에 나온 반려 가운데 결함 목록을 싣고 진척 갈래가 「첫 반려」나 「줄었다」인 것은, 「첫 반려」로 적힌 반려의 목록 길이를 넘지 못한다. 그 수에 닿은 뒤 결함 목록을 실은 반려는 모두 `Not_shrinking` 이다. D3 과 같은 함수이고, 층 4 가 하나로 증명한다.

이 정리가 보장하는 범위는 결함 목록을 실은 반려까지다. 목록 없는 반려는 세지 않는다. 판정 권한이 목록을 적게 하는 것은 판정 도구 설명과 템플릿의 Task 설명이 한다.

## 5. 다른 방법과 고르지 않은 이유

| 방법 | 고르지 않은 이유 |
|---|---|
| 책상 그래프 DSL 을 패치로 펼치기 | D0 |
| 템플릿 적용을 서버 mutation 하나로 하고, 같은 id 그룹의 내용이 다르면 거절하기(이 RFC 앞 판) | 그룹 지시문을 고친 운영자는 같은 프리셋을 다시 적용할 수 없게 된다. 운영자가 「같은 id 는 그대로 쓴다」를 골랐다(D1) |
| 외부 러너를 지휘자로 두고 세션만 Keeper 에게 넘기기 | 흐름이 패치 밖 러너 코드에 남는다. 러너가 다음 세션을 냈다는 사실은 파일 변화라서 Add-on 없이는 사건이 되지 않는다 |
| 고치기를 횟수·시간·비용 한도로 끝내기(원본 흐름) | 원본은 검사 수리를 두 번까지 하고, 확인 검수 한 번으로 끝내고, 실행 시간과 비용 한도로 멈춘다. 횟수 한도는 `forbidden#budget_gate` 다. 이 RFC 는 실패와 결함이 줄어드는지로 끝을 보장한다. 검사 정의의 `timeout_sec` 은 실행 한 번의 길이를 묶을 뿐이고 고치기 고리를 끝내지 않는다. 한도로 끊긴 실행은 `check_invalid` 로 사람에게 간다 |
| Task 에 검사 이름 칸을 두어 masc 가 그 검사만 부르게 하기 | 새 Task 상태가 든다. 검사는 증거이고 막는 장치가 아니다(D3 「판정 권한과의 관계」). 어느 정의였는지는 기록과 `check:` 증거에 남아 판정 권한이 읽는다 |
| 반려마다 결함 목록을 반드시 적게 하기 | 지금 모든 판정 권한의 도구가 한 번에 바뀐다. 목록이 없는 반려는 지금처럼 두고, 목록을 적은 반려만 사슬에 넣는다 |
| 자격 없는 구성원을 그룹 전달·부팅·선언 저장에서 거절하기(이 RFC 앞 판들) | D2. 전달에서 거르면 일이 사라지고, 부팅에서 거르면 연결 하나 빠진 Keeper 의 모든 일이 멈추고, 선언 저장에서 거르면 우회 길이 남는다. 셋 다 헌법 `gates/default`·`gates/order` 를 앞당긴다 |
| 검사 Keeper 가 자기 작업 폴더에서 그룹 명령을 돌리기 | 명령은 고정돼도 트리와 하네스는 Keeper 손에 있다. `npm run …` 같은 명령은 그 트리의 파일이 실제 명령을 정한다 |
| 부른 Keeper 의 상자나 격리 작업에서 돌리기 | Keeper 가 그 상자의 도구를 바꿀 수 있어서 판정이 증거가 못 된다. 지금 격리 작업은 Docker 프로필 Keeper 만 부를 수 있다 |
| masc 가 띄우는 Docker 검사 작업(이 RFC 앞 판) | masc 호스트에 로컬 Docker 가 있어야 한다. Docker 없는 워크스페이스에서는 검사가 한 번도 돌지 않는다. 운영자가 Docker 없이도 돌아야 한다고 정했다 |
| 검사마다 새 microVM 을 띄우기 | 격리는 가장 세다. 하지만 microVM 손님은 Keeper 에 묶여 있고, 전송 방식이 하나 더 는다. microVM 상자가 필요하면 sshd 를 띄워 SSH endpoint 로 선언한다 |
| masc 호스트 프로세스로 돌리기 | 격리가 없다. Keeper 가 만든 페이지가 masc 호스트의 브라우저에서 돈다 |
| 사슬에서 동시 검사를 막지 않고 시작 순번으로 비교하기 | 거절이 없다. 정리를 지키려면 앞 순번이 끝날 때까지 판정 쓰기를 미루고 순서를 따로 보관해야 한다. 기다리지 않고 바로 쓰면 동시에 띄운 실행이 모두 첫 실패로 적혀 정리가 깨진다 |
| 사슬 열쇠를 Task 하나로 두기(이 RFC 앞 판) | 운영자가 단계 목록을 바꾸면 다른 목록끼리 견주게 되고, 거짓 `Not_shrinking` 이 난다 |
| 검사만 하는 책상을 두기 | 결정론 단계에 LLM 깨우기 한 번이 더 든다. 판정은 masc 가 적으니 그 Keeper 가 할 일이 없다 |
| 검사를 Patchbay 모듈로 두어 케이블이 바로 부르기 | LLM 이 아예 끼지 않는다. 하지만 엔진이 부수 효과를 내고, 자동으로 이어지는 사건 종류가 하나 늘어 고리 Rocq 정의를 바꿔야 한다. 이 RFC 의 검사가 쓰이는 것을 본 뒤 다시 본다 |
| 케이블 게이트로 「실패가 줄었나」를 묻기(이 RFC 앞 판) | 전달 때 지난 기록을 읽는 게이트가 된다. 게이트 평가는 사건을 받지 않아 「어느 기록과 견줄지」를 정할 수 없다(`patchbay_engine.mli` `eval_gate`). 쓸 때 한 번 계산해 기록에 박는 편이 같은 보장을 낸다 |
| 앞 기록을 명령에 넘겨 명령이 멈춤을 정하기 | masc 가 바뀌지 않는다. 하지만 끝남의 보장이 프로젝트 하네스마다 달라지고, masc 가 한 번 증명해 둘 수 없다 |
| 검사 결과를 검증기 LLM 이 글로 판정 | 결정론 결과를 글로 바꿨다가 다시 읽는다. 문제 3 그대로다 |

## 6. 단계와 확인 방법

한 층이 PR 하나다. 층 3 은 넷으로 나눈다. 3a 는 검사 정의와 저장, 3b 는 넷이다. 3b-1 은 정의의 `timeout_sec` 과 상자 실행이다. 3b-2 는 셋이다. 3b-2a 는 실행 기록과 백그라운드 실행·재시작 뒤 폴더 치우기, 3b-2b 는 끝나면 깨우는 새 stimulus 와 쓰지 못한 끝 줄 다시 쓰기, 3b-2c 는 검사 도구다. 3b-3 은 하네스 올리기·운영자 취소, 3b-4 는 대시보드다. 3c 는 사슬·진척·잭 넷, 3d 는 `check:` 증거와 `Same_as_checked` 다. 맨 아래 층만 `main` 을 base 로 한다.

| 층 | 내용 | 확인 |
|---|---|---|
| 1 | 그룹 `[requires]` 파싱, 그룹 카드 표시, 자리 고르기 화면의 순서, `saveKeeperGroup` 에 `requiredIdentities` 인자(빼면 파일의 목록을 그대로 둔다) | 그룹 파서의 「모르는 칸 거절」과 `saveKeeperGroup` 인자는 같은 PR 에서 바꾼다. `[requires]` 를 쓴 그룹 파일이 읽히고, 저장한 뒤 다시 읽어도 같다. 모르는 서비스 id 를 쓰는 저장은 거절된다. 연결 없는 구성원은 「자격 모자람」, 카탈로그를 못 읽은 구성원은 「읽지 못함」으로 보인다. Keeper 의 그룹 쓰기와 부팅은 그대로 된다 |
| 2 | 폴더 템플릿 스캔, `Query.patchbay.templates` 에 `groups`, 프리셋 그룹 내용을 대시보드 코드에서 템플릿 폴더로 옮기기, 시트가 템플릿의 그룹 내용으로 만들기 | 실린 템플릿이 모두 읽힌다. 실리지 않은 그룹을 이은 템플릿은 거절된다. 같은 id 그룹이 있으면 그대로 쓰고 「기존 그룹 사용」으로 적는다 |
| 3 | 그룹 `[check.<이름>]`, `saveKeeperGroup` 에 `checks` 인자(이름 붙은 정의 목록, 빼면 파일의 정의를 그대로 둔다), `Unknown_check` 거절, 검사 상자 실행 경로(정의의 `runner`, 프로필 무관), 검사 도구의 시작·상태·취소, 운영자 취소 mutation, 하네스 올리기 mutation(설정 폴더에 내용 주소로), 결과물 묶기, 사슬과 `Check_running`, 끝나는 경로에서 판정 기록, `Check_ref`, 네 잭, `check:` 증거와 `Same_as_checked` | 층 1 처럼 파서와 `saveKeeperGroup` 을 같이 바꾼다. 검사 정의 둘을 쓴 그룹 파일이 읽히고, 저장한 뒤 다시 읽어도 같다. 엔진 시나리오로 확인한다(`test/fixtures/patchbay_scenarios/`). 줄어드는 실패 둘 뒤에 줄지 않는 실패가 오면 `check_stopped` 로 사람 케이블에 닿는다. 정의를 바꾸거나 내용이 다른 정의를 부르면 새 사슬이 되고, 다섯 칸이 같은 두 정의는 같은 사슬이다. 없는 이름은 `Unknown_check` 로 거절된다. 앞 기록이 깨져 있으면 `Unread` 로 적히고 `check_stopped` 는 울리지 않는다. 목록에 없는 단계는 판정이 아니고, 그때 판정 잭 셋은 조용하고 `check_invalid` 만 울린다. 한도로 끊긴 검사도 `check_invalid` 만 울린다. Keeper·운영자가 끊거나 서버 재시작으로 끊긴 검사는 어느 잭도 울리지 않는다. 원격 프로필 Keeper 도 검사를 부르고, 상태를 읽고, 끊을 수 있다. 끊으면 `Check_running` 이 풀린다. `runner` 가 비었거나, 선언에 없거나, 비공개 계정이 아니거나, 어느 Keeper 의 계정과 같으면 `Runner_unset`·`Runner_unknown`·`Runner_open_to_keepers`·`Runner_shared_with_keeper` 로 거절된다. 이름이 달라도 계정이 같으면 거절되고, 읽히지 않는 Keeper 선언이 있으면 `Runner_claim_unread` 로 거절된다. `timeout_sec` 이 없으면 `Timeout_unset` 으로 거절되고, 지나면 「한도 지남」으로 적힌다. 서버가 다시 뜨면 돌던 검사는 끊김으로 적히고 부른 Keeper 가 깨어난다. 올린 하네스는 설정 폴더에 다이제스트 이름으로 남고, 바이트가 이름과 다르면 검사가 시작되지 않는다. Docker 가 없는 호스트에서도 검사가 돈다 |
| 4 | 진척 정리를 Rocq 로 증명하고 추출. 정리는 비어 있지 않은 집합의 열에 대해 세운다(「첫」·「줄었다」로 적힌 것의 수 ≤ 첫 집합의 크기). D3 은 첫 집합이 첫 실패의 `steps` 인 경우다. 그 집합이 정의의 `steps` 안에 있으니 `steps` 개수 상한이 따라 나온다. D5 는 첫 집합이 「첫 반려」로 적힌 반려의 결함 목록인 경우다. 층 3 과 층 5 가 같은 추출 코드를 쓴다 | `proofs/` 검사가 통과한다. 층 3 시나리오가 추출 코드로 그대로 통과한다 |
| 5 | 반려의 `flaws`, `Verdict_rejected` 의 결함 목록, Task 레코드의 결함 반려 목록 칸과 진척 갈래(판정 커밋과 같은 backlog 쓰기, 칸 없는 Task 는 빈 목록), `verdict_stopped` 잭, 확인 검수 지시에 기준 목록과 새로 나온 결함 싣기 | 첫 반려와 줄어든 반려 뒤에 줄지 않는 반려가 오면 `verdict_rejected` 와 `verdict_stopped` 가 같이 울린다. 목록 없는 반려는 지금처럼 `verdict_rejected` 만 울린다. 빈 목록, 빈 id, 빈 설명, 겹친 id 의 반려와 결함을 적은 승인은 받지 않고, Goal 판정의 `flaws` 도 받지 않는다. release 뒤에도 사슬이 이어지고, 검증 실행이 64개 넘게 끝난 뒤에도 기준을 찾는다. 커밋이 어긋난 반려에는 줄이 생기지 않는다. 확인 검수 지시에 기준 목록과 새로 나온 결함이 실린다. 진척 갈래는 층 4 의 추출 코드로 계산한다 |
| 6 | 검사 상자 안내서 | 안내서대로 준비한 실제 SSH 검사 상자에서 Node 가 뜨고, 하네스 묶음의 Playwright 와 브라우저로 페이지 한 장을 렌더한다. 한 실행이 홈 폴더에 남긴 파일이 안내서대로 되돌린 뒤 다음 실행에 보이지 않는다 |
| 7 | 시트가 템플릿 그룹의 검사 정의를 같이 보내기(7a), 개념 설명 페이지 제작소 템플릿(7b, `concept-page-workshop`), 두 번째 템플릿(7c, 기고문 편집국 `op-ed-desk`) | 검사 정의를 실은 템플릿 그룹을 적용하면 만든 그룹이 그 정의를 갖는다. 있던 그룹은 그대로 쓴다. 두 템플릿을 엔진 시나리오로 걸어 본다(`test/test_patchbay_workshop_templates.ml`). 요청 글 하나가 책상 다섯을 지나고 케이블마다 한 번 이상 울린다. 고칠 수 있는 실패, 검사 통과, 반려, 사람 확인 대기는 어느 책상도 깨우지 않는다. 두 번째 템플릿은 엔진 코드를 바꾸지 않는다. 기고문 제안 하나도 책상 셋을 같은 방식으로 지난다 |

## 7. 성공 조건

1. 두 번째 템플릿이 엔진 코드를 바꾸지 않고 같은 낱말로 돈다.
2. 한 사슬의 고치기 고리는 그 정의의 `steps` 개수 안에 통과하거나 `check_stopped` 를 낸다. 앞 기록을 읽지 못해 `Unread` 로 적힌 실패는 세지 않는다. 검사를 부른 경우에만 해당한다. 검사 없이 낸 제출은 masc 가 막지 않는다(D3).
3. 한 Task 에서 결함 목록을 실은 반려 가운데 「첫 반려」나 「줄었다」로 적힌 것은 「첫 반려」로 적힌 반려의 목록 길이를 넘지 못한다. 그 뒤 목록을 실은 반려는 `verdict_stopped` 를 낸다(D5).

## 8. 남는 것

- **흐름마다 다른 검수 기준**: 내용 검수는 판정 권한이 한다. 판정 권한에게 그 흐름의 검수 기준을 줄 길은 지금 Task 설명과 증거뿐이다. 그룹별 검수 기준이 필요하면 따로 다룬다.
- **맥락 없이 여는 검수**: 어떤 흐름은 앞 작업의 맥락 없이 검수하라고 한다. 판정 권한이 그 조건을 지키는지는 재지 않았다.
- **하네스 묶음이 사는 곳**: 하네스 묶음은 운영자 설정 폴더의 `check-harnesses/<sha256>.tar` 에 내용 주소로 둔다(`lib/keeper/keeper_check_harness_store.mli`). 운영자는 GraphQL `uploadCheckHarness` 로 올리고 돌려받은 다이제스트를 정의의 `harness_sha256` 에 적는다. 검사 서비스는 읽을 때 바이트가 이름과 같은지 다시 잰다.
  - 블롭 저장소에 두지 않는다. 블롭 정리는 자기 표지(marker) 형식만 참조로 읽어서, 그룹 파일의 다이제스트를 참조로 세려면 그룹 TOML 을 표지로 바꾸는 디코더가 정리 라이브러리에 들어가야 한다. 그러면 그룹 파일 하나가 깨져도 모든 블롭 삭제가 멈춘다.
  - 설정 폴더는 블롭 정리가 통째로 뺀다(`lib/server/server_tool_blob_scope.ml` 의 `excluded M.Operator_config`). 묶음은 그것을 가리키는 그룹 파일과 같은 곳, 같은 주인 아래 있다.
  - 옛 묶음은 운영자가 파일을 지울 때까지 남는다. masc 는 어느 그룹도 가리키지 않는 묶음을 지우지 않는다.
  - `uploadCheckHarness` 는 GraphQL 요청 본문 한도(기본 20 MiB)를 따른다. base64 로 늘어나서 묶음은 약 15 MiB 까지다. 더 큰 묶음은 운영자가 `sha256sum` 으로 다이제스트를 구하고 `check-harnesses/<sha256>.tar` 로 복사한다. 검사 서비스가 읽을 때 다이제스트를 다시 재므로, 이름을 잘못 붙인 파일은 검사를 시작하지 않는다.
  - Docker Keeper 는 설정 폴더를 읽기 전용으로 본다(`keeper_sandbox_runtime_setup.ml` 의 `config_mount`). 그룹 파일처럼 하네스 묶음도 Keeper 가 읽을 수 있다. 비밀값은 묶음에 넣지 않고 검사 상자에 둔다.
- **검사 상자의 네트워크**: masc 는 검사 상자의 네트워크를 막지 않는다. 바깥 서비스를 부르는 단계는 그 서비스 상태에 따라 판정이 달라진다. 막아야 하는 흐름이 생기면 따로 다룬다.
- **상자의 키는 호스트 파일이다**: masc 는 검사 상자의 SSH 키를 다른 endpoint 처럼 base path 아래(`.masc/ssh/<이름>.key`)에 둔다. 호스트 파일을 읽는 런타임(`Native_read`·`Native_full`)으로 도는 Keeper 는 그 키를 읽을 수 있다. Keeper 의 작업 폴더를 base path 밖으로 옮긴 것(#39314)은 상대 경로만 막고, 절대 경로 읽기는 막지 않는다. 그 키를 가진 Keeper 가 네트워크가 닿는 곳에서 ssh 를 돌리면 상자를 바꿀 수 있다. 비공개 endpoint 의 키도 같은 처지다. `resolve_check_box` 는 masc 의 SSH 실행 경로만 막는다. 키를 Keeper 프로세스가 못 읽는 곳(다른 OS 사용자, 키체인)에 두는 일은 따로 다룬다.
- **검사 상자는 실행 사이에 남는다**: masc 는 실행 폴더만 지운다. 결과물은 Keeper 가 만든 것이고, 하네스가 그 코드를 상자에서 돌린다. 그 코드가 폴더 밖(홈 폴더, 캐시, 거기 둔 브라우저)에 남긴 것이 다음 판정을 바꿀 수 있다. Keeper 의 상자를 거절하는 이유와 같은 위험이다. 앞 RFC 판의 Docker 작업은 실행마다 새 컨테이너였다. 이 판에서는 상자를 되돌리는 일을 운영자가 맡는다. 안내서가 그 방법을 적고, 층 6 이 되돌림을 확인한다. 층 6 에서 잰 것 가운데 Effect 상자 안의 명령이 다음 실행에 남긴 것은 셋이었다. `/tmp` 의 파일, `setsid` 로 프로세스 그룹에서 떼어 낸 프로세스, SysV IPC 객체다. 계정 홈, `/var/tmp`, endpoint root 에는 쓰지 못했다. 안내서의 되돌림은 이 셋을 지운다. 커널 키링은 재지 않았다. 한 상자에서 검사가 겹치면 실행끼리 `/tmp` 와 프로세스를 나눠 쓰고, 되돌림은 그 사이를 떼지 못한다. 되돌리지 않는 상자의 판정은 그만큼 약하다. 되돌림을 masc 가 맡아야 하면 따로 다룬다.
- **계정 비교가 못 잡는 것**: `same_account` 는 적힌 호스트 문자열을 견준다. 같은 기계를 별칭이나 IP 로 적거나, 같은 호스트의 다른 Unix 사용자로 적으면 다른 계정으로 본다. 운영자 설정에서만 생기는 일이다. 안내서는 검사 상자를 Keeper 상자와 다른 기계에 두라고 적는다.
- **검사 상자의 도구가 바뀌는 일**: masc 는 상자의 도구 버전을 고정하지 않는다. 사슬 중간에 상자 도구가 바뀌면 줄지 않는 실패로 보여 `check_stopped` 가 울릴 수 있다. 그때는 사람이 본다.
- **모델 하한을 자격으로 둘지**: 단계마다 모델 등급 하한을 두는 흐름이 있다. masc 는 Provider·Model Free 가 원칙이다. 자리가 모델을 고르는 것이 그 원칙과 맞는지 따로 정한다. 원본에서는 이 하한이 설계가 고른 템플릿에 따라 바뀐다. 그룹 하나에 고정된 자격으로는 담기지 않으니, 정할 때 이 점을 같이 본다.
- **책상 겸직**: §1.2 대로 Keeper 는 그룹 하나에 속하니, 한 Keeper 가 책상 둘을 맡을 수 없다. 작은 워크스페이스에서 불편하면 따로 다룬다.
- **`domain:goals` 는 모든 Goal 에 울린다**: 내보내는 책상이 다른 흐름의 Goal 완료에도 깨어난다. 내보내는 책상은 사람이 확인한 증거 가운데 제 요청 게시판의 글로 제 Goal 을 알아본다(§9). 깨어나는 턴은 그대로 든다. Goal 완료는 사람이 확인할 때마다 한 번이라, 헛걸음은 확인 횟수를 넘지 않는다.
- **Task 는 어느 Keeper 나 맡을 수 있다**: 접수 책상이 만든 설계 Task 를 설계 책상이 아닌 Keeper 가 맡으면, 그 판정은 맡은 Keeper 의 그룹에서 울리고 그림 책상은 깨지 않는다. 기고문 편집국의 초고 Task 도 같다. 케이블은 맡을 책상만 깨우고, Task 제목은 맡을 책상이 알아볼 머리말(「설계:」, 「초고:」)로 시작한다. Task 를 맡을 그룹에 묶는 일은 따로 다룬다.
- **책상 사이 파일은 sha256 으로 넘긴다**: Keeper 의 작업 폴더는 서로 보이지 않는다. 앞 책상은 통과한 결과물을 `keeper_artifact_transfer` 의 export 로 작업공간 blob 저장소에 두고, 그 sha256 을 완료 메모에 적는다. 다음 책상은 materialize 로 그 sha256 의 바이트를 그대로 받는다. 파일이 모델을 거치지 않는다. 내보내는 책상은 사람이 확인한 Goal 증거의 `task:` 가 가리키는 Task 의 완료 메모에서 sha256 을 읽는다. 게시판 댓글은 누구나 덧붙일 수 있어서, 다시 승인된 결과물의 sha256 이 둘 적혀도 어느 것인지 가릴 수 없다.
- **넘길 때 드는 시간**: 책상을 넘길 때마다 깨우는 시간과 판정 시간이 더 든다.

## 9. 내보내는 책상은 확인된 증거로 제 요청을 알아본다 (2026-12-17 개정)

기준 코드 좌표: `origin/main` `6446f5a333b`.

### 9.1 계기

- 접수 책상은 Goal id 를 `concept-page-<요청 글 id>` 로 짓는다. 기고문 편집국은 `op-ed-<제안 글 id>` 로 짓는다.
- 처음 판의 내보내는 책상은 그 접두어로 제 Goal 을 가렸다. 요청 글 id 도 Goal id 에서 접두어를 떼어 얻었다.
- 그래서 Goal id 가 두 지시문 사이의 문자열 약속이 됐다. 접수 책상의 모델이 id 를 조금만 다르게 지으면, 사람이 확인한 결과물이 내보내지지 않는다. 어디에도 실패가 남지 않는다.
- 같은 접두어로 다른 Goal 을 만들면 내보내는 책상은 그 Goal 을 제 것으로 본다.
- 요청 글 id 는 이미 타입 있는 사실로 있다. 책임 책상이 완료 검증을 요청하며 `board:<요청 글 id>` 와 `task:<결과 Task id>` 를 증거로 낸다. 사람은 그 증거를 보고 확인한다.

### 9.2 정한 것

- Goal id 는 같은 글을 두 번 접수하지 않게 하는 열쇠다(`if_absent`). 어느 책상도 Goal id 에서 뜻을 읽지 않는다.
- 내보내는 책상은 깨어나면 `masc_goal_list` 에 goal_id 를 주어 그 Goal 을 지금 읽는다.
  - 읽을 수 없으면 사람에게 묻는다.
  - 지금 완료 상태가 아니면 확인 뒤 다시 열린 것이니 그만둔다.
  - 검증 기록에 증거 칸이 아예 없으면 기록을 읽지 못한 것이니(`ledger_error`) 사람에게 묻는다.
  - 증거 목록이 비었으면 증거 없이 확인된 Goal 이다. 완료 요청의 `evidence_refs` 는 안 내도 된다(`config/tools/masc_goal_transition.toml`). 요청 글이 없는 것으로 본다.
- 확인된 증거(`verification.submitted_evidence`)의 `board:<id>` 마다 글을 읽는다. 제 요청 게시판(`board:concept-requests`, `board:op-ed-pitches`)의 글이 요청 글이다.
  - 하나면 그 글이 요청이다.
  - 없으면 제 Goal 이 아니니 아무것도 하지 않는다.
  - 둘 이상이거나 읽을 수 없는 글이 있으면 사람에게 묻는다.
- 결과물은 같은 증거의 `task:<id>` 가 가리키는 Task 의 완료 메모에서 sha256 으로 받는다. `task:` 가 하나가 아니면 사람에게 묻는다.
- Keeper 는 이것들을 도구로 본다. `masc_goal_list` 는 goal_id 를 받으면 그 Goal 의 행을 통째로 싣는다(`lib/workspace_goals.ml:368-369`). 행에는 `verification.submitted_evidence` 가 있다(`lib/goal/goal_verification.ml` `record_to_yojson_for_goal`). `masc_board_post_get` 은 글의 hearth 를 `[🔥<hearth>]` 로 보인다(`lib/board_tool_adapter/board_tool_format.ml:245`).

### 9.3 책상의 멈춤은 신호 하나에 건다

- 한 턴은 큐에 든 신호를 여럿 싣는다. Patchbay 사건도 같이 실린다(`lib/keeper/keeper_heartbeat_stimulus_intake.ml` `ready_batch`).
- 턴이 정상으로 끝나면 실린 신호는 모두 받은 것으로 처리된다(`lib/keeper/keeper_heartbeat_loop.ml:1746-1749`).
- 그래서 지시문이 신호 하나 때문에 「턴을 끝낸다」고 하면, 같은 턴에 온 다른 신호가 소리 없이 버려진다. 다른 흐름의 Goal 완료와 제작소의 Goal 완료가 같은 턴에 오면, 제작소의 결과물이 내보내지지 않는다.
- 책상의 멈춤은 「그 Goal(글, Task)은 그만둔다」로 쓴다. 턴을 언제 끝낼지는 책상 지시문이 정하지 않는다. 공용 Keeper 프롬프트가 이미 턴이 오면 미완료 요청과 진행 중인 일을 이어 가라고 한다(`config/prompts/keeper.md:19`).
- TRPG 템플릿도 TRPG Add-on 일을 마치면 「턴을 끝냅니다」였다. TRPG Add-on 깨움끼리는 그 상태를 다시 읽으니 잃는 것이 없다. 하지만 Patchbay 신호와 운영자의 말은 한 턴에 함께 실릴 수 있다(`lib/keeper/keeper_heartbeat_stimulus_intake.ml` `source_scope`, `merge_source_scope`). 그래서 같이 고친다.

### 9.4 엔진은 바꾸지 않는다

완료 사건이 확인된 증거를 싣고, 게시 케이블이 `has_ref:board_post` 로 거르는 길을 검토했다. 독립 리뷰가 아래를 찾아 고르지 않았다.

- 사건은 행을 보낼 때의 검증 기록을 읽게 된다. 행은 실패나 재시작 뒤 다시 보내진다(`lib/patchbay_goal_producer.mli:67-81`). 그 사이 Goal 이 다시 열리면 확인이 `Completion_idle` 로 돌아가, 사건은 확인된 증거를 싣지 못한다(`lib/goal/goal_verification.ml:725-735`). 다시 확인되면 두 번째 증거가 첫 사건에 붙는다. 막으려면 Goal 사건 행이 확인 id 를 다시 읽어야 한다. 지금은 읽을 때 버린다(`lib/goal/goal_event_row.ml:455-457`).
- 사건의 포인터가 늘면 walk 와 합의가 읽는 것도 는다. 둘은 포인터 하나라도 못 읽으면 멈춘다(`lib/patchbay_fusion_brief.ml:199-210`, `lib/patchbay_walk_host.ml:382-389`). Goal 완료에 이어 둔 walk 가 지워진 글 하나로 거절된다.
- Goal 증거의 `fusion:<run>` 은 Keeper Fusion 의 게시글을 가리킨다. Patchbay 의 `Fusion_run_ref` 는 합의 요청 id 다(`lib/patchbay_fusion_host.ml:164`). 이름만 같은 다른 것이다.
- Goal 증거는 `board:`·`fusion:`·`task:` 만 받는다(`lib/workspace_goals.ml:863-875`). `Task_ref` 를 실으면 `route_owner` 케이블이 저장 검사를 지난다. 하지만 엔진은 사건의 subject 인 Goal id 로 주인을 찾으니, 케이블은 `dispatch_one` 처럼 돈다(`lib/patchbay/patchbay_engine.ml:639-640`).
- 이를 다 막아도 얻는 것은 헛걸음을 줄이는 것뿐이다. Goal 완료는 사람의 최종 확인으로만 일어난다(`docs/constitution.xml:46-48`). 헛걸음 하나는 내보내는 책상의 턴 하나와, Goal 읽기 한 번, 그 Goal 의 `board:` 증거 글 수만큼의 글 읽기다.

지금의 기록을 읽는 Keeper 는 이것들을 겪지 않는다. 다시 열린 Goal 은 완료 상태가 아니니 넘어간다. 읽을 수 없는 글은 사람에게 묻는다.

### 9.5 받아들인 한계

- 다른 흐름의 Goal 에 읽을 수 없는 `board:` 증거가 있으면, 설치된 내보내는 책상마다 사람에게 한 번씩 묻는다. 제 것인지 모르는 채 넘어가면 확인된 결과물이 소리 없이 빠질 수 있어서, 묻는 쪽을 골랐다.
- 게시판 주인이 요청 게시판을 지우면 그 게시판 글의 hearth 가 비워진다(`lib/board/board_deletion.ml:333`). 그 뒤 확인된 Goal 은 이 제작소의 것으로 보이지 않아 내보내지지 않는다. 게시판을 지우는 것은 제작소의 입구를 닫는 일로 본다.

### 9.6 확인 방법

- 템플릿 지시문 어디에도 Goal id 의 모양에서 뜻을 읽는 문장이 없다. `rg "접두어|를 뺀 나머지|로 시작하지 않으면" config/patch-templates` 가 0건이다.
- 템플릿 지시문 어디에도 턴을 끝내라는 문장이 없다. `rg "턴을 끝" config/patch-templates` 가 0건이다.
- 케이블은 바뀌지 않는다. `test/test_patchbay_workshop_templates.ml` 이 그대로 지난다.
