---
rfc: "design-studio-interactive-flow-prototypes"
title: "선언적 멀티스크린 플로우 그래프와 무JS 검증 가능 인터랙티브 프로토타입"
status: Draft
created: 2026-12-27
updated: 2026-12-27
author: yousleepwhen
related: ["keepers-draw-designs-and-people-choose-them", "design-studio-codebase-lift-and-parts", "design-studio-parallel-bakeoff-and-critics"]
---

# 선언적 멀티스크린 플로우 그래프와 무JS 검증 가능 인터랙티브 프로토타입

- **배경**: Design Studio가 단일 화면 시안을 넘어 여러 화면으로 이어지는 사용자 여정(온보딩, 입력 검증, 결제, 확인 대화상자)을 작성·재현·검증·체험할 수 있게 확장한다.
- **바뀌는 동작**: 한 `Draft`가 공유 토대와 부품을 입은 여러 명명 화면(`screens`)을 담는다. 화면 이동과 상호작용은 자바스크립트 없이 선언적 HTML·CSS로만 적는다. `design_look`의 `flow` 모드가 오프라인 `script-src 'none'` 샌드박스 안에서 클릭·입력·제출·이동을 단계별로 재현하며 매 단계 28개 기본 약속과 `keep` 약속을 잰다. `carry.ts`는 어디서나 클릭해 볼 수 있는 무JS 단일 파일 `prototype.html`을 함께 내보낸다.
- **앞선 결정과의 관계**: [RFC-keepers-draw-designs-and-people-choose-them.md](RFC-keepers-draw-designs-and-people-choose-them.md)의 D1(불변 시안), D3(기본 약속), D6(판정은 증명된 코드가 한다), 4장(스크립트 금지·네트워크 차단)을 그대로 지킨다.
- **코드 기준**: `main` `65f3b979d5d` (`65f3b979d5d13f87c3be8f946aff51c527355e0c`).

## 0. 요약

Figma 프로토타입은 정적 벡터 아트보드를 화살표로 이어 붙인다. 실제 브라우저 리플로우, HTML5 폼 제약 검증, 긴 한글 줄바꿈, 열린 팝오버 위 명암 대비는 전혀 검증하지 못한다. MASC Design Studio는 이미 실제 Chromium과 28개 기본 검사를 갖고 있지만 단일 화면과 단발 상태 전환(`states.ts`)에 멈춰 있다.

| 층 | 지금 상태 (`65f3b979d5d`) | 이 RFC가 더하는 것 | 하지 않는 것 |
|---|---|---|---|
| **시안 모델** (`protocol.ts`, `design_studio_words.ml`) | `Draft`가 단일 `sheet: Sha`만 가진다 | 공유 토대·부품 아래 `screens[]`와 `flows[]`, `<design>/<n>:<screen>` 주소 | 작성자 자바스크립트 허용, 임의 런타임 상태 머신 |
| **검증 엔진** (`tools/design`) | `states.ts`·`cases.ts`가 단일 화면 1단계 상태·스트레스만 본다 | `http://sheet.invalid/<screen>` 가상 내비게이션 기반 `flow` 재현, 매 단계 28개 기본 약속 + `keep` 측정 | 페이지 스크립트 실행, 외부 네트워크 요청 |
| **내보내기·보드** (`carry.ts`, `design-board`) | 정적 `page.html`과 WebP 스크린샷만 제공한다 | 무JS 클릭 가능 단일 파일 `prototype.html`, 화면 전환기와 `sandbox=""` 인터랙티브 미리보기 | `allow-scripts` iframe, 서버 전용 HTTP 경로 추가 |
| **증명** (`proofs/`) | `DesignLinesLaws`와 `DesignRecordsLaws`만 있다 | 플로우 그래프 도달성·깨진 대상 검출(`DesignFlowsLaws`) 및 `DesignRecordsLaws` 판 규칙 | 브라우저 이벤트 루프 형식 증명 |

