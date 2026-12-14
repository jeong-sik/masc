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
- 기준 코드 좌표: `origin/main` `75d7ccaa49e`.

## 0. 요약

외부 제작 흐름 하나를 Patchbay 위로 옮겨 보았다. 개념 설명 페이지 한 장을 요청에서 게시까지 만드는 흐름이고, 조사·설계·그림·검사·검수·게시로 이어진다. 흐름은 지금 패치의 모듈 네 종류로 다 쓸 수 있었다. 입구, 그룹, Task 신호, Goal 이다. 모자란 것은 언어가 아니라 낱말이었다.

1. **템플릿이 책상을 싣는다.** 템플릿 폴더가 패치 한 장과 그 패치가 쓰는 그룹 파일을 같이 싣는다. 서버가 한 번에 적용한다(§4 D1).
2. **책상은 앉을 자격을 묻는다.** 그룹이 필요한 연결 서비스를 적는다. 대시보드가 구성원마다 모자란 자격을 보이고, 자리에 앉힐 Keeper 를 고를 때 자격 있는 Keeper 를 먼저 보인다. 거절은 하지 않는다. 막을 수 있는 자리가 선언 저장 하나뿐인데, 그 자리는 지키는 불변식이 없다(§4 D2).
3. **검사는 타입 있는 판정을 낸다.** 그룹이 검사 정의(명령, 하네스 다이제스트, 단계 목록, 이미지)를 정한다. 검사는 masc 가 띄우는 격리 작업으로 돈다. 들어가는 것은 masc 가 묶은 결과물 사본과 고정된 하네스뿐이다. 판정은 닫힌 합으로 기록되고 잭 셋으로 울린다. 같은 사슬에서 실패가 줄지 않으면 masc 가 판정을 「멈춤」으로 적는다. 그래서 고치기 고리는 횟수를 세지 않고도 단계 수 안에 통과하거나 사람에게 간다(§4 D3).
4. **`web` 샌드박스 이미지를 싣는다.** Node 와 브라우저가 필요한 검사의 바탕이 된다(§4 D4).

새 DSL 은 만들지 않는다. 패치 TOML 이 이미 DSL 이다(§4 D0).

## 1. 2026-12-14 기준 동작

### 1.1 템플릿은 패치 한 장이다

- 템플릿은 `config/patch-templates/<id>.toml` 이고 저장된 패치와 같은 파서로 읽는다(`lib/patchbay_templates.mli`).
- 하위 폴더의 파일은 템플릿 스캔이 `Invalid_file_name` 으로 거절한다.
- 템플릿의 그룹 이름은 역할 자리다. 대시보드가 자리를 실제 그룹으로 바꾼다(`Query.patchbayReseat`). 그룹은 운영자가 따로 만든다.
- 그래서 흐름 하나를 꾸리려면 그룹 파일, 그룹 지시문, Keeper 선언, 패치를 따로 만들어야 한다.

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

### 1.4 masc 가 이미 가진 두 부품

- **제출 때 파일을 잡아 둔다.** Task 를 제출할 때 `artifact:<경로>` 증거는 그 순간의 파일을 사본으로 남긴다. 텍스트는 64 MiB 까지 받고, 큰 것은 내용 주소 블롭 저장소에 통째로 둔다(`lib/workspace/workspace_verification_store.mli:28-60`, `text_artifact_max_bytes`).
- **격리 작업.** `keeper_job_start` 는 명령을 따로 띄운 Docker 에서 돌린다. 네트워크도, Keeper 신원도, 작업 폴더 마운트도 없다. 체크섬을 확인한 입력 사본만 들어간다(`config/tools/keeper_job_start.toml`). 이미지 내용 식별자를 고정해 두고(`lib/keeper/keeper_owned_job_backend.mli` `preparation`), 끝나면 그 Keeper 를 깨운다(`lib/keeper_runtime/keeper_event_stimulus.ml` `Owned_job_completed`).

### 1.5 고리 규칙

- 아무도 고르지 않는 사건만으로 닫히는 고리는 저장 때 거절된다. 근거는 Rocq 증명이다(`proofs/patchbay_loop/PatchbayLoopLaws.v`, `no_delivery_leads_back_no_loop`).
- Task 사건, 판정 사건, 도구 사건은 그 분류에서 `OP_Other` 다(`lib/patchbay/patchbay_loop.ml:113-125`). Keeper 나 판정 권한이 고른 결과라서, 이 사건을 지나는 고리는 저장된다.
- 그런 고리가 끝나는지는 구조로 정해지지 않는다.

