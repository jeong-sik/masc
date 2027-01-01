# 파운데이션을 켜고 끄기, 원본만 쓰이는 곳 대비

## 보는 곳마다 다른 점

| 보는 곳 | 파운데이션 CSS | `data-masc-chart` 차트 | 라이트·다크 |
|---|---|---|---|
| 대시보드 프리뷰 | 붙는다 | SVG로 합성된다 | 대시보드 테마를 따른다 |
| 대시보드 「다운로드」 | 프리뷰와 같은 HTML을 받는다 | 합성된 SVG가 들어 있다 | 받을 때의 대시보드 테마 |
| 공유 링크(`/shared/artifacts/…`) | 붙는다 | 페이지를 열 때 SVG로 합성된다. 읽는 사람의 브라우저가 스크립트를 꺼 두었으면 표로 보인다 | `on` 또는 `theme` 문서는 읽는 사람의 OS 설정, 그 밖은 라이트 |
| 대시보드 「본문 복사」 | 붙지 않는다(원본) | — | — |

공유 링크는 `<html data-masc-foundation="on">`(또는 `"theme"`)을 선언한 문서에만 테마 색을 입힌다. 이 속성은 문서의 첫 요소인 `<html>` 태그에 둔다. 선언이 없으면 글꼴과 `.masc-*` 부품만 받는다.

## 켜고 끄기와 우선순위

대시보드와 공유 링크가 주입하는 스타일시트는 맨 앞에서 `@layer masc-fallback, masc-foundation;` 순서를 선언한다.
우선순위는 **`@layer masc-fallback` < `@layer masc-foundation` < 레이어 없는 일반 `<style>`** 순서로 높아진다.

- **원본 HTML fallback**: 「본문 복사」로 원본을 다른 곳에 붙일 때를 위해 `:root` 기본값을 넣으려면 반드시 `@layer masc-fallback` 안에 넣는다. 레이어 없이 `:root { --bg-0: ... }`를 쓰면 CSS Cascade Layers 규칙상 대시보드의 라이트·세피아·프리셋 테마를 덮어써 버린다.
- **명시적 옵트인·옵트아웃**: 자체 색을 일부 쓰면서도 실시간 MASC 다크/라이트·프리셋 추적을 명시적으로 켜려면 `<html lang="ko" data-masc-foundation="on">`을 선언하고, 파운데이션 일부만 바꾸려면 일반(unlayered) `<style>` 규칙을 쓴다(옵트인 없이 자체 색상만 지정한 문서는 색상 보존 모드로 렌더링되어 라이트 차트 카드 fallback 토큰만 받는다). 파운데이션 주입 자체를 끄려면 루트에 `<html lang="ko" data-masc-foundation="off">`를 선언한다(원본 HTML을 수정 없이 그대로 반환하므로 파운데이션 CSS 주입과 `data-masc-chart` 자동 SVG 합성이 **모두** 비활성화된다).

```html
<style>
  @layer masc-fallback {
    :root {
      --bg-0: #151922; --bg-1: #1c222e; --bg-2: #242b3a;
      --fg-1: #eef2f7; --fg-2: #c5cedb; --fg-3: #95a2b8;
      --line-1: #313a4b; --brass-1: #d4a14a; --ok: #45b87a; --err: #e06458;
    }
  }
</style>
```

## 자동 브리지 토큰 (미스타일 HTML · MASC 옵트인 문서에서 다크/라이트·프리셋 실시간 추적)

대시보드 OKLCH 다크/라이트·프리셋 테마의 실시간 자동 추적은 **별도 색상 지정이 없는 HTML**과 **MASC 옵트인 HTML**(`<html data-masc-foundation="on">`, `.masc-*` 프리미티브 클래스, `@layer masc-fallback`, 또는 작성자가 직접 선언하지 않은 정확한 MASC 색·표면 토큰 `var(--bg-1)` 등)에 적용된다. 옵트인 없이 자체 색상 CSS나 고정색 인라인 SVG를 쓴 HTML은 **색상 보존 모드(color-preserving mode)**로 유지되어 작성자 색을 건드리지 않으며, 자동 합성 차트 카드에는 대비가 짝지어진 라이트 기본 토큰만 제공한다.

