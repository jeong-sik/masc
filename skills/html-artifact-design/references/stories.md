# 한 화면에 한 가지씩 보여 주는 이야기

읽는 사람이 몇 가지를 기억하고 남에게 말하게 할 때 쓴다. 결산, 성과 소개, 발표 대신 돌려 볼 페이지가 그렇다. 숫자를 찾고 견주는 정기 보고에는 쓰지 않는다. 화면마다 담는 것이 적어서 찾는 데 오래 걸린다. 그때는 `SKILL.md` 3절의 보고서로 쓴다.

## 쓰기 전에

1. 기억에 남길 것을 세 개에서 여섯 개 고른다. 하나가 한 화면이다. 고르지 못한 숫자는 뺀다.
2. 하나마다 짧은 문장으로 적는다. 그 문장이 `<h2>` 다. 「팀별 성적」이 아니라 「세 경기 안에 여섯 팀.」으로 쓴다.
3. 문장마다 맞는 모양을 아래에서 고른다. 옆 화면과 같은 모양을 되풀이하지 않는다.
4. 문장의 숫자를 원본과 하나씩 맞춰 본다. 원본에 없는 평균이나 비율은 스크립트로 계산하고, 계산했거나 반올림했다는 것을 `<footer>` 에 적는다.

| 말할 것 | 모양 |
|---|---|
| 가장 중요한 변화 하나 | 첫 화면. `<header>` 에 `<h1>`, `.masc-lead`, 폭을 다 쓰는 그림 하나 |
| 서로 다른 사실 서너 개 | `.masc-tiles` 안에 `.masc-tile`. 크기와 색을 다르게 한다 |
| 숫자 하나 | `.masc-big`. 단위는 `<small>`. 쉼표와 단위까지 세어 네 글자를 넘기면 넓은 면에 넣는다 |
| 여러 대상을 한 문장씩 | `.masc-rows` 안에 `.masc-lead` 와 `<data>`. 보고서와 달리 이름과 설명이 한 문장이다 |
| 차례로 일어난 일(이김과 짐, 성공과 실패) | `.masc-run`. 이룬 것은 `<b>`, 아닌 것은 `<span>` 에 짧은 말로 적는다. 화면에는 채운 점과 빈 점만 보이고, 말은 내보낸 문서에 나온다 |
| 둘이나 셋을 견준다 | `<table class="masc-versus">`. 말하려는 쪽을 첫 값 열에 둔다. 그 열만 진하게 나온다. 칸에는 값 하나만 넣는다. 날짜 여러 개나 설명이 붙으면 `.masc-rows` 로 쓴다 |
| 순위와 크기 | `<ol class="masc-ranks" data-look="bars">`. `--fill` 은 1위를 100%로 한 비율 |

## 순서는 이야기가 정한다

아래 예시의 순서를 그대로 쓰지 않는다. 무엇을 말하는 글인지 먼저 정하고, 그에 맞는 순서와 첫 그림을 고른다. 화면 수를 채우려고 모양을 더하지 않는다. 깊이나 먼 길을 느끼게 하는 이야기면 `references/pages-with-motion.md` 의 「거리와 크기를 느끼게 할 때」도 읽는다.

| 이야기 | 화면 순서 | 첫 그림 |
|---|---|---|
| 달라졌다 | 달라진 모습 → 무엇이 바꿨나 → 지금 | 선, 또는 앞뒤 두 숫자 |
| 누가 앞섰나 | 서로의 거리 → 무엇이 갈랐나 → 저마다 한 문장 | 거리 줄 |
| 어디에 썼나 | 전체를 나눈 모습 → 가장 큰 몫 → 뜻밖의 몫 | 나눈 띠 |
| 몇이나 겪었나 | 백 개 가운데 몇 개 → 누구인가 → 무엇을 하면 되나 | 점 백 개 |
| 이런 것이다(하나를 소개) | 한마디 → 쓰는 모습 → 숫자 하나 → 시작하는 법 | 그 물건이나 화면을 그린 `<svg>` |