### 1.6 샌드박스 이미지

- 실린 이미지는 `base` 와 `ocaml` 이다(`config/sandbox-images.toml`). 이미지 이름은 저장소에 실린 카탈로그에서만 온다.
- `base` 에는 Node 도 브라우저도 없다(`sandbox-images/base/Dockerfile`).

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
- 내용 검수는 판정 권한이 한다. 반려는 지금처럼 케이블 없이 제출한 Keeper 에게 돌아간다.
- Goal 에는 들어가는 잭이 없다. Goal 을 사람 확인으로 올리는 것은 책임 Keeper 의 일이다. 게시처럼 되돌릴 수 없는 일은 사람이 확인한 뒤 `domain:goals.out.completed` 가 게시 책상을 깨운다.
- 같은 모양이 다른 흐름에도 맞는다. 기고문은 초고 → 사실 확인 검사 → 편집 판정이고, QA 는 테스트 작성 → 커버리지 검사 → 리뷰 판정이다.

## 4. 결정

### D0. 새 DSL 을 만들지 않는다

책상 그래프를 적는 언어를 따로 두고 패치로 펼치는 방식은 쓰지 않는다.

- 새 언어의 의미를 다시 증명해야 한다. 지금 고리 증명은 패치에만 닿는다.
- 거절 오류와 통과 기록이 펼친 케이블을 가리킨다. 사람이 쓴 것과 도는 것이 갈라진다.
- 헌법의 Facade 규칙(`engineering/facade`)이 경계하는 모양이다.

모자란 것은 지금 언어의 낱말로 더한다. D1~D4 가 그 낱말이다.

### D1. 템플릿이 책상을 싣는다

```text
config/patch-templates/
├── make-and-review.toml              # 지금처럼 패치만 있는 템플릿
└── concept-page-workshop/            # 책상을 싣는 템플릿
    ├── patch.toml                    # 지금 패치 형식 그대로
    └── groups/
        ├── workshop-draft.toml       # 그룹 파일. D2·D3 의 표가 더해진 형식
        └── workshop-publish.toml
```

