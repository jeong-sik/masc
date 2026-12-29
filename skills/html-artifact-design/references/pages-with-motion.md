# 소개, 발표, 이야기 페이지

제품이나 기능을 소개하는 페이지, 발표 슬라이드, 내려가며 읽는 이야기에 쓴다. 스크립트 없이 CSS 로만 움직이므로 `sandbox=""` 프리뷰, 공유 링크, 내려받은 파일에서 똑같이 움직인다.

## 무엇으로 보여 줄까

| 보여 줄 것 | 방법 | 예시에서 볼 곳 |
|---|---|---|
| 첫 화면의 깊이 (패럴랙스) | 그림을 먼 것, 중간, 가까운 것으로 나누고 스크롤에 맞춰 다른 거리만큼 옮긴다 | `.far` `.mid` `.near` |
| 기능이 차례로 하는 일 | 그림은 `position:sticky` 로 세워 두고, 옆의 글이 지나갈 때마다 그림의 한 부분을 바꾼다 | `.steps` |
| 발표, 화면 여러 장, 사례 모음 | 옆으로 넘기는 `scroll-snap` 슬라이더. 한 장에 말 하나와 큰 숫자나 그림 하나 | `.deck` |
| 값이 변한 이야기 | 인라인 `<svg>` 선이 화면에 들어오면서 그려진다 | `.line` |
| 지금과 전의 비교, 여러 값 | 움직이지 않는 차트와 표. `SKILL.md` 4절 | |

## 지킬 것

- **움직이지 않아도 다 읽힌다.** 처음 CSS 는 모든 것이 보이는 상태로 쓴다. 움직임은 `@media screen and (prefers-reduced-motion:no-preference)` 와 `@supports (animation-timeline:view())` 안에만 둔다. 밖에 두면 인쇄와 PDF 에서 아직 나타나지 않은 부분이 빈다.
- **마지막 부분의 움직임은 `animation-range:entry 20% entry 100%` 처럼 들어오는 동안 끝낸다.** `cover` 로 끝내면 페이지 끝까지 내려도 다 그려지지 않는다.
- **글과 그림이 겹치지 않는 자리를 그림에 남긴다.** 첫 화면의 제목 뒤에는 단색 면만 둔다.
- 한국어 제목에는 `word-break:keep-all` 과 `text-wrap:balance` 를 준다. 낱말 중간에서 끊기지 않고, 끝 줄에 한 글자만 남지 않는다.
- 슬라이더에는 `tabindex="0"`, `role="region"`, `aria-label` 을 준다. 화살표 키로 넘길 수 있다. 아래의 점(`::scroll-marker`)은 Chrome 계열에서만 보인다. 점이 없어도 다음 장이 있는 줄 알도록 제목이나 글에 몇 장인지 적는다.
- 인쇄용 규칙에서 슬라이더를 세로로 편다. 펴지 않으면 PDF 에 첫 장만 찍힌다.
- 슬라이드마다 `<h2>` 를 하나, 그 장의 맨 앞에 둔다. PPTX 로 내보내면 제목마다 새 장이 시작되고, 제목보다 앞에 쓴 것은 앞 장으로 간다. 숫자를 제목 위에 보이려면 `order` 로 옮긴다.
- 자기 색을 쓰는 페이지이므로 `<html data-masc-foundation="off">` 로 쓴다. 이때 `data-masc-chart` 는 차트로 바뀌지 않으니 `<svg>` 로 그린다.

## 예시

움직이는 방법만 가져간다. 색, 그림, 글꼴, 장면의 수와 차례는 소개할 대상에서 정한다. 이 예시의 버스와 색을 다른 주제에 옮겨 쓰지 않는다.

