---
name: html-artifact-design
description: "Designs self-contained HTML artifacts for keeper_artifact_publish using the MASC @layer masc-foundation design system, inline SVG diagrams, and zero-JS data-masc-chart tables inside a strict sandbox=\"\" iframe. Use when publishing standalone HTML reports, architectures, comparisons, RCAs, or metric dashboards instead of plain paragraphs; use diagram-in-chat for inline chat mermaid drawings."
---

# HTML 아티팩트 시각 설계

`keeper_artifact_publish(format="html")`로 게시한 문서는 대시보드에서 `sandbox=""` iframe으로 렌더링된다.
평문을 길게 나열하기보다 표현 대상에 맞는 레이아웃·KPI 카드·인라인 `<svg>`·자동 차트 표로 구조를 드러낸다.

## 1. `sandbox=""` 실행 환경 규칙

저장된 원본 HTML 바이트는 그대로 보존된다. 파운데이션 CSS는 보여 줄 때 덧붙는다.

| 보는 곳 | 파운데이션 CSS | `data-masc-chart` 차트 | 라이트·다크 |
|---|---|---|---|
| 대시보드 프리뷰 | 붙는다 | SVG로 합성된다 | 대시보드 테마를 따른다 |
| 대시보드 「다운로드」 | 프리뷰와 같은 HTML을 받는다 | 합성된 SVG가 들어 있다 | 받을 때의 대시보드 테마 |
| 공유 링크(`/shared/artifacts/…`) | 붙는다 | 합성하지 않아 표로 보인다 | `on` 선언 문서는 읽는 사람의 OS 설정, 그 밖은 라이트 |
| 대시보드 「본문 복사」 | 붙지 않는다(원본) | — | — |

공유 링크는 `<html data-masc-foundation="on">`(또는 `"theme"`)을 선언한 문서에만 테마 색을 입힌다. 이 속성은 문서의 첫 요소인 `<html>` 태그에 둔다. 선언이 없으면 글꼴과 `.masc-*` 부품만 받는다.

| 구분 | 항목 | 이유 |
|---|---|---|
| **허용** | 인라인 `<style>`, CSS 변수·Grid/Flexbox, `:checked` 라디오 탭, `<details>/<summary>` | 스크립트 없이 반응형 레이아웃과 접이식/탭 인터랙션을 제공한다 |
| **허용** | 인라인 `<svg viewBox="...">`, `<figure data-masc-chart="column\|bar\|line\|pie">` | 인라인 `<svg>`는 선명한 벡터로 그려진다. `data-masc-chart` 표는 대시보드 프리뷰와 다운로드에서 자동 SVG 차트로 합성되고, 공유 링크에서는 표로 보인다 (Word/HWPX 편집 차트 내보내기는 Markdown 초안 전용) |
| **허용** | `/api/v1/attachments/att_<sha256>` (`<img src>`) | 대시보드가 인증된 워크스페이스 이미지를 인라인 `data:` URI로 사전 주입한다 |
| **차단** | `<script>`, 인라인 `on*` 핸들러, `<canvas>` JS 렌더링, `<form>` 제출, 대시보드 API 직접 호출 | `sandbox=""`가 스크립트 실행·폼·동일 출처(인증 쿠키) 접근을 차단한다 |
| **금지** | `<a href="#...">` 문서 내 앵커 목차·점프 링크 | `srcdoc` iframe은 프래그먼트 URL(`#...`)을 부모 대시보드 URL 기준으로 해석해 `about:srcdoc`을 벗어나 프리뷰를 비워 버린다. 섹션 전환에는 `<details>/<summary>` 아코디언이나 순수 CSS `:checked` 라디오 탭을 쓴다 |
| **금지** | 외부 CDN `<link rel="stylesheet">`/`<script>`/`@import`/웹폰트/외부 이미지 URL | `sandbox=""`는 스크립트·폼·동일 출처 접근만 막으며 별도 CSP가 없으면 `<img>`·`<link rel="stylesheet">`·외부 웹폰트 요청은 차단되지 않는다. 뷰어 브라우저가 제3자 요청을 보내지 않도록 외부 URL을 넣지 않는다 |