## 1. 지금 무엇이 문제인가

| 문제 | 확인한 코드 좌표 (`65f3b979d5d`) | 실제 동작 |
|---|---|---|
| 시안이 화면 한 장에 묶여 있다 | `tools/design/src/protocol.ts:46-61`, `lib/design_studio_worker/design_studio_words.ml:7-13` | `Draft`와 `Words.t`가 `sheet : Sha` 하나만 갖는다. 목록→상세→결제처럼 이어지는 화면을 한 시안 번호와 한 릴리스로 묶지 못한다 |
| 상태 검사가 1단계에 그친다 | `tools/design/src/states.ts:171-213`, `tools/design/src/eyes/hold.ts:21-146`, `tools/design/src/cases.ts:59-77` | `inState`는 요소 하나를 `hover`·`open`·`wrong` 상태로 넣었다가 바로 `hold.back()`으로 되돌린다. "잘못된 이메일 입력 → 제출 거부 → 수정 후 제출 → 다음 화면 이동" 같은 연쇄 여정을 잴 수 없다 |
| 폼 검증과 다음 화면의 연쇄 결함을 놓친다 | `tools/design/src/eyes/able.ts:179`, `tools/design/data/eyes.json:4-31` | `readAble`이 HTML5 제약 속성을 알아보고 `eyes.json`이 28개 기본 검사를 갖고 있지만, 실제 입력과 제출 뒤 열리는 화면·오류 문구·팝오버를 연쇄로 재지 않는다 |
| 사람이 보드나 릴리스에서 눌러 볼 수 없다 | `tools/design/src/carry/carry.ts:60-125`, `dashboard/src/workspaces/design-board/design-stage.ts:38-61` | `carry.ts`는 단일 `page.html`만 내보내고, `DesignStage`는 정적 WebP `<img>`만 띄운다 |

## 2. 결정과 아키텍처

### C1. 멀티스크린 `Draft` 모델과 주소 확장

기존 단일 화면 시안과 100% 하위 호환을 유지하면서 멀티스크린을 얹는다.

- **데이터 구조 (`protocol.ts`, `design_studio_words.ml`)**:
  ```ts
  export interface Screen {
    readonly id: string       // ^[a-z][a-z\d]*(-[a-z\d]+)*$ (carry.ts:42 NAME과 동일)
    readonly title: string
    readonly sheet: Sha
    readonly entry?: true     // 정확히 한 화면이 시작 화면
  }
  export interface FlowStep {
    readonly do: 'click' | 'fill' | 'submit' | 'navigate' | 'stress'
    readonly at?: string      // 요소 마크 e12 또는 screen:e12
    readonly value?: string   // fill 입력값
    readonly to?: string      // navigate 대상 화면 ID 또는 "back"
    readonly stress?: Stress  // 기존 Stress 5종 재사용
    readonly expect?: { readonly screen?: string; readonly invalid?: boolean }
  }
  export interface Flow {
    readonly name: string
    readonly steps: readonly FlowStep[]
  }
  ```
- **단일 화면 호환**: `screens`가 비어 있으면 기존 `sheet` 하나가 `id: "index", entry: true`인 화면으로 동작한다.
- **공유 자원**: 한 `Draft` 안의 모든 `screens`는 같은 `foundation`, `parts`, `pictures`, `lang`을 나눈다. 토대의 색이나 글자 크기를 한 번 고치면 여정 전체 화면에 동시에 적용된다.
- **주소 문법 (`lib/design_studio_worker/design_studio_address.ml:90-105`)**:
  - 기존 구분자 `/`(시안 번호), `@`(릴리스 판), `#`(요소 마크)와 겹치지 않는 `:`(콜론)을 화면 구분자로 쓴다.
  - 예: `slow-bread/4:checkout`, `slow-bread@1.0.0:checkout`, `slow-bread/4:checkout#e12`.
  - `#`로 먼저 자르고 왼쪽을 `:`로 자르면 모호함이 없다. 화면을 생략한 `slow-bread/4`는 `entry` 화면을 가리킨다.