`.masc-tiles` 는 이어지지 않는 사실을 나란히 놓을 때만 쓴다. 사실이 하나면 그 화면 전체를 준다.

### 첫 그림

`<header>` 의 `.masc-lead` 다음에 둔다. 고르고 맞추는 법은 `references/first-screen.md` 에 있다. 그림마다 필요한 스타일을 `<style>` 에 함께 옮긴다. 숫자는 지어낸 예시다.

**앞뒤 두 숫자.** 그림 없이 숫자의 크기로 말한다.

```html
<style>.pair{display:flex;flex-wrap:wrap;align-items:baseline;gap:0 .3em;margin:clamp(24px,4vw,48px) 0 0;font-size:clamp(5.5rem,21vw,17rem);font-weight:700;line-height:1;letter-spacing:-.06em}.pair span{color:var(--fg-3);font-size:.42em}.pair b{color:var(--accent);font-weight:700}</style>
<p class="pair"><span>41</span> <b>187</b></p>
```

**거리 줄.** `left` 는 전체 거리에서 차지하는 비율이다. 자리가 같은 것은 이름을 `<br>` 로 쌓는다. 휴대폰에서 줄은 300픽셀쯤이고 이름은 한 글자에 19픽셀쯤이다. 옆 이름과 닿을 것 같으면 짧은 이름을 쓴다.

```html
<style>.gap{position:relative;height:150px;margin:clamp(36px,6vw,72px) 28px 0;padding:0;list-style:none}.gap::before{content:"";position:absolute;inset:88px 0 auto;border-top:2px solid var(--line-1)}.gap li{position:absolute;top:0;width:0;height:100%;margin:0;display:flex;flex-direction:column;align-items:center}.gap b{position:absolute;bottom:80px;white-space:nowrap;font-size:19px;line-height:1.25;text-align:center}.gap i{position:absolute;top:78px;width:22px;height:22px;border-radius:50%;background:var(--fg-1)}.gap .lead i{background:var(--accent)}.gap span{position:absolute;top:114px;white-space:nowrap;color:var(--fg-3)}</style>
<ol class="gap"><li class="lead" style="left:100%"><b>한빛</b><i></i> <span>1위</span></li><li style="left:62%"><b>가람</b><i></i> <span>3점</span></li><li style="left:0"><b>노을</b><i></i> <span>8점</span></li></ol>
```

**나눈 띠.** `--n` 은 백분율이다. 휴대폰에서는 위아래로 쌓인다. 5%보다 작은 몫은 하나로 묶는다.

```html
<style>.parts{display:flex;gap:4px;height:clamp(150px,22vw,240px);margin:clamp(36px,6vw,72px) 0 0;padding:0;list-style:none}.parts li{flex:var(--n) 1 0;min-width:0;margin:0;padding:14px 12px;background:color-mix(in oklab,var(--fg-1) 9%,var(--bg-0))}.parts b{display:block;color:inherit}.parts .lead{background:var(--accent);color:var(--bg-0)}@media(max-width:680px){.parts{flex-direction:column;height:auto}.parts li{flex:none;min-height:calc(var(--n)*5px);padding:6px 12px}.parts b{display:inline}}</style>
<ul class="parts"><li class="lead" style="--n:46"><b>46%</b> 책</li><li style="--n:31"><b>31%</b> 사람</li><li style="--n:15"><b>15%</b> 전기</li><li style="--n:8"><b>8%</b> 그 밖</li></ul>
```

**점 백 개.** 한 줄에 스무 개다. 점은 길이가 없는 선의 둥근 끝이다. 채울 점과 남은 점을 다른 `<path>` 로 긋는다. 아래는 63개다.