## 2. MASC 파운데이션 디자인 시스템 (`@layer masc-foundation`)

대시보드는 HTML 프리뷰의 `<head>` 맨 앞에 `<style data-masc-artifact-foundation="v1">`을 `@layer masc-foundation`으로 자동 주입한다.
레이어 우선순위가 낮으므로 아티팩트 내부의 일반 `<style>` 규칙은 `!important` 없이 파운데이션을 덮어쓸 수 있다.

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
| `.masc-kpi` | 핵심 지표 타일 | `.masc-kpi-label`, `.masc-kpi-value`, `.masc-kpi-delta[data-tone]` |
| `.masc-badge` | 상태·분류 필 배지 | `data-tone="ok\|warn\|err\|info\|brass\|neutral"` |
| `.masc-callout` | 결론·경고 박스. 톤은 옅은 바탕색과 테두리로 | `data-tone="ok\|warn\|err\|info\|brass"` |
| `.masc-bar` / `.masc-bar-fill` | 순수 CSS 가로 비율·진행 막대 | `style="--fill: 82%"` + `data-tone="ok\|warn\|err\|info\|brass"` |
| `.masc-timeline` / `.masc-step` | 세로 연결 점·레일 타임라인 | `data-tone="ok\|warn\|err\|info"` |
| `.masc-kv` | 2열 키-값 명세표 (`<dl>`) | `<dt>` 라벨 + `<dd>` 값 |
| `.masc-diagram` | 인라인 `<svg viewBox>` 전용 프레임 | 가로 스크롤 안전·중앙 정렬 |
| `.masc-code-block` | 제목 표시줄이 있는 코드·증명 블록 | `.masc-code-head` + `.masc-code-lang` + `<pre><code>` |
| `<div role="region">` | 넓은 표를 감싸는 가로 스크롤 칸. 안의 셀은 단어를 중간에서 자르지 않는다 | `<div role="region" tabindex="0" aria-label="…"><table>…</table></div>` |

### 원본만 쓰이는 곳 대비 & 옵트아웃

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

## 3. 표현 대상별 시각 구조 선택표 (8가지 아키타입)

| # | 표현 대상 | 기본 시각 구조 | 핵심 요소 |
|---|---|---|---|
| 1 | **핵심 지표·성능·비용 보고** | `.masc-hero` + `.masc-grid[data-cols="3\|4"]` | `.masc-kpi` (`.tnum` 수치 + `data-tone` 증감) + `.masc-bar` 또는 `data-masc-chart` |
| 2 | **아키텍처·데이터 흐름·상태 머신** | `.masc-diagram` + `.masc-kv` | 인라인 `<svg viewBox>` (`<defs><marker>` 화살표, 계층 박스, `--info`/`--ok`/`--brass-1` 상태 색) |
| 3 | **비교·대안 평가·전후(Before/After)** | `.masc-split` + 매트릭스 표 + `.masc-callout` | 2열 카드 대조, 항목별 `.masc-badge` 판정, 하단 권장 결론 박스 |
| 4 | **사건 타임라인·장애 RCA·로드맵** | `.masc-timeline` + `.masc-step` | 시각/단계별 점 색(`err`→`warn`→`ok`) + 원문 로그·증거는 `<details>` 접이식 |
| 5 | **정량 추이·분포·비율 차트** | `<figure data-masc-chart="column\|bar\|line\|pie">` | 대시보드 프리뷰·다운로드의 자동 SVG 합성 + 원본 데이터 `<details>` (Word/HWPX 내보내기는 Markdown 초안 전용) |
| 6 | **감사·검증·규격 적합성 보고** | 상단 통과율 `.masc-bar` + 판정 테이블 | `PASS`/`WARN`/`FAIL` `.masc-badge`, 실패 항목만 `<details open>`으로 원인 노출 |
| 7 | **다섹션 탐색형 문서 (No-JS)** | 순수 CSS `:checked` 라디오 탭 + `<details>/<summary>` 아코디언 | `<input type="radio">` + `:checked ~ .panel` 탭 전환 + `<details>/<summary>` 드릴다운 (`<a href="#...">` 앵커 링크는 `srcdoc` iframe이 부모 대시보드 URL로 이동해 프리뷰를 비우므로 사용 금지) |
| 8 | **형식 증명·이항 관계·상태 머신(FSM)·기술 강의** | `.masc-code-block` + `.masc-diagram` + 성질/전이 `<table>` | `<html lang="ko" data-masc-foundation="on">` 선언, `<pre><code class="language-...">`와 인라인 `<code>`, 짝지은 성질·상태 전이 `<table>`, 테마 안전 인라인 `<svg viewBox>` 또는 `<figure data-masc-chart="...">` |

