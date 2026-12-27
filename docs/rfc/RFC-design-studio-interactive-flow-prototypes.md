---
rfc: "design-studio-interactive-flow-prototypes"
title: "시안 하나에 페이지를 여럿 담고, 스크립트 없이 눌러 보며 잰다"
status: Draft
created: 2026-12-27
updated: 2026-12-28
author: yousleepwhen
related: ["keepers-draw-designs-and-people-choose-them", "design-studio-codebase-lift-and-parts", "design-studio-parallel-bakeoff-and-critics"]
---

# 시안 하나에 페이지를 여럿 담고, 스크립트 없이 눌러 보며 잰다

- **배경**: Design Studio가 페이지 한 장짜리 시안을 넘어, 여러 페이지로 이어지는 사용자 여정(온보딩, 입력 검증, 결제, 확인 대화상자)을 작성·재현·검증·체험할 수 있게 확장한다.
- **바뀌는 동작**:
  - Keeper는 시안의 글 하나에 페이지를 여럿 적는다. `data-page="menu"`를 붙인 요소가 페이지 하나다. 그 밖에 적은 것은 모든 페이지에 들어간다.
  - 페이지 사이는 보통 링크와 폼으로 잇는다.
  - `design_look`의 `flow`는 요소를 실제로 누르고 칸에 실제로 적는다. 단계마다 기본 약속과 `keep` 약속을 잰다.
  - 릴리스에는 페이지마다 파일이 하나씩 들어간다. 눌러 볼 수 있는 파일 `prototype.html`도 하나 들어간다.
  - 스크립트는 어디에서도 돌지 않는다.
- **앞선 결정과의 관계**: [RFC-keepers-draw-designs-and-people-choose-them.md](RFC-keepers-draw-designs-and-people-choose-them.md)의 D1(불변 시안), D3(기본 약속), D6(판정은 증명된 코드가 한다), 4장(스크립트 금지·네트워크 차단)을 그대로 지킨다. 그 RFC의 D9는 이 문서로 이끈다.
- **고친 까닭(2026-12-28)**: 여러 페이지를 담는 방식이 둘 있었다. 하나는 페이지마다 글을 따로 두고, 하나는 글 하나에 모두 적는다. 같은 세 경우를 두 방식으로 적어 견준 뒤 하나로 합쳤다(9장).
- **브라우저로 확인한 것(2026-12-28)**: 8장의 물음에 답했다. 폰 폭에서 누르는 법(C3), `prototype.html`이 하지 못하는 것(C4), 보드의 프레임(C5)을 그 답에 맞춰 고쳤다.
- **코드 기준**: `main` `d4b952d4f84` (`d4b952d4f8492d37e7169f2be3b15b9f660522f2`).
- **말**: 이 문서에서 「페이지」는 시안에 담기는 한 장이다. 「화면」은 대시보드 화면이다.

## 0. 요약

Figma 프로토타입은 정적 벡터 아트보드를 화살표로 이어 붙인다. 실제 브라우저 리플로우, HTML5 폼 제약 검증, 긴 한글 줄바꿈, 열린 팝오버 위 명암 대비는 전혀 검증하지 못한다. Design Studio는 실제 Chromium과 기본 약속 검사를 이미 갖고 있다. 다만 페이지 한 장과 상태 하나(`states.ts`)까지만 본다.

| 층 | 지금 상태 (`d4b952d4f84`) | 이 RFC가 더하는 것 | 하지 않는 것 |
|---|---|---|---|
| **시안** (`compose.ts`, `nodes.ts`) | 글 하나가 페이지 하나다 | 글 하나 안의 `data-page`, `<design>/<n>:<page>` 주소. 저장하는 모양은 그대로다 | 작성자 자바스크립트 허용, 임의 런타임 상태 머신 |
| **검증 엔진** (`tools/design`) | `states.ts`·`cases.ts`가 페이지 하나의 1단계 상태·스트레스만 본다 | 링크와 단추를 눌러 페이지를 넘기는 `flow`. 매 단계 기본 약속 + `keep` 측정 | 페이지 스크립트 실행, 외부 네트워크 요청 |
| **내보내기·보드** (`carry.ts`, `design-board`) | 정적 `page.html`과 WebP 스크린샷만 제공한다 | 페이지마다 파일 하나, 눌러 보는 파일 `prototype.html`, 보드의 페이지 넘기기와 체험 패널 | `allow-scripts` iframe, 서버 전용 HTTP 경로 추가 |
| **증명** (`proofs/`) | `DesignLinesLaws`와 `DesignRecordsLaws`만 있다 | 없다. 페이지 파일은 `DesignRecordsLaws`에 이미 있는 `A_part`로 센다 | 브라우저 이벤트 루프 형식 증명 |

## 1. 지금 무엇이 문제인가

| 문제 | 확인한 코드 좌표 (`d4b952d4f84`) | 실제 동작 |
|---|---|---|
| 시안이 페이지 한 장에 묶여 있다 | `tools/design/src/compose.ts:121-134`, `tools/design/src/carry/carry.ts:61-131` | 글 하나를 페이지 하나로 조립하고, 파일도 `page.html` 하나로 낸다. 목록→상세→결제처럼 이어지는 페이지를 한 시안 번호와 한 릴리스로 묶지 못한다 |
| 상태 검사가 1단계에 그친다 | `tools/design/src/states.ts:171-213`, `tools/design/src/eyes/hold.ts:21-146`, `tools/design/src/cases.ts:59-77` | `inState`는 요소 하나를 `hover`·`open`·`wrong` 상태로 넣었다가 바로 `hold.back()`으로 되돌린다. "잘못된 이메일 입력 → 제출 거부 → 수정 후 제출 → 다음 페이지 이동" 같은 연쇄 여정을 잴 수 없다 |
| 폼 검증과 다음 페이지의 연쇄 결함을 놓친다 | `tools/design/src/eyes/able.ts:179`, `tools/design/data/eyes.json:4-31` | `readAble`이 HTML5 제약 속성을 알아보고 `eyes.json`이 기본 검사 28개를 갖고 있지만, 실제 입력과 제출 뒤 열리는 페이지·오류 문구·팝오버를 연쇄로 재지 않는다 |
| 사람이 보드나 릴리스에서 눌러 볼 수 없다 | `tools/design/src/carry/carry.ts:61-131`, `dashboard/src/workspaces/design-board/design-stage.ts:48-71` | `carry.ts`는 단일 `page.html`만 내보내고, `DesignStage`는 정적 WebP `<img>`만 띄운다 |

