# 예시 두 개

둘 다 그대로 `keeper_artifact_publish(format="html")` 에 넣을 수 있는 완전한 문서다.

## 지표·구조도·차트 보고

```html
<!DOCTYPE html>
<html lang="ko" data-masc-foundation="on">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width">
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
      <h1>게이트웨이 p95 지연이 세 시각 모두 35% 넘게 줄었다</h1>
      <p class="masc-subtitle">커넥션 풀을 조정하기 전과 뒤를 세 시각에 쟀다. 세 번 모두 줄었고, 가장 느리던 12시는 265ms에서 150ms가 됐다. 이 설정을 그대로 두면 된다.</p>
      <div class="masc-meta">
        <span class="masc-badge" data-tone="ok">PASS</span>
        <span class="mono">rev 2 · 2026-12-08</span>
      </div>
    </section>

    <section class="masc-grid" data-cols="3">
      <article class="masc-kpi">
        <span class="masc-kpi-label">18시 p95 응답시간</span>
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
      <h2>게이트웨이가 연결을 모아 워커에 넘긴다</h2>
      <p>요청마다 새로 열던 연결을 게이트웨이가 모아 두고 다시 쓴다. 바꾼 곳은 가운데 한 칸이다.</p>
      <div class="masc-diagram">
        <svg viewBox="0 0 640 120" style="min-width:640px" role="img" aria-label="클라이언트에서 워커까지 요청 흐름">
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

    <section class="masc-section">
      <h2>가장 느리던 12시에 가장 많이 줄었다</h2>
      <p>12시에는 115ms, 18시에는 88ms, 09시에는 75ms가 줄었다. 느리던 시각일수록 많이 줄었다. 세 시각만 쟀으니 그 사이가 어떤지는 모른다.</p>
      <figure data-masc-chart="line">
        <figcaption>시각별 p95 지연 (ms)</figcaption>
        <table>
          <tr><th>항목</th><th>적용 전</th><th>적용 후</th></tr>
          <tr><td>09:00</td><td>210</td><td>135</td></tr>
          <tr><td>12:00</td><td>265</td><td>150</td></tr>
          <tr><td>18:00</td><td>230</td><td>142</td></tr>
        </table>
      </figure>
    </section>
  </main>
</body>
</html>
```

## 형식 증명·상태 전이 문서 (형식 증명 · FSM · 성질 표)

```html
<!DOCTYPE html>
<html lang="ko" data-masc-foundation="on">
<head><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>이항 관계와 상태 전이</title></head>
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
        <svg viewBox="0 0 420 96" style="min-width:420px" role="img" aria-label="짝수와 홀수 상태 전이">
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