### SVG 텍스트 가독성 규칙 (다크/라이트 공용)

- 문서 루트에는 `<html lang="ko" data-masc-foundation="on">`을 선언해 다크/라이트 OKLCH 토큰 브리지를 활성화한다.
- `<svg>`에 `fill`을 지정하지 않은 채 `<text>`의 `fill`도 생략하지 않는다. 모든 `<text>`/`<tspan>`에 `fill="var(--fg-1)"`(보조 라벨은 `fill="var(--fg-2)"` 또는 `fill="var(--fg-3)"`)를 명시한다.
- 루트 `<svg fill="none">`을 두어 내부 `<text>`가 투명하게 사라지게 하지 않는다. 윤곽선만 필요한 도형에는 각 `<circle>`/`<path>`/`<rect>`에 `fill="none"`을 준다.
- 다크·투명 표면 위에 `#000`/`#111`/`#222`/`#333`/`black` 같은 어두운 고정 색을 쓰지 않는다. 밝은 배경판 `<rect fill="#ffffff">` 위가 아닌 한 항상 `currentColor` 또는 `var(--fg-*)`를 사용한다.

### 아키타입 #8 최소 예시 (형식 증명 · FSM · 성질 표)

```html
<!DOCTYPE html>
<html lang="ko" data-masc-foundation="on">
<head><meta charset="utf-8"><title>이항 관계와 상태 전이</title></head>
<body>
  <main class="masc-doc">
    <section class="masc-section">
      <h2>정의와 증명 스케치</h2>
      <p>이항 관계 <code>leR</code>는 반사성·추이성을 만족하는 전이 닫힘이다.</p>
      <div class="masc-code-block">
        <div class="masc-code-head">
          <span>Rocq 예시</span>
          <span class="masc-code-lang">rocq</span>
        </div>
        <pre><code class="language-rocq">Theorem leR_refl : forall n : nat, leR n n.
Proof. intros n. constructor. Qed.</code></pre>
      </div>
    </section>
    <section class="masc-section">
      <h2>상태 전이 도해</h2>
      <div class="masc-diagram">
        <svg viewBox="0 0 420 96" role="img" aria-label="짝수와 홀수 상태 전이">
          <circle cx="110" cy="48" r="30" fill="none" stroke="var(--brass-1)" stroke-width="2"/>
          <text x="110" y="53" text-anchor="middle" fill="var(--fg-1)" font-size="13">짝수 (Even)</text>
          <circle cx="310" cy="48" r="30" fill="none" stroke="var(--info)" stroke-width="2"/>
          <text x="310" y="53" text-anchor="middle" fill="var(--fg-1)" font-size="13">홀수 (Odd)</text>
          <line x1="142" y1="42" x2="278" y2="42" stroke="var(--fg-2)" stroke-width="1.5"/>
          <text x="210" y="34" text-anchor="middle" fill="var(--fg-2)" font-size="11">succ (+1)</text>
        </svg>
      </div>
      <div role="region" tabindex="0" aria-label="성질 및 전이 요약">
        <table>
          <thead><tr><th>항목</th><th>입력 상태</th><th>전이</th><th>성질</th></tr></thead>
          <tbody>
            <tr><td><code>S_even</code></td><td><code>Even n</code></td><td><code>Odd (S n)</code></td><td>홀짝 교대</td></tr>
            <tr><td><code>leR_refl</code></td><td><code>n : nat</code></td><td><code>leR n n</code></td><td>반사성</td></tr>
          </tbody>
        </table>
      </div>
    </section>
  </main>
</body>
</html>
```