## 2. 결정과 아키텍처

### C1. 글 하나에 페이지를 여럿 적는다

```html
<style> … </style>
<header>느린빵 <nav><a href="home.html">첫 화면</a> <a href="menu.html">빵</a></nav></header>
<main data-page="home"><title>느린빵</title> … </main>
<main data-page="menu"><title>오늘 굽는 빵</title> <style> … </style> … <a href="order.html">주문하기</a></main>
<main data-page="order"><title>주문</title> … </main>
<footer> … </footer>
```

- **쓰는 법**
  - 페이지는 나란히 적는다. 모두를 요소 하나로 감싸도 된다. 적은 차례가 페이지의 차례다.
  - 밖에 적은 것은 모든 페이지에 들어간다. 머리글을 밖에 한 번 적으면 페이지마다 어긋나지 않는다. 몇 페이지에만 있는 것은 부품으로 만든다.
  - 밖에 적은 `<style>`은 모든 페이지에 적용된다. 페이지 안에 적은 `<style>`은 그 페이지에만 적용된다.
  - 페이지마다 `--page-number`와 `--page-count`가 있다. 「4 / 5」 같은 숫자를 손으로 고치지 않는다.
  - `data-page`가 없는 글은 페이지 하나다. 그림도 파일도 지금과 바이트까지 같다.
- **저장하는 모양은 그대로다.** 시안은 지금처럼 글 하나(`sheet`)를 갖는다. 토대, 부품, 그림, 언어는 모든 페이지가 함께 쓴다. 토대의 색이나 글자 크기를 한 번 고치면 여정 전체에 적용된다. 페이지를 넣고, 옮기고, 빼는 일은 `design_edit`의 `put`, `move`, `remove`로 한다.
- **페이지마다 따로 그린다.** 다른 페이지는 숨기지 않고 빼고 그린다. 그래서 그림과 나가는 파일이 같다.
  - 그림 `menu 390`은 폭 390에서 본 메뉴 페이지다. 그림 `390`은 모든 페이지를 차례대로 놓은 한 장이다.
  - `frames`에 `share 1200x630`처럼 페이지 이름을 함께 적으면 그 페이지는 그 크기로만 그린다.
  - 한 번에 40장까지 그린다. 넘으면 무엇을 그리지 않았는지 말하고, 그 그림은 `design_look`으로 본다. 40장을 그리는 데 브라우저가 CPU 시간 25초를 썼다. 한도 60초 안이다(8장).
- **이름**: `^[a-z][a-z\d]*(-[a-z\d]+)*$`(`carry.ts:43` `NAME`과 같다), 40자까지. `slide`, `dark`, `sheet`, `prototype`과 `e12` 꼴은 쓰지 못한다. 크기, 파일, 요소의 이름으로 이미 쓰고 있다.
- **주소 문법** (`lib/design_studio_worker/design_studio_address.ml:90-105`)
  - 기존 구분자 `/`(시안 번호), `@`(릴리스 판), `#`(요소 마크)와 겹치지 않는 `:`(콜론)을 페이지 구분자로 쓴다.
  - 예: `slow-bread/4:checkout`, `slow-bread@1.0.0:checkout`, `slow-bread/4:checkout#e12`.
  - `#`로 먼저 자르고 왼쪽을 `:`로 자르면 모호함이 없다.
  - 페이지를 뺀 `slow-bread/4`는 시안 전체다. `design_read slow-bread/4:menu`는 메뉴 페이지의 글과 개요만 준다.
- **요소 마크**: 시안을 이미 말한 곳에서는 `checkout:e12`로 적는다. `design_edit`, `flow`, 보고서가 그렇다. 번호는 페이지마다 따로 센다. 그래서 한 페이지를 고쳐도 다른 페이지의 마크는 그대로다. 페이지 밖에 적은 요소는 어느 페이지에서 보아도 `e3`이다.
- **페이지를 구분할 수 없으면 그리지 않는다.** 쓸 수 없는 이름이거나, 이름이 같은 페이지가 둘이거나, 앞 페이지를 닫지 않아 다음 페이지가 그 안에 들어갔을 때다. 글을 통째로 보냈으면 저장하고, 어디를 고칠지 답한다. 멀쩡하던 시안이 `design_edit` 한 번으로 그렇게 되면 그 고침을 거절한다. 그릴 수 없는 시안이 보드에 하나 더 남지 않게 하기 위해서다.
- **닫지 않은 태그가 삼킨 페이지는 알린다.** `<style>`을 닫지 않으면 다음 페이지가 그 안의 글자가 되어 사라진다. `data-page`로 적힌 이름과 실제로 읽은 페이지를 견준다. 빠진 것이 있으면 「`menu`는 `home`의 `e3`에서 닫지 않은 `<style>` 안에 있다」고 알린다.

### C2. 이동과 상태는 보통 HTML로 적는다

