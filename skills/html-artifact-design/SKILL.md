---
name: html-artifact-design
description: "Designs self-contained HTML artifacts for keeper_artifact_publish using the MASC @layer masc-foundation design system, inline SVG diagrams, and zero-JS data-masc-chart tables inside a strict sandbox=\"\" iframe. Use when publishing standalone HTML reports, architectures, comparisons, RCAs, or metric dashboards instead of plain paragraphs, and for product or feature pages, slide decks and parallax stories that move with CSS alone; use diagram-in-chat for inline chat mermaid drawings."
---

# HTML 산출물 시각 설계

`keeper_artifact_publish(format="html")`로 게시한 문서는 대시보드에서 `sandbox=""` iframe으로 렌더링된다.
평문을 길게 나열하기보다 표현 대상에 맞는 레이아웃·KPI 카드·인라인 `<svg>`·자동 차트 표로 구조를 드러낸다.

## 0. 그리는 길 고르기

| 문서 | 길 |
|---|---|
| 지표·표·기록을 읽고 찾는 보고서, 정기 보고 | 이 스킬의 부품으로 쓴다. 대시보드 테마를 따라간다 |
| 첫인상·글꼴·그림이 내용만큼 중요한 페이지 (제품·기능 소개, 이야기, 발표 슬라이드, 포스터) | `design_*` 도구가 있으면 Design Studio에서 그린다. 그릴 때마다 그림과 잰 흠이 돌아와서, 게시하기 전에 보고 고친다. 도구가 없으면 직접 쓴다. 두 길 모두 패럴랙스, 고정 그림, 슬라이더를 쓰기 전에 `references/pages-with-motion.md` 를 읽는다 |

Design Studio에서 마친 시안은 HTML을 다시 쓰지 않고 게시한다.

1. `design_release`에 시안을 `draft`로 준다(`slow-bread/4`). 답에 발행한 판의 주소가 있다(`slow-bread@1.0.0`).
2. `design_read`에 `"of": "slow-bread@1.0.0", "file": "page.html"`을 준다. 답에 저장된 파일의 `sha256`이 있다. 12,000바이트까지의 페이지는 파일 없이 글로 온다.
3. `keeper_artifact_publish`에 `format="html"`과 함께 그 값을 `artifact`로 준다. 글로 온 페이지는 `content`로 준다.

이 페이지는 글꼴과 그림을 안에 담고 있고 파운데이션을 끈 채 나간다. 그래서 대시보드와 공유 링크에서 그린 모습 그대로 보이고, 대시보드 테마를 따라가지 않는다. 1절의 차단·금지 규칙은 이 페이지에도 해당하고, 2절부터는 이 스킬의 부품으로 쓰는 문서에 해당한다.

## 1. `sandbox=""` 실행 환경 규칙

저장된 원본 HTML 바이트는 그대로 보존된다. 파운데이션 CSS는 보여 줄 때 덧붙는다.

| 보는 곳 | 파운데이션 CSS | `data-masc-chart` 차트 | 라이트·다크 |
|---|---|---|---|
| 대시보드 프리뷰 | 붙는다 | SVG로 합성된다 | 대시보드 테마를 따른다 |
| 대시보드 「다운로드」 | 프리뷰와 같은 HTML을 받는다 | 합성된 SVG가 들어 있다 | 받을 때의 대시보드 테마 |
| 공유 링크(`/shared/artifacts/…`) | 붙는다 | 합성하지 않아 표로 보인다 | `on` 또는 `theme` 문서는 읽는 사람의 OS 설정, 그 밖은 라이트 |
| 대시보드 「본문 복사」 | 붙지 않는다(원본) | — | — |

공유 링크는 `<html data-masc-foundation="on">`(또는 `"theme"`)을 선언한 문서에만 테마 색을 입힌다. 이 속성은 문서의 첫 요소인 `<html>` 태그에 둔다. 선언이 없으면 글꼴과 `.masc-*` 부품만 받는다.

