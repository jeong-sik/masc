---
name: html-artifact-design
description: "Designs self-contained HTML artifacts for keeper_artifact_publish using the MASC @layer masc-foundation design system, inline SVG diagrams, and zero-JS data-masc-chart tables inside a strict sandbox=\"\" iframe, and pages whose scripts run once the reader starts them. Use when publishing standalone HTML reports, architectures, comparisons, RCAs, or metric dashboards instead of plain paragraphs, for documents to print or sign, spreadsheets, lessons with quizzes, and for product or feature pages, slide decks and parallax stories that move with CSS alone; use diagram-in-chat for inline chat mermaid drawings."
---

# HTML 산출물 시각 설계

`keeper_artifact_publish(format="html")`로 게시한 문서는 대시보드에서 `sandbox=""` iframe으로 렌더링된다.
평문을 길게 나열하기보다 표현 대상에 맞는 레이아웃·큰 숫자·목록·인라인 `<svg>`·자동 차트 표로 구조를 드러낸다.

## 0. 무엇을 보여 주고 싶은지 정하고 모양을 고른다

쓰기 전에 한 문장을 적는다. 「(누가) 이 페이지를 보고 (무엇을) 알거나 하게 된다.」 모양은 자료나 글의 이름이 아니라 이 문장으로 고른다. 같은 판매 기록도 사장이 올해를 기억하게 하려면 이야기, 담당자가 지역의 값을 찾게 하려면 시트, 왜 줄었는지 따지게 하려면 보고서, 신입이 기록 읽는 법을 배우게 하려면 강좌다.

부탁에 목적이 적혀 있지 않으면 누가 언제 볼지 부탁한 말에서 짐작해 하나를 고른다. 두 가지가 필요하면 한 페이지에 섞지 않고, 먼저 볼 것을 만든 뒤 다른 하나를 제안한다. 게시한 뒤 답에 무엇을 보여 주려고 이 모양을 골랐는지 한 문장으로 알린다.

| 읽는 사람이 하게 될 일 | 모양 |
|---|---|
| 근거를 따져 보고 판단한다 (분석, 정기 보고, 원인 찾기) | 보고서. 이 스킬의 3절로 쓴다. 대시보드 테마를 따라간다 |
| 인쇄하거나 서명한다 (규정, 공문, 제안서), 필요한 줄을 찾고 합계를 본다 (명단, 재고, 예산, 기록) | `references/documents-and-sheets.md` 를 읽고 문서지(`.masc-paper`)나 시트(`.masc-sheet`)로 쓴다 |
| 몇 가지를 기억하고 남에게 말한다 (결산, 성과 소개) | `references/stories.md` 를 읽고 이야기(`.masc-story`)로 쓴다. 한 화면에 한 가지씩 보여 준다 |
| 배우고 따라 한다 (강의, 교재, 익힘 문제) | `references/lessons.md` 를 읽고 강좌(`.masc-course`)로 쓴다 |
| 마음이 끌리거나 분위기를 느낀다. 첫인상·글꼴·그림이 내용만큼 중요하다 (제품·기능 소개, 발표 슬라이드, 포스터, 패럴랙스) | `design_*` 도구가 있으면 Design Studio에서 그린다. 그릴 때마다 그림과 잰 흠이 돌아와서, 게시하기 전에 보고 고친다. 도구가 없으면 직접 쓴다. 두 길 모두 패럴랙스, 고정 그림, 슬라이더를 쓰기 전에 `references/pages-with-motion.md` 를 읽는다 |
| 값을 바꿔 보거나 조작한다 (계산기, 시뮬레이션, 3D 모형, 게임) | 스크립트를 넣고 `format="html_with_scripts"` 로 게시한다. 읽는 사람이 「움직이기」를 눌러야 돈다. `references/pages-with-scripts.md` 를 읽는다 |

Design Studio에서 마친 시안은 HTML을 다시 쓰지 않고 게시한다.

1. `design_release`에 시안을 `draft`로 준다(`slow-bread/4`). 답에 발행한 판의 주소가 있다(`slow-bread@1.0.0`).
2. `design_read`에 `"of": "slow-bread@1.0.0", "file": "page.html"`을 준다. 답에 저장된 파일의 `sha256`이 있다. 12,000바이트까지의 페이지는 파일 없이 글로 온다.
3. `keeper_artifact_publish`에 `format="html"`과 함께 그 값을 `artifact`로 준다. 글로 온 페이지는 `content`로 준다.