## 4. `data-masc-chart` 표 규격 (대시보드 프리뷰·다운로드)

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
- `data-masc-chart` 자동 차트 합성은 대시보드 프리뷰와 다운로드에서만 일어난다. 공유 링크에서는 표 그대로 보인다(Word/HWPX 내보내기는 Markdown 초안에만 적용된다).

## 5. 바로 응용하는 조합 예시

```html
<!DOCTYPE html>
<html lang="ko" data-masc-foundation="on">
<head>
  <meta charset="utf-8">
  <title>릴리스 검증 보고</title>
  <style>
    @layer masc-fallback {
      :root {
        --bg-0: #151922; --bg-1: #1c222e; --bg-2: #242b3a;
        --fg-1: #eef2f7; --fg-2: #c5cedb; --fg-3: #95a2b8;
        --line-1: #313a4b; --line-2: #414d63;
        --brass-1: #d4a14a; --brass-soft: rgba(212, 161, 74, 0.14); --brass-border: rgba(212, 161, 74, 0.36);
        --ok: #45b87a; --ok-soft: rgba(69, 184, 122, 0.14); --ok-border: rgba(69, 184, 122, 0.36);
        --err: #e06458;
      }
    }
  </style>
</head>
<body>
  <main class="masc-doc">
    <section class="masc-hero">
      <span class="masc-eyebrow">Release Verification</span>
      <h1>게이트웨이 p95 지연 개선 결과</h1>
      <p class="masc-subtitle">커넥션 풀 조정 후 피크 구간 지연과 오류율을 비교했다.</p>
      <div class="masc-meta">
        <span class="masc-badge" data-tone="ok">PASS</span>
        <span class="mono">rev 2 · 2026-12-08</span>
      </div>
    </section>

    <section class="masc-grid" data-cols="3">
      <article class="masc-kpi">
        <span class="masc-kpi-label">p95 응답시간</span>
        <span class="masc-kpi-value tnum">142 ms</span>
        <span class="masc-kpi-delta" data-tone="ok">-38% vs 이전</span>
      </article>
      <article class="masc-kpi">
        <span class="masc-kpi-label">오류율</span>
        <span class="masc-kpi-value tnum">0.12%</span>
        <span class="masc-kpi-delta" data-tone="ok">-0.41%p</span>
      </article>
      <article class="masc-kpi">
        <span class="masc-kpi-label">목표 달성률</span>
        <span class="masc-kpi-value tnum">94%</span>
        <div class="masc-bar"><div class="masc-bar-fill" data-tone="ok" style="--fill: 94%"></div></div>
      </article>
    </section>

    <section class="masc-section">
      <h2>요청 경로 구조</h2>
      <div class="masc-diagram">
        <svg viewBox="0 0 640 120" role="img" aria-label="클라이언트에서 워커까지 요청 흐름">
          <defs>
            <marker id="arr" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="6" markerHeight="6" orient="auto">
              <path d="M 0 1 L 10 5 L 0 9 z" fill="var(--fg-3)"/>
            </marker>
          </defs>
          <rect x="20" y="34" width="150" height="52" rx="8" fill="var(--bg-2)" stroke="var(--line-2)"/>
          <text x="95" y="65" text-anchor="middle" fill="var(--fg-1)" font-size="13">Client</text>
          <line x1="170" y1="60" x2="238" y2="60" stroke="var(--fg-3)" stroke-width="1.5" marker-end="url(#arr)"/>
          <rect x="245" y="34" width="160" height="52" rx="8" fill="var(--brass-soft)" stroke="var(--brass-border)"/>
          <text x="325" y="65" text-anchor="middle" fill="var(--fg-1)" font-size="13">Pooled Gateway</text>
          <line x1="405" y1="60" x2="473" y2="60" stroke="var(--fg-3)" stroke-width="1.5" marker-end="url(#arr)"/>
          <rect x="480" y="34" width="140" height="52" rx="8" fill="var(--ok-soft)" stroke="var(--ok-border)"/>
          <text x="550" y="65" text-anchor="middle" fill="var(--fg-1)" font-size="13">Worker Pool</text>
        </svg>
      </div>
    </section>

    <figure data-masc-chart="line">
      <figcaption>시간대별 p95 지연 (ms)</figcaption>
      <table>
        <tr><th>항목</th><th>적용 전</th><th>적용 후</th></tr>
        <tr><td>09:00</td><td>210</td><td>135</td></tr>
        <tr><td>12:00</td><td>265</td><td>150</td></tr>
        <tr><td>18:00</td><td>230</td><td>142</td></tr>
      </table>
    </figure>
  </main>
</body>
</html>
```