작성자는 자바스크립트를 단 한 줄도 쓰지 않는다. 모든 전환은 브라우저 표준 HTML·CSS로 표현한다. 새로 배울 속성은 `data-page` 하나다.

| 종류 | 문법 | 동작 |
|---|---|---|
| **페이지 이동** | `<a href="menu.html">`, `<a href="menu.html#today">` | 그 페이지로, 또는 그 페이지의 한 자리로 간다. 지금 페이지로 가는 링크에는 엔진이 `aria-current="page"`를 붙인다 |
| **폼 제약 검증** | `<form action="confirm.html">` + `required`, `pattern`, `type="email\|url\|number"`, `minlength`, `maxlength`, `min`, `max` + `:user-invalid` / `:valid` | 값이 맞으면 그 페이지로 간다. 입력값이 HTML5 제약을 어기면 브라우저가 이동을 막고, 그 칸은 `:user-invalid`가 된다 |
| **페이지 안 열림·접힘** | `<details>` / `<summary>` (`name` 아코디언), `popover` / `popovertarget` / `popovertargetaction`, `<dialog>` / `commandfor` / `command` | 기존 `eyes/hold.ts:39-46`이 지원하는 표준 HTML 네이티브 상호작용을 그대로 쓴다 |
| **순수 CSS 상태 분기** | `:target`, `:has()`, `:checked` 라디오·체크박스 탭과 스위치 | 자바스크립트 없이 탭 전환, 선택 카드 강조, 조건부 안내 문구를 그린다 |

- 주소는 나가는 파일의 이름이다. 글, 그림, 파일에서 주소가 같으므로 `a[href="menu.html"]` 같은 스타일도 그대로 적용된다.
- 다른 페이지로 가는 단추는 링크에 단추 모양을 준 것이다. 뒤로 가는 단추도 갈 페이지를 적은 링크다.
- 새 창으로 여는 링크(`target="_blank"`)도 적을 수 있다. `flow`, `prototype.html`, 보드는 그 페이지를 같은 창에서 연다. 새 창이 따로 열리면 보고 있는 창에는 아무 일도 없다.
- 링크와 폼은 사람이 눌러야 간다. 그래서 `still.ts`가 그대로 둔다. `<script>`, `on*`, `javascript:`는 지금처럼 모두 뺀다(`still.ts:20,112`).
- 없는 페이지로 가는 링크는 자리와 함께 알린다. 첫 페이지에서 링크를 따라가도 닿지 않는 페이지도 알린다. 발표 자료처럼 페이지 사이에 링크가 하나도 없으면 말하지 않는다. 저장과 그리기는 막지 않는다.

### C3. `design_look` `flow`: 실제로 눌러 본다 (`script-src 'none'` 샌드박스 내부)

`Protocol.how`(`design_studio_protocol.mli:125-131`)와 `Look`(`protocol.ts:146-161`)에 `flow` 갈래를 추가한다. 기존 `serve/answers.ts:85` 규칙대로 `state`, `stress`, `moments`, `cases`, `flow` 중 한 번에 하나만 받는다.

```ts
export type Step =
  | { readonly click: string }
  | { readonly fill: string; readonly with: string }
```

```json
{"of": ["sign-up/1:email"], "frame": "390", "flow": [
  {"fill": "email:e5", "with": "mina@"},            {"click": "email:e7"},
  {"fill": "email:e5", "with": "mina@example.com"}, {"click": "email:e7"}]}
```

- **가상 오프라인 라우팅**:
  - 현재 `tools/design/src/eyes/look.ts:119-216`은 `http://sheet.invalid/`의 `Document` 요청을 `Fetch.requestPaused`로 가로채 `Content-Security-Policy: script-src 'none'` 헤더와 함께 인메모리 HTML을 내려준다.
  - 이를 확장해 `http://sheet.invalid/menu.html`을 물으면 그 페이지를 준다. 폼이 붙인 `?` 뒤는 보지 않는다. 그 밖의 모든 URL은 지금처럼 `Fetch.failRequest`로 차단하고 `refused`에 기록한다.
  - 페이지는 브라우저가 스스로 갈아 끼운다. 네트워크 0바이트·스크립트 0바이트를 유지한다.
- **단계 실행기 (`tools/design/src/flow.ts`)**:
  - 상한: 한 `flow`는 최대 **16단계**, 폭 하나로 제한하고 전체 실행은 기존 `limits.ts:20` 감시(`work: 60s`, `megabytes: 3_000`, `seconds: 300s`) 안에 둔다.
  - `click`: 요소를 실제로 누른다. 링크, 폼 검증, 제출, `details`, `popover`, `dialog`는 브라우저가 스스로 한다.
    - 넓은 폭에서는 마우스로 누른다(`Input.dispatchMouseEvent`). 폰 폭에서는 손가락으로 누른다(`Input.dispatchTouchEvent`). 폰 폭에서 마우스로 누르면 아무 일도 일어나지 않는다(8장).
    - 요소 한가운데를 누른다. 링크가 두 줄에 걸치면 전체의 한가운데가 링크 밖일 수 있어서 첫 줄의 한가운데를 누른다. 다른 것이 그 자리를 덮고 있으면 무엇이 덮는지 적는다.
    - 누름의 답을 받고 한 번 더 오가면 이동이 시작됐는지 안다. 시간을 정해 두고 기다리지 않는다.
  - `fill`: CDP `DOM.focus` + `Input.insertText`로 실제 입력값을 넣는다. 날짜, 시간, 색, 범위 칸은 글자를 받지 않는다. 거기에는 엔진이 값을 바로 넣는다. 체크박스와 라디오는 `click`으로 고른다.
  - 제출은 단추를 누르는 것이다. 시작할 페이지는 주소에 적는다. 적지 않으면 첫 페이지다.