이 페이지는 글꼴과 그림을 안에 담고 있고 파운데이션을 끈 채 나간다. 그래서 대시보드와 공유 링크에서 그린 모습 그대로 보이고, 대시보드 테마를 따라가지 않는다. 1절의 차단·금지 규칙은 이 페이지에도 해당하고, 2절부터는 이 스킬의 부품으로 쓰는 문서에 해당한다.

게시한 페이지는 `keeper_artifact_draft`의 `look`이 읽는 사람의 휴대폰(`phone`), 노트북(`laptop`), 큰 화면(`desktop`) 그림으로 돌려준다. 겹친 글, 잘린 표, 빈 장면, 큰 화면에서 지나치게 늘어난 줄과 그림이 보이면 다음 판에서 고친다.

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
| **허용** | 인라인 `<svg viewBox="...">`, `<figure data-masc-chart="column\|stacked\|bar\|line\|area\|pie\|heatmap">` | 인라인 `<svg>`는 선명한 벡터로 그려진다. `data-masc-chart` 표는 대시보드 프리뷰와 다운로드에서 자동 SVG 차트로 합성되고, 내보낸 PDF와 문서에도 차트로 들어간다. 공유 링크에서는 표로 보인다 |
| **허용** | `/api/v1/attachments/att_<sha256>` (`<img src>`) | 대시보드가 인증된 작업 공간 이미지를 인라인 `data:` URI로 사전 주입한다. 공유 링크는 주입하지 않아 그 자리가 빈다 |
| **차단** (`format="html"`) | `<script>`, 인라인 `on*` 핸들러, `<canvas>` JS 렌더링, `<form>` 제출, 대시보드 API 직접 호출 | `sandbox=""`가 스크립트 실행·폼·동일 출처(인증 쿠키) 접근을 차단한다 |
| **금지** | `<a href="#...">` 문서 내 앵커 목차·점프 링크 | `srcdoc` iframe은 프래그먼트 URL(`#...`)을 부모 대시보드 URL 기준으로 해석해 `about:srcdoc`을 벗어나 프리뷰를 비워 버린다. 섹션 전환에는 `<details>/<summary>` 아코디언이나 순수 CSS `:checked` 라디오 탭을 쓴다 |
| **금지** | 외부 CDN `<link rel="stylesheet">`/`<script>`/`@import`/웹폰트/외부 이미지 URL | 대시보드와 공유 링크의 CSP가 외부 요청을 막아 그 자리가 비어 보인다. 내려받아 연 파일에는 이 CSP가 없어 제3자 요청이 나간다 |

## 2. MASC 파운데이션 디자인 시스템 (`@layer masc-foundation`)

대시보드는 HTML 프리뷰의 `<head>` 맨 앞에 `<style data-masc-artifact-foundation="v1">`을 `@layer masc-foundation`으로 자동 주입한다.
레이어 우선순위가 낮으므로 산출물 내부의 일반 `<style>` 규칙은 `!important` 없이 파운데이션을 덮어쓸 수 있다.

### 테마와 부품 고르기

- 보고서에는 `.masc-doc` 안에 `.masc-hero`와 `.masc-section`을 둔다. 한눈에 볼 값은 `.masc-kpi`에, 조건별 비교는 표에 쓴다.
- 색을 따로 지정하지 않은 HTML과 테마를 켠 문서는 대시보드의 밝기와 프리셋을 따른다. 자체 색을 유지하려면 테마를 켜는 속성과 `.masc-*` 클래스를 빼고 고정색을 쓴다.
- 카드 질감과 버튼 색까지 쓰려면 `<html lang="ko" data-masc-foundation="on" data-masc-surfaces>`로 시작한다. 질감을 끄려면 `data-masc-surfaces` 속성 자체를 뺀다.
- 부품을 조합하거나 색을 지정하기 전에 `keeper_skill`로 이 스킬의 `references/foundation-opt-in-and-out.md`를 읽는다. 클래스별 구조, 색과 간격 변수, 공유 링크의 기본값, 펼치는 카드 예시가 있다.

### 켜고 끄기

- 자체 색을 일부 쓰면서 테마도 따라가려면 `<html lang="ko" data-masc-foundation="on">` 을 선언한다.
- `:root` 에 토큰 기본값을 레이어 없이 쓰면 대시보드 테마를 덮어쓴다. `@layer masc-fallback` 안에 넣는다.
- 주입을 끄거나 원본을 다른 곳에 붙일 문서를 만들 때는 `references/foundation-opt-in-and-out.md` 를 읽는다.