- 폴더 템플릿의 id 는 폴더 이름이다. `patch.toml` 은 `Patchbay_toml.parse_toml` 로, `groups/*.toml` 은 `Keeper_group_config.parse_toml` 로 읽는다. 새 파서를 만들지 않는다. 그룹 파서는 D2 의 `[requires]` 와 D3 의 `[check]` 표를 더 받는다.
- `patch.toml` 의 `group:<id>` 는 같은 템플릿의 `groups/<id>.toml` 을 가리켜야 한다. 실리지 않은 그룹을 가리키면 그 템플릿을 거절한다.
- 템플릿 시험은 지금처럼 모든 템플릿을 파서와 그래프 검사에 통과시킨다. 폴더 템플릿은 그룹 파일까지 읽는다.
- 적용은 서버의 mutation 하나(`applyPatchTemplate`)가 한다. 인자는 템플릿 id 와 자리 바꾸기 표다.
  1. 자리 바꾸기를 적용한 뒤 모든 그룹 파일과 패치를 다시 읽고 검사한다. 하나라도 틀리면 아무것도 쓰지 않는다.
  2. 같은 id 의 그룹이 이미 있으면 내용을 견준다. 같으면 이미 적용된 것으로 보고 건너뛴다. 다르면 아무것도 쓰지 않고 거절한다.
  3. 그룹을 먼저 create-only 로 쓰고, 패치는 꺼진 채(`enabled = false`) 마지막에 쓴다. 2번과 3번 사이에 같은 id 가 생기면 그 쓰기가 거절되고 적용은 멈춘다.
  4. 중간에 멈추면 패치 없는 그룹이 남는다. 그 상태로 다시 적용하면 2번에서 같은 그룹을 건너뛰고 이어서 쓴다.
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
[check]
image = "web"                                        # config/sandbox-images.toml 의 이름
harness_sha256 = "…"                                 # 블롭 저장소의 하네스 묶음. 템플릿은 이 키를 빼고 싣는다
argv = ["sh", "-c", "tar -xf harness.tar && sh harness/check.sh deliverable.tar"]
steps = ["schema", "render", "text-overlap", "provenance"]   # 이 검사가 낼 수 있는 실패 단계
```

**검사 정의.** 네 칸(`image`, `harness_sha256`, `argv`, `steps`)이 한 검사 정의다. masc 는 네 칸으로 정의 다이제스트를 만들어 기록마다 남긴다. `harness_sha256` 이 없으면 검사 도구는 `Harness_unset` 으로 거절한다. 빈 문자열로 자리를 채우지 않는다.

**도는 곳.** 그룹에 `[check]` 가 있으면 구성원은 검사 도구(이름은 구현 PR 에서 정함)를 부를 수 있다.

- 인자는 Task 하나와 `artifact:<경로>` 목록이다. 제출 증거와 같은 문법이다.
- masc 는 고른 파일들을 상대 경로 그대로 묶음 하나(`deliverable.tar`)로 만들어 블롭 저장소에 넣는다. 하네스 묶음은 `harness.tar` 다. 두 이름은 masc 가 정한다.
- 검사 작업은 masc 가 띄운다. 부른 Keeper 의 샌드박스 프로필과 상관없다. 대신 masc 호스트에 조건이 둘 있다.
  - 로컬 Docker 데몬이 있어야 한다. 격리 확인은 로컬 Unix Docker endpoint 에서만 된다(`keeper_owned_job_backend.mli:58-62`). 없으면 검사 도구는 `Docker_unavailable` 로 거절한다.
  - 그룹의 `image` 가 그 Docker 저장소에 promote 돼 있어야 한다. 없으면 `Image_unavailable` 로 거절한다.
  - 지금 격리 작업과 같은 격리를 쓴다. 네트워크가 없고, 루트는 읽기 전용이고, 임시 폴더에서 실행할 수 없다(`lib/keeper/keeper_owned_job_backend.ml:270`).
  - 다른 점은 둘이다. 지금 격리 작업은 부른 Keeper 의 선언에서 이미지를 정하고 Docker 프로필 Keeper 만 부를 수 있다(`keeper_owned_job_backend.ml:450-455`). 검사 작업은 그룹의 `image` 를 쓰고 프로필을 묻지 않는다. 층 3 이 이 준비 경로를 더한다.
  - 작업이 끝나면 지금처럼 부른 Keeper 를 깨운다(`Owned_job_completed`).
- Keeper 는 명령도, 하네스도 고르지 못한다. 고르는 것은 무엇을 검사에 낼지뿐이다. 하네스를 바꾸는 길은 그룹 파일을 바꾸는 것뿐이다. 그룹 저장은 운영자 권한이다.
- 의존성은 이미지나 하네스 묶음에 들어 있어야 한다.
- 검사 도구는 시작, 상태, 취소 셋을 받는다. 시작은 그룹 구성원이 부른다. 상태와 취소는 그 검사를 부른 Keeper 가 부른다. 그사이 그룹을 떠났어도 된다. 셋 다 프로필과 상관없다. 지금의 `keeper_job_status`·`keeper_job_cancel` 은 Docker 프로필 Keeper 만 부를 수 있어서(`keeper_capability_surface.mli:86-89`) 검사에는 쓰지 않는다.
- 운영자도 검사를 끊을 수 있다. 층 3 이 운영자 취소 mutation 을 더한다.
- 끝나지 않는 검사는 부른 Keeper 나 운영자가 끊는다. 대시보드는 돌고 있는 검사와 시작 시각을 보인다. 끊긴 검사와 시작이 확인되지 않은 채 끝난 검사는 판정이 아니다. 시간 한도는 따로 더하지 않는다.

**판정.** 명령은 표준 출력 마지막 줄에 판정 하나를 JSON 으로 낸다.

```json
{"result": "passed"}
{"result": "failed", "steps": ["render", "text-overlap"]}
{"result": "stopped", "reason": "secret string in page"}
```

- 닫힌 합으로 읽는다. 아래 경우는 판정이 아니다.
  - 모르는 `result`
  - 빈 `steps`, 같은 이름이 두 번 나온 `steps`, 정의의 `steps` 목록에 없는 이름
  - `reason` 이 없는 `stopped`
  - 마지막 줄이 JSON 이 아닌 것
- 판정이 아니면 검사 잭 셋은 울리지 않는다. 도구 실행 자체는 실패로 끝나므로 `tool:<name>.out.failed` 는 지금처럼 울린다. 그 출력은 「판정 아님」 기록으로 남는다. 판정을 편한 기본값으로 바꾸지 않는다(`strict_parse_no_default`).
- `failed` 는 고칠 수 있는 실패, `stopped` 는 고쳐서 될 일이 아닌 실패다. 키 유출, 범위 밖 파일 같은 것이다. 어느 쪽인지는 명령이 정한다.
- masc 는 판정을 작업이 끝나는 처리 경로에서 쓴다. Keeper 가 결과를 읽는지와 상관없다.

**사슬과 진척.** 진척은 사슬 안에서 정한다.

- 사슬의 열쇠는 셋이다. Task, 검사 정의 다이제스트, 낸 파일 경로의 집합이다. 운영자가 정의를 바꾸거나 Keeper 가 다른 파일 집합을 내면 새 사슬이다.
- 한 사슬에서는 검사 하나만 돈다. 돌고 있는 동안 같은 사슬의 검사를 부르면 `Check_running` 으로 거절하고 돌고 있는 작업 id 를 알린다. 그래서 기록 순서가 시작 순서와 같다. 이 거절은 Task claim 처럼 같은 대상의 동시 쓰기를 막는다. 지난 기록이 아니라 지금 돌고 있는 작업을 읽는다. 잠금은 그 작업이 끝나거나 끊기면 풀린다. 취소가 아직 확인되지 않은 동안에는 잠금도 남는다(`config/tools/keeper_job_cancel.toml`). 대시보드는 그 상태를 그대로 보인다.
- masc 는 판정을 기록하기 전에 같은 사슬의 앞 기록과 견준다.
  - 비교 기준은 마지막 `passed` 뒤에 나온 기록 가운데 가장 최근의 `failed` 다. `stopped` 와 「판정 아님」은 기준이 되지 않는다.
  - 기준이 없으면 `failed` 를 그대로 적는다(첫 실패).
  - 지금 `steps` 가 기준 `steps` 의 진부분집합이면 `failed` 를 그대로 적는다(줄었다).
  - 그 밖이면 `stopped` 로 적는다. 이유는 `Not_shrinking { previous; current }` 다. 명령이 낸 `stopped` 와는 이유의 갈래로 구분한다.
- Goal 은 쓰지 않는다. Goal 없는 Task 도 같은 규칙을 따른다(헌법 `goal_link`).

이렇게 하면 다음이 성립한다. 한 사슬에서 `passed` 없이 이어진 `failed` 는 그 정의의 `steps` 개수를 넘지 못한다. 기준이 매번 진부분집합으로 줄고, 비어 있는 실패는 판정이 아니기 때문이다. 그다음 실패는 반드시 `stopped` 로 적힌다. 이 정리를 `proofs/` 에 더하고, 진척을 정하는 함수는 추출한 코드를 쓴다.

이 정리가 보장하는 범위는 한 사슬에서 masc 가 낸 신호의 순서까지다. 범위 밖은 셋이다.

- `stopped` 뒤에도 Keeper 는 일을 이어갈 수 있다. 막는 장치는 넣지 않는다. `check_stopped` 케이블이 사람에게 이어져 있으면, 줄지 않는 실패가 날 때마다 사람에게 알림이 간다.
- Keeper 가 실패하는 파일을 빼고 내면 새 사슬이 된다. 이 일은 제출 때 드러난다(아래 「제출과 묶기」).
- 같은 파일 집합에 내용만 바꿔 낸 `passed` 도 비교 기준을 처음으로 돌린다. 그 내용이 제출 사본과 다르면 제출 때 `Differs_from_checked` 로 드러난다.
- Docker 프로필 Keeper 는 하네스 다이제스트를 알면 자기 격리 작업으로 미리 돌려 볼 수 있다. 그 실행은 이 기록에 들어가지 않는다. 로컬에서 시험을 먼저 돌려 보는 것과 같다.

**기록과 잭.**

- 판정은 append-only 기록에 남는다. 칸은 다음과 같다.
  - Task
  - 검사 정의 다이제스트
  - 낸 파일 경로 집합과 `deliverable.tar` 의 내용 주소
  - 판정과 진척 갈래
  - 부른 Keeper
  - 격리 작업 id
  - 시각
- 기록은 사실의 근거다. 행동을 정하지 않는다. 진척 갈래는 쓸 때 한 번 계산해 기록에 박는다. 케이블은 사건에 실린 판정만 읽는다. 전달 때 지난 기록을 다시 읽지 않는다.
- 그룹과 Keeper 모듈에 출력 잭 셋을 더한다. `out.check_passed`, `out.check_failed`, `out.check_stopped` 다. 사건은 `Task_ref` 와 새 ref 종류 `Check_ref`(판정 기록 하나)를 싣는다. Task 에 Goal 이 있으면 `Goal_ref` 도 싣는다.
- `check_stopped` 에는 명령이 낸 멈춤과 `Not_shrinking` 이 같이 실린다. 지금 케이블 필터로는 둘을 가를 수 없다. 템플릿은 둘 다 사람에게 보낸다. 가를 일이 생기면 따로 다룬다.
- 고리 규칙: 검사는 Keeper 가 도구를 불러서 생긴다. 세 잭은 `OP_Other` 로 분류한다(`patchbay_loop.ml:113-125`). 고리 Rocq 정의는 바뀌지 않는다.

**제출과 묶기.** 제출 증거에 `check:<기록 id>` 를 더한다.

- 지금 `task:`·`board:` 처럼 그 기록을 사본으로 잡는다.
- 제출에 `check:` 가 있으면 masc 는 제출한 `artifact:` 파일들을 검사 때와 같은 방법으로 묶어 내용 주소를 구한다. 그리고 기록의 묶음과 같은지를 `Same_as_checked` 나 `Differs_from_checked` 로 증거에 적는다.
- 같은지는 masc 가 계산한다. 판정 권한은 계산된 결과를 읽는다.

**판정 권한과의 관계.** 검사 판정은 증거다. Task 를 끝내는 판정은 지금처럼 판정 권한이 낸다. masc 는 통과한 검사가 없는 제출을 막지 않는다. 검사가 실패했는데 판정 권한이 승인하면, 그것은 판정 권한의 결정으로 둘 다 기록에 남는다.

### D4. `web` 샌드박스 이미지

- `sandbox-images/web/Dockerfile` 에 Node LTS 와 Chromium 이 도는 데 필요한 시스템 라이브러리를 넣는다. `config/sandbox-images.toml` 에 `path` 와 `read_roots` 를 적는다.
- 검사 작업에는 네트워크가 없고, 루트는 읽기 전용이고, 임시 폴더에서 실행할 수 없다. 그래서 프로젝트는 작업 안에서 브라우저를 내려받을 수 없다. 브라우저 바이너리는 하네스 묶음에 같이 싣는다. 프로젝트가 쓰는 Playwright 버전과 맞는 리비전이어야 하기 때문이다.
- 이 방식이 되는지는 단계 5 에서 잰다. 실제 검사 작업 컨테이너 안에서, 하네스 묶음의 Playwright 와 브라우저로 페이지 한 장을 렌더해 본다. 풀어 놓은 브라우저를 작업 폴더에서 실행할 수 있는지가 첫 확인이다. 안 되면 이미지에 Playwright 버전 하나와 그 브라우저를 고정해 싣고, 프로젝트가 그 버전을 쓰게 하는 방식으로 바꾼다.
- 이미지를 바꾸는 PR 은 changelog 에 다시 빌드하고 promote 하라고 적는다(`config/sandbox-images.toml` 머리 주석).

## 5. 다른 방법과 고르지 않은 이유

| 방법 | 고르지 않은 이유 |
|---|---|
| 책상 그래프 DSL 을 패치로 펼치기 | D0 |
| 외부 러너를 지휘자로 두고 세션만 Keeper 에게 넘기기 | 흐름이 패치 밖 러너 코드에 남는다. 러너가 다음 세션을 냈다는 사실은 파일 변화라서 Add-on 없이는 사건이 되지 않는다 |
| 고치기를 횟수로 끝내기 | `forbidden#budget_gate` |
| 자격 없는 구성원을 그룹 전달·부팅·선언 저장에서 거절하기(이 RFC 앞 판들) | D2. 전달에서 거르면 일이 사라지고, 부팅에서 거르면 연결 하나 빠진 Keeper 의 모든 일이 멈추고, 선언 저장에서 거르면 우회 길이 남는다. 셋 다 헌법 `gates/default`·`gates/order` 를 앞당긴다 |
| 검사 Keeper 가 자기 작업 폴더에서 그룹 명령을 돌리기 | 명령은 고정돼도 트리와 하네스는 Keeper 손에 있다. `npm run …` 같은 명령은 그 트리의 파일이 실제 명령을 정한다 |
| 부른 Keeper 의 격리 작업을 그대로 쓰기 | 이미지가 Keeper 선언에서 오고 Docker 프로필 Keeper 만 부를 수 있다. 원격 Keeper 가 앉은 책상은 검사를 못 부른다 |
| 사슬에서 동시 검사를 막지 않고 시작 순번으로 비교하기 | 거절이 없다. 정리를 지키려면 앞 순번이 끝날 때까지 판정 쓰기를 미루고 순서를 따로 보관해야 한다. 기다리지 않고 바로 쓰면 동시에 띄운 실행이 모두 첫 실패로 적혀 정리가 깨진다 |
| 사슬 열쇠를 Task 하나로 두기(이 RFC 앞 판) | 운영자가 단계 목록을 바꾸면 다른 목록끼리 견주게 되고, 거짓 `Not_shrinking` 이 난다 |
| 검사만 하는 책상을 두기 | 결정론 단계에 LLM 깨우기 한 번이 더 든다. 판정은 masc 가 적으니 그 Keeper 가 할 일이 없다 |
| 검사를 Patchbay 모듈로 두어 케이블이 바로 부르기 | LLM 이 아예 끼지 않는다. 하지만 엔진이 부수 효과를 내고, 자동으로 이어지는 사건 종류가 하나 늘어 고리 Rocq 정의를 바꿔야 한다. 이 RFC 의 검사가 쓰이는 것을 본 뒤 다시 본다 |
| 케이블 게이트로 「실패가 줄었나」를 묻기(이 RFC 앞 판) | 전달 때 지난 기록을 읽는 게이트가 된다. 게이트 평가는 사건을 받지 않아 「어느 기록과 견줄지」를 정할 수 없다(`patchbay_engine.mli` `eval_gate`). 쓸 때 한 번 계산해 기록에 박는 편이 같은 보장을 낸다 |
| 앞 기록을 명령에 넘겨 명령이 멈춤을 정하기 | masc 가 바뀌지 않는다. 하지만 끝남의 보장이 프로젝트 하네스마다 달라지고, masc 가 한 번 증명해 둘 수 없다 |
| 검사 결과를 검증기 LLM 이 글로 판정 | 결정론 결과를 글로 바꿨다가 다시 읽는다. 문제 3 그대로다 |

