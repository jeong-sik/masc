# 한 화면에 한 가지씩 보여 주는 이야기

결산, 성과 소개, 발표 대신 돌려 볼 페이지처럼 몇 가지만 기억에 남으면 되는 글에 쓴다. 숫자를 찾고 견주는 정기 보고에는 쓰지 않는다. 화면마다 담는 것이 적어서 찾는 데 오래 걸린다. 그때는 `SKILL.md` 3절의 보고서로 쓴다.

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
| 여러 대상을 한 문장씩 | `.masc-rows` 안에 `.masc-lead` 와 `<data>` |
| 차례로 일어난 일(이김과 짐, 성공과 실패) | `.masc-run`. 이룬 것은 `<b>`, 아닌 것은 `<span>` 에 짧은 말로 적는다 |
| 둘이나 셋을 견준다 | `<table class="masc-versus">` |
| 순위와 크기 | `<ol class="masc-ranks" data-look="bars">`. `--fill` 은 1위를 100%로 한 비율 |

## 지킬 것

- **면 하나에 한 가지만 넣는다.** `.masc-tile` 에는 숫자나 그림 하나와 문장 하나를 넣는다. 면에 테두리를 두르지 않는다. 바탕색이 면을 나눈다.
- **면의 크기를 다르게 한다.** 사실이 둘이면 더 중요한 쪽을 넓게 한다. 무게가 같은 셋이면 보통 크기 셋으로 둔다. `data-size="wide"` 는 두 배 폭, `full` 은 한 줄 전체다. 한 줄은 넓은 것 하나와 보통 하나, 또는 보통 셋으로 채운다. 좁은 화면에서는 모두 한 줄씩 쌓인다.
- **색은 주제에서 하나만 고른다.** `<main>` 의 `--accent` 에 밝은 화면과 어두운 화면의 값을 함께 쓴다. 밝은 쪽은 흰 글자가, 어두운 쪽은 검은 글자가 읽히게 고른다. 색을 채운 면의 글자색은 스타일이 정한다. 색을 채운 면(`data-tone="accent"`)은 한 페이지에 하나만 둔다.
- **글은 「굵은 말. 회색 설명」 한 문장으로 쓴다.** `.masc-lead` 에서 `<b>` 가 무엇인지 말하고, 나머지가 알아야 할 것을 말한다. 두 줄을 넘기지 않는다.
- **배경은 번갈아 쓴다.** `<section>` 에 `data-tone="soft"` 를 하나 걸러 준다. 어두운 띠(`<section data-tone="dark">`)는 마지막에 한 번만 쓴다. 어두운 면(`.masc-tile`)도 한 페이지에 하나만 둔다.
- **그림에는 이름과 값을 바로 적는다.** 범례를 따로 두지 않는다. 가운데 있는 점의 이름은 점과 같은 `left` 에 두고 `transform:translateX(-50%)` 로 맞춘다. 오른쪽 끝에 가까운 이름은 `right` 로 잡아야 휴대폰에서 넘치지 않는다. `.masc-run` 을 쓰면 무엇이 채운 점인지 문장으로 알린다.
- **그림이 말하는 것은 `<svg role="img" aria-label="…">` 에 적는다.** `aria-hidden` 으로 숨긴 그림은 워드와 한글로 내보낼 때 빠진다.
- **출처, 기간, 셈법, 숫자로 알 수 없는 것은 `<footer>` 에 적는다.** 읽는 사람이 화면의 문장을 잘못 받아들일 만한 한계는 그 화면의 `.masc-lead` 에 적는다.
- **움직임은 첫 그림 하나에만 쓴다.** `@media screen and (prefers-reduced-motion:no-preference)` 안에 둔다. 선은 아래처럼 `clip-path` 로 왼쪽부터 드러낸다. `vector-effect:non-scaling-stroke` 를 쓴 선을 `stroke-dasharray` 로 그리면 중간이 끊긴다.
- 게시한 뒤 `keeper_artifact_draft` 의 `look` 으로 휴대폰과 노트북 그림을 본다.

## 고를 수 있는 값

| 어디에 | 값 |
|---|---|
| `<html data-masc-foundation>` | `on`. 이 종류의 모양이 여기서 온다 |
| `<section data-tone>` | `soft`, `dark` |
| `.masc-tile` 의 `data-size` | `wide`, `full`. 없으면 보통 |
| `.masc-tile` 의 `data-tone` | `accent`, `dark`. 없으면 옅은 면 |
| `.masc-ranks` 의 `data-look` | `bars`. 없으면 이름과 값을 점선으로 잇는다 |
| `.masc-quiet` | 제목에서 앞서 말하는 줄을 회색으로 |

## 예시

지어낸 도서관의 숫자다. 짜임만 가져가고 문장, 그림, 색은 대상에서 정한다.

```html
<!DOCTYPE html>
<html lang="ko" data-masc-foundation="on">
<head>
<meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>샘터도서관의 2026년</title>
<style>
.year{position:relative;height:clamp(220px,32vw,360px);margin-top:clamp(36px,6vw,72px)}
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
<div class="year">
<svg viewBox="0 0 100 100" preserveAspectRatio="none" role="img" aria-label="하루 평균 방문자. 1월 41명에서 3월 38명으로 줄었다가 12월 187명까지 늘었다."><polyline points="0,88 9,90 18,90 27,70 36,60 45,52 55,48 64,44 73,33 82,24 91,16 100,9"/></svg>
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