## 3. 보고서의 시각 구조 선택표

문서지, 시트, 강좌, 이야기, 소개, 발표 페이지는 이 절에서 고르지 않는다. 0절의 안내를 따른다.

### 먼저 무엇을 말할지 정한다

부품을 고르기 전에, 읽는 사람이 이 보고서에서 알아 갈 것을 문장으로 적는다. 숫자와 차트는 그 문장의 근거다.

- **개괄로 시작한다.** 제목 아래 `.masc-subtitle` 에 두세 문장으로 무엇을 보았고, 무엇이 나왔고, 그래서 무엇을 하면 되는지 적는다. 큰 숫자는 그다음이다. 숫자만으로는 많은 것인지 적은 것인지 알 수 없다.
- **절 제목은 결론으로 쓴다.** 「날짜별 커밋」이 아니라 「12월 23일부터 하루 400개를 넘는 날이 늘었다」로 쓴다. 무엇을 어떤 단위로 셌는지는 `<figcaption>` 에 적는다.
- **제목과 개괄, 차트 설명을 표와 하나씩 맞춰 본다.** 범위를 적었으면 그 기간의 값이 모두 그 안에 들어야 한다. 엿새 가운데 하루가 292개인데 「엿새 동안 하루 413–476개」라고 쓰면 틀린 결론이다. 한 시각이나 한 항목의 값을 전체의 결과처럼 적지도 않는다. 차트를 읽는 법을 적었으면 모든 항목에 대어 본다. 「득점과 실점의 간격이 클수록 잘했다」는 실점이 더 많은 팀에서 거꾸로다.
- **차트와 표마다 뜻을 한두 문장으로 적는다.** 어디를 봐야 하는지, 무엇과 견주어 크거나 작은지 말한다. 까닭은 근거가 있을 때만 적고, 모르면 모른다고 적는다.
- **같은 숫자를 두 번 싣지 않는다.** `data-masc-chart` 에는 원본 표가 접힌 채 따라온다. 비중이나 앞뒤 차이처럼 차트에 없는 열이 있을 때만 표를 따로 두고, 차트에 그린 열은 그 표에서 뺀다.
- **집계 방법과 원문은 맨 뒤에 둔다.** 길면 `<details>` 로 접는다. 결과를 달리 읽게 만드는 조건은 개괄에 적는다.

### 정보마다 다른 모양을 고른다

목록과 표는 읽는 사람이 할 일에 맞춰 고른다. 한 보고서에서 같은 모양만 되풀이하지 않는다.

| 읽는 사람이 할 일 | 모양 |
|---|---|
| 항목마다 값 하나와 한두 문장을 읽는다 (팀, 제품, 지역) | `<ul class="masc-rows">` |
| 많은 것부터 차례를 본다 | `<ol class="masc-ranks">`. 차례가 뜻이 없으면 `<ul>` |
| 앞과 뒤, 두세 가지 안을 견준다 | 견줄 항목이 행, 앞뒤나 안이 열인 짧은 `<table>` |
| 이름과 값을 확인한다 | `<dl class="masc-kv">` |
| 긴 목록에서 찾고 합계를 본다 | `.masc-sheet`. `references/documents-and-sheets.md` 를 읽는다 |
| 크기나 변화를 견준다 | `data-masc-chart` |

```html
<ul class="masc-rows">
  <li><b>서울</b> <data value="412">412건</data> <p>11월보다 38건 늘었다. 늘어난 것은 모두 주말이다.</p></li>
</ul>
<ol class="masc-ranks">
  <li><b>김하늘</b> 서울 <data value="20.4">20.4</data></li>
</ol>
```

- **상자 하나에는 한 가지만 크게 넣는다.** `.masc-card` 와 `.masc-callout` 은 테두리 없는 면이다. 따로 떼어 볼 숫자나 그림, 꼭 봐야 할 주의에 쓴다. 전부 상자에 넣으면 무엇이 중요한지 보이지 않는다.
- **항목을 카드로 늘어놓지 않는다.** 이름과 값이 있는 항목이 여럿이면 `.masc-rows` 로 쓴다. 세로로 이어져야 값을 위아래로 견줄 수 있다.
- **나머지는 글자 크기, 굵기, 여백, 가는 선으로 나눈다.** 표, 그림, 큰 숫자, 접는 글의 기본 모양에는 상자가 없다. 테두리를 두르지 않는다.

### 구조