```html
<style>.hundred{width:100%;height:auto;margin-top:clamp(36px,6vw,72px);fill:none;stroke:var(--line-1);stroke-width:.7;stroke-linecap:round;stroke-dasharray:0 1}.hundred .on{stroke:var(--accent)}</style>
<svg class="hundred" viewBox="0 0 20 5" role="img" aria-label="백 명 가운데 예순세 명"><path class="on" d="M.5 .5h19.1M.5 1.5h19.1M.5 2.5h19.1M.5 3.5h2.1"/><path d="M3.5 3.5h16.1M.5 4.5h19.1"/></svg>
```

## 지킬 것

- **면 하나에 한 가지만 넣는다.** `.masc-tile` 에는 숫자나 그림 하나와 문장 하나를 넣는다. 면에 테두리를 두르지 않는다. 바탕색이 면을 나눈다.
- **면의 크기를 다르게 한다.** 사실이 둘이면 더 중요한 쪽을 넓게 한다. 무게가 같은 셋이면 보통 크기 셋으로 둔다. `data-size="wide"` 는 두 배 폭, `full` 은 한 줄 전체다. 한 줄은 넓은 것 하나와 보통 하나, 또는 보통 셋으로 채운다. 좁은 화면에서는 모두 한 줄씩 쌓인다.
- **색은 주제에서 하나만 고른다.** 그 주제를 다루는 사람이 실제로 보는 물건의 색이다. 무엇의 색인지 말하지 못하면 다시 고른다. `<main>` 의 `--accent` 에 밝은 화면과 어두운 화면의 값을 함께 쓴다. 밝은 쪽은 흰 글자가, 어두운 쪽은 검은 글자가 읽히게 고른다. 색을 채운 면의 글자색은 스타일이 정한다. 색을 채운 면(`data-tone="accent"`)은 한 페이지에 하나만 둔다.
- **글은 「굵은 말. 회색 설명」 한 문장으로 쓴다.** `.masc-lead` 에서 `<b>` 가 무엇인지 말하고, 나머지가 알아야 할 것을 말한다. 두 줄을 넘기지 않는다.
- **배경은 말이 바뀌는 데서만 바꾼다.** 앞 화면과 이어지는 말이면 같은 배경을 쓴다. `data-tone="soft"` 는 곁가지나 근거로 물러설 때, `dark` 는 이야기가 꺾이거나 하나만 남길 때 쓴다. 바꿀 까닭이 없으면 끝까지 한 배경이어도 된다. 색을 채운 면과 어두운 면도 꼭 있어야 하는 것이 아니다.
- **제목의 모양은 말에 맞춘다.** 회색 앞줄과 진한 뒷줄(`.masc-quiet`)은 앞말이 뒤집힐 때만 쓴다. 뒤집히지 않으면 한 문장, 숫자 하나, 물음 가운데 답이 가장 빨리 읽히는 것으로 쓴다.
- **제목은 두 줄까지 쓴다.** 노트북에서 한 줄에 열 자쯤 들어간다. 세 줄이 되면 첫 그림이 화면 밖으로 밀린다. 선이나 띠로 그린 첫 그림의 높이는 `clamp(200px, 38vh, 360px)` 처럼 화면 높이에 맞춘다. 물건을 그렸으면 그 물건의 비율을 지킨다.
- **그림에는 이름과 값을 바로 적는다.** 범례를 따로 두지 않는다. 이름은 선이 지나지 않는 쪽에 둔다. 봉우리의 이름은 위에, 골짜기의 이름은 아래에 둔다. 휴대폰에서는 같은 선이 더 가팔라지니 390 폭에서 이름과 겹치는지 다시 본다. 가운데 있는 점의 이름은 점과 같은 `left` 에 두고 `transform:translateX(-50%)` 로 맞춘다. 오른쪽 끝에 가까운 이름은 `right` 로 잡아야 휴대폰에서 넘치지 않는다. `.masc-run` 을 쓰면 무엇이 채운 점인지 문장으로 알린다.
- **그림이 말하는 것은 `role="img" aria-label="…"` 에 적는다.** 이름을 HTML 로 얹었으면 `<svg>` 가 아니라 둘을 함께 감싼 상자에 적는다. 그래야 워드와 한글에서 이름까지 그림 하나로 나온다. `aria-hidden` 으로 숨긴 그림은 빠진다.
- **출처, 기간, 셈법, 숫자로 알 수 없는 것은 `<footer>` 에 적는다.** 읽는 사람이 화면의 문장을 잘못 받아들일 만한 한계는 그 화면의 `.masc-lead` 에 적는다. 나머지 값을 담은 표는 `<footer>` 안, 출처 다음에 `<details>` 로 둔다.
- **움직임은 첫 그림 하나에만 쓴다.** `@media screen and (prefers-reduced-motion:no-preference)` 안에 둔다. 선은 아래처럼 `clip-path` 로 왼쪽부터 드러낸다. `vector-effect:non-scaling-stroke` 를 쓴 선을 `stroke-dasharray` 로 그리면 중간이 끊긴다.
- 게시한 뒤 `keeper_artifact_draft` 의 `look` 으로 휴대폰과 노트북 그림을 본다.