- **매 단계 측정과 판정**: 각 단계가 `drawing.settle()`로 멈출 때마다 다음 셋을 모두 잰다.
  1. `tools/design/data/eyes.json:4-31`의 **기본 약속**(`tools/design/src/house.ts:13-22`).
  2. 토대의 모든 **`keep` 약속**(`tools/design/src/promises.ts`, `Design_records_laws.held`).
  3. 전환 효과: `prints.ts:37`의 `sameAt`으로 직전 단계와 픽셀이 실제로 달라졌는지 본다. 눌러도 바뀌지 않는 단추를 여기서 찾는다. 지금 어느 페이지인지, 어느 칸이 왜 틀렸는지도 적는다.

  끝나면 `board.ts`의 `sets()`로 단계별 필름스트립 한 장과 단계별 텍스트 보고서를 만든다.
- **흐름은 저장하지 않는다.** 저장하면 시안의 모양과 판 규칙이 함께 바뀐다. 같은 흐름을 거듭 보내는 Keeper가 보이면 그때 정한다.

### C4. 나가는 파일: 페이지마다 하나, 그리고 눌러 보는 `prototype.html`

`tools/design/src/carry/carry.ts:61-131`은 페이지가 여럿인 시안을 내보낼 때 `page.html` 대신 두 가지를 낸다.

- `menu.html`처럼 페이지마다 하나: 그림과 같은 페이지다. 페이지 안에 적은 `<title>`이 그 파일의 제목이 된다. 글꼴과 그림이 안에 있고, 링크는 옆 파일로 간다. `form-action 'none'` 때문에 폼은 보내지지 않는다. 폼은 `prototype.html`에서만 다음으로 간다고 `Loss`에 적는다.
- `prototype.html`: 외부 의존·네트워크·자바스크립트 없이 브라우저에서 바로 클릭해 볼 수 있는 단일 HTML 파일.

**무JS 단일 파일 구현 원리**:
1. 모든 페이지를 `<section id="screen-<id>" class="ds-screen" [data-entry]>`로 한 문서 안에 넣는다. 토대, 밖에 적은 `<style>`, 부품 스타일, 서브셋 글꼴, `data:` 그림은 한 번만 싣는다. 페이지마다 프레임에 따로 넣으면 파일이 세 배에서 여섯 배 크다(8장).
2. 페이지 안에 적은 `<style>`만 `@scope (#screen-<id>)`로 감싼다. 여러 페이지에 있는 `id` 앞에는 페이지 이름을 붙이고, 그 `id`를 부르는 속성과 스타일도 같이 바꾼다. 밖에 적은 `<style>`의 `#pay`는 그 `id`가 있는 페이지를 모두 부른다: `:is(#home-pay, #menu-pay)`. 페이지의 `body`에 준 배경은 화면 전체를 칠하므로, 그 페이지가 보일 때만 `:root`에 준다.
3. 링크의 주소만 `#screen-menu`로 바꾼다. 요소는 그대로 둔다. 보드용 문서는 C5의 주소를 사용한다.
4. 순수 CSS만으로 활성 페이지를 전환한다. 페이지 안의 한 자리(`#pay`)로 가도 그 페이지가 보인다.
   ```css
   .ds-flow:has(:target) > .ds-screen:not(:target, :has(:target)),
   .ds-flow:not(:has(:target)) > .ds-screen:not([data-entry]) { display: none !important; }
   ```
5. `compose.ts:62`의 `SEALED` CSP(`default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; media-src data:; base-uri 'none'; form-action 'none'`)를 한 글자도 바꾸지 않는다.
6. 엔진이 `prototype.html#screen-menu`를 다시 그려 그 페이지의 그림과 견준다. 다른 곳은 `Loss`에 적는다. 내보낼 때 페이지마다 그림 한 장을 더 그린다.
7. **폼 제약 전환과 키보드·클릭 동치 계약 (`Loss` 기록 포함)**:
   - `<a>`에 `pointer-events: none`만 걸면 마우스 클릭만 막히고 키보드 `Tab`+`Enter`로 여전히 이동한다. `pointer-events: none` 단독 차단은 쓰지 않는다.
   - `<form action="next.html">`은 무JS `prototype.html`에서 마우스 클릭과 키보드 `Enter` **양쪽 모두** 유효성 미달 시 이동을 막고 통과 시 이동하도록 두 요소 쌍으로 변환한다.
     - 유효 통과용 링크 `<a class="ds-go-valid" href="#screen-next">`는 기본 `display: none`(포커스 트리·클릭 대상에서 완전히 제외)이고, `form:valid .ds-go-valid { display: inline-flex; }`일 때만 열린다. 링크는 단추의 글과 클래스를 그대로 갖는다. `button`에 준 스타일은 링크에도 적용되게 셀렉터를 넓힌다.
     - 유효 미달용 `<button class="ds-go-invalid" type="submit">`은 `form:valid .ds-go-invalid { display: none; }`로 숨는다. 미달 상태에서 클릭하거나 `Enter`를 누르면 `form-action 'none'` 아래에서 브라우저가 네이티브 HTML5 제약 검증(`:user-invalid`)을 표시하고 페이지는 이동하지 않는다.
   - 칸 안에서 `Enter`를 치면 빠진 칸은 알려 주지만, 다 맞아도 다음 페이지로 가지 않는다. 세 브라우저가 모두 그랬다(8장). 이것과 다중 조건 분기는 근사로 분류하고 `Loss` 원장(`tools/design/src/loss.ts:13-21`)에 `in: "prototype.html", outcome: "approximated"`로 기록한다. 함께 나가는 `DESIGN.md`와 Keeper 안내문에도 한 줄씩 적는다. 적지 않으면 고장으로 읽힌다. 실제 폼 제출·검증 동치 판정은 `design_look flow`가 맡는다.