| 구분 | 항목 | 이유 |
|---|---|---|
| **허용** | 인라인 `<style>`, CSS 변수·Grid/Flexbox, `:checked` 라디오 탭, `<details>/<summary>` | 스크립트 없이 반응형 레이아웃과 접이식/탭 인터랙션을 제공한다 |
| **허용** | 인라인 `<svg viewBox="...">`, `<figure data-masc-chart="column\|bar\|line\|pie">` | 인라인 `<svg>`는 선명한 벡터로 그려진다. `data-masc-chart` 표는 대시보드 프리뷰와 다운로드에서 자동 SVG 차트로 합성되고, 내보낸 PDF와 문서에도 차트로 들어간다. 공유 링크에서는 표로 보인다 |
| **허용** | `/api/v1/attachments/att_<sha256>` (`<img src>`) | 대시보드가 인증된 작업 공간 이미지를 인라인 `data:` URI로 사전 주입한다. 공유 링크는 주입하지 않아 그 자리가 빈다 |
| **차단** | `<script>`, 인라인 `on*` 핸들러, `<canvas>` JS 렌더링, `<form>` 제출, 대시보드 API 직접 호출 | `sandbox=""`가 스크립트 실행·폼·동일 출처(인증 쿠키) 접근을 차단한다 |
| **금지** | `<a href="#...">` 문서 내 앵커 목차·점프 링크 | `srcdoc` iframe은 프래그먼트 URL(`#...`)을 부모 대시보드 URL 기준으로 해석해 `about:srcdoc`을 벗어나 프리뷰를 비워 버린다. 섹션 전환에는 `<details>/<summary>` 아코디언이나 순수 CSS `:checked` 라디오 탭을 쓴다 |
| **금지** | 외부 CDN `<link rel="stylesheet">`/`<script>`/`@import`/웹폰트/외부 이미지 URL | 대시보드와 공유 링크의 CSP가 외부 요청을 막아 그 자리가 비어 보인다. 내려받아 연 파일에는 이 CSP가 없어 제3자 요청이 나간다 |

## 2. MASC 파운데이션 디자인 시스템 (`@layer masc-foundation`)

대시보드는 HTML 프리뷰의 `<head>` 맨 앞에 `<style data-masc-artifact-foundation="v1">`을 `@layer masc-foundation`으로 자동 주입한다.
레이어 우선순위가 낮으므로 산출물 내부의 일반 `<style>` 규칙은 `!important` 없이 파운데이션을 덮어쓸 수 있다.

### 자동 브리지 토큰 (미스타일 HTML · MASC 옵트인 문서에서 다크/라이트·프리셋 실시간 추적)

대시보드 OKLCH 다크/라이트·프리셋 테마의 실시간 자동 추적은 **별도 색상 지정이 없는 HTML**과 **MASC 옵트인 HTML**(`<html data-masc-foundation="on">`, `.masc-*` 프리미티브 클래스, `@layer masc-fallback`, 또는 작성자가 직접 선언하지 않은 정확한 MASC 색·표면 토큰 `var(--bg-1)` 등)에 적용된다. 옵트인 없이 자체 색상 CSS나 고정색 인라인 SVG를 쓴 HTML은 **색상 보존 모드(color-preserving mode)**로 유지되어 작성자 색을 건드리지 않으며, 자동 합성 차트 카드에는 대비가 짝지어진 라이트 기본 토큰만 제공한다.

- **배경·표면**: `--bg-0` (페이지), `--bg-1` (카드/표), `--bg-2` (보조 표면/헤더), `--bg-3` (상승), `--bg-4` (강조)
- **전경·경계**: `--fg-1` (제목/강조), `--fg-2` (본문), `--fg-3` (보조/라벨), `--fg-4` (비활성), `--line-1`..`--line-3`
- **의미 색**: `--brass-1` (핵심 액센트), `--ok` / `--ok-fg`, `--warn` / `--warn-fg`, `--err` / `--err-fg`, `--info` / `--info-fg`, `--stalled` / `--stalled-fg` (각 `*-soft`, `*-border` 포함)
- **다계열 팔레트**: `--k-1`..`--k-12`
- **타이포·간격**: `--font-sans` (Pretendard/한글 시스템 산세리프), `--font-mono` (JetBrains Mono/고정폭), `.tnum` (고정폭 숫자 `tabular-nums slashed-zero`), `--sp-0`..`--sp-6`, `--radius-xs`..`--radius-pill`

### 시맨틱 프리미티브 클래스