### C2. 무JS 선언적 전환 프리미티브

작성자는 자바스크립트를 단 한 줄도 쓰지 않는다. 모든 전환은 브라우저 표준 HTML·CSS와 선언 속성 하나로 표현한다.

| 종류 | 문법 | 동작 |
|---|---|---|
| **화면 이동** | `data-go="<screen-id>"` (`<a>`, `<button>`, `<form>`), `data-go-back` | 지정한 화면 ID로 이동하거나 직전 화면으로 돌아간다 |
| **폼 제약 검증** | `<form data-go="confirm">` + `required`, `pattern`, `type="email\|url\|number"`, `minlength`, `maxlength`, `min`, `max` + `:user-invalid` / `:valid` | 입력값이 HTML5 제약을 어기면 이동을 막고 현재 화면의 검증 오류 모습을 유지한다 |
| **화면 내 열림·접힘** | `<details>` / `<summary>` (`name` 아코디언), `popover` / `popovertarget` / `popovertargetaction`, `<dialog>` / `commandfor` / `command` | 기존 `eyes/hold.ts:39-46`이 지원하는 표준 HTML 네이티브 상호작용을 그대로 쓴다 |
| **순수 CSS 상태 분기** | `:target`, `:has()`, `:checked` 라디오·체크박스 탭과 스위치 | 자바스크립트 없이 탭 전환, 선택 카드 강조, 조건부 안내 문구를 그린다 |

`still.ts:20,112`는 `<script>`, `on*`, `javascript:`를 계속 모두 제거한다. `data-go`와 `data-go-back`은 `still.ts`가 건드리지 않는 순수 데이터 속성이며, 값은 유효한 `screen.id` 슬러그 목록에 속하는지 정적 검사한다.

### C3. `design_look` `flow` 재현 엔진 (`script-src 'none'` 샌드박스 내부)

`Protocol.how`(`design_studio_protocol.mli:121-128`)와 `Look`(`protocol.ts:144-159`)에 `flow` 갈래를 추가한다. 기존 `answers.ts:84` 규칙대로 `state`, `stress`, `moments`, `cases`, `flow` 중 한 번에 하나만 받는다.

- **가상 오프라인 멀티스크린 라우팅**:
  - 현재 `tools/design/src/eyes/look.ts:119-171`은 `http://sheet.invalid/`의 `Document` 요청을 `Fetch.requestPaused`로 가로채 `Content-Security-Policy: script-src 'none'` 헤더와 함께 인메모리 HTML을 내려준다.
  - 이를 확장해 `http://sheet.invalid/<screen-id>` 요청을 컴포즈된 화면 맵(`Map<screenId, Composed>`)에서 응답한다. 그 밖의 모든 URL은 지금처럼 `Fetch.failRequest`로 차단하고 `refused`에 기록한다.
  - 브라우저는 실제 `Page.navigate`와 실제 DOM 레이아웃으로 화면을 갈아 끼우면서 네트워크 0바이트·스크립트 0바이트를 유지한다.
- **단계 실행기 (`tools/design/src/flow.ts`)**:
  - 상한: 한 `flow`는 최대 **16단계**로 제한하고 전체 실행은 기존 `limits.ts:20` 감시(`work: 60s`, `megabytes: 3_000`, `seconds: 300s`) 안에 둔다.
  - `click`: 대상 마크의 중심 좌표를 구해 네이티브 상태(`details`, `popover`, `dialog`, `label`/`input`) 또는 `data-go` 이동을 실행한다. `data-go`가 `<form>` 안의 submit 버튼이면 먼저 `form.checkValidity()`를 검사한다.
  - `fill`: CDP `DOM.focus` + `Input.insertText`로 실제 입력값을 넣고 `:user-invalid`/`:valid` 상태를 갱신한다.
  - `submit`: `form.checkValidity()`가 `false`이면 이동하지 않고 `invalid` 상태와 오류 표시를 측정한다. `true`이고 `data-go`가 있으면 `http://sheet.invalid/<target>`으로 이동한다.
  - `navigate`: 지정한 화면 ID나 히스토리 직전 화면(`back`)으로 이동한다.
  - `stress`: 기존 `tools/design/src/stress.ts`의 `long | short | empty | many | large`를 현재 화면에 적용해 여정 도중 긴 이름·빈 목록이 들어와도 안 깨지는지 확인한다.