## 다른 주제에도 그대로 쓸 페이지인가

다 쓴 뒤 주제가 전혀 다른 부탁을 하나 떠올린다. 제목 모양, 첫 그림, 배경의 차례, 색 가운데 그 페이지에도 똑같이 썼을 것을 찾는다. 그것은 고른 것이 아니라 버릇이다. 하나씩 이 주제에서 까닭을 댄다. 까닭이 없으면 바꾼다.

- **첫 그림**은 주제가 가진 생김새에서 먼저 찾는다. 값이 놓일 자리가 이미 있는 물건이 있다. 시계판, 자, 층마다 불이 켜진 건물, 노선도가 그렇다. 그 위에서 답이 더 빨리 보이면 그것으로 그린다. 선이나 막대가 더 빨리 보이면 그대로 둔다.
- **다르게 보이려고 답을 흐리지 않는다.** 글자 크기, 대비, 부품 쓰는 법은 바꾸지 않는다. 장식을 더해서 달라진 것은 달라진 것이 아니다.

게시한 뒤 답에 무엇을 바꿨고 왜 바꿨는지 한 문장으로 알린다.

## 고를 수 있는 값

| 어디에 | 값 |
|---|---|
| `<html data-masc-foundation>` | `on`. 이 종류의 모양이 여기서 온다 |
| `<section data-tone>` | `soft`, `dark`. `dark` 안에서는 `var(--accent)` 와 글자색이 어두운 바탕에 맞게 바뀐다 |
| `.masc-tile` 의 `data-size` | `wide`, `full`. 없으면 보통 |
| `.masc-tile` 의 `data-tone` | `accent`, `dark`. 없으면 옅은 면 |
| `.masc-ranks` 의 `data-look` | `bars`. 없으면 이름과 값을 점선으로 잇는다 |
| `.masc-quiet` | 제목에서 뒤집힐 앞말을 회색으로 |

## 예시

지어낸 도서관의 숫자다. 「달라졌다」 이야기를 쓴 것이다. 부품을 쓰는 법만 가져가고 순서, 그림, 색은 대상에서 정한다.