### C5. 보드 인터랙티브 미리보기 계약

- **기본 화면 유지**: `DesignChoose`(`design-choose.ts`)와 `DesignDraft`(`design-draft.ts`)의 기본 비교 화면은 지금처럼 정적 WebP(`DesignStage`)다. 휴대폰 5분 선택(앞선 RFC 6장)과 좌표 기반 `DesignPins`가 깨지지 않는다.
- **페이지 넘기기**: 페이지가 여럿인 시안은 `DesignFrames` 옆에 페이지 선택기를 띄워 각 페이지의 WebP를 같은 자리에서 넘겨 본다. 링크의 자리는 그림과 함께 온다. 그림을 누르면 지금은 그 자리의 요소를 보여 주고 메모를 받는다. 그래서 링크를 따라가는 누르기는 따로 켠다.
- **선택적 「프로토타입 체험」 패널**:
  - 같은 페이지 목록과 링크에서 두 문서를 만든다. 독립 파일 `prototype.html`의 링크는 `#screen-<id>`, 보드용 문서의 링크는 `about:srcdoc#screen-<id>`다. 유효한 폼에서만 나타나는 이동 링크에도 출력별 주소를 적용한다. `srcdoc`에 상대 조각 주소를 쓰면 부모 문서의 기준 주소로 해석된다.
  - 보드용 문서에서 페이지로 가지 않는 링크는 지금 페이지를 가리키게 바꾼다. 눌러도 프레임이 바깥 주소로 가지 않는다.
  - 사용자가 「프로토타입 체험」을 열면 보드는 선택한 디자인·시안 리비전·렌더 결과에 대해 새 읽기 전용 `lane_operator` 동작으로 보드용 문서를 요청한다. 이 동작은 선택과 보관한 문서의 출처가 일치할 때만 바이트를 반환한다. 선택을 바꾼 뒤 도착한 이전 응답은 표시하지 않는다.
  - 기존 `Picture` 동작은 그림과 발행 TAR를 읽는다. 보드용 HTML 동작은 청크 전송 형식(원시 768 KiB, base64 인코딩 후 1 MiB)과 수신 SHA-256 대조를 재사용한다. 별도 HTTP 경로는 필요 없다.
  - 받아온 HTML은 격리된 iframe 안에서만 띄운다.
    ```html
    <iframe sandbox="allow-forms" srcdoc="..." title="인터랙티브 프로토타입"></iframe>
    ```
  - `allow-forms` 하나만 넣는다. 이것이 없으면 브라우저가 폼을 검증하기 전에 멈춰서, 빈 칸으로 「다음」을 눌러도 아무 일이 없다. 보내기는 `SEALED` CSP의 `form-action 'none'`이 막는다.
  - `allow-scripts`, `allow-same-origin`, `allow-top-navigation`은 넣지 않는다. 문서 자체의 `SEALED` CSP와 합쳐져 대시보드 세션 쿠키·DOM·네트워크에 닿을 경로가 없다.

## 3. 보안 증명 (Defense-in-Depth)

| 공격 경로 | 1차 정적 방어 (`still.ts`) | 2차 문서 정책 (`SEALED` CSP) | 3차 실행 격리 (Chromium / iframe) |
|---|---|---|---|
| `<script>`, `on*`, `javascript:` | `still.ts:20,112`에서 제거 | `default-src 'none'` (`compose.ts:62`), `script-src 'none'` (`eyes/look.ts:127`) | `Emulation.setScriptExecutionDisabled(true)` (`eyes/browser.ts:193`), 보드 iframe에 `allow-scripts` 미부여 |
| 외부 그림·스타일·글꼴 요청 | `still.ts:28-33,63-125`에서 제거 | `img-src data:; font-src data:` | `--host-resolver-rules=MAP * ~NOTFOUND`, `--proxy-server=http://127.0.0.1:9`, `Fetch.failRequest` |
| `<form action="https://...">` 데이터 유출 | 페이지로 가지 않는 폼을 자리와 함께 알린다 | `form-action 'none'` | 엔진은 오프라인 Chromium. 보드 iframe의 `allow-forms`는 검증만 살리고, 보내기는 CSP가 막는다 |
| 링크의 바깥 주소(`../`, `http://`) | 페이지 이름에 `.html`을 붙인 것만 페이지로 읽는다. 보드용 문서에서는 나머지를 지금 페이지로 바꾼다 | `base-uri 'none'` | 가상 라우터가 시안에 있는 페이지만 응답한다. iframe에 `allow-top-navigation`과 `allow-popups` 미부여 |
| 무한 루프·거대 플로우 DoS | 흐름은 16단계, 한 번에 그리는 그림은 40장 | — | `limits.ts:20` CPU 60s · RSS 3,000MB · 시계 300s 감시 |

## 4. 증명, 판 번호와 프로토콜

- **새 증명은 없다.** 없는 페이지로 가는 링크는 없는 그림이나 부품과 같은 사실이다. 아무것도 막지 않고 번호도 정하지 않으니 앞선 RFC D6의 판정이 아니다. 시험으로 지킨다.
- **페이지 파일마다 조각 하나를 센다.** `DesignRecordsLaws.v:493`의 `A_part`를 그대로 쓴다. 증명은 바뀌지 않고, `design_studio_pieces.ml`에 조각을 만드는 줄이 는다. 페이지가 하나인 시안의 파일은 `page.html`이다.

  | 변경 내용 | 판정 | 이유 |
  |---|---|---|
  | 페이지가 사라지거나 이름이 바뀐다 | `Major` | 그 파일을 가져다 쓰던 곳이 깨진다 |
  | 한 장이던 시안을 여러 페이지로 나눈다 | `Major` | `page.html`이 사라진다 |
  | 페이지가 는다 | `Minor` | 있던 파일은 그대로다 |
  | 문구·스타일·배치·링크만 바뀐다 | `Patch` | 링크는 페이지의 글이다. 따로 세면 꼬리말에서 링크 하나를 뺀 것이 `2.0.0`이 된다 |

