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
3. 독립 파일을 빌드할 때 `data-go="<id>"` 속성이 붙은 링크·버튼을 `<a href="#screen-<id>">`로 변환한다. 보드용 문서는 C5의 주소를 사용한다.
4. 순수 CSS만으로 활성 화면을 전환한다.
   ```css
   .ds-screen { display: none; }
   .ds-screen:target { display: block; }
   .ds-flow:not(:has(.ds-screen:target)) > .ds-screen[data-entry] { display: block; }
   ```
5. `compose.ts:62`의 `SEALED` CSP(`default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; media-src data:; base-uri 'none'; form-action 'none'`)를 한 글자도 바꾸지 않는다.
6. **폼 제약 전환과 키보드·클릭 동치 계약 (`Loss` 기록 포함)**:
   - `<a>`에 `pointer-events: none`만 걸면 마우스 클릭만 막히고 키보드 `Tab`+`Enter`로 여전히 이동한다. `pointer-events: none` 단독 차단은 쓰지 않는다.
   - `<form data-go="next">`는 무JS `prototype.html`에서 마우스 클릭과 키보드 `Enter` **양쪽 모두** 유효성 미달 시 이동을 막고 통과 시 이동하도록 두 요소 쌍으로 변환한다.
     - 유효 통과용 링크 `<a class="ds-go-valid" href="#screen-next">`는 기본 `display: none`(포커스 트리·클릭 대상에서 완전히 제외)이고, `form:valid .ds-go-valid { display: inline-flex; }`일 때만 열린다.
     - 유효 미달용 `<button class="ds-go-invalid" type="submit">`은 `form:valid .ds-go-invalid { display: none; }`로 숨는다. 미달 상태에서 클릭하거나 `Enter`를 누르면 `form-action 'none'` 아래에서 브라우저가 네이티브 HTML5 제약 검증(`:user-invalid`)을 표시하고 화면은 이동하지 않는다.
   - 입력 필드 내부에서 바로 `Enter`를 쳐서 검증과 화면 전환을 한 번에 끝내는 동작, 다중 조건 분기, `data-go-back` 이력 스택처럼 무JS `prototype.html`에서 클릭과 키보드 `Enter` 동치를 완전히 보장할 수 없는 전환은 근사로 분류하고 `Loss` 원장(`tools/design/src/loss.ts:13-21`)에 `in: "prototype.html", outcome: "approximated"`로 기록한다. 실제 폼 제출·검증 동치 판정은 PR 1의 엔진 CDP `design_look flow` 재현이 맡는다.

### C5. 보드 인터랙티브 미리보기 계약