- **배경·표면**: `--bg-0` (페이지), `--bg-1` (문서지·`.masc-sheet`·고른 탭), `--bg-2` (보조 표면/헤더), `--bg-3` (상승), `--bg-4` (강조)
- **카드와 안내 상자의 면**: `.masc-card`와 톤 없는 `.masc-callout`은 `--bg-1`에 `--fg-1`을 조금 섞은 `--masc-card`를 쓴다. 그래서 `:root`에 `--bg-1`을 적으면 카드도 그 색을 따른다. `--bg-0`과 `--fg-1`만 어두운 페이지용으로 바꾸면 카드는 밝은 채로 남아 글자가 묻힌다. 바탕을 바꿀 때는 `--bg-1`도 함께 적는다. 카드만 바꾸려면 `:root`에 `--masc-card`를 적거나, 레이어 없는 `<style>`에 `.masc-card, .masc-callout { --bg-1: #fff4e0; }`처럼 클래스에 적는다. 그 위의 차트도 같은 색을 따른다. 어두운 색으로 바꾸면 글자 색도 함께 정한다
- **전경·경계**: `--fg-1` (본문·제목), `--fg-2` (덜 중요한 글), `--fg-3` (보조/라벨), `--fg-4` (비활성. 어두운 화면의 카드 위에서는 흐려서 읽을 글에 쓰지 않는다), `--line-1`..`--line-3`
- **내 색을 쓴 상자**: 상자에 `background`와 `color`를 함께 적으면 그 안의 제목, 굵은 글자, 작은 글자, 표 머리글도 상자의 글자색을 따른다. `<code>`와 `.masc-card`는 제 바탕과 글자색을 지킨다. 링크는 포인터를 올렸을 때만 상자의 글자색이 되므로, 어두운 상자에서 링크를 쓰면 링크 색도 적는다
- **의미 색**: `--brass-1` (핵심 액센트), `--ok` / `--ok-fg`, `--warn` / `--warn-fg`, `--err` / `--err-fg`, `--info` / `--info-fg`, `--stalled` / `--stalled-fg` (각 `*-soft`, `*-border` 포함)
- **다계열 팔레트**: `--k-1`..`--k-12`
- **타이포·간격**: `--font-sans` (Pretendard/한글 시스템 산세리프), `--font-mono` (JetBrains Mono/고정폭), `.tnum` (고정폭 숫자 `tabular-nums slashed-zero`), `--sp-0`..`--sp-6`, `--radius-xs`..`--radius-pill`

## 시맨틱 프리미티브 클래스