- 작업자는 HTML을 읽지 않는다. 페이지 이름은 엔진이 알려 준다.
- **프로토콜 판**: `tools/design/src/protocol.ts:18`과 `lib/design_studio_worker/design_studio_protocol.ml:8`을 함께 올린다. 번호는 합칠 때 비어 있는 다음 수다. 번호는 엔진과 작업자가 같은 빌드라는 표시다.

## 5. 호출처 조사 (Call-site Census)

기준 커밋: `d4b952d4f8492d37e7169f2be3b15b9f660522f2`.

바뀌지 않는 것: `design_studio_words`와 `design_studio_store`(저장하는 모양), `proofs/`.

### OCaml 작업자

| 파일 | 변경 내용 |
|---|---|
| `lib/design_studio_worker/design_studio_address.{mli,ml}` | `:<page>` 읽기와 쓰기, 요소 마크 `menu:e12` |
| `lib/design_studio_worker/design_studio_protocol.{mli,ml}` | 그림이 어느 페이지의 것인지, 페이지마다의 제목·문서, 링크의 자리. `Protocol.how`에 `In_flow` 추가 |
| `lib/design_studio_worker/design_studio_make.ml:38-43`, `design_studio_look.ml:19-64` | `see`와 `frame`에 `menu 390`. `Protocol.how` 매치에 `In_flow` 분기 추가 |
| `lib/design_studio_worker/design_studio_exports.ml:154-187`, `design_studio_tools.{mli,ml}` | `how` 형상에 `flow` 추가, 여러 페이지를 적는 법 |
| `lib/design_studio_worker/design_studio_read_draft.ml:33-38`, `design_studio_report.ml` | 페이지 하나의 글과 개요, 페이지 목록과 흐름 한 줄 |
| `lib/design_studio_worker/design_studio_pieces.ml:14-27`, `design_studio_releases.ml:104-111` | 페이지 파일을 `A_part` 조각으로 |
| `lib/design_studio_worker/design_studio_board.ml:90-94`, `design_studio_operator.ml:27-67` | 그림마다 페이지와 링크. 새 `Read` 동작 `prototype`에서 선택과 출처를 확인한 뒤 보드용 HTML을 청크로 반환 |

### TypeScript 엔진·대시보드·문서 지점

- `tools/design/src/pages.ts`(신규), `compose.ts`, `nodes.ts`: 페이지를 읽고, 하나씩 조립하고, 페이지마다 번호를 센다.
- `tools/design/src/protocol.ts`, `frames.ts`, `studio.ts`, `board.ts`, `tell.ts`, `serve/questions.ts`, `serve/answers.ts`, `serve/draft.ts`: `menu 390`, 모두 놓은 그림, `flow` 질문과 응답.
- `tools/design/src/difference/`: 두 시안의 페이지를 이름으로 짝짓는다.
- `tools/design/src/eyes/look.ts:119-216`: 시안에 있는 다른 페이지를 `Fetch.requestPaused`에서 응답한다.
- `tools/design/src/flow.ts`(신규), `tools/design/src/tell-flow.ts`(신규), `tools/design/src/studio.ts:86-98`: `Hand.flow` 구현과 기본 약속 + `keep` 연쇄 측정.
- `tools/design/src/carry/carry.ts`, `tools/design/src/carry/prototype.ts`(신규), `tools/design/src/carry/guide.ts`: 페이지 파일과 무JS `prototype.html` 생성.
- `dashboard/src/workspaces/design-board/`: `design-answers.ts`, `design-look.ts`, `design-sheets.ts`, `design-stage.ts`, `design-draft.ts`, `design-choose.ts`, `design-prototype.ts`(신규 미리보기).
- `addons/design-studio/skills/design-studio/SKILL.md`, `addons/design-studio/guide.md`: 여러 페이지 적는 법과 `design_look flow` 안내.

## 6. 범위 밖 (Out of Scope)

- **작성자 자바스크립트 실행 허용**: 보안 경계(`script-src 'none'`)를 여는 어떤 예외도 두지 않는다.
- **서버 측 상태 저장·실제 백엔드 API 호출 시뮬레이션**: 플로우는 선언적 페이지 전환과 브라우저 네이티브 폼 검증까지만 다룬다.
- **다중 분기 데이터 바인딩(예: 입력한 이메일 텍스트를 다음 페이지에 템플릿 치환)**: JS 없는 정적 HTML 제약을 넘으므로 범위 밖이다.
- **드래그 앤 드롭·스와이프 제스처·복잡한 캔버스 물리**: 선언적 HTML·CSS로 검증 가능한 페이지 전환과 폼·팝오버·대화상자 여정에 집중한다.

## 7. 만드는 차례

각 단계는 앞 단계 위에 쌓는다. 2와 3은 서로 다른 파일을 고치므로 나란히 만든다.