## 6. 단계와 확인 방법

한 층이 PR 하나다. 맨 아래 층만 `main` 을 base 로 한다.

| 층 | 내용 | 확인 |
|---|---|---|
| 1 | 그룹 `[requires]` 파싱, 그룹 카드 표시, 자리 고르기 화면의 순서, `saveKeeperGroup` 에 `requiredIdentities` 인자(빼면 파일의 목록을 그대로 둔다) | 그룹 파서의 「모르는 칸 거절」과 `saveKeeperGroup` 인자는 같은 PR 에서 바꾼다. `[requires]` 를 쓴 그룹 파일이 읽히고, 저장한 뒤 다시 읽어도 같다. 모르는 서비스 id 를 쓰는 저장은 거절된다. 연결 없는 구성원은 「자격 모자람」, 카탈로그를 못 읽은 구성원은 「읽지 못함」으로 보인다. Keeper 의 그룹 쓰기와 부팅은 그대로 된다 |
| 2 | 폴더 템플릿 스캔, `Query.patchbay.templates` 에 그룹, `applyPatchTemplate`, 대시보드 적용 | 실린 템플릿이 모두 읽힌다. 없는 그룹을 가리키면 거절된다. 같은 내용 다시 적용은 통과하고, 다른 내용과 겹치면 아무것도 쓰지 않는다 |
| 3 | 그룹 `[check]`, `saveKeeperGroup` 에 `check` 인자, 검사 작업 준비 경로(그룹 이미지, 프로필 무관), 검사 도구의 시작·상태·취소, 운영자 취소 mutation, 결과물 묶기, 사슬과 `Check_running`, 끝나는 경로에서 판정 기록, `Check_ref`, 세 잭, `check:` 증거와 `Same_as_checked` | 층 1 처럼 파서와 `saveKeeperGroup` 을 같이 바꾼다. `[check]` 를 쓴 그룹 파일이 읽히고, 저장한 뒤 다시 읽어도 같다. 엔진 시나리오로 확인한다(`test/fixtures/patchbay_scenarios/`). 줄어드는 실패 둘 뒤에 줄지 않는 실패가 오면 `check_stopped` 로 사람 케이블에 닿는다. 정의를 바꾸면 새 사슬이 된다. 목록에 없는 단계는 판정이 아니고, 그때 세 잭은 조용하고 `tool:*.out.failed` 만 울린다. 원격 프로필 Keeper 도 검사를 부르고, 상태를 읽고, 끊을 수 있다. 끊으면 `Check_running` 이 풀린다. 로컬 Docker 가 없거나 이미지가 없으면 `Docker_unavailable`·`Image_unavailable` 로 거절된다 |
| 4 | 진척 정리를 Rocq 로 증명하고 추출, 층 3 이 추출 코드를 쓴다 | `proofs/` 검사가 통과한다. 층 3 시나리오가 추출 코드로 그대로 통과한다 |
| 5 | `web` 이미지 | 실제 검사 작업 컨테이너 안에서 Node 가 뜨고, 하네스 묶음의 Playwright 와 브라우저로 페이지 한 장을 렌더한다 |
| 6 | 개념 설명 페이지 제작소 템플릿, 두 번째 템플릿(기고문) | 두 템플릿을 엔진 시나리오로 걸어 본다. 두 번째 템플릿은 엔진 코드를 바꾸지 않는다 |