```html
<!DOCTYPE html>
<html lang="ko" data-masc-foundation="off">
<head>
<meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>첫차 알림 소개</title>
<style>
*{box-sizing:border-box}
body{margin:0;background:#0b1026;color:#f4efe2;font:17px/1.6 "Pretendard","Apple SD Gothic Neo","Noto Sans KR",sans-serif;word-break:keep-all;overflow-wrap:anywhere}
h1,h2,p,figure{margin:0}
h1,h2{text-wrap:balance}
h1{font-size:clamp(40px,9vw,104px);line-height:1.02;letter-spacing:-.03em}
h2{font-size:clamp(28px,5vw,52px);line-height:1.1;letter-spacing:-.02em}
.scene{position:relative;height:100vh;min-height:560px;overflow:clip}
.scene>svg{position:absolute;inset:0;width:100%;height:100%}
.scene>div{position:absolute;inset:9vh 6vw auto}.scene h1{max-width:7em}
.scene p{font-size:20px;max-width:24em;margin-top:18px}
.steps{display:grid;grid-template-columns:minmax(0,1fr) minmax(0,1fr);gap:6vw;padding:0 6vw;background:#f4efe2;color:#141a33;timeline-scope:--one,--two,--three}
.steps figure{position:sticky;top:0;height:100vh;display:grid;place-items:center}
.steps figure svg{width:100%;max-height:80vh}
.steps section{min-height:100vh;display:grid;align-content:center;gap:14px}
.steps section:nth-of-type(1){view-timeline:--one}
.steps section:nth-of-type(2){view-timeline:--two}
.steps section:nth-of-type(3){view-timeline:--three}
.deck{display:grid;grid-auto-flow:column;grid-auto-columns:100%;overflow-x:auto;scroll-snap-type:x mandatory;height:100vh;background:#c9341d;color:#fff8ec;scroll-marker-group:after}
.deck section{scroll-snap-align:center;display:grid;align-content:center;gap:24px;padding:0 8vw}
.deck section b{order:-1;font-size:clamp(80px,20vw,240px);line-height:.9;font-variant-numeric:tabular-nums}
.deck section::scroll-marker{content:"";width:12px;height:12px;border-radius:50%;background:#fff8ec55}
.deck section::scroll-marker:target-current{background:#fff8ec}
.deck::scroll-marker-group{display:flex;gap:12px;justify-content:center;padding:14px;background:#c9341d}
.chart{padding:14vh 6vw;background:#0b1026}
.chart svg{width:100%;margin-top:32px}
.chart text{fill:#f4efe2;font-size:15px}
@media (max-width:640px){.steps{grid-template-columns:minmax(0,1fr);gap:0}.steps figure{height:50vh;background:#f4efe2;z-index:1}.steps section{min-height:70vh}.steps figure svg{max-height:46vh}.chart text{font-size:40px}}
@media screen and (prefers-reduced-motion:no-preference){@supports (animation-timeline:view()){
  .far,.mid,.near{animation:rise linear both;animation-timeline:scroll();animation-range:0 100vh}
  .far{--by:22vh}.mid{--by:10vh}.near{--by:-8vh}
  .s2,.s3{animation:show linear both;animation-range:entry 40% cover 45%}
  .s2{animation-timeline:--two}.s3{animation-timeline:--three}
  .line{stroke-dasharray:1;animation:draw linear both;animation-timeline:view();animation-range:entry 20% entry 100%}
}}
@keyframes rise{to{transform:translateY(var(--by))}}
@keyframes show{from{opacity:0;transform:translateY(24px)}}
@keyframes draw{from{stroke-dashoffset:1}to{stroke-dashoffset:0}}
@media print{.scene,.steps figure,.steps section,.deck{height:auto;min-height:0}.scene{height:60vh}.steps figure{position:static}.deck{display:block;overflow:visible}.deck section{padding:8vh 8vw;break-inside:avoid}}
</style>
</head>
<body>
<header class="scene">
<svg viewBox="0 0 1200 800" preserveAspectRatio="xMidYMax slice" aria-hidden="true">
<g class="far"><circle cx="930" cy="230" r="92" fill="#f7d36b"/><path d="M0 560 220 380 420 520 640 330 860 540 1200 360V900H0Z" fill="#1c2756"/></g>
<g class="mid" fill="#2b3a7c"><path d="M60 480h120v420H60zM210 420h90v480h-90zM330 520h150v380H330zM760 440h110v460H760zM900 500h160v400H900z"/><g fill="#f7d36b"><path d="M84 510h20v24H84zM132 560h20v24h-20zM234 460h18v24h-18zM784 480h22v24h-22zM940 540h24v24h-24zM1000 600h24v24h-24z"/></g></g>
<g class="near"><path d="M0 720h1200v180H0z" fill="#070a1a"/><rect x="560" y="566" width="420" height="160" rx="26" fill="#e8452c"/><path d="M592 594h84v58h-84zM692 594h84v58h-84zM792 594h84v58h-84z" fill="#fff3cf"/><circle cx="650" cy="728" r="30" fill="#f4efe2"/><circle cx="890" cy="728" r="30" fill="#f4efe2"/></g>
</svg>
<div><h1>첫차가 오기 3분 전</h1><p>알람을 맞추지 않아도 정류장에 나갈 시간을 알려 줍니다.</p></div>
</header>
<main>
<div class="steps">
<figure><svg viewBox="0 0 400 520" role="img" aria-label="휴대폰 화면이 단계마다 바뀐다"><rect x="70" y="10" width="260" height="500" rx="36" fill="#141a33"/><rect x="86" y="60" width="228" height="120" rx="18" fill="#f7d36b"/><text x="106" y="130" font-size="34" font-weight="700" fill="#141a33">5:12 첫차</text>
<g class="s2"><rect x="86" y="196" width="228" height="120" rx="18" fill="#4fc1c6"/><text x="106" y="266" font-size="34" font-weight="700" fill="#141a33">걸어서 6분</text></g>
<g class="s3"><rect x="86" y="332" width="228" height="120" rx="18" fill="#e8452c"/><text x="106" y="402" font-size="34" font-weight="700" fill="#fff8ec">지금 나가요</text></g></svg></figure>
<div><section><h2>첫차 시각을 압니다</h2><p>노선을 고르면 요일마다 다른 첫차를 찾아 둡니다.</p></section>
<section><h2>걷는 시간을 뺍니다</h2><p>집에서 정류장까지 걸린 시간을 기억합니다.</p></section>
<section><h2>나갈 때만 울립니다</h2><p>버스가 늦으면 알림도 늦춥니다.</p></section></div>
</div>
<div class="deck" tabindex="0" role="region" aria-label="사용 결과 세 장">
<section><h2>한 달에 덜 기다린 시간</h2><b>41분</b><p>1 / 3</p></section>
<section><h2>첫차를 놓친 날</h2><b>3%</b><p>2 / 3</p></section>
<section><h2>하루에 울리는 횟수</h2><b>1번</b><p>3 / 3</p></section>
</div>
<section class="chart"><h2>기다린 시간이 줄었습니다</h2>
<svg viewBox="0 0 1000 360" role="img" aria-label="1주 14분에서 6주 4분으로 줄었다"><path class="line" pathLength="1" d="M40 60 220 110 400 150 580 210 760 260 940 290" fill="none" stroke="#f7d36b" stroke-width="8" stroke-linecap="round" stroke-linejoin="round"/><text x="40" y="40">1주 14분</text><text x="860" y="335">6주 4분</text></svg></section>
</main>
</body></html>
```