| 단계 | 무엇이 보이면 끝인가 |
|---|---|
| **1. 여러 페이지를 그리고 내보낸다** (C1, C2, C4의 페이지 파일, 4장) | 머리글이 하나인 네 페이지짜리 가게를 `design_draw` 한 번으로 그리고, 그림 한 장에서 네 페이지를 본다. 없는 페이지로 가는 링크를 자리와 함께 알린다. 머리글의 낱말 하나를 고치면 네 그림이 바뀐다. 나간 파일은 디스크에서 열리고 서로 이어진다. 닫지 않은 태그가 삼킨 페이지를 알린다. `data-page`가 없는 글은 그림과 파일이 바이트까지 같다. 4장 표의 네 줄을 시험한다 |
| **2. 흐름을 눌러 본다** (C3) | 다섯 단계 가입에서 `mina@`는 거절되고 그 칸이 빨갛게 보인다. 고쳐 적으면 끝까지 간다. 두 번째와 세 번째 페이지에 심은 명암 대비와 겹침 흠을 그 단계의 보고서가 말한다. `walls.test.ts`로 외부 네트워크 0건·스크립트 실행 0건을 확인한다 |
| **3. 보드에서 페이지를 넘긴다** (C5) | 크기와 페이지를 따로 고른다. 따라가기를 켜고 그림 속 링크를 누르면 다음 페이지로 간다 |
| **4. `prototype.html`** (C4) | 유효성 미달이면 마우스 클릭과 키보드 `Enter` 모두 이동이 막힌다. 통과하면 「다음」을 누르거나 거기에 포커스를 두고 `Enter`를 쳐서 다음 페이지로 간다. 칸 안의 `Enter`처럼 동치를 보장할 수 없는 전환과 그림이 다른 곳은 `Loss`에 남는다 |
| **5. 보드에서 체험한다** (C5) | 대시보드 E2E에서 첫 페이지 → 다음 페이지 → 첫 페이지를 클릭과 키보드(링크나 단추에 포커스를 두고 `Enter`)로 각각 확인한다. 진입 뒤 부모 주소와 문서 요청 수가 그대로이고, 매 단계 보이는 페이지가 하나다. 필수 입력이 비어 있으면 두 방식 모두 이동할 수 없고, 올바르게 채우면 모두 이동한다. 비교 대상을 바꾼 뒤 늦게 온 문서는 표시되지 않는다 |
| **6. 그다음** | 여러 페이지에 하나씩 있는 것이 한 페이지에서만 어긋나면 알린다. 발표자 메모를 페이지에서 떼어 낸다. 고친 페이지만 다시 그린다 |

## 8. 브라우저로 확인한 것과 남은 위험

2026-12-28에 GitHub 러너(Ubuntu 24.04, macOS 26)에서 확인했다. 엔진의 그림 안에서 누르는 일은 Chrome 158과 159로 보았다. 나가는 파일과 보드의 프레임은 Chrome, Firefox 151, WebKit 26.5로 보았다.

### 확인한 것

| 물음 | 본 것 | 그래서 |
|---|---|---|
| 스크립트를 끈 채 눌러서 다음 페이지로 가는가 | 폭 1280에서는 마우스로 누르면 링크, 폼, `details`, `popover`, `dialog`가 모두 된다. 폭 390에서는 마우스 누름이 5초 안에 끝나지 않고 아무 데도 가지 않는다. 손가락 누름은 0.1초 안에 끝나고 링크, 빠진 폼, `details`, `popover`, `dialog`가 된다 | `flow`는 폰 폭에서 손가락으로 누른다 |
| 이동이 시작됐는지 어떻게 아는가 | 폭 1280에서 링크, 없는 페이지로 가는 링크, 폼, 페이지 안 자리를 25번씩 눌렀다. 누름의 답을 받고 한 번 더 오간 뒤에는 100번 모두 알 수 있었다. 손가락 누름에서는 아직 재지 않았다 | 시간을 정해 두고 기다리지 않는다 |
| 거절된 폼의 칸이 그림에서 빨갛게 보이는가 | 단추를 누르면 틀린 칸 네 개가 모두 `:user-invalid`가 된다. `checkValidity()`와 `reportValidity()`로는 되지 않는다 | `flow`는 단추를 눌러 제출한다 |
| `prototype.html`을 디스크에서 열어 눌러 볼 수 있는가 | 링크, 뒤로 가기, 페이지 안 자리, `Tab`+`Enter`, 빠진 폼, 맞는 폼, `details`, `popover`, `dialog`가 세 브라우저에서 모두 된다. 맞는 폼의 칸 안에서 `Enter`를 치는 것만 다음으로 가지 않는다 | C4대로 만들고, `Enter`는 `Loss`와 안내문에 적는다 |
| 한 문서에 넣어도 페이지가 그대로인가 | 9장의 세 시안에 세 장을 더한 열네 장이다. 첫 화면을 두 폭에서 찍어 견주니 세 브라우저 모두 같았다. 색 값(0~255)이 24보다 크게 다른 점은 하나도 없었다. 페이지마다 프레임에 넣어도 같지만 파일이 크다(101KB와 294KB, 141KB와 827KB, 114KB와 537KB) | 한 문서에 넣고 페이지의 스타일을 `@scope`로 나눈다 |
| 보드의 iframe 안에서도 되는가 | `srcdoc`, `allow-forms`, `about:srcdoc#screen-<id>`를 함께 쓰면 위와 똑같이 된다. `popover`와 `dialog`도 프레임 안에 보인다. `sandbox=""`이면 Chrome과 Firefox에서 빠진 칸이 빨갛게 되지 않는다. 주소가 `#`로 시작하면 프레임 안에 대시보드가 열린다. `blob:`으로 띄우면 링크가 움직이지 않는다. 바깥 링크를 그대로 두면 프레임이 그리로 간다 | C5대로 만든다 |
| 여러 장을 그려도 CPU 한도 60초(`limits.ts`) 안인가 | 네 페이지를 두 폭으로 6.8초, 열두 페이지를 두 폭으로 16.7초, 발표 자료 마흔 장을 25.0초에 그렸다(Ubuntu, 브라우저가 쓴 CPU 시간). 한 페이지를 한 번 더 보는 데는 0.5초(Ubuntu)와 0.9초(macOS)가 든다 | 한 번에 40장까지 그린다. 열여섯 단계 `flow`도 한도 안이다 |