| # | 표현 대상 | 기본 시각 구조 | 핵심 요소 |
|---|---|---|---|
| 1 | **핵심 지표·성능·비용 보고** | `.masc-hero` + `.masc-grid[data-cols="3\|4"]` | `.masc-kpi` (`.tnum` 수치 + `data-tone` 증감) + `.masc-bar` 또는 `data-masc-chart` |
| 2 | **아키텍처·데이터 흐름·상태 머신** | `.masc-diagram` + `.masc-kv` | 인라인 `<svg viewBox>` (`<defs><marker>` 화살표, 계층 박스, `--info`/`--ok`/`--brass-1` 상태 색) |
| 3 | **비교·대안 평가·전후(Before/After)** | `.masc-split` + 매트릭스 표 + `.masc-callout` | 두 열로 나란히 놓은 글, 항목별 `.masc-badge` 판정, 하단 권장 결론 박스 |
| 4 | **사건 타임라인·장애 RCA·로드맵** | `.masc-timeline` + `.masc-step` | 시각/단계별 점 색(`err`→`warn`→`ok`) + 원문 로그·증거는 `<details>` 접이식 |
| 5 | **정량 추이·분포·비율 차트** | `<figure data-masc-chart="column\|stacked\|bar\|line\|area\|pie\|heatmap">` | 대시보드 프리뷰·다운로드의 자동 SVG 합성 + 원본 데이터 `<details>` (내보낸 PDF와 문서에도 차트와 표가 함께 들어간다) |
| 6 | **감사·검증·규격 적합성 보고** | 상단 통과율 `.masc-bar` + 판정 테이블 | `PASS`/`WARN`/`FAIL` `.masc-badge`, 실패 항목만 `<details open>`으로 원인 노출 |
| 7 | **다섹션 탐색형 문서 (No-JS)** | `.masc-tabs` + `<details>/<summary>` 아코디언 | `<input type="radio" id>`·`<label for>`·`.masc-tab` 묶음을 차례로 늘어놓는다. 쓰는 법은 `references/documents-and-sheets.md` 의 시트 부분 |
| 8 | **형식 증명·이항 관계·상태 머신(FSM)** | `.masc-code-block` + `.masc-diagram` + 성질/전이 `<table>` | `<html lang="ko" data-masc-foundation="on">` 선언, `<pre><code class="language-...">`와 인라인 `<code>`, 짝지은 성질·상태 전이 `<table>`, 테마 안전 인라인 `<svg viewBox>` 또는 `<figure data-masc-chart="...">` |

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

- `data-masc-chart` 값은 보여 줄 것에 맞춰 하나를 고른다. 표 모양은 모두 같다.

  | 보여 줄 것 | 값 |
  |---|---|
  | 항목끼리 크기 비교 | `column`, 이름이 길면 `bar` |
  | 합계와 그 안의 구성 | `stacked` |
  | 시간에 따른 변화 | `line`, 계열이 하나이고 양이 중요하면 `area` |
  | 전체에서 차지하는 비율 | `pie` |
  | 행과 열이 만나는 자리마다의 크기(요일×시간대) | `heatmap` |
- 첫 열 헤더는 범주 이름(예: `항목`), 나머지 열 헤더는 계열 이름, 각 데이터 행 첫 셀은 범주명이다.
- 수치 셀은 순수 숫자(`12`, `-4.5`, `0`) 또는 결측 빈 셀만 허용한다(`12건`, `1,200`, `45%`처럼 단위·쉼표를 섞지 않는다). `line` 차트는 빈 셀에서 선을 자연스럽게 끊는다.
- `pie`와 `area`는 계열이 하나여야 한다. `pie`, `stacked`, `heatmap`은 음수를 받지 않고, `pie`는 합계가 양수여야 한다. `stacked`는 빈 셀도 받지 않는다. 부분 하나를 모르면 합계도 모르기 때문이다. 맞지 않으면 차트 없이 표만 보인다.
- 차트 표에서는 `rowspan`/`colspan` 병합이나 중첩 서식을 쓰지 않는다(일반 본문 표에서는 사용 가능).
- 같은 `<figure>` 안에 직접 만든 `<svg>`를 넣으면 자동 차트 합성은 건너뛴다.
- 루트 `<html>`에 `data-masc-foundation="off"`가 설정되어 있으면 파운데이션 CSS와 함께 `data-masc-chart` 자동 SVG 합성도 비활성화된다.
- `data-masc-chart` 자동 차트 합성은 대시보드 프리뷰와 다운로드, PDF·HWPX·HWP·DOCX·PPTX·Markdown 내보내기에서 일어난다. XLSX에는 고칠 수 있는 엑셀 차트로 들어간다. 공유 링크와 내보낸 HTML에서는 표 그대로 보인다.
- 산출물은 PDF·HWPX·HWP·DOCX·PPTX·XLSX·Markdown·HTML로 내보낼 수 있다. `<details>`와 `.masc-tabs`는 펼쳐진 채로 들어간다. 직접 만든 라디오 탭은 PDF에 고른 탭만 찍히니 `@media print`에서 모든 칸을 펼친다.
- 내보낸 문서의 차례와 슬라이드는 `<h1>`~`<h6>`에서, 엑셀 시트는 `<table>`에서 나온다. 제목과 표를 `<div>`로 흉내 내지 않는다. 머리글은 `<thead>`, 합계는 `<tfoot>`에 쓴다. 그래야 엑셀에서 머리글이 고정되고 합계가 수식이 된다.