- **매 단계 측정과 판정**:
  - 각 단계가 `drawing.settle()`로 멈출 때마다 다음 넷을 모두 잰다.
    1. `tools/design/data/eyes.json:4-31`의 **28개 기본 약속**(`tools/design/src/house.ts:13-22`).
    2. 토대의 모든 **`keep` 약속**(`tools/design/src/promises.ts`, `Design_records_laws.held`).
    3. 전환 효과: `prints.ts:37`의 `sameAt`으로 직전 단계와 픽셀이 실제로 달라졌는지(무반응 버튼 검출), `expect.screen`과 `expect.invalid`가 맞는지 확인한다.
    4. `board.ts`의 `sets()`로 단계별 필름스트립 한 장과 단계별 텍스트 보고서를 만든다.

### C4. `carry.ts` 클릭 가능 무JS 단일 파일 `prototype.html`

`tools/design/src/carry/carry.ts:60-125`는 멀티스크린 시안을 내보낼 때 기존 파일에 더해 두 가지를 낸다.

- `screens/<id>.html`: 화면별 개별 원본 시트.
- `prototype.html`: 외부 의존·네트워크·자바스크립트 없이 브라우저에서 바로 클릭해 볼 수 있는 단일 HTML 파일.

**무JS 단일 파일 구현 원리**:
1. 모든 화면을 `<section id="screen-<id>" class="ds-screen" [data-entry]>`로 한 문서 안에 넣는다. 공유 `foundation.css`, `ground.css`, `parts` 스타일, 서브셋 글꼴, `data:` 그림은 한 번만 싣는다.
2. 화면별 작성자 `<style>`은 `@scope (#screen-<id>)`로 감싸 다른 화면 스타일과 섞이지 않게 막는다.
3. 빌드할 때 화면 목록에서 목적지를 확인한다. 내보낸 파일에는 `<a data-go="next" href="#screen-next">`처럼 같은 문서 안의 주소를 넣는다. 보드에서 열 때도 이 화면 목록과 목적지를 쓴다(C5).
4. 순수 CSS만으로 활성 화면을 전환한다.
   ```css
   .ds-screen { display: none; }
   .ds-screen:target { display: block; }
   .ds-flow:not(:has(.ds-screen:target)) > .ds-screen[data-entry] { display: block; }
   ```