### 남은 위험

| 위험 | 지금 아는 것 | 대응 |
|---|---|---|
| 실제 Safari와 휴대폰에서 다를 수 있다 | macOS 러너의 Safari 27.2는 자동 실행에서 문서를 열지 못했다. WebKit 26.5만 보았다. WebKit에서 손가락으로 누르면 `popover` 바깥을 눌러도 닫히지 않았다 | 4단계와 5단계에서 사람이 Safari와 휴대폰으로 한 번씩 눌러 본다 |
| 페이지 안에 적은 CSS가 다른 페이지로 샌다 | `@scope`는 세 브라우저가 모두 지원한다. `:root`나 `body` 규칙은 스코프 밖으로 샐 수 있다 | `prototype.ts`가 `:root`와 `body`를 `#screen-<id>`로 바꾸고, 다시 그려 다른 곳을 `Loss`에 적는다 |
| 사진이 많은 페이지는 CPU를 더 쓴다 | 잰 페이지에는 사진이 없었다 | 한도를 넘으면 그리기를 멈추고 무엇을 넘었는지 답한다. 시안은 저장돼 있다 |
| `fill`이 넣지 못하는 칸이 있다 | `select`를 고르는 법은 아직 정하지 않았다. 파일 칸에는 넣을 수 없다 | 2단계에서 정한다. 넣지 못한 칸은 그렇다고 적는다 |

## 9. 두 방식을 견준 것

하나는 페이지마다 글을 따로 두고, 하나는 글 하나에 모두 적는다. 네 페이지짜리 가게, 다섯 단계 가입, 목록과 상세와 대화상자가 있는 예약 데스크를 두 방식으로 적었다. Keeper가 보낼 부름을 그대로 만들어 글자를 셌다. 엔진이 두 방식의 글에서 같은 페이지 열한 장을 조립하는 것도 확인했다. 브라우저로 그리지는 않았다.

| 부름 하나의 글자 수 (고친 곳) | 페이지마다 글을 따로 | 따로, 머리글은 부품으로 | 글 하나에 모두 |
|---|---|---|---|
| 가게의 첫 시안 | 11,163 | 6,800 | 6,411 |
| 가게 머리글의 낱말 하나 고치기 | 215 (4) | 80 (1) | 73 (1) |
| 가입에 단계 하나 더 넣기 | 2,558 (14) | 684 (6) | 482 (2) |

글자 수로 고르지 않았다. 부품을 쓰면 첫 시안의 차이가 6%다. 글 하나를 고른 까닭은 셋이다.

- 부품을 아직 모르는 Keeper도 머리글을 한 번만 적는다. 페이지마다 적으면 한 장에만 옛 낱말이 남아도 알려 주는 것이 없다.
- 저장하는 모양과 `edit`, `element`, `fonts` 질문이 그대로다.
- 적은 차례가 페이지의 차례다. 요소를 다른 페이지로 옮기는 일도 `move` 한 번이다.

글 하나가 더 약한 곳도 셋이다.

- 닫지 않은 태그가 다음 페이지를 삼킨다. C1의 검사로 알린다.
- 한 페이지를 보고 밖에 적은 스타일이 다른 페이지에도 적용된다. 그 페이지 안에 적으면 된다.
- 한 페이지만 따로 읽기 어렵다. `design_read slow-bread/4:menu`가 그 페이지의 글을 준다.

페이지마다 글을 두는 방식에서 그대로 온 것은 이름과 주소, 표준 HTML로 하는 폼 검증과 열림, `sheet.invalid`로 페이지를 갈아 끼우는 법, 단계마다 재서 한 장에 놓는 그림, `prototype.html`, 보드의 체험 패널이다.

브라우저가 실제로 하는 일에 맞춰 다섯 곳을 바꿨다. HTML 표준과 Chromium 소스(2026-12-28에 읽음)가 근거다.

1. **이동은 `data-go` 대신 `href`와 `action`으로 적는다.** `data-go`만 붙인 `<a>`는 브라우저에게 링크가 아니다. Tab이 서지 않고, `a[href]` 스타일이 적용되지 않고, `state: focus`가 찾지 못한다. 내보낼 때 `<button>`을 `<a>`로 바꾸면 `button`에 준 스타일도 떨어진다.
2. **틀린 칸은 실제로 제출해서 찾는다.** `checkValidity()`는 틀린 칸을 찾지만 그 칸을 `:user-invalid`로 만들지 않는다. 제출하거나 고친 칸을 떠나야 그렇게 된다([폼 제출](https://html.spec.whatwg.org/multipage/form-control-infrastructure.html#form-submission-algorithm), [`:user-invalid`](https://html.spec.whatwg.org/multipage/semantics-other.html#selector-user-invalid)). `checkValidity()`만 부르면 거절된 단계의 그림에 빨간 칸이 없다.
3. **보드 iframe에 `allow-forms`를 넣는다.** 표준의 제출 순서에서 샌드박스 검사가 폼 검증보다 앞이다. `sandbox=""`이면 틀린 칸을 알리기 전에 제출이 끝난다.
4. **숨기는 규칙을 가장 세게 한다.** 페이지의 `body { display: grid }`가 `#screen-order { display: grid }`로 바뀌면 `.ds-screen { display: none }`을 이긴다. 그러면 여러 페이지가 한꺼번에 보인다.
5. **페이지 안의 자리로 가는 링크를 살핀다.** `#pay`로 가면 `:target`이 페이지에서 그 자리로 옮겨 가서 첫 페이지가 나온다. 두 페이지가 같은 `id`를 쓰면 첫 페이지의 것만 찾는다.