| 클래스 | 용도 | 주요 속성/조합 |
|---|---|---|
| `.masc-doc` | 문서 중앙 컨테이너 (`max-width: 860px`, 바로 붙은 `.masc-section` 사이에 구분선) | `<main class="masc-doc">` |
| `.masc-hero` | 문서 머리. 상자 없이 제목·부제 아래에 가는 선 | `.masc-eyebrow`, `<h1>`, `.masc-subtitle`, `.masc-meta` |
| `.masc-section` | 섹션 블록 (수직 간격 일관화) | `<h2>` + 본문/카드/표 |
| `.masc-grid` | 반응형 카드 그리드 | `data-cols="2\|3\|4"` (좁은 화면 자동 축소) |
| `.masc-split` | 2열 비교 레이아웃 (720px 이하 1열) | 전후 비교·대안 대조 |
| `.masc-card` | 표면 카드 (`--bg-1` + `--line-1`) | 일반 섹션/비교 블록 |
| `.masc-action` | `data-masc-surfaces`를 켠 문서의 버튼 색과 키보드 포커스 표시 | `<summary class="masc-action">` |
| `.masc-kpi` | 핵심 지표 타일 | `.masc-kpi-label`, `.masc-kpi-value`, `.masc-kpi-delta[data-tone]` |
| `.masc-badge` | 상태·분류 필 배지 | `data-tone="ok\|warn\|err\|info\|brass\|neutral"` |
| `.masc-callout` | 결론·경고 박스. 톤은 옅은 바탕색과 테두리로 | `data-tone="ok\|warn\|err\|info\|brass"` |
| `.masc-bar` / `.masc-bar-fill` | 순수 CSS 가로 비율·진행 막대 | `style="--fill: 82%"` + `data-tone="ok\|warn\|err\|info\|brass"` |
| `.masc-timeline` / `.masc-step` | 세로 연결 점·레일 타임라인 | `data-tone="ok\|warn\|err\|info"` |
| `.masc-kv` | 2열 키-값 명세표 (`<dl>`) | `<dt>` 라벨 + `<dd>` 값 |
| `.masc-diagram` | 인라인 `<svg viewBox>` 전용 프레임 | 가로 스크롤 안전·중앙 정렬 |
| `.masc-code-block` | 제목 표시줄이 있는 코드·증명 블록 | `.masc-code-head` + `.masc-code-lang` + `<pre><code>` |
| `<div role="region">` | 넓은 표를 감싸는 가로 스크롤 칸. 안의 셀은 단어를 중간에서 자르지 않는다 | `<div role="region" tabindex="0" aria-label="…"><table>…</table></div>` |

### 카드 질감과 버튼 색을 함께 쓰기

첫 `<html>` 태그에 `data-masc-foundation="on"`과 `data-masc-surfaces`를 함께 쓴다.
`"theme"`은 `"on"`과 같다. 어느 쪽이든 `data-masc-surfaces`는 값 없이 붙인다.
기존 모양을 유지하려면 이 속성을 뺀다. `data-masc-surfaces="false"`도 켜진 상태다.

```html
<!doctype html>
<html lang="ko" data-masc-foundation="on" data-masc-surfaces>
  <head><meta charset="utf-8"><title>측정 기록</title></head>
  <body>
    <article class="masc-card">
      <h1>첫 화면 열기</h1>
      <details>
        <summary class="masc-action">측정 조건 보기</summary>
        <p>브라우저 캐시를 비우고 첫 화면을 열었다.</p>
      </details>
    </article>
  </body>
</html>
```

예시에서 내용을 펼치고 접는 동작은 `<details>`가 맡는다.
미리보기와 다운로드에는 대시보드에서 고른 카드 질감과 그림자, 버튼 색이 들어간다.
공유 링크의 기본 카드는 질감과 그림자가 없다. 버튼 색은 읽는 사람의 라이트·다크 설정을 따른다.

직접 CSS를 쓸 때는 공유 링크에 없는 값도 고려한다.

| 쓰는 곳 | 대시보드 변수 | 공유 링크의 기본값 |
|---|---|---|
| 카드 질감과 그림자 | `--look-panel`, `--look-shadow` | 둘 다 `none` |
| 버튼 배경과 글자 | `--cta-bg`, `--cta-fg` | `--brass-1`, `--bg-0` |
| 버튼에 마우스를 올릴 때와 키보드로 선택할 때 | `--cta-bg-hover`, `--focus` | `--brass-2`, `--brass-1` |

버튼 배경은 `var(--cta-bg, var(--brass-1))`, 글자는 `var(--cta-fg, var(--bg-0))`으로 짝지어 쓴다.

### 켜고 끄기

- 자체 색을 일부 쓰면서 테마도 따라가려면 `<html lang="ko" data-masc-foundation="on">` 을 선언한다.
- `:root` 에 토큰 기본값을 레이어 없이 쓰면 대시보드 테마를 덮어쓴다. `@layer masc-fallback` 안에 넣는다.
- 주입을 끄거나 원본을 다른 곳에 붙일 문서를 만들 때는 `references/foundation-opt-in-and-out.md` 를 읽는다.

## 3. 보고서의 시각 구조 선택표

소개, 발표, 이야기 페이지는 이 표에서 고르지 않는다. `references/pages-with-motion.md` 를 따른다.

