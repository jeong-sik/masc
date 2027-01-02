# 강좌

배우는 사람이 차례로 따라오는 글이다. `<html data-masc-foundation="on">` 과 `<main class="masc-course">` 로 시작한다. 본문 폭이 좁고 글자가 크다.

## 쓰는 순서

1. 배우는 사람이 손으로 할 일을 차례로 적는다. 이것이 단계가 된다.
2. 끌기, 옮기기, 접기, 누르기가 든 단계마다 그림부터 그린다. 글로 읽으면 어디를 잡는지 알 수 없는 일이다.
   - 하기 전과 한 뒤를 한 그림에 놓고, 잡을 곳에서 놓을 곳까지 화살표로 잇는다. 누르기는 누를 곳을 표시하고 누른 뒤의 모습으로 잇는다.
   - 눈으로 따라갈 것 하나에만 색을 준다.
3. 배우는 사람이 나중에 설명할 「왜」도 그림으로 그린다. 줄고, 늘고, 나뉘고, 옮겨 가는 일이면 한 번 할 때마다 한 줄씩 같은 눈금 위에 쌓아, 무엇이 얼마나 달라졌는지 위아래로 견주게 한다. `100 → 50 → 25` 처럼 숫자를 화살표로 이은 것은 글이다.
4. 그림마다 글을 붙인다. 화면을 소리로 듣는 사람은 그림 속 글자를 듣지 못하므로 옮긴 결과를 글로도 적는다.
5. 개념 설명과 문제는 단계가 선 다음에 쓴다.
6. 게시한 뒤 `look` 으로 볼 때, 손을 쓰는 단계와 「왜」에 그림이 있는지 본다. 없으면 다음 판에서 그린다.

## 부품

| 할 일 | 쓰는 것 |
|---|---|
| 전체 강의에서 지금 자리 | `<ol class="masc-path">`. 끝난 강의는 `<li data-done>`, 지금은 `<li aria-current="step">`. 한 편으로 끝나는 강의에는 쓰지 않는다 |
| 마치면 할 수 있는 일 | `<section class="masc-aims"><h2>…</h2><ul>…</ul></section>` |
| 처음 나오는 말 | `<p class="masc-term"><dfn>낱말</dfn>뜻</p>` |
| 손으로 따라 할 순서 | `<ol class="masc-steps"><li><p>할 일</p><div class="masc-diagram"><svg>…</svg></div></li></ol>`. 번호는 목록이 붙이므로 따로 적지 않는다 |
| 본문 옆의 덧붙임 | `<aside class="masc-side">`. 설명할 문단 바로 앞에 둔다. 좁은 화면에서는 본문 안에 들어간다 |
| 스스로 확인할 문제 | `<div class="masc-quiz">`. 고르는 문제와 답을 쓰는 문제가 있다 |
| 코드, 그림, 차트 | `.masc-code-block`, `.masc-diagram`, `data-masc-chart` |

## 지킬 것

- **구체적인 일로 시작한다.** 수나 이름이 있는 사례를 먼저 보이고, 새 낱말은 그것이 필요해진 자리에서 풀이한다.
- **목표는 할 수 있는 일로 쓴다.** "이해한다" 대신 "손으로 구한다", "어느 쪽을 쓸지 고른다" 로 쓴다. 문제는 그 목표를 묻는다.
- **코드 한 덩이에는 새 생각을 하나만 담는다.** 바로 앞뒤 문장에서 무엇이 달라졌는지 말한다. 긴 증명과 실행 기록은 `<details>` 에 넣는다.
- **그림은 말로 하기 어려운 곳에 쓴다.** 순서, 관계, 크기 차이가 나오면 문단 대신 `<svg>` 나 `data-masc-chart` 로 보인다. 글자가 든 `<svg>` 는 `viewBox` 폭을 360 안팎으로 그려 휴대폰에 통째로 넣는다. 상자가 여럿 이어져 360 에 들어가지 않을 때만 640 으로 그리고 `style="min-width:640px"` 을 준다. 휴대폰에서는 옆으로 밀어 본다.
- **다음 강의에서 할 일** 을 마지막에 한 문장으로 적는다. 한 편으로 끝나면 오늘 바로 해 볼 일을 적는다.