- **기본 화면 유지**: `DesignChoose`(`design-choose.ts`)와 `DesignDraft`(`design-draft.ts`)의 기본 비교 화면은 지금처럼 정적 WebP(`DesignStage`)다. 휴대폰 5분 선택(RFC §6)과 좌표 기반 `DesignPins`가 깨지지 않는다.
- **화면 전환기**: 멀티스크린 시안은 `DesignFrames` 옆에 `DesignScreens` 선택기를 띄워 각 화면의 WebP를 같은 자리에서 넘겨 본다.
- **선택적 「프로토타입 체험」 패널**:
  - 같은 화면 목록과 전환 검증 결과에서 두 문서를 만든다. 독립 파일 `prototype.html`의 링크는 `#screen-<id>`, 보드용 문서의 링크는 `about:srcdoc#screen-<id>`다. 유효한 폼에서만 나타나는 이동 링크에도 출력별 주소를 적용한다. `srcdoc`에 상대 조각 주소를 쓰면 부모 문서의 기준 주소로 해석된다.
  - 사용자가 「프로토타입 체험」을 열면 보드는 선택한 디자인·시안 리비전·렌더 결과에 대해 새 읽기 전용 `lane_operator` 동작으로 보드용 문서를 요청한다. 이 동작은 선택과 보관한 문서의 출처가 일치할 때만 바이트를 반환한다. 선택을 바꾼 뒤 도착한 이전 응답은 표시하지 않는다.
  - 기존 `Picture` 동작은 그림과 발행 TAR를 읽는다. 보드용 HTML 동작은 청크 전송 형식(원시 768 KiB, base64 인코딩 후 1 MiB)과 수신 SHA-256 대조를 재사용한다. 별도 HTTP 경로는 필요 없다.
  - 받아온 HTML은 격리된 iframe 안에서만 띄운다.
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
2. **`proofs/design_records/DesignRecordsLaws.v:493` SemVer 호환 계약**:
   - 현재 `Inductive thing := A_name | A_promise | A_part | A_page | A_choice.`다.
   - 화면 ID만 `A_screen`으로 추적하면, 화면은 남겨 둔 채 공개된 `data-go` 전환을 지우거나 대상 화면을 바꿀 때 `Patch`로 잘못 판정된다. 따라서 `A_screen`과 함께 **`A_transition`**(키: `from_screen -> target_screen` 공개 전환 간선 및 명명 `flow`의 도착 화면 계약)을 추가한다.
   - SemVer 판정표(`DesignRecordsLaws.v`의 `same_thing`, `is_missed`, `is_new` 및 `design_studio_pieces.ml`에 반영):

   | 변경 내용 | 판정 | 이유 |
   |---|---|---|
   | 기존 화면 ID 삭제 | `Major` | 화면 참조가 깨진다 (`A_screen` `is_missed`) |
   | 기존 화면 ID는 유지하되 공개된 전환 간선 삭제 또는 대상 화면 ID 변경 | `Major` | 기존 플로우 경로 계약이 깨진다 (`A_transition` `is_missed`) |
   | 기존 명명 `flow` 삭제 또는 `expect.screen` 변경 | `Major` | 공개된 여정 약속이 바뀐다 |
   | 새 화면 ID 추가, 또는 기존 전환을 유지한 채 새 전환 간선·새 명명 `flow` 추가 | `Minor` | 기존 경로는 호환되고 새 경로만 는다 (`is_new`) |
   | 화면 ID와 공개 전환 그래프를 유지한 채 문구·스타일·배치만 수정 | `Patch` | 전환 호환성이 유지된다 |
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
| `lib/design_studio_worker/design_studio_operator.ml:22-53` | 새 `Reads_only` 동작 `prototype`에서 선택과 출처를 확인한 뒤 보드용 HTML을 청크로 반환 |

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
  - **PR 2 (`carry.ts` 무JS `prototype.html` + `DesignRecordsLaws` `A_screen`/`A_transition`)**: 릴리스 포맷과 SemVer 판 규칙을 독립 검증한다. 완료 기준에 (a) 무JS `prototype.html`에서 유효성 미달 시 마우스 클릭과 키보드 `Enter` 모두 이동이 차단되고, 유효성 통과 시 클릭과 `Enter` 모두 다음 화면으로 이동하며, 클릭·키보드 동치를 보장할 수 없는 전환은 `Loss(approximated)`에 기록됨을 확인하는 시험과, (b) 화면 삭제·화면 유지 중 공개 전환 삭제·전환 대상 변경(`Major`), 새 화면·새 전환 추가(`Minor`), 스타일만 변경(`Patch`) 5가지 SemVer 판정 단위 시험을 포함한다.
  - **PR 3 (보드 `DesignScreens` 전환기 + `sandbox=""` 인터랙티브 미리보기)**: C5에 따라 보드용 문서를 제공한다. 대시보드 E2E에서 첫 화면 → 다음 화면 → 첫 화면을 클릭과 키보드 `Enter`로 각각 확인한다. 진입 뒤 부모 주소와 문서 요청 수가 그대로이고, 매 단계 보이는 화면이 하나인지 확인한다. 필수 입력이 비어 있을 때는 클릭과 키보드로 이동할 수 없고, 올바르게 채운 뒤에는 두 방식 모두 동작해야 한다. 비교 대상을 바꾼 뒤 늦게 온 문서가 표시되지 않는 경우도 검증한다.

## 8. 위험과 아직 모르는 것

| 위험 | 지금 아는 것 | 대응 |
|---|---|---|
| `@scope (#screen-<id>)` 지원 범위와 스타일 격리 | 최신 Chromium·Safari·Firefox가 `@scope`를 지원하지만, 작성자 CSS에 `:root`나 `body` 규칙이 있으면 스코프 밖으로 샐 수 있다 | `prototype.ts`가 화면별 CSS의 `:root`/`body` 셀렉터를 `#screen-<id>`로 재작성하고, 변환 못한 전역 규칙은 `Loss`에 `approximated`로 적는다 |
| 16단계 플로우가 `limits.ts` 60초 CPU 한도에 걸릴 수 있다 | 1화면 2폭 그리기가 바쁜 머신에서 ~10초 걸렸다(RFC §11) | `flow`는 단일 프레임(예: `390`) 기준으로 재현하고, 기본 8단계 이하를 권고하며 단계당 `see()`에서 변하지 않은 글꼴 재계산을 건너뛴다 |
| `form:valid`/`:invalid` CSS 전환만으로 입력 필드 내 직통 `Enter` 제출이나 다중 단계 분기를 `prototype.html`에서 완전히 표현하기 어렵다 | 무JS 제약의 본질적 한계다 | 검증이 필요한 여정은 `design_look flow`가 Chromium 네이티브 `checkValidity()`로 증명하고, 클릭·키보드 동치를 보장하지 못하는 전환은 `Loss`에 `approximated`로 빠짐없이 적는다 |
| `<iframe sandbox="">` 안에서 `popover`나 `<dialog>` 상단 레이어가 일부 브라우저에서 클리핑될 수 있다 | iframe 뷰포트 크기에 갇힌다 | 보드의 미리보기 iframe 높이를 선택 프레임 크기(예: `390×844`)로 명시하고 모바일 스크롤을 내부에 둔다 |