| # | 표현 대상 | 기본 시각 구조 | 핵심 요소 |
|---|---|---|---|
| 1 | **핵심 지표·성능·비용 보고** | `.masc-hero` + `.masc-grid[data-cols="3\|4"]` | `.masc-kpi` (`.tnum` 수치 + `data-tone` 증감) + `.masc-bar` 또는 `data-masc-chart` |
| 2 | **아키텍처·데이터 흐름·상태 머신** | `.masc-diagram` + `.masc-kv` | 인라인 `<svg viewBox>` (`<defs><marker>` 화살표, 계층 박스, `--info`/`--ok`/`--brass-1` 상태 색) |
| 3 | **비교·대안 평가·전후(Before/After)** | `.masc-split` + 매트릭스 표 + `.masc-callout` | 2열 카드 대조, 항목별 `.masc-badge` 판정, 하단 권장 결론 박스 |
| 4 | **사건 타임라인·장애 RCA·로드맵** | `.masc-timeline` + `.masc-step` | 시각/단계별 점 색(`err`→`warn`→`ok`) + 원문 로그·증거는 `<details>` 접이식 |
| 5 | **정량 추이·분포·비율 차트** | `<figure data-masc-chart="column\|bar\|line\|pie">` | 대시보드 프리뷰·다운로드의 자동 SVG 합성 + 원본 데이터 `<details>` (내보낸 PDF와 문서에도 차트와 표가 함께 들어간다) |
| 6 | **감사·검증·규격 적합성 보고** | 상단 통과율 `.masc-bar` + 판정 테이블 | `PASS`/`WARN`/`FAIL` `.masc-badge`, 실패 항목만 `<details open>`으로 원인 노출 |
| 7 | **다섹션 탐색형 문서 (No-JS)** | 순수 CSS `:checked` 라디오 탭 + `<details>/<summary>` 아코디언 | `<input type="radio">` + `:checked ~ .panel` 탭 전환 + `<details>/<summary>` 드릴다운 (`<a href="#...">` 앵커 링크는 `srcdoc` iframe이 부모 대시보드 URL로 이동해 프리뷰를 비우므로 사용 금지) |
| 8 | **형식 증명·이항 관계·상태 머신(FSM)·기술 강의** | `.masc-code-block` + `.masc-diagram` + 성질/전이 `<table>` | `<html lang="ko" data-masc-foundation="on">` 선언, `<pre><code class="language-...">`와 인라인 `<code>`, 짝지은 성질·상태 전이 `<table>`, 테마 안전 인라인 `<svg viewBox>` 또는 `<figure data-masc-chart="...">` |

### SVG 텍스트 가독성 규칙 (다크/라이트 공용)

- 문서 루트에는 `<html lang="ko" data-masc-foundation="on">`을 선언해 다크/라이트 OKLCH 토큰 브리지를 활성화한다.
- `<svg>`에 `fill`을 지정하지 않은 채 `<text>`의 `fill`도 생략하지 않는다. 모든 `<text>`/`<tspan>`에 `fill="var(--fg-1)"`(보조 라벨은 `fill="var(--fg-2)"` 또는 `fill="var(--fg-3)"`)를 명시한다.
- 루트 `<svg fill="none">`을 두어 내부 `<text>`가 투명하게 사라지게 하지 않는다. 윤곽선만 필요한 도형에는 각 `<circle>`/`<path>`/`<rect>`에 `fill="none"`을 준다.
- 다크·투명 표면 위에 `#000`/`#111`/`#222`/`#333`/`black` 같은 어두운 고정 색을 쓰지 않는다. 밝은 배경판 `<rect fill="#ffffff">` 위가 아닌 한 항상 `currentColor` 또는 `var(--fg-*)`를 사용한다.

## 4. `data-masc-chart` 표 규격 (대시보드 프리뷰·다운로드·내보내기)

```html
<figure data-masc-chart="column">
  <figcaption>주간 배포 건수</figcaption>
  <table>
    <tr><th>항목</th><th>성공</th><th>롤백</th></tr>
    <tr><td>W48</td><td>14</td><td>1</td></tr>
    <tr><td>W49</td><td>19</td><td>0</td></tr>
  </table>
</figure>
```