## 7. 성공 조건

1. 제작소 템플릿 하나를 적용하고 Keeper 를 앉히면, 요청 한 건이 사람 확인 대기까지 사람 손 없이 간다. 운영에서 한 번 재고, 통과 기록과 Goal 단계 기록을 PR 본문에 붙인다.
2. 두 번째 템플릿이 엔진 코드를 바꾸지 않고 같은 낱말로 돈다.
3. 한 사슬의 고치기 고리는 그 정의의 `steps` 개수 안에 통과하거나 `check_stopped` 를 낸다. 검사를 부른 경우에만 해당한다. 검사 없이 낸 제출은 masc 가 막지 않는다(D3).

## 8. 남는 것

- **흐름마다 다른 검수 기준**: 내용 검수는 판정 권한이 한다. 판정 권한에게 그 흐름의 검수 기준을 줄 길은 지금 Task 설명과 증거뿐이다. 그룹별 검수 기준이 필요하면 따로 다룬다.
- **맥락 없이 여는 검수**: 어떤 흐름은 앞 작업의 맥락 없이 검수하라고 한다. 판정 권한이 그 조건을 지키는지는 재지 않았다.
- **하네스 묶음을 올리는 길**: 운영자가 하네스 묶음을 블롭 저장소에 올리고 다이제스트를 얻는 길은 층 3 에서 정한다.
- **검사에 네트워크가 필요한 단계**: 격리 작업에는 네트워크가 없다. 바깥 서비스를 불러야 하는 검사 단계는 이 검사로 돌릴 수 없다. 그런 단계가 필요하면 따로 다룬다.
- **모델 하한을 자격으로 둘지**: 단계마다 모델 등급 하한을 두는 흐름이 있다. masc 는 Provider·Model Free 가 원칙이다. 자리가 모델을 고르는 것이 그 원칙과 맞는지 따로 정한다.
- **책상 겸직**: §1.2 대로 Keeper 는 그룹 하나에 속하니, 한 Keeper 가 책상 둘을 맡을 수 없다. 작은 워크스페이스에서 불편하면 따로 다룬다.
- **`domain:goals` 는 모든 Goal 에 울린다**: 게시 책상이 다른 흐름의 Goal 완료에도 깨어난다. 필터가 필요하면 따로 다룬다.
- **넘길 때 드는 시간**: 책상을 넘길 때마다 깨우는 시간과 판정 시간이 더 든다. 단계 6 에서 잰다.