## 6. 안티패턴 체크리스트

- **배경 또는 글자색 한쪽만 고정 hex/rgb 지정(`background: #fff`만 지정 또는 `color: #333`만 지정)**: 반대쪽 색이 테마 기본값과 충돌해 읽히지 않는다. 항상 MASC 시맨틱 토큰(`var(--bg-*)`, `var(--fg-*)`)을 쓰거나 배경과 전경을 반드시 쌍으로 함께 지정한다.
- **SVG `<text>`에 `fill` 생략 또는 다크 표면 위 `#000`/`#111`/`#222`/`#333`/`black` 고정색, 루트 `<svg fill="none">`**: 다크모드에서 라벨이 사라진다. `<html lang="ko" data-masc-foundation="on">`을 선언하고 `<text fill="var(--fg-1)">`·`<circle fill="none">`처럼 도형과 글자의 `fill`을 분리한다.
- **`<canvas>` + `<script>` 차트 라이브러리(Chart.js/D3 CDN)**: 샌드박스에서 실행되지 않아 빈 영역만 나온다. `data-masc-chart` 또는 인라인 `<svg viewBox>`를 쓴다.
- **고정 폭 픽셀 레이아웃(`width: 1200px`)**: 분할 패널에서 가로 스크롤이 생긴다. `.masc-doc`와 `.masc-grid`/`.masc-split`을 쓴다.
- **열이 많거나 셀에 긴 식별자가 든 넓은 표를 그냥 두기**: 860px 칸에 맞추느라 열이 줄어 `APPROVED`가 `APPR/OVED`처럼 잘린다. `<div role="region" tabindex="0">`로 감싸면 단어를 통째로 두고 그 칸만 옆으로 스크롤한다.
- **장문 산문 덩어리**: 핵심 결론은 `.masc-callout`이나 `.masc-kpi`로 끌어올리고, 긴 원문 로그는 `<details>`로 접어 둔다.
- **`<a href="#...">` 문서 내 앵커 목차·점프 링크**: `srcdoc` iframe에서는 프래그먼트 URL이 부모 대시보드 URL 기준으로 해석되어 `about:srcdoc`을 벗어나 프리뷰가 사라진다. 대신 `<details>/<summary>` 아코디언이나 순수 CSS `:checked` 라디오 탭을 사용한다.
- **차트 표 셀에 단위·쉼표 혼입(`1,200ms`)**: 자동 차트 파서가 숫자 열로 인식하지 못해 원시 표로만 남는다. 단위는 `<figcaption>`이나 열 헤더에 적고 셀에는 숫자만 넣는다.