```html
<!DOCTYPE html>
<html lang="ko" data-masc-foundation="on">
<head>
<meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>샘터도서관의 2026년</title>
<style>
.year{position:relative;height:clamp(200px,38vh,360px);margin-top:clamp(32px,6vh,72px)}
.year svg{width:100%;height:100%;overflow:visible}
.year polyline{fill:none;stroke:var(--accent);stroke-width:7;stroke-linejoin:round;stroke-linecap:round;vector-effect:non-scaling-stroke}
.year b{position:absolute;white-space:nowrap}
@media screen and (prefers-reduced-motion:no-preference){.year svg{animation:show 1.6s ease-out both}}
@keyframes show{from{clip-path:inset(-20px 100% -20px -20px)}to{clip-path:inset(-20px)}}
</style>
</head>
<body>
<main class="masc-story" style="--accent:light-dark(#0b6b57,#4fd1b0)">
<header>
<h1><span class="masc-quiet">문 닫을 뻔한 도서관.</span><br>다시 북적인다.</h1>
<p class="masc-lead"><b>하루 41명에서 187명으로.</b> 밤 열 시까지 문을 연 4월부터 달라졌다.</p>
<div class="year" role="img" aria-label="하루 평균 방문자. 1월 41명에서 3월 38명으로 줄었다가 12월 187명까지 늘었다.">
<svg viewBox="0 0 100 100" preserveAspectRatio="none"><polyline points="0,88 9,90 18,90 27,70 36,60 45,52 55,48 64,44 73,33 82,24 91,16 100,9"/></svg>
<b style="left:0;top:94%">1월 41명</b><b style="right:0;top:-8%">12월 187명</b></div>
</header>
<section data-tone="soft">
<h2>밤에 열었더니 생긴 일.</h2>
<div class="masc-tiles">
<article class="masc-tile" data-tone="accent"><div class="masc-big">63<small>%</small></div><p class="masc-lead"><b>저녁 손님.</b> 방문자 열 명 가운데 여섯 명이 여섯 시 뒤에 온다.</p></article>
<article class="masc-tile" data-size="wide"><p class="masc-lead"><b>가장 붐비는 날은 목요일.</b> 쉬는 날인 토요일보다 많다.</p>
<figure data-masc-chart="column"><figcaption>12월 요일별 하루 평균 방문자(명)</figcaption><table><tr><th>요일</th><th>방문자</th></tr><tr><td>월</td><td>141</td></tr><tr><td>화</td><td>165</td></tr><tr><td>수</td><td>178</td></tr><tr><td>목</td><td>236</td></tr><tr><td>금</td><td>186</td></tr><tr><td>토</td><td>216</td></tr></table></figure></article>
</div>
</section>
<section>
<h2>두 방, 한 문장씩.</h2>
<p class="masc-lead">채운 점은 자리가 다 찬 달이다.</p>
<ul class="masc-rows">
<li><p class="masc-lead"><b>열람실.</b> 9월부터 넉 달 내리 자리가 다 찼다.</p> <data value="82">82석</data> <p class="masc-run"><span>빔</span> <span>빔</span> <span>빔</span> <span>빔</span> <b>참</b> <span>빔</span> <span>빔</span> <span>빔</span> <b>참</b> <b>참</b> <b>참</b> <b>참</b></p></li>
<li><p class="masc-lead"><b>만들기 방.</b> 열두 자리뿐인데 방학마다 다 찬다.</p> <data value="12">12석</data> <p class="masc-run"><b>참</b> <b>참</b> <span>빔</span> <span>빔</span> <span>빔</span> <span>빔</span> <b>참</b> <b>참</b> <span>빔</span> <span>빔</span> <span>빔</span> <b>참</b></p></li>
</ul>
</section>
<section data-tone="soft">
<h2>낮과 밤, 나란히.</h2>
<table class="masc-versus"><thead><tr><td></td><th scope="col">밤</th><th scope="col">낮</th></tr></thead><tbody><tr><th scope="row">12월 하루 방문자</th><td>118명</td><td>69명</td></tr><tr><th scope="row">머문 시간</th><td>94분</td><td>38분</td></tr></tbody></table>
</section>
<section data-tone="dark">
<h2>가장 많이 빌린 책.</h2>
<ol class="masc-ranks" data-look="bars"><li style="--fill:100%"><b>바다의 달력</b> 소설 <data value="214">214번</data></li><li style="--fill:81%"><b>혼자 고치는 자전거</b> 실용 <data value="173">173번</data></li><li style="--fill:52%"><b>구름을 읽는 법</b> 과학 <data value="111">111번</data></li></ol>
</section>
<footer><p>샘터도서관 출입 기록과 대출 기록, 2026년 1월부터 12월까지. 이 페이지의 이름과 숫자는 지어낸 예시다.</p></footer>
</main>
</body>
</html>
```