## 문제 만들기

`<label>` 마다 바로 뒤에 그 답의 풀이를 `<p data-answer="yes|no">` 로 둔다. 답을 고르면 스크립트 없이 풀이가 열린다.

- 한 문제의 `<input type="radio">` 는 `name` 이 모두 같다. 문제마다 다른 `name` 을 쓴다.
- 틀린 답은 배우는 사람이 실제로 하는 오해에서 고른다. 풀이는 왜 그렇게 생각하기 쉬운지, 어디서 갈라지는지 말한다.
- 맞고 틀림을 풀이의 말로도 적는다. 인쇄와 내보낸 파일에는 모든 풀이가 펼쳐져 나오고, 표시 기호는 문서 파일에 남지 않는다.
- **직접 구한 값은 쓰게 한다.** 셈한 수, 고친 수식, 낱말처럼 답이 하나로 정해지는 문제는 고르게 하지 않고 칸에 쓰게 한다. 고르는 문제는 찍어도 맞는다. 쓴 답이 `pattern` 과 처음부터 끝까지 같으면 `yes` 풀이가, 다르면 `no` 풀이가 열린다. 둘을 이 차례로 하나씩 둔다.

  ```html
  <div class="masc-quiz"><p>240, 220, 230, 250, 1060의 중앙값은 얼마일까요?</p>
  <label>중앙값 <input type="text" inputmode="numeric" pattern="\s*240\s*" required placeholder="숫자를 쓰고 Enter"> 만 원</label>
  <p data-answer="yes">맞습니다. 작은 것부터 늘어놓으면 세 번째가 240입니다.</p>
  <p data-answer="no">다시 늘어놓아 봅시다. 적힌 차례대로 세 번째를 읽으면 230이 나오고, 모두 더해 나누면 400이 나옵니다.</p></div>
  ```

  `pattern` 은 정규식이다. 앞뒤의 `\s*` 는 붙여 넣은 답에 딸려 온 빈칸을 받고, `2,?000` 은 2000과 2,000을 모두 받는다. 글자 그대로 견줄 `. * + ? ( ) [ ] { } | ^ $ / \` 앞에만 `\` 를 쓴다(`=B2\*\$B\$1`). `[ ]` 안에서 글자 `-` 를 견줄 때는 그 앞에도 쓰고(`[+\-]?5`), `[0-9]` 처럼 범위를 나타내는 `-` 에는 쓰지 않는다. `[ ]` 밖의 `-` 와 `=`, `#` 같은 다른 기호 앞에 쓰면 브라우저가 `pattern` 을 통째로 버려서 아무 답이나 맞다고 한다. `type="number"` 와 `<textarea>` 도 그렇다. 게시한 뒤 `look` 의 `takes_any_answer` 에 그런 칸이 나오면 고친다.

  `required` 와 `placeholder` 는 빼지 않는다. 칸을 비웠을 때 풀이를 다시 감추는 데 쓴다. 단위는 칸 밖에 적는다. 명령처럼 긴 답을 쓰는 칸은 `size="36"` 으로 늘린다. `no` 풀이에는 흔히 나오는 틀린 값과 그 까닭을 적어 다시 해 볼 곳을 알린다.
- 답을 바로 보이지 않고 생각하게 할 문제는 `<details><summary>답 보기</summary>…</details>` 로 쓴다.

## 예시

짜임새만 가져간다. 월급 자료와 문장은 다른 주제에 옮겨 쓰지 않는다.