5. `compose.ts:62`의 `SEALED` CSP(`default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; media-src data:; base-uri 'none'; form-action 'none'`)를 한 글자도 바꾸지 않는다.
6. **정직한 한계와 `Loss` 기록**:
   - 순수 HTML·CSS 파일에서는 `<form data-go="next">` 제출을 검증 통과 시에만 `#screen-next`로 이동시키는 조건부 분기를 JS 없이 완전히 흉내 낼 수 없다.
   - 필수 항목이 비어 있으면 입력 안내와 `<button type="button" disabled>`를 보여 준다. 이동 링크는 기본적으로 `display: none`으로 숨긴다. `form:valid`일 때만 버튼과 안내를 숨기고 링크를 표시한다. [포인터 입력만 차단하면 Tab으로 링크에 갈 수 있다](https://developer.mozilla.org/en-US/docs/Web/CSS/Reference/Properties/pointer-events#description).
   - 복잡한 조건 분기나 `data-go-back` 이력 스택은 `Loss` 원장(`tools/design/src/loss.ts:13-21`)에 `in: "prototype.html", outcome: "approximated"`로 기록한다. 실제 검증은 `design_look flow`가 담당한다.

### C5. 보드 인터랙티브 미리보기 계약

- **기본 화면 유지**: `DesignChoose`(`design-choose.ts`)와 `DesignDraft`(`design-draft.ts`)의 기본 비교 화면은 지금처럼 정적 WebP(`DesignStage`)다. 휴대폰 5분 선택(RFC §6)과 좌표 기반 `DesignPins`가 깨지지 않는다.
- **화면 전환기**: 멀티스크린 시안은 `DesignFrames` 옆에 `DesignScreens` 선택기를 띄워 각 화면의 WebP를 같은 자리에서 넘겨 본다.
- **선택적 「프로토타입 체험」 패널**:
  - 현재 `design_studio_operator.ml`의 `Picture`는 발행한 tar와 그림만 읽는다. HTML을 요청할 때는 같은 `lane_operator`에 C5 전용 읽기 동작 `prototype`을 추가한다. 새 HTTP 경로는 만들지 않는다.
  - 사용자가 고른 디자인과 판 번호로 릴리스를 찾는다. 워커는 그 릴리스의 tar에서 `<design>/prototype.html`만 읽는다. 파일의 크기와 SHA-256을 `release.json`의 해당 항목과 대조한다. 임의의 경로나 해시로 다른 파일을 요청할 수 없다. 발행 전에는 정적 화면을 보여 준다.
  - 조각 하나는 인코딩 전 최대 768 KiB, base64로 최대 1 MiB다. 보드는 같은 판의 같은 파일을 순서대로 받아 전체 크기와 SHA-256을 확인한다. 파일이 없거나 일치하지 않으면 정적 화면과 이유를 보여 준다. 도중에 다른 판을 열면 늦게 도착한 응답은 버린다.
  - [`srcdoc` 안에서 상대 주소의 기준은 부모 문서다](https://html.spec.whatwg.org/multipage/urls-and-fetching.html#fallback-base-url). 검증을 마친 뒤 보드에 표시할 사본에서만 C4의 이동 링크를 [`about:srcdoc#screen-next` 형식](https://developer.mozilla.org/en-US/docs/Web/HTML/Reference/Elements/iframe#embedding_source_code_in_an_iframe)으로 만든다. 화면 목록에서 확인한 `data-go`만 사용한다. 내려받는 파일과 `base-uri 'none'`은 그대로 둔다.
  - 보드용 사본은 격리된 iframe 안에서만 띄운다.
    ```html
    <iframe sandbox="" srcdoc="..." title="인터랙티브 프로토타입"></iframe>
    ```
  - `sandbox=""`에는 `allow-scripts`, `allow-same-origin`, `allow-top-navigation`, `allow-forms`를 하나도 넣지 않는다. 문서 자체의 `SEALED` CSP와 합쳐져 대시보드 세션 쿠키·DOM·네트워크에 닿을 경로가 없다.

## 3. 보안 증명 (Defense-in-Depth)

| 공격 경로 | 1차 정적 방어 (`still.ts`) | 2차 문서 정책 (`SEALED` CSP) | 3차 실행 격리 (Chromium / iframe) |
|---|---|---|---|
| `<script>`, `on*`, `javascript:` | `still.ts:20,112`에서 제거 | `default-src 'none'` (`compose.ts:62`), `script-src 'none'` (`eyes/look.ts:127`) | `Emulation.setScriptExecutionDisabled(true)` (`eyes/browser.ts:191`), 보드 `<iframe sandbox="">` |
| 외부 그림·스타일·글꼴 요청 | `still.ts:28-33,63-125`에서 제거 | `img-src data:; font-src data:` | `--host-resolver-rules=MAP * ~NOTFOUND`, `--proxy-server=http://127.0.0.1:9`, `Fetch.failRequest` |
| `<form action="https://...">` 데이터 유출 | `data-go`는 내부 `screen.id` 슬러그만 허용 | `form-action 'none'` | `sandbox=""` (`allow-forms` 미부여), 오프라인 Chromium |
| `data-go` 경로 탈출(`../`, `http://`) | `NAME` 정규식(`^[a-z][a-z\d]*(-[a-z\d]+)*$`) 외 거절 | `base-uri 'none'` | 가상 라우터가 `composedScreens.has(id)`만 응답 |
| 무한 루프·거대 플로우 DoS | `flows` 단계 최대 16개, 화면 최대 16개 | — | `limits.ts:20` CPU 60s · RSS 3,000MB · 시계 300s 감시 |

## 4. Rocq 증명과 프로토콜 영향

RFC D6("판정은 증명된 코드가 한다")에 따라 플로우 그래프의 정적 결함과 릴리스 판 번호 판정을 Rocq으로 올린다.

1. **신규 Rocq 모듈 `proofs/design_flows/DesignFlowsLaws.v`**:
   - 입력: 화면 ID 목록, `entry` ID, 각 화면에서 나가는 `data-go` 간선 목록, 명명된 `flows`의 대상 목록(엔진이 HTML에서 추출해 넘긴다).
   - 증명 함수 `check_graph`:
     - `Duplicate_screen`: 같은 `id`의 화면이 둘 이상.
     - `Missing_entry` / `Multiple_entries`: 시작 화면이 없거나 둘 이상.
     - `Broken_target { from; target }`: `data-go`가 존재하지 않는 화면 ID를 가리킴.
     - `Unreachable screens`: `entry`에서 유향 경로로 닿지 않는 고립 화면 목록(경고).
   - 정리: `check_graph = Valid`이면 모든 `data-go` 간선이 유효한 화면을 가리키고, `entry`가 유일하며, `Unreachable` 집합은 BFS/반복 도달 집합의 여집합과 정확히 같다.
2. **`proofs/design_records/DesignRecordsLaws.v:493` SemVer 영향**:
   - 현재 `Inductive thing := A_name | A_promise | A_part | A_page | A_choice.`다.
   - `A_screen`을 추가하면 기존 릴리스에서 화면 ID가 사라졌을 때 `Major`, 새 화면이 추가되면 `Minor`, 기존 화면 마크업만 바뀌면 `Patch`로 자동 판정할 수 있다(`A_part`와 같은 호환 법칙 적용).
   - `DesignRecordsLaws.v`의 `same_thing`, `is_missed`, `is_new`와 `lib/design_studio_worker/design_studio_pieces.ml`이 함께 갱신된다.
3. **프로토콜 판**: `tools/design/src/protocol.ts:18` 및 `lib/design_studio_worker/design_studio_protocol.ml:8`의 프로토콜 확장(`Draft.screens`, `Look.flow`, `Carry`의 `prototype.html`)을 반영한다.

## 5. 호출처 조사 (Call-site Census)

기준 커밋: `65f3b979d5d13f87c3be8f946aff51c527355e0c`.

### 컴파일러가 강제하는 OCaml 변경 지점

| 파일 | 변경 내용 |
|---|---|
| `proofs/design_flows/DesignFlowsLaws.v`(신규), `proofs/design_records/DesignRecordsLaws.v:493` | 플로우 그래프 법칙 추출 + `A_screen` 판 규칙 |
| `lib/design_studio_worker/design_studio_address.{mli,ml}` | `:<screen>` 선택 화면 식별자 파싱·출력 |
| `lib/design_studio_worker/design_studio_words.{mli,ml}` | `screens : screen list`, `flows : flow list` 필드와 JSON 코덱 |
| `lib/design_studio_worker/design_studio_tools.{mli,ml}` | `draw`·`edit`에 `screens`/`flows` 인자, `look`에 `flow` 추가 |
| `lib/design_studio_worker/design_studio_protocol.{mli,ml}` | `Protocol.how`에 `In_flow of flow_step list` 추가, `Draft` 직렬화 갱신 |
| `lib/design_studio_worker/design_studio_exports.ml:154-187` | `how` 형상에 `flow` 추가, `draw`·`edit`에 `screens` 추가 |
| `lib/design_studio_worker/design_studio_look.ml:56-64` | `Protocol.how` 매치에 `In_flow` 분기 추가 |
| `lib/design_studio_worker/design_studio_pieces.ml` | `screens`를 `A_screen` 조각으로 변환 |
| `lib/design_studio_worker/design_studio_operator.ml`, `design_studio_carried.ml` | `Reads_only`에 `prototype`을 추가해 선택한 릴리스의 HTML을 확인하고 조각으로 돌려준다(C5). |

### TypeScript 엔진·대시보드·문서 지점

- `tools/design/src/protocol.ts`, `tools/design/src/serve/questions.ts`, `tools/design/src/serve/answers.ts`, `tools/design/src/serve/draft.ts`: `screens`·`flow` 질문과 응답.
- `tools/design/src/eyes/look.ts:119-171`: `http://sheet.invalid/<screen-id>` 가상 멀티스크린 `Fetch.requestPaused` 응답.
- `tools/design/src/flow.ts`(신규), `tools/design/src/tell-flow.ts`(신규), `tools/design/src/studio.ts:86-99`: `Hand.flow` 구현과 28개 기본 검사 + `keep` 연쇄 측정.
- `tools/design/src/carry/carry.ts`, `tools/design/src/carry/prototype.ts`(신규): 무JS `prototype.html`과 `screens/*.html` 생성.
- `dashboard/src/workspaces/design-board/`: `design-answers.ts`, `design-stage.ts`, `design-draft.ts`, `design-choose.ts`, `design-prototype.ts`(신규 `sandbox=""` 미리보기).
- `addons/design-studio/skills/design-studio/SKILL.md`, `addons/design-studio/guide.md`: 멀티스크린과 `data-go`, `design_look flow` 안내.

## 6. 범위 밖 (Out of Scope)

- **작성자 자바스크립트 실행 허용**: 보안 경계(`script-src 'none'`)를 여는 어떤 예외도 두지 않는다.
- **서버 측 상태 저장·실제 백엔드 API 호출 시뮬레이션**: 플로우는 선언적 화면 전환과 브라우저 네이티브 폼 검증까지만 다룬다.
- **다중 분기 데이터 바인딩(예: 입력한 이메일 텍스트를 다음 화면에 템플릿 치환)**: JS 없는 정적 HTML 제약을 넘으므로 범위 밖이다.
- **드래그 앤 드롭·스와이프 제스처·복잡한 캔버스 물리**: 선언적 HTML·CSS로 검증 가능한 화면 전환과 폼·팝오버·대화상자 여정에 집중한다.

## 7. 가장 작은 첫 PR (Smallest First PR)

### PR 1: 단일·멀티스크린 `screens` 모델 + `DesignFlowsLaws` 정적 그래프 검사 + `design_look` `flow` 재현(엔진·워커)

- **포함 파일**:
  - `proofs/design_flows/DesignFlowsLaws.v`, `Extract.v`, `Assumptions.v` 및 추출 라이브러리 `lib/design_flows_laws/`
  - `tools/design/src/protocol.ts`, `tools/design/src/serve/questions.ts`, `tools/design/src/serve/answers.ts`, `tools/design/src/eyes/look.ts`, `tools/design/src/flow.ts`, `tools/design/src/tell-flow.ts`, `tools/design/src/studio.ts`, `tools/design/test/flow.test.ts`
  - `lib/design_studio_worker/design_studio_words.{mli,ml}`, `design_studio_tools.{mli,ml}`, `design_studio_exports.ml`, `design_studio_protocol.{mli,ml}`, `design_studio_make.ml`, `design_studio_look.ml`, `test/test_design_studio_flow.ml`
- **완료 기준**:
  1. 3화면 결제 여정(`cart` → `form` 잘못된 이메일 제출 거부 → 올바른 이메일 제출 → `confirm`)을 `design_look flow`로 재현한다.
  2. 두 번째 화면에 심은 명암 대비 흠과 세 번째 화면의 겹침 흠을 각 단계 보고서에서 잡아내고, 필름스트립 WebP 한 장을 반환한다.
  3. 깨진 `data-go` 대상은 `DesignFlowsLaws`가 저장 전에 거절하고, `walls.test.ts`로 외부 네트워크 0건·스크립트 실행 0건을 확인한다.
- **다음 PR로 미루는 이유**:
  - **PR 2 (`carry.ts` 무JS `prototype.html` + `DesignRecordsLaws` `A_screen`)**: 릴리스 포맷과 SemVer 판 규칙을 독립 검증한다.
  - **PR 3 (보드 `DesignScreens` 전환기 + `sandbox=""` 인터랙티브 미리보기)**: PR 2의 `prototype.html` 산출물 위에서 대시보드 E2E 시험과 함께 올린다.

PR 2와 PR 3은 같은 여정을 내려받은 파일과 보드에서 각각 확인한다.

1. 첫 화면에서 다음 화면을 열고 돌아온다. 매번 화면이 한 개만 보이고 추가 문서 요청이 없어야 한다. 보드에서는 부모 주소와 선택한 판도 그대로여야 한다.
2. 필수 입력이 비었거나 형식이 틀리면 클릭과 Tab·Enter 모두 다음 화면을 열 수 없어야 한다. 올바르게 입력한 뒤에는 두 방법으로 이동할 수 있어야 한다.
3. 보드에서는 조각이 둘 이상인 파일을 연다. 파일 누락, 조각 누락, 다른 판의 늦은 응답과 정상 응답을 구분한다. 선택한 판의 검증이 끝났을 때만 미리보기가 열린다.

## 8. 위험과 아직 모르는 것

| 위험 | 지금 아는 것 | 대응 |
|---|---|---|
| `@scope (#screen-<id>)` 지원 범위와 스타일 격리 | 최신 Chromium·Safari·Firefox가 `@scope`를 지원하지만, 작성자 CSS에 `:root`나 `body` 규칙이 있으면 스코프 밖으로 샐 수 있다 | `prototype.ts`가 화면별 CSS의 `:root`/`body` 셀렉터를 `#screen-<id>`로 재작성하고, 변환 못한 전역 규칙은 `Loss`에 `approximated`로 적는다 |
| 16단계 플로우가 `limits.ts` 60초 CPU 한도에 걸릴 수 있다 | 1화면 2폭 그리기가 바쁜 머신에서 ~10초 걸렸다(RFC §11) | `flow`는 단일 프레임(예: `390`) 기준으로 재현하고, 기본 8단계 이하를 권고하며 단계당 `see()`에서 변하지 않은 글꼴 재계산을 건너뛴다 |
| `form:invalid` CSS 게이트만으로 복잡한 다중 단계 폼을 `prototype.html`에서 완전히 표현하기 어렵다 | 무JS 제약의 본질적 한계다 | 검증이 필요한 여정은 `design_look flow`가 Chromium 네이티브 `checkValidity()`로 증명하고, `prototype.html`의 근사 사항은 `Loss`에 빠짐없이 적는다 |
| `<iframe sandbox="">` 안에서 `popover`나 `<dialog>` 상단 레이어가 일부 브라우저에서 클리핑될 수 있다 | iframe 뷰포트 크기에 갇힌다 | 보드의 미리보기 iframe 높이를 선택 프레임 크기(예: `390×844`)로 명시하고 모바일 스크롤을 내부에 둔다 |