## 5. 완성 예시

`references/examples.md` 에 그대로 게시할 수 있는 문서 두 개가 있다. 하나는 큰 숫자·구조도·차트를 담은 보고서,
하나는 형식 증명·상태 전이·성질 표를 담은 문서다. 부품을 쓰는 법을 볼 때 읽는다.
문서의 짜임새는 담을 내용에서 정한다.
`references/pages-with-motion.md` 에는 소개·발표·이야기 페이지에서 움직이는 방법과 완성된 페이지 하나가 있다.
`keeper_skill` 을 이 스킬과 같은 `identity` 에 `file` 을 더해 부르면 온다.

## 6. 안티패턴 체크리스트

- **배경 또는 글자색 한쪽만 고정 hex/rgb 지정(`background: #fff`만 지정 또는 `color: #333`만 지정)**: 반대쪽 색이 테마 기본값과 충돌해 읽히지 않는다. 항상 MASC 시맨틱 토큰(`var(--bg-*)`, `var(--fg-*)`)을 쓰거나 배경과 전경을 반드시 쌍으로 함께 지정한다.
- **SVG `<text>`에 `fill` 생략 또는 다크 표면 위 `#000`/`#111`/`#222`/`#333`/`black` 고정색, 루트 `<svg fill="none">`**: 다크모드에서 라벨이 사라진다. `<html lang="ko" data-masc-foundation="on">`을 선언하고 `<text fill="var(--fg-1)">`·`<circle fill="none">`처럼 도형과 글자의 `fill`을 분리한다.
- **`<canvas>` + `<script>` 차트 라이브러리(Chart.js/D3 CDN)**: 샌드박스에서 실행되지 않아 빈 영역만 나온다. `data-masc-chart` 또는 인라인 `<svg viewBox>`를 쓴다. 값을 바꿔 보는 차트라면 `references/pages-with-scripts.md` 를 따른다.
- **고정 폭 픽셀 레이아웃(`width: 1200px`)**: 분할 패널에서 가로 스크롤이 생긴다. `.masc-doc`와 `.masc-grid`/`.masc-split`을 쓴다.
- **열이 많거나 셀에 긴 식별자가 든 넓은 표를 그냥 두기**: 860px 칸에 맞추느라 열이 줄어 `APPROVED`가 `APPR/OVED`처럼 잘린다. `<div role="region" tabindex="0">`로 감싸면 단어를 통째로 두고 그 칸만 옆으로 스크롤한다.
- **숫자 카드와 차트만 있고 말이 없는 보고서**: 무엇이 나왔는지 읽는 사람이 스스로 알아내야 한다. 3절의 「먼저 무엇을 말할지 정한다」를 따른다.
- **장문 산문 덩어리**: 핵심 결론은 개괄이나 `.masc-callout`으로 끌어올리고, 긴 원문 로그는 `<details>`로 접어 둔다.
- **`<a href="#...">` 문서 내 앵커 목차·점프 링크**: `srcdoc` iframe에서는 프래그먼트 URL이 부모 대시보드 URL 기준으로 해석되어 `about:srcdoc`을 벗어나 프리뷰가 사라진다. 대신 `<details>/<summary>` 아코디언이나 순수 CSS `:checked` 라디오 탭을 사용한다.
- **차트 표 셀에 단위·쉼표 혼입(`1,200ms`)**: 자동 차트 파서가 숫자 열로 인식하지 못해 원시 표로만 남는다. 단위는 `<figcaption>`이나 열 헤더에 적고 셀에는 숫자만 넣는다.