```html
<!DOCTYPE html>
<html lang="ko" data-masc-foundation="on">
<head><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>3강. 평균이 속이는 때</title></head>
<body>
<main class="masc-course">
<ol class="masc-path" aria-label="강의 차례"><li data-done>자료 모으기</li><li data-done>표로 정리하기</li><li aria-current="step">평균과 중앙값</li><li>흩어진 정도</li><li>두 값의 관계</li></ol>
<header class="masc-hero"><span class="masc-eyebrow">3강</span><h1>평균이 속이는 때</h1><p class="masc-subtitle">다섯 사람의 월급으로 평균과 중앙값이 언제 갈라지는지 봅니다. 덧셈과 나눗셈만 알면 됩니다.</p></header>
<section class="masc-aims"><h2>이 강의를 마치면</h2><ul><li>평균과 중앙값을 손으로 구합니다.</li><li>자료를 보고 어느 쪽을 쓸지 고릅니다.</li><li>평균만 적힌 기사를 읽고 무엇을 더 물을지 압니다.</li></ul></section>
<section class="masc-section"><h2>한 사람이 평균을 끌어올립니다</h2>
<aside class="masc-side">이 자료의 수는 설명하려고 지어낸 것입니다.</aside>
<p>작은 가게에 다섯 사람이 일합니다. 월급은 차례로 240, 220, 230, 250만 원이고, 사장은 1,060만 원을 가져갑니다.</p>
<figure data-masc-chart="column"><figcaption>다섯 사람의 월급 (만 원)</figcaption><table><tr><th>사람</th><th>월급</th></tr><tr><td>가</td><td>240</td></tr><tr><td>나</td><td>220</td></tr><tr><td>다</td><td>230</td></tr><tr><td>라</td><td>250</td></tr><tr><td>사장</td><td>1060</td></tr></table></figure>
<p>평균은 400만 원입니다. 그런데 네 사람은 모두 250만 원 이하입니다. 400만 원을 받는 사람은 이 가게에 없습니다.</p></section>
<p class="masc-term"><dfn>중앙값</dfn>크기 순서로 늘어놓았을 때 한가운데에 있는 값. 개수가 짝수면 가운데 두 값의 평균을 씁니다.</p>
<section class="masc-section"><h2>중앙값 구하기</h2>
<ol class="masc-steps"><li><p><strong>작은 것부터 늘어놓습니다.</strong> 240을 220과 230 뒤로 옮기면 220, 230, 240, 250, 1060이 됩니다.</p><div class="masc-diagram"><svg viewBox="0 0 360 178" style="max-width:440px" role="img" aria-label="240 카드를 220과 230 뒤로 옮기면 한가운데에 240이 온다"><text x="6" y="14" font-size="13" fill="var(--fg-2)">적힌 순서</text><rect x="6" y="24" width="60" height="34" rx="4" fill="var(--bg-2)" stroke="var(--info)" stroke-width="2"/><text x="36" y="46" text-anchor="middle" font-size="14" fill="var(--fg-1)">240</text><rect x="78" y="24" width="60" height="34" rx="4" fill="var(--bg-2)" stroke="var(--line-2)" stroke-width="1"/><text x="108" y="46" text-anchor="middle" font-size="14" fill="var(--fg-1)">220</text><rect x="150" y="24" width="60" height="34" rx="4" fill="var(--bg-2)" stroke="var(--line-2)" stroke-width="1"/><text x="180" y="46" text-anchor="middle" font-size="14" fill="var(--fg-1)">230</text><rect x="222" y="24" width="60" height="34" rx="4" fill="var(--bg-2)" stroke="var(--line-2)" stroke-width="1"/><text x="252" y="46" text-anchor="middle" font-size="14" fill="var(--fg-1)">250</text><rect x="294" y="24" width="60" height="34" rx="4" fill="var(--bg-2)" stroke="var(--line-2)" stroke-width="1"/><text x="324" y="46" text-anchor="middle" font-size="14" fill="var(--fg-1)">1060</text><path d="M108 62C108 92 36 82 36 108" fill="none" stroke="var(--fg-3)" stroke-width="1.2"/><path d="M31 104L36 112L41 104Z" fill="var(--fg-3)"/><path d="M180 62C180 92 108 82 108 108" fill="none" stroke="var(--fg-3)" stroke-width="1.2"/><path d="M103 104L108 112L113 104Z" fill="var(--fg-3)"/><path d="M252 62C252 92 252 82 252 108" fill="none" stroke="var(--fg-3)" stroke-width="1.2"/><path d="M247 104L252 112L257 104Z" fill="var(--fg-3)"/><path d="M324 62C324 92 324 82 324 108" fill="none" stroke="var(--fg-3)" stroke-width="1.2"/><path d="M319 104L324 112L329 104Z" fill="var(--fg-3)"/><path d="M36 62C36 92 180 82 180 108" fill="none" stroke="var(--info)" stroke-width="2.5"/><path d="M175 104L180 112L185 104Z" fill="var(--info)"/><rect x="6" y="116" width="60" height="34" rx="4" fill="var(--bg-2)" stroke="var(--line-2)" stroke-width="1"/><text x="36" y="138" text-anchor="middle" font-size="14" fill="var(--fg-1)">220</text><rect x="78" y="116" width="60" height="34" rx="4" fill="var(--bg-2)" stroke="var(--line-2)" stroke-width="1"/><text x="108" y="138" text-anchor="middle" font-size="14" fill="var(--fg-1)">230</text><rect x="150" y="116" width="60" height="34" rx="4" fill="var(--bg-2)" stroke="var(--info)" stroke-width="2"/><text x="180" y="138" text-anchor="middle" font-size="14" fill="var(--fg-1)">240</text><rect x="222" y="116" width="60" height="34" rx="4" fill="var(--bg-2)" stroke="var(--line-2)" stroke-width="1"/><text x="252" y="138" text-anchor="middle" font-size="14" fill="var(--fg-1)">250</text><rect x="294" y="116" width="60" height="34" rx="4" fill="var(--bg-2)" stroke="var(--line-2)" stroke-width="1"/><text x="324" y="138" text-anchor="middle" font-size="14" fill="var(--fg-1)">1060</text><text x="180" y="170" text-anchor="middle" font-size="13" fill="var(--fg-1)">한가운데</text></svg></div></li><li><p><strong>개수를 셉니다.</strong> 다섯 개이므로 한가운데는 세 번째입니다. 옮기지 않고 세면 230이 나와 틀립니다.</p></li><li><p><strong>그 값을 읽습니다.</strong> 240입니다. 사장의 월급이 두 배가 되어도 240 그대로입니다.</p></li></ol>
<div class="masc-code-block"><div class="masc-code-head"><span>직접 해 보기</span><span class="masc-code-lang">python</span></div><pre><code class="language-python">from statistics import mean, median

pay = [240, 220, 230, 250, 1060]
print(mean(pay), median(pay))  # 400 240</code></pre></div></section>
<section class="masc-section"><h2>확인해 봅시다</h2>
<div class="masc-quiz"><p>사장의 월급이 1,060만 원에서 2,060만 원이 되었습니다. 평균과 중앙값은 어떻게 될까요?</p>
<label><input type="radio" name="q1"> 둘 다 200만 원 오릅니다</label><p data-answer="no">평균만 200만 원 오릅니다. 중앙값은 여전히 240만 원입니다.</p>
<label><input type="radio" name="q1"> 평균은 600만 원, 중앙값은 240만 원</label><p data-answer="yes">맞습니다. 늘어난 1,000만 원을 다섯으로 나누면 200만 원이고, 크기 순서는 바뀌지 않았습니다.</p>
<label><input type="radio" name="q1"> 둘 다 그대로입니다</label><p data-answer="no">평균은 모든 값을 더해서 구하므로 하나만 커져도 움직입니다.</p></div></section>
<section class="masc-section"><h2>오늘 배운 것</h2><p>한두 값이 유난히 크거나 작으면 중앙값이 보통 사람에 가깝습니다. 모두 합해야 하는 일, 곧 예산을 짜는 일에는 평균이 맞습니다.</p>
<div class="masc-callout" data-tone="brass"><p><strong>다음 강의.</strong> 평균이 같은 두 반의 점수가 얼마나 다르게 흩어지는지 봅니다.</p></div></section>
</main>
</body></html>
```