| 클래스 | 용도 | 주요 속성/조합 |
|---|---|---|
| `.masc-doc` | 문서 중앙 컨테이너 (`max-width: 860px`, 바로 붙은 `.masc-section` 사이에 구분선) | `<main class="masc-doc">` |
| `.masc-hero` | 문서 머리. 상자 없이 제목·부제 아래에 가는 선 | `.masc-eyebrow`, `<h1>`, `.masc-subtitle`, `.masc-meta` |
| `.masc-section` | 섹션 블록 (수직 간격 일관화) | `<h2>` + 본문/카드/표 |
| `.masc-grid` | 반응형 카드 그리드 | `data-cols="2\|3\|4"` (좁은 화면 자동 축소) |
| `.masc-split` | 2열 비교 레이아웃 (720px 이하 1열) | 전후 비교·대안 대조 |
| `.masc-card` | 테두리 없이 바탕색만 있는 면 | 따로 떼어 볼 글, 누르는 곳. 항목을 늘어놓을 때는 `.masc-rows` |
| `.masc-action` | `data-masc-surfaces`를 켠 문서의 버튼 색과 키보드 포커스 표시 | `<summary class="masc-action">` |
| `.masc-kpi` | 위에 선을 둔 큰 숫자 | `.masc-kpi-label`, `.masc-kpi-value`, `.masc-kpi-delta[data-tone]` |
| `.masc-badge` | 상태·분류 필 배지 | `data-tone="ok\|warn\|err\|info\|brass\|neutral"` |
| `.masc-callout` | 결론·경고 박스. 톤은 옅은 바탕색으로 | `data-tone="ok\|warn\|err\|info\|brass"` |
| `.masc-bar` / `.masc-bar-fill` | 순수 CSS 가로 비율·진행 막대 | `style="--fill: 82%"` + `data-tone="ok\|warn\|err\|info\|brass"` |
| `.masc-timeline` / `.masc-step` | 세로 연결 점·레일 타임라인 | `data-tone="ok\|warn\|err\|info"` |
| `.masc-rows` | 항목마다 큰 값과 설명이 있는 목록 (`<ul>`) | `<li>` 안에 이름(첫 요소), `<data value>` 값, 설명이나 그림 |
| `.masc-ranks` | 점선이 값까지 이어지는 순위 목록 (`<ol>`) | `<li>` 안에 `<b>` 이름, 덧붙일 말, `<data value>` 값. `<ul>` 이면 번호가 없다 |
| `.masc-kv` | 2열 키-값 명세표 (`<dl>`) | `<dt>` 라벨 + `<dd>` 값 |
| `.masc-diagram` | 인라인 `<svg viewBox>` 가 놓이는 자리. 상자는 없다. 화면보다 넓은 그림은 그 안에서 옆으로 넘긴다 | 글자가 든 `<svg>` 에 `viewBox` 폭과 같은 `min-width`. 없으면 휴대폰에서 글자가 그림과 함께 줄어든다. `viewBox` 폭을 360 안팎으로 그린 그림은 휴대폰에도 들어가니 `min-width` 를 주지 않는다 |
| `.masc-code-block` | 제목 표시줄이 있는 코드·증명 블록 | `.masc-code-head` + `.masc-code-lang` + `<pre><code>` |
| `.masc-paper` | 문서지. 인쇄하거나 서명하는 글 | `.masc-paper-head`, `.masc-sign`, `.masc-notes`. `documents-and-sheets.md` |
| `.masc-sheet` | 머리글과 합계가 남는 표 | `.masc-num`, `.masc-fill`, `<td data-tone>`. `documents-and-sheets.md` |
| `.masc-tabs` | 스크립트 없는 탭 | `<input type="radio">` + `<label for>` + `.masc-tab`, `data-side="bottom"` |
| `.masc-story` | 한 화면에 한 가지씩 보여 주는 이야기 | `.masc-tiles`, `.masc-tile`, `.masc-big`, `.masc-lead`, `.masc-run`, `.masc-versus`. `stories.md` |
| `.masc-course` | 강좌 | `.masc-path`, `.masc-aims`, `.masc-term`, `.masc-steps`, `.masc-side`, `.masc-quiz`. `lessons.md` |
| `<div role="region">` | 넓은 표를 감싸는 가로 스크롤 칸. 안의 셀은 단어를 중간에서 자르지 않는다 | `<div role="region" tabindex="0" aria-label="…"><table>…</table></div>` |

## 카드 질감과 버튼 색을 함께 쓰기

첫 `<html>` 태그에 `data-masc-foundation="on"`과 `data-masc-surfaces`를 함께 쓴다.
`"theme"`은 `"on"`과 같다. 어느 쪽이든 `data-masc-surfaces`는 값 없이 붙인다.
기존 모양을 유지하려면 이 속성을 뺀다. `data-masc-surfaces="false"`도 켜진 상태다.

```html
<!doctype html>
<html lang="ko" data-masc-foundation="on" data-masc-surfaces>
  <head><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>측정 기록</title></head>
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