- `data-masc-chart` 값은 `column`, `bar`, `line`, `pie` 중 하나다.
- 첫 열 헤더는 범주 이름(예: `항목`), 나머지 열 헤더는 계열 이름, 각 데이터 행 첫 셀은 범주명이다.
- 수치 셀은 순수 숫자(`12`, `-4.5`, `0`) 또는 결측 빈 셀만 허용한다(`12건`, `1,200`, `45%`처럼 단위·쉼표를 섞지 않는다). `line` 차트는 빈 셀에서 선을 자연스럽게 끊는다.
- `pie`는 단일 계열·음수 불가·합계 양수 조건을 지켜야 한다.
- 차트 표에서는 `rowspan`/`colspan` 병합이나 중첩 서식을 쓰지 않는다(일반 본문 표에서는 사용 가능).
- 같은 `<figure>` 안에 직접 만든 `<svg>`를 넣으면 자동 차트 합성은 건너뛴다.
- 루트 `<html>`에 `data-masc-foundation="off"`가 설정되어 있으면 파운데이션 CSS와 함께 `data-masc-chart` 자동 SVG 합성도 비활성화된다.
- `data-masc-chart` 자동 차트 합성은 대시보드 프리뷰와 다운로드, PDF·HWPX·HWP·DOCX·PPTX·Markdown 내보내기에서 일어난다. 공유 링크와 내보낸 HTML·XLSX에서는 표 그대로 보인다.
- 산출물은 PDF·HWPX·HWP·DOCX·PPTX·XLSX·Markdown·HTML로 내보낼 수 있다. `<details>`는 펼쳐진 채로 들어간다. 라디오 탭은 PDF에 고른 탭만 찍히니 `@media print { .panel { display: block !important } }`처럼 모든 칸을 펼친다.
- 내보낸 문서의 차례와 슬라이드는 `<h1>`~`<h6>`에서, 엑셀 시트는 `<table>`에서 나온다. 제목과 표를 `<div>`로 흉내 내지 않는다.

## 5. 완성 예시

`references/examples.md` 에 그대로 게시할 수 있는 문서 두 개가 있다. 하나는 지표 카드·구조도·차트를 담은 보고서,
하나는 형식 증명·상태 전이·성질 표를 담은 문서다. 부품을 쓰는 법을 볼 때 읽는다.
문서의 짜임새는 담을 내용에서 정한다.
`references/pages-with-motion.md` 에는 소개·발표·이야기 페이지에서 움직이는 방법과 완성된 페이지 하나가 있다.
`keeper_skill` 을 이 스킬과 같은 `identity` 에 `file` 을 더해 부르면 온다.

## 6. 안티패턴 체크리스트

- **배경 또는 글자색 한쪽만 고정 hex/rgb 지정(`background: #fff`만 지정 또는 `color: #333`만 지정)**: 반대쪽 색이 테마 기본값과 충돌해 읽히지 않는다. 항상 MASC 시맨틱 토큰(`var(--bg-*)`, `var(--fg-*)`)을 쓰거나 배경과 전경을 반드시 쌍으로 함께 지정한다.
- **SVG `<text>`에 `fill` 생략 또는 다크 표면 위 `#000`/`#111`/`#222`/`#333`/`black` 고정색, 루트 `<svg fill="none">`**: 다크모드에서 라벨이 사라진다. `<html lang="ko" data-masc-foundation="on">`을 선언하고 `<text fill="var(--fg-1)">`·`<circle fill="none">`처럼 도형과 글자의 `fill`을 분리한다.
- **`<canvas>` + `<script>` 차트 라이브러리(Chart.js/D3 CDN)**: 샌드박스에서 실행되지 않아 빈 영역만 나온다. `data-masc-chart` 또는 인라인 `<svg viewBox>`를 쓴다.
- **고정 폭 픽셀 레이아웃(`width: 1200px`)**: 분할 패널에서 가로 스크롤이 생긴다. `.masc-doc`와 `.masc-grid`/`.masc-split`을 쓴다.
- **열이 많거나 셀에 긴 식별자가 든 넓은 표를 그냥 두기**: 860px 칸에 맞추느라 열이 줄어 `APPROVED`가 `APPR/OVED`처럼 잘린다. `<div role="region" tabindex="0">`로 감싸면 단어를 통째로 두고 그 칸만 옆으로 스크롤한다.
- **장문 산문 덩어리**: 핵심 결론은 `.masc-callout`이나 `.masc-kpi`로 끌어올리고, 긴 원문 로그는 `<details>`로 접어 둔다.
- **`<a href="#...">` 문서 내 앵커 목차·점프 링크**: `srcdoc` iframe에서는 프래그먼트 URL이 부모 대시보드 URL 기준으로 해석되어 `about:srcdoc`을 벗어나 프리뷰가 사라진다. 대신 `<details>/<summary>` 아코디언이나 순수 CSS `:checked` 라디오 탭을 사용한다.
- **차트 표 셀에 단위·쉼표 혼입(`1,200ms`)**: 자동 차트 파서가 숫자 열로 인식하지 못해 원시 표로만 남는다. 단위는 `<figcaption>`이나 열 헤더에 적고 셀에는 숫자만 넣는다.
